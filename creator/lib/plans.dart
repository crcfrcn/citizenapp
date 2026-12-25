part of 'creator.dart';

class CreatorPage extends StatefulWidget {
  const CreatorPage({
    super.key,
    this.service,
    this.onSubscribe,
    this.loadMemberLevel,
    this.membershipBadge,
    this.loadPayAccount,
  });
  final Future<void> Function()? onSubscribe;
  final Future<String?> Function(SquareSession session)? loadMemberLevel;
  final Widget Function(BuildContext, String level, String cidNumber)?
  membershipBadge;
  final CreatorService? service;
  final CreatorPayAccountLoader? loadPayAccount;

  @override
  State<CreatorPage> createState() => _CreatorPageState();
}

class _CreatorPageState extends State<CreatorPage> {
  late final CreatorService _service = widget.service ?? CreatorService();
  ValueListenable<int>? _revision;
  Future<void>? _result;
  SquareSession? _session;
  CreatorPlan? _plan;
  _CreatorSubscribers? _subscribers;
  CreatorRevenue? _revenue;
  int _generation = 0;
  bool _saving = false;
  bool _planFailed = false;
  bool _membershipResolved = false;
  String? _memberLevel;
  String? _memberCid;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_result != null) return;
    _revision = CreatorHost.current?.revision(context)?..addListener(_refresh);
    _result = _load(++_generation);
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
      _plan = null;
      _subscribers = null;
      _revenue = null;
      _planFailed = false;
      _membershipResolved = false;
      _memberLevel = null;
      _memberCid = null;
      _result = _load(++_generation);
    });
  }

  Future<void> _load(int generation) async {
    try {
      final session = await CreatorHost.current?.session(context);
      if (session == null || !mounted || generation != _generation) return;
      _session = session;
      if (widget.loadMemberLevel != null) {
        unawaited(_loadMembership(session, generation));
      }
      await Future.wait([
        _read(
          _service.loadPlan(session),
          generation,
          (plan) => _plan = plan,
          onError: () => _planFailed = true,
        ),
        _read(
          _service._loadSubscribers(session),
          generation,
          (page) => _subscribers = page,
        ),
        _read(
          _service.loadRevenue(session),
          generation,
          (revenue) => _revenue = revenue,
        ),
      ]);
    } on Object {
      // 会话不可用时仍保留页面。
    }
  }

  Future<void> _read<T>(
    Future<T> request,
    int generation,
    ValueChanged<T> apply, {
    VoidCallback? onError,
  }) async {
    try {
      final value = await request;
      if (mounted && generation == _generation) setState(() => apply(value));
    } on Object {
      if (onError != null && mounted && generation == _generation) {
        setState(onError);
      }
    }
  }

  Future<void> _loadMembership(SquareSession session, int generation) async {
    try {
      final level = await widget.loadMemberLevel!(session);
      if (!mounted || generation != _generation) return;
      setState(() {
        _membershipResolved = true;
        _memberLevel = level;
        _memberCid = session.cidNumber;
      });
    } on Object {
      // 档位与人数独立加载。
    }
  }

  Future<void> _openMembership() async {
    await widget.onSubscribe?.call();
    if (mounted) _refresh();
  }

  void _openSubscribers() {
    final session = _session;
    final page = _subscribers;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _MyCreatorSubscribersPage(
          service: _service,
          session: session,
          firstPage: page,
        ),
      ),
    );
  }

  void _openPay() {
    final session = _session;
    final overview = _revenue;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _CreatorPayPage(
          service: _service,
          initialSession: session,
          initialAccount: session == null || overview == null
              ? null
              : (
                  accountId: overview.accountId,
                  chainId: session.userIdentity.chainId,
                  genesisHash: overview.genesisHash,
                ),
          loadAccount: widget.loadPayAccount,
        ),
      ),
    );
  }

  Future<void> _edit(CreatorPlan plan, CreatorTier? existing) async {
    final session = _session;
    if (session == null || _saving) return;
    final generation = _generation;
    final edit = await showModalBottomSheet<_TierEdit>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TierEditor(tier: existing),
    );
    if (!mounted || generation != _generation || edit == null) return;
    final replacement = edit.tier;
    final tiers = [
      for (final tier in plan.tiers)
        if (tier.id != existing?.id) tier else ?replacement,
      if (existing == null && replacement != null) replacement,
    ];
    setState(() => _saving = true);
    try {
      await _service.save(
        session,
        CreatorPlan(version: plan.version, tiers: tiers),
      );
      if (mounted && generation == _generation) _refresh();
    } on Object catch (error) {
      if (mounted && generation == _generation) {
        final pending =
            error is SquareApiException &&
            error.errorCode == 'creator_price_pending';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(
          pending ? '续费已暂停，新价格将在核清在途付款后发布' : '保存创作者档位失败，请刷新后重试',
        )));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(Language.of(context).uiCreator930),
      actions: [
        if ((_memberLevel, _memberCid) case (
          final level?,
          final cid?,
        ) when widget.membershipBadge != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(child: widget.membershipBadge!(context, level, cid)),
          )
        else
          TextButton(
            key: const ValueKey('creator-subscribe'),
            style: TextButton.styleFrom(foregroundColor: AppTheme.success),
            onPressed: _membershipResolved && widget.onSubscribe != null
                ? _openMembership
                : null,
            child: Text(Language.of(context).uiSubscribe),
          ),
      ],
    ),
    body: _activeView(),
  );

  Widget _activeView() {
    final plan = _plan;
    final canManage = _session != null && !_saving;
    final tiers = plan?.tiers ?? const <CreatorTier>[];
    final onCreate = canManage && plan != null ? () => _edit(plan, null) : null;
    return RefreshIndicator(
      onRefresh: () async {
        _refresh();
        await _result;
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          _CreatorOverviewCard(
            subscriberCount: _subscribers?.activeCount,
            monthIncome: _revenue?.monthIncomeFen,
            membershipActive: _memberLevel != null,
            onSubscribers: _openSubscribers,
            onRevenue: _openPay,
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          if (tiers.isEmpty)
            _emptyTiers(resolved: plan != null, onCreate: onCreate)
          else ...[
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(2),
              ),
              child: Row(
                children: [
                  Text(
                    Language.of(context).uiMyMemberProfile,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(14),
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${tiers.length} / 10',
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            for (final tier in tiers) ...[
              _CreatorTierCard(
                tier: tier,
                onEdit: canManage ? () => _edit(plan!, tier) : null,
              ),
              SizedBox(height: AppLayout.scaledValue(12)),
            ],
            _addTierButton(tiers.length >= 10, onCreate: onCreate),
          ],
          SizedBox(height: AppLayout.scaledValue(14)),
          Center(
            child: Text(
              '价格以公民币结算 · 订阅款进入公民付收款账户',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(11),
                color: AppTheme.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyTiers({
    required bool resolved,
    required VoidCallback? onCreate,
  }) {
    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(16),
        vertical: AppLayout.scaledValue(24),
      ),
      child: Column(
        children: [
          Container(
            width: AppLayout.scaledValue(52),
            height: AppLayout.scaledValue(52),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppTheme.primary.withAlpha(24),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            ),
            child: Icon(
              Icons.storefront_outlined,
              size: AppLayout.scaledValue(26),
              color: AppTheme.primary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(12)),
          Text(
            resolved
                ? Language.of(context).noMembershipTiersYet
                : Language.of(context).membershipTiers,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(15),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(6)),
          Text(
            resolved
                ? Language.of(context).createYourFirstMembership
                : Language.of(context).createAndManageYour,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              height: 1.5,
              color: AppTheme.textSecondary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          FilledButton.icon(
            onPressed: onCreate,
            icon: Icon(Icons.add, size: AppLayout.scaledValue(19)),
            label: Text(Language.of(context).uiCreateMembershipProfile),
          ),
          if (_planFailed) ...[
            const Text('会员档加载失败'),
            TextButton(
              onPressed: _refresh,
              child: Text(Language.of(context).retry),
            ),
          ],
        ],
      ),
    );
  }

  Widget _addTierButton(bool atMax, {required VoidCallback? onCreate}) {
    final enabled = onCreate != null;
    return InkWell(
      onTap: atMax ? null : onCreate,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: Container(
        padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(12)),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          border: Border.all(
            color: !enabled || atMax ? AppTheme.border : AppTheme.primary,
            width: 1.5,
            style: BorderStyle.solid,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add,
              size: AppLayout.scaledValue(18),
              color: !enabled || atMax
                  ? AppTheme.textTertiary
                  : AppTheme.primary,
            ),
            SizedBox(width: AppLayout.scaledValue(6)),
            Text(
              atMax
                  ? Language.of(context).youHaveReachedThe('10')
                  : Language.of(context).addAMembershipTier,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                fontWeight: FontWeight.w600,
                color: !enabled || atMax
                    ? AppTheme.textTertiary
                    : AppTheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CreatorOverviewCard extends StatelessWidget {
  const _CreatorOverviewCard({
    required this.subscriberCount,
    required this.monthIncome,
    required this.onSubscribers,
    required this.onRevenue,
    this.membershipActive = false,
  });

  final int? subscriberCount;
  final BigInt? monthIncome;
  final VoidCallback onSubscribers;
  final VoidCallback onRevenue;
  final bool membershipActive;

  @override
  Widget build(BuildContext context) {
    final amount = monthIncome;
    return Container(
      decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
      padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: AppLayout.scaled(context, 26),
                height: AppLayout.scaled(context, 26),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(24),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Icon(
                  Icons.storefront_outlined,
                  size: AppLayout.scaled(context, 16),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 8)),
              Text(
                Language.of(context).uiMyCreatorMembership,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              const Spacer(),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 8),
                  vertical: AppLayout.scaled(context, 2),
                ),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(24),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(20),
                  ),
                ),
                child: Text(
                  membershipActive
                      ? Language.of(context).active
                      : Language.of(context).uiCreator930,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 11),
                    color: AppTheme.primary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          Row(
            children: [
              Expanded(
                child: _stat(
                  '订阅人数',
                  subscriberCount?.toString() ?? '--',
                  AppTheme.primary,
                  onTap: onSubscribers,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 12)),
              Expanded(
                child: _stat(
                  '本月收益',
                  amount == null ? '--' : formatFen(amount, trimZeros: true),
                  AppTheme.gold,
                  onTap: onRevenue,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(
    String label,
    String value,
    Color valueColor, {
    VoidCallback? onTap,
  }) {
    final radius = BorderRadius.circular(AppTheme.radiusMd);
    return Material(
      color: AppTheme.surfaceMuted,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaledValue(12),
            vertical: AppLayout.scaledValue(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(12),
                  color: AppTheme.textSecondary,
                ),
              ),
              SizedBox(height: AppLayout.scaledValue(2)),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          value,
                          style: TextStyle(
                            fontSize: AppLayout.scaledValue(24),
                            fontWeight: FontWeight.w700,
                            color: valueColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: AppLayout.scaledValue(4)),
                  Icon(
                    Icons.chevron_right,
                    size: AppLayout.scaledValue(20),
                    color: AppTheme.textTertiary,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 展示创作者单个档位、各周期开关和价格及编辑入口。 / Display the creator's single gear, each cycle switch and price and editing entrance.

/// 单个会员档卡：档名 + 月/季/年价格 pill（未开启周期灰显「未设」）+ 编辑入口。 / Single member file card: file name + monthly/quarterly/annual price pill (unopened cycle gray display "not set") + editing entrance.
class _CreatorTierCard extends StatelessWidget {
  const _CreatorTierCard({required this.tier, required this.onEdit});

  final CreatorTier tier;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: AppTheme.cardDecoration(),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 14),
        vertical: AppLayout.scaled(context, 13),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tier.name.isEmpty
                      ? Language.of(context).unnamedTier
                      : tier.name,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 15),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              InkWell(
                onTap: onEdit,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                child: Padding(
                  padding: EdgeInsets.all(AppLayout.scaledValue(4)),
                  child: Icon(
                    Icons.edit_outlined,
                    size: AppLayout.scaled(context, 18),
                    color: onEdit == null
                        ? AppTheme.textTertiary
                        : AppTheme.primary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 10)),
          Wrap(
            spacing: AppLayout.scaled(context, 8),
            runSpacing: AppLayout.scaled(context, 8),
            children: BillingPeriod.values.map(_pricePill).toList(),
          ),
        ],
      ),
    );
  }

  Widget _pricePill(BillingPeriod period) {
    final fen = tier.prices[period];
    final has = fen != null;
    final short = switch (period) {
      BillingPeriod.monthly => '月',
      BillingPeriod.quarterly => '季',
      BillingPeriod.yearly => '年',
    };
    final label = has
        ? '$short ${formatFen(BigInt.from(fen), group: true, trimZeros: true)} 元'
        : '$short 未设';
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(10),
        vertical: AppLayout.scaledValue(4),
      ),
      decoration: BoxDecoration(
        color: has ? AppTheme.primary.withAlpha(20) : AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(12),
          color: has ? AppTheme.primary : AppTheme.textTertiary,
        ),
      ),
    );
  }
}

class _TierEdit {
  const _TierEdit(this.tier);
  final CreatorTier? tier;
}

class _TierEditor extends StatefulWidget {
  const _TierEditor({this.tier});
  final CreatorTier? tier;

  @override
  State<_TierEditor> createState() => _TierEditorState();
}

class _TierEditorState extends State<_TierEditor> {
  late final _name = TextEditingController(text: widget.tier?.name);
  late final _prices = {
    for (final period in BillingPeriod.values)
      period: TextEditingController(
        text: switch (widget.tier?.prices[period]) {
          final int price => formatFen(
            BigInt.from(price),
            group: true,
            trimZeros: true,
          ),
          _ => '',
        },
      ),
  };
  late final _enabled = {
    for (final period in BillingPeriod.values)
      period: widget.tier?.prices.containsKey(period) == true,
  };
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    for (final controller in _prices.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final prices = <BillingPeriod, int>{};
    for (final entry in _prices.entries) {
      if (_enabled[entry.key] != true) continue;
      final price = parseFen(entry.value.text.trim());
      if (price == null ||
          price <= BigInt.zero ||
          price > BigInt.from(9007199254740991)) {
        setState(() => _error = '请填写有效金额，最多两位小数');
        return;
      }
      prices[entry.key] = price.toInt();
    }
    if (name.isEmpty || name.runes.length > 20 || prices.isEmpty) {
      setState(() => _error = '请填写档位名称及至少一个周期的价格');
      return;
    }
    if (widget.tier != null && !mapEquals(widget.tier!.prices, prices)) {
      final approved = await showDialog<bool>(context: context, builder: (dialog) =>
        AlertDialog(title: const Text('确认修改收费'), content: const Text('受影响的订阅需重新授权，已付权益保留至到期。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认修改')),
          ]));
      if (!mounted || approved != true) return;
    }
    Navigator.pop(
      context,
      _TierEdit(
        CreatorTier(widget.tier?.id ?? _creatorRequestId(), name, prices),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: AppLayout.scaled(context, 38),
                    height: AppLayout.scaled(context, 4),
                    decoration: BoxDecoration(
                      color: AppTheme.border,
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(4),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 14)),
                Text(
                  widget.tier == null
                      ? Language.of(context).addAMembershipTier
                      : Language.of(context).editMembershipTier,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 16),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 14)),
                Text(
                  Language.of(context).uiMemberFileName,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    color: AppTheme.textSecondary,
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 6)),
                TextField(
                  controller: _name,
                  maxLength: 20,
                  decoration: InputDecoration(
                    hintText: Language.of(context).uiLikeAHardcoreFan,
                    counterText: '',
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 14)),
                Row(
                  children: [
                    Text(
                      Language.of(context).uiSubscriptionPeriodAndPrice,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: AppTheme.textSecondary,
                      ),
                    ),
                    Text(
                      Language.of(context).uiOnlyPartOfThe,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: AppLayout.scaled(context, 8)),
                for (final period in BillingPeriod.values) _periodRow(period),
                if (_error case final error?) Text(error),
                SizedBox(height: AppLayout.scaled(context, 18)),
                FilledButton(
                  onPressed: _save,
                  child: Text(
                    MaterialLocalizations.of(context).saveButtonLabel,
                  ),
                ),
                if (widget.tier != null) ...[
                  SizedBox(height: AppLayout.scaled(context, 6)),
                  Center(
                    child: TextButton(
                      onPressed: _confirmDelete,
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.danger,
                      ),
                      child: Text(Language.of(context).uiDeleteThisFile),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _periodRow(BillingPeriod period) {
    final enabled = _enabled[period] ?? false;
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaledValue(10)),
      child: Row(
        children: [
          Switch(
            value: enabled,
            onChanged: (value) => setState(() => _enabled[period] = value),
          ),
          SizedBox(width: AppLayout.scaledValue(4)),
          SizedBox(
            width: AppLayout.scaledValue(34),
            child: Text(
              "每${period.label}",
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(8)),
          Expanded(
            child: TextField(
              controller: _prices[period],
              enabled: enabled,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                const ThousandSeparatorFormatter(),
              ],
              decoration: InputDecoration(
                suffixText: Language.of(context).uiYuan547,
                hintText: '0.00',
                isDense: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiDeleteThisFile),
        content: Text(Language.of(dialogContext).uiUsersWhoHaveSubscribed),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(
              MaterialLocalizations.of(dialogContext).deleteButtonTooltip,
            ),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.pop(context, const _TierEdit(null));
    }
  }
}
