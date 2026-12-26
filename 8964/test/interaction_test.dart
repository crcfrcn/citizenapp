import 'dart:async';
import 'dart:convert';

import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_square/feed.dart';
import 'package:citizen_square/interaction.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart' as social_store show Reply;
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart' as user_store show Notice;
import 'package:citizen_system/push.dart';
import 'package:citizen_system/sdk.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_user/user.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show SquareIdentityService, SquareIdentityState;
import 'package:citizen_user/user.dart'
    show NotificationListSnapshot, Notify;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 验证分类互动按需读取、三级已读范围及拉黑和路由恢复。 / Verify the on-demand reading of classification interaction, three-level read range and blackout and routing recovery.

// 验证分类互动按需读取、三级已读范围及拉黑和路由恢复。 / Verify the on-demand reading of classification interaction, three-level read range and blackout and routing recovery.

const cid = 'CN220-CTZN2-100000077-2026';
const peerCid = 'CN220-CTZN2-100000078-2026';
const thirdCid = 'CN220-CTZN2-100000079-2026';
const _fixtureChainId = 'fixture-chain';
const _fixtureGenesisHash =
    '0x0000000000000000000000000000000000000000000000000000000000000000';

class User implements CurrentUserContext {
  String currentCid = cid;
  String get fixtureAccountId => '0x${(currentCid == cid ? '11' : '44') * 32}';
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      accountId: fixtureAccountId,
      cc58Address: 'synthetic',
      name: '测试',
      walletIndex: 0,
      accountIndex: 0,
      isDefault: true,
      createdAtMillis: BigInt.one,
      signMode: CitizenWalletSignMode.hot,
    ),
    binding: IdentityBinding(
      chainId: _fixtureChainId,
      genesisHash: _fixtureGenesisHash,
      cidNumber: currentCid,
      accountId: fixtureAccountId,

    ),
  );
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class Sessions implements SquareSessionProvider {
  Sessions(this.user);
  final User user;
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return SquareSession(
      deviceId: '33' * 32,
      sessionToken: 'test',
      userIdentity: ServiceUserIdentity(
        cidNumber: user.currentCid,
        chainId: _fixtureChainId,
        genesisHash: _fixtureGenesisHash,
      ),
      accountId: user.fixtureAccountId,

      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class Identity implements SquareIdentityService {
  @override
  Future<SquareIdentityState> loadCurrent() async =>
      const SquareIdentityState(accountId: 'synthetic', cidNumber: cid);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class Order extends SquareTabOrderStore {
  @override
  Future<List<SquareFeedKind>> read() async => List.of(SquareFeedKind.values);
  @override
  Future<void> write(List<SquareFeedKind> order) async {}
}

class Api extends SquareContentClient {
  Api(this.user);
  final User user;
  int sequence = 10;
  final notificationRequests = <String>[];
  final readOwners = <String>[];
  List<Map<String, dynamic>>? notificationItems;
  Future<Map<String, dynamic>> Function(SquareSession, String?, int?)?
  onNotifications;
  Completer<Map<String, dynamic>>? heldLikes;
  Completer<Map<String, dynamic>>? heldNotificationRead;
  Map<String, dynamic>? capturedNotificationRead;
  Completer<Map<String, dynamic>>? heldSquareRead;
  Map<String, dynamic>? capturedSquareRead;
  int feedCalls = 0;
  Future<SquareFeedPage> Function(SquareFeedKind, String?)? onFeed;
  final interactionBatches = <List<String>>[];
  @override
  Future<SquareFeedPage> fetchFeed({
    required SquareFeedKind feedKind,
    String? cursor,
    int limit = 20,
    SquareSession? session,
  }) async {
    feedCalls++;
    if (onFeed != null) return onFeed!(feedKind, cursor);
    return const SquareFeedPage(posts: []);
  }

  int square = 3, tab = 3, post = 3, revision = 1, likes = 0;
  bool liked = false, offline = false;
  final reads = <Map<String, dynamic>>[];
  final requests = <String>[];
  Map<String, dynamic> get state => {
    'is_ok': true,
    'cid_number': user.currentCid,
    'account_id': user.fixtureAccountId,
    'notice_rev': revision,
    'square_unread': square,
    'notify_unread': tab,
    'following_unread': 0,
    'interaction_unread': post,
    'through': sequence,
    'interaction_sequence': sequence,
    'membergate': null,
    'creator': null,
  };
  Map<String, dynamic> interaction(String id) => {
    'post_id': id,
    'like_count': likes,
    'liked_by_me': liked,
    'comment_unread': post,
    'through': sequence,
  };
  @override
  Future<Map<String, dynamic>> fetchNotificationState({
    required SquareSession session,
  }) async => state;
  @override
  Future<Map<String, dynamic>> markNotifyRead({
    required SquareSession session,
    String scope = 'square',
    String? postId,
    List<int> ids = const [],
    int? through,
    List<String> postIds = const [],
    List<String> commentIds = const [],
  }) async {
    reads.add({'scope': scope, 'post_id': postId, 'through': through});
    readOwners.add(session.cidNumber);
    if (offline) throw StateError('offline');
    if (scope == 'square' && square > 0) {
      square = 0;
      revision++;
    }
    if (scope == 'notify' && tab > 0) {
      tab = 0;
      revision++;
    }
    if (scope == 'post' && post > 0) {
      post = 0;
      revision++;
    }
    if (scope == 'notify' && heldNotificationRead != null) {
      final held = heldNotificationRead!;
      heldNotificationRead = null;
      capturedNotificationRead = Map<String, dynamic>.of(state);
      return held.future;
    }
    if (scope == 'square' && heldSquareRead != null) {
      final held = heldSquareRead!;
      heldSquareRead = null;
      capturedSquareRead = Map<String, dynamic>.of(state);
      return held.future;
    }
    return state;
  }

  @override
  Future<Map<String, dynamic>> fetchNotifications({
    required SquareSession session,
    String? cursor,
    bool groupByPost = false,
    int? through,
  }) async {
    expectSync(groupByPost, isTrue);
    notificationRequests.add(session.cidNumber);
    if (onNotifications != null) {
      return onNotifications!(session, cursor, through);
    }
    return page();
  }

  Map<String, dynamic> page() => {
    ...state,
    'is_ok': true,
    'items':
        notificationItems ??
        [
          {
            'post_id': 'notification-post',
            'post_title': '有通知的内容',
            'post_excerpt': '正文',
            'notice_count': 3,
            'comment_unread': post,
          },
        ],
    'list_through': sequence,
    'next_cursor': null,
  };

  @override
  Future<Map<String, dynamic>> fetchPostInteractions({
    required SquareSession session,
    required List<String> postIds,
  }) async {
    interactionBatches.add(List.of(postIds));
    return {
      'is_ok': true,
      'items': [for (final id in postIds) interaction(id)],
    };
  }

  @override
  Future<Map<String, dynamic>> setLike({
    required SquareSession session,
    required String postId,
    required bool liked,
  }) async {
    this.liked = liked;
    likes = liked ? 1 : 0;
    return {'is_ok': true, 'state': interaction(postId)};
  }

  @override
  Future<Map<String, dynamic>> fetchLikes({
    required SquareSession session,
    required String postId,
    String? cursor,
    int limit = 20,
  }) async {
    final held = heldLikes;
    heldLikes = null;
    if (held != null) return held.future;
    return {
      'is_ok': true,
      'state': interaction(postId),
      'items': liked
          ? [
              {'cid_number': cid, 'display_name': '点赞公民', 'avatar_key': null},
            ]
          : [],
      'next_cursor': null,
    };
  }

  Map<String, dynamic> comment(
    String id,
    String text,
    int seq, {
    String? parent,
    String author = cid,
  }) => {
    'comment_id': id,
    'created_at': seq,
    'post_id': 'thread-post',
    'cid_number': author,
    'display_name': author == cid
        ? '本人'
        : author == peerCid
        ? '用户甲'
        : '用户乙',
    'reply_text': text,
    'reply_state': 'active',
    'reply_to': parent,
  };
  List<Map<String, dynamic>> get threadRows => [
    comment('root', '根评论', 1),
    comment('received', '收到的回复', 2, parent: 'root', author: peerCid),
    comment('third', '第三位参与者', 3, parent: 'received', author: thirdCid),
  ];
  @override
  Future<Map<String, dynamic>> fetchComments({
    required SquareSession session,
    required String postId,
    String? cursor,
    String? target,
    String? mode,
    String? thread,
    int? through,
  }) async {
    requests.add('$mode:$thread');
    return {
      'is_ok': true,
      'items': mode == 'thread' ? threadRows : [threadRows[1]],
      'next_cursor': null,
    };
  }
}

Future<void> driveIo(WidgetTester tester, Future<dynamic> task) async {
  var done = false;
  Object? error;
  StackTrace? trace;
  task.then<void>(
    (_) {
      done = true;
    },
    onError: (Object e, StackTrace st) {
      error = e;
      trace = st;
      done = true;
    },
  );
  for (var attempt = 0; attempt < 100 && !done; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(done, isTrue, reason: '实际异步操作必须完成');
  if (error != null) Error.throwWithStackTrace(error!, trace!);
}

Future<void> pumpIo(WidgetTester tester) async {
  for (var round = 0; round < 8; round++) {
    await tester.pump();
    var reached = false;
    final barrier = UserIsar.instance.read<void>((_) async {
      reached = true;
    });
    for (var attempt = 0; attempt < 100 && !reached; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(reached, isTrue, reason: '实际数据库操作必须排空');
    await barrier;
  }
}

Future<void> drain(WidgetTester tester) async {
  await pumpIo(tester);
  await tester.pumpAndSettle();
}

void _registerFeedInteractions() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late Api api;
  late Sessions sessions;
  late User user;
  setUp(() async {
    await UserIsar.instance.db();
    await SocialIsar.instance.db();
    user = User();
    api = Api(user);
    sessions = Sessions(user);
    Notify.instance.configure(api: api, sessions: sessions, user: user);
    await Notify.instance.restore();
    await Notify.instance.accept(api.state);
  });
  tearDown(() {
    Notify.instance.stop();
    api.close();
  });
  Widget wrap(Widget child) => MultiProvider(
    providers: [
      Provider<SquareContentClient>.value(value: api),
      Provider<SquareSessionProvider>.value(value: sessions),
      Provider<CurrentUserContext>.value(value: user),
    ],
    child: TestLanguageApp(home: Scaffold(body: child)),
  );
  testWidgets('文章分类连续三页只读取新展示卡片的互动', (tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    api.square = api.tab = api.post = 0;
    await driveIo(tester, Notify.instance.accept(api.state));
    api.onFeed = (kind, cursor) async {
      final page = cursor == null ? 1 : int.parse(cursor);
      return SquareFeedPage(
        posts: [
          for (final article in [false, true])
            SquarePost(
              postId: '${kind.name}-${article ? "article" : "document"}-$page',
              author: const SquareAuthor(
                accountId: 'synthetic',
                cidNumber: peerCid,
                displayName: '作者',
              ),
              postCategory: SquarePostCategory.normal,
              postType: article
                  ? SquarePostType.article
                  : SquarePostType.document,
              title: article ? '文章$page' : null,
              text: '正文$page',
              publishedAt: DateTime.fromMillisecondsSinceEpoch(page),
            ),
        ],
        nextCursor: page == 3 ? null : '${page + 1}',
      );
    };
    await tester.pumpWidget(
      wrap(
        SquareHomePage(
          identityService: Identity(),
          tabOrderStore: Order(),
          feedSource: api,
          sessionProvider: sessions,
        ),
      ),
    );
    await drain(tester);
    await tester.tap(find.text('文章').first);
    await drain(tester);
    List<String> articleCalls() => api.interactionBatches
        .expand((batch) => batch)
        .where((id) => id.startsWith('article-'))
        .toList();
    expect(articleCalls(), ['article-article-1']);
    for (var page = 2; page <= 3; page++) {
      await tester.tap(find.byKey(const ValueKey('square-feed-more')));
      await drain(tester);
      expect(articleCalls(), [
        for (var index = 1; index <= page; index++) 'article-article-$index',
      ]);
    }
    // 通知变化仍更新当前分类已经展示的互动，不涉及被分类过滤的公文。 / Notification changes still update the interactions that have been displayed in the current classification, and do not involve the official documents filtered by the classification.
    api.revision++;
    await driveIo(tester, Notify.instance.accept(api.state));
    await drain(tester);
    expect(articleCalls().where((id) => id.contains('document')), isEmpty);
    expect(articleCalls().length, 6);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('三级清读请求范围独立，离线内容级意图持久化并按原范围重放', () async {
    final n = Notify.instance;
    await n.read(owner: n.scope, scope: 'square', through: 10);
    expect([n.unread, n.notificationUnread], [0, 3]);
    await n.read(owner: n.scope, scope: 'notify', through: 10);
    expect([n.unread, n.notificationUnread, api.post], [0, 0, 3]);
    api.offline = true;
    await n.read(owner: n.scope, scope: 'post', postId: 'p', through: 10);
    final saved = await UserIsar.instance.read(
      (db) => db.collection<Notice>().getByCidNumber(cid),
    );
    final intent = (jsonDecode(saved!.pendingData!) as List).single as Map;
    expect(intent['scope'], 'post');
    expect(intent['post_id'], 'p');
    n.invalidate();
    api.offline = false;
    await n.calibrate(force: true);
    expect(api.reads.last, {'scope': 'post', 'post_id': 'p', 'through': 10});
    expect(api.post, 0);
    expect(n.unread, 0);
  });
  for (final scopes in [
    ['square', 'notify', 'post'],
    ['square', 'post', 'notify'],
    ['notify', 'square', 'post'],
    ['notify', 'post', 'square'],
    ['post', 'square', 'notify'],
    ['post', 'notify', 'square'],
  ]) {
    test('三级独立清读顺序 ${scopes.join(' → ')}，只提交并清除对应范围', () async {
      final n = Notify.instance;
      final expected = {'square': 3, 'notify': 4, 'post': 5};
      api.tab = 4;
      api.post = 5;
      api.revision++;
      await n.accept(api.state);
      for (final scope in scopes) {
        expect(
          await n.read(
            owner: n.scope,
            scope: scope,
            postId: scope == 'post' ? 'notification-post' : null,
            through: 10,
          ),
          isTrue,
        );
        expected[scope] = 0;
        expect(
          [n.unread, n.notificationUnread, api.post],
          [expected['square'], expected['notify'], expected['post']],
        );
        expect(api.reads.last, {
          'scope': scope,
          'post_id': scope == 'post' ? 'notification-post' : null,
          'through': 10,
        });
      }
      expect(api.reads, hasLength(3));
    });
  }
  Future<void> seedList(
    WidgetTester tester, {
    String title = '缓存互动',
    String? next,
  }) async {
    api.tab = 0;
    api.revision++;
    await driveIo(tester, Notify.instance.accept(api.state));
    final page = api.page();
    await driveIo(
      tester,
      Notify.instance.cacheList(
        Notify.instance.scope!,
        NotificationListSnapshot(
          revision: api.revision,
          sequence: api.sequence,
          through: api.sequence,
          nextCursor: next,
          items: (page['items'] as List).cast<Map<String, dynamic>>().map(
            (row) => {...row, 'post_title': title},
          ),
        ),
      ),
    );
  }

  testWidgets('关闭重开后只展示按当前拉黑关系读取的通知', (tester) async {
    await seedList(tester);
    Notify.instance.stop();
    await driveIo(tester, UserIsar.instance.db().then((db) => db.close()));
    Notify.instance.configure(api: api, sessions: sessions, user: user);
    Widget page() => wrap(
      SquareNotificationsPage(
        api: api,
        sessions: sessions,
        onOpenPost: (_, _) async {},
      ),
    );
    await tester.pumpWidget(page());
    await drain(tester);
    expect(find.text('缓存互动'), findsNothing);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(api.notificationRequests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    await tester.pumpWidget(page());
    await drain(tester);
    expect(find.text('缓存互动'), findsNothing);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(api.notificationRequests, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('覆盖路由时不清通知，返回只重验一次列表', (tester) async {
    final key = GlobalKey<SquareNotificationsPageState>();
    final held = Completer<Map<String, dynamic>>();
    api.onNotifications = (_, _, _) => held.future;
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          key: key,
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await pumpIo(tester);
    final navigator = Navigator.of(key.currentContext!);
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('覆盖页面'))),
      ),
    );
    await tester.pumpAndSettle();
    held.complete(api.page());
    await drain(tester);
    expect(
      api.reads.where((read) => read['scope'] == 'notify'),
      isEmpty,
    );
    navigator.pop();
    await drain(tester);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(api.notificationRequests, hasLength(2));
    expect(
      api.reads.where((read) => read['scope'] == 'notify'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('主动刷新失败保留本次已核验内容，不自动循环重试', (tester) async {
    await seedList(tester);
    final key = GlobalKey<SquareNotificationsPageState>();
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          key: key,
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await drain(tester);
    api.onNotifications = (_, _, _) async => throw StateError('offline');
    await driveIo(tester, key.currentState!.refresh());
    await drain(tester);
    expect(api.notificationRequests, hasLength(2));
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(find.text('互动读取失败，请下拉重试'), findsOneWidget);
    await drain(tester);
    expect(api.notificationRequests, hasLength(2));
    api.onNotifications = null;
    await driveIo(tester, key.currentState!.refresh());
    await drain(tester);
    expect(api.notificationRequests, hasLength(3));
    expect(find.text('有通知的内容'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('当前会话分页使用新游标，重新进入从首屏校验', (tester) async {
    await seedList(tester, next: 'opaque.cursor');
    api.onNotifications = (session, cursor, through) async {
      if (cursor == null) {
        return {...api.page(), 'next_cursor': 'opaque.cursor'};
      }
      expect(cursor, 'opaque.cursor');
      expect(through, isNull);
      return {
        ...api.page(),
        'items': [
          {
            'post_id': 'second-post',
            'post_title': '第二页',
            'post_excerpt': '正文',
            'notice_count': 1,
            'comment_unread': 1,
          },
        ],
      };
    };
    Widget page() => wrap(
      SquareNotificationsPage(
        api: api,
        sessions: sessions,
        onOpenPost: (_, _) async {},
      ),
    );
    await tester.pumpWidget(page());
    await drain(tester);
    expect(api.notificationRequests, hasLength(1));
    await tester.tap(find.text('更多互动'));
    await drain(tester);
    expect(api.notificationRequests, hasLength(2));
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(find.text('第二页'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    Notify.instance.invalidate();
    api.onNotifications = null;
    await tester.pumpWidget(page());
    await drain(tester);
    expect(api.notificationRequests, hasLength(3));
    expect(find.text('第二页'), findsNothing);
    expect(find.text('更多互动'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('翻页在途的下拉保留完整刷新，相同下拉不重复发送', (tester) async {
    await seedList(tester, next: 'opaque.cursor');
    final key = GlobalKey<SquareNotificationsPageState>();
    final held = Completer<Map<String, dynamic>>();
    final parameters = <String?>[];
    api.onNotifications = (session, cursor, through) {
      parameters.add(cursor);
      return cursor == 'opaque.cursor'
          ? held.future
          : Future.value({...api.page(), 'next_cursor': 'opaque.cursor'});
    };
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          key: key,
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await drain(tester);
    await tester.tap(find.text('更多互动'));
    await pumpIo(tester);
    final refresh = key.currentState!.refresh();
    final duplicate = key.currentState!.refresh();
    held.complete({
      ...api.page(),
      'items': [
        {
          'post_id': 'second-post',
          'post_title': '第二页',
          'post_excerpt': '正文',
          'notice_count': 1,
          'comment_unread': 1,
        },
      ],
    });
    await driveIo(tester, Future.wait([refresh, duplicate]));
    await drain(tester);
    expect(parameters, [null, 'opaque.cursor', null]);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(find.text('第二页'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  for (final sameRevision in [false, true]) {
    testWidgets('隐藏期间新事件使缓存失效，返回只补拉一次 ${sameRevision ? '同批版本' : '新版本'}', (
      tester,
    ) async {
      await seedList(tester);
      final selected = ValueNotifier<int>(0);
      await tester.pumpWidget(
        wrap(
          SquareNotificationsPage(
            api: api,
            sessions: sessions,
            selectedTab: selected,
            onOpenPost: (_, _) async {},
          ),
        ),
      );
      await drain(tester);
      selected.value = 1;
      await drain(tester);
      if (!sameRevision) api.revision++;
      api.sequence++;
      api.notificationItems = [
        {
          'post_id': 'new-event',
          'post_title': '新事件内容',
          'post_excerpt': '正文',
          'notice_count': 1,
          'comment_unread': 1,
        },
      ];
      await driveIo(tester, Notify.instance.accept(api.state));
      await drain(tester);
      expect(api.notificationRequests, hasLength(1));
      selected.value = 0;
      await drain(tester);
      expect(api.notificationRequests, hasLength(2));
      expect(find.text('新事件内容'), findsOneWidget);
      expect(find.text('缓存互动'), findsNothing);
      selected.value = 1;
      await drain(tester);
      selected.value = 0;
      await drain(tester);
      expect(api.notificationRequests, hasLength(3));
      await tester.pumpWidget(const SizedBox());
      await drain(tester);
      selected.dispose();
    });
  }
  testWidgets('通知页按内容显示，只清通知层，进入内容仍保留正确快照', (tester) async {
    String? opened;
    int? captured;
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          api: api,
          sessions: sessions,
          onOpenPost: (id, through) async {
            opened = id;
            captured = through;
          },
        ),
      ),
    );
    await drain(tester);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(api.tab, 0);
    expect(api.square, 3);
    expect(api.post, 3);
    expect(api.reads.every((r) => r['scope'] == 'notify'), isTrue);
    await tester.tap(find.text('有通知的内容'));
    await tester.pump();
    expect(opened, 'notification-post');
    expect(captured, 10);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('点赞、总数、头像和更多列表使用同一真实操作状态', (tester) async {
    await tester.pumpWidget(
      wrap(
        Column(
          children: [
            const SquarePostActions(postId: 'like-post'),
            SquareLikesStrip(
              postId: 'like-post',
              api: api,
              sessions: sessions,
              showLikeButton: false,
            ),
          ],
        ),
      ),
    );
    await drain(tester);
    await tester.tap(find.byTooltip('点赞'));
    await drain(tester);
    expect(api.likes, 1);
    expect(find.byTooltip('取消点赞'), findsOneWidget);
    expect(find.text('点赞 1'), findsOneWidget);
    await tester.tap(find.text('更多'));
    await drain(tester);
    expect(find.byType(SquareLikesPage), findsOneWidget);
    expect(find.text('点赞公民'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await drain(tester);
    await tester.tap(find.byTooltip('取消点赞'));
    await drain(tester);
    expect(api.likes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('点击评论打开该讨论串，包含多位参与者并按时间展示', (tester) async {
    await tester.pumpWidget(
      wrap(
        Comments(
          postId: 'thread-post',
          api: api,
          sessionProvider: sessions,
          ownerCid: cid,
        ),
      ),
    );
    await drain(tester);
    await tester.tap(find.text('收到的回复'));
    await drain(tester);
    expect(find.byType(SquareCommentThreadPage), findsOneWidget);
    expect(api.requests, contains('thread:received'));
    expect(find.text('根评论'), findsOneWidget);
    expect(find.text('第三位参与者'), findsOneWidget);
    expect(api.threadRows.map((r) => r['cid_number']).toSet(), {
      cid,
      peerCid,
      thirdCid,
    });
    for (final name in ['本人', '用户甲', '用户乙']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(
      tester.getTopLeft(find.text('收到的回复')).dy,
      lessThan(tester.getTopLeft(find.text('第三位参与者')).dy),
    );
    expect(
      tester.getTopLeft(find.text('根评论')).dy,
      lessThan(tester.getTopLeft(find.text('第三位参与者')).dy),
    );
    expect(
      api.reads.any(
        (r) => r['scope'] == 'square' || r['scope'] == 'notify',
      ),
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
    await driveIo(tester, SocialIsar.instance.read<void>((_) async {}));
  });
  testWidgets('广场仅在实际选中时清父层，重复点击当前子tab重新拉流', (tester) async {
    final selected = ValueNotifier<int>(1);
    addTearDown(selected.dispose);
    await tester.pumpWidget(
      wrap(
        SquareHomePage(
          identityService: Identity(),
          feedSource: api,
          sessionProvider: sessions,
          tabOrderStore: Order(),
          selectedTab: selected,
        ),
      ),
    );
    await drain(tester);
    expect(api.square, 3);
    expect(api.tab, 3);
    expect(api.post, 3);
    selected.value = 0;
    await drain(tester);
    expect(api.square, 0);
    expect(api.tab, 3);
    expect(api.post, 3);
    expect(
      tester
          .widget<SquareFeedTabs>(find.byType(SquareFeedTabs))
          .notificationsUnread,
      3,
    );
    final calls = api.feedCalls;
    await tester.tap(find.text('推荐'));
    await drain(tester);
    expect(api.feedCalls, calls + 1);
    await tester.tap(find.text('互动'));
    await drain(tester);
    expect(api.tab, 0);
    expect(api.post, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });
  for (final hidden in [false, true]) {
    testWidgets('广场清读在途收到新事件，${hidden ? '隐藏期间保留角标，返回后' : '可见时'}补清新上界且不清另外两级', (
      tester,
    ) async {
      final selected = ValueNotifier<int>(0);
      addTearDown(selected.dispose);
      final held = Completer<Map<String, dynamic>>();
      api.heldSquareRead = held;
      await tester.pumpWidget(
        wrap(
          SquareHomePage(
            identityService: Identity(),
            feedSource: api,
            sessionProvider: sessions,
            tabOrderStore: Order(),
            selectedTab: selected,
          ),
        ),
      );
      await pumpIo(tester);
      expect(api.capturedSquareRead, isNotNull);
      if (hidden) selected.value = 1;
      api.revision++;
      api.sequence++;
      api.square = 1;
      api.tab = 4;
      api.post = 4;
      await driveIo(tester, Notify.instance.accept(api.state));
      held.complete(api.capturedSquareRead!);
      await drain(tester);
      if (hidden) {
        expect(Notify.instance.unread, 1);
        expect(api.reads, hasLength(1));
        selected.value = 0;
        await drain(tester);
      }
      expect(api.reads, [
        {'scope': 'square', 'post_id': null, 'through': 10},
        {'scope': 'square', 'post_id': null, 'through': 11},
      ]);
      expect(
        [
          Notify.instance.unread,
          Notify.instance.notificationUnread,
          api.post,
        ],
        [0, 4, 4],
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    });
  }
  for (final staleError in [false, true]) {
    testWidgets('广场清读切账号不等待旧请求，迟到${staleError ? '错误' : '回执'}不覆盖新账号', (
      tester,
    ) async {
      final held = Completer<Map<String, dynamic>>();
      api.heldSquareRead = held;
      await tester.pumpWidget(
        wrap(
          SquareHomePage(
            identityService: Identity(),
            feedSource: api,
            sessionProvider: sessions,
            tabOrderStore: Order(),
          ),
        ),
      );
      await pumpIo(tester);
      final old = api.capturedSquareRead!;
      user.currentCid = peerCid;
      api.revision = 1;
      api.square = 2;
      api.tab = 4;
      api.post = 5;
      Notify.instance.invalidate();
      await driveIo(tester, Notify.instance.accept(api.state));
      await drain(tester);
      expect(held.isCompleted, isFalse);
      expect(api.readOwners, [cid, peerCid]);
      expect(
        [
          Notify.instance.unread,
          Notify.instance.notificationUnread,
          api.post,
        ],
        [0, 4, 5],
      );
      if (staleError) {
        held.completeError(StateError('旧账号清读失败'));
      } else {
        held.complete(old);
      }
      await drain(tester);
      expect(api.readOwners, [cid, peerCid]);
      expect(Notify.instance.cidNumber, peerCid);
      expect(
        [
          Notify.instance.unread,
          Notify.instance.notificationUnread,
          api.post,
        ],
        [0, 4, 5],
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    });
  }
  testWidgets('点赞期间迟到的头像列表不能覆盖新数量', (tester) async {
    final held = Completer<Map<String, dynamic>>();
    api.heldLikes = held;
    await tester.pumpWidget(
      wrap(
        Column(
          children: [
            const SquarePostActions(postId: 'race-like'),
            SquareLikesStrip(
              postId: 'race-like',
              api: api,
              sessions: sessions,
              showLikeButton: false,
            ),
          ],
        ),
      ),
    );
    await drain(tester);
    await tester.tap(find.byTooltip('点赞'));
    await drain(tester);
    expect(api.likes, 1);
    held.complete({
      'is_ok': true,
      'items': [],
      'next_cursor': null,
      'state': {'post_id': 'race-like', 'like_count': 0, 'liked_by_me': false},
    });
    await drain(tester);
    expect(find.text('点赞 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });
  testWidgets('直接打开文章详情的已点赞状态可以正确取消', (tester) async {
    api.likes = 1;
    api.liked = true;
    await tester.pumpWidget(
      wrap(
        SquareLikesStrip(postId: 'article-only', api: api, sessions: sessions),
      ),
    );
    await drain(tester);
    expect(find.byTooltip('取消点赞'), findsOneWidget);
    await tester.tap(find.byTooltip('取消点赞'));
    await drain(tester);
    expect(api.likes, 0);
    expect(find.text('点赞 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });
  testWidgets('持久化通知为首项后真实加载通知；隐藏期间不刷新或清读，返回后分别清两级', (tester) async {
    await tester.runAsync(
      () => const SquareTabOrderStore().write([
        SquareFeedKind.notify,
        ...SquareFeedKind.values.where(
          (kind) => kind != SquareFeedKind.notify,
        ),
      ]),
    );
    final selected = ValueNotifier<int>(0);
    addTearDown(selected.dispose);
    final home = SquareHomePage(
      identityService: Identity(),
      feedSource: api,
      sessionProvider: sessions,
      selectedTab: selected,
    );
    await tester.pumpWidget(
      wrap(
        ValueListenableBuilder<int>(
          valueListenable: selected,
          builder: (context, index, _) => IndexedStack(
            index: index,
            children: [home, const Text('其他底部页面')],
          ),
        ),
      ),
    );
    await drain(tester);
    expect(
      tester.widget<SquareFeedTabs>(find.byType(SquareFeedTabs)).order.first,
      SquareFeedKind.notify,
    );
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(find.byTooltip('互动'), findsNothing);
    expect(api.feedCalls, 0);
    expect(api.notificationRequests, isNotEmpty);
    expect([api.square, api.tab, api.post], [0, 0, 3]);
    selected.value = 1;
    await drain(tester);
    final requests = api.notificationRequests.length;
    api.reads.clear();
    api.revision++;
    api.sequence++;
    api.square = 1;
    api.tab = 1;
    api.post = 4;
    await driveIo(tester, Notify.instance.accept(api.state));
    await drain(tester);
    expect(find.text('其他底部页面'), findsOneWidget);
    expect(api.notificationRequests.length, requests);
    expect(api.reads, isEmpty);
    expect([api.square, api.tab, api.post], [1, 1, 4]);
    selected.value = 0;
    await drain(tester);
    expect(api.notificationRequests.length, greaterThan(requests));
    expect([api.square, api.tab, api.post], [0, 0, 4]);
    expect(api.feedCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });

  testWidgets('通知请求在途切换底部tab，迟到响应不清读，重新显示才清读', (tester) async {
    final selected = ValueNotifier<int>(0);
    addTearDown(selected.dispose);
    final held = Completer<Map<String, dynamic>>();
    final response = api.page();
    api.onNotifications = (session, cursor, through) => held.future;
    await tester.pumpWidget(
      wrap(
        ValueListenableBuilder<int>(
          valueListenable: selected,
          builder: (context, index, _) => IndexedStack(
            index: index,
            children: [
              SquareNotificationsPage(
                api: api,
                sessions: sessions,
                selectedTab: selected,
                onOpenPost: (_, _) async {},
              ),
              const Text('隐藏通知页'),
            ],
          ),
        ),
      ),
    );
    await pumpIo(tester);
    expect(api.notificationRequests, hasLength(1));
    selected.value = 1;
    await pumpIo(tester);
    held.complete(response);
    await drain(tester);
    expect(api.tab, 3);
    expect(api.reads, isEmpty);
    expect(api.notificationRequests, hasLength(1));
    api.onNotifications = null;
    selected.value = 0;
    await drain(tester);
    expect(api.tab, 0);
    expect(api.square, 3);
    expect(api.post, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });

  testWidgets('通知页后台收到事件不请求不清读，回前台补刷', (tester) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await drain(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final requests = api.notificationRequests.length;
    api.reads.clear();
    api.tab = 1;
    api.revision++;
    api.sequence++;
    await driveIo(tester, Notify.instance.accept(api.state));
    await pumpIo(tester);
    expect(api.notificationRequests.length, requests);
    expect(api.reads, isEmpty);
    expect(api.tab, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await drain(tester);
    expect(api.notificationRequests.length, greaterThan(requests));
    expect(api.tab, 0);
    expect(api.post, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });

  for (final deletion in [false, true]) {
    testWidgets('通知列表在途${deletion ? '撤销最后通知' : '收到新事件'}时丢弃旧快照并补刷', (
      tester,
    ) async {
      final key = GlobalKey<SquareNotificationsPageState>();
      await tester.pumpWidget(
        wrap(
          SquareNotificationsPage(
            key: key,
            api: api,
            sessions: sessions,
            onOpenPost: (_, _) async {},
          ),
        ),
      );
      await drain(tester);
      final old = api.page(), held = Completer<Map<String, dynamic>>();
      var intercepted = false;
      api.onNotifications = (session, cursor, through) {
        if (!intercepted) {
          intercepted = true;
          return held.future;
        }
        return Future.value(api.page());
      };
      unawaited(key.currentState!.refresh());
      await pumpIo(tester);
      api.reads.clear();
      api.revision++;
      if (deletion) {
        api.notificationItems = [];
      } else {
        api.sequence++;
        api.tab = 1;
        api.post = 4;
        api.notificationItems = [
          {
            'post_id': 'new-post',
            'post_title': '新到的通知内容',
            'post_excerpt': '新内容',
            'notice_count': 1,
            'comment_unread': 1,
          },
        ];
      }
      await driveIo(tester, Notify.instance.accept(api.state));
      await pumpIo(tester);
      held.complete(old);
      await drain(tester);
      expect(find.text('有通知的内容'), findsNothing);
      expect(find.text(deletion ? '暂无评论互动' : '新到的通知内容'), findsOneWidget);
      expect(api.notificationRequests.length, greaterThan(2));
      if (!deletion) {
        expect(api.reads, isNotEmpty);
        expect(
          api.reads.every(
            (r) => r['scope'] == 'notify' && r['through'] == 11,
          ),
          isTrue,
        );
      }
      expect(api.square, 3);
      expect(api.post, deletion ? 3 : 4);
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    });
  }

  testWidgets('在途相同刷新共用一次列表请求', (tester) async {
    final key = GlobalKey<SquareNotificationsPageState>();
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          key: key,
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await drain(tester);
    final old = api.page(), held = Completer<Map<String, dynamic>>();
    var intercepted = false;
    api.onNotifications = (session, cursor, through) {
      if (!intercepted) {
        intercepted = true;
        return held.future;
      }
      return Future.value(api.page());
    };
    final before = api.notificationRequests.length;
    unawaited(key.currentState!.refresh());
    await pumpIo(tester);
    unawaited(key.currentState!.refresh());
    held.complete(old);
    await drain(tester);
    expect(api.notificationRequests.length, before + 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });

  for (final staleError in [false, true]) {
    testWidgets('同版本切账号不等待旧HTTP，迟到${staleError ? '错误' : '结果'}不覆盖新账号', (
      tester,
    ) async {
      final key = GlobalKey<SquareNotificationsPageState>();
      await tester.pumpWidget(
        wrap(
          SquareNotificationsPage(
            key: key,
            api: api,
            sessions: sessions,
            onOpenPost: (_, _) async {},
          ),
        ),
      );
      await drain(tester);
      final old = api.page(), held = Completer<Map<String, dynamic>>();
      var intercepted = false;
      api.onNotifications = (session, cursor, through) {
        if (session.cidNumber == cid && !intercepted) {
          intercepted = true;
          return held.future;
        }
        return Future.value(api.page());
      };
      unawaited(key.currentState!.refresh());
      await pumpIo(tester);
      final sameRevision = api.revision;
      user.currentCid = 'CN220-CTZN2-100000078-2026';
      api.tab = 3;
      api.square = 3;
      api.post = 3;
      api.notificationItems = [
        {
          'post_id': 'new-account-post',
          'post_title': '新账号的通知',
          'post_excerpt': '正文',
          'notice_count': 3,
          'comment_unread': 3,
        },
      ];
      final cached = Map<String, dynamic>.of(api.state)..remove('cid_number');
      await driveIo(
        tester,
        UserIsar.instance.writeTxn((db) async {
          await db.collection<Notice>().put(
            Notice()
              ..cidNumber = user.currentCid
              ..stateData = jsonEncode(cached)
              ..pendingData = '[]',
          );
        }),
      );
      Notify.instance.invalidate();
      await driveIo(tester, Notify.instance.restore());
      expect(Notify.instance.noticeRev, sameRevision);
      await drain(tester);
      expect(held.isCompleted, isFalse);
      expect(api.notificationRequests, contains(user.currentCid));
      expect(find.text('新账号的通知'), findsOneWidget);
      expect(find.text('有通知的内容'), findsNothing);
      if (staleError) {
        held.completeError(StateError('旧账号HTTP失败'));
      } else {
        held.complete(old);
      }
      await drain(tester);
      expect(find.text('新账号的通知'), findsOneWidget);
      expect(find.text('互动读取失败，请下拉重试'), findsNothing);
      expect(api.readOwners.last, user.currentCid);
      await tester.pumpWidget(const SizedBox.shrink());
      await drain(tester);
    });
  }

  testWidgets('通知读取失败不清任何层级，明确重试后成功加载', (tester) async {
    api.onNotifications = (_, _, _) async => throw StateError('读取失败');
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await drain(tester);
    expect(find.text('互动读取失败，请下拉重试'), findsOneWidget);
    expect(api.reads, isEmpty);
    api.onNotifications = null;
    await tester.tap(find.text('互动读取失败，请下拉重试'));
    await drain(tester);
    expect(find.text('有通知的内容'), findsOneWidget);
    expect(api.tab, 0);
    expect(api.square, 3);
    expect(api.post, 3);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });
  testWidgets('清读回执在途收到新事件，旧回执不覆盖新计数且列表继续补刷', (tester) async {
    final held = Completer<Map<String, dynamic>>();
    api.heldNotificationRead = held;
    await tester.pumpWidget(
      wrap(
        SquareNotificationsPage(
          api: api,
          sessions: sessions,
          onOpenPost: (_, _) async {},
        ),
      ),
    );
    await pumpIo(tester);
    expect(api.capturedNotificationRead, isNotNull);
    api.revision++;
    api.sequence++;
    api.tab = 1;
    api.post = 4;
    api.notificationItems = [
      {
        'post_id': 'after-read',
        'post_title': '清读期间的新通知',
        'post_excerpt': '正文',
        'notice_count': 1,
        'comment_unread': 1,
      },
    ];
    await driveIo(tester, Notify.instance.accept(api.state));
    held.complete(api.capturedNotificationRead!);
    await drain(tester);
    expect(find.text('清读期间的新通知'), findsOneWidget);
    expect(find.text('有通知的内容'), findsNothing);
    expect(
      api.reads
          .where((row) => row['scope'] == 'notify')
          .map((row) => row['through'])
          .toList(),
      [10, 11],
    );
    expect([api.square, api.tab, api.post], [3, 0, 4]);
    await tester.pumpWidget(const SizedBox.shrink());
    await drain(tester);
  });
}

// 验证通知缓存、分页、绑定切换及已读意图幂等持久化。 / Verify notification caching, pagination, binding changes, and idempotent persistence of mark-as-read intents.

// 验证通知缓存、分页、绑定切换及已读意图幂等持久化。 / Verify notification caching, pagination, binding changes, and idempotent persistence of mark-as-read intents.

const _cidFeedNotifications = 'CN220-CTZN2-100000008-2026';
const _accountFeedNotifications =
    '0x1111111111111111111111111111111111111111111111111111111111111111';

class _UserFeedNotifications implements CurrentUserContext {
  String cid = _cidFeedNotifications;
  String account = _accountFeedNotifications;
  @override
  Future<CurrentUser?> resolve() async {
    return CurrentUser(
      account: CitizenWalletStateAccount(
        accountId: account,
        cc58Address: 'synthetic',
        name: '测试',
        walletIndex: 0,
        accountIndex: 0,
        isDefault: true,
        createdAtMillis: BigInt.one,
        signMode: CitizenWalletSignMode.hot,
      ),
      binding: IdentityBinding(
        chainId: _fixtureChainId,
        genesisHash: _fixtureGenesisHash,
        cidNumber: cid,
        accountId: account,

      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unused user boundary');
}

class _SessionsFeedNotifications implements SquareSessionProvider {
  _SessionsFeedNotifications(this.user);
  final _UserFeedNotifications user;
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return SquareSession(
      deviceId: '33' * 32,
      sessionToken: 'synthetic',
      userIdentity: ServiceUserIdentity(
        cidNumber: user.cid,
        chainId: _fixtureChainId,
        genesisHash: _fixtureGenesisHash,
      ),
      accountId: user.account,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unused session boundary');
}

Map<String, dynamic> _state(
  int noticeRev,
  int unread, {
  String cid = _cidFeedNotifications,
  String accountId = _accountFeedNotifications,
}) => {
  'is_ok': true,
  'cid_number': cid,
  'account_id': accountId,
  'notice_rev': noticeRev,
  'square_unread': unread,
  'notify_unread': 0,
  'following_unread': unread,
  'interaction_unread': 0,
  'interaction_sequence': 0,
  'through': 10,
  'membergate': null,
  'creator': null,
};

class _ApiFeedNotifications extends SquareContentClient {
  _ApiFeedNotifications() : super(baseUrl: 'https://notify.test/api/citizenserve');
  int reads = 0, writes = 0;
  final readThrough = <int?>[];
  bool offline = false;
  Completer<Map<String, dynamic>>? heldWrite;
  Completer<void>? writeStarted;
  final writtenIds = <List<int>>[];
  Completer<Map<String, dynamic>>? pending;
  Future<Map<String, dynamic>> Function(SquareSession)? onRead;
  Map<String, dynamic> value = _state(1, 2);
  @override
  Future<Map<String, dynamic>> fetchNotificationState({
    required SquareSession session,
  }) async {
    reads++;
    if (onRead != null) return onRead!(session);
    return pending == null ? value : await pending!.future;
  }

  @override
  Future<Map<String, dynamic>> markNotifyRead({
    required SquareSession session,
    String scope = 'square',
    String? postId,
    List<int> ids = const [],
    int? through,
    List<String> postIds = const [],
    List<String> commentIds = const [],
  }) async {
    writes++;
    if (writeStarted?.isCompleted == false) writeStarted!.complete();
    writtenIds.add(List.of(ids));
    readThrough.add(through);
    if (offline) throw StateError('synthetic offline');
    return heldWrite == null ? value : await heldWrite!.future;
  }
}

void _registerFeedNotifications() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late _UserFeedNotifications user;
  late _ApiFeedNotifications api;
  late _SessionsFeedNotifications sessions;
  late Notify service;
  setUp(() {
    user = _UserFeedNotifications();
    api = _ApiFeedNotifications();
    sessions = _SessionsFeedNotifications(user);
    service = Notify(api: api, sessions: sessions, user: user);
  });
  tearDown(() {
    service.dispose();
    api.close();
  });
  Map<String, dynamic> cacheState(int revision) => _state(revision, 0)
    ..['interaction_sequence'] = 10
    ..['following_unread'] = 0;
  NotificationListSnapshot list(int revision, {String title = '本机互动'}) =>
      NotificationListSnapshot(
        revision: revision,
        sequence: 10,
        through: 10,
        nextCursor: 'opaque.cursor',
        items: [
          {
            'post_id': 'cached-post',
            'post_title': title,
            'post_excerpt': '已获取内容',
            'notice_count': 3,
            'comment_unread': 0,
            'session_token': 'not-a-cache-field',
          },
        ],
      );
  test('通知列表与分页落入原Notice，关闭重开只读本机且不保存多余字段', () async {
    await service.accept(cacheState(7));
    expect(await service.cacheList(service.scope!, list(7)), isTrue);
    final saved = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(saved.listData, isNot(contains('session_token')));
    expect(saved.listData, isNot(contains('cid_number')));
    await (await UserIsar.instance.db()).close();
    final restored = Notify(api: api, sessions: sessions, user: user);
    addTearDown(restored.dispose);
    expect(await restored.restore(), isTrue);
    expect(restored.cachedList!.nextCursor, 'opaque.cursor');
    expect(restored.cachedList!.items.single['post_title'], '本机互动');
    expect(api.reads + api.writes, 0);
    expect(sessions.calls, 0);
  });
  test('列表保存保留计数和待发已读，计数回执也保留列表', () async {
    await service.accept(cacheState(7));
    await service.cacheList(service.scope!, list(7));
    api.offline = true;
    await service.read(
      owner: service.scope,
      scope: 'post',
      postId: 'cached-post',
      through: 10,
    );
    await service.accept(cacheState(8));
    var saved = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(
      NotificationListSnapshot.decode(saved.listData!, service.scope!).revision,
      7,
    );
    expect((jsonDecode(saved.pendingData!) as List), hasLength(1));
    await service.cacheList(service.scope!, list(8));
    saved = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(jsonDecode(saved.stateData)['notice_rev'], 8);
    expect(jsonDecode(saved.pendingData!), hasLength(1));
  });
  test('换绑不采用旧列表或重放旧绑定待发已读，迟到缓存不能写入', () async {
    await service.accept(cacheState(7));
    final old = service.scope!;
    await service.cacheList(old, list(7));
    api.offline = true;
    await service.read(owner: old, scope: 'square', through: 10);
    user.account = '0x${'22' * 32}';
    service.invalidate();
    await service.restore();
    expect(service.cachedList, isNull);
    expect(await service.cacheList(old, list(7)), isFalse);
    api.offline = false;
    api.value = _state(8, 0);
    await service.calibrate();
    expect(api.writes, 1);
    expect(api.reads, 1);
  });
  test('等待数据库时请求失效，迟到列表不能覆盖已有缓存', () async {
    await service.accept(cacheState(7));
    final owner = service.scope!;
    await service.cacheList(owner, list(7));
    final entered = Completer<void>(), release = Completer<void>();
    final blocking = UserIsar.instance.read((_) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    var current = true;
    final saving = service.cacheList(
      owner,
      list(7, title: '迟到内容'),
      isCurrentRequest: () => current,
    );
    await pumpEventQueue();
    current = false;
    release.complete();
    await blocking;
    expect(await saving, isFalse);
    final row = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(
      NotificationListSnapshot.decode(
        row.listData!,
        owner,
      ).items.single['post_title'],
      '本机互动',
    );
  });
  test('损坏列表缓存不展示也不删除原缓存', () async {
    await service.accept(cacheState(7));
    await UserIsar.instance.writeTxn((db) async {
      final row = (await db.notices.getByCidNumber(_cidFeedNotifications))!;
      row.listData = '{"items":"bad"}';
      await db.notices.put(row);
    });
    service.invalidate();
    await service.restore();
    expect(service.cachedList, isNull);
    final row = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(row.listData, '{"items":"bad"}');
    expect(api.reads + api.writes, 0);
  });
  test('相同已读选择排序去重，合并在途请求并跳过已确认意图', () async {
    await service.restore();
    api.heldWrite = Completer<Map<String, dynamic>>();
    api.writeStarted = Completer<void>();
    final first = service.read(owner: service.scope, ids: [2, 1]);
    await api.writeStarted!.future.timeout(const Duration(seconds: 5));
    final second = service.read(owner: service.scope, ids: [1, 2, 2]);
    await pumpEventQueue();
    expect(api.writes, 1);
    api.heldWrite!.complete(_state(2, 0));
    await Future.wait([first, second]);
    final calls = sessions.calls;
    await service.read(owner: service.scope, ids: [2, 1]);
    expect(api.writes, 1);
    expect(api.writtenIds.single, [1, 2]);
    expect(sessions.calls, calls);
  });
  test('仅确认队列维护不通知页面，不触发无数据变化的补拉', () async {
    await service.accept(_state(1, 2));
    var changes = 0;
    service.addListener(() => changes++);
    api.value = _state(1, 2);
    await service.read(owner: service.scope, ids: [1]);
    expect(api.writes, 1);
    expect(changes, 0);
    final row = (await UserIsar.instance.read(
      (db) => db.notices.getByCidNumber(_cidFeedNotifications),
    ))!;
    expect(jsonDecode(row.pendingData!), isEmpty);
  });
  test('云端确认后本机保存失败，重复意图只补保存不再POST', () async {
    var failAckSave = true;
    String? pending;
    final controlled = Notify(
      api: api,
      sessions: sessions,
      user: user,
      cacheWriter: (owner, state, queue, {required isCurrent}) async {
        if (api.writes > 0 &&
            (jsonDecode(queue) as List).isEmpty &&
            failAckSave) {
          failAckSave = false;
          throw StateError('synthetic local write failure');
        }
        pending = queue;
      },
    );
    addTearDown(controlled.dispose);
    await controlled.restore();
    var changes = 0;
    controlled.addListener(() => changes++);
    api.value = _state(2, 0);
    await controlled.read(owner: controlled.scope, ids: [1]);
    expect(api.writes, 1);
    expect(changes, 0);
    expect(jsonDecode(pending!), hasLength(1));
    await controlled.read(owner: controlled.scope, ids: [1]);
    expect(api.writes, 1);
    expect(api.reads, 0);
    expect(changes, 1);
    expect(jsonDecode(pending!), isEmpty);
  });
  test('重复的持久待发意图只重放一次，作用域不会合并', () async {
    final intent = {
      'scope': 'interaction',
      'post_id': null,
      'ids': [2, 1],
      'through': null,
      'post_ids': [],
      'comment_ids': [],
    };
    await UserIsar.instance.writeTxn((db) async {
      await db.notices.put(
        user_store.Notice()
          ..cidNumber = _cidFeedNotifications
          ..stateData = jsonEncode(cacheState(1)..remove('cid_number'))
          ..pendingData = jsonEncode([
            intent,
            {
              ...intent,
              'ids': [1, 2, 2],
            },
          ]),
      );
    });
    api.value = cacheState(2);
    await service.calibrate();
    expect(api.writes, 1);
    expect(api.reads, 0);
    await service.read(owner: service.scope, scope: 'square', through: 10);
    expect(api.writes, 2);
  });
  test('父层和通知层回执不使列表失效，内容层变化仍要求刷新', () async {
    await service.accept(cacheState(1));
    await service.cacheList(service.scope!, list(1));
    api.value = cacheState(2);
    await service.read(owner: service.scope, scope: 'square', through: 10);
    expect(service.listRevision, 1);
    api.value = cacheState(3);
    await service.read(
      owner: service.scope,
      scope: 'notify',
      through: 10,
    );
    expect(service.listRevision, 1);
    api.value = cacheState(4);
    await service.read(
      owner: service.scope,
      scope: 'post',
      postId: 'cached-post',
      through: 10,
    );
    expect(service.listRevision, 4);
  });
  test('旧通知快照拒绝展示且原样保留，读取不升级或删除待回执', () async {
    final old = _state(7, 4);
    old['revision'] = old.remove('notice_rev');
    old['ok'] = old.remove('is_ok');
    old.remove('cid_number');
    final pending = jsonEncode([
      {
        'scope': 'square',
        'ids': [],
        'through': 1,
        'post_ids': [],
        'comment_ids': [],
      },
    ]);
    await UserIsar.instance.writeTxn((db) async {
      await db.collection<user_store.Notice>().put(
        user_store.Notice()
          ..cidNumber = _cidFeedNotifications
          ..stateData = jsonEncode(old)
          ..pendingData = pending,
      );
    });
    expect(await service.restore(), true);
    expect(service.noticeRev, 0);
    expect(service.unread, 0);
    expect(api.reads, 0);
    final saved = await UserIsar.instance.read(
      (db) => db.collection<user_store.Notice>().getByCidNumber(
        _cidFeedNotifications,
      ),
    );
    expect(saved!.stateData, jsonEncode(old));
    expect(saved.pendingData, pending);
  });
  test('缓存只在自然索引保存CID，重开恢复计数而不联网', () async {
    await service.accept(_state(7, 3));
    final row = (await UserIsar.instance.read(
      (db) => db.collection<user_store.Notice>().getByCidNumber(
        _cidFeedNotifications,
      ),
    ))!;
    expect(row.cidNumber, _cidFeedNotifications);
    expect((jsonDecode(row.stateData) as Map).containsKey('cid_number'), false);
    final restored = Notify(api: api, sessions: sessions, user: user);
    addTearDown(restored.dispose);
    expect(await restored.restore(), true);
    expect(restored.unread, 3);
    expect(restored.noticeRev, 7);
    expect(api.reads, 0);
  });
  test('绝对计数按新版本覆盖，重复、乱序和错误身份不累加', () async {
    await service.accept(_state(3, 5));
    await service.accept(_state(3, 5));
    await service.accept(_state(2, 9));
    await service.accept(_state(4, 9, cid: 'CN220-CTZN2-100000009-2026'));
    await service.accept({..._state(4, 9), 'interaction_unread': -1});
    await service.accept({..._state(4, 9), 'notify_unread': -1});
    final retiredCounter = _state(4, 9)..remove('notify_unread');
    retiredCounter['notifications_unread'] = 9;
    expect(await service.accept(retiredCounter), isFalse);
    expect(
      await service.read(
        owner: service.scope,
        scope: 'notifications',
        through: 10,
      ),
      isFalse,
    );
    expect(service.unread, 5);
    expect(service.noticeRev, 3);
    expect(api.reads, 0);
  });
  test('独立通知子tab计数按版本持久恢复，不从内容未读或关注计数推算', () async {
    await service.accept({
      ..._state(3, 5),
      'notify_unread': 2,
      'interaction_unread': 7,
    });
    expect(
      [service.unread, service.notificationUnread, service.followingUnread],
      [5, 2, 5],
    );
    final restored = Notify(api: api, sessions: sessions, user: user);
    addTearDown(restored.dispose);
    await restored.restore();
    expect(
      [restored.unread, restored.notificationUnread, restored.followingUnread],
      [5, 2, 5],
    );
    expect(api.reads, 0);
  });
  test('并发校准只读取一次，已有成功基线不因普通准备重复读取', () async {
    api.pending = Completer<Map<String, dynamic>>();
    final first = service.calibrate(), second = service.calibrate();
    await Future<void>.delayed(Duration.zero);
    api.pending!.complete(api.value);
    await Future.wait([first, second]);
    await service.calibrate();
    expect(api.reads, 1);
    expect(service.unread, 2);
  });
  test('自动校准复用最近成功基线，到期或账户变化后重新获取', () async {
    await Future.wait([service.calibrateIfStale(), service.calibrateIfStale()]);
    await service.calibrateIfStale();
    expect(api.reads, 1);
    await service.calibrate(maxAge: Duration.zero);
    expect(api.reads, 2);
    service.invalidate();
    await service.calibrateIfStale();
    expect(api.reads, 3);
  });
  test('坏校准响应不标成功基线，下次明确准备仍可请求', () async {
    api.value = {..._state(1, 2), 'square_unread': -1};
    await service.calibrate();
    api.value = _state(2, 1);
    await service.calibrate();
    expect(api.reads, 2);
    expect(service.unread, 1);
  });
  test('本地基线恢复不联网，换绑代次不采用此前状态', () async {
    await service.accept(_state(3, 5));
    final restored = Notify(api: api, sessions: sessions, user: user);
    addTearDown(restored.dispose);
    await restored.restore();
    expect(restored.unread, 5);
    expect(api.reads, 0);
    user.account = '0x${'22' * 32}';
    await restored.restore();
    expect(restored.unread, 0);
    await restored.accept(_state(4, 9));
    expect(restored.unread, 0);
    await restored.accept(_state(5, 1, accountId: user.account));
    expect(restored.unread, 1);
  });
  test('离线已读持久保存，恢复重放原意图并使用POST回执校准', () async {
    await service.accept(_state(1, 2));
    api.offline = true;
    await service.read(owner: service.scope, ids: [1]);
    expect(service.unread, 2);
    final restored = Notify(api: api, sessions: sessions, user: user);
    addTearDown(restored.dispose);
    api.offline = false;
    api.value = _state(2, 0);
    await restored.calibrate(force: true);
    expect(restored.unread, 0);
    expect(api.writes, 2);
    expect(api.reads, 0);
    await restored.calibrate();
    expect(api.reads, 0);
  });
  test('损坏展示缓存不装入计数并可通过一次校准修复', () async {
    await UserIsar.instance.writeTxn((db) async {
      await db.collection<user_store.Notice>().put(
        user_store.Notice()
          ..cidNumber = _cidFeedNotifications
          ..stateData = jsonEncode({
            ...(_state(8, 9)..remove('cid_number')),
            'square_unread': 'bad',
          }),
      );
    });
    await service.restore();
    expect(service.unread, 0);
    await service.calibrate();
    expect(service.unread, 2);
    expect(api.reads, 1);
  });
  test('并发冷恢复和推送不能回退版本，也不重复装入离线意图', () async {
    await UserIsar.instance.writeTxn((db) async {
      await db.collection<user_store.Notice>().put(
        user_store.Notice()
          ..cidNumber = _cidFeedNotifications
          ..stateData = jsonEncode(_state(1, 2)..remove('cid_number'))
          ..pendingData = jsonEncode([
            {
              'scope': 'interaction',
              'ids': [1],
              'through': null,
              'post_ids': [],
              'comment_ids': [],
            },
          ]),
      );
    });
    await Future.wait([
      service.accept(_state(5, 3)),
      service.accept(_state(3, 9)),
      service.restore(),
    ]);
    expect(service.noticeRev, 5);
    expect(service.unread, 3);
    api.value = _state(6, 1);
    await service.calibrate(force: true);
    expect(api.writes, 1);
    expect(service.unread, 1);
  });
  test('旧账号校准不阻止新账号首次校准，旧页面读意图不能改归新账号', () async {
    final old = Completer<Map<String, dynamic>>();
    api.onRead = (session) async => session.cidNumber == _cidFeedNotifications
        ? await old.future
        : _state(2, 4, cid: session.cidNumber, accountId: session.accountId);
    final first = service.calibrate();
    for (var i = 0; i < 100 && api.reads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final previous = service.scope!;
    user.cid = 'CN220-CTZN2-100000009-2026';
    user.account = '0x${'22' * 32}';
    service.invalidate();
    await service.calibrate();
    expect(api.reads, 2);
    expect(service.cidNumber, user.cid);
    expect(service.scope?.accountId, user.account);
    expect(service.unread, 4);
    expect(await service.read(owner: previous, ids: [1]), false);
    old.complete(_state(9, 9));
    await first;
    expect(service.unread, 4);
    expect(api.writes, 0);
  });
  test('明确广场范围使用捕获上界，不使用后来的推送上界', () async {
    await service.accept(_state(1, 2));
    final owner = service.scope!;
    final through = service.through;
    await service.accept({..._state(2, 3, cid: user.cid), 'through': 20});
    api.value = {..._state(3, 1, cid: user.cid), 'through': 20};
    await service.read(owner: owner, scope: 'square', through: through);
    expect(api.readThrough.single, 10);
    expect(service.unread, 1);
  });
  test('互动序号覆盖同批多帖，已读计数和重复快照不反复刷新', () async {
    await service.accept(_state(5, 2));
    var changes = 0;
    service.addListener(() => changes++);
    final state = {..._state(5, 2), 'through': 12, 'interaction_sequence': 12};
    await service.receive({
      'state': state,
      'post_id': 'another-post',
      'comment_id': 'comment',
    });
    expect(service.interactionSequence, 12);
    expect(changes, 1);
    await service.receive({'state': state});
    expect(changes, 1);
    await service.accept({
      ..._state(6, 1),
      'through': 12,
      'interaction_sequence': 12,
    });
    expect(service.interactionSequence, 12);
    await service.accept({
      ..._state(4, 9),
      'through': 11,
      'interaction_sequence': 11,
    });
    expect(service.interactionSequence, 12);
    expect(service.unread, 1);
  });
  test('通知保存失败后同版本补存，页面与会员展示只在保存成功后推进', () async {
    var attempts = 0, notifications = 0;
    Map<String, dynamic>? saved;
    final cache = Notify(
      api: api,
      sessions: sessions,
      user: user,
      cacheWriter: (owner, state, pending, {required isCurrent}) async {
        if (++attempts == 1) throw StateError('synthetic cache write failure');
        if (isCurrent()) saved = jsonDecode(state) as Map<String, dynamic>;
      },
    );
    addTearDown(cache.dispose);
    await cache.restore();
    cache.addListener(() => notifications++);
    await expectLater(cache.accept(_state(7, 4)), throwsStateError);
    expect(notifications, 0);
    await cache.accept(_state(7, 4));
    expect(attempts, 2);
    expect(saved?['notice_rev'], 7);
    expect(notifications, 1);
    await cache.accept(_state(7, 4));
    expect(attempts, 2);
  });
  test('坏待发已读不阻断有效意图和首次状态校准', () async {
    await UserIsar.instance.writeTxn((db) async {
      await db.collection<user_store.Notice>().put(
        user_store.Notice()
          ..cidNumber = _cidFeedNotifications
          ..stateData = jsonEncode(_state(1, 2)..remove('cid_number'))
          ..pendingData = jsonEncode([
            {'ids': 'bad'},
            {
              'ids': [],
              'through': null,
              'post_ids': ['self'],
              'comment_ids': [],
            },
          ]),
      );
    });
    await service.calibrate();
    expect(api.reads, 1);
    expect(api.writes, 0);
    final cleaned = await UserIsar.instance.read(
      (db) => db.collection<user_store.Notice>().getByCidNumber(
        _cidFeedNotifications,
      ),
    );
    expect(cleaned?.pendingData, '[]');
    service.invalidate();
    await UserIsar.instance.writeTxn((db) async {
      final row = (await db.collection<user_store.Notice>().getByCidNumber(
        _cidFeedNotifications,
      ))!;
      row.pendingData = jsonEncode([
        {'ids': 'bad'},
        {
          'scope': 'interaction',
          'ids': [1],
          'through': null,
          'post_ids': [],
          'comment_ids': [],
        },
      ]);
      await db.collection<user_store.Notice>().put(row);
    });
    await service.calibrate();
    expect(api.writes, 1);
    expect(api.reads, 1);
  });
  test('系统网络恢复只在前台校准，不建立轮询', () async {
    const channel = EventChannel('notifications.test/network');
    late MockStreamHandlerEventSink sink;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    final push = AppPushService(networkChannel: channel);
    service.configure(api: api, sessions: sessions, user: user, push: push);
    await Future<void>.delayed(Duration.zero);
    service.setForeground(false);
    sink.success(false);
    sink.success(true);
    await Future<void>.delayed(Duration.zero);
    expect(api.reads, 0);
    service.setForeground(true);
    await service.calibrate(force: true);
    expect(api.reads, 1);
    sink.success(false);
    sink.success(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(api.reads, 1);

    service.invalidate();
    final recovered = Completer<void>();
    api.onRead = (_) async {
      recovered.complete();
      return api.value;
    };
    sink.success(false);
    sink.success(true);
    await recovered.future.timeout(const Duration(seconds: 2));
    expect(api.reads, 2);
  });
}

// 验证评论缓存、分页、幂等重试、回复关联及身份切换。 / Verify comment caching, pagination, idempotent retries, reply associations, and identity changes.

// 验证评论缓存、分页、幂等重试、回复关联及身份切换。 / Verify comment caching, pagination, idempotent retries, reply associations, and identity changes.

const _cidInteractionComments = 'CN220-CTZN2-100000007-2026';
Map<String, dynamic> _comment({
  String replyText = '评论',
  String post = 'post',
  String state = 'active',
  String id = 'comment',
  int createdAt = 1000000,
  String author = _cidInteractionComments,
}) => {
  'created_at': createdAt,
  'comment_id': id,
  'post_id': post,
  'cid_number': author,
  'reply_text': replyText,
  'reply_state': state,
  'display_name': '公民',
  'reply_to': null,
};

class _SessionsInteractionComments implements SquareSessionProvider {
  @override
  Future<SquareSession?> ensureSession() async => SquareSession(
    deviceId: '33' * 32,
    sessionToken: 'synthetic',
    userIdentity: ServiceUserIdentity(
      cidNumber: _cidInteractionComments,
      chainId: _fixtureChainId,
      genesisHash: _fixtureGenesisHash,
    ),
    accountId: '0x${'11' * 32}',

    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unused session boundary');
}

class _UserInteractionComments implements CurrentUserContext {
  String cid = _cidInteractionComments;
  bool fail = false;
  @override
  Future<CurrentUser?> resolve() async {
    if (fail) throw StateError('synthetic identity read failure');
    return CurrentUser(
      account: CitizenWalletStateAccount(
        accountId: '0x${'11' * 32}',
        cc58Address: 'synthetic',
        name: '评论测试',
        walletIndex: 0,
        accountIndex: 0,
        isDefault: true,
        createdAtMillis: BigInt.one,
        signMode: CitizenWalletSignMode.hot,
      ),
      binding: IdentityBinding(
        chainId: _fixtureChainId,
        genesisHash: _fixtureGenesisHash,
        cidNumber: cid,
        accountId: '0x${'11' * 32}',

      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Map<String, dynamic> _notice(int revision) => {
  'is_ok': true,
  'cid_number': _cidInteractionComments,
  'account_id': '0x${'11' * 32}',
  'notice_rev': revision,
  'square_unread': 0,
  'notify_unread': 0,
  'following_unread': 0,
  'interaction_unread': 0,
  'interaction_sequence': 0,
  'through': revision,
  'membergate': null,
  'creator': null,
};

class _ApiInteractionComments extends SquareContentClient {
  _ApiInteractionComments() : super(baseUrl: 'https://comments.test/api/citizenserve');
  int reads = 0;
  Future<Map<String, dynamic>> Function(int)? onRead;
  bool failSend = false;
  final operations = <String>[];
  final replies = <String?>[], deleted = <String>[], targets = <String?>[];
  final cursors = <String?>[];
  Map<String, dynamic>? firstPage, nextPage;
  @override
  Future<Map<String, dynamic>> fetchComments({
    required SquareSession session,
    required String postId,
    String? cursor,
    String? target,

    String? mode,
    String? thread,
    int? through,
  }) async {
    reads++;
    if (onRead != null) return onRead!(reads);
    cursors.add(cursor);
    targets.add(target);
    return (cursor == null ? firstPage : nextPage) ??
        {'is_ok': true, 'items': <Object>[], 'next_cursor': null};
  }

  @override
  Future<Map<String, dynamic>> createComment({
    required SquareSession session,
    required String postId,
    required String opId,
    required String replyText,
    String? replyTo,
  }) async {
    operations.add(opId);
    replies.add(replyTo);
    if (failSend) throw StateError('synthetic offline');
    return {
      'is_ok': true,
      'comment': _comment(replyText: replyText, post: postId),
    };
  }

  @override
  Future<Map<String, dynamic>> markNotifyRead({
    required SquareSession session,
    String scope = 'square',
    List<int> ids = const [],
    int? through,
    List<String> postIds = const [],
    List<String> commentIds = const [],

    String? postId,
  }) async => _notice(5);
  @override
  Future<void> deleteComment({
    required SquareSession session,
    required String postId,
    required String commentId,
  }) async {
    deleted.add(commentId);
  }
}

Future<void> _drain(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(done(), isTrue);
}

// 真实Isar任务与Widget微任务在同一区域驱动，避免runAsync等待另一虚拟区域的队列。 / Real Isar tasks and Widget microtasks are driven in the same area to avoid the queue of runAsync waiting for another virtual area.
Future<void> _complete(
  WidgetTester tester,
  Future<dynamic> Function() action,
) async {
  var done = false;
  Object? failure;
  unawaited(
    action().then<void>(
      (_) {
        done = true;
      },
      onError: (Object error) {
        failure = error;
        done = true;
      },
    ),
  );
  await _drain(tester, () => done);
  if (failure != null) throw failure!;
}

// Widget用例在仍可驱动原生异步任务时关库，失败用例也不污染下一用例。 / The Widget use case closes the library when it can still drive native asynchronous tasks, and the failed use case will not pollute the next use case.
Future<void> _check(WidgetTester tester, Future<void> Function() body) async {
  final notices = _ApiInteractionComments();
  Notify.instance.configure(
    api: notices,
    sessions: _SessionsInteractionComments(),
    user: _UserInteractionComments(),
  );
  try {
    await body();
  } finally {
    Notify.instance.stop();
    notices.close();
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    var closed = false;
    Object? error;
    unawaited(
      SocialIsar.instance.resetForTest().then<void>(
        (_) {
          closed = true;
        },
        onError: (Object value) {
          error = value;
          closed = true;
        },
      ),
    );
    await _drain(tester, () => closed);
    if (error != null) throw error!;
    await tester.runAsync(() => UserIsar.instance.resetForTest());
  }
}

void _registerInteractionComments() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  test('模型拒绝坏分页行和已删除正文，不用空列表掩盖错误', () {
    expect(SquareComment.fromJson(_comment()).replyText, '评论');
    for (final value in [
      {..._comment(), 'created_at': 0},
      _comment(state: 'unknown'),
      _comment(state: 'deleted'),
      _comment(replyText: '字' * 2001),
    ]) {
      expect(() => SquareComment.fromJson(value), throwsFormatException);
    }
    expect(
      SquareComment.fromJson(
        _comment(replyText: '', state: 'deleted'),
      ).replyState,
      'deleted',
    );
  });
  testWidgets('发送失败保留相同操作ID，重试不创建第二个操作', (tester) async {
    await _check(tester, () async {
      await tester.runAsync(() => SocialIsar.instance.read((_) async => null));
      final api = _ApiInteractionComments()..failSend = true;
      addTearDown(api.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comment-input')))
            .readOnly,
        isTrue,
        reason: '身份和本机缓存恢复期间不能提前编辑或发送',
      );
      await _drain(tester, () => find.text('暂无评论').evaluate().isNotEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('comment-input')),
        '原评论',
      );
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(tester, () => find.text('重试发送').evaluate().isNotEmpty);
      api.failSend = false;
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(
        tester,
        () =>
            find.text('原评论').evaluate().isNotEmpty &&
            find.text('发送').evaluate().isNotEmpty,
      );
      expect(api.operations.length, 2);
      expect(api.operations.toSet().length, 1);
      expect(api.reads, 1);
    });
  });
  for (final mode in ['page', 'pending', 'mixed']) {
    testWidgets('评论旧缓存$mode拒绝操作且原样保留，刷新读取并发新快照', (tester) async {
      await _check(tester, () async {
        final row = _comment(replyText: '旧评论');
        if (mode == 'page') {
          for (final entry in {
            'created_at': 'time',
            'reply_text': 'body',
            'reply_state': 'state',
          }.entries) {
            row[entry.value] = row.remove(entry.key);
          }
        }
        final page = jsonEncode({
          'items': [row],
          'next_cursor': null,
        });
        final pending = jsonEncode({
          'op_id': '11' * 16,
          if (mode == 'page' || mode == 'mixed') 'reply_text': '旧待发',
          if (mode != 'page') 'body': '旧待发',
          'reply_to': null,
        });
        await tester.runAsync(
          () => SocialIsar.instance.writeTxn((db) async {
            await db.collection<social_store.Reply>().put(
              social_store.Reply()
                ..cidNumber = _cidInteractionComments
                ..postId = 'post'
                ..pageData = page
                ..pendingData = pending,
            );
          }),
        );
        final api = _ApiInteractionComments();
        addTearDown(api.close);
        var writes = 0;
        await tester.pumpWidget(
          TestLanguageApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Comments(
                  postId: 'post',
                  ownerCid: _cidInteractionComments,
                  api: api,
                  sessionProvider: _SessionsInteractionComments(),
                  cacheWriter:
                      (
                        cid,
                        post,
                        nextPage,
                        nextPending, {
                        required isCurrent,
                      }) async {
                        writes++;
                        throw StateError('普通恢复不得写入');
                      },
                ),
              ),
            ),
          ),
        );
        await _drain(
          tester,
          () => find.text('评论暂时不可用，请刷新重试').evaluate().isNotEmpty,
        );
        expect(
          tester
              .widget<FilledButton>(find.byKey(const ValueKey('comment-send')))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextField>(find.byKey(const ValueKey('comment-input')))
              .readOnly,
          true,
        );
        expect(find.text('放弃本机待发'), findsNothing);
        expect(api.operations, isEmpty);
        expect(api.reads, 0);
        expect(writes, 0);
        final newPending = jsonEncode({
          'op_id': '22' * 16,
          'reply_text': '新待发',
          'reply_to': null,
        });
        await tester.runAsync(
          () => SocialIsar.instance.writeTxn((db) async {
            final saved = (await db
                .collection<social_store.Reply>()
                .getByCidNumberPostId(_cidInteractionComments, 'post'))!;
            expect(saved.pageData, page);
            expect(saved.pendingData, pending);
            saved
              ..pageData = jsonEncode({
                'items': [_comment(replyText: '新评论')],
                'next_cursor': null,
              })
              ..pendingData = newPending;
            await db.collection<social_store.Reply>().put(saved);
          }),
        );
        await tester.tap(find.byTooltip('刷新评论'));
        await _drain(
          tester,
          () =>
              find.text('新待发').evaluate().isNotEmpty &&
              tester
                      .widget<FilledButton>(
                        find.byKey(const ValueKey('comment-send')),
                      )
                      .onPressed !=
                  null,
        );
        expect(find.text('新评论'), findsOneWidget);
        expect(api.operations, isEmpty);
        expect(api.reads, 0);
        expect(writes, 0);
        await tester.runAsync(() async {
          final saved = (await SocialIsar.instance.read(
            (db) => db.collection<social_store.Reply>().getByCidNumberPostId(
              _cidInteractionComments,
              'post',
            ),
          ))!;
          expect(saved.pendingData, newPending);
        });
      });
    });
  }
  testWidgets('已有评论缓存先展示，进入不重新请求全部评论', (tester) async {
    await _check(tester, () async {
      await tester.runAsync(() async {
        await SocialIsar.instance.writeTxn((db) async {
          await db.collection<social_store.Reply>().put(
            social_store.Reply()
              ..cidNumber = _cidInteractionComments
              ..postId = 'post'
              ..pageData = jsonEncode({
                'items': [_comment()],
                'next_cursor': null,
              }),
          );
        });
      });
      final api = _ApiInteractionComments();
      addTearDown(api.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => find.text('评论').evaluate().length > 1);
      expect(api.reads, 0);
    });
  });
  testWidgets('游标补页、回复关联和本人删除都走当前实现，不重拉整页', (tester) async {
    await _check(tester, () async {
      final api = _ApiInteractionComments()
        ..firstPage = {
          'is_ok': true,
          'items': [
            _comment(id: 'parent', createdAt: 2000000, replyText: '待回复'),
          ],
          'next_cursor': 'opaque-2',
        }
        ..nextPage = {
          'is_ok': true,
          'items': [
            _comment(
              id: 'older',
              createdAt: 1000000,
              replyText: '较早评论',
              author: 'other',
            ),
          ],
          'next_cursor': null,
        };
      addTearDown(api.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(
        tester,
        () =>
            find.text('待回复').evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      await tester.tap(find.text('更早评论'));
      await _drain(
        tester,
        () =>
            find.text('较早评论').evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(api.cursors, [null, 'opaque-2']);
      final parent = find.ancestor(
        of: find.text('待回复'),
        matching: find.byType(ListTile),
      );
      await tester.ensureVisible(parent);
      await tester.tap(
        find.descendant(
          of: parent,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('回复'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('comment-input')),
        '新回复',
      );
      tester.testTextInput.hide();
      await tester.ensureVisible(find.byKey(const ValueKey('comment-send')));
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(
        tester,
        () =>
            api.replies.isNotEmpty &&
            find
                .ancestor(of: find.text('新回复'), matching: find.byType(ListTile))
                .evaluate()
                .isNotEmpty &&
            find.text('发送').evaluate().isNotEmpty,
      );
      expect(api.replies, ['parent']);
      final own = find.ancestor(
        of: find.text('新回复'),
        matching: find.byType(ListTile),
      );
      await tester.ensureVisible(own);
      await tester.tap(
        find.descendant(
          of: own,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await _drain(tester, () => find.text('评论已删除').evaluate().isNotEmpty);
      expect(api.deleted, ['comment']);
      expect(api.reads, 2);
    });
  });
  testWidgets('通知目标只请求一次准确评论页', (tester) async {
    await _check(tester, () async {
      final api = _ApiInteractionComments()
        ..firstPage = {
          'is_ok': true,
          'items': [_comment(id: 'far', replyText: '目标回复')],
          'next_cursor': null,
        };
      addTearDown(api.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                initialCommentId: 'far',
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => find.text('目标回复').evaluate().isNotEmpty);
      expect(api.reads, 1);
      expect(api.targets, ['far']);
    });
  });
  testWidgets('评论加载期间的新事件在旧请求结束后合并补取，同版本计数不吞事件', (tester) async {
    await _check(tester, () async {
      final first = Completer<Map<String, dynamic>>(),
          api = _ApiInteractionComments();
      addTearDown(api.close);
      api.onRead = (n) async => n == 1
          ? await first.future
          : {
              'is_ok': true,
              'items': [_comment(replyText: '新通知评论')],
              'next_cursor': null,
            };
      Notify.instance.configure(
        api: api,
        sessions: _SessionsInteractionComments(),
        user: _UserInteractionComments(),
      );
      await _complete(tester, () => Notify.instance.accept(_notice(5)));
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => api.reads == 1);
      final event = {
        'state': {..._notice(5), 'through': 8, 'interaction_sequence': 8},
        'post_id': 'another-post',
        'comment_id': 'comment',
      };
      await _complete(tester, () => Notify.instance.receive(event));
      await _complete(
        tester,
        () => Notify.instance.receive({
          ...event,
          'state': {..._notice(5), 'through': 9, 'interaction_sequence': 9},
        }),
      );
      first.complete({'is_ok': true, 'items': <Object>[], 'next_cursor': null});
      await _drain(
        tester,
        () =>
            api.reads == 2 &&
            find.text('新通知评论').evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(api.reads, 2);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await _complete(
        tester,
        () => Notify.instance.receive({
          ...event,
          'state': {..._notice(5), 'through': 10, 'interaction_sequence': 10},
        }),
      );
      await tester.pump();
      expect(api.reads, 2);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await _drain(
        tester,
        () =>
            api.reads == 3 &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      final navigator = Navigator.of(tester.element(find.byType(Comments)));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('遮挡页面'))),
        ),
      );
      await tester.pumpAndSettle();
      await _complete(
        tester,
        () => Notify.instance.receive({
          ...event,
          'state': {..._notice(5), 'through': 11, 'interaction_sequence': 11},
        }),
      );
      await tester.pump();
      expect(api.reads, 3);
      navigator.pop();
      // 返回时会立即补取；先完成路由动画，再驱动真实Isar异步回调。 / It will be replenished immediately when returning; complete the routing animation first, and then drive the real Isar asynchronous callback.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _drain(
        tester,
        () =>
            api.reads == 4 &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
    });
  });
  testWidgets('永久失败可放弃本机待发，不自动更换操作ID重发', (tester) async {
    await _check(tester, () async {
      final api = _ApiInteractionComments()..failSend = true;
      addTearDown(api.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => find.text('暂无评论').evaluate().isNotEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('comment-input')),
        '保留原文',
      );
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(
        tester,
        () =>
            find.text('放弃本机待发').evaluate().isNotEmpty &&
            find.text('重试发送').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('放弃本机待发'));
      await _drain(
        tester,
        () =>
            find.text('放弃本机待发').evaluate().isEmpty &&
            find.text('发送').evaluate().isNotEmpty &&
            find.text('保存中').evaluate().isEmpty,
      );
      expect(api.operations.length, 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comment-input')))
            .readOnly,
        false,
      );
    });
  });
  testWidgets('旧详情切换身份后隐藏原草稿并停止发送，不将其归给新CID', (tester) async {
    await _check(tester, () async {
      final api = _ApiInteractionComments()..failSend = true;
      final user = _UserInteractionComments();
      addTearDown(api.close);
      Notify.instance.configure(
        api: api,
        sessions: _SessionsInteractionComments(),
        user: user,
      );
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => find.text('暂无评论').evaluate().isNotEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('comment-input')),
        '原账号私有待发',
      );
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(tester, () => find.text('重试发送').evaluate().isNotEmpty);
      user.cid = 'CN220-CTZN2-100000098-2026';
      Notify.instance.invalidate();
      await _drain(
        tester,
        () => find.text('评论身份已变化，请重新打开详情').evaluate().isNotEmpty,
      );
      expect(find.text('原账号私有待发'), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comment-input')))
            .readOnly,
        isTrue,
      );
      expect(api.operations.length, 1);
      final saved = await tester.runAsync(
        () => SocialIsar.instance.read(
          (db) => db.collection<social_store.Reply>().getByCidNumberPostId(
            _cidInteractionComments,
            'post',
          ),
        ),
      );
      expect(saved?.pendingData, contains('原账号私有待发'));
      final foreign = await tester.runAsync(
        () => SocialIsar.instance.read(
          (db) => db.collection<social_store.Reply>().getByCidNumberPostId(
            user.cid,
            'post',
          ),
        ),
      );
      expect(foreign, isNull);
    });
  });
  testWidgets('本机缓存恢复在途切换身份也终止旧详情，不停留在加载态', (tester) async {
    await _check(tester, () async {
      final user = _UserInteractionComments(),
          api = _ApiInteractionComments(),
          release = Completer<void>();
      addTearDown(api.close);
      Notify.instance.configure(
        api: api,
        sessions: _SessionsInteractionComments(),
        user: user,
      );
      var restored = false, held = false, released = false;
      unawaited(Notify.instance.restore().then((_) => restored = true));
      await _drain(tester, () => restored);
      await tester.runAsync(() => SocialIsar.instance.read((_) async => null));
      unawaited(
        SocialIsar.instance
            .read<void>((_) async {
              held = true;
              await release.future;
            })
            .then((_) => released = true),
      );
      await _drain(tester, () => held);
      try {
        await tester.pumpWidget(
          TestLanguageApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Comments(
                  postId: 'post',
                  ownerCid: _cidInteractionComments,
                  api: api,
                  sessionProvider: _SessionsInteractionComments(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        user.cid = 'CN220-CTZN2-100000098-2026';
        Notify.instance.invalidate();
        await _drain(
          tester,
          () => find.text('评论身份已变化，请重新打开详情').evaluate().isNotEmpty,
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(api.reads, 0);
      } finally {
        release.complete();
        await _drain(tester, () => released);
      }
    });
  });
  for (final remove in [false, true]) {
    testWidgets('旧刷新不能覆盖已完成${remove ? '删除' : '发送'}，只补取一次', (tester) async {
      await _check(tester, () async {
        final api = _ApiInteractionComments(),
            stale = Completer<Map<String, dynamic>>();
        addTearDown(api.close);
        Map<String, dynamic> page(bool changed) => {
          'is_ok': true,
          'items': remove
              ? [
                  _comment(
                    replyText: changed ? '' : '旧正文',
                    state: changed ? 'deleted' : 'active',
                  ),
                ]
              : changed
              ? [_comment(replyText: '新发送')]
              : <Object>[],
          'next_cursor': null,
        };
        api.onRead = (n) async => n == 2 ? await stale.future : page(n > 2);
        await tester.pumpWidget(
          TestLanguageApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Comments(
                  postId: 'post',
                  ownerCid: _cidInteractionComments,
                  api: api,
                  sessionProvider: _SessionsInteractionComments(),
                ),
              ),
            ),
          ),
        );
        await _drain(
          tester,
          () =>
              api.reads == 1 &&
              find.byType(LinearProgressIndicator).evaluate().isEmpty,
        );
        await tester.tap(find.byTooltip('刷新评论'));
        await _drain(tester, () => api.reads == 2);
        if (remove) {
          await tester.tap(find.byType(PopupMenuButton<String>).first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.text('删除'));
          await _drain(tester, () => find.text('评论已删除').evaluate().isNotEmpty);
        } else {
          await tester.enterText(
            find.byKey(const ValueKey('comment-input')),
            '新发送',
          );
          await tester.tap(find.byKey(const ValueKey('comment-send')));
          await _drain(
            tester,
            () =>
                find.text('发送').evaluate().isNotEmpty &&
                api.operations.length == 1,
          );
        }
        stale.complete(page(false));
        await _drain(
          tester,
          () =>
              api.reads == 3 &&
              find.byType(LinearProgressIndicator).evaluate().isEmpty,
        );
        expect(find.text(remove ? '评论已删除' : '新发送'), findsOneWidget);
        expect(find.text('旧正文'), findsNothing);
        expect(api.reads, 3);
      });
    });
  }
  testWidgets('服务端已提交但本机完成保存失败仍保留原操作ID和正文', (tester) async {
    await _check(tester, () async {
      final api = _ApiInteractionComments();
      addTearDown(api.close);
      var fail = true;
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
                cacheWriter:
                    (cid, post, page, pending, {required isCurrent}) async {
                      if (fail &&
                          pending == null &&
                          api.operations.isNotEmpty) {
                        throw StateError('synthetic completion write failure');
                      }
                      await SocialIsar.instance.writeTxn((db) async {
                        if (!isCurrent()) return;
                        final row =
                            await db
                                .collection<social_store.Reply>()
                                .getByCidNumberPostId(cid, post) ??
                            social_store.Reply();
                        row
                          ..cidNumber = cid
                          ..postId = post
                          ..pageData = page
                          ..pendingData = pending;
                        await db.collection<social_store.Reply>().put(row);
                      });
                    },
              ),
            ),
          ),
        ),
      );
      await _drain(tester, () => find.text('暂无评论').evaluate().isNotEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('comment-input')),
        '原操作正文',
      );
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(tester, () => find.text('重试发送').evaluate().isNotEmpty);
      expect(api.operations.length, 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comment-input')))
            .controller!
            .text,
        '原操作正文',
      );
      final saved = await tester.runAsync(
        () => SocialIsar.instance.read(
          (db) => db.collection<social_store.Reply>().getByCidNumberPostId(
            _cidInteractionComments,
            'post',
          ),
        ),
      );
      expect(saved?.pendingData, contains(api.operations.single));
      fail = false;
      await tester.tap(find.byKey(const ValueKey('comment-send')));
      await _drain(tester, () => find.text('发送').evaluate().isNotEmpty);
      expect(api.operations.length, 2);
      expect(api.operations.toSet().length, 1);
      final completed = await tester.runAsync(
        () => SocialIsar.instance.read(
          (db) => db.collection<social_store.Reply>().getByCidNumberPostId(
            _cidInteractionComments,
            'post',
          ),
        ),
      );
      expect(completed?.pendingData, isNull);
    });
  });
  testWidgets('首次身份恢复暂时失败后刷新会重新恢复并启用原评论入口', (tester) async {
    await _check(tester, () async {
      final user = _UserInteractionComments()..fail = true,
          api = _ApiInteractionComments();
      addTearDown(api.close);
      Notify.instance.configure(
        api: api,
        sessions: _SessionsInteractionComments(),
        user: user,
      );
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Comments(
                postId: 'post',
                ownerCid: _cidInteractionComments,
                api: api,
                sessionProvider: _SessionsInteractionComments(),
              ),
            ),
          ),
        ),
      );
      await _drain(
        tester,
        () => find.text('评论暂时不可用，请刷新重试').evaluate().isNotEmpty,
      );
      expect(api.reads, 0);
      user.fail = false;
      await tester.tap(find.byTooltip('刷新评论'));
      await _drain(tester, () => find.text('暂无评论').evaluate().isNotEmpty);
      expect(api.reads, 1);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('comment-input')))
            .readOnly,
        isFalse,
      );
    });
  });
}

void main() {
  group('feed interactions', _registerFeedInteractions);
  group('feed notifications', _registerFeedNotifications);
  group('interaction comments', _registerInteractionComments);
}
