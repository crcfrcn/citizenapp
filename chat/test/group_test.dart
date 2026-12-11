import 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;
import 'package:citizen_system/auth.dart' show ChatDevice;
import 'package:citizen_chat/frame.dart'
    show EncryptedMessage, EncryptedMessageDeliveryView, SubmitCommit;
import 'dart:async';
import 'dart:convert';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_system/session.dart' show SquareSessionStatus;
import 'package:citizen_system/sdk.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import 'package:citizen_user/user.dart'
    show ContactSyncPhase, ContactSyncState, UserContact, UserContactService;
import 'package:citizen_user/user.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证群控制严格编解码，区分用户文本及非法或未知操作。 / Verify group control strict coding and decoding to distinguish between user text and illegal or unknown operations.

void _registerControl() {
  test('rename 编解码保真', () {
    final encoded = GroupControlCodec.encode(GroupControl.rename('我的群'));
    expect(jsonDecode(encoded), <String, dynamic>{
      'op': 'rename',
      'name': '我的群',
    });
    final decoded = GroupControlCodec.tryDecode(encoded);
    expect(decoded, isNotNull);
    expect(decoded!.op, GroupControlOp.rename);
    expect(decoded.groupName, '我的群');
  });

  test('leave_request 编解码', () {
    final decoded = GroupControlCodec.tryDecode(
      GroupControlCodec.encode(const GroupControl.leaveRequest()),
    );
    expect(decoded, isNotNull);
    expect(decoded!.op, GroupControlOp.leaveRequest);
    expect(decoded.groupName, isNull);
  });

  test('非 JSON 用户载荷不被误判为群控制', () {
    expect(GroupControlCodec.tryDecode('{"kind":"text","text":"hi"}'), isNull);
    expect(GroupControlCodec.tryDecode('CgsKCeWkp-WutuWlvQ'), isNull);
    expect(GroupControlCodec.tryDecode('随便一句话'), isNull);
  });

  test('JSON 控制载荷坏数据和未知 op 失败关闭', () {
    for (final raw in const <String>[
      '{"op":"unknown"}',
      '{"op":"leave_request","extra":true}',
      '{"op":"rename","name":""}',
    ]) {
      expect(
        () => GroupControlCodec.tryDecode(raw),
        throwsA(isA<FormatException>()),
        reason: raw,
      );
    }
  });
}

// 验证群密文扇出、成员上限、管理员权限和epoch顺序。 / Verify the group ciphertext fanout, member limit, administrator permissions and epoch order.

void _registerPrimitives() {
  group('GroupMessageFanout', () {
    test('one ciphertext fans out to stable recipient messages', () {
      const wire = MlsWireMessage(
        wireBytes: [1, 2, 3, 4],
        conversationId: 'group:owner:n1',
        messageKind: MlsMessageKind.application,
      );
      final messages = GroupMessageFanout.fanOut(
        wire: wire,
        recipients: const [
          MlsMemberIdentity(userId: 'user-d', deviceId: 'device-d'),
          MlsMemberIdentity(userId: 'user-c', deviceId: 'device-c'),
          MlsMemberIdentity(userId: 'user-e', deviceId: 'device-e'),
        ],
        senderUserId: 'user-a',
        senderDeviceId: 'device-a',
        createdAtMillis: 1000,
      );

      expect(messages.length, 3);
      expect(messages.map((message) => message.recipientUserId).toList(), [
        'user-d',
        'user-c',
        'user-e',
      ]);
      for (final message in messages) {
        expect(message.openmlsCiphertext, const [1, 2, 3, 4]);
        expect(message.senderUserId, 'user-a');
        expect(message.conversationId, 'group:owner:n1');
      }
      expect(messages.map((message) => message.messageId).toSet().length, 3);

      final retried = GroupMessageFanout.fanOut(
        wire: wire,
        recipients: const [
          MlsMemberIdentity(userId: 'user-d', deviceId: 'device-d'),
          MlsMemberIdentity(userId: 'user-c', deviceId: 'device-c'),
          MlsMemberIdentity(userId: 'user-e', deviceId: 'device-e'),
        ],
        senderUserId: 'user-a',
        senderDeviceId: 'device-a',
        createdAtMillis: 1000,
      );
      expect(
        retried.map((message) => message.messageId),
        messages.map((message) => message.messageId),
      );
    });

    test('an empty recipient set produces no messages', () {
      const wire = MlsWireMessage(
        wireBytes: [9],
        conversationId: 'group:owner:n1',
        messageKind: MlsMessageKind.application,
      );
      expect(
        GroupMessageFanout.fanOut(
          wire: wire,
          recipients: const <MlsMemberIdentity>[],
          senderUserId: 'user-a',
          senderDeviceId: 'device-a',
          createdAtMillis: 1,
        ),
        isEmpty,
      );
    });
  });

  test('群附件入口保留相同用户其他设备、去重及失败边界', () {
    const wire = MlsWireMessage(
      wireBytes: [1, 2, 3],
      conversationId: 'grp:owner:fanout',
      messageKind: MlsMessageKind.application,
    );
    const recipients = [
      MlsMemberIdentity(userId: 'owner', deviceId: 'phone'),
      MlsMemberIdentity(userId: 'owner', deviceId: 'tablet'),
      MlsMemberIdentity(userId: 'peer', deviceId: 'phone'),
      MlsMemberIdentity(userId: 'peer', deviceId: 'phone'),
      MlsMemberIdentity(userId: '', deviceId: 'phone'),
      MlsMemberIdentity(userId: 'peer', deviceId: ''),
    ];
    final messages = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: 'owner',
      senderDeviceId: 'phone',
      createdAtMillis: 10,
    );
    expect(messages.map((m) => (m.recipientUserId, m.recipientDeviceId)), [
      ('owner', 'tablet'),
      ('peer', 'phone'),
    ]);
    expect(messages.map((m) => m.openmlsCiphertext), everyElement([1, 2, 3]));
    expect(messages.map((m) => m.messageId).toSet(), hasLength(2));
    final ordinary = GroupMessageFanout.fanOut(
      wire: wire,
      recipients: recipients,
      senderUserId: 'owner',
      senderDeviceId: 'phone',
      createdAtMillis: 10,
    );
    expect(
      messages.map((m) => m.writeToBuffer()),
      ordinary.map((m) => m.writeToBuffer()),
    );
    expect(
      GroupMessageFanout.fanOut(
        wire: wire,
        recipients: const [],
        senderUserId: 'owner',
        senderDeviceId: 'phone',
        createdAtMillis: 10,
      ),
      isEmpty,
    );
    expect(
      () => GroupMessageFanout.fanOut(
        wire: wire,
        recipients: recipients,
        senderUserId: '',
        senderDeviceId: 'phone',
        createdAtMillis: 10,
      ),
      throwsArgumentError,
    );
  });

  group('GroupMembership', () {
    test('enforces the group member limit', () {
      expect(
        () =>
            GroupMembership.ensureCanCreate(inviteeCount: kMaxGroupMembers - 1),
        returnsNormally,
      );
      expect(
        () => GroupMembership.ensureCanCreate(inviteeCount: kMaxGroupMembers),
        throwsA(isA<GroupMembershipException>()),
      );
      expect(
        () => GroupMembership.ensureCanAdd(
          currentCount: kMaxGroupMembers - 1,
          addingCount: 1,
        ),
        returnsNormally,
      );
      expect(
        () => GroupMembership.ensureCanAdd(
          currentCount: kMaxGroupMembers,
          addingCount: 1,
        ),
        throwsA(isA<GroupMembershipException>()),
      );
    });

    test('allows only an administrator to change membership', () {
      expect(
        () => GroupMembership.ensureAdmin(
          adminSet: const {'user-a'},
          actorUserId: 'user-a',
        ),
        returnsNormally,
      );
      expect(
        () => GroupMembership.ensureAdmin(
          adminSet: const {'user-a'},
          actorUserId: 'user-d',
        ),
        throwsA(isA<GroupMembershipException>()),
      );
    });
  });

  test('GroupEpochOrdering buffers and drains future commits', () async {
    const groupId = 'group:owner:n1';
    var current = 5;
    final buffer = <int, List<EncryptedMessage>>{};
    final processedEpochs = <int>[];

    MlsWireMessage commitWire(int messageEpoch) => MlsWireMessage(
      wireBytes: [messageEpoch],
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
    EncryptedMessage messageFor(int messageEpoch) =>
        commitWire(messageEpoch).toEncryptedMessage(
          messageId: 'e$messageEpoch',
          senderUserId: 'user-s',
          recipientUserId: 'user-r',
          senderDeviceId: 'device-s',
          recipientDeviceId: 'device-r',
          createdAtMillis: 0,
        );

    Future<GroupInbound> process(MlsWireMessage wire) async {
      final messageEpoch = wire.wireBytes.first;
      if (messageEpoch > current) {
        return GroupInbound(
          groupId: groupId,
          kind: GroupInboundKind.unknown,
          status: GroupProcessStatus.outOfOrder,
          messageEpoch: messageEpoch,
          groupEpoch: current,
          selfRemoved: false,
        );
      }
      if (messageEpoch < current) {
        return GroupInbound(
          groupId: groupId,
          kind: GroupInboundKind.unknown,
          status: GroupProcessStatus.stale,
          messageEpoch: messageEpoch,
          groupEpoch: current,
          selfRemoved: false,
        );
      }
      current = messageEpoch + 1;
      return GroupInbound(
        groupId: groupId,
        kind: GroupInboundKind.commit,
        status: GroupProcessStatus.applied,
        messageEpoch: messageEpoch,
        groupEpoch: current,
        selfRemoved: false,
        memberIdentities: const [],
      );
    }

    Future<void> put(String group, int epoch, EncryptedMessage message) async {
      (buffer[epoch] ??= <EncryptedMessage>[]).add(message);
    }

    Future<EncryptedMessage?> take(String group, int epoch) async {
      final list = buffer[epoch];
      if (list == null || list.isEmpty) return null;
      return list.removeAt(0);
    }

    final first = await GroupEpochOrdering.processOrdered(
      wire: commitWire(6),
      message: messageFor(6),
      process: process,
      bufferPut: put,
      bufferTake: take,
      wireFromMessage: mlsWireMessageFromEncryptedMessage,
      onProcessed: (message, result) async {
        if (result.isApplied) processedEpochs.add(result.messageEpoch);
      },
    );
    expect(first.status, GroupProcessStatus.outOfOrder);
    expect(current, 5);

    final second = await GroupEpochOrdering.processOrdered(
      wire: commitWire(5),
      message: messageFor(5),
      process: process,
      bufferPut: put,
      bufferTake: take,
      wireFromMessage: mlsWireMessageFromEncryptedMessage,
      onProcessed: (message, result) async {
        if (result.isApplied) processedEpochs.add(result.messageEpoch);
      },
    );
    expect(second.status, GroupProcessStatus.applied);
    expect(current, 7);
    expect(processedEpochs, <int>[5, 6]);
    expect(buffer.values.every((items) => items.isEmpty), isTrue);
  });

  test('群消息单密文扇出且同一重试产生同一消息 ID', () {
    const wire = MlsWireMessage(
      wireBytes: <int>[1, 2, 3],
      conversationId: 'group-a',
      messageKind: MlsMessageKind.application,
    );
    List<EncryptedMessage> run() => GroupMessageFanout.fanOut(
      wire: wire,
      recipients: const <MlsMemberIdentity>[
        MlsMemberIdentity(userId: 'user-b', deviceId: 'device-b'),
        MlsMemberIdentity(userId: 'user-c', deviceId: 'device-c'),
        MlsMemberIdentity(userId: 'user-b', deviceId: 'device-b'),
      ],
      senderUserId: 'user-a',
      senderDeviceId: 'device-a',
      createdAtMillis: 100,
    );
    final first = run();
    final retried = run();
    expect(first.length, 2);
    expect(
      first.map((item) => item.openmlsCiphertext),
      everyElement(<int>[1, 2, 3]),
    );
    expect(
      retried.map((item) => item.messageId),
      first.map((item) => item.messageId),
    );
    expect(first[0].messageId, isNot(first[1].messageId));
  });
}

void _runGroupMembers() {
  group("group/control_test", _registerControl);
  group("group/primitives_test", _registerPrimitives);
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证联系人读取、单选私聊和多选建群及失败重试。 / Verify contact reading, single-choice private chat and multiple-choice group building and failed retry.

const _self = 'CN220-CTZN2-100000001-2026';
const _peer = 'CN220-CTZN2-100000002-2026';
const _other = 'CN220-CTZN2-100000003-2026';
final _account = '0x${'ab' * 32}';
const _contactChain = 'citizenchain-cn';
const _contactGenesis =
    '0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
const _contacts = [
  UserContact(
    cidNumber: _self,
    chainId: _contactChain,
    genesisHash: _contactGenesis,
    contactRemark: '自己',
    changeVersion: 1,
  ),
  UserContact(
    cidNumber: _peer,
    chainId: _contactChain,
    genesisHash: _contactGenesis,
    contactRemark: '联系人甲',
    changeVersion: 1,
  ),
  UserContact(
    cidNumber: _other,
    chainId: _contactChain,
    genesisHash: _contactGenesis,
    contactRemark: '联系人乙',
    changeVersion: 1,
  ),
];

class _Identity extends Fake implements CurrentUserContext {
  String cid = _self;
  String accountValue = _account;
  String genesis = _contactGenesis;
  int revision = 1;
  int failReads = 0;
  @override
  Future<CurrentUser?> resolve() async {
    if (failReads-- > 0) throw StateError('初次身份读取暂不可用');
    return CurrentUser(
      account: CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.hot,
        walletIndex: 0,
        accountIndex: 0,
        accountId: accountValue,
        cc58Address: 'synthetic',
        name: '测试账户',
        createdAtMillis: BigInt.zero,
        isDefault: true,
      ),
      binding: IdentityBinding(
        genesisHash: genesis,
        chainId: _contactChain,
        cidNumber: cid,
        accountId: accountValue,
        bindRev: revision,
      ),
    );
  }
}

class _Security extends Fake implements AccountSecurityService {
  _Security(this.revision);
  @override
  final ValueNotifier<int> revision;
}

class _Contacts extends Fake implements UserContactService {
  final completer = Completer<List<UserContact>>();
  int reads = 0;
  @override
  final syncState = ValueNotifier(
    const ContactSyncState(phase: ContactSyncPhase.idle),
  );
  @override
  Future<ContactSyncState> readSyncState() async => syncState.value;
  @override
  Future<List<UserContact>> getContacts() {
    reads++;
    return completer.future;
  }
}

class _Sessions extends Fake implements SquareSessionProvider {
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async => const SquareSessionResolution(SquareSessionStatus.noWallet);
}

class _Runtime extends Fake implements ChatRuntime {
  final calls = <({String name, List<String> users})>[];
  Completer<ChatGroup>? pending;
  bool fail = false;
  @override
  Future<ChatGroup> createGroup({
    required String name,
    List<String> inviteeUserIds = const [],
  }) async {
    calls.add((name: name, users: [...inviteeUserIds]));
    if (fail) throw StateError('测试建群失败');
    return pending == null ? _group(name) : pending!.future;
  }
}

ChatGroup _group(String name) => ChatGroup(
  groupId: 'grp:$_self:synthetic',
  name: name,
  creatorUserId: _self,
  epoch: 1,
  roster: const [GroupMember(userId: _self, role: GroupMemberRole.admin)],
);

// 真实Navigator接收选择结果，不替换页面内的联系人读取及人数分流。 / Real Navigator receives the selection results and does not replace the contact reading and number of people on the page.
Future<void> _open(
  WidgetTester tester,
  _Contacts contacts,
  _Runtime runtime,
  void Function(ChatCreateResult?) onResult, {
  _Identity? user,
  ValueNotifier<int>? revision,
}) async {
  final owner = user ?? _Identity();
  final notifier = revision ?? ValueNotifier(0);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 取消页后让真实Isar异步读取释放原lease，再执行测试框架的强制删库。 / After canceling the page, let the real Isar read asynchronously to release the original lease, and then perform the forced deletion of the library of the test framework.
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    if (revision == null) notifier.dispose();
  });
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<CurrentUserContext>.value(value: owner),
        Provider<AccountSecurityService>.value(value: _Security(notifier)),
        Provider<SquareSessionProvider>.value(value: _Sessions()),
      ],
      child: TestLanguageApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                onResult(
                  await Navigator.of(context).push<ChatCreateResult>(
                    MaterialPageRoute(
                      builder: (_) => ChatCreatePage(
                        contactService: contacts,
                        runtime: runtime,
                      ),
                    ),
                  ),
                );
              },
              child: const Text('打开选择页'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开选择页'));
  // 联系人可保持未返回；只推进路由动画，不等待持续的读取进度动画结束。 / Contacts can remain unreturned; only promote the routing animation and do not wait for the end of the continuous reading progress animation.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _select(WidgetTester tester, String name) async {
  // 原通讯录首帧等待真实本地资料缓存；让原生异步读取完成后再操作卡片。 / The first frame of the original address book waits for the real local data cache; let the native asynchronous reading be completed before operating the card.
  for (var i = 0; i < 30 && find.text('备注：$name').evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    find.text('备注：$name'),
    findsOneWidget,
    reason: '原通讯录关系及本地缓存读取后应显示联系人备注',
  );
  await tester.ensureVisible(find.text('备注：$name'));
  await tester.tap(find.text('备注：$name'));
  await tester.pumpAndSettle();
}

void _registerGroupCreatePage() {
  useIsolatedIsar();
  testWidgets('通讯录等待及空列表保持禁用，自己不列为联系人', (tester) async {
    final contacts = _Contacts();
    await _open(tester, contacts, _Runtime(), (_) {});
    expect(find.text('发起聊天'), findsOneWidget);
    expect(find.text('群名称（选填）'), findsNothing);
    expect(
      find.byKey(const ValueKey('contacts-local-load-progress')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确定'))
          .onPressed,
      isNull,
    );
    contacts.completer.complete([_contacts.first]);
    await tester.pumpAndSettle();
    expect(find.text('自己'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(contacts.reads, 1);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确定'))
          .onPressed,
      isNull,
    );
  });

  testWidgets('通讯录读取失败不可发起聊天', (tester) async {
    final contacts = _Contacts();
    final runtime = _Runtime();
    await _open(tester, contacts, runtime, (_) {});
    contacts.completer.completeError(StateError('测试通讯录不可用'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确定'))
          .onPressed,
      isNull,
    );
    expect(runtime.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单选不建群，返回正确私聊目标及备注', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime();
    ChatCreateResult? result;
    await _open(tester, contacts, runtime, (value) => result = value);
    await _select(tester, '联系人甲');
    expect(find.text('群名称（选填）'), findsNothing);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, (
      targetId: _peer,
      title: '联系人甲',
      isGroup: false,
      owner: (
        genesisHash: '0x${'cd' * 32}',
        cidNumber: _self,
        accountId: _account,
        bindRev: 1,
      ),
    ));
    expect(runtime.calls, isEmpty);
    expect(find.byType(ChatCreatePage), findsNothing);
  });

  for (final name in ['', '  自定群名  ']) {
    testWidgets('多选复用建群且群名选填：$name', (tester) async {
      final contacts = _Contacts()..completer.complete(_contacts);
      final runtime = _Runtime();
      ChatCreateResult? result;
      await _open(tester, contacts, runtime, (value) => result = value);
      await _select(tester, '联系人甲');
      await _select(tester, '联系人乙');
      await tester.enterText(find.widgetWithText(TextField, '群名称（选填）'), name);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(runtime.calls.single.users, [_peer, _other]);
      expect(
        runtime.calls.single.name,
        name.trim().isEmpty ? '群聊' : name.trim(),
      );
      expect(result, (
        targetId: 'grp:$_self:synthetic',
        title: runtime.calls.single.name,
        isGroup: true,
        owner: (
          genesisHash: '0x${'cd' * 32}',
          cidNumber: _self,
          accountId: _account,
          bindRev: 1,
        ),
      ));
      expect(contacts.reads, 1);
    });
  }

  testWidgets('多选退回单选隐藏群名，继续走私聊', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime();
    ChatCreateResult? result;
    await _open(tester, contacts, runtime, (value) => result = value);
    await _select(tester, '联系人甲');
    await _select(tester, '联系人乙');
    await tester.enterText(
      find.widgetWithText(TextField, '群名称（选填）'),
      '不能变成私聊标题',
    );
    await _select(tester, '联系人乙');
    expect(find.text('群名称（选填）'), findsNothing);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result!.isGroup, isFalse);
    expect(result!.title, '联系人甲');
    expect(runtime.calls, isEmpty);
  });

  testWidgets('建群失败保留选择，重试期间不重复创建', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime()..fail = true;
    ChatCreateResult? result;
    await _open(tester, contacts, runtime, (value) => result = value);
    await _select(tester, '联系人甲');
    await _select(tester, '联系人乙');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .every((w) => w.value == true),
      isTrue,
    );
    runtime
      ..fail = false
      ..pending = Completer<ChatGroup>();
    await tester.tap(find.text('确定'));
    await tester.pump();
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .every((w) => w.onChanged == null),
      isTrue,
    );
    expect(
      tester
          .widget<TextButton>(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byType(TextButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(runtime.calls.length, 2);
    runtime.pending!.complete(_group('群聊'));
    await tester.pumpAndSettle();
    expect(result!.isGroup, isTrue);
  });

  testWidgets('初次身份读取失败恢复后可继续，不永久禁用创建', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime(), user = _Identity()..failReads = 1;
    ChatCreateResult? result;
    await _open(
      tester,
      contacts,
      runtime,
      (value) => result = value,
      user: user,
    );
    await _select(tester, '联系人甲');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result!.targetId, _peer);
    expect(result!.owner.cidNumber, _self);
    expect(runtime.calls, isEmpty);
  });

  for (final field in ['cid', 'account', 'genesis', 'revision']) {
    testWidgets('提交前绑定$field变化不使用旧联系人创建', (tester) async {
      final contacts = _Contacts()..completer.complete(_contacts);
      final runtime = _Runtime(), user = _Identity();
      ChatCreateResult? result;
      await _open(
        tester,
        contacts,
        runtime,
        (value) => result = value,
        user: user,
      );
      await _select(tester, '联系人甲');
      switch (field) {
        case 'cid':
          user.cid = _other;
        case 'account':
          user.accountValue = '0x${'ef' * 32}';
        case 'genesis':
          user.genesis = '0x${'12' * 32}';
        case 'revision':
          user.revision++;
      }
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(runtime.calls, isEmpty);
      expect(find.byType(ChatCreatePage), findsNothing);
    });
  }
  testWidgets('建群期间身份广播同步失效，迟到群不在新身份打开', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime()..pending = Completer<ChatGroup>();
    final user = _Identity(), revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    ChatCreateResult? result;
    await _open(
      tester,
      contacts,
      runtime,
      (value) => result = value,
      user: user,
      revision: revision,
    );
    await _select(tester, '联系人甲');
    await _select(tester, '联系人乙');
    await tester.tap(find.text('确定'));
    await tester.pump();
    user.cid = _other;
    revision.value++;
    await tester.pumpAndSettle();
    runtime.pending!.complete(_group('旧身份的群'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(runtime.calls.length, 1);
    expect(find.byType(ChatCreatePage), findsNothing);
  });

  testWidgets('取消选择页后建群迟到不再导航', (tester) async {
    final contacts = _Contacts()..completer.complete(_contacts);
    final runtime = _Runtime()..pending = Completer<ChatGroup>();
    ChatCreateResult? result;
    await _open(tester, contacts, runtime, (value) => result = value);
    await _select(tester, '联系人甲');
    await _select(tester, '联系人乙');
    await tester.tap(find.text('确定'));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    runtime.pending!.complete(_group('群聊'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.text('打开选择页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

// 验证群资料加载、管理员操作及普通成员退群权限。 / Verify the loading of group data, administrator operation and the permission of ordinary members to leave the group.

/// 只覆写渲染所需的 readGroup(避免 Isar 真异步在 widget 测 fake-async 下不 settle)。 / Only overwrite the readGroup required for rendering (to avoid Isar true asynchronous not settle under widget test fake-async).
class _FakeStore extends ChatStore {
  _FakeStore(this._manageGroup);

  final ChatGroup _manageGroup;

  @override
  Future<ChatGroup?> readGroup(String ownerUserId, String groupId) async =>
      _manageGroup;
}

class _PendingStore extends ChatStore {
  final Completer<ChatGroup?> completer = Completer<ChatGroup?>();

  @override
  Future<ChatGroup?> readGroup(String ownerUserId, String groupId) =>
      completer.future;
}

ChatGroup _manageGroup() => const ChatGroup(
  groupId: 'grp:CN220-CTZN2-100000003-2026:n',
  name: '测试群',
  creatorUserId: 'CN220-CTZN2-100000003-2026',
  epoch: 1,
  roster: [
    GroupMember(
      userId: 'CN220-CTZN2-100000003-2026',
      role: GroupMemberRole.admin,
    ),
    GroupMember(userId: 'CN220-CTZN2-100000004-2026'),
  ],
);

Future<void> _pump(WidgetTester tester, String cidNumber) async {
  await tester.pumpWidget(
    TestLanguageApp(
      home: GroupManagePage(
        groupId: 'grp:CN220-CTZN2-100000003-2026:n',
        store: _FakeStore(_manageGroup()),
        cidNumber: cidNumber,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _registerGroupManagePage() {
  testWidgets('群信息未返回时直接显示管理页结构并禁用退出', (tester) async {
    final store = _PendingStore();
    await tester.pumpWidget(
      TestLanguageApp(
        home: GroupManagePage(
          groupId: 'grp:CN220-CTZN2-100000003-2026:n',
          store: store,
          cidNumber: 'CN220-CTZN2-100000003-2026',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('群聊'), findsOneWidget);
    expect(find.text('成员 -- / 1989'), findsOneWidget);
    expect(find.text('正在读取群聊信息'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('group-manage-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final leave = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '退出群聊'),
    );
    expect(leave.onPressed, isNull);

    store.completer.complete(_manageGroup());
    await tester.pumpAndSettle();
    expect(find.text('测试群'), findsOneWidget);
    expect(find.text('成员 2 / 1989'), findsOneWidget);
  });
  testWidgets('admin 可见 添加 / 移除 / 改群名', (tester) async {
    await _pump(tester, 'CN220-CTZN2-100000003-2026');
    expect(find.text('添加'), findsOneWidget);
    expect(
      find.byIcon(Icons.remove_circle_outline),
      findsWidgets,
    ); // 可移除 acctB / Removeable acctB
    expect(
      find.byIcon(Icons.edit_outlined),
      findsOneWidget,
    ); // 改群名 / Change the group name
    expect(find.text('退出群聊'), findsOneWidget);
  });

  testWidgets('非 admin 无 添加 / 移除 / 改群名,但可退群', (tester) async {
    await _pump(tester, 'CN220-CTZN2-100000004-2026');
    expect(find.text('添加'), findsNothing);
    expect(find.byIcon(Icons.remove_circle_outline), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(
      find.text('退出群聊'),
      findsOneWidget,
    ); // 退群任何人可 / Anyone can leave the group.
  });
}

void _runGroupPage() {
  group("group/group_create_page_test", _registerGroupCreatePage);
  group("group/group_manage_page_test", _registerGroupManagePage);
}

// 以模拟群密码学和真实Isar验证名册、投递和群控制权限。 / Use simulated group cryptography and real Isar to verify the roster, delivery and group control permissions.

// 以模拟群密码学和真实Isar验证名册、投递和群控制权限。 / Use simulated group cryptography and real Isar to verify the roster, delivery and group control permissions.

const _ownerUserId = 'CN220-CTZN2-100000001-2026';
const _accountA =
    '0x3333333333333333333333333333333333333333333333333333333333333333';
const _binding = ChatBinding(
  bindingScope:
      '0x4242424242424242424242424242424242424242424242424242424242424242',
  userId: _ownerUserId,
  bindingRevision: 1,
  accountId: _accountA,
);

Future<ChatBindingFenceToken> _bindingToken(ChatStore store) =>
    store.activateBindingFence(_binding);

/// 内存态 fake:模拟 MLS 群语义(roster + epoch),不做真加密。 / Memory state fake: simulate MLS group semantics (roster + epoch), do not do real encryption.
class _FakeGroupCrypto implements MlsGroupCrypto, MlsCommitControl {
  _FakeGroupCrypto({required this.userId, required this.localDeviceId});

  final String userId;
  final String localDeviceId;
  int processCalls = 0;
  final Map<String, List<String>> _roster = {};
  final Map<String, int> _epoch = {};
  final Map<String, List<String>> _pending = {};
  GroupProcessStatus inboundStatus = GroupProcessStatus.applied;
  bool committed = false;
  String senderIdentity = '$_userB:devB';

  String get _localIdentity => '$userId:$localDeviceId';

  @override
  Future<MlsKeyPackage> createKeyPackage(
    ChatDevice identity, {
    bool lastResort = true,
  }) async => _keyPackage(identity.userId, identity.deviceId);

  @override
  Future<GroupCreated> createGroup(String groupId) async {
    _roster[groupId] = [_localIdentity];
    _epoch[groupId] = 0;
    return GroupCreated(groupId: groupId, epoch: 0);
  }

  @override
  Future<GroupCommitBundle> addMembers(
    String groupId,
    List<MlsKeyPackage> keyPackages,
  ) async {
    final prior = _roster[groupId]!;
    _pending[groupId] = [
      ...prior,
      for (final package in keyPackages)
        '${package.userId}:${package.deviceId}',
    ];
    return GroupCommitBundle(
      groupId: groupId,
      epoch: _epoch[groupId]!,
      commit: _wire(groupId, 'commit'),
      welcome: _wire(groupId, 'welcome'),
      welcomeMemberIdentities: [
        for (final package in keyPackages)
          '${package.userId}:${package.deviceId}',
      ],
      priorMemberIdentities: List.of(prior),
      createdAtMillis: 1,
    );
  }

  @override
  Future<GroupCommitBundle> removeMembers(
    String groupId,
    List<String> memberIdentities,
  ) async {
    final prior = _roster[groupId]!;
    _pending[groupId] = prior
        .where((identity) => !memberIdentities.contains(identity))
        .toList();
    return GroupCommitBundle(
      groupId: groupId,
      epoch: _epoch[groupId]!,
      commit: _wire(groupId, 'commit'),
      removedMemberIdentities: memberIdentities,
      priorMemberIdentities: List.of(prior),
      createdAtMillis: 1,
    );
  }

  @override
  Future<void> finishCommit(
    String operationId, {
    required bool accepted,
  }) async {
    final group = _pending.keys.singleWhere(
      (groupId) => operationId.startsWith('$groupId:'),
    );
    final roster = _pending.remove(group)!;
    if (accepted) {
      _roster[group] = roster;
      _epoch[group] = _epoch[group]! + 1;
    }
  }

  @override
  Future<MlsWireMessage> groupCreateMessage(
    String groupId,
    List<int> plaintext,
  ) async {
    return MlsWireMessage(
      wireBytes: plaintext,
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
  }

  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) async {
    processCalls++;
    // 测试只驱动 application 入站:回显明文。 / The test only drives the application inbound: show the clear text.
    final epoch = _epoch[wire.conversationId] ?? 0;
    return GroupInbound(
      groupId: wire.conversationId,
      kind: GroupInboundKind.application,
      status: inboundStatus,
      messageEpoch: epoch,
      groupEpoch: epoch,
      selfRemoved: false,
      plaintext: wire.wireBytes,
      committed: committed,
      senderMemberIdentity: senderIdentity,
    );
  }

  @override
  Future<GroupState> groupState(String groupId) async {
    return GroupState(
      groupId: groupId,
      epoch: _epoch[groupId] ?? 0,
      memberIdentities: List.of(_roster[groupId] ?? const []),
    );
  }

  MlsWireMessage _wire(String groupId, String tag) => MlsWireMessage(
    wireBytes: utf8.encode(tag),
    conversationId: groupId,
    messageKind: MlsMessageKind.application,
  );
}

/// 群名册、消息、扇出队列与 WebRTC 信令均以 user ID 为唯一身份键。 / The group roster, message, fan-out queue and WebRTC signaling all use user ID as the unique identity key.
const _userA = 'CN220-CTZN2-100000003-2026';
const _userB = 'CN220-CTZN2-100000004-2026';
const _userC = 'CN220-CTZN2-100000005-2026';
const _userD = 'CN220-CTZN2-100000006-2026';

Future<ChatDeliveryResult> _okDeliverer(
  EncryptedMessage message,
  List<int> bytes,
  String recipientUserId,
  String recipientDeviceId,
) async => ChatDeliveryResult(
  messageId: message.messageId,
  state: ChatMessageDeliveryState.sent,
);

Future<void> Function(SubmitCommit) _submit(
  EncryptedMessageDeliverer deliverer,
) => (frame) async {
  for (final envelope in frame.messages) {
    for (final delivery in envelope.deliveries) {
      final message = envelope.deepCopy()
        ..deliveries.clear()
        ..deliveries.add(delivery);
      await deliverer(
        message,
        message.writeToBuffer(),
        message.recipientUserId,
        message.recipientDeviceId,
      );
    }
  }
};

MlsKeyPackage _keyPackage(String userId, String device) => MlsKeyPackage(
  userId: userId,
  deviceId: device,
  keyPackageRef: List<String>.filled(64, 'a').join(),
  keyPackageBytes: const [1, 2],
  cipherSuite: '',
  notBeforeMillis: 1,
  notAfterMillis: 9999999999999,
  lastResort: true,
);

void _runRuntimeGroup() {
  useIsolatedChatIsar();
  test('群信封携带私聊组ID在MLS处理前拒绝，协议及业务状态不改', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(_okDeliverer),
      deliverer: _okDeliverer,
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    final message =
        const MlsWireMessage(
          conversationId: 'grp:CN123:forged',
          wireBytes: [1],
          groupIdBytes: [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
        ).toEncryptedMessage(
          messageId: 'forged',
          senderUserId: _userB,
          recipientUserId: _userA,
          senderDeviceId: 'devB',
          recipientDeviceId: 'devA',
          createdAtMillis: 1,
        );
    await expectLater(
      flow.processIncomingGroupMessage(message.writeToBuffer()),
      throwsFormatException,
    );
    expect(crypto.processCalls, 0);
    expect(
      await store.readMessages(
        ownerUserId: _ownerUserId,
        currentAccountId: _accountA,
        conversationId: message.conversationId,
      ),
      isEmpty,
    );
  });

  test('非管理员不能从控制入口改名，接收端拒绝合法成员越权改名和外层冒名', () async {
    final store = ChatStore(),
        crypto = _FakeGroupCrypto(userId: _userB, localDeviceId: 'devB');
    final token = await _bindingToken(store);
    const id = 'grp:$_userA:permission';
    await store.upsertGroupShell(
      bindingToken: token,
      ownerUserId: _ownerUserId,
      currentAccountId: _accountA,
      groupId: id,
      groupName: '原名',
      creatorUserId: _userA,
      epoch: 1,
    );
    await store.reconcileGroupRoster(
      bindingToken: token,
      ownerUserId: _ownerUserId,
      groupId: id,
      members: {_userA: GroupMemberRole.admin, _userB: GroupMemberRole.member},
      epoch: 1,
    );
    final flow = ChatGroupFlow(
      crypto: crypto,
      store: store,
      bindingToken: token,
      ownerUserId: _ownerUserId,
      userId: _userB,
      currentAccountId: _accountA,
      localDeviceId: 'devB',
      submitCommit: _submit(_okDeliverer),
      deliverer: _okDeliverer,
    );
    await expectLater(
      flow.sendGroupControl(id, GroupControl.rename('越权')),
      throwsA(isA<GroupMembershipException>()),
    );
    final message =
        MlsWireMessage(
          conversationId: id,
          wireBytes: utf8.encode(
            GroupControlCodec.encode(GroupControl.rename('越权')),
          ),
        ).toEncryptedMessage(
          messageId: 'permission',
          senderUserId: _userB,
          senderDeviceId: 'devB',
          recipientUserId: _userA,
          recipientDeviceId: 'devA',
          createdAtMillis: 1,
        );
    await expectLater(
      flow.processIncomingGroupMessage(message.writeToBuffer()),
      throwsA(isA<GroupMembershipException>()),
    );
    message.senderUserId = _userA;
    await expectLater(
      flow.processIncomingGroupMessage(message.writeToBuffer()),
      throwsStateError,
    );
    expect((await store.readGroup(_ownerUserId, id))!.name, '原名');
  });

  test('stale只有精确已提交收据才进入设备确认集合', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA')
      ..inboundStatus = GroupProcessStatus.stale;
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(_okDeliverer),
      deliverer: _okDeliverer,
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    final message =
        MlsWireMessage(
          conversationId: 'grp:$_userA:receipt',
          wireBytes: [1, 2, 3],
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'receipt-message',
          senderUserId: _userB,
          recipientUserId: _userA,
          senderDeviceId: 'devB',
          recipientDeviceId: 'devA',
          createdAtMillis: 1,
        );
    expect(
      await flow.processIncomingGroupMessage(message.writeToBuffer()),
      isEmpty,
    );
    crypto.committed = true;
    expect(
      (await flow.processIncomingGroupMessage(
        message.writeToBuffer(),
      )).single.messageId,
      message.messageId,
    );
  });

  test('建群→发文本→收文本→删人 全链路(fake 密码学 + 真 Isar)', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
    final delivered = <EncryptedMessage>[];
    final deliveredUserIds = <String>[];
    Future<ChatDeliveryResult> deliverer(
      EncryptedMessage message,
      List<int> bytes,
      String recipientUserId,
      String recipientDeviceId,
    ) async {
      delivered.add(message);
      deliveredUserIds.add(recipientUserId);
      return ChatDeliveryResult(
        messageId: message.messageId,
        state: ChatMessageDeliveryState.sent,
      );
    }

    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(deliverer),
      deliverer: deliverer,
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    const groupId = 'grp:$_userA:testnonce';

    // 建群 + 邀请 B、C。 / Build a group + invite B, C.
    final group = await flow.createGroup(
      groupId: groupId,
      name: '测试群',
      userId: _userA,
      localDeviceId: 'devA',
      invitees: [_keyPackage(_userB, 'devB'), _keyPackage(_userC, 'devC')],
    );
    expect(group.memberUserIds.toSet(), {_userA, _userB, _userC});
    expect(group.adminSet, {_userA});
    // Welcome 扇给 B、C(建群时无其他现有成员,无 Commit 扇出)。 / Welcome fan to B and C (there are no other existing members when building a group, and there is no Commit fan).
    expect(delivered.map((e) => e.recipientUserId).toSet(), {_userB, _userC});
    expect(deliveredUserIds.toSet(), {_userB, _userC});

    // 群发文本 → 扇给 B、C,落 1 条逻辑消息。 / Send text in a group → send a message to B and C, and drop 1 logical message.
    delivered.clear();
    deliveredUserIds.clear();
    final results = await flow.sendGroupText(
      groupId: groupId,
      senderUserId: _userA,
      senderDeviceId: 'devA',
      text: '大家好',
    );
    expect(results.length, 2);
    expect(delivered.map((e) => e.recipientUserId).toSet(), {_userB, _userC});
    // 同一份密文扇 2 封。 / 2 envelopes of the same citertext.
    expect(delivered[0].openmlsCiphertext, delivered[1].openmlsCiphertext);
    expect(deliveredUserIds.toSet(), {_userB, _userC});
    final afterSend = await store.readMessages(
      ownerUserId: _ownerUserId,
      currentAccountId: _accountA,
      conversationId: groupId,
    );
    final outgoing = afterSend.where((m) => m.direction == 'outgoing').toList();
    expect(outgoing.length, 1);
    expect(
      ChatPayloadCodec.decode(outgoing.single.plaintext ?? '').text,
      '大家好',
    );

    // 收到 B 的文本。 / Received the text of B.
    final payload = ChatPayloadCodec.encode(ChatContent.text('收到'));
    final inboundWire = MlsWireMessage(
      wireBytes: utf8.encode(payload),
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
    final inbound = inboundWire.toEncryptedMessage(
      messageId: 'in-1',
      senderUserId: _userB,
      recipientUserId: _userA,
      senderDeviceId: 'devB',
      recipientDeviceId: 'devA',
      createdAtMillis: 100,
    );
    await flow.processIncomingGroupMessage(inbound.writeToBuffer());
    final afterIncoming = await store.readMessages(
      ownerUserId: _ownerUserId,
      currentAccountId: _accountA,
      conversationId: groupId,
    );
    final incoming = afterIncoming
        .where((m) => m.direction == 'incoming')
        .toList();
    expect(incoming.length, 1);
    expect(ChatPayloadCodec.decode(incoming.single.plaintext ?? '').text, '收到');

    // 删除 C → 名册剩 A、B;Commit 扇给删前成员 B、C(减自己)。 / Delete C → The roster remains A and B; Commit to delete the former members B and C (deduce themselves).
    delivered.clear();
    deliveredUserIds.clear();
    await flow.removeMembers(
      groupId: groupId,
      actorUserId: _userA,
      actorDeviceId: 'devA',
      targetUserIds: [_userC],
    );
    final afterRemove = await store.readGroup(_ownerUserId, groupId);
    expect(afterRemove!.memberUserIds.toSet(), {_userA, _userB});
    expect(delivered.map((e) => e.recipientUserId).toSet(), {_userB, _userC});
  });

  test('非 admin 加人被拒', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
    Future<ChatDeliveryResult> deliverer(
      EncryptedMessage message,
      List<int> bytes,
      String recipientUserId,
      String recipientDeviceId,
    ) async => ChatDeliveryResult(
      messageId: message.messageId,
      state: ChatMessageDeliveryState.sent,
    );
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(deliverer),
      deliverer: deliverer,
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    const groupId = 'grp:$_userA:n';
    await flow.createGroup(
      groupId: groupId,
      name: 'g',
      userId: _userA,
      localDeviceId: 'devA',
      invitees: [_keyPackage(_userB, 'devB')],
    );

    await expectLater(
      flow.addMembers(
        groupId: groupId,
        actorUserId: _userB, // 非 admin / Non-admin
        actorDeviceId: 'devB',
        invitees: [_keyPackage(_userD, 'devD')],
      ),
      throwsA(isA<GroupMembershipException>()),
    );
  });

  test('admin 收到 leave_request → 自动移除退群者(后向保密)', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(_okDeliverer),
      deliverer: (message, bytes, recipientUserId, recipientDeviceId) async =>
          ChatDeliveryResult(
            messageId: message.messageId,
            state: ChatMessageDeliveryState.sent,
          ),
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    const groupId = 'grp:$_userA:n';
    await flow.createGroup(
      groupId: groupId,
      name: 'g',
      userId: _userA,
      localDeviceId: 'devA',
      invitees: [_keyPackage(_userB, 'devB'), _keyPackage(_userC, 'devC')],
    );

    // user ID B 发来退群请求(fake groupProcess 回显 wire 明文)。 / User ID B sent a request to withdraw from the group (fake groupProcess echoes wire in text).
    final payload = GroupControlCodec.encode(const GroupControl.leaveRequest());
    final wire = MlsWireMessage(
      wireBytes: utf8.encode(payload),
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
    final message = wire.toEncryptedMessage(
      messageId: 'lr-1',
      senderUserId: _userB,
      recipientUserId: _userA,
      senderDeviceId: 'devB',
      recipientDeviceId: 'devA',
      createdAtMillis: 1,
    );
    await flow.processIncomingGroupMessage(message.writeToBuffer());
    final group = await store.readGroup(_ownerUserId, groupId);
    expect(group!.memberUserIds.toSet(), {
      _userA,
      _userC,
    }); // B 被移除 / B has been removed
  });

  test('收到 rename → 群名更新(非 admin 收端也同步)', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userB, localDeviceId: 'devB')
      ..senderIdentity = '$_userA:devA';
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(_okDeliverer),
      deliverer: (message, bytes, recipientUserId, recipientDeviceId) async =>
          ChatDeliveryResult(
            messageId: message.messageId,
            state: ChatMessageDeliveryState.sent,
          ),
      userId: _userB,
      currentAccountId: _accountA,
      localDeviceId: 'devB',
    );
    const groupId = 'grp:$_userA:n2';
    await store.upsertGroupShell(
      ownerUserId: _ownerUserId,
      currentAccountId: _accountA,
      groupId: groupId,
      groupName: '旧名',
      creatorUserId: _userA,
      epoch: 1,
      bindingToken: await _bindingToken(store),
    );

    await store.reconcileGroupRoster(
      bindingToken: await _bindingToken(store),
      ownerUserId: _ownerUserId,
      groupId: groupId,
      members: {_userA: GroupMemberRole.admin, _userB: GroupMemberRole.member},
      epoch: 1,
    );
    final payload = GroupControlCodec.encode(GroupControl.rename('新群名'));
    final wire = MlsWireMessage(
      wireBytes: utf8.encode(payload),
      conversationId: groupId,
      messageKind: MlsMessageKind.application,
    );
    final message = wire.toEncryptedMessage(
      messageId: 'rn-1',
      senderUserId: _userA,
      recipientUserId: _userB,
      senderDeviceId: 'devA',
      recipientDeviceId: 'devB',
      createdAtMillis: 1,
    );
    await flow.processIncomingGroupMessage(message.writeToBuffer());
    final group = await store.readGroup(_ownerUserId, groupId);
    expect(group!.name, '新群名');
  });

  test('群发贴纸:落 sticker 消息 + 扇出', () async {
    final store = ChatStore();
    final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
    final delivered = <EncryptedMessage>[];
    final flow = ChatGroupFlow(
      ownerUserId: _ownerUserId,
      crypto: crypto,
      store: store,
      bindingToken: await _bindingToken(store),
      submitCommit: _submit(_okDeliverer),
      deliverer: (message, bytes, recipientUserId, recipientDeviceId) async {
        delivered.add(message);
        return ChatDeliveryResult(
          messageId: message.messageId,
          state: ChatMessageDeliveryState.sent,
        );
      },
      userId: _userA,
      currentAccountId: _accountA,
      localDeviceId: 'devA',
    );
    const groupId = 'grp:$_userA:ns';
    await flow.createGroup(
      groupId: groupId,
      name: 'g',
      userId: _userA,
      localDeviceId: 'devA',
      invitees: [_keyPackage(_userB, 'devB')],
    );

    delivered.clear();
    await flow.sendGroupSticker(
      groupId: groupId,
      senderUserId: _userA,
      senderDeviceId: 'devA',
      packId: 'fluent3d',
      stickerId: 'grinning_face',
    );
    expect(delivered.map((e) => e.recipientUserId).toSet(), {_userB});
    final messages = await store.readMessages(
      ownerUserId: _ownerUserId,
      currentAccountId: _accountA,
      conversationId: groupId,
    );
    final sticker = messages.firstWhere(
      (m) => m.messageKind == ChatMessageKind.sticker,
    );
    expect(sticker.direction, 'outgoing');
  });

  group('群媒体云端密文控制消息', () {
    Future<ChatGroupFlow<ChatBindingFenceToken>> buildGroup(
      ChatStore store, {
      EncryptedMessageDeliverer deliverer = _okDeliverer,
    }) async {
      final crypto = _FakeGroupCrypto(userId: _userA, localDeviceId: 'devA');
      final flow = ChatGroupFlow<ChatBindingFenceToken>(
        ownerUserId: _ownerUserId,
        crypto: crypto,
        store: store,
        bindingToken: await _bindingToken(store),
        submitCommit: _submit(deliverer),
        deliverer: deliverer,
        userId: _userA,
        currentAccountId: _accountA,
        localDeviceId: 'devA',
      );
      await flow.createGroup(
        groupId: 'grp:$_userA:nm',
        name: 'g',
        userId: _userA,
        localDeviceId: 'devA',
        invitees: [_keyPackage(_userB, 'devB'), _keyPackage(_userC, 'devC')],
      );
      return flow;
    }

    ChatContent mediaContent(int byteSize) => ChatContent.media(
      kind: ChatMessageKind.file,
      attachmentId: 'att-group-1',
      fileName: 'archive.bin',
      mime: 'application/octet-stream',
      byteSize: byteSize,

      attachmentChatEpoch: 1,
      attachmentGroupId: 'attachment:CID-A:${'11' * 32}:att-group-1',
      attachmentWelcome: 'AQID',
      attachmentMemberIdentities: ['CID-A:${'11' * 32}', 'CID-B:${'22' * 32}'],
      senderIdentity: 'CID-A:${'11' * 32}',
      attachmentChunkCount: ((byteSize) + 1024 * 1024 - 1) ~/ (1024 * 1024),
      plainSha256: '00' * 32,
      cipherByteSize: byteSize + 16,
      cipherSha256: List<String>.filled(64, 'a').join(),
    );

    test('群附件收件人只包含其他成员且每个 user ID 只出现一次', () async {
      final store = ChatStore();
      final flow = await buildGroup(store);

      final recipients = await flow.recipientUserIds(
        groupId: 'grp:$_userA:nm',
        senderUserId: _userA,
      );

      expect(recipients.toSet(), {_userB, _userC});
      expect(recipients, hasLength(2));
    });

    test('群附件只保存一条控制消息并向所有成员扇出', () async {
      final store = ChatStore();
      final delivered = <EncryptedMessage>[];
      final events = <String>[];
      final flow = await buildGroup(
        store,
        deliverer: (message, _, _, _) async {
          events.add('deliver');
          delivered.add(message);
          return ChatDeliveryResult(
            messageId: message.messageId,
            state: ChatMessageDeliveryState.sent,
          );
        },
      );
      events.clear();
      delivered.clear();

      await flow.sendGroupAttachmentControl(
        groupId: 'grp:$_userA:nm',
        senderUserId: _userA,
        senderDeviceId: 'devA',
        content: mediaContent(200 * 1024 * 1024),
        onApplicationStored: () async => events.add('stored'),
      );

      expect(events.first, 'stored');
      expect(delivered.map((e) => e.recipientUserId).toSet(), {_userB, _userC});
      expect(delivered.every((e) => e.deliveries.length == 1), isTrue);
      final messages = await store.readMessages(
        ownerUserId: _ownerUserId,
        currentAccountId: _accountA,
        conversationId: 'grp:$_userA:nm',
      );
      final content = ChatPayloadCodec.decode(messages.last.plaintext ?? '');
      expect(content.attachmentId, 'att-group-1');
      expect(content.byteSize, 200 * 1024 * 1024);
      expect(content.cipherSha256, List<String>.filled(64, 'a').join());
    });
  });
}

void main() {
  group('group members', _runGroupMembers);
  group('group page', _runGroupPage);
  group('runtime group', _runRuntimeGroup);
}
