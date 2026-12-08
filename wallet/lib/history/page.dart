// 交易记录列表页面。 / Transaction record list page.

import 'package:citizen_system/sdk.dart';
import 'package:citizen_topup/page.dart';
import 'package:citizen_topup/store.dart';

import 'item.dart'
    show
        businessTypeLabel,
        formatMillisFull,
        hasVerifiedDelta,
        recordDeltaLabel,
        sourceLabel,
        statusColor,
        statusLabel,
        LocalTxRecordTile,
        WalletTransactionStatusBadge;

import 'package:citizen_storage/user.dart' as wallet_store show Entry;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter/services.dart';
import 'package:citizen_wallet/history/store.dart'
    show
        LocalTxAccountChangeSubscription,
        LocalTxStore,
        WalletTransferReference;
import 'package:citizen_wallet/history/service.dart'
    show TxAutoRefreshMixin, requestWalletRefresh;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 按账户分页展示本机流水和详情，合并变更并隔离迟到查询。 / Display the local flow and details by account paging, merge changes and isolate late inquiries.

class TransactionHistoryPage extends StatefulWidget {
  const TransactionHistoryPage({
    super.key,
    required this.accountAddress,
    required this.accountId,
    this.queryRecords = LocalTxStore.queryByAccountId,
  });

  final Future<List<wallet_store.Entry>> Function(
    String accountId, {
    required int limit,
    required int offset,
  })
  queryRecords;
  final String accountAddress;
  final String accountId;

  @override
  State<TransactionHistoryPage> createState() => _TransactionHistoryPageState();
}

class _TransactionHistoryPageState extends State<TransactionHistoryPage>
    with TxAutoRefreshMixin<TransactionHistoryPage> {
  static const int _pageSize = 20;
  final ScrollController _scrollController = ScrollController();

  List<wallet_store.Entry> _records = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _error;
  int _scope = 0;
  Future<void>? _readFlight;
  bool _refreshRequested = false;
  List<TopupChange>? _readChanges;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadFirstPage();
    startTxAutoRefresh(widget.accountId);
  }

  @override
  void didUpdateWidget(covariant TransactionHistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId == widget.accountId &&
        oldWidget.queryRecords == widget.queryRecords) {
      return;
    }
    _scope++;
    _readFlight = null;
    _readChanges = null;
    _refreshRequested = false;
    _records = [];
    _loadingMore = false;
    _hasMore = false;
    startTxAutoRefresh(widget.accountId);
    unawaited(_loadFirstPage());
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  @override
  void dispose() {
    _scope++;
    _readChanges = null;
    unawaited(
      stopTxAutoRefresh().catchError((Object error, StackTrace stackTrace) {
        AppLog.d('[Wallet] 交易历史 watcher 停止失败: $error\n$stackTrace');
      }),
    );
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadNextPage();
    }
  }

  Future<void> _loadFirstPage() => _readRecords(firstPage: true);

  Future<void> _loadNextPage() {
    if (_loading ||
        _loadingMore ||
        !_hasMore ||
        _records.isEmpty ||
        _readFlight != null) {
      return Future<void>.value();
    }
    return _readRecords(append: true);
  }

  /// 同一账户串行读取本机窗口；读取期间的多次库变更合并为一次后续刷新。 / The same account serially reads the local window; multiple library changes during the reading period are combined into a subsequent refresh.
  /// 新账户不等待旧账户的 Future，充值完整回执叠加到查询结果，不另行取回订单。 / The new account does not wait for the Future of the old account. The complete recharge receipt is superimposed on the query result, and the order is not retrieved separately.
  Future<void> _readRecords({bool firstPage = false, bool append = false}) {
    final active = _readFlight;
    if (active != null) {
      _refreshRequested = true;
      return active;
    }
    final scope = _scope, account = widget.accountId;
    bool current() => mounted && scope == _scope && account == widget.accountId;
    final changes = <TopupChange>[];
    _readChanges = changes;
    setState(() {
      if (firstPage) _loading = true;
      if (append) _loadingMore = true;
      _error = null;
    });
    Future<void> read() async {
      do {
        _refreshRequested = false;
        changes.clear();
        final prefix = append
            ? List<wallet_store.Entry>.of(_records)
            : <wallet_store.Entry>[];
        final limit = firstPage || append || _records.length < _pageSize
            ? _pageSize
            : _records.length;
        try {
          final page = await widget.queryRecords(
            account,
            limit: limit,
            offset: prefix.length,
          );
          if (!current()) return;
          var rows = <int, wallet_store.Entry>{
            for (final row in [...prefix, ...page]) row.rowId: row,
          }.values.toList();
          for (final change in changes) {
            rows = change.apply(rows, limit: prefix.length + limit);
          }
          setState(() {
            _records = rows;
            _error = null;
            _hasMore = page.length >= limit;
            _loading = false;
            _loadingMore = false;
          });
        } catch (_) {
          if (!current()) return;
          setState(() {
            if (firstPage) _error = '暂时无法读取交易记录';
            _loading = false;
            _loadingMore = false;
          });
          AppLog.d('[TxHistory] 本机记录读取失败');
        }
        firstPage = false;
        append = false;
      } while (current() && _refreshRequested);
    }

    late final Future<void> task;
    task = read().whenComplete(() {
      if (current() && identical(_readFlight, task)) {
        _readFlight = null;
        _readChanges = null;
      }
    });
    _readFlight = task;
    return task;
  }

  /// 后台变更只重查已加载窗口，不增加远端查询或重置用户的分页位置。 / Background changes only recheck the loaded window, and do not add remote queries or reset the user's paging location.
  @override
  Future<void> onTxRecordsChanged() =>
      _records.isEmpty ? _loadFirstPage() : _readRecords();

  @override
  void onTopupRecordChanged(TopupChange change) {
    _readChanges?.add(change);
    setState(
      () => _records = change.apply(
        _records,
        limit: _records.length > _pageSize ? _records.length : _pageSize,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).transactionHistory),
        centerTitle: true,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              Language.of(context).uiLoadingFailed1883((_error).toString()),
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: AppLayout.scaledValue(12),
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(8)),
            TextButton(
              onPressed: _loadFirstPage,
              child: Text(Language.of(context).retry),
            ),
          ],
        ),
      );
    }
    if (_records.isEmpty) {
      return RefreshIndicator(
        onRefresh: refreshTxHistory,
        child: LayoutBuilder(
          builder: (context, constraints) => ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              SizedBox(
                height: constraints.maxHeight,
                child: Center(
                  child: Text(
                    Language.of(context).noTransactions,
                    style: TextStyle(color: AppTheme.textTertiary),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: refreshTxHistory,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        controller: _scrollController,
        itemCount: _records.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          if (index >= _records.length) {
            return Padding(
              padding: EdgeInsets.symmetric(
                vertical: AppLayout.scaled(context, 16),
              ),
              child: const Center(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final record = _records[index];
          return LocalTxRecordTile(
            record: record,
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => LocalTxRecordDetailPage(record: record),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ─── 交易详情页 ────────────────────────────────────────────── / ─── Transaction details page ────────────────────────────────────────

/// 卡片与其详情使用同一个交易监听，实际流水出现后更新。 / The card and its details observe the same wallet transaction as it becomes available.
class WalletTransferRecordBuilder extends StatefulWidget {
  const WalletTransferRecordBuilder({
    super.key,
    required this.transfer,
    required this.isPayer,
    required this.builder,
    this.refreshOnOpen = false,
  });

  final WalletTransferReference transfer;
  final bool isPayer;
  final bool refreshOnOpen;
  final Widget Function(BuildContext, wallet_store.Entry?) builder;

  @override
  State<WalletTransferRecordBuilder> createState() =>
      _WalletTransferRecordBuilderState();
}

class _WalletTransferRecordBuilderState
    extends State<WalletTransferRecordBuilder> {
  CitizenNetwork? _network;
  wallet_store.Entry? _record;
  LocalTxAccountChangeSubscription? _changes;
  int _read = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final network = context.watch<CitizenNetwork?>();
    if (network == _network) return;
    _network = network;
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant WalletTransferRecordBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.transfer != oldWidget.transfer ||
        widget.isPayer != oldWidget.isPayer) {
      _subscribe();
    }
  }

  void _subscribe() {
    _read++;
    _record = null;
    unawaited(_changes?.cancel());
    _changes = null;
    final network = _network;
    final transfer = widget.transfer;
    if (network == null ||
        network.genesisHash.toLowerCase() != transfer.genesisHash) {
      return;
    }
    final isPayer = widget.isPayer;
    if (widget.refreshOnOpen) {
      requestWalletRefresh(context, [
        isPayer ? transfer.payerAccount : transfer.recipientAccount,
      ]);
    }
    void report(Object error, StackTrace stack) {
      AppLog.d('[Wallet] linked_transfer_read_failed');
    }

    try {
      _changes = LocalTxStore.listenAccountChanges(
        isPayer ? transfer.payerAccount : transfer.recipientAccount,
        () async {
          // 旧订阅和迟到读取均不能覆盖新卡片的状态。 / Old subscriptions and late reads cannot replace the status of a new card.
          if (!mounted ||
              transfer != widget.transfer ||
              isPayer != widget.isPayer ||
              network != _network) {
            return;
          }
          final request = ++_read;
          try {
            final record = await LocalTxStore.readTransfer(
              transfer,
              network: network,
              isPayer: isPayer,
            );
            if (!mounted || request != _read) return;
            setState(() => _record = record);
          } on Object catch (error, stack) {
            report(error, stack);
          }
        },
        txHash: transfer.txHash,
        onError: report,
      );
    } on Object catch (error, stack) {
      report(error, stack);
    }
  }

  @override
  void dispose() {
    _read++;
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _record);
}

class WalletTransferDetailPage extends StatelessWidget {
  const WalletTransferDetailPage({
    super.key,
    required this.transfer,
    required this.isPayer,
  });

  final WalletTransferReference transfer;
  final bool isPayer;

  @override
  Widget build(BuildContext context) => WalletTransferRecordBuilder(
    transfer: transfer,
    isPayer: isPayer,
    refreshOnOpen: true,
    builder: (context, record) {
      if (record != null)
        return LocalTxRecordDetailPage(record: record, refreshOnOpen: false);
      return Scaffold(
        appBar: AppBar(title: Text(Language.of(context).transactionDetails)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(child: Text('${formatFen(transfer.amountFen)}元 GMB')),
              const SizedBox(height: 8),
              const Center(
                child: WalletTransactionStatusBadge(
                  status: LocalTxStore.statusPending,
                ),
              ),
              const SizedBox(height: 16),
              const Text('交易哈希'),
              SelectableText(transfer.txHash),
            ],
          ),
        ),
      );
    },
  );
}

class LocalTxRecordDetailPage extends StatefulWidget {
  const LocalTxRecordDetailPage({
    super.key,
    required this.record,
    this.refreshOnOpen = true,
  });

  final bool refreshOnOpen;

  final wallet_store.Entry record;
  @override
  State<LocalTxRecordDetailPage> createState() =>
      _LocalTxRecordDetailPageState();
}

class _LocalTxRecordDetailPageState extends State<LocalTxRecordDetailPage> {
  late wallet_store.Entry record;
  StreamSubscription<TopupChange>? _changes;
  LocalTxAccountChangeSubscription? _entryChanges;
  int _entryRead = 0;
  bool _deleting = false;
  @override
  void initState() {
    super.initState();
    record = widget.record;
    _observeRecord();
    if (widget.refreshOnOpen) requestWalletRefresh(context, [record.accountId]);
  }

  @override
  void didUpdateWidget(covariant LocalTxRecordDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.record, oldWidget.record)) {
      record = widget.record;
      _observeRecord();
    }
  }

  void _observeRecord() {
    unawaited(_changes?.cancel());
    _changes = null;
    unawaited(_entryChanges?.cancel());
    _entryChanges = null;
    _entryRead++;
    if (record.entryKind == 'topup') {
      _changes = TopupStore.changes.listen((change) {
        if (!mounted ||
            change.rowId != record.rowId ||
            change.accountId != record.accountId ||
            change.origin != record.serviceOrigin ||
            change.orderId != record.orderId) {
          return;
        }
        final next = change.record;
        if (next == null) {
          Navigator.of(context).pop();
        } else {
          setState(() => record = next);
        }
      });
    } else if (record.entryKind == 'transfer' && record.rowId > 0) {
      final rowId = record.rowId;
      final accountId = record.accountId;
      const logFailure = '[TransactionHistory] detail_refresh_failed';
      _entryChanges = LocalTxStore.listenAccountChanges(
        accountId,
        () async {
          if (!mounted ||
              record.rowId != rowId ||
              record.accountId != accountId) {
            return;
          }
          final read = ++_entryRead;
          try {
            final next = await LocalTxStore.readEntry(rowId);
            if (!mounted ||
                read != _entryRead ||
                next == null ||
                next.accountId != accountId) {
              return;
            }
            setState(() => record = next);
          } on Object {
            AppLog.d(logFailure);
          }
        },
        rowId: rowId,
        onError: (_, _) => AppLog.d(logFailure),
      );
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    unawaited(_entryChanges?.cancel());
    super.dispose();
  }

  Future<void> _deleteOrder() async {
    if (_deleting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).walletDeleteLocalTopUp),
        content: Text(Language.of(dialogContext).walletDeleteTheOrderRecord),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              MaterialLocalizations.of(dialogContext).deleteButtonTooltip,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      await TopupStore.shared.delete(record);
    } on Object {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiLocalRecordDeletionFailed),
          ),
        );
      }
    }
  }

  BigInt get _amountDeltaFen =>
      hasVerifiedDelta(record) ? BigInt.parse(record.amountDelta) : BigInt.zero;
  bool get _isExpense => _amountDeltaFen < BigInt.zero;
  bool get _isIncome => _amountDeltaFen > BigInt.zero;

  void _copy(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(Language.of(context).uiCopied)));
  }

  Widget _buildRow(
    BuildContext context, {
    required String label,
    required String value,
    bool copyable = false,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaled(context, 10)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppLayout.scaled(context, 88),
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 14),
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(fontSize: AppLayout.scaled(context, 14)),
            ),
          ),
          if (copyable)
            GestureDetector(
              onTap: () => _copy(context, value),
              child: Padding(
                padding: EdgeInsets.only(left: AppLayout.scaled(context, 8)),
                child: Icon(
                  Icons.copy,
                  size: AppLayout.scaled(context, 16),
                  color: AppTheme.textTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final amountColor = _isExpense
        ? AppTheme.danger
        : _isIncome
        ? AppTheme.primary
        : AppTheme.textSecondary;
    final label = businessTypeLabel(record.entryKind);
    final delta = recordDeltaLabel(record);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          record.entryKind == 'topup'
              ? Language.of(context).topUpOrderDetails
              : Language.of(context).transactionDetails,
        ),
        centerTitle: true,
        actions: [
          if (record.entryKind == 'topup')
            IconButton(
              onPressed: _deleting ? null : _deleteOrder,
              tooltip: Language.of(context).uiDeleteLocalRecord,
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: record.entryKind == 'topup'
          ? TopupDetails(record: record, row: _buildRow)
          : ListView(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              children: [
                Center(
                  child: Text(
                    delta == null
                        ? '—'
                        : Language.of(context).yuan((delta).toString()),
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 28),
                      fontWeight: FontWeight.w700,
                      color: amountColor,
                    ),
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 8)),
                Center(
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 8),
                      vertical: AppLayout.scaled(context, 2),
                    ),
                    decoration: BoxDecoration(
                      color: statusColor(record.entryState).withAlpha(20),
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(4),
                      ),
                    ),
                    child: Text(
                      statusLabel(record.entryState),
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: statusColor(record.entryState),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 24)),
                const Divider(height: 1),
                _buildRow(
                  context,
                  label: '类型',
                  value: record.entryKind == 'reward' ? '铸块奖励' : label,
                ),
                _buildRow(
                  context,
                  label: '确认进度',
                  value: switch (record.entryState) {
                    LocalTxStore.statusPending => '等待打包',
                    LocalTxStore.statusInBlock => '最佳链已打包，等待最终确认',
                    LocalTxStore.statusFinalized => '最终链已确认',
                    LocalTxStore.statusFailed => '执行失败',
                    _ => '状态未知',
                  },
                ),
                _buildRow(
                  context,
                  label: '余额变化',
                  value: delta == null ? '待链上核实' : '$delta 元',
                ),
                if (record.transferAmount != null)
                  _buildRow(
                    context,
                    label: Language.of(context).transferAmount,
                    value:
                        '${formatFen(BigInt.parse(record.transferAmount!).abs())} 元',
                  ),
                if (record.feeAmount != null)
                  _buildRow(
                    context,
                    label:
                        record.eventIndex == null &&
                            record.entrySource == 'local_submit'
                        ? '预估手续费'
                        : '真实手续费',
                    value:
                        '${formatFen(BigInt.parse(record.feeAmount!).abs())} 元',
                  ),
                if (record.fromAddress?.isNotEmpty == true)
                  _buildRow(
                    context,
                    label: Language.of(context).payerAddress,
                    value: record.fromAddress!,
                    copyable: true,
                  ),
                if (record.toAddress?.isNotEmpty == true)
                  _buildRow(
                    context,
                    label: Language.of(context).recipientAddress,
                    value: record.toAddress!,
                    copyable: true,
                  ),
                if (record.txNote != null && record.txNote!.isNotEmpty)
                  _buildRow(
                    context,
                    label: record.entryKind == 'reward'
                        ? '说明'
                        : Language.of(context).transferMemo,
                    value: record.txNote!,
                    copyable: true,
                  ),
                if (record.txHash != null)
                  _buildRow(
                    context,
                    label: '交易哈希',
                    value: record.txHash!,
                    copyable: true,
                  ),
                if (record.blockNumber != null)
                  _buildRow(
                    context,
                    label: '区块号',
                    value: '${record.blockNumber}',
                  ),
                if (record.blockHash != null)
                  _buildRow(
                    context,
                    label: '区块哈希',
                    value: record.blockHash!,
                    copyable: true,
                  ),
                if (record.eventIndex != null)
                  _buildRow(
                    context,
                    label: '事件序号',
                    value: '${record.eventIndex}',
                  ),
                if (record.extrinsicIndex != null)
                  _buildRow(
                    context,
                    label: '交易序号',
                    value: '${record.extrinsicIndex}',
                  ),
                _buildRow(
                  context,
                  label: '记录来源',
                  value: sourceLabel(record.entrySource),
                ),
                _buildRow(
                  context,
                  label: '记录时间',
                  value: formatMillisFull(record.createdAt),
                ),
                if (record.confirmedAt != null)
                  _buildRow(
                    context,
                    label: '最终确认时间',
                    value: formatMillisFull(record.confirmedAt!),
                  ),
                if (record.failReason != null)
                  _buildRow(context, label: '失败原因', value: record.failReason!),
              ],
            ),
    );
  }
}
