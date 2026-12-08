// 管理提案列表、详情、发起、投票和本地存储。

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:citizen_chain/progress.dart';
import 'package:citizen_citizen/data.dart' show PalletRegistry;
import 'package:citizen_citizen/institution.dart'
    show
        Institution,
        InstitutionAccounts,
        InstitutionChainService,
        InstitutionCodeLabel,
        InstitutionIdentity,
        InstitutionInfo,
        InstitutionRepository,
        InstitutionRoleStorageCodec,
        OrgType,
        VotePlan,
        findInstitutionByCidNumber,
        formatProposalId,
        institutionAccountIdRows;
import 'package:citizen_citizen/institution.dart'
    as institution_models
    show InstitutionChangeInfo, InstitutionProposalInfo;
import 'package:citizen_citizen/legislation.dart'
    show LegislationVoteQueryService;
import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, InstitutionPayment;
import 'package:citizen_citizen/runtime.dart'
    show RuntimeUpgradeDetailPage, RuntimeUpgradePage, RuntimeUpgradeService;
import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_storage/user.dart'
    as wallet_store
    show Proposal, ProposalList, Summary;
import 'package:citizen_system/card.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/shimmer.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:isar_community/isar.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 定义多签转账、安全基金和费用归集提案的业务详情。 / Define the business details of multi-sign transfer, safety fund and expense collection proposal.

/// 多签转账模块写入 ProposalWithDetail.businessDetails 的键名。 / The multi-sign transfer module writes the key name of ProposalWithDetail.businessDetails.
class MultisigTransferProposalDetailKeys {
  MultisigTransferProposalDetailKeys._();

  static const transfer = 'multisig-transfer.transfer';
  static const safetyFund = 'multisig-transfer.safety-fund';
  static const sweep = 'multisig-transfer.sweep';
}

/// 多签转账提案链上数据。 / Multi-sign the data on the transfer proposal chain.
class TransferProposalInfo {
  const TransferProposalInfo({
    required this.proposalId,
    required this.actorCidNumber,
    required this.fundingAccountId,
    required this.beneficiary,
    required this.amountFen,
    required this.remark,
    required this.proposer,
    this.status,
  });

  final BigInt proposalId;
  final String? actorCidNumber;
  final Uint8List fundingAccountId;
  final String beneficiary; // CC58
  final BigInt amountFen;
  final String remark;
  final String proposer; // CC58

  /// 0表示投票中，1表示通过，2表示否决，null表示未知。 / 0=voting, 1=passed, 2=rejected, null=unknown
  final int? status;

  TransferProposalInfo copyWithStatus(int? newStatus) {
    return TransferProposalInfo(
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      fundingAccountId: fundingAccountId,
      beneficiary: beneficiary,
      amountFen: amountFen,
      remark: remark,
      proposer: proposer,
      status: newStatus,
    );
  }
}

/// 安全基金转账提案详情（从 SafetyFundProposalActions 存储解码）。 / Safety fund transfer proposal details (decoded from SafetyFundProposalActions storage).
class SafetyFundProposalInfo {
  const SafetyFundProposalInfo({
    required this.proposalId,
    required this.actorCidNumber,
    required this.institutionAccountId,
    required this.beneficiary,
    required this.amountFen,
    required this.remark,
    required this.proposer,
    this.status,
  });

  final BigInt proposalId;
  final String actorCidNumber;
  final Uint8List institutionAccountId;
  final String beneficiary; // CC58
  final BigInt amountFen;
  final String remark;
  final String proposer; // CC58
  final int? status;
}

/// 手续费划转提案详情（从 SweepProposalActions 存储解码）。 / Transfer the details of the proposal to the handling fee (store and decode from SweepProposalActions).
class SweepProposalInfo {
  const SweepProposalInfo({
    required this.proposalId,
    required this.actorCidNumber,
    required this.institutionAccountId,
    required this.amountFen,
    required this.proposer,
    this.status,
  });

  final BigInt proposalId;
  final String actorCidNumber;
  final Uint8List institutionAccountId;
  final BigInt amountFen;
  final String proposer; // CC58
  final int? status;
}

/// 治理页面对提案读取的公开边界。
abstract interface class GovernanceProposalFeed {
  Future<List<ProposalWithDetail>> currentYearProposals({
    bool forceRefresh = false,
  });
  Future<List<ProposalWithDetail>> fetchInstitutionVisibleProposals(
    InstitutionInfo institution, {
    bool forceRefresh = false,
  });
  Future<List<ProposalWithDetail>> bootstrapAt(
    CitizenBlockRef block, {
    void Function(BigInt)? onDetailFailure,
  });
  Future<List<ProposalWithDetail>> proposalsAt(
    CitizenBlockRef block,
    List<BigInt> ids, {
    void Function(BigInt)? onDetailFailure,
  });
  Future<List<ProposalWithDetail>> fetchProposalsByIds(List<BigInt> ids);
}

// 定义提案主键与展示号、元数据、冻结票据和业务详情。 / Define the proposal primary key and display number, metadata, frozen bills and business details.

/// 提案展示号（双层 ID 设计）。 / Proposal display number (double-layer ID design).
///
/// 链上 `ProposalDisplayId[u128] = ProposalDisplayMeta { year: u32, seq_in_year: u64 }` / On the chain `ProposalDisplayId[u128] = ProposalDisplayMeta { year: u32, seq_in_year: u64 }`
/// 反查表的客户端镜像。主键 `proposal_id` 全局单调与展示号解耦,渲染层基于 / The client mirror image of the reverse check table. The primary key `proposal_id` is decoupled from the display number, and the rendering layer is based on
/// 本结构拼接 "2026000123" 类格式。 / This structure is spliced into the "2026000123" format.
class ProposalDisplayMeta {
  const ProposalDisplayMeta({required this.year, required this.seqInYear});

  /// 创建年份(UTC 公历)。 / Year of creation (UTC Gregorian calendar).
  final int year;

  /// 年内序号(每年从 0 重置)。对应链上 u64，客户端以 BigInt 保留完整范围。 / In-year serial number (reset from 0 every year). Corresponding to u64 on the chain, the client retains the complete range with BigInt.
  final BigInt seqInYear;
}

/// 提案链上元数据（从 VotingEngine::Proposals Storage 解码）。 / Proposal chain metadata (decoded from VotingEngine::Proposals Storage).
class ProposalMeta {
  const ProposalMeta({
    required this.proposalId,
    required this.kind,
    required this.stage,
    required this.status,
    this.internalCode,
    this.actorCidNumber,
    this.executionAccountId,
    this.subjectCidNumbers = const [],
    this.displayMeta,
  });

  final BigInt proposalId;
  final int kind; // 0表示内部投票，1表示联合投票。 / 0=internal, 1=joint
  final int stage; // 0表示内部投票，1表示联合投票，2表示公民投票。 / 0=internal, 1=joint, 2=citizen
  final int status; // 0表示投票中，1表示通过，2表示否决。 / 0=voting, 1=passed, 2=rejected
  final String? internalCode;

  /// 链上 Proposal.actor_cid_number，发起机构身份唯一真源。 / Proposal.actor_cid_number on the chain, the only true source of the identity of the sponsoring institution.
  final String? actorCidNumber;

  /// 链上 Proposal.execution_account_id，仅表示具体资产账户或个人多签执行账户。 / Proposal.execution_account_id on the chain only indicates a specific asset account or an individual multiple execution account.
  final Uint8List? executionAccountId;

  /// 链上 Proposal.subject_cid_numbers，仅表示受影响机构，不替代发起机构 CID。 / Proposal.subject_cid_numbers on the chain only indicates the affected institution and does not replace the initiator CID.
  final List<String> subjectCidNumbers;

  /// 展示号(双层 ID:主键 `proposal_id` 单调,展示号年份+序号通过 `ProposalDisplayId` 反查)。 / Display number (double-layer ID: primary key `proposal_id` monotone, display number year + serial number through `ProposalDisplayId` reverse check).
  /// 列表页 batch fetch 后填充;详情页解码 ProposalMeta 时同步查询。 / Fill in after batch fetch on the list page; query synchronously when decoding ProposalMeta on the details page.
  final ProposalDisplayMeta? displayMeta;
}

/// 提案创建时冻结的一张投票票据。个人多签没有 CID/岗位码；机构票据三项齐全。 / A ballot frozen when the proposal was created. There is no CID/post code for individuals to sign more; three institutional bills are complete.
class EligibleVoterTicket {
  const EligibleVoterTicket({
    required this.voterAccountId,
    this.cidNumber,
    this.voterRoleCode,
    this.voterRoleName,
    this.personCid,
  });

  final String? voterAccountId;
  final String? personCid;
  final String? cidNumber;
  final String? voterRoleCode;

  /// 仅用于详情展示的岗位名称，不参与冻结资格、票据标识或签名。 / The job title is only used for detailed display, and does not participate in the freezing of qualifications, ticket identification or signatures.
  final String? voterRoleName;

  bool get isInstitution => cidNumber != null && voterRoleCode != null;

  String get ticketKey => isInstitution
      ? '${cidNumber!}:${voterRoleCode!}:${personCid ?? (throw StateError('机构票据缺少人员CID'))}'
      : 'personal:$voterAccountId';
}

/// Runtime upgrade 提案链上数据。 / Runtime upgrade proposes data on the chain.
class RuntimeUpgradeProposalInfo {
  const RuntimeUpgradeProposalInfo({
    required this.proposalId,
    required this.actorCidNumber,
    required this.proposer,
    required this.reason,
    required this.codeHashHex,
    required this.expectedPowParamsHashHex,
    required this.paramsVersion,
    required this.algorithmVersion,
    required this.targetBlockTimeMs,
    required this.adjustmentInterval,
    required this.maxAdjustUpFactor,
    required this.maxAdjustDownDivisor,
  });

  final BigInt proposalId;
  final String actorCidNumber;
  final String
  proposer; // CC58 (cc58Format 走 citizenCc58Prefix 单源) / CC58 (cc58Format go citizenCc58Prefix single source)
  final String reason; // 已完成UTF-8解码。 / UTF-8 decoded
  final String codeHashHex; // 以十六进制表示的32字节哈希。 / 32-byte hash as hex
  final String expectedPowParamsHashHex;
  final int paramsVersion;
  final int algorithmVersion;
  final int targetBlockTimeMs;
  final int adjustmentInterval;
  final int maxAdjustUpFactor;
  final int maxAdjustDownDivisor;
}

/// 提案 + 业务详情（用于全局提案列表与机构投票事件展示）。 / Proposal + business details (used for global proposal list and institutional voting event display).
class ProposalWithDetail {
  const ProposalWithDetail({
    required this.meta,
    this.runtimeUpgradeDetail,
    this.businessDetails = const {},
    this.resolutionIssuanceSummary,
    this.resolutionDestroySummary,
  });

  final ProposalMeta meta;

  /// 协议升级提案详情（非升级提案为 null）。 / Details of the agreement upgrade proposal (non-escalation proposal is null).
  final RuntimeUpgradeProposalInfo? runtimeUpgradeDetail;

  /// 业务模块详情集合。proposal/shared 只按字符串键保存不透明对象， / Collection of business module details. Proposal/shared Only press the string key to save the opaque object,
  /// 具体键名、模型和页面跳转由所属业务模块自己定义。 / The specific key name, model and page jump are defined by the business module to which it belongs.
  final Map<String, Object?> businessDetails;

  /// 决议发行提案摘要（仅列表展示用）。 / Summary of the resolution issue proposal (only for list display).
  final String? resolutionIssuanceSummary;

  /// 决议销毁提案摘要（仅列表展示用）。 / Resolution to destroy the summary of the proposal (only for list display).
  final String? resolutionDestroySummary;
}

// 机构入口读取本机激活记录和钱包目录，实际提案操作沿用各业务原流程。

/// 本机已激活且仍持有的钱包可进入机构提案操作。
class ProposalContext {
  const ProposalContext({
    this.institution,
    this.adminWallets = const [],
    this.role = ProposalRole.viewer,
  });
  final InstitutionInfo? institution;
  final List<CitizenWalletStateAccount> adminWallets;
  final ProposalRole role;
  bool get hasInstitutionContext => institution != null;
  bool get isAdmin => role == ProposalRole.admin;
  bool get isCitizen => role == ProposalRole.citizen || isAdmin;
  bool get hasAdminWallets => adminWallets.isNotEmpty;
}

enum ProposalRole { admin, citizen, viewer }

/// 只解析本机持久激活记录，不为入口状态请求链上任职。
class ProposalContextResolver {
  ProposalContextResolver({
    CitizenSdk? wallet,
    required InstitutionChainService institutionService,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
  }) : _institutionService = institutionService,
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置钱包目录'));
  final InstitutionChainService _institutionService;
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  Future<ProposalContext> resolve({
    String? actorCidNumber,
    List<int>? executionAccountId,
    String? internalCode,
    InstitutionInfo? knownInstitution,
  }) async {
    final cid = actorCidNumber;
    if (cid == null || cid.isEmpty || cid != cid.trim()) {
      return const ProposalContext();
    }
    final institution = knownInstitution?.cidNumber == cid
        ? knownInstitution
        : findInstitutionByCidNumber(cid);
    if (institution == null) return const ProposalContext();
    final wallet = await _getWalletState().result;
    if (wallet.accounts.isEmpty) {
      return ProposalContext(institution: institution);
    }
    final identity = InstitutionIdentity.fromInstitution(institution);
    final activated = await _institutionService.activatedAccounts(
      identity,
      wallet.accounts.map((account) => account.accountId),
    );
    final current = await _getWalletState().result;
    if (current.revision != wallet.revision) {
      throw StateError('激活状态读取期间钱包目录已变化');
    }
    final matches = wallet.accounts
        .where((account) => activated.contains(account.accountId))
        .toList(growable: false);
    return ProposalContext(
      institution: institution,
      adminWallets: matches,
      role: matches.isEmpty ? ProposalRole.viewer : ProposalRole.admin,
    );
  }

  Future<List<ProposalContext>> resolveBatch(
    List<String?> actorCidNumbers, {
    List<List<int>?>? executionAccountIds,
    List<String?>? internalCodeList,
    Map<String, InstitutionInfo> knownInstitutionsByCidNumber = const {},
  }) async => [
    for (var i = 0; i < actorCidNumbers.length; i++)
      await resolve(
        actorCidNumber: actorCidNumbers[i],
        knownInstitution: knownInstitutionsByCidNumber[actorCidNumbers[i]],
      ),
  ];
}

/// 统一投票状态检查器。 / Unified voting status checker.
///
/// 根据提案类型（kind）和阶段（stage）自动选择正确的链上存储查询， / Automatically select the correct on-chain storage query according to the kind and stage of the proposal,
/// 避免不同入口查错存储导致的状态不一致。 / Avoid the state inconsistency caused by different entrances checking and storing errors.
class VoteChecker {
  VoteChecker({
    required InternalVoteQueryService internalVoteService,
    required RuntimeUpgradeService runtimeService,
    required ProposalQueryService proposalQueryService,
  }) : _internalVoteService = internalVoteService,
       _runtimeService = runtimeService,
       _proposalQueryService = proposalQueryService;

  final InternalVoteQueryService _internalVoteService;
  final RuntimeUpgradeService _runtimeService;
  final ProposalQueryService _proposalQueryService;

  /// 跨提案批量计算"哪些提案存在本机未投票的管理员钱包"。 / Cross-proposal batch calculation of "which proposals exist in the administrator wallet that has not been voted on this machine".
  ///
  /// (批量读取与快照):列表页原来按提案逐个查投票(P 个提案 = P 次往返); / (Batch reading and snapshot): The list page originally checked and voted one by one according to the proposal (P proposals = P round trips);
  /// 这里把同类提案(内部/联合)的投票 key 各自一次性拼齐批量读取,P 次往返 / Here, the voting keys of similar proposals (internal/joint) are read in batches at one time, P round trips.
  /// 降为最多 2 次。只统计 status==0(投票中)且本机有管理员钱包的提案。 / Down to a maximum of 2 times. Only count the proposal of status==0 (in voting) and the administrator's wallet on the machine.
  Future<Set<BigInt>> proposalsNeedingVote(
    List<VoteCheckTarget> targets,
  ) async {
    final active = targets.where(
      (t) => t.status == 0 && t.adminWallets.isNotEmpty,
    );

    final internalByPid = <BigInt, List<EligibleVoterTicket>>{};
    final jointByPid =
        <
          BigInt,
          ({
            String actorCidNumber,
            String voterRoleCode,
            List<String> personCids,
          })
        >{};
    for (final t in active) {
      final accountIds = t.adminWallets.map((w) => w.accountId).toList();
      if (t.kind == 0 && t.institution != null) {
        final localAccountIds = accountIds.map(_requireAccountId).toSet();
        final tickets = await _proposalQueryService.fetchEligibleVoterTickets(
          t.proposalId,
          t.institution!,
        );
        internalByPid[t.proposalId] = tickets
            .where((ticket) => localAccountIds.contains(ticket.voterAccountId))
            .toList(growable: false);
      } else if (t.kind == 1 && t.institution != null) {
        final tickets = await _proposalQueryService.fetchEligibleVoterTickets(
          t.proposalId,
          t.institution!,
        );
        jointByPid[t.proposalId] = (
          actorCidNumber: t.institution!.cidNumber,
          voterRoleCode: t.institution!.orgType == OrgType.prb
              ? 'DIRECTOR'
              : 'COMMITTEE_MEMBER',
          personCids: tickets
              .where((ticket) => accountIds.contains(ticket.voterAccountId))
              .map((ticket) => ticket.personCid!)
              .toList(growable: false),
        );
      }
    }

    final needs = <BigInt>{};
    if (internalByPid.isNotEmpty) {
      final votes = await _internalVoteService.fetchTicketVotesForProposals(
        internalByPid,
      );
      internalByPid.forEach((pid, tickets) {
        final m = votes[pid] ?? const <String, bool?>{};
        if (tickets.any((ticket) => m[ticket.ticketKey] == null)) {
          needs.add(pid);
        }
      });
    }
    if (jointByPid.isNotEmpty) {
      final votes = await _runtimeService.fetchJointTicketVotesForProposals(
        jointByPid,
      );
      jointByPid.forEach((pid, v) {
        final m = votes[pid] ?? const <String, bool?>{};
        if (v.personCids.any((personCid) => m[personCid] == null)) {
          needs.add(pid);
        }
      });
    }
    return needs;
  }

  static String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }
}

/// [VoteChecker.proposalsNeedingVote] 的输入项:一个提案的投票判定所需上下文。 / Input item of [VoteChecker.proposalsNeedingVote]: the context required for the voting judgment of a proposal.
class VoteCheckTarget {
  const VoteCheckTarget({
    required this.proposalId,
    required this.kind,
    required this.status,
    required this.adminWallets,
    this.institution,
  });

  final BigInt proposalId;
  final int kind;
  final int status;
  final List<CitizenWalletStateAccount> adminWallets;
  final InstitutionInfo? institution;
}

// 按机构主体及制度身份计算允许发起的提案能力。 / Calculate the ability of proposals allowed to be initiated according to the identity of the institution and the system.

/// 一种可发起的提案。 / A proposal that can be launched.
enum ProposalKind {
  transfer, // 转账(资金,proposal/transaction → MultisigTransferPage) / Transfer (funds, proposal/transaction → MultisigTransferPage)
  feeTransfer, // 手续费划转/归集到主账户(资金,proposal/transaction → SweepToMainPage) / Handling fee transfer/collection to main account (funds, proposal/transaction → SweepToMainPage)
  safetyFundTransfer, // 安全基金转账(资金,仅国家储委会) / Safety fund transfer (funds, only the National Reserve Committee)
  adminsChange, // 跨业务动作标识，实际实现由所属业务包提供。 / Cross-business action identification, the actual implementation is provided by the affiliated business package.
  resolutionIssuance, // 决议发行(占位) / Release of resolutions (occupy)
  resolutionDestroy, // 决议销毁(占位) / Resolution destruction (occupation)
  runtimeUpgrade, // 协议升级(类B,proposal/runtime-upgrade) / Protocol upgrade (Class B, proposal/runtime-upgrade)
  grandpaKey, // 验证密钥(占位) / Verify the key (placed one)
  legislation, // 发起立法/修法/废法(类B,proposal/legislation-yuan) / Initiate legislation/amprove the law/repeal the law (Class B, proposal/legislation-yuan)
  election, // 发起选举(占位) / Initiate the election (occupy)
}

/// 发起提案的主体类型。它不是机构码的替代品,而是对机构码+账户身份的解析结果。 / The main type of the proposal. It is not a substitute for the institutional code, but the analysis result of the institutional code + account identity.
enum ProposalSubjectType {
  fixedGovernanceInstitution,
  publicInstitution,
  privateInstitution,
  unincorporatedInstitution,
}

/// 发起提案主体。 / The main body of the proposal.
class ProposalSubject {
  const ProposalSubject({
    required this.subjectType,
    required this.orgCode,
    required this.entityPallet,
    this.cidNumber,
  });

  factory ProposalSubject.fromInstitution({
    required InstitutionInfo institution,
    required String orgCode,
  }) {
    final code = orgCode.toUpperCase();

    if (InstitutionCodeLabel.isFixedGovernance(code)) {
      return ProposalSubject(
        subjectType: ProposalSubjectType.fixedGovernanceInstitution,
        orgCode: code,
        entityPallet: 'PublicEntity',
        cidNumber: institution.cidNumber,
      );
    }
    if (InstitutionCodeLabel.isPublicEntityCode(code)) {
      return ProposalSubject(
        subjectType: ProposalSubjectType.publicInstitution,
        orgCode: code,
        entityPallet: 'PublicEntity',
        cidNumber: institution.cidNumber,
      );
    }
    if (InstitutionCodeLabel.isPrivateEntityCode(code)) {
      return ProposalSubject(
        subjectType: ProposalSubjectType.privateInstitution,
        orgCode: code,
        entityPallet: 'PrivateEntity',
        cidNumber: institution.cidNumber,
      );
    }
    if (InstitutionCodeLabel.isUnincorporated(code)) {
      return ProposalSubject(
        subjectType: ProposalSubjectType.unincorporatedInstitution,
        orgCode: code,
        // 非法人机构码本身不能决定 public/private 管理员模块。 / The unincorporated agency code itself cannot determine the public/private administrator module.
        entityPallet: 'Unresolved',
        cidNumber: institution.cidNumber,
      );
    }
    return ProposalSubject(
      subjectType: ProposalSubjectType.publicInstitution,
      orgCode: code,
      entityPallet: 'PublicEntity',
      cidNumber: institution.cidNumber,
    );
  }

  final ProposalSubjectType subjectType;
  final String orgCode;
  final String entityPallet;

  /// 机构主体唯一主键。 / The only primary key of the main body of the institution.
  final String? cidNumber;

  bool get isFixedGovernance =>
      subjectType == ProposalSubjectType.fixedGovernanceInstitution;
  bool get isUnincorporated =>
      subjectType == ProposalSubjectType.unincorporatedInstitution;
  bool get hasResolvedEntityPallet => entityPallet != 'Unresolved';
}

class ProposalCapability {
  const ProposalCapability({
    required this.kind,
    required this.enabled,
    required this.pallet,
    required this.call,
    required this.voteEngine,
    required this.allows,
  });

  final ProposalKind kind;
  final bool enabled;
  final String pallet;
  final String call;
  final String voteEngine;
  final bool Function(ProposalSubject subject) allows;
}

class ProposalCapabilityRegistry {
  const ProposalCapabilityRegistry._();

  static const Set<String> _jointGovernanceCodes = {'NRC', 'PRC'};
  static const Set<String> _destroyGovernanceCodes = {'NRC', 'PRC', 'PRB'};
  static const Set<String> _sweepCodes = {'NRC', 'PRB'};
  static const Set<String> _legislationProposerCodes = {
    'NRP',
    'NED',
    'PRP',
    'CLEG',
    'CSLF',
    'CEDU',
  };

  static final List<ProposalCapability> _capabilities = [
    ProposalCapability(
      kind: ProposalKind.transfer,
      enabled: true,
      pallet: 'Multisig',
      call: 'propose_transfer',
      voteEngine: 'InternalVote',
      allows: (subject) => true,
    ),
    ProposalCapability(
      kind: ProposalKind.feeTransfer,
      enabled: true,
      pallet: 'Multisig',
      call: 'propose_sweep_to_main',
      voteEngine: 'InternalVote',
      allows: (subject) => _sweepCodes.contains(subject.orgCode),
    ),

    ProposalCapability(
      kind: ProposalKind.safetyFundTransfer,
      enabled: true,
      pallet: 'Multisig',
      call: 'propose_safety_fund_transfer',
      voteEngine: 'InternalVote',
      allows: (subject) => subject.orgCode == 'NRC',
    ),
    ProposalCapability(
      kind: ProposalKind.resolutionIssuance,
      enabled: true,
      pallet: 'ResolutionIssue',
      call: 'propose_issuance',
      voteEngine: 'JointVote',
      allows: (subject) => _jointGovernanceCodes.contains(subject.orgCode),
    ),
    ProposalCapability(
      kind: ProposalKind.resolutionDestroy,
      enabled: true,
      pallet: 'Destroy',
      call: 'propose_destroy',
      voteEngine: 'InternalVote',
      allows: (subject) => _destroyGovernanceCodes.contains(subject.orgCode),
    ),
    ProposalCapability(
      kind: ProposalKind.runtimeUpgrade,
      enabled: true,
      pallet: 'Upgrade',
      call: 'propose_runtime_upgrade',
      voteEngine: 'JointVote',
      allows: (subject) => _jointGovernanceCodes.contains(subject.orgCode),
    ),
    ProposalCapability(
      kind: ProposalKind.grandpaKey,
      enabled: true,
      pallet: 'GrandpaKey',
      call:
          'schedule_grandpa_key_rotation/propose_emergency_grandpa_key_recovery',
      voteEngine: 'Normal=None;Emergency=InternalVote',
      allows: (subject) => _jointGovernanceCodes.contains(subject.orgCode),
    ),
    ProposalCapability(
      kind: ProposalKind.legislation,
      enabled: true,
      pallet: 'Legislation',
      call: 'propose_enact_law/propose_amend_law/propose_repeal_law',
      voteEngine: 'LegislationVote',
      allows: (subject) => _legislationProposerCodes.contains(subject.orgCode),
    ),
    ProposalCapability(
      kind: ProposalKind.election,
      enabled: false,
      pallet: '具体公权选举业务模块尚未接入',
      call: '未开放',
      voteEngine: 'ElectionVote',
      allows: (_) => false,
    ),
  ];

  /// 返回主体当前可展示的提案能力。禁用能力不展示,避免产生假入口。 / Return to the proposal ability that the subject can currently display. The disabled ability is not displayed to avoid fake entrance.
  static List<ProposalCapability> capabilitiesForSubject(
    ProposalSubject subject,
  ) {
    return _capabilities
        .where((capability) => capability.enabled && capability.allows(subject))
        .toList(growable: false);
  }
}

// 展示多签账户管理提案详情、计票和当前可用投票动作。 / Display the details of the multi-sign account management proposal, vote counting and current available voting actions.

/// 机构管理提案详情页：展示关闭、岗位任职、账户新增及政策内容和原投票进度。 / Details page of the institutional management proposal: show the closure, position, new account addition and policy content and the original voting progress.
class MultisigProposalDetailPage extends StatefulWidget {
  const MultisigProposalDetailPage({
    super.key,
    required this.institution,
    required this.proposalId,
    required this.proposalContext,
    this.resolveVoteContext,
  });

  final InstitutionInfo institution;
  final BigInt proposalId;
  final ProposalContext proposalContext;
  final Future<ProposalContext> Function()? resolveVoteContext;

  List<CitizenWalletStateAccount> get adminWallets =>
      proposalContext.adminWallets;

  @override
  State<MultisigProposalDetailPage> createState() =>
      _MultisigProposalDetailPageState();
}

class _MultisigProposalDetailPageState
    extends State<MultisigProposalDetailPage> {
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
  final InstitutionChainService _manageService = InstitutionChainService();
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

  int? _status;

  // 冻结业务详情只供审阅；实际投票仍重读原票据和当前身份绑定。 / The details of the frozen business are only for review; the actual vote still re-reads the original bill and the current identity binding.
  institution_models.InstitutionProposalInfo? _institutionInfo;

  // 投票计数 / Vote count
  int _yesCount = 0;
  int _noCount = 0;
  int _threshold = 0;

  // 提案创建时冻结的合格选民与投票记录；机构路径来自岗位快照。 / Qualified voters and voting records frozen when the proposal was created; the institutional path comes from the post snapshot.
  List<String> _admins = const [];
  Map<String, bool?> _adminVotes = {};
  List<EligibleVoterTicket> _voterTickets = const [];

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

  Future<void> _load({bool showSpinner = true, bool verifyDetails = false}) {
    final pending = _loadFlight;
    if (pending != null) {
      // 投票前的正文重验不能合并进只读缓存加载，须等它结束后另读最终块。 / The text re-check before voting cannot be merged into the read-only cache loading, and the final block must be read separately after it is finished.
      return verifyDetails
          ? pending.then(
              (_) => mounted
                  ? _load(showSpinner: showSpinner, verifyDetails: true)
                  : Future<void>.value(),
            )
          : pending;
    }
    final generation = ++_generation;
    late final Future<void> task;
    task =
        _readDetails(
          generation,
          showSpinner: showSpinner,
          verifyDetails: verifyDetails,
        ).whenComplete(() {
          if (identical(_loadFlight, task)) _loadFlight = null;
        });
    _loadFlight = task;
    return task;
  }

  Future<void> _readDetails(
    int generation, {
    required bool showSpinner,
    required bool verifyDetails,
  }) async {
    if (!_isCurrent(generation)) return;
    setState(() => _ticketsReady = false);

    AppLog.d('[VoteDetail._load] 开始 proposalId=${widget.proposalId}');
    ProposalDetailSnapshot? localSnapshot;
    if (showSpinner) {
      localSnapshot = await _applyLocalSnapshot();
    }
    if (!_isCurrent(generation)) return;
    // 岗位票据包含 CID + 岗位码，旧的账户级本地详情快照不能作为投票资格真源； / The post ticket contains CID + job code, and the old account-level local details snapshot cannot be used as the real source of voting qualification;
    // 即使缓存新鲜也继续读取链上 VotePlan/VoterSnapshot。 / Even if the cache is fresh, it continues to read the VotePlan/VoterSnapshot on the chain.

    if (showSpinner && localSnapshot == null && !_hasDetails) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else if (mounted) {
      setState(() => _error = null);
    }

    try {
      if (!mounted) {
        return;
      }
      final sdk = context.read<CitizenSdk>();
      final block = await readProposalBlock(sdk, _closed.future);
      if (block == null || !_isCurrent(generation)) return;
      final reads = ProposalQueryService(chain: sdk, block: block);
      // step1:并行加载合格选民快照、提案状态、投票计数、阈值快照。 / Step1: Load qualified voter snapshots, proposal status, vote count and threshold snapshots in parallel.
      // 机构资格只来自岗位有效选民快照，个人资格来自管理员快照；缺失或损坏 / Institutional qualifications only come from the snapshot of valid voters in the position, and personal qualifications come from administrator snapshots; missing or damaged
      // 必须失败，禁止回落到当前 admins。 / It must fail, and it is forbidden to go back to the current admins.
      AppLog.d(
        '[VoteDetail._load] step1: 并行 fetchSnapshot/Status/Tally/Threshold...',
      );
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
          'proposal_status',
          () => reads.fetchProposalStatus(widget.proposalId),
        ),
        proposalReadStage(
          'proposal_tally',
          () => reads.fetchVoteTally(widget.proposalId),
        ),
        proposalReadStage(
          'proposal_threshold',
          () => reads.fetchInternalThresholdSnapshot(widget.proposalId),
        ),
      ]);

      final voterTickets = results[0] as List<EligibleVoterTicket>;
      final admins = voterTickets
          .map((ticket) => ticket.voterAccountId)
          .whereType<String>()
          .toSet()
          .toList();
      final status = results[1] as int?;
      final tally = results[2] as ({int yes, int no});
      final thresholdSnapshot = results[3] as int?;
      final threshold = _resolveVoteThreshold(
        thresholdSnapshot,
        voterTickets.length,
      );
      AppLog.d(
        '[VoteDetail._load] step1 完成 admins.len=${admins.length} status=$status yes=${tally.yes} no=${tally.no} threshold=$threshold',
      );

      final browseLocal = widget.resolveVoteContext != null && !verifyDetails;
      final raw = browseLocal
          ? null
          : await proposalReadStage(
              'proposal_details',
              () => reads.fetchProposalData(widget.proposalId),
            );
      final institutionInfo = browseLocal
          ? _institutionInfo
          : raw == null
          ? null
          : _manageService.decodeManageProposalData(widget.proposalId, raw);
      if (institutionInfo == null ||
          institutionInfo.actorCidNumber != widget.institution.cidNumber) {
        throw const FormatException('机构管理提案内容缺失、损坏或机构不匹配');
      }

      // step3:批量查询每张快照票据的投票记录，避免逐条 RPC。 / Step3: Batch query the voting records of each snapshot ticket to avoid RPC one by one.
      AppLog.d('[VoteDetail._load] step3: 批量查岗位票据 (${voterTickets.length} 张)');
      final votes = await proposalReadStage(
        'proposal_votes',
        () => reads.fetchTicketVotesBatch(widget.proposalId, voterTickets),
      );
      AppLog.d('[VoteDetail._load] step3 完成');

      // 筛选可投票钱包 / Filter ballotable wallets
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

      if (!_isCurrent(generation)) {
        AppLog.d('[VoteDetail._load] !mounted 提前返回');
        return;
      }
      if (widget.resolveVoteContext == null) {
        try {
          await _detailStore.put(
            _snapshotFromChain(
              status: status,
              tally: tally,
              threshold: threshold,
              admins: admins,
              tickets: voterTickets,
              votes: votes,
              institutionInfo: institutionInfo,
            ),
          );
        } catch (_) {
          // 详情快照只是首屏加速，写入失败不能影响链上结果展示。 / The detailed snapshot is only accelerated on the first screen, and the failure of writing cannot affect the display of the results on the chain.
        }
      }
      if (!_isCurrent(generation)) return;
      AppLog.d('[VoteDetail._load] step5: setState');
      setState(() {
        _admins = admins;
        _status = status;
        _yesCount = tally.yes;
        _noCount = tally.no;
        _threshold = threshold;
        _adminVotes = votes;
        _voterTickets = voterTickets;
        _votableWallets = votable;
        _selectedVoteWallet = votable.isNotEmpty ? votable.first : null;
        _institutionInfo = institutionInfo;
        _loading = false;
        _error = null;
        _ticketsReady = true;
        _hasDetails = true;
      });
      AppLog.d('[VoteDetail._load] 结束');
    } on Object catch (error) {
      AppLog.proposalFailure(stage: 'proposal_display', error: error);
      if (!_isCurrent(generation)) return;
      setState(() {
        _ticketsReady = false;
        _loading = false;
        if (error is FormatException) {
          _institutionInfo = null;
          _hasDetails = false;
          _error = '机构管理提案内容无效或机构不匹配';
        } else if (!_hasDetails) {
          _error = '提案链状态暂时不可用';
        }
      });
      if (widget.resolveVoteContext != null) rethrow;
    }
  }

  Future<ProposalDetailSnapshot?> _applyLocalSnapshot() async {
    try {
      final snapshot = await _detailStore.read(
        'institution_multisig',
        widget.proposalId,
      );
      if (snapshot == null || !mounted) return snapshot;
      final tickets = snapshot.voterTickets;
      if (tickets.isEmpty ||
          tickets.any(
            (ticket) =>
                ticket.cidNumber != widget.institution.cidNumber ||
                ticket.personCid == null,
          )) {
        return null;
      }
      final admins = tickets
          .map((ticket) => ticket.voterAccountId)
          .whereType<String>()
          .toSet()
          .toList();
      final votable = <CitizenWalletStateAccount>[];
      for (final w in _voteWallets) {
        final accountId = _requireAccountId(w.accountId);
        if (tickets.any(
          (ticket) =>
              ticket.voterAccountId == accountId &&
              snapshot.adminVotes[ticket.ticketKey] == null,
        )) {
          votable.add(w);
        }
      }
      final institutionInfo = _institutionInfoFromSnapshot(snapshot);
      if (institutionInfo == null) {
        return null;
      }
      setState(() {
        _hasDetails = true;
        _admins = admins;
        _status = snapshot.status;
        _yesCount = snapshot.yesCount;
        _noCount = snapshot.noCount;
        _threshold = snapshot.threshold ?? 0;
        _adminVotes = snapshot.adminVotes;
        _voterTickets = tickets;
        _votableWallets = votable;
        _selectedVoteWallet = votable.isNotEmpty ? votable.first : null;
        _institutionInfo = institutionInfo;
        _loading = false;
        _error = null;
      });
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  ProposalDetailSnapshot _snapshotFromChain({
    required int? status,
    required ({int yes, int no}) tally,
    required int threshold,
    required List<String> admins,
    required List<EligibleVoterTicket> tickets,
    required Map<String, bool?> votes,
    required institution_models.InstitutionProposalInfo? institutionInfo,
  }) {
    return ProposalDetailSnapshot(
      proposalId: widget.proposalId,
      proposalKind: 'institution_multisig',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: status,
      yesCount: tally.yes,
      noCount: tally.no,
      threshold: threshold,
      admins: admins.map(_requireAccountId).toList(growable: false),
      // 票据键包含CID和岗位码，不是钱包地址，必须按原键保存。 / The bill key contains CID and job code. It is not the wallet address and must be saved by pressing the original key.
      adminVotes: Map.of(votes),
      pendingPublicKeys: const [],
      extra: {'voter_tickets': ProposalDetailSnapshot.encodeTickets(tickets)},
      detail: institutionInfo != null
          ? _institutionInfoToJson(institutionInfo)
          : const {},
    );
  }

  Map<String, Object?> _institutionInfoToJson(
    institution_models.InstitutionProposalInfo info,
  ) => info.toJson();

  institution_models.InstitutionProposalInfo? _institutionInfoFromSnapshot(
    ProposalDetailSnapshot snapshot,
  ) {
    final info = institution_models.InstitutionProposalInfo.fromJson(
      context.read<CitizenNetwork>(),
      snapshot.proposalId,
      snapshot.detail,
    );
    return info?.actorCidNumber == widget.institution.cidNumber ? info : null;
  }

  // ──── 工具方法 ──── / ──── Tools and methods ────

  String _truncateAddress(String address) {
    if (address.length <= 14) return address;
    return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
  }

  /// 阈值来自原提案快照；缺失时拒绝，不能以当前机构的新阈值补齐旧提案。 / The threshold comes from the snapshot of the original proposal; it is rejected when it is missing, and the old proposal cannot be supplemented with the new threshold of the current institution.
  int _resolveVoteThreshold(int? snapshotThreshold, int tickets) {
    if (snapshotThreshold == null ||
        snapshotThreshold <= 0 ||
        snapshotThreshold > tickets) {
      throw const FormatException('原提案阈值快照缺失或损坏');
    }
    return snapshotThreshold;
  }

  // ──── 投票提交 ──── / ──── Vote and submit ────

  bool get _isCurrentUserAdmin => _proposalContext.isAdmin;

  bool get _canVote {
    if (!_ticketsReady || _institutionInfo == null) return false;
    if (_selectedVoteWallet == null) return false;
    if (_status != _statusVoting) return false;
    return _votableWallets.isNotEmpty;
  }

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
                      Language.of(dialogContext).personalMultisigAdministrator,
                ),
              ),
            )
            .toList(growable: false),
      ),
    );
  }

  Future<void> _submitVote(bool approve) async {
    if (!_ticketsReady) return;
    AppLog.d(
      '[VoteDetail] _submitVote 开始 approve=$approve proposalId=${widget.proposalId}',
    );
    final wallet = _selectedVoteWallet;
    if (wallet == null) {
      AppLog.d('[VoteDetail] _submitVote 无可投钱包,直接 return');
      return;
    }
    AppLog.d(
      '[VoteDetail] 选中钱包 ${wallet.cc58Address} accountId=${wallet.accountId} isHot=${wallet.signMode == CitizenWalletSignMode.hot}',
    );

    setState(() => _submitting = true);

    try {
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
        throw StateError('当前钱包不在该提案的合格选民快照中，不能投票');
      }
      final ticket = await _selectTicket(availableTickets);
      if (ticket == null) throw StateError('已取消选择投票岗位');
      if (!mounted) return;
      final sdk = context.read<CitizenSdk>();
      final balance = await sdk.getAccountBalance(
        accountId,
        forceRefresh: true,
      );
      if (balance.freeFen <= BigInt.zero) {
        throw StateError('当前投票钱包余额不足，无法支付链上投票手续费');
      }

      // 机构管理投票统一走 InternalVote::cast(20.0)， / Institutional management voting unified InternalVote::cast(20.0),
      // 由 runtime 的 InternalVoteExecutor 按 MODULE_TAG+ACTION 分派。 / Dispatched by InternalVoteExecutor of runtime by MODULE_TAG+ACTION.
      AppLog.d('[VoteDetail] 调 InternalVoteService.submit');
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
        '[VoteDetail] submit 已入块 txHash=${result.txHash} nonce=${result.usedNonce} block=${result.blockHash}',
      );

      if (!mounted) return;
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
        unawaited(_load());
      }
    } catch (e, st) {
      AppLog.d('[VoteDetail] _submitVote catch 异常: $e\n$st');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiVotingFailed((e).toString())),
          backgroundColor: AppTheme.danger,
        ),
      );
    } finally {
      AppLog.d('[VoteDetail] finally setState(_submitting=false)');
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }

  Future<void> _confirmVote(bool approve) async {
    final resolve = widget.resolveVoteContext;
    if (_preparingVote || _submitting) return;
    if (resolve != null) setState(() => _preparingVote = true);
    try {
      if (resolve != null) {
        final verified = await resolve();
        if (!mounted) return;
        if (!verified.isAdmin) throw StateError('当前钱包没有投票资格');
        _verifiedVoteContext = verified;
        await _load(showSpinner: false, verifyDetails: true);
        if (!mounted) return;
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
              title: Text(Language.of(context).uiConfirm((label).toString())),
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
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiProposalDetails,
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
            threshold: _threshold,
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          ProposalAdminVoteList(
            admins: _admins,
            voterTickets: _voterTickets,
            adminVotes: _adminVotes,
            pendingPublicKeys: const {},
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
              _institutionInfo?.title ??
                  Language.of(context).institutionManagementProposalDetails,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            if (_institutionInfo != null) ..._buildInstitutionInfoRows(),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildInstitutionInfoRows() {
    final info = _institutionInfo!;
    return [
      _buildInfoRow('机构CID', formatIdentityCidText(info.actorCidNumber)),
      for (final row in info.rows) ...[
        Divider(height: AppLayout.scaledValue(20)),
        _buildInfoRow(
          row.label,
          row.value,
          onCopy: !row.copyable
              ? null
              : () {
                  Clipboard.setData(ClipboardData(text: row.value));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(Language.of(context).uiContentCopied),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
        ),
      ],
      if (info is institution_models.InstitutionChangeInfo && info.action == 5)
        Padding(
          padding: EdgeInsets.only(top: 12),
          child: Text(Language.of(context).uiItMustStillBe),
        ),
    ];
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

  // ──── 工具 ──── / ──── Tools ────
}

// 将机构转换为提案主体，按统一能力清单展示发起入口。 / Convert the institution into the main body of the proposal, and display the launch entrance according to the unified capacity list.

/// 提案类型选择页(个人多签/创世治理机构/注册机构账户统一入口)。 / Proposal type selection page (unified entrance of personal multi-signature/creation governance institution/registration institution account).
///
/// 页面只把当前机构包装成 `ProposalSubject`,具体能发起哪些提案统一交给 / The page only packages the current institution as `ProposalSubject`, and which proposals can be launched should be handed over to
/// `ProposalCapabilityRegistry`。机构码仍参与判断,但只在能力规则层集中使用。 / `ProposalCapabilityRegistry`. The institutional code is still involved in judgment, but it is only used centrally at the ability rule layer.
class ProposalEntryPage extends StatefulWidget {
  const ProposalEntryPage({
    super.key,
    required this.institution,
    required this.orgCode,
    required this.icon,
    required this.badgeColor,
    required this.adminWallets,
    required this.isActivated,
  });

  final InstitutionInfo institution;

  /// 机构码(registry 主键:NRC/PRC/PRB/NRP/CLEG/CGOV…)。 / Agency code (registry main key: NRC/PRC/PRB/NRP/CLEG/CGOV...).
  final String orgCode;
  final IconData icon;
  final Color badgeColor;

  /// 当前用户已激活的管理员钱包列表。 / The list of administrator wallets that the current user has activated.
  final List<CitizenWalletStateAccount> adminWallets;

  /// 用户是否已激活管理员身份。 / Whether the user has activated the administrator status.
  final bool isActivated;

  @override
  State<ProposalEntryPage> createState() => _ProposalEntryPageState();
}

class _ProposalEntryPageState extends State<ProposalEntryPage> {
  CitizenChainSyncStatus? _chainProgress;
  String? _chainProgressError;

  @override
  Widget build(BuildContext context) {
    final proposalActionsEnabled =
        widget.isActivated && _proposalBlockedReason == null;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiInitiateProposal,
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
            onProgressChanged: _handleChainProgressChanged,
            onErrorChanged: _handleChainProgressErrorChanged,
          ),
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              // 机构信息 / Institutional information
              Padding(
                padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 16)),
                child: Row(
                  children: [
                    Container(
                      width: AppLayout.scaled(context, 36),
                      height: AppLayout.scaled(context, 36),
                      decoration: BoxDecoration(
                        color: widget.badgeColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(
                          AppLayout.scaledValue(10),
                        ),
                      ),
                      child: Icon(
                        widget.icon,
                        size: AppLayout.scaled(context, 18),
                        color: widget.badgeColor,
                      ),
                    ),
                    SizedBox(width: AppLayout.scaled(context, 10)),
                    Expanded(
                      child: Text(
                        widget.institution.shortName,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: AppLayout.scaled(context, 8),
                        vertical: AppLayout.scaled(context, 2),
                      ),
                      decoration: BoxDecoration(
                        color: widget.badgeColor.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(
                          AppLayout.scaledValue(10),
                        ),
                      ),
                      child: Text(
                        OrgType.label(widget.institution.orgType),
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 11),
                          color: widget.badgeColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // ──── 未激活签名钱包提示 ──── / ──── Inactive signature wallet prompt ────
              if (!widget.isActivated)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 16),
                  ),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 12),
                      vertical: AppLayout.scaled(context, 8),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.textTertiary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                      border: Border.all(
                        color: AppTheme.textTertiary.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: AppLayout.scaled(context, 16),
                          color: AppTheme.textTertiary,
                        ),
                        SizedBox(width: AppLayout.scaled(context, 8)),
                        Expanded(
                          child: Text(
                            Language.of(context).activateTheInstitutionS,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 12),
                              color: AppTheme.textTertiary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (widget.isActivated && _proposalBlockedReason != null)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 16),
                  ),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 12),
                      vertical: AppLayout.scaled(context, 8),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.warning.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                      border: Border.all(
                        color: AppTheme.warning.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.sync_problem,
                          size: AppLayout.scaled(context, 16),
                          color: AppTheme.warning,
                        ),
                        SizedBox(width: AppLayout.scaled(context, 8)),
                        Expanded(
                          child: Text(
                            _proposalBlockedReason!,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 12),
                              color: AppTheme.textSecondary,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // ──── 可发起提案(按主体能力 registry 渲染,单一真源) ──── / ──── Proposals can be initiated (rendered according to the main body's ability registry, single true source) ────
              _buildSectionTitle('可发起提案'),
              ..._buildProposalCards(proposalActionsEnabled),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: AppLayout.scaledValue(14),
        fontWeight: FontWeight.w600,
        color: AppTheme.textTertiary,
      ),
    );
  }

  ProposalSubject get _subject => ProposalSubject.fromInstitution(
    institution: widget.institution,
    orgCode: widget.orgCode,
  );

  /// 按主体能力 registry 取可发起提案,逐项渲染卡片。 / According to the main ability, the registry can initiate a proposal and render the card item by item.
  List<Widget> _buildProposalCards(bool enabled) {
    final capabilities = ProposalCapabilityRegistry.capabilitiesForSubject(
      _subject,
    );
    final out = <Widget>[];
    for (final capability in capabilities) {
      out.add(SizedBox(height: AppLayout.scaledValue(8)));
      out.add(_cardFor(capability.kind, enabled));
    }
    if (out.isEmpty) {
      out.add(
        Padding(
          padding: EdgeInsets.only(top: AppLayout.scaledValue(8)),
          child: Text(
            Language.of(context).uiThisOrganizationCurrentlyHas,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textTertiary,
            ),
          ),
        ),
      );
    }
    return out;
  }

  /// 单种提案 → 卡片(图标/标题/副标题/跳转)。类B(协议升级/发起立法)直接进展示页, / Single proposal → card (icon/title/subtitle/jump). Class B (agreement upgrade/initiate legislation) directly into the display page,
  /// 其余走 `_checkAndOpenProposal`(校验活跃提案上限)。 / The rest go to `_checkAndOpenProposal` (check the upper limit of active proposals).
  Widget _cardFor(ProposalKind kind, bool enabled) {
    switch (kind) {
      case ProposalKind.transfer:
        return _typeCard(
          Icons.send_outlined,
          '转账',
          '从机构主账户向指定地址发起转账提案',
          AppTheme.primary,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => context.read<GovernanceNavigation>().payment(
              InstitutionPayment.transfer,
              institution: widget.institution,
              icon: widget.icon,
              badgeColor: widget.badgeColor,
              adminWallets: widget.adminWallets,
            ),
          ),
        );
      case ProposalKind.feeTransfer:
        return _typeCard(
          Icons.account_balance_wallet_outlined,
          '手续费划转',
          '从机构费用账户向本机构主账户划转手续费',
          AppTheme.info,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => context.read<GovernanceNavigation>().payment(
              InstitutionPayment.sweep,
              institution: widget.institution,
              icon: widget.icon,
              badgeColor: widget.badgeColor,
              adminWallets: widget.adminWallets,
            ),
          ),
        );
      case ProposalKind.safetyFundTransfer:
        return _typeCard(
          Icons.shield_outlined,
          '安全基金转账',
          '从国家储委会安全基金账户向指定地址发起转账提案',
          AppTheme.warning,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => context.read<GovernanceNavigation>().payment(
              InstitutionPayment.safety,
              institution: widget.institution,
              icon: widget.icon,
              badgeColor: widget.badgeColor,
              adminWallets: widget.adminWallets,
            ),
          ),
        );
      case ProposalKind.resolutionIssuance:
        return _typeCard(
          Icons.account_balance,
          '决议发行',
          '发起公民币发行决议,需联合投票:内部投票阶段+联合公投阶段',
          AppTheme.primary,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => const ResolutionIssuancePage(),
          ),
        );
      case ProposalKind.resolutionDestroy:
        return _typeCard(
          Icons.delete_outline,
          '决议销毁',
          '提议销毁机构持有的资产',
          AppTheme.danger,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => const ResolutionDestroyPage(),
          ),
        );
      case ProposalKind.runtimeUpgrade:
        return _typeCard(
          Icons.arrow_upward,
          '协议升级',
          '查看协议升级说明及流程',
          AppTheme.info,
          enabled,
          () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) =>
                  RuntimeUpgradePage(adminWallets: widget.adminWallets),
            ),
          ),
        );
      case ProposalKind.grandpaKey:
        return _typeCard(
          Icons.vpn_key_outlined,
          '验证密钥',
          '更换 GRANDPA 共识验证密钥(本机构内部投票)',
          const Color(0xFF4527A0),
          enabled,
          () => _checkAndOpenProposal(context, () => const GrandpaKeyPage()),
        );
      case ProposalKind.legislation:
        return _typeCard(
          Icons.gavel_outlined,
          '发起立法',
          '立法 / 修法 / 废法在电脑节点端发起,本端查看 + 投票',
          AppTheme.primary,
          enabled,
          () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const LegislationIntroPage()),
          ),
        );
      case ProposalKind.election:
        return _typeCard(
          Icons.how_to_vote_outlined,
          '发起选举',
          '发起选举提案',
          AppTheme.primary,
          enabled,
          () => _checkAndOpenProposal(
            context,
            () => const ElectionProposalPage(),
          ),
        );
      default:
        throw StateError('当前机构没有此提案入口');
    }
  }

  Widget _typeCard(
    IconData icon,
    String title,
    String subtitle,
    Color color,
    bool enabled,
    VoidCallback onTap,
  ) {
    return _ProposalTypeCard(
      icon: icon,
      title: title,
      subtitle: subtitle,
      color: color,
      enabled: enabled,
      onTap: onTap,
    );
  }

  /// 检查活跃提案数，未达上限则打开页面，达上限则弹窗提示。 / Check the number of active proposals. If the upper limit is not reached, the page will be opened. If the upper limit is reached, a pop-up window will prompt.
  /// [pageBuilder] 为 null 时表示该功能开发中。 / [pageBuilder] When it is null, it means that the function is under development.
  Future<void> _checkAndOpenProposal(
    BuildContext context,
    Widget Function()? pageBuilder, {
    String? name,
  }) async {
    final blockedReason = _proposalBlockedReason;
    if (blockedReason != null) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(blockedReason)));
      }
      return;
    }
    try {
      final service = ProposalLimitService(chain: context.read<CitizenSdk>());
      final activeIds = await service.fetchActiveProposalIds(
        widget.institution,
      );
      if (!context.mounted) return;

      if (activeIds.length >=
          ProposalLimitService.maxActiveProposalsPerSubject) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(Language.of(context).uiTheNumberOfProposals),
            content: Text(
              Language.of(context).uiTheOrganizationCurrentlyHas(
                (activeIds.length).toString(),
                (ProposalLimitService.maxActiveProposalsPerSubject).toString(),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(Language.of(context).uiGotIt),
              ),
            ],
          ),
        );
        return;
      }

      if (pageBuilder != null) {
        final created = await Navigator.push<bool>(
          context,
          MaterialPageRoute(builder: (_) => pageBuilder()),
        );
        if (created == true && context.mounted) {
          Navigator.of(context).pop(true);
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(
                context,
              ).uiFunctionIsUnderDevelopment((name ?? "该").toString()),
            ),
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiCitizenChainStatusIs)),
      );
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

  String? get _proposalBlockedReason {
    final progress = _chainProgress;
    if (progress == null) {
      return _chainProgressError ?? '正在读取区块链状态，请稍后再试';
    }
    if (progress.peerCount == BigInt.zero) {
      return '轻节点尚未连接到区块链网络，暂不能发起提案';
    }
    if (progress.isSyncing) {
      return '轻节点仍在验证或同步链状态，完成后才能发起提案';
    }
    if (!progress.isUsable) {
      return _chainProgressError ?? '区块链状态尚未就绪，暂不能发起提案';
    }
    return null;
  }
}

class _ProposalTypeCard extends StatelessWidget {
  const _ProposalTypeCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  /// 是否可点击。未激活管理员时为 false，显示灰色禁用态。 / Can I click it? When the administrator is not activated, it is false, and the gray disabled state is displayed.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final effectiveColor = enabled ? color : AppTheme.textTertiary;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: BorderSide(color: effectiveColor.withValues(alpha: 0.15)),
      ),
      child: InkWell(
        onTap: enabled ? onTap : null,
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
                  width: AppLayout.scaled(context, 40),
                  height: AppLayout.scaled(context, 40),
                  decoration: BoxDecoration(
                    color: effectiveColor.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(10),
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: AppLayout.scaled(context, 20),
                    color: effectiveColor,
                  ),
                ),
                SizedBox(width: AppLayout.scaled(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w600,
                          color: effectiveColor,
                        ),
                      ),
                      SizedBox(height: AppLayout.scaled(context, 2)),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 12),
                          color: AppTheme.textTertiary,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  size: AppLayout.scaled(context, 20),
                  color: enabled
                      ? AppTheme.textTertiary
                      : AppTheme.textTertiary.withValues(alpha: 0.3),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// 介绍节点端法律提案发起及手机端阅读和表决流程。 / Introduce the process of initiating legal proposals and reading and voting on the mobile terminal.

/// 立法发起介绍页(类B 提案:只投票 / 查看,不在手机端发起)。 / Legislative launch introduction page (Class B proposal: vote/view only, not launched on mobile phone).
///
/// 立法 / 修法 / 废法提案只在电脑节点端(citizenchain 桌面端)发起, / Proposals for legislation/law amendment/repeal of law are only initiated on the computer node terminal (citizenchain desktop terminal),
/// 因为条 / 款结构化编辑不便在手机操作。citizenapp 端只负责说明、查看法律和 / Because the structured editing of the article/style is inconvenient to operate on the mobile phone. The citizenapp terminal is only responsible for explaining, checking the law and
/// 参与代表机构表决 / 签署 / 会签 / 护宪终审 / 特别案公投。 / Participate in the voting/signing/signing/constitutional protection final judgment/special case referendum.
class LegislationIntroPage extends StatelessWidget {
  const LegislationIntroPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiInitiateLegislation,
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
            icon: Icons.gavel_outlined,
            title: '立法是什么',
            body:
                '法律以「章 > 节 > 条 > 款」结构化上链。立法、修法、废法都通过提案 + 投票通过后生效，'
                '不再修改链上代码。公民可在本端查看全部法律与历史版本。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.desktop_windows_outlined,
            title: '发起位置',
            body:
                '立法 / 修法 / 废法提案只在电脑节点端发起——条款结构化编辑在手机上不便操作。'
                'citizenapp 端只负责说明、查看法律和参与表决。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.how_to_vote_outlined,
            title: '表决流程',
            body:
                '提案创建后出现在立法机构详情页。管理员按代表机构席位表决；通过后由行政首长签署，'
                '否决或超时进入三人会签；修宪还需护宪大法官终审；特别案叠加公民公投。',
          ),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _buildInfoCard(
            icon: Icons.verified_outlined,
            title: '生效结果',
            body:
                '表决通过并完成签署后写入链上法律，到生效区块自动转为生效版本。'
                '真实状态以投票引擎记录为准（投票中、已否决、已生效）。',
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
              Icons.account_balance_outlined,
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
                  Language.of(context).uiInitiateLegislation,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(18),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primary,
                  ),
                ),
                SizedBox(height: AppLayout.scaledValue(4)),
                Text(
                  Language.of(context).submitTheProposalIn,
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

// 统一展示尚未接入提案类型的开发中页面。 / Uniformly display the pages under development that have not been connected to the proposal type.

/// 提案占位页——某提案种类链端/客户端尚未对接时统一展示「开发中」。 / Proposal position page - "In development" is uniformly displayed when the chain end/client of a proposal type has not been docked.
///
/// proposal/ 下每种提案一个文件夹;尚未实现的提案(决议发行/决议销毁/ / Proposal/ One folder for each proposal; proposals that have not been realized (resolution issuance/resolution destruction/
/// 验证密钥/发起选举)用本占位页,避免空目录,接好后替换为真实发起页。 / Verify the key/initiate the election) Use this place-holding page to avoid empty directories, and replace it with the real initiation page after connecting.
class ProposalPlaceholderPage extends StatelessWidget {
  const ProposalPlaceholderPage({
    super.key,
    required this.title,
    required this.kind,
  });

  final String title;
  final String kind;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.construction_outlined,
              size: AppLayout.scaled(context, 44),
              color: AppTheme.textTertiary,
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Text(
              Language.of(context).uiProposalFunctionIsUnder((kind).toString()),
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 14),
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 展示尚未接入具体公权业务的选举提案说明。 / Display the description of the election proposal that has not been connected to the specific public power business.

/// 发起选举提案未开放页。 / The page of the launch election proposal has not been opened.
///
/// 未来必须由具体公权选举业务模块提供提案入口，不允许直接调用投票引擎创建选举。 / In the future, the specific public power election business module must provide the proposal entrance, and it is not allowed to directly call the voting engine to create elections.
class ElectionProposalPage extends StatelessWidget {
  const ElectionProposalPage({super.key});

  @override
  Widget build(BuildContext context) =>
      const ProposalPlaceholderPage(title: '发起选举', kind: '发起选举');
}

// 提示GRANDPA密钥管理须在所属权威节点桌面端执行。 / Prompt GRANDPA key management must be performed on the desktop of the authoritative node to which it belongs.

/// 验证密钥入口占位；真实密钥保管与换钥只在对应权威节点桌面端执行。 / Verify the placehold of the key entrance; the real key custody and key exchange are only executed on the desktop of the corresponding authoritative node.
class GrandpaKeyPage extends StatelessWidget {
  const GrandpaKeyPage({super.key});

  @override
  Widget build(BuildContext context) =>
      const ProposalPlaceholderPage(title: '验证密钥', kind: '验证密钥');
}

// 展示尚未接入的决议销毁提案发起说明。 / Display the initiation notes of the resolution destruction proposal that has not been accessed.

/// 决议销毁提案(占位,链端 resolution-destroy 客户端待接)。 / Resolution to destroy the proposal (occupy, chain-end resolution-destroy client to be connected).
class ResolutionDestroyPage extends StatelessWidget {
  const ResolutionDestroyPage({super.key});

  @override
  Widget build(BuildContext context) =>
      const ProposalPlaceholderPage(title: '决议销毁', kind: '决议销毁');
}

// 展示尚未接入的决议发行提案发起说明。 / Display the initiation instructions for the resolution issuance proposal that has not been accessed.

/// 决议发行提案占位页，待接入 resolutionissue 客户端。 / Placeholder for resolution issuance, pending the resolutionissue client.
class ResolutionIssuancePage extends StatelessWidget {
  const ResolutionIssuancePage({super.key});

  @override
  Widget build(BuildContext context) =>
      const ProposalPlaceholderPage(title: '决议发行', kind: '决议发行');
}

// 合并默认及关注机构的本地提案列表，按真实范围和编号展示。 / Combine the list of local proposals of default and focus institutions, and display them according to the real scope and number.

/// 公民 tab「提案」统一列表:默认公共机构 + 当前钱包订阅公权机构,按 ID 倒序。 / Unified list of citizens tab "Proposal": default public institutions + current wallet subscription public institutions, in reverse order of ID.
///
/// 本机保存提案数据，可见范围按下列规则在手机上过滤。 / This machine saves the proposal data, and the visible range is filtered on the mobile phone according to the following rules.
/// - 默认机构码: NRC/NLG/NSN/NRP/NED/NJD/NSP/PRS。 / - Default institution code: NRC/NLG/NSN/NRP/NED/NJD/NSP/PRS.
/// - 订阅机构:按当前热钱包订阅的公权机构 CID 精确命中。 / - Subscription agency: accurately hit according to the CID of the public authority subscribed by the current hot wallet.
/// - 不把全部公权机构提案塞进列表,订阅范围也不得按机构码放大。 / - Do not put all the proposals of public authorities into the list, and the scope of subscription shall not be enlarged according to the institutional code.
///
/// **分页**:cursor 模式按 `_allIds` 切分,翻页天然不会卡空页。 / **Paging**: Cursor mode is cut according to `_allIds`, and the page will naturally not be stuck in the blank page.
/// 最终区块事件只更新涉及的提案，列表和翻页直接读本机。 / The final block event only updates the proposals involved, and the list and page turn are directly read on the machine.
class ProposalTab extends StatefulWidget {
  const ProposalTab({
    super.key,
    this.onPendingVoteCountChanged,
    this.feed,
    this.repository,
    this.contextResolver,
    this.capabilitiesReader,
    this.sdkEvents,
    this.lifecycleReader,
    this.walletStateReader,
    this.genesisReader,
    this.finalizedHeadReader,
    this.finalizedBlockReader,
    this.query,
  });

  /// 待投票数变化时的回调（用于底部 tab 红点数字）。 / The callback when the number of votes changes (used for the red dot number at the bottom tab).
  final ValueChanged<int>? onPendingVoteCountChanged;

  /// 可注入既有只读依赖；首屏、刷新和事件更新始终走同一加载路径。 / Existing read-only dependencies can be injected; the first screen, refresh and event updates always follow the same loading path.
  final GovernanceProposalFeed? feed;
  final InstitutionRepository? repository;
  final ProposalContextResolver? contextResolver;

  /// 公开SDK只读事实边界，生产缺省仍读取同一会话。 / A read-only boundary for facts exposed by the SDK; production defaults still read from the same session.
  final Future<CitizenCapabilitySnapshot> Function()? capabilitiesReader;
  final Stream<CitizenSdkEvent>? sdkEvents;
  final CitizenSdkLifecycle Function()? lifecycleReader;
  final CitizenSdkOperation<CitizenWalletState> Function()? walletStateReader;
  final Future<String> Function()? genesisReader;
  final Future<CitizenBlockRef> Function()? finalizedHeadReader;
  final Future<CitizenBlockRef> Function(BigInt)? finalizedBlockReader;
  final ProposalQueryService? query;

  @override
  State<ProposalTab> createState() => _ProposalViewState();
}

class _ProposalViewState extends State<ProposalTab> {
  static const int _pageSize = 10;
  // 与 VotingEngine 清理排程的 90 天、每天 240 块一致。时间只安排核验。 / Consistent with VotingEngine's 90-day cleaning schedule, 240 pieces per day. The time is only arranged for verification.
  static const int _blocksPerDay = 240;
  static const int _retentionBlocks = 90 * _blocksPerDay;

  // 提案页默认公共机构集合独立于“治理”子 tab。 / The default collection of public institutions on the proposal page is independent of the "Governance" sub-tab.
  // 省储委会/省储行不默认进入提案流,只有用户订阅对应机构后才展示。 / The Provincial Reserve Bank does not enter the proposal flow by default, and it will only be displayed after the user subscribes to the corresponding institution.
  static const Set<String> _defaultProposalCodes = {
    'NRC',
    'NLG',
    'NSN',
    'NRP',
    'NED',
    'NJD',
    'NSP',
    'PRS',
  };

  late final GovernanceProposalFeed _multisigTransferFeed;
  late final InstitutionChainService _adminService;
  late final ProposalContextResolver _contextResolver;
  final ScrollController _scrollController = ScrollController();
  late final InstitutionRepository _institutionRepo;
  late final CitizenSdk _wallet;
  late final CitizenSdk _sdk;
  Completer<void>? _chainChanged;
  bool _dependenciesReady = false;

  StreamSubscription<CitizenSdkEvent>? _eventSub;

  // 分页状态 / Paging status
  bool _loading = true;
  bool _refreshing = false;
  int _generation = 0;

  bool _isCurrent(int generation) => mounted && generation == _generation;
  // 机构/行政区数据包是否已后台同步（首次进「公民」才触发，不阻塞首屏）。 / Whether the institutional/administrative district packet has been synchronized in the background (it will be triggered when entering "Citizen" for the first time, and the first screen will not be blocked).
  Future<void>? _directorySync;
  Map<String, Institution> _directoryNames = const {};
  String? _error;
  List<_ProposalDisplayItem> _items = [];
  List<_ProposalDisplayItem> _localItems = const [];

  /// 当前钱包可见提案 ID(降序排列)。 / The current wallet can see the proposal ID (in descending order).
  /// 列表页基于此切分翻页 — cursor `_items.length` 标记已加载到第几条, / The list page is based on this cutting page - cursor `_items.length` tag has been loaded to which article,
  /// `_hasMore = _items.length < _allIds.length`。
  List<BigInt> _allIds = const [];

  /// cid_number -> InstitutionInfo。列表和详情只按机构唯一 CID 复用上下文。 / cid_number -> InstitutionInfo. Lists and details are only reused according to the unique CID context of the institution.
  Map<String, InstitutionInfo> _knownInstitutionsByCidNumber = const {};

  /// 待投票计数。 / Counting to be voted.
  int _pendingVoteCount = 0;

  late final ProposalQueryService _proposalQuery;
  final _store = ProposalLocalStore.instance;
  String? _feedKey;
  CitizenBlockRef? _pendingHead;
  Future<void>? _feedSync;
  Future<void>? _headRead;
  Timer? _retry;
  int _retrySeconds = 2;
  bool _checkCleanup = false;
  bool _cleanupFailed = false;
  bool _chainReady = false;
  CitizenBlockRef? _maintenanceHead;
  bool _maintenanceRunning = false;
  bool _syncBlocked = false;
  final _pendingDetails = <BigInt>{};
  int _pageLimit = _pageSize;
  int _renderRevision = 0;

  bool get _hasMore => _items.length < _allIds.length;
  bool get _isFlutterTest => Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk>();
    _sdk = sdk;
    _wallet = sdk;
    _institutionRepo =
        widget.repository ??
        InstitutionRepository(network: context.read<CitizenNetwork>());
    _adminService = InstitutionChainService(chain: sdk);
    _contextResolver =
        widget.contextResolver ??
        ProposalContextResolver(
          wallet: _wallet,
          institutionService: _adminService,
        );
    _proposalQuery = widget.query ?? ProposalQueryService(chain: sdk);
    _dependenciesReady = true;
    if (_isFlutterTest && widget.feed == null) {
      // App 启动 widget test 只验证首屏结构，不验证隐藏提案页的轻节点订阅。 / App launches widget test only to verify the first screen structure, and does not verify the light node subscription of the hidden proposal page.
      // 组件测试不启动真实 CitizenSDK 链 session，隐藏页不发起链读。 / The component test does not start the real CitizenSDK chain session, and the hidden page does not initiate chain reading.
      _loading = false;
      return;
    }
    _multisigTransferFeed =
        widget.feed ??
        context.read<GovernanceNavigation>().proposalFeed(
          sdk,
          skipPersonal: true,
        );
    // 先订阅再读快照，不能漏掉订阅与首读之间发生的就绪变化。 / Subscribe first and then read the snapshot, and do not miss the readiness changes between the subscription and the first reading.
    _eventSub = (widget.sdkEvents ?? sdk.events).listen((event) {
      if (event is CitizenSdkCapabilitiesChanged ||
          event is CitizenSdkLifecycleChanged ||
          event is CitizenSdkFinalizedBlockChanged) {
        _wakeChainReaders();
      }
      if (event is CitizenSdkFinalizedBlockChanged) {
        _queueFinalized(event.finalized);
      }
      if (event is CitizenSdkCapabilitiesChanged) {
        final status = event.snapshot[CitizenCapabilityName.chainRead];
        final ready =
            status.supported &&
            status.available &&
            status.enabled &&
            status.ready;
        if (ready && !_chainReady && _feedKey != null && !_refreshing) {
          _checkCleanup = true;
          _retry?.cancel();
          _retry = null;
          _syncBlocked = false;
          unawaited(_resumeFinalized(_generation));
        }
        _chainReady = ready;
      }
      if (event is CitizenSdkWalletChanged) {
        unawaited(_refresh());
      }
    });
    _loadFirstPage();
  }

  @override
  void dispose() {
    ++_generation;
    _wakeChainReaders();
    _retry?.cancel();
    _scrollController.dispose();
    _eventSub?.cancel();
    super.dispose();
  }

  void _wakeChainReaders() {
    final changed = _chainChanged;
    _chainChanged = null;
    changed?.complete();
  }

  /// 只等待同一SDK的公开能力变化；不启动节点、不轮询、不把真实读取错误重试成成功。 / Wait only for changes in the same SDK's public capabilities; do not start a node, poll, or retry genuine read errors until they appear successful.
  Future<bool> _waitForChainRead(
    int generation, {
    bool reportWaiting = false,
  }) async {
    var reportedWaiting = false;
    while (_isCurrent(generation)) {
      final changed = _chainChanged ??= Completer<void>();
      final status =
          (await (widget.capabilitiesReader ??
              _sdk.getCapabilities)())[CitizenCapabilityName.chainRead];
      if (!_isCurrent(generation)) return false;
      final lifecycle = widget.lifecycleReader?.call() ?? _sdk.lifecycle;
      if (lifecycle == CitizenSdkLifecycle.startFailed ||
          lifecycle == CitizenSdkLifecycle.stopped ||
          lifecycle == CitizenSdkLifecycle.disposed) {
        throw StateError('提案读链实例已停止或启动失败');
      }
      // 查询期间发生了能力变化，旧“ready”也不得覆盖最新未就绪事实。 / There is a change in ability during the query, and the old "ready" cannot cover the latest unready facts.
      if (changed.isCompleted) continue;
      if (status.supported &&
          status.available &&
          status.enabled &&
          status.ready) {
        _chainReady = true;
        return true;
      }
      _chainReady = false;
      if (!status.supported ||
          !status.available ||
          !status.enabled ||
          !const {
            CitizenCapabilityReason.engineNotRunning,
            CitizenCapabilityReason.dependencyNotReady,
            CitizenCapabilityReason.chainStarting,
            CitizenCapabilityReason.chainUnsynced,
          }.contains(status.reason)) {
        throw StateError('提案读链能力不可用');
      }
      if (reportWaiting && !reportedWaiting) {
        AppLog.proposalRead(state: 'waiting');
        reportedWaiting = true;
      }
      await changed.future;
    }
    return false;
  }

  void _scheduleRetry() {
    if (!mounted || _retry != null) return;
    _retry = Timer(Duration(seconds: _retrySeconds), () {
      _syncBlocked = false;
      _retry = null;
      unawaited(_resumeFinalized(_generation));
    });
    if (_retrySeconds < 32) _retrySeconds *= 2;
  }

  void _queueFinalized(CitizenBlockRef head) {
    if (!mounted) return;
    if (_pendingHead == null || _pendingHead!.number <= head.number) {
      _pendingHead = head;
    }
    if (_feedSync != null || _feedKey == null || _refreshing || _syncBlocked) {
      return;
    }
    _feedSync = _syncPendingBlocks().whenComplete(() {
      _feedSync = null;
      final pending = _pendingHead;
      if (pending != null && mounted && !_syncBlocked) _queueFinalized(pending);
    });
  }

  Future<void> _syncPendingBlocks() async {
    final key = _feedKey!;
    CitizenBlockRef? target;
    try {
      while (mounted && _pendingHead != null) {
        final head = target = _pendingHead!;
        _pendingHead = null;
        final local = await _store.readFeed(key);
        if (local?.finalizedHeight == null) return;
        var changed = false;
        try {
          for (
            var height = local!.finalizedHeight! + BigInt.one;
            mounted && height <= head.number;
            height += BigInt.one
          ) {
            final block = height == head.number
                ? head
                : await (widget.finalizedBlockReader ??
                      _sdk.getFinalizedBlockAt)(height);
            changed = await _applyBlock(key, block) || changed;
            if (height % BigInt.from(_blocksPerDay) == BigInt.zero) {
              _checkCleanup = true;
            }
          }
          if (mounted && head.number >= local.finalizedHeight!) {
            _queueMaintenance(head);
          }
        } finally {
          if (changed && mounted) await _renderLocal(key);
        }
        target = null;
      }
    } on Object catch (error) {
      if (target != null &&
          (_pendingHead == null || _pendingHead!.number < target.number)) {
        _pendingHead = target;
      }
      AppLog.proposalFailure(stage: 'proposal_feed', error: error);
      _syncBlocked = true;
      _scheduleRetry();
    }
  }

  void _queueMaintenance(CitizenBlockRef block) {
    if (!_checkCleanup && !_cleanupFailed && _pendingDetails.isEmpty) {
      _maintenanceHead = null;
      if (_retry == null) _retrySeconds = 2;
      return;
    }
    _maintenanceHead = block;
    if (_maintenanceRunning) return;
    _maintenanceRunning = true;
    unawaited(
      _maintainFeed().whenComplete(() {
        _maintenanceRunning = false;
        final next = _maintenanceHead;
        if (mounted && next != null && _retry == null) _queueMaintenance(next);
      }),
    );
  }

  Future<void> _maintainFeed() async {
    final key = _feedKey!;
    final block = _maintenanceHead!;
    _maintenanceHead = null;
    var changed = false;
    try {
      if (_checkCleanup || _cleanupFailed) {
        final index = await _store.readFeed(key);
        // 候选必须已在被核验的区块出现。游标已经领先时交给新任务， / The candidate must have appeared in the verified block. Give the new task when the cursor is in the lead,
        // 避免把较晚入库的提案在旧块中的空值误认为已删除。 / Avoid mistakenly mistakenly deleting the empty value of late-reated proposals in the old block.
        if (index?.finalizedHeight != block.number ||
            index?.finalizedHash != block.hash) {
          return;
        }
        _checkCleanup = false;
        _cleanupFailed = false;
        final candidates = (await _store.readSummariesForIds(index!.ids))
            .where(
              (item) =>
                  item.status >= 2 &&
                  (item.cleanupHeight == null ||
                      item.cleanupHeight! <= block.number),
            )
            .map((item) => item.proposalId)
            .toList();
        for (
          var offset = 0;
          mounted && offset < candidates.length;
          offset += 128
        ) {
          try {
            final confirmed = await _proposalQuery.deletedProposalIds(
              block,
              candidates.skip(offset).take(128),
            );
            if (!mounted) return;
            await _store.removeConfirmed(confirmed);
            _pendingDetails.removeAll(confirmed);
            changed = changed || confirmed.isNotEmpty;
          } on Object catch (error) {
            _cleanupFailed = true;
            AppLog.proposalFailure(stage: 'proposal_feed', error: error);
          }
        }
      }
      final requested = _pendingDetails.toList();
      final missing = await _store.readSummariesForIds(requested);
      final stillPending = missing
          .where((summary) => summary.detailPending)
          .map((summary) => summary.proposalId)
          .toSet();
      _pendingDetails.removeAll(
        requested.where((id) => !stillPending.contains(id)),
      );
      for (final summary in missing.where((item) => item.detailPending)) {
        if (!mounted) return;
        final id = summary.proposalId;
        try {
          final failed = <BigInt>{};
          final result = await _multisigTransferFeed.proposalsAt(block, [
            id,
          ], onDetailFailure: failed.add);
          if (failed.contains(id) || !mounted) continue;
          final proposal = result.firstOrNull;
          var detail = proposal == null
              ? null
              : ProposalDetailSnapshot.fromProposal(proposal);
          if (detail != null) {
            detail = await _snapshotAt(block, proposal!.meta, detail);
          }
          if (!mounted) return;
          if (await _store.saveRepairedDetail(
            key: key,
            block: block,
            summary: summary.withRepairedDetail(proposal),
            detail: detail,
          )) {
            _pendingDetails.remove(id);
            changed = true;
          }
        } on Object catch (error) {
          AppLog.proposalFailure(stage: 'proposal_details', error: error);
        }
      }
    } on Object catch (error) {
      _cleanupFailed = true;
      AppLog.proposalFailure(stage: 'proposal_feed', error: error);
    } finally {
      if (mounted && (_cleanupFailed || _pendingDetails.isNotEmpty)) {
        _scheduleRetry();
      }
      if (mounted && changed) {
        try {
          await _renderLocal(key);
        } on Object catch (error) {
          AppLog.proposalFailure(stage: 'proposal_feed', error: error);
        }
      }
    }
  }

  Future<bool> _applyBlock(String key, CitizenBlockRef block) async {
    final local = (await _store.readFeed(key))!;
    final events = await _proposalQuery.proposalEvents(block);
    final newIds = <BigInt>{};
    final changedEvents = <BigInt, List<CitizenSystemEvent>>{};
    final stateChanges = <BigInt>{};
    final known = local.ids.toSet();
    for (final event in events) {
      final id = event.fieldUnsigned('proposal_id');
      (changedEvents[id] ??= []).add(event);
      if (known.contains(id)) {
        if (event.pallet == 'VotingEngine' ||
            ((event.pallet == 'LegislationVote' ||
                    event.pallet == 'ElectionVote') &&
                !event.name.endsWith('VoteCast'))) {
          stateChanges.add(id);
        }
      } else if (event.pallet == 'VotingEngine' &&
          event.name == 'ProposalCreated') {
        newIds.add(id);
      }
    }
    final detailFailures = <BigInt>{};
    final proposals = newIds.isEmpty
        ? const <ProposalWithDetail>[]
        : await _multisigTransferFeed.proposalsAt(
            block,
            newIds.toList(),
            onDetailFailure: detailFailures.add,
          );
    final details = await _detailsAt(block, proposals);
    detailFailures.removeAll(details.map((detail) => detail.proposalId));
    final summaries = [
      for (final proposal in proposals)
        LocalProposalSummary.fromProposal(
          proposal,
          detailPending: detailFailures.contains(proposal.meta.proposalId),
        ).withChainState(
          proposal.meta,
          trackTallies: await _proposalQuery.trackTalliesAt(
            block,
            proposal.meta.proposalId,
            changedEvents[proposal.meta.proposalId] ?? const [],
          ),
        ),
    ];
    final deleted = <BigInt>{};
    for (final summary in await _store.readSummariesForIds(
      changedEvents.keys.where(known.contains).toList(),
    )) {
      final meta = stateChanges.contains(summary.proposalId)
          ? await _proposalQuery.proposalMetaAt(block, summary.proposalId)
          : summary.meta;
      if (meta == null) {
        deleted.add(summary.proposalId);
      } else {
        summaries.add(
          summary.withChainState(
            meta,
            trackTallies: await _proposalQuery.trackTalliesAt(
              block,
              summary.proposalId,
              changedEvents[summary.proposalId]!,
            ),
            cleanupHeight: summary.status < 2 && meta.status >= 2
                ? block.number + BigInt.from(_retentionBlocks)
                : null,
          ),
        );
        final detail = await ProposalDetailLocalStore.instance.readForFeed(
          meta.proposalId,
        );
        if (detail != null) {
          details.add(await _snapshotAt(block, meta, detail));
        }
      }
    }
    if (!mounted) return false;
    await _store.saveFeed(
      key: key,
      block: block,
      summaries: summaries,
      details: details,
      added: proposals.map((proposal) => proposal.meta.proposalId).toList(),
      deleted: deleted,
    );
    _pendingDetails.addAll(
      summaries
          .where((item) => item.detailPending)
          .map((item) => item.proposalId),
    );
    _pendingDetails.removeAll(deleted);
    return summaries.isNotEmpty || deleted.isNotEmpty;
  }

  Future<List<ProposalDetailSnapshot>> _detailsAt(
    CitizenBlockRef block,
    List<ProposalWithDetail> proposals,
  ) async {
    final details = <ProposalDetailSnapshot>[];
    for (final proposal in proposals) {
      final detail = ProposalDetailSnapshot.fromProposal(proposal);
      if (detail == null) continue;
      details.add(await _snapshotAt(block, proposal.meta, detail));
    }
    return details;
  }

  Future<ProposalDetailSnapshot> _snapshotAt(
    CitizenBlockRef block,
    ProposalMeta meta,
    ProposalDetailSnapshot detail,
  ) async {
    final counts = await _proposalQuery.proposalTalliesAt(block, meta);
    final cid = meta.actorCidNumber;
    List<String>? accounts;
    Map<String, bool?>? votes;
    List<EligibleVoterTicket>? tickets;
    int? threshold;
    ({bool? result, ({int yes, int no}) tally})? institutionVote;
    if (detail.proposalKind == 'runtime_upgrade' && cid != null) {
      final institution = await _localInstitution(cid);
      if (institution != null) {
        final joint = await _proposalQuery.jointInstitutionAt(
          block,
          meta,
          institution,
          detail.voterTickets,
        );
        tickets = joint.tickets;
        accounts = tickets
            .map((ticket) => ticket.voterAccountId)
            .whereType<String>()
            .toSet()
            .toList();
        votes = joint.votes;
        institutionVote = (result: joint.result, tally: joint.tally);
      }
    } else if (meta.kind == 0 &&
        cid != null &&
        (meta.status == 0 || detail.voterTickets.isNotEmpty)) {
      final institution = await _localInstitution(cid);
      if (institution != null) {
        final query = ProposalQueryService(chain: _sdk, block: block);
        tickets = detail.voterTickets;
        if (tickets.isEmpty) {
          tickets = await query.fetchEligibleVoterTickets(
            meta.proposalId,
            institution,
            includeRoleNames: true,
          );
        }
        accounts = tickets
            .map((ticket) => ticket.voterAccountId)
            .whereType<String>()
            .toSet()
            .toList();
        votes = await query.fetchTicketVotesBatch(meta.proposalId, tickets);
        threshold =
            detail.threshold ??
            await query.fetchInternalThresholdSnapshot(meta.proposalId);
      }
    }
    return detail.withState(
      meta,
      tally: counts.tally,
      referendum: counts.referendum,
      institution: institutionVote,
      eligibleAccounts: accounts,
      votes: votes,
      tickets: tickets,
      thresholdSnapshot: threshold,
    );
  }

  Future<InstitutionInfo?> _localInstitution(String cid) async {
    final known =
        _knownInstitutionsByCidNumber[cid] ??
        _institutionRepo.governanceInfo(cid);
    if (known != null) return known;
    final local = await _institutionRepo.getByCid(cid);
    return local == null ? null : _institutionInfoFromInstitution(local);
  }

  // ──── 分页加载 ──── / ──── Paging Loading ────

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadNextPage();
    }
  }

  Future<
    ({
      Set<String> subscribedInstitutionCidNumbers,
      Map<String, InstitutionInfo> knownInstitutionsByCidNumber,
    })
  >
  _loadInstitutionScope() async {
    // 机构/行政区数据包（首装 4.2 万条行政区，秒级~十几秒）**不阻塞**提案流 / Institution and administrative-region data packages, including the initial import of 42,000 administrative regions taking several to over ten seconds, must not block the proposal flow.
    // 首屏：后台同步，首次未就绪先按链上机构码兜底显示（代码本就容忍缺数据）， / Initial view: synchronize in the background, initially falling back to the on-chain institution code while data is not ready, as the existing code already tolerates missing data,
    // 就绪后回刷一次填充机构名。避免首次进「公民」卡十几秒。 / Fill in the name of the institution again when you are ready. Avoid entering the "citizen" card for more than ten seconds for the first time.
    unawaited(_directorySync ??= _syncDirectoryNames());

    final defaultInstitutions = await _institutionRepo
        .listByCodes(_defaultProposalCodes)
        .catchError((_) => <Institution>[]);
    CitizenWalletStateAccount? activeWallet;
    try {
      activeWallet =
          (await (widget.walletStateReader?.call() ?? _wallet.getWalletState())
                  .result)
              .defaultAccount;
    } on Object {
      activeWallet = null;
    }
    final subscribedInstitutions = activeWallet == null
        ? <Institution>[]
        : await _institutionRepo
              .listSubscribed(activeWallet.accountId)
              .catchError((_) => <Institution>[]);

    final known = <String, InstitutionInfo>{};
    for (final inst in [...defaultInstitutions, ...subscribedInstitutions]) {
      final info = _institutionInfoFromInstitution(inst);
      known[info.cidNumber] = info;
    }

    final subscribedCidNumbers = <String>{
      for (final inst in subscribedInstitutions) inst.cidNumber,
    };
    return (
      subscribedInstitutionCidNumbers: subscribedCidNumbers,
      knownInstitutionsByCidNumber: known,
    );
  }

  /// 目录就绪只更新机构名称，提案列表和待投票数沿用已取得的结果。 / When the catalog is ready, only the name of the institution will be updated, and the list of proposals and the number of votes to be followed by the results obtained.
  Future<void> _syncDirectoryNames() async {
    try {
      if (!await _institutionRepo.directory.ensureSynced() || !mounted) return;
      final defaults = await _institutionRepo.listByCodes(
        _defaultProposalCodes,
      );
      final wallet =
          (await (widget.walletStateReader?.call() ?? _wallet.getWalletState())
                  .result)
              .defaultAccount;
      final subscribed = wallet == null
          ? <Institution>[]
          : await _institutionRepo.listSubscribed(wallet.accountId);
      if (!mounted) return;
      setState(() {
        _directoryNames = {
          for (final institution in [...defaults, ...subscribed])
            institution.cidNumber: institution,
        };
      });
    } catch (_) {
      // 目录不可用时继续显示已取得的机构名称。 / Continue to display the acquired institution name when the directory is not available.
    }
  }

  /// 为普通公权机构派生 ProposalContext 使用的 InstitutionInfo。 / InstitutionInfo used by ProposalContext derived from ordinary public authorities.
  InstitutionInfo _institutionInfoFromInstitution(Institution inst) {
    final govInfo = _institutionRepo.governanceInfo(inst.cidNumber);
    if (govInfo != null) return govInfo;
    final rows = institutionAccountIdRows(inst);
    if (rows.length < 2) {
      throw StateError('机构账户集合缺少主账户或费用账户: ${inst.cidNumber}');
    }
    final main = rows.first.accountId;
    final fee = rows[1].accountId;
    return InstitutionInfo(
      fullName: inst.fullName,
      shortName: inst.shortName.trim(),
      fullNameZh: inst.fullNameZh,
      shortNameZh: inst.shortNameZh,
      fullNameEn: inst.fullNameEn,
      shortNameEn: inst.shortNameEn,
      cidNumber: inst.cidNumber,
      orgType: inst.orgType,
      accounts: InstitutionAccounts(mainAccountId: main, feeAccountId: fee),
      adminCode: inst.orgCode,
    );
  }

  Future<void> _renderLocal(String key) async {
    final generation = _generation;
    final revision = ++_renderRevision;
    final scope = await _loadInstitutionScope();
    if (!_isCurrent(generation) || revision != _renderRevision) return;
    final index = await _store.readFeed(key);
    if (index == null) return;
    final summaries = await _store.readSummariesForIds(index.ids);
    if (!_isCurrent(generation) || revision != _renderRevision) return;
    final visible = summaries
        .where(
          (summary) =>
              _defaultProposalCodes.contains(
                summary.internalCode?.toUpperCase(),
              ) ||
              summary.subjectCidNumbers.any(
                scope.subscribedInstitutionCidNumbers.contains,
              ),
        )
        .toList();
    final wallet =
        await (widget.walletStateReader?.call() ?? _wallet.getWalletState())
            .result;
    final accounts = wallet.accounts.map((entry) => entry.accountId).toSet();
    final pending = <BigInt>{};
    if (accounts.isNotEmpty) {
      for (final summary in visible.where((summary) => summary.status == 0)) {
        final detail = await ProposalDetailLocalStore.instance.readForFeed(
          summary.proposalId,
        );
        if (detail != null &&
            (summary.kind != 1 ||
                (summary.stage == 1 &&
                    detail.extra['institution_vote'] == null)) &&
            detail.adminVotes.entries.any(
              (vote) =>
                  vote.value == null &&
                  accounts.contains(vote.key.split(':').last),
            )) {
          pending.add(summary.proposalId);
        }
      }
    }
    if (!_isCurrent(generation) || revision != _renderRevision) return;
    setState(() {
      _knownInstitutionsByCidNumber = scope.knownInstitutionsByCidNumber;
      _allIds = visible.map((summary) => summary.proposalId).toList();
      _localItems = [
        for (final summary in visible)
          _ProposalDisplayItem(
            summary: summary,
            institution:
                scope.knownInstitutionsByCidNumber[summary.actorCidNumber] ??
                (summary.actorCidNumber == null
                    ? null
                    : _institutionRepo.governanceInfo(summary.actorCidNumber!)),
            needsVote: pending.contains(summary.proposalId),
          ),
      ];
      _items = _localItems.take(_pageLimit).toList();
      _loading = false;
      _error = null;
    });
    _updatePendingVoteCount(pending.length);
  }

  Future<void> _loadFirstPage() async {
    if (_refreshing) return;
    final generation = ++_generation;
    _refreshing = true;
    try {
      final key = _feedKey ??= ProposalLocalStore.feedKey(
        await (widget.genesisReader ?? _sdk.getGenesisHash)(),
        null,
      );
      final saved = await _store.readFeed(key);
      if (saved == null) {
        if (!await _waitForChainRead(generation, reportWaiting: true)) return;
        final head =
            await (widget.finalizedHeadReader ?? _sdk.getFinalizedHead)();
        AppLog.proposalRead(state: 'started');
        final detailFailures = <BigInt>{};
        final proposals = await _multisigTransferFeed.bootstrapAt(
          head,
          onDetailFailure: detailFailures.add,
        );
        final details = await _detailsAt(head, proposals);
        detailFailures.removeAll(details.map((detail) => detail.proposalId));
        if (!_isCurrent(generation)) return;
        await _store.saveFeed(
          key: key,
          block: head,
          summaries: [
            for (final proposal in proposals)
              LocalProposalSummary.fromProposal(
                proposal,
                detailPending: detailFailures.contains(
                  proposal.meta.proposalId,
                ),
              ),
          ]..sort((a, b) => b.proposalId.compareTo(a.proposalId)),
          details: details,
        );
      }
      final index = await _store.readFeed(key);
      final cached = await _store.readSummariesForIds(index?.ids ?? const []);
      _pendingDetails.addAll(
        cached
            .where((item) => item.detailPending)
            .map((item) => item.proposalId),
      );
      _checkCleanup = saved != null;
      await _renderLocal(key);
      if (_isCurrent(generation) && saved == null) {
        AppLog.proposalRead(state: _items.isEmpty ? 'empty' : 'nonempty');
      }
      // 旧本机副本先显示，补读走独立任务。 / The copy of the old machine is displayed first, and the supplementary reading is done independently.
      unawaited(_resumeFinalized(generation));
    } on Object catch (error) {
      if (!_isCurrent(generation)) return;
      AppLog.proposalFailure(stage: 'proposal_feed', error: error);
      setState(() {
        _loading = false;
        if (_items.isEmpty) _error = '提案读取失败，请重试';
      });
    } finally {
      if (_isCurrent(generation)) _refreshing = false;
      final head = _pendingHead;
      if (mounted && head != null) _queueFinalized(head);
    }
  }

  Future<void> _resumeFinalized(int generation) {
    return _headRead ??= _readFinalizedHead(generation).whenComplete(() {
      _headRead = null;
    });
  }

  Future<void> _readFinalizedHead(int generation) async {
    try {
      if (!await _waitForChainRead(generation)) return;
      final head =
          await (widget.finalizedHeadReader ?? _sdk.getFinalizedHead)();
      if (_isCurrent(generation)) _queueFinalized(head);
    } on Object catch (error) {
      AppLog.proposalFailure(stage: 'proposal_feed', error: error);
      _scheduleRetry();
    }
  }

  void _loadNextPage() {
    if (_refreshing || !_hasMore) return;
    setState(() {
      _pageLimit += _pageSize;
      _items = _localItems.take(_pageLimit).toList();
    });
  }

  void _updatePendingVoteCount(int count) {
    _pendingVoteCount = count;
    widget.onPendingVoteCountChanged?.call(_pendingVoteCount);
  }

  // 用户界面 / ──── UI ────

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (_error != null && _items.isNotEmpty)
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppTheme.warning),
                  ),
                ),
              ),
              TextButton(
                onPressed: _refresh,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        Expanded(child: _buildForeground()),
      ],
    );
  }

  Future<void> _refresh() async {
    final key = _feedKey;
    if (key == null || await _store.readFeed(key) == null) {
      await _loadFirstPage();
    } else if (mounted) {
      await _renderLocal(key);
    }
  }

  Widget _buildForeground() {
    if (_loading) {
      return ListSkeleton(
        itemCount: 5,
        itemBuilder: (_, _) => const ProposalCardSkeleton(),
      );
    }
    if (_error != null && _items.isEmpty) {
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
                onPressed: _refresh,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty && !_hasMore) {
      // 空态:留给水印,前景透明占位以承接下拉刷新。 / Empty state: leave the watermark, and the foreground is transparent to take on the pull-down refresh.
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [SizedBox(height: AppLayout.scaledValue(400))],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _items.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => SizedBox(height: AppLayout.scaledValue(8)),
        itemBuilder: (context, index) {
          if (index < _items.length) {
            return _buildProposalCard(_items[index]);
          }
          // 留出滚动触发下一页的空间，分页数据已经来自本机。 / Leave space for scrolling to trigger the next page, and the paging data has come from the local machine.
          return const SizedBox(height: 56);
        },
      ),
    );
  }

  Widget _buildProposalCard(_ProposalDisplayItem item) {
    final statusColor = _statusColor(item.status);
    final statusLabel = _statusLabel(item.status);
    final directoryName = _directoryNames[item.summary.cidNumber]?.shortName
        .trim();
    final shortName = directoryName == null || directoryName.isEmpty
        ? item.shortName
        : directoryName;

    return PressableCard(
      child: Card(
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
          side: BorderSide(color: statusColor.withValues(alpha: 0.2)),
        ),
        child: InkWell(
          onTap: () => _openProposalDetail(item),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(14),
              vertical: AppLayout.scaledValue(12),
            ),
            child: Row(
              children: [
                // 左侧图标 / The icon on the left
                Container(
                  width: AppLayout.scaledValue(36),
                  height: AppLayout.scaledValue(36),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(10),
                    ),
                  ),
                  child: Icon(
                    _proposalIcon(item),
                    size: AppLayout.scaledValue(18),
                    color: statusColor,
                  ),
                ),
                SizedBox(width: AppLayout.scaledValue(12)),
                // 中间信息 / Intermediary information
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ProposalCardHeader(
                        subjectName: shortName,
                        proposalNumber: item.displayId,
                      ),
                      SizedBox(height: AppLayout.scaledValue(2)),
                      Text(
                        item.summary.listSubtitle,
                        style: TextStyle(
                          fontSize: AppLayout.scaledValue(12),
                          color: AppTheme.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: AppLayout.scaledValue(8)),
                // 右侧状态 + 红点 / Status on the right side + red dot
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: AppLayout.scaledValue(8),
                        vertical: AppLayout.scaledValue(2),
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(
                          AppLayout.scaledValue(10),
                        ),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(
                          fontSize: AppLayout.scaledValue(11),
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                    if (item.needsVote) ...[
                      SizedBox(height: AppLayout.scaledValue(4)),
                      Container(
                        width: AppLayout.scaledValue(8),
                        height: AppLayout.scaledValue(8),
                        decoration: const BoxDecoration(
                          color: AppTheme.danger,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(width: AppLayout.scaledValue(4)),
                Icon(
                  Icons.chevron_right,
                  size: AppLayout.scaledValue(20),
                  color: AppTheme.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _statusLabel(int status) {
    switch (status) {
      case 0:
        return '投票中';
      case 1:
        return '已通过';
      case 2:
        return '已拒绝';
      case 3:
        return '已执行';
      case 4:
        return '执行失败';
      default:
        return '未知';
    }
  }

  Color _statusColor(int status) => AppTheme.proposalStatusColor(status);

  /// 根据提案类型返回图标。 / Return the icon according to the type of proposal.
  IconData _proposalIcon(_ProposalDisplayItem item) {
    return switch (item.summary.iconKind) {
      'transfer' => Icons.send_outlined,
      'safety_fund' => Icons.health_and_safety_outlined,
      'sweep' => Icons.account_balance_wallet_outlined,
      'create_multisig' => Icons.group_add,
      'close_multisig' => Icons.group_remove,
      'runtime_upgrade' => Icons.arrow_upward,
      'resolution_issuance' => Icons.add_circle_outline,
      'resolution_destroy' => Icons.remove_circle_outline,
      'joint' => Icons.groups_outlined,
      _ => Icons.description_outlined,
    };
  }

  Future<void> _openProposalDetail(_ProposalDisplayItem item) async {
    final summary = item.summary;
    final id = summary.proposalId;
    final snapshot = await ProposalDetailLocalStore.instance.readForFeed(id);
    if (!mounted || snapshot == null) return;
    final cid = summary.actorCidNumber;
    final institution = cid == null ? null : await _localInstitution(cid);
    if (!mounted) return;
    final local = ProposalContext(institution: institution);
    Future<ProposalContext> resolveVoteContext() {
      return _contextResolver.resolve(
        actorCidNumber: summary.actorCidNumber,
        executionAccountId: summary.meta.executionAccountId?.toList(),
        internalCode: summary.internalCode,
        knownInstitution: institution,
      );
    }

    if (snapshot.proposalKind == 'runtime_upgrade') {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RuntimeUpgradeDetailPage(
            proposalId: id,
            proposalContext: local,
            resolveVoteContext: resolveVoteContext,
          ),
        ),
      );
    } else if (snapshot.proposalKind == 'institution_multisig' &&
        institution != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MultisigProposalDetailPage(
            institution: institution,
            proposalId: id,
            proposalContext: local,
            resolveVoteContext: resolveVoteContext,
          ),
        ),
      );
    } else if (institution != null) {
      await context.read<GovernanceNavigation>().openLocalTransferProposal(
        context,
        proposalId: id,
        kind: snapshot.proposalKind,
        institution: institution,
        proposalContext: local,
        resolveVoteContext: resolveVoteContext,
      );
    }
  }
}

class _ProposalDisplayItem {
  const _ProposalDisplayItem({
    required this.summary,
    this.institution,
    required this.needsVote,
  });

  final LocalProposalSummary summary;
  final InstitutionInfo? institution;
  final bool needsVote;

  BigInt get proposalId => summary.proposalId;
  int get status => summary.status;
  String get displayId => summary.displayId;
  String? get shortName {
    final name = institution?.shortName.trim();
    return name == null || name.isEmpty ? null : name;
  }
}

// 通过SDK查询提案、索引和计票，区分缺失损坏并等待真实就绪。 / Query proposals, indexes and counting through SDK to distinguish missing damage and wait for real readiness.

/// 详情只等待同一SDK的公开就绪事件；不轮询、不重启、不重试真实读取错误。 / Details wait only for public readiness events from the same SDK; do not poll, restart, or retry genuine read errors.
/// 先订阅再取能力快照，且作废查询期间迟到的旧快照。 / Subscribe first and then take the ability snapshot, and invalidate the old snapshot that is late during the query period.
Future<bool> waitForProposalRead({
  required Future<CitizenCapabilitySnapshot> Function() getCapabilities,
  required CitizenSdkLifecycle Function() lifecycle,
  required Stream<CitizenSdkEvent> events,
  required Future<void> cancelled,
}) async {
  var stopped = false;
  var revision = 0;
  Object? streamError;
  Completer<void>? changed;
  void wake() {
    revision++;
    if (changed != null && !changed.isCompleted) changed.complete();
  }

  final subscription = events.listen(
    (event) {
      if (event is CitizenSdkCapabilitiesChanged ||
          event is CitizenSdkLifecycleChanged ||
          event is CitizenSdkFinalizedBlockChanged) {
        wake();
      }
    },
    onError: (Object error) {
      streamError = error;
      wake();
    },
    onDone: () {
      streamError = StateError('提案读链事件流已关闭');
      wake();
    },
  );
  final stop = cancelled.then<CitizenCapabilitySnapshot?>((_) {
    stopped = true;
    wake();
    return null;
  });
  try {
    while (!stopped) {
      if (streamError != null) throw streamError!;
      changed = Completer<void>();
      final before = revision;
      final snapshot = await Future.any<CitizenCapabilitySnapshot?>([
        getCapabilities(),
        stop,
      ]);
      if (stopped || snapshot == null) return false;
      if (revision != before) continue;
      if (lifecycle() == CitizenSdkLifecycle.startFailed ||
          lifecycle() == CitizenSdkLifecycle.stopped ||
          lifecycle() == CitizenSdkLifecycle.disposed) {
        throw StateError('提案读链实例已停止或启动失败');
      }
      final status = snapshot[CitizenCapabilityName.chainRead];
      if (status.supported &&
          status.available &&
          status.enabled &&
          status.ready) {
        return true;
      }
      if (!status.supported ||
          !status.available ||
          !status.enabled ||
          !const {
            CitizenCapabilityReason.engineNotRunning,
            CitizenCapabilityReason.dependencyNotReady,
            CitizenCapabilityReason.chainStarting,
            CitizenCapabilityReason.chainUnsynced,
          }.contains(status.reason)) {
        throw StateError('提案读链能力不可用');
      }
      await Future.any<Object?>([changed.future, stop]);
    }
    return false;
  } finally {
    await subscription.cancel();
  }
}

/// 保留原异常与堆栈，只通过正式包可用的固定阶段报告失败。 / Keep the original exception and stack, and only report the failure through the fixed stage available for the official package.
Future<T> proposalReadStage<T>(String stage, Future<T> Function() read) async {
  try {
    return await read();
  } on Object catch (error) {
    AppLog.proposalFailure(stage: stage, error: error);
    rethrow;
  }
}

/// 每轮详情只领取一个finalized头，所有业务读取通过原服务固定到该块。 / Only one finalized header is received for each round of details, and all business readings are fixed to this block through the original service.
Future<CitizenBlockRef?> readProposalBlock(
  CitizenSdk sdk,
  Future<void> cancelled,
) async {
  final ready = await proposalReadStage(
    'proposal_ready',
    () => waitForProposalRead(
      getCapabilities: sdk.getCapabilities,
      lifecycle: () => sdk.lifecycle,
      events: sdk.events,
      cancelled: cancelled,
    ),
  );
  if (!ready) return null;
  return proposalReadStage('proposal_ready', sdk.getFinalizedHead);
}

/// VotingEngine / InternalVote 通用查询服务。 / VotingEngine / InternalVote general query service.
///
/// 提案状态、投票计数、快照和 NextProposalId 都是投票引擎 / Proposal status, vote count, snapshot and NextProposalId are all voting engines.
/// 通用状态，不能借用具体业务 service 暴露给其他模块。 / General status, cannot borrow specific business service to expose to other modules.
class ProposalQueryService {
  ProposalQueryService({
    CitizenSdk? chain,
    CitizenBlockRef? block,
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)?
    getStorageRuntimeContext,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
  }) : _block = block,
       _getStorageBatch = getStorageBatch ?? chain?.getStorageBatch,
       _institutionService = InstitutionChainService(
         chain: chain,
         getFinalizedHead: block == null ? getFinalizedHead : () async => block,
         getRuntimeContext: getStorageRuntimeContext ?? getRuntimeContext,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _internalVoteQuery = InternalVoteQueryService(
         chain: chain,
         block: block,
         getFinalizedHead: getFinalizedHead,
         getRuntimeContext: getStorageRuntimeContext ?? getRuntimeContext,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _getFinalizedEvents = ((block) => readCitizenFinalizedEvents(
         block,
         readEvents:
             getSystemEvents ??
             chain?.getSystemEvents ??
             ((_) => throw StateError('未配置事件读取')),
         readRuntime:
             getRuntimeContext ??
             chain?.getRuntimeContext ??
             ((_) => throw StateError('未配置事件 metadata')),
       )),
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
               throw StateError('未配置getStorage'));
  final Future<List<CitizenSystemEvent>> Function(CitizenBlockRef)
  _getFinalizedEvents;
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getStorageRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;

  final Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>)?
  _getStorageBatch;

  final CitizenBlockRef? _block;
  final InstitutionChainService _institutionService;
  final InternalVoteQueryService _internalVoteQuery;

  /// 与 runtime `MaxActiveProposals = 10` 对齐的提案主体上限。 / The upper limit of the proposal subject aligned with runtime `MaxActiveProposals = 10`.
  static const maxActiveProposalsPerSubject = 10;

  /// 只返回 SDK 已验证区块中归属本次成功执行的事件。 / Only return the event that belongs to this successful execution in the SDK verified block.
  Future<List<CitizenSystemEvent>> fetchExecutionEvents(
    CitizenExecution execution,
  ) async {
    if (execution.status != CitizenExecutionStatus.success) {
      throw StateError('事件确认需要成功的finalized执行');
    }
    final events = await _getFinalizedEvents(execution.block);
    return events
        .where((event) => event.extrinsicIndex == execution.extrinsicIndex)
        .toList();
  }

  /// 只消费能归到具体提案的治理事件。 / Only consumption can be attributed to the governance events of specific proposals.
  Future<List<CitizenSystemEvent>> proposalEvents(CitizenBlockRef block) async {
    final events = await _getFinalizedEvents(block);
    const pallets = {
      'VotingEngine',
      'InternalVote',
      'JointVote',
      'LegislationVote',
      'ElectionVote',
    };
    return [
      for (final event in events)
        if (pallets.contains(event.pallet) &&
            event.fields is Map &&
            (event.fields as Map).containsKey('proposal_id'))
          event,
    ];
  }

  Future<ProposalMeta?> proposalMetaAt(CitizenBlockRef block, BigInt id) async {
    final runtime = await _getStorageRuntimeContext(block);
    final key = runtime.storageKey('VotingEngine', 'Proposals', [id]);
    final bytes = await _getStorage(block, key);
    if (bytes == null) return null;
    return decodeProposalMeta(id, bytes) ??
        (throw const FormatException('提案元数据编码无效'));
  }

  /// 在事件所属块读取绝对计数，重放区块不会重复累加投票。 / Read the absolute count in the block to which the event belongs, and the replay block will not repeat the cumulative vote.
  Future<({({int yes, int no}) tally, ({int yes, int no})? referendum})>
  proposalTalliesAt(CitizenBlockRef block, ProposalMeta meta) async {
    final runtime = await _getStorageRuntimeContext(block);
    Future<({int yes, int no})> read(
      String pallet,
      String entry,
      int width,
    ) async {
      final bytes = await _getStorage(
        block,
        runtime.storageKey(pallet, entry, [meta.proposalId]),
      );
      if (bytes == null) return (yes: 0, no: 0);
      if (bytes.length != width * 2) {
        throw FormatException('$entry 长度无效');
      }
      return (
        yes: CitizenScale.readUnsigned(bytes, 0, width).toInt(),
        no: CitizenScale.readUnsigned(bytes, width, width).toInt(),
      );
    }

    if (meta.kind == 1) {
      return (
        tally: await read('JointVote', 'JointTallies', 4),
        referendum: await read('JointVote', 'ReferendumTallies', 8),
      );
    }
    return (
      tally: await read('InternalVote', 'InternalTallies', 4),
      referendum: null,
    );
  }

  /// 立法和选举使用各自的链上计票结构，只处理本块涉及的岗位机构或候选人。 / Legislation and election use their respective on-chain vote counting structures, and only deal with the post institutions or candidates involved in this section.
  Future<Map<String, int>> trackTalliesAt(
    CitizenBlockRef block,
    BigInt id,
    List<CitizenSystemEvent> events,
  ) async {
    final representativeBodies = <int>{};
    final candidates = <String>{};
    var referendum = false;
    for (final event in events) {
      if (event.pallet == 'LegislationVote') {
        if (event.name == 'RepresentativeVoteCast') {
          representativeBodies.add(event.fieldUnsigned('body_index').toInt());
        } else if (event.name == 'LegislationReferendumVoteCast' ||
            event.name == 'ReferendumVoteCast') {
          referendum = true;
        }
      } else if (event.pallet == 'ElectionVote' &&
          event.name == 'ElectionVoteCast') {
        final subject = (event.fields as Map)['candidate_subject'];
        final bytes = CitizenSystemEvent(
          eventIndex: event.eventIndex,
          extrinsicIndex: event.extrinsicIndex,
          pallet: event.pallet,
          name: event.name,
          fields: subject,
        ).fieldBytes('cid_number');
        candidates.add(utf8.decode(bytes));
      }
    }
    final counts = <String, int>{};
    final legislation = LegislationVoteQueryService(
      block: block,
      getRuntimeContext: _getStorageRuntimeContext,
      getStorage: _getStorage,
    );
    for (final body in representativeBodies) {
      final tally = await legislation.fetchRepresentativeTally(id, body);
      counts['representative_${body}_yes'] = tally.yes;
      counts['representative_${body}_no'] = tally.no;
    }
    if (referendum) {
      final tally = await legislation.fetchReferendumTally(id);
      counts['referendum_yes'] = tally.yes;
      counts['referendum_no'] = tally.no;
    }
    if (candidates.isNotEmpty) {
      final runtime = await _getStorageRuntimeContext(block);
      Future<int> read(String entry, List<Object> args) async {
        final raw = await _getStorage(
          block,
          runtime.storageKey('ElectionVote', entry, args),
        );
        if (raw == null) return 0;
        if (raw.length != 4) throw FormatException('$entry 长度无效');
        return CitizenScale.readUnsigned(raw, 0, 4).toInt();
      }

      counts['election_casted'] = await read('ElectionTallyStore', [id]);
      for (final candidate in candidates) {
        counts['candidate_$candidate'] = await read(
          'ElectionCandidateTallies',
          [id, utf8.encode(candidate)],
        );
      }
    }
    return counts;
  }

  /// SDK 仅在已验证块成功读取到空值时确认删除。 / SDK only confirms deletion when the verified block successfully reads the empty value.
  Future<Set<BigInt>> deletedProposalIds(
    CitizenBlockRef block,
    Iterable<BigInt> ids,
  ) async {
    if (block.finality != CitizenBlockFinality.finalized) {
      throw ArgumentError('删除核验只接受最终区块');
    }
    final candidates = ids.toList();
    if (candidates.isEmpty) return {};
    final runtime = await _getStorageRuntimeContext(block);
    final deleted = <BigInt>{};
    for (var offset = 0; offset < candidates.length; offset += 128) {
      final batch = candidates.skip(offset).take(128).toList();
      final keys = [
        for (final id in batch)
          runtime.storageKey('VotingEngine', 'Proposals', [id]),
      ];
      final read = _getStorageBatch;
      final values = read == null
          ? await Future.wait(keys.map((key) => _getStorage(block, key)))
          : await read(block, keys);
      if (values.length != batch.length) {
        throw StateError('提案删除核验返回的结果数与请求不符');
      }
      for (var i = 0; i < batch.length; i++) {
        if (values[i] == null) deleted.add(batch[i]);
      }
    }
    return deleted;
  }

  Future<
    ({
      List<EligibleVoterTicket> tickets,
      Map<String, bool?> votes,
      bool? result,
      ({int yes, int no}) tally,
    })
  >
  jointInstitutionAt(
    CitizenBlockRef block,
    ProposalMeta meta,
    InstitutionInfo institution,
    List<EligibleVoterTicket> tickets,
  ) async {
    final cid = institution.cidNumber;
    final role = institution.orgType == OrgType.prb
        ? 'DIRECTOR'
        : 'COMMITTEE_MEMBER';
    final query = ProposalQueryService(
      block: block,
      getStorageRuntimeContext: _getStorageRuntimeContext,
      getStorage: _getStorage,
      getStorageBatch: _getStorageBatch,
    );
    if (meta.status == 0 && meta.stage == 1) {
      tickets = (await query.fetchEligibleVoterTickets(
        meta.proposalId,
        institution,
      )).where((ticket) => ticket.voterRoleCode == role).toList();
    } else if (tickets.isNotEmpty) {
      // 历史保留冻结人员；当前钱包只从本次最终块的有效双向绑定解析。 / Historically retaining frozen personnel; the current wallet is only analyzed from the effective two-way binding of this final block.
      final at = await _getStorageRuntimeContext(block);
      tickets = [
        for (final ticket in tickets)
          EligibleVoterTicket(
            voterAccountId: await _institutionService.personAccount(
              ticket.personCid!,
              at,
            ),
            personCid: ticket.personCid,
            cidNumber: ticket.cidNumber,
            voterRoleCode: ticket.voterRoleCode,
            voterRoleName: ticket.voterRoleName,
          ),
      ];
    }
    if (tickets.any(
      (ticket) =>
          ticket.cidNumber != cid ||
          ticket.voterRoleCode != role ||
          ticket.personCid == null,
    )) {
      throw const FormatException('联合投票冻结人员票据无效');
    }
    final runtime = RuntimeUpgradeService(
      getFinalizedHead: () async => block,
      getStorageRuntimeContext: _getStorageRuntimeContext,
      getStorage: _getStorage,
      getStorageBatch: _getStorageBatch,
    );
    final (result, tally, votes) = await (
      runtime.fetchJointVoteByInstitution(meta.proposalId, cid),
      runtime.fetchJointInstitutionTally(meta.proposalId, cid),
      runtime.fetchJointTicketVotesBatch(
        meta.proposalId,
        cid,
        role,
        tickets.map((ticket) => ticket.personCid!),
      ),
    ).wait;
    return (
      tickets: tickets,
      votes: {
        for (final ticket in tickets) ticket.ticketKey: votes[ticket.personCid],
      },
      result: result,
      tally: tally,
    );
  }

  /// 比较业务期待的原字节与 SDK 交付的 metadata 字段。 / Compare the original byte expected by the business with the metadata field delivered by the SDK.
  static bool eventBytesEqual(Object? value, List<int> expected) {
    while (value is List<Object?> &&
        value.length == 1 &&
        value.single is List<Object?>) {
      value = value.single;
    }
    if (value is! List<Object?> || value.length != expected.length) {
      return false;
    }
    for (var i = 0; i < expected.length; i++) {
      if (value[i] != expected[i].toString()) return false;
    }
    return true;
  }

  /// 当前业务的可选 CID／岗位文本使用 metadata 给出的精确 Option 分支。 / The optional CID/job text of the current business uses the precise Option branch given by metadata.
  static bool eventOptionalText(Object? value, String? expected) =>
      switch (value) {
        {'variant': 'None', 'fields': []} => expected == null,
        {'variant': 'Some', 'fields': [final payload]} =>
          expected != null && eventBytesEqual(payload, utf8.encode(expected)),
        _ => false,
      };

  /// 查询 NextProposalId（投票引擎全局递增 ID）。 / Query NextProposalId (voting engine global incremental ID).
  Future<BigInt> fetchNextProposalId() async {
    final data = await readProposalStorage('VotingEngine', 'NextProposalId');
    if (data == null) return BigInt.zero;
    if (data.length != 16) throw const FormatException('NextProposalId长度无效');
    return _decodeU128(data);
  }

  /// 查询提案状态。返回 status（0投票中、1通过、2否决、3已执行、4执行失败），null 表示不存在。 / Check the status of the proposal. Returns status (0 votes, 1 passed, 2 rejected, 3 executed, 4 failed execution), null means that it does not exist.
  Future<int?> fetchProposalStatus(BigInt proposalId) async {
    final data = await readProposalStorage('VotingEngine', 'Proposals', [
      proposalId,
    ]);
    if (data == null) return null;
    final meta = decodeProposalMeta(proposalId, data);
    if (meta == null) throw const FormatException('Proposals编码无效');
    return meta.status;
  }

  /// 查询并严格解码投票引擎提案元数据。 / Query and strictly decode the voting engine proposal metadata.
  Future<ProposalMeta?> fetchProposalMeta(BigInt proposalId) async {
    final data = await readProposalStorage('VotingEngine', 'Proposals', [
      proposalId,
    ]);
    if (data == null) return null;
    final meta = decodeProposalMeta(proposalId, data);
    if (meta == null) throw const FormatException('Proposals编码无效');
    return meta;
  }

  /// 读取 `VotingEngine::ProposalData` 的 opaque 业务字节。 / Read the opaque business byte of `VotingEngine::ProposalData`.
  ///
  /// 具体业务治理语义仍由各 App 业务解码器负责；本服务仅统一 / The specific business governance semantics are still the responsibility of each App business decoder; this service is only unified
  /// App 侧 storage key，底层 finalized 读取继续由 CitizenSDK 执行。 / App-side storage key, the bottom-level finalized reading continues to be executed by CitizenSDK.
  Future<Uint8List?> fetchProposalData(BigInt proposalId) {
    return readProposalStorage('VotingEngine', 'ProposalData', [proposalId]);
  }

  /// 查询并严格解码提案绑定的 VotePlan。 / Query and strictly decode the VotePlan bound by the proposal.
  Future<VotePlan?> fetchVotePlan(BigInt proposalId) async {
    final data = await readProposalStorage(
      'VotingEngine',
      'ProposalVotePlans',
      [proposalId],
    );
    return data == null
        ? null
        : InstitutionRoleStorageCodec.decodeVotePlan(data);
  }

  /// `VotingEngine::Proposal` SCALE 解码唯一真源。 / `VotingEngine::Proposal` SCALE decodes the only true source.
  ///
  /// 任何业务服务需要提案元数据时必须调用本方法，禁止复制字段布局。 / This method must be called when any business service needs to propose metadata, and copying field layouts is prohibited.
  static ProposalMeta? decodeProposalMeta(BigInt proposalId, Uint8List data) {
    try {
      // 提案结构依次包含类别、阶段、状态、可选内部代码、可选操作人CID和可选执行账户。
      // Proposal = kind + stage + status + internal_code Option
      //   + actor_cid_number Option + execution_account_id Option
      //   + subject CID 集合 + start(u32) + end(u32)。 / + subject CID set + start(u32) + end(u32).
      // 公民分母属于投票引擎按 proposal_id 保存的独立人口快照，不在 Proposal 重复存储。 / The citizen denominator belongs to the independent population snapshot saved by the voting engine according to proposal_id, and is not stored repeatedly in Proposal.
      if (data.length < 3 + 3 + 1 + 4 + 4) return null;
      final kind = data[0];
      final stage = data[1];
      final status = data[2];
      if (kind > 3 ||
          status > 4 ||
          !const [0, 1, 2, 10, 11, 12, 13, 14, 20, 21].contains(stage)) {
        return null;
      }
      var offset = 3;

      String? internalCode;
      final internalCodeTag = data[offset++];
      if (internalCodeTag == 1) {
        if (offset + 4 > data.length) return null;
        internalCode = InstitutionCodeLabel.codeToString(
          data.sublist(offset, offset + 4),
        );
        offset += 4;
      } else if (internalCodeTag != 0) {
        return null;
      }

      String? actorCidNumber;
      if (offset >= data.length) return null;
      final actorCidTag = data[offset++];
      if (actorCidTag == 1) {
        final decoded = _readCidNumber(data, offset);
        if (decoded == null) return null;
        actorCidNumber = decoded.$1;
        offset = decoded.$2;
      } else if (actorCidTag != 0) {
        return null;
      }

      Uint8List? executionAccountId;
      if (offset >= data.length) return null;
      final executionAccountIdTag = data[offset++];
      if (executionAccountIdTag == 1) {
        if (offset + 32 > data.length) return null;
        executionAccountId = Uint8List.fromList(
          data.sublist(offset, offset + 32),
        );
        offset += 32;
      } else if (executionAccountIdTag != 0) {
        return null;
      }

      final subjectCids = _decodeSubjectCidNumbers(data, offset);
      if (subjectCids == null) return null;
      if (subjectCids.$2 + 4 + 4 != data.length) return null;

      return ProposalMeta(
        proposalId: proposalId,
        kind: kind,
        stage: stage,
        status: status,
        internalCode: internalCode,
        actorCidNumber: actorCidNumber,
        executionAccountId: executionAccountId,
        subjectCidNumbers: subjectCids.$1,
      );
    } catch (_) {
      return null;
    }
  }

  /// 查询投票计数。 / Check the vote count.
  Future<({int yes, int no})> fetchVoteTally(BigInt proposalId) async {
    final data = await readProposalStorage('InternalVote', 'InternalTallies', [
      proposalId,
    ]);
    if (data == null) return (yes: 0, no: 0);
    if (data.length != 8) throw const FormatException('InternalTallies长度无效');
    return (yes: _decodeU32(data, 0), no: _decodeU32(data, 4));
  }

  /// 查询内部投票阈值快照。 / Query the snapshot of the internal voting threshold.
  Future<int?> fetchInternalThresholdSnapshot(BigInt proposalId) async {
    final data = await readProposalStorage(
      'InternalVote',
      'InternalThresholdSnapshot',
      [proposalId],
    );
    if (data == null) return null;
    if (data.length != 4) {
      throw const FormatException('InternalThresholdSnapshot长度无效');
    }
    return _decodeU32(data, 0);
  }

  /// 查询提案创建时锁定的管理员快照。 / Query the administrator snapshot pinned when the proposal was created.

  /// 查询一个完整机构岗位主体在提案创建时冻结的任职人员CID。 / Query the CID of the staff frozen by the main body of a complete institutional position when the proposal is created.
  Future<List<String>> fetchRoleVoters(
    BigInt proposalId,
    String cidNumber,
    String voterRoleCode,
  ) async {
    final subject = BytesBuilder(copy: false)
      ..add(_encodeBoundedText(cidNumber, 32, 'cid_number'))
      ..add(_encodeBoundedText(voterRoleCode, 64, 'voter_role_code'));
    final data = await readProposalStorage('VotingEngine', 'RoleVoters', [
      proposalId,
      (scale: subject.toBytes()),
    ]);
    if (data == null) {
      throw StateError('提案 $proposalId 缺少岗位 $voterRoleCode 的 RoleVoters');
    }
    final decoded = InstitutionRoleStorageCodec.decodePersons(data);
    if (decoded == null || decoded.isEmpty) {
      throw const FormatException('VotingEngine::RoleVoters SCALE 数据无效');
    }
    return decoded;
  }

  /// 返回提案全部冻结票据；同一钱包在多个岗位中会出现多次，禁止按账户去重。 / Return the proposal to freeze all bills; the same wallet will appear many times in multiple positions, and it is forbidden to be reweighted by account.
  Future<List<EligibleVoterTicket>> fetchEligibleVoterTickets(
    BigInt proposalId,
    InstitutionInfo institution, {
    bool includeRoleNames = false,
  }) async {
    if (_block == null) {
      final block = await _getFinalizedHead();
      return ProposalQueryService(
        block: block,
        getStorageRuntimeContext: _getStorageRuntimeContext,
        getStorage: _getStorage,
        getStorageBatch: _getStorageBatch,
      ).fetchEligibleVoterTickets(
        proposalId,
        institution,
        includeRoleNames: includeRoleNames,
      );
    }
    final runtime = await _getStorageRuntimeContext(_block);
    final plan = await fetchVotePlan(proposalId);
    if (plan == null) {
      throw StateError('提案 $proposalId 缺少有效 VotePlan');
    }
    final tickets = <EligibleVoterTicket>[];
    for (final subject in plan.voterSubjects) {
      final role = subject.roleSubject;
      if (role == null || role.cidNumber != institution.cidNumber) continue;
      final persons = await fetchRoleVoters(
        proposalId,
        role.cidNumber,
        role.roleCode,
      );
      for (final personCid in persons) {
        final accountId = await _institutionService.personAccount(
          personCid,
          runtime,
        );
        tickets.add(
          EligibleVoterTicket(
            voterAccountId: accountId,
            personCid: personCid,
            cidNumber: role.cidNumber,
            voterRoleCode: role.roleCode,
          ),
        );
      }
    }
    if (tickets.isEmpty) {
      throw StateError('提案 $proposalId 没有当前机构的冻结岗位票据');
    }
    if (!includeRoleNames) return tickets;
    // 名称只作展示，按冻结票据岗位码去重读取；不依赖当前管理员姓名或任职。 / The name is only for display and re-read according to the frozen ticket position code; it does not depend on the name or position of the current administrator.
    // 仅详情页启用，列表和待投票检查不增加展示资料读取。 / Only the details page is enabled, and the list and check to be voted do not increase the display data reading.
    Map<String, String> names = const {};
    try {
      names = await _institutionService.fetchRoleNames(
        InstitutionIdentity.fromInstitution(institution),
        tickets.map((ticket) => ticket.voterRoleCode!),
        at: runtime,
      );
    } on Object catch (error) {
      AppLog.proposalFailure(stage: 'proposal_roles', error: error);
    }
    return [
      for (final ticket in tickets)
        EligibleVoterTicket(
          voterAccountId: ticket.voterAccountId,
          personCid: ticket.personCid,
          cidNumber: ticket.cidNumber,
          voterRoleCode: ticket.voterRoleCode,
          voterRoleName: names[ticket.voterRoleCode],
        ),
    ];
  }

  Uint8List _encodeBoundedText(String value, int maxBytes, String field) {
    final bytes = utf8.encode(value.trim());
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw ArgumentError('$field 长度不合法');
    }
    return Uint8List.fromList([
      ...CitizenScale.compact(bytes.length),
      ...bytes,
    ]);
  }

  /// 查询某个提案主体当前的活跃提案 ID。 / Query the current active proposal ID of a proposal subject.
  Future<List<BigInt>> fetchActiveProposalIds(
    InstitutionInfo institution,
  ) async {
    return fetchActiveProposalIdsBySubjectKey(proposalSubjectKey(institution));
  }

  Future<List<BigInt>> fetchActiveProposalIdsBySubjectKey(
    Uint8List subjectKey,
  ) async {
    final data = await readProposalStorage(
      'VotingEngine',
      'ActiveProposalsBySubject',
      [(scale: subjectKey)],
    );
    if (data == null) return const [];
    final decoded = decodeActiveProposalIds(data);
    if (decoded == null) {
      throw const FormatException(
        'VotingEngine::ActiveProposalsBySubject SCALE 数据无效',
      );
    }
    return decoded;
  }

  /// 查询某管理员对某提案的投票记录。 / Check the voting record of an administrator on a proposal.
  Future<bool?> fetchAdminVote(BigInt proposalId, String accountId) {
    return _internalVoteQuery.fetchAdminVote(proposalId, accountId);
  }

  /// 批量查询内部投票管理员记录。 / Batch query the internal voting administrator records.
  ///
  /// 详情页和待投票红点通过本方法合并 storage 读取，避免 / The details page and the red dots to be voted are read by merging storage through this method to avoid
  /// 按管理员逐条访问轻节点。 / Access light nodes one by one according to the administrator.
  Future<Map<String, bool?>> fetchAdminVotesBatch(
    BigInt proposalId,
    Iterable<String> accountIds,
  ) {
    return _internalVoteQuery.fetchAdminVotesBatch(proposalId, accountIds);
  }

  Future<Map<String, bool?>> fetchTicketVotesBatch(
    BigInt proposalId,
    Iterable<EligibleVoterTicket> tickets,
  ) {
    return _internalVoteQuery.fetchTicketVotesBatch(proposalId, tickets);
  }

  Future<Uint8List?> readProposalStorage(
    String pallet,
    String storage, [
    List<Object> keys = const [],
  ]) async {
    final finalized = _block ?? await _getFinalizedHead();
    if (finalized.finality != CitizenBlockFinality.finalized) {
      throw StateError('提案查询需要finalized块');
    }
    final runtime = await _getStorageRuntimeContext(finalized);
    return _getStorage(finalized, runtime.storageKey(pallet, storage, keys));
  }

  /// `VotingEngine::ProposalSubject` 的唯一 SCALE 编码真源。 / The only SCALE encoding source of `VotingEngine::ProposalSubject`.
  ///
  /// 机构主体固定为 `InstitutionCid(cid_number)`；只有个人多签使用 / The main body of the institution is fixed as `InstitutionCid(cid_number)`; only individuals can use it with multiple signatures.
  /// `PersonalAccount(account_id)`，机构账户绝不能替代机构 CID。 / `PersonalAccount(account_id)`, the institutional account must not replace the institutional CID.
  static Uint8List proposalSubjectKey(InstitutionInfo institution) =>
      institutionCidSubjectKey(institution.cidNumber);

  /// `ProposalSubject::InstitutionCid` 编码；只接受机构 CID。 / `ProposalSubject::InstitutionCid` coding; only institution CID is accepted.
  static Uint8List institutionCidSubjectKey(String cidNumber) {
    final normalized = cidNumber.trim();

    final cidBytes = Uint8List.fromList(utf8.encode(normalized));
    if (cidBytes.isEmpty || cidBytes.length > 32) {
      throw ArgumentError('机构 CID 的 UTF-8 长度必须为 1..32 字节');
    }
    final length = CitizenScale.compact(cidBytes.length);
    return Uint8List.fromList([0, ...length, ...cidBytes]);
  }

  /// 严格解码 `BoundedVec<AccountId32>` 管理员快照。 / Strictly decode the `BoundedVec<AccountId32>` administrator snapshot.
  static List<String>? decodeAdminSnapshot(Uint8List data) {
    try {
      final (count, lenSize) = _decodeCompact(data, 0);
      if (lenSize + count * 32 != data.length) return null;
      return List<String>.unmodifiable([
        for (var offset = lenSize; offset < data.length; offset += 32)
          citizenAccountIdFromBytes(data.sublist(offset, offset + 32)),
      ]);
    } catch (_) {
      return null;
    }
  }

  /// 严格解码 `BoundedVec<u128, MaxActiveProposals>`。 / Strictly decode `BoundedVec<u128, MaxActiveProposals>`.
  static List<BigInt>? decodeActiveProposalIds(Uint8List data) {
    try {
      final (count, lenSize) = _decodeCompact(data, 0);
      if (count > maxActiveProposalsPerSubject ||
          lenSize + count * 16 != data.length) {
        return null;
      }
      return List<BigInt>.unmodifiable([
        for (var offset = lenSize; offset < data.length; offset += 16)
          CitizenScale.readUnsigned(data, offset, 16),
      ]);
    } catch (_) {
      return null;
    }
  }

  static (int, int) _decodeCompact(Uint8List data, int offset) {
    final result = CitizenScale.readCompact(data, offset);
    if (result.$2 > 4) throw const FormatException('Compact<u32>长度超出范围');
    return result;
  }

  static (String, int)? _readCidNumber(Uint8List data, int offset) {
    final (length, compactSize) = _decodeCompact(data, offset);
    final start = offset + compactSize;
    final end = start + length;
    if (length <= 0 || length > 32 || end > data.length) return null;
    try {
      return (
        utf8.decode(data.sublist(start, end), allowMalformed: false),
        end,
      );
    } on FormatException {
      return null;
    }
  }

  static (List<String>, int)? _decodeSubjectCidNumbers(
    Uint8List data,
    int offset,
  ) {
    final (count, lenSize) = _decodeCompact(data, offset);
    if (count > 256) return null;
    var cursor = offset + lenSize;
    final result = <String>[];
    for (var i = 0; i < count; i++) {
      final decoded = _readCidNumber(data, cursor);
      if (decoded == null) return null;
      result.add(decoded.$1);
      cursor = decoded.$2;
    }
    return (List.unmodifiable(result), cursor);
  }

  BigInt _decodeU128(Uint8List data) => CitizenScale.readUnsigned(data, 0, 16);

  int _decodeU32(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();
}

// 复用提案查询读取当前主体活跃提案数量限制。 / Reuse the proposal query to read the limit on the number of active proposals of the current subject.

/// 提案活跃数量限制查询。 / Query the number of active proposals.
///
/// 主体编码、存储键和 SCALE 解码统一委托给 [ProposalQueryService]， / The main encoding, storage key and SCALE decoding are uniformly entrusted to [ProposalQueryService],
/// 本类型只保留入口页面使用的限制语义。 / This type only retains the restrictive semantics used by the entrance page.
class ProposalLimitService {
  ProposalLimitService({required CitizenSdk chain})
    : _queryService = ProposalQueryService(chain: chain);

  final ProposalQueryService _queryService;

  /// 每个提案主体最多同时 10 个活跃提案（全局，不区分提案类型）。 / Each proposal subject has up to 10 active proposals at the same time (whole situation, no distinction between proposal types).
  static const maxActiveProposalsPerSubject =
      ProposalQueryService.maxActiveProposalsPerSubject;

  /// 机构按 CID、个人多签按 AccountId 查询同一份 runtime 主体索引。 / Institutions query the same runtime main index according to CID and personal multiple signatures according to AccountId.
  Future<List<BigInt>> fetchActiveProposalIds(InstitutionInfo institution) {
    return _queryService.fetchActiveProposalIds(institution);
  }
}

// 缓存进程内提案数据，并在主动刷新时清理重载。 / Cache the proposal data in the process, and clean up the overload when actively refreshing.

/// 提案内存缓存。 / Propose memory cache.
///
/// App 生命周期内有效，下拉刷新时清空重载。 / It is valid in App lifecycle, and it is emptied and reloaded when the drop-down refreshed.
/// 提案数据量小（几百字节/个），内存缓存即可。 / The amount of proposed data is small (hundreds of bytes/piece), and the memory cache is fine.
class ProposalCache {
  // ──── 内存缓存 ──── / ──── Memory cache ────

  static final Map<BigInt, ProposalMeta> _metaCache = {};
  static final Map<BigInt, RuntimeUpgradeProposalInfo>
  _runtimeUpgradeDetailCache = {};

  // ──── 读取 ──── / ──── Read ────

  /// 获取提案元数据，命中返回缓存，未命中返回 null。 / Get the proposal metadata, return the cache when it is hit, and return null if it is not hit.
  static ProposalMeta? getMeta(BigInt proposalId) => _metaCache[proposalId];

  /// 获取协议升级提案详情，命中返回缓存，未命中返回 null。 / Get the details of the protocol upgrade proposal, hit and return the cache, and fail to return null.
  static RuntimeUpgradeProposalInfo? getRuntimeUpgradeDetail(
    BigInt proposalId,
  ) => _runtimeUpgradeDetailCache[proposalId];

  // ──── 写入 ──── / ──── Write into ────

  /// 存入提案元数据。 / Deposit the proposal metadata.
  static void putMeta(BigInt proposalId, ProposalMeta meta) =>
      _metaCache[proposalId] = meta;

  /// 存入协议升级提案详情。 / Deposit the details of the agreement upgrade proposal.
  static void putRuntimeUpgradeDetail(
    BigInt proposalId,
    RuntimeUpgradeProposalInfo detail,
  ) => _runtimeUpgradeDetailCache[proposalId] = detail;

  // ──── 清除 ──── / ──── Clear ────

  /// 清空所有缓存（下拉刷新时调用）。 / Empty all caches (called when the drop-down refresh).
  static void clear() {
    _metaCache.clear();
    _runtimeUpgradeDetailCache.clear();
  }

  /// 使单个提案缓存失效（轻节点推送新区块时用）。 / Invalidate the single proposal cache (used when the light node pushes the new block).
  static void invalidate(BigInt proposalId) {
    _metaCache.remove(proposalId);
    _runtimeUpgradeDetailCache.remove(proposalId);
  }
}

// 按编号和机构持久保存提案列表摘要及扫描进度。 / Save the summary of the proposal list and the scanning progress by number and institution.

/// 提案列表本地持久化读库。 / The local persistent reading library of the proposal list.
///
/// typed collection 只服务治理机构详情页和公民-提案列表展示；投票、执行、提交前 / Typed collection only serves the details page of the governance institution and the list of citizens-proposals display; before voting, execution and submission
/// 仍必须重查链上真值。 / The true value on the chain must still be rechecked.
class ProposalLocalStore {
  ProposalLocalStore._();

  static final ProposalLocalStore instance = ProposalLocalStore._();

  static const Duration institutionIndexTtl = Duration(minutes: 5);

  /// 公民 Tab 的索引与机构 CID 索引分属不同命名空间。 / The index of the citizen Tab belongs to a different namespace from the institutional CID index.
  static String feedKey(String genesis, String? account) =>
      'feed:$genesis:${account ?? ''}';

  Future<ProposalLocalIndex?> readFeed(String key) => _readIndex(key);

  /// 摘要、索引、已处理区块一起提交，空索引同样标记为已同步。 / Abstracts, indexes and processed blocks are submitted together, and empty indexes are also marked as synchronized.
  Future<void> saveFeed({
    required String key,
    required CitizenBlockRef block,
    required List<LocalProposalSummary> summaries,
    List<ProposalDetailSnapshot> details = const [],
    List<BigInt> added = const [],
    Set<BigInt> deleted = const {},
  }) async {
    if (block.finality != CitizenBlockFinality.finalized) {
      throw ArgumentError('提案同步进度必须来自最终区块');
    }
    final committed = await UserIsar.instance.writeTxn((isar) async {
      final indexes = isar.collection<wallet_store.ProposalList>();
      final row =
          await indexes.getByCidNumber(key) ??
          (wallet_store.ProposalList()..cidNumber = key);
      final previous = BigInt.tryParse(row.finalizedHeight ?? '');
      if (previous == block.number && row.finalizedHash != block.hash) {
        throw StateError('提案同步进度在同高度遇到不同最终块');
      }
      if (previous != null && previous >= block.number) return false;
      var nextIds = row.proposalIds;
      if (previous == null) {
        nextIds = summaries.map((summary) => summary.proposalId).toList();
      } else if (added.isNotEmpty) {
        nextIds = {...nextIds, ...added}.toList()
          ..sort((a, b) => b.compareTo(a));
      }
      final kept = nextIds.where((id) => !deleted.contains(id)).toSet();
      await _writeSummaries(
        isar,
        summaries
            .where((summary) => kept.contains(summary.proposalId))
            .toList(),
      );
      for (final snapshot in details) {
        if (kept.contains(snapshot.proposalId)) {
          await ProposalDetailLocalStore.instance.putIn(isar, snapshot);
        }
      }
      await _deleteProposals(isar, deleted);
      row
        ..proposalIds = kept.toList()
        ..syncedAt = DateTime.now().millisecondsSinceEpoch
        ..finalizedHeight = block.number.toString()
        ..finalizedHash = block.hash;
      await indexes.putByCidNumber(row);
      return true;
    });
    if (committed && (details.isNotEmpty || deleted.isNotEmpty)) {
      ProposalDetailLocalStore.instance.notifyFeedChanged({
        ...details.map((detail) => detail.proposalId),
        ...deleted,
      });
    }
  }

  /// 删除核验独立提交，不修改已经处理的最终块进度。 / Delete the verification independent submission, and do not modify the final block progress that has been processed.
  Future<void> removeConfirmed(Set<BigInt> ids) async {
    if (ids.isEmpty) return;
    await UserIsar.instance.writeTxn((isar) => _deleteProposals(isar, ids));
    ProposalDetailLocalStore.instance.notifyFeedChanged(ids);
  }

  Future<void> _deleteProposals(Isar isar, Set<BigInt> deleted) async {
    final indexes = isar.collection<wallet_store.ProposalList>();
    for (final id in deleted) {
      final text = id.toString();
      final indexesContaining = await indexes
          .filter()
          .proposalIdTextsElementEqualTo(text)
          .findAll();
      for (final index in indexesContaining) {
        index.proposalIds = index.proposalIds
            .where((value) => value != id)
            .toList();
        await indexes.putByCidNumber(index);
      }
      await isar
          .collection<wallet_store.Summary>()
          .filter()
          .proposalIdTextEqualTo(text)
          .deleteAll();
      await isar
          .collection<wallet_store.Proposal>()
          .filter()
          .proposalIdTextEqualTo(text)
          .deleteAll();
    }
  }

  /// 仅对仍在当前索引中的待补项写入正文，防止迟到结果覆盖较新的状态。 / Only write to the body for the items to be supplemented in the current index to prevent the late results from overwriting the newer state.
  Future<bool> saveRepairedDetail({
    required String key,
    required CitizenBlockRef block,
    required LocalProposalSummary summary,
    required ProposalDetailSnapshot? detail,
  }) async {
    final committed = await UserIsar.instance.writeTxn((isar) async {
      final row = await isar
          .collection<wallet_store.ProposalList>()
          .getByCidNumber(key);
      if (row == null ||
          row.finalizedHash != block.hash ||
          row.finalizedHeight != block.number.toString() ||
          !row.proposalIds.contains(summary.proposalId)) {
        return false;
      }
      final record = await isar
          .collection<wallet_store.Summary>()
          .filter()
          .proposalIdTextEqualTo(summary.proposalId.toString())
          .findFirst();
      if (LocalProposalSummary.fromJsonString(
            record?.bodyData,
            proposalId: summary.proposalId,
          )?.detailPending !=
          true) {
        return false;
      }
      await _writeSummaries(isar, [summary]);
      if (detail != null) {
        await ProposalDetailLocalStore.instance.putIn(isar, detail);
      }
      return true;
    });
    if (committed) {
      ProposalDetailLocalStore.instance.notifyFeedChanged({summary.proposalId});
    }
    return committed;
  }

  Future<ProposalLocalIndex?> readInstitutionIndex(String cidNumber) {
    return _readIndex(cidNumber);
  }

  Future<bool> isInstitutionIndexFresh(String cidNumber) async {
    final index = await readInstitutionIndex(cidNumber);
    return index != null && index.isFresh(institutionIndexTtl);
  }

  Future<List<LocalProposalSummary>> readInstitutionSummaries(
    String cidNumber,
  ) async {
    final index = await readInstitutionIndex(cidNumber);
    if (index == null || index.ids.isEmpty) return const [];
    return readSummariesForIds(index.ids);
  }

  Future<List<LocalProposalSummary>> readSummariesForIds(List<BigInt> ids) {
    if (ids.isEmpty) return Future.value(const []);
    return UserIsar.instance.read((isar) async {
      final result = <LocalProposalSummary>[];
      for (final id in ids) {
        final entity = await isar
            .collection<wallet_store.Summary>()
            .filter()
            .proposalIdTextEqualTo(id.toString())
            .findFirst();
        final summary = entity == null
            ? null
            : LocalProposalSummary.fromJsonString(
                entity.bodyData,
                proposalId: entity.proposalId,
              );
        if (summary != null) {
          result.add(summary);
        }
      }
      return result;
    });
  }

  Future<void> putInstitutionIndex(String cidNumber, List<BigInt> ids) {
    return _putIndex(cidNumber, ids);
  }

  Future<void> upsertSummaries(List<LocalProposalSummary> summaries) async {
    if (summaries.isEmpty) return;
    await UserIsar.instance.writeTxn(
      (isar) => _writeSummaries(isar, summaries, preserveFeed: true),
    );
  }

  Future<void> _writeSummaries(
    Isar isar,
    List<LocalProposalSummary> summaries, {
    bool preserveFeed = false,
  }) async {
    for (final summary in summaries) {
      if (preserveFeed &&
          await isar
                  .collection<wallet_store.ProposalList>()
                  .filter()
                  .cidNumberStartsWith('feed:')
                  .proposalIdTextsElementEqualTo(summary.proposalId.toString())
                  .findFirst() !=
              null) {
        continue;
      }
      final entity =
          await isar
              .collection<wallet_store.Summary>()
              .filter()
              .proposalIdTextEqualTo(summary.proposalId.toString())
              .findFirst() ??
          (wallet_store.Summary()..proposalId = summary.proposalId);
      entity.bodyData = jsonEncode(summary.toJson());
      await isar.collection<wallet_store.Summary>().put(entity);
    }
  }

  Future<void> clearAllForTest() async {
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<wallet_store.Summary>().clear();
      await isar.collection<wallet_store.ProposalList>().clear();
    });
  }

  Future<ProposalLocalIndex?> _readIndex(String cidNumber) {
    return UserIsar.instance.read((isar) async {
      final entity = await isar
          .collection<wallet_store.ProposalList>()
          .getByCidNumber(cidNumber);
      return entity == null
          ? null
          : ProposalLocalIndex(
              ids: List<BigInt>.unmodifiable(entity.proposalIds),
              syncedAt: entity.syncedAt,
              finalizedHeight: BigInt.tryParse(entity.finalizedHeight ?? ''),
              finalizedHash: entity.finalizedHash,
            );
    });
  }

  Future<void> _putIndex(String cidNumber, List<BigInt> ids) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final proposalIds = List<BigInt>.unmodifiable(ids);
    await UserIsar.instance.writeTxn((isar) async {
      final entity =
          await isar.collection<wallet_store.ProposalList>().getByCidNumber(
            cidNumber,
          ) ??
          (wallet_store.ProposalList()..cidNumber = cidNumber);
      entity
        ..proposalIds = proposalIds
        ..syncedAt = now;
      await isar.collection<wallet_store.ProposalList>().putByCidNumber(entity);
    });
  }
}

class ProposalLocalIndex {
  const ProposalLocalIndex({
    required this.ids,
    required this.syncedAt,
    this.finalizedHeight,
    this.finalizedHash,
  });

  final List<BigInt> ids;
  final int syncedAt;
  final BigInt? finalizedHeight;
  final String? finalizedHash;

  bool isFresh(Duration ttl) {
    final age = DateTime.now().millisecondsSinceEpoch - syncedAt;
    return age >= 0 && age < ttl.inMilliseconds;
  }
}

class LocalProposalSummary {
  const LocalProposalSummary({
    required this.proposalId,
    required this.kind,
    required this.stage,
    required this.status,
    required this.title,
    required this.subtitle,
    required this.listSubtitle,
    required this.iconKind,
    required this.updatedAt,
    this.internalCode,
    this.actorCidNumber,
    this.executionAccountId,
    this.subjectCidNumbers = const [],
    this.displayYear,
    this.displaySeqInYear,
    this.cidNumber,
    this.fullName,
    this.cleanupHeight,
    this.detailPending = false,
    this.trackTallies = const {},
  });

  final BigInt proposalId;
  final int kind;
  final int stage;
  final int status;
  final String? internalCode;
  final String? actorCidNumber;
  final String? executionAccountId;
  final List<String> subjectCidNumbers;
  final int? displayYear;
  final BigInt? displaySeqInYear;
  final String? cidNumber;
  final String? fullName;
  final BigInt? cleanupHeight;
  final bool detailPending;
  final Map<String, int> trackTallies;
  final String title;
  final String subtitle;
  final String listSubtitle;
  final String iconKind;
  final int updatedAt;

  ProposalDisplayMeta? get displayMeta {
    final year = displayYear;
    final seq = displaySeqInYear;
    if (year == null || seq == null) return null;
    return ProposalDisplayMeta(year: year, seqInYear: seq);
  }

  String get displayId => formatProposalId(displayMeta);

  ProposalMeta get meta => ProposalMeta(
    proposalId: proposalId,
    kind: kind,
    stage: stage,
    status: status,
    internalCode: internalCode,
    actorCidNumber: actorCidNumber,
    executionAccountId: _executionAccount(executionAccountId),
    subjectCidNumbers: subjectCidNumbers,
    displayMeta: displayMeta,
  );

  LocalProposalSummary withChainState(
    ProposalMeta meta, {
    BigInt? cleanupHeight,
    Map<String, int> trackTallies = const {},
  }) {
    final data = toJson()
      ..['stage'] = meta.stage
      ..['status'] = meta.status
      ..['internal_code'] = meta.internalCode
      ..['subject_cid_numbers'] = meta.subjectCidNumbers
      ..['track_tallies'] = {...this.trackTallies, ...trackTallies}
      ..['cleanup_height'] = (cleanupHeight ?? this.cleanupHeight)?.toString();
    final separator = subtitle.lastIndexOf(' · ');
    if (separator >= 0) {
      data['subtitle'] =
          '${subtitle.substring(0, separator)} · ${_statusLabel(meta.status)}';
    }
    return fromJsonString(jsonEncode(data), proposalId: proposalId)!;
  }

  LocalProposalSummary withRepairedDetail(ProposalWithDetail? proposal) {
    final data = toJson()..remove('detail_pending');
    if (proposal != null) {
      final display = LocalProposalSummary.fromProposal(proposal);
      data['title'] = display.title;
      data['subtitle'] = display.subtitle;
      data['list_subtitle'] = display.listSubtitle;
      data['icon_kind'] = display.iconKind;
    }
    return fromJsonString(jsonEncode(data), proposalId: proposalId)!;
  }

  static LocalProposalSummary fromProposal(
    ProposalWithDetail proposal, {
    InstitutionInfo? institution,
    int? nowMillis,
    bool detailPending = false,
  }) {
    final meta = proposal.meta;
    final displayId = formatProposalId(meta.displayMeta);
    final status = _statusLabel(meta.status);
    final transfer =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.transfer];
    final safetyFund =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.safetyFund];
    final sweep =
        proposal.businessDetails[MultisigTransferProposalDetailKeys.sweep];

    String title;
    String subtitle;
    String listSubtitle;
    String iconKind;

    if (transfer is TransferProposalInfo) {
      title = '转账提案 $displayId';
      listSubtitle = '转账 ${formatFen(transfer.amountFen)} 元';
      subtitle = '$listSubtitle · $status';
      iconKind = 'transfer';
    } else if (safetyFund is SafetyFundProposalInfo) {
      title = '安全基金转账 $displayId';
      listSubtitle = '安全基金转账 ${formatFen(safetyFund.amountFen)} 元';
      subtitle = '$listSubtitle · $status';
      iconKind = 'safety_fund';
    } else if (sweep is SweepProposalInfo) {
      title = '手续费划转 $displayId';
      listSubtitle = '手续费划转 ${formatFen(sweep.amountFen)} 元';
      subtitle = '$listSubtitle · $status';
      iconKind = 'sweep';
    } else if (proposal.runtimeUpgradeDetail != null) {
      title = '协议升级 $displayId';
      listSubtitle = '协议升级';
      subtitle = '协议升级 · $status';
      iconKind = 'runtime_upgrade';
    } else if (proposal.resolutionIssuanceSummary != null) {
      title = '联合投票提案 $displayId';
      listSubtitle = '决议发行';
      subtitle = '决议发行 · $status';
      iconKind = 'resolution_issuance';
    } else if (proposal.resolutionDestroySummary != null) {
      title = '联合投票提案 $displayId';
      listSubtitle = '决议销毁';
      subtitle = '决议销毁 · $status';
      iconKind = 'resolution_destroy';
    } else if (meta.kind == 1) {
      title = '联合投票提案 $displayId';
      listSubtitle = '联合投票提案';
      subtitle = '联合投票 · $status';
      iconKind = 'joint';
    } else {
      title = '提案 $displayId';
      listSubtitle = '提案 ${_kindLabel(meta.kind)}';
      subtitle = '提案事件 · $status';
      iconKind = 'proposal';
    }

    return LocalProposalSummary(
      proposalId: meta.proposalId,
      kind: meta.kind,
      stage: meta.stage,
      status: meta.status,
      internalCode: meta.internalCode,
      actorCidNumber: meta.actorCidNumber,
      executionAccountId: meta.executionAccountId == null
          ? null
          : citizenAccountIdFromBytes(meta.executionAccountId!),
      subjectCidNumbers: meta.subjectCidNumbers,
      displayYear: meta.displayMeta?.year,
      displaySeqInYear: meta.displayMeta?.seqInYear,
      cidNumber: institution?.cidNumber,
      fullName: institution?.fullName,
      title: title,
      subtitle: subtitle,
      listSubtitle: listSubtitle,
      iconKind: iconKind,
      detailPending: detailPending,
      updatedAt: nowMillis ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'stage': stage,
    'status': status,
    'internal_code': internalCode,
    'actor_cid_number': actorCidNumber,
    'execution_account_id': executionAccountId,
    'subject_cid_numbers': subjectCidNumbers,
    'display_year': displayYear,
    'display_seq_in_year': displaySeqInYear?.toString(),
    'cid_number': cidNumber,
    'full_name': fullName,
    'title': title,
    'subtitle': subtitle,
    'list_subtitle': listSubtitle,
    'icon_kind': iconKind,
    'updated_at': updatedAt,
    'cleanup_height': cleanupHeight?.toString(),
    if (detailPending) 'detail_pending': true,
    if (trackTallies.isNotEmpty) 'track_tallies': trackTallies,
  };

  static LocalProposalSummary? fromJsonString(
    String? raw, {
    required BigInt proposalId,
  }) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final kind = _toInt(decoded['kind']);
      final stage = _toInt(decoded['stage']);
      final status = _toInt(decoded['status']);
      final title = decoded['title']?.toString();
      final subtitle = decoded['subtitle']?.toString();
      final listSubtitle = decoded['list_subtitle']?.toString();
      final iconKind = decoded['icon_kind']?.toString();
      final updatedAt = _toInt(decoded['updated_at']);
      if (decoded.containsKey('proposal_id') ||
          kind == null ||
          stage == null ||
          status == null ||
          title == null ||
          subtitle == null ||
          listSubtitle == null ||
          iconKind == null ||
          updatedAt == null) {
        return null;
      }
      return LocalProposalSummary(
        proposalId: proposalId,
        kind: kind,
        stage: stage,
        status: status,
        internalCode: _toNullableString(decoded['internal_code']),
        actorCidNumber: _toNullableString(decoded['actor_cid_number']),
        executionAccountId: _toNullableString(decoded['execution_account_id']),
        subjectCidNumbers: _toStringList(decoded['subject_cid_numbers']),
        displayYear: _toInt(decoded['display_year']),
        displaySeqInYear: BigInt.tryParse(
          decoded['display_seq_in_year'].toString(),
        ),
        cidNumber: _toNullableString(decoded['cid_number']),
        fullName: _toNullableString(decoded['full_name']),
        title: title,
        subtitle: subtitle,
        listSubtitle: listSubtitle,
        iconKind: iconKind,
        updatedAt: updatedAt,
        detailPending: decoded['detail_pending'] == true,
        trackTallies:
            (decoded['track_tallies'] as Map<String, dynamic>?)?.map(
              (name, value) => MapEntry(name, value as int),
            ) ??
            const {},
        cleanupHeight: BigInt.tryParse(
          decoded['cleanup_height']?.toString() ?? '',
        ),
      );
    } catch (_) {
      return null;
    }
  }
}

String _statusLabel(int status) {
  switch (status) {
    case 0:
      return '投票中';
    case 1:
      return '已通过';
    case 2:
      return '已拒绝';
    case 3:
      return '已执行';
    case 4:
      return '执行失败';
    default:
      return '未知';
  }
}

String _kindLabel(int kind) {
  switch (kind) {
    case 0:
      return '内部投票';
    case 1:
      return '联合投票';
    default:
      return '';
  }
}

Uint8List? _executionAccount(String? accountId) {
  if (accountId == null) return null;
  try {
    return citizenAccountIdBytes(accountId);
  } on FormatException {
    return null;
  }
}

int? _toInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  return int.tryParse(value.toString());
}

String? _toNullableString(Object? value) {
  final text = value?.toString();
  if (text == null || text.isEmpty || text == 'null') return null;
  return text;
}

List<String> _toStringList(Object? value) {
  if (value is! List) return const [];
  return value
      .map((item) => item?.toString())
      .whereType<String>()
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

// 持久保存详情首屏快照和冻结票据，操作授权仍须查链。 / Save the snapshot of the first screen of the details and freeze the ticket for a long time, and the operation authorization still needs to check the chain.

/// 提案详情本地持久化读库。 / The local persistent reading library for the details of the proposal.
///
/// 这里保存的是详情页首屏展示快照，降低页面进入时对链上 storage / What is saved here is a snapshot displayed on the header screen of the details page, reducing the storage on the chain when the page enters.
/// 的同步等待；投票、执行和提交前复核仍必须重新读取链上真值。 / Synchronized waiting; voting, execution and pre-submission review still must re-read the true value on the chain.
class ProposalDetailLocalStore {
  ProposalDetailLocalStore._();

  static final ProposalDetailLocalStore instance = ProposalDetailLocalStore._();

  static const Duration activeTtl = Duration(seconds: 60);
  Future<ProposalDetailSnapshot?> read(String proposalKind, BigInt proposalId) {
    return UserIsar.instance.read((isar) async {
      final entity = await isar
          .collection<wallet_store.Proposal>()
          .filter()
          .proposalKindEqualTo(proposalKind)
          .proposalIdTextEqualTo(proposalId.toString())
          .findFirst();
      return entity == null
          ? null
          : ProposalDetailSnapshot.fromJsonString(
              entity.bodyData,
              proposalKind: entity.proposalKind,
              proposalId: entity.proposalId,
            );
    });
  }

  final _changes = StreamController<Set<BigInt>>.broadcast();
  Stream<Set<BigInt>> get changes => _changes.stream;
  void notifyFeedChanged(Set<BigInt> ids) =>
      _changes.add(Set.unmodifiable(ids));

  Future<void> put(ProposalDetailSnapshot snapshot) =>
      UserIsar.instance.writeTxn((isar) => putIn(isar, snapshot));

  Future<void> putIn(Isar isar, ProposalDetailSnapshot snapshot) async {
    final rows = isar.collection<wallet_store.Proposal>();
    final entity =
        await rows
            .filter()
            .proposalKindEqualTo(snapshot.proposalKind)
            .proposalIdTextEqualTo(snapshot.proposalId.toString())
            .findFirst() ??
        wallet_store.Proposal();
    entity
      ..proposalKind = snapshot.proposalKind
      ..proposalId = snapshot.proposalId
      ..bodyData = jsonEncode(snapshot.toJson());
    await rows.put(entity);
  }

  Future<ProposalDetailSnapshot?> readForFeed(BigInt id) async {
    return UserIsar.instance.read((isar) async {
      final row = await isar
          .collection<wallet_store.Proposal>()
          .filter()
          .proposalIdTextEqualTo(id.toString())
          .findFirst();
      return row == null
          ? null
          : ProposalDetailSnapshot.fromJsonString(
              row.bodyData,
              proposalKind: row.proposalKind,
              proposalId: id,
            );
    });
  }

  Future<void> clearAllForTest() async {
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<wallet_store.Proposal>().clear();
    });
  }
}

class ProposalDetailSnapshot {
  const ProposalDetailSnapshot({
    required this.proposalId,
    required this.proposalKind,
    required this.updatedAt,
    this.status,
    this.yesCount = 0,
    this.noCount = 0,
    this.threshold,
    this.admins = const [],
    this.adminVotes = const {},
    this.pendingPublicKeys = const [],
    this.detail = const {},
    this.extra = const {},
  });

  final BigInt proposalId;
  final String proposalKind;
  final int updatedAt;
  final int? status;
  final int yesCount;
  final int noCount;
  final int? threshold;
  final List<String> admins;
  final Map<String, bool?> adminVotes;
  final List<String> pendingPublicKeys;
  final Map<String, Object?> detail;
  final Map<String, Object?> extra;

  bool get isFinal => status != null && status != 0;

  bool isFresh(Duration ttl) {
    if (isFinal) return true;
    return DateTime.now().millisecondsSinceEpoch - updatedAt <
        ttl.inMilliseconds;
  }

  List<EligibleVoterTicket> get voterTickets {
    final rows = extra['voter_tickets'];
    if (rows is! List) return const [];
    return [
      for (final row in rows)
        if (row is Map<String, dynamic>)
          EligibleVoterTicket(
            voterAccountId: row['account_id'] as String?,
            personCid: row['person_cid'] as String?,
            cidNumber: row['cid_number'] as String?,
            voterRoleCode: row['role_code'] as String?,
            voterRoleName: row['role_name'] as String?,
          ),
    ];
  }

  /// 机构详情与事件增量复用同一票据序列化合同，人员CID和缺失钱包均原样保留。 / The serialized contract of the same bill is used for the details of the institution and the event increment, and the personnel CID and the missing wallet are kept as they are.
  static List<Map<String, Object?>> encodeTickets(
    Iterable<EligibleVoterTicket> tickets,
  ) => [
    for (final ticket in tickets)
      {
        'account_id': ticket.voterAccountId,
        'person_cid': ticket.personCid,
        'cid_number': ticket.cidNumber,
        'role_code': ticket.voterRoleCode,
        'role_name': ticket.voterRoleName,
      },
  ];

  /// 只更新事件影响的字段，保留已经落盘的业务正文。 / Only update the fields affected by the event, and keep the business body that has been dropped.
  ProposalDetailSnapshot withState(
    ProposalMeta meta, {
    ({int yes, int no})? tally,
    ({int yes, int no})? referendum,
    ({bool? result, ({int yes, int no}) tally})? institution,
    List<String>? eligibleAccounts,
    Map<String, bool?>? votes,
    List<EligibleVoterTicket>? tickets,
    int? thresholdSnapshot,
  }) {
    return ProposalDetailSnapshot(
      proposalId: proposalId,
      proposalKind: proposalKind,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: meta.status,
      yesCount: tally?.yes ?? yesCount,
      noCount: tally?.no ?? noCount,
      threshold: thresholdSnapshot ?? threshold,
      admins: eligibleAccounts ?? admins,
      adminVotes: votes ?? adminVotes,
      pendingPublicKeys: pendingPublicKeys,
      detail: detail,
      extra: {
        ...extra,
        if (tickets != null) 'voter_tickets': encodeTickets(tickets),
        'meta_status': meta.status,
        'meta_stage': meta.stage,
        if (tally != null && proposalKind == 'runtime_upgrade') ...{
          'joint_yes': tally.yes,
          'joint_no': tally.no,
        },
        if (referendum != null) ...{
          'referendum_yes': referendum.yes,
          'referendum_no': referendum.no,
        },
        if (institution != null) ...{
          'institution_vote': institution.result,
          'institution_yes': institution.tally.yes,
          'institution_no': institution.tally.no,
        },
      },
    );
  }

  static ProposalDetailSnapshot? fromProposal(ProposalWithDetail proposal) {
    final meta = proposal.meta;
    final upgrade = proposal.runtimeUpgradeDetail;
    final business = proposal.businessDetails;
    final transfer = business[MultisigTransferProposalDetailKeys.transfer];
    final fund = business[MultisigTransferProposalDetailKeys.safetyFund];
    final sweep = business[MultisigTransferProposalDetailKeys.sweep];
    final String kind;
    final Map<String, Object?> detail;
    if (upgrade != null) {
      kind = 'runtime_upgrade';
      detail = {
        'actor_cid_number': upgrade.actorCidNumber,
        'proposer': upgrade.proposer,
        'reason': upgrade.reason,
        'code_hash_hex': upgrade.codeHashHex,
        'expected_pow_params_hash_hex': upgrade.expectedPowParamsHashHex,
        'params_version': upgrade.paramsVersion,
        'algorithm_version': upgrade.algorithmVersion,
        'target_block_time_ms': upgrade.targetBlockTimeMs,
        'adjustment_interval': upgrade.adjustmentInterval,
        'max_adjust_up_factor': upgrade.maxAdjustUpFactor,
        'max_adjust_down_divisor': upgrade.maxAdjustDownDivisor,
      };
    } else if (transfer is TransferProposalInfo) {
      kind = 'transfer';
      detail = {
        'kind': kind,
        'actor_cid_number': transfer.actorCidNumber,
        'funding_account_id': citizenAccountIdFromBytes(
          transfer.fundingAccountId,
        ),
        'beneficiary': transfer.beneficiary,
        'amount_fen': transfer.amountFen.toString(),
        'remark': transfer.remark,
        'proposer': transfer.proposer,
        'status': transfer.status,
      };
    } else if (fund is SafetyFundProposalInfo) {
      kind = 'safety_fund';
      detail = {
        'kind': kind,
        'actor_cid_number': fund.actorCidNumber,
        'institution_account_id': citizenAccountIdFromBytes(
          fund.institutionAccountId,
        ),
        'beneficiary': fund.beneficiary,
        'amount_fen': fund.amountFen.toString(),
        'remark': fund.remark,
        'proposer': fund.proposer,
        'status': fund.status,
      };
    } else if (sweep is SweepProposalInfo) {
      kind = 'sweep';
      detail = {
        'kind': kind,
        'actor_cid_number': sweep.actorCidNumber,
        'institution_account_id': citizenAccountIdFromBytes(
          sweep.institutionAccountId,
        ),
        'amount_fen': sweep.amountFen.toString(),
        'proposer': sweep.proposer,
        'status': sweep.status,
      };
    } else {
      return null;
    }
    return ProposalDetailSnapshot(
      proposalId: meta.proposalId,
      proposalKind: kind,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: meta.status,
      detail: detail,
      extra: {
        'meta_kind': meta.kind,
        'meta_stage': meta.stage,
        'meta_status': meta.status,
        'meta_internal_code': meta.internalCode,
        'meta_subject_cid_numbers': meta.subjectCidNumbers,
        'meta_actor_cid_number': meta.actorCidNumber,
        'meta_execution_account_id': meta.executionAccountId == null
            ? null
            : citizenAccountIdFromBytes(meta.executionAccountId!),
      },
    );
  }

  Map<String, Object?> toJson() => {
    'updated_at': updatedAt,
    'status': status,
    'yes_count': yesCount,
    'no_count': noCount,
    'threshold': threshold,
    'admins': admins,
    'admin_votes': adminVotes.map((key, value) => MapEntry(key, value)),
    'pending_public_keys': pendingPublicKeys,
    'detail': detail,
    'extra': extra,
  };

  static ProposalDetailSnapshot? fromJsonString(
    String? raw, {
    required String proposalKind,
    required BigInt proposalId,
  }) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final updatedAt = _toInt(decoded['updated_at']);
      if (decoded.containsKey('proposal_id') ||
          decoded.containsKey('proposal_kind') ||
          proposalKind.isEmpty ||
          updatedAt == null) {
        return null;
      }
      final extra = _objectMap(decoded['extra']);
      final tickets = extra['voter_tickets'];
      if (tickets != null) {
        if (tickets is! List) return null;
        for (final row in tickets) {
          if (row is! Map<String, dynamic>) return null;
          final institution = row['cid_number'];
          final role = row['role_code'];
          final person = row['person_cid'];
          final account = row['account_id'];
          if (institution != null || role != null) {
            if (institution is! String ||
                institution.isEmpty ||
                role is! String ||
                role.isEmpty ||
                person is! String ||
                person.isEmpty ||
                (account != null && account is! String)) {
              return null;
            }
          } else if (account is! String || account.isEmpty || person != null) {
            return null;
          }
        }
      }
      return ProposalDetailSnapshot(
        proposalId: proposalId,
        proposalKind: proposalKind,
        updatedAt: updatedAt,
        status: _toInt(decoded['status']),
        yesCount: _toInt(decoded['yes_count']) ?? 0,
        noCount: _toInt(decoded['no_count']) ?? 0,
        threshold: _toInt(decoded['threshold']),
        admins: _stringList(decoded['admins']),
        adminVotes: _voteMap(decoded['admin_votes']),
        pendingPublicKeys: _stringList(decoded['pending_public_keys']),
        detail: _objectMap(decoded['detail']),
        extra: extra,
      );
    } catch (_) {
      return null;
    }
  }

  static int? _toInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    return int.tryParse(value.toString());
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return value
        .map((item) => item.toString().toLowerCase())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static Map<String, bool?> _voteMap(Object? value) {
    if (value is! Map) return const {};
    final result = <String, bool?>{};
    for (final entry in value.entries) {
      // 岗位票据键区分CID/岗位码大小写，禁止按地址规则改写。 / The position ticket key distinguishes the case of CID/job code, and it is forbidden to rewrite according to the address rules.
      final key = entry.key.toString();
      if (key.isEmpty) continue;
      final raw = entry.value;
      if (raw is bool) {
        result[key] = raw;
      } else if (raw == null) {
        result[key] = null;
      } else if (raw.toString() == 'true') {
        result[key] = true;
      } else if (raw.toString() == 'false') {
        result[key] = false;
      }
    }
    return result;
  }

  static Map<String, Object?> _objectMap(Object? value) {
    if (value is! Map) return const {};
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
}

// 统一展示提案标题、展示号、计票进度、投票动作和状态。 / Uniformly display the title of the proposal, the display number, the progress of vote counting, the voting action and the status.

/// 所有提案列表的统一首行：主体名称在左、编号在右，均单行限宽。 / The unified first line of all proposal lists: the main name is on the left, the number is on the right, and the width of a single line is limited.
/// 个人多签只截取展示名称的前6个可见字符，不修改原账户名称。 / Personal multi-sign only intercepts the first 6 visible characters of the display name, and does not modify the original account name.
class ProposalCardHeader extends StatelessWidget {
  const ProposalCardHeader({
    super.key,
    required this.subjectName,
    required this.proposalNumber,
  });

  final String? subjectName;
  final String proposalNumber;

  @override
  Widget build(BuildContext context) {
    final original = subjectName?.trim() ?? '';
    final name = original;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          if (name.isNotEmpty) ...[
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.6),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaledValue(6),
                  vertical: 1,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
                ),
                child: Text(
                  name,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(10),
                    color: AppTheme.primary,
                  ),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(8)),
          ],
          Expanded(
            child: Text(
              proposalNumber,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(15),
                fontWeight: FontWeight.w600,
                color: AppTheme.primary,
              ),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

// ──── 投票进度组件 ──── / ──── Voting progress component ────

/// 提案投票进度条（赞成/反对计数 + 阈值 + 进度条）。 / Proposal voting progress bar (yes/no count + threshold + progress bar).
class ProposalVoteProgress extends StatelessWidget {
  const ProposalVoteProgress({
    super.key,
    required this.yesCount,
    required this.noCount,
    required this.threshold,
  });

  final int yesCount;
  final int noCount;
  final int threshold;

  @override
  Widget build(BuildContext context) {
    final progress = threshold > 0
        ? (yesCount / threshold).clamp(0.0, 1.0)
        : 0.0;

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              Language.of(context).uiVotingProgress,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 16),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(6)),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: AppLayout.scaled(context, 10),
                backgroundColor: AppTheme.border,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppTheme.primary,
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 8)),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  Language.of(context).uiUpvoteVotesThreshold(
                    (yesCount).toString(),
                    (threshold).toString(),
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 14),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
                Text(
                  Language.of(context).uiVoteAgainst((noCount).toString()),
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 13),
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
}

// ──── 合格选民投票明细组件 ──── / ──—— Qualified voter voting details component ────

/// 提案创建时合格选民的投票明细列表（编号地址 + 投票状态标签）。 / Detailed list of voting of qualified voters at the time of proposal creation (numbered address + voting status label).
class ProposalAdminVoteList extends StatelessWidget {
  const ProposalAdminVoteList({
    super.key,
    required this.admins,
    required this.adminVotes,
    required this.pendingPublicKeys,
    this.voterTickets = const [],
    this.proposerCc58,
  });

  /// 合格选民公钥列表（小写 hex，不含 0x）。 / List of public keys of qualified voters (in lowercase hex, excluding 0x).
  final List<String> admins;

  /// 机构岗位票据；非空时逐票据展示，同一钱包多个岗位各占一行。 / Institutional position bills; non-empty time bill-by-ticket display, multiple positions in the same wallet occupy one line each.
  final List<EligibleVoterTicket> voterTickets;

  /// 投票记录：publicKey → true(赞成) / false(反对) / null(未投票)。 / Voting record: publicKey → true (yes) / false (against) / null (not voted).
  final Map<String, bool?> adminVotes;

  /// 已提交但尚未上链确认的选民公钥集合。 / A collection of voters' public keys that have been submitted but not confirmed on the chain.
  final Set<String> pendingPublicKeys;

  /// 发起人的 CC58 地址（可选，用于显示"发起人"徽章）。 / CC58 address of the promoter (optional, used to display the "initiator" badge).
  final String? proposerCc58;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: AppLayout.scaled(context, 8)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                Language.of(context).uiDetailsOfEligibleVoting(
                  (voterTickets.isEmpty ? admins.length : voterTickets.length)
                      .toString(),
                ),
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 16),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.primary,
                ),
              ),
            ),
            const Divider(),
            ...List.generate(
              voterTickets.isEmpty ? admins.length : voterTickets.length,
              (index) {
                final ticket = voterTickets.isEmpty
                    ? null
                    : voterTickets[index];
                final accountId = ticket == null
                    ? admins[index]
                    : ticket.voterAccountId;
                final ticketKey = ticket?.ticketKey ?? accountId!;
                final vote = adminVotes[ticketKey];
                final cc58 = accountId == null
                    ? null
                    : citizenCc58FromAccountId(
                        context.read<CitizenNetwork>(),
                        accountId,
                      );
                final isProposer = proposerCc58 != null && proposerCc58 == cc58;

                return ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    radius: AppLayout.scaled(context, 16),
                    backgroundColor: AppTheme.primary.withValues(alpha: 0.08),
                    child: Text(
                      '${index + 1}',
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primary,
                      ),
                    ),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          ticket?.personCid ??
                              (cc58 == null ? '未绑定钱包' : _truncateAddress(cc58)),
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 13),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (ticket?.voterRoleCode != null) ...[
                        SizedBox(width: AppLayout.scaled(context, 6)),
                        Text(
                          ticket!.voterRoleName ?? '—',
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 10),
                            color: AppTheme.textTertiary,
                          ),
                        ),
                      ],
                      if (isProposer) ...[
                        SizedBox(width: AppLayout.scaled(context, 6)),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: AppLayout.scaled(context, 6),
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.warning.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(
                              AppLayout.scaledValue(8),
                            ),
                          ),
                          child: Text(
                            Language.of(context).uiInitiator,
                            style: TextStyle(
                              fontSize: AppLayout.scaled(context, 10),
                              fontWeight: FontWeight.w600,
                              color: AppTheme.warning,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: ticket?.isInstitution == true
                      ? Text(
                          cc58 == null
                              ? Language.of(context).signingUnavailableNoValid
                              : _truncateAddress(cc58),
                          maxLines: cc58 == null ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : null,
                  trailing: _buildVoteStatusChip(context, vote, ticketKey),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoteStatusChip(
    BuildContext context,
    bool? vote,
    String publicKey,
  ) {
    if (vote == true) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(8),
          vertical: AppLayout.scaledValue(2),
        ),
        decoration: BoxDecoration(
          color: AppTheme.success.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
        ),
        child: Text(
          Language.of(context).inFavor,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(12),
            fontWeight: FontWeight.w600,
            color: AppTheme.success,
          ),
        ),
      );
    } else if (vote == false) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(8),
          vertical: AppLayout.scaledValue(2),
        ),
        decoration: BoxDecoration(
          color: AppTheme.danger.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
        ),
        child: Text(
          Language.of(context).against,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(12),
            fontWeight: FontWeight.w600,
            color: AppTheme.danger,
          ),
        ),
      );
    } else if (pendingPublicKeys.contains(publicKey)) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(8),
          vertical: AppLayout.scaledValue(2),
        ),
        decoration: BoxDecoration(
          color: AppTheme.warning.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: AppLayout.scaledValue(10),
              height: AppLayout.scaledValue(10),
              child: const CircularProgressIndicator(
                strokeWidth: 1.5,
                color: AppTheme.warning,
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(4)),
            Text(
              Language.of(context).voting,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12),
                fontWeight: FontWeight.w600,
                color: AppTheme.warning,
              ),
            ),
          ],
        ),
      );
    } else {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(8),
          vertical: AppLayout.scaledValue(2),
        ),
        decoration: BoxDecoration(
          color: AppTheme.textTertiary.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
        ),
        child: Text(
          Language.of(context).notVoted,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(12),
            fontWeight: FontWeight.w500,
            color: AppTheme.textTertiary,
          ),
        ),
      );
    }
  }
}

// ──── 底部投票操作组件 ──── / ──── Bottom voting operation component ────

/// 底部投票操作栏（钱包选择 + 赞成/反对按钮）。 / The voting operation bar at the bottom (wallet selection + yes/no button).
///
/// 通过 [onVote] 回调通知父页面投票意向，父页面自行处理确认对话框和提交逻辑。 / Notify the voting intention of the parent page through [onVote] callback, and the parent page handles the confirmation dialog box and submission logic by itself.
class ProposalVoteActions extends StatelessWidget {
  const ProposalVoteActions({
    super.key,
    required this.votableWallets,
    required this.selectedWallet,
    required this.submitting,
    required this.canVote,
    required this.allVoted,
    required this.onWalletChanged,
    required this.onVote,
  });

  final List<CitizenWalletStateAccount> votableWallets;
  final CitizenWalletStateAccount? selectedWallet;
  final bool submitting;
  final bool canVote;
  final bool allVoted;
  final ValueChanged<CitizenWalletStateAccount?> onWalletChanged;

  /// 投票回调：true=赞成，false=反对。 / Vote back: true = yes, false = against.
  final ValueChanged<bool> onVote;

  @override
  Widget build(BuildContext context) {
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
            blurRadius: AppLayout.scaled(context, 8),
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 多管理员时显示钱包选择器 / Display the wallet selector when there are multiple administrators
          if (votableWallets.length > 1)
            Padding(
              padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 10)),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 12),
                ),
                decoration: BoxDecoration(
                  color: AppTheme.success.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
                  border: Border.all(
                    color: AppTheme.success.withValues(alpha: 0.2),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    value: selectedWallet?.walletIndex,
                    isExpanded: true,
                    icon: const Icon(
                      Icons.arrow_drop_down,
                      color: AppTheme.primary,
                    ),
                    items: votableWallets.map((w) {
                      return DropdownMenuItem<int>(
                        value: w.walletIndex,
                        child: Row(
                          children: [
                            Icon(
                              Icons.verified_user,
                              size: AppLayout.scaled(context, 14),
                              color: AppTheme.success,
                            ),
                            SizedBox(width: AppLayout.scaled(context, 6)),
                            Expanded(
                              child: Text(
                                _truncateWalletAddress(w.cc58Address),
                                style: TextStyle(
                                  fontSize: AppLayout.scaled(context, 13),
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
                      final wallet = votableWallets.firstWhere(
                        (w) => w.walletIndex == index,
                      );
                      onWalletChanged(wallet);
                    },
                  ),
                ),
              ),
            ),
          if (allVoted)
            Padding(
              padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 10)),
              child: Text(
                Language.of(context).uiAllQualifiedVotingWallets,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 13),
                  color: AppTheme.textTertiary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: (submitting || !canVote)
                      ? null
                      : () => onVote(false),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: canVote
                        ? AppTheme.danger
                        : AppTheme.border,
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaled(context, 14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                    elevation: 0,
                  ),
                  child: submitting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 20),
                          height: AppLayout.scaled(context, 20),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          Language.of(context).uiObject,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 16),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 16)),
              Expanded(
                child: ElevatedButton(
                  onPressed: (submitting || !canVote)
                      ? null
                      : () => onVote(true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.success,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppTheme.success.withValues(
                      alpha: 0.25,
                    ),
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaled(context, 14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                    elevation: 0,
                  ),
                  child: submitting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 20),
                          height: AppLayout.scaled(context, 20),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          Language.of(context).uiAgree,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 16),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _truncateWalletAddress(String address) {
    if (address.length <= 16) return address;
    return '${address.substring(0, 8)}...${address.substring(address.length - 8)}';
  }
}

// ──── 状态徽章组件 ──── / ──── Status badge component ────

/// 提案状态徽章（投票中/已通过/已拒绝/已执行）。 / Proposal status badge (voting/passed/rejected/executed).
class ProposalStatusBadge extends StatelessWidget {
  const ProposalStatusBadge({
    super.key,
    required this.status,
    required this.proposalId,
  });

  final int? status;
  final BigInt proposalId;

  @override
  Widget build(BuildContext context) {
    final color = AppTheme.proposalStatusColor(status ?? -1);
    final label = _statusLabel(status);

    return Row(
      children: [
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 12),
            vertical: AppLayout.scaled(context, 6),
          ),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(20)),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                status == 0
                    ? Icons.how_to_vote
                    : status == 1
                    ? Icons.check_circle
                    : status == 2
                    ? Icons.cancel
                    : status == 3
                    ? Icons.check_circle
                    : status == 4
                    ? Icons.error_outline
                    : Icons.error,
                size: AppLayout.scaled(context, 16),
                color: color,
              ),
              SizedBox(width: AppLayout.scaled(context, 4)),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
        const Spacer(),
        Text(
          Language.of(context).uiProposal((proposalId).toString()),
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 13),
            color: AppTheme.textTertiary,
          ),
        ),
      ],
    );
  }

  static String _statusLabel(int? status) {
    switch (status) {
      case 0:
        return '投票中';
      case 1:
        return '已通过';
      case 2:
        return '已拒绝';
      case 3:
        return '已执行';
      case 4:
        return '执行失败';
      default:
        return '未知';
    }
  }
}

// ──── 共享工具 ──── / ──── Sharing tools ────

String _truncateAddress(String address) {
  if (address.length <= 14) return address;
  return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
}

// 读取统一内部投票票据、计票及准确主体资格。 / Read the unified internal voting bills, vote counting and accurate subject qualifications.

/// InternalVote 通用查询服务。 / InternalVote general query service.
///
/// 内部投票记录属于投票引擎通用状态，不放进具体业务模块， / The internal voting record belongs to the general state of the voting engine and is not included in the specific business module.
/// 避免 proposal 共享层依赖业务 service。 / Avoid the proposal sharing layer relying on business service.
class InternalVoteQueryService {
  InternalVoteQueryService({
    CitizenSdk? chain,
    CitizenBlockRef? block,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
  }) : _block = block,
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;

  final CitizenBlockRef? _block;

  /// 查询某管理员对某提案的投票记录。null=未投票，true=赞成，false=反对。 / Check the voting record of an administrator on a proposal. Null = no vote, true = yes, false = no.
  Future<bool?> fetchAdminVote(BigInt proposalId, String accountId) async {
    final data = await readVoteFields(_ticketVoteFields(proposalId, accountId));
    return decodeVote(data);
  }

  /// 查询一张机构岗位票据；CID、岗位码、钱包三者共同确定唯一票。 / Query an institutional post ticket; CID, job code and wallet jointly determine the only ticket.
  Future<bool?> fetchInstitutionTicketVote(
    BigInt proposalId,
    String cidNumber,
    String voterRoleCode,
    String personCid,
  ) async {
    final data = await readVoteFields(
      _ticketVoteFields(
        proposalId,
        personCid,
        cidNumber: cidNumber,
        voterRoleCode: voterRoleCode,
      ),
    );
    return decodeVote(data);
  }

  /// 批量查询管理员投票记录。 / Batch query the administrator's voting record.
  ///
  /// 详情页和红点判断不能再按管理员逐条 RPC；这里统一拼好 / The details page and the red dot judgment can no longer be RPC according to the administrator; it is spelled uniformly here.
  /// `InternalVotesByTicket` 的个人票据 storage key 后分块读取。 / The personal ticket storage key of `InternalVotesByTicket` is read in blocks.
  Future<Map<String, bool?>> fetchAdminVotesBatch(
    BigInt proposalId,
    Iterable<String> accountIds,
  ) async {
    final keyByAccountId = <String, List<Object>>{};
    for (final accountId in accountIds) {
      final normalizedAccountId = _requireAccountId(accountId);
      keyByAccountId[normalizedAccountId] = _ticketVoteFields(
        proposalId,
        normalizedAccountId,
      );
    }
    if (keyByAccountId.isEmpty) return const {};

    final values = await readVoteFieldsBatch(keyByAccountId.values.toList());
    return {
      for (var index = 0; index < keyByAccountId.length; index++)
        keyByAccountId.keys.elementAt(index): decodeVote(values[index]),
    };
  }

  /// 批量查询完整票据；返回键为 [EligibleVoterTicket.ticketKey]。 / Batch query the complete ticket; the return key is [EligibleVoterTicket.ticketKey].
  Future<Map<String, bool?>> fetchTicketVotesBatch(
    BigInt proposalId,
    Iterable<EligibleVoterTicket> tickets,
  ) async {
    final storageByTicket = <String, List<Object>>{};
    for (final ticket in tickets) {
      storageByTicket[ticket.ticketKey] = _ticketVoteFields(
        proposalId,
        ticket.isInstitution ? ticket.personCid! : ticket.voterAccountId!,
        cidNumber: ticket.cidNumber,
        voterRoleCode: ticket.voterRoleCode,
      );
    }
    final values = await readVoteFieldsBatch(storageByTicket.values.toList());
    return {
      for (var index = 0; index < storageByTicket.length; index++)
        storageByTicket.keys.elementAt(index): decodeVote(values[index]),
    };
  }

  /// 跨提案批量查询内部投票:输入 `{proposal_id: [account_id]}`,一次链查返回 / Cross-proposal batch query internal voting: enter `{proposal_id: [account_id]}`, and return a chain check
  /// `{proposal_id: {account_id: vote?}}`。
  ///
  /// (批量读取与快照):公民-提案列表原来每个提案各发一次批量 RPC(P 个提案 / (Batch Reading and Snapshot): Citizen-Proposal List Originally, each proposal issued a batch RPC (P proposals
  /// = P 次往返),这里把所有 (proposal_id, admin) 的 storage key 一次拼齐、单次 / = P round trips), here all (proposal_id, admin) storage keys are put together at once, once
  /// 分块读取,P 次往返降为 1 次。 / Block reading, P round trips are reduced to 1 time.
  Future<Map<BigInt, Map<String, bool?>>> fetchAdminVotesForProposals(
    Map<BigInt, List<String>> accountIdsByProposal,
  ) async {
    final keys = <List<Object>>[];
    final coordinates = <({BigInt pid, String accountId})>[];
    for (final entry in accountIdsByProposal.entries) {
      for (final accountId in entry.value) {
        final normalizedAccountId = _requireAccountId(accountId);
        keys.add(_ticketVoteFields(entry.key, normalizedAccountId));
        coordinates.add((pid: entry.key, accountId: normalizedAccountId));
      }
    }
    if (keys.isEmpty) return const {};
    final values = await readVoteFieldsBatch(keys);
    final result = <BigInt, Map<String, bool?>>{};
    for (var index = 0; index < coordinates.length; index++) {
      final coord = coordinates[index];
      (result[coord.pid] ??= <String, bool?>{})[coord.accountId] = decodeVote(
        values[index],
      );
    }
    return result;
  }

  /// 跨提案批量查询完整票据；机构岗位票据和个人票据共用一次分块读取。 / Cross-proposal batch query of complete bills; institutional post bills and personal bills share a block reading.
  Future<Map<BigInt, Map<String, bool?>>> fetchTicketVotesForProposals(
    Map<BigInt, List<EligibleVoterTicket>> ticketsByProposal,
  ) async {
    final keys = <List<Object>>[];
    final coordinates = <({BigInt pid, String ticketKey})>[];
    for (final entry in ticketsByProposal.entries) {
      for (final ticket in entry.value) {
        final storageKey = _ticketVoteFields(
          entry.key,
          ticket.isInstitution ? ticket.personCid! : ticket.voterAccountId!,
          cidNumber: ticket.cidNumber,
          voterRoleCode: ticket.voterRoleCode,
        );
        keys.add(storageKey);
        coordinates.add((pid: entry.key, ticketKey: ticket.ticketKey));
      }
    }
    if (keys.isEmpty) return const {};
    final values = await readVoteFieldsBatch(keys);
    final result = <BigInt, Map<String, bool?>>{};
    for (var index = 0; index < coordinates.length; index++) {
      final coord = coordinates[index];
      (result[coord.pid] ??= <String, bool?>{})[coord.ticketKey] = decodeVote(
        values[index],
      );
    }
    return result;
  }

  List<Object> _ticketVoteFields(
    BigInt proposalId,
    String accountId, {
    String? cidNumber,
    String? voterRoleCode,
  }) {
    if (proposalId.isNegative) throw ArgumentError('proposal_id不得为负');
    final CitizenScaleVariant ticket;
    if (cidNumber == null && voterRoleCode == null) {
      ticket = (
        variant: 'Personal',
        fields: [citizenAccountIdBytes(accountId)],
      );
    } else if (cidNumber != null && voterRoleCode != null) {
      if (!InstitutionRoleStorageCodec.isPersonCid(accountId)) {
        throw ArgumentError('机构票据必须使用人员CID');
      }
      ticket = (
        variant: 'Institution',
        fields: [
          [
            [
              _boundedText(cidNumber, 32, 'cid_number'),
              _boundedText(voterRoleCode, 64, 'voter_role_code'),
            ],
            _boundedText(accountId, 32, 'person_cid'),
          ],
        ],
      );
    } else {
      throw ArgumentError('机构票据查询必须同时提供 cid_number 和 voter_role_code');
    }
    return [proposalId, ticket];
  }

  Future<CitizenRuntimeContext> _finalizedRuntime() async {
    final finalized = _block ?? await _getFinalizedHead();
    if (finalized.finality != CitizenBlockFinality.finalized) {
      throw StateError('投票查询需要finalized块');
    }
    return _getRuntimeContext(finalized);
  }

  Future<Uint8List?> readVoteFields(List<Object> fields) async {
    final runtime = await _finalizedRuntime();
    return _getStorage(
      runtime.block,
      runtime.storageKey('InternalVote', 'InternalVotesByTicket', fields),
    );
  }

  Future<List<Uint8List?>> readVoteFieldsBatch(
    List<List<Object>> fields,
  ) async {
    if (fields.isEmpty) return const <Uint8List?>[];
    final runtime = await _finalizedRuntime();
    final keys = [
      for (final key in fields)
        runtime.storageKey('InternalVote', 'InternalVotesByTicket', key),
    ];
    final result = <Uint8List?>[];
    for (var offset = 0; offset < keys.length; offset += 100) {
      final end = (offset + 100).clamp(0, keys.length);
      final values = await _getStorageBatch(
        runtime.block,
        keys.sublist(offset, end),
      );
      if (values.length != end - offset) {
        throw const FormatException('投票批量响应数量不符');
      }
      result.addAll(values);
    }
    return result;
  }

  bool? decodeVote(Uint8List? data) {
    if (data == null) return null;
    if (data.length != 1 || (data[0] != 0 && data[0] != 1)) {
      throw const FormatException('InternalVotesByTicket 必须是严格的 SCALE bool');
    }
    return data[0] == 1;
  }

  Uint8List _boundedText(String value, int maxBytes, String field) {
    final bytes = Uint8List.fromList(utf8.encode(value));
    if (value != value.trim() || bytes.isEmpty || bytes.length > maxBytes) {
      throw ArgumentError('$field 长度不合法');
    }
    return bytes;
  }

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }
}

// 编码并执行统一内部投票，核对当前签名人和准确执行事件。 / Code and execute unified internal voting, check the current signatories and accurately execute events.

/// 投票引擎统一投票入口服务。 / Voting engine unified voting entrance service.
///
/// - 所有业务 pallet(admins_change / resolution_destroy / / - All business pallet(admins_change / resolution_destroy /
///   grandpakey_change / institution_multisig / transaction 业务)的 / grandpakey_change / institution_multisig / transaction business)
///   管理员一人一票一律走 / The administrator will leave with one vote.
///   `InternalVote::cast(proposal_id, ticket_claim, approve)` 一条路径。 / `InternalVote::cast(proposal_id, ticket_claim, approve)` a path.
/// - 业务 service(InstitutionChainService 等) / - Business service (InstitutionChainService, etc.)
///   只负责发起提案(propose_X)；执行重试统一走 VotingEngine.retry_passed_proposal, / Only responsible for initiating the proposal (propose_X); execute the unified retry VotingEngine.retry_passed_proposal,
///   投票动作统一 / Unification of voting action
///   委托本服务,避免多处构造相同的 call。 / Entrust this service to avoid constructing the same call in multiple places.
///
/// Runtime 位置: `pallet_index=20, call_index=0`(InternalVote sub-pallet)。 / Runtime location: `pallet_index=20, call_index=0`(InternalVote sub-pallet).
/// Call 编码: `[0x14][0x00][proposal_id:u128_le][ticket_claim][approve:bool]`。 / Call code: `[0x14][0x00][proposal_id:u128_le][ticket_claim][approve:bool]`.
class InternalVoteService {
  InternalVoteService({
    CitizenSdk? chain,
    ProposalQueryService Function(CitizenBlockRef block)? queryFactory,
    CitizenSdk? transactions,
    CitizenCallBuilder? buildCall,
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
  }) : _buildCall =
           buildCall ??
           transactions?.buildCall ??
           chain?.buildCall ??
           ((pallet, method, fields) => throw StateError('未配置buildCall')),
       _queryFactory =
           queryFactory ??
           ((block) => ProposalQueryService(chain: chain, block: block)),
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

  final ProposalQueryService Function(CitizenBlockRef block) _queryFactory;

  // ──── 常量 ──── / ──── Constant ────

  /// InternalVote子模块的运行时模块索引为20。 / InternalVote sub-pallet。runtime pallet_index=20。
  static const int internalVotePallet = PalletRegistry.internalVotePallet;

  /// InternalVote::cast的调用索引为0。 / InternalVote::cast call_index=0。
  static const int internalVoteCallIndex = PalletRegistry.internalVoteCastCall;

  // ──── 公开 API ──── / ──── Public API ────

  /// 提交 `InternalVote::cast(proposal_id, ticket_claim, approve)` extrinsic(pallet 20.0)。 / Submit `InternalVote::cast(proposal_id, ticket_claim, approve)` extrinsic(pallet 20.0).
  ///
  /// 投票提交必须等待交易进入区块。tx_hash 只代表交易已提交， / The voting submission must wait for the transaction to enter the block. tx_hash only means that the transaction has been submitted,
  /// 不能代表 runtime 已执行 `InternalVote::cast`。 / It cannot mean that runtime has executed `InternalVote::cast`.
  ///
  /// 返回交易哈希、runtime nonce 和最终执行块哈希。业务模块无需感知提案所属 / Return transaction hash, runtime nonce and final execution block hash. The business module does not need to perceive the affiliation of the proposal.
  /// pallet/MODULE_TAG，投票引擎会按 ProposalData 前缀自动分派到对应 / pallet/MODULE_TAG, the voting engine will automatically assign to the corresponding according to the ProposalData prefix.
  /// `InternalVoteExecutor`；本次写入以同一 finalized 执行的准确事件证明，展示查询仍读取投票引擎 storage。 / `InternalVoteExecutor`; This write is an accurate event certificate executed by the same finalized, showing that the query still reads the voting engine storage.
  Future<({String txHash, int usedNonce, String blockHash})> submit({
    required BigInt proposalId,
    required bool approve,
    String? actorCidNumber,
    String? voterRoleCode,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (signerPublicKey.length != 32) throw ArgumentError('签名公钥必须为32字节');
    if ((actorCidNumber == null) != (voterRoleCode == null)) {
      throw ArgumentError('机构CID与岗位码必须同时提供');
    }
    if (actorCidNumber != null &&
        (actorCidNumber != actorCidNumber.trim() ||
            utf8.encode(actorCidNumber).isEmpty ||
            utf8.encode(actorCidNumber).length > 32)) {
      throw ArgumentError('机构CID长度必须为1..32字节');
    }
    final callData = await buildCallData(
      buildCall: _buildCall,
      proposalId: proposalId,
      voterRoleCode: voterRoleCode,
      approve: approve,
    );
    final result = await _executeFinalized(
      callData: callData,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmRuntimeVote(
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

  static Future<Uint8List> buildCallData({
    required CitizenCallBuilder buildCall,
    required BigInt proposalId,
    String? voterRoleCode,
    required bool approve,
  }) {
    if (proposalId.isNegative) throw ArgumentError('proposal_id不得为负');
    final CitizenScaleVariant ticket;
    if (voterRoleCode == null) {
      ticket = (variant: 'Personal', fields: const []);
    } else {
      final bytes = Uint8List.fromList(utf8.encode(voterRoleCode));
      if (voterRoleCode != voterRoleCode.trim() ||
          bytes.isEmpty ||
          bytes.length > 64) {
        throw ArgumentError('voter_role_code 超过 64 字节');
      }
      ticket = (variant: 'InstitutionRole', fields: [bytes]);
    }
    return buildCall('InternalVote', 'cast', [proposalId, ticket, approve]);
  }

  // ──── 内部：签名提交 ──── / ──── Internal: Signature Submission ────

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
    if (completed == null) throw StateError('投票签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null ||
        completed.execution!.status != CitizenExecutionStatus.success ||
        completed.execution!.block.finality != CitizenBlockFinality.finalized) {
      throw StateError(completed.poolRejectionReason ?? '投票交易执行失败');
    }
    return (
      txHash: '0x${_hexEncode(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
      execution: completed.execution!,
    );
  }

  /// runtime 事件中的 who 是当前签名账户；历史票据的 canonical 账户可能不同。 / The who in the runtime event is the current signature account; the canonical account of the historical bill may be different.
  /// 只接受本次 finalized 交易的唯一投票事件，不用当前公钥猜历史 storage 主键。 / Only accept the only voting event of this finalized transaction, and do not use the current public key to guess the historical storage primary key.
  Future<void> _confirmRuntimeVote({
    required BigInt proposalId,
    required CitizenExecution execution,
    required String? actorCidNumber,
    required String? voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
  }) async {
    final query = _queryFactory(execution.block);
    final events = await query.fetchExecutionEvents(execution);
    final matches = events
        .where(
          (event) =>
              event.pallet == 'InternalVote' &&
              event.name == 'InternalVoteCast',
        )
        .toList();
    if (matches.length != 1) throw StateError('执行块缺少唯一的本次内部投票事件');
    final event = matches.single;
    final fields = event.fields as Map<String, Object?>;
    if (event.fieldUnsigned('proposal_id') != proposalId ||
        fields['approve'] != approve ||
        _hexEncode(event.fieldBytes('who')) != _hexEncode(signerPublicKey) ||
        !ProposalQueryService.eventOptionalText(
          fields['voter_role_code'],
          voterRoleCode,
        )) {
      throw StateError('内部投票事件与本次提案、签署人、岗位或方向不一致');
    }
    if (actorCidNumber != null) {
      final proposal = await query.fetchProposalMeta(proposalId);
      if (proposal?.actorCidNumber != actorCidNumber) {
        throw StateError('执行块提案所属机构与投票票据不一致');
      }
    }
  }

  static String _hexEncode(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
