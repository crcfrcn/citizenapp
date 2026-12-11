// 验证真实 SDK 会话共享、资源生命周期及错误传递。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_system/sdk.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import './sdk.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('transport', _registerTransport);
  _registerCitizenAppSubscription();
  _registerWalletInspectionDiagnostics();
  group('chain status backoff', _registerChainStatusBackoff);
}

void _registerCitizenAppSubscription() {
  test('平台公民付将正式报价和备用签名钱包交给 SDK', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const methods = MethodChannel('citizenapp/sdk');
    const events = MethodChannel('citizenapp/sdk/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final genesis = '0x${'1' * 64}';
    final signer = '0x${'2' * 64}';
    final requests = <Map<String, dynamic>>[];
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
            'storageScope': 'test-${genesis.substring(2)}/legacy',
            'lifecycle': 'running',
          };
        case 'close':
          return null;
        case 'prepareCitizenAppSubscription':
          final bytes = (call.arguments as Map)['request'] as Uint8List;
          requests.add(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
          return {
            'preparationId': 'opaque-prepared',
            'sourceAccountId': Uint8List.fromList(List.filled(32, 0x22)),
            'callDataHash': Uint8List(32),
            'bestBlock': {'number': '10', 'hash': genesis, 'finality': 'best'},
            'runtimeSpecNumber': 1,
            'transactionFormatNumber': 1,
            'nonce': '0',
          };
        default:
          throw UnsupportedError(call.method);
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    final sdk = await CitizenSdk.open(
      modules: CitizenSdkModules.chain,
      network: CitizenNetwork.fromConfiguration(
        'CN',
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'id': 'test',
              'properties': {'genesisHash': genesis},
            }),
          ),
        ),
      ),
    );
    addTearDown(sdk.close);

    for (final (action, amount) in [
      ('start', 1100),
      ('change', 300),
      ('cancel', 0),
    ]) {
      final quote = <String, Object?>{
        'action': action,
        'amount_fen': amount,
        'renewal_fen': 1100,
        'user': {
          'cid_number': 'CN220-CTZN2-198805200-2026',
          'chain_id': 'test',
          'genesis_hash': genesis,
        },
        'authorization_id': '0x${'3' * 64}',
        'quote_digest': '0x${'4' * 64}',
      };
      final prepared = await sdk.prepareCitizenAppSubscription(
        genesisHash: genesis,
        signer: signer,
        quote: quote,
      );
      expect(prepared.sourceAccountId, List.filled(32, 0x22));
      expect(requests.last, {
        'genesisHash': genesis,
        'action': {
          'op': 'prepareCitizenAppSubscription',
          'signer': signer,
          'quote': quote,
        },
      });
    }
    expect(requests, hasLength(3));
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
