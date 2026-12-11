import 'dart:convert';

import 'package:citizen_user/user.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'member_fixtures.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('平台套餐读取服务端定价，待办重试沿用编号且保留已付期限', () async {
    final session = ResourceSessions().session;
    final posted = <Map<String, dynamic>>[];
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api',
      httpClient: MockClient((r) async {
        final response = switch (r.url.path) {
          '/api/membergate' => resourceAuthorizationFixture(),
          '/api/member/plans' => {
            'is_ok': true,
            'prices': [
              {'level': 'freedom', 'price_fen': 4321, 'version': 5},
            ],
          },
          '/api/member/subscription' => {
            'is_ok': true,
            'subscription': {
              'level': 'freedom',
              'paid_from': 1000,
              'paid_until': 9999999999999,
              'renew': false,
            },
          },
          '/api/member/subscription/intents' => {
            'is_ok': true,
            'intent': {'state': 'pending'},
          },
          '/api/member/subscription/intents/cancel' => {
            'is_ok': true,
            'intent': {'state': 'cancelled'},
          },
          _ => throw StateError(r.url.toString()),
        };
        if (r.method == 'POST')
          posted.add(jsonDecode(r.body) as Map<String, dynamic>);
        expect(r.headers['x-mls-proof'], isNotEmpty);
        return http.Response(jsonEncode(response), 200);
      }),
    );
    addTearDown(client.close);
    addTearDown(
      () => MembershipAccess.invalidateCitizenAccount(session.accountId),
    );
    final service = SubscriptionService(api: client);
    final before = await service.load(session);
    final price = before.prices['freedom']!;
    expect((price.fen, price.version), (4321, 5));
    await service.begin(session, 'freedom', price);
    await service.begin(session, 'freedom', price);
    expect(posted[0], posted[1]);
    expect(posted[0]['request_id'], isNotEmpty);
    final during = await service.load(session);
    expect(during.pending, isNotNull);
    expect(during.state.paidUntil, before.state.paidUntil);
    await service.cancelPending(session);
    expect(posted.last['request_id'], posted.first['request_id']);
    expect((await service.load(session)).pending, isNull);
  });
}
