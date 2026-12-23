// 验证备份生命周期、应用锁、PIN 和设备数据擦除。

import 'package:citizen_wallet/offbank.dart'
    show OffbankBindingSnapshot, OffbankPrefs;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:citizenapp/main.dart' show AppShell;
import 'package:citizen_system/session.dart' show SquareSession;
import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution, UserContact, UserContactService;
import 'package:citizen_system/push.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_system/sdk.dart';
import '../../storage/test/database.dart';
import 'package:citizen_wallet/offbank_rpc.dart' show OffbankBalances;
import 'package:citizen_storage/user.dart';
import 'package:citizenapp/security.dart';
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_system/security.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import '../../system/test/language.dart';

void main() {
  group('contact_backup_lifecycle_test', _registerBackup);
  group('duress_mode_test', _registerDuress);
}

// 验证应用壳启动、重连和恢复前台均不拉取通讯录、不建立会话。

class _BackupContacts implements UserContactService {
  int flushes = 0;
  @override
  Future<void> flushPending() async {
    flushes++;
  }

  @override
  Future<List<UserContact>> sync() async {
    flushes++;
    return const [];
  }

  @override
  void setForeground(bool foreground) {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected contact operation');
}

class _NoStartupSession extends Fake implements SquareSessionProvider {
  int calls = 0;

  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return null;
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    calls++;
    throw StateError('应用壳不应建立会话');
  }
}

void _registerBackup() {
  testWidgets('首次启动、切回前台、重连均不触发通讯录请求或 MLS 会话', (tester) async {
    const name = 'test/contact-backup-network';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(name),
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(name),
        null,
      ),
    );
    final contacts = _BackupContacts();
    final sessions = _NoStartupSession();
    final push = AppPushService(networkChannel: const EventChannel(name));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<UserContactService>.value(value: contacts),
          Provider<SquareSessionProvider>.value(value: sessions),
          Provider<AppPushService>.value(value: push),
        ],
        child: TestLanguageApp(
          home: AppShell(
            openedPushData: const Stream<Map<String, dynamic>>.empty(),
            tabBuilder: (index, _) => Center(child: Text('page:$index')),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(contacts.flushes, 0);
    expect(sessions.calls, 0);
    void emit(bool value) => tester.binding.channelBuffers.push(
      name,
      const StandardMethodCodec().encodeSuccessEnvelope(value),
      (_) {},
    );
    emit(false);
    await tester.pump();
    expect(contacts.flushes, 0);
    emit(true);
    await tester.pump();
    expect(contacts.flushes, 0);
    emit(true);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(contacts.flushes, 0);
    expect(sessions.calls, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}

// 验证独立防共匪密码、全量擦除和持久恢复终态。 / Verify the independent anti-communist bandit password, full erasure and persistent recovery final state.

// 本用例不调用钱包或签名接口；一旦发生意外调用立即失败。 / This use case does not call the wallet or signature interface; once an unexpected call occurs, it will fail immediately.
class _StorageOnlyWallet extends TestWalletReads {
  @override
  dynamic noSuchMethod(Invocation call) =>
      throw UnimplementedError('unexpected wallet operation');
}

void _registerDuress() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late Directory records;
  setUp(() async {
    final temporary = await Directory.systemTemp.createTemp("citizen_lock_");
    records = Directory(await temporary.resolveSymbolicLinks());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, (call) async {
          if (call.method == "prepareRecords") return records.path;
          if (call.method == "compareRecords") {
            final args = (call.arguments as Map).cast<String, dynamic>();
            final file = File('${records.path}/${args['name'] as String}');
            final current = await file.exists()
                ? await file.readAsString()
                : null;
            if (current != args['expected']) return false;
            await file.writeAsString(args['next'] as String, flush: true);
            return true;
          }
          return null;
        });
    AppLockService.debugResetForTest();
  });

  tearDown(() async {
    AppLockService.debugResetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemProtectedStorage.channel, null);
    await records.delete(recursive: true);
  });

  test('全量设备材料擦除删除注册恢复能力并读回', () async {
    await SystemProtectedRecordStore.registration.write(
      'resume',
      'protected-capability',
    );
    final service = (() {
      final reads0 = _StorageOnlyWallet();
      return AccountSecurityService(
        removeOffbankBalances: OffbankBalances.instance.remove,
        clearOffbankBinding: OffbankPrefs.clear,
        getWalletState: reads0.getWalletState,
        mlsDeviceRegistrar:
            ({
              required user,
              required accountId,
              createUser,
              required signBinding,
            }) async => throw StateError('unexpected device registration'),
        coldMlsDeviceBindingSigner:
            ({
              required binding,
              required payload,
              required signingMessage,
              required publicKey,
              required issuedAtMillis,
            }) async => throw StateError('unexpected signing'),
      );
    })();
    await service.wipeAllDeviceMaterial();
    expect(await SystemProtectedRecordStore.registration.readAll(), isEmpty);
    service.dispose();
  });

  test('激活记录仅在钱包删除完成后清理，准备、取消和未完成均保留', () async {
    SharedPreferences.setMockInitialValues({});
    final id = '0x${'11' * 32}', other = '0x${'22' * 32}';
    final key = 'network/institution/$id',
        otherKey = 'network/institution/$other';
    await Admin.activate(key);
    await Admin.activate(otherKey);
    final wallet = _StorageOnlyWallet();
    final service = AccountSecurityService(
      removeOffbankBalances: OffbankBalances.instance.remove,
      clearOffbankBinding: OffbankPrefs.clear,
      getWalletState: wallet.getWalletState,
      mlsDeviceRegistrar:
          ({
            required user,
            required accountId,
            createUser,
            required signBinding,
          }) async => throw StateError('unexpected registration'),
      coldMlsDeviceBindingSigner:
          ({
            required binding,
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) async => throw StateError('unexpected signing'),
    );
    addTearDown(service.dispose);
    CitizenWalletState receipt({required bool removed, bool pending = false}) =>
        CitizenWalletState(
          revision: BigInt.one,
          hotProfile: null,
          accounts: removed
              ? []
              : [
                  CitizenWalletStateAccount(
                    signMode: CitizenWalletSignMode.hot,
                    walletIndex: 0,
                    accountIndex: 0,
                    accountId: id,
                    cc58Address: 'synthetic-address',
                    name: '合成测试钱包',
                    createdAtMillis: BigInt.one,
                    isDefault: true,
                  ),
                ],
          initializationState: removed
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: pending,
        );
    Future<void> prepare() => service.prepareAccountCleanup(
      accountIds: [id],
      walletIndexes: {0},
      deleteWalletWideKey: false,
    );
    await prepare();
    expect(await Admin.load(), {key, otherKey});
    await expectLater(
      service.reconcileAccountCleanup(receipt: receipt(removed: false)),
      throwsA(isA<AccountSecurityException>()),
    );
    expect(await Admin.load(), {key, otherKey});
    await service.cancelAccountCleanup();
    expect(await Admin.load(), {key, otherKey});
    await prepare();
    await expectLater(
      service.reconcileAccountCleanup(
        receipt: receipt(removed: true, pending: true),
      ),
      throwsA(isA<AccountSecurityException>()),
    );
    expect(await Admin.load(), {key, otherKey});
    await service.reconcileAccountCleanup(receipt: receipt(removed: true));
    expect(await Admin.load(), {otherKey});
    expect(await service.hasPendingAccountCleanup, isFalse);
    await service.reconcileAccountCleanup(receipt: receipt(removed: true));
    expect(await Admin.load(), {otherKey});
  });

  test('重启后无删除回执，按登记账户恢复清算余额和绑定清理', () async {
    SharedPreferences.setMockInitialValues({});
    final removed = '0x${'11' * 32}', retained = '0x${'22' * 32}';
    final binding = OffbankBindingSnapshot(
      cidNumber: 'GD001-SCB01-000000001-2026',
      fullName: '测试清算行',
      shortName: '',
      mainAccountId: '0x${'aa' * 32}',
      payAccountId: '0x${'bb' * 32}',
      peerId: 'synthetic-offbank-peer',
      rpcDomain: 'offbank.example',
      rpcPort: 443,
      boundAtMs: 1,
      lastVerifiedAtMs: 1,
    );
    final cacheKey =
        '${testCitizenNetwork.genesisHash}/${binding.cidNumber}/${binding.origin}';
    for (final id in [removed, retained]) {
      await UserIsar.instance.writeOffbankBalance(id, cacheKey, BigInt.one);
      await OffbankPrefs.saveSnapshot(id, binding);
    }
    final live = OffbankBalances.instance.state(
      network: testCitizenNetwork,
      accountId: removed,
      offbankCid: binding.cidNumber,
      origin: binding.origin,
    );
    addTearDown(OffbankBalances.instance.invalidateAll);
    await live.load();
    expect(live.value, BigInt.one);
    final steps = <String>[];

    AccountSecurityService openService() => AccountSecurityService(
      getWalletState: () => testCitizenOperation(() async {
        steps.add('读取已确认的 SDK 钱包状态');
        return CitizenWalletState(
          revision: BigInt.one,
          hotProfile: null,
          accounts: const [],
          initializationState: CitizenWalletInitializationState.empty,
          cleanupPending: false,
        );
      }),
      removeOffbankBalances: (ids) async {
        expect(ids.toSet(), {removed});
        steps.add('清理清算余额');
        await OffbankBalances.instance.remove(ids);
      },
      clearOffbankBinding: (id) async {
        expect(id, removed);
        expect(
          await UserIsar.instance.readOffbankBalance(id, cacheKey),
          isNull,
        );
        steps.add('清理清算行绑定');
        await OffbankPrefs.clear(id);
      },
      mlsDeviceRegistrar:
          ({
            required user,
            required accountId,
            createUser,
            required signBinding,
          }) async => throw StateError('恢复清理不登记设备'),
      coldMlsDeviceBindingSigner:
          ({
            required binding,
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) async => throw StateError('恢复清理不请求签名'),
    );

    final beforeRestart = openService();
    try {
      await beforeRestart.prepareAccountCleanup(
        accountIds: [removed],
        walletIndexes: {0},
        deleteWalletWideKey: false,
      );
      expect(steps, isEmpty);
    } finally {
      beforeRestart.dispose();
    }
    final restored = openService();
    addTearDown(restored.dispose);
    expect(await restored.hasPendingAccountCleanup, isTrue);
    await restored.reconcileAccountCleanup();
    expect(steps, ['读取已确认的 SDK 钱包状态', '清理清算余额', '清理清算行绑定']);
    expect(live.value, isNull);
    await expectLater(live.refresh(), throwsStateError);
    expect(await OffbankPrefs.loadSnapshot(removed), isNull);
    expect(await OffbankPrefs.loadSnapshot(retained), isNotNull);
    expect(
      await UserIsar.instance.readOffbankBalance(retained, cacheKey),
      BigInt.one,
    );
    expect(await restored.hasPendingAccountCleanup, isFalse);
  });

  test('全量擦除令已打开的清算余额失效', () async {
    final id = testCitizenAccountId;
    const offbankCid = 'GD001-SCB01-000000001-2026';
    const origin = 'https://offbank.example';
    final cacheKey = '${testCitizenNetwork.genesisHash}/$offbankCid/$origin';
    await UserIsar.instance.writeOffbankBalance(id, cacheKey, BigInt.one);
    final balance = OffbankBalances.instance.state(
      network: testCitizenNetwork,
      accountId: id,
      offbankCid: offbankCid,
      origin: origin,
    );
    addTearDown(OffbankBalances.instance.invalidateAll);
    await balance.load();
    expect(balance.value, BigInt.one);

    await AppLockService.wipeAllData(
      wallet: null,
      accountSecurity: null,
      debugDeleteCitizenSdkWallet: () async {},
      debugDeleteProtectedRecords: () async {},
      debugClearSharedPreferences: () async {},
      debugChatDocumentsDirectoryProvider: () async => records,
    );

    expect(balance.value, isNull);
    await expectLater(balance.refresh(), throwsStateError);
  });
  test('普通应用锁与防共匪密码使用各自固定迭代次数', () {
    expect(AppLockService.appLockPinHashIterations, 100000);
    expect(AppLockService.duressModePinHashIterations, 10000);
  });

  test('防共匪密码独立保存且不影响普通密码错误计数', () async {
    await AppLockService.setPin('123456');

    expect(await AppLockService.setDuressModePin('123456'), isFalse);
    expect(await AppLockService.isDuressModeEnabled(), isFalse);

    expect(await AppLockService.setDuressModePin('654321'), isTrue);
    expect(await AppLockService.isDuressModeEnabled(), isTrue);
    expect(
      await AppLockService.verifyPin(
        '123456',
        wallet: null,
        accountSecurity: null,
      ),
      AppPinVerificationResult.verified,
    );
    expect(
      await AppLockService.verifyPin(
        '654321',
        wallet: null,
        accountSecurity: null,
      ),
      AppPinVerificationResult.duressMode,
    );
    expect(await AppLockService.getFailCount(), 0);
  });

  test('关闭普通应用锁会同步清除防共匪模式', () async {
    await AppLockService.setPin('123456');
    await AppLockService.setDuressModePin('654321');

    await AppLockService.removePin();

    expect(await AppLockService.isPinSet(), isFalse);
    expect(await AppLockService.isDuressModeEnabled(), isFalse);
  });

  testWidgets('防共匪密码两个输入框保持独立间距', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDuressModeSetupDialog(context),
            child: const Text('打开设置'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    final gap =
        tester.getTopLeft(fields.at(1)).dy -
        tester.getBottomLeft(fields.at(0)).dy;
    expect(gap, greaterThanOrEqualTo(16));
  });

  testWidgets('数字键盘连续按下六位时完整保留输入顺序', (tester) async {
    String? verifiedPin;
    AppLockService.debugConfigureForTest(
      isLocked: () async => false,
      verifyPin: (pin) async {
        verifiedPin = pin;
        return AppPinVerificationResult.verified;
      },
    );
    await tester.pumpWidget(
      const TestLanguageApp(home: PinInputPage(mode: PinInputMode.verify)),
    );
    await tester.pump();

    for (final digit in <int>[1, 2, 3, 4, 5, 6]) {
      await tester.tap(find.text('$digit'), warnIfMissed: false);
    }
    await tester.pumpAndSettle();

    expect(verifiedPin, '123456');
  });

  testWidgets('单次命中防共匪密码立即落门闩、擦除并退出', (tester) async {
    var latchCalls = 0;
    var wipeCalls = 0;
    var exitCalls = 0;
    final events = <String>[];
    AppLockService.debugConfigureForTest(
      isLocked: () async => false,
      verifyPin: (pin) async => pin == '654321'
          ? AppPinVerificationResult.duressMode
          : AppPinVerificationResult.rejected,
      latchPersistentWipe: () async {
        latchCalls += 1;
        events.add('latch');
      },
      wipeAllData: () async {
        wipeCalls += 1;
        events.add('wipe');
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') {
          exitCalls += 1;
          events.add('exit');
        }
        return null;
      },
    );
    const securityChannel = MethodChannel('citizenapp/security');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      securityChannel,
      (call) async {
        events.add(call.method);
        return null;
      },
    );
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        securityChannel,
        null,
      );
    });

    await tester.pumpWidget(
      const TestLanguageApp(home: PinInputPage(mode: PinInputMode.verify)),
    );
    await tester.pump();
    await _enterSixDigitPin(tester, <int>[6, 5, 4, 3, 2, 1]);
    // 第一个新帧先提交不可返回的中性遮蔽页，随后才开始后台擦除。 / The first new frame first submits a neutral blocking page that cannot be returned, and then begins to erase the background.
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('密码错误'), findsNothing);
    expect(latchCalls, 1);
    expect(wipeCalls, 1);
    expect(exitCalls, 1);
    expect(events, <String>[
      'latch',
      'beginEmergencyWipe',
      'wipe',
      'finishEmergencyWipe',
      'exit',
    ]);
  });

  testWidgets('单次命中但擦除门闩失败时不得退出或启动擦除', (tester) async {
    var wipeCalls = 0;
    var exitCalls = 0;
    AppLockService.debugConfigureForTest(
      isLocked: () async => false,
      verifyPin: (_) async => AppPinVerificationResult.duressMode,
      latchPersistentWipe: () async => throw StateError('latch failed'),
      wipeAllData: () async => wipeCalls += 1,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exitCalls += 1;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      const TestLanguageApp(home: PinInputPage(mode: PinInputMode.verify)),
    );
    await tester.pump();
    await _enterSixDigitPin(tester, <int>[6, 5, 4, 3, 2, 1]);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('操作未完成，请稍后重试'), findsOneWidget);
    expect(wipeCalls, 0);
    expect(exitCalls, 0);
  });
}

Future<void> _enterSixDigitPin(WidgetTester tester, List<int> digits) async {
  for (final digit in digits) {
    await tester.tap(find.text('$digit'));
    await tester.pump();
  }
}
