part of 'creator.dart';

class CreatorPage extends StatefulWidget {
  const CreatorPage({super.key, this.service});
  final CreatorService? service;

  @override
  State<CreatorPage> createState() => _CreatorPageState();
}

class _CreatorPageState extends State<CreatorPage> {
  late final CreatorService _service = widget.service ?? CreatorService();
  ValueListenable<int>? _revision;
  Future<CreatorPageData>? _result;
  SquareSession? _session;
  int _generation = 0;
  bool _saving = false;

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
      _result = _load(++_generation);
    });
  }

  Future<CreatorPageData> _load(int generation) async {
    final session = await CreatorHost.current?.session(context);
    if (session == null) throw const FormatException('请先登录公民服务');
    final result = await _service.load(session);
    if (mounted && generation == _generation) _session = session;
    return result;
  }

  Future<void> _edit(CreatorPlan plan, CreatorTier? existing) async {
    final session = _session;
    if (session == null || _saving) return;
    final generation = _generation;
    final edit = await showDialog<_TierEdit>(
      context: context,
      builder: (_) => _TierEditor(tier: existing),
    );
    if (!mounted || generation != _generation || edit == null) return;
    final replacement = edit.tier;
    final tiers = [
      for (final tier in plan.tiers)
        if (tier.id != existing?.id)
          tier
        else if (replacement != null)
          replacement,
      if (existing == null && replacement != null) replacement,
    ];
    setState(() => _saving = true);
    try {
      await _service.save(
        session,
        CreatorPlan(version: plan.version, tiers: tiers),
      );
      if (mounted && generation == _generation) _refresh();
    } on Object {
      if (mounted && generation == _generation) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('保存创作者档位失败，请刷新后重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('创作者')),
    body: FutureBuilder<CreatorPageData>(
      future: _result,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final data = snapshot.data;
        if (data == null) {
          return Center(
            child: TextButton(
              onPressed: _refresh,
              child: const Text('创作者信息暂不可用，重试'),
            ),
          );
        }
        final plan = data.plan;
        return RefreshIndicator(
          onRefresh: () async {
            _refresh();
            try {
              await _result;
            } on Object {
              /* 页面展示读取失败。 */
            }
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              ListTile(
                title: const Text('有效订阅者'),
                trailing: Text('${data.activeCount}'),
              ),
              for (final tier in plan.tiers)
                ListTile(
                  title: Text(tier.name),
                  subtitle: Text(
                    tier.prices.entries
                        .map(
                          (e) =>
                              '${formatFen(BigInt.from(e.value))} 元／${e.key.label}',
                        )
                        .join(' · '),
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: _saving ? null : () => _edit(plan, tier),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: const Text('新增会员档位'),
                onTap: _saving || plan.tiers.length >= 10
                    ? null
                    : () => _edit(plan, null),
              ),
            ],
          ),
        );
      },
    ),
  );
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
          final int price => formatFen(BigInt.from(price), group: false),
          _ => '',
        },
      ),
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

  void _save() {
    final name = _name.text.trim();
    final prices = <BillingPeriod, int>{};
    for (final entry in _prices.entries) {
      final input = entry.value.text.trim();
      if (input.isEmpty) continue;
      final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(input);
      final price = match == null
          ? null
          : BigInt.parse(match[1]!) * BigInt.from(100) +
                BigInt.parse((match[2] ?? '').padRight(2, '0'));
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
    Navigator.pop(
      context,
      _TierEdit(
        CreatorTier(widget.tier?.id ?? _creatorRequestId(), name, prices),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.tier == null ? '新增会员档位' : '编辑会员档位'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            maxLength: 20,
            decoration: const InputDecoration(labelText: '档位名称'),
          ),
          for (final entry in _prices.entries)
            TextField(
              controller: entry.value,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: '${entry.key.label}价（元，留空表示关闭）',
              ),
            ),
          if (_error case final error?) Text(error),
        ],
      ),
    ),
    actions: [
      if (widget.tier != null)
        TextButton(
          onPressed: () async {
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text('删除档位？'),
                content: const Text('已有订阅者的权益持续到已付期限。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('删除'),
                  ),
                ],
              ),
            );
            if (confirmed == true && context.mounted)
              Navigator.pop(context, const _TierEdit(null));
          },
          child: const Text('删除档位'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('保存')),
    ],
  );
}
