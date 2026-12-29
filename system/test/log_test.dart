// 验证日志输出、过滤和保留规则。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart' show CitizenTransactionReceiptPending;
import 'package:flutter_test/flutter_test.dart';

// 验证资料和提案日志只包含闭集结果、版本及固定失败阶段。 / Verification materials and proposal logs only contain closed set results, versions and fixed failure stages.

void main() {
  test('回执网络中断显示已提交待核验并保留原执行 ID', () {
    const pending = CitizenTransactionReceiptPending('original-execution');
    expect(pending.executionId, 'original-execution');
    expect(pending.toString(), contains('交易已提交'));
    expect(pending.toString(), contains('待核验'));
    expect(pending.toString(), isNot(contains('交易失败')));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('仅诊断包导出经过筛选的聊天阶段和首错', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? report;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'exportChatTiming');
      report = utf8.decode(call.arguments as Uint8List);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final now = DateTime.now().millisecondsSinceEpoch;
    AppLog.recordChatTiming(now, stage: 'receive_failed', reference: '0123456789ab', code: 'realtime_command_timeout');
    AppLog.recordChatTiming(now + 1, stage: 'stored', reference: '0123456789ab', elapsedMicros: 100);
    AppLog.recordChatTiming(now, stage: 'discarded', reference: 'synthetic-raw-id');
    AppLog.recordChatTiming(now, stage: 'auth_response_parse', authentication: (
      route: '/private/raw-path', operation: 'unknown', status: 401,
      code: 'synthetic-body', parse: true,
    ));
    AppLog.d('synthetic-general-log');

    expect(await AppLog.exportChatTiming(), AppLog.diagnostics);
    if (!AppLog.diagnostics) {
      expect(report, isNull);
      return;
    }
    expect(report, matches(r'stage=receive_failed ref=0123456789ab code=realtime_command_timeout\nms=\d+ stage=stored ref=0123456789ab elapsed_us=100'));
    expect(report, isNot(contains(RegExp(r'synthetic|/private/|stage=discarded'))));
  });

  test('交易首错持久化并保留脱敏引用，日志失败不替换业务错误', () async {
    final directory = await Directory.systemTemp.createTemp('transaction-log-test-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel, (_) async => directory.path);
    try {
      await AppLog.transactionFailure(executionId: 'synthetic-execution-id',
        stage: 'validation', code: 'sender_balance_zero', preparedBlock: 1684,
        specVersion: 15, transactionVersion: 14, nonce: '0', elapsedMs: 10);
      final file = File('${directory.path}/citizen_transaction_failures.jsonl');
      final rows = await file.readAsLines();
      final entry = jsonDecode(rows.single) as Map;
      expect(entry['code'], 'sender_balance_zero');
      expect(entry['prepared_block'], 1684);
      expect(entry['execution_ref'], matches(RegExp(r'^[a-f0-9]{12}$')));
      expect(rows.single, isNot(contains('synthetic-execution-id')));
      await AppLog.transactionFailure(executionId: 'synthetic-execution-id',
        stage: 'session_consume', code: 'private arbitrary text');
      final updated = (await file.readAsLines()).map((line) => jsonDecode(line) as Map).toList();
      expect(updated.first['code'], 'sender_balance_zero');
      expect(updated.last['code'], 'invalid_other');
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    }
  });

  test('钱包找回 401 保留服务端闭集错误码', () {
    final lines = <String>[];
    runZoned(
      () => AppLog.failure(
        stage: 'registration',
        statusCode: 401,
        code: 'invalid_wallet_lookup',
      ),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, [
      '[CitizenFailure] stage=registration http=401 code=invalid_wallet_lookup',
    ]);
  });

  test('钱包找回 404 保留用户和路由错误码', () {
    final lines = <String>[];
    runZoned(() {
      for (final code in ['user_not_found', 'route_not_found']) {
        AppLog.failure(stage: 'wallet_lookup', statusCode: 404, code: code);
      }
    }, zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => lines.add(line),
    ));
    expect(lines, [
      '[CitizenFailure] stage=wallet_lookup http=404 code=user_not_found',
      '[CitizenFailure] stage=wallet_lookup http=404 code=route_not_found',
    ]);
  });

  test('设备登记挑战保留超限和过期错误码', () {
    const codes = ['invalid_device_challenge', 'stale_device_binding'];
    final lines = <String>[];
    runZoned(
      () {
        for (final code in codes) {
          AppLog.failure(stage: 'registration', code: code);
        }
      },
      zoneSpecification: ZoneSpecification(print: (_, _, _, line) => lines.add(line)),
    );
    expect(lines, [
      for (final code in codes) '[CitizenFailure] stage=registration http=none code=$code',
    ]);
  });

  test('身份找回只记录允许的 SDK 方法名', () {
    const methods = [
      'encodeSigningPayload',
      'getWalletState',
      'beginSigning',
      'consumeExternalSignature',
      'cancelSigning',
    ];
    final lines = <String>[];
    runZoned(
      () {
        for (final method in [...methods, 'SYNTHETIC_PRIVATE_METHOD']) {
          AppLog.failure(
            stage: 'registration',
            code: 'sdk_integrity',
            operation: method,
          );
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, [
      for (final method in [...methods, 'other'])
        '[CitizenFailure] stage=registration http=none code=sdk_integrity op=$method',
    ]);
  });

  test('启动阶段诊断只输出闭集类别，方法名和异常正文不能泄露', () {
    final lines = <String>[];
    runZoned(
      () {
        final error = StateError('SYNTHETIC_PRIVATE_CONTENT');
        expect(
          AppLog.walletFailure(error, method: 'startup_sdk'),
          '[CitizenWallet] method=startup_sdk code=other stage=other reason=other',
        );
        expect(
          AppLog.walletFailure(error, method: 'SYNTHETIC_PRIVATE_METHOD'),
          '[CitizenWallet] method=other code=other stage=other reason=other',
        );
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, hasLength(2));
    expect(lines.join(), isNot(contains('SYNTHETIC_PRIVATE')));
  });

  test('提案详情固定失败阶段在正式日志可用，不泄露异常正文或身份', () async {
    final lines = <String>[];
    runZoned(
      () {
        for (final stage in [
          'proposal_ready',
          'proposal_snapshot',
          'proposal_threshold',
          'proposal_status',
          'proposal_tally',
          'proposal_roles',
          'institution_roles',
        ]) {
          AppLog.proposalFailure(
            stage: stage,
            error: StateError('synthetic-body-must-not-appear'),
          );
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, hasLength(7));
    expect(lines.every((line) => line.contains('code=state')), isTrue);
    expect(lines.join(), isNot(contains('synthetic-body')));
    expect(lines.join(), isNot(contains('stage=other')));
  });
  test('profile receive reports a closed result and numeric versions only', () {
    final lines = <String>[];
    runZoned(
      () {
        AppLog.profileLoadResult(
          state: 'remoteMissing',
          localVersion: 200,
          remoteVersion: 0,
        );
        AppLog.profileLoadResult(
          state: 'private-body-secret',
          localVersion: -1,
          remoteVersion: -1,
        );
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(
      lines.first,
      '[CitizenProfileRead] state=remoteMissing local_version=200 remote_version=0',
    );
    expect(
      lines.last,
      '[CitizenProfileRead] state=other local_version=none remote_version=none',
    );
    expect(lines.join(), isNot(contains('private')));
  });

  test(
    'profile failure records the actual known error and version comparison',
    () {
      final lines = <String>[];
      runZoned(
        () => AppLog.profileLoadFailure(
          stage: 'cache_version',
          error: StateError('旧资料不能覆盖较新的本地版本'),
          stackTrace: StackTrace.fromString(
            '#0 CitizenProfileCache._commit (package:citizen_user/user.dart:276:11)',
          ),
          localVersion: 1793472841955,
          remoteVersion: 0,
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      expect(
        lines.first,
        contains('type=StateError reason=profile_version_regression'),
      );
      expect(
        lines.first,
        contains('local_version=1793472841955 remote_version=0'),
      );
      expect(
        lines.last,
        contains('package:citizen_user/user.dart:276:11'),
      );
    },
  );

  test('unknown error text and custom stack data never enter profile logs', () {
    final lines = <String>[];
    runZoned(
      () => AppLog.profileLoadFailure(
        stage: 'secret-stage',
        error: StateError('secret-token and private profile body'),
        stackTrace: StackTrace.fromString(
          'https://example.test/?token=secret-token',
        ),
        localVersion: -1,
      ),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, hasLength(1));
    expect(lines.single, contains('stage=other type=StateError reason=other'));
    expect(lines.single, contains('local_version=none remote_version=none'));
    expect(lines.join(), isNot(contains('secret')));
    expect(lines.join(), isNot(contains('private')));
  });
}
