// 展示钱包目录和账户详情，管理账户、默认账户及账户二维码。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_wallet/bank.dart' show ClearingBankDirectory;
import 'package:citizen_wallet/clearing.dart'
    show ClearingBalanceSubscription, ClearingBalances;
import 'package:citizen_system/qr.dart' show AppQrImage;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_user/user.dart' show CurrentUserContext, UserNavigation;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show FinalizedIdentityResolver, MyIdService;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_wallet/history.dart'
    show
        LocalTxRecordTile,
        LocalTxStore,
        TxAutoRefreshMixin,
        requestWalletRefresh,
        walletRefreshRequester;
import 'package:citizen_wallet/onboarding.dart'
    show
        Bip39InputField,
        ImportColdWalletPage,
        WalletPasswordField,
        validateWalletPasswordInput,
        walletLocalStoreErrorMessage;
import 'package:citizen_wallet/view.dart'
    show PaymentAccountSelection, WalletNavigation, WalletOnchainBalanceCard;
import 'package:citizen_chain/balance.dart';
import 'package:citizen_system/shimmer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 读取SDK真实目录，展示并管理钱包账户及名称、默认选择和入口。 / Read the real directory of the SDK, display and manage the wallet account and name, default selection and entrance.

/// App只保留公开目录与本次读取的归还动作；SDK私有资源仍由默认读取器持有。 / The App only retains the public directory and the return action of this reading; the SDK private resources are still held by the default reader.
typedef WalletSnapshot = ({
  CitizenWalletState state,
  Future<void> Function() release,
});

/// App钱包页面实际使用的读取和动作函数；不实现SDK接口，也不创建SDK私有资源。 / The reading and action functions actually used on the App wallet page; do not implement the SDK interface, and do not create SDK private resources.
/// 缺省字段沿用原SDK路径，资源的取得、提交和归还仍由SDK完成。 / The default field follows the original SDK path, and the acquisition, submission and return of resources are still completed by the SDK.
final class WalletActions {
  const WalletActions({
    this.snapshot,
    this.state,
    this.order,
    this.renameAccount,
    this.renameWallet,
    this.remove,
    this.repair,
    this.diagnostics,
    this.balances,
    this.syncStatus,
    this.lifecycle,
    this.reconcile,
  });
  final CitizenSdkOperation<WalletSnapshot> Function()? snapshot;
  final CitizenSdkOperation<CitizenWalletState> Function()? state;
  final Future<void> Function(
    List<String> ids,
    BigInt revision,
    bool sameDefault,
    Future<String?> Function(String request, BigInt expiresAt) prompt,
  )?
  order;
  final Future<void> Function(String accountId, String name)? renameAccount;
  final Future<void> Function(
    int walletIndex,
    BigInt revision,
    String name,
    bool diagnostic,
  )?
  renameWallet;
  final Future<CitizenWalletState> Function(
    String? accountId,
    bool wholeWallet,
    int? diagnosticIndex,
  )?
  remove;
  final Future<void> Function(int walletIndex)? repair;
  final Future<void> Function()? reconcile;
  final Future<List<CitizenSdkDiagnostic>> Function()? diagnostics;
  final CitizenBalances? balances;
  final Future<CitizenChainSyncStatus> Function()? syncStatus;
  final CitizenSdkLifecycle Function()? lifecycle;
}

class WalletTab extends StatefulWidget {
  const WalletTab({
    super.key,
    this.selectForTrade = false,
    this.actions,
    this.loadTimeout = const Duration(seconds: 5),
  });

  final Duration loadTimeout;

  final bool selectForTrade;
  final WalletActions? actions;

  @override
  State<WalletTab> createState() => _WalletTabState();
}

enum _WalletLoadState {
  initialLoading,
  success,
  initialFailure,
  refreshFailure,
}

/// 钱包列表页（单列横向卡片）： / Wallet list page (single horizontal card):
/// - 正常态：唯一热钱包的各账户行 + 冷钱包行并列，点账户行进账户详情， / - Normal state: each account line + cold wallet line of the only hot wallet is juxtaposed, click the account to enter the account details,
///   点冷钱包行进冷钱包详情； / Click the cold wallet to enter the details of the cold wallet;
/// - 选择交易钱包态（selectForTrade）：逐个展示正常冷热账户，返回精确付款账户，不修改默认身份； / - Select the transaction wallet status (selectForTrade): display normal hot and cold accounts one by one, return to the exact payment account, and do not modify the default identity;
/// - 钱包/账户图标按冷热配色：热=红 / 冷=蓝(离线签名设备调性)； / - Wallet/account icon according to hot and cold color matching: hot = red / cold = blue (offline signature device tone);
/// - 冷钱包行保留既有行为；热钱包账户行的竖三点菜单提供 / - The cold wallet line retains the existing behavior; the vertical three-point menu of the hot wallet account line provides
///   「扫一扫 / 重命名 / 删除钱包或删除账户」，整卡点击进入账户详情。 / "Scan / Rename / Delete Wallet or Delete Account", click the whole card to enter the account details.
class _WalletTabState extends State<WalletTab> {
  CitizenWalletState? _state;
  List<CitizenWalletStateAccount>? _orderPreview;
  CitizenWalletInspection? _inspection;
  Object? _readOwner;
  Object? _cleanupError;
  bool _pendingAccountCleanup = false;
  bool _pendingWalletCleanupInProgress = false;
  AccountSecurityService? _security;
  _WalletLoadState _loadState = _WalletLoadState.initialLoading;
  Object? _loadError;
  CitizenBalances get _balanceStore =>
      widget.actions?.balances ?? context.read<CitizenSdk>().balances;
  String? _identityAccountId;
  String? _identityMainAccountId;
  DateTime? _lastWalletStoreSnackAt;
  bool _mutationInProgress = false;
  int _loadGeneration = 0;
  Future<void>? _directoryFlight;
  CitizenSdkOperation<Object>? _directoryRead;
  CitizenSdk? _observedSdk;
  StreamSubscription<CitizenSdkEvent>? _walletEvents;

  bool get _isSelectionMode => widget.selectForTrade;
  CitizenSdk get _wallet => context.read<CitizenSdk>();
  AccountSecurityService get _accountSecurity =>
      context.read<AccountSecurityService>();
  List<CitizenWalletStateAccount> get _accounts =>
      _orderPreview ?? _state?.accounts ?? const <CitizenWalletStateAccount>[];
  CitizenWalletStateAccount? get _hotWallet {
    for (final account in _accounts) {
      if (account.signMode == CitizenWalletSignMode.hot &&
          account.accountIndex == 0) {
        return account;
      }
    }
    return null;
  }

  // 两类名称只作展示接线：热钱包读独立profile标签，冷钱包读单账户记录标签。 / The two types of names are only for display wiring: hot wallet reads the independent profile label, and cold wallet reads the single account record label.
  String _walletName(CitizenWalletStateAccount wallet) =>
      wallet.signMode == CitizenWalletSignMode.hot
      ? _state!.hotProfile!.walletName
      : wallet.name;

  bool get _canOpenWalletEntryChooser => _state != null && !_mutationInProgress;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_reloadAndRefresh());
      }
    });
  }

  Future<void> _reloadAndRefresh() async {
    await _reload();
    if (mounted) {
      requestWalletRefresh(context, _accounts.map((a) => a.accountId));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sdk = context.read<CitizenSdk>();
    if (!identical(sdk, _observedSdk)) {
      unawaited(_walletEvents?.cancel());
      _observedSdk = sdk;
      _walletEvents = sdk.events.listen((event) {
        if (event is CitizenSdkWalletChanged &&
            mounted &&
            !_mutationInProgress) {
          unawaited(_reload());
        }
      });
    }
    final next = _accountSecurity;
    if (identical(next, _security)) {
      return;
    }
    _security?.revision.removeListener(_onSecurityRevision);
    _security = next;
    next.revision.addListener(_onSecurityRevision);
  }

  @override
  void dispose() {
    _security?.revision.removeListener(_onSecurityRevision);
    unawaited(_walletEvents?.cancel());
    _loadGeneration += 1;
    final read = _directoryRead;
    if (read != null) {
      unawaited(read.cancel().catchError((Object _) => false));
    }
    unawaited(_releaseRead(_readOwner));
    _readOwner = null;
    _inspection = null;
    super.dispose();
  }

  // 资源由SDK登记并兜底释放；页面只归还其引用，释放失败不伪造成功。 / The SDK registers resources and provides fallback cleanup; the page only releases its reference and must not report success when release fails.
  Future<void> _releaseInspection(CitizenWalletInspection? inspection) async {
    if (inspection == null) {
      return;
    }
    try {
      await inspection.release();
    } catch (error) {
      AppLog.d('wallet inspection release failed: $error');
    }
  }

  Future<void> _releaseRead(Object? read) async {
    if (read is CitizenWalletInspection) {
      await _releaseInspection(read);
    } else if (read is WalletSnapshot) {
      await read.release();
    }
  }

  void _onSecurityRevision() {
    if (mounted && !_mutationInProgress) {
      unawaited(_reload());
    }
  }

  Future<void> _reload() {
    final existing = _directoryFlight;
    if (existing != null) {
      return existing;
    }
    final operation = _loadDirectory();
    _directoryFlight = operation;
    return operation.whenComplete(() {
      if (identical(_directoryFlight, operation)) {
        _directoryFlight = null;
      }
    });
  }

  Future<void> _loadDirectory() async {
    final generation = ++_loadGeneration;
    if (_state == null && mounted) {
      setState(() {
        _loadState = _WalletLoadState.initialLoading;
        _loadError = null;
      });
    }
    try {
      // SDK拥有钱包及取消语义；App只限制页面等待，绝不将超时当成底层已退出。 / SDK has wallet and cancellation semantics; App only limits page waiting, and never treats the timeout as the bottom has exited.
      if (_directoryRead != null) {
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.busy,
          message: 'previous catalog read is draining',
        );
      }
      final CitizenSdkOperation<Object> read =
          widget.actions?.snapshot?.call() ?? _wallet.inspectWallets();
      _directoryRead = read;
      var expired = false;
      unawaited(
        read.result
            .then((late) async {
              if (expired) {
                await _releaseRead(late);
              }
            }, onError: (Object _) {})
            .whenComplete(() {
              if (identical(_directoryRead, read)) {
                _directoryRead = null;
              }
            }),
      );
      final result = await read.result.timeout(
        widget.loadTimeout,
        onTimeout: () {
          expired = true;
          unawaited(read.cancel().catchError((Object _) => false));
          throw TimeoutException('wallet catalog display deadline');
        },
      );
      final inspection = result is CitizenWalletInspection ? result : null;
      if (!mounted || generation != _loadGeneration) {
        await _releaseRead(result);
        return;
      }
      final state = result is WalletSnapshot ? result.state : inspection!.state;
      // 首卡先恢复已有本地余额；缓存失败不改变SDK目录事实，也不等待身份或联网。 / The first card restores the existing local balance first; the cache failure does not change the fact of the SDK directory, and does not wait for identity or networking.
      try {
        await _balanceStore.restore(
          state.accounts.map((account) => account.accountId),
        );
      } on Object {
        AppLog.d('wallet_balance_cache_restore_failed');
      }
      if (!mounted || generation != _loadGeneration) {
        await _releaseRead(result);
        return;
      }
      final previous = _readOwner;
      setState(() {
        _inspection = inspection;
        _readOwner = result;
        _state = state;
        _loadState = _WalletLoadState.success;
        _loadError = null;
      });
      await _releaseRead(previous);
      await _refreshWalletDisplay(state, generation);
    } catch (error) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      AppLog.d('wallet_catalog_read_failed');
      setState(() {
        _loadError = error;
        _loadState = _state == null
            ? _WalletLoadState.initialFailure
            : _WalletLoadState.refreshFailure;
      });
      // 原刷新失败交互：保留上次快照及横幅，并限频显示原轻提示。 / Original refresh failure interaction: keep the last snapshot and banner, and display the original light prompt at a limited frequency.
      if (_state != null) {
        _showWalletStoreErrorOnce(error, message: '钱包刷新失败，已保留上次成功加载的数据');
      }
    }
  }

  /// 目录刷新等本地清理状态确认；身份及联网余额独立推进，不延长目录单请求。 / Local cleaning status confirmation such as directory refresh; identity and network balance are promoted independently, and the directory order request is not extended.
  Future<void> _refreshWalletDisplay(
    CitizenWalletState state,
    int generation,
  ) async {
    if (!mounted || generation != _loadGeneration) {
      return;
    }
    try {
      final pending = await _accountSecurity.hasPendingAccountCleanup;
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _pendingAccountCleanup = pending;
          if (!pending) {
            _cleanupError = null;
          }
        });
      }
    } on Object {
      AppLog.d('wallet_cleanup_status_read_failed');
    }
    if (!mounted || generation != _loadGeneration) {
      return;
    }
    unawaited(_loadIdentity(generation));
  }

  Future<void> _showDiagnostics() async {
    final sdk = context.read<CitizenSdk>();
    String text;
    try {
      final rows = await (widget.actions?.diagnostics ?? sdk.readDiagnostics)();
      text = rows.isEmpty
          ? '暂无安全诊断记录'
          : rows.map((row) => row.toString()).join('\n');
    } on Object {
      text = '安全诊断暂不可读取';
    }
    if (!mounted) {
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(text),
        ),
      ),
    );
  }

  Future<void> _loadIdentity(int generation) async {
    try {
      final sdk = context.read<CitizenSdk>();
      // 只复用身份业务的原公开结果，不把本地绑定存在等同于公民资格。 / Only reuse the original public results of the identity business, and do not equate the existence of local binding with citizenship.
      // Chat回调保持惰性；读取钱包徽标不创建聊天运行态。 / Chat callback remains lazy; reading the wallet logo does not create a chat running state.
      final identity = await MyIdService(
        wallet: sdk,
        getWalletState: widget.actions?.state,
        signing: sdk,
        chain: sdk,
        transactions: sdk,
        accountSecurity: _accountSecurity,
        currentUserContext: context.read<CurrentUserContext>(),
        identityResolver: context.read<FinalizedIdentityResolver>(),
        sessionProvider: context.read<SquareSessionProvider>(),
        onChatBindingChanged: (binding, {required existingOnly}) =>
            UserNavigation.convergeChatBinding(
              context,
              binding,
              existingOnly: existingOnly,
            ),
      ).getState();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      setState(() {
        // 身份服务返回CC58展示地址；经SDK解码后再与目录AccountId比较。 / The identity service returns the CC58 display address; it is decoded by SDK and then compared with the directory AccountId.
        _identityMainAccountId = identity.accounts.firstOrNull;
        final address = identity.votingAccountId;
        _identityAccountId = identity.isCitizen && address != null
            ? citizenAccountIdFromBytes(
                citizenAccountIdBytesFromCc58(
                  context.read<CitizenNetwork>(),
                  address,
                ),
              )
            : null;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      AppLog.d('wallet identity marker load failed: $error');
      setState(() {
        _identityAccountId = null;
        _identityMainAccountId = null;
      });
    }
  }

  /// 原钱包页八秒内只显示一次本地读取失败提示，不改SDK错误或重试状态。 / The existing wallet page shows a local-read error at most once every eight seconds, without changing SDK errors or retry state.
  void _showWalletStoreErrorOnce(Object? error, {String? message}) {
    final now = DateTime.now();
    final last = _lastWalletStoreSnackAt;
    if (last != null && now.difference(last) < const Duration(seconds: 8)) {
      return;
    }
    _lastWalletStoreSnackAt = now;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message ?? walletLocalStoreErrorMessage(error))),
    );
  }

  Future<void> _showBalanceError(Object error) async {
    final sdk = context.read<CitizenSdk>();
    var message = '区块链读取失败，请稍后再试';
    if ((widget.actions?.lifecycle?.call() ?? sdk.lifecycle) ==
        CitizenSdkLifecycle.startFailed) {
      message = '轻节点初始化失败，请检查网络后重试';
    } else if (error is CitizenSdkException) {
      if (error.code == CitizenSdkErrorCode.unavailable ||
          error.code == CitizenSdkErrorCode.integrity) {
        message = '区块链暂不可用，请检查网络连接后重试';
      } else if (error.code == CitizenSdkErrorCode.notReady) {
        try {
          final status =
              await (widget.actions?.syncStatus ?? sdk.getSyncStatus)();
          if (status.isSyncing) {
            message = '轻节点正在同步链状态，请稍后再试';
          }
        } on Object {
          // 同步诊断失败时保留当前操作的原始失败提示。 / Keep the original failure prompt of the current operation when the synchronization diagnosis fails.
        }
      }
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _onDefaultAccountReorder(int oldIndex, int newIndex) async {
    if (_mutationInProgress || oldIndex == newIndex || _state == null) {
      return;
    }
    final before = List<CitizenWalletStateAccount>.of(_accounts);
    final target = List<CitizenWalletStateAccount>.of(before);
    final moved = target.removeAt(oldIndex);
    target.insert(newIndex, moved);
    final revision = _state!.revision;
    setState(() {
      _mutationInProgress = true;
      _orderPreview = target;
    });
    try {
      await _commitAccountOrder(before, target, revision);
      _accountSecurity.notifyDefaultAccountChanged();
      await _reload();
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_errorMessage(error))));
    } finally {
      if (mounted) {
        setState(() {
          _orderPreview = null;
          _mutationInProgress = false;
        });
      }
    }
  }

  Future<void> _commitAccountOrder(
    List<CitizenWalletStateAccount> before,
    List<CitizenWalletStateAccount> target,
    BigInt revision,
  ) async {
    final ids = target.map((account) => account.accountId).toList();
    final action = widget.actions?.order;
    if (action != null) {
      await action(
        ids,
        revision,
        before.first.accountId == target.first.accountId,
        (request, expiresAt) => showCitizenSdkQrResponse(
          context,
          request: request,
          expiresAt: expiresAt,
        ),
      );
      return;
    }
    final signing = context.read<CitizenSdk>();
    if (before.first.accountId == target.first.accountId) {
      await _wallet
          .reorderAccountsWithoutDefaultChange(
            expectedRevision: revision,
            accountIds: ids,
          )
          .result;
      return;
    }
    final outcome = await _wallet
        .beginDefaultAccountChange(
          expectedRevision: revision,
          accountIds: ids,
          ttlSeconds: maxQrRequestLifetimeSeconds,
        )
        .result;
    if (outcome is CitizenDefaultAccountChangeCompleted) {
      return;
    }
    final pending = outcome as CitizenDefaultAccountChangePending;
    try {
      if (!mounted) {
        throw const AccountSecurityException('页面已关闭');
      }
      final response = await showCitizenSdkQrResponse(
        context,
        request: pending.transportRequest,
        expiresAt: pending.expiresAt,
      );
      if (response == null) {
        throw const AccountSecurityException('已取消默认账户切换');
      }
      await _wallet
          .consumeDefaultAccountChange(
            sessionId: pending.sessionId,
            response: response,
          )
          .result;
    } finally {
      // 原UI退出后不遗留默认账户授权会话，成功消费后的取消为幂等空操作。 / Do not leave a default-account authorization session behind after the original UI exits; cancellation after successful consumption is an idempotent no-op.
      await signing.cancelSigning(pending.sessionId);
    }
  }

  /// 沿用原钱包重命名弹窗；独立钱包标签和修订由SDK原子写入。 / Reuse the existing wallet-renaming dialog; the SDK atomically writes the separate wallet label and revision.
  Future<void> _renameWallet(
    CitizenWalletStateAccount? wallet, {
    CitizenWalletDiagnostic? diagnostic,
  }) async {
    final state = _state;
    if (state == null) {
      return;
    }
    final inspection = _inspection;
    final walletName = diagnostic?.walletName ?? _walletName(wallet!);
    final controller = TextEditingController(text: walletName);
    ModalRoute<dynamic>? dialogRoute;
    final newName = await showDialog<String>(
      context: context,
      builder: (context) {
        dialogRoute = ModalRoute.of(context);
        return AlertDialog(
          title: Text(Language.of(context).uiRenameWallet),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 10,
            decoration: InputDecoration(
              hintText: Language.of(context).uiEnterNewWalletName,
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: Text(MaterialLocalizations.of(context).saveButtonLabel),
            ),
          ],
        );
      },
    );
    // pop结果早于退场动画；待原弹窗真正移除后才归还文本控制器。 / The pop result is earlier than the exit animation; the text controller will not be returned until the original pop-up window is really removed.
    await dialogRoute?.completed;
    controller.dispose();
    if (newName == null || newName.isEmpty || newName == walletName) {
      return;
    }
    try {
      // 钱包名是纯本机标签，不发布为公开昵称，也不读取资料服务。 / The wallet name is a pure local label, which is not published as a public nickname, and does not read the data service.
      if (widget.actions?.renameWallet != null) {
        await widget.actions!.renameWallet!(
          diagnostic?.walletIndex ?? wallet!.walletIndex,
          state.revision,
          newName,
          diagnostic != null,
        );
      } else if (diagnostic != null) {
        if (inspection == null) {
          throw const CitizenSdkException(
            code: CitizenSdkErrorCode.invalidState,
            message: '钱包检查已失效，请刷新',
          );
        }
        await inspection
            .rename(walletIndex: diagnostic.walletIndex, name: newName)
            .result;
      } else {
        await _wallet
            .renameWallet(
              expectedRevision: state.revision,
              walletIndex: wallet!.walletIndex,
              name: newName,
            )
            .result;
      }
      if (!mounted) {
        return;
      }
      await _reload();
    } catch (e) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiRenameFailed((e).toString())),
        ),
      );
    }
  }

  /// 非法签名模式不能进入任何签名路径。用户可用本机受保护私钥验证为热钱包； / The illegal signature mode cannot enter any signature path. Users can use the local protected private key to verify as a hot wallet;
  /// 冷钱包必须从“导入冷钱包”重新扫描同一账户，不能仅凭缺少本机私钥猜测。 / The cold wallet must rescan the same account from the "Import Cold Wallet", and cannot be guessed just by the lack of the local private key.
  Future<void> _repairBrokenWallet(CitizenWalletDiagnostic wallet) async {
    if (_mutationInProgress) {
      return;
    }
    final inspection = _inspection;
    if (inspection == null && widget.actions?.repair == null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiVerifyHotWallet),
        content: Text(Language.of(dialogContext).walletThisAccountCanBe),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(Language.of(dialogContext).uiVerify1955),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    _loadGeneration += 1;
    setState(() => _mutationInProgress = true);
    try {
      if (widget.actions?.repair != null) {
        await widget.actions!.repair!(wallet.walletIndex);
      } else {
        await inspection!.repairHot(wallet.walletIndex).result;
      }
      await _reload();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiVerifiedAsAHot)),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(
              context,
            ).uiHotWalletVerificationFailed((error).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _mutationInProgress = false);
      }
    }
  }

  /// 原清理重试入口只转交现有SDK和关联服务；页面不重建清理计划。 / The existing cleanup-retry entry point delegates to the current SDK and related services only; the page does not rebuild the cleanup plan.
  Future<void> _retryPendingWalletCleanup({bool explicit = false}) async {
    if (_pendingWalletCleanupInProgress || _mutationInProgress) {
      return;
    }
    setState(() {
      _pendingWalletCleanupInProgress = true;
      _mutationInProgress = true;
    });
    Object? error;
    try {
      if (widget.actions?.reconcile != null) {
        await widget.actions!.reconcile!();
      } else {
        await _wallet.reconcileCleanup().result;
      }
      await _accountSecurity.reconcileAccountCleanup();
      await _reload();
      error = _cleanupError;
    } on Object catch (caught) {
      error = caught;
      if (mounted) {
        setState(() => _cleanupError = caught);
      }
    } finally {
      if (mounted) {
        setState(() {
          _pendingWalletCleanupInProgress = false;
          _mutationInProgress = false;
        });
      }
    }
    if (!mounted || !explicit) {
      return;
    }
    final message = error == null ? '待清理缓存已全部处理' : '部分后续清理仍未完成：$error';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _renameAccount(CitizenWalletStateAccount account) async {
    final controller = TextEditingController(text: account.name);
    ModalRoute<dynamic>? dialogRoute;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        dialogRoute = ModalRoute.of(dialogContext);
        return AlertDialog(
          title: Text(Language.of(dialogContext).uiRenameAccount),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 10,
            decoration: InputDecoration(
              hintText: Language.of(dialogContext).uiEnterNewAccountName,
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel,
              ),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: Text(
                MaterialLocalizations.of(dialogContext).saveButtonLabel,
              ),
            ),
          ],
        );
      },
    );
    // 结果返回早于退出动画；与原冷钱包弹窗一样等待真正退场后再归还控制器。 / The result returns earlier than the exit animation; just like the original cold wallet pop-up window, wait for the real exit before returning the controller.
    await dialogRoute?.completed;
    controller.dispose();
    if (name == null || name.isEmpty || name == account.name || !mounted) {
      return;
    }
    try {
      if (widget.actions?.renameAccount != null) {
        await widget.actions!.renameAccount!(account.accountId, name);
      } else {
        await _wallet
            .renameAccount(accountId: account.accountId, name: name)
            .result;
      }
      await _reload();
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(
              context,
            ).uiRenameFailed((_errorMessage(error)).toString()),
          ),
        ),
      );
    }
  }

  Future<void> _deleteAccount(
    CitizenWalletStateAccount? account, {
    CitizenWalletDiagnostic? diagnostic,
  }) async {
    if (_mutationInProgress) {
      return;
    }
    final balanceStore = _balanceStore;
    final inspection = _inspection;
    final deletingWholeWallet =
        account != null &&
        account.signMode == CitizenWalletSignMode.hot &&
        account.accountIndex == 0;
    final accountName =
        diagnostic?.walletName ??
        (deletingWholeWallet ? _walletName(account) : account!.name);
    final targets = _state!.deletionTargets(
      accountId: account?.accountId,
      diagnosticIndex: diagnostic?.walletIndex,
    );
    if (deletingWholeWallet) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(Language.of(dialogContext).uiDeleteWallet),
          content: Text(
            Language.of(dialogContext).walletDeletingRemovesAllAccounts(
              (accountName).toString(),
              (targets.accountIds.length).toString(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel,
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(Language.of(dialogContext).walletSignAndDelete),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    } else if ((diagnostic != null ||
        account!.signMode == CitizenWalletSignMode.cold)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(Language.of(context).uiDeleteWallet),
          content: Text(
            Language.of(context).uiAreYouSureYou1965((accountName).toString()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(
                MaterialLocalizations.of(context).deleteButtonTooltip,
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    }
    // 原非0热账户直接删除；这里不增加原交互没有的确认弹窗。 / The original non-0 hot account will be deleted directly; the confirmation pop-up window that the original interaction does not have will not be added here.
    if (!mounted) {
      return;
    }
    final sdkWallet = _wallet;
    final security = _accountSecurity;
    final messenger = ScaffoldMessenger.of(context);
    _loadGeneration += 1;
    setState(() => _mutationInProgress = true);
    Object? error;
    bool? removed;
    var cleanupPending = false;
    try {
      // 跨业务域清理由现有服务负责，账户删除由 SDK 执行。
      await security.prepareAccountCleanup(
        accountIds: targets.accountIds,
        walletIndexes: targets.walletIndexes,
        deleteWalletWideKey: targets.whole,
      );
      final CitizenWalletState receipt;
      if (widget.actions?.remove != null) {
        receipt = await widget.actions!.remove!(
          account?.accountId,
          deletingWholeWallet,
          diagnostic?.walletIndex,
        );
      } else if (diagnostic != null) {
        if (inspection == null) {
          throw const CitizenSdkException(
            code: CitizenSdkErrorCode.invalidState,
            message: '钱包检查已失效，请刷新',
          );
        }
        receipt = await inspection.delete(diagnostic.walletIndex).result;
      } else if (deletingWholeWallet) {
        receipt = await sdkWallet.signAndDeleteWallet().result;
      } else {
        receipt = await sdkWallet.deleteAccount(account!.accountId).result;
      }
      cleanupPending = receipt.cleanupPending;
      removed = true;
      try {
        await Future.wait<void>([
          balanceStore.remove(receipt.removedAccountIds),
          ClearingBalances.instance.remove(receipt.removedAccountIds),
        ]);
        if (cleanupPending) {
          throw const AccountSecurityException('等待 SDK 完成安全清理');
        }
        await security.reconcileAccountCleanup(receipt: receipt);
        security.notifyDefaultAccountChanged();
      } catch (failure) {
        error = failure;
      }
      if (!mounted) {
        return;
      }
      await _reload();
      if (!mounted) {
        return;
      }
      final factLabel =
          deletingWholeWallet ||
              (diagnostic != null ||
                  account!.signMode == CitizenWalletSignMode.cold)
          ? '钱包「$accountName」'
          : '账户「$accountName」';
      final successMessage = deletingWholeWallet
          ? '已删除钱包「$accountName」'
          : (diagnostic != null ||
                account!.signMode == CitizenWalletSignMode.cold)
          ? '已删除「$accountName」'
          : '已删除账户「$accountName」';
      _showDeleteOutcome(
        messenger: messenger,
        factLabel: factLabel,
        successMessage: successMessage,
        error: error,
        factRemoved: removed,
        cleanupPending: cleanupPending,
      );
    } catch (failure) {
      if (failure is CitizenSdkException &&
          {
            CitizenSdkFailureStage.admission,
            CitizenSdkFailureStage.validation,
            CitizenSdkFailureStage.authentication,
            CitizenSdkFailureStage.cancellation,
          }.contains(failure.stage)) {
        removed = false;
        await security.cancelAccountCleanup();
      }
      if (mounted) {
        _showDeleteOutcome(
          messenger: messenger,
          factLabel: '账户「$accountName」',
          successMessage: '',
          error: failure,
          factRemoved: removed,
          cleanupPending: cleanupPending,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _mutationInProgress = false);
      }
    }
  }

  void _showDeleteOutcome({
    required ScaffoldMessengerState messenger,
    required String factLabel,
    required String successMessage,
    required Object? error,
    required bool? factRemoved,
    required bool cleanupPending,
  }) {
    late final String message;
    if (factRemoved == null) {
      final loadMessage = walletLocalStoreErrorMessage(_loadError);
      message = error == null
          ? '删除结果暂时无法确认：$loadMessage，请重试刷新'
          : '删除出现异常且本地事实暂时无法确认：$error；$loadMessage';
    } else if (error == null) {
      message = factRemoved ? successMessage : '删除未完成：$factLabel仍存在';
    } else if (!factRemoved) {
      message = '删除未完成：$error';
    } else if (cleanupPending) {
      message =
          '$factLabel事实已移除，但本机安全清理未完成：'
          '${_errorMessage(error)}';
    } else {
      message = '$factLabel事实已移除，但后续本机清理未完成：$error';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openAccountDetail(CitizenWalletStateAccount account) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AccountDetailPage(account: account)),
    );
    if (mounted) {
      await _reload();
    }
  }

  Future<void> _scanSignForAccount(CitizenWalletStateAccount account) async {
    await context.read<ScanDispatch>().openAccountScanSignFlow(
      context: context,
      account: account,
    );
  }

  Future<void> _openImportColdWalletPage() async {
    if (_mutationInProgress) {
      return;
    }
    try {
      final imported = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => const ImportColdWalletPage()),
      );
      if (imported != true) {
        return;
      }
      if (!mounted) {
        return;
      }
      _accountSecurity.notifyDefaultAccountChanged();
      await _reload();
      if (!mounted) return;
      final state = _state;
      if (state != null) {
        await context.read<WalletNavigation?>()?.onWalletReady?.call(
          context,
          state,
        );
      }
    } on CitizenSdkException catch (error) {
      if (!mounted || error.code == CitizenSdkErrorCode.cancelled) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(
              context,
            ).uiFailedToImportCold((error.message).toString()),
          ),
        ),
      );
    }
  }

  Future<void> _selectPaymentAccount(CitizenWalletStateAccount selected) async {
    final snapshot = _state;
    if (snapshot == null || _mutationInProgress) {
      return;
    }
    setState(() => _mutationInProgress = true);
    try {
      final current =
          await (widget.actions?.state?.call() ?? _wallet.getWalletState())
              .result;
      if (current.revision != snapshot.revision ||
          !current.accounts.any(
            (account) =>
                account.accountId == selected.accountId &&
                account.signMode == selected.signMode,
          )) {
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.conflict,
          message: '账户目录已变化，请刷新后重新选择',
        );
      }
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(
        PaymentAccountSelection(
          accountId: selected.accountId,
          revision: current.revision,
        ),
      );
    } catch (error) {
      // 目录竞争后重读可见列表，不让用户被留在永远过期的选择页。 / Re-read the visible list after the directory competition, so that users are not left on the permanently expired selection page.
      if (mounted &&
          error is CitizenSdkException &&
          error.code == CitizenSdkErrorCode.conflict) {
        await _reload();
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_errorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _mutationInProgress = false);
      }
    }
  }

  Future<void> _openWalletDetail(CitizenWalletStateAccount account) async {
    if (_isSelectionMode) {
      await _selectPaymentAccount(account);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            WalletDetailPage(wallet: account, walletName: _walletName(account)),
      ),
    );
    if (mounted) {
      await _reload();
    }
  }

  Future<void> _showWalletEntryChooser() async {
    if (!_canOpenWalletEntryChooser) {
      return;
    }
    final hot = _hotWallet;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => WalletEntryChooserSheet(
        canAddAccount: hot != null,
        derivations: CitizenSdk.accountDerivations,
        onAddNextAccount: () {
          Navigator.of(sheetContext).pop();
          if (hot != null) {
            unawaited(
              _openAddAccount(
                next: true,
                derivation: CitizenAccountDerivation.sr25519,
              ),
            );
          }
        },
        onAddSpecifyAccount: () {
          Navigator.of(sheetContext).pop();
          if (hot != null) {
            unawaited(
              _openAddAccount(
                next: false,
                derivation: CitizenAccountDerivation.sr25519,
              ),
            );
          }
        },
        onAddNextQuantumAccount: () {
          Navigator.of(sheetContext).pop();
          if (hot != null) {
            unawaited(
              _openAddAccount(
                next: true,
                derivation: CitizenAccountDerivation.mldsa65,
              ),
            );
          }
        },
        onAddSpecifyQuantumAccount: () {
          Navigator.of(sheetContext).pop();
          if (hot != null) {
            unawaited(
              _openAddAccount(
                next: false,
                derivation: CitizenAccountDerivation.mldsa65,
              ),
            );
          }
        },
        onImportCold: () {
          Navigator.of(sheetContext).pop();
          unawaited(_openImportColdWalletPage());
        },
      ),
    );
  }

  Future<void> _openAddAccount({
    required bool next,
    required CitizenAccountDerivation derivation,
  }) async {
    if (_mutationInProgress) {
      return;
    }
    final profile = _state?.hotProfile;
    if (profile == null) {
      return;
    }
    final added = await showAddAccountSheet(
      context,
      masterId: profile.masterAccountId,
      mode: next ? AddAccountMode.next : AddAccountMode.specify,
      derivation: derivation,
    );
    if (added != true || !mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    await _reload();
    if (!mounted) {
      return;
    }
    messenger.showSnackBar(
      SnackBar(content: Text(Language.of(context).uiAccountAdded)),
    );
  }

  Widget _buildEmptyWalletChoices() =>
      WalletEmptyChoices(onImportCold: _openImportColdWalletPage);

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    accountIds: _accounts.map((a) => a.accountId),
    balances: _balanceStore,
    onError: (error) => unawaited(_showBalanceError(error)),
    builder: _buildBalanceView,
  );

  Widget _buildBalanceView(BuildContext context, CitizenBalances balances) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.selectForTrade
              ? Language.of(context).uiChooseATradingWallet
              : Language.of(context).myWallet,
        ),
        centerTitle: true,
        actions: [
          if (!_isSelectionMode)
            IconButton(
              key: const ValueKey('wallet-add-entry'),
              tooltip: Language.of(context).uiAddAccountImportCold,
              onPressed: _canOpenWalletEntryChooser
                  ? _showWalletEntryChooser
                  : null,
              icon: Icon(Icons.add, size: AppLayout.scaled(context, 26)),
            ),
        ],
      ),
      body: Builder(
        builder: (context) {
          if (_loadState == _WalletLoadState.initialLoading) {
            return Padding(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              child: ListSkeleton(
                itemCount: 3,
                itemBuilder: (_, _) => const WalletCardSkeleton(),
              ),
            );
          }
          if (_loadState == _WalletLoadState.initialFailure) {
            return _buildInitialLoadFailure();
          }
          final content = _isSelectionMode
              ? _buildSelectionList()
              : _buildMyWalletList();
          if (_loadState != _WalletLoadState.refreshFailure) {
            return content;
          }
          return Column(
            children: [
              _buildRefreshFailureBanner(),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }

  Widget _buildInitialLoadFailure() {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(AppLayout.scaledValue(24)),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, color: AppTheme.danger, size: 40),
            const SizedBox(height: 12),
            Text(
              Language.of(context).uiWalletLoadingFailed,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              walletLocalStoreErrorMessage(_loadError),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const ValueKey('wallet-initial-load-retry'),
              onPressed: _reload,
              icon: const Icon(Icons.refresh),
              label: Text(Language.of(context).retry),
            ),
            TextButton(
              onPressed: _showDiagnostics,
              child: Text(Language.of(context).uiViewDiagnostics),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRefreshFailureBanner() {
    return Material(
      color: AppTheme.warning.withAlpha(20),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              const Icon(Icons.info_outline, color: AppTheme.warning),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  Language.of(context).uiWalletRefreshFailedDisplaying,
                ),
              ),
              TextButton(
                key: const ValueKey('wallet-refresh-retry'),
                onPressed: _reload,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionList() {
    final accounts = _accounts;
    if (accounts.isEmpty) {
      return Center(child: Text(Language.of(context).walletNoPayingAccountIs));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: accounts.length,
      itemBuilder: (context, index) {
        final account = accounts[index];
        return Padding(
          key: ValueKey('payment-account-${account.accountId}'),
          padding: EdgeInsets.only(bottom: AppLayout.scaledValue(8)),
          child: account.signMode == CitizenWalletSignMode.hot
              ? WalletAccountTile(
                  account: account,
                  balanceState: _balanceStore.accountState(account.accountId),
                  isIdentity: account.accountId == _identityAccountId,
                  onTap: () => _selectPaymentAccount(account),
                  onScan: () {},
                  onRename: () {},
                  onDelete: () {},
                  showActions: false,
                  actionsEnabled: !_mutationInProgress,
                )
              : WalletListTile(
                  wallet: account,
                  walletName: account.name,
                  balanceState: _balanceStore.accountState(account.accountId),
                  showActions: false,
                  isIdentityWallet: account.accountId == _identityAccountId,
                  onTap: () => _selectPaymentAccount(account),
                  onRename: () => _renameWallet(account),
                  onDelete: () => _deleteAccount(account),
                  actionsEnabled: !_mutationInProgress,
                ),
        );
      },
    );
  }

  Widget _buildMyWalletList() {
    final accounts = _accounts;
    final mainMissing =
        _identityMainAccountId != null &&
        !accounts.any((account) => account.accountId == _identityMainAccountId);
    final brokenWallets = _state!.diagnostics;
    final cleanupPending = _state!.cleanupPending || _pendingAccountCleanup;
    if (accounts.isEmpty && brokenWallets.isEmpty && !cleanupPending) {
      return Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        child: _buildEmptyWalletChoices(),
      );
    }
    return RefreshIndicator(
      onRefresh: _reloadAndRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (cleanupPending)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Material(
                  key: const ValueKey('wallet-pending-cleanup-banner'),
                  color: AppTheme.warning.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            Language.of(context).uiWalletFactsHaveBeen,
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('wallet-pending-cleanup-retry'),
                          onPressed: _pendingWalletCleanupInProgress
                              ? null
                              : () => unawaited(
                                  _retryPendingWalletCleanup(explicit: true),
                                ),
                          child: Text(Language.of(context).retry),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (mainMissing)
            SliverToBoxAdapter(
              child: ListTile(
                title: Text(
                  citizenCc58FromAccountId(
                    context.read<CitizenNetwork>(),
                    _identityMainAccountId!,
                  ),
                ),
                subtitle: const Text('默认主账户 · 钱包不在本机'),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverReorderableList(
              itemCount: accounts.length,
              onReorderItem: _onDefaultAccountReorder,
              itemBuilder: (context, index) {
                final account = accounts[index];
                return ReorderableDelayedDragStartListener(
                  key: ValueKey('default_account_${account.accountId}'),
                  index: index,
                  enabled: !_mutationInProgress,
                  child: _buildAccountRow(
                    account,
                    isDefault: _identityMainAccountId == null
                        ? index == 0
                        : account.accountId == _identityMainAccountId,
                  ),
                );
              },
            ),
          ),
          if (brokenWallets.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverList.builder(
                itemCount: brokenWallets.length,
                itemBuilder: (context, index) {
                  final broken = brokenWallets[index];
                  return Padding(
                    key: ValueKey('wallet_${broken.walletIndex}'),
                    padding: EdgeInsets.only(bottom: AppLayout.scaledValue(8)),
                    child: WalletListTile(
                      wallet: null,
                      diagnostic: broken,
                      walletName: broken.walletName,
                      balanceFen: BigInt.zero,
                      showActions: true,
                      isBroken: true,
                      onTap: () => unawaited(_repairBrokenWallet(broken)),
                      onRename: () => _renameWallet(null, diagnostic: broken),
                      onDelete: () => _deleteAccount(null, diagnostic: broken),
                      actionsEnabled: !_mutationInProgress,
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAccountRow(
    CitizenWalletStateAccount account, {
    required bool isDefault,
  }) {
    final padding = EdgeInsets.only(bottom: AppLayout.scaledValue(8));
    if (account.signMode == CitizenWalletSignMode.hot) {
      return Padding(
        padding: padding,
        child: WalletAccountTile(
          account: account,
          balanceState: _balanceStore.accountState(account.accountId),
          isDefault: isDefault,
          isIdentity: account.accountId == _identityAccountId,
          onTap: () => _openAccountDetail(account),
          onScan: () => _scanSignForAccount(account),
          onRename: () => _renameAccount(account),
          onDelete: () => _deleteAccount(account),
          actionsEnabled: !_mutationInProgress,
        ),
      );
    }
    return Padding(
      padding: padding,
      child: WalletListTile(
        wallet: account,
        walletName: _walletName(account),
        balanceState: _balanceStore.accountState(account.accountId),
        showActions: true,
        isDefault: isDefault,
        isIdentityWallet: account.accountId == _identityAccountId,
        isBroken: false,
        onTap: () => _openWalletDetail(account),
        onRename: () => _renameWallet(account),
        onDelete: () => _deleteAccount(account),
        actionsEnabled: !_mutationInProgress,
      ),
    );
  }

  static String _errorMessage(Object? error) => switch (error) {
    CitizenSdkException value => value.message,
    AccountSecurityException value => value.message,
    null => '未知错误',
    _ => error.toString(),
  };
}

class WalletEntryChooserSheet extends StatelessWidget {
  const WalletEntryChooserSheet({
    super.key,
    required this.canAddAccount,
    required this.derivations,
    required this.onAddNextAccount,
    required this.onAddSpecifyAccount,
    required this.onAddNextQuantumAccount,
    required this.onAddSpecifyQuantumAccount,
    required this.onImportCold,
  });

  /// 存在热钱包时，按SDK可用算法展示下一个、指定序号两个入口。 / When there is a hot wallet, the next one and the specified serial number are displayed according to the SDK available algorithm.
  final bool canAddAccount;
  final List<CitizenAccountDerivation> derivations;
  final VoidCallback onAddNextAccount;
  final VoidCallback onAddSpecifyAccount;
  final VoidCallback onAddNextQuantumAccount;
  final VoidCallback onAddSpecifyQuantumAccount;
  final VoidCallback onImportCold;

  Widget _accountCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) => Padding(
    padding: EdgeInsets.only(bottom: AppLayout.scaledValue(8)),
    child: Material(
      color: AppTheme.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          AppLayout.scaledValue(AppTheme.radiusMd),
        ),
        side: const BorderSide(color: AppTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(icon, color: AppTheme.primary),
        title: Text(title),
        subtitle: Text(
          subtitle,
          style: const TextStyle(color: AppTheme.textTertiary),
        ),
        onTap: onTap,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            AppLayout.scaled(context, 16),
            AppLayout.scaled(context, 8),
            AppLayout.scaled(context, 16),
            AppLayout.scaled(context, 16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  key: const ValueKey('wallet-entry-drag-handle'),
                  width: AppLayout.scaled(context, 36),
                  height: AppLayout.scaled(context, 4),
                  margin: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 16),
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.textTertiary,
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(2),
                    ),
                  ),
                ),
              ),
              if (canAddAccount) ...[
                if (derivations.contains(CitizenAccountDerivation.sr25519)) ...[
                  _accountCard(
                    icon: Icons.person_add_alt_1_outlined,
                    title: '添加经典账户',
                    subtitle: '在本钱包下派生下一个经典账户',
                    onTap: onAddNextAccount,
                  ),
                  _accountCard(
                    icon: Icons.tag_rounded,
                    title: '指定经典账户',
                    subtitle: '指定序号恢复本钱包下的经典账户',
                    onTap: onAddSpecifyAccount,
                  ),
                ],
                if (derivations.contains(CitizenAccountDerivation.mldsa65)) ...[
                  _accountCard(
                    icon: Icons.memory_outlined,
                    title: '添加量子账户',
                    subtitle: '在本钱包下派生下一个量子账户',
                    onTap: onAddNextQuantumAccount,
                  ),
                  _accountCard(
                    icon: Icons.radar_rounded,
                    title: '指定量子账户',
                    subtitle: '指定序号恢复本钱包下的量子账户',
                    onTap: onAddSpecifyQuantumAccount,
                  ),
                ],
              ],
              _accountCard(
                icon: Icons.shield_outlined,
                title: '导入冷钱包',
                subtitle: '仅导入公钥，私钥保留在签名设备',
                onTap: onImportCold,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 空态选项：只提供「导入冷钱包」入口，同样不含热钱包创建 / 导入。 / Empty state option: Only the "import cold wallet" entrance is provided, and the hot wallet creation / import is also not included.
///
/// 仅供 wallet_page 自己使用,通过 `@visibleForTesting` 暴露给 widget 测试。 / Only for wallet_page's own use, exposed to widget testing through `@visibleForTesting`.
@visibleForTesting
class WalletEmptyChoices extends StatelessWidget {
  const WalletEmptyChoices({super.key, required this.onImportCold});

  final VoidCallback onImportCold;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          Language.of(context).uiThereAreNoWallets,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 16),
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: AppLayout.scaled(context, 16)),
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(18)),
            onTap: onImportCold,
            child: Ink(
              decoration: BoxDecoration(
                color: AppTheme.warning.withAlpha(15),
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(18)),
              ),
              child: Padding(
                padding: EdgeInsets.all(AppLayout.scaledValue(16)),
                child: Row(
                  children: [
                    const Icon(Icons.shield_outlined, color: AppTheme.warning),
                    SizedBox(width: AppLayout.scaled(context, 12)),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            Language.of(context).uiImportColdWallet,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 15),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          SizedBox(height: AppLayout.scaled(context, 4)),
                          Text(
                            Language.of(context).walletOnlyThePublicKey,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 12),
                              height: 1.45,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 单行钱包卡片（横向布局）： / Single-line wallet card (horizontal layout):
/// 左侧 46×46 钱包图标(冷热分色) → 中间钱包名（默认标记紧邻名称右上侧）+ 千分位余额 → / Left 46×46 wallet icon (hot and cold color separation) → middle wallet name (the default mark is adjacent to the upper right side of the name) + thousandth balance →
/// 右侧三点菜单（重命名 / 删除）。 / Three-point menu on the right (rename / delete).
///
/// 整卡 InkWell 点击进入钱包详情；菜单按钮内嵌 PopupMenuButton， / Click the whole card InkWell to enter the wallet details; the menu button is embedded in PopupMenuButton,
/// Flutter 默认会拦截 tap 事件，不会冒泡触发整卡 onTap。 / Flutter will intercept the tap event by default and will not bubble to trigger the whole card onTap.
///
/// 仅供 wallet_page 自己使用,通过 `@visibleForTesting` / Only for wallet_page's own use, through `@visibleForTesting`
/// 暴露给 widget 测试。其他模块禁止直接引用。 / Expose to widget for testing. Direct reference is prohibited for other modules.
@visibleForTesting
class WalletListTile extends StatelessWidget {
  const WalletListTile({
    super.key,
    required this.wallet,
    this.diagnostic,
    required this.walletName,
    this.balanceFen,
    this.balanceState,
    required this.showActions,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
    this.isIdentityWallet = false,
    this.isDefault = false,
    this.isBroken = false,
    this.actionsEnabled = true,
  });

  final CitizenWalletStateAccount? wallet;
  final CitizenWalletDiagnostic? diagnostic;
  final String walletName;

  /// 固定布局测试的注入值；正式卡片只绑定 wallet 共享状态。 / Fixed the injection value of the layout test; the official card only binds the wallet shared state.
  final BigInt? balanceFen;
  final CitizenBalanceState<CitizenAccountBalance>? balanceState;

  /// 选择模式下隐藏右侧菜单（避免误操作）。 / Hide the right menu in the selection mode (to avoid misoperation).
  final bool showActions;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  /// 是否为链上唯一公民身份绑定的钱包。 / Whether it is the only wallet bound to citizenship on the chain.
  final bool isIdentityWallet;

  /// 账户级统一顺序第一项；它等于本机当前默认用户。 / The first item of account-level unified order; it is equal to the current default user of the machine.
  final bool isDefault;

  /// account_id、CC58 或签名模式损坏：不显示余额，改显警示，点击进入严格重标确认。 / account_id, CC58 or signature mode damage: the balance is not displayed, the warning is changed, and click to enter the strict re-marking confirmation.
  final bool isBroken;

  /// 删除/默认账户变更期间禁用菜单，禁止第二条写路径并发启动。 / Disable the menu during deletion or default-account changes; never start a second concurrent write path.
  final bool actionsEnabled;

  @override
  Widget build(BuildContext context) {
    final state = balanceState;
    if (state != null) {
      return ListenableBuilder(
        listenable: state,
        builder: (context, _) => _build(context),
      );
    }
    return _build(context);
  }

  Widget _build(BuildContext context) {
    // 钱包图标按冷热区分配色：热钱包红色，冷钱包蓝色。 / The wallet icon is colored according to hot and cold: hot wallet red, cold wallet blue.
    final isHot =
        (wallet?.signMode ?? diagnostic?.signMode) == CitizenWalletSignMode.hot;
    final iconBg = isHot
        ? AppTheme.danger.withAlpha(20)
        : AppTheme.info.withAlpha(20);
    final iconColor = isHot ? AppTheme.danger : AppTheme.info;
    // 固定语义标识只区分冷热入口，不含账户、钱包名称或金额。 / The fixed semantic logo only distinguishes between hot and cold entrances, and does not include the account, wallet name or amount.
    return Semantics(
      identifier: isHot ? 'wallet-hot-row' : 'wallet-cold-row',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: onTap,
          child: Container(
            padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
            decoration: AppTheme.cardDecoration(radius: AppTheme.radiusMd),
            child: Row(
              children: [
                // 左：46×46 钱包图标（按冷热分色） / Left: 46×46 wallet icon (color by hot and cold)
                Container(
                  width: AppLayout.scaled(context, 46),
                  height: AppLayout.scaled(context, 46),
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                  child: Icon(
                    Icons.account_balance_wallet_rounded,
                    color: iconColor,
                    size: AppLayout.scaled(context, 24),
                  ),
                ),
                SizedBox(width: AppLayout.scaled(context, 12)),
                // 中：钱包名 + 千分位余额 / Middle: wallet name + thousandth-digit balance
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              walletName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppLayout.scaled(context, 18),
                                fontWeight: FontWeight.w600,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                          if (isDefault) ...[
                            SizedBox(width: AppLayout.scaled(context, 4)),
                            Transform.translate(
                              offset: Offset(0, -AppLayout.scaled(context, 3)),
                              child: const _DefaultAccountLabel(),
                            ),
                          ],
                        ],
                      ),
                      SizedBox(height: AppLayout.scaled(context, 4)),
                      // 坏行的余额没有意义（读不到身份就对不上链），改显警示。 / The balance of the bad line is meaningless (if you can't read the identity, it won't match the chain), and the warning will be changed.
                      if (isBroken)
                        Text(
                          Language.of(context).uiWalletDataIsAbnormal,
                          maxLines: 2,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 13),
                            color: AppTheme.warning,
                          ),
                        )
                      else
                        Semantics(
                          identifier: 'wallet-balance',
                          child: Text(
                            balanceState?.value != null
                                ? formatFen(balanceState!.value!.freeFen)
                                : balanceFen != null
                                ? formatFen(balanceFen!)
                                : '—',
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 13),
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (isIdentityWallet) ...[
                  SizedBox(width: AppLayout.scaled(context, 8)),
                  const _WalletBadge(label: '身份钱包', icon: Icons.verified),
                ],
                // 右：三点菜单（仅非选择模式） / Right: Three-point menu (non-select mode only)
                if (showActions) ...[
                  SizedBox(width: AppLayout.scaled(context, 4)),
                  PopupMenuButton<String>(
                    enabled: actionsEnabled,
                    icon: Icon(
                      Icons.more_vert,
                      color: AppTheme.textTertiary,
                      size: AppLayout.scaled(context, 20),
                    ),
                    onSelected: (v) {
                      switch (v) {
                        case 'rename':
                          onRename();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text(Language.of(context).uiRename),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          Language.of(context).uiDeleteWallet,
                          style: TextStyle(color: AppTheme.danger),
                        ),
                      ),
                    ],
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

class _WalletBadge extends StatelessWidget {
  const _WalletBadge({required this.label, this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 8),
        vertical: AppLayout.scaled(context, 3),
      ),
      decoration: BoxDecoration(
        color: AppTheme.primary.withAlpha(24),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: AppLayout.scaled(context, 12),
              color: AppTheme.primary,
            ),
            SizedBox(width: AppLayout.scaled(context, 3)),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11),
              fontWeight: FontWeight.w600,
              color: AppTheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// 默认账户的纯文字标记：无人物图标、胶囊、内边距和点击占位。 / Pure text tags for default accounts: no character icons, capsules, inner margins and clicks.
class _DefaultAccountLabel extends StatelessWidget {
  const _DefaultAccountLabel();

  @override
  Widget build(BuildContext context) {
    // 标记属于名称行，只负责展示，不占用任何独立点击区域。 / The tag belongs to the name line, which is only responsible for display and does not occupy any independent click area.
    return IgnorePointer(
      child: Text(
        Language.of(context).uiDefault,
        maxLines: 1,
        style: TextStyle(
          fontSize: AppLayout.scaled(context, 11),
          height: 1,
          fontWeight: FontWeight.w600,
          color: AppTheme.primary,
        ),
      ),
    );
  }
}

/// 单行账户卡片：唯一热钱包下某个 `//index` 账户。 / Single-line account card: a `//index` account under the unique hot wallet.
///
/// 左侧红色钱包图标 → 账户名（默认标记紧邻名称右上侧）+ 链上余额 → 身份徽标（如有）→ / Red wallet icon on the left → account name (default mark next to the upper right of the name) + on-chain balance → identity logo (if any) →
/// 竖三点。整卡点击进入账户详情；扫一扫收进菜单并锁定当前账户。 / Vertical three points. Click the whole card to enter the account details; scan the menu and pinned the current account.
///
/// 仅供 wallet_page 自己使用，通过 `@visibleForTesting` 暴露给 widget 测试。 / Only for wallet_page's own use, exposed to widget testing through `@visibleForTesting`.
@visibleForTesting
class WalletAccountTile extends StatelessWidget {
  const WalletAccountTile({
    super.key,
    required this.account,
    this.balanceState,
    required this.onTap,
    required this.onScan,
    required this.onRename,
    required this.onDelete,
    this.isIdentity = false,
    this.isDefault = false,
    this.actionsEnabled = true,
    this.showActions = true,
  });

  final CitizenWalletStateAccount account;
  final CitizenBalanceState<CitizenAccountBalance>? balanceState;
  final VoidCallback onTap;
  final VoidCallback onScan;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  /// 链上唯一公民身份绑定的账户。 / The only account bound by citizenship on the chain.
  final bool isIdentity;

  /// 账户级统一顺序第一项；只表示当前默认用户，不表示 CID 发生换绑。 / The first item of the account-level unified order; it only indicates the current default user, and does not mean that CID has been changed.
  final bool isDefault;

  /// 删除/默认账户变更期间禁用菜单，禁止扫码、重命名或另一条删除路径启动。 / Delete/disable the menu during the default account change, and prohibit scanning, renaming or starting another deletion path.
  final bool actionsEnabled;
  final bool showActions;

  @override
  Widget build(BuildContext context) {
    final state = balanceState;
    if (state != null) {
      return ListenableBuilder(
        listenable: state,
        builder: (context, _) => _build(context),
      );
    }
    return _build(context);
  }

  Widget _build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          decoration: AppTheme.cardDecoration(radius: AppTheme.radiusMd),
          child: Row(
            children: [
              Container(
                width: AppLayout.scaled(context, 46),
                height: AppLayout.scaled(context, 46),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppTheme.danger.withAlpha(20),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Icon(
                  Icons.account_balance_wallet_rounded,
                  key: const ValueKey('wallet-hot-account-icon'),
                  size: AppLayout.scaled(context, 24),
                  color: AppTheme.danger,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            account.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 18),
                              fontWeight: FontWeight.w600,
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                        if (isDefault) ...[
                          SizedBox(width: AppLayout.scaled(context, 4)),
                          Transform.translate(
                            offset: Offset(0, -AppLayout.scaled(context, 3)),
                            child: const _DefaultAccountLabel(),
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: AppLayout.scaled(context, 4)),
                    Semantics(
                      identifier: 'wallet-balance',
                      child: Text(
                        balanceState?.value != null
                            ? formatFen(balanceState!.value!.freeFen)
                            : '—',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (isIdentity) ...[
                SizedBox(width: AppLayout.scaled(context, 8)),
                const _WalletBadge(label: '身份钱包', icon: Icons.verified),
              ],
              if (showActions)
                PopupMenuButton<String>(
                  enabled: actionsEnabled,
                  tooltip: '账户操作',
                  icon: Icon(
                    Icons.more_vert,
                    size: AppLayout.scaled(context, 20),
                    color: AppTheme.textTertiary,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'scan':
                        onScan();
                      case 'account_code':
                        unawaited(
                          showWalletQrDialog(
                            context,
                            accountId: account.accountId,
                            accountName: account.name,
                          ),
                        );
                      case 'rename':
                        onRename();
                      case 'delete':
                        onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'scan',
                      child: Row(
                        children: [
                          SvgPicture.asset(
                            'packages/citizen_assets/icons/scan-line.svg',
                            width: AppLayout.scaled(context, 18),
                            height: AppLayout.scaled(context, 18),
                            colorFilter: const ColorFilter.mode(
                              AppTheme.textSecondary,
                              BlendMode.srcIn,
                            ),
                          ),
                          SizedBox(width: AppLayout.scaled(context, 10)),
                          Text(Language.of(context).uiScanAQrCode),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'account_code',
                      child: Row(
                        children: [
                          Icon(
                            Icons.qr_code,
                            size: AppLayout.scaled(context, 18),
                            color: AppTheme.textSecondary,
                          ),
                          SizedBox(width: AppLayout.scaled(context, 10)),
                          Flexible(
                            child: Text(Language.of(context).walletAccountQr),
                          ),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'rename',
                      child: Row(
                        children: [
                          Icon(
                            Icons.edit_outlined,
                            size: AppLayout.scaled(context, 18),
                            color: AppTheme.textSecondary,
                          ),
                          SizedBox(width: AppLayout.scaled(context, 10)),
                          Text(Language.of(context).uiRename),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_outline,
                            size: AppLayout.scaled(context, 18),
                            color: AppTheme.danger,
                          ),
                          SizedBox(width: AppLayout.scaled(context, 10)),
                          Text(
                            account.accountIndex == 0
                                ? Language.of(context).uiDeleteWallet
                                : Language.of(context).deleteAccount,
                            style: const TextStyle(color: AppTheme.danger),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class WalletDetailPage extends StatefulWidget {
  const WalletDetailPage({
    super.key,
    required this.wallet,
    required this.walletName,
  });

  final CitizenWalletStateAccount wallet;
  final String walletName;

  @override
  State<WalletDetailPage> createState() => _WalletDetailPageState();
}

class _WalletDetailPageState extends State<WalletDetailPage>
    with
        TxAutoRefreshMixin<WalletDetailPage>,
        WidgetsBindingObserver,
        WalletPrivateDisplay<WalletDetailPage> {
  List<wallet_store.Entry> _recentRecords = const [];

  /// 此 key 仅用于链下清算行操作卡，链上余额由 SDK 管理。 / This key is only used for off-chain liquidation bank operation cards, and the on-chain balance is managed by SDK.
  final GlobalKey<WalletActionCardState> _actionCardKey =
      GlobalKey<WalletActionCardState>();

  /// 整页下拉刷新: / Pull down to refresh the whole page:
  /// - 链上余额:调用 SDK 统一读取入口 / - On-chain balance: call SDK unified reading entrance
  /// - 交易记录：复用唯一历史同步及本地列表重载。 / - Transaction record: reuse unique historical synchronization and local list overload.
  /// - 清算行余额:通过 WalletActionCard 读取当前绑定清算行节点余额。 / - Clearing line balance: Read the current bound clearing line node balance through WalletActionCard.
  Future<void> _onPullRefresh() async {
    await Future.wait<void>([
      Future(() async {
        try {
          await _actionCardKey.currentState?.refresh();
        } catch (_) {
          // 清算行节点可能暂不可达,动作卡内部会展示节点不可达。 / The clearing line node may be unreachable for the time being, and the action card will show that the node is unreachable.
        }
      }),
      refreshTxHistory(),
    ]);
  }

  @override
  void dispose() {
    unawaited(
      stopTxAutoRefresh().catchError((Object error, StackTrace stackTrace) {
        AppLog.d('[Wallet] 交易 watcher 停止失败: $error\n$stackTrace');
      }),
    );
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadRecentRecords();
    startTxAutoRefresh(widget.wallet.accountId);
  }

  @override
  void onTopupRecordChanged(TopupChange change) {
    setState(() => _recentRecords = change.apply(_recentRecords, limit: 5));
  }

  Future<void> _loadRecentRecords() async {
    try {
      final records = await LocalTxStore.queryRecentByAccountId(
        widget.wallet.accountId,
        limit: 5,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _recentRecords = records;
      });
    } catch (_) {
      // 加载失败静默忽略，钱包详情页仍可正常使用 / If the loading fails, ignore it silently, and the wallet details page can still be used normally.
    }
  }

  @override
  Future<void> onTxRecordsChanged() => _loadRecentRecords();

  Future<void> _onMenuAction(String action) async {
    switch (action) {
      case 'scan_sign':
        await context.read<ScanDispatch>().openScanDispatchFlow(
          context: context,
          paymentWallet: widget.wallet,
          signingAccount: widget.wallet,
        );
      case 'clearing_bank':
        // 清算行设置尚未上线，冷热钱包统一只显示占位提示。 / The setting of the clearing bank has not been launched yet, and the hot and cold wallet only displays the place-occupying prompt.
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).uiComingSoon)),
        );
      case 'seed':
        await revealPrivateKey(widget.wallet.accountId, wallet: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 不拦截普通路由返回；iOS 左边缘手势、Android 系统返回和 AppBar 返回 / Do not intercept ordinary route return; iOS left edge gesture, Android system return and AppBar return
    // 都走同一 Navigator 路径，上一页在路由完成后统一刷新钱包列表。 / They all follow the same Navigator path, and the previous page refreshes the wallet list after the routing is completed.
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiWalletDetails),
        centerTitle: true,
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: _onMenuAction,
            itemBuilder: (_) => [
              if (widget.wallet.signMode == CitizenWalletSignMode.hot)
                PopupMenuItem(
                  value: 'scan_sign',
                  child: Text(Language.of(context).uiScanAQrCode),
                ),
              PopupMenuItem(
                value: 'clearing_bank',
                child: Text(Language.of(context).uiClearingBank),
              ),
              if (widget.wallet.signMode == CitizenWalletSignMode.hot)
                PopupMenuItem(
                  value: 'seed',
                  child: Text(Language.of(context).walletViewPrivateKey),
                ),
            ],
          ),
        ],
      ),
      body: WalletDetailBody(
        account: widget.wallet,
        name: widget.walletName,
        onRefresh: _onPullRefresh,
        actionKey: _actionCardKey,
        records: _recentRecords,
      ),
    );
  }
}

class WalletIconOption {
  const WalletIconOption({
    required this.key,
    required this.label,
    required this.icon,
  });

  final String key;
  final String label;
  final IconData icon;
}

class WalletIconRegistry {
  static const List<WalletIconOption> options = [
    WalletIconOption(
      key: 'wallet',
      label: '钱包',
      icon: Icons.account_balance_wallet_outlined,
    ),
    WalletIconOption(key: 'shield', label: '盾牌', icon: Icons.shield_outlined),
    WalletIconOption(key: 'star', label: '星标', icon: Icons.star_border),
    WalletIconOption(key: 'leaf', label: '树叶', icon: Icons.eco_outlined),
    WalletIconOption(key: 'key', label: '钥匙', icon: Icons.vpn_key_outlined),
    WalletIconOption(
      key: 'safe',
      label: '保险箱',
      icon: Icons.inventory_2_outlined,
    ),
  ];

  static IconData iconFor(String key) {
    for (final option in options) {
      if (option.key == key) {
        return option.icon;
      }
    }
    return Icons.account_balance_wallet_outlined;
  }
}

// 展示账户详情并通过SDK受控资源查看和清理私钥。 / Display account details and view and clean up private key through SDK controlled resources.

/// 两个钱包入口共用私钥显示，真实认证、撤销和字节清零由 SDK 资源负责。 / The two wallet entrances share the private key display, and the SDK resource is responsible for real authentication, revocation and byte zeroing.
mixin WalletPrivateDisplay<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  bool _screenshotGuardActive = false;
  bool _privateOpening = false;
  bool _privateRevoked = false;
  bool _privateViewTimedOut = false;
  CitizenSdkPrivateKey? _privateKeyResource;
  DialogRoute<void>? _privateKeyRoute;
  DialogRoute<void>? _privateKeyCodeRoute;
  VoidCallback? _clearPrivateText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privateRevoked = true;
    // 页面销毁期间不重入 Navigator，只移除本次敏感窗口。 / Do not re-enter Navigator during page destruction, and only remove this sensitive window.
    scheduleMicrotask(_dismissPrivateDisplay);
    final resource = _privateKeyResource;
    if (resource != null) unawaited(resource.close().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> revealPrivateKey(String accountId, {bool wallet = false}) async {
    if (_privateOpening || _privateKeyResource != null || !mounted) return;
    _privateOpening = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(Language.of(context).walletViewPrivateKey),
        content: Text(
          wallet
              ? Language.of(context).anyoneWhoObtainsThis
              : Language.of(context).anyoneWhoObtainsThis110,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(Language.of(context).uiView),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      _privateOpening = false;
      return;
    }
    _privateRevoked = false;
    CitizenSdkPrivateKey? resource;
    String? key;
    try {
      final sdk = context.read<CitizenSdk>();
      resource = await sdk.openPrivateKey(accountId);
      if (!mounted || _privateRevoked) return;
      final owned = resource;
      _privateKeyResource = owned;
      _clearPrivateText = () {
        key = null;
      };
      unawaited(
        owned.closed.then<void>((_) {
          if (identical(_privateKeyResource, owned)) {
            _privateRevoked = true;
            _dismissPrivateDisplay();
            unawaited(_releasePrivateGuard());
            _privateKeyResource = null;
          }
        }),
      );
      if (!mounted) return;
      if (!_screenshotGuardActive) {
        _screenshotGuardActive = true;
        await ScreenshotGuard.enable();
        if (!mounted) return;
      }
      if (_privateRevoked) return;
      final bytes = await resource.reveal();
      if (!mounted || _privateRevoked) return;
      // 这里只做原私钥文本的十六进制呈现，不派生、签名或持久化。 / Here, only the hexadecimal presentation of the original private key text is not derived, signed or persistent.
      key =
          '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
      final navigator = Navigator.of(context, rootNavigator: true);
      final dialog = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: Text(Language.of(dialogContext).walletPrivateKey),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(AppLayout.scaledValue(14)),
                decoration: BoxDecoration(
                  color: AppTheme.danger.withAlpha(15),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  border: Border.all(color: AppTheme.danger.withAlpha(40)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      key ?? '',
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(13),
                        fontFamily: 'monospace',
                        color: AppTheme.textPrimary,
                        height: 1.6,
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: IconButton(
                        tooltip: Language.of(
                          dialogContext,
                        ).walletPrivateKeyCode,
                        icon: const Icon(Icons.qr_code_rounded, size: 18),
                        onPressed: () {
                          final value = key;
                          if (value != null) {
                            unawaited(
                              _showPrivateKeyCode(dialogContext, sdk, value),
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: AppLayout.scaledValue(10)),
              Text(
                Language.of(dialogContext).walletPrivateKeyCodeWarning,
                style: TextStyle(
                  color: AppTheme.danger,
                  fontSize: AppLayout.scaledValue(12),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                MaterialLocalizations.of(dialogContext).closeButtonLabel,
              ),
            ),
          ],
        ),
      );
      _privateKeyRoute = dialog;
      await navigator.push(dialog);
      await dialog.completed;
    } on CitizenSdkException catch (e) {
      if (!mounted) return;
      if (e.method == 'privateKeyReveal' &&
          e.code == CitizenSdkErrorCode.timeout) {
        // SDK可以先通知关闭，再返回查看错误。超时提示留到页面恢复可见时显示。
        _privateViewTimedOut = true;
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          _showPrivateViewTimeout();
        }
        return;
      }
      if (_privateRevoked || e.code == CitizenSdkErrorCode.cancelled) {
        return;
      }
      final language = Language.of(context);
      final message =
          e.method == 'openPrivateKey' && e.code == CitizenSdkErrorCode.conflict
          ? language.uiTheOperationIsTemporarily
          : language.verificationFailed(e.message);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).verificationFailed(e.toString())),
        ),
      );
    } finally {
      _dismissPrivateDisplay();
      key = null;
      _clearPrivateText = null;
      var drained = false;
      try {
        await resource?.close();
        drained = true;
        await _releasePrivateGuard();
      } finally {
        // 控制调用失败时仍保留终态回调的归属，真实排空后才能归还隐私保护引用。 / When the control call fails, the ownership of the final callback is still retained, and the privacy protection reference can only be returned after the real emptying.
        if (drained && identical(_privateKeyResource, resource)) {
          _privateKeyResource = null;
        }
        _privateOpening = false;
      }
    }
  }

  Future<void> _showPrivateKeyCode(
    BuildContext dialogContext,
    CitizenSdk sdk,
    String privateKey,
  ) async {
    if (_privateRevoked || _privateKeyCodeRoute != null) return;
    final navigator = Navigator.of(dialogContext);
    final route = DialogRoute<void>(
      context: dialogContext,
      barrierDismissible: false,
      themes: InheritedTheme.capture(
        from: dialogContext,
        to: navigator.context,
      ),
      builder: (context) {
        final size = (MediaQuery.sizeOf(context).height * .55)
            .clamp(120.0, 240.0)
            .toDouble();
        return AlertDialog(
          scrollable: true,
          title: Text(Language.of(context).walletPrivateKeyCode),
          content: SizedBox.square(
            dimension: size,
            child: AppQrImage(
              qr: sdk,
              data: 'citizen-private-key:v1:$privateKey',
              size: size,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => navigator.pop(),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        );
      },
    );
    _privateKeyCodeRoute = route;
    await navigator.push(route);
    await route.completed;
    if (identical(_privateKeyCodeRoute, route)) _privateKeyCodeRoute = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // OS认证尚未交付秘密时允许其临时失焦；已显示的私钥或真正后台必须关闭。 / OS authentication is allowed to temporarily defocus when the secret has not been delivered; the displayed private key or the real background must be turned off.
    if (state == AppLifecycleState.resumed) {
      _showPrivateViewTimeout();
      return;
    }
    if (state == AppLifecycleState.inactive && _privateKeyRoute == null) return;
    _privateRevoked = true;
    _dismissPrivateDisplay();
    final resource = _privateKeyResource;
    if (resource != null) unawaited(resource.close().catchError((Object _) {}));
  }

  void _showPrivateViewTimeout() {
    if (!_privateViewTimedOut || !mounted) return;
    _privateViewTimedOut = false;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('私钥查看超时，请重试')));
  }

  void _dismissPrivateDisplay() {
    final codeRoute = _privateKeyCodeRoute;
    _privateKeyCodeRoute = null;
    if (codeRoute != null && codeRoute.isActive) {
      codeRoute.navigator?.removeRoute(codeRoute);
    }
    final route = _privateKeyRoute;
    _privateKeyRoute = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    _clearPrivateText?.call();
  }

  Future<void> _releasePrivateGuard() async {
    if (_screenshotGuardActive) {
      _screenshotGuardActive = false;
      await ScreenshotGuard.disable();
    }
  }
}

/// 账户详情（Lv3）：单个 `//index` 账户 = 单钱包多账户下「以前的钱包详情」。 / Account details (Lv3): Single `//index` account = "previous wallet details" under multiple accounts of a single wallet.
///
/// 承载该账户的全部钱包功能，一律按 `account_id` 键控： / All the wallet functions that carry the account are controlled by pressing `account_id`:
/// - USDT充值 / USDC充值 / 零钱包（[WalletActionCard]，链下清算行零钱包按账户独立绑定）； / - USDT recharge / USDC recharge / coin purse ([WalletActionCard], under-chain clearing bank coin purse is bound independently according to the account);
/// - 清算行菜单当前只显示“暂未上线，敬请期待”，不进入尚未完成的设置页； / - The clearing line menu currently only shows "Not online for the time being, please look forward to it" and does not enter the unfinished setting page;
/// - 交易记录（[TransactionHistoryPage]，按账户 `account_id` 查询）； / - Transaction record ([TransactionHistoryPage], query by account `account_id`);
/// - 顶部展示账户名称、链上余额与转账/收款；收款弹窗展示账户地址和固定k=5账户码。 / The header shows the account name, on-chain balance and transfer/receive actions; the receive dialog displays its address and fixed k=5 account code.
/// - AppBar 菜单保留原私钥警告与显示框；SDK负责真实认证与短时资源，页面只呈现。 / - The AppBar menu retains the original private key warning and display box; SDK is responsible for real authentication and short-time resources, and the page is only displayed.
///
/// 追加账户不在本页：收在「我的钱包」列表右上角「＋」的「添加下一个账户 / 添加指定账户」。 / Additional accounts are not on this page: "Add Next Account / Add Designated Account" in the upper right corner of the "My Wallet" list.
class AccountDetailPage extends StatefulWidget {
  const AccountDetailPage({super.key, required this.account});

  final CitizenWalletStateAccount account;

  @override
  State<AccountDetailPage> createState() => _AccountDetailPageState();
}

class _AccountDetailPageState extends State<AccountDetailPage>
    with
        TxAutoRefreshMixin<AccountDetailPage>,
        WidgetsBindingObserver,
        WalletPrivateDisplay<AccountDetailPage> {
  /// 双币充值/零钱包动作卡:下拉刷新时通过此 key 触发清算行余额重查。 / Dual-currency recharge/coin purse action card: when pulling down and refreshing, this key triggers the balance of the clearing line to recheck.
  final GlobalKey<WalletActionCardState> _actionCardKey =
      GlobalKey<WalletActionCardState>();

  /// 该账户最近交易记录(最多 5 条),按 `account_id` 查询。 / The account has a recent transaction record (up to 5), and press `account_id` to query.
  List<wallet_store.Entry> _recentRecords = const [];

  @override
  void initState() {
    super.initState();
    // 初始化加载最近交易记录；之后由 SDK history/finalized 业务投影触发响应式重刷。 / Initialize and load the latest transaction record; then the SDK history/finalized business projection triggers the responsive reflash.
    // (不重复启动监听、不劫持全局回调)。 / (Do not repeat the start of monitoring, do not hijack the global callback).
    _loadRecentRecords();
    startTxAutoRefresh(widget.account.accountId);
  }

  @override
  Future<void> onTxRecordsChanged() => _loadRecentRecords();

  @override
  void dispose() {
    unawaited(
      stopTxAutoRefresh().catchError((Object error, StackTrace stackTrace) {
        AppLog.d('[Wallet] 账户详情 watcher 停止失败: $error\n$stackTrace');
      }),
    );
    super.dispose();
  }

  @override
  void onTopupRecordChanged(TopupChange change) {
    setState(() => _recentRecords = change.apply(_recentRecords, limit: 5));
  }

  Future<void> _loadRecentRecords() async {
    try {
      final records = await LocalTxStore.queryRecentByAccountId(
        widget.account.accountId,
        limit: 5,
      );
      if (!mounted) return;
      setState(() => _recentRecords = records);
    } catch (_) {
      // 加载失败静默忽略,账户详情其余功能不受影响。 / If the loading fails, ignore it silently, and the rest of the functions of the account details will not be affected.
    }
  }

  /// 下拉刷新:清算行余额卡 + 最近交易记录。 / Pull down to refresh: clearing bank balance card + recent transaction record.
  Future<void> _onPullRefresh() async {
    await Future.wait<void>([
      Future(() async {
        try {
          await _actionCardKey.currentState?.refresh();
        } catch (_) {
          // 清算行节点可能暂不可达,动作卡内部会展示节点不可达。 / The clearing line node may be unreachable for the time being, and the action card will show that the node is unreachable.
        }
      }),
      refreshTxHistory(),
    ]);
  }

  /// 清算行设置尚未上线；入口保留产品位置，但不得进入未完成页面。 / The clearing line setting has not been launched yet; the product location is retained at the entrance, but the incomplete page is not allowed.
  void _showClearingBankUnavailable() {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(Language.of(context).uiComingSoon)));
  }

  Future<void> _onMenuAction(String action) async {
    switch (action) {
      case 'clearing_bank':
        _showClearingBankUnavailable();
      case 'private_key':
        await revealPrivateKey(widget.account.accountId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    // 普通详情页交给路由自身处理返回，保留 iOS 左边缘交互式返回手势。 / The general details page is left to the route itself for processing and return, and the interactive return gesture on the left edge of iOS is retained.
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).accountDetails),
        centerTitle: true,
        actions: [
          PopupMenuButton<String>(
            tooltip: '账户操作',
            icon: const Icon(Icons.more_vert),
            onSelected: _onMenuAction,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'clearing_bank',
                child: Row(
                  children: [
                    Icon(
                      Icons.account_balance_outlined,
                      size: AppLayout.scaled(context, 18),
                      color: AppTheme.textSecondary,
                    ),
                    SizedBox(width: AppLayout.scaled(context, 10)),
                    Text(Language.of(context).uiClearingBank),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'private_key',
                child: Row(
                  children: [
                    Icon(
                      Icons.key_outlined,
                      size: AppLayout.scaled(context, 18),
                      color: AppTheme.textSecondary,
                    ),
                    SizedBox(width: AppLayout.scaled(context, 10)),
                    Text(Language.of(context).walletViewPrivateKey),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: WalletDetailBody(
        account: account,
        name: account.name,
        onRefresh: _onPullRefresh,
        actionKey: _actionCardKey,
        records: _recentRecords,
      ),
    );
  }
}

// 采集下一个或指定派生序号，调用SDK批量追加账户。 / Collect the next or specified derived serial number, and call the SDK to add accounts in batches.

/// 「添加账户」两模式：下一个序号 / 指定序号。 / Two modes of "Add Account": next serial number / specified serial number.
enum AddAccountMode { next, specify }

/// 弹出「添加账户」底部面板；成功追加返回 `true`，否则返回 `null`。 / Pop up the bottom panel of "Add Account"; successfully add and return `true`, otherwise return `null`.
///
/// [mode] 固定本次添加口径：`next`=添加下一个账户；`specify`=添加指定账户。 / [Mode] Fix the caliber of this addition: `next`=add the next account; `specify`=add the designated account.
/// 由「添加账户」底部菜单指定序号模式与签名方式，面板内不再切换。 / Specify the serial number mode and signature method from the bottom menu of "Add Account", and there will be no more switching in the panel.
Future<bool?> showAddAccountSheet(
  BuildContext context, {
  required String masterId,
  required AddAccountMode mode,
  CitizenAccountDerivation? derivation,
  CitizenSdkOperation<CitizenWalletProfile> Function({
    required String mnemonic,
    String password,
    CitizenAccountDerivation? derivation,
  })?
  addNextAccount,
  CitizenSdkOperation<CitizenWalletProfile> Function({
    required String mnemonic,
    String password,
    CitizenAccountDerivation? derivation,
    required List<int> indices,
  })?
  addAccounts,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (_) => AddAccountSheet(
      masterId: masterId,
      mode: mode,
      derivation: derivation,
      addNextAccount: addNextAccount,
      addAccounts: addAccounts,
    ),
  );
}

/// 无根多账户追加面板：录入本钱包助记词与可选 password →（按固定 [mode]）添加账户。 / Rootless multi-account addition panel: enter the wallet mnemonic phrase and optional password → (press fixed [mode]) to add accounts.
///
/// 无根设备不保存助记词或 password，追加账户须重新录入；[CitizenSdk.addAccounts] / Non-rooted devices do not save mnemonic phrase or password, and additional accounts must be re-entered; [CitizenSdk.addAccounts]
/// SDK在真实操作门内核对输入归属当前唯一热钱包；[masterId]只标识原面板的展示上下文。 / SDK belongs to the current unique hot wallet in the real operation door kernel; [masterId] only identifies the display context of the original panel.
class AddAccountSheet extends StatefulWidget {
  const AddAccountSheet({
    super.key,
    required this.masterId,
    required this.mode,
    this.derivation,
    this.addNextAccount,
    this.addAccounts,
  });

  final CitizenSdkOperation<CitizenWalletProfile> Function({
    required String mnemonic,
    String password,
    CitizenAccountDerivation? derivation,
  })?
  addNextAccount;
  final CitizenSdkOperation<CitizenWalletProfile> Function({
    required String mnemonic,
    String password,
    CitizenAccountDerivation? derivation,
    required List<int> indices,
  })?
  addAccounts;

  final String masterId;
  final CitizenAccountDerivation? derivation;

  /// 固定的添加模式，由底部菜单指定，面板内不再切换。 / The fixed addition mode is specified by the bottom menu, and there is no more switching in the panel.
  final AddAccountMode mode;

  @override
  State<AddAccountSheet> createState() => _AddAccountSheetState();
}

class _AddAccountSheetState extends State<AddAccountSheet> {
  CitizenSdk get _wallet => context.read<CitizenSdk>();
  final TextEditingController _mnemonicController = TextEditingController();
  final TextEditingController _indexController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool _submitting = false;
  String? _error;
  CitizenSdkOperation<CitizenWalletProfile>? _operation;

  @override
  void initState() {
    super.initState();
    // 面板承载助记词与可选钱包密码，整个显示周期都禁止截屏和录屏。 / The panel carries mnemonic phrase and optional wallet password, and screenshots and screen recording are prohibited throughout the display cycle.
    unawaited(ScreenshotGuard.enable());
  }

  @override
  void dispose() {
    final operation = _operation;
    if (operation != null) {
      unawaited(
        operation.cancel().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
    unawaited(ScreenshotGuard.disable());
    _mnemonicController.clear();
    _indexController.clear();
    _passwordController.clear();
    _mnemonicController.dispose();
    _indexController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  String _describeError(Object error) {
    // 展示稳定中文类别，不把原生金库描述或调用细节直接交给用户。 / Display stable Chinese categories, and do not give the native vault description or call details directly to the user.
    if (error is CitizenSdkException) {
      return switch (error.code) {
        CitizenSdkErrorCode.keyInvalidated => '钱包安全密钥不可用，无法添加账户',
        CitizenSdkErrorCode.authenticationCancelled ||
        CitizenSdkErrorCode.cancelled => '已取消添加账户',
        CitizenSdkErrorCode.authenticationRequired =>
          '请完成设备认证，并确认助记词和钱包密码属于当前钱包',
        CitizenSdkErrorCode.invalidArgument => '请检查助记词、钱包密码和账户序号',
        CitizenSdkErrorCode.conflict => '钱包状态已变化，请重新打开添加账户',
        CitizenSdkErrorCode.busy => '钱包正在处理其他操作，请稍后重试',
        CitizenSdkErrorCode.storage => '账户保存失败，请重试',
        _ => '添加账户失败，请重试',
      };
    }
    return '添加账户失败，请重试';
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final mnemonic = _mnemonicController.text;
      final password = _passwordController.text;
      await validateWalletPasswordInput(context, password);
      if (!mounted) return;
      final refresh = walletRefreshRequester(context);
      CitizenWalletProfile profile;
      if (widget.mode == AddAccountMode.next) {
        final operation = (widget.addNextAccount ?? _wallet.addNextAccount)(
          mnemonic: mnemonic,
          password: password,
          derivation: widget.derivation,
        );
        _operation = operation;
        profile = await operation.result;
      } else {
        final parsed = CitizenWalletAccountIndices.parse(_indexController.text);
        if (parsed.indices == null || parsed.indices!.isEmpty) {
          setState(
            () => _error = parsed.invalidToken == null
                ? '请输入至少一个账户序号'
                : '序号必须是数字：${parsed.invalidToken}',
          );
          return;
        }
        final operation = (widget.addAccounts ?? _wallet.addAccounts)(
          mnemonic: mnemonic,
          indices: parsed.indices!,
          password: password,
          derivation: widget.derivation,
        );
        _operation = operation;
        profile = await operation.result;
      }
      refresh(profile.accounts.map((account) => account.accountId));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _describeError(e));
    } finally {
      _operation = null;
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final accountType = switch (widget.derivation ??
        CitizenSdk.defaultAccountDerivation) {
      CitizenAccountDerivation.sr25519 => '经典账户',
      CitizenAccountDerivation.mldsa65 => '量子账户',
    };
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: AppLayout.scaled(context, 36),
                  height: AppLayout.scaled(context, 4),
                  margin: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 16),
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.textTertiary,
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(2),
                    ),
                  ),
                ),
              ),
              Text(
                widget.mode == AddAccountMode.next
                    ? Language.of(context).addTheNext((accountType).toString())
                    : Language.of(
                        context,
                      ).addASpecific((accountType).toString()),
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 17),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 6)),
              Text(
                Language.of(context).walletARootlessDeviceStores,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 12),
                  color: AppTheme.textSecondary,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 12)),
              Bip39InputField(controller: _mnemonicController, wordCount: 0),
              SizedBox(height: AppLayout.scaled(context, 12)),
              WalletPasswordField(controller: _passwordController),
              SizedBox(height: AppLayout.scaled(context, 16)),
              if (widget.mode == AddAccountMode.next)
                Text(
                  Language.of(context).walletDeriveTheNextAccount,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    color: AppTheme.textSecondary,
                  ),
                )
              else
                TextField(
                  controller: _indexController,
                  // 多个编号用空格分隔；纯数字键盘没有空格键，必须使用文本键盘。 / Multiple numbers are separated by spaces; there is no space bar for pure numeric keyboards, and a text keyboard must be used.
                  keyboardType: TextInputType.text,
                  autocorrect: false,
                  enableSuggestions: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]')),
                  ],
                  decoration: InputDecoration(
                    labelText: Language.of(context).accountIndex,
                    hintText: Language.of(context).separateWithSpacesFor,
                    helperText: Language.of(context).indicesCanBeConsecutive(
                      (CitizenWalletProfile.maxAccountIndex).toString(),
                    ),
                    border: OutlineInputBorder(),
                  ),
                ),
              if (_error != null) ...[
                SizedBox(height: AppLayout.scaled(context, 12)),
                Text(
                  _error!,
                  style: TextStyle(
                    color: AppTheme.danger,
                    fontSize: AppLayout.scaled(context, 13),
                  ),
                ),
              ],
              SizedBox(height: AppLayout.scaled(context, 16)),
              SizedBox(
                width: double.infinity,
                height: AppLayout.scaled(context, 46),
                child: FilledButton(
                  onPressed: _submitting ? null : _submit,
                  child: Text(
                    _submitting
                        ? Language.of(context).adding
                        : Language.of(context).confirmAddition,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 以三张圆角卡片展示账户余额、付款收款、充值零钱包和最近交易。 / Three rounded cards present account balance, transfer/receive actions, top-ups, petty wallet and recent records.

/// 冷热详情唯一展示布局；名称仅展示，余额刷新与私钥权限仍由原页面负责。 / The hot and cold details are uniquely displayed layout; the name is only displayed, and the balance refresh and private key permissions are still the responsibility of the original page.
class WalletDetailBody extends StatefulWidget {
  const WalletDetailBody({
    super.key,
    required this.account,
    required this.name,
    required this.onRefresh,
    required this.actionKey,
    required this.records,
    this.balanceLoader,
  });
  final CitizenWalletStateAccount account;
  final String name;
  final Future<void> Function() onRefresh;
  final GlobalKey<WalletActionCardState> actionKey;
  final List<wallet_store.Entry> records;
  final Future<CitizenAccountBalance> Function(String)? balanceLoader;

  @override
  State<WalletDetailBody> createState() => _WalletDetailBodyState();
}

class _WalletDetailBodyState extends State<WalletDetailBody> {
  bool _openingAction = false;

  // 一次只打开一个操作；付款和收款始终绑定当前详情账户。 / Open one action at a time, always bound to this detail account.
  Future<void> _openAction(Future<void> Function() open) async {
    if (_openingAction) return;
    setState(() => _openingAction = true);
    try {
      await open();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiTheOperationIsTemporarily),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _openingAction = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gap = AppLayout.scaled(context, AppLayout.spaceMd);
    final buttonStyle = FilledButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: AppTheme.primary,
      disabledBackgroundColor: Colors.white.withAlpha(180),
      disabledForegroundColor: AppTheme.primary,
      minimumSize: const Size(0, AppLayout.minimumButtonHeight),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          AppLayout.scaled(context, AppTheme.radiusMd),
        ),
      ),
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
        fontSize: AppLayout.scaled(context, 16),
        fontWeight: FontWeight.w600,
      ),
    );
    return SafeArea(
      top: false,
      child: RefreshIndicator(
        onRefresh: widget.onRefresh,
        child: ListView(
          key: const ValueKey('wallet-detail-cards'),
          padding: EdgeInsets.all(gap),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Container(
              key: const ValueKey('wallet-detail-header'),
              clipBehavior: Clip.antiAlias,
              decoration: AppTheme.cardDecoration(
                radius: AppTheme.radiusLg,
              ).copyWith(color: AppTheme.primary),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppLayout.scaled(context, 20),
                      AppLayout.scaled(context, 20),
                      AppLayout.scaled(context, 20),
                      0,
                    ),
                    child: Text(
                      widget.name,
                      key: const ValueKey('wallet-detail-name'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: AppLayout.scaled(context, 20),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  WalletOnchainBalanceCard(
                    wallet: widget.account,
                    balanceLoader: widget.balanceLoader,
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppLayout.scaled(context, 20),
                      0,
                      AppLayout.scaled(context, 20),
                      AppLayout.scaled(context, 20),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('wallet-transfer-button'),
                            style: buttonStyle,
                            onPressed: _openingAction
                                ? null
                                : () => _openAction(
                                    () => context
                                        .read<WalletNavigation>()
                                        .transfer(
                                          context,
                                          accountId: widget.account.accountId,
                                        ),
                                  ),
                            child: Text(Language.of(context).transferMoney),
                          ),
                        ),
                        SizedBox(width: gap),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('wallet-receive-button'),
                            style: buttonStyle,
                            onPressed: _openingAction
                                ? null
                                : () => _openAction(
                                    () => showWalletQrDialog(
                                      context,
                                      accountId: widget.account.accountId,
                                      accountName: widget.name,
                                    ),
                                  ),
                            child: Text(Language.of(context).receiveMoney),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: gap),
            WalletActionCard(
              key: widget.actionKey,
              accountId: widget.account.accountId,
            ),
            SizedBox(height: gap),
            Container(
              key: const ValueKey('wallet-recent-records-card'),
              clipBehavior: Clip.antiAlias,
              decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
              child: Column(children: _recordRows(context)),
            ),
          ],
        ),
      ),
    );
  }

  /// 交易记录区块:标题跳转 + 最近 5 条列表。 / Transaction record block: title jump + recent 5 lists.
  List<Widget> _recordRows(BuildContext context) {
    return [
      InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => context.read<WalletNavigation>().history(
                accountAddress: widget.account.cc58Address,
                accountId: widget.account.accountId,
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              Text(
                Language.of(context).transactionHistory,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(16),
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaledValue(20),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
      const Divider(height: 1),
      if (widget.records.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(36)),
          child: Center(
            child: Text(
              Language.of(context).noTransactions,
              style: TextStyle(color: AppTheme.textTertiary),
            ),
          ),
        )
      else
        ...List.generate(widget.records.length, (index) {
          final record = widget.records[index];
          return Column(
            children: [
              // 标题行进入完整列表；单条最近记录直接进入该笔交易详情。 / The title line enters the complete list; a single recent record directly enters the details of the transaction.
              LocalTxRecordTile(
                record: record,
                showChevron: true,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => context
                          .read<WalletNavigation>()
                          .recordDetail(record: record),
                    ),
                  );
                },
              ),
              if (index < widget.records.length - 1) const Divider(height: 1),
            ],
          );
        }),
    ];
  }
}

// 为准确冷热账户提供双币充值和清算零钱包入口。 / Provide dual-currency recharge and clearing coin purse entrance for accurate hot and cold accounts.

/// 冷热账户共用双币充值与零钱包入口，余额和目标始终绑定精确account_id。 / Hot and cold accounts share dual-currency recharge and coin purse entrance, and the balance and target are always bound to the exact account_id.
/// USDT/USDC都直接打开套餐弹窗；零钱包仍使用原清算行绑定与余额查询。 / USDT/USDC directly opens the package pop-up window; the coin purse still uses the original clearing bank to bind and query the balance.
class WalletActionCard extends StatefulWidget {
  const WalletActionCard({super.key, required this.accountId});

  /// 该账户链账户主键(0x+64hex):充值目标、清算行绑定查询、按账户签名均以它为准。 / The main key of the account chain account (0x+64hex): the recharge target, the clearing bank binding query, and the account signature are all subject to it.
  final String accountId;

  @override
  State<WalletActionCard> createState() => WalletActionCardState();
}

class WalletActionCardState extends State<WalletActionCard> {
  final _clearing = ClearingBalanceSubscription();
  bool _pettyOpening = false;
  bool _topupOpening = false;

  String get _balanceText {
    if (!_clearing.loaded) return '读取中';
    if (_clearing.failed) return '绑定待核对';
    final balance = _clearing.balance;
    if (balance == null) return '未绑定';
    final value = balance.value;
    if (value != null) {
      return '${formatFen(value)} 元';
    }
    return balance.hasError ? '节点不可达' : '读取中';
  }

  @override
  void initState() {
    super.initState();
    _clearing.addListener(_changed);
    unawaited(refresh(forceRefresh: false));
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant WalletActionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId) {
      _clearing.reset();
      unawaited(refresh(forceRefresh: false));
    }
  }

  @override
  void dispose() {
    _clearing.dispose();
    super.dispose();
  }

  ClearingBankDirectory _directory() =>
      context.read<ClearingBankDirectory?>() ??
      ClearingBankDirectory(chain: context.read<CitizenSdk>());

  Future<void> refresh({bool forceRefresh = true}) async {
    await _clearing.refresh(
      accountId: widget.accountId,
      readBinding: (id) => _directory().fetchUserBank(id),
      readNetwork: () => context.read<CitizenNetwork>(),
      forceRefresh: forceRefresh,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('wallet-action-card'),
      clipBehavior: Clip.antiAlias,
      decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
      padding: EdgeInsets.symmetric(
        vertical: AppLayout.scaled(context, 20),
        horizontal: AppLayout.scaled(context, 12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _RechargeAction(
              token: 'USDT',
              onTap: () => _openTopup(context, 'USDT'),
            ),
          ),
          const _ActionDivider(lineKey: ValueKey('wallet-topup-divider')),
          Expanded(
            child: _RechargeAction(
              token: 'USDC',
              onTap: () => _openTopup(context, 'USDC'),
            ),
          ),
          const _ActionDivider(lineKey: ValueKey('wallet-petty-divider')),
          Expanded(
            child: _BalanceAction(
              balanceText: _balanceText,
              onTap: () => _openPettyWallet(context),
            ),
          ),
          const _ActionDivider(lineKey: ValueKey('wallet-payout-divider')),
          Expanded(
            child: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => _CitizenPayPayout(
                  sdk: context.read<CitizenSdk>(),
                  network: context.read<CitizenNetwork>(),
                  wallet: widget.accountId,
                ),
              ),
              child: const Text('公民付出款'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openTopup(BuildContext context, String token) async {
    if (_topupOpening) return;
    _topupOpening = true;
    final account = widget.accountId;
    try {
      await context.read<WalletNavigation>().topup(
        context,
        accountId: account,
        token: token,
      );
    } finally {
      _topupOpening = false;
    }
  }

  /// 打开零钱包前重新核对绑定，详情页再按同一账户读取最新节点。 / Recheck the binding before opening the coin purse, and then read the latest node according to the same account on the details page.
  Future<void> _openPettyWallet(BuildContext context) async {
    if (_pettyOpening) return;
    _pettyOpening = true;
    final accountId = widget.accountId;
    try {
      final bank = await _directory().fetchUserBank(accountId);
      if (!context.mounted || widget.accountId != accountId) return;
      if (bank == null) {
        _showBindingMessage(context, '请先在“清算行”页面绑定清算行');
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => context.read<WalletNavigation>().pettyWallet(
            accountId: accountId,
          ),
        ),
      );
      if (mounted && widget.accountId == accountId) {
        await refresh(forceRefresh: false);
      }
    } catch (_) {
      if (context.mounted && widget.accountId == accountId) {
        _showBindingMessage(context, '无法核对当前清算行，请重试');
      }
    } finally {
      _pettyOpening = false;
    }
  }

  static void _showBindingMessage(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }
}

/// 两条竖线统一高40，始终居于48高图标槽正中，不随文字或余额下移。 / The two vertical lines are uniformly 40 high, always in the middle of the 48-high icon slot, and do not move down with the text or balance.
class _ActionDivider extends StatelessWidget {
  const _ActionDivider({required this.lineKey});
  final Key lineKey;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 1,
    height: AppLayout.scaled(context, 48),
    child: Center(
      child: Container(
        key: lineKey,
        width: 1,
        height: AppLayout.scaled(context, 40),
        color: AppTheme.divider,
      ),
    ),
  );
}

/// 充值图标和文字自然排版；三项都从图标顶端对齐，金额仍跨左侧两列。 / The top-up icon and text are naturally typeset; all three items are aligned from the top of the icon, and the amount still spans the left two columns.
class _RechargeAction extends StatelessWidget {
  const _RechargeAction({required this.token, required this.onTap});
  final String token;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgPicture.asset(
            'packages/citizen_assets/icons/${token.toLowerCase()}.svg',
            width: AppLayout.scaled(context, 48),
            height: AppLayout.scaled(context, 48),
            excludeFromSemantics: true,
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          Text(
            Language.of(context).walletTopUp((token).toString()),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 14),
              fontWeight: FontWeight.w600,
              color: AppTheme.primary,
              height: AppLayout.compactLineHeight,
            ),
          ),
        ],
      ),
    ),
  );
}

/// 零钱包与两个稳定币入口统一为48实色圆底白图形，继续使用原绑定和点击回调。 / The coin purse and the two stable coin entrances are unified into 48 solid-color round white graphics, and continue to use the original binding and click to call back.
class _BalanceAction extends StatelessWidget {
  const _BalanceAction({required this.balanceText, required this.onTap});
  final String balanceText;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: const ValueKey('wallet-petty-icon'),
            width: AppLayout.scaled(context, 48),
            height: AppLayout.scaled(context, 48),
            decoration: const BoxDecoration(
              color: AppTheme.primary,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.account_balance_wallet_outlined,
              size: AppLayout.scaled(context, 26),
              color: Colors.white,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          Text(
            Language.of(context).pettyWallet,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 14),
              fontWeight: FontWeight.w600,
              color: AppTheme.primary,
              height: AppLayout.compactLineHeight,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 4)),
          Text(
            balanceText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 12),
              color: AppTheme.textTertiary,
              height: AppLayout.subtitleLineHeight,
            ),
          ),
        ],
      ),
    ),
  );
}

// 构造固定账户码并展示本机名称和地址，载荷仅含规范账户。 / Construct a fixed account code and display the local name and address, and the load only includes the standard account.

/// 构造固定账户码（`QR_V1 k=5 account_id_code`）。 / Construct a fixed account code (`QR_V1 k=5 account_id_code`).
///
/// 本机账户名称和 CC58 地址只用于弹窗展示，绝不进入二维码载荷；账户授权与关系主键 / The Local Account Name And CC58 Address Are Only Used For Pop-Up Window Display, And Never Enter The QR Code Load; Account Authorization And Relationship Main Key
/// 始终是规范 `account_id`。 / It is always standardized `account_id`.
@visibleForTesting
Future<String> buildWalletAccountQrData(CitizenSdk qr, String accountId) =>
    qr.encodeAccountId(accountId);

/// 打开冷热钱包共用的账户二维码弹窗。 / Open the QR code pop-up window of the account shared by hot and cold wallets.
///
/// [showDialog] 默认允许点击遮罩关闭；显式保留该行为，避免恢复成必须进入独立页面或只能 / [showDialog] By default, it is allowed to click the mask to close; explicitly retain this behavior to avoid returning to having to enter an independent page or only
/// 点击按钮退出的旧交互。非法 `account_id` 从严拒绝，不生成可误导扫码端的二维码。 / Click the button to exit the old interaction. Illegal `account_id` strictly refuses, and does not generate a QR code that can mislead the scanner.
Future<void> showWalletQrDialog(
  BuildContext context, {
  required String accountId,
  required String accountName,
}) async {
  final String accountAddress;
  try {
    accountAddress = citizenCc58FromAccountId(
      context.read<CitizenNetwork>(),
      accountId,
    );
  } on FormatException {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).uiTheAccountIdIs)),
    );
    return;
  }
  final qrData = await buildWalletAccountQrData(
    context.read<CitizenSdk>(),
    accountId,
  );
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => Dialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          AppLayout.scaled(dialogContext, 16),
        ),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(AppLayout.scaled(dialogContext, 24)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              accountName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaled(dialogContext, 16),
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: AppLayout.scaled(dialogContext, 16)),
            Container(
              padding: EdgeInsets.all(AppLayout.scaled(dialogContext, 12)),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(
                  AppLayout.scaled(dialogContext, 12),
                ),
                border: Border.all(color: AppTheme.border),
              ),
              child: AppQrImage(
                key: const ValueKey('wallet-account-qr'),
                data: qrData,
                size: AppLayout.scaled(dialogContext, 240),
              ),
            ),
            SizedBox(height: AppLayout.scaled(dialogContext, 12)),
            SelectableText(
              accountAddress,
              key: const ValueKey('wallet-account-address'),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontFamily: 'monospace',
                fontSize: AppLayout.scaled(dialogContext, 11),
              ),
            ),
            SizedBox(height: AppLayout.scaled(dialogContext, 12)),
            // 与公民钱包保持同一结构：关闭、复制均为等宽文字按钮。 / Maintain the same structure as CitizenWallet: close and copy are all equal-width text buttons.
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: Text(
                      MaterialLocalizations.of(dialogContext).closeButtonLabel,
                    ),
                  ),
                ),
                SizedBox(width: AppLayout.scaled(dialogContext, 8)),
                Expanded(
                  child: TextButton(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: accountAddress),
                      );
                      if (!dialogContext.mounted) return;
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        SnackBar(
                          content: Text(
                            Language.of(dialogContext).addressCopied,
                          ),
                          duration: Duration(seconds: 1),
                        ),
                      );
                    },
                    child: Text(
                      MaterialLocalizations.of(dialogContext).copyButtonLabel,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _CitizenPayPayout extends StatefulWidget {
  const _CitizenPayPayout({
    required this.sdk, required this.network, required this.wallet,
  });

  final CitizenSdk sdk;
  final CitizenNetwork network;
  final String wallet;

  @override
  State<_CitizenPayPayout> createState() => _CitizenPayPayoutState();
}

class _CitizenPayPayoutState extends State<_CitizenPayPayout> {
  final _recipient = TextEditingController();
  final _amount = TextEditingController();
  late final _submitter = TextEditingController(text: widget.wallet);
  Map<String, dynamic>? _quote;
  final _approvals = <String, String>{};
  StreamSubscription<CitizenTransactionHistoryRecord>? _history;
  bool _busy = false;
  bool _attempted = false;
  Map<String, String>? _attempt;
  String? _status;
  bool _loading = true;
  bool _terminal = false;
  String? get _hash => _attempt?['hash'];
  String get _attemptKey =>
      'citizenPayPayout:${widget.sdk.storageScope?.value ?? widget.wallet}:${widget.network.genesisHash}';

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_attemptKey);
      if (raw != null && mounted) {
        final record = Map<String, String>.from(jsonDecode(raw) as Map);
        setState(() {
          _attempt = record;
          _attempted = true;
        });
        await _query();
      }
    } catch (_) {
      if (mounted) setState(() => _status = '原交易待核对，请查看交易流水');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(Map<String, String> record) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_attemptKey, jsonEncode(record))) {
      throw StateError('出款确认记录保存失败');
    }
    if (mounted) setState(() => _attempt = record);
  }

  Future<void> _clear() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_attemptKey)) throw StateError('出款确认记录清理失败');
    if (!mounted) return;
    setState(() {
      _attempt = null;
      _attempted = false;
      _terminal = false;
      _history?.cancel();
      _history = null;
      _quote = null;
      _approvals.clear();
      _status = null;
    });
  }

  @override
  void dispose() {
    _history?.cancel();
    _recipient.dispose();
    _amount.dispose();
    _submitter.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _payout =>
      (_quote!['payout'] as Map).cast<String, dynamic>();

  String _account(String text) {
    final value = text.trim();
    return citizenAccountIdFromBytes(value.startsWith('0x')
        ? citizenAccountIdBytes(value)
        : citizenAccountIdBytesFromCc58(widget.network, value));
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await operation();
    } catch (error) {
      if (mounted) setState(() => _status = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _quotePayout() => _run(() async {
    final amount = parseFen(_amount.text);
    if (amount == null || amount <= BigInt.zero) {
      throw const FormatException('请输入有效的出款金额');
    }
    final response = await widget.sdk.queryCitizenPay({
      'op': 'payoutQuote', 'wallet': widget.wallet,
      'recipient': _account(_recipient.text), 'amount': amount.toString(),
    });
    if (!mounted) return;
    setState(() => _quote = (response['value'] as Map).cast<String, dynamic>());
  });

  Future<void> _approve(String wallet) => _run(() async {
    final seconds = ((_payout['validUntilMs'] as int) -
        DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    if (seconds < 1) throw StateError('出款授权已过期，请重新报价');
    final sdk = widget.sdk;
    final review = _quote!['review'] as String;
    final payload = _payoutBytes(review);
    final action = _quote!['approvalAction'] as int;
    final catalog = await sdk.getWalletState().result;
    if (!mounted) return;
    final Uint8List signature;
    if (catalog.accounts.any((account) => account.accountId == wallet)) {
      await sdk.queryCitizenPay({'op': 'payoutApprovalReview', 'wallet': wallet, 'scale': review});
      if (!mounted) return;
      signature = await signCitizenPayload(
        signing: sdk, context: context, accountId: wallet, payload: payload, action: action,
        transform: CitizenSigningTransform.blake2Domain(
          Uint8List.fromList((_quote!['domain'] as List).cast<int>()),
        ),
        expiresAtSeconds: (_payout['validUntilMs'] as int) ~/ 1000,
      );
    } else {
      final request = await sdk.createQrSignRequest(
        action: action, signerAccountId: citizenAccountIdBytes(wallet),
        reviewPayload: payload,
      );
      try {
        if (!mounted) return;
        final response = await showCitizenSdkQrResponse(
          context, request: request.canonicalText, expiresAt: BigInt.from(request.expiresAt!),
        );
        if (response == null) return;
        signature = await sdk.consumeSignResponse(response);
      } finally {
        await sdk.cancelSignRequest(request.requestId!);
      }
    }
    if (mounted) setState(() => _approvals[wallet] = _payoutHex(signature));
  });

  Future<void> _query() async {
    final pending = _attempt;
    if (pending == null) return;
    final record = await findCitizenTransactionRecord(
      executionId: pending['executionId']!,
      account: pending['submitter']!,
      callHash: pending['callHash']!,
      read: widget.sdk.getTransactionHistory,
    );
    if (!mounted) return;
    if (record == null) {
      setState(() => _status = '等待原交易记录');
      return;
    }
    await _recover(record.transactionHash, record.status, record.block?.number);
  }

  Future<void> _recover(
    String hash, CitizenTransactionHistoryStatus status, BigInt? height,
  ) async {
    final attempt = _attempt;
    if (!mounted || attempt == null || (_hash != null && _hash != hash)) return;
    if (_hash == null) await _save({...attempt, 'hash': hash});
    if (!mounted || _terminal) return;
    if (status == CitizenTransactionHistoryStatus.finalizedFailed ||
        status == CitizenTransactionHistoryStatus.poolRejected) {
      setState(() {
        _status = '原交易未成功';
        _terminal = true;
      });
      return;
    }
    if (status != CitizenTransactionHistoryStatus.finalizedSuccess) {
      setState(() => _status = '等待原交易最终确认');
      return;
    }
    final receipt = await widget.sdk.queryCitizenPay({
      'op': 'payoutReceipt', 'source': attempt['source'], 'payoutId': attempt['payoutId'],
    });
    if (!mounted) return;
    final value = receipt['value'];
    final verified = height != null && value is Map &&
        value['block_number']?.toString() == height.toString();
    setState(() {
      _status = verified
          ? '已最终确认：到账 ${formatFen(BigInt.parse(value['amount'].toString()))} 元，执行手续费 ${formatFen(BigInt.parse(value['fee'].toString()))} 元'
          : '原交易已最终确认，出款回执待核对';
      _terminal = verified;
    });
  }

  Future<void> _submit() => _run(() async {
    if (_attempted || _approvals.length != 2) return;
    final prepared = await widget.sdk.prepareCitizenPay({
      'op': 'payout', 'signer': _account(_submitter.text), 'payout': _payout,
      'approvals': [for (final entry in _approvals.entries)
        {'account': entry.key, 'signature': entry.value}],
    });
    if (!mounted) {
      await widget.sdk.cancelPreparedTransaction(prepared.preparationId);
      return;
    }
    final sdk = widget.sdk;
    try {
      await _save({
        'source': _payout['source'] as String,
        'payoutId': _payout['payoutId'] as String,
        'executionId': prepared.preparationId,
        'submitter': citizenAccountIdFromBytes(prepared.sourceAccountId),
        'callHash': _payoutHex(prepared.callDataHash),
      });
    } catch (_) {
      await sdk.cancelPreparedTransaction(prepared.preparationId);
      rethrow;
    }
    if (!mounted) {
      await sdk.cancelPreparedTransaction(prepared.preparationId);
      await _clear();
      return;
    }
    setState(() => _attempted = true);
    _history = watchCitizenPreparedTransaction(
      prepared: prepared,
      events: sdk.events,
      getHistory: sdk.getTransactionHistory,
    ).listen((record) {
      unawaited(_recover(record.transactionHash, record.status, record.block?.number)
        .catchError((Object _) {
          if (mounted) setState(() => _status = '原交易回执待核对');
        }));
    }, onError: (Object _) {
      if (mounted) setState(() => _status = '原交易待核对，请查看交易流水');
    });
    final result = await completeCitizenTransaction(
      await sdk.executePreparedTransaction(prepared.preparationId),
      requestResponse: (pending) => showCitizenSdkQrResponse(context,
        request: pending.qrRequest,
        expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
      ),
      consumeResponse: sdk.consumePreparedTransactionQrResponse,
      cancelExecution: sdk.cancelPreparedTransactionExecution,
    );
    if (result == null) {
      if (_hash == null) await _clear();
      return;
    }
    final status = switch (result.resolution) {
      CitizenTransactionResolution.finalizedSuccess => CitizenTransactionHistoryStatus.finalizedSuccess,
      CitizenTransactionResolution.finalizedFailed => CitizenTransactionHistoryStatus.finalizedFailed,
      CitizenTransactionResolution.poolRejected => CitizenTransactionHistoryStatus.poolRejected,
    };
    await _recover(_payoutHex(result.transactionHash), status, result.execution?.block.number);
  });

  @override
  Widget build(BuildContext context) {
    final quote = _quote;
    return AlertDialog(
      title: const Text('公民付出款'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_loading)
              const CircularProgressIndicator()
            else if (_attempted) ...[
              OutlinedButton(onPressed: _busy ? null : () => _run(_query), child: const Text('查询原交易')),
              if (_terminal)
                TextButton(onPressed: _busy ? null : () => _run(_clear), child: const Text('发起新出款')),
            ] else if (quote == null) ...[
              TextField(controller: _recipient, enabled: !_busy,
                decoration: const InputDecoration(labelText: '收款账户')),
              TextField(controller: _amount, enabled: !_busy,
                decoration: const InputDecoration(labelText: '金额（元）'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true)),
            ] else ...[
              const Text('转出账户'),
              SelectableText(citizenCc58FromAccountId(widget.network, _payout['source'] as String)),
              const Text('收款账户'),
              SelectableText(citizenCc58FromAccountId(widget.network, _payout['recipient'] as String)),
              Text('到账本金 ${formatFen(BigInt.parse(_payout['amount'] as String))} 元'),
              Text('手续费上限 ${formatFen(BigInt.parse(_payout['maxFee'] as String))} 元'),
              if (!_attempted) ...[
                for (final wallet in (quote['wallets'] as List).cast<String>())
                  OutlinedButton(
                    onPressed: _busy || _approvals.length == 2 || _approvals.containsKey(wallet)
                        ? null : () => _approve(wallet),
                    child: Text('${_approvals.containsKey(wallet) ? '已签' : '签名'} '
                        '${citizenCc58FromAccountId(widget.network, wallet)}'),
                  ),
                TextField(controller: _submitter, enabled: !_busy,
                  decoration: const InputDecoration(labelText: '本机提交钱包')),
              ],
            ],
            if (_status != null) Text(_status!),
            if (_hash != null) SelectableText(_hash!),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('关闭')),
        if (!_loading && !_attempted && quote != null)
          TextButton(
            onPressed: _busy ? null : () => setState(() {
              _quote = null;
              _approvals.clear();
            }),
            child: const Text('重新报价'),
          ),
        if (!_loading && !_attempted)
          FilledButton(
            onPressed: _busy ? null : quote == null ? _quotePayout : _approvals.length == 2 ? _submit : null,
            child: Text(quote == null ? '报价' : '提交出款'),
          ),
      ],
    );
  }
}

Uint8List _payoutBytes(String hex) => Uint8List.fromList([
  for (var offset = 2; offset < hex.length; offset += 2)
    int.parse(hex.substring(offset, offset + 2), radix: 16),
]);

String _payoutHex(List<int> bytes) =>
    '0x${bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join()}';
