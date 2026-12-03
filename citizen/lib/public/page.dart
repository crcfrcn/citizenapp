import 'package:citizen_sdk/citizen_sdk.dart' show CitizenNetwork;
// 公共目录、城市机构及任职页面。 / Public directory, urban institutions and job pages.

import 'package:citizen_storage/user.dart' as app_store show Entity;
import 'package:provider/provider.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:citizen_citizen/institution/page.dart'
    show InstitutionDetailPage, InstitutionAssignmentsPage;
import 'package:citizen_citizen/institution/service.dart'
    show InstitutionRepository;
import 'package:citizen_citizen/public/service.dart'
    show PublicInstitutionRepository;
import 'package:citizen_citizen/public/data.dart'
    show PublicProvinceItem, provinceFullNameByCode, publicProvinceItems;
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_system/theme.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_citizen/institution/data.dart'
    show InstitutionIdentity, InstitutionPersonView, InstitutionRole;
import 'package:language/language.dart';

// 展示关注及省市公权目录，连接城市列表和机构详情。 / Display the directory of public rights of concern and provinces and cities, and connect the list of cities and the details of institutions.

/// 公民-公权 tab:公权机构目录浏览 + 订阅(批量读取与快照)。 / Citizen-Public Power tab: Public Power Organization Directory Browsing + Subscription (Batch Reading and Snapshot).
///
/// 左侧导航——「关注」**钉顶固定不滚**,下方 43 省可上下滚动;展示去"省" / Navigation on the left - "Follow" ** The top of the nail is fixed and does not roll **, the bottom 43 provinces can be scrolled up and down; display goes to "saving"
/// (匹配仍用全名)。右侧按选中项展示:关注=我订阅的机构(跨省扁平);某省=该省市列表 / (The full name is still used for matching). Display by selected items on the right: Follow = the institution I subscribe to (cross-provincial flat); a province = list of cities in the province
/// (点市进机构列表)。**读全程本地优先(秒开),在线增量丢后台**,绝不阻塞转圈。 / (List of institutions entering the market). **Read the whole process locally first (open in seconds), online increments lose the background**, never block the circle.
class PublicTab extends StatefulWidget {
  const PublicTab({super.key, this.repository, this.cidNumberProvider});

  /// 测试注入;生产为本地 Isar 实现。 / Test injection; production is implemented for local Isar.
  final PublicInstitutionRepository? repository;

  /// 当前已注册公民的永久 CID；关注关系按 CID 隔离，换绑账户后保持不变。 / The permanent CID of currently registered citizens; the concern relationship is isolated according to CID, and it remains unchanged after changing the binding account.
  final Future<String?> Function()? cidNumberProvider;

  @override
  State<PublicTab> createState() => _PublicPageState();
}

/// 关注分组的固定标签(置顶,非省份)。 / Pay attention to the fixed tags of the group (pinned, non-provincial).
const String _kFollowGroup = '关注';

/// 市列表行 view-model:city_code(查询/导航键)+ 预 join 的市名(显示)。 / City list line view-model:city_code (query/navigation key) + pre-join city name (display).
///
/// (行政区目录):机构只存 code,市名查字典 join。**不在 widget build 里 / (Administrative District Directory): The institution only stores the code, and the city name checks the dictionary join. ** Not in widget build
/// await**——在 state 层预 join 成此 view-model,UI 直接读 [name]。 / Await** - pre-join into this view-model at the state layer, and the UI reads [name] directly.
class _CityVm {
  const _CityVm({required this.code, required this.name});
  final String code;
  final String name;
}

class _PublicPageState extends State<PublicTab> {
  late final PublicInstitutionRepository _repo =
      widget.repository ?? PublicInstitutionRepository();

  /// 统一详情页入口仓库门面(包装目录仓库;机构界面整合)。 / Unified details page entrance repository facade (packaging catalog repository; institutional interface integration).
  late final InstitutionRepository _institutionRepo = InstitutionRepository(
    network: context.read<CitizenNetwork>(),
    directory: _repo,
  );

  List<PublicProvinceItem> _provinces = const [];

  /// 当前选中:`关注` 或省 code;省名/展示名由 [_selectedProvince] 解析。 / Currently selected: `Follow' or province code; province name/display name is parsed by [_selectedProvince].
  String _selected = _kFollowGroup;
  String? _subscriberCidNumber;

  List<_CityVm> _cities = const [];
  List<app_store.Entity> _subscribed = const [];

  /// 已 join 的各省市列表内存缓存:再次进入同一省直接秒显,不重跑、不转圈。 / Memory cache of the list of provinces and cities that have been joined: enter the same province again and display directly in seconds, without rerunning or circling.
  /// 后台增量刷新成功后回写本缓存,保证再次进入既快又新。 / After the background incremental refresh is successful, write back the book cache to ensure that it is both fast and new to enter again.
  final Map<String, List<_CityVm>> _cityCache = {};

  /// 关注分组每条机构的预 join 所属地(cid_number → 「省名·市名」)。 / Pay attention to the pre-join place of each group organization (cid_number → "provincial name·city name").
  Map<String, String> _subscribedArea = const {};
  bool _contentLoading = true;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    // 固定省份导航不依赖身份或目录读取，首帧直接提供完整页面定位。 / Fixed province navigation does not depend on identity or directory reading, and the first frame directly provides full page positioning.
    _provinces = publicProvinceItems();
    unawaited(_bootstrap());
  }

  Future<String?> _resolveCidNumber() async {
    final provider = widget.cidNumberProvider;
    if (provider != null) return provider();
    final identity = await context.read<CurrentUserContext>().resolve();
    return identity?.cidNumber;
  }

  Future<void> _bootstrap() async {
    // 后台版本驱动增量同步数据包 + 行政区字典(包版本变了就增量刷新,非阻塞)。 / The background version drives incremental synchronous packet + administrative dictionary (incremental refresh when the package version changes, non-blocking).
    // 关键:同步是后台任务,但**完成后必须回刷当前视图**——首装时 4.2 万条行政区 / Synchronization runs in the background, but must refresh the current view when it finishes: during the initial import, the 42,000 administrative-region
    // 字典还在灌 Isar,市名会暂时回退 code(001),字典就绪后须清脏缓存重新 join, / The dictionary is still filling Isar, and the city name will temporarily retreat code(001). After the dictionary is ready, you must clear the dirty cache and rejoin.
    // 否则永远停在001；字典同步完成后需要刷新市名。 / Otherwise, it will stop at 001 forever; you need to refresh the city name after the dictionary synchronization is completed.
    unawaited(_syncThenRefresh());
    String? cidNumber;
    try {
      cidNumber = await _resolveCidNumber();
    } on Object {
      // 浏览公权目录不以身份缓存为前置条件；解析失败按未登录展示关注空态。 / Browsing the public directory does not use identity cache as a precondition; parsing failure shows the blank state of attention as not logged in.
      cidNumber = null;
    }
    if (!mounted) return;
    setState(() => _subscriberCidNumber = cidNumber);
    await _selectGroup(_kFollowGroup);
  }

  /// 后台对账 finalized 链快照数据包 + 行政区字典,**完成后回刷当前视图**。 / Background reconciliation finalized chain snapshot packet + administrative dictionary, **flash the current view after completion**.
  ///
  /// `ensureSynced` 首装要把 4.2 万条行政区字典灌进 Isar(秒级~十几秒), / On first installation, ensureSynced imports 42,000 administrative-region dictionary entries into Isar, taking several seconds to over ten seconds,
  /// 期间 `cityNameMap` 查到的是空字典 → 市名回退 code。等灌完后丢弃「字典未就绪时 / During this period, `cityNameMap` found an empty dictionary → city name return code. After filling, throw it away when the dictionary is not ready.
  /// join 的脏市名缓存」,按当前选中(关注/某省)用就绪字典重新 join,消除持续显示 001。 / The dirty city name cache of join", click the current selection (follow/a province) and re-join with the ready dictionary, and eliminate the continuous display 001.
  Future<void> _syncThenRefresh() async {
    try {
      await _repo.ensureSynced();
    } on Object {
      return;
    }
    if (!mounted) return;
    _cityCache
        .clear(); // 关键:清掉灌库未完成时缓存的脏市名(001)。 / Key: Clear the dirty market name (001) cached when the irrigation is not completed.
    await _selectGroup(_selected);
  }

  Future<void> _selectGroup(String group) async {
    try {
      if (group == _kFollowGroup) {
        setState(() {
          _selected = group;
          _contentLoading = true;
          _contentError = null;
        });
        final subs = _subscriberCidNumber == null
            ? <app_store.Entity>[]
            : await _repo.listSubscribed(_subscriberCidNumber!);
        // 预 join 关注机构的所属地(省名·市名),不在 build 里 await。 / Pre-join the place where the institution belongs (provincial name and city name), not in build await.
        final areas = <String, String>{};
        for (final inst in subs) {
          areas[inst.cidNumber] = await _repo.areaPath(
            provinceCode: inst.provinceCode,
            cityCode: inst.cityCode,
          );
        }
        if (!mounted) return;
        setState(() {
          _subscribed = subs;
          _subscribedArea = areas;
          _contentLoading = false;
        });
        return;
      }
      // 省(group=省 code):命中内存缓存 → **秒显不转圈**;未命中时保留页面结构读本地一次。 / Save (group=savince code): hit the memory cache → **second display does not turn around**; when not hit, keep the page structure and read locally once.
      // 之后后台增量刷新(成功会回写缓存与列表)。 / After that, the background incremental refresh (the cache and list will be written back to the success).
      final cached = _cityCache[group];
      setState(() {
        _selected = group;
        _contentError = null;
        _cities = cached ?? const [];
        _contentLoading = cached == null;
      });
      if (cached == null) {
        final localCities = await _loadCityVms(group);
        if (!mounted || _selected != group) return;
        // 加固:字典就绪(至少一个市 join 到非 code 的真名)才写缓存;首装字典未灌完时 / Reinforcement: The dictionary is ready (at least one city join to the real name of the non-code) before writing the cache; when the first dictionary is not filled
        // 市名全回退 code,这种脏列表不入缓存,等 _syncThenRefresh 灌完后重 join。 / The city name is full of backcode. This kind of dirty list is not cached. Wait for _syncThenRefresh to join again after filling.
        final dictReady = localCities.any((c) => c.name != c.code);
        if (dictReady) _cityCache[group] = localCities;
        setState(() {
          _cities = localCities;
          _contentLoading = false;
        });
      }
      unawaited(_refreshProvince(group));
    } on Object {
      if (!mounted || _selected != group) return;
      setState(() {
        _contentLoading = false;
        _contentError = '公权机构目录读取失败，请稍后重试';
      });
    }
  }

  /// 读某省市 code 列表 + **一次批量 join 市名**(消 N+1)成 view-model。 / Read the code list of a province and city + ** batch join the city name** (extinure N+1) into a view-model.
  Future<List<_CityVm>> _loadCityVms(String provinceCode) async {
    final codes = await _repo.listCities(provinceCode);
    if (codes.isEmpty) return const [];
    // 一次取全省市名映射,避免逐市查字典的 N+1(批量读取与快照)。 / Take the mapping of the name of the whole province and city at a time to avoid N+1 (batch reading and snapshot) of the dictionary city by city.
    final nameMap = await _repo.cityNameMap(provinceCode);
    return codes
        .map((code) {
          // 字典名缺失(null)或为空串都回退 code,绝不渲染留白(行政区目录 字典 join)。 / The dictionary name is missing (null) or the code is empty, and the blank is never rendered (administrative district directory dictionary join).
          final joined = nameMap[code];
          return _CityVm(
            code: code,
            name: (joined != null && joined.isNotEmpty) ? joined : code,
          );
        })
        .toList(growable: false);
  }

  /// 按省 code 刷新本地 finalized 链快照索引；省名只用于展示。 / Refresh the local finalized chain snapshot index by provincial code; the provincial name is only used for display.
  Future<void> _refreshProvince(String provinceCode) async {
    try {
      await _repo.refreshProvince(provinceFullNameByCode(provinceCode));
      final cities = await _loadCityVms(provinceCode);
      // 加固同 _selectGroup:字典就绪才回写缓存,避免缓存住字典未就绪时的脏 code。 / Reinforce the same _selectGroup: Write back the cache when the dictionary is ready to avoid caching the dirty code when the dictionary is not ready.
      final dictReady = cities.any((c) => c.name != c.code);
      if (dictReady) _cityCache[provinceCode] = cities;
      if (!mounted || _selected != provinceCode) return;
      setState(() => _cities = cities);
    } on Exception {
      if (!mounted || _selected != provinceCode) return;
      if (_cities.isEmpty) {
        setState(() => _contentError = '目录同步失败,请检查 CID 连接后重试');
      }
    }
  }

  /// 当前选中的省条目(非"关注"时);未命中返回 null。 / The currently selected provincial entry (when not "following"); failed to return null.
  PublicProvinceItem? get _selectedProvince {
    for (final p in _provinces) {
      if (p.code == _selected) return p;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_contentLoading)
          LinearProgressIndicator(
            key: const ValueKey('public-directory-load-progress'),
            minHeight: AppLayout.scaled(context, 2),
          ),
        // 标题与治理 tab"治理机构"对称。 / The title is symmetrical with the governance tab "Governance Agency".
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Text(
            Language.of(context).uiPublicInstitutions,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 22),
              fontWeight: FontWeight.w700,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ProvinceRail(
                provinces: _provinces,
                selectedCode: _selected,
                onSelectFollow: () => _selectGroup(_kFollowGroup),
                onSelectProvince: (code) => _selectGroup(code),
              ),
              Expanded(child: _buildContent()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildContent() {
    if (_contentLoading) {
      return Center(
        child: Text(
          Language.of(context).uiReadingPublicAuthorityDirectory,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_selected == _kFollowGroup && _contentError != null) {
      return _emptyHint(
        icon: Icons.cloud_off_outlined,
        title: _contentError!,
        subtitle: '稍后重试，公权目录浏览不受身份状态阻塞',
      );
    }
    if (_selected == _kFollowGroup) {
      return _buildFollowList();
    }
    return _buildCityList();
  }

  Widget _buildFollowList() {
    if (_subscribed.isEmpty) {
      return _emptyHint(
        icon: Icons.bookmark_border,
        title: '还没有关注的公权机构',
        subtitle: '进入机构详情页,点右上角订阅即可加入关注',
      );
    }
    return ListView.separated(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(8)),
      itemCount: _subscribed.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.divider),
      itemBuilder: (context, i) {
        final inst = _subscribed[i];
        return _InstitutionTile(
          title: inst.shortName,
          // 预 join 的所属地(省名·市名),字典缺失回退 code(repo 已兜底)。 / Prejoined location text (province and city names); fall back to the code if dictionary data is missing, as the repository already does.
          subtitle: _subscribedArea[inst.cidNumber] ?? '',
          onTap: () => _openDetail(inst.cidNumber),
        );
      },
    );
  }

  Widget _buildCityList() {
    final provinceDisplay = _selectedProvince?.provinceDisplayName ?? _selected;
    if (_cities.isEmpty) {
      return _emptyHint(
        icon: _contentError != null
            ? Icons.cloud_off_outlined
            : Icons.location_city_outlined,
        title: _contentError ?? '$provinceDisplay 暂无可显示的公权机构',
        subtitle: _contentError != null ? '稍后重试,或先在桌面端生成数据包' : '目录尚未同步或该省无机构数据',
      );
    }
    return ListView.separated(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(8)),
      itemCount: _cities.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.divider),
      itemBuilder: (context, i) {
        final city = _cities[i];
        return _InstitutionTile(
          // 市卡片只显市名「xx市」;进入后由列表页顶部展示「xx市公权机构」。 / The city card only shows the city name "xx City"; after entering, "xx City Public Authority" is displayed at the top of the list page.
          title: city.name,
          trailing: Icon(
            Icons.chevron_right,
            color: AppTheme.textTertiary,
            size: AppLayout.scaled(context, 20),
          ),
          onTap: () => _openCity(city),
        );
      },
    );
  }

  void _openCity(_CityVm city) {
    final province = _selectedProvince;
    if (province == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CityInstitutionListPage(
          provinceCode: province.code,
          cityCode: city.code,
          cityName: city.name,
          repository: _repo,
        ),
      ),
    );
  }

  void _openDetail(String cidNumber) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InstitutionDetailPage(
          cidNumber: cidNumber,
          repository: _institutionRepo,
        ),
      ),
    );
  }

  Widget _emptyHint({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(24)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: AppLayout.scaledValue(44),
              color: AppTheme.textTertiary,
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(15),
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(6)),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12.5),
                color: AppTheme.textTertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左侧竖向导航:关注**钉顶固定**,下方省份可上下滚动。无竖线、无独立面板, / Vertical navigation on the left: pay attention to **pin top fixation**, and the province below can be scrolled up and down. No vertical line, no independent panel,
/// 直接在页面背景上;选中态用文字加粗变色 + 轻量圆角 pill(方案A)。 / Directly on the background of the page; select the text to bold and change the color + lightweight rounded corner pill (Plan A).
class _ProvinceRail extends StatelessWidget {
  const _ProvinceRail({
    required this.provinces,
    required this.selectedCode,
    required this.onSelectFollow,
    required this.onSelectProvince,
  });

  final List<PublicProvinceItem> provinces;

  /// 当前选中键:`关注` 或省 code。 / The current selection key: `Foollow` or save code.
  final String selectedCode;
  final VoidCallback onSelectFollow;
  final ValueChanged<String> onSelectProvince;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: AppLayout.scaled(context, 88),
      child: Column(
        children: [
          // 关注:钉顶固定,不随省份滚动。 / Attention: The top of the nail is fixed and does not roll with the province.
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 2),
            child: _railItem(
              label: _kFollowGroup,
              active: selectedCode == _kFollowGroup,
              onTap: onSelectFollow,
            ),
          ),
          Divider(
            height: AppLayout.scaled(context, 9),
            indent: AppLayout.scaled(context, 14),
            endIndent: AppLayout.scaled(context, 14),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
              itemCount: provinces.length,
              itemBuilder: (context, i) {
                final p = provinces[i];
                return Padding(
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 4),
                  ),
                  child: _railItem(
                    // 展示去"省";选中键用省 code。 / Display to "Province"; select the key to save code.
                    label: p.provinceDisplayName,
                    active: p.code == selectedCode,
                    onTap: () => onSelectProvince(p.code),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _railItem({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        // width 撑满:让"关注"(在 Column 里)与省份(在 ListView 里)选中背景同宽。 / Width: Let "Follow" (in Column) and province (in ListView) select the same width as the background.
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          vertical: AppLayout.scaledValue(12),
          horizontal: AppLayout.scaledValue(6),
        ),
        decoration: BoxDecoration(
          color: active ? AppTheme.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(active ? 18 : 16),
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? AppTheme.primary : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// 机构/市通用行。 / Institutions/cities are common.
///
/// [subtitle] 可空——市卡片只显市名「xx市」时不传副文, / [Subtitle] Empty - When the city card only shows the city name "xx City", the secondary text is not transmitted,
/// 关注列表项才传所属地副文。 / Pay attention to the list item to pass on the deputy article of the place to which it belongs.
class _InstitutionTile extends StatelessWidget {
  const _InstitutionTile({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final sub = subtitle;
    return ListTile(
      onTap: onTap,
      title: Text(
        title,
        style: TextStyle(
          fontSize: AppLayout.scaled(context, 15),
          fontWeight: FontWeight.w600,
          color: AppTheme.textPrimary,
        ),
      ),
      subtitle: (sub != null && sub.isNotEmpty)
          ? Text(
              sub,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12.5),
                color: AppTheme.textTertiary,
              ),
            )
          : null,
      trailing: trailing,
    );
  }
}

// 展示指定城市的本地公权机构并进入统一详情。 / Display the local public authorities of the designated city and enter the unified details.

/// 某市公权机构列表(批量读取与快照)。 / List of public authorities in a city (batch reading and snapshot).
///
/// 读本地 repo,展示该市全部公权机构简要信息;点进统一详情页。 / Read the local repo and show the brief information of all the public authorities in the city; click on the unified details page.
class CityInstitutionListPage extends StatefulWidget {
  const CityInstitutionListPage({
    super.key,
    required this.provinceCode,
    required this.cityCode,
    required this.cityName,
    required this.repository,
  });

  final String provinceCode;
  final String cityCode;

  /// 市名(调用方从字典预 join 传入;字典缺失时为 code,绝不空)。 / City name (the caller pre-joins from the dictionary; when the dictionary is missing, it is code, never empty).
  final String cityName;
  final PublicInstitutionRepository repository;

  @override
  State<CityInstitutionListPage> createState() =>
      _CityInstitutionListPageState();
}

class _CityInstitutionListPageState extends State<CityInstitutionListPage> {
  List<app_store.Entity> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await widget.repository.listInstitutionsByCity(
        widget.provinceCode,
        widget.cityCode,
      );
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '公权机构列表读取失败，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          Language.of(
            context,
          ).uiPublicAuthorities((widget.cityName).toString()),
        ),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: Column(
        children: [
          if (_loading)
            LinearProgressIndicator(
              key: const ValueKey('city-institution-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return Center(
        child: Text(
          Language.of(context).uiReadingPublicAuthority,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: const TextStyle(color: AppTheme.textTertiary)),
            SizedBox(height: AppLayout.scaledValue(8)),
            TextButton(
              onPressed: _load,
              child: Text(Language.of(context).retry),
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text(
          Language.of(
            context,
          ).uiNoPublicAuthorityData((widget.cityName).toString()),
          style: const TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(8)),
      itemCount: _items.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.divider),
      itemBuilder: (context, i) {
        final inst = _items[i];
        final title = inst.shortName;
        return ListTile(
          title: Text(
            title,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 15),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          subtitle: Text(
            Language.of(context).uiIdentityCidNumber1781(
              (formatIdentityCidText(inst.cidNumber)).toString(),
            ),
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 12.5),
              color: AppTheme.textTertiary,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right,
            color: AppTheme.textTertiary,
            size: AppLayout.scaled(context, 20),
          ),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => InstitutionDetailPage(
                cidNumber: inst.cidNumber,
                repository: InstitutionRepository(
                  network: context.read<CitizenNetwork>(),
                  directory: widget.repository,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// 公权机构复用同一人员任职卡片、本机管理员激活及链上绑定读取。

class PublicInstitutionAssignmentsPage extends StatelessWidget {
  const PublicInstitutionAssignmentsPage({
    super.key,
    required this.persons,
    required this.roles,
    this.identity,
  });
  final List<InstitutionPersonView> persons;
  final List<InstitutionRole> roles;
  final InstitutionIdentity? identity;
  @override
  Widget build(BuildContext context) => InstitutionAssignmentsPage(
    persons: persons,
    roles: roles,
    identity: identity,
  );
}
