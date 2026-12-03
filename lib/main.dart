// 初始化SDK、数据及应用启动入口。 / Initialize the SDK, data and application startup entrance.

import 'package:citizen_onchain/page.dart';
import 'package:citizen_widgets/balance.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/contacts/service.dart' show UserContactService;
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/web.dart';

import 'navigation.dart';

import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, CitizenTabPage;
import 'package:citizen_user/context.dart'
    show UserNavigation, CurrentUserContext, IdentityBinding;
import 'package:citizen_scanner/scan.dart';
import 'package:citizen_system/security/access.dart';
import 'package:citizen_user/membership/service.dart' show SubscriptionService;

import 'dart:convert';

import 'package:citizen_user/notifications.dart' show Notifications;

import 'dart:async';

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import 'package:chat/chat.dart' as chat;
import 'package:citizen_square/feed/page.dart';

import 'package:chat/chat.dart';
import 'package:citizenapp/security/lock.dart';
import 'package:citizenapp/security/pin.dart';
import 'package:citizen_system/security/storage.dart';
import 'package:citizen_wallet/history/service.dart'
    show WalletTransactionHistoryService;
import 'package:citizenapp/user.dart';

import 'package:citizen_user/identity/state.dart'
    show FinalizedIdentityResolver, CidBusinessGate, MyIdService, MyIdStatus;

import 'package:citizen_storage/user.dart';
import 'package:citizenapp/security/permission.dart';
import 'package:citizen_system/update/view.dart';
import 'package:citizen_user/identity/session.dart'
    show
        MlsDeviceRegistrar,
        MlsAuthentication,
        MlsAuthenticationException,
        SquareSessionProvider;

import 'package:citizen_user/api.dart' show SquareApiClient;

import 'package:citizen_system/push.dart';
import 'package:citizen_user/identity/registration.dart'
    show RegistrationCoordinator;
import 'package:citizen_scanner/sign.dart';

import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_wallet/gate.dart' show WalletGate;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';
part 'app.dart';

// 初始化唯一完整SDK会话和本机数据，处理启动清理与擦除恢复。 / Initialize the unique complete SDK session and local data, and process startup cleaning and erase recovery.

final appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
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
    SquareApiClient.resourceGate = SubscriptionService.resourceGate;
    final squareApiClient = SquareApiClient();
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
