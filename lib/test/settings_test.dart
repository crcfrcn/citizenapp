import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession, SquareSessionStatus;
import 'package:citizenapp/main.dart' show AppLanguage;
// 验证隐私及首页设置。 / Verify privacy and home page settings.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:provider/provider.dart';

import 'package:citizenapp/user.dart';
import 'package:citizen_user/user.dart'
    show DmPolicy, PrivacySettings, ProfileVisibility, SquareApiClient;
import 'package:citizen_user/user.dart'
    show
        CurrentUser,
        CurrentUserContext,
        FinalizedIdentity,
        FinalizedIdentityResolver,
        IdentityBinding,
        MyIdService,
        RegisterIdentitySheet,
        RegistrationCoordinator;

import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution;
import 'package:citizen_system/sdk.dart';
import '../../system/test/sdk.dart' show TestSdkBoundary, openTestSdk;
import 'package:citizen_system/security.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import 'package:language/language.dart';
import '../../chat/test/authentication.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:citizen_storage/user.dart';
import 'package:citizen_system/theme.dart';

void main() {
  group('privacy_setting_test', _registerPrivacy);
  group('user_home_tab_setting_test', _registerHome);
  group('language_preferences', _registerLanguagePreferences);
}

// 验证主页私信隐私保存、身份切换隔离及黑名单解除。 / Verify the privacy preservation of private messages on the homepage, identity switching isolation and blacklist removal.

class _Identity extends Fake implements CurrentUserContext {
  _Identity({this.visitor = false});

  final bool visitor;
  String cid = testMlsCidNumber;
  String account = testMlsAccountId;
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: account,
      cc58Address: 'synthetic',
      name: '测试',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    ),
    verifiedUnregistered: visitor,
    binding: visitor
        ? null
        : IdentityBinding(
            genesisHash: '0x${'00' * 32}',
            chainId: 'fixture-chain',
            cidNumber: cid,
            accountId: account,

          ),
  );
}

class _VisitorSettingsWallet extends Fake implements MyIdService {
  final accounts = Completer<List<CitizenWalletStateAccount>>();

  @override
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() =>
      accounts.future;

  @override
  Future<void> synchronizeIdentity(FinalizedIdentity identity) async {}
}

class _VisitorSettingsResolver extends Fake
    implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async => FinalizedIdentity(
    accountId: testMlsAccountId,
    accountAddress: 'synthetic',
    snapshot: null,
  );
}

class _Sessions extends Fake implements SquareSessionProvider {
  _Sessions(this.identity);
  final _Identity identity;
  int refreshes = 0;
  int resolutions = 0;
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    resolutions++;
    if (refresh) refreshes++;
    return SquareSessionResolution(
      SquareSessionStatus.ready,
      session: SquareSession(
        deviceId: testMlsDeviceId,
        sessionToken: 'synthetic-$refreshes',
        userIdentity: ServiceUserIdentity(
          cidNumber: identity.cid,
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),
        accountId: identity.account,

        expiresAt: 9999999999999,
        authenticateRequest: fakeMlsRequestHeaders,
      ),
    );
  }
}

class _Api extends SquareApiClient {
  DmPolicy value = DmPolicy.all;
  ProfileVisibility visibility = ProfileVisibility.public;
  final profileWrites = <ProfileVisibility>[];
  bool fail = false;
  bool failLocalRead = false;
  int privacyReads = 0;
  Completer<PrivacySettings?>? displayPending;
  final writes = <DmPolicy>[];
  final blocked = <String>{};
  final blockWrites = <(String, bool)>[];
  final blockErrors = <Object>[];
  final blockSessions = <String>[];
  Completer<Set<String>>? blockPending;

  @override
  Future<Set<String>> blockedUsers(
    SquareSession session, {
    bool refresh = false,
  }) async {
    blockSessions.add(session.sessionToken);
    if (blockErrors.isNotEmpty) throw blockErrors.removeAt(0);
    if (blockPending != null) return blockPending!.future;
    return Set<String>.unmodifiable(blocked);
  }

  @override
  Future<void> setBlocked(
    SquareSession session,
    String peer,
    bool value,
  ) async {
    blockWrites.add((peer, value));
    if (value) {
      blocked.add(peer);
    } else {
      blocked.remove(peer);
    }
  }

  Completer<DmPolicy>? pending;
  @override
  Future<PrivacySettings> fetchPrivacy(SquareSession session) async {
    privacyReads++;
    return PrivacySettings(dmPolicy: value, profileVisibility: visibility);
  }

  @override
  Future<PrivacySettings?> readPrivacyDisplay(
    ServiceUserIdentity user,
    String account,
  ) async {
    if (failLocalRead) throw StateError('测试本机读取失败');
    final pending = displayPending;
    return pending == null
        ? super.readPrivacyDisplay(user, account)
        : pending.future;
  }

  @override
  Future<PrivacySettings> savePrivacy(
    SquareSession session, {
    DmPolicy? dmPolicy,
    ProfileVisibility? profileVisibility,
  }) async {
    if (dmPolicy != null) writes.add(dmPolicy);
    if (profileVisibility != null) profileWrites.add(profileVisibility);
    if (fail) throw StateError('测试保存失败');
    if (pending != null) await pending!.future;
    value = dmPolicy ?? value;
    visibility = profileVisibility ?? visibility;
    return PrivacySettings(dmPolicy: value, profileVisibility: visibility);
  }
}

void _registerPrivacy() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late Directory records;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    records = await Directory.systemTemp.createTemp('privacy_records_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, (call) async {
          if (call.method == 'prepareRecords') return records.path;
          if (call.method == 'compareRecords') {
            final args = (call.arguments as Map).cast<String, dynamic>();
            final file = File('${records.path}/${args['name']}');
            final old = await file.exists() ? await file.readAsString() : null;
            if (old != args['expected']) return false;
            await file.writeAsString(args['next'] as String, flush: true);
            return true;
          }
          return null;
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, null);
    if (records.existsSync()) records.deleteSync(recursive: true);
  });
  Future<void> open(
    WidgetTester tester,
    _Api api,
    _Identity user, {
    Listenable? revision,
    _Sessions? sessions,
    _VisitorSettingsWallet? visitorWallet,
  }) async {
    final app = TestLanguageApp(
      home: SettingsPage(
        homeTabPreferenceReader: () async => false,
        homeTabPreferenceWriter: (_) async {},
        privacyApi: api,
        privacyUserContext: user,
        privacySessionProvider: sessions ?? _Sessions(user),
        privacyRevision: revision,
      ),
    );
    await tester.pumpWidget(
      visitorWallet == null
          ? app
          : MultiProvider(
              providers: [
                Provider<MyIdService>.value(value: visitorWallet),
                Provider<FinalizedIdentityResolver>.value(
                  value: _VisitorSettingsResolver(),
                ),
                Provider<RegistrationCoordinator>(
                  create: (_) => RegistrationCoordinator(),
                ),
              ],
              child: app,
            ),
    );
    for (var i = 0; i < 40 && find.text('隐私').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Finder tile(String key) => find.byKey(ValueKey(key));
  Future<void> choose(WidgetTester tester, String key, String value) async {
    await Scrollable.ensureVisible(tester.element(tile(key)), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(tile(key));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(SimpleDialog),
        matching: find.text(value),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('访客普通进入黑名单只读本机，修改两项权限才打开注册', (tester) async {
    final visitor = _Identity(visitor: true);
    final wallet = _VisitorSettingsWallet();
    final api = _Api();
    await open(tester, api, visitor, visitorWallet: wallet);
    expect(find.text('允许私信'), findsOneWidget);
    expect(find.text('公开可见'), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(tile('blocked-users-setting')));
    await tester.pumpAndSettle();
    await tester.tap(tile('blocked-users-setting'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    expect(api.blockSessions, isEmpty);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    for (final key in [
      'dm-policy-setting',
      'profile-visibility-setting',
    ]) {
      await Scrollable.ensureVisible(tester.element(tile(key)), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(tile(key));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(RegisterIdentitySheet), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byType(SimpleDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
    expect(api.blockSessions, isEmpty);
    expect(api.writes, isEmpty);
    expect(api.profileWrites, isEmpty);
    wallet.accounts.complete([]);
    await tester.pump();
  });

  testWidgets('隐私组没有刷新按钮，保存后重进只读本机', (tester) async {
    final api = _Api(), user = _Identity();
    final sessions = _Sessions(user);
    await open(tester, api, user, sessions: sessions);
    expect(sessions.resolutions, 0);
    expect(api.privacyReads, 0);
    expect(
      tester.getTopLeft(find.text('隐私')).dy,
      greaterThan(tester.getTopLeft(find.text('安全')).dy),
    );
    final heading = find.ancestor(
      of: find.text('隐私'),
      matching: find.byType(Row),
    ).first;
    expect(find.descendant(of: heading, matching: find.byType(IconButton)), findsNothing);
    expect(find.text('—'), findsNothing);
    expect(find.text('允许私信'), findsOneWidget);
    expect(find.text('公开可见'), findsOneWidget);
    await choose(tester, 'profile-visibility-setting', '仅自己可见');
    expect(find.text('允许私信'), findsOneWidget);
    final home = tester.widget<Text>(
      find.byKey(const ValueKey('home-tab-setting-value'), skipOffstage: false),
    );
    for (final value in ['允许私信', '仅自己可见']) {
      expect(tester.widget<Text>(find.text(value)).style, home.style);
    }
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(api.profileWrites, [ProfileVisibility.private]);
    expect(api.writes, isEmpty);
    await choose(tester, 'dm-policy-setting', '禁止私信');
    expect(api.writes, [DmPolicy.none]);
    await tester.pumpWidget(const SizedBox.shrink());
    final reopened = _Sessions(user);
    await open(tester, api, user, sessions: reopened);
    expect(reopened.resolutions, 0);
    expect(api.privacyReads, 0);
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
  });
  testWidgets('本机读取失败无提示，两项权限仍可直接选择', (tester) async {
    final api = _Api()..failLocalRead = true;
    await open(tester, api, _Identity());
    expect(find.text('允许私信'), findsOneWidget);
    expect(find.text('公开可见'), findsOneWidget);
    expect(find.text('暂不可用'), findsNothing);
    expect(api.privacyReads, 0);
    expect(find.byType(SnackBar), findsNothing);
    await choose(tester, 'dm-policy-setting', '禁止私信');
    await choose(tester, 'profile-visibility-setting', '仅自己可见');
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(api.writes, [DmPolicy.none]);
    expect(api.profileWrites, [ProfileVisibility.private]);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('同一 CID 换钱包后沿用隐私回执，普通进页只读本机', (tester) async {
    final api = _Api(), user = _Identity(), revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    final sessions = _Sessions(user);
    await open(tester, api, user, sessions: sessions, revision: revision);
    await choose(tester, 'dm-policy-setting', '禁止私信');
    await choose(tester, 'profile-visibility-setting', '仅自己可见');

    final resolutions = sessions.resolutions;
    user.account = '0x${'22' * 32}';
    revision.value++;
    await tester.pumpAndSettle();
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(sessions.resolutions, resolutions);
    expect(api.privacyReads, 0);

    await choose(tester, 'dm-policy-setting', '我关注的');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((key) => key.startsWith('privacy.')), hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    final reopened = _Sessions(user);
    user.account = testMlsAccountId;
    await open(tester, api, user, sessions: reopened);
    expect(find.text('我关注的'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(find.text('—'), findsNothing);
    expect(reopened.resolutions, 0);
    expect(api.privacyReads, 0);
  });

  testWidgets('同一身份的旧钱包回执冲突时，有效保存后收敛为一份', (tester) async {
    final user = _Identity()..account = '0x${'22' * 32}';
    final api = _Api()
      ..value = DmPolicy.none
      ..visibility = ProfileVisibility.private;
    String key(String account) => 'privacy.${jsonEncode([
      user.cid, 'fixture-chain', testMlsGenesisHash, account,
    ])}';
    SharedPreferences.setMockInitialValues({
      key(testMlsAccountId):
          '{"is_ok":true,"dm_policy":"following","profile_visibility":"followers"}',
      key(user.account):
          '{"is_ok":true,"dm_policy":"none","profile_visibility":"private"}',
    });
    await open(tester, api, user);
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), containsAll([key(testMlsAccountId), key(user.account)]));

    await choose(tester, 'dm-policy-setting', '相互关注的');
    expect(prefs.getKeys().where((key) => key.startsWith('privacy.')), hasLength(1));
    user.account = testMlsAccountId;
    await tester.pumpWidget(const SizedBox.shrink());
    final reopened = _Sessions(user);
    await open(tester, api, user, sessions: reopened);
    expect(find.text('相互关注的'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(reopened.resolutions, 0);
    expect(api.privacyReads, 0);
  });

  testWidgets('私信四档始终可选，保存失败无提示且保留选择', (tester) async {
    final api = _Api();
    await open(tester, api, _Identity());
    await choose(tester, 'dm-policy-setting', '我关注的');
    expect(api.value, DmPolicy.following);
    expect(find.text('我关注的'), findsOneWidget);
    await choose(tester, 'dm-policy-setting', '禁止私信');
    expect(api.value, DmPolicy.none);
    await choose(tester, 'dm-policy-setting', '我关注的');
    api.fail = true;
    await choose(tester, 'dm-policy-setting', '相互关注的');
    expect(find.text('相互关注的'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });
  testWidgets('主页四项始终可选，保存失败无提示且保留选择', (tester) async {
    final api = _Api();
    await open(tester, api, _Identity());
    for (final policy in [
      ProfileVisibility.private,
      ProfileVisibility.followers,
      ProfileVisibility.mutual,
      ProfileVisibility.public,
    ]) {
      await choose(tester, 'profile-visibility-setting', policy.label);
      expect(api.visibility, policy);
    }
    api.fail = true;
    await choose(tester, 'profile-visibility-setting', '仅自己可见');
    expect(api.visibility, ProfileVisibility.public);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });
  testWidgets('本机快照迟到不覆盖已保存的选择', (tester) async {
    final api = _Api()
      ..visibility = ProfileVisibility.private
      ..displayPending = Completer<PrivacySettings?>();
    await open(tester, api, _Identity());
    expect(api.privacyReads, 0);
    expect(find.text('允许私信'), findsOneWidget);
    expect(find.text('公开可见'), findsOneWidget);
    await choose(tester, 'dm-policy-setting', '禁止私信');
    api.displayPending!.complete(
      const PrivacySettings(
        dmPolicy: DmPolicy.all,
        profileVisibility: ProfileVisibility.public,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  for (final editDm in [true, false]) {
    testWidgets('仅修改一项且保存失败时，迟到快照补齐另一项（私信=$editDm）', (tester) async {
      final api = _Api()
        ..fail = true
        ..displayPending = Completer<PrivacySettings?>();
      await open(tester, api, _Identity());
      await choose(
        tester,
        editDm ? 'dm-policy-setting' : 'profile-visibility-setting',
        editDm ? '禁止私信' : '仅自己可见',
      );
      api.displayPending!.complete(
        const PrivacySettings(
          dmPolicy: DmPolicy.following,
          profileVisibility: ProfileVisibility.followers,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(editDm ? '禁止私信' : '我关注的'), findsOneWidget);
      expect(find.text(editDm ? '关注我的可见' : '仅自己可见'), findsOneWidget);
      expect(find.text('—'), findsNothing);
      expect(api.privacyReads, 0);
    });
  }

  testWidgets('保存未完成仍可连续选择，两项写入依次完成', (tester) async {
    final api = _Api()..pending = Completer<DmPolicy>();
    await open(tester, api, _Identity());
    await choose(tester, 'dm-policy-setting', '我关注的');
    await choose(tester, 'profile-visibility-setting', '仅自己可见');
    await choose(tester, 'dm-policy-setting', '禁止私信');
    expect(find.text('禁止私信'), findsOneWidget);
    expect(find.text('仅自己可见'), findsOneWidget);
    expect(api.writes, [DmPolicy.following]);
    api.pending!.complete(DmPolicy.following);
    await tester.pumpAndSettle();
    expect(api.writes, [DmPolicy.following, DmPolicy.none]);
    expect(api.profileWrites, [ProfileVisibility.private]);
    expect(api.value, DmPolicy.none);
    expect(api.visibility, ProfileVisibility.private);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('旧身份保存迟到不覆盖新身份', (tester) async {
    final api = _Api()..pending = Completer<DmPolicy>();
    final user = _Identity(), revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    await open(tester, api, user, revision: revision);
    await choose(tester, 'dm-policy-setting', '我关注的');
    user.cid = 'CN583-CTZN2-100000002-2026';
    revision.value++;
    await tester.pumpAndSettle();
    api.pending!.complete(DmPolicy.following);
    await tester.pumpAndSettle();
    expect(find.text('允许私信'), findsOneWidget);
    expect(find.text('公开可见'), findsOneWidget);
    expect(find.text('我关注的'), findsNothing);
  });
  Future<void> pullBlockedUsers(WidgetTester tester) async {
    final refresh = find.byType(RefreshIndicator);
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    await tester.drag(refresh, const Offset(0, 420));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('黑名单左滑解除后只更新原名单', (tester) async {
    const peer = 'CN583-CTZN2-100000002-2026';
    final api = _Api()..blocked.add(peer);
    await open(tester, api, _Identity());
    final entry = tile('blocked-users-setting');
    await Scrollable.ensureVisible(tester.element(entry));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(entry).dy,
      lessThan(tester.getTopLeft(tile('dm-policy-setting')).dy),
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(api.blockSessions, isEmpty);
    await pullBlockedUsers(tester);
    await tester.pumpAndSettle();
    await tester.drag(find.byKey(const ValueKey(peer)), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '解除拉黑'));
    await tester.pumpAndSettle();
    expect(api.blockWrites, [(peer, false)]);
    expect(find.text(peer), findsNothing);
    expect(find.text('黑名单为空'), findsOneWidget);
  });

  testWidgets('黑名单503保留失败，用户重试恢复且不刷新会话', (tester) async {
    final identity = _Identity(),
        api = _Api()
          ..blockErrors.add(
            const SquareApiException('fixture', statusCode: 503),
          );
    final sessions = _Sessions(identity);
    await open(tester, api, identity, sessions: sessions);
    await Scrollable.ensureVisible(
      tester.element(tile('blocked-users-setting')),
    );
    await tester.tap(tile('blocked-users-setting'));
    await tester.pumpAndSettle();
    expect(sessions.resolutions, 0);
    expect(api.blockSessions, isEmpty);
    await pullBlockedUsers(tester);
    await tester.pumpAndSettle();
    expect(find.text('黑名单读取失败，请重试'), findsOneWidget);
    expect(find.text('黑名单为空'), findsNothing);
    expect(sessions.refreshes, 0);
    expect(api.blockSessions, ['synthetic-0']);
    await pullBlockedUsers(tester);
    await tester.pumpAndSettle();
    expect(find.text('黑名单为空'), findsOneWidget);
    expect(sessions.refreshes, 0);
    expect(api.blockSessions, ['synthetic-0', 'synthetic-0']);
  });
  for (final repeat in [false, true]) {
    testWidgets('黑名单401最多刷新一次，重复拒绝=$repeat', (tester) async {
      final identity = _Identity(), api = _Api();
      api.blockErrors.add(const SquareApiException('fixture', statusCode: 401));
      if (repeat) {
        api.blockErrors.add(
          const SquareApiException('fixture', statusCode: 401),
        );
      }
      final sessions = _Sessions(identity);
      await open(tester, api, identity, sessions: sessions);
      await Scrollable.ensureVisible(
        tester.element(tile('blocked-users-setting')),
      );
      await tester.tap(tile('blocked-users-setting'));
      await tester.pumpAndSettle();
      expect(sessions.resolutions, 0);
      await pullBlockedUsers(tester);
      await tester.pumpAndSettle();
      expect(sessions.refreshes, 1);
      expect(api.blockSessions, ['synthetic-0', 'synthetic-1']);
      expect(find.text(repeat ? '黑名单读取失败，请重试' : '黑名单为空'), findsOneWidget);
    });
  }
  testWidgets('黑名单身份切换后丢弃在途旧名单', (tester) async {
    final identity = _Identity(),
        api = _Api()..blockPending = Completer<Set<String>>();
    final revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);
    await open(tester, api, identity, revision: revision);
    await Scrollable.ensureVisible(
      tester.element(tile('blocked-users-setting')),
    );
    await tester.tap(tile('blocked-users-setting'));
    await tester.pumpAndSettle();
    expect(api.blockSessions, isEmpty);
    await pullBlockedUsers(tester);
    expect(api.blockSessions, ['synthetic-0']);
    revision.value++;
    api.blockPending!.complete({'CN583-CTZN2-100000002-2026'});
    await tester.pumpAndSettle();
    expect(find.text('身份已切换，请返回'), findsOneWidget);
    expect(find.text('CN583-CTZN2-100000002-2026'), findsNothing);
  });
  test('黑名单完整翻页后合并，损坏回执失败而非空名单', () async {
    final session = (await _Sessions(_Identity()).resolveSession()).session!;
    const first = 'CN100-CTZN2-100000001-2026',
        last = 'CN200-CTZN2-100000002-2026';
    final cursors = <String?>[];
    var invalid = false;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        cursors.add(request.url.queryParameters['cursor']);
        return http.Response(
          jsonEncode(
            invalid
                ? {'is_ok': true, 'items': null}
                : {
                    'is_ok': true,
                    'items': [cursors.length == 1 ? first : last],
                    'next_cursor': cursors.length == 1 ? first : null,
                  },
          ),
          200,
        );
      }),
    );
    addTearDown(api.close);
    expect(await api.blockedUsers(session, refresh: true), {first, last});
    expect(cursors, [null, first]);
    invalid = true;
    await expectLater(
      api.blockedUsers(session, refresh: true),
      throwsA(isA<SquareApiException>()),
    );
    expect(api.isBlocked(session.cidNumber, first), isTrue);
  });
  test('名单读一次，拉黑与解除只提交空正文并更新本机名单', () async {
    const peer = 'CN583-CTZN2-100000002-2026';
    final resolver = _Sessions(_Identity());
    final session = (await resolver.resolveSession()).session!;
    final calls = <String>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        calls.add(request.method);
        expect(request.body, isEmpty);
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({'is_ok': true, 'items': [], 'next_cursor': null}),
            200,
          );
        }
        expect(request.url.path, '/api/citizenserve/8964/blocks/$peer');
        return http.Response(
          jsonEncode({'is_ok': true, 'blocked': request.method == 'PUT'}),
          200,
        );
      }),
    );
    addTearDown(api.close);
    expect(await api.blockedUsers(session), isEmpty);
    await api.setBlocked(session, peer, true);
    expect(api.isBlocked(session.cidNumber, peer), isTrue);
    expect(await api.blockedUsers(session), {peer});
    await api.setBlocked(session, peer, false);
    expect(api.isBlocked(session.cidNumber, peer), isFalse);
    expect(calls, ['GET', 'PUT', 'DELETE']);
  });

  test('隐私API严格解析两项，部分提交不附带另一项', () async {
    final sessions = _Sessions(_Identity());
    final session = (await sessions.resolveSession()).session!;
    final requests = <http.Request>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'dm_policy': request.method == 'PUT' ? 'mutual' : 'none',
            'profile_visibility': request.method == 'PUT'
                ? (jsonDecode(request.body)['profile_visibility'] ?? 'public')
                : 'public',
          }),
          200,
        );
      }),
    );
    addTearDown(api.close);
    expect((await api.fetchPrivacy(session)).dmPolicy, DmPolicy.none);
    expect(
      (await api.savePrivacy(session, dmPolicy: DmPolicy.mutual)).dmPolicy,
      DmPolicy.mutual,
    );
    expect(requests.map((r) => r.method), ['GET', 'PUT']);
    expect(requests.every((r) => r.url.path == '/api/citizenserve/user/privacy'), isTrue);
    expect(jsonDecode(requests.last.body), {'dm_policy': 'mutual'});
    await api.savePrivacy(
      session,
      profileVisibility: ProfileVisibility.private,
    );
    expect(jsonDecode(requests.last.body), {'profile_visibility': 'private'});
  });

  test('主页预检只请求准确access路径，缺失隐私字段不回退公开', () async {
    final session = (await _Sessions(_Identity()).resolveSession()).session!;
    final requests = <http.Request>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode({'is_ok': true}), 200);
      }),
    );
    addTearDown(api.close);
    await api.requireProfileAccess(session.cidNumber, session);
    expect(
      requests.single.url.path,
      '/api/citizenserve/user/profiles/${session.cidNumber}/access',
    );
    await expectLater(
      api.fetchPrivacy(session),
      throwsA(isA<SquareApiException>()),
    );
  });
}

// 验证首页偏好持久化、同款布局及保存失败保留原状态。 / Verify the persistence of the homepage preferences, the same layout and the failure of saving to keep the original state.

void _registerHome() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();

  late Directory records;
  setUp(() async {
    final temporary = await Directory.systemTemp.createTemp(
      'home_setting_records_',
    );
    records = Directory(await temporary.resolveSymbolicLinks());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, (call) async {
          if (call.method == 'prepareRecords') return records.path;
          if (call.method == 'compareRecords') {
            final args = (call.arguments as Map).cast<String, dynamic>();
            final file = File('${records.path}/${args['name'] as String}');
            final current = await file.exists()
                ? await file.readAsString()
                : null;
            if (current != args['expected']) return false;
            await file.writeAsString(args['next'] as String, flush: true);
            return true;
          }
          return null;
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, null);
    await records.delete(recursive: true);
  });

  Future<void> pumpUntilSettingVisible(WidgetTester tester) async {
    for (
      var i = 0;
      i < 40 &&
          !tester.any(find.byKey(const ValueKey('home-tab-setting-switch')));
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.ensureVisible(
      find.byKey(const ValueKey('home-tab-setting-tile')),
    );
    await tester.pumpAndSettle();
  }

  test('UserIsar 首页偏好缺省为广场并可原子往返', () async {
    expect(await UserIsar.instance.readLanguageCode(), isNull);
    await UserIsar.instance.writeLanguageCode('en');
    expect(await UserIsar.instance.readLanguageCode(), 'en');
    await UserIsar.instance.writeLanguageCode(null);
    expect(await UserIsar.instance.readLanguageCode(), isNull);
    expect(await UserIsar.instance.readOpenChatOnLaunch(), isFalse);
    await UserIsar.instance.writeOpenChatOnLaunch(true);
    expect(await UserIsar.instance.readOpenChatOnLaunch(), isTrue);
    await UserIsar.instance.writeOpenChatOnLaunch(false);
    expect(await UserIsar.instance.readOpenChatOnLaunch(), isFalse);
  });

  testWidgets('首页设置位于安全和关于之间并同行显示广场与同款 Switch', (tester) async {
    // 新增隐私分组后使用足够长的视口，继续同时核对三个分组的实际几何顺序。 / After adding the privacy grouping, use a sufficiently long viewport to continue to check the actual geometric order of the three groups at the same time.
    tester.view.physicalSize = const Size(411, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      TestLanguageApp(
        home: SettingsPage(
          homeTabPreferenceReader: () async => false,
          homeTabPreferenceWriter: (_) async {},
        ),
      ),
    );
    await pumpUntilSettingVisible(tester);

    final languageTile = find.byKey(const ValueKey('language-setting-tile'));
    expect(languageTile, findsOneWidget);
    expect(find.byIcon(Icons.translate_rounded), findsOneWidget);
    expect(find.byIcon(Icons.language_rounded), findsOneWidget);
    expect(
      tester.getTopLeft(languageTile).dy,
      greaterThan(tester.getTopLeft(find.text('首页设置')).dy),
    );
    final dropdown = tester.widget<DropdownButton<String?>>(
      find.byKey(const ValueKey('language-setting-dropdown')),
    );
    final sharedCard = find.byKey(
      const ValueKey('home-language-settings-card'),
    );
    expect(
      find.descendant(of: sharedCard, matching: languageTile),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sharedCard,
        matching: find.byKey(const ValueKey('home-tab-setting-tile')),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(languageTile).height,
      closeTo(
        tester
            .getSize(find.byKey(const ValueKey('home-tab-setting-tile')))
            .height,
        0.01,
      ),
    );
    expect(
      dropdown.menuMaxHeight,
      AppLayout.scaled(tester.element(languageTile), 700),
    );
    expect(
      dropdown.borderRadius,
      BorderRadius.circular(AppLayout.scaledValue(AppTheme.radiusLg)),
    );
    final arrow = dropdown.icon as Icon;
    expect(arrow.icon, Icons.chevron_right);
    expect(
      find.descendant(
        of: languageTile,
        matching: find.byIcon(Icons.arrow_drop_down),
      ),
      findsNothing,
    );
    expect(dropdown.items!.length, Language.supportedLocales.length + 1);
    expect(
      dropdown.items!.skip(1).map((item) => item.value),
      Language.menuLocales.map((locale) => locale.toLanguageTag()),
    );
    expect(dropdown.items![1].value, 'zh');
    expect(dropdown.value, isNull);
    expect(find.text('应用'), findsOneWidget);
    expect(find.byIcon(Icons.apps_rounded), findsOneWidget);
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('application-settings-title')))
          .dy,
      lessThan(tester.getTopLeft(sharedCard).dy),
    );
    final centre = tester
        .getCenter(find.byKey(const ValueKey('language-setting-label')))
        .dy;
    expect(
      tester.getCenter(find.byKey(const ValueKey('language-setting-value'))).dy,
      closeTo(centre, 0.01),
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('language-setting-arrow'))).dy,
      closeTo(centre, 0.01),
    );
    expect(
      tester.getCenter(find.byIcon(Icons.translate_rounded)).dy,
      closeTo(centre, 0.01),
    );

    final homeSetting = find.text('首页设置');
    final tileFinder = find.byKey(const ValueKey('home-tab-setting-tile'));
    final switchFinder = find.byKey(const ValueKey('home-tab-setting-switch'));
    expect(homeSetting, findsOneWidget);
    expect(
      find.byKey(const ValueKey('home-tab-setting-value')),
      findsOneWidget,
    );
    expect(find.text('广场'), findsOneWidget);
    expect(tester.widget<Switch>(switchFinder).value, isFalse);
    expect(
      tester.getCenter(homeSetting).dy,
      closeTo(tester.getCenter(switchFinder).dy, 1),
    );
    expect(
      tester.getTopLeft(homeSetting).dy,
      greaterThan(tester.getTopLeft(find.text('安全')).dy),
    );
    expect(
      tester.getTopLeft(homeSetting).dy,
      lessThan(tester.getTopLeft(find.text('关于')).dy),
    );
    // 首页设置与“我的”主页的“设置”入口共享唯一行高令牌，任何屏幕倍率都不得分叉。 / The home page settings share the only line-high token with the "Settings" entrance of the "My" homepage, and no screen magnification will be forked.
    final tileContext = tester.element(tileFinder);
    expect(
      tester.getSize(tileFinder).height,
      closeTo(AppLayout.serviceEntryHeight(tileContext), 0.01),
    );
  });

  testWidgets('网络搜索弹层读取195国，保留真实SDK网络与启用限制', (tester) async {
    // 用真实 SDK 测试会话加载国家目录，原生初始化在虚拟时钟之外完成。
    await tester.runAsync(() async {
      await openTestSdk();
    });
    tester.view.physicalSize = const Size(411, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final network = TestSdkBoundary.network('CN');
    final countries = CitizenSdk.networks();
    expect(countries, hasLength(195));
    expect(countries.where((v) => v.enabled).map((v) => v.countryCode), ['CN']);
    final language = AppLanguage.instance.selectedTag;
    Widget page({bool large = false}) => Provider<CitizenNetwork>.value(
      value: network,
      child: TestLanguageApp(
        builder: large
            ? (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(2),
                  disableAnimations: true,
                ),
                child: child!,
              )
            : null,
        home: SettingsPage(
          homeTabPreferenceReader: () async => false,
          homeTabPreferenceWriter: (_) async {},
        ),
      ),
    );
    await tester.pumpWidget(page());
    await pumpUntilSettingVisible(tester);
    final row = find.byKey(const ValueKey('network-setting-tile'));
    final languageRow = find.byKey(const ValueKey('language-setting-tile'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(find.text('选择网络'), findsOneWidget);
    expect(find.text('中国公民链'), findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      greaterThan(tester.getTopLeft(languageRow).dy),
    );
    expect(tester.getSize(row).height, tester.getSize(languageRow).height);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-language-settings-card')),
        matching: row,
      ),
      findsOneWidget,
    );
    final centre = tester
        .getCenter(find.byKey(const ValueKey('network-setting-label')))
        .dy;
    for (final key in ['network-setting-value', 'network-setting-arrow']) {
      expect(
        tester.getCenter(find.byKey(ValueKey(key))).dy,
        closeTo(centre, 0.01),
      );
    }
    expect(
      tester.getCenter(find.byIcon(Icons.language_rounded)).dy,
      closeTo(centre, 0.01),
    );
    expect(
      find.byKey(const ValueKey('network-setting-dropdown')),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.arrow_drop_down)),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.byType(RotatedBox)),
      findsNothing,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('network-search-field'));
    expect(find.text('选择网络'), findsOneWidget);
    expect(find.text('请输入国家或编号搜索'), findsOneWidget);
    expect(
      tester
          .widget<SizedBox>(find.byKey(const ValueKey('network-picker')))
          .height,
      closeTo(1400 * 0.7 + 72, 0.01),
    );
    final list = find.byKey(const ValueKey('network-options'));
    final delegate =
        tester.widget<ListView>(list).childrenDelegate
            as SliverChildBuilderDelegate;
    expect(delegate.childCount, 195);
    final prefixes = <int>[];
    for (var i = 0; i < countries.length; i++) {
      final tile = delegate.builder(tester.element(list), i)! as ListTile;
      final code = (tile.key! as ValueKey<String>).value.substring(
        'network-option-'.length,
      );
      final country = countries.singleWhere((v) => v.countryCode == code);
      prefixes.add(country.cc58Format!);
      expect(tile.subtitle, isNull);
      expect(tile.minTileHeight, kMinInteractiveDimension);
      expect(
        tile.contentPadding,
        const EdgeInsetsDirectional.only(start: 16, end: 24),
      );
      expect(tile.horizontalTitleGap, 16);
      expect(tile.enabled, country.enabled);
      expect(tile.onTap == null, !country.enabled);
      expect(tile.trailing != null, code == 'CN');
      final asset =
          'packages/language/flags/${code == 'CN' ? 'cn.png' : '${code.toLowerCase()}.svg'}';
      expect(
        (await rootBundle.load(asset)).lengthInBytes,
        greaterThan(0),
        reason: code,
      );
      if (code != 'CN') {
        await tester.runAsync(() async {
          final picture = await vg.loadPicture(SvgAssetLoader(asset), null);
          expect(picture.size.isEmpty, isFalse, reason: code);
          picture.picture.dispose();
        });
      }
    }
    expect(prefixes.take(4), [2027, 1, 2, 3]);
    expect(prefixes.skip(1), orderedEquals(prefixes.skip(1).toList()..sort()));
    final cn = find.byKey(const ValueKey('network-option-CN'));
    expect(find.text('中国公民链（#2027）'), findsOneWidget);
    expect(
      tester.getSize(
        find.descendant(of: cn, matching: find.byType(ClipRect)).first,
      ),
      const Size(20, 14),
    );
    await tester.enterText(search, '  uS  ');
    await tester.pumpAndSettle();
    final us = find.byKey(const ValueKey('network-option-US'));
    expect(us, findsOneWidget);
    expect(tester.widget<ListTile>(us).enabled, isFalse);
    await tester.tap(us, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(search, findsOneWidget);
    expect(tester.element(row).read<CitizenNetwork>(), same(network));
    await tester.enterText(search, '不存在的国家');
    await tester.pumpAndSettle();
    expect(find.text('未找到匹配网络'), findsOneWidget);
    await tester.enterText(search, '#2027');
    await tester.pumpAndSettle();
    expect(cn, findsOneWidget);
    expect(
      tester
          .widget<ListView>(find.byKey(const ValueKey('network-options')))
          .childrenDelegate
          .estimatedChildCount,
      1,
    );
    await tester.enterText(search, '中国');
    await tester.pumpAndSettle();
    expect(cn, findsOneWidget);
    await tester.tap(cn);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(tester.element(row).read<CitizenNetwork>(), same(network));
    expect(AppLanguage.instance.selectedTag, language);
    for (final size in [const Size(375, 812), const Size(812, 375)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page(large: true));
      for (var i = 0; i < 100 && find.text('安全').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text('安全'), findsOneWidget);
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(cn.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(search, 'CN');
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.tap(cn);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('语言下拉实际切换、保存并可恢复跟随系统', (tester) async {
    String? saved;
    await AppLanguage.instance.initialize(
      read: () async => null,
      write: (value) async => saved = value,
    );
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: AppLanguage.instance,
        builder: (_, _) => TestLanguageApp(
          locale: AppLanguage.instance.effectiveLocale,
          home: SettingsPage(
            homeTabPreferenceReader: () async => false,
            homeTabPreferenceWriter: (_) async {},
          ),
        ),
      ),
    );
    await pumpUntilSettingVisible(tester);
    final dropdown = find.byKey(const ValueKey('language-setting-dropdown'));
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('English').hitTestable(),
      160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('English').hitTestable());
    await tester.pumpAndSettle();
    expect(saved, 'en');
    expect(find.text('Language settings'), findsOneWidget);
    expect(find.text('Select network'), findsOneWidget);
    expect(AppLanguage.instance.selectedTag, 'en');
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Follow system language').hitTestable(),
      -160,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Follow system language').hitTestable());
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(AppLanguage.instance.selectedTag, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('打开后保存 true 并立即同行显示聊天', (tester) async {
    bool? savedValue;
    await tester.pumpWidget(
      TestLanguageApp(
        home: SettingsPage(
          homeTabPreferenceReader: () async => false,
          homeTabPreferenceWriter: (value) async => savedValue = value,
        ),
      ),
    );
    await pumpUntilSettingVisible(tester);

    await tester.tap(find.byKey(const ValueKey('home-tab-setting-switch')));
    await tester.pumpAndSettle();

    expect(find.text('聊天'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('home-tab-setting-switch')))
          .value,
      isTrue,
    );
    expect(savedValue, isTrue);
  });

  testWidgets('保存失败保持广场和关闭状态并给出重试提示', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: SettingsPage(
          homeTabPreferenceReader: () async => false,
          homeTabPreferenceWriter: (_) async => throw StateError('write fail'),
        ),
      ),
    );
    await pumpUntilSettingVisible(tester);

    await tester.tap(find.byKey(const ValueKey('home-tab-setting-switch')));
    await tester.pumpAndSettle();

    expect(find.text('广场'), findsOneWidget);
    expect(find.text('首页设置保存失败，请重试'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('home-tab-setting-switch')))
          .value,
      isFalse,
    );
  });
}

// 本产品偏好保存、失败隔离和页面刷新行为继续在产品测试中验证。
void _registerLanguagePreferences() {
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
          supportedLocales: Language.supportedLocales,
          localizationsDelegates: Language.delegates,
          home: Builder(
            builder: (context) =>
                Scaffold(body: Text(Language.of(context).setLanguage)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('设置语言'), findsOneWidget);
    for (final tag in Language.supportedLocales.map(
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
