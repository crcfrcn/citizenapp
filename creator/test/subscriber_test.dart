import 'package:citizen_creator/creator.dart';
import 'package:citizen_system/session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const viewer = ServiceUserIdentity(
  cidNumber: 'CN123',
  chainId: 'registry-a',
  genesisHash:
      '0x0101010101010101010101010101010101010101010101010101010101010101',
);
const target = ServiceUserIdentity(
  cidNumber: 'CN123',
  chainId: 'registry-b',
  genesisHash:
      '0x0202020202020202020202020202020202020202020202020202020202020202',
);

class Host implements CreatorHost {
  final requests = <(String, Uri, Map<String, Object?>?)>[];
  final value = SquareSession(
    sessionToken: 'fixture',
    userIdentity: viewer,
    accountId: 'fixture-account',
    deviceId: 'fixture-device',
    expiresAt: 9999999999999,
  );

  @override
  ValueListenable<int>? revision(BuildContext context) => null;
  @override
  Future<SquareSession?> session(BuildContext context) async => value;
  @override
  Future<Map<String, dynamic>> request(
    SquareSession session,
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    expect(session.userIdentity, viewer);
    final uri = Uri.parse(path);
    requests.add((method, uri, body));
    return switch (uri.path) {
      '/creator/plans' => {
        'is_ok': true,
        'plan': {
          'version': 7,
          'tiers': [
            {
              'tier_id': 'one',
              'name': '档位',
              'prices': [
                {'period': 'monthly', 'price_fen': 25},
              ],
            },
          ],
        },
      },
      '/creator/subscribers' => {'is_ok': true, 'active_count': 2},
      '/creator/subscription' => {
        'is_ok': true,
        'active': false,
        'needs_consent': false,
        'subscription': null,
      },
      '/creator/subscription/intents' => {
        'is_ok': true,
        'intent': {'state': 'pending'},
      },
      '/creator/subscription/intents/cancel' => {
        'is_ok': true,
        'intent': {'state': 'cancelled'},
      },
      _ => throw StateError(path),
    };
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('创作者订阅使用完整目标身份，待办理不授予权益', () async {
    final host = Host();
    final service = CreatorService(host: host);
    final ready = await service.view(host.value, target);
    await service.begin(
      host.value,
      target,
      ready.plan,
      ready.plan.tiers.single,
      BillingPeriod.monthly,
    );
    final view = await service.view(host.value, target);
    expect(view.active, isFalse);
    expect(view.pending?['plan_version'], 7);
    for (final request in host.requests) {
      expect(request.$2.queryParameters, target.toJson());
    }
    await service.cancel(host.value, target);
    expect((await service.view(host.value, target)).pending, isNull);
  });

  testWidgets('创作者管理页直接显示服务端档位与订阅人数', (tester) async {
    final host = Host();
    CreatorHost.current = host;
    addTearDown(() => CreatorHost.current = null);
    await tester.pumpWidget(
      MaterialApp(
        home: CreatorPage(service: CreatorService(host: host)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('有效订阅者'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('档位'), findsOneWidget);
    expect(
      host.requests.map((request) => request.$2.path),
      unorderedEquals(['/creator/plans', '/creator/subscribers']),
    );
  });
}
