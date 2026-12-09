// 管理交易记录的读取、同步、存储和展示，并核验充值最终到账。

import 'dart:async';

import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_storage/user.dart'
    as wallet_store
    show Entry, WalletCursor;
import 'package:citizen_system/format.dart' show formatMillisFull;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_topup/page.dart';
import 'package:citizen_topup/store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:isar_community/isar.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

/// 聊天转账卡片携带的链上定位与本金，不包含钱包的本机行 ID。 / A chat transfer card carries its chain reference and principal without the local wallet row ID.
final class WalletTransferReference {
  WalletTransferReference({
    required this.genesisHash,
    required this.txHash,
    required this.payerAccount,
    required this.recipientAccount,
    required this.amountFen,
  }) {
    if (![
          genesisHash,
          txHash,
          payerAccount,
          recipientAccount,
        ].every(isCitizenAccountId) ||
        amountFen <= BigInt.zero ||
        amountFen.bitLength > 128) {
      throw const FormatException('链上转账引用不合法');
    }
  }

  final String genesisHash;
  final String txHash;
  final String payerAccount;
  final String recipientAccount;
  final BigInt amountFen;

  @override
  bool operator ==(Object other) =>
      other is WalletTransferReference &&
      other.genesisHash == genesisHash &&
      other.txHash == txHash &&
      other.payerAccount == payerAccount &&
      other.recipientAccount == recipientAccount &&
      other.amountFen == amountFen;

  @override
  int get hashCode => Object.hash(
    genesisHash,
    txHash,
    payerAccount,
    recipientAccount,
    amountFen,
  );
}

// 持久化本机账户业务流水，以真实事件关联SDK执行状态。 / Persistent the local account business flow and associate the SDK execution status with real events.

/// 本机钱包交易流水存储服务。 / Local wallet transaction flow storage service.
///
/// 这里保存的是“钱包进入本机 App 之后”的余额变化流水。 / What is saved here is the balance change flow of "after the wallet enters the local app".
/// 链上账户唯一性用account_id，流水用真实提交/事件自然字段定位，不保存拼接键。 / The uniqueness of the on-chain account is account_id, and the flow is located with the real submission/event natural field, and the splicing key is not saved.
class LocalTxStore {
  static const String statusPending = 'pending';
  static const String statusInBlock = 'inBlock';
  static const String statusFinalized = 'finalized';
  static const String statusFailed = 'failed';

  static String requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }

  static String normalizeBlockHash(String blockHash) {
    return blockHash.startsWith('0x')
        ? blockHash.toLowerCase()
        : '0x${blockHash.toLowerCase()}';
  }

  /// 写入或替换一条交易流水。 / Write or replace a transaction flow.
  static Future<void> upsert(wallet_store.Entry entity) async {
    entity.accountId = requireAccountId(entity.accountId);
    await UserIsar.instance.writeTxn((isar) async {
      final existing =
          entity.entrySource == 'local_submit' && entity.txHash != null
          ? await _submit(isar, entity.accountId, entity.txHash!)
          : await _event(
              isar,
              entity.accountId,
              entity.blockHash,
              entity.eventIndex,
            );
      if (existing != null) entity.rowId = existing.rowId;
      await isar.collection<wallet_store.Entry>().put(entity);
    });
  }

  /// 查询某个钱包的交易流水（按本机记录时间倒序）。 / Query the transaction flow of a wallet (in reverse order according to the local record time).
  /// 记录来源只描述写入路径，不能作为展示门禁；SDK execution 校验仅用于状态更新。 / The record source only describes the write path and cannot be used as a display access control; SDK execution check is only used for status updates.
  static Future<List<wallet_store.Entry>> queryByAccountId(
    String accountId, {
    int limit = 20,
    int offset = 0,
  }) async {
    final normalizedAccountId = requireAccountId(accountId);
    return UserIsar.instance.read((isar) async {
      return isar
          .collection<wallet_store.Entry>()
          .where()
          .accountIdEqualTo(normalizedAccountId)
          .sortByCreatedAtDesc()
          .offset(offset)
          .limit(limit)
          .findAll();
    });
  }

  /// 查询某个钱包最近 N 条记录。 / Query the latest N records of a wallet.
  static Future<List<wallet_store.Entry>> queryRecentByAccountId(
    String accountId, {
    int limit = 5,
  }) async {
    return queryByAccountId(accountId, limit: limit);
  }

  /// 单条本机记录直接使用Isar原主键，不生成第二个业务标识。 / A single local record directly uses the original primary key of Isar and does not generate a second business identification.
  static Future<wallet_store.Entry?> readEntry(int rowId) => UserIsar.instance
      .read((isar) => isar.collection<wallet_store.Entry>().get(rowId));

  /// 付款端优先读取原提交记录，其余情况只使用已验证的链上流水。 / Prefer the original submission on the payer, otherwise use verified on-chain entries.
  static Future<wallet_store.Entry?> readTransfer(
    WalletTransferReference transfer, {
    required CitizenNetwork network,
    required bool isPayer,
  }) async {
    if (network.genesisHash.toLowerCase() != transfer.genesisHash) return null;
    final from = citizenCc58FromAccountId(network, transfer.payerAccount);
    final to = citizenCc58FromAccountId(network, transfer.recipientAccount);
    return UserIsar.instance.read((isar) async {
      final query = isar
          .collection<wallet_store.Entry>()
          .where()
          .accountIdEqualTo(
            isPayer ? transfer.payerAccount : transfer.recipientAccount,
          )
          .filter()
          .txHashEqualTo(transfer.txHash)
          .entryKindEqualTo('transfer')
          .fromAddressEqualTo(from)
          .toAddressEqualTo(to)
          .transferAmountEqualTo(transfer.amountFen.toString());
      if (isPayer) {
        final submitted = await _single(
          query.entrySourceEqualTo('local_submit'),
        );
        if (submitted != null) return submitted;
      }
      return _single(
        query
            .entrySourceEqualTo('sdk_finalized_event')
            .entryStateEqualTo(statusFinalized),
      );
    });
  }

  static Future<wallet_store.Entry?> _single(
    QueryBuilder<wallet_store.Entry, wallet_store.Entry, QAfterFilterCondition>
    query,
  ) async {
    final rows = await query.limit(2).findAll();
    if (rows.length > 1) throw StateError('交易自然身份重复，拒绝猜测合并');
    return rows.singleOrNull;
  }

  static Future<wallet_store.Entry?> _submit(
    Isar isar,
    String accountId,
    String txHash,
  ) => _single(
    isar
        .collection<wallet_store.Entry>()
        .where()
        .accountIdEqualTo(requireAccountId(accountId))
        .filter()
        .txHashEqualTo(txHash.toLowerCase())
        .entrySourceEqualTo('local_submit'),
  );

  static Future<wallet_store.Entry?> _event(
    Isar isar,
    String accountId,
    String? blockHash,
    int? eventIndex,
  ) {
    if (blockHash == null ||
        blockHash.isEmpty ||
        eventIndex == null ||
        eventIndex < 0) {
      throw const FormatException('交易事件缺少真实区块和事件定位');
    }
    return _single(
      isar
          .collection<wallet_store.Entry>()
          .where()
          .accountIdEqualTo(requireAccountId(accountId))
          .filter()
          .blockHashEqualTo(normalizeBlockHash(blockHash))
          .eventIndexEqualTo(eventIndex),
    );
  }

  /// SDK history 决定本机提交状态。只有本次付款表单可以补入产品字段。 / SDK history determines the submission status of the machine. Only this payment form can be supplemented in the product field.
  /// 本金和费用造成的实际余额变化只由 finalized 事件确认。 / The actual balance change caused by the principal and expenses can only be confirmed by the finalized event.
  /// 返回是否已存有匹配该 SDK 执行的本机提交记录。 / Returns whether the matching SDK execution has a saved local submission row.
  static Future<bool> applyExecution(
    CitizenTransactionHistoryRecord record, {
    BigInt? amountFen,
    String? fromAddress,
    String? toAddress,
    String? txNote,
  }) async {
    final accountId = requireAccountId(record.sourceAccountId);
    final hash = record.transactionHash.toLowerCase();
    final state = switch (record.status) {
      CitizenTransactionHistoryStatus.pending => statusPending,
      CitizenTransactionHistoryStatus.inBlock => statusInBlock,
      CitizenTransactionHistoryStatus.poolRejected ||
      CitizenTransactionHistoryStatus.finalizedFailed => statusFailed,
      CitizenTransactionHistoryStatus.finalizedSuccess => statusFinalized,
    };
    final block = record.execution?.block ?? record.block;
    final finalized =
        record.status == CitizenTransactionHistoryStatus.finalizedSuccess ||
        record.status == CitizenTransactionHistoryStatus.finalizedFailed;
    final confirmedAt = finalized ? record.updatedAtMillis.toInt() : null;
    final failure = switch (record.status) {
      CitizenTransactionHistoryStatus.poolRejected =>
        record.poolRejectionReason ?? '交易池拒绝',
      CitizenTransactionHistoryStatus.finalizedFailed => '链上执行失败',
      _ => null,
    };
    return UserIsar.instance.writeTxn((isar) async {
      var row = await _submit(isar, accountId, hash);
      if (row != null) {
        if (!_matchesSdkExecution(
          row,
          record.executionId,
          record.callDataHash,
        )) {
          return false;
        }
        if ((row.entryState == statusFinalized && state != statusFinalized) ||
            (row.entryState == statusFailed &&
                (state == statusPending || state == statusInBlock))) {
          return true;
        }
      }
      if (row == null &&
          (amountFen == null ||
              fromAddress == null ||
              toAddress == null ||
              record.executionId.isEmpty ||
              record.callDataHash.isEmpty)) {
        return false;
      }

      final existing = row;
      final from = existing?.fromAddress ?? fromAddress;
      final to = existing?.toAddress ?? toAddress;
      final amount = existing?.transferAmount ?? amountFen?.toString();
      wallet_store.Entry? event;
      if (row?.eventIndex == null) {
        final candidates = await isar
            .collection<wallet_store.Entry>()
            .where()
            .accountIdEqualTo(accountId)
            .filter()
            .txHashEqualTo(hash)
            .findAll();
        final transfers = candidates
            .where(
              (candidate) =>
                  candidate.eventIndex != null &&
                  candidate.entryKind == 'transfer' &&
                  candidate.entrySource != 'local_submit' &&
                  candidate.fromAddress == from &&
                  candidate.toAddress == to &&
                  candidate.transferAmount == amount,
            )
            .toList();
        if (transfers.length > 1) {
          throw StateError('同一提交匹配多个转账事件');
        }
        event = transfers.singleOrNull;
        if (event == null &&
            record.status == CitizenTransactionHistoryStatus.finalizedFailed) {
          final fees =
              candidates
                  .where(
                    (candidate) =>
                        candidate.entryKind == 'fee' &&
                        candidate.blockHash == block?.hash &&
                        candidate.extrinsicIndex ==
                            record.execution?.extrinsicIndex &&
                        candidate.eventIndex != null,
                  )
                  .toList()
                ..sort((a, b) => a.eventIndex!.compareTo(b.eventIndex!));
          event = fees.firstOrNull;
        }
      }

      if (row == null) {
        row = event ?? wallet_store.Entry();
        row
          ..accountId = accountId
          ..entryKind = 'transfer'
          ..amountDelta = event?.amountDelta ?? '0'
          ..feeAmount = event?.feeAmount
          ..transferAmount = amount
          ..fromAddress = from
          ..toAddress = to
          ..txNote = _mergeRemark(event?.txNote, txNote)
          ..entrySource = 'local_submit'
          ..txHash = hash
          ..executionId = record.executionId
          ..callHash = record.callDataHash
          ..createdAt = record.createdAtMillis.toInt();
      } else if (event != null) {
        _attachEvent(row, event);
        await isar.collection<wallet_store.Entry>().delete(event.rowId);
      }

      // 最佳链状态可退回 pending。已附加的 finalized 事件锚始终保留。 / The best chain status can be returned to pending. The attached finalized event anchor is always retained.
      final blockHash = row.eventIndex != null ? row.blockHash : block?.hash;
      final blockNumber = row.eventIndex != null
          ? row.blockNumber
          : finalized
          ? block?.number.toInt()
          : null;
      final index = row.eventIndex != null
          ? row.extrinsicIndex
          : record.execution?.extrinsicIndex;
      if (existing != null &&
          event == null &&
          row.entryState == state &&
          row.blockHash == blockHash &&
          row.blockNumber == blockNumber &&
          row.extrinsicIndex == index &&
          row.confirmedAt == confirmedAt &&
          row.failReason == failure) {
        return true;
      }
      row
        ..entryState = state
        ..blockHash = blockHash
        ..blockNumber = blockNumber
        ..extrinsicIndex = index
        ..confirmedAt = confirmedAt
        ..failReason = failure;
      await isar.collection<wallet_store.Entry>().put(row);
      return true;
    });
  }

  static void _attachEvent(wallet_store.Entry row, wallet_store.Entry event) {
    row
      ..blockNumber = event.blockNumber
      ..blockHash = event.blockHash
      ..eventIndex = event.eventIndex
      ..extrinsicIndex = event.extrinsicIndex
      ..feeAmount = event.feeAmount
      ..amountDelta = event.amountDelta
      ..txNote = _mergeRemark(event.txNote, row.txNote);
  }

  /// 写入一个经过验证的 finalized 业务事件；精确交易哈希用于关联本机提交。 / Write a verified finalized business event; the precise transaction hash is used to associate the local submission.
  /// SDK execution 状态只由 SDK history 推进，业务事件仅补全展示字段。 / The SDK execution status is only promoted by SDK history, and business events only complete the display field.
  static Future<void> upsertBlockTransferEvent({
    required String accountId,
    required String entryState,
    required String amountDelta,
    required String transferAmount,
    required String fromAddress,
    required String toAddress,
    required int blockNumber,
    required String blockHash,
    required int eventIndex,
    int? extrinsicIndex,
    int? confirmedAt,
    String? txNote,
    String? feeAmount,
    String? txHash,
  }) async {
    if (entryState != statusFinalized) {
      throw ArgumentError('业务事件必须来自 finalized 区块');
    }
    final time = confirmedAt ?? DateTime.now().millisecondsSinceEpoch;
    final row = wallet_store.Entry()
      ..accountId = requireAccountId(accountId)
      ..entryKind = 'transfer'
      ..amountDelta = amountDelta
      ..transferAmount = transferAmount
      ..feeAmount = feeAmount
      ..fromAddress = fromAddress
      ..toAddress = toAddress
      ..blockNumber = blockNumber
      ..blockHash = normalizeBlockHash(blockHash)
      ..eventIndex = eventIndex
      ..extrinsicIndex = extrinsicIndex
      ..txNote = txNote
      ..txHash = txHash?.toLowerCase()
      ..entryState = statusFinalized
      ..entrySource = 'sdk_finalized_event'
      ..createdAt = time
      ..confirmedAt = time;
    final changed = <wallet_store.Entry>[];
    await UserIsar.instance.writeTxn(
      (isar) => _upsertEventInTxn(isar, row, changed),
    );
    for (final order in changed) {
      TopupStore.publish(order);
    }
  }

  static Future<void> _upsertEventInTxn(
    Isar isar,
    wallet_store.Entry incoming, [
    List<wallet_store.Entry>? changed,
  ]) async {
    final hash = incoming.txHash;
    if (hash != null && incoming.entryKind == 'transfer') {
      final orders = await isar
          .collection<wallet_store.Entry>()
          .where()
          .accountIdEqualTo(incoming.accountId)
          .filter()
          .entryKindEqualTo('topup')
          .txHashEqualTo(hash)
          .limit(2)
          .findAll();
      if (orders.length > 1) throw StateError('到账交易匹配多个充值订单');
      final order = orders.singleOrNull;
      if (order != null) {
        if (!TopupStore.matchesPayment(order, incoming)) {
          throw StateError('充值到账事件与订单不一致');
        }
        if (order.blockHash != incoming.blockHash ||
            order.eventIndex != incoming.eventIndex) {
          TopupStore.attachPayment(order, incoming);
          await isar.collection<wallet_store.Entry>().put(order);
          changed?.add(order);
        }
        return;
      }
    }
    final existing = await _event(
      isar,
      incoming.accountId,
      incoming.blockHash,
      incoming.eventIndex,
    );
    final submitted = hash == null
        ? null
        : await _submit(isar, incoming.accountId, hash);
    // 同一提交只吸收一条业务事件，额外实扣和独立本金仍保留自己的事件身份。 / Only one business event is absorbed in the same submission, and the additional actual deduction and independent principal still retain its own event identity.
    final matchesSubmit =
        submitted != null &&
        submitted.executionId?.isNotEmpty == true &&
        submitted.callHash?.isNotEmpty == true &&
        (submitted.eventIndex == null ||
            (submitted.eventIndex == incoming.eventIndex &&
                submitted.blockHash == incoming.blockHash)) &&
        (incoming.entryKind == 'fee'
            ? incoming.failReason != null
            : submitted.fromAddress == incoming.fromAddress &&
                  submitted.toAddress == incoming.toAddress &&
                  submitted.transferAmount == incoming.transferAmount);
    if (matchesSubmit) {
      _attachEvent(submitted, incoming);
      await isar.collection<wallet_store.Entry>().put(submitted);
      if (existing != null && existing.rowId != submitted.rowId) {
        await isar.collection<wallet_store.Entry>().delete(existing.rowId);
      }
    } else {
      if (existing != null) {
        incoming.rowId = existing.rowId;
        incoming.createdAt = existing.createdAt;
      }
      await isar.collection<wallet_store.Entry>().put(incoming);
    }
  }

  /// 读取最后一次成功处理的最终块。
  static Future<wallet_store.WalletCursor?> historyCursor(String accountId) =>
      UserIsar.instance.read(
        (isar) => isar.collection<wallet_store.WalletCursor>().getByAccountId(
          requireAccountId(accountId),
        ),
      );

  static bool _newHistoryBlock(
    wallet_store.WalletCursor? current,
    CitizenWalletStateAccount account,
    String genesisHash,
    CitizenBlockRef block,
  ) {
    if (current == null ||
        current.blockHash == null ||
        current.createdAt != account.createdAtMillis.toInt() ||
        current.genesisHash != genesisHash) {
      return true;
    }
    if (current.cursorBlock == block.number.toInt() &&
        current.blockHash != block.hash) {
      throw StateError('这一高度的最终块哈希不一致');
    }
    return current.cursorBlock < block.number.toInt();
  }

  static Future<List<CitizenWalletStateAccount>> unreadHistoryAccounts({
    required CitizenBlockRef block,
    required String genesisHash,
    required List<CitizenWalletStateAccount> accounts,
  }) => UserIsar.instance.read((isar) async {
    final cursors = isar.collection<wallet_store.WalletCursor>();
    return [
      for (final account in accounts)
        if (_newHistoryBlock(
          await cursors.where().accountIdEqualTo(account.accountId).findFirst(),
          account,
          genesisHash,
          block,
        ))
          account,
    ];
  });

  /// 只提交本次读取的最终块；流水与读取标记共用同一事务。
  static Future<void> commitHistoryBlock({
    required CitizenBlockRef block,
    required String genesisHash,
    required List<CitizenWalletStateAccount> accounts,
    required List<wallet_store.Entry> records,
    bool Function()? active,
  }) async {
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('钱包流水需要已验证的最终块');
    }
    final changed = <wallet_store.Entry>[];
    await UserIsar.instance.writeTxn((isar) async {
      if (active?.call() == false) return;
      final cursors = isar.collection<wallet_store.WalletCursor>();
      final owners = {
        for (final account in accounts) account.accountId: account,
      };
      final markers = <String, wallet_store.WalletCursor>{};
      for (final account in accounts) {
        final current = await cursors
            .where()
            .accountIdEqualTo(account.accountId)
            .findFirst();
        if (_newHistoryBlock(current, account, genesisHash, block)) {
          markers[account.accountId] = (current ?? wallet_store.WalletCursor())
            ..accountId = account.accountId
            ..createdAt = account.createdAtMillis.toInt()
            ..genesisHash = genesisHash
            ..cursorBlock = block.number.toInt()
            ..blockHash = block.hash;
        }
      }
      for (final record in records) {
        if (!owners.containsKey(record.accountId) ||
            record.blockNumber != block.number.toInt() ||
            record.blockHash != block.hash ||
            record.entryState != statusFinalized) {
          throw StateError('业务事件与提交范围不一致');
        }
        if (markers.containsKey(record.accountId)) {
          await _upsertEventInTxn(isar, record, changed);
        }
      }
      await cursors.putAll(markers.values.toList(growable: false));
      if (active?.call() == false) throw StateError('钱包刷新请求已失效');
    });
    for (final order in changed) {
      TopupStore.publish(order);
    }
  }

  /// 监听某账户交易记录的任何变更。SDK history 和 finalized 业务投影把记录 / Listen to any changes in the transaction record of an account. SDK history and finalized business projection record
  /// 写成 finalized 后即触发,供交易列表页响应式重刷(见 TxAutoRefreshMixin), / Triggered after being written as finalized, for responsive re-brushing of the transaction list page (see TxAutoRefreshMixin),
  /// 取代"提交后延时 N 秒盲刷"。 / Replace "Delay N seconds blind brush after submission".
  ///
  /// 返回的句柄已经在任何异步 `db()` / watcher 创建前同步登记到 [UserIsar]； / The returned handle has been synchronously registered to [UserIsar] before creating any asynchronous `db()` / watcher;
  /// 应用锁擦除会主动取消并等待它真实释放，禁止原生 watcher 晚到挂回已关闭的库。 / The application lock erasure will actively cancel and wait for it to be released for real, and prohibit the native watcher from hanging back to the closed library late.
  static LocalTxAccountChangeSubscription listenAccountChanges(
    String accountId,
    void Function() onChanged, {
    int? rowId,
    String? txHash,
    void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    final normalizedAccountId = requireAccountId(accountId);
    return LocalTxAccountChangeSubscription._listen(
      accountId: normalizedAccountId,
      rowId: rowId,
      txHash: txHash,
      onChanged: onChanged,
      onError: onError,
    );
  }

  static String? _mergeRemark(String? incoming, String? existing) {
    final normalized = incoming == null || incoming.isEmpty ? null : incoming;
    return normalized ?? existing;
  }

  /// SDK execution_id 与 opaque callData hash 必须同时匹配本地业务记录； / SDK execution_id and opaque callData hash must match the local business record at the same time;
  /// 仅碰巧相同的账户/交易哈希不得推进另一条业务记录的展示状态。 / Only the same account/transaction hash may not promote the display status of another business record.
  static bool _matchesSdkExecution(
    wallet_store.Entry entity,
    String executionId,
    String callHash,
  ) {
    return entity.entrySource == 'local_submit' &&
        executionId.isNotEmpty &&
        callHash.isNotEmpty &&
        entity.executionId == executionId &&
        entity.callHash?.toLowerCase() == callHash.toLowerCase();
  }

  /// 清空所有 CitizenApp 业务交易记录。 / Clear all CitizenApp business transaction records.
  static Future<void> clearAllWalletLocalHistory() async {
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<wallet_store.Entry>().clear();
      await isar.collection<wallet_store.WalletCursor>().clear();
    });
  }

  /// 查询某个钱包的交易总数。 / Query the total number of transactions in a wallet.
  static Future<int> countByAccountId(String accountId) async {
    final normalizedAccountId = requireAccountId(accountId);
    return UserIsar.instance.read((isar) async {
      return isar
          .collection<wallet_store.Entry>()
          .where()
          .accountIdEqualTo(normalizedAccountId)
          .count();
    });
  }
}

/// 交易流水 watcher 的可等待生命周期句柄。 / The trading water watcher can wait for the lifecycle handle.
///
/// 取得 UserIsar lease、启动 watcher、取消 subscription 和释放 lease 被收敛为一个 / Obtaining UserIsar lease, starting watcher, canceling subscription and releasing lease are converged into one
/// 状态机。取消请求先同步落位，再等待尚未完成的启动；因此即使关闭发生在 `db()` 等待 / State machine. Cancel the request synchronously settles first, and then waits for the unfinished startup; therefore, even if the shutdown occurs in `db()` waiting
/// 期间，启动路径也不会在关闭请求之后重新挂上 watcher。 / During this period, the boot path will not re-hang the watcher after closing the request.
class LocalTxAccountChangeSubscription {
  LocalTxAccountChangeSubscription._();

  IsarConsumerLease? _lease;
  StreamSubscription<void>? _subscription;
  Future<void>? _startup;
  final Completer<void> _startupAssigned = Completer<void>();
  Future<_LocalTxCancellationOutcome>? _cancelInFlight;
  bool _cancelRequested = false;

  @visibleForTesting
  static Future<void> Function(StreamSubscription<void> subscription)?
  debugCancelSubscription;

  static LocalTxAccountChangeSubscription _listen({
    required String accountId,
    required int? rowId,
    required String? txHash,
    required void Function() onChanged,
    required void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    final listener = LocalTxAccountChangeSubscription._();
    final callbackZone = Zone.current;

    // 必须先同步登记 lease；登记失败时尚未开始任何 db() 或 watcher 工作。 / The lease must be registered synchronously first; no db() or watcher work has been started when the registration fails.
    listener._lease = UserIsar.instance.registerExternalConsumer(
      listener.cancel,
    );
    if (listener._cancelRequested) {
      listener._startup = Future<void>.value();
    } else {
      // 原生 watcher 的启动与取消属于资源生命周期，不能被 UI 的 fake-async/页面 / The startup and cancellation of the native watcher belongs to the resource lifecycle and cannot be fake-async/page of UI.
      // Zone 暂停；事件回调再显式送回调用方 Zone，保持 Flutter 状态更新边界不变。 / Zone pauses; the event callback is explicitly sent back to the caller Zone, and the Flutter status update boundary remains unchanged.
      listener._startup = Zone.root.run(
        () => listener._start(
          accountId: accountId,
          rowId: rowId,
          txHash: txHash,
          onChanged: onChanged,
          onError: onError,
          callbackZone: callbackZone,
        ),
      );
    }
    listener._startupAssigned.complete();
    return listener;
  }

  void _reportError(
    Object error,
    StackTrace stackTrace,
    void Function(Object error, StackTrace stackTrace)? onError,
    Zone callbackZone,
  ) {
    final callback = onError;
    if (callback == null) {
      callbackZone.handleUncaughtError(error, stackTrace);
      return;
    }
    callbackZone.runGuarded(() => callback(error, stackTrace));
  }

  Future<void> _cancelSubscriptionAfterStartupFailure() async {
    final subscription = _subscription;
    if (subscription == null) {
      _releaseLease();
      return;
    }
    await _cancelNativeSubscription(subscription);
    _subscription = null;
    _releaseLease();
  }

  Future<void> _start({
    required String accountId,
    required int? rowId,
    required String? txHash,
    required void Function() onChanged,
    required void Function(Object error, StackTrace stackTrace)? onError,
    required Zone callbackZone,
  }) async {
    try {
      final isar = await UserIsar.instance.db();
      if (_cancelRequested) return;

      final entries = isar.collection<wallet_store.Entry>();
      final changes = rowId == null
          ? entries
                .where()
                .accountIdEqualTo(accountId)
                .filter()
                .not()
                .entryKindEqualTo('topup')
                .optional(
                  txHash != null,
                  (query) => query.txHashEqualTo(txHash),
                )
                .watchLazy(fireImmediately: txHash != null)
          : entries.watchObjectLazy(rowId, fireImmediately: true);
      final subscription = changes.listen(
        (_) => callbackZone.runGuarded(onChanged),
      );
      _subscription = subscription;

      // 覆盖 lease 已取得、subscription 尚未赋值时收到关闭请求的竞态。 / Cover the race in which a close request arrives after acquiring the lease but before assigning the subscription.
      if (_cancelRequested) {
        await _cancelNativeSubscription(subscription);
        _subscription = null;
      }
    } catch (error, stackTrace) {
      try {
        // 清理失败时故意保留 subscription 与 lease，让 UserIsar 擦除可见失败并可重试。 / When the cleanup fails, deliberately keep the subscription and lease, so that UserIsar can erase the visible failure and try again.
        await _cancelSubscriptionAfterStartupFailure();
      } catch (cleanupError, cleanupStackTrace) {
        _reportError(cleanupError, cleanupStackTrace, onError, callbackZone);
      }

      if (!_cancelRequested) {
        _reportError(error, stackTrace, onError, callbackZone);
      }
    }
  }

  /// 幂等且 single-flight：仅在启动任务和原生 subscription 均真实结束后释放 lease。 / Idempotent and single-flight: release the lease only after both the startup task and the native subscription have actually ended.
  Future<void> cancel() {
    _cancelRequested = true;
    var task = _cancelInFlight;
    if (task == null) {
      late final Future<_LocalTxCancellationOutcome> created;
      created = Zone.root.run(() async {
        try {
          await _cancel();
          return const _LocalTxCancellationOutcome.success();
        } on Object catch (error, stackTrace) {
          return _LocalTxCancellationOutcome.failure(error, stackTrace);
        }
      });
      _cancelInFlight = created;
      task = created;
      // created 永不以 error 完成，因此 root Zone 没有可泄漏的未观察异常。 / Created is never completed with error, so there is no unobserved exception that can be leaked in the root Zone.
      unawaited(
        created.then<void>((_) {
          if (identical(_cancelInFlight, created)) _cancelInFlight = null;
        }),
      );
    }
    // 每个调用者在自己的 Zone 解包同一 outcome，保留原始堆栈并让失败可见。 / Each caller unpacks the same outcome in his Zone, keeping the original stack and making the failure visible.
    return task.then<void>((outcome) {
      final error = outcome.error;
      if (error != null) {
        Error.throwWithStackTrace(error, outcome.stackTrace!);
      }
    });
  }

  Future<void> _cancel() async {
    await _startupAssigned.future;
    await _startup;
    final subscription = _subscription;
    if (subscription != null) {
      await _cancelNativeSubscription(subscription);
      _subscription = null;
    }
    _releaseLease();
  }

  static Future<void> _cancelNativeSubscription(
    StreamSubscription<void> subscription,
  ) {
    final testCancel = debugCancelSubscription;
    return testCancel?.call(subscription) ?? subscription.cancel();
  }

  void _releaseLease() {
    final lease = _lease;
    if (lease == null) return;
    lease.release();
    _lease = null;
  }
}

class _LocalTxCancellationOutcome {
  const _LocalTxCancellationOutcome.success() : error = null, stackTrace = null;

  const _LocalTxCancellationOutcome.failure(this.error, this.stackTrace);

  final Object? error;
  final StackTrace? stackTrace;
}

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
    Future<CitizenBlockRef> Function(BigInt number)? getFinalizedBlockAt,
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
       _getFinalizedBlockAt = getFinalizedBlockAt ?? chain?.getFinalizedBlockAt,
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
  final Future<CitizenBlockRef> Function(BigInt)? _getFinalizedBlockAt;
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
    final diagnosticSdk = sdk is CitizenSdk && sdk.transferDiagnosticsEnabled
        ? sdk
        : null;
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
        final timer = diagnosticSdk != null ? (Stopwatch()..start()) : null;
        final fields =
            'execution_id=${record.executionId} '
            'tx_hash=${record.transactionHash} status=${record.status.name}';
        diagnosticSdk?.traceTransfer(
          transfer.transferId,
          'dart_history_projection_start',
          fields,
        );
        var saved = false;
        try {
          await LocalTxStore.applyExecution(
            record,
            amountFen: transfer.amountFen,
            fromAddress: transfer.payerAddress,
            toAddress: transfer.recipientAddress,
            txNote: transfer.remark,
          );
          saved = true;
        } on Object {
          AppLog.d('[TransactionHistory] submission_projection_failed');
        } finally {
          if (timer != null) {
            diagnosticSdk?.traceTransfer(
              transfer.transferId,
              'dart_history_projection_end',
              '$fields success=$saved elapsed_us=${timer.elapsedMicroseconds}',
            );
          }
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

    diagnosticSdk?.traceTransfer(
      transfer.transferId,
      'dart_history_subscribe_start',
    );
    final subscription = sdk
        .watchOnchainTransfer(transfer)
        .asyncMap(save)
        .listen(
          (_) {},
          onError: (Object _) =>
              AppLog.d('[TransactionHistory] submission_watch_failed'),
        );
    diagnosticSdk?.traceTransfer(
      transfer.transferId,
      'dart_history_subscribe_end',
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

  /// 按原单定位核实公民链最终块，即使实时流水已越过该高度也可查到。
  /// Verify the exact finalized block even if live wallet history has advanced.
  Future<wallet_store.Entry?> readIncomingTransfer(
    String accountId,
    String transactionHash,
    int height,
  ) async {
    final network = _network;
    final locate = _getFinalizedBlockAt;
    if (network == null || locate == null) throw StateError('未配置钱包到账查询');
    final block = await locate(BigInt.from(height));
    if (block.finality != CitizenBlockFinality.finalized ||
        block.number != BigInt.from(height)) {
      throw StateError('到账交易须位于指定最终块');
    }
    final time = await _share(
      _timeInFlight,
      block.hash,
      () => readCitizenBlockTimestamp(block, _getStorage),
    );
    final rows = await _readRecords(block, time, {
      accountId: citizenCc58FromAccountId(network, accountId),
    });
    return rows
        .where(
          (row) =>
              row.entryKind == 'transfer' &&
              row.txHash == transactionHash &&
              row.accountId == accountId &&
              row.amountDelta == row.transferAmount &&
              BigInt.parse(row.amountDelta) > BigInt.zero,
        )
        .singleOrNull;
  }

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

// 展示本机交易流水行及可选的详情导航箭头。 / Display the local transaction line and optional detailed navigation arrows.

class LocalTxRecordTile extends StatelessWidget {
  const LocalTxRecordTile({
    super.key,
    required this.record,
    this.onTap,
    this.showChevron = false,
  });

  final wallet_store.Entry record;
  final VoidCallback? onTap;

  /// 钱包详情页最近记录需要显式展示进入详情的箭头；完整列表保持原布局。 / The recent record of the wallet details page needs to explicitly display the arrow to enter the details; the complete list maintains the original layout.
  final bool showChevron;

  BigInt get _amountDeltaFen =>
      hasVerifiedDelta(record) ? BigInt.parse(record.amountDelta) : BigInt.zero;
  bool get _isExpense => _amountDeltaFen < BigInt.zero;
  bool get _isIncome => _amountDeltaFen > BigInt.zero;

  Color get _iconColor {
    if (_isExpense) return AppTheme.danger;
    if (_isIncome) return AppTheme.primary;
    return AppTheme.textTertiary;
  }

  Color get _iconBgColor {
    if (_isExpense) return AppTheme.danger.withAlpha(20);
    if (_isIncome) return AppTheme.success.withAlpha(20);
    return AppTheme.surfaceElevated;
  }

  IconData get _icon {
    switch (record.entryKind) {
      case 'topup':
        return Icons.account_balance_wallet_outlined;
      case 'reward':
        return Icons.token;
      case 'interest':
        return Icons.account_balance;
      case 'issuance':
        return Icons.gavel;
      case 'fee':
        return Icons.receipt_long;
      case 'burn':
        return Icons.delete_forever;
      case 'multisig_transfer':
        return Icons.groups_2_outlined;
      default:
        return _isExpense ? Icons.arrow_upward : Icons.arrow_downward;
    }
  }

  @override
  Widget build(BuildContext context) {
    TopupRecord? topup;
    if (record.entryKind == 'topup') {
      try {
        topup = TopupStore.fromEntry(record);
      } on Object {
        /* 损坏明细保持可见，不能触发付款。 / The details of the damage remain visible and cannot trigger the payment. */
      }
    }
    final label = topup == null
        ? businessTypeLabel(record.entryKind)
        : '充值 · ${topup.payment.token}';
    // 用真实付款方判断地址角色，手续费导致净额为负时仍保持付款/收款事实。 / Derive the address role from the actual payer, independently of net fees.
    String? addressLine;
    if (record.fromAddress?.isNotEmpty == true) {
      final network = context.read<CitizenNetwork>();
      final address = record.peerAddress(network);
      if (address?.isNotEmpty == true) {
        final strings = Language.of(context);
        final isPayer =
            record.fromAddress ==
            citizenCc58FromAccountId(network, record.accountId);
        final displayAddress = shortAddress(address!);
        addressLine = isPayer
            ? strings.recipientAddressValue(displayAddress)
            : strings.payerAddressValue(displayAddress);
      }
    }
    final timeStr = formatMillis(record.confirmedAt ?? record.createdAt);

    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        radius: AppLayout.scaled(context, 18),
        backgroundColor: _iconBgColor,
        child: Icon(
          _icon,
          size: AppLayout.scaled(context, 18),
          color: _iconColor,
        ),
      ),
      title: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 15),
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(width: AppLayout.scaled(context, 6)),
          WalletTransactionStatusBadge(
            status: record.entryState,
            label: recordStatusLabel(record),
          ),
        ],
      ),
      subtitle: Text(
        record.entryKind == 'topup' && topup == null
            ? Language.of(context).localOrderDetailsAre((timeStr).toString())
            : topup == null
            ? (addressLine == null ? timeStr : '$addressLine\n$timeStr')
            : '${topup.payment.network.label}\n$timeStr',
        style: TextStyle(fontSize: AppLayout.scaled(context, 12), height: 1.5),
      ),
      isThreeLine:
          topup != null || addressLine != null || record.entryKind == 'topup',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            record.entryKind == 'topup' && topup == null
                ? '-'
                : topup == null
                ? recordDeltaLabel(record) ?? '—'
                : topupPaymentLabel(topup),
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 15),
              fontWeight: FontWeight.w700,
              color: _iconColor,
            ),
          ),
          if (showChevron) ...[
            SizedBox(width: AppLayout.scaled(context, 4)),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaled(context, 20),
              color: AppTheme.textTertiary,
            ),
          ],
        ],
      ),
    );
  }
}

/// 钱包流水与聊天转账共用同一个状态标记。 / Wallet history and chat transfers use the same status badge.
class WalletTransactionStatusBadge extends StatelessWidget {
  const WalletTransactionStatusBadge({
    super.key,
    required this.status,
    this.label,
  });

  final String status;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final color = statusColor(status);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 4),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(30),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(4)),
      ),
      child: Text(
        label ?? statusLabel(status),
        softWrap: false,
        style: TextStyle(
          fontSize: AppLayout.scaled(context, 10),
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

// 统一格式化交易类型、地址、精确金额和执行状态。 / Uniformly format the transaction type, address, exact amount and execution status.

// 流水列表与详情共用原格式化实现，资金仍使用整数分。 / The flow list and details are shared in the original formatting, and the funds still use integer points.
String businessTypeLabel(String type) {
  switch (type) {
    case 'topup':
      return '充值';
    case 'transfer':
      return '转账';
    case 'fee':
      return '手续费';
    case 'reward':
      return '奖励';
    case 'interest':
      return '利息';
    case 'issuance':
      return '增发';
    case 'burn':
      return '资金销毁';
    case 'multisig_transfer':
      return '多签转账';
    default:
      return type;
  }
}

String sourceLabel(String source) {
  switch (source) {
    case 'topup_order':
      return '本地充值订单';
    case 'local_submit':
      return '本机发起';
    case 'chain_event':
    case 'sdk_finalized_event':
      return '链上事件';
    case 'resync':
      return '后台补同步';
    default:
      return source;
  }
}

String statusLabel(String status) {
  switch (status) {
    case LocalTxStore.statusPending:
    case LocalTxStore.statusInBlock:
      return '待确认';
    case LocalTxStore.statusFinalized:
      return '已确认';
    case LocalTxStore.statusFailed:
      return '失败';
    default:
      return status;
  }
}

Color statusColor(String status) {
  switch (status) {
    case LocalTxStore.statusPending:
    case LocalTxStore.statusInBlock:
      return AppTheme.warning;
    case LocalTxStore.statusFinalized:
      return AppTheme.success;
    case LocalTxStore.statusFailed:
      return AppTheme.danger;
    default:
      return AppTheme.textTertiary;
  }
}

String pad(int n) => n.toString().padLeft(2, '0');

String formatMillis(int millis) {
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
}


String shortAddress(String? address) {
  if (address == null || address.length <= 12) return address ?? '-';
  return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
}

// ─── 交易记录列表项 ────────────────────────────────────────── / ─── Transaction record list ────────────────────────────────────

/// 本机提交要等同一笔链事件到达后才能展示实际余额变化。 / This machine submission can only show the actual balance change after the same chain event arrives.
bool hasVerifiedDelta(Entry row) =>
    row.entrySource != 'local_submit' || row.eventIndex != null;

String? recordDeltaLabel(Entry row) {
  if (!hasVerifiedDelta(row)) return null;
  final amount = BigInt.parse(row.amountDelta);
  return '${amount.isNegative ? '-' : '+'}${formatFen(amount.abs())}';
}

/// 付款与到账分别使用已确认和已完成。 / Payment confirmation and deposit completion are separate.
String recordStatusLabel(Entry row) {
  if (row.entryKind != 'topup') return statusLabel(row.entryState);
  final TopupRecord record;
  try {
    record = TopupStore.fromEntry(row);
  } on Object {
    return '记录损坏';
  }
  return topupRecordStatusLabel(record);
}

/// 充值状态使用同一显示规则；取消与失败事实仅在详情说明中保留。 / The three business statuses use the same display rule; the cancellation and failure facts are only kept in the detailed description.
Color recordStatusColor(Entry row) => statusColor(row.entryState);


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
      if (record != null) {
        return LocalTxRecordDetailPage(record: record, refreshOnOpen: false);
      }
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
