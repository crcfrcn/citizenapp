// 封装原生 SDK 通道和 FFI，提供 App 使用的 SDK 类型与接口。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart'
    show ChangeNotifier, debugPrintSynchronously;
import 'dart:ffi' as native;
import 'dart:io' show Platform;
import 'package:ffi/ffi.dart' as memory;
import 'package:citizen_protocol/review.dart' as protocol;
export 'package:citizen_protocol/review.dart'
    show
        OfflineSignVerification,
        ReviewEntry,
        QrReviewService,
        ReviewContext,
        SignReviewRequest,
        GeneratedQrActionRegistry,
        SignDecisionStatus,
        DecodedPayload,
        ReviewNetwork,
        ReviewTranslation;

// 定义实例模块、能力名称、状态、原因和完整快照。 / Define the instance module, capability name, status, reason and complete snapshot.

/// 实例启用的模块位集合；依赖关系由同一 Rust 核心校验。 / The module bit set enabled by the instance; the dependency is verified by the same Rust core.
///
/// 钱包管理和签名分别选择。组合只改变装配，不改变算法或安全金库要求。 / Wallet management and signature are selected separately. The combination only changes the assembly, not the algorithm or the security vault requirements.
abstract final class CitizenSdkModules {
  static const int wallet = 1;
  static const int signing = 2;
  static const int chain = 4;
  static const int transactions = 8;
  static const int history = 16;
  static const int qr = 32;
  static const int full =
      wallet | signing | chain | transactions | history | qr;
}

/// CitizenSDK Core 可以组合的固定能力。 / Fixed capabilities that CitizenSDK Core can be combined.
enum CitizenCapabilityName {
  chainRead,
  transactionBuild,
  transactionSubmit,
  transactionVerify,
  walletProfile,
  localSigning,
  hardwareVault,
  userAuthentication,
  history,
  backgroundSync,
}

/// 能力当前不可用或未就绪的稳定原因。 / The stable reason why the ability is currently unavailable or unready.
enum CitizenCapabilityReason {
  none,
  buildUnsupported,
  deviceUnavailable,
  hostDisabled,
  engineNotRunning,
  dependencyNotReady,
  userAuthenticationRequired,
  vaultLocked,
  chainStarting,
  chainUnsynced,
  storageUnavailable,
}

/// 一项能力的四层事实：构建支持、设备可用、宿主启用和当前就绪。 / The four-layer facts of a capability: building support, device availability, host activation and current readiness.
final class CitizenCapabilityStatus {
  const CitizenCapabilityStatus({
    required this.name,
    required this.supported,
    required this.available,
    required this.enabled,
    required this.ready,
    required this.reason,
  });

  final CitizenCapabilityName name;
  final bool supported;
  final bool available;
  final bool enabled;
  final bool ready;
  final CitizenCapabilityReason reason;
}

/// 同一 Engine 修订下的十项完整能力快照。 / Ten complete capability snapshots under the same Engine revision.
final class CitizenCapabilitySnapshot {
  CitizenCapabilitySnapshot({
    required this.revision,
    required List<CitizenCapabilityStatus> statuses,
  }) : statuses = List<CitizenCapabilityStatus>.unmodifiable(statuses) {
    if (this.statuses.length != CitizenCapabilityName.values.length) {
      throw ArgumentError.value(
        this.statuses.length,
        'statuses',
        '必须包含全部 ${CitizenCapabilityName.values.length} 项能力',
      );
    }
    if (this.statuses.map((status) => status.name).toSet().length !=
        CitizenCapabilityName.values.length) {
      throw ArgumentError('statuses 包含重复或缺失的能力');
    }
  }

  final BigInt revision;
  final List<CitizenCapabilityStatus> statuses;

  CitizenCapabilityStatus operator [](CitizenCapabilityName name) =>
      statuses.singleWhere((status) => status.name == name);
}

// 定义钱包初始化、签名模式、只读诊断和输入校验等公开模型。 / Define public models such as wallet initialization, signature mode, read-only diagnosis and input verification.

enum CitizenWalletOrigin { created, imported }

/// 账户由本机热钱包签名，或由独立公民钱包通过二维码完成冷签名。 / The account is signed by the local hot wallet, or the cold signature is completed by the independent CitizenWallet through the QR code.
enum CitizenWalletSignMode { hot, cold }

/// 真实目录的初始化事实；读取失败用异常表达，不能冒充empty。 / The initialization fact of the real directory; the failure to read is expressed by exception, and cannot be impersonated as empty.
enum CitizenWalletInitializationState { empty, ready, recovering }

/// 异常原因是只读诊断，不构成第三种签名模式。 / The abnormal reason is read-only diagnosis, which does not constitute a third signature mode.
enum CitizenWalletDiagnosticReason {
  invalidSignMode,
  invalidIdentity,
  invalidStructure,
}

/// 来自Core同一精确目标校验的公开关联，不是执行权限，不含秘密引用。 / The public association from the same precise target verification of Core is not an execution authority and does not include secret references.
final class CitizenWalletCleanupTargets {
  CitizenWalletCleanupTargets({
    required List<String> accountIds,
    required this.deleteWalletWideKey,
  }) : accountIds = List<String>.unmodifiable(accountIds);
  final List<String> accountIds;
  final bool deleteWalletWideKey;
}

final class CitizenWalletDiagnostic {
  const CitizenWalletDiagnostic({
    required this.walletIndex,
    required this.walletName,
    required this.accountId,
    required this.cc58Address,
    required this.diagnosticReason,
    required this.signMode,
    required this.cleanupTargets,
  });
  final int walletIndex;
  final String walletName;
  final String accountId;
  final String? cc58Address;
  final CitizenWalletDiagnosticReason diagnosticReason;
  final CitizenWalletSignMode? signMode;
  final CitizenWalletCleanupTargets? cleanupTargets;
}

/// 同实例真实快照资源；动作由Core复核原记录，不使用宿主回传字段作为修复依据。 / Real snapshot resources of the same instance; the action is reviewed by Core, and the host return field is not used as the basis for repair.

/// Core唯一输入校验结果；枚举值与公开C合同一致，不包含界面文案。 / Core unique input verification results; the enumeration value is consistent with the public C contract, and does not include the interface copy.
enum CitizenWalletInputReason {
  valid,
  inputTooLong,
  wordCount,
  unknownWord,
  checksum,
  passwordFormat,
  mnemonicFormat,
  passwordLength,
  passwordNormalization,
}

final class CitizenWalletInputValidation {
  const CitizenWalletInputValidation({required this.reason, this.position});
  final CitizenWalletInputReason reason;

  /// 仅unknownWord有零起始位置，不回显对应秘密单词。 / Only unknownWord has a zero starting position, and the corresponding secret words are not echoed.
  final int? position;
  bool get isValid => reason == CitizenWalletInputReason.valid;
}

/// SDK绑定的序号输入转换；范围、重复与钱包归属仍只由实际Core追加操作判断。 / The serial number input conversion of SDK binding; the scope, duplication and wallet attribution are still only judged by the actual Core additional operation.
final class CitizenWalletAccountIndices {
  const CitizenWalletAccountIndices._(this.indices, this.invalidToken);
  final List<int>? indices;
  final String? invalidToken;
  static CitizenWalletAccountIndices parse(String raw) {
    final tokens = raw
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty);
    final indices = <int>[];
    for (final token in tokens) {
      final value = int.tryParse(token);
      if (value == null) return CitizenWalletAccountIndices._(null, token);
      indices.add(value);
    }
    return CitizenWalletAccountIndices._(List<int>.unmodifiable(indices), null);
  }
}

/// 已接纳调用的关联对象；取消只转发请求，不在宿主伪造底层终态。 / The associated object that has been accepted to the call; cancel the forwarding only request, and do not forge the underlying terminal state on the host.
final class CitizenSdkOperation<T> {
  CitizenSdkOperation({
    required this.operationId,
    required this.result,
    required Future<bool> Function() cancel,
  }) : _cancel = cancel;

  final String operationId;
  final Future<T> result;
  final Future<bool> Function() _cancel;
  Future<bool> cancel() => _cancel();
}

/// SDK拥有的创建准备资源；不含窗口，也不允许直接构造Core句柄。 / The creation preparation resources owned by SDK; windows are not included, and Core handles are not allowed to be directly constructed.

/// 原备份UI所需的受控UTF-8副本；显示关闭后释放，不写日志或明文持久存储。 / The controlled UTF-8 copy required for the original backup UI; the display is closed and released, no log or plaintext persistent storage.

/// 显式私钥查看资源。reveal只表示数据交付，closed才表示真实认证和回调排空。 / Explicit private-key reveal resource. reveal indicates only data delivery; closed indicates actual authentication and callbacks have drained.

/// 平台请求实际凭据的功能事实；宿主决定输入UI，SDK继续负责实际密钥操作。 / The platform requests the functional facts of the actual credentials; the host decides to enter the UI, and the SDK continues to be responsible for the actual key operation.
final class CitizenCredentialChallenge {
  const CitizenCredentialChallenge({
    required this.hostOperationId,
    required this.keyPurpose,
    required this.cancelled,
    this.accountId,
  });
  final BigInt hostOperationId;
  final String keyPurpose;
  final String? accountId;

  /// SDK撤销交付时完成；宿主应关闭自己的输入交互并终结提供者Future。 / The SDK is completed when the delivery is canceled; the host should close its own input interaction and end the provider Future.
  final Future<void> cancelled;
}

/// SDK派生能力支持的BIP39词数；数值直接作为原生合同，不包含界面定义。 / The number of BIP39 words supported by SDK derivation ability; the value is directly used as a native contract and does not include interface definition.
enum CitizenWalletWordCount {
  words12(12),
  words18(18),
  words24(24);

  const CitizenWalletWordCount(this.value);

  final int value;
}

/// 一只无根热钱包的公开资料；不包含 generation、secret owner 或任何秘密。 / The public information of a rootless hot wallet; does not contain generation, secret owner or any secrets.
final class CitizenWalletProfile {
  /// 本SDK热派生序号上界；冷账户目录编号和处理批次不使用此限制。 / The hot derivative serial number of this SDK is above the boundary; the cold account directory number and processing batch do not use this restriction.
  static const int maxAccountIndex = 19890604;
  CitizenWalletProfile({
    required this.walletIndex,
    required this.walletName,
    required this.masterAccountId,
    required this.origin,
    required this.createdAtMillis,
    required this.activeAccountId,
    required List<CitizenAccount> accounts,
  }) : accounts = List<CitizenAccount>.unmodifiable(accounts);

  final int walletIndex;

  /// 钱包级本机标签；与账户0的name独立。 / Wallet-level local label; independent of the name of account 0.
  final String walletName;
  final String masterAccountId;
  final CitizenWalletOrigin origin;
  final BigInt createdAtMillis;
  final String activeAccountId;
  final List<CitizenAccount> accounts;

  CitizenAccount? accountById(String accountId) {
    for (final account in accounts) {
      if (account.accountId == accountId) return account;
    }
    return null;
  }

  /// 现有账户最大序号加一的提示；各签名方式的实际下一序号由核心在操作门内分别计算。 / The prompt of the maximum serial number of the existing account plus one; the actual next serial number of each signature method is calculated separately by the core in the operating door.
  int? get nextAccountIndex {
    if (accounts.isEmpty) return null;
    final maximum = accounts
        .map((account) => account.index)
        .reduce((a, b) => a > b ? a : b);
    return maximum >= maxAccountIndex ? null : maximum + 1;
  }
}

/// 统一钱包目录中的一个公开账户，不包含秘密引用或设备密钥状态。 / A public account in the unified wallet directory does not contain secret references or device key status.
final class CitizenWalletStateAccount {
  CitizenWalletStateAccount({
    required this.signMode,
    required this.walletIndex,
    required this.accountIndex,
    required this.accountId,
    required this.cc58Address,
    required this.name,
    required this.createdAtMillis,
    required this.isDefault,
  });

  final CitizenWalletSignMode signMode;
  final int walletIndex;
  final int? accountIndex;
  final String accountId;
  final String cc58Address;
  final String name;
  final BigInt createdAtMillis;
  final bool isDefault;
}

/// 热钱包和仅公钥冷账户的一次稳定、全局有序公开快照。 / A stable, global and orderly public snapshot of hot wallets and only public key cold accounts.
final class CitizenWalletState {
  CitizenWalletState({
    required this.revision,
    this.activeWalletIndex,
    required this.hotProfile,
    required List<CitizenWalletStateAccount> accounts,
    required this.initializationState,
    required this.cleanupPending,
    List<CitizenWalletDiagnostic> diagnostics = const [],
    List<String> removedAccountIds = const [],
  }) : removedAccountIds = List.unmodifiable(removedAccountIds),
       accounts = List<CitizenWalletStateAccount>.unmodifiable(accounts),
       diagnostics = List<CitizenWalletDiagnostic>.unmodifiable(diagnostics);

  final BigInt revision;

  /// 当前付款钱包，不代表全局默认账户或热钱包内部activeAccountId。 / The current payment wallet does not represent the global default account or the internal activeAccountId of the hot wallet.
  final int? activeWalletIndex;
  final CitizenWalletProfile? hotProfile;
  final List<CitizenWalletStateAccount> accounts;
  final CitizenWalletInitializationState initializationState;
  final bool cleanupPending;
  final List<CitizenWalletDiagnostic> diagnostics;
  final List<String> removedAccountIds;

  /// 删除前仅给宿主登记清理范围；实际提交仍由 Core 验证。 / Before deletion, only the host registers the clearing range; the actual submission is still verified by Core.
  ({List<String> accountIds, Set<int> walletIndexes, bool whole})
  deletionTargets({String? accountId, int? diagnosticIndex}) {
    if (diagnosticIndex != null) {
      final row = diagnostics.firstWhere(
        (value) => value.walletIndex == diagnosticIndex,
      );
      return (
        accountIds: row.cleanupTargets?.accountIds ?? [row.accountId],
        walletIndexes: {row.walletIndex},
        whole: row.cleanupTargets?.deleteWalletWideKey ?? false,
      );
    }
    final row = accounts.firstWhere((value) => value.accountId == accountId);
    final whole =
        row.signMode == CitizenWalletSignMode.hot && row.accountIndex == 0;
    return (
      accountIds: whole
          ? accounts
                .where((value) => value.walletIndex == row.walletIndex)
                .map((value) => value.accountId)
                .toList()
          : [row.accountId],
      walletIndexes: {row.walletIndex},
      whole: whole,
    );
  }

  bool isRemovalSettled(Set<String> ids, Set<int> walletIndexes) =>
      !cleanupPending &&
      !accounts.any((value) => ids.contains(value.accountId)) &&
      !diagnostics.any((value) => walletIndexes.contains(value.walletIndex));

  /// 只连接同一快照内的付款钱包与其账户；热钱包使用钱包锚点而非热当前账户。 / Only connect the payment wallet and its account in the same snapshot; the hot wallet uses the wallet anchor instead of the hot current account.
  CitizenWalletStateAccount? get activeWalletAccount {
    final index = activeWalletIndex;
    if (index == null) return null;
    for (final account in accounts) {
      if (account.walletIndex == index &&
          (account.signMode == CitizenWalletSignMode.cold ||
              account.accountId == hotProfile?.masterAccountId)) {
        return account;
      }
    }
    return null;
  }

  /// 默认账户只能从全局顺序第一项读取；第 1.2 步不提供无授权写入口。 / The default account can only be read from the first item in the global order; step 1.2 does not provide an unauthorized write entrance.
  CitizenWalletStateAccount? get defaultAccount =>
      accounts.isEmpty ? null : accounts.first;
}

/// 账户的公开签名结果，支持 Sr25519 和 ML-DSA-65 签名信封。
final class CitizenWalletSignature {
  CitizenWalletSignature({required this.accountId, required Uint8List bytes})
    : bytes = Uint8List.fromList(bytes) {
    if (this.bytes.length != 64 && this.bytes.length != 5261) {
      throw ArgumentError.value(this.bytes.length, 'bytes', '必须是 64 或 5261 字节');
    }
  }

  final String accountId;
  final Uint8List bytes;
}

enum CitizenAccountDerivation {
  sr25519(1),
  mldsa65(2);

  const CitizenAccountDerivation(this.value);
  final int value;
}

// 定义签名载荷、转换、意图和冷热签完成结果。 / Define the signature load, conversion, intention and hot and cold signature completion results.

/// 公民身份上链确认(对齐 OP_SIGN_CITIZEN_IDENTITY)。 / CITIZENSHIP ON-CHAIN CONFIRMATION (ALIGN OP_SIGN_CITIZEN_IDENTITY).
const int kOpSignCitizenIdentity = 0x10;

/// expires_at 的 `CidRebindAuthorization` 授权签名。 / The `CidRebindAuthorization` authorization signature of expires_at.
const int kOpSignCidRebind = 0x11;

/// 注册局代办首次占号：公民钱包对含创世、CID、目标账户、revision=0 与 expires_at / The first account on behalf of the Registry Bureau: CitizenWallet includes Genesis, CID, target account, revision=0 and expires_at
/// 的 `CidOccupyAuthorization` 授权签名。 / The authorization signature of `CidOccupyAuthorization`.
const int kOpSignCidOccupy = 0x12;

/// 机构登记(对齐 OP_SIGN_INST)。 / Institution registration (align OP_SIGN_INST).
const int kOpSignInst = 0x13;

/// 机构/账户注销凭证(对齐 OP_SIGN_DEREGISTER)。 / Agency/account cancellation voucher (aligned with OP_SIGN_DEREGISTER).
const int kOpSignDeregister = 0x14;

/// L3 支付(对齐 OP_SIGN_L3_PAY)。 / L3 payment (align OP_SIGN_L3_PAY).
const int kOpSignL3Pay = 0x15;

/// 链下批次结算(对齐 OP_SIGN_OFFBANK_BATCH)。 / Off-chain batch settlement (align OP_SIGN_OFFBANK_BATCH).
const int kOpSignOffbankBatch = 0x16;

/// L2 确认(对齐 OP_SIGN_L2_ACK)。 / L2 Confirm (align OP_SIGN_L2_ACK).
const int kOpSignL2Ack = 0x17;

/// 岗位访问授权（对齐 OP_SIGN_ROLE_ACCESS）。 / Post access authorization (align OP_SIGN_ROLE_ACCESS).
const int kOpSignRoleAccess = 0x18;


/// 同一MLS公钥登记；当前CID绑定账户授权，签名域与OP_SIGN_MLS_DEVICE_BIND一致。 / The same MLS public key registration; the current CID binding account is authorized, and the signature domain is consistent with OP_SIGN_MLS_DEVICE_BIND.
const int kOpSignMlsDeviceBind = 0x1C;

/// 广场 BFF 账户敏感动作：注销/退订(对齐 OP_SIGN_SQUARE_ACTION；链下 Worker 验签， / Square BFF account sensitive action: logout/unsubscribe (align OP_SIGN_SQUARE_ACTION; off-chain Worker signature verification,
/// 由当前 `account_id` 对应的 sr25519 账户密钥签名)。 / Signed by the sr25519 account key corresponding to the current `account_id`).
const int kOpSignSquareAction = 0x1D;

/// 本机默认账户切换：由变化前的原默认账户签署完整目标账户顺序。 / Local default account switching: sign the complete target account order from the original default account before the change.

/// 钱包账户签名模式确认：本机私钥签署目标账户、`hot` 模式与一次性挑战。 / Wallet account signature mode confirmation: local private key to sign the target account, `hot` mode and one-time challenge.
/// 只用于钱包本机重标验证，不提交链。 / It is only used for wallet local re-standard verification, not for submission chain.
const int kOpSignWalletMode = 0x23;

/// 产品正式发布授权；调用方按自己的授权业务选择，不按宿主产品分支。 / The product is officially released and authorized; the caller chooses according to its own authorized business, not according to the host product branch.
const int kOpSignPublish = 0x24;

/// 注册局代办换绑：新钱包对完整 `CidRebindAuthorization` 的授权签名；载荷与自助 / Registration Agency Change Binding: The New Wallet'S Authorization Signature For The Complete `CidRebindAuthorization`; Load And Self-Service
/// 换绑相同，签名域与自助换绑 0x11、首次占号 0x12 分离。 / The binding is the same, and the signature domain is separated from the self-service binding 0x11 and the first account 0x12.
const int kOpSignCidAdminRebind = 0x1F;


/// 二进制前缀域统一前缀长度 = GMB(3B) + op_tag(1B) = 4(对齐 BINARY_PREFIX_LEN)。 / Binary prefix domain unified prefix length = GMB(3B) + op_tag(1B) = 4 (align BINARY_PREFIX_LEN).
const int kBinaryPrefixLen = 4;

/// 岗位访问原文中的机构 CID 固定槽长度。
/// 与 runtime `CID_NUMBER_MAX_BYTES`/`ROLE_ACCESS_CID_LEN` 唯一对齐。 / Unique alignment with runtime `CID_NUMBER_MAX_BYTES`/`ROLE_ACCESS_CID_LEN`.
const int kBinaryCidSlotLength = 32;

/// 原始二进制授权载荷中的固定字段长度。 / The fixed field length in the original binary authorization load.
const int kSignerPublicKeyLength = 32;
const int kBinaryNonceLength = 16;

/// 签名域分隔符 GMB(3 字节 ASCII),单源对齐 core_const::GMB。 / Signature domain separator GMB (3-byte ASCII), single-source alignment core_const::GMB.
const List<int> kGmbSignDomain = [0x47, 0x4D, 0x42]; // "GMB"

/// 原有签名载荷原语的封闭输入；这里仅投影字段，不实现哈希或SCALE算法。 / The closed input of the original signature load; only the field is projected here, and the hash or SCALE algorithm is not implemented.
final class CitizenSigningPayload {
  CitizenSigningPayload._(
    this.kind,
    Map<String, Object?> fields,
    Uint8List bytes,
  ) : fieldsJson = jsonEncode(fields),
      payloadBytes = Uint8List.fromList(bytes).asUnmodifiableView();
  final int kind;
  final String fieldsJson;
  final Uint8List payloadBytes;

  factory CitizenSigningPayload.message({
    required int opTag,
    required Uint8List scalePayload,
  }) => CitizenSigningPayload._(1, {'op_tag': opTag}, scalePayload);
  factory CitizenSigningPayload.binaryPrefix(int opTag) =>
      CitizenSigningPayload._(2, {'op_tag': opTag}, Uint8List(0));
  factory CitizenSigningPayload.roleAccess({
    required String cidNumber,
    required Uint8List institutionCode,
    required int kind,
    required Uint8List signerPublicKey,
    required BigInt timestamp,
    required Uint8List nonce,
  }) => CitizenSigningPayload._(3, {
    'cid_number': cidNumber,
    'institution_code': _payloadHex(institutionCode),
    'kind': kind,
    'signer_public_key': _payloadHex(signerPublicKey),
    'timestamp': timestamp.toString(),
    'nonce': _payloadHex(nonce),
  }, Uint8List(0));
  factory CitizenSigningPayload.scaleString(String value) =>
      CitizenSigningPayload._(
        5,
        const {},
        Uint8List.fromList(utf8.encode(value)),
      );
  factory CitizenSigningPayload.u64Le(BigInt value) =>
      CitizenSigningPayload._(6, {'value': value.toString()}, Uint8List(0));
}

String _payloadHex(Uint8List bytes) =>
    '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';

/// 在sr25519签名之前，CitizenSDK应用了独立于产品的变换。 / Product-independent transform applied by CitizenSDK before sr25519 signing.
enum CitizenSigningTransformKind { raw, substrateSigningPayload, blake2Domain }

/// 一个有界变换描述符。 域字节是不透明的协议数据，永远不会被解释为 CitizenSDK的应用程序动作。
/// A bounded transform descriptor. Domain bytes are opaque protocol data and never interpreted as
/// an application action by CitizenSDK.
final class CitizenSigningTransform {
  CitizenSigningTransform.raw()
    : kind = CitizenSigningTransformKind.raw,
      domain = Uint8List(0).asUnmodifiableView();

  CitizenSigningTransform.substrateSigningPayload()
    : kind = CitizenSigningTransformKind.substrateSigningPayload,
      domain = Uint8List(0).asUnmodifiableView();

  CitizenSigningTransform.blake2Domain(Uint8List domain)
    : kind = CitizenSigningTransformKind.blake2Domain,
      domain = Uint8List.fromList(domain).asUnmodifiableView() {
    if (this.domain.isEmpty || this.domain.length > 32) {
      throw ArgumentError.value(this.domain.length, 'domain', '必须包含 1..32 字节');
    }
  }

  final CitizenSigningTransformKind kind;
  final Uint8List domain;
}

enum CitizenExternalSignerTransport { qrV1 }

/// 任何消费者应用程序提供的不透明的签名请求。 / Opaque signing request supplied by any consumer application.
final class CitizenSigningIntent {
  CitizenSigningIntent({
    required this.accountId,
    required Uint8List payload,
    required this.transform,
    this.externalSignerTransport,
    this.opaqueAction = 0,
    this.ttlSeconds = protocol.maxQrRequestLifetimeSeconds,
  }) : payload = Uint8List.fromList(payload).asUnmodifiableView();

  final String accountId;
  final Uint8List payload;
  final CitizenSigningTransform transform;
  final CitizenExternalSignerTransport? externalSignerTransport;

  /// 调用应用程序拥有的QR_V1传输元数据。 核心永远不会允许列表或解码它。 / QR_V1 transport metadata owned by the calling application. Core never allowlists or decodes it.
  final int opaqueAction;
  final int ttlSeconds;
}

sealed class CitizenSigningOutcome {
  const CitizenSigningOutcome({
    required this.accountId,
    required this.payloadHash,
  });

  final String accountId;
  final String payloadHash;
}

final class CitizenSigningCompleted extends CitizenSigningOutcome {
  CitizenSigningCompleted({
    required super.accountId,
    required super.payloadHash,
    required Uint8List signature,
  }) : signature = Uint8List.fromList(signature).asUnmodifiableView() {
    if (this.signature.length != 64 && this.signature.length != 5261) {
      throw ArgumentError.value(
        this.signature.length,
        'signature',
        '必须是 64 或 5261 字节',
      );
    }
  }

  final Uint8List signature;
}

final class CitizenExternalSigningPending extends CitizenSigningOutcome {
  const CitizenExternalSigningPending({
    required super.accountId,
    required super.payloadHash,
    required this.transport,
    required this.expiresAt,
    required this.sessionId,
    required this.transportRequest,
  });

  final CitizenExternalSignerTransport transport;
  final BigInt expiresAt;
  final String sessionId;
  final String transportRequest;
}

// 定义交易准备、执行、历史和准确链上结果的公开模型。 / Define the public model of transaction preparation, execution, history and accurate on-chain results.

enum CitizenTransactionResolution {
  finalizedSuccess,
  finalizedFailed,
  poolRejected,
}

/// 一个SDK拥有的非持久交易准备安全显示给应用程序。 / One SDK-owned, non-persistent transaction preparation safe to show to an application.
///
/// 不透明的本机句柄、签名消息和外在模板故意不跨越 颤动边界。 字节字段被复制，因此呼叫者无法更改与核心绑定的事实。
/// The opaque native handle, signer message and extrinsic template deliberately do not cross the
/// Flutter boundary. Byte fields are copied so callers cannot mutate the facts bound by Core.
final class CitizenPreparedTransaction {
  CitizenPreparedTransaction({
    required this.preparationId,
    required Uint8List sourceAccountId,
    required Uint8List callDataHash,
    required this.bestBlock,
    required this.runtimeSpecNumber,
    required this.transactionFormatNumber,
    required this.nonce,
  }) : sourceAccountId = Uint8List.fromList(
         sourceAccountId,
       ).asUnmodifiableView(),
       callDataHash = Uint8List.fromList(callDataHash).asUnmodifiableView();

  final String preparationId;
  final Uint8List sourceAccountId;
  final Uint8List callDataHash;
  final CitizenBlockRef bestBlock;
  final int runtimeSpecNumber;
  final int transactionFormatNumber;
  final BigInt nonce;
}

/// 消耗一个准备好的不透明交易的安全结果。 / Safe result of consuming one prepared opaque transaction.
sealed class CitizenTransactionExecution {
  CitizenTransactionExecution({
    required this.executionId,
    required Uint8List sourceAccountId,
    required Uint8List callDataHash,
  }) : sourceAccountId = sourceAccountId.asUnmodifiableView(),
       callDataHash = callDataHash.asUnmodifiableView();

  final String executionId;
  final Uint8List sourceAccountId;
  final Uint8List callDataHash;
}

final class CitizenTransactionExternalSigningPending
    extends CitizenTransactionExecution {
  CitizenTransactionExternalSigningPending({
    required super.executionId,
    required Uint8List sourceAccountId,
    required Uint8List callDataHash,
    required this.qrRequest,
    required this.expiresAt,
  }) : super(
         sourceAccountId: Uint8List.fromList(sourceAccountId),
         callDataHash: Uint8List.fromList(callDataHash),
       );

  final String qrRequest;
  final DateTime expiresAt;
}

final class CitizenTransactionExecutionCompleted
    extends CitizenTransactionExecution {
  CitizenTransactionExecutionCompleted({
    required super.executionId,
    required Uint8List sourceAccountId,
    required Uint8List callDataHash,
    required Uint8List transactionHash,
    required this.resolution,
    required this.execution,
    required this.poolRejectionReason,
    required Uint8List? replacementHash,
  }) : transactionHash = Uint8List.fromList(
         transactionHash,
       ).asUnmodifiableView(),
       replacementHash = replacementHash == null
           ? null
           : Uint8List.fromList(replacementHash).asUnmodifiableView(),
       super(
         sourceAccountId: Uint8List.fromList(sourceAccountId),
         callDataHash: Uint8List.fromList(callDataHash),
       );

  final Uint8List transactionHash;
  final CitizenTransactionResolution resolution;
  final CitizenExecution? execution;
  final String? poolRejectionReason;
  final Uint8List? replacementHash;
}

enum CitizenExecutionStatus { success, failed }

/// finalized 块中与确切 extrinsic index 对应的 Runtime 执行结论。 / The Runtime execution conclusion corresponding to the exact extrinsic index in the finalized block.
final class CitizenExecution {
  const CitizenExecution({
    required this.status,
    required this.block,
    required this.extrinsicIndex,
    required this.dispatchVariant,
    required this.palletIndex,
    required this.errorIndex,
  });

  final CitizenExecutionStatus status;
  final CitizenBlockRef block;
  final int extrinsicIndex;
  final int? dispatchVariant;
  final int? palletIndex;
  final int? errorIndex;
}

/// CitizenSDK提交的独立于产品的交易的持久状态。 / Durable status of a product-independent transaction submitted by CitizenSDK.
enum CitizenTransactionHistoryStatus {
  pending,
  inBlock,
  poolRejected,
  finalizedSuccess,
  finalizedFailed,
}

/// 一个SDK提交的不透明RuntimeCall的公共白名单投影。 / Public whitelist projection of one SDK-submitted opaque RuntimeCall.
///
/// 应用含义，如目的地、金额、备注、方向和 托盘/事件名称仍归集成应用程序所有。
/// Application meanings such as destination, amount, remark, direction and
/// pallet/event names remain owned by the integrating application.
final class CitizenTransactionHistoryRecord {
  const CitizenTransactionHistoryRecord({
    required this.executionId,
    required this.sourceAccountId,
    required this.callDataHash,
    required this.transactionHash,
    required this.status,
    required this.block,
    required this.execution,
    required this.replacementHash,
    required this.createdAtMillis,
    required this.updatedAtMillis,
    required this.poolRejectionReason,
  });

  final String executionId;
  final String sourceAccountId;
  final String callDataHash;
  final String transactionHash;
  final CitizenTransactionHistoryStatus status;
  final CitizenBlockRef? block;
  final CitizenExecution? execution;
  final String? replacementHash;
  final BigInt createdAtMillis;
  final BigInt updatedAtMillis;
  final String? poolRejectionReason;
}

/// 表单意图由原生 SDK 解析并绑定轻节点已验证快照。
final class CitizenOnchainTransferDraft {
  const CitizenOnchainTransferDraft({
    required this.sourceAccountId,
    required this.address,
    required this.amountFen,
    required this.remark,
    this.recipientCid,
    this.payerCid,
  });

  final String sourceAccountId;
  final String address;
  final BigInt amountFen;
  final String remark;
  final String? recipientCid;
  final String? payerCid;

  Map<String, Object?> _wire() => {
    'sourceAccountId': sourceAccountId,
    'address': address,
    'amountFen': amountFen.toString(),
    'remark': remark,
    'recipientCid': recipientCid,
    'payerCid': payerCid,
  };
}

/// 预览内容来自同一个 SDK 转账会话，确认时仅交付 transferId。
final class CitizenOnchainTransferPreview {
  const CitizenOnchainTransferPreview({
    required this.transferId,
    required this.genesisHash,
    required this.payerAccountId,
    required this.payerAddress,
    required this.recipientAccountId,
    required this.recipientAddress,
    required this.amountFen,
    required this.feeFen,
    required this.balanceFen,
    required this.existentialDepositFen,
    required this.remark,
    required this.callDataHash,
    this.recipientCid,
  });

  final String transferId;
  final String genesisHash;
  final String payerAccountId;
  final String payerAddress;
  final String recipientAccountId;
  final String recipientAddress;
  final String? recipientCid;
  final BigInt amountFen;
  final BigInt feeFen;
  final BigInt balanceFen;
  final BigInt existentialDepositFen;
  final String remark;
  final String callDataHash;
}

abstract interface class CitizenOnchainTransfers {
  Future<CitizenOnchainTransferPreview> previewOnchainTransfer(
    CitizenOnchainTransferDraft draft,
  );
  Future<CitizenTransactionExecution> confirmOnchainTransfer(String id);
  Future<void> cancelOnchainTransfer(String id);
  Future<CitizenTransactionExecutionCompleted>
  consumePreparedTransactionQrResponse(String executionId, String response);
  Future<void> cancelPreparedTransactionExecution(String executionId);
  Future<CitizenTransactionHistoryRecord?> getOnchainTransferRecord(
    CitizenOnchainTransferPreview transfer,
  );
  Stream<CitizenTransactionHistoryRecord> watchOnchainTransfer(
    CitizenOnchainTransferPreview transfer,
  );
}

/// 来自CitizenSDK本地执行存储的确定性最新第一页。 / Deterministic newest-first page from CitizenSDK's local execution store.
final class CitizenTransactionHistoryPage {
  CitizenTransactionHistoryPage({
    required this.revision,
    required List<CitizenTransactionHistoryRecord> records,
    required this.nextBeforeExecutionId,
  }) : records = List<CitizenTransactionHistoryRecord>.unmodifiable(records);

  final BigInt revision;
  final List<CitizenTransactionHistoryRecord> records;
  final String? nextBeforeExecutionId;
}

/// 已验证本金转移。备注事件与前序本金事件一对一配对，保留本金事件索引。 / The principal transfer has been verified. The note event is paired one-on-one with the previous principal event, and the principal event index is retained.
typedef CitizenTransferFact = ({
  String fromAccountId,
  String toAccountId,
  BigInt amountFen,
  String? remark,
  int eventIndex,
  int? extrinsicIndex,
  String? transactionHash,
});

/// 一次已验证的实际扣费，按付款账户及事件索引保留每条 FeePaid。 / A verified actual deduction will keep each FeePaid according to the payment account and event index.
typedef CitizenFeeFact = ({
  String accountId,
  BigInt feeFen,
  int eventIndex,
  int? extrinsicIndex,
  String? transactionHash,
  CitizenExecutionStatus? status,
});

/// finalized 区块结束阶段的铸块奖励，不属于普通交易提交。 / The casting reward at the end stage of the finalized block does not belong to the ordinary transaction submission.
typedef CitizenRewardFact = ({
  String accountId,
  String minerAccountId,
  BigInt amountFen,
  int eventIndex,
});

/// SDK 对同一 finalized 块交付的转账、实际收费和铸块奖励。 / SDK's transfer, actual charge and casting reward for the same finalized block delivery.
final class CitizenWalletBlockEvents {
  CitizenWalletBlockEvents({
    required this.block,
    required List<CitizenTransferFact> transfers,
    required List<CitizenFeeFact> fees,
    required List<CitizenRewardFact> rewards,
  }) : transfers = List.unmodifiable(transfers),
       fees = List.unmodifiable(fees),
       rewards = List.unmodifiable(rewards);

  final CitizenBlockRef block;
  final List<CitizenTransferFact> transfers;
  final List<CitizenFeeFact> fees;
  final List<CitizenRewardFact> rewards;
}

// 定义Dart生命周期、状态失效和受控资源事件。 / Define Dart lifecycle, state failure and controlled resource events.

sealed class CitizenSdkEvent {
  const CitizenSdkEvent({required this.sequence});

  final int sequence;
}

/// 绑定内部消费的非秘密认证挑战；不向CitizenSdk.events公共流重放。 / Non-secret authentication challenge that binds internal consumption; do not replay to CitizenSdk.events public streaming.
final class CitizenSdkCredentialRequest extends CitizenSdkEvent {
  const CitizenSdkCredentialRequest({
    required super.sequence,
    required this.hostOperationId,
    required this.keyPurpose,
    this.accountId,
  });
  final BigInt hostOperationId;
  final String keyPurpose;
  final String? accountId;
}

/// 实际Host已撤销此挑战；不包含输入、认证结果或设备秘密。 / The actual Host has revoked this challenge; it does not include input, authentication results or device secrets.
final class CitizenSdkCredentialCancelled extends CitizenSdkEvent {
  const CitizenSdkCredentialCancelled({
    required super.sequence,
    required this.hostOperationId,
  });
  final BigInt hostOperationId;
}

/// 历史已变化；通过现有历史查询读取最新快照，不携带账户秘密或借用能力版本。 / The history has changed; read the latest snapshot through the existing history query, without carrying account secrets or borrowing ability versions.
final class CitizenSdkHistoryChanged extends CitizenSdkEvent {
  const CitizenSdkHistoryChanged({required super.sequence});
}

/// 钱包可能发生持久变化；接收者回读SDK目录，不能从通知推断写入成功。 / There may be persistent changes in the wallet; the recipient reads back the SDK directory and cannot infer from the notification that the writing is successful.
final class CitizenSdkWalletChanged extends CitizenSdkEvent {
  const CitizenSdkWalletChanged({required super.sequence});
}

/// 仅按实例内资源路由；不承载UI定义，不复用Core的钱包失效事件编号。 / Only route according to the resources in the instance; do not carry UI definitions, and do not reuse the wallet failure event number of Core.
final class CitizenSdkQrCaptureEvent extends CitizenSdkEvent {
  const CitizenSdkQrCaptureEvent({
    required super.sequence,
    required this.resourceId,
    this.result,
    this.error,
    this.preview,
    this.progress,
    this.closed = false,
  });
  final String resourceId;
  final CitizenQrScanResult? result;
  final CitizenSdkException? error;
  final CitizenQrPreview? preview;
  final int? progress;
  final bool closed;
}

/// 私钥真实请求已排空；资源所有者立即清屏/清零，不携带私钥或认证结果。 / The actual private-key request has drained; the resource owner immediately clears the display/bytes, carrying no private key or authentication result.
final class CitizenSdkPrivateKeyClosed extends CitizenSdkEvent {
  const CitizenSdkPrivateKeyClosed({
    required super.sequence,
    required this.resourceId,
  });
  final String resourceId;
}

/// 同一 SDK 轻节点已经验证的新 finalized block。 / The new finalized block that has been verified by the same SDK light node.
final class CitizenSdkFinalizedBlockChanged extends CitizenSdkEvent {
  const CitizenSdkFinalizedBlockChanged({
    required super.sequence,
    required this.finalized,
  });

  final CitizenBlockRef finalized;
}

final class CitizenSdkLifecycleChanged extends CitizenSdkEvent {
  const CitizenSdkLifecycleChanged({
    required super.sequence,
    required this.lifecycle,
  });

  final CitizenSdkLifecycle lifecycle;
}

final class CitizenSdkCapabilitiesChanged extends CitizenSdkEvent {
  const CitizenSdkCapabilitiesChanged({
    required super.sequence,
    required this.snapshot,
  });

  final CitizenCapabilitySnapshot snapshot;
}

// 定义Dart公开错误、通用失败阶段和安全诊断数据。 / Define Dart public error, general failure stage and security diagnosis data.

/// 与 CitizenSDK C ABI 4 一一对应的稳定错误分类。 / Stable error classification corresponding to CitizenSDK C ABI 2 one by one.
enum CitizenSdkErrorCode {
  invalidArgument,
  invalidHandle,
  invalidState,
  unsupported,
  unavailable,
  notReady,
  notFound,
  conflict,
  integrity,
  authenticationCancelled,
  authenticationRequired,
  keyInvalidated,
  permissionDenied,
  storage,
  network,
  decode,
  timeout,
  busy,
  queueFull,
  internal,
  panic,
  cancelled,
}

/// 与错误类别正交的通用失败阶段；数值由 C ABI 冻结，不能承载 App 业务语义。 / The general failure stage orthogonal to the error category; the value is frozen by C ABI and cannot carry the semantics of App business.
enum CitizenSdkFailureStage {
  admission,
  validation,
  authentication,
  persistence,
  provider,
  verification,
  cancellation,
  teardown,
}

/// 原生 Core、宿主服务或严格 channel 解码返回的稳定异常。 / Stable anomalies returned by native Core, host service or strict channel decoding.
final class CitizenSdkException implements Exception {
  const CitizenSdkException({
    required this.code,
    CitizenSdkFailureStage? stage,
    required this.message,
    this.method,
    this.sessionId,
    this.requestSequence,
  }) : _stage = stage;

  final CitizenSdkErrorCode code;
  final CitizenSdkFailureStage? _stage;
  CitizenSdkFailureStage get stage =>
      _stage ??
      switch (code) {
        CitizenSdkErrorCode.invalidArgument ||
        CitizenSdkErrorCode.decode => CitizenSdkFailureStage.validation,
        CitizenSdkErrorCode.authenticationCancelled ||
        CitizenSdkErrorCode.authenticationRequired ||
        CitizenSdkErrorCode.keyInvalidated ||
        CitizenSdkErrorCode.permissionDenied =>
          CitizenSdkFailureStage.authentication,
        CitizenSdkErrorCode.storage => CitizenSdkFailureStage.persistence,
        CitizenSdkErrorCode.unavailable ||
        CitizenSdkErrorCode.network ||
        CitizenSdkErrorCode.timeout => CitizenSdkFailureStage.provider,
        CitizenSdkErrorCode.integrity => CitizenSdkFailureStage.verification,
        CitizenSdkErrorCode.cancelled => CitizenSdkFailureStage.cancellation,
        CitizenSdkErrorCode.internal ||
        CitizenSdkErrorCode.panic => CitizenSdkFailureStage.teardown,
        _ => CitizenSdkFailureStage.admission,
      };
  final String message;

  /// 失败跨公开调用边界后，必须属于现行通道方法闭集；边界前可为空。 / After failing to cross the public call boundary, it must belong to the current channel method closed set; it can be empty before the boundary.
  final String? method;
  final String? sessionId;
  final int? requestSequence;

  @override
  String toString() =>
      'CitizenSdkException(${code.name}/${stage.name}${method == null ? '' : '@$method'}): $message';
}

/// SDK安全诊断只携带闭集事实；不接受异常原文、账户或秘密。 / SDK security diagnosis only carries closed set facts; abnormal original text, account or secret are not accepted.
final class CitizenSdkDiagnostic {
  const CitizenSdkDiagnostic._(
    this.method,
    this.phase,
    this.code,
    this.stage,
    this.point,
    this.elapsedMillis,
  );
  final String method;
  final String phase;
  final int code;
  final int stage;
  final String point;
  final int elapsedMillis;
  static const methods = {
    'open',
    'start',
    'stop',
    'getSyncStatus',
    'getWalletState',
    'inspectWallets',
    'releaseWalletInspection',
    'cancelOperation',
  };
  static const points = {
    'NONE',
    'ADMISSION',
    'LOCAL_READ',
    'RESULT_READY',
    'SDK_RESULT',
    'SWIFT_ENCODE',
    'DART_DECODE',
    'RESOURCE_RELEASE',
    'RESTORE',
    'BEGIN',
    'PUBLISH_BEGIN',
    'PROVIDER_START',
    'REFRESH',
    'COMPLETE',
    'SERVICES',
    'PUBLISH_COMPLETE',
  };
  factory CitizenSdkDiagnostic.decode(Object? input) {
    if (input is! List<Object?> ||
        input.length != 6 ||
        !methods.contains(input[0]) ||
        !{'ADMISSION', 'BEGIN', 'DECODE', 'COMPLETE'}.contains(input[1]) ||
        input[2] is! int ||
        (input[2] as int) < 0 ||
        (input[2] as int) > 22 ||
        input[3] is! int ||
        (input[3] as int) < 0 ||
        (input[3] as int) > 8 ||
        !points.contains(input[4]) ||
        input[5] is! int ||
        (input[5] as int) < 0 ||
        (input[5] as int) > 86400000) {
      throw const CitizenSdkException(
        code: CitizenSdkErrorCode.decode,
        message: 'SDK安全诊断结构无效',
      );
    }
    return CitizenSdkDiagnostic._(
      input[0] as String,
      input[1] as String,
      input[2] as int,
      input[3] as int,
      input[4] as String,
      input[5] as int,
    );
  }
  @override
  String toString() =>
      'method=$method phase=$phase code=$code stage=$stage point=$point elapsed_ms=$elapsedMillis';
}

// 表示SDK生命周期、验证区块、同步状态及System事件。 / Indicates SDK lifecycle, verification block, synchronization status and System event.

/// CitizenSDK 实例的稳定生命周期。 / The stable lifecycle of CitizenSDK instance.
enum CitizenSdkLifecycle {
  created,
  importingState,
  starting,
  running,
  startFailed,
  stopped,
  disposed,
}

enum CitizenBlockFinality { best, finalized }

/// 已由 Core 验证的块引用。 / Block references that have been verified by Core.
final class CitizenBlockRef {
  const CitizenBlockRef({
    required this.hash,
    required this.number,
    required this.finality,
  });

  final String hash;
  final BigInt number;
  final CitizenBlockFinality finality;
}

/// 同一个轻节点快照中的同步、可用性和链头事实。 / Synchronization, availability and chain head facts in the same light node snapshot.
final class CitizenChainSyncStatus {
  const CitizenChainSyncStatus({
    required this.peerCount,
    required this.isSyncing,
    required this.isUsable,
    required this.best,
    required this.finalized,
    this.diagnosticRequestId,
  });

  final BigInt peerCount;
  final bool isSyncing;
  final bool isUsable;
  final CitizenBlockRef best;
  final CitizenBlockRef finalized;
  final int? diagnosticRequestId;
}

/// 一个准确块的已验证 Header；digest 是完整 SCALE Digest，不承载应用业务语义。 / A verified Header of an accurate block; digest is a complete SCALE Digest and does not carry application business semantics.
final class CitizenBlockHeader {
  CitizenBlockHeader({
    required this.block,
    required this.parentHash,
    required this.stateRoot,
    required this.extrinsicsRoot,
    required Uint8List digest,
  }) : digest = Uint8List.fromList(digest).asUnmodifiableView();

  final CitizenBlockRef block;
  final String parentHash;
  final String stateRoot;
  final String extrinsicsRoot;
  final Uint8List digest;
}

/// 一个准确块中保持顺序的 opaque SCALE extrinsic 字节。 / An opaque SCALE extrinsic byte that maintains the order in an accurate block.
final class CitizenBlockBody {
  CitizenBlockBody({required this.block, required List<Uint8List> extrinsics})
    : extrinsics = List<Uint8List>.unmodifiable(
        extrinsics.map(
          (value) => Uint8List.fromList(value).asUnmodifiableView(),
        ),
      );

  final CitizenBlockRef block;
  final List<Uint8List> extrinsics;

  /// 仅使用本块已验证正文中该索引的完整 SCALE extrinsic。 / Only use the complete SCALE extrinsic of the index in the verified body of this block.
  String transactionHashAt(int index) {
    if (index < 0 || index >= extrinsics.length) {
      throw const FormatException('事件交易索引超出已验证区块正文');
    }
    return _payloadHex(
      _chainCodec({'op': 'blake2b256', 'value': extrinsics[index]}),
    );
  }
}

/// 一个已解码的 System.Events 记录。空 extrinsicIndex 表示区块级阶段。 / A decoded System.Events record. Empty extrinsicIndex indicates the block-level stage.
final class CitizenSystemEvent {
  const CitizenSystemEvent({
    required this.eventIndex,
    required this.extrinsicIndex,
    required this.pallet,
    required this.name,
    required this.fields,
  });

  final int eventIndex;
  final int? extrinsicIndex;
  final String pallet;
  final String name;

  /// 按 metadata 保留字段名和容器。SCALE 整数采用十进制字符串。 / Keep the field name and container by metadata. SCALE integers use decimal strings.
  final Object? fields;

  Object? _field(String name) {
    final values = fields;
    if (values is! Map<String, Object?> || !values.containsKey(name)) {
      throw FormatException('$pallet.${this.name} 缺少命名字段 $name');
    }
    return values[name];
  }

  /// 按透明包装读取 metadata 字节序列，拒绝超出 u8 的字段。 / Read the metadata byte sequence according to the transparent package, and reject the field beyond u8.
  Uint8List fieldBytes(String name) {
    var value = _field(name);
    while (value is List<Object?> &&
        value.length == 1 &&
        value.single is List<Object?>) {
      value = value.single;
    }
    if (value is! List<Object?>) throw FormatException('$name 不是字节序列');
    return Uint8List.fromList([
      for (final item in value) _eventByte(item, name),
    ]);
  }

  BigInt fieldUnsigned(String name) {
    var value = _field(name);
    while (value is List<Object?> && value.length == 1) {
      value = value.single;
    }
    final number = value is String ? BigInt.tryParse(value) : null;
    if (number == null || number.isNegative || number.bitLength > 128) {
      throw FormatException('$name 不是 u128');
    }
    return number;
  }

  static int _eventByte(Object? value, String name) {
    final number = value is String ? int.tryParse(value) : null;
    if (number == null || number < 0 || number > 255) {
      throw FormatException('$name 含非 u8 字段');
    }
    return number;
  }
}

/// 同一准确块上的 Runtime 版本与完整 SCALE metadata。 / Runtime version and complete SCALE metadata on the same accurate block.
final class CitizenRuntimeContext {
  CitizenRuntimeContext({
    required this.block,
    required this.specVersion,
    required this.transactionVersion,
    required Uint8List metadata,
  }) : metadata = Uint8List.fromList(metadata).asUnmodifiableView();

  final CitizenBlockRef block;
  final int specVersion;
  final int transactionVersion;
  final Uint8List metadata;

  /// 从本块 metadata 读取无符号整数常量。缺失或类型不符时失败。 / Read unsigned integer constants from the metadata of this block. Failure when missing or the type does not match.
  BigInt unsignedConstant(String pallet, String name) => BigInt.parse(
    utf8.decode(
      _chainCodec({
        'op': 'unsigned_constant',
        'pallet': pallet,
        'name': name,
      }, metadata),
    ),
  );

  Uint8List storageKey(
    String pallet,
    String entry, [
    List<Object> keys = const [],
  ]) => _chainCodec({
    'op': 'storage',
    'pallet': pallet,
    'entry': entry,
    'keys': keys.map(_scaleField).toList(),
  }, metadata);

  Object? decodeStorage(String pallet, String entry, Uint8List value) =>
      jsonDecode(
        utf8.decode(
          _chainCodec({
            'op': 'decode_storage',
            'pallet': pallet,
            'entry': entry,
            'value': value,
          }, metadata),
        ),
      );

  List<Uint8List> cidBindingKeys(String cid) =>
      (jsonDecode(
                utf8.decode(
                  _chainCodec({'op': 'cid_binding_keys', 'cid': cid}, metadata),
                ),
              )
              as List)
          .map(_bytes)
          .toList(growable: false);

  ({Uint8List account, List<Uint8List> backups})?
  decodeCidBinding(List<Uint8List?> rows) {
    final decoded = jsonDecode(
      utf8.decode(
        _chainCodec({'op': 'decode_cid_binding', 'rows': rows}, metadata),
      ),
    );
    if (decoded == null) return null;
    final binding = _map(decoded);
    return (
      account: _bytes(binding['account']),
      backups: (binding['backups'] as List).map(_bytes).toList(growable: false),
    );
  }

  bool verifyCidBinding(String cid, int count, List<Uint8List?> rows) =>
      _chainCodec({
        'op': 'verify_cid_binding',
        'cid': cid,
        'count': count,
        'rows': rows,
      }).single ==
      1;

  /// 纯解码使用此 context 的 metadata，链上来源由 getFinalizedEvents 核验。 / Pure decoding uses the metadata of this context, and the on-chain source is verified by getFinalizedEvents.
  List<CitizenSystemEvent> decodeSystemEvents(Uint8List bytes) {
    final decoded =
        jsonDecode(utf8.decode(_NativeValues.events(metadata, bytes))) as List;
    return List.unmodifiable(
      decoded.map((raw) {
        final event = _map(raw);
        return CitizenSystemEvent(
          eventIndex: event['event_index'] as int,
          extrinsicIndex: event['extrinsic_index'] as int?,
          pallet: event['pallet'] as String,
          name: event['name'] as String,
          fields: event['fields'],
        );
      }),
    );
  }

  Uint8List encodeCall(String pallet, String method, Object args) =>
      _chainCodec({
        'op': 'call',
        'pallet': pallet,
        'method': method,
        'args': _scaleField(args),
      }, metadata);
}

/// 可显式导入/导出的 smoldot finalized database；不是旧 App 钱包迁移格式。 / Smoldot finalized database that can be explicitly imported/exported; not the old App wallet migration format.
final class CitizenChainState {
  CitizenChainState({
    required this.formatVersion,
    required this.finalized,
    required Uint8List database,
  }) : database = Uint8List.fromList(database).asUnmodifiableView();

  final int formatVersion;
  final CitizenBlockRef finalized;
  final Uint8List database;
}

/// finalized 块上的账户余额，单位均为整数分。 / The account balance on the finalized block is in integer points.
final class CitizenAccountBalance {
  const CitizenAccountBalance({
    required this.accountId,
    required this.block,
    required this.freeFen,
    required this.reservedFen,
    required this.totalFen,
  });

  final String accountId;
  final CitizenBlockRef block;
  final BigInt freeFen;
  final BigInt reservedFen;
  final BigInt totalFen;
}

/// best 块 Runtime 的精确账户 nonce；它不是交易池 nonce 租约。 / The exact account of the best block Runtime is none; it is not a trading pool nonce lease.
final class CitizenAccountNonce {
  const CitizenAccountNonce({
    required this.accountId,
    required this.bestBlock,
    required this.nonce,
  });

  final String accountId;
  final CitizenBlockRef bestBlock;
  final BigInt nonce;
}

/// 同一 best 块读取的链上费率、最低费用、共享 FLAT_FEE 和存续金额，单位为分。 / The on-chain rate, minimum fee, shared FLAT_FEE and remaining amount read by the same best block, in points.
final class CitizenFeeSnapshot {
  const CitizenFeeSnapshot({
    required this.bestBlock,
    required this.feeRateParts,
    required this.minimumFeeFen,
    required this.existentialDepositFen,
    required this.FLAT_FEE,
    required this.feeFen,
    required this.minimumSelfPayFen,
  });

  final CitizenBlockRef bestBlock;
  final int feeRateParts;
  final BigInt minimumFeeFen;
  final BigInt existentialDepositFen;
  // ignore: non_constant_identifier_names
  final BigInt FLAT_FEE;
  final BigInt feeFen;
  final BigInt minimumSelfPayFen;
}

final _fenScale = BigInt.from(100);
final _maxFen = (BigInt.one << 128) - BigInt.one;
final _amountPattern = RegExp(
  r'^(-?)(\d{1,3}(?:,\d{3})+|\d*)(?:\.(\d{0,2}))?$',
);
final _thousands = RegExp(r'\B(?=(\d{3})+(?!\d))');

/// 解析公民链金额文本，精确返回分。无效格式、超精度和溢出返回空。 / Parse the CitizenChain amount text and return the score accurately. Invalid format, super precision and overflow return empty.
BigInt? parseFen(String text) {
  final match = _amountPattern.firstMatch(text.trim());
  if (match == null) return null;
  final whole = match.group(2)!.replaceAll(',', '');
  final fraction = match.group(3) ?? '';
  if (whole.isEmpty && fraction.isEmpty) return null;
  final fen = BigInt.parse('$whole${fraction.padRight(2, '0')}');
  if (fen > _maxFen) return null;
  return match.group(1)!.isEmpty ? fen : -fen;
}

/// 按整数分展示公民链金额。单位由调用方附加。 / Display the amount of CitizenChain in whole numbers. The unit is attached by the caller.
String formatFen(BigInt fen, {bool group = true, bool trimZeros = false}) {
  final value = fen.abs();
  final whole = (value ~/ _fenScale).toString();
  final digits = group ? _groupAmount(whole) : whole;
  final fraction = (value % _fenScale).toString().padLeft(2, '0');
  final suffix = trimZeros
      ? fraction.replaceFirst(RegExp(r'0+$'), '')
      : fraction;
  final sign = fen.isNegative ? '-' : '';
  return suffix.isEmpty ? '$sign$digits' : '$sign$digits.$suffix';
}

/// 对金额输入的整数部分分组，保留编辑中的小数点和尾零。 / Group the integer part of the amount entered, and keep the decimal point and the last zero in the editing.
String? groupAmountInput(String text) {
  final match = _amountPattern.firstMatch(text.replaceAll(',', ''));
  if (match == null || match.group(1)!.isNotEmpty) return null;
  final whole = _groupAmount(match.group(2)!);
  final fraction = match.group(3);
  return fraction == null ? whole : '$whole.$fraction';
}

String _groupAmount(String digits) =>
    digits.replaceAllMapped(_thousands, (_) => ',');

/// 按清算协议使用收款方基点费率计算费用，乘积遵循 u128 检查。 / The fee is calculated according to the liquidation agreement using the base point rate of the payee, and the product follows the u128 check.
BigInt offbankFeeFen(BigInt amountFen, int rateBp, int minFeeFen) {
  if (amountFen <= BigInt.zero ||
      rateBp <= 0 ||
      rateBp > 0xffffffff ||
      minFeeFen <= 0) {
    throw ArgumentError('清算金额、费率或最低费无效');
  }
  final numerator = amountFen * BigInt.from(rateBp);
  if (numerator > _maxFen) throw ArgumentError('清算费用计算超出 u128');
  final rounded = (numerator + BigInt.from(5000)) ~/ BigInt.from(10000);
  final minimum = BigInt.from(minFeeFen);
  return rounded < minimum ? minimum : rounded;
}

typedef CitizenScaleEncoded = ({Uint8List scale});
typedef CitizenScaleVariant = ({String variant, List<Object> fields});

Map<String, Object> _scaleField(Object value) {
  final (kind, data) = switch (value) {
    Uint8List() => ('bytes', value),
    (scale: final Uint8List bytes) => ('encoded', bytes),
    BigInt() || int() => ('integer', value.toString()),
    bool() => ('bool', value),
    String() => ('text', value),
    (variant: final String name, fields: final List<Object> fields) => (
      'variant',
      [name, fields.map(_scaleField).toList()],
    ),
    List<Object>() => ('sequence', value.map(_scaleField).toList()),
    _ => throw ArgumentError('不支持的 SCALE 值'),
  };
  return {'kind': kind, 'value': data};
}

/// 不含业务字段的 SCALE 原语，交易和存储共享同一实现。 / The SCALE original language does not include business fields, and transactions and storage sharing are implemented in the same way.
abstract final class CitizenScale {
  static Uint8List twox128(String value) =>
      _chainCodec({'op': 'twox128', 'value': value});
  static Uint8List blake2b128(List<int> value) =>
      _chainCodec({'op': 'blake2b128', 'value': value});
  static Uint8List blake2b256(List<int> value) =>
      _chainCodec({'op': 'blake2b256', 'value': value});

  static Uint8List compact(Object value) {
    if (value is! int && value is! BigInt) throw ArgumentError('需要 SCALE 整数');
    return _chainCodec({'op': 'compact', 'value': value.toString()});
  }

  static (int, int) readCompact(Uint8List input, int offset) {
    if (offset < 0 || offset >= input.length) {
      throw const FormatException('Compact 缺少输入');
    }
    final end = offset + 17 < input.length ? offset + 17 : input.length;
    try {
      final value =
          jsonDecode(
                utf8.decode(
                  _chainCodec({
                    'op': 'read_compact',
                    'value': Uint8List.sublistView(input, offset, end),
                  }),
                ),
              )
              as List;
      final number = BigInt.parse(value.first as String);
      if (!number.isValidInt) throw const FormatException('Compact 超出整数范围');
      return (number.toInt(), value.last as int);
    } on CitizenSdkException {
      throw const FormatException('Compact SCALE 无效');
    }
  }

  static Uint8List unsigned(BigInt value, int width) {
    if (width <= 0 ||
        width > 16 ||
        value.isNegative ||
        value.bitLength > width * 8) {
      throw ArgumentError('SCALE 无符号整数超出范围');
    }
    return Uint8List.fromList(
      List.generate(width, (i) => (value >> (8 * i)).toUnsigned(8).toInt()),
    );
  }

  static BigInt readUnsigned(Uint8List input, int offset, int width) {
    if (offset < 0 ||
        width <= 0 ||
        width > 16 ||
        width > input.length - offset) {
      throw const FormatException('SCALE 无符号整数长度无效');
    }
    var value = BigInt.zero;
    for (var i = width - 1; i >= 0; i--) {
      value = (value << 8) | BigInt.from(input[offset + i]);
    }
    return value;
  }

  static Uint8List storagePrefix(String pallet, String entry) =>
      Uint8List.fromList([...twox128(pallet), ...twox128(entry)]);
}

/// 宿主按业务顺序交付字段；字节和固定宽度规则归 SDK。 / The host delivers fields in business order; bytes and fixed width rules belong to SDK.
final class CitizenScaleWriter {
  final _bytes = BytesBuilder(copy: false);
  void write(List<int> bytes) => _bytes.add(bytes);
  void pushByte(int value) {
    if (value < 0 || value > 255) throw ArgumentError('SCALE 字节超出范围');
    _bytes.addByte(value);
  }

  Uint8List toBytes() => _bytes.toBytes();
  CitizenScaleEncoded get fields => (scale: toBytes());
}

typedef CitizenCallBuilder =
    Future<Uint8List> Function(String pallet, String method, Object fields);

// 网络快照只由Core校验；实例始终持有自己的不可变国家文件。 / Only Core validates network snapshots; each instance always owns its immutable country file.
final class CitizenCountry implements protocol.ReviewNetwork {
  CitizenCountry._(Map<String, dynamic> info)
    : id = info['id'] as String,
      name = info['name'] as String,
      genesisHash = info['genesisHash'] as String?,
      cc58Format = info['cc58Format'] as int?,
      tokenSymbol = info['tokenSymbol'] as String?,
      tokenDecimals = info['tokenDecimals'] as int?,
      countryCode = info['countryCode'] as String,
      countryName = Map.unmodifiable(
        Map<String, String>.from(info['countryName'] as Map),
      ),
      enabled = info['enabled'] as bool,
      status = info['status'] as String;
  @override
  final String id;
  @override
  final String name;
  @override
  final String? genesisHash;
  @override
  final int? cc58Format;
  @override
  final String? tokenSymbol;
  @override
  final int? tokenDecimals;
  @override
  String get title => '${countryName['short_name_zh']}公民链';
  @override
  final String countryCode;

  /// 本国语言、中文、英文的全称和简称，六字段名与登记表一致。 / Native, Chinese and English full/short names use the registry's six keys.
  @override
  final Map<String, String> countryName;
  final bool enabled;
  final String status;
}

final class CitizenNetwork {
  CitizenNetwork._(this.countryCode, this.configurationData, this._info);
  factory CitizenNetwork.fromConfiguration(
    String countryCode,
    Uint8List data, {
    int modules = CitizenSdkModules.full,
  }) {
    final decoded = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    final properties = Map<String, dynamic>.from(decoded['properties'] as Map);
    return CitizenNetwork._(
      countryCode,
      Uint8List.fromList(data).asUnmodifiableView(),
      Map.unmodifiable({
        ...properties,
        'chainId': decoded['id'],
        'protocolId': decoded['protocolId'],
      }),
    );
  }

  final String countryCode;
  final Uint8List configurationData;
  final Map<String, dynamic> _info;
  String get chainId => _info['chainId'] as String;
  Map<String, String> get countryName =>
      Map.unmodifiable(Map<String, String>.from(_info['countryName'] as Map));
  String get protocolId => _info['protocolId'] as String;
  String get genesisHash => _info['genesisHash'] as String;
  int get cc58Prefix => _info['cc58Format'] as int;
  String get tokenSymbol => _info['tokenSymbol'] as String;
  int get tokenDecimals => _info['tokenDecimals'] as int;
  String? get bootstrapUrl => _info['bootstrapUrl'] as String?;
  String get apiUrl => _info['apiUrl'] as String;
  String get mediaUrl => _info['mediaUrl'] as String;
  String get _scope => '$chainId-${genesisHash.replaceFirst("0x", "")}';
}

/// 网络身份和持久空间共同限定缓存与异步结果的归属。 / Network identity and persistent space jointly constrain ownership of caches and asynchronous results.
final class CitizenStorageScope {
  CitizenStorageScope(this.network, this.value) {
    if (!value.startsWith('${network._scope}/')) {
      throw ArgumentError('存储空间不属于所选网络');
    }
    final id = value.substring(network._scope.length + 1);
    if (!(id == 'legacy' && network.countryCode == 'CN') &&
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
      throw ArgumentError('存储空间标识无效');
    }
  }
  final CitizenNetwork network;
  final String value;
  bool get _legacyChina =>
      network.countryCode == 'CN' && value.endsWith('/legacy');
}

final class CitizenAccount {
  CitizenAccount({
    required this.index,
    required this.accountId,
    required this.cc58Address,
    required this.name,
    required this.createdAtMillis,
    required this.isActive,
  }) {
    if (index < 0) throw ArgumentError.value(index, 'index');
  }

  /// 钱包派生序号；这是公开账户资料，不是秘密派生输入。 / The serial number of the wallet is derived; this is public account information, not secret derived input.
  final int index;
  final String accountId;
  final String cc58Address;
  final String name;
  final BigInt createdAtMillis;
  final bool isActive;

  String get derivationPath => '//$index';
}

/// 已签授权的提交期限不代表持续权限失效，历史展示仅解码，不生成待签消息。
String reviewStoredAuthorization(String payload,String genesis,String wallet,String offbank,String id) {
  if (!RegExp(r'^0x(?:[a-f0-9]{2}){1,512}$').hasMatch(payload)) throw const FormatException('授权原文格式错误');
  final fields=protocol.PayloadDecoder.decode(payload,expectedAction:protocol.QrActions.actionKeyForCode(
    protocol.QrActions.citizenPayAuthorize),context:protocol.ReviewContext(
        networkByGenesis:(_)=>null,encodeAddress:(_,_)=>throw const FormatException()))?.fields;
  if(fields==null || fields['genesis_hash']!=genesis || fields['payer_account_id']!=wallet ||
      fields['offbank_cid_number']!=offbank || fields['authorization_id']!='0x$id') {
    throw const FormatException('授权记录与银行或账户不符');
  }
  return '${fields['recipient_kind']} ${fields['recipient_cid_number']}\n${fields['recipient_account_id']}\n每次 ${fields['amount_yuan']} · 手续费上限 ${fields['max_fee_yuan']}\n银行不限制扣款次数、周期和累计金额';
}

String offbankDigest(String text) => crypto.sha256.convert(utf8.encode(text)).toString();

/// 只公开设备公钥和签名，密钥由系统按链、机构及钱包隔离。
Future<String> offbankDevice(String scope, {String? message, bool existing = false}) async {
  const channel = MethodChannel('citizenapp/security');
  final bytes = await channel.invokeMethod<Uint8List>(
    message == null ? 'offbankDeviceKey' : 'offbankDeviceSign',
    {'scope': scope, if (message != null) 'message': message, if (existing) 'existing': true},
  );
  if (bytes == null || bytes.isEmpty || (message == null && bytes.length != 65)) {
    throw StateError('本机清算会话密钥不可用');
  }
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

/// 动作 1 只签银行原会话，业务 App 的登录不授权银行访问。
Uint8List offbankLoginMessage(CitizenQrDocument doc,String genesis,String offbank,
    String wallet,String id,int expiresAtMs) {
  final payload=doc.reviewPayload;
  if (doc.kind!=CitizenQrKind.signRequest || doc.action!=protocol.QrActions.login ||
      doc.requestId!=id || doc.signerAccountId!=wallet || doc.expiresAt!=expiresAtMs~/1000 ||
      expiresAtMs%1000!=0 || payload==null || ascii.decode(payload)!='offbank/$genesis/$offbank') {
    throw const FormatException('银行登录对象与原请求不符');
  }
  return protocol.qrSigningBytes(protocol.SignReviewRequest(action:doc.action!,
    requestId:id,signerAccountId:wallet,expiresAt:doc.expiresAt,payloadBytes:payload,
    algorithmHint:doc.algorithmHint??0),accountId:wallet);
}

typedef FundingReview = ({int action, Uint8List payload, Uint8List domain, int deadline, String digest});

enum OffbankOperation {
  open('prepareOffbankOpen'),
  deposit('prepareOffbankDeposit'),
  withdraw('prepareOffbankWithdraw'),
  close('prepareOffbankClose');

  const OffbankOperation(this.method);
  final String method;
}

abstract final class CitizenQrActions {
  static const int login = 1;
  static int get offbankPay => protocol.QrActions.offbankPay;
  static int get authorize => protocol.QrActions.citizenPayAuthorize;
  static const int contactsDelete = 20;
  static const int citizenIdentity = 2;
  static const int citizenOccupy = 10;
  static const int citizenRebind = 11;

  /// 原绑定账户的自助换绑授权；区别于注册局动作11及签名域0x11。 / The self-service binding authorization of the original binding account; it is different from the registry action 11 and the signature domain 0x11.
  static const int cidRebind = 19;
  static const int mlsDeviceBind = 13;
  static const int publish = 15;
  static const int onstateConfirm = 3;
  static const int roleAccess = 5;
  static const int runtimeUpgradeHash = 7;
  static const int squareAccountAction = 9;
  static const int transferWithRemark = 0x0400;
  static const int personalCreate = 0x0700;
  static const int personalAdminsChange = 0x0701;
  static const int personalTransfer = 0x0702;
  static const int personalClose = 0x0703;
  static const int personalConfirm = 0x0704;
  static const int personalFinalizeExpired = 0x0705;
  static const int personalRetry = 0x0706;
  static const int personalCancel = 0x0707;
  static const int resolutionIssuance = 0x0800;
  static const int finalizeProposal = 0x0903;
  static const int retryPassedProposal = 0x0904;
  static const int cancelPassedProposal = 0x0905;
  static const int proposeRuntimeUpgrade = 0x0c00;
  static const int developerDirectUpgrade = 0x0c02;
  static const int resolutionDestroy = 0x0d00;
  static const int multisigTransfer = 0x1100;
  static const int safetyFundTransfer = 0x1101;
  static int get openOffbank => protocol.QrActions.openOffbank;
  static int get depositOffbank => protocol.QrActions.depositOffbank;
  static int get withdrawOffbank => protocol.QrActions.withdrawOffbank;
  static int get closeOffbank => protocol.QrActions.closeOffbank;
  static int get registerOffbank => protocol.QrActions.registerOffbank;
  static int get updateOffbankEndpoint => protocol.QrActions.updateOffbankEndpoint;
  static int get unregisterOffbank => protocol.QrActions.unregisterOffbank;
  static const int internalVote = 0x1400;
  static const int jointVote = 0x1500;
  static const int castReferendum = 0x1604;
  static const int castPopularVote = 0x1602;
  static const int castMutualVote = 0x1603;
  static const int legislationEnact = 0x1900;
  static const int legislationAmend = 0x1901;
  static const int legislationRepeal = 0x1902;
  static const int legislationRepresentativeVote = 0x1a01;
  static const int legislationReferendum = 0x1a02;
  static const int legislationExecutiveSign = 0x1a03;
  static const int legislationOverrideSign = 0x1a04;
  static const int legislationGuardVote = 0x1a05;

  static bool isChainAction(int action) => action >= 0x0100;
  static bool isSelfAccountDomainAction(int action) =>
      action == citizenOccupy || action == citizenRebind;
}

/// 用途允许集由SDK判定；冷导入只允许账户码，不改变其它入口既有用途。 / The purpose allows the set to be determined by SDK; cold import only allows the account code and does not change the existing use of other entrances.
enum CitizenQrScanPurpose {
  coldAccountImport(1),
  transferRecipient(2),
  contact(3),
  externalSignature(4),
  signingRequest(5),
  generalScan(7),
  accountTarget(8);

  const CitizenQrScanPurpose(this.value);
  final int value;
}

final class CitizenQrScanResult {
  const CitizenQrScanResult({required this.purpose, required this.document});
  final CitizenQrScanPurpose purpose;
  final CitizenQrDocument document;
  String get canonicalText => document.canonicalText;
  String? get accountId => document.accountId;
  String? cc58Address(CitizenNetwork network) =>
      accountId == null ? null : citizenCc58FromAccountId(network, accountId!);
}

/// 相机尺寸与朝向是采集事实；裁剪、遮罩、提示和按钮仍由各App绘制。 / The size and orientation of the camera are to collect facts; cropping, masking, tips and buttons are still drawn by each App.
final class CitizenQrPreview {
  const CitizenQrPreview({
    required this.width,
    required this.height,
    required this.rotationDegrees,
  });
  final int width;
  final int height;
  final int rotationDegrees;
}

/// SDK创建的不可变审阅事实。只有SDK实现能把对应同实例资源提交给签名入口。 / The unchangeable review facts created by SDK. Only the SDK implementation can submit the corresponding instance resources to the signature entrance.

/// 宿主扫码用途由 SDK 判定，应用读取已解析的 QR_V1 码型。
enum CitizenQrKind {
  signRequest(1),
  signResponse(2),
  userContact(3),
  userTransfer(4),
  accountId(5),
  payAccount(8);

  const CitizenQrKind(this.value);
  final int value;
}

/// Rust 已严格解析的统一公开二维码结构，不是可提交的授权凭证。 / The unified public QR code structure that has been strictly parsed by Rust is not an authorization certificate that can be submitted.
///
/// 不同 kind 只含所属字段：签名请求含 action/reviewPayload，响应含 signature， / Different kind only contains the field: the signature request contains action/reviewPayload, and the response contains signature,
/// 账户码只含 accountId。 / The account code only includes accountId.
/// 业务只读取这些公开字段，不自行解析 QR_V1 短键或构造待签字节。 / The business only reads these public fields and does not parse the QR_V1 short key or construct the pending signature section by itself.
final class CitizenQrDocument {
  CitizenQrDocument({
    required this.kind,
    required this.canonicalText,
    this.requestId,
    this.expiresAt,
    this.action,
    this.signerAccountId,
    Uint8List? reviewPayload,
    Uint8List? signature,
    this.accountId,
    this.signRequest,
    this.algorithmHint,
    this.cidNumber,
    this.chainId,
    this.genesisHash,
    this.amount,
    this.symbol,
    this.memo,
    this.offbankCidNumber,
    this.recipientKind,
    this.currentAccountId,
    Uint8List? currentAccountSignature,
  }) : reviewPayload = reviewPayload == null
           ? null
           : Uint8List.fromList(reviewPayload).asUnmodifiableView(),
       signature = signature == null
           ? null
           : Uint8List.fromList(signature).asUnmodifiableView(),
       currentAccountSignature = currentAccountSignature == null
           ? null
           : Uint8List.fromList(currentAccountSignature).asUnmodifiableView();
  // 当前账户附加证明只作协议事实，不因解析成功就认为其已授权。 / The additional certificate of the current account is only the fact of the agreement, and it is not considered that it has been authorized because of the successful analysis.

  final CitizenQrKind kind;
  final String canonicalText;
  final String? requestId;
  final int? expiresAt;
  final int? action;
  final String? signerAccountId;
  final Uint8List? reviewPayload;
  final Uint8List? signature;
  final String? accountId;

  /// Core返回的只读用途事实；App不得自行拼表或更改导入允许集。 / The read-only use fact returned by Core; the App is not allowed to assemble the table or change the import permission set by itself.
  final String? cidNumber;
  final String? chainId;
  final String? genesisHash;
  final String? amount;
  final String? symbol;
  final String? memo;
  final String? offbankCidNumber;
  final String? recipientKind;
  final int? algorithmHint;

  final String? currentAccountId;
  final Uint8List? currentAccountSignature;

  /// 安全签名结果中的原请求规范文本；普通 parse 文档不含此字段。 / The original request specification text in the security signature result; ordinary parse documents do not contain this field.
  final String? signRequest;
}

/// 展示配置仅从公共Rust核心读取；原始分片、播放间隔及主题色不在平台重复定义。 / The display configuration is only read from the public Rust kernel; the original fragmentation, playback interval and theme color are not duplicated on the platform.
final class CitizenQrProfile {
  CitizenQrProfile._(Map<String, Object?> value)
    : fragmentBytes = _integer(value['fragmentBytes']),
      intervalMs = _integer(value['intervalMs']),
      foreground =
          int.parse((value['foreground'] as String).substring(1), radix: 16) |
          0xff000000,
      background =
          int.parse((value['background'] as String).substring(1), radix: 16) |
          0xff000000,
      quietZone = _integer(value['quietZone']),
      maxVersion = _integer(value['maxVersion']);
  final int fragmentBytes,
      intervalMs,
      foreground,
      background,
      quietZone,
      maxVersion;
}

/// 同一数据包承载帧、接收进度或完整消息；只有complete为真才允许业务验签。 / The same packet carries the frame, receives the progress or the complete message; only when complete is true can the business signature verification be allowed.
final class CitizenQrFrame {
  const CitizenQrFrame(this.text, this.progress, this.animated, this.complete);
  final String text;
  final int progress;
  final bool animated, complete;
}

/// 原生与WASM共用的有界UR核心；每个窗口独立持有句柄，禁止缓存固定分帧数组。 / The bounded UR core shared by native and WASM; each window holds a handle independently, and it is forbidden to cache fixed frame arrays.

final class CitizenQrSigned {
  CitizenQrSigned({
    required this.canonicalText,
    required this.requestId,
    required this.signerAccountId,
    required Uint8List signature,
    required this.signRequest,
  }) : signature = Uint8List.fromList(signature).asUnmodifiableView();

  final String canonicalText;

  final String requestId;
  final String signerAccountId;
  final Uint8List signature;
  final String signRequest;
}

/// 规范字段输入，不是wire JSON；唯一wire编码与校验仍在Rust。 / Standard field input, not wire JSON; the only wire coding and verification is still in Rust.
final class CitizenQrContent {
  CitizenQrContent._(Map<String, Object?> fields)
    : inputJson = jsonEncode(fields);
  final String inputJson;

  factory CitizenQrContent.signRequest({
    String? requestId,
    String requestIdPrefix = '',
    required BigInt expiresAt,
    required int action,
    String? signerAccountId,
    required Uint8List reviewPayload,
  }) => CitizenQrContent._({
    'kind': 1,
    'request_id': requestId,
    'request_id_prefix': requestIdPrefix,
    'expires_at': expiresAt.toString(),
    'action': action,
    'signer_account_id': signerAccountId,
    'review_payload': _contentHex(reviewPayload),
  });
  factory CitizenQrContent.signResponse({
    required String requestId,
    required BigInt expiresAt,
    required String signerAccountId,
    required Uint8List signature,
    String? currentAccountId,
    Uint8List? currentAccountSignature,
  }) => CitizenQrContent._({
    'kind': 2,
    'request_id': requestId,
    'expires_at': expiresAt.toString(),
    'signer_account_id': signerAccountId,
    'signature': _contentHex(signature),
    'current_account_id': currentAccountId,
    'current_account_signature': currentAccountSignature == null
        ? null
        : _contentHex(currentAccountSignature),
  });
  factory CitizenQrContent.userContact({
    required String cidNumber,
    required String chainId,
    required String genesisHash,
  }) => CitizenQrContent._({
    'kind': 3,
    'cid_number': cidNumber,
    'chain_id': chainId,
    'genesis_hash': genesisHash,
  });
  factory CitizenQrContent.userTransfer({
    required String requestId,
    required BigInt expiresAt,
    required String accountId,
    required String amount,
    required String symbol,
    String memo = '',
    required String offbankCidNumber,
  }) => CitizenQrContent._({
    'kind': 4,
    'request_id': requestId,
    'expires_at': expiresAt.toString(),
    'account_id': accountId,
    'amount': amount,
    'symbol': symbol,
    'memo': memo,
    'offbank_cid_number': offbankCidNumber,
  });
}

/// 十六进制只是C ABI规范字段的字节投影，不构造QR短键或计算签名。 / Hexadecimal is only a byte projection of C ABI standard fields, and does not construct QR short keys or calculate signatures.
String _contentHex(Uint8List bytes) =>
    '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';

enum CitizenQrAuthorizationReason {
  valid,
  invalidTemplate,
  invalidAccountId,
  sameAccount,
}

final class CitizenQrAuthorization {
  CitizenQrAuthorization({
    required this.reason,
    this.genesisHash,
    this.cidNumber,
    this.currentAccountId,
    this.slot,
    this.walletAccounts,
    this.newAccountId,
    this.expiresAt,
    Uint8List? materializedPayload,
  }) : materializedPayload = materializedPayload == null
           ? null
           : Uint8List.fromList(materializedPayload).asUnmodifiableView();
  final CitizenQrAuthorizationReason reason;
  final String? genesisHash;
  final String? cidNumber;
  final String? currentAccountId;
  final int? slot;
  final List<String?>? walletAccounts;
  final String? newAccountId;
  final BigInt? expiresAt;
  final Uint8List? materializedPayload;
  bool get isValid => reason == CitizenQrAuthorizationReason.valid;
}

// 公开值只做十六进制投影；地址编解码使用正式SDK的CC58接口。
bool isCitizenAccountId(String value) =>
    RegExp(r'^0x[0-9a-f]{64}$').hasMatch(value);
String citizenAccountIdFromBytes(List<int> bytes) {
  if (bytes.length != 32 || bytes.any((v) => v < 0 || v > 255)) {
    throw const FormatException('AccountId 必须是32字节');
  }
  return _payloadHex(Uint8List.fromList(bytes));
}

Uint8List citizenAccountIdBytes(String value) {
  if (!isCitizenAccountId(value)) {
    throw const FormatException('AccountId 必须是小写0x加64位十六进制');
  }
  return _hexBytes(value);
}

String citizenCc58FromAccountId(CitizenNetwork network, String accountId) =>
    utf8.decode(
      _NativeValues.encodeAddress(network, citizenAccountIdBytes(accountId)),
    );
String citizenCc58FromAccountIdBytes(CitizenNetwork network, List<int> bytes) =>
    citizenCc58FromAccountId(network, citizenAccountIdFromBytes(bytes));
Uint8List citizenAccountIdBytesFromCc58(
  CitizenNetwork network,
  String address,
) => _NativeValues.decodeAddress(network, utf8.encode(address));

Uint8List _hexBytes(String value) {
  final raw = value.startsWith('0x') ? value.substring(2) : value;
  if (raw.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(raw)) {
    throw const FormatException('十六进制无效');
  }
  return Uint8List.fromList([
    for (var i = 0; i < raw.length; i += 2)
      int.parse(raw.substring(i, i + 2), radix: 16),
  ]);
}

Map<String, Object?> _map(Object? value) =>
    Map<String, Object?>.from(value as Map);
int _integer(Object? value) =>
    value is int ? value : int.parse(value.toString());
BigInt _big(Object? value) =>
    value is BigInt ? value : BigInt.parse(value.toString());
Uint8List _bytes(Object? value) => value is String
    ? _hexBytes(value)
    : Uint8List.fromList((value as List).cast<int>());
String _hexText(Object? value) =>
    value is String ? value : _payloadHex(_bytes(value));
T _choice<T extends Enum>(List<T> values, Object? value) {
  final name = value.toString().replaceAll('_', '').toLowerCase();
  return values.singleWhere((v) => v.name.toLowerCase() == name);
}

CitizenSdkException _failure(int code, [String message = 'SDK输入或结果无效']) =>
    CitizenSdkException(
      code: CitizenSdkErrorCode.values[code - 1],
      message: message,
    );
// 这里只投影正式SDK的公开同步纯值ABI；协议校验、CC58、SCALE和哈希归Core。
typedef _ValueNative =
    native.Int32 Function(
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint64>,
    );
typedef _ValueCall =
    int Function(
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint64>,
    );
typedef _AddressNative =
    native.Int32 Function(
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint64>,
    );
typedef _AddressCall =
    int Function(
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint64>,
    );
typedef _DecodeNative =
    native.Int32 Function(
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
      native.Uint64,
      native.Pointer<native.Uint8>,
    );
typedef _DecodeCall =
    int Function(
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint8>,
    );

abstract final class _NativeValues {
  static final _library = Platform.isAndroid
      ? native.DynamicLibrary.open('libcitizensdk_jni.so')
      : Platform.isIOS
      ? native.DynamicLibrary.process()
      : native.DynamicLibrary.open(
          Platform.environment['CITIZENSDK_LIBRARY_PATH'] ??
              (throw StateError('测试须提供正式SDK纯值库')),
        );
  static final _encode = _library.lookupFunction<_AddressNative, _AddressCall>(
    'citizensdk_cc58_encode_flat',
  );
  static final _decode = _library.lookupFunction<_DecodeNative, _DecodeCall>(
    'citizensdk_cc58_decode_flat',
  );
  static final _codec = _library.lookupFunction<_ValueNative, _ValueCall>(
    'citizensdk_chain_codec_flat',
  );
  static final _events = _library.lookupFunction<_ValueNative, _ValueCall>(
    'citizensdk_decode_system_events_flat',
  );
  static T inputs<T>(
    List<List<int>> values,
    T Function(List<native.Pointer<native.Uint8>>) call,
  ) {
    final owned = <native.Pointer<native.Uint8>>[];
    try {
      for (final value in values) {
        final pointer = memory.calloc<native.Uint8>(
          value.isEmpty ? 1 : value.length,
        );
        owned.add(pointer);
        pointer.asTypedList(value.length).setAll(0, value);
      }
      return call(owned);
    } finally {
      for (final pointer in owned) {
        memory.calloc.free(pointer);
      }
    }
  }

  static Uint8List output(
    int Function(
      native.Pointer<native.Uint8>,
      int,
      native.Pointer<native.Uint64>,
    )
    call,
  ) {
    final required = memory.calloc<native.Uint64>();
    native.Pointer<native.Uint8> buffer = native.nullptr;
    try {
      _check(call(native.nullptr, 0, required));
      final size = required.value;
      if (size < 0 || size > 64 * 1024 * 1024) throw _failure(9, 'SDK结果长度越界');
      if (size == 0) return Uint8List(0);
      buffer = memory.calloc<native.Uint8>(size);
      _check(call(buffer, size, required));
      if (required.value != size) throw _failure(9, 'SDK结果长度改变');
      return Uint8List.fromList(buffer.asTypedList(size));
    } finally {
      if (buffer != native.nullptr) memory.calloc.free(buffer);
      memory.calloc.free(required);
    }
  }

  static void _check(int code) {
    if (code != 0) throw _failure(code);
  }

  static Uint8List encodeAddress(CitizenNetwork network, Uint8List account) {
    final country = utf8.encode(network.countryCode),
        config = network.configurationData;
    return inputs(
      [country, config, account],
      (p) => output(
        (out, cap, n) => _encode(
          p[0],
          country.length,
          p[1],
          config.length,
          p[2],
          out,
          cap,
          n,
        ),
      ),
    );
  }

  static Uint8List decodeAddress(CitizenNetwork network, List<int> address) {
    final country = utf8.encode(network.countryCode),
        config = network.configurationData;
    return inputs([country, config, address], (p) {
      final account = memory.calloc<native.Uint8>(32);
      try {
        _check(
          _decode(
            p[0],
            country.length,
            p[1],
            config.length,
            p[2],
            address.length,
            account,
          ),
        );
        return Uint8List.fromList(account.asTypedList(32));
      } finally {
        memory.calloc.free(account);
      }
    });
  }

  static Uint8List value(
    _ValueCall call,
    Uint8List metadata,
    Uint8List request,
  ) => inputs(
    [metadata, request],
    (p) => output(
      (out, cap, n) =>
          call(p[0], metadata.length, p[1], request.length, out, cap, n),
    ),
  );
  static Uint8List events(Uint8List metadata, Uint8List events) =>
      value(_events, metadata, events);
  static Uint8List codec(Uint8List metadata, Uint8List request) =>
      value(_codec, metadata, request);
}

Uint8List _chainCodec(Map<String, Object> request, [Uint8List? metadata]) =>
    _NativeValues.codec(
      metadata ?? Uint8List(0),
      Uint8List.fromList(utf8.encode(jsonEncode(request))),
    );

/// 校验同一收单订单的公开数据，输出完整审阅载荷或已签 V5。
Uint8List offlineCitizenPayV5({
  required String metadataHex,
  required Map<String, dynamic> quote,
  required Map<String, dynamic> signing,
  Uint8List? signature,
}) => _chainCodec({
  'op': 'citizen_pay_v5',
  'quote': {
    for (final key in const [
      'payer_cid',
      'genesis_hash',
      'recipient_cid',
      'recipient_account',
      'institution',
      'authorization_id',
      'amount_fen',
      'expires_at',
    ])
      key: quote[key],
  },
  'signing': signing,
  if (signature != null) 'signature': _payloadHex(signature),
}, _hexBytes(metadataHex));

// App通道的会话引用与公开结果投影。原生SDK仍拥有请求、认证和结果资源。
class CitizenSdk implements CitizenOnchainTransfers {
  CitizenSdk._(
    this._id,
    this.network,
    this.storageScope,
    this._balanceStorage,
    this._chainDiagnostics,
  );
  static const _channel = MethodChannel('citizenapp/sdk');
  static const _eventChannel = EventChannel('citizenapp/sdk/events');
  static final _instances = <String, CitizenSdk>{};
  static final _early = <String, List<Map<String, Object?>>>{};
  static final _opening = <String>{};
  static StreamSubscription<Object?>? _subscription;
  static int _nextSession = 0;
  static List<CitizenCountry>? _countries;
  static CitizenAccountDerivation? _derivation;
  static CitizenAccountDerivation get defaultAccountDerivation =>
      _derivation ?? (throw _failure(6));
  static List<CitizenAccountDerivation> get accountDerivations =>
      defaultAccountDerivation == CitizenAccountDerivation.mldsa65
      ? const [CitizenAccountDerivation.mldsa65]
      : CitizenAccountDerivation.values;
  static Future<void>? _catalog;
  final String _id;
  final CitizenNetwork? network;
  final CitizenStorageScope? storageScope;
  final CitizenBalanceStorage? _balanceStorage;
  final bool _chainDiagnostics;
  bool get transferDiagnosticsEnabled =>
      (Platform.isIOS || Platform.isAndroid) && _chainDiagnostics;

  void traceTransfer(String id, String stage, [String fields = '']) {
    if (transferDiagnosticsEnabled) _transferDiagnostic(id, stage, fields);
  }

  static final _transferDiagnosticId = RegExp(r'^0x[0-9a-f]{32}$');
  static void _transferDiagnostic(String id, String stage, String fields) {
    if (!_transferDiagnosticId.hasMatch(id)) return;
    debugPrintSynchronously(
      'CITIZENAPP_TX_DIAG at_us=${DateTime.now().microsecondsSinceEpoch} '
      'stage=$stage transfer_id=$id $fields',
    );
  }

  final _events = StreamController<CitizenSdkEvent>.broadcast();
  final _pending = <String, void Function(Map<String, Object?>)>{};
  final _captures = <String, CitizenQrCapture>{};
  final _privateKeys = <String, CitizenSdkPrivateKey>{};
  var _nextRequest = 0;
  final _resourceEvents = <String, List<Map<String, Object?>>>{};
  final _retiredResources = <String>{};
  var _closed = false;
  final _resources = <Future<void> Function()>{};
  void _requireOpen() {
    if (_closed) throw _failure(3, 'SDK已关闭');
  }

  void _remember(Future<void> Function() close) {
    _resources.add(close);
  }

  void _forget(Future<void> Function() close) {
    _resources.remove(close);
  }

  CitizenSdkLifecycle _lifecycle = CitizenSdkLifecycle.created;
  CitizenSdkLifecycle get lifecycle => _lifecycle;
  Stream<CitizenSdkEvent> get events => _events.stream;
  late final balances = CitizenBalances(
    scope: storageScope ?? (throw _failure(4)),
    getAccountBalances: _readAccountBalances,
    getFinalizedHead: getFinalizedHead,
    storage: _balanceStorage,
  );
  late final _sync = _ChainSync(getSyncStatus, diagnostics: _chainDiagnostics);
  CitizenQrProfile? _profile;
  CitizenQrProfile get qrProfile => _profile ?? (throw _failure(4, '未启用二维码模块'));
  static void _listen() {
    _subscription ??= _eventChannel.receiveBroadcastStream().listen(
      (raw) {
        final value = _map(raw), id = value['session'] as String;
        final sdk = _instances[id];
        if (sdk != null) {
          sdk._event(value);
        } else if (_opening.contains(id)) {
          final queue = _early.putIfAbsent(id, () => []);
          if (queue.length >= 1024) throw _failure(9, 'SDK早到事件超界');
          queue.add(value);
        }
      },
      onError: (Object error, StackTrace trace) {
        for (final sdk in _instances.values.toList()) {
          sdk._events.addError(error, trace);
        }
      },
    );
  }

  static final _diagnostics = <CitizenSdkDiagnostic>[];
  Future<List<CitizenSdkDiagnostic>> readDiagnostics() async =>
      List.unmodifiable(_diagnostics);
  static Future<Object?> _raw(String method, Map<String, Object?> args) async {
    final timer = Stopwatch()..start();
    final transferId = method == 'confirmOnchainTransfer'
        ? args['diagnosticTransferId'] as String?
        : null;
    if (transferId != null) {
      _transferDiagnostic(transferId, 'dart_channel_send', '');
    }
    try {
      final result = await _channel.invokeMethod<Object?>(method, args);
      if (transferId != null) {
        _transferDiagnostic(
          transferId,
          'dart_channel_receive',
          'result=success elapsed_us=${timer.elapsedMicroseconds}',
        );
      }
      _record(method, null, timer.elapsedMilliseconds);
      return result;
    } on PlatformException catch (error) {
      final failure = _platformError(error, method);
      if (transferId != null) {
        _transferDiagnostic(
          transferId,
          'dart_channel_receive',
          'result=failed code=${failure.code.name} error_stage=${failure.stage.name} '
              'elapsed_us=${timer.elapsedMicroseconds}',
        );
      }
      _record(method, failure, timer.elapsedMilliseconds);
      throw failure;
    }
  }

  static void _record(
    String method,
    CitizenSdkException? error,
    int elapsed, {
    String phase = 'COMPLETE',
    String point = 'NONE',
  }) {
    if (!CitizenSdkDiagnostic.methods.contains(method)) return;
    _diagnostics.add(
      CitizenSdkDiagnostic._(
        method,
        phase,
        error == null ? 0 : error.code.index + 1,
        error == null ? 0 : error.stage.index + 1,
        point,
        elapsed,
      ),
    );
    if (_diagnostics.length > 128) {
      // 连接状态的正常轮询不得淹没本地钱包故障。
      final poll = _diagnostics.indexWhere(
        (row) => row.method == 'getSyncStatus' && row.code == 0,
      );
      _diagnostics.removeAt(poll < 0 ? 0 : poll);
    }
  }

  void _retireResource(String id) {
    _resourceEvents.remove(id);
    _retiredResources.add(id);
    if (_retiredResources.length > 128) {
      _retiredResources.remove(_retiredResources.first);
    }
  }

  Future<Object?> _call(String method, [Map<String, Object?> args = const {}]) {
    if (_closed) throw _failure(3, 'SDK会话已关闭');
    return _raw(method, {'session': _id, ...args});
  }

  static CitizenSdkException _platformError(
    PlatformException error,
    String method,
  ) {
    final code = error.code.startsWith('citizensdk.')
        ? error.code.substring(11)
        : 'invalidArgument';
    final numeric = int.tryParse(code);
    final name = code.replaceAll('_', '').toLowerCase();
    final value =
        numeric != null &&
            numeric >= 1 &&
            numeric <= CitizenSdkErrorCode.values.length
        ? CitizenSdkErrorCode.values[numeric - 1]
        : CitizenSdkErrorCode.values
                  .where((v) => v.name.toLowerCase() == name)
                  .firstOrNull ??
              CitizenSdkErrorCode.internal;
    final details = error.details is Map
        ? _map(error.details)
        : <String, Object?>{};
    return CitizenSdkException(
      code: value,
      message: error.message ?? 'SDK调用失败',
      method: method,
      stage: details['stage'] == null
          ? null
          : _choice(CitizenSdkFailureStage.values, details['stage']),
    );
  }

  static Future<void> _loadCatalog() {
    if (_countries != null) return Future<void>.value();
    return _catalog ??= () async {
      final catalog = _map(await _raw('catalog', {}));
      final list = catalog['countries'] as List;
      _derivation = CitizenAccountDerivation.values.singleWhere(
        (v) => v.value == _integer(catalog['defaultAccountDerivation']),
      );
      _countries = List.unmodifiable(
        list.map((raw) {
          final v = _map(raw), i = _map(v['info']);
          return CitizenCountry._({
            ...i,
            'id': i['chainId'],
            'name': i['name'] ?? i['chainId'],
            'countryCode': v['countryCode'],
          });
        }),
      );
    }();
  }

  static List<CitizenCountry> networks() {
    final value = _countries;
    if (value == null) throw _failure(6, 'SDK国家目录尚未读取');
    return value;
  }

  static Future<CitizenNetwork> prepareNetwork(
    String countryCode, {
    int modules = CitizenSdkModules.full,
  }) async {
    await _loadCatalog();
    final data = _map(
      await _raw('prepareNetwork', {
        'countryCode': countryCode,
        'modules': modules,
      }),
    );
    return CitizenNetwork._(
      countryCode,
      _bytes(data['configurationData']).asUnmodifiableView(),
      Map<String, dynamic>.unmodifiable(_map(data['info'])),
    );
  }

  static Future<CitizenSdk> open({
    int modules = CitizenSdkModules.full,
    CitizenBalanceStorage? balanceStorage,
    CitizenNetwork? network,
    String? storageRoot,
    Future<Uint8List?> Function(CitizenCredentialChallenge)? credentialProvider,
  }) async {
    if (storageRoot != null) throw ArgumentError('隔离SDK根仅由平台测试宿主交付');
    if (credentialProvider != null) throw ArgumentError('设备认证由正式原生SDK持有');
    _listen();
    await _loadCatalog();
    final selected = modules == CitizenSdkModules.qr
        ? null
        : network ?? await prepareNetwork('CN', modules: modules);
    final id = 's${++_nextSession}';
    _opening.add(id);
    late final Map<String, Object?> result;
    try {
      result = _map(
        await _raw('open', {
          'session': id,
          'modules': modules,
          'countryCode': selected?.countryCode ?? 'CN',
        }),
      );
    } catch (_) {
      _early.remove(id);
      rethrow;
    } finally {
      _opening.remove(id);
    }
    final scope = (result['storageScope'] as String?) ?? '';
    final value = CitizenSdk._(
      id,
      selected,
      selected == null ? null : CitizenStorageScope(selected, scope),
      balanceStorage,
      result['chainDiagnostics'] == true,
    );
    _instances[id] = value;
    value._lifecycle = _choice(CitizenSdkLifecycle.values, result['lifecycle']);
    for (final event in _early.remove(id) ?? <Map<String, Object?>>[]) {
      value._event(event);
    }
    try {
      if (modules & CitizenSdkModules.qr != 0) {
        final transport = await value.qrDecoder();
        value._profile = transport.profile;
        await transport.close();
      }
      return value;
    } catch (error) {
      await value.close();
      rethrow;
    }
  }

  void _event(Map<String, Object?> value) {
    final type = value['type'], sequence = _integer(value['sequence'] ?? '0');
    if (type == 'operation') {
      final request = value['request'] as String;
      _pending.remove(request)?.call(value);
      return;
    }
    if (type == 'capture' || type == 'privateKeyClosed') {
      final id = value['resource'] as String;
      if (_retiredResources.contains(id)) return;
      final capture = _captures[id], key = _privateKeys[id];
      if (type == 'capture' && capture != null) {
        capture._accept(value);
        return;
      }
      if (type == 'privateKeyClosed' && key != null) {
        key._acceptClosed();
        return;
      }
      final queue = _resourceEvents.putIfAbsent(id, () => []);
      if (_resourceEvents.length > 64 || queue.length >= 64) {
        throw _failure(19, 'SDK资源早到事件过多');
      }
      queue.add(value);
      return;
    }
    CitizenSdkEvent event;
    switch (type) {
      case 'historyChanged':
        event = CitizenSdkHistoryChanged(sequence: sequence);
      case 'walletChanged':
        event = CitizenSdkWalletChanged(sequence: sequence);
      case 'finalizedBlockChanged':
        event = CitizenSdkFinalizedBlockChanged(
          sequence: sequence,
          finalized: _readBlock(value['finalized']),
        );
      case 'lifecycleChanged':
        _lifecycle = _choice(CitizenSdkLifecycle.values, value['lifecycle']);
        event = CitizenSdkLifecycleChanged(
          sequence: sequence,
          lifecycle: _lifecycle,
        );
      case 'capabilitiesChanged':
        final snapshot = _readCapabilities(value['snapshot']);
        _sync.onChainReadiness(snapshot[CitizenCapabilityName.chainRead].ready);
        event = CitizenSdkCapabilitiesChanged(
          sequence: sequence,
          snapshot: snapshot,
        );
      default:
        throw _failure(9, '未知SDK事件');
    }
    _events.add(event);
  }

  CitizenSdkOperation<T> _operation<T>(
    String name,
    Map<String, Object?> args,
    T Function(Object?) decode, {
    void Function()? onAdmissionError,
    Future<void> Function(Object?)? onDecodeError,
  }) {
    final request = 'r${++_nextRequest}', completed = Completer<T>();
    final diagnose = name == 'inspectWallets' || name == 'getWalletState';
    final reportMethod = diagnose ||
        name == 'beginSigning' || name == 'consumeExternalSignature';

    // 保留公开方法名，供身份找回区分钱包读取与冷签失败。
    Object withMethod(Object error) {
      if (!reportMethod || error is! CitizenSdkException || error.method == name) {
        return error;
      }
      return CitizenSdkException(
        code: error.code,
        stage: error.stage,
        message: error.message,
        method: name,
        sessionId: error.sessionId,
        requestSequence: error.requestSequence,
      );
    }

    final timer = Stopwatch()..start();

    void record(String phase, String point, [Object? error]) {
      if (!diagnose) return;
      _record(
        name,
        error is CitizenSdkException
            ? error
            : error == null
            ? null
            : _failure(9, 'SDK结果结构无效'),
        timer.elapsedMilliseconds,
        phase: phase,
        point: point,
      );
    }

    _pending[request] = (value) async {
      var point = 'SDK_RESULT';
      final raw = value['value'];
      try {
        if (value['error'] != null) {
          final error = _map(value['error']);
          if (error['point'] == 'SWIFT_ENCODE') {
            record('COMPLETE', point);
            point = 'SWIFT_ENCODE';
          }
          throw _platformError(
            PlatformException(
              code: 'citizensdk.${error['code']}',
              message: error['message'] as String?,
              details: error,
            ),
            reportMethod ? name : 'operation',
          );
        }
        record('COMPLETE', point);
        if (value['point'] == 'SWIFT_ENCODE') {
          record('COMPLETE', 'SWIFT_ENCODE');
        }
        point = 'DART_DECODE';
        final decoded = decode(raw);
        record('DECODE', point);
        if (decoded is CitizenWalletState &&
            decoded.removedAccountIds.isNotEmpty &&
            network != null) {
          await balances.remove(decoded.removedAccountIds);
        }
        completed.complete(decoded);
      } catch (error, trace) {
        final failure = withMethod(
          error is TypeError || error is FormatException
              ? _failure(9, 'SDK结果结构无效')
              : error,
        );
        record(point == 'DART_DECODE' ? 'DECODE' : 'COMPLETE', point, failure);
        if (point == 'DART_DECODE' && onDecodeError != null) {
          try {
            await onDecodeError(raw);
          } catch (cleanupError) {
            record('COMPLETE', 'RESOURCE_RELEASE', cleanupError);
          }
        }
        completed.completeError(failure, trace);
      }
    };
    final admission = _call('operation', {
      'request': request,
      'name': name,
      ...args,
    });
    unawaited(
      admission.then<void>(
        (_) => record('ADMISSION', 'ADMISSION'),
        onError: (Object error, StackTrace trace) {
          final failure = withMethod(error);
          record('ADMISSION', 'ADMISSION', failure);
          onAdmissionError?.call();
          _pending.remove(request);
          if (!completed.isCompleted) completed.completeError(failure, trace);
        },
      ),
    );
    return CitizenSdkOperation(
      operationId: request,
      result: completed.future,
      cancel: () async {
        await admission;
        return await _call('cancelOperation', {'request': request}) as bool;
      },
    );
  }

  Future<void> setWalletPrompt({
    required String title,
    required String addAccounts,
    required String authorize,
    required String cancel,
  }) async {
    await _call('setWalletPrompt', {
      'title': title,
      'addAccounts': addAccounts,
      'authorize': authorize,
      'cancel': cancel,
    });
  }

  Future<void> start() async {
    await _call('start');
  }

  Future<void> stop() async {
    await _call('stop');
  }

  Future<CitizenCapabilitySnapshot> getCapabilities() async =>
      _readCapabilities(await _call('getCapabilities'));
  Future<CitizenBlockRef> getFinalizedHead() async =>
      _readBlock(await _call('getFinalizedHead'));
  Future<CitizenBlockRef> getBestHead() async =>
      _readBlock(await _call('getBestHead'));
  Future<CitizenChainSyncStatus> getSyncStatus() async {
    if (!_chainDiagnostics) return _readSync(await _call('getSyncStatus'));
    final requestId = ++_nextRequest;
    _chainDiagnostic('dart_read_start', 'request_id=$requestId');
    try {
      final value = _readSync(
        await _call('getSyncStatus', {'diagnosticRequestId': requestId}),
        diagnosticRequestId: requestId,
      );
      _chainDiagnostic(
        'dart_read_end',
        'request_id=$requestId result=success usable=${value.isUsable}',
      );
      return value;
    } catch (_) {
      _chainDiagnostic('dart_read_end', 'request_id=$requestId result=failed');
      rethrow;
    }
  }

  Stream<CitizenChainSyncStatus> watchSyncStatus() => _sync.watch();
  Future<CitizenBlockRef> getFinalizedBlockAt(BigInt number) async =>
      _readBlock(
        await _call('getFinalizedBlockAt', {'number': number.toString()}),
      );
  Future<CitizenBlockRef> resolveFinalizedBlock(
    String hash,
    BigInt number,
  ) async => _readBlock(
    await _call('resolveFinalizedBlock', {
      'hash': _hexBytes(hash),
      'number': number.toString(),
    }),
  );
  Map<String, Object?> _at(CitizenBlockRef b) => {
    'block': {
      'hash': _hexBytes(b.hash),
      'number': b.number.toString(),
      'finality': b.finality.name,
    },
  };
  Future<CitizenBlockHeader> getBlockHeader(CitizenBlockRef block) async {
    final v = _map(await _call('getBlockHeader', _at(block)));
    return CitizenBlockHeader(
      block: _readBlock(v['block']),
      parentHash: _hexText(v['parentHash']),
      stateRoot: _hexText(v['stateRoot']),
      extrinsicsRoot: _hexText(v['extrinsicsRoot']),
      digest: _bytes(v['digest']),
    );
  }

  Future<CitizenBlockBody> getBlockBody(CitizenBlockRef block) async {
    final v = _map(await _call('getBlockBody', _at(block)));
    return CitizenBlockBody(
      block: _readBlock(v['block']),
      extrinsics: (v['extrinsics'] as List).map(_bytes).toList(),
    );
  }

  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef block) async {
    final v = _map(await _call('getRuntimeContext', _at(block)));
    return CitizenRuntimeContext(
      block: _readBlock(v['block']),
      specVersion: _integer(v['specVersion']),
      transactionVersion: _integer(v['transactionVersion']),
      metadata: _bytes(v['metadata']),
    );
  }

  Future<Uint8List> buildCall(
    String pallet,
    String method,
    Object args,
  ) async => (await getRuntimeContext(
    await getBestHead(),
  )).encodeCall(pallet, method, args);

  Future<Uint8List?> readStorage(
    CitizenBlockRef block,
    String pallet,
    String entry, [
    List<Object> keys = const [],
  ]) async {
    final runtime = await getRuntimeContext(block);
    return getStorage(block, runtime.storageKey(pallet, entry, keys));
  }

  Future<List<Uint8List?>> readStorageBatch(
    CitizenBlockRef block,
    String pallet,
    String entry,
    List<List<Object>> keys,
  ) async {
    if (keys.isEmpty) return const [];
    final runtime = await getRuntimeContext(block);
    return getStorageBatch(
      block,
      keys.map((key) => runtime.storageKey(pallet, entry, key)).toList(),
    );
  }

  Future<List<Uint8List>> readStorageKeys(
    CitizenBlockRef block,
    String pallet,
    String entry, {
    List<Object> keys = const [],
    Uint8List? startKey,
    required int limit,
  }) async {
    final runtime = await getRuntimeContext(block);
    return getStorageKeysPaged(
      block,
      runtime.storageKey(pallet, entry, keys),
      startKey: startKey,
      limit: limit,
    );
  }

  Future<int> getBlockTimestamp(CitizenBlockRef block) =>
      readCitizenBlockTimestamp(block, getStorage);

  Future<String> getGenesisHash() async =>
      _payloadHex(_bytes(await _call('getGenesisHash')));
  Future<List<CitizenBlockRef>> getFinalizedBlockRange(
    BigInt start,
    BigInt end,
  ) async {
    if (start.isNegative || end < start || end - start >= BigInt.from(256)) {
      throw _failure(1);
    }
    final result = <CitizenBlockRef>[];
    for (var n = start; n <= end; n += BigInt.one) {
      final value = await getFinalizedBlockAt(n);
      if (value.number != n ||
          value.finality != CitizenBlockFinality.finalized) {
        {
          throw _failure(9);
        }
      }
      result.add(value);
    }
    return List.unmodifiable(result);
  }

  Future<void> refreshSyncStatus() => _sync.refresh();
  Future<String> encodeAccountId(String accountId) async =>
      await _call('encodeAccountId', {'accountId': accountId}) as String;
  Future<Uint8List?> getStorage(CitizenBlockRef block, Uint8List key) async {
    final v = await _call('getStorage', {..._at(block), 'key': key});
    return v == null ? null : _bytes(v);
  }

  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async =>
      (await _call('getStorageBatch', {..._at(block), 'keys': keys}) as List)
          .map((v) => v == null ? null : _bytes(v))
          .toList();
  Future<List<Uint8List>> getStorageKeysPaged(
    CitizenBlockRef block,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit = 100,
  }) async =>
      (await _call('getStorageKeysPaged', {
                ..._at(block),
                'prefix': prefix,
                'startKey': startKey,
                'limit': limit,
              })
              as List)
          .map(_bytes)
          .toList();
  Future<Uint8List> callRuntimeApi(
    CitizenBlockRef block,
    String method,
    Uint8List arguments,
  ) async => _bytes(
    await _call('callRuntimeApi', {
      ..._at(block),
      'method': method,
      'arguments': arguments,
    }),
  );
  Future<Uint8List?> getSystemEvents(CitizenBlockRef block) async {
    final v = await _call('getSystemEvents', _at(block));
    return v == null ? null : _bytes(v);
  }

  Future<List<CitizenSystemEvent>> getFinalizedEvents(
    CitizenBlockRef block,
  ) async => readCitizenFinalizedEvents(
    block,
    readRuntime: getRuntimeContext,
    readEvents: getSystemEvents,
  );
  Future<CitizenAccountBalance> getAccountBalance(
    String accountId, {
    bool forceRefresh = true,
  }) => balances.getAccountBalance(accountId, forceRefresh: forceRefresh);
  Future<List<CitizenAccountBalance>> getAccountBalances(
    List<String> accountIds, {
    bool forceRefresh = true,
  }) => balances.getAccountBalances(accountIds, forceRefresh: forceRefresh);
  Future<List<CitizenAccountBalance>> _readAccountBalances(
    List<String> accountIds,
  ) async =>
      (await _call('getAccountBalances', {'accountIds': accountIds}) as List)
          .map(_readBalance)
          .toList();
  Future<CitizenAccountNonce> getAccountNonce(String accountId) async {
    final v = _map(await _call('getAccountNonce', {'accountId': accountId}));
    return CitizenAccountNonce(
      accountId: _hexText(v['accountId']),
      bestBlock: _readBlock(v['bestBlock']),
      nonce: _big(v['nonce']),
    );
  }

  Future<CitizenFeeSnapshot> getFeeSnapshot({BigInt? amountFen}) async {
    final v = _map(
          await _call('getFeeSnapshot', {
            'amountFen': (amountFen ?? BigInt.zero).toString(),
          }),
        ),
        s = _map(v['snapshot']);
    return CitizenFeeSnapshot(
      bestBlock: _readBlock(s['bestBlock']),
      feeRateParts: _integer(s['feeRateParts']),
      minimumFeeFen: _big(s['minimumFeeFen']),
      existentialDepositFen: _big(s['existentialDepositFen']),
      FLAT_FEE: _big(s['FLAT_FEE']),
      feeFen: _big(v['feeFen']),
      minimumSelfPayFen: _big(v['minimumSelfPayFen']),
    );
  }

  Future<CitizenChainState> exportState() async {
    final v = _map(await _call('exportState'));
    return CitizenChainState(
      formatVersion: _integer(v['formatVersion']),
      finalized: _readBlock(v['finalized']),
      database: _bytes(v['database']),
    );
  }

  Future<void> importState(CitizenChainState value) async {
    await _call('importState', {
      'state': {
        'formatVersion': value.formatVersion,
        'finalized': _at(value.finalized)['block'],
        'database': value.database,
      },
    });
  }

  CitizenSdkOperation<CitizenWalletState> getWalletState() => _operation(
    'getWalletState',
    {},
    (raw) => _readWallet(raw, diagnose: Platform.isIOS),
  );
  CitizenSdkOperation<CitizenWalletInspection> inspectWallets() => _operation(
    'inspectWallets',
    {},
    (raw) {
      final v = _map(raw);
      return CitizenWalletInspection._(
        this,
        v['resource'] as String,
        _readWallet(v['state']),
      );
    },
    onDecodeError: (raw) async {
      // 解码失败没有 Dart 资源对象，仍用原资源 ID 归还 Swift 检查结果。
      if (raw case {'resource': final String id}) {
        await _call('closeResource', {'resource': id});
      }
    },
  );
  Future<CitizenWalletInputValidation> validatePassword(
    String password,
  ) async =>
      _readValidation(await _call('validatePassword', {'password': password}));
  Future<CitizenWalletInputValidation> validateMnemonic(
    String mnemonic,
    CitizenWalletWordCount count,
  ) async => _readValidation(
    await _call('validateMnemonic', {
      'mnemonic': mnemonic,
      'wordCount': count.value,
    }),
  );
  Future<List<String>> wordSuggestions(String prefix) async =>
      (await _call('wordSuggestions', {'prefix': prefix}) as List)
          .cast<String>();
  CitizenSdkOperation<CitizenSdkPreparedWallet> prepareWalletCreation({
    required CitizenWalletWordCount wordCount,
    String password = '',
  }) => _operation('prepareWalletCreation', {
    'wordCount': wordCount.value,
    'password': password,
  }, (v) => CitizenSdkPreparedWallet._(this, _map(v)['resource'] as String));
  CitizenSdkOperation<CitizenWalletProfile> importWallet({
    required String mnemonic,
    String password = '',
  }) => _operation('importWallet', {
    'mnemonic': mnemonic,
    'password': password,
  }, _readProfile);
  CitizenSdkOperation<CitizenWalletProfile> addAccounts({
    required String mnemonic,
    String password = '',
    CitizenAccountDerivation? derivation,
    required List<int> indices,
  }) => _operation('addAccounts', {
    'mnemonic': mnemonic,
    'password': password,
    'derivation': derivation?.value ?? 0,
    'indices': indices,
  }, _readProfile);
  CitizenSdkOperation<CitizenWalletProfile> addNextAccount({
    required String mnemonic,
    String password = '',
    CitizenAccountDerivation? derivation,
  }) => _operation('addNextAccount', {
    'mnemonic': mnemonic,
    'password': password,
    'derivation': derivation?.value ?? 0,
  }, _readProfile);
  CitizenSdkOperation<CitizenWalletState> importColdAccount(
    String account, {
    String name = '',
  }) => _operation('importColdAccount', {
    'account': account,
    'nameValue': name,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletProfile> setActiveAccount(
    String accountId,
  ) => _operation('setActiveAccount', {'accountId': accountId}, _readProfile);
  CitizenSdkOperation<CitizenWalletState> setActiveWallet({
    required BigInt expectedRevision,
    required int walletIndex,
  }) => _operation('setActiveWallet', {
    'revision': expectedRevision.toString(),
    'walletIndex': walletIndex,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletState> renameWallet({
    required BigInt expectedRevision,
    required int walletIndex,
    required String name,
  }) => _operation('renameWallet', {
    'revision': expectedRevision.toString(),
    'walletIndex': walletIndex,
    'nameValue': name,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletState> renameAccount({
    required String accountId,
    required String name,
  }) => _operation('renameAccount', {
    'accountId': accountId,
    'nameValue': name,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletState> deleteAccount(String accountId) =>
      _operation('deleteAccount', {'accountId': accountId}, _readWallet);
  CitizenSdkOperation<CitizenWalletState> deleteWallet() =>
      _operation('deleteWallet', {}, _readWallet);
  CitizenSdkOperation<CitizenWalletState> signAndDeleteWallet() =>
      _operation('signAndDeleteWallet', {}, _readWallet);
  CitizenSdkOperation<void> reconcileCleanup() =>
      _operation<void>('reconcileCleanup', {}, (_) {});
  CitizenSdkOperation<CitizenWalletState> reorderAccounts({
    required BigInt expectedRevision,
    required List<String> accountIds,
  }) => _operation('reorderAccounts', {
    'revision': expectedRevision.toString(),
    'accountIds': accountIds,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletSignature> sign({
    required String accountId,
    required Uint8List message,
  }) => _operation('sign', {
    'accountId': accountId,
    'message': message,
  }, (v) => CitizenWalletSignature(accountId: accountId, bytes: _bytes(v)));
  CitizenSdkOperation<CitizenSigningOutcome> beginSigning(
    CitizenSigningIntent intent,
  ) => _operation('beginSigning', {
    'accountId': intent.accountId,
    'payload': intent.payload,
    'transform': intent.transform.kind.name,
    'domain': intent.transform.domain,
    'transport': intent.externalSignerTransport?.name,
    'opaqueAction': intent.opaqueAction,
    'ttlSeconds': intent.ttlSeconds,
  }, _readSigning);
  CitizenSdkOperation<CitizenSigningCompleted> consumeExternalSignature({
    required String sessionId,
    required String response,
  }) => _operation('consumeExternalSignature', {
    'signingSession': sessionId,
    'response': response,
  }, (v) => _readSigning(v) as CitizenSigningCompleted);
  Future<bool> cancelSigning(String sessionId) async =>
      await _call('cancelSigning', {'signingSession': sessionId}) as bool;
  static Future<bool> verify({
    required String accountId,
    required Uint8List signature,
    required Uint8List payload,
  }) async =>
      await _raw('verify', {
            'accountId': citizenAccountIdBytes(accountId),
            'signature': signature,
            'message': payload,
          })
          as bool;
  static Future<Uint8List> encodePayload(CitizenSigningPayload payload) async =>
      _bytes(
        await _raw('encodeSigningPayload', {
          'kind': payload.kind,
          'fieldsJson': payload.fieldsJson,
          'bytes': payload.payloadBytes,
        }),
      );
  Uint8List _transferRequest(
    String op, {
    String? id,
    CitizenOnchainTransferDraft? draft,
  }) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({'op': op, 'transferId': ?id, 'draft': ?draft?._wire()}),
    ),
  );

  @override
  Future<CitizenOnchainTransferPreview> previewOnchainTransfer(
    CitizenOnchainTransferDraft draft,
  ) async {
    final value = _map(
      jsonDecode(
        utf8.decode(
          _bytes(
            await _call('previewOnchainTransfer', {
              'request': _transferRequest('preview', draft: draft),
            }),
          ),
        ),
      ),
    );
    final result = CitizenOnchainTransferPreview(
      transferId: value['transferId'] as String,
      genesisHash: value['genesisHash'] as String,
      payerAccountId: value['payerAccountId'] as String,
      payerAddress: value['payerAddress'] as String,
      recipientAccountId: value['recipientAccountId'] as String,
      recipientAddress: value['recipientAddress'] as String,
      recipientCid: value['recipientCid'] as String?,
      amountFen: _big(value['amountFen']),
      feeFen: _big(value['feeFen']),
      balanceFen: _big(value['balanceFen']),
      existentialDepositFen: _big(value['existentialDepositFen']),
      remark: value['remark'] as String,
      callDataHash: value['callDataHash'] as String,
    );
    if (result.payerAccountId != draft.sourceAccountId ||
        result.amountFen != draft.amountFen ||
        result.remark != draft.remark) {
      await cancelOnchainTransfer(result.transferId);
      throw _failure(9, '转账预览与表单不一致');
    }
    return result;
  }

  @override
  Future<CitizenTransactionExecution> confirmOnchainTransfer(String id) async {
    traceTransfer(id, 'dart_sdk_confirm_start');
    final timer = transferDiagnosticsEnabled ? (Stopwatch()..start()) : null;
    try {
      final result = _readTransaction(
        await _call('confirmOnchainTransfer', {
          'request': _transferRequest('confirm', id: id),
          if (transferDiagnosticsEnabled) 'diagnosticTransferId': id,
        }),
      );
      if (result.executionId != id) throw _failure(9);
      if (timer != null) {
        final details = result is CitizenTransactionExecutionCompleted
            ? 'tx_hash=${_hexText(result.transactionHash)} resolution=${result.resolution.name}'
            : 'resolution=external_signing';
        traceTransfer(
          id,
          'dart_sdk_confirm_end',
          'execution_id=${result.executionId} result=success elapsed_us=${timer.elapsedMicroseconds} $details',
        );
      }
      return result;
    } catch (_) {
      if (timer != null) {
        traceTransfer(
          id,
          'dart_sdk_confirm_end',
          'result=failed elapsed_us=${timer.elapsedMicroseconds}',
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> cancelOnchainTransfer(String id) async {
    await _call('cancelOnchainTransfer', {
      'request': _transferRequest('cancel', id: id),
    });
  }

  @override
  Future<CitizenTransactionHistoryRecord?> getOnchainTransferRecord(
    CitizenOnchainTransferPreview transfer,
  ) async {
    final result = _readHistory(
      await _call('getOnchainTransferRecord', {
        'request': _transferRequest('record', id: transfer.transferId),
      }),
    );
    if (result.records.isEmpty) return null;
    final record = result.records.single;
    if (record.executionId != transfer.transferId ||
        record.sourceAccountId != transfer.payerAccountId ||
        record.callDataHash != transfer.callDataHash) {
      throw _failure(9, 'SDK 交易记录与已确认的转账不一致');
    }
    return record;
  }

  @override
  Stream<CitizenTransactionHistoryRecord> watchOnchainTransfer(
    CitizenOnchainTransferPreview transfer,
  ) => watchCitizenTransferRecord(
    events: events,
    readRecord: () => getOnchainTransferRecord(transfer),
  );

  Future<CitizenPreparedTransaction> prepareTransaction(
    Uint8List sourceAccountId,
    Uint8List callData,
  ) async => _readPrepared(
    await _call('prepareTransaction', {
      'sourceAccountId': sourceAccountId,
      'callData': callData,
    }),
  );
  // 清算账户按创世哈希、银行和钱包定位。金额只传整数分。
  Future<Map<String, dynamic>?> getOffbankAccount(String wallet, String offbankCid) async {
    final genesis = network!.genesisHash;
    final raw = await _call('getOffbankAccount', {
      'genesisHash': genesis, 'offbankCid': offbankCid, 'wallet': wallet,
    });
    final result = jsonDecode(raw as String) as Map<String, dynamic>;
    final value = result['value'] as Map<String, dynamic>?;
    if (result['genesisHash'] != genesis || !result.containsKey('value') ||
        (value != null && (value['wallet'] != wallet || value['offbankCid'] != offbankCid))) {
      throw const FormatException('清算账户不匹配');
    }
    return value;
  }

  /// 资金数据经 SDK 验证的 TLS 通道发送，平台返回原始响应。
  Future<String> offbankRequest(String request) async =>
      await _call('offbankRequest', {'request': request}) as String;

  Future<CitizenPreparedTransaction> prepareOffbank({
    required OffbankOperation operation,
    required String wallet,
    required String offbankCid,
    BigInt? amount,
    String? approval,
  }) async {
    if (!isCitizenAccountId(wallet) || offbankCid.isEmpty ||
        (operation == OffbankOperation.close) != (amount == null) ||
        (amount != null && (amount.isNegative || amount.bitLength > 128 ||
            (amount == BigInt.zero && operation != OffbankOperation.open))) ||
        (operation == OffbankOperation.withdraw || operation == OffbankOperation.close)
            != (approval != null) || approval == '') {
      throw ArgumentError('清算交易参数无效');
    }
    return _readPrepared(await _call(operation.method, {
      'genesisHash': network!.genesisHash, 'offbankCid': offbankCid, 'wallet': wallet,
      if (amount != null) 'amount': amount.toString(),
      'approval': ?approval,
    }));
  }

  /// 由正式 SDK 校验最终块并构造原文；共享 Dart 审阅包独立复核签名字节。
  Future<FundingReview> reviewMandate({
    required String wallet, required String offbankCid, required String authorizationId,
    required int validUntilMs, required Map<String, Object> terms,
  }) async {
    final action = protocol.QrActions.citizenPayAuthorize;
    final subject = terms['recipientSubject'] as Map?;
    final expected = <String, Object?>{
      'genesis_hash': network!.genesisHash, 'offbank_cid_number': offbankCid,
      'payer_account_id': wallet, 'authorization_id': '0x$authorizationId',
        'payer_cid': terms['payerCid'], 'recipient_account_id': terms['recipient'],
        'recipient_cid_number': subject?['cid'],
        'recipient_kind': const {'person': '个人', 'institution': '机构'}[subject?['kind']],
        'immediate': const {true: '是', false: '否'}[terms['immediate']],
        'recipient_offbank_cid': terms['recipientOffbankCid'],
        'total_limit': terms['totalLimit'],
        'expires_at_ms': terms['expiresAtMs'].toString(),
    };
    final amount = terms['amount'] as String;
    final fee = terms['maxFee'] as String;
    final response = jsonDecode(await _call('reviewMandate', {
      'genesisHash': network!.genesisHash, 'action': action, 'wallet': wallet,
      'offbankCid': offbankCid, 'authorizationId': authorizationId, 'validUntilMs': validUntilMs,
      'terms': jsonEncode(terms),
    }) as String) as Map;
    return _fundingReview(response, action, wallet, validUntilMs, expected, amount, fee);
  }

  Future<Uint8List> reviewMandateRevocation({
    required String wallet, required String offbankCid, required String authorizationId,
  }) async {
    const action = 0x130a;
    final response = jsonDecode(await _call('reviewMandate', {
      'genesisHash': network!.genesisHash, 'action': action, 'wallet': wallet,
      'offbankCid': offbankCid, 'authorizationId': authorizationId,
      'validUntilMs': DateTime.now().millisecondsSinceEpoch + 300000,
    }) as String) as Map;
    final raw = response['revokeCall'];
    final fields = raw is String ? protocol.PayloadDecoder.decode(raw,
      expectedAction: 'revoke_offbank',
      context: protocol.ReviewContext(networkByGenesis: (_) => null,
        encodeAddress: (_, _) => throw const FormatException()))?.fields : null;
    if (fields == null || fields['offbank_cid_number'] != offbankCid ||
        fields['authorization_id'] != '0x$authorizationId') {
      throw const FormatException('撤销交易与授权不符');
    }
    return _bytes(raw as String);
  }

  Future<FundingReview> reviewOffbankPay({
    required String wallet, required String offbankCid, required String recipientOffbankCid,
    required String recipientAccountId, required BigInt amount, required BigInt maxFee,
    required String requestId, required int validUntilMs,
  }) async {
    final expected = <String, Object?>{
      'genesis_hash': network!.genesisHash, 'offbank_cid_number': offbankCid,
      'payer_account_id': wallet, 'request_id': '0x$requestId',
      'recipient_offbank_cid': recipientOffbankCid, 'recipient_account_id': recipientAccountId,
      'expires_at_ms': (validUntilMs + const Duration(days: 1).inMilliseconds).toString(),
    };
    final response = jsonDecode(await _call('reviewOffbankPay', {
      'genesisHash': network!.genesisHash,'wallet': wallet, 'offbankCid': offbankCid,
      'recipientOffbankCid':recipientOffbankCid,'recipientAccountId':recipientAccountId,
      'amount':amount.toString(),'maxFee':maxFee.toString(),
      'requestId':requestId,'validUntilMs':validUntilMs,
    }) as String) as Map;
    return _fundingReview(response, protocol.QrActions.offbankPay, wallet, validUntilMs,
        expected, amount.toString(), maxFee.toString());
  }

  FundingReview _fundingReview(Map response, int action, String wallet, int validUntilMs,
      Map<String, Object?> expected, String amount, String fee) {
    if (response['payload'] is! String || !RegExp(r'^0x(?:[0-9a-f]{2}){1,512}$').hasMatch(response['payload'])) {
      throw const FormatException('资金原文无效');
    }
    final payload = _bytes(response['payload']);
    final fields = protocol.PayloadDecoder.decode(response['payload'] as String,
        expectedAction: protocol.QrActions.actionKeyForCode(action),
        context: protocol.ReviewContext(networkByGenesis: (_) => null,
            encodeAddress: (_, _) => throw const FormatException()))?.fields;
    if (fields == null || network?.genesisHash != expected['genesis_hash'] ||
        fields['valid_until_ms'] != validUntilMs.toString() ||
        expected.entries.any((e) => e.value == null || fields[e.key] != e.value)) {
      throw const FormatException('资金原文与请求不符');
    }
    if (fields['amount_fen'] != amount || fields['max_fee_fen'] != fee) {
      throw const FormatException('资金原文与本金或费用上限不符');
    }
    final domain = _bytes(response['domain']);
    final deadline = validUntilMs ~/ 1000;
    final digest = protocol.qrSigningBytes(protocol.SignReviewRequest(
      action: action, payloadBytes: payload, signerAccountId: wallet, expiresAt: deadline,
    ), accountId: wallet);
    if (response['validUntilMs'] != validUntilMs || domain.length != 4 ||
        _payloadHex(digest) != '0x${response['digest']}' ||
        _payloadHex(CitizenScale.blake2b256([...domain,...payload])) != _payloadHex(digest)) {
      throw const FormatException('签名材料校验失败');
    }
    return (action: action, payload: payload, domain: domain, deadline: deadline,
      digest: response['digest'] as String);
  }

  Future<CitizenPreparedTransaction> prepareCitizenPayOnce({
    required String genesisHash,
    required String payer,
    required String recipient,
    required String recipientKind,
    required String recipientCid,
    required String amount,
    required String authorizationId,
    required int validUntilMs,
  }) async => _readPrepared(
    await _call('prepareCitizenPayOnce', {
      'genesisHash': genesisHash,
      'payer': payer,
      'recipient': recipient,
      'recipientKind': recipientKind,
      'recipientCid': recipientCid,
      'amount': amount,
      'authorizationId': authorizationId,
      'validUntilMs': validUntilMs,
    }),
  );

  Future<void> cancelPreparedTransaction(String id) async {
    await _call('cancelPreparedTransaction', {'preparationId': id});
  }

  Future<CitizenTransactionExecution> executePreparedTransaction(
    String id,
  ) async => _readTransaction(
    await _call('executePreparedTransaction', {'preparationId': id}),
  );
  @override
  Future<CitizenTransactionExecutionCompleted>
  consumePreparedTransactionQrResponse(
    String executionId,
    String response,
  ) async {
    final value = _readTransaction(
      await _call('consumePreparedTransactionQrResponse', {
        'executionId': executionId,
        'response': response,
      }),
    );
    if (value is! CitizenTransactionExecutionCompleted ||
        value.executionId != executionId) {
      throw _failure(9);
    }
    return value;
  }

  @override
  Future<void> cancelPreparedTransactionExecution(String id) async {
    await _call('cancelPreparedTransactionExecution', {'executionId': id});
  }

  Future<CitizenTransactionHistoryPage> getTransactionHistory({
    String? beforeExecutionId,
    int limit = 100,
  }) async => _readHistory(
    await _call('getTransactionHistory', {
      'beforeExecutionId': beforeExecutionId,
      'limit': limit,
    }),
  );
  Future<CitizenTransactionHistoryPage> syncTransactionHistory() async =>
      _readHistory(await _call('syncTransactionHistory'));
  Future<void> close() async {
    if (_closed) return;
    for (final close in _resources.toList()) {
      await close();
    }
    await _call('close');
    _closed = true;
    // 原生关闭回执已确认释放，事件通道可能随原生句柄一起结束。
    _lifecycle = CitizenSdkLifecycle.disposed;
    _sync.close();
    _instances.remove(_id);
    if (_instances.isEmpty && _opening.isEmpty) {
      final subscription = _subscription;
      _subscription = null;
      await subscription?.cancel();
      _early.clear();
    }
    await _events.close();
    if (storageScope != null) await balances.close();
  }
}

// App客户端的已验证区块投影与展示缓存，读取仍来自原生SDK。
Future<List<CitizenSystemEvent>> readCitizenFinalizedEvents(
  CitizenBlockRef block, {
  required Future<Uint8List?> Function(CitizenBlockRef) readEvents,
  required Future<CitizenRuntimeContext> Function(CitizenBlockRef) readRuntime,
}) async {
  if (block.finality != CitizenBlockFinality.finalized) {
    throw StateError('事件读取需要 finalized 块');
  }
  final bytes = await readEvents(block);
  if (bytes == null) return const [];
  final runtime = await readRuntime(block);
  _requireEventBlock(block, runtime.block);
  return runtime.decodeSystemEvents(bytes);
}

void _requireEventBlock(CitizenBlockRef block, CitizenBlockRef evidence) {
  if (evidence.finality != CitizenBlockFinality.finalized ||
      block.hash != evidence.hash ||
      block.number != evidence.number) {
    throw StateError('事件证据与 finalized 块不一致');
  }
}

/// 钱包事件发现只交付已验证事实，记录、游标和业务呈现由调用者负责。 / Wallet event discovery only delivers verified facts, and the caller is responsible for the record, cursor and business presentation.
Future<CitizenWalletBlockEvents> readCitizenWalletEvents(
  CitizenBlockRef block,
  Iterable<String> accountIds, {
  required Future<List<CitizenSystemEvent>> Function(CitizenBlockRef)
  readEvents,
  required Future<CitizenBlockBody> Function(CitizenBlockRef) readBody,
}) async {
  if (block.finality != CitizenBlockFinality.finalized) {
    throw StateError('钱包事件读取需要 finalized 块');
  }
  final accounts = accountIds
      .map((id) => citizenAccountIdFromBytes(citizenAccountIdBytes(id)))
      .toSet();
  final events = accounts.isEmpty
      ? const <CitizenSystemEvent>[]
      : await readEvents(block);
  final outcomes = <int, CitizenExecutionStatus>{};
  final transfers =
      <int, (CitizenSystemEvent, String, String, BigInt, String?)>{};
  final unmatched = <(int?, String, String, BigInt), List<int>>{};
  final fees = <(CitizenSystemEvent, String, BigInt)>[];
  final rewards = <CitizenRewardFact>[];
  for (final event in events) {
    final index = event.extrinsicIndex;
    switch ((event.pallet, event.name)) {
      case ('System', 'ExtrinsicSuccess' || 'ExtrinsicFailed'):
        if (index == null || outcomes.containsKey(index)) {
          throw const FormatException('System 执行终态缺少索引或存在重复');
        }
        outcomes[index] = event.name == 'ExtrinsicSuccess'
            ? CitizenExecutionStatus.success
            : CitizenExecutionStatus.failed;
      case ('FullnodeIssue', 'FullnodeIssuanceIssued'):
        final recipient = citizenAccountIdFromBytes(
          event.fieldBytes('reward_account_id'),
        );
        if (!accounts.contains(recipient)) continue;
        final amount = event.fieldUnsigned('amount');
        final miner = citizenAccountIdFromBytes(
          event.fieldBytes('miner_account_id'),
        );
        if (amount <= BigInt.zero ||
            event.fieldUnsigned('block') != block.number ||
            event.extrinsicIndex != null) {
          throw const FormatException('铸块奖励金额、高度或事件阶段无效');
        }
        rewards.add((
          accountId: recipient,
          minerAccountId: miner,
          amountFen: amount,
          eventIndex: event.eventIndex,
        ));
      case ('Onchain', 'FeePaid'):
        final payer = citizenAccountIdFromBytes(event.fieldBytes('account_id'));
        if (!accounts.contains(payer)) continue;
        final amount = event.fieldUnsigned('fee');
        if (amount == BigInt.zero) {
          throw const FormatException('FeePaid 金额须大于零');
        }
        fees.add((event, payer, amount));
      case ('Balances', 'Transfer'):
      case ('Onchain', 'TransferWithRemark'):
        final plain = event.pallet == 'Balances';
        final from = citizenAccountIdFromBytes(
          event.fieldBytes(plain ? 'from' : 'from_account_id'),
        );
        final to = citizenAccountIdFromBytes(
          event.fieldBytes(plain ? 'to' : 'beneficiary_account_id'),
        );
        if (!accounts.contains(from) && !accounts.contains(to)) continue;
        final amount = event.fieldUnsigned('amount');
        if (amount == BigInt.zero) {
          throw const FormatException('本金转移金额须大于零');
        }
        final key = (index, from, to, amount);
        if (plain) {
          transfers[event.eventIndex] = (event, from, to, amount, null);
          (unmatched[key] ??= []).add(event.eventIndex);
        } else {
          final matches = unmatched[key];
          if (matches == null || matches.isEmpty) {
            throw const FormatException('备注事件缺少同一执行的前序本金事件');
          }
          final eventIndex = matches.removeLast();
          final principal = transfers[eventIndex]!.$1;
          final remark = event.fieldBytes('remark');
          transfers[eventIndex] = (
            principal,
            from,
            to,
            amount,
            remark.isEmpty ? null : utf8.decode(remark, allowMalformed: true),
          );
        }
    }
  }

  CitizenExecutionStatus? status(CitizenSystemEvent event) {
    final index = event.extrinsicIndex;
    if (index == null) return null;
    return outcomes[index] ??
        (throw const FormatException('钱包事件缺少同索引的 System 执行结果'));
  }

  final confirmed = transfers.values
      .where((transfer) => status(transfer.$1) != CitizenExecutionStatus.failed)
      .toList();
  final indices = <int>{
    for (final (event, _, _, _, _) in confirmed) ?event.extrinsicIndex,
    for (final (event, _, _) in fees) ?event.extrinsicIndex,
  };
  final hashes = <int, String>{};
  if (indices.isNotEmpty) {
    final body = await readBody(block);
    _requireEventBlock(block, body.block);
    for (final index in indices) {
      hashes[index] = body.transactionHashAt(index);
    }
  }
  return CitizenWalletBlockEvents(
    block: block,
    rewards: rewards,
    transfers: [
      for (final (event, from, to, amount, remark) in confirmed)
        (
          fromAccountId: from,
          toAccountId: to,
          amountFen: amount,
          remark: remark,
          eventIndex: event.eventIndex,
          extrinsicIndex: event.extrinsicIndex,
          transactionHash: hashes[event.extrinsicIndex],
        ),
    ],
    fees: [
      for (final (event, payer, amount) in fees)
        (
          accountId: payer,
          feeFen: amount,
          eventIndex: event.eventIndex,
          extrinsicIndex: event.extrinsicIndex,
          transactionHash: hashes[event.extrinsicIndex],
          status: status(event),
        ),
    ],
  );
}

/// 推导候选人以太坊表示；准备情况需要进行连锁检查。 / Derive the candidate Ethereum representation; readiness requires a chain check.
String citizenEvmAddressFromAccountId(String accountId) {
  final bytes = _chainCodec({
    'op': 'account_evm_address',
    'account_id': citizenAccountIdBytes(accountId),
  });
  return '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
}

/// 固定链协议的 Timestamp.Now，严格使用调用方交付的同一块。 / Timestamp.Now of the fixed chain protocol strictly uses the same piece delivered by the caller.
Future<int> readCitizenBlockTimestamp(
  CitizenBlockRef block,
  Future<Uint8List?> Function(CitizenBlockRef, Uint8List) read,
) async {
  if (block.finality != CitizenBlockFinality.finalized) {
    throw const FormatException('链时间需要 finalized 块');
  }
  return decodeCitizenTimestamp(
    await read(block, CitizenScale.storagePrefix('Timestamp', 'Now')),
  );
}

int decodeCitizenTimestamp(Uint8List? value) {
  if (value == null || value.length != 8) {
    throw const FormatException('已验证区块缺少准确 Timestamp.Now');
  }
  final number = CitizenScale.readUnsigned(value, 0, 8);
  if (number <= BigInt.zero || !number.isValidInt) {
    throw const FormatException('链时间超出整数范围');
  }
  return number.toInt();
}

final class CitizenBalanceState<T> extends ChangeNotifier {
  CitizenBalanceState(this._loader);

  final Future<T> Function(bool forceRefresh) _loader;
  T? _value;
  Object? _error;
  Future<void>? _loading;
  T? get value => _value;
  bool get hasError => _error != null;
  Object? get error => _error;
  bool get isLoading => _loading != null;

  /// 委托 SDK 核对最新区块；同一状态合并在途操作，保留可显示金额。 / Entrust SDK to check the latest block; combine in-the-way operations in the same state, and keep the displayable amount.
  Future<void> load({bool forceRefresh = false}) {
    final running = _loading;
    if (running != null) return running;
    final completed = Completer<void>();
    _loading = completed.future;
    _error = null;
    // 读取可能在首帧绑定时开始；通知延后，避免组件构建期间反向 setState。 / Reading may start when the first frame is bound; the notification is delayed to avoid reverse setState during component construction.
    unawaited(
      Future<void>.microtask(() async {
        notifyListeners();
        try {
          _accept(await _loader(forceRefresh));
        } catch (error) {
          _error = error;
        } finally {
          _loading = null;
          notifyListeners();
          completed.complete();
        }
      }),
    );
    return completed.future;
  }

  void _accept(T value) {
    final previous = _value;
    final changed =
        _error != null ||
        (previous is CitizenAccountBalance && value is CitizenAccountBalance
            ? !CitizenBalances._sameAmount(previous, value)
            : previous != value);
    _value = value;
    _error = null;
    if (changed) notifyListeners();
  }

  void _fail(Object error) {
    _error = error;
    notifyListeners();
  }

  void _clear() {
    _value = null;
    _error = null;
    notifyListeners();
  }
}

/// 原始快照宿主 I/O；update 必须在同一事务中完成读取、转换和写入。 / Host I/O for raw snapshots; update must read, transform, and write within the same transaction.
typedef CitizenBalanceStorage = ({
  Future<String?> Function(CitizenStorageScope scope, String accountId) read,
  Future<void> Function(
    CitizenStorageScope scope,
    String accountId,
    String? Function(String?) update,
  )
  write,
});

/// 每个 SDK 会话的一份余额快照；展示缓存不授予交易权限。 / A balance snapshot of each SDK session; show that the cache does not grant transaction permissions.
final class CitizenBalances {
  CitizenBalances({
    required CitizenStorageScope scope,
    required Future<List<CitizenAccountBalance>> Function(
      List<String> accountIds,
    )
    getAccountBalances,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    CitizenBalanceStorage? storage,
  }) : _scope = scope,
       _getAccountBalances = getAccountBalances,
       _getFinalizedHead = getFinalizedHead,
       _storage = storage;

  final CitizenStorageScope _scope;
  final CitizenBalanceStorage? _storage;
  final Future<List<CitizenAccountBalance>> Function(List<String>)
  _getAccountBalances;
  final Future<CitizenBlockRef> Function()? _getFinalizedHead;
  final _inflight = <String, Future<CitizenAccountBalance>>{};
  final _queued = <String, Completer<CitizenAccountBalance>>{};
  final _accountStates = <String, CitizenBalanceState<CitizenAccountBalance>>{};
  final _localReads = <String, Future<CitizenAccountBalance?>>{};
  final _removing = <String>{};
  final _epochs = <String, int>{};
  final _watched = <String, int>{};
  CitizenBlockRef? _head;
  Future<CitizenBlockRef>? _headFlight;
  Future<void>? _draining, _observing;
  bool _checkHead = false;
  bool _scheduled = false, _foreground = true, _closed = false, _dirty = false;

  CitizenBalanceState<CitizenAccountBalance> accountState(String accountId) {
    _requireAccountId(accountId);
    return _accountStates.putIfAbsent(
      accountId,
      () => CitizenBalanceState(
        (force) => getAccountBalance(accountId, forceRefresh: force),
      ),
    );
  }

  /// 页面可见时登记；最后一个引用释放后停止该账户的自动读取。 / Register when the page is visible; stop the automatic reading of the account after the last reference is released.
  VoidCallback watch(Iterable<String> accountIds) {
    if (_closed) throw StateError('余额服务已关闭');
    final ids = accountIds.toSet();
    for (final id in ids) {
      _requireAccountId(id);
      if (_removing.contains(id)) throw StateError('余额正在清理');
    }
    for (final id in ids) {
      _watched.update(id, (n) => n + 1, ifAbsent: () => 1);
    }
    _requestObserved();
    final epochs = {for (final id in ids) id: _epochs[id]};
    var released = false;
    return () {
      if (released) return;
      released = true;
      for (final id in ids) {
        if (epochs[id] != _epochs[id]) continue;
        final count = _watched[id];
        if (count == null) continue;
        if (count == 1) {
          _watched.remove(id);
        } else {
          _watched[id] = count - 1;
        }
      }
    };
  }

  void finalized(CitizenBlockRef block, {bool refreshWatched = true}) {
    if (_closed) return;
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('余额需要 finalized 区块');
    }
    final old = _head;
    if (old != null && block.number < old.number) return;
    if (old != null && block.number == old.number) {
      if (old.hash != block.hash) throw StateError('同高度 finalized 证明冲突');
      return;
    }
    _head = block;
    if (refreshWatched) _requestObserved();
  }

  void setForeground(bool value) {
    if (_closed) return;
    _foreground = value;
    if (value) _requestObserved(checkHead: true);
  }

  void _requestObserved({bool checkHead = false}) {
    if (_closed || !_foreground || _watched.isEmpty) return;
    _dirty = true;
    _checkHead = _checkHead || checkHead;
    if (_observing != null) return;
    _observing =
        Future<void>.microtask(() async {
          while (_dirty && !_closed && _foreground && _watched.isNotEmpty) {
            _dirty = false;
            final refreshHead = _checkHead;
            _checkHead = false;
            try {
              await _load(
                _watched.keys.toList(),
                automatic: true,
                forceRefresh: refreshHead,
              );
            } on Object {
              /* 下一最终块、重新显示或手动重试再读，不增加轮询。 / The next final block, re-display or manually retry and read, without adding polling. */
            }
          }
        }).whenComplete(() {
          _observing = null;
        });
  }

  Future<void> restore(Iterable<String> accountIds) async {
    await Future.wait(accountIds.toSet().map(read));
  }

  Future<void> remove(Iterable<String> accountIds) async {
    for (final id in accountIds.toSet()) {
      if (!_removing.add(id)) throw StateError('余额正在清理');
      _epochs.update(id, (value) => value + 1, ifAbsent: () => 1);
      _watched.remove(id);
      try {
        final state = _accountStates[id];
        await Future.wait(
          <Future<Object?>>[
            ?_inflight[id],
            ?_localReads[id],
            ?state?._loading,
          ].map((value) async {
            try {
              await value;
            } on Object {
              // 原读请求自行交付失败；清理仍等待结束后继续移除。 / The original read request failed to be delivered by itself; the cleaning is still waiting for the end to continue to be removed.
            }
          }),
        );
        await _storage?.write(_scope, id, (raw) {
          _scopedRecord(raw);
          if (_closed) return raw;
          return null;
        });
        _accountStates.remove(id);
        state?._clear();
      } finally {
        _removing.remove(id);
      }
    }
  }

  Future<void> _latest(bool refresh) async {
    final loader = _getFinalizedHead;
    if (loader == null || (!refresh && _head != null)) return;
    final flight = _headFlight ??= loader();
    try {
      finalized(await flight);
    } finally {
      if (identical(_headFlight, flight)) _headFlight = null;
    }
  }

  bool _current(CitizenAccountBalance? value) {
    if (value == null) return false;
    final head = _head;
    if (head == null) return _getFinalizedHead == null;
    return value.block.number == head.number && value.block.hash == head.hash;
  }

  Future<CitizenAccountBalance> getAccountBalance(
    String accountId, {
    bool forceRefresh = false,
  }) async => (await getAccountBalances([
    accountId,
  ], forceRefresh: forceRefresh)).single;

  /// 订阅、预检、单账户和批量查询共用同一队列。 / Subscription, pre-check, single account and batch query share the same queue.
  Future<List<CitizenAccountBalance>> getAccountBalances(
    List<String> accountIds, {
    bool forceRefresh = false,
  }) => _load(accountIds, forceRefresh: forceRefresh);

  Future<List<CitizenAccountBalance>> _load(
    List<String> accountIds, {
    bool forceRefresh = false,
    bool automatic = false,
  }) async {
    if (_closed) throw StateError('余额服务已关闭');
    final ids = accountIds.toSet().toList();
    for (final id in ids) {
      _requireAccountId(id);
      if (_removing.contains(id)) throw StateError('余额正在清理');
    }
    if (ids.isEmpty) return const [];
    final epochs = {for (final id in ids) id: _epochs[id]};
    try {
      await restore(ids);
      if (automatic) {
        if (!_foreground) return const [];
        ids.removeWhere((id) => !_watched.containsKey(id));
        if (ids.isEmpty) return const [];
      }
      await _latest(forceRefresh);
    } catch (error) {
      for (final id in ids) {
        if (!_closed && !_removing.contains(id) && epochs[id] == _epochs[id]) {
          accountState(id)._fail(error);
        }
      }
      rethrow;
    }
    final results = <String, CitizenAccountBalance>{};
    while (true) {
      if (automatic) {
        if (!_foreground) return const [];
        ids.removeWhere((id) => !_watched.containsKey(id));
        if (ids.isEmpty) return const [];
      }
      final futures = <Future<CitizenAccountBalance>>[];
      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        if (_closed || _removing.contains(id) || epochs[id] != _epochs[id]) {
          throw StateError('余额读取已失效');
        }
        final value = accountState(id).value;
        if (_current(value) && !(forceRefresh && _getFinalizedHead == null)) {
          accountState(id)._accept(value!);
          results[id] = value;
        } else {
          futures.add(_queue(id));
        }
      }
      if (futures.isEmpty) break;
      for (final value in await Future.wait(futures)) {
        results[value.accountId] = value;
      }
      forceRefresh = false;
      if (_head == null || ids.every((id) => _current(results[id]))) break;
    }
    return [for (final id in (automatic ? ids : accountIds)) results[id]!];
  }

  Future<CitizenAccountBalance> _queue(String id) {
    final running = _inflight[id];
    if (running != null) return running;
    final pending = Completer<CitizenAccountBalance>();
    _queued[id] = pending;
    _inflight[id] = pending.future;
    if (_draining == null) _scheduleDrain();
    return pending.future;
  }

  void _scheduleDrain() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _draining = _drain().whenComplete(() {
        _draining = null;
        if (_queued.isNotEmpty) _scheduleDrain();
      });
    });
  }

  Future<void> _drain() async {
    while (_queued.isNotEmpty) {
      final ids = _queued.keys.take(1990).toList();
      final pending = {for (final id in ids) id: _queued.remove(id)!};
      final epochs = {for (final id in ids) id: _epochs[id]};
      final target = _head;
      try {
        if (_closed) throw StateError('余额服务已关闭');
        final values = await _getAccountBalances(ids);
        if (values.length != ids.length) throw StateError('余额响应数量不一致');
        for (var i = 0; i < ids.length; i++) {
          _validate(values[i], ids[i]);
          if (values[i].block.hash != values.first.block.hash ||
              values[i].block.number != values.first.block.number ||
              target != null && values[i].block.number < target.number) {
            throw StateError('余额没有绑定同一最新最终区块');
          }
        }
        finalized(values.first.block);
        for (var i = 0; i < ids.length; i++) {
          final id = ids[i];
          if (_closed || _removing.contains(id) || epochs[id] != _epochs[id]) {
            throw StateError('余额读取已失效');
          }
          final value = await _put(values[i]);
          if (_closed || _removing.contains(id) || epochs[id] != _epochs[id]) {
            throw StateError('余额读取已失效');
          }
          accountState(id)._accept(value);
          pending[id]!.complete(value);
        }
      } catch (error, stack) {
        for (final id in ids) {
          if (!_closed &&
              !_removing.contains(id) &&
              epochs[id] == _epochs[id]) {
            accountState(id)._fail(error);
          }
          if (!pending[id]!.isCompleted) {
            pending[id]!.completeError(error, stack);
          }
        }
      } finally {
        for (final id in ids) {
          // 仅移除已结束任务的引用，不启动或再次等待这个Future。 / Only remove the reference of the completed task, do not start or wait for this Future again.
          final _ = _inflight.remove(id);
        }
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    _watched.clear();
    await _draining;
    if (_queued.isNotEmpty) await _drain();
    await Future.wait(
      _localReads.values.toList().map((f) async {
        try {
          await f;
        } on Object {
          // 原调用方保留读取失败；关闭只负责等待全部已发请求结束。 / The original caller retains the failure of reading; the shutdown is only responsible for waiting for the end of all sent requests.
        }
      }),
    );
  }

  static bool _sameAmount(CitizenAccountBalance? a, CitizenAccountBalance b) =>
      a != null && a.freeFen == b.freeFen && a.reservedFen == b.reservedFen;

  Future<CitizenAccountBalance?> read(String accountId) async {
    _requireAccountId(accountId);
    if (_closed || _removing.contains(accountId)) throw StateError('余额读取已失效');
    final epoch = _epochs[accountId];
    final current = accountState(accountId).value;
    if (current != null) return current;
    final running = _localReads[accountId];
    if (running != null) return running;
    final reading = _readStored(accountId);
    _localReads[accountId] = reading;
    try {
      final value = await reading;
      if (_closed ||
          _removing.contains(accountId) ||
          epoch != _epochs[accountId]) {
        throw StateError('余额读取已失效');
      }
      // 在途数据库旧读不能覆盖已经刷新完成的内存值。 / The old reading of the in-way database cannot overwrite the refreshed memory value.
      final state = accountState(accountId);
      if (state.value == null && value != null) state._accept(value);
      return state.value;
    } finally {
      final _ = _localReads.remove(accountId);
    }
  }

  Future<CitizenAccountBalance?> _readStored(String accountId) async =>
      _decodeChain(
        _scopedRecord(await _storage?.read(_scope, accountId))['chain'],
        accountId,
      );

  Future<CitizenAccountBalance> _put(CitizenAccountBalance value) async {
    final id = value.accountId;
    final current = accountState(id).value;
    if (current != null) _requireCurrent(value, current);
    if (_sameAmount(current, value)) return value;
    await _storage?.write(_scope, id, (raw) {
      final record = _scopedRecord(raw);
      if (_closed) return raw;
      record['scope'] = _scope.value;
      final previous = _decodeChain(record['chain'], id);
      if (previous != null) _requireCurrent(value, previous);
      record['chain'] = {
        'block_hash': value.block.hash,
        'block_number': value.block.number.toString(),
        'free_fen': value.freeFen.toString(),
        'reserved_fen': value.reservedFen.toString(),
      };
      return jsonEncode(record);
    });
    return value;
  }

  static void _requireCurrent(
    CitizenAccountBalance value,
    CitizenAccountBalance previous,
  ) {
    if (value.block.number < previous.block.number) {
      throw StateError('已验证余额早于现有快照');
    }
    if (value.block.number == previous.block.number &&
        value.block.hash != previous.block.hash) {
      throw StateError('同高度 finalized 余额证明冲突');
    }
  }

  Map<String, dynamic> _scopedRecord(String? raw) {
    final record = _decodeRecord(raw);
    final owner = record['scope'];
    if (owner != null && owner != _scope.value ||
        owner == null && raw != null && !_scope._legacyChina) {
      throw StateError('余额缓存属于其他网络或存储空间');
    }
    return record;
  }

  static Map<String, dynamic> _decodeRecord(String? raw) {
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      return {
        if (decoded.containsKey('scope')) 'scope': decoded['scope'],
        if (decoded['chain'] is Map) 'chain': decoded['chain'],
      };
    } on FormatException {
      return {};
    }
  }

  static CitizenAccountBalance? _decodeChain(Object? raw, String accountId) {
    const fields = {'block_hash', 'block_number', 'free_fen', 'reserved_fen'};
    if (raw is! Map ||
        raw.length != fields.length ||
        !raw.keys.every(fields.contains)) {
      return null;
    }
    try {
      final free = BigInt.parse(raw['free_fen'] as String);
      final reserved = BigInt.parse(raw['reserved_fen'] as String);
      final value = CitizenAccountBalance(
        accountId: accountId,
        block: CitizenBlockRef(
          hash: raw['block_hash'] as String,
          number: BigInt.parse(raw['block_number'] as String),
          finality: CitizenBlockFinality.finalized,
        ),
        freeFen: free,
        reservedFen: reserved,
        totalFen: free + reserved,
      );
      _validate(value, accountId);
      return value;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on StateError {
      return null;
    }
  }

  static void _validate(CitizenAccountBalance value, String accountId) {
    if (value.accountId != accountId ||
        value.block.finality != CitizenBlockFinality.finalized ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(value.block.hash) ||
        value.block.number < BigInt.zero ||
        value.freeFen < BigInt.zero ||
        value.reservedFen < BigInt.zero ||
        value.totalFen > _maxFen ||
        value.totalFen != value.freeFen + value.reservedFen) {
      throw StateError('账户余额证明或整数分数据不一致');
    }
  }

  static void _requireAccountId(String accountId) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写十六进制账户');
    }
  }
}

void _chainDiagnostic(String stage, String fields) {
  debugPrintSynchronously(
    'CITIZENSDK_CHAIN_DIAG at_us=${DateTime.now().microsecondsSinceEpoch} '
    'stage=$stage $fields',
  );
}

final class _ChainSync {
  _ChainSync(this._read, {required this.diagnostics});

  static const _maxRetries = 10;
  static const _connectionFailure = CitizenSdkException(
    code: CitizenSdkErrorCode.timeout,
    message: '连接失败',
    method: 'getSyncStatus',
  );

  final Future<CitizenChainSyncStatus> Function() _read;
  final bool diagnostics;
  final _listeners = <MultiStreamController<CitizenChainSyncStatus>>{};
  CitizenChainSyncStatus? _value;
  Future<void>? _pending;
  Timer? _timer;
  bool _closed = false;
  int _retries = 0;
  bool _exhausted = false;
  bool? _providerReady;

  void onChainReadiness(bool ready) {
    if (_providerReady == ready) return;
    _providerReady = ready;
    final pending = _pending;
    if (pending == null) {
      _refreshIfChanged(ready);
    } else {
      unawaited(pending.then((_) => _refreshIfChanged(ready)));
    }
  }

  void _refreshIfChanged(bool ready) {
    if (_providerReady == ready && (_value?.isUsable ?? false) != ready) {
      unawaited(_poll());
    }
  }

  Stream<CitizenChainSyncStatus> watch() =>
      Stream<CitizenChainSyncStatus>.multi((out) {
        if (_closed) {
          unawaited(out.close());
          return;
        }
        final first = _listeners.isEmpty;
        final value = _value;
        if (value != null) out.add(value);
        if (_exhausted) out.addError(_connectionFailure);
        _listeners.add(out);
        out.onCancel = () {
          _listeners.remove(out);
          if (_listeners.isEmpty) _timer?.cancel();
        };
        if (first) unawaited(_poll());
      });

  Future<void> refresh() {
    _exhausted = false;
    _retries = 0;
    return _poll();
  }

  Future<void> _poll() {
    if (_closed || _exhausted || _listeners.isEmpty) return Future.value();
    return _pending ??= _sample();
  }

  Future<void> _sample() async {
    _timer?.cancel();
    try {
      final value = await Future<CitizenChainSyncStatus>.sync(_read);
      _publish(value);
      if (value.isUsable) _retries = 0;
    } on Object {
      final previous = _value;
      if (previous != null && previous.isUsable) {
        _publish(
          CitizenChainSyncStatus(
            peerCount: previous.peerCount,
            isSyncing: previous.isSyncing,
            isUsable: false,
            best: previous.best,
            finalized: previous.finalized,
          ),
        );
      }
    } finally {
      _pending = null;
      _schedule();
    }
  }

  void _publish(CitizenChainSyncStatus value) {
    _value = value;
    for (final out in _listeners.toList()) {
      out.add(value);
    }
  }

  void _schedule() {
    if (_closed || _listeners.isEmpty) return;
    final usable = _value?.isUsable == true;
    if (!usable && _retries == _maxRetries) {
      _exhausted = true;
      for (final out in _listeners.toList()) {
        out.addError(_connectionFailure);
      }
      return;
    }
    final delay = Duration(seconds: 1 << _retries);
    if (!usable) _retries++;
    if (diagnostics) {
      final due = DateTime.now().add(delay).microsecondsSinceEpoch;
      _chainDiagnostic(
        'dart_poll_scheduled',
        'retry=$_retries delay_s=${delay.inSeconds} due_us=$due',
      );
    }
    _timer = Timer(delay, () => unawaited(_poll()));
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    for (final out in _listeners.toList()) {
      unawaited(out.close());
    }
    _listeners.clear();
  }
}

/// 交易池拒绝保留固定类型，页面可按原因显示，不能伪装成扫码失败。
final class CitizenTransactionReceiptPending implements Exception {
  const CitizenTransactionReceiptPending(this.executionId);
  final String executionId;
  @override
  String toString() => '交易已提交，最终回执待核验；请勿重复提交';
}

final class CitizenTransactionRejected implements Exception {
  CitizenTransactionRejected(this.code);
  final String code;
  @override
  String toString() => switch (code) {
    'sender_balance_zero' => '新钱包链上自由余额为零，不满足发送账户准入条件（sender_balance_zero）',
    'invalid_payment' => '交易付款校验失败（invalid_payment）',
    'invalid_stale' => '交易 nonce 已失效（invalid_stale）',
    'invalid_future' => '交易 nonce 超前（invalid_future）',
    'invalid_bad_proof' => '交易证明校验失败（invalid_bad_proof）',
    _ => '交易被拒绝（$code）',
  };
}

Future<CitizenTransactionExecutionCompleted?> completeCitizenTransaction(
  CitizenTransactionExecution started, {
  required Future<String?> Function(CitizenTransactionExternalSigningPending)
  requestResponse,
  required Future<CitizenTransactionExecutionCompleted> Function(String, String)
  consumeResponse,
  required Future<void> Function(String) cancelExecution,
}) async {
  if (started is CitizenTransactionExecutionCompleted) return started;
  final pending = started as CitizenTransactionExternalSigningPending;
  Future<void> release() async {
    try {
      await cancelExecution(pending.executionId);
    } on CitizenSdkException catch (error) {
      // 已消费或 SDK 关闭时，原会话已经释放。 / When it has been consumed or the SDK is closed, the original session has been released.
      if (error.code != CitizenSdkErrorCode.invalidHandle &&
          error.code != CitizenSdkErrorCode.invalidState) {
        rethrow;
      }
    }
  }

  try {
    final response = await requestResponse(pending);
    if (response != null) {
      return await consumeResponse(pending.executionId, response);
    }
  } catch (error, stack) {
    try {
      await release();
    } catch (_) {
      // 回收失败不能覆盖扫码或消费的原始错误。 / Recovery failure cannot overwrite the original error of scanning or consumption.
    }
    Error.throwWithStackTrace(error, stack);
  }
  await release();
  return null;
}

typedef CitizenHistoryReader =
    Future<CitizenTransactionHistoryPage> Function({
      String? beforeExecutionId,
      int limit,
    });

Future<CitizenTransactionHistoryRecord?> findCitizenTransactionRecord({
  required String executionId,
  required String account,
  required String callHash,
  required CitizenHistoryReader read,
}) async {
  final cursors = <String>{};
  String? cursor;
  do {
    final page = await read(beforeExecutionId: cursor, limit: 100);
    for (final record in page.records) {
      if (record.executionId != executionId) continue;
      if (record.sourceAccountId != account ||
          record.callDataHash != callHash) {
        throw _failure(9, '本次准备与历史记录的账户或调用摘要不一致');
      }
      return record;
    }
    cursor = page.nextBeforeExecutionId;
    if (cursor != null && !cursors.add(cursor)) {
      throw _failure(9, '交易历史分页游标重复');
    }
  } while (cursor != null);
  return null;
}

/// 观察其他 RuntimeCall 调用者的通用已准备交易。
Stream<CitizenTransactionHistoryRecord> watchCitizenPreparedTransaction({
  required CitizenPreparedTransaction prepared,
  required Stream<CitizenSdkEvent> events,
  required CitizenHistoryReader getHistory,
}) {
  StreamSubscription<CitizenSdkEvent>? subscription;
  late final StreamController<CitizenTransactionHistoryRecord> output;
  var reading = false;
  var requested = false;
  CitizenTransactionHistoryRecord? previous;
  Future<void> read() async {
    if (output.isClosed) return;
    requested = true;
    if (reading) return;
    reading = true;
    try {
      while (requested && !output.isClosed && output.hasListener) {
        requested = false;
        final record = await findCitizenTransactionRecord(
          executionId: prepared.preparationId,
          account: citizenAccountIdFromBytes(prepared.sourceAccountId),
          callHash: _payloadHex(prepared.callDataHash),
          read: getHistory,
        );
        if (output.isClosed || !output.hasListener) return;
        if (record == null ||
            (record.status == previous?.status &&
                record.block?.hash == previous?.block?.hash &&
                record.updatedAtMillis == previous?.updatedAtMillis)) {
          continue;
        }
        previous = record;
        output.add(record);
        switch (record.status) {
          case CitizenTransactionHistoryStatus.poolRejected:
          case CitizenTransactionHistoryStatus.finalizedSuccess:
          case CitizenTransactionHistoryStatus.finalizedFailed:
            unawaited(output.close());
            return;
          case CitizenTransactionHistoryStatus.pending:
          case CitizenTransactionHistoryStatus.inBlock:
            break;
        }
      }
    } catch (error, stack) {
      if (!output.isClosed && output.hasListener) output.addError(error, stack);
    } finally {
      reading = false;
    }
  }

  output = StreamController<CitizenTransactionHistoryRecord>(
    onListen: () {
      subscription = events.listen(
        (event) {
          if (event is CitizenSdkHistoryChanged) unawaited(read());
        },
        onError: output.addError,
        onDone: () => unawaited(output.close()),
      );
      unawaited(read());
    },
    onCancel: () {
      return subscription?.cancel();
    },
  );
  return output.stream;
}

Stream<CitizenTransactionHistoryRecord> watchCitizenTransferRecord({
  required Stream<CitizenSdkEvent> events,
  required Future<CitizenTransactionHistoryRecord?> Function() readRecord,
}) {
  late final StreamController<CitizenTransactionHistoryRecord> output;
  StreamSubscription<CitizenSdkEvent>? subscription;
  var reading = false;
  var requested = false;
  CitizenTransactionHistoryRecord? previous;

  Future<void> read() async {
    requested = true;
    if (reading) return;
    reading = true;
    try {
      while (requested && output.hasListener && !output.isClosed) {
        requested = false;
        final record = await readRecord();
        if (record == null || output.isClosed || !output.hasListener) continue;
        if (previous?.status == record.status &&
            previous?.updatedAtMillis == record.updatedAtMillis) {
          continue;
        }
        previous = record;
        output.add(record);
      }
    } on Object catch (error, stack) {
      if (!output.isClosed && output.hasListener) output.addError(error, stack);
    } finally {
      reading = false;
    }
  }

  output = StreamController<CitizenTransactionHistoryRecord>(
    onListen: () {
      subscription = events.listen(
        (event) {
          if (event is CitizenSdkHistoryChanged) unawaited(read());
        },
        onError: output.addError,
        onDone: () => unawaited(output.close()),
      );
    },
    onCancel: () => subscription?.cancel(),
  );
  return output.stream;
}

final _evmAddress = RegExp(r'^0x[0-9a-f]{40}$');
final _evmWord = RegExp(r'^0x[0-9a-f]{64}$');
final _evmQuantity = RegExp(r'^0x(?:0|[1-9a-f][0-9a-f]*)$');
final _evmAddressTopic = RegExp(r'^0x0{24}[0-9a-f]{40}$');
final _maxEvmQuantity = BigInt.from(9007199254740991);

/// 编码 ERC-20 transfer 的选择器与两个 ABI 字，随后原样附加调用方字节。 / Encode the selector of ERC-20 transfer and two ABI words, and then add the caller byte as it is.
String encodeErc20Transfer(
  String recipient,
  BigInt amount, {
  Uint8List? suffix,
}) {
  final address = recipient.trim().toLowerCase();
  if (!_evmAddress.hasMatch(address)) {
    throw ArgumentError('收款地址不是合法 EVM 地址');
  }
  if (amount.isNegative || amount.bitLength > 256) {
    throw ArgumentError('金额超出 uint256 范围');
  }
  final toWord = address.substring(2).padLeft(64, '0');
  final amountWord = amount.toRadixString(16).padLeft(64, '0');
  final extra = suffix
      ?.map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '0xa9059cbb$toWord$amountWord${extra ?? ''}';
}

/// ERC-20 回执的已核验链上事实，时间均为 Unix 毫秒。 / The verified chain facts of the ERC-20 receipt, the time is all Unix milliseconds.
typedef Erc20TransferReceipt = ({
  String sender,
  String blockHash,
  int blockNumber,
  int blockAt,
  int logIndex,
  int checkedAt,
});

/// 单轮核验同一 EVM 网络的交易、最终区块和唯一匹配的 Transfer 日志。 / Single-round verification of transactions, final blocks and unique matching Transfer logs of the same EVM network.
/// 调用方交付 RPC、可选尾部字节和时间下限。成功一轮共六次请求。 / The caller delivers RPC, optional tail byte and time limit. A total of six requests were successful in one round.
Future<Erc20TransferReceipt> verifyErc20Transfer(
  Future<Object?> Function(String, List<Object?>) rpc, {
  required int chainId,
  required String txid,
  required String token,
  required String recipient,
  required BigInt amount,
  String? sender,
  Uint8List? suffix,
  int? minBlockAt,
  int? now,
}) async {
  bool validSender(String value) =>
      _evmAddress.hasMatch(value) && value != '0x${'0' * 40}';

  if (!_evmWord.hasMatch(txid) ||
      !_evmAddress.hasMatch(token) ||
      !_evmAddress.hasMatch(recipient) ||
      sender != null && !validSender(sender)) {
    throw const FormatException('EVM 交易定位无效');
  }
  final input = encodeErc20Transfer(recipient, amount, suffix: suffix);

  int quantity(Object? value) {
    if (value is! String || !_evmQuantity.hasMatch(value)) {
      throw const FormatException('EVM 数量无效');
    }
    final number = BigInt.parse(value.substring(2), radix: 16);
    if (number > _maxEvmQuantity) {
      throw const FormatException('EVM 数量溢出');
    }
    return number.toInt();
  }

  Map<String, Object?> object(Object? value) {
    if (value is! Map<String, Object?>) {
      throw const FormatException('EVM 节点未提供完整回执');
    }
    return value;
  }

  String hash(Object? value) {
    if (value is! String || !_evmWord.hasMatch(value)) {
      throw const FormatException('EVM 哈希无效');
    }
    return value;
  }

  if (quantity(await rpc('eth_chainId', [])) != chainId) {
    throw const FormatException('EVM 网络不一致');
  }
  final receipt = object(await rpc('eth_getTransactionReceipt', [txid]));
  if (hash(receipt['transactionHash']) != txid ||
      quantity(receipt['status']) != 1) {
    throw const FormatException('EVM 交易尚未执行成功');
  }
  final transaction = object(await rpc('eth_getTransactionByHash', [txid]));
  final actualSender = transaction['from'];
  if (hash(transaction['hash']) != txid ||
      actualSender is! String ||
      !validSender(actualSender) ||
      sender != null && actualSender != sender ||
      transaction['to'] != token ||
      quantity(transaction['value']) != 0 ||
      transaction['input'] != input ||
      transaction['blockHash'] != receipt['blockHash'] ||
      transaction['blockNumber'] != receipt['blockNumber'] ||
      transaction['transactionIndex'] != receipt['transactionIndex']) {
    throw const FormatException('ERC-20 交易内容或区块定位不一致');
  }
  final number = quantity(receipt['blockNumber']),
      blockHash = hash(receipt['blockHash']),
      index = quantity(receipt['transactionIndex']);
  final tag = '0x${number.toRadixString(16)}';
  final block = object(await rpc('eth_getBlockByNumber', [tag, false]));
  final transactions = block['transactions'];
  if (hash(block['hash']) != blockHash ||
      quantity(block['number']) != number ||
      transactions is! List<Object?> ||
      transactions.length > 10000 ||
      index >= transactions.length ||
      transactions[index] != txid ||
      transactions.where((value) => value == txid).length != 1) {
    throw const FormatException('EVM 交易区块归属不一致');
  }
  final head = object(await rpc('eth_getBlockByNumber', ['finalized', false]));
  hash(head['hash']);
  if (quantity(head['number']) < number) {
    throw const FormatException('EVM 交易尚未最终确认');
  }
  final checked = now ?? DateTime.now().millisecondsSinceEpoch;
  final at = quantity(block['timestamp']) * 1000;
  if ((minBlockAt != null && at < minBlockAt) || at > checked) {
    throw const FormatException('EVM 区块时间超出核验范围');
  }
  final logs = receipt['logs'];
  if (logs is! List<Object?> || logs.length > 1024) {
    throw const FormatException('EVM 回执日志不完整');
  }
  const transfer =
      '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';

  String address(Object? topic) {
    if (topic is! String || !_evmAddressTopic.hasMatch(topic)) {
      throw const FormatException('EVM 日志地址无效');
    }
    return '0x${topic.substring(26)}';
  }

  int? logIndex;
  for (final raw in logs) {
    final log = object(raw);
    if (log['address'] != token) continue;
    final topics = log['topics'];
    if (topics is! List<Object?> ||
        topics.isEmpty ||
        topics.first != transfer) {
      continue;
    }
    if (topics.length != 3 || log['removed'] != false) {
      throw const FormatException('ERC-20 日志不可信');
    }
    if (address(topics[1]) != actualSender || address(topics[2]) != recipient) {
      continue;
    }
    final data = log['data'];
    if (data is! String ||
        !_evmWord.hasMatch(data) ||
        BigInt.parse(data.substring(2), radix: 16) != amount) {
      throw const FormatException('ERC-20 日志金额不一致');
    }
    if (log['transactionHash'] != txid ||
        log['blockHash'] != blockHash ||
        quantity(log['blockNumber']) != number ||
        quantity(log['transactionIndex']) != index ||
        logIndex != null) {
      throw const FormatException('ERC-20 日志不唯一或定位不一致');
    }
    logIndex = quantity(log['logIndex']);
  }
  if (logIndex == null) throw const FormatException('缺少匹配的 ERC-20 日志');
  final again = object(await rpc('eth_getBlockByNumber', [tag, false]));
  if (hash(again['hash']) != blockHash || quantity(again['number']) != number) {
    throw const FormatException('EVM 区块发生变化');
  }
  return (
    sender: actualSender,
    blockHash: blockHash,
    blockNumber: number,
    blockAt: at,
    logIndex: logIndex,
    checkedAt: checked,
  );
}

CitizenBlockRef _readBlock(Object? raw) {
  final v = _map(raw);
  return CitizenBlockRef(
    hash: _hexText(v['hash']),
    number: _big(v['number']),
    finality: _choice(CitizenBlockFinality.values, v['finality']),
  );
}

CitizenChainSyncStatus _readSync(Object? raw, {int? diagnosticRequestId}) {
  final v = _map(raw);
  return CitizenChainSyncStatus(
    peerCount: _big(v['peerCount']),
    isSyncing: v['isSyncing'] as bool,
    isUsable: v['isUsable'] as bool,
    best: _readBlock(v['best']),
    finalized: _readBlock(v['finalized']),
    diagnosticRequestId: diagnosticRequestId,
  );
}

CitizenCapabilitySnapshot _readCapabilities(Object? raw) {
  final v = _map(raw);
  return CitizenCapabilitySnapshot(
    revision: _big(v['revision']),
    statuses: (v['statuses'] as List).map((raw) {
      final s = _map(raw);
      return CitizenCapabilityStatus(
        name: _choice(CitizenCapabilityName.values, s['name']),
        supported: s['supported'] as bool,
        available: s['available'] as bool,
        enabled: s['enabled'] as bool,
        ready: s['ready'] as bool,
        reason: _choice(CitizenCapabilityReason.values, s['reason']),
      );
    }).toList(),
  );
}

CitizenAccountBalance _readBalance(Object? raw) {
  final v = _map(raw);
  return CitizenAccountBalance(
    accountId: _hexText(v['accountId']),
    block: _readBlock(v['block']),
    freeFen: _big(v['freeFen']),
    reservedFen: _big(v['reservedFen']),
    totalFen: _big(v['totalFen']),
  );
}

CitizenAccount _readAccount(Object? raw) {
  final v = _map(raw);
  return CitizenAccount(
    index: _integer(v['index']),
    accountId: _hexText(v['accountId']),
    cc58Address: v['cc58Address'] as String,
    name: v['name'] as String? ?? '',
    createdAtMillis: _big(v['createdAtMillis']),
    isActive: v['active'] as bool,
  );
}

CitizenWalletProfile _readProfile(Object? raw) {
  final v = _map(raw);
  return CitizenWalletProfile(
    walletIndex: _integer(v['walletIndex']),
    walletName: v['walletName'] as String,
    masterAccountId: _hexText(v['masterAccountId']),
    origin: _choice(CitizenWalletOrigin.values, v['origin']),
    createdAtMillis: _big(v['createdAtMillis']),
    activeAccountId: _hexText(v['activeAccountId']),
    accounts: (v['accounts'] as List).map(_readAccount).toList(),
  );
}

CitizenWalletStateAccount _readStateAccount(Object? raw) {
  final v = _map(raw);
  return CitizenWalletStateAccount(
    signMode: _choice(CitizenWalletSignMode.values, v['signMode']),
    walletIndex: _integer(v['walletIndex']),
    accountIndex: v['accountIndex'] == null
        ? null
        : _integer(v['accountIndex']),
    accountId: _hexText(v['accountId']),
    cc58Address: v['cc58Address'] as String,
    name: v['name'] as String,
    createdAtMillis: _big(v['createdAtMillis']),
    isDefault: v['isDefault'] as bool,
  );
}

CitizenWalletState _readWallet(Object? raw, {bool diagnose = false}) {
  var field = 'result';
  Object? read(Map<String, Object?> values, String key, [String prefix = '']) {
    field = '$prefix$key';
    return values[key];
  }

  try {
    final v = _map(raw);
    final result = CitizenWalletState(
      revision: _big(read(v, 'revision')),
      activeWalletIndex: read(v, 'activeWalletIndex') == null
          ? null
          : _integer(read(v, 'activeWalletIndex')),
      hotProfile: read(v, 'hotProfile') == null
          ? null
          : _readProfile(read(v, 'hotProfile')),
      accounts: (read(v, 'accounts') as List).map(_readStateAccount).toList(),
      initializationState: CitizenWalletInitializationState
          .values[_integer(read(v, 'initializationState'))],
      cleanupPending: read(v, 'cleanupPending') as bool,
      diagnostics: (read(v, 'diagnostics') as List).map((raw) {
        final d = _map(raw),
            cleanup = read(d, 'cleanupTargets', 'diagnostics.') == null
                ? null
                : _map(read(d, 'cleanupTargets', 'diagnostics.'));
        return CitizenWalletDiagnostic(
          walletIndex: _integer(read(d, 'walletIndex', 'diagnostics.')),
          walletName: read(d, 'walletName', 'diagnostics.') as String,
          accountId: _hexText(read(d, 'accountId', 'diagnostics.')),
          cc58Address: read(d, 'cc58Address', 'diagnostics.') as String?,
          diagnosticReason:
              CitizenWalletDiagnosticReason.values[_integer(
                    read(d, 'diagnosticReason', 'diagnostics.'),
                  ) -
                  1],
          signMode: read(d, 'signMode', 'diagnostics.') == null
              ? null
              : _choice(
                  CitizenWalletSignMode.values,
                  read(d, 'signMode', 'diagnostics.'),
                ),
          cleanupTargets: cleanup == null
              ? null
              : CitizenWalletCleanupTargets(
                  accountIds:
                      (read(
                                cleanup,
                                'accountIds',
                                'diagnostics.cleanupTargets.',
                              )
                              as List)
                          .map(_hexText)
                          .toList(),
                  deleteWalletWideKey:
                      read(
                            cleanup,
                            'deleteWalletWideKey',
                            'diagnostics.cleanupTargets.',
                          )
                          as bool,
                ),
        );
      }).toList(),
      removedAccountIds: (read(v, 'removedAccountIds') as List)
          .map(_hexText)
          .toList(),
    );
    if (diagnose) {
      debugPrintSynchronously('[CitizenWalletRead] step=dart_decode result=ok');
    }
    return result;
  } catch (error) {
    if (diagnose) {
      final reason = switch (error) {
        TypeError() => 'unexpected_type',
        FormatException() => 'invalid_encoding',
        RangeError() => 'out_of_range',
        StateError() => 'unexpected_state',
        _ => 'unclassified',
      };
      debugPrintSynchronously(
        '[CitizenWalletRead] step=dart_decode result=error field=$field reason=$reason',
      );
    }
    rethrow;
  }
}

CitizenWalletInputValidation _readValidation(Object? raw) {
  final v = _map(raw);
  return CitizenWalletInputValidation(
    reason: _choice(CitizenWalletInputReason.values, v['reason']),
    position: v['position'] == null ? null : _integer(v['position']),
  );
}

CitizenSigningOutcome _readSigning(Object? raw) {
  final v = _map(raw);
  final account = v['accountId'], hash = v['payloadHash'];
  if (account is! Uint8List ||
      account.length != 32 ||
      hash is! Uint8List ||
      hash.length != 32) {
    throw const FormatException('签名结果账户或摘要无效');
  }
  final signature = v['signature'];
  if (v.containsKey('signature')) {
    if (v.length != 3 ||
        signature is! Uint8List ||
        (signature.length != 64 && signature.length != 5261)) {
      throw const FormatException('已完成签名结果无效');
    }
    return CitizenSigningCompleted(
      accountId: _payloadHex(account),
      payloadHash: _payloadHex(hash),
      signature: signature,
    );
  }
  final expiry = v['expiresAt'],
      session = v['sessionId'],
      request = v['transportRequest'];
  if (v.length != 6 ||
      v['transport'] != CitizenExternalSignerTransport.qrV1.name ||
      expiry is! String ||
      !RegExp(r'^[0-9]+$').hasMatch(expiry) ||
      session is! String ||
      session.isEmpty ||
      request is! String ||
      request.isEmpty) {
    throw const FormatException('待处理冷签结果无效');
  }
  return CitizenExternalSigningPending(
    accountId: _payloadHex(account),
    payloadHash: _payloadHex(hash),
    transport: CitizenExternalSignerTransport.qrV1,
    expiresAt: BigInt.parse(expiry),
    sessionId: session,
    transportRequest: request,
  );
}

CitizenPreparedTransaction _readPrepared(Object? raw) {
  final v = _map(raw);
  return CitizenPreparedTransaction(
    preparationId: v['preparationId'] as String,
    sourceAccountId: _bytes(v['sourceAccountId']),
    callDataHash: _bytes(v['callDataHash']),
    bestBlock: _readBlock(v['bestBlock']),
    runtimeSpecNumber: _integer(v['runtimeSpecNumber']),
    transactionFormatNumber: _integer(v['transactionFormatNumber']),
    nonce: _big(v['nonce']),
  );
}

CitizenExecution? _readExecution(Object? raw) {
  if (raw == null) return null;
  final v = _map(raw);
  if (v['block'] == null || v['extrinsicIndex'] == null) return null;
  return CitizenExecution(
    status: _choice(CitizenExecutionStatus.values, v['status']),
    block: _readBlock(v['block']),
    extrinsicIndex: _integer(v['extrinsicIndex']),
    dispatchVariant: v['reasonOrDispatchVariant'] == null
        ? null
        : _integer(v['reasonOrDispatchVariant']),
    palletIndex: v['palletIndex'] == null ? null : _integer(v['palletIndex']),
    errorIndex: v['errorIndex'] == null ? null : _integer(v['errorIndex']),
  );
}

CitizenTransactionExecution _readTransaction(Object? raw) {
  var v = _map(raw);
  if (v['value'] is Map) v = _map(v['value']);
  final id = v['executionId'] as String,
      source = _bytes(v['sourceAccountId']),
      hash = _bytes(v['callDataHash']);
  if (v['qrRequest'] != null) {
    return CitizenTransactionExternalSigningPending(
      executionId: id,
      sourceAccountId: source,
      callDataHash: hash,
      qrRequest: v['qrRequest'] as String,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(
        _big(v['expiresAt']).toInt() * 1000,
      ),
    );
  }
  return CitizenTransactionExecutionCompleted(
    executionId: id,
    sourceAccountId: source,
    callDataHash: hash,
    transactionHash: _bytes(v['transactionHash']),
    resolution: _choice(CitizenTransactionResolution.values, v['resolution']),
    execution: _readExecution(v['execution']),
    poolRejectionReason: v['poolRejectionReason'] as String?,
    replacementHash: v['replacementHash'] == null
        ? null
        : _bytes(v['replacementHash']),
  );
}

CitizenTransactionHistoryRecord _readHistoryRecord(Object? raw) {
  final v = _map(raw);
  return CitizenTransactionHistoryRecord(
    executionId: v['executionId'] as String,
    sourceAccountId: _hexText(v['sourceAccountId']),
    callDataHash: _hexText(v['callDataHash']),
    transactionHash: _hexText(v['transactionHash']),
    status: _choice(CitizenTransactionHistoryStatus.values, v['status']),
    block: v['block'] == null ? null : _readBlock(v['block']),
    execution: _readExecution(v['execution']),
    replacementHash: v['replacementHash'] == null
        ? null
        : _hexText(v['replacementHash']),
    createdAtMillis: _big(v['createdAtMillis']),
    updatedAtMillis: _big(v['updatedAtMillis']),
    poolRejectionReason: v['poolRejectionReason'] as String?,
  );
}

CitizenTransactionHistoryPage _readHistory(Object? raw) {
  final v = _map(raw);
  return CitizenTransactionHistoryPage(
    revision: _big(v['revision']),
    records: (v['records'] as List).map(_readHistoryRecord).toList(),
    nextBeforeExecutionId: v['nextBeforeExecutionId'] as String?,
  );
}

CitizenQrDocument _readQr(Object? raw) {
  var v = _map(raw);
  if (v['document'] is Map) v = _map(v['document']);
  if (v['content'] is Map) v = {...v, ..._map(v['content'])};
  final kind = _integer(v['kind']);
  return CitizenQrDocument(
    kind: CitizenQrKind.values.singleWhere((k) => k.value == kind),
    canonicalText: v['canonicalText'] as String,
    requestId: v['requestId'] as String?,
    expiresAt: v['expiresAt'] == null ? null : _integer(v['expiresAt']),
    action: v['action'] == null ? null : _integer(v['action']),
    signerAccountId: v['signerAccountId'] as String?,
    reviewPayload: v['reviewPayload'] == null
        ? null
        : _bytes(v['reviewPayload']),
    signature: v['signature'] == null ? null : _bytes(v['signature']),
    accountId: v['accountId'] as String?,
    signRequest: v['signRequest'] as String?,
    algorithmHint: v['algorithmHint'] == null
        ? null
        : _integer(v['algorithmHint']),
    cidNumber: v['cidNumber'] as String?,
    chainId: v['chainId'] as String?,
    genesisHash: v['genesisHash'] as String?,
    amount: v['amount'] as String?,
    symbol: v['symbol'] as String?,
    memo: v['memo'] as String?,
    offbankCidNumber: v['offbankCidNumber'] as String?,
    recipientKind: v['recipientKind'] as String?,
    currentAccountId: v['currentAccountId'] as String?,
    currentAccountSignature: v['currentAccountSignature'] == null
        ? null
        : _bytes(v['currentAccountSignature']),
  );
}

CitizenQrScanResult _readScan(Object? raw) {
  final v = _map(raw);
  return CitizenQrScanResult(
    purpose: _choice(CitizenQrScanPurpose.values, v['purpose']),
    document: _readQr(v['document']),
  );
}

CitizenQrSigned _readSigned(Object? raw) {
  final d = _readQr(raw);
  return CitizenQrSigned(
    canonicalText: d.canonicalText,
    requestId: d.requestId!,
    signerAccountId: d.signerAccountId!,
    signature: d.signature!,
    signRequest: d.signRequest!,
  );
}

CitizenQrPreview _readPreview(Object? raw) {
  final v = _map(raw);
  return CitizenQrPreview(
    width: _integer(v['width']),
    height: _integer(v['height']),
    rotationDegrees: _integer(v['rotationDegrees']),
  );
}

extension CitizenQr on CitizenSdk {
  Future<CitizenQrDocument> parseQr(String text) async =>
      _readQr(await _call('parseQr', {'text': text}));
  Future<CitizenQrScanResult> parseForPurpose(
    String text,
    CitizenQrScanPurpose purpose,
  ) async => _readScan(
    await _call('parseForPurpose', {'text': text, 'purpose': purpose.value}),
  );
  Future<CitizenQrDocument> encodeDocument(CitizenQrContent content) async =>
      _readQr(await _call('encodeDocument', {'input': content.inputJson}));
  Future<CitizenQrTransport> qrEncoder(String text) async =>
      CitizenQrTransport._(
        this,
        _map(await _call('qrEncoder', {'text': text})),
      );
  Future<CitizenQrTransport> qrDecoder() async =>
      CitizenQrTransport._(this, _map(await _call('qrDecoder')));
  Future<CitizenQrImage> encodeQr(String text, {int scale = 4}) async {
    final v = _map(await _call('encodeQr', {'text': text, 'scale': scale}));
    return CitizenQrImage(
      width: _integer(v['width']),
      height: _integer(v['height']),
      luminance: _bytes(v['luminance']),
    );
  }

  Future<List<CitizenQrScanResult>> decodeImage(
    Uint8List bytes,
    CitizenQrScanPurpose purpose,
  ) async =>
      (await _call('decodeImage', {'bytes': bytes, 'purpose': purpose.value})
              as List)
          .map(_readScan)
          .toList();
  Future<void> resetQrScan() async {
    await _call('resetQrScan');
  }

  Future<CitizenQrAuthorization> prepareAccountAuthorization({
    required int action,
    required Uint8List payload,
    required String accountId,
  }) async {
    final v = _map(
      await _call('prepareAccountAuthorization', {
        'action': action,
        'payload': payload,
        'accountId': accountId,
      }),
    );
    return CitizenQrAuthorization(
      reason: _choice(CitizenQrAuthorizationReason.values, v['reason']),
      genesisHash: v['genesisHash'] as String?,
      cidNumber: v['cidNumber'] as String?,
      currentAccountId: v['currentAccountId'] as String?,
      slot: v['slot'] as int?,
      walletAccounts: (v['walletAccounts'] as List<dynamic>?)?.cast<String?>().toList(growable: false),
      newAccountId: v['newAccountId'] as String?,
      expiresAt: v['expiresAt'] == null ? null : _big(v['expiresAt']),
      materializedPayload: v['materializedPayload'] == null
          ? null
          : _bytes(v['materializedPayload']),
    );
  }

  Future<CitizenQrDocument> createQrSignRequest({
    required int action,
    required Uint8List signerAccountId,
    required Uint8List reviewPayload,
    int ttlSeconds = protocol.maxQrRequestLifetimeSeconds,
  }) async => _readQr(
    await _call('createQrSignRequest', {
      'action': action,
      'accountId': signerAccountId,
      'payload': reviewPayload,
      'ttlSeconds': ttlSeconds,
    }),
  );
  Future<void> validateSignResponse({
    required String sessionId,
    required String response,
  }) async {
    await _call('validateQrSignResponse', {
      'signingSession': sessionId,
      'response': response,
    });
  }

  Future<Uint8List> consumeSignResponse(String response) async =>
      _bytes(await _call('consumeQrSignResponse', {'response': response}));
  Future<bool> cancelSignRequest(String requestId) async =>
      await _call('cancelQrSignRequest', {'requestId': requestId}) as bool;
  CitizenSdkOperation<CitizenQrReview> reviewQrRequest(String text) =>
      _operation('reviewQrRequest', {'text': text}, (raw) {
        final v = _map(raw);
        return CitizenQrReview._(
          this,
          v['resource'] as String,
          _readQr(v['document']),
          v['palletName'] as String,
          v['callName'] as String,
          v['callArguments'] as String,
        );
      });
  CitizenSdkOperation<CitizenQrSigned> signQrRequest(CitizenQrReview review) =>
      _operation('signQrRequest', {'resource': review._id}, _readSigned);
  Future<CitizenQrCapture> openQrCapture(CitizenQrScanPurpose purpose) async {
    final v = _map(await _call('openCapture', {'purpose': purpose.value}));
    final capture = CitizenQrCapture._(
      this,
      v['resource'] as String,
      purpose,
      _integer(v['textureId']),
      v['preview'] == null
          ? const CitizenQrPreview(width: 1, height: 1, rotationDegrees: 0)
          : _readPreview(v['preview']),
    );
    _captures[capture._id] = capture;
    final early = _resourceEvents.remove(capture._id) ?? [];
    if (early.any((e) => e['closed'] == true)) {
      await capture._finish();
      throw _failure(22, '扫码资源已关闭');
    }
    Timer.run(() {
      for (final event in early) {
        if (!capture._closed) capture._accept(event);
      }
    });
    return capture;
  }

  Future<CitizenSdkPrivateKey> openPrivateKey(String accountId) async {
    final v = _map(await _call('openPrivateKey', {'accountId': accountId}));
    final key = CitizenSdkPrivateKey._(this, v['resource'] as String);
    _privateKeys[key._id] = key;
    if ((_resourceEvents.remove(key._id) ?? []).any(
      (e) => e['type'] == 'privateKeyClosed',
    )) {
      key._acceptClosed();
      throw _failure(22, '私钥资源已关闭');
    }
    return key;
  }
}

class CitizenQrImage {
  CitizenQrImage({
    required this.width,
    required this.height,
    required Uint8List luminance,
  }) : luminance = Uint8List.fromList(luminance).asUnmodifiableView();
  final int width, height;
  final Uint8List luminance;
}

class CitizenQrTransport {
  CitizenQrTransport._(this._sdk, Map<String, Object?> value)
    : _id = value['resource'] as String,
      profile = CitizenQrProfile._(_map(value['profile']));
  final CitizenSdk _sdk;
  final String _id;
  final CitizenQrProfile profile;
  bool _closed = false;
  Future<CitizenQrFrame> next([String raw = '']) async {
    if (_closed) throw _failure(3, '二维码会话已关闭');
    final v = _map(
      await _sdk._call('transportNext', {'resource': _id, 'text': raw}),
    );
    return CitizenQrFrame(
      v['text'] as String,
      _integer(v['progress']),
      v['animated'] as bool,
      v['complete'] as bool,
    );
  }

  Future<void> close() async {
    if (_closed) return;
    await _sdk._call('closeResource', {'resource': _id});
    _closed = true;
  }
}

class CitizenQrReview {
  CitizenQrReview._(
    this._sdk,
    this._id,
    this.document,
    this.palletName,
    this.callName,
    this.callArguments,
  );
  final CitizenSdk _sdk;
  final String _id;
  final CitizenQrDocument document;
  final String palletName, callName, callArguments;
  bool _released = false;
  String get requestId => document.requestId!;
  String get signerAccountId => document.signerAccountId!;
  int get expiresAt => document.expiresAt!;
  Future<void> release() async {
    if (_released) return;
    await _sdk._call('closeResource', {'resource': _id});
    _released = true;
  }
}

class CitizenSdkPreparedWallet {
  CitizenSdkPreparedWallet._(this._sdk, this._id);
  final CitizenSdk _sdk;
  final String _id;
  bool _released = false, _submitted = false;
  CitizenSdkRecoveryPhrase? _phrase;
  Future<CitizenSdkRecoveryPhrase> recoveryPhrase() async {
    if (_released || _submitted) throw _failure(3, '准备资源已提交或关闭');
    final current = _phrase;
    if (current != null) return current;
    final v = _map(await _sdk._call('recoveryPhrase', {'resource': _id}));
    return _phrase = CitizenSdkRecoveryPhrase._(
      _sdk,
      v['resource'] as String,
      _bytes(v['bytes']),
    );
  }

  CitizenSdkOperation<CitizenWalletProfile> commit() {
    if (_released || _submitted) throw _failure(3, '准备资源已提交或关闭');
    _submitted = true;
    final op = _sdk._operation(
      'commitWallet',
      {'resource': _id},
      _readProfile,
      onAdmissionError: () => _submitted = false,
    );
    final result = op.result.then(
      (profile) async {
        await _phrase?._bind(profile);
        return profile;
      },
      onError: (Object error, StackTrace stack) async {
        await _phrase?.release();
        Error.throwWithStackTrace(error, stack);
      },
    );
    return CitizenSdkOperation(
      operationId: op.operationId,
      result: result,
      cancel: op.cancel,
    );
  }

  Future<void> release() async {
    if (_released) return;
    await _phrase?.release();
    await _sdk._call('closeResource', {'resource': _id});
    _released = true;
  }
}

class CitizenSdkRecoveryPhrase {
  CitizenSdkRecoveryPhrase._(this._sdk, this._id, this._bytes) {
    _sdk._remember(release);
  }
  final CitizenSdk _sdk;
  final String _id;
  final Uint8List _bytes;
  final _closed = Completer<void>();
  StreamSubscription<CitizenSdkEvent>? _walletEvents;
  BigInt? _revision;
  bool get isClosed => _closed.isCompleted;
  Future<void> get closed => _closed.future;
  Uint8List get bytes {
    if (isClosed) throw _failure(3, '恢复词资源已关闭');
    return _bytes.asUnmodifiableView();
  }

  Future<void> _bind(CitizenWalletProfile profile) async {
    if (isClosed) return;
    bool owns(CitizenWalletState state) =>
        state.hotProfile?.walletIndex == profile.walletIndex &&
        state.hotProfile?.masterAccountId == profile.masterAccountId &&
        state.hotProfile?.createdAtMillis == profile.createdAtMillis;
    Future<void> check() async {
      try {
        final state = await _sdk.getWalletState().result;
        if (!owns(state) || state.revision != _revision) await release();
      } catch (_) {
        await release();
      }
    }

    _walletEvents = _sdk.events.listen((event) {
      if (event is CitizenSdkWalletChanged) {
        unawaited(_revision == null ? release() : check());
      }
    }, onError: (Object _) => unawaited(release()));
    try {
      final state = await _sdk.getWalletState().result;
      if (!owns(state)) {
        await release();
      } else if (!isClosed) {
        _revision = state.revision;
      }
    } catch (_) {
      await release();
    }
  }

  Future<void> release() async {
    if (isClosed) return;
    _bytes.fillRange(0, _bytes.length, 0);
    await _sdk._call('closeResource', {'resource': _id});
    if (!_closed.isCompleted) _closed.complete();
    await _walletEvents?.cancel();
    _walletEvents = null;
    _sdk._forget(release);
  }

  @override
  String toString() => 'CitizenSdkRecoveryPhrase(redacted)';
}

class CitizenWalletInspection {
  CitizenWalletInspection._(this._sdk, this._id, this.state);
  final CitizenSdk _sdk;
  final String _id;
  final CitizenWalletState state;
  bool _released = false;
  CitizenSdkOperation<CitizenWalletState> repairHot(int walletIndex) =>
      _sdk._operation('repairHot', {
        'resource': _id,
        'walletIndex': walletIndex,
      }, _readWallet);
  CitizenSdkOperation<CitizenWalletState> rename({
    required int walletIndex,
    required String name,
  }) => _sdk._operation('diagnosticRename', {
    'resource': _id,
    'walletIndex': walletIndex,
    'nameValue': name,
  }, _readWallet);
  CitizenSdkOperation<CitizenWalletState> delete(int walletIndex) =>
      _sdk._operation('diagnosticDelete', {
        'resource': _id,
        'walletIndex': walletIndex,
      }, _readWallet);
  Future<void> release() async {
    if (_released) return;
    await _sdk._call('closeResource', {'resource': _id});
    _released = true;
  }
}

class CitizenQrCapture {
  CitizenQrCapture._(
    this._sdk,
    this._id,
    this._purpose,
    this.textureId,
    this._preview,
  );
  final CitizenSdk _sdk;
  final String _id;
  final CitizenQrScanPurpose _purpose;
  final int textureId;
  CitizenQrPreview _preview;
  CitizenQrPreview get preview => _preview;
  final _results = StreamController<CitizenQrScanResult>.broadcast(),
      _errors = StreamController<CitizenSdkException>.broadcast(),
      _previews = StreamController<CitizenQrPreview>.broadcast(),
      _progress = StreamController<int>.broadcast();
  Stream<CitizenQrScanResult> get results => _results.stream;
  Stream<CitizenSdkException> get errors => _errors.stream;
  Stream<CitizenQrPreview> get previewChanges => _previews.stream;
  Stream<int> get progressChanges => _progress.stream;
  bool _closed = false;
  Future<void>? _closing;
  void _accept(Map<String, Object?> value) {
    if (value['preview'] != null) {
      _preview = _readPreview(value['preview']);
      _previews.add(_preview);
    }
    if (value['result'] != null) {
      final result = _readScan(value['result']);
      if (result.purpose != _purpose) throw _failure(9, '扫码资源用途不一致');
      _results.add(result);
    }
    if (value['progress'] != null) _progress.add(_integer(value['progress']));
    if (value['error'] != null) {
      final e = _map(value['error']);
      _errors.add(
        CitizenSdk._platformError(
          PlatformException(
            code: 'citizensdk.${e['code']}',
            message: e['message'] as String?,
            details: e,
          ),
          'capture',
        ),
      );
    }
    if (value['closed'] == true) unawaited(_finish());
  }

  Future<void> setTorch(bool enabled) async {
    await _sdk._call('setTorch', {'resource': _id, 'enabled': enabled});
  }

  Future<void> pause() async {
    await _sdk._call('pauseCapture', {'resource': _id});
  }

  Future<void> resume() async {
    await _sdk._call('resumeCapture', {'resource': _id});
  }

  Future<void> close() => _closing ??= () async {
    if (_closed) return;
    await _sdk._call('closeResource', {'resource': _id});
    await _finish();
  }();
  Future<void> _finish() async {
    if (_closed) return;
    _closed = true;
    _sdk._retireResource(_id);
    _sdk._captures.remove(_id);
    await _results.close();
    await _errors.close();
    await _previews.close();
    await _progress.close();
  }
}

class CitizenSdkPrivateKey {
  CitizenSdkPrivateKey._(this._sdk, this._id);
  final CitizenSdk _sdk;
  final String _id;
  final _closed = Completer<void>();
  Uint8List? _bytes;
  Future<Uint8List>? _revealing;
  Future<void>? _closeRequest;
  bool _closing = false;
  Future<void> get closed => _closed.future;
  Future<Uint8List> reveal() => _revealing ??= () async {
    if (_closed.isCompleted || _closing) throw _failure(3, '私钥资源已关闭');
    final value = _bytes = Uint8List.fromList(
      _bytesFromNative(await _sdk._call('privateKeyReveal', {'resource': _id})),
    );
    if (_closing || _closed.isCompleted) {
      value.fillRange(0, value.length, 0);
      throw _failure(22, '私钥查看已关闭');
    }
    return value;
  }();
  static Uint8List _bytesFromNative(Object? value) =>
      Uint8List.fromList((value as List).cast<int>());
  Future<void> close() => _closeRequest ??= _close();

  Future<void> _close() async {
    if (_closed.isCompleted) return;
    _closing = true;
    _bytes?.fillRange(0, _bytes!.length, 0);
    try {
      await _sdk._call('closeResource', {'resource': _id});
    } catch (_) {
      _closeRequest = null;
      rethrow;
    }
    _acceptClosed();
  }

  void _acceptClosed() {
    if (_closed.isCompleted) return;
    _sdk._retireResource(_id);
    _bytes?.fillRange(0, _bytes!.length, 0);
    _sdk._privateKeys.remove(_id);
    _closed.complete();
  }

  @override
  String toString() => 'CitizenSdkPrivateKey(redacted)';
}

final class CitizenQrSigningSession {
  CitizenQrSigningSession._(
    this._sdk,
    this._request,
    this.accountId,
    this._translate,
  ) {
    _sdk._requireOpen();
    _sdk._remember(close);
    ready = _prepare();
  }
  final CitizenSdk _sdk;
  final CitizenQrDocument _request;
  final String accountId;
  final protocol.ReviewTranslation? _translate;
  String _text(String copy) => _translate?.call(copy, const []) ?? copy;
  late final Future<protocol.OfflineSignVerification> ready;
  final _networks = <int, CitizenNetwork>{};
  String _address(List<int> bytes, int prefix) => citizenCc58FromAccountIdBytes(
    _networks[prefix] ?? (throw _failure(4, 'SDK网络不可用')),
    bytes,
  );
  CitizenQrDocument? _canonical;
  CitizenSdkOperation<Object?>? _active;
  bool _closed = false, _submitted = false;
  Future<void>? _closeFuture;
  static final _claims = Expando<Map<String, int>>();

  // 页面倒计时与签名前检查读取同一份经 SDK 解析的请求。
  int get expiresAt => (_canonical ?? _request).expiresAt ?? 0;
  int get secondsLeft => (expiresAt - DateTime.now().millisecondsSinceEpoch ~/ 1000)
      .clamp(0, protocol.maxQrRequestLifetimeSeconds);
  int? get action => _canonical?.action;

  void _ensureCurrent() {
    _sdk._requireOpen();
    if (_closed) {
      throw _failure(22, _text('扫码签名已取消'));
    }
    final expires = expiresAt;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (expires <= now ||
        expires - now > protocol.maxQrRequestLifetimeSeconds) {
      throw _failure(17, _text('签名请求已过期，请重新扫描'));
    }
  }

  protocol.SignReviewRequest _input(CitizenQrDocument document) =>
      protocol.SignReviewRequest(
        action: document.action!,
        payloadBytes: document.reviewPayload!,
        signerAccountId: document.signerAccountId ?? '',
        expiresAt: document.expiresAt,
        requestId: document.requestId,
        algorithmHint: document.algorithmHint!,
      );

  Future<protocol.OfflineSignVerification> _prepare() async {
    try {
      _ensureCurrent();
      final document = await _sdk.parseQr(_request.canonicalText);
      _canonical = document;
      if (document.kind != CitizenQrKind.signRequest ||
          document.action == null ||
          document.reviewPayload == null) {
        throw _failure(1, _text('请扫描签名请求二维码'));
      }
      _ensureCurrent();
      final wallet = await _account();
      if (wallet.signMode != CitizenWalletSignMode.hot) {
        throw _failure(3, _text('所选账户没有本机签名私钥'));
      }
      final countries = CitizenSdk.networks();
      protocol.ReviewNetwork? byGenesis(String? hash) {
        if (hash == null) {
          return null;
        }
        for (final country in countries) {
          if (country.enabled && country.genesisHash == hash) {
            return country;
          }
        }
        return null;
      }

      for (final country in countries.where(
        (c) => c.enabled && c.genesisHash != null && c.cc58Format != null,
      )) {
        _networks[country.cc58Format!] = await CitizenSdk.prepareNetwork(
          country.countryCode,
          modules: CitizenSdkModules.wallet,
        );
      }
      _ensureCurrent();
      final context = protocol.ReviewContext(
        networkByGenesis: byGenesis,
        encodeAddress: _address,
        translate: _translate,
      );
      final review = protocol.QrReviewService(
        context: context,
      ).verifyPayload(_input(document), accountId: accountId);
      if (!review.canSign || review.entries.isEmpty) {
        throw _failure(16, review.rejectReason ?? _text('签名请求已拒绝'));
      }
      _ensureCurrent();
      final decoded = review.decoded;
      // 保留共享审阅清单本身，换绑等后续业务读取的原始字段仍冻结。
      return protocol.OfflineSignVerification(
        entries: review.entries,
        status: review.status,
        actionLabel: review.actionLabel,
        rejectReason: review.rejectReason,
        network: review.network,
        recipientNetwork: review.recipientNetwork,
        decoded: decoded == null
            ? null
            : protocol.DecodedPayload(
                action: decoded.action,
                summary: decoded.summary,
                fields: Map.unmodifiable(decoded.fields),
                reviewFields: Map.unmodifiable(decoded.reviewFields),
              ),
      );
    } catch (_) {
      await close();
      rethrow;
    } finally {
      _active = null;
    }
  }

  Future<CitizenWalletStateAccount> _account() async {
    final operation = _sdk.getWalletState();
    _active = operation;
    final state = await operation.result;
    _ensureCurrent();
    for (final account in state.accounts) {
      if (account.accountId == accountId) {
        return account;
      }
    }
    throw _failure(7, _text('此签名请求的账户不在本机'));
  }

  Future<CitizenQrSigned> sign() async {
    await ready;
    _ensureCurrent();
    if (_submitted) {
      throw _failure(8, _text('该签名请求已处理'));
    }
    _submitted = true;
    final document = _canonical!;
    final wallet = await _account();
    if (wallet.signMode != CitizenWalletSignMode.hot) {
      throw _failure(3, _text('所选账户没有本机签名私钥'));
    }
    try {
      final claims = _claims[_sdk] ??= <String, int>{};
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      claims.removeWhere((_, expires) => expires <= now);
      if (claims.containsKey(document.requestId)) {
        throw _failure(8, _text('该签名请求已处理'));
      }
      if (claims.length >= 1024) {
        throw _failure(19, _text('扫码签名会话已满'));
      }
      claims[document.requestId!] = document.expiresAt!;
      final bytes = protocol.qrSigningBytes(
        _input(document),
        accountId: accountId,
      );
      // 链下付款与授权由 SDK 复核完整 SCALE 与当前链，再在原生侧加域一次。
      final mandate = document.action == protocol.QrActions.citizenPayAuthorize ||
          document.action == protocol.QrActions.offbankPay;
      final signature = await _signBytes(accountId,
          mandate ? document.reviewPayload! : bytes, document.action!);
      if (!_input(document).acceptsAlgorithm(signature.length == 64 ? 1 : 2)) {
        throw _failure(8, _text('签名算法与二维码要求不一致'));
      }
      _ensureCurrent();
      String? currentId;
      Uint8List? currentSignature;
      if (document.action == protocol.QrActions.citizenRebind) {
        final template =
            protocol.PayloadDecoder.readCidRebindAuthorizationTemplate(
              document.reviewPayload!,
            );
        final candidate = template?.currentAccountId;
        if (candidate != null) {
          final operation = _sdk.getWalletState();
          _active = operation;
          final state = await operation.result;
          _ensureCurrent();
          if (state.accounts.any(
            (account) =>
                account.accountId == candidate &&
                account.signMode == CitizenWalletSignMode.hot,
          )) {
            final accountBytes = Uint8List.fromList([
              for (var i = 2; i < 66; i += 2)
                int.parse(accountId.substring(i, i + 2), radix: 16),
            ]);
            final payload =
                template!.materialize(accountBytes) ??
                (throw _failure(9, _text('换绑授权模板无效')));
            final current = protocol.SignReviewRequest(
              action: protocol.QrActions.cidRebind,
              payloadBytes: payload,
              signerAccountId: candidate,
              expiresAt: document.expiresAt,
              requestId: document.requestId,
            );
            final proof = await _signBytes(
              candidate,
              protocol.qrSigningBytes(current, accountId: candidate),
              protocol.QrActions.cidRebind,
            );
            if (proof.length == 64) {
              currentId = candidate;
              currentSignature = proof;
            }
          }
        }
      }
      _ensureCurrent();
      final response = await _sdk.encodeDocument(
        CitizenQrContent.signResponse(
          requestId: document.requestId!,
          expiresAt: BigInt.from(document.expiresAt!),
          signerAccountId: accountId,
          signature: signature,
          currentAccountId: currentId,
          currentAccountSignature: currentSignature,
        ),
      );
      _ensureCurrent();
      return CitizenQrSigned(
        canonicalText: response.canonicalText,
        requestId: document.requestId!,
        signerAccountId: accountId,
        signature: signature,
        signRequest: document.canonicalText,
      );
    } finally {
      _active = null;
    }
  }

  Future<Uint8List> _signBytes(
    String account,
    Uint8List bytes,
    int action,
  ) async {
    _ensureCurrent();
    final operation = _sdk.beginSigning(
      CitizenSigningIntent(
        accountId: account,
        payload: bytes,
        // Runtime hash-only载荷已经是最终待签摘要；普通链交易仍只转换一次。
        // Runtime hash-only payloads are final signing digests; transform ordinary chain reviews once.
        transform:
            protocol.QrActions.isChainAction(action) &&
                !protocol.QrActions.isRuntimeHashOnly(action)
            ? CitizenSigningTransform.substrateSigningPayload()
            : CitizenSigningTransform.raw(),
        opaqueAction: action,
        externalSignerTransport: CitizenExternalSignerTransport.qrV1,
        ttlSeconds:
            _canonical!.expiresAt! -
            DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    _active = operation;
    final result = await operation.result;
    if (result is CitizenExternalSigningPending) {
      await _sdk.cancelSigning(result.sessionId);
      throw _failure(3, _text('所选账户没有本机签名私钥'));
    }
    return Uint8List.fromList((result as CitizenSigningCompleted).signature);
  }

  Future<void> close() => _closeFuture ??= () async {
    _closed = true;
    final operation = _active;
    if (operation != null) {
      await operation.cancel();
      try {
        await operation.result;
      } on Object {
        /* 原操作交付自己的错误。 / Original operation owns its error. */
      }
    }
    _sdk._forget(close);
  }();
}

extension CitizenQrSigning on CitizenSdk {
  CitizenQrSigningSession openQrSigning(
    CitizenQrDocument request, {
    required String accountId,
    protocol.ReviewTranslation? translate,
  }) => CitizenQrSigningSession._(this, request, accountId, translate);
}

BigInt scaleTokenUnits(BigInt amount, int decimals) {
  if (amount.isNegative) throw ArgumentError('代币金额不能为负');
  RangeError.checkValueInInterval(decimals, 0, 255, 'decimals');
  return amount * BigInt.from(10).pow(decimals);
}
