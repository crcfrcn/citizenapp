// 展示治理机构与选举入口，提供机构排序和白皮书阅读。

import 'dart:async';

import 'package:citizen_citizen/institution.dart'
    show
        Institution,
        InstitutionChainService,
        InstitutionDetailPage,
        InstitutionRepository,
        OrgType,
        institutionIdentityOf,
        kGovernanceCodes;
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart' as user_store show Setting;
import 'package:citizen_system/card.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:language/language.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

// 展示治理机构分组，支持拖动排序并持久保存本机偏好。 / Display the grouping of governance institutions, support dragging sorting and persistently save local preferences.

const String _governanceProvincialCouncilIconAsset =
    'packages/citizen_assets/icons/government-line.svg';
const String _governanceProvincialBankIconAsset =
    'packages/citizen_assets/icons/bank.svg';

@visibleForTesting
List<Institution> applyGovernanceInstitutionOrder(
  List<Institution> source,
  List<String>? savedOrder,
) {
  final byId = <String, Institution>{
    for (final institution in source) institution.cidNumber: institution,
  };
  final ordered = <Institution>[];
  final used = <String>{};

  if (savedOrder != null) {
    for (final cidNumber in savedOrder) {
      final institution = byId[cidNumber];
      if (institution != null && used.add(cidNumber)) {
        ordered.add(institution);
      }
    }
  }

  // 静态注册表未来若有新增机构，本机旧顺序里没有的项必须补回末尾。 / If there is a new institution in the static registry in the future, the items that are not in the old order of this machine must be made up for the end.
  for (final institution in source) {
    if (used.add(institution.cidNumber)) {
      ordered.add(institution);
    }
  }
  return ordered;
}

@visibleForTesting
List<Institution> reorderGovernanceInstitutions(
  List<Institution> source,
  int fromIndex,
  int toIndex,
) {
  if (fromIndex < 0 ||
      fromIndex >= source.length ||
      toIndex < 0 ||
      toIndex >= source.length ||
      fromIndex == toIndex) {
    return List<Institution>.of(source);
  }
  final next = List<Institution>.of(source);
  final item = next.removeAt(fromIndex);
  next.insert(toIndex.clamp(0, next.length), item);
  return next;
}

enum _GovernanceSectionKind { provincialCouncil, provincialBank }

class _GovernanceDragData {
  const _GovernanceDragData({required this.sectionKind, required this.index});

  final _GovernanceSectionKind sectionKind;
  final int index;
}

/// 用户自定义的治理机构展示顺序。 / User-customized display order of governance institutions.
class GovernanceInstitutionOrder {
  const GovernanceInstitutionOrder({
    this.provincialCouncilCidNumbers = const <String>[],
    this.provincialBankCidNumbers = const <String>[],
  });

  final List<String> provincialCouncilCidNumbers;
  final List<String> provincialBankCidNumbers;
}

/// 治理页的 UserIsar 顺序仓库。 / UserIsar sequence repository of governance page.
///
/// 页面只依赖这个窄接口；钱包事实、机构目录和链上权限都不得写入 / The page only relies on this narrow interface; wallet facts, institutional directories and on-chain permissions cannot be written.
/// UserIsar。
class GovernanceInstitutionOrderStore {
  const GovernanceInstitutionOrderStore();

  Future<GovernanceInstitutionOrder> read() async {
    final settings = await UserIsar.instance.read(
      (isar) async => isar.collection<user_store.Setting>().get(0),
    );
    return GovernanceInstitutionOrder(
      provincialCouncilCidNumbers: settings?.councilOrder ?? const <String>[],
      provincialBankCidNumbers: settings?.bankOrder ?? const <String>[],
    );
  }

  Future<void> writeProvincialCouncilCidNumbers(List<String> cidNumbers) {
    return _write(cidNumbers, isCouncil: true);
  }

  Future<void> writeProvincialBankCidNumbers(List<String> cidNumbers) {
    return _write(cidNumbers, isCouncil: false);
  }

  Future<void> _write(List<String> cidNumbers, {required bool isCouncil}) {
    return UserIsar.instance.writeTxn((isar) async {
      final settings =
          await isar.collection<user_store.Setting>().get(0) ??
          user_store.Setting();
      settings.rowId = 0;
      if (isCouncil) {
        settings.councilOrder = cidNumbers;
      } else {
        settings.bankOrder = cidNumbers;
      }
      await isar.collection<user_store.Setting>().put(settings);
    });
  }
}

/// 治理 tab 视图(机构界面整合)：从统一目录按机构码过滤治理类机构(国家储委会/省储委会/ / Governance tab view (institutional interface integration): filter governance institutions from the unified catalog by institutional code (National Reserve Committee/Provincial Reserve Committee/
/// 省储行),分类展示 + 拖拽排序;详情入口走统一机构详情页。替代旧 GovernanceListPage / Provincial Reserve Bank), classification display + drag and drop sorting; go to the details page of the unified institution at the entrance. Replace the old GovernanceListPage
/// 静态烘焙注册表「列表」承载。 / The "list" of the static baking registry is carried.
///
/// 提案发起与投票事件仍由机构详情页承接。 / Proposal initiation and voting events are still undertaken by the details page of the institution.
class GovernanceTab extends StatefulWidget {
  const GovernanceTab({
    super.key,
    this.repository,
    this.orderStore,
    this.whitepaperPageBuilder,
  });

  /// 统一机构仓库门面(测试注入;默认 [InstitutionRepository])。 / Unified institution repository facade (test injection; default [InstitutionRepository]).
  final InstitutionRepository? repository;

  /// 用户本机顺序仓库；生产默认使用 [GovernanceInstitutionOrderStore]。 / User's local order repository; [GovernanceInstitutionOrderStore] is used by default for production.
  final GovernanceInstitutionOrderStore? orderStore;

  /// 白皮书阅读页注入点；生产固定使用同源内置的离线阅读页， / White paper reading page injection point; production fixed use of the built-in offline reading page of the same source,
  /// 测试以轻量页面验证路由，避免启动平台 WebView。 / Test to verify the route with lightweight pages to avoid starting the platform WebView.
  final WidgetBuilder? whitepaperPageBuilder;

  @override
  State<GovernanceTab> createState() => _GovernanceTabState();
}

class _GovernanceTabState extends State<GovernanceTab> {
  late final InstitutionRepository _repo =
      widget.repository ??
      InstitutionRepository(network: context.read<CitizenNetwork>());
  late final GovernanceInstitutionOrderStore _orderStore =
      widget.orderStore ?? const GovernanceInstitutionOrderStore();

  /// 治理 tab 机构码集合(储备治理三档)。 / Governance tab institutional code collection (reserve governance three files).
  static const Set<String> _governanceCodes = kGovernanceCodes;

  List<Institution> _national = const [];
  List<Institution> _provincialCouncils = const [];
  List<Institution> _provincialBanks = const [];
  final Set<String> _assignedCids = {};
  int _qualificationGeneration = 0;
  StreamSubscription<CitizenSdkEvent>? _walletEvents;
  bool _loading = true;
  String? _loadError;
  _GovernanceSectionKind? _expandedSection =
      _GovernanceSectionKind.provincialCouncil;
  final ScrollController _institutionScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_loadInstitutions());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sdk = context.read<CitizenSdk?>();
    if (sdk != null && _walletEvents == null) {
      _walletEvents = sdk.events.listen((event) {
        if (event is CitizenSdkWalletChanged) unawaited(_readQualifications());
      });
    }
  }

  /// 此集合只渲染本页颜色；发起提案仍重新查链，不能授予资格。 / This collection only renders the color of this page; the proposal is still re-examined and cannot be qualified.
  Future<void> _readQualifications() async {
    final generation = ++_qualificationGeneration;
    if (mounted) setState(_assignedCids.clear);
    final sdk = context.read<CitizenSdk?>();
    if (sdk == null) return;
    try {
      final wallet = await sdk.getWalletState().result;
      if (wallet.accounts.isEmpty) return;
      final service = InstitutionChainService(chain: sdk);
      final runtime = await service.finalizedRuntime();
      final found = <String>{};
      for (final institution in [
        ..._national,
        ..._provincialCouncils,
        ..._provincialBanks,
      ]) {
        if (!mounted || generation != _qualificationGeneration) return;
        final assignments = await service.walletAssignments(
          institutionIdentityOf(institution),
          wallet.accounts.map((w) => w.accountId),
          at: runtime,
        );
        if (assignments.isNotEmpty) found.add(institution.cidNumber);
      }
      final current = await sdk.getWalletState().result;
      if (!mounted ||
          generation != _qualificationGeneration ||
          current.revision != wallet.revision) {
        return;
      }
      setState(() => _assignedCids.addAll(found));
    } on Object {
      // 读取失败不复用旧机构资格或本机激活记录。 / If the reading fails, the old institution qualification or the local activation record will not be reused.
    }
  }

  @override
  void dispose() {
    _qualificationGeneration++;
    unawaited(_walletEvents?.cancel());
    _institutionScrollController.dispose();
    super.dispose();
  }

  /// 从统一目录按机构码取治理机构,按 orgType 分三组,再叠加本机保存的拖拽顺序。 / Take the governance agency from the unified catalog according to the institutional code, divide it into three groups according to orgType, and then superimpose the drag and drop order saved by the machine.
  Future<void> _loadInstitutions() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      await _repo.directory.ensureSynced();
      if (!mounted) return;
      final all = await _repo.listByCodes(_governanceCodes);
      final national = all
          .where((i) => i.orgType == OrgType.nrc)
          .toList(growable: false);
      final councilsRaw = all
          .where((i) => i.orgType == OrgType.prc)
          .toList(growable: false);
      final banksRaw = all
          .where((i) => i.orgType == OrgType.prb)
          .toList(growable: false);
      final order = await _orderStore.read();
      final councils = applyGovernanceInstitutionOrder(
        councilsRaw,
        order.provincialCouncilCidNumbers,
      );
      final banks = applyGovernanceInstitutionOrder(
        banksRaw,
        order.provincialBankCidNumbers,
      );
      if (!mounted) return;
      setState(() {
        _national = national;
        _provincialCouncils = councils;
        _provincialBanks = banks;
        _loading = false;
      });
      unawaited(_readQualifications());
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '治理机构读取失败，请重试';
      });
    }
  }

  Future<void> _reorderInstitution(
    _GovernanceSectionKind sectionKind,
    int fromIndex,
    int toIndex,
  ) async {
    late final List<Institution> next;
    setState(() {
      if (sectionKind == _GovernanceSectionKind.provincialCouncil) {
        next = reorderGovernanceInstitutions(
          _provincialCouncils,
          fromIndex,
          toIndex,
        );
        _provincialCouncils = next;
      } else {
        next = reorderGovernanceInstitutions(
          _provincialBanks,
          fromIndex,
          toIndex,
        );
        _provincialBanks = next;
      }
    });

    try {
      final orderedCidNumbers = next
          .map((institution) => institution.cidNumber)
          .toList();
      if (sectionKind == _GovernanceSectionKind.provincialCouncil) {
        await _orderStore.writeProvincialCouncilCidNumbers(orderedCidNumbers);
      } else {
        await _orderStore.writeProvincialBankCidNumbers(orderedCidNumbers);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiFailedToSaveGovernance((e).toString()),
          ),
        ),
      );
    }
  }

  void _openWhitepaper() {
    final page =
        widget.whitepaperPageBuilder?.call(context) ??
        const CitizenWhitepaperPage();
    Navigator.of(context).push(FadeSlideRoute<void>(page: page));
  }

  void _toggleSection(_GovernanceSectionKind sectionKind) {
    if (_institutionScrollController.hasClients) {
      _institutionScrollController.jumpTo(0);
    }
    setState(() {
      // 省储委会与省储行共用一个展开状态，结构上禁止两个分类同时展开。 / The Provincial Reserve Bank and the Provincial Reserve Bank share an expansion state, and two classifications are structurally prohibited from unfolding at the same time.
      _expandedSection = _expandedSection == sectionKind ? null : sectionKind;
    });
  }

  Widget _sectionHeader(_GovernanceSectionKind sectionKind) {
    final isCouncil = sectionKind == _GovernanceSectionKind.provincialCouncil;
    return _GovernanceSectionHeader(
      sectionKind: sectionKind,
      title: isCouncil ? '省储委会' : '省储行',
      icon: isCouncil
          ? Icons.groups_2_outlined
          : Icons.account_balance_wallet_outlined,
      iconAsset: isCouncil
          ? _governanceProvincialCouncilIconAsset
          : _governanceProvincialBankIconAsset,
      badgeColor: isCouncil ? AppTheme.primary : AppTheme.primary,
      institutionCount: isCouncil
          ? _provincialCouncils.length
          : _provincialBanks.length,
      expanded: _expandedSection == sectionKind,
      onToggleExpanded: () => _toggleSection(sectionKind),
    );
  }

  Widget _expandedInstitutionGrid() {
    final sectionKind = _expandedSection;
    if (sectionKind == null) return const SizedBox.shrink();
    final isCouncil = sectionKind == _GovernanceSectionKind.provincialCouncil;
    return _GovernanceInstitutionGrid(
      repository: _repo,
      sectionKind: sectionKind,
      icon: isCouncil
          ? Icons.groups_2_outlined
          : Icons.account_balance_wallet_outlined,
      badgeColor: isCouncil ? AppTheme.primary : AppTheme.primary,
      institutions: isCouncil ? _provincialCouncils : _provincialBanks,
      onReorder: (fromIndex, toIndex) =>
          _reorderInstitution(sectionKind, fromIndex, toIndex),
      assignedCids: _assignedCids,
      onReturnFromDetail: () => unawaited(_readQualifications()),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 顶部双卡和两个分类标题固定，唯一滚动区只承载当前展开分类的卡片。 / The top double card and two classification titles are fixed, and the only scrolling area only carries the cards currently unfolded classification.
    // 页面结构先于本地目录读取出现，避免公民二级导航切换时只剩整页转圈。 / The page structure appears before the local directory reading, so as to avoid the whole page turning around when the citizen's second-level navigation is switched.
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            16,
            AppLayout.citizenSubtabFirstRowTopInset,
            16,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 白皮书与国家储委会固定为等宽等高双列，异步读取期间也不改变首屏结构。 / The white paper and the National Reserve Committee are fixed as double columns of equal width and height, and the structure of the first screen will not be changed during asynchronous reading.
              SizedBox(
                height: AppLayout.scaled(
                  context,
                  AppLayout.citizenSubtabFirstRowHeight,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _whitepaperCard()),
                    SizedBox(width: AppLayout.scaled(context, 8)),
                    Expanded(child: _nationalCouncilCard()),
                  ],
                ),
              ),
              if (_loading) ...[
                SizedBox(height: AppLayout.scaled(context, 8)),
                Text(
                  Language.of(context).uiReadingGovernanceBody,
                  style: TextStyle(color: AppTheme.textTertiary),
                ),
              ] else if (_loadError != null) ...[
                SizedBox(height: AppLayout.scaled(context, 8)),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _loadError!,
                        style: const TextStyle(color: AppTheme.textTertiary),
                      ),
                    ),
                    TextButton(
                      onPressed: _loadInstitutions,
                      child: Text(Language.of(context).retry),
                    ),
                  ],
                ),
              ],
              SizedBox(height: AppLayout.scaled(context, 20)),
              _sectionHeader(_GovernanceSectionKind.provincialCouncil),
              if (_expandedSection !=
                  _GovernanceSectionKind.provincialCouncil) ...[
                SizedBox(height: AppLayout.scaled(context, 8)),
                _sectionHeader(_GovernanceSectionKind.provincialBank),
              ],
              SizedBox(height: AppLayout.scaled(context, 8)),
              Expanded(
                child: SingleChildScrollView(
                  key: const ValueKey('governance-institution-scroll-view'),
                  controller: _institutionScrollController,
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 24),
                  ),
                  child: _expandedInstitutionGrid(),
                ),
              ),
              if (_expandedSection ==
                  _GovernanceSectionKind.provincialCouncil) ...[
                SizedBox(height: AppLayout.scaled(context, 8)),
                _sectionHeader(_GovernanceSectionKind.provincialBank),
              ],
              SizedBox(height: AppLayout.scaled(context, 10)),
            ],
          ),
        ),
        if (_loading)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              key: const ValueKey('governance-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          ),
      ],
    );
  }

  Widget _whitepaperCard() {
    return InkWell(
      onTap: _openWhitepaper,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: Container(
        key: const ValueKey<String>('citizen-whitepaper-card'),
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.22)),
        ),
        padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(10)),
        child: Row(
          children: [
            Container(
              width: AppLayout.scaledValue(30),
              height: AppLayout.scaledValue(30),
              decoration: BoxDecoration(
                color: const Color(0xFFE1F5EE),
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
              ),
              child: Icon(
                Icons.menu_book,
                size: AppLayout.scaledValue(17),
                color: const Color(0xFF0F6E56),
              ),
            ),
            SizedBox(width: AppLayout.scaled(context, 8)),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  Language.of(context).uiCitizenChainWhitePaper,
                  key: const ValueKey<String>('citizen-whitepaper-title'),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14),
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.primary,
                  ),
                ),
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaledValue(18),
              color: AppTheme.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _nationalCouncilCard() {
    final institution = _national.isEmpty ? null : _national.first;
    final enabled = institution != null;
    final isAdmin =
        institution != null && _assignedCids.contains(institution.cidNumber);
    final card = Container(
      key: institution == null
          ? const ValueKey('governance_national_card_placeholder')
          : ValueKey('governance_national_card_${institution.cidNumber}'),
      decoration: AppTheme.cardDecoration(selected: isAdmin),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: institution == null
              ? null
              : () async {
                  // 机构详情沿用当前目录及平台标准路由，保留iOS交互式侧滑返回。 / The details of the institution follow the current directory and platform standard routing, and keep the iOS interactive side-slide return.
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => InstitutionDetailPage(
                        cidNumber: institution.cidNumber,
                        repository: _repo,
                      ),
                    ),
                  );
                  if (mounted) setState(() {});
                },
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaled(context, 10),
            ),
            child: Row(
              children: [
                _GovernanceIconBadge(
                  icon: Icons.account_balance,
                  color: enabled ? AppTheme.primary : AppTheme.textTertiary,
                  boxSize: AppLayout.scaled(context, 30),
                  iconSize: AppLayout.scaled(context, 16),
                ),
                SizedBox(width: AppLayout.scaled(context, 8)),
                Expanded(
                  child: Text(
                    institution?.shortName ??
                        Language.of(context).stateReserveCommittee,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                      color: enabled
                          ? AppTheme.textPrimary
                          : AppTheme.textTertiary,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  size: AppLayout.scaled(context, 18),
                  color: AppTheme.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return enabled ? PressableCard(child: card) : card;
  }
}

class _GovernanceSectionHeader extends StatelessWidget {
  const _GovernanceSectionHeader({
    required this.sectionKind,
    required this.title,
    required this.icon,
    required this.badgeColor,
    required this.institutionCount,
    required this.expanded,
    required this.onToggleExpanded,
    this.iconAsset,
  });

  final _GovernanceSectionKind sectionKind;
  final String title;
  final IconData icon;
  final String? iconAsset;
  final Color badgeColor;
  final int institutionCount;
  final bool expanded;
  final VoidCallback onToggleExpanded;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _GovernanceIconBadge(
          icon: icon,
          iconAsset: iconAsset,
          color: badgeColor,
          boxSize: 28,
          iconSize: AppLayout.scaled(context, 16),
        ),
        SizedBox(width: AppLayout.scaled(context, 10)),
        Text(
          '$title（$institutionCount）',
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 16),
            fontWeight: FontWeight.w700,
            color: AppTheme.textPrimary,
          ),
        ),
        const Spacer(),
        IconButton(
          key: ValueKey('governance_section_toggle_${sectionKind.name}'),
          tooltip: expanded ? '折叠$title' : '展开$title',
          visualDensity: VisualDensity.compact,
          constraints: BoxConstraints.tightFor(
            width: AppLayout.scaled(context, 32),
            height: AppLayout.scaled(context, 32),
          ),
          onPressed: onToggleExpanded,
          icon: Icon(
            expanded ? Icons.keyboard_arrow_down : Icons.chevron_right,
            size: AppLayout.scaled(context, 24),
            color: AppTheme.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _GovernanceInstitutionGrid extends StatelessWidget {
  const _GovernanceInstitutionGrid({
    required this.repository,
    required this.sectionKind,
    required this.icon,
    required this.badgeColor,
    required this.institutions,
    required this.onReorder,
    required this.assignedCids,
    required this.onReturnFromDetail,
  });

  final _GovernanceSectionKind sectionKind;
  final IconData icon;
  final Color badgeColor;
  final List<Institution> institutions;
  final Set<String> assignedCids;
  final Future<void> Function(int fromIndex, int toIndex) onReorder;
  final VoidCallback onReturnFromDetail;

  final InstitutionRepository repository;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <= 0) return const SizedBox.shrink();
        const crossAxisCount = 2;
        const crossAxisSpacing = 8.0;
        final childAspectRatio = constraints.maxWidth < 360 ? 2.6 : 2.9;
        // 网格自身不滚动，由治理页唯一滚动区承载当前展开分类的卡片。 / The grid itself does not scroll, and the only scrolling area of the governance page carries the cards currently developed and classified.
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: institutions.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: AppLayout.scaled(context, 8),
            crossAxisSpacing: crossAxisSpacing,
            childAspectRatio: childAspectRatio,
          ),
          itemBuilder: (context, index) {
            final inst = institutions[index];
            final isAdmin = assignedCids.contains(inst.cidNumber);
            final card = _GovernanceCard(
              repository: repository,
              institution: inst,
              icon: icon,
              badgeColor: badgeColor,
              isAdmin: isAdmin,
              pressAnimationEnabled: false,
              onReturnFromDetail: onReturnFromDetail,
            );
            return _GovernanceReorderableCard(
              repository: repository,
              sectionKind: sectionKind,
              index: index,
              institution: inst,
              icon: icon,
              badgeColor: badgeColor,
              isAdmin: isAdmin,
              onReturnFromDetail: onReturnFromDetail,
              onReorder: onReorder,
              child: card,
            );
          },
        );
      },
    );
  }
}

class _GovernanceReorderableCard extends StatelessWidget {
  const _GovernanceReorderableCard({
    required this.repository,
    required this.sectionKind,
    required this.index,
    required this.institution,
    required this.icon,
    required this.badgeColor,
    required this.isAdmin,
    required this.onReorder,
    required this.child,
    this.onReturnFromDetail,
  });

  final _GovernanceSectionKind sectionKind;
  final int index;
  final Institution institution;
  final IconData icon;
  final Color badgeColor;
  final bool isAdmin;
  final Future<void> Function(int fromIndex, int toIndex) onReorder;
  final Widget child;
  final VoidCallback? onReturnFromDetail;

  final InstitutionRepository repository;

  @override
  Widget build(BuildContext context) {
    return DragTarget<_GovernanceDragData>(
      onWillAcceptWithDetails: (details) {
        final data = details.data;
        return data.sectionKind == sectionKind && data.index != index;
      },
      onAcceptWithDetails: (details) {
        final data = details.data;
        unawaited(onReorder(data.index, index));
      },
      builder: (context, candidateData, rejectedData) {
        final highlighted = candidateData.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: highlighted
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(color: badgeColor, width: 1.5),
                )
              : null,
          child: LongPressDraggable<_GovernanceDragData>(
            data: _GovernanceDragData(sectionKind: sectionKind, index: index),
            feedback: Material(
              color: Colors.transparent,
              child: SizedBox(
                width: AppLayout.scaled(context, 190),
                height: AppLayout.scaled(context, 64),
                child: Opacity(
                  opacity: 0.92,
                  child: _GovernanceCard(
                    repository: repository,
                    institution: institution,
                    icon: icon,
                    badgeColor: badgeColor,
                    isAdmin: isAdmin,
                    navigationEnabled: false,
                    pressAnimationEnabled: false,
                    onReturnFromDetail: onReturnFromDetail,
                  ),
                ),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.35, child: child),
            child: child,
          ),
        );
      },
    );
  }
}

class _GovernanceCard extends StatelessWidget {
  const _GovernanceCard({
    required this.repository,
    required this.institution,
    required this.icon,
    required this.badgeColor,
    this.isAdmin = false,
    this.navigationEnabled = true,
    this.pressAnimationEnabled = true,
    this.onReturnFromDetail,
  });

  final Institution institution;
  final IconData icon;
  final Color badgeColor;
  final bool isAdmin;
  final bool navigationEnabled;
  final bool pressAnimationEnabled;
  final VoidCallback? onReturnFromDetail;

  final InstitutionRepository repository;

  @override
  Widget build(BuildContext context) {
    final card = Container(
      decoration: AppTheme.cardDecoration(selected: isAdmin),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: navigationEnabled
              ? () async {
                  // 机构详情沿用当前目录及平台标准路由，保留iOS交互式侧滑返回。 / The details of the institution follow the current directory and platform standard routing, and keep the iOS interactive side-slide return.
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => InstitutionDetailPage(
                        cidNumber: institution.cidNumber,
                        repository: repository,
                      ),
                    ),
                  );
                  onReturnFromDetail?.call();
                }
              : null,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaled(context, 12),
              vertical: AppLayout.scaled(context, 10),
            ),
            child: Row(
              children: [
                Expanded(
                  // 机构卡片不再显示名称左侧图标，只保留名称和右箭头。 / The institution card no longer displays the left icon of the name, but only the name and right arrow are retained.
                  child: Text(
                    institution.shortName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      fontWeight: FontWeight.w500,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  size: AppLayout.scaled(context, 16),
                  color: AppTheme.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!pressAnimationEnabled) {
      return card;
    }
    return PressableCard(child: card);
  }
}

class _GovernanceIconBadge extends StatelessWidget {
  const _GovernanceIconBadge({
    required this.icon,
    required this.color,
    required this.boxSize,
    required this.iconSize,
    this.iconAsset,
  });

  final IconData icon;
  final String? iconAsset;
  final Color color;
  final double boxSize;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final asset = iconAsset;
    return Container(
      width: boxSize,
      height: boxSize,
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(7)),
      ),
      child: Center(
        // 省储委会/省储行使用指定 SVG 图案；国家储委会使用 Material 图标。 / The Provincial Reserve Bank uses the designated SVG pattern; the National Reserve Bank uses the Material icon.
        child: asset == null
            ? Icon(icon, size: iconSize, color: color)
            : SvgPicture.asset(
                asset,
                width: iconSize,
                height: iconSize,
                colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
              ),
      ),
    );
  }
}

// 展示尚未开放的公权选举说明。 / Display the description of the public power election that has not been opened yet.

/// 公权选举 tab 未开放视图。 / The public power election tab is not open view.
///
/// `election-vote` 已具备通用投票、快照、计票和结果能力，但具体候选条件、目标岗位、 / `election-vote` has the ability of general voting, snapshot, vote counting and results, but the specific candidate conditions, target positions,
/// 席位、任期和结果写回必须由对应公权选举业务模块提供。具体模块落地前不开放假入口。 / Seats, terms and results must be provided by the corresponding public power election business module. The fake entrance will not be opened before the landing of the specific module.
class ElectionTab extends StatelessWidget {
  const ElectionTab({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaled(context, 32),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.how_to_vote_outlined,
              size: AppLayout.scaled(context, 48),
              color: AppTheme.textTertiary,
            ),
            SizedBox(height: AppLayout.scaled(context, 14)),
            Text(
              Language.of(context).uiElection,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 17),
                fontWeight: FontWeight.w700,
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 8)),
            Text(
              Language.of(context).uiTheSpecificPublicElection,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 13),
                color: AppTheme.textTertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 读取随包白皮书和原图，提供离线目录及章节跳转。 / Read the package white paper and original drawings, and provide offline catalogs and chapter jumps.

/// 构建时从CitizenChainWhitepaper.md及原始SVG生成，随App内置，不访问官网。 / When building, it is generated from CitizenChainWhitepaper.md and the original SVG, built-in with the App, and does not visit the official website.
const String citizenWhitepaperAsset =
    'packages/citizen_assets/documents/whitepaper.md';

Future<String>? _document;

// 一次进程复用成功正文；加载失败不缓存，页面重试仍读同一包内资源。 / Reuse successfully loaded content for the lifetime of the process. Do not cache load failures; page retries still read the same bundled resource.
Future<String> _readWhitepaper() async {
  final pending = _document ??= rootBundle
      .loadString(citizenWhitepaperAsset)
      .then(citizenWhitepaperHtml);
  try {
    return await pending;
  } catch (_) {
    if (identical(_document, pending)) _document = null;
    rethrow;
  }
}

// 目录直达链接和正文标题使用相同锚点规则，保持离线跳转一致。 / The directory direct link and the body title use the same anchor point rule to keep the offline jump consistent.
String _headingId(String text) => text
    .split(RegExp(r'<br\s*/?>', caseSensitive: false))
    .first
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll(RegExp(r'[^a-zA-Z0-9\u3400-\u9fff_-]'), '')
    .toLowerCase();

// 保留原文中英标题；中文锚点与原文目录一致。 / Keep the original Chinese and English titles; the Chinese anchor points are consistent with the original table of contents.
class _WhitepaperHeading extends md.HeaderSyntax {
  const _WhitepaperHeading();

  @override
  md.Node parse(md.BlockParser parser) {
    final heading = super.parse(parser) as md.Element;
    heading.generatedId = _headingId(heading.textContent);
    return heading;
  }
}

// 原文为对齐而围栏包裹的标准Markdown表格仍按表格展示，真正代码保持原样。 / The standard Markdown table, which is originally aligned and fenced, is still displayed according to the table, and the real code remains as it is.
class _WhitepaperCodeBlock extends md.FencedCodeBlockSyntax {
  const _WhitepaperCodeBlock();

  @override
  md.Node parse(md.BlockParser parser) {
    final original = super.parse(parser);
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parseLines(original.textContent.split('\n'));
    if (nodes.length == 1) {
      final table = nodes.single;
      if (table is md.Element && table.tag == 'table') return table;
    }
    return original;
  }
}

@visibleForTesting
String citizenWhitepaperHtml(String markdown) {
  if (markdown.trim().isEmpty) throw const FormatException('白皮书正文为空');
  // 原文没有下级链接的折叠项改为正文锚点，不改动同源白皮书。 / The folding item without sub-links in the original text should be changed to the body anchor point, and the white paper of the same source will not be changed.
  final document = markdown.replaceAllMapped(
    RegExp(r'<details>\s*<summary>([^<]+)</summary>\s*</details>'),
    (match) {
      final title = match[1]!;
      final anchor = Uri.encodeComponent(_headingId(title));
      return '<a class="whitepaper-toc-leaf" href="#$anchor">$title</a>';
    },
  );
  final body = md.markdownToHtml(
    document,
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: const [_WhitepaperHeading(), _WhitepaperCodeBlock()],
  );
  final primary =
      '#${AppTheme.primary.toARGB32().toRadixString(16).substring(2).toUpperCase()}';
  return '''<!doctype html><html lang="zh-CN"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
<style>
html{scroll-behavior:smooth}
body{margin:0;background:#f6f8f7;color:#183e36;font-family:system-ui,sans-serif;font-size:16px;line-height:1.8;overflow-wrap:anywhere}
article{max-width:1100px;margin:auto;padding:16px 20px 48px}h1{font-size:26px}h2{font-size:22px}h3,h4{font-size:18px}
h1,h2,h3,h4,h5,h6{line-height:1.5;scroll-margin-top:16px}a{color:$primary}img{max-width:100%;height:auto}
table,pre{display:block;max-width:100%;overflow-x:auto}table{border-collapse:collapse;font-size:14px}th,td{border:1px solid #ccd8d2;padding:8px;min-width:72px}
pre{padding:12px;background:#eaf0ec;font-size:13px;white-space:pre;overflow-wrap:normal}code{font-family:monospace}
ul:has(details),ul:has(.whitepaper-toc-leaf){position:relative;left:-25px}
li:has(details),li:has(.whitepaper-toc-leaf){list-style:none}
summary,.whitepaper-toc-leaf{display:grid;grid-template-columns:12px minmax(0,1fr);column-gap:8px;align-items:start}
summary{list-style:none}summary::-webkit-details-marker{display:none}
summary::before{content:'▸';text-align:center}details[open]>summary::before{content:'▾'}
.whitepaper-toc-leaf{font-weight:600;text-decoration:none}.whitepaper-toc-leaf::before{content:''}
.whitepaper-to-top{display:grid;place-items:center;padding:0;line-height:1;position:fixed;right:30px;bottom:30px;border:0;border-radius:999px;width:42px;height:42px;font-size:18px;background:$primary;color:#fff;box-shadow:0 8px 18px ${primary}40;z-index:50;text-decoration:none}
details{margin:8px 0}summary{cursor:pointer;font-weight:600}details a{display:block;padding-left:20px}
.whitepaper-title-en,.whitepaper-heading-en,.whitepaper-en{color:#60756b;font-size:.85em;font-weight:400}
</style></head><body><article id="whitepaper-top">$body</article><a class="whitepaper-to-top" href="#whitepaper-top" aria-label="回到顶部" title="回到顶部">↑</a></body></html>''';
}

/// 只允许离线文档及其页内锚点导航，正文链接不打开在线页面。 / Only offline documents and their in-page anchor navigation are allowed, and the body link does not open the online page.
@visibleForTesting
bool isCitizenWhitepaperNavigationAllowed(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null) return false;
  return uri.scheme == 'about' && uri.path == 'blank' ||
      uri.scheme.isEmpty && uri.path.isEmpty && uri.fragment.isNotEmpty;
}

class CitizenWhitepaperPage extends StatefulWidget {
  const CitizenWhitepaperPage({super.key});

  @override
  State<CitizenWhitepaperPage> createState() => _CitizenWhitepaperPageState();
}

class _CitizenWhitepaperPageState extends State<CitizenWhitepaperPage> {
  late final WebViewController _controller;
  var _loadingProgress = 0;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.disabled)
      ..setBackgroundColor(AppTheme.scaffoldBg)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (!mounted) return;
            setState(() => _loadingProgress = progress);
          },
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _loadError = null;
              _loadingProgress = 0;
            });
          },
          onPageFinished: (_) {
            if (!mounted) return;
            setState(() => _loadingProgress = 100);
          },
          onWebResourceError: (error) {
            // iframe/图片等子资源错误不得覆盖已成功显示的主文档。 / Sub-resource errors such as iframe/pictures must not override the main document that has been successfully displayed.
            if (error.isForMainFrame != true || !mounted) return;
            setState(() => _loadError = '白皮书加载失败，请重试');
          },
          onNavigationRequest: (request) =>
              isCitizenWhitepaperNavigationAllowed(request.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
        ),
      );
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loadError = null;
      _loadingProgress = 0;
    });
    try {
      final html = await _readWhitepaper();
      if (!mounted) return;
      await _controller.loadHtmlString(html, baseUrl: 'about:blank');
    } catch (_) {
      if (mounted) setState(() => _loadError = '白皮书加载失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _loadError;
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiCitizenChainWhitePaper1792),
        centerTitle: true,
      ),
      body: Stack(
        children: [
          if (error == null)
            WebViewWidget(controller: _controller)
          else
            Center(
              child: Padding(
                padding: EdgeInsets.all(AppLayout.scaled(context, 24)),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.description_outlined,
                      color: AppTheme.textTertiary,
                      size: 40,
                    ),
                    SizedBox(height: AppLayout.scaled(context, 12)),
                    Text(
                      error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppTheme.textSecondary),
                    ),
                    SizedBox(height: AppLayout.scaled(context, 12)),
                    FilledButton(
                      onPressed: _load,
                      child: Text(Language.of(context).retry),
                    ),
                  ],
                ),
              ),
            ),
          if (error == null && _loadingProgress < 100)
            LinearProgressIndicator(
              key: const ValueKey('citizen-whitepaper-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
              value: _loadingProgress == 0 ? null : _loadingProgress / 100,
            ),
        ],
      ),
    );
  }
}
