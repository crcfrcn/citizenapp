// 验证启动及SDK生命周期。 / Verify the startup and SDK lifecycle.

import 'package:chat/chat.dart' as chat;

import 'dart:io';
import 'dart:async';

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizenapp/main.dart';
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_user/context.dart' show CurrentUser, CurrentUserContext;
import 'package:citizen_user/identity/state.dart'
    show
        MyIdService,
        MyIdState,
        MyIdTier,
        FinalizedIdentityResolver,
        CidBusinessGate;

import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/api.dart' show SquareApiClient;
import 'package:citizen_system/push.dart';
import 'package:citizen_wallet/history/service.dart'
    show WalletTransactionHistoryService;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:citizen_testing/sdk.dart';
import 'package:citizen_testing/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/language.dart';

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
    required Future<chat.ChatDevice> Function() readLocalIdentity,
    required Future<chat.MlsAuthenticationProof> Function(
      chat.MlsAuthenticationRequest,
    )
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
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
      final gate = Completer<Object?>();
      const storage = MethodChannel('citizenapp/system_protected_data');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storage, (call) async {
            if (call.method == 'prepareRecords') return records!.path;
            if (call.method == 'eraseObsoleteDataMaterial') return gate.future;
            throw StateError('未预期的系统保护记录方法');
          });
      final core = await tester.runAsync(
        () => openTestSdk(
          modules: CitizenSdkModules.wallet | CitizenSdkModules.qr,
        ).timeout(nativeTimeout),
      );
      final sdk = core!.sdk;
      var wallet = (await tester.runAsync(
        () => sdk
            .importColdAccount(testCitizenAccountId)
            .result
            .timeout(nativeTimeout),
      ))!;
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
          syncTransactionHistory: reads0.syncTransactionHistory,
          getTransactionHistory: reads0.getTransactionHistory,
          getGenesisHash: reads1.getGenesisHash,
          getFinalizedHead: reads1.getFinalizedHead,
          getFinalizedBlockAt: reads1.getFinalizedBlockAt,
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
            identityResolver: _Resolver(),
            revision: ValueNotifier<int>(0),
            synchronizeIdentity: (_) async {},
          ),
          squareSessionProvider: _Sessions(),
          squareApiClient: SquareApiClient(),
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
      await pumpUntil(tester, () => publicSync.calls > 0);
      expect(publicSync.calls, 1);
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
      expect(publicSync.calls, 1, reason: '同一默认账户事件不得重复查询身份');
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
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storage, null);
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
    expect(find.text('正在启动公民…'), findsOneWidget);
    expect(find.text('ready'), findsNothing);
    pending.completeError(StateError('synthetic startup failure'));
    await tester.pump();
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
      'wallet/lib/onboarding/flow.dart',
      'wallet/lib/onboarding/page.dart',
      'wallet/lib/account/manage.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(
        source,
        contains('package:citizen_sdk/citizen_sdk.dart'),
        reason: path,
      );
      expect(source, isNot(contains('WalletManager')), reason: path);
      expect(source, isNot(contains('NativeSr25519')), reason: path);
    }
  });
}
