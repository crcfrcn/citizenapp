// 机构详情、账户及任职页面。 / Organization details, account and position page.

import 'package:citizen_system/format.dart';
import 'package:citizen_widgets/balance.dart';
import 'package:provider/provider.dart';
import 'package:citizen_sdk/citizen_sdk.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:citizen_citizen/institution/data.dart'
    show
        Institution,
        InstitutionAccountRow,
        institutionAccountIdRows,
        InstitutionChainState,
        InstitutionProposalSummary,
        LiveInstitutionChainState,
        InstitutionClassification,
        InstitutionAssignmentSourceLabel,
        InstitutionIdentity,
        InstitutionPersonView,
        InstitutionRole,
        InstitutionAccounts,
        InstitutionInfo;

import 'package:citizen_citizen/institution/service.dart'
    show InstitutionRepository, InstitutionChainService;
import 'package:citizen_citizen/public/page.dart'
    show PublicInstitutionAssignmentsPage;
import 'package:citizen_citizen/legislation/data.dart' show LawRegion, LawTier;
import 'package:citizen_citizen/legislation/page.dart' show LawListPage;

import 'package:citizen_citizen/proposal/entry.dart' show ProposalEntryPage;
import 'package:citizen_citizen/runtime/detail.dart'
    show RuntimeUpgradeDetailPage;

import 'package:citizen_citizen/proposal/data.dart'
    show
        ProposalContext,
        ProposalContextResolver,
        ProposalRole,
        ProposalWithDetail;
import 'package:citizen_citizen/proposal/store.dart'
    show LocalProposalSummary, ProposalLocalStore;

import 'package:citizen_citizen/proposal/vote.dart' show ProposalCardHeader;
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_multisig/proposal.dart'
    show MultisigTransferProposalAdapter, MultisigTransferProposalFeed;
import 'package:citizen_multisig/service.dart' show MultisigTransferService;
import 'package:citizen_system/theme.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:language/language.dart';

// 组合机构资料、账户、管理员、提案和关注等统一详情。 / Combine institutional information, accounts, administrators, proposals and concerns and other unified details.

/// 统一机构详情页(机构界面整合)——替代公权 `PublicInstitutionDetailPage` / Unified institutional details page (institutional interface integration) - alternative public power `PublicInstitutionDetailPage`
/// 与治理 `InstitutionDetailPage` 两套。 / Two sets of `InstitutionDetailPage` and governance.
///
/// 公共壳(信息卡/账户/管理员/提案列表/关注)对全部机构统一;按机构类型 / Public shell (information card/account/administrator/proposal list/follow) is unified for all institutions; according to the type of institution
/// dispatch 重型流: / Dispatch heavy flow:
/// - 储备治理三档(NRC/PRC/PRB):提案列表可点→`_openProposalDetail`; / - Reserve governance third gear (NRC/PRC/PRB): the list of proposals can be clicked →`_openProposalDetail`;
/// - 其余注册机构:提案列表仍走只读摘要,但发起提案/管理员激活共用统一入口。 / - Other registraries: the proposal list is still read-only summary, but the initiation of the proposal/administrator activates the shared unified entrance.
/// 提案能力由 `ProposalCapabilityRegistry` 判断,详情页不再散落机构码 if。 / The proposal capacity is judged by `ProposalCapabilityRegistry`, and the details page is no longer scattered with the institution code if.
class InstitutionDetailPage extends StatefulWidget {
  const InstitutionDetailPage({
    super.key,
    required this.cidNumber,
    required this.repository,
    this.chainState,
    this.subscriberCidNumberProvider,
    this.contextResolver,
  });

  final String cidNumber;
  final InstitutionRepository repository;

  /// 链态读服务(余额/管理员/提案);测试注入,默认 Live。 / Chain state reading service (balance/administrator/proposal); test injection, default Live.
  final InstitutionChainState? chainState;

  /// 可注入原角色/激活接口；测试与生产共用同一名册和权限加载路径。 / The original role/activation interface can be injected; the test and production share the same register and permission loading path.
  final ProposalContextResolver? contextResolver;

  /// 当前已注册公民的永久 CID（只用于本地关注关系归属）。 / Permanent CID of currently registered citizens (only used for local concern relationship attribution).
  ///
  /// 账户换绑后 CID 不变，因此关注列表不会随签名账户切换而分叉。 / The CID remains unchanged after the account is changed, so the follow list will not fork with the switching of the signature account.
  final Future<String?> Function()? subscriberCidNumberProvider;

  @override
  State<InstitutionDetailPage> createState() => _InstitutionDetailPageState();
}

class _InstitutionDetailPageState extends State<InstitutionDetailPage> {
  late final InstitutionChainState _chainState;
  MultisigTransferProposalFeed? _multisigTransferFeed;
  ProposalContextResolver? _contextResolver;
  bool _dependenciesReady = false;

  Institution? _inst;

  /// 提案/管理员入口使用的链上主体信息。所有机构都以目录或静态注册表中的 / The main information on the chain used by the proposal/administrator entrance. All institutions use the directory or static registry in
  /// CID 为唯一身份；账户集合只用于具体资金操作。 / CID is the only identity; the account collection is only used for specific fund operations.
  InstitutionInfo? _govInfo;
  bool get _isGovernance =>
      InstitutionClassification.isGovernance(_inst?.orgCode ?? '');

  bool _loading = true;

  String? _subscriberCidNumber;
  bool _subscribed = false;

  List<InstitutionAccountRow> _accounts = const [];
  String _areaPath = '';

  List<InstitutionPersonView> _adminViews = const [];
  List<InstitutionRole> _rosterRoles = const [];
  bool _assignmentsLoaded = false;
  bool _assignmentsLoading = true;
  int _adminGeneration = 0;
  int _roleGeneration = 0;
  bool _roleLoading = false;
  bool _roleFailed = false;
  StreamSubscription<CitizenSdkEvent>? _roleEvents;

  // 治理路径专用(管理员角色 / 激活 / 富提案列表)。 / Dedicated to governance path (administrator role / activation / rich proposal list).
  List<CitizenWalletStateAccount> _adminWallets = const [];
  bool _isCurrentUserAdmin = false;
  List<LocalProposalSummary> _govProposals = const [];
  Map<BigInt, ProposalWithDetail> _govProposalDetailsById = const {};

  // 公权路径专用(只读提案摘要)。 / Dedicated to the public power path (read-only abstract of the proposal).
  List<InstitutionProposalSummary> _publicProposals = const [];

  InstitutionIdentity? get _accountIdentity {
    final info = _govInfo;
    if (info == null) return null;
    try {
      return InstitutionIdentity.fromInstitution(info);
    } on ArgumentError {
      // 非治理且非注册账户身份暂无法解析 → 优雅降级(提案入口仍开,但需激活后才能发起)。 / Non-governance and non-registered account identity cannot be parsed for the time being → elegant downgrade (the proposal entrance is still open, but it needs to be activated before it can be launched).
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk?>();
    if (sdk == null) {
      final injectedChainState = widget.chainState;
      if (injectedChainState == null) {
        throw StateError('机构详情缺少 CitizenSDK');
      }
      // 只读 Widget 夹具可直接注入已经完成链投影的 InstitutionChainState； / Read-only Widget fixtures can directly inject the InstitutionChainState that has completed the chain projection;
      // 正式 App 根始终走下方唯一 CitizenSDK 实例。 / The official App root always follows the only CitizenSDK instance below.
      _chainState = injectedChainState;
      _dependenciesReady = true;
      _load();
      return;
    }
    final wallet = sdk;
    final multisigService = MultisigTransferService(
      chain: sdk,
      transactions: sdk,
    );
    final multisigFeed = MultisigTransferProposalFeed(service: multisigService);
    _multisigTransferFeed = multisigFeed;
    final adminService = InstitutionChainService(chain: sdk);
    _chainState =
        widget.chainState ??
        LiveInstitutionChainState(
          chain: sdk,
          transactions: sdk,
          adminService: adminService,
          feed: multisigFeed,
        );
    _contextResolver =
        widget.contextResolver ??
        ProposalContextResolver(
          wallet: wallet,
          institutionService: adminService,
        );
    _roleEvents = sdk.events.listen((event) {
      if (event is CitizenSdkWalletChanged) unawaited(_loadRole());
    });
    _dependenciesReady = true;
    _load();
  }

  @override
  void dispose() {
    unawaited(_roleEvents?.cancel());
    super.dispose();
  }

  Future<String?> _resolveSubscriberCidNumber() async {
    final provider = widget.subscriberCidNumberProvider;
    if (provider != null) return provider();
    final identity = await context.read<CurrentUserContext>().resolve();
    return identity?.cidNumber;
  }

  Future<void> _load() async {
    final inst = await widget.repository.getByCid(widget.cidNumber);
    final cidNumber = await _resolveSubscriberCidNumber();
    if (!mounted) return;
    if (inst == null) {
      setState(() => _loading = false);
      return;
    }
    // 全机构统一开提案入口:固定治理档使用静态档(含安全基金等专户),其余机构 / The whole institution opens a unified proposal entrance: fixed governance files use static files (including safety fund and other special accounts), and the rest of the institutions
    // 由目录 CID 派生主体。是否能发起某类提案交给 ProposalCapabilityRegistry。 / The main body is derived from the directory CID. Can you initiate a certain type of proposal and submit it to ProposalCapabilityRegistry?
    final govInfo =
        widget.repository.governanceInfo(inst.cidNumber) ??
        _infoFromInstitution(inst);
    final subscribed = cidNumber == null
        ? false
        : await widget.repository.isSubscribed(cidNumber, inst.cidNumber);
    final areaPath = await widget.repository.institutionAreaPath(inst);
    if (!mounted) return;
    setState(() {
      _inst = inst;
      _govInfo = govInfo;
      _subscriberCidNumber = cidNumber;
      _subscribed = subscribed;
      _accounts = institutionAccountIdRows(inst);
      _areaPath = areaPath;
      _loading = false;
    });
    unawaited(_loadDynamics());
  }

  /// 为非治理注册机构从 Institution 派生 InstitutionInfo。 / InstitutionInfo is derived from Institution for non-governance registration institutions.
  /// CID 始终是机构主键，主/费账户只进入具体账户操作。 / CID is always the primary key of the institution, and the main/paid account can only enter the specific account operation.
  InstitutionInfo _infoFromInstitution(Institution inst) {
    final rows = institutionAccountIdRows(inst);
    if (rows.length < 2) {
      throw StateError('机构账户集合缺少主账户或费用账户: ${inst.cidNumber}');
    }
    final main = rows.first.accountId;
    final fee = rows[1].accountId;
    return InstitutionInfo(
      fullName: inst.fullName,
      shortName: inst.shortName,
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

  Future<void> _loadDynamics({bool force = false}) async {
    final inst = _inst;
    if (inst == null) return;
    // 名册、权限、余额和提案独立完成，任何一项的失败不能抹去其它已读结果。 / The roster, authority, balance and proposal are completed independently, and the failure of any one cannot erase other read results.
    await Future.wait<void>([
      _loadAssignments(force: force),
      _loadRole(force: force),
      if (_isGovernance)
        _loadGovernanceProposals(force: force)
      else
        _loadPublicProposals(inst),
    ]);
  }

  /// 所有机构名册只由这一条路径写入；失败保留旧名单，未核实不显示0人。 / The roster of all institutions is only written by this path; if it fails, the old list will be kept, and 0 people will not be displayed without verification.
  Future<void> _loadAssignments({bool force = false}) async {
    final inst = _inst;
    if (inst == null) return;
    final generation = ++_adminGeneration;
    setState(() {
      _assignmentsLoading = true;
    });
    try {
      final roster = await _chainState.roster(inst);
      if (!mounted || generation != _adminGeneration) return;
      setState(() {
        _adminViews = roster.persons;
        _rosterRoles = roster.roles;
        _assignmentsLoaded = true;
        _assignmentsLoading = false;
      });
    } on Object {
      if (!mounted || generation != _adminGeneration) return;
      setState(() {
        _assignmentsLoading = false;
      });
    }
  }

  /// 从本机激活记录恢复入口；刷新过程中保留已读状态，钱包删除事件会重新读取。
  Future<void> _loadRole({bool force = false}) async {
    final identity = _accountIdentity;
    final govInfo = _govInfo;
    final resolver = _contextResolver;
    if (identity == null || govInfo == null || resolver == null) {
      return;
    }
    final generation = ++_roleGeneration;
    setState(() {
      _roleLoading = true;
      _roleFailed = false;
    });
    try {
      final ctx = await resolver.resolve(
        actorCidNumber: govInfo.cidNumber,
        knownInstitution: govInfo,
      );
      if (!mounted || generation != _roleGeneration) return;
      setState(() {
        _govInfo = ctx.institution ?? govInfo;
        _adminWallets = ctx.adminWallets;
        _isCurrentUserAdmin = ctx.isAdmin;
        _roleLoading = false;
      });
    } on Object {
      if (!mounted || generation != _roleGeneration) return;
      setState(() {
        _roleLoading = false;
        _roleFailed = true;
      });
    }
  }

  Future<void> _loadGovernanceProposals({bool force = false}) async {
    final govInfo = _govInfo;
    final feed = _multisigTransferFeed;
    if (govInfo == null || feed == null) return;
    try {
      final proposals = await feed.fetchInstitutionVisibleProposals(
        govInfo,
        forceRefresh: force,
      );
      final summaries = proposals
          .map(
            (p) => LocalProposalSummary.fromProposal(p, institution: govInfo),
          )
          .toList(growable: false);
      await ProposalLocalStore.instance.upsertSummaries(summaries);
      await ProposalLocalStore.instance.putInstitutionIndex(
        govInfo.cidNumber,
        summaries.map((s) => s.proposalId).toList(growable: false),
      );
      if (!mounted) return;
      setState(() {
        _govProposals = summaries;
        _govProposalDetailsById = {
          for (final p in proposals) p.meta.proposalId: p,
        };
      });
    } catch (_) {
      // 同上,保持空。 / Same as above, keep it empty.
    }
  }

  // ──── 注册机构路径加载 ──── / ──── Registration agency path loading ────

  Future<void> _loadPublicProposals(Institution inst) async {
    try {
      final proposals = await _chainState.proposals(inst);
      if (mounted) setState(() => _publicProposals = proposals);
    } on Object {
      // 保持空。 / Keep it empty.
    }
  }

  Future<void> _toggleSubscribe() async {
    final inst = _inst;
    final cidNumber = _subscriberCidNumber;
    if (inst == null || cidNumber == null) return;
    if (_subscribed) {
      await widget.repository.unsubscribe(cidNumber, inst.cidNumber);
    } else {
      await widget.repository.subscribe(cidNumber, inst.cidNumber);
    }
    if (!mounted) return;
    setState(() => _subscribed = !_subscribed);
  }

  @override
  Widget build(BuildContext context) {
    final inst = _inst;
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(inst?.shortName ?? Language.of(context).institution),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
        actions: [
          if (inst != null && _subscriberCidNumber != null)
            IconButton(
              tooltip: _subscribed ? '取消关注' : '订阅关注',
              icon: Icon(
                _subscribed ? Icons.bookmark : Icons.bookmark_border,
                color: _subscribed ? AppTheme.primary : AppTheme.textSecondary,
              ),
              onPressed: _toggleSubscribe,
            ),
        ],
      ),
      body: _buildBody(inst),
    );
  }

  Widget _buildBody(Institution? inst) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (inst == null) {
      return Center(
        child: Text(
          Language.of(context).uiTheOrganizationWasNot,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      children: [
        _infoCard(inst),
        SizedBox(height: AppLayout.scaledValue(12)),
        _accountsEntry(inst),
        SizedBox(height: AppLayout.scaledValue(12)),
        _proposalEntry(),
        // 法律原文(仅立法机构):查看该机构全部法律。发起立法=类B,归口提案入口 / Original text of the law (Legislative body only): View all the laws of the institution. Initiate legislation = Class B, return to the entrance of the proposal
        // (proposal_entry_page,按 registry 立法机构→发起立法),不在详情页另设入口。 / (proposal_entry_page, according to the registry legislature → initiate legislation), there is no separate entrance on the details page.
        if (_lawTarget(inst) != null) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          _lawOriginalEntry(inst),
        ],
        SizedBox(height: AppLayout.scaledValue(12)),
        _assignmentsEntry(),
        SizedBox(height: AppLayout.scaledValue(12)),
        _proposalList(),
      ],
    );
  }

  // ── ① 机构信息卡(全称/身份CID号/主账户/余额/法代/所属地;非法人 +所属上级法人) ── / ── 1 Institutional information card (full name/identity CID number/main account/balance/legal representative/place of affiliation; illegal person + affiliated superior legal person) ──

  Widget _infoCard(Institution inst) {
    final mainCc58 = _accounts.isNotEmpty
        ? _accounts.first.accountAddress
        : '—';
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.18)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(14),
          vertical: AppLayout.scaledValue(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoTile(
              icon: Icons.account_balance_outlined,
              label: '全称',
              value: inst.fullName,
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.badge_outlined,
              label: '身份CID号',
              value: formatIdentityCidText(inst.cidNumber),
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.account_balance_wallet_outlined,
              label: '主账户',
              value: mainCc58,
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.payments_outlined,
              label: '主账户余额',
              value: '',
              valueWidget: ChainBalanceText(
                accountId: _accounts.first.accountId,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.person_outline,
              label: '法定代表人',
              value: '${inst.familyName ?? ''}${inst.givenName ?? ''}',
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.place_outlined,
              label: '所属地',
              value: _areaPath,
            ),
            // 非法人加显「所属上级法人全称」(机构界面整合)。 / Incorporated persons add the "full name of the superior legal person" (institutional interface integration).
            if (inst.isUnincorporated) ...[
              Divider(height: AppLayout.scaledValue(18)),
              _infoTile(
                icon: Icons.account_tree_outlined,
                label: '所属上级法人',
                value: inst.parentCid ?? '',
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ──── ② 机构账户入口 ──── / ──── 2 Institutional account entrance ────

  Widget _accountsEntry(Institution inst) {
    return _entryCard(
      icon: Icons.account_balance_wallet_outlined,
      title: '机构账户',
      subtitle: '共 ${_accounts.length} 个账户',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => InstitutionAccountsPage(institution: inst),
        ),
      ),
    );
  }

  // ──── ③ 提案入口(按主体能力统一展示)──── / ──── 3 Proposal entrance (unified display according to the main body's ability) ────

  Widget _proposalEntry() {
    return _entryCard(
      icon: Icons.how_to_vote_outlined,
      title: '发起提案',
      subtitle: _isCurrentUserAdmin
          ? '转账 / 管理员更换 / …（链上按岗位授权）'
          : _roleFailed
          ? '当前钱包权限暂不可用，请重试'
          : _roleLoading
          ? '正在读取本机激活状态'
          : '激活机构签名钱包后按岗位授权发起',
      onTap: _openProposalTypes,
    );
  }

  // ──── 法律原文入口(仅立法机构,机构界面整合)──── / ──—— Entrance to the original text of the law (legislative body only, institutional interface integration) ────

  /// 法律列表范围使用原省码和省内市号；非立法机构不提供入口。 / The scope of the legal list uses the original provincial code and the provincial city code; non-legislative institutions do not provide access.
  ({LawTier tier, LawRegion region})? _lawTarget(Institution inst) {
    const national = {'NLG', 'NRP', 'NSN', 'NED'};
    const provincial = {'PLG', 'PRP', 'PSN'};
    const municipal = {'CLEG'};
    final code = inst.orgCode;
    final tier = national.contains(code)
        ? LawTier.national
        : provincial.contains(code)
        ? LawTier.provincial
        : municipal.contains(code)
        ? LawTier.municipal
        : null;
    if (tier == null) return null;
    return (
      tier: tier,
      region: LawRegion.fromCodes(tier, inst.provinceCode, inst.cityCode),
    );
  }

  Widget _lawOriginalEntry(Institution inst) {
    final target = _lawTarget(inst)!;
    return _entryCard(
      icon: Icons.menu_book_outlined,
      title: '法律原文',
      subtitle: '该机构制定的全部法律',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LawListPage(
            tier: target.tier,
            region: target.region,
            title: '${inst.shortName} · 法律原文',
          ),
        ),
      ),
    );
  }

  Future<void> _openProposalTypes() async {
    final govInfo = _govInfo;
    if (govInfo == null) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ProposalEntryPage(
          institution: govInfo,
          orgCode: _inst?.orgCode ?? '',
          icon: Icons.account_balance,
          badgeColor: AppTheme.primary,
          adminWallets: _adminWallets,
          isActivated: _isCurrentUserAdmin,
        ),
      ),
    );
    if (mounted) unawaited(_loadDynamics(force: true));
  }

  // ──── ④ 管理员入口(治理→AdminListPage 含激活;公权→只读列表)──── / ──── 4 Administrator entrance (governance → AdminListPage with activation; public power → read-only list) ────

  /// 管理员入口保持单一卡片；岗位/权限故障不增加外部按钮，也不能伪造零人。 / The administrator's entrance maintains a single card; the position/permission failure does not add external buttons, and does not forge zero people.
  Widget _assignmentsEntry() => _entryCard(
    icon: Icons.people_outline,
    title: '人员任职',
    subtitle: _assignmentsLoaded
        ? '共 ${_adminViews.length} 位人员'
        : _assignmentsLoading
        ? '正在读取任职'
        : '人员任职暂不可用',
    onTap: !_assignmentsLoaded
        ? null
        : _accountIdentity != null
        ? _openGovernanceAdminList
        : _openPublicAdminList,
  );

  Future<void> _openGovernanceAdminList() async {
    final govInfo = _govInfo;
    final identity = _accountIdentity;
    if (govInfo == null || identity == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InstitutionAssignmentsPage(
          institution: govInfo,
          identity: identity,
          persons: _adminViews,
          roles: _rosterRoles,
        ),
      ),
    );
    if (mounted) await _loadRole(force: true);
  }

  Future<void> _openPublicAdminList() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicInstitutionAssignmentsPage(
          persons: _adminViews,
          roles: _rosterRoles,
          identity: _accountIdentity,
        ),
      ),
    );
    if (mounted) await _loadRole(force: true);
  }

  // ──── ⑤ 提案列表 ──── / ──── 5 List of proposals ────

  Widget _proposalList() {
    final hasGov = _isGovernance && _govProposals.isNotEmpty;
    final hasPublic = !_isGovernance && _publicProposals.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: AppLayout.scaledValue(2),
            bottom: AppLayout.scaledValue(12),
          ),
          child: Text(
            Language.of(context).uiProposalList,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(16),
              fontWeight: FontWeight.w700,
              color: AppTheme.primary,
            ),
          ),
        ),
        if (!hasGov && !hasPublic)
          _emptyProposalState()
        else if (_isGovernance)
          ...List.generate(_govProposals.length, (i) {
            final s = _govProposals[i];
            return Padding(
              padding: EdgeInsets.only(
                bottom: AppLayout.scaledValue(
                  i < _govProposals.length - 1 ? 10 : 0,
                ),
              ),
              child: _govProposalCard(s),
            );
          })
        else
          ...List.generate(_publicProposals.length, (i) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: AppLayout.scaledValue(
                  i < _publicProposals.length - 1 ? 10 : 0,
                ),
              ),
              child: _publicProposalCard(_publicProposals[i]),
            );
          }),
      ],
    );
  }

  Widget _emptyProposalState() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(AppLayout.scaledValue(24)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.ballot_outlined,
            size: AppLayout.scaledValue(40),
            color: AppTheme.textTertiary,
          ),
          SizedBox(height: AppLayout.scaledValue(8)),
          Text(
            Language.of(context).uiNoProposalsYet,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(14),
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  // 治理:可点卡片 → _openProposalDetail。 / Governance: Click the card → _openProposalDetail.
  Widget _govProposalCard(LocalProposalSummary s) {
    final statusColor = AppTheme.proposalStatusColor(s.status);
    return InkWell(
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      onTap: () => _openProposalDetail(s),
      child: _proposalCardBody(
        title: s.displayId,
        subtitle: s.listSubtitle,
        statusColor: statusColor,
        statusLabel: _statusLabel(s.status),
        trailingChevron: true,
      ),
    );
  }

  // 公权:只读卡片。 / Public institutions: read-only cards.
  Widget _publicProposalCard(InstitutionProposalSummary p) {
    final statusColor = AppTheme.proposalStatusColor(p.status);
    return _proposalCardBody(
      title: p.idLabel,
      subtitle: null,
      statusColor: statusColor,
      statusLabel: p.statusLabel,
      trailingChevron: false,
    );
  }

  Widget _proposalCardBody({
    required String title,
    required String? subtitle,
    required Color statusColor,
    required String statusLabel,
    required bool trailingChevron,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(14),
        vertical: AppLayout.scaledValue(12),
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: statusColor.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Container(
            width: AppLayout.scaledValue(36),
            height: AppLayout.scaledValue(36),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
            ),
            child: Icon(
              Icons.how_to_vote_outlined,
              size: AppLayout.scaledValue(18),
              color: statusColor,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ProposalCardHeader(
                  subjectName: _inst?.shortName,
                  proposalNumber: title,
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  SizedBox(height: AppLayout.scaledValue(2)),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(8)),
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(8),
              vertical: AppLayout.scaledValue(2),
            ),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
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
          if (trailingChevron) ...[
            SizedBox(width: AppLayout.scaledValue(4)),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaledValue(20),
              color: AppTheme.textTertiary,
            ),
          ],
        ],
      ),
    );
  }

  String _statusLabel(int status) => switch (status) {
    1 => '已通过',
    2 => '已拒绝',
    3 => '已执行',
    4 => '执行失败',
    _ => '投票中',
  };

  // ──── 治理提案详情路由(port 自治理详情页)──── / ──—— Governance Proposal Detail Routing (port Self-Governance Details Page)────

  Future<void> _openProposalDetail(LocalProposalSummary summary) async {
    final govInfo = _govInfo;
    if (govInfo == null) return;
    final proposal = await _resolveProposalDetail(summary);
    if (!mounted) return;
    if (proposal == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiFailedToReadProposal)),
      );
      return;
    }
    final proposalId = proposal.meta.proposalId;
    final ctx = ProposalContext(
      institution: govInfo,
      adminWallets: _adminWallets,
      role: _isCurrentUserAdmin ? ProposalRole.admin : ProposalRole.viewer,
    );
    if (proposal.runtimeUpgradeDetail != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RuntimeUpgradeDetailPage(
            proposalId: proposalId,
            proposalContext: ctx,
          ),
        ),
      );
    } else if (MultisigTransferProposalAdapter.matches(proposal)) {
      await MultisigTransferProposalAdapter.openDetail(
        context,
        proposal: proposal,
        institution: govInfo,
        proposalContext: ctx,
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiTheJointProposalDetails)),
      );
      return;
    }
    if (mounted) unawaited(_loadDynamics(force: true));
  }

  Future<ProposalWithDetail?> _resolveProposalDetail(
    LocalProposalSummary summary,
  ) async {
    final cached = _govProposalDetailsById[summary.proposalId];
    if (cached != null) return cached;
    final feed = _multisigTransferFeed;
    if (feed == null) return null;
    try {
      final fresh = await feed.fetchProposalsByIds([summary.proposalId]);
      if (fresh.isEmpty) return null;
      final proposal = fresh.first;
      if (mounted) {
        setState(() {
          _govProposalDetailsById = {
            ..._govProposalDetailsById,
            proposal.meta.proposalId: proposal,
          };
        });
      }
      return proposal;
    } catch (_) {
      return null;
    }
  }

  // ──── 公用零件 ──── / ──── Public parts ────

  Widget _infoTile({
    required IconData icon,
    required String label,
    required String value,
    Widget? valueWidget,
  }) {
    return Row(
      children: [
        Container(
          width: AppLayout.scaledValue(32),
          height: AppLayout.scaledValue(32),
          decoration: BoxDecoration(
            color: AppTheme.surfaceMuted,
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(9)),
          ),
          child: Icon(
            icon,
            size: AppLayout.scaledValue(16),
            color: AppTheme.primary,
          ),
        ),
        SizedBox(width: AppLayout.scaledValue(10)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(11),
                  color: AppTheme.textTertiary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: AppLayout.scaledValue(2)),
              valueWidget ??
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(13),
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _entryCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaledValue(14),
            vertical: AppLayout.scaledValue(12),
          ),
          child: Row(
            children: [
              Container(
                width: AppLayout.scaledValue(36),
                height: AppLayout.scaledValue(36),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: Icon(
                  icon,
                  size: AppLayout.scaledValue(18),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaledValue(12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(15),
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primary,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaledValue(2)),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(12),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaledValue(20),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 展示机构全部账户并通过SDK可见性订阅读取余额。 / Display all accounts of the institution and read the balance through SDK visibility subscription.

/// 统一机构「全部账户」页(机构界面整合)——替代公权/治理两套账户页。 / Unified institutional "all accounts" page (institutional interface integration) - alternative public power/governance two sets of account pages.
///
/// 账户行由 [institutionAccountIdRows] 统一构造(固定治理档用 china 固定 / The account line is unified by [institutionAccountIdRows] (fixed governance file is fixed by china
/// 账户、普通机构本地派生);余额由 SDK 统一订阅服务批量读取(批量读取与快照 精确整键批量)。 / Local derivation of accounts and ordinary institutions); the balance is read in batches by the SDK unified subscription service (batch reading and snapshots, accurate whole key batch).
class InstitutionAccountsPage extends StatefulWidget {
  const InstitutionAccountsPage({super.key, required this.institution});

  final Institution institution;

  @override
  State<InstitutionAccountsPage> createState() =>
      _InstitutionAccountsPageState();
}

class _InstitutionAccountsPageState extends State<InstitutionAccountsPage> {
  late final List<InstitutionAccountRow> _rows = institutionAccountIdRows(
    widget.institution,
  );
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(Language.of(context).uiAllAccounts),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: ListView.separated(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        itemCount: _rows.length,
        separatorBuilder: (_, _) =>
            SizedBox(height: AppLayout.scaled(context, 10)),
        itemBuilder: (context, i) => _AccountCard(row: _rows[i]),
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.row});

  final InstitutionAccountRow row;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                row.label,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              ChainBalanceText(
                accountId: row.accountId,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 13.5),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primary,
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 6)),
          Text(
            row.accountAddress,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11.5),
              color: AppTheme.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

// 展示机构任职；本机管理员钱包签名后写入本地激活记录，提案入口消费同一记录。

class InstitutionAssignmentsPage extends StatefulWidget {
  const InstitutionAssignmentsPage({
    super.key,
    required this.persons,
    required this.roles,
    this.identity,
    this.institution,
  });
  final List<InstitutionPersonView> persons;
  final List<InstitutionRole> roles;
  final InstitutionIdentity? identity;
  final InstitutionInfo? institution;

  @override
  State<InstitutionAssignmentsPage> createState() =>
      _InstitutionAssignmentsPageState();
}

class _InstitutionAssignmentsPageState
    extends State<InstitutionAssignmentsPage> {
  Set<String> _walletAccounts = {};
  Set<String> _activatedAccounts = {};
  String? _activating;
  int _activationGeneration = 0;
  StreamSubscription<CitizenSdkEvent>? _walletEvents;

  InstitutionChainService get _service =>
      InstitutionChainService(chain: context.read<CitizenSdk>());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sdk = context.read<CitizenSdk?>();
    if (sdk != null && _walletEvents == null) {
      unawaited(_loadActivation());
      _walletEvents = sdk.events.listen((event) {
        if (event is CitizenSdkWalletChanged) unawaited(_loadActivation());
      });
    }
  }

  @override
  void dispose() {
    unawaited(_walletEvents?.cancel());
    super.dispose();
  }

  Future<void> _loadActivation() async {
    if (!mounted) return;
    final identity = widget.identity;
    final sdk = context.read<CitizenSdk?>();
    if (identity == null || sdk == null) return;
    final generation = ++_activationGeneration;
    try {
      final state = await sdk.getWalletState().result;
      final accounts = state.accounts.map((wallet) => wallet.accountId).toSet();
      if (!mounted || generation != _activationGeneration) return;
      setState(() => _walletAccounts = accounts);
      final activated = await _service.activatedAccounts(identity, accounts);
      if (!mounted || generation != _activationGeneration) return;
      setState(() {
        _walletAccounts = accounts;
        _activatedAccounts = activated;
      });
    } on Object {
      if (!mounted || generation != _activationGeneration) return;
    }
  }

  Future<void> _activate(InstitutionPersonView person) async {
    final subject = widget.identity, account = person.accountId;
    if (subject == null ||
        account == null ||
        _activating != null ||
        !_walletAccounts.contains(account)) {
      return;
    }
    setState(() => _activating = account);
    try {
      final sdk = context.read<CitizenSdk>();
      final service = InstitutionChainService(chain: sdk);
      final wallets = (await sdk.getWalletState().result).accounts;
      if (!wallets.any((wallet) => wallet.accountId == account)) return;
      final payload = await service.buildRoleAccessPayload(
        identity: subject,
        accountId: account,
      );
      if (!mounted) return;
      final signature = await signCitizenPayload(
        signing: sdk,
        context: context,
        accountId: account,
        payload: payload,
        action: CitizenQrActions.roleAccess,
      );
      if (!mounted) return;
      if (signature.isEmpty) throw StateError('管理员激活签名为空');
      final current = await sdk.getWalletState().result;
      if (!current.accounts.any((wallet) => wallet.accountId == account)) {
        throw StateError('签名期间本机钱包已变化');
      }
      if (!mounted) return;
      if (!identical(context.read<CitizenSdk>(), sdk)) {
        throw StateError('签名期间所属网络已变化');
      }
      await service.activate(subject, account);
      if (!mounted) return;
      await _loadActivation();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).uiActivationFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _activating = null);
    }
  }

  List<Widget> _cards(
    BuildContext context,
    InstitutionRole role,
    CitizenBalances balances,
  ) {
    final assigned = widget.persons
        .where((p) => p.assignments.any((a) => a.roleCode == role.roleCode))
        .toList();
    return List.generate(role.seats, (index) {
      final person = index < assigned.length ? assigned[index] : null;
      final account = person?.accountId;
      final balance = account == null ? null : balances.accountState(account);
      return InstitutionAssignmentCard(
        person: person,
        role: role,
        index: index + 1,
        balanceFen: balance?.value?.freeFen,
        balanceError: balance?.hasError ?? false,
        trailing:
            widget.identity == null ||
                account == null ||
                person == null ||
                !_walletAccounts.contains(account)
            ? null
            : _activatedAccounts.contains(account)
            ? Text(
                Language.of(context).uiActivated,
                style: const TextStyle(color: AppTheme.primary),
              )
            : TextButton(
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _activating == null
                    ? () => unawaited(_activate(person))
                    : null,
                child: Text(Language.of(context).uiActivate),
              ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    accountIds: widget.persons.map((p) => p.accountId).whereType<String>(),
    builder: (context, balances) => Scaffold(
      appBar: AppBar(title: Text(Language.of(context).uiPersonnelAppointment)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.institution != null) Text(widget.institution!.fullName),
          for (final role in widget.roles) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    Language.of(context).uiList((role.roleName).toString()),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    Language.of(context).uiTotalSeats((role.seats).toString()),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            ..._cards(context, role, balances),
          ],
        ],
      ),
    ),
  );
}

// 同一岗位按链上席位展示任职卡；空席保留字段，人员CID不以钱包替代。 / The same position displays the service card according to the seat on the chain; the empty seat reserves the field, and the personnel CID is not replaced by the wallet.

class InstitutionAssignmentCard extends StatelessWidget {
  const InstitutionAssignmentCard({
    super.key,
    this.person,
    required this.role,
    required this.index,
    this.balanceFen,
    this.balanceError = false,
    this.trailing,
  });
  final InstitutionPersonView? person;
  final InstitutionRole role;
  final int index;
  final BigInt? balanceFen;
  final bool balanceError;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final current = person;
    final assignments = current?.assignments.where(
      (a) => a.roleCode == role.roleCode,
    );
    final assignment = assignments == null || assignments.isEmpty
        ? null
        : assignments.first;
    final name = current == null
        ? '暂无任职'
        : '${current.familyName}${current.givenName}'.trim();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget field(String label, String value) {
      final title = Text(label, style: TextStyle(color: muted));
      if (MediaQuery.textScalerOf(context).scale(14) > 18) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, Text(value)],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          Expanded(child: Text(value)),
        ],
      );
    }

    return Card(
      margin: EdgeInsets.only(bottom: AppLayout.scaled(context, 16)),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircleAvatar(
                    child: Text('$index', style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${role.roleName} · ${name.isEmpty ? '未填写' : name}',
                  ),
                ),
                if (current != null && trailing != null) trailing!,
              ],
            ),
            SizedBox(height: AppLayout.scaled(context, 8)),
            const Divider(height: 1, thickness: 1),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    Language.of(
                      context,
                    ).uiSource((assignment?.source.label ?? '暂无').toString()),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    Language.of(
                      context,
                    ).uiTerm((assignment?.termLabel ?? '暂无').toString()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            field(
              '账户余额：',
              current == null || current.accountId == null
                  ? '暂无'
                  : balanceError
                  ? '读取失败'
                  : balanceFen == null
                  ? '读取中…'
                  : '${formatFen(balanceFen!)} 元',
            ),
            const SizedBox(height: 10),
            field('身份CID号：', formatIdentityCidText(current?.personCid ?? '暂无')),
            const SizedBox(height: 10),
            field(
              '绑定账户：',
              current?.accountId == null
                  ? '暂无'
                  : citizenCc58FromAccountId(
                      context.read<CitizenNetwork>(),
                      current!.accountId!,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
