// 通用提案列表的多签业务适配。 / Multi-sign business adaptation of the general proposal list.

import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart';
import 'package:citizen_multisig/data.dart' show MultisigTransferCache;
import 'package:citizen_citizen/proposal.dart'
    show
        GovernanceProposalFeed,
        MultisigTransferProposalDetailKeys,
        ProposalContext,
        ProposalWithDetail,
        SafetyFundProposalInfo,
        SweepProposalInfo,
        TransferProposalInfo;
import 'package:citizen_multisig/detail.dart'
    show MultisigTransferDetailPage, MultisigTransferKind;

import 'package:citizen_multisig/service.dart' show MultisigTransferService;
import 'package:citizen_citizen/institution.dart' show InstitutionInfo;

// 向提案列表提供多签业务标题、摘要、详情导航及缓存操作。 / Provide multi-sign business title, summary, detailed navigation and cache operation to the proposal list.

/// 多签转账给外部列表页使用的只读适配器。 / Multi-sign transfer to the read-only adapter used by the external list page.
///
/// 外部页面只调用这里的标题、摘要、图标、跳转和缓存清理能力， / The external page only calls the title, summary, icon, jump and cache cleaning capabilities here.
/// 不直接判断多签转账模型，也不直接打开多签转账详情页。 / Do not directly judge the multi-sign transfer model, and do not directly open the multi-sign transfer details page.
class MultisigTransferProposalAdapter {
  MultisigTransferProposalAdapter._();

  static TransferProposalInfo? _transfer(ProposalWithDetail proposal) {
    final detail =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.transfer];
    return detail is TransferProposalInfo ? detail : null;
  }

  static SafetyFundProposalInfo? _safetyFund(ProposalWithDetail proposal) {
    final detail =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.safetyFund];
    return detail is SafetyFundProposalInfo ? detail : null;
  }

  static SweepProposalInfo? _sweep(ProposalWithDetail proposal) {
    final detail =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.sweep];
    return detail is SweepProposalInfo ? detail : null;
  }

  static bool matches(ProposalWithDetail proposal) {
    return _transfer(proposal) != null ||
        _safetyFund(proposal) != null ||
        _sweep(proposal) != null;
  }

  static String? title(ProposalWithDetail proposal, String proposalId) {
    if (_transfer(proposal) != null) {
      return '转账提案 $proposalId';
    }
    if (_safetyFund(proposal) != null) {
      return '安全基金转账 $proposalId';
    }
    if (_sweep(proposal) != null) {
      return '手续费划转 $proposalId';
    }
    return null;
  }

  static String? subtitle(ProposalWithDetail proposal, String status) {
    final transfer = _transfer(proposal);
    if (transfer != null) {
      return '${formatFen(transfer.amountFen)} 元 · $status';
    }
    final safetyFund = _safetyFund(proposal);
    if (safetyFund != null) {
      return '安全基金转账 ${formatFen(safetyFund.amountFen)} 元 · $status';
    }
    final sweep = _sweep(proposal);
    if (sweep != null) {
      return '手续费划转 ${formatFen(sweep.amountFen)} 元 · $status';
    }
    return null;
  }

  static String? listSummary(ProposalWithDetail proposal) {
    final transfer = _transfer(proposal);
    if (transfer != null) {
      return '转账 ${formatFen(transfer.amountFen)} 元';
    }
    final safetyFund = _safetyFund(proposal);
    if (safetyFund != null) {
      return '安全基金转账 ${formatFen(safetyFund.amountFen)} 元';
    }
    final sweep = _sweep(proposal);
    if (sweep != null) {
      return '手续费划转 ${formatFen(sweep.amountFen)} 元';
    }
    return null;
  }

  static IconData? icon(ProposalWithDetail proposal) {
    if (_transfer(proposal) != null) {
      return Icons.send_outlined;
    }
    if (_safetyFund(proposal) != null) {
      return Icons.health_and_safety_outlined;
    }
    if (_sweep(proposal) != null) {
      return Icons.account_balance_wallet_outlined;
    }
    return null;
  }

  static Future<bool> openDetail(
    BuildContext context, {
    required ProposalWithDetail proposal,
    required InstitutionInfo? institution,
    required ProposalContext proposalContext,
  }) async {
    if (institution == null) {
      return false;
    }

    final proposalId = proposal.meta.proposalId;
    final kind = _detailKind(proposal);
    if (kind == null) {
      return false;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultisigTransferDetailPage(
          institution: institution,
          proposalId: proposalId,
          proposalContext: proposalContext,
          kind: kind,
        ),
      ),
    );
    return true;
  }

  static Future<void> openLocalDetail(
    BuildContext context, {
    required BigInt proposalId,
    required String kind,
    required InstitutionInfo institution,
    required ProposalContext proposalContext,
    required Future<ProposalContext> Function() resolveVoteContext,
  }) async {
    final transferKind = switch (kind) {
      'transfer' => MultisigTransferKind.transfer,
      'safety_fund' => MultisigTransferKind.safetyFund,
      'sweep' => MultisigTransferKind.sweep,
      _ => null,
    };
    if (transferKind == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultisigTransferDetailPage(
          institution: institution,
          proposalId: proposalId,
          kind: transferKind,
          proposalContext: proposalContext,
          resolveVoteContext: resolveVoteContext,
        ),
      ),
    );
  }

  static void clearCache() {
    MultisigTransferCache.clear();
    MultisigTransferProposalFeed.clearCache();
  }

  static MultisigTransferKind? _detailKind(ProposalWithDetail proposal) {
    if (_transfer(proposal) != null) {
      return MultisigTransferKind.transfer;
    }
    if (_safetyFund(proposal) != null) {
      return MultisigTransferKind.safetyFund;
    }
    if (_sweep(proposal) != null) {
      return MultisigTransferKind.sweep;
    }
    return null;
  }
}

/// 多签转账模块导出的提案数据源适配器。 / The proposal data source adapter exported by the multi-sign transfer module.
class MultisigTransferProposalFeed implements GovernanceProposalFeed {
  MultisigTransferProposalFeed({required MultisigTransferService service})
    : _service = service;

  static const Duration _proposalCacheTtl = Duration(seconds: 20);

  // 批量读取与快照 统一提案查询:当前年全部提案的进程内共享缓存。公民-提案 / 机构详情 / / Batch reading and snapshot unified proposal query: share the cache in the process of all proposals in the current year. Citizen - Proposal / Institutional Details /
  // 个人多签同一刷新周期共用同一份,把"每页各自查链"降为"全应用取一次"。 / Individuals sign more than once for the same refresh cycle and share the same copy, and reduce the "check the chain for each page" to "take the whole application once".
  static _TimedValue<List<ProposalWithDetail>>? _yearProposalsCache;
  static Future<List<ProposalWithDetail>>? _yearProposalsInFlight;

  final MultisigTransferService _service;

  /// 批量读取与快照 统一提案查询入口:当前年全部提案,进程内共享缓存(TTL 20s)。 / Batch reading and snapshot unified proposal query entrance: all proposals in the current year, shared cache in the process (TTL 20s).
  /// 公民-提案 / 机构详情 / 个人多签同周期复用同一份,避免各页面重复查链。 / Citizen-Proposal / Institutional Details / Individualsign more than one and reuse the same copy in the same cycle to avoid duplicate links on each page.
  @override
  Future<List<ProposalWithDetail>> currentYearProposals({
    bool forceRefresh = false,
  }) {
    final cached = _yearProposalsCache;
    if (!forceRefresh && cached != null && cached.isFresh(_proposalCacheTtl)) {
      return Future.value(cached.value);
    }
    final inFlight = _yearProposalsInFlight;
    if (!forceRefresh && inFlight != null) return inFlight;

    final future = _service.fetchCurrentYearProposals().then((value) {
      final immutableValue = List<ProposalWithDetail>.unmodifiable(value);
      _yearProposalsCache = _TimedValue(immutableValue);
      return immutableValue;
    });
    _yearProposalsInFlight = future;
    return future.whenComplete(() {
      if (identical(_yearProposalsInFlight, future)) {
        _yearProposalsInFlight = null;
      }
    });
  }

  /// 机构页可见提案:从共享年缓存客户端过滤(本机构内部提案 ∪ 联合投票)。 / Proposals can be seen on the agency page: filtered from the shared year cache client (the internal proposal of the institution ∪ joint voting).
  @override
  Future<List<ProposalWithDetail>> fetchInstitutionVisibleProposals(
    InstitutionInfo institution, {
    bool forceRefresh = false,
  }) async {
    final all = await currentYearProposals(forceRefresh: forceRefresh);
    return _service.filterInstitutionVisible(all, institution);
  }

  @override
  Future<List<ProposalWithDetail>> bootstrapAt(
    CitizenBlockRef block, {
    void Function(BigInt)? onDetailFailure,
  }) => _service.fetchCurrentYearProposals(
    at: block,
    onDetailFailure: onDetailFailure,
  );

  @override
  Future<List<ProposalWithDetail>> proposalsAt(
    CitizenBlockRef block,
    List<BigInt> ids, {
    void Function(BigInt)? onDetailFailure,
  }) => _service.fetchProposalsAt(block, ids, onDetailFailure: onDetailFailure);

  /// 公民 tab「提案」统一流 id:默认公共机构码 + 当前钱包订阅机构 CID。 / Citizen tab "Proposal" unified stream id: default public institution code + current wallet subscription institution CID.
  Future<List<BigInt>> fetchCitizenProposalFeedIds({
    required Set<String> defaultCodes,
    required Set<String> subscribedInstitutionCidNumbers,
    bool forceRefresh = false,
  }) async {
    final all = await currentYearProposals(forceRefresh: forceRefresh);
    return _service.filterCitizenProposalFeedIds(
      all,
      defaultCodes: defaultCodes,
      subscribedInstitutionCidNumbers: subscribedInstitutionCidNumbers,
    );
  }

  /// 治理提案 id:从共享年缓存按机构码过滤,替代 3 次 `ProposalsByOrg` 查询。 / Governance proposal id: Filter by institution code from the shared year cache, replacing 3 `ProposalsByOrg` queries.
  Future<List<BigInt>> fetchGovernanceProposalIds(
    Set<String> codes, {
    bool forceRefresh = false,
  }) async {
    final all = await currentYearProposals(forceRefresh: forceRefresh);
    return _service.filterGovernanceIds(all, codes);
  }

  @override
  Future<List<ProposalWithDetail>> fetchProposalsByIds(List<BigInt> ids) {
    return _service.fetchProposalsByIds(ids);
  }

  static void clearCache() {
    _yearProposalsCache = null;
    _yearProposalsInFlight = null;
  }
}

class _TimedValue<T> {
  _TimedValue(this.value) : createdAt = DateTime.now();

  final T value;
  final DateTime createdAt;

  bool isFresh(Duration ttl) => DateTime.now().difference(createdAt) < ttl;
}
