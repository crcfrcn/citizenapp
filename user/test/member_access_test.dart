import 'dart:async';
import 'dart:convert';

import 'package:citizen_user/user.dart';
import 'member_fixtures.dart';
import 'package:citizen_system/session.dart' show SquareApiException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('广场仅合并相同读取入口和会话，用量变化后拒绝迟到的授权', () async {
    final session = ResourceSessions().session;
    final first = Completer<SquareResourceAuthorization>();
    var gets = 0;
    final rules = SquareResourceAuthorization(
      allowed: true,
      validUntil: session.expiresAt,
    );
    Future<SquareResourceAuthorization> read(_) {
      gets++;
      return gets == 1 ? first.future : Future.value(rules);
    }

    final one = MembershipAccess.squarePublicationRules(session, read);
    final two = MembershipAccess.squarePublicationRules(session, read);
    final invalidOne = expectLater(one, throwsA(isA<SubscriptionException>()));
    final invalidTwo = expectLater(two, throwsA(isA<SubscriptionException>()));
    await Future<void>.delayed(Duration.zero);
    expect(gets, 1);
    MembershipAccess.invalidateSquarePublicationRules(session);
    first.complete(rules);
    await Future.wait([invalidOne, invalidTwo]);
    expect(
      await MembershipAccess.squarePublicationRules(session, read),
      same(rules),
    );
    expect(
      await MembershipAccess.squarePublicationRules(session, read),
      same(rules),
    );
    expect(gets, 2);
    MembershipAccess.invalidateSquarePublicationRules(session);
  });

  test('同一会话合并并行资源请求并复用有效许可', () async {
    final sessions = ResourceSessions();
    final response = Completer<http.Response>();
    var gets = 0;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) {
        gets++;
        return response.future;
      }),
    );
    final service = SubscriptionService(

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
    MembershipAccess.invalidateCitizenAccount(sessions.session.accountId);
  });
  test('附件预检区分明确拒绝与文件上限缺失或不可用', () async {
    final session = ResourceSessions().session;
    addTearDown(
      () => MembershipAccess.invalidateCitizenAccount(session.accountId),
    );
    for (final (allowed, limit, code) in [
      (false, null, 'attachment_membergate_required'),
      (true, null, 'attachment_file_limit_unavailable'),
      (true, 0, 'attachment_file_limit_unavailable'),
      (true, 48, null),
    ]) {
      MembershipAccess.invalidateCitizenAccount(session.accountId);
      final response = resourceAuthorizationFixture(allowed: allowed);
      if (allowed) {
        final authorization = response['authorization'] as Map<String, dynamic>;
        final selected = authorization['plan'] as Map<String, dynamic>;
        final plan = selected['plan'] as Map<String, dynamic>;
        if (limit == null) {
          plan.remove('file_limit');
        } else {
          plan['file_limit'] = limit;
        }
      }
      var calls = 0;
      final api = SquareApiClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/membergate/status');
          calls++;
          return http.Response(jsonEncode(response), 200);
        }),
      );
      addTearDown(api.close);
      final preparation = MembershipAccess.prepareAttachment(
        session,
        service: SubscriptionService(api: api),
      );
      if (code == null) {
        await preparation;
      } else {
        await expectLater(
          preparation,
          throwsA(
            isA<SquareApiException>().having((e) => e.errorCode, 'code', code),
          ),
        );
      }
      expect(calls, 1);
    }
  });
  test('临时故障退避期间复用失败，五秒后允许重试', () async {
    final sessions = ResourceSessions();
    var now = 2000000, gets = 0;
    MembershipAccess.nowForTesting = () => now;
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        gets++;
        return gets == 1
            ? http.Response('{"is_ok":false,"error_code":"unavailable"}', 503)
            : http.Response(jsonEncode(resourceAuthorizationFixture()), 200);
      }),
    );
    final service = SubscriptionService(

      api: api,
    );
    addTearDown(() {
      api.close();
      MembershipAccess.invalidateCitizenAccount(sessions.session.accountId);
      MembershipAccess.nowForTesting = null;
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
    final sessions = ResourceSessions();
    final response = Completer<http.Response>();
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) => response.future),
    );
    final service = SubscriptionService(

      api: api,
    );
    addTearDown(api.close);
    final pending = service.authorizeResources(sessions.session);
    final rejected = expectLater(
      pending,
      throwsA(isA<SubscriptionException>()),
    );
    await Future<void>.delayed(Duration.zero);
    MembershipAccess.invalidateCitizenAccount(sessions.session.accountId);
    response.complete(
      http.Response(jsonEncode(resourceAuthorizationFixture()), 200),
    );
    await rejected;
    expect(
      MembershipAccess.chatAuthorizedFor(sessions.session.cidNumber),
      isFalse,
    );
  });
}
