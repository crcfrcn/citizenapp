import 'package:citizen_system/auth.dart'
    show ChatDevice, MlsAuthenticationProof, MlsAuthenticationRequest;
import 'package:citizen_square/api.dart' show SquareContentClient;
// 验证启动及SDK生命周期。 / Verify the startup and SDK lifecycle.

import 'package:citizenapp/navigation.dart' show AccountPayment, transactionNavigation;
import 'package:citizen_chain/progress.dart' show ChainProgressBanner;
import 'package:citizen_personal/accounts.dart' show PersonalAccountEntryCard;
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/user.dart' show ContactPickMode;
import 'package:citizen_wallet/transfer.dart'
    show TransactionNavigation, TransactionTabPage;
import 'package:provider/provider.dart';

import 'dart:io';
import 'dart:async';

import 'package:citizen_system/sdk.dart';
import 'package:citizenapp/main.dart';
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart' show CurrentUser, CurrentUserContext;
import 'package:citizen_user/user.dart'
    show
        MyIdService,
        MyIdState,
        MyIdTier,
        FinalizedIdentityResolver,
        CidBusinessGate;

import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_system/push.dart';
import 'package:citizen_wallet/history.dart'
    show WalletTransactionHistoryService;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../system/test/sdk.dart';
import '../../storage/test/database.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../system/test/language.dart';

// 验证唯一SDK实例启动及根关闭的有序撤销、检查点和排空。 / Verify the orderly undo, checkpoint and emptying of the unique SDK instance startup and root closure.

class _Security extends Fake implements AccountSecurityService {
  @override
  void dispose() {}
}

class _Current extends Fake implements CurrentUserContext {
  @override
  Future<CurrentUser?> resolve() async => null;
  @override
  void invalidate() {}
}

class _PublicSync extends Fake implements MyIdService {
  int calls = 0;
  @override
  Future<MyIdState> refreshState() async {
    calls++;
    return const MyIdState(tier: MyIdTier.visitor);
  }
}

class _Resolver extends Fake implements FinalizedIdentityResolver {}

class _Sessions extends Fake implements SquareSessionProvider {
  @override
  void installMlsAuthentication({
    required Future<ChatDevice> Function() readLocalIdentity,
    required Future<MlsAuthenticationProof> Function(MlsAuthenticationRequest)
    createProof,
  }) {}
  @override
  void closeAuthentication() {}
}

class _History extends TestHistoryReads {
  @override
  Future<CitizenTransactionHistoryPage> syncTransactionHistory() async =>
      CitizenTransactionHistoryPage(
        revision: BigInt.zero,
        records: const [],
        nextBeforeExecutionId: null,
      );
}

// 固定码付款的内存锁、持久记录和 SDK 分页查询使用同一付款钱包。
void _paymentTests() {
  final chain = '0x${'11' * 32}';
  final payer = '0x${'22' * 32}';
  final other = '0x${'33' * 32}';
  final recipient = '0x${'44' * 32}';
  final hash = '0x${'55' * 32}';
  AccountPayment payment() => AccountPayment(chain, payer, recipient);

  test('公民付按链、付款钱包和收款账户隔离，旧流程不能释放新锁', () {
    final first = payment();
    final second = payment();
    expect(first.key, 'citizenpay:$chain:$payer:$recipient');
    final independent = [
      AccountPayment(chain, other, recipient),
      AccountPayment(chain, payer, other),
      AccountPayment(other, payer, recipient),
    ];
    addTearDown(() {
      first.release();
      second.release();
      for (final item in independent) { item.release(); }
    });
    expect(first.acquire(), isTrue);
    expect(second.acquire(), isFalse);
    second.release();
    expect(payment().acquire(), isFalse);
    for (final item in independent) { expect(item.acquire(), isTrue); }
    first.release();
    expect(second.acquire(), isTrue);
    first.release();
    expect(payment().acquire(), isFalse);
  });

  test('公民付签名前持久化，冷签取消清理，广播失联保留原编号', () async {
    final a = payment();
    String? stored;
    var starts = 0;
    var cancellations = 0;
    final source = citizenAccountIdBytes(payer);
    final digest = citizenAccountIdBytes(hash);
    Future<CitizenTransactionExecutionCompleted?> run({
      bool failSave = false, bool wrongWallet = false, bool timeout = false,
      bool submit = false,
    }) => a.execute(
      prepared: CitizenPreparedTransaction(
        preparationId: 'original',
        sourceAccountId: wrongWallet ? citizenAccountIdBytes(other) : source,
        callDataHash: digest,
        bestBlock: CitizenBlockRef(hash: chain, number: BigInt.one,
            finality: CitizenBlockFinality.best),
        runtimeSpecNumber: 1, transactionFormatNumber: 1, nonce: BigInt.zero,
      ),
      save: (key, value) async {
        expect(key, a.key);
        if (failSave) throw StateError('存储失败');
        stored = value;
      },
      remove: (key) async { expect(key, a.key); stored = null; },
      start: () async {
        starts++;
        expect(stored, a.attempt('original', hash));
        return CitizenTransactionExternalSigningPending(
          executionId: 'original', sourceAccountId: source, callDataHash: digest,
          qrRequest: 'fixture', expiresAt: DateTime.utc(2030),
        );
      },
      scan: (_) async {
        if (timeout) throw TimeoutException('回扫超时');
        return submit ? 'fixture' : null;
      },
      consume: (_, _) async => throw StateError('广播失联'),
      cancel: (id) async { expect(id, 'original'); cancellations++; },
    );
    await expectLater(run(wrongWallet: true), throwsFormatException);
    await expectLater(run(failSave: true), throwsStateError);
    expect(starts, 0);
    expect(await run(), isNull);
    expect(stored, isNull);
    await expectLater(run(timeout: true), throwsA(isA<TimeoutException>()));
    expect(stored, isNull);
    expect(cancellations, 2);
    await expectLater(run(submit: true), throwsStateError);
    expect(stored, a.attempt('original', hash));
    expect(starts, 3);
  });

  CitizenTransactionHistoryPage page({
    CitizenTransactionHistoryStatus? status,
    String? cursor,
    String? source,
    String? digest,
  }) => CitizenTransactionHistoryPage(
    revision: BigInt.one,
    nextBeforeExecutionId: cursor,
    records: [
      if (status != null)
        CitizenTransactionHistoryRecord(
          executionId: 'original',
          sourceAccountId: source ?? payer,
          callDataHash: digest ?? hash,
          transactionHash: '0x${'66' * 32}',
          status: status, block: null, execution: null, replacementHash: null,
          createdAtMillis: BigInt.zero, updatedAtMillis: BigInt.one,
          poolRejectionReason: null,
        ),
    ],
  );

  for (final status in CitizenTransactionHistoryStatus.values) {
    test('公民付重启分页恢复 $status，只清除本钱包的明确终态', () async {
      final a = payment();
      final b = AccountPayment(chain, other, recipient);
      final saved = {a.key: a.attempt('original', hash), b.key: b.attempt('other', hash)};
      var reads = 0;
      final result = await payment().recover(
        load: (key) async => saved[key],
        remove: (key) async { saved.remove(key); },
        sync: () async => page(cursor: 'next'),
        read: ({String? beforeExecutionId, int limit = 100}) async {
          expect(beforeExecutionId, 'next');
          reads++;
          return page(status: status);
        },
      );
      expect(reads, 1);
      expect(result, contains('0x${'66' * 32}'));
      expect(saved.containsKey(a.key), status == CitizenTransactionHistoryStatus.pending ||
          status == CitizenTransactionHistoryStatus.inBlock);
      expect(saved[b.key], b.attempt('other', hash));
    });
  }

  test('公民付历史暂缺、记录损坏、错钱包、错摘要及重复游标均不清除', () async {
    final a = payment();
    final raw = a.attempt('original', hash);
    expect(raw, '{"executionId":"original","callHash":"$hash"}');
    Future<String?> check(String? value, CitizenTransactionHistoryPage history) =>
        a.recover(
          load: (_) async => value,
          remove: (_) async => fail('不得清除未决付款'),
          sync: () async => history,
          read: ({String? beforeExecutionId, int limit = 100}) async => history,
        );
    expect(await check(null, page()), isNull);
    expect(await check(raw, page()), '正在核对原付款结果');
    await expectLater(check('{}', page()), throwsFormatException);
    const done = CitizenTransactionHistoryStatus.finalizedSuccess;
    for (final history in [
      page(status: done, source: other), page(status: done, digest: other),
      page(cursor: 'cycle'),
    ]) {
      await expectLater(check(raw, history), throwsA(isA<CitizenSdkException>()));
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _paymentTests();
  useIsolatedIsar();
  testWidgets('交易页顶栏显示链状态，入口只剩多签账户卡片，扫码收进收款地址框', (tester) async {
    ContactPickMode? openedContactMode;
    await tester.pumpWidget(
      Provider<TransactionNavigation>.value(
        value: transactionNavigation,
        child: TestLanguageApp(
          theme: AppTheme.lightTheme,
          home: TransactionTabPage(
            currentWalletLoader: () async => null,
            localRecordsLoader: (_, {limit = 100}) async => const [],
            balanceLoader: (_) async => BigInt.zero,
            contactPageBuilder: (mode) {
              openedContactMode = mode;
              return const Scaffold(body: Text('通讯录测试页'));
            },
          ),
        ),
      ),
    );
    await tester.pump();

    // 个人多签账户列表已经迁入交易页入口，机构多签不在这里展示。 / The list of personal multi-sign accounts has been moved to the entrance of the transaction page, and institutional multi-sign accounts are not displayed here.
    // 链上支付主体字段(收款地址 / 金额 / 签名交易)由 `OnchainPaymentPanel` / The main field of on-chain payment (collection address / amount / signature transaction) by `OnchainPaymentPanel`
    // 在选中钱包后渲染,本测试只校验顶层入口结构。 / After selecting the wallet, it is rendered. This test only checks the top-level entrance structure.
    expect(find.text('交易'), findsNothing);
    expect(find.byTooltip('我的通讯录'), findsOneWidget);
    expect(find.byTooltip('选择交易钱包'), findsOneWidget);
    expect(find.byType(ChainProgressBanner), findsOneWidget);
    expect(find.text('公民链'), findsOneWidget);
    expect(find.text('最终区块 —'), findsOneWidget);
    final chainLabel = tester.widget<Text>(find.text('公民链'));
    final finalizedLabel = tester.widget<Text>(find.text('最终区块 —'));
    expect(chainLabel.style?.color, AppTheme.info);
    expect(finalizedLabel.style?.color, AppTheme.info);
    expect(find.textContaining('已更新'), findsNothing);
    expect(find.textContaining('更新中'), findsNothing);
    expect(find.textContaining('连接失败'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('transaction-chain-status-inline')),
      findsOneWidget,
    );
    final centerGap = tester.getRect(
      find.byKey(const ValueKey<String>('transaction-chain-status-center-gap')),
    );
    final screenWidth = tester.getSize(find.byType(Scaffold).first).width;
    expect(centerGap.center.dx, closeTo(screenWidth / 2, 0.01));
    // 交易顶栏状态不再使用原卡片中的竖线。 / The status of the top bar of the transaction no longer uses the vertical line in the original card.
    expect(
      find.byKey(const ValueKey<String>('transaction-chain-status-divider')),
      findsNothing,
    );
    // 顶部入口只剩多签账户一张独立卡片：不再是双入口，故也不再有中间竖线。 / There is only one independent card left at the top entrance: it is no longer a double entrance, so there is no longer a middle vertical line.
    expect(find.byType(PersonalAccountEntryCard), findsOneWidget);
    expect(find.text('多签账户'), findsOneWidget);
    expect(find.byIcon(Icons.share_outlined), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PersonalAccountEntryCard),
        matching: find.byIcon(Icons.chevron_right),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.account_tree_outlined), findsNothing);
    expect(find.text('个人多签'), findsNothing);
    expect(find.text('机构多签'), findsNothing);

    // 扫一扫入口已撤销，扫码收进收款地址框内；签名请求改由「聊天 → 扫一扫」承接。 / The scanning entrance has been canceled, and the scanning code has been entered into the collection address box; the signature request is accepted by "Chat → Scan".
    expect(find.text('扫一扫'), findsNothing);
    expect(find.byTooltip('扫码填入收款地址'), findsOneWidget);

    await tester.tap(find.byTooltip('我的通讯录'));
    await _pumpUntilFound(tester, find.text('通讯录测试页'));
    // 交易入口只声明“选择收款人”意图，页面不再接收当前付款钱包账户。 / The transaction entrance only declares the intention of "selecting the payee", and the page will no longer receive the current payment wallet account.
    expect(openedContactMode, ContactPickMode.pickForTransfer);
    const cid = 'CN220-CTZN2-100000002-2026';
    Navigator.of(tester.element(find.text('通讯录测试页'))).pop(cid);
    await _pumpUntilFound(tester, find.text('收款身份CID号：CN220-CTZN2-100000002'));
    expect(find.text('收款身份CID号：CN220-CTZN2-100000002'), findsOneWidget);
    expect(find.text('收款身份CID号：$cid'), findsNothing);
  });

  const nativeTimeout = Duration(seconds: 5);
  Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> drain(
    WidgetTester tester,
    Future<void> task,
    String name,
  ) async {
    var done = false;
    Object? failure;
    unawaited(
      task.then<void>(
        (_) => done = true,
        onError: (Object error) {
          failure = error;
          done = true;
        },
      ),
    );
    await pumpUntil(tester, () => done);
    expect(done, isTrue, reason: '$name 未完成');
    expect(failure, isNull, reason: name);
  }

  for (final stopFails in [false, true]) {
    testWidgets('根关闭遇监听异常仍尝试有序停止，停止失败不绕过checkpoint：$stopFails', (tester) async {
      // 擦除门闩与记录目录是不同方法；PIN只读取本用例的真实空目录。 / The wipe latch and records directory use different methods; PIN handling reads only this test's actual empty directory.
      final records = await tester.runAsync(() async {
        final temporary = await Directory.systemTemp.createTemp(
          'bootstrap_records_',
        );
        return Directory(await temporary.resolveSymbolicLinks());
      });
      const network = EventChannel('citizenapp/network');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockStreamHandler(
        network,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      addTearDown(() => messenger.setMockStreamHandler(network, null));
      final gate = Completer<Object?>();
      const storage = MethodChannel('citizenapp/system_protected_data');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storage, (call) async {
            if (call.method == 'prepareRecords') return records!.path;
            if (call.method == 'eraseObsoleteDataMaterial') return gate.future;
            throw StateError('未预期的系统保护记录方法');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storage, null);
      });
      final core = await tester.runAsync(
        () => openTestSdk(
          modules: CitizenSdkModules.wallet | CitizenSdkModules.qr,
        ).timeout(nativeTimeout),
      );
      final sdk = core!.sdk;
      var wallet = (await tester.runAsync(
        () => sdk
            .importColdAccount(testCitizenAccountId, name: '测试冷账户')
            .result
            .timeout(nativeTimeout),
      ))!;
      expect(wallet.accounts.single.name, '测试冷账户');
      final current = _Current();
      final calls = <String>[];
      Future<void> stop() async {
        calls.add('stop');
        if (stopFails) {
          throw const CitizenSdkException(
            code: CitizenSdkErrorCode.storage,
            message: '合成checkpoint失败',
          );
        }
      }

      Future<void> close() async {
        calls.add('close');
        await sdk.close();
      }

      var cancelled = false;
      final events = StreamController<CitizenSdkEvent>(
        onCancel: () async {
          cancelled = true;
          throw StateError('合成监听停止失败');
        },
      );
      final history = (() {
        final reads0 = _History();
        final reads1 = TestChainReads();
        return WalletTransactionHistoryService(
          network: testCitizenNetwork,
          getTransactionHistory: reads0.getTransactionHistory,
          getGenesisHash: reads1.getGenesisHash,
          getFinalizedHead: reads1.getFinalizedHead,
          getStorage: reads1.getStorage,
          getSystemEvents: reads1.getSystemEvents,
          getRuntimeContext: reads1.getRuntimeContext,
          getBlockBody: reads1.getBlockBody,
          getWalletState: () => testCitizenOperation(() => wallet),
          events: events.stream,
        );
      })();
      await tester.runAsync(history.start);
      final publicSync = _PublicSync();
      var runtimeCreations = 0;
      var runtimeCloses = 0;
      await tester.pumpWidget(
        CitizenApp(
          sdk: sdk,
          startChain: () async {},
          stopSdk: stop,
          closeSdk: close,
          sdkLifecycle: () => CitizenSdkLifecycle.running,
          identityService: publicSync,
          accountSecurity: _Security(),
          currentUserContext: current,
          finalizedIdentityResolver: _Resolver(),
          cidBusinessGate: CidBusinessGate(
            currentUserContext: current,
            revision: ValueNotifier<int>(0),
          ),
          squareSessionProvider: _Sessions(),
          squareApiClient: SquareContentClient(),
          appPushService: AppPushService(),
          transactionHistory: history,
          chatRuntimeFactory: () {
            runtimeCreations++;
            throw StateError("擦除/锁门期间禁止创建MLS");
          },
          closeChatRuntime: () async {
            runtimeCloses++;
          },
        ),
      );
      await tester.pump();
      expect(publicSync.calls, 0);
      // 用操作回执推进目录修订，避免夹具与 Widget 在两个时钟中等待同一次目录读。 / Use the operation receipt to promote the catalog revision to avoid fixtures and Widget waiting for the same directory reading in two clocks.
      for (final name in ['first', 'second']) {
        wallet = (await tester.runAsync(
          () => sdk
              .renameWallet(
                expectedRevision: wallet.revision,
                walletIndex: wallet.accounts.first.walletIndex,
                name: name,
              )
              .result
              .timeout(nativeTimeout),
        ))!;
        await tester.pump();
      }
      await tester.pump();
      await tester.pump();
      expect(publicSync.calls, 0, reason: '启动和钱包事件不得主动查询链上身份');
      expect(runtimeCreations, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      // 新身份监听与交易监听均真实撤销后才停SDK，虚拟帧不能代替原生I/O。 / The SDK will be stopped after the new identity monitoring and transaction monitoring are truly canceled, and the virtual frame cannot replace the native I/O.
      await pumpUntil(tester, () => calls.contains('stop'));
      expect(runtimeCreations, 0);
      expect(runtimeCloses, 1);
      expect(cancelled, isTrue);
      expect(calls.where((m) => m == 'stop'), hasLength(1));
      if (stopFails) {
        expect(calls, isNot(contains('close')));
        expect(sdk.lifecycle, CitizenSdkLifecycle.created);

        await tester.runAsync(() => sdk.close().timeout(nativeTimeout));
      } else {
        await pumpUntil(
          tester,
          () => sdk.lifecycle == CitizenSdkLifecycle.disposed,
        );
        expect(calls.indexOf('stop'), lessThan(calls.indexOf('close')));
        expect(sdk.lifecycle, CitizenSdkLifecycle.disposed);
      }
      gate.complete(null);
      // 根关闭已断言完成；按SDK启动维护最多三次重试的既有上限排空虚拟定时器。 / Root closure has been completed by assertions; start and maintain the existing upper limit emptying virtual timer that can be retried up to three times according to the SDK.
      // 每轮让真实文件I/O完成，再推进虚拟时钟，不留异步维护到下一个用例。 / Complete the real file I/O in each round, and then promote the virtual clock, leaving no asynchronous maintenance to the next use case.
      for (var attempt = 0; attempt < 3; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(tester.takeException(), isNull);
      // 历史租约与监听在测试时钟中排空，文件 I/O 在真实异步区完成。 / Historical lease and monitoring are emptied in the test clock, and file I/O is completed in the real asynchronous area.
      await drain(tester, history.stop(), '历史服务');
      await drain(tester, events.close(), '历史事件流');
      await tester.runAsync(
        () => records!.delete(recursive: true).timeout(nativeTimeout),
      );
    });
  }

  testWidgets('首帧先显示启动状态，失败可见且单次重试后才显示业务', (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    final pending = Completer<Widget>();
    var calls = 0;
    await tester.pumpWidget(
      AppStartup(
        initialize: () {
          calls++;
          return calls == 1
              ? pending.future
              : Future.value(const TestLanguageApp(home: Text('ready')));
        },
      ),
    );
    expect(find.text('用公民软件'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('ready'), findsNothing);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('用公民软件'), findsNothing);
    pending.completeError(StateError('synthetic startup failure'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('应用启动失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('ready'), findsOneWidget);
  });

  testWidgets('启动未完成时销毁界面，迟到结果不更新已销毁状态', (tester) async {
    final pending = Completer<Widget>();
    await tester.pumpWidget(AppStartup(initialize: () => pending.future));
    await tester.pumpWidget(const SizedBox());
    pending.complete(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  test('根实例只打开并启动一个完整 CitizenSDK session', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(source, contains('CitizenSdkModules.full'));
    expect(RegExp(r'CitizenSdk\.open\(').allMatches(source), hasLength(1));
    expect(RegExp(r'citizenSdk\.start\(').allMatches(source), hasLength(1));
  });

  test('CitizenApp 生产源码不再包含旧钱包与本机 sr25519 实现', () {
    const removed = <String>[
      'lib/wallet/core/wallet_manager.dart',
      'lib/wallet/core/default_account_service.dart',
      'lib/wallet/core/native_sr25519.dart',
      'lib/wallet/core/hardware_bound_seed_vault.dart',
    ];
    for (final path in removed) {
      expect(File(path).existsSync(), isFalse, reason: path);
    }
    // 原App页面必须存在；只禁止旧钱包/金库/签名核心，不把UI恢复判成残留。 / The original App page must exist; only the old wallet/treasury/signature core is prohibited, and the UI recovery is not judged as a residue.
    for (final path in const [
      'wallet/lib/onboarding.dart',
      'wallet/lib/account.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, contains('package:citizen_system/sdk.dart'), reason: path);
      expect(source, isNot(contains('WalletManager')), reason: path);
      expect(source, isNot(contains('NativeSr25519')), reason: path);
    }
  });
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
}
