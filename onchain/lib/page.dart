// 交易Tab、共用转账表单、弹窗与确认交互。 / Transaction tab, shared transfer form, dialog and confirmation.

import 'package:citizen_system/format.dart';
import 'package:citizen_widgets/balance.dart';
import 'package:citizen_system/security/access.dart';
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_system/sdk.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_widgets/progress.dart';
import 'package:citizen_onchain/service.dart'
    show
        OnchainChatBindings,
        OnchainPaymentDraft,
        OnchainPaymentErrorCode,
        OnchainPaymentException,
        OnchainPaymentStep,
        OnchainRecipient,
        PaymentAccountSelection,
        onchainPaymentFailureText,
        OnchainPaymentService;
import 'package:citizen_personal/accounts.dart';

import 'package:citizen_wallet/history/store.dart'
    show LocalTxStore, WalletTransferReference;
import 'package:citizen_wallet/history/service.dart'
    show WalletTransactionHistoryService, TxAutoRefreshMixin;

import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_scanner/scan.dart';
import 'package:citizen_user/context.dart' show ContactPickMode;
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_wallet/history/page.dart' show TransactionHistoryPage;
import 'package:language/language.dart';

// 展示交易表单，协调钱包或通讯录选择及SDK执行结果反馈。 / Display the transaction form, coordinate the selection of wallet or address book and the feedback of SDK execution results.

// 交易表单通过公开选择端口使用钱包和通讯录，不导入这两个包的页面。 / The transaction form uses the wallet and address book through the public selection port, and does not import the pages of these two packages.
final class TransactionNavigation {
  const TransactionNavigation({
    required this.walletPicker,
    required this.contactPicker,
  });
  final Widget Function() walletPicker;
  final Widget Function(ContactPickMode mode) contactPicker;
}

/// 交易 Tab 页面。 / Transaction Tab page.
///
/// 本页只负责交易页入口编排；链上支付主体仍由 onchain 模块渲染。 / This page is only responsible for the arrangement of the entrance of the transaction page; the on-chain payment subject is still rendered by the onchain module.
/// 扫码收在收款地址输入框内（只填地址）；签名请求统一走「聊天 → 扫一扫」。 / Scan the code to receive it in the receiving address input box (only fill in the address); the signature request goes to "Chat → Scan".
class TransactionTabPage extends StatelessWidget {
  const TransactionTabPage({
    super.key,
    this.currentWalletLoader,
    this.localRecordsLoader,
    this.balanceLoader,
    this.contactPageBuilder,
  });

  /// 测试夹具可注入公开页面数据；正式 Tab 不传值并直接读取 CitizenSDK。 / Test fixtures can inject public page data; the official Tab does not pass the value and directly reads CitizenSDK.
  final OnchainCurrentWalletLoader? currentWalletLoader;
  final OnchainLocalRecordsLoader? localRecordsLoader;
  final Future<BigInt> Function(String accountId)? balanceLoader;
  final OnchainContactPageBuilder? contactPageBuilder;

  @override
  Widget build(BuildContext context) {
    return OnchainPaymentPanel(
      // 交易 Tab 的页面标题由真实公民链状态取代；独立链上支付页仍保留自己的标题。 / The page title of the transaction tab is replaced by the real CitizenChain status; the payment page on the independent chain still retains its own title.
      chainStatusInHeader: true,
      currentWalletLoader: currentWalletLoader,
      localRecordsLoader: localRecordsLoader,
      balanceLoader: balanceLoader,
      contactPageBuilder: contactPageBuilder,
      extraEntriesBuilder: (context) => [
        const PersonalAccountEntryCard(),
        SizedBox(height: AppLayout.scaled(context, 12)),
      ],
    );
  }
}

typedef OnchainPaymentExtraEntriesBuilder =
    List<Widget> Function(BuildContext context);

/// 交易表单四个输入框(收款地址 / 金额 / 币种 / 备注)共用的装饰。 / The decoration shared by the four input boxes of the transaction form (collection address/amount/currency/remarks).
///
/// [suffixIcon] 必须逐字段传入,不能写死进本函数 —— 只有收款地址需要扫码按钮, / [suffixIcon] must be passed in field by field, and cannot be written into this function - only the collection address needs to scan the button,
/// 写死会让金额、币种、备注也长出图标。 / Writing dead will make the amount, currency and notes also grow icons.
///
/// 提到类外是因为它不依赖任何实例状态,且「带 suffixIcon 的收款地址框必须与不带的 / Mention outside the class because it does not depend on any instance status, and "the collection address box with suffixIcon must be the one without
/// 金额框等高」这条布局约束要由测试钉住:`isDense` 把内容高压到与 suffix 图标同高, / The layout constraint of "amount box equal height" should be nailed by the test: `isDense` high-pressure content to the same height as the suffix icon,
/// 二者相等时输入框才不会被图标撑高。 / When the two are equal, the input box will not be supported by the icon.
@visibleForTesting
InputDecoration transactionFieldDecoration({
  required String hintText,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    hintText: hintText,
    suffixIcon: suffixIcon,
    filled: true,
    fillColor: AppTheme.surfaceCard,
    isDense: true,
    contentPadding: EdgeInsets.symmetric(
      horizontal: AppLayout.scaledValue(14),
      vertical: AppLayout.scaledValue(14),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      borderSide: const BorderSide(color: AppTheme.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      borderSide: const BorderSide(color: AppTheme.primary, width: 1.5),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      borderSide: const BorderSide(color: AppTheme.danger),
    ),
  );
}

/// 只接收本次prepared匹配的SDK记录；传输异常不能覆盖已核实的链上终态。 / Only receive the SDK record of this prepared match; the transmission abnormality cannot overwrite the verified on-chain terminal state.
@visibleForTesting
({String message, bool succeeded})? onchainTransactionFeedback({
  required OnchainPaymentStep step,
  required CitizenTransactionHistoryRecord? record,
  CitizenSdkErrorCode? errorCode,
}) {
  if (step == OnchainPaymentStep.preparation) return null;
  if (record != null) {
    return (
      message: switch (record.status) {
        CitizenTransactionHistoryStatus.finalizedSuccess =>
          '交易已完成，tx=${record.transactionHash}',
        CitizenTransactionHistoryStatus.finalizedFailed =>
          '交易已最终失败，tx=${record.transactionHash}',
        CitizenTransactionHistoryStatus.poolRejected =>
          '交易池已拒绝，tx=${record.transactionHash}',
        CitizenTransactionHistoryStatus.pending ||
        CitizenTransactionHistoryStatus.inBlock => '交易结果待确认，请查看交易记录',
      },
      succeeded:
          record.status == CitizenTransactionHistoryStatus.finalizedSuccess,
    );
  }
  if (errorCode == null ||
      const {
        CitizenSdkErrorCode.network,
        CitizenSdkErrorCode.unavailable,
        CitizenSdkErrorCode.notReady,
        CitizenSdkErrorCode.timeout,
        CitizenSdkErrorCode.decode,
      }.contains(errorCode)) {
    return (message: '暂未取得交易确认结果，请查看交易记录', succeeded: false);
  }
  return null;
}

typedef OnchainWalletPicker = Future<PaymentAccountSelection?> Function();
typedef OnchainCurrentWalletLoader =
    Future<CitizenWalletStateAccount?> Function();
typedef OnchainLocalRecordsLoader =
    Future<List<wallet_store.Entry>> Function(String accountId, {int limit});
typedef OnchainContactPageBuilder = Widget Function(ContactPickMode mode);

class OnchainPaymentPage extends StatelessWidget {
  const OnchainPaymentPage({
    super.key,
    this.initialToAddress,
    this.initialRecipientCid,
  });

  /// 预填收款地址（从通讯录等入口跳转时使用）。 / Pre-fill in the collection address (used when jumping from the address book and other entrances).
  final String? initialToAddress;
  final String? initialRecipientCid;

  @override
  Widget build(BuildContext context) {
    return OnchainPaymentPanel(
      title: '链上支付',
      initialToAddress: initialToAddress,
      initialRecipientCid: initialRecipientCid,
    );
  }
}

/// 钱包详情和私聊共用转账弹窗，私聊同时固定双方 CID。 / Wallet details and direct chat share the transfer dialog; direct chat also pins both CIDs.
Future<void> showOnchainTransferDialog(
  BuildContext context, {
  required String accountId,
  ({String payerCid, String recipientCid})? chatParties,
  Future<void> Function(WalletTransferReference)? onTransferRecorded,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      key: const ValueKey('onchain-transfer-dialog'),
      backgroundColor: AppTheme.surfaceCard,
      clipBehavior: Clip.antiAlias,
      insetPadding: EdgeInsets.all(
        AppLayout.scaled(context, AppLayout.spaceMd),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          AppLayout.scaled(context, AppTheme.radiusLg),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.all(AppLayout.scaled(context, AppLayout.spaceXl)),
          child: OnchainPaymentPanel(
            accountId: accountId,
            dialog: true,
            chatParties: chatParties,
            onTransferRecorded: onTransferRecorded,
          ),
        ),
      ),
    ),
  );
}

class OnchainPaymentPanel extends StatefulWidget {
  const OnchainPaymentPanel({
    super.key,
    this.title,
    this.chainStatusInHeader = false,
    this.accountId,
    this.dialog = false,
    this.chatParties,
    this.onTransferRecorded,
    this.initialToAddress,
    this.initialRecipientCid,
    this.extraEntriesBuilder,
    this.walletPicker,
    this.currentWalletLoader,
    this.localRecordsLoader,
    this.paymentService,
    this.balanceLoader,
    this.contactPageBuilder,
  }) : assert(
         dialog || chainStatusInHeader || title != null,
         '非交易 Tab 的链上支付页面必须提供标题',
       ),
       assert(!dialog || accountId != null, '转账弹窗必须固定付款账户'),
       assert(chatParties == null || dialog, '聊天转账必须使用弹窗');

  final String? title;
  final Future<void> Function(WalletTransferReference)? onTransferRecorded;

  /// 详情入口固定付款账户；目录变化时只重查该账户，不回退默认账户。 / A detail entry pins its payer and never falls back to the default account.
  final String? accountId;

  /// 只切换展示外壳，字段、校验、准备及签名流程保持同一实现。 / Change only presentation; fields, validation, preparation and signing share one implementation.
  final bool dialog;
  final ({String payerCid, String recipientCid})? chatParties;

  /// 交易 Tab 将真实链状态放入原页面标题位置。 / Transaction Tab puts the real chain status into the title position of the original page.
  ///
  /// 默认关闭；通讯录进入的独立“链上支付”页只保留标题，链状态在后台读取。 / Closed by default; the independent "on-chain payment" page entered by the address book only retains the title, and the chain status is read in the background.
  final bool chainStatusInHeader;

  /// 预填收款地址（从通讯录等入口跳转时使用）。 / Pre-fill in the collection address (used when jumping from the address book and other entrances).
  final String? initialToAddress;
  final String? initialRecipientCid;

  /// 交易 Tab 可在顶栏链状态下方、链上支付表单上方插入入口。 / The transaction tab can be inserted into the top bar chain state and above the on-chain payment form.
  /// onchain 模块不直接 import offchain / multisig，跨功能编排留在 ui 层。 / The onchain module does not directly import offchain / multisig, and the cross-functional arrangement remains in the ui layer.
  final OnchainPaymentExtraEntriesBuilder? extraEntriesBuilder;

  /// 默认打开我的钱包选择页；测试或宿主页面可替换选择流程。 / Open my wallet selection page by default; the test or host page can replace the selection process.
  final OnchainWalletPicker? walletPicker;

  /// 默认读取当前激活钱包；测试可替换为内存钱包。 / The current active wallet is read by default; the test can be replaced with a memory wallet.
  final OnchainCurrentWalletLoader? currentWalletLoader;

  /// 默认读取本地流水；测试可替换为内存流水。 / By default, the local flow is read; the test can be replaced by the memory flow.
  final OnchainLocalRecordsLoader? localRecordsLoader;

  /// 测试可注入；生产直接使用 CitizenSDK 钱包构造同一服务。 / The test can be injected; the production directly uses the CitizenSDK wallet to construct the same service.
  final OnchainPaymentService? paymentService;
  final Future<BigInt> Function(String accountId)? balanceLoader;

  /// 测试只记录页面意图；正式运行固定打开现有通讯录页面。 / The test only records the page intention; the official operation opens the existing address book page.
  final OnchainContactPageBuilder? contactPageBuilder;

  @override
  State<OnchainPaymentPanel> createState() => _OnchainPaymentPanelState();
}

class _OnchainPaymentPanelState extends State<OnchainPaymentPanel>
    with TxAutoRefreshMixin<OnchainPaymentPanel> {
  /// 链的 CC58 地址前缀。 / The CC58 address prefix of the chain.

  OnchainPaymentService? _paymentService;
  AccountSecurityService? _accountSecurity;
  bool _dependenciesReady = false;
  final TextEditingController _toController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _remarkController = TextEditingController();
  final FocusNode _toFocus = FocusNode();
  final FocusNode _amountFocus = FocusNode();
  final FocusNode _remarkFocus = FocusNode();
  bool get _editingInput =>
      _toFocus.hasFocus || _amountFocus.hasFocus || _remarkFocus.hasFocus;
  void _onInputFocusChanged() {
    if (mounted) setState(() {});
  }

  // CitizenChain 原生币在交易页统一展示为 GMB。 / CitizenChain native currency is uniformly displayed as GMB on the trading page.
  final String _selectedSymbol = 'GMB';

  CitizenWalletStateAccount? _currentWallet;
  // IndexedStack存活期间保留付款选择；重新启动按默认账户初始化，不写SDK身份或钱包选择。 / IndexedStack retains payment options during the survival period; restarts are initialized according to the default account, and the SDK identity or wallet selection is not written.
  String? _selectedAccountId;
  CitizenBalanceState<CitizenAccountBalance>? _walletBalance;
  BigInt _testBalance = BigInt.zero;
  int _walletLoadGeneration = 0;
  String get _balanceText {
    if (widget.balanceLoader != null) {
      return formatFen(_testBalance);
    }
    final value = _walletBalance?.value;
    return value == null ? '—' : formatFen(value.freeFen);
  }

  bool _loadingWallet = true;
  bool _submitting = false;
  String? _recipientCid;
  int _recipientGeneration = 0;
  bool _resolvingRecipient = false;
  String? _recipientError;
  String? _chatTransferError;
  bool _checkingBalance = false;
  CitizenChainSyncStatus? _chainProgress;
  String? _chainProgressError;

  /// 下拉刷新进行中：驱动连接状态栏 busy（触发轻节点连接即时重探）。 / Pull-down refresh in progress: drive connection status bar busy (trigger light node connection instant re-probe).
  bool _refreshing = false;

  /// 本地链上转账记录（用于状态行显示）。 / Local on-chain transfer record (used for status line display).
  List<wallet_store.Entry> _localTxRecords = [];

  @override
  void initState() {
    super.initState();
    _selectedAccountId = widget.accountId;
    if (widget.initialToAddress != null) {
      _toController.text = widget.initialToAddress!;
    }
    _recipientCid =
        widget.chatParties?.recipientCid ?? widget.initialRecipientCid;
    _remarkController.addListener(_onRemarkChanged);
    for (final node in [_toFocus, _amountFocus, _remarkFocus]) {
      node.addListener(_onInputFocusChanged);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    if (widget.currentWalletLoader != null) {
      _paymentService = widget.paymentService;
      _dependenciesReady = true;
      _bootstrap();
      return;
    }
    final sdk = context.read<CitizenSdk>();
    final accountSecurity = context.read<AccountSecurityService>();
    _paymentService =
        widget.paymentService ??
        OnchainPaymentService(wallet: sdk, transactions: sdk, chain: sdk);
    _accountSecurity = accountSecurity;
    accountSecurity.revision.addListener(_onWalletsChanged);
    _dependenciesReady = true;
    _bootstrap();
  }

  @override
  void dispose() {
    unawaited(
      stopTxAutoRefresh().catchError((Object error, StackTrace stackTrace) {
        AppLog.d('[Transaction] 链上支付 watcher 停止失败: $error\n$stackTrace');
      }),
    );
    _walletLoadGeneration += 1;
    _accountSecurity?.revision.removeListener(_onWalletsChanged);
    _remarkController.removeListener(_onRemarkChanged);
    for (final node in [_toFocus, _amountFocus, _remarkFocus]) {
      node.removeListener(_onInputFocusChanged);
      node.dispose();
    }
    _toController.dispose();
    _amountController.dispose();
    _remarkController.dispose();
    super.dispose();
  }

  void _onWalletsChanged() {
    if (!mounted) return;
    _reloadWalletAndLocalRecords();
  }

  void _onRemarkChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _bootstrap() async {
    await _reloadWalletAndLocalRecords();
    // 交易终态由 CitizenSDK history 写入业务投影，列表经 / The transaction end state is written to the business projection by CitizenSDK history, and the list is
    // TxAutoRefreshMixin 响应式重刷，不定时盲刷也不轮询 nonce。 / TxAutoRefreshMixin responsive re-brushing, irregular blind brushing does not poll nonce.
  }

  /// 从本地 Isar 加载链上转账记录。 / Transfer records from the local Isar loading chain.
  Future<void> _loadLocalRecords({CitizenWalletStateAccount? wallet}) async {
    final targetWallet = wallet ?? _currentWallet;
    if (targetWallet == null) {
      if (mounted && _localTxRecords.isNotEmpty) {
        setState(() {
          _localTxRecords = [];
        });
      }
      return;
    }
    final targetAccountId = LocalTxStore.requireAccountId(
      targetWallet.accountId,
    );
    try {
      final records = await _queryLocalRecords(targetAccountId, limit: 100);
      // 钱包流水不再保存 direction，支出由 amount_delta 的负号判断。 / The wallet flow no longer saves the direction, and the expenditure is judged by the negative sign of amount_delta.
      final filtered = records
          .where(
            (r) =>
                r.entryKind == 'transfer' &&
                BigInt.parse(r.amountDelta).isNegative,
          )
          .toList();
      if (mounted) {
        final currentAccountId = _accountIdOf(_currentWallet);
        if (currentAccountId != targetAccountId) {
          return;
        }
        setState(() {
          _localTxRecords = filtered;
        });
      }
    } catch (e) {
      if (UserIsar.instance.isBusyError(e)) {
        return;
      }
      AppLog.d('[链上交易] 加载本地记录失败: $e');
    }
  }

  @override
  Future<void> onTxRecordsChanged() => _loadLocalRecords();

  String? _accountIdOf(CitizenWalletStateAccount? wallet) {
    if (wallet == null) return null;
    return LocalTxStore.requireAccountId(wallet.accountId);
  }

  Future<List<wallet_store.Entry>> _queryLocalRecords(
    String accountId, {
    int limit = 100,
  }) {
    final loader = widget.localRecordsLoader;
    if (loader != null) {
      return loader(accountId, limit: limit);
    }
    return LocalTxStore.queryByAccountId(accountId, limit: limit);
  }

  int _countByStatus(String status) {
    return _localTxRecords.where((r) => r.entryState == status).length;
  }

  /// `inBlock` 只是未最终化的内部进度，界面与 `pending` 统一归为“待确认”。 / `inBlock` is just an internal progress that has not been finalized, and the interface and `pending` are unified as "to be confirmed".
  int get _waitingCount => _localTxRecords
      .where(
        (record) =>
            record.entryState == LocalTxStore.statusPending ||
            record.entryState == LocalTxStore.statusInBlock,
      )
      .length;

  Future<void> _reloadWallet() async {
    final generation = ++_walletLoadGeneration;
    CitizenWalletStateAccount? wallet;
    CitizenBalanceState<CitizenAccountBalance>? balance;
    var testBalance = BigInt.zero;
    var accountValidated = false;
    try {
      final loader = widget.currentWalletLoader;
      wallet = loader != null
          ? await loader()
          : await _paymentService!.getCurrentWallet(
              accountId: _selectedAccountId,
            );
      if (!mounted || generation != _walletLoadGeneration) return;
      if (wallet != null &&
          _selectedAccountId != null &&
          wallet.accountId != _selectedAccountId) {
        throw const OnchainPaymentException(
          OnchainPaymentErrorCode.walletMissing,
          '付款账户已变化，请重新选择',
        );
      }
      _selectedAccountId ??= wallet?.accountId;
      accountValidated = true;
      if (wallet != null) {
        final injected = widget.balanceLoader;
        if (injected != null) {
          testBalance = await injected(wallet.accountId);
        } else {
          final store = context.read<CitizenSdk>().balances;
          balance = store.accountState(wallet.accountId);
        }
      }
    } catch (e, st) {
      if (!accountValidated) wallet = null;
      if (!UserIsar.instance.isBusyError(e)) {
        AppLog.d('[链上交易] 当前钱包加载失败: $e\n$st');
      }
    }
    if (!mounted || generation != _walletLoadGeneration) return;
    final nextAccountId = _accountIdOf(wallet);
    final changed = nextAccountId != _accountIdOf(_currentWallet);
    _walletBalance = balance;
    setState(() {
      _currentWallet = wallet;
      _testBalance = testBalance;
      _loadingWallet = false;
      if (changed) _localTxRecords = [];
    });
    if (widget.chatParties == null) startTxAutoRefresh(nextAccountId);
  }

  Future<BigInt> _loadFinalizedBalance(
    String accountId, {
    bool forceRefresh = false,
  }) async {
    final balance = await context.read<CitizenSdk>().getAccountBalance(
      accountId,
      forceRefresh: forceRefresh,
    );
    return balance.freeFen;
  }

  Future<void> _reloadWalletAndLocalRecords() async {
    await _reloadWallet();
    if (widget.chatParties == null) await _loadLocalRecords();
  }

  /// 下拉刷新：余额 + 本地交易记录重载；`_refreshing` 驱动链状态读取 busy → / Pull-down refresh: balance + local transaction record overload; `_refreshing` driver chain status read busy →
  /// 触发轻节点连接即时重探（ChainProgressBanner 内部 `_loadProgress`）。 / Trigger light node connection instant re-probing (ChainProgressBanner internal `_loadProgress`).
  Future<void> _onPullRefresh() async {
    if (mounted) setState(() => _refreshing = true);
    try {
      await _reloadWalletAndLocalRecords();
      if (!mounted) return;
      final account = _currentWallet;
      if (account != null && widget.balanceLoader == null) {
        await context.read<CitizenSdk>().getAccountBalance(account.accountId);
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _openWalletTab() async {
    _dismissKeyboard();
    final picker = widget.walletPicker;
    final navigator = Navigator.of(context);
    final selected = picker != null
        ? await picker()
        : await navigator.push<PaymentAccountSelection>(
            MaterialPageRoute(
              builder: (_) =>
                  context.read<TransactionNavigation>().walletPicker(),
            ),
          );
    if (!mounted) {
      return;
    }
    if (selected != null) {
      _selectedAccountId = selected.accountId;
      await _reloadWalletAndLocalRecords();
    }
  }

  Future<void> _openContactsPage() async {
    _dismissKeyboard();
    const mode = ContactPickMode.pickForTransfer;
    final cid = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) =>
            widget.contactPageBuilder?.call(mode) ??
            context.read<TransactionNavigation>().contactPicker(mode),
      ),
    );
    if (!mounted || cid == null) return;
    await _resolveContact(cid);
  }

  // 联系人只传CID，地址必须来自当前已确认链绑定；迟到结果不能覆盖新输入。 / Contacts only transmit CID, and the address must come from the currently confirmed chain binding; the late result cannot overwrite the new input.
  Future<void> _resolveContact(String cid) async {
    final generation = ++_recipientGeneration;
    setState(() {
      _toController.clear();
      _recipientCid = cid;
      _resolvingRecipient = true;
      _recipientError = null;
    });
    try {
      final service = _paymentService;
      if (service == null) throw StateError('收款人链验证不可用');
      final recipient = await service.resolveRecipient(
        address: '',
        cidNumber: cid,
      );
      if (!mounted || generation != _recipientGeneration) return;
      setState(() => _toController.text = recipient.address);
    } catch (_) {
      if (!mounted || generation != _recipientGeneration) return;
      setState(() => _recipientError = '无法读取收款人有效钱包账户，请重新选择或填写地址');
    } finally {
      if (mounted && generation == _recipientGeneration) {
        setState(() => _resolvingRecipient = false);
      }
    }
  }

  void _clearRecipient() {
    _recipientGeneration++;
    _recipientCid = null;
    _resolvingRecipient = false;
    _recipientError = null;
  }

  void _showTransferError(String message) {
    if (widget.chatParties != null) {
      setState(() => _chatTransferError = message);
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _submit() async {
    final blockedReason = _submitBlockedReason;
    if (blockedReason != null) {
      if (mounted) {
        _showTransferError(blockedReason);
      }
      return;
    }
    if (_loadingWallet) {
      return;
    }
    if (_currentWallet == null) {
      _showTransferError(Language.of(context).uiPleaseCreateOrImport);
      if (widget.chatParties == null) await _openWalletTab();
      return;
    }

    final requestedAddress = _toController.text.trim();
    final requestedCid = _recipientCid;
    final chatParties = widget.chatParties;
    final symbol = _selectedSymbol;
    final amountRaw = _amountController.text.trim();
    if ((requestedCid == null && requestedAddress.isEmpty) ||
        amountRaw.isEmpty) {
      _showTransferError(Language.of(context).walletSelectARecipientOr);
      return;
    }
    final amountFen = parseFen(amountRaw);
    if (amountFen == null ||
        amountFen <= BigInt.zero ||
        amountFen.bitLength > 128) {
      _showTransferError(Language.of(context).invalidAmount);
      return;
    }
    final remark = _remarkController.text;
    final remarkBytes = utf8.encode(remark).length;
    // 预估手续费，展示确认对话框 / Estimated handling fee, display the confirmation dialog box
    if (_checkingBalance) return;
    final balanceAccountId = _currentWallet!.accountId;
    final readChatBindings = chatParties == null
        ? null
        : () => _paymentService!.resolveChatTransfer(
            payerCid: chatParties.payerCid,
            recipientCid: chatParties.recipientCid,
            payerAccountId: balanceAccountId,
          );
    setState(() {
      _checkingBalance = true;
      _chatTransferError = null;
    });
    final CitizenFeeSnapshot fees;
    final BigInt balanceFen;
    try {
      balanceFen =
          await (widget.balanceLoader?.call(balanceAccountId) ??
              _loadFinalizedBalance(balanceAccountId, forceRefresh: true));
      if (!mounted || _currentWallet?.accountId != balanceAccountId) return;
      fees = await _paymentService!.quoteFee(amountFen);
      final remarkLimit = remarkBytes == 0
          ? 0
          : await _paymentService!.readRemarkLimit(fees.bestBlock);
      if (!mounted ||
          _currentWallet?.accountId != balanceAccountId ||
          _amountController.text.trim() != amountRaw ||
          _remarkController.text != remark) {
        return;
      }
      if (remarkBytes > remarkLimit) {
        _showTransferError(
          Language.of(context).walletTheTransferMemoCannot(
            remarkLimit.toString(),
            remarkBytes.toString(),
          ),
        );
        return;
      }
      if (widget.balanceLoader != null) {
        setState(() => _testBalance = balanceFen);
      }
    } catch (_) {
      if (mounted) {
        _showTransferError(Language.of(context).balanceCheckFailed);
      }
      return;
    } finally {
      if (mounted) setState(() => _checkingBalance = false);
    }
    final OnchainRecipient recipient;
    final OnchainChatBindings? chatBindings;
    setState(() => _checkingBalance = true);
    try {
      chatBindings = await readChatBindings?.call();
      recipient =
          chatBindings?.recipient ??
          await _paymentService!.resolveRecipient(
            address: requestedAddress,
            cidNumber: requestedCid,
          );
      if (!mounted ||
          _recipientCid != requestedCid ||
          _toController.text.trim() != requestedAddress ||
          _amountController.text.trim() != amountRaw ||
          _remarkController.text != remark ||
          _currentWallet?.accountId != balanceAccountId) {
        return;
      }
    } on OnchainPaymentException catch (error) {
      if (mounted) _showTransferError(error.message);
      return;
    } on FormatException catch (error) {
      if (mounted) _showTransferError(error.message);
      return;
    } on Object {
      if (mounted) {
        _showTransferError(
          chatParties == null
              ? Language.of(context).walletTheRecipientSCurrent
              : '无法核对聊天双方的主账户，请稍后重试',
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _checkingBalance = false);
    }
    // 预填后发生换绑时先更新展示，必须由用户再次确认新的收款账户。 / After pre-filling, the display should be updated first when the binding is changed, and the user must confirm the new collection account again.
    if (requestedCid != null &&
        requestedAddress.isNotEmpty &&
        recipient.address != requestedAddress) {
      setState(() => _toController.text = recipient.address);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).recipientAccountChanged)),
      );
      return;
    }
    final toAddress = recipient.address;
    final feeFen =
        fees.feeFen + (remark.isNotEmpty ? fees.FLAT_FEE : BigInt.zero);

    // 余额校验：转账金额 + 手续费 ≤ 可用余额（余额 - ED） / Balance verification: transfer amount + handling fee ≤ available balance (balance - ED)
    final availableBalance = balanceFen - fees.existentialDepositFen;
    if (amountFen + feeFen > availableBalance) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletInsufficientBalanceAvailableGmb(
              (formatFen(availableBalance)).toString(),
              (formatFen(fees.existentialDepositFen)).toString(),
            ),
          ),
        ),
      );
      return;
    }
    // 收起焦点与软键盘:确认弹窗关闭时 Flutter 会把焦点还给之前的输入框、 / Close the focus and soft keyboard: Flutter will return the focus to the previous input box when the confirmation pop-up window is closed,
    // 误弹一次键盘(紧接着就是生物识别,键盘纯属多余)。进入确认流程即失焦, / I accidentally played the keyboard once (then it was biometric identification, and the keyboard was purely redundant). When you enter the confirmation process, you will lose focus.
    // 弹窗关闭后无焦点可恢复,键盘不再弹。 / After the pop-up window is closed, no focus can be restored, and the keyboard will no longer bounce.
    FocusManager.instance.primaryFocus?.unfocus();
    final payerName = chatBindings?.payer.address ?? _currentWallet!.name;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: chatBindings != null,
        title: Text(Language.of(dialogContext).confirmTransaction),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(Language.of(dialogContext).payerAccountValue(payerName)),
            if (recipient.cidNumber != null)
              Text(
                Language.of(dialogContext).recipientCidValue(
                  formatIdentityCidText(recipient.cidNumber!),
                ),
              ),
            if (requestedCid == null && requestedAddress.startsWith('0x'))
              Text(
                Language.of(
                  dialogContext,
                ).ethereumAddressValue(requestedAddress),
              ),
            Text(
              Language.of(
                dialogContext,
              ).recipientAccountValue(recipient.address),
            ),
            Text(
              Language.of(
                dialogContext,
              ).transferAmountValue(formatFen(amountFen), symbol),
            ),
            if (remark.isNotEmpty) ...[
              SizedBox(height: AppLayout.scaledValue(4)),
              Text(Language.of(dialogContext).transferMemoValue(remark)),
            ],
            SizedBox(height: AppLayout.scaledValue(4)),
            Text(
              Language.of(
                dialogContext,
              ).estimatedFeeValue(formatFen(feeFen), symbol),
            ),
            Divider(height: AppLayout.scaledValue(16)),
            Text(
              Language.of(
                dialogContext,
              ).transferTotalValue(formatFen(amountFen + feeFen), symbol),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(Language.of(dialogContext).confirmTransfer),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;
    if (_currentWallet?.accountId != balanceAccountId) {
      _showTransferError(Language.of(context).payerAccountChanged);
      return;
    }

    setState(() {
      _submitting = true;
    });
    var paymentStep = OnchainPaymentStep.preparation;
    CitizenTransactionHistoryRecord? observedRecord;
    var dialogClosed = false;
    bool canCloseSignedDialog() =>
        !dialogClosed &&
        mounted &&
        widget.dialog &&
        _currentWallet?.accountId == balanceAccountId &&
        ModalRoute.of(context)?.isCurrent == true;

    void closeSignedDialog() {
      if (!canCloseSignedDialog()) return;
      dialogClosed = true;
      Navigator.of(context).pop();
    }

    bool showReconciled([CitizenSdkErrorCode? code]) {
      final feedback = onchainTransactionFeedback(
        step: paymentStep,
        record: observedRecord,
        errorCode: code,
      );
      if (feedback == null) return false;
      if (feedback.succeeded) _clearTransferForm();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(feedback.message)));
      return true;
    }

    try {
      final recipientCid = recipient.cidNumber;
      if (chatBindings != null) {
        final OnchainChatBindings current;
        try {
          current = await readChatBindings!();
        } on OnchainPaymentException {
          rethrow;
        } on Object {
          if (mounted) {
            _showTransferError('无法核对聊天双方的主账户，本次交易已停止');
          }
          return;
        }
        if (!mounted ||
            widget.chatParties != chatParties ||
            _amountController.text.trim() != amountRaw ||
            _remarkController.text != remark ||
            _currentWallet?.accountId != balanceAccountId) {
          return;
        }
        if (!current.payer.matchesBinding(chatBindings.payer) ||
            !current.recipient.matchesBinding(chatBindings.recipient)) {
          _showTransferError('聊天双方的账户绑定已变化，请重新确认');
          return;
        }
      } else if (recipientCid != null) {
        final OnchainRecipient current;
        try {
          current = await _paymentService!.resolveRecipient(
            address: recipient.address,
            cidNumber: recipientCid,
          );
        } on Object {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(Language.of(context).walletTheRecipientSCurrent),
              ),
            );
          }
          return;
        }
        if (!mounted ||
            _recipientCid != recipientCid ||
            _toController.text.trim() != requestedAddress ||
            _amountController.text.trim() != amountRaw ||
            _remarkController.text != remark ||
            _currentWallet?.accountId != balanceAccountId) {
          return;
        }
        // 确认期间换绑也必须重新审阅，包括同地址的绑定版本变化。
        if (!current.matchesBinding(recipient)) {
          setState(() => _toController.text = current.address);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(Language.of(context).recipientAccountChanged),
            ),
          );
          return;
        }
      }
      final wallet = _currentWallet!;
      final sdk = context.read<CitizenSdk>();
      final history = context.read<WalletTransactionHistoryService>();
      final onTransferRecorded = widget.onTransferRecorded;
      final network = onTransferRecorded == null
          ? null
          : _paymentService!.network;
      final prepared = await _paymentService!.prepareTransfer(
        OnchainPaymentDraft(
          sourceAccountId: balanceAccountId,
          toAddress: toAddress,
          recipient: recipient,
          amountFen: amountFen,
          symbol: symbol,
          remark: remark,
        ),
      );
      final stillDefault =
          chatBindings == null ||
          await _paymentService!.getCurrentWallet().then<bool>(
            (account) => account?.accountId == balanceAccountId,
            onError: (Object _) => false,
          );
      if (!mounted ||
          _currentWallet?.accountId != balanceAccountId ||
          !stillDefault) {
        await sdk.cancelPreparedTransaction(prepared.preparationId);
        throw const OnchainPaymentException(
          OnchainPaymentErrorCode.walletMissing,
          '付款账户已变化，请重新确认',
        );
      }
      paymentStep = OnchainPaymentStep.execution;
      final completed = await history.trackTransfer(
        sdk: sdk,
        prepared: prepared,
        amountFen: amountFen,
        fromAddress: wallet.cc58Address,
        toAddress: toAddress,
        remark: remark,
        onSigned: onTransferRecorded == null
            ? null
            : (record) {
                return onTransferRecorded(
                  WalletTransferReference(
                    genesisHash: network!.genesisHash.toLowerCase(),
                    txHash: record.transactionHash.toLowerCase(),
                    payerAccount: record.sourceAccountId,
                    recipientAccount: citizenAccountIdFromBytes(
                      citizenAccountIdBytesFromCc58(network, toAddress),
                    ),
                    amountFen: amountFen,
                  ),
                );
              },
        onRecord: (record) {
          observedRecord = record;
          // 已签记录即可关闭原表单，结果提示和链上终态不作为关窗条件。
          if (canCloseSignedDialog()) {
            try {
              showReconciled();
            } finally {
              closeSignedDialog();
            }
          }
        },
        execute: () async => completeCitizenTransaction(
          await sdk.executePreparedTransaction(prepared.preparationId),
          requestResponse: (pending) {
            paymentStep = OnchainPaymentStep.externalSignature;
            if (!mounted) return Future<String?>.value();
            return showCitizenSdkQrResponse(
              context,
              request: pending.qrRequest,
              expiresAt: BigInt.from(
                pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
              ),
            );
          },
          consumeResponse: sdk.consumePreparedTransactionQrResponse,
          cancelExecution: sdk.cancelPreparedTransactionExecution,
        ),
      );
      if (!mounted ||
          dialogClosed ||
          _currentWallet?.accountId != balanceAccountId) {
        return;
      }
      if (completed == null) {
        throw const AccountSecurityException('交易签名已取消');
      }

      final txHash = '0x${_toHex(completed.transactionHash)}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_executionMessage(completed, txHash))),
      );
      _clearTransferForm();
      closeSignedDialog();
    } on AccountSecurityException catch (e) {
      if (!mounted) {
        return;
      }
      _showTransferError(e.message);
    } on OnchainPaymentException catch (e) {
      if (!mounted) {
        return;
      }
      _showTransferError(e.message);
    } on CitizenSdkException catch (e) {
      // 诊断仅含固定步骤和SDK枚举；不得记录错误描述、账户或交易载荷。 / The diagnosis only includes fixed steps and SDK enumerations; error descriptions, accounts or transaction loads shall not be recorded.
      final method = switch (e.method) {
        'prepareTransaction' => 'prepareTransaction',
        'executePreparedTransaction' => 'executePreparedTransaction',
        'consumePreparedTransactionQrResponse' =>
          'consumePreparedTransactionQrResponse',
        _ => 'unknown',
      };
      AppLog.d(
        '[链上交易] step=${paymentStep.name} code=${e.code.name} '
        'stage=${e.stage.name} method=$method',
      );
      if (!mounted ||
          dialogClosed ||
          _currentWallet?.accountId != balanceAccountId) {
        return;
      }
      if (showReconciled(e.code)) {
        if (observedRecord != null) closeSignedDialog();
        return;
      }
      _showTransferError(onchainPaymentFailureText(paymentStep, e.code));
    } catch (e) {
      if (!mounted || dialogClosed) {
        return;
      }
      // 未分类异常不得把可能携带交易内容的原始描述写入日志或弹窗。 / Unclassified anomalies shall not write the original description that may carry the transaction content into the log or pop-up window.
      AppLog.d('[链上交易] 未分类异常类型: ${e.runtimeType}');
      if (_currentWallet?.accountId != balanceAccountId) return;
      if (showReconciled()) {
        if (observedRecord != null) closeSignedDialog();
        return;
      }
      _showTransferError(Language.of(context).uiTransactionAbnormalPleaseTry);
    } finally {
      if (mounted && !dialogClosed) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  void _clearTransferForm() {
    if (widget.chatParties == null) {
      _toController.clear();
      _clearRecipient();
    }
    _amountController.clear();
    _remarkController.clear();
  }

  String _executionMessage(
    CitizenTransactionExecutionCompleted completed,
    String txHash,
  ) {
    return switch (completed.resolution) {
      CitizenTransactionResolution.finalizedSuccess => '交易已完成，tx=$txHash',
      CitizenTransactionResolution.finalizedFailed => '交易已最终失败，tx=$txHash',
      CitizenTransactionResolution.poolRejected => '交易池已拒绝，tx=$txHash',
    };
  }

  void _dismissKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

  Widget _buildFieldLabel(String label) {
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaledValue(8)),
      child: Text(
        label,
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: AppLayout.scaledValue(14),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildStatusMetric({required String label, required int count}) {
    return Expanded(
      child: Text(
        '$label $count',
        maxLines: 1,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: AppLayout.scaledValue(13),
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  // 大字体或窄弹窗将金额与币种纵排，字段及输入控制器仍与交易Tab共用。 / Stack amount and currency for large text or narrow dialogs, keeping the same fields and controllers.
  Widget _buildAmountFields() {
    final amount = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildFieldLabel(Language.of(context).amount),
        TextField(
          controller: _amountController,
          focusNode: _amountFocus,
          onTapOutside: (_) => _dismissKeyboard(),
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _dismissKeyboard(),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [ThousandSeparatorFormatter()],
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: AppLayout.scaledValue(14),
          ),
          decoration: transactionFieldDecoration(
            hintText: Language.of(context).amountHint,
          ),
        ),
      ],
    );
    final currency = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildFieldLabel(Language.of(context).currency),
        InputDecorator(
          decoration: transactionFieldDecoration(hintText: '').copyWith(
            // 缩窄币种区时只收紧左右留白，保留图标尺寸和输入框高度。
            contentPadding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(6),
              vertical: AppLayout.scaledValue(14),
            ),
          ),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                // 标志只辅助识别，GMB文本保留币种语义。 / The mark is decorative; GMB retains the currency semantics.
                ExcludeSemantics(
                  child: Image.asset(
                    'packages/citizen_assets/logo/mark256.png',
                    width: 18,
                    height: 18,
                    color: AppTheme.primary,
                    colorBlendMode: BlendMode.srcIn,
                    filterQuality: FilterQuality.high,
                  ),
                ),
                SizedBox(width: AppLayout.scaledValue(6)),
                Text(
                  'GMB',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: AppLayout.scaledValue(14),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < AppLayout.scaledValue(280) ||
            MediaQuery.textScalerOf(context).scale(14) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              amount,
              SizedBox(height: AppLayout.scaledValue(16)),
              currency,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: amount),
            SizedBox(width: AppLayout.scaledValue(12)),
            SizedBox(width: AppLayout.scaledValue(90), child: currency),
          ],
        );
      },
    );
  }

  Widget _buildSubmitCard() {
    return Container(
      decoration: widget.dialog
          ? null
          : AppTheme.cardDecoration(radius: AppTheme.radiusLg),
      child: Padding(
        padding: widget.dialog
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!widget.dialog && _currentWallet != null)
              Padding(
                padding: EdgeInsets.only(bottom: AppLayout.scaledValue(18)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Transform.rotate(
                      angle: 0.785398,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          AppLayout.scaledValue(6),
                        ),
                        child: Image.asset(
                          'packages/citizen_assets/icons/icons8-96.png',
                          width: AppLayout.scaledValue(22),
                          height: AppLayout.scaledValue(22),
                        ),
                      ),
                    ),
                    SizedBox(width: AppLayout.scaledValue(6)),
                    Text(
                      Language.of(
                        context,
                      ).walletBalanceValue(_balanceText, 'GMB'),
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(14),
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            if (widget.chatParties == null) ...[
              _buildFieldLabel(
                _recipientCid == null
                    ? Language.of(context).recipientAddress
                    : Language.of(context).recipientCidValue(
                        formatIdentityCidText(_recipientCid!),
                      ),
              ),
              TextField(
                controller: _toController,
                focusNode: _toFocus,
                onTapOutside: (_) => _dismissKeyboard(),
                onChanged: (_) => setState(_clearRecipient),
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: AppLayout.scaledValue(14),
                ),
                decoration:
                    transactionFieldDecoration(
                      hintText: Language.of(context).recipientAddressHint,
                      suffixIcon: AddressScanButton(
                        onAddressScanned: (accountAddress) => setState(() {
                          _toController.text = accountAddress;
                          _clearRecipient();
                        }),
                      ),
                    ).copyWith(
                      helperText: _resolvingRecipient
                          ? Language.of(context).resolvingRecipient
                          : null,
                      errorText: _recipientError,
                    ),
              ),
              SizedBox(height: AppLayout.scaledValue(16)),
            ],
            _buildAmountFields(),
            SizedBox(height: AppLayout.scaledValue(16)),
            _buildFieldLabel(Language.of(context).memoOptional),
            Stack(
              children: [
                TextField(
                  controller: _remarkController,
                  focusNode: _remarkFocus,
                  onTapOutside: (_) => _dismissKeyboard(),
                  minLines: 3,
                  maxLines: 3,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: AppLayout.scaledValue(14),
                  ),
                  decoration:
                      transactionFieldDecoration(
                        hintText: Language.of(context).memoFeeNotice,
                      ).copyWith(
                        contentPadding: const EdgeInsets.fromLTRB(
                          14,
                          14,
                          14,
                          32,
                        ),
                      ),
                ),
                Positioned(
                  right: AppLayout.scaledValue(12),
                  bottom: AppLayout.scaledValue(10),
                  child: Text(
                    Language.of(context).memoBytes(_transferRemarkBytes),
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(12),
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            if (_chatTransferError case final String error)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error,
                  style: const TextStyle(color: AppTheme.danger),
                ),
              ),
            SizedBox(height: AppLayout.scaledValue(14)),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _canSubmit ? _submit : null,
                child: Text(
                  _submitting
                      ? Language.of(context).signingTransaction
                      : Language.of(context).signTransaction,
                ),
              ),
            ),
            if (!widget.dialog) ...[
              // 链状态决定表单是否可提交，备注在报价块上校验。 / The chain status determines whether the form can be submitted, and the notes are checked on the quotation block.
              Padding(
                padding: EdgeInsets.only(
                  top: AppLayout.scaledValue(18),
                  bottom: AppLayout.scaledValue(12),
                ),
                child: const Divider(color: AppTheme.divider),
              ),
              // 展示口径只有三态；inBlock 未获最终性确认，归入“待确认”。 / The UI exposes only three states; inBlock is not finalized and is displayed as pending confirmation.
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _buildStatusMetric(label: '待确认', count: _waitingCount),
                  SizedBox(
                    height: AppLayout.scaledValue(18),
                    child: const VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: AppTheme.divider,
                    ),
                  ),
                  _buildStatusMetric(
                    label: '已确认',
                    count: _countByStatus(LocalTxStore.statusFinalized),
                  ),
                  SizedBox(
                    height: AppLayout.scaledValue(18),
                    child: const VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: AppTheme.divider,
                    ),
                  ),
                  _buildStatusMetric(
                    label: '失败',
                    count: _countByStatus(LocalTxStore.statusFailed),
                  ),
                  InkWell(
                    onTap: _currentWallet != null
                        ? () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => TransactionHistoryPage(
                                  accountAddress: _currentWallet!.cc58Address,
                                  accountId: _currentWallet!.accountId,
                                ),
                              ),
                            );
                          }
                        : null,
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(AppLayout.scaledValue(6)),
                      child: Icon(
                        Icons.chevron_right,
                        size: AppLayout.scaledValue(22),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.balanceLoader != null) return _buildBalanceView(context);
    return ChainBalanceScope(
      accountIds: _currentWallet == null
          ? const <String>[]
          : [_currentWallet!.accountId],
      builder: (context, _) => _buildBalanceView(context),
    );
  }

  Widget _buildBalanceView(BuildContext context) {
    if (widget.dialog) {
      return PopScope(
        canPop: !_submitting && !_checkingBalance,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 不显示链状态栏，但仍订阅同一SDK状态并执行原提交门禁。 / Keep the same SDK status subscription and submit gates without a visible banner.
            ChainProgressBanner(
              onProgressChanged: _handleChainProgressChanged,
              onErrorChanged: _handleChainProgressErrorChanged,
            ),
            _buildSubmitCard(),
          ],
        ),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: Language.of(context).uiMyAddressBook,
                    onPressed: _openContactsPage,
                    icon: SvgPicture.asset(
                      'packages/citizen_assets/icons/contact-round.svg',
                      width: AppLayout.scaled(context, 22),
                      height: AppLayout.scaled(context, 22),
                      colorFilter: const ColorFilter.mode(
                        AppTheme.primary,
                        BlendMode.srcIn,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: widget.chainStatusInHeader
                          ? ChainProgressBanner(
                              margin: EdgeInsets.zero,
                              busy: _refreshing,
                              showInlineStatus: true,
                              onProgressChanged: _handleChainProgressChanged,
                              onErrorChanged: _handleChainProgressErrorChanged,
                            )
                          : Text(
                              widget.title!,
                              style: TextStyle(
                                fontSize: AppLayout.scaled(context, 20),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                    ),
                  ),
                  // 付款源属于交易页本地选择；向辅助技术公开当前账户序号，避免只读到选择按钮。 / The transaction page selects the payment source locally; expose the current account index to assistive technology so it does not announce only the selection button.
                  MergeSemantics(
                    child: Semantics(
                      value: _currentWallet == null
                          ? null
                          : '当前付款账户：#${_currentWallet!.accountIndex}',
                      child: IconButton(
                        tooltip: Language.of(context).uiChooseATradingWallet,
                        onPressed: _openWalletTab,
                        icon: SvgPicture.asset(
                          'packages/citizen_assets/icons/wallet.svg',
                          width: AppLayout.scaled(context, 22),
                          height: AppLayout.scaled(context, 22),
                          colorFilter: const ColorFilter.mode(
                            AppTheme.primary,
                            BlendMode.srcIn,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!widget.chainStatusInHeader)
              ChainProgressBanner(
                busy: _refreshing,
                onProgressChanged: _handleChainProgressChanged,
                onErrorChanged: _handleChainProgressErrorChanged,
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _onPullRefresh,
                child: ListView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
                  children: [
                    if (widget.extraEntriesBuilder != null)
                      ...widget.extraEntriesBuilder!(context),
                    if (_currentWallet == null && !_loadingWallet)
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: AppLayout.scaled(context, 12),
                        ),
                        child: Container(
                          decoration: AppTheme.cardDecoration(),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  Language.of(
                                    context,
                                  ).walletNoWalletIsAvailable,
                                ),
                                SizedBox(height: AppLayout.scaled(context, 8)),
                                FilledButton(
                                  onPressed: _openWalletTab,
                                  child: Text(
                                    Language.of(context).uiGoToCreateImport,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    _buildSubmitCard(),
                    SizedBox(height: AppLayout.scaled(context, 24)),
                  ],
                ),
              ),
            ),
            // AppShell的外层Scaffold可能已消费键盘insets，以真实输入焦点判断。 / The outer Scaffold of AppShell may have consumed the keyboard insets to judge by the real input focus.
            if (_editingInput)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const ValueKey('transaction-hide-keyboard'),
                  onPressed: _dismissKeyboard,
                  icon: const Icon(Icons.keyboard_hide_outlined),
                  label: Text(Language.of(context).uiHideKeyboard),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _handleChainProgressChanged(CitizenChainSyncStatus? progress) {
    if (!mounted) return;
    setState(() {
      _chainProgress = progress;
    });
  }

  void _handleChainProgressErrorChanged(String? error) {
    if (!mounted) return;
    setState(() {
      _chainProgressError = error;
    });
  }

  int get _transferRemarkBytes => utf8.encode(_remarkController.text).length;

  bool get _canSubmit =>
      !_submitting &&
      !_checkingBalance &&
      !_loadingWallet &&
      _currentWallet != null &&
      _submitBlockedReason == null;

  String? get _submitBlockedReason {
    if (_resolvingRecipient) return '正在读取收款账户，请稍后再试';
    if (_recipientError != null) return _recipientError;
    if (_submitting ||
        _checkingBalance ||
        _loadingWallet ||
        _currentWallet == null) {
      return null;
    }
    final progress = _chainProgress;
    if (progress == null) {
      return _chainProgressError ?? '正在读取区块链状态，请稍后再试';
    }
    if (progress.peerCount == BigInt.zero) {
      return '轻节点尚未连接到区块链网络，请等待至少 1 个 peer';
    }
    if (progress.isSyncing) {
      return '轻节点仍在验证或同步链状态，完成后才能签名交易';
    }
    if (!progress.isUsable) {
      return _chainProgressError ?? '区块链状态尚未就绪，请稍后再试';
    }
    return null;
  }
}

String _toHex(List<int> bytes) {
  const chars = '0123456789abcdef';
  final buf = StringBuffer();
  for (final b in bytes) {
    buf
      ..write(chars[(b >> 4) & 0x0f])
      ..write(chars[b & 0x0f]);
  }
  return buf.toString();
}
