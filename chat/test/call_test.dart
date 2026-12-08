import 'dart:async';
import 'dart:math';

import 'package:citizen_chat/call.dart';
import 'package:citizen_chat/chat.dart';
import '../../system/test/language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证唯一通话会话、并发来电、关闭代次及失败清理重试。 / Verify a single call session, concurrent incoming calls, close generations, and retries after cleanup failures.

void _registerCoordinator() {
  test('终态清理失败的句柄保留至协调器dispose重试成功', () async {
    final peer = _PeerCallCoordinator()..closeFailures = 1;
    final coordinator = ChatCallCoordinator(
      transport: _TransportCallCoordinator(),
      readLocalUserId: () async => 'local',
      peerFactory: () => peer,
    );
    final handle = await coordinator.startOutgoing(
      localUserId: 'local',
      peerUserId: 'peer',
      title: 'peer',
      video: false,
    );
    await expectLater(handle.session.hangUp(), throwsStateError);
    await coordinator.dispose();
    expect(peer.closed, true);
    expect(peer.closes, 2);
  });
  test('并发offer等待同一身份后只建立一个会话，关闭后不再接收', () async {
    final identity = Completer<String>();
    final coordinator = ChatCallCoordinator(
      transport: _TransportCallCoordinator(),
      readLocalUserId: () => identity.future,
      peerFactory: _PeerCallCoordinator.new,
    );
    final incoming = <ChatCallHandle>[];
    final subscription = coordinator.incomingCalls.listen(incoming.add);
    Map<String, Object?> offer(String id) =>
        CallSignal.offer(connectionId: id, sdp: 'v=0').toWire();
    final first = coordinator.handleSignal(
      senderUserId: 'a',
      signalWire: offer('rtc.1.a'),
    );
    final second = coordinator.handleSignal(
      senderUserId: 'b',
      signalWire: offer('rtc.2.b'),
    );
    identity.complete('local');
    await Future.wait([first, second]);
    expect(incoming, hasLength(1));
    expect(coordinator.activeCall, same(incoming.single));
    await coordinator.dispose();
    await coordinator.handleSignal(
      senderUserId: 'a',
      signalWire: offer('rtc.3.c'),
    );
    expect(incoming, hasLength(1));
    await expectLater(
      coordinator.startOutgoing(
        localUserId: 'local',
        peerUserId: 'a',
        title: 'a',
        video: false,
      ),
      throwsStateError,
    );
    await subscription.cancel();
  });
  test('关闭期间身份晚回不分配Peer或交付来电', () async {
    final identity = Completer<String>();
    var peers = 0;
    final coordinator = ChatCallCoordinator(
      transport: _TransportCallCoordinator(),
      readLocalUserId: () => identity.future,
      peerFactory: () {
        peers++;
        return _PeerCallCoordinator();
      },
    );
    final signal = coordinator.handleSignal(
      senderUserId: 'a',
      signalWire: CallSignal.offer(
        connectionId: 'rtc.1.a',
        sdp: 'v=0',
      ).toWire(),
    );
    await coordinator.dispose();
    identity.complete('local');
    await signal;
    expect(peers, 0);
    expect(coordinator.activeCall, isNull);
  });
  test('账户级信令把视频 offer 路由为唯一入站通话', () async {
    final transport = _TransportCallCoordinator();
    final coordinator = ChatCallCoordinator(
      transport: transport,
      readLocalUserId: () async => 'local',
      peerFactory: _PeerCallCoordinator.new,
      random: Random(1),
    );
    final incoming = coordinator.incomingCalls.first;
    await coordinator.handleSignal(
      senderUserId: 'remote',
      signalWire: <String, Object?>{
        'signal_kind': 'offer',
        'connection_id': 'rtc.123.abc',
        'sdp': 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96',
        'sdp_type': 'offer',
      },
    );
    final handle = await incoming;
    expect(handle.incoming, isTrue);
    expect(handle.session.mediaKind, CallMediaKind.video);
    expect(coordinator.activeCall, same(handle));
    await coordinator.dispose();
  });
}

class _TransportCallCoordinator implements CallTransport {
  @override
  Future<CallIceConfiguration> readIceConfiguration() async =>
      CallIceConfiguration(const ['stun:stun.example.com']);
  @override
  Future<bool> sendSignal({
    required String recipientUserId,
    required CallSignal signal,
  }) async => true;
}

class _PeerCallCoordinator implements CallPeer {
  int closes = 0, closeFailures = 0;
  bool closed = false;
  final _candidates = StreamController<CallIceCandidate>.broadcast();
  final _states = StreamController<CallPeerState>.broadcast();
  @override
  Stream<CallIceCandidate> get localCandidates => _candidates.stream;
  @override
  Stream<CallPeerState> get states => _states.stream;
  @override
  Future<void> open({
    required CallIceConfiguration configuration,
    required CallMediaKind mediaKind,
  }) async {}
  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(type: 'offer', sdp: 'v=0');
  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(type: 'answer', sdp: 'v=0');
  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {}
  @override
  Future<void> addRemoteCandidate(CallIceCandidate candidate) async {}
  @override
  Future<void> restartIce() async {}
  @override
  Future<void> close() async {
    closes++;
    if (closeFailures-- > 0) throw StateError('synthetic peer close failure');
    closed = true;
    await _candidates.close();
    await _states.close();
  }
}

// 验证通话offer、answer、ICE及挂断顺序和超时收口。 / Verify the call offer, answer, ICE and the order of hanging up and the timeout closing.

void _registerDirect() {
  test('挂断不等待挂起的信令，资源关闭失败可重试', () async {
    final transport = _DirectTransport()..wait = Completer<bool>();
    final peer = _DirectPeer()..closeFailures = 1;
    final session = DirectCallSession.outgoing(
      connectionId: 'rtc.1.a',
      localUserId: 'local',
      remoteUserId: 'remote',
      mediaKind: CallMediaKind.voice,
      transport: transport,
      peer: peer,
    );
    final starting = session.start();
    await Future<void>.delayed(Duration.zero);
    await expectLater(session.hangUp(), throwsStateError);
    expect(session.state.phase, DirectCallPhase.ended);
    await session.hangUp();
    expect(peer.closed, isTrue);
    expect(peer.closes, 2);
    transport.wait!.complete(true);
    await starting;
    expect(session.state.phase, DirectCallPhase.ended);
  });
  test('建立前的ICE等待也受超时约束，迟到结果不发送offer', () async {
    final transport = _DirectTransport()
      ..ice = Completer<CallIceConfiguration>();
    final peer = _DirectPeer();
    final session = DirectCallSession.outgoing(
      connectionId: 'rtc.1.a',
      localUserId: 'local',
      remoteUserId: 'remote',
      mediaKind: CallMediaKind.voice,
      transport: transport,
      peer: peer,
      connectionTimeout: Duration.zero,
    );
    final starting = session.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(session.state.phase, DirectCallPhase.failed);
    expect(peer.closed, isTrue);
    transport.ice!.complete(
      CallIceConfiguration(const ['stun:stun.example.com']),
    );
    await starting;
    expect(transport.sent, isEmpty);
  });
  test('私聊通话按 offer answer ICE 和 hangup 收口', () async {
    final transport = _DirectTransport();
    final peer = _DirectPeer();
    final session = DirectCallSession.outgoing(
      connectionId: 'rtc.123.abc',
      localUserId: 'local',
      remoteUserId: 'remote',
      mediaKind: CallMediaKind.voice,
      transport: transport,
      peer: peer,
    );

    await session.start();
    expect(transport.sent.first.kind, CallSignalKind.offer);
    await session.receive(
      CallSignal.answer(
        connectionId: session.connectionId,
        sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111',
      ),
    );
    peer.emitState(CallPeerState.connected);
    await Future<void>.delayed(Duration.zero);
    expect(session.state.phase, DirectCallPhase.connected);

    await session.hangUp();
    expect(session.state.phase, DirectCallPhase.ended);
    expect(transport.sent.last.kind, CallSignalKind.hangup);
    expect(peer.closed, isTrue);
  });

  test('入站 ICE 在接听设置远端 SDP 后再写入 Peer', () async {
    final transport = _DirectTransport();
    final peer = _DirectPeer();
    final offer = CallSignal.offer(
      connectionId: 'rtc.456.def',
      sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111',
    );
    final session = DirectCallSession.incoming(
      connectionId: offer.connectionId,
      localUserId: 'local',
      remoteUserId: 'remote',
      mediaKind: CallMediaKind.voice,
      offer: offer,
      transport: transport,
      peer: peer,
    );
    await session.receive(
      CallSignal.ice(
        connectionId: offer.connectionId,
        candidate: 'candidate:1 1 UDP 1 127.0.0.1 9 typ host',
      ),
    );
    expect(peer.remoteCandidates, isEmpty);
    await session.accept();
    expect(peer.remoteCandidates, hasLength(1));
    expect(transport.sent.first.kind, CallSignalKind.answer);
    await session.hangUp();
  });
}

class _DirectTransport implements CallTransport {
  Completer<bool>? wait;
  Completer<CallIceConfiguration>? ice;
  final List<CallSignal> sent = <CallSignal>[];

  @override
  Future<CallIceConfiguration> readIceConfiguration() async =>
      await ice?.future ??
      CallIceConfiguration(const ['stun:stun.example.com']);

  @override
  Future<bool> sendSignal({
    required String recipientUserId,
    required CallSignal signal,
  }) async {
    sent.add(signal);
    return await wait?.future ?? true;
  }
}

class _DirectPeer implements CallPeer {
  final StreamController<CallIceCandidate> _candidates =
      StreamController<CallIceCandidate>.broadcast();
  final StreamController<CallPeerState> _states =
      StreamController<CallPeerState>.broadcast();
  final List<CallIceCandidate> remoteCandidates = <CallIceCandidate>[];
  bool closed = false;
  int closes = 0, closeFailures = 0;

  @override
  Stream<CallIceCandidate> get localCandidates => _candidates.stream;
  @override
  Stream<CallPeerState> get states => _states.stream;
  void emitState(CallPeerState value) => _states.add(value);

  @override
  Future<void> open({
    required CallIceConfiguration configuration,
    required CallMediaKind mediaKind,
  }) async {}
  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(
        type: 'offer',
        sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111',
      );
  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(
        type: 'answer',
        sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111',
      );
  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {}
  @override
  Future<void> addRemoteCandidate(CallIceCandidate candidate) async =>
      remoteCandidates.add(candidate);
  @override
  Future<void> restartIce() async {}
  @override
  Future<void> close() async {
    closes++;
    if (closeFailures-- > 0) throw StateError('synthetic close failure');
    closed = true;
    await _candidates.close();
    await _states.close();
  }
}

void _runCallCoordinator() {
  group("call/coordinator_test", _registerCoordinator);
  group("call/direct_test", _registerDirect);
}

// 验证语音通话页面显示真实状态并完成挂断清理。 / Verify that the voice call page shows the real status and completes the hang-up cleanup.

// 验证语音通话页面显示真实状态并完成挂断清理。 / Verify that the voice call page shows the real status and completes the hang-up cleanup.

void _runCallPage() {
  testWidgets('私聊语音通话页显示真实状态和挂断操作', (tester) async {
    final coordinator = ChatCallCoordinator(
      transport: _TransportCallPage(),
      readLocalUserId: () async => 'local',
      peerFactory: _PeerCallPage.new,
      random: Random(1),
    );
    final handle = await coordinator.startOutgoing(
      localUserId: 'local',
      peerUserId: 'remote',
      title: '测试用户',
      video: false,
    );
    await tester.pumpWidget(TestLanguageApp(home: CallPage(handle: handle)));
    await tester.pump();
    expect(find.text('测试用户'), findsOneWidget);
    expect(find.byKey(const ValueKey('call-hangup')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('call-hangup')));
    await tester.pump();
    expect(find.text('通话已结束'), findsOneWidget);
    // Widget测试显式排空关闭Future使用的虚拟时钟；仍等待全部资源真实关闭。 / Widget test explicitly emptys and closes the virtual clock used by Future; still waits for all resources to be really closed.
    var closed = false;
    final closing = coordinator.dispose().then((_) {
      closed = true;
    });
    for (var turn = 0; turn < 20 && !closed; turn++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(closed, isTrue, reason: '必须完成所有Peer流关闭，不能仅观察终态');
    await closing;
  });
}

class _TransportCallPage implements CallTransport {
  @override
  Future<CallIceConfiguration> readIceConfiguration() async =>
      CallIceConfiguration(const ['stun:stun.example.com']);
  @override
  Future<bool> sendSignal({
    required String recipientUserId,
    required CallSignal signal,
  }) async => true;
}

class _PeerCallPage implements CallPeer {
  final _candidates = StreamController<CallIceCandidate>.broadcast();
  final _states = StreamController<CallPeerState>.broadcast();
  @override
  Stream<CallIceCandidate> get localCandidates => _candidates.stream;
  @override
  Stream<CallPeerState> get states => _states.stream;
  @override
  Future<void> open({
    required CallIceConfiguration configuration,
    required CallMediaKind mediaKind,
  }) async {}
  @override
  Future<CallSessionDescription> createOffer() async =>
      const CallSessionDescription(
        type: 'offer',
        sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111',
      );
  @override
  Future<CallSessionDescription> createAnswer() async =>
      const CallSessionDescription(type: 'answer', sdp: 'v=0');
  @override
  Future<void> setRemoteDescription(CallSessionDescription description) async {}
  @override
  Future<void> addRemoteCandidate(CallIceCandidate candidate) async {}
  @override
  Future<void> restartIce() async {}
  @override
  Future<void> close() async {
    await _candidates.close();
    await _states.close();
  }
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证Flutter WebRTC连接状态的完整映射。 / Verify the complete mapping of the Flutter WebRTC connection status.

void _registerFlutterPeer() {
  test('flutter_webrtc 连接状态完整映射到 公民聊天', () {
    expect(
      callPeerStateFromRtc(
        RTCPeerConnectionState.RTCPeerConnectionStateConnected,
      ),
      CallPeerState.connected,
    );
    expect(
      callPeerStateFromRtc(RTCPeerConnectionState.RTCPeerConnectionStateFailed),
      CallPeerState.failed,
    );
    expect(
      callPeerStateFromRtc(
        RTCPeerConnectionState.RTCPeerConnectionStateDisconnected,
      ),
      CallPeerState.disconnected,
    );
  });
}

// 验证信令精确连接字段及TURN配置拒绝。 / Verify the signaling precise connection field and TURN configuration rejection.

void _registerSignal() {
  test('信令只接受既有 connection_id 和精确字段', () {
    final signal = CallSignal.fromWire(<String, Object?>{
      'signal_kind': 'offer',
      'connection_id': 'rtc.123.abc',
      'sdp': 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96',
      'sdp_type': 'offer',
    });
    expect(signal.kind, CallSignalKind.offer);
    expect(signal.containsVideo, isTrue);
    expect(signal.toWire()['connection_id'], 'rtc.123.abc');
    expect(
      () => CallSignal.fromWire(<String, Object?>{
        ...signal.toWire(),
        'call_id': 'forbidden',
      }),
      throwsFormatException,
    );
  });

  test('ICE 配置拒绝 TURN', () {
    expect(
      CallIceConfiguration(const ['stun:stun.example.com']).stunUrls,
      const ['stun:stun.example.com'],
    );
    expect(
      () => CallIceConfiguration(const ['turn:turn.example.com']),
      throwsFormatException,
    );
  });
}

void _runCallProtocol() {
  group("call/flutter_peer_test", _registerFlutterPeer);
  group("call/signal_test", _registerSignal);
}

void main() {
  group('call coordinator', _runCallCoordinator);
  group('call page', _runCallPage);
  group('call protocol', _runCallProtocol);
}
