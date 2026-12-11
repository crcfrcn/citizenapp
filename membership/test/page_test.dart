import 'package:citizen_system/session.dart' show SquareSession;
import 'package:citizen_user/user.dart' show IdentityBadge, UserMembershipHost;
import 'package:citizen_system/theme.dart';
import 'package:citizen_membership/membership.dart';
// 验证会员页面展示和操作边界。 / Verify the display and operation boundaries of the member page.

import 'package:citizen_chain/service.dart';
import '../../chain/test/fixtures.dart' as light;
import 'fixtures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../system/test/language.dart';

// 验证资源规则和用量严格解析、许可并发合并及拒绝边界。 / Verify strict parsing of resource rules and usage, coalescing concurrent grant requests, and rejection boundaries.

class _Resources extends Fake implements SubscriptionService {
  int calls = 0;
  @override
  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) async {
    calls++;
    return MembershipApi.decodeResourceAuthorization(
      resourceAuthorizationFixture(allowed: false),
    );
  }
}

void main() {
  MembershipHost.current = const UserMembershipHost();
  for (final entry in {
    'freedom': '自由会员',
    'democracy': '民主会员',
    'spark': '薪火会员',
  }.entries) {
    testWidgets('${entry.value}只用已有本机会员快照展示档名', (tester) async {
      final resources = _Resources();
      final sessions = ResourceSessions();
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
      await source.refresh();
      final reads = reader.calls.length;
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
      expect(resources.calls, 0);
      expect(reader.calls.length, reads);
      expect(find.text('${entry.value} · 链上到期自动续费'), findsOneWidget);
      expect(find.text('会员 · 链上到期自动续费'), findsNothing);
      final benefits = find.descendant(
        of: find.byKey(ValueKey('membership-tier-card-${entry.key}')),
        matching: find.text('查看详细权益'),
      );
      await tester.ensureVisible(benefits);
      await tester.tap(benefits);
      await tester.pumpAndSettle();

      final header = find.byKey(
        ValueKey('membership-detail-header-${entry.key}'),
      );
      final text = find.descendant(of: header, matching: find.byType(Text));
      expect(text, findsNWidgets(4));
      for (final item in tester.widgetList<Text>(text)) {
        expect(item.style?.color?.withValues(alpha: 1), Colors.white);
      }
      final mark = tester.widget<Image>(
        find.byKey(ValueKey('membership-detail-price-gmb-mark-${entry.key}')),
      );
      expect(mark.color, Colors.white);
      final details = tester.widget<MembershipDetailPage>(
        find.byType(MembershipDetailPage),
      );
      expect(details.subscribeEnabled, isTrue);
      final action = find.text(details.actionLabel);
      await tester.scrollUntilVisible(action, 400);
      expect(tester.widget<Text>(action).style?.color, Colors.white);
      expect(resources.calls, 0);
      expect(reader.calls.length, reads);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('三档固定价及标语圆点首屏显示，开页只读缓存', (tester) async {
    final resources = _Resources(), sessions = ResourceSessions();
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
    await source.refresh();
    final reads = reader.calls.length;
    await tester.pumpWidget(
      TestLanguageApp(
        home: MembershipPage(
          currentUserContext: CreatorTestUser()
            ..ownerAccountId = sessions.session.accountId
            ..cidNumber = sessions.session.cidNumber,
          sessionProvider: ResourceSessions(),
          subscriptionService: resources,
          chainData: source,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(resources.calls, 0);
    expect(reader.calls.length, reads);
    expect(find.text('会员｜订阅'), findsOneWidget);
    expect(find.textContaining('待接入'), findsNothing);
    expect(source.snapshot!.block.number, BigInt.from(103));
    expect(source.snapshot!.memberActive(sessions.session.cidNumber), isTrue);
    expect(find.text('当前会员'), findsOneWidget);
    expect(find.text('自由会员 · 链上到期自动续费'), findsOneWidget);
    expect(find.text('会员 · 链上到期自动续费'), findsNothing);
    for (final (level, color) in [
      ('freedom', AppTheme.primary),
      ('democracy', AppTheme.identityVoting),
      ('spark', AppTheme.identityCandidate),
    ]) {
      final badge = tester.widget<IdentityBadge>(
        find.byKey(ValueKey('membership-tier-badge-$level')),
      );
      expect(badge.style.color, color);
      expect(badge.style.kind, isNull);
      final headerText = tester.widgetList<Text>(
        find.descendant(
          of: find.byKey(ValueKey('membership-colored-header-$level')),
          matching: find.byType(Text),
        ),
      );
      expect(headerText, isNotEmpty);
      for (final text in headerText) {
        expect(text.style?.color?.withValues(alpha: 1), Colors.white);
      }
    }
    for (final (level, amount) in [
      ('freedom', '1,999.00 元'),
      ('democracy', '5,999.00 元'),
      ('spark', '59,999.00 元'),
    ]) {
      final header = find.byKey(ValueKey('membership-colored-header-$level'));
      expect(
        find.descendant(of: header, matching: find.text(amount)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ValueKey('membership-tier-card-$level')),
          matching: find.widgetWithText(FilledButton, amount),
        ),
        findsNothing,
      );
      final slot = tester.widget<SizedBox>(
        find.byKey(ValueKey('membership-motto-dot-$level-0')),
      );
      final dot = tester.widget<Container>(
        find.byKey(ValueKey('membership-motto-dot-shape-$level-0')),
      );
      expect(slot.width, AppLayout.scaledValue(11));
      expect(dot.constraints!.minWidth, AppLayout.scaledValue(3));
      expect(dot.constraints!.minHeight, AppLayout.scaledValue(3));
    }
    expect(find.text('取消订阅'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
