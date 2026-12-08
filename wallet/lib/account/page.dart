// 钱包主页及多账户交互。 / Wallet homepage and multi-account interaction.

import 'package:citizen_widgets/balance.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_system/security/access.dart';
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_system/sdk.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_scanner/scan.dart';
import 'package:citizen_wallet/history/store.dart' show LocalTxStore;
import 'package:citizen_wallet/history/service.dart'
    show TxAutoRefreshMixin, requestWalletRefresh, walletRefreshRequester;
import 'package:citizen_widgets/shimmer.dart';
import 'package:citizen_onchain/service.dart' show PaymentAccountSelection;
import 'package:citizen_offchain/rpc.dart' show ClearingBalances;
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_user/identity/state.dart'
    show MyIdService, FinalizedIdentityResolver;
import 'package:citizen_user/context.dart' show CurrentUserContext;

import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:chat/chat.dart' show ChatRuntime, ChatBinding;
import 'package:citizen_system/theme.dart';
import 'package:citizen_wallet/account/manage.dart'
    show
        AccountDetailPage,
        WalletPrivateDisplay,
        AddAccountMode,
        showAddAccountSheet;
import 'package:citizen_wallet/onboarding/flow.dart'
    show walletLocalStoreErrorMessage, walletOperationErrorMessage;

import 'package:citizen_wallet/account/card.dart'
    show WalletActionCardState, WalletDetailBody, showWalletQrDialog;
import 'package:language/language.dart';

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
    if (mounted)
      requestWalletRefresh(context, _accounts.map((a) => a.accountId));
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
        onChatBindingChanged: (binding, {required existingOnly}) async {
          final ChatRuntime? runtime = existingOnly
              ? null
              : (() => context.read<ChatRuntime>())();
          await runtime?.convergeFinalizedBinding(
            ChatBinding.fromIdentity(binding),
          );
        },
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
          ttlSeconds: 90,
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
      // 跨App业务域清理仍调用现有服务，本步不恢复WalletManager或复制SDK删除实现。 / Cross-App business domain cleaning still calls existing services. This step does not restore WalletManager or copy SDK deletion implementation.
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

/// 冷钱包导入表单。手填或扫码填表后，由用户确认并交给 SDK 导入。 / Cold wallet import form. After filling in the form by hand or scanning the code, it will be confirmed by the user and handed over to the SDK for import.
class ImportColdWalletPage extends StatefulWidget {
  const ImportColdWalletPage({super.key});

  @override
  State<ImportColdWalletPage> createState() => _ImportColdWalletPageState();
}

class _ImportColdWalletPageState extends State<ImportColdWalletPage> {
  final TextEditingController _accountController = TextEditingController();
  bool _isImporting = false;
  String? _error;

  Future<void> _scanAccount() async {
    final result = await Navigator.of(context).push<CitizenQrScanResult>(
      MaterialPageRoute(
        builder: (_) => const QrScanPage(
          mode: QrScanMode.coldAccountImport,
          customTitle: '扫描钱包二维码',
        ),
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    final accountId = result.accountId;
    if (accountId == null) {
      setState(() {
        _error = '未识别到可导入的账户';
      });
      return;
    }

    setState(() {
      _accountController.value = TextEditingValue(
        text: accountId,
        selection: TextSelection.collapsed(offset: accountId.length),
      );
      _error = null;
    });
  }

  Future<void> _import() async {
    if (_isImporting) {
      return;
    }
    setState(() {
      _error = null;
      _isImporting = true;
    });
    try {
      final sdk = context.read<CitizenSdk>();
      final refresh = walletRefreshRequester(context);
      final input = _accountController.text;
      final state = await sdk.importColdAccount(input).result;
      final address = input.trim();
      refresh(
        state.accounts
            .where(
              (a) =>
                  a.accountId == address.toLowerCase() ||
                  a.cc58Address == address,
            )
            .map((a) => a.accountId),
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error =
            e is CitizenSdkException &&
                (e.code == CitizenSdkErrorCode.invalidArgument ||
                    e.code == CitizenSdkErrorCode.decode)
            ? '钱包地址无效，请检查后重试'
            : walletOperationErrorMessage(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _accountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const prompt = '请输入 AccountId 或公民链 CC58 地址';
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiImportColdWallet),
        actions: [
          IconButton(
            tooltip: Language.of(context).uiScanTheCodeTo,
            onPressed: _isImporting ? null : _scanAccount,
            icon: SvgPicture.asset(
              'packages/citizen_assets/icons/scan-line.svg',
              width: AppLayout.scaled(context, 22),
              height: AppLayout.scaled(context, 22),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(prompt),
            SizedBox(height: AppLayout.scaled(context, 8)),
            Text(
              Language.of(context).walletThePrivateKeyIs,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: AppLayout.scaled(context, 13),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            TextField(
              controller: _accountController,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: prompt,
                border: OutlineInputBorder(),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: AppTheme.danger)),
            FilledButton(
              onPressed: _isImporting ? null : _import,
              child: Text(
                _isImporting
                    ? Language.of(context).importing
                    : Language.of(context).confirmImport,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
