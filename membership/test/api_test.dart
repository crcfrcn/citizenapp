import 'dart:convert';

import 'package:citizen_membership/membership.dart';
import 'fixtures.dart';
import 'package:citizen_system/session.dart' show SquareApiException;
import 'package:citizen_user/user.dart' show SquareApiClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('资源授权只解析服务端规则和用量', () {
    final value = MembershipApi.decodeResourceAuthorization(
      resourceAuthorizationFixture(),
    );
    expect(value.allowed, isTrue);
    expect(value.plan!.memberLevel, 'freedom');
    expect(value.plan!.priceFen, isNull);
    expect(value.plans.length, 3);
    expect(value.usageState, isNotNull);
  });
  test('明确拒绝授权不构造会员展示状态', () {
    final value = MembershipApi.decodeResourceAuthorization(
      resourceAuthorizationFixture(allowed: false),
    );
    expect(value.allowed, isFalse);
    expect(value.plan, isNull);
    expect(value.plans.length, 3);
  });
  test('旧会员响应与混合响应均拒绝', () {
    for (final extra in [
      {'membergate': null},
      {'membergate_active': true},
      {'final_hash': '0x00'},
    ]) {
      expect(
        () => MembershipApi.decodeResourceAuthorization({
          ...resourceAuthorizationFixture(),
          ...extra,
        }),
        throwsA(isA<SquareApiException>()),
      );
    }
  });
  test('不完整许可和不一致档位拒绝', () {
    for (final authorization in [
      {'allowed': true, 'plan': null},
      {'allowed': false, 'plan': resourceAuthorizationFixture()['plans'][0]},
      {'allowed': 'yes', 'plan': null},
    ]) {
      expect(
        () => MembershipApi.decodeResourceAuthorization({
          ...resourceAuthorizationFixture(),
          'authorization': authorization,
        }),
        throwsA(isA<SquareApiException>()),
      );
    }
  });
  test('授权 GET 保持原会话证明且无展示字段', () async {
    final sessions = ResourceSessions();
    final requests = <http.Request>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(resourceAuthorizationFixture()), 200);
      }),
    );
    addTearDown(api.close);
    final result = await api.fetchResourceAuthorization(sessions.session);
    expect(result.allowed, isTrue);
    expect(requests.single.url.path, '/api/membergate');
    expect(requests.single.headers['authorization'], 'Bearer resource-token');
    expect(requests.single.headers['x-mls-proof'], isNotEmpty);
  });
}
