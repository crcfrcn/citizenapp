import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;
import 'package:citizen_system/auth.dart'
    show
        ChatDevice,
        MlsAuthenticationProof,
        MlsErrorCode,
        MlsException,
        MlsOperation;
import 'package:citizen_chat/frame.dart'
    show
        ChatFrame,
        ChatFrame_Body,
        EncryptedDelivery,
        EncryptedMessage,
        EncryptedMessageDeliveryView,
        Failure,
        GroupBinding,
        GroupKeyPage,
        MessageBatch,
        Ready,
        Recipient,
        RecoverCommit,
        SubmitCommit,
        Success;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_chat/chat.dart' as chat;
import 'package:citizen_system/push.dart' show AppPushService, AppPushToken;
import 'package:citizen_system/security.dart' show SystemProtectedStorage;
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/log.dart';
import './authentication.dart';
import './native.dart';
import './runtime.dart';
import '../../storage/test/database.dart';
import '../../system/test/sdk.dart';
import '../../system/test/language.dart';
import '../../user/test/member_fixtures.dart';
import 'package:citizen_user/user.dart'
    show
        CitizenServeChatAccess,
        MembershipAccess,
        MembershipResourceGate,
        SquareApiClient,
        SquareAuthenticationException,
        SquareAuthenticationRequest;
import 'package:citizen_user/user.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_wallet/history.dart' show WalletTransferReference;
import 'package:crypto/crypto.dart';
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show AppLifecycleState, Scaffold, SizedBox, ThemeData;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart' show InMemoryChatController, User;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证宿主WSS许可、永久CID及设备身份绑定和迟到结果隔离。 / Verify the host WSS license, permanent CID and device identity binding and late result isolation.

class _UnusedSecurity implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedCurrentUserContext implements CurrentUserContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ChatAccessProvider extends SquareSessionProvider {
  _ChatAccessProvider()
    : super(
        accountSecurity: _UnusedSecurity(),
        currentUserContext: _UnusedCurrentUserContext(),
        // 本夹具只映射已注册用户的聊天许可，不调用真实钱包或链门禁。 / This fixtures only maps the chat permission of registered users, and does not call the real wallet or chain access control.
      );
  int requests = 0;
  Completer<CitizenServeChatAccess>? held;
  @override
  Future<CitizenServeChatAccess> requestChatAccess({
    required String deviceId,
    required ServiceUserIdentity expectedUser,
    required String expectedAccountId,
  }) async {
    requests++;
    expect(deviceId, 'device-a');
    expect(expectedUser.cidNumber, 'user-a');
    expect(expectedAccountId, 'account-a');
    if (held != null) return await held!.future;
    return CitizenServeChatAccess(
      realtimeUrl: Uri.parse(
        'wss://service.test/api/citizenserve/chat/realtime',
      ),
      accessToken: 'opaque',
      expiresAt: DateTime.now().millisecondsSinceEpoch + 300000,
    );
  }
}

void _registerMlsBoundary() {
  TestCitizenSdkHarness();
  useIsolatedIsar();
  test('宿主直接映射完整WSS许可，跨用户设备在请求前拒绝', () async {
    final documents = await createMlsTestDirectory();
    final sessions = _ChatAccessProvider();
    final host = ChatRuntime(
      documentsDirectoryProvider: () async => documents,
      accountSecurity: _UnusedSecurity(),
      currentUserContext: _UnusedCurrentUserContext(),
      squareSessionProvider: sessions,
    );
    const account = ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: 'synthetic',
      chainId: 'fixture-chain',
      userId: 'user-a',

      accountId: 'account-a',
      displayName: 'A',
    );
    final access = await host.requestChatAccess(
      account: account,
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
    );
    expect(
      access.realtimeUrl.toString(),
      'wss://service.test/api/citizenserve/chat/realtime',
    );
    expect(access.accessToken, 'opaque');
    await expectLater(
      host.requestChatAccess(
        account: account,
        identity: const ChatDevice(userId: 'user-b', deviceId: 'device-a'),
      ),
      throwsStateError,
    );
    expect(sessions.requests, 1);
    await host.push.dispose();
  });

  test('本地身份读取期间修订变化，旧读取结果不能成为当前聊天账户', () async {
    final security = _UnusedSecurity(), context = _DelayedCurrent();
    final host = ChatRuntime(
      accountSecurity: security,
      currentUserContext: context,
      squareSessionProvider: _ChatAccessProvider(),
    );
    addTearDown(host.push.dispose);
    addTearDown(security.revision.dispose);
    final reading = host.currentAccount();
    security.revision.value++;
    context.held.complete(null);
    await expectLater(reading, throwsStateError);
  });
  test('聊天许可在途切换身份，迟到授权回执不能交给聊天运行时', () async {
    final documents = await createMlsTestDirectory();
    final security = _UnusedSecurity(),
        sessions = _ChatAccessProvider()
          ..held = Completer<CitizenServeChatAccess>();
    final host = ChatRuntime(
      documentsDirectoryProvider: () async => documents,
      accountSecurity: security,
      currentUserContext: _UnusedCurrentUserContext(),
      squareSessionProvider: sessions,
    );
    addTearDown(host.push.dispose);
    addTearDown(security.revision.dispose);
    const account = ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: 'synthetic',
      chainId: 'fixture-chain',
      userId: 'user-a',

      accountId: 'account-a',
      displayName: 'A',
    );
    final request = host.requestChatAccess(
      account: account,
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
    );
    security.revision.value++;
    sessions.held!.complete(
      CitizenServeChatAccess(
        realtimeUrl: Uri.parse(
          'wss://service.test/api/citizenserve/chat/realtime',
        ),
        accessToken: 'opaque',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      ),
    );
    await expectLater(request, throwsStateError);
    expect(sessions.requests, 1);
  });
  group('ChatDevice', () {
    test('accepts CID as chat identity without wallet private key', () {
      const identity = ChatDevice(
        userId: 'CN220-CTZN2-100000001-2026',
        deviceId: 'alice-phone',
      );

      expect(identity.validate(), isNull);
      expect(identity.userId, 'CN220-CTZN2-100000001-2026');
      expect(identity.deviceId, 'alice-phone');
    });

    test('rejects an ambiguous device identity', () {
      const identity = ChatDevice(
        userId: 'CN220-CTZN2-100000001-2026',
        deviceId: 'alice:phone',
      );

      expect(identity.validate(), contains('冒号'));
    });
  });

  test('聊天用户标识就是永久CID，绑定只保存公开事实', () {
    const binding = ChatBinding(
      bindingScope:
          '0x'
          '1111111111111111111111111111111111111111111111111111111111111111',
      userId: 'CN220-CTZN2-100000001-2026',

      accountId:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    binding.validate();
    expect(binding.userId, 'CN220-CTZN2-100000001-2026');
  });

  group('Chat 用户错误文案', () {
    test('未知 StateError 不泄漏 Bad state 或底层乱码', () {
      final message = chatUserErrorMessage(
        StateError('native /tmp/libmls \uFFFD\u0000 debug'),
      );

      expect(message, '聊天暂时无法使用，请稍后重试');
      expect(message.toLowerCase(), isNot(contains('bad state')));
      expect(message, isNot(contains('libsmoldot')));
    });

    test('MLS 状态所有权错误映射固定中文且不透传技术码', () {
      const error = MlsException(
        MlsErrorCode.stateOwnerMismatch,
        'CHAT_MLS_STATE_OWNER_MISMATCH:debug',
      );

      final message = chatUserErrorMessage(error);
      expect(message, contains('其他用户'));
      expect(message, isNot(contains('CHAT_MLS')));
    });

    test('身份同步失败、明确未注册与MLS设备认证失败分层提示', () {
      const unsynchronized = SquareApiException(
        '该钱包账户未绑定 CID',
        statusCode: 403,
        errorCode: 'cid_not_bound',
      );
      const unregistered = SquareApiException(
        '当前账户明确未注册',
        statusCode: 403,
        errorCode: 'identity_unregistered',
      );
      const deviceMissing = SquareApiException(
        'MLS设备未登记',
        statusCode: 401,
        errorCode: 'device_not_registered',
      );

      expect(chatUserErrorMessage(unsynchronized), '公民身份同步失败，请重试');
      expect(chatUserErrorMessage(unsynchronized), isNot(contains('注册')));
      expect(chatUserErrorMessage(unregistered), '当前默认账户尚未注册CID，无法使用聊天');
      expect(chatUserErrorMessage(deviceMissing), contains('聊天设备身份'));
    });

    test('Cloudflare 服务端异常不误报为 OpenMLS 加载失败', () {
      const error = SquareApiException(
        'internal trace',
        statusCode: 503,
        errorCode: 'internal_error',
      );

      final message = chatUserErrorMessage(error);
      expect(message, '聊天服务暂时无法连接，请稍后重试');
      expect(message, isNot(contains('OpenMLS')));
      expect(message, isNot(contains('安全组件')));
    });

    test('聊天附件会员拒绝使用统一错误码并映射为权益提示', () {
      const error = SquareApiException(
        'attachment membership required',
        statusCode: 403,
        errorCode: 'attachment_membergate_required',
      );

      expect(chatUserErrorMessage(error), '发送附件需要会员');
    });
  });

  test('聊天许可设备与会话不一致时在HTTP前拒绝', () async {
    var requests = 0;
    final client = SquareApiClient(
      baseUrl: 'https://www.example.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests += 1;
        return http.Response('{}', 500);
      }),
    );
    await expectLater(
      client.fetchChatAccess(
        session: const SquareSession(
          deviceId: testMlsDeviceId,
          sessionToken: 'session-a',
          userIdentity: ServiceUserIdentity(
            cidNumber: 'CN220-CTZN2-100000001-2026',
            chainId: 'fixture-chain',
            genesisHash:
                '0x0000000000000000000000000000000000000000000000000000000000000000',
          ),

          accountId:
              '0x1111111111111111111111111111111111111111111111111111111111111111',
          expiresAt: 4102444800000,
          authenticateRequest: fakeMlsRequestHeaders,
        ),
        deviceId: 'device-1',
      ),
      throwsA(isA<SquareApiException>()),
    );
    expect(requests, 0);
  });

  test('停止共用实例前同步关闭普通MLS认证，不构造第二实例', () async {
    var closing = false;
    final security = _UnusedSecurity();
    final current = _UnusedCurrentUserContext();
    final sessions = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
    );
    final runtime = ChatRuntime(
      accountSecurity: security,
      currentUserContext: current,
      squareSessionProvider: sessions,
      onClosing: () {
        closing = true;
      },
    );
    final stopping = runtime.stop();
    expect(closing, true);
    await stopping;
    await runtime.close();
  });
}

class _DelayedCurrent implements CurrentUserContext {
  final held = Completer<CurrentUser?>();
  @override
  Future<CurrentUser?> resolve() => held.future;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected current user operation');
}

// 验证实际聊天运行时串联MLS身份、挑战签名和许可认证。 / Verify the actual chat runtime to serialize MLS identity, challenge signature and license authentication.

class _Security implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected wallet operation');
}

class _Current implements CurrentUserContext {
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: testMlsAccountId,
      cc58Address: 'synthetic-public-address',
      name: 'A',
      createdAtMillis: BigInt.one,
      isDefault: true,
    ),
    binding: const IdentityBinding(
      genesisHash: testMlsGenesisHash,
      chainId: 'fixture-chain',
      cidNumber: testMlsCidNumber,

      accountId: testMlsAccountId,
    ),
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected current user operation');
}

class _TransportRuntimeAuthentication implements chat.ChatServiceTransport {
  _TransportRuntimeAuthentication(this.accessProvider);
  final chat.ChatAccessProvider accessProvider;
  chat.ChatAccess? access;
  final published = <chat.MlsKeyPackage>[];
  @override
  String? lastRealtimeDiagnosticCode;
  @override
  Future<void> connect() async {
    access = await accessProvider();
  }

  @override
  Future<void> registerPushEndpoint({
    required String pushProvider,
    required String pushToken,
    required String? apnsEnvironment,
    required int expiresAtMillis,
  }) async {}
  @override
  Future<void> publishKeyPackage(chat.MlsKeyPackage keyPackage) async {
    published.add(keyPackage);
  }

  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected chat transport operation');
}

void _registerMlsRuntimeAuthentication() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();

  test('公民宿主聊天初始化完整经过同一聊天运行时的MLS身份、挑战签名及许可认证', () async {
    SharedPreferences.setMockInitialValues({});
    final temporary = await Directory.systemTemp.createTemp(
      'citizen-chat-auth-',
    );
    final root = Directory(await temporary.resolveSymbolicLinks());
    final state = await Directory('${root.path}/mls').create();
    final security = _Security();
    final current = _Current();
    final paths = <String>[];
    final devices = <String>{};
    final client = SquareApiClient(
      baseUrl: 'https://service.test/api/citizenserve',
      httpClient: MockClient((request) async {
        final proof =
            (jsonDecode(
                      utf8.decode(
                        base64Url.decode(
                          base64Url.normalize(request.headers['x-mls-proof']!),
                        ),
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        expect(proof['user_id'], testMlsCidNumber);
        expect(proof['account_id'], testMlsAccountId);
        expect(proof['request_target'], request.url.path);
        expect(proof['body_hash'], '0x${sha256.convert(request.bodyBytes)}');
        expect(proof['public_key'], '0x${proof['device_id']}');
        devices.add(proof['device_id'] as String);
        paths.add(request.url.path);
        final now = DateTime.now().millisecondsSinceEpoch;
        final response = switch (request.url.path) {
          '/api/citizenserve/user/sessions' => fakeMlsSession(
            deviceId: proof['device_id'] as String,
          ),
          '/api/citizenserve/chat/access' => <String, Object>{
            'is_ok': true,
            'realtime_url': 'wss://service.test/api/citizenserve/chat/realtime',
            'access_token': 'synthetic-chat-token',
            'expires_at': now + 300000,
            'recheck_at': now + 120000,
          },
          _ => throw StateError('unexpected HTTP request'),
        };
        return http.Response(jsonEncode(response), 200);
      }),
    );
    final sessions = SquareSessionProvider(
      accountSecurity: security,
      currentUserContext: current,
      client: client,
    );
    late _TransportRuntimeAuthentication transport;
    var transportCreates = 0;
    final runtime = ChatRuntime(
      accountSecurity: security,
      currentUserContext: current,
      squareSessionProvider: sessions,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (user) async =>
          chat.MlsStateStore(state, ownerUserId: user),
      pushTokenProvider: () async => const AppPushToken(
        provider: 'fcm',
        token: 'synthetic-push-token',
        apnsEnvironment: null,
      ),
      transportFactory: ({required identity, required accessProvider}) {
        transportCreates++;
        return transport = _TransportRuntimeAuthentication(accessProvider);
      },
      onClosing: sessions.closeAuthentication,
    );
    sessions.installMlsAuthentication(
      readLocalIdentity: () => (() => runtime)().readLocalMlsIdentity(),
      createProof: (request) =>
          (() => runtime)().createMlsAuthenticationProof(request),
    );
    addTearDown(() async {
      await runtime.stop();
      client.close();
      security.revision.dispose();
      await root.delete(recursive: true);
    });
    await Future.wait([
      runtime.ensureReady(testMlsAccountId),
      runtime.ensureReady(testMlsAccountId),
    ]);
    expect(transportCreates, 1);
    final identity = await runtime.readLocalMlsIdentity();
    expect(devices, {identity.deviceId});
    expect(transport.published.single.deviceId, identity.deviceId);
    expect(transport.access!.accessToken, 'synthetic-chat-token');
    expect(paths, [
      '/api/citizenserve/user/sessions',
      '/api/citizenserve/chat/access',
    ]);
    expect(
      await chat.MlsStateStore(
        state,
        ownerUserId: testMlsCidNumber,
      ).pendingResults(null),
      isEmpty,
    );
  });
}

void _runRuntimeAuthentication() {
  group("mls_boundary_test", _registerMlsBoundary);
  group("mls_runtime_authentication_test", _registerMlsRuntimeAuthentication);
}

// 验证MLS证明字段、当前账户代次及关闭后不生成或交付旧身份。 / Verify the MLS certification field, the current account generation and do not generate or deliver the old identity after closing.

// 合同测试锁定 公民聊天 的中性身份、状态清理边界和脱敏错误码。 / Contract test pinned citizen chat's neutral identity, status cleaning boundary and desensitization error code.
void _runRuntimeIdentity() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Dart拒绝错身份、错请求、漏字段、额外字段或私钥夹带的原生证明', () async {
    final root = await Directory.systemTemp.createTemp('chat_auth_boundary_');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory(await root.resolveSymbolicLinks());
    final request = createAuthenticationRequest();
    for (final field in [
      'user_id',
      'device_id',
      'public_key',
      'account_id',
      'chain_id',
      'genesis_hash',
      'service_origin',
      'nonce_id',
      'expires_at',
      'http_method',
      'request_target',
      'body_hash',
      'signature',
      'private_key',
      'body_hex',
    ]) {
      final store = MlsStateStore(
        directory,
        ownerUserId: 'user-a',
        debugCallJson: (input) {
          final result = _nativeResponse(input);
          if (input['action'] == 'sign_authentication') {
            result[field] = field == 'expires_at'
                ? 2
                : 'synthetic invalid value';
          }
          return result;
        },
      );
      await expectLater(
        store.signAuthentication(
          accountId: _hex(0x11),
          chainId: 'fixture-chain',
          genesisHash:
              '0x0000000000000000000000000000000000000000000000000000000000000000',
          request: request,
        ),
        throwsStateError,
      );
    }
    final missing = MlsStateStore(
      directory,
      ownerUserId: 'user-a',
      debugCallJson: (input) {
        final result = _nativeResponse(input);
        if (input['action'] == 'sign_authentication') {
          result.remove('signature');
        }
        return result;
      },
    );
    await expectLater(
      missing.signAuthentication(
        accountId: _hex(0x11),
        chainId: 'fixture-chain',
        genesisHash:
            '0x0000000000000000000000000000000000000000000000000000000000000000',
        request: request,
      ),
      throwsStateError,
    );
  });

  for (final changed in [false, true]) {
    test('离线自动准备固定当前账户，准备前绑定变化=$changed不得交付身份', () async {
      final temporary = await Directory.systemTemp.createTemp('mls_prepare_');
      final root = Directory(await temporary.resolveSymbolicLinks());
      addTearDown(() => root.delete(recursive: true));
      final host = _AuthenticationHost(_accountRuntimeIdentity());
      final actions = <Object?>[];
      final runtime = TestChatRuntime(
        host: host,
        store: ChatStore(),
        documentsDirectoryProvider: () async => root,
        stateStoreFactory: (user) async {
          if (changed) {
            host.account = _accountRuntimeIdentity(user: 'other-user');
          }
          return MlsStateStore(
            root,
            ownerUserId: user,
            debugCallJson: (input) {
              actions.add(input['action']);
              return {
                'user_id': user,
                'device_id': '22' * 32,
                'public_key': '0x${'22' * 32}',
              };
            },
          );
        },
      );
      addTearDown(runtime.close);
      final result = runtime.readLocalMlsIdentity();
      if (changed) {
        await expectLater(result, throwsA(isA<MlsException>()));
        expect(actions, isEmpty);
      } else {
        expect((await result).userId, 'user-a');
        expect(actions, ['prepare']);
        await runtime.readLocalMlsIdentity();
        expect(actions, ['prepare', 'prepare']);
      }
      expect(host.forbiddenCalls, 0);
    });
  }

  for (final change in ['user', 'account', 'binding', 'domain', 'host']) {
    test('自动准备原生返回后$change变化，不交付旧身份或启动网络', () async {
      final temporary = await Directory.systemTemp.createTemp(
        'mls_prepare_late_',
      );
      final root = Directory(await temporary.resolveSymbolicLinks());
      addTearDown(() => root.delete(recursive: true));
      final host = _AuthenticationHost(_accountRuntimeIdentity());
      var calls = 0;
      final runtime = TestChatRuntime(
        host: host,
        store: ChatStore(),
        documentsDirectoryProvider: () async => root,
        stateStoreFactory: (user) async => MlsStateStore(
          root,
          ownerUserId: user,
          debugCallJson: (input) {
            expect(input['action'], 'prepare');
            calls++;
            host.account = _accountRuntimeIdentity(
              user: change == 'user' ? 'user-b' : 'user-a',
              account: change == 'account' ? _hex(0x33) : _hex(0x11),
              revision: change == 'binding' ? 2 : 1,
              domain: change == 'domain' ? 'other' : 'synthetic',
              hostIndex: change == 'host' ? 2 : 1,
            );
            return {
              'user_id': user,
              'device_id': '22' * 32,
              'public_key': '0x${'22' * 32}',
            };
          },
        ),
      );
      addTearDown(runtime.close);
      await expectLater(
        runtime.readLocalMlsIdentity(),
        throwsA(isA<MlsException>()),
      );
      expect(calls, 1);
      expect(host.forbiddenCalls, 0);
    });
  }

  test('运行时只读取宿主当前账户和已有MLS身份，不触发钱包、供钥或网络', () async {
    final root = await Directory.systemTemp.createTemp('chat_auth_runtime_');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory(await root.resolveSymbolicLinks());
    final host = _AuthenticationHost(_accountRuntimeIdentity());
    final actions = <Object?>[];
    final runtime = TestChatRuntime(
      host: host,
      store: ChatStore(),
      documentsDirectoryProvider: () async => directory,
      stateStoreFactory: (user) async {
        expect(user, 'user-a');
        return MlsStateStore(
          directory,
          ownerUserId: user,
          // 请求证明严格读取已准备身份，不在签名途中准备新密钥。 / Request proof to strictly read the prepared identity, and do not prepare a new key on the way to sign.
          debugCallJson: (input) {
            actions.add(input['action']);
            return _nativeResponse(input);
          },
        );
      },
    );
    addTearDown(runtime.close);
    final proof = await runtime.createMlsAuthenticationProof(
      createAuthenticationRequest(),
    );
    expect(proof.toJson()['user_id'], host.account.userId);
    expect(proof.toJson()['account_id'], host.account.accountId);
    expect(proof.toJson()['chain_id'], host.account.chainId);
    expect(proof.toJson()['genesis_hash'], host.account.bindingScope);
    expect(actions, ['read', 'sign_authentication']);
    expect(host.forbiddenCalls, 0);
  });

  for (final phase in ['before signing', 'after signing']) {
    for (final change in ['user', 'account', 'binding', 'domain', 'host']) {
      test('认证$phase时$change变化必须失败，不交付旧账户证明', () async {
        final root = await Directory.systemTemp.createTemp('chat_auth_race_');
        addTearDown(() => root.delete(recursive: true));
        final directory = Directory(await root.resolveSymbolicLinks());
        final host = _AuthenticationHost(_accountRuntimeIdentity());
        var signs = 0;
        void changeAccount() {
          host.account = _accountRuntimeIdentity(
            user: change == 'user' ? 'user-b' : 'user-a',
            account: change == 'account' ? _hex(0x33) : _hex(0x11),
            revision: change == 'binding' ? 2 : 1,
            domain: change == 'domain' ? 'other' : 'synthetic',
            hostIndex: change == 'host' ? 2 : 1,
          );
        }

        final runtime = TestChatRuntime(
          host: host,
          store: ChatStore(),
          documentsDirectoryProvider: () async => directory,
          stateStoreFactory: (user) async {
            if (phase == 'before signing') changeAccount();
            return MlsStateStore(
              directory,
              ownerUserId: user,
              debugCallJson: (input) {
                final result = _nativeResponse(input);
                if (input['action'] == 'sign_authentication') {
                  signs++;
                  if (phase == 'after signing') changeAccount();
                }
                return result;
              },
            );
          },
        );
        addTearDown(runtime.close);
        await expectLater(
          runtime.createMlsAuthenticationProof(createAuthenticationRequest()),
          throwsStateError,
        );
        expect(signs, phase == 'before signing' ? 0 : 1);
        expect(host.forbiddenCalls, 0);
      });
    }
  }

  for (final prepare in [false, true]) {
    test('等待保护存储期间关闭运行时，准备=$prepare不得生成或交付旧结果', () async {
      final root = await Directory.systemTemp.createTemp('chat_auth_close_');
      addTearDown(() => root.delete(recursive: true));
      final directory = Directory(await root.resolveSymbolicLinks());
      final entered = Completer<void>(), release = Completer<void>();
      final host = _AuthenticationHost(_accountRuntimeIdentity());
      var nativeCalls = 0;
      final runtime = TestChatRuntime(
        host: host,
        store: ChatStore(),
        documentsDirectoryProvider: () async => directory,
        stateStoreFactory: (user) async {
          entered.complete();
          await release.future;
          return MlsStateStore(
            directory,
            ownerUserId: user,
            debugCallJson: (input) {
              nativeCalls++;
              return _nativeResponse(input);
            },
          );
        },
      );
      addTearDown(runtime.close);
      final result = prepare
          ? runtime.readLocalMlsIdentity()
          : runtime.createMlsAuthenticationProof(createAuthenticationRequest());
      final rejected = expectLater(
        result,
        prepare ? throwsA(isA<MlsException>()) : throwsStateError,
      );
      await entered.future;
      final closed = runtime.close();
      release.complete();
      await rejected;
      await closed;
      expect(nativeCalls, 0);
      expect(host.forbiddenCalls, 0);
    });
  }
}

// 以下全部为合成夹具，不读取设备数据、真实账户或真实密钥。 / The following are all synthetic fixtures, and do not read device data, real accounts or real keys.
String _hex(int byte, {int length = 32}) =>
    '0x${List.filled(length, byte.toRadixString(16).padLeft(2, '0')).join()}';

Map<String, dynamic> _nativeResponse(Map<String, Object?> input) {
  final identity = <String, dynamic>{
    'user_id': input['user_id'],
    'device_id': _hex(0x44).substring(2),
    'public_key': _hex(0x44),
  };
  if (input['action'] == 'read') return identity;
  if (input['action'] != 'sign_authentication') {
    throw StateError('认证夹具禁止初始化或其他动作');
  }
  final request = input['request'] as Map<String, Object>;
  final bodyHex = request['body_hex'] as String;
  final body = [
    for (var i = 0; i < bodyHex.length; i += 2)
      int.parse(bodyHex.substring(i, i + 2), radix: 16),
  ];
  return {
    ...identity,
    'account_id': input['account_id'],
    'chain_id': input['chain_id'],
    'genesis_hash': input['genesis_hash'],
    'token_purpose': request['token_purpose'],
    if (request['session_hash'] != null)
      'session_hash': request['session_hash'],
    'service_origin': request['service_origin'],
    'nonce_id': request['nonce_id'],
    'expires_at': request['expires_at'],
    'http_method': request['http_method'],
    'request_target': request['request_target'],
    'body_hash': '0x${crypto_hash.sha256.convert(body)}',
    'signature': _hex(0x55, length: 64),
  };
}

ChatRuntimeAccount _accountRuntimeIdentity({
  String user = 'user-a',
  String? account,
  int revision = 1,
  String domain =
      '0x1111111111111111111111111111111111111111111111111111111111111111',
  int hostIndex = 1,
}) => ChatRuntimeAccount(
  hostIndex: hostIndex,
  bindingScope: domain,
  chainId: 'fixture-chain',
  userId: user,

  accountId: account ?? _hex(0x11),
  displayName: '合成测试账户',
);

class _AuthenticationHost implements ChatRuntimeFixture {
  _AuthenticationHost(this.account);
  ChatRuntimeAccount account;
  int forbiddenCalls = 0;

  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async => account;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    forbiddenCalls++;
    throw StateError('认证不得访问其他宿主能力');
  }
}

// 验证聊天单次启动、失败重试及资源停止和实例隔离。 / Verify the chat single start, failure retry and resource stop and instance isolation.

void _runRuntimeLifecycle() {
  test('启动调用运行时且并发只建立一次同步，停止关闭全部登记资源', () async {
    final chat = _Runtime();
    var notices = 0;
    await Future.wait<void>([
      chat.start(
        onNotice: () async {
          notices++;
        },
      ),
      chat.start(),
      chat.start(),
    ]);
    expect(chat.starts, 1);
    expect(notices, 1);
    expect(chat.isRunning, isTrue);
    await Future.wait<void>([chat.stop(), chat.close(), chat.stop()]);
    expect(chat.closedResources, 3);
    expect(chat.isRunning, isFalse);
    await expectLater(chat.start(), throwsStateError);
  });

  test('启动失败不标记运行且允许在同一未停止实例重试', () async {
    final chat = _Runtime()..failStart = true;
    await expectLater(chat.start(), throwsStateError);
    expect(chat.isRunning, isFalse);
    chat.failStart = false;
    await chat.start();
    expect(chat.starts, 2);
    await chat.stop();
  });

  test('关闭失败可以重试，已成功关闭的资源不重复关闭', () async {
    final chat = _Runtime();
    var attempts = 0;
    chat.debugRegisterContextDisposerForTest(() async {
      attempts++;
      if (attempts == 1) {
        throw StateError('test close failure');
      }
    });
    await chat.start();
    await expectLater(chat.stop(), throwsStateError);
    expect(chat.isRunning, isFalse);
    await chat.stop();
    expect(attempts, 2);
    expect(chat.closedResources, 3);
  });

  test('读取宿主账户期间停止，不允许迟到的账户重建实时运行态', () async {
    final account = Completer<ChatRuntimeAccount?>();
    final host = _HostRuntimeLifecycle(account: account);
    final chat = TestChatRuntime(host: host);
    final starting = expectLater(chat.start(), throwsStateError);
    var finished = false;
    final stopping = chat.stop().then((_) {
      finished = true;
    });
    await Future<void>.value();
    expect(finished, isFalse);
    account.complete(
      const ChatRuntimeAccount(
        hostIndex: 0,
        bindingScope: 'example',
        chainId: 'fixture-chain',
        userId: 'user',

        accountId: 'account',
        displayName: 'User',
      ),
    );
    await starting;
    await stopping;
    expect(host.reads, 1);
    expect(chat.isRunning, isFalse);
  });

  test('停止实例不删除已有聊天文件，也不关闭其它实例', () async {
    final directory = await Directory.systemTemp.createTemp('chat-lifecycle-');
    addTearDown(() => directory.delete(recursive: true));
    final history = File('${directory.path}/history');
    await history.writeAsString('local-history');
    final chat = TestChatRuntime(
      host: _HostRuntimeLifecycle(),
      documentsDirectoryProvider: () async => directory,
    );
    final other = _Runtime();
    await other.start();
    await chat.stop();
    expect(await history.readAsString(), 'local-history');
    expect(other.isRunning, isTrue);
    await other.stop();
  });

  test('真实宿主未提供账户时拒绝启动', () async {
    final chat = TestChatRuntime(host: _HostRuntimeLifecycle());
    await expectLater(chat.start(), throwsStateError);
    expect(chat.isRunning, isFalse);
    await chat.stop();
  });
}

class _Runtime extends TestChatRuntime {
  _Runtime() : super(host: _HostRuntimeLifecycle());
  int starts = 0;
  int closedResources = 0;
  bool failStart = false;

  @override
  Future<Future<void> Function()?> startRealtimeSync({
    required Future<void> Function() onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) async {
    starts++;
    if (failStart) {
      throw StateError('test start failure');
    }
    final stop = debugRegisterRealtimeSessionForTest(
      stopSocket: () async {
        closedResources++;
      },
      cancelWakeSubscription: () async {
        closedResources++;
      },
      cancelTokenSubscription: () async {
        closedResources++;
      },
    );
    await onNotice();
    return stop;
  }
}

class _HostRuntimeLifecycle implements ChatRuntimeFixture {
  _HostRuntimeLifecycle({this.account});
  final Completer<ChatRuntimeAccount?>? account;
  int reads = 0;
  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async {
    reads++;
    return account == null ? null : await account!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected host operation');
}

// 验证真实同步、身份锁、持久确认、前后台及迟到传输回收。 / Verify real synchronization, identity lock, persistent confirmation, front-end and late transmission recovery.

const _device =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
// 合成同步夹具也交付现行私聊信封要求的同一16字节MLS组绑定。 / Synthetic synchronization fixtures also delivers the same 16-byte MLS group binding as required by the current private chat envelope.
const _directGroup = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
const _accountRuntimeSync = ChatRuntimeAccount(
  hostIndex: 0,
  chainId: 'fixture-chain',
  bindingScope:
      '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  userId: 'user-a',

  accountId: 'account-a',
  displayName: 'A',
);

final class _Push extends ChatPushService {
  _Push({this.pendingWake = false});
  bool pendingWake;
  @override
  Stream<ChatPushWake> get wakes => const Stream.empty();
  @override
  Stream<AppPushToken> get tokenChanges => const Stream.empty();
  @override
  Future<AppPushToken> initialize() async => const AppPushToken(
    provider: 'fcm',
    token: 'synthetic-token',
    apnsEnvironment: null,
  );
  @override
  Future<Set<String>> pendingWakes() async => {
    ...await super.pendingWakes(),
    if (pendingWake) 'a' * 64,
  };

  @override
  Future<void> finishWakes(Set<String> notices) async {
    await super.finishWakes(notices);
    if (notices.contains('a' * 64)) pendingWake = false;
  }

  @override
  Future<void> dispose() async {}
}

final class _HostRuntimeSync
    implements ChatRuntimeFixture, ChatAttachmentAuthorizationFixture {
  ChatRuntimeAccount account = _accountRuntimeSync;
  bool pendingWake = false;
  ChatMediaLimits limits = const TestChatMediaLimits();
  final checks = <({bool refresh, String? device})>[];
  Future<bool> Function()? authorizeAttachment;
  Future<bool> Function(bool refresh)? attachmentPermit;
  Future<bool> Function()? authorizeSend;
  @override
  Future<bool> prepareAttachment(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
  }) async {
    checks.add((refresh: allowRefresh, device: expectedDeviceId));
    if (attachmentPermit case final permit?) return permit(allowRefresh);
    return await authorizeAttachment?.call() ?? true;
  }

  Completer<ChatAccess>? access;
  Future<void> Function(ChatDevice)? authenticate;
  Completer<void> enteredAccess = Completer<void>();
  @override
  ChatPushService get push => _Push(pendingWake: pendingWake);
  @override
  ChatMediaLimits get mediaLimits => limits;
  @override
  Future<bool> canSend(String userId) async =>
      await authorizeSend?.call() ?? true;
  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async => account;
  @override
  Future<ChatAccess> requestChatAccess({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  }) async {
    await authenticate?.call(identity);
    if (!enteredAccess.isCompleted) {
      enteredAccess.complete();
    }
    return access == null
        ? ChatAccess(
            realtimeUrl: Uri.parse(
              'wss://chat.example.test/api/citizenserve/chat/realtime',
            ),
            accessToken: 'synthetic-token',
            expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
          )
        : access!.future;
  }

  @override
  Future<void> invalidateAccount(String accountId) async {}
}

final class _Crypto implements MlsGroupCrypto, MlsPersistentCrypto {
  int processed = 0;
  Object? processFailure;
  Future<void> Function()? beforePendingResults;
  String senderMemberIdentity = 'user-b:device-b';
  bool allowApplication = false;
  @override
  Future<T> withMessage<T>(String messageId, Future<T> Function() operation) =>
      operation();

  @override
  Future<void> acknowledgeMessage(String messageId) async {}

  @override
  Future<List<Map<String, dynamic>>> pendingMessageResults(
    String? messageId,
  ) async {
    await beforePendingResults?.call();
    return [];
  }

  @override
  Future<GroupState> groupState(String groupId) async => GroupState(
    groupId: groupId,
    epoch: 0,
    memberIdentities: ['user-a:$_device', 'user-b:device-b'],
  );
  @override
  Future<MlsWireMessage> groupCreateMessage(
    String groupId,
    List<int> plaintext,
  ) async {
    if (!allowApplication) throw StateError('unexpected crypto operation');
    return MlsWireMessage(
      conversationId: _conversation,
      groupIdBytes: _directGroup,
      wireBytes: plaintext,
      messageKind: MlsMessageKind.application,
    );
  }

  @override
  Future<List<String>> messageMemberIdentities(
    String groupId,
    String messageId,
  ) async {
    if (!allowApplication) throw StateError('unexpected crypto operation');
    return (await groupState(groupId)).memberIdentities;
  }
  @override
  Future<MlsKeyPackage> createKeyPackage(
    ChatDevice identity, {
    bool lastResort = true,
  }) async => MlsKeyPackage(
    userId: identity.userId,
    deviceId: identity.deviceId,
    keyPackageRef: 'synthetic-ref',
    keyPackageBytes: [1],
    cipherSuite: 'synthetic',
    notBeforeMillis: 1,
    notAfterMillis: 4102444800000,
    lastResort: true,
  );
  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) async {
    processed++;
    if (wire.wireBytes.first == 255) {
      throw processFailure ?? StateError('synthetic decrypt failure');
    }
    return GroupInbound(
      groupId: wire.conversationId,
      kind: GroupInboundKind.application,
      status: GroupProcessStatus.applied,
      messageEpoch: 0,
      groupEpoch: 0,
      selfRemoved: false,
      plaintext: wire.wireBytes,
      senderMemberIdentity: senderMemberIdentity,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected crypto operation');
}

final class _Message implements ChatMailboxMessage {
  _Message.frame(this.message);

  _Message(int index, {bool poison = false})
    : message = EncryptedMessage(
        messageId: 'message-$index',
        senderUserId: 'user-b',
        senderDeviceId: 'device-b',
        conversationId: ChatRuntime.directConversationId('user-a', 'user-b'),
        groupId: _directGroup,
        deliveries: [
          EncryptedDelivery(
            recipient: Recipient(userId: 'user-a', deviceId: _device),
            openmlsCiphertext: poison
                ? [255]
                : utf8.encode(
                    ChatPayloadCodec.encode(ChatContent.text('text-$index')),
                  ),
          ),
        ],
        createdAtMillis: Int64(index + 1),
      );
  final EncryptedMessage message;
  @override
  String get messageId => message.messageId;
  @override
  String get senderUserId => message.senderUserId;
  @override
  String get recipientUserId => message.recipientUserId;
  @override
  String get recipientDeviceId => message.recipientDeviceId;
  @override
  String get conversationId => message.conversationId;
  @override
  List<int> get messageBytes => message.writeToBuffer();
  @override
  int get createdAtMillis => message.createdAtMillis.toInt();
}

final class _TransportRuntimeSync
    implements ChatServiceTransport, ChatGroupRecoveryTransport {
  _TransportRuntimeSync(
    this.provider,
    this.store, {
    this.directGroup = const [],
    this.ownerUserId = 'user-a',
    this.ownerAccountId = 'account-a',
  });
  List<int> directGroup;
  final String ownerUserId;
  final String ownerAccountId;
  final ChatAccessProvider provider;
  final ChatStore store;
  final messages = <ChatMailboxMessage>[];
  final acknowledged = <List<String>>[];
  final handshakeIds = <String>{};
  final published = <MlsKeyPackage>[];
  final _commits = <String, SubmitCommit>{};
  final submittedCommits = <SubmitCommit>[];
  bool loseCommitReply = false;
  bool recoveryReady = false;
  int missingReports = 0;
  final recoveredCommits = <SubmitCommit>[];
  @override
  Future<bool> reportMissing(
    String conversationId,
    List<int> groupId, {
    required bool prompt,
  }) async {
    missingReports++;
    expect(groupId, directGroup);
    return recoveryReady;
  }

  @override
  Future<void> recoverGroup(
    List<int> previousGroup,
    SubmitCommit commit,
  ) async {
    expect(previousGroup, directGroup);
    expect(recoveryReady, isTrue);
    recoveredCommits.add(commit.deepCopy());
    await submitCommit(commit);
  }

  @override
  Future<List<int>> resolveGroup(String conversationId) async =>
      _commits[conversationId]?.groupId ?? directGroup;
  int combinedResolutions = 0;
  @override
  Future<({List<int> groupId, List<MlsKeyPackage> packages})>
  resolveGroupWithKeys(String conversationId, String peer) async {
    combinedResolutions++;
    return (
      groupId: await resolveGroup(conversationId),
      packages: await resolveKeyPackages(peer),
    );
  }

  @override
  Future<void> submitCommit(SubmitCommit commit) async {
    final previous = _commits[commit.conversationId];
    if (previous != null && previous != commit) {
      throw const ChatConnectionException('commit_conflict');
    }
    _commits[commit.conversationId] = commit.deepCopy();
    submittedCommits.add(commit.deepCopy());
    if (loseCommitReply) {
      loseCommitReply = false;
      throw const ChatConnectionException('realtime_command_timeout');
    }
  }

  Future<void> Function()? onPublish;
  Future<void> Function()? onRealtimeConnect;
  int realtimeConnects = 0;
  Future<void> Function()? beforeResolve, beforeSend;
  ChatDeliveryResult Function(String messageId)? deliveryResult;
  Completer<List<ChatMailboxMessage>>? fetch;
  Completer<void>? emptyMailbox;
  Completer<void>? drainedMailbox;
  Completer<void>? enteredFetch;
  Future<void> Function()? beforeMailboxAck;
  Future<void> Function()? beforePushRegistration;
  int pushRegistrations = 0;
  Future<void> Function(ChatServiceEvent)? onEvent;
  int fetches = 0,
      activeFetches = 0,
      maximumActive = 0,
      pageSize = 100,
      closes = 0;
  @override
  String? lastRealtimeDiagnosticCode;
  @override
  Future<void> connect() async {
    await provider();
  }

  @override
  Future<void> dispose() async {
    closes++;
  }

  @override
  Future<void> publishKeyPackage(MlsKeyPackage keyPackage) async {
    await onPublish?.call();
    published.add(keyPackage);
  }

  @override
  Future<void> registerPushEndpoint({
    required String pushProvider,
    required String pushToken,
    required String? apnsEnvironment,
    required int expiresAtMillis,
  }) async {
    pushRegistrations++;
    await beforePushRegistration?.call();
  }
  @override
  Future<ChatMailboxPage> fetchMailbox({String? cursor}) async {
    fetches++;
    activeFetches++;
    if (activeFetches > maximumActive) {
      maximumActive = activeFetches;
    }
    if (enteredFetch != null && !enteredFetch!.isCompleted) {
      enteredFetch!.complete();
    }
    try {
      String key(ChatMailboxMessage m) =>
          '${m.createdAtMillis.toString().padLeft(16, '0')}/${m.messageId}';
      final available =
          messages
              .where((m) => cursor == null || key(m).compareTo(cursor) > 0)
              .toList()
            ..sort((a, b) => key(a).compareTo(key(b)));
      final result = fetch == null
          ? available.take(pageSize).toList()
          : await fetch!.future;
      final next =
          fetch == null && result.isNotEmpty && available.length > result.length
          ? key(result.last)
          : null;
      if (next == null && emptyMailbox != null && !emptyMailbox!.isCompleted) {
        emptyMailbox!.complete();
      }
      return (messages: result, nextCursor: next, blocked: blockedMailbox);
    } finally {
      activeFetches--;
    }
  }

  ChatConnectionException? blockedMailbox;

  @override
  Future<void> acknowledgeMailbox(List<String> ids) async {
    final stored = await store.readMessages(
      ownerUserId: ownerUserId,
      currentAccountId: ownerAccountId,
      conversationId: ChatRuntime.directConversationId('user-a', 'user-b'),
    );
    // 真实 Isar 查询证明 ACK 时已经落库，不以字符串合同替代。 / Use real Isar queries to prove persistence has completed at ACK time; string-based contract checks are not a substitute.
    expect(
      {
        ...stored.map((message) => message.messageId),
        ...handshakeIds,
      }.containsAll(ids),
      isTrue,
    );
    expect(ids.length, lessThanOrEqualTo(100));
    await beforeMailboxAck?.call();
    acknowledged.add(List.of(ids));
    messages.removeWhere((message) => ids.contains(message.messageId));
    final drained = drainedMailbox;
    if (messages.isEmpty && drained != null && !drained.isCompleted) {
      drained.complete();
    }
  }

  @override
  Future<Future<void> Function()> connectRealtime({
    required Future<void> Function(ChatServiceEvent event) onEvent,
    Future<void> Function()? onDisconnected,
  }) async {
    realtimeConnects++;
    await onRealtimeConnect?.call();
    this.onEvent = onEvent;
    return () async {
      this.onEvent = null;
    };
  }

  int uploads = 0, downloads = 0, resolutions = 0;
  List<MlsKeyPackage> remotePackages = [];
  final exactResolutions = <({String user, String device})>[];
  Future<List<MlsKeyPackage>> Function(String user, String device)?
  resolveDevice;
  Future<void> Function()? onUpload, onDownload;
  Future<void> Function(File cipher)? acceptUpload;
  Future<void> Function(File target, int bytes, String hash)? acceptDownload;
  FutureOr<void> Function(List<int> bytes)? acceptDelivery;
  final attachmentAcks = <({String owner, String id})>[];
  Future<void> Function()? beforeAttachmentAck;
  @override
  Future<void> uploadEncryptedAttachment({
    required String attachmentId,
    required List<String> recipientUserIds,
    required File cipherFile,
    required int cipherByteSize,
    required String cipherSha256,
    required int createdAtMillis,
    ChatGroupAttachmentUpload? group,
  }) async {
    uploads++;
    await onUpload?.call();
    if (acceptUpload case final accept?) {
      await accept(cipherFile);
      return;
    }
    throw StateError('synthetic paused upload');
  }

  @override
  Future<void> downloadEncryptedAttachment({
    required String ownerCid,
    required String attachmentId,
    required File target,
    required int expectedByteSize,
    required String expectedSha256,
    int firstChunk = 0,
  }) async {
    downloads++;
    await onDownload?.call();
    if (acceptDownload case final accept?) {
      await accept(target, expectedByteSize, expectedSha256);
      return;
    }
    throw StateError('synthetic paused download');
  }

  @override
  Future<void> acknowledgeAttachment(
    String ownerCid,
    String attachmentId,
  ) async {
    await beforeAttachmentAck?.call();
    attachmentAcks.add((owner: ownerCid, id: attachmentId));
  }

  @override
  Future<({List<MlsKeyPackage> packages, String cursor})> resolveGroupKeyPage(GroupKeyPage query) async {
    final targets = query.invitees.toSet();
    final packages = remotePackages.where((key) => !query.invitation || targets.contains(key.userId)).toList()
      ..sort((a, b) {
        final cid = a.userId.compareTo(b.userId);
        return cid == 0 ? a.deviceId.compareTo(b.deviceId) : cid;
      });
    return (packages: packages, cursor: '');
  }

  @override
  Future<List<MlsKeyPackage>> resolveKeyPackages(
    String userId, {
    String? deviceId,
  }) async {
    await beforeResolve?.call();
    resolutions++;
    if (deviceId != null) {
      exactResolutions.add((user: userId, device: deviceId));
      if (resolveDevice case final resolve?) return resolve(userId, deviceId);
    }
    return (userId == ownerUserId ? published : remotePackages)
        .where((package) => deviceId == null || package.deviceId == deviceId)
        .toList();
  }

  @override
  Future<ChatDeliveryResult> sendEncryptedMessage({
    required String messageId,
    required List<int> messageBytes,
    required String recipientUserId,
    required String recipientDeviceId,
  }) async {
    await beforeSend?.call();
    if (acceptDelivery case final accept?) await accept(messageBytes);
    return deliveryResult?.call(messageId) ??
        ChatDeliveryResult(
          messageId: messageId,
          state: ChatMessageDeliveryState.sent,
        );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected transport operation');
}

final class _Fixture {
  _Fixture(this.root, this.host, this.crypto, this.store, this.appPush);
  final Directory root;
  final _HostRuntimeSync host;
  final _Crypto crypto;
  final ChatStore store;
  final AppPushService? appPush;
  late _TransportRuntimeSync transport;
  int transportCreates = 0;
  late final ChatRuntime runtime = createRuntime();

  ChatRuntime createRuntime() => TestChatRuntime(
    host: host,
    store: store,
    appPushService: appPush,
    documentsDirectoryProvider: () async => root,
    stateStoreFactory: (user) async => MlsStateStore(
      root,
      ownerUserId: user,
      debugCallJson: (input) => {
        'user_id': user,
        'device_id': _device,
        'public_key': '0x$_device',
      },
    ),
    cryptoFactory: (_, _) => crypto,
    transportFactory: ({required identity, required accessProvider}) {
      transportCreates++;
      return transport = _TransportRuntimeSync(
        accessProvider,
        store,
        directGroup: _directGroup,
      );
    },
  );
  static Future<_Fixture> create({AppPushService? appPush}) async {
    final temporary = await Directory.systemTemp.createTemp(
      'chat-runtime-sync-',
    );
    final fixture = _Fixture(
      Directory(await temporary.resolveSymbolicLinks()),
      _HostRuntimeSync(),
      _Crypto(),
      ChatStore(),
      appPush,
    );
    addTearDown(() async {
      await fixture.runtime.close();
      await fixture.root.delete(recursive: true);
    });
    return fixture;
  }
}

ChatAccess _packageTestAccess() => ChatAccess(
  realtimeUrl: Uri.parse('wss://chat.example.test/api/citizenserve/chat/realtime'),
  accessToken: 'synthetic-token',
  expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
);

final class _MailboxSocket implements ChatSocket {
  final _events = StreamController<Object?>();
  String? failure;

  @override
  String get protocol => 'chat';

  @override
  Stream<Object?> get events => _events.stream;

  void ready() => _events.add(ChatFrame(ready: Ready()).writeToBuffer());

  @override
  void add(List<int> bytes) {
    final frame = ChatFrame.fromBuffer(bytes);
    final publication = frame.whichBody() == ChatFrame_Body.publishKeyPackage;
    if (!publication) {
      expect(frame.whichBody(), ChatFrame_Body.syncMessages);
    }
    final code = failure;
    _events.add((code == null
        ? publication
            ? ChatFrame(success: Success(
                kind: 'key_package.published',
                ids: [frame.publishKeyPackage.keyPackage.keyPackageRef],
              ))
            : ChatFrame(messageBatch: MessageBatch())
        : ChatFrame(failure: Failure(code: code))).writeToBuffer());
  }

  @override
  Future<void> close() => _events.close();
}

// 仅延迟真实Rust MLS已生成的附件帧；不替代任何密码学、受众或存储检查。 / Only delay the attachment frames generated by the real Rust MLS; do not replace any cryptography, audience or storage checks.
class _SlowNative extends MlsCrypto {
  _SlowNative({required super.identity, required super.stateStore});
  Completer<void>? release;
  final encrypted = Completer<void>();
  String? attachmentGroup;
  @override
  Future<MlsWireMessage> groupCreateMessage(
    String groupId,
    List<int> plaintext,
  ) async {
    final result = await super.groupCreateMessage(groupId, plaintext);
    if (groupId.startsWith('attachment:') && release != null) {
      attachmentGroup = groupId;
      if (!encrypted.isCompleted) {
        encrypted.complete();
      }
      await release!.future;
    }
    return result;
  }
}

const _conversation = 'dm:user-a:user-b';
ChatContent _media({bool incoming = false, String id = 'attachment-a'}) {
  final sender = incoming ? 'user-b:${'b' * 64}' : 'user-a:$_device';
  return ChatContent.media(
    kind: ChatMessageKind.file,
    attachmentId: id,
    fileName: 'source.bin',
    mime: 'application/octet-stream',
    byteSize: 1,
    attachmentChatEpoch: 1,
    attachmentGroupId: MlsAttachment.groupId(sender, id),
    attachmentWelcome: 'AQ',
    attachmentMemberIdentities: ['user-a:$_device', 'user-b:${'b' * 64}'],
    senderIdentity: sender,
    attachmentChunkCount: 1,
    plainSha256: 'a' * 64,
    cipherByteSize: 2,
    cipherSha256: 'b' * 64,
  );
}

ChatBinding get _binding => ChatBinding(
  userId: _accountRuntimeSync.userId,
  accountId: _accountRuntimeSync.accountId,

  bindingScope: _accountRuntimeSync.bindingScope,
);
Future<ChatBindingFenceToken> _seedMedia(
  _Fixture fixture, {
  bool group = false,
  bool text = false,
  String attachmentId = 'attachment-a',
}) async {
  await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
  final token = await fixture.store.captureBindingFenceToken(_binding),
      conversation = group ? 'grp:test' : _conversation;
  await fixture.store.savePendingOutgoingMessage(
    bindingToken: token,
    ownerUserId: _accountRuntimeSync.userId,
    currentAccountId: _accountRuntimeSync.accountId,
    localMessageId: 'pending:$attachmentId',
    conversationId: conversation,
    recipientUserId: group ? conversation : 'user-b',
    messageKind: ChatMessageKind.file,
    payload: ChatPayloadCodec.encode(_media(id: attachmentId)),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
  if (text) {
    await fixture.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      localMessageId: 'pending:text',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('ordinary text')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch + 1,
    );
  }
  return token;
}

class _ZeroLimit implements ChatMediaLimits {
  const _ZeroLimit();
  @override
  int limitForKind(ChatMessageKind kind) => 0;
  @override
  bool exceedsForKind(ChatMessageKind kind, int bytes) => bytes > 0;
}

void _runRuntimeSync() {
  test('缺组报告、设备确认和原组替换分别使用独立协议字段', () {
    final binding = GroupBinding(
      conversationId: _conversation,
      groupId: _directGroup,
    );
    final report = ChatFrame.fromBuffer(
      ChatFrame(reportMissing: binding).writeToBuffer(),
    );
    expect(report.whichBody(), ChatFrame_Body.reportMissing);
    expect(report.reportMissing, binding);
    final confirm = ChatFrame.fromBuffer(
      ChatFrame(confirmMissing: binding).writeToBuffer(),
    );
    expect(confirm.whichBody(), ChatFrame_Body.confirmMissing);
    expect(confirm.confirmMissing, binding);
    final candidate = SubmitCommit(
      conversationId: _conversation,
      operationId: 'recovery',
      groupId: _directGroup.reversed.toList(),
    );
    final recovery = ChatFrame.fromBuffer(
      ChatFrame(
        recoverCommit: RecoverCommit(
          previousGroup: _directGroup,
          commit: candidate,
        ),
      ).writeToBuffer(),
    );
    expect(recovery.whichBody(), ChatFrame_Body.recoverCommit);
    expect(recovery.recoverCommit.previousGroup, _directGroup);
    expect(recovery.recoverCommit.commit, candidate);
  });
  test('离线媒体每批扫一次保护目录，跳过坏长度、链接和非文件', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var scans = 0;
    messenger.setMockMethodCallHandler(SystemProtectedStorage.chatChannel, (call) async {
      expect(call.method, 'prepareDataStorage');
      expect(call.arguments['scope'], 'tree');
      scans++;
      return f.root.path;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemProtectedStorage.chatChannel, null));
    final cache = File(
      '${f.root.path}/chat/by_user/757365722d61/attachments/dm_user-a_user-b/attachment-a/source.bin',
    );
    await cache.parent.create(recursive: true);
    await cache.writeAsBytes([1], flush: true);
    final parent = cache.parent.parent.path;
    final bad = File('$parent/bad/source.bin');
    await bad.parent.create();
    await bad.writeAsBytes([1, 2], flush: true);
    await Directory('$parent/link').create();
    await Link('$parent/link/source.bin').create(cache.path);
    await Link('$parent/linked-parent').create(cache.parent.path);
    await Directory('$parent/directory/source.bin').create(recursive: true);
    final paths = await f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [for (final id in ['attachment-a', 'bad', 'link', 'linked-parent', 'directory', 'missing']) _media(id: id)],
    );
    expect(paths, {'attachment-a': cache.path});
    expect(scans, 1);
    expect(f.transportCreates, 0);
    expect(f.host.enteredAccess.isCompleted, false);
  });
  test('媒体扫描中换绑拒绝旧路径，后续批次等待同一门闩', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final file = File(
      '${f.root.path}/chat/by_user/757365722d61/attachments/dm_user-a_user-b/attachment-a/source.bin',
    );
    await file.parent.create(recursive: true);
    await file.writeAsBytes([1], flush: true);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final entered = Completer<void>();
    final release = Completer<void>();
    var scans = 0;
    messenger.setMockMethodCallHandler(SystemProtectedStorage.chatChannel, (call) async {
      expect(call.arguments['scope'], 'tree');
      scans++;
      entered.complete();
      await release.future;
      return f.root.path;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemProtectedStorage.chatChannel, null));
    Future<Map<String, String>> preview() => f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [_media()],
    );
    final initial = preview();
    Future<Map<String, String>>? queued;
    late final String queuedRef;
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      final before = recentChatTiming().lastWhere((line) =>
          line.contains('stage=user_gate_entered_cached_media '));
      final previous = RegExp(r'\bref=([0-9a-f]{12})').firstMatch(before)![1];
      queued = preview();
      final wait = Stopwatch()..start();
      String? matching;
      while (matching == null && wait.elapsed < const Duration(seconds: 5)) {
        matching = recentChatTiming().where((line) =>
            line.contains('stage=user_gate_queued_cached_media ') &&
            line.contains(' dispatch_ref=$previous')).firstOrNull;
        if (matching == null) await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(matching, isNotNull);
      queuedRef = RegExp(r'\bref=([0-9a-f]{12})').firstMatch(matching!)![1]!;
      await f.store.convergeFinalizedBinding(ChatBinding(
        bindingScope: _binding.bindingScope,
        userId: _binding.userId,
        accountId: 'account-b',
      ));
    } finally {
      release.complete();
    }
    expect(await initial, isEmpty);
    expect(await queued, isEmpty);
    expect(scans, 1);
    expect(f.transportCreates, 0);
    final timing = recentChatTiming();
    final enteredRow = timing.singleWhere((line) =>
        line.contains('stage=user_gate_entered_cached_media ref=$queuedRef '));
    final waitUs = int.parse(RegExp(r'elapsed_us=(\d+)').firstMatch(enteredRow)![1]!);
    expect(waitUs, greaterThan(0));
    final exitRow = timing.singleWhere((line) =>
        line.contains('stage=user_gate_exited_cached_media ref=$queuedRef '));
    final code = RegExp(r'code=([a-z_]+)').firstMatch(exitRow)![1];
    debugPrintSynchronously('media_binding_switch scans=$scans gate_wait_us=$waitUs first_code=$code');
  });
  test('通知邮箱诊断只写脱敏帧引用，保留服务端首错', () async {
    final socket = _MailboxSocket();
    final connection = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => ChatAccess(
        realtimeUrl: Uri.parse('wss://service.test/api/citizenserve/chat/realtime'),
        accessToken: 'test-access',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      ),
      socketConnector: (_, _) async {
        scheduleMicrotask(socket.ready);
        return socket;
      },
    );
    addTearDown(connection.dispose);
    final page = await connection.fetchMailbox(mailboxTrace: 'fixture-mailbox-success');
    expect(page.messages, isEmpty);
    socket.failure = 'storage_unavailable';
    await expectLater(
      connection.fetchMailbox(mailboxTrace: 'fixture-mailbox-failure'),
      throwsA(isA<ChatConnectionException>().having((error) => error.code, 'code', 'storage_unavailable')),
    );
    final rows = recentChatTiming();
    String ref(String value) => sha256.convert(utf8.encode(value)).toString().substring(0, 12);
    for (final (raw, code) in [
      ('fixture-mailbox-success', null),
      ('fixture-mailbox-failure', 'storage_unavailable'),
    ]) {
      final reference = ref(raw);
      final referenceField = RegExp(r'\bref=' + reference + r'(?: |$)');
      final trace = rows.where(referenceField.hasMatch).toList();
      expect(trace, [
        endsWith('stage=mailbox_frame_sent ref=$reference'),
        endsWith('stage=mailbox_frame_reply ref=$reference'
            '${code == null ? '' : ' code=$code'}'),
      ]);
      expect(trace.join(), isNot(contains(raw)));
    }
  });
  test('KeyPackage 发布诊断关联发帧、回包和首错', () async {
    final socket = _MailboxSocket();
    var connections = 0;
    final connection = ChatConnection(
      identity: const ChatDevice(userId: 'user-a', deviceId: 'device-a'),
      accessProvider: () async => ChatAccess(
        realtimeUrl: Uri.parse('wss://service.test/api/citizenserve/chat/realtime'),
        accessToken: 'test-access',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      ),
      socketConnector: (_, _) async {
        connections++;
        scheduleMicrotask(socket.ready);
        return socket;
      },
    );
    addTearDown(connection.dispose);
    final keyPackage = await _Crypto().createKeyPackage(connection.identity);
    await expectLater(
      connection.publishKeyPackage(keyPackage, afterMailbox: true),
      throwsA(isA<ChatConnectionException>()
          .having((error) => error.code, 'code', 'key_package_mailbox_not_ready')),
    );
    expect(connections, 0);
    final previous = recentChatTiming().toSet();
    await connection.publishKeyPackage(keyPackage);
    socket.failure = 'storage_unavailable';
    await expectLater(
      connection.publishKeyPackage(keyPackage),
      throwsA(isA<ChatConnectionException>()
          .having((error) => error.code, 'code', 'storage_unavailable')),
    );
    final rows = recentChatTiming()
        .where((row) => !previous.contains(row) &&
            row.contains('stage=key_package_publish_'))
        .toList();
    expect(rows, hasLength(4));
    final reference = RegExp(r'\bref=([0-9a-f]{12})\b');
    for (final offset in [0, 2]) {
      final id = reference.firstMatch(rows[offset])!.group(1);
      expect(rows[offset], contains('stage=key_package_publish_frame_sent ref=$id'));
      expect(rows[offset + 1],
          contains('stage=key_package_publish_frame_reply ref=$id'));
      expect(rows[offset + 1], contains(RegExp(r'\belapsed_us=\d+')));
    }
    expect(rows[1], isNot(contains(' code=')));
    expect(rows[3], contains('code=storage_unavailable'));
    expect(rows.join(), isNot(contains(keyPackage.keyPackageRef)));
    socket.failure = null;
    await connection.fetchMailbox();
    await connection.publishKeyPackage(keyPackage, afterMailbox: true);
    expect(connections, 1);
    debugPrintSynchronously('key_package_publish receipt=key_package.published '
        'first_code=storage_unavailable ${rows[1].split('elapsed_us=').last}us');
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedChatIsar();
  test('聊天初始化及发布续期可回调同一实例的真实MLS身份与认证证明', () async {
    final temporary = await Directory.systemTemp.createTemp('context-auth-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final state = await Directory('${root.path}/mls').create();
    final host = _HostRuntimeSync()
      ..account = ChatRuntimeAccount(
        hostIndex: 0,
        bindingScope: _accountRuntimeSync.bindingScope,
        chainId: 'fixture-chain',
        userId: _accountRuntimeSync.userId,

        accountId: '0x${'b' * 64}',
        displayName: 'A',
      );
    final store = ChatStore();
    late _TransportRuntimeSync transport;
    final runtime = TestChatRuntime(
      host: host,
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (user) async =>
          MlsStateStore(state, ownerUserId: user),
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _TransportRuntimeSync(accessProvider, store)
            ..onPublish = () async {
              await accessProvider();
            },
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    final proofs = <MlsAuthenticationProof>[];
    host.authenticate = (identity) async {
      final local = await runtime.readLocalMlsIdentity();
      expect(local.deviceId, identity.deviceId);
      final proof = await runtime.createMlsAuthenticationProof(
        createAuthenticationRequest(),
      );
      expect(proof.toJson()['public_key'], local.publicKey);
      expect(proof.toJson()['device_id'], identity.deviceId);
      proofs.add(proof);
    };
    await Future.wait([
      runtime.ensureReady(host.account.accountId),
      runtime.ensureReady(host.account.accountId),
    ]);
    expect(proofs, hasLength(2));
    expect(transport.published, hasLength(1));
    expect(
      transport.published.single.deviceId,
      proofs.first.toJson()['device_id'],
    );
    expect(
      await MlsStateStore(
        state,
        ownerUserId: _accountRuntimeSync.userId,
      ).pendingResults(null),
      isEmpty,
    );
    final before = await runtime.readLocalMlsIdentity();
    await runtime.invalidateAccount(host.account.accountId);
    await runtime.ensureReady(host.account.accountId);
    final after = await runtime.readLocalMlsIdentity();
    expect(after.deviceId, before.deviceId);
    expect(proofs, hasLength(3));
    final peerState = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peer = await peerState.prepareIdentity();
    transport.remotePackages = [
      await MlsCrypto(
        identity: peer,
        stateStore: peerState,
      ).createKeyPackage(peer),
    ];
    var commandProofs = 0;
    Future<void> authenticateCommand() async {
      final identity = await runtime.readLocalMlsIdentity();
      final proof = await runtime.createMlsAuthenticationProof(
        createAuthenticationRequest(),
      );
      expect(proof.toJson()['device_id'], identity.deviceId);
      commandProofs++;
    }

    transport.beforeResolve = authenticateCommand;
    transport.beforeSend = authenticateCommand;
    final token = await store.captureBindingFenceToken(
      ChatBinding(
        userId: host.account.userId,
        accountId: host.account.accountId,

        bindingScope: host.account.bindingScope,
      ),
    );
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: host.account.userId,
      currentAccountId: host.account.accountId,
      localMessageId: 'pending:authentication-retry',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(
        ChatContent.text('retry after reconnect'),
      ),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    transport.loseCommitReply = true;
    await expectLater(
      runtime.retryOutgoing(recipientUserId: 'user-b'),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(transport.submittedCommits, hasLength(1));
    final original = transport.submittedCommits.single;
    expect(
      await runtime.retryOutgoing(recipientUserId: 'user-b'),
      greaterThan(0),
    );
    expect(transport.submittedCommits, [original, original]);
    expect(commandProofs, greaterThanOrEqualTo(2));
    expect(
      await store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: host.account.userId,
        currentAccountId: host.account.accountId,
      ),
      isEmpty,
    );
  });
  test('许可网络等待不占用MLS身份文件锁，失败后可用原设备重试', () async {
    final fixture = await _Fixture.create();
    fixture.host.access = Completer<ChatAccess>();
    final rejected = expectLater(
      fixture.runtime.ensureReady(_accountRuntimeSync.accountId),
      throwsStateError,
    );
    await fixture.host.enteredAccess.future;
    final identity = await fixture.runtime.readLocalMlsIdentity().timeout(
      const Duration(seconds: 2),
    );
    expect(identity.deviceId, _device);
    fixture.host.access!.completeError(
      StateError('synthetic connection failure'),
    );
    await rejected;
    expect(fixture.transport.closes, 1);
    expect(fixture.transport.published, isEmpty);
    fixture.host.access = null;
    await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
    expect(fixture.transport.published.single.deviceId, identity.deviceId);
  });
  for (final stage in ['access', 'publication']) {
    for (final changed in [
      'account',
      'user',
      'domain',
      'host',
      'generation',
      'fence',
      'close',
    ]) {
      test('$stage等待期间$changed变化，旧上下文失败并回收传输', () async {
        final fixture = await _Fixture.create();
        fixture.host.access = Completer<ChatAccess>();
        final rejected = expectLater(
          fixture.runtime.ensureReady(_accountRuntimeSync.accountId),
          throwsStateError,
        );
        await fixture.host.enteredAccess.future;
        final releasePublication = Completer<void>();
        final enteredPublication = Completer<void>();
        fixture.transport.onPublish = () async {
          enteredPublication.complete();
          await releasePublication.future;
        };
        final access = ChatAccess(
          realtimeUrl: Uri.parse(
            'wss://chat.example.test/api/citizenserve/chat/realtime',
          ),
          accessToken: 'synthetic-token',
          expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
        );
        if (stage == 'publication') {
          fixture.host.access!.complete(access);
          await enteredPublication.future;
        }
        Future<void>? stopping;
        if (changed == 'close') {
          stopping = fixture.runtime.close();
        } else if (changed == 'generation') {
          stopping = fixture.runtime.invalidateAccount(
            _accountRuntimeSync.accountId,
          );
        } else if (changed == 'fence') {
          await fixture.store.convergeFinalizedBinding(
            ChatBinding(
              userId: _accountRuntimeSync.userId,
              accountId: 'account-b',

              bindingScope: _accountRuntimeSync.bindingScope,
            ),
          );
        } else {
          fixture.host.account = ChatRuntimeAccount(
            hostIndex: changed == 'host' ? 1 : _accountRuntimeSync.hostIndex,
            chainId: 'fixture-chain',
            bindingScope: changed == 'domain'
                ? 'other'
                : _accountRuntimeSync.bindingScope,
            userId: changed == 'user' ? 'user-b' : _accountRuntimeSync.userId,

            accountId: changed == 'account'
                ? 'account-b'
                : _accountRuntimeSync.accountId,
            displayName: 'A',
          );
        }
        if (stage == 'access') {
          fixture.host.access!.complete(access);
        }
        releasePublication.complete();
        await rejected;
        if (stopping != null) {
          await stopping;
        }
        expect(fixture.transport.closes, 1);
        if (stage == 'access') {
          expect(fixture.transport.published, isEmpty);
        }
      });
    }
  }
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('普通消息未入队时，本机诊断保留失败接口和安全错误码', () async {
    final f = await _Fixture.create();
    for (final (request, status, errorCode, diagnostic) in [
      (
        SquareAuthenticationRequest.session,
        503,
        'session_unavailable',
        'http=503 error_code=session_unavailable',
      ),
      (
        SquareAuthenticationRequest.deviceChallenge,
        422,
        'invalid_device_challenge',
        'http=422 error_code=invalid_device_challenge',
      ),
      (
        SquareAuthenticationRequest.deviceRegistration,
        503,
        'synthetic-private-detail',
        'http=503 error_code=none',
      ),
      (
        SquareAuthenticationRequest.session,
        null,
        'network_unavailable',
        'http=none transport_code=network_unavailable',
      ),
    ]) {
      final error = SquareAuthenticationException(
        request,
        SquareApiException(
          'synthetic-private-body',
          statusCode: status,
          errorCode: errorCode,
        ),
      );
      f.host.authorizeSend = () async => throw error;
      await expectLater(
        f.runtime.sendText(
          peerUserId: 'user-b',
          conversationId: _conversation,
          text: 'synthetic-private-message',
        ),
        throwsA(same(error)),
      );
      final row = recentChatTiming().last;
      expect(row, contains('stage=pending_authorization '));
      expect(
        row,
        contains(
          'method=POST route=${request.route} operation=${request.name} $diagnostic',
        ),
      );
      expect(row, isNot(contains('synthetic-private')));
      expect(f.transportCreates, 0);
    }
  });
  test('选文件分别保留授权和系统选择器的首错及脱敏引用', () async {
    final f = await _Fixture.create();
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    int nativeCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickFile');
      nativeCalls++;
      throw PlatformException(code: 'file_picker_failed', message: 'private fixture');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<ChatPickedFile?> pick() => f.runtime.pickAttachmentForUser(
      userId: f.host.account.userId,
      accountId: f.host.account.accountId,
      isCurrent: () => true,
    );
    const denial = SquareApiException(
      'private fixture',
      errorCode: 'attachment_membergate_required',
    );
    f.host.authorizeAttachment = () async => throw denial;
    await expectLater(pick(), throwsA(same(denial)));
    expect(nativeCalls, 0);
    expect(recentChatTiming().last, contains('code=attachment_membergate_required'));
    f.host.authorizeAttachment = () async => true;
    await expectLater(
      pick(),
      throwsA(isA<ChatFilePickerException>().having(
        (error) => error.code, 'code', 'file_picker_failed',
      )),
    );
    expect(nativeCalls, 1);
    final rows = recentChatTiming();
    final picker = rows.lastWhere(
      (row) => row.contains('stage=attachment_picker_result'),
    );
    final reference = RegExp(r'ref=[a-f0-9]{12}').stringMatch(picker)!;
    expect(picker, contains('code=file_picker_failed'));
    expect(
      rows.where((row) => row.contains(reference)),
      [contains('stage=attachment_picker_authorization'), picker],
    );
    expect(rows.where((row) => row.contains(reference)).join(),
        isNot(contains('private fixture')));
  });
  test('HTTP 200 的会员规格无效时普通消息仍入队并记录首错', () async {
    final f = await _Fixture.create();
    final user = f.host.account.userId;
    final source = FakeMlsAuthentication(cidNumber: user);
    final expected = fakeSquareSession(testMlsAccountId, cidNumber: user);
    final plan = membergatePlanFixture('freedom');
    (plan['plan'] as Map)['group_member_limit'] = 'synthetic-private';
    final previousGate = SquareApiClient.resourceGate;
    SquareApiClient.resourceGate = MembershipResourceGate();
    addTearDown(() => SquareApiClient.resourceGate = previousGate);
    final requests = <String>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request.url.path);
        return http.Response(jsonEncode({
          ...fakeMlsSession(cidNumber: user),
          'gate': {...preflightGateFixture(expected), 'plans': [plan]},
        }), 200);
      }),
    );
    addTearDown(api.close);
    Future<SquareSession> session() => api.ensureSession(
      accountId: testMlsAccountId,
      authentication: source,
    );
    f.host.authorizeSend = () async {
      final current = await session();
      return current.isUsable && current.cidNumber == user;
    };
    await f.runtime.sendText(
      peerUserId: 'user-b',
      conversationId: _conversation,
      text: 'fixture message',
    );
    final rows = recentChatTiming();
    final started = rows.lastWhere((row) => row.contains('stage=pending_start '));
    final reference = started.split(' ref=').last;
    expect(rows, contains(matches('stage=pending_ready ref=$reference')));
    final diagnostics = rows.where(
      (row) => row.contains('http=200 parse_code=group_member_limit_invalid'),
    );
    expect(diagnostics.single, contains('route=/api/citizenserve/user/sessions'));
    expect(diagnostics.single, isNot(contains('synthetic-private')));
    expect((await session()).isUsable, isTrue);
    expect(requests, ['/api/citizenserve/user/sessions']);
    expect(MembershipAccess.cachedGroupMemberLimit(user), isNull);
    expect(await MembershipAccess.cachedAttachmentAuthorized(
      user: expected.userIdentity,
      accountId: expected.accountId,
    ), isFalse);
  });
  test('已签转账先显示待发卡片，实际投递仍等发送授权', () async {
    final f = await _Fixture.create();
    final authorization = Completer<bool>();
    addTearDown(() {
      if (!authorization.isCompleted) authorization.complete(false);
    });
    f.host.authorizeSend = () => authorization.future;
    final payer = '0x${'bb' * 32}';
    f.host.account = ChatRuntimeAccount(
      hostIndex: _accountRuntimeSync.hostIndex,
      bindingScope: _accountRuntimeSync.bindingScope,
      chainId: 'fixture-chain',
      userId: _accountRuntimeSync.userId,

      accountId: payer,
      displayName: _accountRuntimeSync.displayName,
    );
    final transfer = WalletTransferReference(
      genesisHash: _accountRuntimeSync.bindingScope,
      txHash: '0x${'cc' * 32}',
      payerAccount: payer,
      recipientAccount: '0x${'dd' * 32}',
      amountFen: BigInt.from(100),
    );
    await f.runtime
        .sendTransfer(
          senderUserId: _accountRuntimeSync.userId,
          peerUserId: 'user-b',
          conversationId: _conversation,
          transfer: transfer,
        )
        .timeout(const Duration(seconds: 2));
    final saved = (await f.store.readMessages(
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: payer,
      conversationId: _conversation,
    )).single;
    expect(saved.messageKind, ChatMessageKind.transfer);
    expect(saved.deliveryState, ChatMessageDeliveryState.queued);
    expect(ChatPayloadCodec.decode(saved.plaintext!).transfer, transfer);
    expect(authorization.isCompleted, isFalse);
    authorization.complete(false);
  });
  for (final group in [false, true]) {
    test('运行时${group ? '群聊' : '单聊'}发送先等待授权，拒绝不处理/落盘/上传', () async {
      final f = await _Fixture.create(), gate = Completer<bool>();
      f.host.authorizeAttachment = () => gate.future;
      const draft = ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'source.bin',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 1,
      );
      final pending = group
          ? f.runtime.sendGroupAttachment(groupId: 'grp:test', media: draft)
          : f.runtime.sendMedia(
              peerUserId: 'user-b',
              conversationId: _conversation,
              media: draft,
            );
      final denied = expectLater(pending, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      expect(f.host.checks.map((c) => c.refresh), [true]);
      expect(f.transportCreates, 0);
      gate.complete(false);
      await denied;
      expect(f.transportCreates, 0);
    });
    test('运行时${group ? '群聊' : '单聊'}授权返回后仍执行原大小限制', () async {
      final f = await _Fixture.create();
      f.host.authorizeAttachment = () async {
        f.host.limits = const TestChatMediaLimits(maximumBytes: 47);
        return true;
      };
      const draft = ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'source.bin',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 48,
      );
      await expectLater(
        group
            ? f.runtime.sendGroupAttachment(groupId: 'grp:test', media: draft)
            : f.runtime.sendMedia(
                peerUserId: 'user-b',
                conversationId: _conversation,
                media: draft,
              ),
        throwsA(isA<ChatMediaTooLargeException>()),
      );
      expect(f.transportCreates, 0);
    });
    test('已入队${group ? '群聊' : '单聊'}附件刷新被拒后保留原 ID 且不上传', () async {
      final f = await _Fixture.create(),
          token = await _seedMedia(f, group: group, text: !group);
      final refreshed = Completer<void>();
      f.host.authorizeAttachment = () async {
        if (f.host.checks.last.refresh && !refreshed.isCompleted) {
          refreshed.complete();
        }
        return false;
      };
      await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
      await refreshed.future.timeout(const Duration(seconds: 2));
      expect(f.transport.uploads, 0);
      expect(f.host.checks.where((c) => c.refresh), hasLength(1));
      expect(f.host.checks.every((c) => c.device == _device), isTrue);
      final pending = await f.store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: _accountRuntimeSync.userId,
        currentAccountId: _accountRuntimeSync.accountId,
      );
      expect(
        pending.any((p) => p.localMessageId == 'pending:attachment-a'),
        isTrue,
      );
      if (!group) {
        expect(
          f.transport.resolutions,
          greaterThan(0),
          reason: '未知附件不阻止后续普通文字走原流程',
        );
      }
    });
  }
  test('同账户两条待发附件共享刷新，失败均保留原 ID', () async {
    final f = await _Fixture.create();
    final token = await _seedMedia(f);
    await _seedMedia(f, group: true, attachmentId: 'attachment-b');
    final refresh = Completer<bool>();
    final joined = Completer<void>(), entered = Completer<void>();
    f.host.authorizeAttachment = () {
      if (f.host.checks.last.refresh && !entered.isCompleted) {
        entered.complete();
      }
      if (f.host.checks.where((c) => !c.refresh).length >= 2 &&
          !joined.isCompleted) {
        joined.complete();
      }
      return f.host.checks.last.refresh ? refresh.future : Future.value(false);
    };
    final rejected = expectLater(
      f.runtime.retryOutgoing(),
      throwsA(isA<Exception>()),
    );
    try {
      await Future.wait([
        joined.future,
        entered.future,
      ]).timeout(const Duration(seconds: 2));
      expect(f.host.checks.where((c) => c.refresh), hasLength(1));
    } finally {
      refresh.complete(false);
    }
    await rejected;
    final pending = await f.store.readPendingOutgoingMessages(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
    );
    expect(
      pending.map((item) => ChatPayloadCodec.decode(item.payload).attachmentId),
      unorderedEquals(['attachment-a', 'attachment-b']),
    );
    expect(f.transport.uploads, 0);
  });
  test('授权等待期间账户revision变化，旧结果不继续加密', () async {
    final f = await _Fixture.create(), gate = Completer<bool>();
    f.host.authorizeAttachment = () => gate.future;
    final pending = f.runtime.sendMedia(
      peerUserId: 'user-b',
      conversationId: _conversation,
      media: const ChatMediaDraft(
        kind: ChatMessageKind.file,
        fileName: 'x',
        contentType: 'application/octet-stream',
        sourcePath: '/not-read',
        byteSize: 1,
      ),
    );
    final rejected = expectLater(pending, throwsA(isA<StateError>()));
    await Future<void>.delayed(Duration.zero);
    f.host.account = const ChatRuntimeAccount(
      hostIndex: 0,
      bindingScope: 'changed',
      chainId: 'fixture-chain',
      userId: 'user-a',

      accountId: 'account-a',
      displayName: 'A',
    );
    gate.complete(true);
    await rejected;
    expect(f.transportCreates, 0);
  });
  test('未持久化的附件控制消息不能进入下载', () async {
    final f = await _Fixture.create();
    f.host.attachmentPermit = (_) async => throw StateError('must not ask');
    await expectLater(
      f.runtime.downloadAttachment(
        conversationId: _conversation,
        controlPlaintext: ChatPayloadCodec.encode(_media(incoming: true)),
      ),
      throwsStateError,
    );
    expect(f.host.checks, isEmpty);
    expect(f.transport.downloads, 0);
  });
  test('页面解析附件未命中时不准备会话、不刷新、不下载', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    f.host.authorizeAttachment = () async => true;
    final paths = await f.runtime.resolveCachedMediaPaths(
      conversationId: _conversation,
      contents: [_media()],
    );
    await f.runtime.close();
    expect(paths, isEmpty);
    expect(f.host.checks, isEmpty);
    expect(f.transportCreates, 0);
  });
  test('实时收件通过基础会话，不查询附件发送资格', () async {
    final f = await _Fixture.create();
    f.host.attachmentPermit = (_) async => throw StateError('must not ask');
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final content = _media(incoming: true);
    f.crypto.senderMemberIdentity = content.senderIdentity!;
    final incoming =
        MlsWireMessage(
          wireBytes: utf8.encode(ChatPayloadCodec.encode(content)),
          conversationId: _conversation,
          groupIdBytes: _directGroup,
          messageKind: MlsMessageKind.application,
        ).toEncryptedMessage(
          messageId: 'incoming-attachment',
          senderUserId: 'user-b',
          senderDeviceId: 'b' * 64,
          recipientUserId: _accountRuntimeSync.userId,
          recipientDeviceId: _device,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        );
    final entered = Completer<void>();
    f.transport.onDownload = () async {
      if (!entered.isCompleted) {
        entered.complete();
      }
    };
    final stop = await f.runtime.startRealtimeSync(onNotice: () async {});
    expect(stop, isNotNull);
    await f.transport.onEvent!(
      ChatMessageAvailableEvent(message: _Message.frame(incoming)),
    );
    await entered.future.timeout(const Duration(seconds: 5));
    await stop!();
    await f.runtime.close();
    expect(f.transport.downloads, 1);
    expect(f.host.checks, isEmpty);
  });
  test('普通文字持久入口不调用附件授权', () async {
    final f = await _Fixture.create();
    f.host.authorizeAttachment = () async => throw StateError('must not ask');
    await f.runtime.sendText(
      peerUserId: 'user-b',
      conversationId: _conversation,
      text: 'ordinary',
    );
    expect(f.host.checks, isEmpty);
  });
  test('已有私聊先读组和名册才查包，拒绝保留首错和原待发', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    const pendingId = 'pending:device-check';
    await f.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      localMessageId: pendingId,
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('device check')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final readStarted = Completer<void>();
    final requestStarted = Completer<void>();
    f.crypto.beforePendingResults = () async {
      if (!readStarted.isCompleted) readStarted.complete();
      await requestStarted.future.timeout(const Duration(seconds: 2));
    };
    var requests = 0;
    const rejection = ChatConnectionException('realtime_command_timeout');
    f.transport.beforeResolve = () async {
      requests++;
      if (!requestStarted.isCompleted) requestStarted.complete();
      await readStarted.future.timeout(const Duration(seconds: 2));
      throw rejection;
    };
    await expectLater(
      f.runtime.retryOutgoing(),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          rejection.code,
        ),
      ),
    );
    expect(requests, 1);
    expect(f.transport.combinedResolutions, 1);
    expect(f.transport.submittedCommits, isEmpty);
    final pending = await f.store.readPendingOutgoingMessages(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
    );
    expect(pending.single.localMessageId, pendingId);

    // 首次查询回传绑定后，沿原待发验证下一次只在读完名册后查包。
    f.transport.beforeResolve = null;
    await expectLater(
      f.runtime.retryOutgoing(),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          'key_package_unavailable',
        ),
      ),
    );
    expect(f.transport.combinedResolutions, 2);
    final rosterRead = Completer<void>();
    final continueRead = Completer<void>();
    addTearDown(() {
      if (!continueRead.isCompleted) continueRead.complete();
    });
    var reads = 0;
    f.crypto.beforePendingResults = () async {
      if (++reads == 2) {
        rosterRead.complete();
        await continueRead.future;
      }
    };
    var slowQueries = 0;
    f.transport.beforeResolve = () async {
      slowQueries++;
      expect(continueRead.isCompleted, isTrue);
      throw rejection;
    };
    final failed = expectLater(
      f.runtime.retryOutgoing(),
      throwsA(
        isA<ChatConnectionException>().having(
          (error) => error.code,
          'code',
          rejection.code,
        ),
      ),
    );
    await rosterRead.future.timeout(const Duration(seconds: 2));
    expect(slowQueries, 0);
    continueRead.complete();
    await failed;
    expect(slowQueries, 1);
    expect(f.transport.combinedResolutions, 2);
    final reference = sha256.convert(utf8.encode(pendingId)).toString().substring(0, 12);
    final lookup = recentChatTiming().singleWhere(
      (row) => row.contains('stage=direct_key_package_roundtrip ref=$reference '),
    );
    expect(lookup, matches(r'elapsed_us=\d+ code=realtime_command_timeout'));
  });
  test('已知私聊在连接就绪后先查一次包，待发复用已核验名册', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    const pending = 'pending:prepared-roster';
    final token = await f.store.captureBindingFenceToken(_binding);
    await f.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      localMessageId: pending,
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('fixture')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    await expectLater(
      f.runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>().having(
        (error) => error.code, 'code', 'key_package_unavailable',
      )),
    );
    final prior = f.transport.resolutions;
    f.transport.remotePackages = [
      await f.crypto.createKeyPackage(
        const ChatDevice(userId: 'user-b', deviceId: 'device-b'),
      ),
    ];
    f.crypto.allowApplication = true;
    Future<void> precheck() => f.runtime.precheckDirectDevices(
      accountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
      peer: 'user-b',
    );
    final stop = await f.runtime.startRealtimeSync(
      onNotice: () async {},
      onConnectionChanged: (ready) async {
        if (ready) await Future.wait([precheck(), precheck()]);
      },
    );
    expect(stop, isNotNull);
    addTearDown(() => stop!());
    final ref = sha256.convert(utf8.encode(pending)).toString().substring(0, 12);
    final timeout = Stopwatch()..start();
    while (!(await f.store.readMessagesForDisplay(
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
    )).messages.any((row) => row.deliveryState == ChatMessageDeliveryState.sent)) {
      expect(timeout.elapsed, lessThan(const Duration(seconds: 3)));
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(recentChatTiming(), contains(matches('stage=direct_precheck_wait ref=$ref ')));
    expect(f.transport.resolutions - prior, 1);
    expect(f.transport.submittedCommits, isEmpty);
  });
  test('绑定缺组时保留待发，按服务端新绑定应用 Welcome 后发送', () async {
    final temporary = await Directory.systemTemp.createTemp('chat-rejoin-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final selfStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: _accountRuntimeSync.userId,
    );
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final self = await selfStore.prepareIdentity();
    final peer = await peerStore.prepareIdentity();
    final crypto = MlsCrypto(identity: self, stateStore: selfStore);
    final peerCrypto = MlsCrypto(identity: peer, stateStore: peerStore);
    final package = await crypto.createKeyPackage(self);
    final peerPackage = await peerCrypto.createKeyPackage(peer);
    const operation = 'recoverable-welcome';
    final initial = await peerCrypto.withMessage(operation, () async {
      final group = await peerCrypto.createGroup('');
      return (
        id: group.groupId,
        commit: await peerCrypto.addMembers(group.groupId, [package]),
      );
    });
    final now = DateTime.now().millisecondsSinceEpoch;
    final group = mlsGroupIdBytes(initial.id);
    final welcome = mlsCommitMessages(
      operationId: operation,
      conversationId: _conversation,
      groupId: group,
      senderUserId: peer.userId,
      senderDeviceId: peer.deviceId,
      createdAtMillis: now,
      commit: initial.commit.commit.wireBytes,
      priorMembers: initial.commit.priorMemberIdentities,
      welcome: initial.commit.welcome!.wireBytes,
      invitees: initial.commit.welcomeMemberIdentities,
    ).single;
    final store = ChatStore();
    late _TransportRuntimeSync transport;
    final runtime = TestChatRuntime(
      host: _HostRuntimeSync(),
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => selfStore,
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _TransportRuntimeSync(accessProvider, store)
            ..emptyMailbox = Completer<void>()
            ..remotePackages = [peerPackage],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_accountRuntimeSync.accountId);
    final stop = await runtime.startRealtimeSync(onNotice: () async {});
    expect(stop, isNotNull);
    addTearDown(stop!);
    await transport.emptyMailbox!.future;
    final incoming = _Message.frame(welcome);
    await transport.onEvent!(ChatMessageAvailableEvent(message: incoming));
    expect(transport.acknowledged, isEmpty);
    await expectLater(
      crypto.groupState(initial.id),
      throwsA(isA<MlsException>()),
    );
    final previousGroup = List<int>.of(group)..[0] ^= 1;
    transport.directGroup = previousGroup;
    await transport.onEvent!(
      ChatGroupRecoveryEvent(_conversation, previousGroup),
    );
    expect(transport.missingReports, 1);
    expect(transport.recoveredCommits, isEmpty);
    final token = await store.captureBindingFenceToken(_binding);
    const pendingId = 'pending:recoverable-welcome';
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      localMessageId: pendingId,
      conversationId: _conversation,
      recipientUserId: peer.userId,
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('keep pending')),
      createdAtMillis: now,
    );
    Future<List<ChatPendingOutgoingMessage>> pending() =>
        store.readPendingOutgoingMessages(
          bindingToken: token,
          ownerUserId: _accountRuntimeSync.userId,
          currentAccountId: _accountRuntimeSync.accountId,
        );
    var sends = 0;
    transport.beforeSend = () async => sends++;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect((await pending()).single.localMessageId, pendingId);
    expect(transport.submittedCommits, isEmpty);
    expect(sends, 0);

    transport
      ..directGroup = group
      ..messages.add(incoming)
      ..handshakeIds.add(welcome.messageId)
      ..beforeMailboxAck = () async {
        expect((await crypto.groupState(initial.id)).groupId, initial.id);
      };
    final messages = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (line, {wrapWidth}) {
      if (line != null && line.startsWith('[ChatMessage]')) messages.add(line);
    };
    try {
      expect(await runtime.retryOutgoing(), 1);
    } finally {
      debugPrint = previousPrint;
    }
    String stage(String name) =>
        messages.firstWhere((entry) => entry.contains('stage=$name '));
    String reference(String entry, String key) =>
        RegExp(' $key=([a-f0-9]{12})').firstMatch(entry)!.group(1)!;
    final requested = stage('gate_requested');
    final entered = stage('gate_entered');
    final selected = stage('pending_selected');
    final dispatch = reference(requested, 'ref');
    expect(reference(entered, 'ref'), dispatch);
    expect(reference(selected, 'dispatch_ref'), dispatch);
    expect(reference(stage('session_prepare_start'), 'ref'), dispatch);
    expect(reference(stage('session_prepare_end'), 'ref'), dispatch);
    final pendingRef = reference(selected, 'ref');
    for (final name in [
      'group_prepare_start',
      'group_prepare_end',
      'mls_encrypt_start',
      'mls_encrypt_end',
    ]) {
      expect(reference(stage(name), 'ref'), pendingRef);
    }
    expect(reference(stage('queued'), 'pending_ref'), pendingRef);
    expect(messages.join('\n'), isNot(contains('keep pending')));
    expect(messages.join('\n'), isNot(contains(pendingId)));
    expect(transport.acknowledged, [
      [welcome.messageId],
    ]);
    expect(transport.submittedCommits, isEmpty);
    expect(await pending(), isEmpty);
    expect(sends, 1);
  });
  test('双端确认缺组后重建原私聊，恢复回执迟到仍只发一条', () async {
    final temporary = await Directory.systemTemp.createTemp('chat-recovery-');
    final root = Directory(await temporary.resolveSymbolicLinks());
    final senderStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: _accountRuntimeSync.userId,
    );
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peer = await peerStore.prepareIdentity();
    final peerCrypto = MlsCrypto(identity: peer, stateStore: peerStore);
    final key = await peerCrypto.createKeyPackage(peer);
    final store = ChatStore();
    late _TransportRuntimeSync transport;
    final runtime = TestChatRuntime(
      host: _HostRuntimeSync(),
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => senderStore,
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _TransportRuntimeSync(
            accessProvider,
            store,
            directGroup: _directGroup,
          )..remotePackages = [key],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_accountRuntimeSync.accountId);
    final token = await store.captureBindingFenceToken(_binding);
    await store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
      recipientUserId: peer.userId,
      localMessageId: 'pending:group-recovery',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(ChatContent.text('after recovery')),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    var sends = 0;
    transport.beforeSend = () async => sends++;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(transport.missingReports, 1);
    expect(transport.recoveredCommits, isEmpty);
    expect(sends, 0);

    transport
      ..recoveryReady = true
      ..loseCommitReply = true;
    await expectLater(
      runtime.retryOutgoing(),
      throwsA(isA<ChatConnectionException>()),
    );
    final commit = transport.recoveredCommits.single;
    expect(commit.conversationId, _conversation);
    expect(commit.groupId, isNot(_directGroup));
    expect(
      commit.messages.single.deliveries.single.recipient.deviceId,
      peer.deviceId,
    );
    expect(sends, 0);
    expect(await runtime.retryOutgoing(), 1);
    expect(transport.recoveredCommits, hasLength(1));
    expect(sends, 1);

    final identity = await senderStore.prepareIdentity();
    final oldFrame = EncryptedMessage(
      messageId: 'old-group-not-delivered',
      conversationId: _conversation,
      groupId: _directGroup,
      senderUserId: _accountRuntimeSync.userId,
      senderDeviceId: identity.deviceId,
      createdAtMillis: Int64(DateTime.now().millisecondsSinceEpoch),
      deliveries: [
        EncryptedDelivery(
          recipient: Recipient(userId: peer.userId, deviceId: peer.deviceId),
          openmlsCiphertext: [1, 2, 3],
        ),
      ],
    );
    await store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      recipientUserId: peer.userId,
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      message: oldFrame,
      messageBytes: oldFrame.writeToBuffer(),
      plaintext: ChatPayloadCodec.encode(ChatContent.text('old queued text')),
    );
    final attempts = <String>[];
    transport.deliveryResult = (messageId) {
      attempts.add(messageId);
      return messageId == oldFrame.messageId
          ? ChatDeliveryResult(
              messageId: messageId,
              state: ChatMessageDeliveryState.queued,
              errorMessage: 'group_superseded',
            )
          : ChatDeliveryResult(
              messageId: messageId,
              state: ChatMessageDeliveryState.sent,
            );
    };
    var keyLookups = 0;
    transport.beforeResolve = () async {
      if (++keyLookups == 1) {
        await Future<void>.delayed(const Duration(milliseconds: 3150));
      }
    };
    expect(await runtime.retryOutgoing(), 1);
    expect(keyLookups, 1);
    expect(attempts, [oldFrame.messageId, isNot(oldFrame.messageId)]);
    expect(
      await store.readMessages(
        ownerUserId: _accountRuntimeSync.userId,
        currentAccountId: _accountRuntimeSync.accountId,
        conversationId: _conversation,
      ),
      hasLength(2),
    );
    expect(await runtime.retryOutgoing(), 0);
  });
  test('真实MLS长处理后再次授权，拒绝不落待发记录且清理未提交密文', () async {
    final temp = await Directory.systemTemp.createTemp('runtime-auth-real-'),
        root = Directory(await temp.resolveSymbolicLinks());
    final host = _HostRuntimeSync(), store = ChatStore();
    late _TransportRuntimeSync transport;
    late _SlowNative slow;
    final peerStore = MlsStateStore(
      await Directory('${root.path}/peer').create(),
      ownerUserId: 'user-b',
    );
    final peerIdentity = await peerStore.prepareIdentity();
    final peerPackage = await MlsCrypto(
      identity: peerIdentity,
      stateStore: peerStore,
    ).createKeyPackage(peerIdentity, lastResort: true);
    final selfStore = MlsStateStore(
      await Directory('${root.path}/self').create(),
      ownerUserId: 'user-a',
    );
    final selfIdentity = await selfStore.prepareIdentity();
    final runtime = TestChatRuntime(
      host: host,
      store: store,
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async => selfStore,
      cryptoFactory: (identity, state) =>
          slow = _SlowNative(identity: identity, stateStore: state),
      transportFactory: ({required identity, required accessProvider}) =>
          transport = _TransportRuntimeSync(accessProvider, store)
            ..remotePackages = [peerPackage],
    );
    addTearDown(() async {
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ensureReady(_accountRuntimeSync.accountId);
    slow.release = Completer<void>();
    final bytes = utf8.encode(
      'Citizen Chat acceptance Q74 / Android to iPhone\n',
    );
    expect(bytes, hasLength(48));
    final file = await File('${root.path}/source.bin').writeAsBytes(bytes);
    host.authorizeAttachment = () async => host.checks.length == 1;
    final rejected = expectLater(
      runtime.sendMedia(
        peerUserId: 'user-b',
        conversationId: _conversation,
        media: ChatMediaDraft(
          kind: ChatMessageKind.file,
          fileName: 'source.bin',
          contentType: 'application/octet-stream',
          sourcePath: file.path,
          byteSize: bytes.length,
        ),
      ),
      throwsA(isA<StateError>()),
    );
    await slow.encrypted.future.timeout(const Duration(seconds: 10));
    expect(host.checks.length, 1);
    final attachmentId = slow.attachmentGroup!.substring(
      'attachment:user-a:${selfIdentity.deviceId}:'.length,
    );
    expect(RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(attachmentId), isTrue);
    slow.release!.complete();
    await rejected;
    expect(host.checks.map((c) => c.refresh), [true, true]);
    expect(transport.uploads, 0);
    final token = await store.captureBindingFenceToken(_binding);
    expect(
      await store.readPendingOutgoingMessages(
        bindingToken: token,
        ownerUserId: 'user-a',
        currentAccountId: 'account-a',
      ),
      isEmpty,
    );
    expect(
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.cipher')),
      isEmpty,
    );
  });

  for (final (senderUser, receiverUser, direction, voice) in [
    ('user-a', 'user-b', 'Android 到 iOS', false),
    ('user-b', 'user-a', 'iOS 到 Android', false),
    ('user-a', 'user-b', 'Android 到 iOS', true),
    ('user-b', 'user-a', 'iOS 到 Android', true),
  ]) {
    test('$direction 缺包仅复核该设备，移除确认后恢复同一份48字节${voice ? '原语音' : '附件'}', () async {
      final root = await createMlsTestDirectory();
      final sender = await createTestMlsDevice(root, 'sender', cid: senderUser);
      final receiver = await createTestMlsDevice(
        root,
        'receiver',
        cid: receiverUser,
      );
      final retired = await createTestMlsDevice(
        root,
        'retired',
        cid: receiverUser,
      );
      final receiverPackage = await receiver.crypto.createKeyPackage(
        receiver.identity,
      );
      final retiredPackage = await retired.crypto.createKeyPackage(
        retired.identity,
      );
      final crypto = sender.crypto;
      final group = await crypto.withMessage(
        'roster-create',
        () => crypto.createGroup(''),
      );
      final added = await crypto.withMessage(
        'roster-add',
        () =>
            crypto.addMembers(group.groupId, [receiverPackage, retiredPackage]),
      );
      await crypto.finishCommit('roster-add', accepted: true);
      await receiver.crypto.withMessage(
        'roster-join',
        () => receiver.crypto.groupProcess(added.welcome!),
      );
      final original = await crypto.groupState(group.groupId);
      final host = _HostRuntimeSync()
        ..account = ChatRuntimeAccount(
          hostIndex: _accountRuntimeSync.hostIndex,
          chainId: _accountRuntimeSync.chainId,
          bindingScope: _accountRuntimeSync.bindingScope,
          userId: senderUser,
          accountId: 'account-$senderUser',
          displayName: senderUser,
        );
      final store = ChatStore();
      late _TransportRuntimeSync transport;
      final runtime = TestChatRuntime(
        host: host,
        store: store,
        documentsDirectoryProvider: () async => sender.root,
        stateStoreFactory: (_) async => sender.store,
        transportFactory: ({required identity, required accessProvider}) =>
            transport = _TransportRuntimeSync(
              accessProvider,
              store,
              directGroup: mlsGroupIdBytes(group.groupId),
              ownerUserId: senderUser,
            )..remotePackages = [receiverPackage],
      );
      addTearDown(runtime.close);
      await runtime.ensureReady(host.account.accountId);
      final bytes = utf8.encode(
        'Citizen Chat acceptance Q74 / Android to iPhone\n',
      );
      expect(bytes, hasLength(48));
      final kind = voice ? ChatMessageKind.audio : ChatMessageKind.file;
      final name = voice ? 'CChat-original.m4a' : 'CChat-Q74-file.txt';
      final file = await File('${sender.root.path}/$name').writeAsBytes(bytes);
      final binding = await store.captureBindingFenceToken(
        ChatBinding(
          userId: senderUser,
          accountId: host.account.accountId,
          bindingScope: host.account.bindingScope,
        ),
      );
      Future<List<ChatPendingOutgoingMessage>> pending() =>
          store.readPendingOutgoingMessages(
            bindingToken: binding,
            ownerUserId: senderUser,
            currentAccountId: host.account.accountId,
          );
      Future<List<ChatDeliveryResult>> send() => runtime.sendMedia(
        peerUserId: receiverUser,
        conversationId: _conversation,
        media: ChatMediaDraft(
          kind: kind,
          fileName: name,
          contentType: voice ? 'audio/mp4' : 'text/plain',
          sourcePath: file.path,
          byteSize: bytes.length,
          durationMs: voice ? 5000 : null,
        ),
      );
      final logs = <String>[];
      final priorLog = debugPrint;
      debugPrint = (line, {wrapWidth}) {
        if (line != null) logs.add(line);
      };
      addTearDown(() => debugPrint = priorLog);

      for (final code in ['key_package_unavailable', 'storage_unavailable']) {
        transport.resolveDevice = (_, _) async {
          if (code == 'storage_unavailable') {
            throw ChatConnectionException(code);
          }
          return [];
        };
        await expectLater(
          send(),
          throwsA(
            isA<ChatConnectionException>().having(
              (error) => error.code,
              'code',
              code,
            ),
          ),
        );
        expect(transport.submittedCommits, isEmpty);
        expect(await pending(), isEmpty);
        expect(
          (await crypto.groupState(group.groupId)).memberIdentities,
          original.memberIdentities,
        );
        expect(
          logs.any(
            (line) =>
                line.contains('stage=media_key_packages') &&
                line.split(' ').contains('code=$code'),
          ),
          isTrue,
        );
      }

      transport.resolveDevice = (_, _) async =>
          throw const ChatConnectionException('not_found');
      transport.loseCommitReply = true;
      await expectLater(
        send(),
        throwsA(
          isA<ChatConnectionException>().having(
            (error) => error.code,
            'code',
            'realtime_command_timeout',
          ),
        ),
      );
      expect(await pending(), isEmpty);
      expect((await crypto.groupState(group.groupId)).epoch, original.epoch);
      expect(
        logs.any(
          (line) =>
              line.contains('stage=media_roster_commit') &&
              line.split(' ').contains('code=realtime_command_timeout'),
        ),
        isTrue,
      );
      final commit = transport.submittedCommits.single;

      // 一边保留正常批量响应，另一边模拟批量预算省略仍有效的收件设备。
      final partialBatch = senderUser == 'user-b';
      if (partialBatch) {
        transport.remotePackages = [];
        transport.resolveDevice = (_, device) async {
          if (device == receiver.identity.deviceId) return [receiverPackage];
          throw const ChatConnectionException('not_found');
        };
      }

      final cipher = File('${root.path}/relay.cipher');
      final delivered = Completer<EncryptedMessage>();
      host.authorizeAttachment = () async => host.checks.last.refresh;
      var checksAtUpload = 0;
      transport.acceptUpload = (file) async {
        await file.copy(cipher.path);
        checksAtUpload = host.checks.length;
        host.authorizeAttachment = () async => false;
        host.limits = const _ZeroLimit();
      };
      transport.acceptDelivery = (bytes) {
        expect(delivered.isCompleted, isFalse);
        delivered.complete(EncryptedMessage.fromBuffer(bytes));
      };
      final connecting = Completer<void>();
      final allowReady = Completer<void>();
      transport.onRealtimeConnect = () async {
        if (!connecting.isCompleted) connecting.complete();
        await allowReady.future;
      };
      await send();
      await connecting.future.timeout(const Duration(seconds: 3));
      final queuedId = ChatPayloadCodec.decode(
        (await pending()).single.payload,
      ).attachmentId;
      expect(queuedId, isNotNull);
      expect(transport.uploads, 0);
      allowReady.complete();
      final wire = await delivered.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw StateError(logs.join('\n')),
      );
      expect(transport.uploads, 1);
      expect(checksAtUpload, greaterThan(0));
      expect(
        host.checks.take(checksAtUpload).any((check) => !check.refresh),
        isTrue,
      );
      expect(
        host.checks.skip(checksAtUpload).every((check) => !check.refresh),
        isTrue,
        reason: '成功上传后的控制消息不得主动刷新额度',
      );
      expect(await pending(), isEmpty);
      expect(wire.deliveries.single.recipient.userId, receiverUser);
      expect(
        wire.deliveries.single.recipient.deviceId,
        receiver.identity.deviceId,
      );
      expect(transport.submittedCommits, [commit, commit]);
      expect(
        transport.exactResolutions.where(
          (row) => row.device == retired.identity.deviceId,
        ),
        List.filled(3, (user: receiverUser, device: retired.identity.deviceId)),
      );
      final activeLookups = transport.exactResolutions.where(
        (row) => row.device == receiver.identity.deviceId,
      );
      expect(activeLookups, partialBatch ? isNotEmpty : isEmpty);
      final updated = await crypto.groupState(group.groupId);
      final roster = [
        '$senderUser:${sender.identity.deviceId}',
        '$receiverUser:${receiver.identity.deviceId}',
      ]..sort();
      expect(updated.epoch, original.epoch + 1);
      expect(updated.memberIdentities, unorderedEquals(roster));
      await receiver.crypto.withMessage(
        'roster-remove',
        () => receiver.crypto.groupProcess(
          MlsWireMessage(
            conversationId: group.groupId,
            messageKind: MlsMessageKind.commit,
            wireBytes: commit.commit,
          ),
        ),
      );
      expect(
        (await receiver.crypto.groupState(group.groupId)).memberIdentities,
        unorderedEquals(roster),
      );
      final inbound = await receiver.crypto.withMessage(
        wire.messageId,
        () => receiver.crypto.groupProcess(
          mlsWireMessageFromEncryptedMessage(wire),
        ),
      );
      final control = ChatPayloadCodec.decode(utf8.decode(inbound.plaintext!));
      expect(control.attachmentId, queuedId);
      expect(control.attachmentChatEpoch, updated.epoch);
      expect(control.attachmentMemberIdentities, roster);
      expect(control.plainSha256, sha256.convert(bytes).toString());

      final receiverHost = _HostRuntimeSync()
        ..account = ChatRuntimeAccount(
          hostIndex: host.account.hostIndex,
          chainId: host.account.chainId,
          bindingScope: host.account.bindingScope,
          userId: receiverUser,
          accountId: 'account-$receiverUser',
          displayName: receiverUser,
        );
      final receiverStore = ChatStore();
      late _TransportRuntimeSync receiverTransport;
      var transportCreates = 0;
      var ackAttempts = 0;
      final releaseReceipt = Completer<void>();
      final receiverRuntime = TestChatRuntime(
        host: receiverHost,
        store: receiverStore,
        documentsDirectoryProvider: () async => receiver.root,
        stateStoreFactory: (_) async => receiver.store,
        transportFactory: ({required identity, required accessProvider}) {
          transportCreates++;
          return receiverTransport =
              _TransportRuntimeSync(
                  accessProvider,
                  receiverStore,
                  directGroup: mlsGroupIdBytes(group.groupId),
                  ownerUserId: receiverUser,
                )
                ..acceptDownload = (target, expectedSize, expectedHash) async {
                  final encrypted = await cipher.readAsBytes();
                  expect(encrypted, hasLength(expectedSize));
                  expect(sha256.convert(encrypted).toString(), expectedHash);
                  await cipher.copy(target.path);
                }
                ..beforeAttachmentAck = () async {
                  ackAttempts++;
                  if (partialBatch && ackAttempts == 1) {
                    throw const ChatConnectionException('forbidden');
                  }
                  await releaseReceipt.future;
                };
        },
      );
      addTearDown(receiverRuntime.close);
      final receiverBinding = await receiverStore.activateBindingFence(
        ChatBinding(
          userId: receiverUser,
          accountId: receiverHost.account.accountId,
          bindingScope: receiverHost.account.bindingScope,
        ),
      );
      final controlPlaintext = utf8.decode(inbound.plaintext!);
      await receiverStore.saveIncomingMessage(
        bindingToken: receiverBinding,
        ownerUserId: receiverUser,
        currentAccountId: receiverHost.account.accountId,
        message: wire,
        messageBytes: wire.writeToBuffer(),
        messageKind: kind,
        plaintext: controlPlaintext,
      );
      Future<Map<String, String>> readPageCache() =>
          receiverRuntime.resolveCachedMediaPaths(
            conversationId: _conversation,
            contents: [control],
          );
      expect(await readPageCache(), isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(transportCreates, 0);
      expect(receiverHost.checks, isEmpty);

      Future<ChatDownloadedAttachment> receive() =>
          receiverRuntime.downloadAttachment(
            conversationId: _conversation,
            controlPlaintext: controlPlaintext,
          );
      final consumed = File('${receiver.root.path}/consumed-prefix');
      if (voice) {
        Future<void> restoreBeforeConsumption() =>
            receiverRuntime.restoreVoiceAttachment(
              conversationId: _conversation,
              messageId: wire.messageId,
              controlPlaintext: controlPlaintext,
              source: file,
            );
        await expectLater(
          restoreBeforeConsumption(),
          throwsA(
            predicate<Object>(
              (e) => chatDiagnosticCode(e) == 'attachment_progress_missing',
            ),
          ),
        );
        await expectLater(
          receiver.attachment().open(
            content: control,
            cipher: cipher,
            target: consumed,
            trace: <T>(stage, run) async {
              if (stage == 'chunks') throw StateError('fixture_stop');
              return run();
            },
          ),
          throwsStateError,
        );
        await expectLater(
          restoreBeforeConsumption(),
          throwsA(
            predicate<Object>(
              (e) =>
                  chatDiagnosticCode(e) == 'attachment_voice_prefix_incomplete',
            ),
          ),
        );
        expect(receiverTransport.downloads, 0);
        expect(receiverTransport.attachmentAcks, isEmpty);
      }
      await receiver.attachment().open(
        content: control,
        cipher: cipher,
        target: consumed,
      );
      await consumed.delete();
      final ownerPath = utf8
          .encode(receiverUser)
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      final finalPath = ChatFlow.attachmentCachePath(
        cacheDirectory: Directory(
          '${receiver.root.path}/chat/by_user/$ownerPath/attachments',
        ),
        conversationId: _conversation,
        attachmentId: control.attachmentId!,
        fileName: control.fileName!,
      );
      final partial = File('$finalPath.part');
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes(List.filled(bytes.length, 0));
      await expectLater(
        receive(),
        throwsA(
          predicate<Object>(
            (error) => chatDiagnosticCode(error) == 'attachment_prefix_missing',
          ),
        ),
      );
      expect(receiverTransport.attachmentAcks, isEmpty);
      expect(receiverTransport.downloads, 1);
      if (voice) {
        final exported = File('${root.path}/exported.m4a');
        const channel = MethodChannel('citizenapp/chat/media');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'exportVoice');
          final arguments = call.arguments as Map<Object?, Object?>;
          expect(arguments['mime'], 'audio/mp4');
          await File(arguments['path'] as String).copy(exported.path);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        expect(
          await runtime.exportVoiceAttachment(
            conversationId: _conversation,
            messageId: wire.messageId,
            controlPlaintext: controlPlaintext,
          ),
          isTrue,
        );
        expect(await exported.readAsBytes(), bytes);
        final prefixTrace = logs.lastWhere(
          (line) =>
              line.contains('stage=receive_prefix ') &&
              line.contains('code=attachment_prefix_missing'),
        );
        final ref = RegExp(
          r'ref=([a-f0-9]{12})',
        ).firstMatch(prefixTrace)!.group(1);
        final timer = Stopwatch()..start();
        Future<ChatDownloadedAttachment> restore(File source) =>
            receiverRuntime.restoreVoiceAttachment(
              conversationId: _conversation,
              messageId: wire.messageId,
              controlPlaintext: controlPlaintext,
              source: source,
            );
        await expectLater(
          restore(partial),
          throwsA(
            predicate<Object>(
              (e) => chatDiagnosticCode(e) == 'attachment_voice_copy_mismatch',
            ),
          ),
        );
        expect(await File(finalPath).exists(), isFalse);
        expect(receiverTransport.attachmentAcks, isEmpty);
        // 仅凭已经归档的前缀恢复，连原密文都不必再次下载。
        final tmp = Directory(
          '${receiver.root.path}/chat/by_user/$ownerPath/attachments/.tmp',
        );
        final localCipher = (await tmp.list().toList()).singleWhere(
          (value) => value.path.endsWith('.download'),
        );
        await localCipher.delete();
        final restored = await restore(exported)
            .timeout(const Duration(seconds: 3));
        expect(restored.attachmentId, control.attachmentId);
        expect(restored.filePath, finalPath);
        expect(await File(restored.filePath).readAsBytes(), bytes);
        expect(receiverTransport.attachmentAcks, isEmpty);
        final cacheReadyMicros = timer.elapsedMicroseconds;
        final checksBeforePlayback = receiverHost.checks.length;
        receiverHost.authorizeAttachment = () async =>
            throw const ChatConnectionException(
              'attachment_membergate_required',
            );
        receiverHost.limits = const _ZeroLimit();
        Future<void> waitFor(bool Function() condition) async {
          final deadline = Stopwatch()..start();
          while (!condition() &&
              deadline.elapsed < const Duration(seconds: 3)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(condition(), isTrue, reason: logs.join('\n'));
        }

        if (partialBatch) {
          await waitFor(
            () => logs.any(
              (line) =>
                  line.contains('stage=first_download_failure ') &&
                  line.split(' ').contains('code=forbidden'),
            ),
          );
        }
        expect((await receive()).filePath, finalPath);
        expect(receiverTransport.attachmentAcks, isEmpty);
        releaseReceipt.complete();
        await waitFor(() => receiverTransport.attachmentAcks.isNotEmpty);
        await waitFor(
          () => logs.any((line) => line.contains('stage=received_attachment ')),
        );
        final ack = (owner: senderUser, id: control.attachmentId!);
        expect(receiverTransport.attachmentAcks, [ack]);
        final tracesBeforeReplay = logs
            .where((line) => line.contains('stage=received_attachment '))
            .length;
        expect((await receive()).filePath, finalPath);
        await waitFor(
          () =>
              logs
                  .where((line) => line.contains('stage=received_attachment '))
                  .length >
              tracesBeforeReplay,
        );
        expect(receiverTransport.attachmentAcks, [ack]);
        expect(ackAttempts, partialBatch ? 2 : 1);
        expect(receiverHost.checks.length, checksBeforePlayback);
        expect(receiverTransport.downloads, 1);
        expect((await readPageCache()).keys, [control.attachmentId]);
        stdout.writeln(
          'voice_recovery direction=$direction cache_ready_us=$cacheReadyMicros '
          'ref=$ref downloads=${receiverTransport.downloads} acks=${receiverTransport.attachmentAcks.length} '
          'ack_attempts=$ackAttempts first=attachment_prefix_missing wrong_copy=attachment_voice_copy_mismatch '
          'first_ack=${partialBatch ? 'forbidden' : 'ok'} last=ok',
        );
        return;
      }
      await partial.writeAsBytes(bytes, flush: true);
      Future<void> waitReceipts(int count) async {
        final timer = Stopwatch()..start();
        while (logs
                    .where(
                      (line) => line.contains('stage=received_attachment '),
                    )
                    .length <
                count &&
            timer.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      try {
        final restored = await receive().timeout(const Duration(seconds: 3));
        expect(await File(restored.filePath).readAsBytes(), bytes);
        expect(receiverTransport.attachmentAcks, isEmpty);
      } finally {
        releaseReceipt.complete();
      }
      final ack = (owner: senderUser, id: control.attachmentId!);
      await waitReceipts(1);
      expect(receiverTransport.attachmentAcks, [ack]);
      expect(receiverTransport.downloads, 1);
      final cached = await receive();
      expect(await File(cached.filePath).readAsBytes(), bytes);
      await waitReceipts(2);
      expect(receiverTransport.attachmentAcks, [ack, ack]);
      expect(receiverTransport.downloads, 1);
      expect(ackAttempts, partialBatch ? 3 : 2);
      if (partialBatch) {
        expect(
          logs.any(
            (line) =>
                line.contains('stage=receive_ack ') &&
                line.split(' ').contains('code=forbidden'),
          ),
          isTrue,
        );
      }
      expect((await readPageCache()).keys, [control.attachmentId]);
      expect(transportCreates, 1);
      for (final stage in [
        'receive_verify_cipher',
        'receive_decrypt',
        'receive_cache',
        'receive_finish',
        'receive_ack',
      ]) {
        expect(
          logs.any(
            (line) =>
                line.contains('stage=$stage ') &&
                line.split(' ').contains('code=ok'),
          ),
          isTrue,
        );
      }
    });
  }
  test('在线原密文直接验密落库，旧 ACK 等待不阻塞新消息', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
    fixture.transport.enteredFetch = Completer<void>();
    final stop = await fixture.runtime.startRealtimeSync(onNotice: () async {});
    await fixture.transport.enteredFetch!.future.timeout(
      const Duration(seconds: 2),
    );
    final enteredAck = Completer<void>();
    final releaseAck = Completer<void>();
    final bothAcked = Completer<void>();
    fixture.transport.beforeMailboxAck = () async {
      if (!enteredAck.isCompleted) {
        enteredAck.complete();
        await releaseAck.future;
      } else {
        bothAcked.complete();
      }
    };
    final before = fixture.transport.fetches;
    final first = ChatMessageAvailableEvent(message: _Message(1));
    final second = ChatMessageAvailableEvent(message: _Message(2));
    try {
      await fixture.transport.onEvent!(first);
      await enteredAck.future.timeout(const Duration(seconds: 2));
      await fixture.transport.onEvent!(second).timeout(
        const Duration(seconds: 2),
      );
      await fixture.transport.onEvent!(second);
      expect(fixture.transport.fetches, before);
      expect(fixture.crypto.processed, 2);
      expect(fixture.transport.acknowledged, isEmpty);
    } finally {
      releaseAck.complete();
    }
    await bothAcked.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(fixture.transport.acknowledged.expand((batch) => batch).toSet(), {
      first.message.messageId,
      second.message.messageId,
    });
    await stop!();
  });

  test('停止最后实时订阅后，旧补拉不落库不ACK；重连重发同一KeyPackage', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
    fixture.transport.fetch = Completer<List<ChatMailboxMessage>>();
    fixture.transport.enteredFetch = Completer<void>();
    final stop = await fixture.runtime.startRealtimeSync(onNotice: () async {});
    expect(stop, isNotNull);
    final original = fixture.transport.published.first.keyPackageRef;
    await fixture.transport.enteredFetch!.future;
    final stopping = stop!();
    fixture.transport.fetch!.complete([_Message(1)]);
    await stopping;
    expect(fixture.crypto.processed, 0);
    expect(fixture.transport.acknowledged, isEmpty);
    fixture.transport.fetch = null;
    fixture.transport.enteredFetch = null;
    final published = Completer<void>();
    fixture.transport.onPublish = () async {
      published.complete();
    };
    final stopAgain = await fixture.runtime.startRealtimeSync(
      onNotice: () async {},
    );
    await published.future.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(
      fixture.transport.published.map((key) => key.keyPackageRef),
      everyElement(original),
    );
    expect(fixture.transport.published.length, greaterThanOrEqualTo(2));
    await stopAgain!();
  });

  test('坏密文前缀不ACK但游标继续交付第101条且无多余空页', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    f.transport.messages.addAll(
      List.generate(100, (i) => _Message(i, poison: true)),
    );
    f.transport.messages.add(_Message(100));
    await f.runtime.handleWake();
    expect(f.transport.acknowledged.expand((x) => x), ['message-100']);
    expect(f.transport.messages, hasLength(100));
    expect(f.transport.fetches, 2);
    final rows = await f.store.readMessages(
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
    );
    expect(rows.single.messageId, 'message-100');
  });

  test('仅过期出站在有效本地围栏内终结且不请求授权', () async {
    final f = await _Fixture.create();
    await f.store.activateBindingFence(_binding);
    final token = await f.store.captureBindingFenceToken(_binding);
    final m = _Message(2).message
      ..senderUserId = _accountRuntimeSync.userId
      ..senderDeviceId = _device;
    m.deliveries.single.recipient.userId = 'user-b';
    await f.store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      message: m,
      messageBytes: m.writeToBuffer(),
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('expired')),
    );
    expect(await f.runtime.retryOutgoing(), 0);
    expect(f.transportCreates, 0);
    expect(await f.store.outboundQueueCount(_accountRuntimeSync.userId), 0);
    final rows = await f.store.readMessages(
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
    );
    expect(rows.single.deliveryState, ChatMessageDeliveryState.failed);
  });

  test('待处理唤醒只走一次初始补拉，出站不等待自身建连', () async {
    final f = await _Fixture.create();
    f.host.pendingWake = true;
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    final m = _Message(3).message
      ..senderUserId = _accountRuntimeSync.userId
      ..senderDeviceId = _device
      ..createdAtMillis = Int64(DateTime.now().millisecondsSinceEpoch);
    m.deliveries.single.recipient.userId = 'user-b';
    await f.store.saveOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      message: m,
      messageBytes: m.writeToBuffer(),
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.queued,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('pending wake')),
    );
    var ready = false, sends = 0;
    f.transport.beforeSend = () async {
      sends++;
    };
    final stop = await f.runtime
        .startRealtimeSync(
          onNotice: () async {},
          onConnectionChanged: (value) async {
            ready = value;
          },
        )
        .timeout(const Duration(seconds: 2));
    await f.runtime.retryOutgoing().timeout(const Duration(seconds: 2));
    expect(ready, isTrue);
    expect(sends, 1);
    expect(f.transport.fetches, 1);
    expect(await f.store.outboundQueueCount(_accountRuntimeSync.userId), 0);
    await stop!();
  });

  test('首轮取信和邮箱ACK先完成，后台推送登记沿原重试', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final transport = f.transport;
    final fetched = transport.enteredFetch = Completer<void>();
    final fetch = transport.fetch = Completer<List<ChatMailboxMessage>>();
    final ackStarted = Completer<void>();
    final ackReply = Completer<void>();
    final pushStarted = Completer<void>();
    final pushReply = Completer<void>();
    final retried = Completer<void>();
    final message = _Message(13);
    const first = 'storage_unavailable';
    transport.beforeMailboxAck = () async {
      ackStarted.complete();
      await ackReply.future;
    };
    transport.beforePushRegistration = () async {
      expect(transport.acknowledged, [[message.messageId]]);
      if (transport.pushRegistrations == 1) {
        pushStarted.complete();
        await pushReply.future;
        throw const ChatConnectionException(first);
      }
      retried.complete();
    };
    final timer = Stopwatch()..start();
    final wake = f.runtime.handleWake(noticeId: '9' * 64);
    try {
      await fetched.future.timeout(const Duration(seconds: 3));
      final mailboxUs = timer.elapsedMicroseconds;
      expect(transport.pushRegistrations, 0);
      fetch.complete([message]);
      await ackStarted.future.timeout(const Duration(seconds: 3));
      expect(transport.pushRegistrations, 0);
      ackReply.complete();
      await wake.timeout(const Duration(seconds: 3));
      await pushStarted.future.timeout(const Duration(seconds: 3));
      final pushUs = timer.elapsedMicroseconds;
      expect(transport.fetches, 1);
      pushReply.complete();
      await retried.future.timeout(const Duration(seconds: 3));
      expect(transport.pushRegistrations, 2);
      debugPrintSynchronously('mailbox_before_push mailbox_us=$mailboxUs '
          'push_us=$pushUs ack=ok push_receipt=ok attempts=2 first_code=$first');
    } finally {
      if (!fetch.isCompleted) fetch.complete([]);
      if (!ackReply.isCompleted) ackReply.complete();
      if (!pushReply.isCompleted) pushReply.complete();
    }
  });

  test('待处理唤醒保留会话首错，就绪后按原消息补收', () async {
    final fixture = await _Fixture.create();
    final notice = 'd' * 64;
    final access = fixture.host.access = Completer<ChatAccess>();
    const firstCode = 'fixture_chat_session_unavailable';
    final rejected = expectLater(
      fixture.runtime.handleWake(noticeId: notice),
      throwsA(isA<ChatConnectionException>().having((e) => e.code, 'code', firstCode)),
    );
    await fixture.host.enteredAccess.future;
    access.completeError(const ChatConnectionException(firstCode));
    await rejected;
    expect(await fixture.runtime.push.pendingWakes(), {notice});
    fixture.host.access = null;
    await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
    final original = _Message(12);
    fixture.transport.messages.add(original);
    await fixture.runtime.handleWake();
    expect(fixture.transport.fetches, 1);
    expect(fixture.transport.acknowledged, [[original.messageId]]);
    expect(await fixture.runtime.push.pendingWakes(), isEmpty);
    final reference = sha256.convert(utf8.encode(notice)).toString().substring(0, 12);
    expect(recentChatTiming(), contains(matches('stage=wake_first_error ref=$reference .*code=$firstCode')));
  });

  test('待处理唤醒遇到未补全握手时保留真实首错', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady(_accountRuntimeSync.accountId);
    final notice = 'e' * 64;
    const firstCode = 'fixture_group_wire_missing';
    fixture.transport.blockedMailbox = const ChatConnectionException(firstCode);
    await fixture.runtime.handleWake(noticeId: notice);
    expect(await fixture.runtime.push.pendingWakes(), {notice});
    expect(fixture.transport.acknowledged, isEmpty);
    fixture.transport.blockedMailbox = null;
    await fixture.runtime.handleWake();
    expect(await fixture.runtime.push.pendingWakes(), isEmpty);
    final reference = sha256.convert(utf8.encode(notice)).toString().substring(0, 12);
    expect(recentChatTiming(), contains(matches('stage=wake_first_error ref=$reference .*code=$firstCode')));
  });

  test('账户补发第一会话转换失败仍处理第二会话并报告未完成', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    for (var i = 0; i < 2; i++) {
      await f.store.savePendingOutgoingMessage(
        bindingToken: token,
        ownerUserId: _accountRuntimeSync.userId,
        currentAccountId: _accountRuntimeSync.accountId,
        localMessageId: 'pending:conversation$i',
        conversationId: ChatRuntime.directConversationId(
          _accountRuntimeSync.userId,
          i == 0 ? 'user-b' : 'user-c',
        ),
        recipientUserId: i == 0 ? 'user-b' : 'user-c',
        messageKind: ChatMessageKind.text,
        payload: ChatPayloadCodec.encode(ChatContent.text('text$i')),
        createdAtMillis: DateTime.now().millisecondsSinceEpoch + i,
      );
    }
    await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
    expect(f.transport.resolutions, 2);
  });

  test('明确离线时暂停实时建连，恢复后共享一个连接', () async {
    const channel = EventChannel('test/chat-reconnect-network');
    const codec = StandardMethodCodec();
    final binding = TestWidgetsFlutterBinding.instance;
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('test/chat-reconnect-network'),
      (_) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('test/chat-reconnect-network'),
        null,
      ),
    );
    final appPush = AppPushService(networkChannel: channel);
    final monitor = appPush.networkAvailability.listen((_) {});
    addTearDown(monitor.cancel);
    void emit(bool available) {
      binding.channelBuffers.push(
        'test/chat-reconnect-network',
        codec.encodeSuccessEnvelope(available),
        (_) {},
      );
    }

    emit(false);
    await Future<void>.delayed(Duration.zero);
    expect(appPush.lastNetworkAvailability, false);
    final f = await _Fixture.create(appPush: appPush);
    const skipped = 'stage=connection_network_skipped code=network_unavailable';
    final before = recentChatTiming().where((line) => line.endsWith(skipped)).length;
    final ready = Completer<void>();
    final first = await f.runtime.startRealtimeSync(
      onNotice: () async {},
      onConnectionChanged: (connected) async {
        if (connected && !ready.isCompleted) ready.complete();
      },
    );
    final second = await f.runtime.startRealtimeSync(onNotice: () async {});
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(f.transportCreates, 0);
    expect(recentChatTiming().where((line) => line.endsWith(skipped)),
        hasLength(before + 1));

    emit(true);
    emit(true);
    await ready.future.timeout(const Duration(seconds: 3));
    expect(f.transport.realtimeConnects, 1);
    await first!();
    await second!();
  });

  test('换页和新增待发共同遵守账户连接退避', () async {
    final f = await _Fixture.create();
    final token = await _seedMedia(f);
    final diagnostics = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (String? text, {int? wrapWidth}) {
      if (text != null) {
        diagnostics.add(text);
      }
    };
    addTearDown(() {
      debugPrint = previousPrint;
    });
    f.transport.onRealtimeConnect = () async => throw const MlsException(
      MlsErrorCode.stateInvalid,
      'synthetic-private-detail',
    );
    final stops = <Future<void> Function()>[];
    for (var i = 0; i < 3; i++) {
      stops.add((await f.runtime.startRealtimeSync(onNotice: () async {}))!);
    }
    await f.store.savePendingOutgoingMessage(
      bindingToken: token,
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      localMessageId: 'pending:during-backoff',
      conversationId: _conversation,
      recipientUserId: 'user-b',
      messageKind: ChatMessageKind.text,
      payload: ChatPayloadCodec.encode(
        ChatContent.text('queued while offline'),
      ),
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    await expectLater(f.runtime.retryOutgoing(), throwsA(isA<Exception>()));
    expect(f.transport.realtimeConnects, 1);
    expect(diagnostics.where((row) => row.contains('direction=connection')), [
      '[ChatTrace] direction=connection stage=socket code=state_invalid',
    ]);
    expect(diagnostics.join(), isNot(contains('synthetic-private-detail')));
    for (final stop in stops) {
      await stop();
    }
  });

  for (final mode in ['exception', 'failure', 'commit_required']) {
    test('密文投递 $mode 区分可重试失败和确定淘汰的握手', () async {
      final f = await _Fixture.create();
      await f.runtime.ensureReady(_accountRuntimeSync.accountId);
      var notices = 0;
      final stop = await f.runtime.startRealtimeSync(
        onNotice: () async {
          notices++;
        },
      );
      await f.runtime
          .retryOutgoing(); // 排空建连后的空队列唤醒，再写本轮测试消息。 / Wake up the empty queue after emptying the connection, and then write the test message for this round.
      final token = await f.store.captureBindingFenceToken(_binding);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < 3; i++) {
        final peer = i < 2 ? 'user-b' : 'user-c';
        final m = _Message(i).message
          ..senderUserId = _accountRuntimeSync.userId
          ..senderDeviceId = _device
          ..conversationId = ChatRuntime.directConversationId(
            _accountRuntimeSync.userId,
            peer,
          )
          ..createdAtMillis = Int64(now + i);
        m.deliveries.single.recipient.userId = peer;
        await f.store.saveOutgoingMessage(
          bindingToken: token,
          ownerUserId: _accountRuntimeSync.userId,
          currentAccountId: _accountRuntimeSync.accountId,
          message: m,
          messageBytes: m.writeToBuffer(),
          recipientUserId: peer,
          messageKind: ChatMessageKind.text,
          deliveryState: ChatMessageDeliveryState.queued,
          plaintext: ChatPayloadCodec.encode(ChatContent.text('queued$i')),
        );
      }
      var sends = 0;
      f.transport.beforeSend = () async {
        if (sends++ == 0 && mode == 'exception') {
          throw StateError('synthetic transport failure');
        }
      };
      if (mode != 'exception') {
        f.transport.deliveryResult = (id) => ChatDeliveryResult(
          messageId: id,
          state: sends == 1
              ? ChatMessageDeliveryState.failed
              : ChatMessageDeliveryState.sent,
          errorMessage: sends == 1
              ? (mode == 'failure' ? 'storage_unavailable' : mode)
              : null,
        );
      }
      if (mode == 'commit_required') {
        expect(await f.runtime.retryOutgoing(), 2);
        expect(sends, 3);
        expect(await f.store.outboundQueueCount(_accountRuntimeSync.userId), 0);
      } else {
        await expectLater(
          f.runtime.retryOutgoing(),
          throwsA(
            isA<ChatConnectionException>().having(
              (error) => error.code,
              '实际固定码',
              mode == 'exception' ? 'operation_failed' : 'storage_unavailable',
            ),
          ),
        );
        expect(sends, 2);
        expect(await f.store.outboundQueueCount(_accountRuntimeSync.userId), 2);
      }
      expect(notices, inInclusiveRange(1, mode == 'commit_required' ? 3 : 2));
      await stop!();
    });
  }

  test('第一条回执落库后立即通知，第二条超时沿原密文 ID 重试', () async {
    final f = await _Fixture.create();
    await f.runtime.ensureReady(_accountRuntimeSync.accountId);
    final token = await f.store.captureBindingFenceToken(_binding);
    final now = DateTime.now().millisecondsSinceEpoch;
    final ids = <String>[];
    final firstNotice = Completer<void>();
    Future<List<ChatStoredMessage>> rows() async => (await f.store.readMessagesForDisplay(
      ownerUserId: _accountRuntimeSync.userId,
      currentAccountId: _accountRuntimeSync.accountId,
      conversationId: _conversation,
    )).messages;
    final stop = await f.runtime.startRealtimeSync(onNotice: () async {
      if (ids.isNotEmpty && (await rows()).any((row) =>
          row.messageId == ids.first && row.deliveryState == ChatMessageDeliveryState.sent) &&
          !firstNotice.isCompleted) {
        firstNotice.complete();
      }
    });
    addTearDown(stop!);
    await f.runtime.retryOutgoing();
    for (var index = 0; index < 2; index++) {
      final message = _Message(index).message
        ..senderUserId = _accountRuntimeSync.userId
        ..senderDeviceId = _device
        ..conversationId = _conversation
        ..createdAtMillis = Int64(now + index);
      message.deliveries.single.recipient.userId = 'user-b';
      ids.add(message.messageId);
      await f.store.saveOutgoingMessage(
        bindingToken: token,
        ownerUserId: _accountRuntimeSync.userId,
        currentAccountId: _accountRuntimeSync.accountId,
        message: message,
        messageBytes: message.writeToBuffer(),
        recipientUserId: 'user-b',
        messageKind: ChatMessageKind.text,
        deliveryState: ChatMessageDeliveryState.queued,
        plaintext: ChatPayloadCodec.encode(ChatContent.text('queued$index')),
      );
    }
    final secondEntered = Completer<void>(), release = Completer<void>();
    var calls = 0;
    final sent = <String>[];
    f.transport.beforeSend = () async {
      if (++calls == 2) {
        secondEntered.complete();
        await release.future;
      }
    };
    f.transport.deliveryResult = (id) {
      sent.add(id);
      final timedOut = calls == 2;
      return ChatDeliveryResult(
        messageId: id,
        state: timedOut ? ChatMessageDeliveryState.failed : ChatMessageDeliveryState.sent,
        errorMessage: timedOut ? 'realtime_command_timeout' : null,
      );
    };
    final result = expectLater(f.runtime.retryOutgoing(), throwsA(
      isA<ChatConnectionException>().having(
        (e) => e.code, 'first error', 'realtime_command_timeout',
      ),
    ));
    try {
      await secondEntered.future.timeout(const Duration(seconds: 3));
      await firstNotice.future.timeout(const Duration(seconds: 3));
      expect((await rows()).singleWhere((row) => row.messageId == ids.last).deliveryState,
          ChatMessageDeliveryState.queued);
    } finally {
      release.complete();
    }
    await result;
    expect(await f.runtime.retryOutgoing(), 1);
    expect(sent, [ids.first, ids.last, ids.last]);
  });

  test('超过100条及字节裁剪短批持续补拉，ACK 前真实落库', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    fixture.transport.messages.addAll(List.generate(205, (i) => _Message(i)));
    fixture.transport.pageSize =
        37; // 模拟控制帧预算裁剪，不得按少于100提前退出。 / The simulation control frame budget is cut, and it is not allowed to exit in advance for less than 100.
    fixture.transport.drainedMailbox = Completer<void>();
    await fixture.runtime.handleWake();
    // 读到末页时该页还没落库，等最后一页真实 ACK 后再核对队列。
    await fixture.transport.drainedMailbox!.future.timeout(
      const Duration(seconds: 30),
    );
    expect(fixture.transport.messages, isEmpty);
    expect(fixture.transport.acknowledged.expand((ids) => ids), hasLength(205));
    expect(fixture.transport.fetches, 6);
    expect(fixture.crypto.processed, 205);
  }, timeout: const Timeout(Duration(minutes: 1)));

  for (final native in [false, true]) {
    test('收件失败保留固定原因并按同一原因去重 native=$native', () async {
      final f = await _Fixture.create();
      await f.runtime.ensureReady(_accountRuntimeSync.accountId);
      final diagnostics = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (String? text, {int? wrapWidth}) {
        if (text != null) diagnostics.add(text);
      };
      addTearDown(() {
        debugPrint = previousPrint;
      });
      f.crypto.processFailure = native
          ? MlsException.fromTechnicalMessage(
              'CHAT_MLS_WELCOME_CONFLICT',
              operation: MlsOperation.groupProcess,
            )
          : StateError('synthetic-private-detail');
      f.transport.messages.addAll([
        _Message(1, poison: true),
        _Message(2, poison: true),
      ]);
      await f.runtime.handleWake();
      await f.runtime.close();
      expect(f.transport.acknowledged, isEmpty);
      expect(f.transport.messages, hasLength(2));
      expect(diagnostics.where((row) => row.contains('direction=inbound')), [
        '[ChatTrace] direction=inbound stage=${native ? 'group_process' : 'message'} code=${native ? 'welcome_conflict' : 'operation_failed'}',
      ]);
      expect(diagnostics.join(), isNot(contains('synthetic-private-detail')));
      expect(diagnostics.join(), isNot(contains('CHAT_MLS_WELCOME_CONFLICT')));
    });
  }

  test('已确认 KeyPackage 的慢发布与首次取信顺序', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    final transport = fixture.transport;
    final enteredFetch = transport.enteredFetch = Completer<void>();
    final publishStarted = Completer<void>();
    final publication = Completer<void>();
    final time = Stopwatch()..start();
    transport.onPublish = () async {
      publishStarted.complete();
      await publication.future;
    };
    final stop = await fixture.runtime.startRealtimeSync(onNotice: () async {});
    try {
      await enteredFetch.future.timeout(const Duration(seconds: 3));
      final fetchUs = time.elapsedMicroseconds;
      await publishStarted.future.timeout(const Duration(seconds: 3));
      expect(transport.published, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 377));
      publication.complete();
      await Future<void>.delayed(Duration.zero);
      expect(transport.published, hasLength(2));
      debugPrintSynchronously('key_package_after mailbox_us=$fetchUs '
          'publication_us=${time.elapsedMicroseconds} receipt=ok first_code=none');
    } finally {
      if (!publication.isCompleted) publication.complete();
      await stop!();
    }
  });

  test('冷启动已有回执时并发通知和 WSS 只取信一次，先 ACK 后刷新包', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    await fixture.runtime.close();
    final restarted = fixture.createRuntime();
    addTearDown(restarted.close);
    final host = fixture.host;
    final access = host.access = Completer<ChatAccess>();
    host.enteredAccess = Completer<void>();
    final started = restarted.startRealtimeSync(onNotice: () async {});
    final wake = restarted.handleWake(noticeId: 'a' * 64);
    await host.enteredAccess.future.timeout(const Duration(seconds: 3));
    final transport = fixture.transport;
    final entered = transport.enteredFetch = Completer<void>();
    final page = transport.fetch = Completer<List<ChatMailboxMessage>>();
    final refreshing = Completer<void>();
    final release = Completer<void>();
    final message = _Message(1);
    transport.onPublish = () async {
      expect(transport.acknowledged, [[message.messageId]]);
      refreshing.complete();
      await release.future;
    };
    access.complete(_packageTestAccess());
    Future<void> Function()? stop;
    try {
      await entered.future.timeout(const Duration(seconds: 3));
      stop = await started.timeout(const Duration(seconds: 3));
      expect(transport.published, isEmpty);
      expect(refreshing.isCompleted, isFalse);
      page.complete([message]);
      await wake.timeout(const Duration(seconds: 3));
      await refreshing.future.timeout(const Duration(seconds: 3));
      expect(transport.fetches, 1);
      expect(transport.maximumActive, 1);
      expect(transport.acknowledged, [[message.messageId]]);
    } finally {
      if (!page.isCompleted) page.complete([]);
      release.complete();
      await stop?.call();
    }
  });

  for (final changed in [false, true]) {
    test(changed ? '冷启动换绑后旧 KeyPackage 回执不能提前取信'
        : '首次 KeyPackage 发布在确认前不得取信', () async {
      final fixture = await _Fixture.create();
      var runtime = fixture.runtime;
      final host = fixture.host;
      if (changed) {
        await runtime.ensureReady('account-a');
        await runtime.close();
        // 同账户和同设备，只推进持久绑定代次，旧成功回执也不可复用。
        await fixture.store.convergeFinalizedBinding(ChatBinding(
          userId: _binding.userId,
          accountId: 'account-b',
          bindingScope: _binding.bindingScope,
        ));
        await fixture.store.convergeFinalizedBinding(_binding);
        runtime = fixture.createRuntime();
        addTearDown(runtime.close);
      }
      final access = host.access = Completer<ChatAccess>();
      host.enteredAccess = Completer<void>();
      final wake = runtime.handleWake();
      await host.enteredAccess.future.timeout(const Duration(seconds: 3));
      final transport = fixture.transport;
      final publishing = Completer<void>();
      final release = Completer<void>();
      transport.onPublish = () async {
        publishing.complete();
        await release.future;
      };
      access.complete(_packageTestAccess());
      try {
        await publishing.future.timeout(const Duration(seconds: 3));
        expect(transport.fetches, 0);
      } finally {
        release.complete();
      }
      await wake.timeout(const Duration(seconds: 3));
      expect(transport.published, hasLength(1));
      expect(transport.fetches, 1);
    });
  }

  test('并发 wake 共用一次补拉链，毒化密文无进展后停止', () async {
    final fixture = await _Fixture.create();
    await fixture.runtime.ensureReady('account-a');
    fixture.transport.messages.add(_Message(1, poison: true));
    await Future.wait([
      fixture.runtime.handleWake(),
      fixture.runtime.handleWake(),
      fixture.runtime.handleWake(),
    ]);
    expect(fixture.transport.maximumActive, 1);
    expect(fixture.transport.fetches, 1);
    expect(fixture.transport.acknowledged, isEmpty);
    expect(
      fixture.transport.lastRealtimeDiagnosticCode,
      'chat_mailbox_no_progress',
    );
    await fixture.runtime
        .close(); // 取消有界补拉 Timer，停止后不再访问邮箱。 / Cancel the timer with a boundary, and no longer access the mailbox after stopping.
  });

  for (final terminal in ['binding', 'clear', 'close']) {
    test('补拉等待期间$terminal发生，晚到密文不落库不ACK', () async {
      final fixture = await _Fixture.create();
      await fixture.runtime.ensureReady('account-a');
      fixture.transport.fetch = Completer<List<ChatMailboxMessage>>();
      fixture.transport.enteredFetch = Completer<void>();
      final rejected = expectLater(
        fixture.runtime.handleWake(),
        throwsStateError,
      );
      await fixture.transport.enteredFetch!.future;
      Future<void>? closing;
      if (terminal == 'binding') {
        fixture.host.account = const ChatRuntimeAccount(
          hostIndex: 0,
          chainId: 'fixture-chain',
          bindingScope:
              '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          userId: 'user-a',

          accountId: 'account-b',
          displayName: 'A',
        );
      } else if (terminal == 'clear') {
        await fixture.runtime.clearAllForUserId(
          userId: 'user-a',
          accountId: 'account-a',
        );
      } else {
        closing = fixture.runtime.close();
      }
      fixture.transport.fetch!.complete([_Message(1)]);
      await rejected;
      if (closing != null) {
        await closing;
      }
      expect(fixture.transport.acknowledged, isEmpty);
      expect(fixture.crypto.processed, 0);
    });
  }

  test('许可请求返回前换绑，不能交付旧许可，失败 transport 被回收', () async {
    final fixture = await _Fixture.create();
    fixture.host.access = Completer<ChatAccess>();
    final rejected = expectLater(
      fixture.runtime.ensureReady('account-a'),
      throwsStateError,
    );
    await fixture.host.enteredAccess.future;
    fixture.host.account = const ChatRuntimeAccount(
      hostIndex: 0,
      chainId: 'fixture-chain',
      bindingScope:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      userId: 'user-a',

      accountId: 'account-b',
      displayName: 'A',
    );
    fixture.host.access!.complete(
      ChatAccess(
        realtimeUrl: Uri.parse(
          'wss://chat.example.test/api/citizenserve/chat/realtime',
        ),
        accessToken: 'synthetic-token',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      ),
    );
    await rejected;
    expect(fixture.transport.closes, 1);
    expect(fixture.transport.published, isEmpty);
  });
}

final class _UploadMarkerReads extends IOOverrides {
  int present = 0;
  int absent = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path.endsWith('.cipher.uploaded')
        ? _CountedUploadMarker(file, this)
        : file;
  }
}

class _CountedUploadMarker implements File {
  _CountedUploadMarker(this.file, this.reads);
  final File file;
  final _UploadMarkerReads reads;

  @override
  Future<bool> exists() async {
    final found = await file.exists();
    if (found) {
      reads.present++;
    } else {
      reads.absent++;
    }
    return found;
  }

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => file.writeAsString(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _runLatencyMatrix() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final reverse in [false, true]) {
    final direction = reverse ? 'iOS->Android' : 'Android->iOS';
    Future<void> runMatrix(
      _UploadMarkerReads reads,
      Future<void> Function(ChatStoredMessage) paint,
    ) async {
      final root = await createMlsTestDirectory();
      final senderUser = reverse ? 'user-b' : 'user-a';
      final receiverUser = reverse ? 'user-a' : 'user-b';
      final sender = await createTestMlsDevice(root, 'sender', cid: senderUser);
      final receiver = await createTestMlsDevice(
        root,
        'receiver',
        cid: receiverUser,
      );
      final receiverPackage = await receiver.crypto.createKeyPackage(
        receiver.identity,
      );
      final group = await sender.crypto.withMessage(
        'latency-create',
        () => sender.crypto.createGroup(''),
      );
      final added = await sender.crypto.withMessage(
        'latency-add',
        () => sender.crypto.addMembers(group.groupId, [receiverPackage]),
      );
      await sender.crypto.finishCommit('latency-add', accepted: true);
      await receiver.crypto.withMessage(
        'latency-join',
        () => receiver.crypto.groupProcess(added.welcome!),
      );

      ChatRuntime open(
        TestMlsDevice device,
        String user,
        ChatStore store,
        void Function(_TransportRuntimeSync) configure, {
        required Future<bool> Function() authorizeAttachment,
        ChatMediaLimits limits = const TestChatMediaLimits(),
      }) {
        final host = _HostRuntimeSync()
          ..account = ChatRuntimeAccount(
            hostIndex: _accountRuntimeSync.hostIndex,
            chainId: _accountRuntimeSync.chainId,
            bindingScope: _accountRuntimeSync.bindingScope,
            userId: user,
            accountId: 'account-$user',
            displayName: user,
          )
          ..authorizeAttachment = authorizeAttachment
          ..limits = limits;
        return TestChatRuntime(
          host: host,
          store: store,
          documentsDirectoryProvider: () async => device.root,
          stateStoreFactory: (_) async => device.store,
          transportFactory: ({required identity, required accessProvider}) {
            final transport = _TransportRuntimeSync(
              accessProvider,
              store,
              directGroup: mlsGroupIdBytes(group.groupId),
              ownerUserId: user,
              ownerAccountId: 'account-$user',
            );
            configure(transport);
            return transport;
          },
        );
      }

      final sendStore = ChatStore(), recvStore = ChatStore();
      late _TransportRuntimeSync sendTransport, recvTransport;
      late ChatRuntime inbound;
      late List<int> ciphertext;
      late Completer<String> accepted;
      Completer<void>? releaseSenderReply;
      String? wakeMessage;
      Stopwatch? wakeTimer;
      int? wakeVisibleMicros;
      int? wakeVisibleFromSend;
      var rejectWakeAck = false;
      var wakeAckAttempts = 0;
      var wakeFetches = 0;
      String? wakeFirstError;
      late Stopwatch sendTimer;
      var viaWake = false;
      final voiceDownloads = <String>[];
      var interruptVoice = false;
      var senderMayUpload = false;
      var sendMembershipChecks = 0;
      var receiveMembershipChecks = 0;
      final outbound = open(sender, senderUser, sendStore, (value) {
        sendTransport = value
          ..remotePackages = [receiverPackage]
          ..acceptUpload = (source) async {
            ciphertext = await source.readAsBytes();
          }
          ..acceptDelivery = (wire) async {
            final envelope = EncryptedMessage.fromBuffer(wire);
            final reply = accepted;
            if (viaWake) {
              wakeMessage = envelope.messageId;
              recvTransport.messages.add(_Message.frame(envelope));
              wakeTimer = Stopwatch()..start();
              final notice = (rejectWakeAck ? 'c' : 'b') * 64;
              final fetches = recvTransport.fetches;
              final drained = recvTransport.drainedMailbox = Completer<void>();
              unawaited(() async {
                try {
                  final wake = inbound.handleWake(noticeId: notice);
                  if (rejectWakeAck) {
                    try {
                      await wake;
                    } on ChatConnectionException catch (error) {
                      wakeFirstError = error.code;
                      expect(await inbound.push.pendingWakes(), contains(notice));
                      expect(recvTransport.messages.single.messageId, envelope.messageId);
                    }
                    expect(wakeFirstError, 'fixture_mailbox_ack_failed');
                    await drained.future;
                  } else {
                    await Future.wait([wake, inbound.handleWake(noticeId: notice)]);
                  }
                  wakeFetches = recvTransport.fetches - fetches;
                  reply.complete(envelope.messageId);
                } catch (error, stack) {
                  reply.completeError(error, stack);
                }
              }());
              return;
            }
            unawaited(
              recvTransport
                  .onEvent!(
                    ChatMessageAvailableEvent(
                      message: _Message.frame(envelope),
                    ),
                  )
                  .then<void>(
                    (_) => reply.complete(envelope.messageId),
                    onError: reply.completeError,
                  ),
            );
            await releaseSenderReply?.future;
          };
      }, authorizeAttachment: () async {
        sendMembershipChecks++;
        if (!senderMayUpload) {
          throw const ChatConnectionException('attachment_membergate_required');
        }
        return true;
      });
      inbound = open(receiver, receiverUser, recvStore, (value) {
        recvTransport = value
          ..beforeMailboxAck = () async {
            if (wakeMessage == null) return;
            expect(wakeVisibleMicros, isNotNull);
            wakeAckAttempts++;
            if (rejectWakeAck && wakeAckAttempts == 1) {
              throw const ChatConnectionException('fixture_mailbox_ack_failed');
            }
          }
          ..acceptDownload = (path, size, digest) async {
            expect(ciphertext, hasLength(size));
            expect(sha256.convert(ciphertext).toString(), digest);
            if (interruptVoice) {
              voiceDownloads.add(path.path);
              if (voiceDownloads.length == 1) {
                // 模拟应用退出时留下的同 ID 截断密文。
                await path.writeAsBytes(ciphertext.sublist(0, size - 1));
                expect(value.attachmentAcks, isEmpty);
                return;
              }
            }
            await path.writeAsBytes(ciphertext);
          };
      }, limits: const _ZeroLimit(), authorizeAttachment: () async {
        receiveMembershipChecks++;
        throw const ChatConnectionException('attachment_membergate_required');
      });
      addTearDown(outbound.close);
      addTearDown(inbound.close);
      await outbound.ensureReady('account-$senderUser');
      await inbound.ensureReady('account-$receiverUser');
      final stopSend = await outbound.startRealtimeSync(onNotice: () async {});
      final stop = await inbound.startRealtimeSync(onNotice: () async {
        final id = wakeMessage;
        if (id == null || wakeVisibleMicros != null) return;
        final local = await recvStore.readMessagesForDisplay(
          ownerUserId: receiverUser,
          currentAccountId: 'account-$receiverUser',
          conversationId: _conversation,
        );
        final row = local.messages.where((row) => row.messageId == id).firstOrNull;
        if (row == null) return;
        await paint(row);
        wakeVisibleMicros = wakeTimer!.elapsedMicroseconds;
        wakeVisibleFromSend = sendTimer.elapsedMicroseconds;
      });
      expect(stopSend, isNotNull);
      expect(stop, isNotNull);
      addTearDown(stopSend!);
      addTearDown(stop!);

      await expectLater(
        outbound.sendMedia(
          peerUserId: receiverUser,
          conversationId: _conversation,
          media: const ChatMediaDraft(
            kind: ChatMessageKind.file,
            fileName: 'not-read.txt',
            contentType: 'text/plain',
            sourcePath: '/not-read',
            byteSize: 48,
          ),
        ),
        throwsA(isA<ChatConnectionException>().having(
          (error) => error.code, '非会员发附件', 'attachment_membergate_required',
        )),
      );
      expect(sendTransport.uploads, 0);
      final deniedChecks = sendMembershipChecks;
      final types = [
        ('text', null, ''),
        ('emoji', null, ''),
        ('sticker', null, ''),
        ('audio', ChatMessageKind.audio, 'audio/mp4'),
        ('file', ChatMessageKind.file, 'application/octet-stream'),
        ('image', ChatMessageKind.image, 'image/png'),
        ('video', ChatMessageKind.video, 'video/mp4'),
      ];
      final opened = <String>{};
      late int verifiedResolutions;
      for (final (name, kind, mime) in types) {
        senderMayUpload = kind != null;
        if (!senderMayUpload) expect(sendMembershipChecks, deniedChecks);
        for (var i = 0; i < 10; i++) {
          interruptVoice = name == 'audio' && i == 0;
          final bytes = List<int>.generate(48, (offset) => (offset + i) % 256);
          final file = await File(
            '${sender.root.path}/$name-$i',
          ).writeAsBytes(bytes);
          final deadline = Duration(seconds: kind == null ? 3 : 30);
          accepted = Completer<String>();
          viaWake = name == 'text' && (i == 1 || i == 2);
          rejectWakeAck = viaWake && i == 2;
          wakeFirstError = null;
          wakeAckAttempts = 0;
          wakeMessage = null;
          wakeVisibleMicros = null;
          wakeVisibleFromSend = null;
          releaseSenderReply =
              name == 'text' && i == 0 ? Completer<void>() : null;
          final elapsed = Stopwatch()..start();
          sendTimer = elapsed;
          Future<void> send() async {
            if (kind != null) {
              await outbound.sendMedia(
                peerUserId: receiverUser,
                conversationId: _conversation,
                media: ChatMediaDraft(
                  kind: kind,
                  fileName: '$name-$i',
                  contentType: mime,
                  sourcePath: file.path,
                  byteSize: bytes.length,
                  durationMs:
                      kind == ChatMessageKind.audio ||
                          kind == ChatMessageKind.video
                      ? 1000
                      : null,
                ),
              );
            } else if (name == 'sticker') {
              await outbound.sendSticker(
                peerUserId: receiverUser,
                conversationId: _conversation,
                packId: 'face',
                stickerId: '1',
              );
            } else {
              await outbound.sendText(
                peerUserId: receiverUser,
                conversationId: _conversation,
                text: name == 'emoji' ? '😀' : 'test-$i',
              );
            }
          }

          await send().timeout(deadline);
          final wireId = await accepted.future.timeout(
            deadline - elapsed.elapsed,
          );
          final view = await recvStore.readMessagesForDisplay(
            ownerUserId: receiverUser,
            currentAccountId: 'account-$receiverUser',
            conversationId: _conversation,
          );
          expect(view.integrityFailureCount, 0);
          final received = view.messages.singleWhere(
            (row) => row.messageId == wireId,
          );
          final content = ChatPayloadCodec.decode(received.plaintext!);
          if (name == 'text' && i == 0) {
            expect(sendTransport.combinedResolutions, 1);
            verifiedResolutions = sendTransport.resolutions;
            expect(verifiedResolutions, 1);
            final rows = recentChatTiming();
            final selection = rows.lastWhere(
              (row) => row.contains('stage=pending_selected '),
            );
            final refs = RegExp(
              r'ref=([0-9a-f]{12}) dispatch_ref=([0-9a-f]{12})',
            ).firstMatch(selection)!;
            for (final stage in [
              'direct_local_group_read',
              'direct_local_group_state',
              'direct_pending_roster_commit',
            ]) {
              expect(
                rows.where((row) => row.contains('stage=$stage ref=${refs[1]} ')),
                hasLength(1),
              );
            }
            for (final stage in ['sealed_queue_read', 'pending_queue_read']) {
              expect(rows, contains(matches('stage=$stage ref=${refs[2]} ')));
            }
            for (final stage in ['user_gate_wait', 'chat_lease_acquire',
              'chat_fence_before', 'direct_recipients', 'cipher_store_transaction']) {
              expect(rows, contains(matches('stage=$stage ref=${refs[1]} .*elapsed_us=\\d+')));
            }
            if (AppLog.diagnostics) {
              const channel = MethodChannel('citizenapp/chat/media');
              final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
              String? report;
              messenger.setMockMethodCallHandler(channel, (call) async {
                expect(call.method, 'exportChatTiming');
                report = utf8.decode(call.arguments as Uint8List);
                return true;
              });
              addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
              expect(await AppLog.exportChatTiming(), isTrue);
              final pending = refs[1]!;
              final wire = sha256.convert(utf8.encode(wireId)).toString().substring(0, 12);
              final lines = report!.split('\n');
              String phase(String name, String ref) => lines.singleWhere(
                (line) => line.contains('stage=$name ref=$ref'),
              );
              int time(String line) => int.parse(RegExp(r'^ms=(\d+)').firstMatch(line)![1]!);
              final queued = phase('queued', wire);
              expect(queued, contains('pending_ref=$pending'));
              expect(time(queued) - time(phase('pending_start', pending)), inInclusiveRange(0, 3000));
              expect(phase('direct_local_group_read', pending), matches(r'elapsed_us=\d+'));
              expect(phase('direct_binding_keys', pending), matches(r'elapsed_us=\d+'));
              expect(phase('stored', wire), matches(r'elapsed_us=\d+'));
              expect(report, isNot(contains(wireId)));
              expect(report, isNot(contains('test-0')));
            }
          }
          if (kind == null) {
            expect(sendTransport.combinedResolutions, 1);
            expect(sendTransport.resolutions, verifiedResolutions);
            expect(sendTransport.submittedCommits, isEmpty);
          }
          if (name == 'text' && i == 1) {
            final rows = recentChatTiming();
            final selected = rows.lastWhere((row) => row.contains('stage=pending_selected '));
            final pending = RegExp(r'ref=([0-9a-f]{12})').firstMatch(selected)![1];
            final gate = rows.singleWhere((row) =>
                row.contains('stage=user_gate_queued_direct_snapshot ') &&
                row.contains(' pending_ref=$pending'));
            final gateRef = RegExp(r'ref=([0-9a-f]{12})').firstMatch(gate)![1];
            for (final phase in ['entered', 'exited']) {
              expect(rows, contains(matches('stage=user_gate_${phase}_direct_snapshot ref=$gateRef ')));
            }
            expect(rows.where((row) => row.contains(' pending_ref=$pending') &&
                RegExp(r'stage=user_gate_queued_(direct_snapshot|pending_commit|direct_group) ').hasMatch(row)),
                [gate]);
          }
          expect(
            content.kind,
            kind ??
                (name == 'sticker'
                    ? ChatMessageKind.sticker
                    : ChatMessageKind.text),
          );
          if (viaWake) {
            expect(wakeVisibleMicros, lessThan(3000000));
            expect(recvTransport.acknowledged.expand((ids) => ids)
                .where((id) => id == wireId), [wireId]);
            expect(wakeFetches, rejectWakeAck ? 2 : 1);
            expect(wakeAckAttempts, rejectWakeAck ? 2 : 1);
            final ref = sha256.convert(utf8.encode(wireId)).toString().substring(0, 12);
            final records = recentChatTiming();
            expect(records, contains(matches('stage=inbound_mls ref=$ref')));
            expect(records, contains(matches('stage=inbound_stored ref=$ref')));
            for (final phase in ['inbound_verify_start', 'inbound_verify_store_end', 'mailbox_ack_start']) {
              expect(records, contains(matches('stage=$phase ref=$ref')));
            }
            if (rejectWakeAck) {
              expect(records, contains(matches(
                  'stage=mailbox_ack ref=$ref .*code=fixture_mailbox_ack_failed')));
            }
            debugPrintSynchronously(
              'notification_latency direction=$direction elapsed_us=$wakeVisibleMicros '
              'fetches=$wakeFetches ack_attempts=$wakeAckAttempts ack=ok '
              'first_code=${wakeFirstError ?? 'none'}',
            );
          } else if (kind == null) {
            await paint(received).timeout(deadline - elapsed.elapsed);
          }
          final visibleMicros = viaWake
              ? wakeVisibleFromSend!
              : elapsed.elapsedMicroseconds;
          Future<ChatMessageDeliveryState> senderState() async {
            final senderView = await sendStore.readMessagesForDisplay(
              ownerUserId: senderUser,
              currentAccountId: 'account-$senderUser',
              conversationId: _conversation,
            );
            return senderView.messages.singleWhere(
              (row) => row.messageId == wireId,
            ).deliveryState;
          }
          if (releaseSenderReply case final release?) {
            try {
              expect(await senderState(), ChatMessageDeliveryState.queued);
            } finally {
              release.complete();
            }
            debugPrintSynchronously(
              'receipt_delay direction=$direction receiver=displayed sender_before_reply=queued',
            );
          }
          if (kind != null) {
            final id = content.attachmentId!;
            expect(opened.add(id), isTrue);
            while (true) {
              final paths = await inbound.resolveCachedMediaPaths(
                conversationId: _conversation,
                contents: [content],
              );
              if (paths[id] case final path?) {
                expect(await File(path).readAsBytes(), bytes);
                break;
              }
              expect(
                elapsed.elapsed < deadline,
                isTrue,
                reason: '$name $i cache deadline',
              );
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            if (interruptVoice) {
              expect(voiceDownloads, hasLength(2));
              expect(voiceDownloads.toSet(), hasLength(1));
              final attachmentRef = sha256
                  .convert(utf8.encode(id))
                  .toString()
                  .substring(0, 12);
              expect(
                recentChatTiming(),
                contains(
                  matches(
                    'stage=attachment_receive_cipher ref=$attachmentRef .*'
                    'code=attachment_cipher_mismatch',
                  ),
                ),
              );
              expect(
                recentChatTiming(),
                contains(
                  matches('stage=attachment_receive_cache ref=$attachmentRef '),
                ),
              );
            }
          }
          expect(
            elapsed.elapsed <= deadline,
            isTrue,
            reason: '$name $i deadline',
          );
          final ref = sha256
              .convert(utf8.encode(wireId))
              .toString()
              .substring(0, 12);
          // Synthetic transport only; the production path is not contacted.
          final resultMicros = kind == null ? visibleMicros : elapsed.elapsedMicroseconds;
          while (await senderState() != ChatMessageDeliveryState.sent) {
            expect(elapsed.elapsed < deadline, isTrue, reason: '$name $i sender receipt');
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          debugPrintSynchronously(
            'latency direction=$direction kind=$name sample=$i elapsed_us=$resultMicros '
            'ref=$ref sender=sent sender_us=${elapsed.elapsedMicroseconds} code=ok',
          );
        }
      }
      expect(sendTransport.uploads, 40);
      expect(sendTransport.realtimeConnects, 1);
      expect(recvTransport.downloads, 41);
      final ackDeadline = Stopwatch()..start();
      while (recvTransport.attachmentAcks.length < 40 &&
          ackDeadline.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(recvTransport.attachmentAcks.map((ack) => ack.id).toSet(), opened);
      expect(recvTransport.attachmentAcks, hasLength(40));
      expect(reads.absent, 40, reason: '每个原附件只检查一次缺少上传标记');
      expect(receiveMembershipChecks, 0);
      expect(reads.present, 40, reason: '每个原附件只检查一次已有上传标记');
      debugPrintSynchronously(
        'upload_marker direction=$direction absent=${reads.absent} '
        'present=${reads.present} uploads=${sendTransport.uploads} '
        'acks=${recvTransport.attachmentAcks.length}',
      );
    }

    testWidgets('隔离双向逐条时效 $direction 七类各十条', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final controller = InMemoryChatController();
      await tester.pumpWidget(TestLanguageApp(
        theme: ThemeData(platform: reverse ? TargetPlatform.android : TargetPlatform.iOS),
        home: Scaffold(
          body: ChatMessageListView(
            currentUserId: reverse ? 'user-a' : 'user-b',
            chatController: controller,
            onMessageSend: (_) async {},
            resolveUser: (id) async => User(id: id),
            composerBuilder: (_) => const SizedBox.shrink(),
            onDownloadAttachment: (_) async => null,
            onMessagesChanged: () async {},
          ),
        ),
      ));
      final reads = _UploadMarkerReads();
      late Zone ioZone;
      late Completer<({ChatStoredMessage row, Completer<void> done})?> nextPaint;
      void openPaintSlot() {
        nextPaint = ioZone.run(
          Completer<({ChatStoredMessage row, Completer<void> done})?>.sync,
        );
      }
      Object? failure;
      StackTrace? stack;
      // IO 在真实时钟上运行，每条普通消息收到实际绘制回执才结束计时。
      await tester.runAsync(() async {
        ioZone = Zone.current;
        openPaintSlot();
        unawaited(IOOverrides.runWithIOOverrides(
          () => runMatrix(reads, (row) {
            final done = Completer<void>();
            nextPaint.complete((row: row, done: done));
            return done.future;
          }),
          reads,
        ).then<void>((_) {
          nextPaint.complete(null);
        }, onError: (Object error, StackTrace trace) {
          failure = error;
          stack = trace;
          if (!nextPaint.isCompleted) nextPaint.complete(null);
        }));
      });
      while (true) {
        final task = await tester.runAsync(() => nextPaint.future);
        if (task == null) break;
        openPaintSlot();
        await controller.setMessages(
          storedMessagesToChatMessages([task.row],
              currentUserId: reverse ? 'user-a' : 'user-b'),
          animated: false,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byKey(ValueKey('chat-message-row-${task.row.messageId}')), findsOneWidget);
        final ref = sha256.convert(utf8.encode(task.row.messageId)).toString().substring(0, 12);
        expect(recentChatTiming(), contains(matches('stage=displayed ref=$ref')));
        task.done.complete();
      }
      if (failure != null) Error.throwWithStackTrace(failure!, stack!);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }, timeout: const Timeout(Duration(minutes: 4)));
  }
}

void main() {
  if (Platform.environment.containsKey('CITIZEN_CHAT_BATCH_DIR')) {
    registerFullGroupAcceptance();
    return;
  }
  group('latency matrix', _runLatencyMatrix);
  group('runtime authentication', _runRuntimeAuthentication);
  group('runtime identity', _runRuntimeIdentity);
  group('runtime lifecycle', _runRuntimeLifecycle);
  group('runtime sync', _runRuntimeSync);
}
