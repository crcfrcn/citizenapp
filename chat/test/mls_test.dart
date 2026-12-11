import 'package:citizen_system/auth.dart' show ChatDevice, MlsAuthenticationProof, MlsAuthenticationRequest, MlsErrorCode, MlsException, MlsOperation;
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/runtime.dart';
import 'package:citizen_system/session.dart' show SquareApiException;
import 'package:citizen_system/sdk.dart';
import './native.dart';
import './runtime.dart';
import '../../storage/test/database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证MLS错误脱敏及认证请求的身份、期限和HTTPS边界。 / Verify the identity, duration and HTTPS boundaries of MLS error desensitization and authentication requests.

// 合同测试锁定 公民聊天 的中性身份、状态清理边界和脱敏错误码。 / Contract test pinned citizen chat's neutral identity, status cleaning boundary and desensitization error code.
void _registerBoundary() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('原生存储错误只有固定分类，不授权自动清理', () {
    final storage = MlsException.fromTechnicalMessage(
      'CHAT_MLS_STORAGE_READ_FAILED:detail',
    );
    final invalid = MlsException.fromTechnicalMessage(
      'CHAT_MLS_STATE_INVALID:detail',
    );
    expect(storage.code, MlsErrorCode.storageReadFailed);
    expect(storage.diagnosticCode, 'storage_read_failed');
    expect(invalid.code, MlsErrorCode.stateInvalid);
    expect(chatDiagnosticCode(StateError('hidden')), 'operation_failed');
    final conflict = MlsException.fromTechnicalMessage(
      'CHAT_MLS_WELCOME_CONFLICT',
      operation: MlsOperation.groupProcess,
    );
    expect(conflict.code, MlsErrorCode.welcomeConflict);
    expect(chatDiagnosticCode(conflict), 'welcome_conflict');
    expect(conflict.diagnosticOperation, 'group_process');
    expect(
      MlsException.fromTechnicalMessage('synthetic-private-detail').code,
      MlsErrorCode.operationFailed,
    );
  });

  test('已知握手原因保留，服务响应动态字段不进入诊断', () {
    expect(
      chatDiagnosticCode(
        const CitizenSdkException(
          code: CitizenSdkErrorCode.notReady,
          message: 'synthetic-private-detail',
        ),
      ),
      'sdk_admission_notReady',
    );
    expect(
      chatDiagnosticCode(const ChatConnectionException('realtime_http_503')),
      'realtime_http_503',
    );
    expect(
      chatDiagnosticCode(
        const SquareApiException(
          'synthetic-private-body',
          statusCode: 503,
          errorCode: 'synthetic-private-code',
        ),
      ),
      'service_unavailable',
    );
    expect(
      chatDiagnosticCode(
        const SquareApiException('synthetic', statusCode: 429),
      ),
      'resource_limit',
    );
  });

  test('结构化认证请求固定字段且复制正文，禁止签名域和身份注入', () {
    final bytes = [1, 2, 3];
    final request = createAuthenticationRequest(body: bytes);
    bytes[0] = 9;
    expect(request.bodyBytes, [1, 2, 3]);
    expect(() => request.bodyBytes[0] = 9, throwsUnsupportedError);
    expect(
      request.toJson().keys,
      unorderedEquals([
        'token_purpose',
        'service_origin',
        'nonce_id',
        'expires_at',
        'http_method',
        'request_target',
        'body_hex',
      ]),
    );
    expect(request.toJson()['body_hex'], '010203');
    request.validate();
  });

  test('认证拒绝非HTTPS源、地址别名、过期挑战和非法请求', () {
    for (final request in [
      createAuthenticationRequest(
        origin: Uri(scheme: 'http', host: 'api.example.test').toString(),
      ),
      createAuthenticationRequest(
        origin: Uri(scheme: 'ws', host: 'api.example.test').toString(),
      ),
      createAuthenticationRequest(origin: 'wss://api.example.test'),
      createAuthenticationRequest(origin: 'https://user@api.example.test'),
      createAuthenticationRequest(origin: 'https://api.example.test/path'),
      createAuthenticationRequest(origin: 'https://api.example.test?query'),
      createAuthenticationRequest(origin: 'https://api.example.test#fragment'),
      createAuthenticationRequest(target: '//other.example.test/path'),
      createAuthenticationRequest(target: '/path#fragment'),
      createAuthenticationRequest(target: '/path%xx'),
      createAuthenticationRequest(target: '/path\nheader'),
      createAuthenticationRequest(method: 'post'),
      createAuthenticationRequest(challenge: '22'),
      createAuthenticationRequest(expiry: 0),
      createAuthenticationRequest(
        expiry: DateTime.now().millisecondsSinceEpoch + 600000,
      ),
      createAuthenticationRequest(body: [-1]),
      createAuthenticationRequest(body: [256]),
      createAuthenticationRequest(
        body: List.filled(MlsAuthenticationRequest.maxBodyBytes + 1, 0),
      ),
    ]) {
      expect(request.validate, throwsArgumentError);
    }
  });
}

// 验证早到密文持久去重及MLS状态目录保护和链接边界。 / Verify the persistent deduning and MLS status directory protection and link boundaries of the early to the secret text.

void _registerSession() {
  TestWidgetsFlutterBinding.ensureInitialized();
  requireMlsTestLibrary();
  test('早到MLS密文在同一原生状态保存、去重及校验所有者', () async {
    final root = await Directory.systemTemp.createTemp('chat_pending_');
    addTearDown(() => root.delete(recursive: true));
    final store = MlsStateStore(
      Directory(await root.resolveSymbolicLinks()),
      ownerUserId: 'user',
    );
    final identity = await store.prepareIdentity();
    const wire = MlsWireMessage(wireBytes: [1, 2], conversationId: 'group');
    await store.queuePendingInbound(wire);
    await store.queuePendingInbound(wire);
    expect((await store.readPendingInbound()).single.wireHex, wire.wireHex);
    store.dispose();
    expect((await store.readIdentity()).deviceId, identity.deviceId);
    await expectLater(
      MlsStateStore(store.directory, ownerUserId: 'other').readPendingInbound(),
      throwsA(isA<MlsException>()),
    );
    await store.clearPendingInbound();
    expect(await store.readPendingInbound(), isEmpty);
    await File('${store.path}/state.bin').writeAsString('broken', flush: true);
    await expectLater(store.readIdentity(), throwsA(isA<MlsException>()));
    expect(await File('${store.path}/state.bin').readAsString(), 'broken');
  });
  test('平台验证后的系统目录别名被规范化，末级符号链接仍拒绝', () async {
    final root = await Directory.systemTemp.createTemp('chat_platform_path_');
    addTearDown(() => root.delete(recursive: true));
    const channel = MethodChannel('citizenapp/chat/storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var path = root.path;
    messenger.setMockMethodCallHandler(channel, (call) async => {'path': path});
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = await MlsStateStore.prepare('synthetic-user');
    expect(store.path, await root.resolveSymbolicLinks());
    final identity = await store.prepareIdentity();
    // 平台再次打开既有目录不需要创建标记，仍复用原身份。 / The platform does not need to create tags to open the existing directory again, and still reuses the original identity.
    final reopened = await MlsStateStore.prepare('synthetic-user');
    expect((await reopened.prepareIdentity()).deviceId, identity.deviceId);
    final link = await Link('${root.path}/link').create(root.path);
    path = link.path;
    await expectLater(
      MlsStateStore.prepare('synthetic-user'),
      throwsA(
        isA<MlsException>().having(
          (error) => error.code,
          'code',
          MlsErrorCode.directoryInvalid,
        ),
      ),
    );
  });
  test('未准备或符号链接存储目录不得用于MLS', () async {
    final root = await Directory.systemTemp.createTemp(
      'chat_storage_boundary_',
    );
    addTearDown(() => root.delete(recursive: true));
    final missing = MlsStateStore(
      Directory('${root.path}/missing'),
      ownerUserId: 'user',
    );
    await expectLater(
      missing.ensureReady(),
      throwsA(
        isA<MlsException>().having(
          (e) => e.code,
          'code',
          MlsErrorCode.directoryUnavailable,
        ),
      ),
    );
    final link = await Link('${root.path}/link').create(root.path);
    await expectLater(
      MlsStateStore(Directory(link.path), ownerUserId: 'user').ensureReady(),
      throwsA(
        isA<MlsException>().having(
          (e) => e.code,
          'code',
          MlsErrorCode.directoryInvalid,
        ),
      ),
    );
  });
}

void _runMlsProtocol() {
  group("mls/boundary_test", _registerBoundary);
  group("mls/session_test", _registerSession);
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证MLS发送和接收中断后从原生持久状态恢复相同结果。 / Verify that MLS recovers the same result from the native persistent state after the transmission and reception interruption.

void _registerNativeSession() {
  requireMlsTestLibrary();
  test('MLS发送和接收在宿主落库前中断，重建后仍恢复相同结果', () async {
    final root = await Directory.systemTemp.createTemp('chat_native_session_');
    addTearDown(() => root.delete(recursive: true));
    Future<MlsStateStore> fixture(String user) async {
      final directory = await Directory('${root.path}/$user').create();
      final store = MlsStateStore(
        Directory(await directory.resolveSymbolicLinks()),
        ownerUserId: user,
      );
      await store.prepareIdentity();
      return store;
    }

    final aStore = await fixture('alice'), bStore = await fixture('bob');
    final aId = await aStore.readIdentity(), bId = await bStore.readIdentity();
    final a = MlsCrypto(identity: aId, stateStore: aStore),
        b = MlsCrypto(identity: bId, stateStore: bStore);
    final package = await b.createKeyPackage(bId, lastResort: true);
    await a.withMessage('create', () => a.createGroup('group'));
    final added = await a.withMessage(
      'add',
      () => a.addMembers('group', [package]),
    );
    await a.finishCommit('add', accepted: true);
    await b.withMessage('welcome', () => b.groupProcess(added.welcome!));
    // 群已建立后签认证证明，快照逐字不变；随后继续真实MLS发送和重启恢复。 / The group has established a post-sign authentication certificate, and the snapshot remains unchanged word by word; then continue to send real MLS and restart recovery.
    final snapshot = File('${aStore.path}/state.bin');
    final beforeAuthentication = await snapshot.readAsBytes();
    final authentication = await aStore.signAuthentication(
      accountId: '0x${List.filled(32, '11').join()}',
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
      request: MlsAuthenticationRequest(
        tokenPurpose: 'device',
        serviceOrigin: 'https://api.example.test',
        nonceId: '0x${List.filled(32, '22').join()}',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 120000,
        httpMethod: 'POST',
        requestTarget: '/auth/session',
        bodyBytes: utf8.encode('synthetic request'),
      ),
    );
    expect(authentication.toJson()['device_id'], aId.deviceId);
    expect(await snapshot.readAsBytes(), beforeAuthentication);
    final first = await a.withMessage(
      'message-a',
      () => a.groupCreateMessage('group', utf8.encode('合成消息')),
    );
    final restarted = MlsCrypto(
      identity: await aStore.readIdentity(),
      stateStore: aStore,
    );
    final retry = await restarted.withMessage(
      'message-a',
      () => restarted.groupCreateMessage('group', utf8.encode('合成消息')),
    );
    expect(retry.wireHex, first.wireHex);
    final result = await b.withMessage(
      'message-b',
      () => b.groupProcess(first),
    );
    expect(utf8.decode(result.plaintext!), '合成消息');
    expect(result.senderMemberIdentity, 'alice:${aId.deviceId}');
    final restartedReceiver = MlsCrypto(
      identity: await bStore.readIdentity(),
      stateStore: bStore,
    );
    final recovered = await restartedReceiver.withMessage(
      'message-b',
      () => restartedReceiver.groupProcess(first),
    );
    expect(recovered.plaintext, result.plaintext);
    expect(recovered.senderMemberIdentity, result.senderMemberIdentity);
    await restartedReceiver.acknowledgeMessage('message-b');
    final duplicate = await restartedReceiver.withMessage(
      'message-b',
      () => restartedReceiver.groupProcess(first),
    );
    expect(duplicate.status, GroupProcessStatus.stale);
    expect(duplicate.committed, isTrue);
    expect(duplicate.plaintext, isNull);
    await expectLater(a.groupCreateMessage('group', [1]), throwsStateError);
    await expectLater(
      restarted.withMessage(
        'message-a',
        () => restarted.groupCreateMessage('group', [2]),
      ),
      throwsA(isA<MlsException>()),
    );
  });
}

// 通过真实FFI验证MLS身份复用、认证证明及损坏状态拒绝。 / Through real FFI verification of MLS identity reuse, authentication certificate and damage status rejection.

MlsAuthenticationRequest _authenticationRequest() => MlsAuthenticationRequest(
  tokenPurpose: 'device',
  serviceOrigin: 'https://api.example.test',
  nonceId: '0x${List.filled(32, '22').join()}',
  expiresAt: DateTime.now().millisecondsSinceEpoch + 120000,
  httpMethod: 'POST',
  requestTarget: '/auth/session?scope=chat',
  bodyBytes: [1, 2, 3],
);

void _registerNative() {
  requireMlsTestLibrary();
  test('原生诊断只公开固定码和操作，私密技术文本不进入用户提示', () {
    for (final entry in {
      'CHAT_MLS_REQUEST_CONFLICT:合成私密文本': MlsErrorCode.requestConflict,
      'CHAT_MLS_PENDING_FULL:合成私密文本': MlsErrorCode.pendingFull,
      '生成 OpenMLS KeyPackage 失败:合成私密文本': MlsErrorCode.keyPackageFailed,
      '未知合成私密文本': MlsErrorCode.operationFailed,
    }.entries) {
      final error = MlsException.fromTechnicalMessage(
        entry.key,
        operation: MlsOperation.keyPackage,
      );
      expect(error.code, entry.value);
      expect(error.diagnosticOperation, 'key_package');
      expect(error.diagnosticCode, isNot(contains('私密文本')));
      expect(error.userMessage, isNot(contains('私密文本')));
    }
  });
  test('真实FFI坏请求带精确操作名和固定分类', () {
    final bindings = MlsBindings.load();
    expect(
      () => bindings.callJson(bindings.createKeyPackage, {'unexpected': true}),
      throwsA(
        isA<MlsException>()
            .having((e) => e.code, 'code', MlsErrorCode.invalidRequest)
            .having((e) => e.operation, 'operation', MlsOperation.keyPackage),
      ),
    );
    expect(
      () => bindings.callJson(bindings.identity, {'unexpected': true}),
      throwsA(
        isA<MlsException>().having(
          (e) => e.operation,
          'operation',
          MlsOperation.identity,
        ),
      ),
    );
  });
  test('存储重开复用同一身份和同一KeyPackage', () async {
    final created = await Directory.systemTemp.createTemp('chat_persistence_');
    final root = Directory(await created.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final directory = await Directory('${root.path}/before').create();
    final before = MlsStateStore(directory, ownerUserId: 'user-a');
    final identity = await before.prepareIdentity();
    final crypto = MlsCrypto(identity: identity, stateStore: before);
    final first = await crypto.createKeyPackage(identity, lastResort: true);
    before.dispose();
    final after = MlsStateStore(directory, ownerUserId: 'user-a');
    addTearDown(after.dispose);
    final restored = await after.readIdentity();
    expect(restored.deviceId, identity.deviceId);
    expect(restored.publicKey, identity.publicKey);
    final reopened = MlsCrypto(identity: restored, stateStore: after);
    final replay = await reopened.createKeyPackage(restored, lastResort: true);
    expect(replay.keyPackageRef, first.keyPackageRef);
    expect(replay.keyPackageHex, first.keyPackageHex);
    expect(replay.notBeforeMillis, first.notBeforeMillis);
    expect(replay.notAfterMillis, first.notAfterMillis);
  });
  test('KeyPackage只在已持久化的同一MLS身份上生成', () async {
    final root = await Directory.systemTemp.createTemp('chat_native_identity_');
    addTearDown(() => root.delete(recursive: true));
    final store = MlsStateStore(
      Directory(await root.resolveSymbolicLinks()),
      ownerUserId: 'user-a',
    );
    final identity = await store.prepareIdentity();
    final crypto = MlsCrypto(identity: identity, stateStore: store);
    final package = await crypto.createKeyPackage(identity, lastResort: true);
    final again = await crypto.createKeyPackage(
      await store.readIdentity(),
      lastResort: true,
    );
    expect(package.keyPackageHex, again.keyPackageHex);
    expect(package.lastResort, isTrue);
    expect(
      package.notAfterMillis - package.notBeforeMillis,
      (84 * 24 + 1) * 60 * 60 * 1000,
    );
    expect(identity.publicKey, matches(RegExp(r'^0x[0-9a-f]{64}$')));
    expect((await store.readIdentity()).deviceId, identity.deviceId);
    expect((await store.prepareIdentity()).deviceId, identity.deviceId);
    final wrongOwner = MlsStateStore(store.directory, ownerUserId: 'other');
    await expectLater(wrongOwner.readIdentity(), throwsA(isA<MlsException>()));
  });

  test('真实FFI认证复用MLS身份，重建后签名一致且不改快照', () async {
    final root = await Directory.systemTemp.createTemp('chat_native_auth_');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory(await root.resolveSymbolicLinks());
    final store = MlsStateStore(directory, ownerUserId: 'user-a');
    final identity = await store.prepareIdentity();
    final request = _authenticationRequest();
    final account = '0x${List.filled(32, '11').join()}';
    final snapshot = File('${directory.path}/state.bin');
    final before = await snapshot.readAsBytes();
    final proof = await store.signAuthentication(
      accountId: account,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
      request: request,
    );
    store.dispose();
    final restarted = MlsStateStore(directory, ownerUserId: 'user-a');
    final again = await restarted.signAuthentication(
      accountId: account,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
      request: request,
    );
    expect(again.toJson(), proof.toJson());
    expect(proof.toJson()['user_id'], identity.userId);
    expect(proof.toJson()['device_id'], identity.deviceId);
    expect(proof.toJson()['public_key'], identity.publicKey);
    expect(
      proof.toJson().keys,
      unorderedEquals([
        'user_id',
        'device_id',
        'public_key',
        'account_id',
        'chain_id',
        'genesis_hash',
        'token_purpose',
        'service_origin',
        'nonce_id',
        'expires_at',
        'http_method',
        'request_target',
        'body_hash',
        'signature',
      ]),
    );
    expect(proof.toJson()['signature'], matches(RegExp(r'^0x[0-9a-f]{128}$')));
    expect(await snapshot.readAsBytes(), before);
    final wrongOwner = MlsStateStore(directory, ownerUserId: 'other');
    await expectLater(
      wrongOwner.signAuthentication(
        accountId: account,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        request: request,
      ),
      throwsA(isA<MlsException>()),
    );
  });

  test('认证缺状态或损坏时失败，禁止补身份或清空恢复', () async {
    final root = await Directory.systemTemp.createTemp('chat_native_auth_bad_');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory(await root.resolveSymbolicLinks());
    final store = MlsStateStore(directory, ownerUserId: 'user-a');
    await store.prepareIdentity();
    final snapshot = File('${directory.path}/state.bin');
    final request = _authenticationRequest();
    Future<MlsAuthenticationProof> sign() => store.signAuthentication(
      accountId: '0x${List.filled(32, '11').join()}',
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
      request: request,
    );
    await snapshot.writeAsString('synthetic corrupt state');
    await expectLater(sign(), throwsA(isA<MlsException>()));
    await expectLater(store.prepareIdentity(), throwsA(isA<MlsException>()));
    expect(await snapshot.readAsString(), 'synthetic corrupt state');
    await snapshot.delete();
    await expectLater(sign(), throwsA(isA<MlsException>()));
    await expectLater(store.prepareIdentity(), throwsA(isA<MlsException>()));
    expect(await snapshot.exists(), isFalse);
  });
  test('真实FFI拒绝错误属主后释放锁，主动重试继续使用原MLS身份和快照', () async {
    final temporary = await Directory.systemTemp.createTemp('chat_lock_retry_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final store = MlsStateStore(root, ownerUserId: 'original-user');
    final identity = await store.prepareIdentity();
    final snapshot = File('${root.path}/state.bin');
    final before = await snapshot.readAsBytes();
    final wrong = MlsStateStore(root, ownerUserId: 'other-user');
    await expectLater(wrong.readIdentity(), throwsA(isA<MlsException>()));
    expect((await store.readIdentity()).deviceId, identity.deviceId);
    final proof = await store.signAuthentication(
      accountId: '0x${List.filled(32, '11').join()}',
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
      request: _authenticationRequest(),
    );
    expect(proof.toJson()['device_id'], identity.deviceId);
    expect(await snapshot.readAsBytes(), before);
  });
  test('空锁目录严格读取不生成身份，随后自动准备正常完成', () async {
    final temporary = await Directory.systemTemp.createTemp('chat_lock_empty_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/state.lock').writeAsBytes([]);
    final store = MlsStateStore(root, ownerUserId: 'existing-user');
    await expectLater(store.readIdentity(), throwsA(isA<MlsException>()));
    await expectLater(store.readIdentity(), throwsA(isA<MlsException>()));
    expect(await File('${root.path}/state.bin').exists(), isFalse);
    final identity = await store.prepareIdentity();
    expect((await store.readIdentity()).deviceId, identity.deviceId);
  });
  test('既有空目录自动准备、回执中断复用、已交付缺失不换钥', () async {
    final temp = await Directory.systemTemp.createTemp('chat_phase_');
    final root = Directory(await temp.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final store = MlsStateStore(root, ownerUserId: 'phase-user');
    final first = await store.prepareIdentity();
    final before = await File('${root.path}/state.bin').readAsBytes();
    await File(
      '${root.path}/state.lock',
    ).writeAsString('initializing\n', flush: true);
    expect((await store.prepareIdentity()).deviceId, first.deviceId);
    expect(await File('${root.path}/state.bin').readAsBytes(), before);
    await File('${root.path}/state.bin').delete();
    await expectLater(
      store.prepareIdentity(),
      throwsA(
        isA<MlsException>().having(
          (e) => e.code,
          'code',
          MlsErrorCode.stateMissing,
        ),
      ),
    );
    expect(await File('${root.path}/state.bin').exists(), isFalse);
  });
  test('同CID三设备移除只影响指定叶子，伪造KeyPackage登记身份拒绝', () async {
    final temporary = await Directory.systemTemp.createTemp('mls_leaf_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final devices = <ChatDevice>[], cryptos = <MlsCrypto>[];
    for (var index = 0; index < 3; index++) {
      final directory = await Directory('${root.path}/$index').create();
      final store = MlsStateStore(directory, ownerUserId: 'CID-A');
      final identity = await store.prepareIdentity();
      devices.add(identity);
      cryptos.add(MlsCrypto(identity: identity, stateStore: store));
    }
    final b = await cryptos[1].createKeyPackage(devices[1], lastResort: true);
    final c = await cryptos[2].createKeyPackage(devices[2], lastResort: true);
    await cryptos[0].withMessage(
      'create',
      () => cryptos[0].createGroup('exact-leaves'),
    );
    final forged = MlsKeyPackage(
      userId: 'CID-A',
      deviceId: devices[1].deviceId,
      keyPackageRef: c.keyPackageRef,
      keyPackageBytes: c.keyPackageBytes,
      cipherSuite: c.cipherSuite,
      notBeforeMillis: c.notBeforeMillis,
      notAfterMillis: c.notAfterMillis,
      lastResort: true,
    );
    await expectLater(
      cryptos[0].withMessage(
        'forged',
        () => cryptos[0].addMembers('exact-leaves', [forged]),
      ),
      throwsA(isA<MlsException>()),
    );
    expect((await cryptos[0].groupState('exact-leaves')).memberCount, 1);
    final added = await cryptos[0].withMessage(
      'add',
      () => cryptos[0].addMembers('exact-leaves', [b, c]),
    );
    await cryptos[0].finishCommit('add', accepted: true);
    for (var index = 1; index < 3; index++) {
      await cryptos[index].withMessage(
        'welcome',
        () => cryptos[index].groupProcess(added.welcome!),
      );
    }
    final target = 'CID-A:${devices[1].deviceId}';
    await expectLater(
      cryptos[0].withMessage(
        'duplicate-remove',
        () => cryptos[0].removeMembers('exact-leaves', [target, target]),
      ),
      throwsA(isA<MlsException>()),
    );
    await expectLater(
      cryptos[0].withMessage(
        'unknown-remove',
        () => cryptos[0].removeMembers('exact-leaves', [
          target,
          'CID-A:${'00' * 32}',
        ]),
      ),
      throwsA(isA<MlsException>()),
    );
    expect((await cryptos[0].groupState('exact-leaves')).memberCount, 3);
    final removed = await cryptos[0].withMessage(
      'remove',
      () => cryptos[0].removeMembers('exact-leaves', [target]),
    );
    await cryptos[0].finishCommit('remove', accepted: true);
    expect(removed.removedMemberIdentities, [target]);
    final accepted = await cryptos[2].withMessage(
      'commit',
      () => cryptos[2].groupProcess(removed.commit),
    );
    expect(accepted.selfRemoved, false);
    expect(accepted.senderMemberIdentity, 'CID-A:${devices[0].deviceId}');
    expect(
      (await cryptos[2].groupState('exact-leaves')).memberIdentities,
      unorderedEquals(
        [
          devices[0],
          devices[2],
        ].map((identity) => 'CID-A:${identity.deviceId}'),
      ),
    );
  });
}

// 核对本轮真实动态库导出全部声明聊天C接口。 / Check that this round of real dynamic library exports all declaration chat C interfaces.

void _registerSymbol() {
  test('本轮独立动态库真实导出头文件中的全部聊天FFI接口', () {
    final file = Platform.environment['MLS_TEST_LIBRARY'];
    expect(file, isNotNull, reason: '必须由本产品测试入口交付本轮真实原生库');
    final library = DynamicLibrary.open(file!);
    final header = File('chat/mls/mls.h').readAsStringSync();
    final names = RegExp(
      r'\b(mls_[a-z_]+)\s*\(',
    ).allMatches(header).map((value) => value.group(1)!).toSet();
    expect(names.length, 10);
    for (final name in names) {
      expect(
        library.lookup<NativeFunction<Void Function()>>(name).address,
        isNot(0),
        reason: name,
      );
    }
    for (final name in [
      'mls_rekey_state_json',
      'mls_two_party_smoke_json',
      'mls_device_identity_json',
      'mls_encrypt_json',
      'mls_decrypt_json',
    ]) {
      expect(
        () => library.lookup<NativeFunction<Void Function()>>(name),
        throwsArgumentError,
        reason: '禁止重新导出退役接口$name',
      );
    }
  });
}

void _runMlsNative() {
  group("mls/native_session_test", _registerNativeSession);
  group("mls/native_test", _registerNative);
  group("mls/symbol_test", _registerSymbol);
}

// 以真实MLS验证同CID通讯录同步、丢失回执恢复和精确设备移除。 / Synchronization with CID contacts with real MLS verification, lost receipt recovery and precise device removal.

// 以真实MLS验证同CID通讯录同步、丢失回执恢复和精确设备移除。 / Synchronization with CID contacts with real MLS verification, lost receipt recovery and precise device removal.

void _runMlsContact() {
  requireMlsTestLibrary();

  test('同CID真实MLS Welcome、快照、丢回执重启和精确叶子移除', () async {
    final temporary = await Directory.systemTemp.createTemp('contact_mls_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final relay = TestContactRelay();
    final devices = <ChatDevice>[];
    final stores = <MlsStateStore>[];
    final cryptos = <MlsCrypto>[];
    for (var index = 0; index < 3; index++) {
      final directory = await Directory('${root.path}/$index').create();
      final store = MlsStateStore(directory, ownerUserId: 'CID-A');
      final identity = await store.prepareIdentity();
      stores.add(store);
      devices.add(identity);
      cryptos.add(MlsCrypto(identity: identity, stateStore: store));
    }
    final received = [<String>[], <String>[], <String>[]];
    Future<List<List<int>>> sync(int index, {bool current = true}) =>
        MlsContactSync(
          identity: devices[index],
          crypto: cryptos[index],
          exchange: (request) async {
            // 通讯录HTTP闭集来自现行服务协议；不把原生收据/密文载荷当HTTP字段。 / The address book HTTP closed set comes from the current service agreement; the native receipt/ciphertext load is not used as an HTTP field.
            const requestFields = {
              'publish': {'action', 'key_package'},
              'state': {'action'},
              'reserve': {'action', 'group_rev', 'op_kind', 'target_devices'},
              'commit': {'action', 'op_id', 'member_devices', 'messages'},
              'ack': {'action', 'op_id', 'message_type'},
            };
            const responseFields = {
              'publish': {'is_ok'},
              'state': {
                'is_ok',
                'group_id',
                'group_rev',
                'creator_device',
                'member_devices',
                'eligible_device_ids',
                'key_packages',
                'messages',
                'pending',
                'busy',
              },
              'reserve': {
                'is_ok',
                'op_id',
                'op_kind',
                'target_devices',
                'group_rev',
              },
              'commit': {'is_ok', 'group_rev'},
              'ack': {'is_ok'},
            };
            final action = request['action'];
            expect(request.keys.toSet(), requestFields[action]);
            final result = await relay.call(devices[index].deviceId, request);
            expect(result.keys.toSet(), responseFields[action]);
            return result;
          },
          requireCurrent: () async {
            if (!current) throw StateError('owner changed');
          },
        ).synchronize(
          snapshots: () async => [utf8.encode('snapshot-$index')],
          apply: (payload) async {
            received[index].add(utf8.decode(payload));
          },
        );
    await sync(0);
    await expectLater(sync(1), throwsStateError);
    await expectLater(sync(2), throwsStateError);
    relay.loseCommitReply = true;
    await expectLater(sync(0), throwsStateError);
    final identityBefore = await stores[0].readIdentity();
    cryptos[0] = MlsCrypto(identity: identityBefore, stateStore: stores[0]);
    await sync(0);
    relay.rejectNextAckFor = devices[1].deviceId;
    await expectLater(sync(1), throwsStateError);
    cryptos[1] = MlsCrypto(
      identity: await stores[1].readIdentity(),
      stateStore: stores[1],
    );
    await sync(1);
    await sync(2);
    expect(received[1], contains('snapshot-0'));
    expect(
      received[1].where((payload) => payload == 'snapshot-0'),
      hasLength(1),
    );
    expect(received[2], contains('snapshot-0'));
    expect(
      relay.members,
      containsAll(devices.map((device) => device.deviceId)),
    );
    relay.eligible.remove(devices[1].deviceId);
    relay.packages.remove(devices[1].deviceId);
    await sync(0);
    await sync(2);
    expect(
      (await cryptos[0].groupState(relay.group)).memberIdentities,
      unorderedEquals(
        [devices[0], devices[2]].map((device) => 'CID-A:${device.deviceId}'),
      ),
    );
    expect(
      (await cryptos[2].groupState(relay.group)).memberIdentities,
      unorderedEquals(
        [devices[0], devices[2]].map((device) => 'CID-A:${device.deviceId}'),
      ),
    );
    expect(
      (await stores[0].readIdentity()).publicKey,
      identityBefore.publicKey,
    );
    final calls = relay.receipts.length;
    await expectLater(sync(0, current: false), throwsStateError);
    expect(relay.receipts.length, calls);
  });

  test('拒绝旧HTTP成功字段后沿原身份和原KeyPackage恢复', () async {
    final temporary = await Directory.systemTemp.createTemp('contact_wire_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final device = await createTestMlsDevice(root, 'owner');
    final relay = TestContactRelay();
    var legacyResponse = true;
    Future<List<List<int>>> sync() => MlsContactSync(
      identity: device.identity,
      crypto: device.crypto,
      exchange: (request) async {
        final result = await relay.call(device.identity.deviceId, request);
        return legacyResponse && request['action'] == 'publish'
            ? {'ok': true}
            : result;
      },
      requireCurrent: () async {},
    ).synchronize(snapshots: () async => [], apply: (_) async {});
    await expectLater(sync(), throwsStateError);
    final keyPackage = relay.packages[device.identity.deviceId];
    legacyResponse = false;
    await sync();
    expect(relay.revision, 1);
    expect(relay.packages[device.identity.deviceId], keyPackage);
    expect(
      (await device.store.readIdentity()).deviceId,
      device.identity.deviceId,
    );
  });
}

// 验证公开通讯录复用已有MLS身份，拒绝错误属主且不补建钥。 / Verify that the public address book reuses the existing MLS identity, rejects the error of the master and does not make up the key.

// 验证公开通讯录复用已有MLS身份，拒绝错误属主且不补建钥。 / Verify that the public address book reuses the existing MLS identity, rejects the error of the master and does not make up the key.

class _ContactHost implements ChatRuntimeFixture {
  ChatRuntimeAccount account = const ChatRuntimeAccount(
    hostIndex: 1,
    chainId: 'fixture-chain',
    bindingScope:
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    userId: 'user-a',
    bindingRevision: 1,
    accountId:
        '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    displayName: 'owner',
  );
  @override
  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async => account;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('通讯录不得调用聊天网络或权益');
}

void _runRuntimeContact() {
  useIsolatedChatIsar();
  requireMlsTestLibrary();
  // 公共运行时真实调用与应用集成共享入口，避免只验证内部引擎而漏接能力。 / Public runtime real call and application integration shared entrance to avoid only verifying the internal engine and missing the ability.
  for (final change in [
    'none',
    'user',
    'account',
    'binding',
    'domain',
    'host',
  ]) {
    test(
      '公开通讯录入口复用已有MLS身份，账户${change == 'none' ? '不变完成同步' : '$change变化拒绝晚回'}',
      () async {
        final temp = await Directory.systemTemp.createTemp('contact_runtime_');
        final root = Directory(await temp.resolveSymbolicLinks());
        addTearDown(() => root.delete(recursive: true));
        final initial = MlsStateStore(root, ownerUserId: 'user-a');
        final identity = await initial.prepareIdentity();
        final host = _ContactHost(), relay = TestContactRelay();
        final runtime = TestChatRuntime(
          host: host,
          documentsDirectoryProvider: () async => root,
          stateStoreFactory: (_) async =>
              MlsStateStore(root, ownerUserId: 'user-a'),
        );
        var requests = 0, applied = 0, snapshotsRead = 0;
        final payload = utf8.encode('snapshot');
        Future<List<List<int>>> synchronize() => runtime.synchronizeContacts(
          exchange: (request) async {
            requests++;
            final result = await relay.call(identity.deviceId, request);
            if (change != 'none') {
              host.account = ChatRuntimeAccount(
                hostIndex: change == 'host' ? 2 : 1,
                chainId: 'fixture-chain',
                bindingScope: change == 'domain' ? 'other' : '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                userId: change == 'user' ? 'other-user' : 'user-a',
                bindingRevision: change == 'binding' ? 2 : 1,
                accountId: change == 'account'
                    ? '0x${'cc' * 32}'
                    : '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
                displayName: 'other',
              );
            }
            return result;
          },
          snapshots: () async {
            snapshotsRead++;
            return [payload];
          },
          apply: (_) async {
            applied++;
          },
        );
        if (change != 'none') {
          await expectLater(synchronize(), throwsStateError);
          expect(requests, 1);
          expect(snapshotsRead, 0);
        } else {
          expect(await synchronize(), [payload]);
          expect(snapshotsRead, 1);
          expect(relay.members, [identity.deviceId]);
          expect((await initial.readIdentity()).publicKey, identity.publicKey);
        }
        expect(applied, 0);
        await runtime.close();
        final before = requests;
        await expectLater(synchronize(), throwsStateError);
        expect(requests, before);
      },
    );
  }
  test('通讯录签读不补密钥，统一离线自动准备后复用同一设备同步', () async {
    final temporary = await Directory.systemTemp.createTemp(
      'mls_contact_empty_',
    );
    final root = Directory(
      await (await Directory(
        '${temporary.path}/mls',
      ).create()).resolveSymbolicLinks(),
    );
    addTearDown(() => temporary.delete(recursive: true));
    final host = _ContactHost();
    final runtime = TestChatRuntime(
      host: host,
      documentsDirectoryProvider: () async => temporary,
      stateStoreFactory: (user) async => MlsStateStore(root, ownerUserId: user),
    );
    addTearDown(runtime.close);
    var exchanges = 0;
    final relay = TestContactRelay();
    ChatDevice? identity;
    Future<List<List<int>>> sync() => runtime.synchronizeContacts(
      exchange: (request) async {
        exchanges++;
        return relay.call(identity!.deviceId, request);
      },
      snapshots: () async => [utf8.encode('synthetic snapshot')],
      apply: (_) async {},
    );
    await expectLater(sync(), throwsA(isA<MlsException>()));
    expect(exchanges, 0);
    expect(await File('${root.path}/state.bin').exists(), isFalse);
    identity = await runtime.readLocalMlsIdentity();
    expect(await sync(), [utf8.encode('synthetic snapshot')]);
    expect((await runtime.readLocalMlsIdentity()).deviceId, identity.deviceId);
    expect(exchanges, greaterThan(0));
  });
  test('公开通讯录入口拒绝错误所有者，不联网且不补建身份', () async {
    final temp = await Directory.systemTemp.createTemp('contact_wrong_owner_');
    final root = Directory(await temp.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final runtime = TestChatRuntime(
      host: _ContactHost(),
      documentsDirectoryProvider: () async => root,
      stateStoreFactory: (_) async =>
          MlsStateStore(root, ownerUserId: 'other-user'),
    );
    await expectLater(
      runtime.synchronizeContacts(
        exchange: (_) async => throw StateError('不应联网'),
        snapshots: () async => [],
        apply: (_) async => fail('不应应用业务数据'),
      ),
      throwsStateError,
    );
    expect(File('${root.path}/state.bin').existsSync(), false);
    await runtime.close();
  });
}

// 验证加载本轮原生库及成功检查结果复用。 / Verify the loading of this round of native libraries and the reuse of successful inspection results.

void _registerNativeLibrary() {
  test('原生检查真实加载本轮库，重复检查复用成功结果', () async {
    // 在独立 isolate 中完成首次检查，保留原用例自身的空缓存。
    await Isolate.run(() {
      requireMlsTestLibrary();
      requireMlsTestLibrary();
    });
  });
}

void main() {
  group('native', _registerNativeLibrary);
  group('mls protocol', _runMlsProtocol);
  group('mls native', _runMlsNative);
  group('mls contact', _runMlsContact);
  group('runtime contact', _runRuntimeContact);
}
