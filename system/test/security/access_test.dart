// 验证App语言在两端认证提示中的投影，设备密码回退文案保持明确。
import 'package:language/language.dart';
import 'package:citizen_system/security/access.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';

void main() {
  testWidgets('原生认证标题、提示、取消及设备密码选项跟随App语言', (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    const expected = {
      'zh': ('身份验证', '验证您的身份', '使用设备密码'),
      'en-GB': (
        'Authentication required',
        'Verify your identity',
        'Use device passcode',
      ),
      'fr': (
        'Authentification requise',
        'Vérifiez votre identité',
        'Utiliser le code de l’appareil',
      ),
    };
    for (final locale in Language.supportedLocales) {
      final translated = lookupAppStrings(locale);
      final (title, hint, passcode) =
          expected[locale.toLanguageTag()] ??
          (
            translated.authenticationTitle,
            translated.authenticationHint,
            translated.devicePasscode,
          );
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: Language.delegates,
          supportedLocales: Language.supportedLocales,
          home: Builder(
            builder: (context) {
              page = context;
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final messages = BiometricAuthText.messages(page);
      final android = messages.whereType<AndroidAuthMessages>().single;
      final ios = messages.whereType<IOSAuthMessages>().single;
      final cancel = MaterialLocalizations.of(page).cancelButtonLabel;
      expect(android.signInTitle, title, reason: '$locale');
      expect(android.signInHint, hint, reason: '$locale');
      expect(android.cancelButton, cancel);
      expect(ios.cancelButton, cancel);
      expect(ios.localizedFallbackTitle, passcode, reason: '$locale');
      expect(passcode, isNot(translated.walletConfirmWalletPassword));
    }
  });
}
