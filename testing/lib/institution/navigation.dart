// 装配机构及行政区内存目录，支持导航和字典延迟就绪测试。 / Assembly mechanism and administrative region memory directory, support navigation and dictionary delay readiness test.

import 'package:citizen_citizen/public/loader.dart'
    show AdminDivisionBundleLoader, PublicInstitutionBundleLoader;
import 'package:citizen_citizen/public/data.dart'
    show AdminDivisionDto, PublicInstitutionDto;

import 'package:citizen_citizen/public/service.dart'
    show PublicInstitutionRepository;
import 'package:citizen_testing/institution/store.dart';
import 'package:flutter/services.dart';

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

  /// `"<pcode>|<ccode>" -> 市名`,在 [gate] 打开后才 seed(模拟字典刚灌完)。 / ``<pcode>|<ccode>" -> City name`, seed only after [gate] is opened (simulating the dictionary has just been filled).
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
