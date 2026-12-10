import 'package:citizen_system/session.dart' show SquareSession;
import 'package:citizen_user/user.dart' show IdentityBadge, UserMembershipHost;
import 'package:citizen_system/theme.dart';
import 'package:citizen_membership/membership.dart';
// 验证会员页面展示和操作边界。 / Verify the display and operation boundaries of the member page.

import 'package:citizen_chain/service.dart';
import '../../chain/test/fixtures.dart' as light;
import 'dart:async';
import 'fixtures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../system/test/language.dart';

// 验证资源规则和用量严格解析、许可并发合并及拒绝边界。 / Verify strict parsing of resource rules and usage, coalescing concurrent grant requests, and rejection boundaries.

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
    testWidgets('${entry.value}在套餐等待及失败时直接显示链上档名', (tester) async {
      final resources = _Resources()
        ..pending = Completer<SquareResourceAuthorization>();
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
    expect(resources.calls, 1);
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
    expect(find.text('取消订阅'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
