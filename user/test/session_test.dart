import 'package:citizen_system/session.dart'
    show
        ServiceUserIdentity,
        SquareApiException,
        SquareApiStage,
        SquareSession,
        SquareSessionStatus,
        SquareSessionStatusText;
import 'package:crypto/crypto.dart' show sha256;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:citizen_system/auth.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/push.dart' show AppPushToken;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import '../../chat/test/authentication.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_user/user.dart'
    show
        AccountSecurityService,
        AppBindingReceipt,
        CitizenServeChatAccess,
        CurrentUser,
        CurrentUserContext,
        DeviceBindingSigner,
        IdentityBinding,
        MlsAuthenticationException,
        MlsAuthenticationIdentity,
        MlsAuthenticationSource,
        MlsDeviceRegistrar,
        MembershipApi,
        PublicIdentityRecordStore,
        SquareApiClient,
        SquareAuthenticationException,
        SquareAuthenticationRequest,
        SquareSessionProvider,
        SquareSessionResolution,
        UserRegistrationChain,
        encodeMlsDeviceBindingPayload;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'member_fixtures.dart';

void main() {
  group('真实请求证明和会话绑定', _requestProofTests);
  _failureDiagnosticsTests();
  _serviceUnavailableTests();
  _chatAccessTests();
  coldIdentityAuthenticationTests();
  test('三档群成员上限必填并沿会员规格往返', () {
    final rows = [
      for (final level in ['freedom', 'democracy', 'spark'])
        membergatePlanFixture(level),
    ];
    final plans = MembershipApi.decodeMembershipPlans(rows);
    expect(plans.map((plan) => plan.groupMemberLimit), [540, 1919, 1954]);
    expect(
      MembershipApi.decodeMembershipPlans(
        plans.map((plan) => plan.toJson()).toList(),
      ).map((plan) => plan.groupMemberLimit),
      [540, 1919, 1954],
    );
    final first = rows.first['plan'] as Map;
    for (final invalid in [null, '540', 0, -1, 0x100000000]) {
      if (invalid == null) {
        first.remove('group_member_limit');
      } else {
        first['group_member_limit'] = invalid;
      }
      expect(
        () => MembershipApi.decodeMembershipPlans(rows),
        throwsA(isA<SquareApiException>().having(
          (error) => error.errorCode,
          '错误码',
          'group_member_limit_invalid',
        )),
      );
    }
  });

  test('HTTP 200 的无效基础会话拒绝并保留解析诊断', () async {
    final source = FakeMlsAuthentication();
    var calls = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        final response = fakeMlsSession();
        if (++calls == 1) response['device_id'] = 'synthetic-private';
        return http.Response(jsonEncode(response), 200);
      }),
    );
    addTearDown(api.close);
    Future<SquareSession> session() => api.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    await expectLater(session(), throwsA(isA<MlsAuthenticationException>()));
    final timing = AppLog.recentChatTiming().last;
    expect(
      timing,
      contains('route=/api/citizenserve/user/sessions operation=session '
          'http=200 parse_code=invalid_session_receipt'),
    );
    expect(timing, isNot(contains('synthetic-private')));
    expect((await session()).isUsable, isTrue);
    expect(calls, 2);
  });

  test('HTTP 200 的设备挑战和登记解析失败区分用途', () async {
    final source = FakeMlsAuthentication();
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    addTearDown(api.close);
    await expectLater(
      api.challengeMlsDevice(identity: source.identity, authentication: source),
      throwsA(isA<MlsAuthenticationException>()),
    );
    expect(AppLog.recentChatTiming().last, contains(
      'route=/api/citizenserve/user/devices operation=deviceChallenge '
      'http=200 parse_code=invalid_device_challenge',
    ));
    await expectLater(
      api.registerMlsDevice(
        identity: source.identity,
        authentication: source,
        bindingSignatureHex: '0x${'11' * 64}',
        challenge: (
          nonceId: '0x${'88' * 32}',
          expiresAt: DateTime.now().millisecondsSinceEpoch + 50000,
        ),
      ),
      throwsA(isA<MlsAuthenticationException>()),
    );
    expect(AppLog.recentChatTiming().last, contains(
      'route=/api/citizenserve/user/devices operation=deviceRegistration '
      'http=200 parse_code=invalid_device_receipt',
    ));
  });

  test('会话、设备挑战和登记保留原HTTP失败，断网不生成HTTP状态', () async {
    final source = FakeMlsAuthentication();
    final requests = <String>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.method, 'POST');
        requests.add(request.url.path);
        if (requests.length == 4) throw http.ClientException('test offline');
        return http.Response('{"error_code":"session_unavailable"}', 503);
      }),
    );
    addTearDown(api.close);
    Future<SquareSession> session() => api.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    final tests = <(SquareAuthenticationRequest, Future<Object?> Function())>[
      (SquareAuthenticationRequest.session, session),
      (
        SquareAuthenticationRequest.deviceChallenge,
        () => api.challengeMlsDevice(
          identity: source.identity,
          authentication: source,
        ),
      ),
      (
        SquareAuthenticationRequest.deviceRegistration,
        () async {
          await api.registerMlsDevice(
            identity: source.identity,
            authentication: source,
            bindingSignatureHex: '0x${'11' * 64}',
            challenge: (
              nonceId: '0x${'88' * 32}',
              expiresAt: DateTime.now().millisecondsSinceEpoch + 50000,
            ),
          );
          return null;
        },
      ),
    ];
    for (final (request, action) in tests) {
      await expectLater(
        action(),
        throwsA(
          isA<SquareAuthenticationException>()
              .having((e) => e.request, '请求用途', request)
              .having((e) => e.statusCode, 'HTTP状态', 503)
              .having((e) => e.errorCode, '错误码', 'session_unavailable'),
        ),
      );
      expect(AppLog.recentChatTiming().last, contains(
        'route=${request.route} operation=${request.name} '
        'http=503 error_code=session_unavailable',
      ));
    }
    await expectLater(
      session(),
      throwsA(
        isA<SquareAuthenticationException>()
            .having(
              (e) => e.request,
              '请求用途',
              SquareAuthenticationRequest.session,
            )
            .having((e) => e.statusCode, 'HTTP状态', isNull)
            .having((e) => e.errorCode, '传输错误', 'network_unavailable'),
      ),
    );
    expect(requests, [
      '/api/citizenserve/user/sessions',
      '/api/citizenserve/user/devices',
      '/api/citizenserve/user/devices',
      '/api/citizenserve/user/sessions',
    ]);
    expect(AppLog.recentChatTiming().last, contains(
      'route=/api/citizenserve/user/sessions operation=session '
      'http=none transport_code=network_transport_failed',
    ));
  });
  test('真实429 RPC限额保留固定错误码且不自动重试', () async {
    var calls = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        calls++;
        return http.Response(
          '{"error_code":"chain_rpc_budget_exceeded"}',
          429,
          headers: {'retry-after': '120'},
        );
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.ensureSession(
        accountId: testMlsAccountId,
        authentication: FakeMlsAuthentication(),
      ),
      throwsA(
        isA<SquareApiException>()
            .having((e) => e.errorCode, 'code', 'chain_rpc_budget_exceeded')
            .having((e) => e.statusCode, 'status', 429)
            .having((e) => e.retryAfter?.inSeconds, 'retryAfter', 120),
      ),
    );
    expect(calls, 1);
  });

  test('两种入口共用绑定找回，换钱包后拒绝写回', () async {
    final account = (await _SessionIdentityCache().resolve())!.account;
    final records = _ProofStore();
    CitizenSdkOperation<CitizenWalletState> getWalletState() =>
        testCitizenOperation(
          () => CitizenWalletState(
          initializationState: CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: [account],
          ),
        );
    final security = AccountSecurityService(
      getWalletState: getWalletState,
      blobStore: records,
      removeOffbankBalances: (_) async => fail('身份查看不能清理业务数据'),
      clearOffbankBinding: (_) async => fail('身份查看不能清理钱包绑定'),
      mlsDeviceRegistrar: ({
        required user,
        required accountId,
        createUser,
        required signBinding,
      }) async => fail('身份查看不能登记设备'),
      coldMlsDeviceBindingSigner: ({
        required binding,
        required payload,
        required signingMessage,
        required publicKey,
        required issuedAtMillis,
      }) async => fail('身份查看不能登记设备'),
    );
    addTearDown(security.dispose);
    final current = CurrentUserContext(
      accountSecurity: security,
      getWalletState: getWalletState,
      identityReader: (_) async => null,
    );
    final other = {
      ..._binding.toJson(),
      'cid_number': 'CID-OTHER',
      'account_id': '0x${'44' * 32}',
    };
    const key = 'identity.bindings';
    final oldBinding = _binding.toJson()
      ..remove('chain_id')
      ..['bind_rev'] = 1;
    final broken = jsonEncode([
      oldBinding,
      other,
      {...other, 'cid_number': 'CID-OLD', 'bind_rev': 1},
      {...other, 'cid_number': 'CID-DUPLICATE'},
      {...other, 'cid_number': 'CID-DUPLICATE', 'account_id': '0x${'55' * 32}'},
    ]);
    records.entries[key] = broken;
    var pending = Completer<IdentityBinding?>();
    var lookedUp = Completer<void>();
    var sessionReads = 0;
    final api = _SessionApi(
      deviceMissing: false,
      beforeReturn: () async {
        sessionReads++;
        expect(
          jsonDecode(records.entries[key]!),
          unorderedEquals([_binding.toJson(), other]),
        );
      },
    );
    addTearDown(api.close);
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      authentication: FakeMlsAuthentication(),
      client: api,
      lookupExistingUser: (accountId) {
        expect(accountId, _accountId);
        lookedUp.complete();
        return pending.future;
      },
    );
    await expectLater(provider.readServiceUser(), throwsFormatException);
    expect(lookedUp.isCompleted, isFalse);
    expect(records.entries[key], broken);

    final stale = provider.readServiceUser(recover: true);
    final rejected = expectLater(
      stale,
      throwsA(isA<AccountSecurityException>()),
    );
    await lookedUp.future;
    security.notifyDefaultAccountChanged();
    pending.complete(_binding);
    await rejected;
    expect(records.entries[key], broken);
    expect(sessionReads, 0);

    pending = Completer<IdentityBinding?>();
    lookedUp = Completer<void>();
    final recovered = provider.readServiceUser(recover: true);
    await lookedUp.future;
    await expectLater(
      provider.registerCurrentDevice(expectedAccountId: _accountId),
      throwsFormatException,
    );
    pending.complete(_binding);
    expect((await recovered)?.userIdentity, _binding.userIdentity);
    final device = await provider.registerCurrentDevice(expectedAccountId: _accountId);
    expect(device?.userIdentity, _binding.userIdentity);
    expect(sessionReads, 1);
    expect((await current.resolve())?.cidNumber, _binding.cidNumber);
    expect(
      jsonDecode(records.entries[key]!),
      unorderedEquals([_binding.toJson(), other]),
    );
  });

  test('主动找回补齐已有CID名单，保留其他保护记录', () async {
    final records = _ProofStore();
    const key = 'identity.bindings';
    const deviceProof = 'mls.registration:other-device';
    records.entries[key] = jsonEncode([_binding.toJson()]);
    records.entries[deviceProof] = 'unchanged';
    final security = _recoverySecurity(() => fail('身份查看不能登记设备'), records: records);
    addTearDown(security.dispose);
    final api = _SessionApi(deviceMissing: false, beforeReturn: () async {
      fail('补齐名单不应先建立普通会话');
    });
    addTearDown(api.close);
    const confirmed = IdentityBinding(
      genesisHash: testMlsGenesisHash,
      chainId: 'fixture-chain',
      cidNumber: testMlsCidNumber,
      accountId: _accountId,
      walletAccounts: [_accountId],
    );
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: _SessionIdentityCache(),
      client: api,
      authentication: FakeMlsAuthentication(),
      lookupExistingUser: (_) async => confirmed,
    );
    expect((await provider.readServiceUser(recover: true))?.walletAccounts,
        confirmed.walletAccounts);
    expect((await security.readIdentityBindingForCid(confirmed.cidNumber))?.walletAccounts,
        confirmed.walletAccounts);
    expect(records.entries[deviceProof], 'unchanged');
    records.entries[key] = '{';
    await provider.readServiceUser(recover: true);
    expect((await security.readIdentityBindingForCid(confirmed.cidNumber))?.walletAccounts,
        confirmed.walletAccounts);
    expect(records.entries[deviceProof], 'unchanged');
    final saved = Map<String, String>.of(records.entries);
    records.failRead = true;
    await expectLater(provider.readServiceUser(recover: true), throwsFormatException);
    expect(records.entries, saved);
  });

  test('已确认的单账户名单在会话503时保留且不重新签名', () async {
    const cached = IdentityBinding(
      genesisHash: testMlsGenesisHash,
      chainId: 'fixture-chain',
      cidNumber: testMlsCidNumber,
      accountId: _accountId,
      walletAccounts: [_accountId],
    );
    final records = _ProofStore();
    records.entries['identity.bindings'] = jsonEncode([
      {...cached.toJson(), 'wallet_accounts': cached.walletAccounts},
    ]);
    final current = _SessionIdentityCache(localBinding: cached);
    final security = _recoverySecurity(
      () => fail('身份查看不能登记设备'),
      records: records,
    );
    addTearDown(security.dispose);
    var sessionCalls = 0;
    final api = _SessionApi(
      deviceMissing: false,
      beforeReturn: () async {
        sessionCalls++;
        throw SquareApiException('会话不可用', statusCode: 503, stage: SquareApiStage.session);
      },
    );
    addTearDown(api.close);
    var lookupCalls = 0;
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      client: api,
      authentication: FakeMlsAuthentication(),
      lookupExistingUser: (accountId) async {
        expect(accountId, _accountId);
        lookupCalls++;
        return cached;
      },
    );
    final sessionUnavailable = throwsA(
      isA<SquareApiException>().having((e) => e.statusCode, 'status', 503),
    );

    await expectLater(provider.readServiceUser(), sessionUnavailable);
    expect(sessionCalls, 1);
    expect(lookupCalls, 0);

    expect(
      (await provider.readServiceUser(recover: true))?.walletAccounts,
      cached.walletAccounts,
    );
    expect(
      (await security.readIdentityBindingForCid(
        cached.cidNumber,
      ))?.walletAccounts,
      cached.walletAccounts,
    );

    expect(
      (await provider.readServiceUser(recover: true))?.walletAccounts,
      cached.walletAccounts,
    );
    expect(sessionCalls, 3);
    expect(lookupCalls, 0);
  });

  test('找回回执严格验证名单并保留登记顺序', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final sdk = TestSdkBoundary()..install();
    addTearDown(sdk.dispose);
    final network = testCitizenNetwork;
    final user = ServiceUserIdentity(
      cidNumber: testMlsCidNumber,
      chainId: network.chainId,
      genesisHash: network.genesisHash,
    );
    final accounts = ['0x${'44' * 32}', _accountId, '0x${'55' * 32}'];
    final reply = <String, Object?>{
      'is_ok': true,
      'user': user.toJson(),
      'account_id': _accountId,
      'wallet_accounts': accounts,
      'real_name_identity': null,
    };
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.body, '{"purpose":"lookup_user"}');
        expect(request.url.path, '/api/citizenserve/user/devices');
        return http.Response(jsonEncode(reply), 200);
      }),
    );
    addTearDown(api.close);
    Future<IdentityBinding?> lookup() => api.lookupRegisteredWallet(
      network: network,
      accountId: _accountId,
      sign: (_, expiresAtMillis) async {
        expect(expiresAtMillis, greaterThan(DateTime.now().millisecondsSinceEpoch));
        return Uint8List(64);
      },
    );
    expect((await lookup())?.walletAccounts, accounts);
    reply['real_name_identity'] = true;
    final binding = await lookup();
    expect(binding?.realNameIdentity, true);
    expect(binding?.toJson().containsKey('real_name_identity'), false);
    reply['real_name_identity'] = 'true';
    await expectLater(lookup(), throwsA(isA<MlsAuthenticationException>()));
    reply['real_name_identity'] = false;
    reply['wallet_accounts'] = [_accountId];
    expect((await lookup())?.walletAccounts, [_accountId]);
    expect((await lookup())?.realNameIdentity, false);
    for (final invalid in [
      [accounts.first],
      [_accountId, _accountId, accounts.last],
      [_accountId, accounts.first],
    ]) {
      reply['wallet_accounts'] = invalid;
      await expectLater(lookup(), throwsA(isA<MlsAuthenticationException>()));
    }
    reply.remove('wallet_accounts');
    await expectLater(lookup(), throwsA(isA<MlsAuthenticationException>()));
  });

  for (final signatureLength in [64, 5261]) {
    test('钱包找回后可以提交 $signatureLength 字节的钱包签名登记设备', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final sdk = TestSdkBoundary()..install();
      addTearDown(sdk.dispose);
      final network = testCitizenNetwork;
      final authentication = FakeMlsAuthentication(
        chainId: network.chainId,
        genesisHash: network.genesisHash,
      );
      final identity = authentication.identity;
      final purposes = <String>[];
      final signature = '0x${'ab' * signatureLength}';
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/user/devices');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final purpose = body['purpose'] as String? ?? 'register';
          purposes.add(purpose);
          switch (purpose) {
            case 'lookup_user':
              final proof = jsonDecode(utf8.decode(base64Url.decode(
                base64Url.normalize(request.headers['x-mls-proof']!),
              ))) as Map<String, dynamic>;
              expect(proof['signature'], signature);
              return http.Response(jsonEncode({
                'is_ok': true,
                'user': identity.user.toJson(),
                'account_id': identity.accountId,
                'wallet_accounts': [identity.accountId],
                'real_name_identity': null,
              }), 200);
            case 'device_challenge':
              return http.Response(jsonEncode({
                'nonce_id': '0x${'77' * 32}',
                'expires_at': DateTime.now().millisecondsSinceEpoch + 600000,
              }), 200);
            case 'register':
              expect(body['binding_signature'], signature);
              return http.Response(jsonEncode({
                'is_ok': true,
                'user': identity.user.toJson(),
                'cid_number': identity.cidNumber,
                'device_id': identity.deviceId,
              }), 200);
            default:
              fail('未知设备请求');
          }
        }),
      );
      addTearDown(api.close);
      final binding = (await api.lookupRegisteredWallet(
        network: network,
        accountId: identity.accountId,
        sign: (_, _) async => Uint8List(signatureLength)
          ..fillRange(0, signatureLength, 0xab),
      ))!;
      final registrar = MlsDeviceRegistrar(authentication: authentication, apiClient: api);
      Future<void> register(String walletSignature) => registrar.register(
        user: binding.userIdentity!,
        accountId: binding.accountId,
        signBinding: ({
          required payload,
          required signingMessage,
          required publicKey,
          required issuedAtMillis,
        }) async => walletSignature,
      );

      await expectLater(register('${signature}00'), throwsA(
        isA<MlsAuthenticationException>().having(
          (error) => error.code, 'code', 'device_proof_invalid',
        ),
      ));
      expect(purposes, ['lookup_user', 'device_challenge']);
      purposes.clear();
      await register(signature);
      expect(purposes, ['device_challenge', 'register']);
    });
  }

  test('已有会话的身份下拉把实名回执写回原本机绑定', () async {
    const binding = IdentityBinding(
      genesisHash: testMlsGenesisHash,
      chainId: 'fixture-chain',
      cidNumber: testMlsCidNumber,
      accountId: _accountId,
      walletAccounts: [_accountId],
      realNameIdentity: false,
    );
    final records = _ProofStore();
    records.entries['identity.bindings'] = jsonEncode([
      {...binding.toJson(), 'wallet_accounts': binding.walletAccounts, 'real_name_identity': false},
    ]);
    final security = _recoverySecurity(
      () => fail('身份下拉不登记设备'),
      records: records,
    );
    addTearDown(security.dispose);
    final current = _SessionIdentityCache(localBinding: binding);
    final receipt = <String, dynamic>{
      'user': binding.userIdentity!.toJson(),
      'profile': {
        'cid_number': binding.cidNumber,
        'profile_bio': '',
        'is_followed_by': false,
        'counts': {
          'following': 0,
          'followers': 0,
          'mutual_following': 0,
          'posts': 0,
          'campaigns': 0,
          'videos': 0,
          'articles': 0,
        },
      },
      'real_name_identity': true,
    };
    final api = _SessionApi(deviceMissing: false, profileReceipt: receipt);
    addTearDown(api.close);
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      client: api,
      authentication: FakeMlsAuthentication(),
    );
    expect((await provider.readServiceUser())?.realNameIdentity, true);
    current.localBinding = await security.readIdentityBindingForCid(binding.cidNumber);
    expect(current.localBinding?.realNameIdentity, true);
    expect(current.localBinding?.walletAccounts, binding.walletAccounts);
    receipt['real_name_identity'] = null;
    expect((await provider.readServiceUser())?.realNameIdentity, true);
    expect(security.revision.value, 0);
  });

  group('session', sessionSessionTests);
}

// 验证设备登记、会话恢复及设备绑定金标。 / Verify device registration, session recovery and device binding golden fixtures.

void sessionSessionTests() {
  group('mls_device_registrar_test', suite83);
  group('square_session_selfheal_test', suite93);
  group('device_binding_golden_test', suite114);
}

// 验证换绑同步与未登记设备的一次钱包授权、持久证明和失败恢复。 / Verify the one-time wallet authorization, persistent proof and failure recovery of rebinding and synchronization with unregistered devices.

const _accountId = testMlsAccountId;
const _binding = IdentityBinding(
  genesisHash: testMlsGenesisHash,
  chainId: 'fixture-chain',
  cidNumber: testMlsCidNumber,

  accountId: _accountId,
);

class _SessionApi extends SquareApiClient {
  _SessionApi({required this.deviceMissing, this.beforeReturn, this.profileReceipt});
  final Future<void> Function()? beforeReturn;
  final Map<String, dynamic>? profileReceipt;
  final bool deviceMissing;
  bool registered = false;
  @override
  Future<Map<String, dynamic>> getProtectedJson(
    String path, {
    SquareSession? session,
    int generation = 0,
  }) async {
    final receipt = profileReceipt;
    if (receipt == null) {
      return super.getProtectedJson(path, session: session, generation: generation);
    }
    expect(path, '/user/profiles/${session!.cidNumber}');
    return receipt;
  }

  @override
  Future<SquareSession> ensureSession({
    required String accountId,
    required MlsAuthenticationSource authentication,
    ServiceUserIdentity? expectedUser,
    Future<void> Function(MlsAuthenticationIdentity)? onDeviceNotRegistered,
  }) async {
    final identity = await authentication.readIdentity();
    if (deviceMissing && !registered) {
      if (onDeviceNotRegistered == null) {
        throw const SquareApiException(
          "未登记",
          errorCode: "device_not_registered",
        );
      }
      await onDeviceNotRegistered(identity);
      registered = true;
    }
    await authentication.requireCurrent(identity);
    await beforeReturn?.call();
    return fakeSquareSession(accountId);
  }
}

class _StorageAuthentication extends FakeMlsAuthentication {
  @override
  Future<MlsAuthenticationIdentity> readIdentity() async =>
      throw const MlsException(
        MlsErrorCode.stateMissing,
        'synthetic private detail',
      );
}

class _SessionWalletManager implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
  int registrationCalls = 0;
  Object? registrationFailure;
  @override
  Future<IdentityBinding> identityBindingForAccountId(String accountId) async =>
      _binding;

  @override
  Future<IdentityBinding?> readIdentityBindingForAccountId(
    String accountId,
  ) async => _binding;

  @override
  Future<void> activateIdentityBinding({
    required String genesisHash,
    required String cidNumber,

    String? chainId,
    required String accountId,
    bool notify = true,
    List<String> finalizedAccounts = const [],
  }) async {}

  @override
  Future<void> registerMlsDeviceForBinding(
    IdentityBinding binding, {
    UserRegistrationChain? createUser,
    bool userInitiated = false,
  }) async {
    registrationCalls++;
    if (registrationFailure != null) throw registrationFailure!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionIdentityCache implements CurrentUserContext {
  _SessionIdentityCache({this.localBinding = _binding});
  IdentityBinding? localBinding;
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 7,
      accountIndex: 0,
      accountId: _accountId,
      cc58Address: 'cc58',
      name: '测试账户',
      createdAtMillis: BigInt.one,
      isDefault: true,
    ),
    binding: localBinding,
  );

  @override
  void invalidate() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProofStore implements PublicIdentityRecordStore {
  final entries = <String, String>{};
  bool rejectWrite = false;
  bool failRead = false;
  @override
  Future<String?> read(String key) async {
    if (failRead) throw const FormatException('保护记录格式损坏');
    return entries[key];
  }
  @override
  Future<void> write(String key, String value) async {
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    entries.remove(key);
  }

  @override
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  }) async {
    if (rejectWrite || entries[key] != expected) return false;
    if (next == null) {
      entries.remove(key);
    } else {
      entries[key] = next;
    }
    return true;
  }
}

AccountSecurityService _recoverySecurity(
  VoidCallback onRegistration, {
  _ProofStore? records,
}) =>
    AccountSecurityService(
      getWalletState: () => testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: [(await _SessionIdentityCache().resolve())!.account],
        ),
      ),
      blobStore: records ?? _ProofStore(),
      mlsDeviceRegistrar: ({
        required user,
        required accountId,
        createUser,
        required signBinding,
      }) async => onRegistration(),
      coldMlsDeviceBindingSigner: ({
        required binding,
        required payload,
        required signingMessage,
        required publicKey,
        required issuedAtMillis,
      }) async => fail('测试不发起钱包签名'),
      removeOffbankBalances: (_) async => fail('测试不清理业务数据'),
      clearOffbankBinding: (_) async => fail('测试不清理钱包绑定'),
    );

Map<String, Object> _receipt() => {
  'is_ok': true,
  'cid_number': testMlsCidNumber,
  'user': testMlsUser.toJson(),
  'device_id': testMlsDeviceId,
};

Future<void> _register(
  MlsDeviceRegistrar registrar, {
  DeviceBindingSigner? signer,
}) => registrar.register(
  user: testMlsUser,
  accountId: testMlsAccountId,
  signBinding:
      signer ??
      ({
        required payload,
        required signingMessage,
        required publicKey,
        required issuedAtMillis,
      }) async => '0x${'bb' * 64}',
);

/// 只控制明确的签名取消/失败；不伪造成功签名，也不访问设备钱包或金库。 / Only control clear signature cancellation/failure; do not forge successful signatures, and do not access the device wallet or vault.
class _AttemptWallet extends TestWalletReads {
  _AttemptWallet({
    this.cold = false,
    this.failure = CitizenSdkErrorCode.authenticationCancelled,
  });
  final bool cold;
  final CitizenSdkErrorCode failure;
  int signs = 0;
  Completer<void>? barrier;
  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: [
            CitizenWalletStateAccount(
              signMode: cold
                  ? CitizenWalletSignMode.cold
                  : CitizenWalletSignMode.hot,
              walletIndex: 0,
              accountIndex: cold ? null : 0,
              accountId: _accountId,
              cc58Address: citizenCc58FromAccountId(
                testCitizenNetwork,
                _accountId,
              ),
              name: '合成账户',
              createdAtMillis: BigInt.zero,
              isDefault: true,
            ),
          ],
        ),
      );
  Future<Uint8List> sign(
    String accountId,
    Uint8List payload,
    int action,
    BuildContext? context,
  ) async {
    signs++;
    await barrier?.future;
    throw CitizenSdkException(code: failure, message: '合成签名终态');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不应调用此钱包能力');
}

void suite83() {
  test('已提交MLS身份缺失拒绝换钥，不登记或请求钱包授权', () async {
    final security = _SessionWalletManager();
    final provider = SquareSessionProvider(
      client: _SessionApi(deviceMissing: true),
      accountSecurity: security,
      currentUserContext: _SessionIdentityCache(),
      authentication: _StorageAuthentication(),
    );
    final result = await provider.resolveSession();
    expect(result.errorCode, 'mls_state_missing');
    expect(security.registrationCalls, 0);
    expect(result.message, isNot(contains('synthetic private')));
  });

  test('主动找回已有用户，设备重试不找回，并发请求合并', () async {
    final current = _SessionIdentityCache(localBinding: null);
    var registrations = 0;
    final security = _recoverySecurity(() => registrations++);
    addTearDown(security.dispose);
    final source = FakeMlsAuthentication();
    var lookups = 0;
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      authentication: source,
      client: _SessionApi(deviceMissing: true),
      lookupExistingUser: (_) async {
        lookups++;
        current.localBinding = _binding;
        return _binding;
      },
    );
    final unresolved = await provider.resolveSession();
    expect(unresolved.errorCode, 'identity_local_missing');
    expect(lookups, 0);
    await expectLater(provider.registerCurrentDevice(), throwsA(
      isA<SquareApiException>().having((e) => e.errorCode, '错误码', 'identity_local_missing'),
    ));
    expect(lookups, 0);
    expect(registrations, 0);
    final recovered = await Future.wait([
      provider.readServiceUser(recover: true),
      provider.readServiceUser(recover: true),
    ]);
    expect(recovered.every((binding) => binding?.cidNumber == testMlsCidNumber), true);
    expect(lookups, 1);
    expect((await provider.registerCurrentDevice())?.cidNumber, testMlsCidNumber);
    expect(registrations, 1);
  });

  test('自动准备取消后渲染和前台重试不重复授权，主动重试沿原入口恢复', () async {
    final security = _SessionWalletManager()
      ..registrationFailure = const AccountSecurityException(
        'synthetic cancellation',
        code: 'authenticationCancelled',
      );
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: _SessionIdentityCache(),
      authentication: FakeMlsAuthentication(),
      client: _SessionApi(deviceMissing: true),
    );
    expect(
      (await provider.resolveSession()).errorCode,
      'authenticationCancelled',
    );
    for (var i = 0; i < 3; i++) {
      expect(
        (await provider.resolveSession()).errorCode,
        'authenticationRequired',
      );
    }
    expect(security.registrationCalls, 1);
    security.registrationFailure = null;
    expect(await provider.registerCurrentDevice(), isNotNull);
    expect(security.registrationCalls, 2);
    expect(await provider.ensureSession(), isNotNull);
    expect(security.registrationCalls, 2);
  });

  Future<AccountSecurityService> attemptSecurity(
    _AttemptWallet wallet,
    _ProofStore records, {
    void Function()? onCold,
  }) async {
    final service = AccountSecurityService(
      removeOffbankBalances: (_) async => throw StateError('本测试不清理清算余额'),
      clearOffbankBinding: (_) async => throw StateError('本测试不清理清算行绑定'),
      getWalletState: wallet.getWalletState,
      payloadSigner: wallet.sign,
      blobStore: records,
      mlsDeviceRegistrar:
          ({
            required user,
            required accountId,
            createUser,
            required signBinding,
          }) async {
            await signBinding(
              payload: Uint8List.fromList([1]),
              signingMessage: Uint8List.fromList([2]),
              publicKey: '0x${'ab' * 32}',
              issuedAtMillis: 1,
            );
          },
      coldMlsDeviceBindingSigner:
          ({
            required binding,
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) async {
            onCold?.call();
            throw const AccountSecurityException(
              '合成冷签取消',
              code: 'authenticationCancelled',
            );
          },
    );
    addTearDown(service.dispose);
    await service.activateIdentityBinding(
      genesisHash: _binding.genesisHash,
      chainId: _binding.chainId,
      cidNumber: _binding.cidNumber,

      accountId: _accountId,
    );
    return service;
  }

  test('旧设备尝试不自动重复，用户主动授权可重新申请短期挑战', () async {
    final records = _ProofStore();
    final wallet = _AttemptWallet(failure: CitizenSdkErrorCode.network);
    final service = await attemptSecurity(wallet, records);
    final attempt = 'mls.registration.attempt:${jsonEncode(_binding.toJson())}';
    records.entries[attempt] = 'attempted';
    await expectLater(
      service.registerMlsDeviceForBinding(_binding),
      throwsA(
        isA<AccountSecurityException>().having(
          (e) => e.code,
          'code',
          'authenticationRequired',
        ),
      ),
    );
    expect(wallet.signs, 0);
    await expectLater(
      service.registerMlsDeviceForBinding(_binding, userInitiated: true),
      throwsA(isA<CitizenSdkException>()),
    );
    expect(wallet.signs, 1);
  });

  for (final failure in [
    CitizenSdkErrorCode.authenticationCancelled,
    CitizenSdkErrorCode.cancelled,
    CitizenSdkErrorCode.network,
    CitizenSdkErrorCode.integrity,
  ]) {
    test('首次设备授权$failure：只有明确取消才能再次主动授权', () async {
      final records = _ProofStore(), wallet = _AttemptWallet(failure: failure);
      final service = await attemptSecurity(wallet, records);
      final cancelled =
          failure == CitizenSdkErrorCode.authenticationCancelled ||
          failure == CitizenSdkErrorCode.cancelled;
      await expectLater(
        service.registerMlsDeviceForBinding(_binding),
        throwsA(isA<CitizenSdkException>()),
      );
      final attempts = records.entries.keys.where(
        (key) => key.startsWith('mls.registration.attempt:'),
      );
      expect(attempts.length, cancelled ? 0 : 1);
      await expectLater(
        service.registerMlsDeviceForBinding(_binding),
        cancelled
            ? throwsA(isA<CitizenSdkException>())
            : throwsA(
                isA<AccountSecurityException>().having(
                  (e) => e.code,
                  'code',
                  'authenticationRequired',
                ),
              ),
      );
      expect(wallet.signs, cancelled ? 2 : 1);
      expect(records.entries.containsKey('identity.bindings'), isTrue);
    });
  }

  test('冷签明确取消可再次主动授权，不触发热签或删除公开绑定', () async {
    final records = _ProofStore(), wallet = _AttemptWallet(cold: true);
    var calls = 0;
    final service = await attemptSecurity(
      wallet,
      records,
      onCold: () => calls++,
    );
    for (var i = 0; i < 2; i++) {
      await expectLater(
        service.registerMlsDeviceForBinding(_binding),
        throwsA(
          isA<AccountSecurityException>().having(
            (e) => e.code,
            'code',
            'authenticationCancelled',
          ),
        ),
      );
    }
    expect(calls, 2);
    expect(wallet.signs, 0);
    expect(
      records.entries.keys.where(
        (key) => key.startsWith('mls.registration.attempt:'),
      ),
      isEmpty,
    );
    expect(records.entries.containsKey('identity.bindings'), isTrue);
  });

  test('同绑定并发授权共用一次，取消结束后才允许下一次用户动作', () async {
    final records = _ProofStore(),
        wallet = _AttemptWallet()..barrier = Completer<void>();
    final service = await attemptSecurity(wallet, records);
    final first = service.registerMlsDeviceForBinding(_binding);
    final second = service.registerMlsDeviceForBinding(_binding);
    expect(identical(first, second), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(wallet.signs, 1);
    final checks = Future.wait([
      expectLater(first, throwsA(isA<CitizenSdkException>())),
      expectLater(second, throwsA(isA<CitizenSdkException>())),
    ]);
    wallet.barrier!.complete();
    await checks;
    wallet.barrier = null;
    await expectLater(
      service.registerMlsDeviceForBinding(_binding),
      throwsA(isA<CitizenSdkException>()),
    );
    expect(wallet.signs, 2);
  });

  TestCitizenSdkHarness();
  test('本机绑定缺失为未知，不读MLS或代办链恢复/登记', () async {
    final source = FakeMlsAuthentication();
    final wallet = _SessionWalletManager();
    final provider = SquareSessionProvider(
      client: _SessionApi(deviceMissing: true),
      accountSecurity: wallet,
      authentication: source,
      currentUserContext: _SessionIdentityCache(localBinding: null),
    );
    await expectLater(
      provider.ensureSession(),
      throwsA(
        isA<SquareApiException>().having(
          (error) => error.errorCode,
          'errorCode',
          'identity_local_missing',
        ),
      ),
    );
    expect(source.identityCalls, 0);
    expect(source.proofCalls, 0);
    expect(wallet.registrationCalls, 0);
  });

  test("普通会话未登记自动准备，已登记会话不再钱包授权", () async {
    final existingWallet = _SessionWalletManager();
    final existing = SquareSessionProvider(
      client: _SessionApi(deviceMissing: false),
      accountSecurity: existingWallet,
      authentication: FakeMlsAuthentication(),
      currentUserContext: _SessionIdentityCache(),
    );
    expect(await existing.ensureSession(), isNotNull);
    expect(await existing.registerCurrentDevice(), isNotNull);
    expect(existingWallet.registrationCalls, 0);
    final missingWallet = _SessionWalletManager();
    final missing = SquareSessionProvider(
      client: _SessionApi(deviceMissing: true),
      accountSecurity: missingWallet,
      authentication: FakeMlsAuthentication(),
      currentUserContext: _SessionIdentityCache(),
    );
    // 普通页面、刷新及精确账户入口共用自动准备；只登记一次。 / Ordinary page, refresh and precise account entrance share automatic preparation; only register once.
    for (final ordinary in [
      missing.ensureSession,
      missing.refreshSession,
      () => missing.ensureSessionForAccountId(_accountId),
    ]) {
      expect(await ordinary(), isNotNull);
      expect(missingWallet.registrationCalls, 1);
    }
    expect(await missing.registerCurrentDevice(), isNotNull);
    expect(await missing.ensureSession(), isNotNull);
    expect(missingWallet.registrationCalls, 1);
  });

  test('普通握手期间本机代次改变拒绝迟到会话，目标账户不符不读MLS', () async {
    final wallet = _SessionWalletManager(), source = FakeMlsAuthentication();
    final api = _SessionApi(
      deviceMissing: false,
      beforeReturn: () async {
        wallet.revision.value++;
      },
    );
    final provider = SquareSessionProvider(
      client: api,
      accountSecurity: wallet,
      authentication: source,
      currentUserContext: _SessionIdentityCache(),
    );
    await expectLater(
      provider.ensureSessionForAccountId('0x${'ef' * 32}'),
      throwsA(isA<AccountSecurityException>()),
    );
    expect(source.identityCalls, 0);
    await expectLater(
      provider.ensureSession(),
      throwsA(
        isA<AccountSecurityException>().having(
          (e) => e.code,
          '代次',
          'identityChanged',
        ),
      ),
    );
    expect(wallet.registrationCalls, 0);
  });

  test('并发登记共用一次挑战和钱包授权，挑战与实际请求各自签名', () async {
    final source = FakeMlsAuthentication();
    final bodies = <Map<String, dynamic>>[];
    final nonce = '0x${'77' * 32}';
    final expiresAt = DateTime.now().millisecondsSinceEpoch + 45000;
    var prompts = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.headers['x-mls-proof'], isNotEmpty);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        bodies.add(body);
        return http.Response(
          jsonEncode(
            body['purpose'] == 'device_challenge'
                ? {'nonce_id': nonce, 'expires_at': expiresAt}
                : _receipt(),
          ),
          200,
        );
      }),
    );
    addTearDown(api.close);
    final registrar = MlsDeviceRegistrar(
      authentication: source,
      apiClient: api,
    );
    Future<String> signer({
      required payload,
      required signingMessage,
      required publicKey,
      required issuedAtMillis,
    }) async {
      prompts++;
      expect(publicKey, source.identity.publicKey);
      expect(signingMessage, hasLength(32));
      return '0x${'bb' * 64}';
    }

    await Future.wait([
      _register(registrar, signer: signer),
      _register(registrar, signer: signer),
    ]);
    expect(prompts, 1);
    expect(bodies, hasLength(2));
    expect(bodies.last, {
      'account_id': source.identity.accountId,
      'public_key': source.identity.publicKey,
      'nonce_id': nonce,
      'expires_at': expiresAt,
      'binding_signature': '0x${'bb' * 64}',
    });
    expect(source.proofCalls, 2);
  });

  for (final (offset, code) in [
    (-1000, 'stale_device_binding'),
    (601000, 'invalid_device_challenge'),
  ]) {
    test('登记挑战非法时保留 $code 且不请求钱包签名', () async {
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((request) async {
          expect(request.body, '{"purpose":"device_challenge"}');
          return http.Response(jsonEncode({
            'nonce_id': '0x${'77' * 32}',
            'expires_at': DateTime.now().millisecondsSinceEpoch + offset,
          }), 200);
        }),
      );
      addTearDown(api.close);
      try {
        await _register(
          MlsDeviceRegistrar(
            authentication: FakeMlsAuthentication(),
            apiClient: api,
          ),
          signer: ({
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) async => fail('非法挑战不能请求钱包签名'),
        );
        fail('非法挑战必须失败');
      } on MlsAuthenticationException catch (error) {
        expect(error.code, code);
        final resolution = SquareSessionResolution.fromError(error);
        expect(resolution.errorCode, code);
        expect(resolution.stage, SquareApiStage.registration);
      }
    });
  }

  test('普通 MLS 请求证明仍限制为 300 秒', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(() => MlsAuthenticationRequest.validateExpiry(now + 300000), returnsNormally);
    expect(() => MlsAuthenticationRequest.validateExpiry(now + 301000), throwsArgumentError);
  });
}

// 验证会话错误准确分类、首次设备登记和取消不触发重复授权。 / Verify the accurate classification of session errors, the first device registration and cancellation do not trigger duplicate authorization.

/// 只有明确未登记才编排一次登记；签名失败绝不触发钱包或重建MLS身份。 / Only when it is clear that it is not registered will be arranged once; signature failure will never trigger the wallet or rebuild the MLS identity.
void suite93() {
  test('通讯录首次会话和重建遇未登记都不请求钱包签名', () async {
    final security = _DiagnosticSecurity();
    final source = FakeMlsAuthentication();
    var requests = 0;
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests++;
        return http.Response(
          jsonEncode({'error_code': 'device_not_registered'}),
          403,
        );
      }),
    );
    addTearDown(client.close);
    addTearDown(security.revision.dispose);
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: _DiagnosticCurrent(),
      client: client,
      authentication: source,
    );
    final needsAuthorization = throwsA(
      isA<AccountSecurityException>().having(
        (e) => e.code,
        'code',
        'authenticationRequired',
      ),
    );
    await expectLater(provider.ensureContactSession(), needsAuthorization);
    await expectLater(provider.refreshContactSession(), needsAuthorization);
    expect(security.deviceRegistrations, 0);
    expect(security.unexpected, isEmpty);
    expect(requests, 2);
  });

  test('服务端公共RPC限额是固定可重试分类，不显示原始正文', () {
    final result = SquareSessionResolution.fromError(
      const SquareApiException(
        '合成私有服务正文',
        statusCode: 429,
        errorCode: 'chain_rpc_budget_exceeded',
        stage: SquareApiStage.registration,
      ),
    );
    expect(result.status, SquareSessionStatus.serviceUnavailable);
    expect(result.errorCode, 'chain_rpc_budget_exceeded');
    expect(result.message, '公共链查询次数已达服务端限额，请稍后重试');
  });
  _preparationDiagnosticsTests();
  _chatAccessSessionTests();
  test('普通会话和聊天都不会隐式恢复本机身份', () async {
    final current = _DiagnosticCurrent()..hasBinding = false;
    var registrations = 0;
    final security = _recoverySecurity(() => registrations++);
    addTearDown(security.dispose);
    var recoveryReads = 0;
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((_) async => fail('本机无绑定时不请求服务')),
    );
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      lookupExistingUser: (_) async {
        recoveryReads++;
        return null;
      },
      client: client,
    );
    final missing = isA<SquareApiException>().having(
      (error) => error.errorCode,
      'errorCode',
      'identity_local_missing',
    );
    await expectLater(provider.ensureChatSession(), throwsA(missing));
    await expectLater(
      provider.requestChatAccess(
        deviceId: testMlsDeviceId,
        expectedUser: testMlsUser,
        expectedAccountId: testMlsAccountId,
      ),
      throwsA(missing),
    );
    expect(recoveryReads, 0);
    await expectLater(
      provider.ensureSession(),
      throwsA(isA<SquareApiException>()),
    );
    expect(recoveryReads, 0);
    await expectLater(provider.registerCurrentDevice(), throwsA(missing));
    expect(recoveryReads, 0);
    expect(registrations, 0);
  });
  test('明确取消保留取消分类，不变成服务故障或再次注册', () {
    for (final error in <Object>[
      const CitizenSdkException(
        code: CitizenSdkErrorCode.authenticationCancelled,
        message: 'synthetic detail',
      ),
      const AccountSecurityException(
        'synthetic detail',
        code: 'authenticationCancelled',
      ),
    ]) {
      final result = SquareSessionResolution.fromError(error);
      expect(result.errorCode, 'authenticationCancelled');
      expect(result.message, '设备授权已取消，可再次主动发起');
    }
  });
  test('MLS本地错误保留固定阶段及中文，不冒充网络或泄露技术文本', () {
    for (final code in [
      MlsErrorCode.directoryInvalid,
      MlsErrorCode.directoryUnavailable,
      MlsErrorCode.stateMissing,
      MlsErrorCode.storageReadFailed,
    ]) {
      final error = MlsException(code, 'synthetic-private-path');
      final result = SquareSessionResolution.fromError(error);
      expect(result.status, SquareSessionStatus.deviceUnavailable);
      expect(result.stage, SquareApiStage.identity);
      expect(result.errorCode, 'mls_${error.diagnosticCode}');
      expect(result.message, error.userMessage);
      expect(result.message, isNot(contains('synthetic-private-path')));
    }
    expect(
      SquareSessionResolution.fromError(
        StateError('synthetic internal error'),
      ).status,
      SquareSessionStatus.serviceUnavailable,
    );
  });
  test('未知、已核实未注册和设备未登记保持不同状态及固定提示', () {
    const cases = {
      'identity_local_missing': SquareSessionStatus.identityUnavailable,
      'identity_unregistered': SquareSessionStatus.identityUnbound,
      'device_not_registered': SquareSessionStatus.deviceUnavailable,
    };
    for (final entry in cases.entries) {
      final result = SquareSessionResolution.fromError(
        SquareApiException(
          '不应进入提示的原始正文',
          errorCode: entry.key,
          stage: SquareApiStage.identity,
        ),
      );
      expect(result.status, entry.value);
      expect(result.message, isNot(contains('恢复服务')));
      expect(result.message, isNot(contains('原始正文')));
    }
  });
  // 真实HTTP解码与会话分类联测：未知状态及损坏响应不能伪装成MLS设备故障。 / Real HTTP decoding and session classification joint test: unknown status and damaged response cannot be disguised as MLS device failure.
  for (final status in [200, 404, 429, 503]) {
    test('挑战非JSON响应$status保留阶段，分类为服务失败', () async {
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((_) async => http.Response('not-json', status)),
      );
      addTearDown(client.close);
      try {
        await client.ensureSession(
          accountId: testMlsAccountId,
          authentication: FakeMlsAuthentication(),
        );
        fail('损坏响应必须失败');
      } on SquareApiException catch (error) {
        final failure = SquareSessionResolution.fromError(error);
        expect(failure.status, SquareSessionStatus.serviceUnavailable);
        expect(failure.statusCode, status);
        expect(failure.stage, SquareApiStage.session);
        expect(failure.errorCode, isNull);
      }
    });
  }
  for (final error in [
    const SocketException('合成网络故障'),
    TimeoutException('合成超时'),
    http.ClientException('合成传输失败'),
  ]) {
    test('挑战传输${error.runtimeType}保留网络分类与阶段', () async {
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((_) async => throw error),
      );
      addTearDown(client.close);
      try {
        await client.ensureSession(
          accountId: testMlsAccountId,
          authentication: FakeMlsAuthentication(),
        );
        fail('传输失败必须拒绝');
      } on SquareApiException catch (failure) {
        final resolution = SquareSessionResolution.fromError(failure);
        expect(resolution.status, SquareSessionStatus.networkUnavailable);
        expect(resolution.stage, SquareApiStage.session);
        expect(resolution.errorCode, 'network_unavailable');
      }
    });
  }
  test('绑定改变、未登记和未知错误不混用，未知消息不进入诊断', () {
    expect(
      SquareSessionResolution.fromError(
        const SquareApiException(
          '合成',
          errorCode: 'cid_binding_changed',
          statusCode: 401,
        ),
      ).status,
      SquareSessionStatus.identityChanged,
    );
    expect(
      SquareSessionResolution.fromError(
        const SquareApiException(
          '合成',
          errorCode: 'device_not_registered',
          statusCode: 401,
        ),
      ).status,
      SquareSessionStatus.deviceUnavailable,
    );
    final failure = SquareSessionResolution.fromError(
      const SquareApiException(
        '不应持久保存的合成正文',
        errorCode: 'unrecognized_fixture',
        statusCode: 400,
      ),
    );
    expect(failure.status, SquareSessionStatus.serviceUnavailable);
    expect(failure.errorCode, isNull);
    expect(failure.message, isNot(contains('合成正文')));
  });
  // 与CitizenServe现行错误码联测：限流与配置故障属于服务，真人验证拒绝属于认证。 / Joint test with the current error code of CitizenServe: flow limitation and configuration failure belong to the service, and the rejection of real-life verification belongs to certification.
  for (final entry in {
    'request_rate_exceeded': (429, SquareSessionStatus.serviceUnavailable),
    'cid_not_bound': (409, SquareSessionStatus.identityUnavailable),
    'invalid_binding_signature': (401, SquareSessionStatus.deviceUnavailable),
  }.entries) {
    test('真实HTTP错误码${entry.key}保留类别、状态与阶段', () async {
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({'error_code': entry.key, 'message': '不应进入诊断的合成服务正文'}),
            entry.value.$1,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      addTearDown(client.close);
      try {
        await client.ensureSession(
          accountId: testMlsAccountId,
          authentication: FakeMlsAuthentication(),
        );
        fail('错误响应必须拒绝');
      } on SquareApiException catch (error) {
        final failure = SquareSessionResolution.fromError(error);
        expect(failure.status, entry.value.$2);
        expect(failure.statusCode, entry.value.$1);
        expect(failure.errorCode, entry.key);
        expect(failure.stage, SquareApiStage.session);
        expect(failure.message, isNot(contains('合成服务正文')));
      }
    });
  }
  test('缺绑定事实保持身份同步失败，不伪装为断网', () {
    final failure = SquareSessionResolution.fromError(
      const SquareApiException(
        '合成拒绝',
        errorCode: 'cid_not_bound',
        stage: SquareApiStage.registration,
      ),
    );
    expect(failure.status, SquareSessionStatus.identityUnavailable);
    expect(failure.statusCode, isNull);
    expect(failure.stage, SquareApiStage.registration);
    expect(failure.message, SquareSessionStatus.identityUnavailable.message);
  });
  for (final error in [
    'invalid_mls_signature',
    'invalid_mls_proof',
    'cid_not_bound',
  ]) {
    test('$error原样拒绝，不登记或重试', () async {
      var registerCalls = 0;
      var sessionCalls = 0;
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          sessionCalls++;
          return http.Response(
            jsonEncode({'error_code': error, 'message': '拒绝'}),
            401,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.ensureSession(
          accountId: testMlsAccountId,
          authentication: FakeMlsAuthentication(),
          onDeviceNotRegistered: (_) async {
            registerCalls++;
          },
        ),
        throwsA(
          isA<SquareApiException>().having((e) => e.errorCode, '错误码', error),
        ),
      );
      expect(registerCalls, 0);
      expect(sessionCalls, 1);
    });
  }
  for (final code in ['device_not_registered', 'cid_binding_changed']) {
    for (final success in [true, false]) {
      test('$code 只登记一次；重试${success ? "成功" : "仍失败"}', () async {
        var registerCalls = 0;
        var sessionCalls = 0;
        final source = FakeMlsAuthentication();
        final client = SquareApiClient(
          baseUrl: 'https://worker.test/api/citizenserve',
          httpClient: MockClient((request) async {
            sessionCalls++;
            if (sessionCalls == 1 || !success) {
              return http.Response(
                jsonEncode({'error_code': code, 'message': '未登记'}),
                401,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(jsonEncode(fakeMlsSession()), 200);
          }),
        );
        addTearDown(client.close);
        final pending = client.ensureSession(
          accountId: testMlsAccountId,
          authentication: source,
          expectedUser: (await source.readIdentity()).user,
          onDeviceNotRegistered: (identity) async {
            expect(identity.cidNumber, testMlsCidNumber);
            expect(identity.deviceId, testMlsDeviceId);
            registerCalls++;
          },
        );
        if (success) {
          expect((await pending).deviceId, testMlsDeviceId);
        } else {
          await expectLater(
            pending,
            throwsA(
              isA<SquareApiException>().having((e) => e.errorCode, '错误码', code),
            ),
          );
        }
        expect(registerCalls, 1);
        expect(sessionCalls, 2);
        expect(source.proofCalls, 2);
      });
    }
  }
  for (final change in ['授权前切换', '授权后切换', '缺少预期用户']) {
    test('绑定变化 $change 不给其他账户签发会话', () async {
      final source = FakeMlsAuthentication();
      var requests = 0;
      var registrations = 0;
      void switchUser() {
        source.identity = FakeMlsAuthentication(
          accountId: '0x${'ef' * 32}',
        ).identity;
      }

      final api = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          requests++;
          if (change == '授权前切换') switchUser();
          return http.Response('{"error_code":"cid_binding_changed"}', 401);
        }),
      );
      addTearDown(api.close);
      await expectLater(
        api.ensureSession(
          accountId: testMlsAccountId,
          authentication: source,
          expectedUser: change == '缺少预期用户' ? null : source.identity.user,
          onDeviceNotRegistered: (_) async {
            registrations++;
            switchUser();
          },
        ),
        throwsA(
          change == '缺少预期用户'
              ? isA<SquareApiException>().having(
                  (e) => e.errorCode,
                  '拒绝原因',
                  'cid_binding_changed',
                )
              : isA<MlsAuthenticationException>().having(
                  (e) => e.code,
                  '拒绝原因',
                  'identityChanged',
                ),
        ),
      );
      expect(registrations, change == '授权后切换' ? 1 : 0);
      expect(requests, 1);
    });
  }

  for (final status in [400, 403, 409, 503]) {
    test('HTTP $status 携带绑定变化码不触发钱包登记', () async {
      final source = FakeMlsAuthentication();
      var calls = 0;
      final api = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          calls++;
          return http.Response('{"error_code":"cid_binding_changed"}', status);
        }),
      );
      addTearDown(api.close);
      await expectLater(
        api.ensureSession(
          accountId: testMlsAccountId,
          authentication: source,
          expectedUser: (await source.readIdentity()).user,
          onDeviceNotRegistered: (_) async => fail('错误状态不得触发登记'),
        ),
        throwsA(isA<SquareApiException>()),
      );
      expect(calls, 1);
    });
  }
}

class _UnusedChatSecurity implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);

  _UnusedChatSecurity() {
    addTearDown(revision.dispose);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected security operation');
}

class _UnusedChatCurrent implements CurrentUserContext {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('late result must be rejected first');
}

class _ChatSessionFixture extends SquareSessionProvider {
  _ChatSessionFixture(
    SquareApiClient client,
    FakeMlsAuthentication source,
    this.session, {
    AccountSecurityService? security,
    CurrentUserContext? current,
  }) : super(
        accountSecurity: security ?? _UnusedChatSecurity(),
        currentUserContext: current ?? _UnusedChatCurrent(),
        // 与本用例冻结的已注册会话一致，仍由原断言验证迟到许可被拒绝。 / Consistent with the registered session frozen in this use case, the late license is still rejected by the original assertions verification.
        client: client,
        authentication: source,
      );
  SquareSession session;
  @override
  Future<SquareSession?> ensureChatSession() async => session;
}

void _chatAccessSessionTests() {
  test('热恢复复用有效内存许可，会话或绑定变化和拒绝后重新签发', () async {
    final source = FakeMlsAuthentication();
    final security = _UnusedChatSecurity();
    final user = (await source.readIdentity()).user;
    SquareSession session(String token) => SquareSession(
      sessionToken: token,
      userIdentity: user,
      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 900000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    var requests = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api/citizenserve/chat/access');
        requests++;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        final now = DateTime.now().millisecondsSinceEpoch;
        return http.Response(jsonEncode({
          'is_ok': true,
          'realtime_url': 'wss://square.test/api/citizenserve/chat/realtime',
          'access_token': 'fixture-permit-$requests',
          'expires_at': now + 300000,
          'recheck_at': now + 60000,
        }), 200);
      }),
    );
    addTearDown(api.close);
    final provider = _ChatSessionFixture(
      api, source, session('fixture-session-1'),
      security: security,
      current: _DiagnosticCurrent(),
    );
    Future<CitizenServeChatAccess> issue() => provider.requestChatAccess(
      deviceId: testMlsDeviceId,
      expectedUser: user,
      expectedAccountId: testMlsAccountId,
    );
    final timer = Stopwatch()..start();
    final first = await issue();
    final issueUs = timer.elapsedMicroseconds;
    timer.reset();
    expect(await issue(), same(first));
    final resumeUs = timer.elapsedMicroseconds;
    expect(requests, 1);
    provider.rejectChatAccess('earlier-permit');
    expect(await issue(), same(first));
    provider.rejectChatAccess(first.accessToken);
    final replacement = await issue();
    expect(replacement, isNot(same(first)));
    provider.rejectChatAccess(first.accessToken);
    expect(await issue(), same(replacement));
    expect(requests, 2);

    security.revision.value++;
    final rebound = await issue();
    expect(rebound, isNot(same(replacement)));
    expect(requests, 3);
    provider.session = session('fixture-session-2');
    expect(await issue(), isNot(same(rebound)));
    expect(requests, 4);
    provider.invalidateAccount(testMlsAccountId);
    await issue();
    expect(requests, 5);
    debugPrintSynchronously(
      'chat_access_resume first_http=200 warm_http_requests=0 issue_us=$issueUs '
      'reuse_us=$resumeUs rejected_permit_refetch=1 total_http=$requests',
    );
  });

  test('热恢复拒绝其他设备和进入提前续期窗口的许可', () async {
    final source = FakeMlsAuthentication();
    const lifetime = 61000;
    var requests = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        requests++;
        return http.Response(jsonEncode({
          'is_ok': true,
          'realtime_url': 'wss://square.test/api/citizenserve/chat/realtime',
          'access_token': 'fixture-permit-$requests',
          'expires_at': now + lifetime,
          'recheck_at': now + 60000,
        }), 200);
      }),
    );
    addTearDown(api.close);
    final user = (await source.readIdentity()).user;
    final provider = _ChatSessionFixture(api, source, SquareSession(
      sessionToken: 'fixture-session',
      userIdentity: user,
      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 900000,
      authenticateRequest: fakeMlsRequestHeaders,
    ), current: _DiagnosticCurrent());
    Future<CitizenServeChatAccess> issue(String device) => provider.requestChatAccess(
      deviceId: device, expectedUser: user, expectedAccountId: testMlsAccountId,
    );
    final first = await issue(testMlsDeviceId);
    await expectLater(issue('b' * 64), throwsA(isA<MlsAuthenticationException>()
        .having((error) => error.code, '首错', 'identityChanged')));
    expect(requests, 1);
    await Future<void>.delayed(const Duration(milliseconds: lifetime - 60000));
    expect(await issue(testMlsDeviceId), isNot(same(first)));
    expect(requests, 2);
  });

  for (final change in ['binding', 'revocation']) {
    test('聊天许可返回前$change发生，冻结会话拒绝迟到结果', () async {
      final source = FakeMlsAuthentication();
      var revoked = false;
      final session = SquareSession(
        sessionToken: 'ordinary',
        userIdentity: ServiceUserIdentity(
          cidNumber: testMlsCidNumber,
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),

        accountId: testMlsAccountId,
        deviceId: testMlsDeviceId,
        expiresAt: 4102444800000,
        authenticateRequest: fakeMlsRequestHeaders,
        requireCurrent: () async {
          if (revoked) {
            throw const MlsAuthenticationException(
              'synthetic revoked session',
              code: 'identityChanged',
            );
          }
        },
      );
      final api = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((_) async {
          if (change == 'binding') {
            source.identity = const MlsAuthenticationIdentity(
              user: ServiceUserIdentity(
                cidNumber: testMlsCidNumber,
                chainId: 'other-chain',
                genesisHash: testMlsGenesisHash,
              ),
              accountId: testMlsAccountId,
              deviceId: testMlsDeviceId,
              publicKey: '0x$testMlsDeviceId',
            );
          } else {
            revoked = true;
          }
          final now = DateTime.now().millisecondsSinceEpoch;
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'realtime_url': 'wss://worker.test/api/citizenserve/chat/realtime',
              'access_token': 'opaque',
              'expires_at': now + 300000,
              'recheck_at': now + 120000,
            }),
            200,
          );
        }),
      );
      addTearDown(api.close);
      final provider = _ChatSessionFixture(api, source, session);
      await expectLater(
        provider.requestChatAccess(
          deviceId: testMlsDeviceId,
          expectedUser: testMlsUser,
          expectedAccountId: testMlsAccountId,
        ),
        throwsA(
          isA<MlsAuthenticationException>().having(
            (e) => e.code,
            'code',
            'identityChanged',
          ),
        ),
      );
    });
  }
}

// 只模拟本机公民号绑定；任何额外身份操作都立即失败。 / Only simulate the binding of the local citizen number; any additional identity operation will fail immediately.
class _DiagnosticCurrent implements CurrentUserContext {
  Object? failure;
  bool hasBinding = true;
  final _sessionBinding = const IdentityBinding(
    chainId: 'fixture-chain',
    genesisHash: testMlsGenesisHash,
    cidNumber: testMlsCidNumber,

    accountId: testMlsAccountId,
  );
  @override
  Future<CurrentUser?> resolve() async {
    if (failure != null) throw failure!;
    return CurrentUser(
      account: CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.hot,
        walletIndex: 7,
        accountIndex: 0,
        accountId: testMlsAccountId,
        cc58Address: 'synthetic-public-address',
        name: '合成账户',
        createdAtMillis: BigInt.one,
        isDefault: true,
      ),
      binding: hasBinding ? _sessionBinding : null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected identity operation');
}

class _DiagnosticSecurity implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
  int deviceRegistrations = 0;
  final unexpected = <Symbol>[];
  @override
  Future<void> registerMlsDeviceForBinding(
    IdentityBinding binding, {
    UserRegistrationChain? createUser,
    bool userInitiated = false,
  }) async {
    deviceRegistrations++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpected.add(invocation.memberName);
    throw StateError('unexpected security operation');
  }
}

void _preparationDiagnosticsTests() {
  for (final code in ['cid_not_bound', 'device_not_registered']) {
    test('已有CID的$code仅明确设备未登记恢复一次且不进入注册或真人验证', () async {
      final security = _DiagnosticSecurity(), current = _DiagnosticCurrent();
      final source = FakeMlsAuthentication(), lines = <String>[];
      var sessions = 0;
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/user/sessions');
          sessions++;
          return http.Response(
            jsonEncode({
              'error_code': code,
              'message': 'synthetic-private-preparation',
            }),
            403,
          );
        }),
      );
      addTearDown(client.close);
      addTearDown(security.revision.dispose);
      final provider = SquareSessionProvider(
        accountSecurity: security,
        currentUserContext: current,
        client: client,
        authentication: source,
      );
      await runZoned(
        () async {
          final result = await provider.resolveSession();
          expect(
            result.status,
            code == 'cid_not_bound'
                ? SquareSessionStatus.identityUnavailable
                : SquareSessionStatus.deviceUnavailable,
          );
          expect(result.errorCode, code);
          expect(result.stage, SquareApiStage.session);
          expect(result.statusCode, 403);
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      final attempts = code == 'device_not_registered' ? 2 : 1;
      expect(security.deviceRegistrations, attempts - 1);
      expect(
        security.unexpected,
        isEmpty,
      ); // 零CID注册、零Turnstile、零其它钱包操作。 / Zero CID registration, zero Turnstile, zero other wallet operations.
      expect(sessions, attempts);
      expect(source.proofCalls, attempts);
      expect(
        lines,
        List.filled(
          attempts,
          '[CitizenFailure] stage=session http=403 code=$code',
        ),
      );
    });
  }
  for (final error in <Object>[
    const FormatException('synthetic-private-preparation'),
    StateError('synthetic-private-preparation'),
    const SocketException('synthetic-private-preparation'),
    const MlsException(
      MlsErrorCode.stateMissing,
      'synthetic-private-preparation',
    ),
  ]) {
    test('本地准备${error.runtimeType}保留原异常及安全分类且零网络', () async {
      final current = _DiagnosticCurrent()..failure = error;
      final lines = <String>[];
      var requests = 0;
      final client = SquareApiClient(
        httpClient: MockClient((_) async {
          requests++;
          throw StateError('must not request');
        }),
      );
      addTearDown(client.close);
      final provider = SquareSessionProvider(
        accountSecurity: _UnusedChatSecurity(),
        currentUserContext: current,
        client: client,
        authentication: FakeMlsAuthentication(),
      );
      await runZoned(
        () async {
          await expectLater(provider.ensureSession(), throwsA(same(error)));
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      final (stage, code) = switch (error) {
        FormatException() => ('prepare', 'format'),
        StateError() => ('prepare', 'state'),
        SocketException() => ('request', 'network_unavailable'),
        _ => ('identity', 'mls_state_missing'),
      };
      expect(requests, 0);
      expect(lines, ['[CitizenFailure] stage=$stage http=none code=$code']);
      expect(lines.join(), isNot(contains('synthetic-private-preparation')));
    });
  }
  test('已有CID在会话返回前切换代次，拒绝迟到结果且不登记或再次认证', () async {
    final security = _DiagnosticSecurity(), current = _DiagnosticCurrent();
    final reached = Completer<void>(), response = Completer<http.Response>();
    var sessions = 0;
    final source = FakeMlsAuthentication();
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        sessions++;
        reached.complete();
        return response.future;
      }),
    );
    addTearDown(client.close);
    addTearDown(security.revision.dispose);
    final provider = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      client: client,
      authentication: source,
    );
    final pending = provider.resolveSession();
    await reached.future;
    security.revision.value++;
    response.complete(http.Response(jsonEncode(fakeMlsSession()), 200));
    expect((await pending).status, SquareSessionStatus.identityChanged);
    expect(security.deviceRegistrations, 0);
    expect(security.unexpected, isEmpty);
    expect(sessions, 1);
    expect(source.proofCalls, 1);
  });
}

// 以跨语言向量核对MLS设备登记SCALE和GMB操作域。 / Check the MLS device registration SCALE and GMB operating domains with cross-language vectors.

const _bindingAccountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _cidNumber = 'CN220-CTZN2-198805200-2026';
final String _publicKey = '0x${'ab' * 32}';

void suite114() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  test('0x1C 登记金标覆盖登记链、一次性挑战及换绑回执', () async {
    Future<String> digest(AppBindingReceipt? receipt) async {
      final payload = await encodeMlsDeviceBindingPayload(
        user: ServiceUserIdentity(
          cidNumber: _cidNumber,
          chainId: 'fixture-one',
          genesisHash: '0x${'22' * 32}',
        ),
        accountId: _bindingAccountId,
        publicKey: _publicKey,
        serviceOrigin: 'https://registration.example.test',
        nonceId: '0x${'77' * 32}',
        expiresAt: 1700000000000,
        bindingTransaction: receipt,
      );
      return bytesToHex(
        await CitizenSdk.encodePayload(
          CitizenSigningPayload.message(
            opTag: kOpSignMlsDeviceBind,
            scalePayload: payload,
          ),
        ),
      );
    }

    expect(
      await digest(null),
      'd1ee9567c83a176aacc5fbb905697e5fd4b4ee32eb127257769bcda09120851c',
    );
    expect(
      await digest((
        txHash: '0x${'31' * 32}',
        blockHash: '0x${'32' * 32}',
        signer: '0x${'33' * 32}',
      )),
      'dc6e46059ff9edf851b024155432da0f857c69a0186c750d672570be97e6cccc',
    );
  });
}

void _chatAccessTests() {
  const session = SquareSession(
    sessionToken: 'ordinary',
    userIdentity: ServiceUserIdentity(
      cidNumber: testMlsCidNumber,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),

    accountId: testMlsAccountId,
    deviceId: testMlsDeviceId,
    expiresAt: 4102444800000,
    authenticateRequest: fakeMlsRequestHeaders,
  );
  Map<String, Object> receipt() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return {
      'is_ok': true,
      'realtime_url': 'wss://square.test/api/citizenserve/chat/realtime',
      'access_token': 'opaque-token',
      'expires_at': now + 300000,
      'recheck_at': now + 120000,
    };
  }

  test('聊天许可精确签POST空正文，完整WSS同origin且实际请求禁止重定向', () async {
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/citizenserve/chat/access');
        expect(request.body, '{}');
        expect(request.followRedirects, isFalse);
        expect(request.headers['authorization'], 'Bearer ordinary');
        expect(
          request.headers.keys.any((name) => name.startsWith('x-mls-')),
          isTrue,
        );
        return http.Response(jsonEncode(receipt()), 200);
      }),
    );
    addTearDown(api.close);
    final access = await api.fetchChatAccess(
      session: session,
      deviceId: testMlsDeviceId,
    );
    expect(
      access.realtimeUrl.toString(),
      'wss://square.test/api/citizenserve/chat/realtime',
    );
    expect(access.accessToken, 'opaque-token');
    expect(AppLog.recentChatTiming(), contains(matches(
      'stage=connection_chat_access .*device_ref=[a-f0-9]{12} .*'
      'method=POST route=/api/citizenserve/chat/access .*http=200 error_code=none',
    )));
  });

  test('聊天许可保留设备核对的实际HTTP和原始错误码', () async {
    var requests = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        requests++;
        return http.Response('{"error_code":"chat_device_not_registered"}', 403);
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.fetchChatAccess(session: session, deviceId: testMlsDeviceId),
      throwsA(isA<SquareApiException>()
          .having((error) => error.statusCode, 'HTTP', 403)
          .having((error) => error.errorCode, '首错', 'chat_device_not_registered')),
    );
    expect(requests, 1);
    expect(AppLog.recentChatTiming(), contains(matches(
      'stage=connection_chat_access .*device_ref=[a-f0-9]{12} .*'
      'http=403 error_code=chat_device_not_registered',
    )));
  });
  // 保留原正向与拒绝断言；补齐默认、显式及自定义安全端口的边界。 / Keep the original positive and reject assertions; complete the boundaries of default, explicit and custom security ports.
  for (final endpoints in const [
    ('https://square.test/api/citizenserve', 'wss://square.test:443/api/citizenserve/chat/realtime'),
    ('https://square.test:443/api/citizenserve', 'wss://square.test/api/citizenserve/chat/realtime'),
    (
      'https://square.test:8443/api/citizenserve',
      'wss://square.test:8443/api/citizenserve/chat/realtime',
    ),
    (
      'https://square.test:8443/api/citizenserve',
      'WSS://square.test:8443/api/citizenserve/chat/realtime',
    ),
  ]) {
    test('聊天许可有效安全端口一致 ${endpoints.$1} ${endpoints.$2}', () async {
      final api = SquareApiClient(
        baseUrl: endpoints.$1,
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({...receipt(), 'realtime_url': endpoints.$2}),
            200,
          ),
        ),
      );
      addTearDown(api.close);
      final access = await api.fetchChatAccess(
        session: session,
        deviceId: testMlsDeviceId,
      );
      expect(access.realtimeUrl, Uri.parse(endpoints.$2));
      expect(access.accessToken, 'opaque-token');
    });
  }
  for (final realtime in [
    'wss://square.test/api/citizenserve/chat/realtime',
    'wss://square.test:443/api/citizenserve/chat/realtime',
  ]) {
    test('自定义HTTPS端口拒绝默认WSS端口 $realtime', () async {
      final api = SquareApiClient(
        baseUrl: 'https://square.test:8443/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({...receipt(), 'realtime_url': realtime}),
            200,
          ),
        ),
      );
      addTearDown(api.close);
      await expectLater(
        api.fetchChatAccess(session: session, deviceId: testMlsDeviceId),
        throwsA(isA<SquareApiException>()),
      );
    });
  }
  for (final mutation in <String, Object>{
    'realtime_url': 'wss://other.test/api/citizenserve/chat/realtime',
    'access_token': 'invalid token',
    'expires_at': 1,
    'recheck_at': 1,
    'unexpected': 'extra',
  }.entries) {
    test('聊天许可拒绝损坏字段${mutation.key}', () async {
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({...receipt(), mutation.key: mutation.value}),
            200,
          ),
        ),
      );
      addTearDown(api.close);
      await expectLater(
        api.fetchChatAccess(session: session, deviceId: testMlsDeviceId),
        throwsA(isA<SquareApiException>()),
      );
    });
  }
  for (final url in [
    'https://square.test/api/citizenserve/chat/realtime',
    'wss://square.test:8443/api/citizenserve/chat/realtime',
    'wss://square.test:0/api/citizenserve/chat/realtime',
    'wss://user@square.test/api/citizenserve/chat/realtime',
    'wss://square.test/api/citizenserve/chat/realtime?token=secret',
    'wss://square.test/api/citizenserve/chat/realtime#fragment',
    'wss://square.test/realtime',
  ]) {
    test('聊天许可拒绝不规范地址$url', () async {
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({...receipt(), 'realtime_url': url}),
            200,
          ),
        ),
      );
      addTearDown(api.close);
      await expectLater(
        api.fetchChatAccess(session: session, deviceId: testMlsDeviceId),
        throwsA(isA<SquareApiException>()),
      );
    });
  }
  test('重定向响应拒绝，不能把Location变为第二服务入口', () async {
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((r) async {
        expect(r.followRedirects, isFalse);
        return http.Response(
          '',
          303,
          headers: {'location': 'https://other.test/access'},
        );
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.fetchChatAccess(session: session, deviceId: testMlsDeviceId),
      throwsA(isA<SquareApiException>()),
    );
  });
}

void _serviceUnavailableTests() {
  for (final status in [401, 403, 429, 503]) {
    test('会话失败$status只调用真实接口且不重试', () async {
      final paths = <String>[];
      final source = FakeMlsAuthentication();
      var registered = 0;
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((r) async {
          paths.add(r.url.path);
          return http.Response('{"error_code":"synthetic_unknown"}', status);
        }),
      );
      addTearDown(api.close);
      await expectLater(
        api.ensureSession(
          accountId: testMlsAccountId,
          authentication: source,
          onDeviceNotRegistered: (_) async {
            registered++;
          },
        ),
        throwsA(
          isA<SquareApiException>().having(
            (e) => e.statusCode,
            'status',
            status,
          ),
        ),
      );
      expect(paths, ['/api/citizenserve/user/sessions']);
      expect(source.proofCalls, 1);
      expect(registered, 0);
    });
  }
}

void _failureDiagnosticsTests() {
  test('会话错误不输出服务端正文', () async {
    final lines = <String>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient(
        (r) async => http.Response(
          '{"error_code":"private-synthetic-canary","message":"private-synthetic-canary"}',
          403,
        ),
      ),
    );
    addTearDown(api.close);
    await runZoned(
      () async {
        await expectLater(
          api.ensureSession(
            accountId: testMlsAccountId,
            authentication: FakeMlsAuthentication(),
          ),
          throwsA(isA<SquareApiException>()),
        );
      },
      zoneSpecification: ZoneSpecification(print: (_, _, _, s) => lines.add(s)),
    );
    expect(lines.join(), isNot(contains('private-synthetic-canary')));
  });
}

void coldIdentityAuthenticationTests() {
  test('设备与会话各仅签真实请求一次，用途隔离', () async {
    final source = FakeMlsAuthentication();
    final paths = <String>[];
    final nonces = <String>{};
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((r) async {
        paths.add(r.url.path);
        final raw = r.headers['x-mls-proof']!;
        final p =
            jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(raw))))
                as Map<String, dynamic>;
        expect(p['request_target'], r.url.path);
        expect(p['http_method'], r.method);
        expect(p['body_hash'], '0x${sha256.convert(utf8.encode(r.body))}');
        expect(nonces.add(p['nonce_id'] as String), isTrue);
        expect(
          p['token_purpose'],
          r.url.path.endsWith('/devices') ? 'device' : 'session',
        );
        expect(p.containsKey('session_hash'), isFalse);
        return http.Response(
          jsonEncode(
            r.url.path.endsWith('/devices')
                ? {
                    'is_ok': true,
                    'cid_number': testMlsCidNumber,
                    'device_id': testMlsDeviceId,
                    'user': testMlsUser.toJson(),
                  }
                : fakeMlsSession(),
          ),
          200,
        );
      }),
    );
    addTearDown(api.close);
    await api.registerMlsDevice(
      identity: source.identity,
      authentication: source,
      bindingSignatureHex: '0x${'11' * 64}',
      challenge: (
        nonceId: '0x${'88' * 32}',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 50000,
      ),
    );
    await api.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    expect(paths, ['/api/citizenserve/user/devices', '/api/citizenserve/user/sessions']);
    expect(source.proofCalls, 2);
  });
}

Map<String, dynamic> _proof(Map<String, String> headers) =>
    jsonDecode(
          utf8.decode(
            base64Url.decode(base64Url.normalize(headers['x-mls-proof']!)),
          ),
        )
        as Map<String, dynamic>;

void _requestProofTests() {
  test('正文冻结并保留完整/api路径、查询和DELETE正文', () async {
    final input = Uint8List.fromList(utf8.encode('{"说明":"公民"}'));
    final snapshot = input.toList();
    final entered = Completer<void>(), release = Completer<void>();
    List<int>? captured;
    final pending = squareRequestHeadersForBytes(
      method: 'DELETE',
      uri: Uri.parse('https://worker.test/api/citizenserve/8964/search?cursor=a%2Fb'),
      body: input,
      sessionToken: 'tok',
      authenticate:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) async {
            captured = body;
            entered.complete();
            await release.future;
            return fakeMlsRequestHeaders(
              method: method,
              uri: uri,
              body: body,
              sessionToken: sessionToken,
            );
          },
    );
    await entered.future;
    input.fillRange(0, input.length, 0);
    release.complete();
    final headers = await pending;
    expect(headers.keys, ['x-mls-proof']);
    expect(headers.values.single.contains('='), false);
    expect(captured, snapshot);
    expect(() => captured![0] = 0, throwsUnsupportedError);
    final proof = _proof(headers);
    expect(proof['http_method'], 'DELETE');
    expect(proof['request_target'], '/api/citizenserve/8964/search?cursor=a%2Fb');
    expect(proof['body_hash'], '0x${sha256.convert(snapshot)}');
  });
  test('会话与推送请求绑定实际正文和同一MLS设备，挑战带会话Bearer', () async {
    final source = FakeMlsAuthentication();
    var requests = 0;
    Map<String, dynamic>? pushBody;
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests++;

        final proof = _proof(request.headers);
        expect(proof['device_id'], source.identity.deviceId);
        expect(proof['public_key'], source.identity.publicKey);
        expect(proof['request_target'], request.url.path);
        expect(proof['body_hash'], '0x${sha256.convert(request.bodyBytes)}');
        if (request.url.path == '/api/citizenserve/user/sessions') {
          expect(jsonDecode(request.body), {'account_id': testMlsAccountId});
          return http.Response(jsonEncode(fakeMlsSession()), 200);
        }
        expect(request.url.path, '/api/citizenserve/notify/endpoint');
        expect(request.method, 'PUT');
        expect(request.headers['authorization'], 'Bearer tok');
        pushBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({'is_ok': true, 'expires_at': pushBody!['expires_at']}),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final session = await client.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    await client.registerPushEndpoint(
      session: session,
      endpoint: const AppPushToken(
        provider: 'fcm',
        token: 'fcm-token-1234567890',
        apnsEnvironment: null,
      ),
    );
    expect(pushBody!.keys.toSet(), {
      'push_provider',
      'push_token',
      'apns_env',
      'expires_at',
    });
    expect(pushBody!['push_token'], 'fcm-token-1234567890');
    expect(requests, 2);
    expect(source.proofCalls, 2);
    expect(
      identical(
        await client.ensureSession(
          accountId: testMlsAccountId,
          authentication: source,
        ),
        session,
      ),
      true,
    );
    expect(requests, 2);
  });
  test('推送端点登记保留存储503错误码，不记录令牌或响应消息', () async {
    const canary = 'synthetic-private-push-token';
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/sessions')) {
          return http.Response(jsonEncode(fakeMlsSession()), 200);
        }
        expect(request.method, 'PUT');
        expect(request.url.path, '/api/citizenserve/notify/endpoint');
        return http.Response(jsonEncode({
          'error_code': 'record_storage_unavailable',
          'message': canary,
        }), 503);
      }),
    );
    addTearDown(client.close);
    final session = await client.ensureSession(
      accountId: testMlsAccountId,
      authentication: FakeMlsAuthentication(),
    );
    final lines = <String>[];
    await runZoned(
      () => expectLater(
        client.registerPushEndpoint(
          session: session,
          endpoint: const AppPushToken(provider: 'fcm', token: canary, apnsEnvironment: null),
        ),
        throwsA(isA<SquareApiException>()
          .having((error) => error.statusCode, 'HTTP', 503)
          .having((error) => error.errorCode, '错误码', 'record_storage_unavailable')),
      ),
      zoneSpecification: ZoneSpecification(print: (_, _, _, line) => lines.add(line)),
    );
    expect(lines, [
      '[CitizenFailure] stage=notify_endpoint http=503 code=record_storage_unavailable',
    ]);
    expect(lines.join(), isNot(contains(canary)));
  });

  test('签名期间关闭认证，拒绝提交会话', () async {
    final source = FakeMlsAuthentication();
    source.beforeProof = () async {
      source.closed = true;
    };
    var submits = 0;
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        submits++;
        return http.Response(jsonEncode(fakeMlsSession()), 200);
      }),
    );
    addTearDown(client.close);
    await expectLater(
      client.ensureSession(accountId: testMlsAccountId, authentication: source),
      throwsA(isA<MlsAuthenticationException>()),
    );
    expect(submits, 0);
  });
  test('并发共享握手，失效后迟到响应不得缓存', () async {
    final entered = Completer<void>(), response = Completer<http.Response>();
    var calls = 0;
    final source = FakeMlsAuthentication();
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        calls++;
        if (calls == 1) {
          entered.complete();
          return response.future;
        }
        return http.Response(jsonEncode(fakeMlsSession()), 200);
      }),
    );
    addTearDown(client.close);
    final first = client.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    final second = client.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    final rejectedFirst = expectLater(
      first,
      throwsA(isA<MlsAuthenticationException>()),
    );
    final rejectedSecond = expectLater(
      second,
      throwsA(isA<MlsAuthenticationException>()),
    );
    await entered.future;
    expect(calls, 1);
    client.clearSession(testMlsAccountId);
    response.complete(http.Response(jsonEncode(fakeMlsSession()), 200));
    await Future.wait([rejectedFirst, rejectedSecond]);
    await client.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    expect(calls, 2);
  });
  test('业务HTTP晚返回时认证已关闭，拒绝消费结果', () async {
    final source = FakeMlsAuthentication();
    final client = SquareApiClient(
      baseUrl: 'https://worker.test/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/sessions')) {
          return http.Response(jsonEncode(fakeMlsSession()), 200);
        }
        source.closed = true;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(client.close);
    final session = await client.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    await expectLater(
      client.registerPushEndpoint(
        session: session,
        endpoint: const AppPushToken(
          provider: 'fcm',
          token: 'fcm-token-1234567890',
          apnsEnvironment: null,
        ),
      ),
      throwsA(isA<MlsAuthenticationException>()),
    );
  });
  test('只有与当前登录匹配的 v3 回执标记本地会员门禁', () async {
    final tokenHash = sha256.convert(utf8.encode('tok')).toString();
    final response = fakeMlsSession();
    final gate = <String, Object>{
      'version': 3,
      'user': response['user']!,
      'cid_number': testMlsCidNumber,
      'device_id': testMlsDeviceId,
      'account_id': testMlsAccountId,
      'session': tokenHash,
    };
    for (final changes in <Map<String, Object>>[
      {},
      {'version': 2},
      {'session': 'foreign-session'},
      {'device_id': 'foreign-device'},
      {
        'user': {...testMlsUser.toJson(), 'chain_id': 'foreign-chain'},
      },
    ]) {
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/user/sessions');
          return http.Response(
            jsonEncode({
              ...response,
              'gate': {...gate, ...changes},
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      final session = await client.ensureSession(
        accountId: testMlsAccountId,
        authentication: FakeMlsAuthentication(),
      );
      expect(
        session.supportsLocalMembergate('https://worker.test'),
        changes.isEmpty,
      );
      expect(session.supportsLocalMembergate('https://other.test'), isFalse);
    }
  });

  for (final field in ['device_id', 'extra', 'account_id']) {
    test('会话响应$field与当前公开身份不符或多字段时拒绝缓存', () async {
      final source = FakeMlsAuthentication();
      var calls = 0;
      final client = SquareApiClient(
        baseUrl: 'https://worker.test/api/citizenserve',
        httpClient: MockClient((request) async {
          calls++;
          final response = fakeMlsSession()
            ..[field] = 'tampered';
          return http.Response(jsonEncode(response), 200);
        }),
      );
      addTearDown(client.close);
      for (var i = 0; i < 2; i++) {
        await expectLater(
          client.ensureSession(
            accountId: testMlsAccountId,
            authentication: source,
          ),
          throwsA(isA<MlsAuthenticationException>()),
        );
      }
      expect(calls, 2);
    });
  }
}
