// 验证三类本地搜索、空查询及CID切换的迟到结果隔离。 / Verify the late result isolation of three types of local search, empty query and CID switching.

import 'dart:async';

import 'package:chat/chat.dart';
import 'package:citizen_user/contacts/service.dart'
    show UserContact, UserContactService;
import 'package:citizen_user/context.dart' show DirectChatOpener;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/language.dart';

// 验证三类本地搜索、空查询及CID切换的迟到结果隔离。 / Verify the late result isolation of three types of local search, empty query and CID switching.

/// 聊天搜索页验证：一个输入框、三段结果（会话 / 联系人 / 聊天记录）。 / Chat search page verification: one input box, three results (session / contact / chat record).
///
/// 输入框 autofocus 会让光标动画长驻，`pumpAndSettle` 必超时， / The input box autofocus will make the cursor animation stay for a long time, and `pumpAndSettle` must time out,
/// 因此全程用固定次数 `pump` 推进异步链。 / Therefore, the asynchronous chain is promoted with a fixed number of 'pump' throughout the whole process.
const _accountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _ownerUserId = 'CN220-CTZN2-100000001-2026';
const _peerUserId = 'CN220-CTZN2-100000002-2026';

final _dmPreview = ChatConversationPreview(
  conversationId: 'dm:me:peer',
  title: '张三',
  peerUserId: _peerUserId,
  lastMessage: '明天见',
  lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(20),
  unreadCount: 0,
);

final _groupPreview = ChatConversationPreview(
  conversationId: 'grp:me:1',
  title: '张家村议事群',
  peerUserId: '',
  lastMessage: '资料已上传',
  lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(10),
  unreadCount: 0,
  conversationKind: 'group',
);

const _contact = UserContact(
  cidNumber: _peerUserId,
  contactRemark: '张三',
  changeVersion: 2,
);

final _message = ChatStoredMessage(
  messageId: 'env-1',
  conversationId: 'dm:me:peer',
  direction: 'incoming',
  senderUserId: _peerUserId,
  recipientUserId: _ownerUserId,
  messageKind: ChatMessageKind.text,
  deliveryState: ChatMessageDeliveryState.sent,
  createdAtMillis: 30,
  plaintext: ChatPayloadCodec.encode(ChatContent.text('张三说的那份材料')),
);

class _FakeChatStore extends ChatStore {
  _FakeChatStore({
    this.conversations = const <ChatConversationPreview>[],
    this.messages = const <ChatStoredMessage>[],
  });

  final List<ChatConversationPreview> conversations;
  final List<ChatStoredMessage> messages;

  /// 记录每次真正落到 store 的关键词，用于断言空关键词不触发检索。 / Record the keywords that really fall into the store every time, and use the empty keywords for assertions do not trigger the search.
  final List<String> searchedKeywords = <String>[];

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) async => conversations;

  @override
  Future<List<ChatStoredMessage>> searchMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String keyword,
    int limit = 50,
  }) async {
    searchedKeywords.add(keyword);
    final needle = keyword.toLowerCase();
    return messages
        .where((item) {
          try {
            return ChatPayloadCodec.decode(
              item.plaintext ?? '',
            ).summary.toLowerCase().contains(needle);
          } on FormatException {
            return false;
          }
        })
        .toList(growable: false);
  }
}

class _PendingSearchStore extends _FakeChatStore {
  final Completer<List<ChatConversationPreview>> completer =
      Completer<List<ChatConversationPreview>>();

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) => completer.future;
}

class _FakeContacts implements UserContactService {
  _FakeContacts(this.contacts);

  final List<UserContact> contacts;

  @override
  Future<List<UserContact>> getContacts() async => contacts;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_FakeChatStore> pumpPage(
    WidgetTester tester, {
    List<ChatConversationPreview> conversations =
        const <ChatConversationPreview>[],
    List<ChatStoredMessage> messages = const <ChatStoredMessage>[],
    List<UserContact> contacts = const <UserContact>[],
    DirectChatOpener? directChatOpener,
    GroupChatOpener? groupChatOpener,
  }) async {
    final store = _FakeChatStore(
      conversations: conversations,
      messages: messages,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatSearchPage(
          store: store,
          contactService: _FakeContacts(contacts),
          cidNumber: _ownerUserId,
          accountId: _accountId,
          directChatOpener: directChatOpener,
          groupChatOpener: groupChatOpener,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return store;
  }

  Future<void> search(WidgetTester tester, String keyword) async {
    await tester.enterText(
      find.byKey(const ValueKey('chat-search-input')),
      keyword,
    );
    await tester.pump();
    await tester.pump();
  }

  Widget scoped(_ScopedSearchStore store, String cid) => TestLanguageApp(
    home: ChatSearchPage(
      key: const ValueKey('search-scope'),
      cidNumber: cid,
      accountId: cid == _ownerUserId ? _accountId : '0x${'44' * 32}',
      store: store,
      contactService: _FakeContacts(const []),
    ),
  );
  const other = 'CN220-CTZN2-100000009-2026';
  testWidgets('切CID后旧会话读取不能进入新搜索页', (tester) async {
    final held = Completer<List<ChatConversationPreview>>(),
        store = _ScopedSearchStore();
    store.onRead = (cid) => cid == _ownerUserId
        ? held.future
        : Future.value([
            ChatConversationPreview(
              conversationId: 'new-conversation',
              title: '新身份会话',
              peerUserId: _peerUserId,
              lastMessage: '',
              lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
              unreadCount: 0,
            ),
          ]);
    await tester.pumpWidget(scoped(store, _ownerUserId));
    await tester.pump();
    await tester.pumpWidget(scoped(store, other));
    await tester.pump();
    await tester.pump();
    await search(tester, '新身份');
    expect(find.text('新身份会话'), findsOneWidget);
    held.complete([_dmPreview]);
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份会话'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('切CID后旧消息命中不能覆盖新CID搜索结果', (tester) async {
    final held = Completer<List<ChatStoredMessage>>(),
        store = _ScopedSearchStore();
    store.onRead = (_) async => [];
    store.onSearch = (cid) => cid == _ownerUserId
        ? held.future
        : Future.value([
            ChatStoredMessage(
              messageId: 'new-message',
              conversationId: 'new-conversation',
              direction: 'incoming',
              senderUserId: _peerUserId,
              recipientUserId: other,
              messageKind: ChatMessageKind.text,
              deliveryState: ChatMessageDeliveryState.receivedByDevice,
              createdAtMillis: 1,
              plaintext: ChatPayloadCodec.encode(ChatContent.text('新身份命中')),
            ),
          ]);
    await tester.pumpWidget(scoped(store, _ownerUserId));
    await tester.pump();
    await tester.pump();
    await search(tester, '身份');
    await tester.pumpWidget(scoped(store, other));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份命中'), findsOneWidget);
    held.complete([_message]);
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份命中'), findsOneWidget);
    expect(find.text('张三说的那份材料'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('本地搜索数据未返回时直接显示输入框与提示', (tester) async {
    final store = _PendingSearchStore();
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatSearchPage(
          store: store,
          contactService: _FakeContacts(const <UserContact>[]),
          cidNumber: _ownerUserId,
          accountId: _accountId,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('搜索'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-search-input')), findsOneWidget);
    expect(find.text('输入关键词，搜索会话、联系人与聊天记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-search-progress')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    store.completer.complete(const <ChatConversationPreview>[]);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('chat-search-progress')), findsNothing);
  });

  testWidgets('空关键词只显示提示且不触发聊天记录检索', (tester) async {
    final store = await pumpPage(
      tester,
      conversations: [_dmPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    expect(find.text('输入关键词，搜索会话、联系人与聊天记录'), findsOneWidget);
    expect(find.text('会话'), findsNothing);
    expect(store.searchedKeywords, isEmpty);
  });

  testWidgets('一个关键词分三段命中会话、联系人与聊天记录', (tester) async {
    await pumpPage(
      tester,
      conversations: [_dmPreview, _groupPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    await search(tester, '张');

    expect(find.text('会话'), findsOneWidget);
    expect(find.text('联系人'), findsOneWidget);
    expect(find.text('聊天记录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('search-conversation-dm:me:peer')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-conversation-grp:me:1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-contact-$_peerUserId')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('search-message-env-1')), findsOneWidget);
    expect(find.text('张三说的那份材料'), findsOneWidget);
  });

  testWidgets('搜索大小写不敏感', (tester) async {
    await pumpPage(
      tester,
      conversations: [
        _dmPreview,
        ChatConversationPreview(
          conversationId: 'dm:me:bob',
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hello',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(5),
          unreadCount: 0,
        ),
      ],
    );

    await search(tester, 'bob');

    expect(
      find.byKey(const ValueKey('search-conversation-dm:me:bob')),
      findsOneWidget,
    );
  });

  testWidgets('点单聊会话走统一私聊收口，点群聊会话走群聊收口', (tester) async {
    String? openedPeer;
    String? openedGroupId;
    await pumpPage(
      tester,
      conversations: [_dmPreview, _groupPreview],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
      },
      groupChatOpener: (context, {required groupId, required title}) async {
        openedGroupId = groupId;
      },
    );

    await search(tester, '张');

    await tester.tap(
      find.byKey(const ValueKey('search-conversation-dm:me:peer')),
    );
    await tester.pump();
    expect(openedPeer, _peerUserId);

    await tester.tap(
      find.byKey(const ValueKey('search-conversation-grp:me:1')),
    );
    await tester.pump();
    expect(openedGroupId, 'grp:me:1');
  });

  testWidgets('点联系人结果打开与其的一对一聊天', (tester) async {
    String? openedPeer;
    String? openedTitle;
    await pumpPage(
      tester,
      contacts: const [_contact],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
        openedTitle = title;
      },
    );

    await search(tester, '张');
    await tester.tap(find.byKey(const ValueKey('search-contact-$_peerUserId')));
    await tester.pump();

    expect(openedPeer, _peerUserId);
    expect(openedTitle, '张三');
  });

  testWidgets('点聊天记录结果打开消息所在会话', (tester) async {
    String? openedPeer;
    await pumpPage(
      tester,
      conversations: [_dmPreview],
      messages: [_message],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
      },
    );

    await search(tester, '材料');
    await tester.tap(find.byKey(const ValueKey('search-message-env-1')));
    await tester.pump();

    expect(openedPeer, _peerUserId);
  });

  testWidgets('三段都没命中时显示空态', (tester) async {
    await pumpPage(
      tester,
      conversations: [_dmPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    await search(tester, 'zzz不存在');

    expect(find.text('没有找到相关内容'), findsOneWidget);
    expect(find.text('会话'), findsNothing);
  });
}

class _ScopedSearchStore extends _FakeChatStore {
  Future<List<ChatConversationPreview>> Function(String)? onRead;
  Future<List<ChatStoredMessage>> Function(String)? onSearch;
  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) => onRead!(ownerUserId);
  @override
  Future<List<ChatStoredMessage>> searchMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String keyword,
    int limit = 50,
  }) => onSearch?.call(ownerUserId) ?? Future.value([]);
}
