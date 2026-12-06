// 本地交易记录及状态存储。 / Local transaction records and status storage.

import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' as wallet_store show WalletCursor, Entry;
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_storage/user.dart' hide Group;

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
        final submitted = await _single(query.entrySourceEqualTo('local_submit'));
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
    final finalized = record.status == CitizenTransactionHistoryStatus.finalizedSuccess ||
        record.status == CitizenTransactionHistoryStatus.finalizedFailed;
    final confirmedAt = finalized ? record.updatedAtMillis.toInt() : null;
    final failure = switch (record.status) {
      CitizenTransactionHistoryStatus.poolRejected => record.poolRejectionReason ?? '交易池拒绝',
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
        final candidates = await isar.collection<wallet_store.Entry>()
            .where().accountIdEqualTo(accountId).filter().txHashEqualTo(hash)
            .findAll();
        final transfers = candidates.where((candidate) =>
            candidate.eventIndex != null && candidate.entryKind == 'transfer' &&
            candidate.entrySource != 'local_submit' &&
            candidate.fromAddress == from && candidate.toAddress == to &&
            candidate.transferAmount == amount).toList();
        if (transfers.length > 1) {
          throw StateError('同一提交匹配多个转账事件');
        }
        event = transfers.singleOrNull;
        if (event == null &&
            record.status == CitizenTransactionHistoryStatus.finalizedFailed) {
          final fees = candidates.where((candidate) =>
              candidate.entryKind == 'fee' &&
              candidate.blockHash == block?.hash &&
              candidate.extrinsicIndex == record.execution?.extrinsicIndex &&
              candidate.eventIndex != null).toList()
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

  /// 读取账户进度；调用方必须再核对导入时间与链身份。 / Read the progress of the account; the caller must check the import time and chain identity again.
  static Future<wallet_store.WalletCursor?> historyCursor(String accountId) =>
      UserIsar.instance.read(
        (isar) => isar
            .collection<wallet_store.WalletCursor>()
            .where()
            .accountIdEqualTo(requireAccountId(accountId))
            .findFirst(),
      );

  /// 同一账户代次只回退一次；已有流水保留，由事件身份保证重读幂等。 / Rewind only once per account generation. Preserve existing history records; event identity makes rereads idempotent.
  static Future<wallet_store.WalletCursor> upgradeHistoryCursor(
    wallet_store.WalletCursor cursor,
  ) => UserIsar.instance.writeTxn((isar) async {
    final current = await isar.collection<wallet_store.WalletCursor>().get(
      cursor.rowId,
    );
    if (current == null ||
        current.accountId != cursor.accountId ||
        current.genesisHash != cursor.genesisHash ||
        current.createdAt != cursor.createdAt ||
        current.startBlock != cursor.startBlock) {
      throw StateError('补扫账户代次已变化');
    }
    if (current.eventVersion == 0) {
      current.cursorBlock = current.startBlock - 1;
      current.eventVersion = 1;
      await isar.collection<wallet_store.WalletCursor>().put(current);
    } else if (current.eventVersion != 1) {
      throw StateError('不支持的钱包事件处理版本');
    }
    return current;
  });

  /// 初始起点必须已由账户导入时间和 verified Timestamp.Now 确定。 / The initial starting point must be determined by the account import time and verified Timestamp.Now.
  static Future<void> insertHistoryCursor(wallet_store.WalletCursor cursor) =>
      UserIsar.instance.writeTxn((isar) async {
        final existing = await isar
            .collection<wallet_store.WalletCursor>()
            .where()
            .accountIdEqualTo(requireAccountId(cursor.accountId))
            .findFirst();
        if (existing != null) throw StateError('账户进度已存在，拒绝覆盖');
        if (cursor.startBlock < 1 ||
            cursor.cursorBlock != cursor.startBlock - 1) {
          throw StateError('账户进度起点无效');
        }
        await isar.collection<wallet_store.WalletCursor>().put(cursor);
      });

  /// 全块记录和所有参与账户的进度在同一事务内提交；任一步失败整体回滚。 / Commit the entire block's records and progress for all participating accounts in the same transaction; any failure rolls back the whole transaction.
  static Future<void> commitHistoryBlock({
    required int blockNumber,
    required List<wallet_store.WalletCursor> cursors,
    required List<wallet_store.Entry> records,
  }) async {
    final changed = <wallet_store.Entry>[];
    await UserIsar.instance.writeTxn((isar) async {
      final owners = <String>{};
      for (final cursor in cursors) {
        final current = await isar.collection<wallet_store.WalletCursor>().get(
          cursor.rowId,
        );
        if (current == null ||
            current.accountId != cursor.accountId ||
            current.createdAt != cursor.createdAt ||
            current.genesisHash != cursor.genesisHash ||
            current.cursorBlock != blockNumber - 1 ||
            current.eventVersion != cursor.eventVersion) {
          throw StateError('账户进度已变化，拒绝过期投影');
        }
        owners.add(current.accountId);
      }
      for (final record in records) {
        if (!owners.contains(record.accountId) ||
            record.blockNumber != blockNumber ||
            record.entryState != statusFinalized) {
          throw StateError('业务事件与提交范围不一致');
        }
        await _upsertEventInTxn(isar, record, changed);
      }
      for (final cursor in cursors) {
        // 只修改从事务中读取的新对象，回滚不能污染调用方内存中的游标。 / Only modify the new object read from the transaction, and the rollback should not pollute the cursor in the caller's memory.
        final current = (await isar.collection<wallet_store.WalletCursor>().get(
          cursor.rowId,
        ))!;
        current.cursorBlock = blockNumber;
        await isar.collection<wallet_store.WalletCursor>().put(current);
      }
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

  /// 删除某个账户的 CitizenApp 业务交易记录。 / Delete the CitizenApp business transaction record of an account.
  /// SDK execution history 由 CitizenSDK 自己的删除和擦除合同管理。 / SDK execution history is managed by CitizenSDK's own deletion and erasure contract.
  static Future<void> deleteWalletLocalHistory(String accountId) async {
    final normalizedAccountId = requireAccountId(accountId);
    await UserIsar.instance.writeTxn((isar) async {
      await isar
          .collection<wallet_store.Entry>()
          .filter()
          .accountIdEqualTo(normalizedAccountId)
          .deleteAll();
      await isar
          .collection<wallet_store.WalletCursor>()
          .where()
          .accountIdEqualTo(normalizedAccountId)
          .deleteAll();
    });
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
