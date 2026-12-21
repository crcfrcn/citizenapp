// 验证真实 SDK 会话共享、资源生命周期及错误传递。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart' show maxQrRequestLifetimeSeconds;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import './fixture.dart';
import './sdk.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('transport', _registerTransport);
  _registerWalletInspectionDiagnostics();
  _registerSigningOutcomeContract();
  group('chain status backoff', _registerChainStatusBackoff);
}

void _registerSigningOutcomeContract() {
  test('同一签名契约解码两类结果，拒绝缺字段、混用字段及未知传输', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const methodChannel = MethodChannel('citizenapp/sdk');
    const eventChannel = MethodChannel('citizenapp/sdk/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final cases = jsonDecode(
      fixtureFile('citizen_system', 'signing_outcome.json').readAsStringSync(),
    ) as List;
    Object? decodeField(Object? value) {
      if (value is! Map) return value;
      final length = value['length'] as int;
      return Uint8List(length)..fillRange(0, length, value['byte'] as int);
    }

    final samples = [
      for (final sample in cases)
        (sample['fields'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, decodeField(value)),
        ),
    ];
    expect(samples, hasLength(3));

    var response = samples.first;
    messenger.setMockMethodCallHandler(eventChannel, (_) async => null);
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      switch (call.method) {
        case 'catalog':
          return {
            'countries': <Object>[],
            'defaultAccountDerivation':
                CitizenAccountDerivation.values.first.value,
          };
        case 'open':
          return {
            'storageScope': 'test-${'1' * 64}/legacy',
            'lifecycle': 'running',
          };
        case 'close':
          return null;
        case 'operation':
          final args = call.arguments as Map;
          scheduleMicrotask(() {
            unawaited(
              messenger.handlePlatformMessage(
                eventChannel.name,
                const StandardMethodCodec().encodeSuccessEnvelope({
                  'session': args['session'],
                  'request': args['request'],
                  'type': 'operation',
                  'value': response,
                }),
                null,
              ),
            );
          });
          return args['request'];
      }
      throw UnsupportedError(call.method);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methodChannel, null);
      messenger.setMockMethodCallHandler(eventChannel, null);
    });
    final sdk = await CitizenSdk.open(
      modules: CitizenSdkModules.wallet,
      network: CitizenNetwork.fromConfiguration(
        'CN',
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'id': 'test',
              'properties': {'genesisHash': '0x${'1' * 64}'},
            }),
          ),
        ),
      ),
    );
    addTearDown(sdk.close);
    final intent = CitizenSigningIntent(
      accountId: '0x${'11' * 32}',
      payload: Uint8List(1),
      transform: CitizenSigningTransform.raw(),
      externalSignerTransport: CitizenExternalSignerTransport.qrV1,
      opaqueAction: 0x0400,
      ttlSeconds: maxQrRequestLifetimeSeconds,
    );

    for (final sample in samples.take(2)) {
      response = sample;
      final completed =
          await sdk.beginSigning(intent).result as CitizenSigningCompleted;
      final consumed = await sdk
          .consumeExternalSignature(
            sessionId: 'synthetic-session',
            response: 'synthetic-response',
          )
          .result;
      expect(completed.accountId, intent.accountId);
      expect(completed.payloadHash, '0x${'22' * 32}');
      expect(completed.signature, sample['signature']);
      expect(consumed.signature, completed.signature);
    }

    final pendingSample = samples.last;
    response = pendingSample;
    final pending =
        await sdk.beginSigning(intent).result as CitizenExternalSigningPending;
    expect(pending.accountId, intent.accountId);
    expect(pending.payloadHash, '0x${'22' * 32}');
    expect(pending.transport, CitizenExternalSignerTransport.qrV1);
    expect(
      pending.expiresAt,
      BigInt.parse(pendingSample['expiresAt'] as String),
    );
    expect(pending.sessionId, pendingSample['sessionId']);
    expect(pending.transportRequest, pendingSample['transportRequest']);
    final integrity = throwsA(
      isA<CitizenSdkException>().having(
        (error) => error.code,
        'code',
        CitizenSdkErrorCode.integrity,
      ),
    );
    await expectLater(
      sdk
          .consumeExternalSignature(
            sessionId: pending.sessionId,
            response: 'synthetic-response',
          )
          .result,
      integrity,
    );

    for (final invalid in [
      {...pendingSample, 'transport': 'unknown'},
      {...pendingSample, 'expiresAt': 2000000000},
      {...pendingSample, 'signature': samples.first['signature']},
      {...pendingSample}..remove('sessionId'),
      {...samples.first, 'accountId': intent.accountId},
    ]) {
      response = invalid;
      await expectLater(sdk.beginSigning(intent).result, integrity);
    }
  });
}

void _registerWalletInspectionDiagnostics() {
  test('钱包检查诊断区分受理、返回、编码和解码并归还失败资源', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const methodChannel = MethodChannel('citizenapp/sdk');
    const eventChannel = MethodChannel('citizenapp/sdk/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final releases = <Object?>[];
    var mode = 'admission';
    messenger.setMockMethodCallHandler(eventChannel, (_) async => null);
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      switch (call.method) {
        case 'catalog':
          return {
            'countries': <Object>[],
            'defaultAccountDerivation':
                CitizenAccountDerivation.values.first.value,
          };
        case 'open':
          return {
            'storageScope': 'test-${'1' * 64}/legacy',
            'lifecycle': 'running',
          };
        case 'closeResource':
          releases.add((call.arguments as Map)['resource']);
          return null;
        case 'close':
          return null;
        case 'operation':
          final args = call.arguments as Map;
          if (mode == 'admission') {
            throw PlatformException(code: 'citizensdk.busy');
          }
          final payload = <String, Object?>{
            'session': args['session'] as String,
            'request': args['request'] as String,
            'type': 'operation',
            if (mode == 'decode') ...{
              'point': 'SWIFT_ENCODE',
              'value': {'resource': 'fixture-inspection', 'state': 'invalid'},
            } else
              'error': {
                'code': mode == 'sdk' ? 'queueFull' : 'integrity',
                'point': mode == 'sdk' ? 'SDK_RESULT' : 'SWIFT_ENCODE',
              },
          };
          scheduleMicrotask(() {
            unawaited(
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                  .handlePlatformMessage(
                    eventChannel.name,
                    const StandardMethodCodec().encodeSuccessEnvelope(payload),
                    null,
                  ),
            );
          });
          return args['request'];
      }
      throw UnsupportedError(call.method);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methodChannel, null);
      messenger.setMockMethodCallHandler(eventChannel, null);
    });
    final sdk = await CitizenSdk.open(
      modules: CitizenSdkModules.wallet,
      network: CitizenNetwork.fromConfiguration(
        'CN',
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'id': 'test',
              'properties': {'genesisHash': '0x${'1' * 64}'},
            }),
          ),
        ),
      ),
    );
    addTearDown(sdk.close);

    final before = (await sdk.readDiagnostics()).length;
    for (final (sample, point, code) in [
      ('admission', 'ADMISSION', CitizenSdkErrorCode.busy),
      ('sdk', 'SDK_RESULT', CitizenSdkErrorCode.queueFull),
      ('swift', 'SWIFT_ENCODE', CitizenSdkErrorCode.integrity),
      ('decode', 'DART_DECODE', CitizenSdkErrorCode.integrity),
    ]) {
      mode = sample;
      await expectLater(
        sdk.inspectWallets().result,
        throwsA(isA<CitizenSdkException>().having((e) => e.code, 'code', code)),
      );
      expect(
        (await sdk.readDiagnostics())
            .skip(before)
            .where((row) => row.method == 'inspectWallets'),
        contains(
          isA<CitizenSdkDiagnostic>()
              .having((row) => row.point, 'point', point)
              .having((row) => row.code, 'code', code.index + 1),
        ),
      );
    }
    expect(releases, ['fixture-inspection']);
  });
}

void _registerChainStatusBackoff() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('citizenapp/sdk');
  const events = MethodChannel('citizenapp/sdk/events');
  final hash = '0x${'1' * 64}';

  Future<CitizenSdk> openWithStatus(bool Function() read) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      switch (call.method) {
        case 'catalog':
          return {
            'countries': <Object>[],
            'defaultAccountDerivation':
                CitizenAccountDerivation.values.first.value,
          };
        case 'open':
          return {
            'storageScope': 'test-${hash.substring(2)}/legacy',
            'lifecycle': 'running',
          };
        case 'getSyncStatus':
          final usable = read();
          return {
            'peerCount': usable ? '1' : '0',
            'isSyncing': !usable,
            'isUsable': usable,
            'best': {'number': '30', 'hash': hash, 'finality': 'best'},
            'finalized': {
              'number': '29',
              'hash': hash,
              'finality': 'finalized',
            },
          };
        case 'close':
          return null;
      }
      throw UnsupportedError(call.method);
    });
    return CitizenSdk.open(
      modules: CitizenSdkModules.chain,
      network: CitizenNetwork.fromConfiguration(
        'CN',
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'id': 'test',
              'properties': {'genesisHash': hash},
            }),
          ),
        ),
      ),
    );
  }

  test('十次退避耗尽后停止轮询并保留失败，手动刷新可恢复', () async {
    var reads = 0;
    var usable = false;
    final sdk = await openWithStatus(() {
      reads++;
      return usable;
    });
    addTearDown(sdk.close);
    fakeAsync((clock) {
      final errors = <Object>[];
      final sub = sdk.watchSyncStatus().listen((_) {}, onError: errors.add);
      clock.flushMicrotasks();
      expect(reads, 1);

      for (var retry = 0; retry < 10; retry++) {
        clock.elapse(Duration(milliseconds: (1000 << retry) - 1));
        expect(reads, retry + 1);
        expect(errors, isEmpty);
        clock.elapse(const Duration(milliseconds: 1));
        expect(reads, retry + 2);
      }
      expect(
        errors.single,
        isA<CitizenSdkException>().having(
          (error) => error.code,
          'code',
          CitizenSdkErrorCode.timeout,
        ),
      );
      clock.elapse(const Duration(seconds: 1024));
      expect(reads, 11);

      usable = true;
      unawaited(sdk.refreshSyncStatus());
      clock.flushMicrotasks();
      expect(reads, 12);
      clock.elapse(const Duration(seconds: 1));
      expect(reads, 13);
      unawaited(sub.cancel());
      clock.flushMicrotasks();
    });
  });

  test('中途就绪后重置退避，多个订阅共享同一次探测', () async {
    var reads = 0;
    final sdk = await openWithStatus(() => ++reads == 3);
    addTearDown(sdk.close);
    fakeAsync((clock) {
      final statuses = <bool>[];
      final sub = sdk.watchSyncStatus().listen(
        (value) => statuses.add(value.isUsable),
      );
      final second = sdk.watchSyncStatus().listen((_) {});
      clock.flushMicrotasks();
      expect(reads, 1);
      clock.elapse(const Duration(seconds: 1));
      clock.elapse(const Duration(seconds: 2));
      expect(statuses, [false, false, true]);
      clock.elapse(const Duration(seconds: 1));
      expect(reads, 4);
      clock.elapse(const Duration(seconds: 1));
      expect(reads, 5);
      unawaited(second.cancel());
      unawaited(sub.cancel());
      clock.elapse(const Duration(seconds: 16));
      expect(reads, 5);
    });
  });
}

// 验证多个真实SDK共享物理通道及未声明业务调用立即失败。 / Verify that multiple real SDKs share physical channels and undeclared business calls will fail immediately.

// 公共夹具只交付明确业务函数；协议能力来自本轮真实Core。 / Public fixtures only deliver clear business functions; protocol capabilities come from this round of real Core.
void _registerTransport() {
  final core = TestCitizenSdkHarness();
  test('同例多个真实会话不替换仍在使用的物理通道', () async {
    final extra = await openTestSdk();
    expect(identical(extra.fixture, core.fixture), isTrue);
    await extra.sdk.close();
    final wire = await core.sdk.encodeAccountId(testCitizenAccountId);
    expect((await core.sdk.parseQr(wire)).accountId, testCitizenAccountId);
  });
  test('公开创建准备、提交与关闭使用真实Core并保留备份生命周期', () async {
    final opened = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      vaultMode: 1,
    );
    final prepared = await opened.sdk
        .prepareWalletCreation(wordCount: CitizenWalletWordCount.values.first)
        .result;
    final phrase = await prepared.recoveryPhrase();
    expect(phrase.bytes.isNotEmpty, isTrue);
    final profile = await prepared.commit().result;
    expect(profile.accounts, isNotEmpty);
    await phrase.release();
    await prepared.release();
    expect((await opened.sdk.getWalletState().result).hotProfile, isNotNull);
  });
  test('未声明的链事实和交易调用立即失败', () {
    expect(
      () => const TestChainReads().getFinalizedHead(),
      throwsUnimplementedError,
    );
    expect(
      () => const TestWalletReads().getWalletState(),
      throwsUnimplementedError,
    );
    expect(
      () => const TestTransactionCalls().executePreparedTransaction('missing'),
      throwsUnimplementedError,
    );
  });
  test('App公开通道原样交付Core未启用模块错误', () async {
    await expectLater(
      core.sdk.getWalletState().result,
      throwsA(
        isA<CitizenSdkException>().having(
          (e) => e.code,
          'code',
          CitizenSdkErrorCode.unsupported,
        ),
      ),
    );
    expect(core.fixture.calls.where((m) => m == 'operation'), ['operation']);
    final text = await core.sdk.encodeAccountId(testCitizenAccountId);
    expect((await core.sdk.parseQr(text)).accountId, testCitizenAccountId);
  });
}
