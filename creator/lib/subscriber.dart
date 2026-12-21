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
                if (payment?.canPay == true)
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
          order = await _service.begin(
            session,
            owner,
            view.plan,
            action.tier!,
            action.period!,
          );
        case 'pay':
          order = payment;
        case 'withdraw':
          await _service.withdraw(session, owner, payment!.id);
        case 'cancel':
          await _service.cancel(session, owner);
      }
      if (!mounted || generation != _generation) return;
      if (order?.canPay == true) {
        final paid = await continueCitizenPayment(
          context: context,
          session: session,
          eligibleWallets: view.wallets,
          order: order!,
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
