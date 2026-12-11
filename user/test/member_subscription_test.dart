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
    Map<String, dynamic>? pending;
    var finalState = 'pending';
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api',
      httpClient: MockClient((r) async {
        final input = r.method == 'POST'
            ? jsonDecode(r.body) as Map<String, dynamic>
            : null;
        if (r.url.path == '/api/member/subscription/intents') {
          pending = {
            ...input!,
            'user': session.userIdentity.toJson(),
            'action': 'start',
            'authorization_id': '0x${'aa' * 32}',
            'quote_digest': '0x${'bb' * 32}',
            'merchant': {
              'recipient_cid': 'CN200',
              'recipient_account': '0x${'cc' * 32}',
            },
            'amount_fen': 4321,
            'renewal_fen': 4321,
            'quoted_at': 1000,
            'expires_at': 9999999999999,
            'quoted_paid_until': 9999999999998,
          };
        }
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
            if (pending != null)
              'pending': {'quote': pending, 'state': finalState},
            'subscription': {
              'level': 'freedom',
              'paid_from': 1000,
              'paid_until': 9999999999999,
              'renew': false,
            },
          },
          '/api/member/subscription/intents' => {
            'is_ok': true,
            'intent': pending,
            'state': 'pending',
          },
          '/api/member/subscription/confirmations' => {
            'is_ok': true,
            'state': finalState,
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
    final quote = await service.begin(session, 'freedom', price);
    final retry = await service.begin(session, 'freedom', price);
    expect(retry.id, quote.id);
    expect(quote.amount, 4321);
    expect(quote.renewal, 4321);
    expect(posted[0], posted[1]);
    expect(posted[0]['request_id'], isNotEmpty);
    final during = await service.load(session);
    expect(during.pending, isNotNull);
    expect(during.state.paidUntil, before.state.paidUntil);
    expect(
      await service.authorize(session, quote, () async => false),
      'signing_cancelled',
    );
    expect(
      await service.authorize(session, quote, () async => true),
      'pending',
    );
    await expectLater(
      service.begin(session, 'freedom', price),
      throwsA(isA<SubscriptionException>()),
    );
    finalState = 'applied';
    expect(await service.confirm(session, quote.id), 'applied');
    expect(posted.last['request_id'], posted.first['request_id']);
    pending = null;
    expect((await service.load(session)).pending, isNull);
  });
}
