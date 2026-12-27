import 'package:citizen_system/auth.dart' show ChatDevice;
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/runtime.dart';
import 'package:citizen_chat/store.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_chat/frame.dart' show ChatFrame;
import 'package:citizen_system/resource.dart' show ResourceUsage;
import 'package:citizen_chat/frame.dart' as frame_protocol;
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/push.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:fixnum/fixnum.dart' as fixnum;
import 'package:shared_preferences/shared_preferences.dart';

// 管理聊天WSS连接、协议及生命周期。 / Manage chat WSS connection, protocol and lifecycle.

// 管理短期聊天许可、WSS连接及同源HTTPS附件路径和事件。 / Manage short-term chat licenses, WSS connections and same-source HTTPS attachment paths and events.

/// App签发的短期聊天许可。只接受完整WSS入口，Token只保存在内存中。 / Short-term chat permission issued by the App. Only the complete WSS entrance is accepted, and the Token is only saved in memory.
class ChatAccess {
  ChatAccess({
    required this.realtimeUrl,
    required this.accessToken,
    required this.expiresAtMillis,
    this.sessions,
    this.owner,
  });

  final Uri realtimeUrl;
  final String accessToken;
  final int expiresAtMillis;
  final SquareSessionProvider? sessions;
  final ({ServiceUserIdentity user, String accountId, String deviceId})? owner;
  final _knownAttachments = <String, bool>{};
  final _operations = Expando<({ChatFrame? frame, SquareSession session})>();
  Future<SquareResourceLease?> reserveResources(
    String action, {
    List<int> frame = const [],
    int bytes = 0,
  }) async {
    final provider = sessions;
    final account = owner;
    if (provider == null || account == null) {
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        throw StateError('聊天访问许可缺少业务授权上下文');
      }
      return null;
    }
    final device = account.deviceId;
    final url = realtimeUrl;
    final session = await provider.ensureChatSession();
    if (session == null ||
        session.accountId != account.accountId ||
        session.userIdentity != account.user ||
        session.deviceId != device) {
      throw const SquarePreflightException('聊天用户已变化', 'identity_changed');
    }
    await session.validateCurrent();
    final input = <String, int>{
      'bytes': bytes,
      'frame_bytes': frame.length,
      'begin_attachment': 0,
    };
    final costs = <String, int>{};
    final control = frame.isEmpty ? null : ChatFrame.fromBuffer(frame);
    if (control != null) {
      final value = control;
      // 明文单文件限制已由聊天模块注入的mediaLimits在加密前检查，不能用明文上限再拒绝合法MLS密文。 / The mediaLimits that has been injected by the chat module is checked before encryption, and the legal MLS ciphertext cannot be rejected with the plaintext upper limit.
      input['begin_attachment'] = value.hasBeginAttachment() ? 1 : 0;
      costs.addAll({'device_frames': 1, 'device_frame_bytes': frame.length});
      if (value.hasBeginAttachment() &&
          _knownAttachments[value.beginAttachment.attachment.attachmentId] ==
              false) {
        final meta = value.beginAttachment.attachment;
        costs.addAll({'attachment_bytes': meta.cipherByteSize.toInt()});
      }
    }
    final lease = await MembershipAccess.resourceGate.reserve(
      origin: url.replace(scheme: 'https').origin,
      session: session,
      operation: 'chat',
      operationId: control?.hasBeginAttachment() == true
          ? crypto.sha256
                .convert(control!.beginAttachment.attachment.writeToBuffer())
                .toString()
          : null,
      costs: costs,
      actions: {action: input},
    );
    _operations[lease] = (frame: control, session: session);
    return lease;
  }

  void finishResources(
    SquareResourceLease? lease, {
    ResourceUsage? receipt,
    Map<String, String>? headers,
    bool accepted = true,
    String? errorCode,
  }) {
    if (lease == null) {
      return;
    }
    final operation = _operations[lease];
    _operations[lease] = null;
    if (operation != null) {
      final control = operation.frame;
      final session = operation.session;
      final stockChanged =
          control != null &&
          (control.hasCompleteAttachment() ||
              control.hasAcknowledgeAttachment() ||
              control.hasAbortAttachment());

      if (control?.hasCompleteAttachment() == true) {
        if (accepted) {
          _knownAttachments[control!.completeAttachment.attachmentId] = true;
        } else if (errorCode == 'not_found') {
          _knownAttachments[control!.completeAttachment.attachmentId] = false;
        } // 未完成或未知不抹掉已确认存在的附件；只有not_found证明不存在。 / Unfinished or unknown does not erase the confirmed attachment; only not_found proves that it does not exist.
      }
      if (control?.hasBeginAttachment() == true && accepted) {
        _knownAttachments[control!.beginAttachment.attachment.attachmentId] =
            true;
      }
      if (accepted && stockChanged) {
        MembershipAccess.invalidateBusinessMembership(session.cidNumber);
      }
    }
    lease.finish(
      headers: headers,
      receipt: receipt,
      accepted: accepted,
      uncertain:
          !accepted &&
          (errorCode == 'storage_unavailable' || errorCode == 'server_failure'),
    );
  }

  bool isUsable(int nowMillis, {int skewMillis = 60 * 1000}) =>
      expiresAtMillis - skewMillis > nowMillis;

  void validate(int nowMillis) {
    if (realtimeUrl.scheme != 'wss' ||
        realtimeUrl.host.isEmpty ||
        realtimeUrl.userInfo.isNotEmpty ||
        realtimeUrl.path != '/api/citizenserve/chat/realtime' ||
        realtimeUrl.pathSegments.join('/') !=
            'api/citizenserve/chat/realtime' ||
        realtimeUrl.hasQuery ||
        realtimeUrl.hasFragment ||
        accessToken.isEmpty ||
        accessToken.length > 16 * 1024 ||
        accessToken.codeUnits.any((unit) => unit <= 32 || unit >= 127) ||
        expiresAtMillis <= 0 ||
        !isUsable(nowMillis)) {
      throw StateError('聊天访问凭证不合法或即将过期');
    }
  }

  /// 附件仅派生同主机/端口HTTPS地址；不接受第二地址或路径穿越标识。 / The attachment only derives the HTTPS address of the same host/port; the second address or path crossing identification is not accepted.
  Uri attachmentChunkUrl(String ownerCid, String attachmentId, int chunkIndex) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$').hasMatch(ownerCid) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(attachmentId) ||
        chunkIndex < 0 ||
        chunkIndex > 0xffffffff) {
      throw ArgumentError('附件块路径无效');
    }
    return realtimeUrl.replace(
      scheme: 'https',
      path:
          '/api/citizenserve/chat/attachments/$ownerCid/$attachmentId/chunks/$chunkIndex',
    );
  }
}

typedef ChatAccessProvider = Future<ChatAccess> Function();

typedef ChatServiceTransportFactory =
    ChatServiceTransport Function({
      required ChatDevice identity,
      required ChatAccessProvider accessProvider,
    });

/// 聊天服务模块邮箱返回的一条按设备隔离的 OpenMLS 密文。 / An OpenMLS cidtext isolated by device returned by the chat service module mailbox.
abstract interface class ChatMailboxMessage {
  String get messageId;
  String get senderUserId;
  String get recipientUserId;
  String get recipientDeviceId;
  String get conversationId;
  List<int> get messageBytes;
  int get createdAtMillis;
}

sealed class ChatServiceEvent {
  const ChatServiceEvent();
}

/// 已经提交至可靠邮箱的设备密文。 / The device cipertext has been submitted to the reliable mailbox.
final class ChatMessageAvailableEvent extends ChatServiceEvent {
  const ChatMessageAvailableEvent({required this.message});

  final ChatMailboxMessage message;
}

final class ChatGroupRecoveryEvent extends ChatServiceEvent {
  const ChatGroupRecoveryEvent(this.conversationId, this.groupId);

  final String conversationId;
  final List<int> groupId;
}

/// 推送只表示可靠邮箱可能变化，不携带发送者、会话或消息内容。 / Push only indicates that the reliable mailbox may change, without carrying the sender, session or message content.
final class ChatPushWake {
  const ChatPushWake();
}

abstract interface class AttachmentTransfer {
  Future<void> uploadEncryptedAttachment({
    required String attachmentId,
    required List<String> recipientUserIds,
    required File cipherFile,
    required int cipherByteSize,
    required String cipherSha256,
    required int createdAtMillis,
  });

  Future<void> downloadEncryptedAttachment({
    required String ownerCid,
    required String attachmentId,
    required File target,
    required int expectedByteSize,
    required String expectedSha256,
  });

  Future<void> acknowledgeAttachment(String ownerCid, String attachmentId);
  Future<void> abortAttachment(String attachmentId);
}

/// 公民聊天 运行时唯一远程合同。控制面只允许 WSS Protobuf，附件只允许 HTTPS。 / Citizen chat is the only remote contract at runtime. Only WSS Protobuf is allowed on the control surface, and only HTTPS is allowed on the attachment.
abstract interface class ChatServiceTransport
    implements ChatTransport, AttachmentTransfer {
  String? get lastRealtimeDiagnosticCode;
  set lastRealtimeDiagnosticCode(String? value);

  Future<void> connect();
  Future<void> dispose();

  Future<void> registerPushEndpoint({
    required String pushProvider,
    required String pushToken,
    required String? apnsEnvironment,
    required int expiresAtMillis,
  });

  Future<void> publishKeyPackage(MlsKeyPackage keyPackage);
  Future<List<MlsKeyPackage>> resolveKeyPackages(
    String recipientUserId, {
    String? deviceId,
  });
  Future<List<int>> resolveGroup(String conversationId);
  Future<({List<int> groupId, List<MlsKeyPackage> packages})>
  resolveGroupWithKeys(String conversationId, String peer);
  Future<void> submitCommit(frame_protocol.SubmitCommit commit);
  Future<({List<ChatMailboxMessage> messages, String? nextCursor})>
  fetchMailbox({String? cursor});
  Future<void> acknowledgeMailbox(List<String> messageIds);

  Future<Future<void> Function()> connectRealtime({
    required Future<void> Function(ChatServiceEvent event) onEvent,
    Future<void> Function()? onDisconnected,
  });
}

abstract interface class ChatGroupRecoveryTransport {
  Future<bool> reportMissing(
    String conversationId,
    List<int> groupId, {
    required bool prompt,
  });

  Future<void> recoverGroup(
    List<int> previousGroup,
    frame_protocol.SubmitCommit commit,
  );
}

/// 公民聊天 只存在 聊天服务模块这一种远程传输。 / Citizen chat only exists in the chat service module, which is a kind of remote transmission.

/// 一条密文消息被 聊天服务模块明确接受后的结果。 / The result of a secret message being clearly accepted by the chat service module.
class ChatDeliveryResult {
  const ChatDeliveryResult({
    required this.messageId,
    required this.state,
    this.errorMessage,
  });

  final String messageId;
  final ChatMessageDeliveryState state;
  final String? errorMessage;
}

/// 页面和 OpenMLS 流程只依赖密文投递，不接触 WSS、HTTPS 或部署实现。 / The page and OpenMLS process only rely on cypertext delivery and do not touch WSS, HTTPS or deployment implementation.
abstract interface class ChatTransport {
  Future<ChatDeliveryResult> sendEncryptedMessage({
    required String messageId,
    required List<int> messageBytes,
    required String recipientUserId,
    required String recipientDeviceId,
  });
}

abstract interface class ChatSocket {
  String? get protocol;
  Stream<Object?> get events;
  void add(List<int> bytes);
  Future<void> close();
}

typedef ChatSocketConnector =
    Future<ChatSocket> Function(Uri uri, String bearerToken);

final class _IoChatSocket implements ChatSocket {
  _IoChatSocket(this._socket, this._client);

  final WebSocket _socket;
  final HttpClient _client;

  @override
  String? get protocol => _socket.protocol;

  @override
  Stream<Object?> get events => _socket;

  @override
  void add(List<int> bytes) => _socket.add(bytes);

  @override
  Future<void> close() async {
    _client.close(force: true);
    await _socket.close(WebSocketStatus.normalClosure);
  }
}

// 系统 WebSocket 握手仍负责 TLS/升级校验；在它取得的实际 HTTP 请求上关闭重定向。 / The system WebSocket handshake is still responsible for TLS/escalation verification; turn off redirection on the actual HTTP request it obtains.
final class _HandshakeClient implements HttpClient {
  _HandshakeClient(this.client);
  final HttpClient client;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await client.openUrl(method, url);
    request.followRedirects = false;
    return request;
  }

  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ChatSocket> _connectIoSocket(
  Uri uri,
  String bearerToken,
  HttpClient client,
) async {
  if (uri.scheme != 'wss' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
    throw const ChatConnectionException('realtime_url_invalid');
  }
  var abandoned = false;
  final opening =
      WebSocket.connect(
        uri.toString(),
        headers: <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer $bearerToken',
        },
        protocols: const <String>['chat'],
        maxPayloadLength: _maximumFrameBytes,
        customClient: _HandshakeClient(client),
      ).then((socket) async {
        if (abandoned) {
          await socket.close(WebSocketStatus.normalClosure);
          throw const ChatConnectionException('realtime_connect_cancelled');
        }
        // 协议级Ping由平台回复，不发送会唤醒服务端的业务保活帧。 / The protocol-level Ping is replied by the platform, and the business protection frame that will wake up the server is not sent.
        socket.pingInterval = const Duration(seconds: 25);
        return _IoChatSocket(socket, client);
      });
  try {
    return await opening.timeout(_responseDeadline);
  } catch (error) {
    abandoned = true;
    client.close(force: true);
    if (error is ChatConnectionException) {
      rethrow;
    }
    if (error is WebSocketException &&
        const {
          400,
          401,
          403,
          404,
          413,
          429,
          500,
          502,
          503,
          504,
        }.contains(error.httpStatusCode)) {
      throw ChatConnectionException('realtime_http_${error.httpStatusCode}');
    }
    throw const ChatConnectionException('realtime_socket_failed');
  }
}

const _responseDeadline = Duration(seconds: 12);
const _maximumFrameBytes = 2 * 1024 * 1024;
const _maximumQueuedCommands = 128;
const _serverFailureCodes = <String>{
  'dm_forbidden',
  'invalid_request',
  'forbidden',
  'not_found',
  'conflict',
  'commit_conflict',
  'commit_required',
  'resource_limit',
  'storage_unavailable',
};

final class _CloseAction {
  _CloseAction(this.close);
  final Future<void> Function() close;
  Future<void>? flight;
  bool done = false;
  Future<void> run() {
    if (done) {
      return Future<void>.value();
    }
    final existing = flight;
    if (existing != null) {
      return existing.timeout(_responseDeadline);
    }
    late final Future<void> created;
    created = Future<void>.sync(close)
        .then((_) {
          done = true;
        })
        .whenComplete(() {
          if (identical(flight, created)) {
            flight = null;
          }
        });
    flight = created;
    return created.timeout(_responseDeadline);
  }
}

final class _MailboxMessage implements ChatMailboxMessage {
  _MailboxMessage(frame_protocol.EncryptedMessage message)
    : messageId = message.messageId,
      senderUserId = message.senderUserId,
      recipientUserId = message.recipientUserId,
      recipientDeviceId = message.recipientDeviceId,
      conversationId = message.conversationId,
      // Runtime 要复核完整外层路由与原生收据；不能只交付里面的 MLS 密文。 / Runtime should review the complete outer routing and native receipt; you can't just deliver the MLS cirtext inside.
      messageBytes = List<int>.unmodifiable(message.writeToBuffer()),
      createdAtMillis = message.createdAtMillis.toInt();

  @override
  final String messageId;
  @override
  final String senderUserId;
  @override
  final String recipientUserId;
  @override
  final String recipientDeviceId;
  @override
  final String conversationId;
  @override
  final List<int> messageBytes;
  @override
  final int createdAtMillis;
}

final class _PendingCommand<T> {
  _PendingCommand({
    required this.bytes,
    required this.accept,
    required this.decode,
    required this.background,
  });

  final Uint8List bytes;
  final bool Function(frame_protocol.ChatFrame frame) accept;
  final T Function(frame_protocol.ChatFrame frame) decode;
  final bool background;
  final Completer<T> completer = Completer<T>();
  Timer? deadline;
  bool sent = false;
  SquareResourceLease? resource;
}

/// 公民聊天 唯一正式传输。一个连接同一时刻只允许一个命令等待响应。 / Citizen chat is the only official transmission. A connection only allows one command to wait for response at the same time.
final class ChatConnection
    implements ChatServiceTransport, ChatGroupRecoveryTransport {
  ChatConnection({
    required this.identity,
    required ChatAccessProvider accessProvider,
    ChatSocketConnector? socketConnector,
    ChatHttpAdapterFactory? httpAdapterFactory,
  }) : _accessProvider = accessProvider,
       _socketConnector = socketConnector,
       _httpAdapterFactory = httpAdapterFactory ?? (() => IoChatHttpAdapter());

  final ChatDevice identity;
  final ChatAccessProvider _accessProvider;
  final ChatSocketConnector? _socketConnector;
  final ChatHttpAdapterFactory _httpAdapterFactory;
  final List<_PendingCommand<Object?>> _commands = <_PendingCommand<Object?>>[];

  ChatSocket? _socket;
  HttpClient? _handshakeClient;
  StreamSubscription<Object?>? _subscription;
  ChatAttachmentTransport? _attachments;
  ChatAccess? _access;
  Completer<void>? _connecting;
  Completer<void>? _ready;
  SquareResourceLease? _connectResource;
  Timer? _expiryTimer;
  Future<void> Function(ChatServiceEvent event)? _onEvent;
  Future<void> Function()? _onDisconnected;
  bool _disposed = false;
  bool _readySuccess = false;
  int _generation = 0;
  int _realtimeOwner = 0;
  Future<void>? _disconnecting;
  final List<_CloseAction> _closeActions = [];

  @override
  String? lastRealtimeDiagnosticCode;

  @override
  Future<void> connect() async {
    final closing = _disconnecting;
    if (closing != null) {
      await closing;
    }
    if (_closeActions.isNotEmpty) {
      await _closeResources();
    }
    if (_disposed) {
      throw const ChatConnectionException('transport_disposed');
    }
    if (_socket != null &&
        _readySuccess &&
        _access?.isUsable(DateTime.now().millisecondsSinceEpoch) == true) {
      return;
    }
    if (_socket != null && _readySuccess) {
      await _disconnect('realtime_access_expired', notify: true);
      if (_disposed) {
        throw const ChatConnectionException('transport_disposed');
      }
    }
    final connecting = _connecting;
    if (connecting != null) {
      return connecting.future;
    }

    final completer = Completer<void>();
    _connecting = completer;
    final generation = ++_generation;
    unawaited(_connectOnce(generation, completer));
    return completer.future;
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  void _ensureCurrent(int generation) {
    if (!_current(generation)) {
      throw const ChatConnectionException('realtime_connect_cancelled');
    }
  }

  Future<void> _connectOnce(int generation, Completer<void> completer) async {
    SquareResourceLease? localResource;
    try {
      final access = await _accessProvider().timeout(
        _responseDeadline,
        onTimeout: () =>
            throw const ChatConnectionException('realtime_access_timeout'),
      );
      _ensureCurrent(generation);
      final now = DateTime.now().millisecondsSinceEpoch;
      access.validate(now);
      localResource = await access.reserveResources('chat_connect');
      _ensureCurrent(generation);
      _connectResource = localResource;
      localResource?.sent();
      var abandoned = false;
      final connector = _socketConnector;
      Future<ChatSocket> socketFuture;
      if (connector == null) {
        final client = HttpClient();
        _handshakeClient = client;
        socketFuture = _connectIoSocket(
          access.realtimeUrl,
          access.accessToken,
          client,
        );
      } else {
        socketFuture = connector(access.realtimeUrl, access.accessToken);
      }
      final opening = socketFuture.then((socket) async {
        if (abandoned || !_current(generation)) {
          _closeActions.add(_CloseAction(socket.close));
          await _closeResources();
          throw const ChatConnectionException('realtime_connect_cancelled');
        }
        return socket;
      });
      late final ChatSocket socket;
      try {
        socket = await opening.timeout(_responseDeadline);
      } catch (error) {
        abandoned = true;
        if (error is ChatConnectionException) {
          rethrow;
        }
        throw const ChatConnectionException('realtime_socket_failed');
      }
      _ensureCurrent(generation);
      _handshakeClient =
          null; // 升级后由 _IoChatSocket 接管同一 client。 / After the upgrade, _IoChatSocket will take over the same client.
      if (socket.protocol != 'chat') {
        _closeActions.add(_CloseAction(socket.close));
        await _closeResources();
        throw const ChatConnectionException('realtime_protocol_invalid');
      }
      _socket = socket;
      _access = access;
      _readySuccess = false;
      _ready = Completer<void>();
      unawaited(_ready!.future.catchError((Object _) {}));
      final readyFuture = _ready!.future.timeout(
        _responseDeadline,
        onTimeout: () =>
            throw const ChatConnectionException('realtime_ready_timeout'),
      );
      // 先接管 HTTP 所有权，之后每个异步阶段失败均由同一回收路径收口。 / Take ownership of HTTP first, then use the same cleanup path for failures at every asynchronous stage.
      _attachments = ChatAttachmentTransport(
        access: access,
        adapter: _httpAdapterFactory(),
      );
      _subscription = socket.events.listen(
        (event) {
          if (_current(generation)) {
            _handleSocketEvent(event);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (_current(generation)) {
            _disconnectSafely('realtime_stream_error');
          }
        },
        onDone: () {
          if (_current(generation)) {
            _disconnectSafely('realtime_closed');
          }
        },
        cancelOnError: false,
      );
      _scheduleExpiry(access.expiresAtMillis, now);
      await readyFuture;
      _ensureCurrent(generation);
      _readySuccess = true;
      lastRealtimeDiagnosticCode = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    } catch (error, stackTrace) {
      localResource?.cancel();
      if (identical(_connectResource, localResource)) {
        _connectResource = null;
      }
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
      if (_current(generation)) {
        try {
          await _disconnect('realtime_connect_failed', notify: false);
        } catch (_) {
          lastRealtimeDiagnosticCode = 'realtime_cleanup_failed';
        }
      }
    } finally {
      if (identical(_connecting, completer)) {
        _connecting = null;
      }
    }
  }

  void _handleSocketEvent(Object? event) {
    if (_access?.isUsable(DateTime.now().millisecondsSinceEpoch) != true) {
      _disconnectSafely('realtime_access_expired');
      return;
    }
    if (event is! List<int>) {
      _disconnectSafely('realtime_frame_not_binary');
      return;
    }
    if (event.isEmpty || event.length > _maximumFrameBytes) {
      _disconnectSafely('realtime_frame_size_invalid');
      return;
    }
    frame_protocol.ChatFrame frame;
    try {
      frame = frame_protocol.ChatFrame.fromBuffer(event);
      if (frame.unknownFields.isNotEmpty) {
        throw const FormatException('unknown chat frame field');
      }
    } catch (_) {
      _disconnectSafely('realtime_frame_invalid');
      return;
    }
    final ready = _ready;
    if (ready != null && !ready.isCompleted) {
      if (frame.whichBody() != frame_protocol.ChatFrame_Body.ready) {
        ready.completeError(
          const ChatConnectionException('realtime_ready_invalid'),
        );
        _disconnectSafely('realtime_ready_invalid');
        return;
      }
      _access?.finishResources(
        _connectResource,
        receipt: frame.hasResourceUsage() ? frame.resourceUsage : null,
      );
      _connectResource = null;
      ready.complete();
      _readySuccess = true;
      return;
    }

    switch (frame.whichBody()) {
      case frame_protocol.ChatFrame_Body.ping:
        _disconnectSafely('realtime_frame_direction_invalid');
        return;
      case frame_protocol.ChatFrame_Body.pong:
        _disconnectSafely('realtime_pong_unmatched');
        return;
      case frame_protocol.ChatFrame_Body.messageAvailable:
        final callback = _onEvent;
        if (callback != null) {
          final value = frame.messageAvailable;
          if (!value.hasMessage() ||
              value.expiresAtMillis <= fixnum.Int64.ZERO) {
            _disconnectSafely('realtime_frame_direction_invalid');
            return;
          }
          try {
            final message = _mailboxMessage(value.message);
            unawaited(
              callback(
                ChatMessageAvailableEvent(message: message),
              ).catchError((Object _) {}),
            );
          } on ChatConnectionException catch (error) {
            _disconnectSafely(error.code);
          }
        }
        return;
      case frame_protocol.ChatFrame_Body.confirmMissing:
        final binding = frame.confirmMissing;
        final callback = _onEvent;
        if (callback != null && binding.groupId.length == 16) {
          unawaited(
            callback(
              ChatGroupRecoveryEvent(
                binding.conversationId,
                List<int>.unmodifiable(binding.groupId),
              ),
            ).catchError((Object _) {}),
          );
        }
        return;
      default:
        break;
    }

    if (_commands.isEmpty) {
      _disconnectSafely('realtime_response_unmatched');
      return;
    }
    final current = _commands.first;
    if (frame.whichBody() == frame_protocol.ChatFrame_Body.failure) {
      _access?.finishResources(
        current.resource,
        receipt: frame.hasResourceUsage() ? frame.resourceUsage : null,
        accepted: false,
        errorCode: frame.failure.code,
      );
      _commands.removeAt(0);
      current.deadline?.cancel();
      current.completer.completeError(
        ChatConnectionException(
          _serverFailureCodes.contains(frame.failure.code)
              ? frame.failure.code
              : 'server_failure',
        ),
      );
      _dispatchNext();
      return;
    }
    if (!current.accept(frame)) {
      _disconnectSafely('realtime_response_mismatch');
      return;
    }
    _access?.finishResources(
      current.resource,
      receipt: frame.hasResourceUsage() ? frame.resourceUsage : null,
    );
    _commands.removeAt(0);
    current.deadline?.cancel();
    try {
      current.completer.complete(current.decode(frame));
    } catch (error, stackTrace) {
      current.completer.completeError(error, stackTrace);
      _disconnectSafely('realtime_response_invalid');
      return;
    }
    _dispatchNext();
  }

  void _scheduleExpiry(int expiresAtMillis, int nowMillis) {
    _expiryTimer?.cancel();
    final delay = math.max(0, expiresAtMillis - nowMillis - 60 * 1000);
    _expiryTimer = Timer(Duration(milliseconds: delay), () {
      _disconnectSafely('realtime_access_expired');
    });
  }

  Future<T> _command<T>({
    required frame_protocol.ChatFrame frame,
    required bool Function(frame_protocol.ChatFrame frame) accept,
    required T Function(frame_protocol.ChatFrame frame) decode,
  }) async {
    await connect();
    if (_commands.length >= _maximumQueuedCommands) {
      throw const ChatConnectionException('realtime_queue_full');
    }
    final bytes = frame.writeToBuffer();
    if (frame.hasResourceUsage() ||
        bytes.isEmpty ||
        bytes.length > _maximumFrameBytes) {
      throw const ChatConnectionException('realtime_frame_size_invalid');
    }
    final background =
        frame.hasSyncMessages() || frame.hasAcknowledgeMessages();
    final pending = _PendingCommand<T>(
      bytes: bytes,
      accept: accept,
      decode: decode,
      background: background,
    );
    final command = pending as _PendingCommand<Object?>;
    // 当前命令仍独占响应；用户命令只越过尚未取得队头的补收与 ACK。 / The current command still responds exclusively; the user's command only crosses the replenishment and ACK that has not yet been obtained.
    final waitingBackground = background
        ? -1
        : _commands.indexWhere((item) => item.background && !item.sent);
    if (waitingBackground == -1) {
      _commands.add(command);
    } else {
      _commands.insert(waitingBackground, command);
    }
    if (_commands.length == 1) {
      _dispatchNext();
    }
    return pending.completer.future;
  }

  void _dispatchNext() {
    if (_commands.isEmpty || _socket == null || !_readySuccess) {
      return;
    }
    final command = _commands.first;
    if (command.sent) {
      return;
    }
    command.sent =
        true; // 仅锁住本队头；响应计时在实际发送之后开始。 / Only lock the head of the team; the response timing starts after the actual transmission.
    unawaited(_dispatch(command));
  }

  Future<void> _dispatch(_PendingCommand<Object?> command) async {
    final generation = _generation;
    var sending = false;
    try {
      // 同一份已校验字节用于预检和发送，不重复编码或接受队列期间的帧变更。 / The same verified byte is used for pre-checking and sending, and does not repeat the encoding or accept the frame changes during the queue.
      final bytes = command.bytes;
      command.resource = await _access?.reserveResources(
        'chat_command',
        frame: bytes.asUnmodifiableView(),
      );
      _ensureCurrent(generation);
      if (_commands.isEmpty ||
          !identical(_commands.first, command) ||
          _socket == null ||
          _access?.isUsable(DateTime.now().millisecondsSinceEpoch) != true) {
        throw const ChatConnectionException('realtime_send_cancelled');
      }
      command.resource?.sent();
      sending = true;
      _socket!.add(bytes);
      if (_commands.isNotEmpty && identical(_commands.first, command)) {
        command.deadline = Timer(_responseDeadline, () {
          if (_commands.isNotEmpty && identical(_commands.first, command)) {
            _disconnectSafely('realtime_command_timeout');
          }
        });
      }
    } catch (error, stack) {
      command.resource?.cancel();
      if (sending && _current(generation)) {
        _disconnectSafely('realtime_send_failed');
        return;
      }
      if (_commands.isNotEmpty && identical(_commands.first, command)) {
        _commands.removeAt(0);
        if (!command.completer.isCompleted) {
          command.completer.completeError(error, stack);
        }
        _dispatchNext();
      }
    }
  }

  bool _success(frame_protocol.ChatFrame frame, String kind, {String? id}) {
    if (frame.whichBody() != frame_protocol.ChatFrame_Body.success ||
        frame.success.kind != kind) {
      return false;
    }
    return id == null || frame.success.ids.contains(id);
  }

  @override
  Future<void> publishKeyPackage(MlsKeyPackage keyPackage) {
    if (keyPackage.userId != identity.userId ||
        keyPackage.deviceId != identity.deviceId) {
      throw const ChatConnectionException('key_package_identity_invalid');
    }
    final value = frame_protocol.KeyPackage()
      ..userId = keyPackage.userId
      ..deviceId = keyPackage.deviceId
      ..keyPackageRef = keyPackage.keyPackageRef
      ..keyPackage = keyPackage.keyPackageBytes
      ..cipherSuite = keyPackage.cipherSuite
      ..notBefore = fixnum.Int64(keyPackage.notBeforeMillis)
      ..notAfter = fixnum.Int64(keyPackage.notAfterMillis)
      ..lastResort = keyPackage.lastResort;
    return _command<void>(
      frame: frame_protocol.ChatFrame()
        ..publishKeyPackage = (frame_protocol.PublishKeyPackage()
          ..keyPackage = value),
      accept: (frame) => _success(
        frame,
        'key_package.published',
        id: keyPackage.keyPackageRef,
      ),
      decode: (_) {},
    );
  }

  @override
  Future<List<MlsKeyPackage>> resolveKeyPackages(
    String recipientUserId, {
    String? deviceId,
  }) {
    if (recipientUserId.isEmpty || deviceId?.isEmpty == true) {
      throw const ChatConnectionException('recipient_invalid');
    }
    return _command<List<MlsKeyPackage>>(
      frame: frame_protocol.ChatFrame()
        ..resolveKeyPackages = (frame_protocol.ResolveKeyPackages()
          ..userId = recipientUserId
          ..deviceId = deviceId ?? ''
          ..limit = deviceId == null ? 100 : 1),
      accept: (frame) =>
          frame.whichBody() == frame_protocol.ChatFrame_Body.keyPackageBatch,
      decode: (frame) =>
          _decodeKeyPackages(frame.keyPackageBatch, recipientUserId, deviceId),
    );
  }

  List<MlsKeyPackage> _decodeKeyPackages(
    frame_protocol.KeyPackageBatch batch,
    String recipientUserId,
    String? deviceId,
  ) {
    if (batch.keyPackages.length > 100) {
      throw const ChatConnectionException('key_package_batch_invalid');
    }
    final devices = <String>{};
    return batch.keyPackages
        .map((value) {
          if (value.userId != recipientUserId ||
              value.deviceId.isEmpty ||
              (deviceId != null && value.deviceId != deviceId) ||
              !devices.add(value.deviceId) ||
              value.keyPackage.isEmpty) {
            throw const ChatConnectionException('key_package_identity_invalid');
          }
          return MlsKeyPackage(
            userId: value.userId,
            deviceId: value.deviceId,
            keyPackageRef: value.keyPackageRef,
            keyPackageBytes: List<int>.unmodifiable(value.keyPackage),
            cipherSuite: value.cipherSuite,
            notBeforeMillis: value.notBefore.toInt(),
            notAfterMillis: value.notAfter.toInt(),
            lastResort: value.lastResort,
          );
        })
        .toList(growable: false);
  }

  @override
  Future<List<int>> resolveGroup(String conversationId) async =>
      (await _resolveBinding(conversationId)).groupId;

  @override
  Future<({List<int> groupId, List<MlsKeyPackage> packages})>
  resolveGroupWithKeys(String conversationId, String peer) =>
      _resolveBinding(conversationId, peer: peer);

  Future<({List<int> groupId, List<MlsKeyPackage> packages})> _resolveBinding(
    String conversationId, {
    String? peer,
  }) => _command<({List<int> groupId, List<MlsKeyPackage> packages})>(
    frame: frame_protocol.ChatFrame(
      resolveGroup: frame_protocol.ResolveGroup(
        conversationId: conversationId,
        includeKeyPackages: peer == null ? null : true,
      ),
    ),
    accept: (frame) =>
        frame.whichBody() == frame_protocol.ChatFrame_Body.groupBinding,
    decode: (frame) {
      final binding = frame.groupBinding;
      if (binding.conversationId != conversationId ||
          binding.groupId.isNotEmpty && binding.groupId.length != 16) {
        throw const ChatConnectionException('group_binding_invalid');
      }
      if (peer != null && !binding.hasKeyPackages()) {
        throw const ChatConnectionException('key_package_batch_invalid');
      }
      return (
        groupId: List<int>.unmodifiable(binding.groupId),
        packages: peer == null
            ? const <MlsKeyPackage>[]
            : _decodeKeyPackages(binding.keyPackages, peer, null),
      );
    },
  );

  @override
  Future<void> submitCommit(frame_protocol.SubmitCommit commit) =>
      _command<void>(
        frame: frame_protocol.ChatFrame(submitCommit: commit),
        accept: (frame) =>
            _success(frame, 'commit.accepted', id: commit.operationId),
        decode: (_) {},
      );

  @override
  Future<bool> reportMissing(
    String conversationId,
    List<int> groupId, {
    required bool prompt,
  }) {
    final binding = frame_protocol.GroupBinding(
      conversationId: conversationId,
      groupId: groupId,
    );
    return _command<bool>(
      frame: prompt
          ? frame_protocol.ChatFrame(reportMissing: binding)
          : frame_protocol.ChatFrame(confirmMissing: binding),
      accept: (frame) =>
          _success(frame, 'recovery.ready', id: conversationId) ||
          _success(frame, 'recovery.waiting', id: conversationId),
      decode: (frame) => frame.success.kind == 'recovery.ready',
    );
  }

  @override
  Future<void> recoverGroup(
    List<int> previousGroup,
    frame_protocol.SubmitCommit commit,
  ) => _command<void>(
    frame: frame_protocol.ChatFrame(
      recoverCommit: frame_protocol.RecoverCommit(
        previousGroup: previousGroup,
        commit: commit,
      ),
    ),
    accept: (frame) =>
        _success(frame, 'commit.accepted', id: commit.operationId),
    decode: (_) {},
  );

  @override
  Future<ChatDeliveryResult> sendEncryptedMessage({
    required String messageId,
    required List<int> messageBytes,
    required String recipientUserId,
    required String recipientDeviceId,
  }) async {
    frame_protocol.EncryptedMessage message;
    try {
      message = frame_protocol.EncryptedMessage.fromBuffer(messageBytes);
    } catch (_) {
      throw const ChatConnectionException('message_invalid');
    }
    if (message.messageId != messageId ||
        message.senderUserId != identity.userId ||
        message.senderDeviceId != identity.deviceId ||
        message.recipientUserId != recipientUserId ||
        message.recipientDeviceId != recipientDeviceId) {
      throw const ChatConnectionException('message_identity_invalid');
    }
    try {
      final accepted = await _command<bool>(
        frame: frame_protocol.ChatFrame()
          ..sendMessage = (frame_protocol.SendMessage()..message = message),
        accept: (frame) =>
            _success(frame, 'message.accepted', id: messageId) ||
            _success(frame, 'message.superseded', id: messageId),
        decode: (frame) => frame.success.kind == 'message.accepted',
      );
      return ChatDeliveryResult(
        messageId: messageId,
        state: accepted
            ? ChatMessageDeliveryState.sent
            : ChatMessageDeliveryState.queued,
        errorMessage: accepted ? null : 'group_superseded',
      );
    } on ChatConnectionException catch (error) {
      return ChatDeliveryResult(
        messageId: messageId,
        state: ChatMessageDeliveryState.failed,
        errorMessage: error.code,
      );
    }
  }

  @override
  Future<({List<ChatMailboxMessage> messages, String? nextCursor})>
  fetchMailbox({String? cursor}) {
    return _command<({List<ChatMailboxMessage> messages, String? nextCursor})>(
      frame: frame_protocol.ChatFrame()
        ..syncMessages = (frame_protocol.SyncMessages()
          ..limit = 100
          ..cursor = cursor ?? ''),
      accept: (frame) =>
          frame.whichBody() == frame_protocol.ChatFrame_Body.messageBatch,
      decode: (frame) {
        if (frame.messageBatch.messages.length > 100) {
          throw const ChatConnectionException('mailbox_batch_invalid');
        }
        final ids = <String>{};
        if (frame.messageBatch.nextCursor.length > 1024) {
          throw const ChatConnectionException('mailbox_cursor_invalid');
        }
        final messages = frame.messageBatch.messages
            .map((message) {
              final value = _mailboxMessage(message);
              if (!ids.add(value.messageId)) {
                throw const ChatConnectionException('mailbox_identity_invalid');
              }
              return value;
            })
            .toList(growable: false);
        return (
          messages: messages,
          nextCursor: frame.messageBatch.nextCursor.isEmpty
              ? null
              : frame.messageBatch.nextCursor,
        );
      },
    );
  }

  _MailboxMessage _mailboxMessage(frame_protocol.EncryptedMessage message) {
    if (message.deliveries.length != 1 ||
        !message.deliveries.single.hasRecipient() ||
        message.deliveries.single.openmlsCiphertext.isEmpty ||
        message.messageId.isEmpty ||
        message.recipientUserId != identity.userId ||
        message.recipientDeviceId != identity.deviceId) {
      throw const ChatConnectionException('mailbox_identity_invalid');
    }
    return _MailboxMessage(message);
  }

  @override
  Future<void> acknowledgeMailbox(List<String> messageIds) async {
    if (messageIds.any((id) => id.isEmpty)) {
      throw const ChatConnectionException('mailbox_ack_invalid');
    }
    final ids = messageIds.toSet().toList(growable: false);
    for (var offset = 0; offset < ids.length; offset += 100) {
      final batch = ids.sublist(offset, math.min(ids.length, offset + 100));
      final value = frame_protocol.AcknowledgeMessages()
        ..messageIds.addAll(batch);
      await _command<void>(
        frame: frame_protocol.ChatFrame()..acknowledgeMessages = value,
        accept: (frame) =>
            _success(frame, 'messages.acknowledged') &&
            frame.success.ids.length == batch.length &&
            frame.success.ids.toSet().containsAll(batch),
        decode: (_) {},
      );
    }
  }

  @override
  Future<void> registerPushEndpoint({
    required String pushProvider,
    required String pushToken,
    required String? apnsEnvironment,
    required int expiresAtMillis,
  }) {
    final platform = switch (pushProvider.toLowerCase()) {
      'ios' || 'apns' => 'ios',
      'android' || 'fcm' => 'android',
      _ => throw const ChatConnectionException('push_platform_invalid'),
    };
    if (platform == 'ios' &&
        apnsEnvironment != 'sandbox' &&
        apnsEnvironment != 'production') {
      throw const ChatConnectionException('push_apns_env_invalid');
    }
    return _command<void>(
      frame: frame_protocol.ChatFrame()
        ..registerPush = frame_protocol.RegisterPush(
          platform: platform,
          token: pushToken,
          apnsEnv: platform == 'ios' ? apnsEnvironment : null,
        ),
      accept: (frame) => _success(frame, 'push.registered'),
      decode: (_) {},
    );
  }

  @override
  Future<void> uploadEncryptedAttachment({
    required String attachmentId,
    required List<String> recipientUserIds,
    required File cipherFile,
    required int cipherByteSize,
    required String cipherSha256,
    required int createdAtMillis,
  }) async {
    var stage = 'upload_prepare';
    try {
      if (cipherByteSize <= 0 ||
          cipherByteSize > chatAttachmentChunkBytes * 10000 ||
          createdAtMillis <= 0 ||
          !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(attachmentId) ||
          recipientUserIds.isEmpty ||
          recipientUserIds.length > 256 ||
          recipientUserIds.any((value) => value.isEmpty)) {
        throw const ChatConnectionException('attachment_metadata_invalid');
      }
      final stat = await cipherFile.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size != cipherByteSize) {
        throw const ChatConnectionException('attachment_size_invalid');
      }
      final chunks = <frame_protocol.AttachmentChunk>[];
      Stream<List<int>> scanChunks() async* {
        final file = await cipherFile.open();
        try {
          var offset = 0;
          while (offset < cipherByteSize) {
            final size = math.min(
              chatAttachmentChunkBytes,
              cipherByteSize - offset,
            );
            final bytes = await file.read(size);
            if (bytes.length != size) {
              throw const ChatConnectionException('attachment_size_invalid');
            }
            chunks.add(
              frame_protocol.AttachmentChunk()
                ..chunkIndex = chunks.length
                ..cipherByteSize = fixnum.Int64(size)
                ..cipherSha256 = crypto.sha256.convert(bytes).toString(),
            );
            yield bytes;
            offset += size;
          }
        } finally {
          await file.close();
        }
      }

      final actualWholeHash = (await crypto.sha256.bind(scanChunks()).first)
          .toString();
      if (actualWholeHash != cipherSha256.toLowerCase()) {
        throw const ChatConnectionException('attachment_hash_mismatch');
      }

      final metadata = frame_protocol.AttachmentMetadata()
        ..attachmentId = attachmentId
        ..senderUserId = identity.userId
        ..recipientUserIds.addAll(recipientUserIds.toSet())
        ..chunks.addAll(chunks)
        ..cipherByteSize = fixnum.Int64(cipherByteSize)
        ..cipherSha256 = actualWholeHash
        ..createdAtMillis = fixnum.Int64(createdAtMillis);
      // Begin returns Ready for a completed original or the missing indices.
      stage = 'begin';
      chatAttachmentTrace(attachmentId, 'begin_request');
      final missing = await _command<List<int>?>(
        frame: frame_protocol.ChatFrame()
          ..beginAttachment = (frame_protocol.BeginAttachment()
            ..attachment = metadata),
        accept: (frame) =>
            _success(frame, 'attachment.begun', id: attachmentId) ||
            (frame.whichBody() ==
                    frame_protocol.ChatFrame_Body.attachmentReady &&
                frame.attachmentReady.attachmentId == attachmentId),
        decode: (frame) {
          if (frame.whichBody() ==
              frame_protocol.ChatFrame_Body.attachmentReady) {
            return null;
          }
          final ids = frame.success.ids;
          final indexes = <int>[];
          if (ids.isEmpty || ids.first != attachmentId) {
            throw const ChatConnectionException('attachment_metadata_invalid');
          }
          for (final id in ids.skip(1)) {
            final index = int.tryParse(id);
            if (index == null ||
                index < 0 ||
                index >= chunks.length ||
                (indexes.isNotEmpty && index <= indexes.last)) {
              throw const ChatConnectionException(
                'attachment_metadata_invalid',
              );
            }
            indexes.add(index);
          }
          return indexes;
        },
      );
      if (missing == null) {
        chatAttachmentTrace(attachmentId, 'ready');
        return;
      }
      chatAttachmentTrace(attachmentId, 'begin');

      {
        stage = 'chunk_upload';
        final attachments = _attachments;
        if (attachments == null) {
          throw const ChatConnectionException('attachment_not_connected');
        }
        final input = await cipherFile.open();
        try {
          for (final index in missing) {
            final chunk = chunks[index];
            await input.setPosition(index * chatAttachmentChunkBytes);
            final bytes = await input.read(chunk.cipherByteSize.toInt());
            await attachments.putChunk(
              ownerCid: identity.userId,
              attachmentId: attachmentId,
              chunkIndex: chunk.chunkIndex,
              bytes: Uint8List.fromList(bytes),
              cipherSha256: chunk.cipherSha256,
            );
            if (chunk.chunkIndex == 0) {
              chatAttachmentTrace(
                attachmentId,
                'first_chunk',
                status: HttpStatus.noContent,
              );
            }
          }
        } finally {
          await input.close();
        }
        stage = 'ready';
        await _completeAttachment(attachmentId);
        chatAttachmentTrace(attachmentId, 'ready');
      }
    } on Object catch (error) {
      chatAttachmentTrace(attachmentId, stage, error: error);
      rethrow;
    }
  }

  Future<void> _completeAttachment(String attachmentId) => _command<void>(
    frame: frame_protocol.ChatFrame()
      ..completeAttachment = (frame_protocol.CompleteAttachment()
        ..attachmentId = attachmentId),
    accept: (frame) =>
        frame.whichBody() == frame_protocol.ChatFrame_Body.attachmentReady &&
        frame.attachmentReady.attachmentId == attachmentId,
    decode: (_) {},
  );

  @override
  Future<void> downloadEncryptedAttachment({
    required String ownerCid,
    required String attachmentId,
    required File target,
    required int expectedByteSize,
    required String expectedSha256,
  }) async {
    if (expectedByteSize <= 0) {
      throw const ChatConnectionException('attachment_size_invalid');
    }
    final normalizedHash = expectedSha256.toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(normalizedHash)) {
      throw const ChatConnectionException('attachment_hash_invalid');
    }
    await connect();
    final attachments = _attachments;
    if (attachments == null) {
      throw const ChatConnectionException('attachment_not_connected');
    }
    await target.parent.create(recursive: true);
    IOSink? output;
    try {
      output = target.openWrite(mode: FileMode.writeOnly);
      var offset = 0;
      var index = 0;
      while (offset < expectedByteSize) {
        final size = math.min(
          chatAttachmentChunkBytes,
          expectedByteSize - offset,
        );
        final bytes = await attachments.getChunk(
          ownerCid: ownerCid,
          attachmentId: attachmentId,
          chunkIndex: index,
          expectedBytes: size,
        );
        output.add(bytes);
        offset += bytes.length;
        index += 1;
      }
      await output.flush();
      await output.close();
      output = null;
      final stat = await target.stat();
      final actualHash = (await crypto.sha256.bind(target.openRead()).first)
          .toString();
      if (stat.size != expectedByteSize || actualHash != normalizedHash) {
        throw const ChatConnectionException('attachment_hash_mismatch');
      }
    } catch (_) {
      if (output != null) {
        await output.close();
      }
      if (await target.exists()) {
        await target.delete();
      }
      rethrow;
    }
  }

  @override
  Future<void> acknowledgeAttachment(String ownerCid, String attachmentId) =>
      _command<void>(
        frame: frame_protocol.ChatFrame()
          ..acknowledgeAttachment = (frame_protocol.AcknowledgeAttachment()
            ..attachmentId = attachmentId
            ..ownerCid = ownerCid),
        accept: (frame) =>
            _success(frame, 'attachment.acknowledged', id: attachmentId),
        decode: (_) {},
      );

  @override
  Future<void> abortAttachment(String attachmentId) => _command<void>(
    frame: frame_protocol.ChatFrame()
      ..abortAttachment = (frame_protocol.AbortAttachment()
        ..attachmentId = attachmentId),
    accept: (frame) => _success(frame, 'attachment.aborted', id: attachmentId),
    decode: (_) {},
  );

  @override
  Future<Future<void> Function()> connectRealtime({
    required Future<void> Function(ChatServiceEvent event) onEvent,
    Future<void> Function()? onDisconnected,
  }) async {
    _onEvent = onEvent;
    _onDisconnected = onDisconnected;
    final owner = ++_realtimeOwner;
    await connect();
    var active = true;
    return () async {
      if (!active) {
        return;
      }
      if (owner != _realtimeOwner) {
        active = false;
        return;
      }
      _onEvent = null;
      _onDisconnected = null;
      await _disconnect('realtime_stopped', notify: false);
      active = false;
    };
  }

  void _disconnectSafely(String code) {
    unawaited(
      _disconnect(code, notify: true).catchError((Object _) {
        lastRealtimeDiagnosticCode = 'realtime_cleanup_failed';
      }),
    );
  }

  Future<void> _closeResources() async {
    var failed = false;
    await Future.wait(
      List<_CloseAction>.of(_closeActions).map((action) async {
        try {
          await action.run();
        } catch (_) {
          failed = true;
        }
        if (action.done) {
          _closeActions.remove(action);
        }
      }),
    );
    if (failed) {
      throw const ChatConnectionException('realtime_cleanup_failed');
    }
  }

  Future<void> _disconnect(String code, {required bool notify}) {
    final existing = _disconnecting;
    if (existing != null) {
      return existing;
    }
    // 代际先失效，再等待资源关闭。迟到 provider/socket 和旧 stream 不能重新交付。 / The generation fails first, and then waits for the resource to be closed. Late provider/socket and old stream cannot be redelivered.
    ++_generation;
    _connectResource?.cancel();
    _connectResource = null;
    _readySuccess = false;
    _access = null;
    lastRealtimeDiagnosticCode = code;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    final subscription = _subscription;
    final socket = _socket;
    final handshakeClient = _handshakeClient;
    _handshakeClient = null;
    final attachments = _attachments;
    _subscription = null;
    _socket = null;
    _attachments = null;
    final ready = _ready;
    _ready = null;
    final connecting = _connecting;
    _connecting = null;
    if (connecting != null && !connecting.isCompleted) {
      connecting.completeError(ChatConnectionException(code));
    }
    if (ready != null && !ready.isCompleted) {
      ready.completeError(ChatConnectionException(code));
    }
    final pending = List<_PendingCommand<Object?>>.from(_commands);
    _commands.clear();
    for (final command in pending) {
      command.deadline?.cancel();
      command.resource?.cancel();
      if (!command.completer.isCompleted) {
        command.completer.completeError(ChatConnectionException(code));
      }
    }
    if (handshakeClient != null) {
      _closeActions.add(
        _CloseAction(() async {
          handshakeClient.close(force: true);
        }),
      );
    }
    if (subscription != null) {
      _closeActions.add(_CloseAction(subscription.cancel));
    }
    if (socket != null) {
      _closeActions.add(_CloseAction(socket.close));
    }
    if (attachments != null) {
      _closeActions.add(_CloseAction(attachments.dispose));
    }
    final callback = notify && !_disposed ? _onDisconnected : null;
    late final Future<void> created;
    created =
        () async {
          try {
            await _closeResources();
          } finally {
            if (callback != null && !_disposed) {
              try {
                await callback().timeout(_responseDeadline);
              } catch (_) {
                /* 回调不改变资源关闭结果。 / The callback does not change the result of resource closure. */
              }
            }
          }
        }().whenComplete(() {
          if (identical(_disconnecting, created)) {
            _disconnecting = null;
          }
        });
    _disconnecting = created;
    return created;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _onEvent = null;
    _onDisconnected = null;
    await _disconnect('transport_disposed', notify: false);
    await _closeResources();
  }
}

const _wakePendingKey = 'chat.push.wake_pending';

/// 将平台的无内容推送转换为聊天唤醒，消费后台标记后由聊天运行时补拉。 / Convert content-free platform pushes into chat wakes and let the chat runtime sync after consuming the background flag.
class ChatPushService {
  ChatPushService({
    AppPushService? appPushService,
    Future<AppPushToken> Function()? tokenProvider,
  }) : _appPushService = appPushService ?? AppPushService(),
       _tokenProvider = tokenProvider;

  final AppPushService _appPushService;
  final Future<AppPushToken> Function()? _tokenProvider;
  final StreamController<ChatPushWake> _wakeController =
      StreamController<ChatPushWake>.broadcast();
  final StreamController<AppPushToken> _tokenController =
      StreamController<AppPushToken>.broadcast();
  StreamSubscription<Map<String, dynamic>>? _messageSubscription;
  StreamSubscription<AppPushToken>? _tokenSubscription;

  Stream<ChatPushWake> get wakes => _wakeController.stream;

  Stream<AppPushToken> get tokenChanges => _tokenController.stream;

  Future<AppPushToken> initialize() async {
    final custom = _tokenProvider;
    if (custom != null) return custom();
    final token = await _appPushService.initialize();
    _messageSubscription ??= _appPushService.foregroundMessages.listen(
      _handleMessage,
    );
    _tokenSubscription ??= _appPushService.tokenChanges.listen(
      (next) => _tokenController.add(next),
    );
    return token;
  }

  static final _noticeId = RegExp(r'^[a-f0-9]{64}$');

  static bool isWakeData(Map<String, dynamic> data) {
    final noticeId = data['notice_id'];
    return data.length == 2 &&
        data['event'] == 'chat_wake' &&
        noticeId is String &&
        _noticeId.hasMatch(noticeId);
  }

  static Future<void> storeWake() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_wakePendingKey, true);
  }

  Future<bool> takePendingWake() async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getBool(_wakePendingKey) ?? false;
    await prefs.remove(_wakePendingKey);
    return pending;
  }

  void _handleMessage(Map<String, dynamic> data) {
    if (!isWakeData(data)) return;
    _wakeController.add(const ChatPushWake());
  }

  Future<void> dispose() async {
    await _messageSubscription?.cancel();
    await _tokenSubscription?.cancel();
    await _wakeController.close();
    await _tokenController.close();
  }
}

/// Firebase后台isolate只持久记录无内容唤醒，前台唯一ChatRuntime恢复后再补拉端到端密文。 / Firebase background isolate only persistently records no content wake-up, and the only ChatRuntime in the foreground is restored before pulling the end-to-end citertext.
@pragma('vm:entry-point')
Future<void> chatRuntimeBackgroundHandler(RemoteMessage message) async {
  if (!ChatPushService.isWakeData(message.data)) return;
  try {
    await ChatRuntime.runStartupPreflight<void>(
      operation: () async {
        await ensureAppFirebaseReady();
        await ChatPushService.storeWake();
      },
    );
  } catch (error) {
    AppLog.d('chat background mailbox wake deferred: $error');
  }
}
