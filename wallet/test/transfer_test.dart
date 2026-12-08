// 验证交易页面、账户切换及输入框布局。 / Verify the transaction page, account switching and input box layout.

import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_chain/progress.dart' show ChainProgressBanner;
import 'package:citizen_personal/accounts.dart' show PersonalAccountEntryCard;

import 'dart:async';
import 'dart:typed_data';

import 'package:provider/provider.dart';
import '../../system/test/sdk.dart';
import '../../storage/test/database.dart';
import 'package:citizen_wallet/history.dart'
    show LocalTxStore, WalletTransactionHistoryService;
import 'package:citizen_wallet/view.dart' show PaymentAccountSelection;

import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import '../../system/test/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_wallet/transfer.dart'
    show
        OnchainPaymentPanel,
        TransactionTabPage,
        showOnchainTransferDialog,
        OnchainPaymentStep,
        onchainPaymentFailureText,
        onchainTransactionFeedback,
        transactionFieldDecoration;
import 'package:citizen_system/scan.dart';

WalletTransactionHistoryService _quietRefreshFixture() =>
    WalletTransactionHistoryService(
      network: testCitizenNetwork,
      events: const Stream.empty(),
      getFinalizedHead: () async => CitizenBlockRef(
        hash: '0x${'11' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      ),
      getWalletState: () => testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: CitizenWalletInitializationState.empty,
          cleanupPending: false,
          revision: BigInt.zero,
          hotProfile: null,
          accounts: const [],
        ),
      ),
    );

void main() {
  group('transaction_tab_page_test', _registerPage);
  group('交易失败文案', _registerFailureText);
  group('原生转账会话', _registerNativeTransfer);
  group('transaction_field_decoration_test', _registerFields);
  group('transaction_dialog_test', _registerDialog);
}

// 验证转账步骤反馈、单笔状态回读及键盘和表单交互。 / Verify the feedback of transfer steps, single-stroke status rereading, and keyboard and form interaction.

const _walletAAccountId =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _walletBAccountId =
    '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

CitizenTransactionHistoryRecord _feedbackRecord(
  CitizenTransactionHistoryStatus status, {
  String executionId = 'feedback-prepared',
}) {
  final finalized =
      status == CitizenTransactionHistoryStatus.finalizedSuccess ||
      status == CitizenTransactionHistoryStatus.finalizedFailed;
  final block = CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: finalized
        ? CitizenBlockFinality.finalized
        : CitizenBlockFinality.best,
  );
  return CitizenTransactionHistoryRecord(
    executionId: executionId,
    sourceAccountId: _walletAAccountId,
    callDataHash: '0x${'22' * 32}',
    transactionHash: '0x${'33' * 32}',
    status: status,
    block: block,
    execution: finalized
        ? CitizenExecution(
            status: status == CitizenTransactionHistoryStatus.finalizedSuccess
                ? CitizenExecutionStatus.success
                : CitizenExecutionStatus.failed,
            block: block,
            extrinsicIndex: 0,
            dispatchVariant: null,
            palletIndex: null,
            errorIndex: null,
          )
        : null,
    replacementHash: null,
    createdAtMillis: BigInt.one,
    updatedAtMillis: BigInt.two,
    poolRejectionReason: status == CitizenTransactionHistoryStatus.poolRejected
        ? 'invalid'
        : null,
  );
}

CitizenWalletStateAccount _wallet({
  required int index,
  required String name,
  required String address,
  required String accountId,
}) {
  return CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: index,
    accountIndex: index,
    name: name,
    cc58Address: address,
    accountId: accountId,
    createdAtMillis: BigInt.from(index),
    isDefault: true,
  );
}

wallet_store.Entry _tx({
  required int eventIndex,
  required String fromAddress,
  required String accountId,
  required String amountDelta,
  required String status,
}) {
  return wallet_store.Entry()
    ..accountId = LocalTxStore.requireAccountId(accountId)
    ..entryKind = 'transfer'
    ..amountDelta = amountDelta
    ..transferAmount = amountDelta.replaceFirst('-', '')
    ..fromAddress = fromAddress
    ..toAddress = 'counterparty'
    ..entryState = status
    ..entrySource = 'test'
    ..createdAt = eventIndex
    ..blockHash = '0x11'
    ..eventIndex = eventIndex;
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
}

void _registerNativeTransfer() {
  useIsolatedIsar();

  test('冷签只回传当前 SDK 会话的响应，继续同一笔交易', () async {
    const id = 'one-transfer';
    final payer = Uint8List(32);
    final call = Uint8List(32);
    final pending = CitizenTransactionExternalSigningPending(
      executionId: id,
      sourceAccountId: payer,
      callDataHash: call,
      qrRequest: 'review-qr',
      expiresAt: DateTime.utc(2026, 12, 7),
    );
    final done = CitizenTransactionExecutionCompleted(
      executionId: id,
      sourceAccountId: payer,
      callDataHash: call,
      transactionHash: Uint8List(32),
      resolution: CitizenTransactionResolution.poolRejected,
      execution: null,
      poolRejectionReason: 'fixture',
      replacementHash: null,
    );
    var responses = 0;
    final sdk = TestOnchainTransfers(
      confirm: (_) async => pending,
      consume: (executionId, response) async {
        expect((executionId, response), (id, 'signature-qr'));
        responses++;
        return done;
      },
    );
    final result = await completeCitizenTransaction(
      await sdk.confirmOnchainTransfer(id),
      requestResponse: (request) async {
        expect(request.executionId, id);
        expect(request.qrRequest, 'review-qr');
        return 'signature-qr';
      },
      consumeResponse: sdk.consumePreparedTransactionQrResponse,
      cancelExecution: sdk.cancelPreparedTransactionExecution,
    );
    expect(result, same(done));
    expect(sdk.confirmed, [id]);
    expect(responses, 1);
    expect(sdk.qrCancelled, isEmpty);
  });

  for (final confirmed in [false, true]) {
    testWidgets('SDK 预览只请求一次，确认=$confirmed 只交付会话 ID', (tester) async {
      const recipient = 'w5Bc7ma8qUcECfQDJmRyQM2wGmga5XSYtz7DvEengQ86xBWrT';
      const address = '0x6D66a0cB155051055F3FB3Cc73d9230D3Fb4D5B5';
      final execution = Completer<CitizenTransactionExecution>();
      final sdk = TestOnchainTransfers(
        preview: (draft) async => CitizenOnchainTransferPreview(
          transferId: 'feedback-prepared',
          genesisHash: '0x${'00' * 32}',
          payerAccountId: draft.sourceAccountId,
          payerAddress: 'wallet_a',
          recipientAccountId: _walletBAccountId,
          recipientAddress: recipient,
          amountFen: draft.amountFen,
          feeFen: BigInt.from(154),
          balanceFen: BigInt.from(10000),
          existentialDepositFen: BigInt.from(135),
          remark: draft.remark,
          callDataHash: '0x${'22' * 32}',
        ),
        confirm: (_) => execution.future,
      );
      final history = _quietRefreshFixture();
      await tester.pumpWidget(
        Provider<WalletTransactionHistoryService>.value(
          value: history,
          child: TestLanguageApp(
            theme: AppTheme.lightTheme,
            home: OnchainPaymentPanel(
              title: '交易',
              transfers: sdk,
              currentWalletLoader: () async => _wallet(
                index: 0,
                name: '测试钱包',
                address: 'wallet_a',
                accountId: _walletAAccountId,
              ),
              balanceLoader: (_) async => BigInt.from(10000),
              localRecordsLoader: (_, {limit = 100}) async => const [],
            ),
          ),
        ),
      );
      await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));
      final block = CitizenBlockRef(
        hash: _walletAAccountId,
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      );
      tester
          .widget<ChainProgressBanner>(find.byType(ChainProgressBanner))
          .onProgressChanged
          ?.call(
            CitizenChainSyncStatus(
              peerCount: BigInt.one,
              isSyncing: false,
              isUsable: true,
              best: block,
              finalized: block,
            ),
          );
      await tester.pump();
      await tester.enterText(find.byType(TextField).at(0), address);
      await tester.enterText(find.byType(TextField).at(1), '2.03');
      final submit = find.widgetWithText(FilledButton, '签名交易');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await _pumpUntilFound(tester, find.text('确认交易'));
      expect(sdk.drafts.single.sourceAccountId, _walletAAccountId);
      expect(sdk.drafts.single.address, address);
      expect(sdk.drafts.single.amountFen, BigInt.from(203));
      expect(sdk.confirmed, isEmpty);
      expect(find.text('以太坊地址：$address'), findsOneWidget);
      expect(find.text('收款账户：$recipient'), findsOneWidget);
      expect(find.text('预估手续费：1.54 GMB'), findsOneWidget);
      try {
        if (confirmed) {
          final confirm = find.widgetWithText(FilledButton, '确认');
          await tester.ensureVisible(confirm);
          await tester.tap(confirm);
          final signing = find.widgetWithText(FilledButton, '签名中');
          await _pumpUntilFound(tester, signing);
          expect(sdk.confirmed, ['feedback-prepared']);
          expect(tester.widget<FilledButton>(signing).onPressed, isNull);
        } else {
          await tester.tap(find.widgetWithText(TextButton, '取消'));
        }
      } finally {
        if (sdk.confirmed.isNotEmpty) {
          execution.completeError(
            const CitizenSdkException(
              code: CitizenSdkErrorCode.authenticationCancelled,
              message: '测试原生授权取消',
            ),
          );
        }
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(history.stop);
      }
      expect(sdk.drafts, hasLength(1));
      expect(sdk.cancelled, ['feedback-prepared']);
      expect(sdk.confirmed, hasLength(confirmed ? 1 : 0));
    });
  }
}

void _registerPage() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();

  testWidgets('交易 Tab 可独立构建并展示个人多签入口', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: TransactionTabPage(
          currentWalletLoader: () async => null,
          localRecordsLoader: (_, {limit = 100}) async => const [],
          balanceLoader: (_) async => BigInt.zero,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ChainProgressBanner), findsOneWidget);
    expect(find.byType(PersonalAccountEntryCard), findsOneWidget);
    expect(find.byTooltip('扫码填入收款地址'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('执行网络异常按本次SDK终态反馈，未知状态不假报成功或失败', () {
    for (final (status, prefix, success) in [
      (CitizenTransactionHistoryStatus.finalizedSuccess, '交易已完成', true),
      (CitizenTransactionHistoryStatus.finalizedFailed, '交易已最终失败', false),
      (CitizenTransactionHistoryStatus.poolRejected, '交易池已拒绝', false),
      (CitizenTransactionHistoryStatus.pending, '交易结果待确认', false),
      (CitizenTransactionHistoryStatus.inBlock, '交易结果待确认', false),
    ]) {
      for (final step in [
        OnchainPaymentStep.execution,
        OnchainPaymentStep.externalSignature,
      ]) {
        final result = onchainTransactionFeedback(
          step: step,
          record: _feedbackRecord(status),
          errorCode: CitizenSdkErrorCode.network,
        )!;
        expect(result.message, startsWith(prefix));
        expect(result.succeeded, success);
      }
    }
    for (final code in [
      CitizenSdkErrorCode.network,
      CitizenSdkErrorCode.unavailable,
      CitizenSdkErrorCode.notReady,
      CitizenSdkErrorCode.timeout,
    ]) {
      final result = onchainTransactionFeedback(
        step: OnchainPaymentStep.execution,
        record: null,
        errorCode: code,
      )!;
      expect(result.message, '暂未取得交易确认结果，请查看交易记录');
      expect(result.succeeded, isFalse);
    }
  });
  test('准备失败与签名取消不被改写成已成功或待确认', () {
    expect(
      onchainTransactionFeedback(
        step: OnchainPaymentStep.preparation,
        record: null,
        errorCode: CitizenSdkErrorCode.unavailable,
      ),
      isNull,
    );
    expect(
      onchainTransactionFeedback(
        step: OnchainPaymentStep.externalSignature,
        record: null,
        errorCode: CitizenSdkErrorCode.authenticationCancelled,
      ),
      isNull,
    );
    expect(
      onchainTransactionFeedback(
        step: OnchainPaymentStep.execution,
        record: null,
        errorCode: CitizenSdkErrorCode.authenticationRequired,
      ),
      isNull,
    );
  });

  Future<void> openKeyboardForm(WidgetTester tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: OnchainPaymentPanel(
            title: '交易',
            currentWalletLoader: () async => _wallet(
              index: 0,
              name: '测试钱包',
              address: 'wallet_a',
              accountId: _walletAAccountId,
            ),
            balanceLoader: (_) async => BigInt.from(10000),
            localRecordsLoader: (_, {limit = 100}) async => const [],
          ),
        ),
      ),
    );
    await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));
  }

  testWidgets('金额和多行备注均可用键盘上方按钮收起，输入内容保留', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    await openKeyboardForm(tester);
    final fields = find.byType(TextField);
    for (final index in [1, 2]) {
      final field = fields.at(index);
      await tester.ensureVisible(field);
      await tester.enterText(field, index == 1 ? '12.50' : '备注第一行\n第二行');
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      final hide = find.byKey(const ValueKey('transaction-hide-keyboard'));
      expect(hide, findsOneWidget);
      await tester.tap(hide);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(
        tester.widget<TextField>(field).controller!.text,
        index == 1 ? '12.50' : '备注第一行\n第二行',
      );
      tester.view.resetViewInsets();
      await tester.pump();
      expect(hide, findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('金额完成键和点击输入框外均可收起键盘', (tester) async {
    await openKeyboardForm(tester);
    final amount = find.byType(TextField).at(1);
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '2.50');
    await tester.pump();
    // 嵌套Scaffold或硬件键盘没有可见insets时，输入焦点仍提供收起入口。 / When the nested Scaffold or hardware keyboard does not have visible insets, the input focus still provides a closing entrance.
    expect(
      find.byKey(const ValueKey('transaction-hide-keyboard')),
      findsOneWidget,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(amount, '3.50');
    await tester.pump();
    await tester.tap(find.text('金额'));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(amount).controller!.text, '3.50');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('拖动表单可收起备注键盘，多行文字不丢失', (tester) async {
    await openKeyboardForm(tester);
    final remark = find.byType(TextField).at(2);
    await tester.ensureVisible(remark);
    await tester.enterText(remark, '保留备注\n另一行');
    await tester.pump();
    await tester.drag(find.byType(ListView).first, const Offset(0, 180));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(remark).controller!.text, '保留备注\n另一行');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('隐藏底层错误行但保留未就绪禁用与同步恢复', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: OnchainPaymentPanel(
          title: '交易',
          currentWalletLoader: () async => _wallet(
            index: 0,
            name: '测试钱包',
            address: 'wallet_a',
            accountId: _walletAAccountId,
          ),
          balanceLoader: (_) async => BigInt.from(10000),
          localRecordsLoader: (_, {limit = 100}) async => const [],
        ),
      ),
    );
    await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));
    FilledButton submit() =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '签名交易'));
    final banner = tester.widget<ChainProgressBanner>(
      find.byType(ChainProgressBanner),
    );
    banner.onErrorChanged?.call('capability unavailable: engine_not_running');
    await tester.pump();
    expect(find.textContaining('capability unavailable'), findsNothing);
    expect(submit().onPressed, isNull);
    final block = CitizenBlockRef(
      hash: _walletAAccountId,
      number: BigInt.one,
      finality: CitizenBlockFinality.finalized,
    );
    banner.onProgressChanged?.call(
      CitizenChainSyncStatus(
        peerCount: BigInt.one,
        isSyncing: false,
        isUsable: true,
        best: block,
        finalized: block,
      ),
    );
    banner.onErrorChanged?.call(null);
    await tester.pump();
    expect(submit().onPressed, isNotNull);
    banner.onProgressChanged?.call(null);
    banner.onErrorChanged?.call('capability unavailable: engine_not_running');
    await tester.pump();
    expect(submit().onPressed, isNull);
    expect(find.textContaining('capability unavailable'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('钱包选择、取消与切回均核对真实付款源无障碍值', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final wallets = [
        _wallet(
          index: 1,
          name: '合成A',
          address: 'wallet_a',
          accountId: _walletAAccountId,
        ),
        _wallet(
          index: 2,
          name: '合成B',
          address: 'wallet_b',
          accountId: _walletBAccountId,
        ),
      ];
      var current = wallets.first;
      int? pick = 1;
      await tester.pumpWidget(
        TestLanguageApp(
          home: OnchainPaymentPanel(
            title: '交易',
            currentWalletLoader: () async => current,
            balanceLoader: (_) async => BigInt.from(10000),
            localRecordsLoader: (_, {limit = 100}) async => [],
            walletPicker: () async {
              if (pick == null) return null;
              current = wallets[pick];
              return PaymentAccountSelection(
                accountId: current.accountId,
                revision: BigInt.one,
              );
            },
          ),
        ),
      );
      await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));
      String value() => tester
          .getSemantics(
            find
                .ancestor(
                  of: find.byTooltip('选择交易钱包'),
                  matching: find.byType(MergeSemantics),
                )
                .first,
          )
          .getSemanticsData()
          .value;
      expect(value(), '当前付款账户：#1');
      for (final choice in [1, null, 0]) {
        pick = choice;
        await tester.tap(find.byTooltip('选择交易钱包'));
        await tester.pump();
        await tester.pump();
        expect(value(), '当前付款账户：#${choice == 0 ? 1 : 2}');
      }
    } finally {
      semantics.dispose();
    }
  });
  testWidgets('链上交易状态跟随精确付款账户切换刷新且只统计转出', (tester) async {
    final walletA = _wallet(
      index: 1,
      name: '钱包A',
      address: 'wallet_a',
      accountId: _walletAAccountId,
    );
    final walletB = _wallet(
      index: 2,
      name: '钱包B',
      address: 'wallet_b',
      accountId: _walletBAccountId,
    );
    var currentWallet = walletA;
    final records = [
      _tx(
        eventIndex: 1,
        fromAddress: 'wallet_a',
        accountId: _walletAAccountId,
        amountDelta: '-101',
        status: LocalTxStore.statusPending,
      ),
      _tx(
        eventIndex: 2,
        fromAddress: 'wallet_a',
        accountId: _walletAAccountId,
        amountDelta: '-202',
        status: LocalTxStore.statusInBlock,
      ),
      _tx(
        eventIndex: 3,
        fromAddress: 'wallet_a',
        accountId: _walletAAccountId,
        amountDelta: '-303',
        status: LocalTxStore.statusFinalized,
      ),
      _tx(
        eventIndex: 4,
        fromAddress: 'wallet_a',
        accountId: _walletAAccountId,
        amountDelta: '-404',
        status: LocalTxStore.statusFailed,
      ),
      _tx(
        eventIndex: 5,
        fromAddress: 'wallet_b',
        accountId: _walletBAccountId,
        amountDelta: '404',
        status: LocalTxStore.statusFinalized,
      ),
    ];

    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: OnchainPaymentPanel(
          title: '交易',
          currentWalletLoader: () async => currentWallet,
          balanceLoader: (_) async => BigInt.from(10000),
          localRecordsLoader: (accountId, {limit = 100}) async {
            final normalizedAccountId = LocalTxStore.requireAccountId(
              accountId,
            );
            return records
                .where((record) => record.accountId == normalizedAccountId)
                .take(limit)
                .toList();
          },
          walletPicker: () async {
            currentWallet = walletB;
            return PaymentAccountSelection(
              accountId: walletB.accountId,
              revision: BigInt.one,
            );
          },
        ),
      ),
    );
    await _pumpUntilFound(tester, find.text('待确认 2'));

    expect(find.text('待确认 2'), findsOneWidget);
    expect(find.textContaining('已出块'), findsNothing);
    expect(find.textContaining('已提交'), findsNothing);
    expect(find.text('已确认 1'), findsOneWidget);
    expect(find.text('失败 1'), findsOneWidget);

    await tester.tap(find.byTooltip('选择交易钱包'));
    await _pumpUntilFound(tester, find.text('待确认 0'));

    expect(find.text('待确认 0'), findsOneWidget);
    expect(find.text('已确认 0'), findsOneWidget);
    expect(find.text('失败 0'), findsOneWidget);
  });

  testWidgets('迟到的初始账户读取不能污染已经选定的付款账户和记录', (tester) async {
    final delayed = Completer<CitizenWalletStateAccount?>();
    final accountA = _wallet(
      index: 0,
      name: '合成账户A',
      address: 'a',
      accountId: _walletAAccountId,
    );
    final accountB = _wallet(
      index: 1,
      name: '合成账户B',
      address: 'b',
      accountId: _walletBAccountId,
    );
    var reads = 0;
    final balanceAccounts = <String>[];
    final recordAccounts = <String>[];
    await tester.pumpWidget(
      TestLanguageApp(
        home: OnchainPaymentPanel(
          title: '交易',
          currentWalletLoader: () {
            reads++;
            return reads == 1 ? delayed.future : Future.value(accountB);
          },
          walletPicker: () async => PaymentAccountSelection(
            accountId: accountB.accountId,
            revision: BigInt.one,
          ),
          balanceLoader: (id) async {
            balanceAccounts.add(id);
            return BigInt.from(10000);
          },
          localRecordsLoader: (id, {limit = 100}) async {
            recordAccounts.add(id);
            return [];
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('选择交易钱包'));
    await _pumpUntilFound(tester, find.text('待确认 0'));
    delayed.complete(accountA);
    await tester.pump(const Duration(milliseconds: 100));
    expect(balanceAccounts, isNotEmpty);
    expect(recordAccounts, isNotEmpty);
    expect(balanceAccounts.toSet(), {_walletBAccountId});
    expect(recordAccounts.toSet(), {_walletBAccountId});
  });

  testWidgets('通讯录转账只预填收款地址且不改变付款钱包', (tester) async {
    final payer = _wallet(
      index: 2,
      name: '付款钱包B',
      address: 'wallet_b',
      accountId: _walletBAccountId,
    );
    const recipient = 'w5Bc7ma8qUcECfQDJmRyQM2wGmga5XSYtz7DvEengQ86xBWrT';

    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: OnchainPaymentPanel(
          title: '交易',
          initialToAddress: recipient,
          currentWalletLoader: () async => payer,
          balanceLoader: (_) async => BigInt.from(10000),
          localRecordsLoader: (_, {limit = 100}) async => const [],
        ),
      ),
    );
    await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));

    final addressField = tester.widget<TextField>(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == '请输入公民链或以太坊地址',
      ),
    );
    expect(addressField.controller?.text, recipient);
    expect(find.textContaining('钱包可用余额：100'), findsOneWidget);
    expect(find.text('GMB'), findsOneWidget);
    final gmbMark = tester.widget<Image>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName ==
                'packages/citizen_assets/logo/mark256.png',
      ),
    );
    expect(gmbMark.width, 18);
    final currency = find
        .ancestor(of: find.text('GMB'), matching: find.byType(SizedBox))
        .first;
    expect(
      tester.getSize(currency).width,
      closeTo(AppLayout.scaledValue(90), 0.01),
    );
    expect(gmbMark.height, 18);
    final outer = tester.getRect(currency);
    final mark = tester.getRect(find.byWidget(gmbMark));
    final symbol = tester.getRect(find.text('GMB'));
    expect(mark.left - outer.left, closeTo(outer.right - symbol.right, 0.1));
    expect(gmbMark.color, AppTheme.primary);
    expect(gmbMark.colorBlendMode, BlendMode.srcIn);
    expect(find.text('CNY'), findsNothing);
    expect(find.textContaining('钱包可用余额：100.00 GMB'), findsOneWidget);
  });

  testWidgets('独立链上支付下拉刷新重载数据且保留后台链状态读取', (tester) async {
    var walletLoads = 0;
    var recordLoads = 0;
    final payer = _wallet(
      index: 1,
      name: '付款钱包',
      address: 'wallet_a',
      accountId: _walletAAccountId,
    );

    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: OnchainPaymentPanel(
          title: '交易',
          currentWalletLoader: () async {
            walletLoads++;
            return payer;
          },
          balanceLoader: (_) async => BigInt.from(10000),
          localRecordsLoader: (_, {limit = 100}) async {
            recordLoads++;
            return const [];
          },
        ),
      ),
    );
    await _pumpUntilFound(tester, find.textContaining('钱包可用余额：100'));

    // 独立链上支付页只保留后台状态读取；下拉刷新组件仍就位。 / The payment page on the independent chain only retains the background status reading; the drop-down refresh component is still in place.
    expect(find.byType(ChainProgressBanner), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('transaction-chain-status-inline')),
      findsNothing,
    );
    expect(find.text('公民链'), findsNothing);
    expect(find.textContaining('最终区块'), findsNothing);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    final walletLoadsAfterInit = walletLoads;
    final recordLoadsAfterInit = recordLoads;
    expect(walletLoadsAfterInit, greaterThanOrEqualTo(1));
    expect(recordLoadsAfterInit, greaterThanOrEqualTo(1));

    // 下拉触发刷新：余额（currentWalletLoader）+ 本地记录（localRecordsLoader）重载。 / Pull down to trigger refresh: balance (currentWalletLoader) + local Records (localRecordsLoader) reload.
    await tester.fling(find.byType(ListView).first, const Offset(0, 300), 1000);
    for (
      var i = 0;
      i < 40 &&
          (walletLoads <= walletLoadsAfterInit ||
              recordLoads <= recordLoadsAfterInit);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(walletLoads, greaterThan(walletLoadsAfterInit));
    expect(recordLoads, greaterThan(recordLoadsAfterInit));
  });
}

// 验证嵌入扫码按钮的地址框与金额框等高。 / Verify that the address box embedded in the scanning button is the same height as the amount box.

/// 交易表单输入框布局约束。 / The layout constraint of the transaction form input box.
///
/// 收款地址框内嵌扫码按钮后必须与旁边的金额框**等高** —— `InputDecoration` 默认给 / After the scanning button is embedded in the collection address box, it must be the same height as the amount box next to it ** - `InputDecoration` by default
/// suffix 至少 48 的盒子,若内容高度低于它,输入框会被图标撑高、与金额框错位。本装饰 / The suffix box is at least 48. If the content height is lower than it, the input box will be supported by the icon and misaligned from the amount box. This decoration
/// 靠 `isDense: true` + `contentPadding vertical 14` 把内容压到同高来避免。这条约束 / Press the content to the same height by `isDense: true` + `contentPadding vertical 14` to avoid it. This constraint
/// 一旦被后续调 padding 的改动打破,肉眼很难在真机上察觉,故由本测试钉住。 / Once broken by the subsequent modification of padding, it is difficult for the naked eye to detect it on the real machine, so it is nailed by this test.
void _registerFields() {
  Future<Size> fieldSize(WidgetTester tester, {Widget? suffixIcon}) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: TextField(
              decoration: transactionFieldDecoration(
                hintText: '请输入账户',
                suffixIcon: suffixIcon,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.getSize(find.byType(TextField));
  }

  testWidgets('收款地址框内嵌扫码按钮后与无 suffix 的金额框等高', (tester) async {
    final plain = await fieldSize(tester);
    final withScan = await fieldSize(
      tester,
      suffixIcon: AddressScanButton(onAddressScanned: (_) {}),
    );

    expect(withScan.height, plain.height);
  });

  testWidgets('suffixIcon 不传时不渲染任何尾部图标', (tester) async {
    await fieldSize(tester);

    // 装饰被收款地址、金额、币种、备注四个字段共用,尾部图标只能逐字段传入。 / The four fields of decoration are shared by the collection address, amount, currency and notes, and the tail icon can only be passed in field by field.
    expect(find.byType(IconButton), findsNothing);
  });
}

// 验证弹窗与Tab复用同一转账状态，付款账户固定且不绕过链状态门禁。 / Verify one transfer implementation, a pinned payer and unchanged chain readiness gates.
class _DialogSecurity implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('$invocation');
}

void _registerDialog() {
  testWidgets('公开转账入口弹出可滚动圆角Dialog，键盘和大字体不溢出', (tester) async {
    final core = await openTestSdk();
    // 真实Core响应经ReceivePort归还，使用有界真实I/O等待而非冻结测试时钟。 / Drain real Core ReceivePort responses with bounded real I/O waits.
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    final security = _DialogSecurity();
    final balances = CitizenBalances(
      scope: testCitizenScope,
      getAccountBalances: (_) async => const [],
    );
    addTearDown(balances.close);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      security.revision.dispose();
    });
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenSdk>.value(value: core.sdk),
          Provider<CitizenBalances>.value(value: balances),
          Provider<AccountSecurityService>.value(value: security),
        ],
        child: TestLanguageApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showOnchainTransferDialog(
                  context,
                  accountId: _walletBAccountId,
                ),
                child: const Text('打开转账'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开转账'));
    await settle();
    expect(
      find.byKey(const ValueKey('onchain-transfer-dialog')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<OnchainPaymentPanel>(find.byType(OnchainPaymentPanel))
          .accountId,
      _walletBAccountId,
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await settle();
    await tester.ensureVisible(find.text('签名交易'));
    await settle();
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await settle();
    await tester.tapAt(const Offset(2, 2));
    await settle();
    expect(find.byType(Dialog), findsNothing);
  });
}

void _registerFailureText() {
  test('交易失败文案只使用真实步骤和一次原因', () {
    for (final (step, code, message) in [
      (
        OnchainPaymentStep.preparation,
        CitizenSdkErrorCode.decode,
        '交易准备失败：链上数据解析异常',
      ),
      (
        OnchainPaymentStep.execution,
        CitizenSdkErrorCode.network,
        '交易执行失败：区块链暂不可用',
      ),
      (
        OnchainPaymentStep.externalSignature,
        CitizenSdkErrorCode.cancelled,
        '交易签名失败：操作已取消',
      ),
      (
        OnchainPaymentStep.preparation,
        CitizenSdkErrorCode.internal,
        '交易准备失败：请稍后重试',
      ),
    ]) {
      expect(onchainPaymentFailureText(step, code), message);
    }
  });
}
