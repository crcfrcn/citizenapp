import 'dart:async';
import 'dart:convert';

import 'package:citizen_user/user.dart';
import 'member_fixtures.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession, ServiceUserIdentity;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('资源授权只解析服务端规则和用量', () {
    final value = MembershipApi.decodeResourceAuthorization(
      resourceAuthorizationFixture(),
    );
    expect(value.allowed, isTrue);
    expect(value.plan!.memberLevel, 'freedom');
    expect(value.plan!.priceFen, isNull);
    expect(value.plans.length, 3);
    expect(value.usageState, isNotNull);
  });
  test('明确拒绝授权不构造会员展示状态', () {
    final value = MembershipApi.decodeResourceAuthorization(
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
        () => MembershipApi.decodeResourceAuthorization({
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
        () => MembershipApi.decodeResourceAuthorization({
          ...resourceAuthorizationFixture(),
          'authorization': authorization,
        }),
        throwsA(isA<SquareApiException>()),
      );
    }
  });
  test('授权 GET 保持原会话证明且无展示字段', () async {
    final sessions = ResourceSessions();
    final requests = <http.Request>[];
    final api = SquareApiClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(resourceAuthorizationFixture()), 200);
      }),
    );
    addTearDown(api.close);
    final result = await api.fetchResourceAuthorization(sessions.session);
    expect(result.allowed, isTrue);
    expect(requests.single.url.path, '/api/citizenserve/membergate/status');
    expect(requests.single.headers['authorization'], 'Bearer resource-token');
    expect(requests.single.headers['x-mls-proof'], isNotEmpty);
  });

  test('头像只接收原批次的完整登记键和有限状态', () async {
    final session = ResourceSessions().session;
    final one = session.userIdentity;
    final other = ServiceUserIdentity(
      cidNumber: one.cidNumber,
      chainId: 'another-chain',
      genesisHash: '0x${'aa' * 32}',
    );
    var mismatched = false;
    final client = SquareApiClient(
      baseUrl: 'https://scope.test/api/citizenserve',
      httpClient: MockClient((r) async {
        expect(r.method, 'POST');
        expect(r.url.path, '/api/citizenserve/member/avatar-levels');
        expect(r.headers['x-mls-proof'], isNotEmpty);
        expect((jsonDecode(r.body) as Map)['targets'], [
          one.toJson(),
          other.toJson(),
        ]);
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'levels': [
              {
                'target': one.toJson(),
                'status': 'active',
                'level': 'spark',
                'valid_for_ms': 1000,
              },
              {
                'target': (mismatched ? one : other).toJson(),
                'status': 'inactive',
                'level': null,
                'valid_for_ms': 1000,
              },
            ],
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final roles = await client.fetchAvatarMemberLevels(session, {one, other});
    expect(roles[one]?.level, 'spark');
    expect(roles[other]?.status, AvatarMemberStatus.inactive);
    mismatched = true;
    await expectLater(
      client.fetchAvatarMemberLevels(session, {one, other}),
      throwsFormatException,
    );
  });

  test('确认档位覆盖本机快照，超时及未知保留上次结果', () async {
    final viewer = ResourceSessions().session;
    final user = viewer.userIdentity;
    final account = viewer.accountId;
    final target = ServiceUserIdentity(
      cidNumber: 'CN321',
      chainId: user.chainId,
      genesisHash: user.genesisHash,
    );
    var status = 'active';
    var fail = false;
    final targets = <Object?>[];
    final levels = AvatarMemberLevels(
      client: () => SquareApiClient(
        baseUrl: 'https://scope.test/api/citizenserve',
        httpClient: MockClient((request) async {
          targets.add((jsonDecode(request.body) as Map)['targets']);
          if (fail) throw http.ClientException('fixture offline');
          return http.Response(jsonEncode({
            'is_ok': true,
            'levels': [
              {
                'target': target.toJson(),
                'status': status,
                'level': status == 'active' ? 'spark' : null,
                'valid_for_ms': status == 'unknown' ? 0 : 1,
              },
            ],
          }), 200);
        }),
      ),
    );
    addTearDown(levels.dispose);
    await levels.restore(user, account);
    expect(levels.view(user, account, target), isNull);
    expect(targets, isEmpty);
    await levels.refresh(viewer, [target]);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(levels.view(user, account, target)?.level, 'spark');
    expect(targets, [[target.toJson()]]);

    fail = true;
    await levels.refresh(viewer, [target]);
    fail = false;
    status = 'unknown';
    await levels.refresh(viewer, [target]);
    expect(levels.view(user, account, target)?.level, 'spark');
    final reopened = AvatarMemberLevels();
    addTearDown(reopened.dispose);
    await reopened.restore(user, account);
    expect(reopened.view(user, account, target)?.level, 'spark');
    expect(reopened.view(user, 'other-wallet', target), isNull);

    status = 'inactive';
    await levels.refresh(viewer, [target]);
    levels.invalidate(account);
    final restarted = AvatarMemberLevels();
    addTearDown(restarted.dispose);
    await restarted.restore(user, account);
    expect(restarted.view(user, account, target)?.status, AvatarMemberStatus.inactive);
    expect(targets, hasLength(4));
  });

  test('头像查档合并重复目标且账号切换后拒收旧响应', () async {
    final first = ResourceSessions().session;
    final next = SquareSession(
      sessionToken: 'other-token',
      userIdentity: first.userIdentity,
      accountId: first.accountId,
      deviceId: first.deviceId,
      expiresAt: first.expiresAt,
      authenticateRequest: first.authenticateRequest,
    );
    final key = ServiceUserIdentity(
      cidNumber: 'CN321',
      chainId: 'registry',
      genesisHash: '0x${'88' * 32}',
    );
    final pending = Completer<http.Response>();
    final calls = <String>[];
    final levels = AvatarMemberLevels(
      client: () => SquareApiClient(
        baseUrl: 'https://scope.test/api/citizenserve',
        httpClient: MockClient((r) async {
          final bearer = r.headers['authorization']!;
          calls.add(bearer);
          if (bearer.endsWith(first.sessionToken)) return pending.future;
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'levels': [
                {
                  'target': key.toJson(),
                  'status': 'unknown',
                  'level': null,
                  'valid_for_ms': 0,
                },
              ],
            }),
            200,
          );
        }),
      ),
    );
    addTearDown(levels.dispose);
    expect(levels.view(first.userIdentity, first.accountId, key), isNull);
    expect(levels.view(first.userIdentity, first.accountId, key), isNull);
    final query = levels.refresh(first, [key]);
    final duplicate = levels.refresh(first, [key]);
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, 1);
    expect(levels.view(next.userIdentity, next.accountId, key), isNull);
    await levels.refresh(next, [key]);
    pending.complete(
      http.Response(
        jsonEncode({
          'is_ok': true,
          'levels': [
            {
              'target': key.toJson(),
              'status': 'active',
              'level': 'spark',
              'valid_for_ms': 10000,
            },
          ],
        }),
        200,
      ),
    );
    await Future.wait([query, duplicate]);
    expect(levels.view(next.userIdentity, next.accountId, key), isNull);
    expect(calls.length, 2);
  });
}
