// 转账入口及发起页面。 / Transfer entrance and initiation page.

import 'package:citizen_chain/balance.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/sdk.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_chain/progress.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_citizen/institution.dart' show InstitutionInfo;
import 'package:citizen_multisig/data.dart' show MultisigTransferBalanceGuard;
import 'package:citizen_multisig/service.dart'
    show MultisigTransferService, defaultInstitutionProposerRoleCode;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_citizen/proposal.dart' show ProposalContext;
import 'detail.dart';
import 'package:language/language.dart';

// 采集机构转账目标、金额和备注，核价并发起提案。 / Collect the institution transfer's recipient, amount, and memo, verify the price, and initiate the proposal.

typedef PersonalTransferSubmitter = Future<({String txHash, int usedNonce, BigInt proposalId, String blockHash})> Function({
  required String accountId,
  required String beneficiaryAddress,
  required BigInt amountFen,
  required String remark,
  required Uint8List signerPublicKey,
  required Future<String?> Function(CitizenTransactionExternalSigningPending) externalSigning,
  bool Function()? isDraftCurrent,
});

/// 机构转账提案创建页面。 / Organizational transfer proposal creation page.
class MultisigTransferPage extends StatefulWidget {
  const MultisigTransferPage({
    super.key,
    required InstitutionInfo this.institution,
    required this.icon,
    required this.badgeColor,
    required this.adminWallets,
  }) : accountId = null,
       accountName = null,
       accountCode = null,
       onProposed = null,
       submitPersonal = null;

  const MultisigTransferPage.account({
    super.key,
    required this.accountId,
    required this.accountName,
    required this.accountCode,
    required this.icon,
    required this.badgeColor,
    required this.adminWallets,
    this.onProposed,
    required this.submitPersonal,
  }) : institution = null;

  final PersonalTransferSubmitter? submitPersonal;
  final InstitutionInfo? institution;
  final String? accountId;
  final String? accountName;
  final String? accountCode;
  final Future<void> Function(BigInt id, String beneficiary, BigInt amount)?
  onProposed;
  String get fundingAccountId => institution?.mainAccountId ?? accountId!;
  String get label => institution?.shortName ?? accountName!;
  String get orgCode => institution?.adminCode ?? accountCode ?? 'PMUL';
  final IconData icon;
  final Color badgeColor;

  /// 当前用户导入的、属于此机构的管理员钱包列表。 / The list of administrator wallets belonging to this institution imported by the current user.
  final List<CitizenWalletStateAccount> adminWallets;

  @override
  State<MultisigTransferPage> createState() => _MultisigTransferPageState();
}

class _MultisigTransferPageState extends State<MultisigTransferPage> {
  final _beneficiaryController = TextEditingController();
  final _amountController = TextEditingController();
  final _remarkController = TextEditingController();
  late final TextEditingController _proposerRoleCodeController;

  bool _submitting = false;

  // 复用现有报价快照；备注编辑本地重算，提交前仍读取最新报价。 / Reuse the existing quotation snapshot; note edit the local recalculation, and still read the latest quotation before submission.
  CitizenFeeSnapshot? _fees;
  String? _addressError;
  String? _amountError;
  CitizenChainSyncStatus? _chainProgress;
  String? _chainProgressError;

  late final String _fromCc58;
  late CitizenWalletStateAccount _selectedWallet;

  @override
  void initState() {
    super.initState();
    _selectedWallet = widget.adminWallets.first;
    _proposerRoleCodeController = TextEditingController(
      text: widget.institution == null
          ? ''
          : defaultInstitutionProposerRoleCode(widget.institution!),
    );
    _fromCc58 = citizenCc58FromAccountId(
      context.read<CitizenNetwork>(),
      widget.fundingAccountId,
    );
    _amountController.addListener(_onAmountChanged);
  }

  @override
  void dispose() {
    _beneficiaryController.dispose();
    _amountController.dispose();
    _remarkController.dispose();
    _proposerRoleCodeController.dispose();
    super.dispose();
  }

  /// 页面进入读取 wallet 持久余额，交易前校验由既有余额守卫强制刷新。 / The page enters to read the wallet persistent balance, and the pre-transaction verification is forcibly refreshed by the existing balance guard.
  CitizenBalanceState<CitizenAccountBalance> get _balance =>
      context.read<CitizenSdk>().balances.accountState(widget.fundingAccountId);
  BigInt? get _availableBalance => _balance.value?.freeFen;
  bool get _loadingBalance => _balance.value == null && !_balance.hasError;

  void _onAmountChanged() {
    if (_fees != null || _amountError != null) {
      setState(() {
        _fees = null;
        _amountError = null;
      });
    }
  }

  Future<void> _previewFee(String text) async {
    final amountFen = parseFen(text);
    if (amountFen == null || amountFen <= BigInt.zero) return;
    try {
      final fees = await context.read<CitizenSdk>().getFeeSnapshot(
        amountFen: amountFen,
      );
      if (mounted && _amountController.text == text) {
        setState(() => _fees = fees);
      }
    } catch (_) {
      // 提交时会重取报价并提示错误。 / When submitting, the quotation will be retrieved and prompted with an error.
    }
  }

  bool _validateAddress() {
    final address = _beneficiaryController.text.trim();
    if (address.isEmpty) {
      setState(() => _addressError = '请输入收款地址');
      return false;
    }
    try {
      citizenAccountIdBytesFromCc58(context.read<CitizenNetwork>(), address);
    } on FormatException {
      setState(() => _addressError = '地址格式无效');
      return false;
    }
    if (address == _fromCc58) {
      setState(() => _addressError = '收款地址不能与机构地址相同');
      return false;
    }
    setState(() => _addressError = null);
    return true;
  }

  bool _validateRemark() {
    final remark = _remarkController.text;
    final bytes = utf8.encode(remark);
    if (bytes.length > 256) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(
              context,
            ).uiCommentExceedsByteLimit((bytes.length).toString()),
          ),
        ),
      );
      return false;
    }
    return true;
  }

  Future<void> _submit() async {
    final blockedReason = _submitBlockedReason;
    if (blockedReason != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(blockedReason)));
      return;
    }

    if (_submitting) return;
    final amountText = _amountController.text;
    final amountFen = parseFen(amountText);
    if (amountFen == null || amountFen <= BigInt.zero) {
      setState(() => _amountError = '请输入大于 0 的有效金额');
      return;
    }
    if (!_validateAddress() || !_validateRemark()) return;
    final isAccountOnly = (widget.institution == null);
    final proposerRoleCode = _proposerRoleCodeController.text.trim();
    if (!isAccountOnly && proposerRoleCode.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).enterTheCodeOf)),
      );
      return;
    }

    final wallet = _selectedWallet;
    final sdk = context.read<CitizenSdk>();
    final beneficiary = _beneficiaryController.text.trim();
    final remark = _remarkController.text;

    setState(() => _submitting = true);
    try {
      final balance = await sdk.getAccountBalance(
        widget.fundingAccountId,
        forceRefresh: true,
      );
      if (!mounted) return;
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted ||
          _amountController.text != amountText ||
          _selectedWallet != wallet) {
        return;
      }
      setState(() => _fees = fees);
      final feeFen =
          fees.feeFen + (remark.isNotEmpty ? fees.FLAT_FEE : BigInt.zero);
      final accounts = widget.institution?.accounts;
      final ed = fees.existentialDepositFen;
      final requiredFen = MultisigTransferBalanceGuard.fundingRequiredFen(
        amountFen: amountFen,
        feeFen: feeFen,
        edFen: ed,
      );
      if (balance.freeFen < requiredFen) {
        setState(
          () => _amountError = accounts == null
              ? '余额不足（需支付 ${formatFen(feeFen)} 元手续费并保留 ${formatFen(ed)} 元 ED）'
              : '机构转出账户余额不足（需支付 ${formatFen(feeFen)} 元执行手续费并保留 ${formatFen(ed)} 元 ED）',
        );
        return;
      }
      final balanceBlockedReason = await MultisigTransferBalanceGuard.checkAdminWalletBalance(
        wallet: wallet, requiredFeeFen: fees.minimumFeeFen, edFen: ed,
        actionLabel: '发起转账', chain: sdk,
      );
      if (!mounted ||
          _amountController.text != amountText ||
          _selectedWallet != wallet ||
          _beneficiaryController.text.trim() != beneficiary ||
          _remarkController.text != remark ||
          _proposerRoleCodeController.text.trim() != proposerRoleCode) {
        return;
      }
      if (balanceBlockedReason != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(balanceBlockedReason)));
        return;
      }
      final signerPublicKey = citizenAccountIdBytes(wallet.accountId);

      bool draftIsCurrent() =>
          mounted &&
          identical(context.read<CitizenSdk>(), sdk) &&
          _selectedWallet == wallet &&
          _amountController.text == amountText &&
          _beneficiaryController.text.trim() == beneficiary &&
          _remarkController.text.trim() == remark &&
          _proposerRoleCodeController.text.trim() == proposerRoleCode;
      Future<String?> externalSigning(CitizenTransactionExternalSigningPending pending) =>
          showCitizenSdkQrResponse(context, request: pending.qrRequest,
              expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000));

      final personal = widget.submitPersonal;
      final submitResult = personal != null
          ? await personal(
              accountId: widget.fundingAccountId, beneficiaryAddress: beneficiary,
              amountFen: amountFen, remark: remark, signerPublicKey: signerPublicKey,
              isDraftCurrent: draftIsCurrent, externalSigning: externalSigning,
            )
          : await MultisigTransferService(chain: sdk, transactions: sdk).submitAccountTransfer(
              fundingAccountId: widget.fundingAccountId,
              actorCidNumber: widget.institution!.cidNumber,
              orgCode: widget.orgCode, proposerRoleCode: proposerRoleCode,
              beneficiaryAddress: beneficiary,
              isDraftCurrent: draftIsCurrent, amountFen: amountFen, remark: remark,
              signerPublicKey: signerPublicKey, externalSigning: externalSigning,
            );

      await widget.onProposed?.call(
        submitResult.proposalId,
        beneficiary,
        amountFen,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(isAccountOnly ? Language.of(context).uiProposalCreatedSuccessfully :
            '转账请求 ${submitResult.proposalId} 已发起'),
        ),
      );
      Navigator.of(context).pop(true);
    } on AccountSecurityException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } on FormatException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiSubmissionFailed((e.message).toString()),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiSubmissionFailed((e).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  /// 仅当 [widget.institution] 是个人多签时,把转账提案写入 Isar 历史 / Only when [widget.institution] is an individual multiple signatures, write the transfer proposal into the Isar history.
  /// (`action`),让详情页"提案列表"区域立即看到。 / (`action`), so that the "Proposal List" area on the details page can be seen immediately.
  /// 机构多签的提案历史由其他模块负责,这里 silent skip。 / Other modules are responsible for the history of the proposal signed by the institution, here is silent skip.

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

  bool get _canSubmit => !_submitting && _submitBlockedReason == null;

  /// 提案页允许用户先填写表单，但链未连上或仍在同步时禁止真正提交。 / The proposal page allows users to fill in the form first, but it is forbidden to actually submit when the chain is not connected or still synchronized.
  String? get _submitBlockedReason {
    final progress = _chainProgress;
    if (progress == null) {
      return _chainProgressError ?? '正在读取区块链状态，请稍后再试';
    }
    if (progress.peerCount == BigInt.zero) {
      return '轻节点尚未连接到区块链网络，暂不能提交转账提案';
    }
    if (progress.isSyncing) {
      return '轻节点仍在验证或同步链状态，完成后才能提交转账提案';
    }
    if (!progress.isUsable) {
      return _chainProgressError ?? '区块链状态尚未就绪，暂不能提交转账提案';
    }
    return null;
  }

  Future<void> _openTransferRequest() async {
    final institution = widget.institution;
    if (institution == null) return;
    String input = '';
    final id = await showDialog<BigInt>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('待签机构转账'),
      content: TextField(keyboardType: TextInputType.number,
        decoration: const InputDecoration(labelText: '转账请求编号'),
        onChanged: (value) => input = value.trim()),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
        TextButton(onPressed: () {
          final id = BigInt.tryParse(input);
          if (id != null && !id.isNegative && id.bitLength <= 128) Navigator.pop(dialog, id);
        }, child: const Text('查看')),
      ],
    ));
    if (!mounted || id == null) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MultisigTransferDetailPage(
      institution: institution, proposalId: id,
      proposalContext: ProposalContext(institution: institution, adminWallets: widget.adminWallets),
    )));
  }

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    accountIds: [widget.fundingAccountId],
    builder: _buildBalanceView,
  );
  Widget _buildBalanceView(BuildContext context, CitizenBalances balances) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).proposeATransfer,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 17),
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
        actions: [if (widget.institution != null) TextButton(onPressed: _openTransferRequest, child: const Text('签署转账'))],
        backgroundColor: Colors.white,
        foregroundColor: AppTheme.primary,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      body: Stack(
        children: [
          ChainProgressBanner(
            busy: _submitting || _loadingBalance,
            onProgressChanged: _handleChainProgressChanged,
            onErrorChanged: _handleChainProgressErrorChanged,
          ),
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              // ──── 机构信息 ──── / ──── Institutional information ────
              _buildInstitutionHeader(),
              SizedBox(height: AppLayout.scaled(context, 16)),

              // ──── 发起管理员 ──── / ──── Initiating Administrator ────
              _buildLabel('发起管理员'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              _buildAdminSelector(),
              SizedBox(height: AppLayout.scaled(context, 16)),

              if (widget.institution != null) ...[
                _buildLabel('提案发起岗位码'),
                SizedBox(height: AppLayout.scaled(context, 6)),
                TextField(
                  controller: _proposerRoleCodeController,
                  readOnly: true,
                  maxLength: 64,
                  decoration: InputDecoration(
                    hintText: Language.of(context).uiFillInThePosition,
                    filled: true,
                    fillColor: AppTheme.surfaceMuted,
                    border: OutlineInputBorder(),
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 16)),
              ],

              // ──── 转出地址（只读） ──── / ──── Transfer the address (read-only) ───
              _buildLabel('转出地址'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              _buildReadOnlyField(_fromCc58),
              SizedBox(height: AppLayout.scaled(context, 16)),

              // ──── 收款地址 ──── / ──── Receiving address ────
              _buildLabel('收款地址'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              TextField(
                controller: _beneficiaryController,
                decoration: InputDecoration(
                  hintText: Language.of(context).uiEnterAddressInCc,
                  hintStyle: TextStyle(
                    color: AppTheme.textTertiary,
                    fontSize: AppLayout.scaled(context, 14),
                  ),
                  filled: true,
                  fillColor: AppTheme.surfaceMuted,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.primary),
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.danger),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.danger),
                  ),
                  errorText: _addressError,
                  suffixIcon: AddressScanButton(
                    onAddressScanned: (accountAddress) => setState(
                      () => _beneficiaryController.text = accountAddress,
                    ),
                  ),
                ),
                style: TextStyle(fontSize: AppLayout.scaled(context, 14)),
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),

              // ──── 转账金额 ──── / ──── Transfer amount ────
              _buildLabel('转账金额（元）'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              TextField(
                controller: _amountController,
                enabled: !_submitting,
                onSubmitted: _previewFee,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [ThousandSeparatorFormatter()],
                decoration: InputDecoration(
                  hintText: Language.of(context).enterTheAmount,
                  hintStyle: TextStyle(
                    color: AppTheme.textTertiary,
                    fontSize: AppLayout.scaled(context, 14),
                  ),
                  filled: true,
                  fillColor: AppTheme.surfaceMuted,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.primary),
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.danger),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.danger),
                  ),
                  errorText: _amountError,
                  suffixText: Language.of(context).uiYuan547,
                ),
                style: TextStyle(fontSize: AppLayout.scaled(context, 14)),
              ),
              SizedBox(height: AppLayout.scaled(context, 12)),

              // ──── 预估手续费 ──── / ──── Estimated handling fee ────
              _buildInfoRow(
                '预估执行手续费',
                _fees != null
                    ? '${formatFen(_fees!.feeFen + (_remarkController.text.isNotEmpty ? _fees!.FLAT_FEE : BigInt.zero))} 元'
                    : '--',
              ),
              SizedBox(height: AppLayout.scaled(context, 8)),

              // ──── 可用余额 ──── / ──── Available balance ────
              _buildInfoRow(
                '可用余额',
                _loadingBalance
                    ? '查询中...'
                    : _availableBalance != null
                    ? '${formatFen(_availableBalance!)} 元'
                    : '查询失败',
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),

              // ──── 备注 ──── / ──── Remarks ────
              _buildLabel('转账备注（选填）'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              TextField(
                controller: _remarkController,
                onChanged: (_) => setState(() {
                  _amountError = null;
                }),
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: Language.of(context).memoFeeNotice,
                  hintStyle: TextStyle(
                    color: AppTheme.textTertiary,
                    fontSize: AppLayout.scaled(context, 14),
                  ),
                  filled: true,
                  fillColor: AppTheme.surfaceMuted,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(8),
                    ),
                    borderSide: const BorderSide(color: AppTheme.primary),
                  ),
                ),
                style: TextStyle(fontSize: AppLayout.scaled(context, 14)),
              ),
              SizedBox(height: AppLayout.scaled(context, 24)),

              // ──── 提交按钮 ──── / ──── Submit button ────
              SizedBox(
                width: double.infinity,
                height: AppLayout.scaled(context, 48),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                  ),
                  onPressed: _canSubmit ? _submit : null,
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 20),
                          height: AppLayout.scaled(context, 20),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          Language.of(context).submitTransferProposal,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 16),
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                ),
              ),
              if (_submitBlockedReason != null) ...[
                SizedBox(height: AppLayout.scaled(context, 10)),
                Text(
                  _submitBlockedReason!,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.4,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  // ──── 子组件 ──── / ──── Subcomponent ────

  String _truncateAddress(String address) {
    if (address.length <= 16) return address;
    return '${address.substring(0, 8)}...${address.substring(address.length - 8)}';
  }

  Widget _buildAdminSelector() {
    final wallets = widget.adminWallets;
    if (wallets.length == 1) {
      // 只有一个管理员钱包，直接展示 / There is only one administrator wallet, which can be displayed directly.
      return Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(12),
          vertical: AppLayout.scaledValue(12),
        ),
        decoration: BoxDecoration(
          color: AppTheme.success.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
          border: Border.all(color: AppTheme.success.withValues(alpha: 0.2)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.verified_user,
              size: AppLayout.scaledValue(16),
              color: AppTheme.success,
            ),
            SizedBox(width: AppLayout.scaledValue(8)),
            Expanded(
              child: Text(
                _truncateAddress(wallets.first.cc58Address),
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  fontFamily: 'monospace',
                  color: AppTheme.success,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );
    }
    // 多个管理员钱包，下拉选择 / Multiple administrator wallets, drop-down selection
    return Container(
      padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(12)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        border: Border.all(color: AppTheme.success.withValues(alpha: 0.3)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: _selectedWallet.walletIndex,
          isExpanded: true,
          icon: const Icon(Icons.arrow_drop_down, color: AppTheme.primary),
          items: wallets.map((w) {
            return DropdownMenuItem<int>(
              value: w.walletIndex,
              child: Row(
                children: [
                  Icon(
                    Icons.verified_user,
                    size: AppLayout.scaledValue(14),
                    color: AppTheme.success,
                  ),
                  SizedBox(width: AppLayout.scaledValue(6)),
                  Expanded(
                    child: Text(
                      _truncateAddress(w.cc58Address),
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(13),
                        fontFamily: 'monospace',
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
          onChanged: (index) {
            if (index == null) return;
            setState(() {
              _selectedWallet = wallets.firstWhere(
                (w) => w.walletIndex == index,
              );
            });
          },
        ),
      ),
    );
  }

  Widget _buildInstitutionHeader() {
    return Row(
      children: [
        Container(
          width: AppLayout.scaledValue(36),
          height: AppLayout.scaledValue(36),
          decoration: BoxDecoration(
            color: widget.badgeColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
          ),
          child: Icon(
            widget.icon,
            size: AppLayout.scaledValue(18),
            color: widget.badgeColor,
          ),
        ),
        SizedBox(width: AppLayout.scaledValue(10)),
        Expanded(
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(15),
              fontWeight: FontWeight.w600,
              color: AppTheme.primary,
            ),
          ),
        ),
        // 页头已显示机构名或个人多签名，不再叠加类型标签。 / The head of the page has shown the institution name or personal multi-signature, and the type label is no longer superimposed.
      ],
    );
  }

  Widget _buildLabel(String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: AppLayout.scaledValue(13),
        fontWeight: FontWeight.w600,
        color: AppTheme.primary,
      ),
    );
  }

  Widget _buildReadOnlyField(String value) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(12),
        vertical: AppLayout.scaledValue(14),
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        border: Border.all(color: AppTheme.border),
      ),
      child: SelectableText(
        value,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(13),
          color: AppTheme.textSecondary,
          fontFamily: 'monospace',
        ),
      ),
    );
  }

  Widget _buildInfoRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            color: AppTheme.textSecondary,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            fontWeight: FontWeight.w600,
            color: AppTheme.primary,
          ),
        ),
      ],
    );
  }
}

// ──── 工具函数 ──── / ──── Tool function ────

// 展示多签转账入口并核对管理员钱包后导航。 / Display the multi-sign transfer entrance and check the administrator's wallet after navigation.

/// 多签转账入口卡片。 / Multi-sign the transfer entrance card.
///
/// 转账入口按钮、管理员钱包检查和页面跳转都归 `multisig-transfer` / The transfer entrance button, administrator wallet check and page jump are all `multisig-transfer`
/// 模块实现，外部页面只负责把当前账户上下文传进来。 / Module implementation, the external page is only responsible for passing in the current account context.
class MultisigTransferEntryCard extends StatelessWidget {
  const MultisigTransferEntryCard({
    super.key,
    required this.institution,
    required this.isPersonal,
    required this.enabled,
    required this.loadAdminWallets,
    this.onCreated,
  });

  final InstitutionInfo institution;
  final bool isPersonal;
  final bool enabled;
  final Future<List<CitizenWalletStateAccount>> Function() loadAdminWallets;
  final Future<void> Function()? onCreated;

  @override
  Widget build(BuildContext context) {
    final accentColor = enabled ? AppTheme.primary : AppTheme.textTertiary;
    final subtitle = enabled ? '从当前多签账户发起链上转账' : '账户尚未激活,无法发起转账';

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: BorderSide(color: accentColor.withValues(alpha: 0.15)),
      ),
      child: InkWell(
        onTap: enabled ? () => _open(context) : null,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        child: Opacity(
          opacity: enabled ? 1.0 : 0.5,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaled(context, 14),
              vertical: AppLayout.scaled(context, 12),
            ),
            child: Row(
              children: [
                Container(
                  width: AppLayout.scaled(context, 36),
                  height: AppLayout.scaled(context, 36),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(10),
                    ),
                  ),
                  child: Icon(
                    Icons.send_outlined,
                    size: AppLayout.scaled(context, 18),
                    color: accentColor,
                  ),
                ),
                SizedBox(width: AppLayout.scaled(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        Language.of(context).startTransfer,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primary,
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
                  size: AppLayout.scaled(context, 20),
                  color: AppTheme.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final wallets = await loadAdminWallets();
    if (!context.mounted || wallets.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiNoAdministratorWalletFound),
          ),
        );
      }
      return;
    }

    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => MultisigTransferPage(
          institution: institution,
          icon: isPersonal ? Icons.person : Icons.business,
          badgeColor: isPersonal ? AppTheme.primary : AppTheme.info,
          adminWallets: wallets,
        ),
      ),
    );
    if (created == true && context.mounted) {
      await onCreated?.call();
    }
  }
}
