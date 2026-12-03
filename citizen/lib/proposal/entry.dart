// 发起入口、说明及原占位页面。 / Launch the entrance, description and the original place-occupying page.

import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, InstitutionPayment;
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_citizen/proposal/data.dart'
    show ProposalCapabilityRegistry, ProposalKind, ProposalSubject;
import 'package:citizen_system/theme.dart';
import 'package:citizen_widgets/progress.dart';
import 'package:citizen_citizen/institution/data.dart'
    show InstitutionInfo, OrgType;
import 'package:citizen_citizen/proposal/service.dart'
    show ProposalLimitService;
import 'package:citizen_citizen/runtime/page.dart' show RuntimeUpgradePage;
import 'package:language/language.dart';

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
              Language.of(
                context,
              ).uiProposalFunctionIsUnder((kind).toString()),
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

/// 决议发行提案(占位,链端 onchain-issuance 客户端待接)。 / Resolution issuance proposal (occupy, chain-end onchain-issue client to be connected).
class ResolutionIssuancePage extends StatelessWidget {
  const ResolutionIssuancePage({super.key});

  @override
  Widget build(BuildContext context) =>
      const ProposalPlaceholderPage(title: '决议发行', kind: '决议发行');
}
