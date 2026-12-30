
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart' show MembershipHost;
import 'package:citizen_system/session.dart'
    show
        ServiceUserIdentity,
        SquareApiException,
        SquareSession,
        SquareSessionStatus;
import 'package:citizen_storage/core.dart';
import 'package:citizen_storage/user.dart' as store;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import '../../chain/test/fixtures.dart' as chain_fixture;
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_user/user.dart'
    show
        AccountSecurityService,
        AvatarMemberLevel,
        AvatarMemberLevels,
        AvatarMemberStatus,
        CitizenProfile,
        CitizenProfileApi,
        CitizenProfileCache,
        CitizenProfileCard,
        CitizenProfileLoadResult,
        CitizenProfileLoadStatus,
        CitizenProfileMediaCache,
        CitizenProfileMediaSnapshot,
        CitizenProfileRevisionEvent,
        ContactBookPage,
        ContactImportResult,
        ContactPickMode,
        ContactSyncPhase,
        ContactSyncState,
        CurrentUser,
        CurrentUserContext,
        DirectChatOpener,
        IdentityBadge,
        IdentityBinding,
        ProfileAvatar,
        ProfileEntryRefreshResult,
        ProfilePresentation,
        ProfileTab,
        SquareApiClient,
        SquareSessionProvider,
        SquareSessionResolution,
        UserContact,
        UserContactService,
        UserMembershipHost,
        UserNavigation,
        UserProfileContent,
        UserProfilePage,
        addUserQrContact,
        compareContactKeys,
        validateContactRemark;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:isar_community/isar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _originChain = 'citizenchain-cn';
String contactKey(String cid) => '$_originChain/$_originHash/$cid';
const _originHash =
    '0xabababababababababababababababababababababababababababababababab';

void main() {
  MembershipHost.current = const UserMembershipHost();
  test('通讯录唯一版本和整批授权正文进入同一请求证明', () async {
    final signed = <List<int>>[];
    final sent = <http.Request>[];
    final session = SquareSession(
      sessionToken: 'ordinary',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) async {
            signed.add(List.of(body));
            return fakeMlsRequestHeaders(
              method: method,
              uri: uri,
              body: body,
              sessionToken: sessionToken,
            );
          },
    );
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        sent.add(request);
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(jsonEncode({'is_ok': true}), 200);
      }),
    );
    addTearDown(api.close);
    const cid = 'CN220-CTZN2-100000002-2026';
    await api.fetchUserContacts(session: session);
    await api.saveUserContact(
      session: session,
      cidNumber: cid,
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: '同事',
      changeVersion: 3,
    );
    final deletion = <String, dynamic>{
      'intent': {
        'scope': 'citizenapp.contacts.delete.v2',
        'owner': {
          'cid_number': testMlsCidNumber,
          'chain_id': _originChain,
          'genesis_hash': _originHash,
        },
        'account_id': testMlsAccountId,
        'session_hash': sha256
            .convert(utf8.encode(session.sessionToken))
            .toString(),
        'batch_id': 'ab' * 16,
        'contacts': [
          {
            'user': {
              'cid_number': cid,
              'chain_id': _originChain,
              'genesis_hash': _originHash,
            },
            'change_version': 3,
          },
        ],
      },
      'signature': 'fixture',
    };
    await api.deleteUserContacts(session: session, signed: deletion);
    expect(sent.map((r) => r.method), ['GET', 'PUT', 'POST']);
    expect(sent.map((r) => r.url.path), [
      '/api/citizenserve/user/contacts',
      '/api/citizenserve/user/contacts/$cid',
      '/api/citizenserve/user/contacts/delete',
    ]);
    expect(sent[0].body, '');
    expect(jsonDecode(sent[1].body), {
      'chain_id': _originChain,
      'genesis_hash': _originHash,
      'contact_remark': '同事',
      'change_version': 3,
    });
    expect(jsonDecode(sent[2].body), deletion);
    expect(signed, sent.map((r) => r.bodyBytes).toList());
  });

  // 先跑独占数据库的服务回归，再启动包含相机与 SDK 生命周期的组件回归。
  group('service', contactsServiceTests);
  group('page', contactsPageTests);
}

// 验证通讯录展示、选择和联系人操作。 / Verify the display, selection and contact operation of the address book.

// 验证通讯录统一卡片、资料并发恢复、身份隔离及唯一主页入口。 / Verify shared contact cards, concurrent profile recovery, identity isolation, and the sole profile-page entry point.

const _accountId =
    '0x2222222222222222222222222222222222222222222222222222222222222222';
const _contactAddress = 'w5Bc7ma8qUcECfQDJmRyQM2wGmga5XSYtz7DvEengQ86xBWrT';
const _contactAccountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';

const _contactCidNumber = 'CN220-CTZN2-100000001-2026';
const _fixtureContactKey = '$_originChain/$_originHash/$_contactCidNumber';
final _ownerAccount = CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 1,
  accountIndex: 0,
  accountId: _accountId,
  cc58Address: 'cc58-owner',
  name: '默认账户',
  createdAtMillis: BigInt.one,
  isDefault: true,
);

IdentityBinding _ownerBinding() => IdentityBinding(
  genesisHash: _originHash,
  chainId: _originChain,
  cidNumber: 'CN220-CTZN2-100000009-2026',
  accountId: _accountId,

);
const _contact = UserContact(
  cidNumber: _contactCidNumber,
  chainId: _originChain,
  genesisHash: _originHash,
  contactRemark: '张三',
  changeVersion: 2,
);
const _profile = CitizenProfile(
  accountId: _contactAccountId,
  displayName: 'Rhett',
  profileBio: '建设一个可信、自由的社会',
  avatarKey: null,
  bannerKey: null,
  cidNumber: _contactCidNumber,
  userIdentity: ServiceUserIdentity(
    cidNumber: _contactCidNumber,
    chainId: _originChain,
    genesisHash: _originHash,
  ),
  isCertified: true,
  cidLevel: 'voting',
  memberLevel: 'democracy',
  membergateActive: true,
  following: 1,
  followers: 2,
  mutualFollowing: 1,
  posts: 3,
  campaigns: 0,
  videos: 1,
  articles: 1,
  isFollowing: false,
  isFollowedBy: false,
  isNotifying: false,
  profileAt: 2,
);

class _FakeContacts implements UserContactService {
  @override
  final ValueNotifier<ContactSyncState> syncState =
      ValueNotifier<ContactSyncState>(
        const ContactSyncState(phase: ContactSyncPhase.idle),
      );

  List<UserContact> contacts = <UserContact>[_contact];

  /// `getContacts` 调用次数。未注册时必须为 0——通讯录属主就是 CID, / The number of `getContacts` calls. It must be 0 when it is not registered - the owner of the address book is CID,
  /// 没有 CID 连读都不该读(读了必抛 WalletAuthException 并落成假的「空通讯录」)。 / If you don't read without CID, you should not read it (you must throw away WalletAuthException and become a fake "empty address book").
  int getContactsCalls = 0;
  int syncCalls = 0;
  int flushCalls = 0;
  final deleteCalls = <List<String>>[];

  @override
  Future<void> flushPending() async {
    flushCalls++;
  }

  @override
  Future<List<UserContact>> getContacts() async {
    getContactsCalls++;
    return contacts;
  }

  @override
  Future<UserContact?> saveContactCard(
    UserContact contact,
    CitizenProfile profile, {
    required IdentityBinding binding,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || profile.userIdentity != contact.userIdentity) return null;
    final index = contacts.indexWhere((row) => row.key == contact.key);
    if (index < 0) return null;
    final row = contacts[index];
    if (profile.profileAt <= (row.profileAt ?? -1)) return row;
    final updated = UserContact(
      cidNumber: row.cidNumber,
      chainId: row.chainId,
      genesisHash: row.genesisHash,
      contactRemark: row.contactRemark,
      changeVersion: row.changeVersion,
      displayName: profile.displayName,
      profileAt: profile.profileAt,
    );
    contacts = [...contacts]..[index] = updated;
    return updated;
  }

  @override
  Future<List<UserContact>> sync() async {
    syncCalls++;
    syncState.value = const ContactSyncState(phase: ContactSyncPhase.synced);
    return contacts;
  }

  @override
  Future<ContactSyncState> readSyncState() async =>
      const ContactSyncState(phase: ContactSyncPhase.synced);

  @override
  Future<List<UserContact>> renameContact(
    String cidNumber,
    String contactRemark,
  ) async {
    contacts = <UserContact>[
      UserContact(
        cidNumber: cidNumber.split('/').last,
        chainId: _originChain,
        genesisHash: _originHash,
        contactRemark: contactRemark,
        changeVersion: 3,
      ),
    ];
    return contacts;
  }

  @override
  Future<List<UserContact>> deleteContact(
    String cidNumber, {
    required Future<Uint8List> Function(String, Uint8List) signer,
  }) async {
    contacts = const <UserContact>[];
    return contacts;
  }

  @override
  Future<List<UserContact>> deleteContacts(
    List<String> cids, {
    required Future<Uint8List> Function(String, Uint8List) signer,
  }) async {
    deleteCalls.add(List.of(cids));
    contacts = contacts.where((c) => !cids.contains(c.key)).toList();
    return contacts;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ContactBadgeApi extends SquareApiClient {
  int calls = 0;
  bool fail = false;

  @override
  Future<Map<ServiceUserIdentity, AvatarMemberLevel>> fetchAvatarMemberLevels(
    SquareSession session,
    Set<ServiceUserIdentity> targets,
  ) async {
    calls++;
    if (fail) throw const SquareApiException('fixture offline');
    return {
      for (final target in targets)
        target: const AvatarMemberLevel(AvatarMemberStatus.active, 'spark', 1000),
    };
  }
}

class _FailedContacts extends _FakeContacts {
  static final failure = SquareSessionResolution.fromError(
    const SquareApiException('synthetic', statusCode: 503),
  );
  @override
  Future<ContactSyncState> readSyncState() async => ContactSyncState(
    phase: ContactSyncPhase.failed,
    message: failure.message,
    errorCode: failure.errorCode,
    stage: failure.stage,
  );
  @override
  Future<List<UserContact>> sync() async {
    syncState.value = await readSyncState();
    return contacts;
  }
}

class _FailedSessions extends _FakeSessionProvider {
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async => _FailedContacts.failure;
}

class _PendingContacts extends _FakeContacts {
  final Completer<List<UserContact>> completer = Completer<List<UserContact>>();

  @override
  Future<List<UserContact>> getContacts() => completer.future;
}

class _FakeProfileApi extends CitizenProfileApi {
  @override
  Future<void> requireProfileAccess(
    String targetCid,
    SquareSession session,
  ) async {}
  _FakeProfileApi(this.profile);

  final CitizenProfile profile;
  int cardReads = 0;
  int entryReads = 0;

  @override
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) async {
    entryReads++;
    return null;
  }

  @override
  Future<CitizenProfileCard> fetchContactCard(
    ServiceUserIdentity user,
    SquareSession session,
  ) async {
    cardReads++;
    return CitizenProfileCard(profile.toJson());
  }
}

class _BoundedProfileCache extends CitizenProfileCache {
  int active = 0, maximum = 0;
  final pending = <Completer<CitizenProfile?>>[];
  @override
  Future<CitizenProfile?> read(String cid) {
    active++;
    if (active > maximum) maximum = active;
    final call = Completer<CitizenProfile?>();
    pending.add(call);
    return call.future.whenComplete(() => active--);
  }
}

class _PendingProfileApi extends CitizenProfileApi {
  final Completer<CitizenProfile> completer = Completer<CitizenProfile>();

  @override
  Future<CitizenProfileCard> fetchCard(
    String cidNumber, {
    SquareSession? session,
  }) =>
      completer.future.then((profile) => CitizenProfileCard(profile.toJson()));
}

class _FakeSessionProvider implements SquareSessionProvider {
  int contactRefreshes = 0;
  int contactSessions = 0;

  @override
  Future<String?> currentCitizenId() async => _ownerBinding().cidNumber;
  @override
  Future<SquareSession?> ensureSession() => ensureContactSession();

  @override
  Future<SquareSession?> ensureContactSession() async {
    contactSessions++;
    return SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'token',

    userIdentity: _ownerBinding().userIdentity!,

    accountId: _accountId,
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    );
  }

  @override
  Future<SquareSession?> refreshContactSession() {
    contactRefreshes++;
    return ensureContactSession();
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await ensureSession();
    return SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryProfileCache extends CitizenProfileCache {
  const _MemoryProfileCache(this.profile);

  final CitizenProfile? profile;

  @override
  Future<CitizenProfile?> read(String cidNumber) async => profile;

  @override
  Future<void> write(CitizenProfile profile) async {}
}

class _ThrowingProfileCache extends CitizenProfileCache {
  const _ThrowingProfileCache();

  @override
  Future<CitizenProfile?> read(String cidNumber) async =>
      throw StateError('cache unavailable');
}

class _MemoryProfileMediaCache extends CitizenProfileMediaCache {
  _MemoryProfileMediaCache(this.snapshot);

  final CitizenProfileMediaSnapshot snapshot;

  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async =>
      snapshot;

  @override
  Future<CitizenProfileMediaSnapshot> refresh({
    required CitizenProfile profile,
    required String? avatarUrl,
    required String? bannerUrl,
    required http.Client client,
  }) async => snapshot;
}

Widget _page({
  TargetPlatform platform = TargetPlatform.android,
  ContactPickMode mode = ContactPickMode.browse,
  CitizenProfile profile = _profile,
  CitizenProfileApi? profileApi,
  UserContactService? service,
  Map<String, CitizenProfile>? initialProfiles,
  CitizenProfileCache? profileCache,
  CitizenProfileMediaCache? profileMediaCache,
  DirectChatOpener? directChatOpener,
  Future<void> Function(BuildContext context, {required String cidNumber})?
  transferOpener,
  CurrentUserContext? currentUserContext,
  Listenable? identityRevision,
  SquareSessionProvider? sessionProvider,
  UserProfileContent? profileContent,
  ValueChanged<List<UserContact>>? onSelectionChanged,
  bool selectionEnabled = true,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  final page = ContactBookPage(
    mode: mode,
    onSelectionChanged: onSelectionChanged,
    selectionEnabled: selectionEnabled,
    service: service ?? _FakeContacts(),
    profileApi: profileApi ?? _FakeProfileApi(profile),
    profileCache: profileCache ?? const _MemoryProfileCache(null),
    profileMediaCache:
        profileMediaCache ??
        _MemoryProfileMediaCache(const CitizenProfileMediaSnapshot()),
    sessionProvider: sessionProvider ?? _FakeSessionProvider(),
    initialProfiles: initialProfiles ?? {_fixtureContactKey: profile},
    directChatOpener: directChatOpener,
    transferOpener: transferOpener,
    currentUserContext: currentUserContext ?? _RegisteredIdentityCache(),
    identityRevision: identityRevision,
  );
  final app = TestLanguageApp(
    theme: AppTheme.lightTheme.copyWith(platform: platform),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: child!,
    ),
    home: mode == ContactPickMode.pickForChat ? Scaffold(body: page) : page,
  );
  if (profileContent == null) return app;
  return Provider<UserNavigation>.value(
    value: UserNavigation(
      openDirectChat: (_, {required peerUserId, required title}) async {},
      openTransfer: (_, {required cidNumber}) async {},
      onChatBindingChanged: (_) async {},
      clearChatHistory: ({required userId, required accountId}) async {},
      clearPublishedPosts: (_) async => 0,
      profileContent: (_) => profileContent,
    ),
    child: app,
  );
}

/// 注入已登记的完整属主身份，供列表和他人主页测试共用。
class _RegisteredIdentityCache implements CurrentUserContext {
  @override
  Future<CurrentUser?> resolve() async =>
      CurrentUser(account: _ownerAccount, binding: _ownerBinding());
  @override
  Future<String?> accountId() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 未注册：当前默认账户的本地绑定为空，不回退到其他账户。 / Unregistered: The local binding of the current default account is empty and will not be returned to other accounts.
class _UnregisteredIdentityCache implements CurrentUserContext {
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: _ownerAccount,
    binding: null,
    verifiedUnregistered: true,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MutableIdentityCache implements CurrentUserContext {
  bool registered = false;

  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: _ownerAccount,
    binding: registered ? _ownerBinding() : null,
    verifiedUnregistered: !registered,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void contactsPageTests() {
  for (final scale in [1.0, 1.6]) {
    testWidgets('两种通讯录统一卡片高度且放大文字不溢出 $scale', (tester) async {
      final heights = <double>[];
      for (final mode in [
        ContactPickMode.browse,
        ContactPickMode.pickForChat,
      ]) {
        await tester.pumpWidget(
          _page(mode: mode, textScaler: TextScaler.linear(scale)),
        );
        await tester.pumpAndSettle();
        final card = find.byKey(
          const ValueKey('contact-card-$_fixtureContactKey'),
        );
        heights.add(tester.getSize(card).height);
        if (scale == 1.0) {
          final context = tester.element(card);
          expect(heights.last, AppLayout.scaled(context, 70).roundToDouble());
        }
        if (mode == ContactPickMode.pickForChat) {
          final checkbox = tester.widget<Checkbox>(
            find.descendant(of: card, matching: find.byType(Checkbox)),
          );
          expect(checkbox.side?.color, AppTheme.primary);
          await tester.tap(card);
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<Checkbox>(
                  find.descendant(of: card, matching: find.byType(Checkbox)),
                )
                .value,
            isTrue,
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
      expect(heights[0], heights[1]);
    });
  }

  testWidgets('本机资料缓存固定两项并发，失败继续且离页不扩展读取', (tester) async {
    final cache = _BoundedProfileCache();
    final service = _FakeContacts()
      ..contacts = [
        for (var n = 1; n <= 6; n++)
          UserContact(
            cidNumber: 'CN220-CTZN2-10000000$n-2026',
            chainId: _originChain,
            genesisHash: _originHash,
            contactRemark: '',
            changeVersion: 1,
          ),
      ];
    await tester.pumpWidget(
      _page(service: service, initialProfiles: const {}, profileCache: cache),
    );
    await tester.pump();
    await tester.pump();
    expect(cache.pending.length, 2);
    expect(cache.maximum, 2);
    cache.pending[0].complete(null);
    await tester.pump();
    await tester.pump();
    expect(cache.pending.length, 3);
    cache.pending[1].completeError(StateError('单项缓存错误'));
    await tester.pump();
    await tester.pump();
    expect(cache.pending.length, 4);
    expect(cache.maximum, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    cache.pending[2].complete(null);
    cache.pending[3].complete(null);
    await tester.pump();
    expect(cache.maximum, 2);
    expect(cache.pending.length, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动同步终态只重读本机，当前页面立即更新新增备注和删除', (tester) async {
    final service = _FakeContacts();
    final profiles = _FakeProfileApi(_profile);
    await tester.pumpWidget(
      _page(
        service: service,
        profileApi: profiles,
        profileCache: const _MemoryProfileCache(null),
        profileMediaCache: _MemoryProfileMediaCache(
          const CitizenProfileMediaSnapshot(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reads = service.getContactsCalls;
    final profileReads = profiles.entryReads;
    service.contacts = [
      UserContact(
        cidNumber: _contact.cidNumber,
        chainId: _originChain,
        genesisHash: _originHash,
        contactRemark: '新备注',
        changeVersion: 3,
      ),
    ];
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.syncing,
    );
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.synced,
    );
    await tester.pumpAndSettle();
    expect(find.text('备注：新备注'), findsOneWidget);
    expect(service.getContactsCalls, reads + 1);
    expect(service.syncCalls, 0);
    service.contacts = [];
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.syncing,
    );
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.synced,
    );
    await tester.pumpAndSettle();
    expect(find.text('备注：新备注'), findsNothing);
    service.contacts = [_contact];
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.syncing,
    );
    service.syncState.value = const ContactSyncState(
      phase: ContactSyncPhase.synced,
    );
    await tester.pumpAndSettle();
    expect(find.text('备注：张三'), findsOneWidget);
    expect(service.syncCalls, 0);
    expect(find.text('恢复云端通讯录'), findsNothing);
    expect(profiles.entryReads, profileReads);
  });

  testWidgets('下拉保持唯一恢复入口，删除弹窗只复用原两个按钮', (tester) async {
    final service = _FakeContacts()
      ..contacts = [
        _contact,
        const UserContact(
          cidNumber: 'CN220-CTZN2-100000003-2026',
          chainId: _originChain,
          genesisHash: _originHash,
          contactRemark: '同事',
          changeVersion: 1,
        ),
      ];
    await tester.pumpWidget(
      _page(
        service: service,
        initialProfiles: {
          _fixtureContactKey: _profile,
          contactKey('CN220-CTZN2-100000003-2026'): _profile,
        },
        profileCache: const _MemoryProfileCache(null),
        profileMediaCache: _MemoryProfileMediaCache(
          const CitizenProfileMediaSnapshot(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('恢复云端通讯录'), findsNothing);
    expect(service.syncCalls, 0);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.syncCalls, 1);
    await tester.tap(find.byTooltip('联系人操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除联系人'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextButton),
      ),
      findsNWidgets(2),
    );
    await tester.tap(
      find
          .byWidgetPredicate(
            (widget) => widget is CheckboxListTile && widget.value == false,
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(service.deleteCalls, hasLength(1));
    expect(service.deleteCalls.single.toSet(), {
      _fixtureContactKey,
      contactKey('CN220-CTZN2-100000003-2026'),
    });
  });

  for (final mode in [ContactPickMode.browse, ContactPickMode.pickForChat]) {
    testWidgets('主页写入资料缓存后，通讯录就地更新昵称和头像声明：${mode.name}', (tester) async {
      final old = _profile.copyWith(displayName: '旧昵称', profileAt: 1);
      final cache = _ChangedProfileCache(old);
      final previous = CitizenProfileCache.revision.value;
      await tester.pumpWidget(
        _page(
          mode: mode,
          onSelectionChanged: (_) {},
          profile: old,
          profileCache: cache,
          profileMediaCache: _MemoryProfileMediaCache(
            const CitizenProfileMediaSnapshot(
              avatarPath: '/cached/avatar.webp',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('旧昵称'), findsOneWidget);
      cache.profile = _profile.copyWith(
        profileAt: 3,
        avatarKey:
            'i/$_contactCidNumber/avatar/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      CitizenProfileCache.revision.value = CitizenProfileRevisionEvent(
        cidNumber: _contactCidNumber,
        revision: (previous?.revision ?? 0) + 1,
      );
      await tester.pumpAndSettle();
      expect(find.text('Rhett'), findsOneWidget);
      expect(find.text('旧昵称'), findsNothing);
      final avatar = tester.widget<ProfileAvatar>(find.byType(ProfileAvatar));
      expect(avatar.userImageSet, isTrue);
      expect(avatar.imagePath, '/cached/avatar.webp');
      await tester.pumpWidget(const SizedBox.shrink());
      CitizenProfileCache.revision.value = previous;
    });
  }

  testWidgets('批量资料最多并发两项，单项失败继续，页面关闭后停止后续恢复', (tester) async {
    final api = _QueuedProfileApi();
    final contacts = _FakeContacts()
      ..contacts = [
        for (var n = 1; n <= 4; n++)
          UserContact(
            cidNumber: 'CN220-CTZN2-10000000$n-2026',
            chainId: _originChain,
            genesisHash: _originHash,
            contactRemark: '',
            changeVersion: 1,
          ),
      ];
    await tester.pumpWidget(
      _page(
        service: contacts,
        initialProfiles: const {},
        profileApi: api,
        profileCache: const _MemoryProfileCache(null),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.pending, isEmpty);
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(api.pending, hasLength(2));
    api.pending.first.completeError(StateError('单个请求失败'));
    await tester.pumpAndSettle();
    expect(api.pending, hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
    api.pending[1].complete(null);
    api.pending[2].complete(null);
    await tester.pumpAndSettle();
    expect(api.pending, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复公开资料期间切换身份，迟到昵称和头像不得写入新页面', (tester) async {
    final api = _RestoringProfileApi();
    final current = _MutableIdentityCache()..registered = true;
    final revision = ValueNotifier(0);
    await tester.pumpWidget(
      _page(
        initialProfiles: const {},
        profileApi: api,
        currentUserContext: current,
        identityRevision: revision,
        profileCache: const _MemoryProfileCache(null),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.requests, 0);
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    current.registered = false;
    revision.value++;
    await tester.pumpAndSettle();
    final session = (await _FakeSessionProvider().ensureSession())!;
    api.pending.complete(
      ProfileEntryRefreshResult(
        const CitizenProfileLoadResult(
          _profile,
          CitizenProfileLoadStatus.updated,
        ),
        session,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Rhett'), findsNothing);
    expect(find.text('尚未注册'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    revision.dispose();
  });

  for (final mode in [ContactPickMode.browse, ContactPickMode.pickForChat]) {
    testWidgets('主动下拉才补齐昵称和头像，不阻塞本地列表：${mode.name}', (tester) async {
      final api = _RestoringProfileApi();
      await tester.pumpWidget(
        _page(
          mode: mode,
          onSelectionChanged: (_) {},
          initialProfiles: const {},
          profileApi: api,
          profileCache: const _MemoryProfileCache(null),
          profileMediaCache: _MemoryProfileMediaCache(
            const CitizenProfileMediaSnapshot(
              avatarPath: '/restored-avatar.jpg',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
        findsOneWidget,
      );
      expect(find.text('Rhett'), findsNothing);
      expect(api.requests, 0);
      await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
      await tester.pump();
      expect(api.requests, 1);
      final session = (await _FakeSessionProvider().ensureSession())!;
      api.pending.complete(
        ProfileEntryRefreshResult(
          const CitizenProfileLoadResult(
            _profile,
            CitizenProfileLoadStatus.updated,
          ),
          session,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Rhett'), findsOneWidget);
      expect(
        tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).imagePath,
        '/restored-avatar.jpg',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform 名片新昵称退出重进只读本机', (tester) async {
      final service = _FakeContacts();
      final older = _profile.copyWith(displayName: '旧昵称', profileAt: 1);
      final api = _RestoringProfileApi();
      Widget page() => _page(
        platform: platform,
        service: service,
        initialProfiles: const {},
        profileApi: api,
        profileCache: _MemoryProfileCache(older),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.text('旧昵称'), findsOneWidget);
      await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
      final session = (await _FakeSessionProvider().ensureSession())!;
      api.pending.complete(ProfileEntryRefreshResult(
        CitizenProfileLoadResult(
          _profile.copyWith(displayName: '新昵称', profileAt: 3),
          CitizenProfileLoadStatus.updated,
        ),
        session,
      ));
      await tester.pumpAndSettle();
      expect(find.text('新昵称'), findsOneWidget);
      expect(service.contacts.single.profileAt, 3);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.text('新昵称'), findsOneWidget);
      expect(find.text('旧昵称'), findsNothing);
      expect(service.contacts.single.contactRemark, '张三');
      expect(api.requests, 1);
      expect(service.syncCalls, 1);
    });

    for (final brokenCache in [false, true]) {
      testWidgets('$platform通讯录徽章不访问链，资料缓存故障=$brokenCache', (tester) async {
        final reader = chain_fixture.Reader();
        var head = chain_fixture.block(103);
        var finalizedHeadReads = 0;
        var genesisReads = 0;
        reader.behavior = (account, block, citizens, creators) async {
          return chain_fixture.snapshot(
            block,
            account,
            cidNumber: _ownerBinding().cidNumber,
            citizens: citizens,
          );
        };
        final source = ChainDataService(
          reader: reader,
          getFinalizedHead: () async {
            finalizedHeadReads++;
            return head;
          },
          getGenesisHash: () async {
            genesisReads++;
            return chain_fixture.hash(0);
          },
          getAccount: () async => _accountId,
        );
        addTearDown(source.close);
        await source.start();
        // 先启动探针，确保误订阅会真正触发读取；启动读计入基线。
        final baseline = (
          finalizedHeadReads,
          genesisReads,
          reader.calls.length,
        );
        expect(baseline, (1, 1, 1));
        void expectChainReads((int, int, int) expected) => expect(
          (finalizedHeadReads, genesisReads, reader.calls.length),
          expected,
          reason: '读取计数依次为最终区块、创世哈希、链数据',
        );
        final contacts = _FakeContacts()
          ..contacts = [
            _contact,
            const UserContact(
              cidNumber: chain_fixture.cidB,
              chainId: _originChain,
              genesisHash: _originHash,
              contactRemark: '李四',
              changeVersion: 3,
            ),
          ];
        final profiles = _FakeProfileApi(_profile);
        await tester.pumpWidget(
          ChangeNotifierProvider<ChainDataService>.value(
            value: source,
            child: _page(
              platform: platform,
              service: contacts,
              profileApi: profiles,
              initialProfiles: const {},
              profileCache: brokenCache
                  ? const _ThrowingProfileCache()
                  : const _MemoryProfileCache(null),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('备注：张三'), findsOneWidget);
        expect(find.text('备注：李四'), findsOneWidget);
        expectChainReads(baseline);
        expect(find.byType(IdentityBadge), findsNWidgets(2));
        for (final badge in tester.widgetList<IdentityBadge>(
          find.byType(IdentityBadge),
        )) {
          expect(badge.style.memberLevel, isNull);
          expect(badge.tooltip, '匿名公民');
        }
        head = chain_fixture.block(104);
        await source.refresh();
        await tester.pumpAndSettle();
        final afterFixtureRefresh = (
          baseline.$1 + 1,
          baseline.$2 + 1,
          baseline.$3 + 1,
        );
        expectChainReads(afterFixtureRefresh);
        for (final badge in tester.widgetList<IdentityBadge>(
          find.byType(IdentityBadge),
        )) {
          expect(badge.style.memberLevel, isNull);
          expect(badge.tooltip, '匿名公民');
        }
        expect(profiles.cardReads, 0);
        expect(contacts.syncCalls, 0);
        expect(contacts.flushCalls, 0);
        await tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await tester.pumpAndSettle();
        expect(contacts.syncCalls, 1);
        expectChainReads(afterFixtureRefresh);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
  testWidgets('点击扫码直接启动相机，不等待公民服务会话', (tester) async {
    final sdk = (await tester.runAsync(() => openTestSdk(physicalUi: true)))!;
    try {
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: sdk.sdk,
          child: _page(sessionProvider: _FailedSessions()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('扫码添加联系人'));
      for (var i = 0; i < 100 && find.byType(Texture).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.byType(Texture), findsOneWidget);
      expect(
        sdk.fixture.calls.where((call) => call == 'openCapture'),
        hasLength(1),
      );
    } finally {
      // SDK 夹具关闭会话前，先卸载扫码页并等待原生相机资源释放。
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 100 && sdk.fixture.nativeResources.isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(sdk.fixture.calls, isNot(contains('close')));
      expect(
        sdk.fixture.nativeResources,
        isEmpty,
        reason: '扫码页应在 SDK 会话关闭前释放相机',
      );
    }
  });
  testWidgets('首帧只读本机，下拉才使用服务端名片入口', (tester) async {
    final service = _FakeContacts();
    final profiles = _FakeProfileApi(_profile);
    final sessions = _FakeSessionProvider();
    await tester.pumpWidget(_page(
      service: service,
      profileApi: profiles,
      sessionProvider: sessions,
    ));
    await tester.pumpAndSettle();
    expect(profiles.cardReads, 0);
    expect(profiles.entryReads, 0);
    expect(service.syncCalls, 0);
    expect(sessions.contactSessions, 0);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.syncCalls, 1);
    expect(profiles.entryReads, 1);
    expect(profiles.cardReads, 0);
  });

  test('通讯录名片维持十分钟限速，窗口到期才再次请求', () async {
    SharedPreferences.setMockInitialValues({});
    var now = DateTime.now();
    final profiles = _ClockedContactCards(() => now);
    final sessions = _FakeSessionProvider();
    final owner = _ownerBinding();
    Future<ProfileEntryRefreshResult?> pull() => profiles.refreshOnEntry(
      _contact.cidNumber,
      binding: owner,
      sessions: sessions,
      cache: const _MemoryProfileCache(null),
      contactCard: true,
      contactUser: _contact.userIdentity,
    );
    expect(await pull(), isNotNull);
    now = now.add(const Duration(minutes: 9, seconds: 59, milliseconds: 999));
    expect(await pull(), isNull);
    expect(profiles.reads, 1);
    now = now.add(const Duration(milliseconds: 1));
    expect(await pull(), isNotNull);
    expect(profiles.reads, 2);
  });
  testWidgets('备注对话框打开后身份变化，不能把旧编辑保存给当前身份', (tester) async {
    final revision = ValueNotifier<int>(0), service = _FakeContacts();
    await tester.pumpWidget(
      _page(service: service, identityRevision: revision),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '李四');
    revision.value++;
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(service.contacts.single.contactRemark, '张三');
    await tester.pumpWidget(const SizedBox());
    revision.dispose();
  });
  testWidgets('删除确认期间身份变化，不能删除当前身份的同CID联系人', (tester) async {
    final revision = ValueNotifier<int>(0), service = _FakeContacts();
    await tester.pumpWidget(
      _page(service: service, identityRevision: revision),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除联系人'));
    await tester.pumpAndSettle();
    revision.value++;
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pumpAndSettle();
    expect(service.contacts, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    revision.dispose();
  });
  testWidgets('身份变化后的迟到同步错误不污染新页面或泄漏异步异常', (tester) async {
    final revision = ValueNotifier<int>(0), service = _LateSyncContacts();
    await tester.pumpWidget(
      _page(service: service, identityRevision: revision),
    );
    await tester.pumpAndSettle();
    final refreshing = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    revision.value++;
    await tester.pump();
    service.completion.completeError(
      const AccountSecurityException('identity changed'),
    );
    await refreshing;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(service.contacts, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    revision.dispose();
  });
  testWidgets('本地失败状态保留联系人，主动重试失败不清空列表', (tester) async {
    final contacts = _FailedContacts();
    await tester.pumpWidget(
      _page(service: contacts, sessionProvider: _FailedSessions()),
    );
    await tester.pumpAndSettle();
    expect(find.text(_FailedContacts.failure.message), findsOneWidget);
    expect(find.text('备注：张三'), findsOneWidget);
    await tester.tap(find.text(_FailedContacts.failure.message));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('注册验证'), findsNothing);
    expect(find.text('备注：张三'), findsOneWidget);
    expect(contacts.contacts, hasLength(1));
    expect(contacts.flushCalls, 1);
    expect(contacts.syncCalls, 0);
  });
  testWidgets('本地通讯录未返回时直接显示页面结构且不使用整页转圈', (tester) async {
    final service = _PendingContacts();
    await tester.pumpWidget(_page(service: service));
    await tester.pump();

    expect(find.text('我的通讯录'), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-search')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('contacts-local-load-progress')),
      findsOneWidget,
    );
    expect(find.text('正在读取本地通讯录'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    service.completer.complete(const <UserContact>[]);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('contacts-local-load-progress')),
      findsNothing,
    );
  });

  testWidgets('联系人卡以公开昵称为主并只展示备注与CID', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pumpAndSettle();

    expect(find.text('云端已同步'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
        matching: find.text('Rhett'),
      ),
      findsOneWidget,
    );
    expect(find.text('备注：张三'), findsOneWidget);
    expect(find.text('CID：$_contactCidNumber'), findsOneWidget);
    expect(find.text('CID：CN220-CTZN2-100000001'), findsNothing);
    expect(find.textContaining('CC58：'), findsNothing);
    expect(find.text('建设一个可信、自由的社会'), findsNothing);
    expect(
      find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
      findsOneWidget,
    );
  });

  for (final mode in [ContactPickMode.browse, ContactPickMode.pickForChat]) {
    testWidgets('联系人列表首帧直接使用公开资料与本机头像缓存：${mode.name}', (tester) async {
      final profile = _profile.copyWith(
        avatarKey:
            'i/$_contactCidNumber/avatar/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      const avatarPath = '/cached/profile/avatar.webp';
      await tester.pumpWidget(
        _page(
          mode: mode,
          onSelectionChanged: (_) {},
          profile: profile,
          initialProfiles: const <String, CitizenProfile>{},
          profileCache: _MemoryProfileCache(profile),
          profileMediaCache: _MemoryProfileMediaCache(
            const CitizenProfileMediaSnapshot(avatarPath: avatarPath),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final avatar = tester.widget<ProfileAvatar>(find.byType(ProfileAvatar));
      expect(avatar.imagePath, avatarPath);
      expect(avatar.userImageSet, isTrue);
      expect(avatar.memberLevel, 'democracy');
      expect(avatar.membergateActive, isTrue);
      expect(avatar.showBadge, isTrue);
    });
  }

  testWidgets('公开资料缓存故障时保留注册身份徽章，不显示未知会员档位', (tester) async {
    final profileApi = _PendingProfileApi();
    await tester.pumpWidget(
      _page(
        initialProfiles: const <String, CitizenProfile>{},
        profileApi: profileApi,
        profileCache: const _ThrowingProfileCache(),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
      findsOneWidget,
    );
    final avatar = tester.widget<ProfileAvatar>(find.byType(ProfileAvatar));
    expect(avatar.userImageSet, isTrue);
    expect(avatar.showBadge, isTrue);
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.memberLevel, isNull);
    expect(badge.tooltip, '匿名公民');
    final avatarRect = tester.getRect(find.byType(ProfileAvatar));
    final badgeRect = tester.getRect(find.byType(IdentityBadge));
    expect(badgeRect.right - avatarRect.right, closeTo(4, 0.01));
    expect(badgeRect.bottom - avatarRect.bottom, closeTo(4, 0.01));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Android 与 iOS 联系人卡的高度和操作图标一致', (tester) async {
    final sizes = <TargetPlatform, Size>{};
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      await tester.pumpWidget(_page(platform: platform));
      await tester.pumpAndSettle();
      sizes[platform] = tester.getSize(
        find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
      );
      expect(tester.getSize(find.byIcon(Icons.more_vert)), const Size(24, 24));
    }

    expect(sizes[TargetPlatform.iOS], sizes[TargetPlatform.android]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索只匹配公开昵称、备注或CID，不匹配账户地址', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('contact-search')),
      'Rhett',
    );
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('contact-card-$_fixtureContactKey')),
        matching: find.text('Rhett'),
      ),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('contact-search')),
      _contactAddress,
    );
    await tester.pump();
    expect(find.text('没有匹配的联系人'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('contact-search')),
      _contactAccountId,
    );
    await tester.pump();
    expect(find.text('没有匹配的联系人'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('contact-search')), '不存在');
    await tester.pump();
    expect(find.text('没有匹配的联系人'), findsOneWidget);
  });

  testWidgets('公开昵称缺失时显示默认昵称而不是把账户当昵称', (tester) async {
    final emptyProfile = _profile.copyWith(displayName: '');
    await tester.pumpWidget(_page(profile: emptyProfile));
    await tester.pumpAndSettle();

    final fallback = ProfilePresentation.forIdentityKey(
      _contactCidNumber,
    ).fallbackName;
    expect(find.text(fallback), findsOneWidget);
    expect(find.textContaining('CC58：'), findsNothing);
  });

  testWidgets('通讯录下拉保存徽章，离线重开和刷新失败保留档位', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _ContactBadgeApi();
    final service = _FakeContacts();
    final sessions = _FakeSessionProvider();
    final levels = AvatarMemberLevels(client: () => api);
    final reopened = AvatarMemberLevels(client: () => api);
    addTearDown(levels.dispose);
    addTearDown(reopened.dispose);
    Future<void> open(AvatarMemberLevels cache) async {
      await tester.pumpWidget(
        ChangeNotifierProvider<AvatarMemberLevels>.value(
          value: cache,
          child: _page(
            service: service,
            sessionProvider: sessions,
            profile: _profile.copyWith(
              memberLevel: null,
              membergateActive: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> refresh() async {
      await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
      await tester.pumpAndSettle();
    }

    String? level() =>
        tester.widget<IdentityBadge>(find.byType(IdentityBadge)).style.memberLevel;

    await open(levels);
    expect(level(), isNull);
    expect(sessions.contactSessions, 0);
    expect(api.calls, 0);
    await refresh();
    expect(level(), 'spark');
    expect(api.calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(reopened);
    expect(level(), 'spark');
    expect(sessions.contactSessions, 1);
    expect(api.calls, 1);
    api.fail = true;
    await refresh();
    expect(level(), 'spark');
    expect(api.calls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('联系人主页', () {
    useIsolatedIsar();

    // 导航会先读隔离库里的访问缓存，真实 I/O 完成后再断言页面和权限。
    Future<void> waitForProfile(WidgetTester tester, bool Function() ready) async {
      for (var attempt = 0; attempt < 200 && !ready(); attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(ready(), isTrue, reason: '联系人主页未完成导航或首次权限检查');
      await tester.pumpAndSettle();
    }

    testWidgets('点击联系人进入原完整主页，加载完整资料和原四个分类', (tester) async {
      final api = _FullContactProfileApi();
      final sessions = _FakeSessionProvider();
      await tester.pumpWidget(
        _page(
          profileApi: api,
          profileContent: _ContactProfileContent(),
          sessionProvider: sessions,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.widgetList<ProfileAvatar>(find.byType(ProfileAvatar))
          .any((avatar) => avatar.memberUser == _contact.userIdentity), isTrue);
      await tester.runAsync(() => tester.tap(find.text('Rhett')));
      await waitForProfile(tester, () => api.fullRefreshes.isNotEmpty);

      expect(find.byType(UserProfilePage), findsOneWidget);
      expect(sessions.contactSessions, 1);
      expect(find.byKey(const ValueKey('profile-query')), findsNothing);
      expect(api.fullRefreshes, [_contactCidNumber]);
      expect(find.text(_profile.profileBio), findsOneWidget);
      for (final label in ['公文{3}', '竞选{0}', '视频{1}', '文章{1}']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        final tab = label.split('{').first;
        expect(find.byKey(ValueKey('existing-content-$tab')), findsOneWidget);
      }
      final refresh = tester.state<RefreshIndicatorState>(
        find.descendant(
          of: find.byType(UserProfilePage),
          matching: find.byType(RefreshIndicator),
        ),
      );
      unawaited(refresh.show());
      await tester.pumpAndSettle();
      expect(sessions.contactRefreshes, 0);
      expect(api.fullRefreshes, [_contactCidNumber, _contactCidNumber]);
      expect(api.cardReads, 0);
    });

    testWidgets('已有联系人名片时仍须通过完整主页隐私检查', (tester) async {
      final api = _PrivateContactProfileApi();
      await tester.pumpWidget(_page(profileApi: api));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Rhett')));
      await waitForProfile(tester, () => api.accessChecks > 0);

      expect(api.accessChecks, 1);
      expect(find.byType(UserProfilePage), findsOneWidget);
      expect(find.byKey(const ValueKey('profile-tab-posts')), findsOneWidget);
      expect(find.text(_profile.profileBio), findsNothing);
    });
  });

  testWidgets('联系人菜单顺序正确且删除联系人使用红色文字', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pumpAndSettle();

    // 显式竖向图标保证 Android/iOS 一致，不依赖平台自适应默认值。 / The explicit vertical icon ensures the consistency of Android/iOS and does not depend on the platform's adaptive default value.
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();

    final labels = <String>['转账', '私信', '修改备注', '删除联系人'];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    final deleteText = tester.widget<Text>(find.text('删除联系人'));
    expect(deleteText.style?.color, AppTheme.danger);
  });

  testWidgets('修改私人备注可取消、保存中文或清空', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '李四');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('备注：张三'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '李四');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('备注：李四'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('联系人转账入口只传CID', (tester) async {
    String? openedCid;
    Future<void> opener(
      BuildContext context, {
      required String cidNumber,
    }) async {
      openedCid = cidNumber;
    }

    await tester.pumpWidget(_page(transferOpener: opener));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('转账'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(openedCid, _contact.cidNumber);
  });

  testWidgets('私信复用统一聊天入口并使用公开昵称', (tester) async {
    String? openedPeerCidNumber;
    String? openedTitle;
    Future<void> opener(
      BuildContext context, {
      required String peerUserId,
      required String title,
    }) async {
      // 注入只用于断言路由参数，不替代正式 openDirectChat 实现。 / Injection is only used for assertions routing parameters and does not replace the formal openDirectChat implementation.
      openedPeerCidNumber = peerUserId;
      openedTitle = title;
    }

    await tester.pumpWidget(_page(directChatOpener: opener));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('联系人操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('私信'));
    await tester.pump();

    expect(openedPeerCidNumber, _contactCidNumber);
    expect(openedTitle, 'Rhett');
  });

  testWidgets('聊天多选复用头像卡片，圆圈位于头像左侧且点击不打开主页或私聊', (tester) async {
    List<UserContact> selected = [];
    await tester.pumpWidget(
      _page(
        mode: ContactPickMode.pickForChat,
        onSelectionChanged: (value) => selected = value,
        directChatOpener: (_, {required peerUserId, required title}) async =>
            fail('多选误开私聊'),
      ),
    );
    await tester.pumpAndSettle();
    final checkbox = find.byType(Checkbox);
    final avatar = find.byType(ProfileAvatar);
    expect(checkbox, findsOneWidget);
    expect(tester.widget<Checkbox>(checkbox).shape, isA<CircleBorder>());
    expect(
      tester.getRect(checkbox).right,
      lessThan(tester.getRect(avatar).left),
    );
    expect(tester.widget<ProfileAvatar>(avatar).seed, _contactCidNumber);
    expect(find.text('Rhett'), findsOneWidget);
    expect(find.text('备注：张三'), findsOneWidget);
    expect(find.byTooltip('联系人操作'), findsNothing);
    await tester.tap(find.text('Rhett'));
    await tester.pump();
    expect(selected.single.cidNumber, _contactCidNumber);
    expect(find.byType(UserProfilePage), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('contact-search')), '不匹配');
    await tester.pump();
    expect(find.byType(Checkbox), findsNothing);
    expect(selected.single.cidNumber, _contactCidNumber);
    await tester.enterText(find.byKey(const ValueKey('contact-search')), '');
    await tester.pump();
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);
    await tester.tap(checkbox);
    await tester.pump();
    expect(selected, isEmpty);
  });

  testWidgets('身份变化清空聊天选择，禁用期间不改选择', (tester) async {
    final revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    List<UserContact> selected = [];
    Widget page(bool enabled) => _page(
      mode: ContactPickMode.pickForChat,
      identityRevision: revision,
      selectionEnabled: enabled,
      onSelectionChanged: (value) => selected = value,
    );
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(selected.length, 1);
    await tester.pumpWidget(page(false));
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
    revision.value++;
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
  });

  testWidgets('通讯录刷新移除已选关系后同步清空选择', (tester) async {
    final service = _FakeContacts();
    List<UserContact> selected = [];
    await tester.pumpWidget(
      _page(
        mode: ContactPickMode.pickForChat,
        service: service,
        onSelectionChanged: (value) => selected = value,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(selected.length, 1);
    service.contacts = [];
    final refresh = tester
        .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
        .show();
    await tester.pumpAndSettle();
    await refresh;
    expect(service.syncCalls, 1);
    expect(selected, isEmpty);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('未注册身份显示统一注册引导,且不读通讯录', (tester) async {
    final service = _FakeContacts();
    await tester.pumpWidget(
      _page(service: service, currentUserContext: _UnregisteredIdentityCache()),
    );
    await tester.pumpAndSettle();

    // 整页统一引导,不再是假的「空通讯录」。 / The whole page is unified, and it is no longer a fake "empty address book".
    expect(find.text('尚未注册'), findsOneWidget);
    expect(find.text('注册'), findsOneWidget);
    expect(find.text('还没有联系人'), findsNothing);
    expect(find.byKey(const ValueKey('contact-search')), findsNothing);

    // 短路铁证:通讯录一次都没读。 / Short-circuit iron certificate: I have never read the address book.
    expect(service.getContactsCalls, 0);
  });

  testWidgets('已注册身份正常展示通讯录(引导不误伤)', (tester) async {
    final service = _FakeContacts();
    await tester.pumpWidget(_page(service: service));
    await tester.pumpAndSettle();

    expect(find.text('尚未注册'), findsNothing);
    expect(find.byKey(const ValueKey('contact-search')), findsOneWidget);
    expect(service.getContactsCalls, greaterThan(0));
  });

  testWidgets('本机已登记身份更新后原地退出尚未注册页', (tester) async {
    final identityCache = _MutableIdentityCache();
    final revision = ValueNotifier<int>(0);
    final service = _FakeContacts();
    await tester.pumpWidget(
      _page(
        service: service,
        currentUserContext: identityCache,
        identityRevision: revision,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('尚未注册'), findsOneWidget);
    expect(service.getContactsCalls, 0);

    identityCache.registered = true;
    revision.value += 1;
    await tester.pumpAndSettle();

    expect(find.text('尚未注册'), findsNothing);
    expect(find.byKey(const ValueKey('contact-search')), findsOneWidget);
    expect(service.getContactsCalls, greaterThan(0));
  });
}

class _LateSyncContacts extends _FakeContacts {
  final completion = Completer<List<UserContact>>();
  @override
  Future<List<UserContact>> sync() => completion.future;
}

class _FullContactProfileApi extends _FakeProfileApi {
  _FullContactProfileApi() : super(_profile);

  final opened = <ServiceUserIdentity?>[];
  final fullRefreshes = <String>[];

  @override
  Future<CitizenProfileLoadResult> refreshProfile(
    String cidNumber, {
    required SquareSession session,
    required bool userInitiated,
    bool Function()? isCurrent,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
  }) async {
    fullRefreshes.add(cidNumber);
    return const CitizenProfileLoadResult(
      _profile,
      CitizenProfileLoadStatus.updated,
    );
  }

  @override
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) async {
    if (contactCard) return null;
    opened.add(contactUser);
    return ProfileEntryRefreshResult(
      const CitizenProfileLoadResult(
        _profile,
        CitizenProfileLoadStatus.updated,
      ),
      (await sessions.ensureContactSession())!,
    );
  }
}

class _ContactProfileContent implements UserProfileContent {
  @override
  Widget buildTab(
    BuildContext context, {
    required ProfileTab tab,
    required int revision,
    required String cidNumber,
    required SquareSession? session,
    required bool sessionReady,
    required Future<SquareSession?> Function() onSessionExpired,
    required void Function(SquareApiException) onAccessDenied,
    required bool isSelf,
    required bool refreshFailed,
    required VoidCallback onChanged,
  }) {
    expect(cidNumber, _contactCidNumber);
    return Center(key: ValueKey('existing-content-${tab.label}'));
  }

  @override
  Future<void> warmLocalPosts(String cidNumber) async {}

  @override
  Future<void> syncOwnPosts(
    SquareSession session,
    bool Function() isCurrent,
  ) async {}
}

class _PrivateContactProfileApi extends _FakeProfileApi {
  _PrivateContactProfileApi() : super(_profile);

  int accessChecks = 0;

  @override
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) async => ProfileEntryRefreshResult(
    CitizenProfileLoadResult(
      contactCard ? CitizenProfileCard(profile.toJson()) : profile,
      CitizenProfileLoadStatus.updated,
    ),
    (await sessions.ensureContactSession())!,
  );

  @override
  Future<CitizenProfileLoadResult> refreshProfile(
    String targetCid, {
    required SquareSession session,
    required bool userInitiated,
    bool Function()? isCurrent,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
  }) async {
    accessChecks++;
    throw const SquareApiException(
      'private profile',
      statusCode: 403,
      errorCode: 'profile_private',
    );
  }
}

class _ClockedContactCards extends CitizenProfileApi {
  _ClockedContactCards(DateTime Function() now) : super(now: now);

  int reads = 0;

  @override
  Future<CitizenProfileCard> fetchContactCard(
    ServiceUserIdentity user,
    SquareSession session,
  ) async {
    reads++;
    return CitizenProfileCard(_profile.toJson(), user: user);
  }
}

class _RestoringProfileApi extends _FakeProfileApi {
  _RestoringProfileApi() : super(_profile);
  final pending = Completer<ProfileEntryRefreshResult?>();
  int requests = 0;
  @override
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) {
    requests++;
    return pending.future;
  }
}

class _QueuedProfileApi extends _FakeProfileApi {
  _QueuedProfileApi() : super(_profile);
  final pending = <Completer<ProfileEntryRefreshResult?>>[];
  @override
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) {
    final task = Completer<ProfileEntryRefreshResult?>();
    pending.add(task);
    return task.future;
  }
}

class _ChangedProfileCache extends CitizenProfileCache {
  _ChangedProfileCache(this.profile);
  CitizenProfile profile;
  @override
  Future<CitizenProfile?> read(String cidNumber) async => profile;
}

// 验证联系人排序、同步及身份隔离。 / Verify the sorting, synchronization and identity isolation of contacts.

void contactsServiceTests() {
  group('contact_sort_test', suite121);
  group('contact_sync_test', suite122);
  group('通讯录读取边界', () {
    useIsolatedIsar();
    test('进页读取不拉清单，失败后只由显式同步重试', () async {
      ownerAccount = _accountId;
      sessionToken = 'sqs_fixture_original';
      final security = Security(), api = Api();
      final s = UserContactService(
        accountSecurity: security,
        currentUserContext: Current(address: _ownerAccount.cc58Address),
        sessionProvider: Sessions(),
        apiClient: api,
      );
      addTearDown(security.revision.dispose);
      addTearDown(api.close);
      addTearDown(s.dispose);
      api.listFailure = const SquareApiException('offline', statusCode: 503);
      await s.getContacts();
      await s.readSyncState();
      expect(api.reads, 0);
      await s.sync();
      expect(api.reads, 1);
      api.listFailure = null;
      await Future.wait([s.sync(), s.sync()]);
      expect(api.reads, 2);
      await s.getContacts();
      expect(api.reads, 2);
      await s.sync();
      expect(api.reads, 3);
      await s.sync();
      expect(api.reads, 4);
    });
  });
}

// 验证备注字符范围及数字、拼音和英文排序。 / Verify the character range of the notes and the sorting of numbers, pinyin and English.

void suite121() {
  test('备注仅允许汉字及英文字母，可留空', () {
    for (final value in ['', '张三', 'Alice', '张Alice', '重庆']) {
      expect(validateContactRemark(value), value);
    }
    for (final value in ['张三1', 'John Doe', '备注。', ' A', '朋友🙂', 'a\nb']) {
      expect(() => validateContactRemark(value), throwsFormatException);
    }
    expect(() => validateContactRemark('中' * 41), throwsFormatException);
  });
  test('数字首位在前，汉字按拼音首字母，英文忽略大小写', () {
    final values = [
      ('张三', '9'),
      ('alice', '3'),
      ('', '20'),
      ('Bob', '4'),
      ('重庆', '5'),
      ('', '10'),
    ];
    values.sort((a, b) => compareContactKeys(a.$1, a.$2, b.$1, b.$2));
    expect(values.map((v) => v.$1), ['', '', 'alice', 'Bob', '重庆', '张三']);
    expect(values.take(2).map((v) => v.$2), ['10', '20']);
    expect(compareContactKeys('alice', '2', 'Alice', '3'), lessThan(0));
  });
}

// 验证联系人本地优先、增量备份、离线重试及整批合并。 / Verify the local priority of contacts, incremental backup, offline retry and whole batch merge.

const owner = 'CID-1';
late String ownerAccount;
String sessionToken = 'sqs_fixture_original';
IdentityBinding binding() => IdentityBinding(
  genesisHash: _originHash,
  chainId: _originChain,
  cidNumber: owner,

  accountId: ownerAccount,
);

class Security implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw StateError('unexpected security operation');
}

class Current implements CurrentUserContext {
  Current({this.address});
  final String? address;
  bool changed = false;
  bool probeDatabase = false;
  @override
  Future<CurrentUser?> resolve() async {
    if (probeDatabase) {
      await store.UserIsar.instance.read(
        (db) => db.collection<store.Contact>().count(),
      );
    }
    return CurrentUser(
      account: CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.hot,
        walletIndex: 0,
        accountIndex: 0,
        accountId: ownerAccount,
        cc58Address:
            address ?? citizenCc58FromAccountId(testCitizenNetwork, ownerAccount),
        name: '测试',
        createdAtMillis: BigInt.one,
        isDefault: true,
      ),
      binding: changed ? null : binding(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw StateError('unexpected identity operation');
}

class Sessions implements SquareSessionProvider {
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() => ensureContactSession();
  @override
  Future<SquareSession?> ensureContactSession() async {
    calls++;
    return SquareSession(
      deviceId: 'ab' * 32,
      sessionToken: sessionToken,
      userIdentity: binding().userIdentity!,

      accountId: ownerAccount,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw StateError('unexpected session operation');
}

class Api extends SquareApiClient {
  Api() : super(baseUrl: 'https://service.test/api/citizenserve');
  int reads = 0, puts = 0, deletes = 0, pageSize = 1000;
  final records = <String, Map<String, dynamic>>{};
  final sent = <String>[];
  final deleteSelections = <List<String>>[];
  final signedDeletes = <String>[];
  bool partialDeleteFailure = false;
  Object? putFailure, deleteFailure, listFailure;
  int? listFailureAt;
  final putGates = <Completer<void>>[];
  final putStarts = <int, Completer<void>>{};
  Completer<void>? listGate;
  final listStarted = Completer<void>();
  void Function()? afterPut;
  Future<void> waitForPut(int number) => putStarts
      .putIfAbsent(number, Completer<void>.new)
      .future
      .timeout(const Duration(seconds: 3));
  @override
  Future<Map<String, dynamic>> fetchUserContacts({
    required SquareSession session,
    String? cursor,
  }) async {
    reads++;
    sent.add('list');
    if (!listStarted.isCompleted) listStarted.complete();
    final all = records.values
        .map(
          (r) => <String, dynamic>{
            'chain_id': _originChain,
            'genesis_hash': _originHash,
            ...r,
          },
        )
        .toList();
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = (start + pageSize).clamp(0, all.length);
    final result = {
      'is_ok': true,
      'contacts': all.sublist(start, end),
      'next_cursor': end < all.length ? '$end' : null,
    };
    await listGate?.future;
    if (listFailure != null &&
        (listFailureAt == null || listFailureAt == reads)) {
      throw listFailure!;
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> saveUserContact({
    required SquareSession session,
    required String cidNumber,
    required String chainId,
    required String genesisHash,
    required String contactRemark,
    required int changeVersion,
  }) async {
    puts++;
    final number = puts;
    sent.add('put:$cidNumber');
    putStarts.putIfAbsent(number, Completer<void>.new).complete();
    if (number <= putGates.length) await putGates[number - 1].future;
    if (putFailure != null) throw putFailure!;
    final old = records[cidNumber];
    if (old != null && old['change_version'] != changeVersion) {
      return {
        'is_ok': true,
        'contact': <String, dynamic>{
          'chain_id': _originChain,
          'genesis_hash': _originHash,
          ...old,
        },
        'conflict':
            old['deleted'] == true || old['contact_remark'] != contactRemark,
      };
    }
    final contact = {
      'cid_number': cidNumber,
      'chain_id': chainId,
      'genesis_hash': genesisHash,
      'contact_remark': contactRemark,
      'change_version': changeVersion + 1,
      'deleted': false,
    };
    records[cidNumber] = contact;
    afterPut?.call();
    return {'is_ok': true, 'contact': contact, 'conflict': false};
  }

  @override
  Future<Map<String, dynamic>> deleteUserContacts({
    required SquareSession session,
    required Map<String, dynamic> signed,
    List<String>? remainingContacts,
  }) async {
    deletes++;
    signedDeletes.add(jsonEncode(signed));
    final all = ((signed['intent'] as Map)['contacts'] as List).cast<Map>();
    deleteSelections.add(
      remainingContacts?.map((key) => key.split('/').last).toList() ??
          all.map((r) => (r['user'] as Map)['cid_number'] as String).toList(),
    );
    if ((signed['intent'] as Map)['session_hash'] !=
        sha256.convert(utf8.encode(session.sessionToken)).toString()) {
      throw const SquareApiException(
        'synthetic',
        statusCode: 403,
        errorCode: 'contact_delete_session_revoked',
      );
    }
    if (deleteFailure != null) throw deleteFailure!;
    final results = <Map<String, dynamic>>[];
    for (final target in ((signed['intent'] as Map)['contacts'] as List).where(
      (t) =>
          remainingContacts == null ||
          remainingContacts.contains(
            contactKey(((t as Map)['user'] as Map)['cid_number'] as String),
          ),
    )) {
      final identity = (target as Map)['user'] as Map;
      final cid = identity['cid_number'] as String;
      if (partialDeleteFailure && results.isNotEmpty) {
        final done = results
            .map((r) => (r['contact'] as Map)['cid_number'])
            .toSet();
        return {
          'is_ok': true,
          'results': results,
          'remaining_contacts': deleteSelections.last
              .where((id) => !done.contains(id))
              .map(contactKey)
              .toList(),
          'error_code': 'object_storage_unavailable',
          'status_code': 503,
        };
      }
      sent.add('delete:$cid');
      final version = target['change_version'] as int;
      final old = records[cid];
      if (old != null && old['change_version'] != version) {
        results.add({
          'contact': <String, dynamic>{
            'chain_id': _originChain,
            'genesis_hash': _originHash,
            ...old,
          },
          'conflict': old['deleted'] != true,
        });
        continue;
      }
      final row = <String, dynamic>{
        'cid_number': cid,
        'chain_id': identity['chain_id'],
        'genesis_hash': identity['genesis_hash'],
        'contact_remark': '',
        'change_version': version + 1,
        'deleted': true,
      };
      records[cid] = row;
      results.add({'contact': Map<String, dynamic>.of(row), 'conflict': false});
    }
    return {'is_ok': true, 'results': results};
  }
}

void suite122() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late Security security;
  late Current current;
  late Sessions sessions;
  late Api api;
  UserContactService service({bool automatic = true}) => UserContactService(
    accountSecurity: security,
    currentUserContext: current,
    sessionProvider: sessions,
    apiClient: api,
    autoSync: automatic,
  );
  late CitizenSdk sdk;
  var signatures = 0;
  Future<Uint8List> sign(String account, Uint8List payload) async {
    signatures++;
    final result =
        await sdk
                .beginSigning(
                  CitizenSigningIntent(
                    accountId: account,
                    payload: payload,
                    transform: CitizenSigningTransform.raw(),
                  ),
                )
                .result
            as CitizenSigningCompleted;
    return result.signature;
  }

  setUp(() async {
    final opened = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      vaultMode: 1,
    );
    sdk = opened.sdk;
    await sdk
        .importWallet(
          mnemonic:
              "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
        )
        .result;
    ownerAccount =
        (await sdk.getWalletState().result).defaultAccount!.accountId;
    signatures = 0;
    sessionToken = 'sqs_fixture_original';
    security = Security();
    current = Current();
    sessions = Sessions();
    api = Api();
  });
  tearDown(() {
    api.close();
    security.revision.dispose();
  });
  Future<int> rowCount() => store.UserIsar.instance.read(
    (db) => db.collection<store.Contact>().count(),
  );
  Future<store.Contact> row() => store.UserIsar.instance.read(
    (db) async =>
        (await db.collection<store.Contact>().where().findAll()).single,
  );
  Future<void> add(UserContactService s, {String remark = '同事'}) async {
    await s.addContact(
      cidNumber: 'CID-2',
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: remark,
    );
  }

  test('真实 Isar 名片按完整身份和 profile_at 保存，旧响应不能回退昵称', () async {
    final s = service(automatic: false);
    addTearDown(s.dispose);
    await add(s);
    final contact = (await s.getContacts()).single;
    CitizenProfileCard card(String name, int version, {ServiceUserIdentity? user}) =>
        CitizenProfileCard({
          'cid_number': contact.cidNumber,
          'display_name': name,
          'avatar_key': null,
          'profile_at': version,
        }, user: user ?? contact.userIdentity);
    Future<UserContact?> save(CitizenProfileCard profile, {bool current = true}) =>
        s.saveContactCard(contact, profile, binding: binding(), isCurrent: () => current);
    expect((await save(card('新昵称', 7)))?.displayName, '新昵称');
    expect((await save(card('迟到旧值', 6)))?.displayName, '新昵称');
    expect((await save(card('同版迟到', 7)))?.displayName, '新昵称');
    expect(await save(card('另一链用户', 8, user: ServiceUserIdentity(
      cidNumber: contact.cidNumber,
      chainId: contact.chainId,
      genesisHash: '0x${'f' * 64}',
    ))), isNull);
    expect(await save(card('已切换账户', 9), current: false), isNull);
    final changing = save(card('换账户时到达', 10));
    final rejected = expectLater(changing, throwsA(isA<AccountSecurityException>()));
    security.revision.value++;
    await rejected;
    final reopened = service(automatic: false);
    addTearDown(reopened.dispose);
    final stored = (await reopened.getContacts()).single;
    expect(stored.displayName, '新昵称');
    expect(stored.profileAt, 7);
    expect(stored.contactRemark, contact.contactRemark);
    expect(stored.changeVersion, contact.changeVersion);
    expect(sessions.calls, 0);
  });

  test('本地查看搜索所需数据不获取会话，不同步未变内容', () async {
    final s = service(automatic: false);
    await add(s);
    await s.renameContact(contactKey('CID-2'), 'Alice');
    final contact = (await s.getContacts()).single;
    await s.readSyncState();
    expect(contact.contactRemark, 'Alice');
    expect(sessions.calls, 0);
    expect(api.sent, isEmpty);
    await s.flushPending();
    final calls = sessions.calls;
    await add(s, remark: 'Alice');
    await s.renameContact(contactKey('CID-2'), 'Alice');
    await s.getContacts();
    await s.flushPending();
    expect(api.puts, 1);
    expect(api.reads, 0);
    expect(sessions.calls, calls);
  });
  test('云端联系人必须返回完整登记链来源', () {
    expect(
      () => UserContact.fromCloudJson({
        'cid_number': 'CID-2',
        'chain_id': null,
        'genesis_hash': null,
        'contact_remark': '',
        'change_version': 1,
        'deleted': false,
      }),
      throwsFormatException,
    );
  });

  test('同一 CID 的不同登记链或创世哈希分别落库', () async {
    final contacts = service(automatic: false);
    await add(contacts);
    await contacts.addContact(
      cidNumber: 'CID-2',
      chainId: 'another-registry',
      genesisHash: _originHash,
    );
    await contacts.addContact(
      cidNumber: 'CID-2',
      chainId: _originChain,
      genesisHash: '0x${'cd' * 32}',
    );
    final saved = await contacts.getContacts();
    expect(saved, hasLength(3));
    expect(saved.map((contact) => contact.key).toSet(), hasLength(3));
    expect(sessions.calls, 0);
    expect(api.sent, isEmpty);
  });

  test('断网扫码立即保存三个字段，联网后独立数据库恢复', () async {
    final core = await openTestSdk(modules: CitizenSdkModules.qr);
    final sender = service(automatic: false);
    final originalDirectory = IsarCoreBootstrap.debugTestDirectoryOverride;
    final receiverDirectory = await Directory.systemTemp.createTemp(
      'contact_receiver_',
    );
    addTearDown(() async {
      try {
        await store.UserIsar.instance.resetForTest();
      } finally {
        IsarCoreBootstrap.debugTestDirectoryOverride = originalDirectory;
        await receiverDirectory.delete(recursive: true);
        await core.sdk.close();
      }
    });
    final qr = await core.sdk.encodeDocument(
      CitizenQrContent.userContact(
        cidNumber: 'CID-2',
        chainId: _originChain,
        genesisHash: _originHash,
      ),
    );
    final decoded = await core.sdk.parseForPurpose(
      qr.canonicalText,
      CitizenQrScanPurpose.contact,
    );
    Future<ContactImportResult> scan() =>
        addUserQrContact(contactService: sender, body: decoded.document);
    expect((await scan()).created, isTrue);
    expect(sessions.calls, 0);
    expect(api.sent, isEmpty);
    var saved = await row();
    expect(
      (saved.cidNumber, saved.chainId, saved.genesisHash),
      ('CID-2', _originChain, _originHash),
    );
    expect(saved.pendingAction, 'put');
    await sender.renameContact(contactKey('CID-2'), '同事');
    await sender.flushPending();
    final requests = List.of(api.sent);
    final duplicate = await scan();
    expect(duplicate.created, isFalse);
    expect(duplicate.contact.contactRemark, '同事');
    await sender.flushPending();
    expect(api.sent, requests);
    expect(api.records['CID-2']?['chain_id'], _originChain);
    expect(api.records['CID-2']?['genesis_hash'], _originHash);

    await store.UserIsar.instance.resetForTest();
    IsarCoreBootstrap.debugTestDirectoryOverride = receiverDirectory.path;
    final receiver = service(automatic: false);
    expect(await receiver.getContacts(), isEmpty);
    await receiver.sync();
    saved = await row();
    expect(
      (saved.cidNumber, saved.chainId, saved.genesisHash),
      ('CID-2', _originChain, _originHash),
    );
    expect(saved.contactRemark, '同事');
  });
  test('自动新增与备注修改各只上传变化项，不读取清单', () async {
    final s = service();
    await add(s);
    await s.flushPending();
    expect(api.puts, 1);
    expect(api.records['CID-2']!['contact_remark'], '同事');
    await s.renameContact(contactKey('CID-2'), 'Bob');
    await s.flushPending();
    expect(api.puts, 2);
    expect(api.reads, 0);
    expect(api.records['CID-2']!['contact_remark'], 'Bob');
    await add(s, remark: '');
    await s.flushPending();
    expect(api.puts, 2);
  });
  test('离线变更同条落盘，重新打开后只补发最终值', () async {
    final s = service(automatic: false);
    await add(s);
    await s.renameContact(contactKey('CID-2'), 'Bob');
    await (await store.UserIsar.instance.db()).close();
    final reopened = service(automatic: false);
    expect((await reopened.getContacts()).single.contactRemark, 'Bob');
    await reopened.flushPending();
    expect(api.puts, 1);
    expect(api.reads, 0);
    expect((await row()).pendingAction, '');
  });
  test('删除立即隐藏，失败保留待发，成功保留高版本删除标记', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    expect(await s.deleteContact(contactKey('CID-2'), signer: sign), isEmpty);
    expect(await rowCount(), 1);
    api.deleteFailure = const SocketException('synthetic');
    await s.flushPending();
    expect(await s.getContacts(), isEmpty);
    expect((await row()).pendingAction, 'delete');
    expect(api.records, hasLength(1));
    api.deleteFailure = null;
    await s.flushPending();
    expect(await rowCount(), 1);
    expect(api.records['CID-2']!['deleted'], isTrue);
    expect(signatures, 1);
    final requests = api.sent.length;
    await s.deleteContact(contactKey('CID-2'), signer: sign);
    await s.flushPending();
    expect(api.sent.length, requests);
  });
  test('下拉先补发再完整读取，云端备注覆盖已确认旧值，未变项不上传', () async {
    final s = service(automatic: false);
    await add(s);
    await s.sync();
    expect(api.sent, ['put:CID-2', 'list']);
    api.records['CID-2']!['contact_remark'] = '远端';
    api.records['CID-2']!['change_version'] = 30;
    expect((await s.sync()).single.contactRemark, '远端');
    expect(api.puts, 1);
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '',
      'change_version': 31,
      'deleted': true,
    };
    expect(await s.sync(), isEmpty);
    expect(await rowCount(), 1);
    expect(api.puts, 1);
  });
  test('云端完整分页读取恢复全部备注，不逐条写回', () async {
    api.pageSize = 1;
    for (var i = 2; i < 5; i++) {
      api.records['CID-$i'] = {
        'cid_number': 'CID-$i',
        'contact_remark': '朋友',
        'change_version': i,
        'deleted': false,
      };
    }
    final s = service();
    expect(await s.sync(), hasLength(3));
    expect(api.reads, 3);
    expect(api.puts + api.deletes, 0);
  });
  test('同步中再次编辑，旧回执不能清除新变更', () async {
    api.putGates.addAll([Completer<void>(), Completer<void>()]);
    final s = service();
    await add(s);
    await api.waitForPut(1);
    await s.renameContact(contactKey('CID-2'), 'Bob');
    api.putGates[0].complete();
    await api.waitForPut(2);
    expect((await row()).pendingAction, 'put');
    expect((await s.getContacts()).single.contactRemark, 'Bob');
    api.putGates[1].complete();
    await s.flushPending();
    expect(api.records['CID-2']!['contact_remark'], 'Bob');
    expect((await row()).pendingAction, '');
  });
  test('拉取期间新修改保留，并在当前全量任务后上传', () async {
    final s = service();
    await add(s);
    await s.flushPending();
    api.listGate = Completer<void>();
    final refreshing = s.sync();
    await api.listStarted.future;
    await s.renameContact(contactKey('CID-2'), 'Bob');
    api.listGate!.complete();
    await refreshing;
    await s.flushPending();
    expect((await s.getContacts()).single.contactRemark, 'Bob');
    expect(api.records['CID-2']!['contact_remark'], 'Bob');
  });
  test('同时到达的补传事件共用一次在途写入，失败不排队重试', () async {
    final s = service(automatic: false);
    await add(s);
    api.putGates.add(Completer<void>());
    api.putFailure = const SocketException('synthetic');
    final first = s.flushPending();
    await api.waitForPut(1);
    final second = s.flushPending();
    await pumpEventQueue();
    api.putGates[0].complete();
    await Future.wait([first, second]);
    expect(api.puts, 1);
    expect(api.reads, 0);
    expect((await row()).pendingAction, 'put');
  });
  test('并发下拉共用一次清单请求', () async {
    final s = service();
    api.listGate = Completer<void>();
    final first = s.sync();
    await api.listStarted.future;
    final second = s.sync();
    await pumpEventQueue();
    expect(api.reads, 1);
    api.listGate!.complete();
    await Future.wait([first, second]);
    expect(api.reads, 1);
  });
  test('拉取失败保留本地联系人，补发不会重试全量拉取', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    api.listFailure = const SocketException('synthetic');
    expect((await s.sync()).single.contactRemark, '同事');
    final failed = await s.readSyncState();
    expect(failed.phase, ContactSyncPhase.offline);
    expect(failed.retryByPull, isTrue);
    await s.flushPending();
    expect(api.reads, 1);
    expect(api.puts, 1);
    expect((await s.readSyncState()).retryByPull, isTrue);
    expect((await s.readSyncState()).phase, isNot(ContactSyncPhase.synced));
    api.listFailure = null;
    expect(await s.sync(), hasLength(1));
    expect((await s.readSyncState()).phase, ContactSyncPhase.synced);
  });
  test('待发失败不读取整本，也不覆盖尚未备份的本地备注', () async {
    final s = service(automatic: false);
    await add(s);
    api.putFailure = const SocketException('synthetic');
    await s.sync();
    expect(api.puts, 1);
    expect(api.reads, 0);
    expect((await s.getContacts()).single.contactRemark, '同事');
    expect((await row()).pendingAction, 'put');
    api.putFailure = null;
    await s.flushPending();
    expect(api.puts, 2);
    expect(api.reads, 0);
  });
  test('身份读取不在主库事务内，迟到回执不能清除原属主待发动作', () async {
    current.probeDatabase = true;
    final s = service(automatic: false);
    await add(s);
    api.afterPut = () => current.changed = true;
    await s.flushPending();
    expect((await row()).pendingAction, 'put');
    expect((await row()).ownerCidNumber, owner);
  });
  test('拒绝自身和不合法备注，未发起任何云端操作', () async {
    final s = service();
    await expectLater(
      s.addContact(
        cidNumber: owner,
        chainId: _originChain,
        genesisHash: _originHash,
        contactRemark: '',
      ),
      throwsFormatException,
    );
    await expectLater(
      s.addContact(
        cidNumber: 'CID-2',
        chainId: _originChain,
        genesisHash: _originHash,
        contactRemark: '朋友1',
      ),
      throwsFormatException,
    );
    expect(api.sent, isEmpty);
    expect(sessions.calls, 0);
  });
  test('批量删除只签一次，备份失败重试不重签，其他副本恢复不签名', () async {
    final a = service(automatic: false);
    await add(a);
    await a.addContact(
      cidNumber: 'CID-3',
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: '朋友',
    );
    await a.flushPending();
    await a.deleteContacts([
      contactKey('CID-3'),
      contactKey('CID-2'),
      contactKey('CID-2'),
    ], signer: sign);
    expect(signatures, 1);
    expect(await a.getContacts(), isEmpty);
    api.deleteFailure = const SocketException('synthetic');
    await a.flushPending();
    api.deleteFailure = null;
    await a.flushPending();
    expect(signatures, 1);
    await store.UserIsar.instance.writeTxn((db) async {
      await db.collection<store.Contact>().clear();
      for (final cid in ['CID-2', 'CID-3']) {
        await db.collection<store.Contact>().put(
          store.Contact()
            ..ownerCidNumber = owner
            ..ownerIdentity = contactKey(owner)
            ..chainId = _originChain
            ..genesisHash = _originHash
            ..cidNumber = cid
            ..contactRemark = '朋友'
            ..changeVersion = 1
            ..deleted = false,
        );
      }
    });
    final b = service(automatic: false);
    await b.sync();
    expect(await b.getContacts(), isEmpty);
    expect(signatures, 1);
  });
  test('高版本删除覆盖旧待发修改，不复活联系人', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    await s.renameContact(contactKey('CID-2'), '旧修改');
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '',
      'change_version': 2,
      'deleted': true,
    };
    await s.sync();
    expect(await s.getContacts(), isEmpty);
    expect((await row()).changeVersion, 2);
  });
  test('第二页失败不应用第一页，保留完整本机通讯录', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    api.pageSize = 1;
    api.records['CID-3'] = {
      'cid_number': 'CID-3',
      'contact_remark': '朋友',
      'change_version': 1,
      'deleted': false,
    };
    api.listFailure = const SocketException('synthetic');
    api.listFailureAt = api.reads + 2;
    await s.sync();
    expect((await s.getContacts()).single.cidNumber, 'CID-2');
  });
  test('错误钱包签名不能删除，也不保存待发批次', () async {
    final s = service(automatic: false);
    await add(s);
    await expectLater(
      s.deleteContact(
        contactKey('CID-2'),
        signer: (_, _) async => Uint8List(64),
      ),
      throwsA(isA<Exception>()),
    );
    expect(await s.getContacts(), hasLength(1));
    expect((await row()).pendingAction, 'put');
  });
  test('本机删除和备注只有一个正式版本，未提交不伪造版本', () async {
    final s = service(automatic: false);
    await add(s);
    expect((await row()).changeVersion, 0);
    await s.flushPending();
    expect((await row()).changeVersion, 1);
    await s.renameContact(contactKey('CID-2'), '新备注');
    expect((await row()).changeVersion, 1);
    await s.flushPending();
    expect((await row()).changeVersion, 2);
  });
  test('写入失败不自动重试，前后台切换后仍保留待发记录', () async {
    final s = service();
    api.putFailure = const SocketException('synthetic');
    await add(s);
    await api.waitForPut(1);
    await s.flushPending();
    final sent = api.puts;
    s.setForeground(false);
    s.setForeground(true);
    await s.getContacts();
    expect(api.puts, sent);
    expect((await row()).pendingAction, 'put');
    expect(s.syncState.value.phase, ContactSyncPhase.offline);
    s.dispose();
  });
  test('删除后重新添加只继续原版本计数，仍只有一次删除签名', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    await s.deleteContact(contactKey('CID-2'), signer: sign);
    await s.addContact(
      cidNumber: 'CID-2',
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: '新备注',
    );
    await s.flushPending();
    expect((await s.getContacts()).single.changeVersion, 3);
    expect((await s.getContacts()).single.contactRemark, '新备注');
    expect(signatures, 1);
  });
  test('冲突回执遇本机再次改备注不能复活高版本删除', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    api.putGates.addAll([Completer<void>()..complete(), Completer<void>()]);
    await s.renameContact(contactKey('CID-2'), '旧修改');
    final flushing = s.flushPending();
    await api.waitForPut(2);
    await s.renameContact(contactKey('CID-2'), '再次修改');
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '',
      'change_version': 2,
      'deleted': true,
    };
    api.putGates[1].complete();
    await flushing;
    expect(await s.getContacts(), isEmpty);
    expect(api.puts, 2);
    expect((await row()).changeVersion, 2);
  });
  test('当前待发备注直接备份，唯一版本不建立额外基线', () async {
    final s = service(automatic: false);
    await store.UserIsar.instance.writeTxn(
      (db) => db.collection<store.Contact>().put(
        store.Contact()
          ..ownerCidNumber = owner
          ..ownerIdentity = contactKey(owner)
          ..chainId = _originChain
          ..genesisHash = _originHash
          ..cidNumber = 'CID-2'
          ..contactRemark = '未备份'
          ..changeVersion = 8
          ..pendingAction = 'put',
      ),
    );
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '原备注',
      'change_version': 8,
      'deleted': false,
    };
    await s.getContacts();
    expect((await row()).changeVersion, 8);
    expect((await row()).deleted, isFalse);
    await s.sync();
    expect((await row()).contactRemark, '未备份');
    expect((await row()).pendingAction, isEmpty);
    expect((await row()).changeVersion, 9);
    expect(api.puts, 1);
    await s.renameContact(contactKey('CID-2'), '未备份');
    await s.flushPending();
    expect(api.records['CID-2']!['contact_remark'], '未备份');
    expect((await row()).changeVersion, 9);
    expect(api.puts, 1);
  });
  test('当前资料下载失败，内容计数和已同步状态均不变', () async {
    final s = service(automatic: false);
    await store.UserIsar.instance.writeTxn(
      (db) => db.collection<store.Contact>().put(
        store.Contact()
          ..ownerCidNumber = owner
          ..ownerIdentity = contactKey(owner)
          ..chainId = _originChain
          ..genesisHash = _originHash
          ..cidNumber = 'CID-2'
          ..contactRemark = '本机资料'
          ..changeVersion = 8,
      ),
    );
    api.listFailure = const SocketException('synthetic');
    await s.sync();
    expect((await row()).contactRemark, '本机资料');
    expect((await row()).changeVersion, 8);
    expect((await row()).deleted, isFalse);
    expect((await row()).pendingAction, isEmpty);
    expect(api.puts, 0);
  });
  test('下载期间新编辑使用事务内最新行，不被低版本云端覆盖', () async {
    final s = service(automatic: false);
    await store.UserIsar.instance.writeTxn(
      (db) => db.collection<store.Contact>().put(
        store.Contact()
          ..ownerCidNumber = owner
          ..ownerIdentity = contactKey(owner)
          ..chainId = _originChain
          ..genesisHash = _originHash
          ..cidNumber = 'CID-2'
          ..contactRemark = '原本机'
          ..changeVersion = 8,
      ),
    );
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '云端',
      'change_version': 1,
      'deleted': false,
    };
    api.listGate = Completer<void>();
    final syncing = s.sync();
    await api.listStarted.future;
    await s.renameContact(contactKey('CID-2'), '新编辑');
    api.listGate!.complete();
    await syncing;
    expect((await row()).contactRemark, '新编辑');
    expect((await row()).pendingAction, 'put');
    expect((await row()).changeVersion, 8);
    expect(api.puts, 0);
  });
  test('缺少批次授权的待删不自动发送，原删除入口整批签一次', () async {
    final s = service(automatic: false);
    await store.UserIsar.instance.writeTxn(
      (db) => db.collection<store.Contact>().put(
        store.Contact()
          ..ownerCidNumber = owner
          ..ownerIdentity = contactKey(owner)
          ..chainId = _originChain
          ..genesisHash = _originHash
          ..cidNumber = 'CID-2'
          ..contactRemark = '同事'
          ..changeVersion = 1
          ..pendingAction = 'delete',
      ),
    );
    api.records['CID-2'] = {
      'cid_number': 'CID-2',
      'contact_remark': '同事',
      'change_version': 1,
      'deleted': false,
    };
    await s.sync();
    expect(signatures, 0);
    expect(api.deletes, 0);
    expect((await row()).pendingAction, 'delete');
    expect((await row()).deleteBatch, isEmpty);
    expect(await s.getContacts(), hasLength(1));
    await s.deleteContact(contactKey('CID-2'), signer: sign);
    await s.flushPending();
    expect(signatures, 1);
    expect(api.records['CID-2']!['deleted'], isTrue);
  });
  test('换绑后旧授权永久拒绝不阻塞其它备份与下拉恢复', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    await s.deleteContact(contactKey('CID-2'), signer: sign);
    sessionToken = 'sqs_fixture_reissued';
    security.revision.value++;
    await s.addContact(
      cidNumber: 'CID-3',
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: '朋友',
    );
    await s.sync();
    expect(signatures, 1);
    expect(api.deletes, 1);
    expect(api.reads, 1);
    expect(api.records.containsKey('CID-3'), isTrue);
    expect(await s.getContacts(), hasLength(2));
    await s.sync();
    expect(api.deletes, 1);
    expect(
      await store.UserIsar.instance.read(
        (db) => db.collection<store.ContactDeleteBatch>().count(),
      ),
      0,
    );
  });
  test('部分回执保存已完成项，剩余子集重试复用同一份签名', () async {
    final s = service(automatic: false);
    await add(s);
    await s.addContact(
      cidNumber: 'CID-3',
      chainId: _originChain,
      genesisHash: _originHash,
      contactRemark: '朋友',
    );
    await s.flushPending();
    await s.deleteContacts([
      contactKey('CID-2'),
      contactKey('CID-3'),
    ], signer: sign);
    api.partialDeleteFailure = true;
    await s.flushPending();
    api.partialDeleteFailure = false;
    await s.flushPending();
    expect(api.deleteSelections, [
      ['CID-2', 'CID-3'],
      ['CID-3'],
    ]);
    expect(api.signedDeletes[0], api.signedDeletes[1]);
    expect(signatures, 1);
    expect(await s.getContacts(), isEmpty);
  });
  test('429等待不能被新变更、身份广播或前后台同步绕过', () async {
    final s = service(automatic: false);
    await add(s);
    api.putFailure = const SquareApiException(
      'synthetic',
      statusCode: 429,
      retryAfter: Duration(milliseconds: 150),
    );
    await s.flushPending();
    expect(api.puts, 1);
    s.setForeground(false);
    s.setForeground(true);
    s.invalidate();
    await s.renameContact(contactKey('CID-2'), '新备注');
    await s.flushPending();
    await s.sync();
    expect(api.puts, 1);
    expect(api.reads, 0);
    await Future<void>.delayed(const Duration(milliseconds: 180));
    api.putFailure = null;
    await s.flushPending();
    expect(api.puts, 2);
    s.dispose();
  });
  test('排队的同步任务也必须遵守刚建立的429等待', () async {
    final s = service(automatic: false);
    await add(s);
    api.putGates.add(Completer<void>());
    api.putFailure = const SquareApiException(
      'synthetic',
      statusCode: 429,
      retryAfter: Duration(milliseconds: 150),
    );
    final flushing = s.flushPending();
    await api.waitForPut(1);
    final syncing = s.sync();
    await pumpEventQueue();
    api.putGates[0].complete();
    await Future.wait([flushing, syncing]);
    expect(api.puts, 1);
    expect(api.reads, 0);
    s.dispose();
  });
  test('两个隔离本机数据库经R2恢复删除结果，B不重新签名', () async {
    final directoryA = IsarCoreBootstrap.debugTestDirectoryOverride!;
    final directoryB = Directory.systemTemp.createTempSync('replica-b-');
    addTearDown(() async {
      await (await store.UserIsar.instance.db()).close();
      IsarCoreBootstrap.debugTestDirectoryOverride = directoryA;
      if (directoryB.existsSync()) directoryB.deleteSync(recursive: true);
    });
    final a = service(automatic: false);
    await add(a);
    await a.flushPending();
    await (await store.UserIsar.instance.db()).close();
    IsarCoreBootstrap.debugTestDirectoryOverride = directoryB.path;
    final b = service(automatic: false);
    expect(await b.getContacts(), isEmpty);
    await b.sync();
    expect(await b.getContacts(), hasLength(1));
    await (await store.UserIsar.instance.db()).close();
    IsarCoreBootstrap.debugTestDirectoryOverride = directoryA;
    await a.deleteContact(contactKey('CID-2'), signer: sign);
    await a.flushPending();
    expect(signatures, 1);
    await (await store.UserIsar.instance.db()).close();
    IsarCoreBootstrap.debugTestDirectoryOverride = directoryB.path;
    await b.sync();
    expect(await b.getContacts(), isEmpty);
    expect((await row()).changeVersion, 2);
    expect(signatures, 1);
  });
  test('恢复失败后补传新修改不能假报恢复成功', () async {
    final s = service(automatic: false);
    await add(s);
    await s.flushPending();
    api.listFailure = const SocketException('synthetic');
    await s.sync();
    await s.renameContact(contactKey('CID-2'), '新备注');
    await s.flushPending();
    expect(api.reads, 1);
    expect(api.records['CID-2']!['contact_remark'], '新备注');
    expect((await s.readSyncState()).retryByPull, isTrue);
    expect((await s.readSyncState()).phase, isNot(ContactSyncPhase.synced));
    api.listFailure = null;
    await s.sync();
    expect((await s.readSyncState()).retryByPull, isFalse);
    expect((await s.readSyncState()).phase, ContactSyncPhase.synced);
  });
}
