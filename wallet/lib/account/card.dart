// 账户详情卡片、操作及账户二维码。 / Account detail cards, actions and account QR codes.

import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_wallet/history/item.dart' show LocalTxRecordTile;
import 'package:citizen_wallet/view.dart'
    show WalletNavigation, WalletOnchainBalanceCard;

import 'package:citizen_system/theme.dart';
import 'package:citizen_offchain/rpc.dart'
    show ClearingBalance, ClearingBalances;

import 'dart:async';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:citizen_offchain/bank.dart'
    show ClearingBankBinding, ClearingBankDirectory;
import 'package:citizen_scanner/display.dart' show AppQrImage;
import 'package:language/language.dart';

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
  bool _bindingLoaded = false;
  bool _bindingFailed = false;
  bool _pettyOpening = false;
  int _bindingRead = 0;
  bool _topupOpening = false;
  ClearingBalance? _clearing;

  String get _balanceText {
    if (!_bindingLoaded) return '读取中';
    if (_bindingFailed) return '绑定待核对';
    if (_clearing == null) return '未绑定';
    final value = _clearing?.value;
    if (value != null) {
      return '${formatFen(value)} 元';
    }
    return _clearing?.hasError == true ? '节点不可达' : '读取中';
  }

  @override
  void initState() {
    super.initState();
    unawaited(refresh(forceRefresh: false));
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _unbind() {
    _clearing?.removeListener(_changed);
    _clearing = null;
  }

  @override
  void didUpdateWidget(covariant WalletActionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId) {
      _unbind();
      _bindingLoaded = false;
      _bindingFailed = false;
      unawaited(refresh(forceRefresh: false));
    }
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  ClearingBankDirectory _directory() =>
      context.read<ClearingBankDirectory?>() ??
      ClearingBankDirectory(chain: context.read<CitizenSdk>());

  Future<void> refresh({bool forceRefresh = true}) async {
    final accountId = widget.accountId;
    final read = ++_bindingRead;
    ClearingBankBinding? bank;
    var failed = false;
    try {
      bank = await _directory().fetchUserBank(accountId);
    } catch (_) {
      failed = true;
    }
    if (!mounted || read != _bindingRead || widget.accountId != accountId) {
      return;
    }
    _unbind();
    final balance = bank == null
        ? null
        : ClearingBalances.instance.state(
            network: context.read<CitizenNetwork>(),
            accountId: accountId,
            wssUrl: bank.endpoint.wssUrl,
          );
    _clearing = balance;
    balance?.addListener(_changed);
    setState(() {
      _bindingLoaded = true;
      _bindingFailed = failed;
    });
    await balance?.load(forceRefresh: forceRefresh);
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
