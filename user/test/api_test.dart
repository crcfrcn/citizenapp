import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_square/api.dart' show SquareContentClient;
// 验证共用服务路由、响应解析及失败边界。 / Verify shared service routing, response parsing and failure boundaries.

import 'dart:async';
import 'dart:convert';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareApiStage, SquareSession;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:citizen_square/models.dart';
import '../../chat/test/authentication.dart';

// 验证真实API路径、业务字段、请求证明及拉黑和限流边界。 / Verify the real API path, business field, request proof, and black and flow-limiting boundaries.

void main() {
  test('HTTP计时标签及数字严格闭集，出口故障不影响调用', () async {
    const canary = 'synthetic-private-http-detail';
    final lines = <String>[];
    await runZoned(
      () async {
        AppLog.http(
          stage: canary,
          phase: canary,
          statusCode: 600,
          headersMicros: 4,
          elapsedMicros: -1,
        );
        AppLog.http(
          stage: 'session',
          phase: 'complete',
          statusCode: 200,
          headersMicros: 2,
          elapsedMicros: 3,
        );
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, [
      '[CitizenHttp] stage=other http=none headers_us=none total_us=none phase=other',
      '[CitizenHttp] stage=session http=200 headers_us=2 total_us=3 phase=complete',
    ]);
    expect(lines.join(), isNot(contains(canary)));
    await runZoned(
      () async {
        AppLog.http(stage: 'session', phase: 'error', elapsedMicros: 1);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, _) => throw StateError(canary),
      ),
    );
  });
  _proposalFailureDiagnosticsTests();
  _proposalReadDiagnosticsTests();
  _readCoalescingTests();
  for (final status in [401, 403, 429, 503]) {
    for (final data in <Map<String, Object?>>[
      {'error_code': 'device_not_registered'},
      {},
      {'error_code': 1},
      {'error_code': null},
      {
        'error_code': {'code': 'device_not_registered'},
      },
      {'error': 'device_not_registered'},
    ]) {
      test('真实错误字段$status/$data仅接受error_code字符串且不重试', () async {
        var calls = 0;
        final api = SquareContentClient(
          baseUrl: 'https://square.test/api/citizenserve',
          httpClient: MockClient((_) async {
            calls++;
            return http.Response(jsonEncode(data), status);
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
                .having((e) => e.statusCode, 'HTTP状态', status)
                .having((e) => e.stage, '阶段', SquareApiStage.session)
                .having(
                  (e) => e.errorCode,
                  '错误码',
                  data['error_code'] is String ? data['error_code'] : null,
                ),
          ),
        );
        expect(calls, 1);
      });
    }
  }

  test('功能API使用实际/api路径；方法、查询及正文与证明完全相同', () async {
    final signed = <({String method, Uri uri, List<int> body})>[],
        sent = <http.Request>[];
    final session = SquareSession(
      sessionToken: 'ordinary',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) async {
            signed.add((method: method, uri: uri, body: List.of(body)));
            return fakeMlsRequestHeaders(
              method: method,
              uri: uri,
              body: body,
              sessionToken: sessionToken,
            );
          },
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((r) async {
        sent.add(r);
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'items': [],
            'square_unread': 0,
            'notify_unread': 0,
            'following_unread': 0,
            'interaction_unread': 0,
          }),
          200,
        );
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.fetchFeed(feedKind: SquareFeedKind.recommended),
      throwsA(isA<SquareApiException>()),
    );
    expect(sent, isEmpty, reason: '无公民号会话不得发出受保护的广场请求');
    await api.fetchUserContacts(session: session);
    await api.fetchFeed(feedKind: SquareFeedKind.recommended, session: session);
    await api.fetchAuthorPosts(
      cidNumber: testMlsCidNumber,
      cursor: '7',
      session: session,
    );
    await api.fetchFollows(
      cidNumber: testMlsCidNumber,
      type: 'following',
      cursor: '9',
      session: session,
    );
    await api.setNotify(
      session: session,
      peerCid: testMlsCidNumber,
      enabled: true,
    );
    await api.fetchNotificationState(session: session);
    await api.markNotifyRead(session: session, scope: 'square', through: 1);
    expect(sent.map((r) => r.url.path), [
      '/api/citizenserve/user/contacts',
      '/api/citizenserve/8964/feed/recommended',
      '/api/citizenserve/8964/posts',
      '/api/citizenserve/8964/follows',
      '/api/citizenserve/8964/follows/$testMlsCidNumber/notify',
      '/api/citizenserve/notify/unread',
      '/api/citizenserve/notify/read',
    ]);
    for (var i = 0; i < sent.length; i++) {
      expect(signed[i].method, sent[i].method);
      expect(signed[i].uri.toString(), sent[i].url.toString());
      expect(signed[i].body, sent[i].bodyBytes);
      expect(sent[i].headers['authorization'], 'Bearer ordinary');
    }
    expect(sent[2].url.queryParameters['cid_number'], testMlsCidNumber);
    expect(sent[3].url.queryParameters['cursor'], '9');
  });
}

/// 合成异常的function toString() { [native code] }不得被日志读取，防止未来把动态正文混入固定事件。 / The synthetic abnormal function toString() { [native code] } shall not be read by the log to prevent the dynamic text from being mixed into fixed events in the future.
class _UnreadableProposalError {
  @override
  String toString() =>
      throw StateError('synthetic error text must not be read');
}

// 仅用合成输入核对回执闭集，不把任意字符串或秘密写进设备日志。 / Only use synthetic input to check the receipt closed set, and do not write any string or secret into the device log.
void _proposalReadDiagnosticsTests() {
  for (final state in ['waiting', 'started', 'empty', 'nonempty']) {
    test('提案读取回执$state仅输出固定状态', () {
      final lines = <String>[];
      runZoned(
        () => AppLog.proposalRead(state: state),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      expect(lines, ['[CitizenRead] stage=proposal_first state=$state']);
    });
  }
  test('提案回执未知或恶意状态只输出other，出口失败不覆盖业务结果', () {
    final lines = <String>[];
    runZoned(
      () {
        AppLog.proposalRead(state: 'synthetic private identity');
        AppLog.proposalRead(state: 'empty\nstate=nonempty');
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(
      lines,
      List.filled(2, '[CitizenRead] stage=proposal_first state=other'),
    );
    final value = runZoned(
      () {
        AppLog.proposalRead(state: 'empty');
        return true;
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, _) => throw StateError('synthetic sink failure'),
      ),
    );
    expect(value, isTrue);
  });
}

void _proposalFailureDiagnosticsTests() {
  for (final code in CitizenSdkErrorCode.values) {
    test('提案SDK公开错误类别${code.name}仅输出固定枚举', () {
      final lines = <String>[];
      runZoned(
        () {
          AppLog.proposalFailure(
            stage: 'proposal_year',
            error: CitizenSdkException(
              code: code,
              message: 'synthetic private message',
              method: 'synthetic private method',
              sessionId: 'synthetic private session',
            ),
          );
        },
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      expect(lines, [
        '[CitizenFailure] stage=proposal_year http=none code=sdk_${code.name}',
      ]);
      expect(lines.join(), isNot(contains('synthetic private')));
    });
  }
  for (final stage in [
    'institutions',
    'feed',
    'year',
    'index',
    'details',
    'context',
    'votes',
    'display',
    'summary',
  ]) {
    test('提案固定阶段$stage沿同一安全出口', () {
      final lines = <String>[];
      runZoned(
        () => AppLog.proposalFailure(
          stage: 'proposal_$stage',
          error: StateError('synthetic private detail'),
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      expect(lines, [
        '[CitizenFailure] stage=proposal_$stage http=none code=state',
      ]);
    });
  }
  for (final fixture in <(Object, String)>[
    (const FormatException('synthetic private detail'), 'format'),
    (TypeError(), 'type'),
    (StateError('synthetic private detail'), 'state'),
    (_UnreadableProposalError(), 'other'),
  ]) {
    test('提案非SDK异常仅分类${fixture.$2}且不读取原文', () {
      final lines = <String>[];
      runZoned(
        () => AppLog.proposalFailure(
          stage: 'proposal_summary',
          error: fixture.$1,
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => lines.add(line),
        ),
      );
      expect(lines, [
        '[CitizenFailure] stage=proposal_summary http=none code=${fixture.$2}',
      ]);
    });
  }
  test('提案恶意阶段及伪造SDK错误名称均归other，出口故障不外抛', () {
    final lines = <String>[];
    runZoned(
      () {
        AppLog.proposalFailure(
          stage: 'proposal_index\nsynthetic private detail',
          error: _UnreadableProposalError(),
        );
        AppLog.failure(
          stage: 'proposal_index',
          code: 'sdk_network\nsynthetic private detail',
        );
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines, [
      '[CitizenFailure] stage=other http=none code=other',
      '[CitizenFailure] stage=proposal_index http=none code=other',
    ]);
    runZoned(
      () => AppLog.proposalFailure(
        stage: 'proposal_index',
        error: _UnreadableProposalError(),
      ),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, _) => throw StateError('synthetic sink failure'),
      ),
    );
  });
}

// 同一实际请求只签一次，完成/失败后不保存可重复消费的证明或响应。 / The same actual request is only signed once, and the certificate or response that can be consumed again will not be saved after completion/failure.
void _readCoalescingTests() {
  SquareSession session({
    String token = 'coalesced',
    Future<void> Function()? current,
    Future<Map<String, String>> Function()? sign,
  }) => SquareSession(
    sessionToken: token,
    userIdentity: ServiceUserIdentity(
      cidNumber: testMlsCidNumber,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),
    accountId: testMlsAccountId,

    deviceId: testMlsDeviceId,
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    requireCurrent: current,
    authenticateRequest:
        ({
          required method,
          required uri,
          required body,
          required sessionToken,
        }) =>
            sign?.call() ??
            fakeMlsRequestHeaders(
              method: method,
              uri: uri,
              body: body,
              sessionToken: sessionToken,
            ),
  );
  http.Response result([int status = 200]) => http.Response(
    jsonEncode(
      status == 200
          ? {'is_ok': true, 'items': []}
          : {'is_ok': false, 'error_code': 'synthetic_denial'},
    ),
    status,
  );
  test('跨客户端同会话十个并发GET只签发一次，完成后的读取重新签名', () async {
    var requests = 0, signed = 0;
    final entered = Completer<void>(), release = Completer<void>();
    final owner = session(
      sign: () async => {'x-mls-proof': 'read-${++signed}'},
    );
    http.Client client() => MockClient((_) async {
      requests++;
      if (!entered.isCompleted) {
        entered.complete();
      }
      await release.future;
      return result();
    });
    final a = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: client(),
    );
    final b = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: client(),
    );
    addTearDown(a.close);
    addTearDown(b.close);
    final reads = List.generate(
      10,
      (index) => (index.isEven ? a : b).fetchFeed(
        feedKind: SquareFeedKind.recommended,
        session: owner,
      ),
    );
    await entered.future;
    expect(requests, 1);
    expect(signed, 1);
    release.complete();
    expect(
      (await Future.wait(reads)).every((value) => value.posts.isEmpty),
      isTrue,
    );
    await b.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner);
    expect(requests, 2);
    expect(signed, 2);
  });
  test('不同会话和完整URL不能共用在途GET', () async {
    var requests = 0;
    final entered = Completer<void>(), release = Completer<void>();
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        if (++requests == 3) {
          entered.complete();
        }
        await release.future;
        return result();
      }),
    );
    addTearDown(api.close);
    final a = session(), b = session(token: 'other');
    final reads = [
      api.fetchFeed(feedKind: SquareFeedKind.recommended, session: a),
      api.fetchFeed(feedKind: SquareFeedKind.recommended, session: b),
      api.fetchFeed(feedKind: SquareFeedKind.following, session: a),
    ];
    await entered.future;
    expect(requests, 3);
    release.complete();
    await Future.wait(reads);
  });
  for (final status in [401, 403, 429, 503]) {
    test('合并GET的$status原样拒绝且不重试，下一次读取可重新签名', () async {
      var requests = 0, signed = 0;
      final entered = Completer<void>(), release = Completer<void>();
      final owner = session(
        sign: () async => {'x-mls-proof': 'error-${++signed}'},
      );
      final api = SquareContentClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((_) async {
          requests++;
          if (!entered.isCompleted) {
            entered.complete();
          }
          await release.future;
          return result(requests == 1 ? status : 200);
        }),
      );
      addTearDown(api.close);
      final first = api.fetchFeed(
        feedKind: SquareFeedKind.recommended,
        session: owner,
      );
      final second = api.fetchFeed(
        feedKind: SquareFeedKind.recommended,
        session: owner,
      );
      final failure = isA<SquareApiException>().having(
        (e) => e.statusCode,
        'status',
        status,
      );
      final checked = [
        expectLater(first, throwsA(failure)),
        expectLater(second, throwsA(failure)),
      ];
      await entered.future;
      expect(requests, 1);
      release.complete();
      await Future.wait(checked);
      expect(requests, 1);
      expect(signed, 1);
      await api.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner);
      expect(requests, 2);
      expect(signed, 2);
    });
  }
  test('共享GET等待期间身份失效，两名等待者都拒绝迟到结果', () async {
    var current = true, requests = 0;
    final entered = Completer<void>(), release = Completer<void>();
    final owner = session(
      current: () async {
        if (!current) {
          throw StateError('synthetic identity changed');
        }
      },
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        requests++;
        entered.complete();
        await release.future;
        return result();
      }),
    );
    addTearDown(api.close);
    final checked = [
      for (var i = 0; i < 2; i++)
        expectLater(
          api.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner),
          throwsStateError,
        ),
    ];
    await entered.future;
    current = false;
    release.complete();
    await Future.wait(checked);
    expect(requests, 1);
  });
  test('签名失败清除在途GET，显式重试不复用失败证明', () async {
    var signed = 0, requests = 0;
    final owner = session(
      sign: () async {
        if (++signed == 1) {
          throw StateError('synthetic signer failure');
        }
        return {'x-mls-proof': 'fresh'};
      },
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        requests++;
        return result();
      }),
    );
    addTearDown(api.close);
    await expectLater(
      api.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner),
      throwsStateError,
    );
    expect(requests, 0);
    await api.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner);
    expect(requests, 1);
    expect(signed, 2);
  });
  test('关闭的客户端不能借另一客户端在途GET交付数据', () async {
    final entered = Completer<void>(), release = Completer<void>();
    var requests = 0;
    final owner = session();
    final a = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((_) async {
        requests++;
        entered.complete();
        await release.future;
        return result();
      }),
    );
    final b = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient(
        (_) async => throw StateError('closed client must not send'),
      ),
    );
    addTearDown(a.close);
    b.close();
    final read = a.fetchFeed(
      feedKind: SquareFeedKind.recommended,
      session: owner,
    );
    await entered.future;
    await expectLater(
      b.fetchFeed(feedKind: SquareFeedKind.recommended, session: owner),
      throwsA(isA<http.ClientException>()),
    );
    release.complete();
    await read;
    expect(requests, 1);
  });
  test('相同写操作仍分别签名和发送，不进入只读GET合并', () async {
    var requests = 0, signed = 0;
    final owner = session(
      sign: () async => {'x-mls-proof': 'write-${++signed}'},
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((r) async {
        expect(r.method, 'PUT');
        requests++;
        return http.Response('{"is_ok":true}', 200);
      }),
    );
    addTearDown(api.close);
    await Future.wait([
      for (var i = 0; i < 2; i++)
        api.setNotify(session: owner, peerCid: testMlsCidNumber, enabled: true),
    ]);
    expect(requests, 2);
    expect(signed, 2);
  });
}

// 临时故障不得登记；所有证明只为真实接口签一次。 / Temporary faults shall not be registered; all certificates should only be signed once for the real interface.
