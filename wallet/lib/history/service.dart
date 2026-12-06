// 交易历史读取与自动刷新。 / Transaction history reading and automatic refresh.

import 'package:citizen_storage/user.dart'
    as wallet_store
    show WalletCursor, Entry;
import 'dart:async';
import 'dart:typed_data';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_system/log.dart';
import 'package:citizen_wallet/history/store.dart'
    show LocalTxAccountChangeSubscription, LocalTxStore;
import 'package:flutter/widgets.dart';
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
    Stream<CitizenTransactionHistoryRecord> Function(
      CitizenPreparedTransaction,
    )?
    watchPreparedTransaction,
    Future<CitizenTransactionHistoryRecord?> Function(
      CitizenPreparedTransaction,
    )?
    getPreparedTransactionRecord,
    Future<CitizenTransactionHistoryPage> Function()? syncTransactionHistory,
    Future<CitizenTransactionHistoryPage> Function({
      String? beforeExecutionId,
      int limit,
    })?
    getTransactionHistory,
    Future<String> Function()? getGenesisHash,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenBlockRef> Function(BigInt number)? getFinalizedBlockAt,
    Future<List<CitizenBlockRef>> Function(BigInt start, BigInt end)?
    getFinalizedBlockRange,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<CitizenSystemEvent>> Function(CitizenBlockRef block)?
    getFinalizedEvents,
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<CitizenBlockBody> Function(CitizenBlockRef block)? getBlockBody,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
  }) : _network = network ?? chain?.network,
       _watchPreparedTransaction = watchPreparedTransaction,
       _getPreparedTransactionRecord = getPreparedTransactionRecord,
       _sdkEvents = events,
       _syncTransactionHistory =
           syncTransactionHistory ??
           history?.syncTransactionHistory ??
           (() => throw StateError('未配置syncTransactionHistory')),
       _getTransactionHistory =
           getTransactionHistory ??
           history?.getTransactionHistory ??
           (({String? beforeExecutionId, int limit = 100}) =>
               throw StateError('未配置getTransactionHistory')),
       _getGenesisHash =
           getGenesisHash ??
           chain?.getGenesisHash ??
           (() => throw StateError('未配置getGenesisHash')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getFinalizedBlockAt =
           getFinalizedBlockAt ??
           chain?.getFinalizedBlockAt ??
           ((BigInt number) => throw StateError('未配置getFinalizedBlockAt')),
       _getFinalizedBlockRange =
           getFinalizedBlockRange ??
           chain?.getFinalizedBlockRange ??
           ((_, _) => throw StateError('未配置 SDK finalized 区块范围')),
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
  final Future<CitizenTransactionHistoryPage> Function()
  _syncTransactionHistory;
  final Future<CitizenTransactionHistoryPage> Function({
    String? beforeExecutionId,
    int limit,
  })
  _getTransactionHistory;
  final Future<String> Function() _getGenesisHash;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenBlockRef> Function(BigInt number) _getFinalizedBlockAt;
  final Future<List<CitizenBlockRef>> Function(BigInt start, BigInt end)
  _getFinalizedBlockRange;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<CitizenSystemEvent>> Function(CitizenBlockRef block)
  _getFinalizedEvents;
  final Future<CitizenBlockBody> Function(CitizenBlockRef block) _getBlockBody;
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final Stream<CitizenTransactionHistoryRecord> Function(
    CitizenPreparedTransaction,
  )?
  _watchPreparedTransaction;
  final Future<CitizenTransactionHistoryRecord?> Function(
    CitizenPreparedTransaction,
  )?
  _getPreparedTransactionRecord;

  final Stream<CitizenSdkEvent> _sdkEvents;
  StreamSubscription<CitizenSdkEvent>? _events;
  IsarConsumerLease? _lease;
  Future<void>? _flight;
  Timer? _retry;
  bool _active = false;
  bool _foreground = true;
  int _epoch = 0;
  int _retrySeconds = 2;
  bool _requested = false;
  final _submissionWrites = <Future<void>>{};

  /// 表单只绑定已签记录的产品字段。SDK 历史通知负责及时写入，结束时回读原记录。 / The form only binds the product fields that have been signed and recorded. SDK historical notifications are responsible for writing in time and reading back the original record at the end.
  Future<T> trackTransfer<T>({
    required CitizenSdk sdk,
    required CitizenPreparedTransaction prepared,
    required BigInt amountFen,
    required String fromAddress,
    required String toAddress,
    required String remark,
    required Future<T> Function() execute,
    void Function(CitizenTransactionHistoryRecord record)? onRecord,
    Future<void> Function(CitizenTransactionHistoryRecord record)?
    onRecordSaved,
  }) async {
    final epoch = _epoch;
    final accountId = citizenAccountIdFromBytes(prepared.sourceAccountId);
    final callHash =
        '0x${prepared.callDataHash.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
    CitizenTransactionHistoryRecord? reported;
    Future<void>? notification;
    bool terminal(CitizenTransactionHistoryStatus status) =>
        status == CitizenTransactionHistoryStatus.finalizedSuccess ||
        status == CitizenTransactionHistoryStatus.finalizedFailed ||
        status == CitizenTransactionHistoryStatus.poolRejected;
    Future<void> save(CitizenTransactionHistoryRecord record) async {
      if (!_current(epoch)) return;
      if (record.executionId != prepared.preparationId ||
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
      // 聊天只在正确的签名记录落库后入队，消息失败不改变交易结果。 / Queue chat only after the matching signed record is saved. Chat failure does not change the transaction result.
      final write = () async {
        final bool saved;
        try {
          saved = await LocalTxStore.applyExecution(
            record,
            amountFen: amountFen,
            fromAddress: fromAddress,
            toAddress: toAddress,
            txNote: remark,
          );
        } on Object {
          AppLog.d('[TransactionHistory] submission_projection_failed');
          return;
        }
        if (!saved || !_current(epoch) || onRecordSaved == null) return;
        final pending = notification ??= Future.sync(
          () => onRecordSaved(record),
        );
        try {
          await pending;
        } on Object {
          if (identical(notification, pending)) notification = null;
          AppLog.d('[TransactionHistory] signed_record_notification_failed');
        }
      }();
      _submissionWrites.add(write);
      try {
        await write;
      } finally {
        _submissionWrites.remove(write);
      }
    }

    final subscription =
        (_watchPreparedTransaction ?? sdk.watchPreparedTransaction)(prepared)
            .asyncMap(save)
            .listen(
              (_) {},
              onError: (Object _) {
                AppLog.d('[TransactionHistory] submission_watch_failed');
              },
            );
    try {
      return await execute();
    } finally {
      try {
        await subscription.cancel();
      } on Object {
        AppLog.d('[TransactionHistory] submission_watch_close_failed');
      }
      if (_current(epoch)) {
        try {
          final latest =
              await (_getPreparedTransactionRecord ??
                  sdk.getPreparedTransactionRecord)(prepared);
          if (latest != null) await save(latest);
        } on Object {
          AppLog.d('[TransactionHistory] submission_read_failed');
        }
      }
    }
  }

  /// 启动不等待网络补齐，离线不能阻塞钱包原页面。 / Start without waiting for the network to complete, and the original page of the wallet cannot be blocked offline.
  Future<void> start() async {
    if (_active) return;
    _lease = UserIsar.instance.registerExternalConsumer(stop);
    _active = true;
    _events = _sdkEvents.listen((event) {
      if (event is CitizenSdkWalletChanged) _epoch++;
      if (event is CitizenSdkWalletChanged ||
          event is CitizenSdkHistoryChanged ||
          event is CitizenSdkFinalizedBlockChanged) {
        requestSync();
      }
    });
    requestSync();
  }

  /// 后台停止调度，迟到结果失效；前台从持久进度继续。 / The scheduling is stopped in the background, and the late result is invalid; the front desk continues from the persistent progress.
  void setForeground(bool foreground) {
    _foreground = foreground;
    if (!foreground) {
      _epoch++;
      _retry?.cancel();
      _retry = null;
    } else {
      requestSync();
    }
  }

  void requestSync() {
    if (!_active || !_foreground) return;
    unawaited(
      sync().catchError((Object _) {
        AppLog.d('[TransactionHistory] sync_failed');
      }),
    );
  }

  /// 手动刷新和 SDK 事件合并在途任务，最多每轮处理 32 块。 / Manual refresh and SDK event merge on-the-way tasks, processing up to 32 blocks per round.
  Future<void> sync() {
    if (!_active || !_foreground) return Future<void>.value();
    if (_flight != null) {
      _requested = true;
      return _flight!;
    }
    _retry?.cancel();
    _retry = null;
    _requested = false;
    final epoch = _epoch;
    final future = _syncPass(epoch)
        .then((more) {
          _retrySeconds = 2;
          if (more || _requested || epoch != _epoch) {
            _schedule(const Duration(seconds: 1));
          }
        })
        .catchError((Object error, StackTrace stack) {
          _schedule(Duration(seconds: _retrySeconds));
          _retrySeconds = (_retrySeconds * 2).clamp(2, 30);
          Error.throwWithStackTrace(error, stack);
        })
        .whenComplete(() => _flight = null);
    _flight = future;
    return future;
  }

  void _schedule(Duration delay) {
    if (!_active || !_foreground || _retry != null) return;
    _retry = Timer(delay, () {
      _retry = null;
      requestSync();
    });
  }

  bool _current(int epoch) => _active && _foreground && epoch == _epoch;

  /// 停止后等待在途读取退出，禁止迟到写入重新打开已擦除的库。 / After stopping, wait for the in-the-way read to exit, and prohibit late writing to reopen the erased library.
  Future<void> stop() async {
    _active = false;
    _epoch++;
    _retry?.cancel();
    _retry = null;
    final events = _events;
    _events = null;
    await events?.cancel();
    try {
      await _flight;
    } catch (_) {
      // 读取失败不阻断关闭；业务进度留在上次已提交块。 / If the reading fails, the shutdown will not be blocked; the business progress remains in the last submitted block.
    } finally {
      await Future.wait(_submissionWrites.toList());
      _lease?.release();
      _lease = null;
    }
  }

  Future<void> _syncExecutionFacts(int epoch) async {
    var page = await _syncTransactionHistory();
    final consumed = <String>{};
    while (true) {
      for (final record in page.records) {
        if (!_current(epoch)) return;
        await _applyExecution(record);
      }
      final cursor = page.nextBeforeExecutionId;
      if (cursor == null) return;
      if (!consumed.add(cursor)) throw StateError('SDK history 分页游标重复');
      page = await _getTransactionHistory(beforeExecutionId: cursor);
    }
  }

  Future<void> _applyExecution(CitizenTransactionHistoryRecord record) async {
    await LocalTxStore.applyExecution(record);
  }

  Future<bool> _syncPass(int epoch) async {
    await _syncExecutionFacts(epoch);
    if (!_current(epoch)) return false;
    final wallet = await _getWalletState().result;
    if (!_current(epoch) || wallet.accounts.isEmpty) return false;
    final genesis = await _getGenesisHash();
    final head = await _getFinalizedHead();
    if (head.number < BigInt.zero ||
        head.number >= BigInt.from(0x7fffffffffffffff)) {
      throw StateError('finalized 高度超出本机进度范围');
    }
    _requireBlock(head, head.number.toInt());
    final cursors = <String, wallet_store.WalletCursor>{};
    final accounts = {for (final a in wallet.accounts) a.accountId: a};
    // 同次导入的多个账户共享边界定位结果，避免重复二分查询。 / Multiple accounts imported at the same time share the boundary location results to avoid repeated binary queries.
    final starts = <BigInt, int>{};
    for (final account in accounts.values) {
      if (!_current(epoch)) return false;
      var cursor = await LocalTxStore.historyCursor(account.accountId);
      if (cursor == null) {
        final start =
            starts[account.createdAtMillis] ??
            await _findStartBlock(head, account.createdAtMillis, epoch);
        starts[account.createdAtMillis] = start;
        if (!_current(epoch)) return false;
        cursor = wallet_store.WalletCursor()
          ..accountId = account.accountId
          ..createdAt = account.createdAtMillis.toInt()
          ..genesisHash = genesis
          ..startBlock = start
          ..cursorBlock = start - 1
          ..eventVersion = 1;
        await LocalTxStore.insertHistoryCursor(cursor);
      }
      if (cursor.genesisHash != genesis ||
          BigInt.from(cursor.createdAt) != account.createdAtMillis ||
          cursor.startBlock < 1 ||
          cursor.cursorBlock < cursor.startBlock - 1 ||
          cursor.cursorBlock > head.number.toInt()) {
        throw StateError('钱包进度的链身份或账户代次不一致');
      }
      if (cursor.eventVersion != 1) {
        cursor = await LocalTxStore.upgradeHistoryCursor(cursor);
      }
      if (!_current(epoch)) return false;
      cursors[account.accountId] = cursor;
    }
    final first = cursors.values
        .map((c) => c.cursorBlock + 1)
        .reduce((a, b) => a < b ? a : b);
    final target = head.number.toInt();
    final end = first + 31 < target ? first + 31 : target;
    final blocks = first > end
        ? const <CitizenBlockRef>[]
        : await _getFinalizedBlockRange(BigInt.from(first), BigInt.from(end));
    for (final block in blocks) {
      if (!_current(epoch)) return false;
      final number = block.number.toInt();
      final time = await _timestamp(block);
      final participants = cursors.values
          .where((c) => c.cursorBlock == number - 1)
          .toList();
      final addresses = <String, String>{
        for (final c in participants)
          if (time >= c.createdAt)
            c.accountId: accounts[c.accountId]!.cc58Address,
      };
      final records = await _readRecords(block, time, addresses);
      if (!_current(epoch)) return false;
      await LocalTxStore.commitHistoryBlock(
        blockNumber: number,
        cursors: participants,
        records: records,
      );
      for (final cursor in participants) {
        cursor.cursorBlock = number;
      }
    }
    return cursors.values.any((c) => c.cursorBlock < target);
  }

  Future<int> _findStartBlock(
    CitizenBlockRef head,
    BigInt createdAt,
    int epoch,
  ) => firstCitizenBlockAtOrAfter(
    head,
    createdAt,
    _getFinalizedBlockAt,
    _timestamp,
    active: () => _current(epoch),
  );

  Future<int> _timestamp(CitizenBlockRef block) =>
      readCitizenBlockTimestamp(block, _getStorage);

  void _requireBlock(CitizenBlockRef block, int number) {
    if (number < 0 ||
        block.finality != CitizenBlockFinality.finalized ||
        block.number != BigInt.from(number)) {
      throw StateError('SDK 区块与 finalized 请求高度不一致');
    }
  }

  Future<List<wallet_store.Entry>> _readRecords(
    CitizenBlockRef block,
    int time,
    Map<String, String> addresses,
  ) async {
    final facts = await readCitizenWalletEvents(
      block,
      addresses.keys,
      readEvents: _getFinalizedEvents,
      readBody: _getBlockBody,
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
  Future<void>? _txRefreshFlight;

  /// 库变更时执行的重载(通常是页面现成的 `_loadXxx`)。 / Overload executed when the library is changed (usually the ready-made `_loadXxx`) of the page.
  Future<void> onTxRecordsChanged();

  /// 充值写入返回完整行，列表与摘要直接应用，不为同一变化重新读库。 / Recharge writing returns a complete line, and the list and summary are directly applied, and the library is not re-read for the same change.
  void onTopupRecordChanged(TopupChange change) {}

  /// 两处列表与钱包摘要的主动刷新共用后台同步；离线保留已有记录并继续重试。 / The two lists are synchronized with the active refresh of the wallet summary in the shared background; keep the existing records offline and continue to try again.
  Future<void> refreshTxHistory() {
    if (!mounted || _txAutoAccountId == null) return Future<void>.value();
    final active = _txRefreshFlight;
    if (active != null) return active;
    final generation = _txAutoGeneration;
    Future<void> refresh() async {
      try {
        await context.read<WalletTransactionHistoryService>().sync();
      } catch (_) {
        AppLog.d('[TransactionHistory] refresh_failed');
      }
      if (mounted && generation == _txAutoGeneration) {
        await onTxRecordsChanged();
      }
    }

    late final Future<void> task;
    task = refresh().whenComplete(() {
      if (identical(_txRefreshFlight, task)) _txRefreshFlight = null;
    });
    _txRefreshFlight = task;
    return task;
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
    _txRefreshFlight = null;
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
  }

  /// 停止监听并释放定时器；返回值在原生 watcher 真正释放后完成。 / Stop listening and release the timer; the return value is completed after the native watcher is actually released.
  ///
  /// Flutter 的 `dispose` 无法 `await`，可直接发起本方法；UserIsar 全量擦除会通过 / Flutter's `dispose` cannot `await`, and this method can be initiated directly; UserIsar full erasure will pass
  /// 已登记的 lease 再次取得同一个取消 Future 并确定性等待。 / The registered lease obtains the same cancellation Future again and waits for certainty.
  Future<void> stopTxAutoRefresh() {
    _txAutoGeneration++;
    _txRefreshFlight = null;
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
