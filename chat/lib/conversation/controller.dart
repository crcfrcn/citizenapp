// 协调消息快照、会话列表及刷新动作。 / Coordinate message snapshots, session lists and refresh actions.

import 'dart:async';

import 'package:chat/error.dart';
import 'package:chat/message/content.dart';
import 'package:chat/message/flow.dart';
import 'package:chat/message/view.dart';
import 'package:chat/models.dart';
import 'package:chat/runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';

// 管理会话本地快照、乐观消息、通知刷新和前后台生命周期。 / Manage session local snapshots, optimistic messages, notification refreshes and front-end lifecycle.

typedef ChatMessageSnapshot = ({
  List<ChatStoredMessage> messages,
  int integrityFailureCount,
});
typedef ChatLoadMessageSnapshotCallback =
    Future<ChatMessageSnapshot> Function();
typedef ChatSendTextCallback = Future<void> Function(String text);
typedef ChatSendMediaCallback = Future<void> Function(
  ChatMediaDraft media, {
  ChatMediaLocalCommitNotifier? onLocalCommitted,
});
typedef ChatSendStickerCallback = Future<void> Function(
  String packId,
  String stickerId,
);
typedef ChatSyncCallback = Future<int> Function();
typedef ChatStartRealtimeCallback = Future<Future<void> Function()?> Function({
  required Future<void> Function() onNotice,
  Future<void> Function(bool ready)? onConnectionChanged,
});
typedef ChatDownloadAttachmentCallback =
    Future<ChatDownloadedAttachment> Function(String controlPlaintext);
typedef ChatResolveMediaPathsCallback = Future<Map<String, String>> Function(
  List<ChatContent> contents,
);
typedef ChatMarkReadCallback = Future<void> Function(int readThroughMillis);
typedef ChatControllerPauseCallback = Future<void> Function();

/// 单个会话的通用 UI 运行控制器。 / The general UI running controller for a single session.
///
/// 控制器只管理本地消息快照、乐观气泡、WSS 通知、数据刷新和前后台生命周期。 / The controller only manages local message snapshots, optimistic bubbles, WSS notifications, data refresh and front-end lifecycle.
/// 完整会话页从同一 ChatRuntime 生成这些运行回调；产品App只提供展示、发送资格和产品动作。 / The complete session page generates these run callbacks from the same ChatRuntime; the product app only provides display, sending qualifications and product actions.
class ChatConversationController extends ChangeNotifier
    with WidgetsBindingObserver {
  ChatConversationController({
    required this.conversationId,
    required this.currentUserId,
    required this.loadSnapshot,
    required this.onSendText,
    required this.onSendMedia,
    required this.onSendSticker,
    required this.onSync,
    required this.onStartRealtime,
    required this.onDownloadAttachment,
    required this.onResolveMediaPaths,
    required this.onMarkRead,
    required this.isVisible,
    this.onPause,
    this.mediaLimits = const ChatMediaLimits(),
  });

  final String conversationId;
  final String currentUserId;
  final ChatLoadMessageSnapshotCallback loadSnapshot;
  final ChatSendTextCallback? onSendText;
  final ChatSendMediaCallback? onSendMedia;
  final ChatSendStickerCallback? onSendSticker;
  final ChatSyncCallback? onSync;
  final ChatStartRealtimeCallback? onStartRealtime;
  final ChatDownloadAttachmentCallback? onDownloadAttachment;
  final ChatResolveMediaPathsCallback? onResolveMediaPaths;
  final ChatMarkReadCallback? onMarkRead;
  final bool Function() isVisible;
  final ChatControllerPauseCallback? onPause;
  final ChatMediaLimits mediaLimits;

  final InMemoryChatController chatController = InMemoryChatController();
  final Map<String, String> _resolvedMediaPaths = <String, String>{};
  final Map<String, Message> _optimisticMessages = <String, Message>{};
  Future<void> Function()? _stopRealtime;
  Future<void>? _openCoordinatorInFlight;
  bool _started = false;
  bool _disposed = false;
  bool _appResumed = false;
  bool _realtimeConnecting = false;
  bool _realtimeConnected = false;
  bool _loading = true;
  bool _attachmentBusy = false;
  int _messageReloadGeneration = 0;
  int? _renderedMessageFingerprint;
  int _optimisticMessageSequence = 0;

  bool get loading => _loading;
  bool get attachmentBusy => _attachmentBusy;
  int get optimisticMessageCount => _optimisticMessages.length;

  /// 启动一次控制器。重复调用不会重复注册生命周期或建立实时订阅。 / Start the controller once. Repeated calls will not duplicate lifecycle registration or real-time subscriptions.
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _requestOpenCoordinate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      _appResumed = true;
      _requestOpenCoordinate();
      return;
    }
    _appResumed = false;
    if (onPause != null) {
      unawaited(onPause!());
    }
    _pauseSync();
  }

  void _recordFailure(Object error) {
    debugPrint(
      '[ChatTrace] direction=ui stage=conversation code=${chatDiagnosticCode(error)}',
    );
  }

  /// 主动暂停实时订阅；再次进入前台时由生命周期统一恢复。 / Actively suspend real-time subscription; when entering the front desk again, it will be restored by lifecycle.
  void pause() {
    if (_disposed) {
      return;
    }
    if (onPause != null) {
      unawaited(onPause!());
    }
    _pauseSync();
  }

  void _requestOpenCoordinate() {
    if (_disposed || !_appResumed || _openCoordinatorInFlight != null) {
      return;
    }
    late final Future<void> created;
    created = _syncOnOpen().whenComplete(() {
      if (identical(_openCoordinatorInFlight, created)) {
        _openCoordinatorInFlight = null;
      }
    });
    _openCoordinatorInFlight = created;
    unawaited(created.catchError((_) {}));
  }

  /// 读取本地真值并原位刷新消息。网络通知只负责触发此方法。 / Read the local truth and refresh the message in place. Network notifications are only responsible for triggering this method.
  Future<void> reloadMessages() async {
    if (_disposed) {
      return;
    }
    final generation = ++_messageReloadGeneration;
    try {
      final batch = await loadSnapshot();
      if (_disposed || generation != _messageReloadGeneration) {
        return;
      }
      final messages = batch.messages;
      final fingerprint = Object.hashAll(
        messages.map(
          (message) => Object.hash(
            message.messageId,
            message.direction,
            message.messageKind,
            message.deliveryState,
            message.createdAtMillis,
            message.plaintext,
          ),
        ),
      );
      if (_renderedMessageFingerprint != fingerprint) {
        await chatController.setMessages(
          _visibleMessages(messages),
          animated: false,
        );
        if (_disposed || generation != _messageReloadGeneration) {
          return;
        }
        _renderedMessageFingerprint = fingerprint;
      }
      unawaited(_resolveAndApplyMediaPaths(messages, generation));
      _commitReloadState(generation);
      unawaited(_markRead(messages, generation));
    } catch (error) {
      _recordFailure(error);
      _commitReloadState(generation);
    }
  }

  Future<void> _markRead(
    List<ChatStoredMessage> messages,
    int generation,
  ) async {
    final callback = onMarkRead;
    if (callback == null || messages.isEmpty || !_appResumed || !isVisible()) {
      return;
    }
    final readThroughMillis = messages
        .map((message) => message.createdAtMillis)
        .reduce((left, right) => left > right ? left : right);
    try {
      await callback(readThroughMillis);
    } catch (_) {
      // 已读写入失败时保留未读数；下次当前页快照刷新会自然重试。 / If the read and write fails, the unread number will be kept; the next time the current page snapshot is refreshed, it will retry naturally.
    }
    if (_disposed || generation != _messageReloadGeneration) {
      return;
    }
  }

  void _commitReloadState(int generation) {
    if (_disposed || generation != _messageReloadGeneration) {
      return;
    }
    if (!_loading) {
      return;
    }
    _loading = false;
    notifyListeners();
  }

  Future<void> _resolveAndApplyMediaPaths(
    List<ChatStoredMessage> messages,
    int generation,
  ) async {
    final resolver = onResolveMediaPaths;
    if (resolver == null) {
      return;
    }
    try {
      final contents = <ChatContent>[];
      for (final message in messages) {
        final content = ChatPayloadCodec.decode(message.plaintext ?? '');
        final attachmentId = content.attachmentId ?? '';
        if (!content.isMedia || attachmentId.isEmpty) {
          continue;
        }
        if (mediaLimits.exceedsForKind(content.kind, content.byteSize ?? 0)) {
          continue;
        }
        if (!_resolvedMediaPaths.containsKey(attachmentId)) {
          contents.add(content);
        }
      }
      if (contents.isEmpty) {
        return;
      }
      final paths = await resolver(contents);
      if (_disposed ||
          generation != _messageReloadGeneration ||
          paths.isEmpty) {
        return;
      }
      _resolvedMediaPaths.addAll(paths);
      await chatController.setMessages(
        _visibleMessages(messages),
        animated: false,
      );
    } catch (_) {
      // 媒体尚未到达时保留占位，不把附件缓存状态误报为正文读取失败。 / When the media has not arrived, it will retain the placehold, and the cache status of the attachment will not be misreported as a text reading failure.
    }
  }

  Future<void> _syncOnOpen() async {
    await reloadMessages();
    if (!_disposed) {
      await _startRealtime();
    }
  }

  Future<bool> _startRealtime() async {
    final starter = onStartRealtime;
    if (!_appResumed || starter == null || _disposed) {
      return false;
    }
    if (_stopRealtime != null || _realtimeConnecting) {
      return _realtimeConnected;
    }
    _realtimeConnecting = true;
    try {
      final stop = await starter(
        onNotice: reloadMessages,
        onConnectionChanged: (ready) async {
          if (_disposed || !_appResumed) {
            return;
          }
          _realtimeConnected = ready;
        },
      );
      if (_disposed || !_appResumed) {
        await stop?.call();
        return false;
      }
      _stopRealtime = stop;
      return stop != null;
    } catch (_) {
      // 实时连接由Runtime静默恢复；连接状态只在聊天列表展示。 / The real-time connection is silently restored by Runtime; the connection status is only displayed in the chat list.
      return false;
    } finally {
      _realtimeConnecting = false;
    }
  }

  /// 用户重试复用原会话发送入口；网络恢复仍由账户Hub单飞处理。 / The user retrys to reuse the original session to send the entrance; the network recovery is still handled by the account Hub alone.
  Future<void> retry() async {
    await _syncAndReload(silent: false);
  }

  Future<bool> _syncAndReload({required bool silent}) async {
    final ok = await _syncOnly(silent: silent);
    if (!ok) {
      return false;
    }
    await reloadMessages();
    return true;
  }

  Future<bool> _syncOnly({required bool silent}) async {
    final sync = onSync;
    if (sync == null) {
      if (!silent) {}
      return false;
    }
    try {
      await sync();
      return true;
    } catch (error) {
      if (!silent) {
        _recordFailure(error);
      }
      return false;
    }
  }

  void _pauseSync() {
    final stop = _stopRealtime;
    _stopRealtime = null;
    if (stop != null) {
      unawaited(stop());
    }
  }

  List<Message> _visibleMessages(List<ChatStoredMessage> storedMessages) {
    final messages = <Message>[
      ...storedMessagesToChatMessages(
        storedMessages,
        currentUserId: currentUserId,
        mediaLimits: mediaLimits,
        resolveLocalMediaPath: (content) =>
            _resolvedMediaPaths[content.attachmentId],
      ),
      ..._optimisticMessages.values,
    ];
    messages.sort((left, right) {
      final leftAt = left.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final rightAt = right.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return leftAt.compareTo(rightAt);
    });
    return messages;
  }

  String _nextOptimisticMessageId() {
    _optimisticMessageSequence += 1;
    return 'local:$conversationId:'
        '${DateTime.now().microsecondsSinceEpoch}:$_optimisticMessageSequence';
  }

  Map<String, dynamic> _optimisticMetadata(ChatMessageKind kind) =>
      <String, dynamic>{
        'conversation_id': conversationId,
        'direction': 'outgoing',
        'is_mine': true,
        'message_kind': kind.name,
        'optimistic': true,
      };

  Message _optimisticTextMessage(String text) => Message.text(
    id: _nextOptimisticMessageId(),
    authorId: currentUserId,
    createdAt: DateTime.now().toUtc(),
    text: text,
    metadata: _optimisticMetadata(ChatMessageKind.text),
  );

  Message _optimisticStickerMessage(String packId, String stickerId) =>
      Message.custom(
        id: _nextOptimisticMessageId(),
        authorId: currentUserId,
        createdAt: DateTime.now().toUtc(),
        metadata: <String, dynamic>{
          ..._optimisticMetadata(ChatMessageKind.sticker),
          'pack_id': packId,
          'sticker_id': stickerId,
        },
      );

  Message _optimisticMediaMessage(ChatMediaDraft draft) {
    final id = _nextOptimisticMessageId();
    final createdAt = DateTime.now().toUtc();
    final metadata = <String, dynamic>{
      ..._optimisticMetadata(draft.kind),
      'attachment_id': id,
      'file_name': draft.fileName,
    };
    return switch (draft.kind) {
      ChatMessageKind.image => Message.image(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        width: draft.width?.toDouble(),
        height: draft.height?.toDouble(),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.video => Message.video(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        name: draft.fileName,
        width: draft.width?.toDouble(),
        height: draft.height?.toDouble(),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.audio => Message.audio(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        duration: Duration(milliseconds: draft.durationMs ?? 0),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.file => Message.file(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        name: draft.fileName,
        size: draft.byteSize,
        mimeType: draft.contentType,
        metadata: metadata,
      ),
      ChatMessageKind.text ||
      ChatMessageKind.sticker ||
      ChatMessageKind.transfer => throw StateError('非媒体消息不能进入媒体气泡'),
    };
  }

  Future<void> _insertOptimisticMessage(Message message) async {
    _optimisticMessages[message.id] = message;
    await chatController.insertMessage(message, animated: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> _discardOptimisticMessages(Iterable<String> messageIds) async {
    var removed = false;
    for (final messageId in messageIds) {
      removed = _optimisticMessages.remove(messageId) != null || removed;
    }
    if (removed && !_disposed) {
      await reloadMessages();
    }
  }

  Future<void> sendText(String text) async {
    final normalized = text.trim();
    if (normalized.isEmpty || _disposed) {
      return;
    }
    final sender = onSendText;
    if (sender == null) {
      return;
    }
    final optimistic = _optimisticTextMessage(normalized);
    await _insertOptimisticMessage(optimistic);
    try {
      await sender(normalized);
      await _discardOptimisticMessages(<String>[optimistic.id]);
    } catch (error) {
      await _discardOptimisticMessages(<String>[optimistic.id]);
      _recordFailure(error);
    }
  }

  Future<void> sendMediaDrafts(Iterable<ChatMediaDraft> drafts) async {
    if (_attachmentBusy || _disposed) {
      return;
    }
    final sender = onSendMedia;
    if (sender == null) {
      return;
    }
    final prepared = drafts.toList(growable: false);
    _attachmentBusy = true;
    notifyListeners();
    final pending = <({ChatMediaDraft draft, Message message})>[];
    for (final draft in prepared) {
      final message = _optimisticMediaMessage(draft);
      pending.add((draft: draft, message: message));
      await _insertOptimisticMessage(message);
    }
    try {
      for (final item in pending) {
        var reconciled = false;
        await sender(
          item.draft,
          onLocalCommitted: () async {
            if (reconciled) {
              return;
            }
            reconciled = true;
            await _discardOptimisticMessages(<String>[item.message.id]);
          },
        );
        if (!reconciled) {
          await _discardOptimisticMessages(<String>[item.message.id]);
        }
      }
    } catch (error) {
      await _discardOptimisticMessages(pending.map((item) => item.message.id));
      _recordFailure(error);
    } finally {
      if (!_disposed) {
        _attachmentBusy = false;
        notifyListeners();
      }
    }
  }

  Future<void> sendSticker(String packId, String stickerId) async {
    if (_disposed) {
      return;
    }
    final sender = onSendSticker;
    if (sender == null) {
      return;
    }
    final optimistic = _optimisticStickerMessage(packId, stickerId);
    await _insertOptimisticMessage(optimistic);
    try {
      await sender(packId, stickerId);
      await _discardOptimisticMessages(<String>[optimistic.id]);
    } catch (error) {
      await _discardOptimisticMessages(<String>[optimistic.id]);
      _recordFailure(error);
    }
  }

  Future<ChatDownloadedAttachment?> downloadAttachment(
    String controlPlaintext,
  ) async {
    final downloader = onDownloadAttachment;
    if (downloader == null) {
      return null;
    }
    try {
      final downloaded = await downloader(controlPlaintext);
      await reloadMessages();
      return downloaded;
    } catch (error) {
      _recordFailure(error);
      return null;
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _messageReloadGeneration += 1;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _pauseSync();
    chatController.dispose();
    super.dispose();
  }
}

typedef ChatConversationListCoordinateCallback = Future<void> Function();
typedef ChatConversationListRefreshCallback = Future<bool> Function(
  String scope,
);

/// 会话列表只协调生命周期、WSS订阅和本地刷新；恢复与补发由Runtime唯一处理。 / The session list only coordinates lifecycle, WSS subscription and local refresh; recovery and reissue are only handled by Runtime.
///
/// 控制器直接持有同一 ChatRuntime；产品列表只提供业务数据刷新，不接触具体实时连接入口。 / The controller directly holds the same ChatRuntime; the product list only provides business data refresh and does not touch the specific real-time connection entrance.
class ChatConversationListController extends ChangeNotifier
    with WidgetsBindingObserver {
  ChatConversationListController({
    required ChatRuntime runtime,
    required this.onCoordinate,
    required this.onRefresh,
  }) : _runtime = runtime;

  final ChatRuntime _runtime;
  final ChatConversationListCoordinateCallback onCoordinate;
  final ChatConversationListRefreshCallback onRefresh;
  Future<void> Function()? _stopRealtime;
  Future<void>? _coordinatorInFlight;
  String? _scope;
  bool _started = false;
  bool _disposed = false;
  bool _visible = false;
  bool _appResumed = false;
  bool _realtimeConnecting = false;
  bool _realtimeConnected = false;
  int _realtimeGeneration = 0;
  bool _realtimeFailed = false;

  /// 初次握手和正常重连静默；实际尝试失败后只交付列表顶部的中性状态文字。 / The first handshake and normal reconnection are silent; after the actual attempt fails, only the neutral state text at the top of the list is delivered.
  String? get connectionLabel =>
      isActive && _scope != null && _realtimeFailed ? '连接中' : null;

  bool get isActive => !_disposed && _visible && _appResumed;

  void start({required bool visible}) {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _visible = visible;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void setVisible(bool visible) {
    if (_disposed || _visible == visible) {
      return;
    }
    _visible = visible;
    if (isActive) {
      requestCoordinate();
    } else {
      _stopSync(clearScope: false);
    }
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) {
      return;
    }
    _appResumed = state == AppLifecycleState.resumed;
    if (isActive) {
      requestCoordinate();
    } else {
      _stopSync(clearScope: false);
    }
    notifyListeners();
  }

  void requestCoordinate() {
    if (!isActive || _coordinatorInFlight != null) {
      return;
    }
    late final Future<void> created;
    created = onCoordinate().whenComplete(() {
      if (identical(_coordinatorInFlight, created)) {
        _coordinatorInFlight = null;
      }
    });
    _coordinatorInFlight = created;
    unawaited(created.catchError((_) {}));
  }

  void configureScope(String scope) {
    final normalized = scope.trim();
    if (!isActive || normalized.isEmpty) {
      pause();
      return;
    }
    if (_scope != normalized) {
      _stopSync(clearScope: true);
      _scope = normalized;
    }
    unawaited(_startRealtime(normalized));
  }

  void synchronizeScope(String scope) {
    configureScope(scope);
    if (isActive && _scope == scope.trim()) {
      unawaited(_refresh(scope.trim()));
    }
  }

  void pause() => _stopSync(clearScope: true);

  Future<bool> _startRealtime(String scope) async {
    if (!isActive || scope != _scope) {
      return false;
    }
    if (_stopRealtime != null || _realtimeConnecting) {
      return _realtimeConnected;
    }
    _realtimeConnecting = true;
    final generation = _realtimeGeneration;
    bool current() =>
        isActive && _scope == scope && generation == _realtimeGeneration;
    try {
      final stop = await _runtime.startRealtimeSync(
        onNotice: () async {
          await _refresh(scope);
        },
        onConnectionChanged: (ready) async {
          if (!current()) {
            return;
          }
          _realtimeConnected = ready;
          _realtimeFailed = !ready;
          notifyListeners();
        },
      );
      if (!current()) {
        await stop?.call();
        return false;
      }
      _stopRealtime = stop;
      return _realtimeConnected;
    } catch (_) {
      if (current()) {
        _realtimeConnected = false;
        _realtimeFailed = true;
      }
      return false;
    } finally {
      if (current()) {
        _realtimeConnecting = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _refresh(String scope) async {
    if (!isActive || _scope != scope) {
      return false;
    }
    try {
      return await onRefresh(scope);
    } catch (_) {
      return false;
    }
  }

  void _stopSync({required bool clearScope}) {
    _realtimeGeneration++;
    _realtimeConnecting = false;
    _realtimeConnected = false;
    _realtimeFailed = false;
    final stop = _stopRealtime;
    _stopRealtime = null;
    if (clearScope) {
      _scope = null;
    }
    if (stop != null) {
      unawaited(stop());
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _stopSync(clearScope: true);
    super.dispose();
  }
}
