// 原法律阅读页面。 / The original legal reading page.

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_citizen/legislation/data.dart'
    show
        ImmutableManifest,
        Law,
        LawArticle,
        LawChapter,
        LawSection,
        LawStatus,
        LawTier,
        LawVersion,
        LawVersionLabel,
        VoteType;
import 'package:citizen_citizen/legislation/api.dart' show LegislationApi;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 读取并展示宪法或普通法律的生效版本、历史版和双语条款。 / Read and display the effective version, historical version and bilingual provisions of the Constitution or ordinary law.

/// 法律条款阅读器(机构界面整合)——宪法与普通法律共用。 / Legal Clause Reader (Institutional Interface Integration) - Common Law Sharing with the Constitution.
///
/// 渲染 章>节>条>款;宪法(tier=宪法)对不可修改条款渲染徽章、双语可切; / Rendering Chapter> Section>Article> Paragraph; The Constitution (tier=Constitution) renders badges and bilingual cuts for non-modifying clauses;
/// 顶部显状态 + 链上生效时间。读链:law + law_version(公民端默认生效版本) / The top display status + the effective time on the chain. Reading chain: law + law_version (the default effective version of the citizen side)
/// + (宪法)immutableManifest;若存在待生效修订,额外读取待生效版时间用于提示。 / + (Constitution)immutableManifest; If there is a pending revision, additional reading of the pending version time is used for prompting.
class LawReaderPage extends StatefulWidget {
  const LawReaderPage({super.key, required this.lawId, this.api});

  final int lawId;
  final LegislationApi? api;

  @override
  State<LawReaderPage> createState() => _LawReaderPageState();
}

class _LawReaderPageState extends State<LawReaderPage> {
  late final LegislationApi _api;
  bool _dependenciesReady = false;

  Law? _law;
  LawVersion? _version;
  Map<int, LawVersionLabel> _versionLabels = const {};
  ImmutableManifest? _manifest;
  int? _effectiveAt;
  int? _pendingEffectiveAt;
  bool _loading = true;
  String? _error;
  int _generation = 0;
  int? _requestedVersion;

  bool _isCurrent(int generation) => mounted && generation == _generation;
  bool _showEn = false;
  final Set<int> _expanded = {};
  final Set<String> _expandedSections = {};

  /// 当前查看的版本号(默认=当前生效版本;版本史可切到历史版本)。 / The version number currently viewed (default = the current effective version; the version history can be cut to the historical version).
  int _selectedVersion = 0;

  bool get _isConstitution => _law?.tier == LawTier.constitution;

  @override
  void initState() {
    super.initState();
    if (widget.api != null) {
      _api = widget.api!;
      _dependenciesReady = true;
      _load();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _api = LegislationApi(chain: context.read<CitizenSdk>());
    _dependenciesReady = true;
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _requestedVersion = null;
    try {
      await _loadLocalSnapshot(generation);
    } on Object {
      // 本机读取异常不代表链上正文缺失；继续原 finalized 查询。 / The abnormal reading of this machine does not mean that the text on the chain is missing; continue the original finalized query.
    }
    if (_isCurrent(generation)) await _refreshFromChain(generation);
  }

  /// 先读本机快照，避免用户每次进入公民宪法都等待链上 RPC。 / Read the local snapshot first to avoid users waiting for the RPC on the chain every time they enter the citizen constitution.
  Future<void> _loadLocalSnapshot(int generation) async {
    final law = await _api.localLaw(widget.lawId);
    final versionId = law?.readerVersion;
    if (law == null || versionId == null) return;
    final version = await _api.localLawVersion(law.lawId, versionId);
    if (version == null) return;
    final manifest = law.tier == LawTier.constitution
        ? await _api.localImmutableManifest()
        : null;
    final versionLabels = await _loadLocalVersionLabels(law);
    final pendingVersionId = law.pendingVersion;
    int? pendingEffectiveAt;
    if (pendingVersionId != null && pendingVersionId != versionId) {
      final pendingVersion = await _api.localLawVersion(
        law.lawId,
        pendingVersionId,
      );
      pendingEffectiveAt = pendingVersion?.effectiveAt;
    }
    if (!_isCurrent(generation)) return;
    setState(() {
      _applySnapshot(
        law,
        version,
        manifest,
        versionLabels: versionLabels,
        pendingEffectiveAt: pendingEffectiveAt,
      );
      _loading = false;
      _error = null;
    });
  }

  void _fail(int generation, String message) {
    if (!_isCurrent(generation)) return;
    setState(() {
      _loading = false;
      _error = message;
    });
  }

  Future<void> _retry() => _requestedVersion == null
      ? _load()
      : _changeVersion(_requestedVersion!, force: true);

  Future<void> _refreshFromChain(int generation) async {
    setState(() {
      _loading = _version == null;
      _error = null;
    });
    try {
      final law = await _api.law(widget.lawId, forceRefresh: true);
      if (!_isCurrent(generation)) return;
      if (law == null) {
        _fail(generation, _showEn ? 'Law not found' : '未找到该法律');
        return;
      }
      final versionId = law.readerVersion;
      if (versionId == null) {
        _fail(
          generation,
          _showEn ? 'No readable version is available' : '该法律暂无可读版本',
        );
        return;
      }
      final version = await _api.lawVersion(
        law.lawId,
        versionId,
        forceRefresh: true,
      );
      if (!_isCurrent(generation)) return;
      if (version == null) {
        _fail(generation, _showEn ? 'Law content not found' : '法律正文缺失，请重试');
        return;
      }
      final manifest = law.tier == LawTier.constitution
          ? await _api.immutableManifest(forceRefresh: true)
          : null;
      final versionLabels = await _loadVersionLabels(law, forceRefresh: true);
      final pendingVersionId = law.pendingVersion;
      int? pendingEffectiveAt;
      if (pendingVersionId != null && pendingVersionId != versionId) {
        final pending = await _api.lawVersion(
          law.lawId,
          pendingVersionId,
          forceRefresh: true,
        );
        pendingEffectiveAt = pending?.effectiveAt;
      }
      if (!_isCurrent(generation)) return;
      setState(() {
        // 保持相同正文的展开位置；成功的重试也必须清除上一次错误。 / Maintain the unfolding position of the same text; a successful retry must also clear the previous error.
        _applySnapshot(
          law,
          version,
          manifest,
          versionLabels: versionLabels,
          pendingEffectiveAt: pendingEffectiveAt,
        );
        _loading = false;
        _error = null;
      });
    } on Object {
      _fail(
        generation,
        _showEn ? 'Failed to read law from chain' : '法律读取失败，请检查网络后重试',
      );
    }
  }

  /// 用户选择立即作废旧后台结果；失败保留正文，重试仍查询本次目标版本。 / The user chooses to immediately discard the old background result; if it fails, keep the text, and try again to query the target version.
  Future<void> _changeVersion(int version, {bool force = false}) async {
    final law = _law;
    if (law == null ||
        (!force &&
            version == _selectedVersion &&
            _requestedVersion == version)) {
      return;
    }
    final generation = ++_generation;
    _requestedVersion = version;
    setState(() {
      _loading = _version == null;
      _error = null;
    });
    try {
      final local = await _api.localLawVersion(law.lawId, version);
      final label = await _api.localLawVersionLabel(law.lawId, version);
      if (!_isCurrent(generation)) return;
      if (local != null) {
        setState(() => _applyVersion(local, label));
      }
    } on Object {
      // 本机历史正文不可读时仍尝试同一个目标版本，不重置为当前生效版。 / When the historical text of the machine is unreadable, it still tries the same target version and does not reset to the current effective version.
    }
    if (!_isCurrent(generation)) return;
    try {
      final value = await _api.lawVersion(
        law.lawId,
        version,
        forceRefresh: true,
      );
      if (!_isCurrent(generation)) return;
      if (value == null) {
        _fail(generation, _showEn ? 'Version content not found' : '版本正文缺失，请重试');
        return;
      }
      final label = await _api.lawVersionLabel(
        law.lawId,
        version,
        forceRefresh: true,
      );
      if (!_isCurrent(generation)) return;
      setState(() {
        _applyVersion(value, label);
        _loading = false;
        _error = null;
      });
    } on Object {
      _fail(
        generation,
        _showEn ? 'Failed to read this version' : '版本读取失败，请检查网络后重试',
      );
    }
  }

  void _applyVersion(LawVersion version, LawVersionLabel? label) {
    if (_selectedVersion != version.version) {
      _expanded.clear();
      _expandedSections.clear();
    }
    _version = version;
    _selectedVersion = version.version;
    _effectiveAt = version.effectiveAt;
    _setVersionLabel(version.version, label);
  }

  void _applySnapshot(
    Law law,
    LawVersion version,
    ImmutableManifest? manifest, {
    required Map<int, LawVersionLabel> versionLabels,
    required int? pendingEffectiveAt,
  }) {
    _law = law;
    _version = version;
    _selectedVersion = version.version;
    _versionLabels = Map<int, LawVersionLabel>.unmodifiable(versionLabels);
    _manifest = manifest;
    _effectiveAt = version.effectiveAt;
    _pendingEffectiveAt = pendingEffectiveAt;
  }

  Future<Map<int, LawVersionLabel>> _loadLocalVersionLabels(Law law) async {
    final labels = <int, LawVersionLabel>{};
    for (var version = 1; version <= law.latestVersion; version++) {
      final label = await _api.localLawVersionLabel(law.lawId, version);
      if (label != null) labels[version] = label;
    }
    return labels;
  }

  Future<Map<int, LawVersionLabel>> _loadVersionLabels(
    Law law, {
    required bool forceRefresh,
  }) async {
    final labels = <int, LawVersionLabel>{};
    for (var version = 1; version <= law.latestVersion; version++) {
      final label = await _api.lawVersionLabel(
        law.lawId,
        version,
        forceRefresh: forceRefresh,
      );
      if (label != null) labels[version] = label;
    }
    return labels;
  }

  void _setVersionLabel(int version, LawVersionLabel? label) {
    final next = Map<int, LawVersionLabel>.of(_versionLabels);
    if (label == null) {
      next.remove(version);
    } else {
      next[version] = label;
    }
    _versionLabels = Map<int, LawVersionLabel>.unmodifiable(next);
  }

  String _t(String zh, String? en) =>
      (_showEn && en != null && en.isNotEmpty) ? en : zh;

  String _formatMillis(int ms) {
    if (ms <= 0) {
      return _showEn ? 'immediately' : '立即';
    }
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
  }

  String _tierLabel(LawTier tier) => _showEn
      ? switch (tier) {
          LawTier.constitution => 'Constitution',
          LawTier.national => 'National',
          LawTier.provincial => 'Provincial',
          LawTier.municipal => 'Municipal',
        }
      : tier.label;

  String _voteTypeLabel(VoteType voteType) => _showEn
      ? switch (voteType) {
          VoteType.regular => 'Regular Bill',
          VoteType.regularEducation => 'Regular Education Bill',
          VoteType.major => 'Major Bill',
          VoteType.majorEducation => 'Major Education Bill',
          VoteType.special => 'Special Bill',
        }
      : voteType.label;

  String _headingTitle({
    required String title,
    required String? titleEn,
    required String fallback,
  }) {
    final text = _t(title, titleEn).trim();
    return text.isEmpty ? fallback : text;
  }

  @override
  Widget build(BuildContext context) {
    final v = _version;
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          v == null ? Language.of(context).law : _t(v.title, v.titleEn),
        ),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
        actions: [
          if (_isConstitution && v?.titleEn != null)
            TextButton(
              onPressed: () => setState(() => _showEn = !_showEn),
              child: Text(
                _showEn ? '中' : 'EN',
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 13),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_loading)
            LinearProgressIndicator(
              key: const ValueKey('law-reader-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final v = _version;
    final law = _law;
    if (_loading && (v == null || law == null)) {
      // 标题栏与阅读区域先出现，正文读取不再用整页圆形转圈替换页面。 / The title bar and the reading area appear first, and the text reading no longer replaces the page with a whole page circle.
      return ListView(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        children: [
          Container(
            key: const ValueKey('law-reader-loading-shell'),
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(14),
              vertical: AppLayout.scaledValue(18),
            ),
            decoration: BoxDecoration(
              color: AppTheme.surfaceCard,
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
              border: Border.all(color: AppTheme.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  Language.of(context).uiReadingLegalText,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(15),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
                SizedBox(height: AppLayout.scaledValue(6)),
                Text(
                  Language.of(context).uiTheMainTextWill,
                  style: TextStyle(color: AppTheme.textTertiary),
                ),
              ],
            ),
          ),
        ],
      );
    }
    if (_error != null && (v == null || law == null)) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: const TextStyle(color: AppTheme.textTertiary)),
            SizedBox(height: AppLayout.scaledValue(8)),
            TextButton(
              onPressed: _retry,
              child: Text(_showEn ? 'Retry' : Language.of(context).retry),
            ),
          ],
        ),
      );
    }
    if (v == null || law == null) {
      return Center(
        child: Text(_showEn ? 'No content' : Language.of(context).noTextYet),
      );
    }
    return CustomScrollView(
      slivers: [
        if (_error != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(color: AppTheme.warning),
                    ),
                  ),
                  TextButton(
                    onPressed: _retry,
                    child: Text(
                      _showEn ? 'Retry' : Language.of(context).retry,
                    ),
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          sliver: SliverToBoxAdapter(child: _header(law, v)),
        ),
        for (final chapter in v.chapters) ..._chapterSlivers(chapter),
        SliverToBoxAdapter(child: SizedBox(height: AppLayout.scaledValue(16))),
      ],
    );
  }

  Widget _header(Law law, LawVersion v) {
    final statusColor = switch (law.status) {
      LawStatus.effective => AppTheme.success,
      LawStatus.repealed => AppTheme.danger,
      LawStatus.pending => AppTheme.primary,
    };
    final dateLabel = switch (law.status) {
      LawStatus.effective =>
        _showEn
            ? 'Effective at ${_effectiveAt == null ? '—' : _formatMillis(_effectiveAt!)}'
            : '生效时间 ${_effectiveAt == null ? '—' : _formatMillis(_effectiveAt!)}',
      LawStatus.repealed => _showEn ? 'Repealed' : '已废止',
      LawStatus.pending =>
        law.pendingVersion != null && law.pendingVersion != v.version
            ? (_showEn
                  ? 'Pending amendment takes effect at ${_pendingEffectiveAt == null ? '—' : _formatMillis(_pendingEffectiveAt!)}'
                  : '待生效修订将于 ${_pendingEffectiveAt == null ? '—' : _formatMillis(_pendingEffectiveAt!)} 生效')
            : (_showEn
                  ? 'Takes effect at ${_effectiveAt == null ? '—' : _formatMillis(_effectiveAt!)}'
                  : '将于 ${_effectiveAt == null ? '—' : _formatMillis(_effectiveAt!)} 生效'),
    };
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(14),
        vertical: AppLayout.scaledValue(12),
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(8),
              vertical: AppLayout.scaledValue(3),
            ),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
            ),
            child: Text(
              '${_tierLabel(law.tier)} · ${_versionName(v.version)}',
              style: TextStyle(
                fontSize: AppLayout.scaledValue(11),
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ),
          // 表决类型徽章(创世宪法 proposal_id=0 不显示)。 / Voting type badge (Genesis Constitution proposal_id=0 not displayed).
          if (v.proposalId != BigInt.zero) ...[
            SizedBox(width: AppLayout.scaledValue(6)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(8),
                vertical: AppLayout.scaledValue(3),
              ),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
              ),
              child: Text(
                _voteTypeLabel(v.voteTypeEnum),
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(11),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primary,
                ),
              ),
            ),
          ],
          SizedBox(width: AppLayout.scaledValue(10)),
          Expanded(
            child: Text(
              dateLabel,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12.5),
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          // 版本史:多版本时可切换查看历史版本。 / Version history: You can switch to view the historical version when there are multiple versions.
          if (law.latestVersion > 1) _versionMenu(law),
        ],
      ),
    );
  }

  Widget _versionMenu(Law law) {
    return PopupMenuButton<int>(
      tooltip: _showEn ? 'Version history' : '版本历史',
      onSelected: _changeVersion,
      itemBuilder: (_) => [
        for (var ver = law.latestVersion; ver >= 1; ver--)
          PopupMenuItem<int>(
            value: ver,
            child: Text(
              _versionLabel(law, ver),
              style: TextStyle(
                fontWeight: ver == _selectedVersion
                    ? FontWeight.w700
                    : FontWeight.w400,
              ),
            ),
          ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.history,
            size: AppLayout.scaledValue(16),
            color: AppTheme.textSecondary,
          ),
          SizedBox(width: AppLayout.scaledValue(2)),
          Text(
            _showEn ? 'History' : Language.of(context).versionHistory,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(12),
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  String _versionLabel(Law law, int version) {
    final name = _versionName(version);
    if (law.effectiveVersion == version) {
      return _showEn ? '$name (effective)' : '$name(生效)';
    }
    if (law.pendingVersion == version) {
      return _showEn ? '$name (pending)' : '$name(待生效)';
    }
    return name;
  }

  String _versionName(int version) {
    final label = _versionLabels[version];
    if (label == null) return 'v$version';
    final text = _t(label.title, label.titleEn).trim();
    return text.isEmpty ? 'v$version' : text;
  }

  List<Widget> _chapterSlivers(LawChapter ch) {
    final expanded = _expanded.contains(ch.number);
    return [
      SliverMainAxisGroup(
        slivers: [
          PinnedHeaderSliver(child: _chapterHeader(ch, expanded)),
          if (expanded)
            SliverPadding(
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(16),
              ),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _sectionTile(ch, ch.sections[index]),
                  childCount: ch.sections.length,
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(16),
            ),
            sliver: const SliverToBoxAdapter(
              child: Divider(height: 1, color: AppTheme.divider),
            ),
          ),
        ],
      ),
    ];
  }

  Widget _chapterHeader(LawChapter ch, bool expanded) {
    final title = _headingTitle(
      title: ch.title,
      titleEn: ch.titleEn,
      fallback: _showEn ? 'Chapter ${ch.number}' : '第${ch.number}章',
    );
    final tooltip = _showEn
        ? (expanded ? 'Collapse chapter' : 'Expand chapter')
        : (expanded ? '收起本章' : '展开本章');
    return Container(
      height: AppLayout.scaledValue(54),
      color: AppTheme.scaffoldBg,
      padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(16)),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: AppTheme.scaffoldBg,
          border: Border(bottom: BorderSide(color: AppTheme.divider)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(16),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.primary,
                ),
              ),
            ),
            IconButton(
              tooltip: tooltip,
              onPressed: () => _toggleChapter(ch.number),
              icon: Icon(
                expanded ? Icons.keyboard_arrow_down : Icons.chevron_right,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleChapter(int chapterNumber) {
    setState(() {
      if (_expanded.remove(chapterNumber)) {
        _expandedSections.removeWhere(
          (key) => key.startsWith('$chapterNumber:'),
        );
      } else {
        _expanded.add(chapterNumber);
      }
    });
  }

  Widget _sectionTile(LawChapter chapter, LawSection sec) {
    final key = _sectionKey(chapter.number, sec.number);
    final expanded = _expandedSections.contains(key);
    return Padding(
      padding: EdgeInsets.only(
        left: AppLayout.scaledValue(6),
        top: AppLayout.scaledValue(6),
        bottom: AppLayout.scaledValue(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _headingTitle(
                    title: sec.title,
                    titleEn: sec.titleEn,
                    fallback: _showEn
                        ? 'Section ${sec.number}'
                        : '第${sec.number}节',
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
              IconButton(
                tooltip: _showEn
                    ? (expanded ? 'Collapse section' : 'Expand section')
                    : (expanded ? '收起本节' : '展开本节'),
                onPressed: () => _toggleSection(key),
                icon: Icon(
                  expanded ? Icons.keyboard_arrow_down : Icons.chevron_right,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
          if (expanded) ...sec.articles.map(_articleTile),
        ],
      ),
    );
  }

  String _sectionKey(int chapterNumber, int sectionNumber) =>
      '$chapterNumber:$sectionNumber';

  void _toggleSection(String key) {
    setState(() {
      if (!_expandedSections.remove(key)) {
        _expandedSections.add(key);
      }
    });
  }

  Widget _articleTile(LawArticle art) {
    final immutable = _manifest?.isImmutable(art.number) ?? false;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  _headingTitle(
                    title: art.title,
                    titleEn: art.titleEn,
                    fallback: _showEn
                        ? 'Article ${art.number}'
                        : '第${art.number}条',
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14.5),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              if (immutable) ...[
                SizedBox(width: AppLayout.scaledValue(8)),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaledValue(6),
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.danger.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(6),
                    ),
                  ),
                  child: Text(
                    _showEn
                        ? 'Immutable Clause'
                        : Language.of(context).unamendableProvisions,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(10),
                      fontWeight: FontWeight.w600,
                      color: AppTheme.danger,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (art.body.isNotEmpty) ...[
            SizedBox(height: AppLayout.scaledValue(4)),
            Text(
              _t(art.body, art.bodyEn),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(13.5),
                height: 1.6,
                color: AppTheme.textPrimary,
              ),
            ),
          ],
          ...art.clauses.map(
            (c) => Padding(
              padding: EdgeInsets.only(
                top: AppLayout.scaledValue(6),
                left: AppLayout.scaledValue(8),
              ),
              // 链上款正文已自带“第一款 / Paragraph 1”前缀,UI 不再二次拼接。 / The text of the on-chain version has its own prefix "First / Paragraph 1", and the UI is no longer spliced twice.
              child: Text(
                _t(c.text, c.textEn),
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  height: 1.6,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
