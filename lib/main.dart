// 初始化 SDK 和本地数据，装配应用壳并协调语言、推送及前后台生命周期。

import 'package:citizen_wallet/bank.dart' show ClearingBankPrefs;
import 'package:citizen_wallet/clearing.dart' show ClearingBalances;
import 'package:citizen_user/user.dart' show UserMembershipHost;
import 'package:citizen_membership/membership.dart';
import 'package:citizen_wallet/transfer.dart';
import 'package:citizen_chain/balance.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart' show UserContactService;
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/web.dart';

import 'navigation.dart';

import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, CitizenTabPage;
import 'package:citizen_user/user.dart'
    show UserNavigation, CurrentUserContext, IdentityBinding;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/security.dart';

import 'dart:convert';

import 'package:citizen_user/user.dart' show Notifications;

import 'dart:async';

import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import 'package:citizen_chat/chat.dart' as chat;
import 'package:citizen_square/square.dart';

import 'package:citizen_chat/chat.dart';
import 'package:citizenapp/security.dart';
import 'package:citizen_wallet/history.dart'
    show WalletTransactionHistoryService;
import 'package:citizenapp/user.dart';

import 'package:citizen_user/user.dart'
    show FinalizedIdentityResolver, CidBusinessGate, MyIdService, MyIdStatus;

import 'package:citizen_storage/user.dart';
import 'package:citizen_system/update.dart';
import 'package:citizen_user/user.dart'
    show
        MlsDeviceRegistrar,
        MlsAuthentication,
        MlsAuthenticationException,
        SquareSessionProvider;

import 'package:citizen_user/user.dart' show SquareApiClient;

import 'package:citizen_system/push.dart';
import 'package:citizen_user/user.dart' show RegistrationCoordinator;
import 'package:citizen_system/sign.dart';

import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_wallet/gate.dart' show WalletGate;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 初始化唯一完整SDK会话和本机数据，处理启动清理与擦除恢复。 / Initialize the unique complete SDK session and local data, and process startup cleaning and erase recovery.

final appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  MembershipHost.current = const UserMembershipHost();
  WidgetsFlutterBinding.ensureInitialized();
  runApp(AppStartup(initialize: _initializeApplication));
}

// 初始化完成前只显示启动状态，不放行业务页面或擦除门闩。 / Show startup state until initialization and wipe admission complete.
class AppStartup extends StatefulWidget {
  const AppStartup({super.key, required this.initialize});
  final Future<Widget> Function() initialize;
  @override
  State<AppStartup> createState() => _AppStartupState();
}

class _AppStartupState extends State<AppStartup> {
  Widget? _application;
  Object? _error;
  bool _starting = false;
  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      final application = await widget.initialize();
      if (mounted) setState(() => _application = application);
    } catch (error, stack) {
      AppLog.walletFailure(error, method: 'startup');
      AppLog.d('[Startup] 初始化失败：$error\n$stack');
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_application != null) return _application!;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      localizationsDelegates: Language.delegates,
      supportedLocales: Language.supportedLocales,
      localeListResolutionCallback: (locales, _) =>
          Language.resolveDeviceLocales(locales ?? const []),
      home: Builder(builder: _buildStartupStatus),
    );
  }

  Widget _buildStartupStatus(BuildContext context) {
    final strings = Language.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_starting)
                  const CircularProgressIndicator()
                else
                  const Icon(
                    Icons.error_outline,
                    size: 48,
                    color: AppTheme.danger,
                  ),
                const SizedBox(height: 16),
                Text(
                  _starting ? strings.appStarting : strings.appStartFailed,
                  textAlign: TextAlign.center,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error is _StartupCleanupFailure
                        ? strings.appStartupCleanupFailed
                        : strings.appStartupRetry,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  if (_error is! _StartupCleanupFailure)
                    FilledButton(
                      onPressed: _start,
                      child: Text(Language.of(context).retry),
                    ),
                  TextButton(
                    onPressed: SystemNavigator.pop,
                    child: Text(Language.of(context).exitApp),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StartupCleanupFailure implements Exception {
  const _StartupCleanupFailure();
}

// 启动失败只输出固定阶段和SDK闭集原因，不记录异常正文、路径或业务数据。
Future<T> _startupStep<T>(String method, Future<T> Function() operation) async {
  try {
    return await operation();
  } catch (error) {
    AppLog.walletFailure(error, method: method);
    rethrow;
  }
}

Future<Widget> _initializeApplication() async {
  // 只删除App明确拥有的旧非钱包材料，删除失败终止启动。 / Only delete the old non-wallet materials clearly owned by the App, and terminate the start-up if the deletion fails.
  await _startupStep(
    'startup_cleanup',
    SystemProtectedStorage.eraseObsoleteDataMaterial,
  );
  await _startupStep(
    'startup_language',
    () => AppLanguage.instance.initialize(
      read: UserIsar.instance.readLanguageCode,
      write: UserIsar.instance.writeLanguageCode,
    ),
  );

  // CitizenApp 只打开一个完整 CitizenSDK session。钱包、签名、QR_V1、 / CitizenApp only opens a complete CitizenSDK session. Wallet, signature, QR_V1,
  // 轻节点、交易与 execution history 共用同一个 Engine generation。 / Light nodes, transactions and execution history share the same Engine generation.
  final citizenSdk = await _startupStep(
    'startup_sdk',
    () => CitizenSdk.open(
      modules: CitizenSdkModules.full,
      balanceStorage: (
        read: UserIsar.instance.readBalance,
        write: UserIsar.instance.writeBalance,
      ),
    ),
  );
  try {
    await BiometricAuthText.setWalletPrompt(
      citizenSdk,
      AppLanguage.instance.effectiveLocale,
    );
    late final CurrentUserContext currentUserContext;
    late final chat.ChatRuntime Function() readChatRuntime;
    final registrationCoordinator = RegistrationCoordinator();
    final authentication = MlsAuthentication(
      readLocalIdentity: () =>
          (() => readChatRuntime())().readLocalMlsIdentity(),
      createProof: (request) =>
          (() => readChatRuntime())().createMlsAuthenticationProof(request),
      currentBinding: () async {
        // 注册进行中不让自动服务准备抢先建立设备权限。 / During the registration process, the automatic service is not allowed to prepare to establish device permissions first.
        if (registrationCoordinator.isRegistering) {
          throw const MlsAuthenticationException(
            '注册仍在进行',
            code: 'identityUnavailable',
          );
        }
        final current = await currentUserContext.resolve();
        final binding = current?.binding;
        if (current == null ||
            binding == null ||
            binding.accountId != current.accountId) {
          throw const MlsAuthenticationException(
            '当前身份尚未验证',
            code: 'identityUnavailable',
          );
        }
        return (
          cidNumber: binding.cidNumber,
          accountId: binding.accountId,
          bindRev: binding.bindRev,
        );
      },
    );
    final registrar = MlsDeviceRegistrar(authentication: authentication);
    final accountSecurity = AccountSecurityService(
      removeClearingBalances: ClearingBalances.instance.remove,
      clearClearingBankBinding: ClearingBankPrefs.clear,
      wallet: citizenSdk,
      signing: citizenSdk,
      mlsDeviceRegistrar: registrar.register,
      coldMlsDeviceBindingSigner:
          ({
            required binding,
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) => _signColdMlsDeviceBinding(
            wallet: citizenSdk,
            signing: citizenSdk,
            binding: binding,
            payload: payload,
            signingMessage: signingMessage,
            publicKey: publicKey,
            issuedAtMillis: issuedAtMillis,
          ),
    );
    currentUserContext = CurrentUserContext(
      wallet: citizenSdk,
      accountSecurity: accountSecurity,
    );
    final chainData = ChainDataService.forSdk(citizenSdk);
    final finalizedIdentityResolver = FinalizedIdentityResolver(
      chainData: chainData,
      wallet: citizenSdk,
      chain: citizenSdk,
      identityRevision: accountSecurity.revision,
    );
    SquareApiClient.resourceGate = MembershipAccess.resourceGate;
    final squareApiClient = SquareContentClient();
    final appPushService = AppPushService();
    late final SquareSessionProvider squareSessionProvider;
    late final MyIdService identityService;
    chat.ChatRuntime? sharedChatRuntime;
    final cidBusinessGate = CidBusinessGate(
      currentUserContext: currentUserContext,
      identityResolver: finalizedIdentityResolver,
      revision: accountSecurity.revision,
      synchronizeIdentity: (verified) =>
          identityService.synchronizeIdentity(verified),
    );
    squareSessionProvider = SquareSessionProvider(
      accountSecurity: accountSecurity,
      currentUserContext: currentUserContext,
      client: squareApiClient,
      authentication: authentication,
      cidBusinessGate: cidBusinessGate,
    );

    identityService = MyIdService(
      wallet: citizenSdk,
      signing: citizenSdk,
      chain: citizenSdk,
      transactions: citizenSdk,
      history: citizenSdk,
      accountSecurity: accountSecurity,
      currentUserContext: currentUserContext,
      identityResolver: finalizedIdentityResolver,
      sessionProvider: squareSessionProvider,
      onChatBindingChanged: (binding, {required existingOnly}) async {
        final chat.ChatRuntime? runtime = existingOnly
            ? (() => sharedChatRuntime).call()
            : (() => readChatRuntime())();
        await runtime?.convergeFinalizedBinding(
          chat.ChatBinding.fromIdentity(binding),
        );
      },
    );

    // 任何 ChatRuntime、钱包页或 PIN 门禁构造前先处理跨重启擦除门闩。 / Process the cross-reboot to erase the lath before any ChatRuntime, wallet page or PIN access control structure.
    // pending 不依赖已被平台阶段删除的 PIN，直接继续全量擦除； / Pending does not rely on the PIN that has been deleted in the platform stage, and directly continues to erase the full amount;
    // 当前进程无论成败都只允许重试或退出，禁止恢复业务运行态。 / The current process is only allowed to retry or exit regardless of success or failure, and it is forbidden to restore the business operation state.
    var wipeStartupResult = await AppLockService.recoverPersistentWipeAtStartup(
      wallet: citizenSdk,
      accountSecurity: accountSecurity,
    );
    // Documents 暂时不可用时先在业务初始化前有界复查；只有连续失败才进入 / When Documents Are Temporarily Unavailable, There Is A Boundary Review Before The Business Initialization; Only Continuous Failures Can Be Entered.
    // 安全阻断页，不能要求用户通过强退重开代替正常的启动恢复。 / Securely block the page, and the user cannot be required to replace the normal boot recovery through forced re-opening.
    if (wipeStartupResult == AppDataWipeStartupResult.preflightBlocked) {
      for (final delay in <Duration>[
        const Duration(milliseconds: 100),
        const Duration(milliseconds: 300),
        const Duration(milliseconds: 900),
      ]) {
        await Future<void>.delayed(delay);
        wipeStartupResult = await AppLockService.recoverPersistentWipeAtStartup(
          wallet: citizenSdk,
          accountSecurity: accountSecurity,
        );
        if (wipeStartupResult != AppDataWipeStartupResult.preflightBlocked) {
          break;
        }
      }
    }
    if (wipeStartupResult != AppDataWipeStartupResult.ready) {
      return _DataWipeRecoveryApp(
        initialResult: wipeStartupResult,
        sdk: citizenSdk,
        accountSecurity: accountSecurity,
      );
    }

    // 普通认证和聊天惰性共用一个运行实例；擦除门闩通过前不创建MLS状态。 / Ordinary authentication and chat inertia share a running instance; do not create the MLS state before the lat is passed.
    readChatRuntime = () => sharedChatRuntime ??= chat.ChatRuntime(
      accountSecurity: accountSecurity,
      currentUserContext: currentUserContext,
      squareSessionProvider: squareSessionProvider,
      appPushService: appPushService,
      onClosing: authentication.close,
    );

    // 钱包仍由唯一SDK拥有；轻节点启动不再成为本地页面显示的前置等待。 / The wallet is still owned by the only SDK; the light node startup is no longer the front-wait displayed on the local page.
    final transactionHistory = WalletTransactionHistoryService(
      history: citizenSdk,
      chain: citizenSdk,
      wallet: citizenSdk,
      events: citizenSdk.events,
    );
    // 擦除恢复及原安全前置已完成，聊天仍惰性创建；后台入口不负责启动钱包或节点。 / The erasure recovery and the original security prefix have been completed, and the chat is still created lazily; the background entrance is not responsible for starting the wallet or node.
    registerAppPushBackgroundHandler(chatRuntimeBackgroundHandler);

    // 诊断 — 把所有 framework / widget 静默吞掉的异常都打到 logcat。 / Diagnosis - Put all exceptions silently swallowed by framework / widget to logcat.
    // 默认 ErrorWidget 在某些场景下表现为空白方块（白屏），这里换成显眼的红框 + 文字。 / By default, ErrorWidget behaves as a blank square (white screen) in some scenarios, which is replaced by a conspicuous red box + text.
    FlutterError.onError = (details) {
      FlutterError.dumpErrorToConsole(details);
      AppLog.d(
        '[FlutterError-Diag] library=${details.library} ctx=${details.context} '
        'exception=${details.exception}',
      );
    };
    ErrorWidget.builder = (FlutterErrorDetails details) {
      AppLog.d(
        '[ErrorWidget-Diag] exception=${details.exception}\nstack=${details.stack}',
      );
      return Material(
        color: const Color(0xFFFFEEEE),
        child: Padding(
          padding: EdgeInsets.all(AppLayout.scaledValue(12)),
          child: SingleChildScrollView(
            child: Text(
              'WIDGET ERROR:\n${details.exception}\n\n${details.stack}',
              style: TextStyle(
                color: const Color(0xFFB00020),
                fontSize: AppLayout.scaledValue(12),
              ),
            ),
          ),
        ),
      );
    };

    // 状态栏样式 / Status bar style
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        systemNavigationBarColor: AppTheme.surfaceCard,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
    );

    return CitizenApp(
      sdk: citizenSdk,
      startChain: () => citizenSdk.start(),
      registrationCoordinator: registrationCoordinator,
      identityService: identityService,
      accountSecurity: accountSecurity,
      currentUserContext: currentUserContext,
      finalizedIdentityResolver: finalizedIdentityResolver,
      cidBusinessGate: cidBusinessGate,
      squareSessionProvider: squareSessionProvider,
      squareApiClient: squareApiClient,
      appPushService: appPushService,
      transactionHistory: transactionHistory,
      chatRuntimeFactory: readChatRuntime,
      closeChatRuntime: () async {
        await sharedChatRuntime?.close();
      },
    );
  } catch (error, stack) {
    try {
      await citizenSdk.close();
    } catch (_) {
      throw const _StartupCleanupFailure();
    }
    Error.throwWithStackTrace(error, stack);
  }
}

/// 持久 pending marker 的唯一启动终态：不构造任何业务页面。 / The unique startup end state of the persistent pending marker: do not construct any business page.
class _DataWipeRecoveryApp extends StatelessWidget {
  const _DataWipeRecoveryApp({
    required this.initialResult,
    required this.sdk,
    required this.accountSecurity,
  });

  final AppDataWipeStartupResult initialResult;
  final CitizenSdk sdk;
  final AccountSecurityService accountSecurity;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      localizationsDelegates: Language.delegates,
      supportedLocales: Language.supportedLocales,
      localeListResolutionCallback: (locales, _) =>
          Language.resolveDeviceLocales(locales ?? const []),
      title: '公民',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: _DataWipeRecoveryPage(
        initialResult: initialResult,
        sdk: sdk,
        accountSecurity: accountSecurity,
      ),
    );
  }
}

class _DataWipeRecoveryPage extends StatefulWidget {
  const _DataWipeRecoveryPage({
    required this.initialResult,
    required this.sdk,
    required this.accountSecurity,
  });

  final AppDataWipeStartupResult initialResult;
  final CitizenSdk sdk;
  final AccountSecurityService accountSecurity;

  @override
  State<_DataWipeRecoveryPage> createState() => _DataWipeRecoveryPageState();
}

class _DataWipeRecoveryPageState extends State<_DataWipeRecoveryPage> {
  late AppDataWipeStartupResult _result;
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _result = widget.initialResult;
    // 擦除待重试时不再等待用户操作；完成态也立即退出，禁止停留在恢复页面重新进入业务流程。 / Do not wait for user input while a wipe awaits retry. Exit immediately after completion as well; never remain on the recovery page and reenter business flows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_result == AppDataWipeStartupResult.retryRequired) {
        unawaited(_retryUntilComplete());
      } else if (_result == AppDataWipeStartupResult.dataWiped) {
        unawaited(SystemNavigator.pop());
      }
    });
  }

  Future<void> _retryUntilComplete() async {
    if (_retrying || _result != AppDataWipeStartupResult.retryRequired) return;
    setState(() => _retrying = true);
    await EmergencyWipePlatform.beginProtectedExecution();
    while (mounted) {
      try {
        await AppLockService.wipeAllData(
          wallet: widget.sdk,
          accountSecurity: widget.accountSecurity,
        );
        if (!mounted) return;
        setState(() => _result = AppDataWipeStartupResult.dataWiped);
        await EmergencyWipePlatform.finishProtectedExecution();
        await SystemNavigator.pop();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final preflightBlocked =
        _result == AppDataWipeStartupResult.preflightBlocked;
    if (!preflightBlocked) {
      return const PopScope(
        canPop: false,
        child: ColoredBox(color: Colors.black),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.warning_amber,
                  size: 56,
                  color: AppTheme.danger,
                ),
                const SizedBox(height: 20),
                Text(
                  Language.of(context).securityStateUnknown,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                Text(
                  Language.of(context).restartWithoutWipe,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 24),
                TextButton(
                  onPressed: () => SystemNavigator.pop(),
                  child: Text(Language.of(context).exitApp),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 当前默认账户是冷账户时，用 CitizenWallet 扫码签署同一MLS公钥的0x1C登记摘要。 / When the current default account is a cold account, use CitizenWallet to scan the code to sign the 0x1C registration summary of the same MLS public key.
Future<String> _signColdMlsDeviceBinding({
  required CitizenSdk wallet,
  required CitizenSdk signing,
  required IdentityBinding binding,
  required Uint8List payload,
  required Uint8List signingMessage,
  required String publicKey,
  required int issuedAtMillis,
}) async {
  final account = (await wallet.getWalletState().result).defaultAccount;
  if (account == null ||
      account.signMode != CitizenWalletSignMode.cold ||
      account.accountId != binding.accountId ||
      !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(publicKey)) {
    throw const AccountSecurityException('当前默认账户不是该 CID 的冷钱包账户');
  }
  final context = appNavigatorKey.currentContext;
  if (context == null) {
    throw const AccountSecurityException('当前页面无法发起冷钱包MLS登记签名');
  }
  if (!context.mounted) {
    throw const AccountSecurityException('当前页面已经关闭');
  }
  final signature = await signCitizenPayload(
    signing: signing,
    context: context,
    accountId: binding.accountId,
    payload: payload,
    action: CitizenQrActions.mlsDeviceBind,
    transform: CitizenSigningTransform.blake2Domain(
      Uint8List.fromList(<int>[...kGmbSignDomain, kOpSignMlsDeviceBind]),
    ),
  );
  final current = (await wallet.getWalletState().result).defaultAccount;
  if (current == null ||
      current.signMode != CitizenWalletSignMode.cold ||
      current.accountId != binding.accountId ||
      !await CitizenSdk.verify(
        accountId: binding.accountId,
        signature: signature,
        payload: signingMessage,
      )) {
    throw const AccountSecurityException('冷钱包MLS登记签名无效');
  }
  return '0x${_lowerHex(signature)}';
}

String _lowerHex(List<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

// 装配应用页面、应用锁和SDK生命周期，协调推送与前后台业务。 / Assemble application pages, application locks and SDK lifecycle, and coordinate push and front-end business.

// App界面、生命周期和跨包装配由根App包唯一拥有。 / The App interface, lifecycle and cross-packaging are uniquely owned by the root App package.
class CitizenApp extends StatefulWidget {
  const CitizenApp({
    super.key,
    this.registrationCoordinator,
    this.identityService,
    this.startChain,
    this.stopSdk,
    this.closeSdk,
    this.sdkLifecycle,
    required this.sdk,
    required this.accountSecurity,
    required this.currentUserContext,
    required this.finalizedIdentityResolver,
    required this.cidBusinessGate,
    required this.squareSessionProvider,
    required this.squareApiClient,
    required this.appPushService,
    required this.transactionHistory,
    required this.chatRuntimeFactory,
    required this.closeChatRuntime,
  });

  final MyIdService? identityService;
  final Future<void> Function()? startChain;

  /// 根关闭的动作边界；缺省仍遵守同一SDK停止/检查点及关闭顺序。 / Root closed action boundary; by default, it still follows the same SDK stop/checkpoint and shutdown order.
  final Future<void> Function()? stopSdk;
  final Future<void> Function()? closeSdk;
  final CitizenSdkLifecycle Function()? sdkLifecycle;
  final RegistrationCoordinator? registrationCoordinator;
  final CitizenSdk sdk;
  final AccountSecurityService accountSecurity;
  final CurrentUserContext currentUserContext;
  final FinalizedIdentityResolver finalizedIdentityResolver;
  final CidBusinessGate cidBusinessGate;
  final SquareSessionProvider squareSessionProvider;
  final SquareContentClient squareApiClient;
  final AppPushService appPushService;
  final WalletTransactionHistoryService transactionHistory;
  final chat.ChatRuntime Function() chatRuntimeFactory;
  final Future<void> Function() closeChatRuntime;

  @override
  State<CitizenApp> createState() => _CitizenAppState();
}

class _CitizenAppState extends State<CitizenApp> with WidgetsBindingObserver {
  Future<void> _chainStartup = Future<void>.value();
  bool _closing = false;
  StreamSubscription<CitizenSdkEvent>? _identityEvents;
  String? _identityAccount;
  bool _identityRetry = true;
  bool _identityRequested = false;
  Future<void>? _identitySync;
  late final _chainData = ChainDataService.forSdk(widget.sdk);
  String? _chainIdentityKey;
  void _onChainData() {
    if (_closing || _chainData.isStale) return;
    final value = _chainData.snapshot;
    if (value == null) return;
    final identity = value.own?.identity;
    final key = jsonEncode([
      value.accountId,
      value.ownCid,
      identity?.bindRev,
      identity?.votingIdentity,
      identity?.candidateIdentity,
    ]);
    if (_chainIdentityKey == key) return;
    _chainIdentityKey = key;
    _identityRetry = true;
    _requestIdentitySync();
  }

  late final _topupUpdates = TopupUpdates(
    readArrival: widget.transactionHistory.readIncomingTransfer,
  );
  final _topupWallet = TopupWalletSession();
  final _topupPushSubs = <StreamSubscription<Map<String, dynamic>>>[];
  Future<void> _receiveTopupPush(Map<String, dynamic> data) async {
    try {
      final raw = data['citizen'] ?? data;
      if (raw is String && utf8.encode(raw).length > 4096) return;
      final payload = raw is String ? jsonDecode(raw) : raw;
      if (payload is Map<String, dynamic>) await _topupUpdates.receive(payload);
    } on Object {
      AppLog.d('topup_push_unavailable');
    }
  }

  /// 充值通知不要求CID；只读已有系统令牌，不新申请通知权限。 / Recharge notifications do not require CID; only read existing system tokens, do not apply for new notification permissions.
  Future<void> _refreshTopupNotify() async {
    try {
      final endpoint = await widget.appPushService
          .readToken(requestPermission: false)
          .timeout(const Duration(seconds: 2));
      if (_closing) return;
      _topupUpdates.notify = {
        'push_provider': endpoint.provider,
        'push_token': endpoint.token,
        'apns_env': endpoint.apnsEnvironment,
        'expires_at': DateTime.now()
            .add(const Duration(days: 7))
            .millisecondsSinceEpoch,
      };
    } on Object {
      AppLog.d('topup_push_unavailable');
    }
  }

  void _startTopupUpdates() {
    _topupUpdates.start();
    unawaited(_refreshTopupNotify());
    try {
      for (final stream in [
        widget.appPushService.foregroundMessages,
        widget.appPushService.openedMessages,
      ]) {
        _topupPushSubs.add(
          stream.listen((data) => unawaited(_receiveTopupPush(data))),
        );
      }
      unawaited(
        widget.appPushService
            .initialMessage(consume: false)
            .then((data) async {
              if (data != null) await _receiveTopupPush(data);
            })
            .catchError((Object _) {
              AppLog.d('topup_initial_push_unavailable');
            }),
      );
    } on Object {
      AppLog.d('topup_push_unavailable');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_closing) unawaited(_topupUpdates.resume());
    });
  }

  /// 身份生命周期独立于聊天；只在账户变化或首次缺绑定时做公开同步。 / Identity lifecycle is independent of chat; public synchronization is only done when the account changes or the binding is missing for the first time.
  void _requestIdentitySync() {
    if (_closing || widget.identityService == null) return;
    _identityRequested = true;
    if (_identitySync != null) return;
    _identitySync = _synchronizeIdentity().whenComplete(() {
      _identitySync = null;
      if (_identityRequested && !_closing) _requestIdentitySync();
    });
  }

  Future<void> _synchronizeIdentity() async {
    while (_identityRequested && !_closing) {
      _identityRequested = false;
      try {
        final account =
            (await widget.sdk.getWalletState().result).defaultAccount;
        if (_closing) return;
        if (account == null) {
          _identityAccount = null;
          _identityRetry = true;
          widget.currentUserContext.invalidate();
          continue;
        }
        final changed = _identityAccount != account.accountId;
        if (changed) widget.currentUserContext.invalidate();
        await widget.currentUserContext.resolve();
        if (!changed && !_identityRetry) continue;
        _identityAccount = account.accountId;
        final state = await widget.identityService!.refreshState();
        _identityRetry =
            state.status == MyIdStatus.queryFailed ||
            state.status == MyIdStatus.unknown;
      } on Object {
        _identityRetry = true;
        AppLog.d('identity_sync_unavailable');
      }
    }
  }

  Future<void> _startChain() async {
    try {
      await widget.startChain?.call();
      if (!_closing) {
        // 身份同步不等待交易历史恢复；仍使用同一SDK和当前默认账户。 / Identity synchronization does not wait for the transaction history to be restored; the same SDK and the current default account are still used.
        _requestIdentitySync();
        await widget.transactionHistory.start();
        await _chainData.start();
      }
    } on Object {
      // 原生安全诊断归SDK；App不记录可能含业务数据的异常原文。 / Native security diagnosis belongs to SDK; the App does not record the abnormal original text that may contain business data.
      AppLog.d('[CitizenSDK] chain_start_failed');
    }
  }

  Future<void> _stopSdk() async {
    _closing = true;
    _topupWallet.close();
    // 先停止接收；充值本地恢复不得成为SDK停止/checkpoint的前置门闩。 / Stop receiving first; recharge local recovery must not become the front lat of SDK stop/checkpoint.
    final topupClose = _topupUpdates.close().catchError((Object _) {
      AppLog.d('topup_close_unavailable');
    });
    for (final sub in _topupPushSubs) {
      unawaited(
        sub.cancel().catchError((Object _) {
          AppLog.d('topup_push_close_unavailable');
        }),
      );
    }
    try {
      await _identityEvents?.cancel();
    } on Object {
      // 身份监听撤销失败也必须继续原SDK的有序关闭。 / If the identity monitoring cancellation fails, the original SDK must continue to be closed in an orderly manner.
      AppLog.d('identity_listener_close_failed');
    }
    _chainData.removeListener(_onChainData);
    try {
      await _chainData.close();
    } on Object {
      AppLog.d('chain_data_close_unavailable');
    }
    await _chainStartup;
    await _identitySync;
    try {
      await _closeCitizenSdk(
        widget.sdk,
        widget.transactionHistory,
        stop: widget.stopSdk,
        close: widget.closeSdk,
        lifecycle: widget.sdkLifecycle,
      );
    } finally {
      await topupClose;
    }
  }

  late final _registrationCoordinator =
      widget.registrationCoordinator ?? RegistrationCoordinator();
  Locale? _walletPromptLocale;

  void _onLanguageChanged() {
    if (!mounted || _closing) return;
    setState(() {});
    final locale = AppLanguage.instance.effectiveLocale;
    if (_walletPromptLocale == locale) return;
    _walletPromptLocale = locale;
    unawaited(
      BiometricAuthText.setWalletPrompt(widget.sdk, locale).catchError((
        Object error,
      ) {
        if (_walletPromptLocale == locale) _walletPromptLocale = null;
        debugPrint('wallet_prompt_localization: ${error.runtimeType}');
      }),
    );
  }

  @override
  void initState() {
    super.initState();
    _walletPromptLocale = AppLanguage.instance.effectiveLocale;
    AppLanguage.instance.addListener(_onLanguageChanged);
    _chainData.addListener(_onChainData);
    _startTopupUpdates();
    WidgetsBinding.instance.addObserver(this);
    widget.squareSessionProvider.installMlsAuthentication(
      readLocalIdentity: () =>
          (widget.chatRuntimeFactory)().readLocalMlsIdentity(),
      createProof: (request) =>
          (widget.chatRuntimeFactory)().createMlsAuthenticationProof(request),
    );
    _identityEvents = widget.sdk.events.listen((event) {
      if (event is CitizenSdkWalletChanged ||
          ((event is CitizenSdkFinalizedBlockChanged ||
                  event is CitizenSdkCapabilitiesChanged) &&
              _identityRetry)) {
        _requestIdentitySync();
      }
    });
    _chainStartup = _startChain();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 系统授权造成的短暂 inactive 不终止同步；真正退后台才使迟到读取失效。 / The short-term inactive caused by system authorization does not terminate the synchronization; the real exit to the background will invalidate the late reading.
    if (state == AppLifecycleState.resumed) {
      _chainData.setForeground(true);
      unawaited(_refreshTopupNotify());
      unawaited(_topupUpdates.resume());
      widget.transactionHistory.setForeground(true);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _chainData.setForeground(false);
      widget.transactionHistory.setForeground(false);
    }
  }

  @override
  void dispose() {
    AppLanguage.instance.removeListener(_onLanguageChanged);
    WidgetsBinding.instance.removeObserver(this);
    widget.squareSessionProvider.closeAuthentication();
    _registrationCoordinator.api.close();
    unawaited(widget.closeChatRuntime());
    widget.accountSecurity.dispose();
    unawaited(_stopSdk());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<WalletNavigation>.value(value: walletNavigation),
        Provider<GovernanceNavigation>.value(value: governanceNavigation),
        Provider.value(value: personalNavigation),
        Provider<TransactionNavigation>.value(value: transactionNavigation),
        Provider<UserNavigation>.value(
          value: UserNavigation(
            openDirectChat: openDirectChat,
            clearPublishedPosts: const SquarePostStore().deleteAllByCid,
            profileContent: SquareProfileContent.new,
            onChatBindingChanged: (binding) =>
                widget.chatRuntimeFactory().convergeFinalizedBinding(
                  chat.ChatBinding.fromIdentity(binding),
                ),
            clearChatHistory: ({required userId, required accountId}) => widget
                .chatRuntimeFactory()
                .clearAllForUserId(userId: userId, accountId: accountId),
            openTransfer: (context, {required cidNumber}) async {
              await Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      OnchainPaymentPage(initialRecipientCid: cidNumber),
                ),
              );
            },
          ),
        ),
        Provider<ScanDispatch>.value(value: const AppScanDispatch()),
        Provider<RegistrationCoordinator>.value(
          value: _registrationCoordinator,
        ),
        Provider<CitizenSdk>.value(value: widget.sdk),
        Provider<CitizenNetwork>.value(value: widget.sdk.network!),
        ChangeNotifierProvider<ChainDataService>.value(value: _chainData),
        if (widget.identityService != null)
          Provider<MyIdService>.value(value: widget.identityService!),
        Provider<AccountSecurityService>.value(value: widget.accountSecurity),
        Provider<CurrentUserContext>.value(value: widget.currentUserContext),
        Provider<FinalizedIdentityResolver>.value(
          value: widget.finalizedIdentityResolver,
        ),
        Provider<CidBusinessGate>.value(value: widget.cidBusinessGate),
        Provider<SquareSessionProvider>.value(
          value: widget.squareSessionProvider,
        ),
        Provider<SquareApiClient>.value(value: widget.squareApiClient),
        Provider<SquareContentClient>.value(value: widget.squareApiClient),
        Provider<UserContactService>(
          create: (_) => UserContactService(
            accountSecurity: widget.accountSecurity,
            currentUserContext: widget.currentUserContext,
            sessionProvider: widget.squareSessionProvider,
            apiClient: widget.squareApiClient,
          ),
          dispose: (_, service) => service.dispose(),
        ),
        Provider<AppPushService>.value(value: widget.appPushService),
        Provider<TopupUpdates>.value(value: _topupUpdates),
        ChangeNotifierProvider<TopupWalletSession>.value(value: _topupWallet),
        Provider<WalletTransactionHistoryService>.value(
          value: widget.transactionHistory,
        ),
        Provider<chat.ChatRuntime>(create: (_) => widget.chatRuntimeFactory()),
      ],
      child: MaterialApp(
        locale: AppLanguage.instance.effectiveLocale,
        supportedLocales: Language.supportedLocales,
        localizationsDelegates: Language.delegates,
        navigatorKey: appNavigatorKey,
        navigatorObservers: [chainBalanceRoutes],
        title: '公民',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        // 只根据完整逻辑视口注入动态 UI 主题；不覆盖 MediaQuery。 / Only inject dynamic UI themes according to the complete logical viewport; do not cover MediaQuery.
        builder: (context, child) => Theme(
          data: AppTheme.lightThemeFor(context),
          child: _LaunchFade(
            child: Stack(
              fit: StackFit.expand,
              children: [
                child!,
                Positioned(
                  left: 0,
                  bottom: 0,
                  width: 1,
                  height: 1,
                  child: ListenableBuilder(
                    listenable: _topupWallet,
                    builder: (context, _) => _topupWallet.started
                        ? ExcludeSemantics(
                            child: IgnorePointer(
                              child: TopupWebviewPage(session: _topupWallet),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
        home: const _AppLockGate(),
      ),
    );
  }
}

/// 在原生启动页交接后，仅在本次 App 启动期间淡出一次。 / After the handover of the native launch page, it will only fade out once during the start of this App.
class _LaunchFade extends StatefulWidget {
  const _LaunchFade({required this.child});

  final Widget child;

  @override
  State<_LaunchFade> createState() => _LaunchFadeState();
}

class _LaunchFadeState extends State<_LaunchFade> {
  bool _scheduled = false;
  bool _fading = false;
  bool _finished = false;
  bool _firstFrameDeferred = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final binding = WidgetsBinding.instance;
    if (!_scheduled &&
        !_firstFrameDeferred &&
        !binding.firstFrameRasterized &&
        Theme.of(context).platform == TargetPlatform.android) {
      // Android 的首帧必须包含已解码的 Logo，再把系统启动层交给 Flutter。 / The first frame of Android must contain the decoded Logo, and then hand over the system startup layer to Flutter.
      binding.deferFirstFrame();
      _firstFrameDeferred = true;
    }
  }

  bool _releaseFirstFrame() {
    if (!_firstFrameDeferred) return false;
    _firstFrameDeferred = false;
    WidgetsBinding.instance.allowFirstFrame();
    return true;
  }

  @override
  void dispose() {
    _releaseFirstFrame();
    super.dispose();
  }

  Future<void> _fadeAfterAndroidHandoff() async {
    try {
      await const MethodChannel(
        'citizenapp/launch',
      ).invokeMethod<void>('awaitHandoff');
    } on MissingPluginException {
      // 没有 Android 宿主时继续正常完成淡出。 / Continue to complete the fade-out normally when there is no Android host.
    } on PlatformException {
      // 交接通道不可用时，首帧已释放，启动层仍须退出。 / When the handover channel is not available, the first frame has been released, and the startup layer still needs to be exited.
    }
    if (!mounted) return;
    setState(() => _fading = true);
  }

  void _afterFrame({required bool hasLogo}) {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_releaseFirstFrame() && hasLogo) {
        unawaited(_fadeAfterAndroidHandoff());
        return;
      }
      setState(() {
        _fading = hasLogo;
        _finished = !hasLogo;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    final dark =
        android && MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    const size = 288.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 保留页面状态和初始化流程，淡出完成后才绘制并允许交互。 / Keep the page status and initialization process, and draw and allow interaction after the fade-out is completed.
        Offstage(
          offstage: !_finished,
          child: ExcludeFocus(excluding: !_finished, child: widget.child),
        ),
        if (!_finished)
          ColoredBox(
            color: dark ? Colors.black : Colors.white,
            child: Center(
              child: AnimatedOpacity(
                opacity: _fading ? 0 : 1,
                duration: const Duration(milliseconds: 800),
                onEnd: () => setState(() => _finished = true),
                child: Image.asset(
                  'packages/citizen_assets/logo/launch480.png',
                  width: size,
                  height: size,
                  frameBuilder: (_, child, frame, synchronous) {
                    if (synchronous || frame != null) {
                      _afterFrame(hasLogo: true);
                    }
                    return child;
                  },
                  errorBuilder: (_, _, _) {
                    _afterFrame(hasLogo: false);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 按 CitizenSDK 的 checkpoint 合同先停止唯一轻节点，再释放 session。 / Press the checkpoint contract of CitizenSDK to stop the only light node first, and then release the session.
///
/// App 生命周期回调不能等待 Future，因此调用方使用 [unawaited]； / The App lifecycle callback cannot wait for Future, so the caller uses [unawaited];
/// 本函数内仍保证 stop 与 close 顺序，不用 close 绕过节点持久化。 / The order of stop and close is still guaranteed in this function, and there is no need to bypass the node persistence.
Future<void> _closeCitizenSdk(
  CitizenSdk sdk,
  WalletTransactionHistoryService transactionHistory, {
  Future<void> Function()? stop,
  Future<void> Function()? close,
  CitizenSdkLifecycle Function()? lifecycle,
}) async {
  try {
    await transactionHistory.stop();
  } on Object catch (error, stackTrace) {
    // 业务监听停止失败不能跳过轻节点的checkpoint与关闭；分别保留真实失败记录。 / If the business monitoring stop fails, you can't skip the checkpoint and shutdown of the light node; keep the real failure record respectively.
    AppLog.d('[CitizenSDK] 交易监听停止失败: $error\n$stackTrace');
  }
  try {
    if ((lifecycle?.call() ?? sdk.lifecycle) == CitizenSdkLifecycle.running) {
      await (stop ?? sdk.stop)();
    }
  } on Object catch (error, stackTrace) {
    AppLog.d('[CitizenSDK] 轻节点停止失败: $error\n$stackTrace');
    return;
  }
  try {
    await (close ?? sdk.close)();
  } on Object catch (error, stackTrace) {
    AppLog.d('[CitizenSDK] session 关闭失败: $error\n$stackTrace');
  }
}

/// 应用锁入口：先检查 PIN 锁 → 再检查设备锁 → 进入主界面。 / Application lock entrance: check the PIN lock first → then check the device lock → enter the main interface.
class _AppLockGate extends StatefulWidget {
  const _AppLockGate();

  @override
  State<_AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<_AppLockGate>
    with WidgetsBindingObserver {
  final LocalAuthentication _localAuth = LocalAuthentication();
  bool _authenticated = false;
  bool _checking = true;
  bool _showDeviceLock = false;

  /// 后台超过此时长后回到前台需重新验证。 / After this time in the background, it needs to be re-verified when returning to the front desk.
  static const Duration _sessionTimeout = Duration(minutes: 5);
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 短命 Chat 明文附件 purge 点之一：启动即清上次会话残留。 / One of the purge points of the short-lived Chat clear text attachment: clear the last session residue as soon as it starts.
    // 崩溃/强杀会跳过退后台那次清理，没有这道兜底明文就会跨会话留在盘上。 / A crash or force quit skips cleanup on backgrounding; without this safeguard, plaintext would remain on disk across sessions.
    unawaited(_recoverChatArtifactsAndPurge());
    _checkLock();
  }

  /// 普通 Chat artifact 在首帧后整理，不能参与全局数据擦除启动门禁。 / Ordinary Chat artifact is sorted out after the first frame and cannot participate in global data erasure to start access control.
  Future<void> _recoverChatArtifactsAndPurge() async {
    try {
      await chat.ChatRuntime.recoverStartupArtifacts();
    } catch (error) {
      debugPrint('chat_startup_artifacts:recovery_failed:${error.runtimeType}');
    }
    await _purgePlainAttachments();
  }

  /// 清空解密出来的短命 Chat 附件。失败静默，不阻断 App 启动/切换。 / Empty the decrypted short-lived Chat attachment. Failure is silent and does not block the App startup/switching.
  Future<void> _purgePlainAttachments() async {
    try {
      await chat.ChatRuntime.purgePlainAttachmentsWithoutAccount();
    } catch (_) {
      // 忽略：下次启动/切后台会再清一次。 / Ignore: The next time you start/cut the background, it will be cleared again.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
      // purge 点之二:退到后台即清明文，把明文窗口压到一次前台会话内。 / The second point of purge: go back to the background to clear the text, and press the plain text window into a front-end session.
      unawaited(_purgePlainAttachments());
    } else if (state == AppLifecycleState.resumed && _authenticated) {
      final paused = _pausedAt;
      if (paused != null &&
          DateTime.now().difference(paused) > _sessionTimeout) {
        AppLog.d('[AppLock] 后台超过 ${_sessionTimeout.inMinutes} 分钟,重锁入口');
        // 超时只重新锁定 App 入口（PIN/设备锁），不清会话签名密钥： / Timeout only re-pinned App entrance (PIN/device lock), unclear session signature key:
        // App 锁已拦住入口，会话密钥留到进程结束，避免每次重进都为发广场 / The App lock has blocked the entrance, and the session key is left until the end of the process, so as to avoid sending the square every time you re-enter.
        // 动态等低敏感操作重复生物识别。转账/投票/切换身份仍每次强制认证。 / Dynamic and other low-sensitivity operations repeat biometric identification. Transfer/voting/switching identity is still mandatory authentication every time.
        setState(() {
          _authenticated = false;
          _checking = true;
          _showDeviceLock = false;
        });
        _checkLock();
      }
      _pausedAt = null;
    }
  }

  Future<void> _checkLock() async {
    // 1. 检查 PIN 锁 / 1. Check the PIN lock
    final pinSet = await AppLockService.isPinSet();
    if (pinSet) {
      if (!mounted) return;
      setState(() => _checking = false);
      _showPinVerify();
      return;
    }

    // 2. 检查系统保护记录中的设备锁设置 / 2. Check the device lock settings in the system protection record
    final deviceLockStr = await SystemProtectedRecordStore.lock.read(
      'device_lock_enabled',
    );
    final deviceLockEnabled = deviceLockStr == 'true';
    if (deviceLockEnabled) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _showDeviceLock = true;
      });
      _authenticateDevice();
      return;
    }

    // 3. 无锁，直接进入 / 3. No lock, enter directly
    if (!mounted) return;
    setState(() {
      _authenticated = true;
      _checking = false;
    });
  }

  Future<void> _showPinVerify() async {
    if (!mounted) return;
    // 诊断:定位"签名后多弹一次输入框"到底是谁 —— 若是本页,日志会给出时点。 / Diagnosis: Who is the "pop-up input box after signing" - if it is this page, the log will give the time point.
    AppLog.d('[AppLock] 弹出 PIN 验证输入框');
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => const PinInputPage(mode: PinInputMode.verify),
      ),
    );
    if (!mounted) return;
    if (result == true) {
      setState(() => _authenticated = true);
    }
  }

  Future<void> _authenticateDevice() async {
    AppLog.d('[AppLock] 弹出设备锁验证');
    try {
      final success = await _localAuth.authenticate(
        localizedReason: Language.of(context).authenticateToOpen,
        authMessages: BiometricAuthText.messages(context),
        biometricOnly: false,
        persistAcrossBackgrounding: true,
        sensitiveTransaction: true,
      );
      if (!mounted) return;
      if (success) {
        setState(() => _authenticated = true);
      }
    } catch (_) {
      // 认证失败，保持锁定状态 / Authentication failed, keep the pinned status
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return Scaffold(
        body: Center(
          child: SizedBox(
            width: AppLayout.scaled(context, 24),
            height: AppLayout.scaled(context, 24),
            child: const CircularProgressIndicator(
              strokeWidth: 2.5,
              color: AppTheme.primary,
            ),
          ),
        ),
      );
    }

    if (_authenticated) {
      // 账户门禁排在最后一环：任一热／冷账户均放行，目录为空才进入SDK唯一初始化页。 / Account access control is in the last ring: any hot/cold account is released, and the directory is empty to enter the only initialization page of the SDK.
      return const AppPermissionGate(child: WalletGate(child: HomeTabGate()));
    }

    if (_showDeviceLock) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: AppLayout.scaled(context, 80),
                height: AppLayout.scaled(context, 80),
                decoration: BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(20),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.primary.withAlpha(50),
                      blurRadius: AppLayout.scaled(context, 24),
                      offset: Offset(0, AppLayout.scaled(context, 8)),
                    ),
                  ],
                ),
                child: Icon(
                  Icons.lock_outline,
                  color: Colors.white,
                  size: AppLayout.scaled(context, 36),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 32)),
              Text(
                Language.of(context).appLocked,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 22),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                  letterSpacing: 1,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 8)),
              Text(
                Language.of(context).authenticateToContinue,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  color: AppTheme.textSecondary,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 40)),
              SizedBox(
                width: AppLayout.scaled(context, 200),
                child: FilledButton.icon(
                  onPressed: _authenticateDevice,
                  icon: Icon(
                    Icons.fingerprint,
                    size: AppLayout.scaled(context, 22),
                  ),
                  label: Text(Language.of(context).verifyIdentity),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // PIN 锁模式下，PinInputPage 已通过 Navigator 展示 / In PIN lock mode, PinInputPage has been displayed through Navigator
    return Scaffold(
      body: Center(
        child: Container(
          width: AppLayout.scaled(context, 64),
          height: AppLayout.scaled(context, 64),
          decoration: BoxDecoration(
            gradient: AppTheme.primaryGradient,
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(16)),
          ),
          child: Icon(
            Icons.how_to_vote_outlined,
            color: Colors.white,
            size: AppLayout.scaled(context, 30),
          ),
        ),
      ),
    );
  }
}

/// AppShell 构造前读取用户首页偏好，避免先创建广场再异步跳到聊天。 / Read the user's homepage preferences before the AppShell is constructed to avoid creating the square first and then jumping to the chat asynchronously.
class HomeTabGate extends StatefulWidget {
  const HomeTabGate({super.key, this.preferenceReader, this.shellBuilder});

  /// 测试只替换 UserIsar 读取。 / The test only replaces UserIsar reading.
  @visibleForTesting
  final Future<bool> Function()? preferenceReader;

  /// 测试只观察解析后的唯一初始索引，不构造真实五个业务 Tab。 / The test only observes the only initial index after parsing, and does not construct the real five business Tabs.
  @visibleForTesting
  final Widget Function(int initialTabIndex)? shellBuilder;

  @override
  State<HomeTabGate> createState() => _HomeTabGateState();
}

class _HomeTabGateState extends State<HomeTabGate> {
  static const Duration _readTimeout = Duration(seconds: 5);
  int? _initialTabIndex;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _initialTabIndex = null;
      _error = null;
    });
    try {
      final openChat =
          await (widget.preferenceReader ??
                  UserIsar.instance.readOpenChatOnLaunch)()
              .timeout(_readTimeout);
      if (!mounted || generation != _generation) return;
      setState(() => _initialTabIndex = openChat ? 2 : 0);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = '首页设置读取失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, key: const ValueKey('home-tab-gate-error')),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('home-tab-gate-retry'),
                onPressed: _load,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
      );
    }
    final initialTabIndex = _initialTabIndex;
    if (initialTabIndex == null) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: AppTheme.primary,
          ),
        ),
      );
    }
    return widget.shellBuilder?.call(initialTabIndex) ??
        AppShell(initialTabIndex: initialTabIndex);
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    this.initialTabIndex = 0,
    this.chatRuntimeFactory,
    this.tabBuilder,
    this.openedPushData,
    this.initialPushDataLoader,
  }) : assert(initialTabIndex == 0 || initialTabIndex == 2);

  /// 只允许广场(0)或聊天(2)作为普通启动首页。 / Only Square (0) or Chat (2) is allowed as the normal launch homepage.
  final int initialTabIndex;

  /// 测试只注入聊天入口计数；生产读取普通认证与聊天共用的惰性实例。 / The test only injects the chat entrance count; the production reads the lazy instances shared by general authentication and chat.
  @visibleForTesting
  final chat.ChatRuntime Function()? chatRuntimeFactory;

  /// 测试只替换五个主页面，避免为了验证壳层懒加载而启动真实链、网络或数据库。 / The test only replaces five main pages to avoid starting the real chain, network or database to verify the lazy loading of the shell layer.
  @visibleForTesting
  final Widget Function(int tabIndex, chat.ChatRuntime? chatRuntime)?
  tabBuilder;

  /// 测试只注入 App 级“点击推送打开”数据；生产直接监听 Firebase。 / The test only injects App-level "click push to open" data; the production directly listens to Firebase.
  @visibleForTesting
  final Stream<Map<String, dynamic>>? openedPushData;

  /// 测试只注入冷启动推送；生产读取 Firebase 唯一 initial message。 / The test only injects cold start push; the production reads the unique initial message of Firebase.
  @visibleForTesting
  final Future<Map<String, dynamic>?> Function()? initialPushDataLoader;

  /// 主 Tab 的系统栏样式由壳层单源控制，避免保活页面留下上一页的明暗状态。 / The system bar style of the main Tab is controlled by a single source of the shell layer to avoid the bright and dark state of the previous page.
  ///
  /// 「我的」顶部是照片，使用浅色图标；其余四个主 Tab 都是浅色背景，必须使用深色 / At the top of "My" is a photo with a light icon; the other four main Tabs are all light backgrounds and must be dark.
  /// 图标。子路由的 AppBar 仍可用更靠前的 AnnotatedRegion 覆盖本样式。 / Icon. The AppBar of the sub-route can still override this style with the more advanced AnnotatedRegion.
  static SystemUiOverlayStyle systemUiOverlayStyleForTab(int tabIndex) {
    final statusStyle = tabIndex == 4
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    return statusStyle.copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: AppTheme.surfaceCard,
      systemNavigationBarIconBrightness: Brightness.dark,
    );
  }

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  AccountSecurityService? _preparationSecurity;
  bool _preparationAttached = false;
  final AppUpdateController _updateController = AppUpdateController.instance;
  late final ValueNotifier<int> _selectedTab;
  chat.ChatRuntime? _chatRuntime;
  late int _currentIndex;
  int _pendingVoteCount = 0;
  int _squareNotifyCount = 0;
  bool _isRooted = false;
  StreamSubscription<Map<String, dynamic>>? _pushOpenSub;
  StreamSubscription<AppPushToken>? _pushTokenSub;
  StreamSubscription<bool>? _contactNetworkSub;

  /// 首次打开聊天Tab才接入聊天生命周期；普通认证可先离线使用同一MLS身份。 / Open the chat Tab for the first time to access the chat lifecycle; ordinary authentication can first use the same MLS identity offline.
  /// 读取实例不启动聊天权益请求、邮箱、WebSocket或附件生命周期。 / The reading instance does not start the chat request, mailbox, WebSocket or attachment lifecycle.
  chat.ChatRuntime get _chatRuntimeForTab => _chatRuntime ??=
      (widget.chatRuntimeFactory ?? () => context.read<chat.ChatRuntime>())();

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialTabIndex;
    _selectedTab = ValueNotifier<int>(_currentIndex);
    Notifications.instance.addListener(_onSquareNotificationState);
    _squareNotifyCount = Notifications.instance.unread;
    _updateController.addListener(_handleUpdateStateChanged);
    _checkRootStatus();
    // 启动后异步检查 Release 更新，只更新设置页状态，不阻塞主界面进入。 / After startup, check the Release update asynchronously, only update the status of the setting page, and do not block the main interface to enter.
    _updateController.check();
    // 点击推送属于 App 导航，不得为此提前构造 ChatRuntime。聊天推送只表示邮箱变化； / Click push belongs to App navigation, and ChatRuntime should not be constructed in advance for this purpose. Chat push only indicates the change of mailbox;
    // 广场推送仍直接切广场 Tab。 / The square push still directly cuts the square Tab.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_startPushOpenRouting());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_preparationAttached) return;
    _preparationAttached = true;
    final api = context.read<SquareApiClient?>(),
        sessions = context.read<SquareSessionProvider?>(),
        user = context.read<CurrentUserContext?>();
    if (api != null && sessions != null && user != null) {
      Notifications.instance.configure(
        api: api,
        sessions: sessions,
        user: user,
        push: context.read<AppPushService?>(),
      );
    }
    _contactNetworkSub = context
        .read<AppPushService?>()
        ?.networkAvailability
        .listen((available) {
          if (available && mounted) {
            _syncContacts();
          }
        });
    _preparationSecurity = context.read<AccountSecurityService?>();
    _preparationSecurity?.revision.addListener(_onPreparationIdentityChanged);
    WidgetsBinding.instance.addObserver(this);
    _schedulePreparation();
  }

  void _syncContacts() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    final contacts = context.read<UserContactService?>();
    if (contacts == null) return;
    unawaited(
      contacts.sync().then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  void _onPreparationIdentityChanged() {
    Notifications.instance.invalidate();
    context.read<UserContactService?>()?.invalidate();
    _schedulePreparation();
  }

  void _schedulePreparation() {
    // 首帧和账户变更后异步消费唯一准备任务，不阻塞钱包、交易及链页面。 / The first frame and the only preparation task for asynchronous consumption after account changes do not block wallets, transactions and chain pages.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(context.read<SquareSessionProvider?>()?.resolveSession());
        unawaited(Notifications.instance.calibrate());
        _syncContacts();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Notifications.instance.setForeground(state == AppLifecycleState.resumed);
    context.read<UserContactService?>()?.setForeground(
      state == AppLifecycleState.resumed,
    );
    if (state == AppLifecycleState.resumed) {
      _schedulePreparation();
      unawaited(Notifications.instance.calibrate(force: true));
    }
  }

  Future<void> _startPushOpenRouting() async {
    try {
      final injectedOpened = widget.openedPushData;
      if (injectedOpened != null) {
        _pushOpenSub = injectedOpened.listen(
          (data) => unawaited(_handleOpenedPushData(data)),
        );
        final initial = await widget.initialPushDataLoader?.call();
        if (initial != null) await _handleOpenedPushData(initial);
        return;
      }

      final appPush = context.read<AppPushService>();
      final endpoint = await appPush.initialize();
      await _registerCitizenServePush(endpoint);
      if (!mounted) return;
      _pushOpenSub = appPush.openedMessages.listen(
        (data) => unawaited(_handleOpenedPushData(data)),
      );
      _pushTokenSub = appPush.tokenChanges.listen(
        (token) => unawaited(_registerCitizenServePush(token)),
      );
      final initial = await appPush.initialMessage();
      if (initial != null) await _handleOpenedPushData(initial);
    } catch (error, stackTrace) {
      AppLog.d('[AppPush] 打开路由初始化失败: $error\n$stackTrace');
    }
  }

  Future<void> _handleOpenedPushData(Map<String, dynamic> data) async {
    if (!mounted) return;
    final Map<String, dynamic> payload;
    try {
      final raw = data['citizen'] ?? data;
      if (raw is String && utf8.encode(raw).length > 4096) return;
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is! Map) return;
      payload = decoded.cast<String, dynamic>();
    } on Object {
      return;
    }
    // 充值结果独立于广场CID认证，先验真并更新原行，不导航至广场。 / The recharge result is independent of the CID authentication of the square. It is verified in advance and the original line is updated, and it is not navigated to the square.
    if (payload['kind'] == 'topup_result') return;
    await Notifications.instance.receive(data);
    if (!mounted) return;
    if (payload['post_id'] is String &&
        ['square_post', 'notification_state'].contains(payload['kind'])) {
      _openSquareTab();
      await openSquareNotification(
        context,
        postId: payload['post_id'] as String,
        commentId: payload['comment_id'] is String
            ? payload['comment_id'] as String
            : null,
      );
      return;
    }
    if (payload['kind'] == 'storage_cleanup') {
      _openSquareTab();
      return;
    }
    if (ChatPushService.isWakeData(data)) {
      try {
        await _chatRuntimeForTab.handleWake();
      } catch (_) {
        // 点击通知时若会话或网络尚未恢复，持久保存一次邮箱变化提示。 / If the session or network has not been restored when clicking the notification, persistently save the mailbox change prompt.
        await ChatPushService.storeWake();
      }
    }
  }

  Future<void> _registerCitizenServePush(AppPushToken endpoint) async {
    context.read<TopupUpdates?>()?.notify = {
      'push_provider': endpoint.provider,
      'push_token': endpoint.token,
      'apns_env': endpoint.apnsEnvironment,
      'expires_at': DateTime.now()
          .add(const Duration(days: 7))
          .millisecondsSinceEpoch,
    };
    try {
      final sessionProvider = context.read<SquareSessionProvider>();
      final client = context.read<SquareApiClient>();
      final session = await sessionProvider.ensureSession();
      if (session == null) return;
      await client.registerPushEndpoint(session: session, endpoint: endpoint);
    } catch (error, stackTrace) {
      // 普通通知是软功能；登记失败不得阻断主界面、聊天或广场读取，Token刷新会再次尝试。 / Ordinary notification is a soft function; registration failure must not block the main interface, chat or square reading, and Token refresh will try again.
      AppLog.d('[AppPush] CitizenServe端点登记失败: $error\n$stackTrace');
    }
  }

  void _openSquareTab() {
    if (!mounted || _currentIndex == 0) return;
    _selectedTab.value = 0;
    setState(() => _currentIndex = 0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _preparationSecurity?.revision.removeListener(
      _onPreparationIdentityChanged,
    );
    Notifications.instance.stop();
    unawaited(_contactNetworkSub?.cancel());
    _updateController.removeListener(_handleUpdateStateChanged);
    unawaited(_pushOpenSub?.cancel());
    unawaited(_pushTokenSub?.cancel());
    Notifications.instance.removeListener(_onSquareNotificationState);
    _selectedTab.dispose();
    super.dispose();
  }

  void _onSquareNotificationState() {
    if (mounted && _squareNotifyCount != Notifications.instance.unread) {
      setState(() => _squareNotifyCount = Notifications.instance.unread);
    }
  }

  void _handleUpdateStateChanged() {
    if (!mounted) return;
    // 我的页懒建缓存失效以刷新「设置有更新」红点。 / My page lazy cache fails to refresh the red dot of "settings are updated".
    _tabCache[4] = null;
    setState(() {});
  }

  Future<void> _checkRootStatus() async {
    final rooted = await ScreenshotGuard.isDeviceRooted();
    if (!mounted) return;
    setState(() => _isRooted = rooted);
  }

  late final Widget _citizenPage = CitizenTabPage(
    onPendingVoteCountChanged: (count) {
      if (mounted && count != _pendingVoteCount) {
        setState(() => _pendingVoteCount = count);
      }
    },
  );

  /// 广场落地页（index 0）：发帖通知红点数经回调上抛到底部 tab；selectedTab / Square landing page (index 0): Post notification red points are thrown to the bottom tab after callback; selectedTab
  /// 广播让广场在被切回时清广场红点（进广场清广场、关注红点另在关注子 tab 清）。 / The broadcast allows the square to clear the red dot when it is cut back (enter the square to clear the square, pay attention to the red dot and follow the sub-tab).
  late final Widget _squarePage = SquareTab(
    selectedTab: _selectedTab,
    tabIndex: 0,
    onSquareUnreadChanged: (count) {
      if (mounted && count != _squareNotifyCount) {
        setState(() => _squareNotifyCount = count);
      }
    },
  );

  /// 顶层 tab 懒建缓存：仅访问过的 index 建真页并由 IndexedStack 保活，未访问 / Top-level tab lazy cache: only accessed index real page and maintained by IndexedStack, not accessed
  /// 的用占位，避免「打开即全建」把 42k 行政区同步 / Chat runtime / 广场拉流等 / Use the position to avoid "open and build" to synchronize the 42k administrative district / Chat runtime / square pull flow, etc.
  /// 全拖到启动。UserIsar 选定的广场(0)或聊天(2)首页只建其一，其余点到才建。 / Drag all to start. Only one of the selected squares (0) or chat (2) of UserIsar will be built on the home page, and the rest will be built until the point.
  static const int _tabCount = 5;
  final List<Widget?> _tabCache = List<Widget?>.filled(_tabCount, null);

  Widget _buildTab(int index) {
    final injected = widget.tabBuilder;
    if (injected != null) {
      return injected(index, index == 2 ? _chatRuntimeForTab : null);
    }
    switch (index) {
      case 0:
        return _squarePage;
      case 1:
        return _citizenPage;
      case 2:
        return ChatTab(
          runtime: _chatRuntimeForTab,
          selectedTab: _selectedTab,
          tabIndex: 2,
        );
      case 3:
        return const TransactionTabPage();
      case 4:
        return MyTab(showSettingsUpdateDot: _updateController.state.hasUpdate);
      default:
        return const SizedBox.shrink();
    }
  }

  /// 当前页按需建入缓存并保活，未访问的页用占位，避免启动即全建。 / The current page is built into the cache and kept alive on demand, and the unvisited page is occupied to avoid starting and building it all.
  List<Widget> _lazyPages() {
    _tabCache[_currentIndex] ??= _buildTab(_currentIndex);
    return List<Widget>.generate(
      _tabCount,
      (i) => ChainBalanceVisibility(
        active: i == _currentIndex,
        child: _tabCache[i] ?? const SizedBox.shrink(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scaffold = Scaffold(
      body: Column(
        children: [
          if (_isRooted)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaled(context, 12),
                vertical: AppLayout.scaled(context, 10),
              ),
              decoration: AppTheme.bannerDecoration(AppTheme.danger),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_rounded,
                      color: AppTheme.danger,
                      size: AppLayout.scaled(context, 18),
                    ),
                    SizedBox(width: AppLayout.scaled(context, 8)),
                    Expanded(
                      child: Text(
                        Language.of(context).rootedDeviceWarning,
                        style: TextStyle(
                          color: AppTheme.danger,
                          fontSize: AppLayout.scaled(context, 13),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: IndexedStack(index: _currentIndex, children: _lazyPages()),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppTheme.surfaceCard,
          border: Border(top: BorderSide(color: AppTheme.border, width: 0.5)),
        ),
        child: NavigationBar(
          // 只补充放大后导航文字需要的高度，图标、边距和指示器保持结构令牌尺寸。 / Only supplement the height required for the enlarged navigation text, and the icon, margin and indicator maintain the size of the structural token.
          height: AppLayout.navigationBarHeight(context),
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) {
            // IndexedStack 会保活旧页面，因此必须额外广播唯一活动 Tab； / IndexedStack will keep the old page alive, so the only activity Tab must be broadcast additionally;
            // ChatTab 不能把“仍在 widget tree”误判为“当前可同步”。 / ChatTab cannot misjudge "still in widget tree" as "currently synchronized".
            _selectedTab.value = index;
            setState(() {
              _currentIndex = index;
            });
          },
          destinations: [
            NavigationDestination(
              icon: Badge(
                isLabelVisible: _squareNotifyCount > 0,
                label: Text(
                  _squareNotifyCount > 99 ? '99+' : '$_squareNotifyCount',
                  style: TextStyle(fontSize: AppLayout.scaled(context, 10)),
                ),
                child: SvgPicture.asset(
                  'packages/citizen_assets/icons/tank.svg',
                  width: AppLayout.scaled(context, 26),
                  height: AppLayout.scaled(context, 26),
                  colorFilter: const ColorFilter.mode(
                    AppTheme.textTertiary,
                    BlendMode.srcIn,
                  ),
                ),
              ),
              selectedIcon: Badge(
                isLabelVisible: _squareNotifyCount > 0,
                label: Text(
                  _squareNotifyCount > 99 ? '99+' : '$_squareNotifyCount',
                  style: TextStyle(fontSize: AppLayout.scaled(context, 10)),
                ),
                child: SvgPicture.asset(
                  'packages/citizen_assets/icons/tank.svg',
                  width: AppLayout.scaled(context, 26),
                  height: AppLayout.scaled(context, 26),
                  colorFilter: const ColorFilter.mode(
                    AppTheme.primary,
                    BlendMode.srcIn,
                  ),
                ),
              ),
              label: Language.of(context).squareTab,
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: _pendingVoteCount > 0,
                label: Text(
                  '$_pendingVoteCount',
                  style: TextStyle(fontSize: AppLayout.scaled(context, 10)),
                ),
                child: const Icon(Icons.how_to_vote_outlined),
              ),
              selectedIcon: Badge(
                isLabelVisible: _pendingVoteCount > 0,
                label: Text(
                  '$_pendingVoteCount',
                  style: TextStyle(fontSize: AppLayout.scaled(context, 10)),
                ),
                child: const Icon(Icons.how_to_vote),
              ),
              label: Language.of(context).citizenTab,
            ),
            NavigationDestination(
              icon: Icon(
                Icons.textsms_outlined,
                size: AppLayout.scaled(context, 22),
              ),
              selectedIcon: Icon(
                Icons.textsms_rounded,
                size: AppLayout.scaled(context, 22),
              ),
              label: Language.of(context).chatTab,
            ),
            NavigationDestination(
              icon: SvgPicture.asset(
                'packages/citizen_assets/icons/scale.svg',
                width: AppLayout.scaled(context, 22),
                height: AppLayout.scaled(context, 22),
                colorFilter: const ColorFilter.mode(
                  AppTheme.textTertiary,
                  BlendMode.srcIn,
                ),
              ),
              selectedIcon: SvgPicture.asset(
                'packages/citizen_assets/icons/scale.svg',
                width: AppLayout.scaled(context, 22),
                height: AppLayout.scaled(context, 22),
                colorFilter: const ColorFilter.mode(
                  AppTheme.primary,
                  BlendMode.srcIn,
                ),
              ),
              label: Language.of(context).transactionTab,
            ),
            NavigationDestination(
              icon: UpdateDotBadge(
                show: _updateController.state.hasUpdate,
                dotKey: const Key('my-tab-update-dot'),
                child: const Icon(Icons.person_outline),
              ),
              selectedIcon: UpdateDotBadge(
                show: _updateController.state.hasUpdate,
                dotKey: const Key('my-tab-selected-update-dot'),
                child: const Icon(Icons.person),
              ),
              label: Language.of(context).myTab,
            ),
          ],
        ),
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      key: const ValueKey('app-shell-system-ui-style'),
      value: AppShell.systemUiOverlayStyleForTab(_currentIndex),
      child: scaffold,
    );
  }
}

// 本产品语言偏好、保存失败处理及UI刷新绑定保持原行为；译文由language提供。
class AppLanguage extends ChangeNotifier with WidgetsBindingObserver {
  AppLanguage({List<Locale> Function()? deviceLocales})
    : _deviceLocales =
          deviceLocales ??
          (() => WidgetsBinding.instance.platformDispatcher.locales);
  static final instance = AppLanguage();
  final List<Locale> Function() _deviceLocales;
  Future<String?> Function()? _read;
  Future<void> Function(String?)? _write;
  String? _selectedTag;
  bool _observing = false, _saving = false, _initialized = false;
  int _generation = 0;
  Object? _error;
  String? get selectedTag => _selectedTag;
  bool get saving => _saving;
  bool get initialized => _initialized;
  Object? get error => _error;
  AppStrings get strings => lookupAppStrings(effectiveLocale);

  Locale get effectiveLocale {
    final selected = _selectedTag;
    if (selected != null) return Language.parseTag(selected);
    return Language.resolveDeviceLocales(_deviceLocales());
  }

  Future<void> initialize({
    required Future<String?> Function() read,
    required Future<void> Function(String?) write,
  }) async {
    _read = read;
    _write = write;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    await restore();
  }

  Future<void> restore() async {
    final generation = ++_generation;
    try {
      final value = await _read!();
      if (value != null &&
          !Language.supportedLocales.any(
            (locale) => locale.toLanguageTag() == value,
          )) {
        throw FormatException('Unsupported saved locale', value);
      }
      if (generation != _generation) return;
      _selectedTag = value;
      _error = null;
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> select(String? tag) async {
    if (_saving) return;
    if (tag != null &&
        !Language.supportedLocales.any(
          (locale) => locale.toLanguageTag() == tag,
        )) {
      throw ArgumentError.value(tag, 'tag', 'Unsupported App locale');
    }
    if (_write == null) throw StateError('Language storage is not configured');
    ++_generation;
    _saving = true;
    notifyListeners();
    try {
      await _write!(tag);
      _selectedTag = tag;
      _error = null;
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (_selectedTag == null) notifyListeners();
  }

  @override
  void dispose() {
    ++_generation;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
