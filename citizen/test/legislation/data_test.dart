// 验证法律编码及排序。 / Verify the legal code and sorting.

import 'package:citizen_testing/sdk.dart' show testCitizenNetwork;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_citizen/legislation/data.dart'
    show
        LawRegion,
        LawStatus,
        LawTier,
        VoteType,
        decodeImmutableManifest,
        decodeLaw,
        decodeLawIds,
        decodeLawVersion,
        decodeLawVersionLabel,
        decodeOptionBytes,
        encodeLawRegion;

import 'package:citizen_citizen/legislation/service.dart'
    show LegislationVoteQueryService;
import 'package:flutter/material.dart';
import 'package:citizen_citizen/institution/data.dart' show Institution;
import 'package:citizen_citizen/institution/service.dart'
    show InstitutionRepository;
import 'package:citizen_citizen/legislation/page.dart'
    show LegislationTab, sortProvinceLegislationRows;
import 'package:citizen_system/theme.dart';
import 'package:citizen_testing/institution/navigation.dart';
import 'package:citizen_testing/language.dart';

void main() {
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
    final meta = LegislationVoteQueryService.debugDecodeRepresentativeMeta(raw);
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
    final meta = LegislationVoteQueryService.debugDecodeLegislationMeta(raw)!;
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
      LegislationVoteQueryService.debugDecodeRepresentativeMeta(oldRoute),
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
