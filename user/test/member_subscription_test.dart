import 'dart:convert';

import 'package:citizen_system/sign.dart';
import 'package:citizen_user/user.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'member_fixtures.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('正价会员只在收到匹配的最终回执后显示到账', () {
    String value(String byte) => '0x${byte * 32}';
    final order = {
      'request_id': 'member-request',
      'state': 'applied',
      'account_id': value('11'),
      'tx_hash': value('22'),
      'quote': {
        'amount_fen': 100000,
        'expires_at': 1706659260000,
        'recipient_account': value('33'),
        'authorization_id': value('44'),
      },
    };
    expect(
      () => CitizenPayment.read(order)!.statusLabel,
      throwsFormatException,
    );
    final receipt = {
      'account_id': value('11'),
      'payment_id': value('55'),
      'recipient_account': value('33'),
      'credited_account': value('33'),
      'amount_fen': 100000,
      'fee_fen': 100,
      'authorization_id': value('44'),
      'tx_hash': value('22'),
      'block_hash': value('66'),
      'block_number': 2,
      'paid_at': 1706659200000,
    };
    expect(
      CitizenPayment.read({...order, 'receipt': receipt})!.statusLabel,
      '已到账',
    );
    expect(
      () => CitizenPayment.read({
        ...order,
        'receipt': {...receipt, 'credited_account': value('77')},
      })!.statusLabel,
      throwsFormatException,
    );
    expect(
      CitizenPayment.read({...order, 'state': 'queued'})!.statusLabel,
      '付款确认中',
    );
  });

  test('平台办理恢复使用服务端状态，传输失败重试沿用请求号', () async {
    final session = ResourceSessions().session;
    final posted = <(String, Map<String, dynamic>)>[];
    Map<String, dynamic>? order;
    var loseResponse = true;
    var renew = true;
    const paidUntil = 9999999999999;
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api',
      httpClient: MockClient((request) async {
        expect(request.headers['x-mls-proof'], isNotEmpty);
        final path = request.url.path;
        if (request.method == 'POST') {
          final input = jsonDecode(request.body) as Map<String, dynamic>;
          posted.add((path, input));
          expect(input['request_id'], isNotEmpty);
          switch (path) {
            case '/api/member/subscription/intents':
              expect(
                input.keys,
                unorderedEquals(['request_id', 'level', 'price_version']),
              );
              expect(input['level'], 'democracy');
              expect(input['price_version'], 5);
              order = {
                'request_id': input['request_id'],
                'quote': {'amount_fen': 4321, 'expires_at': paidUntil},
                'state': 'draft',
              };
              if (loseResponse) {
                loseResponse = false;
                throw http.ClientException('连接中断');
              }
            case '/api/member/subscription/intents/cancel':
              expect(input, {'request_id': posted.first.$2['request_id']});
              order!['state'] = 'cancelled';
            case '/api/member/subscription/confirmations':
              expect(input, {'request_id': posted.first.$2['request_id']});
              return http.Response(
                jsonEncode({
                  'is_ok': true,
                  'state': order!['state'],
                  'payment': order,
                }),
                200,
              );
            case '/api/member/subscription/cancel':
              expect(input.keys, ['request_id']);
              renew = false;
            default:
              throw StateError(path);
          }
          return http.Response(
            jsonEncode({'is_ok': true, 'intent': order}),
            200,
          );
        }
        expect(request.method, 'GET');
        final response = switch (path) {
          '/api/membergate' => resourceAuthorizationFixture(),
          '/api/member/plans' => {
            'is_ok': true,
            'prices': [
              {'level': 'democracy', 'price_fen': 4321, 'version': 5},
            ],
          },
          '/api/member/subscription' => {
            'is_ok': true,
            'pending': order?['state'] == 'draft' ? order : null,
            'subscription': {
              'level': 'freedom',
              'paid_from': 1000,
              'paid_until': paidUntil,
              'renew': renew,
            },
          },
          _ => throw StateError(path),
        };
        return http.Response(jsonEncode(response), 200);
      }),
    );
    addTearDown(client.close);
    addTearDown(
      () => MembershipAccess.invalidateCitizenAccount(session.accountId),
    );
    final service = SubscriptionService(api: client);
    final before = await service.load(session);
    final price = (await service.loadPrices(session))['democracy']!;
    expect((price.fen, price.version), (4321, 5));
    expect(before.hasPending, isFalse);

    await expectLater(
      service.begin(session, 'democracy', price),
      throwsA(isA<Exception>()),
    );
    final reopened = SubscriptionService(api: client);
    await reopened.begin(session, 'democracy', price);
    expect(posted, hasLength(2));
    expect(posted[1].$2, posted.first.$2);
    final during = await reopened.load(session);
    expect(during.hasPending, isTrue);
    expect(during.withdrawableRequestId, posted.first.$2['request_id']);
    expect(during.state.paidUntil, paidUntil);
    await reopened.withdraw(session, during.withdrawableRequestId!);
    expect((await reopened.load(session)).hasPending, isFalse);
    await reopened.cancel(session);
    final after = await reopened.load(session);
    expect(after.state.subState, 'cancelled');
    expect(after.state.paidUntil, paidUntil);
    expect(posted.map((item) => item.$1), [
      '/api/member/subscription/intents',
      '/api/member/subscription/intents',
      '/api/member/subscription/intents/cancel',
      '/api/member/subscription/confirmations',
      '/api/member/subscription/cancel',
      '/api/member/subscription/confirmations',
    ]);
  });
}
