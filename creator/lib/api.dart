part of 'creator.dart';

enum BillingPeriod {
  monthly('月'),
  quarterly('季'),
  yearly('年');

  const BillingPeriod(this.label);
  final String label;
}

class CreatorTier {
  const CreatorTier(this.id, this.name, this.prices);
  final String id;
  final String name;
  final Map<BillingPeriod, int> prices;

  factory CreatorTier.fromJson(Map<String, dynamic> json) =>
      CreatorTier(json['tier_id'] as String, json['name'] as String, {
        for (final row in (json['prices'] as List).cast<Map<String, dynamic>>())
          BillingPeriod.values.byName(row['period'] as String):
              row['price_fen'] as int,
      });

  Map<String, Object?> toJson() => {
    'tier_id': id,
    'name': name,
    'prices': [
      for (final entry in prices.entries)
        {'period': entry.key.name, 'price_fen': entry.value},
    ],
  };
}

class CreatorPlan {
  const CreatorPlan({this.version = 0, this.tiers = const []});
  final int version;
  final List<CreatorTier> tiers;

  factory CreatorPlan.fromJson(Object? value) {
    if (value == null) return const CreatorPlan();
    final json = value as Map<String, dynamic>;
    return CreatorPlan(
      version: json['version'] as int,
      tiers: (json['tiers'] as List)
          .cast<Map<String, dynamic>>()
          .map(CreatorTier.fromJson)
          .toList(growable: false),
    );
  }
}

final class _CreatorSubscribers {
  const _CreatorSubscribers({
    required this.subscribers,
    required this.activeCount,
    required this.nextCursor,
  });

  final List<ServiceUserIdentity> subscribers;
  final int activeCount;
  final String? nextCursor;
}

final class CreatorRevenue {
  const CreatorRevenue({
    required this.accountId,
    required this.genesisHash,
    required this.incomeFen,
    required this.monthIncomeFen,
  });

  final String accountId;
  final String genesisHash;
  final BigInt incomeFen;
  final BigInt monthIncomeFen;
}

typedef CreatorPayAccount = ({
  String accountId,
  String chainId,
  String genesisHash,
});

typedef CreatorPayAccountLoader =
    ({String address, Future<BigInt> balance}) Function(
      CreatorPayAccount account,
    );

final class _CreatorRevenueTransaction {
  const _CreatorRevenueTransaction(
    this.id,
    this.offbank,
    this.amount,
    this.paidAt,
    this.settlement,
  );

  final String id;
  final String offbank;
  final BigInt amount;
  final DateTime paidAt;
  final String settlement;
  (String, String) get key => (offbank, id);

  factory _CreatorRevenueTransaction.fromJson(Object? value) {
    if (value
        case {
          'receipt_id': final String id,
          'offbank_cid': final String offbank,
          'amount_fen': final String amount,
          'paid_at': final int paidAt,
          'settlement': final String settlement,
        }
        when fundingId(id) &&
            offbank.isNotEmpty &&
            const {'pending', 'settled'}.contains(settlement) &&
            RegExp(r'^[1-9][0-9]{0,38}$').hasMatch(amount) &&
            BigInt.parse(amount).bitLength <= 128 &&
            paidAt > 0 &&
            paidAt <= 8640000000000000) {
      return _CreatorRevenueTransaction(
        id,
        offbank,
        BigInt.parse(amount),
        DateTime.fromMillisecondsSinceEpoch(paidAt),
        settlement,
      );
    }
    throw const FormatException('订阅收款记录无效');
  }
}

typedef _CreatorRevenuePage = ({
  CreatorPayAccount account,
  List<_CreatorRevenueTransaction> transactions,
  String? nextCursor,
});

class CreatorView {
  const CreatorView({
    required this.plan,
    required this.active,
    required this.needsConsent,
    this.subscription,
    this.payment,
    this.wallets = const [],
  });
  final CreatorPlan plan;
  final bool active;
  final bool needsConsent;
  final Map<String, dynamic>? subscription;
  final CitizenPayment? payment;
  final List<String> wallets;
  bool get hasPending => payment?.terminal == false;
}

String _creatorPath(String suffix, ServiceUserIdentity creator) =>
    Uri(path: '/creator/$suffix', queryParameters: creator.toJson()).toString();

class CreatorService {
  CreatorService({CreatorHost? host}) : _suppliedHost = host;
  final CreatorHost? _suppliedHost;
  CreatorHost get _host =>
      _suppliedHost ?? CreatorHost.current ?? (throw StateError('创作者服务未连接'));

  Future<Map<String, dynamic>> _request(
    SquareSession session,
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    await session.validateCurrent();
    final response = await _host.request(session, method, path, body: body);
    await session.validateCurrent();
    if (response['is_ok'] != true) {
      throw const FormatException('创作者服务响应无效');
    }
    return response;
  }

  Future<CreatorPlan> loadPlan(SquareSession session) async {
    final response = await _request(
      session,
      'GET',
      _creatorPath('plans', session.userIdentity),
    );
    if (!response.containsKey('plan')) {
      throw const FormatException('创作者会员档响应无效');
    }
    return CreatorPlan.fromJson(response['plan']);
  }

  Future<_CreatorSubscribers> _loadSubscribers(
    SquareSession session, {
    String? cursor,
  }) async {
    final path = Uri(
      path: '/creator/subscribers',
      queryParameters: cursor == null ? null : {'cursor': cursor},
    );
    final response = await _request(session, 'GET', path.toString());
    final rows = response['subscribers'];
    final count = response['active_count'];
    final next = response['next_cursor'];
    if (rows is! List ||
        count is! int ||
        count < rows.length ||
        (next != null && (next is! String || next.isEmpty || next == cursor))) {
      throw const FormatException('创作者订阅名单响应无效');
    }
    return _CreatorSubscribers(
      subscribers: [
        for (final row in rows)
          ServiceUserIdentity.fromJson(row) ??
              (throw const FormatException('创作者订阅者身份无效')),
      ],
      activeCount: count,
      nextCursor: next as String?,
    );
  }

  Future<CreatorRevenue> loadRevenue(SquareSession session) async {
    final response = await _request(session, 'GET', '/creator/revenue');
    final account = response['account_id'];
    final genesis = response['genesis_hash'];
    final income = response['income_fen'];
    final monthIncome = response['month_income_fen'];
    final fen = RegExp(r'^(0|[1-9][0-9]*)$');
    if (account is! String ||
        !isCitizenAccountId(account) ||
        genesis is! String ||
        !isCitizenAccountId(genesis) ||
        genesis != session.userIdentity.genesisHash ||
        income is! String ||
        !fen.hasMatch(income) ||
        monthIncome is! String ||
        !fen.hasMatch(monthIncome)) {
      throw const FormatException('创作者收款概览无效');
    }
    return CreatorRevenue(
      accountId: account,
      genesisHash: genesis,
      incomeFen: BigInt.parse(income),
      monthIncomeFen: BigInt.parse(monthIncome),
    );
  }

  Future<_CreatorRevenuePage> _loadRevenueTransactions(
    SquareSession session, {
    String? cursor,
  }) async {
    final path = Uri(
      path: '/creator/revenue/transactions',
      queryParameters: cursor == null ? null : {'cursor': cursor},
    );
    final response = await _request(session, 'GET', path.toString());
    final accountId = response['account_id'];
    final genesisHash = response['genesis_hash'];
    final transactions = response['transactions'];
    final next = response['next_cursor'];
    if (accountId is! String ||
        !isCitizenAccountId(accountId) ||
        genesisHash is! String ||
        genesisHash != session.userIdentity.genesisHash ||
        transactions is! List ||
        transactions.length > 20 ||
        (next != null &&
            (next is! String ||
                next.isEmpty ||
                next.length > 96 ||
                next == cursor ||
                transactions.isEmpty))) {
      throw const FormatException('订阅收款列表无效');
    }
    final rows = transactions
        .map(_CreatorRevenueTransaction.fromJson)
        .toList(growable: false);
    if (rows.map((row) => row.key).toSet().length != rows.length) {
      throw const FormatException('订阅收款列表存在重复记录');
    }
    return (
      account: (
        accountId: accountId,
        chainId: session.userIdentity.chainId,
        genesisHash: genesisHash,
      ),
      transactions: rows,
      nextCursor: next as String?,
    );
  }

  Future<CreatorPlan> save(SquareSession session, CreatorPlan plan) async =>
      CreatorPlan.fromJson(
        (await _request(session, 'PUT', '/creator/plans', {
          'expected_version': plan.version,
          'tiers': [for (final tier in plan.tiers) tier.toJson()],
        }))['plan'],
      );

  Future<CreatorView> view(
    SquareSession session,
    ServiceUserIdentity creator,
  ) async {
    final response = await Future.wait([
      _request(session, 'GET', _creatorPath('plans', creator)),
      _request(session, 'GET', _creatorPath('subscription', creator)),
    ]);
    final plan = CreatorPlan.fromJson(response.first['plan']);
    final state = response[1];
    final pendingId = state['pending_order_id'];
    if (pendingId != null && !fundingId(pendingId)) {
      throw const FormatException('待办订单无效');
    }
    final saved = await _creatorIntent(session, creator);
    final orderId = pendingId ?? saved?['order_id'];
    CitizenPayment? payment;
    if (orderId is String) {
      // 服务端待办覆盖本机记录，之后始终按原订单号查询。
      if (pendingId != null && saved?['order_id'] != orderId) {
        await _saveCreatorIntent(session, creator, {'order_id': orderId});
      }
      payment = await readCitizenPayment(
        (action, body) => paymentRequest(session, creator, action, body),
        orderId,
      );
      _checkParties(session, creator, payment);
      if (payment.terminal) {
        await _saveCreatorIntent(session, creator, null);
      }
    } else if (saved != null && saved['plan_version'] != plan.version) {
      // 本机仍在等旧版报价，且服务端没有待办。
      await _saveCreatorIntent(session, creator, null);
    }
    return CreatorView(
      plan: plan,
      active: state['active'] == true,
      needsConsent: state['needs_consent'] == true,
      subscription: state['subscription'] as Map<String, dynamic>?,
      payment: payment,
      wallets: citizenPaymentWallets(state['eligible_wallet_accounts']),
    );
  }

  Future<CitizenPayment?> begin(
    SquareSession session,
    ServiceUserIdentity creator,
    CreatorPlan plan,
    CreatorTier tier,
    BillingPeriod period,
    PaymentSource source,
  ) async {
    final previous = await _creatorIntent(session, creator);
    if (previous?['order_id'] != null) {
      throw const FormatException('请先处理上一次办理');
    }
    final body = {
      'intent_id': previous?['intent_id'] ?? _creatorRequestId(),
      'tier_id': tier.id,
      'period': period.index,
      'plan_version': plan.version,
      'offbank_cid': source.offbank,
      'payer_account_id': source.wallet,
    };
    if (previous != null && body.keys.any((k) => previous[k] != body[k])) {
      throw const FormatException('请重试上一次办理');
    }
    await _saveCreatorIntent(session, creator, body);
    try {
      final payment = CitizenPayment.read(
        await paymentRequest(session, creator, 'intents', body),
      );
      if (payment == null) throw const FormatException('创作者报价无效');
      _checkParties(session, creator, payment);
      payment.match(
        source,
        'creator:${tier.id}',
        plan.version,
        period.index,
        tier.prices[period]!,
      );
      await _saveCreatorIntent(
        session,
        creator,
        payment.terminal ? null : {'order_id': payment.id},
      );
      return payment;
    } on SquareApiException catch (error) {
      if ([
        'creator_plan_changed',
        'creator_quote_changed',
        'creator_intent_conflict',
      ].contains(error.errorCode)) {
        await _saveCreatorIntent(session, creator, null);
      }
      rethrow;
    }
  }

  void _checkParties(
    SquareSession session,
    ServiceUserIdentity creator,
    CitizenPayment payment,
  ) {
    if (payment.quote['payer_cid'] != session.userIdentity.cidNumber ||
        payment.quote['recipient_cid'] != creator.cidNumber) {
      throw const FormatException('创作者订阅主体不符');
    }
  }

  Future<Map<String, dynamic>> paymentRequest(
    SquareSession session,
    ServiceUserIdentity creator,
    String action,
    Map<String, Object?> body,
  ) => _request(
    session,
    'POST',
    _creatorPath('subscription/$action', creator),
    body,
  );

  Future<void> withdraw(
    SquareSession session,
    ServiceUserIdentity creator,
    String requestId,
  ) async {
    final payment = CitizenPayment.read(
      await paymentRequest(session, creator, 'intents/cancel', {
        'order_id': requestId,
      }),
    );
    if (payment == null || payment.id != requestId) {
      throw const FormatException('原订单不匹配');
    }
    _checkParties(session, creator, payment);
    await _saveCreatorIntent(session, creator, {'order_id': requestId});
  }

  Future<void> cancel(
    SquareSession session,
    ServiceUserIdentity creator,
    String id,
  ) async {
    checkStopped(
      await paymentRequest(session, creator, 'cancel', {
        'authorization_id': id,
      }),
      id,
    );
  }
}
