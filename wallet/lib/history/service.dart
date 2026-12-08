// 交易历史读取与自动刷新。 / Transaction history reading and automatic refresh.

import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'dart:async';
import 'dart:typed_data';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_system/log.dart';
import 'package:citizen_wallet/history/store.dart'
    show LocalTxAccountChangeSubscription, LocalTxStore;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_topup/store.dart';

// 复用SDK验证链和执行历史，原子同步账户业务事件及扫描进度。 / Reuse the SDK's verified chain and execution history to atomically synchronize account business events and scan progress.

/// 钱包业务流水的唯一同步入口；所有读取复用 SDK 已验证链。 / The only synchronous entrance to the wallet business flow; all reading reuse SDK has been verified chain.
/// SDK history 决定本机提交状态，App 原子保存业务事件与逐账户进度。 / SDK history determines local submission status; the app atomically saves business events and progress for each account.
final class WalletTransactionHistoryService {
  final CitizenNetwork? _network;
  WalletTransactionHistoryService({
    CitizenSdk? history,
    CitizenSdk? chain,
    CitizenNetwork? network,
    CitizenSdk? wallet,
    required Stream<CitizenSdkEvent> events,
    Future<CitizenTransactionHistoryPage> Function({
      String? beforeExecutionId,
      int limit,
    })?
    getTransactionHistory,
    Future<String> Function()? getGenesisHash,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<CitizenSystemEvent>> Function(CitizenBlockRef block)?
    getFinalizedEvents,
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<CitizenBlockBody> Function(CitizenBlockRef block)? getBlockBody,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    Future<void> Function(CitizenBlockRef, List<String>)? refreshBalances,
    @visibleForTesting Duration retryBase = const Duration(seconds: 1),
  }) : _network = network ?? chain?.network,
       _sdkEvents = events,
       _getTransactionHistory =
           getTransactionHistory ?? history?.getTransactionHistory,
       _refreshBalances =
           refreshBalances ??
           (wallet == null
               ? null
               : (block, ids) async {
                   wallet.balances.finalized(block, refreshWatched: false);
                   await wallet.getAccountBalances(ids);
                 }),
       _retryBase = retryBase,
       _getGenesisHash =
           getGenesisHash ??
           chain?.getGenesisHash ??
           (() => throw StateError('未配置getGenesisHash')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getFinalizedEvents =
           getFinalizedEvents ??
           chain?.getFinalizedEvents ??
           ((block) => readCitizenFinalizedEvents(
             block,
             readEvents: getSystemEvents ?? (_) => throw StateError('未配置事件读取'),
             readRuntime:
                 getRuntimeContext ?? (_) => throw StateError('未配置事件 metadata'),
           )),
       _getBlockBody =
           getBlockBody ??
           chain?.getBlockBody ??
           ((CitizenBlockRef block) => throw StateError('未配置getBlockBody')),
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final Future<CitizenTransactionHistoryPage> Function({
    String? beforeExecutionId,
    int limit,
  })?
  _getTransactionHistory;
  final Future<void> Function(CitizenBlockRef, List<String>)? _refreshBalances;
  final Duration _retryBase;
  final Future<String> Function() _getGenesisHash;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<CitizenSystemEvent>> Function(CitizenBlockRef block)
  _getFinalizedEvents;
  final Future<CitizenBlockBody> Function(CitizenBlockRef block) _getBlockBody;
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final Stream<CitizenSdkEvent> _sdkEvents;
  StreamSubscription<CitizenSdkEvent>? _events;
  IsarConsumerLease? _lease;
  final _refreshes = <_WalletRefresh>{};
  final _eventsInFlight = <String, Future<List<CitizenSystemEvent>>>{};
  final _bodyInFlight = <String, Future<CitizenBlockBody>>{};
  final _timeInFlight = <String, Future<int>>{};
  Future<CitizenBlockRef>? _headFlight;
  CitizenBlockRef? _notifiedHead;
  bool _active = false;
  bool _stopped = false;
  bool _foreground = true;
  int _epoch = 0;
  final _reported = <Future<void>>{};
  final _submissionWrites = <Future<void>>{};

  /// 表单只绑定已签记录的产品字段。SDK 历史通知负责及时写入，结束时回读原记录。 / The form only binds the product fields that have been signed and recorded. SDK historical notifications are responsible for writing in time and reading back the original record at the end.
  Future<T> trackTransfer<T>({
    required CitizenOnchainTransfers sdk,
    required CitizenOnchainTransferPreview transfer,
    required Future<T> Function() execute,
    void Function(CitizenTransactionHistoryRecord record)? onRecord,
    Future<void> Function(CitizenTransactionHistoryRecord record)? onSigned,
    VoidCallback? onRefreshFailure,
  }) async {
    final epoch = _epoch;
    final accountId = transfer.payerAccountId;
    final callHash = transfer.callDataHash;
    CitizenTransactionHistoryRecord? reported;
    Future<void>? notification;
    var refreshed = false;
    bool terminal(CitizenTransactionHistoryStatus status) =>
        status == CitizenTransactionHistoryStatus.finalizedSuccess ||
        status == CitizenTransactionHistoryStatus.finalizedFailed ||
        status == CitizenTransactionHistoryStatus.poolRejected;
    Future<void> save(CitizenTransactionHistoryRecord record) async {
      if (!_current(epoch)) return;
      if (record.executionId != transfer.transferId ||
          record.sourceAccountId != accountId ||
          record.callDataHash != callHash) {
        AppLog.d('[TransactionHistory] submission_record_mismatch');
        return;
      }
      // SDK终态不因迟到的Pending/InBlock降级；通知失败不覆盖交易原始结果。 / The end state of SDK does not downgrade due to late Pending/InBlock; notification failure does not overwrite the original result of the transaction.
      if (reported == null ||
          !terminal(reported!.status) ||
          terminal(record.status)) {
        reported = record;
        try {
          onRecord?.call(record);
        } on Object {
          AppLog.d('[TransactionHistory] submission_observer_failed');
        }
      }
      // SDK 已持久化匹配的已签记录。聊天入队与钱包展示投影独立进行。
      final pending = onSigned == null
          ? null
          : notification ??= Future.sync(() => onSigned(record));
      final write = () async {
        try {
          await LocalTxStore.applyExecution(
            record,
            amountFen: transfer.amountFen,
            fromAddress: transfer.payerAddress,
            toAddress: transfer.recipientAddress,
            txNote: transfer.remark,
          );
        } on Object {
          AppLog.d('[TransactionHistory] submission_projection_failed');
        }
      }();
      final complete = () async {
        try {
          await Future.wait([write, ?pending]);
        } on Object {
          if (identical(notification, pending)) notification = null;
          AppLog.d('[TransactionHistory] signed_record_notification_failed');
        }
      }();
      _submissionWrites.add(complete);
      try {
        await complete;
      } finally {
        _submissionWrites.remove(complete);
      }
      if (!refreshed && terminal(record.status) && _current(epoch)) {
        refreshed = true;
        final finalized = record.execution?.block ?? record.block;
        requestSync(
          accountIds: [accountId],
          minimumHeight: finalized?.finality == CitizenBlockFinality.finalized
              ? finalized!.number
              : null,
          onFailure: onRefreshFailure,
        );
      }
    }

    final subscription = sdk
        .watchOnchainTransfer(transfer)
        .asyncMap(save)
        .listen(
          (_) {},
          onError: (Object _) =>
              AppLog.d('[TransactionHistory] submission_watch_failed'),
        );
    try {
      return await execute();
    } finally {
      try {
        await subscription.cancel();
      } on Object {
        AppLog.d('[TransactionHistory] submission_watch_close_failed');
      }
      if (_current(epoch) &&
          (reported == null || !terminal(reported!.status))) {
        try {
          final latest = await sdk.getOnchainTransferRecord(transfer);
          if (latest != null) await save(latest);
        } on Object {
          AppLog.d('[TransactionHistory] submission_read_failed');
        }
      }
    }
  }

  /// 启动只订阅已验证区块；钱包读取由显式操作发起。
  Future<void> start() async {
    if (_active) return;
    _lease = UserIsar.instance.registerExternalConsumer(stop);
    _stopped = false;
    _active = true;
    _events = _sdkEvents.listen((event) {
      if (event is CitizenSdkWalletChanged) {
        _epoch++;
        _wakeRefreshes(null);
      }
      if (event is CitizenSdkFinalizedBlockChanged) {
        final block = event.finalized;
        final previous = _notifiedHead;
        if (previous != null && block.number <= previous.number) return;
        _notifiedHead = block;
        _wakeRefreshes(block);
      }
    });
  }

  void setForeground(bool foreground) {
    _foreground = foreground;
    if (!foreground) {
      _epoch++;
      _wakeRefreshes(null);
    }
  }

  void requestSync({
    Iterable<String>? accountIds,
    BigInt? minimumHeight,
    VoidCallback? onFailure,
  }) {
    final task = sync(accountIds: accountIds, minimumHeight: minimumHeight);
    if (!_reported.add(task)) return;
    unawaited(
      task
          .then<void>(
            (_) {},
            onError: (Object _, StackTrace _) {
              AppLog.d('[TransactionHistory] refresh_failed');
              onFailure?.call();
            },
          )
          .whenComplete(() => _reported.remove(task)),
    );
  }

  Future<void> sync({Iterable<String>? accountIds, BigInt? minimumHeight}) {
    final accounts = accountIds?.toSet();
    if (_stopped || !_foreground || accounts?.isEmpty == true) {
      return Future<void>.value();
    }
    if (!_active) {
      return start().then((_) => _sync(accounts, _epoch, minimumHeight));
    }
    return _sync(accounts, _epoch, minimumHeight);
  }

  Future<void> _sync(Set<String>? accounts, int epoch, BigInt? minimumHeight) {
    if (!_current(epoch) || accounts?.isEmpty == true) {
      return Future<void>.value();
    }
    final remaining = accounts?.toSet();
    final tasks = <Future<void>>[];
    for (final refresh in _refreshes) {
      if (refresh.epoch != epoch ||
          (minimumHeight != null &&
              (refresh.minimumHeight == null ||
                  refresh.minimumHeight! < minimumHeight))) {
        continue;
      }
      final scope = refresh.accounts;
      if (scope == null) return refresh.task;
      if (remaining != null && remaining.any(scope.contains)) {
        tasks.add(refresh.task);
        remaining.removeAll(scope);
        if (remaining.isEmpty) break;
      }
    }
    if (remaining?.isEmpty != true) {
      final refresh = _WalletRefresh(epoch, remaining, minimumHeight);
      _refreshes.add(refresh);
      refresh.task = Future<void>.microtask(
        () => _readLatest(refresh),
      ).whenComplete(() => _refreshes.remove(refresh));
      tasks.add(refresh.task);
    }
    return tasks.length == 1 ? tasks.single : Future.wait<void>(tasks);
  }

  void _wakeRefreshes(CitizenBlockRef? block) {
    for (final refresh in _refreshes) {
      refresh.wake(block);
    }
  }

  Future<CitizenBlockRef> _loadHead() =>
      _headFlight ??= Future<CitizenBlockRef>.sync(
        _getFinalizedHead,
      ).whenComplete(() => _headFlight = null);

  Future<void> _readLatest(_WalletRefresh refresh) async {
    final epoch = refresh.epoch;
    CitizenBlockRef? head, pushed;
    for (var attempt = 0; attempt < 10 && _current(epoch); attempt++) {
      final seen = _notifiedHead;
      try {
        head = pushed ?? await _loadHead();
        final latest = _notifiedHead;
        if (latest != null && latest.number > head.number) head = latest;
        if (head.finality != CitizenBlockFinality.finalized ||
            head.number < BigInt.zero ||
            !head.number.isValidInt ||
            head.number >= BigInt.from(0x7fffffffffffffff)) {
          throw StateError('钱包刷新需要已验证的最终块');
        }
        if (latest == null || head.number > latest.number) {
          _notifiedHead = head;
        } else if (head.number == latest.number && head.hash != latest.hash) {
          throw StateError('同一高度的最终块不一致');
        }
        final minimum = refresh.minimumHeight;
        if (minimum != null && head.number < minimum) {
          throw StateError('钱包刷新正在等待本笔交易的最终块');
        }
        if (_current(epoch)) await _readBlock(head, refresh.accounts, epoch);
        return;
      } on Object {
        if (!_current(epoch)) return;
        if (attempt == 9) rethrow;
        final candidate = _notifiedHead;
        if (candidate != null &&
            (seen == null || candidate.number > seen.number) &&
            (head == null || candidate.number > head.number)) {
          pushed = candidate;
        } else {
          pushed = await refresh.wait(_retryBase * (1 << attempt));
        }
      }
    }
  }

  bool _current(int epoch) => _active && _foreground && epoch == _epoch;

  /// 等待已经发出的读取退出，防止清理后出现迟到写入。
  Future<void> stop() async {
    _active = false;
    _stopped = true;
    _epoch++;
    _wakeRefreshes(null);
    _notifiedHead = null;
    final events = _events;
    _events = null;
    try {
      await events?.cancel();
    } finally {
      try {
        await Future.wait(_refreshes.map((refresh) => refresh.task));
      } catch (_) {
        // 在途失败不阻断关闭。
      } finally {
        await Future.wait(_submissionWrites.toList());
        _lease?.release();
        _lease = null;
      }
    }
  }

  Future<void> _readExecutionFacts(Set<String> accounts, int epoch) async {
    final read = _getTransactionHistory;
    if (read == null) return;
    var page = await read();
    final consumed = <String>{};
    while (_current(epoch)) {
      for (final record in page.records) {
        if (!_current(epoch)) return;
        if (accounts.contains(record.sourceAccountId)) {
          await LocalTxStore.applyExecution(record);
        }
      }
      final cursor = page.nextBeforeExecutionId;
      if (cursor == null) return;
      if (!consumed.add(cursor)) throw StateError('SDK history 分页游标重复');
      page = await read(beforeExecutionId: cursor);
    }
  }

  Future<void> _readBlock(
    CitizenBlockRef block,
    Set<String>? scope,
    int epoch,
  ) async {
    final wallet = await _getWalletState().result;
    final accounts = wallet.accounts
        .where((account) => scope == null || scope.contains(account.accountId))
        .toList(growable: false);
    if (!_current(epoch) || accounts.isEmpty) return;
    final genesis = await _getGenesisHash();
    if (!_current(epoch)) return;
    final ids = accounts
        .map((account) => account.accountId)
        .toList(growable: false);
    await Future.wait<void>([
      _refreshBalances?.call(block, ids) ?? Future<void>.value(),
      _readHistoryBlock(block, genesis, accounts, epoch),
    ]);
    if (_current(epoch)) await _readExecutionFacts(ids.toSet(), epoch);
  }

  Future<void> _readHistoryBlock(
    CitizenBlockRef block,
    String genesis,
    List<CitizenWalletStateAccount> accounts,
    int epoch,
  ) async {
    final participants = await LocalTxStore.unreadHistoryAccounts(
      block: block,
      genesisHash: genesis,
      accounts: accounts,
    );
    if (!_current(epoch) || participants.isEmpty) return;
    final time = await _share(
      _timeInFlight,
      block.hash,
      () => readCitizenBlockTimestamp(block, _getStorage),
    );
    final records = await _readRecords(block, time, {
      for (final account in participants)
        account.accountId: account.cc58Address,
    });
    if (!_current(epoch)) return;
    await LocalTxStore.commitHistoryBlock(
      block: block,
      genesisHash: genesis,
      accounts: participants,
      records: records,
      active: () => _current(epoch),
    );
  }

  Future<T> _share<T>(
    Map<String, Future<T>> reads,
    String hash,
    Future<T> Function() load,
  ) => reads.putIfAbsent(
    hash,
    () => Future<T>.sync(load).whenComplete(() {
      reads.remove(hash);
    }),
  );

  Future<List<wallet_store.Entry>> _readRecords(
    CitizenBlockRef block,
    int time,
    Map<String, String> addresses,
  ) async {
    final facts = await readCitizenWalletEvents(
      block,
      addresses.keys,
      readEvents: (b) =>
          _share(_eventsInFlight, b.hash, () => _getFinalizedEvents(b)),
      readBody: (b) => _share(_bodyInFlight, b.hash, () => _getBlockBody(b)),
    );
    final records = <wallet_store.Entry>[];
    final fees = <(int, String), BigInt>{};
    for (final fee in facts.fees) {
      final index = fee.extrinsicIndex;
      if (index != null) {
        fees.update(
          (index, fee.accountId),
          (total) => total + fee.feeFen,
          ifAbsent: () => fee.feeFen,
        );
      }
    }

    wallet_store.Entry row(
      String accountId,
      int eventIndex,
      int? extrinsicIndex,
      String? hash,
    ) => wallet_store.Entry()
      ..accountId = accountId
      ..entryState = LocalTxStore.statusFinalized
      ..entrySource = 'sdk_finalized_event'
      ..txHash = hash
      ..blockNumber = block.number.toInt()
      ..blockHash = block.hash
      ..eventIndex = eventIndex
      ..extrinsicIndex = extrinsicIndex
      ..createdAt = time
      ..confirmedAt = time;

    // 奖励是发行收入，不伪造交易哈希、转账付款人或手续费。 / The reward is the issuance income, and the transaction hash, transfer payer or handling fee is not forged.
    for (final reward in facts.rewards) {
      records.add(
        row(reward.accountId, reward.eventIndex, null, null)
          ..entryKind = 'reward'
          ..amountDelta = reward.amountFen.toString()
          ..toAddress = addresses[reward.accountId]
          ..txNote = '铸块奖励',
      );
    }
    final attached = <(int, String)>{};
    for (final transfer in facts.transfers) {
      final from = transfer.fromAccountId;
      final to = transfer.toAccountId;
      final index = transfer.extrinsicIndex;
      final network = _network ?? (throw StateError('未提供所属网络'));
      final fromAddress = citizenCc58FromAccountId(network, from);
      final toAddress = citizenCc58FromAccountId(network, to);
      for (final accountId in {from, to}) {
        if (!addresses.containsKey(accountId)) continue;
        final fee = index != null && attached.add((index, accountId))
            ? fees[(index, accountId)]
            : null;
        final principal = from == to
            ? BigInt.zero
            : accountId == to
            ? transfer.amountFen
            : -transfer.amountFen;
        records.add(
          row(accountId, transfer.eventIndex, index, transfer.transactionHash)
            ..entryKind = 'transfer'
            ..amountDelta = (principal - (fee ?? BigInt.zero)).toString()
            ..feeAmount = fee?.toString()
            ..transferAmount = transfer.amountFen.toString()
            ..fromAddress = fromAddress
            ..toAddress = toAddress
            ..txNote = transfer.remark,
        );
      }
    }
    for (final fee in facts.fees) {
      final index = fee.extrinsicIndex;
      if (index != null && attached.contains((index, fee.accountId))) continue;
      records.add(
        row(fee.accountId, fee.eventIndex, index, fee.transactionHash)
          ..entryKind = 'fee'
          ..amountDelta = (-fee.feeFen).toString()
          ..feeAmount = fee.feeFen.toString()
          ..failReason = fee.status == CitizenExecutionStatus.failed
              ? '链上执行失败'
              : null,
      );
    }
    return records;
  }
}

final class _WalletRefresh {
  _WalletRefresh(this.epoch, this.accounts, this.minimumHeight);

  final int epoch;
  final Set<String>? accounts;
  final BigInt? minimumHeight;
  late final Future<void> task;
  Completer<CitizenBlockRef?>? _waiting;

  void wake(CitizenBlockRef? block) {
    final waiting = _waiting;
    if (waiting != null && !waiting.isCompleted) waiting.complete(block);
  }

  Future<CitizenBlockRef?> wait(Duration delay) async {
    final waiting = _waiting = Completer<CitizenBlockRef?>();
    final timer = Timer(delay, () => wake(null));
    try {
      return await waiting.future;
    } finally {
      timer.cancel();
      _waiting = null;
    }
  }
}

/// 页面先显示本地数据；失败提示随同一后台任务合并。
void requestWalletRefresh(BuildContext context, [Iterable<String>? accounts]) {
  final ids = accounts?.toList(growable: false);
  scheduleMicrotask(() {
    if (context.mounted) walletRefreshRequester(context)(ids);
  });
}

void Function(Iterable<String>?) walletRefreshRequester(BuildContext context) {
  final history = context.read<WalletTransactionHistoryService?>();
  final onFailure = walletRefreshFailure(context);
  return (accounts) =>
      history?.requestSync(accountIds: accounts, onFailure: onFailure);
}

VoidCallback walletRefreshFailure(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return () {
    if (messenger?.mounted == true) {
      messenger!.showSnackBar(const SnackBar(content: Text('钱包刷新失败，请重试')));
    }
  };
}

// 订阅账户流水变更，合并刷新并撤销旧账户的排队回调。 / Subscribe to account flow changes, merge and refresh and cancel the queue callback of the old account.

/// 交易记录展示页共用:订阅某账户在 Isar 里的交易记录变更,后台 / Transaction record display page sharing: subscribe to the change of the transaction record of an account in Isar, background
/// SDK history 或 finalized 业务投影更新记录后，列表自动重刷—— / After the SDK history or finalized business projection update record, the list will be automatically reflashed--
/// 取代"提交后延时 N 秒盲刷"。子类给出重载动作,mixin 负责订阅/去抖/取消。 / Replace "Delay N seconds blind brush after submission". The subclass gives the overload action, and the mixin is responsible for subscribing/de-shake/cancelling.
///
/// 用法: / Usage:
/// ```dart
/// class _FooState extends State<Foo> with TxAutoRefreshMixin<Foo> {
///   @override
///   void initState() {
///     super.initState();
///     startTxAutoRefresh(account_id);
///   }
///   @override
///   Future<void> onTxRecordsChanged() => _loadRecords();
///   @override
///   void dispose() {
///     unawaited(stopTxAutoRefresh().catchError((Object _, StackTrace __) {}));
///     super.dispose();
///   }
/// }
/// ```
mixin TxAutoRefreshMixin<T extends StatefulWidget> on State<T> {
  static const Duration _debounce = Duration(milliseconds: 200);

  LocalTxAccountChangeSubscription? _txAutoSub;
  StreamSubscription<TopupChange>? _topupSub;
  Timer? _txAutoDebounce;
  String? _txAutoAccountId;
  int _txAutoGeneration = 0;

  /// 库变更时执行的重载(通常是页面现成的 `_loadXxx`)。 / Overload executed when the library is changed (usually the ready-made `_loadXxx`) of the page.
  Future<void> onTxRecordsChanged();

  /// 充值写入返回完整行，列表与摘要直接应用，不为同一变化重新读库。 / Recharge writing returns a complete line, and the list and summary are directly applied, and the library is not re-read for the same change.
  void onTopupRecordChanged(TopupChange change) {}

  /// 只排队；列表继续由本机流水监听刷新。
  Future<void> refreshTxHistory() async {
    final accountId = _txAutoAccountId;
    if (accountId != null && mounted) {
      requestWalletRefresh(context, [accountId]);
    }
  }

  /// 开始/切换监听指定账户的交易记录变更;账户为空则停止监听。 / Start/switch to listen to the transaction record changes of the designated account; if the account is empty, stop listening.
  /// 重复传同一账户是幂等空操作(不重复订阅)。 / Passing the same account again is an idempotent no-op and does not create another subscription.
  void startTxAutoRefresh(String? accountId) {
    String? normalized;
    try {
      normalized = (accountId == null || accountId.isEmpty)
          ? null
          : LocalTxStore.requireAccountId(accountId);
    } on Object {
      normalized = null;
    }
    if (normalized == _txAutoAccountId && _txAutoSub != null) return;
    final generation = ++_txAutoGeneration;
    _txAutoDebounce?.cancel();
    _txAutoDebounce = null;
    _txAutoAccountId = normalized;
    final previous = _txAutoSub;
    _txAutoSub = null;
    if (previous != null) {
      _observeTxAutoFuture(previous.cancel(), '切换账户取消 watcher');
    }
    final previousTopup = _topupSub;
    _topupSub = null;
    if (previousTopup != null) {
      _observeTxAutoFuture(previousTopup.cancel(), '切换账户取消充值监听');
    }
    if (normalized == null) return;
    _topupSub = TopupStore.changes.listen((change) {
      if (mounted &&
          generation == _txAutoGeneration &&
          change.accountId == normalized) {
        onTopupRecordChanged(change);
      }
    });
    _txAutoSub = LocalTxStore.listenAccountChanges(normalized, () {
      if (!mounted || generation != _txAutoGeneration) return;
      _txAutoDebounce?.cancel();
      _txAutoDebounce = Timer(_debounce, () {
        if (!mounted || generation != _txAutoGeneration) return;
        _txAutoDebounce = null;
        _observeTxAutoFuture(onTxRecordsChanged(), '交易记录自动刷新');
      });
    });
    requestWalletRefresh(context, [normalized]);
  }

  /// 停止监听并释放定时器；返回值在原生 watcher 真正释放后完成。 / Stop listening and release the timer; the return value is completed after the native watcher is actually released.
  ///
  /// Flutter 的 `dispose` 无法 `await`，可直接发起本方法；UserIsar 全量擦除会通过 / Flutter's `dispose` cannot `await`, and this method can be initiated directly; UserIsar full erasure will pass
  /// 已登记的 lease 再次取得同一个取消 Future 并确定性等待。 / The registered lease obtains the same cancellation Future again and waits for certainty.
  Future<void> stopTxAutoRefresh() {
    _txAutoGeneration++;
    _txAutoDebounce?.cancel();
    _txAutoDebounce = null;
    final subscription = _txAutoSub;
    _txAutoSub = null;
    _txAutoAccountId = null;
    final topup = _topupSub;
    _topupSub = null;
    return Future.wait<void>([
      if (subscription != null) subscription.cancel(),
      if (topup != null) topup.cancel(),
    ]).then((_) {});
  }

  void _observeTxAutoFuture(Future<void> future, String action) {
    unawaited(
      future.catchError((Object error, StackTrace stackTrace) {
        AppLog.d('[TxAutoRefresh] $action 失败');
      }),
    );
  }
}
