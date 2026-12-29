part of 'creator.dart';

class _MyCreatorSubscribersPage extends StatefulWidget {
  const _MyCreatorSubscribersPage({
    required this.service,
    required this.session,
    required this.firstPage,
  });

  final CreatorService service;
  final SquareSession? session;
  final _CreatorSubscribers? firstPage;

  @override
  State<_MyCreatorSubscribersPage> createState() =>
      _MyCreatorSubscribersState();
}

class _MyCreatorSubscribersState extends State<_MyCreatorSubscribersPage> {
  final _subscribers = <ServiceUserIdentity>{};
  ValueListenable<int>? _revision;
  SquareSession? _session;
  String? _cursor;
  int _generation = 0;
  bool _loading = false;
  bool _resolved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_generation != 0) return;
    _revision = CreatorHost.current?.revision(context)?..addListener(_reset);
    unawaited(_load(useFirstPage: true));
  }

  @override
  void dispose() {
    _revision?.removeListener(_reset);
    super.dispose();
  }

  void _reset() {
    setState(() {
      _generation++;
      _subscribers.clear();
      _session = null;
      _cursor = null;
      _loading = false;
      _resolved = false;
    });
  }

  Future<void> _load({bool more = false, bool useFirstPage = false}) async {
    if (_loading) return;
    final generation = ++_generation;
    setState(() => _loading = true);
    try {
      final firstPage = useFirstPage ? widget.firstPage : null;
      final initialSession = useFirstPage ? widget.session : null;
      final session = more
          ? _session
          : initialSession ?? await CreatorHost.current?.session(context);
      if (session == null || !mounted || generation != _generation) return;
      final page =
          firstPage ??
          await widget.service._loadSubscribers(
            session,
            cursor: more ? _cursor : null,
          );
      await session.validateCurrent();
      if (!mounted || generation != _generation) return;
      setState(() {
        _session = session;
        if (!more) _subscribers.clear();
        _subscribers.addAll(page.subscribers);
        _cursor = page.nextCursor;
        _resolved = true;
      });
    } on Object {
      // 翻页失败时保留已显示的名单和待加载游标。
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(language.uiWhoSubscribedToMe)),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_loading) const LinearProgressIndicator(),
            for (final subscriber in _subscribers)
              ListTile(title: Text(subscriber.cidNumber)),
            if (_cursor != null)
              TextButton(
                onPressed: _loading ? null : () => _load(more: true),
                child: Text(language.loadMore),
              ),
            if (!_loading && _subscribers.isEmpty)
              Center(child: Text(_resolved ? '暂无订阅者' : '--')),
          ],
        ),
      ),
    );
  }
}

class CreatorSubscribeButton extends StatefulWidget {
  const CreatorSubscribeButton({
    super.key,
    required this.creator,
    this.service,
  });
  final ServiceUserIdentity creator;
  final CreatorService? service;

  @override
  State<CreatorSubscribeButton> createState() => _CreatorSubscribeButtonState();
}

class _CreatorSubscribeButtonState extends State<CreatorSubscribeButton> {
  late final CreatorService _service = widget.service ?? CreatorService();
  Future<CreatorView?>? _view;
  SquareSession? _session;
  ValueListenable<int>? _revision;
  int _generation = 0;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_view != null) return;
    _revision = CreatorHost.current?.revision(context)?..addListener(_refresh);
    _view = _load(++_generation);
  }

  @override
  void didUpdateWidget(CreatorSubscribeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.creator != widget.creator) _refresh();
  }

  @override
  void dispose() {
    _revision?.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _session = null;
      _view = _load(++_generation);
    });
  }

  Future<CreatorView?> _load(int generation) async {
    final creator = widget.creator;
    final session = await CreatorHost.current?.session(context);
    if (session == null || session.userIdentity == creator) return null;
    final view = await _service.view(session, creator);
    if (mounted && generation == _generation) _session = session;
    return view;
  }

  Future<void> _open(CreatorView view) async {
    final session = _session;
    if (session == null || _busy) return;
    final owner = widget.creator;
    final generation = _generation;
    final payment = view.payment;
    final action =
        await showModalBottomSheet<
          ({String operation, CreatorTier? tier, BillingPeriod? period})
        >(
          context: context,
          builder: (context) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                if (view.active && view.subscription != null)
                  ListTile(
                    title: Text(
                      view.needsConsent ? '当前权益有效，下一期需要重新授权' : '当前权益有效',
                    ),
                    subtitle: Text(
                      '已付至 ${DateTime.fromMillisecondsSinceEpoch(view.subscription!['paid_until'] as int).toLocal()}',
                    ),
                  ),
                if (view.needsConsent &&
                    view.subscription?['authorization_state'] != 'revoked')
                  const ListTile(title: Text('旧授权可在零钱包授权列表撤销')),
                if (payment != null)
                  ListTile(
                    title: Text(payment.canPay ? '继续付款' : payment.statusLabel),
                    onTap: payment.terminal
                        ? null
                        : () => Navigator.pop(context, (
                            operation: 'pay',
                            tier: null,
                            period: null,
                          )),
                  ),
                if (payment?.canWithdraw == true)
                  ListTile(
                    title: const Text('撤回待办'),
                    onTap: () => Navigator.pop(context, (
                      operation: 'withdraw',
                      tier: null,
                      period: null,
                    )),
                  ),
                if (view.subscription?['renew'] == true)
                  ListTile(
                    title: const Text('取消续订'),
                    onTap: () => Navigator.pop(context, (
                      operation: 'cancel',
                      tier: null,
                      period: null,
                    )),
                  ),
                if (!view.hasPending)
                  for (final tier in view.plan.tiers)
                    for (final entry in tier.prices.entries)
                      ListTile(
                        title: Text('${tier.name} · ${entry.key.label}'),
                        subtitle: Text(
                          '${formatFen(BigInt.from(entry.value))} 元',
                        ),
                        onTap: () => Navigator.pop(context, (
                          operation: 'subscribe',
                          tier: tier,
                          period: entry.key,
                        )),
                      ),
              ],
            ),
          ),
        );
    if (!mounted || generation != _generation || action == null) return;
    setState(() => _busy = true);
    try {
      CitizenPayment? order;
      switch (action.operation) {
        case 'subscribe':
          final source = await choosePayment(context, view.wallets);
          if (source == null || !mounted || generation != _generation) return;
          order = await _service.begin(
            session,
            owner,
            view.plan,
            action.tier!,
            action.period!,
            source,
          );
        case 'pay':
          order = payment;
        case 'withdraw':
          await _service.withdraw(session, owner, payment!.id);
        case 'cancel':
          await stopSubscription(
            context,
            session,
            view.subscription,
            '创作者会员 · ${owner.cidNumber}',
            (id) => _service.cancel(session, owner, id),
          );
      }
      if (!mounted || generation != _generation) return;
      if (order?.canPay == true) {
        final paid = await continueCitizenPayment(
          context: context,
          session: session,
          eligibleWallets: view.wallets,
          order: order!,
          acceptsQuote: (quote) {
            if (quote['recipient_cid'] != owner.cidNumber ||
                quote['revision'] != view.plan.version.toString()) {
              return false;
            }
            final period = BillingPeriod.values[quote['period'] as int];
            return view.plan.tiers.any(
              (tier) =>
                  quote['project_id'] == 'creator:${tier.id}' &&
                  tier.prices[period] == order!.amount,
            );
          },
          post: (action, body) =>
              _service.paymentRequest(session, owner, action, body),
        );
        if (mounted && generation == _generation) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(paid.statusLabel)));
        }
      }
    } on Object {
      if (!mounted || generation != _generation) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('创作者订阅操作未完成，请重试')));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (generation == _generation) _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<CreatorView?>(
    future: _view,
    builder: (context, snapshot) {
      final view = snapshot.data;
      if (view == null ||
          view.plan.tiers.isEmpty &&
              view.subscription == null &&
              view.payment == null) {
        return const SizedBox.shrink();
      }
      return TextButton(
        onPressed: _busy ? null : () => _open(view),
        child: Text(
          view.hasPending
              ? view.payment!.statusLabel
              : view.active
              ? '订阅管理'
              : '订阅',
        ),
      );
    },
  );
}

typedef CitizenPaymentPost =
    Future<Map<String, dynamic>> Function(
      String action,
      Map<String, Object?> body,
    );

/// 已签订单只查询原单。产品回执不能用资金回执或客户端声称的成功代替。
final class CitizenPayment {
  CitizenPayment._(this.data, this.quote, this.canPay, this.canWithdraw);
  final Map<String, dynamic> data, quote;
  final bool canPay, canWithdraw;
  String get id => quote['order_id'];
  String get state => data['state'];
  int get amount => fundingFen(quote['amount']).toInt();
  bool get terminal => state != 'pending';
  String get statusLabel => switch (state) {
    'paid' => data['receipt']['settlement'] == 'settled' ? '已到账' : '已记账',
    'authorized' => '已重新授权',
    'cancelled' => '已撤回',
    'failed' => '付款未完成',
    _ => canPay ? '待付款' : '付款确认中',
  };
  static CitizenPayment? read(Object? value) {
    if (value == null) return null;
    if (value is! Map ||
        value['quote'] is! Map<String, dynamic> ||
        value['result'] is! Map<String, dynamic>) {
      throw const FormatException('订单无效');
    }
    final q = value['quote'] as Map<String, dynamic>,
        r = value['result'] as Map<String, dynamic>;
    final state = r['state'],
        receipt = r['receipt'],
        period = q['period'],
        start = q['period_start'],
        end = q['period_end'];
    final amount = fundingFen(q['amount']), fee = fundingFen(q['max_fee']);
    final revision = int.tryParse('${q['revision']}');
    if (!fundingId(q['order_id']) ||
        r['order_id'] != q['order_id'] ||
        !const {
          'pending',
          'paid',
          'authorized',
          'failed',
          'cancelled',
        }.contains(state) ||
        amount <= BigInt.zero ||
        amount > BigInt.from(9007199254740991) ||
        (amount + fee).bitLength > 128 ||
        revision == null ||
        revision <= 0 ||
        q['revision'] != revision.toString() ||
        period is! int ||
        period < 0 ||
        period > 2 ||
        q['timezone'] != 480 ||
        start is! int ||
        end is! int ||
        start < 1 ||
        end <= start ||
        end > 253402300799999 ||
        q['quote_expires_at_ms'] is! int ||
        q['immediate'] is! bool ||
        (q['recipient_offbank_cid'] != null && q['recipient_offbank_cid'] is! String) ||
        ((q['recipient_offbank_cid'] as String?)?.isNotEmpty == true &&
            (q['recipient_kind'] != 'person' || q['recipient_offbank_cid'] == q['offbank_cid'])) ||
        !const {'person', 'institution'}.contains(q['recipient_kind']) ||
        ![
          'recipient_account_id',
          'payer_account_id',
        ].every((k) => q[k] is String && isCitizenAccountId(q[k])) ||
        ![
          'offbank_cid',
          'payer_cid',
          'recipient_cid',
          'project_id',
          'project_name',
        ].every((k) => q[k] is String && q[k].isNotEmpty) ||
        ((state == 'paid' ||
                state == 'authorized' ||
                r['authorization_id'] != null) &&
            !fundingId(r['authorization_id'])) ||
        (state == 'authorized' && q['immediate'] != false) ||
        (state != 'paid' && receipt != null)) {
      throw const FormatException('订阅报价或状态无效');
    }
    if (state == 'paid' &&
        (q['immediate'] != true ||
            receipt is! Map ||
            ![
              'order_id',
              'project_id',
              'project_name',
              'period_start',
              'period_end',
              'amount',
            ].every((k) => receipt[k] == q[k]) ||
            !fundingId(receipt['request_id']) ||
            !fundingId(receipt['receipt_id']) ||
            fundingFen(receipt['fee']) > fee ||
            !const {'pending', 'settled'}.contains(receipt['settlement']))) {
      throw const FormatException('付款回执与原单不符');
    }
    return CitizenPayment._(
      r,
      q,
      state == 'pending' &&
          value['can_pay'] == true &&
          r['authorization_id'] == null,
      state == 'pending' &&
          (value['can_withdraw'] == true || value['can_pay'] == true),
    );
  }

  void match(
    PaymentSource source,
    String project,
    int version,
    int period,
    int price,
  ) {
    if (quote['offbank_cid'] != source.offbank ||
        quote['payer_account_id'] != source.wallet ||
        quote['project_id'] != project ||
        quote['revision'] != version.toString() ||
        quote['period'] != period ||
        amount != price) {
      throw const FormatException('订阅报价与选择不一致');
    }
  }
}

Future<CitizenPayment> readCitizenPayment(
  CitizenPaymentPost post,
  String id,
) async {
  final order = CitizenPayment.read(
    await post('confirmations', {'order_id': id}),
  );
  if (order == null || order.id != id) throw const FormatException('原订单不匹配');
  return order;
}

List<String> citizenPaymentWallets(Object? value) {
  if (value is! List) return const [];
  return [
    for (final item in value)
      if (item is String && isCitizenAccountId(item)) item,
  ];
}

Future<CitizenPayment> continueCitizenPayment({
  required BuildContext context,
  required SquareSession session,
  required List<String> eligibleWallets,
  required CitizenPayment order,
  required bool Function(Map<String, dynamic> quote) acceptsQuote,
  required CitizenPaymentPost post,
}) async {
  if (!order.canPay) return order;
  final q = order.quote, id = order.id, owner = session.userIdentity;
  final sdk = context.read<CitizenSdk>();
  if (q['payer_cid'] != owner.cidNumber ||
      sdk.network?.genesisHash != owner.genesisHash ||
      q['quote_expires_at_ms'] <= DateTime.now().millisecondsSinceEpoch ||
      !eligibleWallets.contains(q['payer_account_id']) ||
      !acceptsQuote(q)) {
    throw const FormatException('报价已失效或身份不符');
  }
  final checkout = context.read<MandateCheckout>();
  await session.validateCurrent();
  final accounts = (await sdk.getWalletState().result).accounts
      .where((w) => w.accountId == q['payer_account_id'])
      .toList();
  if (!context.mounted) return order;
  void checkTime() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now >= q['quote_expires_at_ms'] ||
        (!q['immediate'] && now >= q['period_start'])) {
      throw const FormatException('报价已失效，请重新办理');
    }
  }
  checkTime();
  if (accounts.length != 1 ||
      !RegExp(r'^[A-Za-z0-9._:-]{1,128}$').hasMatch(q['project_id'])) {
    throw const FormatException('订阅条款或付款钱包无效');
  }
  final cycle = BillingPeriod.values[q['period'] as int].label;
  final date = DateTime.fromMillisecondsSinceEpoch(
    q['period_start'] as int, isUtc: true,
  ).add(const Duration(hours: 8)).toIso8601String().substring(0, 16).replaceFirst('T', ' ');
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('确认订阅'),
      scrollable: true,
      content: Text(
        "${q['project_name']} · ${formatFen(fundingFen(q['amount']))} 元 / $cycle\n"
        "收费版本 ${q['revision']} · ${q['project_id']}\n"
        "${q['immediate'] ? '立即支付首笔' : '首笔到期扣款'} · $date UTC+08:00\n"
        "自动续订按授权期限和累计上限执行，可随时取消",
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('下一步')),
      ],
    ),
  );
  if (!context.mounted || accepted != true) return order;
  checkTime();
  final terms = FundingTerms(
    wallet: accounts.single,
    offbank: q['offbank_cid'],
    payerCid: owner.cidNumber,
    recipientCid: q['recipient_cid'],
    recipientKind: q['recipient_kind'],
    recipient: q['recipient_account_id'],
    amount: fundingFen(q['amount']),
    maxFee: fundingFen(q['max_fee']),
    immediate: q['immediate'],
    recipientOffbank: q['recipient_offbank_cid'],
    firstChargeAt: q['period_start'],
  );
  final proof = await checkout(context, terms, (auth, payload, digest) async {
    checkTime();
    await session.validateCurrent();
    final prepared = await post('payment-context', {
      'order_id': id,
      'authorization_id': auth,
      'payload': payload,
    });
    if (prepared['order_id'] != id ||
        prepared['digest'] != digest ||
        !fundingId(digest)) {
      throw const FormatException('签前核对失败');
    }
    checkTime();
  });
  if (proof == null) {
    await session.validateCurrent();
    return readCitizenPayment(post, id);
  }
  if (!context.mounted) return order;
  await session.validateCurrent();
  if (proof.offbank != q['offbank_cid'] ||
      proof.wallet != q['payer_account_id'] ||
      DateTime.now().millisecondsSinceEpoch >= q['quote_expires_at_ms']) {
    throw const FormatException('签约条件已变化');
  }
  CitizenPayment result;
  try {
    final reply = await post('authorizations', {
      'order_id': id,
      'signature': proof.signature,
    });
    result = CitizenPayment.read({'quote': q, 'result': reply['result']})!;
  } on Exception {
    await session.validateCurrent();
    result = await readCitizenPayment(post, id);
  }
  if (!mapEquals(result.quote, q) ||
      result.data['authorization_id'] != proof.authorizationId) {
    throw const FormatException('签约结果与原单不符');
  }
  return result;
}

/// 先停止产品派单。银行撤销只由钱包直送，拒签也不会恢复续费。
Future<void> stopSubscription(
  BuildContext context,
  SquareSession session,
  Map<String, dynamic>? subscription,
  String name,
  Future<void> Function(String) stop,
) async {
  final id = subscription?['authorization_id'];
  if (!fundingId(id) || subscription?['renew'] != true) {
    throw const FormatException('缺少有效授权');
  }
  await session.validateCurrent();
  await stop(id as String);
  if (!context.mounted) return;
  try {
    final offbank = subscription?['offbank_cid'],
        wallet = subscription?['payer_account_id'],
        until = subscription?['paid_until'];
    if (offbank is! String ||
        offbank.isEmpty ||
        wallet is! String ||
        !isCitizenAccountId(wallet) ||
        until is! int) {
      throw const FormatException();
    }
    await session.validateCurrent();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('$name 已停续费，已付权益至 ${DateTime.fromMillisecondsSinceEpoch(until).toLocal()}'),
    ));
    final result = await context.read<CancelMandate>()(
      context,
      offbank,
      wallet,
      id,
      '',
    );
    if (result != null) return;
  } on Exception {
    // 停派已生效。用户可在零钱包授权列表继续办理。
  }
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已停续费，撤销待确认')));
  }
}

void checkStopped(Map<String, dynamic> reply, String id) {
  final state = reply['subscription'];
  if (!fundingId(id) ||
      state is! Map ||
      state['authorization_id'] != id ||
      state['renew'] != false) {
    throw const FormatException('停续费结果未核实');
  }
}
