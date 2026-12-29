import 'dart:async';
import 'dart:io';

import 'package:citizen_creator/creator.dart';
import 'package:citizen_system/session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:language/language.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    'recipient_cid': target.cidNumber,
    'payer_cid': viewer.cidNumber,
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
const viewer = ServiceUserIdentity(
  cidNumber: 'CN123',
  chainId: 'registry-a',
  genesisHash:
      '0x0101010101010101010101010101010101010101010101010101010101010101',
);
const target = ServiceUserIdentity(
  cidNumber: 'CN124',
  chainId: 'registry-b',
  genesisHash:
      '0x0202020202020202020202020202020202020202020202020202020202020202',
);
const mobilePlatforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

class Host implements CreatorHost {
  final requests = <(String, Uri, Map<String, Object?>?)>[];
  String intentState = 'pending';
  String? recipientCid;
  Map<String, dynamic>? payment;
  Object revenueIncome = '9007199254740993';
  Object monthIncome = '123456';
  String revenueGenesis = viewer.genesisHash;
  Future<void> Function()? beforeSession;
  Future<void> Function()? beforePlans;
  Future<void> Function()? beforeSubscribers;
  Future<void> Function()? beforeRevenue;
  bool hasPlan = true;
  bool hasSubscribers = true;
  static final firstReceiptId = '11' * 32;
  static final secondReceiptId = '22' * 32;
  static String get revenueCursor => '1700000000000/${'aa' * 32}';
  static const cursor = 'next/+=';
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
    if (uri.path == '/creator/subscribers') await beforeSubscribers?.call();
    if (uri.path == '/creator/revenue') await beforeRevenue?.call();
    if (uri.path == '/creator/subscription/intents') {
      expect(body!['period'], 0);
      expect(body['offbank_cid'], source.offbank);
      payment = draft('creator:one', 7, 25);
      if (recipientCid != null) {
        payment!['quote']['recipient_cid'] = recipientCid;
      }
      if (intentState == 'applied') {
        payment!['result']['state'] = 'authorized';
        payment!['result']['authorization_id'] = 'a' * 64;
        payment!['quote']['immediate'] = false;
      }
    }
    if (uri.path == '/creator/subscription/intents/cancel') {
      expect(body?['order_id'], payment!['quote']['order_id']);
      payment!['result']['state'] = 'cancelled';
    }
    return switch (uri.path) {
      '/creator/plans' => {
        'is_ok': true,
        'plan': !hasPlan
            ? null
            : {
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
      '/creator/subscribers' => {
        'is_ok': true,
        'active_count': hasSubscribers ? 2 : 0,
        'subscribers': [
          if (hasSubscribers)
            (uri.queryParameters['cursor'] == null
                    ? target
                    : ServiceUserIdentity(
                        cidNumber: 'CN125',
                        chainId: 'registry-b',
                        genesisHash: target.genesisHash,
                      ))
                .toJson(),
        ],
        'next_cursor': hasSubscribers && uri.queryParameters['cursor'] == null
            ? cursor
            : null,
      },
      '/creator/revenue' => {
        'is_ok': true,
        'account_id': '0x${'03' * 32}',
        'genesis_hash': revenueGenesis,
        'income_fen': revenueIncome,
        'month_income_fen': monthIncome,
      },
      '/creator/revenue/transactions' => {
        'is_ok': true,
        'account_id': '0x${'03' * 32}',
        'genesis_hash': revenueGenesis,
        'transactions': [
          if (uri.queryParameters['cursor'] == null)
            {
              'receipt_id': firstReceiptId,
              'offbank_cid': source.offbank,
              'amount_fen': '1250',
              'paid_at': 1700000000000,
              'settlement': 'settled',
            }
          else
            {
              'receipt_id': secondReceiptId,
              'offbank_cid': source.offbank,
              'amount_fen': '375',
              'paid_at': 1699999999999,
              'settlement': 'pending',
            },
        ],
        'next_cursor': uri.queryParameters['cursor'] == null
            ? revenueCursor
            : null,
      },
      '/creator/subscription' => {
        'is_ok': true,
        'active': false,
        'needs_consent': false,
        'subscription': null,
        'pending_order_id': payment?['result']['state'] == 'pending'
            ? payment!['quote']['order_id']
            : null,
      },
      '/creator/subscription/intents' => {'is_ok': true, ...payment!},
      '/creator/subscription/confirmations' => {'is_ok': true, ...payment!},
      '/creator/subscription/intents/cancel' => {
        'is_ok': true,
        ...payment!,
      },
      _ => throw StateError(path),
    };
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('订阅报价只接受个人收款钱包的异行收款行', () {
    final order = draft('member', 1, 100);
    final quote = order['quote'] as Map<String, dynamic>;
    quote['recipient_offbank_cid'] = 'OTHER';
    expect(() => CitizenPayment.read(order), throwsFormatException);
    quote['recipient_kind'] = 'person';
    expect(CitizenPayment.read(order), isNotNull);
    quote['recipient_offbank_cid'] = source.offbank;
    expect(() => CitizenPayment.read(order), throwsFormatException);
  });

  test('收款概览区分累计和本月收益并保留整数精度', () async {
    final host = Host();
    host.monthIncome = '9007199254740992';
    final service = CreatorService(host: host);
    final overview = await service.loadRevenue(host.value);
    expect(overview.accountId, '0x${'03' * 32}');
    expect(overview.genesisHash, viewer.genesisHash);
    expect(overview.incomeFen, BigInt.parse('9007199254740993'));
    expect(overview.monthIncomeFen, BigInt.parse('9007199254740992'));
    expect(host.requests, [('GET', Uri.parse('/creator/revenue'), null)]);

    host.revenueIncome = '0';
    host.monthIncome = '0';
    expect((await service.loadRevenue(host.value)).incomeFen, BigInt.zero);
    host.revenueIncome = '1.25';
    await expectLater(service.loadRevenue(host.value), throwsFormatException);
    host.revenueIncome = '1';
    host.monthIncome = '1.25';
    await expectLater(service.loadRevenue(host.value), throwsFormatException);
    host.monthIncome = '1';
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
      source,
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
    expect((await service.view(host.value, target)).payment, isNull);
  });

  test('报价收款主体与创作者不一致时拒绝办理', () async {
    final host = Host()..recipientCid = viewer.cidNumber;
    final service = CreatorService(host: host);
    final ready = await service.view(host.value, target);
    await expectLater(
      service.begin(
        host.value,
        target,
        ready.plan,
        ready.plan.tiers.single,
        BillingPeriod.monthly,
        source,
      ),
      throwsFormatException,
    );
  });

  test('本机没有记录时使用服务端待办请求原订单', () async {
    final host = Host()..payment = draft('creator:one', 7, 25);
    final view = await CreatorService(host: host).view(host.value, target);
    expect(view.active, isFalse);
    expect(view.payment?.id, 'c' * 64);
    expect(view.hasPending, isTrue);
    final request = host.requests.singleWhere(
      (request) => request.$2.path == '/creator/subscription/confirmations',
    );
    expect(request.$3, {'order_id': 'c' * 64});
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
      source,
    );
    final reopened = CreatorService(host: host);
    expect((await reopened.view(host.value, target)).payment, isNull);
  });

  testWidgets('订阅与收益展示当月值并保留会员档编辑弹层', (tester) async {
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
          loadMemberLevel: (_) async => 'badge',
          membershipBadge: (context, level, cid) => Text('$level $cid'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('订阅与收益'), findsOneWidget);
    expect(find.text('订阅人数'), findsOneWidget);
    expect(find.text('本月收益'), findsOneWidget);
    expect(find.text('谁订阅了我'), findsNothing);
    expect(find.text('1,234.56'), findsOneWidget);
    final arrows = find.byIcon(Icons.chevron_right);
    expect(arrows, findsNWidgets(2));
    expect(
      tester.getTopRight(find.text('2')).dx,
      lessThan(tester.getTopLeft(arrows.at(0)).dx),
    );
    expect(
      tester.getTopRight(find.text('1,234.56')).dx,
      lessThan(tester.getTopLeft(arrows.at(1)).dx),
    );
    expect(find.text('badge CN123'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('档位'), findsOneWidget);
    expect(
      host.requests.map((request) => request.$2.path),
      unorderedEquals([
        '/creator/plans',
        '/creator/subscribers',
        '/creator/revenue',
      ]),
    );
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('编辑会员档'), findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(3));
  }, variant: mobilePlatforms);

  testWidgets('本月收益打开公民付固定账户并分页显示订阅款', (tester) async {
    final host = Host();
    final balance = Completer<BigInt>();
    final loaded = <CreatorPayAccount>[];
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: Language.delegates,
        supportedLocales: Language.supportedLocales,
        home: CreatorPage(
          loadPayAccount: (account) {
            loaded.add(account);
            return (address: '固定公民付地址', balance: balance.future);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('本月收益'));
    await tester.pumpAndSettle();
    expect(find.text('公民付'), findsOneWidget);
    expect(find.text('固定公民付地址'), findsOneWidget);
    expect(find.text('+12.5 公民币'), findsOneWidget);
    expect(find.text(Host.firstReceiptId), findsOneWidget);
    expect(loaded.single, (
      accountId: '0x${'03' * 32}',
      chainId: viewer.chainId,
      genesisHash: viewer.genesisHash,
    ));

    balance.complete(BigInt.from(987654));
    await tester.pumpAndSettle();
    expect(find.text('9,876.54 公民币'), findsOneWidget);
    final next = find.text(Language.forLocale(const Locale('zh')).loadMore);
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('+3.75 公民币'), findsOneWidget);
    expect(find.text(Host.secondReceiptId), findsOneWidget);
    expect(find.text('已记账 · 待结算'), findsOneWidget);
    expect(find.text('已到账'), findsOneWidget);
    expect(find.text('+12.5 公民币'), findsOneWidget);
    expect(next, findsNothing);
    expect(
      host.requests
          .where((r) => r.$2.path.endsWith('/revenue/transactions'))
          .map((r) => r.$2.queryParameters['cursor']),
      [null, Host.revenueCursor],
    );
    expect(loaded, hasLength(1));
  }, variant: mobilePlatforms);

  testWidgets('断网显示档位重试，401 保留页面，下拉恢复档位', (tester) async {
    final pending = Completer<void>();
    final host = Host()..beforePlans = () => pending.future;
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    final create = find.widgetWithText(FilledButton, '创建会员档');
    final retry = find.widgetWithText(TextButton, '重试');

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
    expect(find.text('订阅与收益'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(retry, findsNothing);

    host.beforePlans = null;
    pending.completeError(const SocketException('断网'));
    await tester.pumpAndSettle();
    expect(find.text('订阅与收益'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(find.text('会员档加载失败'), findsOneWidget);
    expect(retry, findsOneWidget);

    host.beforeSession = () async => throw const SquareApiException(
      '登录证明被拒绝',
      statusCode: 401,
      errorCode: 'invalid_mls_proof',
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('订阅与收益'), findsOneWidget);
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    expect(retry, findsNothing);
    expect(find.text('创作者信息暂不可用'), findsNothing);

    host.beforeSession = null;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    expect(find.text('档位'), findsOneWidget);
    expect(find.text('新增会员档'), findsOneWidget);
    expect(retry, findsNothing);
  });

  testWidgets('人数和收益请求挂起或失败时仍可创建会员档，零值可独立恢复', (tester) async {
    final subscribers = Completer<void>();
    final revenue = Completer<void>();
    final host = Host()..hasPlan = false;
    host.beforeSubscribers = () => subscribers.future;
    host.beforeRevenue = () => revenue.future;
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: Language.delegates,
        supportedLocales: Language.supportedLocales,
        home: CreatorPage(),
      ),
    );
    await tester.pumpAndSettle();

    final create = find.widgetWithText(FilledButton, '创建会员档');
    expect(tester.widget<FilledButton>(create).onPressed, isNotNull);
    expect(find.text('--'), findsNWidgets(2));
    subscribers.completeError(const SocketException('断网'));
    revenue.completeError(const SocketException('断网'));
    await tester.pumpAndSettle();
    expect(find.text('--'), findsNWidgets(2));
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();

    host.beforeSubscribers = null;
    host.beforeRevenue = null;
    host.hasSubscribers = false;
    host.monthIncome = '0';
    await tester.tap(find.text('订阅人数'));
    await tester.pumpAndSettle();
    expect(find.text('我的订阅者'), findsOneWidget);
    expect(find.text('暂无订阅者'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('0'), findsNWidgets(2));
  }, variant: mobilePlatforms);

  testWidgets('点击订阅人数打开我的订阅者，复用首页并按游标分页', (tester) async {
    final host = Host();
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: Language.delegates,
        supportedLocales: Language.supportedLocales,
        home: CreatorPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅人数'));
    await tester.pumpAndSettle();

    final requests = host.requests.where(
      (request) => request.$2.path == '/creator/subscribers',
    );
    expect(find.text('我的订阅者'), findsOneWidget);
    expect(find.text(target.cidNumber), findsOneWidget);
    expect(requests, hasLength(1));

    host.beforeSubscribers = () async => throw const SocketException('断网');
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text(target.cidNumber), findsOneWidget);
    expect(find.text('CN125'), findsNothing);

    host.beforeSubscribers = null;
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(requests.last.$2.queryParameters, {'cursor': Host.cursor});
    expect(find.text(target.cidNumber), findsOneWidget);
    expect(find.text('CN125'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
  }, variant: mobilePlatforms);
}
