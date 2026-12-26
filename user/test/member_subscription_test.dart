import 'dart:convert';

import 'package:citizen_creator/creator.dart';
import 'package:citizen_user/user.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'member_fixtures.dart';

final source = (wallet: '0x${'1' * 64}', offbank: 'OFFBANK');
Map<String, dynamic> draft(String project, int version, int amount) => {
  'quote': {
    'order_id': 'c' * 64,
    'amount': amount.toString(),
    'max_fee': '100',
    'immediate': true,
    'payer_account_id': source.wallet,
    'offbank_cid': source.offbank,
    'recipient_account_id': '0x${'3' * 64}',
    'recipient_cid': 'merchant',
    'payer_cid': 'viewer',
    'recipient_kind': 'institution',
    'revision': version.toString(),
    'project_id': project,
    'project_name': 'member',
    'timezone': 480,
    'period': 0,
    'period_start': 1706659200000,
    'period_end': 1709251200000,
    'quote_expires_at_ms': 9999999999999,
  },
  'result': <String, dynamic>{
    'order_id': 'c' * 64,
    'state': 'pending',
    'receipt': null,
    'authorization_id': null,
  },
  'can_pay': true,
};
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('正价会员只在收到匹配的最终回执后显示到账', () {
    final order = draft('member:democracy', 5, 100000);
    final result = order['result'] as Map<String, dynamic>;
    result['state'] = 'paid';
    result['authorization_id'] = '4' * 64;
    expect(() => CitizenPayment.read(order), throwsFormatException);
    final receipt = {
      'order_id': 'c' * 64,
      'request_id': '2' * 64,
      'receipt_id': '5' * 64,
      'period_start': 1706659200000,
      'period_end': 1709251200000,
      'settlement': 'settled',
      'project_id': 'member:democracy',
      'project_name': 'member',
      'amount': '100000',
      'fee': '100',
    };
    result['receipt'] = receipt;
    expect(CitizenPayment.read(order)!.statusLabel, '已到账');
    result['receipt'] = {...receipt, 'settlement': 'pending'};
    expect(CitizenPayment.read(order)!.statusLabel, '已记账');
    for (final bad in [
      {'project_id': 'other'},
      {'amount': '99999'},
      {'fee': '101'},
      {'order_id': '9' * 64},
      {'request_id': 'bad'},
      {'receipt_id': ''},
      {'period_start': 99},
      {'period_end': 100},
      {'settlement': 'unknown'},
    ]) {
      result['receipt'] = {...receipt, ...bad};
      expect(() => CitizenPayment.read(order), throwsFormatException);
    }
    result['state'] = 'pending';
    result['receipt'] = null;
    expect(CitizenPayment.read(order)!.statusLabel, '付款确认中');
  });

  test('平台办理恢复使用服务端状态，传输失败重试沿用请求号', () async {
    final session = ResourceSessions().session;
    final posted = <(String, Map<String, dynamic>)>[];
    Map<String, dynamic>? order;
    var loseResponse = true;
    var renew = true;
    var needsConsent = false;
    String? authorizationState;
    const paidUntil = 9999999999999;
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.headers['x-mls-proof'], isNotEmpty);
        final path = request.url.path;
        if (request.method == 'POST') {
          final input = jsonDecode(request.body) as Map<String, dynamic>;
          posted.add((path, input));
          switch (path) {
            case '/api/citizenserve/member/subscription/intents':
              expect(
                input.keys,
                unorderedEquals([
                  'intent_id',
                  'tier_id',
                  'period',
                  'plan_version',
                  'offbank_cid',
                  'payer_account_id',
                ]),
              );
              expect(input['tier_id'], 'democracy');
              expect(input['plan_version'], 5);
              expect(input['period'], 0);
              expect(input['intent_id'], isNotEmpty);
              order = draft('member:democracy', 5, 4321);
              if (loseResponse) {
                loseResponse = false;
                throw http.ClientException('连接中断');
              }
            case '/api/citizenserve/member/subscription/intents/cancel':
              expect(input, {'order_id': 'c' * 64});
              order!['result']['state'] = 'cancelled';
            case '/api/citizenserve/member/subscription/confirmations':
              expect(input, {'order_id': 'c' * 64});
              return http.Response(jsonEncode({'is_ok': true, ...order!}), 200);
            case '/api/citizenserve/member/subscription/cancel':
              expect(input, {'authorization_id': 'a' * 64});
              renew = false;
              return http.Response(
                jsonEncode({
                  'is_ok': true,
                  'subscription': {
                    'renew': false,
                    'authorization_id': 'a' * 64,
                  },
                }),
                200,
              );
            default:
              throw StateError(path);
          }
          return http.Response(jsonEncode({'is_ok': true, ...order!}), 200);
        }
        expect(request.method, 'GET');
        final response = switch (path) {
          '/api/citizenserve/membergate/status' => resourceAuthorizationFixture(),
          '/api/citizenserve/member/plans' => {
            'is_ok': true,
            'prices': [
              {'level': 'democracy', 'price_fen': 4321, 'version': 5},
            ],
          },
          '/api/citizenserve/member/subscription' => {
            'is_ok': true,
            'pending': order?['result']['state'] == 'pending' ? order : null,
            'needs_consent': needsConsent,
            'subscription': {
              'level': 'freedom',
              'paid_from': 1000,
              'paid_until': paidUntil,
              'renew': renew,
              'authorization_state': authorizationState,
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
    expect(await service.loadMemberLevel(session), 'freedom');
    final before = await service.load(session);
    final price = (await service.loadPrices(session))['democracy']!;
    expect((price.fen, price.version), (4321, 5));
    expect(before.hasPending, isFalse);

    await expectLater(
      service.begin(session, 'democracy', price, source),
      throwsA(isA<Exception>()),
    );
    final reopened = SubscriptionService(api: client);
    await reopened.begin(session, 'democracy', price, source);
    expect(posted, hasLength(2));
    expect(posted[1].$2, posted.first.$2);
    final during = await reopened.load(session);
    expect(during.hasPending, isTrue);
    expect(during.withdrawableRequestId, 'c' * 64);
    expect(during.state.paidUntil, paidUntil);

    final quote = order!['quote'] as Map<String, dynamic>;
    for (final change in [
      {'project_id': 'member:unknown'},
      {'period': 1},
      {'recipient_kind': 'person'},
    ]) {
      final key = change.keys.single;
      final original = quote[key];
      quote.addAll(change);
      await expectLater(
        reopened.load(session),
        throwsA(isA<SubscriptionException>()),
      );
      quote[key] = original;
    }

    await reopened.withdraw(session, during.withdrawableRequestId!);
    expect((await reopened.load(session)).hasPending, isFalse);
    await reopened.cancel(session, 'a' * 64);
    final after = await reopened.load(session);
    expect(after.state.subState, 'cancelled');
    expect(after.state.paidUntil, paidUntil);
    needsConsent = true;
    final repriced = await reopened.load(session, recoverPayment: false);
    expect(repriced.state.subState, 'needsConsent');
    expect(repriced.state.paidUntil, paidUntil);
    needsConsent = false;
    authorizationState = 'unknown';
    final pending = await reopened.load(session, recoverPayment: false);
    expect(pending.state.subState, 'revocationPending');
    expect(pending.state.paidUntil, paidUntil);
    authorizationState = 'revoked';
    expect(
      (await reopened.load(session, recoverPayment: false)).state.subState,
      'revoked',
    );
    expect(posted.map((item) => item.$1), [
      '/api/citizenserve/member/subscription/intents',
      '/api/citizenserve/member/subscription/intents',
      '/api/citizenserve/member/subscription/intents/cancel',
      '/api/citizenserve/member/subscription/confirmations',
      '/api/citizenserve/member/subscription/cancel',
      '/api/citizenserve/member/subscription/confirmations',
    ]);
  });
}
