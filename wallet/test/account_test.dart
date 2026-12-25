// 验证账户列表、详情、管理、账户码和充值入口。

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:citizen_chain/service.dart';
import 'package:citizen_wallet/offbank.dart'
    show
        OffbankBinding,
        OffbankBindingSnapshot,
        OffbankDirectory,
        OffbankNodeEndpoint,
        OffbankPrefs;
import 'package:citizen_wallet/offbank_rpc.dart' show OffbankBalances, OffbankRpc;
import 'package:citizen_system/qr.dart' show AppQrImage;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_storage/user.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_user/user.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show
        FinalizedIdentity,
        FinalizedIdentityResolver,
        IdentityBadgeSnapshotStore;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_wallet/account.dart'
    show
        AccountDetailPage,
        AddAccountMode,
        AddAccountSheet,
        WalletAccountTile,
        WalletActionCard,
        WalletActionCardState,
        WalletActions,
        WalletDetailBody,
        WalletDetailPage,
        WalletEmptyChoices,
        WalletEntryChooserSheet,
        WalletListTile,
        WalletSnapshot,
        WalletTab,
        buildWalletAccountQrData,
        showAddAccountSheet;
import 'package:citizen_wallet/onboarding.dart'
    show CreateWalletOnboardingPage, ImportColdWalletPage, ImportWalletPage;
import 'package:citizen_wallet/view.dart'
    show PaymentAccountSelection, WalletNavigation;
import 'package:citizen_system/shimmer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('账户页面', _testAccountPages);
  group('账户管理', _testAccountManagement);
  group('账户卡片', _testAccountCards);
}

void _testAccountPages() {
  group('wallet_multi_account_ui_test', suite23);
  group('wallet_entry_chooser_sheet_test', suite24);
  group('wallet_list_tile_test', suite25);
}

// 验证冷热账户目录、默认切换、删除、余额及迟到SDK结果隔离。 / Verify the cold and hot account directory, default switching, deletion, balance and late SDK result isolation.

/// 历史UI断言直接取自be75a90b；仅以公开SDK事实替换旧钱包/三段仓储测试接缝。 / Historical UI assertions are directly taken from be75a90b; only replace the old wallet/three-segment warehousing test seam with public SDK facts.
/// 详情/徽标测试只使用本文件隔离数据库和合成事实，不访问真实钱包或金库。 / Details/logo test only uses this file to isolate databases and synthetic facts, and does not access real wallets or vaults.
/// QR图像为显式UI替身；协议解析仍可调用本轮Core，不把页面替身当设备验收。 / The QR image is an explicit UI double; protocol parsing can still call this round of Core, and the page double is not accepted as a device.
class _Security implements AccountSecurityService {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  List<String>? preparedIds;
  Set<int>? preparedWallets;
  bool? preparedWide;
  int cleanupCalls = 0;
  Object? cleanupError;
  IdentityBinding? binding;
  bool _pending = false;
  @override
  Future<bool> get hasPendingAccountCleanup async =>
      _pending || cleanupError != null;
  @override
  Future<void> prepareAccountCleanup({
    required List<String> accountIds,
    required Set<int> walletIndexes,
    required bool deleteWalletWideKey,
  }) async {
    preparedIds = List.of(accountIds);
    preparedWallets = Set.of(walletIndexes);
    preparedWide = deleteWalletWideKey;
    _pending = true;
  }

  @override
  Future<void> reconcileAccountCleanup({CitizenWalletState? receipt}) async {
    cleanupCalls++;
    if (cleanupError != null) throw cleanupError!;
    _pending = false;
  }

  @override
  Future<void> cancelAccountCleanup() async {
    preparedIds = null;
    _pending = false;
  }

  @override
  void notifyDefaultAccountChanged() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('UI测试未配置安全业务调用');
  @override
  Future<IdentityBinding?> readIdentityBindingForAccountId(
    String accountId,
  ) async => binding;
}

// 只替身现有服务公开结果，不复制身份规则或建立聊天/广场运行态。 / Only double the existing service public results, do not copy the identity rules or establish the chat/square operation state.
class _CurrentUser extends Fake implements CurrentUserContext {
  @override
  Future<CurrentUser?> resolve() async => null;
}

class _Sessions extends Fake implements SquareSessionProvider {}

class _Resolver extends Fake implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async =>
      _identityGate == null ? _identity : await _identityGate!.future;
}

FinalizedIdentity? _identity;
Completer<FinalizedIdentity?>? _identityGate;

late CitizenSdk _sdk;

late _WalletScenario _scenario;
late TestSdkBoundary _physical;
late _Security _security;
late Future<CitizenWalletState> Function() _snapshotLoader;

CitizenWalletStateAccount _makeAccount({
  int index = 1,
  String name = '账户1',
  String cc58 = 'w5Bc7ma8qUcECfQDJmRyQM2wGmga5XSYtz7DvEengQ86xBWrT',
}) => CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 0,
  accountIndex: index,
  accountId: '0x${index.toRadixString(16).padLeft(64, '0')}',
  cc58Address: cc58,
  name: name,
  createdAtMillis: BigInt.zero,
  isDefault: false,
);

CitizenWalletStateAccount _makeColdWallet({
  int walletIndex = 2,
  String name = '',
  bool isDefault = true,
}) {
  final id = '0x${walletIndex.toRadixString(16).padLeft(64, '0')}';
  return CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.cold,
    walletIndex: walletIndex,
    accountIndex: null,
    accountId: id,
    cc58Address: citizenCc58FromAccountId(testCitizenNetwork, id),
    name: name,
    createdAtMillis: BigInt.zero,
    isDefault: isDefault,
  );
}

CitizenWalletState _hotWalletSnapshot() => testCitizenWalletState();

CitizenWalletState _coldWalletSnapshot({String name = '测试冷钱包'}) =>
    CitizenWalletState(
      revision: BigInt.one,
      hotProfile: null,
      activeWalletIndex: 2,
      accounts: [_makeColdWallet(name: name)],
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
    );

Widget _walletTabHost(
  Future<CitizenWalletState> Function() loader, {
  bool selectForTrade = false,
  Duration timeout = const Duration(seconds: 5),
}) {
  _snapshotLoader = loader;
  return MultiProvider(
    providers: [
      Provider<CitizenSdk>.value(value: _sdk),
      Provider<AccountSecurityService>.value(value: _security),
      Provider<CurrentUserContext>(create: (_) => _CurrentUser()),
      Provider<FinalizedIdentityResolver>(create: (_) => _Resolver()),
      Provider<SquareSessionProvider>(create: (_) => _Sessions()),
    ],
    child: TestLanguageApp(
      home: WalletTab(
        selectForTrade: selectForTrade,
        loadTimeout: timeout,
        actions: _scenario.actions,
      ),
    ),
  );
}

void _disposeWidgetBeforeStores(WidgetTester tester) {
  addTearDown(() async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
    await tester.pump();
    await _drainStoreOperations(tester);
  });
}

Future<void> _drainStoreOperations(WidgetTester tester) async {
  // 钱包余额和身份徽标共用用户库队列；页面销毁后仍须等待实际I/O排空。 / Wallet balances and identity badges share the user-database queue; actual I/O must still be drained after the page is disposed.
  for (var i = 0; i < 50 && UserIsar.instance.hasActiveOperation; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(
    UserIsar.instance.hasActiveOperation,
    isFalse,
    reason: '页面销毁后的钱包查询和 watch lease 必须先排空再清隔离库',
  );
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue, reason: '等待实际隔离库/SDK回调完成，不能用帧稳定代替I/O完成');
}

// 钱包首帧恢复读取真实隔离 Isar；虚拟帧稳定不能替代异步文件 I/O 完成。 / The first frame of the wallet is restored to read the real isolated Isar; the virtual frame stability cannot replace the completion of asynchronous file I/O.
Future<void> _settleWallet(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    if (!tester.binding.hasScheduledFrame &&
        !UserIsar.instance.hasActiveOperation) {
      return;
    }
  }
  fail('钱包页面或本地 I/O 未在有界等待内完成');
}

void suite23() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  setUp(() async {
    _identity = null;
    _identityGate = null;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('citizenapp/security'),
          (_) async => null,
        );
    _security = _Security();
    // 原生库在Widget虚拟时钟之外打开，避免首次open挂在FakeAsync中。 / The native library is opened outside the Widget virtual clock to avoid hanging in FakeAsync for the first time.
    await UserIsar.instance.db();
    _snapshotLoader = () async => _coldWalletSnapshot();
    final core = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      physicalUi: true,
      vaultMode: 1,
    );
    _sdk = core.sdk;
    _physical = core.fixture;
    _scenario = _WalletScenario();
    _scenario.balances = _scenario.balanceStore();
  });
  tearDown(() async {
    await _sdk.close();

    _security.revision.dispose();
  });

  testWidgets('页面退出排空统一用户库中仍在运行的本地身份查询', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final release = Completer<void>();
    final pending = UserIsar.instance.read<void>((_) => release.future);
    Timer? timer;
    try {
      // 队列可能先等待真实setUp区域的Future；不能把一次pump当作已经进入操作。 / The queue may wait for the Future of the real setUp area first; a pump cannot be treated as having entered the operation.
      await _pumpUntil(tester, () => UserIsar.instance.hasActiveOperation);
      expect(UserIsar.instance.hasActiveOperation, isTrue);
      timer = Timer(const Duration(milliseconds: 40), () => release.complete());
      await _drainStoreOperations(tester);
      await pending;
    } finally {
      timer?.cancel();
      if (!release.isCompleted) release.complete();
      await tester.pump();
    }
  });

  for (final isHot in [false, true]) {
    for (final selectForTrade in [false, true]) {
      testWidgets('冷热账户已有余额在卡片首次出现时显示，身份未返回不阻塞：$isHot/$selectForTrade', (
        tester,
      ) async {
        _disposeWidgetBeforeStores(tester);
        final snapshot = isHot ? _hotWalletSnapshot() : _coldWalletSnapshot();
        final store = _scenario.balances;
        await tester.runAsync(
          () => store.getAccountBalance(snapshot.accounts.single.accountId),
        );
        // 清空内存且保留隔离库，验证首次卡片真正恢复磁盘余额，不能靠预热内存通过。 / Empty the memory and keep the quarantine library to verify that the first card really recovers the disk balance, and cannot be passed by preheating the memory.
        _scenario.balances = _scenario.balanceStore();
        expect(
          _scenario.balances
              .accountState(snapshot.accounts.single.accountId)
              .value,
          isNull,
        );
        var queries = 0;
        _scenario.balancesAction = (_) {
          queries++;
          throw StateError('禁止重复余额查询');
        };
        final identity = _identityGate = Completer<FinalizedIdentity?>();
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: _walletTabHost(
              () async => snapshot,
              selectForTrade: selectForTrade,
            ),
          ),
        );
        // 只等待钱包目录使卡片可见；不等待身份或余额从网络回来。 / Just wait for the wallet directory to make the card visible; don't wait for the identity or balance to come back from the network.
        await _pumpUntil(
          tester,
          () => find
              .byType(isHot ? WalletAccountTile : WalletListTile)
              .evaluate()
              .isNotEmpty,
        );
        expect(identity.isCompleted, isFalse);
        expect(find.text('1.00'), findsOneWidget);
        expect(queries, 0);
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: const SizedBox.shrink(),
          ),
        );
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: _walletTabHost(
              () async => snapshot,
              selectForTrade: selectForTrade,
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find
              .byType(isHot ? WalletAccountTile : WalletListTile)
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text('1.00'), findsOneWidget);
        expect(queries, 0);
        identity.complete(null);
        await tester.pump();
      });
    }
  }

  CitizenWalletState orderedState({int revision = 1, String name = '原冷钱包'}) {
    final hot = _hotWalletSnapshot();
    final cold = _makeColdWallet(name: name);
    final master = hot.accounts.single;
    return CitizenWalletState(
      revision: BigInt.from(revision),
      hotProfile: hot.hotProfile,
      activeWalletIndex: 0,
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
      accounts: [
        cold,
        CitizenWalletStateAccount(
          signMode: master.signMode,
          walletIndex: master.walletIndex,
          accountIndex: master.accountIndex,
          accountId: master.accountId,
          cc58Address: master.cc58Address,
          name: master.name,
          createdAtMillis: master.createdAtMillis,
          isDefault: false,
        ),
      ],
    );
  }

  testWidgets('冷热账户直接重排后读取SDK新顺序，不改付款钱包', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final hot = _hotWalletSnapshot();
    final cold = _makeColdWallet(name: '新默认冷钱包', isDefault: false);
    var state = CitizenWalletState(
      revision: BigInt.one,
      hotProfile: hot.hotProfile,
      accounts: [...hot.accounts, cold],
      activeWalletIndex: 0,
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
    );
    _scenario.orderAction = (ids, revision) async {
      expect(revision, BigInt.one);
      expect(ids, [cold.accountId, hot.accounts.single.accountId]);
      state = orderedState(revision: 2, name: '新默认冷钱包');
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await _settleWallet(tester);
    tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!(0, 1);
    await _settleWallet(tester);
    expect(
      tester.widget<WalletListTile>(find.byType(WalletListTile)).isDefault,
      isTrue,
    );
    expect(state.activeWalletIndex, 0);
    expect(find.text('默认主账户 · 钱包不在本机'), findsNothing);
    expect(state.defaultAccount?.accountId, state.accounts.first.accountId);
    expect(_scenario.calls, isNot(contains('setActiveWallet')));
    expect(find.byType(QrSignSessionPage), findsNothing);
  });

  testWidgets('非0热账户沿原菜单直接删除，不增加确认或整钱包签名', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final childId = '0x${'02' * 32}';
    const origin = 'https://offbank.example';
    final store = UserIsar.instance;
    await tester.runAsync(() async {
      await store.writeOffbankBalance(childId, origin, BigInt.one);
      await store.writeOffbankBalance(testCitizenAccountId, origin, BigInt.two);
    });
    var state = _withHotChild(childId, '账户1');
    _scenario.deleteAction = (id) async {
      expect(id, childId);
      state = _copyState(testCitizenWalletState(), revision: BigInt.two);
      return _copyState(state, removedAccountIds: [childId]);
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await _settleWallet(tester);
    final row = find.ancestor(
      of: find.text('账户1'),
      matching: find.byType(WalletAccountTile),
    );
    await tester.tap(
      find.descendant(of: row, matching: find.byTooltip('账户操作')),
    );
    await _settleWallet(tester);
    await tester.tap(find.text('删除账户'));
    await _settleWallet(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('账户1'), findsNothing);
    expect(_security.preparedIds, [childId]);
    expect(_security.preparedWide, isFalse);
    expect(_scenario.calls, isNot(contains('signAndDeleteWallet')));
    await tester.runAsync(() async {
      expect(await store.readOffbankBalance(childId, origin), isNull);
      expect(
        await store.readOffbankBalance(testCitizenAccountId, origin),
        BigInt.two,
      );
    });
  });

  testWidgets('只有冷钱包也可直接换首位，重开保留新默认且不扫码', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final first = _makeColdWallet(walletIndex: 2, name: '冷钱包1号');
    final second = _makeColdWallet(
      walletIndex: 3, name: '冷钱包2号', isDefault: false,
    );
    var state = CitizenWalletState(
      revision: BigInt.one,
      hotProfile: null,
      accounts: [first, second],
      activeWalletIndex: first.walletIndex,
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
    );
    _scenario.orderAction = (ids, revision) async {
      expect(ids, [second.accountId, first.accountId]);
      expect(revision, BigInt.one);
      state = CitizenWalletState(
        revision: BigInt.two,
        hotProfile: null,
        accounts: [
          _makeColdWallet(walletIndex: 3, name: '冷钱包2号'),
          _makeColdWallet(walletIndex: 2, name: '冷钱包1号', isDefault: false),
        ],
        activeWalletIndex: first.walletIndex,
        initializationState: CitizenWalletInitializationState.ready,
        cleanupPending: false,
      );
    };
    Future<void> openWallet() => tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await openWallet();
    await _settleWallet(tester);
    tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!(1, 0);
    await _settleWallet(tester);
    expect(find.byType(QrSignSessionPage), findsNothing);
    expect(state.activeWalletIndex, first.walletIndex);
    expect(_scenario.calls.where((call) => call == 'reorderAccounts'), hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await openWallet();
    await _settleWallet(tester);
    final rows = tester.widgetList<WalletListTile>(find.byType(WalletListTile));
    expect(
      rows.where((row) => row.isDefault).single.wallet?.accountId,
      second.accountId,
    );
  });

  testWidgets('默认账户旧失败不能覆盖等待期间读取到的新目录修订', (tester) async {
    _disposeWidgetBeforeStores(tester);
    var state = orderedState();
    final pending = Completer<List<Object?>>();
    _scenario.orderAction = (ids, revision) async {
      await pending.future;
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await _settleWallet(tester);
    tester
        .widget<SliverReorderableList>(find.byType(SliverReorderableList))
        .onReorderItem!(0, 1);
    await tester.pump();
    state = orderedState(revision: 2, name: '新修订冷钱包');
    // SDK 回调使用测试时钟，Isar 使用真实 I/O；按既有有界等待同时驱动两者。 / SDK callback uses a test clock, and Isar uses real I/O; it drives both at the same time according to the existing bounded waiting.
    var refreshed = false;
    final refreshing = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    unawaited(refreshing.whenComplete(() => refreshed = true));
    await _pumpUntil(tester, () => refreshed);
    await refreshing;
    await _settleWallet(tester);
    pending.completeError(
      const CitizenSdkException(
        code: CitizenSdkErrorCode.conflict,
        message: '旧修订已失效',
      ),
    );
    await _settleWallet(tester);
    expect(find.text('新修订冷钱包'), findsOneWidget);
    expect(find.text('原冷钱包'), findsNothing);
    expect(find.text('旧修订已失效'), findsOneWidget);
  });

  for (final cancel in [false, true]) {
    testWidgets('账户0保留签名并删除确认：${cancel ? '取消不调用SDK' : '成功调用唯一受控删除'}', (
      tester,
    ) async {
      _disposeWidgetBeforeStores(tester);
      var state = _hotWalletSnapshot();
      _scenario.deleteWalletAction = () async {
        state = CitizenWalletState(
          revision: BigInt.two,
          hotProfile: null,
          accounts: const [],
          initializationState: CitizenWalletInitializationState.empty,
          cleanupPending: false,
          removedAccountIds: [testCitizenAccountId],
        );
        return state;
      };
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() async => state),
        ),
      );
      await _settleWallet(tester);
      await tester.tap(find.byTooltip('账户操作'));
      await _settleWallet(tester);
      await tester.tap(find.text('删除钱包'));
      await _settleWallet(tester);
      expect(find.text('签名并删除'), findsOneWidget);
      await tester.tap(find.text(cancel ? '取消' : '签名并删除'));
      await _settleWallet(tester);
      expect(
        _scenario.calls.where((m) => m == 'signAndDeleteWallet'),
        hasLength(cancel ? 0 : 1),
      );
      expect(_scenario.calls, isNot(contains('deleteWallet')));
      if (!cancel) {
        expect(_security.preparedIds, [testCitizenAccountId]);
        expect(find.textContaining('已删除钱包'), findsOneWidget);
      }
    });
  }

  testWidgets('签名删除已提交但SDK安全清理未完，保留原事实已移除提示', (tester) async {
    _disposeWidgetBeforeStores(tester);
    var state = _hotWalletSnapshot();
    _scenario.deleteWalletAction = () async {
      state = CitizenWalletState(
        revision: BigInt.two,
        hotProfile: null,
        accounts: const [],
        initializationState: CitizenWalletInitializationState.recovering,
        cleanupPending: true,
        removedAccountIds: [testCitizenAccountId],
      );
      return state;
    };
    _security.cleanupError = const AccountSecurityException('等待SDK安全清理');
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.byTooltip('账户操作'));
    await _settleWallet(tester);
    await tester.tap(find.text('删除钱包'));
    await _settleWallet(tester);
    await tester.tap(find.text('签名并删除'));
    await _settleWallet(tester);
    expect(find.textContaining('事实已移除，但本机安全清理未完成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('wallet-pending-cleanup-banner')),
      findsOneWidget,
    );
    expect(find.textContaining('删除未完成：'), findsNothing);
  });

  testWidgets('钱包徽标复用公民状态，不把匿名本地绑定显示为身份钱包', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final state = _hotWalletSnapshot();
    final account = state.defaultAccount!;
    _security.binding = IdentityBinding(
      genesisHash: '0x${'11' * 32}',
      cidNumber: 'GD-CTZN1-8F3A2B',

      accountId: account.accountId,
    );
    Uint8List voting() {
      final dates = ByteData(8)
        ..setUint32(0, 20260101, Endian.little)
        ..setUint32(4, 20310101, Endian.little);
      // 合成公开身份记录夹具；身份解码和公民判断仍由原MyIdService执行。 / Synthetic public identity record fixtures; identity decoding and citizen judgment are still performed by the original MyIdService.
      return Uint8List.fromList([
        ...dates.buffer.asUint8List(),
        0,
        8,
        71,
        68,
        16,
        48,
        55,
        53,
        53,
        12,
        48,
        48,
        49,
        1,
        0,
        0,
        0,
      ]);
    }

    FinalizedIdentity identity(Uint8List? bytes) => FinalizedIdentity(
      accountId: account.accountId,
      accountAddress: account.cc58Address,
      snapshot: CitizenIdentityChainSnapshot(
        cidNumber: 'GD-CTZN1-8F3A2B',
        accountId: Uint8List.fromList(List.filled(32, 1)),

        votingIdentity: bytes,
      ),
    );
    final badges = IdentityBadgeSnapshotStore();
    Future<void> saveIdentity(CitizenIdentityChainSnapshot? snapshot) =>
        badges.writeVerified(
          accountId: account.accountId,
          identity: snapshot,
          isCurrent: () => true,
        );
    // 徽标读取User域已验真快照，不能再靠远端Resolver替身驱动普通页面展示。 / The logo reads the verified snapshot of the User domain, and can no longer rely on the remote Resolver stand-in to drive ordinary page display.
    await tester.runAsync(() => saveIdentity(identity(null).snapshot));
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => state),
      ),
    );
    await _settleWallet(tester);
    // 热账户行订阅本账户余额；后续身份徽标变化不得重复查询同块余额。 / The hot account line subscribes to the balance of this account; subsequent identity logo changes are not allowed to query the balance of the same block repeatedly.
    expect(find.text('1.00'), findsOneWidget);
    final balanceReads = _scenario.calls
        .where((call) => call == 'getAccountBalances')
        .length;
    expect(balanceReads, 1);
    expect(find.text('身份钱包'), findsNothing);
    await tester.runAsync(() => saveIdentity(identity(voting()).snapshot));
    _security.revision.value++;
    await _pumpUntil(tester, () => find.text('身份钱包').evaluate().length == 1);
    expect(find.text('身份钱包'), findsOneWidget);
    await tester.runAsync(() => saveIdentity(null));
    _security.revision.value++;
    await _pumpUntil(tester, () => find.text('身份钱包').evaluate().isEmpty);
    expect(find.text('身份钱包'), findsNothing);
    expect(
      _scenario.calls.where((call) => call == 'getAccountBalances').length,
      balanceReads,
    );
  });

  for (final code in [
    CitizenSdkErrorCode.network,
    CitizenSdkErrorCode.timeout,
    CitizenSdkErrorCode.unavailable,
    CitizenSdkErrorCode.integrity,
    CitizenSdkErrorCode.notReady,
  ]) {
    testWidgets('余额读取$code只按SDK明确事实显示原提示', (tester) async {
      _disposeWidgetBeforeStores(tester);
      _scenario.balancesAction = (_) => throw CitizenSdkException(
        code: code,
        message: 'synthetic detail does not define a UI category',
      );
      _scenario.syncAction = () => _syncStatus(syncing: true);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() async => _coldWalletSnapshot()),
        ),
      );
      await _settleWallet(tester);
      final expected = switch (code) {
        CitizenSdkErrorCode.unavailable ||
        CitizenSdkErrorCode.integrity => '区块链暂不可用，请检查网络连接后重试',
        CitizenSdkErrorCode.notReady => '轻节点正在同步链状态，请稍后再试',
        _ => '区块链读取失败，请稍后再试',
      };
      await _pumpUntil(tester, () => find.text(expected).evaluate().isNotEmpty);
      expect(find.text(expected), findsOneWidget);
      expect(find.text('公民链余额暂时不可用'), findsNothing);
      expect(find.text('设备网络不可用，请检查网络后重试'), findsNothing);
      expect(find.text('轻节点同步超时，请检查网络后重试'), findsNothing);
    });
  }

  testWidgets('目录超时请求取消，重试不堆积请求且迟到引用归还SDK', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final pending = Completer<CitizenWalletState>();
    var calls = 0;
    /* 此用例使用真实SDK协议或物理资源，取消与归还通过明确动作/SDK夹具验证。 / This use case uses real SDK protocols or physical resources, and cancels and returns through clear actions/SDK fixtures verification. */
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() {
          calls++;
          return calls == 1
              ? pending.future
              : Future.value(_coldWalletSnapshot());
        }, timeout: const Duration(milliseconds: 20)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 25));
    expect(find.text('本地钱包读取超时，请重试'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wallet-initial-load-retry')));
    await tester.pump();
    expect(calls, 1);
    expect(find.text('本地钱包正忙，请稍后重试'), findsOneWidget);
    pending.complete(_coldWalletSnapshot());
    await tester.pump();
    await tester.pump();
    expect(_scenario.calls, contains('cancelOperation'));
    await tester.tap(find.byKey(const ValueKey('wallet-initial-load-retry')));
    await _settleWallet(tester);
    expect(calls, 2);
    expect(find.text('测试冷钱包'), findsOneWidget);
    expect(find.text('钱包加载失败'), findsNothing);
    expect(_scenario.calls, contains('releaseSnapshot'));
  });

  testWidgets('钱包错误页仅展示SDK安全诊断，不展示异常原文', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _scenario.diagnosticAction = () => [
      CitizenSdkDiagnostic.decode(<Object?>[
        'inspectWallets',
        'COMPLETE',
        21,
        8,
        'LOCAL_READ',
        2,
      ]),
    ];
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(
          () async => throw const CitizenSdkException(
            code: CitizenSdkErrorCode.panic,
            message: 'synthetic private panic text',
          ),
        ),
      ),
    );
    await _settleWallet(tester);
    expect(find.textContaining('synthetic private panic text'), findsNothing);
    await tester.tap(find.text('查看诊断'));
    await tester.pumpAndSettle();
    expect(find.textContaining('point=LOCAL_READ'), findsOneWidget);
  });

  testWidgets('链状态读取失败仍显示SDK本地钱包目录', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _scenario.syncAction = () => throw const CitizenSdkException(
      code: CitizenSdkErrorCode.panic,
      message: 'synthetic chain failure',
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    expect(find.text('测试冷钱包'), findsOneWidget);
    expect(find.text('钱包加载失败'), findsNothing);
  });

  testWidgets('SDK明确启动失败使用原初始化提示，不能伪称设备离线', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _scenario.lifecycle = CitizenSdkLifecycle.startFailed;
    expect(_scenario.lifecycle, CitizenSdkLifecycle.startFailed);
    _scenario.balancesAction = (_) => throw const CitizenSdkException(
      code: CitizenSdkErrorCode.network,
      message: '合成启动后错误',
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    await _pumpUntil(
      tester,
      () => find.text('轻节点初始化失败，请检查网络后重试').evaluate().isNotEmpty,
    );
    expect(find.text('轻节点初始化失败，请检查网络后重试'), findsOneWidget);
  });

  testWidgets('notReady且同步事实也不可读取时使用原通用提示', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _scenario.balancesAction = (_) => throw const CitizenSdkException(
      code: CitizenSdkErrorCode.notReady,
      message: '合成未就绪',
    );
    _scenario.syncAction = () => throw const CitizenSdkException(
      code: CitizenSdkErrorCode.unavailable,
      message: '合成状态不可读',
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    await _pumpUntil(
      tester,
      () => find.text('区块链读取失败，请稍后再试').evaluate().isNotEmpty,
    );
    expect(find.text('区块链读取失败，请稍后再试'), findsOneWidget);
    expect(find.text('轻节点正在同步链状态，请稍后再试'), findsNothing);
  });

  for (final cancel in [false, true]) {
    testWidgets('账户重命名${cancel ? '取消' : '保存'}等待原退场，不提前释放控制器', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var state = _hotWalletSnapshot();
      List<Object?>? submitted;
      _scenario.renameAction = (id, name) async {
        submitted = [id, name];
        state = _renameState(state, id, name, revision: BigInt.two);
      };
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() async => state),
        ),
      );
      await _settleWallet(tester);
      await tester.tap(find.byTooltip('账户操作'));
      await _settleWallet(tester);
      await tester.tap(find.text('重命名'));
      await _settleWallet(tester);
      expect(find.text('重命名账户'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).maxLength, 10);
      await tester.enterText(find.byType(TextField), '原账户新名称');
      await tester.tap(find.text(cancel ? '取消' : '保存'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      await _settleWallet(tester);
      expect(tester.takeException(), isNull);
      if (cancel) {
        expect(submitted, isNull);
      } else {
        expect(submitted, [testCitizenAccountId, '原账户新名称']);
        expect(find.text('原账户新名称'), findsOneWidget);
      }
    });
  }

  for (final variant in ['AccountId', 'CC58', '无效输入']) {
    testWidgets('冷导入手填 $variant 由真实 SDK 处理', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final before = (await tester.runAsync(
        () => _sdk.getWalletState().result,
      ))!;
      final wallet = _makeColdWallet();
      final input = switch (variant) {
        'AccountId' => wallet.accountId,
        'CC58' => wallet.cc58Address,
        _ => '0x12',
      };
      bool? result;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: Provider<CitizenSdk>.value(
            value: _sdk,
            child: TestLanguageApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      result = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => const ImportColdWalletPage(),
                        ),
                      );
                    },
                    child: const Text('打开冷导入'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开冷导入'));
      await _settleWallet(tester);
      await tester.enterText(find.byType(TextField), input);
      await tester.tap(find.text('确认导入'));
      if (variant == '无效输入') {
        final error = find.text('钱包地址无效，请检查后重试');
        await _pumpUntil(tester, () => error.evaluate().isNotEmpty);
        expect(result, isNull);
        expect(find.byType(ImportColdWalletPage), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          input,
        );
        final after = (await tester.runAsync(
          () => _sdk.getWalletState().result,
        ))!;
        expect(after.accounts, isEmpty);
        expect(after.revision, before.revision);
      } else {
        await _pumpUntil(tester, () => result == true);
        await _settleWallet(tester);
        expect(find.text('打开冷导入'), findsOneWidget);
        final after = (await tester.runAsync(
          () => _sdk.getWalletState().result,
        ))!;
        expect(after.accounts.single.accountId, wallet.accountId);
        expect(after.accounts.single.signMode, CitizenWalletSignMode.cold);
        expect(after.revision, before.revision + BigInt.one);
      }
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
  }

  testWidgets('冷导入扫码拒绝非账户码，账户码只填表', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final before = (await tester.runAsync(() => _sdk.getWalletState().result))!;
    expect(before.accounts, isEmpty);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: const TestLanguageApp(home: ImportColdWalletPage()),
        ),
      ),
    );
    final wallet = _makeColdWallet();
    final accountCode = await _sdk.encodeAccountId(wallet.accountId);
    final userCode = (await _sdk.encodeDocument(
      CitizenQrContent.userContact(
        cidNumber: 'GD-CTZN1-8F3A2B',
        chainId: testCitizenNetwork.chainId,
        genesisHash: testCitizenNetwork.genesisHash,
      ),
    )).canonicalText;
    await tester.tap(find.byTooltip('扫码填入账户'));
    await _pumpUntil(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    const purpose = CitizenQrScanPurpose.coldAccountImport;
    // 夹具只提供相机输入；真实 SDK Core 判定用途并交付账户码结果。 / Fixtures only provides camera input; real SDK Core determines the purpose and delivers the account code results.
    for (final code in ['not-an-account-code', userCode]) {
      expect(
        () => _physical.scanText(code, purpose),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'Core 错误码',
            isIn(['citizensdk.1', 'citizensdk.16']),
          ),
        ),
      );
      await _settleWallet(tester);
      expect(find.byType(QrScanPage), findsOneWidget);
    }
    _physical.scanText(accountCode, purpose);
    await _pumpUntil(
      tester,
      () => find.byType(TextField).evaluate().isNotEmpty,
    );
    await _settleWallet(tester);
    expect(find.byType(QrScanPage), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      wallet.accountId,
    );
    final after = (await tester.runAsync(() => _sdk.getWalletState().result))!;
    expect(after.accounts, isEmpty);
    expect(after.revision, before.revision);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
    await _settleWallet(tester);
  });

  for (final accountPage in [false, true]) {
    testWidgets('原${accountPage ? '账户' : '钱包'}私钥弹窗保留独立警告，后台清屏并只关闭一次', (
      tester,
    ) async {
      _disposeWidgetBeforeStores(tester);
      await tester.runAsync(
        () => _sdk
            .importWallet(
              mnemonic:
                  'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
            )
            .result,
      );
      final actual = (await tester.runAsync(
        () => _sdk.getWalletState().result,
      ))!;
      final account = actual.accounts.first;
      /* 此用例使用真实SDK协议或物理资源，取消与归还通过明确动作/SDK夹具验证。 / This use case uses real SDK protocols or physical resources, and cancels and returns through clear actions/SDK fixtures verification. */
      /* 此用例使用真实SDK协议或物理资源，取消与归还通过明确动作/SDK夹具验证。 / This use case uses real SDK protocols or physical resources, and cancels and returns through clear actions/SDK fixtures verification. */
      /* 此用例使用真实SDK协议或物理资源，取消与归还通过明确动作/SDK夹具验证。 / This use case uses real SDK protocols or physical resources, and cancels and returns through clear actions/SDK fixtures verification. */
      addTearDown(() {
        if (tester.binding.lifecycleState == AppLifecycleState.paused) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
        }
        if (tester.binding.lifecycleState == AppLifecycleState.hidden) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: Provider<CitizenSdk>.value(
            value: _sdk,
            child: TestLanguageApp(
              home: accountPage
                  ? AccountDetailPage(account: account)
                  : WalletDetailPage(wallet: account, walletName: '原钱包'),
            ),
          ),
        ),
      );
      await _settleWallet(tester);
      await tester.tap(find.byIcon(Icons.more_vert));
      await _settleWallet(tester);
      await tester.tap(find.text('查看私钥'));
      await _settleWallet(tester);
      expect(
        find.text(
          accountPage
              ? '私钥泄露将导致该账户资产被盗（仅该账户，不影响本钱包其他账户）。\n\n确认要查看吗？'
              : '私钥是核心机密信息，泄露将导致资产被盗。\n\n确认要查看吗？',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('查看'));
      await _pumpUntil(tester, () => _physical.revealBytes != null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(find.text('私钥'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      _physical.revealBytes!.complete(Uint8List.fromList(List.filled(32, 90)));
      await _settleWallet(tester);
      expect(find.text('私钥'), findsOneWidget);
      expect(find.text('请绝对保密私钥，私钥丢失或泄漏将失去账户控制权。'), findsOneWidget);
      await tester.tap(find.byTooltip('私钥码'));
      await _settleWallet(tester);
      expect(find.text('私钥码'), findsOneWidget);
      expect(
        tester.widget<AppQrImage>(find.byType(AppQrImage)).data,
        'citizen-private-key:v1:0x${List.filled(32, '5a').join()}',
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _settleWallet(tester);
      expect(find.text('私钥'), findsNothing);
      expect(find.text('私钥码'), findsNothing);
      expect(find.byType(AppQrImage), findsNothing);
      expect(_physical.resourceCalls('private', 'closeResource'), hasLength(1));
      expect(
        _physical.nativeResources.any((id) => id.endsWith(':private')),
        isFalse,
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('私钥等待前台超时，资源先关闭也会在恢复后提示', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            home: AccountDetailPage(account: _makeAccount()),
          ),
        ),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('查看私钥'));
    await _settleWallet(tester);
    await tester.tap(find.text('查看'));
    await _pumpUntil(tester, () => _physical.revealBytes != null);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    _physical.emit('privateKeyClosed', const []);
    await tester.pump();
    _physical.revealBytes!.completeError(
      PlatformException(
        code: 'citizensdk.17',
        details: {'stage': 'authentication'},
      ),
    );
    await tester.pump();
    final timeout = find.text('私钥查看超时，请重试');
    expect(timeout, findsNothing);
    expect(find.text('私钥'), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settleWallet(tester);
    expect(timeout, findsOneWidget);
    expect(find.text('私钥'), findsNothing);
    expect(
      _physical.nativeResources.any((id) => id.endsWith(':private')),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('钱包原Builder只在刷新失败时包横幅，轻提示限频且重试恢复', (tester) async {
    _disposeWidgetBeforeStores(tester);
    var fail = false;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async {
          if (fail) throw StateError('合成钱包刷新失败');
          return _coldWalletSnapshot();
        }),
      ),
    );
    await _settleWallet(tester);
    Widget bodyContent() {
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.body, isA<Builder>());
      return (scaffold.body! as Builder).builder(
        tester.element(find.byType(WalletTab)),
      );
    }

    // 历史正常态直接返回列表，不额外增加Column/Expanded层。 / The historical normal state returns directly to the list without adding the Column/Expanded layer.
    expect(bodyContent(), isA<RefreshIndicator>());
    fail = true;
    _security.revision.value++;
    await _settleWallet(tester);
    final failedBody = bodyContent() as Column;
    expect(failedBody.children, hasLength(2));
    expect(failedBody.children.first, isA<Material>());
    expect(failedBody.children.last, isA<Expanded>());
    expect(find.text('测试冷钱包'), findsOneWidget);
    expect(find.text('钱包刷新失败，已保留上次成功加载的数据'), findsOneWidget);

    // 连续失败不能把同一轻提示排队重复显示；横幅仍保留重试入口。 / In case of continuous failure, the same light prompt queue cannot be displayed repeatedly; the banner still retains the retry entrance.
    _security.revision.value++;
    await _settleWallet(tester);
    await tester.pump(const Duration(seconds: 5));
    await _settleWallet(tester);
    expect(find.text('钱包刷新失败，已保留上次成功加载的数据'), findsNothing);
    expect(find.byKey(const ValueKey('wallet-refresh-retry')), findsOneWidget);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
    await _settleWallet(tester);
    expect(bodyContent(), isA<RefreshIndicator>());
    expect(find.byKey(const ValueKey('wallet-refresh-retry')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // 按当前三卡片布局验证详情、菜单与返回，账户码仍复用SDK原协议。 / Verify the current three-card detail layout, menus and navigation while retaining the SDK account-code protocol.
  testWidgets('热账户展示三卡片、只读名称、转账收款与顶部余额', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final account = _makeAccount(name: '账户1');
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(home: AccountDetailPage(account: account)),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('账户详情'), findsOneWidget);
    expect(find.text(account.cc58Address), findsNothing);
    expect(find.byKey(const ValueKey('wallet-detail-header')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-receive-button')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('wallet-onchain-balance-section')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    await tester.tap(find.text(account.name));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('wallet-detail-header')),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('wallet-onchain-balance')), findsNothing);
    final header = tester.widget<Container>(
      find.byKey(const ValueKey('wallet-detail-header')),
    );
    expect(
      (header.decoration! as BoxDecoration).color,
      const Color(0xFF019473),
    );
    expect(find.text('点击查看私钥'), findsNothing);
    expect(find.text('删除账户'), findsNothing);
    expect(find.text('删除钱包'), findsNothing);
    expect(find.text('绑定 / 切换清算行'), findsNothing);
  });

  testWidgets('AppBar 右侧竖三点只有「清算行 / 查看私钥」', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            home: AccountDetailPage(
              account: _makeAccount(index: 0, name: '账户0'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    expect(find.text('清算行'), findsOneWidget);
    expect(find.text('查看私钥'), findsOneWidget);
    expect(find.text('删除钱包'), findsNothing);
    expect(find.text('重命名'), findsNothing);
  });

  testWidgets('账户收款按钮打开固定账户码弹窗', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    final account = _makeAccount(index: 5, name: '日常账户');
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(home: AccountDetailPage(account: account)),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wallet-receive-button')));
    await _settleWallet(tester);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('日常账户')),
      findsOneWidget,
    );
    expect(find.text('账户地址'), findsNothing);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-account-qr')), findsOneWidget);
  });

  testWidgets('账户清算行入口只提示暂未上线', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            home: AccountDetailPage(account: _makeAccount(index: 0)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('清算行'));
    await tester.pump();

    expect(find.text('暂未上线，敬请期待'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '账户详情'), findsOneWidget);
  });

  testWidgets('iOS 左边缘手势可从账户详情返回上一级', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          AccountDetailPage(account: _makeAccount(index: 1)),
                    ),
                  ),
                  child: const Text('打开账户详情'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开账户详情'));
    await _settleWallet(tester);
    expect(find.widgetWithText(AppBar, '账户详情'), findsOneWidget);

    await tester.dragFrom(const Offset(1, 300), const Offset(500, 0));
    await _settleWallet(tester);

    expect(find.text('打开账户详情'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '账户详情'), findsNothing);
  });

  testWidgets('iOS 左边缘手势可从钱包详情返回上一级', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => WalletDetailPage(
                        wallet: _makeColdWallet(),
                        walletName: '冷钱包',
                      ),
                    ),
                  ),
                  child: const Text('打开钱包详情'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开钱包详情'));
    await _settleWallet(tester);
    expect(find.widgetWithText(AppBar, '钱包详情'), findsOneWidget);

    await tester.dragFrom(const Offset(1, 300), const Offset(500, 0));
    await _settleWallet(tester);

    expect(find.text('打开钱包详情'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '钱包详情'), findsNothing);
  });

  testWidgets('冷钱包清算行入口只提示暂未上线', (tester) async {
    _disposeWidgetBeforeStores(tester);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await _settleWallet(tester);
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdk,
          child: TestLanguageApp(
            home: WalletDetailPage(
              wallet: _makeColdWallet(),
              walletName: '冷钱包',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('清算行'));
    await tester.pump();

    expect(find.text('暂未上线，敬请期待'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '钱包详情'), findsOneWidget);
  });

  testWidgets('原异常行验证确认与取消不新增UI，验证交SDK后释放旧快照', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final id = testCitizenAccountId;
    final broken = CitizenWalletDiagnostic(
      walletIndex: 0,
      walletName: '原异常钱包',
      accountId: id,
      cc58Address: citizenCc58FromAccountId(testCitizenNetwork, id),
      diagnosticReason: CitizenWalletDiagnosticReason.invalidSignMode,
      signMode: null,
      cleanupTargets: CitizenWalletCleanupTargets(
        accountIds: [id],
        deleteWalletWideKey: true,
      ),
    );
    var current = CitizenWalletState(
      revision: BigInt.one,
      hotProfile: null,
      accounts: const [],
      activeWalletIndex: 0,
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
      diagnostics: [broken],
    );
    List<Object?>? fields;
    _scenario.repairAction = (index) async {
      fields = [index];
      current = _hotWalletSnapshot();
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => current),
      ),
    );
    await _settleWallet(tester);
    expect(find.text('钱包数据异常，请验证热钱包或重新导入冷钱包'), findsOneWidget);
    await tester.tap(find.text('原异常钱包'));
    await _settleWallet(tester);
    expect(find.text('验证热钱包'), findsOneWidget);
    expect(
      find.text('仅当该账户私钥保存在本机时才能验证为热钱包。如果这是冷钱包，请取消并从“导入冷钱包”重新扫描同一账户。'),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await _settleWallet(tester);
    expect(fields, isNull);
    await tester.tap(find.text('原异常钱包'));
    await _settleWallet(tester);
    await tester.tap(find.text('验证'));
    await _settleWallet(tester);
    expect(fields, [0]);
    await _pumpUntil(tester, () => find.text('已验证为热钱包').evaluate().isNotEmpty);
    expect(find.text('已验证为热钱包'), findsOneWidget);
    expect(_scenario.calls, contains('releaseSnapshot'));
    expect(_scenario.calls, isNot(contains('signWalletPayload')));
  });

  testWidgets('异常钱包删除使用完整SDK目标，不假造正常账户或漏掉子账户', (tester) async {
    _disposeWidgetBeforeStores(tester);
    final id = testCitizenAccountId, second = '0x${'02' * 32}';
    var current = CitizenWalletState(
      revision: BigInt.one,
      hotProfile: null,
      accounts: const [],
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
      diagnostics: [
        CitizenWalletDiagnostic(
          walletIndex: 0,
          walletName: '异常热钱包',
          accountId: id,
          cc58Address: null,
          diagnosticReason: CitizenWalletDiagnosticReason.invalidStructure,
          signMode: CitizenWalletSignMode.hot,
          cleanupTargets: CitizenWalletCleanupTargets(
            accountIds: [id, second],
            deleteWalletWideKey: true,
          ),
        ),
      ],
    );
    List<Object?>? submitted;
    _scenario.deleteDiagnosticAction = (index) async {
      submitted = [index];
      current = CitizenWalletState(
        revision: BigInt.two,
        hotProfile: null,
        accounts: const [],
        initializationState: CitizenWalletInitializationState.empty,
        cleanupPending: false,
        removedAccountIds: [id, second],
      );
      return current;
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => current),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('删除钱包'));
    await _settleWallet(tester);
    expect(find.text('确认删除「异常热钱包」？此操作无法撤销。'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await _settleWallet(tester);
    expect(submitted, [0]);
    expect(_security.preparedIds, [id, second]);
    expect(_security.preparedWallets, {0});
    expect(_security.preparedWide, isTrue);
    expect(find.text('已删除「异常热钱包」'), findsOneWidget);
    expect(_scenario.calls, isNot(contains('deleteAccount')));
  });

  testWidgets('原待清理提示和重试保留，失败不报已全部处理', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _security.cleanupError = const AccountSecurityException('合成清理失败');
    _scenario.reconcileAction = () async {};
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    expect(find.text('钱包事实已移除，但部分后续缓存清理尚未完成'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('wallet-pending-cleanup-retry')),
    );
    await _settleWallet(tester);
    expect(find.textContaining('部分后续清理仍未完成'), findsOneWidget);
    _security.cleanupError = null;
    // 等原失败SnackBar按自身时长退场，成功提示不会被前一条队列遮住。 / Wait for the original failed SnackBar to leave according to its own duration, and the successful prompt will not be covered by the previous queue.
    await tester.pump(const Duration(seconds: 5));
    await _settleWallet(tester);
    await tester.tap(
      find.byKey(const ValueKey('wallet-pending-cleanup-retry')),
    );
    await _settleWallet(tester);
    await _pumpUntil(
      tester,
      () => find.text('待清理缓存已全部处理').evaluate().isNotEmpty,
    );
    expect(
      find.byKey(const ValueKey('wallet-pending-cleanup-banner')),
      findsNothing,
    );
    expect(find.text('待清理缓存已全部处理'), findsOneWidget);
  });

  for (final useCold in [false, true]) {
    testWidgets('付款选择逐账户返回${useCold ? '冷' : '热派生'}账户，不写SDK选择或身份', (
      tester,
    ) async {
      _disposeWidgetBeforeStores(tester);
      final childId = '0x${'02' * 32}';
      final hot = _withHotChild(childId, '第二个热账户');
      final second = hot.accounts.last;
      final cold = _makeColdWallet(name: '选择此冷钱包', isDefault: false);
      final current = CitizenWalletState(
        revision: BigInt.one,
        hotProfile: hot.hotProfile,
        accounts: [...hot.accounts, cold],
        activeWalletIndex: 0,
        initializationState: CitizenWalletInitializationState.ready,
        cleanupPending: false,
      );
      _snapshotLoader = () async => current;
      _scenario.stateAction = () => current;
      PaymentAccountSelection? returned;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: MultiProvider(
            providers: [
              Provider<CitizenSdk>.value(value: _sdk),
              Provider<AccountSecurityService>.value(value: _security),
              Provider<CurrentUserContext>(create: (_) => _CurrentUser()),
              Provider<FinalizedIdentityResolver>(create: (_) => _Resolver()),
              Provider<SquareSessionProvider>(create: (_) => _Sessions()),
            ],
            child: TestLanguageApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      returned = await Navigator.of(context)
                          .push<PaymentAccountSelection>(
                            MaterialPageRoute(
                              builder: (_) => WalletTab(
                                selectForTrade: true,
                                actions: _scenario.actions,
                              ),
                            ),
                          );
                    },
                    child: const Text('打开选择'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开选择'));
      await _settleWallet(tester);
      expect(find.text('第二个热账户'), findsOneWidget);
      expect(find.text(hot.accounts.first.name), findsOneWidget);
      expect(find.text('选择此冷钱包'), findsOneWidget);
      expect(find.byTooltip('账户操作'), findsNothing);
      await tester.tap(find.text(useCold ? '选择此冷钱包' : '第二个热账户'));
      await _settleWallet(tester);
      final selected = useCold ? cold : second;
      expect(returned!.accountId, selected.accountId);
      expect(returned!.revision, BigInt.one);
      expect(current.defaultAccount!.accountId, hot.defaultAccount!.accountId);
      expect(
        current.hotProfile!.activeAccountId,
        hot.hotProfile!.activeAccountId,
      );
      expect(_scenario.calls, isNot(contains('setActiveWallet')));
      expect(_scenario.calls, isNot(contains('setActiveWalletAccount')));
      expect(_scenario.calls, isNot(contains('reorderAccounts')));
    });
  }

  testWidgets('选择时目录修订变化保留选择页，不能回退默认账户或SDK钱包选择', (tester) async {
    _disposeWidgetBeforeStores(tester);
    _scenario.stateAction = () => CitizenWalletState(
      revision: BigInt.from(2),
      hotProfile: null,
      accounts: _coldWalletSnapshot().accounts,
      initializationState: CitizenWalletInitializationState.ready,
      cleanupPending: false,
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(
          () async => _coldWalletSnapshot(),
          selectForTrade: true,
        ),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.text('测试冷钱包'));
    await _settleWallet(tester);
    expect(find.byType(WalletTab), findsOneWidget);
    expect(find.textContaining('账户目录已变化'), findsOneWidget);
    expect(_scenario.calls, isNot(contains('setActiveWallet')));
    expect(_scenario.calls, isNot(contains('reorderAccounts')));
  });

  testWidgets('原钱包改名弹窗只调用SDK钱包改名并携带显示修订', (tester) async {
    _disposeWidgetBeforeStores(tester);
    List<Object?>? submitted;
    _scenario.renameWalletAction = (index, revision, name, diagnostic) async {
      submitted = [revision.toString(), index, name];
      final changed = CitizenWalletState(
        revision: BigInt.two,
        hotProfile: null,
        accounts: [_makeColdWallet(name: name)],
        activeWalletIndex: 2,
        initializationState: CitizenWalletInitializationState.ready,
        cleanupPending: false,
      );
      _snapshotLoader = () async => changed;
    };
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('重命名'));
    await _settleWallet(tester);
    await tester.enterText(find.byType(TextField), '新钱包名称');
    expect(tester.widget<TextField>(find.byType(TextField)).maxLength, 10);
    await tester.tap(find.text('保存'));
    await _settleWallet(tester);
    expect(submitted, ['1', 2, '新钱包名称']);
    expect(_scenario.calls, isNot(contains('renameAccount')));
    expect(find.text('新钱包名称'), findsOneWidget);
  });

  group('「＋」入口五项菜单（经典、量子各两项 / 导入冷钱包）', () {
    testWidgets('有热钱包时五项齐全,导入冷钱包在最下', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var next = false;
      var specify = false;
      var cold = false;
      var nextQuantum = false;
      var specifyQuantum = false;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletEntryChooserSheet(
                canAddAccount: true,
                derivations: CitizenAccountDerivation.values,
                onAddNextAccount: () => next = true,
                onAddSpecifyAccount: () => specify = true,
                onAddNextQuantumAccount: () => nextQuantum = true,
                onAddSpecifyQuantumAccount: () => specifyQuantum = true,
                onImportCold: () => cold = true,
                onCreateHot: () {},
                onImportHot: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('添加经典账户'), findsOneWidget);
      expect(find.text('指定经典账户'), findsOneWidget);
      expect(find.text('添加量子账户'), findsOneWidget);
      expect(find.text('指定量子账户'), findsOneWidget);
      expect(find.byType(SimpleDialog), findsNothing);
      expect(find.text('导入冷钱包'), findsOneWidget);
      // 不得出现热钱包创建 / 导入入口。 / There must be no hot wallet creation/import entry.
      expect(find.text('创建钱包'), findsNothing);
      expect(find.text('导入热钱包'), findsNothing);

      for (final subtitle in <String>[
        '在本钱包下派生下一个经典账户',
        '指定序号恢复本钱包下的经典账户',
        '在本钱包下派生下一个量子账户',
        '指定序号恢复本钱包下的量子账户',
        '仅导入公钥，私钥保留在签名设备',
      ]) {
        final text = tester.widget<Text>(find.text(subtitle));
        expect(text.style?.color, AppTheme.textTertiary);
      }

      await tester.tap(find.text('添加经典账户'));
      await tester.tap(find.text('指定经典账户'));
      await tester.tap(find.text('添加量子账户'));
      await tester.tap(find.text('指定量子账户'));
      await tester.tap(find.text('导入冷钱包'));
      await tester.pump();
      expect(next && specify && nextQuantum && specifyQuantum && cold, isTrue);
    });

    testWidgets('无热钱包时同一弹窗显示创建、助记词导入和冷钱包导入', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletEntryChooserSheet(
                canAddAccount: false,
                derivations: CitizenAccountDerivation.values,
                onAddNextAccount: () {},
                onAddSpecifyAccount: () {},
                onAddNextQuantumAccount: () {},
                onAddSpecifyQuantumAccount: () {},
                onImportCold: () {},
                onCreateHot: () {},
                onImportHot: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('导入冷钱包'), findsOneWidget);
      expect(find.text('创建钱包'), findsOneWidget);
      expect(find.text('导入助记词'), findsOneWidget);
      expect(find.text('添加经典账户'), findsNothing);
      expect(find.text('指定经典账户'), findsNothing);
      expect(find.text('添加量子账户'), findsNothing);
      expect(find.text('指定量子账户'), findsNothing);
    });

    testWidgets('SDK只提供量子能力时隐藏两个经典入口', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var next = false;
      var specify = false;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletEntryChooserSheet(
                canAddAccount: true,
                derivations: const [CitizenAccountDerivation.mldsa65],
                onAddNextAccount: () => fail('不应调用不可用的经典账户入口'),
                onAddSpecifyAccount: () => fail('不应调用不可用的经典账户入口'),
                onAddNextQuantumAccount: () => next = true,
                onAddSpecifyQuantumAccount: () => specify = true,
                onImportCold: () {},
                onCreateHot: () {},
                onImportHot: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('添加经典账户'), findsNothing);
      expect(find.text('指定经典账户'), findsNothing);
      expect(find.text('添加量子账户'), findsOneWidget);
      expect(find.text('指定量子账户'), findsOneWidget);
      expect(find.text('导入冷钱包'), findsOneWidget);
      await tester.tap(find.text('添加量子账户'));
      await tester.tap(find.text('指定量子账户'));
      expect(next && specify, isTrue);
    });

    testWidgets('WalletEmptyChoices 空态也只有「导入冷钱包」', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(body: WalletEmptyChoices(onImportCold: () {})),
          ),
        ),
      );
      expect(find.text('导入冷钱包'), findsOneWidget);
      expect(find.text('创建钱包'), findsNothing);
      expect(find.text('导入热钱包'), findsNothing);
    });
  });

  group('WalletTab 本地快照加载状态', () {
    testWidgets('首次加载中保持骨架且右上角＋禁用，不打开冷钱包伪菜单', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final pending = Completer<CitizenWalletState>();
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() => pending.future),
        ),
      );
      await tester.pump();

      expect(find.byType(WalletCardSkeleton), findsNWidgets(3));
      final addButton = tester.widget<IconButton>(
        find.byKey(const ValueKey('wallet-add-entry')),
      );
      expect(addButton.onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await tester.pump();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('导入冷钱包'), findsNothing);

      pending.complete(_coldWalletSnapshot());
      await _settleWallet(tester);
    });

    testWidgets('首次失败显示重试，失败和重试加载期间＋都禁用', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final retryPending = Completer<CitizenWalletState>();
      var calls = 0;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() {
            calls += 1;
            if (calls == 1) {
              return Future<CitizenWalletState>.error(StateError('首次读取失败'));
            }
            return retryPending.future;
          }),
        ),
      );
      await _settleWallet(tester);

      expect(find.text('钱包加载失败'), findsOneWidget);
      expect(find.text('本地钱包读取失败，请重试'), findsOneWidget);
      expect(find.textContaining('首次读取失败'), findsNothing);
      expect(
        find.byKey(const ValueKey('wallet-initial-load-retry')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('wallet-add-entry')))
            .onPressed,
        isNull,
      );

      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await tester.pump();
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(find.byKey(const ValueKey('wallet-initial-load-retry')));
      await tester.pump();
      expect(find.byType(WalletCardSkeleton), findsNWidgets(3));
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('wallet-add-entry')))
            .onPressed,
        isNull,
      );

      retryPending.complete(_coldWalletSnapshot());
      await _settleWallet(tester);
      expect(find.text('钱包加载失败'), findsNothing);
      expect(find.text('测试冷钱包'), findsOneWidget);
      expect(calls, 2);
    });

    testWidgets('首次成功且存在热钱包时右上角＋显示完整三项', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() async => _hotWalletSnapshot()),
        ),
      );
      await _settleWallet(tester);

      final addButton = tester.widget<IconButton>(
        find.byKey(const ValueKey('wallet-add-entry')),
      );
      expect(addButton.onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await _settleWallet(tester);

      expect(find.text('添加经典账户'), findsOneWidget);
      expect(find.text('指定经典账户'), findsOneWidget);
      expect(find.text('导入冷钱包'), findsOneWidget);
    });

    testWidgets('只有冷钱包时右上角＋接入现有热钱包表单', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() async => _coldWalletSnapshot()),
        ),
      );
      await _settleWallet(tester);

      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await _settleWallet(tester);
      expect(find.text('导入冷钱包'), findsOneWidget);
      expect(find.text('创建钱包'), findsOneWidget);
      expect(find.text('导入助记词'), findsOneWidget);
      expect(find.text('添加经典账户'), findsNothing);
      expect(find.text('指定经典账户'), findsNothing);
      await tester.tap(find.text('导入助记词'));
      await _settleWallet(tester);
      expect(find.byType(ImportWalletPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(ImportWalletPage))).pop();
      await _settleWallet(tester);
      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await _settleWallet(tester);
      await tester.tap(find.text('创建钱包'));
      await _settleWallet(tester);
      expect(find.byType(CreateWalletOnboardingPage), findsOneWidget);
    });

    testWidgets('已有成功数据刷新失败时保留列表和＋能力并显示重试提示', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var calls = 0;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() {
            calls += 1;
            if (calls == 1) {
              return Future<CitizenWalletState>.value(_coldWalletSnapshot());
            }
            return Future<CitizenWalletState>.error(StateError('刷新读取失败'));
          }),
        ),
      );
      await _settleWallet(tester);
      expect(find.text('测试冷钱包'), findsOneWidget);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 320));
      await tester.pump();
      await _settleWallet(tester);

      expect(calls, 2);
      expect(find.text('测试冷钱包'), findsOneWidget);
      expect(find.text('钱包刷新失败，正在显示上次成功加载的数据'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('wallet-refresh-retry')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('wallet-add-entry')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('wallet-add-entry')));
      await _settleWallet(tester);
      expect(find.text('导入冷钱包'), findsOneWidget);
      expect(find.text('添加经典账户'), findsNothing);
      expect(find.text('指定经典账户'), findsNothing);
    });

    testWidgets('在途刷新合并，完成后下一次刷新可更新最新快照', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final olderRequest = Completer<CitizenWalletState>();
      final newerRequest = Completer<CitizenWalletState>();
      var calls = 0;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() {
            calls += 1;
            switch (calls) {
              case 1:
                return Future<CitizenWalletState>.value(
                  _coldWalletSnapshot(name: '基线钱包'),
                );
              case 2:
                return Future<CitizenWalletState>.error(StateError('建立刷新失败态'));
              case 3:
                return olderRequest.future;
              case 4:
                return newerRequest.future;
              default:
                return Future<CitizenWalletState>.error(
                  StateError('出现非预期的第$calls次读取'),
                );
            }
          }),
        ),
      );
      await _settleWallet(tester);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 320));
      await _settleWallet(tester);
      expect(
        find.byKey(const ValueKey('wallet-refresh-retry')),
        findsOneWidget,
      );

      // 在途请求只发起一次；完成并排空后才允许下一次读取。 / Start an in-flight request only once; allow the next read only after the current request completes and drains.
      await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
      await tester.pump();
      expect(calls, 3);
      olderRequest.complete(_coldWalletSnapshot(name: '过期钱包'));
      await _settleWallet(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 320));
      // 下拉动画异步触发刷新；等实际请求发起，不能把一帧当作请求完成。 / The drop-down animation triggers refresh asynchronously; when the actual request is initiated, a frame cannot be completed as a request.
      await _pumpUntil(tester, () => calls == 4);
      expect(calls, 4);
      newerRequest.complete(_coldWalletSnapshot(name: '最新钱包'));
      await _settleWallet(tester);
      expect(find.text('最新钱包'), findsOneWidget);
      expect(find.text('最新钱包'), findsOneWidget);
      expect(find.text('过期钱包'), findsNothing);
      expect(find.byKey(const ValueKey('wallet-refresh-retry')), findsNothing);
    });

    testWidgets('在途刷新失败排空后可重试成功，不降级最新快照', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final olderRequest = Completer<CitizenWalletState>();
      final newerRequest = Completer<CitizenWalletState>();
      var calls = 0;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _walletTabHost(() {
            calls += 1;
            switch (calls) {
              case 1:
                return Future<CitizenWalletState>.value(
                  _coldWalletSnapshot(name: '基线钱包'),
                );
              case 2:
                return Future<CitizenWalletState>.error(StateError('建立刷新失败态'));
              case 3:
                return olderRequest.future;
              case 4:
                return newerRequest.future;
              default:
                return Future<CitizenWalletState>.error(
                  StateError('出现非预期的第$calls次读取'),
                );
            }
          }),
        ),
      );
      await _settleWallet(tester);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 320));
      await _settleWallet(tester);
      await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
      await tester.pump();
      expect(calls, 3);
      olderRequest.completeError(StateError('过期请求失败'));
      await _settleWallet(tester);
      expect(
        find.byKey(const ValueKey('wallet-refresh-retry')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('wallet-refresh-retry')));
      await tester.pump();
      expect(calls, 4);
      newerRequest.complete(_coldWalletSnapshot(name: '最新钱包'));
      await _settleWallet(tester);

      expect(find.text('最新钱包'), findsOneWidget);
      expect(find.text('钱包加载失败'), findsNothing);
      expect(find.byKey(const ValueKey('wallet-refresh-retry')), findsNothing);
    });
  });
  group('WalletAccountTile（账户行渲染 + 冷钱包共存）', () {
    testWidgets('渲染账户名与链上余额并跟随余额更新', (tester) async {
      _disposeWidgetBeforeStores(tester);
      final account = _makeAccount();
      final balances = _scenario.balances;
      await tester.runAsync(
        () => balances.getAccountBalance(account.accountId),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletAccountTile(
                account: account,
                balanceState: balances.accountState(account.accountId),
                onTap: () {},
                onScan: () {},
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('账户1'), findsOneWidget);
      expect(find.text('#1'), findsNothing);
      final icon = tester.widget<Icon>(
        find.byKey(const ValueKey('wallet-hot-account-icon')),
      );
      expect(icon.icon, Icons.account_balance_wallet_rounded);
      expect(icon.color, AppTheme.danger);
      expect(find.text('1.00'), findsOneWidget);
      expect(find.text(account.cc58Address), findsNothing);
      expect(find.textContaining('......'), findsNothing);
      _scenario.balancesAction = (ids) => [
        for (final id in ids)
          CitizenAccountBalance(
            accountId: id,
            block: CitizenBlockRef(
              hash: '0x${'00' * 32}',
              number: BigInt.one,
              finality: CitizenBlockFinality.finalized,
            ),
            freeFen: BigInt.zero,
            reservedFen: BigInt.zero,
            totalFen: BigInt.zero,
          ),
      ];
      await tester.runAsync(
        () => balances.getAccountBalance(account.accountId, forceRefresh: true),
      );
      await tester.pump();
      expect(find.text('0.00'), findsOneWidget);
    });

    testWidgets('点击账户行触发 onTap', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var tapped = false;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletAccountTile(
                account: _makeAccount(),
                onTap: () => tapped = true,
                onScan: () {},
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('账户1'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('默认紧邻账户名称右上侧且不改变卡片高度', (tester) async {
      _disposeWidgetBeforeStores(tester);
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const longName = '这是一个需要在窄屏省略的很长账户名称';
      Future<double> pumpDefaultTile(bool isDefault) async {
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              home: Scaffold(
                body: WalletAccountTile(
                  account: _makeAccount(name: longName),
                  isIdentity: true,
                  isDefault: isDefault,
                  onTap: () {},
                  onScan: () {},
                  onRename: () {},
                  onDelete: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return tester.getSize(find.byType(WalletAccountTile)).height;
      }

      final normalHeight = await pumpDefaultTile(false);
      final defaultHeight = await pumpDefaultTile(true);

      expect(defaultHeight, normalHeight);
      expect(find.text('默认'), findsOneWidget);
      expect(find.byIcon(Icons.person), findsNothing);

      final labelRect = tester.getRect(find.text('默认'));
      final nameRect = tester.getRect(find.text(longName));
      expect(labelRect.left, greaterThan(nameRect.right));
      expect(labelRect.center.dy, lessThan(nameRect.center.dy));
      expect(tester.takeException(), isNull);

      final balance = tester.widget<Text>(find.text('—'));
      expect(balance.maxLines, 1);
      expect(balance.overflow, TextOverflow.ellipsis);
    });

    testWidgets('扫一扫是三点菜单第一项且只触发当前账户扫码', (tester) async {
      _disposeWidgetBeforeStores(tester);
      var scanned = false;
      var cardTapped = false;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletAccountTile(
                account: _makeAccount(),
                onTap: () => cardTapped = true,
                onScan: () => scanned = true,
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      final menu = find.byTooltip('账户操作');
      expect(menu, findsOneWidget);
      // 卡片行内不再保留独立扫码按钮。 / There is no longer an independent scanning button in the card line.
      expect(find.byTooltip('扫码签名'), findsNothing);
      expect(find.text('扫一扫'), findsNothing);

      await tester.tap(menu);
      await _settleWallet(tester);
      final scan = find.text('扫一扫');
      final rename = find.text('重命名');
      expect(scan, findsOneWidget);
      final accountCode = find.text('账户码');
      expect(accountCode, findsOneWidget);
      expect(
        tester.getCenter(scan).dy,
        lessThan(tester.getCenter(accountCode).dy),
      );
      expect(
        tester.getCenter(accountCode).dy,
        lessThan(tester.getCenter(rename).dy),
      );

      await tester.tap(scan);
      await _settleWallet(tester);
      expect(scanned, isTrue);
      expect(cardTapped, isFalse);
    });

    testWidgets('账户0菜单为扫一扫/账户码/重命名/删除钱包且不再显示账户详情', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletAccountTile(
                account: _makeAccount(index: 0, name: '账户0'),
                onTap: () {},
                onScan: () {},
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('账户操作'));
      await _settleWallet(tester);
      expect(find.text('扫一扫'), findsOneWidget);
      expect(find.text('重命名'), findsOneWidget);
      expect(find.text('账户详情'), findsNothing);
      expect(find.text('删除钱包'), findsOneWidget);
      expect(find.text('删除账户'), findsNothing);
    });

    testWidgets('非0账户菜单显示删除账户而不是删除钱包', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletAccountTile(
                account: _makeAccount(index: 5, name: '账户5'),
                onTap: () {},
                onScan: () {},
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('账户操作'));
      await _settleWallet(tester);
      expect(find.text('删除账户'), findsOneWidget);
      expect(find.text('删除钱包'), findsNothing);
    });

    testWidgets('账户行与冷钱包行可在同一列表共存', (tester) async {
      _disposeWidgetBeforeStores(tester);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: ListView(
                children: [
                  WalletAccountTile(
                    account: _makeAccount(index: 0, name: '账户0'),
                    onTap: () {},
                    onScan: () {},
                    onRename: () {},
                    onDelete: () {},
                  ),
                  WalletListTile(
                    wallet: _makeColdWallet(name: '我的冷钱包'),
                    walletName: '我的冷钱包',
                    balanceFen: BigInt.zero,
                    showActions: true,
                    onTap: () {},
                    onRename: () {},
                    onDelete: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      // 热钱包账户行与冷钱包行同列出现。 / The hot wallet account line and the cold wallet account line appear in the same column.
      expect(find.text('账户0'), findsOneWidget);
      expect(find.text('我的冷钱包'), findsOneWidget);
    });
  });

  testWidgets('冷钱包重命名保留原钱包标题与提示，取消不提交SDK', (tester) async {
    _disposeWidgetBeforeStores(tester);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(() async => _coldWalletSnapshot()),
      ),
    );
    await _settleWallet(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settleWallet(tester);
    await tester.tap(find.text('重命名'));
    await _settleWallet(tester);
    expect(find.text('重命名钱包'), findsOneWidget);
    expect(find.text('重命名账户'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration?.hintText,
      '输入新的钱包名称',
    );
    await tester.tap(find.text('取消'));
    await _settleWallet(tester);
    expect(_scenario.calls, isNot(contains('renameAccount')));
  });

  testWidgets('SDK目录失败保持原重试页，不能伪装空钱包或开放菜单', (tester) async {
    _disposeWidgetBeforeStores(tester);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _walletTabHost(
          () => Future.error(
            const CitizenSdkException(
              code: CitizenSdkErrorCode.integrity,
              message: '合成目录不一致',
            ),
          ),
        ),
      ),
    );
    await _settleWallet(tester);
    expect(find.text('钱包加载失败'), findsOneWidget);
    expect(find.byType(WalletEmptyChoices), findsNothing);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('wallet-add-entry')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('操作禁用保留原卡片，菜单不能触发第二条交互', (tester) async {
    _disposeWidgetBeforeStores(tester);
    var actions = 0;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: WalletAccountTile(
              account: _makeAccount(),
              actionsEnabled: false,
              onTap: () {},
              onScan: () {
                actions++;
              },
              onRename: () {
                actions++;
              },
              onDelete: () {
                actions++;
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('账户操作'));
    await _settleWallet(tester);
    expect(find.text('扫一扫'), findsNothing);
    expect(find.text('重命名'), findsNothing);
    expect(actions, 0);
  });
}

// 只提供App钱包编排的明确输入和动作结果；不冒充SDK或构造其私有检查/签名资源。 / Only provide the clear input and action results of the App wallet arrangement; do not impersonate SDK or construct its private check/signature resources.
class _WalletScenario {
  final calls = <String>[];
  CitizenWalletState? last;
  late CitizenBalances balances;
  CitizenBalances balanceStore() => CitizenBalances(
    scope: testCitizenScope,
    storage: (
      read: UserIsar.instance.readBalance,
      write: UserIsar.instance.writeBalance,
    ),
    getAccountBalances: balanceMany,
  );
  FutureOr<CitizenWalletState> Function()? stateAction;
  FutureOr<void> Function(List<String> ids, BigInt revision)? orderAction;
  FutureOr<CitizenWalletState> Function(String accountId)? deleteAction;
  FutureOr<CitizenWalletState> Function()? deleteWalletAction;
  FutureOr<CitizenWalletState> Function(int walletIndex)?
  deleteDiagnosticAction;
  FutureOr<void> Function(int walletIndex)? repairAction;
  FutureOr<void> Function(String accountId, String name)? renameAction;
  FutureOr<void> Function(
    int index,
    BigInt revision,
    String name,
    bool diagnostic,
  )?
  renameWalletAction;
  FutureOr<List<CitizenAccountBalance>> Function(List<String>)? balancesAction;
  FutureOr<CitizenChainSyncStatus> Function()? syncAction;
  FutureOr<List<CitizenSdkDiagnostic>> Function()? diagnosticAction;
  CitizenSdkLifecycle lifecycle = CitizenSdkLifecycle.created;
  FutureOr<void> Function()? reconcileAction;
  CitizenSdkOperation<WalletSnapshot> snapshot() {
    calls.add('inspectWallets');
    return CitizenSdkOperation(
      operationId: 'snapshot',
      result: Future.sync(_snapshotLoader).then((s) {
        last = s;
        return (
          state: s,
          release: () async {
            calls.add('releaseSnapshot');
          },
        );
      }),
      cancel: () async {
        calls.add('cancelOperation');
        return true;
      },
    );
  }

  CitizenSdkOperation<CitizenWalletState> state() {
    calls.add('getWalletState');
    return testCitizenOperation(
      () => stateAction?.call() ?? last ?? _coldWalletSnapshot(),
    );
  }

  WalletActions get actions => WalletActions(
    snapshot: snapshot,
    state: state,
    balances: balances,
    order: (ids, revision) async {
      calls.add('reorderAccounts');
      if (orderAction == null) throw UnimplementedError('未配置账户排序');
      await orderAction!(ids, revision);
    },
    renameAccount: (id, name) async {
      calls.add('renameAccount');
      if (renameAction == null) throw UnimplementedError('未配置账户改名');
      await renameAction!(id, name);
    },
    renameWallet: (index, rev, name, diagnostic) async {
      calls.add('renameWallet');
      if (renameWalletAction == null) throw UnimplementedError('未配置钱包改名');
      await renameWalletAction!(index, rev, name, diagnostic);
    },
    remove: (id, whole, diagnostic) async {
      if (diagnostic != null) {
        calls.add('deleteDiagnosticWallet');
        if (deleteDiagnosticAction == null) {
          throw UnimplementedError('未配置异常钱包删除');
        }
        return await deleteDiagnosticAction!(diagnostic);
      } else if (whole) {
        calls.add('signAndDeleteWallet');
        if (deleteWalletAction == null) throw UnimplementedError('未配置整钱包删除');
        return await deleteWalletAction!();
      } else {
        calls.add('deleteAccount');
        if (deleteAction == null) throw UnimplementedError('未配置账户删除');
        return await deleteAction!(id!);
      }
    },
    repair: (index) async {
      calls.add('repairHotWallet');
      if (repairAction == null) throw UnimplementedError('未配置钱包验证');
      await repairAction!(index);
    },
    diagnostics: () async => diagnosticAction?.call() ?? [],
    syncStatus: () async {
      if (syncAction == null) throw UnimplementedError('未配置链状态');
      return syncAction!();
    },
    lifecycle: () => lifecycle,
    reconcile: () async {
      calls.add('reconcileCleanup');
      if (reconcileAction == null) throw UnimplementedError('未配置清理');
      await reconcileAction!();
    },
  );

  Future<List<CitizenAccountBalance>> balanceMany(List<String> ids) async {
    calls.add('getAccountBalances');
    return await balancesAction?.call(ids) ??
        [
          for (final id in ids)
            CitizenAccountBalance(
              accountId: id,
              block: CitizenBlockRef(
                hash: '0x${'00' * 32}',
                number: BigInt.one,
                finality: CitizenBlockFinality.finalized,
              ),
              freeFen: BigInt.from(100),
              reservedFen: BigInt.zero,
              totalFen: BigInt.from(100),
            ),
        ];
  }
}

CitizenWalletState _copyState(
  CitizenWalletState s, {
  BigInt? revision,
  List<String>? removedAccountIds,
  List<CitizenWalletStateAccount>? accounts,
  CitizenWalletProfile? profile,
}) => CitizenWalletState(
  revision: revision ?? s.revision,
  activeWalletIndex: s.activeWalletIndex,
  hotProfile: profile ?? s.hotProfile,
  accounts: accounts ?? s.accounts,
  initializationState: s.initializationState,
  cleanupPending: s.cleanupPending,
  removedAccountIds: removedAccountIds ?? s.removedAccountIds,
  diagnostics: s.diagnostics,
);
CitizenWalletState _withHotChild(String id, String name) {
  final s = testCitizenWalletState(), p = s.hotProfile!;
  final address = citizenCc58FromAccountId(testCitizenNetwork, id);
  final child = CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: 0,
    accountIndex: 1,
    accountId: id,
    cc58Address: address,
    name: name,
    createdAtMillis: BigInt.one,
    isDefault: false,
  );
  final profile = CitizenWalletProfile(
    walletIndex: p.walletIndex,
    walletName: p.walletName,
    masterAccountId: p.masterAccountId,
    origin: p.origin,
    createdAtMillis: p.createdAtMillis,
    activeAccountId: p.activeAccountId,
    accounts: [
      ...p.accounts,
      CitizenAccount(
        index: 1,
        accountId: id,
        cc58Address: address,
        name: name,
        createdAtMillis: BigInt.one,
        isActive: false,
      ),
    ],
  );
  return _copyState(s, profile: profile, accounts: [...s.accounts, child]);
}

CitizenWalletState _renameState(
  CitizenWalletState s,
  String id,
  String name, {
  required BigInt revision,
}) {
  final profile = s.hotProfile;
  return _copyState(
    s,
    revision: revision,
    profile: profile == null
        ? null
        : CitizenWalletProfile(
            walletIndex: profile.walletIndex,
            walletName: profile.walletName,
            masterAccountId: profile.masterAccountId,
            origin: profile.origin,
            createdAtMillis: profile.createdAtMillis,
            activeAccountId: profile.activeAccountId,
            accounts: [
              for (final a in profile.accounts)
                CitizenAccount(
                  index: a.index,
                  accountId: a.accountId,
                  cc58Address: a.cc58Address,
                  name: a.accountId == id ? name : a.name,
                  createdAtMillis: a.createdAtMillis,
                  isActive: a.isActive,
                ),
            ],
          ),
    accounts: [
      for (final a in s.accounts)
        CitizenWalletStateAccount(
          signMode: a.signMode,
          walletIndex: a.walletIndex,
          accountIndex: a.accountIndex,
          accountId: a.accountId,
          cc58Address: a.cc58Address,
          name: a.accountId == id ? name : a.name,
          createdAtMillis: a.createdAtMillis,
          isDefault: a.isDefault,
        ),
    ],
  );
}

CitizenChainSyncStatus _syncStatus({required bool syncing}) =>
    CitizenChainSyncStatus(
      peerCount: BigInt.zero,
      isSyncing: syncing,
      isUsable: false,
      best: CitizenBlockRef(
        hash: '0x${'00' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.best,
      ),
      finalized: CitizenBlockRef(
        hash: '0x${'00' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      ),
    );

// 验证多种字体尺寸下五项钱包菜单可滚动和点击。 / Verify that the five wallet menus under a variety of font sizes can be scrolled and clicked.

void suite24() {
  const labels = ['添加经典账户', '指定经典账户', '添加量子账户', '指定量子账户', '导入冷钱包'];
  const icons = [
    Icons.person_add_alt_1_outlined,
    Icons.tag_rounded,
    Icons.memory_outlined,
    Icons.radar_rounded,
    Icons.shield_outlined,
  ];
  for (final scenario in [
    (const Size(800, 300), 1.0),
    (const Size(360, 640), 2.0),
  ]) {
    testWidgets('五项底部菜单在 ${scenario.$1}、${scenario.$2} 倍字号下可滚动点击', (
      tester,
    ) async {
      tester.view.physicalSize = scenario.$1;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final calls = <String>[];
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scenario.$2)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => unawaited(
                      showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => WalletEntryChooserSheet(
                          canAddAccount: true,
                          derivations: CitizenAccountDerivation.values,
                          onAddNextAccount: () => calls.add(labels[0]),
                          onAddSpecifyAccount: () => calls.add(labels[1]),
                          onAddNextQuantumAccount: () => calls.add(labels[2]),
                          onAddSpecifyQuantumAccount: () =>
                              calls.add(labels[3]),
                          onImportCold: () => calls.add(labels[4]),
                          onCreateHot: () {},
                          onImportHot: () {},
                        ),
                      ),
                    ),
                    child: const Text('添加账户'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('添加账户'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final handle = find.byKey(const ValueKey('wallet-entry-drag-handle'));
      expect(handle, findsOneWidget);
      expect(
        tester.getCenter(handle).dx,
        closeTo(tester.getCenter(find.byType(WalletEntryChooserSheet)).dx, 0.1),
      );
      // 使用真实底部弹层限制，逐项滚动并点击，防止只在整页容器中验证菜单。 / Use the real bottom pop-up layer limit, scroll and click item by item to prevent the verification menu only in the whole page container.
      for (final label in labels) {
        final option = find.text(label);
        await tester.ensureVisible(option);
        await tester.pumpAndSettle();
        final index = labels.indexOf(label);
        if (index < icons.length) {
          final card = find.ancestor(
            of: option,
            matching: find.byType(ListTile),
          );
          final icon = find.descendant(
            of: card,
            matching: find.byIcon(icons[index]),
          );
          expect(icon, findsOneWidget);
          expect(
            tester.getCenter(icon).dx,
            lessThan(tester.getTopLeft(option).dx),
          );
        }
        await tester.tap(option);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      expect(calls, labels);
      Navigator.of(tester.element(find.text(labels.last))).pop();
      await tester.pumpAndSettle();
    });
  }
}

// 验证钱包卡片显示、异常模式及账户码填表后确认导入。 / Verify the display of the wallet card, the abnormal mode and the account code to fill in the form and confirm the import.

void suite25() {
  CitizenWalletStateAccount account({
    CitizenWalletSignMode mode = CitizenWalletSignMode.hot,
    int index = 1,
    String name = '我的钱包',
    bool isDefault = false,
  }) {
    final accountId = '0x${index.toRadixString(16).padLeft(64, '0')}';
    return CitizenWalletStateAccount(
      signMode: mode,
      walletIndex: index,
      accountIndex: mode == CitizenWalletSignMode.hot ? index : null,
      accountId: accountId,
      cc58Address: citizenCc58FromAccountId(testCitizenNetwork, accountId),
      name: name,
      createdAtMillis: BigInt.zero,
      isDefault: isDefault,
    );
  }

  Future<void> pumpTile(
    WidgetTester tester, {
    required CitizenWalletStateAccount wallet,
    bool showActions = true,
    bool isBroken = false,
  }) => tester.pumpWidget(
    Provider<CitizenNetwork>.value(
      value: testCitizenNetwork,
      child: TestLanguageApp(
        home: Scaffold(
          body: WalletListTile(
            wallet: wallet,
            walletName: wallet.name,
            balanceFen: BigInt.from(123456789),
            showActions: showActions,
            isDefault: wallet.isDefault,
            isBroken: isBroken,
            onTap: () {},
            onRename: () {},
            onDelete: () {},
          ),
        ),
      ),
    ),
  );

  testWidgets('保留名称、余额、默认文字和冷热配色', (tester) async {
    await pumpTile(
      tester,
      wallet: account(mode: CitizenWalletSignMode.cold, isDefault: true),
    );
    expect(find.text('我的钱包'), findsOneWidget);
    expect(find.text('1,234,567.89'), findsOneWidget);
    expect(find.text('默认'), findsOneWidget);
    final icon = tester.widget<Icon>(
      find.byIcon(Icons.account_balance_wallet_rounded).first,
    );
    expect(icon.color, AppTheme.info);
  });

  testWidgets('操作菜单仍只有重命名和删除钱包', (tester) async {
    await pumpTile(tester, wallet: account());
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除钱包'), findsOneWidget);
    expect(find.text('钱包详情'), findsNothing);
  });

  testWidgets('异常事实仍复用原卡片，按SDK原模式保留配色而不构造正常账户', (tester) async {
    for (final mode in <CitizenWalletSignMode?>[
      CitizenWalletSignMode.hot,
      CitizenWalletSignMode.cold,
      null,
    ]) {
      final diagnostic = CitizenWalletDiagnostic(
        walletIndex: 0,
        walletName: '原异常钱包',
        accountId: account().accountId,
        cc58Address: null,
        diagnosticReason: CitizenWalletDiagnosticReason.invalidStructure,
        signMode: mode,
        cleanupTargets: null,
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: WalletListTile(
                wallet: null,
                diagnostic: diagnostic,
                walletName: diagnostic.walletName,
                balanceFen: BigInt.zero,
                showActions: true,
                isBroken: true,
                onTap: () {},
                onRename: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('钱包数据异常，请验证热钱包或重新导入冷钱包'), findsOneWidget);
      expect(find.text('0'), findsNothing);
      expect(
        tester
            .widget<Icon>(find.byIcon(Icons.account_balance_wallet_rounded))
            .color,
        mode == CitizenWalletSignMode.hot ? AppTheme.danger : AppTheme.info,
      );
    }
  });

  testWidgets('账户码只填表，确认后才写入真实冷钱包目录', (tester) async {
    final core = (await tester.runAsync(
      () => openTestSdk(
        modules: CitizenSdkModules.wallet | CitizenSdkModules.qr,
        physicalUi: true,
      ),
    ))!;
    final sdk = core.sdk;
    final accountId = account(mode: CitizenWalletSignMode.cold).accountId;
    final wire = (await tester.runAsync(() => sdk.encodeAccountId(accountId)))!;
    final before = (await tester.runAsync(() => sdk.getWalletState().result))!;
    expect(before.accounts, isEmpty);

    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 100 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ready(), isTrue);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: sdk,
          child: TestLanguageApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const ImportColdWalletPage(),
                    ),
                  ),
                  child: const Text('打开导入页'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入页'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('扫码填入账户'));
    await waitFor(() => core.fixture.nativeResources.isNotEmpty);
    core.fixture.scanText(wire, CitizenQrScanPurpose.coldAccountImport);
    final field = find.byType(TextField);
    await waitFor(() => field.evaluate().isNotEmpty);
    expect(tester.widget<TextField>(field).controller!.text, accountId);
    final filled = (await tester.runAsync(() => sdk.getWalletState().result))!;
    expect(filled.accounts, isEmpty);
    expect(filled.revision, before.revision);

    await tester.tap(find.text('确认导入'));
    final opener = find.text('打开导入页');
    await waitFor(() => opener.evaluate().isNotEmpty);
    expect(opener, findsOneWidget);
    final after = (await tester.runAsync(() => sdk.getWalletState().result))!;
    expect(after.accounts.single.accountId, accountId);
    expect(after.accounts.single.signMode, CitizenWalletSignMode.cold);
    expect(after.revision, before.revision + BigInt.one);
  });
}

// 验证账户序号输入、批量追加、SDK错误映射及退出时序。 / Verify account serial number input, batch addition, SDK error mapping and exit timing.

void _testAccountManagement() {
  test('只启用钱包模块也能持久化纯冷钱包的默认顺序', () async {
    final core = await openTestSdk(modules: CitizenSdkModules.wallet);
    final first = '0x${'31' * 32}';
    final second = '0x${'32' * 32}';
    await core.sdk.importColdAccount(first, name: '冷钱包1号').result;
    final before = await core.sdk.importColdAccount(second, name: '冷钱包2号').result;
    final committed = await core.sdk
        .reorderAccounts(
          expectedRevision: before.revision,
          accountIds: [second, first],
        )
        .result;
    final saved = await core.sdk.getWalletState().result;
    expect(saved.revision, committed.revision);
    expect(saved.accounts.map((account) => account.accountId), [second, first]);
    expect(saved.defaultAccount?.accountId, second);
    expect(saved.activeWalletIndex, before.activeWalletIndex);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('citizenapp/security'),
          (_) async => null,
        ),
  );
  final harness = TestCitizenSdkHarness();

  testWidgets(
    '指定多个账户使用带空格键的输入配置并一次提交整批编号',
    (tester) async {
      List<Object?>? submitted;
      final actions = _Actions();
      actions.effect = () {
        submitted = actions.submitted;
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.authenticationCancelled,
          message: 'synthetic cancelled authentication',
        );
      };
      final sdk = harness.sdk;
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: sdk,
          child: TestLanguageApp(
            home: Scaffold(
              body: AddAccountSheet(
                masterId: testCitizenAccountId,
                mode: AddAccountMode.specify,
                derivation: CitizenAccountDerivation.sr25519,
                addNextAccount: actions.next,
                addAccounts: actions.many,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'synthetic mnemonic input',
      );
      final indices = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '账户序号',
      );
      await tester.showKeyboard(indices);
      expect(
        tester.testTextInput.setClientArgs!['inputType'],
        containsPair('name', 'TextInputType.text'),
      );
      expect(tester.widget<TextField>(indices).autocorrect, isFalse);
      expect(tester.widget<TextField>(indices).enableSuggestions, isFalse);

      // 只有分隔空格不能触发SDK；逐次编辑必须保留尾部空格，才能继续输入下一编号。 / Only the separated space cannot trigger the SDK; the sequential editing must keep the tail space before continuing to enter the next number.
      await tester.enterText(indices, '   ');
      await tester.ensureVisible(find.text('确认添加'));
      await tester.tap(find.text('确认添加'));
      await tester.pumpAndSettle();
      expect(find.text('请输入至少一个账户序号'), findsOneWidget);
      expect(actions.calls, isNot(contains('addAccounts')));
      for (final text in ['1', '1 ', '1 5', '1 5 ', '1 5 9']) {
        await tester.enterText(indices, text);
        expect(tester.widget<TextField>(indices).controller!.text, text);
      }
      // 文本键盘不放宽既有字符白名单；字母与标点仍不会成为编号内容。 / The text keyboard does not relax the white list of existing characters; letters and punctuation will still not become numbered content.
      await tester.enterText(indices, '1a 5, 9');
      expect(tester.widget<TextField>(indices).controller!.text, '1 5 9');
      await tester.ensureVisible(find.text('确认添加'));
      await tester.tap(find.text('确认添加'));
      await tester.pumpAndSettle();
      expect(submitted![2], <int>[1, 5, 9]);
      expect(
        actions.calls.where((call) => call == 'addAccounts'),
        hasLength(1),
      );
      expect(find.text('已取消添加账户'), findsOneWidget);
      expect(tester.widget<TextField>(indices).controller!.text, '1 5 9');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  for (final mode in AddAccountMode.values) {
    for (final leave in [false, true]) {
      testWidgets('追加${mode.name}：${leave ? '退出取消且迟到不导航' : '成功返回原入口'}', (
        tester,
      ) async {
        final pending = Completer<CitizenWalletProfile>();
        final method = mode == AddAccountMode.next
            ? 'addNextAccount'
            : 'addAccounts';
        final actions = _Actions()..effect = (() => pending.future);
        final sdk = harness.sdk;
        bool? result;
        await tester.pumpWidget(
          Provider<CitizenSdk>.value(
            value: sdk,
            child: TestLanguageApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      result = await showAddAccountSheet(
                        context,
                        masterId: testCitizenAccountId,
                        mode: mode,
                        derivation: CitizenAccountDerivation.mldsa65,
                        addNextAccount: actions.next,
                        addAccounts: actions.many,
                      );
                    },
                    child: const Text('打开追加'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开追加'));
        await tester.pumpAndSettle();
        expect(
          find.text(mode == AddAccountMode.next ? '添加下一个量子账户' : '添加指定量子账户'),
          findsOneWidget,
        );
        await tester.enterText(
          find.byType(TextField).first,
          'synthetic mnemonic input',
        );
        if (mode == AddAccountMode.specify) {
          await tester.enterText(
            find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.labelText == '账户序号',
            ),
            '1 5 9',
          );
        }
        await tester.ensureVisible(find.text('确认添加'));
        await tester.tap(find.text('确认添加'));
        await tester.pump();
        expect(actions.calls, contains(method));
        expect(actions.selectedDerivation, CitizenAccountDerivation.mldsa65);
        if (leave) {
          Navigator.of(tester.element(find.byType(AddAccountSheet))).pop();
          await tester.pumpAndSettle();
          expect(actions.cancels, 1);
        }
        pending.complete(testCitizenWalletProfile());
        await tester.pumpAndSettle();
        expect(result, leave ? isNull : isTrue);
        expect(find.text('打开追加'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final mode in AddAccountMode.values) {
    testWidgets('原${mode.name}模式只调用对应SDK追加，不另加密码确认或面板模式切换', (tester) async {
      List<Object?>? submitted;
      final actions = _Actions();
      actions.effect = () {
        submitted = actions.submitted;
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.invalidArgument,
          message: '合成追加错误',
        );
      };
      final sdk = harness.sdk;
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: sdk,
          child: TestLanguageApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: AddAccountSheet(
                masterId: testCitizenAccountId,
                mode: mode,
                derivation: CitizenAccountDerivation.sr25519,
                addNextAccount: actions.next,
                addAccounts: actions.many,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(mode == AddAccountMode.next ? '添加下一个经典账户' : '添加指定经典账户'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byType(TextField).first,
        'synthetic mnemonic input',
      );
      final password = find.byWidgetPredicate(
        (value) => value is TextField && value.obscureText,
      );
      await tester.enterText(password, 'Test123');
      if (mode == AddAccountMode.specify) {
        await tester.enterText(
          find.byWidgetPredicate(
            (value) =>
                value is TextField && value.decoration?.labelText == '账户序号',
          ),
          '1 5 9',
        );
      }
      await tester.ensureVisible(find.text('确认添加'));
      await tester.tap(find.text('确认添加'));
      await tester.pumpAndSettle();
      expect(find.text('确认钱包密码'), findsNothing);
      expect(submitted, isNotNull);
      expect(submitted![1], 'Test123');
      if (mode == AddAccountMode.next) {
        expect(submitted, hasLength(2));
      } else {
        expect(submitted![2], <int>[1, 5, 9]);
      }
      expect(find.text('请检查助记词、钱包密码和账户序号'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final mode in AddAccountMode.values) {
    for (final item in <(CitizenSdkErrorCode, String)>[
      (CitizenSdkErrorCode.keyInvalidated, '钱包安全密钥不可用，无法添加账户'),
      (CitizenSdkErrorCode.authenticationCancelled, '已取消添加账户'),
      (CitizenSdkErrorCode.conflict, '钱包状态已变化，请重新打开添加账户'),
      (CitizenSdkErrorCode.storage, '账户保存失败，请重试'),
      (CitizenSdkErrorCode.internal, '添加账户失败，请重试'),
    ]) {
      testWidgets('追加${mode.name}按错误类别显示中文：${item.$1.name}', (tester) async {
        final method = mode == AddAccountMode.next
            ? 'addNextAccount'
            : 'addAccounts';
        final actions = _Actions()
          ..effect = (() => throw CitizenSdkException(
            code: item.$1,
            message: 'synthetic internal vault detail',
          ));
        final sdk = harness.sdk;
        await tester.pumpWidget(
          Provider<CitizenSdk>.value(
            value: sdk,
            child: TestLanguageApp(
              home: Scaffold(
                body: AddAccountSheet(
                  masterId: testCitizenAccountId,
                  mode: mode,
                  derivation: CitizenAccountDerivation.sr25519,
                  addNextAccount: actions.next,
                  addAccounts: actions.many,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField).first,
          'synthetic mnemonic input',
        );
        if (mode == AddAccountMode.specify) {
          await tester.enterText(
            find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.labelText == '账户序号',
            ),
            '5',
          );
        }
        await tester.ensureVisible(find.text('确认添加'));
        await tester.tap(find.text('确认添加'));
        await tester.pumpAndSettle();
        expect(find.text(item.$2), findsOneWidget);
        expect(
          find.textContaining('synthetic internal vault detail'),
          findsNothing,
        );
        expect(find.byType(AddAccountSheet), findsOneWidget);
        expect(actions.calls.where((call) => call == method), hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}

// App追加动作输入/结果夹具；SDK纯输入校验仍走真实Core。 / App additional action input/result fixtures; SDK pure input verification still follows the real Core.
class _Actions {
  final calls = <String>[];
  List<Object?>? submitted;
  int cancels = 0;
  CitizenAccountDerivation? selectedDerivation;
  FutureOr<CitizenWalletProfile> Function()? effect;
  CitizenSdkOperation<CitizenWalletProfile> next({
    required String mnemonic,
    String password = '',
    CitizenAccountDerivation? derivation,
  }) {
    selectedDerivation = derivation;
    return _run('addNextAccount', [mnemonic, password]);
  }

  CitizenSdkOperation<CitizenWalletProfile> many({
    required String mnemonic,
    required List<int> indices,
    String password = '',
    CitizenAccountDerivation? derivation,
  }) {
    selectedDerivation = derivation;
    return _run('addAccounts', [mnemonic, password, indices]);
  }

  CitizenSdkOperation<CitizenWalletProfile> _run(
    String method,
    List<Object?> fields,
  ) {
    calls.add(method);
    submitted = fields;
    return CitizenSdkOperation(
      operationId: 'add-${calls.length}',
      result: Future.sync(() => effect?.call() ?? testCitizenWalletProfile()),
      cancel: () async {
        cancels++;
        return true;
      },
    );
  }
}

void _testAccountCards() {
  group('wallet_detail_header_test', suite26);
  group('wallet_action_card_test', suite27);
}

// 验证三卡片布局、精确付款账户、只读名称及原账户码。 / Verify the three-card layout, exact payer, read-only name and original account code.

/// 按已确认的三卡片样式验收，二维码继续使用SDK原协议。 / Verify the approved three-card design while retaining the SDK QR protocol.
void suite26() {
  useIsolatedIsar();
  final core = TestCitizenSdkHarness();
  late CitizenSdk sdk;
  setUp(() {
    sdk = core.sdk;
    SharedPreferences.setMockInitialValues({});
  });
  final wallet = CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: 0,
    accountIndex: 5,
    name: '日常账户',
    cc58Address: 'w5FSaGABE2SVAogLtyW4ZSuVnXQRURpNyyrRtTcQKSui6EH6m',
    accountId:
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    createdAtMillis: BigInt.zero,
    isDefault: false,
  );
  final transferred = <String>[];
  Completer<void>? transferWait;
  Future<void> pumpCard(
    WidgetTester tester, {
    String? name,
    Size size = const Size(390, 844),
    double textScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final navigation = WalletNavigation(
      transfer: (_, {required accountId}) async {
        transferred.add(accountId);
        await transferWait?.future;
      },
      history: ({required accountAddress, required accountId}) =>
          const SizedBox.shrink(),
      topup: (_, {required accountId, required token}) async => false,
      pettyWallet: ({required accountId}) => const SizedBox.shrink(),
      identity: () => const SizedBox.shrink(),
      recordDetail: ({required record}) => const SizedBox.shrink(),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenNetwork>.value(value: testCitizenNetwork),
          Provider<CitizenSdk>.value(value: sdk),
          Provider<WalletNavigation>.value(value: navigation),
          Provider<OffbankDirectory>.value(value: _OffbankDirectory()),
        ],
        child: TestLanguageApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: WalletDetailBody(
              account: wallet,
              name: name ?? wallet.name,
              onRefresh: () async {},
              actionKey: GlobalKey<WalletActionCardState>(),
              records: const [],
              balanceLoader: (id) async => CitizenAccountBalance(
                accountId: id,
                block: CitizenBlockRef(
                  hash: '0x${'11' * 32}',
                  number: BigInt.one,
                  finality: CitizenBlockFinality.finalized,
                ),
                freeFen: BigInt.from(999900),
                reservedFen: BigInt.from(100),
                totalFen: BigInt.from(1000000),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三卡片四角圆角、四周与卡间等距，精确绿色及账户总余额', (tester) async {
    await pumpCard(tester);
    expect(find.text(wallet.name), findsOneWidget);
    expect(find.text('账户余额'), findsOneWidget);
    expect(find.text('10,000.00'), findsOneWidget);
    expect(find.text('元'), findsOneWidget);
    expect(find.text('GMB'), findsNothing);
    expect(find.text(wallet.cc58Address), findsNothing);
    expect(find.byIcon(Icons.qr_code_rounded), findsNothing);
    final cards = [
      'wallet-detail-header',
      'wallet-action-card',
      'wallet-recent-records-card',
    ];
    final rects = [
      for (final key in cards) tester.getRect(find.byKey(ValueKey(key))),
    ];
    final gap = rects.first.left;
    expect(
      gap,
      AppLayout.scaled(tester.element(find.byType(WalletDetailBody)), 12),
    );
    for (var i = 0; i < cards.length; i++) {
      final card = tester.widget<Container>(find.byKey(ValueKey(cards[i])));
      final decoration = card.decoration! as BoxDecoration;
      expect(
        decoration.borderRadius,
        BorderRadius.circular(AppLayout.scaledValue(16)),
      );
      expect(card.clipBehavior, Clip.antiAlias);
      expect(rects[i].left, gap);
      expect(390 - rects[i].right, closeTo(gap, .01));
      if (i > 0) expect(rects[i].top - rects[i - 1].bottom, closeTo(gap, .01));
    }
    final header = tester.widget<Container>(
      find.byKey(const ValueKey('wallet-detail-header')),
    );
    expect(
      (header.decoration! as BoxDecoration).color,
      const Color(0xFF019473),
    );
    final transfer = tester.widget<FilledButton>(
      find.byKey(const ValueKey('wallet-transfer-button')),
    );
    expect(transfer.style!.backgroundColor!.resolve({}), Colors.white);
    expect(
      transfer.style!.foregroundColor!.resolve({}),
      const Color(0xFF019473),
    );
    final left = tester.getSize(
      find.byKey(const ValueKey('wallet-transfer-button')),
    );
    final right = tester.getSize(
      find.byKey(const ValueKey('wallet-receive-button')),
    );
    expect(left, right);
    expect(left.height, greaterThanOrEqualTo(48));
  });

  testWidgets('转账固定非默认详情账户，进行中拒绝重复打开', (tester) async {
    transferred.clear();
    transferWait = Completer<void>();
    await pumpCard(tester);
    await tester.tap(find.text('转账'));
    await tester.pump();
    expect(transferred, [wallet.accountId]);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-transfer-button')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-receive-button')),
          )
          .onPressed,
      isNull,
    );
    transferWait!.complete();
    transferWait = null;
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-transfer-button')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('收款沿用固定账户码、地址复制和关闭弹窗', (tester) async {
    await pumpCard(tester);
    await tester.tap(find.text('收款'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    final address = tester.widget<SelectableText>(
      find.byKey(const ValueKey('wallet-account-address')),
    );
    expect(address.textAlign, TextAlign.center);
    final raw = tester
        .widget<AppQrImage>(find.byKey(const ValueKey('wallet-account-qr')))
        .data;
    final parsed = await sdk.parseForPurpose(
      raw,
      CitizenQrScanPurpose.coldAccountImport,
    );
    expect(parsed.document.kind, CitizenQrKind.accountId);
    expect(parsed.accountId, wallet.accountId);
    expect(raw, isNot(contains(wallet.name)));
    expect(raw, isNot(contains('cc58_address')));
    final closeRect = tester.getRect(find.widgetWithText(TextButton, '关闭'));
    final copyRect = tester.getRect(find.widgetWithText(TextButton, '复制'));
    expect(closeRect.width, closeTo(copyRect.width, 0.01));
    expect(closeRect.height, closeTo(copyRect.height, 0.01));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  test('二维码载荷固定为k5且不携带本机名称和CC58', () async {
    final raw = await buildWalletAccountQrData(sdk, wallet.accountId);
    final parsed = await sdk.parseForPurpose(
      raw,
      CitizenQrScanPurpose.coldAccountImport,
    );
    expect(parsed.document.kind, CitizenQrKind.accountId);
    expect(parsed.document.requestId, isNull);
    expect(parsed.document.expiresAt, isNull);
    expect(parsed.accountId, wallet.accountId);
    expect(raw, isNot(contains(wallet.name)));
    expect(raw, isNot(contains('cc58_address')));
  });

  testWidgets('详情名称只读，外部更新后显示新名称', (tester) async {
    await pumpCard(tester);
    await tester.tap(find.text(wallet.name));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    await pumpCard(tester, name: '账户新名称');
    expect(find.text('账户新名称'), findsOneWidget);
  });

  for (final size in [const Size(375, 812), const Size(844, 390)]) {
    testWidgets('三卡片在$size及大字体下可滚动且无溢出', (tester) async {
      await pumpCard(tester, size: size, textScale: 2);
      await tester.ensureVisible(find.text('转账'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('交易记录'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

// 验证双币及零钱包布局、准确账户和共享防重复门禁。 / Verify the layout of dual currency and coin purse, accurate account and shared anti-duplication access control.

/// 验证双币入口、精确账户、共有余额及原零钱包绑定门禁，不调用真实付款。 / Verify the dual-currency entrance, accurate account, total balance and original coin purse binding access control, and do not call real payment.
void suite27() {
  useIsolatedIsar();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const accountId =
      '0x0404040404040404040404040404040404040404040404040404040404040404';
  const address = '5DummyAddress';
  final opened = <String>[];
  final openedPetty = <String>[];
  Completer<bool?>? waiting;
  Future<void> pumpCard(
    WidgetTester tester, {
    _OffbankDirectory? directory,
    OffbankBalances? balances,
  }) async {
    opened.clear();
    openedPetty.clear();
    final navigation = WalletNavigation(
      transfer: (_, {required accountId}) async {},
      history: ({required accountAddress, required accountId}) =>
          const SizedBox.shrink(),
      topup: (context, {required accountId, required token}) async {
        opened.add('$accountId:$token');
        return waiting == null ? false : await waiting!.future;
      },
      pettyWallet: ({required accountId}) {
        openedPetty.add(accountId);
        return const Scaffold(body: Text('测试零钱包'));
      },
      identity: () => const SizedBox.shrink(),
      recordDetail: ({required record}) => const SizedBox.shrink(),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: MultiProvider(
          providers: [
            Provider.value(value: navigation),
            if (balances != null) Provider<OffbankBalances>.value(value: balances),
            Provider<OffbankDirectory>.value(
              value: directory ?? _OffbankDirectory(),
            ),
          ],
          child: TestLanguageApp(
            home: Scaffold(
              body: ListView(
                children: [WalletActionCard(accountId: accountId)],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三个入口统一圆形图标，零钱包为实色圆底白图形', (tester) async {
    await pumpCard(tester);
    expect(find.text('充值/USDT'), findsOneWidget);
    expect(find.text('充值/USDC'), findsOneWidget);
    expect(find.text('提现'), findsNothing);
    expect(find.byType(SvgPicture), findsNWidgets(2));
    expect(find.byIcon(Icons.account_balance_wallet_outlined), findsOneWidget);
    final icon = tester.widget<Container>(
      find.byKey(const ValueKey('wallet-petty-icon')),
    );
    expect((icon.decoration! as BoxDecoration).shape, BoxShape.circle);
    expect((icon.decoration! as BoxDecoration).color, AppTheme.primary);
    expect(
      tester
          .widget<Icon>(find.byIcon(Icons.account_balance_wallet_outlined))
          .color,
      Colors.white,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('wallet-petty-icon'))),
      tester.getSize(find.byType(SvgPicture).first),
    );
  });
  for (final token in ['USDT', 'USDC']) {
    testWidgets('$token充值不要求清算行绑定且传递准确目标账户', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.text('充值/$token'));
      await tester.pumpAndSettle();
      expect(opened, ['$accountId:$token']);
      expect(find.textContaining('请先'), findsNothing);
    });
  }
  testWidgets('两个入口共享进行中门禁，不同时开启两次充值', (tester) async {
    waiting = Completer<bool?>();
    await pumpCard(tester);
    await tester.tap(find.text('充值/USDT'));
    await tester.tap(find.text('充值/USDC'));
    expect(opened, ['$accountId:USDT']);
    waiting!.complete(false);
    await tester.pumpAndSettle();
    waiting = null;
  });
  testWidgets('充值返回释放入口，下一次仍准确使用发起账户', (tester) async {
    waiting = Completer<bool?>();
    await pumpCard(tester);
    await tester.tap(find.text('充值/USDC'));
    waiting!.complete(true);
    await tester.pumpAndSettle();
    expect(opened, ['$accountId:USDC']);
    waiting = null;
    await tester.tap(find.text('充值/USDC'));
    await tester.pumpAndSettle();
    expect(opened, ['$accountId:USDC', '$accountId:USDC']);
  });
  testWidgets('充值区只有两种充值和零钱包，三图标与两条40短线居中', (tester) async {
    await pumpCard(tester);
    expect(find.text('公民付出款'), findsNothing);
    expect(find.byKey(const ValueKey('wallet-payout-divider')), findsNothing);
    final first = tester.getCenter(find.byType(SvgPicture).first);
    final second = tester.getCenter(find.byType(SvgPicture).last);
    final petty = tester.getCenter(
      find.byKey(const ValueKey('wallet-petty-icon')),
    );
    final short = find.byKey(const ValueKey('wallet-topup-divider'));
    final long = find.byKey(const ValueKey('wallet-petty-divider'));
    expect(find.byKey(const ValueKey('wallet-onchain-balance')), findsNothing);
    expect(find.text('1,280.35 元'), findsNothing);
    expect(first.dy, closeTo(second.dy, .1));
    expect(second.dy, closeTo(petty.dy, .1));
    expect(tester.getCenter(short).dy, closeTo(first.dy, .1));
    expect(tester.getCenter(long).dy, closeTo(petty.dy, .1));
    expect(
      tester.getSize(short).height,
      closeTo(tester.getSize(long).height, .1),
    );
    final iconHeight = tester.getSize(find.byType(SvgPicture).first).height;
    expect(tester.getSize(short).height, closeTo(iconHeight * 40 / 48, .1));
    expect(tester.getSize(short).height, lessThan(iconHeight));
    expect(tester.getCenter(long).dx, closeTo((second.dx + petty.dx) / 2, .1));
    expect(second.dx - first.dx, closeTo(petty.dx - second.dx, .1));
  });
  testWidgets('未开户显示零余额并能进入零钱包开户', (tester) async {
    await pumpCard(tester);
    expect(find.text('0.00 元'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(openedPetty, [accountId]);
    expect(opened, isEmpty);
  });

  testWidgets('查询失败不显示虚假零余额，仍可进入零钱包刷新', (tester) async {
    final directory = _OffbankDirectory()..fail = true;
    await pumpCard(tester, directory: directory);
    expect(find.text('查询失败'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(openedPetty, [accountId]);
  });

  testWidgets('无快照或快照旧端点时仍只用链上登记的清算行 HTTPS 源站 并打开同账户', (tester) async {
    const binding = OffbankBindingSnapshot(
      cidNumber: 'test-offbank',
      fullName: '测试清算行',
      shortName: '',
      mainAccountId: accountId,
      payAccountId: accountId,
      peerId: 'test-peer',
      rpcDomain: 'offbank.example',
      rpcPort: 443,
      boundAtMs: 1,
      lastVerifiedAtMs: 1,
    );
    final directory = _OffbankDirectory()
      ..binding = (
        endpoint: const OffbankNodeEndpoint(
          cidNumber: 'test-offbank',
          peerId: 'test-peer',
          rpcDomain: 'current.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
        title: '测试清算行',
      );
    final urls = <String>[];
    final balances = OffbankBalances(rpc: (url) {
      urls.add(url);
      return _CurrentOffbankRpc(url);
    });
    addTearDown(balances.invalidateAll);
    await tester.runAsync(() => UserIsar.instance.writeOffbankBalance(
        accountId, '${testCitizenNetwork.genesisHash}/test-offbank/${binding.origin}', BigInt.from(900)));
    await pumpCard(tester, directory: directory, balances: balances);
    for (var i = 0; i < 40 && find.text('4.25 元').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(urls, [directory.binding!.endpoint.origin]);
    expect(find.text('4.25 元'), findsOneWidget);
    await tester.runAsync(
      () => OffbankPrefs.saveSnapshot(accountId, binding),
    );
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(openedPetty, [accountId]);
    expect(find.text('测试零钱包'), findsOneWidget);
    expect(directory.accounts, everyElement(accountId));
    expect(directory.accounts.length, 1);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('统一详情仅顶部显示链上余额，交易记录四角完整', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    final account = CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: accountId,
      cc58Address: address,
      name: '测试账户',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    );
    Future<({List<int> pixels, int width, int height})> pixels() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final value = (
          pixels: data!.buffer.asUint8List() as List<int>,
          width: image.width,
          height: image.height,
        );
        image.dispose();
        return value;
      }))!;
    }

    Widget host(Widget body) => RepaintBoundary(
      key: boundaryKey,
      child: TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(body: body),
      ),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: host(
          WalletDetailBody(
            account: account,
            name: account.name,
            onRefresh: () async {},
            actionKey: GlobalKey<WalletActionCardState>(),
            records: const [],
            balanceLoader: (id) async => CitizenAccountBalance(
              accountId: id,
              block: CitizenBlockRef(
                hash: '0x${'11' * 32}',
                number: BigInt.one,
                finality: CitizenBlockFinality.finalized,
              ),
              freeFen: BigInt.from(128035),
              reservedFen: BigInt.zero,
              totalFen: BigInt.from(128035),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1,280.35'), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-onchain-balance')), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    final rect = tester.getRect(
      find.byKey(const ValueKey('wallet-recent-records-card')),
    );
    final actual = await pixels();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: host(
          Stack(
            children: [
              Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final expected = await pixels();
    var differences = 0;
    for (var x = 1; x < 12; x++) {
      for (var y = 1; y < 12; y++) {
        for (final p in [
          (rect.left.round() + x, rect.top.round() + y),
          (rect.right.round() - 1 - x, rect.top.round() + y),
          (rect.left.round() + x, rect.bottom.round() - 1 - y),
          (rect.right.round() - 1 - x, rect.bottom.round() - 1 - y),
        ]) {
          final index = (p.$2 * actual.width + p.$1) * 4;
          if (List.generate(
            4,
            (c) =>
                (actual.pixels[index + c] - expected.pixels[index + c]).abs(),
          ).any((d) => d > 2)) {
            differences++;
          }
        }
      }
    }
    expect(differences, 0, reason: '共用交易记录卡四角边框完整');
  });
}

class _OffbankDirectory extends OffbankDirectory {
  final accounts = <String>[];
  OffbankBinding? binding;
  bool fail = false;

  @override
  Future<List<OffbankBinding>> opened(String accountId) async {
    accounts.add(accountId);
    if (fail) throw StateError('链读取失败');
    return [if (binding != null) binding!];
  }
}

class _CurrentOffbankRpc extends OffbankRpc {
  _CurrentOffbankRpc(super.origin);

  @override
  Future<BigInt> queryBalance(String offbankCid, String accountId) async => BigInt.from(425);
}
