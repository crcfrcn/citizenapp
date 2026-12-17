// 验证法律解码、阅读、投票及结算。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'institution.dart';
import 'package:citizen_citizen/directory.dart'
    show PublicInstitutionRepository;
import 'package:citizen_citizen/institution.dart'
    show Institution, InstitutionRepository;
import 'package:citizen_citizen/legislation.dart'
    show
        ImmutableManifest,
        Law,
        LawChapter,
        LawListPage,
        LawReaderPage,
        LawRegion,
        LawStatus,
        LawTier,
        LawVersion,
        LawVersionLabel,
        LegislationApi,
        LegislationTab,
        LegislateVoteQueryService,
        LegislateVoteService,
        VoteType,
        decodeImmutableManifest,
        decodeLaw,
        decodeLawIds,
        decodeLawVersion,
        decodeLawVersionLabel,
        decodeOptionBytes,
        encodeLawRegion,
        sortProvinceLegislationRows;
import 'package:citizen_citizen/proposal.dart' show ProposalQueryService;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polkadart/polkadart.dart' show Hasher;
import 'proposal_test.dart' show eventBytes;

void main() {
  group('数据与编解码', _registerDataTests);
  group('页面', _registerPageTests);
  group('服务', _registerServiceTests);
}

void _registerDataTests() {
  group('legislation_codec_test', _registerCodec);
  group('legislation_order_test', _registerOrder);
}

// 以独立黄金字节验证法律地区、章节版本及不可修改清单解码。 / Verify the legal area, chapter version and unmodifiable list decode with independent gold bytes.

/// 单字节 compact(仅 len<64;金标向量足够)。 / Single-byte compact (only len<64; golden fixtures vector is sufficient).
int _c(int n) => n << 2;

/// 字符串 → [compact(len), ...utf8]。 / String → [compact(len), ...utf8].
List<int> _s(String s) {
  final b = utf8.encode(s);
  return [_c(b.length), ...b];
}

List<int> _u32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];
List<int> _u64(int v) => [...List.generate(8, (k) => (v >> (8 * k)) & 0xff)];
List<int> _someU32(int v) => [0x01, ..._u32(v)];

void _registerCodec() {
  test('decodeLawIds: Vec<u64> [0, 5]', () {
    final raw = Uint8List.fromList([_c(2), ..._u64(0), ..._u64(5)]);
    expect(decodeLawIds(raw), [0, 5]);
  });

  test('decodeOptionBytes: Some / None', () {
    expect(decodeOptionBytes(Uint8List.fromList([0x01, _c(2), 0xAA, 0xBB])), [
      0xAA,
      0xBB,
    ]);
    expect(decodeOptionBytes(Uint8List.fromList([0x00])), isNull);
  });

  test('decodeLaw: 宪法主记录', () {
    const houseCid = 'LN001-NLG0G-123456789-2026';
    final raw = Uint8List.fromList([
      ..._u64(0), // law_id
      0x00, // 法律层级为宪法：tier=Constitution。 / tier=Constitution
      ..._u32(
        0,
      ), // 冻结全国四零字节，保留原金标 / Freeze 40 bytes nationwide and keep the original golden fixtures
      _c(1), // 议院列表长度为1。 / houses len=1
      ..._s(houseCid), // houses 只保存机构 CID / Houses only save institutions CID
      ..._someU32(1), // effective_version
      ..._u32(1), // latest_version
      0x00, // 无待生效版本：pending_version=None。 / pending_version=None
      0x01, // 状态为已生效：status=Effective。 / status=Effective
    ]);
    final law = decodeLaw(raw);
    expect(law.lawId, 0);
    expect(law.tier, LawTier.constitution);
    expect(law.region.provinceCode, isEmpty);
    expect(law.region.cityNumber, 0);
    expect(law.houses.length, 1);
    expect(law.houses.first, houseCid);
    expect(law.effectiveVersion, 1);
    expect(law.latestVersion, 1);
    expect(law.pendingVersion, isNull);
    expect(law.status, LawStatus.effective);
  });

  test('法律地域保留字母、省内市号和四字节位置，非法值不回退全国', () {
    for (final entry in [
      (LawTier.provincial, 'GD', '001', [71, 68, 0, 0]),
      (LawTier.municipal, 'GD', '001', [71, 68, 1, 0]),
      (LawTier.municipal, 'GZ', '001', [71, 90, 1, 0]),
      (LawTier.municipal, 'GD', '999', [71, 68, 231, 3]),
    ]) {
      final region = LawRegion.fromCodes(entry.$1, entry.$2, entry.$3);
      expect(encodeLawRegion(entry.$1, region), entry.$4);
      final raw = Uint8List.fromList([
        ..._u64(7),
        entry.$1.index,
        ...entry.$4,
        _c(0),
        ..._someU32(1),
        ..._u32(1),
        0,
        1,
      ]);
      final law = decodeLaw(raw);
      expect(law.region.provinceCode, entry.$2);
      expect(
        law.region.cityNumber,
        entry.$1 == LawTier.provincial ? 0 : int.parse(entry.$3),
      );
      expect(
        law.latestVersion,
        1,
      ); // 后续字段没有偏移。 / The subsequent fields are not offset.
    }
    expect(encodeLawRegion(LawTier.constitution, LawRegion.national), _u32(0));
    expect(
      () => LawRegion.fromCodes(LawTier.provincial, 'gd', '001'),
      throwsFormatException,
    );
    expect(
      () => LawRegion.fromCodes(LawTier.provincial, '', '001'),
      throwsFormatException,
    );
    expect(
      () => LawRegion.fromCodes(LawTier.municipal, 'GD', '1'),
      throwsFormatException,
    );
    expect(
      () => LawRegion.fromCodes(LawTier.municipal, 'GD', '0a1'),
      throwsFormatException,
    );
    expect(
      () => encodeLawRegion(
        LawTier.national,
        const LawRegion(provinceCode: 'GD', cityNumber: 0),
      ),
      throwsFormatException,
    );
    expect(
      () => decodeLaw(
        Uint8List.fromList([
          ..._u64(7),
          2,
          0,
          0,
          0,
          0,
          _c(0),
          ..._someU32(1),
          ..._u32(1),
          0,
          1,
        ]),
      ),
      throwsFormatException,
    );
  });

  test('decodeImmutableManifest: 不可修改条款', () {
    final raw = Uint8List.fromList([
      _c(2), ..._u32(1), ..._u32(3), // 编号列表为[1,3]。 / numbers [1,3]
      _c(2),
      ...List.filled(32, 0x11),
      ...List.filled(32, 0x22), // 哈希列表 / hashes
    ]);
    final m = decodeImmutableManifest(raw);
    expect(m.articleNumbers, [1, 3]);
    expect(m.articleHashes, ['11' * 32, '22' * 32]);
    expect(m.isImmutable(1), isTrue);
    expect(m.isImmutable(2), isFalse);
  });

  test('decodeLawVersion: 章>节>条>款 嵌套树 + 时间戳/状态', () {
    final raw = Uint8List.fromList([
      ..._u64(0), // law_id
      ..._u32(1), // 版本。 / version
      ..._s('法'), // 标题。 / title
      0x00, // 无英文标题：title_en=None。 / title_en None
      _c(1), // 章列表长度为1。 / chapters len=1
      ..._u32(1),
      ..._s('章'),
      0x00, // 章的编号、标题和英文标题。 / chapter number/title/title_en
      _c(1), // 节列表长度为1。 / sections len=1
      ..._u32(1), ..._s('节'), 0x00, // 节 / section
      _c(1), // 条列表长度为1。 / articles len=1
      ..._u32(1),
      ..._s('条'),
      0x00, // 条的编号、标题和英文标题。 / article number/title/title_en
      ..._s('正文'), 0x00, // 正文，以及值为None的英文正文。 / body / body_en None
      _c(1), // 款列表长度为1。 / clauses len=1
      ..._u32(1),
      ..._s('款'),
      0x00, // 款的编号、内容和英文内容。 / clause number/text/text_en
      ...List.filled(32, 0), // content_hash
      0x04, // 投票类型为特别案：vote_type=Special。 / vote_type=Special
      ...List.filled(16, 0), // proposal_id: u128
      ..._u64(10), // published_at
      ..._u64(20), // effective_at
    ]);
    final v = decodeLawVersion(raw);
    expect(v.lawId, 0);
    expect(v.version, 1);
    expect(v.title, '法');
    expect(v.titleEn, isNull);
    expect(v.voteTypeEnum, VoteType.special);
    expect(v.publishedAt, 10);
    expect(v.effectiveAt, 20);
    expect(v.chapters.length, 1);
    final ch = v.chapters.first;
    expect(ch.title, '章');
    expect(ch.sections.first.title, '节');
    final art = ch.sections.first.articles.first;
    expect(art.number, 1);
    expect(art.title, '条');
    expect(art.body, '正文');
    expect(art.clauses.first.text, '款');
  });

  test('decodeLawVersionLabel: 创世版本标签', () {
    final raw = Uint8List.fromList([
      ..._s('创世版'),
      0x01, ..._s('Genesis Edition'), // 存在英文标题：title_en=Some。 / title_en=Some
    ]);
    final label = decodeLawVersionLabel(raw);
    expect(label.title, '创世版');
    expect(label.titleEn, 'Genesis Edition');
  });

  test('RepresentativeMetas 路线解码完整机构岗位主体', () {
    const firstCid = 'LN001-NLG0G-123456789-2026';
    const secondCid = 'LN001-NSE0G-987654321-2026';
    final raw = Uint8List.fromList([
      0x01, // 按顺序推进各代表机构。 / Sequential
      _c(2),
      ..._s(firstCid),
      ..._s('HOUSE_MEMBER'),
      ..._s(secondCid),
      ..._s('SENATOR'),
      ..._u32(1), // current_body
      0x02, // 特别规则 / Special rule
      0x01, // 立法程序 / Legislation procedure
    ]);
    final meta = LegislateVoteQueryService.debugDecodeRepresentativeMeta(raw);
    expect(meta, isNotNull);
    expect(meta!.sequential, isTrue);
    expect(meta.bodies.map((body) => body.cidNumber), [firstCid, secondCid]);
    expect(meta.bodies.map((body) => body.roleCode), [
      'HOUSE_MEMBER',
      'SENATOR',
    ]);
    expect(meta.currentBody, 1);
    expect(meta.rule, 2);
    expect(meta.procedure, 1);
  });

  test('LegislationMetas使用链端冻结岗位主体布局', () {
    const executiveCid = 'LN001-NED0G-123456789-2026';
    const legislatureCid = 'LN001-NLG0G-987654321-2026';
    final raw = Uint8List.fromList([
      1,
      ..._s(executiveCid),
      ..._s('LR'),
      4,
      ..._s(legislatureCid),
      ..._s('LR'),
      1,
      1,
      ..._s(legislatureCid),
      ..._s('GUARD'),
    ]);
    final meta = LegislateVoteQueryService.debugDecodeLegislationMeta(raw)!;
    expect(meta.executive!.cidNumber, executiveCid);
    expect(meta.executive!.roleCode, 'LR');
    expect(meta.overrideSigners.single.cidNumber, legislatureCid);
    expect(meta.needsGuard, isTrue);
    expect(meta.guard!.roleCode, 'GUARD');
  });

  test('立法 CID 路由拒绝旧 code+AccountId 布局和尾随字节', () {
    final oldRoute = Uint8List.fromList([
      0x00,
      0x4e,
      0x4c,
      0x47,
      0x00,
      ...List.filled(32, 0xab),
      ..._u32(0),
      0x00,
      0x00,
    ]);
    expect(
      LegislateVoteQueryService.debugDecodeRepresentativeMeta(oldRoute),
      isNull,
    );

    const houseCid = 'LN001-NLG0G-123456789-2026';
    final lawWithTrailingByte = Uint8List.fromList([
      ..._u64(0),
      0x00,
      ..._u32(0),
      _c(1),
      ..._s(houseCid),
      ..._someU32(1),
      ..._u32(1),
      0x00,
      0x01,
      0xff,
    ]);
    expect(() => decodeLaw(lawWithTrailingByte), throwsFormatException);
  });
}

// 验证宪法标题布局及省市立法机构的准确顺序。 / Verify the layout of constitutional titles and the accurate order of provincial and municipal legislatures.

Institution _inst(String code, {String cityCode = ''}) => Institution(
  network: testCitizenNetwork,
  cidNumber: 'cid-$code-$cityCode',
  fullName: '$code$cityCode',
  shortName: '测试机构',
  fullNameZh: '测试机构全称',
  shortNameZh: '测试机构',
  fullNameEn: 'Test Institution',
  shortNameEn: 'Test Inst.',
  orgCode: code,
  cityCode: cityCode,
);

void _registerOrder() {
  testWidgets('宪法卡标题使用书名号并在整张卡片水平居中', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final directory = await buildSeededRepo(
      provinceOrder: const [],
      institutions: const [],
    );

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: LegislationTab(
            repository: InstitutionRepository(
              network: testCitizenNetwork,
              directory: directory,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('《公民宪法》'), findsOneWidget);
    expect(find.text('公民宪法'), findsNothing);
    final cardRect = tester.getRect(
      find.byKey(const ValueKey<String>('citizen-constitution-card')),
    );
    final titleRect = tester.getRect(
      find.byKey(const ValueKey<String>('citizen-constitution-title')),
    );
    final title = tester.widget<Text>(
      find.byKey(const ValueKey<String>('citizen-constitution-title')),
    );
    expect(
      cardRect.height,
      AppLayout.scaledValue(AppLayout.citizenSubtabFirstRowHeight),
    );
    expect(cardRect.top, AppLayout.citizenSubtabFirstRowTopInset);
    expect(titleRect.center.dx, closeTo(cardRect.center.dx, 0.01));
    expect(
      title.style?.fontSize,
      18 * AppLayout.visualScaleForSize(const Size(1200, 2400)),
    );
  });

  test('省级机构按 立法院→参议会→众议会，市立法会按市代码升序', () {
    // 乱序输入（含 众议会在参议会前、市代码乱序），排序后应统一顺序。 / Random input (including the House of Representatives in front of the Senate and the city code in random order), and the order should be unified after sorting.
    final rows = [
      _inst('CLEG', cityCode: '003'),
      _inst('PRP'), // 省众议会 / Provincial Assembly
      _inst('CLEG', cityCode: '001'),
      _inst('PSN'), // 省参议会 / Provincial Council
      _inst('PLG'), // 省立法院 / Provincial Legislative Yuan
      _inst('CLEG', cityCode: '002'),
    ];

    final sorted = sortProvinceLegislationRows(rows);

    expect(sorted.map((e) => '${e.orgCode}${e.cityCode}').toList(), [
      'PLG',
      'PSN',
      'PRP',
      'CLEG001',
      'CLEG002',
      'CLEG003',
    ]);
  });

  test('市代码升序按数值而非字符串（防未补零时 2 < 10）', () {
    final sorted = sortProvinceLegislationRows([
      _inst('CLEG', cityCode: '10'),
      _inst('CLEG', cityCode: '2'),
      _inst('CLEG', cityCode: '1'),
    ]);

    expect(sorted.map((e) => e.cityCode).toList(), ['1', '2', '10']);
  });
}

// 验证法律生效正文、历史版选择和链失败后的首帧及重试。 / Verify the effective text of the law, the selection of the historical version and the first frame and retry after the chain failure.

class _PendingInstitutionRepository extends InstitutionRepository {
  _PendingInstitutionRepository(PublicInstitutionRepository directory)
    : super(network: testCitizenNetwork, directory: directory);

  final Completer<List<Institution>> completer = Completer<List<Institution>>();

  @override
  Future<List<Institution>> listByCodes(Set<String> institutionCodes) =>
      completer.future;
}

class _PendingLawListApi extends LegislationApi {
  _PendingLawListApi() : super();

  final Completer<List<int>> completer = Completer<List<int>>();

  @override
  Future<List<int>> listLaws(LawTier tier, LawRegion region) =>
      completer.future;
}

class _PendingLawReaderApi extends LegislationApi {
  _PendingLawReaderApi() : super();

  final Completer<Law?> completer = Completer<Law?>();

  @override
  Future<Law?> localLaw(int lawId) => completer.future;
}

/// 全部正文为合成数据；仅控制读取终态，不访问真实链或设备资料。 / All texts are synthetic data; only control reading the final state, do not access the real chain or device data.
Law _law({int? effective = 2, int latest = 2, int? pending}) => Law(
  lawId: 0,
  tier: LawTier.constitution,
  region: LawRegion.national,
  houses: const [],
  effectiveVersion: effective,
  latestVersion: latest,
  pendingVersion: pending,
  status: pending == null ? LawStatus.effective : LawStatus.pending,
);
LawVersion _version(int value) => LawVersion(
  lawId: 0,
  version: value,
  title: '合成宪法$value',
  titleEn: 'Synthetic law $value',
  chapters: [LawChapter(number: 1, title: '合成章节$value', sections: const [])],
  contentHash: '0x${'01' * 32}',
  voteType: 0,
  proposalId: BigInt.from(0),
  publishedAt: 1,
  effectiveAt: value * 1000,
);

class _ReaderApi extends LegislationApi {
  _ReaderApi() : super();
  Law? local;
  Law? remote = _law();
  final localVersions = <int, LawVersion>{};
  final versions = <int, LawVersion>{2: _version(2)};
  bool localFailure = false, failure = false;
  Completer<Law?>? background;
  final pending = <int, Completer<LawVersion?>>{};
  final requested = <int>[];
  int lawReads = 0;
  @override
  Future<Law?> localLaw(int id) async {
    if (localFailure) throw StateError('合成本机读取失败');
    return local;
  }

  @override
  Future<LawVersion?> localLawVersion(int id, int version) async =>
      localVersions[version];
  @override
  Future<LawVersionLabel?> localLawVersionLabel(int id, int version) async =>
      null;
  @override
  Future<ImmutableManifest?> localImmutableManifest() async =>
      const ImmutableManifest(articleNumbers: [], articleHashes: []);
  @override
  Future<Law?> law(int id, {bool forceRefresh = false}) async {
    expectSync(forceRefresh, isTrue);
    lawReads++;
    if (background != null) return background!.future;
    if (failure) throw StateError('合成链读取失败');
    return remote;
  }

  @override
  Future<LawVersion?> lawVersion(
    int id,
    int version, {
    bool forceRefresh = false,
  }) async {
    expectSync(forceRefresh, isTrue);
    requested.add(version);
    if (pending[version] case final value?) return value.future;
    return versions[version];
  }

  @override
  Future<LawVersionLabel?> lawVersionLabel(
    int id,
    int version, {
    bool forceRefresh = false,
  }) async => null;
  @override
  Future<ImmutableManifest?> immutableManifest({
    bool forceRefresh = false,
  }) async => const ImmutableManifest(articleNumbers: [], articleHashes: []);
}

Future<void> _openReader(WidgetTester tester, _ReaderApi api) async {
  await tester.pumpWidget(
    TestLanguageApp(home: LawReaderPage(lawId: 0, api: api)),
  );
  await tester.pumpAndSettle();
}

Future<void> _selectVersion(WidgetTester tester, int version) async {
  // 调用实际版本菜单的用户动作回调，不读取私有State或另写读取实现。 / Call the user action callback of the actual version menu, do not read the private State or write a separate reading implementation.
  tester
      .widget<PopupMenuButton<int>>(find.byType(PopupMenuButton<int>))
      .onSelected!(version);
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
}

void _registerPageTests() {
  testWidgets('无本机缓存读取生效正文，待生效版仅提供时间提示', (tester) async {
    final api = _ReaderApi()..remote = _law(latest: 3, pending: 3);
    api.versions[3] = _version(3);
    await _openReader(tester, api);
    expect(find.text('合成宪法2'), findsOneWidget);
    expect(find.text('合成章节2'), findsOneWidget);
    expect(find.text('合成章节3'), findsNothing);
    expect(find.textContaining('待生效修订'), findsOneWidget);
    expect(api.requested, [2, 3]);
  });
  testWidgets('无缓存链失败后原按钮可强制重试并清除错误', (tester) async {
    final api = _ReaderApi()..failure = true;
    await _openReader(tester, api);
    expect(find.text('法律读取失败，请检查网络后重试'), findsOneWidget);
    api.failure = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('合成章节2'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(api.lawReads, 2);
  });
  testWidgets('本机读取异常仍可查询链正文，不停在忙状态', (tester) async {
    final api = _ReaderApi()..localFailure = true;
    await _openReader(tester, api);
    expect(api.lawReads, 1);
    expect(find.text('合成章节2'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
  for (final missing in ['law', 'version', 'body']) {
    testWidgets('无缓存缺失$missing明确失败，不能呈现空白成功', (tester) async {
      final api = _ReaderApi();
      if (missing == 'law') api.remote = null;
      if (missing == 'version') api.remote = _law(effective: null, latest: 0);
      if (missing == 'body') api.versions.clear();
      await _openReader(tester, api);
      expect(
        find.text(switch (missing) {
          'law' => '未找到该法律',
          'version' => '该法律暂无可读版本',
          _ => '法律正文缺失，请重试',
        }),
        findsOneWidget,
      );
      expect(find.text('暂无正文'), findsNothing);
      api.remote = _law();
      api.versions[2] = _version(2);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('合成章节2'), findsOneWidget);
    });
  }
  for (final missing in [false, true]) {
    testWidgets('已有正文，后台${missing ? '正文缺失' : '读取失败'}保留内容并可重试', (tester) async {
      final api = _ReaderApi()
        ..local = _law()
        ..failure = !missing;
      api.localVersions[2] = _version(2);
      if (missing) api.versions.clear();
      await _openReader(tester, api);
      expect(find.text('合成章节2'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      api.failure = false;
      api.versions[2] = _version(2);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('合成章节2'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });
  }
  for (final fail in [false, true]) {
    testWidgets('用户选择历史版后，迟到后台${fail ? '失败' : '成功'}不能覆盖', (tester) async {
      final delayed = Completer<Law?>();
      final api = _ReaderApi()
        ..local = _law()
        ..background = delayed;
      api.localVersions[2] = _version(2);
      api.versions[1] = _version(1);
      await _openReader(tester, api);
      await _selectVersion(tester, 1);
      await tester.pumpAndSettle();
      expect(find.text('合成章节1'), findsOneWidget);
      if (fail) {
        delayed.completeError(StateError('合成迟到失败'));
      } else {
        delayed.complete(_law());
      }
      await tester.pumpAndSettle();
      expect(find.text('合成章节1'), findsOneWidget);
      expect(find.text('合成章节2'), findsNothing);
      expect(find.text('重试'), findsNothing);
    });
    testWidgets('连续选择版本，迟到旧版本${fail ? '失败' : '成功'}不能覆盖新选择', (tester) async {
      final api = _ReaderApi()..remote = _law(latest: 3);
      final delayed = Completer<LawVersion?>();
      api.pending[1] = delayed;
      api.versions[3] = _version(3);
      await _openReader(tester, api);
      await _selectVersion(tester, 1);
      await tester.pumpAndSettle();
      await _selectVersion(tester, 3);
      await tester.pumpAndSettle();
      if (fail) {
        delayed.completeError(StateError('合成旧版失败'));
      } else {
        delayed.complete(_version(1));
      }
      await tester.pumpAndSettle();
      expect(find.text('合成章节3'), findsOneWidget);
      expect(find.text('合成章节1'), findsNothing);
      expect(find.text('重试'), findsNothing);
    });
  }
  testWidgets('历史正文缺失保留原文，重试仍读目标版而非生效版', (tester) async {
    final api = _ReaderApi();
    await _openReader(tester, api);
    await _selectVersion(tester, 1);
    await tester.pumpAndSettle();
    expect(api.requested, [2, 1]);
    expect(find.text('版本正文缺失，请重试'), findsOneWidget);
    expect(find.text('合成章节2'), findsOneWidget);
    api.versions[1] = _version(1);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(api.requested, [2, 1, 1]);
    expect(find.text('合成章节1'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('立法目录未返回时直接显示卡片和省导航且不使用整页转圈', (tester) async {
    final directory = await buildSeededRepo(
      provinceOrder: const [],
      institutions: const [],
    );
    final repository = _PendingInstitutionRepository(directory);

    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            height: 900,
            child: LegislationTab(repository: repository),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('《公民宪法》'), findsOneWidget);
    expect(find.text('国家立法院'), findsOneWidget);
    expect(find.text('省市立法机构'), findsOneWidget);
    expect(find.text('中枢'), findsOneWidget);
    expect(find.text('正在读取立法机构'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('legislation-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('法律列表未返回时直接显示标题和内容区且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: LawListPage(
          tier: LawTier.national,
          region: LawRegion.national,
          title: '国家法律原文',
          api: _PendingLawListApi(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('国家法律原文'), findsOneWidget);
    expect(find.text('正在读取法律列表'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('law-list-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('法律正文未返回时直接显示阅读壳且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: LawReaderPage(lawId: 0, api: _PendingLawReaderApi()),
      ),
    );
    await tester.pump();

    expect(find.text('法律'), findsOneWidget);
    expect(find.text('正在读取法律正文'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('law-reader-loading-shell')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('law-reader-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

void _registerServiceTests() {
  group('legislation_vote_query_service_test', _registerQuery);
  group('legislation_vote_service_test', _registerService);
}

// 验证同块立法票据和签署读取，拒绝损坏状态冒充缺失。 / Verify the legislative bills of the same block and sign and read, and refuse to pretend to be missing in the damaged state.

final queryBlock = CitizenBlockRef(
  hash: 'block',
  number: BigInt.one,
  finality: CitizenBlockFinality.finalized,
);

class QueryChain extends TestChainReads {
  Uint8List? value;
  int heads = 0;
  @override
  Future<CitizenBlockRef> getFinalizedHead() async {
    heads++;
    return queryBlock;
  }

  @override
  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef ref) {
    expect(ref, same(queryBlock));
    return TestSdkBoundary.legislateRuntimeContext(ref);
  }

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef ref, Uint8List key) async {
    expect(ref, same(queryBlock));
    return value;
  }
}

void _registerQuery() {
  test('真实缺失返回null、零计票或空签署，绑定块不选择链头', () async {
    final chain = QueryChain(),
        query = LegislateVoteQueryService(
          getFinalizedHead: chain.getFinalizedHead,
          getStorage: chain.getStorage,
          block: queryBlock,
          getSystemEvents: chain.getSystemEvents,
          getRuntimeContext: chain.getRuntimeContext,
          getStorageBatch: chain.getStorageBatch,
        );
    expect(await query.fetchRepresentativeMeta(BigInt.from(7)), null);
    expect(await query.fetchLegislationMeta(BigInt.from(7)), null);
    expect(await query.fetchRepresentativeTally(BigInt.from(7), 0), (
      yes: 0,
      no: 0,
    ));
    expect(await query.fetchReferendumTally(BigInt.from(7)), (yes: 0, no: 0));
    expect(await query.fetchOverrideSigns(BigInt.from(7)), isEmpty);
    expect(chain.heads, 0);
  });
  for (final bytes in [
    <int>[],
    <int>[2],
    <int>[0, 0],
  ]) {
    test('元数据损坏$bytes不得伪装不存在', () async {
      final query = (() {
        final reads0 = QueryChain()..value = Uint8List.fromList(bytes);
        return LegislateVoteQueryService(
          getFinalizedHead: reads0.getFinalizedHead,
          getStorage: reads0.getStorage,
          block: queryBlock,
          getSystemEvents: reads0.getSystemEvents,
          getRuntimeContext: reads0.getRuntimeContext,
          getStorageBatch: reads0.getStorageBatch,
        );
      })();
      await expectLater(
        query.fetchRepresentativeMeta(BigInt.from(7)),
        throwsFormatException,
      );
      await expectLater(
        query.fetchLegislationMeta(BigInt.from(7)),
        throwsFormatException,
      );
    });
  }
  test('签署严格校验bool、数量、重复账户、截断和尾随字节', () async {
    for (final bytes in [
      <int>[],
      [4, ...List.filled(32, 1), 2],
      [4, ...List.filled(32, 1), 1, 0],
      [8, ...List.filled(32, 1), 1, ...List.filled(32, 1), 1],
      [32],
    ]) {
      final query = (() {
        final reads0 = QueryChain()..value = Uint8List.fromList(bytes);
        return LegislateVoteQueryService(
          getFinalizedHead: reads0.getFinalizedHead,
          getStorage: reads0.getStorage,
          block: queryBlock,
          getSystemEvents: reads0.getSystemEvents,
          getRuntimeContext: reads0.getRuntimeContext,
          getStorageBatch: reads0.getStorageBatch,
        );
      })();
      await expectLater(
        query.fetchOverrideSigns(BigInt.from(7)),
        throwsFormatException,
      );
      await expectLater(
        query.fetchGuardSigns(BigInt.from(7)),
        throwsFormatException,
      );
    }
  });
  test('账本准确保留反对方向，损坏计票与票据失败关闭', () async {
    final chain = QueryChain()
      ..value = Uint8List.fromList([4, ...List.filled(32, 1), 0]);
    final query = LegislateVoteQueryService(
      getFinalizedHead: chain.getFinalizedHead,
      getStorage: chain.getStorage,
      block: queryBlock,
      getSystemEvents: chain.getSystemEvents,
      getRuntimeContext: chain.getRuntimeContext,
      getStorageBatch: chain.getStorageBatch,
    );
    expect(
      (await query.fetchOverrideSigns(BigInt.from(7))).single.approve,
      false,
    );
    chain.value = Uint8List.fromList([2]);
    await expectLater(
      query.fetchRepresentativeTally(BigInt.from(7), 0),
      throwsFormatException,
    );
    await expectLater(
      query.fetchReferendumTally(BigInt.from(7)),
      throwsFormatException,
    );
    await expectLater(
      query.fetchRepresentativeVote(
        BigInt.from(7),
        0,
        'CID',
        'ROLE',
        'CN220-CTZN2-198805200-2026',
      ),
      throwsFormatException,
    );
  });
  test('合法法律岗位主体选项，非法Option和非最短Compact拒绝', () {
    expect(
      LegislateVoteQueryService.debugDecodeLegislationMeta(
        Uint8List.fromList([0, 0, 0, 0]),
      ),
      isNotNull,
    );
    for (final bytes in [
      [2, 0, 0, 0],
      [0, 0, 2, 0],
      [0, 1, 0, 0, 0],
      [0, 0, 0, 2],
    ]) {
      expect(
        LegislateVoteQueryService.debugDecodeLegislationMeta(
          Uint8List.fromList(bytes),
        ),
        null,
      );
    }
  });
}

// 验证立法冷热表决的岗位、执行块、事件及账本一致性。 / Verify the consistency of the posts, executive blocks, events and ledgers of the cold and hot voting of the legislation.

final signer = Uint8List.fromList(List.filled(32, 1));
final block = CitizenBlockRef(
  hash: '0x${'ab' * 32}',
  number: BigInt.from(50),
  finality: CitizenBlockFinality.finalized,
);
CitizenPreparedTransaction prepared() => CitizenPreparedTransaction(
  preparationId: 'prepared',
  sourceAccountId: signer,
  callDataHash: Uint8List(32),
  bestBlock: block,
  runtimeSpecNumber: 1,
  transactionFormatNumber: 1,
  nonce: BigInt.from(3),
);
CitizenTransactionExecutionCompleted completed({
  CitizenTransactionResolution resolution =
      CitizenTransactionResolution.finalizedSuccess,
  CitizenExecution? execution,
  bool missing = false,
}) => CitizenTransactionExecutionCompleted(
  executionId: 'execution',
  sourceAccountId: signer,
  callDataHash: Uint8List(32),
  transactionHash: Uint8List(32),
  resolution: resolution,
  execution: missing
      ? null
      : execution ??
            CitizenExecution(
              status: CitizenExecutionStatus.success,
              block: block,
              extrinsicIndex: 2,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
  poolRejectionReason: null,
  replacementHash: null,
);
CitizenTransactionExternalSigningPending pending() =>
    CitizenTransactionExternalSigningPending(
      executionId: 'execution',
      sourceAccountId: signer,
      callDataHash: Uint8List(32),
      qrRequest: 'synthetic-qr',
      expiresAt: DateTime.utc(2027),
    );
TestCitizenTransactionFlow flow({
  bool cold = false,
  CitizenTransactionExecutionCompleted? result,
}) => TestCitizenTransactionFlow()
  ..prepare = ((_, _) async => prepared())
  ..execute = ((_) async => cold ? pending() : result ?? completed())
  ..consume = ((_, _) async => result ?? completed())
  ..cancel = ((_) async {});

class Chain extends TestChainReads {
  Uint8List? storage;
  Uint8List? route;
  Uint8List? events;
  int heads = 0;
  final reads = <CitizenBlockRef>[];
  @override
  Future<CitizenBlockRef> getFinalizedHead() async {
    heads++;
    return block;
  }

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef ref, Uint8List key) async {
    reads.add(ref);
    if (route != null &&
        key.sublist(16, 32).toString() ==
            Hasher.twoxx128.hashString('RepresentativeMetas').toString()) {
      return route;
    }
    return storage;
  }

  @override
  Future<Uint8List?> getSystemEvents(CitizenBlockRef ref) async {
    reads.add(ref);
    return events;
  }

  @override
  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef ref) =>
      TestSdkBoundary.legislateRuntimeContext(ref);
}

Future<Uint8List> _buildCall(
  String pallet,
  String method,
  Object fields,
) async => (await TestSdkBoundary.legislateRuntimeContext(
  CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: CitizenBlockFinality.finalized,
  ),
)).encodeCall(pallet, method, fields);

Future<Object> submit(
  LegislateVoteService service,
  int event,
  bool approve,
) => event == 6
    ? service.executiveSign(
        proposalId: BigInt.from(7),
        approve: approve,
        signerPublicKey: signer,
        externalSigning: (_) async => 'synthetic-response',
      )
    : event == 8
    ? service.overrideSign(
        proposalId: BigInt.from(7),
        approve: approve,
        signerPublicKey: signer,
        externalSigning: (_) async => 'synthetic-response',
      )
    : service.guardVote(
        proposalId: BigInt.from(7),
        approve: approve,
        signerPublicKey: signer,
        externalSigning: (_) async => 'synthetic-response',
      );
void _registerService() {
  test('代表机构投票按当前CID/岗位、同执行块票据及事件确认', () async {
    final chain = Chain()
      ..route = Uint8List.fromList([
        0,
        20,
        ...utf8.encode('CID-A'),
        32,
        ...utf8.encode('DIRECTOR'),
        0,
        0,
        0,
        0,
        0,
        0,
      ])
      ..storage = Uint8List.fromList([0])
      ..events = eventBytes(event: 1, approve: false);
    final tx = flow(cold: true),
        service = LegislateVoteService(
          buildCall: _buildCall,
          eventQuery: (block) => ProposalQueryService(
            block: block,
            getSystemEvents: chain.getSystemEvents,
            getRuntimeContext: chain.getRuntimeContext,
            getFinalizedHead: chain.getFinalizedHead,
            getStorage: chain.getStorage,
            getStorageBatch: chain.getStorageBatch,
          ),
          voteQuery: (block) => LegislateVoteQueryService(
            block: block,
            getSystemEvents: chain.getSystemEvents,
            getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
            getFinalizedHead: chain.getFinalizedHead,
            getStorage: chain.getStorage,
            getStorageBatch: chain.getStorageBatch,
          ),
          prepareTransaction: tx.prepareTransaction,
          executePreparedTransaction: tx.executePreparedTransaction,
          cancelPreparedTransactionExecution:
              tx.cancelPreparedTransactionExecution,
          consumePreparedTransactionQrResponse:
              tx.consumePreparedTransactionQrResponse,
        );
    final result = await service.castRepresentativeVote(
      proposalId: BigInt.from(7),
      voterRoleCode: 'DIRECTOR',
      personCid: 'CN220-CTZN2-198805200-2026',
      approve: false,
      signerPublicKey: signer,
      externalSigning: (_) async => 'synthetic-response',
    );
    expect(result.blockHash, block.hash);
    expect(chain.heads, 1);
    expect(chain.reads.every((ref) => identical(ref, block)), true);
    await expectLater(
      service.castRepresentativeVote(
        proposalId: BigInt.from(7),
        voterRoleCode: 'OTHER',
        personCid: 'CN220-CTZN2-198805200-2026',
        approve: false,
        signerPublicKey: signer,
        externalSigning: (_) async => null,
      ),
      throwsArgumentError,
    );
    expect(tx.prepareCount, 1);
  });
  test('代表事件错误body/岗位以及重复签署事件不得通过', () async {
    for (final mode in ['body', 'role', 'duplicate']) {
      final bytes = eventBytes(
        event: 1,
        body: mode == 'body' ? 1 : 0,
        role: mode == 'role' ? 'OTHER' : 'DIRECTOR',
      );
      final chain = Chain()
        ..route = Uint8List.fromList([
          0,
          20,
          ...utf8.encode('CID-A'),
          32,
          ...utf8.encode('DIRECTOR'),
          0,
          0,
          0,
          0,
          0,
          0,
        ])
        ..events = mode == 'duplicate'
            ? Uint8List.fromList([8, ...bytes.skip(1), ...bytes.skip(1)])
            : bytes;
      await expectLater(
        (() {
          final reads0 = flow();
          return LegislateVoteService(
            buildCall: _buildCall,
            eventQuery: (block) => ProposalQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: chain.getRuntimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            voteQuery: (block) => LegislateVoteQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            prepareTransaction: reads0.prepareTransaction,
            executePreparedTransaction: reads0.executePreparedTransaction,
            cancelPreparedTransactionExecution:
                reads0.cancelPreparedTransactionExecution,
            consumePreparedTransactionQrResponse:
                reads0.consumePreparedTransactionQrResponse,
          );
        })().castRepresentativeVote(
          proposalId: BigInt.from(7),
          voterRoleCode: 'DIRECTOR',
          personCid: 'CN220-CTZN2-198805200-2026',
          approve: true,
          signerPublicKey: signer,
          externalSigning: (_) async => null,
        ),
        throwsStateError,
      );
    }
  });

  for (final event in [6, 8, 10]) {
    for (final approve in [true, false]) {
      for (final cold in [true, false]) {
        test('行政/会签/终审冷热签，终态清账仍核对事件：$event/$approve/$cold', () async {
          final chain = Chain()
                ..events = eventBytes(event: event, approve: approve),
              tx = flow(cold: cold);
          await submit(
            LegislateVoteService(
              buildCall: _buildCall,
              eventQuery: (block) => ProposalQueryService(
                block: block,
                getSystemEvents: chain.getSystemEvents,
                getRuntimeContext: chain.getRuntimeContext,
                getFinalizedHead: chain.getFinalizedHead,
                getStorage: chain.getStorage,
                getStorageBatch: chain.getStorageBatch,
              ),
              voteQuery: (block) => LegislateVoteQueryService(
                block: block,
                getSystemEvents: chain.getSystemEvents,
                getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
                getFinalizedHead: chain.getFinalizedHead,
                getStorage: chain.getStorage,
                getStorageBatch: chain.getStorageBatch,
              ),
              prepareTransaction: tx.prepareTransaction,
              executePreparedTransaction: tx.executePreparedTransaction,
              cancelPreparedTransactionExecution:
                  tx.cancelPreparedTransactionExecution,
              consumePreparedTransactionQrResponse:
                  tx.consumePreparedTransactionQrResponse,
            ),
            event,
            approve,
          );
          expect(chain.heads, 0);
          expect(chain.reads.every((r) => identical(r, block)), true);
          expect(tx.consumeCount, cold ? 1 : 0);
        });
      }
    }
  }
  for (final bad in [
    'direction',
    'signer',
    'proposal',
    'index',
    'phase',
    'missing',
    'record',
  ]) {
    test('事件或账本$bad不符不得报签署成功', () async {
      final chain = Chain()
        ..events = bad == 'missing'
            ? Uint8List.fromList([0])
            : eventBytes(
                approve: bad != 'direction',
                who: bad == 'signer' ? 2 : 1,
                id: bad == 'proposal' ? 8 : 7,
                index: bad == 'index' ? 3 : 2,
                phase: bad == 'phase' ? 1 : 0,
              );
      if (bad == 'record') {
        chain.storage = Uint8List.fromList([4, ...signer, 0]);
      }
      await expectLater(
        submit(
          (() {
            final reads0 = flow();
            return LegislateVoteService(
              buildCall: _buildCall,
              eventQuery: (block) => ProposalQueryService(
                block: block,
                getSystemEvents: chain.getSystemEvents,
                getRuntimeContext: chain.getRuntimeContext,
                getFinalizedHead: chain.getFinalizedHead,
                getStorage: chain.getStorage,
                getStorageBatch: chain.getStorageBatch,
              ),
              voteQuery: (block) => LegislateVoteQueryService(
                block: block,
                getSystemEvents: chain.getSystemEvents,
                getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
                getFinalizedHead: chain.getFinalizedHead,
                getStorage: chain.getStorage,
                getStorageBatch: chain.getStorageBatch,
              ),
              prepareTransaction: reads0.prepareTransaction,
              executePreparedTransaction: reads0.executePreparedTransaction,
              cancelPreparedTransactionExecution:
                  reads0.cancelPreparedTransactionExecution,
              consumePreparedTransactionQrResponse:
                  reads0.consumePreparedTransactionQrResponse,
            );
          })(),
          8,
          true,
        ),
        throwsStateError,
      );
    });
  }
  test('损坏签署账本不能被正确事件掩盖', () async {
    final chain = Chain()
      ..events = eventBytes()
      ..storage = Uint8List.fromList([2]);
    await expectLater(
      submit(
        (() {
          final reads0 = flow();
          return LegislateVoteService(
            buildCall: _buildCall,
            eventQuery: (block) => ProposalQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: chain.getRuntimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            voteQuery: (block) => LegislateVoteQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            prepareTransaction: reads0.prepareTransaction,
            executePreparedTransaction: reads0.executePreparedTransaction,
            cancelPreparedTransactionExecution:
                reads0.cancelPreparedTransactionExecution,
            consumePreparedTransactionQrResponse:
                reads0.consumePreparedTransactionQrResponse,
          );
        })(),
        8,
        true,
      ),
      throwsFormatException,
    );
  });
  test('取消、准备失败与未知结果不查询事件或重签', () async {
    for (final fail in ['cancel', 'prepare', 'execute', 'consume']) {
      final tx = flow(cold: fail == 'cancel' || fail == 'consume'),
          chain = Chain();
      if (fail == 'prepare') {
        tx.prepare = (_, _) async => throw StateError('合成准备失败');
      }
      if (fail == 'execute') {
        tx.execute = (_) async => throw StateError('合成未知执行');
      }
      if (fail == 'consume') {
        tx.consume = (_, _) async => throw StateError('合成未知消费');
      }
      await expectLater(
        LegislateVoteService(
          buildCall: _buildCall,
          eventQuery: (block) => ProposalQueryService(
            block: block,
            getSystemEvents: chain.getSystemEvents,
            getRuntimeContext: chain.getRuntimeContext,
            getFinalizedHead: chain.getFinalizedHead,
            getStorage: chain.getStorage,
            getStorageBatch: chain.getStorageBatch,
          ),
          voteQuery: (block) => LegislateVoteQueryService(
            block: block,
            getSystemEvents: chain.getSystemEvents,
            getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
            getFinalizedHead: chain.getFinalizedHead,
            getStorage: chain.getStorage,
            getStorageBatch: chain.getStorageBatch,
          ),
          prepareTransaction: tx.prepareTransaction,
          executePreparedTransaction: tx.executePreparedTransaction,
          cancelPreparedTransactionExecution:
              tx.cancelPreparedTransactionExecution,
          consumePreparedTransactionQrResponse:
              tx.consumePreparedTransactionQrResponse,
        ).overrideSign(
          proposalId: BigInt.from(7),
          approve: true,
          signerPublicKey: signer,
          externalSigning: (_) async =>
              fail == 'cancel' ? null : 'synthetic-response',
        ),
        throwsStateError,
      );
      expect(chain.reads, isEmpty);
      expect(tx.cancelCount, fail == 'cancel' || fail == 'consume' ? 1 : 0);
      expect(tx.prepareCount, 1);
    }
  });
  test('未知调用、负提案ID、空岗位与坏公钥均拒绝', () async {
    for (final args in [
      (99, 7, null),
      (1, -1, 'ROLE'),
      (1, 7, ''),
      (4, 7, 'ROLE'),
    ]) {
      expect(
        () => LegislateVoteService.buildCallData(
          buildCall: _buildCall,
          callIndex: args.$1,
          proposalId: BigInt.from(args.$2),
          voterRoleCode: args.$3,
          approve: true,
        ),
        throwsArgumentError,
      );
    }
    final tx = flow();
    await expectLater(
      (() {
        final reads0 = Chain();
        return LegislateVoteService(
          buildCall: _buildCall,
          eventQuery: (block) => ProposalQueryService(
            block: block,
            getSystemEvents: reads0.getSystemEvents,
            getRuntimeContext: reads0.getRuntimeContext,
            getFinalizedHead: reads0.getFinalizedHead,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
          ),
          voteQuery: (block) => LegislateVoteQueryService(
            block: block,
            getSystemEvents: reads0.getSystemEvents,
            getRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
            getFinalizedHead: reads0.getFinalizedHead,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
          ),
          prepareTransaction: tx.prepareTransaction,
          executePreparedTransaction: tx.executePreparedTransaction,
          cancelPreparedTransactionExecution:
              tx.cancelPreparedTransactionExecution,
          consumePreparedTransactionQrResponse:
              tx.consumePreparedTransactionQrResponse,
        );
      })().guardVote(
        proposalId: BigInt.from(7),
        approve: true,
        signerPublicKey: Uint8List(31),
        externalSigning: (_) async => null,
      ),
      throwsArgumentError,
    );
    expect(tx.prepareCount, 0);
  });
}
