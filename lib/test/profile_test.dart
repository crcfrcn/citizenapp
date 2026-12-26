import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_user/user.dart';
// 验证资料惰性读取和CID关注归属。 / Verify data inertial reading and CID attention attribution.

import 'package:citizen_citizen/directory.dart'
    show IsarPublicInstitutionStore, PublicInstitutionDto;
import '../../storage/test/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'dart:convert';
import 'dart:async';

import '../../chat/test/authentication.dart';

import 'dart:typed_data';

import 'package:provider/provider.dart';
import '../../system/test/sdk.dart';

import 'dart:io';

import 'package:citizen_system/sdk.dart';

import 'package:citizen_chain/service.dart';

import 'package:citizenapp/user.dart';



import 'package:citizen_system/theme.dart';

import 'package:flutter/material.dart';
import '../../system/test/language.dart';
import '../../user/test/member_fixtures.dart' show resourceAuthorizationFixture;
import '../../user/test/profile.dart' hide sampleProfile;
import '../../user/test/profile.dart' as fixtures;

void main() {
  MembershipHost.current = const UserMembershipHost();
  group('institution_follow_storage_test', _registerFollow);
  group('profile_page_lazy_chain_test', _registerProfile);
}

// 验证机构关注按CID隔离及合库后的无重入关联读取。 / The verification agency pays attention to the non-re-entry association reading after CID isolation and combined library.

void _registerFollow() {
  useIsolatedIsar();
  test('机构关注只按两个自然CID隔离，重复关注不重写且取消不串用户', () async {
    final store = IsarPublicInstitutionStore();
    const owner = 'R5-K3P1C1-N9-D4';
    const other = 'R5-K3P1C1-N8-D5';
    const target = 'R5-K3P1C1-N7-D6';
    await store.subscribe(owner, target);
    await store.subscribe(owner, target);
    await store.subscribe(other, target);
    expect(await store.isSubscribed(owner, target), isTrue);
    expect(await store.isSubscribed(other, target), isTrue);
    expect(await store.isSubscribed(target, owner), isFalse);
    await store.unsubscribe(owner, target);
    expect(await store.isSubscribed(owner, target), isFalse);
    expect(await store.isSubscribed(other, target), isTrue);
  });

  test('合库后机构与关注在同一读取回调中完成关联，不发生重入', () async {
    final store = IsarPublicInstitutionStore();
    await store.upsertInstitutions([
      const PublicInstitutionDto(
        cidNumber: 'synthetic-institution',
        fullName: '合成机构',
        shortName: '合成机构',
        fullNameZh: '合成机构',
        shortNameZh: '合成机构',
        fullNameEn: 'Synthetic Institution',
        shortNameEn: 'Synthetic Inst.',
        cidState: 'ACTIVE',
        provinceCode: 'ZS',
        cityCode: '001',
        orgCode: 'NRC',
        accountCount: 2,
      ),
    ]);
    await store.subscribe('synthetic-owner', 'synthetic-institution');
    final rows = await store.listSubscribed('synthetic-owner');
    expect(rows.map((row) => row.cidNumber), ['synthetic-institution']);
    expect(await store.listSubscribed('synthetic-other'), isEmpty);
  });
}

// 验证本人资料、徽章及会员页面按需读取和共享缓存。 / Verify that personal information, badges and member pages are read and shared cache on demand.

class _ReadyBusinessGate implements CidBusinessGate {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  @override
  Future<CidBusinessDecision> resolve() async =>
      const CidBusinessDecision(CidBusinessStatus.ready, cidNumber: _cidNumber);
}

CitizenProfile sampleProfile({
  String displayName = '轻节点',
  String? avatarKey,
  String? bannerKey,
}) => CitizenProfile.fromJson(
  fixtures
      .sampleProfile(
        displayName: displayName,
        avatarKey: avatarKey,
        bannerKey: bannerKey,
      )
      .toJson()
    ..['cid_number'] = _cidNumber,
);

late TestCitizenSdkHarness _sdkHarness;

const _cidNumber = 'CN220-CTZN2-198805200-2026';

final _testWallet = CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 1,
  accountIndex: 0,
  cc58Address: 'wallet_profile_test',
  accountId:
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  name: '测试钱包',
  createdAtMillis: BigInt.one,
  isDefault: true,
);

/// 身份账户缓存 fake：直接返回已缓存 CID 快照，验证离线读取不会启动轻节点。 / Identity account cache fake: directly return the cached CID snapshot to verify that offline reading will not start the light node.
class _CachedIdentityCache implements CurrentUserContext {
  _CachedIdentityCache({this.chainId});

  final String? chainId;

  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 1,
      accountIndex: 0,
      accountId:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      cc58Address: 'wallet_profile_test',
      name: '默认账户',
      createdAtMillis: BigInt.one,
      isDefault: true,
    ),
    binding: IdentityBinding(
      genesisHash: '0x${'11' * 32}',
      chainId: chainId,
      cidNumber: _cidNumber,
      accountId:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',

    ),
  );
  @override
  Future<String?> accountId() async =>
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeWallet extends TestWalletReads {
  _FakeWallet(this.wallet);

  CitizenWalletStateAccount? wallet;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: [?wallet],
        ),
      );
}

class _TrackedIdentityCache extends _CachedIdentityCache {
  _TrackedIdentityCache(this.reads);

  final List<String> reads;

  @override
  Future<CurrentUser?> resolve() {
    reads.add('identity');
    return super.resolve();
  }
}

class _ProfileAccountSecurity extends Fake implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
}

class _UnboundLocalUser extends _CachedIdentityCache {
  @override
  Future<CurrentUser?> resolve() async =>
      CurrentUser(account: _testWallet, binding: null);
}

class _PendingLocalUser extends _CachedIdentityCache {
  final pending = Completer<CurrentUser?>();

  @override
  Future<CurrentUser?> resolve() => pending.future;
}

class _UnregisteredLocalUser extends _CachedIdentityCache {
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: _testWallet,
    binding: null,
    verifiedUnregistered: true,
  );
}

class _UnregisteredBadgeStore extends _FakeIdentityBadgeSnapshotStore {
  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async =>
      IdentityBadgeSnapshot(
        cidNumber: '',
        cidLevel: 'visitor',
        updatedAt: 1,
        accountId: accountId,
        verified: true,
      );
}

class _VerifiedLocalBadgeStore extends _FakeIdentityBadgeSnapshotStore {
  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async =>
      IdentityBadgeSnapshot(
        cidNumber: _cidNumber,
        cidLevel: 'visitor',
        updatedAt: 1,
        accountId: accountId,
        verified: true,
        identity: CitizenIdentityChainSnapshot(
          cidNumber: _cidNumber,
          accountId: Uint8List.fromList(List.filled(32, 0xaa)),

          votingIdentity: null,
        ),
      );
}

class _SavedUserCode extends RegistrationStore {
  String? chainId = 'citizenchain-cn';

  @override
  Future<String?> readUserCode(IdentityBinding binding) async {
    final chain = chainId;
    if (chain == null) return null;
    return jsonEncode({
      'p': 'QR_V1',
      'k': 3,
      'b': {
        'c': binding.cidNumber,
        'chain_id': chain,
        'genesis_hash': binding.genesisHash,
      },
    });
  }
}

class _RefreshIdentity extends Fake implements MyIdService {
  _RefreshIdentity(this.result);
  final MyIdState result;
  int checks = 0;
  @override
  Future<MyIdState> refreshFinalizedState() async {
    checks++;
    return result;
  }
}

class _ForbiddenSessionProvider extends FakeSessionProvider {
  @override
  Future<SquareSession?> registerCurrentDevice({
    String? expectedAccountId, UserRegistrationChain? createUser,
  }) async {
    calls++;
    throw StateError('未登记用户不得发起设备授权');
  }

  _ForbiddenSessionProvider() : super(null, citizenId: _cidNumber);
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    throw StateError('普通进入不得建立远端会话');
  }

  @override
  Future<SquareSession?> ensureSessionForAccountId(
    String accountId, {
    bool allowWalletAuthorization = true,
  }) async {
    calls++;
    throw StateError('用户码入口不得建立远端会话');
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    calls++;
    throw StateError('普通进入不得验证远端身份');
  }
}

class _BadgeDeviceRegistration extends Fake implements AccountSecurityService {
  _BadgeDeviceRegistration(this.registrar);

  final MlsDeviceRegistrar registrar;
  final signature = '0x${'ab' * 64}';
  int signCalls = 0;

  @override
  final revision = ValueNotifier<int>(0);

  @override
  Future<void> registerMlsDeviceForBinding(
    IdentityBinding binding, {
    UserRegistrationChain? createUser,
    bool userInitiated = false,
  }) => registrar.register(
    user: binding.userIdentity!,
    accountId: binding.accountId,
    createUser: createUser,
    signBinding: ({
      required payload,
      required signingMessage,
      required publicKey,
      required issuedAtMillis,
    }) async {
      signCalls++;
      expect(signingMessage, hasLength(32));
      return signature;
    },
  );
}

class _FakeIdentityBadgeSnapshotStore extends IdentityBadgeSnapshotStore {
  int readCalls = 0;

  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async =>
      null;

  @override
  Future<IdentityBadgeSnapshot?> read(String cidNumber) async {
    readCalls += 1;
    return IdentityBadgeSnapshot(
      cidNumber: cidNumber,
      cidLevel: 'candidate',
      updatedAt: 1,
    );
  }
}

class _FakeSquareApi extends SquareApiClient {
  int membershipCalls = 0;

  @override
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async {
    membershipCalls += 1;
    return const SquareResourceAuthorization(
      allowed: false,
      validUntil: 9999999999999,
    );
  }
}

class _ActiveMembershipSquareApi extends SquareApiClient {
  @override
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async {
    return const SquareResourceAuthorization(
      allowed: false,
      validUntil: 9999999999999,
    );
  }
}

class _StaticProfileMediaCache extends CitizenProfileMediaCache {
  _StaticProfileMediaCache({
    required this.avatarPath,
    required this.bannerPath,
  });

  final String avatarPath;
  final String bannerPath;

  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async =>
      CitizenProfileMediaSnapshot(
        avatarPath: avatarPath,
        bannerPath: bannerPath,
      );

  @override
  Future<CitizenProfileMediaSnapshot> refresh({
    required CitizenProfile profile,
    required String? avatarUrl,
    required String? bannerUrl,
    required http.Client client,
  }) => read(profile);
}

class _ConfirmedMembershipSnapshotService implements SubscriptionService {
  int authorizeCalls = 0;
  @override
  Future<SquareMembershipState?> readDisplay(
    ServiceUserIdentity user,
    String accountId,
  ) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _registerProfile() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CitizenProfileApi.resetEntryRefreshMemory();
  });
  _sdkHarness = TestCitizenSdkHarness();

  Future<FakeProfileApi> showMyBackground(
    WidgetTester tester,
    _FakeWallet wallet,
    CurrentUserContext user,
    _ForbiddenSessionProvider session, {
    CitizenProfile? cachedProfile,
    TargetPlatform? platform,
  }) async {
    final profile = cachedProfile ?? sampleProfile();
    final api = FakeProfileApi(profile, throwOnProfile: true);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: TestLanguageApp(
            theme: platform == null ? null : ThemeData(platform: platform),
            home: MyTab(
              walletStateReader: wallet.getWalletState,
              currentUserContext: user,
              badgeSnapshotStore: _UnregisteredBadgeStore(),
              profileCache: FakeProfileCache(profile),
              profileApi: api,
              sessionProvider: session,
              subscriptionService: _ConfirmedMembershipSnapshotService(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  Future<void> tapBackground(WidgetTester tester) => tester.tapAt(
    tester.getTopLeft(find.byKey(const ValueKey('my-profile-background'))) +
        const Offset(20, 100),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform 单击本人头像立即打开完整主页，只读本机', (tester) async {
      final user = _PendingLocalUser();
      final sessions = _ForbiddenSessionProvider();
      final api = await showMyBackground(
        tester,
        _FakeWallet(_testWallet),
        user,
        sessions,
        platform: platform,
        cachedProfile: fixtures.sampleProfile(
          cidNumber: _cidNumber,
          displayName: '本机主页资料',
        ),
      );

      await tester.tap(find.byType(ProfileAvatar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(UserProfilePage), findsOneWidget);
      final header = find.byType(ProfileHeaderCard);
      expect(header, findsOneWidget);
      for (final tab in ['posts', 'campaign', 'videos', 'articles']) {
        expect(find.byKey(ValueKey('profile-tab-$tab')), findsOneWidget);
      }
      expect(tester.widget<ProfileHeaderCard>(header).profile, isNull);

      user.pending.complete(await _CachedIdentityCache().resolve());
      await tester.pumpAndSettle();
      expect(find.byType(UserProfilePage), findsOneWidget);
      expect(
        tester.widget<ProfileHeaderCard>(header).profile?.displayName,
        '本机主页资料',
      );
      expect(sessions.calls, 0);
      expect(api.calls, 0);
    });
  }

  testWidgets('无默认钱包也立即打开本人主页结构', (tester) async {
    final session = _ForbiddenSessionProvider();
    await showMyBackground(tester, _FakeWallet(null), _UnboundLocalUser(), session);
    await tapBackground(tester);
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-tab-posts')), findsOneWidget);
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    expect(session.calls, 0);
  });

  testWidgets('本人主页先绘制结构，身份回读只更新数据', (tester) async {
    final user = _PendingLocalUser();
    final session = _ForbiddenSessionProvider();
    await showMyBackground(tester, _FakeWallet(_testWallet), user, session);
    await tapBackground(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-tab-posts')), findsOneWidget);
    expect(session.calls, 0);

    user.pending.complete(await _CachedIdentityCache().resolve());
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(
      tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard)).cidNumber,
      _cidNumber,
    );
    expect(session.calls, 0);
  });

  testWidgets('回读身份期间切换默认钱包，旧身份不进入已打开的主页', (tester) async {
    final wallet = _FakeWallet(_testWallet);
    final user = _PendingLocalUser();
    final session = _ForbiddenSessionProvider();
    await showMyBackground(tester, wallet, user, session);
    await tapBackground(tester);
    await tester.pump();
    wallet.wallet = CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 1,
      accountIndex: 1,
      accountId: '0x${'bb' * 32}',
      cc58Address: 'other-wallet',
      name: '另一个测试账户',
      createdAtMillis: BigInt.one,
      isDefault: true,
    );
    user.pending.complete(await _CachedIdentityCache().resolve());
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(find.textContaining(_cidNumber), findsNothing);
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    expect(session.calls, 0);
  });

  testWidgets('我的下拉对已核实未注册的首位钱包不建会话、不报错', (tester) async {
    final session = _ForbiddenSessionProvider();
    await showMyBackground(tester, _FakeWallet(_testWallet), _UnregisteredLocalUser(), session);
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(session.calls, 0);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('未注册时点击背景保留主页结构，等待本机身份', (tester) async {
    final session = _ForbiddenSessionProvider();
    await showMyBackground(tester, _FakeWallet(_testWallet), _UnregisteredLocalUser(), session);
    await tapBackground(tester);
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-tab-posts')), findsOneWidget);
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    expect(session.calls, 0);
  });

  testWidgets('本地展示CID绑定尚未恢复仍显示本人资料，分类不抢跑会话', (tester) async {
    final session = _ForbiddenSessionProvider();
    final api = FakeProfileApi(
      sampleProfile(),
      throwOnProfile: true,
      throwOnAuthorPosts: true,
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CidBusinessGate>.value(
          value: _ReadyBusinessGate(),
          child: Provider<CitizenSdk>.value(
            value: _sdkHarness.sdk,
            child: TestLanguageApp(
              home: MyTab(
                walletStateReader: _FakeWallet(_testWallet).getWalletState,
                currentUserContext: _UnboundLocalUser(),
                badgeSnapshotStore: _VerifiedLocalBadgeStore(),
                profileCache: FakeProfileCache(sampleProfile()),
                profileApi: api,
                sessionProvider: session,
                subscriptionService: _ConfirmedMembershipSnapshotService(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final background = find.byKey(const ValueKey('my-profile-background'));
    await tester.tapAt(tester.getTopLeft(background) + const Offset(20, 100));
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsOneWidget);
    for (final tab in ['campaign', 'videos', 'articles', 'posts']) {
      await tester.tap(find.byKey(ValueKey('profile-tab-$tab')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byIcon(Icons.chevron_left).first);
    await tester.pumpAndSettle();
    expect(find.byType(UserProfilePage), findsNothing);
    expect(session.calls, 0);
    expect(api.calls, 0);
    expect(api.authorPostCalls, 0);
    expect(api.localPostCalls, 0);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });
  testWidgets('我的页面只读徽章快照且不启动轻节点', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(411, 914);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final snapshotStore = _FakeIdentityBadgeSnapshotStore();
    final wallet = _testWallet;
    final codeStore = _SavedUserCode();
    final sessions = _ForbiddenSessionProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenNetwork>.value(value: testCitizenNetwork),
          Provider<RegistrationStore>.value(value: codeStore),
        ],
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: TestLanguageApp(
            theme: AppTheme.lightTheme,
            home: MyTab(
              walletStateReader: _FakeWallet(wallet).getWalletState,
              currentUserContext: _CachedIdentityCache(
                chainId: codeStore.chainId,
              ),
              badgeSnapshotStore: snapshotStore,
              profileCache: FakeProfileCache(sampleProfile()),
              sessionProvider: sessions,
              subscriptionService: _ConfirmedMembershipSnapshotService(),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(IdentityBadge), findsOneWidget);
    expect(snapshotStore.readCalls, 1);
    expect(find.text('竞选身份'), findsOneWidget);
    expect(find.text('钱包'), findsOneWidget);
    expect(find.text('管理账户'), findsOneWidget);
    expect(find.text('身份'), findsOneWidget);
    expect(find.text('注册与查看'), findsOneWidget);
    expect(find.text('个人服务'), findsOneWidget);
    expect(find.text('会员｜订阅'), findsOneWidget);
    expect(find.text('创作者'), findsOneWidget);
    expect(find.text('通讯录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('my-header-status-bar-scrim')),
      findsOneWidget,
    );
    final creatorTop = tester.getTopLeft(find.text('创作者')).dy;
    final contactsTop = tester.getTopLeft(find.text('通讯录')).dy;
    final membershipTop = tester.getTopLeft(find.text('会员｜订阅')).dy;
    expect(creatorTop, lessThan(contactsTop));
    expect(contactsTop, lessThan(membershipTop));
    expect(
      tester.getSize(find.byKey(const ValueKey('my-primary-entry-钱包'))).height,
      AppLayout.primaryEntryHeight,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('my-primary-entry-身份'))).height,
      AppLayout.primaryEntryHeight,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('my-service-entry-创作者'))).height,
      AppLayout.serviceRowHeight,
    );

    final userCodeButton = find.byKey(
      const ValueKey('my-header-user-code-button'),
    );
    final profileChevron = find.byKey(const ValueKey('my-profile-chevron'));
    expect(userCodeButton, findsOneWidget);
    expect(profileChevron, findsOneWidget);
    expect(
      (tester.getCenter(userCodeButton).dx -
              tester.getCenter(profileChevron).dx)
          .abs(),
      lessThan(0.01),
    );
    final userCodeIconRect = tester.getRect(
      find.byIcon(Icons.qr_code_2_rounded),
    );
    final myTitleRect = tester.getRect(find.text('我的'));
    // 验收比较可见图标顶部与文字底部，而不是再次用两个顶部位置糊弄。 / The acceptance comparison shows the top of the icon and the bottom of the text, instead of fooling around with the two top positions again.
    expect(userCodeIconRect.top, greaterThanOrEqualTo(myTitleRect.bottom));
    expect(
      userCodeIconRect.top - myTitleRect.bottom,
      closeTo(AppLayout.scaledValue(1), 0.5),
    );

    final sessionCalls = sessions.calls;
    await tester.tap(userCodeButton);
    await tester.pumpAndSettle();
    expect(find.byType(UserQrPage), findsOneWidget);
    expect(find.widgetWithText(AppBar, '我的用户码'), findsOneWidget);
    expect(sessions.calls, sessionCalls);

    Navigator.of(tester.element(find.byType(UserQrPage))).pop();
    await tester.pumpAndSettle();
    for (final chain in [null, 'different-chain']) {
      codeStore.chainId = chain;
      await tester.tap(userCodeButton);
      await tester.pumpAndSettle();
      expect(find.byType(UserQrPage), findsNothing);
      expect(sessions.calls, sessionCalls);
    }

    codeStore.chainId = 'citizenchain-cn';
    await tester.tap(profileChevron);
    await tester.pumpAndSettle();
    final profileCalls = sessions.calls;
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用户码'));
    await tester.pumpAndSettle();
    expect(find.byType(UserQrPage), findsOneWidget);
    expect(sessions.calls, profileCalls);

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  for (final scenario in [
    'device_not_registered',
    'cid_binding_changed',
    'invalid_mls_proof',
    'profile_failure',
    'member_failure',
    'chain_failure',
    'other_cid',
  ]) {
    testWidgets('我的主动刷新 $scenario 核验身份、登记授权次数及独立刷新结果', (tester) async {
      final code = scenario.endsWith('_failure')
          ? 'cid_binding_changed'
          : scenario;
      final identity = _RefreshIdentity(
        MyIdState(
          tier: MyIdTier.visitor,
          cidNumber: scenario == 'other_cid' ? 'another' : _cidNumber,
          status: scenario == 'chain_failure'
              ? MyIdStatus.queryFailed
              : MyIdStatus.normal,
        ),
      );
      final currentUser = _CachedIdentityCache(chainId: 'fixture-chain');
      final binding = (await currentUser.resolve())!.binding!;
      final user = binding.userIdentity!;
      final authentication = FakeMlsAuthentication(
        cidNumber: user.cidNumber,
        accountId: binding.accountId,
        chainId: user.chainId,
        genesisHash: user.genesisHash,
      );
      final profile = sampleProfile(displayName: '服务端昵称');
      final profilePath = '/api/citizenserve/user/profiles/${user.cidNumber}';
      final requests = <String>[];
      var registered = false;
      late final _BadgeDeviceRegistration security;
      final api = SquareApiClient(
        baseUrl: 'https://fixture.test/api/citizenserve',
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/api/citizenserve/user/sessions') {
            requests.add(registered ? '新会话' : '未登记会话');
            if (!registered) {
              return http.Response('{"error_code":"$code"}', 401);
            }
            return http.Response(
              jsonEncode(
                fakeMlsSession(
                  cidNumber: user.cidNumber,
                  accountId: binding.accountId,
                  chainId: user.chainId,
                  genesisHash: user.genesisHash,
                  token: 'badge-fixture',
                ),
              ),
              200,
            );
          }
          if (path == '/api/citizenserve/user/devices') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (body['purpose'] == 'device_challenge') {
              requests.add('登记挑战');
              return http.Response(
                jsonEncode({
                  'nonce_id': '0x${'77' * 32}',
                  'expires_at': DateTime.now().millisecondsSinceEpoch + 600000,
                }),
                200,
              );
            }
            requests.add('设备登记');
            expect(body['binding_signature'], security.signature);
            registered = true;
            return http.Response(
              jsonEncode({
                'is_ok': true,
                'user': user.toJson(),
                'cid_number': user.cidNumber,
                'device_id': authentication.identity.deviceId,
              }),
              200,
            );
          }
          expect(request.headers['authorization'], 'Bearer badge-fixture');
          requests.add(path);
          if ((scenario == 'profile_failure' && path == profilePath) ||
              (scenario == 'member_failure' &&
                  path == '/api/citizenserve/member/subscription')) {
            return http.Response('{"error_code":"network_unavailable"}', 503);
          }
          final payload = switch (path) {
            final path when path == profilePath => {
              'is_ok': true,
              'user': user.toJson(),
              'profile': profile.toJson(),
            },
            '/api/citizenserve/membergate/status' => resourceAuthorizationFixture(level: 'freedom'),
            '/api/citizenserve/member/subscription' => {
              'is_ok': true,
              'subscription': {
                'level': 'freedom',
                'paid_until': DateTime.now().millisecondsSinceEpoch + 600000,
                'renew': true,
              },
            },
            _ => throw StateError('非预期资料或会员请求'),
          };
          return http.Response(
            jsonEncode(payload),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(api.close);
      security = _BadgeDeviceRegistration(
        MlsDeviceRegistrar(authentication: authentication, apiClient: api),
      );
      addTearDown(security.revision.dispose);
      final sessions = SquareSessionProvider(
        client: api,
        accountSecurity: security,
        currentUserContext: currentUser,
        authentication: authentication,
      );
      addTearDown(
        () => MembershipAccess.invalidateCitizenAccount(binding.accountId),
      );
      final selectedTab = ValueNotifier<int>(0);
      addTearDown(selectedTab.dispose);
      final profileCache = FakeProfileCache();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MyIdService>.value(value: identity),
            Provider<CitizenNetwork>.value(value: testCitizenNetwork),
            Provider<CitizenSdk>.value(value: _sdkHarness.sdk),
          ],
          child: TestLanguageApp(
            home: MyTab(
              walletStateReader: _FakeWallet(_testWallet).getWalletState,
              currentUserContext: currentUser,
              badgeSnapshotStore: _FakeIdentityBadgeSnapshotStore(),
              profileApi: CitizenProfileApi(client: api),
              profileCache: profileCache,
              sessionProvider: sessions,
              subscriptionService: SubscriptionService(api: api),
              selectedTab: selectedTab,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      selectedTab.value = MyTab.tabIndex;
      await tester.pumpAndSettle();
      IdentityBadgeStyle badge() =>
          tester.widget<IdentityBadge>(find.byType(IdentityBadge)).style;
      expect(requests, isEmpty);
      expect(badge().color, AppTheme.textTertiary);

      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(identity.checks, 1);
      if (scenario == 'other_cid') {
        expect(requests, isEmpty);
        expect(security.signCalls, 0);
        expect(find.text('身份信息暂不可用，请在身份页核对'), findsOneWidget);
        return;
      }
      if (scenario == 'chain_failure' || scenario == 'invalid_mls_proof') {
        expect(security.signCalls, 0);
        expect(requests, scenario == 'chain_failure' ? isEmpty : ['未登记会话']);
        expect(
          find.text(
            scenario == 'chain_failure' ? '链上身份查询失败，已保留本地资料' : '设备身份认证失败，请重新验证',
          ),
          findsOneWidget,
        );
        return;
      }
      expect(requests.take(4), ['未登记会话', '登记挑战', '设备登记', '新会话']);
      expect(
        requests.skip(4),
        unorderedEquals([
          profilePath,
          '/api/citizenserve/membergate/status',
          '/api/citizenserve/member/subscription',
        ]),
      );
      expect(security.signCalls, 1);
      if (scenario == 'profile_failure') {
        expect(badge().memberLevel, 'freedom');
        expect(find.text('个人资料刷新失败，已保留本地资料'), findsOneWidget);
        return;
      }
      expect(profileCache.seed?.displayName, '服务端昵称');
      if (scenario == 'member_failure') {
        expect(find.text('服务端昵称'), findsOneWidget);
        expect(find.text('会员信息刷新失败，已保留本地资料'), findsOneWidget);
        return;
      }
      expect(find.text('服务端昵称'), findsOneWidget);
      expect(badge().memberLevel, 'freedom');
      expect(badge().color, AppTheme.primary);

      MembershipAccess.invalidateCitizenAccount(binding.accountId);
      selectedTab.value = 0;
      await tester.pumpAndSettle();
      selectedTab.value = MyTab.tabIndex;
      await tester.pumpAndSettle();
      expect(badge().memberLevel, 'freedom');

      await tester.tap(find.byKey(const ValueKey('my-profile-chevron')));
      await tester.pumpAndSettle();
      expect(find.byType(UserProfilePage), findsOneWidget);
      expect(badge().memberLevel, 'freedom');
      expect(requests, hasLength(7));
      expect(security.signCalls, 1);
    });
  }

  testWidgets('我的页面展示公开昵称且钱包改名广播不重复刷新资料', (tester) async {
    final core = (await tester.runAsync(
      () => openTestSdk(modules: CitizenSdkModules.wallet),
    ))!;
    final sdk = core.sdk;
    var wallet = (await tester.runAsync(
      () => sdk.importColdAccount(_testWallet.accountId, name: '本地钱包').result,
    ))!;
    final security = _ProfileAccountSecurity();
    addTearDown(security.revision.dispose);
    final reads = <String>[];
    final profileApi = FakeProfileApi(sampleProfile(displayName: '公开昵称'));
    final profileCache = FakeProfileCache(sampleProfile(displayName: '缓存昵称'));
    final squareApi = _FakeSquareApi();
    final membershipService = _ConfirmedMembershipSnapshotService();
    final snapshotStore = _FakeIdentityBadgeSnapshotStore();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenNetwork>.value(value: testCitizenNetwork),
          Provider<CitizenSdk>.value(value: sdk),
          Provider<AccountSecurityService>.value(value: security),
          Provider<SquareSessionProvider>.value(
            value: FakeSessionProvider(fakeSession()),
          ),
        ],
        child: TestLanguageApp(
          home: MyTab(
            walletStateReader: () {
              reads.add('wallet');
              return testCitizenOperation(() async => wallet);
            },
            currentUserContext: _TrackedIdentityCache(reads),
            badgeSnapshotStore: snapshotStore,
            profileApi: profileApi,
            profileCache: profileCache,
            squareApi: squareApi,
            subscriptionService: membershipService,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(reads.take(2), ['wallet', 'identity']);
    expect(find.text('缓存昵称'), findsOneWidget);
    expect(find.text('不得公开的钱包名'), findsNothing);
    expect(profileApi.calls, 0);
    expect(membershipService.authorizeCalls, 0);
    expect(squareApi.membershipCalls, 0);

    final readsBeforeRename = reads.length;
    await tester.runAsync(() async {
      final changed = sdk.events
          .where((event) => event is CitizenSdkWalletChanged)
          .first;
      wallet = await sdk
          .renameWallet(
            expectedRevision: wallet.revision,
            walletIndex: wallet.accounts.single.walletIndex,
            name: '不得公开的钱包名',
          )
          .result;
      await changed.timeout(const Duration(seconds: 10));
    });
    expect(wallet.accounts.single.name, '不得公开的钱包名');
    // 交付账户安全修订，验证已挂载页面收到通知后只回读钱包及身份。
    security.revision.value++;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(reads.skip(readsBeforeRename), ['wallet', 'identity']);
    expect(find.text('缓存昵称'), findsOneWidget);
    expect(find.text('不得公开的钱包名'), findsNothing);
    expect(profileApi.calls, 0);
    expect(squareApi.membershipCalls, 0);

    MembershipRevision.instance.notifyChanged(_cidNumber);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(membershipService.authorizeCalls, 0);

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('我的首页展示公开头像背景并等待轻节点会员数据', (tester) async {
    late Directory root;
    late File avatar;
    late File banner;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('my-profile-media-');
      final sourceImage = File('assets/logo/mark256.png');
      avatar = sourceImage.copySync('${root.path}/avatar.png');
      banner = sourceImage.copySync('${root.path}/banner.png');
    });
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final wallet = _testWallet;
    final profile = sampleProfile(
      displayName: '统一公开资料',
      avatarKey: 'profile/avatar',
      bannerKey: 'profile/banner',
    );
    final remoteMembership = _ActiveMembershipSquareApi();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: TestLanguageApp(
            home: MyTab(
              walletStateReader: _FakeWallet(wallet).getWalletState,
              currentUserContext: _CachedIdentityCache(),
              badgeSnapshotStore: _FakeIdentityBadgeSnapshotStore(),
              profileApi: FakeProfileApi(profile),
              profileCache: FakeProfileCache(profile),
              profileMediaCache: _StaticProfileMediaCache(
                avatarPath: avatar.path,
                bannerPath: banner.path,
              ),
              sessionProvider: FakeSessionProvider(fakeSession()),
              squareApi: remoteMembership,
              subscriptionService: _ConfirmedMembershipSnapshotService(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final profileAvatar = tester.widget<ProfileAvatar>(
      find.byType(ProfileAvatar),
    );
    expect(profileAvatar.imagePath, avatar.path);
    expect(profileAvatar.userImageSet, isTrue);
    expect(profileAvatar.size, 80);
    expect(profileAvatar.badgeOverflow, 6);
    final fileImages = tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image)
        .whereType<FileImage>()
        .map((provider) => provider.file.path)
        .toSet();
    expect(fileImages, containsAll(<String>{avatar.path, banner.path}));
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.memberLevel, isNull);
    final avatarRect = tester.getRect(find.byType(ProfileAvatar));
    final badgeRect = tester.getRect(find.byType(IdentityBadge));
    expect(badgeRect.right, greaterThan(avatarRect.right));
    expect(badgeRect.bottom, greaterThan(avatarRect.bottom));
    expect(find.text('竞选身份 · 民主会员'), findsNothing);

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });
}
