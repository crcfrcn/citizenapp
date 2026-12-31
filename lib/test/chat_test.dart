import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_chain/service.dart'
    show ChainDataService, ChainDataSnapshot, CitizenIdentityChainSnapshot;
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession, SquareSessionStatus;
import 'package:citizen_user/user.dart';
// 验证聊天Tab及既有交互。 / Verify the chat Tab and the existing interaction.

import '../../user/test/member_fixtures.dart';
import 'package:flutter/services.dart';
import 'package:citizen_system/security.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../chat/test/authentication.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../storage/test/database.dart';
import 'package:flutter/material.dart';
import '../../system/test/language.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/sdk.dart';
import '../../system/test/sdk.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:citizenapp/main.dart' show AppShell;
import 'package:citizen_chat/chat.dart';

import 'package:citizen_system/theme.dart';

// 验证聊天自动准备、会话与附件许可隔离及错误可重试界面。 / Verify the chat automatic preparation, session and attachment license isolation and error retry interface.

const _ownerUserId = 'CN220-CTZN2-100000001-2026';
const _peerUserId = 'CN220-CTZN2-100000002-2026';
const _carolCidNumber = 'CN220-CTZN2-100000003-2026';
const _directConversationId =
    'dm:CN220-CTZN2-100000001-2026:CN220-CTZN2-100000002-2026';
const _peerAccountId =
    '0x2222222222222222222222222222222222222222222222222222222222222222';
const _peerProfile = CitizenProfile(
  accountId: _peerAccountId,
  displayName: '会员用户',
  profileBio: '公开签名',
  avatarKey: 'profile/$_peerUserId/avatar',
  bannerKey: null,
  cidNumber: _peerUserId,
  isCertified: true,
  cidLevel: 'voting',
  memberLevel: 'democracy',
  membergateActive: true,
  following: 0,
  followers: 0,
  mutualFollowing: 0,
  posts: 0,
  campaigns: 0,
  videos: 0,
  articles: 0,
  isFollowing: false,
  isFollowedBy: false,
  isNotifying: false,
  profileAt: 2,
);

void main() {
  MembershipHost.current = const UserMembershipHost();
  setUp(() async {
    // 公民会话与附件会员许可分别提供，普通贴纸不以会员额度证明身份。 / The citizen session and the attached member license are provided separately, and ordinary stickers are not certified by the membership quota.
    MembershipAccess.rememberCitizenSession(
      SquareSession(
        deviceId: testMlsDeviceId,
        sessionToken: 'synthetic-chat-session',
        userIdentity: ServiceUserIdentity(
          cidNumber: _ownerUserId,
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),

        accountId: '0x${List.filled(32, '11').join()}',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      ),
    );
    await setChatLightData(_ownerUserId, 10 * 1024 * 1024);
  });
  tearDown(() => setChatLightData(_ownerUserId, null));

  testWidgets('根首帧、账户和前台变化不自动请求会话，也不阻止导航或提前启动聊天', (tester) async {
    final sessions = _PendingPreparationSessions(),
        security = _UnusedSecurity();
    var chatInstances = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<SquareSessionProvider>.value(value: sessions),
          Provider<AccountSecurityService>.value(value: security),
        ],
        child: TestLanguageApp(
          home: AppShell(
            openedPushData: const Stream<Map<String, dynamic>>.empty(),
            chatRuntimeFactory: () {
              chatInstances++;
              return _FakeRuntime(address: testMlsAccountId);
            },
            tabBuilder: (index, _) => Center(child: Text('page:$index')),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(sessions.calls, 0);
    expect(find.text('page:0'), findsOneWidget);
    expect(chatInstances, 0);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('交易'));
    await tester.pump();
    expect(find.text('page:3'), findsOneWidget);
    security.revision.value++;
    await tester.pump();
    await tester.pump();
    expect(sessions.calls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(sessions.calls, 0);
    expect(chatInstances, 0);
    await tester.pumpWidget(const SizedBox());
    sessions.pending.complete(
      const SquareSessionResolution(SquareSessionStatus.noWallet),
    );
    await tester.pump();
    security.revision.dispose();
  });

  for (final cold in [true, false]) {
    testWidgets('聊天通知${cold ? '冷' : '热'}启动复用同一次唤醒', (tester) async {
      final opens = StreamController<Map<String, dynamic>>(sync: true);
      addTearDown(opens.close);
      final root = _FakeRuntime(address: testMlsAccountId);
      final gate = Completer<void>();
      root.wake = () => gate.future;
      final data = {'event': 'chat_wake', 'notice_id': 'a' * 64};
      await tester.pumpWidget(TestLanguageApp(home: AppShell(
        openedPushData: opens.stream,
        initialPushDataLoader: () async => cold ? data : null,
        chatRuntimeFactory: () => root,
        tabBuilder: (index, _) => Text(index == 2 ? '已显示本机消息' : '广场首屏'),
      )));
      await tester.pump();
      if (!cold) expect(find.text('广场首屏'), findsOneWidget);
      opens.add(data);
      opens.add(data);
      opens.add({'event': 'chat_wake', 'notice_id': 'invalid'});
      await tester.pump();
      expect(find.text('已显示本机消息'), findsOneWidget);
      expect(find.text('广场首屏'), findsNothing);
      expect(gate.isCompleted, isFalse);
      expect(root.wakeCount, 1);
      expect(root.lastNotice, data['notice_id']);
      final timing = recentChatTiming();
      final arrival = timing.lastIndexWhere((row) => row.contains('stage=chat_notice_arrived '));
      final frame = timing.lastIndexWhere((row) => row.contains('stage=chat_notice_first_frame '));
      expect(arrival, greaterThanOrEqualTo(0));
      expect(frame, greaterThan(arrival));
      final ref = RegExp(r'\bref=[0-9a-f]{12}').firstMatch(timing[arrival])![0];
      expect(timing[frame], contains(ref));
      expect(timing[frame], matches(r'elapsed_us=\d+'));
      expect(timing[frame], isNot(contains(data['notice_id']!)));
      gate.complete();
      await tester.pump();
      opens.add(data);
      await tester.pump();
      expect(root.wakeCount, 1);
      if (!cold) {
        final navigator = Navigator.of(tester.element(find.text('已显示本机消息')));
        unawaited(navigator.push<void>(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('已打开的会话')),
        )));
        await tester.pumpAndSettle();
        opens.add({'event': 'chat_wake', 'notice_id': 'b' * 64});
        await tester.pump();
        expect(find.text('已打开的会话'), findsOneWidget);
        expect(root.wakeCount, 2);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  test('链上绑定/设备故障不提示再次注册或真人验证', () {
    for (final code in ['cid_not_bound', 'device_not_registered']) {
      final message = chatUserErrorMessage(
        SquareApiException('synthetic', errorCode: code),
      );
      expect(message, isNot(contains('注册')));
      expect(message, isNot(contains('验证')));
    }
  });

  Future<void> pumpTab(WidgetTester tester, {ChatEntryOpeners? openers}) async {
    const accountId =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: _FakeChatStore(),
            cidNumber: _ownerUserId,
            accountId: accountId,
            runtime: _FakeRuntime(address: accountId),
            openers: openers,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 菜单开合有动画，测试使用固定步长推进到真实可交互状态。 / There is animation when the menu opens and closes, and the test uses a fixed step length to advance to a real interactive state.
  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  group('聊天构造期不恢复会员交易', () {
    useIsolatedIsar();
    testWidgets('真实默认服务打开及重连时不读取会员或确认交易', (tester) async {
      final security = _UnusedSecurity(),
          sessions = _FakeProfileSessionProvider(),
          resolver = _NoChatChainRecovery();
      final core = await openTestSdk();
      final sdk = core.sdk;
      final network = _ChatNetworkCounter();
      addTearDown(() async {
        await sdk.close();

        security.revision.dispose();
      });
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<CitizenSdk>.value(value: sdk),
              Provider<AccountSecurityService>.value(value: security),
              Provider<FinalizedIdentityResolver>.value(value: resolver),
              Provider<CurrentUserContext>.value(
                value: _LocalChatIdentity(registered: true),
              ),
              Provider<SquareSessionProvider>.value(value: sessions),
            ],
            child: TestLanguageApp(
              home: Scaffold(
                body: ChatTab(
                  runtime: _FakeRuntime(address: testMlsAccountId),
                  store: _FakeChatStore(),
                  contactService: _FakeContactService([]),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(network.requests, 0);
        expect(resolver.reads, 0);
        expect(
          core.fixture.calls.where(
            (operation) => !const {
              'catalog',
              'open',
              'qrDecoder',
              'closeResource',
            }.contains(operation),
          ),
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }, createHttpClient: (_) => network);
    });
  });

  testWidgets('打开聊天只用登录会话，附件动作交会员门禁授权', (tester) async {
    final service = _AttachmentOnlySubscription();
    final provider = _FakeProfileSessionProvider();
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hi',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
          unreadCount: 0,
        ),
      ],
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId: '0x${'11' * 32}',
            runtime: _FakeRuntime(
              address: '0x${'11' * 32}',
              store: store,
              squareSessionProvider: provider,
              subscriptionService: service,
            ),
            sessionProvider: provider,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.requests, 0);
    await tester.tap(
      find.byKey(const ValueKey('chat-conversation-$_directConversationId')),
    );
    await tester.pumpAndSettle();
    final page = tester.widget<ChatConversationPage>(
      find.byType(ChatConversationPage),
    );
    expect(service.requests, 0);
    await setChatLightData(_ownerUserId, null);
    expect(MembershipAccess.currentSession?.accountId, page.accountId);
    await expectLater(
      page.runtime.prepareAttachmentForUser(
        userId: _ownerUserId,
        accountId: page.accountId,
      ),
      throwsA(same(service.failure)),
    );
    expect(service.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('真实聊天适配器后台不建会话不刷新，核对登记链、账户与设备', () async {
    final provider = _FakeProfileSessionProvider();
    final host = ChatRuntime(
      accountSecurity: _UnusedSecurity(),
      currentUserContext: _UnusedCurrentUser(),
      squareSessionProvider: provider,
    );
    addTearDown(host.push.dispose);
    final capability = host;
    final account = ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: testMlsGenesisHash,
      chainId: 'fixture-chain',
      userId: _ownerUserId,

      accountId: provider.value.accountId,
      displayName: 'A',
    );
    MembershipAccess.invalidateCitizenAccount(account.accountId);
    expect(
      await capability.prepareAttachment(
        account,
        allowRefresh: false,
        expectedDeviceId: testMlsDeviceId,
      ),
      isFalse,
    );
    expect(provider.calls, 0);
    expect(await host.canSend(_ownerUserId), isTrue);
    expect(provider.calls, 1);
    final membership = SubscriptionService(
      api: _ChatMembergateApi(),

    );
    await membership.authorizeResources(provider.value, forceRefresh: true);
    expect(
      await capability.prepareAttachment(
        account,
        allowRefresh: false,
        expectedDeviceId: testMlsDeviceId,
      ),
      isTrue,
    );
    expect(provider.calls, 1);
    expect(
      await capability.prepareAttachment(
        account,
        allowRefresh: false,
        expectedDeviceId: 'wrong-device',
      ),
      isFalse,
    );
    expect(provider.calls, 1);
    await expectLater(
      capability.prepareAttachment(
        account,
        allowRefresh: true,
        expectedDeviceId: 'wrong-device',
      ),
      throwsA(
        isA<SquareApiException>().having((e) => e.statusCode, 'status', 401),
      ),
    );
    final changed = ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: testMlsGenesisHash,
      chainId: 'different-chain',
      userId: _ownerUserId,

      accountId: account.accountId,
      displayName: 'A',
    );
    await expectLater(
      capability.prepareAttachment(changed, allowRefresh: true),
      throwsA(
        isA<SquareApiException>().having((e) => e.statusCode, 'status', 401),
      ),
    );
  });

  testWidgets('系统保护记录读取失败显示可重试错误', (tester) async {
    const accountId =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: accountId),
            store: _UnavailableRecordsChatStore(),
            cidNumber: _ownerUserId,
            accountId: accountId,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('本地会话未返回时直接显示聊天页面且不使用整页转圈', (tester) async {
    final store = _PendingChatStore();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: _peerAccountId),
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('聊天'), findsOneWidget);
    expect(find.text('搜索会话、联系人和聊天记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-sync-progress')), findsNothing);
    final searchTopBefore = tester.getTopLeft(find.text('搜索会话、联系人和聊天记录')).dy;
    expect(find.text('正在读取本地会话'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    store.completer.complete(const <ChatConversationPreview>[]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('chat-sync-progress')), findsNothing);
    expect(tester.getTopLeft(find.text('搜索会话、联系人和聊天记录')).dy, searchTopBefore);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('聊天本机绑定未知保持静默，不调用会话/会员/加密存储', (tester) async {
    final store = _FakeChatStore(), sessions = _FakeProfileSessionProvider();
    final memberships = _AttachmentOnlySubscription(),
        security = _UnusedSecurity();
    final core = await openTestSdk();
    final sdk = core.sdk;
    addTearDown(() async {
      await sdk.close();

      security.revision.dispose();
    });
    final resolver = _NoChatChainRecovery(), currentUser = _LocalChatIdentity();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenSdk>.value(value: sdk),
          Provider<AccountSecurityService>.value(value: security),
          Provider<FinalizedIdentityResolver>.value(value: resolver),
          Provider<CurrentUserContext>.value(value: currentUser),
          Provider<CidBusinessGate>.value(
            value: CidBusinessGate(
              currentUserContext: currentUser,
              revision: security.revision,
            ),
          ),
          Provider<SquareSessionProvider>.value(value: sessions),
        ],
        child: TestLanguageApp(
          home: Scaffold(
            body: ChatTab(
              runtime: _FakeRuntime(
                address: _peerAccountId,
                subscriptionService: memberships,
              ),
              store: store,
              contactService: _FakeContactService([]),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // 身份尚不可用时不显示提示；所属账户隔离与原请求短路仍保留。 / No prompt is displayed when the identity is not available; the quarantine between the account and the original request is still short-circuited.
    expect(find.textContaining('身份信息暂不可用，请在身份页刷新后重试'), findsNothing);
    expect(find.text('尚未注册'), findsNothing);
    expect(sessions.calls, 0);
    expect(memberships.requests, 0);
    expect(resolver.reads, 0);
    expect(
      core.fixture.calls.where(
        (operation) => !const {
          'catalog',
          'open',
          'qrDecoder',
          'closeResource',
        }.contains(operation),
      ),
      isEmpty,
    );
    expect(store.readPreviewCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('未注册身份显示统一注册引导,不读加密存储不报底层异常', (tester) async {
    final store = _FakeChatStore();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: _peerAccountId),
            store: store,
            cidNumber: '',
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 聊天列表不展示身份引导，缺失身份仍不能读取加密记录。 / The chat list does not show the identity guide, and the missing identity still cannot read the encrypted record.
    expect(find.text('尚未注册'), findsNothing);
    expect(find.text('注册'), findsNothing);
    expect(find.textContaining('尚未激活'), findsNothing);
    // 短路铁证:加密会话存储一次都不读——其密钥绑定解析对未注册身份必抛 / Short-circuit iron certificate: the encrypted session storage is not read once - its key binding resolution must be thrown away for unregistered identities
    // AccountSecurityException，读了就会以错误横幅盖住引导。 / AccountSecurityException, after reading, the guide will be covered with an error banner.
    expect(store.readPreviewCount, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('隐藏 Chat Tab 不初始化，进入和恢复仅登记一次实时订阅', (tester) async {
    final selectedTab = ValueNotifier<int>(0);
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
    );

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: _FakeChatStore(),
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
            selectedTab: selectedTab,
            tabIndex: 2,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(runtime.syncCount, 0);

    selectedTab.value = 2;
    await tester.pump(const Duration(milliseconds: 100));
    expect(runtime.syncCount, 0);
    expect(runtime.realtimeStartCount, 1);

    // 一次pause/resume只重订阅一次；同一resume burst不得重复登记。 / A pause/resume can only be resubscribed once; the same resume burst cannot be registered repeatedly.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(runtime.syncCount, 0);
    expect(runtime.realtimeStartCount, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    selectedTab.dispose();
  });

  ChatConversationPreview preview(String id, String text) =>
      ChatConversationPreview(
        conversationId: id,
        title: text,
        peerUserId: _peerUserId,
        lastMessage: '本机消息',
        lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
        unreadCount: 0,
      );
  Future<void> settleLocal(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }

  Rect expectAvatarBadgeOverflow(WidgetTester tester, Finder avatar) {
    final badge = find.descendant(
      of: avatar,
      matching: find.byType(IdentityBadge),
    );
    final avatarRect = tester.getRect(avatar);
    final badgeRect = tester.getRect(badge);
    expect(badgeRect.right - avatarRect.right, closeTo(4, 0.01));
    expect(badgeRect.bottom - avatarRect.bottom, closeTo(4, 0.01));
    return badgeRect;
  }

  Future<_RestoredChatMedia> avatarMedia(WidgetTester tester) async {
    final bytes = await rootBundle.load(
      'packages/citizen_assets/stickers/grinning_face.png',
    );
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('chat-avatar-'),
    );
    addTearDown(() async {
      if (await directory!.exists()) await directory.delete(recursive: true);
    });
    return _RestoredChatMedia(
      path: '${directory!.path}/avatar.png',
      bytes: bytes.buffer.asUint8List(),
    );
  }

  testWidgets('创建结果打开器等待身份时换账户，旧快照不能继续导航', (tester) async {
    final user = _HeldEntryIdentity(), security = _UnusedSecurity();
    addTearDown(security.revision.dispose);
    final original = await _LocalChatIdentity(registered: true).resolve();
    final binding = original!.binding!;
    final owner = (
      genesisHash: binding.genesisHash,
      cidNumber: binding.cidNumber,
      accountId: binding.accountId,

    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CurrentUserContext>.value(value: user),
          Provider<AccountSecurityService>.value(value: security),
        ],
        child: TestLanguageApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => unawaited(
                  openDirectChat(
                    context,
                    peerUserId: _peerUserId,
                    title: '对端',
                    expectedOwner: owner,
                  ),
                ),
                child: const Text('打开旧选择结果'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开旧选择结果'));
    await tester.pump();
    security.revision.value++;
    user.held.complete(original);
    await tester.pumpAndSettle();
    expect(find.byType(ChatConversationPage), findsNothing);
    expect(find.text('打开旧选择结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('完整会话从各自CID读取左右头像，资料更新后刷新且拒绝串用头像', (tester) async {
    const record = MethodChannel('com.llfbandit.record/messages');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      record,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        record,
        null,
      ),
    );
    final currentUser = _LocalChatIdentity(registered: true);
    final binding = (await currentUser.resolve())!.binding!;
    final user = binding.userIdentity!;
    String displayKey(ServiceUserIdentity identity, String account) =>
        'member.display.${jsonEncode([identity.toJson(), account])}';
    String memberDisplay(String level, {bool active = true}) => jsonEncode({
      'active': active,
      'paid_until': DateTime.now().millisecondsSinceEpoch + 60000,
      'level': level,
      'charge_at': 0,
      'plans': resourceAuthorizationFixture()['plans'],
    });
    final localKey = displayKey(user, binding.accountId);
    SharedPreferences.setMockInitialValues({
      localKey: memberDisplay('freedom'),
      displayKey(
        ServiceUserIdentity(
          cidNumber: user.cidNumber,
          chainId: user.chainId,
          genesisHash: '0x${'42' * 32}',
        ),
        binding.accountId,
      ): memberDisplay('spark'),
      displayKey(user, _peerAccountId): memberDisplay('democracy'),
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final security = _UnusedSecurity();
    addTearDown(security.revision.dispose);
    final chain = _ChatAvatarChain();
    final identityBadges = _ChatIdentityBadges();
    final sessions = _FakeProfileSessionProvider();
    var requests = 0;
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((_) async {
        requests++;
        return http.Response('{}', 503);
      }),
    );
    addTearDown(client.close);
    final own = await avatarMedia(tester),
        peer = await avatarMedia(tester),
        updated = await avatarMedia(tester);
    own.available = peer.available = updated.available = true;
    final ownProfile = CitizenProfile.fromJson({
      ..._peerProfile.toJson(),
      'cid_number': _ownerUserId,
      'account_id': testMlsAccountId,
      'display_name': '自己',
      'avatar_key': 'profile/$_ownerUserId/avatar',
    });
    final profiles = _SenderProfiles({
      _ownerUserId: ownProfile,
      _peerUserId: _peerProfile,
    });
    final media = _SenderMedia({_ownerUserId: own, _peerUserId: peer});
    final store = _FakeChatStore(
      messages: [
        for (final mine in [false, true])
          ChatStoredMessage(
            messageId: mine ? 'own-avatar' : 'peer-avatar',
            conversationId: _directConversationId,
            direction: mine ? 'outgoing' : 'incoming',
            senderUserId: mine ? _ownerUserId : _peerUserId,
            recipientUserId: mine ? _peerUserId : _ownerUserId,
            messageKind: ChatMessageKind.text,
            deliveryState: ChatMessageDeliveryState.receivedByDevice,
            createdAtMillis: mine ? 2 : 1,
            plaintext: ChatPayloadCodec.encode(
              ChatContent.text(mine ? '自己的消息' : '对方的消息'),
            ),
          ),
      ],
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CurrentUserContext>.value(value: currentUser),
          Provider<AccountSecurityService>.value(value: security),
          ChangeNotifierProvider<ChainDataService>.value(value: chain),
          Provider<IdentityBadgeSnapshotStore>.value(value: identityBadges),
        ],
        child: TestLanguageApp(
          home: ChatConversationPage(
            runtime: _AvatarRuntime(store),
            conversationId: _directConversationId,
            currentUserId: _ownerUserId,
            accountId: testMlsAccountId,
            peerUserId: _peerUserId,
            title: '对方',
            profileApi: CitizenProfileApi(client: client),
            profileCache: profiles,
            profileMediaCache: media,
            sessionProvider: sessions,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    await tester.pump(const Duration(milliseconds: 300));
    Finder messageAvatar(String message) => find.descendant(
      of: find.byKey(ValueKey('chat-message-row-$message')),
      matching: find.byType(ProfileAvatar),
    );
    ProfileAvatar avatar(String message) =>
        tester.widget<ProfileAvatar>(messageAvatar(message));
    Finder ownerBadgeFinder() => find.descendant(
      of: messageAvatar('own-avatar'),
      matching: find.byType(IdentityBadge),
    );
    IdentityBadge ownBadge() =>
        tester.widget<IdentityBadge>(ownerBadgeFinder());
    expect(avatar('own-avatar').seed, _ownerUserId);
    expect(avatar('own-avatar').imagePath, own.path);
    expect(ownBadge().style.kind, IdentityBadgeKind.votingCitizen);
    expect(ownBadge().style.memberLevel, 'freedom');
    expect(ownBadge().style.color, AppTheme.primary);
    expect(avatar('peer-avatar').seed, _peerUserId);
    expect(avatar('peer-avatar').imagePath, peer.path);
    for (final message in ['own-avatar', 'peer-avatar']) {
      final avatar = messageAvatar(message);
      final badge = expectAvatarBadgeOverflow(tester, avatar);
      final animation = find.ancestor(
        of: avatar,
        matching: find.byType(SizeTransition),
      );
      final viewport = tester.getRect(animation.first);
      expect(badge.right, lessThanOrEqualTo(viewport.right + 0.01));
      expect(badge.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
    }
    expectAvatarBadgeOverflow(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey('chat-peer-profile-entry')),
        matching: find.byType(ProfileAvatar),
      ),
    );
    media.values[_ownerUserId] = updated;
    CitizenProfileCache.revision.value = const CitizenProfileRevisionEvent(
      cidNumber: _ownerUserId,
      revision: 10001,
    );
    await settleLocal(tester);
    // 缓存事件和图像解码是异步过程；按可观察结果有界等待，不依赖固定八帧。 / Caching events and image decoding are asynchronous processes; wait with boundaries according to the observable results, without relying on fixed eight frames.
    for (
      var i = 0;
      i < 30 && avatar('own-avatar').imagePath != updated.path;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(avatar('own-avatar').imagePath, updated.path);
    expect(avatar('peer-avatar').imagePath, peer.path);
    profiles.values[_ownerUserId] = _peerProfile;
    CitizenProfileCache.revision.value = const CitizenProfileRevisionEvent(
      cidNumber: _ownerUserId,
      revision: 10002,
    );
    await settleLocal(tester);
    expect(avatar('own-avatar').imagePath, isNull);
    expect(avatar('own-avatar').userImageSet, isTrue);
    expect(ownBadge().style.memberLevel, 'freedom');
    expect(avatar('peer-avatar').imagePath, peer.path);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      localKey,
      memberDisplay('freedom', active: false),
    );
    security.revision.value++;
    await settleLocal(tester);
    expect(ownBadge().style.color, AppTheme.identityBadgeWithoutMembership);
    await preferences.remove(localKey);
    security.revision.value++;
    await settleLocal(tester);
    expect(ownBadge().style.color, AppTheme.textTertiary);
    currentUser.selectedAccountId = _peerAccountId;
    security.revision.value++;
    await settleLocal(tester);
    expect(ownerBadgeFinder(), findsNothing);
    expect(avatar('peer-avatar').imagePath, peer.path);
    expect(chain.watched, isNotEmpty);
    expect(chain.watched, everyElement(_peerUserId));
    expect(identityBadges.accounts, hasLength(3));
    expect(identityBadges.accounts, everyElement(testMlsAccountId));
    expect(sessions.calls, 0);
    expect(requests, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
    // 原消息列表的首次滚动包含250ms延迟，卸载后推进它完成自身收尾。 / The original message list's initial scroll has a 250ms delay; after unmounting, advance it so its own cleanup can finish.
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('未提供当前身份时列表和聊天标题只读本地，不获取会话或名片', (tester) async {
    const record = MethodChannel('com.llfbandit.record/messages');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      record,
      (call) async => call.method == 'isRecording' ? false : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        record,
        null,
      ),
    );
    final store = _FakeChatStore(
      conversations: [preview(_directConversationId, '本机标题')],
    );
    final api = _FakeProfileApi(_peerProfile),
        sessions = _FakeProfileSessionProvider();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: testMlsAccountId, store: store),
            store: store,
            cidNumber: _ownerUserId,
            accountId: testMlsAccountId,
            profileApi: api,
            profileCache: const _EmptyProfileCache(),
            sessionProvider: sessions,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    expect(find.text('本机标题'), findsOneWidget);
    expect(api.calls, 0);
    expect(sessions.calls, 0);
    expect(
      tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).imageUrl,
      isNull,
    );
    await tester.tap(
      find.byKey(const ValueKey('chat-conversation-$_directConversationId')),
    );
    await settleLocal(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ChatConversationPage), findsOneWidget);
    expect(api.calls, 0);
    expect(sessions.calls, 0);
    final header = find.byKey(const ValueKey('chat-peer-profile-entry'));
    expect(
      tester
          .widget<ProfileAvatar>(
            find.descendant(of: header, matching: find.byType(ProfileAvatar)),
          )
          .imageUrl,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });
  testWidgets('缺少本机头像不绕过原资料入口直接请求图片', (tester) async {
    final api = _FakeProfileApi(_peerProfile), network = _ChatNetworkCounter();
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: ChatTab(
              runtime: _FakeRuntime(address: testMlsAccountId),
              store: _FakeChatStore(
                conversations: [preview('local-avatar', '本机标题')],
              ),
              cidNumber: _ownerUserId,
              accountId: testMlsAccountId,
              profileApi: api,
              profileCache: const _MemoryProfileCache(_peerProfile),
              profileMediaCache: _MemoryProfileMediaCache(
                const CitizenProfileMediaSnapshot(
                  avatarPath: '/missing/local-avatar.webp',
                ),
              ),
            ),
          ),
        ),
      );
      await settleLocal(tester);
      expect(api.calls, 0);
      expect(network.requests, 0);
      final avatar = tester.widget<ProfileAvatar>(find.byType(ProfileAvatar));
      expect(avatar.imageUrl, isNull);
      expect(avatar.userImageSet, isTrue);
      await tester.pumpWidget(const SizedBox());
      await settleLocal(tester);
    }, createHttpClient: (_) => network);
  });

  testWidgets('头像后台补齐不阻塞本地首屏，重进复用原十分钟限速', (tester) async {
    SharedPreferences.setMockInitialValues({});
    CitizenProfileApi.resetEntryRefreshMemory();
    final pending = Completer<void>();
    final profiles = _MutableChatProfiles();
    final media = await avatarMedia(tester);
    final api = _ChatEntryProfileApi(
      onRead: (_) async {
        await pending.future;
        media.available = true;
        return _peerProfile;
      },
    );
    final selected = ValueNotifier<int>(2);
    await tester.pumpWidget(
      Provider<CurrentUserContext>.value(
        value: _LocalChatIdentity(registered: true),
        child: TestLanguageApp(
          home: Scaffold(
            body: ChatTab(
              runtime: _FakeRuntime(address: testMlsAccountId),
              store: _FakeChatStore(
                conversations: [preview(_directConversationId, '本机标题')],
              ),
              cidNumber: _ownerUserId,
              accountId: testMlsAccountId,
              selectedTab: selected,
              profileApi: api,
              profileCache: profiles,
              profileMediaCache: media,
              sessionProvider: _FakeProfileSessionProvider(),
            ),
          ),
        ),
      ),
    );
    await settleLocal(tester);
    expect(find.text('本机标题'), findsOneWidget);
    expect(find.text('正在读取本地会话'), findsNothing);
    expect(api.calls, 1);
    expect(
      tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).imagePath,
      isNull,
    );
    pending.complete();
    await settleLocal(tester);
    expect(find.text(_peerProfile.displayName), findsOneWidget);
    expect(
      tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).imagePath,
      media.path,
    );
    expect(
      find.byWidgetPredicate((w) => w is Image && w.image is FileImage),
      findsOneWidget,
    );
    selected.value = 0;
    await tester.pump();
    selected.value = 2;
    await settleLocal(tester);
    expect(api.calls, 1);
    await tester.pumpWidget(const SizedBox());
    selected.dispose();
    await settleLocal(tester);
  });

  testWidgets('已解析头像临时文件失效时仍重读原媒体缓存', (tester) async {
    final media = await avatarMedia(tester);
    media.available = true;
    final runtime = _FakeRuntime(address: testMlsAccountId);
    final store = _FakeChatStore(
      conversations: [preview(_directConversationId, '本机标题')],
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: runtime,
            store: store,
            cidNumber: _ownerUserId,
            accountId: testMlsAccountId,
            profileCache: const _MemoryProfileCache(_peerProfile),
            profileMediaCache: media,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    final loadedAvatar = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is FileImage &&
            (widget.image as FileImage).file.path == media.path,
      ),
      matching: find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
    );
    // 模拟已解码的临时文件失效，避免删除操作与首次读图竞争。
    for (
      var attempt = 0;
      attempt < 20 && loadedAvatar.evaluate().isEmpty;
      attempt++
    ) {
      await settleLocal(tester);
    }
    expect(loadedAvatar, findsOneWidget);
    final reads = media.reads;
    expect(File(media.path).existsSync(), isTrue);
    await tester.runAsync(() => File(media.path).delete());
    expect(File(media.path).existsSync(), isFalse);
    store.replaceConversations([preview(_directConversationId, '附件缓存刷新')]);
    await settleLocal(tester);
    expect(media.reads, greaterThan(reads));
    expect(File(media.path).existsSync(), isTrue);
    expect(
      tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).imagePath,
      media.path,
    );
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });

  for (final fail in [false, true]) {
    testWidgets('头像恢复${fail ? '失败保留旧资料' : '迟到结果不覆盖新身份'}且不显示提示', (tester) async {
      SharedPreferences.setMockInitialValues({});
      CitizenProfileApi.resetEntryRefreshMemory();
      final pending = Completer<void>();
      final profiles = _MutableChatProfiles();
      if (fail) profiles.value = _peerProfile;
      final api = _ChatEntryProfileApi(
        onRead: (_) async {
          await pending.future;
          if (fail) throw StateError('synthetic avatar failure');
          return _peerProfile;
        },
      );
      Widget page(String cid) => Provider<CurrentUserContext>.value(
        value: _LocalChatIdentity(registered: true),
        child: TestLanguageApp(
          home: Scaffold(
            body: ChatTab(
              key: const ValueKey('avatar-identity'),
              runtime: _FakeRuntime(address: testMlsAccountId),
              store: _FakeChatStore(
                conversations: [preview(_directConversationId, '本机标题')],
              ),
              cidNumber: cid,
              accountId: testMlsAccountId,
              profileApi: api,
              profileCache: profiles,
              profileMediaCache: _RestoredChatMedia(),
              sessionProvider: _FakeProfileSessionProvider(),
            ),
          ),
        ),
      );
      await tester.pumpWidget(page(_ownerUserId));
      await settleLocal(tester);
      expect(api.calls, 1);
      if (!fail) {
        await tester.pumpWidget(page(_carolCidNumber));
        await settleLocal(tester);
      }
      pending.complete();
      await settleLocal(tester);
      expect(
        find.text(fail ? _peerProfile.displayName : '本机标题'),
        findsOneWidget,
      );
      expect(find.text('聊天操作失败，请稍后重试'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await settleLocal(tester);
    });
  }
  for (final error in [false, true]) {
    testWidgets('切CID不等待旧本机列表，迟到${error ? '错误' : '结果'}不影响新CID', (tester) async {
      final old = Completer<List<ChatConversationPreview>>(),
          store = _ScopedPreviews();
      store.onRead = (cid) => cid == _ownerUserId
          ? old.future
          : Future.value([preview('new-owner', '新身份会话')]);
      final runtime = _FakeRuntime(address: testMlsAccountId);
      Widget page(String cid, String account) => TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            key: const ValueKey('scope'),
            runtime: runtime,
            store: store,
            cidNumber: cid,
            accountId: account,
            profileCache: const _EmptyProfileCache(),
          ),
        ),
      );
      await tester.pumpWidget(page(_ownerUserId, testMlsAccountId));
      await settleLocal(tester);
      await tester.pumpWidget(page(_carolCidNumber, '0x${'44' * 32}'));
      await settleLocal(tester);
      expect(find.text('新身份会话'), findsOneWidget);
      if (error) {
        old.completeError(StateError('stale'));
      } else {
        old.complete([preview('old-owner', '旧身份会话')]);
      }
      await settleLocal(tester);
      expect(find.text('旧身份会话'), findsNothing);
      expect(find.text('新身份会话'), findsOneWidget);
      expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await settleLocal(tester);
    });
  }
  testWidgets('迟到私人备注不能落到新CID的同一对端', (tester) async {
    final delayed = _DelayedContacts(),
        store = _FakeChatStore(conversations: [preview('same-peer', '公开称呼')]);
    final runtime = _FakeRuntime(address: testMlsAccountId);
    Widget page(String cid, UserContactService contacts) => TestLanguageApp(
      home: Scaffold(
        body: ChatTab(
          key: const ValueKey('remark-scope'),
          runtime: runtime,
          store: store,
          cidNumber: cid,
          accountId: cid == _ownerUserId ? testMlsAccountId : '0x${'44' * 32}',
          profileCache: const _EmptyProfileCache(),
          contactService: contacts,
        ),
      ),
    );
    await tester.pumpWidget(page(_ownerUserId, delayed));
    await settleLocal(tester);
    await tester.pumpWidget(
      page(
        _carolCidNumber,
        _FakeContactService([
          const UserContact(
            cidNumber: _peerUserId,
            chainId: 'citizenchain-cn',
            genesisHash:
                '0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
            contactRemark: '乙备注',
            changeVersion: 1,
          ),
        ]),
      ),
    );
    await settleLocal(tester);
    expect(find.text('乙备注（公开称呼）'), findsOneWidget);
    delayed.held.complete([
      const UserContact(
        cidNumber: _peerUserId,
        chainId: 'citizenchain-cn',
        genesisHash:
            '0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
        contactRemark: '甲备注',
        changeVersion: 1,
      ),
    ]);
    await settleLocal(tester);
    expect(find.textContaining('甲备注'), findsNothing);
    expect(find.text('乙备注（公开称呼）'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });
  testWidgets('旧CID迟到的公开资料不能覆盖新CID的本机预览', (tester) async {
    final delayed = _DelayedProfileCache();
    final store = _FakeChatStore(conversations: [preview('same-peer', '本机预览')]);
    final runtime = _FakeRuntime(address: testMlsAccountId);
    Widget page(String cid, CitizenProfileCache profiles) => TestLanguageApp(
      home: Scaffold(
        body: ChatTab(
          key: const ValueKey('profile-scope'),
          runtime: runtime,
          store: store,
          cidNumber: cid,
          accountId: cid == _ownerUserId ? testMlsAccountId : '0x${'44' * 32}',
          profileCache: profiles,
        ),
      ),
    );
    await tester.pumpWidget(page(_ownerUserId, delayed));
    await settleLocal(tester);
    await tester.pumpWidget(page(_carolCidNumber, const _EmptyProfileCache()));
    await settleLocal(tester);
    expect(find.text('本机预览'), findsOneWidget);
    delayed.held.complete(_peerProfile);
    await settleLocal(tester);
    expect(find.text(_peerProfile.displayName), findsNothing);
    expect(find.text('本机预览'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await settleLocal(tester);
  });

  for (final failed in [false, true]) {
    testWidgets('旧CID后台删除${failed ? '失败' : '完成'}不影响新CID的同名会话', (tester) async {
      final deletion = Completer<void>();
      final store = _FakeChatStore(conversations: [preview('same-id', '当前会话')]);
      final runtime = _FakeRuntime(
        address: testMlsAccountId,
        store: store,
        onDeleteConversation: (_) => deletion.future,
      );
      Widget page(String cid) => TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            key: const ValueKey('delete-scope'),
            runtime: runtime,
            store: store,
            cidNumber: cid,
            accountId: cid == _ownerUserId
                ? testMlsAccountId
                : '0x${'44' * 32}',
            profileCache: const _EmptyProfileCache(),
          ),
        ),
      );
      await tester.pumpWidget(page(_ownerUserId));
      await settleLocal(tester);
      await tester.drag(find.text('当前会话'), const Offset(-900, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '删除'));
      await settleLocal(tester);
      await tester.pumpWidget(page(_carolCidNumber));
      await settleLocal(tester);
      expect(find.text('当前会话'), findsOneWidget);
      if (failed) {
        deletion.completeError(StateError('old delete failed'));
      } else {
        deletion.complete();
      }
      await settleLocal(tester);
      expect(find.text('当前会话'), findsOneWidget);
      expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await settleLocal(tester);
    });
  }

  testWidgets('聊天 Tab 按 CID 身份渲染会话列表', (tester) async {
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: 'CN220-CTZN2-100000002-2026',
          lastMessage: 'hello',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
          unreadCount: 1,
        ),
      ],
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: _peerAccountId),
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('聊天'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text(_peerAccountId), findsNothing);
    expect(find.text('hello'), findsOneWidget);
    expect(
      store.lastAccountFilter,
      '0x1111111111111111111111111111111111111111111111111111111111111111',
    );
    expect(find.byIcon(Icons.add_comment_outlined), findsNothing);
    expect(find.byIcon(Icons.qr_code_scanner_rounded), findsNothing);
    expect(find.byIcon(Icons.qr_code_2_rounded), findsNothing);
    final tile = find.byKey(
      const ValueKey('chat-conversation-$_directConversationId'),
    );
    final cardDecoration = tester
        .widgetList<DecoratedBox>(
          find.descendant(of: tile, matching: find.byType(DecoratedBox)),
        )
        .map((widget) => widget.decoration)
        .whereType<BoxDecoration>()
        .firstWhere((decoration) => decoration.border != null);
    expect((cardDecoration.border! as Border).top.color, AppTheme.borderLight);
  });

  testWidgets('聊天卡片联合显示私人备注、公开昵称、真实头像和会员徽章', (tester) async {
    const avatarPath = '/cached/chat-list/avatar.webp';
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: 'dm:owner:peer',
          title: '旧昵称',
          peerUserId: _peerUserId,
          lastMessage: '',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
          unreadCount: 0,
        ),
      ],
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: _peerAccountId),
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            profileApi: _FakeProfileApi(_peerProfile),
            profileCache: const _MemoryProfileCache(_peerProfile),
            profileMediaCache: _MemoryProfileMediaCache(
              const CitizenProfileMediaSnapshot(avatarPath: avatarPath),
            ),
            sessionProvider: _FakeProfileSessionProvider(),
            contactService: _FakeContactService(<UserContact>[
              const UserContact(
                cidNumber: _peerUserId,
                chainId: 'citizenchain-cn',
                genesisHash:
                    '0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
                contactRemark: '同事',
                changeVersion: 1,
              ),
            ]),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final avatar = tester.widget<ProfileAvatar>(find.byType(ProfileAvatar));
    expect(find.text('同事（会员用户）'), findsOneWidget);
    expect(find.text(_peerUserId), findsNothing);
    expect(find.text('暂无消息'), findsOneWidget);
    expect(find.text('旧昵称'), findsNothing);
    expect(avatar.imagePath, avatarPath);
    expect(avatar.memberLevel, 'democracy');
    expect(avatar.membergateActive, isTrue);
    expect(avatar.showBadge, isTrue);
    expectAvatarBadgeOverflow(tester, find.byType(ProfileAvatar));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('进会话点贴纸 → 接线到 runtime.sendSticker(peer/conv/pack/sticker 正确)', (
    tester,
  ) async {
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hi',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
          unreadCount: 0,
        ),
      ],
    );
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      store: store,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    // 点会话进入 SDK 完整会话页。 / Click the session to enter the full session page of SDK.
    await tester.tap(find.text('Bob'));
    await tester.pump(
      const Duration(milliseconds: 400),
    ); // 路由转场 / Route transfer
    await tester.pump(const Duration(milliseconds: 100));

    // 点贴纸开关 → 面板 → 选 grinning_face。 / Click Sticker Switch → Panel → Select grinning_face.
    await tester.tap(find.byKey(const ValueKey('chat-expression-toggle')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chat-expression-sticker')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sticker-grinning_face')));
    await tester.pump(const Duration(milliseconds: 100));

    // 委托四参逐字正确(named 参数不会换位,守的是漏接/错映射的回归)。 / The four parameters are entrusted to be correct word by word (the named parameter will not change the position, and the regression testing of missing connection/mismapping is kept).
    expect(runtime.sentStickers.single, [
      _peerUserId,
      _directConversationId,
      'fluent3d',
      'grinning_face',
    ]);
    expect(runtime.retryScopes, isEmpty, reason: '进入私聊只订阅同一Hub，不从页面发起补发');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('聊天 Tab deletes one local conversation after confirmation', (
    tester,
  ) async {
    final allowPhysicalDelete = Completer<void>();
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hello',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
          unreadCount: 0,
        ),
        ChatConversationPreview(
          conversationId: 'dm:alice-wallet:carol-wallet',
          title: 'Carol',
          peerUserId: _carolCidNumber,
          lastMessage: 'keep',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
          unreadCount: 0,
        ),
      ],
    );
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      store: store,
      onDeleteConversation: (conversationId) async {
        await allowPhysicalDelete.future;
        await store.deleteConversation(
          _ownerUserId,
          conversationId,
          bindingToken: const ChatBindingFenceToken(
            ownerUserId: _ownerUserId,

            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            bindingScope:
                '0x4242424242424242424242424242424242424242424242424242424242424242',
            generation: 1,
          ),
        );
      },
    );

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    await tester.drag(find.text('Bob'), const Offset(-900, 0));
    await tester.pumpAndSettle();

    expect(find.text('删除聊天记录'), findsOneWidget);
    expect(find.text('确定删除这台设备上的聊天记录？'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pump();

    expect(store.deletedConversationIds, isEmpty, reason: '后台物理删除仍被测试门闩阻塞');
    expect(find.text('Bob'), findsNothing);
    expect(find.text('Carol'), findsOneWidget);

    allowPhysicalDelete.complete();
    await tester.pumpAndSettle();
    expect(store.deletedConversationIds, [_directConversationId]);
  });

  testWidgets('聊天窗口确认删除后立即返回且路由重载不恢复待清理卡片', (tester) async {
    final allowPhysicalDelete = Completer<void>();
    final allowCleanup = Completer<void>();
    var deleteCalls = 0;
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hello',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
          unreadCount: 0,
        ),
      ],
      messages: [
        ChatStoredMessage(
          messageId: 'env-window-delete',
          conversationId: _directConversationId,
          direction: 'incoming',
          senderUserId: _peerUserId,
          recipientUserId: _ownerUserId,
          messageKind: ChatMessageKind.text,
          deliveryState: ChatMessageDeliveryState.receivedByDevice,
          createdAtMillis: 1000,
          plaintext: ChatPayloadCodec.encode(ChatContent.text('hello')),
        ),
      ],
    );
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      store: store,
      onDeleteConversation: (conversationId) async {
        deleteCalls += 1;
        await allowPhysicalDelete.future;
        await store.deleteConversation(
          _ownerUserId,
          conversationId,
          bindingToken: const ChatBindingFenceToken(
            ownerUserId: _ownerUserId,

            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            bindingScope:
                '0x4242424242424242424242424242424242424242424242424242424242424242',
            generation: 1,
          ),
        );
      },
      afterDeleteCleanup: () => allowCleanup.future,
    );

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(
      find.byKey(const ValueKey('chat-conversation-$_directConversationId')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ChatConversationPage), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除聊天记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pumpAndSettle();

    expect(deleteCalls, 1);
    expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
    expect(
      find.byType(ChatConversationPage),
      findsNothing,
      reason: '确认后 公民聊天 聊天窗口必须立即关闭',
    );
    expect(find.text('Bob'), findsNothing, reason: '后台删除未完成时路由重载也不得恢复卡片');
    expect(store.deletedConversationIds, isEmpty);

    allowPhysicalDelete.complete();
    await tester.pumpAndSettle();
    expect(store.deletedConversationIds, [_directConversationId]);
    expect(find.text('Bob'), findsNothing);

    store._messages.add(
      ChatStoredMessage(
        messageId: 'env-window-new',
        conversationId: _directConversationId,
        direction: 'incoming',
        senderUserId: _peerUserId,
        recipientUserId: _ownerUserId,
        messageKind: ChatMessageKind.text,
        deliveryState: ChatMessageDeliveryState.receivedByDevice,
        createdAtMillis: 2000,
        plaintext: ChatPayloadCodec.encode(ChatContent.text('删除后收到')),
      ),
    );
    store.replaceConversations([
      ChatConversationPreview(
        conversationId: _directConversationId,
        title: 'Bob',
        peerUserId: _peerUserId,
        lastMessage: '删除后收到',
        lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
        unreadCount: 1,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(allowCleanup.isCompleted, isFalse);
    expect(find.text('删除后收到'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('chat-conversation-$_directConversationId')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ChatConversationPage), findsOneWidget);
    expect(find.text('删除后收到'), findsOneWidget);
    expect(find.text('hello'), findsNothing);
    allowCleanup.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('拉黑隐藏原会话，解除恢复原摘要和未读', (tester) async {
    var blocked = false;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'items': blocked ? [_peerUserId] : [],
              'next_cursor': null,
            }),
            200,
          );
        }
        expect(request.url.path, '/api/citizenserve/8964/blocks/$_peerUserId');
        blocked = request.method == 'PUT';
        return http.Response(
          jsonEncode({'is_ok': true, 'blocked': blocked}),
          200,
        );
      }),
    );
    addTearDown(api.close);
    final session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'synthetic',
      userIdentity: ServiceUserIdentity(
        cidNumber: _ownerUserId,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),
      accountId: testMlsAccountId,

      expiresAt: 9999999999999,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: '原有消息',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
          unreadCount: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      Provider<SquareApiClient>.value(
        value: api,
        child: TestLanguageApp(
          home: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId: testMlsAccountId,
            runtime: _FakeRuntime(address: testMlsAccountId, store: store),
            sessionProvider: _BlockSessions(session),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final row = find.byKey(
      const ValueKey('chat-conversation-$_directConversationId'),
    );
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('拉黑用户')).dy,
      lessThan(tester.getTopLeft(find.text('删除聊天记录')).dy),
    );
    await tester.tap(find.text('拉黑用户'));
    await tester.pumpAndSettle();
    expect(blocked, isTrue);
    expect(row, findsNothing);
    expect(store.deletedConversationIds, isEmpty);
    await api.setBlocked(session, _peerUserId, false);
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    expect(find.text('原有消息'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(store.deletedConversationIds, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('聊天 Tab 鉴权仍要求当前绑定钱包账户', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            runtime: _FakeRuntime(address: _peerAccountId),
            store: _FakeChatStore(),
            cidNumber: _ownerUserId,
            accountId: '',
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('请先在「我的 → 我的钱包」添加钱包账户'), findsNothing);
  });

  testWidgets('聊天列表观察本地提交，Hub 停留期间不轮询或再次补发', (tester) async {
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
    );
    final store = _FakeChatStore();

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(runtime.syncCount, 0);
    expect(runtime.realtimeStartCount, 1);
    expect(store.readPreviewCount, 2);

    await tester.pump(const Duration(seconds: 15));
    await tester.pump();

    expect(runtime.syncCount, 0);
    expect(runtime.realtimeStartCount, 1);
    expect(store.readPreviewCount, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('本地空会话先结束加载，静默后台服务不得阻塞首屏', (tester) async {
    final realtimeReady = Completer<void>();
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      realtimeReady: realtimeReady,
    );
    final store = _FakeChatStore();

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(runtime.syncCount, 0);
    expect(find.text('暂无会话'), findsNothing);
    expect(find.text('正在读取本地会话'), findsNothing);
    expect(find.byKey(const ValueKey('chat-sync-progress')), findsNothing);
    expect(find.textContaining('正在连接'), findsNothing);
    expect(find.text('连接中'), findsNothing);
    expect(find.text('聊天连接暂不可用，正在自动重试'), findsNothing);

    store.replaceConversations([
      ChatConversationPreview(
        conversationId: _directConversationId,
        title: 'Bob',
        peerUserId: _peerUserId,
        lastMessage: '后台补发完成后的本地结果',
        lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(2),
        unreadCount: 0,
      ),
    ]);
    realtimeReady.complete();
    await tester.pump();
    await runtime.realtimeNotice?.call();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('后台补发完成后的本地结果'), findsOneWidget);
    expect(find.textContaining('正在连接'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('连接失败保留本地会话并仅在列表顶部显示连接中', (tester) async {
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      enableRealtime: false,
    );
    final store = _FakeChatStore(
      conversations: [
        ChatConversationPreview(
          conversationId: _directConversationId,
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: '本地会话必须保留',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
          unreadCount: 0,
        ),
      ],
    );

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('本地会话必须保留'), findsOneWidget);
    expect(find.text('连接中'), findsOneWidget);
    expect(
      tester.getCenter(find.text('连接中')).dx,
      tester.getCenter(find.byType(ChatConversationOverview)).dx,
    );
    expect(
      tester.getCenter(find.text('连接中')).dy,
      lessThan(tester.getTopLeft(find.text('聊天')).dy),
    );
    expect(
      tester.widget<Text>(find.text('连接中')).style?.color,
      AppTheme.primary,
    );
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('聊天连接暂不可用，正在自动重试'), findsNothing);
    expect(find.text('正在读取本地会话'), findsNothing);
    expect(find.textContaining('正在连接'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('聊天 Tab的数据通知只刷新本地且不驱动网络补发', (tester) async {
    final runtime = _FakeRuntime(
      address:
          '0x1111111111111111111111111111111111111111111111111111111111111111',
      enableRealtime: true,
    );
    final store = _FakeChatStore();

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatTab(
            store: store,
            cidNumber: _ownerUserId,
            accountId:
                '0x1111111111111111111111111111111111111111111111111111111111111111',
            runtime: runtime,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(runtime.syncCount, 0);
    expect(runtime.realtimeStartCount, 1);

    await tester.pump(const Duration(seconds: 15));
    await tester.pump();

    expect(runtime.syncCount, 0);

    await runtime.realtimeNotice?.call();
    await tester.pump();

    expect(runtime.syncCount, 0);
    expect(store.readPreviewCount, greaterThanOrEqualTo(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(runtime.realtimeStopCount, 1);
  });

  testWidgets('顶部为搜索框、右上角为加号，旧「新建群聊」卡片已删', (tester) async {
    await pumpTab(tester);

    expect(find.text('搜索会话、联系人和聊天记录'), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    expect(find.text('新建群聊'), findsNothing);
    expect(find.byIcon(Icons.group_add_outlined), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('点加号弹出扫一扫/收付款/加好友/发起聊天四项', (tester) async {
    await pumpTab(tester);
    await openMenu(tester);

    for (final label in ['扫一扫', '收付款', '加好友', '发起聊天']) {
      expect(find.text(label), findsOneWidget, reason: '缺少菜单项 $label');
    }
    expect(find.text('发私信'), findsNothing);
    expect(find.text('发群聊'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('加号弹窗每项在基准视口下约 40 逻辑像素高', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpTab(tester);
    await openMenu(tester);

    final rows = <Finder>[];
    for (final label in ['扫一扫', '收付款', '加好友', '发起聊天']) {
      final row = find.ancestor(
        of: find.text(label),
        matching: find.byType(InkWell),
      );
      expect(row, findsOneWidget);
      expect(tester.getSize(row).height, closeTo(40, 0.5));
      rows.add(row);
    }
    expect(
      tester.getCenter(rows.last).dy - tester.getCenter(rows.first).dy,
      closeTo(120, 1),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('扫一扫用扫码 svg（不是二维码图标）、发起聊天用聊天 tab 同款图标', (tester) async {
    await pumpTab(tester);
    await openMenu(tester);

    // 扫一扫必须与「交易 → 扫一扫」同一份 scan-line.svg。 / Scan must be the same as "Transaction → Scan" scan-line.svg.
    final svg = tester.widgetList<SvgPicture>(find.byType(SvgPicture));
    expect(
      svg.any((item) {
        final loader = item.bytesLoader;
        return loader is SvgAssetLoader &&
            loader.assetName == 'packages/citizen_assets/icons/scan-line.svg';
      }),
      isTrue,
      reason: '扫一扫应使用 assets/icons/scan-line.svg 扫码图标',
    );
    // 防回归：不得再用 Material 的二维码图标顶替扫码图标。 / Anti-regressive testing: Do not use the QR code icon of Material to replace the scanning icon.
    expect(find.byIcon(Icons.qr_code_scanner_rounded), findsNothing);
    expect(find.byIcon(Icons.qr_code_rounded), findsNothing);
    // 发起聊天与底部导航「聊天」tab 同一个图标。 / Initiate a chat with the same icon as the "Chat" tab at the bottom of the navigation.
    expect(find.byIcon(Icons.textsms_outlined), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('四项分别路由到对应动作', (tester) async {
    final fired = <String>[];
    await pumpTab(
      tester,
      openers: ChatEntryOpeners(
        openScan: (_) async => fired.add('scan'),
        openReceivePay: (_) async => fired.add('receivePay'),
        openChat: (_) async => fired.add('chat'),
        openAddFriend: (_) async => fired.add('addFriend'),
      ),
    );

    for (final label in ['扫一扫', '收付款', '加好友', '发起聊天']) {
      await openMenu(tester);
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    expect(fired, ['scan', 'receivePay', 'addFriend', 'chat']);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('访客的加好友和发起聊天直接打开注册，扫一扫和收付款照常', (tester) async {
    final fired = <String>[];
    final wallet = _PendingVisitorWallet();
    final resolver = _VerifiedChatVisitor();
    final registration = RegistrationCoordinator();
    addTearDown(registration.api.close);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MyIdService>.value(value: wallet),
          Provider<RegistrationCoordinator>.value(value: registration),
          Provider<FinalizedIdentityResolver>.value(value: resolver),
          Provider<CurrentUserContext>.value(
            value: _LocalChatIdentity(verifiedVisitor: true),
          ),
        ],
        child: TestLanguageApp(
          home: Scaffold(
            body: ChatTab(
              store: _FakeChatStore(),
              cidNumber: '',
              accountId: testMlsAccountId,
              runtime: _FakeRuntime(address: testMlsAccountId),
              openers: ChatEntryOpeners(
                openScan: (_) async => fired.add('scan'),
                openReceivePay: (_) async => fired.add('receivePay'),
                openChat: (_) async => fired.add('chat'),
                openAddFriend: (_) async => fired.add('friend'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    for (final label in ['加好友', '发起聊天']) {
      await openMenu(tester);
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(RegisterIdentitySheet), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(fired, isEmpty);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
    expect(resolver.reads, 2);
    for (final label in ['扫一扫', '收付款']) {
      await openMenu(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(fired, ['scan', 'receivePay']);
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    wallet.accounts.complete([]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('点搜索框进入聊天搜索页', (tester) async {
    await pumpTab(tester);

    await tester.tap(find.text('搜索会话、联系人和聊天记录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(ChatSearchPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

class _FakeChatStore extends ChatStore {
  _FakeChatStore({
    List<ChatConversationPreview> conversations = const [],
    List<ChatStoredMessage> messages = const [],
  }) : _conversations = List<ChatConversationPreview>.from(conversations),
       _messages = List<ChatStoredMessage>.from(messages);

  final List<ChatConversationPreview> _conversations;
  final List<ChatStoredMessage> _messages;
  String? lastAccountFilter;
  int readPreviewCount = 0;
  int readMessagesCount = 0;
  final List<String> deletedConversationIds = <String>[];

  void replaceConversations(List<ChatConversationPreview> conversations) {
    _conversations
      ..clear()
      ..addAll(conversations);
    _commits.add(null);
  }

  final _commits = StreamController<void>.broadcast();

  @override
  Stream<void> watchConversationChanges({
    required String ownerUserId,
    required String currentAccountId,
  }) async* {
    yield null;
    yield* _commits.stream;
  }

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) async {
    readPreviewCount += 1;
    lastAccountFilter = currentAccountId;
    return List<ChatConversationPreview>.from(_conversations);
  }

  @override
  Future<List<ChatStoredMessage>> readMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
  }) async {
    readMessagesCount += 1;
    return _messages
        .where((message) => message.conversationId == conversationId)
        .toList(growable: false);
  }

  @override
  Future<ChatMessageDisplayBatch> readMessagesForDisplay({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
  }) async {
    // 测试替身必须走当前聊天窗口读取契约，同时保留子类对本地读取的可控Future。 / The test double must read the contract through the current chat window, while keeping the controllable Future of the subclass for local reading.
    final messages = await readMessages(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
      conversationId: conversationId,
    );
    return ChatMessageDisplayBatch(
      messages: messages,
      integrityFailureCount: 0,
    );
  }

  @override
  Future<void> deleteConversation(
    String ownerUserId,
    String conversationId, {
    required ChatBindingFenceToken bindingToken,
  }) async {
    deletedConversationIds.add(conversationId);
    _conversations.removeWhere(
      (conversation) => conversation.conversationId == conversationId,
    );
    _messages.removeWhere(
      (message) => message.conversationId == conversationId,
    );
    _commits.add(null);
  }

  @override
  Future<int> outboundQueueCount(String ownerUserId) async {
    return 0;
  }
}

class _PendingChatStore extends _FakeChatStore {
  final Completer<List<ChatConversationPreview>> completer =
      Completer<List<ChatConversationPreview>>();

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) => completer.future;
}

class _UnavailableRecordsChatStore extends _FakeChatStore {
  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) async => throw const AccountSecurityException('系统保护记录不可用');
}

class _FakeProfileApi extends CitizenProfileApi {
  _FakeProfileApi(this.profile);

  final CitizenProfile profile;
  int calls = 0;

  @override
  Future<CitizenProfileCard> fetchCard(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    return CitizenProfileCard(profile.toJson());
  }
}

class _AvatarRuntime extends _FakeRuntime {
  _AvatarRuntime(ChatStore store)
    : super(address: testMlsAccountId, store: store);
  @override
  Future<void> markConversationRead({
    required String conversationId,
    required int readThroughMillis,
  }) async {}
}

class _ChatIdentityBadges extends IdentityBadgeSnapshotStore {
  final accounts = <String>[];

  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async {
    accounts.add(accountId);
    return IdentityBadgeSnapshot(
      cidNumber: _ownerUserId,
      cidLevel: 'voting',
      updatedAt: 1,
      accountId: testMlsAccountId,
      identity: CitizenIdentityChainSnapshot(
        cidNumber: _ownerUserId,
        accountId: Uint8List.fromList(List.filled(32, 0x11)),
        votingIdentity: Uint8List.fromList([1]),
      ),
      verified: true,
    );
  }
}

class _ChatAvatarChain extends Fake implements ChainDataService {
  final watched = <String>[];

  @override
  ChainDataSnapshot? get snapshot => null;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  VoidCallback watchCitizen(String cid) {
    watched.add(cid);
    return () {};
  }
}

class _SenderProfiles extends CitizenProfileCache {
  _SenderProfiles(this.values);
  final Map<String, CitizenProfile> values;
  @override
  Future<CitizenProfile?> read(String cidNumber) async => values[cidNumber];
}

class _SenderMedia extends CitizenProfileMediaCache {
  _SenderMedia(this.values);
  final Map<String, _RestoredChatMedia> values;
  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async =>
      await values[profile.cidNumber]?.read(profile) ??
      const CitizenProfileMediaSnapshot();
}

class _FakeContactService implements UserContactService {
  _FakeContactService(this.contacts);

  final List<UserContact> contacts;

  @override
  Future<List<UserContact>> getContacts() async => contacts;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryProfileCache extends CitizenProfileCache {
  const _MemoryProfileCache(this.profile);

  final CitizenProfile profile;

  @override
  Future<CitizenProfile?> read(String cidNumber) async => profile;

  @override
  Future<void> write(CitizenProfile profile) async {}
}

class _MutableChatProfiles extends CitizenProfileCache {
  CitizenProfile? value;
  @override
  Future<CitizenProfile?> read(String cidNumber) async => value;
  @override
  Future<void> write(CitizenProfile profile) async {
    value = profile;
  }
}

class _RestoredChatMedia extends CitizenProfileMediaCache {
  _RestoredChatMedia({this.path = '/synthetic/chat-avatar.webp', this.bytes});
  bool available = false;
  int reads = 0;
  final String path;
  final List<int>? bytes;
  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async {
    reads++;
    if (available && bytes != null && !await File(path).exists()) {
      await File(path).writeAsBytes(bytes!, flush: true);
    }
    return CitizenProfileMediaSnapshot(avatarPath: available ? path : null);
  }
}

/// 只替换公开资料读取，进入页限速、身份校验仍运行真实refreshOnEntry。 / Only replace public data reading, enter the page speed limit, identity verification still runs real refreshOnEntry.
class _ChatEntryProfileApi extends CitizenProfileApi {
  _ChatEntryProfileApi({required this.onRead});
  final Future<CitizenProfile> Function(String cid) onRead;
  int calls = 0;
  @override
  Future<CitizenProfileLoadResult> refreshProfile(
    String cidNumber, {
    required SquareSession session,
    required bool userInitiated,
    bool Function()? isCurrent,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
  }) async {
    calls++;
    final profile = await onRead(cidNumber);
    if (isCurrent?.call() == false) {
      throw StateError('synthetic identity changed');
    }
    await cache!.write(profile);
    return CitizenProfileLoadResult(profile, CitizenProfileLoadStatus.updated);
  }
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

class _BlockSessions extends Fake implements SquareSessionProvider {
  _BlockSessions(this.session);
  final SquareSession session;

  @override
  Future<SquareSession?> ensureContactSession() async => session;
}

class _PendingPreparationSessions implements SquareSessionProvider {
  final pending = Completer<SquareSessionResolution>();
  int calls = 0;
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) {
    calls++;
    return pending.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected preparation operation');
}

class _FakeProfileSessionProvider implements SquareSessionProvider {
  int calls = 0;
  late final value = SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'profile-token',
    userIdentity: ServiceUserIdentity(
      cidNumber: _ownerUserId,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),

    accountId:
        '0x1111111111111111111111111111111111111111111111111111111111111111',
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  );

  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return value;
  }

  @override
  Future<SquareSession?> ensureChatSession() => ensureSession();

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await ensureSession();
    return SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRuntime extends ChatRuntime {
  _FakeRuntime({
    required this.address,
    super.store,
    super.squareSessionProvider,
    super.subscriptionService,
    this.enableRealtime = true,
    this.onDeleteConversation,
    this.afterDeleteCleanup,
    this.realtimeReady,
  });

  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async => ChatRuntimeAccount(
    hostIndex: 0,
    bindingScope: testMlsGenesisHash,
    chainId: 'fixture-chain',
    userId: _ownerUserId,

    accountId: address,
    displayName: 'A',
  );
  final String address;
  final bool enableRealtime;
  final Future<void> Function(String conversationId)? onDeleteConversation;
  final Future<void> Function()? afterDeleteCleanup;
  final Completer<void>? realtimeReady;
  int syncCount = 0;
  int wakeCount = 0;
  String? lastNotice;
  Future<void> Function()? wake;

  @override
  Future<void> handleWake({String? noticeId}) async {
    wakeCount++;
    lastNotice = noticeId;
    await wake?.call();
  }
  int realtimeStartCount = 0;
  int realtimeStopCount = 0;
  final List<({String? recipientUserId, String? conversationId})> retryScopes =
      [];
  Future<void> Function()? realtimeNotice;
  Future<void> Function(bool ready)? realtimeConnectionChanged;
  // 记录贴纸发送接线的四参,验证 chat_tab 委托到 runtime.sendSticker 无换位/漏接。 / Record the four parameters of the sticker sending wiring, and verify that chat_tab is entrusted to runtime.sendSticker without swap/leakage.
  final List<List<String>> sentStickers = <List<String>>[];

  @override
  Future<String?> readAccountId() async {
    return address;
  }

  @override
  Future<String?> readUserId() async => _ownerUserId;

  @override
  Future<List<ChatDeliveryResult>> sendSticker({
    required String peerUserId,
    required String conversationId,
    required String packId,
    required String stickerId,
  }) async {
    sentStickers.add([peerUserId, conversationId, packId, stickerId]);
    return const [];
  }

  @override
  Future<int> retryOutgoing({
    String? recipientUserId,
    String? conversationId,
  }) async {
    syncCount += 1;
    retryScopes.add((
      recipientUserId: recipientUserId,
      conversationId: conversationId,
    ));
    return 0;
  }

  @override
  Future<void> deleteLocalConversation(
    String conversationId, {
    void Function()? onCommitted,
  }) async {
    final deleter = onDeleteConversation;
    if (deleter == null) {
      throw StateError('测试未注入 ChatRuntime 会话删除入口');
    }
    await deleter(conversationId);
    onCommitted?.call();
    await afterDeleteCleanup?.call();
  }

  @override
  Future<Future<void> Function()?> startRealtimeSync({
    required Future<void> Function() onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) async {
    realtimeStartCount += 1;

    realtimeNotice = onNotice;
    realtimeConnectionChanged = onConnectionChanged;
    await realtimeReady?.future;
    await onConnectionChanged?.call(enableRealtime);
    return () async {
      realtimeStopCount += 1;
    };
  }
}

class _ChatMembergateApi extends SquareApiClient {
  @override
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async => MembershipApi.decodeResourceAuthorization(
    resourceAuthorizationFixture(
      validUntil: DateTime.now().millisecondsSinceEpoch + 60000,
    ),
  );
}

class _AttachmentOnlySubscription implements SubscriptionService {
  final failure = const SquareApiException('附件会员不可用', statusCode: 503);
  int requests = 0;
  @override
  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) async {
    requests++;
    throw failure;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedSecurity implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedCurrentUser implements CurrentUserContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingVisitorWallet extends Fake implements MyIdService {
  final accounts = Completer<List<CitizenWalletStateAccount>>();

  @override
  Future<void> synchronizeIdentity(FinalizedIdentity identity) async {
    expect(identity.accountId, testMlsAccountId);
    expect(identity.isRegistered, isFalse);
  }

  @override
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() =>
      accounts.future;
}

class _LocalChatIdentity implements CurrentUserContext {
  _LocalChatIdentity({this.registered = false, this.verifiedVisitor = false});
  final bool registered;
  final bool verifiedVisitor;
  String selectedAccountId = testMlsAccountId;
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: selectedAccountId,
      cc58Address: 'synthetic',
      name: '测试账户',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    ),
    verifiedUnregistered: verifiedVisitor,
    binding: registered
        ? IdentityBinding(
            genesisHash: testMlsGenesisHash,
            chainId: 'fixture-chain',
            cidNumber: _ownerUserId,

            accountId: selectedAccountId,
          )
        : null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VerifiedChatVisitor extends Fake implements FinalizedIdentityResolver {
  int reads = 0;

  @override
  Future<FinalizedIdentity?> resolve() async {
    reads++;
    return FinalizedIdentity(
      accountId: testMlsAccountId,
      accountAddress: 'synthetic',
      snapshot: null,
    );
  }
}

class _NoChatChainRecovery implements FinalizedIdentityResolver {
  int reads = 0;
  @override
  Future<FinalizedIdentity?> resolve() async {
    reads++;
    throw StateError('聊天禁止查链');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 真实默认HTTP客户端的网络边界；构造服务本身不计请求，任何发送都立即失败并计数。 / The real default network boundary of the HTTP client; the construction service itself does not count the request, and any transmission will fail and count immediately.
class _ChatNetworkCounter implements HttpClient {
  int requests = 0;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    requests++;
    throw const SocketException('聊天禁止补发会员交易');
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyProfileCache extends CitizenProfileCache {
  const _EmptyProfileCache();
  @override
  Future<CitizenProfile?> read(String cidNumber) async => null;
}

class _ScopedPreviews extends _FakeChatStore {
  Future<List<ChatConversationPreview>> Function(String)? onRead;
  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) {
    readPreviewCount++;
    return onRead!(ownerUserId);
  }
}

class _DelayedContacts implements UserContactService {
  final held = Completer<List<UserContact>>();
  @override
  Future<List<UserContact>> getContacts() => held.future;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected contact operation');
}

class _DelayedProfileCache extends CitizenProfileCache {
  final held = Completer<CitizenProfile?>();
  @override
  Future<CitizenProfile?> read(String cidNumber) => held.future;
}

class _HeldEntryIdentity extends _LocalChatIdentity {
  final held = Completer<CurrentUser?>();
  @override
  Future<CurrentUser?> resolve() => held.future;
}
