// 验证动态分类及关系列表。 / Verify the dynamic classification and relationship list.

import 'package:citizen_testing/chat/authentication.dart';
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/social.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:citizen_testing/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_user/identity/session.dart'
    show SquareSessionProvider, SquareSessionResolution, SquareSessionStatus;
import 'package:citizen_user/profile/page.dart' show UserProfilePage;
import 'package:citizen_user/membership/service.dart' show SubscriptionService;
import 'package:citizen_user/api.dart' show SquareSession;
import 'package:citizen_square/post/store.dart';
import 'package:citizen_testing/profile.dart';
import 'package:citizen_testing/database.dart';
import 'package:citizen_user/profile/list.dart'
    show FollowsListPage, FollowsType;
import 'package:citizen_user/profile/data.dart'
    show ProfilePresentation, SquareFollowEntry;

void main() {
  group('profile_posts_tab_test', suite107);
  group('follows_list_page_test', suite99);
}

// 验证主页分类、作者分页、媒体呈现及会话故障准确区分。 / Verify the accurate distinction between homepage classification, author paging, media presentation and session failure.

Widget _page(
  FakeProfileApi api, {
  bool withSession = true,
  bool isSelf = false,
  SquareSessionProvider? sessionProvider,
}) => TestLanguageApp(
  home: UserProfilePage(
    cidNumber: isSelf ? fakeSession().cidNumber : api.result.cidNumber!,
    isSelf: isSelf,
    api: api,
    cache: FakeProfileCache(),
    sessionProvider:
        sessionProvider ??
        FakeSessionProvider(
          withSession ? fakeSession() : null,
          citizenId: fakeSession().cidNumber,
        ),
    subscriptionService: _NullSubscriptionService(),
  ),
);

class _NullSubscriptionService implements SubscriptionService {
  @override
  Future<void> requireProfileAccess(
    SquareSession session,
    String targetCid,
  ) async {}
  @override
  Future<void> requireSquareAccess(SquareSession session) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DelayedSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  final Completer<SquareSession?> completer = Completer<SquareSession?>();
  int calls = 0;

  @override
  Future<SquareSession?> ensureSession() {
    calls++;
    return completer.future;
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await ensureSession();
    return session == null
        ? const SquareSessionResolution(SquareSessionStatus.noWallet)
        : SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RefreshingSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  int refreshCalls = 0;

  SquareSession _session(String token) => SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: token,
    cidNumber: fakeSession().cidNumber,
    bindRev: 1,
    accountId: kOwner,
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  );

  @override
  Future<SquareSession?> ensureSession() async => _session('stale-token');

  @override
  Future<SquareSession?> refreshSession() async {
    refreshCalls++;
    return _session('fresh-token');
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await (refresh ? refreshSession() : ensureSession());
    return SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdentityUnavailableSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async =>
      const SquareSessionResolution(SquareSessionStatus.identityUnavailable);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingAuthorPostsApi extends FakeProfileApi {
  _PendingAuthorPostsApi() : super(sampleProfile());

  final Completer<({List<SquarePost> posts, String? nextCursor})> completer =
      Completer();

  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) => completer.future;
}

SquareLocalPost _localPost({
  String postId = 'local-1',
  String text = '本机保留的正文',
}) {
  final bytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'schema': SquarePostStore.manifestSchema,
        'cid_number': fakeSession().cidNumber,
        'post_type': 'document',
        'text': text,
        'media_items': [
          {
            'media_kind': 'image',
            'file_name': 'photo.jpg',
            'byte_size': 123,
            'body_hash': 'a' * 64,
            'pixel_width': 100,
            'pixel_height': 100,
          },
        ],
      }),
    ),
  );
  return SquareLocalPost(
    postId: postId,
    cidNumber: fakeSession().cidNumber,
    accountId: kOwner,
    postCategory: 'normal',
    postType: 'document',
    manifestBytes: bytes,
    contentHash: sha256.convert(bytes).toString(),
    receiptId: 'receipt-1',
    chainBlock: 88,
    publishedAt: 1700000000000,
    postState: SquarePostStore.publishedState,
  );
}

void suite107() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  // Isar使用真实异步IO；在Widget虚拟时钟启动前打开数据库，避免把未完成的打开任务带入tearDown。 / Isar uses real asynchronous IO; opens the database before the Widget virtual clock starts to avoid bringing unfinished opening tasks into tearDown.
  setUp(() async {
    await UserIsar.instance.db();
    await SocialIsar.instance.db();
  });
  testWidgets('主页帖子未返回时直接显示内容区域且不使用整页转圈', (tester) async {
    final api = _PendingAuthorPostsApi();
    await tester.pumpWidget(_page(api, isSelf: false));
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('profile-tab-posts')),
      findsOneWidget,
    );
    expect(find.text('正在读取内容'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profile-posts-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);

    api.completer.complete((posts: const <SquarePost>[], nextCursor: null));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('profile-posts-load-progress')),
      findsNothing,
    );
  });
  testWidgets('posts tab renders normal author posts', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'n1', text: '普通帖子内容')],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();

    expect(find.text('普通帖子内容'), findsOneWidget);
  });

  testWidgets('campaign tab filters to campaign posts', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [
        samplePost(id: 'n1', text: '普通内容'),
        samplePost(
          id: 'c1',
          text: '竞选宣言内容',
          category: SquarePostCategory.campaign,
        ),
      ],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('profile-tab-campaign')),
    );
    await tester.pumpAndSettle();

    expect(find.text('竞选宣言内容'), findsOneWidget);
    expect(find.text('普通内容'), findsNothing);
  });

  testWidgets(
    'videos tab requests video posts before pagination and renders tiles',
    (tester) async {
      final api = FakeProfileApi(
        sampleProfile(),
        authorPosts: [
          samplePost(
            id: 'v1',
            postType: SquarePostType.video,
            media: const [
              SquareMediaItem(mediaKind: SquareMediaKind.video, url: ''),
            ],
          ),
        ],
      );
      await tester.pumpWidget(_page(api));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey<String>('profile-tab-videos')),
      );
      await tester.pumpAndSettle();

      expect(api.authorPostTypes.last, SquarePostType.video);
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsWidgets);
    },
  );

  testWidgets('articles tab renders article cards with title', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [
        samplePost(
          id: 'a1',
          postType: SquarePostType.article,
          title: '我的第一篇文章',
          text: '正文内容',
        ),
      ],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('profile-tab-articles')),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的第一篇文章'), findsOneWidget);
  });

  testWidgets(
    'posts tab includes text and images but excludes articles and videos',
    (tester) async {
      final api = FakeProfileApi(
        sampleProfile(),
        authorPosts: [
          samplePost(id: 'n1', text: '普通帖子正文'),
          samplePost(
            id: 'v1',
            text: '视频配文',
            postType: SquarePostType.video,
            media: const [
              SquareMediaItem(mediaKind: SquareMediaKind.video, url: ''),
            ],
          ),
          samplePost(
            id: 'a1',
            postType: SquarePostType.article,
            title: '文章标题',
            text: '文章正文',
          ),
        ],
      );
      await tester.pumpWidget(_page(api));
      await tester.pumpAndSettle();

      expect(find.text('普通帖子正文'), findsOneWidget);
      expect(find.text('视频配文'), findsNothing);
      expect(find.text('文章正文'), findsNothing);
      expect(api.authorPostTypes.first, SquarePostType.document);
    },
  );

  testWidgets('empty posts tab shows the empty label', (tester) async {
    await tester.pumpWidget(_page(FakeProfileApi(sampleProfile())));
    await tester.pumpAndSettle();

    expect(find.text('暂无公文内容，请在广场发布'), findsOneWidget);
  });

  testWidgets('本人主页只读本地正文，缺失媒体不推断云端删除', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, isSelf: true));
    await tester.pumpAndSettle();
    for (var i = 0; i < 30 && find.text('本地尚未保存媒体').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    expect(find.text('本机保留的正文'), findsOneWidget);
    expect(find.text('本地尚未保存媒体'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
  });

  testWidgets('本人主页无法建立会话时仍从 CID 本地副本展示正文', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, withSession: false, isSelf: true));
    await tester.pumpAndSettle();
    for (var i = 0; i < 30 && find.text('本地尚未保存媒体').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    expect(api.localPostCalls, 1);
    expect(find.text('本机保留的正文'), findsOneWidget);
    expect(find.text('本地尚未保存媒体'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('无会话的他人主页禁止读取本机本人副本', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, withSession: false, isSelf: false));
    await tester.pumpAndSettle();

    expect(api.localPostCalls, 0);
    expect(api.authorPostCalls, 0);
    expect(find.text('本机保留的正文'), findsNothing);
    expect(find.text('内容加载失败，请下拉刷新'), findsOneWidget);
    expect(find.text('请先添加钱包账户'), findsNothing);
    expect(find.text('需要钱包账户才能浏览主页'), findsNothing);
  });

  // 中文注释：本地钱包仍存在时，后端投影故障不能降级成“需要钱包账户”。 / Chinese note: When the local wallet still exists, the back-end projection failure cannot be downgraded to "wallet account required".
  testWidgets('身份投影不可用时主页不得误报需要钱包账户', (tester) async {
    final api = FakeProfileApi(sampleProfile(), throwOnAuthorPosts: true);

    await tester.pumpWidget(
      _page(
        api,
        isSelf: false,
        sessionProvider: _IdentityUnavailableSessionProvider(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('内容加载失败，请下拉刷新'), findsOneWidget);
    expect(find.text('请先添加钱包账户'), findsNothing);
    expect(find.text('需要钱包账户才能浏览主页'), findsNothing);
  });

  testWidgets('首次会话仍在建立时不抢跑，Session 到达后当前帖子 Tab 自动加载', (tester) async {
    final provider = _DelayedSessionProvider();
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'ready', text: '会话就绪后自动出现')],
    );

    await tester.pumpWidget(_page(api, sessionProvider: provider));
    await tester.pump();
    await tester.pump();

    expect(provider.calls, 1);
    expect(api.authorPostCalls, 0);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);

    provider.completer.complete(fakeSession());
    await tester.pumpAndSettle();

    expect(api.authorPostCalls, 1);
    expect(find.text('会话就绪后自动出现'), findsOneWidget);
  });

  testWidgets('帖子请求 401 时只刷新一次 Session 并自动恢复', (tester) async {
    final provider = _RefreshingSessionProvider();
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'retried', text: '刷新会话后出现')],
      unauthorizedAuthorPosts: 1,
    );

    await tester.pumpWidget(_page(api, sessionProvider: provider));
    await tester.pumpAndSettle();

    expect(provider.refreshCalls, 1);
    expect(api.authorPostCalls, 2);
    expect(api.authorPostSessions.last?.sessionToken, 'fresh-token');
    expect(find.text('刷新会话后出现'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
  });

  testWidgets('本人页面普通进入不调用Worker覆盖本地展示', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost(text: '本地旧展示')],
      authorPosts: [samplePost(id: 'local-1', text: 'Worker 最新展示')],
    );

    await tester.pumpWidget(_page(api, isSelf: true));
    await tester.pumpAndSettle();

    expect(api.authorPostCalls, 0);
    expect(find.text('Worker 最新展示'), findsNothing);
    expect(find.text('本地旧展示'), findsOneWidget);
  });

  for (final isSelf in [true, false]) {
    testWidgets('视频空态区分本人本地副本与他人远端列表：$isSelf', (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_page(api, isSelf: isSelf));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('profile-tab-videos')),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无视频内容，请在广场发布'), findsOneWidget);
      if (isSelf) expect(api.authorPostCalls, 0);
    });
  }
}

// 验证关系列表结构、互关查询及缺资料的稳定展示。 / Verify the stable display of relationship list structure, mutual inquiry and missing information.

class _PendingFollowsApi extends FakeProfileApi {
  _PendingFollowsApi() : super(sampleProfile());

  final Completer<({List<SquareFollowEntry> entries, String? nextCursor})>
  completer = Completer();

  @override
  Future<({List<SquareFollowEntry> entries, String? nextCursor})> fetchFollows(
    String cidNumber, {
    required String type,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) => completer.future;
}

void suite99() {
  const session = SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'test-session',
    cidNumber: "CN220-CTZN2-198805200-2026",
    bindRev: 1,
    accountId:
        '0x6666666666666666666666666666666666666666666666666666666666666666',
    expiresAt: 9999999999999,
  );
  testWidgets('关注关系未返回时直接显示列表页且不使用整页转圈', (tester) async {
    final api = _PendingFollowsApi();
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.following,
          session: session,
          api: api,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('关注'), findsOneWidget);
    expect(find.text('正在读取关注关系'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-load-progress')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    api.completer.complete((
      entries: const <SquareFollowEntry>[],
      nextCursor: null,
    ));
    await tester.pumpAndSettle();
    expect(find.text('还没有关注任何人'), findsOneWidget);
  });
  testWidgets('renders follow entries as rows', (tester) async {
    const cidA = 'CN001-CTZN-000000001-2026';
    const cidB = 'CN001-CTZN-000000002-2026';
    final api = FakeProfileApi(
      sampleProfile(),
      follows: const [
        SquareFollowEntry(peerCid: cidA, createdAt: 200),
        SquareFollowEntry(peerCid: cidB, createdAt: 100),
      ],
      throwOnProfile: true,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.following,
          session: session,
          api: api,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('关注'), findsOneWidget);
    // 缺公开资料时按身份主键 cid_number 稳定派生默认昵称。 / When there is a lack of public information, press the identity primary key cid_number to stably derive the default nickname.
    expect(
      find.text(ProfilePresentation.forIdentityKey(cidA).fallbackName),
      findsOneWidget,
    );
    // 副标题展示身份主键 cid_number（完整）。 / The subtitle shows the identity primary key cid_number (complete).
    expect(find.text(cidA), findsOneWidget);
    expect(find.text(cidB), findsOneWidget);
  });

  testWidgets('shows empty state when there are no followers', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.followers,
          session: session,
          api: FakeProfileApi(sampleProfile()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有关注者'), findsOneWidget);
  });

  testWidgets(
    'mutual following uses its own title, query type and empty state',
    (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(
        TestLanguageApp(
          home: FollowsListPage(
            cidNumber: kOwner,
            type: FollowsType.mutualFollowing,
            session: session,
            api: api,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('互关'), findsOneWidget);
      expect(find.text('还没有互关用户'), findsOneWidget);
      expect(api.lastFollowsType, 'mutual_following');
    },
  );
}
