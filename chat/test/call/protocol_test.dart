// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

import 'package:chat/call/peer.dart';
import 'package:chat/call/protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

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

void main() {
  group("call/flutter_peer_test", _registerFlutterPeer);
  group("call/signal_test", _registerSignal);
}
