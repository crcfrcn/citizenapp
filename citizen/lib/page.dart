// 公民Tab及跨功能导航接口。 / Citizen Tab and cross-functional navigation interface.

import 'package:flutter/material.dart';
import 'package:citizen_citizen/governance.dart'
    show ElectionTab, GovernanceTab;

import 'package:citizen_citizen/legislation.dart' show LegislationTab;
import 'package:citizen_citizen/directory.dart' show PublicTab;
import 'package:citizen_citizen/proposal.dart'
    show
        GovernanceProposalFeed,
        ProposalContext,
        ProposalTab,
        ProposalWithDetail;
import 'package:citizen_system/theme.dart';

import 'package:citizen_system/sdk.dart';

import 'package:citizen_citizen/institution.dart' show InstitutionInfo;
import 'package:language/language.dart';

// 装配公民域二级导航，惰性创建并保留各业务页面状态。 / Assemble the second-level navigation of the citizen domain, and create and keep the status of each business page.

/// 底部“公民”Tab 的总入口。 / The general entrance of the "Citizen" Tab at the bottom.
///
/// 装配提案、立法、选举、治理和公权五个二级入口。
class CitizenTabPage extends StatefulWidget {
  const CitizenTabPage({
    super.key,
    this.onPendingVoteCountChanged,
    this.proposalContent,
  });

  final ValueChanged<int>? onPendingVoteCountChanged;
  final Widget? proposalContent;

  @override
  State<CitizenTabPage> createState() => _CitizenTabPageState();
}

class _CitizenTabPageState extends State<CitizenTabPage> {
  int _selectedTab = 0;
  // 首次进入才创建业务页；切换后保留列表、筛选与滚动状态。 / Create a business page when you enter for the first time; keep the list, filtering and scrolling status after switching.
  final Set<int> _visitedTabs = {0};
  // 提案页回传待投票数，本页只负责同步展示，不复制投票资格或计票逻辑。 / The proposal page sends back the number of votes to be voted. This page is only responsible for synchronous display, and does not copy the voting qualifications or vote counting logic.
  int _pendingVoteCount = 0;
  static const List<String> _tabs = ['提案', '立法', '选举', '治理', '公权'];

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          _StyledTabs(
            tabs: _tabs,
            selectedIndex: _selectedTab,
            onSelected: (index) {
              setState(() {
                _selectedTab = index;
                _visitedTabs.add(index);
              });
            },
          ),
          if (_selectedTab == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      Language.of(context).uiProposalDynamics,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: AppLayout.scaled(context, 17),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 10),
                      vertical: AppLayout.scaled(context, 5),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withAlpha(10),
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(color: AppTheme.primary),
                    ),
                    child: Text(
                      Language.of(
                        context,
                      ).uiWaitForMyVote((_pendingVoteCount).toString()),
                      style: TextStyle(
                        color: AppTheme.primary,
                        fontSize: AppLayout.scaled(context, 12),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: IndexedStack(
              index: _selectedTab,
              children: [
                for (var index = 0; index < _tabs.length; index++)
                  TickerMode(
                    enabled: index == _selectedTab,
                    child: _visitedTabs.contains(index)
                        ? _buildTabContent(index)
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabContent(int index) {
    switch (index) {
      case 0: // 提案:全局治理提案流。 / Proposal: The flow of overall governance proposals.
        return widget.proposalContent ??
            ProposalTab(onPendingVoteCountChanged: _onPendingVoteCountChanged);
      case 1: // 立法：法律浏览 / Legislation: Legal Browsing
        return const LegislationTab();
      case 2: // 选举：选举活动视图 / Election: Election Activity View
        return const ElectionTab();
      case 3: // 治理:国家储委会/省储委会/省储行(统一目录按机构码过滤) / Governance: National Reserve Bank/Provincial Reserve Bank/Provincial Reserve Bank (unified catalog filtered by institution code)
        return const GovernanceTab();
      case 4: // 公权:全部机构地理浏览 / Public Rights: Geographical Browse of All Institutions
        return const PublicTab();
      default:
        return const SizedBox.shrink();
    }
  }

  void _onPendingVoteCountChanged(int count) {
    widget.onPendingVoteCountChanged?.call(count);
    if (!mounted || count == _pendingVoteCount) return;
    setState(() => _pendingVoteCount = count);
  }
}

/// 公民域二级 tab 切换组件。 / Civic domain second-level tab switching components.
class _StyledTabs extends StatelessWidget {
  const _StyledTabs({
    required this.tabs,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      // 删除重复页面标题后，二级导航顶边对齐原标题文字的起始位置。 / After deleting the duplicate page title, align the starting position of the original title text at the top of the secondary navigation.
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: EdgeInsets.all(AppLayout.scaled(context, 4)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          for (int i = 0; i < tabs.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () => onSelected(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  padding: EdgeInsets.symmetric(
                    vertical: AppLayout.scaled(context, 8),
                  ),
                  decoration: BoxDecoration(
                    color: i == selectedIndex
                        ? AppTheme.surfaceCard
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    boxShadow: i == selectedIndex
                        ? [
                            BoxShadow(
                              color: AppTheme.primary.withAlpha(15),
                              blurRadius: AppLayout.scaled(context, 4),
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    tabs[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 15),
                      fontWeight: i == selectedIndex
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: i == selectedIndex
                          ? AppTheme.primary
                          : AppTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// 定义治理提案进入交易页面所需的已校验导航参数。 / Define the verified navigation parameters required for the governance proposal to enter the transaction page.

enum InstitutionPayment { transfer, sweep, safety }

// 治理提案只提供经原门禁核对的参数，根App负责接入对应交易页面。 / The governance proposal only provides the parameters checked by the original access control, and the root App is responsible for accessing the corresponding transaction page.
final class GovernanceNavigation {
  const GovernanceNavigation({
    required this.payment,
    required this.proposalDetail,
    required this.proposalFeed,
    required this.matchesTransferProposal,
    required this.openTransferProposal,
    required this.openLocalTransferProposal,
    required this.subscriberCidNumber,
  });

  final GovernanceProposalFeed Function(CitizenSdk sdk, {required bool skipPersonal})
      proposalFeed;
  final bool Function(ProposalWithDetail proposal) matchesTransferProposal;
  final Future<bool> Function(
    BuildContext context, {
    required ProposalWithDetail proposal,
    required InstitutionInfo? institution,
    required ProposalContext proposalContext,
  }) openTransferProposal;
  final Future<void> Function(
    BuildContext context, {
    required BigInt proposalId,
    required String kind,
    required InstitutionInfo institution,
    required ProposalContext proposalContext,
    required Future<ProposalContext> Function() resolveVoteContext,
  }) openLocalTransferProposal;
  final Future<String?> Function(BuildContext context) subscriberCidNumber;
  final Widget Function(
    InstitutionPayment kind, {
    required InstitutionInfo institution,
    required IconData icon,
    required Color badgeColor,
    required List<CitizenWalletStateAccount> adminWallets,
  })
  payment;
  final Widget Function({
    required InstitutionInfo institution,
    required BigInt proposalId,
    required ProposalContext proposalContext,
  })
  proposalDetail;
}
