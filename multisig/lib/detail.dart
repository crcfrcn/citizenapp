// 转账提案详情页面。 / Details page of the transfer proposal.

import 'package:citizen_sdk/citizen_sdk.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter/services.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_citizen/institution/data.dart' show InstitutionInfo;
import 'package:citizen_citizen/proposal/data.dart'
    show ProposalContext, EligibleVoterTicket;

import 'package:citizen_citizen/proposal/service.dart'
    show proposalReadStage, readProposalBlock;
import 'package:citizen_citizen/proposal/store.dart'
    show ProposalDetailLocalStore, ProposalDetailSnapshot;
import 'package:citizen_citizen/proposal/vote.dart'
    show
        InternalVoteService,
        ProposalAdminVoteList,
        ProposalStatusBadge,
        ProposalVoteActions,
        ProposalVoteProgress;
import 'package:citizen_multisig/data.dart'
    show
        MultisigTransferBalanceGuard,
        SafetyFundProposalInfo,
        SweepProposalInfo,
        TransferProposalInfo;

import 'package:citizen_multisig/service.dart' show MultisigTransferService;
import 'package:citizen_scanner/sign.dart';
import 'package:language/language.dart';

// 展示转账、安全基金或归集提案详情，协调就绪、刷新和投票。 / Display the details of the transfer, safety fund or collection proposal, and coordinate readiness, refresh and voting.

/// 详情页展示/投票的三种提案类型。 / Three types of proposals displayed/voted on the details page.
///
/// 决定：读哪个 storage map 与 QR 签名如何展示。 / Decide: read which storage map and how to display the QR signature.
/// 投票动作统一走 `InternalVote::cast`(20.0);`kind` 仅影响"创建提案" / The voting action is unified `InternalVote::cast`(20.0);`kind` only affects "create a proposal"
/// 路径与详情展示逻辑。 / Path and detail display logic.
enum MultisigTransferKind {
  /// 机构转账提案（propose_transfer, pallet=17 call=0）。 / Institutional transfer proposal (propose_transfer, pallet=17 call=0).
  transfer,

  /// 安全基金转账提案（propose_safety_fund_transfer, pallet=17 call=1）。 / Safety fund transfer proposal (propose_safety_fund_transfer, pallet=17 call=1).
  safetyFund,

  /// 手续费划转提案（propose_sweep_to_main, pallet=17 call=2）。 / Transfer of handling fee proposal (propose_sweep_to_main, pallet=17 call=2).
  sweep,
}

/// 转账提案详情页：展示提案信息、投票进度、合格选民投票明细及投票操作。 / Transfer proposal details page: shows proposal information, voting progress, voting details of qualified voters and voting operations.
///
/// 通过 [kind] 区分三种转账类提案；不同 kind 读不同 storage、提交不同 extrinsic、 / Distinguish between three types of transfer proposals through [kind]; different kind read different storage, submit different extrinsic,
/// QR 签名显示不同文案。 / QR signature shows different copy.
class MultisigTransferDetailPage extends StatefulWidget {
  const MultisigTransferDetailPage({
    super.key,
    required this.institution,
    required this.proposalId,
    required this.proposalContext,
    this.resolveVoteContext,
    this.kind = MultisigTransferKind.transfer,
    this.readBlock,
    this.readService,
  });

  final InstitutionInfo institution;
  final BigInt proposalId;
  final MultisigTransferKind kind;

  /// 只读边界可注入测试；正式路径始终消费SDK与同块业务服务。 / Read-only boundaries can be injected for testing; the official path always consumes SDK and the same-block business services.
  final Future<CitizenBlockRef?> Function(Future<void> cancelled)? readBlock;
  final MultisigTransferService Function(CitizenBlockRef block)? readService;

  /// 统一的提案上下文。 / Unified proposal context.
  final ProposalContext proposalContext;
  final Future<ProposalContext> Function()? resolveVoteContext;

  /// 便捷访问。 / Convenient access.
  List<CitizenWalletStateAccount> get adminWallets =>
      proposalContext.adminWallets;

  @override
  State<MultisigTransferDetailPage> createState() =>
      _MultisigTransferDetailPageState();
}

class _MultisigTransferDetailPageState
    extends State<MultisigTransferDetailPage> {
  static const int _statusVoting = 0;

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
  bool _dependenciesReady = false;
  int _generation = 0;
  Future<void>? _loadFlight;
  final Completer<void> _closed = Completer<void>();
  bool _ticketsReady = false;
  bool _hasDetails = false;
  bool _isCurrent(int generation) => mounted && generation == _generation;

  bool _loading = true;
  String? _error;
  bool _submitting = false;

  // 提案状态 / Status of the proposal
  int? _status;

  // 提案详情（从链上读取）— 按 kind 使用对应字段，其余字段为 null。 / Proposal details (read from the chain) - use the corresponding field by kind, and the rest of the fields are null.
  TransferProposalInfo? _transferInfo;
  SafetyFundProposalInfo? _safetyFundInfo;
  SweepProposalInfo? _sweepInfo;
  bool _remarkExpanded = false;

  // ──── kind 相关常量 ──── / ──── kind related constant ────

  /// 本详情页绑定的提案类型标签（供本地详情快照区分 key）。 / The proposal type label bound on this detail page (for local detail snapshots to distinguish key).
  String get _proposalKind {
    switch (widget.kind) {
      case MultisigTransferKind.transfer:
        return 'transfer';
      case MultisigTransferKind.safetyFund:
        return 'safety_fund';
      case MultisigTransferKind.sweep:
        return 'sweep';
    }
  }

  /// 签名显示用的人类可读类型名。 / The human-readable type name used by the signature display.
  String get _kindLabel {
    switch (widget.kind) {
      case MultisigTransferKind.transfer:
        return '转账提案';
      case MultisigTransferKind.safetyFund:
        return '安全基金转账提案';
      case MultisigTransferKind.sweep:
        return '手续费划转提案';
    }
  }

  // 投票计数 / Vote count
  int _yesCount = 0;
  int _noCount = 0;
  int? _thresholdSnapshot;

  // 提案创建时冻结的合格选民与投票记录。 / Qualified voters and voting records frozen when the proposal was created.
  List<String> _admins = const [];
  // publicKey → true(赞成) / false(反对) / null(未投票) / publicKey → true (yes) / false (oppose) / null (not voted)
  Map<String, bool?> _adminVotes = {};
  List<EligibleVoterTicket> _voterTickets = const [];

  // 当前用户已导入且属于合格选民快照的投票钱包。 / The voting wallet that the current user has imported and belongs to the snapshot of qualified voters.
  List<CitizenWalletStateAccount> _votableWallets = const [];
  CitizenWalletStateAccount? _selectedVoteWallet;

  String? _voteNotice;
  bool _voteNoticeIsError = false;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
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
    ++_generation;
    _closed.complete();
    super.dispose();
  }

  Future<void> _load({bool showSpinner = true}) {
    final pending = _loadFlight;
    if (pending != null) return pending;
    final generation = ++_generation;
    late final Future<void> task;
    task = _readDetails(generation, showSpinner: showSpinner).whenComplete(() {
      if (identical(_loadFlight, task)) _loadFlight = null;
    });
    _loadFlight = task;
    return task;
  }

  Future<void> _readDetails(int generation, {required bool showSpinner}) async {
    if (!_isCurrent(generation)) return;
    setState(() => _ticketsReady = false);

    ProposalDetailSnapshot? localSnapshot;
    if (showSpinner) {
      localSnapshot = await _applyLocalSnapshot();
    }
    if (!_isCurrent(generation)) return;
    // 本地快照仅展示；本轮票据和投票记录核验成功前不开放投票。 / Local snapshots are only displayed; voting is not open before the verification of this round of tickets and voting records is successful.

    if (showSpinner && localSnapshot == null && !_hasDetails) {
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
      final block =
          await (widget.readBlock?.call(_closed.future) ??
              readProposalBlock(sdk, _closed.future));
      if (block == null || !_isCurrent(generation)) return;
      final reads =
          widget.readService?.call(block) ??
          MultisigTransferService(
            chain: sdk,
            getFinalizedHead: () async => block,
          );
      // 根据 kind 选择对应的详情查询方法。 / Select the corresponding detail query method according to kind.
      // 不同 kind 写在不同的 storage map： / Different kinds are written in different storage maps:
      //   transfer   → VotingEngine.ProposalData（带 multisig tag） / Transfer → VotingEngine.ProposalData (with multisig tag)
      //   safetyFund → Multisig.SafetyFundProposalActions
      //   sweep      → Multisig.SweepProposalActions
      final detailFuture = widget.resolveVoteContext == null
          ? switch (widget.kind) {
              MultisigTransferKind.transfer => reads.fetchProposalAction(
                widget.proposalId,
              ),
              MultisigTransferKind.safetyFund => reads.fetchSafetyFundAction(
                widget.proposalId,
              ),
              MultisigTransferKind.sweep => reads.fetchSweepAction(
                widget.proposalId,
              ),
            }
          : Future.value(switch (widget.kind) {
              MultisigTransferKind.transfer => _transferInfo,
              MultisigTransferKind.safetyFund => _safetyFundInfo,
              MultisigTransferKind.sweep => _sweepInfo,
            });

      // 并行加载提案快照、提案状态、投票计数、提案详情。 / Load the proposal snapshot, proposal status, vote count and proposal details in parallel.
      // 多签转账投票资格和进度必须以提案创建时的快照为准， / The qualification and progress of the multi-sign transfer voting must be subject to the snapshot at the time of proposal creation.
      // 机构路径不能使用当前 admins 或当前岗位任职，个人路径不能使用当前 / The institutional path cannot use the current admins or the current position, and the personal path cannot use the current
      // 管理员集合；否则任职或人员变化后旧提案会显示错误。 / Administrators gather; otherwise, the old proposal will show errors after the change of position or personnel.
      final results = await Future.wait([
        proposalReadStage(
          'proposal_snapshot',
          () => reads.fetchEligibleVoterTickets(
            widget.proposalId,
            widget.institution,
            includeRoleNames: true,
          ),
        ),
        proposalReadStage(
          'proposal_threshold',
          () => reads.fetchInternalThresholdSnapshot(widget.proposalId),
        ),
        proposalReadStage(
          'proposal_status',
          () => reads.fetchProposalStatus(widget.proposalId),
        ),
        proposalReadStage(
          'proposal_tally',
          () => reads.fetchVoteTally(widget.proposalId),
        ),
        proposalReadStage('proposal_details', () => detailFuture),
      ]);

      final voterTickets = results[0] as List<EligibleVoterTicket>;
      final admins = voterTickets
          .map((ticket) => ticket.voterAccountId)
          .whereType<String>()
          .toSet()
          .toList();
      final thresholdSnapshot = results[1] as int?;
      final status = results[2] as int?;
      final tally = results[3] as ({int yes, int no});
      final detail = results[4];
      // 选民投票记录批量读取，避免逐个产生 RPC。 / Voter voting records are read in bulk to avoid generating RPC one by one.
      final votes = await proposalReadStage(
        'proposal_votes',
        () => reads.fetchTicketVotesBatch(widget.proposalId, voterTickets),
      );

      // 筛选出至少仍有一张未投岗位票据的钱包。 / Screen out the wallet that still has at least one outstanding post ticket.
      final votable = <CitizenWalletStateAccount>[];
      for (final w in _voteWallets) {
        final accountId = _requireAccountId(w.accountId);
        final walletTickets = voterTickets.where(
          (ticket) => ticket.voterAccountId == accountId,
        );
        if (walletTickets.any((ticket) => votes[ticket.ticketKey] == null)) {
          votable.add(w);
        }
      }

      if (!_isCurrent(generation)) return;
      if (widget.resolveVoteContext == null) {
        try {
          await _detailStore.put(
            _snapshotFromChain(
              status: status,
              tally: tally,
              thresholdSnapshot: thresholdSnapshot,
              admins: admins,
              votes: votes,
              detail: detail,
            ),
          );
        } catch (e) {
          // 详情快照写入失败不能影响链上最新结果展示；仅留痕便于排查。 / The failure of writing detailed snapshots cannot affect the display of the latest results on the chain; only leave traces for easy troubleshooting.
          AppLog.d('[MultisigDetail] 详情快照写入失败: $e');
        }
      }
      if (!_isCurrent(generation)) return;
      setState(() {
        _admins = admins;
        _status = status;
        _yesCount = tally.yes;
        _noCount = tally.no;
        _thresholdSnapshot = thresholdSnapshot;
        _adminVotes = votes;
        _voterTickets = voterTickets;
        _votableWallets = votable;
        _selectedVoteWallet = votable.isNotEmpty ? votable.first : null;
        _transferInfo = null;
        _safetyFundInfo = null;
        _sweepInfo = null;
        switch (widget.kind) {
          case MultisigTransferKind.transfer:
            _transferInfo = detail as TransferProposalInfo?;
            break;
          case MultisigTransferKind.safetyFund:
            _safetyFundInfo = detail as SafetyFundProposalInfo?;
            break;
          case MultisigTransferKind.sweep:
            _sweepInfo = detail as SweepProposalInfo?;
            break;
        }
        _loading = false;
        _error = null;
        _ticketsReady = true;
        _hasDetails = true;
      });
    } on Object catch (error) {
      AppLog.proposalFailure(stage: 'proposal_display', error: error);
      if (!_isCurrent(generation)) return;
      if (widget.resolveVoteContext != null) rethrow;
      setState(() {
        _ticketsReady = false;
        _loading = false;
        if (!_hasDetails) _error = '多签提案链状态暂时不可用';
      });
    }
  }

  Future<ProposalDetailSnapshot?> _applyLocalSnapshot() async {
    try {
      final snapshot = await _detailStore.read(
        _proposalKind,
        widget.proposalId,
      );
      if (snapshot == null || !mounted) return snapshot;
      final admins = snapshot.admins;
      final votable = <CitizenWalletStateAccount>[];
      for (final w in _voteWallets) {
        final accountId = _requireAccountId(w.accountId);
        if (admins.contains(accountId) &&
            snapshot.adminVotes[accountId] == null) {
          votable.add(w);
        }
      }
      final detail = _detailFromSnapshot(snapshot);
      setState(() {
        _hasDetails = true;
        _admins = admins;
        _status = snapshot.status;
        _yesCount = snapshot.yesCount;
        _noCount = snapshot.noCount;
        _thresholdSnapshot = snapshot.threshold;
        _adminVotes = snapshot.adminVotes;
        if (widget.resolveVoteContext != null) {
          _voterTickets = snapshot.voterTickets;
        }
        _votableWallets = votable;
        _selectedVoteWallet = votable.isNotEmpty ? votable.first : null;
        _transferInfo = null;
        _safetyFundInfo = null;
        _sweepInfo = null;
        switch (widget.kind) {
          case MultisigTransferKind.transfer:
            _transferInfo = detail as TransferProposalInfo?;
            break;
          case MultisigTransferKind.safetyFund:
            _safetyFundInfo = detail as SafetyFundProposalInfo?;
            break;
          case MultisigTransferKind.sweep:
            _sweepInfo = detail as SweepProposalInfo?;
            break;
        }
        _loading = false;
        _error = null;
      });
      return snapshot;
    } catch (e) {
      AppLog.d('[MultisigDetail] 加载多签详情快照失败: $e');
      return null;
    }
  }

  ProposalDetailSnapshot _snapshotFromChain({
    required int? status,
    required ({int yes, int no}) tally,
    required int? thresholdSnapshot,
    required List<String> admins,
    required Map<String, bool?> votes,
    required Object? detail,
  }) {
    return ProposalDetailSnapshot(
      proposalId: widget.proposalId,
      proposalKind: _proposalKind,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: status,
      yesCount: tally.yes,
      noCount: tally.no,
      threshold: thresholdSnapshot,
      admins: admins.map(_requireAccountId).toList(growable: false),
      // 票据键包含CID和岗位码，不是钱包地址，必须按原键保存。 / The bill key contains CID and job code. It is not the wallet address and must be saved by pressing the original key.
      adminVotes: Map.of(votes),
      pendingPublicKeys: const [],
      detail: _detailToJson(detail),
    );
  }

  Map<String, Object?> _detailToJson(Object? detail) {
    if (detail is TransferProposalInfo) {
      return {
        'kind': 'transfer',
        'actor_cid_number': detail.actorCidNumber,
        'funding_account_id': citizenAccountIdFromBytes(
          detail.fundingAccountId,
        ),
        'beneficiary': detail.beneficiary,
        'amount_fen': detail.amountFen.toString(),
        'remark': detail.remark,
        'proposer': detail.proposer,
        'status': detail.status,
      };
    }
    if (detail is SafetyFundProposalInfo) {
      return {
        'kind': 'safety_fund',
        'actor_cid_number': detail.actorCidNumber,
        'institution_account_id': citizenAccountIdFromBytes(
          detail.institutionAccountId,
        ),
        'beneficiary': detail.beneficiary,
        'amount_fen': detail.amountFen.toString(),
        'remark': detail.remark,
        'proposer': detail.proposer,
        'status': detail.status,
      };
    }
    if (detail is SweepProposalInfo) {
      return {
        'kind': 'sweep',
        'actor_cid_number': detail.actorCidNumber,
        'institution_account_id': citizenAccountIdFromBytes(
          detail.institutionAccountId,
        ),
        'amount_fen': detail.amountFen.toString(),
        'proposer': detail.proposer,
        'status': detail.status,
      };
    }
    return const {};
  }

  Object? _detailFromSnapshot(ProposalDetailSnapshot snapshot) {
    final detail = snapshot.detail;
    final kind = detail['kind']?.toString();
    if (kind == 'transfer') {
      final amountFen = BigInt.tryParse(detail['amount_fen']?.toString() ?? '');
      final actorCidNumber = detail['actor_cid_number']?.toString();
      final fundingAccountId = detail['funding_account_id']?.toString();
      if (amountFen == null || fundingAccountId == null) return null;
      return TransferProposalInfo(
        proposalId: snapshot.proposalId,
        actorCidNumber: actorCidNumber,
        fundingAccountId: citizenAccountIdBytes(fundingAccountId),
        beneficiary: detail['beneficiary']?.toString() ?? '',
        amountFen: amountFen,
        remark: detail['remark']?.toString() ?? '',
        proposer: detail['proposer']?.toString() ?? '',
        status: snapshot.status,
      );
    }
    if (kind == 'safety_fund') {
      final amountFen = BigInt.tryParse(detail['amount_fen']?.toString() ?? '');
      final actorCidNumber = detail['actor_cid_number']?.toString();
      final institutionAccountId = detail['institution_account_id']?.toString();
      if (amountFen == null ||
          actorCidNumber == null ||
          institutionAccountId == null) {
        return null;
      }
      return SafetyFundProposalInfo(
        proposalId: snapshot.proposalId,
        actorCidNumber: actorCidNumber,
        institutionAccountId: citizenAccountIdBytes(institutionAccountId),
        beneficiary: detail['beneficiary']?.toString() ?? '',
        amountFen: amountFen,
        remark: detail['remark']?.toString() ?? '',
        proposer: detail['proposer']?.toString() ?? '',
        status: snapshot.status,
      );
    }
    if (kind == 'sweep') {
      final amountFen = BigInt.tryParse(detail['amount_fen']?.toString() ?? '');
      final actorCidNumber = detail['actor_cid_number']?.toString();
      final institutionAccountId = detail['institution_account_id']?.toString();
      final proposer = detail['proposer']?.toString();
      if (amountFen == null ||
          actorCidNumber == null ||
          institutionAccountId == null ||
          proposer == null ||
          proposer.isEmpty) {
        return null;
      }
      return SweepProposalInfo(
        proposalId: snapshot.proposalId,
        actorCidNumber: actorCidNumber,
        institutionAccountId: citizenAccountIdBytes(institutionAccountId),
        amountFen: amountFen,
        proposer: proposer,
        status: snapshot.status,
      );
    }
    return null;
  }

  // ──── CC58 编码工具 ──── / ──── CC58 coding tool ────

  String _truncateAddress(String address) {
    if (address.length <= 14) return address;
    return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
  }

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }

  // ──── 投票提交 ──── / ──── Vote and submit ────

  /// 当前用户是否是此机构的管理员（可能导入了多个管理员钱包）。 / Whether the current user is the administrator of this institution (multiple administrator wallets may have been imported).
  bool get _isCurrentUserAdmin => _proposalContext.isAdmin;

  /// 是否还有可投票的钱包（未投票的管理员钱包）。 / Whether there are any wallets that can be voted on (administrator wallets that have not voted).
  bool get _canVote {
    if (!_ticketsReady) return false;
    if (_selectedVoteWallet == null) return false;
    if (_status != _statusVoting) return false;
    return _votableWallets.isNotEmpty;
  }

  /// 所有管理员钱包都已投过票或正在投票中。 / All administrator wallets have voted or are in the process of voting.
  bool get _allVoted {
    if (!_ticketsReady) return false;
    if (_voteWallets.isEmpty) return false;
    for (final w in _voteWallets) {
      final accountId = _requireAccountId(w.accountId);
      final tickets = _voterTickets.where(
        (ticket) => ticket.voterAccountId == accountId,
      );
      if (tickets.any((ticket) => _adminVotes[ticket.ticketKey] == null)) {
        return false;
      }
    }
    return true;
  }

  Future<EligibleVoterTicket?> _selectTicket(
    List<EligibleVoterTicket> tickets,
  ) async {
    if (tickets.length == 1) return tickets.single;
    return showDialog<EligibleVoterTicket>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(Language.of(dialogContext).uiSelectThisVotingPosition),
        children: tickets
            .map(
              (ticket) => SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, ticket),
                child: Text(
                  ticket.voterRoleCode ??
                      Language.of(
                        dialogContext,
                      ).personalMultisigAdministrator,
                ),
              ),
            )
            .toList(growable: false),
      ),
    );
  }

  Future<void> _submitVote(bool approve) async {
    if (!_ticketsReady) return;
    final wallet = _selectedVoteWallet;
    if (wallet == null) return;

    if (_submitting) return;
    setState(() => _submitting = true);

    try {
      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot();
      final balanceBlockedReason =
          await MultisigTransferBalanceGuard.checkAdminWalletBalance(
            wallet: wallet,
            requiredFeeFen: fees.FLAT_FEE,
            edFen: fees.existentialDepositFen,
            actionLabel: '提交多签转账投票',
            chain: sdk,
          );
      if (balanceBlockedReason != null) {
        if (!mounted) {
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(balanceBlockedReason),
            backgroundColor: AppTheme.danger,
          ),
        );
        return;
      }
      if (!mounted) {
        return;
      }
      final signerPublicKeyBytes = citizenAccountIdBytes(wallet.accountId);
      final accountId = _requireAccountId(wallet.accountId);
      final availableTickets = _voterTickets
          .where(
            (ticket) =>
                ticket.voterAccountId == accountId &&
                _adminVotes[ticket.ticketKey] == null,
          )
          .toList(growable: false);
      if (availableTickets.isEmpty) {
        throw StateError('当前钱包没有未使用的投票票据');
      }
      final ticket = await _selectTicket(availableTickets);
      if (ticket == null) throw StateError('已取消选择投票岗位');
      if (!mounted) {
        return;
      }

      // 机构岗位快照选民和个人多签管理员都统一走 InternalVote::cast(20.0)。 / Institutional post snapshot voters and individual multi-signing administrators go to InternalVote::cast(20.0) uniformly.
      // 业务 kind 仅用于 QR 展示的文案与 storage 读取。 / Business kind is only used for QR display copywriting and storage reading.
      final result = await InternalVoteService(chain: sdk, transactions: sdk)
          .submit(
            proposalId: widget.proposalId,
            approve: approve,
            actorCidNumber: ticket.cidNumber,
            voterRoleCode: ticket.voterRoleCode,
            signerPublicKey: Uint8List.fromList(signerPublicKeyBytes),
            externalSigning: (pending) => showCitizenSdkQrResponse(
              context,
              request: pending.qrRequest,
              expiresAt: BigInt.from(
                pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
              ),
            ),
          );
      AppLog.d(
        '[MultisigTransferVote] submit 已入块 txHash=${result.txHash} nonce=${result.usedNonce} block=${result.blockHash}',
      );

      if (!mounted) {
        return;
      }
      setState(() {
        _adminVotes[ticket.ticketKey] = approve;
        _votableWallets = _votableWallets
            .where((w) {
              final accountId = _requireAccountId(w.accountId);
              return _voterTickets.any(
                (candidate) =>
                    candidate.voterAccountId == accountId &&
                    _adminVotes[candidate.ticketKey] == null,
              );
            })
            .toList(growable: false);
        _selectedVoteWallet = _votableWallets.isNotEmpty
            ? _votableWallets.first
            : null;
        _voteNotice = '链上已确认该合格选民投票。';
        _voteNoticeIsError = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiVotesConfirmedByRuntime(
              (_truncateAddress(result.txHash)).toString(),
            ),
          ),
          backgroundColor: AppTheme.primary,
        ),
      );

      if (widget.resolveVoteContext == null) {
        unawaited(_load(showSpinner: false));
      }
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
      if (mounted) setState(() => _submitting = false);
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
        await _load(showSpinner: false);
        if (!mounted) {
          return;
        }
        if (_error != null || !(_isCurrentUserAdmin && _canVote)) {
          throw StateError(_error ?? '提案已停止投票或当前钱包没有未使用的投票票据');
        }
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
                Language.of(context).uiConfirm((label).toString()),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Language.of(context).uiAreYouSureYou((label).toString()),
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
      await _submitVote(approve);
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
        _ticketsReady = false;
        await _readLocalDetail();
        if (mounted) setState(() => _preparingVote = false);
      }
    }
  }
  // ──── 构建 UI ──── / ──── Build UI ────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiDetails((_kindLabel).toString()),
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 17),
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
        foregroundColor: AppTheme.textPrimary,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? _buildError()
          : _buildContent(),
      bottomNavigationBar:
          !_loading &&
              _error == null &&
              _status == _statusVoting &&
              (widget.resolveVoteContext != null || _isCurrentUserAdmin)
          ? ProposalVoteActions(
              votableWallets: _votableWallets,
              selectedWallet: _selectedVoteWallet,
              submitting: _submitting || _preparingVote,
              canVote: widget.resolveVoteContext != null || _canVote,
              allVoted: _allVoted,
              onWalletChanged: (w) => setState(() => _selectedVoteWallet = w),
              onVote: _confirmVote,
            )
          : null,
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
          ProposalStatusBadge(status: _status, proposalId: widget.proposalId),
          if (_voteNotice != null) ...[
            SizedBox(height: AppLayout.scaledValue(12)),
            _buildVoteNotice(),
          ],
          SizedBox(height: AppLayout.scaledValue(16)),
          _buildProposalInfoCard(),
          SizedBox(height: AppLayout.scaledValue(16)),
          ProposalVoteProgress(
            yesCount: _yesCount,
            noCount: _noCount,
            threshold:
                _thresholdSnapshot ?? widget.institution.internalThreshold,
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          ProposalAdminVoteList(
            admins: _admins,
            voterTickets: _voterTickets,
            adminVotes: _adminVotes,
            pendingPublicKeys: const {},
            proposerCc58: _proposerCc58,
          ),
        ],
      ),
    );
  }

  Widget _buildVoteNotice() {
    final color = _voteNoticeIsError ? AppTheme.danger : AppTheme.info;
    return Container(
      padding: EdgeInsets.all(AppLayout.scaledValue(12)),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _voteNoticeIsError ? Icons.error_outline : Icons.info_outline,
            size: AppLayout.scaledValue(18),
            color: color,
          ),
          SizedBox(width: AppLayout.scaledValue(8)),
          Expanded(
            child: Text(
              _voteNotice!,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(13),
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ──── 提案信息卡片 ──── / ──── Proposal information card ────

  /// 提案创建者公钥。 / The creator of the proposal is public key.
  String? get _proposerCc58 {
    switch (widget.kind) {
      case MultisigTransferKind.transfer:
        return _transferInfo?.proposer;
      case MultisigTransferKind.safetyFund:
        return _safetyFundInfo?.proposer;
      case MultisigTransferKind.sweep:
        return _sweepInfo?.proposer;
    }
  }

  Widget _buildProposalInfoCard() {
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
            ..._buildInfoRowsByKind(),
          ],
        ),
      ),
    );
  }

  /// 按 kind 生成提案信息卡的内容行（含 Divider）。 / Generate the content line of the proposal information card (including Divider) by kind.
  List<Widget> _buildInfoRowsByKind() {
    switch (widget.kind) {
      case MultisigTransferKind.transfer:
        return _buildTransferRows();
      case MultisigTransferKind.safetyFund:
        return _buildSafetyFundRows();
      case MultisigTransferKind.sweep:
        return _buildSweepRows();
    }
  }

  /// 普通机构转账：机构简称 + 金额 + 收款地址 + 备注。 / Ordinary institutional transfer: abbreviation of the institution + amount + collection address + remarks.
  List<Widget> _buildTransferRows() {
    final info = _transferInfo;
    final rows = <Widget>[_buildInfoRow('机构简称', widget.institution.shortName)];
    if (info != null) {
      rows
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(_buildInfoRow('转账金额', '${formatFen(info.amountFen)} 元'))
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(
          _buildInfoRow(
            '收款地址',
            _truncateAddress(info.beneficiary),
            onCopy: () => _copyToClipboard(info.beneficiary),
          ),
        );
    }
    rows
      ..add(Divider(height: AppLayout.scaledValue(20)))
      ..add(_buildRemarkRow(info?.remark ?? ''));
    return rows;
  }

  /// 安全基金转账：金额 + 收款地址 + 备注（无机构维度，安全基金是全链级账户）。 / Safety fund transfer: amount + collection address + remarks (no institutional dimension, safety fund is a whole chain account).
  List<Widget> _buildSafetyFundRows() {
    final info = _safetyFundInfo;
    final rows = <Widget>[_buildInfoRow('付款账户', '安全基金账户')];
    if (info != null) {
      rows
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(_buildInfoRow('转账金额', '${formatFen(info.amountFen)} 元'))
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(
          _buildInfoRow(
            '收款地址',
            _truncateAddress(info.beneficiary),
            onCopy: () => _copyToClipboard(info.beneficiary),
          ),
        );
    }
    rows
      ..add(Divider(height: AppLayout.scaledValue(20)))
      ..add(_buildRemarkRow(info?.remark ?? ''));
    return rows;
  }

  /// 手续费划转：机构简称 + 划转金额 + 目标（机构主账户），无备注、无收款地址。 / Transfer of handling fee: abbreviation of the institution + transfer amount + target (main account of the institution), no note, no collection address.
  List<Widget> _buildSweepRows() {
    final info = _sweepInfo;
    final rows = <Widget>[_buildInfoRow('机构简称', widget.institution.shortName)];
    if (info != null) {
      rows
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(_buildInfoRow('划转金额', '${formatFen(info.amountFen)} 元'))
        ..add(Divider(height: AppLayout.scaledValue(20)))
        ..add(_buildInfoRow('划转路径', '手续费账户 → 机构主账户'));
    }
    return rows;
  }

  void _copyToClipboard(String value) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(Language.of(context).uiAddressCopied),
        duration: Duration(seconds: 1),
      ),
    );
  }

  Widget _buildRemarkRow(String remark) {
    if (remark.isEmpty) {
      return _buildInfoRow('备注', '无');
    }
    final isLong = remark.length > 30;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: AppLayout.scaledValue(80),
              child: Text(
                Language.of(context).uiNote,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            Expanded(
              child: Text(
                remark,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  color: AppTheme.textPrimary,
                ),
                maxLines: _remarkExpanded ? null : 1,
                overflow: _remarkExpanded ? null : TextOverflow.ellipsis,
              ),
            ),
            if (isLong)
              GestureDetector(
                onTap: () => setState(() => _remarkExpanded = !_remarkExpanded),
                child: Icon(
                  _remarkExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: AppLayout.scaledValue(20),
                  color: AppTheme.textTertiary,
                ),
              ),
          ],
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
}
