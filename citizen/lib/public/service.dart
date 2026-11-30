// 公共机构查询及CID目录查找。 / Public institution query and CID directory search.

import 'package:citizen_storage/user.dart' as app_store show Entity;
import 'package:citizen_citizen/public/store.dart'
    show
        AdminDivisionStore,
        IsarAdminDivisionStore,
        IsarPublicInstitutionStore,
        PublicInstitutionStore;
import 'package:citizen_citizen/public/data.dart'
    show formatAreaPath, provinceDisplayNameByCode, provinceFullNameByCode;

import 'package:citizen_citizen/public/loader.dart'
    show PublicInstitutionBundleLoader;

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
