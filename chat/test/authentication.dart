// 提供合成 MLS 认证头和会话替身。

import 'package:citizen_system/auth.dart'
    show MlsAuthenticationProof, MlsAuthenticationRequest, mlsProofHeaders;

import 'dart:convert';

import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_user/user.dart'
    show
        MlsAuthenticationException,
        MlsAuthenticationIdentity,
        MlsAuthenticationSource;
import 'package:crypto/crypto.dart';

// 提供业务测试使用的规范MLS公开证明和受限认证替身。 / Provide standardized MLS public certificates and restricted authentication doubles for business testing.

const testMlsDeviceId =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const testMlsAccountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const testMlsCidNumber = 'CN220-CTZN2-100000001-2026';
const testMlsGenesisHash =
    '0x0000000000000000000000000000000000000000000000000000000000000000';
const testMlsUser = ServiceUserIdentity(
  cidNumber: testMlsCidNumber,
  chainId: 'fixture-chain',
  genesisHash: testMlsGenesisHash,
);

/// 合成边界只供业务夹具；实际MLS密码学验签由聊天模块与服务测试拥有。 / Synthetic boundaries are only for business fixtures; the actual MLS cryptography signature verification is owned by the chat module and service test.
class FakeMlsAuthentication implements MlsAuthenticationSource {
  FakeMlsAuthentication({
    String cidNumber = testMlsCidNumber,
    String accountId = testMlsAccountId,
    String chainId = 'fixture-chain',
    String genesisHash = testMlsGenesisHash,
    String deviceId = testMlsDeviceId,
  }) : identity = MlsAuthenticationIdentity(
         user: ServiceUserIdentity(
           cidNumber: cidNumber,
           chainId: chainId,
           genesisHash: genesisHash,
         ),
         accountId: accountId,
         deviceId: deviceId,
         publicKey: '0x$deviceId',
       );

  MlsAuthenticationIdentity identity;
  int proofCalls = 0;
  int identityCalls = 0;
  bool closed = false;
  Future<void> Function()? beforeProof;

  @override
  Future<MlsAuthenticationIdentity> readIdentity() async {
    identityCalls++;
    await requireCurrent(identity);
    return identity;
  }

  @override
  Future<void> requireCurrent(MlsAuthenticationIdentity expected) async {
    if (closed || expected.cacheKey != identity.cacheKey) {
      throw const MlsAuthenticationException(
        '合成MLS身份已失效',
        code: 'identityChanged',
      );
    }
    identity.validate();
  }

  @override
  Future<MlsAuthenticationProof> createProof({
    required MlsAuthenticationIdentity identity,
    required MlsAuthenticationRequest request,
  }) async {
    identity.validate();
    request.validate();
    await requireCurrent(identity);
    await beforeProof?.call();
    await requireCurrent(identity);
    proofCalls++;
    return _fakeProof(identity, request);
  }
}

MlsAuthenticationProof _fakeProof(
  MlsAuthenticationIdentity identity,
  MlsAuthenticationRequest request,
) => MlsAuthenticationProof.fromJson({
  'user_id': identity.cidNumber,
  'device_id': identity.deviceId,
  'public_key': identity.publicKey,
  'account_id': identity.accountId,
  'chain_id': identity.user.chainId,
  'genesis_hash': identity.user.genesisHash,
  'service_origin': request.serviceOrigin,
  'nonce_id': request.nonceId,
  'expires_at': request.expiresAt,
  'http_method': request.httpMethod,
  'request_target': request.requestTarget,
  'body_hash': '0x${sha256.convert(request.bodyBytes)}',
  'token_purpose': request.tokenPurpose,
  if (request.sessionHash != null) 'session_hash': request.sessionHash!,
  'signature': '0x${List.filled(64, 'ab').join()}',
});

Map<String, Object> fakeMlsSession({
  String cidNumber = testMlsCidNumber,
  String accountId = testMlsAccountId,
  String deviceId = testMlsDeviceId,
  String chainId = 'fixture-chain',
  String genesisHash = testMlsGenesisHash,
  String token = 'tok',
}) => {
  'is_ok': true,
  'session_token': token,
  'cid_number': cidNumber,
  'device_id': deviceId,
  'account_id': accountId,
  'user': ServiceUserIdentity(
    cidNumber: cidNumber,
    chainId: chainId,
    genesisHash: genesisHash,
  ).toJson(),
  'expires_at': 4102444800000,
};

/// 业务测试已直接注入会话时，仅合成规范公开证明；不模拟服务端验签成功。 / When the business test has been directly injected into the session, only the synthetic specification is public proof; it does not simulate the success of the server-side signature verification.
Future<Map<String, String>> fakeMlsRequestHeaders({
  required String method,
  required Uri uri,
  required List<int> body,
  required String sessionToken,
}) async {
  final source = FakeMlsAuthentication();
  final request = MlsAuthenticationRequest(
    tokenPurpose: 'request',
    sessionHash: sha256.convert(utf8.encode(sessionToken)).toString(),
    serviceOrigin: uri.origin,
    httpMethod: method,
    requestTarget: uri.path + (uri.hasQuery ? '?${uri.query}' : ''),
    bodyBytes: body,
    nonceId: '0x${List.filled(32, 'cd').join()}',
    expiresAt: DateTime.now().millisecondsSinceEpoch + 240000,
  );
  final identity = source.identity;
  identity.validate();
  request.validate();
  return mlsProofHeaders(_fakeProof(identity, request));
}

SquareSession fakeSquareSession(
  String accountId, {
  String cidNumber = testMlsCidNumber,
}) => SquareSession(
  sessionToken: "tok",
  userIdentity: ServiceUserIdentity(
    cidNumber: cidNumber,
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),
  accountId: accountId,

  deviceId: testMlsDeviceId,
  expiresAt: 4102444800000,
  authenticateRequest: fakeMlsRequestHeaders,
);
