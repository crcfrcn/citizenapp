import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_membership/membership.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import '../../chat/test/authentication.dart';
import 'package:citizen_user/user.dart' show SquareApiClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

class _NotificationGate extends Fake implements SquareResourceGate {
  final operations = <String>[];
  @override
  int sample(String origin, SquareSession session) => 0;
  @override
  Future<SquareResourceLease> reserve({
    required String origin,
    required SquareSession session,
    required String operation,
    String? target,
    String? operationId,
    Map<String, int> costs = const {},
    Map<String, Map<String, int>> actions = const {},
  }) async {
    operations.add(operation);
    throw const SquareApiException('fixture gate');
  }
}

void main() {
  test('资料二进制上传的会员预检不读取文本请求体', () {
    final policy = membershipRequestPolicy(
      '/user/profile/assets/upload',
      'PUT',
      Uri.https('square.test', '/api/user/profile/assets/upload'),
      () => throw StateError('二进制请求体不能解码为文本'),
      media: false,
      expectedBytes: null,
    );
    expect(policy.operation, 'account');
    expect(policy.costs, isEmpty);
  });

  test('通知摘要与服务端一致归广场许可，纯通知和计数仍归account', () async {
    final previous = SquareApiClient.resourceGate;
    final gate = _NotificationGate();
    SquareApiClient.resourceGate = gate;
    addTearDown(() => SquareApiClient.resourceGate = previous);
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((_) async {
        fail('预检拒绝后不能访问云端');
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
    await expectLater(
      api.fetchNotifications(session: session, groupByPost: true),
      throwsA(isA<SquareApiException>()),
    );
    await expectLater(
      api.fetchNotifications(session: session),
      throwsA(isA<SquareApiException>()),
    );
    await expectLater(
      api.fetchNotificationState(session: session),
      throwsA(isA<SquareApiException>()),
    );
    expect(gate.operations, ['square', 'account', 'account']);
  });
}
