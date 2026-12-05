// 机构链状态读取及仓库接口。 / Mechanism chain status reading and repository interface.

import 'package:citizen_sdk/citizen_sdk.dart';

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:citizen_citizen/institution/data.dart'
    show
        InstitutionProposalInfo,
        InstitutionCodeLabel,
        InstitutionAssignment,
        InstitutionIdentity,
        InstitutionPersonView,
        InstitutionRole,
        InstitutionRoleStatus,
        InstitutionRoster,
        Institution,
        kFixedGovernanceInstitutions,
        kNrc,
        kPrcs,
        kProvincialBanks,
        InstitutionInfo;
import 'package:citizen_citizen/institution/codec.dart'
    show InstitutionProposalCodec, InstitutionRoleStorageCodec;

import 'package:citizen_storage/user.dart' as app_store show Entity, Admin;

import 'package:citizen_citizen/public/data.dart'
    show formatAreaPath, provinceFullNameByCode;
import 'package:citizen_citizen/public/service.dart'
    show PublicInstitutionRepository;

// 按最终块读取机构人员任职及当前身份绑定，解码机构管理提案。 / Read the position of the institutional personnel and the current identity binding according to the final block, and decode the institutional management proposal.

/// 机构管理提案解码服务（公权/私权共用）。 / Institutional management proposal decoding service (public rights/private rights sharing).
///
/// 机构身份只能由 `cid_number` 表示；具体命名账户只是提案的 / The identity of the institution can only be represented by `cid_number`; the specific named account is only for the proposal.
/// `institution_account_id` 参数，不反向作为机构主键。 / The `institution_account_id` parameter is not reversed as the main key of the institution.
///
/// 任职人员投票一律走 `InternalVote::cast`（经 InternalVoteService），不在本服务。 / All employees vote through `InternalVote::cast` (via InternalVoteService), not in this service.
class InstitutionChainService {
  final CitizenNetwork? _network;

  /// 现行关闭账户动作，仍供机构管理调用方使用。 / The current account closure action is still available for the institutional management caller.
  static const actionClose = 2;

  InstitutionChainService({
    CitizenSdk? chain,
    CitizenNetwork? network,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef, Uint8List)? getStorage,
    Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>)?
    getStorageBatch,
    Future<List<Uint8List>> Function(
      CitizenBlockRef,
      Uint8List, {
      Uint8List? startKey,
      int limit,
    })?
    getStorageKeysPaged,
    Future<List<String>> Function(String)? getNameInstitutions,
  }) : _network = network ?? chain?.network,
       _head =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置最终块读取')),
       _runtime =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置metadata读取')),
       _storage =
           getStorage ??
           chain?.getStorage ??
           ((_, _) => throw StateError('未配置链存储读取')),
       _batch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((_, _) => throw StateError('未配置链批读')),
       _nameInstitutions = getNameInstitutions ?? app_store.Entity.nameSources,
       _keys =
           getStorageKeysPaged ??
           chain?.getStorageKeysPaged ??
           ((_, _, {Uint8List? startKey, int limit = 256}) =>
               throw StateError('未配置链键分页'));
  final Future<CitizenBlockRef> Function() _head;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef) _runtime;
  final Future<Uint8List?> Function(CitizenBlockRef, Uint8List) _storage;
  final Future<List<String>> Function(String) _nameInstitutions;
  final Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>)
  _batch;
  final Future<List<Uint8List>> Function(
    CitizenBlockRef,
    Uint8List, {
    Uint8List? startKey,
    int limit,
  })
  _keys;

  Future<CitizenRuntimeContext> finalizedRuntime() async {
    final block = await _head();
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('机构资格必须读取最终块');
    }
    return _runtime(block);
  }

  Future<InstitutionIdentity> _resolveIdentity(
    InstitutionIdentity identity,
    CitizenRuntimeContext runtime,
  ) async {
    if (identity.kind != null) return identity;
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    final rows = await _batch(runtime.block, [
      runtime.storageKey('PublicEntity', 'Institutions', [cid]),
      runtime.storageKey('PrivateEntity', 'Institutions', [cid]),
    ]);
    if (rows.length != 2 || (rows[0] == null) == (rows[1] == null)) {
      throw const FormatException('非法人机构所属公私权模块缺失或重复');
    }
    return InstitutionIdentity(
      cidNumber: identity.cidNumber,
      orgCode: identity.orgCode,
      kind: rows[0] != null ? 0 : 1,
      accountLabel: identity.accountLabel,
    );
  }

  /// 当前有效双向绑定与登记状态全部来自同一最终块；不消费本机激活记录。 / The current valid two-way binding and registration status are all from the same final block; do not consume the activation record of this machine.
  Future<String?> personCid(
    String accountId,
    CitizenRuntimeContext runtime,
  ) async {
    final raw = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'CidByAccountId', [
        citizenAccountIdBytes(accountId),
      ]),
    );
    if (raw == null) return null;
    final (length, offset) = CitizenScale.readCompact(raw, 0);
    if (offset + length != raw.length || length > 32) {
      throw const FormatException('人员反向绑定编码无效');
    }
    final cid = utf8.decode(raw.sublist(offset));
    if (!InstitutionRoleStorageCodec.isPersonCid(cid)) return null;
    final main = await personAccount(cid, runtime);
    if (main == null) return null;
    if (main == accountId) return cid;
    final backups = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'BackupAccountsByCid', [Uint8List.fromList(utf8.encode(cid))]),
    );
    if (backups == null) return null;
    if (backups.length != 64) throw const FormatException('人员副账户编码无效');
    final first = citizenAccountIdFromBytes(Uint8List.sublistView(backups, 0, 32));
    final second = citizenAccountIdFromBytes(Uint8List.sublistView(backups, 32));
    if ({main, first, second}.length != 3) throw const FormatException('人员绑定账户重复');
    return accountId == first || accountId == second ? cid : null;
  }

  /// 正向绑定、登记状态及钱包反向绑定必须同时有效。 / Forward binding, registration status and wallet reverse binding must be valid at the same time.
  Future<String?> personAccount(
    String personCid,
    CitizenRuntimeContext runtime,
  ) async {
    if (!InstitutionRoleStorageCodec.isPersonCid(personCid)) return null;
    final cid = Uint8List.fromList(utf8.encode(personCid));
    final entries = ['AccountIdByCid', 'BindingRevisionByCid', 'CidRegistry'];
    final rows = await _batch(runtime.block, [
      for (final entry in entries) runtime.storageKey('Identity', entry, [cid]),
    ]);
    if (rows.length != 3) throw const FormatException('人员绑定批读不完整');
    final account = rows[0], revision = rows[1], record = rows[2];
    if (account == null || revision == null || record == null) return null;
    if (account.length != 32 ||
        revision.length != 8 ||
        CitizenScale.readUnsigned(revision, 0, 8) == BigInt.zero) {
      throw const FormatException('人员绑定记录无效');
    }
    final decoded = runtime.decodeStorage('Identity', 'CidRegistry', record);
    if (decoded is! Map<String, dynamic> ||
        decoded['status'] is! Map ||
        (decoded['status'] as Map)['variant'] != 'Active') {
      return null;
    }
    final reverse = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'CidByAccountId', [account]),
    );
    if (reverse == null) return null;
    final (count, prefix) = CitizenScale.readCompact(reverse, 0);
    if (prefix + count != reverse.length ||
        utf8.decode(reverse.sublist(prefix)) != personCid) {
      return null;
    }
    return citizenAccountIdFromBytes(account);
  }

  /// 从机构岗位直接读取任职，不读取已删除的独立管理员名册。 / Read the position directly from the institutional position, and do not read the deleted independent administrator list.
  Future<List<InstitutionAssignment>> fetchAssignments(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async => (await _readAssignments(identity, at: at)).assignments;

  Future<
    ({List<InstitutionRole> roles, List<InstitutionAssignment> assignments})
  >
  _readAssignments(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async {
    final runtime = at ?? await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    final prefix = runtime.storageKey(identity.pallet, 'InstitutionRoles', [
      cid,
    ]);
    final keys = <Uint8List>[];
    Uint8List? start;
    while (true) {
      final page = await _keys(
        runtime.block,
        prefix,
        startKey: start,
        limit: 256,
      );
      if (page.isEmpty) break;
      for (final key in page) {
        if (key.length < prefix.length ||
            !_same(key.sublist(0, prefix.length), prefix) ||
            (keys.isNotEmpty && _compare(keys.last, key) >= 0)) {
          throw const FormatException('机构岗位分页键无效或重复');
        }
        keys.add(key);
      }
      if (page.length < 256) break;
      start = page.last;
    }
    final roles = <InstitutionRole>[];
    for (var offset = 0; offset < keys.length; offset += 100) {
      final slice = keys.sublist(offset, (offset + 100).clamp(0, keys.length));
      final values = await _batch(runtime.block, slice);
      if (values.length != slice.length) throw const FormatException('岗位批读不完整');
      for (var index = 0; index < values.length; index++) {
        final value = values[index];
        final role = value == null
            ? null
            : InstitutionRoleStorageCodec.decodeRole(value);
        if (role == null ||
            role.cidNumber != identity.cidNumber ||
            role.seats < 1 ||
            !_same(
              slice[index],
              runtime.storageKey(identity.pallet, 'InstitutionRoles', [
                cid,
                Uint8List.fromList(utf8.encode(role.roleCode)),
              ]),
            )) {
          throw const FormatException('岗位值与存储键不一致');
        }
        if (role.status == InstitutionRoleStatus.active) roles.add(role);
      }
    }
    final now = await _storage(
      runtime.block,
      runtime.storageKey('Timestamp', 'Now'),
    );
    if (now == null || now.length != 8) throw const FormatException('最终块时间无效');
    final day =
        CitizenScale.readUnsigned(now, 0, 8).toInt() ~/
        Duration.millisecondsPerDay;
    final assignments = <InstitutionAssignment>[];
    for (final role in roles) {
      final value = await _storage(
        runtime.block,
        runtime.storageKey(identity.pallet, 'InstitutionRoleAssignments', [
          cid,
          Uint8List.fromList(utf8.encode(role.roleCode)),
        ]),
      );
      if (value == null) continue;
      final decoded = InstitutionRoleStorageCodec.decodeAssignments(value);
      if (decoded == null || decoded.length > role.seats) {
        throw const FormatException('任职资料或席位数量无效');
      }
      for (final assignment in decoded) {
        if (assignment.cidNumber != identity.cidNumber ||
            assignment.roleCode != role.roleCode ||
            !InstitutionRoleStorageCodec.isPersonCid(
              assignment.personCid,
              private: identity.kind == 1,
            )) {
          throw const FormatException('任职人员类型或主体不一致');
        }
        final effective = assignment.withRole(role);
        if (effective.isEffectiveOnDay(day)) assignments.add(effective);
      }
    }
    return (roles: roles, assignments: assignments);
  }

  Future<List<InstitutionPersonView>> fetchPersonViews(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async => (await fetchRoster(identity, at: at)).persons;

  Future<InstitutionRoster> fetchRoster(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async {
    final runtime = at ?? await finalizedRuntime();
    final groups = <String, List<InstitutionAssignment>>{};
    final roster = await _readAssignments(identity, at: runtime);
    for (final assignment in roster.assignments) {
      groups.putIfAbsent(assignment.personCid, () => []).add(assignment);
    }
    final views = <InstitutionPersonView>[];
    for (final person in groups.entries) {
      final key = runtime.storageKey('Identity', 'CandidateIdentityByCid', [
        Uint8List.fromList(utf8.encode(person.key)),
      ]);
      final raw = await _storage(runtime.block, key);
      var profile = raw == null
          ? null
          : runtime.decodeStorage('Identity', 'CandidateIdentityByCid', raw);
      if (profile != null && profile is! Map<String, dynamic>) {
        throw const FormatException('人员姓名资料无效');
      }
      if (profile == null) {
        final sources = (await _nameInstitutions(person.key)).toSet();
        Map<String, dynamic>? found;
        for (final cid in sources) {
          for (final pallet in ['PublicEntity', 'PrivateEntity']) {
            final key = runtime.storageKey(pallet, 'Institutions', [
              Uint8List.fromList(utf8.encode(cid)),
            ]);
            final bytes = await _storage(runtime.block, key);
            if (bytes == null) continue;
            final info = runtime.decodeStorage(pallet, 'Institutions', bytes);
            if (info is! Map<String, dynamic>) {
              throw const FormatException('机构姓名来源无效');
            }
            final option = info['legal_representative'];
            if (option is Map && option['variant'] == 'None') continue;
            if (option is! Map ||
                option['variant'] != 'Some' ||
                option['fields'] is! List ||
                (option['fields'] as List).length != 1) {
              throw const FormatException('法代公开资料编码无效');
            }
            final representative = (option['fields'] as List).single;
            if (representative is! Map<String, dynamic>) {
              throw const FormatException('法代公开资料无效');
            }
            String text(dynamic value) {
              while (value is List &&
                  value.length == 1 &&
                  value.first is List) {
                value = value.first;
              }
              if (value is! List) throw const FormatException('法代公开字段无效');
              return utf8.decode(
                value.map((item) => int.parse(item as String)).toList(),
              );
            }

            if (text(representative['person_cid']) != person.key) continue;
            if (text(representative['family_name']).isEmpty ||
                text(representative['given_name']).isEmpty) {
              throw const FormatException('法代姓名不完整');
            }
            if (found != null &&
                (text(found['family_name']) !=
                        text(representative['family_name']) ||
                    text(found['given_name']) !=
                        text(representative['given_name']))) {
              throw const FormatException('同一人员公开姓名不一致');
            }
            found = representative;
          }
        }
        profile = found;
      }
      // SDK元数据解码保留BoundedVec的单字段包装，整数按十进制字符串交付。 / SDK metadata decoding retains the single-field packaging of BoundedVec, and integers are delivered according to decimal strings.
      String name(String field) {
        dynamic value = (profile as Map<String, dynamic>?)?[field];
        if (value == null) return '';
        while (value is List && value.length == 1 && value.first is List) {
          value = value.first;
        }
        if (value is! List) throw const FormatException('人员姓名编码无效');
        final bytes = <int>[];
        for (final item in value) {
          final byte = item is String ? int.tryParse(item) : null;
          if (byte == null || byte < 0 || byte > 255) {
            throw const FormatException('人员姓名字节无效');
          }
          bytes.add(byte);
        }
        return utf8.decode(bytes);
      }

      views.add(
        InstitutionPersonView(
          personCid: person.key,
          familyName: name('family_name'),
          givenName: name('given_name'),
          accountId: await personAccount(person.key, runtime),
          assignments: List.unmodifiable(person.value),
        ),
      );
    }
    return InstitutionRoster(
      roles: List.unmodifiable(roster.roles),
      persons: List.unmodifiable(views),
    );
  }

  Future<Map<String, List<InstitutionAssignment>>> walletAssignments(
    InstitutionIdentity identity,
    Iterable<String> accounts, {
    CitizenRuntimeContext? at,
  }) async {
    final local = accounts.toSet();
    final runtime = at ?? await finalizedRuntime();
    return {
      for (final view in await fetchPersonViews(identity, at: runtime))
        if (view.accountId != null && local.contains(view.accountId))
          view.accountId!: view.assignments,
    };
  }

  Future<int?> fetchThreshold(InstitutionIdentity identity) async {
    final runtime = await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final data = await _storage(
      runtime.block,
      runtime.storageKey(identity.pallet, 'InstitutionGovernanceThresholds', [
        Uint8List.fromList(utf8.encode(identity.cidNumber)),
      ]),
    );
    if (data == null) return null;
    if (data.length != 4) throw const FormatException('机构治理阈值无效');
    return CitizenScale.readUnsigned(data, 0, 4).toInt();
  }

  Future<Map<String, String>> fetchRoleNames(
    InstitutionIdentity identity,
    Iterable<String> codes, {
    CitizenRuntimeContext? at,
  }) async {
    final unique = codes.toSet().toList();
    if (unique.isEmpty) return const {};
    final runtime = at ?? await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final names = <String, String>{};
    for (var start = 0; start < unique.length; start += 100) {
      final group = unique.sublist(start, min(start + 100, unique.length));
      final rows = await _batch(runtime.block, [
        for (final code in group)
          runtime.storageKey(identity.pallet, 'InstitutionRoles', [
            Uint8List.fromList(utf8.encode(identity.cidNumber)),
            Uint8List.fromList(utf8.encode(code)),
          ]),
      ]);
      if (rows.length != group.length) throw const FormatException('岗位名称批读不完整');
      for (var index = 0; index < group.length; index++) {
        final code = group[index], data = rows[index];
        if (data == null) continue;
        final role = InstitutionRoleStorageCodec.decodeRole(data);
        if (role == null ||
            role.cidNumber != identity.cidNumber ||
            role.roleCode != code) {
          throw const FormatException('岗位名称资料无效');
        }
        names[code] = role.roleName;
      }
    }
    return names;
  }

  String _activationKey(InstitutionIdentity identity, String accountId) =>
      '${(_network ?? (throw StateError('未配置所属网络'))).genesisHash}/${identity.cidNumber}/$accountId';

  /// 本机激活记录按所属网络、机构和当前钱包匹配，实际提案沿用原业务处理。
  Future<Set<String>> activatedAccounts(
    InstitutionIdentity identity,
    Iterable<String> accounts,
  ) async {
    final keys = await app_store.Admin.load();
    return accounts
        .where((account) => keys.contains(_activationKey(identity, account)))
        .toSet();
  }

  /// 只在SDK签名成功后调用；激活仅写App本机记录，不发送节点请求或链上交易。
  Future<void> activate(InstitutionIdentity identity, String accountId) async {
    await app_store.Admin.activate(_activationKey(identity, accountId));
  }

  /// 编码本机激活使用的0x18账户控制证明，冷热签名继续归SDK原流程。
  Future<Uint8List> buildRoleAccessPayload({
    required InstitutionIdentity identity,
    required String accountId,
  }) async {
    // 非法人机构码不区分公私权，缺失分类时沿用现有机构资料读取。
    if (identity.kind == null) {
      identity = await _resolveIdentity(identity, await finalizedRuntime());
    }
    final random = Random.secure();
    return CitizenSdk.encodePayload(
      CitizenSigningPayload.roleAccess(
        cidNumber: identity.cidNumber,
        institutionCode: Uint8List.fromList(
          InstitutionCodeLabel.codeBytes(identity.orgCode),
        ),
        kind: identity.kind!,
        signerPublicKey: citizenAccountIdBytes(accountId),
        timestamp: BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000),
        nonce: Uint8List.fromList(
          List.generate(kBinaryNonceLength, (_) => random.nextInt(256)),
        ),
      ),
    );
  }

  static bool _same(List<int> a, List<int> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);
  static int _compare(List<int> a, List<int> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return a.length.compareTo(b.length);
  }

  /// 仅委托本包唯一的机构管理载荷解码器；未知或损坏内容不伪装为关闭。 / Only entrust the only institution of this package to manage the load decoder; unknown or damaged content is not disguised as off.
  InstitutionProposalInfo? decodeManageProposalData(
    BigInt proposalId,
    Uint8List raw,
  ) => InstitutionProposalCodec.decode(
    _network ?? (throw StateError("未提供所属网络")),
    proposalId,
    raw,
  );
}

// 从本地最终链目录构造统一机构，并附加创世固定账户。 / Construct a unified institution from the local final chain catalog, and add a Genesis fixed account.

// 统一机构仓库门面(机构界面整合)——finalized 链快照 + Isar 产出统一 [Institution]; / Unified institutional repository facade (institutional interface integration) - finalized chain snapshot + Isar output unification [Institution];
// 为创世治理机构附 china 固定账户。 / Attach a china fixed account to the creation governance institution.
//
//
// - 包装现有 [PublicInstitutionRepository](已是本地优先秒开的目录仓库),逐步替代 / - Package the existing [PublicInstitutionRepository] (which is already a local priority to open the directory repository), gradually replace
//   公权/治理两套并行数据源。 / Public power/governance two sets of parallel data sources.
// - 静态表只保留「创世固定账户来源」一职:china 固定账户 hex 不可派生, / - The static table only retains the function of "Genesis Fixed Account Source": China fixed account hex cannot be derived,
//   必须附到对应机构上;列表仍由目录决定。 / It must be attached to the corresponding institution; the list is still determined by the catalog.
// - 订阅、行政区所属地 join 等读路径直接复用底层 [directory],不另造。 / - Subscription, administrative region join and other reading paths are directly reused at the bottom [directory], without creating separately.

class InstitutionRepository {
  InstitutionRepository({
    required this.network,
    PublicInstitutionRepository? directory,
  }) : directory = directory ?? PublicInstitutionRepository();

  /// 底层目录仓库(订阅 / 行政区所属地 join / 后台同步 直接复用)。 / Bottom directory repository (subscription / administrative region join / background synchronization direct reuse).
  final PublicInstitutionRepository directory;
  final CitizenNetwork network;

  /// 创世治理机构按 cid_number 索引的静态账户项(构建一次)。 / The static account items indexed by cid_number of the Genesis governance agency (build once).
  /// 用途:① 取 china 固定账户附到统一机构上;② 发起提案/管理员页需要 `InstitutionInfo`。 / Purpose: 1 Take the china fixed account and attach it to the unified institution; 2 `InstitutionInfo` is required to initiate the proposal/administrator page.
  static final Map<String, InstitutionInfo> _governanceInfo = {
    for (final i in <InstitutionInfo>[
      ...kNrc,
      ...kPrcs,
      ...kProvincialBanks,
      ...kFixedGovernanceInstitutions,
    ])
      i.cidNumber: i,
  };

  /// 固定治理机构的静态账户项;非固定治理机构返回 null。 / Static account items of fixed governance institutions; non-fixed governance institutions return null.
  InstitutionInfo? governanceInfo(String cidNumber) =>
      _governanceInfo[cidNumber];

  /// 按 CID 号取统一机构(目录身份 + 固定治理档附 china 账户)。 / Take the unified institution according to the CID number (catalog identity + fixed governance file with china account).
  /// 目录未命中时,治理机构回退静态注册表,保证治理 tab 不丢机构(行为保持)。 / When the directory is not hit, the governance agency will return to the static registry to ensure that the governance tab does not lose the institution (behavior maintenance).
  Future<Institution?> getByCid(String cidNumber) async {
    final entity = await directory.getByCid(cidNumber);
    if (entity != null) return _toInstitution(entity);
    final gov = _governanceInfo[cidNumber];
    if (gov != null) return Institution.fromGovernanceInfo(network, gov);
    return null;
  }

  /// 某市机构列表(统一 Institution)。 / List of institutions in a city (unified Institution).
  Future<List<Institution>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) async {
    final rows = await directory.listInstitutionsByCity(provinceCode, cityCode);
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 按机构码集合取统一机构列表(治理/立法 tab 视图过滤入口,机构界面整合)。 / Take a unified list of institutions according to the collection of institutional codes (governance/legislation tab view filter entrance, institutional interface integration).
  Future<List<Institution>> listByCodes(Set<String> institutionCodes) async {
    final rows = await directory.listByInstitutionCodes(institutionCodes);
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 某省内按机构码集合取统一机构列表(立法 tab 省导航,机构界面整合)。 / A unified list of institutions in a province is collected according to the institutional code (legislative tab provincial navigation, institutional interface integration).
  Future<List<Institution>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  ) async {
    final rows = await directory.listByProvinceAndCodes(
      provinceCode,
      institutionCodes,
    );
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 某公民 CID 关注的机构列表（统一 Institution）。 / List of institutions that a citizen CID focuses on (unified Institution).
  Future<List<Institution>> listSubscribed(String cidNumber) async {
    final rows = await directory.listSubscribed(cidNumber);
    return rows.map(_toInstitution).toList(growable: false);
  }

  // ── 订阅(关注)passthrough ── / ── Subscribe (follow) passthrough ──
  Future<bool> isSubscribed(String cidNumber, String peerCid) =>
      directory.isSubscribed(cidNumber, peerCid);
  Future<void> subscribe(String cidNumber, String peerCid) =>
      directory.subscribe(cidNumber, peerCid);
  Future<void> unsubscribe(String cidNumber, String peerCid) =>
      directory.unsubscribe(cidNumber, peerCid);

  /// 机构所属地显示路径(详情页 所属地行;省名带"省"全名 + 字典市/镇名,行政区目录)。 / The location of the institution shows the path (detail page, the place and bank; the province name with the full name of "provincial" + dictionary city/town name, administrative directory).
  Future<String> institutionAreaPath(Institution inst) {
    return formatAreaPath(
      directory.divisionStore,
      provinceName: provinceFullNameByCode(inst.provinceCode),
      provinceCode: inst.provinceCode,
      cityCode: inst.cityCode,
      townCode: inst.townCode,
    );
  }

  Institution _toInstitution(app_store.Entity e) {
    final inst = Institution.fromPublicEntity(network, e);
    if (inst.isFixedGovernance) {
      final baked = _governanceInfo[inst.cidNumber]?.accounts;
      if (baked != null) return inst.withBuiltinAccounts(baked);
    }
    return inst;
  }
}
