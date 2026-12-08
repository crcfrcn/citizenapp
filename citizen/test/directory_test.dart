// 验证公权目录加载、缓存、查询和页面。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart' show testCitizenNetwork;
import 'institution.dart';
import 'package:citizen_citizen/directory.dart'
    show
        AdminDivisionBundleLoader,
        AdminDivisionDto,
        CidDirectoryLookup,
        CityInstitutionListPage,
        IsarAdminDivisionStore,
        PublicInstitutionBundleLoader,
        PublicInstitutionDto,
        PublicInstitutionRepository,
        PublicTab,
        formatAreaPath,
        provinceDisplayNameByCode,
        provinceFullNameByCode,
        publicProvinceNamesSet;
import 'package:citizen_citizen/governance.dart'
    show
        GovernanceInstitutionOrder,
        GovernanceInstitutionOrderStore,
        GovernanceTab;
import 'package:citizen_citizen/institution.dart' show InstitutionRepository;
import 'package:citizen_citizen/legislation.dart' show LegislationTab;
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart' as app_store show Entity;
import 'package:citizen_system/sdk.dart' show CitizenNetwork;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  group('数据与编解码', _registerDataTests);
  group('资源加载', _registerLoaderTests);
  group('页面', _registerPageTests);
  group('服务', _registerServiceTests);
  group('存储', _registerStoreTests);
}

void _registerDataTests() {
  group('public_institution_dto_test', _registerDto);
  group('public_provinces_test', _registerProvinces);
}

// 验证机构快照字段、自然行政代码和代表人转换。 / Verify the snapshot field, natural administrative code and representative conversion of the agency.

void _registerDto() {
  group('PublicInstitutionDto.fromJson', () {
    test('解析全字段(行政区只吃 code) + custom_account_names', () {
      final dto = PublicInstitutionDto.fromJson(<String, dynamic>{
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'AH001-ZF000-123456789-2026',
        'full_name': '安徽省人民政府',
        'short_name': '皖府',
        'status': 'ACTIVE',
        'province_code': 'AH',
        'city_code': '001',
        'town_code': '',
        'institution_code': 'ZF',
        'account_count': 3,
        'legal_representative': {
          'family_name': '李',
          'given_name': '大民',
          'cid_number': 'CID-1',
          'account': '11',
        },
        'custom_account_names': ['业务专户A', '业务专户B'],
      });
      expect(dto.cidNumber, 'AH001-ZF000-123456789-2026');
      expect(dto.fullName, '安徽省人民政府');
      expect(dto.provinceCode, 'AH');
      expect(dto.cityCode, '001');
      expect(dto.townCode, '');
      expect(dto.accountCount, 3);
      expect(dto.familyName, '李');
      expect(dto.givenName, '大民');
      expect(dto.accountNames, ['业务专户A', '业务专户B']);
      // 行政区 code + 法定代表人随实体落库。 / Persist administrative-region codes and the legal representative together with the entity.
      final entity = dto.toEntity();
      expect(entity.provinceCode, 'AH');
      expect(entity.cityCode, '001');
      expect(entity.familyName, '李');
      expect(entity.givenName, '大民');
    });

    test('缺省行政区 code → 空串;缺省 custom/法定代表人 → 空/null(无名字 fallback)', () {
      final dto = PublicInstitutionDto.fromJson(<String, dynamic>{
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'X',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 2,
      });
      expect(dto.provinceCode, 'ZS');
      expect(dto.cityCode, '001');
      expect(
        dto.townCode,
        '',
      ); // 缺省镇 code → 空串 / Missing town code → empty string
      expect(dto.accountNames, isEmpty);
      expect(dto.cidState, 'ACTIVE');
      expect(dto.familyName, isNull);
      expect(dto.givenName, isNull);
    });

    test('toEntity 保留六字段真实目录名称', () {
      final dto = PublicInstitutionDto.fromJson(<String, dynamic>{
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'Y',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'LF',
        'account_count': 2,
      });
      final e = dto.toEntity();
      expect(e.cidNumber, 'Y');
      expect(e.fullName, '测试机构全称');
      expect(e.fullNameEn, 'Test Institution');
      expect(e.shortNameZh, '测试机构');
      expect(e.orgCode, 'LF');
      expect(e.accountCount, 2);
    });
    test('六字段缺失、空白、超长或控制字符均拒绝，不以CID或其它语言填补', () {
      final valid = <String, dynamic>{
        'cid_number': 'test',
        'institution_code': 'ZF',
        'full_name': '本地全称',
        'short_name': '本地简称',
        'full_name_zh': '中文全称',
        'short_name_zh': '中文简称',
        'full_name_en': 'Full Name',
        'short_name_en': 'Short Name',
      };
      for (final field in [
        'full_name',
        'short_name',
        'full_name_zh',
        'short_name_zh',
        'full_name_en',
        'short_name_en',
      ]) {
        for (final bad in [null, '', ' name ', 'x' * 129, 'bad\nname']) {
          expect(
            () => PublicInstitutionDto.fromJson({...valid, field: bad}),
            throwsFormatException,
            reason: field,
          );
        }
      }
    });
  });
}

// 验证链上和字典省名逐字一致及规范省代码映射。 / Verify that the province name on the chain is consistent with the dictionary word by word and the provincial code mapping is standardized.

void _registerProvinces() {
  test('链上省名集合 == 字典 provinces.json 省名集合(逐字对齐守卫)', () {
    final file = File('assets/divisions/provinces.json');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'packages/citizen_assets/divisions/provinces.json 必须存在(字典数据包)',
    );

    final dictNames = (jsonDecode(file.readAsStringSync()) as List<dynamic>)
        .map((e) => (e as Map<String, dynamic>)['name'] as String)
        .toSet();
    final chainNames = publicProvinceNamesSet();

    // 集合相等:链上常量与字典一一对应,零漂移。 / The set is equal: the constant on the chain corresponds to the dictionary one by one, with zero drift.
    expect(
      chainNames,
      equals(dictNames),
      reason:
          '链上省名与 china.sqlite 派生字典省名不一致——'
          '改名只改 china.sqlite,且需同步链上常量。',
    );
  });

  test('省 code → 全名/展示名映射来自链上常量(中枢省=ZS)', () {
    expect(provinceFullNameByCode('ZS'), '中枢省');
    expect(provinceDisplayNameByCode('ZS'), '中枢');
    // 未知 code 回退 code 本身(绝不崩)。 / Unknown code returns to the code itself (nevent collapse).
    expect(provinceFullNameByCode('ZZ'), 'ZZ');
  });
}

void _registerLoaderTests() {
  group('admin_division_bundle_assets_test', _registerAssets);
  group('public_institution_bundle_loader_test', _registerBundle);
}

// 从真实资源包导入行政区字典并核对省市自然代码关联。 / Import the administrative dictionary from the real resource package and check the natural code association of the province and city.

void _registerAssets() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实 assets 数据包灌入后 cityNameMap(JL)[001]==南关市', () async {
    final store = FakeAdminDivisionStore();
    final loader = AdminDivisionBundleLoader(
      store: store,
      bundle: rootBundle,
      versionKv: FakeDataVersionKv(),
    );

    final changed = await loader.ensureSynced();
    expect(changed, isTrue, reason: '首装应从 assets 全量灌入字典');
    expect(
      await store.divisionCount(),
      greaterThan(40000),
      reason: '全国省/市/镇字典应≈4.2 万条',
    );

    final jl = await store.cities('JL');
    final nameMap = {for (final d in jl) d.cityCode: d.regionName};
    expect(nameMap['001'], '南关市', reason: '市名须 join 到字典,不回退 code');
    expect(nameMap['002'], '春阳市');
  });
}

// 验证机构快照分片增量对账、合法空分片及失败不推进游标。 / Verification agency snapshot fragmentation incremental reconciliation, legal empty fragmentation and failure do not advance the cursor.

class _MapBundle extends AssetBundle {
  _MapBundle(this._files);
  final Map<String, String> _files;

  @override
  Future<ByteData> load(String key) async => throw UnimplementedError();

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final value = _files[key];
    if (value == null) throw FlutterError('asset not found: $key');
    return value;
  }
}

/// 构造一个不触碰全局 Isar 的机构 loader(字典 loader 也走 fake + fake 版本游标)。 / Construct an institutional loader that does not touch the global Isar (dictionary loader also goes fake + fake version cursor).
PublicInstitutionBundleLoader buildLoader({
  required FakePublicInstitutionStore store,
  required AssetBundle bundle,
  FakeDataVersionKv? institutionKv,
  FakeDataVersionKv? divisionKv,
  FakeAdminDivisionStore? divisionStore,
}) {
  final divLoader = AdminDivisionBundleLoader(
    store: divisionStore ?? FakeAdminDivisionStore(),
    bundle: bundle,
    versionKv: divisionKv ?? FakeDataVersionKv(),
  );
  return PublicInstitutionBundleLoader(
    store: store,
    bundle: bundle,
    divisionLoader: divLoader,
    versionKv: institutionKv ?? FakeDataVersionKv(),
  );
}

/// 新格式机构 manifest:provinces:[{province_name,manifest_version,count}]。 / New format organization manifest:provinces:[{province_name,manifest_version,count}].
String _instManifest({
  required String version,
  required List<Map<String, Object>> provinces,
}) => jsonEncode({'version': version, 'provinces': provinces});

void _registerBundle() {
  for (final badShard in <String?>[
    null,
    'not json',
    '{}',
    jsonEncode({
      'province_name': '中枢省',
      'manifest_version': 'next',
      'institutions': [],
    }),
  ]) {
    test('机构分片缺失或损坏不删除现存数据、不推进游标，原版本可重试：$badShard', () async {
      final files = <String, String>{
        'packages/citizen_assets/institutions/manifest.json': _instManifest(
          version: 'next-global',
          provinces: [
            {'province_name': '中枢省', 'manifest_version': 'next', 'count': 1},
          ],
        ),
      };
      const shard = 'packages/citizen_assets/institutions/中枢省.json';
      if (badShard != null) files[shard] = badShard;
      final store = FakePublicInstitutionStore();
      await store.upsertInstitutions([
        PublicInstitutionDto.fromJson({
          'full_name': '测试机构全称',
          'short_name': '测试机构',
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': 'old',
          'province_code': 'ZS',
          'institution_code': 'PRC',
          'account_count': 1,
        }),
      ]);
      await store.setProvinceVersion('中枢省', 'old');
      final kv = FakeDataVersionKv()
        ..globalVersion = 'old-global'
        ..provinceVersions = {'中枢省': 'old'};
      final loader = buildLoader(
        store: store,
        bundle: _MapBundle(files),
        institutionKv: kv,
      );
      await expectLater(loader.ensureSynced(), throwsFormatException);
      expect(store.byId.keys, ['old']);
      expect(store.deleteCalls, 0);
      expect(kv.globalVersion, 'old-global');
      expect(kv.provinceVersions, {'中枢省': 'old'});
      expect(await store.provinceVersion('中枢省'), 'old');
      files[shard] = jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'next',
        'institutions': [
          {
            'full_name': '测试机构全称',
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'new',
            'province_code': 'ZS',
            'institution_code': 'PRC',
            'account_count': 1,
          },
        ],
      });
      expect(await loader.ensureSynced(), isTrue);
      expect(store.byId.keys, ['new']);
      expect(kv.globalVersion, 'next-global');
      expect(kv.provinceVersions, {'中枢省': 'next'});
    });
  }
  test('旧版已误推进的机构游标靠省级成功记录在同版本恢复', () async {
    final store = FakePublicInstitutionStore();
    // 另一个省有数据，不能用全库非空判断失败省已完成。 / Another province has data, and the whole library cannot be used to judge that the failed province has been completed.
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson({
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'LN-kept',
        'province_code': 'LN',
        'institution_code': 'PRC',
        'account_count': 1,
      }),
    ]);
    await store.setProvinceVersion('岭南省', 'same');
    final kv = FakeDataVersionKv()
      ..globalVersion = 'same'
      ..provinceVersions = {'中枢省': 'same', '岭南省': 'same'};
    final files = <String, String>{
      'packages/citizen_assets/institutions/manifest.json': _instManifest(
        version: 'same',
        provinces: [
          {'province_name': '中枢省', 'manifest_version': 'same', 'count': 1},
          {'province_name': '岭南省', 'manifest_version': 'same', 'count': 1},
        ],
      ),
    };
    final loader = buildLoader(
      store: store,
      bundle: _MapBundle(files),
      institutionKv: kv,
    );
    await expectLater(loader.ensureSynced(), throwsFormatException);
    files['packages/citizen_assets/institutions/中枢省.json'] = jsonEncode({
      'province_name': '中枢省',
      'manifest_version': 'same',
      'institutions': [
        {
          'full_name': '测试机构全称',
          'short_name': '测试机构',
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': 'ZS-restored',
          'province_code': 'ZS',
          'institution_code': 'PRC',
          'account_count': 1,
        },
      ],
    });
    files['packages/citizen_assets/institutions/岭南省.json'] = jsonEncode({
      'province_name': '岭南省',
      'manifest_version': 'same',
      'institutions': [
        {
          'full_name': '测试机构全称',
          'short_name': '测试机构',
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': 'LN-kept',
          'province_code': 'LN',
          'institution_code': 'PRC',
          'account_count': 1,
        },
      ],
    });
    expect(await loader.ensureSynced(), isTrue);
    expect(store.byId.keys.toSet(), {'LN-kept', 'ZS-restored'});
  });
  test('机构合法空分片清理本省旧记录后才记成功', () async {
    final store = FakePublicInstitutionStore();
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson({
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'stale',
        'province_code': 'ZS',
        'institution_code': 'PRC',
        'account_count': 1,
      }),
    ]);
    final kv = FakeDataVersionKv();
    final loader = buildLoader(
      store: store,
      institutionKv: kv,
      bundle: _MapBundle({
        'packages/citizen_assets/institutions/manifest.json': _instManifest(
          version: 'empty',
          provinces: [
            {'province_name': '中枢省', 'manifest_version': 'empty', 'count': 0},
          ],
        ),
        'packages/citizen_assets/institutions/中枢省.json': jsonEncode({
          'province_name': '中枢省',
          'manifest_version': 'empty',
          'institutions': [],
        }),
      }),
    );
    expect(await loader.ensureSynced(), isTrue);
    expect(store.byId, isEmpty);
    expect(kv.globalVersion, 'empty');
  });

  test('首装:载入 manifest(新格式)+ 省分片 → 写库 + 省顺序 + 版本戳', () async {
    final bundle = _MapBundle({
      'packages/citizen_assets/institutions/manifest.json': _instManifest(
        version: '1',
        provinces: const [
          {'province_name': '中枢省', 'manifest_version': 'cz-1', 'count': 1},
        ],
      ),
      'packages/citizen_assets/institutions/中枢省.json': jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'cz-1',
        'institutions': [
          {
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'ZS001-ZF000-1-2026',
            'full_name': '中枢省人民政府',
            'province_code': 'ZS',
            'city_code': '001',
            'institution_code': 'ZF',
            'account_count': 2,
          },
        ],
      }),
    });
    final store = FakePublicInstitutionStore();
    final kv = FakeDataVersionKv();
    final loader = buildLoader(store: store, bundle: bundle, institutionKv: kv);

    final changed = await loader.ensureSynced();

    expect(changed, isTrue);
    expect(store.byId.containsKey('ZS001-ZF000-1-2026'), isTrue);
    expect(store.byId['ZS001-ZF000-1-2026']!.provinceCode, 'ZS');
    expect(store.byId['ZS001-ZF000-1-2026']!.cityCode, '001');
    expect(await store.listProvinces(), ['中枢省']);
    expect(await store.provinceVersion('中枢省'), 'cz-1');
    expect(kv.globalVersion, '1');
    expect(kv.provinceVersions, {'中枢省': 'cz-1'});
  });

  test('全局 version 相等但省级 manifest_version 变化 → 仍 reconcile 机构分片', () async {
    final store = FakePublicInstitutionStore();
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'ZS001-ZF000-1-2026',
        'full_name': '旧名机构',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 2,
      }),
    ]);
    final kv = FakeDataVersionKv()
      ..globalVersion = '1'
      ..provinceVersions = {'中枢省': 'cz-old'};
    final bundle = _MapBundle({
      'packages/citizen_assets/institutions/manifest.json': _instManifest(
        version: '1',
        provinces: const [
          {'province_name': '中枢省', 'manifest_version': 'cz-new', 'count': 1},
        ],
      ),
      'packages/citizen_assets/institutions/中枢省.json': jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'cz-new',
        'institutions': [
          {
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'ZS001-ZF000-1-2026',
            'full_name': '新名机构',
            'province_code': 'ZS',
            'city_code': '001',
            'institution_code': 'ZF',
            'account_count': 2,
          },
        ],
      }),
    });
    final loader = buildLoader(store: store, bundle: bundle, institutionKv: kv);

    final changed = await loader.ensureSynced();

    expect(changed, isTrue);
    expect(store.byId['ZS001-ZF000-1-2026']!.fullName, '新名机构');
    expect(kv.globalVersion, '1');
    expect(kv.provinceVersions, {'中枢省': 'cz-new'});
  });

  test('reconcile:改名 + 删除 + 新增,没变的省不动', () async {
    // 本地:中枢省[A 旧名, B 待删](manifest_version=cz-1)、岭南省[X](manifest_version=ln-1)。 / Local: Central Province [A old name, B to be deleted] (manifest_version=cz-1), Lingnan Province [X] (manifest_version=ln-1).
    // manifest:中枢省 manifest_version 变(cz-1→cz-2),岭南省 manifest_version 不变。 / Manifest: central province manifest_version change (cz-1→cz-2), Lingnan province manifest_version remains unchanged.
    final store = FakePublicInstitutionStore();
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'A',
        'full_name': '旧名机构',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 1,
      }),
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'B',
        'full_name': '待删机构',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 1,
      }),
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'X',
        'full_name': '岭南机构',
        'province_code': 'LN',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 1,
      }),
    ]);
    await store.setProvinceVersion('岭南省', 'ln-1');
    final kv = FakeDataVersionKv()
      ..globalVersion = 'before'
      ..provinceVersions = {'中枢省': 'cz-1', '岭南省': 'ln-1'};
    final bundle = _MapBundle({
      'packages/citizen_assets/institutions/manifest.json': _instManifest(
        version: 'after',
        provinces: const [
          {
            'province_name': '中枢省',
            'manifest_version': 'cz-2',
            'count': 2,
          }, // 变了 / Changed
          {
            'province_name': '岭南省',
            'manifest_version': 'ln-1',
            'count': 1,
          }, // 不变 / Be unchanged
        ],
      ),
      'packages/citizen_assets/institutions/中枢省.json': jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'cz-2',
        'institutions': [
          // A 改名,B 不在(删),C 新增。 / A change the name, B is not there (delete), C add.
          {
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'A',
            'full_name': '新名机构',
            'province_code': 'ZS',
            'city_code': '001',
            'institution_code': 'ZF',
            'account_count': 1,
          },
          {
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'C',
            'full_name': '新增机构',
            'province_code': 'ZS',
            'city_code': '002',
            'institution_code': 'ZF',
            'account_count': 1,
          },
        ],
      }),
      // 岭南省分片故意不提供:若误读会 return(无分片),证明没读它。 / The fragment in Lingnan Province deliberately does not provide it: if it is read incorrectly, it will return (no fragment), which proves that it has not been read.
    });
    final loader = buildLoader(store: store, bundle: bundle, institutionKv: kv);

    final changed = await loader.ensureSynced();

    expect(changed, isTrue);
    expect(store.byId['A']!.fullName, '新名机构'); // 改名 / Rename
    expect(store.byId.containsKey('B'), isFalse); // 删除 / Cut out
    expect(store.byId['C']!.fullName, '新增机构'); // 新增 / Add
    expect(
      store.byId.containsKey('X'),
      isTrue,
    ); // 岭南省没动,X 仍在 / Lingnan Province has not moved, X is still
    expect(store.lastUpsertCids, [
      'A',
      'C',
    ]); // 只写改名/新增,不重写整省 / Only rename/add, do not rewrite the whole province.
    expect(kv.globalVersion, 'after');
    expect(kv.provinceVersions, {'中枢省': 'cz-2', '岭南省': 'ln-1'});
  });

  test('没变的省不读分片(deleteCalls/upsertCalls 不为该省增加)', () async {
    final store = FakePublicInstitutionStore();
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'X',
        'province_code': 'LN',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 1,
      }),
    ]);
    await store.setProvinceVersion('岭南省', 'ln-1');
    final kv = FakeDataVersionKv()
      ..globalVersion = 'before'
      ..provinceVersions = {'岭南省': 'ln-1'};
    // 全局 version 变了(强制进入逐省比对),但岭南省 manifest_version 没变 → 不 reconcile。 / The global version has changed (forced to enter the province-by-provincial comparison), but the Lingnan province manifest_version has not changed → not reconcile.
    final bundle = _MapBundle({
      'packages/citizen_assets/institutions/manifest.json': _instManifest(
        version: 'after',
        provinces: const [
          {'province_name': '岭南省', 'manifest_version': 'ln-1', 'count': 1},
        ],
      ),
    });
    final loader = buildLoader(store: store, bundle: bundle, institutionKv: kv);

    final upsertBefore = store.upsertCalls;
    final deleteBefore = store.deleteCalls;
    final changed = await loader.ensureSynced();

    expect(changed, isFalse);
    expect(
      store.upsertCalls,
      upsertBefore,
    ); // 没读分片、没 upsert / I didn't read the split film, I didn't upsert
    expect(store.deleteCalls, deleteBefore);
    // 但全局 version 仍落到 after(完成标记)。 / But the global version still falls into after (complete mark).
    expect(kv.globalVersion, 'after');
  });

  test('manifest 缺省级版本表 → 不写库、不删除本地数据', () async {
    final bundle = _MapBundle({
      'packages/citizen_assets/institutions/manifest.json': jsonEncode({
        'version': '1',
        'provinces': ['中枢省'],
      }),
      'packages/citizen_assets/institutions/中枢省.json': jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'cz-1',
        'institutions': [
          {
            'short_name': '测试机构',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'ZS001',
            'full_name': '新名机构',
            'province_code': 'ZS',
            'city_code': '001',
            'institution_code': 'ZF',
            'account_count': 2,
          },
        ],
      }),
    });
    final store = FakePublicInstitutionStore();
    await store.upsertInstitutions([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'ZS001',
        'full_name': '旧名机构',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 2,
      }),
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': 'STALE',
        'full_name': '旧残留机构',
        'province_code': 'ZS',
        'city_code': '001',
        'institution_code': 'ZF',
        'account_count': 2,
      }),
    ]);
    final loader = buildLoader(store: store, bundle: bundle);
    final upsertBefore = store.upsertCalls;
    final deleteBefore = store.deleteCalls;

    await expectLater(loader.ensureSynced(), throwsFormatException);
    expect(store.upsertCalls, upsertBefore);
    expect(store.deleteCalls, deleteBefore);
    expect(store.byId.containsKey('ZS001'), isTrue);
    expect(store.byId['ZS001']!.fullName, '旧名机构');
    expect(store.byId.containsKey('STALE'), isTrue);
    expect(store.provinceOrder, isEmpty);
    expect(await store.listProvinces(), ['ZS']);
  });

  test('无数据包 → loadFromBundle 返回 false 不崩', () async {
    final store = FakePublicInstitutionStore();
    final loader = buildLoader(store: store, bundle: _MapBundle(const {}));
    expect(await loader.loadFromBundle(), isFalse);
  });
}

void _registerPageTests() {
  group('city_institution_list_page_test', _registerCity);
  group('public_page_test', _registerPublic);
}

// 验证城市目录未返回时立即呈现列表页结构。 / Verify that the list page structure is displayed immediately when the city directory is not returned.

class _PendingCityRepository extends PublicInstitutionRepository {
  _PendingCityRepository() : super(store: FakePublicInstitutionStore());

  final Completer<List<app_store.Entity>> completer =
      Completer<List<app_store.Entity>>();

  @override
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) => completer.future;
}

void _registerCity() {
  testWidgets('城市目录未返回时直接显示列表页且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: CityInstitutionListPage(
          provinceCode: 'ZS',
          cityCode: '001',
          cityName: '中央',
          repository: _PendingCityRepository(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('中央公权机构'), findsOneWidget);
    expect(find.text('正在读取公权机构'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('city-institution-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

// 验证省市和关注导航及行政字典迟到后的名称更新。 / Verify the name update after the province and city and pay attention to navigation and administrative dictionary late.

// 公权机构导航 widget 测试。 / Public authority navigation widget test.
//
// 行政区目录:机构只存 code(中枢省=ZS,链上常量派生);省名走链上常量、市名走字典。 / Administrative region directory: the institution only stores code (central province = ZS, constants on the chain); the province name goes to the constant on the chain, and the city name goes to the dictionary.

Widget _wrap(Widget child) => TestLanguageApp(home: Scaffold(body: child));

class _PendingPublicRepository extends PublicInstitutionRepository {
  _PendingPublicRepository() : super(store: FakePublicInstitutionStore());

  final Completer<List<app_store.Entity>> completer =
      Completer<List<app_store.Entity>>();

  @override
  Future<bool> ensureSynced() async => false;

  @override
  Future<List<app_store.Entity>> listSubscribed(String cidNumber) =>
      completer.future;
}

void _registerPublic() {
  testWidgets('关注目录未返回时直接显示公权导航且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      _wrap(
        PublicTab(
          repository: _PendingPublicRepository(),
          cidNumberProvider: () async => 'CID-USER',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('公权机构'), findsOneWidget);
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('中枢'), findsOneWidget);
    expect(find.text('正在读取公权机构目录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('public-directory-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('字典延迟就绪:先回退 code,ensureSynced 完成后回刷成市名(时序回归)', (tester) async {
    // 回归 20260623 时序 bug:首装字典(4.2 万条)还在灌库时市名回退 code(001), / Regression for the 20260623 timing bug: while the initial dictionary import of 42,000 entries is still running, city names fall back to code (001),
    // 同步完成后 _syncThenRefresh 须清脏缓存按就绪字典重 join,否则永远停在 001。 / After the synchronization is completed, _syncThenRefresh must clear the dirty cache and rejoin according to the ready dictionary, otherwise it will always stop at 001.
    final gate = Completer<void>();
    final repo = await buildLateDictRepo(
      provinceOrder: const ['ZS'],
      institutions: [seedDto('A', provinceCode: 'ZS', cityCode: '001')],
      lateCityNames: const {'ZS|001': '中央'},
      gate: gate.future,
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    // 字典未就绪(gate 未开):进省看市,市名回退 code,且这种脏列表不入缓存。 / The dictionary is not ready (gate is not opened): enter the province to see the city, the city name is reverted code, and this kind of dirty list is not cached.
    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();
    expect(find.text('001'), findsOneWidget);
    expect(find.text('中央'), findsNothing);

    // 字典灌完(gate 打开)→ _syncThenRefresh 清脏缓存重 join → 显示市名。 / After the dictionary is filled (gate open) → _syncThenRefresh clean the dirty cache and join → display the city name.
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('中央'), findsOneWidget);
    expect(find.text('001'), findsNothing);
  });

  testWidgets('顶部显示"公权机构"标题 + 左栏 关注 + 规范省份(对称治理)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [seedDto('A', provinceCode: 'ZS', cityCode: '001')],
      cityNames: const {'ZS|001': '中央'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    // 标题与治理 tab"治理机构"对称。 / The title is symmetrical with the governance tab "Governance Agency".
    expect(find.text('公权机构'), findsWidgets);
    // 左栏:关注 + 省名展示**不带"省"**(中枢/岭南),来自链上常量。 / Left column: Follow + province name display ** without "provincial" ** (hub/Lingnan), from the constant on the chain.
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('中枢'), findsOneWidget);
    expect(find.text('岭南'), findsOneWidget);
    expect(find.text('中枢省'), findsNothing);
    // 关注默认选中 + 无订阅空态。 / Pay attention to the default selection + no subscription blank state.
    expect(find.text('还没有关注的公权机构'), findsOneWidget);
  });

  testWidgets('选中某省 → 右侧显示该省市列表(市名来自字典)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001'),
        seedDto('B', provinceCode: 'ZS', cityCode: '002'),
      ],
      cityNames: const {'ZS|001': '中央', 'ZS|002': '北区'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();

    expect(find.text('中央'), findsOneWidget);
    expect(find.text('北区'), findsOneWidget);
  });

  testWidgets('点市 → 进入该市公权机构列表页', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001', name: '中枢省人民政府'),
      ],
      cityNames: const {'ZS|001': '中央'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中央'));
    await tester.pumpAndSettle();

    expect(find.text('中央公权机构'), findsOneWidget); // AppBar 标题 / AppBar title
    expect(find.text('中枢省人民政府'), findsOneWidget);
  });

  testWidgets('关注分组渲染我订阅的机构(所属地 省名·市名 字典 join)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001', name: '中枢省人民政府'),
      ],
      cityNames: const {'ZS|001': '中央'},
      subscriptions: const {'CID-USER': 'A'},
    );
    await tester.pumpWidget(
      _wrap(
        PublicTab(repository: repo, cidNumberProvider: () async => 'CID-USER'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('中枢省人民政府'), findsOneWidget);
    expect(find.text('中枢 · 中央'), findsOneWidget);
  });
}

void _registerServiceTests() {
  group('cid_directory_lookup_test', _registerLookup);
  group('directory_readiness_test', _registerReady);
}

// 验证按CID反查机构省市和代表人及缺失结果。 / Verify the provinces, cities and representatives of the counter-checking institutions according to CID and the missing results.

void _registerLookup() {
  const cid = 'GD001-GCB08-067440774-2026';

  Future<CidDirectoryLookup> seedLookup(List<PublicInstitutionDto> rows) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['GD'],
      institutions: rows,
      cityNames: const {'GD|001': '广州市'},
    );
    return CidDirectoryLookup(repository: repo);
  }

  test('命中:反查出省/市/法定代表人(省名链上常量、市名字典 join)', () async {
    final lookup = await seedLookup([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': cid,
        'full_name': '广东省公民储备委员会',
        'province_code': 'GD',
        'city_code': '001',
        'institution_code': 'GCB',
        'account_count': 2,
        'legal_representative': {
          'family_name': '程',
          'given_name': '伟',
          'cid_number': 'CID-1',
          'account': '11',
        },
      }),
    ]);
    final info = await lookup.lookup(cid);
    expect(info, isNotNull);
    expect(info!.provinceName, '广东省');
    expect(info.cityName, '广州市');
    expect(info.familyName, '程');
    expect(info.givenName, '伟');
  });

  test('命中但无法定代表人:familyName/givenName 为 null', () async {
    final lookup = await seedLookup([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': cid,
        'full_name': '广东省公民储备委员会',
        'province_code': 'GD',
        'city_code': '001',
        'institution_code': 'GCB',
        'account_count': 2,
      }),
    ]);
    final info = await lookup.lookup(cid);
    expect(info?.familyName, isNull);
    expect(info?.givenName, isNull);
    expect(info?.provinceName, '广东省');
  });

  test('反查不到未知机构 CID 时返回 null', () async {
    final lookup = await seedLookup([
      PublicInstitutionDto.fromJson(<String, dynamic>{
        'full_name': '测试机构全称',
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': cid,
        'province_code': 'GD',
        'city_code': '001',
        'institution_code': 'GCB',
        'account_count': 2,
      }),
    ]);
    final info = await lookup.lookup('GD001-CGOV0-000000000-2026');
    expect(info, isNull);
  });
}

// 验证目录导入并发合并、后台完成就地呈现和失败重试。 / Verify coalescing concurrent directory imports, updating the current view after background completion, and retrying failures.

const _institutionDir = 'packages/citizen_assets/institutions';

class _HeldBundle extends AssetBundle {
  Completer<String> manifest = Completer<String>();
  int manifestReads = 0;

  @override
  Future<ByteData> load(String key) async => throw UnimplementedError();

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    if (key == '$_institutionDir/manifest.json') {
      manifestReads++;
      return manifest.future;
    }
    if (key == '$_institutionDir/中枢省.json') {
      return jsonEncode({
        'province_name': '中枢省',
        'manifest_version': 'synthetic-shard',
        'institutions': [
          {
            'short_name': '合成国家储委会',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'synthetic-nrc',
            'full_name': '合成国家储委会',
            'institution_code': 'NRC',
            'province_code': 'ZS',
            'account_count': 2,
          },
          {
            'short_name': '合成省储委会',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'synthetic-prc',
            'full_name': '合成省储委会',
            'institution_code': 'PRC',
            'province_code': 'ZS',
            'account_count': 2,
          },
          {
            'short_name': '合成国家立法院',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'synthetic-nlg',
            'full_name': '合成国家立法院',
            'institution_code': 'NLG',
            'province_code': 'ZS',
            'account_count': 2,
          },
          {
            'short_name': '合成省立法院',
            'full_name_zh': '测试机构全称',
            'short_name_zh': '测试机构',
            'full_name_en': 'Test Institution',
            'short_name_en': 'Test Inst.',

            'cid_number': 'synthetic-plg',
            'full_name': '合成省立法院',
            'institution_code': 'PLG',
            'province_code': 'ZS',
            'account_count': 2,
          },
        ],
      });
    }
    throw FlutterError('synthetic asset missing');
  }

  void release() => manifest.complete(
    jsonEncode({
      'version': 'synthetic-snapshot',
      'provinces': [
        {
          'province_name': '中枢省',
          'manifest_version': 'synthetic-shard',
          'count': 4,
        },
      ],
    }),
  );
}

class _ReadyDivisions extends AdminDivisionBundleLoader {
  _ReadyDivisions()
    : super(store: FakeAdminDivisionStore(), versionKv: FakeDataVersionKv());

  @override
  Future<bool> ensureSynced() async => false;
}

class _MemoryOrder extends GovernanceInstitutionOrderStore {
  @override
  Future<GovernanceInstitutionOrder> read() async =>
      const GovernanceInstitutionOrder();
}

PublicInstitutionRepository _directory(_HeldBundle bundle) {
  final store = FakePublicInstitutionStore();
  final divisions = FakeAdminDivisionStore();
  return PublicInstitutionRepository(
    store: store,
    divisionStore: divisions,
    loader: PublicInstitutionBundleLoader(
      store: store,
      divisionStore: divisions,
      divisionLoader: _ReadyDivisions(),
      versionKv: FakeDataVersionKv(),
      bundle: bundle,
    ),
  );
}

void _registerReady() {
  group('实际默认目录消费者', () {
    useIsolatedIsar();
    test('独立默认仓储共享同一个导入中的Future及真实目录结果', () async {
      final first = PublicInstitutionRepository(),
          second = PublicInstitutionRepository();
      expect(identical(first, second), isFalse);
      final a = first.ensureSynced(), b = second.ensureSynced();
      expect(identical(a, b), isTrue);
      await Future.wait([a, b]);
      expect(await first.store.institutionCount(), 49593);
      expect(await second.store.institutionCount(), 49593);
      expect(await first.ensureSynced(), isFalse);
    });
  });

  test('并发目录同步合并导入，完成后仍按省级游标对账', () async {
    final bundle = _HeldBundle();
    final directory = _directory(bundle);
    final first = directory.ensureSynced();
    final second = directory.ensureSynced();
    expect(identical(first, second), isTrue);
    bundle.release();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(bundle.manifestReads, 1);
    expect(await directory.store.institutionCount(), 4);
    expect(await directory.ensureSynced(), isFalse);
    expect(bundle.manifestReads, 2);
  });

  for (final governance in [true, false]) {
    final label = governance ? '治理' : '立法';
    Widget page(PublicInstitutionRepository directory) => governance
        ? GovernanceTab(
            repository: InstitutionRepository(
              network: testCitizenNetwork,
              directory: directory,
            ),
            orderStore: _MemoryOrder(),
          )
        : LegislationTab(
            repository: InstitutionRepository(
              network: testCitizenNetwork,
              directory: directory,
            ),
          );

    testWidgets('$label 在后台导入完成后显示机构，无需重新进入页面', (tester) async {
      final bundle = _HeldBundle();
      final directory = _directory(bundle);
      // 提案页已启动导入，切到另一个页面时复用同一任务。 / The proposal page has been imported, and the same task is reused when it is cut to another page.
      final proposalSync = directory.ensureSynced();
      await tester.pumpWidget(
        TestLanguageApp(
          builder: (context, child) => Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: child,
          ),
          home: Scaffold(body: page(directory)),
        ),
      );
      await tester.pump();
      expect(find.text('正在读取$label机构'), findsOneWidget);
      expect(find.text(governance ? '合成省储委会' : '合成省立法院'), findsNothing);
      bundle.release();
      await proposalSync;
      await tester.pumpAndSettle();
      expect(find.text(governance ? '合成省储委会' : '合成省立法院'), findsOneWidget);
      expect(find.text('正在读取$label机构'), findsNothing);
      expect(bundle.manifestReads, 1);
    });

    testWidgets('$label 同步失败后可用原重试按钮恢复', (tester) async {
      final bundle = _HeldBundle();
      await tester.pumpWidget(
        TestLanguageApp(
          builder: (context, child) => Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: child,
          ),
          home: Scaffold(body: page(_directory(bundle))),
        ),
      );
      await tester.pump();
      bundle.manifest.completeError(StateError('synthetic import failure'));
      await tester.pumpAndSettle();
      expect(find.text('$label机构读取失败，请重试'), findsOneWidget);
      bundle.manifest = Completer<String>();
      await tester.tap(find.text('重试'));
      await tester.pump();
      bundle.release();
      await tester.pumpAndSettle();
      expect(find.text(governance ? '合成省储委会' : '合成省立法院'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });
  }
}

// 验证行政区自然索引隔离、字典导入及显示路径名称回退。 / Verify the isolation of the natural index of the administrative region, the import of the dictionary and the return of the display path name.

class _DirectoryStoreBundle extends AssetBundle {
  _DirectoryStoreBundle(this._files);
  final Map<String, String> _files;

  @override
  Future<ByteData> load(String key) async => throw UnimplementedError();

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final value = _files[key];
    if (value == null) throw FlutterError('asset not found: $key');
    return value;
  }
}

void _registerStoreTests() {
  group('行政区自然索引真实存储', () {
    useIsolatedIsar();

    test('同号市镇按完整父级隔离，省筛选不会误命中代码前缀', () async {
      final store = IsarAdminDivisionStore(isar: await UserIsar.instance.db());
      await store.upsertDivisions(const [
        AdminDivisionDto(provinceCode: 'LN', regionName: '省'),
        AdminDivisionDto(provinceCode: 'LN', cityCode: '001', regionName: '市一'),
        AdminDivisionDto(
          provinceCode: 'LNA',
          cityCode: '001',
          regionName: '市二',
        ),
        AdminDivisionDto(
          provinceCode: 'LN',
          cityCode: '001',
          townCode: '005',
          regionName: '镇一',
        ),
        AdminDivisionDto(
          provinceCode: 'LN',
          cityCode: '002',
          townCode: '005',
          regionName: '镇二',
        ),
      ]);
      expect(await store.divisionCount(), 5);
      expect(
        await store.regionName(
          provinceCode: 'LN',
          cityCode: '001',
          townCode: '005',
        ),
        '镇一',
      );
      expect(
        await store.regionName(
          provinceCode: 'LN',
          cityCode: '002',
          townCode: '005',
        ),
        '镇二',
      );
      expect(
        await store.regionName(provinceCode: 'LNA', cityCode: '001'),
        '市二',
      );
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '999'),
        '999',
      );
      expect((await store.divisionsOfProvince('LN')), hasLength(4));
      expect((await store.cities('LN')).map((e) => e.regionName), ['市一']);
    });

    test('自然索引覆盖保持原主键，准确删除不会影响别省同号行', () async {
      final store = IsarAdminDivisionStore(isar: await UserIsar.instance.db());
      await store.upsertDivisions(const [
        AdminDivisionDto(provinceCode: 'LN', cityCode: '001', regionName: '旧名'),
        AdminDivisionDto(
          provinceCode: 'LNA',
          cityCode: '001',
          regionName: '保留',
        ),
      ]);
      final before = (await store.cities('LN')).single;
      await store.upsertDivisions(const [
        AdminDivisionDto(provinceCode: 'LN', cityCode: '001', regionName: '新名'),
      ]);
      final after = (await store.cities('LN')).single;
      expect(after.rowId, before.rowId);
      expect(after.regionName, '新名');
      expect(await store.divisionCount(), 2);
      await store.deleteRows([after.rowId]);
      expect(await store.cities('LN'), isEmpty);
      expect((await store.cities('LNA')).single.regionName, '保留');
    });
  });

  group('FakeAdminDivisionStore.divisionName', () {
    test('命中返回名字;未命中回退 code 本身(绝不空)', () async {
      final store = FakeAdminDivisionStore();
      store.seed(
        const AdminDivisionDto(
          provinceCode: 'LN',
          cityCode: '001',
          regionName: '广州市',
        ),
      );
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '广州市',
      );
      // 未命中:回退 code。 / Failed: back to code.
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '999'),
        '999',
      );
    });
  });

  group('formatAreaPath', () {
    final store = FakeAdminDivisionStore()
      ..seed(
        const AdminDivisionDto(
          provinceCode: 'LN',
          cityCode: '001',
          regionName: '广州市',
        ),
      )
      ..seed(
        const AdminDivisionDto(
          provinceCode: 'LN',
          cityCode: '001',
          townCode: '005',
          regionName: '越秀镇',
        ),
      );

    test('有 town:省名·市名·镇名', () async {
      final path = await formatAreaPath(
        store,
        provinceName: '岭南省',
        provinceCode: 'LN',
        cityCode: '001',
        townCode: '005',
      );
      expect(path, '岭南省 · 广州市 · 越秀镇');
    });

    test('空 town:只到市,不拼空段不显 null', () async {
      final path = await formatAreaPath(
        store,
        provinceName: '岭南省',
        provinceCode: 'LN',
        cityCode: '001',
      );
      expect(path, '岭南省 · 广州市');
    });

    test('字典缺失:市名回退 code 本身', () async {
      final path = await formatAreaPath(
        store,
        provinceName: '岭南省',
        provinceCode: 'LN',
        cityCode: '777',
      );
      expect(path, '岭南省 · 777');
    });
  });

  group('AdminDivisionBundleLoader.ensureSynced (版本驱动增量 reconcile)', () {
    // 当前 manifest:provinces:[{code,ver}]。 / Current manifest:provinces:[{code,ver}].
    Map<String, String> bundleFiles({
      required String version,
      required Map<String, String> provinceVers, // 代码到版本的映射 / code -> ver
      required List<Map<String, dynamic>>
      provinces, // 由code和name组成的记录列表 / [{code,name}]
      required Map<String, List<Map<String, dynamic>>>
      cities, // 省代码到记录列表的映射 / pcode -> rows
      required Map<String, List<Map<String, dynamic>>>
      towns, // 省代码到记录列表的映射 / pcode -> rows
    }) {
      final files = <String, String>{
        'packages/citizen_assets/divisions/manifest.json': jsonEncode({
          'version': version,
          'province_count': provinces.length,
          'city_count': cities.values.fold<int>(
            0,
            (n, rows) => n + rows.length,
          ),
          'town_count': towns.values.fold<int>(0, (n, rows) => n + rows.length),
          'provinces': provinceVers.entries
              .map((e) => {'code': e.key, 'ver': e.value})
              .toList(),
        }),
        'packages/citizen_assets/divisions/provinces.json': jsonEncode(
          provinces,
        ),
      };
      for (final pcode in provinceVers.keys) {
        files['packages/citizen_assets/divisions/cities/$pcode.json'] = '[]';
        files['packages/citizen_assets/divisions/towns/$pcode.json'] = '[]';
      }
      cities.forEach((pcode, rows) {
        files['packages/citizen_assets/divisions/cities/$pcode.json'] =
            jsonEncode(rows);
      });
      towns.forEach((pcode, rows) {
        files['packages/citizen_assets/divisions/towns/$pcode.json'] =
            jsonEncode(rows);
      });
      return files;
    }

    for (final missing in ['cities', 'towns']) {
      test('行政区$missing分片缺失保留现存省市镇与游标，同版本恢复后可重试', () async {
        final store = FakeAdminDivisionStore()
          ..seed(const AdminDivisionDto(provinceCode: 'LN', regionName: '岭南省'))
          ..seed(
            const AdminDivisionDto(
              provinceCode: 'LN',
              cityCode: '001',
              regionName: '旧市',
            ),
          )
          ..seed(
            const AdminDivisionDto(
              provinceCode: 'LN',
              cityCode: '001',
              townCode: '001',
              regionName: '旧镇',
            ),
          );
        final kv = FakeDataVersionKv()
          ..globalVersion = 'old'
          ..provinceVersions = {'LN': 'old'};
        final files = bundleFiles(
          version: 'next',
          provinceVers: {'LN': 'next'},
          provinces: [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: {
            'LN': [
              {'code': '001', 'name': '新市'},
            ],
          },
          towns: {
            'LN': [
              {'city_code': '001', 'code': '001', 'name': '新镇'},
            ],
          },
        );
        final path = 'packages/citizen_assets/divisions/$missing/LN.json';
        final contents = files.remove(path)!;
        final loader = AdminDivisionBundleLoader(
          store: store,
          bundle: _DirectoryStoreBundle(files),
          versionKv: kv,
        );
        await expectLater(loader.ensureSynced(), throwsFormatException);
        expect(await store.divisionCount(), 3);
        expect(
          await store.regionName(provinceCode: 'LN', cityCode: '001'),
          '旧市',
        );
        expect(store.upsertCalls, 0);
        expect(store.deleteCalls, 0);
        expect(kv.provinceVersions, {'LN': 'old'});
        expect(kv.globalVersion, 'old');
        files[path] = contents;
        expect(await loader.ensureSynced(), isTrue);
        expect(kv.globalVersion, 'next');
        expect(
          await store.regionName(
            provinceCode: 'LN',
            cityCode: '001',
            townCode: '001',
          ),
          '新镇',
        );
      });
    }
    test('旧版误推进行政区游标后以清单计数修复同版本缺失行', () async {
      final store = FakeAdminDivisionStore()
        ..seed(const AdminDivisionDto(provinceCode: 'LN', regionName: '岭南省'));
      final kv = FakeDataVersionKv()
        ..globalVersion = 'same'
        ..provinceVersions = {'LN': 'same'};
      final files = bundleFiles(
        version: 'same',
        provinceVers: {'LN': 'same'},
        provinces: [
          {'code': 'LN', 'name': '岭南省'},
        ],
        cities: {
          'LN': [
            {'code': '001', 'name': '恢复市'},
          ],
        },
        towns: {},
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: _DirectoryStoreBundle(files),
        versionKv: kv,
      );
      expect(await loader.ensureSynced(), isTrue);
      expect(await store.divisionCount(), 2);
      expect(await loader.ensureSynced(), isFalse);
    });

    test('首装(库空,无 stored 版本)→ 全量灌入', () async {
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'before',
          provinceVers: const {'LN': 'pln1'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: const {
            'LN': [
              {'code': '001', 'name': '广州市'},
            ],
          },
          towns: const {
            'LN': [
              {'city_code': '001', 'code': '005', 'name': '越秀镇'},
            ],
          },
        ),
      );
      final store = FakeAdminDivisionStore();
      final kv = FakeDataVersionKv();
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      final changed = await loader.ensureSynced();

      expect(changed, isTrue);
      expect(
        await store.divisionCount(),
        3,
      ); // 省1+市1+镇1 / Province 1 + city 1 + town 1
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '广州市',
      );
      expect(kv.globalVersion, 'before');
      expect(kv.provinceVersions, {'LN': 'pln1'});
    });

    test('全局 version 相等但省级 ver 变化 → 仍按省 reconcile', () async {
      final store = FakeAdminDivisionStore()
        ..seed(const AdminDivisionDto(provinceCode: 'LN', regionName: '岭南省'))
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '旧广州市',
          ),
        );
      final kv = FakeDataVersionKv()
        ..globalVersion = 'before'
        ..provinceVersions = {'LN': 'pln1'};
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'before',
          provinceVers: const {'LN': 'pln2'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: const {
            'LN': [
              {'code': '001', 'name': '广州市'},
            ],
          },
          towns: const {},
        ),
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      final changed = await loader.ensureSynced();

      expect(changed, isTrue);
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '广州市',
      );
      expect(kv.globalVersion, 'before');
      expect(kv.provinceVersions, {'LN': 'pln2'});
    });

    test('没变的省:ver 相同 → 该省不 reconcile(不 upsert/不 delete)', () async {
      // 本地已有 LN(ver=pln1)+ GZ(ver=pgz1);manifest 全局 version 变(before→after), / Locally has LN(ver=pln1)+ GZ(ver=pgz1); manifest global version change (before→after),
      // 但只有 GZ 的 ver 变了(pgz1→pgz2)。期望:LN 不动,只 reconcile GZ。 / But only the ver of GZ has changed (pgz1→pgz2). Expectation: LN does not move, only reconcile GZ.
      final store = FakeAdminDivisionStore()
        ..seed(const AdminDivisionDto(provinceCode: 'LN', regionName: '岭南省'))
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '广州市',
          ),
        )
        ..seed(const AdminDivisionDto(provinceCode: 'GZ', regionName: '广西省'))
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'GZ',
            cityCode: '001',
            regionName: '南宁市',
          ),
        );
      final kv = FakeDataVersionKv()
        ..globalVersion = 'before'
        ..provinceVersions = {'LN': 'pln1', 'GZ': 'pgz1'};
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'after',
          provinceVers: const {'LN': 'pln1', 'GZ': 'pgz2'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
            {'code': 'GZ', 'name': '广西省'},
          ],
          cities: const {
            'LN': [
              {'code': '001', 'name': '广州市'},
            ],
            'GZ': [
              {'code': '001', 'name': '南宁市改名'},
            ],
          },
          towns: const {},
        ),
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      final changed = await loader.ensureSynced();

      expect(changed, isTrue);
      // GZ reconcile 了:南宁市 → 南宁市改名。 / GZ reconciled: Nanning City → Nanning City changed its name.
      expect(
        await store.regionName(provinceCode: 'GZ', cityCode: '001'),
        '南宁市改名',
      );
      // LN 没动:广州市仍在,key 未被删。 / LN has not moved: Guangzhou is still there, and the key has not been deleted.
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '广州市',
      );
      expect(kv.globalVersion, 'after');
      expect(kv.provinceVersions, {'LN': 'pln1', 'GZ': 'pgz2'});
    });

    test('reconcile 改名:code 不变 name 变 → 同条更新,同省其他条不变', () async {
      final store = FakeAdminDivisionStore()
        ..seed(const AdminDivisionDto(provinceCode: 'LN', regionName: '岭南省'))
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '旧广州市',
          ),
        )
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '002',
            regionName: '深圳市',
          ),
        );
      final kv = FakeDataVersionKv()
        ..globalVersion = 'before'
        ..provinceVersions = {'LN': 'pln1'};
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'after',
          provinceVers: const {'LN': 'pln2'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: const {
            'LN': [
              {'code': '001', 'name': '广州市'}, // 改名 / Rename
              {'code': '002', 'name': '深圳市'}, // 不变 / Be unchanged
            ],
          },
          towns: const {},
        ),
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      await loader.ensureSynced();

      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '广州市',
      ); // 更新 / Renew
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '002'),
        '深圳市',
      ); // 不变 / Be unchanged
      expect(store.lastUpsertCodes, [
        ('LN', '001', ''),
      ]); // 只写改名这一条 / Only write the name change.
      // 两市都还在 + 省级记录(reconcile 从 provinces.json 一并写),无残留多余条。 / Both cities are still there + provincial records (reconcile from provinces.json written together), no residual redundants.
      final keys = (await store.divisionsOfProvince(
        'LN',
      )).map((e) => (e.provinceCode, e.cityCode, e.townCode));
      expect(keys.toSet(), {
        ('LN', '', ''),
        ('LN', '001', ''),
        ('LN', '002', ''),
      });
    });

    test('reconcile 删除:包里少一个 code → 该 自然代码对应的行被删', () async {
      final store = FakeAdminDivisionStore()
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '广州市',
          ),
        )
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '002',
            regionName: '将被删的市',
          ),
        );
      final kv = FakeDataVersionKv()
        ..globalVersion = 'before'
        ..provinceVersions = {'LN': 'pln1'};
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'after',
          provinceVers: const {'LN': 'pln2'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: const {
            'LN': [
              {
                'code': '001',
                'name': '广州市',
              }, // 只剩这一个 / This is the only one left.
            ],
          },
          towns: const {},
        ),
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      await loader.ensureSynced();

      final keys = (await store.divisionsOfProvince(
        'LN',
      )).map((e) => (e.provinceCode, e.cityCode, e.townCode));
      // 002 被删;省级记录由 reconcile 从 provinces.json 写入。 / 002 Deleted; provincial records are written by reconcile from provinces.json.
      expect(keys.toSet(), {('LN', '', ''), ('LN', '001', '')});
    });

    test('reconcile 新增:包里多一个 → 插入', () async {
      final store = FakeAdminDivisionStore()
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '广州市',
          ),
        );
      final kv = FakeDataVersionKv()
        ..globalVersion = 'before'
        ..provinceVersions = {'LN': 'pln1'};
      final bundle = _DirectoryStoreBundle(
        bundleFiles(
          version: 'after',
          provinceVers: const {'LN': 'pln2'},
          provinces: const [
            {'code': 'LN', 'name': '岭南省'},
          ],
          cities: const {
            'LN': [
              {'code': '001', 'name': '广州市'},
              {'code': '003', 'name': '新增市'}, // 新增 / Add
            ],
          },
          towns: const {},
        ),
      );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: kv,
      );

      await loader.ensureSynced();

      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '003'),
        '新增市',
      );
      final keys = (await store.divisionsOfProvince(
        'LN',
      )).map((e) => (e.provinceCode, e.cityCode, e.townCode));
      // 省级记录由 reconcile 从 provinces.json 写入。 / Provincial records are written by reconcile from provinces.json.
      expect(keys.toSet(), {
        ('LN', '', ''),
        ('LN', '001', ''),
        ('LN', '003', ''),
      });
    });

    test('manifest 缺省级版本表 → 不写库、不删除本地数据', () async {
      final bundle = _DirectoryStoreBundle({
        'packages/citizen_assets/divisions/manifest.json': jsonEncode({
          'version': 'invalid',
        }),
        'packages/citizen_assets/divisions/provinces.json': jsonEncode(const [
          {'code': 'LN', 'name': '岭南省'},
        ]),
        'packages/citizen_assets/divisions/cities/LN.json': jsonEncode(const [
          {'code': '001', 'name': '广州市'},
        ]),
      });
      final store = FakeAdminDivisionStore()
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '001',
            regionName: '旧广州市',
          ),
        )
        ..seed(
          const AdminDivisionDto(
            provinceCode: 'LN',
            cityCode: '002',
            regionName: '旧残留市',
          ),
        );
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: bundle,
        versionKv: FakeDataVersionKv(),
      );
      final upsertBefore = store.upsertCalls;
      final deleteBefore = store.deleteCalls;

      await expectLater(loader.ensureSynced(), throwsFormatException);

      expect(store.upsertCalls, upsertBefore);
      expect(store.deleteCalls, deleteBefore);
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '001'),
        '旧广州市',
      );
      expect(
        await store.regionName(provinceCode: 'LN', cityCode: '002'),
        '旧残留市',
      );
    });

    test('无数据包 → loadFromBundle 返回 false 不崩', () async {
      final store = FakeAdminDivisionStore();
      final loader = AdminDivisionBundleLoader(
        store: store,
        bundle: _DirectoryStoreBundle(const {}),
        versionKv: FakeDataVersionKv(),
      );
      expect(await loader.loadFromBundle(), isFalse);
    });
  });

  group('listCities 按 cityCode 去重', () {
    test('同省多机构同市 code 只出一条;LN 三市 001 是不同省内 code', () async {
      final store = FakePublicInstitutionStore();
      await store.upsertInstitutions([
        seedDto('A', provinceCode: 'LN', cityCode: '001'),
        seedDto(
          'B',
          provinceCode: 'LN',
          cityCode: '001',
        ), // 同市 code / The same city code
        seedDto('C', provinceCode: 'LN', cityCode: '002'),
      ]);
      final cities = await store.listCities('LN');
      expect(cities.toSet(), {
        '001',
        '002',
      }); // 去重后两个市 code / Go to the back two cities code
    });
  });
}
