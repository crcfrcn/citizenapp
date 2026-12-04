// 用户、目录、钱包及最终链快照存储。 / User, directory, wallet and final chain snapshot storage.

import 'dart:async';
import 'dart:convert';

import 'package:isar_community/isar.dart';
import 'package:citizen_sdk/citizen_sdk.dart'
    show citizenCc58FromAccountId, CitizenNetwork, CitizenStorageScope;
import 'package:citizen_system/security/storage.dart';
import 'package:citizen_storage/core.dart';
part 'user.g.dart';

// 保存用户、目录、资料、关注及钱包业务读模型，协调本库事务和生命周期。 / Save users, directories, data, concerns and wallet business reading models, and coordinate library transactions and lifecycle.

/// 行政区字典实体。 / Dictionary entity of administrative region.
///
/// 行政区属于全 App 通用目录，不是用户、广场、聊天或区块链事实。 / Administrative regions belong to the general directory of the whole App, not users, squares, chats or blockchain facts.
@Name('region')
@collection
class Region {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('province_code')
  @Index(
    composite: [CompositeIndex('cityCode'), CompositeIndex('townCode')],
    unique: true,
    replace: true,
  )
  late String provinceCode;
  @Name('city_code')
  String cityCode = '';
  @Name('town_code')
  String townCode = '';
  @Name('region_name')
  late String regionName;
}

/// 公权机构公开目录的本机缓存。 / The local cache of the public directory of public authorities.
///
/// 公开目录、关注关系与机构多签业务记录归统一 UserIsar，按各集合自然键隔离。 / The public directory, the relationship of concern and the multi-sign business records of the institution belong to the unified UserIsar, which is isolated by the natural key of each collection.
@Name('entity')
@collection
class Entity {
  /// 仅交付同一人员的公开机构候选键，姓名仍由调用方从当前链块读取。
  static Future<List<String>> nameSources(String personCid) =>
      UserIsar.instance.read((db) async {
        final rows = await db
            .collection<Entity>()
            .filter()
            .legalCidEqualTo(personCid)
            .findAll();
        return rows.map((row) => row.cidNumber).toList();
      });
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(unique: true, replace: true)
  late String cidNumber;

  @Name('full_name')
  late String fullName;
  @Name('short_name')
  late String shortName;
  @Name('full_name_zh')
  late String fullNameZh;
  @Name('short_name_zh')
  late String shortNameZh;
  @Name('full_name_en')
  late String fullNameEn;
  @Name('short_name_en')
  late String shortNameEn;
  @Name('cid_state')
  late String cidState;

  @Name('province_code')
  @Index()
  late String provinceCode;

  @Name('city_code')
  @Index()
  late String cityCode;

  @Name('town_code')
  String townCode = '';

  @Name('org_code')
  @Index()
  late String orgCode;

  @Name('parent_cid')
  String? parentCid;
  @Name('is_legal')
  bool? isLegal;
  @Name('family_name')
  String? familyName;
  @Name('given_name')
  String? givenName;
  @Name('legal_cid')
  String? legalCid;
  @Name('legal_account')
  String? legalAccount;
  @Name('account_count')
  late int accountCount;
  @Name('account_names')
  List<String> accountNames = const [];
}

/// 通用静态数据版本状态。 / General static data version status.
@Name('sync')
@collection
class Version {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('data_kind')
  @Index(unique: true, replace: true)
  late String dataKind;

  @Name('global_version')
  String? globalVersion;
  @Name('province_data')
  String? provinceData;
}

/// 公权机构目录的省级顺序。 / The provincial order of the directory of public authorities.
@Name('catalog')
@collection
class Catalog {
  @Name('id')
  Id rowId = 0;

  @Name('province_codes')
  List<String> provinceCodes = const [];
}

/// 单省公权机构目录同步版本。 / Synchronized version of the catalog of single-provincial public authority institutions.
@Name('province')
@collection
class Province {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('province_code')
  @Index(unique: true, replace: true)
  late String provinceCode;

  @Name('data_version')
  late String dataVersion;
}

/// 资料修改的跨进程恢复记录，完整字节与请求同事务保存，不保存会话凭据。 / A cross-process recovery record for profile updates; save the complete bytes in the same transaction as the request, without storing session credentials.
@Name('edit')
@collection
class Edit {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(unique: true)
  late String cidNumber;
  @Name('job_state')
  late String jobState;
  @Name('request_data')
  late String requestData;
  @Name('response_data')
  String? responseData;
  @Name('content_hash')
  late String contentHash;
  @Name('avatar_bytes')
  late List<byte> avatarBytes;
  @Name('banner_bytes')
  late List<byte> bannerBytes;
}

/// 按永久 CID 保存的公开资料；持久记录不按时间或数量淘汰。 / Public information saved by permanent CID; persistent records are not eliminated by time or quantity.
@Name('profile')
@collection
class Profile {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(unique: true, replace: true)
  late String cidNumber;

  @Name('profile_data')
  late String profileData;
}

/// 资料图片本体，与广场媒体分库；CID、用途及准确资料版本共同隔离。 / The ontology of data pictures is isolated from the square media sub-cubrary; CID, purpose and accurate data version are jointly isolated.
/// 头像和背景上限分别为512KiB和1536KiB，可在一条记录内原子保存完整字节。 / Avatar and background limits are 512KiB and 1536KiB respectively, allowing the complete bytes to be saved atomically in one record.
@Name('media')
@collection
class ProfileMedia {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(
    composite: [CompositeIndex('mediaRole'), CompositeIndex('profileAt')],
    unique: true,
  )
  late String cidNumber;

  @Name('media_role')
  late String mediaRole;
  @Name('object_key')
  late String objectKey;
  @Name('profile_at')
  late int profileAt;
  @Name('body_hash')
  late String bodyHash;
  @Name('media_bytes')
  late List<byte> mediaBytes;
}

/// 身份展示唯一快照；CID 供徽章读取，账户用于恢复完整身份及已验证未注册状态。 / The identity display is a unique snapshot; CID is for badge reading, and the account is used to restore the full identity and verified unregistered status.
///
/// 本行只服务离线展示，不能作为发布、投票或其它授权判断依据。 / The bank only serves offline display, and cannot be used as a basis for publication, voting or other authorization judgment.
@Name('identity')
@collection
class Identity {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index()
  late String cidNumber;

  /// 尚未完整验真的既有徽章没有账户归属，不能作为当前账户的完整身份。 / The existing badge that has not been fully verified has no account affiliation and cannot be used as the full identity of the current account.
  @Name('account_id')
  @Index()
  String? accountId;

  /// 无账户时只保存徽章级别；完整身份保存原布局，JSON null表示已验真未注册。 / When there is no account, only the badge level is saved; the original layout is saved for the complete identity. JSON null indicates that it has been verified and not registered.
  @Name('identity_data')
  String? identityData;

  @Name('updated_at')
  late int updatedAt;
}

/// CID 通讯录只有 changeVersion 一个版本；待发修改由 pendingAction 标记。 / There is only one version of changeVersion in the CID address book; pending modifications are marked by pendingAction.
@Name('contact')
@collection
class Contact {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('owner_cid')
  @Index(composite: [CompositeIndex('cidNumber')], unique: true, replace: true)
  late String ownerCidNumber;
  @Name('cid_number')
  late String cidNumber;
  @Name('contact_remark')
  String contactRemark = '';
  @Name('pending_action')
  String pendingAction = '';
  @Name('change_version')
  int changeVersion = 0;

  /// 云端删除事实；待发删除由签名批次与 pendingAction 记录。 / Delete facts in the cloud; pending deletion is recorded by signature batch and pendingAction.
  @Name('is_deleted')
  bool deleted = false;
  @Name('delete_batch')
  String deleteBatch = '';
}

/// 同批钱包授权只保存一份，与联系人待删状态在一个事务提交。 / Only one copy of the same batch of wallet authorization is saved, and the status of the contact to be deleted is submitted in the same transaction.
@Name('deletion')
@collection
class ContactDeleteBatch {
  Id id = Isar.autoIncrement;
  @Index(composite: [CompositeIndex('batchId')], unique: true, replace: true)
  @Name('owner_cid')
  late String ownerCid;
  @Name('batch_id')
  late String batchId;
  @Name('signed_data')
  late String signedData;
}

/// 当前CID的通知展示缓存；不承载会话凭据，不作为会员执行许可。 / The current CID notification display cache; does not carry session credentials, and does not perform licenses as a member.
@Name('notice')
@collection
class Notice {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(unique: true, replace: true)
  late String cidNumber;
  @Name('state_data')
  late String stateData;
  @Name('pending_data')
  String? pendingData;
  @Name('list_data')
  String? listData;
}

/// 管理员本机激活记录；不保存私钥、签名或节点访问状态。
@Name('admin')
@collection
class Admin {
  @Name('id')
  Id rowId = 0;
  @Name('body_data')
  String bodyData = '[]';

  static Set<String> _keys(String raw) {
    final value = jsonDecode(raw);
    if (value is! List || value.any((item) => item is! String)) {
      throw const FormatException('管理员本机激活记录无效');
    }
    return value.cast<String>().toSet();
  }

  static Future<Set<String>> load() => UserIsar.instance.read((db) async {
    final row = await db.collection<Admin>().get(0);
    return row == null ? <String>{} : _keys(row.bodyData);
  });

  static Future<void> activate(String key) =>
      UserIsar.instance.writeTxn((db) async {
        final row = await db.collection<Admin>().get(0) ?? Admin();
        final keys = _keys(row.bodyData)..add(key);
        row.bodyData = jsonEncode(keys.toList());
        await db.collection<Admin>().put(row);
      });

  /// 钱包删除完成后，只清理这些账户的本机激活记录。
  static Future<void> removeAccounts(Iterable<String> accountIds) async {
    final accounts = accountIds.toSet();
    if (accounts.isEmpty) return;
    await UserIsar.instance.writeTxn((db) async {
      final row = await db.collection<Admin>().get(0);
      if (row == null) return;
      final keys = _keys(row.bodyData);
      keys.removeWhere((key) => accounts.contains(key.split('/').last));
      row.bodyData = jsonEncode(keys.toList());
      await db.collection<Admin>().put(row);
    });
  }
}

/// 通用用户设置和 App 展示状态。 / General user settings and App display status.
///
/// 钱包排序、活动钱包、设备锁和安全失败计数不属于本行。 / Wallet sorting, active wallet, device lock and security failure count do not belong to this bank.
@Name('setting')
@collection
class Setting {
  @Name('id')
  Id rowId = 0;

  @Name('guide_seen')
  bool guideSeen = false;
  @Name('language_code')
  String? languageCode;
  @Name('chat_home')
  bool chatHome = false;
  @Name('council_order')
  List<String> councilOrder = const [];
  @Name('bank_order')
  List<String> bankOrder = const [];
  @Name('tab_order')
  List<String> squareTabOrder = const [];
}

/// 按订阅者永久 CID 隔离的公权机构关注关系。 / According to the subscriber's permanent CID, the public authorities pay attention to the relationship.
@Name('follow')
@collection
class Follow {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('peerCid')], unique: true)
  late String cidNumber;
  @Name('peer_cid')
  late String peerCid;
}

/// 账户余额展示快照；链上交易授权不得使用本行作为真源。 / Account balance display snapshot; on-chain transaction authorization shall not use this bank as the source.
@Name('balance')
@collection
class Balance {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('account_id')
  @Index(unique: true, replace: true)
  late String accountId;

  @Name('body_data')
  late String bodyData;
}

/// 个人多签账户的本机生命周期与详情快照。 / The local lifecycle and detailed snapshot of the personal multi-sign account.
@Name('group')
@collection
class Group {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('account_id')
  @Index(unique: true, replace: true)
  late String accountId;

  @Name('group_state')
  String? groupState;
  @Name('synced_at')
  int? syncedAt;
  @Name('detail_data')
  String? detailData;
}

/// 当前钱包执行个人多签反向发现的边界快照。 / The current wallet executes the boundary snapshot of the personal multi-sign reverse discovery.
@Name('scan')
@collection
class Scan {
  @Name('id')
  Id rowId = 0;

  @Name('wallet_hash')
  late String walletHash;
}

/// 链上治理提案列表的展示摘要。 / Display summary of the list of on-chain governance proposals.
@Name('summary')
@collection
class Summary {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  /// 提案 ID 的唯一无损十进制存储值。 / The unique lossless decimal storage value of the proposal ID.
  @Name('proposal_id')
  @Index()
  String? proposalIdText;

  @ignore
  BigInt get proposalId =>
      BigInt.parse(proposalIdText ?? (throw StateError('缺少提案 ID')));
  set proposalId(BigInt value) {
    if (value.isNegative || value.bitLength > 128) {
      throw ArgumentError('提案 ID 超出 u128');
    }
    proposalIdText = value.toString();
  }

  @Name('body_data')
  late String bodyData;
}

/// 按机构 CID 保存的链上治理提案索引。 / The index of on-chain governance proposals saved by institutional CID.
@Name('list')
@collection
class ProposalList {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(unique: true, replace: true)
  late String cidNumber;

  @Name('proposal_ids')
  List<String> proposalIdTexts = [];

  @ignore
  List<BigInt> get proposalIds => proposalIdTexts.map(BigInt.parse).toList();
  set proposalIds(List<BigInt> values) {
    if (values.any((id) => id.isNegative || id.bitLength > 128)) {
      throw ArgumentError('提案 ID 超出 u128');
    }
    proposalIdTexts = values.map((id) => id.toString()).toList();
  }

  @Name('synced_at')
  late int syncedAt;

  /// 公民提案流最后一批完整处理的最终块。机构索引不使用此字段。 / The final block of the last batch of complete processing of the citizen proposal flow. This field is not used in the institutional index.
  @Name('finalized_height')
  String? finalizedHeight;

  @Name('finalized_hash')
  String? finalizedHash;
}

/// 链上提案详情展示快照。 / Snapshot of the details of the proposal on the chain.
@Name('proposal')
@collection
class Proposal {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('proposal_kind')
  @Index()
  late String proposalKind;

  /// 提案 ID 的唯一无损十进制存储值。 / The unique lossless decimal storage value of the proposal ID.
  @Name('proposal_id')
  @Index()
  String? proposalIdText;

  @ignore
  BigInt get proposalId =>
      BigInt.parse(proposalIdText ?? (throw StateError('缺少提案 ID')));
  set proposalId(BigInt value) {
    if (value.isNegative || value.bitLength > 128) {
      throw ArgumentError('提案 ID 超出 u128');
    }
    proposalIdText = value.toString();
  }

  @Name('body_data')
  late String bodyData;
}

/// 宪法与立法链状态的原始快照。 / The original snapshot of the status of the constitutional and legislative chain.
@Name('law')
@collection
class LawSnapshot {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('state_key')
  @Index(unique: true, replace: true)
  late String stateKey;

  @Name('state_hex')
  late String stateHex;
}

/// 仅保存尚未完成的创作者关系登记目标，不保存链上交易证明或会员镜像。 / Only save the uncompleted creator relationship registration goals, and do not save the on-chain transaction certificate or member mirror image.
@Name('member')
@collection
class Member {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(composite: [CompositeIndex('stateKind')], unique: true, replace: true)
  late String cidNumber;
  @Name('state_kind')
  late String stateKind;
  @Name('body_data')
  late String bodyData;

  static Future<String?> readState(String cidNumber, String stateKind) =>
      UserIsar.instance.read(
        (db) async => (await db.members.getByCidNumberStateKind(
          cidNumber,
          stateKind,
        ))?.bodyData,
      );

  static Future<Map<String, int>> pendingCreators(String cid) async {
    final raw = await readState(cid, 'registration');
    if (raw == null) {
      return {};
    }
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.values.any((v) => v is! int || v < 0)) {
      throw const FormatException('登记待办无效');
    }
    return value.cast<String, int>();
  }

  static Future<void> pendCreator(String cid, String creator, int block) =>
      UserIsar.instance.writeTxn((db) async {
        final row =
            await db.members.getByCidNumberStateKind(cid, 'registration') ??
            (Member()
              ..cidNumber = cid
              ..stateKind = 'registration'
              ..bodyData = '{}');
        final value = (jsonDecode(row.bodyData) as Map<String, dynamic>);
        final old = value[creator] as int?;
        if (old != null && old >= block) {
          return;
        }
        value[creator] = block;
        row.bodyData = jsonEncode(value);
        await db.members.putByCidNumberStateKind(row);
      });
  static Future<void> finishCreator(String cid, String creator) =>
      UserIsar.instance.writeTxn((db) async {
        final row = await db.members.getByCidNumberStateKind(
          cid,
          'registration',
        );
        if (row == null) {
          return;
        }
        final value = jsonDecode(row.bodyData) as Map<String, dynamic>;
        if (!value.containsKey(creator)) {
          return;
        }
        value.remove(creator);
        if (value.isEmpty) {
          await db.members.delete(row.rowId);
        } else {
          row.bodyData = jsonEncode(value);
          await db.members.put(row);
        }
      });
}

/// 创作者展示快照；待确认计划直接引用member中的唯一交易证明。 / The creator shows a snapshot; the plan to be confirmed directly refers to the only transaction certificate in the member.
@Name('creator')
@collection
class Creator {
  static Future<Map<String, dynamic>?> readSummary(String cid) =>
      UserIsar.instance.read((db) async {
        final row = await db.creators.getByCidNumber(cid);
        return row == null
            ? null
            : (jsonDecode(row.bodyData) as Map<String, dynamic>);
      });
  static Future<void> saveSummary(
    String cid,
    Map<String, dynamic> value,
    bool Function() current,
  ) => UserIsar.instance.writeTxn((db) async {
    if (!current()) {
      return;
    }
    final encoded = jsonEncode(value);
    final row =
        await db.creators.getByCidNumber(cid) ?? (Creator()..cidNumber = cid);
    if (row.rowId != Isar.autoIncrement && row.bodyData == encoded) {
      return;
    }
    row.bodyData = encoded;
    if (!current()) {
      return;
    }
    await db.creators.putByCidNumber(row);
    if (!current()) {
      throw StateError('统计归属变化');
    }
  });
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(unique: true, replace: true)
  late String cidNumber;
  @Name('body_data')
  late String bodyData;
}

/// 用户创建的个人多签账户（本地持久化）。 / Personal multi-signature account created by user (local persistence).
@Name('account')
@collection
class Account {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  /// 个人多签规范 AccountId。 / Individual multi-sign specification AccountId.
  @Name('account_id')
  @Index(unique: true, replace: true)
  late String accountId;

  /// 个人多签账户名称。 / Personal multi-sign account name.
  @Name('account_name')
  late String accountName;

  /// 创建人账户 ID，小写 `0x` 加 64 位十六进制。 / Creator account ID, lowercase `0x` plus 64-digit hexadecimal.
  @Name('creator_account')
  late String creatorAccount;

  /// 添加时间戳（毫秒）。 / Add a timestamp (milliseconds).
  @Name('added_at')
  @Index()
  late int addedAt;

  /// true = 通过反向索引发现的(钱包账户作为 admin 命中);false = 本机创建/手动添加。 / True = found by reverse index (wallet account hit as admin); false = created/manually added.
  /// 反向校验只会删除 true 的 entity,false 的永不被自动清理。 / Reverse check will only delete the entity of true, and the false will never be automatically cleaned up.
  @Name('is_found')
  @Index()
  bool isFound = false;

  /// 本钱包持有的管理员 AccountId 列表(快照,UI 显示"我作为 N 位管理员之一参与")。 / List of administrator AccountId held by this wallet (snapshot, UI shows "I participate as one of the N administrators").
  /// 仅在 is_found=true 时填充;false 时空列表。 / Only fill in the is_found=true; false space-time list.
  @Name('admin_accounts')
  List<String> adminAccounts = const [];
}

/// 个人多签提案历史快照（本地持久化）。 / Personal multi-sign proposal history snapshot (local persistence).
///
/// 链上 votingengine 90 天后清理终态提案 (REJECTED/EXECUTED/EXECUTION_FAILED)， / On-chain votingengine clean up the final proposal after 90 days (REJECTED/EXECUTED/EXECUTION_FAILED),
/// citizenapp 端必须在本地永久保留历史，详情页提案列表才能在历史段始终可见。 / The citizenapp terminal must keep the history permanently locally, so that the list of proposals on the details page can always be visible in the history section.
///
/// 写入时机: / Timing of writing:
/// 1. 本机发起提案后(propose_create_personal / propose_transfer / propose_close) / 1. After this machine initiates the proposal (propose_create_personal / propose_transfer / propose_close)
/// 2. 详情页打开时同步链上活跃提案最新状态（upsert） / 2. When the details page is opened, the latest status of active proposals on the synchronous chain (upsert)
/// 3. 本机投票后刷新该提案的 status / yes_count / no_count / 3. Refresh the status of the proposal after voting on this machine / yes_count / no_count
@Name('action')
@collection
class Action {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  /// 个人多签规范 AccountId；复合索引键之一。 / Personal multi-sign specification AccountId; one of the composite index keys.
  @Name('account_id')
  @Index()
  late String accountId;

  /// 链上提案 ID。 / On-chain proposal ID.

  /// 提案 ID 的唯一无损十进制存储值。 / The unique lossless decimal storage value of the proposal ID.
  @Name('proposal_id')
  @Index()
  String? proposalIdText;

  @ignore
  BigInt get proposalId =>
      BigInt.parse(proposalIdText ?? (throw StateError('缺少提案 ID')));
  set proposalId(BigInt value) {
    if (value.isNegative || value.bitLength > 128) {
      throw ArgumentError('提案 ID 超出 u128');
    }
    proposalIdText = value.toString();
  }

  /// 提案动作:'create' / 'transfer' / 'close'。 / Proposal action: 'create' / 'transfer' / 'close'.
  @Name('action_kind')
  @Index()
  late String actionKind;

  /// 提案状态最新快照:'voting' / 'passed' / 'rejected' / 'executed' / 'execution_failed'。 / The latest snapshot of the proposal status: 'voting' / 'passed' / 'rejected' / 'executed' / 'execution_failed'.
  @Name('proposal_state')
  @Index()
  late String proposalState;

  /// 投票计数 yes(每次刷新链上状态时同步)。 / Vote count yes (synchronized every time the status on the chain is refreshed).
  @Name('yes_count')
  late int yesCount;

  /// 投票计数 no。 / Vote count no.
  @Name('no_count')
  late int noCount;

  /// 提案首次记录时间(本机发起或首次发现)。 / The first record time of the proposal (initiated or discovered for the first time).
  @Name('created_at')
  @Index()
  late int createdAt;

  /// 终态时间:rejected / executed / execution_failed 时写入;voting 期间为 null。 / End state time: written when rejected / executed / execution_failed; the voting period is null.
  @Name('final_at')
  int? finalAt;

  /// 业务快照(JSON 字符串):转账金额 / 关闭 beneficiary / 创建账户名等,便于扩展。 / Business snapshot (JSON string): transfer amount / close beneficiary / create account name, etc., easy to expand.
  @Name('snapshot_data')
  String? snapshotData;
}

/// 钱包业务流水进度；与该块的流水在同一事务内提交。 / Wallet business-history progress, committed in the same transaction as the history records for that block.
/// 账户导入时间和链身份共同隔离重导入、换链，不能复用另一代账户的进度。 / The account import time and chain identity are jointly isolated and re-imported and chained, and the progress of another generation of accounts cannot be reused.
@Name('cursor')
@collection
class WalletCursor {
  WalletCursor({this.eventVersion = 0});
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('account_id')
  @Index(unique: true, replace: true)
  late String accountId;

  @Name('created_at')
  late int createdAt;
  @Name('genesis_hash')
  late String genesisHash;
  @Name('start_block')
  late int startBlock;

  /// 事件解析版本；解析规则更新时只重新扫描原时间范围。 / Event parsing version; only rescan the original time range when parsing rules are updated.
  @Name('event_version')
  int eventVersion;

  /// 已完整处理的高度；初始化为 start_block - 1。 / The height that has been completely processed; initialized as start_block - 1.
  @Name('cursor_block')
  late int cursorBlock;
}

/// 本地钱包余额变化流水（持久化存储，去中心化设计，不依赖 CID 服务器）。 / Local wallet balance changes (persistent storage, decentralized design, not dependent on CID server).
@Name('entry')
@collection
class Entry {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  /// 充值订单复用交易表；服务来源与原订单号共同定位，不另存展示副本。 / Reuse the transaction form for top-up orders; the service source and the original order number are located together, and the display copy is not saved separately.
  @Name('service_origin')
  @Index(composite: [CompositeIndex('orderId')])
  String? serviceOrigin;
  @Name('order_id')
  String? orderId;

  /// 仅保存充值专用明细与原始付款凭据，共用列不重复作为可变状态保存。 / Only save the special details of recharge and the original payment credentials, and the shared column is not duplicated and saved as a variable state.
  @Name('order_data')
  String? orderData;

  /// 单条钱包流水唯一键。 / The only key of a single wallet.
  ///
  /// 提交记录以账户/交易哈希定位，事件以账户/区块哈希/事件序号定位。 / Submit records are located by account/transaction hash, and events are located by account/block hash/event serial number.
  /// Isar的id只作本机主键；SDK execution与call hash仍独立约束状态推进。 / Isar's id is only used as the main key of the machine; SDK execution and call hash are still independently constrained.
  /// 所属链账户 ID（小写 `0x` 加 64 位十六进制）。 / Affiliated chain account ID (in lowercase `0x` plus 64 digits hexadecimal).
  @Name('account_id')
  @Index()
  late String accountId;

  /// 业务类型：transfer / fee / reward / interest / issuance / burn / multisig_transfer / topup。 / Business type: transfer / fee / reward / interest / issuance / burn / multisig_transfer / topup.
  @Name('entry_kind')
  late String entryKind;

  /// 该钱包实际余额变化（分），带正负号；正数=增加，负数=减少。 / The actual balance change of the wallet (points), with positive and negative signs; positive number = increase, negative number = decrease.
  ///
  /// 未附加链上事件的本机提交先存 0，展示时按待核实处理。u128 使用十进制字符串。 / The local machine submission of non-chain events is deposited with 0 first, and it will be processed as pending verification when displayed. U128 Use decimal strings.
  @Name('amount_delta')
  late String amountDelta;

  /// 转账本金（分），不带正负号。 / Transfer the principal (points), without positive and negative numbers.
  @Name('transfer_amount')
  String? transferAmount;

  /// 有事件锚的手续费为已验证实扣（分）。无锚的既有本机费用只供预估展示。 / The handling fee with event anchor is verified and deducted (points). The cost of the existing machine without anchor is only for estimated display.
  @Name('fee_amount')
  String? feeAmount;

  /// 列表按真实收付款双方选择展示地址；净额含手续费，不能据此猜测地址角色。 / Select the displayed payment address from actual parties rather than the net balance delta.
  String? peerAddress(CitizenNetwork network) =>
      fromAddress == citizenCc58FromAccountId(network, accountId)
      ? toAddress
      : fromAddress;

  @Name('from_address')
  String? fromAddress;
  @Name('to_address')
  String? toAddress;

  /// 转账备注，来自 Onchain::TransferWithRemark 事件或本机提交草稿。 / Transfer notes, from Onchain::TransferWithRemark event or local submission draft.
  @Name('tx_note')
  String? txNote;

  /// 状态(最终确认块读取)：pending=已提交 / finalized=已确认 / failed=失败； / Status (final confirmation block reading): pending=submitted / finalized=confirmed / failed=failed;
  /// inBlock 为交易提交 watch 的临时进度态(豁免区)，非 finalized 流水终态。 / inBlock is the temporary progress state (exempt area) of the transaction submission watch, and the non-finalized running water terminal state.
  @Name('entry_state')
  late String entryState;

  /// 记录来源：local_submit / chain_event / resync。 / Record source: local_submit / chain_event / resync.
  @Name('entry_source')
  late String entrySource;

  /// 链上交易哈希。 / On-chain trading hash.
  @Name('tx_hash')
  String? txHash;

  /// CitizenSDK 为本机提交分配的唯一 execution 标识。 / CitizenSDK submits the unique execution identification assigned to this machine.
  /// 链上被动收入事件没有 SDK execution，因此为 null。 / The passive income event on the chain has no SDK execution, so it is null.
  @Name('execution_id')
  String? executionId;

  /// CitizenSDK 返回的 opaque RuntimeCall hash，只用于关联业务记录。 / The opaque RuntimeCall hash returned by CitizenSDK is only used to associate business records.
  @Name('call_hash')
  String? callHash;

  /// 链上区块号。 / Block number on the chain.
  @Name('block_number')
  int? blockNumber;

  /// 链上区块哈希。 / On-chain block hash.
  @Name('block_hash')
  String? blockHash;

  /// 区块内事件序号。 / The serial number of the event in the block.
  @Name('event_index')
  int? eventIndex;

  /// 事件所属 extrinsic 序号（如果 phase 为 ApplyExtrinsic）。 / The extrinsic serial number of the event (if the phase is ApplyExtrinsic).
  @Name('extrinsic_index')
  int? extrinsicIndex;

  /// 本地创建时间（毫秒时间戳）。 / Local creation time (millisecond timestamp).
  @Name('created_at')
  @Index()
  late int createdAt;

  /// 最终确认时间（毫秒时间戳）。 / Final confirmation time (millisecond timestamp).
  @Name('confirmed_at')
  int? confirmedAt;

  /// 失败原因。 / The reason for the failure.
  @Name('fail_reason')
  String? failReason;
}

enum _UserIsarLifecycle { active, closing, closed }

/// 数据库打开期间收到关闭请求时使用的内部终止信号。 / The internal termination signal used when receiving the shutdown request when the database is open.
class _UserOpeningCancelled implements Exception {
  const _UserOpeningCancelled([this.cleanupError]);

  final Object? cleanupError;
}

/// 资源 Zone 内的数据库打开结果。 / The database in the resource zone opens the result.
///
/// 物理打开必须脱离页面 fake-async Zone，但 Dart 不允许错误跨 error Zone 直接转交； / Physical opening must leave the page fake-async Zone, but Dart does not allow errors to be transferred directly across the error Zone;
/// 因此资源任务只返回不会失败的结果对象，再由每个业务调用方在自己的 Zone 内重抛。 / Therefore, the resource task only returns the result object that will not fail, and then each business caller re-throws it in its own Zone.
class _UserOpeningOutcome {
  const _UserOpeningOutcome._({
    required this.generation,
    required this.opened,
    required this.error,
    required this.stackTrace,
  });

  factory _UserOpeningOutcome.success({
    required int generation,
    required Isar opened,
  }) {
    return _UserOpeningOutcome._(
      generation: generation,
      opened: opened,
      error: null,
      stackTrace: null,
    );
  }

  factory _UserOpeningOutcome.failure({
    required int generation,
    required Object error,
    required StackTrace stackTrace,
  }) {
    return _UserOpeningOutcome._(
      generation: generation,
      opened: null,
      error: error,
      stackTrace: stackTrace,
    );
  }

  final int generation;
  final Isar? opened;
  final Object? error;
  final StackTrace? stackTrace;
}

/// 统一用户数据库外部消费者的生命周期凭证。 / The lifecycle credentials of external consumers in the unified user database.
///
/// Isar watcher 不经过 [UserIsar] 的读写队列，却会持续持有数据库句柄。消费者 / Isar watcher does not go through the read and write queue of [UserIsar], but will continue to hold the database handle. Consumer
/// 必须在创建任何异步数据库工作前同步登记本凭证，并且只在真实取消完成后释放；这样 / This certificate must be registered synchronously before creating any asynchronous database work, and only release it after the real cancellation is completed; so
/// 应用锁擦除才能先等待 watcher 退出，再关闭和删除数据库。 / Only after the application lock is erased can you wait for the watcher to exit, and then close and delete the database.
class IsarConsumerLease {
  IsarConsumerLease._(this._owner, this._id);

  final UserIsar _owner;
  final int _id;
  bool _released = false;

  /// 仅在消费者的取消 Future 已成功完成后调用；重复释放是幂等操作。 / Call only after the consumer's cancellation Future completes successfully; repeated releases are idempotent.
  void release() {
    if (_released) {
      return;
    }
    _owner._releaseConsumerLease(this);
    _released = true;
  }
}

class _IsarConsumerRegistration {
  _IsarConsumerRegistration({required this.lease, required this.cancel});

  final IsarConsumerLease lease;
  final Future<void> Function() cancel;
  Future<void>? _cancelInFlight;

  /// 同一消费者的并发取消请求共用一次调用；失败后保留登记并允许下一次擦除重试。 / Concurrent cancellation requests for the same consumer share one call; on failure, retain the registration and allow another wipe attempt to retry.
  Future<void> cancelSingleFlight() {
    final inFlight = _cancelInFlight;
    if (inFlight != null) {
      return inFlight;
    }

    late final Future<void> task;
    task = Future<void>.sync(cancel).whenComplete(() {
      if (identical(_cancelInFlight, task)) {
        _cancelInFlight = null;
      }
    });
    _cancelInFlight = task;
    return task;
  }
}

/// App 的统一用户业务数据库。 / The unified user business database of the App.
///
/// 公共目录、资料、设置、关注、交易、多签和提案共用唯一文件、schema 与生命周期。 / Public directory, information, settings, attention, transaction, multi-sign and proposal share unique files, schema and lifecycle.
/// 事务内只做本库操作；网络、SDK、密码学和文件处理必须先在事务外完成。 / Only the library operation is done in the transaction; network, SDK, cryptography and file processing must be completed outside the transaction first.
/// Social 与 Chat 保持各自独立的数据库与生命周期。 / Social and Chat maintain their own independent databases and lifecycles.
class UserIsar {
  UserIsar._();

  static final UserIsar instance = UserIsar._();

  static final Object _operationZoneKey = Object();

  Isar? _isar;
  Future<_UserOpeningOutcome>? _opening;
  Future<bool>? _deleteInFlight;
  Future<void>? _closing;
  Future<void> _operationTail = Future<void>.value();
  bool _operationActive = false;
  _UserIsarLifecycle _lifecycle = _UserIsarLifecycle.active;
  int _generation = 0;
  int _nextConsumerLeaseId = 0;
  final Map<int, _IsarConsumerRegistration> _consumerRegistrations =
      <int, _IsarConsumerRegistration>{};

  static const Duration _gracefulDrainTimeout = Duration(milliseconds: 250);
  static const Duration _consumerDrainTimeout = Duration(seconds: 2);
  static const Duration _openingSettleTimeout = Duration(seconds: 2);
  static const Duration _forcedDeleteTimeout = Duration(seconds: 2);

  static const List<Duration> _busyRetryDelays = [
    Duration(milliseconds: 80),
    Duration(milliseconds: 160),
    Duration(milliseconds: 320),
    Duration(milliseconds: 640),
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2400),
    Duration(milliseconds: 3600),
    Duration(milliseconds: 5000),
  ];

  /// 统一用户库的唯一 schema 清单；正常打开与终态擦除必须使用同一真源。 / The unique schema list of the unified user library; the same true source must be used for normal opening and final erasing.
  static const List<CollectionSchema<dynamic>> _schemas =
      <CollectionSchema<dynamic>>[
        RegionSchema,
        EntitySchema,
        VersionSchema,
        CatalogSchema,
        ProvinceSchema,
        ProfileSchema,
        EditSchema,
        ProfileMediaSchema,
        IdentitySchema,
        ChainStateSchema,
        ContactSchema,
        ContactDeleteBatchSchema,
        NoticeSchema,
        SettingSchema,
        AdminSchema,
        FollowSchema,
        BalanceSchema,
        GroupSchema,
        ScanSchema,
        SummarySchema,
        ProposalListSchema,
        ProposalSchema,
        LawSnapshotSchema,
        MemberSchema,
        CreatorSchema,
        AccountSchema,
        ActionSchema,
        EntrySchema,
        WalletCursorSchema,
      ];

  /// SDK余额按网络和存储空间隔离；社交资料继续使用同一用户数据库。
  Future<String?> readBalance(CitizenStorageScope scope, String accountId) =>
      read((isar) async {
        final row = await isar.collection<Balance>().getByAccountId(accountId);
        final balances = _balanceRecord(row?.bodyData)['chains'];
        final value = balances is Map ? balances[scope.value] : null;
        return value is Map ? jsonEncode(value) : null;
      });

  Future<void> writeBalance(
    CitizenStorageScope scope,
    String accountId,
    String? Function(String?) update,
  ) => _writeBalanceRecord(accountId, (record) {
    final current = record['chains'];
    final balances = current is Map<String, dynamic>
        ? current
        : <String, dynamic>{};
    final value = balances[scope.value];
    final body = update(value is Map ? jsonEncode(value) : null);
    if (body == null) {
      balances.remove(scope.value);
    } else {
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (data['scope'] != scope.value) throw StateError('余额缓存空间不匹配');
      balances[scope.value] = data;
    }
    if (balances.isEmpty) {
      record.remove('chains');
    } else {
      record['chains'] = balances;
    }
  });

  Future<BigInt?> readClearingBalance(String accountId, String wssUrl) =>
      read((isar) async {
        final row = await isar.collection<Balance>().getByAccountId(accountId);
        final balances = _balanceRecord(row?.bodyData)['clearing_balances'];
        final raw = balances is Map ? balances[wssUrl] : null;
        final value = raw is String ? BigInt.tryParse(raw) : null;
        return value != null && !value.isNegative ? value : null;
      });

  Future<void> writeClearingBalance(
    String accountId,
    String wssUrl,
    BigInt fen,
  ) => _writeBalanceRecord(accountId, (record) {
    final current = record['clearing_balances'];
    final balances = current is Map<String, dynamic>
        ? current
        : <String, dynamic>{};
    balances[wssUrl] = fen.toString();
    record['clearing_balances'] = balances;
  });

  Future<void> removeClearingBalances(String accountId) =>
      _writeBalanceRecord(accountId, (record) {
        record.remove('clearing_balances');
      });

  Future<void> _writeBalanceRecord(
    String accountId,
    void Function(Map<String, dynamic>) update,
  ) => writeTxn((isar) async {
    final rows = isar.collection<Balance>();
    final row = await rows.getByAccountId(accountId);
    final record = _balanceRecord(row?.bodyData);
    update(record);
    if (record.isEmpty) {
      if (row != null) {
        await rows.delete(row.rowId);
      }
    } else {
      await rows.putByAccountId(
        (row ?? (Balance()..accountId = accountId))
          ..bodyData = jsonEncode(record),
      );
    }
  });

  static Map<String, dynamic> _balanceRecord(String? body) {
    if (body == null) {
      return {};
    }
    try {
      final record = jsonDecode(body);
      return record is Map<String, dynamic> ? record : {};
    } on FormatException {
      return {};
    }
  }

  /// 给低优先级后台任务判断是否让路；前台读写仍应直接排队执行。 / Judge whether to give way to low-priority background tasks; front-end reading and writing should still be executed directly in line.
  bool get hasActiveOperation => _operationActive;

  /// 业务调度层用它识别 MDBX 短暂繁忙，并选择跳过低优先级后台任务。 / The business scheduling layer uses it to identify MDBX for a short time and choose to skip low-priority background tasks.
  bool isBusyError(Object error) => _isBusyError(error);

  /// 同步登记一个会跨越普通读写调用、持续持有 统一用户数据库的消费者。 / Synchronously register a consumer who will cross ordinary read and write calls and continuously hold a unified user database.
  ///
  /// 调用方必须先取得 lease，再开始 `db()`、创建 watcher 或其它异步工作。关闭意图 / The caller must first obtain lease before starting `db()`, creating a watcher or other asynchronous work. Close the intention
  /// 一旦生效，本方法和 [db] 会同时拒绝新工作。传入的取消函数必须是幂等且可等待的， / Once effective, both this method and db reject new work. The supplied cancellation function must be idempotent and awaitable,
  /// 并且只能在底层资源真实释放后完成。 / And it can only be completed after the underlying resources are actually released.
  IsarConsumerLease registerExternalConsumer(Future<void> Function() cancel) {
    _ensureActive();
    final lease = IsarConsumerLease._(this, _nextConsumerLeaseId++);
    _consumerRegistrations[lease._id] = _IsarConsumerRegistration(
      lease: lease,
      cancel: cancel,
    );
    return lease;
  }

  void _releaseConsumerLease(IsarConsumerLease lease) {
    final registration = _consumerRegistrations[lease._id];
    if (registration == null) {
      return;
    }
    if (!identical(registration.lease, lease)) {
      throw StateError('UserIsar 消费者 lease 归属不一致，拒绝释放。');
    }
    _consumerRegistrations.remove(lease._id);
  }

  Future<String?> readLanguageCode() =>
      read((isar) async => (await isar.settings.get(0))?.languageCode);

  /// 空值表示跟随系统；与其它App展示偏好在同一行原子保存。 / Null follows the system; persist atomically beside the other App display preferences.
  Future<void> writeLanguageCode(String? value) => writeTxn((isar) async {
    final settings = await isar.settings.get(0) ?? Setting();
    settings
      ..rowId = 0
      ..languageCode = value;
    await isar.settings.put(settings);
  });

  /// 读取用户选择的 App 首页；缺省值固定为广场，不从其它存储推断。 / Read the App home page selected by the user; the default value is fixed as a square, not inferred from other storage.
  Future<bool> readOpenChatOnLaunch() {
    return read((isar) async {
      final settings = await isar.settings.get(0);
      return settings?.chatHome ?? false;
    });
  }

  /// 原子保存首页选择；本偏好只属于 UserIsar，不进入平台安全存储。 / Atomically save the home-page selection; this preference belongs exclusively to UserIsar and is not stored in platform secure storage.
  Future<void> writeOpenChatOnLaunch(bool value) {
    return writeTxn((isar) async {
      final settings = await isar.settings.get(0) ?? Setting();
      settings
        ..rowId = 0
        ..chatHome = value;
      await isar.settings.put(settings);
    });
  }

  Future<Isar> db() async {
    _ensureActive();

    final current = _isar;
    if (current != null && current.isOpen) {
      return current;
    }

    final opening = _opening;
    if (opening != null) {
      return _resolveOpening(opening);
    }

    final generation = _generation;
    // 数据库句柄是进程级资源，物理打开/取消清理不能依附页面的 fake-async 或 / The database handle is a process-level resource. Physically open/cancel the fake-async that cannot be attached to the page or
    // 临时 Zone；否则页面已销毁时 close 看到 `_opening`，却永远等不到该 Zone 恢复。 / Temporary Zone; Otherwise, when the page has been destroyed, close sees `_opening`, but you can never wait for the Zone to be restored.
    // 这里只把资源生命周期任务放到 root，业务 read/write 回调仍留在调用方 Zone， / Here, only the resource lifecycle task is put on root, and the business read/write callback is still left in the caller Zone.
    // 因而不改变业务异常传播与 UserIsar 串行队列语义。 / Therefore, it does not change the semantics of business exception propagation and UserIsar serial queue.
    final task = Zone.root.run(() async {
      try {
        return _UserOpeningOutcome.success(
          generation: generation,
          opened: await _openForGeneration(generation),
        );
      } catch (error, stackTrace) {
        // 在资源所属 root Zone 内消费错误，禁止旧代取消成为 root unhandled； / Consumption errors in the root Zone to which the resource belongs, and it is forbidden for the old generation to cancel to become root unhandled;
        // 业务调用仍会由 [_resolveOpening] 在原调用 Zone 收到同一错误与堆栈。 / Business calls will still receive the same error and stack from [_resolveOpening] in the original call Zone.
        return _UserOpeningOutcome.failure(
          generation: generation,
          error: error,
          stackTrace: stackTrace,
        );
      }
    });
    _opening = task;
    try {
      return await _resolveOpening(task);
    } finally {
      if (identical(_opening, task)) {
        _opening = null;
      }
    }
  }

  Future<Isar> _resolveOpening(Future<_UserOpeningOutcome> task) async {
    final outcome = await task;
    final error = outcome.error;
    if (error != null) {
      Error.throwWithStackTrace(error, outcome.stackTrace!);
    }
    if (_lifecycle != _UserIsarLifecycle.active ||
        outcome.generation != _generation) {
      throw const _UserOpeningCancelled();
    }

    final opened = outcome.opened!;
    _isar = opened;
    return opened;
  }

  /// 低端 Android 的 MDBX 在读写窗口重叠时可能短暂返回 EAGAIN。 / MDBX of low-end Android may briefly return to EAGAIN when the read and write windows overlap.
  /// 对这类 busy 错误做小间隔重试，避免交易流水同步或余额刷新把瞬时竞争暴露给 UI。 / Retry this kind of busy error at small intervals to avoid transaction flow synchronization or balance refresh exposing instantaneous competition to the UI.
  Future<T> runWithBusyRetry<T>(Future<T> Function() action) async {
    for (var attempt = 0; attempt <= _busyRetryDelays.length; attempt++) {
      try {
        return await action();
      } catch (error) {
        if (!_isBusyError(error) || attempt == _busyRetryDelays.length) {
          rethrow;
        }
        await Future<void>.delayed(_busyRetryDelays[attempt]);
      }
    }
    throw StateError('unreachable');
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    if (identical(Zone.current[_operationZoneKey], this)) {
      throw StateError('禁止在 UserIsar 操作回调内再次进入 UserIsar；请先返回快照，再执行后续工作。');
    }

    _ensureActive();

    final generation = _generation;
    final previous = _operationTail;
    final completer = Completer<T>();
    _operationTail = completer.future.then<void>((_) {}, onError: (_) {});

    () async {
      try {
        await previous.catchError((_) {});
        if (_lifecycle != _UserIsarLifecycle.active ||
            generation != _generation) {
          throw StateError('UserIsar 已关闭，禁止继续执行或重新打开数据库。');
        }
        _operationActive = true;
        final result = await runZoned(
          () => runWithBusyRetry(action),
          zoneValues: <Object?, Object?>{_operationZoneKey: this},
        );
        if (_lifecycle != _UserIsarLifecycle.active ||
            generation != _generation) {
          throw StateError('UserIsar 已关闭，旧操作结果已取消。');
        }
        completer.complete(result);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (generation == _generation) {
          _operationActive = false;
        }
      }
    }();

    return completer.future;
  }

  Future<T> read<T>(Future<T> Function(Isar isar) action) {
    return _enqueue(() async {
      final isar = await db();
      if (!IsarCoreBootstrap.isFlutterTest) {
        await SystemProtectedStorage.protectUserDatabase(
          await IsarCoreBootstrap.resolveDirectory(),
        );
      }
      return action(isar);
    });
  }

  bool _isBusyError(Object error) {
    final raw = error.toString().toLowerCase();
    return raw.contains('mdbxerror (11)') ||
        raw.contains('try again') ||
        raw.contains('active transaction');
  }

  void _ensureActive() {
    if (_lifecycle != _UserIsarLifecycle.active) {
      throw StateError('UserIsar 已关闭，禁止继续执行或重新打开数据库。');
    }
  }

  Future<Isar> _openForGeneration(int generation) async {
    final opened = await _openDatabase();
    if (_lifecycle == _UserIsarLifecycle.active && generation == _generation) {
      return opened;
    }

    try {
      final deleted = await _deleteInstance(
        opened,
      ).timeout(_forcedDeleteTimeout);
      if (!deleted) {
        throw StateError('统一用户数据库仍被其它实例持有，未实际关闭并删除。');
      }
      throw const _UserOpeningCancelled();
    } catch (error) {
      if (error is _UserOpeningCancelled) {
        rethrow;
      }
      throw _UserOpeningCancelled(error);
    }
  }

  Future<bool> _deleteInstance(Isar isar) {
    final deleting = _deleteInFlight;
    if (deleting != null) {
      return deleting;
    }
    if (!isar.isOpen) {
      return Future<bool>.value(true);
    }

    final task = isar.close(deleteFromDisk: true);
    _deleteInFlight = task;
    task.then<void>(
      (_) {
        if (identical(_deleteInFlight, task)) {
          _deleteInFlight = null;
        }
      },
      onError: (Object _, StackTrace _) {
        if (identical(_deleteInFlight, task)) {
          _deleteInFlight = null;
        }
      },
    );
    return task;
  }

  /// UserIsar 所属集合共用的域内写事务入口。 / The in-domain write transaction entrance shared by the collection of UserIsar.
  ///
  /// Android 低端机上交易流水同步、余额刷新、多签扫描和钱包导入可能同时读写库， / Android low-end transaction flow synchronization, balance refresh, multi-sign scanning and wallet import may read and write libraries at the same time,
  /// MDBX 会返回 `MdbxError(11): Try again`。本数据库所属业务统一排队到这里； / MDBX will return `MdbxError(11): Try again`. The business belonging to this database is uniformly queued here;
  /// Chat 使用独立 ChatIsar，禁止接入本队列。 / Chat uses independent ChatIsar, and access to this queue is prohibited.
  Future<T> writeTxn<T>(Future<T> Function(Isar isar) action) {
    return _enqueue(() async {
      final isar = await db();
      final directory = await IsarCoreBootstrap.resolveDirectory();
      if (!IsarCoreBootstrap.isFlutterTest) {
        await SystemProtectedStorage.protectUserDatabase(directory);
      }
      final result = await isar.writeTxn<T>(() => action(isar));
      if (!IsarCoreBootstrap.isFlutterTest) {
        await SystemProtectedStorage.protectUserDatabase(directory);
      }
      return result;
    });
  }

  Future<Isar> _openDatabase() async {
    await IsarCoreBootstrap.ensureTestCoreInitialized();

    // 同名实例已经打开时直接复用；目标 schema 不做运行时兼容或业务 KV 扫描。 / The instance of the same name is reused directly when it has been opened; the target schema does not do runtime compatibility or business KV scanning.
    final existing = Isar.getInstance('citizenapp_user');
    if (existing != null && existing.isOpen) {
      return _protectOpened(existing);
    }

    return _openDatabaseFile();
  }

  /// 只打开 统一用户数据库文件。 / Only open the unified user database file.
  ///
  /// 全量擦除时即使本进程从未打开过钱包库，也必须取得磁盘句柄并验证真实删除；禁止 / When erasing the full amount, even if the process has never opened the wallet library, it must obtain the disk handle and verify the real deletion; prohibit
  /// 因“没有内存实例”就把仍存在的上一进程数据库误报为已清空。 / Because of "no memory instance", the database of the previous process that still exists is mistakenly reported as empty.
  Future<Isar> _openDatabaseFile() async {
    await IsarCoreBootstrap.ensureTestCoreInitialized();
    final directory = await IsarCoreBootstrap.resolveDirectory();
    if (!IsarCoreBootstrap.isFlutterTest) {
      await SystemProtectedStorage.protectUserDatabase(directory);
    }
    final opened = Isar.openSync(
      _schemas,
      name: 'citizenapp_user',
      directory: directory,
      relaxedDurability: false,
    );
    try {
      return await _protectOpened(opened);
    } catch (_) {
      await opened.close();
      rethrow;
    }
  }

  Future<Isar> _protectOpened(Isar isar) async {
    if (!IsarCoreBootstrap.isFlutterTest) {
      await SystemProtectedStorage.protectUserDatabase(
        await IsarCoreBootstrap.resolveDirectory(),
      );
    }
    return isar;
  }

  Future<void> resetForTest() async {
    if (!IsarCoreBootstrap.isFlutterTest) {
      return;
    }

    // 必须先完成同一套有界关闭；失败时保持终态，禁止带着晚到的打开任务复活测试库。 / The same set of boundary closures must be completed first; in case of failure, the final state must be maintained, and it is forbidden to take the late opening task to revive the test library.
    await closeAndDeleteFromDisk();
    if (_consumerRegistrations.isNotEmpty) {
      throw StateError('UserIsar 测试复位时仍有未释放的外部消费者。');
    }
    _isar = null;
    _opening = null;
    _deleteInFlight = null;
    _closing = null;
    _operationTail = Future<void>.value();
    _operationActive = false;
    _generation += 1;
    _lifecycle = _UserIsarLifecycle.active;
  }

  /// 应用锁触发清空数据时使用。 / It is used when the application lock triggers the emptying of data.
  ///
  /// 关闭意图在本方法返回 Future 前同步生效；此前已排队但尚未开始的操作会拒绝执行。 / The closing intention takes effect synchronously before this method returns to Future; operations that have been queued before but have not been started will be refused.
  /// 活动操作只获得短暂排空窗口，之后直接关闭数据库，避免永久挂起阻塞全 App 擦除。 / The active operation only obtains a short-term emptying window, and then directly closes the database to avoid permanently hanging and blocking the whole App erasure.
  Future<void> closeAndDeleteFromDisk() {
    final inFlight = _closing;
    if (_lifecycle == _UserIsarLifecycle.closing && inFlight != null) {
      return inFlight;
    }

    _lifecycle = _UserIsarLifecycle.closing;
    _generation += 1;
    late final Future<void> task;
    task = _closeAndDeleteInternal().whenComplete(() {
      _lifecycle = _UserIsarLifecycle.closed;
      if (identical(_closing, task)) {
        _closing = null;
      }
    });
    _closing = task;
    return task;
  }

  Future<void> _closeAndDeleteInternal() async {
    final failures = <String>[];
    await _drainExternalConsumers(failures);

    final tailAtClose = _operationTail;
    var deleteWasAttempted = false;

    try {
      await tailAtClose.timeout(_gracefulDrainTimeout);
    } on TimeoutException {
      // 活动回调可能永久等待外部资源；超时后继续强制关闭本数据库。 / Activity callbacks may wait for external resources permanently; continue to force the database to be closed after the timeout.
    } catch (error) {
      failures.add('等待 用户库操作队列失败：$error');
    }

    final openingAtClose = _opening;
    if (openingAtClose != null) {
      try {
        final outcome = await openingAtClose.timeout(_openingSettleTimeout);
        final error = outcome.error;
        if (error is _UserOpeningCancelled) {
          if (error.cleanupError != null) {
            failures.add('取消 统一用户数据库打开后的删除失败：${error.cleanupError}');
          }
        } else if (error != null) {
          failures.add('等待 统一用户数据库打开任务失败：$error');
        }
      } catch (error) {
        failures.add('等待 统一用户数据库打开任务失败：$error');
      }
    }

    final candidates = <Isar>[];
    final tracked = _isar;
    final registered = Isar.getInstance('citizenapp_user');
    if (tracked != null) {
      candidates.add(tracked);
    }
    if (registered != null && !identical(registered, tracked)) {
      candidates.add(registered);
    }
    for (final candidate in candidates) {
      if (!candidate.isOpen) {
        continue;
      }
      deleteWasAttempted = true;
      try {
        final deleted = await _deleteInstance(
          candidate,
        ).timeout(_forcedDeleteTimeout);
        if (!deleted) {
          failures.add('统一用户数据库仍被其它实例持有，未实际关闭并删除。');
        }
      } catch (error) {
        failures.add('强制删除 统一用户数据库失败：$error');
      }
    }

    final deleting = _deleteInFlight;
    if (deleting != null) {
      deleteWasAttempted = true;
      try {
        final deleted = await deleting.timeout(_forcedDeleteTimeout);
        if (!deleted) {
          failures.add('统一用户数据库仍被其它实例持有，删除没有落盘。');
        }
      } catch (error) {
        failures.add('等待 统一用户数据库删除落盘失败：$error');
      }
    }

    if (!deleteWasAttempted) {
      try {
        // 上一进程留下的冷库在本进程没有注册实例；仍须真实打开后删除。 / The cold storage left by the previous process does not have a registered instance in this process; it must still be deleted after opening it.
        final coldDatabase = await _openDatabaseFile().timeout(
          _openingSettleTimeout,
        );
        final deleted = await coldDatabase
            .close(deleteFromDisk: true)
            .timeout(_forcedDeleteTimeout);
        if (!deleted) {
          failures.add('用户冷数据库仍被其它实例持有，删除没有落盘。');
        }
      } catch (error) {
        failures.add('打开并删除 用户冷数据库失败：$error');
      }
    }

    if ((_isar?.isOpen ?? false) == false) {
      _isar = null;
    }
    if (failures.isNotEmpty) {
      throw StateError(failures.join('\n'));
    }
  }

  Future<void> _drainExternalConsumers(List<String> failures) async {
    final registrations = _consumerRegistrations.values.toList(growable: false);
    await Future.wait<void>(
      registrations.map((registration) async {
        try {
          await registration.cancelSingleFlight().timeout(
            _consumerDrainTimeout,
          );
        } on TimeoutException {
          failures.add('等待 用户库外部消费者取消超时：lease=${registration.lease._id}');
        } catch (error) {
          failures.add('取消 用户库外部消费者失败：lease=${registration.lease._id}，$error');
        }
      }),
    );

    if (_consumerRegistrations.isNotEmpty) {
      final remainingIds = _consumerRegistrations.keys.toList()..sort();
      failures.add('用户库外部消费者尚未真实释放：lease=$remainingIds');
    }
  }
}

// 定义按创世链和默认账户隔离的最终块业务读模型。 / Define the final block business reading model isolated by Genesis chain and default account.

/// 轻节点业务读模型；键包含创世链与默认账户，正文携带最终区块锚。 / Light node business reading model; the key contains the creation chain and the default account, and the text carries the final block anchor.
@collection
@Name('chain')
class ChainState {
  Id id = Isar.autoIncrement;
  @Index(unique: true, replace: true)
  @Name('state_key')
  late String stateKey;
  @Name('state_data')
  late String stateData;
}
