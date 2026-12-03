// 零钱账户、存款和取款页面。 / Change account, deposit and withdrawal page.

import 'dart:async';
import 'package:citizen_offchain/bank.dart'
    show ClearingBankBinding, ClearingBankDirectory;
import 'package:citizen_offchain/rpc.dart'
    show ClearingBalance, ClearingBalances;
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_offchain/chain.dart' show OnchainClearingBankChain;
import 'package:language/language.dart';

// 展示清算零钱包余额及充值、提现和清算行管理入口。 / Display the clearing coin purse balance and the top-up, withdrawal and clearing bank management entrance.

/// 零钱包详情页(链下清算行零钱包)。 / Coin purse details page (off-chain clearing line coin purse).
///
/// 从账户详情「零钱包」按钮进入。承接原动作卡上的「充值到清算行」入口,并提供: / Enter from the account details "Coin Wallet" button. Undertake the entrance of "top-up to the clearing bank" on the original action card, and provide:
/// - 零钱包余额(节点端 `offchain_queryBalance`); / - Coin wallet balance (node end `offchain_queryBalance`);
/// - 充值到清算行(链上账户 → 清算行零钱包,原 `DepositPage`); / - Recharge to the clearing bank (on-chain account → clearing bank coin purse, original `DepositPage`);
/// - 提现到链上(清算行 → 链上账户,`WithdrawPage`)。 / - Withdraw cash to the chain (clearing line → on-chain account, `WithdrawPage`).
/// 一律按 `account_id` 键控,单钱包多账户下每账户独立零钱包。 / All are controlled by pressing `account_id`, and each account is independent coin purse under multiple accounts in a single wallet.
class PettyWalletPage extends StatefulWidget {
  const PettyWalletPage({super.key, required this.accountId});

  /// 该账户链账户主键(0x+64hex)。 / The primary key of the account chain (0x+64hex).
  final String accountId;

  @override
  State<PettyWalletPage> createState() => _PettyWalletPageState();
}

class _PettyWalletPageState extends State<PettyWalletPage> {
  late final ClearingBankDirectory _directory;
  ClearingBankBinding? _walletBinding;
  ClearingBalance? _walletBalance;
  bool _loading = true;
  bool _failed = false;
  bool _opening = false;
  int _bindingRead = 0;

  String get _balanceText {
    if (_loading) return '查询中';
    if (_failed) return '绑定待核对';
    if (_walletBinding == null) return '未绑定';
    final value = _walletBalance?.value;
    if (value != null) return '¥${formatFen(value)}';
    return _walletBalance?.hasError == true ? '节点不可达' : '查询中';
  }

  @override
  void initState() {
    super.initState();
    _directory =
        context.read<ClearingBankDirectory?>() ??
        ClearingBankDirectory(chain: context.read<CitizenSdk>());
    unawaited(_loadBalance());
  }

  void _walletChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant PettyWalletPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId) {
      _walletBinding = null;
      unawaited(_loadBalance());
    }
  }

  @override
  void dispose() {
    _walletBalance?.removeListener(_walletChanged);
    super.dispose();
  }

  // 下拉和返回都重新核对节点，再刷新当前清算行的余额。 / Pull down and return to check the node again, and then refresh the balance of the current clearing line.
  Future<void> _loadBalance({bool forceRefresh = false}) async {
    final accountId = widget.accountId;
    final read = ++_bindingRead;
    setState(() => _loading = true);
    ClearingBankBinding? bank;
    var failed = false;
    try {
      bank = await _directory.fetchUserBank(accountId);
    } catch (_) {
      failed = true;
    }
    if (!mounted || read != _bindingRead) return;
    _walletBalance?.removeListener(_walletChanged);
    final balance = bank == null
        ? null
        : ClearingBalances.instance.state(
            network: context.read<CitizenNetwork>(),
            accountId: accountId,
            wssUrl: bank.endpoint.wssUrl,
          );
    balance?.addListener(_walletChanged);
    setState(() {
      _walletBinding = bank;
      _walletBalance = balance;
      _loading = false;
      _failed = failed;
    });
    await balance?.load(forceRefresh: forceRefresh);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).pettyWallet),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadBalance(forceRefresh: true),
        child: ListView(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Container(
              padding: EdgeInsets.all(AppLayout.scaled(context, 20)),
              decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _walletBinding?.title ??
                        Language.of(context).uiClearingBank,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 10)),
                  Text(
                    _balanceText,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 28),
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 4)),
                  Text(
                    Language.of(context).walletPettyWalletBalanceOff,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            _ActionTile(
              icon: Icons.arrow_circle_down_outlined,
              title: '充值到清算行',
              subtitle: '从链上账户转入清算行零钱包',
              onTap: () => _open(withdraw: false),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            _ActionTile(
              icon: Icons.arrow_circle_up_outlined,
              title: '提现到链上',
              subtitle: '从零钱包提现回链上账户',
              onTap: () => _open(withdraw: true),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open({required bool withdraw}) async {
    if (_opening) return;
    _opening = true;
    final accountId = widget.accountId;
    try {
      final reload = _loadBalance();
      final read = _bindingRead;
      await reload;
      if (!mounted || widget.accountId != accountId || read != _bindingRead) {
        return;
      }
      final bank = _walletBinding;
      if (bank == null || _loading) {
        final message = _failed || _loading ? '无法核对当前清算行，请重试' : '请先绑定清算行';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final submitted = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => withdraw
              ? WithdrawPage(
                  accountId: accountId,
                  directory: _directory,
                  bank: bank,
                )
              : DepositPage(
                  accountId: accountId,
                  directory: _directory,
                  bank: bank,
                ),
        ),
      );
      if (mounted) await _loadBalance(forceRefresh: submitted == true);
    } finally {
      _opening = false;
    }
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
          child: Row(
            children: [
              Container(
                width: AppLayout.scaled(context, 44),
                height: AppLayout.scaled(context, 44),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(26),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: AppLayout.scaled(context, 22),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 14)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 16),
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaled(context, 2)),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaled(context, 18),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 填写并确认向当前绑定清算行充值，提交前复核链状态及费用。 / Fill in and confirm the recharge to the current binding clearing bank, and review the chain status and fees before submission.

/// 扫码支付清算体系 Step 1 新增:**充值** L3 自持账户 → 清算行主账户。 / Scan code payment clearing system Step 1 New addition: ** top-up ** L3 self-holding account → clearing bank main account.
///
///
/// - 充值前重新核对清算行，资金由链端按当前绑定划入清算账户。 / - Recheck the clearing bank before recharging, and the funds will be transferred from the chain to the clearing account according to the current binding.
/// - 链上费由 SDK 读取链上报价，由 runtime 唯一 `RuntimeFeeRouter` 指定签名者付款。 / - The on-chain fee is read by the SDK and paid by the unique `RuntimeFeeRouter` designated signer of runtime.
/// - 钱包账户由 CitizenSDK 严格分流：热账户本机签名，冷账户交给独立公民钱包扫码。 / - Wallet accounts are strictly diverted by CitizenSDK: hot accounts are signed locally, and cold accounts are handed over to independent CitizenWallet to scan the code.
class DepositPage extends StatefulWidget {
  const DepositPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.bank,
  });

  /// L3 用户的规范 AccountId，用于读取绑定和签名。 / L3 user's specification AccountId is used to read binding and signature.
  final String accountId;
  final ClearingBankDirectory directory;
  final ClearingBankBinding bank;

  @override
  State<DepositPage> createState() => _DepositPageState();
}

class _DepositPageState extends State<DepositPage> {
  final TextEditingController _depositAmountCtrl = TextEditingController();
  bool _depositSubmitting = false;
  BigInt? _depositFeeFen;
  late ClearingBankBinding? _depositBinding = widget.bank;

  @override
  void dispose() {
    _depositAmountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).reviewDepositToClearingBank),
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _depositBinding == null
                  ? Language.of(context).linkAClearingBank
                  : Language.of(
                      context,
                    ).transferFundsInto((_depositBinding!.title).toString()),
              style: const TextStyle(color: Colors.grey),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            TextField(
              controller: _depositAmountCtrl,
              enabled: !_depositSubmitting,
              onChanged: (_) => setState(() => _depositFeeFen = null),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: Language.of(context).walletDepositAmountYuan,
                hintText: Language.of(context).uiForExample,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 24)),
            FilledButton(
              onPressed: _depositSubmitting ? null : _depositSubmit,
              child: _depositSubmitting
                  ? SizedBox(
                      width: AppLayout.scaled(context, 20),
                      height: AppLayout.scaled(context, 20),
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(Language.of(context).walletConfirmDeposit),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Text(
              _depositFeeFen == null
                  ? Language.of(context).readTheOnChain
                  : Language.of(context).estimatedOnChainFee(
                      (formatFen(_depositFeeFen!)).toString(),
                    ),
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: Colors.grey,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _depositSubmit() async {
    if (_depositSubmitting) return;
    final amountFen = parseFen(_depositAmountCtrl.text);
    if (amountFen == null || amountFen <= BigInt.zero) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).walletEnterAValidDeposit),
        ),
      );
      return;
    }

    setState(() {
      _depositSubmitting = true;
      _depositFeeFen = null;
    });
    try {
      final latest = await widget.directory.fetchUserBank(widget.accountId);
      if (!mounted) return;
      if (latest == null ||
          _depositBinding?.endpoint.sameTarget(latest.endpoint) != true) {
        setState(() => _depositBinding = latest);
        final message = latest == null ? '请先绑定清算行' : '清算行已变化，请重新确认';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final publicKeyBytes = citizenAccountIdBytes(widget.accountId);
      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _depositFeeFen = fees.feeFen);
      final chain = OnchainClearingBankChain(transactions: sdk);
      final result = await chain.deposit(
        signerPublicKey: publicKeyBytes,
        amountFen: amountFen,
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletDepositSubmittedTransaction(
              (_depositShort(result.txHash)).toString(),
            ),
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletDepositFailed((e).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _depositSubmitting = false);
    }
  }

  static String _depositShort(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}

// 填写并执行当前清算行存款提现，按SDK链报价展示费用。 / Fill in and execute the current clearing bank deposit withdrawal, and display the fee according to the SDK chain quotation.

/// 扫码支付清算体系 Step 1 新增:**提现** 清算行主账户 → L3 自持账户。 / Scan the code to pay the clearing system Step 1 New: ** Withdraw cash ** Clearing bank main account → L3 self-held account.
///
///
/// - 调链上 `withdraw(amount)`(call_index 32)。 / - `withdraw(amount)`(call_index 32) on the tuning chain.
/// - 链上费由 SDK 读取链上报价。 / - The on-chain fee is read by the SDK on-chain quotation.
/// - 提现前重新核对当前绑定，并向该行节点刷新余额。 / - Recheck the current binding before withdrawing and refresh the balance to the line node.
class WithdrawPage extends StatefulWidget {
  const WithdrawPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.bank,
  });

  /// L3 用户链账户主键(0x+64hex):由 CitizenSDK 分流签名并构造 signerPublicKey。 / L3 User chain account primary key (0x+64hex): Signed and constructed by CitizenSDK.
  final String accountId;
  final ClearingBankDirectory directory;
  final ClearingBankBinding bank;

  @override
  State<WithdrawPage> createState() => _WithdrawPageState();
}

class _WithdrawPageState extends State<WithdrawPage> {
  final TextEditingController _withdrawAmountCtrl = TextEditingController();
  bool _withdrawSubmitting = false;
  BigInt? _withdrawFeeFen;
  late ClearingBankBinding? _withdrawBinding = widget.bank;
  ClearingBalance? _withdrawBalance;

  @override
  void initState() {
    super.initState();
    _setBank(widget.bank);
  }

  void _setBank(ClearingBankBinding? bank) {
    _withdrawBalance?.removeListener(_withdrawChanged);
    _withdrawBinding = bank;
    final balance = bank == null
        ? null
        : ClearingBalances.instance.state(
            network: context.read<CitizenNetwork>(),
            accountId: widget.accountId,
            wssUrl: bank.endpoint.wssUrl,
          );
    _withdrawBalance = balance;
    balance?.addListener(_withdrawChanged);
    if (balance != null) unawaited(balance.load());
  }

  void _withdrawChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _withdrawBalance?.removeListener(_withdrawChanged);
    _withdrawAmountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).reviewWithdrawFromClearingBank),
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_withdrawBinding case final bank?) Text(bank.title),
            _buildBalanceLine(),
            SizedBox(height: AppLayout.scaled(context, 16)),
            TextField(
              controller: _withdrawAmountCtrl,
              enabled: !_withdrawSubmitting,
              onChanged: (_) => setState(() => _withdrawFeeFen = null),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: Language.of(context).walletWithdrawalAmountYuan,
                hintText: Language.of(context).uiForExample2158,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 24)),
            FilledButton(
              onPressed: _withdrawSubmitting ? null : _withdrawSubmit,
              child: _withdrawSubmitting
                  ? SizedBox(
                      width: AppLayout.scaled(context, 20),
                      height: AppLayout.scaled(context, 20),
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(Language.of(context).walletConfirmWithdrawal),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Text(
              _withdrawFeeFen == null
                  ? Language.of(context).readTheOnChain
                  : Language.of(context).estimatedOnChainFee(
                      (formatFen(_withdrawFeeFen!)).toString(),
                    ),
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: Colors.grey,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBalanceLine() {
    final balance = _withdrawBalance;
    if (balance == null) {
      return Text(
        Language.of(context).walletClearingBankDepositBalance,
        style: TextStyle(color: Colors.grey),
      );
    }
    if (balance.hasError && balance.value == null) {
      return Text(
        Language.of(context).walletBalanceLookupFailedThe,
        style: TextStyle(color: Colors.red),
      );
    }
    if (balance.value == null) {
      return Text(
        Language.of(context).walletLookingUpTheClearing,
        style: TextStyle(color: Colors.grey),
      );
    }
    return Text(
      Language.of(context).walletCurrentClearingBankDeposit(
        (formatFen(balance.value!)).toString(),
      ),
      style: TextStyle(fontSize: AppLayout.scaledValue(14)),
    );
  }

  Future<void> _withdrawSubmit() async {
    if (_withdrawSubmitting) return;
    final amountFen = parseFen(_withdrawAmountCtrl.text);
    if (amountFen == null || amountFen <= BigInt.zero) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).walletEnterAValidWithdrawal),
        ),
      );
      return;
    }

    setState(() {
      _withdrawSubmitting = true;
      _withdrawFeeFen = null;
    });
    try {
      final latest = await widget.directory.fetchUserBank(widget.accountId);
      if (!mounted) return;
      if (latest == null ||
          _withdrawBinding?.endpoint.sameTarget(latest.endpoint) != true) {
        setState(() => _setBank(latest));
        final message = latest == null ? '请先绑定清算行' : '清算行已变化，请重新确认';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final publicKeyBytes = citizenAccountIdBytes(widget.accountId);
      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _withdrawFeeFen = fees.feeFen);
      final balance = await _withdrawBalance!.refresh();
      if (!mounted) return;
      if (amountFen > balance) throw StateError('零钱包余额不足');
      final chain = OnchainClearingBankChain(transactions: sdk);
      final result = await chain.withdraw(
        signerPublicKey: publicKeyBytes,
        amountFen: amountFen,
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletWithdrawalSubmittedTransaction(
              (_withdrawShort(result.txHash)).toString(),
            ),
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletWithdrawalFailed((e).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _withdrawSubmitting = false);
    }
  }

  static String _withdrawShort(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}
