// 原立法服务接口。 / The original legislative service interface.

import 'package:citizen_storage/user.dart' as wallet_store show LawSnapshot;

import 'dart:typed_data';

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_citizen/legislation/data.dart'
    show
        ImmutableManifest,
        Law,
        LawRegion,
        LawTier,
        LawVersion,
        LawVersionLabel,
        decodeImmutableManifest,
        decodeLaw,
        decodeLawIds,
        decodeLawVersion,
        decodeLawVersionLabel,
        encodeLawRegion;

import 'package:citizen_storage/user.dart' hide Group;

// 通过SDK读取最终链法律、版本及不可修改条款清单。 / Read the final chain law, version and list of unmodifying clauses through SDK.

// LegislationApi 客户端(机构界面整合)——读链上法律 + 宪法不可修改条款 manifest。 / LegislationApi client (institutional interface integration) - read the law on the chain + the constitution cannot be modified clause manifest.
//
// `list_laws` 走 runtime API(state_call);`law/law_version` 与 / `list_laws` go runtime API(state_call);`law/law_version` and
// `ConstitutionImmutableManifest` 走 finalized storage 精确 key 读取。全部经 / `ConstitutionImmutableManifest` goes to finalized storage precise key reading. All scriptures
// `legislation_codec` 镜像解码。 / `legislation_codec` mirror decoding.

class LegislationApi {
  LegislationApi({
    CitizenSdk? chain,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List> Function(
      CitizenBlockRef block,
      String method,
      Uint8List arguments,
    )?
    callRuntimeApi,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
  }) : _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _callRuntimeApi =
           callRuntimeApi ??
           chain?.callRuntimeApi ??
           ((CitizenBlockRef block, String method, Uint8List arguments) =>
               throw StateError('未配置callRuntimeApi')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((block) => throw StateError('未配置getRuntimeContext')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<Uint8List> Function(
    CitizenBlockRef block,
    String method,
    Uint8List arguments,
  )
  _callRuntimeApi;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;

  // 会话内内存缓存(法律体量大、改动稀;同实例复用避免重拉,尤其宪法 219KB)。 / In-session memory cache (large legal volume and sparse changes; reuse with the same instance to avoid re-pull, especially the Constitution 219KB).
  // 本机持久快照只写 law；链上 finalized 仍是真源。 / The persistent snapshot of this machine only writes law; the finalized on the chain is still the true source.
  final Map<int, Law> _lawCache = {};
  final Map<String, LawVersion> _versionCache = {};
  final Map<String, LawVersionLabel> _versionLabelCache = {};
  ImmutableManifest? _manifestCache;

  /// 某层级+行政区范围下的全部 law_id(`list_laws(tier, region)`)。 / All law_id(`list_laws(tier, region)`) within a certain level + administrative region.
  Future<List<int>> listLaws(LawTier tier, LawRegion region) async {
    final finalized = await _getFinalizedHead();
    final raw = await _callRuntimeApi(
      finalized,
      'LegislationApi_list_laws',
      Uint8List.fromList([tier.index, ...encodeLawRegion(tier, region)]),
    );
    return decodeLawIds(raw);
  }

  /// 法律主记录(`law(law_id)`,不存在返回 null)。 / Legal master record (`law(law_id)`, no return null).
  Future<Law?> law(int lawId, {bool forceRefresh = false}) async {
    final cached = _lawCache[lawId];
    if (!forceRefresh && cached != null) return cached;
    final raw = await _readStorage('Laws', [lawId]);
    if (raw == null) return null;
    final law = decodeLaw(raw);
    _lawCache[lawId] = law;
    await _writeRaw(_lawKey(lawId), raw);
    return law;
  }

  /// 法律某版本正文(`law_version(law_id, version)`,不存在返回 null)。 / The body of a certain version of the law (`law_version(law_id, version)`, there is no return null).
  Future<LawVersion?> lawVersion(
    int lawId,
    int version, {
    bool forceRefresh = false,
  }) async {
    final key = '$lawId:$version';
    final cached = _versionCache[key];
    if (!forceRefresh && cached != null) return cached;
    final raw = await _readStorage('LawVersions', [lawId, version]);
    if (raw == null) return null;
    final v = decodeLawVersion(raw);
    _versionCache[key] = v;
    await _writeRaw(_versionKey(lawId, version), raw);
    return v;
  }

  /// 法律版本展示标签(`LawVersionLabels[(law_id, version)]`,不存在返回 null)。 / The legal version display label (`LawVersionLabels[(law_id, version)]`, there is no return null).
  Future<LawVersionLabel?> lawVersionLabel(
    int lawId,
    int version, {
    bool forceRefresh = false,
  }) async {
    final key = '$lawId:$version';
    final cached = _versionLabelCache[key];
    if (!forceRefresh && cached != null) return cached;
    final raw = await _readStorage('LawVersionLabels', [lawId, version]);
    if (raw == null) return null;
    final label = decodeLawVersionLabel(raw);
    _versionLabelCache[key] = label;
    await _writeRaw(_versionLabelKey(lawId, version), raw);
    return label;
  }

  /// 宪法不可修改条款 manifest(展示「不可修改条款」徽章用)。 / The manifest of the non-modifying clauses of the Constitution (for displaying the badge of "non-modifying clauses").
  Future<ImmutableManifest?> immutableManifest({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _manifestCache != null) return _manifestCache;
    final raw = await _readStorage('ConstitutionImmutableManifest');
    if (raw == null) return null;
    await _writeRaw(_manifestKey, raw);
    return _manifestCache = decodeImmutableManifest(raw);
  }

  /// 读取本机法律主记录快照；只作首屏展示,不得替代链上 finalized 真源。 / Read the snapshot of the local legal main record; only for the first screen display, and cannot replace the finalized source on the chain.
  Future<Law?> localLaw(int lawId) async {
    final raw = await _readRaw(_lawKey(lawId));
    if (raw == null) return null;
    try {
      final law = decodeLaw(raw);
      _lawCache[lawId] = law;
      return law;
    } on Object {
      return null;
    }
  }

  /// 读取本机法律版本正文快照；后台会用链上内容哈希核对是否更新。 / Read the snapshot of the text of the local legal version; the background will use the on-chain content hash to check whether it is updated.
  Future<LawVersion?> localLawVersion(int lawId, int version) async {
    final raw = await _readRaw(_versionKey(lawId, version));
    if (raw == null) return null;
    try {
      final v = decodeLawVersion(raw);
      _versionCache['$lawId:$version'] = v;
      return v;
    } on Object {
      return null;
    }
  }

  /// 读取本机版本标签快照；只作显示兜底,链上 finalized storage 仍是真源。 / Read the local version-label snapshot only as a display fallback; finalized on-chain storage remains the source of truth.
  Future<LawVersionLabel?> localLawVersionLabel(int lawId, int version) async {
    final raw = await _readRaw(_versionLabelKey(lawId, version));
    if (raw == null) return null;
    try {
      final label = decodeLawVersionLabel(raw);
      _versionLabelCache['$lawId:$version'] = label;
      return label;
    } on Object {
      return null;
    }
  }

  /// 读取本机不可修改条款清单快照。 / Read the snapshot of the non-modifying clause list of this machine.
  Future<ImmutableManifest?> localImmutableManifest() async {
    final raw = await _readRaw(_manifestKey);
    if (raw == null) return null;
    try {
      return _manifestCache = decodeImmutableManifest(raw);
    } on Object {
      return null;
    }
  }

  Future<Uint8List?> _readStorage(
    String item, [
    List<Object> keys = const [],
  ]) async {
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    return _getStorage(
      finalized,
      runtime.storageKey('Legislation', item, keys),
    );
  }

  String _hex(Uint8List b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  Uint8List _decodeHex(String hex) {
    final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
    return Uint8List.fromList([
      for (var i = 0; i + 1 < clean.length; i += 2)
        int.parse(clean.substring(i, i + 2), radix: 16),
    ]);
  }

  String _lawKey(int lawId) => 'legislation:law:$lawId';

  String _versionKey(int lawId, int version) =>
      'legislation:law_version:$lawId:$version';

  String _versionLabelKey(int lawId, int version) =>
      'legislation:law_version_label:$lawId:$version';

  static const String _manifestKey = 'legislation:constitution_manifest';

  Future<Uint8List?> _readRaw(String key) async {
    try {
      return await UserIsar.instance.read((isar) async {
        final row = await isar
            .collection<wallet_store.LawSnapshot>()
            .getByStateKey(key);
        final value = row?.stateHex;
        if (value == null || value.isEmpty) return null;
        return _decodeHex(value);
      });
    } on Object {
      return null;
    }
  }

  Future<void> _writeRaw(String key, Uint8List raw) async {
    try {
      await UserIsar.instance.writeTxn((isar) async {
        final stateHex = _hex(raw);
        final existing = await isar
            .collection<wallet_store.LawSnapshot>()
            .getByStateKey(key);
        if (existing?.stateHex == stateHex) return;
        final row = existing ?? (wallet_store.LawSnapshot()..stateKey = key);
        row.stateHex = stateHex;
        await isar.collection<wallet_store.LawSnapshot>().putByStateKey(row);
      });
    } on Object {
      // 本机快照写入失败不影响链上读取；下次进入最多回到首屏等待。 / The failure of the native snapshot writing does not affect the reading on the chain; the next time you enter, you can wait back to the first screen at most.
    }
  }
}
