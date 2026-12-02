// 共用链常量、账户派生及保留名称。 / Share chain constants, account derivation and retention names.

library;

import 'package:citizen_sdk/citizen_sdk.dart';
import 'dart:convert';
import 'dart:typed_data';

// 按统一公民域、操作标签和账户参数派生各类公开账户地址。 / Derive various public account addresses according to the unified citizen domain, operation label and account parameters.

// ── 账户派生 op_tag,逐字节对齐链端唯一真源 account_derive.rs ── / ── Account derivative op_tag, byte-by-byte alignment chain terminal unique true source account_derive.rs ──
// 字节空间分区:0x00-0x0F 地址派生;0x10-0x1D 签名域(sign.rs,禁用); / Byte space partition: 0x00-0x0F address derivation; 0x10-0x1D signature domain (sign.rs, disabled);
// 0x1E-0xFF 未分配保留。新增协议账户只取"当前最大 + 1",不改动既有 tag / 0x1E-0xFF not assigned to reserve. The new agreement account only takes "current maximum + 1" and does not change the existing tag.
// (改 tag 会重派生全部地址)。 / (Re-tag will re-derive all addresses).
/// CID 机构自定义命名账户(**永久冻结 0x00**)· payload = cid_number || account_name。 / CID institution custom name account (**permanent freeze 0x00**) · payload = cid_number || account_name.
const int kOpName = 0x00;

/// 所有机构主账户 · payload = cid_number。 / All institutions main account · payload = cid_number.
const int kOpMain = 0x01;

/// 所有机构费用账户 · payload = cid_number。 / All institutions fee account · payload = cid_number.
const int kOpFee = 0x02;

/// 永久质押(制度专属)· payload = cid_number。 / Permanent staking (system exclusive) · payload = cid_number.
const int kOpStake = 0x03;

/// 安全基金(制度专属)· payload = cid_number。 / Safety fund (system exclusive) · payload = cid_number.
const int kOpSafetyFund = 0x04;

/// 两和基金(制度专属)· payload = cid_number。 / Reconciliation Fund (reserved by the protocol) · payload = cid_number.
const int kOpHe = 0x05;

/// 清算账户(私法人股份公司专属)· payload = cid_number。 / Liquidation account (exclusive to private legal person joint stock company) · payload = cid_number.
const int kOpClearing = 0x07;

/// 联邦公民安全基金(联邦安全局 FSC 专属)· payload = cid_number。 / Federal citizen safety fund (Federal Security Agency FSC exclusive) · payload = cid_number.
const int kOpFcsf = 0x08;

const String _domain = 'GMB';

/// 派生 GMB account id(32 字节)。底层唯一实现,上层全部经此。 / Derived GMB account id (32 bytes). The bottom is the only realization, and the upper layer is all through this.
Uint8List deriveAccountId({
  required CitizenNetwork network,
  required int opTag,
  required List<int> payload,
}) {
  final input = <int>[
    ...utf8.encode(_domain),
    opTag & 0xFF,
    ...CitizenScale.unsigned(BigInt.from(network.cc58Prefix), 2),
    ...payload,
  ];
  return CitizenScale.blake2b256(input);
}

// ── 机构账户(payload 含 cid_number)── / ── Institutional account (payload including cid_number) ──

/// 机构主账户 id(OP_MAIN,payload = cid_number,不含名字)。 / Institution main account id (OP_MAIN, payload = cid_number, without name).
Uint8List deriveInstitutionMainAccountId(
  CitizenNetwork network,
  String cidNumber,
) => deriveAccountId(
  network: network,
  opTag: kOpMain,
  payload: utf8.encode(cidNumber),
);

/// 机构费用账户 id(OP_FEE,payload = cid_number,不含名字)。 / Institution fee account id (OP_FEE, payload = cid_number, without name).
Uint8List deriveInstitutionFeeAccountId(
  CitizenNetwork network,
  String cidNumber,
) => deriveAccountId(
  network: network,
  opTag: kOpFee,
  payload: utf8.encode(cidNumber),
);

/// 机构清算账户 id(OP_CLEARING,payload = cid_number,不含名字)。 / Institutional liquidation account id (OP_CLEARING, payload = cid_number, without name).
///
/// 仅私法人股份公司(SFGF)自动拥有;地址派生与主/费同构,不参与自定义命名。 / Only private legal joint stock company (SFGF) is automatically owned; the address is derived from the master/fee, and does not participate in custom naming.
Uint8List deriveInstitutionClearingAccountId(
  CitizenNetwork network,
  String cidNumber,
) => deriveAccountId(
  network: network,
  opTag: kOpClearing,
  payload: utf8.encode(cidNumber),
);

/// 机构自定义命名账户 id(OP_NAME,payload = cid_number || account_name)。 / The institution customizes the account id (OP_NAME, payload = cid_number || account_name).
///
/// 字节对齐链端:account_name 取原始字节不 trim;空名/主/费/制度专属名一律拒绝 / Byte alignment chain end: account_name takes the original byte and does not trim; empty name/master/fee/system exclusive name is all rejected
/// (对齐链端注册策略 is_registrable_custom_name:空→EmptyAccountName, / (Align the chain registration policy is_registrable_custom_name: empty→EmptyAccountName,
/// 主/费走各自 op_tag,其余协议账户名禁注册)。 / The owner/fee follows their respective op_tag, and the rest of the agreement account names are prohibited from registration).
Uint8List deriveInstitutionCustomAccountId(
  CitizenNetwork network,
  String cidNumber,
  String accountName,
) {
  if (!isRegistrableCustomName(accountName)) {
    throw ArgumentError('自定义账户名不可注册(空/主/费/制度专属): $accountName');
  }
  return deriveAccountId(
    network: network,
    opTag: kOpName,
    payload: <int>[...utf8.encode(cidNumber), ...utf8.encode(accountName)],
  );
}

/// 按 account_name 路由派生机构账户 id —— 镜像 链端 `runtime/primitives/src/account_derive.rs` 单一源: / Derive an institution account ID by account_name, mirroring the single source in runtime/primitives/src/account_derive.rs:
/// 主/费/质押/安全基金/两和基金/清算账户/联邦公民安全基金 → 各自 op_tag / Main, fee, staking, safety fund, Reconciliation Fund, clearing, and Federal Citizen Safety Fund accounts each use their own op_tag.
/// (payload 不含名字);其他非空名 → OP_NAME(payload 追加名字)。空名抛错。 / (Payload does not include name); other non-empty name → OP_NAME (payload additional name). Empty name is wrong.
Uint8List deriveInstitutionAccountIdByName(
  CitizenNetwork network,
  String cidNumber,
  String accountName,
) {
  if (accountName.isEmpty) {
    throw ArgumentError('账户名不能为空(对齐链端 EmptyAccountName)');
  }
  final (int opTag, bool appendName) = switch (accountName) {
    kReservedNameMain => (kOpMain, false),
    kReservedNameFee => (kOpFee, false),
    kReservedNameStake => (kOpStake, false),
    kReservedNameSafetyFund => (kOpSafetyFund, false),
    kReservedNameHe => (kOpHe, false),
    kReservedNameClearing => (kOpClearing, false),
    kReservedNameFcsf => (kOpFcsf, false),
    _ => (kOpName, true),
  };
  final payload = <int>[
    ...utf8.encode(cidNumber),
    if (appendName) ...utf8.encode(accountName),
  ];
  return deriveAccountId(network: network, opTag: opTag, payload: payload);
}

// ── 个人多签(payload = creator || account_name)── / ── Individual multi-sign (payload = creator || account_name)──

/// 派生个人多签账户，输出 32 字节 AccountId。 / Derive a personal multi-sign account and output a 32-byte AccountId.

// 声明与链端一致的受限账户名称，供自定义名称校验。 / Declare the restricted account name consistent with the chain end for custom name verification.

/// 主账户（强制默认账户）。 / Main account (forced default account).
const String kReservedNameMain = '主账户';

/// 费用账户（强制默认账户）。 / Fee account (forced default account).
const String kReservedNameFee = '费用账户';

/// 永久质押（制度专属，禁止自定义）。 / Permanent staking (exclusive to the system, no customization).
const String kReservedNameStake = '永久质押';

/// 安全基金（制度专属，禁止自定义）。 / Safety fund (exclusive to the system, customization is prohibited).
const String kReservedNameSafetyFund = '安全基金';

/// 两和基金（制度专属，禁止自定义）。 / Reconciliation Fund: a protocol-reserved account that cannot be created as a custom account.
const String kReservedNameHe = '两和基金';

/// 清算账户（私法人股份公司专属，禁止自定义）。 / Liquidation account (exclusive to private legal person joint stock company, customization is prohibited).
const String kReservedNameClearing = '清算账户';

/// 联邦公民安全基金（联邦安全局专属，禁止自定义）。 / Federal citizen safety fund (exclusive to the Federal Security Service, no customization).
const String kReservedNameFcsf = '联邦公民安全基金';

/// 全部 7 个受限保留名。 / All 7 restricted reserved names.
const List<String> kReservedAccountNames = <String>[
  kReservedNameMain,
  kReservedNameFee,
  kReservedNameStake,
  kReservedNameSafetyFund,
  kReservedNameHe,
  kReservedNameClearing,
  kReservedNameFcsf,
];

/// 制度专属「禁止注册」名。主/费不在此列（强制默认账户语义）。 / The system's exclusive "no registration" name. The master/fee is not in this column (forced default account semantics).
///
/// 与链端 `account_derive::is_forbidden_account_name` 字节对齐：只判 5 名， / Alignment with the byte of `account_derive::is_forbidden_account_name` on the chain end: only 5,
/// **不 trim**（trim 仅允许在 UI 输入层，绝不进派生/校验）。 / **No trim** (trim is only allowed in the UI input layer, never derived/checked).
bool isForbiddenAccountName(String name) {
  return name == kReservedNameStake ||
      name == kReservedNameSafetyFund ||
      name == kReservedNameHe ||
      name == kReservedNameClearing ||
      name == kReservedNameFcsf;
}

/// 注册策略（非派生）：自定义名是否可注册。空/主/费/制度专属 一律拒绝。 / Registration policy (non-derived): whether the custom name can be registered. Empty/main/fee/system exclusive All rejected.
///
/// 对齐链端 `account_derive::is_registrable_custom_name`。不 trim。 / Align the chain end `account_derive::is_registrable_custom_name`. Don't trim.
bool isRegistrableCustomName(String name) {
  return name.isNotEmpty &&
      name != kReservedNameMain &&
      name != kReservedNameFee &&
      !isForbiddenAccountName(name);
}

// 集中登记App链调用和存储使用的pallet及call索引。 / Centrally register the app chain call and store the pallet and call index used.

/// CitizenApp 链上 pallet / call 索引唯一真源。 / The only true source of the pallet / call index on the CitizenApp chain.
///
/// 索引由 citizenchain 的 runtime/src/lib.rs 中显式 pallet_index 声明确定。 / The index is determined by the explicit pallet_index declaration in the runtime/src/lib.rs of citizenchain.
/// 链升级调整索引后，同步本文件与冷钱包镜像；全端各 service 引用这里，不再各自写死字面量。 / When a runtime upgrade changes these indices, update this file and the cold-wallet mirror together; app services reference this registry instead of hard-coding indices.
/// 冷钱包 `citizenwallet/lib/signing/registry.dart` 是同一契约的另一份镜像， / The cold wallet mirrors the same contract in citizenwallet/lib/signing/registry.dart,
/// 两者必须逐项一致；本文件仅收录 CitizenApp 实际构造 extrinsic 用到的 pallet/call。 / The two must be consistent one by one; this document only includes the pallet/call used by CitizenApp's actual construction extrinsic.
///
/// 约定：pallet 常量以 `Pallet` 结尾；call 常量以 `Call` 结尾。 / Agreement: The pallet constant ends with `Pallet`; the call constant ends with `Call`.
class PalletRegistry {
  const PalletRegistry._();

  // ---- Balances (2) · 只读余额账本(外部转账入口在 Onchain) ---- / ---- Balances (2) · Read-only balance ledger (external transfer entrance in Onchain) ----
  static const int balancesPallet = 2;

  // ---- Identity (10) · 公民链上身份(匿名自助占号 / 换绑) ---- / ---- Identity (10) · Identity on CitizenChain (anonymous self-service account / change binding) ----
  static const int identityPallet = 10;
  static const int selfOccupyCidCall = 5;
  static const int selfRebindCidAccountCall = 9;

  // 多签模块（17）。 / ---- Multisig (17) ----
  static const int multisigPallet = 17;

  // ---- InternalVote (20) · 内部投票管理员一人一票 ---- / ---- InternalVote (20) · One vote per person for the internal voting administrator ----
  static const int internalVotePallet = 20;
  static const int internalVoteCastCall = 0;

  // ---- JointVote (21) · 联合投票(内部投票阶段 + 联合公投) ---- / ---- JointVote (21) · Joint Voting (Internal Voting Stage + Joint Referendum) ----
  static const int jointVotePallet = 21;
  static const int jointVoteCastAdminCall = 0;

  // ---- OnchainIssue (23) · 链上发行代币(Plain FT, 链上资产发行) ---- / ---- OnchainIssue (23) · Plain FT (Plain FT, on-chain asset issuance) ----
  // call_index 5..=9 / 15+ 留洞不复用(永久 ABI)。 / call_index 5.. =9 / 15+ Leave a hole and do not reuse (permanent ABI).
  static const int onchainIssuePallet = 23;
  static const int proposeIssueCall = 0;
  static const int proposeMintCall = 1;
  static const int proposeBurnCall = 2;
  static const int proposeCloseAssetCall = 3;
  static const int proposeAssetTransferCall = 4;
  static const int proposeMonitorFreezeCall = 10;
  static const int proposeMonitorUnfreezeCall = 11;
  static const int proposeMonitorConfiscateCall = 12;
  static const int proposeMonitorForceTransferCall = 13;
  static const int proposeMonitorForceCloseCall = 14;

  // ---- Assets (24) · pallet_assets 内核(原生 extrinsic 全被 RuntimeCallFilter reject) ---- / ---- Assets (24) · pallet_assets kernel (native extrinsic is all rejected by RuntimeCallFilter) ----
  static const int assetsPallet = 24;

  // ---- LegislationVote (26) · 立法专属投票引擎 ---- / ---- LegislationVote (26) · Legislative exclusive voting engine ----
  // call_index 0 留洞(特别案快照内联生成)。 / call_index 0 leave a hole (special case snapshot inline generation).
  static const int legislationVotePallet = 26;
  static const int castRepresentativeVoteCall = 1;
  static const int castLegislationReferendumCall = 2;
  static const int executiveSignCall = 3;
  static const int overrideSignCall = 4;
  static const int guardVoteCall = 5;

  // ---- Square (34) · 广场发帖 + 会员订阅价格治理 ---- / ---- Square (34) · Square Posting + Member Subscription Price Governance ----
  static const int squarePallet = 34;
  static const int publishPostCall = 0;
  static const int subscribeCall = 1;
  static const int cancelSubscriptionCall = 2;
  static const int setCreatorPlansCall = 3;
  static const int changeSubscriptionPlanCall = 4;
  static const int updateCreatorTierNameCall = 6;
}
