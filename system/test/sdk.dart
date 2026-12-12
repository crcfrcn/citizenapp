// 装配真实 CitizenSDK 测试会话和受控宿主边界。

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:citizen_system/sdk.dart';
import 'bind.dart' as c;
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' hide Size;
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';

// 以真实Core会话提供测试装配，只替换明确的业务及系统资源边界。 / Test assembly is provided with real Core sessions, and only clear business and system resource boundaries are replaced.

// 测试读取SDK正式链规，不维护国家名称或链参数副本。
CitizenNetwork? _testNetwork;
CitizenNetwork get testCitizenNetwork =>
    _testNetwork ??= TestSdkBoundary.network('CN');
CitizenStorageScope get testCitizenScope => CitizenStorageScope(
  testCitizenNetwork,
  '${testCitizenNetwork.chainId}-${testCitizenNetwork.genesisHash.substring(2)}/${'a' * 32}',
);

// 同一用例可顺序打开多个真实SDK；物理通道只安装一次，最后一个会话关闭后归还。 / The same use case can open multiple real SDKs sequentially; the physical channel is only installed once, and the last session is closed and returned.
TestSdkBoundary? _activeFixture;
int _fixtureUsers = 0;
TestSdkBoundary _acquireFixture() {
  final current = _activeFixture;
  if (current != null) {
    _fixtureUsers++;
    return current;
  }
  final path = TestSdkBoundary.path;
  final work = Platform.environment['CITIZENSDK_TEST_WORK_DIR'];
  if (path == null ||
      !File(path).isAbsolute ||
      !File(path).existsSync() ||
      work == null ||
      !Directory(work).isAbsolute ||
      !Directory(work).existsSync()) {
    throw StateError('通过 App 宿主测试入口交付原生 SDK 夹具和独占工作目录。');
  }
  final created = TestSdkBoundary()..install();
  _activeFixture = created;
  _fixtureUsers = 1;
  return created;
}

Future<void> _releaseFixture(TestSdkBoundary fixture) async {
  _fixtureUsers--;
  if (_fixtureUsers == 0) {
    await fixture.dispose();
    _activeFixture = null;
  }
}

/// 每例使用真实Core；只有明确选择的钱包、系统金库、显示和摄像资源才启用。 / Each case uses real Core; only clearly selected wallets, system vaults, display and camera resources are enabled.
/// 原生测试库由本轮正式SDK构建交付，不接受业务结果处理器或旧协议。 / The native test library is delivered by this round of official SDK construction, and does not accept business result processors or old protocols.
class TestCitizenSdkHarness {
  TestCitizenSdkHarness({
    int modules = CitizenSdkModules.qr,
    int vaultMode = 0,
    bool physicalUi = false,
    Future<void> Function(CitizenSdk sdk)? initialize,
  }) {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() async {
      final opened = await openTestSdk(
        modules: modules,
        vaultMode: vaultMode,
        physicalUi: physicalUi,
      );
      fixture = opened.fixture;
      sdk = opened.sdk;
      await initialize?.call(sdk);
    });
  }
  late TestSdkBoundary fixture;
  late CitizenSdk sdk;
}

/// 单个用例内打开明确模块的真实会话；测试结束等待SDK实际关闭，再交还物理通道。 / Open the real session of the clear module in a single use case; wait for the SDK to actually close after the test, and then return the physical channel.
Future<({CitizenSdk sdk, TestSdkBoundary fixture})> openTestSdk({
  int modules = CitizenSdkModules.qr,
  int vaultMode = 0,
  bool physicalUi = false,
}) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fixture = _acquireFixture();
  CitizenSdk? session;
  addTearDown(() async {
    try {
      await session?.close();
    } finally {
      await _releaseFixture(fixture);
    }
  });
  fixture.physicalUi = fixture.physicalUi || physicalUi;
  final sdk = await CitizenSdk.open(modules: modules);
  session = sdk;
  if ((modules & (CitizenSdkModules.wallet | CitizenSdkModules.signing)) != 0) {
    expect(fixture.vault(fixture.handles.values.last, vaultMode), 0);
  }
  return (sdk: sdk, fixture: fixture);
}

/// 业务函数输入夹具，不实现或冒充SDK；未配置读取立即失败。 / Business function input fixtures, does not implement or impersonate SDK; unconfigured reading will fail immediately.
class TestChainReads {
  const TestChainReads();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('未配置业务函数${invocation.memberName}');
  Future<CitizenCapabilitySnapshot> getCapabilities() =>
      noSuchMethod(Invocation.method(#getCapabilities, []))
          as Future<CitizenCapabilitySnapshot>;
  Future<String> getGenesisHash() =>
      noSuchMethod(Invocation.method(#getGenesisHash, [])) as Future<String>;
  Future<CitizenBlockRef> getFinalizedHead() =>
      noSuchMethod(Invocation.method(#getFinalizedHead, []))
          as Future<CitizenBlockRef>;
  Future<CitizenBlockRef> getBestHead() =>
      noSuchMethod(Invocation.method(#getBestHead, []))
          as Future<CitizenBlockRef>;
  Future<CitizenBlockRef> getFinalizedBlockAt(BigInt number) =>
      noSuchMethod(Invocation.method(#getFinalizedBlockAt, [number]))
          as Future<CitizenBlockRef>;
  Future<CitizenBlockRef> resolveFinalizedBlock(String hash, BigInt number) =>
      noSuchMethod(Invocation.method(#resolveFinalizedBlock, [hash, number]))
          as Future<CitizenBlockRef>;
  Future<CitizenChainSyncStatus> getSyncStatus() =>
      noSuchMethod(Invocation.method(#getSyncStatus, []))
          as Future<CitizenChainSyncStatus>;
  Future<CitizenBlockHeader> getBlockHeader(CitizenBlockRef block) =>
      noSuchMethod(Invocation.method(#getBlockHeader, [block]))
          as Future<CitizenBlockHeader>;
  Future<CitizenBlockBody> getBlockBody(CitizenBlockRef block) =>
      noSuchMethod(Invocation.method(#getBlockBody, [block]))
          as Future<CitizenBlockBody>;
  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef block) =>
      noSuchMethod(Invocation.method(#getRuntimeContext, [block]))
          as Future<CitizenRuntimeContext>;
  Future<Uint8List?> getStorage(CitizenBlockRef block, Uint8List key) =>
      noSuchMethod(Invocation.method(#getStorage, [block, key]))
          as Future<Uint8List?>;
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) =>
      noSuchMethod(Invocation.method(#getStorageBatch, [block, keys]))
          as Future<List<Uint8List?>>;
  Future<List<Uint8List>> getStorageKeysPaged(
    CitizenBlockRef block,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit = 1000,
  }) =>
      noSuchMethod(
            Invocation.method(
              #getStorageKeysPaged,
              [block, prefix],
              {#startKey: startKey, #limit: limit},
            ),
          )
          as Future<List<Uint8List>>;
  Future<Uint8List> callRuntimeApi(
    CitizenBlockRef block,
    String method,
    Uint8List arguments,
  ) =>
      noSuchMethod(
            Invocation.method(#callRuntimeApi, [block, method, arguments]),
          )
          as Future<Uint8List>;
  Future<Uint8List?> getSystemEvents(CitizenBlockRef block) =>
      noSuchMethod(Invocation.method(#getSystemEvents, [block]))
          as Future<Uint8List?>;
  Future<CitizenChainState> exportState() =>
      noSuchMethod(Invocation.method(#exportState, []))
          as Future<CitizenChainState>;
  Future<void> importState(CitizenChainState state) =>
      noSuchMethod(Invocation.method(#importState, [state])) as Future<void>;
  Future<CitizenAccountBalance> getAccountBalance(String accountId) =>
      noSuchMethod(Invocation.method(#getAccountBalance, [accountId]))
          as Future<CitizenAccountBalance>;
  Future<List<CitizenAccountBalance>> getAccountBalances(
    List<String> accountIds,
  ) =>
      noSuchMethod(Invocation.method(#getAccountBalances, [accountIds]))
          as Future<List<CitizenAccountBalance>>;
  Future<CitizenAccountNonce> getAccountNonce(String accountId) =>
      noSuchMethod(Invocation.method(#getAccountNonce, [accountId]))
          as Future<CitizenAccountNonce>;
  Future<CitizenFeeSnapshot> getFeeSnapshot() =>
      noSuchMethod(Invocation.method(#getFeeSnapshot, []))
          as Future<CitizenFeeSnapshot>;
}

/// 业务函数输入夹具，不实现或冒充SDK；未配置读取立即失败。 / Business function input fixtures, does not implement or impersonate SDK; unconfigured reading will fail immediately.
class TestTransactionCalls {
  const TestTransactionCalls();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('未配置业务函数${invocation.memberName}');
  Future<CitizenPreparedTransaction> prepareTransaction(
    Uint8List sourceAccountId,
    Uint8List callData,
  ) =>
      noSuchMethod(
            Invocation.method(#prepareTransaction, [sourceAccountId, callData]),
          )
          as Future<CitizenPreparedTransaction>;
  Future<void> cancelPreparedTransaction(String preparationId) =>
      noSuchMethod(
            Invocation.method(#cancelPreparedTransaction, [preparationId]),
          )
          as Future<void>;
  Future<CitizenTransactionExecution> executePreparedTransaction(
    String preparationId,
  ) =>
      noSuchMethod(
            Invocation.method(#executePreparedTransaction, [preparationId]),
          )
          as Future<CitizenTransactionExecution>;
  Future<CitizenTransactionExecutionCompleted>
  consumePreparedTransactionQrResponse(String executionId, String response) =>
      noSuchMethod(
            Invocation.method(#consumePreparedTransactionQrResponse, [
              executionId,
              response,
            ]),
          )
          as Future<CitizenTransactionExecutionCompleted>;
  Future<void> cancelPreparedTransactionExecution(String executionId) =>
      noSuchMethod(
            Invocation.method(#cancelPreparedTransactionExecution, [
              executionId,
            ]),
          )
          as Future<void>;
}

/// 业务函数输入夹具，不实现或冒充SDK；未配置读取立即失败。 / Business function input fixtures, does not implement or impersonate SDK; unconfigured reading will fail immediately.
class TestHistoryReads {
  const TestHistoryReads();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('未配置业务函数${invocation.memberName}');
  Future<CitizenTransactionHistoryPage> getTransactionHistory({
    String? beforeExecutionId,
    int limit = 100,
  }) =>
      noSuchMethod(
            Invocation.method(#getTransactionHistory, [], {
              #beforeExecutionId: beforeExecutionId,
              #limit: limit,
            }),
          )
          as Future<CitizenTransactionHistoryPage>;
  Future<CitizenTransactionHistoryPage> syncTransactionHistory() =>
      noSuchMethod(Invocation.method(#syncTransactionHistory, []))
          as Future<CitizenTransactionHistoryPage>;
}

/// 业务函数输入夹具，不实现或冒充SDK；未配置读取立即失败。 / Business function input fixtures, does not implement or impersonate SDK; unconfigured reading will fail immediately.
class TestWalletReads {
  const TestWalletReads();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('未配置业务函数${invocation.memberName}');
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      noSuchMethod(Invocation.method(#getWalletState, []))
          as CitizenSdkOperation<CitizenWalletState>;
}

/// 合成公开资料，不对应真实钱包；UI用例显式选择此夹具，绝不访问设备金库。 / Synthetic public information does not correspond to real wallets; UI use cases explicitly select this fixtures and never access the device vault.
String get testCitizenAccountId => '0x${List.filled(32, '01').join()}';
CitizenWalletProfile testCitizenWalletProfile() => CitizenWalletProfile(
  walletIndex: 0,
  walletName: '钱包0',
  masterAccountId: testCitizenAccountId,
  origin: CitizenWalletOrigin.created,
  createdAtMillis: BigInt.one,
  activeAccountId: testCitizenAccountId,
  accounts: [
    CitizenAccount(
      index: 0,
      accountId: testCitizenAccountId,
      cc58Address: citizenCc58FromAccountId(
        testCitizenNetwork,
        testCitizenAccountId,
      ),
      name: '钱包0',
      createdAtMillis: BigInt.one,
      isActive: true,
    ),
  ],
);
CitizenWalletState testCitizenWalletState() => CitizenWalletState(
  revision: BigInt.one,
  activeWalletIndex: 0,
  hotProfile: testCitizenWalletProfile(),
  accounts: [
    CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: testCitizenAccountId,
      cc58Address: citizenCc58FromAccountId(
        testCitizenNetwork,
        testCitizenAccountId,
      ),
      name: '钱包0',
      createdAtMillis: BigInt.one,
      isDefault: true,
    ),
  ],
  initializationState: CitizenWalletInitializationState.ready,
  cleanupPending: false,
);

/// 立即交付合成结果的测试操作；不模拟原生排空或声称测试取消能力。 / Immediately deliver the test operation of the synthetic results; do not simulate the native emptying or claim the ability to cancel the test.
/// 取消/迟到等场景须由对应测试显式提供可控的CitizenSdkOperation。 / Scenarios such as cancellation/lateness must be explicitly provided with controllable CitizenSdkOperation by the corresponding test.
CitizenSdkOperation<T> testCitizenOperation<T>(FutureOr<T> Function() result) =>
    CitizenSdkOperation<T>(
      operationId: (++_testOperationId).toString(),
      result: Future<T>.sync(result),
      cancel: () async => false,
    );
int _testOperationId = 0;

/// 替换转账界面与原生 SDK 之间的边界，夹具不自行读取链或构造交易。
final class TestOnchainTransfers implements CitizenOnchainTransfers {
  TestOnchainTransfers({
    this.preview,
    this.confirm,
    this.watch,
    this.read,
    this.consume,
  });

  final Future<CitizenOnchainTransferPreview> Function(
    CitizenOnchainTransferDraft,
  )?
  preview;
  final Future<CitizenTransactionExecution> Function(String)? confirm;
  final Stream<CitizenTransactionHistoryRecord> Function(
    CitizenOnchainTransferPreview,
  )?
  watch;
  final Future<CitizenTransactionHistoryRecord?> Function(
    CitizenOnchainTransferPreview,
  )?
  read;
  final Future<CitizenTransactionExecutionCompleted> Function(String, String)?
  consume;
  final qrCancelled = <String>[];
  final drafts = <CitizenOnchainTransferDraft>[];
  final confirmed = <String>[];
  final cancelled = <String>[];

  @override
  Future<CitizenOnchainTransferPreview> previewOnchainTransfer(
    CitizenOnchainTransferDraft draft,
  ) {
    drafts.add(draft);
    return preview!(draft);
  }

  @override
  Future<CitizenTransactionExecution> confirmOnchainTransfer(String id) {
    confirmed.add(id);
    return confirm!(id);
  }

  @override
  Future<void> cancelOnchainTransfer(String id) async {
    cancelled.add(id);
  }

  @override
  Future<CitizenTransactionExecutionCompleted>
  consumePreparedTransactionQrResponse(String executionId, String response) =>
      consume!(executionId, response);

  @override
  Future<void> cancelPreparedTransactionExecution(String executionId) async {
    qrCancelled.add(executionId);
  }

  @override
  Future<CitizenTransactionHistoryRecord?> getOnchainTransferRecord(
    CitizenOnchainTransferPreview transfer,
  ) async => read?.call(transfer);

  @override
  Stream<CitizenTransactionHistoryRecord> watchOnchainTransfer(
    CitizenOnchainTransferPreview transfer,
  ) => watch?.call(transfer) ?? const Stream.empty();
}

class TestCitizenTransactionFlow extends TestTransactionCalls {
  Future<CitizenPreparedTransaction> Function(Uint8List, Uint8List)? prepare;
  Future<CitizenTransactionExecution> Function(String)? execute;
  Future<CitizenTransactionExecutionCompleted> Function(String, String)?
  consume;
  Future<void> Function(String)? cancel;
  int prepareCount = 0, executeCount = 0, consumeCount = 0, cancelCount = 0;
  Uint8List? callData;
  @override
  Future<CitizenPreparedTransaction> prepareTransaction(
    Uint8List sourceAccountId,
    Uint8List callData,
  ) async {
    prepareCount++;
    this.callData = Uint8List.fromList(callData);
    if (prepare == null) throw UnimplementedError('未配置prepareTransaction');
    return prepare!(sourceAccountId, callData);
  }

  @override
  Future<CitizenTransactionExecution> executePreparedTransaction(
    String preparationId,
  ) async {
    executeCount++;
    if (execute == null) {
      throw UnimplementedError('未配置executePreparedTransaction');
    }
    return execute!(preparationId);
  }

  @override
  Future<CitizenTransactionExecutionCompleted>
  consumePreparedTransactionQrResponse(
    String executionId,
    String response,
  ) async {
    consumeCount++;
    if (consume == null) {
      throw UnimplementedError('未配置consumePreparedTransactionQrResponse');
    }
    return consume!(executionId, response);
  }

  @override
  Future<void> cancelPreparedTransactionExecution(String executionId) async {
    cancelCount++;
    if (cancel == null) {
      throw UnimplementedError('未配置cancelPreparedTransactionExecution');
    }
    await cancel!(executionId);
  }
}

// App通道的宿主测试装配。这里只投影公开C结果，业务状态由真实Core产生。
class TestSdkBoundary {
  static final path = Platform.environment['CITIZENSDK_TEST_LIBRARY'];
  static File _sourceFile(String name) {
    final root = Platform.environment['CITIZENSDK_TEST_INPUTS'];
    if (root == null ||
        !File(root).isAbsolute ||
        name.split('/').contains('..')) {
      throw StateError('缺少冻结SDK测试输入');
    }
    final relative = name.startsWith('chains/') ? 'assets/$name' : name;
    final file = File('$root/$relative');
    if (!file.existsSync()) throw StateError('SDK测试输入缺失：$name');
    return file;
  }

  static CitizenNetwork network(
    String code, {
    int modules = CitizenSdkModules.full,
  }) => CitizenNetwork.fromConfiguration(
    code,
    _sourceFile(
      'assets/chains/citizenchain-${code.toLowerCase()}.json',
    ).readAsBytesSync(),
    modules: modules,
  );
  static Future<CitizenRuntimeContext> runtimeContext(
    CitizenBlockRef block, {
    int specVersion = 1,
    int transactionVersion = 4,
  }) async => CitizenRuntimeContext(
    block: block,
    specVersion: specVersion,
    transactionVersion: transactionVersion,
    metadata: _hex(_sourceFile('personal.hex').readAsStringSync().trim()),
  );
  late final library = DynamicLibrary.open(
    path ?? (throw StateError('缺少SDK测试库')),
  );
  late final api = c.Bindings(library);
  late final open = library
      .lookupFunction<Uint64 Function(Uint32), int Function(int)>(
        'app_sdk_open',
      );
  late final close = library
      .lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'app_sdk_close',
      );
  late final vault = library
      .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
        'app_sdk_vault',
      );
  late final vaultPending = library
      .lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'app_sdk_vault_pending',
      );
  late final vaultComplete = library
      .lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
        'app_sdk_vault_complete',
      );
  late final store = library
      .lookupFunction<
        Int32 Function(Uint64, Int32, Int32),
        int Function(int, int, int)
      >('app_sdk_store');
  late final storePending = library
      .lookupFunction<Int32 Function(Uint64), int Function(int)>(
        'app_sdk_store_pending',
      );
  late final vaultFailure = library
      .lookupFunction<
        Int32 Function(Uint64, Int32, Int32),
        int Function(int, int, int)
      >('app_sdk_vault_failure');
  late final counter = library
      .lookupFunction<Uint64 Function(Uint64, Uint32), int Function(int, int)>(
        'app_sdk_counter',
      );
  late final preparedOwnership = library
      .lookupFunction<Int32 Function(), int Function()>(
        'app_sdk_prepared_ownership',
      );
  late final _next = library
      .lookupFunction<
        Int32 Function(Uint64, Pointer<c.citizensdk_event>),
        int Function(int, Pointer<c.citizensdk_event>)
      >('app_sdk_next_event');
  static const method = MethodChannel('citizenapp/sdk'),
      events = MethodChannel('citizenapp/sdk/events');
  final handles = <String, int>{};
  final calls = <String>[];
  final requests = <MethodCall>[];
  Iterable<MethodCall> resourceCalls(String resource, String method) =>
      requests.where(
        (call) =>
            call.method == method &&
            (resource == 'camera'
                ? (call.arguments as Map)['resource'].toString().startsWith(
                    'camera-',
                  )
                : (call.arguments as Map)['resource'] == resource),
      );
  final _pending = <String, (String, String, Map<String, Object?>)>{};
  final _resources = <String, (String, String, int)>{};
  final nativeResources = <String>{};
  final _cameras = <String, String>{};
  String _camera(String owner) => _cameras[owner] ?? 'camera-unopened';
  final diagnosticRows = <List<Object?>>[];
  int defaultVaultMode = 0, _resource = 0;
  bool malformed = false,
      physicalUi = false,
      earlyCameraClose = false,
      rejectDiagnostic = false;
  Completer<Uint8List>? revealBytes;
  Completer<void>? cameraDrain, cameraOpen;
  CitizenSdkErrorCode? cameraError;
  NativeCallable<Void Function(Uint64)>? _notification;
  late final _setNotify = library
      .lookupFunction<
        Void Function(Pointer<NativeFunction<Void Function(Uint64)>>),
        void Function(Pointer<NativeFunction<Void Function(Uint64)>>)
      >('app_sdk_set_notify');
  void install() {
    if (path == null || !File(path!).isAbsolute || !File(path!).existsSync()) {
      throw StateError('测试入口必须交付本轮SDK库');
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      calls.add(call.method);
      requests.add(call);
      final result = await _dispatch(
        call.method,
        Map<String, Object?>.from(call.arguments as Map),
      );
      return result;
    });
    _notification = NativeCallable<Void Function(Uint64)>.listener(
      (int _) => _poll(),
    )..keepIsolateAlive = false;
    _setNotify(_notification!.nativeFunction);
  }

  void _emit(String owner, String type, Map<String, Object?> data) {
    ServicesBinding.instance.channelBuffers.push(
      events.name,
      const StandardMethodCodec().encodeSuccessEnvelope({
        'session': owner,
        'type': type,
        ...data,
      }),
      (_) {},
    );
  }

  void emit(String kind, List<Object?> payload, {String? hostId}) {
    final owner = hostId ?? handles.keys.single;
    switch (kind) {
      case 'qrCapturePreview':
        _emit(owner, 'capture', {
          'resource': payload[0] == 'camera' ? _camera(owner) : payload[0],
          'preview': {
            'width': payload[1],
            'height': payload[2],
            'rotationDegrees': payload[3],
          },
        });
      case 'qrCaptureError':
        _emit(owner, 'capture', {
          'resource': _camera(owner),
          'error': {
            'code': payload[1].toString(),
            'message': payload[2] ?? '摄像资源失败',
            'stage': 'admission',
          },
        });
      case 'qrCaptureClosed':
        nativeResources.remove('$owner:camera');
        _emit(owner, 'capture', {'resource': _camera(owner), 'closed': true});
      case 'privateKeyClosed':
        nativeResources.remove('$owner:private');
        _emit(owner, 'privateKeyClosed', {'resource': 'private'});
      case 'qrCaptureProgress':
        _emit(owner, 'capture', {
          'resource': _camera(owner),
          'progress': payload.last,
        });
      default:
        throw StateError('未声明的显示资源事件：$kind');
    }
  }

  void scanText(String text, CitizenQrScanPurpose purpose, {String? hostId}) {
    final owner = hostId ?? handles.keys.single;
    if (!nativeResources.contains('$owner:camera')) throw StateError('没有活动相机');
    final result = _with(
      (m) => _qr(
        m.copy(
          (out, cap, n) => api.citizensdk_qr_parse(
            handles[owner]!,
            m.view(text),
            purpose.value,
            out,
            cap,
            n,
          ),
        ),
      ),
    );
    _emit(owner, 'capture', {
      'resource': _camera(owner),
      'result': {'purpose': purpose.name, 'document': result},
    });
  }

  Future<void> dispose() async {
    _setNotify(nullptr);
    _notification?.close();
    _notification = null;
    if (handles.isNotEmpty || _pending.isNotEmpty || _resources.isNotEmpty) {
      throw StateError('真实SDK资源尚未排空');
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(method, null);
    messenger.setMockMethodCallHandler(events, null);
  }

  List<String> decodeRgb(
    Uint8List rgb, {
    required int width,
    required int height,
  }) => _with((m) {
    if (rgb.length != width * height * 3) throw ArgumentError('RGB输入长度无效');
    final bytes = Uint8List(width * height);
    for (var i = 0; i < bytes.length; i++) {
      final p = i * 3;
      bytes[i] = (77 * rgb[p] + 150 * rgb[p + 1] + 29 * rgb[p + 2]) >> 8;
    }
    final size = m.alloc<Size>(sizeOf<Size>());
    final input = m.bytes(bytes);
    final first = api.citizensdk_qr_image_decode_luminance(
      input,
      bytes.length,
      width,
      height,
      width,
      nullptr,
      0,
      size,
    );
    if (first == c.CITIZENSDK_QR_IMAGE_NO_CODE) return <String>[];
    if (first != c.CITIZENSDK_QR_IMAGE_BUFFER_TOO_SMALL) {
      throw _failure(16, '二维码像素解码失败');
    }
    final out = m.alloc<Uint8>(size.value);
    _check(
      api.citizensdk_qr_image_decode_luminance(
        input,
        bytes.length,
        width,
        height,
        width,
        out,
        size.value,
        size,
      ),
    );
    return [utf8.decode(out.asTypedList(size.value))];
  });
  static Uint8List _hex(String value) {
    final s = value.startsWith('0x') ? value.substring(2) : value;
    return Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);
  }

  static String _hexText(List<int> value) =>
      '0x${value.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  static String _u64(int value) => BigInt.from(value).toUnsigned(64).toString();
  static void _check(int code) {
    if (code != 0) {
      throw PlatformException(
        code: 'citizensdk.$code',
        message: '真实Core拒绝测试调用',
      );
    }
  }

  T _with<T>(T Function(_SdkMemory) call) {
    final m = _SdkMemory(api);
    try {
      return call(m);
    } finally {
      m.release();
    }
  }

  void _poll() {
    for (final pair in handles.entries.toList()) {
      _with((m) {
        final event = m.alloc<c.citizensdk_event>(sizeOf<c.citizensdk_event>());
        while (_next(pair.value, event) == 1) {
          final v = event.ref;
          if (v.event_type == c.CITIZENSDK_EVENT_REQUEST_COMPLETED) {
            final key = '${pair.key}:${v.request_id}',
                pending = _pending.remove(key);
            if (pending == null) {
              _check(api.citizensdk_result_release(v.result));
              throw StateError('没有接纳的Core请求');
            }
            final (request, name, args) = pending;
            Object? value;
            Map<String, Object?>? error;
            var retained = false;
            try {
              final info = m.header<c.citizensdk_result_info>(
                sizeOf<c.citizensdk_result_info>(),
              );
              _check(api.citizensdk_result_get_info(v.result, info));
              _check(info.ref.error_code);
              if (name == 'reviewQrRequest') {
                final rid = _own(pair.key, 'review', v.result);
                retained = true;
                value = {
                  'resource': rid,
                  'document': _qr(
                    m.copy(
                      (p, n, r) =>
                          api.citizensdk_result_copy_qr(v.result, p, n, r),
                    ),
                  ),
                  'palletName': '',
                  'callName': '',
                  'callArguments': '',
                };
              } else if (name == 'inspectWallets') {
                final rid = _own(pair.key, 'inspection', v.result);
                retained = true;
                value = {'resource': rid, 'state': _wallet(m, v.result)};
              } else {
                value = _result(name, m, v.result, args, pair.key);
              }
            } on PlatformException catch (e) {
              error = {
                'code': e.code.substring(11),
                'message': e.message,
                'stage': 'validation',
              };
            } on CitizenSdkException catch (e) {
              error = {
                'code': '${e.code.index + 1}',
                'message': e.message,
                'stage': e.stage.name,
              };
            } finally {
              if (!retained) _check(api.citizensdk_result_release(v.result));
            }
            _requests.remove('${pair.key}:$request');
            final direct = _direct.remove(key);
            if (direct != null) {
              if (error != null) {
                direct.completeError(
                  PlatformException(
                    code: 'citizensdk.${error['code']}',
                    message: error['message'] as String?,
                  ),
                );
              } else {
                direct.complete(value);
              }
            } else {
              _emit(pair.key, 'operation', {
                'request': request,
                'error': ?error,
                if (error == null) 'value': value,
              });
            }
          } else {
            final data = <String, Object?>{'sequence': _u64(v.sequence)};
            switch (v.event_type) {
              case c.CITIZENSDK_EVENT_WALLET_CHANGED:
                _emit(pair.key, 'walletChanged', data);
              case c.CITIZENSDK_EVENT_HISTORY_CHANGED:
                _emit(pair.key, 'historyChanged', data);
              case c.CITIZENSDK_EVENT_LIFECYCLE_CHANGED:
                data['lifecycle'] =
                    CitizenSdkLifecycle.values[_life(m, pair.value) - 1].name;
                _emit(pair.key, 'lifecycleChanged', data);
              case c.CITIZENSDK_EVENT_CAPABILITIES_CHANGED:
                data['snapshot'] = _capabilities(m, pair.value);
                _emit(pair.key, 'capabilitiesChanged', data);
            }
          }
        }
      });
    }
  }

  String _own(String owner, String type, int handle) {
    final id = 'resource-${++_resource}';
    _resources[id] = (owner, type, handle);
    return id;
  }

  final _direct = <String, Completer<Object?>>{};
  final _requests = <String, int>{};
  Future<Object?> _begin(
    String owner,
    String name,
    Map<String, Object?> a, {
    String? request,
  }) async {
    final handle = handles[owner]!,
        id = _with((m) {
          final out = m.alloc<Uint64>(8);
          int code;
          final account = a['accountId'] as String?;
          switch (name) {
            case 'start':
              code = api.citizensdk_start(handle, out);
            case 'stop':
              code = api.citizensdk_stop(handle, out);
            case 'getWalletState':
            case 'inspectWallets':
              code = api.citizensdk_get_wallet_state(handle, out);
            case 'prepareWalletCreation':
              code = api.citizensdk_prepare_wallet_creation(
                handle,
                a['wordCount'] as int,
                m.view(a['password'] as String),
                out,
              );
            case 'commitWallet':
              code = api.citizensdk_commit_wallet_creation(
                handle,
                _owned(owner, a['resource'] as String).$3,
                out,
              );
            case 'importWallet':
              code = api.citizensdk_import_wallet(
                handle,
                m.view(a['mnemonic'] as String),
                m.view(a['password'] as String),
                out,
              );
            case 'addAccounts':
              final indices = (a['indices'] as List).cast<int>();
              final p = m.alloc<Uint32>(indices.length * 4);
              for (var i = 0; i < indices.length; i++) {
                p[i] = indices[i];
              }
              code = api.citizensdk_add_wallet_accounts_with_algorithm(
                handle,
                m.view(a['mnemonic'] as String),
                m.view(a['password'] as String),
                p,
                indices.length,
                a['derivation'] as int,
                out,
              );
            case 'addNextAccount':
              code = api.citizensdk_add_next_wallet_account_with_algorithm(
                handle,
                m.view(a['mnemonic'] as String),
                m.view(a['password'] as String),
                a['derivation'] as int,
                out,
              );
            case 'importColdAccount':
              final text = a['account'] as String;
              final accountName = m.view(a['nameValue'] as String);
              code = text.startsWith('0x')
                  ? api.citizensdk_import_cold_account_id(
                      handle,
                      m.account(text),
                      accountName,
                      out,
                    )
                  : api.citizensdk_import_cold_account_cc58(
                      handle,
                      m.view(text),
                      accountName,
                      out,
                    );
            case 'setActiveAccount':
              code = api.citizensdk_set_active_wallet_account(
                handle,
                m.account(account!),
                out,
              );
            case 'setActiveWallet':
              code = api.citizensdk_set_active_wallet(
                handle,
                int.parse(a['revision'] as String),
                a['walletIndex'] as int,
                out,
              );
            case 'renameWallet':
              code = api.citizensdk_rename_wallet(
                handle,
                int.parse(a['revision'] as String),
                a['walletIndex'] as int,
                m.view(a['nameValue'] as String),
                out,
              );
            case 'renameAccount':
              code = api.citizensdk_rename_account(
                handle,
                m.account(account!),
                m.view(a['nameValue'] as String),
                out,
              );
            case 'deleteAccount':
              code = api.citizensdk_delete_account(
                handle,
                m.account(account!),
                out,
              );
            case 'deleteWallet':
              code = api.citizensdk_delete_wallet(handle, out);
            case 'signAndDeleteWallet':
              code = api.citizensdk_sign_and_delete_wallet(handle, out);
            case 'reconcileCleanup':
              code = api.citizensdk_reconcile_wallet_cleanup(handle, out);
            case 'reorderAccountsWithoutDefaultChange':
            case 'beginDefaultAccountChange':
              final ids = (a['accountIds'] as List).cast<String>();
              final p = m.accounts(ids);
              code = name == 'beginDefaultAccountChange'
                  ? api.citizensdk_begin_default_account_change(
                      handle,
                      int.parse(a['revision'] as String),
                      p,
                      ids.length,
                      a['ttlSeconds'] as int,
                      out,
                    )
                  : api.citizensdk_reorder_wallet_accounts_without_default_change(
                      handle,
                      int.parse(a['revision'] as String),
                      p,
                      ids.length,
                      out,
                    );
            case 'consumeDefaultAccountChange':
              code = api.citizensdk_consume_default_account_change(
                handle,
                m.view(a['signingSession'] as String),
                m.view(a['response'] as String),
                out,
              );
            case 'sign':
              code = api.citizensdk_sign_wallet_payload(
                handle,
                m.account(account!),
                m.view(a['message'] as Uint8List),
                out,
              );
            case 'beginSigning':
              final transform =
                  CitizenSigningTransformKind.values
                      .singleWhere((v) => v.name == a['transform'])
                      .index +
                  1;
              code = api.citizensdk_begin_signing(
                handle,
                m.account(account!),
                m.view(a['payload'] as Uint8List),
                transform,
                m.view(a['domain'] as Uint8List),
                a['transport'] == null ? 0 : 1,
                a['opaqueAction'] as int,
                a['ttlSeconds'] as int,
                out,
              );
            case 'consumeExternalSignature':
              code = api.citizensdk_consume_external_signature(
                handle,
                m.view(a['signingSession'] as String),
                m.view(a['response'] as String),
                out,
              );
            case 'repairHot':
              code = api.citizensdk_repair_hot_wallet(
                handle,
                _owned(owner, a['resource'] as String).$3,
                a['walletIndex'] as int,
                out,
              );
            case 'diagnosticRename':
              code = api.citizensdk_rename_diagnostic_wallet(
                handle,
                _owned(owner, a['resource'] as String).$3,
                a['walletIndex'] as int,
                m.view(a['nameValue'] as String),
                out,
              );
            case 'diagnosticDelete':
              code = api.citizensdk_delete_diagnostic_wallet(
                handle,
                _owned(owner, a['resource'] as String).$3,
                a['walletIndex'] as int,
                out,
              );
            case 'reviewQrRequest':
              code = api.citizensdk_review_qr_sign_request(
                handle,
                m.view(a['text'] as String),
                out,
              );
            case 'signQrRequest':
              code = api.citizensdk_sign_qr_request(
                handle,
                _owned(owner, a['resource'] as String).$3,
                out,
              );
            case 'getFinalizedHead':
              code = api.citizensdk_get_finalized_head(handle, out);
            case 'getBestHead':
              code = api.citizensdk_get_best_head(handle, out);
            case 'getSyncStatus':
              code = api.citizensdk_get_sync_status(handle, out);
            case 'getFinalizedBlockAt':
              code = api.citizensdk_get_finalized_block_at(
                handle,
                int.parse(a['number'] as String),
                out,
              );
            case 'resolveFinalizedBlock':
              code = api.citizensdk_resolve_finalized_block(
                handle,
                m.bytes(a['hash'] as Uint8List),
                int.parse(a['number'] as String),
                out,
              );
            case 'getRuntimeContext':
              code = api.citizensdk_get_runtime_context_at(
                handle,
                m.blockMap(a['block'] as Map),
                out,
              );
            case 'getBlockHeader':
              code = api.citizensdk_get_block_header_at(
                handle,
                m.blockMap(a['block'] as Map),
                out,
              );
            case 'getBlockBody':
              code = api.citizensdk_get_block_body_at(
                handle,
                m.blockMap(a['block'] as Map),
                out,
              );
            case 'getStorage':
              code = api.citizensdk_get_storage_at(
                handle,
                m.blockMap(a['block'] as Map),
                m.view(a['key'] as Uint8List),
                out,
              );
            case 'getSystemEvents':
              code = api.citizensdk_get_system_events_at(
                handle,
                m.blockMap(a['block'] as Map),
                out,
              );
            case 'getAccountBalance':
              code = api.citizensdk_get_finalized_account_balance(
                handle,
                m.account(account!),
                out,
              );
            case 'getAccountBalances':
              final ids = (a['accountIds'] as List).cast<String>();
              code = api.citizensdk_get_finalized_account_balances(
                handle,
                m.accounts(ids),
                ids.length,
                out,
              );
            case 'getAccountNonce':
              code = api.citizensdk_get_account_nonce(
                handle,
                m.account(account!),
                out,
              );
            case 'getFeeSnapshot':
              code = api.citizensdk_get_best_fee_snapshot(handle, out);
            default:
              throw UnimplementedError('没有配置SDK测试调用：$name');
          }
          _check(code);
          return out.value;
        });
    final key = '$owner:$id';
    _pending[key] = (request ?? '', name, a);
    if (request != null) {
      _requests['$owner:$request'] = id;
      return _u64(id);
    }
    final done = Completer<Object?>();
    _direct[key] = done;
    return done.future;
  }

  (String, String, int) _owned(String owner, String id) {
    final value = _resources[id];
    if (value == null || value.$1 != owner) {
      throw PlatformException(code: 'citizensdk.2');
    }
    return value;
  }

  int _life(_SdkMemory m, int handle) {
    final p = m.alloc<Uint32>(4);
    _check(api.citizensdk_get_lifecycle(handle, p));
    return p.value;
  }

  Future<Object?> _dispatch(String name, Map<String, Object?> a) async {
    if (name == 'catalog') {
      return _with((m) {
        final list =
            jsonDecode(utf8.decode(m.copy(api.citizensdk_networks))) as List;
        return {
          'defaultAccountDerivation': api
              .citizensdk_default_account_algorithm(),
          'countries': list.map((raw) {
            final v = Map<String, Object?>.from(raw as Map);
            return {
              'countryCode': v['countryCode'],
              'info': {...v, 'chainId': v['id']},
            };
          }).toList(),
        };
      });
    }
    if (name == 'prepareNetwork') {
      final code = a['countryCode'] as String;
      final bytes = _sourceFile(
        'chains/citizenchain-${code.toLowerCase()}.json',
      ).readAsBytesSync();
      return _with((m) {
        final json = m.copy(
          (p, n, r) => api.citizensdk_validate_network(
            m.view(code),
            m.view(bytes),
            a['modules'] as int,
            p,
            n,
            r,
          ),
        );
        final info = Map<String, Object?>.from(
          jsonDecode(utf8.decode(json)) as Map,
        );
        return {
          'configurationData': bytes,
          'info': {
            ...(jsonDecode(utf8.decode(bytes)) as Map)['properties'] as Map,
            ...info,
          },
        };
      });
    }
    if (name == 'verify') {
      return _with((m) {
        final valid = m.alloc<Uint8>(1);
        _check(
          api.citizensdk_verify_signature(
            m.account(_hexText(a['accountId'] as Uint8List)),
            m.view(a['signature'] as Uint8List),
            m.view(a['message'] as Uint8List),
            valid,
          ),
        );
        return valid.value == 1;
      });
    }
    if (name == 'encodeSigningPayload') {
      return _with(
        (m) => m.copy(
          (p, n, r) => api.citizensdk_encode_signing_payload(
            a['kind'] as int,
            m.view(a['fieldsJson'] as String),
            m.view(a['bytes'] as Uint8List),
            p,
            n,
            r,
          ),
        ),
      );
    }
    final owner = a['session'] as String;
    if (name == 'open') {
      final handle = open(a['modules'] as int);
      if (handle == 0) throw StateError('真实Core创建失败');
      handles[owner] = handle;
      if (defaultVaultMode != 0) _check(vault(handle, defaultVaultMode));
      return _with(
        (m) => {
          'storageScope': a['modules'] == CitizenSdkModules.qr
              ? ''
              : m.text(
                  (p, n, r) => api.citizensdk_instance_scope(handle, p, n, r),
                ),
          'lifecycle': CitizenSdkLifecycle.values[_life(m, handle) - 1].name,
        },
      );
    }
    final handle = handles[owner] ?? (throw StateError('SDK会话已经关闭'));
    if (name == 'operation') {
      return _begin(
        owner,
        a['name'] as String,
        a,
        request: a['request'] as String,
      );
    }
    if (name == 'cancelOperation') {
      return _with((m) {
        final id = _requests['$owner:${a['request']}'];
        if (id == null) return false;
        _check(api.citizensdk_cancel_request(handle, id));
        return true;
      });
    }
    if (name == 'close') {
      for (final type in ['camera', 'private']) {
        if (nativeResources.contains('$owner:$type')) {
          await _closeResource(owner, type);
        }
      }
      for (final id
          in _resources.keys
              .where((id) => _resources[id]!.$1 == owner)
              .toList()) {
        await _closeResource(owner, id);
      }
      if (_with((m) => _life(m, handle)) == c.CITIZENSDK_LIFECYCLE_RUNNING) {
        await _begin(owner, 'stop', {});
      }
      _check(close(handle));
      handles.remove(owner);
      return null;
    }
    switch (name) {
      case 'setWalletPrompt':
        return null;
      case 'getCapabilities':
        return _with((m) => _capabilities(m, handle));
      case 'getGenesisHash':
        return _with((m) {
          final p = m.alloc<Uint8>(32);
          _check(api.citizensdk_get_genesis_hash(handle, p));
          return Uint8List.fromList(p.asTypedList(32));
        });
      case 'validatePassword':
      case 'validateMnemonic':
        return _with((m) {
          final p = m.header<c.citizensdk_wallet_input_validation_v1>(
            sizeOf<c.citizensdk_wallet_input_validation_v1>(),
          );
          _check(
            api.citizensdk_validate_wallet_input(
              name == 'validatePassword' ? 1 : 2,
              m.view((a['password'] ?? a['mnemonic']) as String),
              name == 'validatePassword' ? 0 : a['wordCount'] as int,
              p,
            ),
          );
          return {
            'reason': CitizenWalletInputReason.values[p.ref.reason].name,
            'position': p.ref.position == 0xffffffff ? null : p.ref.position,
          };
        });
      case 'wordSuggestions':
        return _with(
          (m) => m
              .text(
                (p, n, r) => api.citizensdk_wallet_word_suggestions(
                  m.view(a['prefix'] as String),
                  p,
                  n,
                  r,
                ),
              )
              .split('\n'),
        );
      case 'encodeAccountId':
        return _with(
          (m) => m.text(
            (p, n, r) => api.citizensdk_qr_encode_account_id(
              handle,
              m.account(a['accountId'] as String),
              p,
              n,
              r,
            ),
          ),
        );
      case 'parseQr':
      case 'parseForPurpose':
        return _with((m) {
          final qr = _qr(
            m.copy(
              (p, n, r) => api.citizensdk_qr_parse(
                handle,
                m.view(a['text'] as String),
                name == 'parseQr' ? 0 : a['purpose'] as int,
                p,
                n,
                r,
              ),
            ),
          );
          return name == 'parseQr'
              ? qr
              : {
                  'purpose': CitizenQrScanPurpose.values
                      .singleWhere((v) => v.value == a['purpose'])
                      .name,
                  'document': qr,
                };
        });
      case 'encodeDocument':
        return _with(
          (m) => _qr(
            m.copy(
              (p, n, r) => api.citizensdk_qr_encode_document(
                handle,
                m.view(a['input'] as String),
                p,
                n,
                r,
              ),
            ),
          ),
        );
      case 'qrEncoder':
      case 'qrDecoder':
        return _with((m) {
          final input = (a['text'] as String?) ?? '';
          final bytes = utf8.encode(input),
              transport = api.citizensdk_qr_transport_open(
                name == 'qrEncoder' ? 1 : 2,
                m.bytes(bytes),
                bytes.length,
              );
          if (transport == 0) throw PlatformException(code: 'citizensdk.1');
          final profile =
              jsonDecode(utf8.decode(_packet(m, 0, '').sublist(2))) as Map;
          return {
            'resource': _own(owner, 'transport', transport),
            'profile': {
              for (final e in profile.entries) _camel(e.key as String): e.value,
            },
          };
        });
      case 'transportNext':
        return _with((m) {
          final packet = _packet(
            m,
            _owned(owner, a['resource'] as String).$3,
            a['text'] as String,
          );
          return {
            'text': utf8.decode(packet.sublist(2)),
            'progress': packet[1],
            'animated': packet[0] == 1 && packet[1] != 0,
            'complete': packet[0] == 2,
          };
        });
      case 'encodeQr':
        return _with((m) {
          final bytes = utf8.encode(a['text'] as String),
              width = m.alloc<Uint32>(4),
              height = m.alloc<Uint32>(4),
              size = m.alloc<Size>(sizeOf<Size>());
          final first = api.citizensdk_qr_image_encode_text(
            m.bytes(bytes),
            bytes.length,
            a['scale'] as int,
            nullptr,
            0,
            width,
            height,
            size,
          );
          if (first != c.CITIZENSDK_QR_IMAGE_BUFFER_TOO_SMALL) {
            throw _failure(9, '二维码长度查询无效');
          }
          final output = m.alloc<Uint8>(size.value);
          _check(
            api.citizensdk_qr_image_encode_text(
              m.bytes(bytes),
              bytes.length,
              a['scale'] as int,
              output,
              size.value,
              width,
              height,
              size,
            ),
          );
          return {
            'width': width.value,
            'height': height.value,
            'luminance': Uint8List.fromList(output.asTypedList(size.value)),
          };
        });
      case 'decodeLuminance':
        return _with((m) {
          final size = m.alloc<Size>(sizeOf<Size>()),
              bytes = a['bytes'] as Uint8List;
          var code = api.citizensdk_qr_image_decode_luminance(
            m.bytes(bytes),
            bytes.length,
            a['width'] as int,
            a['height'] as int,
            a['width'] as int,
            nullptr,
            0,
            size,
          );
          if (code != 0 && code != 6) _check(code);
          final output = m.alloc<Uint8>(size.value);
          _check(
            api.citizensdk_qr_image_decode_luminance(
              m.bytes(bytes),
              bytes.length,
              a['width'] as int,
              a['height'] as int,
              a['width'] as int,
              output,
              size.value,
              size,
            ),
          );
          return _qr(
            m.copy(
              (p, n, r) => api.citizensdk_qr_parse(
                handle,
                m.view(Uint8List.fromList(output.asTypedList(size.value))),
                0,
                p,
                n,
                r,
              ),
            ),
          );
        });
      case 'prepareAccountAuthorization':
        return _with((m) {
          final data =
              jsonDecode(
                    utf8.decode(
                      m.copy(
                        (p, n, r) =>
                            api.citizensdk_qr_prepare_account_authorization(
                              handle,
                              a['action'] as int,
                              m.view(a['payload'] as Uint8List),
                              m.view(a['accountId'] as String),
                              p,
                              n,
                              r,
                            ),
                      ),
                    ),
                  )
                  as Map;
          final slot = data['slot'] as int?;
          final wallets = data['wallet_accounts'] as List<dynamic>?;
          return {
            'currentAccountId': slot == null ? null : wallets![slot],
            for (final e in data.entries)
              _camel(e.key as String): e.key == 'reason'
                  ? CitizenQrAuthorizationReason.values[e.value as int].name
                  : e.value,
          };
        });
      case 'createQrSignRequest':
        return _with((m) {
          final text = m.copy(
            (p, n, r) => api.citizensdk_qr_create_sign_request(
              handle,
              a['action'] as int,
              m.account(_hexText(a['accountId'] as Uint8List)),
              m.view(a['payload'] as Uint8List),
              a['ttlSeconds'] as int,
              p,
              n,
              r,
            ),
          );
          return _qr(
            m.copy(
              (p, n, r) =>
                  api.citizensdk_qr_parse(handle, m.view(text), 0, p, n, r),
            ),
          );
        });
      case 'validateQrSignResponse':
        return _with((m) {
          _check(
            api.citizensdk_qr_validate_sign_response(
              handle,
              m.view(a['signingSession'] as String),
              m.view(a['response'] as String),
            ),
          );
          return null;
        });
      case 'consumeQrSignResponse':
        return _with(
          (m) => m.copy(
            (p, n, r) => api.citizensdk_qr_consume_sign_response_bytes(
              handle,
              m.view(a['response'] as String),
              p,
              n,
              r,
            ),
          ),
        );
      case 'cancelQrSignRequest':
        return _with((m) {
          final p = m.alloc<Uint8>(1);
          _check(
            api.citizensdk_qr_cancel_sign_request(
              handle,
              m.view(a['requestId'] as String),
              p,
            ),
          );
          return p.value == 1;
        });
      case 'cancelSigning':
        return _with((m) {
          final p = m.alloc<Uint8>(1);
          _check(
            api.citizensdk_cancel_signing_session(
              handle,
              m.view(a['signingSession'] as String),
              p,
            ),
          );
          return p.value == 1;
        });
      case 'resetQrScan':
        _check(api.citizensdk_qr_reset_scan(handle));
        return null;
      case 'recoveryPhrase':
        return _with((m) {
          final value = _owned(owner, a['resource'] as String);
          return {
            'resource': _own(owner, 'phrase', 0),
            'bytes': m.copy(
              (p, n, r) => api.citizensdk_prepared_wallet_copy_mnemonic(
                handle,
                value.$3,
                p,
                n,
                r,
              ),
            ),
          };
        });
      case 'closeResource':
        await _closeResource(owner, a['resource'] as String);
        return null;
      case 'openCapture':
        if (!physicalUi) throw PlatformException(code: 'citizensdk.4');
        if (cameraError != null) {
          throw PlatformException(code: 'citizensdk.${cameraError!.index + 1}');
        }
        _cameras[owner] = 'camera-${++_resource}';
        nativeResources.add('$owner:camera');
        await cameraOpen?.future;
        if (earlyCameraClose) {
          emit('qrCaptureClosed', ['camera'], hostId: owner);
        }
        return {
          'resource': _camera(owner),
          'textureId': 4,
          'preview': {'width': 320, 'height': 240, 'rotationDegrees': 0},
        };
      case 'openPrivateKey':
        if (!physicalUi) throw PlatformException(code: 'citizensdk.4');
        nativeResources.add('$owner:private');
        return {'resource': 'private'};
      case 'privateKeyReveal':
        revealBytes = Completer<Uint8List>();
        return revealBytes!.future;
      case 'pauseCapture':
      case 'resumeCapture':
      case 'setTorch':
        return null;
      default:
        return _begin(owner, name, a);
    }
  }

  Future<void> _closeResource(String owner, String id) async {
    if (id == 'camera' || id.startsWith('camera-')) {
      final target = id == 'camera' ? _camera(owner) : id;
      await cameraDrain?.future;
      if (_camera(owner) == target) nativeResources.remove('$owner:camera');
      return;
    }
    if (id == 'private') {
      if (!nativeResources.contains('$owner:private')) return;
      if (revealBytes != null) await revealBytes!.future;
      nativeResources.remove('$owner:private');
      return;
    }
    final value = _resources[id];
    if (value == null) return;
    if (value.$1 != owner) throw StateError('错误资源归属');
    final handle = handles[owner]!;
    switch (value.$2) {
      case 'transport':
        api.citizensdk_qr_transport_close(value.$3);
      case 'prepared':
        if (value.$3 != 0) {
          _check(api.citizensdk_prepared_wallet_release(handle, value.$3));
        }
      case 'inspection':
      case 'review':
        _check(api.citizensdk_result_release(value.$3));
      case 'phrase':
        break;
      default:
        throw StateError('未知资源');
    }
    _resources.remove(id);
  }

  Uint8List _packet(_SdkMemory m, int handle, String text) {
    final bytes = utf8.encode(text);
    var output = m.alloc<Uint8>(2048);
    var count = api.citizensdk_qr_transport_step(
      handle,
      m.bytes(bytes),
      bytes.length,
      output,
      2048,
    );
    if (count < -1) {
      output = m.alloc<Uint8>(-count);
      count = api.citizensdk_qr_transport_step(
        handle,
        m.bytes(bytes),
        bytes.length,
        output,
        -count,
      );
    }
    if (count < 2 || output[0] == 255) {
      throw PlatformException(code: 'citizensdk.16');
    }
    return Uint8List.fromList(output.asTypedList(count));
  }

  static String _camel(String key) =>
      key.replaceAllMapped(RegExp(r'_([a-z])'), (m) => m[1]!.toUpperCase());
  Map<String, Object?> _qr(Uint8List bytes) {
    final value = jsonDecode(utf8.decode(bytes)) as Map;
    return {
      for (final e in value.entries)
        if (e.key != 'scan_purpose_mask') _camel(e.key as String): e.value,
    };
  }

  Map<String, Object?> _wallet(_SdkMemory m, int result) {
    final value = _wire(_readWallet(m, result)) as Map<String, Object?>;
    if (malformed) {
      malformed = false;
      value['accounts'] = 'invalid';
    }
    return value;
  }

  Map<String, Object?> _capabilities(_SdkMemory m, int handle) =>
      _wire(_readCapabilities(handle, m)) as Map<String, Object?>;
  Object? _result(
    String name,
    _SdkMemory m,
    int result,
    Map<String, Object?> a,
    String owner,
  ) {
    switch (name) {
      case 'start':
      case 'stop':
        return null;
      case 'getWalletState':
      case 'importColdAccount':
      case 'renameWallet':
      case 'renameAccount':
      case 'deleteAccount':
      case 'deleteWallet':
      case 'signAndDeleteWallet':
      case 'setActiveWallet':
      case 'reorderAccountsWithoutDefaultChange':
      case 'repairHot':
      case 'diagnosticRename':
      case 'diagnosticDelete':
        return _wallet(m, result);
      case 'importWallet':
      case 'addAccounts':
      case 'addNextAccount':
      case 'setActiveAccount':
      case 'reconcileCleanup':
      case 'commitWallet':
        if (name == 'commitWallet') {
          final id = a['resource'] as String;
          _resources[id] = (owner, 'prepared', 0);
        }
        return _wire(
          name == 'reconcileCleanup'
              ? _readProfile(m, result)
              : _requiredProfile(m, result),
        );
      case 'prepareWalletCreation':
        final p = m.header<c.citizensdk_prepared_wallet_info>(
          sizeOf<c.citizensdk_prepared_wallet_info>(),
        );
        _check(api.citizensdk_result_get_prepared_wallet(result, p));
        return {'resource': _own(owner, 'prepared', p.ref.prepared_wallet)};
      case 'sign':
        return m.copy(
          (p, n, r) =>
              api.citizensdk_result_get_signature_bytes(result, p, n, r),
        );
      case 'beginSigning':
      case 'consumeExternalSignature':
        return _wire(_readSigning(m, result));
      case 'beginDefaultAccountChange':
      case 'consumeDefaultAccountChange':
        return _wire(_readDefaultChange(m, result));
      case 'signQrRequest':
        return _qr(
          m.copy((p, n, r) => api.citizensdk_result_copy_qr(result, p, n, r)),
        );
      case 'getFinalizedHead':
      case 'getBestHead':
      case 'getFinalizedBlockAt':
      case 'resolveFinalizedBlock':
        return _wire(_readBlock(m, result));
      case 'getStorageBatch':
        return _readBatch(m, result);
      case 'getStorage':
      case 'getSystemEvents':
        return _readStorage(m, result);
      case 'getAccountBalance':
        final p = m.header<c.citizensdk_account_balance_info>(
          sizeOf<c.citizensdk_account_balance_info>(),
        );
        _check(api.citizensdk_result_get_account_balance(result, p));
        return _wire(_balance(p.ref));
      case 'getAccountBalances':
        final count = m.alloc<Uint32>(4);
        _check(api.citizensdk_result_get_account_balance_count(result, count));
        final p = m.header<c.citizensdk_account_balance_info>(
          sizeOf<c.citizensdk_account_balance_info>(),
        );
        return [
          for (var i = 0; i < count.value; i++)
            () {
              _check(
                api.citizensdk_result_get_account_balance_at(result, i, p),
              );
              return _wire(_balance(p.ref));
            }(),
        ];
      case 'getAccountNonce':
        final p = m.header<c.citizensdk_account_nonce_info>(
          sizeOf<c.citizensdk_account_nonce_info>(),
        );
        _check(api.citizensdk_result_get_account_nonce(result, p));
        return {
          'bestBlock': _wire(_block(p.ref.best_block)),
          'accountId': _array(p.ref.account_id.bytes, 32),
          'nonce': _u64(p.ref.nonce),
        };
      case 'getRuntimeContext':
        final p = m.header<c.citizensdk_runtime_context_info>(
          sizeOf<c.citizensdk_runtime_context_info>(),
        );
        final bytes = m.copy(
          (b, n, r) =>
              api.citizensdk_result_get_runtime_context(result, p, b, n, r),
        );
        return {
          'block': _wire(_block(p.ref.block)),
          'specVersion': p.ref.spec_version,
          'transactionVersion': p.ref.transaction_version,
          'metadata': bytes,
        };
      case 'getSyncStatus':
        final p = m.header<c.citizensdk_chain_sync_status_info>(
          sizeOf<c.citizensdk_chain_sync_status_info>(),
        );
        _check(api.citizensdk_result_get_sync_status(result, p));
        return {
          'peerCount': _u64(p.ref.peer_count),
          'isSyncing': p.ref.is_syncing == 1,
          'isUsable': p.ref.is_usable == 1,
          'best': _wire(_block(p.ref.best)),
          'finalized': _wire(_block(p.ref.finalized)),
        };
      case 'getFeeSnapshot':
        final p = m.header<c.citizensdk_fee_snapshot_info>(
              sizeOf<c.citizensdk_fee_snapshot_info>(),
            ),
            fee = m.alloc<c.citizensdk_u128>(sizeOf<c.citizensdk_u128>()),
            minimum = m.alloc<c.citizensdk_u128>(sizeOf<c.citizensdk_u128>());
        _check(api.citizensdk_result_get_fee_snapshot(result, p));
        _check(
          api.citizensdk_result_estimate_fee(
            result,
            m.u128(BigInt.parse(a['amountFen'] as String)),
            fee,
            minimum,
          ),
        );
        final v = p.ref;
        return {
          'snapshot': {
            'bestBlock': _wire(_block(v.best_block)),
            'feeRateParts': v.fee_rate_parts,
            'minimumFeeFen': _decimal128(v.minimum_fee_fen),
            'existentialDepositFen': _decimal128(v.existential_deposit_fen),
            'FLAT_FEE': _decimal128(v.FLAT_FEE),
          },
          'feeFen': _decimal128(fee.ref),
          'minimumSelfPayFen': _decimal128(minimum.ref),
        };
      default:
        throw StateError('未声明的Core测试结果：$name');
    }
  }

  Object? _wire(Object? value) {
    Object? map(Map<String, Object?> fields) =>
        fields.map((k, v) => MapEntry(k, _wire(v)));
    Uint8List id(String value) => _hex(value);
    switch (value) {
      case null:
        return null;
      case String() || bool() || int() || Uint8List():
        return value;
      case BigInt():
        return value.toString();
      case List():
        return value.map(_wire).toList();
      case Map():
        return value.map((k, v) => MapEntry(k.toString(), _wire(v)));
      case Enum():
        return value.name;
      case CitizenWalletState():
        return map({
          'revision': value.revision,
          'activeWalletIndex': value.activeWalletIndex,
          'hotProfile': value.hotProfile,
          'accounts': value.accounts,
          'initializationState': value.initializationState.index,
          'cleanupPending': value.cleanupPending,
          'diagnostics': value.diagnostics,
          'removedAccountIds': value.removedAccountIds.map(id).toList(),
        });
      case CitizenWalletProfile():
        return map({
          'walletIndex': value.walletIndex,
          'walletName': value.walletName,
          'masterAccountId': id(value.masterAccountId),
          'activeAccountId': id(value.activeAccountId),
          'origin': value.origin,
          'createdAtMillis': value.createdAtMillis,
          'accounts': value.accounts,
        });
      case CitizenAccount():
        return map({
          'index': value.index,
          'accountId': id(value.accountId),
          'cc58Address': value.cc58Address,
          'name': value.name,
          'createdAtMillis': value.createdAtMillis,
          'active': value.isActive,
        });
      case CitizenWalletStateAccount():
        return map({
          'signMode': value.signMode,
          'walletIndex': value.walletIndex,
          'accountIndex': value.accountIndex,
          'accountId': id(value.accountId),
          'cc58Address': value.cc58Address,
          'name': value.name,
          'createdAtMillis': value.createdAtMillis,
          'isDefault': value.isDefault,
        });
      case CitizenWalletDiagnostic():
        return map({
          'walletIndex': value.walletIndex,
          'walletName': value.walletName,
          'accountId': id(value.accountId),
          'cc58Address': value.cc58Address,
          'diagnosticReason': value.diagnosticReason.index + 1,
          'signMode': value.signMode,
          'cleanupTargets': value.cleanupTargets,
        });
      case CitizenWalletCleanupTargets():
        return map({
          'accountIds': value.accountIds.map(id).toList(),
          'deleteWalletWideKey': value.deleteWalletWideKey,
        });
      case CitizenSigningCompleted():
        return map({
          'accountId': id(value.accountId),
          'payloadHash': id(value.payloadHash),
          'signature': value.signature,
        });
      case CitizenExternalSigningPending():
        return map({
          'accountId': id(value.accountId),
          'payloadHash': id(value.payloadHash),
          'transport': value.transport,
          'expiresAt': value.expiresAt,
          'sessionId': value.sessionId,
          'transportRequest': value.transportRequest,
        });
      case CitizenDefaultAccountChangeCompleted():
        return map({
          'currentDefaultAccountId': id(value.currentDefaultAccountId),
          'payloadHash': id(value.payloadHash),
          'committedRevision': value.committedRevision,
        });
      case CitizenDefaultAccountChangePending():
        return map({
          'currentDefaultAccountId': id(value.currentDefaultAccountId),
          'payloadHash': id(value.payloadHash),
          'transport': value.transport,
          'expiresAt': value.expiresAt,
          'sessionId': value.sessionId,
          'transportRequest': value.transportRequest,
        });
      case CitizenBlockRef():
        return map({
          'hash': id(value.hash),
          'number': value.number,
          'finality': value.finality,
        });
      case CitizenAccountBalance():
        return map({
          'block': value.block,
          'accountId': id(value.accountId),
          'freeFen': value.freeFen,
          'reservedFen': value.reservedFen,
          'totalFen': value.totalFen,
        });
      case CitizenCapabilitySnapshot():
        return map({'revision': value.revision, 'statuses': value.statuses});
      case CitizenCapabilityStatus():
        return map({
          'name': value.name,
          'reason': value.reason,
          'supported': value.supported,
          'available': value.available,
          'enabled': value.enabled,
          'ready': value.ready,
        });
      default:
        throw StateError('未知的公开C测试投影：${value.runtimeType}');
    }
  }

  c.Bindings get _api => api;
  static BigInt _unsigned(int value) => BigInt.from(value).toUnsigned(64);
  static BigInt _u128(c.citizensdk_u128 value) =>
      BigInt.parse(_decimal128(value));
  static String _decimal128(c.citizensdk_u128 value) =>
      ((BigInt.from(value.high).toUnsigned(64) << 64) |
              BigInt.from(value.low).toUnsigned(64))
          .toString();
  static bool _boolean(int value) {
    if (value != 0 && value != 1) throw _failure(9);
    return value == 1;
  }

  static T _enum<T>(List<T> values, int value, [int base = 0]) {
    final index = value - base;
    if (index < 0 || index >= values.length) throw _failure(9);
    return values[index];
  }

  static CitizenSdkException _failure(
    int code, [
    String message = 'SDK公开结果无效',
  ]) => CitizenSdkException(
    code: CitizenSdkErrorCode.values[code - 1],
    message: message,
  );
  static void _status(int code) {
    if (code != 0) throw _failure(code);
  }

  static Uint8List _array(Array<Uint8> value, int length) =>
      Uint8List.fromList([for (var i = 0; i < length; i++) value[i]]);
  static String _arrayHex(Array<Uint8> value, int length) =>
      _hexText(_array(value, length));
  static String _accountIdText(Array<Uint8> value) => _arrayHex(value, 32);

  CitizenWalletProfile _requiredProfile(_SdkMemory m, int result) =>
      _readProfile(m, result) ?? (throw _failure(9));
  CitizenWalletProfile? _readProfile(_SdkMemory m, int result) {
    final p = m.struct<c.citizensdk_wallet_profile_info>(
      sizeOf<c.citizensdk_wallet_profile_info>(),
    );
    _status(_api.citizensdk_result_get_wallet_profile(result, p));
    final v = p.ref;
    if (!_boolean(v.present)) return null;
    if (v.account_count > 19890605) throw _failure(9);
    final accounts = List<CitizenAccount>.generate(v.account_count, (i) {
      final q = m.struct<c.citizensdk_wallet_account_info>(
            sizeOf<c.citizensdk_wallet_account_info>(),
          ),
          a = m.alloc<Uint64>(8),
          n = m.alloc<Uint64>(8);
      _status(
        _api.citizensdk_result_get_wallet_account(
          result,
          i,
          q,
          nullptr,
          0,
          a,
          nullptr,
          0,
          n,
        ),
      );
      if (a.value < 0 || a.value > 128 || n.value < 0 || n.value > 120) {
        throw _failure(9);
      }
      final address = m.alloc<Uint8>(a.value), name = m.alloc<Uint8>(n.value);
      _status(
        _api.citizensdk_result_get_wallet_account(
          result,
          i,
          q,
          address,
          a.value,
          a,
          name,
          n.value,
          n,
        ),
      );
      final account = q.ref;
      return CitizenAccount(
        index: account.index,
        accountId: _accountIdText(account.account_id.bytes),
        cc58Address: utf8.decode(address.asTypedList(a.value)),
        name: utf8.decode(name.asTypedList(n.value)),
        createdAtMillis: _unsigned(account.created_at_millis),
        isActive: _boolean(account.is_active),
      );
    });
    return CitizenWalletProfile(
      walletIndex: v.wallet_index,
      walletName: m.text(
        (b, cap, n) =>
            _api.citizensdk_wallet_profile_copy_name(result, b, cap, n),
        120,
      ),
      masterAccountId: _accountIdText(v.master_account_id.bytes),
      origin: _enum(CitizenWalletOrigin.values, v.origin, 1),
      createdAtMillis: _unsigned(v.created_at_millis),
      activeAccountId: _accountIdText(v.active_account_id.bytes),
      accounts: accounts,
    );
  }

  CitizenWalletState _readWallet(_SdkMemory m, int result) {
    final p = m.struct<c.citizensdk_wallet_state_info>(
      sizeOf<c.citizensdk_wallet_state_info>(),
    );
    _status(_api.citizensdk_result_get_wallet_state(result, p));
    if (p.ref.account_count > 19892595) throw _failure(9);
    final accounts = List<CitizenWalletStateAccount>.generate(
      p.ref.account_count,
      (i) {
        final q = m.struct<c.citizensdk_wallet_state_account_info>(
              sizeOf<c.citizensdk_wallet_state_account_info>(),
            ),
            a = m.alloc<Uint64>(8),
            n = m.alloc<Uint64>(8);
        _status(
          _api.citizensdk_result_get_wallet_state_account(
            result,
            i,
            q,
            nullptr,
            0,
            a,
            nullptr,
            0,
            n,
          ),
        );
        if (a.value < 0 || a.value > 128 || n.value < 0 || n.value > 120) {
          throw _failure(9);
        }
        final address = m.alloc<Uint8>(a.value), name = m.alloc<Uint8>(n.value);
        _status(
          _api.citizensdk_result_get_wallet_state_account(
            result,
            i,
            q,
            address,
            a.value,
            a,
            name,
            n.value,
            n,
          ),
        );
        final v = q.ref;
        return CitizenWalletStateAccount(
          signMode: _enum(CitizenWalletSignMode.values, v.sign_mode, 1),
          walletIndex: v.wallet_index,
          accountIndex: _boolean(v.has_account_index) ? v.account_index : null,
          accountId: _accountIdText(v.account_id.bytes),
          cc58Address: utf8.decode(address.asTypedList(a.value)),
          name: utf8.decode(name.asTypedList(n.value)),
          createdAtMillis: _unsigned(v.created_at_millis),
          isDefault: _boolean(v.is_default),
        );
      },
    );
    final initialized = m.alloc<Uint32>(4),
        cleanup = m.alloc<Uint8>(1),
        selected = m.alloc<Uint32>(4),
        present = m.alloc<Uint8>(1),
        count = m.alloc<Uint32>(4);
    _status(
      _api.citizensdk_wallet_state_get_initialization(
        result,
        initialized,
        cleanup,
      ),
    );
    _status(
      _api.citizensdk_wallet_state_get_active_wallet(result, present, selected),
    );
    _status(_api.citizensdk_wallet_state_get_diagnostic_count(result, count));
    if (count.value > 1991) throw _failure(9);
    final diagnostics = List<CitizenWalletDiagnostic>.generate(count.value, (
      i,
    ) {
      final q = m.struct<c.citizensdk_wallet_diagnostic_info_v1>(
        sizeOf<c.citizensdk_wallet_diagnostic_info_v1>(),
      );
      _status(_api.citizensdk_wallet_state_get_diagnostic_at(result, i, q));
      final v = q.ref;
      if (v.cleanup_account_count > 1991) throw _failure(9);
      CitizenWalletCleanupTargets? targets;
      if (v.cleanup_account_count != 0) {
        targets = CitizenWalletCleanupTargets(
          accountIds: List.generate(v.cleanup_account_count, (j) {
            final account = m.alloc<c.citizensdk_account_id>(32);
            _status(
              _api.citizensdk_wallet_state_get_diagnostic_cleanup_account(
                result,
                i,
                j,
                account,
              ),
            );
            return _accountIdText(account.ref.bytes);
          }),
          deleteWalletWideKey: _boolean(v.delete_wallet_wide_key),
        );
      } else if (v.delete_wallet_wide_key != 0) {
        throw _failure(9);
      }
      return CitizenWalletDiagnostic(
        walletIndex: v.wallet_index,
        walletName: m.text(
          (b, cap, n) => _api.citizensdk_wallet_state_copy_diagnostic_text(
            result,
            i,
            1,
            b,
            cap,
            n,
          ),
          120,
        ),
        accountId: _accountIdText(v.account_id.bytes),
        cc58Address: _boolean(v.has_cc58_address)
            ? m.text(
                (b, cap, n) =>
                    _api.citizensdk_wallet_state_copy_diagnostic_text(
                      result,
                      i,
                      2,
                      b,
                      cap,
                      n,
                    ),
                128,
              )
            : null,
        diagnosticReason: _enum(
          CitizenWalletDiagnosticReason.values,
          v.diagnostic_reason,
          1,
        ),
        signMode: v.sign_mode == 0
            ? null
            : _enum(CitizenWalletSignMode.values, v.sign_mode, 1),
        cleanupTargets: targets,
      );
    });
    final removedCount = p.ref.removed_account_count;
    final removedId = m.alloc<c.citizensdk_account_id>(
      sizeOf<c.citizensdk_account_id>(),
    );
    final removed = List<String>.generate(removedCount, (i) {
      _status(
        _api.citizensdk_wallet_state_get_removed_account(result, i, removedId),
      );
      return _accountIdText(removedId.ref.bytes);
    });
    final removedSet = removed.toSet();
    if (removedSet.length != removed.length ||
        accounts.any((account) => removedSet.contains(account.accountId))) {
      throw _failure(9);
    }
    return CitizenWalletState(
      revision: _unsigned(p.ref.revision),
      activeWalletIndex: _boolean(present.value) ? selected.value : null,
      hotProfile: _readProfile(m, result),
      accounts: accounts,
      initializationState: _enum(
        CitizenWalletInitializationState.values,
        initialized.value,
      ),
      cleanupPending: _boolean(cleanup.value),
      diagnostics: diagnostics,
      removedAccountIds: removed,
    );
  }

  CitizenSigningOutcome _readSigning(_SdkMemory m, int result) {
    final p = m.struct<c.citizensdk_signing_outcome_info>(
          sizeOf<c.citizensdk_signing_outcome_info>(),
        ),
        signature = m.alloc<Uint8>(5261),
        session = m.alloc<Uint8>(128),
        request = m.alloc<Uint8>(65536),
        sn = m.alloc<Uint64>(8),
        rn = m.alloc<Uint64>(8),
        bn = m.alloc<Uint64>(8);
    _status(
      _api.citizensdk_result_get_signing_outcome(
        result,
        p,
        signature,
        5261,
        bn,
        session,
        128,
        sn,
        request,
        65536,
        rn,
      ),
    );
    final v = p.ref;
    if (bn.value < 0 ||
        bn.value > 5261 ||
        sn.value < 0 ||
        sn.value > 128 ||
        rn.value < 0 ||
        rn.value > 65536) {
      throw _failure(9);
    }
    if (v.status == 1) {
      if (bn.value != 64 && bn.value != 5261) throw _failure(9);
      return CitizenSigningCompleted(
        accountId: _accountIdText(v.account_id.bytes),
        payloadHash: _arrayHex(v.payload_hash, 32),
        signature: signature.asTypedList(bn.value),
      );
    }
    if (v.status != 2 || v.transport != 1) throw _failure(9);
    return CitizenExternalSigningPending(
      accountId: _accountIdText(v.account_id.bytes),
      payloadHash: _arrayHex(v.payload_hash, 32),
      transport: CitizenExternalSignerTransport.qrV1,
      expiresAt: _unsigned(v.expires_at),
      sessionId: utf8.decode(session.asTypedList(sn.value)),
      transportRequest: utf8.decode(request.asTypedList(rn.value)),
    );
  }

  CitizenDefaultAccountChangeOutcome _readDefaultChange(
    _SdkMemory m,
    int result,
  ) {
    final p = m.struct<c.citizensdk_default_account_change_info>(
          sizeOf<c.citizensdk_default_account_change_info>(),
        ),
        session = m.alloc<Uint8>(128),
        request = m.alloc<Uint8>(65536),
        sn = m.alloc<Uint64>(8),
        rn = m.alloc<Uint64>(8);
    _status(
      _api.citizensdk_result_get_default_account_change(
        result,
        p,
        session,
        128,
        sn,
        request,
        65536,
        rn,
      ),
    );
    final v = p.ref;
    if (sn.value < 0 || sn.value > 128 || rn.value < 0 || rn.value > 65536) {
      throw _failure(9);
    }
    if (v.status == 1) {
      return CitizenDefaultAccountChangeCompleted(
        currentDefaultAccountId: _accountIdText(
          v.current_default_account_id.bytes,
        ),
        payloadHash: _arrayHex(v.payload_hash, 32),
        committedRevision: _unsigned(v.committed_revision),
      );
    }
    if (v.status != 2 || v.transport != 1) throw _failure(9);
    return CitizenDefaultAccountChangePending(
      currentDefaultAccountId: _accountIdText(
        v.current_default_account_id.bytes,
      ),
      payloadHash: _arrayHex(v.payload_hash, 32),
      transport: CitizenExternalSignerTransport.qrV1,
      expiresAt: _unsigned(v.expires_at),
      sessionId: utf8.decode(session.asTypedList(sn.value)),
      transportRequest: utf8.decode(request.asTypedList(rn.value)),
    );
  }

  CitizenBlockRef _block(c.citizensdk_block_ref value) => CitizenBlockRef(
    hash: _arrayHex(value.hash, 32),
    number: _unsigned(value.number),
    finality: _enum(CitizenBlockFinality.values, value.finality, 1),
  );
  CitizenBlockRef _readBlock(_SdkMemory m, int result) {
    final out = m.struct<c.citizensdk_block_ref>(
      sizeOf<c.citizensdk_block_ref>(),
    );
    _status(_api.citizensdk_result_get_block_ref(result, out));
    return _block(out.ref);
  }

  CitizenAccountBalance _balance(c.citizensdk_account_balance_info value) =>
      CitizenAccountBalance(
        accountId: _accountIdText(value.account_id.bytes),
        block: _block(value.block),
        freeFen: _u128(value.free_fen),
        reservedFen: _u128(value.reserved_fen),
        totalFen: _u128(value.total_fen),
      );
  Uint8List? _readStorage(_SdkMemory m, int result) {
    final present = m.alloc<Uint8>(1);
    final bytes = m.copy(
      (b, cap, n) =>
          _api.citizensdk_result_copy_storage(result, present, b, cap, n),
    );
    if (!_boolean(present.value)) {
      if (bytes.isNotEmpty) throw _failure(9);
      return null;
    }
    return bytes.asUnmodifiableView();
  }

  List<Uint8List?> _readBatch(_SdkMemory m, int result) {
    final count = m.alloc<Uint32>(4);
    _status(_api.citizensdk_result_get_storage_batch_count(result, count));
    if (count.value > 1024) throw _failure(9);
    return List.unmodifiable(
      List.generate(count.value, (i) {
        final present = m.alloc<Uint8>(1);
        final bytes = m.copy(
          (b, cap, n) => _api.citizensdk_result_copy_storage_batch_item(
            result,
            i,
            present,
            b,
            cap,
            n,
          ),
        );
        if (!_boolean(present.value)) {
          if (bytes.isNotEmpty) throw _failure(9);
          return null;
        }
        return bytes.asUnmodifiableView();
      }),
    );
  }

  CitizenCapabilitySnapshot _readCapabilities(int handle, _SdkMemory m) {
    final p = m.struct<c.citizensdk_capability_snapshot>(
      sizeOf<c.citizensdk_capability_snapshot>(),
    );
    _status(_api.citizensdk_get_capabilities(handle, p));
    if (p.ref.count != CitizenCapabilityName.values.length) throw _failure(9);
    return CitizenCapabilitySnapshot(
      revision: _unsigned(p.ref.revision),
      statuses: List.generate(p.ref.count, (i) {
        final v = p.ref.statuses[i];
        return CitizenCapabilityStatus(
          name: _enum(CitizenCapabilityName.values, v.name, 1),
          supported: _boolean(v.supported),
          available: _boolean(v.available),
          enabled: _boolean(v.enabled),
          ready: _boolean(v.ready),
          reason: _enum(CitizenCapabilityReason.values, v.reason),
        );
      }),
    );
  }
}

// 只拥有一次公开C调用的借用内存；退出时清零，结果在Core释放前复制。
class _SdkMemory {
  _SdkMemory(this.api);
  final c.Bindings api;
  final _owned = <(Pointer<Uint8>, int)>[];
  Pointer<T> alloc<T extends NativeType>(int size) {
    if (size < 0 || size > 64 * 1024 * 1024) throw StateError('测试缓冲越界');
    final p = calloc<Uint8>(size == 0 ? 1 : size);
    _owned.add((p, size == 0 ? 1 : size));
    return p.cast<T>();
  }

  Pointer<T> header<T extends Struct>(int size) {
    final p = alloc<T>(size);
    p.cast<Uint32>()[0] = size;
    p.cast<Uint32>()[1] = c.CITIZENSDK_ABI_VERSION;
    return p;
  }

  Pointer<T> struct<T extends Struct>(int size) => header<T>(size);
  Pointer<Uint8> bytes(List<int> data) {
    final p = alloc<Uint8>(data.length);
    p.asTypedList(data.length).setAll(0, data);
    return p;
  }

  c.citizensdk_bytes_view view(Object value, [int maximum = 64 * 1024 * 1024]) {
    final data = value is String ? utf8.encode(value) : value as List<int>;
    if (data.length > maximum) throw TestSdkBoundary._failure(1);
    final p = alloc<c.citizensdk_bytes_view>(sizeOf<c.citizensdk_bytes_view>());
    p.ref.data = bytes(data);
    p.ref.len = data.length;
    return p.ref;
  }

  Pointer<c.citizensdk_account_id> account(String value) {
    final p = alloc<c.citizensdk_account_id>(sizeOf<c.citizensdk_account_id>());
    TestSdkBoundary._check(api.citizensdk_account_id_decode(view(value), p));
    return p;
  }

  Pointer<c.citizensdk_account_id> accounts(List<String> values) {
    final p = alloc<c.citizensdk_account_id>(
      sizeOf<c.citizensdk_account_id>() * values.length,
    );
    for (var i = 0; i < values.length; i++) {
      p[i] = account(values[i]).ref;
    }
    return p;
  }

  c.citizensdk_u128 u128(BigInt value) {
    if (value.isNegative || value.bitLength > 128) {
      throw TestSdkBoundary._failure(1);
    }
    final p = alloc<c.citizensdk_u128>(sizeOf<c.citizensdk_u128>());
    p.ref.low = value.toSigned(64).toInt();
    p.ref.high = (value >> 64).toSigned(64).toInt();
    return p.ref;
  }

  Pointer<c.citizensdk_block_ref> blockMap(Map value) {
    final p = header<c.citizensdk_block_ref>(sizeOf<c.citizensdk_block_ref>()),
        hash = value['hash'] as Uint8List;
    for (var i = 0; i < 32; i++) {
      p.ref.hash[i] = hash[i];
    }
    p.ref.number = int.parse(value['number'] as String);
    p.ref.finality = value['finality'] == 'finalized' ? 2 : 1;
    return p;
  }

  Uint8List copy(
    int Function(Pointer<Uint8>, int, Pointer<Uint64>) call, [
    int maximum = 64 * 1024 * 1024,
  ]) {
    final n = alloc<Uint64>(8);
    TestSdkBoundary._check(call(nullptr, 0, n));
    final length = n.value;
    if (length < 0 || length > maximum) throw TestSdkBoundary._failure(9);
    final p = alloc<Uint8>(length);
    TestSdkBoundary._check(call(p, length, n));
    if (n.value != length) throw TestSdkBoundary._failure(9);
    return Uint8List.fromList(p.asTypedList(length));
  }

  String text(
    int Function(Pointer<Uint8>, int, Pointer<Uint64>) call, [
    int maximum = 64 * 1024 * 1024,
  ]) => utf8.decode(copy(call, maximum));
  void release() {
    for (final (p, size) in _owned) {
      p.asTypedList(size).fillRange(0, size, 0);
      calloc.free(p);
    }
    _owned.clear();
  }
}
