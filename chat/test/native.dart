// 加载真实 MLS 原生库并装配设备、联系人和媒体测试夹具。

import 'package:citizen_system/auth.dart' show ChatDevice, MlsAuthenticationRequest, MlsErrorCode, MlsException;
import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:citizen_chat/chat.dart' show ChatGroupFlow;
import 'package:citizen_chat/frame.dart' as frame;
import 'package:citizen_chat/transport.dart';
import 'package:citizen_storage/core.dart';
import 'package:citizen_storage/chat.dart'
    show
        ChatIsar,
        ChatBindingFenceEntityByIndex,
        ChatMessageEntityByIndex,
        ChatMessageEntityQueryFilter,
        GetChatBindingFenceEntityCollection,
        GetChatMessageEntityCollection;
import 'package:crypto/crypto.dart' as crypto;
import 'package:fixnum/fixnum.dart';
import 'package:isar_community/isar.dart';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_chat/message.dart';
import 'package:citizen_chat/store.dart';
import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/mls.dart';
import 'package:flutter_test/flutter_test.dart';

// 加载本轮真实MLS原生库，装配设备和通讯录传输测试。 / Load this round of real MLS native library, assemble equipment and address book transmission test.

bool _probed = false;

/// 真实MLS回归必须加载本轮App内部MLS原生库；缺件使套件失败，不允许跳过。 / Real MLS regression testing must load the MLS native library inside this round of App; missing parts make the suite fail and are not allowed to skip.
void requireMlsTestLibrary() {
  if (_probed) return;
  MlsCrypto();
  _probed = true;
}

MlsAuthenticationRequest createAuthenticationRequest({
  String origin = 'https://api.example.test',
  String target = '/auth/session',
  String method = 'POST',
  String? challenge,
  int? expiry,
  List<int> body = const [1, 2, 3],
}) => MlsAuthenticationRequest(
  tokenPurpose: 'device',
  serviceOrigin: origin,
  nonceId: challenge ?? '0x${List.filled(32, '22').join()}',
  expiresAt: expiry ?? DateTime.now().millisecondsSinceEpoch + 120000,
  httpMethod: method,
  requestTarget: target,
  bodyBytes: body,
);

class TestMlsDevice {
  TestMlsDevice(this.store, this.identity, this.root);
  final MlsStateStore store;
  final ChatDevice identity;
  final Directory root;
  MlsCrypto get crypto => MlsCrypto(identity: identity, stateStore: store);
  MlsAttachment attachment({
    MlsStateStore? state,
    Future<void> Function()? current,
  }) => MlsAttachment(
    crypto: MlsCrypto(identity: identity, stateStore: state ?? store),
    store: state ?? store,
    identity: identity,
    protectedRoot: root,
    mutate: <T>(operation) => operation(),
    requireCurrent: current ?? () async {},
  );
}

Future<TestMlsDevice> createTestMlsDevice(
  Directory parent,
  String name, {
  String cid = 'CID-A',
}) async {
  final root = await Directory('${parent.path}/$name').create();
  final store = MlsStateStore(root, ownerUserId: cid);
  return TestMlsDevice(store, await store.prepareIdentity(), root);
}

ChatContent createTestMediaContent(
  MlsAttachmentDescriptor d,
  int bytes, {
  String id = 'file-1',
}) => ChatContent.media(
  kind: ChatMessageKind.file,
  attachmentId: id,
  fileName: 'source.bin',
  mime: 'application/octet-stream',
  byteSize: bytes,
  attachmentChatEpoch: 1,
  attachmentGroupId: d.groupId,
  attachmentWelcome: base64UrlEncode(d.welcome).replaceAll('=', ''),
  attachmentMemberIdentities: d.members,
  senderIdentity: d.sender,
  attachmentChunkCount: d.chunkCount,
  plainSha256: d.plainSha256,
  cipherByteSize: d.cipherByteSize,
  cipherSha256: d.cipherSha256,
);

ChatContent copyTestMediaContent(
  ChatContent c, {
  String? cipherSha256,
  int? cipherByteSize,
  List<String>? members,
}) => ChatContent.media(
  kind: c.kind,
  attachmentId: c.attachmentId!,
  fileName: c.fileName!,
  mime: c.mime!,
  byteSize: c.byteSize!,
  attachmentChatEpoch: c.attachmentChatEpoch!,
  attachmentGroupId: c.attachmentGroupId!,
  attachmentWelcome: c.attachmentWelcome!,
  attachmentMemberIdentities: members ?? c.attachmentMemberIdentities!,
  senderIdentity: c.senderIdentity!,
  attachmentChunkCount: c.attachmentChunkCount!,
  plainSha256: c.plainSha256!,
  cipherByteSize: cipherByteSize ?? c.cipherByteSize!,
  cipherSha256: cipherSha256 ?? c.cipherSha256!,
);

Future<Directory> createMlsTestDirectory() async {
  final temp = await Directory.systemTemp.createTemp('mls_attachment_');
  final dir = Directory(await temp.resolveSymbolicLinks());
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

class TestContactRelay {
  final group = '11' * 16;
  final eligible = <String>{};
  final packages = <String, String>{};
  final queues = <String, List<Map<String, dynamic>>>{};
  final receipts = <String, Map<String, Object?>>{};
  List<String> members = [];
  Map<String, dynamic>? pending;
  String? creator;
  int revision = 0;
  int serial = 0;
  bool loseCommitReply = false;
  String? rejectNextAckFor;
  bool busy = false;
  // 仅导出真实HTTP字段，夹具内部设备归属不混入服务响应。 / Only the real HTTP field is exported, and the fixtures internal device attribution is not mixed into the service response.
  Map<String, dynamic> _pendingView() => {
    for (final key in ['op_id', 'op_kind', 'target_devices', 'group_rev'])
      key: pending![key],
  };

  Future<Map<String, dynamic>> call(
    String device,
    Map<String, Object?> request,
  ) async {
    switch (request['action']) {
      case 'publish':
        creator ??= device;
        eligible.add(device);
        packages[device] = request['key_package'] as String;
        return {'is_ok': true};
      case 'state':
        return {
          'is_ok': true,
          'group_id': group,
          'group_rev': revision,
          'creator_device': creator,
          'member_devices': members.toList(),
          'eligible_device_ids': eligible.toList(),
          'key_packages': packages.entries
              .where((entry) => eligible.contains(entry.key))
              .map(
                (entry) => {'device_id': entry.key, 'key_package': entry.value},
              )
              .toList(),
          'messages': List<Map<String, dynamic>>.from(queues[device] ?? []),
          'pending': pending?['device'] == device ? _pendingView() : null,
          'busy': busy || (pending != null && pending?['device'] != device),
        };
      case 'reserve':
        if (pending != null && pending!['device'] != device) {
          throw StateError('busy');
        }
        pending ??= {
          'op_id': (++serial).toRadixString(16).padLeft(32, '0'),
          'op_kind': request['op_kind'],
          'group_rev': revision,
          'target_devices': request['target_devices'],
          'device': device,
        };
        return {'is_ok': true, ..._pendingView()};
      case 'commit':
        final operation = request['op_id'] as String;
        if (!receipts.containsKey(operation)) {
          if (pending?['op_id'] != operation) {
            throw StateError('conflict');
          }
          receipts[operation] = Map<String, Object?>.from(request);
          revision++;
          members = (request['member_devices'] as List).cast<String>();
          var index = 0;
          for (final value in request['messages'] as List) {
            final message = (value as Map).cast<String, dynamic>();
            for (final recipient
                in (message['device_ids'] as List).cast<String>()) {
              (queues[recipient] ??= []).add({
                'op_id': operation,
                'message_type': message['message_type'],
                'mls_message': message['mls_message'],
                'sender_device': device,
                'mail_seq': revision * 2 + index,
              });
            }
            index++;
          }
          pending = null;
        }
        if (loseCommitReply) {
          loseCommitReply = false;
          throw StateError('synthetic lost reply');
        }
        return {'is_ok': true, 'group_rev': revision};
      case 'ack':
        if (rejectNextAckFor == device &&
            request['message_type'] == 'application') {
          rejectNextAckFor = null;
          throw StateError('synthetic ack not delivered');
        }
        queues[device]?.removeWhere(
          (message) =>
              message['op_id'] == request['op_id'] &&
              message['message_type'] == request['message_type'],
        );
        return {'is_ok': true};
    }
    throw StateError('unexpected action');
  }
}

/// Opt-in 的满员测试使用单独的工作目录。退出后可用原目录恢复。
void registerFullGroupAcceptance() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final environment = Platform.environment;
  final timingProbe = environment['CITIZEN_CHAT_TIMING_PROBE'] == '1';
  test(timingProbe ? '群聊双向分段计时夹具' : '1954 人群聊双向七类独立验收', () async {
    final directory = Directory(environment['CITIZEN_CHAT_BATCH_DIR']!);
    final checkpoint = File('${directory.path}/receipts.jsonl');
    if (timingProbe && await checkpoint.exists()) {
      throw const FormatException('fixture_timing_directory_reused');
    }
    await directory.create(recursive: true);
    final journal = _BatchJournal(checkpoint);
    final storeDirectory = await Directory('${directory.path}/client').create();
    IsarCoreBootstrap.debugTestDirectoryOverride = storeDirectory.path;
    await IsarCoreBootstrap.ensureTestCoreInitialized();
    final bridge = await _BatchWorker.start(environment);
    try {
      await _GroupAcceptance(directory, journal, bridge, environment)
          .run(timingProbe: timingProbe);
    } catch (error) {
      journal.firstError('batch', _batchCode(error));
      rethrow;
    } finally {
      await bridge.close();
      journal.close();
      IsarCoreBootstrap.debugTestDirectoryOverride = null;
    }
  }, timeout: Timeout.none);
}

String _batchCode(Object error) => error is ChatConnectionException
    ? error.code
    : error is TimeoutException
    ? 'fixture_timeout'
    : error.runtimeType.toString();

int _batchNow() => DateTime.now().millisecondsSinceEpoch;

class _BatchJournal {
  _BatchJournal(File file) : _output = file.openSync(mode: FileMode.append) {
    final bytes = file.readAsBytesSync();
    final end = bytes.lastIndexOf(10) + 1;
    if (end != bytes.length) _output.truncateSync(end);
    for (final line in const LineSplitter().convert(
      utf8.decode(bytes.sublist(0, end)),
    )) {
      if (line.isEmpty) continue;
      final value = (jsonDecode(line) as Map).cast<String, dynamic>();
      _rows[value['id'] as String] = value;
    }
  }

  final RandomAccessFile _output;
  final _rows = <String, Map<String, dynamic>>{};

  Map<String, dynamic>? operator [](String id) => _rows[id];
  bool has(String id) => _rows.containsKey(id);

  int _pendingReceipts = 0;

  void put(String id, Map<String, Object?> fields, {bool deferReceiptFlush = false}) {
    final row = <String, dynamic>{'id': id, ...?_rows[id], ...fields};
    _output.writeStringSync('${jsonEncode(row)}\n');
    if (!deferReceiptFlush || ++_pendingReceipts >= 32) {
      _output.flushSync();
      _pendingReceipts = 0;
    }
    _rows[id] = row;
  }

  void firstError(String id, String code) {
    if (_rows['error/$id'] == null) {
      put('error/$id', {'code': code, 'at_ms': _batchNow()});
      print('group_acceptance first_error item=$id code=$code');
    }
  }

  void close() {
    _output.flushSync();
    _output.closeSync();
  }
}

class _BatchMailboxAcks {
  static const limit = int.fromEnvironment('CITIZEN_CHAT_ACK_LIMIT', defaultValue: 16);
  final _waiting = Queue<({Future<void> Function() acknowledge, Map<String, Object?> timing})>();
  final _active = <Future<void>>{};
  (Object, StackTrace)? _failure;
  int peak = 0;

  void add(Map<String, Object?> timing, Future<void> Function() acknowledge) {
    timing['ack_enqueued_ms'] = _batchNow();
    timing['ack_active_at_enqueue'] = _active.length;
    _waiting.addLast((acknowledge: acknowledge, timing: timing));
    _start();
  }

  void _start() {
    while (_active.length < limit && _waiting.isNotEmpty) {
      final (:acknowledge, :timing) = _waiting.removeFirst();
      timing['ack_granted_ms'] = _batchNow();
      late final Future<void> task;
      task = Future<void>.microtask(acknowledge).catchError((Object error, StackTrace stack) {
        _failure ??= (error, stack);
      }).whenComplete(() {
        _active.remove(task);
        _start();
      });
      _active.add(task);
      if (_active.length > peak) peak = _active.length;
    }
  }

  Future<void> drain() async {
    while (_active.isNotEmpty) {
      await Future.wait(_active);
    }
    if (_failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}

class _BatchWorker {
  _BatchWorker(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            final row = (jsonDecode(line) as Map).cast<String, dynamic>();
            final completer = _pending.remove(row['id']);
            final error = row['error'];
            if (error is String) {
              completer?.completeError(ChatConnectionException(error));
            } else {
              completer?.complete(row['value']);
            }
          },
          onDone: () {
            _closed = true;
            for (final completer in _pending.values) {
              completer.completeError(
                const ChatConnectionException('fixture_worker_closed'),
              );
            }
            _pending.clear();
          },
        );
    _process.stderr.transform(utf8.decoder).listen(stderr.write);
  }

  static Future<_BatchWorker> start(Map<String, String> env) async {
    final process = await Process.start(env['PRODUCT_TEST_NODE']!, [
      env['PRODUCT_TEST_CHAT_ENTRY']!,
      '',
      env['PRODUCT_TEST_CHAT_WASM']!,
    ]);
    return _BatchWorker(process);
  }

  final Process _process;
  final _pending = <int, Completer<dynamic>>{};
  int _serial = 0;
  bool _closed = false;

  Future<dynamic> call(String op, [Map<String, Object?> args = const {}]) {
    if (_closed) throw const ChatConnectionException('fixture_worker_closed');
    final id = ++_serial;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    _process.stdin.writeln(jsonEncode({'id': id, 'op': op, ...args}));
    return completer.future;
  }

  Future<void> close() async {
    await _process.stdin.close();
    final exit = await _process.exitCode;
    if (exit != 0) throw const ChatConnectionException('fixture_worker_exit');
  }
}

class _BatchAckTrace {
  _BatchAckTrace(this.message);

  final String message;
  final clock = Stopwatch()..start();
  int? sentUs;
  int? receivedUs;
  Map? workerTiming;
  bool reopened = false;

  Map<String, Object?> finish() {
    final completed = clock.elapsedMicroseconds;
    final sent = sentUs;
    final received = receivedUs;
    final worker = workerTiming;
    if (sent == null || received == null || worker == null) {
      throw StateError('fixture_ack_trace_missing');
    }
    final workerUs = worker['worker_us'] as int;
    return {
      'app_before_send_us': sent,
      'bridge_us': received - sent - workerUs,
      'worker_us': workerUs,
      'mailbox_sql_us': worker['mailbox_sql_us'],
      'mailbox_sql_calls': worker['mailbox_sql_calls'],
      'app_after_receive_us': completed - received,
      'elapsed_us': completed,
      'reopened': reopened,
    };
  }
}

class _BatchSocket implements ChatSocket {
  _BatchSocket(this.worker, this.id, this.device, this.currentAck);
  final _BatchWorker worker;
  final String id;
  final String device;
  final _BatchAckTrace? Function() currentAck;
  final _messages = StreamController<Object?>();
  @override
  String get protocol => 'chat';
  @override
  Stream<Object?> get events => _messages.stream;

  void ready() {
    _messages.add(
      frame.ChatFrame(ready: frame.Ready(serverTimeMillis: Int64(_batchNow())))
          .writeToBuffer(),
    );
  }

  @override
  void add(List<int> bytes) {
    final candidate = currentAck();
    _BatchAckTrace? trace;
    if (candidate != null) {
      final sent = candidate.clock.elapsedMicroseconds;
      final request = frame.ChatFrame.fromBuffer(bytes);
      if (request.hasAcknowledgeMessages() &&
          request.acknowledgeMessages.messageIds.length == 1 &&
          request.acknowledgeMessages.messageIds.single == candidate.message) {
        candidate.sentUs = sent;
        trace = candidate;
      }
    }
    unawaited(() async {
      try {
        final reply = await worker.call('frame', {
          'socket': id,
          'frame': base64Encode(bytes),
          if (trace != null) 'ack_timing': {'device': device, 'message': trace.message},
        });
        final timing = trace == null ? null : reply as Map;
        final frames = (timing == null ? reply : timing['frames']) as List;
        for (final value in frames.cast<String>()) {
          if (_messages.isClosed) break;
          final data = base64Decode(value);
          if (trace != null) {
            final response = frame.ChatFrame.fromBuffer(data);
            if (response.hasSuccess() &&
                response.success.kind == 'messages.acknowledged' &&
                response.success.ids.contains(trace.message)) {
              trace.workerTiming = timing;
              trace.receivedUs = trace.clock.elapsedMicroseconds;
            }
          }
          _messages.add(data);
        }
      } catch (error, stack) {
        if (!_messages.isClosed) _messages.addError(error, stack);
      }
    }());
  }

  @override
  Future<void> close() async {
    await _messages.close();
    await worker.call('close', {'socket': id});
  }
}

class _BatchHttp implements ChatHttpAdapter {
  _BatchHttp(this.worker);
  final _BatchWorker worker;
  void Function()? interrupt;

  Future<ChatHttpResponse> _request(
    Uri uri,
    String token,
    String method, {
    List<int>? bytes,
    String? digest,
  }) async {
    if (uri.scheme != 'https')
      throw const ChatConnectionException('fixture_transport_invalid');
    final result = await worker.call('http', {
      'path': uri.path,
      'token': token,
      'method': method,
      if (bytes != null) 'body': base64Encode(bytes),
      if (digest != null) 'digest': digest,
    }) as Map;
    return ChatHttpResponse(
      statusCode: result['status'] as int,
      body: result['file'] is String
          ? await File(result['file'] as String).readAsBytes()
          : base64Decode(result['body'] as String),
      headers: (result['headers'] as Map).cast<String, String>(),
    );
  }

  @override
  Future<ChatHttpResponse> putChunk({
    required Uri uri,
    required String bearerToken,
    required Uint8List body,
    required String cipherSha256,
  }) async {
    final response = await _request(
      uri,
      bearerToken,
      'PUT',
      bytes: body,
      digest: cipherSha256,
    );
    if (response.statusCode == 204 &&
        uri.pathSegments.contains('attachments') &&
        interrupt != null) {
      final callback = interrupt!;
      interrupt = null;
      callback();
      throw const ChatConnectionException('fixture_upload_reply_lost');
    }
    return response;
  }

  @override
  Future<ChatHttpResponse> getChunk({
    required Uri uri,
    required String bearerToken,
    required int maximumBytes,
  }) => _request(uri, bearerToken, 'GET');

  @override
  Future<void> dispose() async {}
}

// 每台收件设备在本机隔离执行原生验证，避免测试主线程串行承担全部设备工作。
class _BatchCrypto extends MlsCrypto {
  _BatchCrypto(TestMlsDevice device, [this.timing])
    : path = device.store.path,
      actor = device.identity,
      super(identity: device.identity, stateStore: device.store);

  static final _id = Object();
  final String path;
  final ChatDevice actor;
  final Map<String, Object?>? timing;

  @override
  Future<T> withMessage<T>(String id, Future<T> Function() action) =>
      runZoned(() => super.withMessage(id, action), zoneValues: {_id: id});

  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) async {
    final id = Zone.current[_id] as String;
    final storePath = path;
    final identity = actor;
    final measure = timing != null;
    final result = await Isolate.run(() async {
      final store = MlsStateStore(
        Directory(storePath),
        ownerUserId: identity.userId,
      );
      final crypto = MlsCrypto(identity: identity, stateStore: store);
      final started = measure ? _batchNow() : 0;
      final elapsed = measure ? (Stopwatch()..start()) : null;
      final result = await crypto.withMessage(id, () => crypto.groupProcess(wire));
      return (result, started, measure ? _batchNow() : 0, elapsed?.elapsedMicroseconds);
    });
    timing?.addAll({'mls_start_ms': result.$2, 'mls_end_ms': result.$3, 'mls_elapsed_us': result.$4});
    return result.$1;
  }

  @override
  Future<void> acknowledgeMessage(String id) {
    final storePath = path;
    final user = actor.userId;
    return Isolate.run(() => MlsStateStore(Directory(storePath), ownerUserId: user).acknowledge(id));
  }
}

class _BatchStore extends ChatStore {
  _BatchStore(this.timing);
  final Map<String, Object?> timing;

  @override
  Future<void> saveIncomingGroupMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required frame.EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  }) async {
    timing['store_writes'] = (timing['store_writes'] as int? ?? 0) + 1;
    timing['store_start_ms'] = _batchNow();
    final elapsed = Stopwatch()..start();
    await super.saveIncomingGroupMessage(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
      message: message,
      messageBytes: messageBytes,
      messageKind: messageKind,
      plaintext: plaintext,
    );
    timing['store_elapsed_us'] = elapsed.elapsedMicroseconds;
    timing['store_end_ms'] = _batchNow();
  }
}

Future<void> _openBatchAttachment(
  String root,
  ChatDevice identity,
  ChatContent content,
  String cipher,
  String sidecar,
  String output,
) => Isolate.run(() async {
  final dir = Directory(root);
  final store = MlsStateStore(dir, ownerUserId: identity.userId);
  final device = TestMlsDevice(store, identity, dir);
  await device.attachment().open(
    content: content,
    cipher: File(cipher),
    groupSidecar: File(sidecar),
    target: File(output),
  );
});

class _BatchDevice {
  _BatchDevice(this.device, this.connection, this.account, this.binding);
  final TestMlsDevice device;
  final ChatConnection connection;
  final String account;
  final ChatBindingFenceToken binding;
  _BatchAckTrace? ackTrace;
  late _BatchHttp Function() adapter;
  String get cid => device.identity.userId;
  String get id => device.identity.deviceId;
  String get member => '$cid:$id';
  File file(String name) => File('${device.root.path}/$name');
}

class _GroupAcceptance {
  _GroupAcceptance(this.directory, this.journal, this.worker, this.environment);
  final Directory directory;
  final _BatchJournal journal;
  final _BatchWorker worker;
  final Map<String, String> environment;
  final store = ChatStore();
  static const _size = 1954;
  static const _group = 'grp:CN220-CTZN2-500000000-2026:full-batch';
  late List<_BatchDevice> devices;

  Future<void> run({required bool timingProbe}) async {
    final count = timingProbe ? 66 : _size;
    if (_BatchMailboxAcks.limit != 16 && _BatchMailboxAcks.limit != 32) {
      throw const FormatException('fixture_invalid_ack_limit');
    }
    if (!journal.has('batch/start'))
      journal.put('batch/start', {'at_ms': _batchNow(), 'size': count, 'ack_limit': _BatchMailboxAcks.limit});
    devices = await _parallel(List.generate(count, (i) => i), 24, _enroll);
    journal.put('batch/enrolled', {
      'at_ms': _batchNow(),
      'devices': devices.length,
    });
    print('group_acceptance registered=${devices.length}');
    await _bootstrap();
    if (timingProbe) {
      for (var sample = 0; sample < 2; sample++) {
        final loseAckReceipt = sample == 1;
        for (var direction = 0; direction < 2; direction++) {
          await _sample('$direction/text/$sample', devices[direction], 'text', sample,
              loseAckReceipt: loseAckReceipt);
        }
        for (var direction = 0; direction < 2; direction++) {
          final slot = '$direction/text/$sample';
          final receivers = devices.where((device) => device != devices[direction]).toList();
          final queue = journal['queue/$slot']!;
          expect(queue['peak'], inInclusiveRange(1, 48));
          expect(queue['ack_peak'], inInclusiveRange(1, _BatchMailboxAcks.limit));
          final entries = (queue['entries'] as List).cast<Map<String, Object?>>();
          expect(entries.map((entry) => entry['recipient']), unorderedEquals(
            receivers.map((device) => device.cid),
          ));
          final pages = journal._rows.entries.where((row) => row.key.startsWith('page/$slot/'));
          expect(pages.where((row) => row.value['advanced'] == true), hasLength(2));
          expect(pages.where((row) => row.value['finished'] == true), hasLength(1));
          for (final page in pages) {
            expect(page.value['page_elapsed_us'], isA<int>());
          }
          for (final (index, entry) in entries.indexed) {
            final receipt = journal['receipt/$slot/${entry['recipient']}']!;
            expect(receipt['mailbox_ack'], isTrue);
            final timing = receipt['timing'] as Map;
            expect(timing['store_writes'], 1);
            final retry = loseAckReceipt && entry['recipient'] == receivers.first.cid;
            expect(timing['ack_attempts'], retry ? 2 : 1);
            expect(timing['ack_first_error'], retry ? 'fixture_ack_reply_lost' : null);
            final ackPhases = (timing['ack_phases'] as List).cast<Map<String, Object?>>();
            expect(ackPhases, hasLength(retry ? 2 : 1));
            for (final phases in ackPhases) {
              final components = [
                for (final field in ['app_before_send_us', 'bridge_us', 'worker_us', 'app_after_receive_us'])
                  phases[field] as int,
              ];
              expect(components, everyElement(greaterThanOrEqualTo(0)));
              expect(components.reduce((a, b) => a + b), phases['elapsed_us']);
              expect(phases['mailbox_sql_calls'], 2);
              expect(phases['mailbox_sql_us'], inInclusiveRange(0, phases['worker_us'] as int));
            }
            for (final field in ['fetch_elapsed_us', 'mls_elapsed_us', 'store_elapsed_us', 'ack_elapsed_us']) {
              expect(timing[field], isA<int>(), reason: field);
            }
            final order = [
              for (final field in ['visible_ms', 'ready_ms', 'admitted_ms',
                'pre_read_start_ms', 'pre_read_end_ms', 'fetch_start_ms', 'fetch_end_ms',
                'mls_start_ms', 'mls_end_ms', 'store_start_ms', 'store_end_ms', 'verified_ms'])
                timing[field] as int,
              entry['released_ms'] as int,
              timing['ack_enqueued_ms'] as int,
              timing['ack_granted_ms'] as int,
              timing['ack_start_ms'] as int,
              timing['ack_end_ms'] as int,
              entry['checkpoint_end_ms'] as int,
            ];
            expect(order, orderedEquals([...order]..sort()));
            expect(timing['ack_active_at_enqueue'], inInclusiveRange(0, _BatchMailboxAcks.limit));
            expect(timing['pre_read_end_ms'], timing['fetch_start_ms']);
            for (final field in ['previous_entry', 'woken_by']) {
              if (entry[field] case final int previous) {
                expect(previous, lessThan(index + 1), reason: field);
                expect(entries[previous - 1]['released_ms'], lessThanOrEqualTo(timing['admitted_ms']), reason: field);
              }
            }
            if (entry['previous_entry'] case final int previous) {
              expect(entries[previous - 1]['slot'], entry['slot']);
            }
            if (entry['woken_by'] case final int previous) {
              expect(entry['woken_ms'], greaterThanOrEqualTo(entries[previous - 1]['released_ms'] as int));
              expect(entry['woken_ms'], lessThanOrEqualTo(timing['admitted_ms'] as int));
            }
          }
          final message = journal['send/$slot']!['message'] as String;
          final stored = await ChatIsar.instance.read((db) => db.chatMessageEntitys
              .filter().messageIdEqualTo(message).directionEqualTo('incoming').findAll());
          expect(stored.map((row) => row.ownerUserId), unorderedEquals(receivers.map((device) => device.cid)));
          for (final receiver in receivers) {
            final inbox = await worker.call('inbox', {
              'cid': receiver.cid,
              'device': receiver.id,
              'message': message,
            }) as Map;
            expect(inbox['acknowledged'], 1);
          }
        }
      }
      final previous = journal['send/0/text/0']!['message'];
      expect(await worker.call('wait_visible', {
        'cid': devices[1].cid,
        'device': devices[1].id,
        'message': previous,
        'resume': true,
      }), isNull);
      return;
    }
    var failed = 0;
    for (var sample = 0; sample < 10; sample++) {
      for (var direction = 0; direction < 2; direction++) {
        for (final kind in [
          'text',
          'emoji',
          'audio',
          'file',
          'image',
          'video',
          'sticker',
        ]) {
          final slot = '$direction/$kind/$sample';
          final previous = journal['result/$slot'];
          if (previous != null) {
            if (previous['rejected'] != null || previous['late'] != 0) failed++;
            continue;
          }
          if (!_recordRejectedMemberAttachment(slot, direction)) {
            try {
              final late = await _sample(slot, devices[direction], kind, sample);
              if (late != 0) failed++;
              continue;
            } on ChatConnectionException catch (error) {
              if (error.code != 'forbidden' ||
                  !_recordRejectedMemberAttachment(slot, direction)) {
                rethrow;
              }
            }
          }
          failed++;
        }
      }
    }
    print(
      'group_acceptance checked=140 intended_receipts=273420 failed=$failed',
    );
    expect(failed, 0, reason: '逐条拒绝和时效见原批次回执');
  }

  bool _recordRejectedMemberAttachment(String slot, int direction) {
    // 群成员尚未获准上传时保留拒绝，不重提该附件，也不阻断其它验收样本。
    final media = journal['media/$slot'];
    if (direction != 1 ||
        journal['error/$slot']?['code'] != 'forbidden' ||
        media?['before'] == null ||
        media?['interrupted'] == true ||
        media?['uploaded'] == true ||
        journal.has('send/$slot')) {
      return false;
    }
    journal.put('result/$slot', {
      'attachment': media!['attachment'],
      'recipients': 0,
      'rejected': 'forbidden',
    });
    print('group_acceptance item=$slot received=0 rejected=forbidden');
    return true;
  }

  Future<_BatchDevice> _enroll(int index) async {
    final cid = 'CN220-CTZN2-${500000000 + index}-2026';
    final path = await Directory('${directory.path}/device/$index')
        .create(recursive: true);
    final state = MlsStateStore(path, ownerUserId: cid);
    final id = await state.prepareIdentity();
    final device = TestMlsDevice(state, id, path);
    Future<Map> access() async => await worker.call('access', {
      'cid': cid,
      'device': id.deviceId,
      'sender': index < 2,
    }) as Map;
    final published = journal['published/$index'];
    Map? first;
    final ChatBinding source;
    final ChatBindingFenceToken binding;
    if (published == null) {
      first = await access();
      source = ChatBinding(
        userId: cid,
        accountId: first['account_id'] as String,
        bindingScope: first['genesis_hash'] as String,
      );
      binding = await store.activateBindingFence(source);
    } else {
      if (published['device'] != id.deviceId) {
        throw const FormatException('fixture_device_changed');
      }
      final local = await ChatIsar.instance.read((db) =>
          db.chatBindingFenceEntitys.getByOwnerUserId(cid));
      if (local?.accountId == null || local?.bindingScope == null) {
        throw const FormatException('fixture_binding_checkpoint_missing');
      }
      source = ChatBinding(userId: cid, accountId: local!.accountId!, bindingScope: local.bindingScope!);
      binding = await store.captureBindingFenceToken(source);
    }
    final account = source.accountId;
    _BatchHttp? adapter;
    late final _BatchDevice client;
    final connection = ChatConnection(
      identity: id,
      accessProvider: () async {
        final reply = first ?? await access();
        first = null;
        return ChatAccess(
          realtimeUrl: Uri.parse(reply['realtime_url'] as String),
          accessToken: reply['access_token'] as String,
          expiresAtMillis: reply['expires_at'] as int,
          groupWireCache: Directory('${path.path}/group_wire'),
        );
      },
      socketConnector: (_, token) async {
        if (client.ackTrace case final trace?) trace.reopened = true;
        final socketId =
            await worker.call('open', {'cid': cid, 'token': token}) as String;
        final socket = _BatchSocket(worker, socketId, id.deviceId, () => client.ackTrace);
        socket.ready();
        return socket;
      },
      httpAdapterFactory: () {
        adapter = _BatchHttp(worker);
        return adapter!;
      },
    );
    client = _BatchDevice(device, connection, account, binding);
    if (published == null) {
      final packagePath = File('${path.path}/package.json');
      final frame.KeyPackage package;
      if (await packagePath.exists()) {
        package = frame.KeyPackage.fromBuffer(
          base64Decode(await packagePath.readAsString()),
        );
      } else {
        final generated = await device.crypto.createKeyPackage(id);
        package = frame.KeyPackage(
          userId: cid,
          deviceId: id.deviceId,
          keyPackageRef: generated.keyPackageRef,
          keyPackage: generated.keyPackageBytes,
          cipherSuite: generated.cipherSuite,
          notBefore: Int64(generated.notBeforeMillis),
          notAfter: Int64(generated.notAfterMillis),
          lastResort: generated.lastResort,
        );
        await packagePath.writeAsString(
          base64Encode(package.writeToBuffer()),
          flush: true,
        );
      }
      await connection.publishKeyPackage(
        MlsKeyPackage(
          userId: cid,
          deviceId: id.deviceId,
          keyPackageRef: package.keyPackageRef,
          keyPackageBytes: package.keyPackage,
          cipherSuite: package.cipherSuite,
          notBeforeMillis: package.notBefore.toInt(),
          notAfterMillis: package.notAfter.toInt(),
          lastResort: package.lastResort,
        ),
      );
      journal.put('published/$index', {'device': id.deviceId});
    }
    if (index < 2) await connection.connect();
    client.adapter = () => adapter!;
    if ((index + 1) % 128 == 0)
      print('group_acceptance registered_through=${index + 1}');
    return client;
  }

  ChatGroupFlow<ChatBindingFenceToken> _flow(
    _BatchDevice client, {
    String? slot,
    Map<String, Object?>? timing,
  }) => ChatGroupFlow<ChatBindingFenceToken>(
    ownerUserId: client.cid,
    currentAccountId: client.account,
    userId: client.cid,
    localDeviceId: client.id,
    crypto: _BatchCrypto(client.device, timing),
    store: timing == null ? store : _BatchStore(timing),
    bindingToken: client.binding,
    submitCommit: (commit) async {
      if (client != devices.first)
        throw StateError('fixture_unexpected_commit');
      final bytes = base64Encode(commit.writeToBuffer());
      final previous = journal['group/commit'];
      if (previous != null && previous['frame'] != bytes) {
        throw const FormatException('fixture_original_commit_changed');
      }
      if (previous == null)
        journal.put('group/commit', {
          'operation': commit.operationId,
          'frame': bytes,
        });
      if (previous?['accepted'] != true) {
        await client.connection.submitCommit(commit);
        journal.put('group/commit', {'accepted': true});
      }
    },
    deliverer: (message, bytes, user, device) async {
      if (slot == null) throw StateError('fixture_missing_slot');
      journal.put('send/$slot', {
        'message': message.messageId,
        'frame': base64Encode(bytes),
      });
      return client.connection.sendEncryptedMessage(
        messageId: message.messageId,
        messageBytes: bytes,
        recipientUserId: user,
        recipientDeviceId: device,
      );
    },
  );

  Future<List<MlsKeyPackage>> _keys(
    _BatchDevice client,
    String operation, {
    bool invitation = false,
  }) async {
    final members =
        (invitation
                ? devices.skip(1).map((d) => d.cid)
                : devices.map((d) => d.member))
            .toList()
          ..sort();
    final packages = <MlsKeyPackage>[];
    var cursor = '';
    var pages = 0;
    final started = _batchNow();
    do {
      final query = frame.GroupKeyPage.create()
        ..conversationId = _group
        ..operationId = operation
        ..epoch = invitation ? Int64.ZERO : Int64.ONE
        ..invitation = invitation
        ..rosterSha256 = chatAttachmentRosterDigest(members)
        ..cursor = cursor;
      if (invitation && cursor.isEmpty) query.invitees.addAll(members);
      final page = await client.connection.resolveGroupKeyPage(query);
      pages++;
      if (page.cursor.isNotEmpty && page.cursor == cursor)
        throw const FormatException('fixture_package_cursor');
      packages.addAll(page.packages);
      cursor = page.cursor;
    } while (cursor.isNotEmpty);
    final expected = devices
        .where((item) => item != client)
        .map((item) => item.member)
        .toSet();
    final actual = packages
        .map((item) => '${item.userId}:${item.deviceId}')
        .toSet();
    if (packages.length != expected.length ||
        actual.length != expected.length ||
        !actual.containsAll(expected)) {
      throw const FormatException('fixture_key_roster_mismatch');
    }
    journal.put('keys/$operation', {
      'count': packages.length,
      'pages': pages,
      'elapsed_ms': _batchNow() - started,
    });
    if (invitation)
      print(
        'group_acceptance invitation_packages=${packages.length} pages=$pages',
      );
    return packages;
  }

  Future<void> _bootstrap() async {
    if (!journal.has('group/ready')) {
      final owner = devices.first;
      final group = await store.readGroup(owner.cid, _group);
      if (group == null || group.epoch == 0) {
        final packages = await _keys(
          owner,
          'batch-invitation',
          invitation: true,
        );
        if (group == null) {
          await _flow(owner).createGroup(
            groupId: _group,
            name: '隔离验收',
            userId: owner.cid,
            localDeviceId: owner.id,
            invitees: packages,
          );
        } else {
          await _flow(owner).addMembers(
            groupId: _group,
            actorUserId: owner.cid,
            actorDeviceId: owner.id,
            invitees: packages,
          );
        }
      }
      journal.put('group/ready', {'at_ms': _batchNow()});
      print(
        'group_acceptance commit_accepted operation=${journal['group/commit']?['operation']}',
      );
    }
    var joined = devices
        .skip(1)
        .where((d) => journal.has('welcome/${d.cid}'))
        .length;
    final expected = chatAttachmentRosterDigest(devices.map((d) => d.member));
    await _parallel(devices.skip(1).toList(), 16, (device) async {
      if (journal.has('welcome/${device.cid}')) return;
      final mailbox = await device.connection.fetchMailbox();
      final ids = <String>[];
      final crypto = _BatchCrypto(device.device);
      GroupState? state;
      try {
        state = await crypto.groupState(_group);
      } on MlsException catch (error) {
        if (error.code != MlsErrorCode.groupMissing) rethrow;
      }
      for (final item in mailbox.messages) {
        final envelope = frame.EncryptedMessage.fromBuffer(item.messageBytes);
        if (envelope.conversationId != _group) continue;
        if (state == null) {
          final welcome = mlsWireMessageFromEncryptedMessage(envelope);
          final joined = await crypto.withMessage(envelope.messageId, () => crypto.groupProcess(welcome));
          if (!joined.isApplied || joined.kind != GroupInboundKind.welcome || joined.groupId != _group ||
              joined.senderMemberIdentity != devices.first.member) {
            throw const FormatException('fixture_welcome_unverified');
          }
          state = await crypto.groupState(_group);
        }
        await crypto.acknowledgeMessage(envelope.messageId);
        ids.add(envelope.messageId);
      }
      if (state == null || state.epoch != 1 || chatAttachmentRosterDigest(state.memberIdentities) != expected) {
        throw const FormatException('fixture_welcome_incomplete');
      }
      // 壳记录是收件夹具的初始状态；实际业务消息仍走完整群收件流程。
      await store.upsertGroupShell(
        bindingToken: device.binding, ownerUserId: device.cid, currentAccountId: device.account,
        groupId: _group, groupName: '隔离验收', creatorUserId: devices.first.cid, epoch: state.epoch,
      );
      if (ids.isNotEmpty) await device.connection.acknowledgeMailbox(ids);
      journal.put('welcome/${device.cid}', {
        'epoch': state.epoch, 'acknowledged': ids, 'at_ms': _batchNow(),
      });
      if (++joined % 128 == 0) print('group_acceptance welcome_through=$joined');
    });
    print('group_acceptance welcome=${devices.length - 1}');
  }

  Future<ChatContent> _media(
    String slot,
    _BatchDevice sender,
    String kind,
    int sample,
    int started,
  ) async {
    final data = journal['media/$slot'];
    final id = crypto.sha256.convert(utf8.encode('batch/$slot')).toString();
    final cipher = sender.file('$id.cipher');
    final sidecar = sender.file('$id.roster');
    final type = switch (kind) {
      'audio' => (ChatMessageKind.audio, 'audio/mp4', 'sound.m4a'),
      'image' => (ChatMessageKind.image, 'image/png', 'image.png'),
      'video' => (ChatMessageKind.video, 'video/mp4', 'video.mp4'),
      _ => (ChatMessageKind.file, 'application/octet-stream', 'file.bin'),
    };
    final source = type.$1 == ChatMessageKind.file
        ? await sender
              .file('$id.input')
              .writeAsBytes(
                List.generate(48, (i) => (i + sample) % 256),
                flush: true,
              )
        : File(environment['CITIZEN_BATCH_${kind.toUpperCase()}']!);
    final size = await source.length();
    final cachedPayload = data?['payload'] as String?;
    final content = cachedPayload != null
        ? ChatPayloadCodec.decode(cachedPayload)
        : await sender.device.attachment().seal(
            attachmentId: id,
            byteSize: size,
            source: source,
            target: cipher,
            members: devices.map((d) => d.member).toList()..sort(),
            keyPackages: await _keys(sender, id),
            contentBuilder: (value) {
              final bytes = utf8.encode(
                jsonEncode([
                  base64UrlEncode(value.welcome).replaceAll('=', ''),
                  value.members,
                ]),
              );
              sidecar.writeAsBytesSync(bytes, flush: true);
              return ChatContent.media(
                kind: type.$1,
                attachmentId: id,
                fileName: type.$3,
                mime: type.$2,
                byteSize: size,
                attachmentChatEpoch: 1,
                attachmentGroupId: value.groupId,
                attachmentWelcome: '',
                attachmentMemberIdentities: const [],
                senderIdentity: value.sender,
                attachmentChunkCount: value.chunkCount,
                plainSha256: value.plainSha256,
                cipherByteSize: value.cipherByteSize,
                cipherSha256: value.cipherSha256,
                groupSidecar: (
                  size: bytes.length,
                  sha256: crypto.sha256.convert(bytes).toString(),
                  rosterSha256: chatAttachmentRosterDigest(value.members),
                ),
              );
            },
          );
    if (data?['payload'] == null)
      journal.put('media/$slot', {
        'attachment': id,
        'payload': ChatPayloadCodec.encode(content),
      });
    if (data?['uploaded'] != true) {
      await sender.connection.connect();
      final usage =
          journal['media/$slot']?['before'] as Map? ??
          await worker.call('usage', {'cid': sender.cid}) as Map;
      journal.put('media/$slot', {'before': usage});
      final group = (
        conversationId: _group,
        epoch: 1,
        sidecar: content.groupSidecar!,
        file: sidecar,
      );
      Future<void> upload() async {
        // 封装完成后为当前合成会话续原有限时许可，不延长产品令牌。
        await worker.call('access', {'cid': sender.cid, 'device': sender.id, 'sender': true});
        await sender.connection.uploadEncryptedAttachment(
          attachmentId: id,
          recipientUserIds: const [],
          cipherFile: cipher,
          cipherByteSize: content.cipherByteSize!,
          cipherSha256: content.cipherSha256!,
          createdAtMillis: started,
          group: group,
        );
      }
      if (journal['media/$slot']?['interrupted'] != true) {
        sender.adapter().interrupt = () =>
            journal.put('media/$slot', {'interrupted': true});
      }
      try {
        await upload();
      } on ChatConnectionException catch (error) {
        if (error.code != 'fixture_upload_reply_lost') rethrow;
        await upload();
      } finally {
        sender.adapter().interrupt = null;
      }
      final after = await worker.call('usage', {'cid': sender.cid}) as Map;
      final uploadBytes =
          (after['upload_bytes'] as int? ?? 0) -
          (usage['upload_bytes'] as int? ?? 0);
      final starts =
          (after['attachment_begins'] as int? ?? 0) -
          (usage['attachment_begins'] as int? ?? 0);
      final expected = content.cipherByteSize! + content.groupSidecar!.size;
      if (uploadBytes != expected || starts != 1)
        throw const FormatException('fixture_duplicate_charge');
      journal.put('media/$slot', {
        'uploaded': true,
        'upload_bytes': uploadBytes,
        'registration_count': starts,
      });
    }
    return content;
  }

  Future<int> _sample(
    String slot,
    _BatchDevice sender,
    String kind,
    int sample, {
    bool loseAckReceipt = false,
  }) async {
    final started = journal['start/$slot']?['at_ms'] as int? ?? _batchNow();
    if (!journal.has('start/$slot'))
      journal.put('start/$slot', {'at_ms': started});
    final media = const {'audio', 'file', 'image', 'video'}.contains(kind);
    try {
      final ChatContent? prepared = media
          ? await _media(slot, sender, kind, sample, started)
          : null;
      var sent = journal['send/$slot'];
      final resuming = sent != null;
      if (sent == null) {
        final flow = _flow(sender, slot: slot);
        final results = switch (kind) {
          'sticker' => await flow.sendGroupSticker(
            groupId: _group,
            senderUserId: sender.cid,
            senderDeviceId: sender.id,
            packId: StickerPack.packId,
            stickerId: 'grinning_face',
          ),
          'text' || 'emoji' => await flow.sendGroupText(
            groupId: _group,
            senderUserId: sender.cid,
            senderDeviceId: sender.id,
            text: kind == 'emoji' ? '😀 $sample' : '隔离验收 $slot',
          ),
          _ => await flow.sendGroupAttachmentControl(
            groupId: _group,
            senderUserId: sender.cid,
            senderDeviceId: sender.id,
            payload: ChatPayload.decode(ChatPayloadCodec.encode(prepared!)),
            createdAtMillis: started,
          ),
        };
        sent = journal['send/$slot'];
        if (sent == null || results.isEmpty)
          throw const FormatException('fixture_message_not_submitted');
        if (results.single.state != ChatMessageDeliveryState.sent) {
          throw ChatConnectionException(
            results.single.errorMessage ?? 'fixture_message_pending',
          );
        }
      }
      final message = sent['message'] as String;
      Future<Map?> job() async =>
          await worker.call('job', {'group': _group, 'message': message})
              as Map?;
      var row = await job();
      if (row == null) {
        if (sent['accepted_ms'] != null)
          throw const ChatConnectionException('fixture_accepted_job_missing');
        final packet = frame.EncryptedMessage.fromBuffer(
          base64Decode(sent['frame'] as String),
        );
        final result = await sender.connection.sendEncryptedMessage(
          messageId: message,
          messageBytes: packet.writeToBuffer(),
          recipientUserId: packet.recipientUserId,
          recipientDeviceId: packet.recipientDeviceId,
        );
        if (result.state != ChatMessageDeliveryState.sent)
          throw ChatConnectionException(
            result.errorMessage ?? 'fixture_message_pending',
          );
        row = await job();
      }
      if (row == null) throw const FormatException('fixture_group_job_missing');
      journal.put('send/$slot', {'accepted_ms': row['accepted_at']});
      var stop = false;
      var pageIndex = 0;
      final pumping = () async {
        while (!stop) {
          final current = await job();
          if (current == null || current['next_at'] == null) return;
          final until = current['next_at'] as int;
          final delay = until - _batchNow();
          if (delay > 0)
            await Future<void>.delayed(Duration(milliseconds: delay));
          if (stop) return;
          if (media) {
            await worker.call('pulse');
          } else {
            final timing = await worker.call('pulse', {'group': _group, 'message': message}) as Map;
            journal.put(
              'page/$slot/${timing['start_ms']}/${pageIndex++}',
              timing.cast<String, Object?>(),
              deferReceiptFlush: true,
            );
          }
        }
      }();
      pumping.ignore();
      try {
        final targets = devices.where((device) => device != sender).toList();
        final elapsed = media
            ? await _parallel(
                targets,
                12,
                (d) => _receiveWithRecovery(d, sender, slot, kind, message, started),
              )
            : await _receiveOrdinary(targets, sender, slot, kind, message, started,
                resuming, loseAckReceipt);
        final limit = media ? 60000 : 3000;
        final late = elapsed.where((ms) => ms > limit).length;
        final max = elapsed.reduce((a, b) => a > b ? a : b);
        journal.put('result/$slot', {
          'message': message,
          'recipients': elapsed.length,
          'maximum_ms': max,
          'late': late,
        });
        if (late != 0) journal.firstError(slot, 'delivery_deadline');
        print(
          'group_acceptance item=$slot received=${elapsed.length} maximum_ms=$max late=$late',
        );
        return late;
      } finally {
        stop = true;
        await pumping;
      }
    } catch (error) {
      journal.firstError(slot, _batchCode(error));
      rethrow;
    }
  }

  Future<List<int>> _receiveOrdinary(
    List<_BatchDevice> targets,
    _BatchDevice sender,
    String slot,
    String kind,
    String id,
    int started,
    bool resuming,
    bool loseAckReceipt,
  ) async {
    final elapsed = <int>[];
    final waiting = <_BatchDevice>[];
    for (final device in targets) {
      final saved = journal['receipt/$slot/${device.cid}'];
      if (saved?['mailbox_ack'] == true) {
        elapsed.add(saved!['elapsed_ms'] as int);
      } else {
        waiting.add(device);
      }
    }

    // 等 Worker 确认可读后再竞争接收槽，等待通知期间不占并发名额。
    final ready = Stream.fromFutures(waiting.map((device) async {
      final visible = await worker.call('wait_visible', {
        'cid': device.cid,
        'device': device.id,
        'message': id,
        'resume': resuming,
      }).timeout(
        const Duration(seconds: 180),
        onTimeout: () => throw const ChatConnectionException('fixture_recipient_timeout'),
      ) as int?;
      return (device, <String, Object?>{
        if (visible != null) 'visible_ms': visible,
        'ready_ms': _batchNow(),
      });
    }));
    final active = <Future<int>>{};
    final acks = _BatchMailboxAcks();
    final available = Queue<(int, int?)>.of(List.generate(48, (index) => (index + 1, null)));
    final entries = <Map<String, Object?>>[];
    (int, int)? wake;
    var peak = 0;
    (Object, StackTrace)? failure;
    try {
      await for (final (device, timing) in ready) {
        if (failure != null) break;
        final (slotNumber, previous) = available.removeFirst();
        final number = entries.length + 1;
        final entry = <String, Object?>{
          'recipient': device.cid,
          'slot': slotNumber,
          if (previous != null) 'previous_entry': previous,
          if (wake case (final source, final at)) ...{'woken_by': source, 'woken_ms': at},
        };
        entries.add(entry);
        wake = null;
        timing['admitted_ms'] = _batchNow();
        Future<void> Function()? acknowledge;
        late final Future<int> task;
        task = _receiveWithRecovery(
          device, sender, slot, kind, id, started,
          timing: timing,
          deferAck: (work) => acknowledge = work,
          loseAckReceipt: loseAckReceipt && identical(device, targets.first),
        )
            .then<int>((value) {
              elapsed.add(value);
              return number;
            }, onError: (Object error, StackTrace stack) {
              failure ??= (error, stack);
              return number;
            }).whenComplete(() {
              active.remove(task);
              entry['released_ms'] = _batchNow();
              available.addLast((slotNumber, number));
              if (acknowledge case final work?) {
                acks.add(timing, () async {
                  await work();
                  entry['checkpoint_end_ms'] = timing.remove('checkpoint_end_ms');
                });
              }
            });
        active.add(task);
        if (active.length > peak) peak = active.length;
        if (active.length == 48) {
          final source = await Future.any(active);
          wake = (source, _batchNow());
        }
      }
    } finally {
      await Future.wait(active);
      try {
        await acks.drain();
      } catch (error, stack) {
        failure ??= (error, stack);
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    journal.put('queue/$slot', {'peak': peak, 'ack_peak': acks.peak, 'entries': entries});
    return elapsed;
  }

  Future<int> _receiveWithRecovery(
    _BatchDevice client,
    _BatchDevice sender,
    String slot,
    String kind,
    String id,
    int started, {
    Map<String, Object?>? timing,
    void Function(Future<void> Function())? deferAck,
    bool loseAckReceipt = false,
  }) async {
    try {
      return await _receive(client, sender, slot, kind, id, started, timing, deferAck, loseAckReceipt);
    } catch (error) {
      final code = _batchCode(error);
      journal.firstError(slot, code);
      final attempt = 'receive_error/$slot/${client.cid}';
      final expiryMessage = error is StateError &&
              error.message == '聊天访问凭证不合法或即将过期'
          ? error.message
          : null;
      if (!journal.has(attempt)) journal.put(attempt, {
        'code': code,
        'at_ms': _batchNow(),
        if (expiryMessage != null) 'message': expiryMessage,
      });
      if (expiryMessage == null && !const {
        'attachment_cancelled',
        'realtime_access_timeout',
        'realtime_ready_timeout',
        'realtime_command_timeout',
        'realtime_access_expired',
        'realtime_closed',
        'realtime_socket_failed',
      }.contains(code)) {
        rethrow;
      }
      // 仅恢复原消息的接收和确认阶段。提交记录及原发起时钟保持不变。
      return _receive(client, sender, slot, kind, id, started, timing, deferAck, loseAckReceipt);
    }
  }

  Future<int> _receive(
    _BatchDevice client,
    _BatchDevice sender,
    String slot,
    String kind,
    String id,
    int started,
    Map<String, Object?>? timing,
    void Function(Future<void> Function())? deferAck,
    bool loseAckReceipt,
  ) async {
    final key = 'receipt/$slot/${client.cid}';
    final saved = journal[key];
    if (saved?['mailbox_ack'] == true) return saved!['elapsed_ms'] as int;
    if (timing == null) {
      final until = DateTime.now().add(const Duration(seconds: 180));
      while (true) {
        final receipt = await worker.call('inbox', {
          'cid': client.cid,
          'message': id,
          'device': client.id,
        }) as Map?;
        if (receipt?['ready_flag'] == 1) break;
        if (DateTime.now().isAfter(until))
          throw const ChatConnectionException('fixture_recipient_timeout');
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    final verifyDisplay = identical(client, devices[0]) || identical(client, devices[1]);
    final preReadStart = _batchNow();
    timing?.putIfAbsent('admitted_ms', () => preReadStart);
    timing?['pre_read_start_ms'] = preReadStart;
    var content = await _readReceivedMessage(client, id, verifyDisplay);
    final preReadEnd = _batchNow();
    timing?['pre_read_end_ms'] = preReadEnd;
    if (content == null) {
      timing?['fetch_start_ms'] = preReadEnd;
      final elapsed = timing == null ? null : (Stopwatch()..start());
      final mailbox = await client.connection.fetchMailbox();
      if (timing != null) {
        timing['fetch_elapsed_us'] = elapsed!.elapsedMicroseconds;
        timing['fetch_end_ms'] = _batchNow();
      }
      final item = mailbox.messages.singleWhere(
        (entry) => entry.messageId == id,
      );
      final applied = await _flow(client, timing: timing)
          .processIncomingGroupMessage(item.messageBytes);
      if (!applied.any((entry) => entry.messageId == id))
        throw const FormatException('fixture_mls_delivery_unconfirmed');
      content = await _readReceivedMessage(client, id, verifyDisplay);
    }
    if (content == null)
      throw const FormatException('fixture_delivery_missing');
    final expected = switch (kind) {
      'text' || 'emoji' => ChatMessageKind.text,
      'sticker' => ChatMessageKind.sticker,
      'audio' => ChatMessageKind.audio,
      'image' => ChatMessageKind.image,
      'video' => ChatMessageKind.video,
      _ => ChatMessageKind.file,
    };
    if (content.kind != expected)
      throw const FormatException('fixture_delivery_kind_changed');
    if (kind == 'text' && content.text != '隔离验收 $slot' ||
        kind == 'emoji' && content.text != '😀 ${slot.split('/').last}' ||
        kind == 'sticker' && content.stickerId != 'grinning_face') {
      throw const FormatException('fixture_delivery_payload_changed');
    }
    var elapsed = saved?['elapsed_ms'] as int?;
    if (content.attachmentId case final attachment?) {
      if (journal['media/$slot']!['attachment'] != attachment)
        throw const FormatException('fixture_attachment_id_changed');
      final output = client.file('$attachment.open');
      if (elapsed == null) {
        final cipher = client.file('$attachment.get');
        final sidecar = client.file('$attachment.metadata');
        if (!await output.exists() ||
            await MlsAttachment.digest(output) != content.plainSha256) {
          await client.connection.downloadEncryptedAttachment(
            ownerCid: sender.cid,
            attachmentId: attachment,
            target: cipher,
            expectedByteSize: content.cipherByteSize!,
            expectedSha256: content.cipherSha256!,
          );
          final reference = content.groupSidecar!;
          await client.connection.downloadEncryptedAttachment(
            ownerCid: sender.cid,
            attachmentId: attachment,
            target: sidecar,
            expectedByteSize: reference.size,
            expectedSha256: reference.sha256,
            firstChunk:
                (content.cipherByteSize! + chatAttachmentChunkBytes - 1) ~/
                chatAttachmentChunkBytes,
          );
          await _openBatchAttachment(
            client.device.store.path,
            client.device.identity,
            content,
            cipher.path,
            sidecar.path,
            output.path,
          );
        }
        if (await output.length() != content.byteSize ||
            await MlsAttachment.digest(output) != content.plainSha256) {
          throw const FormatException('fixture_plaintext_mismatch');
        }
        elapsed = _batchNow() - started;
        await client.device.attachment().finish(content.attachmentGroupId!);
        journal.put(key, {'elapsed_ms': elapsed, 'opened': true});
      }
      if (journal[key]?['first_ack'] != true) {
        await client.connection.acknowledgeAttachment(sender.cid, attachment);
        journal.put(key, {'first_ack': true});
      }
      if (journal[key]?['repeat_ack'] != true) {
        await client.connection.acknowledgeAttachment(sender.cid, attachment);
        journal.put(key, {'repeat_ack': true});
      }
      for (final suffix in ['open', 'get', 'metadata']) {
        final part = client.file('$attachment.$suffix');
        if (await part.exists()) await part.delete();
      }
    }
    final verified = _batchNow();
    timing?['verified_ms'] = verified;
    final deliveryMs = elapsed ?? verified - started;
    final media = content.isMedia;
    Future<void> acknowledge() async {
      timing?['ack_start_ms'] = _batchNow();
      final ackTimer = timing == null ? null : (Stopwatch()..start());
      final phases = timing != null && environment['CITIZEN_CHAT_TIMING_PROBE'] == '1'
          ? <Map<String, Object?>>[]
          : null;
      for (var attempt = 1; ; attempt++) {
        timing?['ack_attempts'] = attempt;
        final trace = phases == null ? null : _BatchAckTrace(id);
        client.ackTrace = trace;
        try {
          await client.connection.acknowledgeMailbox([id]);
          if (trace != null) phases!.add(trace.finish());
          if (loseAckReceipt && attempt == 1) {
            if (journal[key]?['mailbox_ack'] == true) {
              throw StateError('fixture_ack_checkpoint_early');
            }
            throw const ChatConnectionException('fixture_ack_reply_lost');
          }
          break;
        } on ChatConnectionException catch (error) {
          if (deferAck == null || attempt == 2 || !const {
            'fixture_ack_reply_lost',
            'realtime_access_timeout',
            'realtime_ready_timeout',
            'realtime_command_timeout',
            'realtime_access_expired',
            'realtime_closed',
            'realtime_socket_failed',
          }.contains(error.code)) {
            rethrow;
          }
          timing?['ack_first_error'] = error.code;
        } finally {
          client.ackTrace = null;
        }
      }
      if (timing != null) {
        timing['ack_elapsed_us'] = ackTimer!.elapsedMicroseconds;
        timing['ack_end_ms'] = _batchNow();
        if (phases != null) timing['ack_phases'] = phases;
      }
      // 保留原 ID 的确认结果和本机记录，批量刷新完成检查点。
      journal.put(key, {
        'elapsed_ms': deliveryMs,
        'mailbox_ack': true,
        'proof': verifyDisplay ? 'display' : 'stored',
        if (timing != null) 'timing': timing,
      }, deferReceiptFlush: !media);
      timing?['checkpoint_end_ms'] = _batchNow();
    }
    if (deferAck == null) {
      await acknowledge();
    } else {
      deferAck(acknowledge);
    }
    return deliveryMs;
  }

  Future<ChatContent?> _readReceivedMessage(
    _BatchDevice client,
    String id,
    bool verifyDisplay,
  ) async {
    if (verifyDisplay) {
      final display = await store.readMessagesForDisplay(
        ownerUserId: client.cid,
        currentAccountId: client.account,
        conversationId: _group,
      );
      if (display.integrityFailureCount != 0)
        throw const FormatException('fixture_inbox_integrity');
      final plaintext = display.messages
          .where((row) => row.messageId == id)
          .firstOrNull
          ?.plaintext;
      return plaintext == null ? null : ChatPayloadCodec.decode(plaintext);
    }

    // 所有模拟端共用测试库，按设备和消息索引核对真实落盘记录。
    final row = await ChatIsar.instance.read(
      (db) => db.chatMessageEntitys.getByOwnerUserIdMessageId(client.cid, id),
    );
    if (row == null) return null;
    if (row.accountId != client.account ||
        row.conversationId != _group ||
        row.direction != 'incoming' ||
        row.payloadJson == null) {
      throw const FormatException('fixture_inbox_integrity');
    }
    await store.validateBindingFenceToken(client.binding);
    final content = ChatPayloadCodec.decode(row.payloadJson!);
    if (content.kind.name != row.messageKind)
      throw const FormatException('fixture_delivery_kind_changed');
    return content;
  }
}

Future<List<R>> _parallel<T, R>(
  List<T> values,
  int width,
  Future<R> Function(T) work,
) async {
  final result = <int, R>{};
  var next = 0;
  Object? first;
  StackTrace? trace;
  await Future.wait(
    List.generate(width, (_) async {
      while (next < values.length && first == null) {
        final index = next++;
        try {
          result[index] = await work(values[index]);
        } catch (error, stack) {
          if (first == null) {
            first = error;
            trace = stack;
          }
        }
      }
    }),
  );
  if (first != null) Error.throwWithStackTrace(first!, trace!);
  return List.generate(values.length, (i) => result[i] as R);
}
