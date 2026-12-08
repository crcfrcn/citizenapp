import 'dart:async';
import 'dart:math';

import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:language/language.dart';

// 展示通话页面并提供协调器作用域。 / Display the call page and provide the coordinator scope.

// 展示语音或视频通话状态，并提供接听、挂断和媒体控制。 / Display the status of voice or video calls, and provide answering, hanging up and media control.

Future<void> openOutgoingCallPage(
  BuildContext context, {
  required ChatCallCoordinator coordinator,
  required String localUserId,
  required String peerUserId,
  required String title,
  required bool video,
}) async {
  try {
    final handle = await coordinator.startOutgoing(
      localUserId: localUserId,
      peerUserId: peerUserId,
      title: title,
      video: video,
    );
    if (!context.mounted) {
      await handle.session.hangUp();
      return;
    }
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => CallPage(handle: handle)));
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiUnableToInitiateA)),
      );
    }
  }
}

Future<void> openIncomingCallPage(
  BuildContext context,
  ChatCallHandle handle,
) => Navigator.of(
  context,
).push<void>(MaterialPageRoute(builder: (_) => CallPage(handle: handle)));

class CallPage extends StatefulWidget {
  const CallPage({super.key, required this.handle});
  final ChatCallHandle handle;

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  late DirectCallState _state = widget.handle.session.state;
  StreamSubscription<DirectCallState>? _subscription;
  bool _microphoneEnabled = true;
  bool _cameraEnabled = true;
  bool _speakerEnabled = false;
  bool _closing = false;
  Timer? _autoCloseTimer;

  @override
  void initState() {
    super.initState();
    _speakerEnabled = widget.handle.session.mediaKind == CallMediaKind.video;
    _subscription = widget.handle.session.states.listen(_handleState);
    if (!widget.handle.incoming) {
      unawaited(widget.handle.session.start());
    }
  }

  void _handleState(DirectCallState state) {
    if (!mounted) return;
    setState(() => _state = state);
    if (state.isTerminal && !_closing) {
      _closing = true;
      _autoCloseTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
  }

  @override
  void dispose() {
    _autoCloseTimer?.cancel();
    unawaited(_subscription?.cancel());
    if (!_state.isTerminal) unawaited(widget.handle.session.hangUp());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.handle.session.mediaKind == CallMediaKind.video;
    final peer = widget.handle.peer is FlutterCallPeer
        ? widget.handle.peer as FlutterCallPeer
        : null;
    return PopScope<void>(
      canPop: _state.isTerminal,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(widget.handle.session.hangUp());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0D171A),
        body: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (video && peer != null)
                RTCVideoView(
                  peer.remoteRenderer,
                  key: const ValueKey('call-remote-video'),
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                )
              else
                _VoiceBackdrop(title: widget.handle.title),
              Positioned(
                top: AppLayout.scaled(context, 24),
                left: AppLayout.scaled(context, 24),
                right: AppLayout.scaled(context, 24),
                child: Column(
                  children: [
                    Text(
                      widget.handle.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: AppLayout.scaled(context, 20),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaled(context, 8)),
                    Text(
                      _statusText(_state),
                      key: const ValueKey('call-status'),
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: AppLayout.scaled(context, 14),
                      ),
                    ),
                  ],
                ),
              ),
              if (video && peer != null)
                Positioned(
                  top: AppLayout.scaled(context, 92),
                  right: AppLayout.scaled(context, 18),
                  width: AppLayout.scaled(context, 112),
                  height: AppLayout.scaled(context, 156),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaled(context, 16),
                    ),
                    child: RTCVideoView(
                      peer.localRenderer,
                      key: const ValueKey('call-local-video'),
                      mirror: true,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: AppLayout.scaled(context, 38),
                child: _buildControls(peer, video),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControls(FlutterCallPeer? peer, bool video) {
    if (_state.phase == DirectCallPhase.incoming) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _CallButton(
            key: const ValueKey('call-reject'),
            icon: Icons.call_end_rounded,
            label: '拒绝',
            color: Theme.of(context).colorScheme.error,
            onPressed: widget.handle.session.hangUp,
          ),
          _CallButton(
            key: const ValueKey('call-accept'),
            icon: video ? Icons.videocam_rounded : Icons.call_rounded,
            label: '接听',
            color: const Color(0xFF2E9D62),
            onPressed: widget.handle.session.accept,
          ),
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _CallButton(
          key: const ValueKey('call-microphone'),
          icon: _microphoneEnabled ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: _microphoneEnabled ? '静音' : '取消静音',
          onPressed: peer == null
              ? null
              : () async {
                  _microphoneEnabled = !_microphoneEnabled;
                  await peer.setMicrophoneEnabled(_microphoneEnabled);
                  if (mounted) setState(() {});
                },
        ),
        _CallButton(
          key: const ValueKey('call-hangup'),
          icon: Icons.call_end_rounded,
          label: '挂断',
          color: Theme.of(context).colorScheme.error,
          onPressed: widget.handle.session.hangUp,
        ),
        if (video)
          _CallButton(
            key: const ValueKey('call-camera'),
            icon: _cameraEnabled
                ? Icons.videocam_rounded
                : Icons.videocam_off_rounded,
            label: _cameraEnabled ? '关闭摄像头' : '打开摄像头',
            onPressed: peer == null
                ? null
                : () async {
                    _cameraEnabled = !_cameraEnabled;
                    await peer.setCameraEnabled(_cameraEnabled);
                    if (mounted) setState(() {});
                  },
          )
        else
          _CallButton(
            key: const ValueKey('call-speaker'),
            icon: _speakerEnabled
                ? Icons.volume_up_rounded
                : Icons.hearing_rounded,
            label: '扬声器',
            onPressed: peer == null
                ? null
                : () async {
                    _speakerEnabled = !_speakerEnabled;
                    await peer.setSpeakerEnabled(_speakerEnabled);
                    if (mounted) setState(() {});
                  },
          ),
      ],
    );
  }
}

String _statusText(DirectCallState state) => switch (state.phase) {
  DirectCallPhase.incoming => '邀请你进行通话',
  DirectCallPhase.calling => '正在呼叫',
  DirectCallPhase.connecting => '正在建立安全直连',
  DirectCallPhase.connected => '通话中',
  DirectCallPhase.ended => '通话已结束',
  DirectCallPhase.failed => state.reason ?? '通话失败',
};

class _VoiceBackdrop extends StatelessWidget {
  const _VoiceBackdrop({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF173A3A), Color(0xFF071013)],
      ),
    ),
    alignment: Alignment.center,
    child: CircleAvatar(
      radius: AppLayout.scaled(context, 58),
      backgroundColor: Colors.white12,
      child: Text(
        title.isEmpty ? '?' : title.characters.first,
        style: TextStyle(
          color: Colors.white,
          fontSize: AppLayout.scaled(context, 46),
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

class _CallButton extends StatelessWidget {
  const _CallButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color = Colors.white24,
  });

  final IconData icon;
  final String label;
  final Future<void> Function()? onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton.filled(
        onPressed: onPressed == null ? null : () => unawaited(onPressed!()),
        style: IconButton.styleFrom(
          backgroundColor: color,
          disabledBackgroundColor: Colors.white10,
          minimumSize: Size.square(AppLayout.scaled(context, 58)),
        ),
        icon: Icon(icon, color: Colors.white),
      ),
      SizedBox(height: AppLayout.scaled(context, 7)),
      Text(
        label,
        style: TextStyle(
          color: Colors.white70,
          fontSize: AppLayout.scaled(context, 12),
        ),
      ),
    ],
  );
}

// 向会话页面共享通话协调器和当前通话状态。 / Share the call coordinator and current call status with the session page.

class ChatCallScope extends InheritedWidget {
  const ChatCallScope({
    super.key,
    required this.coordinator,
    required super.child,
  });

  final ChatCallCoordinator coordinator;

  static ChatCallScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatCallScope>();

  @override
  bool updateShouldNotify(ChatCallScope oldWidget) =>
      !identical(coordinator, oldWidget.coordinator);
}

// 协调通话会话、信令和可重试资源清理。 / Coordinate call sessions, signaling and retryable resource cleaning.

// 协调唯一活动的一对一通话、信令、忙线及可重试资源清理。 / Coordinate the one-on-one call, signaling, busy line and retry resource cleaning of the only activity.

typedef ChatCallPeerFactory = CallPeer Function();
typedef ChatCallUserReader = Future<String> Function();

class ChatCallHandle {
  const ChatCallHandle({
    required this.session,
    required this.peer,
    required this.title,
    required this.incoming,
  });

  final DirectCallSession session;
  final CallPeer peer;
  final String title;
  final bool incoming;
}

/// 通过App提供的信令传输协调唯一活动的一对一通话。 / One-on-one calls that coordinate the only activity through the signaling transmission provided by the App.
class ChatCallCoordinator {
  ChatCallCoordinator({
    required CallTransport transport,
    required ChatCallUserReader readLocalUserId,
    ChatCallPeerFactory? peerFactory,
    Random? random,
  }) : _transport = transport,
       _readLocalUserId = readLocalUserId,
       _peerFactory = peerFactory ?? FlutterCallPeer.new,
       _random = random ?? Random.secure();

  final CallTransport _transport;
  final ChatCallUserReader _readLocalUserId;
  final ChatCallPeerFactory _peerFactory;
  final Random _random;
  final StreamController<ChatCallHandle> _incoming =
      StreamController<ChatCallHandle>.broadcast(sync: true);
  ChatCallHandle? _active;
  StreamSubscription<DirectCallState>? _activeState;
  bool _disposed = false;
  final Set<ChatCallHandle> _calls = <ChatCallHandle>{};

  Stream<ChatCallHandle> get incomingCalls => _incoming.stream;
  ChatCallHandle? get activeCall => _active;

  Future<ChatCallHandle> startOutgoing({
    required String localUserId,
    required String peerUserId,
    required String title,
    required bool video,
  }) async {
    if (_disposed) throw StateError('通话协调器已关闭');
    if (_active != null) throw StateError('当前已有通话');
    if (localUserId.isEmpty || peerUserId.isEmpty) {
      throw StateError('通话身份不完整');
    }
    final peer = _peerFactory();
    final session = DirectCallSession.outgoing(
      connectionId: _newConnectionId(),
      localUserId: localUserId,
      remoteUserId: peerUserId,
      mediaKind: video ? CallMediaKind.video : CallMediaKind.voice,
      transport: _transport,
      peer: peer,
    );
    final handle = ChatCallHandle(
      session: session,
      peer: peer,
      title: title,
      incoming: false,
    );
    _setActive(handle);
    return handle;
  }

  Future<void> handleSignal({
    required String senderUserId,
    required Map<String, Object?> signalWire,
  }) async {
    if (_disposed || senderUserId.isEmpty) return;
    final signal = CallSignal.fromWire(signalWire);
    final active = _active;
    if (active != null) {
      if (active.session.connectionId == signal.connectionId &&
          active.session.remoteUserId == senderUserId) {
        await active.session.receive(signal);
      } else if (signal.kind == CallSignalKind.offer) {
        await _transport.sendSignal(
          recipientUserId: senderUserId,
          signal: CallSignal.control(
            kind: CallSignalKind.hangup,
            connectionId: signal.connectionId,
          ),
        );
      }
      return;
    }
    if (signal.kind != CallSignalKind.offer) return;
    final localUserId = await _readLocalUserId();
    if (_disposed || localUserId.isEmpty) return;
    // 身份读取期间可能已有另一通话；复用唯一活动会话的忙线处理。 / There may be another call during the identity reading; reuse the busy line of the only active session.
    if (_active != null) {
      return handleSignal(senderUserId: senderUserId, signalWire: signalWire);
    }
    final peer = _peerFactory();
    final session = DirectCallSession.incoming(
      connectionId: signal.connectionId,
      localUserId: localUserId,
      remoteUserId: senderUserId,
      mediaKind: signal.containsVideo
          ? CallMediaKind.video
          : CallMediaKind.voice,
      offer: signal,
      transport: _transport,
      peer: peer,
    );
    final handle = ChatCallHandle(
      session: session,
      peer: peer,
      title: senderUserId,
      incoming: true,
    );
    _setActive(handle);
    _incoming.add(handle);
  }

  void _setActive(ChatCallHandle handle) {
    _active = handle;
    _calls.add(handle);
    unawaited(_activeState?.cancel());
    _activeState = handle.session.states.listen((state) {
      if (state.isTerminal && identical(_active, handle)) {
        _active = null;
        unawaited(_activeState?.cancel());
        _activeState = null;
        // 清理成功才释放句柄；失败仍由协调器持有，dispose继续重试。 / After successful cleaning, the handle will be released; failure is still held by the coordinator, and dispose continues to try again.
        scheduleMicrotask(
          () => unawaited(
            handle.session.hangUp().then<void>((_) {
              _calls.remove(handle);
            }, onError: (Object _, StackTrace _) {}),
          ),
        );
      }
    });
  }

  String _newConnectionId() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    final randomHex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'rtc.${DateTime.now().microsecondsSinceEpoch}.$randomHex';
  }

  Future<void> dispose() async {
    _disposed = true;
    Object? failure;
    for (final handle in _calls.toList(growable: false)) {
      try {
        await handle.session.hangUp();
        _calls.remove(handle);
      } catch (error) {
        failure ??= error;
      }
    }
    await _activeState?.cancel();
    _activeState = null;
    _active = null;
    await _incoming.close();
    if (failure != null) throw failure;
  }
}

enum DirectCallPhase { incoming, calling, connecting, connected, ended, failed }

class DirectCallState {
  const DirectCallState(this.phase, {this.reason});
  final DirectCallPhase phase;
  final String? reason;

  bool get isTerminal =>
      phase == DirectCallPhase.ended || phase == DirectCallPhase.failed;
}

/// 一对一 WebRTC 通话状态机。媒体永远只经过 PeerConnection。 / One-to-one WebRTC call status machine. The media will always only go through PeerConnection.
class DirectCallSession {
  DirectCallSession.outgoing({
    required this.connectionId,
    required this.localUserId,
    required this.remoteUserId,
    required this.mediaKind,
    required CallTransport transport,
    required CallPeer peer,
    this.connectionTimeout = const Duration(seconds: 45),
  }) : _transport = transport,
       _peer = peer,
       _outgoing = true,
       _state = const DirectCallState(DirectCallPhase.calling) {
    _bindPeer();
  }

  DirectCallSession.incoming({
    required this.connectionId,
    required this.localUserId,
    required this.remoteUserId,
    required this.mediaKind,
    required CallSignal offer,
    required CallTransport transport,
    required CallPeer peer,
    this.connectionTimeout = const Duration(seconds: 45),
  }) : assert(offer.kind == CallSignalKind.offer),
       _transport = transport,
       _peer = peer,
       _outgoing = false,
       _pendingOffer = offer,
       _state = const DirectCallState(DirectCallPhase.incoming) {
    _bindPeer();
    _armTimeout();
  }

  final String connectionId;
  final String localUserId;
  final String remoteUserId;
  final CallMediaKind mediaKind;
  final Duration connectionTimeout;
  final CallTransport _transport;
  final CallPeer _peer;
  final bool _outgoing;
  final StreamController<DirectCallState> _states =
      StreamController<DirectCallState>.broadcast(sync: true);
  final List<CallIceCandidate> _localIce = <CallIceCandidate>[];
  final List<CallIceCandidate> _remoteIce = <CallIceCandidate>[];
  Future<void> _tail = Future<void>.value();
  late StreamSubscription<CallIceCandidate> _candidateSubscription;
  late StreamSubscription<CallPeerState> _peerStateSubscription;
  DirectCallState _state;
  CallSignal? _pendingOffer;
  Timer? _timeout;
  bool _peerOpened = false;
  bool _remoteDescriptionSet = false;
  bool _negotiationSent = false;
  bool _terminal = false;
  Future<void>? _finishing;
  final Set<int> _released = <int>{};

  DirectCallState get state => _state;
  Stream<DirectCallState> get states => _states.stream;

  void _bindPeer() {
    _candidateSubscription = _peer.localCandidates.listen(
      (candidate) => unawaited(_serial(() => _handleLocalCandidate(candidate))),
    );
    _peerStateSubscription = _peer.states.listen(
      (state) => unawaited(_serial(() => _handlePeerState(state))),
    );
  }

  Future<void> start() => _serial(() async {
    if (!_outgoing || _terminal || _peerOpened) return;
    _armTimeout();
    try {
      await _openPeer();
      if (_terminal) return;
      final description = await _peer.createOffer();
      if (_terminal) return;
      final sent = await _transport.sendSignal(
        recipientUserId: remoteUserId,
        signal: CallSignal.offer(
          connectionId: connectionId,
          sdp: description.sdp,
        ),
      );
      if (_terminal) return;
      if (!sent) {
        await _finish(DirectCallPhase.failed, '对方当前无法接听');
        return;
      }
      _negotiationSent = true;
      await _flushLocalIce();
      _emit(const DirectCallState(DirectCallPhase.calling));
      _armTimeout();
    } catch (_) {
      await _finish(DirectCallPhase.failed, '通话连接失败');
    }
  });

  Future<void> accept() => _serial(() async {
    if (_outgoing || _terminal || _peerOpened) return;
    try {
      final offer = _pendingOffer;
      if (offer == null || offer.sdp == null) {
        await _finish(DirectCallPhase.failed, '通话请求不完整');
        return;
      }
      _emit(const DirectCallState(DirectCallPhase.connecting));
      await _openPeer();
      if (_terminal) return;
      await _setRemoteOffer(offer);
      if (_terminal) return;
      final description = await _peer.createAnswer();
      if (_terminal) return;
      final sent = await _transport.sendSignal(
        recipientUserId: remoteUserId,
        signal: CallSignal.answer(
          connectionId: connectionId,
          sdp: description.sdp,
        ),
      );
      if (_terminal) return;
      if (!sent) {
        await _finish(DirectCallPhase.failed, '对方已离线');
        return;
      }
      _negotiationSent = true;
      await _flushLocalIce();
      _armTimeout();
    } catch (_) {
      await _finish(DirectCallPhase.failed, '通话连接失败');
    }
  });

  Future<void> receive(CallSignal signal) => _serial(() async {
    if (_terminal || signal.connectionId != connectionId) return;
    try {
      switch (signal.kind) {
        case CallSignalKind.offer:
          if (!_peerOpened) {
            _pendingOffer = signal;
          } else {
            await _setRemoteOffer(signal);
            final answer = await _peer.createAnswer();
            await _transport.sendSignal(
              recipientUserId: remoteUserId,
              signal: CallSignal.answer(
                connectionId: connectionId,
                sdp: answer.sdp,
              ),
            );
          }
          break;
        case CallSignalKind.answer:
          if (!_outgoing || !_peerOpened || signal.sdp == null) return;
          await _peer.setRemoteDescription(
            CallSessionDescription(type: 'answer', sdp: signal.sdp!),
          );
          _remoteDescriptionSet = true;
          await _flushRemoteIce();
          _emit(const DirectCallState(DirectCallPhase.connecting));
          break;
        case CallSignalKind.ice:
          final candidate = CallIceCandidate(
            candidate: signal.candidate!,
            sdpMid: signal.sdpMid,
            sdpMLineIndex: signal.sdpMLineIndex,
          );
          if (_remoteDescriptionSet) {
            await _peer.addRemoteCandidate(candidate);
          } else {
            _remoteIce.add(candidate);
          }
          break;
        case CallSignalKind.hangup:
          await _finish(DirectCallPhase.ended, null);
          break;
        case CallSignalKind.iceRestart:
          if (_peerOpened) await _peer.restartIce();
          break;
        case CallSignalKind.peerReady:
          break;
      }
    } catch (_) {
      await _finish(DirectCallPhase.failed, '通话信令处理失败');
    }
  });

  Future<void> hangUp() {
    final notify = !_terminal;
    // 同步进入终态并释放本机资源；网络及已挂起的串行任务不能阻挡挂断。 / Synchronize to the end state and release local resources; the network and suspended serial tasks cannot prevent the hang.
    final closing = _finish(
      _terminal ? _state.phase : DirectCallPhase.ended,
      _state.reason,
    );
    if (notify) {
      unawaited(
        Future<bool>.sync(
          () => _transport.sendSignal(
            recipientUserId: remoteUserId,
            signal: CallSignal.control(
              kind: CallSignalKind.hangup,
              connectionId: connectionId,
            ),
          ),
        ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
    }
    return closing;
  }

  Future<void> _openPeer() async {
    final configuration = await _transport.readIceConfiguration();
    if (_terminal) return;
    await _peer.open(configuration: configuration, mediaKind: mediaKind);
    if (_terminal) {
      await _peer.close();
      return;
    }
    _peerOpened = true;
  }

  Future<void> _setRemoteOffer(CallSignal offer) async {
    await _peer.setRemoteDescription(
      CallSessionDescription(type: 'offer', sdp: offer.sdp!),
    );
    _remoteDescriptionSet = true;
    await _flushRemoteIce();
  }

  Future<void> _handleLocalCandidate(CallIceCandidate candidate) async {
    if (_terminal) return;
    if (!_negotiationSent) {
      _localIce.add(candidate);
      return;
    }
    final sent = await _transport.sendSignal(
      recipientUserId: remoteUserId,
      signal: CallSignal.ice(
        connectionId: connectionId,
        candidate: candidate.candidate,
        sdpMid: candidate.sdpMid,
        sdpMLineIndex: candidate.sdpMLineIndex,
      ),
    );
    if (!sent) await _finish(DirectCallPhase.failed, '通话连接失败');
  }

  Future<void> _flushLocalIce() async {
    final queued = List<CallIceCandidate>.from(_localIce);
    _localIce.clear();
    for (final candidate in queued) {
      await _handleLocalCandidate(candidate);
      if (_terminal) return;
    }
  }

  Future<void> _flushRemoteIce() async {
    final queued = List<CallIceCandidate>.from(_remoteIce);
    _remoteIce.clear();
    for (final candidate in queued) {
      await _peer.addRemoteCandidate(candidate);
    }
  }

  Future<void> _handlePeerState(CallPeerState state) async {
    if (_terminal) return;
    switch (state) {
      case CallPeerState.connected:
        _timeout?.cancel();
        _emit(const DirectCallState(DirectCallPhase.connected));
        break;
      case CallPeerState.disconnected:
      case CallPeerState.failed:
      case CallPeerState.closed:
        await _finish(DirectCallPhase.failed, 'WebRTC 直连已断开');
        break;
      case CallPeerState.fresh:
      case CallPeerState.connecting:
        if (_state.phase != DirectCallPhase.calling) {
          _emit(const DirectCallState(DirectCallPhase.connecting));
        }
        break;
    }
  }

  void _armTimeout() {
    if (_terminal) return;
    _timeout?.cancel();
    _timeout = Timer(
      connectionTimeout,
      () => unawaited(
        _finish(DirectCallPhase.failed, '对方未接听或无法直连').catchError((Object _) {}),
      ),
    );
  }

  void _emit(DirectCallState value) {
    if (_terminal && !value.isTerminal) return;
    _state = value;
    if (!_states.isClosed) _states.add(value);
  }

  Future<void> _finish(DirectCallPhase phase, String? reason) {
    final active = _finishing;
    if (active != null) return active;
    if (!_terminal) {
      _terminal = true;
      _timeout?.cancel();
      _emit(DirectCallState(phase, reason: reason));
    }
    late final Future<void> task;
    task = _releaseResources().whenComplete(() {
      if (identical(_finishing, task)) _finishing = null;
    });
    _finishing = task;
    return task;
  }

  Future<void> _releaseResources() async {
    final actions = <Future<void> Function()>[
      _candidateSubscription.cancel,
      _peerStateSubscription.cancel,
      _peer.close,
      _states.close,
    ];
    Object? failure;
    for (var index = 0; index < actions.length; index++) {
      if (_released.contains(index)) continue;
      try {
        await actions[index]();
        _released.add(index);
      } catch (error) {
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }

  Future<void> _serial(Future<void> Function() operation) {
    final next = _tail.then<void>(
      (_) => operation(),
      onError: (Object _, StackTrace _) => operation(),
    );
    _tail = next.then<void>((_) {}, onError: (_, _) {});
    return next;
  }
}

// 通过现有WebRTC实现通话媒体端口。 / Realize the call media port through the existing WebRTC.

// 以Flutter WebRTC实现通话媒体连接并等待平台子资源清理。 / Use Flutter WebRTC to connect the call media and wait for the platform sub-resources to be cleaned up.

CallPeerState callPeerStateFromRtc(
  RTCPeerConnectionState state,
) => switch (state) {
  RTCPeerConnectionState.RTCPeerConnectionStateNew => CallPeerState.fresh,
  RTCPeerConnectionState.RTCPeerConnectionStateConnecting =>
    CallPeerState.connecting,
  RTCPeerConnectionState.RTCPeerConnectionStateConnected =>
    CallPeerState.connected,
  RTCPeerConnectionState.RTCPeerConnectionStateDisconnected =>
    CallPeerState.disconnected,
  RTCPeerConnectionState.RTCPeerConnectionStateFailed => CallPeerState.failed,
  RTCPeerConnectionState.RTCPeerConnectionStateClosed => CallPeerState.closed,
};

/// 仅用于语音和视频通话的Flutter WebRTC对端。 / Flutter WebRTC peer for voice and video calls only.
///
/// 既不创建数据通道，也不配置TURN。 / It never creates a data channel and never configures TURN.
class FlutterCallPeer implements CallPeer {
  final StreamController<CallIceCandidate> _candidates =
      StreamController<CallIceCandidate>.broadcast(sync: true);
  final StreamController<CallPeerState> _states =
      StreamController<CallPeerState>.broadcast(sync: true);
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  RTCPeerConnection? _connection;
  MediaStream? _localStream;
  CallMediaKind? _mediaKind;
  bool _closed = false;
  bool _localReady = false, _remoteReady = false, _connectionClosed = false;
  final Set<MediaStreamTrack> _stopped = <MediaStreamTrack>{};
  Future<void>? _closing;

  @override
  Stream<CallIceCandidate> get localCandidates => _candidates.stream;

  @override
  Stream<CallPeerState> get states => _states.stream;

  @override
  Future<void> open({
    required CallIceConfiguration configuration,
    required CallMediaKind mediaKind,
  }) async {
    if (_connection != null || _closed) return;
    _mediaKind = mediaKind;
    try {
      await localRenderer.initialize();
      _localReady = true;
      if (_closed) {
        await _closeLate();
        return;
      }
      await remoteRenderer.initialize();
      _remoteReady = true;
      if (_closed) {
        await _closeLate();
        return;
      }
      final connection = await createPeerConnection(<String, dynamic>{
        'iceServers': <Map<String, dynamic>>[
          <String, dynamic>{'urls': configuration.stunUrls},
        ],
        'iceTransportPolicy': 'all',
        'sdpSemantics': 'unified-plan',
      });
      _connection = connection;
      _connectionClosed = false;
      if (_closed) {
        await _closeLate();
        return;
      }
      connection.onIceCandidate = (candidate) {
        final value = candidate.candidate;
        if (!_closed && value != null && value.isNotEmpty) {
          _candidates.add(
            CallIceCandidate(
              candidate: value,
              sdpMid: candidate.sdpMid,
              sdpMLineIndex: candidate.sdpMLineIndex,
            ),
          );
        }
      };
      connection.onConnectionState = (state) {
        if (!_closed) _states.add(callPeerStateFromRtc(state));
      };
      connection.onTrack = (event) {
        if (_closed || event.streams.isEmpty) return;
        remoteRenderer.srcObject = event.streams.first;
      };
      final localStream = await navigator.mediaDevices.getUserMedia(
        <String, dynamic>{
          'audio': <String, dynamic>{
            'echoCancellation': true,
            'noiseSuppression': true,
            'autoGainControl': true,
          },
          'video': mediaKind == CallMediaKind.video
              ? <String, dynamic>{
                  'facingMode': 'user',
                  'width': <String, int>{'ideal': 1280},
                  'height': <String, int>{'ideal': 720},
                  'frameRate': <String, int>{'ideal': 24},
                }
              : false,
        },
      );
      _localStream = localStream;
      if (_closed) {
        await _closeLate();
        return;
      }
      localRenderer.srcObject = localStream;
      for (final track in localStream.getTracks()) {
        await connection.addTrack(track, localStream);
        if (_closed) {
          await _closeLate();
          return;
        }
      }
      await Helper.setSpeakerphoneOn(mediaKind == CallMediaKind.video);
    } catch (_) {
      await _closeLate();
      rethrow;
    }
  }

  @override
  Future<CallSessionDescription> createOffer() async {
    final connection = _requireConnection();
    final value = await connection.createOffer(<String, dynamic>{
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': _mediaKind == CallMediaKind.video,
    });
    await connection.setLocalDescription(value);
    return CallSessionDescription(type: 'offer', sdp: value.sdp ?? '');
  }

  @override
  Future<CallSessionDescription> createAnswer() async {
    final connection = _requireConnection();
    final value = await connection.createAnswer(<String, dynamic>{
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': _mediaKind == CallMediaKind.video,
    });
    await connection.setLocalDescription(value);
    return CallSessionDescription(type: 'answer', sdp: value.sdp ?? '');
  }

  @override
  Future<void> setRemoteDescription(CallSessionDescription description) =>
      _requireConnection().setRemoteDescription(
        RTCSessionDescription(description.sdp, description.type),
      );

  @override
  Future<void> addRemoteCandidate(CallIceCandidate candidate) =>
      _requireConnection().addCandidate(
        RTCIceCandidate(
          candidate.candidate,
          candidate.sdpMid,
          candidate.sdpMLineIndex,
        ),
      );

  @override
  Future<void> restartIce() => _requireConnection().restartIce();

  Future<void> setMicrophoneEnabled(bool enabled) async {
    for (final track in _localStream?.getAudioTracks() ?? const []) {
      track.enabled = enabled;
    }
  }

  Future<void> setCameraEnabled(bool enabled) async {
    for (final track in _localStream?.getVideoTracks() ?? const []) {
      track.enabled = enabled;
    }
  }

  Future<void> setSpeakerEnabled(bool enabled) =>
      Helper.setSpeakerphoneOn(enabled);

  RTCPeerConnection _requireConnection() {
    final value = _connection;
    if (value == null || _closed) throw StateError('WebRTC 尚未建立');
    return value;
  }

  @override
  Future<void> close() {
    _closed = true;
    final active = _closing;
    if (active != null) return active;
    late final Future<void> task;
    task = _release().whenComplete(() {
      if (identical(_closing, task)) _closing = null;
    });
    _closing = task;
    return task;
  }

  // 先等已有清理收口，再接管其快照之后才返回的平台资源。 / Wait for the cleaning and closing, and then take over its snapshot before returning the platform resources.
  Future<void> _closeLate() async {
    try {
      await _closing;
    } catch (_) {
      /* 保留失败资源继续清理。 / Keep the failed resources and continue to clean up. */
    }
    await close();
  }

  Future<void> _release() async {
    Object? failure;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } catch (error) {
        failure ??= error;
      }
    }

    // 子资源独立清理；失败保持原引用，下次close只重试未完成部分。 / Clean up sub-resources independently; keep the original reference if it fails, and only try the unfinished part again next time.
    final connection = _connection;
    if (connection != null) {
      await attempt(() async {
        if (!_connectionClosed) {
          await connection.close();
          _connectionClosed = true;
        }
        await connection.dispose();
        _connection = null;
      });
    }
    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        if (!_stopped.contains(track)) {
          await attempt(() async {
            await track.stop();
            _stopped.add(track);
          });
        }
      }
      if (stream.getTracks().every(_stopped.contains)) {
        await attempt(() async {
          await stream.dispose();
          _localStream = null;
        });
      }
    }
    if (_localReady) {
      await attempt(() async {
        localRenderer.srcObject = null;
        await localRenderer.dispose();
        _localReady = false;
      });
    }
    if (_remoteReady) {
      await attempt(() async {
        remoteRenderer.srcObject = null;
        await remoteRenderer.dispose();
        _remoteReady = false;
      });
    }
    await attempt(() async {
      if (!_candidates.isClosed) await _candidates.close();
    });
    await attempt(() async {
      if (!_states.isClosed) await _states.close();
    });
    if (failure != null) throw failure!;
  }
}

// 定义通话媒体、信令及传输协议接口。 / Define the interface of call media, signaling and transmission protocols.

// 定义WebRTC媒体、会话描述、ICE候选及平台连接接口。 / Define WebRTC media, session description, ICE candidate and platform connection interface.

enum CallMediaKind { voice, video }

enum CallPeerState {
  fresh,
  connecting,
  connected,
  disconnected,
  failed,
  closed,
}

class CallSessionDescription {
  const CallSessionDescription({required this.type, required this.sdp});
  final String type;
  final String sdp;
}

class CallIceCandidate {
  const CallIceCandidate({
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;
}

/// 平台 WebRTC 适配边界。公民聊天 不依赖任一具体 WebRTC 插件。 / Platform WebRTC adaptive boundary. Citizen chat does not rely on any specific WebRTC plug-in.
abstract interface class CallPeer {
  Stream<CallIceCandidate> get localCandidates;
  Stream<CallPeerState> get states;

  Future<void> open({
    required CallIceConfiguration configuration,
    required CallMediaKind mediaKind,
  });

  Future<CallSessionDescription> createOffer();
  Future<CallSessionDescription> createAnswer();
  Future<void> setRemoteDescription(CallSessionDescription description);
  Future<void> addRemoteCandidate(CallIceCandidate candidate);
  Future<void> restartIce();
  Future<void> close();
}

// 定义部署无关的WebRTC信令及其唯一连接关联字段。 / Define deployment-independent WebRTC signaling and its unique connection association fields.

enum CallSignalKind {
  offer('offer'),
  answer('answer'),
  ice('ice'),
  hangup('hangup'),
  iceRestart('ice_restart'),
  peerReady('peer_ready');

  const CallSignalKind(this.wireName);
  final String wireName;

  static CallSignalKind parse(Object? value) {
    for (final kind in values) {
      if (kind.wireName == value) return kind;
    }
    throw const FormatException('通话信令类型不合法');
  }
}

enum CallSdpType {
  offer('offer'),
  answer('answer');

  const CallSdpType(this.wireName);
  final String wireName;

  static CallSdpType parse(Object? value) {
    for (final type in values) {
      if (type.wireName == value) return type;
    }
    throw const FormatException('WebRTC 会话描述类型不合法');
  }
}

/// 部署无关的扁平 WebRTC 信令。 / Deploy unrelated flat WebRTC signaling.
///
/// 唯一关联键使用既有 connection_id，禁止再创建其他重复编号。 / The unique associated key uses the existing connection_id, and it is forbidden to create other duplicate numbers.
class CallSignal {
  const CallSignal._({
    required this.kind,
    required this.connectionId,
    this.sdp,
    this.sdpType,
    this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  factory CallSignal.offer({
    required String connectionId,
    required String sdp,
  }) => CallSignal._(
    kind: CallSignalKind.offer,
    connectionId: _connectionId(connectionId),
    sdp: _bounded(sdp, 'sdp', 48000),
    sdpType: CallSdpType.offer,
  );

  factory CallSignal.answer({
    required String connectionId,
    required String sdp,
  }) => CallSignal._(
    kind: CallSignalKind.answer,
    connectionId: _connectionId(connectionId),
    sdp: _bounded(sdp, 'sdp', 48000),
    sdpType: CallSdpType.answer,
  );

  factory CallSignal.ice({
    required String connectionId,
    required String candidate,
    String? sdpMid,
    int? sdpMLineIndex,
  }) {
    if (sdpMLineIndex != null && sdpMLineIndex < 0) {
      throw const FormatException('WebRTC 媒体描述行索引不合法');
    }
    return CallSignal._(
      kind: CallSignalKind.ice,
      connectionId: _connectionId(connectionId),
      candidate: _bounded(candidate, 'candidate', 4096),
      sdpMid: sdpMid == null ? null : _bounded(sdpMid, 'sdp_mid', 256),
      sdpMLineIndex: sdpMLineIndex,
    );
  }

  factory CallSignal.control({
    required CallSignalKind kind,
    required String connectionId,
  }) {
    if (kind == CallSignalKind.offer ||
        kind == CallSignalKind.answer ||
        kind == CallSignalKind.ice) {
      throw const FormatException('该信令必须携带 WebRTC 载荷');
    }
    return CallSignal._(kind: kind, connectionId: _connectionId(connectionId));
  }

  factory CallSignal.fromWire(Map<String, Object?> value) {
    final kind = CallSignalKind.parse(value['signal_kind']);
    final connectionId = _connectionId(value['connection_id']);
    switch (kind) {
      case CallSignalKind.offer:
      case CallSignalKind.answer:
        _requireKeys(value, const {
          'signal_kind',
          'connection_id',
          'sdp',
          'sdp_type',
        });
        final type = CallSdpType.parse(value['sdp_type']);
        if (type.wireName != kind.wireName) {
          throw const FormatException('WebRTC 信令与会话描述类型不一致');
        }
        return CallSignal._(
          kind: kind,
          connectionId: connectionId,
          sdp: _bounded(value['sdp'], 'sdp', 48000),
          sdpType: type,
        );
      case CallSignalKind.ice:
        final expected = <String>{
          'signal_kind',
          'connection_id',
          'candidate',
          if (value.containsKey('sdp_mid')) 'sdp_mid',
          if (value.containsKey('sdp_mline_index')) 'sdp_mline_index',
        };
        _requireKeys(value, expected);
        final index = value['sdp_mline_index'];
        if (index != null && (index is! int || index < 0)) {
          throw const FormatException('WebRTC 媒体描述行索引不合法');
        }
        return CallSignal.ice(
          connectionId: connectionId,
          candidate: _bounded(value['candidate'], 'candidate', 4096),
          sdpMid: value['sdp_mid'] == null
              ? null
              : _bounded(value['sdp_mid'], 'sdp_mid', 256),
          sdpMLineIndex: index as int?,
        );
      case CallSignalKind.hangup:
      case CallSignalKind.iceRestart:
      case CallSignalKind.peerReady:
        _requireKeys(value, const {'signal_kind', 'connection_id'});
        return CallSignal.control(kind: kind, connectionId: connectionId);
    }
  }

  final CallSignalKind kind;
  final String connectionId;
  final String? sdp;
  final CallSdpType? sdpType;
  final String? candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  bool get containsVideo =>
      sdp?.split(RegExp(r'\r?\n')).any((line) => line.startsWith('m=video ')) ??
      false;

  Map<String, Object?> toWire() => <String, Object?>{
    'signal_kind': kind.wireName,
    'connection_id': connectionId,
    if (sdp != null) 'sdp': sdp,
    if (sdpType != null) 'sdp_type': sdpType!.wireName,
    if (candidate != null) 'candidate': candidate,
    if (sdpMid != null) 'sdp_mid': sdpMid,
    if (sdpMLineIndex != null) 'sdp_mline_index': sdpMLineIndex,
  };
}

final RegExp _connectionPattern = RegExp(r'^[A-Za-z0-9_.:-]{3,220}$');

String _connectionId(Object? value) {
  if (value is! String || !_connectionPattern.hasMatch(value)) {
    throw const FormatException('WebRTC 连接唯一标识不合法');
  }
  return value;
}

String _bounded(Object? value, String name, int maximum) {
  if (value is! String || value.isEmpty || value.length > maximum) {
    throw FormatException('$name 不合法');
  }
  return value;
}

void _requireKeys(Map<String, Object?> value, Set<String> expected) {
  if (value.keys.toSet().difference(expected).isNotEmpty ||
      expected.difference(value.keys.toSet()).isNotEmpty) {
    throw const FormatException('WebRTC 信令字段不合法');
  }
}

// 定义仅STUN的通话配置和加密WSS瞬时信令传输接口。 / Define STUN-only call configuration and encrypted WSS instantaneous signaling transmission interface.

/// 仅含 STUN 的 ICE 配置。TURN URI 在 聊天通话边界直接拒绝。 / ICE configuration with STUN only. TURN URI is directly rejected at the chat call boundary.
class CallIceConfiguration {
  CallIceConfiguration(Iterable<String> urls)
    : stunUrls = List.unmodifiable(_validate(urls));

  final List<String> stunUrls;

  static List<String> _validate(Iterable<String> values) {
    final urls = values.toSet().toList(growable: false);
    if (urls.isEmpty ||
        urls.any(
          (url) => !(url.startsWith('stun:') || url.startsWith('stuns:')),
        )) {
      throw const FormatException('通话 ICE 配置只允许 STUN');
    }
    return urls;
  }
}

/// 部署端只负责读取 STUN 和经加密 WSS 转发瞬时信令。 / The deployment end is only responsible for reading STUN and encrypted WSS forwarding instantaneous signaling.
abstract interface class CallTransport {
  Future<CallIceConfiguration> readIceConfiguration();

  Future<bool> sendSignal({
    required String recipientUserId,
    required CallSignal signal,
  });
}
