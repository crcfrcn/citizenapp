// 定义钱包导航入口和共用链上余额卡片。

import 'package:citizen_storage/user.dart' as wallet_store show Entry;
import 'package:citizen_chain/balance.dart';
import 'dart:async';
import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/theme.dart';

// 定义钱包发出的跨业务页面和弹窗导航意图。 / Define the cross-business page and pop-up navigation intention sent by the wallet.

// 钱包只发出页面/弹窗意图；跨包入口由根App装配，充值返回本次到账结果。 / The wallet only sends the page/pop-up window intention; the cross-package entrance is assembled by the root App, and the recharge returns the result of this arrival.
/// 选择结果只属于当前表单；目录修订用于拒绝选择期间目录变化，不更改SDK默认账户。 / The selection result only belongs to the current form; the directory revision is used to reject the directory change during the selection period and does not change the SDK default account.
class PaymentAccountSelection {
  const PaymentAccountSelection({
    required this.accountId,
    required this.revision,
  });
  final String accountId;
  final BigInt revision;
}

final class WalletNavigation {
  const WalletNavigation({
    required this.history,
    required this.transfer,
    required this.topup,
    required this.pettyWallet,
    required this.identity,
    required this.recordDetail,
    this.onWalletReady,
  });
  final Future<void> Function(BuildContext context, {required String accountId})
  transfer;
  final Widget Function({
    required String accountAddress,
    required String accountId,
  })
  history;
  final Future<bool?> Function(
    BuildContext context, {
    required String accountId,
    required String token,
  })
  topup;
  final Widget Function({required String accountId}) pettyWallet;
  final Widget Function() identity;
  final Widget Function({required wallet_store.Entry record}) recordDetail;
  final Future<void> Function(BuildContext, CitizenWalletState)? onWalletReady;
}

// 展示可见账户在SDK验证最终块上的精确链上总余额。 / Display the exact total balance on the chain of the visible account on the final block of SDK verification.

/// 钱包详情页主视觉中的链上余额区。 / The on-chain balance area in the main visual of the wallet details page.
///
/// - SDK读取已验证finalized块，字段为totalFen（free + reserved），换算成元展示。 / - SDK reads the verified finalized block, the field is totalFen (free + reserved), and the conversion is displayed into elements.
/// - 页面可见性由 ChainBalanceScope 登记，更新由 SDK 最终区块统一驱动。 / - Page visibility is registered by ChainBalanceScope, and updates are uniformly driven by the final block of SDK.
/// - 在账户详情绿色卡片内展示，金额行只显示一次小字“元”。 / Display inside the green account detail card with one smaller yuan unit.
/// - 加载态:金额位显示「— 元」占位。 / - Loading status: the amount bit shows "- yuan" occupied.
/// - 错误态:金额位显示「查询失败,点击刷新」,点击触发 [refresh()]。 / - Error state: The amount bit shows "query failed, click refresh", click to trigger [refresh()].
class WalletOnchainBalanceCard extends StatefulWidget {
  const WalletOnchainBalanceCard({
    super.key,
    required this.wallet,
    this.balanceLoader,
  });

  final CitizenWalletStateAccount wallet;

  /// Widget 测试可注入；正式页面始终从 CitizenSDK finalized 余额接口读取。 / Widget test can be injected; the official page is always read from the CitizenSDK finalized balance interface.
  final Future<CitizenAccountBalance> Function(String accountId)? balanceLoader;

  @override
  State<WalletOnchainBalanceCard> createState() =>
      WalletOnchainBalanceCardState();
}

/// 状态只绑定 SDK 唯一余额，不向父页面暴露独立刷新命令。 / The status only binds the unique balance of the SDK, and does not expose the independent refresh command to the parent page.
class WalletOnchainBalanceCardState extends State<WalletOnchainBalanceCard> {
  late CitizenBalanceState<CitizenAccountBalance> _balance;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  void _bind() {
    final loader = widget.balanceLoader;
    _balance = loader == null
        ? (context.read<CitizenBalances?>() ??
                  context.read<CitizenSdk>().balances)
              .accountState(widget.wallet.accountId)
        : CitizenBalanceState((_) => loader(widget.wallet.accountId));
    if (loader != null) {
      _balance.addListener(_changed);
      unawaited(_balance.load());
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant WalletOnchainBalanceCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wallet.accountId != widget.wallet.accountId ||
        oldWidget.balanceLoader != widget.balanceLoader) {
      if (oldWidget.balanceLoader != null) _balance.removeListener(_changed);
      _bind();
    }
  }

  @override
  void dispose() {
    if (widget.balanceLoader != null) _balance.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.balanceLoader != null) return _buildBalanceView(context);
    return ChainBalanceScope(
      accountIds: [widget.wallet.accountId],
      builder: (context, _) => _buildBalanceView(context),
    );
  }

  Widget _buildBalanceView(BuildContext context) {
    return Padding(
      key: const ValueKey('wallet-onchain-balance-section'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            Language.of(context).accountBalance,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 14),
              fontWeight: FontWeight.w500,
              color: Colors.white.withAlpha(190),
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          _buildAmountSection(),
          if (_balance.hasError && _balance.value != null)
            Text(
              Language.of(context).walletRefreshFailedShowingThe,
              style: TextStyle(color: Colors.white70),
            ),
        ],
      ),
    );
  }

  /// 金额区:根据状态切换占位 / 错误提示 / 正常金额。 / Amount area: switch the place / error prompt / normal amount according to the status.
  Widget _buildAmountSection() {
    // 错误态:点击再次触发刷新。 / Error state: Click to trigger the refresh again.
    if (_balance.hasError && _balance.value == null) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          onTap: () => unawaited(_balance.load(forceRefresh: true)),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: AppLayout.scaledValue(44)),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                Language.of(context).uiQueryFailedClickRefresh,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(15),
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      );
    }
    // 加载态 / 初始态：金额与单位分开排版，确保单位仅出现一次。 / Loading state / initial state: the amount is typeset separately from the unit to ensure that the unit only appears once.
    if (_balance.value == null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            '—',
            style: TextStyle(
              fontSize: AppLayout.scaledValue(44),
              fontWeight: FontWeight.w700,
              color: Colors.white70,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(6)),
          Text(
            Language.of(context).uiYuan547,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(22),
              fontWeight: FontWeight.w700,
              color: Colors.white70,
            ),
          ),
        ],
      );
    }
    // 正常态：保留系统设置后的实际字号；大额或大字体超出卡片时横向查看， / Normal state: keep the actual font size set by the system; view horizontally when the large amount or large font exceeds the card,
    // 不使用 FittedBox 把用户主动放大的文字重新缩小。 / Do not use FittedBox to re-shrink the text that the user actively enlarges.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            formatFen(_balance.value!.totalFen),
            style: TextStyle(
              fontSize: AppLayout.scaledValue(44),
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(6)),
          Text(
            Language.of(context).uiYuan547,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(22),
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}
