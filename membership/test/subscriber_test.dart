import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;
import 'package:citizen_user/user.dart' show UserMembershipHost;
import 'package:citizen_membership/membership.dart';
// 验证创作者通知刷新及订阅按钮交互。 / Verify the interaction between the creator's notification refresh and the subscription button.

import 'dart:async';
import 'package:citizen_chain/service.dart';
import '../../chain/test/fixtures.dart' as f;
import '../../storage/test/database.dart';
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart' show Notifications;
import 'package:citizen_user/user.dart' show SquareApiClient;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixtures.dart'
    show CreatorTestService, CreatorTestUser, ResourceIdentity, creatorTestApp;
import '../../user/test/profile.dart';
import '../../system/test/language.dart';

void main() {
  MembershipHost.current = const UserMembershipHost();
  group('creator_notification_refresh_test', suite72);
  group('creator_subscribe_button_test', suite98);
  group('登记补偿', _registrations);
}

// 验证通知状态不阻断概览刷新或引入额外链读取。 / Verify that the notification status does not block the overview refresh or introduce additional chain reading.

class _Sessions extends Fake implements SquareSessionProvider {}

void suite72() {
  useIsolatedIsar();
  for (final notificationReady in [false, true]) {
    testWidgets('通知就绪=$notificationReady，会员广播不取消概览刷新也不新增链读', (tester) async {
      final user = CreatorTestUser();
      final notificationUser = CreatorTestUser()
        ..cidNumber = notificationReady ? f.cidA : '';
      final api = SquareApiClient(baseUrl: 'https://review.test/api');
      Notifications.instance.invalidate();
      Notifications.instance.configure(
        api: api,
        sessions: _Sessions(),
        user: notificationUser,
      );
      await tester.runAsync(() => Notifications.instance.restore());
      final reader = f.Reader();
      final source = ChainDataService(
        reader: reader,
        getFinalizedHead: () async => f.block(103),
        getGenesisHash: () async => f.hash(0),
        getAccount: () async => user.ownerAccountId,
      );
      final result = Completer<CreatorPageData>();
      final service = CreatorTestService()..refresh = () => result.future;
      addTearDown(() async {
        Notifications.instance.invalidate();
        api.close();
        await source.close();
      });
      await source.start();
      await tester.pumpWidget(
        creatorTestApp(source: source, user: user, service: service),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(service.loadCalls, 1);
      final before = reader.calls.length;
      MembershipRevision.instance.notifyChanged(f.cidA);
      MembershipRevision.instance.notifyChanged(f.cidB);
      await tester.pump();
      result.complete(
        CreatorPageData(
          overview: CreatorOverview(
            subscriberCount: 42,
            monthlyIncomeFen: BigInt.from(1234),
            blockNumber: 103,
            blockHash: f.hash(103),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('42'), findsOneWidget);
      expect(reader.calls.length, before);
      expect(find.text('已开通'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

// 验证创作者有效档位控制订阅入口及二级操作。 / Verify the effective gear control of the creator's subscription entrance and secondary operation.

/// 模拟创作者最终块档位，验证订阅入口与已订阅操作。
class _FakeSubscribeService implements CreatorSubscribeService {
  _FakeSubscribeService({required this.view, this.throwView = false});

  final CreatorView view;
  final bool throwView;

  @override
  Future<CreatorView> fetchView(
    SquareSession session,
    String creatorCid,
  ) async {
    if (throwView) throw const CreatorApiException('service unavailable');
    return view;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _plan = CreatorPlan.fromJson({
  'tiers': [
    {
      'tier_id': 't1',
      'tier_name': '支持者',
      'month_fen': 299,
      'quarter_fen': null,
      'year_fen': null,
    },
  ],
});

CreatorSubscriptionState _activeCreatorSubscription() =>
    const CreatorSubscriptionState(
      tierId: 't1',
      billingPeriod: 'monthly',
      subState: 'active',
      paidUntil: 9999999999999,
    );

void suite98() {
  Future<void> pump(
    WidgetTester tester, {
    required bool creatorActive,
    bool hasTiers = true,
    CreatorSubscriptionState? subscriberState,
    bool throwCreator = false,
  }) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: CreatorSubscribeButton(
            creatorCid: 'CN001-CTZN-000000001-2026',
            service: _FakeSubscribeService(
              view: CreatorView(
                plan: creatorActive && hasTiers ? _plan : null,
                subscription: subscriberState,
              ),
              throwView: throwCreator,
            ),
            sessionProvider: FakeSessionProvider(fakeSession()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('有档 且 创作者平台会员 active → 显示订阅按钮', (tester) async {
    await pump(tester, creatorActive: true);
    expect(find.text('订阅'), findsOneWidget);
  });

  testWidgets('已订阅时页头仍只显示单一入口，二级操作收入底部面板', (tester) async {
    await pump(
      tester,
      creatorActive: true,
      subscriberState: _activeCreatorSubscription(),
    );

    expect(find.text('订阅'), findsOneWidget);
    expect(find.text('更换会员档'), findsNothing);
    expect(find.text('取消订阅'), findsNothing);

    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();

    expect(find.text('更换会员档'), findsOneWidget);
    expect(find.text('取消订阅'), findsOneWidget);
  });

  testWidgets('链上没有创作者有效档位时隐藏', (tester) async {
    await pump(tester, creatorActive: false);
    expect(find.text('订阅'), findsNothing);
  });

  testWidgets('创作者最终块读取失败时隐藏订阅入口', (tester) async {
    await pump(tester, creatorActive: true, throwCreator: true);
    expect(find.text('订阅'), findsNothing);
  });

  testWidgets('无档 → 隐藏（既有行为不回归）', (tester) async {
    await pump(tester, creatorActive: true, hasTiers: false);
    expect(find.text('订阅'), findsNothing);
  });
}

class _RegistrationApi extends Fake implements CreatorApi {
  final requests = <(String, int)>[];

  @override
  Future<void> registerSubscription({
    required SquareSession session,
    required String creatorCid,
    required int finalBlock,
  }) async {
    requests.add((creatorCid, finalBlock));
    if (requests.length == 1) {
      throw const CreatorApiException('暂时无法登记', statusCode: 503);
    }
  }
}

void _registrations() {
  useIsolatedIsar();
  test('已上链登记失败保留最高最终高度，后续会话成功后清除待办', () async {
    final session = SquareSession(
      sessionToken: 'subscriber-test',
      userIdentity: ServiceUserIdentity(
        cidNumber: f.cidA,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: f.account(1),
      deviceId: 'subscriber-device',
      expiresAt: 9999999999999,
    );
    final api = _RegistrationApi();
    final source = ChainDataService(
      reader: f.Reader(),
      getFinalizedHead: () async => f.block(103),
      getGenesisHash: () async => f.hash(0),
      getAccount: () async => session.accountId,
    );
    addTearDown(source.close);
    await source.start();
    final service = CreatorSubscribeService(
      chainData: source,
      identityResolver: ResourceIdentity(),
      sessionProvider: _Sessions(),
      api: api,
    );

    await MembershipStorage.pendCreator(session.cidNumber, f.cidB, 103);
    await MembershipStorage.pendCreator(session.cidNumber, f.cidB, 102);
    expect(await MembershipStorage.pendingCreators(session.cidNumber), {
      f.cidB: 103,
    });

    await service.fetchView(session, f.cidB);
    expect(api.requests, [(f.cidB, 103)]);
    expect(await MembershipStorage.pendingCreators(session.cidNumber), {
      f.cidB: 103,
    });

    await service.fetchView(session, f.cidB);
    expect(api.requests, [(f.cidB, 103), (f.cidB, 103)]);
    expect(await MembershipStorage.pendingCreators(session.cidNumber), isEmpty);
    await service.fetchView(session, f.cidB);
    expect(api.requests, hasLength(2));
  });
}
