import 'dart:convert';

import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_square/api.dart' show SquareContentClient;

import '../../chat/test/authentication.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('关注和评论真实HTTP正文直接使用peer_cid及op_id，认证覆盖同一字节', () async {
    final signed = <List<int>>[];
    final sent = <http.Request>[];
    final session = SquareSession(
      sessionToken: 'ordinary',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) async {
            signed.add(List.of(body));
            return fakeMlsRequestHeaders(
              method: method,
              uri: uri,
              body: body,
              sessionToken: sessionToken,
            );
          },
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        sent.add(request);
        expect(request.method, 'POST');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(jsonEncode({'is_ok': true}), 200);
      }),
    );
    addTearDown(api.close);
    await api.followUser(
      session: session,
      peerCid: 'CN220-CTZN2-100000002-2026',
    );
    await api.createComment(
      session: session,
      postId: 'p',
      opId: '01' * 16,
      replyText: '评论',
      replyTo: 'parent',
    );
    expect(sent.map((request) => request.url.path), [
      '/api/citizenserve/8964/follows',
      '/api/citizenserve/8964/posts/p/comments',
    ]);
    expect(jsonDecode(sent[0].body), {
      'peer_cid': 'CN220-CTZN2-100000002-2026',
    });
    expect(jsonDecode(sent[1].body), {
      'op_id': '01' * 16,
      'reply_text': '评论',
      'reply_to': 'parent',
    });
    expect(signed, sent.map((request) => request.bodyBytes).toList());
  });
}
