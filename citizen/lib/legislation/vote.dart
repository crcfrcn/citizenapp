// 原立法投票页面。 / The original legislative voting page.

import 'package:citizen_sdk/citizen_sdk.dart';

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_citizen/proposal/vote.dart'
    show ProposalStatusBadge, ProposalVoteActions;
import 'package:citizen_citizen/legislation/service.dart'
    show
        LegProposalState,
        LegProposalStatus,
        LegRepresentativeMeta,
        LegStage,
        LegislationMeta,
        LegislationVoteQueryService,
        LegislationVoteService;
import 'package:language/language.dart';

// 按当前立法阶段提供代表表决、签署、会签或护宪终审。 / Provide representative voting, signing, signing or constitutional protection final judgment according to the current legislative stage.

/// 立法提案表决页(LegislationVote sub-pallet)。 / Legislative proposal voting page (LegislationVote sub-pallet).
///
/// 按提案当前阶段渲染对应动作——代表机构表决 / 行政签署 / 三人会签 / / According to the current stage of the proposal, the corresponding action is rendered - the representative body vote / administrative signature / three-person signature /
/// 护宪终审,均为纯 extrinsic(signer=origin),走标准交易签名 + 冷钱包 QR。 / The final judgment of the constitutional protection is pure extrinsic (signer=origin), taking the standard transaction signature + cold wallet QR.
/// 特别案公投(referendum 阶段)走公民 CID 凭证流程(citizen 投票入口),本页只提示。 / The special case referendum (referendum stage) goes through the citizen CID voucher process (citizen voting entrance), this page only prompts.
/// 发起立法不在手机端(见 legislation_intro_page,类B)。 / Initiating legislation is not on the mobile terminal (see legislation_intro_page, Class B).
class LegislationVotePage extends StatefulWidget {
  const LegislationVotePage({
    super.key,
    required this.proposalId,
    required this.adminWallets,
    this.voteService,
    this.queryService,
  });

  final BigInt proposalId;

  /// 当前公民登录态下可用于签名的管理员钱包(由上层注入)。 / The administrator wallet that can be used for signature under the current citizen login state (injected by the upper layer).
  final List<CitizenWalletStateAccount> adminWallets;

  final LegislationVoteService? voteService;
  final LegislationVoteQueryService? queryService;

  @override
  State<LegislationVotePage> createState() => _LegislationVotePageState();
}

class _LegislationVotePageState extends State<LegislationVotePage> {
  late final LegislationVoteService _vote;
  late final LegislationVoteQueryService _query;
  bool _dependenciesReady = false;

  LegProposalState? _state;
  LegRepresentativeMeta? _representativeMeta;
  LegislationMeta? _legislationMeta;
  ({int yes, int no}) _representativeTally = (yes: 0, no: 0);
  ({int yes, int no}) _referendumTally = (yes: 0, no: 0);

  List<CitizenWalletStateAccount> _votableWallets = const [];
  Map<String, String> _personCids = const {};
  CitizenWalletStateAccount? _selectedWallet;
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.voteService != null && widget.queryService != null) {
      _vote = widget.voteService!;
      _query = widget.queryService!;
      _dependenciesReady = true;
      _load();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk>();
    _vote =
        widget.voteService ??
        LegislationVoteService(chain: sdk, transactions: sdk);
    _query = widget.queryService ?? LegislationVoteQueryService(chain: sdk);
    _dependenciesReady = true;
    _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner && mounted) setState(() => _loading = true);
    try {
      final state = await _query.fetchProposalState(widget.proposalId);
      final representativeMeta = await _query.fetchRepresentativeMeta(
        widget.proposalId,
      );
      final legislationMeta = await _query.fetchLegislationMeta(
        widget.proposalId,
      );
      final representativeTally = representativeMeta == null
          ? (yes: 0, no: 0)
          : await _query.fetchRepresentativeTally(
              widget.proposalId,
              representativeMeta.currentBody,
            );
      final refTally = representativeMeta?.rule == 2
          ? await _query.fetchReferendumTally(widget.proposalId)
          : (yes: 0, no: 0);

      // 代表机构阶段按 body_index 检查席位票据，其余阶段交由链端校验身份。 / The representative agency checks the seat tickets according to the body_index, and the rest of the stage is handed over to the chain terminal to verify the identity.
      final votable = <CitizenWalletStateAccount>[];
      final personCids = <String, String>{};
      if (state?.stage == LegStage.representative &&
          representativeMeta != null) {
        final body = representativeMeta.bodies[representativeMeta.currentBody];
        for (final w in widget.adminWallets) {
          final personCid = await _query.fetchPersonCid(
            _requireAccountId(w.accountId),
          );
          if (personCid == null) continue;
          personCids[w.accountId] = personCid;
          final voted = await _query.fetchRepresentativeVote(
            widget.proposalId,
            representativeMeta.currentBody,
            body.cidNumber,
            body.roleCode,
            personCid,
          );
          if (voted == null) votable.add(w);
        }
      } else {
        votable.addAll(widget.adminWallets);
      }

      if (!mounted) return;
      setState(() {
        _state = state;
        _personCids = Map.unmodifiable(personCids);
        _representativeMeta = representativeMeta;
        _legislationMeta = legislationMeta;
        _representativeTally = representativeTally;
        _referendumTally = refTally;
        _votableWallets = votable;
        _selectedWallet = votable.isNotEmpty ? votable.first : null;
        _loading = false;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '提案读取失败：$e';
        });
      }
    }
  }

  bool get _isVotingStage =>
      _state?.status == LegProposalStatus.voting &&
      _state?.stage != LegStage.referendum;

  bool get _canAct => _isVotingStage && !_submitting && _selectedWallet != null;

  Future<void> _act(bool approve) async {
    final wallet = _selectedWallet;
    final stage = _state?.stage;
    if (wallet == null || stage == null) return;
    setState(() => _submitting = true);
    try {
      final publicKeyBytes = citizenAccountIdBytes(wallet.accountId);
      final balance = await context.read<CitizenSdk>().getAccountBalance(
        wallet.accountId,
        forceRefresh: true,
      );
      if (balance.freeFen <= BigInt.zero) {
        throw StateError('当前钱包余额不足，无法支付链上手续费');
      }

      await _dispatch(
        stage: stage,
        approve: approve,
        publicKeyBytes: publicKeyBytes,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiSubmissionSuccessful)),
      );
      await _load(showSpinner: false);
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(context).uiSubmissionFailed((e).toString()),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _dispatch({
    required int stage,
    required bool approve,
    required Uint8List publicKeyBytes,
  }) {
    final common = (
      proposalId: widget.proposalId,
      approve: approve,
      signerPublicKey: Uint8List.fromList(publicKeyBytes),
    );
    Future<String?> externalSigning(
      CitizenTransactionExternalSigningPending pending,
    ) => showCitizenSdkQrResponse(
      context,
      request: pending.qrRequest,
      expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
    );
    switch (stage) {
      case LegStage.representative:
        final meta = _representativeMeta;
        final personCid =
            _personCids[citizenAccountIdFromBytes(publicKeyBytes)];
        if (meta == null || personCid == null) {
          return Future<void>.error(StateError('代表机构表决元数据不存在'));
        }
        return _vote.castRepresentativeVote(
          proposalId: common.proposalId,
          voterRoleCode: meta.bodies[meta.currentBody].roleCode,
          personCid: personCid,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.sign:
        return _vote.executiveSign(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.override_:
        return _vote.overrideSign(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.guard:
        return _vote.guardVote(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      default:
        return Future<void>.error(StateError('当前阶段不支持本端操作'));
    }
  }

  int _qrAction(int stage) => switch (stage) {
    LegStage.representative => CitizenQrActions.legislationRepresentativeVote,
    LegStage.sign => CitizenQrActions.legislationExecutiveSign,
    LegStage.override_ => CitizenQrActions.legislationOverrideSign,
    LegStage.guard => CitizenQrActions.legislationGuardVote,
    _ => 0,
  };

  String _stageLabel(int stage) => switch (stage) {
    LegStage.representative => '代表机构表决',
    LegStage.referendum => '特别案公投',
    LegStage.sign => '行政首长签署',
    LegStage.override_ => '三人会签',
    LegStage.guard => '护宪大法官终审',
    _ => '未知阶段',
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          Language.of(
            context,
          ).uiLegislativeProposal((widget.proposalId).toString()),
        ),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: _buildBody(),
      bottomNavigationBar: _isVotingStage && _qrAction(_state!.stage) != 0
          ? ProposalVoteActions(
              votableWallets: _votableWallets,
              selectedWallet: _selectedWallet,
              submitting: _submitting,
              canVote: _canAct,
              allVoted: _votableWallets.isEmpty,
              onWalletChanged: (w) => setState(() => _selectedWallet = w),
              onVote: _act,
            )
          : null,
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final state = _state;
    if (_error != null || state == null) {
      return Center(
        child: Text(
          _error ?? Language.of(context).proposalNotFound,
          style: const TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    final representativeMeta = _representativeMeta;
    final legislationMeta = _legislationMeta;
    final isReferendum = state.stage == LegStage.referendum;
    return ListView(
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      children: [
        ProposalStatusBadge(
          status: state.status,
          proposalId: widget.proposalId,
        ),
        SizedBox(height: AppLayout.scaledValue(16)),
        _infoCard(state, representativeMeta, legislationMeta),
        SizedBox(height: AppLayout.scaledValue(12)),
        _tallyCard(isReferendum),
        if (isReferendum) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          _referendumNote(),
        ],
      ],
    );
  }

  Widget _infoCard(
    LegProposalState state,
    LegRepresentativeMeta? representativeMeta,
    LegislationMeta? legislationMeta,
  ) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kv('当前阶段', _stageLabel(state.stage)),
            if (representativeMeta != null) ...[
              SizedBox(height: AppLayout.scaledValue(6)),
              _kv('表决规则', _representativeRuleLabel(representativeMeta.rule)),
              SizedBox(height: AppLayout.scaledValue(6)),
              _kv('代表机构', representativeMeta.bodies.join(' → ')),
              if (legislationMeta?.needsGuard == true) ...[
                SizedBox(height: AppLayout.scaledValue(6)),
                _kv('修宪', '通过后需护宪大法官终审'),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _tallyCard(bool isReferendum) {
    final t = isReferendum ? _referendumTally : _representativeTally;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              Language.of(context).uiCurrentVoteCount,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(15),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            Text(
              Language.of(
                context,
              ).uiVoteForVoteAgainst((t.yes).toString(), (t.no).toString()),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _referendumNote() {
    return Container(
      padding: EdgeInsets.all(AppLayout.scaledValue(14)),
      decoration: BoxDecoration(
        color: AppTheme.info.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.info.withValues(alpha: 0.18)),
      ),
      child: Text(
        Language.of(context).uiSpecialCasesRequireA,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(13),
          height: 1.5,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: AppLayout.scaledValue(72),
          child: Text(
            k,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textTertiary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            v,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  static String _representativeRuleLabel(int rule) => switch (rule) {
    0 => '常规规则',
    1 => '重要规则',
    2 => '特别规则',
    _ => '未知',
  };

  // ──── 工具 ──── / ──── Tools ────

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }
}
