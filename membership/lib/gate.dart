part of 'membership.dart';

class MembershipBusinessGate extends StatefulWidget {
  const MembershipBusinessGate({
    super.key,
    required this.child,
    this.localContent = false,
    this.sessionProvider,
  });
  final Widget child;
  final bool localContent;
  final MembershipSessionProvider? sessionProvider;
  @override
  State<MembershipBusinessGate> createState() => _MembershipBusinessGateState();
}

class _MembershipBusinessGateState extends State<MembershipBusinessGate> {
  bool _unregistered = false;
  int _generation = 0;
  bool _ready = false;
  String? _error;
  Future<void>? _actionFlight;
  ValueListenable<int>? _security;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_generation != 0) {
      return;
    }
    _security = MembershipHost.current.revision(context);
    _security?.addListener(_changed);
    MembershipRevision.instance.listenable.addListener(_changed);
    _check();
  }

  void _changed() {
    _generation++;
    if (mounted) {
      setState(() {
        _ready = false;
        _error = null;
      });
    }
    _check();
  }

  Future<void> _retry() {
    final existing = _actionFlight;
    if (existing != null) {
      return existing;
    }
    late final Future<void> task;
    task = _check(userInitiated: true).whenComplete(() {
      if (identical(_actionFlight, task)) {
        _actionFlight = null;
      }
    });
    _actionFlight = task;
    return task;
  }

  Future<void> _check({bool userInitiated = false}) async {
    final generation = ++_generation;
    _unregistered = false;
    final revision = _security?.value;
    try {
      if (!widget.localContent) {
        final provider =
            widget.sessionProvider ?? MembershipHost.current.session(context);
        final resolution = provider == null
            ? null
            : userInitiated
            ? await MembershipHost.current.resolveAction(context, provider)
            : await provider.resolveSession();
        if (!mounted ||
            generation != _generation ||
            revision != _security?.value) {
          return;
        }
        final session = resolution?.session;
        if (session == null) {
          setState(() {
            _ready = false;
            _error =
                resolution?.message ?? SquareSessionStatus.noWallet.message;
            _unregistered = resolution?.errorCode == 'identity_unregistered';
          });
          return;
        }
        await MembershipAccess.requireSquareSession(session);
      }
      if (!mounted ||
          generation != _generation ||
          revision != _security?.value) {
        return;
      }
      setState(() {
        _ready = true;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted ||
          generation != _generation ||
          revision != _security?.value) {
        return;
      }
      setState(() {
        _ready = false;
        _error = MembershipHost.current.sessionError(error);
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    _security?.removeListener(_changed);
    MembershipRevision.instance.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return widget.child;
    }
    if (_unregistered) {
      return Scaffold(
        body: MembershipHost.current.registration(
          description: '注册后即可使用公民服务。',
          onRegistered: _changed,
        ),
      );
    }
    return Scaffold(
      body: _error == null
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) => RefreshIndicator(
                onRefresh: _retry,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    SizedBox(
                      height: constraints.maxHeight,
                      child: Center(
                        child: Text(_error!, textAlign: TextAlign.center),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// 服务端规则的本地执行器。原账本是确认值，预留是尚未确认的本机请求；两者不互相冒充。 / The local actuator of the server-side rules. The original ledger is the confirmed value, and the reserved is an unconfirmed local request; the two do not impersonate each other.
/// 所有数值上限均消费gate/plan，不按会员名称推导，不持久化授权或另建用量表。 / All numerical upper limits consume gate/plan, not derived according to the member name, no permanent authorization or separate scale.
final class MembershipResourceGate implements SquareResourceGate {
  static const _stockMetrics = {'storage_bytes', 'attachment_bytes'};
  final Map<String, _ResourceScope> _scopes = {};
  String _key(String origin, SquareSession s) => jsonEncode([
    origin,
    s.userIdentity.toJson(),
    s.accountId,
    s.deviceId,
    s.sessionToken,
  ]);

  @override
  void invalidate(String accountId) {
    _scopes.removeWhere((_, scope) => scope.session.accountId == accountId);
    MembershipAccess._citizenSessions.removeWhere(
      (_, session) => session.accountId == accountId,
    );
    MembershipAccess._authorizations.removeWhere(
      (_, entry) => entry.session.accountId == accountId,
    );
  }

  void expireMember(String? cid) {
    for (final scope in _scopes.values) {
      if (scope.session.cidNumber == cid) {
        scope.invalidateStock();
      }
    }
  }

  @override
  int sample(String origin, SquareSession session) =>
      _scopes[_key(origin, session)]?.stockRevision ?? 0;

  /// 用真实服务端时间锚定单调时钟；手机系统时间跳变不能延长服务端许可。 / Use the real server time to anchor the monotone clock; the time jump of the mobile phone system cannot extend the server license.
  @override
  void observe(
    String origin,
    SquareSession session,
    Map<String, dynamic> data, {
    String? path,
    int? sample,
  }) {
    if (path != null &&
        (RegExp(r'^/api/8964/uploads/[^/]+/(complete|abort)$').hasMatch(path) ||
            RegExp(r'^/api/8964/posts/[^/]+/delete$').hasMatch(path))) {
      expireMember(session.cidNumber);
      MembershipAccess._authorizations.remove(session.cidNumber);
    }
    final raw = data['gate'];
    if (raw is! Map<String, dynamic> ||
        raw['version'] != 2 ||
        raw['cid_number'] != session.cidNumber ||
        raw['account_id'] != session.accountId ||
        raw['device_id'] != session.deviceId) {
      return;
    }
    final now = raw['server_time'],
        end = raw['valid_until'],
        day = raw['day_millis'];
    if (!_number(now) ||
        !_number(end) ||
        !_number(day) ||
        day == 0 ||
        end <= now ||
        raw['rules'] is! Map ||
        raw['resource_actions'] is! Map ||
        raw['daily_limits'] is! Map ||
        raw['device_limits'] is! Map ||
        raw['profile_media'] is! Map) {
      return;
    }
    MembershipAccess.rememberCitizenSession(session);
    if (raw['plans'] is List) {
      final plans = MembershipApi.decodeMembershipPlans(raw['plans']);
      MembershipAccess._plans[session.cidNumber] = {
        for (final p in plans) p.memberLevel: p,
      };
    }
    final key = _key(origin, session);
    var scope = _scopes[key];
    if (scope != null && now < scope.anchor) {
      return;
    }
    scope ??= _ResourceScope(session);
    _scopes[key] = scope;
    scope.session = session;
    scope.anchor = now as int;
    scope.clock = Stopwatch()..start();
    scope.receivedAt = DateTime.now().millisecondsSinceEpoch;
    scope.deadline = end as int;
    scope.gate = raw;
    final usage = data['usage'];
    if (usage is Map && _number(usage['day_start']) && usage['daily'] is Map) {
      final window = usage['day_start'] as int;
      for (final entry in (usage['daily'] as Map).entries) {
        if (entry.key is String && _number(entry.value)) {
          scope.confirm(entry.key as String, window, entry.value as int);
        }
      }
    }
    if (data['authorization'] is Map) {
      try {
        final member = MembershipApi.decodeResourceAuthorization(data);
        final u = member.usageState;
        // 在途变更可能已经包含在快照中，不能把快照再与其预留相加。 / In-the-way changes may already be included in the snapshot, and the snapshot cannot be added to its reservation.
        // 变更结束前继续使用原基线；结束后只接受本代次发起的新采样。 / Continue to use the original baseline before the end of the change; only accept new samples initiated by this generation after the end.
        final currentSample = sample == null || sample == scope.stockRevision;
        final pendingStock = scope.holds.any(
          (h) => h.amounts.keys.any((k) => _stockMetrics.contains(k.$1)),
        );
        if (u != null && currentSample && !pendingStock) {
          scope.gauges = {'storage_bytes': u.usedBytes + u.reservedBytes};
        }
        final attachment = currentSample && !pendingStock && usage is Map
            ? usage['attachment']
            : null;
        scope.attachmentAvailable =
            attachment is Map && attachment['status'] == 'available';
        if (scope.attachmentAvailable) {
          for (final entry in const {'bytes': 'attachment_bytes'}.entries) {
            if (_number(attachment[entry.key])) {
              scope.gauges[entry.value] = attachment[entry.key] as int;
            }
          }
        }
      } on Object {
        scope.gauges.clear();
      }
    }
  }

  /// 规则未知时不伪造会员或零用量；普通操作仍到原服务端校验。 / When the rules are unknown, the membership or zero usage is not faked; ordinary operations still go to the original server for verification.
  /// 聊天使用会员门禁许可；其它业务按现有轻节点快照和静态规则预检。 / Chat uses member access control license; other services are pre-checked according to existing light node snapshots and static rules.
  @override
  Future<SquareResourceLease> reserve({
    required String origin,
    required SquareSession session,
    required String operation,
    String? target,
    String? operationId,
    Map<String, int> costs = const {},
    Map<String, Map<String, int>> actions = const {},
  }) async {
    await session.validateCurrent();
    final key = _key(origin, session);
    final scope = _scopes[key];
    if (!session.isUsable) {
      throw const SquarePreflightException('当前公民会话已失效', 'session_expired');
    }
    if (scope == null || scope.now >= scope.deadline) {
      return _LocalResourceLease(null, const {}, null);
    }
    final current = scope;
    final plan = switch (operation) {
      'chat' => MembershipAccess._authorizedPlan(session),
      'contacts' || 'card' || 'card_avatar' => null,
      _ => MembershipAccess._lightPlan(session),
    };
    final limits = <String, int>{};
    _copyNumbers(current.gate['daily_limits'], limits);
    if (plan != null) {
      limits.addAll(plan.dailyLimits);
    }
    final device = current.gate['device_limits'] as Map;
    final minute = device['window_millis'];
    if (_number(minute) && minute > 0) {
      for (final e in const {
        'frames': 'device_frames',
        'frame_bytes': 'device_frame_bytes',
        'pings': 'device_pings',
      }.entries) {
        if (_number(device[e.key])) {
          limits[e.value] = device[e.key] as int;
        }
      }
    }
    if (plan != null) {
      limits.addAll({'storage_bytes': plan.usage.storageBytes});
      limits.addAll(plan.resources);
    }
    final amounts = <String, int>{...costs};
    final actionRules = current.gate['resource_actions'] as Map;
    for (final action in actions.entries) {
      final rules = actionRules[action.key];
      if (rules is! List) {
        continue;
      }
      for (final raw in rules) {
        if (raw is! Map ||
            raw['metric'] is! String ||
            raw['amount'] is! String) {
          continue;
        }
        if (raw['when'] == 'begin_attachment' &&
            action.value['begin_attachment'] != 1) {
          continue;
        }
        final amount = raw['amount'] == 'one' ? 1 : action.value[raw['amount']];
        if (amount == null || amount == 0 && raw['when'] == 'positive') {
          continue;
        }
        if (amount < 0) {
          throw const SquarePreflightException(
            '资源请求不合法',
            'invalid_resource_cost',
          );
        }
        amounts.update(
          raw['metric'] as String,
          (v) => v + amount,
          ifAbsent: () => amount,
        );
      }
    }
    final day = current.gate['day_millis'] as int;
    final reserved = <(String, int), int>{};
    final chargeAt = current.now;
    // 同一附件许可仅有一份本地预留；重试仍逐次检查设备帧并交服务端核对指纹。 / There is only one local reservation for the same attachment license; try to check the device frame one by one and submit it to the server to check the fingerprint.
    final previous = operationId == null
        ? null
        : current.operations[operationId];
    for (final entry in amounts.entries) {
      if (entry.value < 0 || entry.value > 9007199254740991) {
        throw const SquarePreflightException(
          '资源请求不合法',
          'invalid_resource_cost',
        );
      }
      final metric = entry.key;
      if (previous != null &&
          (metric == 'attachment_begins' ||
              metric == 'attachment_bytes' &&
                  !previous._done &&
                  previous.amounts.keys.any((k) => k.$1 == metric))) {
        continue;
      }
      final gauge = _stockMetrics.contains(metric);
      final window = gauge
          ? -1
          : chargeAt ~/
                (metric.startsWith('device_') && _number(minute) && minute > 0
                    ? minute as int
                    : day) *
                (metric.startsWith('device_') && _number(minute) && minute > 0
                    ? minute as int
                    : day);
      final id = (metric, window);
      final used = gauge
          ? current.gauges[metric] ?? 0
          : current.confirmed[id] ?? 0;
      final pending = current.holds.fold<int>(
        0,
        (v, hold) => v + (hold.amounts[id] ?? 0),
      );
      final limit = limits[metric];
      if (limit != null && used + pending + entry.value > limit) {
        throw SquarePreflightException('当前资源用量已达上限，请查看会员用量', 'resource_limit');
      }
      reserved[id] = entry.value;
    }
    final lease = _LocalResourceLease(
      current,
      reserved,
      () =>
          identical(_scopes[key], current) &&
          MembershipAccess._sameSession(current.session, session),
    );
    lease.previous = previous;
    if (operationId != null && previous == null) {
      current.operations[operationId] = lease;
    }
    if (reserved.keys.any((k) => _stockMetrics.contains(k.$1))) {
      current.stockRevision++;
    }
    current.holds.add(lease);
    return lease;
  }

  Map<String, dynamic>? profileMedia(String origin, SquareSession session) {
    final scope = _scopes[_key(origin, session)];
    return scope != null
        ? Map<String, dynamic>.from(scope.gate['profile_media'] as Map)
        : null;
  }

  static bool _number(Object? v) => v is int && v >= 0 && v <= 9007199254740991;
  static void _copyNumbers(Object? source, Map<String, int> to) {
    if (source is Map) {
      for (final e in source.entries) {
        if (e.key is String && _number(e.value)) {
          to[e.key as String] = e.value as int;
        }
      }
    }
  }
}

final class _ResourceScope {
  _ResourceScope(this.session);
  SquareSession session;
  int anchor = 0, deadline = 0;
  Stopwatch clock = Stopwatch();
  int receivedAt = DateTime.now().millisecondsSinceEpoch;
  int get now {
    final wall = DateTime.now().millisecondsSinceEpoch - receivedAt;
    return anchor +
        (wall > clock.elapsedMilliseconds ? wall : clock.elapsedMilliseconds);
  }

  Map<String, dynamic> gate = {};
  bool attachmentAvailable = false;
  Map<String, int> gauges = {};
  final Map<(String, int), int> confirmed = {};
  final List<_LocalResourceLease> holds = [];
  final Map<String, _LocalResourceLease> operations = {};
  int stockRevision = 0;
  void invalidateStock() {
    stockRevision++;
    gauges.clear();
    MembershipAccess._authorizations.remove(session.cidNumber);
  }

  void confirm(String metric, int window, int used) {
    final key = (metric, window);
    if (used > (confirmed[key] ?? -1)) {
      confirmed[key] = used;
    }
  }
}

final class _LocalResourceLease implements SquareResourceLease {
  _LocalResourceLease(this.scope, this.amounts, this.current);
  final _ResourceScope? scope;
  final Map<(String, int), int> amounts;
  final bool Function()? current;
  _LocalResourceLease? previous;
  bool _sent = false, _done = false;
  void _unknownStock() {
    final s = scope;
    if (s == null) {
      return;
    }
    var changed = false;
    for (final key in amounts.keys.toList()) {
      if (MembershipResourceGate._stockMetrics.contains(key.$1)) {
        s.gauges.remove(key.$1);
        amounts.remove(key);
        changed = true;
      }
    }
    // 存量不是不可逆日扣量。未知存量明确失效，下一次按需采样或交服务端判定；日扣量仍保留。 / The stock is not irreversible daily deduction. The unknown stock is clearly invalid, and the next on-demand sampling or delivery to the server for judgment; the daily deduction is still retained.
    if (changed) {
      s.invalidateStock();
    }
  }

  @override
  void sent() {
    if (current?.call() == false) {
      throw const SquarePreflightException('当前用户已变化', 'identity_changed');
    }
    _sent = true;
  }

  @override
  void cancel() {
    if (_sent && !_done) {
      _unknownStock();
    }
    if (!_sent && !_done) {
      _done = true;
      scope?.holds.remove(this);
      scope?.operations.removeWhere((_, value) => identical(value, this));
    }
  }

  @override
  void finish({
    Map<String, String>? headers,
    ResourceUsage? receipt,
    bool accepted = true,
    bool uncertain = false,
  }) {
    if (_done || current?.call() == false) {
      return;
    }
    final raw = headers?['x-citizenserve-usage'];
    if (receipt == null && raw != null && raw.length <= 8192) {
      try {
        final v = jsonDecode(raw);
        if (v is Map<String, dynamic> &&
            MembershipResourceGate._number(v['server_time_millis']) &&
            v['counters'] is List &&
            (v['counters'] as List).every(
              (c) =>
                  c is Map &&
                  c['metric'] is String &&
                  MembershipResourceGate._number(c['window_start_millis']) &&
                  MembershipResourceGate._number(c['used']) &&
                  MembershipResourceGate._number(c['charged']),
            )) {
          // 官方Proto解析直接进入WSS使用的同一类型，不逐字段回抄。 / The official Proto parsing directly enters the same type used by WSS, and does not copy back by field.
          receipt = ResourceUsage()..mergeFromProto3Json(v);
        }
      } on FormatException {
        /* 损坏回执不退款。 / The damaged receipt will not be refunded. */
      }
    }
    final s = scope;
    if (s != null && receipt != null) {
      if (receipt.userId != s.session.cidNumber ||
          receipt.deviceId != s.session.deviceId ||
          receipt.accountId != s.session.accountId ||
          !MembershipResourceGate._number(receipt.serverTimeMillis.toInt())) {
        return;
      }
      for (final c in receipt.counters) {
        if (c.metric.isEmpty ||
            !MembershipResourceGate._number(c.windowStartMillis.toInt()) ||
            !MembershipResourceGate._number(c.used.toInt()) ||
            !MembershipResourceGate._number(c.charged.toInt()) ||
            c.charged > c.used) {
          return;
        }
      }
      final counters = receipt.counters;
      for (final c in counters) {
        s.confirm(c.metric, c.windowStartMillis.toInt(), c.used.toInt());
      }
      if (uncertain) {
        // 部分回执只结算其准确窗口；未知剩余继续预留，不重复累计已确认成本。 / Part of the receipt only settles its accurate window; the unknown surplus continues to be reserved, and the cumulative confirmed cost is not repeated.
        amounts.removeWhere(
          (key, _) => counters.any(
            (c) => c.metric == key.$1 && c.windowStartMillis.toInt() == key.$2,
          ),
        );
        _unknownStock();
        if (amounts.isNotEmpty) {
          return;
        }
      }
    } else if (raw != null || uncertain && _sent) {
      _unknownStock();
      if (amounts.isNotEmpty) {
        return;
      }
    }
    // 重试回执结算原许可，不把同一操作的未知日扣量留成第二份消耗。 / Retry receipt settlement against the original grant, rather than counting the same operation's unknown daily usage as a second consumption.
    final licensed =
        accepted ||
        receipt != null &&
            receipt.counters.any((c) => c.metric == 'attachment_begins');
    final prior = previous;
    if (licensed &&
        prior != null &&
        !prior._done &&
        identical(prior.scope, s)) {
      // 新会话的真实同身份回执也能结算旧令牌的未知预留；旧令牌本身仍不可发送。 / The real identity receipt of the new session can also settle the unknown reservation of the old token; the old token itself still cannot be sent.
      prior._unknownStock();
      prior._done = true;
      s?.holds.remove(prior);
    }
    if (amounts.keys.any(
      (k) => MembershipResourceGate._stockMetrics.contains(k.$1),
    )) {
      _unknownStock();
    }
    if (!licensed && !uncertain) {
      s?.operations.removeWhere((_, value) => identical(value, this));
    }
    _done = true;
    s?.holds.remove(this);
  }
}

// 在会员交易后按CID通知页面重新核验资源授权。 / After the member transaction, re-check the resource authorization according to the CID notification page.

/// 会员交易确认后资源授权需要重新核验的定向事件。 / After the member transaction is confirmed, the resource authorization needs to be re-checked for directional events.
///
/// 事件只通知已挂载页面按永久 [cidNumber] 重读本机统一缓存；它不携带会员档位、 / The event only notifies the mounted page to reread the local unified cache according to permanent [cidNumber]; it does not carry the member file,
/// 有效态或到期时间，避免各页面复制第二份会员状态。 / Valid status or expiration time, avoid copying the second membership status on each page.

/// 将已确定的请求定位映射到会员操作及资源预扣。
({
  String operation,
  String? target,
  Map<String, int> costs,
  Map<String, Map<String, int>> actions,
  bool connectionPreview,
})
membershipRequestPolicy(
  String path,
  String method,
  Uri uri,
  String Function() body, {
  required bool media,
  required int? expectedBytes,
}) {
  var connectionPreview = false;
  var operation = 'account';
  String? target;
  final actions = <String, Map<String, int>>{};
  final costs = <String, int>{};
  if (path == '/chat/access') {
    operation = 'chat';
    actions['chat_connect'] = const {};
    connectionPreview = true; // 仅预留后续连接，实际扣量由WS握手回执确认。 / Only the follow-up connection is reserved, and the actual amount of deduction is confirmed by the WS handshake receipt.
  } else if (path.startsWith('/membergate')) {
    operation = 'membergate';
  } else if (path == '/user/contacts' || path.startsWith('/user/contacts/')) {
    operation = 'contacts';
  } else if (path.startsWith('/user/cards/')) {
    target = path.split('/')[3];
    operation = path.endsWith('/avatar') ? 'card_avatar' : 'card';
  } else if (RegExp(r'^/user/profiles/[^/]+/access$').hasMatch(path)) {
    operation = 'account';
  } else if (path.startsWith('/user/profiles/')) {
    target = path.split('/')[3];
    operation = path.contains('/assets/') ? 'profile_asset' : 'profile';
  } else if (media) {
    operation = 'media';
    actions['media_request'] = const {};
    if (method != 'HEAD') {
      actions['media_body'] = {'bytes': expectedBytes ?? 1};
    }
  } else if (path == '/notifications' &&
      method == 'GET' &&
      uri.queryParameters['group'] == 'post') {
    operation =
        'square'; // 含帖子摘要的通知分组沿广场会员规则。 / The notification with the summary of the post is grouped along the square membership rules.
  } else if (path.startsWith('/8964/') &&
      path != '/8964/blocks' &&
      !path.startsWith('/8964/blocks/')) {
    operation =
        path.contains('/feed/') || path == '/8964/posts' && method == 'GET'
        ? 'square_feed'
        : RegExp(r'^/8964/posts/[^/]+$').hasMatch(path) && method == 'GET'
        ? 'square_post'
        : path.endsWith('/confirm')
        ? 'square_publish'
        : 'square';
  }
  if (path == '/8964/uploads' && method == 'POST') {
    final data = jsonDecode(body()) as Map<String, dynamic>;
    final media = data['media_items'] as List;
    costs['storage_bytes'] =
        (data['manifest_bytes'] as int) +
        media.fold<int>(
          0,
          (n, v) => n + (v['byte_size'] as int) + (v['preview_bytes'] as int),
        );
  }
  if (operation == 'profile_asset' || operation == 'card_avatar') {
    actions['profile_read'] = const {};
    if (method != 'HEAD') {
      actions['media_body'] = {'bytes': expectedBytes ?? 1};
    }
  }
  return (
    operation: operation,
    target: target,
    costs: costs,
    actions: actions,
    connectionPreview: connectionPreview,
  );
}
