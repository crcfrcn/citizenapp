// 安全基金转账页面。 / Safety fund transfer page.

import 'package:citizen_chain/balance.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/sdk.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_citizen/institution.dart' show InstitutionInfo, OrgType;
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/scan.dart';
import 'package:citizen_multisig/data.dart' show MultisigTransferBalanceGuard;
import 'package:citizen_multisig/service.dart'
    show MultisigTransferService, defaultInstitutionProposerRoleCode;
import 'package:citizen_system/theme.dart';
import 'package:citizen_chain/progress.dart';
import 'package:citizen_system/format.dart';
import 'package:language/language.dart';

// 为有权岗位准备从国家储委会安全基金发起的转账提案。 / Prepare a transfer proposal launched from the safety fund of the National Reserve Commission for the competent position.

/// 国家储委会安全基金转账提案创建页面。 / The safety fund transfer proposal creation page of the National Reserve Commission.
///
/// source 锁定为 NRC 安全基金账户(`InstitutionAccounts.safetyFundAccountId`), / Source pinned for NRC safety fund account (`InstitutionAccounts.safetyFundAccountId`),
/// 仅 NRC 中拥有该业务提案权限的岗位有效任职人可发起，链端调用 / Only the effective position with the authority of the business proposal in NRC can initiate, and the chain call
/// `propose_safety_fund_transfer (call_index=1)` 并校验独立岗位码。 / `propose_safety_fund_transfer (call_index=1)` and check the independent post code.
class SafetyFundTransferPage extends StatefulWidget {
  SafetyFundTransferPage({
    super.key,
    required this.institution,
    required this.icon,
    required this.badgeColor,
    required this.adminWallets,
  }) : assert(
         institution.orgType == OrgType.nrc,
         'SafetyFundTransferPage 仅支持国家储委会(NRC)',
       );

  final InstitutionInfo institution;
  final IconData icon;
  final Color badgeColor;

  final List<CitizenWalletStateAccount> adminWallets;

  @override
  State<SafetyFundTransferPage> createState() => _SafetyFundTransferPageState();
}

class _SafetyFundTransferPageState extends State<SafetyFundTransferPage> {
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

  late final String _safetyFundAccountId;
  late final String _fromCc58;
  late CitizenWalletStateAccount _selectedWallet;

  @override
  void initState() {
    super.initState();
    _selectedWallet = widget.adminWallets.first;
    _proposerRoleCodeController = TextEditingController(
      text: defaultInstitutionProposerRoleCode(widget.institution),
    );
    final hex = widget.institution.accounts.safetyFundAccountId;
    if (hex == null) {
      throw StateError(
        '国家储委会 InstitutionAccounts.safetyFundAccountId 为空,无法发起安全基金转账',
      );
    }
    _safetyFundAccountId = hex;
    _fromCc58 = citizenCc58FromAccountId(
      context.read<CitizenNetwork>(),
      _safetyFundAccountId,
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
      context.read<CitizenSdk>().balances.accountState(_safetyFundAccountId);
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
      setState(() => _addressError = '收款地址不能与安全基金账户相同');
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
    final proposerRoleCode = _proposerRoleCodeController.text.trim();
    if (proposerRoleCode.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiPleaseEnterTheProposal)),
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
        _safetyFundAccountId,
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
      final requiredFen = MultisigTransferBalanceGuard.fundingRequiredFen(
        amountFen: amountFen,
        feeFen: feeFen,
        edFen: fees.existentialDepositFen,
      );
      if (balance.freeFen < requiredFen) {
        setState(
          () => _amountError =
              '安全基金账户余额不足（需支付 ${formatFen(feeFen)} 元执行手续费并保留 ${formatFen(fees.existentialDepositFen)} 元 ED）',
        );
        return;
      }
      final balanceBlockedReason =
          await MultisigTransferBalanceGuard.checkInstitutionPayAccountBalance(
            payAccountId: widget.institution.accounts.payAccountId,
            actionLabel: '发起安全基金转账提案',
            fees: fees,
            chain: sdk,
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

      final service = MultisigTransferService(chain: sdk, transactions: sdk);
      // 提案类交易等真正入块并核对事件后才返回，proposal_id 来自 / Proposal transactions and other real blocks and check the events before returning, proposal_id comes from
      // 链上 SafetyFundTransferProposed 事件，是业务成功的唯一凭据。 / The on-chain SafetyFundTransferProposed event is the only credentials for business success.
      final result = await service.submitProposeSafetyFund(
        institution: widget.institution,
        proposerRoleCode: proposerRoleCode,
        beneficiaryAddress: beneficiary,
        amountFen: amountFen,
        remark: remark,
        signerPublicKey: signerPublicKey,
        isDraftCurrent: () =>
            mounted &&
            identical(context.read<CitizenSdk>(), sdk) &&
            _selectedWallet == wallet &&
            _amountController.text == amountText &&
            _beneficiaryController.text.trim() == beneficiary &&
            _remarkController.text.trim() == remark &&
            _proposerRoleCodeController.text.trim() == proposerRoleCode,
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
            Language.of(
              context,
            ).uiProposalCreatedWaitingFor((result.proposalId).toString()),
          ),
        ),
      );
      Navigator.of(context).pop(true);
    } on AccountSecurityException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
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

  String? get _submitBlockedReason {
    final progress = _chainProgress;
    if (progress == null) {
      return _chainProgressError ?? '正在读取区块链状态，请稍后再试';
    }
    if (progress.peerCount == BigInt.zero) {
      return '轻节点尚未连接到区块链网络，暂不能提交安全基金转账提案';
    }
    if (progress.isSyncing) {
      return '轻节点仍在验证或同步链状态，完成后才能提交安全基金转账提案';
    }
    if (!progress.isUsable) {
      return _chainProgressError ?? '区块链状态尚未就绪，暂不能提交安全基金转账提案';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    accountIds: [_safetyFundAccountId],
    builder: _buildBalanceView,
  );
  Widget _buildBalanceView(BuildContext context, CitizenBalances balances) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).proposeASafetyFund,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 17),
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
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
              _buildInstitutionHeader(),
              SizedBox(height: AppLayout.scaled(context, 16)),
              _buildLabel('发起管理员'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              _buildAdminSelector(),
              SizedBox(height: AppLayout.scaled(context, 16)),
              _buildLabel('提案发起岗位码'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              TextField(
                controller: _proposerRoleCodeController,
                maxLength: 64,
                decoration: InputDecoration(
                  hintText: Language.of(context).uiStateReserveCommitteeMember,
                  filled: true,
                  fillColor: AppTheme.surfaceMuted,
                  border: OutlineInputBorder(),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),
              _buildLabel('转出账户（国家储委会安全基金）'),
              SizedBox(height: AppLayout.scaled(context, 6)),
              _buildReadOnlyField(_fromCc58),
              SizedBox(height: AppLayout.scaled(context, 16)),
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
              _buildInfoRow(
                '预估执行手续费',
                _fees != null
                    ? '${formatFen(_fees!.feeFen + (_remarkController.text.isNotEmpty ? _fees!.FLAT_FEE : BigInt.zero))} 元'
                    : '--',
              ),
              SizedBox(height: AppLayout.scaled(context, 8)),
              _buildInfoRow(
                '安全基金可用余额',
                _loadingBalance
                    ? '查询中...'
                    : _availableBalance != null
                    ? '${formatFen(_availableBalance!)} 元'
                    : '查询失败',
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),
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
                          Language.of(context).submitSafetyFundTransfer,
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

  String _truncateAddress(String address) {
    if (address.length <= 16) return address;
    return '${address.substring(0, 8)}...${address.substring(address.length - 8)}';
  }

  Widget _buildAdminSelector() {
    final wallets = widget.adminWallets;
    if (wallets.length == 1) {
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
            Language.of(
              context,
            ).safetyFund((widget.institution.shortName).toString()),
            style: TextStyle(
              fontSize: AppLayout.scaledValue(15),
              fontWeight: FontWeight.w600,
              color: AppTheme.primary,
            ),
          ),
        ),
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
