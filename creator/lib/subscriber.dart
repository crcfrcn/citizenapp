part of 'creator.dart';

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
    if (session == null) return;
    final owner = widget.creator;
    final generation = _generation;
    final period =
        await showModalBottomSheet<
          ({CreatorTier? tier, BillingPeriod? period})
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
                if (view.pending != null)
                  ListTile(
                    title: const Text('待办理 · 撤销申请'),
                    onTap: () =>
                        Navigator.pop(context, (tier: null, period: null)),
                  ),
                if (view.pending == null && view.subscription?['renew'] == true)
                  ListTile(
                    title: const Text('取消续订'),
                    onTap: () =>
                        Navigator.pop(context, (tier: null, period: null)),
                  ),
                if (view.pending == null)
                  for (final tier in view.plan.tiers)
                    for (final entry in tier.prices.entries)
                      ListTile(
                        title: Text('${tier.name} · ${entry.key.label}'),
                        subtitle: Text(
                          '${formatFen(BigInt.from(entry.value))} 元',
                        ),
                        onTap: () => Navigator.pop(context, (
                          tier: tier,
                          period: entry.key,
                        )),
                      ),
              ],
            ),
          ),
        );
    if (!mounted || generation != _generation || period == null) return;
    try {
      if (period.tier case final tier?) {
        await _service.begin(session, owner, view.plan, tier, period.period!);
      } else {
        await _service.cancel(session, owner);
      }
      if (mounted && generation == _generation) _refresh();
    } on Object catch (error) {
      if (!mounted || generation != _generation) return;
      final message = switch (error) {
        SquareApiException(errorCode: 'payment_revocation_required') =>
          '后续扣款授权待撤销，原已付权益保留',
        _ => '创作者订阅操作未完成，请重试',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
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
              view.pending == null) {
        return const SizedBox.shrink();
      }
      return TextButton(
        onPressed: () => _open(view),
        child: Text(
          view.pending != null
              ? '待办理'
              : view.active
              ? '订阅管理'
              : '订阅',
        ),
      );
    },
  );
}
