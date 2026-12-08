// 验证本地交易记录状态。 / Verify the status of local transaction records.

import 'package:citizen_testing/sdk.dart' show testCitizenNetwork;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' show UserIsar;
import 'package:citizen_storage/user.dart'
    as wallet_store
    show WalletCursor, Entry;
import 'package:citizen_wallet/history/store.dart' show LocalTxStore;
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/database.dart';

// 验证流水账户可见性、事件方向和SDK执行关联及状态投影。 / Verify the visibility of the flow account, the direction of the event and the SDK execution association and the state projection.

void main() {
  useIsolatedIsar();

  const fromAccountId =
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const fromAddress = 'from-wallet';
  const toAddress = 'to-wallet';

  CitizenTransactionHistoryRecord execution({
    String txHash = '0xabc',
    String executionId = 'execution-1',
    String? callHash,
    CitizenTransactionHistoryStatus status =
        CitizenTransactionHistoryStatus.pending,
    String? blockHash,
    int? blockNumber,
    int? extrinsicIndex,
    String? failReason,
  }) {
    final inBlock = status == CitizenTransactionHistoryStatus.inBlock;
    final block = blockHash == null
        ? null
        : CitizenBlockRef(
            hash: blockHash,
            number: BigInt.from(blockNumber ?? 0),
            finality: inBlock
                ? CitizenBlockFinality.best
                : CitizenBlockFinality.finalized,
          );
    return CitizenTransactionHistoryRecord(
      executionId: executionId,
      sourceAccountId: fromAccountId,
      callDataHash: callHash ?? '0x${'11' * 32}',
      transactionHash: txHash,
      status: status,
      block: block,
      execution: block == null || extrinsicIndex == null
          ? null
          : CitizenExecution(
              status: status == CitizenTransactionHistoryStatus.finalizedFailed
                  ? CitizenExecutionStatus.failed
                  : CitizenExecutionStatus.success,
              block: block,
              extrinsicIndex: extrinsicIndex,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
      replacementHash: null,
      createdAtMillis: BigInt.one,
      updatedAtMillis: BigInt.from(2),
      poolRejectionReason: failReason,
    );
  }

  test('收付款地址取真实双方，净余额因费用为负也不改变收款方向', () {
    final owner = citizenCc58FromAccountId(testCitizenNetwork, fromAccountId);
    final peer = citizenCc58FromAccountId(testCitizenNetwork, '0x${'bb' * 32}');
    final incoming = wallet_store.Entry()
      ..accountId = fromAccountId
      ..fromAddress = peer
      ..toAddress = owner
      ..amountDelta = '-1';
    expect(incoming.peerAddress(testCitizenNetwork), peer);
    incoming
      ..fromAddress = owner
      ..toAddress = peer;
    expect(incoming.peerAddress(testCitizenNetwork), peer);
  });

  // 只使用合成账户和金额，覆盖接入前后的同表数据及账户隔离。 / Only use synthetic accounts and amounts, covering the same table data and account isolation before and after access.
  wallet_store.Entry historicalRow(
    String source,
    int timestamp, {
    String? accountId,
  }) {
    final owner = accountId ?? fromAccountId;
    return wallet_store.Entry()
      ..accountId = owner
      ..blockHash = '0x11'
      ..eventIndex = timestamp
      ..entryKind = 'transfer'
      ..amountDelta = '100'
      ..entrySource = source
      ..entryState = LocalTxStore.statusFinalized
      ..createdAt = timestamp;
  }

  test('既有收款按账户可见，分页、单条查询与总数使用同一范围', () async {
    final rows = [
      historicalRow('chain_event', 1),
      historicalRow('resync', 2),
      historicalRow('sdk_finalized_event', 3),
      historicalRow('local_submit', 4),
    ];
    for (final row in rows) {
      await LocalTxStore.upsert(row);
    }
    const other =
        '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    await LocalTxStore.upsert(
      historicalRow('chain_event', 5, accountId: other),
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 4);
    expect(await LocalTxStore.countByAccountId(other), 1);
    expect(
      (await LocalTxStore.queryByAccountId(
        fromAccountId,
        offset: 1,
        limit: 2,
      )).map((row) => row.entrySource),
      ['sdk_finalized_event', 'resync'],
    );
    expect(
      await LocalTxStore.queryByAccountId(fromAccountId, offset: 4),
      isEmpty,
    );
    for (final row in rows) {
      expect((await LocalTxStore.readEntry(row.rowId))?.rowId, row.rowId);
    }
    expect(await LocalTxStore.readEntry(-1), isNull);
  });

  test('恢复旧记录可见性不会授予其 SDK 状态更新权限', () async {
    for (final source in [
      'chain_event',
      'sdk_finalized_event',
      'local_submit',
    ]) {
      final row = historicalRow(source, 1)
        ..txHash = '0xabc'
        ..entryState = LocalTxStore.statusPending
        ..executionId = source == 'local_submit' ? '' : 'execution-1'
        ..callHash = source == 'local_submit' ? '' : '0x${'11' * 32}';
      await LocalTxStore.upsert(row);
      await LocalTxStore.applyExecution(
        execution(
          status: CitizenTransactionHistoryStatus.finalizedSuccess,
          txHash: '0xabc',
          executionId: row.executionId!,
          callHash: row.callHash!,
        ),
      );
      expect(
        (await LocalTxStore.readEntry(row.rowId))?.entryState,
        LocalTxStore.statusPending,
      );
    }
  });

  Future<void> insert({String txHash = '0xabc'}) => LocalTxStore.applyExecution(
    execution(txHash: txHash),
    amountFen: BigInt.from(100),
    fromAddress: fromAddress,
    toAddress: toAddress,
    txNote: '备注',
  );

  test('App 业务字段与 SDK execution/hash 关联后只保留一条记录', () async {
    await insert();

    final records = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(records, hasLength(1));
    final record = records.single;
    expect(record.executionId, 'execution-1');
    expect(record.callHash, '0x${'11' * 32}');
    expect(record.txHash, '0xabc');
    expect(record.transferAmount, '100');
    expect(record.feeAmount, isNull);
    expect(record.amountDelta, '0');
    expect(record.txNote, '备注');
    expect(record.entryState, LocalTxStore.statusPending);
  });

  test('inBlock 和 finalized 只投影 SDK 事实，原主键不变', () async {
    await insert();
    final before = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).single.rowId;

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.inBlock,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'22' * 32}',
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusInBlock,
    );

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'22' * 32}',
        blockNumber: 9,
        extrinsicIndex: 2,
      ),
    );
    final after = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(after.rowId, before);
    expect(after.entryState, LocalTxStore.statusFinalized);
    expect(after.blockNumber, 9);
    expect(after.extrinsicIndex, 2);
  });

  test('SDK 交易池拒绝只更新失败展示，不丢失业务字段', () async {
    await insert(txHash: '0xdef');
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.poolRejected,
        txHash: '0xdef',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        failReason: 'pool rejected',
      ),
    );

    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.entryState, LocalTxStore.statusFailed);
    expect(record.failReason, 'pool rejected');
    expect(record.executionId, 'execution-1');
    expect(record.transferAmount, '100');
  });

  test('拒绝 executionId 或 callDataHash 不匹配的 SDK 状态投影', () async {
    await insert();

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'other-execution',
        callHash: '0x${'11' * 32}',
      ),
    );
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.poolRejected,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'22' * 32}',
        failReason: 'must-not-apply',
      ),
    );

    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.entryState, LocalTxStore.statusPending);
    expect(record.failReason, isNull);
  });

  test('finalized 业务事件合并后保留原主键 且不覆盖 SDK 状态', () async {
    await insert();
    final rowId = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).single.rowId;

    await LocalTxStore.upsertBlockTransferEvent(
      accountId: fromAccountId,
      entryState: LocalTxStore.statusFinalized,
      amountDelta: '-110',
      transferAmount: '100',
      feeAmount: '10',
      fromAddress: fromAddress,
      toAddress: toAddress,
      blockNumber: 10,
      blockHash: '0x${'33' * 32}',
      eventIndex: 4,
      extrinsicIndex: 2,
      txHash: '0xabc',
    );

    final records = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(records, hasLength(1));
    expect(records.single.rowId, rowId);
    expect(records.single.executionId, 'execution-1');
    expect(records.single.entryState, LocalTxStore.statusPending);

    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedSuccess,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'33' * 32}',
        blockNumber: 10,
        extrinsicIndex: 2,
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusFinalized,
    );
  });

  Future<void> event({String hash = '0xabc', int index = 4}) =>
      LocalTxStore.upsertBlockTransferEvent(
        accountId: fromAccountId,
        entryState: LocalTxStore.statusFinalized,
        txHash: hash,
        amountDelta: '-110',
        transferAmount: '100',
        feeAmount: '10',
        fromAddress: fromAddress,
        toAddress: toAddress,
        blockNumber: 10,
        blockHash: '0x33',
        eventIndex: index,
        extrinsicIndex: 2,
      );

  test('不同哈希的同金额转账保留两条，重放同一事件不重复', () async {
    await insert();
    await event(hash: '0xdef');
    await event(hash: '0xdef');
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.txHash).toSet(), {'0xabc', '0xdef'});
  });

  test('事件先到再本机提交保留已验证费用，预估不能覆盖真实费用', () async {
    await event();
    await insert();
    await event();
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(1));
    expect(rows.single.txHash, '0xabc');
    expect(rows.single.amountDelta, '-110');
    expect(rows.single.feeAmount, '10');
    expect(rows.single.entryState, LocalTxStore.statusPending);
  });

  test('同一 extrinsic 的第二个独立事件不能覆盖已关联事件', () async {
    await insert();
    await event(index: 4);
    await event(index: 5);
    await event(index: 5);
    final rows = await LocalTxStore.queryByAccountId(fromAccountId);
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.eventIndex).toSet(), {4, 5});
  });

  CitizenWalletStateAccount historyAccount([String id = fromAccountId]) =>
      CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.cold,
        walletIndex: 0,
        accountIndex: null,
        accountId: id,
        cc58Address: 'synthetic',
        name: '',
        createdAtMillis: BigInt.one,
        isDefault: true,
      );

  CitizenBlockRef historyBlock(int height, {String? hash}) => CitizenBlockRef(
    number: BigInt.from(height),
    hash: hash ?? '0x${'33' * 32}',
    finality: CitizenBlockFinality.finalized,
  );

  Future<void> commit(
    CitizenBlockRef block,
    List<wallet_store.Entry> rows, {
    List<CitizenWalletStateAccount>? accounts,
    bool Function()? active,
  }) => LocalTxStore.commitHistoryBlock(
    block: block,
    genesisHash: '0x00',
    accounts: accounts ?? [historyAccount()],
    records: rows,
    active: active,
  );

  test('奖励事件重复读取幂等，账户和事件序号分别隔离', () async {
    final other = '0x${'bb' * 32}';
    final block = historyBlock(110);
    final accounts = [historyAccount(), historyAccount(other)];
    wallet_store.Entry reward(int index, [String? account]) =>
        historicalRow('sdk_finalized_event', index, accountId: account)
          ..entryKind = 'reward'
          ..blockNumber = 110
          ..blockHash = block.hash;
    final rows = [reward(1), reward(2), reward(1, other)];
    await commit(block, rows, accounts: accounts);
    final ids = (await LocalTxStore.queryByAccountId(
      fromAccountId,
    )).map((r) => r.rowId).toSet();
    await commit(block, [
      reward(1),
      reward(2),
      reward(1, other),
    ], accounts: accounts);
    expect(
      (await LocalTxStore.queryByAccountId(
        fromAccountId,
      )).map((r) => r.rowId).toSet(),
      ids,
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 2);
    expect(await LocalTxStore.countByAccountId(other), 1);
  });

  test('单块允许跳高，旧结果不倒退，同高冲突被拒绝', () async {
    await commit(historyBlock(100), []);
    final head = historyBlock(110, hash: '0x${'44' * 32}');
    await commit(head, []);
    await commit(historyBlock(100), []);
    final marker = (await LocalTxStore.historyCursor(fromAccountId))!;
    expect(marker.cursorBlock, 110);
    expect(marker.blockHash, head.hash);
    await expectLater(commit(historyBlock(110), []), throwsStateError);
  });

  test('老标记未含块哈希时，首次读取当前块且不清流水', () async {
    final block = historyBlock(110);
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<wallet_store.WalletCursor>().put(
        wallet_store.WalletCursor()
          ..accountId = fromAccountId
          ..createdAt = 1
          ..genesisHash = '0x00'
          ..cursorBlock = 110,
      );
    });
    await LocalTxStore.upsert(historicalRow('sdk_finalized_event', 1));
    final unread = await LocalTxStore.unreadHistoryAccounts(
      block: block,
      genesisHash: '0x00',
      accounts: [historyAccount()],
    );
    expect(unread, hasLength(1));
    await commit(block, []);
    expect(
      (await LocalTxStore.historyCursor(fromAccountId))!.blockHash,
      block.hash,
    );
    expect(await LocalTxStore.countByAccountId(fromAccountId), 1);
  });

  test('块内第二条越界记录使流水和标记一起回滚', () async {
    final block = historyBlock(110);
    final valid = historicalRow('sdk_finalized_event', 10000)
      ..blockNumber = 110
      ..blockHash = block.hash;
    final invalid = historicalRow('sdk_finalized_event', 10001)
      ..blockNumber = 111
      ..blockHash = block.hash;
    await expectLater(commit(block, [valid, invalid]), throwsStateError);
    expect(await LocalTxStore.countByAccountId(fromAccountId), 0);
    expect(await LocalTxStore.historyCursor(fromAccountId), isNull);
  });

  test('账户离开以后收到的结果不写入', () async {
    await commit(historyBlock(110), [], active: () => false);
    expect(await LocalTxStore.historyCursor(fromAccountId), isNull);
  });

  test('失败交易的收费事实原子合并，但不代替 SDK 推进执行状态', () async {
    await insert();
    final fee = wallet_store.Entry()
      ..accountId = fromAccountId
      ..txHash = '0xabc'
      ..entryKind = 'fee'
      ..entrySource = 'sdk_finalized_event'
      ..entryState = LocalTxStore.statusFinalized
      ..amountDelta = '-10'
      ..feeAmount = '10'
      ..blockNumber = 10
      ..blockHash = '0x${'33' * 32}'
      ..eventIndex = 4
      ..extrinsicIndex = 2
      ..failReason = '链上执行失败'
      ..createdAt = 1000;
    await commit(historyBlock(10), [fee]);
    final record = (await LocalTxStore.queryByAccountId(fromAccountId)).single;
    expect(record.txHash, '0xabc');
    expect(record.amountDelta, '-10');
    expect(record.feeAmount, '10');
    expect(record.entryState, LocalTxStore.statusPending);
    expect((await LocalTxStore.historyCursor(fromAccountId))!.cursorBlock, 10);
    await LocalTxStore.applyExecution(
      execution(
        status: CitizenTransactionHistoryStatus.finalizedFailed,
        txHash: '0xabc',
        executionId: 'execution-1',
        callHash: '0x${'11' * 32}',
        blockHash: '0x${'33' * 32}',
        blockNumber: 10,
        extrinsicIndex: 2,
      ),
    );
    expect(
      (await LocalTxStore.queryByAccountId(fromAccountId)).single.entryState,
      LocalTxStore.statusFailed,
    );
  });
}
