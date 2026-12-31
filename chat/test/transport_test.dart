import 'package:citizen_system/auth.dart' show ChatDevice;
import 'package:citizen_system/resource.dart' show ResourceUsage;
import 'dart:async';
import 'dart:io';

import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/message.dart'
    show chatMessageTrace, recentChatTiming;
import 'package:citizen_chat/transport.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_chat/frame.dart';
import './runtime.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:fake_async/fake_async.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证WSS帧、附件重试和停止后迟到许可及命令超时关闭。 / Verify the WSS frame, attachment retry and stop late permission and command timeout shutdown.

final class _Socket implements ChatSocket {
  final controller = StreamController<Object?>();
  final sent = <ChatFrame>[];
  final closed = Completer<void>();
  void Function(ChatFrame)? respond;
  int closes = 0;
  bool failClose = false;
  @override
  String? get protocol => 'chat';
  @override
  Stream<Object?> get events => controller.stream;
  @override
  void add(List<int> bytes) {
    final frame = ChatFrame.fromBuffer(bytes);
    sent.add(frame);
    respond?.call(frame);
  }

  void receive(ChatFrame frame) => controller.add(frame.writeToBuffer());
  @override
  Future<void> close() async {
    closes++;
    if (failClose) throw StateError('synthetic close failure');
    if (!controller.isClosed) unawaited(controller.close());
    if (!closed.isCompleted) closed.complete();
  }
}

final class _Http implements ChatHttpAdapter {
  final response = Completer<ChatHttpResponse>();
  final enteredGet = Completer<void>();
  int closes = 0;
  int puts = 0;
  int successfulPuts = 0;
  int putFailures = 0;
  int? failChunk;
  final successfulChunks = <int>[];
  bool pendingPut = false;
  @override
  Future<ChatHttpResponse> putChunk({
    required Uri uri,
    required String bearerToken,
    required Uint8List body,
    required String cipherSha256,
  }) async {
    puts++;
    final index = int.parse(uri.pathSegments.last);
    if (putFailures > 0 && (failChunk == null || failChunk == index)) {
      putFailures--;
      throw const ChatConnectionException('attachment_network_failed');
    }
    if (pendingPut) return response.future;
    expect(crypto.sha256.convert(body).toString(), cipherSha256);
    successfulPuts++;
    successfulChunks.add(index);
    return ChatHttpResponse(statusCode: 204, headers: {}, body: Uint8List(0));
  }

  @override
  Future<ChatHttpResponse> getChunk({
    required Uri uri,
    required String bearerToken,
    required int maximumBytes,
  }) {
    if (!enteredGet.isCompleted) enteredGet.complete();
    return response.future;
  }

  @override
  Future<void> dispose() async {
    closes++;
  }
}

ChatAccess _lifecycleAccess({int lifetime = 300000}) => ChatAccess(
  realtimeUrl: Uri.parse(
    'wss://chat.example.test/api/citizenserve/chat/realtime',
  ),
  accessToken: 'opaque-token',
  expiresAtMillis: DateTime.now().millisecondsSinceEpoch + lifetime,
);

ChatConnection _connection({
  ChatAccessProvider? access,
  required ChatSocketConnector connector,
  _Http? http,
}) => ChatConnection(
  identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
  accessProvider: access ?? () async => _lifecycleAccess(),
  socketConnector: connector,
  httpAdapterFactory: http == null ? null : () => http,
);

Future<ChatSocket> _ready(_Socket socket) async {
  scheduleMicrotask(
    () =>
        socket.receive(ChatFrame()..ready = Ready(serverTimeMillis: Int64.ONE)),
  );
  return socket;
}

void _registerChatConnectionLifecycle() {
  for (final provider in ['apns', 'fcm']) {
    test('首个邮箱回包前不发 $provider 登记，拒绝和成功均留脱敏回执', () async {
      final sockets = [_Socket(), _Socket()];
      var connections = 0;
      final transport = _connection(connector: (_, _) => _ready(sockets[connections++]));
      addTearDown(transport.dispose);
      final socket = sockets.first;
      const token = 'fixture-push-token';
      Future<void> register() => transport.registerPushEndpoint(
        pushProvider: provider,
        pushToken: token,
        apnsEnvironment: provider == 'apns' ? 'production' : null,
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      );

      final stop = await transport.connectRealtime(onEvent: (_) async {});
      final earliestReply = isA<ChatConnectionException>().having(
        (error) => error.code, '首错', 'push_mailbox_not_ready',
      );
      await expectLater(register(), throwsA(earliestReply));
      final sent = Completer<void>();
      socket.respond = (_) => sent.complete();
      final first = transport.fetchMailbox();
      await sent.future;
      await expectLater(register(), throwsA(earliestReply));
      expect(socket.sent.single.hasSyncMessages(), isTrue);
      socket.receive(ChatFrame(messageBatch: MessageBatch()));
      await first;

      final mailboxInFlight = Completer<void>();
      socket.respond = (frame) {
        expect(frame.hasSyncMessages(), isTrue);
        mailboxInFlight.complete();
      };
      final active = transport.fetchMailbox();
      await mailboxInFlight.future;
      final before = recentChatTiming().length;
      final rejected = expectLater(register(), throwsA(isA<ChatConnectionException>().having(
        (error) => error.code, '原始拒绝', 'forbidden',
      )));
      final waiting = transport.fetchMailbox();
      await Future<void>.delayed(Duration.zero);
      var attempts = 0;
      final order = <String>[];
      socket.respond = (frame) {
        if (frame.hasSyncMessages()) {
          order.add('mailbox');
          socket.receive(ChatFrame(messageBatch: MessageBatch()));
          return;
        }
        expect(frame.hasRegisterPush(), isTrue);
        order.add('register');
        socket.receive(++attempts == 1
            ? ChatFrame(failure: Failure(code: 'forbidden'))
            : ChatFrame(success: Success(kind: 'push.registered')));
      };
      socket.receive(ChatFrame(messageBatch: MessageBatch()));
      await active;
      await waiting;
      await rejected;
      expect(order, ['mailbox', 'register']);
      await register();
      final rows = recentChatTiming().skip(before).toList();
      expect(rows, hasLength(4));
      for (final offset in [0, 2]) {
        final ref = RegExp(r'\bref=[0-9a-f]{12}').firstMatch(rows[offset])![0];
        expect(rows[offset], contains('stage=push_register_frame_sent $ref'));
        expect(rows[offset + 1], contains('stage=push_register_frame_reply $ref'));
        expect(rows[offset + 1], matches(r'elapsed_us=\d+'));
      }
      expect(rows[1], contains('code=forbidden'));
      expect(rows.join('\n'), isNot(contains(token)));
      await stop();
      await expectLater(register(), throwsA(earliestReply));
      expect(connections, 1);
      await transport.connect();
      await expectLater(register(), throwsA(earliestReply));
      expect(sockets.last.sent, isEmpty);
      debugPrintSynchronously('push_wire provider=$provider receipt=push.registered '
          'first_code=forbidden ${rows.last.split('elapsed_us=').last}us');
    });
  }
  test('群握手沿原 operation_id 补缺块和分页进度', () async {
    final socket = _Socket();
    final http = _Http()..putFailures = 1..failChunk = 1;
    final original = SubmitCommit(
      conversationId: 'grp:user-a:resume',
      groupId: [1],
      operationId: 'original-op',
      commit: Uint8List(chatGroupWireChunkBytes + 16),
    );
    final encoded = original.writeToBuffer();
    final digest = crypto.sha256.convert(encoded).toString();
    var prepared = 0;
    var completed = 0;
    socket.respond = (frame) {
      expect(frame.whichBody(), ChatFrame_Body.submitCommit);
      final command = frame.submitCommit;
      expect(command.operationId, original.operationId);
      expect(command.transferSize, encoded.length);
      expect(command.transferSha256, digest);
      expect(command.commit, isEmpty);
      final Success reply;
      if (command.prepareTransfer) {
        prepared++;
        reply = Success(kind: 'commit.parts', ids: [original.operationId, if (prepared == 1) '0', '1']);
      } else {
        completed++;
        reply = completed == 1
            ? Success(kind: 'commit.pending', ids: [original.operationId, '2'])
            : Success(kind: 'commit.accepted', ids: [original.operationId]);
      }
      socket.receive(ChatFrame(success: reply));
    };
    final transport = _connection(connector: (_, _) => _ready(socket), http: http);
    addTearDown(transport.dispose);
    await expectLater(transport.submitCommit(original), throwsA(isA<ChatConnectionException>()));
    expect(http.successfulChunks, [0]);
    expect(completed, 0);
    await transport.submitCommit(original);
    expect(http.successfulChunks, [0, 1]);
    expect(prepared, 2);
    expect(completed, 2);
  });

  test('超出2MiB的入站帧在解析前关闭，方向错误的Ping也不能回Pong', () async {
    for (final oversized in [true, false]) {
      final socket = _Socket(), http = _Http();
      final transport = _connection(
        connector: (_, _) => _ready(socket),
        http: http,
      );
      await transport.connect();
      if (oversized) {
        socket.controller.add(Uint8List(2 * 1024 * 1024 + 1));
      } else {
        socket.receive(ChatFrame()..ping = Ping(sentAtMillis: Int64.ONE));
      }
      await Future<void>.delayed(Duration.zero);
      expect(socket.closes, 1);
      expect(http.closes, 1);
      expect(socket.sent, isEmpty);
      await transport.dispose();
    }
  });
  test('分块中断后以同 ID 同创建时间和原摘要重试 begin，不盲目 abort', () async {
    final directory = await Directory.systemTemp.createTemp(
      'chat-chunk-retry-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cipher');
    final bytes = Uint8List(chatAttachmentChunkBytes + 3);
    bytes.setAll(chatAttachmentChunkBytes, [1, 2, 3]);
    await file.writeAsBytes(bytes);
    final http = _Http()
      ..putFailures = 1
      ..failChunk = 1;
    final socket = _Socket();
    final metadata = <List<int>>[];
    socket.respond = (frame) {
      if (frame.whichBody() == ChatFrame_Body.beginAttachment) {
        metadata.add(frame.beginAttachment.attachment.writeToBuffer());
        socket.receive(
          ChatFrame()
            ..success = Success(
              kind: 'attachment.begun',
              ids: ['attachment-a', if (metadata.length == 1) '0', '1'],
            ),
        );
      } else if (frame.whichBody() == ChatFrame_Body.completeAttachment) {
        socket.receive(
          http.successfulPuts == 0
              ? (ChatFrame()..failure = Failure(code: 'storage_unavailable'))
              : (ChatFrame()
                  ..attachmentReady = AttachmentReady(
                    attachmentId: 'attachment-a',
                  )),
        );
      } else {
        fail('unexpected command');
      }
    };
    final transport = _connection(
      connector: (_, _) => _ready(socket),
      http: http,
    );
    Future<void> upload() => transport.uploadEncryptedAttachment(
      attachmentId: 'attachment-a',
      recipientUserIds: ['user-b'],
      cipherFile: file,
      cipherByteSize: bytes.length,
      cipherSha256: crypto.sha256.convert(bytes).toString(),
      createdAtMillis: 567,
    );
    await expectLater(upload(), throwsA(isA<ChatConnectionException>()));
    expect(
      socket.sent.where(
        (frame) => frame.whichBody() == ChatFrame_Body.completeAttachment,
      ),
      isEmpty,
    );
    await upload();
    expect(metadata, hasLength(2));
    expect(metadata.first, metadata.last);
    expect(http.puts, 3);
    expect(http.successfulChunks, [0, 1]);
    expect(
      socket.sent.where(
        (frame) => frame.whichBody() == ChatFrame_Body.abortAttachment,
      ),
      isEmpty,
    );
    await transport.dispose();
  });

  test('停止期间迟到许可不能创建 socket，原 provider 故障保留', () async {
    final access = Completer<ChatAccess>();
    var opens = 0;
    final transport = _connection(
      access: () => access.future,
      connector: (_, _) async {
        opens++;
        return _Socket();
      },
    );
    final rejected = expectLater(
      transport.connect(),
      throwsA(isA<ChatConnectionException>()),
    );
    await Future<void>.delayed(Duration.zero);
    await transport.dispose();
    access.complete(_lifecycleAccess());
    await rejected;
    await Future<void>.delayed(Duration.zero);
    expect(opens, 0);

    final error = StateError('synthetic host error');
    final failed = _connection(
      access: () async => throw error,
      connector: (_, _) async => _Socket(),
    );
    await expectLater(failed.connect(), throwsA(same(error)));
    await failed.dispose();
  });

  test('迟到 socket 必须关闭，不能恢复已停止的连接', () async {
    final entered = Completer<void>(), opening = Completer<ChatSocket>();
    final transport = _connection(
      connector: (_, _) {
        entered.complete();
        return opening.future;
      },
    );
    final rejected = expectLater(
      transport.connect(),
      throwsA(isA<ChatConnectionException>()),
    );
    await entered.future;
    await transport.dispose();
    final lateSocket = _Socket();
    opening.complete(lateSocket);
    await rejected;
    await Future<void>.delayed(Duration.zero);
    expect(lateSocket.closes, 1);
  });

  test('失败 Ready 不能当作就绪，下次连接重新取许可', () async {
    final sockets = [_Socket(), _Socket()];
    var reads = 0, opens = 0;
    final transport = _connection(
      access: () async {
        reads++;
        return _lifecycleAccess();
      },
      connector: (_, _) async {
        final socket = sockets[opens++];
        scheduleMicrotask(
          () => socket.receive(
            opens == 1
                ? (ChatFrame()..success = Success(kind: 'unexpected'))
                : (ChatFrame()..ready = Ready()),
          ),
        );
        return socket;
      },
    );
    await expectLater(
      transport.connect(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(recentChatTiming(), contains(matches(
      'stage=connection_wss_ready .*http=none transport_code=realtime_ready_invalid',
    )));
    await transport.connect();
    expect(reads, 2);
    expect(sockets.first.closes, 1);
    await transport.dispose();
  });

  test('命令超时关闭整条连接，后续排队命令不能匹配迟到回执', () async {
    final socket = _Socket(), http = _Http();
    final transport = _connection(
      connector: (_, _) => _ready(socket),
      http: http,
    );
    await transport.connect();
    final first = expectLater(
      transport.resolveKeyPackages('user-b'),
      throwsA(isA<ChatConnectionException>()),
    );
    final second = expectLater(
      transport.resolveKeyPackages('user-c'),
      throwsA(isA<ChatConnectionException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent, hasLength(1));
    // 传输层使用真实异步资源；跨过现行12秒期限后核验关闭与排队拒绝。 / The transmission layer uses real asynchronous resources; after the current 12-second period, it is checked for closure and queue rejection.
    await Future<void>.delayed(const Duration(seconds: 13));
    await Future.wait([first, second]);
    expect(socket.sent, hasLength(1));
    expect(socket.closes, 1);
    expect(http.closes, 1);
    await transport.dispose();
  });

  test('群查包沿原操作和游标取下一页，错误回执不进入下一页', () async {
    final socket = _Socket();
    final transport = _connection(connector: (_, _) => _ready(socket));
    addTearDown(transport.dispose);
    var sent = 0;
    socket.respond = (frame) {
      ++sent;
      final query = frame.resolveKeyPackages.group;
      expect(query.operationId, 'same-op');
      expect(query.cursor, sent == 1 ? '' : 'user-b:device-b');
      expect(frame.resolveKeyPackages.userId, isEmpty);
      socket.receive(ChatFrame(keyPackageBatch: KeyPackageBatch(
        operationId: sent == 2 ? 'other-op' : query.operationId,
        nextCursor: sent == 1 ? 'user-b:device-b' : '',
        keyPackages: [KeyPackage(userId: 'user-b', deviceId: 'device-b', keyPackage: [1])],
      )));
    };
    final query = GroupKeyPage.create()
      ..conversationId = 'grp:user-a:fixture'
      ..epoch = Int64.ONE
      ..operationId = 'same-op'
      ..rosterSha256 = 'a' * 64;
    final first = await transport.resolveGroupKeyPage(query);
    expect(first.packages.single.deviceId, 'device-b');
    expect(first.cursor, 'user-b:device-b');
    await expectLater(transport.resolveGroupKeyPage(query..cursor = first.cursor), throwsA(
      isA<ChatConnectionException>().having((value) => value.code, 'code', 'key_package_batch_invalid'),
    ));
  });

  test('精确 KeyPackage 请求保留设备字段并区分空批次与未登记', () async {
    final socket = _Socket();
    final transport = _connection(connector: (_, _) => _ready(socket));
    addTearDown(transport.dispose);
    await transport.connect();

    final active = transport.resolveKeyPackages('user-b', deviceId: 'active');
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.single.resolveKeyPackages.deviceId, 'active');
    expect(socket.sent.single.resolveKeyPackages.limit, 1);
    socket.receive(ChatFrame()..keyPackageBatch = KeyPackageBatch());
    expect(await active, isEmpty);

    final inactive = expectLater(
      transport.resolveKeyPackages('user-b', deviceId: 'inactive'),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          'not_found',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.last.resolveKeyPackages.deviceId, 'inactive');
    socket.receive(ChatFrame()..failure = Failure(code: 'not_found'));
    await inactive;
  });

  test('私聊绑定和对端包只发一个请求并保留身份检查', () async {
    final socket = _Socket();
    final transport = _connection(connector: (_, _) => _ready(socket));
    addTearDown(transport.dispose);
    await transport.connect();
    const conversation = 'dm:user-a:user-b';
    final group = List<int>.filled(16, 1);
    final lookup = transport.resolveGroupWithKeys(conversation, 'user-b');
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.single.resolveGroup.conversationId, conversation);
    expect(socket.sent.single.resolveGroup.includeKeyPackages, isTrue);
    socket.receive(
      ChatFrame(
        groupBinding: GroupBinding(
          conversationId: conversation,
          groupId: group,
          keyPackages: KeyPackageBatch(
            keyPackages: [
              KeyPackage(userId: 'user-b', deviceId: 'peer', keyPackage: [1]),
            ],
          ),
        ),
      ),
    );
    final result = await lookup;
    expect(result.groupId, group);
    expect(result.packages.single.deviceId, 'peer');
    final rejected = expectLater(
      transport.resolveGroupWithKeys(conversation, 'user-b'),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          'key_package_identity_invalid',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    socket.receive(
      ChatFrame(
        groupBinding: GroupBinding(
          conversationId: conversation,
          groupId: group,
          keyPackages: KeyPackageBatch(
            keyPackages: [
              KeyPackage(userId: 'other', deviceId: 'peer', keyPackage: [1]),
            ],
          ),
        ),
      ),
    );
    await rejected;
  });

  test('许可截止同时关闭 WSS 和在途 HTTPS，晚响应不能变成成功', () async {
    final socket = _Socket(), http = _Http();
    final transport = _connection(
      access: () async => _lifecycleAccess(lifetime: 61000),
      connector: (_, _) => _ready(socket),
      http: http,
    );
    await transport.connect();
    final directory = await Directory.systemTemp.createTemp('chat-expiry-');
    addTearDown(() => directory.delete(recursive: true));
    final pending = expectLater(
      transport.downloadEncryptedAttachment(
        ownerCid: 'owner-a',
        attachmentId: 'attachment-a',
        target: File('${directory.path}/cipher'),
        expectedByteSize: 1,
        expectedSha256: crypto.sha256.convert([1]).toString(),
      ),
      throwsA(isA<ChatConnectionException>()),
    );
    await http.enteredGet.future;
    await pending;
    // HTTPS 取消和 WSS 关闭分别由到期定时器驱动，等待实际关闭后核对次数。 / HTTPS cancellation and WSS shutdown are driven by the expiration timer respectively, and the number of times is checked after the actual shutdown.
    await socket.closed.future.timeout(const Duration(seconds: 2));
    http.response.complete(
      ChatHttpResponse(
        statusCode: 200,
        headers: {
          'content-length': '1',
          'x-chat-cipher-sha256': crypto.sha256.convert([1]).toString(),
        },
        body: Uint8List.fromList([1]),
      ),
    );
    expect(socket.closes, 1);
    expect(http.closes, 1);
    await transport.dispose();
  });

  test('关闭失败保留资源并可重试，已关闭 HTTP 不重复回收', () async {
    final socket = _Socket()..failClose = true, http = _Http();
    final transport = _connection(
      connector: (_, _) => _ready(socket),
      http: http,
    );
    await transport.connect();
    await expectLater(
      transport.dispose(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(http.closes, 1);
    socket.failClose = false;
    await transport.dispose();
    expect(socket.closes, 2);
    expect(http.closes, 1);
  });

  test('同 ID 附件重试固定元数据，丢失完成响应不 abort，Ready 才成功', () async {
    final directory = await Directory.systemTemp.createTemp(
      'chat-attachment-retry-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/cipher');
    final bytes = 'Citizen Chat acceptance Q74 / Android to iPhone\n'.codeUnits;
    expect(bytes, hasLength(48));
    await file.writeAsBytes(bytes);
    final hash = crypto.sha256.convert(bytes).toString();
    final http = _Http(), socket = _Socket();
    final trace = <String>[];
    final originalPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null && message.startsWith('[ChatAttachment]')) {
        trace.add(message);
      }
    };
    addTearDown(() => debugPrint = originalPrint);
    final metadata = <List<int>>[];
    var completed = false, loseReply = true;
    socket.respond = (frame) {
      switch (frame.whichBody()) {
        case ChatFrame_Body.beginAttachment:
          metadata.add(frame.beginAttachment.attachment.writeToBuffer());
          socket.receive(
            completed
                ? (ChatFrame()
                    ..attachmentReady = AttachmentReady(
                      attachmentId: 'attachment-a',
                    ))
                : (ChatFrame()
                    ..success = Success(
                      kind: 'attachment.begun',
                      ids: ['attachment-a', '0'],
                    )),
          );
        case ChatFrame_Body.completeAttachment:
          if (!completed && http.puts == 0) {
            socket.receive(ChatFrame()..failure = Failure(code: 'not_found'));
          } else if (loseReply) {
            completed = true;
            socket.receive(
              ChatFrame()..failure = Failure(code: 'storage_unavailable'),
            );
          } else {
            socket.receive(
              ChatFrame()
                ..attachmentReady = AttachmentReady(
                  attachmentId: 'attachment-a',
                ),
            );
          }
        default:
          fail('unexpected command');
      }
    };
    final transport = _connection(
      connector: (_, _) => _ready(socket),
      http: http,
    );
    Future<void> upload() => transport.uploadEncryptedAttachment(
      attachmentId: 'attachment-a',
      recipientUserIds: ['user-b'],
      cipherFile: file,
      cipherByteSize: bytes.length,
      cipherSha256: hash,
      createdAtMillis: 123,
    );
    await expectLater(
      upload(),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          'storage_unavailable',
        ),
      ),
    );
    expect(trace, contains(contains('stage=ready ref=')));
    expect(trace.last, endsWith('code=storage_unavailable'));
    expect(
      trace.every(
        (line) =>
            !line.contains('attachment-a') && !line.contains(directory.path),
      ),
      isTrue,
    );
    expect(
      socket.sent.where((f) => f.whichBody() == ChatFrame_Body.abortAttachment),
      isEmpty,
    );
    expect(metadata.single, isNotEmpty);
    expect(
      AttachmentMetadata.fromBuffer(metadata.single).createdAtMillis.toInt(),
      123,
    );
    loseReply = false;
    await upload();
    expect(metadata, hasLength(2));
    expect(metadata.last, metadata.first);
    expect(
      socket.sent.where(
        (frame) => frame.whichBody() == ChatFrame_Body.completeAttachment,
      ),
      hasLength(1),
    );
    expect(http.puts, 1);
    await transport.dispose();
  });
}

// 验证真实WebSocket握手、资源预检、命令关联及传输失败收口。 / Verify the real WebSocket handshake, resource pre-check, command association and transmission failure closing.

final class _FakeSocket implements ChatSocket {
  @override
  String? get protocol => 'chat';
  final StreamController<Object?> _events = StreamController<Object?>();
  final List<ChatFrame> sent = <ChatFrame>[];
  bool closed = false;
  bool refuseSend = false;

  @override
  Stream<Object?> get events => _events.stream;

  @override
  void add(List<int> bytes) {
    if (refuseSend) {
      throw StateError('synthetic-private-socket-detail');
    }
    sent.add(ChatFrame.fromBuffer(bytes));
  }

  void receive(ChatFrame frame) => _events.add(frame.writeToBuffer());

  @override
  Future<void> close() async {
    if (closed) {
      return;
    }
    closed = true;
    await _events.close();
  }
}

ChatAccess _access() => ChatAccessFixture(
  realtimeUrl: Uri.parse(
    'wss://chat.example.test/api/citizenserve/chat/realtime',
  ),
  accessToken: 'signed-token',
  expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
);

class _HandshakeSessions extends Fake implements SquareSessionProvider {
  int rejected = 0;

  @override
  void rejectChatAccess(String token) {
    expect(token, 'fixture-permit');
    rejected++;
  }
}

void _registerChatServerConnection() {
  for (final status in [401, 403, 429, 503]) {
    test('系统WebSocket握手保留HTTP$status且不额外探测', () async {
      final client = _HandshakeHttpClient(status);
      final sessions = _HandshakeSessions();
      await HttpOverrides.runZoned(() async {
        final transport = ChatConnection(
          identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
          accessProvider: () async => ChatAccess(
            realtimeUrl: _access().realtimeUrl,
            accessToken: 'fixture-permit',
            expiresAtMillis: _access().expiresAtMillis,
            sessions: sessions,
          ),
        );
        await expectLater(
          transport.connect(),
          throwsA(
            isA<ChatConnectionException>().having(
              (e) => e.code,
              'HTTP类别',
              'realtime_http_$status',
            ),
          ),
        );
        await transport.dispose();
      }, createHttpClient: (_) => client);
      expect(client.requests, 1);
      expect(client.request.followRedirects, isFalse);
      expect(client.request.response.socket.destroyed, isTrue);
      expect(sessions.rejected, status == 401 || status == 403 ? 1 : 0);
      expect(recentChatTiming(), contains(matches(
        'stage=connection_wss_upgrade .*device_ref=[a-f0-9]{12} .*'
        'method=GET route=/api/citizenserve/chat/realtime .*'
        'http=$status error_code=realtime_http_$status',
      )));
    });
  }

  test('基础命令收到不匹配响应时关闭连接且无会员用量', () async {
    final socket = _FakeSocket(), gate = _ResourceGate();
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => ChatAccessFixture(
        realtimeUrl: _access().realtimeUrl,
        accessToken: 'signed-token',
        expiresAtMillis: _access().expiresAtMillis,
        resources: gate,
      ),
      socketConnector: (_, _) async {
        scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
        return socket;
      },
    );
    await transport.connect();
    final mailbox = transport.fetchMailbox();
    final assertion = expectLater(
      mailbox,
      throwsA(
        isA<ChatConnectionException>().having(
          (e) => e.code,
          '相关性',
          'realtime_response_mismatch',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    socket.receive(ChatFrame()..success = (Success()..kind = 'unmatched'));
    await assertion;
    await transport.dispose();
    expect(gate.actions, isEmpty);
    expect(gate.finished, 0);
    expect(gate.cancelled, 0);
  });

  test('真实发送失败仍关闭连接并返回固定错误码，不泄漏原异常', () async {
    final socket = _FakeSocket()..refuseSend = true;
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => _access(),
      socketConnector: (_, _) async {
        scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
        return socket;
      },
    );
    await expectLater(
      transport.fetchMailbox(),
      throwsA(
        isA<ChatConnectionException>().having(
          (e) => e.code,
          '固定发送失败',
          'realtime_send_failed',
        ),
      ),
    );
    await transport.dispose();
    expect(socket.closed, isTrue);
    expect(socket.sent, isEmpty);
  });

  test('会员预留拒绝时仍能连接和收普通消息，发送附件被拒绝', () async {
    final gate = _ResourceGate()..reject = true;
    final socket = _FakeSocket();
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => ChatAccessFixture(
        realtimeUrl: _access().realtimeUrl,
        accessToken: 'signed-token',
        expiresAtMillis: _access().expiresAtMillis,
        resources: gate,
      ),
      socketConnector: (_, _) async {
        scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
        return socket;
      },
    );
    addTearDown(transport.dispose);
    await transport.connect();
    final mailbox = transport.fetchMailbox();
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.single.hasSyncMessages(), isTrue);
    socket.receive(ChatFrame()..messageBatch = MessageBatch());
    expect((await mailbox).messages, isEmpty);
    expect(gate.actions, isEmpty);

    final directory = await Directory.systemTemp.createTemp('chat-rejected-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File('${directory.path}/attachment').writeAsBytes([1, 2, 3]);
    await expectLater(
      transport.uploadEncryptedAttachment(
        attachmentId: 'rejected-attachment',
        recipientUserIds: ['user-b'],
        cipherFile: file,
        cipherByteSize: 3,
        cipherSha256: crypto.sha256.convert([1, 2, 3]).toString(),
        createdAtMillis: DateTime.now().millisecondsSinceEpoch,
      ),
      throwsA(isA<ChatConnectionException>().having(
        (error) => error.code, '发送会员许可', 'attachment_membergate_required',
      )),
    );
    expect(gate.actions, ['attachment_begin']);
    expect(socket.sent, hasLength(1));
  });

  test('空闲26秒不发送业务Ping，连接仍可执行原邮箱命令', () async {
    final clock = FakeAsync();
    late _FakeSocket socket;
    var closed = false;
    clock.run((clock) {
      socket = _FakeSocket();
      final transport = ChatConnection(
        identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
        accessProvider: () async => _access(),
        socketConnector: (_, _) async {
          scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
          return socket;
        },
      );
      var connected = false;
      transport.connect().then((_) {
        connected = true;
      });
      clock.flushMicrotasks();
      expect(connected, isTrue);
      // FakeSocket没有网络时钟；仍验证原26秒边界，不挤占30秒总期限。 / FakeSocket does not have a network clock; it still verifies the original 26-second boundary and does not occupy the total 30-second period.
      clock.elapse(const Duration(seconds: 26));
      expect(socket.sent, isEmpty);
      expect(socket.closed, isFalse);
      ChatMailboxPage? mailbox;
      transport.fetchMailbox().then((value) {
        mailbox = value;
      });
      clock.flushMicrotasks();
      expect(socket.sent.single.whichBody(), ChatFrame_Body.syncMessages);
      socket.receive(ChatFrame()..messageBatch = MessageBatch());
      clock.flushMicrotasks();
      expect(mailbox?.messages, isEmpty);
      transport.dispose().then((_) {
        closed = true;
      });
      clock.flushMicrotasks();
    });
    // StreamController取消的系统Future在真实zone完成；只排空收尾，不推进协议时间。 / The system Future for StreamController cancellation completes in the real zone; drain only cleanup work without advancing protocol time.
    for (var turn = 0; turn < 5 && !closed; turn++) {
      await Future<void>.delayed(Duration.zero);
      clock.flushMicrotasks();
    }
    expect(closed, isTrue);
    expect(socket.closed, isTrue);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('未请求的应用层Pong继续关闭连接', () async {
    final socket = _FakeSocket();
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => _access(),
      socketConnector: (_, _) async {
        scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
        return socket;
      },
    );
    await transport.connect();
    socket.receive(ChatFrame()..pong = Pong(sentAtMillis: Int64.ONE));
    await Future<void>.delayed(Duration.zero);
    expect(socket.closed, isTrue);
    expect(transport.lastRealtimeDiagnosticCode, 'realtime_pong_unmatched');
    await transport.dispose();
  });

  test('邮箱保留完整Protobuf外层，ACK按100条分批且精确匹配回执', () async {
    final socket = _FakeSocket();
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => _access(),
      socketConnector: (_, _) async {
        scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
        return socket;
      },
    );
    await transport.connect();
    final pending = transport.fetchMailbox();
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.last.syncMessages.limit, 100);
    final message = EncryptedMessage(
      messageId: 'message-a',
      conversationId: 'conversation-a',
      senderUserId: 'user-b',
      senderDeviceId: 'device-b',
      createdAtMillis: Int64.ONE,
      deliveries: [
        EncryptedDelivery(
          recipient: Recipient(userId: 'user-a', deviceId: 'device-a'),
          openmlsCiphertext: [1, 2, 3],
        ),
      ],
    );
    socket.receive(
      ChatFrame()..messageBatch = MessageBatch(messages: [message]),
    );
    final mailbox = await pending;
    expect(
      EncryptedMessage.fromBuffer(
        mailbox.messages.single.messageBytes,
      ).writeToBuffer(),
      message.writeToBuffer(),
    );
    final ack = transport.acknowledgeMailbox(
      List.generate(205, (i) => 'message-$i'),
    );
    for (final count in [100, 100, 5]) {
      await Future<void>.delayed(Duration.zero);
      final ids = socket.sent.last.acknowledgeMessages.messageIds;
      expect(ids, hasLength(count));
      socket.receive(
        ChatFrame()..success = Success(kind: 'messages.acknowledged', ids: ids),
      );
    }
    await ack;
    await transport.dispose();
  });
  test('WSS negotiates chat and sends binary protobuf only', () async {
    final socket = _FakeSocket();
    late Uri connectedUri;
    late String connectedToken;
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => _access(),
      socketConnector: (uri, token) async {
        connectedUri = uri;
        connectedToken = token;
        scheduleMicrotask(
          () => socket.receive(
            ChatFrame()..ready = Ready(serverTimeMillis: Int64.ONE),
          ),
        );
        return socket;
      },
    );

    await transport.connect();
    expect(
      connectedUri.toString(),
      'wss://chat.example.test/api/citizenserve/chat/realtime',
    );
    expect(connectedToken, 'signed-token');
    expect(socket.sent, isEmpty);
    await transport.dispose();
  });

  test(
    'protocol without request id keeps exactly one command in flight',
    () async {
      final socket = _FakeSocket();
      final transport = ChatConnection(
        identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
        accessProvider: () async => _access(),
        socketConnector: (uri, token) async {
          scheduleMicrotask(
            () => socket.receive(
              ChatFrame()..ready = Ready(serverTimeMillis: Int64.ONE),
            ),
          );
          return socket;
        },
      );
      await transport.connect();

      final first = transport.resolveKeyPackages('user-b');
      final second = transport.resolveKeyPackages('user-c');
      await Future<void>.delayed(Duration.zero);
      expect(socket.sent, hasLength(1));
      expect(socket.sent.single.resolveKeyPackages.userId, 'user-b');

      socket.receive(ChatFrame()..keyPackageBatch = KeyPackageBatch());
      await first;
      await Future<void>.delayed(Duration.zero);
      expect(socket.sent, hasLength(2));
      expect(socket.sent.last.resolveKeyPackages.userId, 'user-c');

      socket.receive(ChatFrame()..keyPackageBatch = KeyPackageBatch());
      await second;
      await transport.dispose();
    },
  );

  test(
    'message available bypasses command queue and only emits wake event',
    () async {
      final socket = _FakeSocket();
      final events = <ChatServiceEvent>[];
      final transport = ChatConnection(
        identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
        accessProvider: () async => _access(),
        socketConnector: (uri, token) async {
          scheduleMicrotask(
            () => socket.receive(
              ChatFrame()..ready = Ready(serverTimeMillis: Int64.ONE),
            ),
          );
          return socket;
        },
      );
      final stop = await transport.connectRealtime(
        onEvent: (event) async => events.add(event),
      );
      expect(recentChatTiming(), contains(matches(
        'stage=connection_wss_ready .*device_ref=[a-f0-9]{12} .*'
        'route=/api/citizenserve/chat/realtime .*http=none',
      )));
      const outboundId = 'diagnostic-outbound';
      final outbound = EncryptedMessage(
        messageId: outboundId,
        conversationId: 'conversation-a',
        senderUserId: 'user-a',
        senderDeviceId: 'device-a',
        createdAtMillis: Int64.ONE,
        deliveries: [
          EncryptedDelivery(
            recipient: Recipient(userId: 'peer', deviceId: 'peer-device'),
            openmlsCiphertext: [4, 5, 6],
          ),
        ],
      );
      var acknowledged = false;
      final reply = transport.sendEncryptedMessage(
        messageId: outboundId,
        messageBytes: outbound.writeToBuffer(),
        recipientUserId: 'peer',
        recipientDeviceId: 'peer-device',
      ).then((result) {
        acknowledged = true;
        return result;
      });
      socket.receive(
        ChatFrame()
          ..messageAvailable = MessageAvailable(
            expiresAtMillis: Int64(2),
            message: EncryptedMessage(
              messageId: 'message-a',
              conversationId: 'conversation-a',
              senderUserId: 'peer',
              senderDeviceId: 'peer-device',
              createdAtMillis: Int64.ONE,
              deliveries: [
                EncryptedDelivery(
                  recipient: Recipient(userId: 'user-a', deviceId: 'device-a'),
                  openmlsCiphertext: [1, 2, 3],
                ),
              ],
            ),
          ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      expect(events.single, isA<ChatMessageAvailableEvent>());
      final message = (events.single as ChatMessageAvailableEvent).message;
      expect(message.messageId, 'message-a');
      expect(
        EncryptedMessage.fromBuffer(message.messageBytes).openmlsCiphertext,
        [1, 2, 3],
      );
      expect(socket.sent.where((sent) => sent.hasSyncMessages()), isEmpty);
      expect(socket.sent.single.sendMessage.message.messageId, outboundId);
      expect(acknowledged, isFalse);
      socket.receive(ChatFrame()..success = Success(
        kind: 'message.accepted', ids: [outboundId],
      ));
      expect((await reply).errorMessage, isNull);
      String ref(String id) =>
          crypto.sha256.convert(Uint8List.fromList(id.codeUnits)).toString().substring(0, 12);
      expect(recentChatTiming(), contains(matches('stage=frame_sent ref=${ref(outboundId)}')));
      expect(recentChatTiming(), contains(matches('stage=frame_received ref=${ref(message.messageId)}')));
      await stop();
      await transport.dispose();
    },
  );

  for (final wrongDevice in [false, true]) {
    test('邮箱实际拒绝错误${wrongDevice ? '设备' : '用户'}且不交付密文', () async {
      final socket = _FakeSocket();
      final transport = ChatConnection(
        identity: const ChatDevice(userId: 'local', deviceId: 'device'),
        accessProvider: () async => _access(),
        socketConnector: (_, _) async {
          scheduleMicrotask(() => socket.receive(ChatFrame()..ready = Ready()));
          return socket;
        },
      );
      final pending = transport.fetchMailbox();
      final assertion = expectLater(
        pending,
        throwsA(
          isA<ChatConnectionException>().having(
            (error) => error.code,
            'code',
            'mailbox_identity_invalid',
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      socket.receive(
        ChatFrame()
          ..messageBatch = MessageBatch(
            messages: [
              EncryptedMessage(
                messageId: 'message',
                conversationId: 'conversation',
                senderUserId: 'peer',
                senderDeviceId: 'peer-device',
                createdAtMillis: Int64.ONE,
                deliveries: [
                  EncryptedDelivery(
                    recipient: Recipient(
                      userId: wrongDevice ? 'local' : 'other',
                      deviceId: wrongDevice ? 'other' : 'device',
                    ),
                    openmlsCiphertext: [1, 2, 3],
                  ),
                ],
              ),
            ],
          ),
      );
      await assertion;
      await transport.dispose();
    });
  }
}

// 只替代HTTP边界；异常由Dart系统WebSocket真实握手检查产生。 / Only replace the HTTP boundary; the exception is generated by the real handshake check of the Dart system WebSocket.
final class _HandshakeHttpClient implements HttpClient {
  _HandshakeHttpClient(int status) : request = _HandshakeRequest(status);
  final _HandshakeRequest request;
  int requests = 0;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(method, 'GET');
    expect(url.scheme, 'https');
    requests++;
    return request;
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _HandshakeRequest implements HttpClientRequest {
  _HandshakeRequest(int status) : response = _HandshakeResponse(status);
  final _HandshakeResponse response;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _HandshakeHeaders();
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _HandshakeResponse implements HttpClientResponse {
  _HandshakeResponse(this.statusCode);
  @override
  final int statusCode;
  final socket = _RejectedSocket();
  @override
  final HttpHeaders headers = _HandshakeHeaders();
  @override
  Future<Socket> detachSocket() async => socket;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _HandshakeHeaders implements HttpHeaders {
  @override
  List<String>? operator [](String name) => null;
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RejectedSocket implements Socket {
  bool destroyed = false;
  @override
  void destroy() {
    destroyed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _ResourceGate implements ChatResourceFixture {
  bool reject = false;
  final actions = <String>[];
  int cancelled = 0;
  int finished = 0;
  @override
  Future<SquareResourceLease> reserve(
    String action, {
    AttachmentMetadata? attachment,
    int bytes = 0,
  }) async {
    actions.add(action);
    if (action == 'attachment_begin') expect(attachment, isNotNull);
    if (reject) {
      throw const ChatConnectionException('attachment_membergate_required');
    }
    return _ResourceLease(() => cancelled++, () => finished++);
  }
}

final class _ResourceLease implements SquareResourceLease {
  _ResourceLease(this.onCancel, this.onFinish);
  final void Function() onCancel;
  final void Function() onFinish;
  @override
  void sent() {}
  @override
  void finish({
    ResourceUsage? receipt,
    Map<String, String>? headers,
    bool accepted = true,
    bool uncertain = false,
  }) {
    onFinish();
  }

  @override
  void cancel() => onCancel();
}

void _runTransportConnection() {
  group(
    "transport/chat_connection_lifecycle_test",
    _registerChatConnectionLifecycle,
  );
  group("transport/chat_server_connection_test", _registerChatServerConnection);
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证聊天许可安全地址及必需WebSocket子协议。 / Verify the chat license security address and the required WebSocket sub-protocol.

final class _WrongProtocolSocket implements ChatSocket {
  final StreamController<Object?> _events = StreamController<Object?>();

  @override
  String? get protocol => null;

  @override
  Stream<Object?> get events => _events.stream;

  @override
  void add(List<int> bytes) {}

  @override
  Future<void> close() async {
    unawaited(_events.close());
  }
}

void _registerChatTransportContract() {
  test('access contract rejects paths, credentials in URL and cleartext', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final value in <String>[
      'http'
          '://chat.example.test',
      'https://user@chat.example.test',
      'https://chat.example.test/'
          'v1',
    ]) {
      expect(
        () => ChatAccess(
          realtimeUrl: Uri.parse(value),
          accessToken: 'token',
          expiresAtMillis: now + 300000,
        ).validate(now),
        throwsStateError,
      );
    }
  });

  test('missing chat subprotocol fails closed', () async {
    final transport = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => ChatAccess(
        realtimeUrl: Uri.parse(
          'wss://chat.example.test/api/citizenserve/chat/realtime',
        ),
        accessToken: 'token',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      ),
      socketConnector: (uri, token) async => _WrongProtocolSocket(),
    );
    await expectLater(
      transport.connect(),
      throwsA(isA<ChatConnectionException>()),
    );
    await transport.dispose();
  });
}

// 验证服务根、令牌和唯一WSS及同源HTTPS附件合同。 / Verify the service root, token and unique WSS and same-source HTTPS attachment contract.

ChatAccess access(
  Uri url, {
  String token = 'test-token',
  int expires = 200000,
}) =>
    ChatAccess(realtimeUrl: url, accessToken: token, expiresAtMillis: expires);

void _registerSecurity() {
  test('唯一服务入口拒绝明文、WSS 根和相对地址', () {
    for (final url in [
      Uri.parse(
        'http'
        '://chat.example.com',
      ),
      Uri.parse(
        'ws'
        '://chat.example.com',
      ),
      Uri.parse('wss://chat.example.com'),
      Uri.parse('/chat'),
      Uri.parse('https:///chat'),
    ]) {
      expect(() => access(url).validate(1000), throwsStateError);
    }
  });

  test('服务根拒绝账户信息、业务路径、查询和片段', () {
    for (final url in [
      Uri.parse('https://user:password@chat.example.com'),
      Uri.parse('https://chat.example.com/chat'),
      Uri.parse('https://chat.example.com?token=value'),
      Uri.parse('https://chat.example.com/#fragment'),
      Uri.parse('wss://user@chat.example.com/api/citizenserve/chat/realtime'),
      Uri.parse(
        'wss://chat.example.com/api/citizenserve/chat/realtime?token=value',
      ),
      Uri.parse(
        'wss://chat.example.com/api/citizenserve/chat/realtime#fragment',
      ),
      Uri.parse('wss://chat.example.com/api/citizenserve/chat/other'),
    ]) {
      expect(() => access(url).validate(1000), throwsStateError);
    }
  });

  test('空令牌、带空白令牌和即将过期凭据均拒绝', () {
    final url = Uri.parse(
      'wss://chat.example.com/api/citizenserve/chat/realtime',
    );
    for (final token in [
      '',
      'invalid token',
      'invalid\ntoken',
      '令牌',
      'a' * (16384 + 1),
    ]) {
      expect(() => access(url, token: token).validate(1000), throwsStateError);
    }
    expect(() => access(url, expires: 61000).validate(1000), throwsStateError);
    expect(() => access(url, expires: 61001).validate(1000), returnsNormally);
  });

  test('网络端点拒绝非加密协议', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse(
          'http'
          '://example.com',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
    expect(
      (ChatAccess(
        realtimeUrl: Uri.parse(
          'wss://example.com/api/citizenserve/chat/realtime',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      )..validate(now)).realtimeUrl.scheme,
      'wss',
    );
    expect(
      (ChatAccess(
        realtimeUrl: Uri.parse(
          'wss://example.com/api/citizenserve/chat/realtime',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      )..validate(now)).attachmentChunkUrl('owner-a', 'attachment-a', 0).scheme,
      'https',
    );
  });

  test('完整WSS控制入口与同origin HTTPS分块是唯一公开地址合同', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final access = ChatAccess(
      realtimeUrl: Uri.parse(
        'wss://chat.example.test/api/citizenserve/chat/realtime',
      ),
      accessToken: 'opaque-token',
      expiresAtMillis: now + 120000,
    );
    access.validate(now);
    expect(
      access.attachmentChunkUrl('owner-a', 'attachment-a', 3).toString(),
      'https://chat.example.test/api/citizenserve/chat/attachments/owner-a/attachment-a/chunks/3',
    );
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse('wss://chat.example.test/realtime'),
        accessToken: 'opaque-token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
  });

  test('network endpoints fail closed unless encrypted', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse(
          'ws'
          '://chat.example.test',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse(
          'http'
          '://chat.example.test',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
  });

  test('附件传输地址只允许HTTPS', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(
      (ChatAccess(
        realtimeUrl: Uri.parse(
          'wss://objects.example.com/api/citizenserve/chat/realtime',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      )..validate(now)).attachmentChunkUrl('owner-a', 'attachment-a', 0).scheme,
      'https',
    );
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse(
          'http'
          '://objects.example.com',
        ),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
    expect(
      () => ChatAccess(
        realtimeUrl: Uri.parse('https://user@example.com'),
        accessToken: 'token',
        expiresAtMillis: now + 120000,
      ).validate(now),
      throwsStateError,
    );
  });
}

void _runTransportSecurity() {
  group(
    "transport/chat_transport_contract_test",
    _registerChatTransportContract,
  );
  group("transport/security_test", _registerSecurity);
}

void main() {
  test('私聊组阶段与开发诊断报告都保留固定首错和脱敏耗时', () {
    const id = 'synthetic-direct-group-reference';
    final logs = <String>[];
    final previous = debugPrint;
    addTearDown(() => debugPrint = previous);
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    chatMessageTrace(
      id,
      'direct_key_package_roundtrip',
      'key_package_unavailable',
      elapsedMicros: 2700,
    );
    chatMessageTrace(
      id,
      'direct_commit_roundtrip',
      'sensitive fixture text',
      elapsedMicros: 950,
    );
    final rows = recentChatTiming()
        .skip(recentChatTiming().length - 2)
        .toList();
    expect(logs.first, contains('code=key_package_unavailable'));
    expect(logs.last, contains('code=operation_failed'));
    expect(rows.first, contains('elapsed_us=2700'));
    expect(rows.last, contains('elapsed_us=950'));
    expect(rows.first, contains('code=key_package_unavailable'));
    expect(rows.last, contains('code=operation_failed'));
    final refOf = RegExp(r'\bref=([a-f0-9]{12})\b');
    expect(refOf.firstMatch(rows.first)?.group(1), isNotNull);
    expect(
      refOf.firstMatch(rows.first)?.group(1),
      refOf.firstMatch(rows.last)?.group(1),
    );
    expect(rows.join(), isNot(contains(id)));
    expect(rows.join(), isNot(contains('sensitive fixture text')));
    expect(logs.join(), isNot(contains('sensitive fixture text')));
  });
  group('transport connection', _runTransportConnection);
  group('transport security', _runTransportSecurity);
}
