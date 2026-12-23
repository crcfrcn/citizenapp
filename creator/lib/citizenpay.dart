part of 'creator.dart';

class _CreatorPayPage extends StatefulWidget {
  const _CreatorPayPage({
    required this.service,
    required this.initialSession,
    required this.initialAccount,
    required this.loadAccount,
  });

  final CreatorService service;
  final SquareSession? initialSession;
  final CreatorPayAccount? initialAccount;
  final CreatorPayAccountLoader? loadAccount;

  @override
  State<_CreatorPayPage> createState() => _CreatorPayPageState();
}

class _CreatorPayPageState extends State<_CreatorPayPage> {
  final _rows = <String, _CreatorRevenueTransaction>{};
  ValueListenable<int>? _revision;
  SquareSession? _session;
  CreatorPayAccount? _account;
  String? _address;
  BigInt? _balance;
  String? _cursor;
  int _generation = 0;
  bool _loading = false;
  bool _resolved = false;
  bool? _failedMore;
  bool _balanceFailed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_generation != 0) return;
    _revision = widget.service._host.revision(context)?..addListener(_reset);
    unawaited(_load(initial: true));
  }

  @override
  void dispose() {
    _revision?.removeListener(_reset);
    super.dispose();
  }

  void _reset() {
    setState(() {
      _generation++;
      _session = null;
      _account = null;
      _address = null;
      _balance = null;
      _cursor = null;
      _rows.clear();
      _loading = false;
      _resolved = false;
      _failedMore = null;
      _balanceFailed = false;
    });
    unawaited(_load());
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _load({bool initial = false, bool more = false}) async {
    final cursor = more ? _cursor : null;
    if (_loading || more && cursor == null) return;
    final generation = more ? _generation : ++_generation;
    setState(() {
      _loading = true;
      _failedMore = null;
    });
    try {
      final session = more
          ? _session
          : (initial ? widget.initialSession : null) ??
                await widget.service._host.session(context);
      if (!_current(generation)) return;
      if (session == null) throw StateError('当前公民身份尚未就绪');
      await session.validateCurrent();
      if (!_current(generation)) return;
      final known = more ? null : (initial ? widget.initialAccount : _account);
      if (known != null &&
          known.chainId == session.userIdentity.chainId &&
          known.genesisHash == session.userIdentity.genesisHash) {
        unawaited(_loadBalance(session, known, generation));
      }
      final page = await widget.service._loadRevenueTransactions(
        session,
        cursor: cursor,
      );
      await session.validateCurrent();
      if (!_current(generation)) return;
      if (more && page.account != _account) {
        throw const FormatException('收款账户已变化');
      }
      setState(() {
        _session = session;
        if (!more) _rows.clear();
        for (final row in page.transactions) {
          _rows[row.id] = row;
        }
        _cursor = page.nextCursor;
        _resolved = true;
      });
      if (!more && page.account != known) {
        unawaited(_loadBalance(session, page.account, generation));
      }
    } on Object {
      if (_current(generation)) setState(() => _failedMore = more);
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  Future<void> _loadBalance(
    SquareSession session,
    CreatorPayAccount account,
    int generation,
  ) async {
    setState(() {
      if (_account != account) {
        _address = null;
        _balance = null;
      }
      _account = account;
      _balanceFailed = false;
    });
    try {
      final load = widget.loadAccount;
      if (load == null) throw StateError('公民付账户读取未连接');
      final result = load(account);
      setState(() => _address = result.address);
      final balance = await result.balance;
      await session.validateCurrent();
      if (_current(generation) && _account == account) {
        setState(() => _balance = balance);
      }
    } on Object {
      if (_current(generation) && _account == account) {
        setState(() => _balanceFailed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = MaterialLocalizations.of(context);
    final balance = _balance;
    return Scaffold(
      appBar: AppBar(title: const Text('公民付')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('账户余额'),
                    Text(
                      balance == null
                          ? '—'
                          : '${formatFen(balance, trimZeros: true)} 公民币',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    if (_balanceFailed) const Text('余额暂时无法读取'),
                    const SizedBox(height: 12),
                    const Text('公民付账户地址'),
                    SelectableText(_address ?? '—'),
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
              child: Text('订阅收款记录'),
            ),
            if (_loading) const LinearProgressIndicator(),
            if (_resolved && _rows.isEmpty && _failedMore == null)
              const Text('暂无订阅收款'),
            for (final row in _rows.values)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('+${formatFen(row.amount, trimZeros: true)} 公民币'),
                      Text(
                        '${locale.formatShortDate(row.paidAt)} '
                        '${locale.formatTimeOfDay(TimeOfDay.fromDateTime(row.paidAt))}',
                      ),
                      Text(row.settlement == 'settled' ? '已到账' : '已记账 · 待结算'),
                      SelectableText(row.hash ?? row.id,
                        semanticsLabel: row.hash == null ? '回执编号 ${row.id}' : '交易哈希 ${row.hash}'),
                    ],
                  ),
                ),
              ),
            if (_failedMore case final retryMore?) ...[
              const Text('订阅收款记录加载失败'),
              TextButton(
                onPressed: () => _load(more: retryMore),
                child: Text(Language.of(context).retry),
              ),
            ] else if (_cursor != null)
              TextButton(
                onPressed: _loading ? null : () => _load(more: true),
                child: Text(Language.of(context).loadMore),
              ),
          ],
        ),
      ),
    );
  }
}
