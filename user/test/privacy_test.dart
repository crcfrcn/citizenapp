import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;

import '../../chat/test/authentication.dart';

import 'package:citizen_user/user.dart' show SquareApiClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('冷启动拉黑和解除只请求目标，打开黑名单才读完整名单', () async {
    final requests = <String>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request.method);
        return http.Response(
          switch (request.method) {
            'PUT' => '{"is_ok":true,"blocked":true}',
            'DELETE' => '{"is_ok":true,"blocked":false}',
            _ => '{"is_ok":true,"items":["CN003"]}',
          },
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.close);
    final session = SquareSession(
      sessionToken: 'fixture',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),
      accountId: testMlsAccountId,

      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    await api.setBlocked(session, 'CN002', true);
    expect(api.isBlocked(session.cidNumber, 'CN002'), isTrue);
    await api.setBlocked(session, 'CN002', false);
    expect(api.isBlocked(session.cidNumber, 'CN002'), isFalse);
    expect(requests, ['PUT', 'DELETE']);
    expect(await api.blockedUsers(session), {'CN003'});
    expect(await api.blockedUsers(session), {'CN003'});
    expect(requests, ['PUT', 'DELETE', 'GET']);
  });
}
