// 目录仓库、版本及Isar实现。 / Directory repository, version and Isar implementation.

import 'package:citizen_storage/user.dart'
    as app_store
    show Region, Version, Catalog, Entity, Province;
import 'package:citizen_citizen/public/data.dart'
    show AdminDivisionDto, PublicInstitutionDto;

import 'dart:convert';

import 'package:isar_community/isar.dart';
import 'package:citizen_storage/user.dart';

import 'package:citizen_storage/user.dart' as user_store show Follow;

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
