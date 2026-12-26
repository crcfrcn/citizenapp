import 'dart:convert';

import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart' show SquareSession;
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../system/test/language.dart';
import 'member_fixtures.dart';

class _MemberContext extends Fake
    implements MembershipUserContext, MembershipUser {
  _MemberContext(this.session);
  final SquareSession session;

  @override
  String get accountId => session.accountId;

  @override
  bool get isUnregistered => false;

  @override
  IdentityBinding get binding => IdentityBinding(
    accountId: accountId,
    cidNumber: session.cidNumber,
    chainId: session.userIdentity.chainId,
    genesisHash: session.userIdentity.genesisHash,
  );

  @override
  Future<MembershipUser?> resolve() async => this;
}

class _CountingSessions extends ResourceSessions {
  int calls = 0;
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) {
    calls++;
    return super.resolveSession(refresh: refresh);
  }
}

void main() {
  MembershipHost.current = const UserMembershipHost();

  testWidgets('会员首次进入和无会话重开均离线，刷新只读状态不读报价', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sessions = _CountingSessions();
    final calls = <String>[];
    final client = SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((request) async {
        calls.add(request.url.path);
        final body = switch (request.url.path) {
          '/api/citizenserve/membergate/status' => resourceAuthorizationFixture(level: 'democracy'),
          '/api/citizenserve/member/subscription' => {
            'is_ok': true,
            'subscription': {
              'level': 'democracy',
              'paid_from': 1700000000000,
              'paid_until': 9999999999999,
              'renew': true,
            },
          },
          _ => throw StateError('非预期会员请求'),
        };
        return http.Response(jsonEncode(body), 200);
      }),
    );
    addTearDown(client.close);
    final service = SubscriptionService(api: client);
    Widget page() => TestLanguageApp(
      home: MembershipPage(
        currentUserContext: _MemberContext(sessions.session),
        sessionProvider: sessions,
        subscriptionService: service,
      ),
    );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(sessions.calls, 0);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(calls, unorderedEquals(['/api/citizenserve/membergate/status', '/api/citizenserve/member/subscription']));
    expect(sessions.calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    MembershipAccess.invalidateCitizenAccount(sessions.session.accountId);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final state = await service.readDisplay(
      sessions.session.userIdentity,
      sessions.session.accountId,
    );
    expect(state?.memberLevel, 'democracy');
    expect(state?.active, isTrue);
    expect(calls, hasLength(2));
    expect(sessions.calls, 1);
  });

  testWidgets('三张会员卡连续往返滑动保留组件、文字和操作区', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final sessions = _CountingSessions();
    await tester.pumpWidget(
      TestLanguageApp(
        home: MembershipPage(
          currentUserContext: _MemberContext(sessions.session),
          sessionProvider: sessions,
        ),
      ),
    );
    await tester.pumpAndSettle();
    const labels = {'freedom': '自由会员', 'democracy': '民主会员', 'spark': '薪火会员'};
    final stack = find.byKey(const ValueKey('membership-tier-stack-gesture'));
    final center = tester.getCenter(stack);
    Finder card(String level) =>
        find.byKey(ValueKey('membership-tier-card-$level'));
    final original = {
      for (final level in labels.keys) level: tester.element(card(level)),
    };

    void checkCard(String front) {
      for (final entry in labels.entries) {
        final level = entry.key;
        expect(tester.element(card(level)), same(original[level]));
        expect(
          find.descendant(of: card(level), matching: find.text(entry.value)),
          findsOneWidget,
        );
        final slot = find.byKey(ValueKey('membership-stack-slot-$level'));
        final visual =
            tester.widget<IgnorePointer>(slot).child as GestureDetector;
        expect((visual.child as IgnorePointer).ignoring, level != front);
        final opacity = find.descendant(
          of: slot,
          matching: find.byType(Opacity),
        );
        expect(
          tester.widget<Opacity>(opacity.first).opacity,
          level == front ? 1.0 : lessThan(1.0),
        );
      }
      expect(tester.takeException(), isNull);
    }

    checkCard('freedom');
    for (var round = 0; round < 6; round++) {
      for (final (dx, front) in [
        (-220.0, 'democracy'),
        (-220.0, 'spark'),
        (220.0, 'democracy'),
        (220.0, 'freedom'),
      ]) {
        await tester.dragFrom(center, Offset(dx, 0));
        await tester.pumpAndSettle();
        checkCard(front);
      }
    }
    expect(sessions.calls, 0);
  });

  test('已知平台档位沿用档位色，确认无平台会员时显示青色', () {
    const cid = 'CN220-CTZN2-100000001-2026';
    final inactive = identityBadgeStyle(
      cidNumber: cid,
      cidLevel: null,
      memberLevel: null,
      membergateActive: false,
    )!;
    final active = identityBadgeStyle(
      cidNumber: cid,
      cidLevel: null,
      memberLevel: 'spark',
      membergateActive: true,
    )!;
    final unknown = identityBadgeStyle(
      cidNumber: cid,
      cidLevel: null,
      memberLevel: null,
      membergateActive: false,
      membershipKnown: false,
    )!;
    expect(inactive.color, const Color(0xFF06B6D4));
    expect(active.color, membershipTierColor('spark'));
    expect(unknown.color, AppTheme.textTertiary);
  });

  testWidgets('平台会员详细权益保持白色顶栏和订阅入口', (tester) async {
    final resource = MembershipApi.decodeResourceAuthorization(
      resourceAuthorizationFixture(),
    );
    for (final plan in resource.plans) {
      await tester.pumpWidget(
        TestLanguageApp(
          home: MembershipDetailPage(
            key: ValueKey(plan.memberLevel),
            memberLevel: plan.memberLevel,
            plan: plan,
            priceFen: 4321,
            actionLabel: '订阅',
            subscribeEnabled: true,
            onSubscribe: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final header = find.byKey(
        ValueKey('membership-detail-header-${plan.memberLevel}'),
      );
      expect(header, findsOneWidget);
      final text = find.descendant(of: header, matching: find.byType(Text));
      for (final item in tester.widgetList<Text>(text)) {
        expect(item.style?.color?.withValues(alpha: 1), Colors.white);
      }
    }
  });
}
