// 加载、缓存和查询公权行政区与公共机构目录。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_citizen/institution.dart'
    show
        InstitutionAssignmentsPage,
        InstitutionDetailPage,
        InstitutionIdentity,
        InstitutionPersonView,
        InstitutionRepository,
        InstitutionRole,
        InstitutionRoster,
        kPrcs;
import 'package:citizen_citizen/page.dart' show GovernanceNavigation;
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart'
    as app_store
    show Catalog, Entity, Province, Region, Version;
import 'package:citizen_storage/user.dart' as user_store show Follow;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart' show CitizenBlockRef, CitizenNetwork;
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:isar_community/isar.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 解析行政区自然代码和名称，保留镇代码的完整父级。 / Parse the natural code and name of the administrative district, and keep the complete parent level of the town code.

/// 行政区只保存省、市、镇自然代码与名称，不持久化派生层级和拼接键。 / Administrative regions only save the natural codes and names of provinces, cities and towns, and do not persist in derived hierarchy and splicing keys.
/// 资源包原始code/name结构由各工厂解析，镇代码必须保留完整父级。 / The original code/name structure of the resource package is parsed by each factory, and the town code must retain the complete parent.
class AdminDivisionDto {
  const AdminDivisionDto({
    required this.provinceCode,
    required this.regionName,
    this.cityCode = '',
    this.townCode = '',
  });

  final String provinceCode;
  final String cityCode;
  final String townCode;
  final String regionName;

  static AdminDivisionDto province(Map<String, dynamic> json) =>
      AdminDivisionDto(
        provinceCode: json['code'] as String? ?? '',
        regionName: json['name'] as String? ?? '',
      );

  static AdminDivisionDto city(
    String provinceCode,
    Map<String, dynamic> json,
  ) => AdminDivisionDto(
    provinceCode: provinceCode,
    cityCode: json['code'] as String? ?? '',
    regionName: json['name'] as String? ?? '',
  );

  static AdminDivisionDto town(
    String provinceCode,
    Map<String, dynamic> json,
  ) => AdminDivisionDto(
    provinceCode: provinceCode,
    cityCode: json['city_code'] as String? ?? '',
    townCode: json['code'] as String? ?? '',
    regionName: json['name'] as String? ?? '',
  );

  app_store.Region toEntity() => app_store.Region()
    ..provinceCode = provinceCode
    ..cityCode = cityCode
    ..townCode = townCode
    ..regionName = regionName;
}

// 解析发布期最终链目录中的机构、自然行政代码及代表人资料。 / Analyze the information of institutions, natural administrative codes and representatives in the final chain catalog during the release period.

// 公权机构 finalized 链快照 DTO。 / Public authority finalized chain snapshot DTO.

/// 公权机构目录行；只解析发布期从 finalized 链状态生成的数据包。 / Directory line of public authority institutions; only parse the data packets generated from the finalized chain state during the release period.
class PublicInstitutionDto {
  const PublicInstitutionDto({
    required this.cidNumber,
    required this.cidState,
    required this.provinceCode,
    required this.cityCode,
    required this.orgCode,
    required this.accountCount,
    required this.fullName,
    required this.shortName,
    required this.fullNameZh,
    required this.shortNameZh,
    required this.fullNameEn,
    required this.shortNameEn,
    this.townCode = '',
    this.parentCid,
    this.isLegal,
    this.familyName,
    this.givenName,
    this.legalCid,
    this.legalAccount,
    this.accountNames = const [],
  });

  final String cidNumber;
  final String fullName;
  final String shortName;
  final String fullNameZh;
  final String shortNameZh;
  final String fullNameEn;
  final String shortNameEn;
  final String cidState;

  /// 所属省 code(行政区唯一真源键;名字由字典 join,见 行政区目录)。 / Province code (the only true source key of the administrative region; the name is joined by the dictionary, see the administrative region directory).
  final String provinceCode;

  /// 所属市 code(名字走字典 join)。 / City code (name go to the dictionary join).
  final String cityCode;

  /// 所属镇 code(空串=只定位到市级)。 / Town code (empty string = only located at the municipal level).
  final String townCode;
  final String orgCode;
  final String? parentCid;
  final bool? isLegal;

  /// 法定代表人的姓、名；当前链快照没有任免信息时为 null。 / The surname and first name of the legal representative; null when there is no appointment and dismissal information in the current chain snapshot.
  final String? familyName;
  final String? givenName;
  final String? legalCid;
  final String? legalAccount;
  final int accountCount;
  final List<String> accountNames;

  static PublicInstitutionDto fromJson(Map<String, dynamic> json) {
    final legalRepresentative =
        json['legal_representative'] as Map<String, dynamic>?;
    return PublicInstitutionDto(
      cidNumber: json['cid_number'] as String,
      fullName: _name(json, 'full_name'),
      shortName: _name(json, 'short_name'),
      fullNameZh: _name(json, 'full_name_zh'),
      shortNameZh: _name(json, 'short_name_zh'),
      fullNameEn: _name(json, 'full_name_en'),
      shortNameEn: _name(json, 'short_name_en'),
      cidState: json['status'] as String? ?? 'ACTIVE',
      // 行政区只吃 code(province_code/city_code/town_code);无名字 fallback / Administrative regions only eat code(province_code/city_code/town_code); no name fallback
      // (行政区目录 死规则:名字唯一来自字典,不留旧方案)。 / (Administrative District Directory Dead Rule: The name only comes from the dictionary, and the old plan is not left).
      provinceCode: json['province_code'] as String? ?? '',
      cityCode: json['city_code'] as String? ?? '',
      townCode: json['town_code'] as String? ?? '',
      orgCode: json['institution_code'] as String? ?? '',
      parentCid: json['parent_cid_number'] as String?,
      isLegal: json['has_legal_personality'] as bool?,
      familyName: legalRepresentative?['family_name'] as String?,
      givenName: legalRepresentative?['given_name'] as String?,
      legalCid: legalRepresentative?['cid_number'] as String?,
      legalAccount: legalRepresentative?['account'] as String?,
      accountCount: (json['account_count'] as num?)?.toInt() ?? 0,
      accountNames: (json['custom_account_names'] as List<dynamic>? ?? const [])
          .map((e) => e as String)
          .toList(growable: false),
    );
  }

  static String _name(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value is! String ||
        value.isEmpty ||
        value.trim() != value ||
        utf8.encode(value).length > 128 ||
        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(value)) {
      throw FormatException('机构名称六字段无效：$key');
    }
    return value;
  }

  /// 目录只保存实际展示事实；省级版本由province集合拥有。 / The catalog only saves the actual display facts; the provincial version is owned by the provincial collection.
  app_store.Entity toEntity() {
    return app_store.Entity()
      ..cidNumber = cidNumber
      ..fullName = fullName
      ..shortName = shortName
      ..fullNameZh = fullNameZh
      ..shortNameZh = shortNameZh
      ..fullNameEn = fullNameEn
      ..shortNameEn = shortNameEn
      ..cidState = cidState
      ..provinceCode = provinceCode
      ..cityCode = cityCode
      ..townCode = townCode
      ..orgCode = orgCode
      ..parentCid = parentCid
      ..isLegal = isLegal
      ..familyName = familyName
      ..givenName = givenName
      ..legalCid = legalCid
      ..legalAccount = legalAccount
      ..accountCount = accountCount
      ..accountNames = accountNames;
  }
}

// 从固定治理目录取得43省导航及代码和名称映射。 / Obtain navigation, code and name mapping of 43 provinces from the fixed governance directory.

const String _kCouncilSuffix = '公民储备委员会';

/// 省导航条目:code(查询/落库键)+ 全名(含"省")+ 展示名(去"省")。 / A province navigation entry contains its code (query/persistence key), full name including the province suffix, and display name without that suffix.
class PublicProvinceItem {
  const PublicProvinceItem({
    required this.code,
    required this.provinceFullName,
    required this.provinceDisplayName,
  });

  /// 省 code(= 省储委会 cid_number 前 2 字符),与字典 provinces.json code 对齐。 / Province code (= the first 2 characters of cid_number of the provincial storage committee), aligned with the dictionary provinces.json code.
  final String code;

  /// 规范全名(含"省"),与 china.sqlite 省名逐字对齐。 / Standardize the full name (including "provincial") and align it word by word with the province name of china.sqlite.
  final String provinceFullName;

  /// 展示名:去掉末尾"省"字。 / Display name: Remove the word "provincy" at the end.
  final String provinceDisplayName;
}

String _provinceFullNameOf(String councilName) =>
    councilName.endsWith(_kCouncilSuffix)
    ? councilName.substring(0, councilName.length - _kCouncilSuffix.length)
    : councilName;

String _codeOf(String cidNumber) {
  // 省储委会 cid_number 形如 `ZS001-GCB0R-...`,前 2 字符为省 code。 / Provincial Reserve Committee cid_number in the form of `ZS001-GCB0R-... `, the first 2 characters are the province code.
  return cidNumber.length >= 2 ? cidNumber.substring(0, 2) : cidNumber;
}

String _displayOf(String provinceFullName) => provinceFullName.endsWith('省')
    ? provinceFullName.substring(0, provinceFullName.length - 1)
    : provinceFullName;

/// 公权机构左栏的 43 个省份导航条目(code + 全名 + 展示名,来自链上省储委会常量)。 / 43 provincial navigation entries in the left column of the public authority (code + full name + display name, from the constant of the provincial reserve committee on the chain).
List<PublicProvinceItem> publicProvinceItems() {
  return kPrcs
      .map((c) {
        final provinceFullName = _provinceFullNameOf(c.fullName);
        return PublicProvinceItem(
          code: _codeOf(c.cidNumber),
          provinceFullName: provinceFullName,
          provinceDisplayName: _displayOf(provinceFullName),
        );
      })
      .toList(growable: false);
}

/// 公权机构左栏的 43 个省份规范**全名**(含"省")。 / The 43 provinces in the left column of the public authority are standardized **full name** (including "provinces").
List<String> publicProvinceNames() => publicProvinceItems()
    .map((p) => p.provinceFullName)
    .toList(growable: false);

/// 链上省名集合(去"省"前的全名);单测用作「链上==字典」守卫断言。 / On-chain provincial name collection (full name before "provincial"); single test is used as "on-chain == dictionary" to guard assertions.
Set<String> publicProvinceNamesSet() =>
    publicProvinceItems().map((p) => p.provinceFullName).toSet();

/// 省 code → 全名(含"省");未知 code 回退 code 本身(绝不崩)。 / Province code → full name (including "provincial"); unknown code back to code itself (never collapse).
String provinceFullNameByCode(String code) {
  for (final p in publicProvinceItems()) {
    if (p.code == code) return p.provinceFullName;
  }
  return code;
}

/// 省 code → 展示名(去"省");未知 code 回退 code 本身。 / Province code → display name (go to "provincial"); unknown code go back to code itself.
String provinceDisplayNameByCode(String code) {
  for (final p in publicProvinceItems()) {
    if (p.code == code) return p.provinceDisplayName;
  }
  return code;
}

/// 省份**展示名**:去掉末尾"省"字。 / Province ** Display name **: Remove the word "province" at the end.
///
/// 展示一律不带"省"(中枢/岭南/广东);但匹配/查询仍用 code。 / There is no "provincial" in the display (hub/Lingnan/Guangdong); but code is still used for matching/query.
/// 名字与 code 职责分离,不可混用。 / The name is separated from the responsibility of the code and cannot be mixed.
String provinceDisplayName(String fullProvince) => fullProvince.endsWith('省')
    ? fullProvince.substring(0, fullProvince.length - 1)
    : fullProvince;

// 从省市镇自然代码查字典并组合显示路径，缺失时保留代码。 / Check the dictionary from the provincial and municipal natural code and combine the display path, and keep the code when it is missing.

/// 把 (province_code, city_code, town_code) 拼成「省名·市名·镇名」显示路径。 / Spell (province_code, city_code, town_code) into "province name, city name, town name" to display the path.
///
/// 规则(行政区目录): / Rules (Administrative District Catalog):
/// - 有 town:显「省名·市名·镇名」。 / - There is town: show "provincial name, city name, town name".
/// - 空 town:只显「省名·市名」,**不拼空段、不显 null**。 / - Empty town: only show "provincial name · city name", ** do not spell empty paragraph, do not show null**.
/// - 字典缺失:回退显 code 本身(绝不崩、绝不空)。 / - Missing dictionary: go back to show the code itself (nevent collapse, never empty).
///
/// [provinceName] 省名由调用方传入(链上常量源,认可的省名源);市/镇名查 [store]。 / [provinceName] The province name is passed in by the caller (on-chain constant source, recognized province name source); city/town name check [store].
/// 用 ` · ` 连接,与现有 UI 统一。 / Connect with ` · ` to unify with the existing UI.
Future<String> formatAreaPath(
  AdminDivisionStore store, {
  required String provinceName,
  required String provinceCode,
  required String cityCode,
  String townCode = '',
}) async {
  final segments = <String>[];
  if (provinceName.isNotEmpty) segments.add(provinceName);

  if (cityCode.isNotEmpty) {
    segments.add(
      await store.regionName(provinceCode: provinceCode, cityCode: cityCode),
    );
  }

  // 空 town 只显到市,不拼空段。 / The empty town only shows the city, and does not share the empty section.
  if (townCode.isNotEmpty) {
    segments.add(
      await store.regionName(
        provinceCode: provinceCode,
        cityCode: cityCode,
        townCode: townCode,
      ),
    );
  }

  return segments.join(' · ');
}

// 按版本和省级分片增量导入随包行政区字典。 / Import the dictionary of the packaged administrative region according to the version and provincial fragment increments.

class AdminDivisionBundleLoader {
  AdminDivisionBundleLoader({
    required this.store,
    AssetBundle? bundle,
    DataVersionKv? versionKv,
  }) : bundle = bundle ?? rootBundle,
       versionKv = versionKv ?? DataVersionKv(dataKind: 'admin_division');

  final AdminDivisionStore store;
  final AssetBundle bundle;

  /// 版本游标存储(与 schemaVersion 解耦,独立管数据新鲜度)。 / Version cursor storage (decoupled from schemaVersion, independent control of data freshness).
  final DataVersionKv versionKv;

  static const String _dir = 'packages/citizen_assets/divisions';
  static const String _manifestPath = '$_dir/manifest.json';
  static const String _provincesPath = '$_dir/provinces.json';

  /// 版本驱动增量 reconcile:包版本变了就增量刷新,变的换、删的清、没变的不动。 / Version-driven incremental reconcile: when the package version changes, the increment is refreshed, the changed one is changed, the deleted one is clear, and the unchanged one is still.
  ///
  /// 每次核对清单总数量；不完整时重新对账，完整时只处理版本变化或缺游标的省。 / Check the total number of the list each time; if it is incomplete, it will be re-reconciliated. When it is complete, it will only deal with version changes or missing cursors.
  /// 没变的省连分片都不读。全局 version 只作最终完成标记,不能短路省级检查。 / The province that hasn't changed doesn't even read the fragments. The global version is only used as a final completion mark, and cannot be short-circuited for provincial inspection.
  /// manifest 缺省级版本表时视为无效数据包,直接拒绝写库。 / When the manifest is missing from the provincial version table, it is regarded as an invalid packet and directly refuses to write the library.
  /// 返回是否发生了写入。 / Return whether a write has occurred.
  Future<bool> ensureSynced() => _sync();

  /// 强制按清单对账；没有提供数据包时保留本地数据。 / Compulsory reconciliation according to the list; keep the local data when the packet is not provided.
  Future<bool> loadFromBundle() => _sync(force: true);

  Future<bool> _sync({bool force = false}) async {
    final manifest = await _readManifest();
    if (manifest == null) return false;
    final versions = _parseProvinceVersions(manifest['provinces']);
    if (versions.isEmpty) throw const FormatException('行政区清单缺少省级版本表');
    final expected =
        _count(manifest, 'province_count') +
        _count(manifest, 'city_count') +
        _count(manifest, 'town_count');
    if (_count(manifest, 'province_count') != versions.length) {
      throw const FormatException('行政区省份数量与清单不一致');
    }
    final raw = await _required(_provincesPath);
    final provinces = (jsonDecode(raw) as List)
        .map((e) => AdminDivisionDto.province(e as Map<String, dynamic>))
        .toList();
    final byCode = {for (final p in provinces) p.provinceCode: p};
    if (byCode.length != provinces.length ||
        !versions.keys.every(byCode.containsKey)) {
      throw const FormatException('行政区省级记录不完整');
    }
    final complete = await store.divisionCount() == expected;
    final stored = await versionKv.readProvinceVersions();
    final next = Map<String, String>.of(stored);
    var changed = false;
    for (final entry in versions.entries) {
      if (!force && complete && stored[entry.key] == entry.value) continue;
      final updated = await _reconcileProvince(byCode[entry.key]!);
      changed = changed || updated;
      next[entry.key] = entry.value;
      await versionKv.writeProvinceVersions(next);
    }
    if (await store.divisionCount() != expected) {
      throw const FormatException('行政区数量与清单不一致');
    }
    final version = manifest['version'] as String?;
    if (version != null) await versionKv.writeGlobalVersion(version);
    return changed;
  }

  static int _count(Map<String, dynamic> manifest, String key) {
    final n = manifest[key];
    if (n is! int || n < 0) throw const FormatException('行政区清单计数不合法');
    return n;
  }

  /// reconcile 单省:读该省分片 → 只 upsert 变化行 → 删包里已没有的废键。 / Reconcile single province: read the division of the province → only upsert the change line → delete the useless keys that are no longer in the package.
  Future<bool> _reconcileProvince(AdminDivisionDto province) async {
    final provinceCode = province.provinceCode;
    // 所有必需分片都读取并解析后，才允许对该省做增量写入或删除。 / After all the necessary fragments are read and parsed, incremental writing or deletion of the province is allowed.
    final shard = await _loadProvinceShards(provinceCode);
    final newDtos = [province, ...shard.cities, ...shard.towns];
    final newCodes = {
      for (final d in newDtos) (d.provinceCode, d.cityCode, d.townCode),
    };
    if (newCodes.length != newDtos.length) {
      throw const FormatException('行政区分片自然键重复');
    }
    final oldRows = await store.divisionsOfProvince(provinceCode);
    final oldByCode = {
      for (final e in oldRows) (e.provinceCode, e.cityCode, e.townCode): e,
    };
    final changedDtos = newDtos
        .where(
          (d) =>
              oldByCode[(d.provinceCode, d.cityCode, d.townCode)]?.regionName !=
              d.regionName,
        )
        .toList(growable: false);
    if (changedDtos.isNotEmpty) await store.upsertDivisions(changedDtos);
    final staleRows = oldRows
        .where(
          (e) => !newCodes.contains((e.provinceCode, e.cityCode, e.townCode)),
        )
        .map((e) => e.rowId)
        .toList(growable: false);
    if (staleRows.isNotEmpty) await store.deleteRows(staleRows);
    return changedDtos.isNotEmpty || staleRows.isNotEmpty;
  }

  Future<_ProvinceShards> _loadProvinceShards(String provinceCode) async {
    final citiesRaw = await _required('$_dir/cities/$provinceCode.json');
    final townsRaw = await _required('$_dir/towns/$provinceCode.json');
    final cities = (jsonDecode(citiesRaw) as List)
        .map(
          (e) => AdminDivisionDto.city(provinceCode, e as Map<String, dynamic>),
        )
        .toList();
    final towns = (jsonDecode(townsRaw) as List)
        .map(
          (e) => AdminDivisionDto.town(provinceCode, e as Map<String, dynamic>),
        )
        .toList();
    return _ProvinceShards(cities: cities, towns: towns);
  }

  Future<String> _required(String path) async {
    final raw = await _tryLoadString(path);
    if (raw == null) throw const FormatException('行政区必需分片不可读取');
    return raw;
  }

  Future<Map<String, dynamic>?> _readManifest() async {
    final manifestRaw = await _tryLoadString(_manifestPath);
    if (manifestRaw == null) return null;
    return jsonDecode(manifestRaw) as Map<String, dynamic>;
  }

  /// 解析当前 manifest `provinces:[{code,ver}]` → `{code: ver}`。 / Parse the current manifest `provinces:[{code,ver}]` → `{code: ver}`.
  static Map<String, String> _parseProvinceVersions(Object? raw) {
    if (raw is! List) throw const FormatException('行政区省级版本表不合法');
    final out = <String, String>{};
    for (final e in raw) {
      if (e is! Map) throw const FormatException('行政区省条目不合法');
      final code = e['code']?.toString();
      final ver = e['ver']?.toString();
      if (code == null ||
          code.isEmpty ||
          ver == null ||
          ver.isEmpty ||
          out.containsKey(code)) {
        throw const FormatException('行政区省级版本不合法');
      }
      out[code] = ver;
    }
    return out;
  }

  Future<String?> _tryLoadString(String path) async {
    try {
      return await bundle.loadString(path);
    } on FlutterError {
      // 缺失或读取失败由调用方区分可选清单与必需分片；必需分片必须拒绝同步。 / Missing or reading failure is distinguished by the caller to distinguish between the optional list and the required fragment; the required fragment must refuse synchronization.
      return null;
    } on Exception {
      return null;
    }
  }
}

/// 某省的市/镇分片解析结果(内部用)。 / Analysis results of city/town fragmentation in a province (for internal use).
class _ProvinceShards {
  const _ProvinceShards({required this.cities, required this.towns});

  final List<AdminDivisionDto> cities;
  final List<AdminDivisionDto> towns;
}

// 按最终链快照版本增量导入机构分片，成功后更新同步游标。 / Import the institutional fragmentation according to the final chain snapshot version increment, and update the synchronization cursor after success.

// 公权机构创世快照包载入 —— 链上快照驱动 reconcile(批量读取与快照 混合模式 ①)。 / Public authority creation snapshot package loading - on-chain snapshot drive reconcile (batch reading and snapshot hybrid mode 1).
//
// 发布期从链上创世状态导出的全量快照打进 assets;客户端把它当本地缓存, / During the release period, the full snapshot exported from the creation state on the chain is entered into assets; the client treats it as a local cache,
// 公权机构唯一真源仍是链上状态。快照根或省级版本变了就增量刷新—— / The only true source of public power institutions is still the on-chain state. If the snapshot root or provincial version changes, it will be refreshed incrementally--
// 变的换、删的清、没变的不动,零旧数据残留(只读派生数据,无用户数据)。 / Change, delete clear, unchanged, zero old data residue (read-only derived data, no user data).
// 数据包结构: / Packet structure:
//   assets/institutions/manifest.json =
//     { chain_id, genesis_hash, snapshot_block_hash, state_root,
//       public_institution_root, provinces:[{province_name,manifest_version,count,shard_hash}] }
//   assets/institutions/<省名>.json    = { province_name, manifest_version, institutions:[...] } / Assets/institutions/<provincial name>.json = { province_name, manifest_version, institutions:[...] }
// provinces[].manifest_version = 该省机构目录版本,内容一变即变。 / Provinces[].manifest_version = The version of the provincial institutional directory, and the content changes as it changes.

class PublicInstitutionBundleLoader {
  PublicInstitutionBundleLoader({
    required this.store,
    AssetBundle? bundle,
    AdminDivisionStore? divisionStore,
    AdminDivisionBundleLoader? divisionLoader,
    DataVersionKv? versionKv,
  }) : bundle = bundle ?? rootBundle,
       divisionLoader =
           divisionLoader ??
           AdminDivisionBundleLoader(
             store: divisionStore ?? IsarAdminDivisionStore(),
             bundle: bundle ?? rootBundle,
           ),
       versionKv = versionKv ?? DataVersionKv(dataKind: 'public_institution');

  final PublicInstitutionStore store;
  final AssetBundle bundle;

  /// 行政区字典载入器(行政区目录):机构名字唯一真源,机构 reconcile 前先同步。 / Administrative region dictionary loader (administrative region catalog): the only true source of the institution name, and the institution is synchronized before reconcile.
  final AdminDivisionBundleLoader divisionLoader;

  /// 版本游标存储(与 schemaVersion 解耦,独立管数据新鲜度)。 / Version cursor storage (decoupled from schemaVersion, independent control of data freshness).
  final DataVersionKv versionKv;

  Future<bool>? _syncing;

  static const String _dir = 'packages/citizen_assets/institutions';
  static const String _manifestPath = '$_dir/manifest.json';

  /// 版本驱动增量 reconcile:包版本变了就增量刷新,变的换、删的清、没变的不动。 / Version-driven incremental reconcile: when the package version changes, the increment is refreshed, the changed one is changed, the deleted one is clear, and the unchanged one is still.
  ///
  /// 先 reconcile 行政区字典(机构 join 字典名),再 reconcile 机构。 / First reconcile the administrative dictionary (institution join dictionary name), and then reconcile the institution.
  /// 省级游标、成功记录及清单数量共同判断完成；全局版本不能短路省级检查。 / The provincial cursor, successful record and list number are jointly judged and completed; the global version cannot be short-circuited for provincial inspection.
  /// 变了的省读取 `<省名>.json` 分片后做行级 diff:只 upsert 变化行、只删 absent cid。 / The changed province reads `<provincial name>.json` and makes a line-level diff after fragmentation: only upsert the changing line and only deletes the absent cid.
  /// manifest 缺省级版本表时视为无效数据包,直接拒绝写库。 / When the manifest is missing from the provincial version table, it is regarded as an invalid packet and directly refuses to write the library.
  /// 返回机构部分是否发生写入。 / Return whether the institutional part has been written.
  Future<bool> ensureSynced() {
    final syncing = _syncing;
    if (syncing != null) return syncing;
    late final Future<bool> task;
    task = _ensureSynced().whenComplete(() {
      if (identical(_syncing, task)) _syncing = null;
    });
    _syncing = task;
    return task;
  }

  Future<bool> _ensureSynced() => _sync();

  /// 强制对账当前数据包；没有提供数据包时不改变本地数据。 / Force reconciliation of current data packets; do not change local data when no data packets are provided.
  Future<bool> loadFromBundle() => _sync(force: true);

  Future<bool> _sync({bool force = false}) async {
    await divisionLoader.ensureSynced();
    final manifest = await _readManifest();
    if (manifest == null) return false;
    final provinces = _parseProvinceVersions(manifest['provinces']);
    if (provinces.isEmpty) {
      throw const FormatException('机构清单缺少省级版本表');
    }
    final globalVersion = _snapshotVersion(manifest);
    final count = await store.institutionCount();
    final expected = provinces.fold<int>(0, (n, p) => n + p.count);
    final complete = count == expected;
    final stored = await versionKv.readProvinceVersions();
    final next = Map<String, String>.of(stored);
    final previousGlobal = await versionKv.readGlobalVersion();
    if (previousGlobal != globalVersion || !complete) {
      await store.setProvinceOrder(
        provinces.map((p) => p.provinceName).toList(),
      );
    }
    var changed = false;
    for (final p in provinces) {
      // 旧实现可能只推进了KV游标；真实省级成功记录与计数也必须一致。 / The old implementation may only promote the KV cursor; the real provincial success record and the count must also be consistent.
      final completed = await store.provinceVersion(p.provinceName);
      if (!force &&
          complete &&
          stored[p.provinceName] == p.manifestVersion &&
          completed == p.manifestVersion) {
        continue;
      }
      final updated = await _reconcileProvince(p);
      changed = changed || updated;
      next[p.provinceName] = p.manifestVersion;
      await versionKv.writeProvinceVersions(next);
    }
    if (await store.institutionCount() != expected) {
      throw const FormatException('机构目录数量与清单不一致');
    }
    await versionKv.writeGlobalVersion(globalVersion);
    return changed;
  }

  /// reconcile 单省:读 `<省名>.json` 分片 → 只 upsert 变化行 → 删包里已没有的废 cid。 / Reconcile single province: read `<savinity name>.json` fragment → only upsert the change line → delete the waste cid that is no longer in the package.
  Future<bool> _reconcileProvince(_ProvinceVer province) async {
    final provinceName = province.provinceName;
    final raw = await _tryLoadString('$_dir/$provinceName.json');
    if (raw == null) throw const FormatException('机构必需分片不可读取');
    final shard = jsonDecode(raw) as Map<String, dynamic>;
    if (shard['province_name'] != provinceName ||
        shard['manifest_version'] != province.manifestVersion ||
        shard['institutions'] is! List) {
      throw const FormatException('机构分片结构或所属清单不一致');
    }
    final items = (shard['institutions'] as List)
        .map((e) => PublicInstitutionDto.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
    if (items.length != province.count ||
        items.map((e) => e.cidNumber).toSet().length != items.length) {
      throw const FormatException('机构分片数量或自然键不合法');
    }
    String? provinceCode;
    for (final p in publicProvinceItems()) {
      if (p.provinceFullName == provinceName) provinceCode = p.code;
    }
    if (provinceCode == null ||
        items.any((e) => e.provinceCode != provinceCode)) {
      throw const FormatException('机构分片行政区不一致');
    }
    var changed = false;
    final oldRows = await store.institutionsOfProvince(provinceCode);
    final oldByCid = {for (final e in oldRows) e.cidNumber: e};
    final changedItems = items
        .where((d) => !_sameInstitution(oldByCid[d.cidNumber], d))
        .toList(growable: false);
    if (changedItems.isNotEmpty) {
      await store.upsertInstitutions(changedItems);
      changed = true;
    }

    final newCids = items.map((d) => d.cidNumber).toSet();
    final oldCids = oldByCid.keys;
    final staleCids = oldCids
        .where((s) => !newCids.contains(s))
        .toList(growable: false);
    if (staleCids.isNotEmpty) {
      await store.deleteByCids(staleCids);
      changed = true;
    }

    await store.setProvinceVersion(provinceName, province.manifestVersion);
    return changed;
  }

  Future<Map<String, dynamic>?> _readManifest() async {
    final manifestRaw = await _tryLoadString(_manifestPath);
    if (manifestRaw == null) return null;
    return jsonDecode(manifestRaw) as Map<String, dynamic>;
  }

  /// 全局快照版本优先由链身份锚点 + 公权机构根哈希组成。 / The global snapshot version is primarily composed of chain identity anchor point + public authority root hash.
  /// 这样 App 可以区分“同名 version 但实际链快照不同”的发布错误。 / In this way, the App can distinguish the release error of "the same version but the actual chain snapshot is different".
  static String _snapshotVersion(Map<String, dynamic> manifest) {
    final genesisHash = manifest['genesis_hash']?.toString() ?? '';
    final snapshotBlockHash = manifest['snapshot_block_hash']?.toString() ?? '';
    final publicInstitutionRoot =
        manifest['public_institution_root']?.toString() ?? '';
    if (genesisHash.isNotEmpty &&
        snapshotBlockHash.isNotEmpty &&
        publicInstitutionRoot.isNotEmpty) {
      return '$genesisHash:$snapshotBlockHash:$publicInstitutionRoot:${manifest['version']}';
    }
    return manifest['version'] as String? ?? '0';
  }

  /// 解析当前 manifest `provinces:[{province_name,manifest_version}]` → 有序列表。 / Parse the current manifest `provinces:[{province_name,manifest_version}]` → ordered list.
  static List<_ProvinceVer> _parseProvinceVersions(Object? raw) {
    if (raw is! List) throw const FormatException('机构清单省级版本表不合法');
    final out = <_ProvinceVer>[];
    for (final e in raw) {
      if (e is! Map) throw const FormatException('机构清单省条目不合法');
      final provinceName = e['province_name']?.toString();
      final manifestVersion = e['manifest_version']?.toString();
      final count = e['count'];
      if (count is! int || count < 0) throw const FormatException('机构清单计数不合法');
      if (provinceName == null ||
          provinceName.isEmpty ||
          manifestVersion == null ||
          manifestVersion.isEmpty ||
          out.any((p) => p.provinceName == provinceName)) {
        throw const FormatException('机构清单省级版本不合法');
      }
      {
        out.add(
          _ProvinceVer(
            provinceName: provinceName,
            manifestVersion: manifestVersion,
            count: count,
          ),
        );
      }
    }
    return out;
  }

  Future<String?> _tryLoadString(String path) async {
    try {
      return await bundle.loadString(path);
    } on FlutterError {
      // 资源不存在(数据包尚未生成)——返回 null 走空,不崩。 / The resource does not exist (the packet has not been generated) - return null to empty and does not collapse.
      return null;
    } on Exception {
      return null;
    }
  }

  static bool _sameInstitution(
    app_store.Entity? old,
    PublicInstitutionDto dto,
  ) {
    if (old == null) return false;
    return old.cidNumber == dto.cidNumber &&
        old.fullName == dto.fullName &&
        old.shortName == dto.shortName &&
        old.fullNameZh == dto.fullNameZh &&
        old.shortNameZh == dto.shortNameZh &&
        old.fullNameEn == dto.fullNameEn &&
        old.shortNameEn == dto.shortNameEn &&
        old.cidState == dto.cidState &&
        old.provinceCode == dto.provinceCode &&
        old.cityCode == dto.cityCode &&
        old.townCode == dto.townCode &&
        old.orgCode == dto.orgCode &&
        old.parentCid == dto.parentCid &&
        old.isLegal == dto.isLegal &&
        old.familyName == dto.familyName &&
        old.givenName == dto.givenName &&
        old.legalCid == dto.legalCid &&
        old.legalAccount == dto.legalAccount &&
        old.accountCount == dto.accountCount &&
        _sameStringList(old.accountNames, dto.accountNames);
  }

  static bool _sameStringList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// manifest 省级版本条目(内部用):省名 + 内容 manifestVersion。 / Manifest provincial version entry (internal use): province name + content manifestVersion.
class _ProvinceVer {
  const _ProvinceVer({
    required this.provinceName,
    required this.manifestVersion,
    required this.count,
  });

  final String provinceName;
  final String manifestVersion;
  final int count;
}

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
    return context.read<GovernanceNavigation?>()?.subscriberCidNumber(context);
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
    this.snapshotBlock,
    this.refreshRoster,
  });
  final List<InstitutionPersonView> persons;
  final List<InstitutionRole> roles;
  final InstitutionIdentity? identity;
  final CitizenBlockRef? snapshotBlock;
  final Future<InstitutionRoster?> Function()? refreshRoster;
  @override
  Widget build(BuildContext context) => InstitutionAssignmentsPage(
    persons: persons,
    roles: roles,
    identity: identity,
    snapshotBlock: snapshotBlock,
    refreshRoster: refreshRoster,
  );
}

// 提供本地优先的公权机构查询，并合并随包快照后台导入。 / Provide local priority public authority inquiries, and merge the package snapshot background import.

// 公权机构 finalized 链快照缓存 repo 门面。 / Public authority finalized chain snapshot cache repo facade.
//
// card B/C 的统一入口。**读全部走本地 store(零链读零网络、秒开)**; / The unified entrance of card B/C. **Read all local store (zero chain read zero network, open in seconds)**;
// finalized 链快照包由 [ensureSynced] 在首启后台导入/对账。目录缓存随 App 发布的 / The finalized chain snapshot package is imported/reconciliated by [ensureSynced] in the background of the first opening. Catalog cache released with the App
// 链快照更新；涉及身份、绑定、付款或权限的操作必须再读取 finalized 链状态，不能把 / Chain snapshot update; operations involving identity, binding, payment or permission must read the finalized chain status again, and cannot
// 本地目录当作授权真源。 / The local directory is regarded as the authorized real source.

class PublicInstitutionRepository {
  PublicInstitutionRepository({
    PublicInstitutionStore? store,
    AdminDivisionStore? divisionStore,
    PublicInstitutionBundleLoader? loader,
    Duration? syncTtl,
  }) : store = store ?? IsarPublicInstitutionStore(),
       divisionStore = divisionStore ?? IsarAdminDivisionStore(),
       _syncTtl = syncTtl ?? const Duration(minutes: 2) {
    this.loader =
        loader ??
        (store == null && divisionStore == null
            ? _defaultLoader
            : PublicInstitutionBundleLoader(
                store: this.store,
                divisionStore: this.divisionStore,
              ));
  }

  // 默认仓库都访问同一 UserIsar；切换页面时共享正在进行的目录导入。 / By default, all repositorys access the same UserIsar; share the ongoing directory import when switching pages.
  static final PublicInstitutionBundleLoader _defaultLoader =
      PublicInstitutionBundleLoader(
        store: IsarPublicInstitutionStore(),
        divisionStore: IsarAdminDivisionStore(),
      );

  final PublicInstitutionStore store;

  /// 行政区字典(行政区目录 行政区唯一真源):机构显示名按 code join 此字典。 / Administrative District Dictionary (Administrative District Directory The only true source of the administrative region): the name of the institution is displayed by code to join this dictionary.
  final AdminDivisionStore divisionStore;
  late final PublicInstitutionBundleLoader loader;

  final Duration _syncTtl;
  final Map<String, int> _lastSyncMs = {};

  // ── 读(本地,零网络,秒开)── / ── Read (local, zero network, open in seconds)──
  Future<List<String>> listProvinces() => store.listProvinces();
  Future<List<String>> listCities(String provinceCode) =>
      store.listCities(provinceCode);
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) => store.listInstitutionsByCity(provinceCode, cityCode);
  Future<app_store.Entity?> getByCid(String cidNumber) =>
      store.getByCid(cidNumber);

  /// 按机构码集合取全部机构(治理/立法 tab 过滤入口,机构界面整合)。 / Collect all institutions according to the institutional code (governance/legislation tab filter entrance, institutional interface integration).
  Future<List<app_store.Entity>> listByInstitutionCodes(
    Set<String> institutionCodes,
  ) => store.listByInstitutionCodes(institutionCodes);

  /// 某省内按机构码集合取机构(立法 tab 省导航,机构界面整合)。 / Collect institutions in a province according to the institutional code (legislative tab provincial navigation, institutional interface integration).
  Future<List<app_store.Entity>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  ) => store.listByProvinceAndCodes(provinceCode, institutionCodes);

  // ── 行政区字典 join(行政区目录;UI 显示名唯一来自字典/链上常量省名)── / ── Administrative region dictionary join (administrative region directory; the only UI display name comes from the dictionary/constant province name on the chain)——

  /// 某市 code → 市名(查字典;未命中回退 code 本身,绝不崩)。 / A city code → city name (look up the dictionary; if you don't hit the code itself, it will never collapse).
  Future<String> cityName(String provinceCode, String cityCode) {
    return divisionStore.regionName(
      provinceCode: provinceCode,
      cityCode: cityCode,
    );
  }

  /// 某省所有市的 `code → 市名` 映射(**一次查询**,供市列表批量 join)。 / `code → city name` mapping of all cities in a province (**one query**, for batch join of the city list).
  ///
  /// (批量读取与快照 禁 N+1):市列表渲染必须用本方法一次取全省市名, / (Batch reading and snapshot prohibited N+1): City list rendering must use this method to take the city name of the whole province at once,
  /// **禁止**对每个市逐个调 [cityName](那是 N+1,省份市多时会转圈)。 / **It is forbidden** to adjust [cityName] for each city one by one (that is N+1, and the provinces and cities will turn around from time to time).
  Future<Map<String, String>> cityNameMap(String provinceCode) async {
    final divisions = await divisionStore.cities(provinceCode);
    return {for (final d in divisions) d.cityCode: d.regionName};
  }

  /// (province_code, city_code, town_code) → 「省名·市名[·镇名]」显示路径。 / (province_code, city_code, town_code) → "province name · city name [· town name]" display path.
  ///
  /// 省名走链上常量(认可的省名源);空 town 只显到市;字典缺失回退 code。 / The provincial name goes to the constant on the chain (recognized provincial name source); empty town only shows the city; the dictionary is missing the return code.
  /// **不在 widget build 里调**:在 repository / state 层预 join 成 view-model。 / **Do not adjust in widget build**: Pre-join into view-model at the repository / state layer.
  Future<String> areaPath({
    required String provinceCode,
    required String cityCode,
    String townCode = '',
  }) {
    return formatAreaPath(
      divisionStore,
      provinceName: provinceDisplayNameByCode(provinceCode),
      provinceCode: provinceCode,
      cityCode: cityCode,
      townCode: townCode,
    );
  }

  /// 机构所属地显示路径(详情页 所属地行用;省名带"省"全名)。 / The location of the institution shows the path (the place on the details page is used; the province name has the full name of "provincial").
  Future<String> institutionAreaPath(app_store.Entity inst) {
    return formatAreaPath(
      divisionStore,
      provinceName: provinceFullNameByCode(inst.provinceCode),
      provinceCode: inst.provinceCode,
      cityCode: inst.cityCode,
      townCode: inst.townCode,
    );
  }

  // ── 订阅("关注")── / ── Subscribe ("Follow")──
  Future<void> subscribe(String cidNumber, String peerCid) =>
      store.subscribe(cidNumber, peerCid);
  Future<void> unsubscribe(String cidNumber, String peerCid) =>
      store.unsubscribe(cidNumber, peerCid);
  Future<bool> isSubscribed(String cidNumber, String peerCid) =>
      store.isSubscribed(cidNumber, peerCid);
  Future<List<app_store.Entity>> listSubscribed(String cidNumber) =>
      store.listSubscribed(cidNumber);

  /// 后台导入/对账内置创世快照包。返回机构部分是否发生写入。 / Built-in Genesis snapshot package for background import/reconciliation. Return whether the institutional part has been written.
  /// 非阻塞调用方:UI 先读本地缓存再调本方法。 / Non-blocking caller: UI reads the local cache first and then calls the local method.
  Future<bool> ensureSynced() => loader.ensureSynced();

  /// 后台重新对账当前安装包携带的 finalized 链快照。 / The finalized chain snapshot carried by the current installation package is reconciliated in the background.
  ///
  /// TTL 只用于避免页面切换时重复读取 asset；链上关键状态由对应业务服务在操作前 / TTL is only used to avoid repeated reading of asset when page switching; the key status on the chain is operated by the corresponding business service.
  /// 精确读取。 / Read accurately.
  Future<void> refreshProvince(String province) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _lastSyncMs[province];
    if (last != null && now - last < _syncTtl.inMilliseconds) return;
    _lastSyncMs[province] = now;
    await ensureSynced();
  }
}

// 按CID反查本地公权目录的行政范围和法定代表人。 / Check the administrative scope and legal representatives of the local public power catalog according to CID.

/// 机构目录只读反查结果(省/市/法定代表人),源自公权目录本地 Isar 库。 / Read-only institution-directory lookup results for province, city, and legal representative, sourced from the public-institution directory's local Isar database.
class CidDirectoryInfo {
  const CidDirectoryInfo({
    this.provinceName,
    this.cityName,
    this.familyName,
    this.givenName,
    this.legalCid,
    this.legalAccount,
  });

  final String? provinceName;
  final String? cityName;
  final String? familyName;
  final String? givenName;
  final String? legalCid;
  final String? legalAccount;
}

/// 机构目录只读反查:复用 finalized 链快照建立的公权目录本地 Isar 库,按 / Agency directory read-only reverse check: reuse the local Isar library of the public authority directory established by the finalized chain snapshot, press
/// `cid_number` 取省/市/法定代表人。 / `cid_number` takes the provincial/city/legal representative.
///
/// 治理详情借此与公权详情**统一展示「法定代表人 / 所属地」**——治理内置 / The details of governance are hereby unified with the details of public power ** to display "legal representative / place of affiliation" ** - built-in governance
/// 机构(国家储委会/省储委会/省储行)都带真实 CID 号且在公权确定性目录内,可直接反查。 / Institutions (National Reserve Commission/Provincial Reserve Bank/Provincial Reserve Bank) all have real CID numbers and are in the public authority certainty catalog, which can be directly checked.
/// 反查前先 `ensureSynced`(链快照版本一致时秒过);反查不到(如链上 / Before reverse checking, `ensureSynced` (seconds pass when the chain snapshot version is the same); reverse check cannot be found (such as on the chain
/// 注册机构账户不在确定性目录)返回 null,调用方留空。 / The registrar account is not in the determinism directory) returns null, and the caller is left blank.
class CidDirectoryLookup {
  CidDirectoryLookup({PublicInstitutionRepository? repository})
    : _repo = repository ?? PublicInstitutionRepository();

  final PublicInstitutionRepository _repo;

  Future<CidDirectoryInfo?> lookup(String cidNumber) async {
    try {
      await _repo.ensureSynced();
    } on Exception {
      // 同步失败不致命:按现有库继续查,查不到则留空。 / Synchronization failure is not fatal: continue to check according to the existing library, and leave it blank if it can't be found.
    }
    final entity = await _repo.getByCid(cidNumber);
    if (entity == null) return null;
    // 机构只存 code(行政区目录);省名走链上常量、市名查字典 join。 / The institution only stores code (administrative administrative directory); the province name goes to the constant on the chain, and the city name checks the dictionary join.
    return CidDirectoryInfo(
      provinceName: provinceFullNameByCode(entity.provinceCode),
      cityName: await _repo.cityName(entity.provinceCode, entity.cityCode),
      familyName: entity.familyName,
      givenName: entity.givenName,
      legalCid: entity.legalCid,
      legalAccount: entity.legalAccount,
    );
  }
}

// 定义本地行政区查询和按原始主键增量删除接口。 / Define the local administrative district query and delete the interface according to the original primary key increment.

/// 本地行政区唯一存储接口；查询使用自然代码，删除使用Isar原主键。 / The only storage interface of the local administrative region; query uses natural code, and deletes the original primary key of Isar.
abstract interface class AdminDivisionStore {
  Future<void> upsertDivisions(List<AdminDivisionDto> items);
  Future<int> divisionCount();

  /// 未命中仍返回最末级代码，显示不依赖远端读取。 / Unhit still returns the last-level code, showing that it does not depend on remote reading.
  Future<String> regionName({
    required String provinceCode,
    String cityCode = '',
    String townCode = '',
  });
  Future<List<app_store.Region>> cities(String provinceCode);
  Future<List<app_store.Region>> divisionsOfProvince(String provinceCode);
  Future<void> deleteRows(List<int> rowIds);
}

// 定义公权目录及分片同步的本地存储接口。 / Define the local storage interface for public directory and fragmentation synchronization.

// 公权机构快照缓存本地存储抽象(批量读取与快照)。 / Public authority snapshot cache local storage abstraction (batch reading and snapshot).
//
// 抽象出存储接口,使同步/载入服务的逻辑可用内存 fake 单测, / Abstract the storage interface to make the logic of the synchronization/loading service available memory fake single test,
// 不依赖 Isar 真库；生产实现见本文件 IsarPublicInstitutionStore。 / Tests do not depend on a real Isar database; the production implementation is IsarPublicInstitutionStore in this file.
// 全部为本地读写,UI 导航零链读零现查;数据内容来自 finalized 链快照。 / All are local reading and writing, UI navigation zero chain reading zero current check; the data content comes from the finalized chain snapshot.

abstract interface class PublicInstitutionStore {
  /// 幂等 upsert 一批机构(按 cid_number 唯一)。 / Idempotently upsert a batch of institutions, uniquely keyed by cid_number.
  Future<void> upsertInstitutions(List<PublicInstitutionDto> items);

  /// 设置省份规范顺序(中枢 + 43 省 code,来自数据包 manifest)。 / Set the order of provincial specifications (hub + 43 provincial code, from the packet manifest).
  Future<void> setProvinceOrder(List<String> provinceCodes);

  /// 省份规范顺序(省 code);无 manifest 时回退已落库机构的去重省 code。 / Canonical province order, expressed as province codes; if no manifest exists, fall back to deduplicated province codes from persisted institutions.
  Future<List<String>> listProvinces();

  /// 某省全部市 code(按 city_code 去重,顺序稳定)。 / All city codes in a province (re-weighted according to city_code, stable order).
  ///
  /// (行政区目录):镇 code 全国不唯一,但市 code 在省内唯一;按 code 去重, / (Administrative District Directory): The town code is not unique in the country, but the city code is unique in the province; according to the code,
  /// 名字由调用方查字典 join。 / The name is checked by the caller to join the dictionary.
  Future<List<String>> listCities(String provinceCode);

  /// 某省某市全部公权机构(按 province_code + city_code)。 / All public authorities in a certain province and a city (by province_code + city_code).
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  );

  /// 按 cid_number 取单个机构。 / Take a single institution by cid_number.
  Future<app_store.Entity?> getByCid(String cidNumber);

  /// 按机构码集合取全部机构(跨省扁平;org_code 索引 anyOf 查,非全表扫)。 / Collect all institutions according to the organization code collection (cross-provincial flat; org_code index anyOf check, not full table scan).
  ///
  /// (机构界面整合):五子 tab 的治理/立法等机构视图按 institution_code / (Institutional interface integration): The governance/legislation and other institutional views of the five sub-tab are according to institution_code
  /// 过滤统一目录的入口。 / Filter the entrance of the unified directory.
  Future<List<app_store.Entity>> listByInstitutionCodes(
    Set<String> institutionCodes,
  );

  /// 某省内按机构码集合取机构(province_code 索引 + org_code anyOf)。 / In a province, collect institutions according to the institution code (province_code index + org_code anyOf).
  ///
  /// (机构界面整合):立法 tab 省导航选某省后,取该省 省立法院/省议会 + / (Institutional interface integration): Legislative tab Provincial navigation After selecting a province, take the provincial Legislative Yuan/Provincial Council +
  /// 全部市的市立法会。 / Municipal Legislative Council of all cities.
  Future<List<app_store.Entity>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  );

  /// 某省(省 code)全部机构实体(按 province_code 索引查)。 / All institutional entities of a province (provincial code) (check by province_code index).
  ///
  /// (增量 reconcile 用):供 loader 逐条比对同 cid 内容,只 upsert 真正 / (Incremental reconcile): For loader to compare the same cid content one by one, only upsert the real
  /// 改名/新增的行,再删除包里已没有的废 cid,零旧数据残留。 / Rename/add the line, and then delete the waste cid that is no longer in the package, and zero old data residue.
  Future<List<app_store.Entity>> institutionsOfProvince(String provinceCode);

  /// 某省(省 code)全部机构 cid_number。 / All institutions in a province (provincial code) cid_number.
  Future<List<String>> cidsOfProvince(String provinceCode);

  /// 按 cid_number 批量删(分块,事务内)。 / Delete in batches according to cid_number (blocks, within the transaction).
  Future<void> deleteByCids(List<String> cids);

  /// 已落库机构总数(判断是否需要首次载入数据包)。 / The number of persisted institutions, used to decide whether the data package needs an initial import.
  Future<int> institutionCount();

  /// 取某省(省 code)已同步版本戳。 / Take the synchronized version stamp of a province (provincial code).
  Future<String?> provinceVersion(String provinceCode);

  /// 写某省(省 code)已同步版本戳。 / Write the synchronized version stamp of a province (provincial code).
  Future<void> setProvinceVersion(String provinceCode, String version);

  // ── 订阅("关注")——按订阅者永久 CID 隔离 ── / ── Subscription ("Follow") - Permanent CID quarantine according to the subscriber ──

  Future<void> subscribe(String cidNumber, String peerCid);

  Future<void> unsubscribe(String cidNumber, String peerCid);

  Future<bool> isSubscribed(String cidNumber, String peerCid);

  /// 我订阅的机构(关注分组),跨省扁平。 / The institution I subscribe to (follow the group), cross-provincial flat.
  Future<List<app_store.Entity>> listSubscribed(String cidNumber);
}

// 持久保存行政区及机构派生数据的独立版本游标。 / An independent version cursor that permanently preserves the derived data of administrative regions and institutions.

// 只读派生数据的版本游标存储(与 schemaVersion 解耦)。 / Read-only version cursor storage of derived data (decoupled with schemaVersion).
//
// 行政区/公权机构是只读派生数据(无用户数据),数据新鲜度完全由本 / Administrative regions/public authorities are read-only derived data (no user data), and the freshness of the data is completely
// helper 独立管理，并按 data_kind 自然键保存到 sync 表： / Helper manages independently and saves it to the sync table by pressing the data_kind natural key:
//   - global_version = 全局包版本，相等即整体秒过 / - global_version = global package version, equal means the whole second
//   - province_data = per-province 版本 map 的 JSON / - province_data = JSON of per-province version map
// 逐省 reconcile 后逐省落 prov_vers,中断可续;全部省过完才落 data_version。 / Province-by-year reconcile and then province-by-provincial prov_vers, interruptions can be continued; all of them can be saved before data_version.
//
// 抽象成接口以便载入逻辑用内存 fake 单测,不依赖 Isar 真库;生产实现见 / Abstract into an interface to load logical memory fake single test, not dependent on Isar real library; production implementation see
// [IsarDataVersionKv]。

/// 版本游标读写接口。 / Version cursor reading and writing interface.
abstract interface class DataVersionKv {
  /// 默认走全局 [UserIsar] 的 Isar 实现；`isar` 可注入供集成测试。 / By default, the Isar implementation of global [UserIsar]; `isar` can be injected for integrated testing.
  factory DataVersionKv({required String dataKind, Isar? isar}) =
      IsarDataVersionKv;

  /// 读全局包版本;从未写过返回 null(首装)。 / Read the global package version; never write to return null (first installation).
  Future<String?> readGlobalVersion();

  /// 写全局包版本(全部省 reconcile 成功后才落,作完成标记)。 / Write the global package version (all provinces reconcile successfully before it is dropped, and it is marked as a completion).
  Future<void> writeGlobalVersion(String version);

  /// 读 per-province ver map;无 / 解析失败返回空 map(走全量 reconcile)。 / Read per-province ver map; no / parsing failure returns an empty map (go full reconcile).
  Future<Map<String, String>> readProvinceVersions();

  /// 整表覆盖写 per-province ver map(逐省 reconcile 后每省落一次,中断可续)。 / The whole table covers and writes per-province ver map (after reconcile province by province, it is dropped once per province, and the interruption can be continued).
  Future<void> writeProvinceVersions(Map<String, String> versions);
}

/// UserIsar 的 typed entity 实现。 / UserIsar's typed entity implementation.
class IsarDataVersionKv implements DataVersionKv {
  IsarDataVersionKv({required this.dataKind, Isar? isar}) : _injected = isar;

  /// 键命名空间,如 `admin_division` / `public_institution`。 / Key namespace, such as `admin_division` / `public_institution`.
  final String dataKind;
  final Isar? _injected;

  Future<T> _read<T>(Future<T> Function(Isar isar) action) {
    final injected = _injected;
    if (injected != null) return action(injected);
    return UserIsar.instance.read(action);
  }

  Future<T> _write<T>(Future<T> Function(Isar isar) action) async {
    final injected = _injected;
    if (injected != null) {
      return injected.writeTxn(() => action(injected));
    }
    return UserIsar.instance.writeTxn(action);
  }

  @override
  Future<String?> readGlobalVersion() async {
    return _read((isar) async {
      final row = await isar
          .collection<app_store.Version>()
          .filter()
          .dataKindEqualTo(dataKind)
          .findFirst();
      return row?.globalVersion;
    });
  }

  @override
  Future<void> writeGlobalVersion(String version) async {
    await _write((isar) async {
      final entity =
          await isar
              .collection<app_store.Version>()
              .filter()
              .dataKindEqualTo(dataKind)
              .findFirst() ??
          (app_store.Version()..dataKind = dataKind);
      entity.globalVersion = version;
      await isar.collection<app_store.Version>().putByDataKind(entity);
    });
  }

  @override
  Future<Map<String, String>> readProvinceVersions() async {
    return _read((isar) async {
      final row = await isar
          .collection<app_store.Version>()
          .filter()
          .dataKindEqualTo(dataKind)
          .findFirst();
      return decodeProvinceVersions(row?.provinceData);
    });
  }

  @override
  Future<void> writeProvinceVersions(Map<String, String> versions) async {
    final encoded = jsonEncode(versions);
    await _write((isar) async {
      final entity =
          await isar
              .collection<app_store.Version>()
              .filter()
              .dataKindEqualTo(dataKind)
              .findFirst() ??
          (app_store.Version()..dataKind = dataKind);
      entity.provinceData = encoded;
      await isar.collection<app_store.Version>().putByDataKind(entity);
    });
  }

  /// 解析 per-province ver map 的 JSON 字符串(无 / 非法返回空 map)。 / Parse the JSON string of per-province ver map (no / illegal return empty map).
  static Map<String, String> decodeProvinceVersions(String? raw) {
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return <String, String>{};
      return decoded.map((key, value) => MapEntry(key, value.toString()));
    } on FormatException {
      return <String, String>{};
    }
  }
}

// 以自然索引和有界事务读写Isar行政区分片。 / Read and write Isar administrative subdivisions with natural indexes and bounded transactions.

// 行政区自然三元索引由原Isar维护；按省分片与有界事务增量更新。 / The natural ternary index of administrative regions is maintained by the original Isar; it is updated by provincial fragments and bounded transactions.

class IsarAdminDivisionStore implements AdminDivisionStore {
  IsarAdminDivisionStore({Isar? isar}) : _injected = isar;

  final Isar? _injected;

  /// 单事务批量上限:5 万条镇级数据分块写,避免巨型事务卡主线程 / 占内存。 / Limit each transaction's batch: write the 50,000 town-level records in chunks so huge transactions do not block the main thread or consume excessive memory.
  static const int _upsertChunk = 2000;

  Future<T> _read<T>(Future<T> Function(Isar isar) action) {
    final injected = _injected;
    if (injected != null) return action(injected);
    return UserIsar.instance.read(action);
  }

  Future<T> _write<T>(Future<T> Function(Isar isar) action) async {
    final injected = _injected;
    if (injected != null) {
      return injected.writeTxn(() => action(injected));
    }
    return UserIsar.instance.writeTxn(action);
  }

  @override
  Future<void> upsertDivisions(List<AdminDivisionDto> items) async {
    if (items.isEmpty) return;
    for (var start = 0; start < items.length; start += _upsertChunk) {
      final end = (start + _upsertChunk).clamp(0, items.length);
      final entities = items
          .sublist(start, end)
          .map((dto) => dto.toEntity())
          .toList(growable: false);
      await _write((isar) async {
        await isar
            .collection<app_store.Region>()
            .putAllByProvinceCodeCityCodeTownCode(entities);
      });
    }
  }

  @override
  Future<int> divisionCount() async {
    return _read((isar) async {
      return isar.collection<app_store.Region>().count();
    });
  }

  @override
  Future<String> regionName({
    required String provinceCode,
    String cityCode = '',
    String townCode = '',
  }) async {
    final code = townCode.isNotEmpty
        ? townCode
        : cityCode.isNotEmpty
        ? cityCode
        : provinceCode;
    if (code.isEmpty) return code;
    return _read((isar) async {
      final row = await isar
          .collection<app_store.Region>()
          .getByProvinceCodeCityCodeTownCode(provinceCode, cityCode, townCode);
      return row?.regionName ?? code;
    });
  }

  @override
  Future<List<app_store.Region>> cities(String provinceCode) async {
    return _read((isar) async {
      return isar
          .collection<app_store.Region>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .cityCodeIsNotEmpty()
          .townCodeEqualTo('')
          .findAll();
    });
  }

  @override
  Future<List<app_store.Region>> divisionsOfProvince(
    String provinceCode,
  ) async {
    return _read((isar) async {
      return isar
          .collection<app_store.Region>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .findAll();
    });
  }

  @override
  Future<void> deleteRows(List<int> rowIds) async {
    for (var start = 0; start < rowIds.length; start += _upsertChunk) {
      final end = (start + _upsertChunk).clamp(0, rowIds.length);
      final chunk = rowIds.sublist(start, end);
      await _write(
        (isar) => isar.collection<app_store.Region>().deleteAll(chunk),
      );
    }
  }
}

// 在统一用户库读写公权目录、省份顺序及关注和同步状态。 / Read and write the public authority directory, provincial order, attention and synchronization status in the unified user library.

// 公权机构目录本地存储 —— Isar 实现(批量读取与快照)。 / Local storage of public authority directory - Isar implementation (batch reading and snapshot).
//
// 省份顺序、目录、同步状态与关注关系共用UserIsar；一次读取在同一回调中完成。 / The provincial order, directory, synchronization status and concern relationship share UserIsar; a single read is completed in the same callback.

class IsarPublicInstitutionStore implements PublicInstitutionStore {
  IsarPublicInstitutionStore({Isar? isar}) : _injected = isar;

  final Isar? _injected;

  Future<T> _read<T>(Future<T> Function(Isar isar) action) {
    final injected = _injected;
    if (injected != null) return action(injected);
    return UserIsar.instance.read(action);
  }

  Future<T> _write<T>(Future<T> Function(Isar isar) action) async {
    final injected = _injected;
    if (injected != null) {
      return injected.writeTxn(() => action(injected));
    }
    return UserIsar.instance.writeTxn(action);
  }

  /// 单事务批量上限:创世快照和后续增量都分块写,避免巨型事务卡 UI / 占内存。 / Single transaction batch upper limit: Genesis snapshots and subsequent increments are written in blocks to avoid giant transaction card UI / occupying memory.
  static const int _upsertChunk = 2000;

  @override
  Future<void> upsertInstitutions(List<PublicInstitutionDto> items) async {
    if (items.isEmpty) return;
    // 走唯一索引批量 upsert(putAllByCidNumber),无需逐条 findFirst; / Go to the unique index batch upsert(putAllByCidNumber), no need to findFirst one by one;
    // 分块成多个小事务,首次灌大包不卡 UI、不撑内存。 / Divide into multiple small transactions, and fill the big package for the first time without jamming UI and without supporting memory.
    for (var start = 0; start < items.length; start += _upsertChunk) {
      final end = (start + _upsertChunk).clamp(0, items.length);
      final entities = items
          .sublist(start, end)
          .map((dto) => dto.toEntity())
          .toList(growable: false);
      await _write((isar) async {
        await isar.collection<app_store.Entity>().putAllByCidNumber(entities);
      });
    }
  }

  @override
  Future<void> setProvinceOrder(List<String> provinces) async {
    await _write((isar) async {
      await isar.collection<app_store.Catalog>().put(
        app_store.Catalog()
          ..rowId = 0
          ..provinceCodes = List<String>.unmodifiable(provinces),
      );
    });
  }

  @override
  Future<List<String>> listProvinces() async {
    return _read((isar) async {
      final meta = await isar.collection<app_store.Catalog>().get(0);
      if (meta != null && meta.provinceCodes.isNotEmpty) {
        return List<String>.unmodifiable(meta.provinceCodes);
      }
      // 回退:无 manifest 时用已落库机构去重省 code(顺序不保证规范)。 / Fallback: without a manifest, use deduplicated province codes from persisted institutions; their order is not guaranteed to be canonical.
      final all = await isar.collection<app_store.Entity>().where().findAll();
      final seen = <String>{};
      final out = <String>[];
      for (final e in all) {
        if (seen.add(e.provinceCode)) out.add(e.provinceCode);
      }
      return out;
    });
  }

  @override
  Future<List<String>> listCities(String provinceCode) async {
    return _read((isar) async {
      final rows = await isar
          .collection<app_store.Entity>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .findAll();
      // 按 city_code 去重(市 code 省内唯一);名字由调用方查字典 join。 / Click city_code to reweight (city code is unique in the province); the name is checked by the caller to join the dictionary.
      final seen = <String>{};
      final out = <String>[];
      for (final e in rows) {
        if (e.cityCode.isNotEmpty && seen.add(e.cityCode)) out.add(e.cityCode);
      }
      return out;
    });
  }

  @override
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) async {
    return _read((isar) async {
      return isar
          .collection<app_store.Entity>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .and()
          .cityCodeEqualTo(cityCode)
          .findAll();
    });
  }

  @override
  Future<app_store.Entity?> getByCid(String cidNumber) async {
    return _read((isar) async {
      return isar
          .collection<app_store.Entity>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .findFirst();
    });
  }

  @override
  Future<List<app_store.Entity>> listByInstitutionCodes(
    Set<String> institutionCodes,
  ) async {
    if (institutionCodes.isEmpty) return const [];
    return _read((isar) async {
      // org_code 已建索引(机构界面整合);anyOf 走索引匹配,非全表扫。 / org_code has been indexed (institutional interface integration); anyOf index matching, non-full table scanning.
      return isar
          .collection<app_store.Entity>()
          .filter()
          .anyOf(institutionCodes, (q, code) => q.orgCodeEqualTo(code))
          .findAll();
    });
  }

  @override
  Future<List<app_store.Entity>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  ) async {
    if (institutionCodes.isEmpty) return const [];
    return _read((isar) async {
      // province_code + org_code 均有索引;省内按码 anyOf,高效(机构界面整合)。 / province_code + org_code are both indexed; anyOf according to the code in the province, efficient (institutional interface integration).
      return isar
          .collection<app_store.Entity>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .and()
          .anyOf(institutionCodes, (q, code) => q.orgCodeEqualTo(code))
          .findAll();
    });
  }

  @override
  Future<List<app_store.Entity>> institutionsOfProvince(
    String provinceCode,
  ) async {
    return _read((isar) async {
      return isar
          .collection<app_store.Entity>()
          .filter()
          .provinceCodeEqualTo(provinceCode)
          .findAll();
    });
  }

  @override
  Future<List<String>> cidsOfProvince(String provinceCode) async {
    final rows = await institutionsOfProvince(provinceCode);
    return rows.map((e) => e.cidNumber).toList(growable: false);
  }

  @override
  Future<void> deleteByCids(List<String> cids) async {
    if (cids.isEmpty) return;
    for (var start = 0; start < cids.length; start += _upsertChunk) {
      final end = (start + _upsertChunk).clamp(0, cids.length);
      final chunk = cids.sublist(start, end);
      await _write((isar) async {
        await isar.collection<app_store.Entity>().deleteAllByCidNumber(chunk);
      });
    }
  }

  @override
  Future<int> institutionCount() async {
    return _read((isar) async {
      return isar.collection<app_store.Entity>().count();
    });
  }

  @override
  Future<String?> provinceVersion(String province) async {
    return _read((isar) async {
      final meta = await isar
          .collection<app_store.Province>()
          .filter()
          .provinceCodeEqualTo(province)
          .findFirst();
      return meta?.dataVersion;
    });
  }

  @override
  Future<void> setProvinceVersion(String province, String version) async {
    await _write((isar) async {
      final entity =
          await isar
              .collection<app_store.Province>()
              .filter()
              .provinceCodeEqualTo(province)
              .findFirst() ??
          (app_store.Province()..provinceCode = province);
      entity.dataVersion = version;
      await isar.collection<app_store.Province>().putByProvinceCode(entity);
    });
  }

  @override
  Future<void> subscribe(String cidNumber, String peerCid) async {
    await _write((isar) async {
      final existing = await isar
          .collection<user_store.Follow>()
          .getByCidNumberPeerCid(cidNumber, peerCid);
      if (existing != null) return;
      final entity = user_store.Follow()
        ..cidNumber = cidNumber
        ..peerCid = peerCid;
      await isar.collection<user_store.Follow>().put(entity);
    });
  }

  @override
  Future<void> unsubscribe(String cidNumber, String peerCid) async {
    await _write((isar) async {
      final existing = await isar
          .collection<user_store.Follow>()
          .getByCidNumberPeerCid(cidNumber, peerCid);
      if (existing != null) {
        await isar.collection<user_store.Follow>().delete(existing.rowId);
      }
    });
  }

  @override
  Future<bool> isSubscribed(String cidNumber, String peerCid) async {
    return _read((isar) async {
      final hit = await isar
          .collection<user_store.Follow>()
          .getByCidNumberPeerCid(cidNumber, peerCid);
      return hit != null;
    });
  }

  @override
  Future<List<app_store.Entity>> listSubscribed(String cidNumber) {
    return _read((isar) async {
      final subs = await isar
          .collection<user_store.Follow>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .findAll();
      final out = <app_store.Entity>[];
      for (final sub in subs) {
        final inst = await isar.collection<app_store.Entity>().getByCidNumber(
          sub.peerCid,
        );
        if (inst != null) out.add(inst);
      }
      return out;
    });
  }
}
