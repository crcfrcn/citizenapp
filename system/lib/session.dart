// 公民服务共用的会话与安全来源配置。
import 'auth.dart';

/// 仅记录产品固定请求阶段，禁止将URL、账户或请求正文当成诊断字段。 / Only record the fixed request stage of the product, and it is forbidden to use the URL, account or request body as a diagnostic field.
enum SquareApiStage { identity, proof, registration, session, request }

class SquareApiException implements Exception {
  const SquareApiException(
    this.message, {
    this.statusCode,
    this.errorCode,
    this.stage,
    this.retryAfter,
  });

  final Duration? retryAfter;
  final String message;
  final int? statusCode;
  final String? errorCode;
  final SquareApiStage? stage;

  @override
  String toString() => message;
}

/// 服务端用户的公开身份，由完整 CID 和登记链共同确定。
final class ServiceUserIdentity {
  const ServiceUserIdentity({
    required this.cidNumber,
    required this.chainId,
    required this.genesisHash,
  });

  final String cidNumber;
  final String chainId;
  final String genesisHash;

  bool get isValid =>
      RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$').hasMatch(cidNumber) &&
      RegExp(r'^[A-Za-z0-9_.-]{1,128}$').hasMatch(chainId) &&
      RegExp(r'^0x[0-9a-f]{64}$').hasMatch(genesisHash);

  Map<String, String> toJson() => {
    'cid_number': cidNumber,
    'chain_id': chainId,
    'genesis_hash': genesisHash,
  };

  static ServiceUserIdentity? fromJson(Object? value) {
    if (value case {
      'cid_number': final String cid,
      'chain_id': final String chain,
      'genesis_hash': final String hash,
    }) {
      if (value.length != 3) return null;
      final identity = ServiceUserIdentity(
        cidNumber: cid,
        chainId: chain,
        genesisHash: hash,
      );
      if (identity.isValid) return identity;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ServiceUserIdentity &&
      cidNumber == other.cidNumber &&
      chainId == other.chainId &&
      genesisHash == other.genesisHash;

  @override
  int get hashCode => Object.hash(cidNumber, chainId, genesisHash);
}

class SquareSession {
  const SquareSession({
    required this.sessionToken,
    required this.userIdentity,
    required this.accountId,
    required this.deviceId,
    required this.expiresAt,
    this.localMembergate,
    this.authenticateRequest,
    this.requireCurrent,
  });

  final String sessionToken;
  final ServiceUserIdentity userIdentity;
  String get cidNumber => userIdentity.cidNumber;

  /// 本会话当前绑定的钱包账户 account_id（签名/链上交易用；换绑后由新账户重新登录）。 / The wallet account currently bound in this session is account_id (for signature/on-chain transactions; after changing the binding, log in again with the new account).
  final String accountId;
  final int expiresAt;
  final String deviceId;
  final ({String origin, String fingerprint})? localMembergate;
  final MlsRequestAuthenticator? authenticateRequest;
  final Future<void> Function()? requireCurrent;

  /// 当前用户变化或运行实例关闭时，任何迟到业务结果均不得消费。 / When the current user changes or the running instance is closed, any late business results shall not be consumed.
  Future<void> validateCurrent() async {
    await requireCurrent?.call();
  }

  bool get isUsable => expiresAt > DateTime.now().millisecondsSinceEpoch;

  bool supportsLocalMembergate(String origin) =>
      localMembergate?.origin == origin;

  bool matchesLocalMembergate(Object? gate) {
    final capability = localMembergate;
    return capability != null &&
        isLocalMembergateScope(
          gate,
          user: userIdentity,
          accountId: accountId,
          deviceId: deviceId,
          fingerprint: capability.fingerprint,
        );
  }

  static bool isLocalMembergateScope(
    Object? gate, {
    required ServiceUserIdentity user,
    required String accountId,
    required String deviceId,
    required String fingerprint,
  }) =>
      gate is Map<String, dynamic> &&
      gate['version'] == 3 &&
      ServiceUserIdentity.fromJson(gate['user']) == user &&
      gate['cid_number'] == user.cidNumber &&
      gate['account_id'] == accountId &&
      gate['device_id'] == deviceId &&
      gate['session'] == fingerprint;
}

enum SquareSessionStatus {
  ready,
  noWallet,
  identityUnavailable,
  identityUnbound,
  serviceUnavailable,
  networkUnavailable,
  deviceUnavailable,
  identityChanged,
}

extension SquareSessionStatusText on SquareSessionStatus {
  String get message => switch (this) {
    SquareSessionStatus.ready => '',
    SquareSessionStatus.noWallet => '请先添加钱包账户',
    SquareSessionStatus.identityUnavailable => '身份同步中，请稍后重试',
    SquareSessionStatus.identityUnbound => '当前默认钱包账户尚未绑定 CID',
    SquareSessionStatus.serviceUnavailable => '公民服务暂时不可用，请稍后重试',
    SquareSessionStatus.networkUnavailable => '网络连接失败，请检查网络后重试',
    SquareSessionStatus.deviceUnavailable => 'MLS设备认证暂时不可用，请稍后重试',
    SquareSessionStatus.identityChanged => '当前用户已变化，请重试',
  };
}
