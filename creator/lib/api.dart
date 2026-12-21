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

  Future<String?> loadMemberLevel(SquareSession session) async {
    final response = await _request(session, 'GET', '/member/subscription');
    final subscription = response['subscription'];
    if (subscription == null) return null;
    if (subscription is! Map<String, dynamic> ||
        subscription['paid_until'] is! int ||
        subscription['level'] is! String) {
      throw const FormatException('平台会员状态无效');
    }
    return (subscription['paid_until'] as int) >
            DateTime.now().millisecondsSinceEpoch
        ? subscription['level'] as String
        : null;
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
    final state = response[1];
    var payment = CitizenPayment.read(state['pending']);
    if (payment == null) {
      final last = await _creatorIntent(session, creator);
      if (last?['accepted'] == true && last?['request_id'] is String) {
        payment = await readCitizenPayment(
          (action, body) => paymentRequest(session, creator, action, body),
          last!['request_id'] as String,
        );
      }
    } else {
      await _saveCreatorIntent(session, creator, {
        'request_id': payment.id,
        'accepted': true,
      });
    }
    return CreatorView(
      plan: CreatorPlan.fromJson(response.first['plan']),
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
  ) async {
    final previous = await _creatorIntent(session, creator);
    final pending = previous?['accepted'] == true ? null : previous;
    if (pending != null &&
        (pending['tier_id'] != tier.id ||
            pending['period'] != period.name ||
            pending['plan_version'] != plan.version)) {
      throw const FormatException('请先撤销上一次待办理申请');
    }
    final body =
        pending ??
        <String, Object?>{
          'request_id': _creatorRequestId(),
          'tier_id': tier.id,
          'period': period.name,
          'plan_version': plan.version,
        };
    await _saveCreatorIntent(session, creator, body);
    try {
      final response = await _request(
        session,
        'POST',
        _creatorPath('subscription/intents', creator),
        body,
      );
      final payment = CitizenPayment.read(response['payment']);
      if (payment?.id == body['request_id']) {
        await _saveCreatorIntent(session, creator, {
          'request_id': payment!.id,
          'accepted': true,
        });
        return payment;
      }
      final intent = response['intent'];
      if (payment == null &&
          intent is Map<String, dynamic> &&
          intent['state'] == 'applied') {
        await _saveCreatorIntent(session, creator, null);
        return null;
      }
      throw const FormatException('创作者办理状态无效');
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
    await paymentRequest(session, creator, 'intents/cancel', {
      'request_id': requestId,
    });
    await _saveCreatorIntent(session, creator, {
      'request_id': requestId,
      'accepted': true,
    });
  }

  Future<void> cancel(
    SquareSession session,
    ServiceUserIdentity creator,
  ) async {
    await paymentRequest(session, creator, 'cancel', {});
  }
}
