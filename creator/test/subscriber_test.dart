import 'dart:async';
import 'dart:io';

import 'package:citizen_creator/creator.dart';
import 'package:citizen_system/session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:language/language.dart';
import 'package:shared_preferences/shared_preferences.dart';

const viewer = ServiceUserIdentity(
  cidNumber: 'CN123',
  chainId: 'registry-a',
  genesisHash:
      '0x0101010101010101010101010101010101010101010101010101010101010101',
);
const target = ServiceUserIdentity(
  cidNumber: 'CN123',
  chainId: 'registry-b',
  genesisHash:
      '0x0202020202020202020202020202020202020202020202020202020202020202',
);

class Host implements CreatorHost {
  final requests = <(String, Uri, Map<String, Object?>?)>[];
  String intentState = 'pending';
  Map<String, dynamic>? payment;
  Object revenueIncome = '9007199254740993';
  String revenueGenesis = viewer.genesisHash;
  Future<void> Function()? beforeSession;
  Future<void> Function()? beforePlans;
  final value = SquareSession(
    sessionToken: 'fixture',
    userIdentity: viewer,
    accountId: 'fixture-account',
    deviceId: 'fixture-device',
    expiresAt: 9999999999999,
  );

  @override
  ValueListenable<int>? revision(BuildContext context) => null;
  @override
  Future<SquareSession?> session(BuildContext context) async {
    await beforeSession?.call();
    return value;
  }

  @override
  Future<Map<String, dynamic>> request(
    SquareSession session,
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    expect(session.userIdentity, viewer);
    final uri = Uri.parse(path);
    requests.add((method, uri, body));
    if (uri.path == '/creator/plans') await beforePlans?.call();
    if (uri.path == '/creator/subscription/intents' &&
        intentState == 'pending') {
      payment = {
        'request_id': body!['request_id'],
        'state': 'draft',
        'quote': {'amount_fen': 25, 'expires_at': 9999999999999},
      };
    }
    if (uri.path == '/creator/subscription/intents/cancel') {
      expect(body?['request_id'], payment?['request_id']);
      payment!['state'] = 'cancelled';
    }
    return switch (uri.path) {
      '/creator/plans' => {
        'is_ok': true,
        'plan': {
          'version': 7,
          'tiers': [
            {
              'tier_id': 'one',
              'name': '档位',
              'prices': [
                {'period': 'monthly', 'price_fen': 25},
              ],
            },
          ],
        },
      },
      '/creator/subscribers' => {'is_ok': true, 'active_count': 2},
      '/member/subscription' => {
        'is_ok': true,
        'subscription': {'level': 'freedom', 'paid_until': 9999999999999},
      },
      '/creator/revenue' => {
        'is_ok': true,
        'account_id': '0x${'03' * 32}',
        'genesis_hash': revenueGenesis,
        'income_fen': revenueIncome,
      },
      '/creator/subscription' => {
        'is_ok': true,
        'active': false,
        'needs_consent': false,
        'subscription': null,
        'pending': payment?['state'] == 'draft' ? payment : null,
      },
      '/creator/subscription/intents' => {
        'is_ok': true,
        'intent': {'state': intentState},
        if (payment != null) 'payment': payment,
      },
      '/creator/subscription/confirmations' => {
        'is_ok': true,
        'state': payment?['state'],
        'payment': payment,
      },
      '/creator/subscription/intents/cancel' => {
        'is_ok': true,
        'intent': {'state': 'cancelled'},
      },
      _ => throw StateError(path),
    };
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('收款概览按当前会话读取并保留累计收入的整数精度', () async {
    final host = Host();
    final service = CreatorService(host: host);
    final overview = await service.loadRevenue(host.value);
    expect(overview.accountId, '0x${'03' * 32}');
    expect(overview.genesisHash, viewer.genesisHash);
    expect(overview.incomeFen, BigInt.parse('9007199254740993'));
    expect(host.requests, [('GET', Uri.parse('/creator/revenue'), null)]);

    host.revenueIncome = '0';
    expect((await service.loadRevenue(host.value)).incomeFen, BigInt.zero);
    host.revenueIncome = '1.25';
    await expectLater(service.loadRevenue(host.value), throwsFormatException);
    host.revenueIncome = '1';
    host.revenueGenesis = target.genesisHash;
    await expectLater(service.loadRevenue(host.value), throwsFormatException);
  });

  test('创作者订阅使用完整目标身份，待办理不授予权益', () async {
    final host = Host();
    final service = CreatorService(host: host);
    final ready = await service.view(host.value, target);
    await service.begin(
      host.value,
      target,
      ready.plan,
      ready.plan.tiers.single,
      BillingPeriod.monthly,
    );
    final view = await service.view(host.value, target);
    expect(view.active, isFalse);
    expect(view.payment?.amount, 25);
    expect(view.hasPending, isTrue);
    for (final request in host.requests) {
      expect(request.$2.queryParameters, target.toJson());
    }
    await service.withdraw(host.value, target, view.payment!.id);
    expect(
      (await service.view(host.value, target)).payment?.state,
      'cancelled',
    );
  });

  test('服务端已恢复续订时清除本机待办', () async {
    final host = Host()..intentState = 'applied';
    final service = CreatorService(host: host);
    final ready = await service.view(host.value, target);
    await service.begin(
      host.value,
      target,
      ready.plan,
      ready.plan.tiers.single,
      BillingPeriod.monthly,
    );
    final reopened = CreatorService(host: host);
    expect((await reopened.view(host.value, target)).payment, isNull);
  });

  testWidgets('冻结版概览卡、档位卡和编辑弹层使用当前服务端数据', (tester) async {
    final host = Host();
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: Language.delegates,
        supportedLocales: Language.supportedLocales,
        home: CreatorPage(
          service: CreatorService(host: host),
          membershipBadge: (context, level, cid) => Text('$level $cid'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('我的创作者会员'), findsOneWidget);
    expect(find.text('已登记订阅人数'), findsOneWidget);
    expect(find.text('预计月收入'), findsOneWidget);
    expect(find.text('谁订阅了我'), findsOneWidget);
    expect(find.text('freedom CN123'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('档位'), findsOneWidget);
    expect(
      host.requests.map((request) => request.$2.path),
      unorderedEquals([
        '/creator/plans',
        '/creator/subscribers',
        '/member/subscription',
      ]),
    );
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('编辑会员档'), findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(3));
  });

  testWidgets('挂起、断网和 401 时保留创作者列表，重试回填原有数据', (tester) async {
    final pending = Completer<void>();
    final host = Host()..beforePlans = () => pending.future;
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    final create = find.widgetWithText(FilledButton, '创建会员档');
    final retry = find.widgetWithText(OutlinedButton, '重试');

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: Language.delegates,
        supportedLocales: Language.supportedLocales,
        home: CreatorPage(service: CreatorService(host: host)),
      ),
    );
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('创作者')),
      findsOneWidget,
    );
    expect(find.text('我的创作者会员'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(retry, findsNothing);

    host.beforePlans = null;
    pending.completeError(const SocketException('断网'));
    await tester.pumpAndSettle();
    expect(find.text('我的创作者会员'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(
      find.ancestor(of: retry, matching: find.byType(ListView)),
      findsOneWidget,
    );

    host.beforeSession = () async => throw const SquareApiException(
      '登录证明被拒绝',
      statusCode: 401,
      errorCode: 'invalid_mls_proof',
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('我的创作者会员'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(retry, findsOneWidget);

    host.beforeSession = null;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    expect(find.text('档位'), findsOneWidget);
    expect(find.text('新增会员档'), findsOneWidget);
    expect(retry, findsNothing);
  });
}
