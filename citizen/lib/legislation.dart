// 管理法律读取、浏览、投票和结算流程。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:citizen_citizen/data.dart' show PalletRegistry;
import 'package:citizen_citizen/directory.dart'
    show PublicProvinceItem, publicProvinceItems;
import 'package:citizen_citizen/institution.dart'
    show
        Institution,
        InstitutionChainService,
        InstitutionDetailPage,
        InstitutionRepository,
        InstitutionRoleStorageCodec;
import 'package:citizen_citizen/proposal.dart'
    show ProposalQueryService, ProposalStatusBadge, ProposalVoteActions;
import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_storage/user.dart' as wallet_store show LawSnapshot;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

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

// 定义法律层级、地区、状态及章节条款和版本模型。 / Define the legal hierarchy, region, status and chapter terms and version model.

enum LawTier {
  constitution, // 0 宪法 / 0 Constitution
  national, // 1 国家 / 1 country
  provincial, // 2 省 / 2 provinces
  municipal; // 3 市 / 3 cities

  static LawTier fromIndex(int i) => switch (i) {
    0 => LawTier.constitution,
    1 => LawTier.national,
    2 => LawTier.provincial,
    3 => LawTier.municipal,
    _ => throw FormatException('未知法律层级: $i'),
  };

  int get index0 => index;

  String get label => switch (this) {
    LawTier.constitution => '宪法',
    LawTier.national => '国家',
    LawTier.provincial => '省',
    LawTier.municipal => '市',
  };
}

/// 法律地域：省码永久保留两位大写字母，市号为原省内三位编号的数值。 / Legal geography: The province code permanently retains two capital letters, and the city code is the value of the three-digit number in the original province.
/// 全国使用显式值，不将非法省码或市号回退为全国。 / The national use of explicit values does not return the illegal provincial code or city code to the whole country.
class LawRegion {
  const LawRegion({required this.provinceCode, required this.cityNumber});
  static const national = LawRegion(provinceCode: '', cityNumber: 0);
  final String provinceCode;
  final int cityNumber;

  factory LawRegion.fromCodes(LawTier tier, String province, String city) {
    if (tier == LawTier.constitution || tier == LawTier.national) {
      return national;
    }
    if (tier == LawTier.municipal && !RegExp(r'^[0-9]{3}$').hasMatch(city)) {
      throw const FormatException('法律市号必须沿用省内三位编号');
    }
    final region = LawRegion(
      provinceCode: province,
      cityNumber: tier == LawTier.municipal ? int.parse(city) : 0,
    );
    region.validate(tier);
    return region;
  }

  void validate(LawTier tier) {
    final nationwide = tier == LawTier.constitution || tier == LawTier.national;
    if (nationwide
        ? provinceCode.isNotEmpty || cityNumber != 0
        : !RegExp(r'^[A-Z]{2}$').hasMatch(provinceCode) ||
              cityNumber < 0 ||
              cityNumber > 999 ||
              (tier == LawTier.provincial && cityNumber != 0)) {
      throw const FormatException('法律地域与层级不符');
    }
  }
}

/// 法律状态(链端 LawStatus,1 字节)。 / Legal status (Chain-end LawStatus, 1 byte).
enum LawStatus {
  pending, // 0 通过待生效 / 0 Passed to take effect
  effective, // 1 生效 / 1 Take effect
  repealed; // 2 废止 / 2 Abolition

  static LawStatus fromIndex(int i) => switch (i) {
    0 => LawStatus.pending,
    1 => LawStatus.effective,
    2 => LawStatus.repealed,
    _ => throw FormatException('未知法律状态: $i'),
  };

  String get label => switch (this) {
    LawStatus.pending => '待生效',
    LawStatus.effective => '生效中',
    LawStatus.repealed => '已废止',
  };
}

/// 表决类型(链端 VoteType,1 字节枚举索引;立法与宪法协议 当前五类立法表决)。 / Voting type (chain-end VoteType, 1-byte enumeration index; legislative and constitutional agreement, current five types of legislative voting).
///
/// 教育属性编进 vote_type(常规教育/重要教育),不另设内容分类字段。阈值: / Educational attributes are compiled into vote_type (regular education/important education), and there is no separate content classification field. Threshlest:
/// 常规/常规教育 `>80%参与,≥60%赞成`;重要/重要教育 `>90%,≥70%`; / Regular and regular-education proposals require >80% participation and ≥60% approval; important and important-education proposals require >90% participation and ≥70% approval;
/// 特别 `全员,≥70%+强制公投(全国/省/市≥70%/≥70%)`。 / Special `All members, ≥70% + compulsory referendum (national/provincial/city ≥70%/≥70%)`.
enum VoteType {
  regular, // 0 常规案 / 0 routine case
  regularEducation, // 1 常规教育案 / 1 Regular education plan
  major, // 2 重要案 / 2 Important cases
  majorEducation, // 3 重要教育案 / 3 Important educational cases
  special; // 4 特别案 / 4 Special cases

  static VoteType fromIndex(int i) => switch (i) {
    0 => VoteType.regular,
    1 => VoteType.regularEducation,
    2 => VoteType.major,
    3 => VoteType.majorEducation,
    4 => VoteType.special,
    _ => throw FormatException('未知立法表决类型: $i'),
  };

  bool get isEducation =>
      this == VoteType.regularEducation || this == VoteType.majorEducation;

  String get label => switch (this) {
    VoteType.regular => '常规案',
    VoteType.regularEducation => '常规教育案',
    VoteType.major => '重要案',
    VoteType.majorEducation => '重要教育案',
    VoteType.special => '特别案',
  };
}

/// 条下的「款」。 / The "payment" under the article.
class LawClause {
  const LawClause({required this.number, required this.text, this.textEn});
  final int number;
  final String text;
  final String? textEn;
}

/// 条(全法唯一连续编号,用于不可修改条款比对 + 锚点)。 / Article (unique continuous number of the whole method, used for non-modification clause comparison + anchor point).
class LawArticle {
  const LawArticle({
    required this.number,
    required this.title,
    required this.body,
    required this.clauses,
    this.titleEn,
    this.bodyEn,
  });
  final int number;
  final String title;
  final String? titleEn;
  final String body;
  final String? bodyEn;
  final List<LawClause> clauses;
}

/// 节。 / Festival.
class LawSection {
  const LawSection({
    required this.number,
    required this.title,
    required this.articles,
    this.titleEn,
  });
  final int number;
  final String title;
  final String? titleEn;
  final List<LawArticle> articles;
}

/// 章。 / Chapter.
class LawChapter {
  const LawChapter({
    required this.number,
    required this.title,
    required this.sections,
    this.titleEn,
  });
  final int number;
  final String title;
  final String? titleEn;
  final List<LawSection> sections;
}

/// 法律主记录(链端 `law(law_id)` 返回)。 / Legal master record (chain end `law(law_id)` return).
class Law {
  const Law({
    required this.lawId,
    required this.tier,
    required this.region,
    required this.houses,
    required this.effectiveVersion,
    required this.latestVersion,
    required this.pendingVersion,
    required this.status,
  });
  final int lawId;
  final LawTier tier;

  /// 与链端 LawRegion 固定四字节布局对应，不把字母省码转成整数。 / Corresponding to the fixed four-byte layout of LawRegion at the chain end, the alphabetic provincial code is not converted into integers.
  final LawRegion region;

  /// 归属立法机构 CID 序列；宪法固定归属国家立法院，不等于修宪发起院。 / It belongs to the CID sequence of the legislative body; the Constitution is fixed to the National Legislative Yuan, which is not the same as the Initiator of the Constitutional Amendment.
  /// 机构码由 CID 解析，任何机构账户都不得替代机构身份。 / The institution code is parsed by CID, and no institution account shall replace the institution identity.
  final List<String> houses;

  /// 当前真正生效的版本。新法通过但未到生效时间时为空。 / The current version that is really effective. It is empty when the new law is passed but has not reached the effective time.
  final int? effectiveVersion;

  /// 已写入链上的最新版本。 / The latest version has been written on the chain.
  final int latestVersion;

  /// 已通过但未到生效时间的版本。 / The version that has been approved but has not reached the effective time.
  final int? pendingVersion;

  final LawStatus status;

  /// 公民端默认阅读版本:优先读生效版;新法尚无生效版时读待生效版。 / The default reading version of the citizen side: priority is given to reading the effective version; when there is no effective version of the new law, read the version to be effective.
  int? get readerVersion =>
      effectiveVersion ??
      pendingVersion ??
      (latestVersion > 0 ? latestVersion : null);
}

/// 法律某版本正文(链端 `law_version(law_id, version)` 返回)。 / The body of a certain version of the law (return to `law_version(law_id, version)` at the chain).
class LawVersion {
  const LawVersion({
    required this.lawId,
    required this.version,
    required this.title,
    required this.chapters,
    required this.contentHash,
    required this.voteType,
    required this.proposalId,
    required this.publishedAt,
    required this.effectiveAt,
    this.titleEn,
  });
  final int lawId;
  final int version;
  final String title;
  final String? titleEn;
  final List<LawChapter> chapters;

  /// blake2_256(SCALE chapters) hex(公投/签名绑定)。 / blake2_256(SCALE chapters) hex (refendum/signature binding).
  final String contentHash;
  final int voteType;

  /// 通过本版本所用的表决类型(5 类枚举)。 / Through the voting types used in this version (5 types of enumeration).
  VoteType get voteTypeEnum => VoteType.fromIndex(voteType);

  /// 创世宪法为 0。 / The creation constitution is 0.
  final BigInt proposalId;

  /// 链上时间戳(毫秒)。 / Time stamp on the chain (milliseconds).
  final int publishedAt;
  final int effectiveAt;
}

/// 法律版本展示标签(链端 `LawVersionLabels[(law_id, version)]`)。 / Legal version display label (chain end `LawVersionLabels[(law_id, version)]`).
class LawVersionLabel {
  const LawVersionLabel({required this.title, this.titleEn});

  /// 中文版本名,例如公民宪法 `version=1` 的“创世版”。 / The Chinese version name, such as the "Genesis Edition" of the Civil Constitution `version=1`.
  final String title;

  /// 英文版本名,例如 `Genesis Edition`。 / English version name, such as `Genesis Edition`.
  final String? titleEn;
}

/// 宪法不可修改条款 manifest(链端 ConstitutionImmutableManifest)。 / The Constitution cannot modify the clause manifest (chain-end ConstitutionImmutableManifest).
class ImmutableManifest {
  const ImmutableManifest({
    required this.articleNumbers,
    required this.articleHashes,
  });

  /// 不可修改的条号集合(链端固定 [1,2,3,17,19,24,34,42],立法与宪法协议 重排后基准)。 / Collection of non-modifying bar numbers (chain-end fixed [1,2,3,17,19,24,34,42], legislative and constitutional agreements after rearrangement benchmark).
  final List<int> articleNumbers;

  /// 与 [articleNumbers] 平行的条文 blake2_256 hex 数组。 / Article blake2_256 hex array parallel to [articleNumbers].
  final List<String> articleHashes;

  bool isImmutable(int articleNumber) => articleNumbers.contains(articleNumber);
}

// 严格解码法律Runtime API及存储返回的SCALE字节。 / Strictly decode the legal Runtime API and store the returned SCALE bytes.

/// 游标式 SCALE 读取器(内部)。 / Cursor-type SCALE reader (internal).
class _Scale {
  _Scale(this.data);
  final Uint8List data;
  int _i = 0;

  bool get isDone => _i == data.length;

  void requireDone() {
    if (!isDone) throw const FormatException('SCALE 数据存在尾随字节');
  }

  int u8() => data[_i++];

  int u16() => _unsigned(2);
  int u32() => _unsigned(4);
  int u64() => _unsigned(8);

  int _unsigned(int width) {
    final value = CitizenScale.readUnsigned(data, _i, width);
    _i += width;
    return value.toSigned(64).toInt();
  }

  int compact() {
    final (value, width) = CitizenScale.readCompact(data, _i);
    if (value > 0xffffffff) throw const FormatException('Compact 长度超出 u32');
    _i += width;
    return value;
  }

  Uint8List bytes(int n) {
    final b = data.sublist(_i, _i + n);
    _i += n;
    return b;
  }

  /// Compact(len)+len 字节 → UTF-8 字符串。 / Compact(len)+len byte → UTF-8 string.
  String boundedString() => utf8.decode(bytes(compact()));

  /// 链端统一 CidNumber：`BoundedVec<u8, 32>`。 / Chain unified CidNumber: `BoundedVec<u8, 32>`.
  String cidNumber() {
    final length = compact();
    if (length <= 0 || length > 32) {
      throw const FormatException('机构 CID 长度必须为 1..32 字节');
    }
    return utf8.decode(bytes(length));
  }

  /// N 裸字节 → 小写 hex(不含 0x)。 / N naked byte → small hex (excluding 0x).
  String hex(int n) =>
      bytes(n).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// `Option<T>`:1 tag 字节(0=None / 1=Some)。 / `Option<T>`:1 tag byte (0=None / 1=Some).
  T? option<T>(T Function() some) {
    final tag = u8();
    if (tag == 0) return null;
    if (tag == 1) return some();
    throw FormatException('Option tag 非法: $tag');
  }

  /// `Vec<T>` 和 `BoundedVec<T>` 均使用 Compact 长度前缀及各元素。 / Both types encode a compact length followed by the items.
  List<T> vec<T>(T Function() item) {
    final n = compact();
    return [for (var k = 0; k < n; k++) item()];
  }
}

/// 解 `Option<Vec<u8>>`(API 边界外层)→ 内层 SCALE 字节(None 返回 null)。 / Solve `Option<Vec<u8>>` (API boundary outer layer) → inner layer SCALE byte (None returns null).
Uint8List? decodeOptionBytes(Uint8List raw) {
  final s = _Scale(raw);
  final tag = s.u8();
  if (tag == 0) {
    s.requireDone();
    return null;
  }
  if (tag != 1) throw FormatException('Option tag 非法: $tag');
  final value = s.bytes(s.compact());
  s.requireDone();
  return value;
}

/// 解 `list_laws` 返回的 `Vec<u64>`。 / Solve the `Vec<u64>` returned by `list_laws`.
List<int> decodeLawIds(Uint8List raw) {
  final s = _Scale(raw);
  final ids = s.vec(s.u64);
  s.requireDone();
  return ids;
}

/// 固定两字节省码 + u16 LE 市号；全国四零字节与冻结宪法布局一致。 / Fixed two-character saving code + u16 LE city number; the national 40-byte layout is consistent with the frozen constitution.
Uint8List encodeLawRegion(LawTier tier, LawRegion region) {
  region.validate(tier);
  return Uint8List.fromList([
    if (region.provinceCode.isEmpty) ...[
      0,
      0,
    ] else
      ...region.provinceCode.codeUnits,
    ...CitizenScale.unsigned(BigInt.from(region.cityNumber), 2),
  ]);
}

/// 解 `Law`(内层字节,调用方先 [decodeOptionBytes] 拆 Option)。 / Solve `Law` (inner bytes, the caller first [decodeOptionBytes] removes Option).
Law decodeLaw(Uint8List raw) {
  final s = _Scale(raw);
  final lawId = s.u64();
  final tier = LawTier.fromIndex(s.u8());
  final province = [s.u8(), s.u8()];
  final region = LawRegion(
    provinceCode: province.every((byte) => byte == 0)
        ? ''
        : String.fromCharCodes(province),
    cityNumber: s.u16(),
  );
  region.validate(tier);
  final houses = s.vec(s.cidNumber);
  final effectiveVersion = s.option(s.u32);
  final latestVersion = s.u32();
  final pendingVersion = s.option(s.u32);
  final status = LawStatus.fromIndex(s.u8());
  s.requireDone();
  return Law(
    lawId: lawId,
    tier: tier,
    region: region,
    houses: houses,
    effectiveVersion: effectiveVersion,
    latestVersion: latestVersion,
    pendingVersion: pendingVersion,
    status: status,
  );
}

/// 解 `LawVersion`(内层字节)。 / Solve `LawVersion` (inner byte).
LawVersion decodeLawVersion(Uint8List raw) {
  final s = _Scale(raw);
  final lawId = s.u64();
  final version = s.u32();
  final title = s.boundedString();
  final titleEn = s.option(s.boundedString);
  final chapters = s.vec(() => _chapter(s));
  final contentHash = s.hex(32);
  final voteType = s.u8();
  final proposalId = CitizenScale.readUnsigned(s.data, s._i, 16);
  s._i += 16;
  final publishedAt = s.u64();
  final effectiveAt = s.u64();
  s.requireDone();
  return LawVersion(
    lawId: lawId,
    version: version,
    title: title,
    titleEn: titleEn,
    chapters: chapters,
    contentHash: contentHash,
    voteType: voteType,
    proposalId: proposalId,
    publishedAt: publishedAt,
    effectiveAt: effectiveAt,
  );
}

/// 解 `LawVersionLabel`(内层字节)。 / Solve `LawVersionLabel` (inner byte).
LawVersionLabel decodeLawVersionLabel(Uint8List raw) {
  final s = _Scale(raw);
  final title = s.boundedString();
  final titleEn = s.option(s.boundedString);
  s.requireDone();
  return LawVersionLabel(title: title, titleEn: titleEn);
}

/// 解 `ConstitutionImmutableManifest`(StorageValue 原始字节)。 / Solve `ConstitutionImmutableManifest` (StorageValue original byte).
ImmutableManifest decodeImmutableManifest(Uint8List raw) {
  final s = _Scale(raw);
  final numbers = s.vec(s.u32);
  final hashes = s.vec(() => s.hex(32));
  s.requireDone();
  return ImmutableManifest(articleNumbers: numbers, articleHashes: hashes);
}

LawChapter _chapter(_Scale s) {
  final number = s.u32();
  final title = s.boundedString();
  final titleEn = s.option(s.boundedString);
  final sections = s.vec(() => _section(s));
  return LawChapter(
    number: number,
    title: title,
    titleEn: titleEn,
    sections: sections,
  );
}

LawSection _section(_Scale s) {
  final number = s.u32();
  final title = s.boundedString();
  final titleEn = s.option(s.boundedString);
  final articles = s.vec(() => _article(s));
  return LawSection(
    number: number,
    title: title,
    titleEn: titleEn,
    articles: articles,
  );
}

LawArticle _article(_Scale s) {
  final number = s.u32();
  final title = s.boundedString();
  final titleEn = s.option(s.boundedString);
  final body = s.boundedString();
  final bodyEn = s.option(s.boundedString);
  final clauses = s.vec(() => _clause(s));
  return LawArticle(
    number: number,
    title: title,
    titleEn: titleEn,
    body: body,
    bodyEn: bodyEn,
    clauses: clauses,
  );
}

LawClause _clause(_Scale s) {
  final number = s.u32();
  final text = s.boundedString();
  final textEn = s.option(s.boundedString);
  return LawClause(number: number, text: text, textEn: textEn);
}

// 展示宪法和国家、省市立法机构目录及法律阅读入口。 / Display the constitution and the catalog of national, provincial and municipal legislative institutions and the legal reading portal.

/// 立法 tab 视图(机构界面整合)。 / Legislative tab view (institutional interface integration).
///
/// 固定顶部 5 卡(公民宪法整行 + 国家立法院/国家教委会 + 国家众议会/国家参议会) / Fixed top 5 cards (citizen's constitution + National Legislative Yuan/National Education Commission + National House of Representatives/National Senate)
/// +「省市立法机构」标签(不滚);下方省竖导航(去关注组)+ 选中省的 省立法院/省参议会/ / + "Provincial and Municipal Legislatures" tab (do not roll); provincial vertical navigation below (go to the follow group) + select the provincial Legislative Yuan/Provincial Council/
/// 省众议会 + 该省全部市立法会(按市代码 001、002… 升序)。机构卡 → 统一详情页; / Provincial Assembly + All Municipal Legislative Councils in the province (by city code 001, 002... ascending order). Institution card → unified details page;
/// 宪法卡 → 条款项阅读器。 / Constitution Card → Clause Reader.
class LegislationTab extends StatefulWidget {
  const LegislationTab({super.key, this.repository});

  final InstitutionRepository? repository;

  @override
  State<LegislationTab> createState() => _LegislationTabState();
}

/// 立法宪法 law_id 固定为 0。 / Legislative Constitution law_id is fixed at 0.
const int _kConstitutionLawId = 0;

// 国家级立法机构码(顶部卡)。 / National legislative body code (top card).
const String _codeNlg = 'NLG'; // 国家立法院 / National Legislative Yuan
const String _codeNed =
    'NED'; // 国家公民教育委员会 / National Civic Education Commission
const String _codeNrp = 'NRP'; // 国家众议会 / National Assembly
const String _codeNsn = 'NSN'; // 国家参议会 / National Councilors

/// 顶部卡图标 chip 规格(方案二·五色语义):圆角方形浅底 + 深色图标。 / Top card icon chip specification (plan two · five-color semantics): rounded square light bottom + dark icon.
class _CardIcon {
  const _CardIcon(this.icon, this.bg, this.fg);
  final IconData icon;
  final Color bg; // chip 底色(浅) / Chip background color (light)
  final Color fg; // 图标色(深) / Icon color (dark)
}

// 公民宪法卡:书本 + 翠绿。 / Citizen Constitution Card: Book + Emerald Green.
const _CardIcon _constitutionIcon = _CardIcon(
  Icons.menu_book,
  Color(0xFFE1F5EE),
  Color(0xFF0F6E56),
);

// 四院卡:机构码 → 图标 chip,颜色按机构固定(与展示位置解耦)。 / Four hospital cards: mechanism code → icon chip, the color is fixed according to the mechanism (decoupled from the display position).
const Map<String, _CardIcon> _nationalIcons = {
  _codeNlg: _CardIcon(
    Icons.account_balance,
    Color(0xFFFAEEDA),
    Color(0xFF854F0B),
  ),
  _codeNed: _CardIcon(Icons.school, Color(0xFFE6F1FB), Color(0xFF185FA5)),
  _codeNsn: _CardIcon(Icons.gavel, Color(0xFFEEEDFE), Color(0xFF3C3489)),
  _codeNrp: _CardIcon(Icons.groups, Color(0xFFEAF3DE), Color(0xFF3B6D11)),
};

// 省内立法机构码(省导航右侧内容),按展示顺序。 / Provincial legislative body code (content on the right side of the provincial navigation), in the order of display.
const List<String> _provinceCodeOrder = ['PLG', 'PSN', 'PRP', 'CLEG'];
const Set<String> _provinceCodes = {'PLG', 'PRP', 'PSN', 'CLEG'};

/// 省选中后的机构排序：先按 [_provinceCodeOrder]（省立法院→省参议会→省众议会→市立法会）， / Sorting of institutions after the provincial election: first press [_provinceCodeOrder] (provincial Legislative Yuan → Provincial Council → Provincial House of Representatives → Municipal Legislative Council),
/// 同码内（即各市立法会）按市代码 001、002… 升序；省三机构各单条，此键对其无影响。 / In the same code (that is, the legislative council of each city) in ascending order according to the city code 001, 002...; this key has no effect on each single of the three provincial institutions.
/// 抽成顶层函数以便单测。 / Extract it into a top-level function for single testing.
@visibleForTesting
List<Institution> sortProvinceLegislationRows(List<Institution> rows) {
  return [...rows]..sort((a, b) {
    final oa = _provinceCodeOrder.indexOf(a.orgCode);
    final ob = _provinceCodeOrder.indexOf(b.orgCode);
    if (oa != ob) return oa.compareTo(ob);
    return (int.tryParse(a.cityCode) ?? 0).compareTo(
      int.tryParse(b.cityCode) ?? 0,
    );
  });
}

class _LegislationTabState extends State<LegislationTab> {
  late final InstitutionRepository _repo =
      widget.repository ??
      InstitutionRepository(network: context.read<CitizenNetwork>());

  /// 国家级机构(code → Institution),缺失则该卡占位。 / National institution (code → Institution), if it is missing, the card will occupy the place.
  final Map<String, Institution> _national = {};

  List<PublicProvinceItem> _provinces = const [];
  String? _selectedProvince;
  List<Institution> _provinceContent = const [];
  bool _contentLoading = true;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    _provinces = publicProvinceItems();
    if (_provinces.isNotEmpty) {
      await _selectProvince(_provinces.first.code);
    } else {
      if (mounted) setState(() => _contentLoading = false);
    }
  }

  Future<void> _selectProvince(String provinceCode) async {
    setState(() {
      _selectedProvince = provinceCode;
      _contentLoading = true;
      _contentError = null;
    });
    try {
      await _repo.directory.ensureSynced();
      if (!mounted || _selectedProvince != provinceCode) return;
      try {
        final nationals = await _repo.listByCodes({
          _codeNlg,
          _codeNed,
          _codeNrp,
          _codeNsn,
        });
        if (!mounted || _selectedProvince != provinceCode) return;
        setState(() {
          _national
            ..clear()
            ..addEntries(nationals.map((inst) => MapEntry(inst.orgCode, inst)));
        });
      } on Object {
        // 国家机构读取失败不阻断省市目录；重试或切省时重新读取。 / A failed read of national institutions must not block provincial and municipal directories; reread on retry or when switching provinces.
      }
      final rows = await _repo.listByProvinceAndCodes(
        provinceCode,
        _provinceCodes,
      );
      final sorted = sortProvinceLegislationRows(rows);
      if (!mounted || _selectedProvince != provinceCode) return;
      setState(() {
        _provinceContent = sorted;
        _contentLoading = false;
      });
    } on Object {
      if (!mounted || _selectedProvince != provinceCode) return;
      setState(() {
        _contentLoading = false;
        _contentError = '立法机构读取失败，请重试';
      });
    }
  }

  void _openDetail(String cidNumber) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            InstitutionDetailPage(cidNumber: cidNumber, repository: _repo),
      ),
    );
  }

  void _openConstitution() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const LawReaderPage(lawId: _kConstitutionLawId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── 固定顶部(不滚)── / ── Fix the top (not roll) ──
            Padding(
              padding: const EdgeInsets.fromLTRB(
                16,
                AppLayout.citizenSubtabFirstRowTopInset,
                16,
                0,
              ),
              child: Column(
                children: [
                  SizedBox(
                    height: AppLayout.scaled(
                      context,
                      AppLayout.citizenSubtabFirstRowHeight,
                    ),
                    child: _constitutionCard(),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  Row(
                    children: [
                      Expanded(child: _nationalCard(_codeNlg, '国家立法院')),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Expanded(child: _nationalCard(_codeNed, '国家教委会')),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  Row(
                    children: [
                      Expanded(child: _nationalCard(_codeNsn, '国家参议会')),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Expanded(child: _nationalCard(_codeNrp, '国家众议会')),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 14)),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      Language.of(context).uiProvincialAndMunicipalLegislative,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 15),
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 6)),
                ],
              ),
            ),
            // ── 省导航 body(左省栏 + 右内容,各自滚)── / ── Provincial navigation body (left provincial column + right content, roll separately) ──
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _provinceRail(),
                  Expanded(child: _provinceContentView()),
                ],
              ),
            ),
          ],
        ),
        // 加载线只覆盖页面顶部，不得挤压首行卡片与导航栏的距离。 / The loading line only covers the top of the page, and the distance between the first line of the card and the navigation bar must not be squeezed.
        if (_contentLoading)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              key: const ValueKey('legislation-load-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          ),
      ],
    );
  }

  Widget _constitutionCard() {
    return InkWell(
      onTap: _openConstitution,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: Container(
        key: const ValueKey<String>('citizen-constitution-card'),
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.22)),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(12),
          vertical: AppLayout.scaledValue(12),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _iconChip(_constitutionIcon, size: AppLayout.scaledValue(38)),
                Icon(
                  Icons.chevron_right,
                  size: AppLayout.scaledValue(20),
                  color: AppTheme.textTertiary,
                ),
              ],
            ),
            Text(
              Language.of(context).uiCivilConstitution,
              key: const ValueKey<String>('citizen-constitution-title'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(18),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _nationalCard(String code, String fallbackLabel) {
    final inst = _national[code];
    final label = inst != null ? inst.shortName : fallbackLabel;
    final enabled = inst != null;
    final spec = _nationalIcons[code]!;
    return InkWell(
      onTap: enabled ? () => _openDetail(inst.cidNumber) : null,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
          border: Border.all(color: AppTheme.border),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(12),
          vertical: AppLayout.scaledValue(12),
        ),
        child: Row(
          children: [
            _iconChip(spec, size: AppLayout.scaledValue(34), enabled: enabled),
            SizedBox(width: AppLayout.scaledValue(10)),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  color: enabled ? AppTheme.textPrimary : AppTheme.textTertiary,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaledValue(18),
              color: AppTheme.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  /// 圆角方形图标 chip(方案二):浅底 + 深图标;禁用态转灰。 / Rounded square icon chip (Schem 2): shallow bottom + deep icon; disable the state to gray.
  Widget _iconChip(_CardIcon spec, {double size = 34, bool enabled = true}) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: enabled ? spec.bg : AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
      ),
      child: Icon(
        spec.icon,
        size: size * 0.52,
        color: enabled ? spec.fg : AppTheme.textTertiary,
      ),
    );
  }

  Widget _provinceRail() {
    return SizedBox(
      width: AppLayout.scaledValue(84),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
        itemCount: _provinces.length,
        itemBuilder: (context, i) {
          final p = _provinces[i];
          final active = p.code == _selectedProvince;
          return Padding(
            padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 4)),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
              onTap: () => _selectProvince(p.code),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  vertical: AppLayout.scaled(context, 11),
                  horizontal: AppLayout.scaled(context, 6),
                ),
                decoration: BoxDecoration(
                  color: active ? AppTheme.surfaceElevated : Colors.transparent,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: Text(
                  p.provinceDisplayName,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(active ? 16 : 15),
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? AppTheme.primary : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _provinceContentView() {
    if (_contentLoading) {
      return Center(
        child: Text(
          Language.of(context).uiReadingTheLegislature,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_contentError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _contentError!,
              style: const TextStyle(color: AppTheme.textTertiary),
            ),
            SizedBox(height: AppLayout.scaledValue(8)),
            TextButton(
              onPressed: _selectedProvince == null
                  ? null
                  : () => _selectProvince(_selectedProvince!),
              child: Text(Language.of(context).retry),
            ),
          ],
        ),
      );
    }
    if (_provinceContent.isEmpty) {
      return Center(
        child: Text(
          Language.of(context).uiThereIsCurrentlyNo1801,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            color: AppTheme.textTertiary,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(4, 0, 12, 12),
      itemCount: _provinceContent.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.divider),
      itemBuilder: (context, i) {
        final inst = _provinceContent[i];
        return ListTile(
          dense: true,
          title: Text(
            inst.shortName,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 14),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right,
            color: AppTheme.textTertiary,
            size: AppLayout.scaled(context, 20),
          ),
          onTap: () => _openDetail(inst.cidNumber),
        );
      },
    );
  }
}

// 按机构层级和地区查询法律列表，并复用已读版本进入阅读器。 / Query the legal list by institution level and region, and reuse the read version into the reader.

/// 某立法机构的法律列表(机构界面整合)——`list_laws(tier, region)`。 / A list of laws of a legislative body (institutional interface integration) - `list_laws(tier, region)`.
///
/// 由立法机构详情页「法律原文」入口进入;tier/region 由机构派生。 / Entered from the entrance of the "Original Legal Text" on the details page of the legislature; tier/region is derived from the institution.
/// 列表项标题取公民端默认阅读版本(同一 api 实例缓存,点进阅读器复用不重拉)。 / The title of the list item is taken from the default reading version of the citizen side (the same api instance cache, click into the reader for reuse without re-pull).
class LawListPage extends StatefulWidget {
  const LawListPage({
    super.key,
    required this.tier,
    required this.region,
    required this.title,
    this.api,
  });

  final LawTier tier;
  final LawRegion region;

  /// AppBar 标题(机构简称 + 「法律原文」)。 / AppBar title (abbreviation of the institution + "original legal text").
  final String title;
  final LegislationApi? api;

  @override
  State<LawListPage> createState() => _LawListPageState();
}

class _LawItem {
  const _LawItem({
    required this.lawId,
    required this.title,
    required this.status,
  });
  final int lawId;
  final String title;
  final LawStatus status;
}

class _LawListPageState extends State<LawListPage> {
  late final LegislationApi _api;
  bool _dependenciesReady = false;

  List<_LawItem> _items = const [];
  bool _loading = true;
  String? _error;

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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ids = await _api.listLaws(widget.tier, widget.region);
      final items = await Future.wait(
        ids.map((id) async {
          final law = await _api.law(id);
          if (law == null) return null;
          final versionId = law.readerVersion;
          final v = versionId == null
              ? null
              : await _api.lawVersion(id, versionId);
          return _LawItem(
            lawId: id,
            title: (v?.title.isNotEmpty ?? false) ? v!.title : '法律 #$id',
            status: law.status,
          );
        }),
      );
      if (!mounted) return;
      setState(() {
        _items = items.whereType<_LawItem>().toList(growable: false);
        _loading = false;
      });
    } on Object {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '法律列表读取失败，请检查网络后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(widget.title),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: Column(
        children: [
          if (_loading)
            LinearProgressIndicator(
              key: const ValueKey('law-list-load-progress'),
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
          Language.of(context).uiReadingLegalList,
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: AppLayout.scaledValue(44),
              color: AppTheme.textTertiary,
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Text(
              Language.of(context).uiThisAgencyHasNo,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      itemCount: _items.length,
      separatorBuilder: (_, _) => SizedBox(height: AppLayout.scaledValue(10)),
      itemBuilder: (context, i) => _lawCard(_items[i]),
    );
  }

  Widget _lawCard(_LawItem item) {
    final statusColor = switch (item.status) {
      LawStatus.effective => AppTheme.success,
      LawStatus.repealed => AppTheme.danger,
      LawStatus.pending => AppTheme.primary,
    };
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => LawReaderPage(lawId: item.lawId, api: _api),
          ),
        ),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaledValue(14),
            vertical: AppLayout.scaledValue(12),
          ),
          child: Row(
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: AppLayout.scaledValue(20),
                color: AppTheme.primary,
              ),
              SizedBox(width: AppLayout.scaledValue(12)),
              Expanded(
                child: Text(
                  item.title,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(14.5),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaledValue(8),
                  vertical: AppLayout.scaledValue(2),
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: Text(
                  item.status.label,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(11),
                    fontWeight: FontWeight.w600,
                    color: statusColor,
                  ),
                ),
              ),
              SizedBox(width: AppLayout.scaledValue(4)),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaledValue(20),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
                    child: Text(_showEn ? 'Retry' : Language.of(context).retry),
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

// 读取并严格解码立法提案、代表票据、公投和签署状态。 / Read and strictly decode legislative proposals, representative bills, referendums and signing status.

/// 立法投票阶段(链端 votingengine STAGE_LEG_*,Proposal.stage 字节)。 / Legislative voting stage (chain votingengine STAGE_LEG_*,Proposal.stage byte).
class LegStage {
  static const int representative =
      10; // 代表机构表决 / The representative body votes
  static const int referendum = 11; // 特别案公投 / Special case referendum
  static const int sign = 12; // 行政首长签署 / Signed by the chief executive
  static const int override_ = 13; // 三人会签 / Three people will sign.
  static const int guard =
      14; // 护宪大法官终审 / The final trial of the constitutional justice
}

/// 提案状态(VotingEngine.Proposals 第 3 字节)。 / Proposal status (VotingEngine.Proposals 3rd byte).
class LegProposalStatus {
  static const int voting = 0;
  static const int passed = 1;
  static const int rejected = 2;
}

/// 代表机构表决元数据（RepresentativeMetas 镜像）。 / Representative voting metadata (RepresentativeMetas mirror image).
class LegRepresentativeMeta {
  const LegRepresentativeMeta({
    required this.sequential,
    required this.bodies,
    required this.currentBody,
    required this.rule,
    required this.procedure,
  });

  final bool sequential;

  /// 按状态机顺序排列的代表机构岗位主体。 / The main body of the representative institution is arranged in the order of the state machine.
  final List<LegRepresentativeBody> bodies;
  final int currentBody;
  final int rule; // 0常规/1重要/2特别 / 0 regular/1 important/2 special
  final int
  procedure; // 0代表表决终局/1法律专属程序 / 0 representative voting final game/1 legal exclusive procedure
}

/// 代表机构表决路线中的完整岗位主体。 / The complete position subject in the voting route of the representative body.
class LegRepresentativeBody {
  const LegRepresentativeBody({
    required this.cidNumber,
    required this.roleCode,
  });

  final String cidNumber;
  final String roleCode;

  @override
  String toString() => '$cidNumber / $roleCode';
}

/// 法律专属元数据（LegislationMetas 镜像）。 / Legal exclusive metadata (LegislationMetas mirror image).
class LegislationMeta {
  const LegislationMeta({
    required this.executive,
    required this.overrideSigners,
    required this.needsGuard,
    required this.guard,
  });
  final LegRepresentativeBody? executive;
  final List<LegRepresentativeBody> overrideSigners;
  final bool needsGuard;
  final LegRepresentativeBody? guard;
}

/// 提案核心阶段/状态(VotingEngine.Proposals 头三字节)。 / The core stage/state of the proposal (VotingEngine.Proposals first three bytes).
class LegProposalState {
  const LegProposalState({
    required this.kind,
    required this.stage,
    required this.status,
  });
  final int kind;
  final int stage;
  final int status;
}

/// 立法投票查询服务：代表表决、法律程序、计票和签署账本分别读取。 / Legislative voting inquiry service: representative voting, legal procedures, vote counting and signing ledgers are read separately.
///
/// 代表元数据、法律元数据、各 tally 与签署记录集中在本服务， / Representing metadata, legal metadata, each tally and signing records are concentrated in this service,
/// 不借用 internal-vote 查询。核心 Proposal 阶段/状态读 / Don't borrow internal-vote query. Core Proposal Stage/Status Reading
/// VotingEngine.Proposals。
class LegislationVoteQueryService {
  LegislationVoteQueryService({
    CitizenSdk? chain,
    CitizenBlockRef? block,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<Uint8List?> Function(CitizenBlockRef block)? getSystemEvents,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef block)?
    getRuntimeContext,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
  }) : _block = block,
       _people = InstitutionChainService(
         chain: chain,
         getFinalizedHead: getFinalizedHead,
         getRuntimeContext: getRuntimeContext,
         getStorage: getStorage,
         getStorageBatch: getStorageBatch,
       ),
       _proposalQuery = ProposalQueryService(
         chain: chain,
         block: block,
         getFinalizedHead: getFinalizedHead,
         getStorage: getStorage,
         getSystemEvents: getSystemEvents,
         getRuntimeContext: getRuntimeContext,
         getStorageBatch: getStorageBatch,
       ),
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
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
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;

  final CitizenBlockRef? _block;
  final InstitutionChainService _people;
  final ProposalQueryService _proposalQuery;

  static const String _votePallet = 'LegislationVote';

  /// 钱包只通过同块有效双向绑定解析为人员CID，不从本地资格或历史账户反推。 / The wallet is only parsed into personnel CID through the valid two-way binding of the same block, and is not pushed back from the local qualification or historical account.
  Future<String?> fetchPersonCid(String accountId) async {
    final block = _block ?? await _getFinalizedHead();
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('人员绑定需要finalized块');
    }
    return _people.personCid(accountId, await _getRuntimeContext(block));
  }

  /// 核心提案阶段/状态(不存在返回 null)。 / Core proposal stage/status (return null does not exist).
  Future<LegProposalState?> fetchProposalState(BigInt proposalId) async {
    final proposal = await _proposalQuery.fetchProposalMeta(proposalId);
    if (proposal == null) return null;
    return LegProposalState(
      kind: proposal.kind,
      stage: proposal.stage,
      status: proposal.status,
    );
  }

  Future<LegRepresentativeMeta?> fetchRepresentativeMeta(
    BigInt proposalId,
  ) async {
    final data = await _readStorage('RepresentativeMetas', [proposalId]);
    if (data == null) return null;
    final result = _decodeRepresentativeMeta(data);
    if (result == null) throw const FormatException('RepresentativeMetas编码无效');
    return result;
  }

  Future<LegislationMeta?> fetchLegislationMeta(BigInt proposalId) async {
    final data = await _readStorage('LegislationMetas', [proposalId]);
    if (data == null) return null;
    final result = _decodeLegislationMeta(data);
    if (result == null) throw const FormatException('LegislationMetas编码无效');
    return result;
  }

  static LegRepresentativeMeta? debugDecodeRepresentativeMeta(Uint8List data) =>
      _decodeRepresentativeMeta(data);

  static LegislationMeta? debugDecodeLegislationMeta(Uint8List data) =>
      _decodeLegislationMeta(data);

  static LegRepresentativeMeta? _decodeRepresentativeMeta(Uint8List data) {
    try {
      final c = _Cursor(data);
      final routeVariant = c.u8();
      final bodies = switch (routeVariant) {
        0 => [c.representativeBody()],
        1 => c.vec(c.representativeBody),
        _ => throw const FormatException('未知代表机构路线'),
      };
      if (bodies.isEmpty || bodies.length > 4) return null;
      final currentBody = c.u32();
      final rule = c.u8();
      final procedure = c.u8();
      if (!c.isDone ||
          currentBody >= bodies.length ||
          rule > 2 ||
          procedure > 1) {
        return null;
      }
      return LegRepresentativeMeta(
        sequential: routeVariant == 1,
        bodies: List.unmodifiable(bodies),
        currentBody: currentBody,
        rule: rule,
        procedure: procedure,
      );
    } on Object {
      return null;
    }
  }

  static LegislationMeta? _decodeLegislationMeta(Uint8List data) {
    try {
      final c = _Cursor(data);
      LegRepresentativeBody? subject() {
        final tag = c.u8();
        if (tag == 0) return null;
        if (tag != 1) throw const FormatException('岗位主体Option无效');
        return c.representativeBody();
      }

      final executive = subject();
      final signers = c.vec(c.representativeBody, max: 3);
      final guardTag = c.u8();
      if (guardTag > 1) return null;
      final guard = subject();
      if (!c.isDone) return null;
      return LegislationMeta(
        executive: executive,
        overrideSigners: List.unmodifiable(signers),
        needsGuard: guardTag == 1,
        guard: guard,
      );
    } on Object {
      return null;
    }
  }

  /// 当前代表机构计票，按 body_index 独立保存。 / The current representative body counts votes and saves them independently according to body_index.
  Future<({int yes, int no})> fetchRepresentativeTally(
    BigInt proposalId,
    int bodyIndex,
  ) async {
    final data = await _readStorage('RepresentativeTallies', [
      proposalId,
      bodyIndex,
    ]);
    if (data == null) return (yes: 0, no: 0);
    if (data.length != 8) throw const FormatException('代表机构计票长度无效');
    return (yes: _u32(data, 0), no: _u32(data, 4));
  }

  /// 公投计票(VoteCountU64:yes u64 + no u64)。 / Vote count (VoteCountU64:yes u64 + no u64).
  Future<({int yes, int no})> fetchReferendumTally(BigInt proposalId) async {
    final data = await _readStorage('LegReferendumTally', [proposalId]);
    if (data == null) return (yes: 0, no: 0);
    if (data.length != 16) throw const FormatException('公投计票长度无效');
    return (yes: _u64(data, 0), no: _u64(data, 8));
  }

  /// 某钱包在指定代表机构岗位席位的投票。 / A certain wallet votes on the seat of the designated representative agency.
  Future<bool?> fetchRepresentativeVote(
    BigInt proposalId,
    int bodyIndex,
    String cidNumber,
    String voterRoleCode,
    String personCid,
  ) async {
    if (!InstitutionRoleStorageCodec.isPersonCid(personCid)) {
      throw const FormatException('机构票据必须使用人员CID');
    }
    final tupleKey = Uint8List.fromList([
      ...CitizenScale.unsigned(BigInt.from(bodyIndex), 4),
      ..._encodeBoundedText(cidNumber, 32, 'cid_number'),
      ..._encodeBoundedText(voterRoleCode, 64, 'voter_role_code'),
      ..._encodeBoundedText(personCid, 32, 'person_cid'),
    ]);
    final data = await _readStorage('RepresentativeVotesByTicket', [
      proposalId,
      (scale: tupleKey),
    ]);
    if (data == null) return null;
    if (data.length != 1 || data[0] > 1) {
      throw const FormatException('代表机构投票必须为SCALE bool');
    }
    return data[0] == 1;
  }

  Uint8List _encodeBoundedText(String value, int maxBytes, String field) {
    final bytes = utf8.encode(value.trim());
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw ArgumentError('$field 长度不合法');
    }
    return Uint8List.fromList([
      ...CitizenScale.compact(bytes.length),
      ...bytes,
    ]);
  }

  /// 三人会签记录(LegOverrideSigns:BoundedVec<(AccountId,bool)>)。 / Three-person signing record (LegOverrideSigns:BoundedVec<(AccountId,bool)>).
  Future<List<({String accountId, bool approve})>> fetchOverrideSigns(
    BigInt proposalId,
  ) {
    return _fetchSigns('LegOverrideSigns', proposalId);
  }

  /// 护宪大法官终审记录(LegGuardSigns:BoundedVec<(AccountId,bool)>)。 / The final trial record of the Constitutional Justice (LegGuardSigns:BoundedVec<(AccountId,bool)>).
  Future<List<({String accountId, bool approve})>> fetchGuardSigns(
    BigInt proposalId,
  ) {
    return _fetchSigns('LegGuardSigns', proposalId);
  }

  Future<List<({String accountId, bool approve})>> _fetchSigns(
    String storage,
    BigInt proposalId,
  ) async {
    final data = await _readStorage(storage, [proposalId]);
    if (data == null) return const [];
    try {
      final c = _Cursor(data);
      final signs = c.vec(() {
        final accountId = citizenAccountIdFromBytes(c.bytes(32));
        final approveTag = c.u8();
        if (approveTag > 1) throw const FormatException('签署 bool 非法');
        return (accountId: accountId, approve: approveTag == 1);
      }, max: storage == 'LegOverrideSigns' ? 3 : 7);
      if (!c.isDone ||
          signs.map((s) => s.accountId).toSet().length != signs.length) {
        throw const FormatException('签署记录重复或尾随字节');
      }
      return signs;
    } on Object {
      throw const FormatException('签署记录编码无效');
    }
  }

  Future<Uint8List?> _readStorage(String storage, List<Object> keys) async {
    final finalized = _block ?? await _getFinalizedHead();
    if (finalized.finality != CitizenBlockFinality.finalized) {
      throw StateError('立法查询需要finalized块');
    }
    final runtime = await _getRuntimeContext(finalized);
    return _getStorage(
      finalized,
      runtime.storageKey(_votePallet, storage, keys),
    );
  }

  int _u32(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 4).toInt();

  int _u64(Uint8List data, int offset) =>
      CitizenScale.readUnsigned(data, offset, 8).toInt();
}

/// 极简 SCALE 游标(本服务局部用)。 / Minimalist SCALE cursor (for partial use of this service).
class _Cursor {
  _Cursor(this.data);
  final Uint8List data;
  int _i = 0;

  bool get isDone => _i == data.length;

  int u8() => data[_i++];

  int u32() {
    final value = CitizenScale.readUnsigned(data, _i, 4);
    _i += 4;
    return value.toInt();
  }

  int compact() {
    final (value, width) = CitizenScale.readCompact(data, _i);
    if (width > 4) throw const FormatException('长度Compact超出范围');
    _i += width;
    return value;
  }

  Uint8List bytes(int n) {
    final b = data.sublist(_i, _i + n);
    _i += n;
    return b;
  }

  String cidNumber() {
    final length = compact();
    if (length <= 0 || length > 32) {
      throw const FormatException('机构 CID 长度必须为 1..32 字节');
    }
    return utf8.decode(bytes(length));
  }

  String roleCode() {
    final length = compact();
    if (length <= 0 || length > 64) {
      throw const FormatException('岗位码长度必须为 1..64 字节');
    }
    return utf8.decode(bytes(length));
  }

  LegRepresentativeBody representativeBody() =>
      LegRepresentativeBody(cidNumber: cidNumber(), roleCode: roleCode());

  List<T> vec<T>(T Function() item, {int max = 4}) {
    final n = compact();
    if (n > max) throw const FormatException('向量超过链端上限');
    return [for (var k = 0; k < n; k++) item()];
  }
}

// 编码立法表决和签署调用，经SDK执行并核对准确业务事件。 / Coding legislative voting and signing calls, executed by SDK and checking accurate business events.

/// 立法投票/签署提交服务(LegislationVote sub-pallet,pallet_index=26)。 / Legislative Voting/Signing Submission Service (LegislationVote sub-pallet, pallet_index=26).
///
/// 代表机构表决/行政签署/三人会签/护宪终审四个动作都是**纯 extrinsic** / The four actions of representative body voting/administrative signature/three-person meeting signing/constitutional protection final judgment are all **pure extrinsic**
/// (signer=origin=动作人本人,零 op_tag)，业务层只编码 RuntimeCall， / (Signer=origin=action person himself, zero op_tag), the business layer only codes RuntimeCall,
/// 交易准备、冷热签名和最终执行由 CitizenSDK 完成。提交后回读 legislation-vote storage 确认 / Transaction preparation, hot and cold signature and final execution are completed by CitizenSDK. After submission, read back legislation-vote storage confirmation
/// runtime 已记账,tx_hash 不代表已执行。特别案公投属于链端独立的公投流程。 / Runtime has been accounted for, and tx_hash does not mean that it has been executed. The referendum on special cases belongs to the independent referendum process of the chain end.
///
/// 代表机构表决额外携带 `voter_role_code`，调用参数由 SDK 按 Runtime metadata 编码。 / The representative body votes to carry an additional `voter_role_code`, and the call parameters are encoded by SDK according to Runtime metadata.
class LegislationVoteService {
  LegislationVoteService({
    CitizenSdk? chain,
    LegislationVoteQueryService Function(CitizenBlockRef? block)? voteQuery,
    ProposalQueryService Function(CitizenBlockRef? block)? eventQuery,
    CitizenSdk? transactions,
    CitizenCallBuilder? buildCall,
    Future<CitizenPreparedTransaction> Function(
      Uint8List sourceAccountId,
      Uint8List callData,
    )?
    prepareTransaction,
    Future<CitizenTransactionExecution> Function(String preparationId)?
    executePreparedTransaction,
    Future<void> Function(String executionId)?
    cancelPreparedTransactionExecution,
    Future<CitizenTransactionExecutionCompleted> Function(
      String executionId,
      String response,
    )?
    consumePreparedTransactionQrResponse,
  }) : _buildCall =
           buildCall ??
           transactions?.buildCall ??
           chain?.buildCall ??
           ((pallet, method, fields) => throw StateError('未配置buildCall')),
       _voteQuery =
           voteQuery ??
           ((block) => LegislationVoteQueryService(chain: chain, block: block)),
       _eventQuery =
           eventQuery ??
           ((block) => ProposalQueryService(chain: chain, block: block)),
       _query =
           (voteQuery ??
           ((block) =>
               LegislationVoteQueryService(chain: chain, block: block)))(null),
       _prepareTransaction =
           prepareTransaction ??
           transactions?.prepareTransaction ??
           ((Uint8List sourceAccountId, Uint8List callData) =>
               throw StateError('未配置prepareTransaction')),
       _executePreparedTransaction =
           executePreparedTransaction ??
           transactions?.executePreparedTransaction ??
           ((String preparationId) =>
               throw StateError('未配置executePreparedTransaction')),
       _cancelPreparedTransactionExecution =
           cancelPreparedTransactionExecution ??
           transactions?.cancelPreparedTransactionExecution ??
           ((String executionId) =>
               throw StateError('未配置cancelPreparedTransactionExecution')),
       _consumePreparedTransactionQrResponse =
           consumePreparedTransactionQrResponse ??
           transactions?.consumePreparedTransactionQrResponse ??
           ((String executionId, String response) =>
               throw StateError('未配置consumePreparedTransactionQrResponse'));
  final CitizenCallBuilder _buildCall;
  final Future<CitizenPreparedTransaction> Function(
    Uint8List sourceAccountId,
    Uint8List callData,
  )
  _prepareTransaction;
  final Future<CitizenTransactionExecution> Function(String preparationId)
  _executePreparedTransaction;
  final Future<void> Function(String executionId)
  _cancelPreparedTransactionExecution;
  final Future<CitizenTransactionExecutionCompleted> Function(
    String executionId,
    String response,
  )
  _consumePreparedTransactionQrResponse;

  final LegislationVoteQueryService Function(CitizenBlockRef? block) _voteQuery;
  final ProposalQueryService Function(CitizenBlockRef? block) _eventQuery;

  final LegislationVoteQueryService _query;

  /// LegislationVote在运行时中的模块索引。 / LegislationVote runtime pallet_index。
  static const int legislationVotePallet = PalletRegistry.legislationVotePallet;

  static const int callCastRepresentativeVote =
      PalletRegistry.castRepresentativeVoteCall;
  static const int callExecutiveSign = PalletRegistry.executiveSignCall;
  static const int callOverrideSign = PalletRegistry.overrideSignCall;
  static const int callGuardVote = PalletRegistry.guardVoteCall;

  // ──── 公开 API ──── / ──── Public API ────

  /// 当前代表机构表决；按机构岗位及人员CID记票，钱包只负责本次签名。 / At present, the representative body votes; according to the position and personnel of the institution, the wallet is only responsible for this signature.
  Future<({String txHash, int usedNonce, String blockHash})>
  castRepresentativeVote({
    required BigInt proposalId,
    required String voterRoleCode,
    required String personCid,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (!InstitutionRoleStorageCodec.isPersonCid(personCid)) {
      throw ArgumentError('代表机构票据必须使用人员CID');
    }
    final meta = await _query.fetchRepresentativeMeta(proposalId);
    if (meta == null) throw StateError('代表机构表决元数据不存在');
    final bodyIndex = meta.currentBody;
    if (meta.bodies[bodyIndex].roleCode != voterRoleCode) {
      throw ArgumentError('投票岗位与当前代表机构不一致');
    }
    final result = await _executeFinalized(
      callIndex: callCastRepresentativeVote,
      proposalId: proposalId,
      voterRoleCode: voterRoleCode,
      approve: approve,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmEvent(
      result.execution,
      proposalId,
      signerPublicKey,
      approve,
      'RepresentativeVoteCast',
      voterRoleCode: voterRoleCode,
      bodyIndex: bodyIndex,
    );
    final query = _voteQuery(result.execution.block);
    final vote = await query.fetchRepresentativeVote(
      proposalId,
      bodyIndex,
      meta.bodies[bodyIndex].cidNumber,
      voterRoleCode,
      personCid,
    );
    if (vote != null && vote != approve) throw StateError('执行块的代表投票方向不一致');
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  /// 行政首长(机构法定代表人)签署或否决。 / The chief executive (the legal representative of the institution) signs or rejects.
  Future<({String txHash, int usedNonce, String blockHash})> executiveSign({
    required BigInt proposalId,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final result = await _executeFinalized(
      callIndex: callExecutiveSign,
      proposalId: proposalId,
      approve: approve,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmEvent(
      result.execution,
      proposalId,
      signerPublicKey,
      approve,
      'LegislationExecutiveSigned',
    );
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  /// 三人会签(立法院院长 + 参议长 + 众议长)签署或否决。 / Three people will sign (President of the Legislative Yuan + Speaker of the House of Representatives + Speaker of the House of Representatives) to sign or veto.
  Future<({String txHash, int usedNonce, String blockHash})> overrideSign({
    required BigInt proposalId,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final result = await _executeFinalized(
      callIndex: callOverrideSign,
      proposalId: proposalId,
      approve: approve,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmEvent(
      result.execution,
      proposalId,
      signerPublicKey,
      approve,
      'LegislationOverrideSigned',
    );
    final signs = await _voteQuery(
      result.execution.block,
    ).fetchOverrideSigns(proposalId);
    final account = citizenAccountIdFromBytes(signerPublicKey);
    if (signs.any((s) => s.accountId == account && s.approve != approve)) {
      throw StateError('执行块签署记录与本次方向不一致');
    }
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  /// 护宪大法官终审表决(修宪)。 / The Constitutional Court Justice finally voted (constitutional amendment).
  Future<({String txHash, int usedNonce, String blockHash})> guardVote({
    required BigInt proposalId,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final result = await _executeFinalized(
      callIndex: callGuardVote,
      proposalId: proposalId,
      approve: approve,
      signerPublicKey: signerPublicKey,
      externalSigning: externalSigning,
    );
    await _confirmEvent(
      result.execution,
      proposalId,
      signerPublicKey,
      approve,
      'LegislationGuardVoted',
    );
    final signs = await _voteQuery(
      result.execution.block,
    ).fetchGuardSigns(proposalId);
    final account = citizenAccountIdFromBytes(signerPublicKey);
    if (signs.any((s) => s.accountId == account && s.approve != approve)) {
      throw StateError('执行块签署记录与本次方向不一致');
    }
    return (
      txHash: result.txHash,
      usedNonce: result.usedNonce,
      blockHash: result.execution.block.hash,
    );
  }

  static Future<Uint8List> buildCallData({
    required CitizenCallBuilder buildCall,
    required int callIndex,
    required BigInt proposalId,
    String? voterRoleCode,
    required bool approve,
  }) {
    final method = switch (callIndex) {
      callCastRepresentativeVote => 'cast_representative_vote',
      callExecutiveSign => 'executive_sign',
      callOverrideSign => 'override_sign',
      callGuardVote => 'guard_vote',
      _ => throw ArgumentError('未知立法投票调用'),
    };
    if (proposalId.isNegative) throw ArgumentError('proposal_id不得为负');
    final fields = <Object>[proposalId];
    if (callIndex == callCastRepresentativeVote) {
      final roleBytes = Uint8List.fromList(
        voterRoleCode == null ? const [] : utf8.encode(voterRoleCode),
      );
      if (voterRoleCode != voterRoleCode?.trim() ||
          roleBytes.isEmpty ||
          roleBytes.length > 64) {
        throw ArgumentError('代表机构表决必须提供 1..64 字节 voter_role_code');
      }
      fields.add(roleBytes);
    } else if (voterRoleCode != null) {
      throw ArgumentError('当前立法签署调用不得携带 voter_role_code');
    }
    fields.add(approve);
    return buildCall('LegislationVote', method, fields);
  }

  // ──── 内部:签名提交 ──── / ──── Internal: Signature Submission ────

  Future<({String txHash, int usedNonce, CitizenExecution execution})>
  _executeFinalized({
    required int callIndex,
    required BigInt proposalId,
    String? voterRoleCode,
    required bool approve,
    required Uint8List signerPublicKey,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    if (signerPublicKey.length != 32) throw ArgumentError('签名公钥必须为32字节');
    final callData = await buildCallData(
      buildCall: _buildCall,
      callIndex: callIndex,
      proposalId: proposalId,
      voterRoleCode: voterRoleCode,
      approve: approve,
    );
    final prepared = await _prepareTransaction(signerPublicKey, callData);
    final started = await _executePreparedTransaction(prepared.preparationId);
    final completed = await completeCitizenTransaction(
      started,
      requestResponse: externalSigning,
      consumeResponse: _consumePreparedTransactionQrResponse,
      cancelExecution: _cancelPreparedTransactionExecution,
    );
    if (completed == null) throw StateError('立法投票签名已取消');
    if (completed.resolution != CitizenTransactionResolution.finalizedSuccess ||
        completed.execution == null ||
        completed.execution!.status != CitizenExecutionStatus.success ||
        completed.execution!.block.finality != CitizenBlockFinality.finalized) {
      throw StateError(completed.poolRejectionReason ?? '立法投票交易执行失败');
    }
    return (
      txHash: '0x${_hexEncode(completed.transactionHash)}',
      usedNonce: prepared.nonce.toInt(),
      execution: completed.execution!,
    );
  }

  /// 只接受同块、同交易索引和完整业务字段匹配的事件，终态清账不能替代证明。 / Only events that match the same block, the same transaction index and the complete business field are accepted, and the final state of accounting cannot replace the certificate.
  Future<void> _confirmEvent(
    CitizenExecution execution,
    BigInt proposalId,
    Uint8List signer,
    bool approve,
    String name, {
    String? voterRoleCode,
    int? bodyIndex,
  }) async {
    final events = await _eventQuery(
      execution.block,
    ).fetchExecutionEvents(execution);
    final matches = events
        .where(
          (event) => event.pallet == 'LegislationVote' && event.name == name,
        )
        .toList();
    if (matches.length != 1) throw StateError('执行块缺少唯一的本次立法投票事件');
    final event = matches.single;
    final fields = event.fields as Map<String, Object?>;
    if (event.fieldUnsigned('proposal_id') != proposalId ||
        fields['approve'] != approve ||
        _hexEncode(event.fieldBytes('who')) != _hexEncode(signer) ||
        (voterRoleCode != null &&
            (utf8.decode(event.fieldBytes('voter_role_code')) !=
                    voterRoleCode ||
                bodyIndex == null ||
                event.fieldUnsigned('body_index') != BigInt.from(bodyIndex)))) {
      throw StateError('执行块立法投票事件与本次提案、签署人、岗位或方向不一致');
    }
  }

  // ──── 内部:编码工具 ──── / ──── Internal: Coding Tools ────

  static String _hexEncode(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

// 按当前立法阶段提供代表表决、签署、会签或护宪终审。 / Provide representative voting, signing, signing or constitutional protection final judgment according to the current legislative stage.

/// 立法提案表决页(LegislationVote sub-pallet)。 / Legislative proposal voting page (LegislationVote sub-pallet).
///
/// 按提案当前阶段渲染对应动作——代表机构表决 / 行政签署 / 三人会签 / / According to the current stage of the proposal, the corresponding action is rendered - the representative body vote / administrative signature / three-person signature /
/// 护宪终审,均为纯 extrinsic(signer=origin),走标准交易签名 + 冷钱包 QR。 / The final judgment of the constitutional protection is pure extrinsic (signer=origin), taking the standard transaction signature + cold wallet QR.
/// 特别案公投(referendum 阶段)走公民 CID 凭证流程(citizen 投票入口),本页只提示。 / The special case referendum (referendum stage) goes through the citizen CID voucher process (citizen voting entrance), this page only prompts.
/// 发起立法不在手机端(见 legislation_intro_page,类B)。 / Initiating legislation is not on the mobile terminal (see legislation_intro_page, Class B).
class LegislationVotePage extends StatefulWidget {
  const LegislationVotePage({
    super.key,
    required this.proposalId,
    required this.adminWallets,
    this.voteService,
    this.queryService,
  });

  final BigInt proposalId;

  /// 当前公民登录态下可用于签名的管理员钱包(由上层注入)。 / The administrator wallet that can be used for signature under the current citizen login state (injected by the upper layer).
  final List<CitizenWalletStateAccount> adminWallets;

  final LegislationVoteService? voteService;
  final LegislationVoteQueryService? queryService;

  @override
  State<LegislationVotePage> createState() => _LegislationVotePageState();
}

class _LegislationVotePageState extends State<LegislationVotePage> {
  late final LegislationVoteService _vote;
  late final LegislationVoteQueryService _query;
  bool _dependenciesReady = false;

  LegProposalState? _state;
  LegRepresentativeMeta? _representativeMeta;
  LegislationMeta? _legislationMeta;
  ({int yes, int no}) _representativeTally = (yes: 0, no: 0);
  ({int yes, int no}) _referendumTally = (yes: 0, no: 0);

  List<CitizenWalletStateAccount> _votableWallets = const [];
  Map<String, String> _personCids = const {};
  CitizenWalletStateAccount? _selectedWallet;
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.voteService != null && widget.queryService != null) {
      _vote = widget.voteService!;
      _query = widget.queryService!;
      _dependenciesReady = true;
      _load();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk>();
    _vote =
        widget.voteService ??
        LegislationVoteService(chain: sdk, transactions: sdk);
    _query = widget.queryService ?? LegislationVoteQueryService(chain: sdk);
    _dependenciesReady = true;
    _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner && mounted) setState(() => _loading = true);
    try {
      final state = await _query.fetchProposalState(widget.proposalId);
      final representativeMeta = await _query.fetchRepresentativeMeta(
        widget.proposalId,
      );
      final legislationMeta = await _query.fetchLegislationMeta(
        widget.proposalId,
      );
      final representativeTally = representativeMeta == null
          ? (yes: 0, no: 0)
          : await _query.fetchRepresentativeTally(
              widget.proposalId,
              representativeMeta.currentBody,
            );
      final refTally = representativeMeta?.rule == 2
          ? await _query.fetchReferendumTally(widget.proposalId)
          : (yes: 0, no: 0);

      // 代表机构阶段按 body_index 检查席位票据，其余阶段交由链端校验身份。 / The representative agency checks the seat tickets according to the body_index, and the rest of the stage is handed over to the chain terminal to verify the identity.
      final votable = <CitizenWalletStateAccount>[];
      final personCids = <String, String>{};
      if (state?.stage == LegStage.representative &&
          representativeMeta != null) {
        final body = representativeMeta.bodies[representativeMeta.currentBody];
        for (final w in widget.adminWallets) {
          final personCid = await _query.fetchPersonCid(
            _requireAccountId(w.accountId),
          );
          if (personCid == null) continue;
          personCids[w.accountId] = personCid;
          final voted = await _query.fetchRepresentativeVote(
            widget.proposalId,
            representativeMeta.currentBody,
            body.cidNumber,
            body.roleCode,
            personCid,
          );
          if (voted == null) votable.add(w);
        }
      } else {
        votable.addAll(widget.adminWallets);
      }

      if (!mounted) return;
      setState(() {
        _state = state;
        _personCids = Map.unmodifiable(personCids);
        _representativeMeta = representativeMeta;
        _legislationMeta = legislationMeta;
        _representativeTally = representativeTally;
        _referendumTally = refTally;
        _votableWallets = votable;
        _selectedWallet = votable.isNotEmpty ? votable.first : null;
        _loading = false;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '提案读取失败：$e';
        });
      }
    }
  }

  bool get _isVotingStage =>
      _state?.status == LegProposalStatus.voting &&
      _state?.stage != LegStage.referendum;

  bool get _canAct => _isVotingStage && !_submitting && _selectedWallet != null;

  Future<void> _act(bool approve) async {
    final wallet = _selectedWallet;
    final stage = _state?.stage;
    if (wallet == null || stage == null) return;
    setState(() => _submitting = true);
    try {
      final publicKeyBytes = citizenAccountIdBytes(wallet.accountId);
      final balance = await context.read<CitizenSdk>().getAccountBalance(
        wallet.accountId,
        forceRefresh: true,
      );
      if (balance.freeFen <= BigInt.zero) {
        throw StateError('当前钱包余额不足，无法支付链上手续费');
      }

      await _dispatch(
        stage: stage,
        approve: approve,
        publicKeyBytes: publicKeyBytes,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiSubmissionSuccessful)),
      );
      await _load(showSpinner: false);
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(context).uiSubmissionFailed((e).toString()),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _dispatch({
    required int stage,
    required bool approve,
    required Uint8List publicKeyBytes,
  }) {
    final common = (
      proposalId: widget.proposalId,
      approve: approve,
      signerPublicKey: Uint8List.fromList(publicKeyBytes),
    );
    Future<String?> externalSigning(
      CitizenTransactionExternalSigningPending pending,
    ) => showCitizenSdkQrResponse(
      context,
      request: pending.qrRequest,
      expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
    );
    switch (stage) {
      case LegStage.representative:
        final meta = _representativeMeta;
        final personCid =
            _personCids[citizenAccountIdFromBytes(publicKeyBytes)];
        if (meta == null || personCid == null) {
          return Future<void>.error(StateError('代表机构表决元数据不存在'));
        }
        return _vote.castRepresentativeVote(
          proposalId: common.proposalId,
          voterRoleCode: meta.bodies[meta.currentBody].roleCode,
          personCid: personCid,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.sign:
        return _vote.executiveSign(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.override_:
        return _vote.overrideSign(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      case LegStage.guard:
        return _vote.guardVote(
          proposalId: common.proposalId,
          approve: common.approve,
          signerPublicKey: common.signerPublicKey,
          externalSigning: externalSigning,
        );
      default:
        return Future<void>.error(StateError('当前阶段不支持本端操作'));
    }
  }

  int _qrAction(int stage) => switch (stage) {
    LegStage.representative => CitizenQrActions.legislationRepresentativeVote,
    LegStage.sign => CitizenQrActions.legislationExecutiveSign,
    LegStage.override_ => CitizenQrActions.legislationOverrideSign,
    LegStage.guard => CitizenQrActions.legislationGuardVote,
    _ => 0,
  };

  String _stageLabel(int stage) => switch (stage) {
    LegStage.representative => '代表机构表决',
    LegStage.referendum => '特别案公投',
    LegStage.sign => '行政首长签署',
    LegStage.override_ => '三人会签',
    LegStage.guard => '护宪大法官终审',
    _ => '未知阶段',
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(
          Language.of(
            context,
          ).uiLegislativeProposal((widget.proposalId).toString()),
        ),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: _buildBody(),
      bottomNavigationBar: _isVotingStage && _qrAction(_state!.stage) != 0
          ? ProposalVoteActions(
              votableWallets: _votableWallets,
              selectedWallet: _selectedWallet,
              submitting: _submitting,
              canVote: _canAct,
              allVoted: _votableWallets.isEmpty,
              onWalletChanged: (w) => setState(() => _selectedWallet = w),
              onVote: _act,
            )
          : null,
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final state = _state;
    if (_error != null || state == null) {
      return Center(
        child: Text(
          _error ?? Language.of(context).proposalNotFound,
          style: const TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    final representativeMeta = _representativeMeta;
    final legislationMeta = _legislationMeta;
    final isReferendum = state.stage == LegStage.referendum;
    return ListView(
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      children: [
        ProposalStatusBadge(
          status: state.status,
          proposalId: widget.proposalId,
        ),
        SizedBox(height: AppLayout.scaledValue(16)),
        _infoCard(state, representativeMeta, legislationMeta),
        SizedBox(height: AppLayout.scaledValue(12)),
        _tallyCard(isReferendum),
        if (isReferendum) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          _referendumNote(),
        ],
      ],
    );
  }

  Widget _infoCard(
    LegProposalState state,
    LegRepresentativeMeta? representativeMeta,
    LegislationMeta? legislationMeta,
  ) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _kv('当前阶段', _stageLabel(state.stage)),
            if (representativeMeta != null) ...[
              SizedBox(height: AppLayout.scaledValue(6)),
              _kv('表决规则', _representativeRuleLabel(representativeMeta.rule)),
              SizedBox(height: AppLayout.scaledValue(6)),
              _kv('代表机构', representativeMeta.bodies.join(' → ')),
              if (legislationMeta?.needsGuard == true) ...[
                SizedBox(height: AppLayout.scaledValue(6)),
                _kv('修宪', '通过后需护宪大法官终审'),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _tallyCard(bool isReferendum) {
    final t = isReferendum ? _referendumTally : _representativeTally;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              Language.of(context).uiCurrentVoteCount,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(15),
                fontWeight: FontWeight.w700,
                color: AppTheme.primary,
              ),
            ),
            Text(
              Language.of(
                context,
              ).uiVoteForVoteAgainst((t.yes).toString(), (t.no).toString()),
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _referendumNote() {
    return Container(
      padding: EdgeInsets.all(AppLayout.scaledValue(14)),
      decoration: BoxDecoration(
        color: AppTheme.info.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.info.withValues(alpha: 0.18)),
      ),
      child: Text(
        Language.of(context).uiSpecialCasesRequireA,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(13),
          height: 1.5,
          color: AppTheme.textSecondary,
        ),
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: AppLayout.scaledValue(72),
          child: Text(
            k,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              color: AppTheme.textTertiary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            v,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(13),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  static String _representativeRuleLabel(int rule) => switch (rule) {
    0 => '常规规则',
    1 => '重要规则',
    2 => '特别规则',
    _ => '未知',
  };

  // ──── 工具 ──── / ──── Tools ────

  String _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写 0x + 64 位十六进制');
    }
    return accountId;
  }
}
