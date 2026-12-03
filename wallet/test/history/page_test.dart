import 'package:citizen_testing/sdk.dart' show testCitizenNetwork;
import 'package:citizen_sdk/citizen_sdk.dart'
    show CitizenNetwork, citizenCc58FromAccountId;
import 'package:provider/provider.dart';
// 验证交易记录页面。 / Verify the transaction record page.

import 'dart:async';
import 'dart:io';
import 'package:citizen_testing/database.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_wallet/history/item.dart' show LocalTxRecordTile;
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:flutter/material.dart';
import 'package:citizen_testing/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_wallet/history/store.dart' show LocalTxStore;
import 'package:citizen_wallet/history/page.dart'
    show LocalTxRecordDetailPage, TransactionHistoryPage;
import 'package:citizen_wallet/history/service.dart' show TxAutoRefreshMixin;

// 验证本机流水分页、账户切换、充值回执及零远端读取。 / Verify the local flow paging, account switching, top-up receipt and zero remote reading.

wallet_store.Entry _record({String status = LocalTxStore.statusFinalized}) {
  return wallet_store.Entry()
    ..accountId = '0x${'aa' * 32}'
    ..entryKind = 'transfer'
    ..amountDelta = '120'
    ..transferAmount = '120'
    ..fromAddress = 'from_addr'
    ..toAddress = 'wallet_addr'
    ..entryState = status
    ..entrySource = 'chain_event'
    ..blockNumber = 10
    ..blockHash = '0xblock'
    ..eventIndex = 1
    ..createdAt = DateTime(2026, 5, 20, 12).millisecondsSinceEpoch
    ..confirmedAt = status == LocalTxStore.statusFinalized
        ? DateTime(2026, 5, 20, 12, 1).millisecondsSinceEpoch
        : null;
}

void main() {
  useIsolatedIsar();
  testWidgets('奖励没有付款地址时只显示种类和真实记录事实', (tester) async {
    final row = _record()
      ..entryKind = 'reward'
      ..amountDelta = '999900'
      ..transferAmount = null
      ..fromAddress = null
      ..toAddress = null
      ..txHash = null;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('链上发行'), findsNothing);
    expect(find.textContaining('来自：'), findsNothing);
    expect(find.textContaining('去向：'), findsNothing);
    expect(find.text('奖励'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('铸块奖励'), findsOneWidget);
    expect(find.text('链上发行'), findsNothing);
    expect(find.text('付款地址'), findsNothing);
    expect(find.text('转账金额'), findsNothing);
  });
  TopupRecord order() => TopupRecord.signed(
    TopupDraft.create(
      TopupSelection(
        token: 'USDC',
        package: TopupConfig.local().packageById('pkg_10'),
        network: TopupNetwork.base,
      ),
      '0x${'04' * 32}',
    ),
    TopupWallet.id,
    '0x${'01' * 64}',
    now: 1000000,
  );

  const accountA =
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const accountB =
      '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  List<wallet_store.Entry> rows(
    String account, {
    int count = 1,
    int start = 0,
  }) => [
    for (var i = 0; i < count; i++)
      _record()
        ..rowId = start + i + 1
        ..accountId = account,
  ];
  Future<void> settleLocal(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox(),
      ),
    );
    await settleLocal(tester);
  }

  for (final failed in [false, true]) {
    testWidgets('切账户不等待旧首页，迟到${failed ? '错误' : '结果'}不覆盖新账户', (tester) async {
      final held = Completer<List<wallet_store.Entry>>();
      final reads = <String>[];
      Future<List<wallet_store.Entry>> query(
        String account, {
        required int limit,
        required int offset,
      }) {
        reads.add(account);
        return account == accountA ? held.future : Future.value(rows(accountB));
      }

      Widget page(String account) => TestLanguageApp(
        home: TransactionHistoryPage(
          key: const ValueKey('scope'),
          accountAddress: 'synthetic',
          accountId: account,
          queryRecords: query,
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountA),
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountB),
        ),
      );
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      if (failed) {
        held.completeError(StateError('old account failed'));
      } else {
        held.complete(rows(accountA));
      }
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      expect(find.textContaining('加载失败'), findsNothing);
      expect(reads, [accountA, accountB]);
      await closePage(tester);
    });
  }

  for (final paging in [false, true]) {
    testWidgets('旧账户${paging ? '分页' : '窗口刷新'}完成后不混入新账户', (tester) async {
      final held = Completer<List<wallet_store.Entry>>();
      var callsA = 0;
      Future<List<wallet_store.Entry>> query(
        String account, {
        required int limit,
        required int offset,
      }) {
        if (account == accountB) return Future.value(rows(accountB));
        callsA++;
        return callsA == 1
            ? Future.value(rows(accountA, count: paging ? 20 : 1))
            : held.future;
      }

      Widget page(String account) => TestLanguageApp(
        home: TransactionHistoryPage(
          key: const ValueKey('scope'),
          accountAddress: 'synthetic',
          accountId: account,
          queryRecords: query,
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountA),
        ),
      );
      await settleLocal(tester);
      if (paging) {
        final list = tester.widget<ListView>(find.byType(ListView));
        list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      } else {
        unawaited(
          (tester.state(find.byType(TransactionHistoryPage))
                  as TxAutoRefreshMixin)
              .onTxRecordsChanged(),
        );
      }
      await tester.pump();
      expect(callsA, 2);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(accountB),
        ),
      );
      await settleLocal(tester);
      held.complete(rows(accountA, start: 20));
      await settleLocal(tester);
      expect(
        tester
            .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
            .record
            .accountId,
        accountB,
      );
      await closePage(tester);
    });
  }

  testWidgets('读取窗口期间多次变更合并，后续读取取得最新状态', (tester) async {
    final held = Completer<List<wallet_store.Entry>>();
    var calls = 0;
    Future<List<wallet_store.Entry>> query(
      String account, {
      required int limit,
      required int offset,
    }) async {
      calls++;
      if (calls == 2) return held.future;
      return rows(accountA)
        ..single.entryState = calls > 2
            ? LocalTxStore.statusFailed
            : LocalTxStore.statusFinalized;
    }

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: TransactionHistoryPage(
            accountAddress: 'synthetic',
            accountId: accountA,
            queryRecords: query,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    final state =
        tester.state(find.byType(TransactionHistoryPage)) as TxAutoRefreshMixin;
    final first = state.onTxRecordsChanged(),
        second = state.onTxRecordsChanged(),
        third = state.onTxRecordsChanged();
    expect(identical(first, second) && identical(second, third), isTrue);
    expect(calls, 2);
    held.complete(rows(accountA));
    await tester.pump();
    await settleLocal(tester);
    await first;
    expect(calls, 3);
    expect(
      tester
          .widget<LocalTxRecordTile>(find.byType(LocalTxRecordTile))
          .record
          .entryState,
      LocalTxStore.statusFailed,
    );
    await closePage(tester);
  });

  testWidgets('读取窗口期间的充值完整回执直接保留，不再读一次订单', (tester) async {
    final held = Completer<List<wallet_store.Entry>>();
    final value = order(),
        ledger = _record()
          ..rowId = 100
          ..accountId = value.payment.accountId;
    var calls = 0;
    Future<List<wallet_store.Entry>> query(
      String account, {
      required int limit,
      required int offset,
    }) async {
      calls++;
      return calls == 1 ? [ledger] : held.future;
    }

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: TransactionHistoryPage(
            accountAddress: 'synthetic',
            accountId: value.payment.accountId,
            queryRecords: query,
          ),
        ),
      ),
    );
    await settleLocal(tester);
    final refresh =
        (tester.state(find.byType(TransactionHistoryPage))
                as TxAutoRefreshMixin)
            .onTxRecordsChanged();
    await tester.runAsync(() => TopupStore().save(value));
    await tester.pump();
    held.complete([ledger]);
    await settleLocal(tester);
    await refresh;
    expect(find.text('充值 · USDC'), findsOneWidget);
    expect(find.byType(LocalTxRecordTile), findsNWidgets(2));
    expect(calls, 2);
    await closePage(tester);
  });

  testWidgets('本机充值记录浏览和详情零HTTP请求', (tester) async {
    final value = order();
    await tester.runAsync(() => TopupStore().save(value));
    var requests = 0;
    await HttpOverrides.runZoned(
      () async {
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              home: TransactionHistoryPage(
                accountAddress: 'synthetic',
                accountId: value.payment.accountId,
              ),
            ),
          ),
        );
        for (
          var i = 0;
          i < 30 && find.text('充值 · USDC').evaluate().isEmpty;
          i++
        ) {
          await settleLocal(tester);
        }
        expect(find.text('充值 · USDC'), findsOneWidget);
        await tester.tap(find.text('充值 · USDC'));
        await tester.pumpAndSettle();
        expect(find.text('充值订单详情'), findsOneWidget);
        expect(requests, 0);
        await closePage(tester);
      },
      createHttpClient: (_) {
        requests++;
        throw StateError('本机展示不能联网');
      },
    );
  });

  testWidgets('充值详情复用本地快照，创建即显示待付款且不展示恢复秘密', (tester) async {
    final value = order();
    final row = TopupStore.toEntry(value);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('充值订单详情'), findsOneWidget);
    expect(find.text('待支付'), findsOneWidget);
    expect(find.text(value.payment.orderId), findsOneWidget);
    expect(find.text('预计公民币'), findsOneWidget);
    expect(find.text('recovery_token'), findsNothing);
    expect(find.text(value.accountSignature), findsNothing);
    expect(find.text('+0.00'), findsNothing);
    await tester.ensureVisible(find.text('付款人尚未确认'));
    expect(find.text('付款人尚未确认'), findsOneWidget);
  });

  testWidgets('付款验款通过显示已支付，金额不伪造为公民币收入', (tester) async {
    final value = order(),
        p = value.payment,
        payer = '0x${'01' * 20}',
        tx = '0x${'02' * 32}';
    final proof = TopupProof.fromJson({
      'network': p.network.wire,
      'payment_txid': tx,
      'payer_address': payer,
      'asset': p.asset,
      'recv_address': p.recvAddress,
      'pay_amount': p.payAmount,
      'binding_hash': value.binding,
      'block_hash': '0x${'03' * 32}',
      'block_number': 10,
      'block_at': 1000000,
      'transfer_index': 0,
      'checked_at': 1000000,
      'finalized': true,
      'succeeded': true,
    });
    final row = TopupStore.toEntry(
      value.update(
        progress: TopupProgress.paid,
        payer: payer,
        txid: tx,
        wire: 'synthetic original transaction',
        proof: proof,
        requestAt: 1000000,
      ),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.text('已支付'), findsOneWidget);
    expect(find.text('已到账'), findsNothing);
    expect(row.amountDelta, '0');
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('已支付'), findsOneWidget);
    expect(find.text('预计公民币'), findsOneWidget);
    expect(find.text('到账公民币'), findsNothing);
  });
  testWidgets('明确取消和失败不会在详情中误显示付款待核实', (tester) async {
    for (final code in [
      'payment_cancelled',
      'payment_failed',
      'wallet_unauthorized',
    ]) {
      final row = TopupStore.toEntry(order().update(failureCode: code));
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
        ),
      );
      final reason = switch (code) {
        'payment_cancelled' => '本次付款已取消，未上传服务端',
        'wallet_unauthorized' => '钱包授权已失效，请重新发起充值并完成 MetaMask 授权',
        _ => '付款验证失败，未上传服务端',
      };
      expect(find.text('待支付'), findsOneWidget);
      for (final status in ['取消支付', '支付失败', '授权失效']) {
        expect(find.text(status), findsNothing);
      }
      await tester.ensureVisible(find.text(reason));
      expect(find.text(reason), findsOneWidget);
      expect(find.text('付款结果尚未核实，请保留原交易'), findsNothing);
    }
  });
  testWidgets('充值明细损坏时列表和详情显示固定错误且仍有删除入口', (tester) async {
    final row = TopupStore.toEntry(order())..orderData = '{';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.text('记录损坏'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('本地充值记录损坏，不能继续付款'), findsOneWidget);
    expect(find.byTooltip('删除本地记录'), findsOneWidget);
  });

  testWidgets('充值列表打开详情并删除，同一列表立即移除本地订单', (tester) async {
    final store = TopupStore(), value = order();
    await tester.runAsync(() => store.save(value));
    try {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: TransactionHistoryPage(
              accountAddress: 'synthetic',
              accountId: value.payment.accountId,
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 40 && find.text('充值 · USDC').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.text('充值 · USDC'), findsOneWidget);
      await tester.tap(find.text('充值 · USDC'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除本地记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      for (var i = 0; i < 40 && find.text('暂无交易记录').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(find.text('暂无交易记录'), findsOneWidget);
    } finally {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }
  });

  testWidgets('原结果页仅展示本地详情，删除立即退出且不含恢复重付入口', (tester) async {
    final store = TopupStore(), value = order();
    await tester.runAsync(() => store.save(value));
    final rows = await tester.runAsync(
      () => LocalTxStore.queryByAccountId(value.payment.accountId),
    );
    final row = rows!.single;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LocalTxRecordDetailPage(record: row),
                ),
              ),
              child: const Text('打开原订单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开原订单'));
    await tester.pumpAndSettle();
    expect(find.text('待支付'), findsOneWidget);
    expect(find.text('重新付款'), findsNothing);
    await tester.runAsync(() => store.delete(row));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('打开原订单'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('u128真实费用逐分显示，最佳链与预估费用明确标注', (tester) async {
    final pending = _record(status: LocalTxStore.statusInBlock)
      ..entrySource = 'local_submit'
      ..eventIndex = null
      ..feeAmount = '10';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: pending)),
      ),
    );
    expect(find.text('预估手续费'), findsOneWidget);
    expect(find.text('待链上核实'), findsOneWidget);
    expect(find.text('申请转账金额'), findsOneWidget);
    expect(find.text('最佳链已打包，等待最终确认'), findsOneWidget);
    final actual = _record()
      ..entrySource = 'sdk_finalized_event'
      ..feeAmount = '340282366920938463463374607431768211455';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: actual)),
      ),
    );
    expect(find.text('真实手续费'), findsOneWidget);
    expect(
      find.text('3,402,823,669,209,384,634,633,746,074,317,682,114.55 元'),
      findsOneWidget,
    );
    expect(find.text('最终链已确认'), findsOneWidget);
  });

  testWidgets('实际收付款地址只展示一次，净额为负的收款仍标付款地址', (tester) async {
    final row = _record()..amountDelta = '-1';
    final own = citizenCc58FromAccountId(testCitizenNetwork, row.accountId);
    final payer = citizenCc58FromAccountId(
      testCitizenNetwork,
      '0x${'bb' * 32}',
    );
    row
      ..fromAddress = payer
      ..toAddress = own;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('付款地址：'), findsOneWidget);
    expect(find.textContaining('收款地址：'), findsNothing);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('付款地址'), findsOneWidget);
    expect(find.text('收款地址'), findsOneWidget);
    expect(find.text(payer), findsOneWidget);
    expect(find.text(own), findsOneWidget);
    for (final label in ['来源地址', '去向地址', '对方地址']) {
      expect(find.text(label), findsNothing);
    }
    row
      ..fromAddress = own
      ..toAddress = payer;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.textContaining('收款地址：'), findsOneWidget);
  });

  testWidgets('没有实际付款地址的手续费不显示地址占位', (tester) async {
    final row = _record()
      ..entryKind = 'fee'
      ..fromAddress = null
      ..toAddress = null;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: row)),
        ),
      ),
    );
    expect(find.text('手续费'), findsOneWidget);
    expect(find.textContaining('地址'), findsNothing);
    expect(find.textContaining('来自：'), findsNothing);
    expect(find.textContaining('去向：'), findsNothing);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: row)),
      ),
    );
    expect(find.text('手续费'), findsOneWidget);
    expect(find.text('付款地址'), findsNothing);
    expect(find.text('收款地址'), findsNothing);
  });

  testWidgets('收到和发出记录共用条目，SDK业务事件显示中文来源', (tester) async {
    final income = _record()..entrySource = 'sdk_finalized_event';
    final expense = _record()..amountDelta = '-120';
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: Column(
              children: [
                LocalTxRecordTile(record: income),
                LocalTxRecordTile(record: expense),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('+1.20'), findsOneWidget);
    expect(find.text('-1.20'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(home: LocalTxRecordDetailPage(record: income)),
      ),
    );
    expect(find.text('链上事件'), findsOneWidget);
    expect(find.text('sdk_finalized_event'), findsNothing);
  });

  testWidgets('交易记录条目显示 finalized 状态标签', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(body: LocalTxRecordTile(record: _record())),
        ),
      ),
    );

    expect(find.text('转账'), findsOneWidget);
    expect(find.text('已确认'), findsOneWidget);
    expect(find.text('+1.20'), findsOneWidget);
  });

  testWidgets('钱包详情最近记录可显示进入详情箭头', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: LocalTxRecordTile(record: _record(), showChevron: true),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('点击交易记录条目进入交易详情页', (tester) async {
    final record = _record(status: LocalTxStore.statusInBlock);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => LocalTxRecordTile(
                record: record,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => LocalTxRecordDetailPage(record: record),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('转账'));
    await tester.pumpAndSettle();

    expect(find.text('交易详情'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('已出块'), findsNothing);
    expect(find.text('区块号'), findsOneWidget);
  });
}
