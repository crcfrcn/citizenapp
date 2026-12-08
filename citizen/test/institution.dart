// 提供机构导航、字典就绪及内存仓库测试夹具。

import 'package:citizen_citizen/directory.dart'
    show
        AdminDivisionBundleLoader,
        AdminDivisionDto,
        AdminDivisionStore,
        DataVersionKv,
        PublicInstitutionBundleLoader,
        PublicInstitutionDto,
        PublicInstitutionRepository,
        PublicInstitutionStore;
import 'package:citizen_storage/user.dart' as app_store
    show Entity, Region;
import 'package:flutter/services.dart';

// 以内存自然三元组实现行政区测试仓库。 / Realize the administrative region test repository with the memory natural triplet.

/// 内存库只用自然三元组，不复制生产拼接键算法。 / The memory library only uses natural triplets and does not copy the production splicing key algorithm.
class FakeAdminDivisionStore implements AdminDivisionStore {
  final Map<(String, String, String), app_store.Region> byCode = {};
  int _nextId = 0;
  int upsertCalls = 0;
  int upsertItemCount = 0;
  int deleteCalls = 0;
  List<(String, String, String)> lastUpsertCodes = const [];

  @override
  Future<void> upsertDivisions(List<AdminDivisionDto> items) async {
    upsertCalls++;
    upsertItemCount += items.length;
    lastUpsertCodes = items
        .map((d) => (d.provinceCode, d.cityCode, d.townCode))
        .toList(growable: false);
    for (final d in items) {
      seed(d);
    }
  }

  @override
  Future<int> divisionCount() async => byCode.length;

  @override
  Future<String> regionName({
    required String provinceCode,
    String cityCode = '',
    String townCode = '',
  }) async =>
      byCode[(provinceCode, cityCode, townCode)]?.regionName ??
      (townCode.isNotEmpty
          ? townCode
          : cityCode.isNotEmpty
          ? cityCode
          : provinceCode);

  @override
  Future<List<app_store.Region>> cities(String provinceCode) async => byCode
      .values
      .where(
        (e) =>
            e.provinceCode == provinceCode &&
            e.cityCode.isNotEmpty &&
            e.townCode.isEmpty,
      )
      .toList(growable: false);

  @override
  Future<List<app_store.Region>> divisionsOfProvince(
    String provinceCode,
  ) async => byCode.values
      .where((e) => e.provinceCode == provinceCode)
      .toList(growable: false);

  @override
  Future<void> deleteRows(List<int> rowIds) async {
    deleteCalls++;
    final ids = rowIds.toSet();
    byCode.removeWhere((_, row) => ids.contains(row.rowId));
  }

  void seed(AdminDivisionDto dto) {
    final code = (dto.provinceCode, dto.cityCode, dto.townCode);
    byCode[code] = dto.toEntity()..rowId = byCode[code]?.rowId ?? ++_nextId;
  }
}

// 内存 fake 版本游标 store —— 测 reconcile 增量逻辑,不依赖 Isar 真库。 / Memory fake version cursor store - measure reconcile incremental logic, do not rely on Isar real library.

class FakeDataVersionKv implements DataVersionKv {
  String? globalVersion;
  Map<String, String> provinceVersions = {};

  int writeGlobalCalls = 0;
  int writeProvinceCalls = 0;

  @override
  Future<String?> readGlobalVersion() async => globalVersion;

  @override
  Future<void> writeGlobalVersion(String version) async {
    writeGlobalCalls++;
    globalVersion = version;
  }

  @override
  Future<Map<String, String>> readProvinceVersions() async =>
      Map<String, String>.of(provinceVersions);

  @override
  Future<void> writeProvinceVersions(Map<String, String> versions) async {
    writeProvinceCalls++;
    provinceVersions = Map<String, String>.of(versions);
  }
}

// 以内存实现机构快照、同步和关注测试仓库。 / Use memory to realize institutional snapshots, synchronization and attention test repository.

// 内存 fake store —— 测同步/载入/订阅逻辑,不依赖 Isar 真库。 / Memory fake store - test synchronization/loading/subscription logic, not relying on Isar real library.

class FakePublicInstitutionStore implements PublicInstitutionStore {
  final Map<String, PublicInstitutionDto> byId = {};
  final Map<String, String> provinceVersions = {};
  final Set<(String, String)> subs = {};
  List<String> provinceOrder = [];
  int upsertCalls = 0;
  int upsertItemCount = 0;
  int deleteCalls = 0;
  List<String> lastUpsertCids = const [];

  app_store.Entity _entity(PublicInstitutionDto d) => d.toEntity();

  @override
  Future<void> upsertInstitutions(List<PublicInstitutionDto> items) async {
    upsertCalls++;
    upsertItemCount += items.length;
    lastUpsertCids = items.map((d) => d.cidNumber).toList(growable: false);
    for (final d in items) {
      byId[d.cidNumber] = d;
    }
  }

  @override
  Future<void> setProvinceOrder(List<String> provinces) async {
    provinceOrder = List.of(provinces);
  }

  @override
  Future<List<String>> listProvinces() async => provinceOrder.isNotEmpty
      ? List.of(provinceOrder)
      : byId.values.map((e) => e.provinceCode).toSet().toList();

  @override
  Future<List<String>> listCities(String provinceCode) async => byId.values
      .where((e) => e.provinceCode == provinceCode)
      .map((e) => e.cityCode)
      .where((c) => c.isNotEmpty)
      .toSet()
      .toList();

  @override
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) async => byId.values
      .where((e) => e.provinceCode == provinceCode && e.cityCode == cityCode)
      .map(_entity)
      .toList();

  @override
  Future<app_store.Entity?> getByCid(String cidNumber) async {
    final d = byId[cidNumber];
    return d == null ? null : _entity(d);
  }

  @override
  Future<List<app_store.Entity>> listByInstitutionCodes(
    Set<String> institutionCodes,
  ) async => byId.values
      .where((e) => institutionCodes.contains(e.orgCode))
      .map(_entity)
      .toList(growable: false);

  @override
  Future<List<app_store.Entity>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  ) async => byId.values
      .where(
        (e) =>
            e.provinceCode == provinceCode &&
            institutionCodes.contains(e.orgCode),
      )
      .map(_entity)
      .toList(growable: false);

  @override
  Future<List<app_store.Entity>> institutionsOfProvince(
    String provinceCode,
  ) async => byId.values
      .where((e) => e.provinceCode == provinceCode)
      .map(_entity)
      .toList(growable: false);

  @override
  Future<List<String>> cidsOfProvince(String provinceCode) async => byId.values
      .where((e) => e.provinceCode == provinceCode)
      .map((e) => e.cidNumber)
      .toList(growable: false);

  @override
  Future<void> deleteByCids(List<String> cids) async {
    deleteCalls++;
    for (final cid in cids) {
      byId.remove(cid);
    }
  }

  @override
  Future<int> institutionCount() async => byId.length;

  @override
  Future<String?> provinceVersion(String province) async =>
      provinceVersions[province];

  @override
  Future<void> setProvinceVersion(String province, String version) async {
    provinceVersions[province] = version;
  }

  @override
  Future<void> subscribe(String cidNumber, String peerCid) async {
    subs.add((cidNumber, peerCid));
  }

  @override
  Future<void> unsubscribe(String cidNumber, String peerCid) async {
    subs.remove((cidNumber, peerCid));
  }

  @override
  Future<bool> isSubscribed(String cidNumber, String peerCid) async =>
      subs.contains((cidNumber, peerCid));

  @override
  Future<List<app_store.Entity>> listSubscribed(String cidNumber) async {
    final out = <app_store.Entity>[];
    for (final key in subs) {
      if (key.$1 != cidNumber) continue;
      final cid = key.$2;
      final d = byId[cid];
      if (d != null) out.add(_entity(d));
    }
    return out;
  }
}

// 装配机构及行政区内存目录，支持导航和字典延迟就绪测试。 / Assembly mechanism and administrative region memory directory, support navigation and dictionary delay readiness test.

class _EmptyBundle extends AssetBundle {
  @override
  Future<ByteData> load(String key) async => throw UnimplementedError();
  @override
  Future<String> loadString(String key, {bool cache = true}) async =>
      throw Exception('no bundle');
}

/// 构造机构 seed DTO。行政区只带 code(行政区目录);[cityName] 仅供 harness 同步 / Construct mechanism seed DTO. Administrative regions only have code (administrative district directory); [cityName] only for harness synchronization
/// seed 字典(市名 join),不进机构记录。 / Seed dictionary (city name join), do not enter the institutional record.
PublicInstitutionDto seedDto(
  String cid, {
  required String provinceCode,
  required String cityCode,
  String? name,
  String code = 'ZF',
  String townCode = '',
}) => PublicInstitutionDto.fromJson(<String, dynamic>{
  'cid_number': cid,
  'full_name': name ?? '$cityCode$code机构',
  'short_name': name ?? '$cityCode$code机构',
  'full_name_zh': name ?? '$cityCode$code机构',
  'short_name_zh': name ?? '$cityCode$code机构',
  'full_name_en': 'Test $cityCode $code Institution',
  'short_name_en': 'Test $code',
  'province_code': provinceCode,
  'city_code': cityCode,
  'town_code': townCode,
  'institution_code': code,
  'account_count': 2,
});

/// 构造 seeded 仓库:省顺序(省 code)+ 机构 + 各省链快照版本戳+ / Construct seeded repository: provincial order (provincial code) + institution + provincial chain snapshot version stamp +
/// 行政区字典(市/镇名 join)。 / Dictionary of administrative districts (city/town name join).
///
/// [provinceOrder] 传省 code(如 ['ZS']);[cityNames] = `city_code -> 市名`, / [provinceOrder] Province code(such as ['ZS']);[cityNames] = `city_code -> city name`,
/// [townNames] = `"<city_code>|<town_code>" -> 镇名`,按需 seed 字典。 / [townNames] = `"<city_code>|<town_code>" -> Town Name`, on-demand seed dictionary.
Future<PublicInstitutionRepository> buildSeededRepo({
  required List<String> provinceOrder,
  required List<PublicInstitutionDto> institutions,
  Map<String, String>? subscriptions, // 公钥到CID的映射 / publicKey -> cid
  Map<String, String>?
  cityNames, // 省代码与市代码组合键到名称的映射 / "<pcode>|<ccode>" -> name
  Map<String, String>?
  townNames, // 省代码、市代码与镇代码组合键到名称的映射 / "<pcode>|<ccode>|<tcode>" -> name
}) async {
  final store = FakePublicInstitutionStore();
  final divisionStore = FakeAdminDivisionStore();
  await store.setProvinceOrder(provinceOrder);
  await store.upsertInstitutions(institutions);
  for (final p in provinceOrder) {
    await store.setProvinceVersion(p, 'seed');
  }
  // seed 市名字典。 / Seed city name dictionary.
  cityNames?.forEach((key, name) {
    final parts = key.split('|');
    divisionStore.seed(
      AdminDivisionDto(
        provinceCode: parts[0],
        cityCode: parts.length > 1 ? parts[1] : '',
        regionName: name,
      ),
    );
  });
  // seed 镇名字典。 / Seed town name dictionary.
  townNames?.forEach((key, name) {
    final parts = key.split('|');
    divisionStore.seed(
      AdminDivisionDto(
        provinceCode: parts[0],
        cityCode: parts.length > 1 ? parts[1] : '',
        townCode: parts.length > 2 ? parts[2] : '',
        regionName: name,
      ),
    );
  });
  if (subscriptions != null) {
    for (final entry in subscriptions.entries) {
      await store.subscribe(entry.key, entry.value);
    }
  }
  // 全部走内存 fake(含版本游标),ensureSynced 不触碰全局 Isar。 / All go memory fake (including version cursor), ensureSynced does not touch the global Isar.
  final divisionLoader = AdminDivisionBundleLoader(
    store: divisionStore,
    bundle: _EmptyBundle(),
    versionKv: FakeDataVersionKv(),
  );
  return PublicInstitutionRepository(
    store: store,
    divisionStore: divisionStore,
    loader: PublicInstitutionBundleLoader(
      store: store,
      bundle: _EmptyBundle(),
      divisionLoader: divisionLoader,
      versionKv: FakeDataVersionKv(),
    ),
  );
}

/// 测试用 repo:行政区字典「延迟就绪」——`ensureSynced` 等 [gate] 打开后才把市名 / Test repo: Administrative District Dictionary "Delayed Ready" - `ensureSynced` and so on [gate] After opening, the city name
/// seed 进字典 store(模拟首装时 4.2 万条字典还在灌库)。用于回归「灌库未完成→市名 / seed city names into the dictionary store, simulating an initial import of 42,000 dictionary entries still in progress. Regress the timing sequence in which incomplete import makes city names
/// 回退 code(001),同步完成后必须清脏缓存回刷成市名」的时序。 / fall back to code (001); when synchronization completes, invalidate the stale cache and refresh the display to show city names.
class LateDictRepo extends PublicInstitutionRepository {
  LateDictRepo({
    required super.store,
    required super.divisionStore,
    required super.loader,
    required this.gate,
    required this.lateCityNames,
    required FakeAdminDivisionStore divisionStoreRef,
  }) : _ds = divisionStoreRef;

  /// 字典灌库完成信号:打开前 `cityNameMap` 查空 → 市名回退 code。 / Dictionary library completion signal: before opening `cityNameMap` check empty → city name back code.
  final Future<void> gate;

  /// `<pcode>|<ccode>` 对应的市名在 [gate] 打开后写入。 / Seed city names keyed by `<pcode>|<ccode>` only after [gate] opens.
  final Map<String, String> lateCityNames;
  final FakeAdminDivisionStore _ds;

  @override
  Future<bool> ensureSynced() async {
    await gate;
    lateCityNames.forEach((key, name) {
      final parts = key.split('|');
      _ds.seed(
        AdminDivisionDto(
          provinceCode: parts[0],
          cityCode: parts.length > 1 ? parts[1] : '',
          regionName: name,
        ),
      );
    });
    return true;
  }
}

/// 构造「字典延迟就绪」仓库:机构先就绪、字典等 [gate] 打开才 seed。 / Construct "dictionary delayed readiness" repository: the institution is ready first, the dictionary, etc. [gate] is opened before seed.
Future<LateDictRepo> buildLateDictRepo({
  required List<String> provinceOrder,
  required List<PublicInstitutionDto> institutions,
  required Map<String, String> lateCityNames,
  required Future<void> gate,
}) async {
  final store = FakePublicInstitutionStore();
  final divisionStore = FakeAdminDivisionStore();
  await store.setProvinceOrder(provinceOrder);
  await store.upsertInstitutions(institutions);
  for (final p in provinceOrder) {
    await store.setProvinceVersion(p, 'seed');
  }
  final divisionLoader = AdminDivisionBundleLoader(
    store: divisionStore,
    bundle: _EmptyBundle(),
    versionKv: FakeDataVersionKv(),
  );
  return LateDictRepo(
    store: store,
    divisionStore: divisionStore,
    loader: PublicInstitutionBundleLoader(
      store: store,
      bundle: _EmptyBundle(),
      divisionLoader: divisionLoader,
      versionKv: FakeDataVersionKv(),
    ),
    gate: gate,
    lateCityNames: lateCityNames,
    divisionStoreRef: divisionStore,
  );
}
