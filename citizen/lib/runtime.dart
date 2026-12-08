// 管理 Runtime 升级提案的发起、详情和链上操作。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_citizen/institution.dart'
    show
        InstitutionInfo,
        InstitutionRoleStorageCodec,
        OrgType,
        formatProposalId,
        jointVotePassThreshold,
        jointVoteTotal;
import 'package:citizen_citizen/proposal.dart'
    show
        EligibleVoterTicket,
        ProposalContext,
        ProposalDetailLocalStore,
        ProposalDetailSnapshot,
        ProposalMeta,
        ProposalQueryService,
        ProposalStatusBadge,
        RuntimeUpgradeProposalInfo;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 展示运行时升级详情，并按机构岗位资格提供联合投票。 / Display the details of the upgrade during operation, and provide joint voting according to the qualifications of institutional positions.

/// 协议升级提案详情页。 / The details page of the agreement upgrade proposal.
///
/// 从全链提案页进入时为只读模式； / It is read-only mode when entering from the whole chain proposal page;
/// 从机构详情页进入时，当前机构岗位有效选民可直接提交联合投票。 / When entering from the details page of the institution, valid voters in the current position of the institution can directly submit a joint vote.
class RuntimeUpgradeDetailPage extends StatefulWidget {
  const RuntimeUpgradeDetailPage({
    super.key,
    required this.proposalId,
    required this.proposalContext,
    this.resolveVoteContext,
  });

  final BigInt proposalId;

  /// 统一的提案上下文（包含机构信息和管理员钱包）。 / Unified proposal context (including institutional information and administrator wallet).
  final ProposalContext proposalContext;
  final Future<ProposalContext> Function()? resolveVoteContext;

  /// 便捷访问。 / Convenient access.
  InstitutionInfo? get institution => proposalContext.institution;
  List<CitizenWalletStateAccount> get adminWallets =>
      proposalContext.adminWallets;

  @override
  State<RuntimeUpgradeDetailPage> createState() =>
      _RuntimeUpgradeDetailPageState();
}

class _RuntimeUpgradeDetailPageState extends State<RuntimeUpgradeDetailPage> {
  late final RuntimeUpgradeService _service;
  late final ProposalQueryService _proposalQueryService;
  bool _dependenciesReady = false;
  ProposalContext? _verifiedVoteContext;
  ProposalContext get _proposalContext =>
      _verifiedVoteContext ?? widget.proposalContext;
  List<CitizenWalletStateAccount> get _voteWallets =>
      _proposalContext.adminWallets;
  StreamSubscription<Set<BigInt>>? _localUpdates;
  bool _preparingVote = false;

  Future<void> _readLocalDetail() async {
    final snapshot = await _applyLocalSnapshot();
    if (!mounted || snapshot != null) return;
    setState(() {
      _loading = false;
      _error = '该提案的本机记录已不可用';
    });
  }

  final ProposalDetailLocalStore _detailStore =
      ProposalDetailLocalStore.instance;

  bool _loading = true;
  bool _submitting = false;
  bool _ticketsReady = false;
  String? _error;

  RuntimeUpgradeProposalInfo? _proposalInfo;
  ProposalMeta? _meta;
  ({int yes, int no}) _jointTally = (yes: 0, no: 0);
  ({int yes, int no}) _referendumTally = (yes: 0, no: 0);
  bool _reasonExpanded = false;

  bool? _institutionVote;
  List<EligibleVoterTicket> _voterTickets = const [];
  ({int yes, int no}) _institutionAdminTally = (yes: 0, no: 0);
  Map<String, bool?> _ticketVotes = const {};
  List<CitizenWalletStateAccount> _votableWallets = const [];
  CitizenWalletStateAccount? _selectedVoteWallet;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk>();
    _service = RuntimeUpgradeService(chain: sdk, transactions: sdk);
    _proposalQueryService = ProposalQueryService(chain: sdk);
    _dependenciesReady = true;
    if (widget.resolveVoteContext == null) {
      _load();
    } else {
      _localUpdates = _detailStore.changes.listen((ids) {
        if (ids.contains(widget.proposalId) &&
            mounted &&
            !_submitting &&
            !_preparingVote) {
          _verifiedVoteContext = null;
          unawaited(_readLocalDetail());
        }
      });
      unawaited(_readLocalDetail());
    }
  }

  @override
  void dispose() {
    unawaited(_localUpdates?.cancel());
    super.dispose();
  }

  bool get _isAdmin => _proposalContext.isAdmin;

  int get _requiredAdminThreshold => widget.institution?.internalThreshold ?? 0;

  String get _voterRoleCode => widget.institution?.orgType == OrgType.prb
      ? 'DIRECTOR'
      : 'COMMITTEE_MEMBER';

  bool get _jointVoteOpen =>
      (_meta?.status == 0) && (_meta?.stage == 1) && _resolvedStatusCode() == 0;

  bool get _canSubmitVote =>
      _ticketsReady &&
      _isAdmin &&
      _jointVoteOpen &&
      _institutionVote == null &&
      _selectedVoteWallet != null &&
      !_submitting;

  bool get _allImportedVotersVoted {
    if (!_isAdmin) return false;
    final imported = _voterTickets
        .where(
          (ticket) => _voteWallets.any(
            (wallet) => ticket.voterAccountId == wallet.accountId,
          ),
        )
        .toList();
    return imported.isNotEmpty &&
        imported.every((ticket) => _ticketVotes[ticket.ticketKey] != null);
  }

  List<CitizenWalletStateAccount> _matchingWallets(
    List<EligibleVoterTicket> tickets,
    Map<String, bool?> votes,
  ) =>
      _voteWallets
          .where(
            (wallet) => tickets.any(
              (ticket) =>
                  ticket.voterAccountId == wallet.accountId &&
                  votes[ticket.ticketKey] == null,
            ),
          )
          .toList()
        ..sort((a, b) => a.walletIndex.compareTo(b.walletIndex));

  String? get _voteDisabledReason {
    if (!_isAdmin) return null;
    if (!_jointVoteOpen) return '当前提案不在联合投票阶段';
    if (_institutionVote != null) return '本机构已形成最终投票结果';
    if (_votableWallets.isEmpty && _allImportedVotersVoted) {
      return '已导入的岗位选民钱包都已完成投票';
    }
    if (_votableWallets.isEmpty) return '当前没有可用的岗位选民钱包';
    if (_selectedVoteWallet == null) return '请选择用于投票的岗位选民钱包';
    return null;
  }

  Future<void> _load({bool showSpinner = true}) async {
    _ticketsReady = false;
    ProposalDetailSnapshot? localSnapshot;
    if (showSpinner) {
      localSnapshot = await _applyLocalSnapshot();
    }
    if (showSpinner &&
        localSnapshot?.isFresh(ProposalDetailLocalStore.activeTtl) == true) {
      return;
    }

    if (showSpinner && localSnapshot == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else if (mounted) {
      setState(() => _error = null);
    }

    if (!mounted) {
      return;
    }
    try {
      final sdk = context.read<CitizenSdk>();
      final block = widget.resolveVoteContext == null
          ? null
          : await sdk.getFinalizedHead();
      if (!mounted) {
        return;
      }
      final reads = block == null
          ? _service
          : RuntimeUpgradeService(
              chain: sdk,
              getFinalizedHead: () async => block,
            );
      final query = block == null
          ? _proposalQueryService
          : ProposalQueryService(chain: sdk, block: block);
      final futures = <Future<dynamic>>[
        reads.fetchProposalMeta(widget.proposalId),
        widget.resolveVoteContext == null
            ? reads.fetchRuntimeUpgradeProposal(widget.proposalId)
            : Future.value(_proposalInfo),
        reads.fetchJointTally(widget.proposalId),
        reads.fetchReferendumTally(widget.proposalId),
      ];

      final institution = widget.institution;
      if (institution != null) {
        futures.add(
          query.fetchEligibleVoterTickets(widget.proposalId, institution),
        );
        futures.add(
          reads.fetchJointVoteByInstitution(
            widget.proposalId,
            institution.cidNumber,
          ),
        );
        futures.add(
          reads.fetchJointInstitutionTally(
            widget.proposalId,
            institution.cidNumber,
          ),
        );
      }

      final results = await Future.wait(futures);
      final meta = results[0] as ProposalMeta?;
      final proposalInfo = results[1] as RuntimeUpgradeProposalInfo?;
      final jointTally = results[2] as ({int yes, int no});
      final referendumTally = results[3] as ({int yes, int no});

      List<EligibleVoterTicket> tickets = const [];
      bool? institutionVote;
      ({int yes, int no}) institutionAdminTally = (yes: 0, no: 0);
      Map<String, bool?> adminVotes = const {};
      List<CitizenWalletStateAccount> votableWallets = const [];
      CitizenWalletStateAccount? selectedVoteWallet = _selectedVoteWallet;
      if (institution != null) {
        tickets = (results[4] as List<EligibleVoterTicket>)
            .where((ticket) => ticket.voterRoleCode == _voterRoleCode)
            .toList();
        institutionVote = results[5] as bool?;
        institutionAdminTally = results[6] as ({int yes, int no});
        final votes = await reads.fetchJointTicketVotesBatch(
          widget.proposalId,
          institution.cidNumber,
          _voterRoleCode,
          tickets.map((ticket) => ticket.personCid!),
        );
        adminVotes = {
          for (final ticket in tickets)
            ticket.ticketKey: votes[ticket.personCid],
        };
        votableWallets = _matchingWallets(tickets, adminVotes);

        if (selectedVoteWallet == null ||
            !votableWallets.any(
              (wallet) => wallet.walletIndex == selectedVoteWallet!.walletIndex,
            )) {
          selectedVoteWallet = votableWallets.isNotEmpty
              ? votableWallets.first
              : null;
        }
      }

      if (!mounted) {
        return;
      }
      if (widget.resolveVoteContext == null) {
        try {
          await _detailStore.put(
            _snapshotFromChain(
              meta: meta,
              proposalInfo: proposalInfo,
              jointTally: jointTally,
              referendumTally: referendumTally,
              tickets: tickets,
              adminVotes: adminVotes,
              institutionVote: institutionVote,
              institutionAdminTally: institutionAdminTally,
            ),
          );
        } catch (_) {
          // 详情快照写入失败不能影响链上最新结果展示。 / The failure to write the detailed snapshot cannot affect the display of the latest results on the chain.
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _meta = meta;
        _proposalInfo = proposalInfo;
        _jointTally = jointTally;
        _referendumTally = referendumTally;
        _voterTickets = tickets;
        _institutionVote = institutionVote;
        _institutionAdminTally = institutionAdminTally;
        _ticketVotes = adminVotes;
        _votableWallets = votableWallets;
        _selectedVoteWallet = selectedVoteWallet;
        _loading = false;
        _ticketsReady = true;
      });
    } catch (e) {
      _ticketsReady = false;
      if (!mounted) {
        return;
      }
      if (widget.resolveVoteContext != null) rethrow;
      if (localSnapshot != null) {
        setState(() => _loading = false);
        return;
      }
      setState(() {
        _error = '协议升级链状态暂时不可用';
        _loading = false;
      });
    }
  }

  Future<ProposalDetailSnapshot?> _applyLocalSnapshot() async {
    try {
      final snapshot = await _detailStore.read(
        'runtime_upgrade',
        widget.proposalId,
      );
      if (snapshot == null || !mounted) return snapshot;
      final tickets = snapshot.voterTickets;
      if (widget.institution != null &&
          (tickets.isEmpty ||
              tickets.any(
                (ticket) =>
                    ticket.cidNumber != widget.institution!.cidNumber ||
                    ticket.voterRoleCode != _voterRoleCode ||
                    ticket.personCid == null,
              ))) {
        return null;
      }
      final votableWallets = _matchingWallets(tickets, snapshot.adminVotes);

      setState(() {
        _ticketsReady = false;
        _meta = _metaFromSnapshot(snapshot);
        _proposalInfo = _proposalInfoFromSnapshot(snapshot);
        _jointTally = (
          yes: _toInt(snapshot.extra['joint_yes']) ?? snapshot.yesCount,
          no: _toInt(snapshot.extra['joint_no']) ?? snapshot.noCount,
        );
        _referendumTally = (
          yes: _toInt(snapshot.extra['referendum_yes']) ?? 0,
          no: _toInt(snapshot.extra['referendum_no']) ?? 0,
        );
        _voterTickets = tickets;
        _institutionVote = _toBool(snapshot.extra['institution_vote']);
        _institutionAdminTally = (
          yes: _toInt(snapshot.extra['institution_yes']) ?? 0,
          no: _toInt(snapshot.extra['institution_no']) ?? 0,
        );
        _ticketVotes = snapshot.adminVotes;
        _votableWallets = votableWallets;
        _selectedVoteWallet = votableWallets.isNotEmpty
            ? votableWallets.first
            : null;
        _loading = false;
        _error = null;
      });
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  ProposalDetailSnapshot _snapshotFromChain({
    required ProposalMeta? meta,
    required RuntimeUpgradeProposalInfo? proposalInfo,
    required ({int yes, int no}) jointTally,
    required ({int yes, int no}) referendumTally,
    required List<EligibleVoterTicket> tickets,
    required Map<String, bool?> adminVotes,
    required bool? institutionVote,
    required ({int yes, int no}) institutionAdminTally,
  }) {
    return ProposalDetailSnapshot(
      proposalId: widget.proposalId,
      proposalKind: 'runtime_upgrade',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: meta?.status,
      yesCount: jointTally.yes,
      noCount: jointTally.no,
      threshold: _requiredAdminThreshold,
      admins: tickets
          .map((ticket) => ticket.voterAccountId)
          .whereType<String>()
          .toSet()
          .toList(),
      adminVotes: Map.of(adminVotes),
      pendingPublicKeys: const [],
      detail: _proposalInfoToJson(proposalInfo),
      extra: {
        'voter_tickets': ProposalDetailSnapshot.encodeTickets(tickets),
        'meta_kind': meta?.kind,
        'meta_stage': meta?.stage,
        'meta_status': meta?.status,
        'meta_internal_code': meta?.internalCode,
        'meta_subject_cid_numbers': meta?.subjectCidNumbers,
        'meta_actor_cid_number': meta?.actorCidNumber,
        'meta_execution_account_id': meta?.executionAccountId == null
            ? null
            : citizenAccountIdFromBytes(meta!.executionAccountId!),
        'joint_yes': jointTally.yes,
        'joint_no': jointTally.no,
        'referendum_yes': referendumTally.yes,
        'referendum_no': referendumTally.no,
        'institution_vote': institutionVote,
        'institution_yes': institutionAdminTally.yes,
        'institution_no': institutionAdminTally.no,
      },
    );
  }

  Map<String, Object?> _proposalInfoToJson(RuntimeUpgradeProposalInfo? info) {
    if (info == null) return const {};
    return {
      'actor_cid_number': info.actorCidNumber,
      'proposer': info.proposer,
      'reason': info.reason,
      'code_hash_hex': info.codeHashHex,
      'expected_pow_params_hash_hex': info.expectedPowParamsHashHex,
      'params_version': info.paramsVersion,
      'algorithm_version': info.algorithmVersion,
      'target_block_time_ms': info.targetBlockTimeMs,
      'adjustment_interval': info.adjustmentInterval,
      'max_adjust_up_factor': info.maxAdjustUpFactor,
      'max_adjust_down_divisor': info.maxAdjustDownDivisor,
    };
  }

  RuntimeUpgradeProposalInfo? _proposalInfoFromSnapshot(
    ProposalDetailSnapshot snapshot,
  ) {
    final detail = snapshot.detail;
    final actorCidNumber = detail['actor_cid_number']?.toString();
    final codeHash = detail['code_hash_hex']?.toString();
    final paramsHash = detail['expected_pow_params_hash_hex']?.toString();
    final paramsVersion = _toInt(detail['params_version']);
    final algorithmVersion = _toInt(detail['algorithm_version']);
    final targetBlockTimeMs = _toInt(detail['target_block_time_ms']);
    final adjustmentInterval = _toInt(detail['adjustment_interval']);
    final maxAdjustUpFactor = _toInt(detail['max_adjust_up_factor']);
    final maxAdjustDownDivisor = _toInt(detail['max_adjust_down_divisor']);
    if (actorCidNumber == null ||
        actorCidNumber.isEmpty ||
        codeHash == null ||
        codeHash.isEmpty ||
        paramsHash == null ||
        paramsVersion == null ||
        algorithmVersion == null ||
        targetBlockTimeMs == null ||
        adjustmentInterval == null ||
        maxAdjustUpFactor == null ||
        maxAdjustDownDivisor == null) {
      return null;
    }
    return RuntimeUpgradeProposalInfo(
      proposalId: snapshot.proposalId,
      actorCidNumber: actorCidNumber,
      proposer: detail['proposer']?.toString() ?? '',
      reason: detail['reason']?.toString() ?? '',
      codeHashHex: codeHash,
      expectedPowParamsHashHex: paramsHash,
      paramsVersion: paramsVersion,
      algorithmVersion: algorithmVersion,
      targetBlockTimeMs: targetBlockTimeMs,
      adjustmentInterval: adjustmentInterval,
      maxAdjustUpFactor: maxAdjustUpFactor,
      maxAdjustDownDivisor: maxAdjustDownDivisor,
    );
  }

  ProposalMeta? _metaFromSnapshot(ProposalDetailSnapshot snapshot) {
    final kind = _toInt(snapshot.extra['meta_kind']);
    final stage = _toInt(snapshot.extra['meta_stage']);
    final status = _toInt(snapshot.extra['meta_status']);
    if (kind == null || stage == null || status == null) return null;
    final executionAccountId = snapshot.extra['meta_execution_account_id']
        ?.toString();
    return ProposalMeta(
      proposalId: snapshot.proposalId,
      kind: kind,
      stage: stage,
      status: status,
      internalCode: snapshot.extra['meta_internal_code']?.toString(),
      actorCidNumber: snapshot.extra['meta_actor_cid_number']?.toString(),
      subjectCidNumbers: _toStringList(
        snapshot.extra['meta_subject_cid_numbers'],
      ),
      executionAccountId:
          executionAccountId == null || executionAccountId.isEmpty
          ? null
          : citizenAccountIdBytes(executionAccountId),
    );
  }

  int? _toInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    return int.tryParse(value.toString());
  }

  List<String> _toStringList(Object? value) {
    if (value is Iterable) {
      return value.map((v) => v.toString()).toList(growable: false);
    }
    return const [];
  }

  bool? _toBool(Object? value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value.toString() == 'true') return true;
    if (value.toString() == 'false') return false;
    return null;
  }

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }

  String _truncateAddress(String address) {
    if (address.length <= 14) return address;
    return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
  }

  String _truncateWalletAddress(String address) {
    if (address.length <= 18) return address;
    return '${address.substring(0, 8)}...${address.substring(address.length - 8)}';
  }

  Future<void> _submitJointVote(bool approve) async {
    final institution = widget.institution;
    final voteWallet = _selectedVoteWallet;
    if (institution == null || voteWallet == null) return;

    setState(() => _submitting = true);

    try {
      final result = await _service.submitJointVote(
        proposalId: widget.proposalId,
        actorCidNumber: institution.cidNumber,
        voterRoleCode: _voterRoleCode,
        approve: approve,
        signerPublicKey: citizenAccountIdBytes(voteWallet.accountId),
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      final accountId = _requireAccountId(voteWallet.accountId);
      final ticket = _voterTickets.singleWhere(
        (ticket) => ticket.voterAccountId == accountId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _ticketVotes = {..._ticketVotes, ticket.ticketKey: approve};
        _institutionAdminTally = (
          yes: _institutionAdminTally.yes + (approve ? 1 : 0),
          no: _institutionAdminTally.no + (approve ? 0 : 1),
        );
        _votableWallets = _votableWallets
            .where((w) => _requireAccountId(w.accountId) != accountId)
            .toList(growable: false);
        _selectedVoteWallet = _votableWallets.isNotEmpty
            ? _votableWallets.first
            : null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiJointVoteConfirmedBy(
              (_truncateAddress(result.txHash)).toString(),
            ),
          ),
          backgroundColor: AppTheme.primary,
        ),
      );
      if (widget.resolveVoteContext == null) {
        unawaited(_load(showSpinner: false));
      }
    } on AccountSecurityException catch (e) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message), backgroundColor: AppTheme.danger),
      );
    } catch (e) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiVotingFailed((e).toString())),
          backgroundColor: AppTheme.danger,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _confirmVote(bool approve) async {
    final resolve = widget.resolveVoteContext;
    if (_preparingVote || _submitting) return;
    if (resolve != null) setState(() => _preparingVote = true);
    try {
      if (resolve != null) {
        final verified = await resolve();
        if (!mounted) {
          return;
        }
        if (!verified.isAdmin) throw StateError('当前钱包没有投票资格');
        _verifiedVoteContext = verified;
      }
      // 缓存和入口上下文只用于展示；每次确认前重新核对冻结人员与当前绑定。 / The cache and entrance context are only for display; recheck the frozen person with the current binding before each confirmation.
      await _load(showSpinner: false);
      if (!mounted) return;
      if (_error != null || !_canSubmitVote) {
        throw StateError(_error ?? '提案已停止投票或当前钱包没有未使用的投票票据');
      }
      if (resolve != null && ModalRoute.of(context)?.isCurrent != true) return;
      final label = approve ? '赞成' : '反对';
      final choices = resolve != null && _votableWallets.length > 1
          ? _votableWallets
          : const <CitizenWalletStateAccount>[];
      var selected = _selectedVoteWallet;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, updateDialog) {
            return AlertDialog(
              title: Text(
                Language.of(
                  context,
                ).uiConfirmSubmissionOfTicket((label).toString()),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Language.of(
                      context,
                    ).uiVotesWillBeSubmitted((label).toString()),
                  ),
                  if (choices.isNotEmpty)
                    DropdownButton<int>(
                      isExpanded: true,
                      value: selected?.walletIndex,
                      items: [
                        for (final wallet in choices)
                          DropdownMenuItem(
                            value: wallet.walletIndex,
                            child: Text(
                              wallet.cc58Address,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (index) => updateDialog(() {
                        selected = choices.firstWhere(
                          (wallet) => wallet.walletIndex == index,
                        );
                      }),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(
                    MaterialLocalizations.of(context).cancelButtonLabel,
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(label),
                ),
              ],
            );
          },
        ),
      );
      if (!mounted || confirmed != true) return;
      if (resolve != null && ModalRoute.of(context)?.isCurrent != true) return;
      _selectedVoteWallet = selected;
      await _submitJointVote(approve);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(
                context,
              ).uiVotingVerificationFailed((error).toString()),
            ),
          ),
        );
      }
    } finally {
      if (resolve != null && mounted) {
        _verifiedVoteContext = null;
        await _readLocalDetail();
        if (mounted) setState(() => _preparingVote = false);
      }
    }
  }

  int? _resolvedStatusCode() {
    // 协议升级真实状态只以投票引擎元数据为准。 / The real status of protocol upgrade is only subject to the voting engine metadata.
    return _meta?.status;
  }

  String _institutionVoteLabel() {
    if (_institutionVote == null) return '待形成机构结果';
    return _institutionVote! ? '机构已赞成' : '机构已反对';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiProtocolUpgradeDetails,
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
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? _buildError()
          : _buildContent(),
      bottomNavigationBar: _buildBottomBar(),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(24)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: AppLayout.scaledValue(48),
              color: AppTheme.danger,
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Text(
              Language.of(context).uiLoadingFailed,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(6)),
            Text(
              _error!,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12),
                color: AppTheme.textTertiary,
              ),
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            SizedBox(height: AppLayout.scaledValue(16)),
            OutlinedButton(
              onPressed: widget.resolveVoteContext == null
                  ? _load
                  : _readLocalDetail,
              child: Text(Language.of(context).retry),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    return RefreshIndicator(
      onRefresh: () async {
        if (widget.resolveVoteContext == null) {
          await _load();
        } else {
          await _readLocalDetail();
        }
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          ProposalStatusBadge(
            status: _meta?.status,
            proposalId: widget.proposalId,
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          _buildProposalInfoCard(),
          SizedBox(height: AppLayout.scaledValue(16)),
          _buildJointVotingProgress(),
          if (_isAdmin) ...[
            SizedBox(height: AppLayout.scaledValue(16)),
            _buildInstitutionVoteCard(),
          ],
          if (_meta?.stage == 2) ...[
            SizedBox(height: AppLayout.scaledValue(16)),
            _buildJointReferendumProgress(),
          ],
        ],
      ),
    );
  }

  Widget _buildProposalInfoCard() {
    final info = _proposalInfo;
    final reason = info?.reason ?? '';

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
            Text(
              Language.of(context).uiProposalInformation,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            _buildInfoRow('提案 ID', formatProposalId(_meta?.displayMeta)),
            if (widget.institution != null) ...[
              Divider(height: AppLayout.scaledValue(20)),
              _buildInfoRow('当前机构简称', widget.institution!.shortName),
            ],
            if (info != null) ...[
              Divider(height: AppLayout.scaledValue(20)),
              _buildInfoRow(
                '发起人',
                _truncateAddress(info.proposer),
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: info.proposer));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(Language.of(context).uiAddressCopied),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
              Divider(height: AppLayout.scaledValue(20)),
              _buildInfoRow(
                'Code Hash',
                _truncateAddress(info.codeHashHex),
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: info.codeHashHex));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(Language.of(context).uiCodeHashcopied),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
              _buildRemarkRow('升级理由', reason),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRemarkRow(String label, String text) {
    if (text.isEmpty) {
      return _buildInfoRow(label, '无');
    }
    final isLong = text.length > 30;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: AppLayout.scaledValue(80),
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textPrimary,
            ),
            maxLines: _reasonExpanded ? null : 1,
            overflow: _reasonExpanded ? null : TextOverflow.ellipsis,
          ),
        ),
        if (isLong)
          GestureDetector(
            onTap: () => setState(() => _reasonExpanded = !_reasonExpanded),
            child: Icon(
              _reasonExpanded
                  ? Icons.keyboard_arrow_up
                  : Icons.keyboard_arrow_down,
              size: AppLayout.scaledValue(20),
              color: AppTheme.textTertiary,
            ),
          ),
      ],
    );
  }

  Widget _buildInfoRow(String label, String value, {VoidCallback? onCopy}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: AppLayout.scaledValue(80),
          child: Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textPrimary,
            ),
          ),
        ),
        if (onCopy != null)
          GestureDetector(
            onTap: onCopy,
            child: Icon(
              Icons.copy,
              size: AppLayout.scaledValue(16),
              color: AppTheme.textTertiary,
            ),
          ),
      ],
    );
  }

  Widget _buildJointVotingProgress() {
    final progress = jointVotePassThreshold > 0
        ? (_jointTally.yes / jointVotePassThreshold).clamp(0.0, 1.0)
        : 0.0;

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
            Text(
              Language.of(context).uiJointVotingProgress,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(6)),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: AppLayout.scaledValue(10),
                backgroundColor: AppTheme.border,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppTheme.primary,
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(8)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  Language.of(context).uiUpVotePassThreshold(
                    (_jointTally.yes).toString(),
                    (jointVotePassThreshold).toString(),
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
                Text(
                  Language.of(
                    context,
                  ).uiVoteAgainst((_jointTally.no).toString()),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    color: AppTheme.danger,
                  ),
                ),
              ],
            ),
            SizedBox(height: AppLayout.scaledValue(6)),
            Text(
              Language.of(
                context,
              ).uiTheTotalWeightOf((jointVoteTotal).toString()),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12),
                color: AppTheme.textTertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstitutionVoteCard() {
    final institution = widget.institution!;
    final progress = _requiredAdminThreshold > 0
        ? (_institutionAdminTally.yes / _requiredAdminThreshold).clamp(0.0, 1.0)
        : 0.0;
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
            Text(
              Language.of(context).uiThisOrganizationVotes,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            _buildInfoRow('机构简称', institution.shortName),
            Divider(height: AppLayout.scaledValue(20)),
            _buildInfoRow('投票状态', _institutionVoteLabel()),
            Divider(height: AppLayout.scaledValue(20)),
            Text(
              Language.of(context).uiPostVoterAgreeVotes(
                (_institutionAdminTally.yes).toString(),
                (_requiredAdminThreshold).toString(),
              ),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                fontWeight: FontWeight.w600,
                color: AppTheme.primary,
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(6)),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: AppLayout.scaledValue(8),
                backgroundColor: AppTheme.border,
                valueColor: AlwaysStoppedAnimation<Color>(
                  _institutionVote == true
                      ? AppTheme.primary
                      : AppTheme.warning,
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  Language.of(context).uiPostVoterObjectedTo(
                    (_institutionAdminTally.no).toString(),
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    color: AppTheme.danger,
                  ),
                ),
                Text(
                  Language.of(context).uiProposalPositionSnapshotPerson(
                    (_voterTickets.length).toString(),
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(12),
                    color: AppTheme.textTertiary,
                  ),
                ),
              ],
            ),
            Divider(height: AppLayout.scaledValue(20)),
            _buildVoteWalletSelector(),
            if (_voterTickets.isNotEmpty) ...[
              SizedBox(height: AppLayout.scaledValue(8)),
              Text(
                Language.of(context).uiInThisOrganizationOnly,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(12),
                  color: AppTheme.textTertiary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildVoteWalletSelector() {
    if (!_isAdmin) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(AppLayout.scaledValue(12)),
        decoration: BoxDecoration(
          color: AppTheme.warning.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        ),
        child: Text(
          Language.of(context).uiVoterWalletsBelongingTo,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            color: AppTheme.warning,
          ),
        ),
      );
    }

    if (_votableWallets.isEmpty) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(AppLayout.scaledValue(12)),
        decoration: BoxDecoration(
          color: AppTheme.surfaceMuted,
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        ),
        child: Text(
          _allImportedVotersVoted
              ? Language.of(context).allImportedWalletsEligible
              : Language.of(context).noEligibleWalletIs,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            color: AppTheme.textSecondary,
          ),
        ),
      );
    }

    if (_votableWallets.length == 1) {
      final wallet = _votableWallets.first;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          _truncateWalletAddress(wallet.cc58Address),
          style: TextStyle(fontSize: AppLayout.scaledValue(13)),
        ),
        subtitle: Text(
          citizenCc58FromAccountId(
            context.read<CitizenNetwork>(),
            wallet.accountId,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(11),
            color: AppTheme.textTertiary,
          ),
        ),
        trailing: Icon(
          Icons.shield_outlined,
          size: AppLayout.scaledValue(18),
          color: AppTheme.warning,
        ),
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(12)),
      decoration: BoxDecoration(
        color: AppTheme.success.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        border: Border.all(color: AppTheme.success.withValues(alpha: 0.2)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: _selectedVoteWallet?.walletIndex,
          isExpanded: true,
          items: _votableWallets.map((wallet) {
            return DropdownMenuItem<int>(
              value: wallet.walletIndex,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _truncateWalletAddress(wallet.cc58Address),
                      style: TextStyle(fontSize: AppLayout.scaledValue(13)),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SizedBox(width: AppLayout.scaledValue(8)),
                  Icon(
                    Icons.shield_outlined,
                    size: AppLayout.scaledValue(18),
                    color: AppTheme.warning,
                  ),
                ],
              ),
            );
          }).toList(),
          onChanged: (walletIndex) {
            if (walletIndex == null) return;
            setState(() {
              _selectedVoteWallet = _votableWallets.firstWhere(
                (wallet) => wallet.walletIndex == walletIndex,
              );
            });
          },
        ),
      ),
    );
  }

  Widget _buildJointReferendumProgress() {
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
            Text(
              Language.of(context).uiUnionReferendumProgress,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  Language.of(
                    context,
                  ).uiUpVote((_referendumTally.yes).toString()),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
                Text(
                  Language.of(
                    context,
                  ).uiVoteAgainst((_referendumTally.no).toString()),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    color: AppTheme.danger,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 联合公投阶段判断 / Joint referendum stage judgment
  bool get _jointReferendumOpen =>
      (_meta?.status == 0) && (_meta?.stage == 2) && _resolvedStatusCode() == 0;

  Widget? _buildBottomBar() {
    if (_loading || _error != null) return null;
    if (_jointVoteOpen &&
        (_isAdmin ||
            (widget.resolveVoteContext != null &&
                widget.institution != null))) {
      return _buildVoteButtons();
    }
    // 联合公投阶段：所有用户显示投票按钮（链上公民身份校验后续完善） / Joint referendum stage: all users display the voting button (follow-up improvement of on-chain citizenship verification)
    if (_jointReferendumOpen) {
      return _buildJointReferendumButtons();
    }
    // 非投票阶段但存在机构签名钱包上下文：显示禁用状态的投票按钮。 / Non-voting stage but there is an institutional signature wallet context: the voting button that shows the disabled state.
    if (_isAdmin) {
      return _buildVoteButtons();
    }
    return null;
  }

  Widget _buildJointReferendumButtons() {
    return Container(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        MediaQuery.of(context).padding.bottom + 12,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: AppTheme.textPrimary.withValues(alpha: 0.06),
            blurRadius: AppLayout.scaledValue(8),
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              Language.of(context).uiJointReferendum,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(13),
                color: AppTheme.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: _submitting
                      ? null
                      : () => _confirmJointReferendumVote(false),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.danger,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppTheme.danger.withValues(
                      alpha: 0.25,
                    ),
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaledValue(14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                  ),
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaledValue(18),
                          height: AppLayout.scaledValue(18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(Language.of(context).uiObject),
                ),
              ),
              SizedBox(width: AppLayout.scaledValue(12)),
              Expanded(
                child: ElevatedButton(
                  onPressed: _submitting
                      ? null
                      : () => _confirmJointReferendumVote(true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.success,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppTheme.success.withValues(
                      alpha: 0.25,
                    ),
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaledValue(14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                  ),
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaledValue(18),
                          height: AppLayout.scaledValue(18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(Language.of(context).uiAgree),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _confirmJointReferendumVote(bool approve) {
    final label = approve ? '赞成' : '反对';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          Language.of(context).uiConfirmJointReferendum((label).toString()),
        ),
        content: Text(
          Language.of(context).uiWillVoteOnThis((label).toString()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _submitJointReferendumVote(approve);
            },
            child: Text(label),
          ),
        ],
      ),
    );
  }

  Future<void> _submitJointReferendumVote(bool approve) async {
    // 联合公投提交依赖链上 cast_referendum extrinsic，入口未开放前只提示状态。 / The joint referendum submission depends on the chain cast_referendum extrinsic, and only prompts the status before the entrance is opened.
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(Language.of(context).uiTheJointReferendumFunction),
        backgroundColor: AppTheme.warning,
      ),
    );
  }

  Widget _buildVoteButtons() {
    final canVote =
        !_preparingVote &&
        !_submitting &&
        (widget.resolveVoteContext != null ? _jointVoteOpen : _canSubmitVote);
    final disabledReason = widget.resolveVoteContext == null
        ? _voteDisabledReason
        : null;
    return Container(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        MediaQuery.of(context).padding.bottom + 12,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: AppTheme.textPrimary.withValues(alpha: 0.06),
            blurRadius: AppLayout.scaledValue(8),
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (disabledReason != null)
            Padding(
              padding: EdgeInsets.only(bottom: AppLayout.scaledValue(10)),
              child: Text(
                disabledReason,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  color: AppTheme.textTertiary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: canVote ? () => _confirmVote(false) : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.danger,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppTheme.danger.withValues(
                      alpha: 0.25,
                    ),
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaledValue(14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                  ),
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaledValue(18),
                          height: AppLayout.scaledValue(18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(Language.of(context).uiObject),
                ),
              ),
              SizedBox(width: AppLayout.scaledValue(12)),
              Expanded(
                child: ElevatedButton(
                  onPressed: canVote ? () => _confirmVote(true) : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.success,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppTheme.success.withValues(
                      alpha: 0.25,
                    ),
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaledValue(14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                  ),
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaledValue(18),
                          height: AppLayout.scaledValue(18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(Language.of(context).uiAgree),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// 介绍运行时升级发起和投票流程，保留移动端只读入口。 / Introduce the launch-time upgrade launch and voting process, and keep the mobile read-only entrance.

/// 协议升级介绍页。 / Protocol upgrade introduction page.
///
/// citizenapp 端只负责展示协议升级流程和后续投票入口说明， / The citizenapp end is only responsible for displaying the protocol upgrade process and the follow-up voting entrance instructions.
/// 不在移动端发起协议升级提案。 / Do not initiate the protocol upgrade proposal on the mobile terminal.
class RuntimeUpgradePage extends StatelessWidget {
  const RuntimeUpgradePage({super.key, required this.adminWallets});

  final List<CitizenWalletStateAccount> adminWallets;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiProtocolUpgrade,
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
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildHeader(context),
          SizedBox(height: AppLayout.scaled(context, 18)),
          _buildInfoCard(
            icon: Icons.info_outline,
            title: '协议升级是什么',
            body: '协议升级用于更新链上运行协议。升级提案会携带新的 WASM 代码哈希和升级理由，经过联合投票通过后再由链上流程执行。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.desktop_windows_outlined,
            title: '发起位置',
            body: '协议升级提案只在 node 管理端发起。citizenapp 端只负责说明、查看详情和参与投票。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.how_to_vote_outlined,
            title: '投票流程',
            body:
                '提案创建后会出现在治理提案列表和机构详情页。机构管理员可进入协议升级详情页查看升级理由、代码哈希和投票状态，并按页面提示完成投票。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.verified_outlined,
            title: '执行结果',
            body:
                '联合投票通过后由链上协议升级模块执行升级。详情页展示的真实状态以投票引擎记录为准，包括投票中、已否决、已执行和执行失败。',
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      decoration: BoxDecoration(
        color: AppTheme.info.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.info.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Container(
            width: AppLayout.scaledValue(40),
            height: AppLayout.scaledValue(40),
            decoration: BoxDecoration(
              color: AppTheme.info.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
            ),
            child: Icon(
              Icons.arrow_upward,
              size: AppLayout.scaledValue(20),
              color: AppTheme.info,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  Language.of(context).uiProtocolUpgrade,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(18),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primary,
                  ),
                ),
                SizedBox(height: AppLayout.scaledValue(4)),
                Text(
                  Language.of(context).readTheProcessThen,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    height: 1.4,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoCard({
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: AppLayout.scaledValue(20), color: AppTheme.primary),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(15),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primary,
                  ),
                ),
                SizedBox(height: AppLayout.scaledValue(6)),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    height: 1.5,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// 读取运行时升级提案摘要，协调已有详情页联合投票。 / Read the summary of the runtime upgrade proposal and coordinate the joint voting on the existing details page.

/// 协议升级提案链上交互服务。 / Protocol upgrade proposal on-chain interactive service.
///
/// 负责协议升级提案详情查询，并保留现有详情页投票提交能力。 / Responsible for the detailed inquiry of the agreement escalation proposal, and retain the ability to vote and submit on the existing details page.
class RuntimeUpgradeService {
  final CitizenNetwork? _network;
  CitizenNetwork get network => _network ?? (throw StateError("未提供所属网络"));
  RuntimeUpgradeService({
    CitizenSdk? chain,
    CitizenNetwork? network,
    CitizenSdk? transactions,
    CitizenCallBuilder? buildCall,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
    Future<CitizenPreparedTransaction> Function(
      Uint8List sourceAccountId,
      Uint8List callData,
    )?
    prepareTransaction,
    Future<CitizenTransactionExecution> Function(String preparationId)?
    executePreparedTransaction,
    Future<void> Function(String executionId)?
    cancelPreparedTransactionExecution,
    Future<CitizenTransactionExecutionCompleted> Function(
      String executionId,
      String response,
    )?
    consumePreparedTransactionQrResponse,
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)?
    getStorageRuntimeContext,
  }) : _network = network ?? chain?.network,
       _buildCall =
           buildCall ??
           transactions?.buildCall ??
           chain?.buildCall ??
           ((pallet, method, fields) => throw StateError('未配置buildCall')),
       _proposalQuery = ProposalQueryService(
         chain: chain,
         getSystemEvents: getSystemEvents,
         getRuntimeContext: getRuntimeContext,
         getStorageRuntimeContext: getStorageRuntimeContext,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _getStorageRuntimeContext =
           getStorageRuntimeContext ??
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch')),
       _prepareTransaction =
           prepareTransaction ??
           transactions?.prepareTransaction ??
           ((Uint8List sourceAccountId, Uint8List callData) =>
               throw StateError('未配置prepareTransaction')),
       _executePreparedTransaction =
           executePreparedTransaction ??
           transactions?.executePreparedTransaction ??
           ((String preparationId) =>
               throw StateError('未配置executePreparedTransaction')),
       _cancelPreparedTransactionExecution =
           cancelPreparedTransactionExecution ??
           transactions?.cancelPreparedTransactionExecution ??
           ((String executionId) =>
               throw StateError('未配置cancelPreparedTransactionExecution')),
       _consumePreparedTransactionQrResponse =
           consumePreparedTransactionQrResponse ??
           transactions?.consumePreparedTransactionQrResponse ??
           ((String executionId, String response) =>
               throw StateError('未配置consumePreparedTransactionQrResponse'));
  final CitizenCallBuilder _buildCall;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getStorageRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;
  final Future<CitizenPreparedTransaction> Function(
    Uint8List sourceAccountId,
    Uint8List callData,
  )
  _prepareTransaction;
  final Future<CitizenTransactionExecution> Function(String preparationId)
  _executePreparedTransaction;
  final Future<void> Function(String executionId)
  _cancelPreparedTransactionExecution;
  final Future<CitizenTransactionExecutionCompleted> Function(
    String executionId,
    String response,
  )
  _consumePreparedTransactionQrResponse;

  final ProposalQueryService _proposalQuery;

  // ──── 常量 ──── / ──── Constant ────

  /// runtime-upgrade 写入 VotingEngine::ProposalData 的业务前缀。 / Runtime-upgrade writes the business prefix of VotingEngine::ProposalData.
  static const _moduleTag = [0x72, 0x74, 0x2d, 0x75, 0x70, 0x67]; // rt-upg

  // ──── Extrinsic 提交 ──── / ──── Extrinsic Submission ────

  /// 提交机构岗位有效选民的联合投票。 / Submit the joint vote of valid voters in the position of the institution.
  ///
  /// 联合投票必须等待 finalized，并核对同一交易的完整 runtime 投票事件。 / The joint vote must wait for finalized and check the complete runtime voting event of the same transaction.
  /// tx_hash 只代表交易提交，不能代表投票已经生效。 / tx_hash only represents the transaction submission, and cannot represent that the vote has taken effect.
  Future<({String txHash, int usedNonce, String blockHash})> submitJointVote({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (signerPublicKey.length != 32) throw ArgumentError('签名公钥必须为32字节');
    final callData = await _buildJointVoteCall(
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      voterRoleCode: voterRoleCode,
      approve: approve,
    );
    final result = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmRuntimeJointVote(
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      voterRoleCode: voterRoleCode,
      approve: approve,
      signerPublicKey: signerPublicKey,
      execution: result.execution,
    );
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  // ──── 链上查询 ──── / ──── On-chain query ────

  /// 查询协议升级提案详情。返回 null 表示不存在。 / Check the details of the agreement upgrade proposal. Returning null means that it does not exist.
  ///
  /// ProposalData 是 `BoundedVec<u8>`，SCALE 编码为 Compact 长度前缀 + 原始字节。 / ProposalData is `BoundedVec<u8>`, and SCALE is encoded as Compact length prefix + original byte.
  /// 原始字节布局： / Original byte layout:
  ///   actor_cid_number: CidNumber + proposer: AccountId32(32)
  ///   + reason: `Vec<u8>`(Compact len + bytes)
  ///   + code_hash: [u8;32] + expected_pow_params_hash: [u8;32]
  ///   + PowDifficultyParams 固定字段。真实状态只读取 VotingEngine::Proposals.status。 / plus the fixed fields of PowDifficultyParams. Read the actual status only from VotingEngine::Proposals.status.
  Future<RuntimeUpgradeProposalInfo?> fetchRuntimeUpgradeProposal(
    BigInt proposalId,
  ) async {
    final raw = await _readStorage('VotingEngine', 'ProposalData', [
      proposalId,
    ]);
    if (raw == null || raw.isEmpty) return null;
    return decodeRuntimeUpgradeStorageValue(proposalId, raw);
  }

  /// 解码 `ProposalData` 的原始 storage value（带 Compact 长度前缀）。 / Decode the original storage value of `ProposalData` (with Compact length prefix).
  ///
  /// 分页列表会批量读取 ProposalData，随后在内存里按提案类型解码； / The paging list will read ProposalData in batches, and then decode it in memory by proposal type;
  /// 这里提供公共入口，避免不同页面各自复制一套 runtime 提案解码逻辑。 / A public entrance is provided here to avoid different pages copying a set of runtime proposal decoding logic.
  RuntimeUpgradeProposalInfo? decodeRuntimeUpgradeStorageValue(
    BigInt proposalId,
    Uint8List raw,
  ) {
    try {
      int offset = 0;
      final (vecLen, lenBytes) = _decodeCompact(raw, offset);
      offset += lenBytes;
      if (offset + vecLen != raw.length) return null;
      final data = raw.sublist(offset, offset + vecLen);
      return _decodeRuntimeUpgradeAction(proposalId, data);
    } catch (_) {
      return null;
    }
  }

  /// 查询联合投票计数（JointTallies）。 / Check the count of joint voting (JointTallies).
  ///
  /// 存储值为VoteCountU32，包含yes和no两个u32字段，共8字节。 / Value: VoteCountU32 { yes: u32, no: u32 } = 8 bytes。
  Future<({int yes, int no})> fetchJointTally(BigInt proposalId) async {
    final data = await _readStorage('JointVote', 'JointTallies', [proposalId]);
    if (data == null || data.length != 8) return (yes: 0, no: 0);
    // VoteCountU32按小端序编码yes和no两个u32字段，各4字节。 / VoteCountU32: { yes: u32, no: u32 } — 4+4 bytes little-endian
    final yes = _decodeU32(data, 0);
    final no = _decodeU32(data, 4);
    return (yes: yes, no: no);
  }

  /// 查询联合投票中某机构的投票记录。 / Check the voting records of an institution in the joint voting.
  ///
  /// 双 map：blake2_128_concat(u64_le) + blake2_128_concat(CidNumber)。 / Double map: blake2_128_concat(u64_le) + blake2_128_concat(CidNumber).
  /// Value: `Option<bool>` — null=未投票，true=赞成，false=反对。 / Value: `Option<bool>` — null=no vote, true=yes, false=no.
  Future<bool?> fetchJointVoteByInstitution(
    BigInt proposalId,
    String actorCidNumber,
  ) async {
    final data = await _readStorage('JointVote', 'JointVotesByInstitution', [
      proposalId,
      _cidBytes(actorCidNumber),
    ]);
    return _decodeBoolVote(data);
  }

  /// 查询某机构在联合投票阶段的岗位选民票数统计。 / Check the statistics of the voter votes of a certain institution in the joint voting stage.
  Future<({int yes, int no})> fetchJointInstitutionTally(
    BigInt proposalId,
    String actorCidNumber,
  ) async {
    final data = await _readStorage('JointVote', 'JointInstitutionTallies', [
      proposalId,
      _cidBytes(actorCidNumber),
    ]);
    if (data == null || data.length != 8) return (yes: 0, no: 0);
    return (yes: _decodeU32(data, 0), no: _decodeU32(data, 4));
  }

  /// 查询某岗位快照选民在某机构联合投票中的投票记录。 / Query the voting record of a post snapshot voter in a joint vote of an institution.
  Future<bool?> fetchJointTicketVote(
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    String personCid, {
    CitizenBlockRef? block,
  }) async {
    final runtime = await _finalizedRuntime(block);
    final key = _jointTicketVoteKey(
      runtime,
      proposalId,
      actorCidNumber,
      voterRoleCode,
      personCid,
    );
    if (key == null) return null;
    final data = await _getStorage(runtime.block, key);
    return _decodeBoolVote(data);
  }

  /// 批量查询联合投票岗位选民记录。 / Check the voter records of joint voting positions in bulk.
  ///
  /// 协议升级详情页必须批量读取稳定 storage `JointVotesByTicket`，不能逐个 / The protocol upgrade details page must read the stable storage `JointVotesByTicket` in batches, and cannot be read one by one.
  /// 岗位选民发起 RPC；storage 旧名不构成管理员授权语义。 / The voters of the position initiate RPC; the old name of storage does not constitute the semantics of administrator authorization.
  Future<Map<String, bool?>> fetchJointTicketVotesBatch(
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    Iterable<String> personCids,
  ) async {
    if (personCids.isEmpty) return const {};
    final runtime = await _finalizedRuntime();
    final keyByPersonCid = <String, String>{};
    for (final personCid in personCids) {
      final normalizedPersonCid = _requirePersonCid(personCid);
      final key = _jointTicketVoteKey(
        runtime,
        proposalId,
        actorCidNumber,
        voterRoleCode,
        normalizedPersonCid,
      );
      if (key == null) continue;
      keyByPersonCid[normalizedPersonCid] = _hexEncode(key);
    }
    if (keyByPersonCid.isEmpty) return const {};
    final values = await _fetchStorageBatchChunked(
      runtime.block,
      keyByPersonCid.values,
    );
    return {
      for (final entry in keyByPersonCid.entries)
        entry.key: _decodeBoolVote(values[entry.value]),
    };
  }

  /// 跨提案批量查询联合投票：输入 `{proposal_id: (机构 CID, [account_id])}`， / Cross-proposal bulk query joint voting: enter `{proposal_id: (institution CID, [account_id])}`,
  /// 一次链查返回 `{proposal_id: {account_id: vote?}}`。 / A chain check returns `{proposal_id: {account_id: vote?}} `.
  ///
  /// (批量读取与快照):与内部投票同理,广场上多个联合投票提案合并成单次 / (Batch reading and snapshot): As with internal voting, multiple joint voting proposals in the square are merged into a single
  /// 分块读取,避免每提案一次 RPC。 / Read in blocks to avoid RPC once per proposal.
  Future<Map<BigInt, Map<String, bool?>>> fetchJointTicketVotesForProposals(
    Map<
      BigInt,
      ({String actorCidNumber, String voterRoleCode, List<String> personCids})
    >
    byProposal,
  ) async {
    if (byProposal.values.every((item) => item.personCids.isEmpty)) {
      return const {};
    }
    final runtime = await _finalizedRuntime();
    final keyToCoord = <String, ({BigInt pid, String personCid})>{};
    for (final entry in byProposal.entries) {
      for (final personCid in entry.value.personCids) {
        final normalizedPersonCid = _requirePersonCid(personCid);
        final key = _jointTicketVoteKey(
          runtime,
          entry.key,
          entry.value.actorCidNumber,
          entry.value.voterRoleCode,
          normalizedPersonCid,
        );
        if (key == null) continue;
        keyToCoord[_hexEncode(key)] = (
          pid: entry.key,
          personCid: normalizedPersonCid,
        );
      }
    }
    if (keyToCoord.isEmpty) return const {};
    final values = await _fetchStorageBatchChunked(
      runtime.block,
      keyToCoord.keys,
    );
    final result = <BigInt, Map<String, bool?>>{};
    keyToCoord.forEach((key, coord) {
      (result[coord.pid] ??= <String, bool?>{})[coord.personCid] =
          _decodeBoolVote(values[key]);
    });
    return result;
  }

  Uint8List? _jointTicketVoteKey(
    CitizenRuntimeContext runtime,
    BigInt proposalId,
    String actorCidNumber,
    String voterRoleCode,
    String personCid,
  ) {
    _requirePersonCid(personCid);
    return runtime.storageKey('JointVote', 'JointVotesByTicket', [
      proposalId,
      [
        [_cidBytes(actorCidNumber), _roleBytes(voterRoleCode)],
        _cidBytes(personCid),
      ],
    ]);
  }

  static String _requirePersonCid(String cid) {
    if (!InstitutionRoleStorageCodec.isPersonCid(cid)) {
      throw const FormatException('联合投票票据必须使用人员CID');
    }
    return cid;
  }

  bool? _decodeBoolVote(Uint8List? data) {
    if (data == null) return null;
    if (data.length != 1 || (data[0] != 0 && data[0] != 1)) {
      throw const FormatException('JointVote 投票记录必须是严格的 SCALE bool');
    }
    return data[0] == 1;
  }

  /// 查询联合公投计数（ReferendumTallies）。 / Query the count of the joint referendum (ReferendumTallies).
  ///
  /// 存储值为VoteCountU64，包含yes和no两个u64字段，共16字节。 / Value: VoteCountU64 { yes: u64, no: u64 } = 16 bytes。
  Future<({int yes, int no})> fetchReferendumTally(BigInt proposalId) async {
    final data = await _readStorage('JointVote', 'ReferendumTallies', [
      proposalId,
    ]);
    if (data == null || data.length != 16) return (yes: 0, no: 0);
    // VoteCountU64按小端序编码yes和no两个u64字段，各8字节。 / VoteCountU64: { yes: u64, no: u64 } — 8+8 bytes little-endian
    final yes = _decodeU64(data.sublist(0, 8));
    final no = _decodeU64(data.sublist(8, 16));
    return (yes: yes, no: no);
  }

  /// 查询提案完整元数据（status + institution bytes）。 / Query the complete metadata of the proposal (status + institution bytes).
  /// 返回 null 表示提案不存在。 / Returning null means that the proposal does not exist.
  Future<ProposalMeta?> fetchProposalMeta(BigInt proposalId) async {
    return _proposalQuery.fetchProposalMeta(proposalId);
  }

  /// 查询 NextProposalId（投票引擎全局递增 ID）。 / Query NextProposalId (voting engine global incremental ID).
  Future<BigInt> fetchNextProposalId() {
    return _proposalQuery.fetchNextProposalId();
  }

  // ──── 内部：解码 ──── / ──── Internal: Decoding ────

  /// 解码协议升级提案摘要 SCALE 数据。 / Decode the summary SCALE data of the protocol upgrade proposal.
  RuntimeUpgradeProposalInfo? _decodeRuntimeUpgradeAction(
    BigInt proposalId,
    Uint8List data,
  ) {
    try {
      if (!_startsWith(data, _moduleTag)) return null;
      var offset = _moduleTag.length;

      final actorCid = _decodeCidNumber(data, offset);
      final actorCidNumber = actorCid.$1;
      offset = actorCid.$2;

      // 提案人字段proposer：32字节AccountId32。 / proposer: AccountId32 (32 bytes)
      if (offset + 32 > data.length) return null;
      final proposerBytes = data.sublist(offset, offset + 32);
      offset += 32;

      // 原因字段reason：Vec<u8>，编码为Compact长度前缀加字节。 / reason: Vec<u8> (Compact length + bytes)
      final (reasonLen, reasonLenSize) = _decodeCompact(data, offset);
      offset += reasonLenSize;
      if (offset + reasonLen > data.length) return null;
      final reasonBytes = data.sublist(offset, offset + reasonLen);
      final reason = utf8.decode(reasonBytes, allowMalformed: false);
      offset += reasonLen;

      // code_hash: [u8; 32]
      if (offset + 32 > data.length) return null;
      final codeHashBytes = data.sublist(offset, offset + 32);
      offset += 32;

      if (offset + 32 + 34 > data.length) return null;
      final expectedPowParamsHashBytes = data.sublist(offset, offset + 32);
      offset += 32;
      final paramsVersion = _decodeU32(data, offset);
      offset += 4;
      final algorithmVersion = data[offset] | (data[offset + 1] << 8);
      offset += 2;
      final targetBlockTimeMs = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;
      final adjustmentInterval = _decodeU32(data, offset);
      offset += 4;
      final maxAdjustUpFactor = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;
      final maxAdjustDownDivisor = _decodeU64(data.sublist(offset, offset + 8));
      offset += 8;

      // 协议升级摘要不保存业务状态，避免与投票引擎终态脱节。 / The protocol upgrade summary does not save the business status to avoid disconnecting from the final state of the voting engine.
      if (offset != data.length) return null;

      final proposerCc58 = citizenCc58FromAccountIdBytes(
        network,
        proposerBytes,
      );
      final codeHashHex = _hexEncode(Uint8List.fromList(codeHashBytes));

      return RuntimeUpgradeProposalInfo(
        proposalId: proposalId,
        actorCidNumber: actorCidNumber,
        proposer: proposerCc58,
        reason: reason,
        codeHashHex: codeHashHex,
        expectedPowParamsHashHex: _hexEncode(
          Uint8List.fromList(expectedPowParamsHashBytes),
        ),
        paramsVersion: paramsVersion,
        algorithmVersion: algorithmVersion,
        targetBlockTimeMs: targetBlockTimeMs,
        adjustmentInterval: adjustmentInterval,
        maxAdjustUpFactor: maxAdjustUpFactor,
        maxAdjustDownDivisor: maxAdjustDownDivisor,
      );
    } catch (_) {
      return null;
    }
  }

  bool _startsWith(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  // ──── 内部：extrinsic 编码 ──── / ──── Internal: extrinsic coding ────

  Future<Uint8List> _buildJointVoteCall({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
  }) {
    if (proposalId.isNegative) throw ArgumentError('proposal_id不得为负');
    return _buildCall('JointVote', 'cast_role_vote', [
      proposalId,
      _cidBytes(actorCidNumber),
      _roleBytes(voterRoleCode),
      approve,
    ]);
  }

  /// 签名、提交并等待交易最终执行成功。 / Sign, submit and wait for the transaction to be executed successfully.
  ///
  /// 返回交易哈希、runtime nonce 和最终执行块哈希。 / Return transaction hash, runtime nonce and final execution block hash.
  Future<({String txHash, int usedNonce, CitizenExecution execution})>
  _executeFinalized({
    required Uint8List callData,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final prepared = await _prepareTransaction(signerPublicKey, callData);
    final started = await _executePreparedTransaction(prepared.preparationId);
    final completed = await completeCitizenTransaction(
      started,
      requestResponse: externalSigning,
      consumeResponse: _consumePreparedTransactionQrResponse,
      cancelExecution: _cancelPreparedTransactionExecution,
    );
    if (completed == null) throw StateError('联合投票签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null ||
        completed.execution!.status != CitizenExecutionStatus.success ||
        completed.execution!.block.finality != CitizenBlockFinality.finalized) {
      throw StateError(completed.poolRejectionReason ?? '联合投票交易执行失败');
    }
    return (
      txHash: '0x${_hexEncode(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
      execution: completed.execution!,
    );
  }

  /// who 为当前签名账户；换绑后不能据此猜测历史票据的 canonical storage 键。 / Who is the current signature account; after changing the binding, the canonical storage key of the historical bill cannot be guessed from this.
  Future<void> _confirmRuntimeJointVote({
    required BigInt proposalId,
    required String actorCidNumber,
    required String voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
    required CitizenExecution execution,
  }) async {
    final events = await _proposalQuery.fetchExecutionEvents(execution);
    final matches = events
        .where(
          (event) =>
              event.pallet == 'JointVote' &&
              event.name == 'JointInstitutionTicketVoteCast',
        )
        .toList();
    if (matches.length != 1) throw StateError('执行块缺少唯一的本次联合投票事件');
    final event = matches.single;
    final fields = event.fields as Map<String, Object?>;
    if (event.fieldUnsigned('proposal_id') != proposalId ||
        fields['approve'] != approve ||
        _hexEncode(event.fieldBytes('who')) != _hexEncode(signerPublicKey) ||
        utf8.decode(event.fieldBytes('cid_number')) != actorCidNumber ||
        utf8.decode(event.fieldBytes('voter_role_code')) != voterRoleCode) {
      throw StateError('联合投票事件与本次提案、机构、签署人、岗位或方向不一致');
    }
  }

  Future<CitizenRuntimeContext> _finalizedRuntime([
    CitizenBlockRef? block,
  ]) async {
    final finalized = block ?? await _getFinalizedHead();
    if (finalized.finality != CitizenBlockFinality.finalized) {
      throw StateError('联合投票查询需要finalized块');
    }
    return _getStorageRuntimeContext(finalized);
  }

  Future<Uint8List?> _readStorage(
    String pallet,
    String storage,
    List<Object> keys,
  ) async {
    final runtime = await _finalizedRuntime();
    return _getStorage(
      runtime.block,
      runtime.storageKey(pallet, storage, keys),
    );
  }

  Future<Map<String, Uint8List?>> _fetchStorageBatchChunked(
    CitizenBlockRef finalized,
    Iterable<String> keyHexes, {
    int chunkSize = 100,
  }) async {
    final keys = keyHexes.toSet().toList(growable: false);
    if (keys.isEmpty) return const <String, Uint8List?>{};
    final result = <String, Uint8List?>{};
    for (var offset = 0; offset < keys.length; offset += chunkSize) {
      final end = (offset + chunkSize).clamp(0, keys.length);
      final chunk = keys.sublist(offset, end);
      final values = await _getStorageBatch(
        finalized,
        chunk
            .map((key) => Uint8List.fromList(_hexDecode(key)))
            .toList(growable: false),
      );
      for (var index = 0; index < chunk.length; index++) {
        result[chunk[index]] = values[index];
      }
    }
    return result;
  }

  int _decodeU64(Uint8List data) =>
      CitizenScale.readUnsigned(data, 0, 8).toInt();

  int _decodeU32(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();

  (String, int) _decodeCidNumber(Uint8List data, int offset) {
    final (length, lengthSize) = _decodeCompact(data, offset);
    final start = offset + lengthSize;
    final end = start + length;
    if (length == 0 || length > 32 || end > data.length) {
      throw const FormatException('CidNumber SCALE 编码无效');
    }
    return (utf8.decode(data.sublist(start, end), allowMalformed: false), end);
  }

  Uint8List _cidBytes(String cidNumber) {
    final cidBytes = utf8.encode(cidNumber.trim());
    if (cidBytes.isEmpty || cidBytes.length > 32) {
      throw ArgumentError('机构 CID 的 UTF-8 长度必须为 1..32 字节');
    }
    return Uint8List.fromList(cidBytes);
  }

  Uint8List _roleBytes(String voterRoleCode) {
    final roleBytes = utf8.encode(voterRoleCode.trim());
    if (roleBytes.isEmpty || roleBytes.length > 64) {
      throw ArgumentError('岗位码的 UTF-8 长度必须为 1..64 字节');
    }
    return Uint8List.fromList(roleBytes);
  }

  (int, int) _decodeCompact(Uint8List data, int offset) =>
      CitizenScale.readCompact(data, offset);

  static String _hexEncode(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static List<int> _hexDecode(String hex) {
    final clean = _normalizeHex(hex);
    final out = <int>[];
    for (var i = 0; i + 1 < clean.length; i += 2) {
      out.add(int.parse(clean.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  static String _normalizeHex(String hex) {
    final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
    return clean.toLowerCase();
  }
}
