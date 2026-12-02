// 验证语言解析、系统跟随、显式保存及失败隔离。 / Verify locale resolution, persistence and failure isolation.
import 'dart:async';
import 'package:citizen_system/language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('116种地区语言覆盖82种语言，所有设置文案均有值', () {
    expect(AppLanguage.supportedLocales.length, 116);
    expect(
      AppLanguage.supportedLocales.map((v) => v.languageCode).toSet().length,
      82,
    );
    for (final locale in AppLanguage.supportedLocales) {
      final strings = lookupAppStrings(locale);
      expect(strings.languageName, isNotEmpty);
      expect(strings.setLanguage, isNotEmpty);
      expect(strings.followSystem, isNotEmpty);
      expect(strings.applicationSettings, isNotEmpty);
      expect(strings.networkSettings, isNotEmpty);
      expect(strings.chinaCitizenChain, isNotEmpty);
      expect(strings.citizenChain('SYNTHETIC'), contains('SYNTHETIC'));
    }
    expect(
      AppLanguage.parseTag('zh-Hant-TW'),
      const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hant',
        countryCode: 'TW',
      ),
    );
    for (final tag in ['', 'zh_CN', 'en-hello', 'en-US-US']) {
      expect(() => AppLanguage.parseTag(tag), throwsFormatException);
    }
  });
  test('默认跟随系统，手动选择保存，恢复及失败保持当前语言', () async {
    var device = const [Locale('zh', 'CN')];
    String? saved;
    var fail = false;
    final language = AppLanguage(deviceLocales: () => device);
    addTearDown(language.dispose);
    await language.initialize(
      read: () async => saved,
      write: (value) async {
        if (fail) throw StateError('synthetic write failure');
        saved = value;
      },
    );
    expect(language.selectedTag, isNull);
    expect(language.effectiveLocale.languageCode, 'zh');
    await language.select('en');
    expect(saved, 'en');
    device = const [Locale('fr')];
    language.didChangeLocales(device);
    expect(language.effectiveLocale, const Locale('en'));
    await language.restore();
    expect(language.selectedTag, 'en');
    fail = true;
    await expectLater(language.select('de'), throwsStateError);
    expect(language.selectedTag, 'en');
    expect(language.saving, isFalse);
    fail = false;
    await language.select(null);
    expect(saved, isNull);
    expect(language.effectiveLocale, const Locale('fr'));
    device = const [Locale('zz')];
    expect(language.effectiveLocale, const Locale('en'));
    await expectLater(language.select('zz'), throwsArgumentError);
  });
  test('迟到读取不能覆盖手动选择，无效存储不启用不支持的语言', () async {
    var pending = Completer<String?>();
    final language = AppLanguage(deviceLocales: () => const [Locale('zh')]);
    addTearDown(language.dispose);
    final restore = language.initialize(
      read: () => pending.future,
      write: (_) async {},
    );
    await language.select('fr');
    pending.complete('en');
    await restore;
    expect(language.selectedTag, 'fr');
    pending = Completer<String?>()..complete('zz');
    await language.restore();
    expect(language.selectedTag, 'fr');
    expect(language.error, isFormatException);
  });
  testWidgets('实际页面即时切换并更新RTL方向，全部官方语言可装载', (tester) async {
    final language = AppLanguage(deviceLocales: () => const [Locale('zh')]);
    addTearDown(language.dispose);
    await language.initialize(read: () async => null, write: (_) async {});
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: language,
        builder: (_, _) => MaterialApp(
          locale: language.effectiveLocale,
          supportedLocales: AppLanguage.supportedLocales,
          localizationsDelegates: AppLanguage.delegates,
          home: Builder(
            builder: (context) =>
                Scaffold(body: Text(AppLanguage.of(context).setLanguage)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('设置语言'), findsOneWidget);
    for (final tag in AppLanguage.supportedLocales.map(
      (locale) => locale.toLanguageTag(),
    )) {
      await language.select(tag);
      await tester.pumpAndSettle();
      expect(find.text(language.strings.setLanguage), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (tag == 'ar' || tag == 'ps') {
        expect(
          Directionality.of(tester.element(find.byType(Scaffold))),
          TextDirection.rtl,
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
  });
}
