// 验证会员页面展示和操作边界。 / Verify the display and operation boundaries of the member page.

import 'package:citizen_chain/service.dart';
import 'package:citizen_testing/chain.dart' as light;
import 'dart:convert';
import 'dart:async';
import 'package:citizen_testing/membership.dart';
import 'package:citizen_testing/chat/authentication.dart';
import 'package:citizen_user/identity/state.dart'
    show FinalizedIdentityResolver;
import 'package:citizen_user/identity/session.dart'
    show SquareSessionProvider, SquareSessionResolution, SquareSessionStatus;
import 'package:citizen_user/membership/page.dart' show MembershipPage;
import '../fixtures.dart' show CreatorTestUser;
import 'package:citizen_user/membership/service.dart'
    show SubscriptionException, SubscriptionService;
import 'package:citizen_user/api.dart'
    show
        SquareApiClient,
        SquareApiException,
        SquareResourceAuthorization,
        SquareSession;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:citizen_testing/language.dart';

// 验证资源规则和用量严格解析、许可并发合并及拒绝边界。 / Verify strict parsing of resource rules and usage, coalescing concurrent grant requests, and rejection boundaries.

class _Sessions extends Fake implements SquareSessionProvider {
  final session = SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'resource-token',
    cidNumber: testMlsCidNumber,
    accountId: testMlsAccountId,
    bindRev: 1,
    expiresAt: 9999999999999,
    authenticateRequest: fakeMlsRequestHeaders,
  );
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async =>
      SquareSessionResolution(SquareSessionStatus.ready, session: session);
}

class _Identity extends Fake implements FinalizedIdentityResolver {}

class _Resources extends Fake implements SubscriptionService {
  int calls = 0;
  Completer<SquareResourceAuthorization>? pending;
  @override
  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) async {
    calls++;
    if (pending != null) return pending!.future;
    return SquareApiClient.decodeResourceAuthorization(
      resourceAuthorizationFixture(allowed: false),
    );
  }
}

void main() {
  test('资源授权只解析服务端规则和用量', () {
    final value = SquareApiClient.decodeResourceAuthorization(
      resourceAuthorizationFixture(),
    );
    expect(value.allowed, isTrue);
    expect(value.plan!.memberLevel, 'freedom');
    expect(value.plan!.priceFen, isNull);
    expect(value.plans.length, 3);
    expect(value.usageState, isNotNull);
  });
  test('明确拒绝授权不构造会员展示状态', () {
    final value = SquareApiClient.decodeResourceAuthorization(
      resourceAuthorizationFixture(allowed: false),
    );
    expect(value.allowed, isFalse);
    expect(value.plan, isNull);
    expect(value.plans.length, 3);
  });
  test('旧会员响应与混合响应均拒绝', () {
    for (final extra in [
      {'membergate': null},
      {'membergate_active': true},
      {'final_hash': '0x00'},
    ]) {
      expect(
        () => SquareApiClient.decodeResourceAuthorization({
          ...resourceAuthorizationFixture(),
          ...extra,
        }),
        throwsA(isA<SquareApiException>()),
      );
    }
  });
  test('不完整许可和不一致档位拒绝', () {
    for (final authorization in [
      {'allowed': true, 'plan': null},
      {'allowed': false, 'plan': resourceAuthorizationFixture()['plans'][0]},
      {'allowed': 'yes', 'plan': null},
    ]) {
      expect(
        () => SquareApiClient.decodeResourceAuthorization({
          ...resourceAuthorizationFixture(),
          'authorization': authorization,
        }),
        throwsA(isA<SquareApiException>()),
      );
    }
  });
  test('授权 GET 保持原会话证明且无展示字段', () async {
    final sessions = _Sessions();
    final requests = <http.Request>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(resourceAuthorizationFixture()), 200);
      }),
    );
    addTearDown(api.close);
    final result = await api.fetchResourceAuthorization(sessions.session);
    expect(result.allowed, isTrue);
    expect(requests.single.url.path, '/api/membergate');
    expect(requests.single.headers['authorization'], 'Bearer resource-token');
    expect(requests.single.headers['x-mls-proof'], isNotEmpty);
  });
  test('同一会话合并并行资源请求并复用有效许可', () async {
    final sessions = _Sessions();
    final response = Completer<http.Response>();
    var gets = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) {
        gets++;
        return response.future;
      }),
    );
    final service = SubscriptionService(
      identityResolver: _Identity(),
      getWalletState: () => throw StateError('资源预检不读钱包'),
      api: api,
    );
    addTearDown(api.close);
    final one = service.authorizeResources(sessions.session);
    final two = service.authorizeResources(sessions.session);
    await Future<void>.delayed(Duration.zero);
    expect(gets, 1);
    response.complete(
      http.Response(jsonEncode(resourceAuthorizationFixture()), 200),
    );
    final values = await Future.wait([one, two]);
    expect(identical(values[0], values[1]), isTrue);
    expect(
      (await service.authorizeResources(sessions.session)).allowed,
      isTrue,
    );
    expect(gets, 1);
    SubscriptionService.invalidateCitizenAccount(sessions.session.accountId);
  });
  test('临时故障退避期间复用失败，五秒后允许重试', () async {
    final sessions = _Sessions();
    var now = 2000000, gets = 0;
    SubscriptionService.nowForTesting = () => now;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        gets++;
        return gets == 1
            ? http.Response('{"is_ok":false,"error_code":"unavailable"}', 503)
            : http.Response(jsonEncode(resourceAuthorizationFixture()), 200);
      }),
    );
    final service = SubscriptionService(
      identityResolver: _Identity(),
      getWalletState: () => throw StateError('资源预检不读钱包'),
      api: api,
    );
    addTearDown(() {
      api.close();
      SubscriptionService.invalidateCitizenAccount(sessions.session.accountId);
      SubscriptionService.nowForTesting = null;
    });
    await expectLater(
      service.authorizeResources(sessions.session),
      throwsA(isA<SquareApiException>()),
    );
    await expectLater(
      service.authorizeResources(sessions.session, forceRefresh: true),
      throwsA(isA<SquareApiException>()),
    );
    expect(gets, 1);
    now += 5000;
    expect(
      (await service.authorizeResources(sessions.session)).allowed,
      isTrue,
    );
    expect(gets, 2);
  });
  test('身份失效后的迟到资源响应不能恢复旧权限', () async {
    final sessions = _Sessions();
    final response = Completer<http.Response>();
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) => response.future),
    );
    final service = SubscriptionService(
      identityResolver: _Identity(),
      getWalletState: () => throw StateError('资源预检不读钱包'),
      api: api,
    );
    addTearDown(api.close);
    final pending = service.authorizeResources(sessions.session);
    final rejected = expectLater(
      pending,
      throwsA(isA<SubscriptionException>()),
    );
    await Future<void>.delayed(Duration.zero);
    SubscriptionService.invalidateCitizenAccount(sessions.session.accountId);
    response.complete(
      http.Response(jsonEncode(resourceAuthorizationFixture()), 200),
    );
    await rejected;
    expect(
      SubscriptionService.chatAuthorizedFor(sessions.session.cidNumber),
      isFalse,
    );
  });
  for (final entry in {
    'freedom': '自由会员',
    'democracy': '民主会员',
    'spark': '薪火会员',
  }.entries) {
    testWidgets('${entry.value}在套餐等待及失败时直接显示链上档名', (tester) async {
      final resources = _Resources()
        ..pending = Completer<SquareResourceAuthorization>();
      final sessions = _Sessions();
      final reader = light.Reader()
        ..behavior = (a, b, c, d) async => light.snapshot(
          b,
          a,
          cidNumber: sessions.session.cidNumber,
          citizens: c,
          creators: d,
          memberLevel: entry.key,
        );
      final source = ChainDataService(
        reader: reader,
        getFinalizedHead: () async => light.block(103),
        getGenesisHash: () async => light.hash(0),
        getAccount: () async => sessions.session.accountId,
      );
      addTearDown(source.close);
      await tester.pumpWidget(
        TestLanguageApp(
          home: MembershipPage(
            currentUserContext: CreatorTestUser()
              ..ownerAccountId = sessions.session.accountId
              ..cidNumber = sessions.session.cidNumber,
            sessionProvider: sessions,
            subscriptionService: resources,
            chainData: source,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(resources.calls, 1);
      expect(find.text('${entry.value} · 链上到期自动续费'), findsOneWidget);
      expect(find.text('会员 · 链上到期自动续费'), findsNothing);
      resources.pending!.completeError(StateError('测试资源暂不可用'));
      await tester.pumpAndSettle();
      expect(find.text('${entry.value} · 链上到期自动续费'), findsOneWidget);
      expect(find.text('会员 · 链上到期自动续费'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('会员页使用轻节点会员，服务端仅交付规则和用量', (tester) async {
    final resources = _Resources(), sessions = _Sessions();
    final reader = light.Reader();
    reader.behavior = (a, b, c, d) async => light.snapshot(
      b,
      a,
      cidNumber: sessions.session.cidNumber,
      citizens: c,
      creators: d,
    );
    final source = ChainDataService(
      reader: reader,
      getFinalizedHead: () async => light.block(103),
      getGenesisHash: () async => light.hash(0),
      getAccount: () async => sessions.session.accountId,
    );
    addTearDown(source.close);
    await tester.pumpWidget(
      TestLanguageApp(
        home: MembershipPage(
          currentUserContext: CreatorTestUser()
            ..ownerAccountId = sessions.session.accountId
            ..cidNumber = sessions.session.cidNumber,
          sessionProvider: _Sessions(),
          subscriptionService: resources,
          chainData: source,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(resources.calls, 1);
    expect(find.text('会员｜订阅'), findsOneWidget);
    expect(find.textContaining('待接入'), findsNothing);
    expect(source.snapshot!.block.number, BigInt.from(103));
    expect(source.snapshot!.memberActive(sessions.session.cidNumber), isTrue);
    expect(find.text('当前会员'), findsOneWidget);
    expect(find.text('自由会员 · 链上到期自动续费'), findsOneWidget);
    expect(find.text('会员 · 链上到期自动续费'), findsNothing);
    expect(find.text('取消订阅'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
