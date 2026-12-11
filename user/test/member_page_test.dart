import 'package:citizen_user/user.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../system/test/language.dart';
import 'member_fixtures.dart';

void main() {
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
