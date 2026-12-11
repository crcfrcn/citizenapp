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

class CreatorPageData {
  const CreatorPageData({
    this.plan = const CreatorPlan(),
    this.activeCount = 0,
  });
  final CreatorPlan plan;
  final int activeCount;
}

class CreatorView {
  const CreatorView({
    required this.plan,
    required this.active,
    required this.needsConsent,
    this.subscription,
    this.pending,
  });
  final CreatorPlan plan;
  final bool active;
  final bool needsConsent;
  final Map<String, dynamic>? subscription;
  final Map<String, Object?>? pending;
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

  Future<CreatorPageData> load(SquareSession session) async {
    final response = await Future.wait([
      _request(session, 'GET', _creatorPath('plans', session.userIdentity)),
      _request(session, 'GET', '/creator/subscribers'),
    ]);
    return CreatorPageData(
      plan: CreatorPlan.fromJson(response.first['plan']),
      activeCount: response[1]['active_count'] as int,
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
    return CreatorView(
      plan: CreatorPlan.fromJson(response.first['plan']),
      active: state['active'] == true,
      needsConsent: state['needs_consent'] == true,
      subscription: state['subscription'] as Map<String, dynamic>?,
      pending: await _creatorIntent(session, creator),
    );
  }

  Future<void> begin(
    SquareSession session,
    ServiceUserIdentity creator,
    CreatorPlan plan,
    CreatorTier tier,
    BillingPeriod period,
  ) async {
    final pending = await _creatorIntent(session, creator);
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
      await _request(
        session,
        'POST',
        _creatorPath('subscription/intents', creator),
        body,
      );
    } on SquareApiException catch (error) {
      if ([
        'creator_plan_changed',
        'creator_quote_changed',
        'creator_intent_conflict',
      ].contains(error.errorCode))
        await _saveCreatorIntent(session, creator, null);
      rethrow;
    }
  }

  Future<void> cancel(
    SquareSession session,
    ServiceUserIdentity creator,
  ) async {
    final pending = await _creatorIntent(session, creator);
    if (pending == null) {
      await _request(
        session,
        'POST',
        _creatorPath('subscription/cancel', creator),
        {},
      );
      return;
    }
    try {
      await _request(
        session,
        'POST',
        _creatorPath('subscription/intents/cancel', creator),
        {'request_id': pending['request_id']},
      );
    } on SquareApiException catch (error) {
      if (error.errorCode != 'creator_intent_not_found') rethrow;
    }
    await _saveCreatorIntent(session, creator, null);
  }
}
