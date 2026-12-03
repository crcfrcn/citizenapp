// 验证资料编辑与提交。 / Verify the editing and submission of materials.

import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:citizen_user/profile/data.dart'
    show
        CitizenProfile,
        CitizenProfileCache,
        ProfileAssetResult,
        ProfileAssetService;
import 'package:citizen_testing/chat/authentication.dart';
import 'package:citizen_storage/user.dart';
import 'package:flutter/material.dart';
import 'package:citizen_testing/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_user/profile/edit.dart' show CitizenProfileEditPage;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/api.dart' show SquareSession;
import 'package:citizen_testing/database.dart';
import 'package:citizen_testing/profile.dart';

// 验证签名长度与输入法、按保存建会话及已确认上传恢复。 / Verify the signature length and input method, press save to build a session and confirm the upload recovery.

class _FakeProfileCache extends CitizenProfileCache {
  bool failNext = false;
  bool wrote = false;
  int attempts = 0;
  @override
  Future<CitizenProfile> finishUpdate(String cidNumber) async {
    attempts++;
    if (failNext) {
      failNext = false;
      throw StateError('本地写入失败');
    }
    final profile = await super.finishUpdate(cidNumber);
    wrote = true;
    return profile;
  }
}

class _NoReadSession extends FakeSessionProvider {
  _NoReadSession() : super(null);
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return null;
  }
}

Widget _wrap(
  FakeProfileApi api, {
  SquareSessionProvider? sessionProvider,
  _FakeProfileCache? cache,
  ProfileAssetService? assetService,
}) {
  return TestLanguageApp(
    home: CitizenProfileEditPage(
      cidNumber: sampleProfile().cidNumber!,
      initialProfile: sampleProfile(displayName: '旧名', profileBio: '旧签名'),
      api: api,
      cache: cache ?? _FakeProfileCache(),
      assetService: assetService,
      sessionProvider:
          sessionProvider ??
          FakeSessionProvider(
            SquareSession(
              deviceId: testMlsDeviceId,
              sessionToken: 'test',
              cidNumber: sampleProfile().cidNumber!,
              bindRev: 1,
              accountId: kOwner,
              expiresAt: 4102444800000,
            ),
          ),
    ),
  );
}

// 保存要等待真实数据库事务完成；虚拟时钟的settle不能推进原生IO。 / Save and wait for the real database transaction to be completed; the settle of the virtual clock cannot advance the native IO.
Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.text('保存'));
  await tester.pump();
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  expect(find.byType(CircularProgressIndicator), findsNothing);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  // Isar使用真实异步IO；在Widget虚拟时钟启动前打开数据库，避免把未完成的打开任务带入tearDown。 / Isar uses real asynchronous IO; opens the database before the Widget virtual clock starts to avoid bringing unfinished opening tasks into tearDown.
  setUp(() async {
    await UserIsar.instance.db();
  });
  for (final entry in <String, String>{
    '中文': '中' * 160,
    '英文': 'a' * 160,
    '普通表情': '😀' * 80,
    '组合字符': 'e\u0301' * 80,
  }.entries) {
    testWidgets('签名${entry.key}按UTF16到160完整保存', (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_wrap(api));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, entry.value);
      await tester.pump();
      expect(find.text('160/160'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        entry.value,
      );
      await _save(tester);
      expect(api.lastUpdate?['profile_bio'], entry.value);
    });
  }
  for (final entry in <String, String>{
    '中文粘贴': '中' * 161,
    '普通表情': '😀' * 81,
    '家庭组合表情': '👨‍👩‍👧‍👦' * 15,
  }.entries) {
    testWidgets('签名${entry.key}超限保留完整输入且零会话和写请求', (tester) async {
      final sessions = _NoReadSession();
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_wrap(api, sessionProvider: sessions));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, entry.value);
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(field.controller!.text, entry.value);
      expect(find.text('${entry.value.length}/160'), findsOneWidget);
      expect(field.decoration!.errorText, '个性签名长度超过160，请缩短后保存');
      await _save(tester);
      expect(sessions.calls, 0);
      expect(api.lastUpdate, isNull);
      await tester.enterText(find.byType(TextField).last, '恢复正常');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byType(TextField).last)
            .decoration!
            .errorText,
        isNull,
      );
    });
  }
  testWidgets('签名中文输入法跨长度边界不改写组合区和光标', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final sessions = _NoReadSession();
    await tester.pumpWidget(_wrap(api, sessionProvider: sessions));
    await tester.pumpAndSettle();
    final input = find.byType(TextField).last;
    await tester.showKeyboard(input);
    final composing = TextEditingValue(
      text: '${'中' * 158}pin',
      selection: const TextSelection.collapsed(offset: 161),
      composing: const TextRange(start: 158, end: 161),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.value, composing);
    expect(find.text('161/160'), findsOneWidget);
    final committed = TextEditingValue(
      text: '${'中' * 158}拼',
      selection: const TextSelection.collapsed(offset: 159),
    );
    tester.testTextInput.updateEditingValue(committed);
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.value, committed);
    expect(find.text('159/160'), findsOneWidget);
    expect(tester.widget<TextField>(input).decoration!.errorText, isNull);
    expect(sessions.calls, 0);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('编辑页仅查看和输入不建立会话，点击保存才请求一次', (tester) async {
    final session = _NoReadSession();
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(_wrap(api, sessionProvider: session));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '本地输入');
    await tester.pump();
    expect(session.calls, 0);
    expect(api.lastUpdate, isNull);
    await _save(tester);
    expect(session.calls, 1);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('远端返回版本0不关闭页面或显示已保存', (tester) async {
    final api = FakeProfileApi(sampleProfile().copyWith(profileAt: 0));
    final cache = _FakeProfileCache();
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(cache.wrote, isFalse);
    expect(cache.attempts, 0);
    expect(find.text('保存未完成，点击保存可恢复上次修改'), findsOneWidget);
    expect(find.text('远端已保存，本机收尾未完成，点击保存可恢复'), findsNothing);
  });

  testWidgets('重新打开已确认任务必须先核对云端，取消恢复不重传', (tester) async {
    final cache = _FakeProfileCache();
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '旧签名'},
      );
      await cache.confirmUpdate(
        sampleProfile(displayName: '旧名', profileBio: '旧签名'),
      );
    });
    final api = FakeProfileApi(sampleProfile().copyWith(profileAt: 0));
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _openResume(tester);
    expect(api.calls, 1);
    expect(cache.attempts, 0);
    expect(api.lastUpdate, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.lastUpdate, isNull);
  });

  testWidgets('云端资料缺失时确认恢复，原头像和背景先重传再提交', (tester) async {
    final cache = _FakeProfileCache();
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    final hash = sha256.convert(png).toString();
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {
          'display_name': '旧名',
          'profile_bio': '旧签名',
          'avatar_hash': hash,
          'banner_hash': hash,
        },
        avatarBytes: png,
        bannerBytes: png,
      );
      await cache.confirmUpdate(
        sampleProfile(
          displayName: '旧名',
          profileBio: '旧签名',
          avatarKey: 'i/${sampleProfile().cidNumber}/avatar/$hash',
          bannerKey: 'i/${sampleProfile().cidNumber}/banner/$hash',
        ),
      );
    });
    final api = _MissingRemoteApi(sampleProfile());
    final assets = _RestoreAssets(api);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _openResume(tester);
    await tester.tap(find.text('继续保存'));
    await tester.pump();
    for (var n = 0; n < 100 && !cache.wrote; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(assets.roles, ['avatar', 'banner']);
    expect(api.lastUpdate!['avatar_hash'], hash);
    expect(api.lastUpdate!['banner_hash'], hash);
    expect(cache.wrote, isTrue);
  });

  testWidgets('恢复原图片摘要不符时禁止提交资料', (tester) async {
    final cache = _FakeProfileCache();
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    await tester.runAsync(
      () => cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {
          'display_name': '旧名',
          'avatar_hash': sha256.convert(png).toString(),
        },
        avatarBytes: png,
      ),
    );
    final api = _MissingRemoteApi(sampleProfile());
    final assets = _RestoreAssets(api, mismatch: true);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _openResume(tester);
    await tester.tap(find.text('继续保存'));
    await tester.pumpAndSettle();
    expect(find.text('恢复图片内容与原修改不一致'), findsOneWidget);
    expect(api.lastUpdate, isNull);
    expect(cache.attempts, 0);
  });

  testWidgets('重开已确认任务云端仍匹配时不再上传或提交', (tester) async {
    final cache = _FakeProfileCache();
    final profile = sampleProfile(displayName: '旧名', profileBio: '旧签名');
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        profile.cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '旧签名'},
      );
      await cache.confirmUpdate(profile);
    });
    final api = FakeProfileApi(profile);
    final assets = _RestoreAssets(api);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(api.calls, 1);
    expect(api.lastUpdate, isNull);
    expect(assets.roles, isEmpty);
    expect(cache.wrote, isTrue);
  });

  testWidgets('远端成功而本地失败保留页面，再次保存只重试本地', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final cache = _FakeProfileCache()..failNext = true;
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(api.lastUpdate, isNotNull);
    expect(find.text('远端已保存，本机收尾未完成，点击保存可恢复'), findsOneWidget);
    expect(cache.attempts, 1);
    api.lastUpdate = null;
    // 已确认远端结果优先本机收尾，当前输入超限不能触发再次PUT或丢失原确认。 / Prioritize local completion of a confirmed remote result; current input exceeding limits must not cause another PUT or discard the original confirmation.
    await tester.enterText(find.byType(TextField).last, '😀' * 81);
    await _save(tester);
    expect(cache.attempts, 2);
    expect(cache.wrote, isTrue);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('准备请求恢复也在本地拒绝超限正文且不重放PUT', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final cache = _FakeProfileCache();
    await tester.runAsync(
      () => cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '😀' * 81},
      ),
    );
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) break;
    }
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('继续保存'));
    await tester.pumpAndSettle();
    expect(find.text('个性签名长度超过160，请缩短后保存'), findsOneWidget);
    expect(api.lastUpdate, isNull);
    expect(cache.attempts, 0);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('prefills display name and bio from the profile', (tester) async {
    await tester.pumpWidget(_wrap(FakeProfileApi(sampleProfile())));
    await tester.pumpAndSettle();

    expect(find.text('旧名'), findsOneWidget);
    expect(find.text('旧签名'), findsOneWidget);
  });

  testWidgets('saving sends the edited fields to the api', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), '新名');
    await tester.enterText(find.byType(TextField).at(1), '新签名');
    await _save(tester);

    expect(api.lastUpdate, {'display_name': '新名', 'profile_bio': '新签名'});
  });

  testWidgets('save without a hot wallet shows guidance and skips the call', (
    tester,
  ) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      _wrap(api, sessionProvider: FakeSessionProvider(null)),
    );
    await tester.pumpAndSettle();

    await _save(tester);

    expect(api.lastUpdate, isNull);
    expect(find.text('请先在「我的 → 我的钱包」创建热钱包'), findsOneWidget);
  });
}

Future<void> _openResume(WidgetTester tester) async {
  await tester.tap(find.text('保存'));
  for (var n = 0; n < 100 && find.byType(AlertDialog).evaluate().isEmpty; n++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(find.byType(AlertDialog), findsOneWidget);
}

class _RestoreAssets extends ProfileAssetService {
  _RestoreAssets(this.api, {this.mismatch = false});
  final bool mismatch;
  final FakeProfileApi api;
  final roles = <String>[];
  @override
  Future<ProfileAssetResult> upload({
    required SquareSession session,
    required String uploadKind,
    required Uint8List bytes,
    required String contentType,
  }) async {
    expect(api.lastUpdate, isNull, reason: '必须先完成图片上传再提交资料');
    expect(contentType, 'image/webp');
    roles.add(uploadKind);
    return ProfileAssetResult(
      contentHash: mismatch ? '0' * 64 : sha256.convert(bytes).toString(),
      bytes: bytes,
    );
  }
}

class _MissingRemoteApi extends FakeProfileApi {
  _MissingRemoteApi(super.result);
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    return result.copyWith(profileAt: 0);
  }
}
