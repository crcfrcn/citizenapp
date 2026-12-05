// 验证身份页、徽章及换绑弹窗。 / Verify the identity page, badge and change the binding pop-up window.

import 'dart:async';
import 'dart:typed_data';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_system/format.dart';
import 'package:flutter/material.dart';
import 'package:citizen_testing/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:citizen_user/identity/registration.dart'
    show FinalizedRegistration, RegisterIdentitySheet, RegistrationCoordinator;
import 'package:citizen_user/identity/transaction.dart'
    show SelfRebindAuthorizationContext;
import 'package:citizen_testing/sdk.dart' show testCitizenNetwork;
import 'package:citizen_user/context.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import 'package:citizen_user/identity/state.dart'
    show
        FinalizedIdentity,
        FinalizedIdentityResolver,
        IdentityBadgeSnapshotStore,
        MyIdService,
        MyIdState,
        MyIdStatus,
        MyIdSync,
        MyIdTier;
import 'registration_test.dart'
    show
        Api,
        MemoryStore,
        VerifiedCoordinator,
        chooseRegistrationBackups,
        registrationContext,
        registrationTestAccounts;
import 'package:citizen_user/identity/page.dart'
    show MyIdPage, RebindAccountSheet, showRebindAccountSheet;
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/identity/badge.dart'
    show IdentityBadgeStyle, identityBadgeLabel, identityBadgeStyle;

void main() {
  group('myid_page_test', suite84);
  group('rebind_account_sheet_test', suite86);
  group('identity_badge_test', suite81);
}

// 验证三档身份卡、当前身份排序及刷新换绑的真实状态交付。 / Verify the real status of the three-speed identity card, the current identity sorting and the real status of the refresh and binding.

const _mainAccount = '0x1111111111111111111111111111111111111111111111111111111111111111';
const _nextAccount = '0x2222222222222222222222222222222222222222222222222222222222222222';
const _mainAddressLabel = '1.主 0x11111111.....111111111111111';
const _slotLabels = ['1.主', '2.副', '3.副'];

const MyIdState _votingState = MyIdState(
  tier: MyIdTier.voting,
  status: MyIdStatus.normal,
  votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
  accounts: [_mainAccount],
  cidNumber: 'CID-2026-0715',
  residenceDistrict: '中枢省 · 固市 · 和平镇',
  passportValidFrom: '2026-07-15',
  passportValidUntil: '2036-07-14',
);

const MyIdState _candidateState = MyIdState(
  tier: MyIdTier.candidate,
  status: MyIdStatus.normal,
  votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
  accounts: [_mainAccount],
  cidNumber: 'CID-2026-0715',
  residenceDistrict: '中枢省 · 固市 · 和平镇',
  passportValidFrom: '2026-07-15',
  passportValidUntil: '2036-07-14',
  familyName: '张',
  givenName: '三',
  citizenSexLabel: '男',
  birthDistrict: '中枢省 · 固市 · 和平镇',
  citizenBirthDate: '1992-05-18',
);

void suite84() {
  testWidgets('身份核实加载和未知失败状态均无横幅弹窗提示', (tester) async {
    for (final status in [MyIdStatus.unknown, MyIdStatus.queryFailed]) {
      final state = MyIdState(
        tier: MyIdTier.visitor,
        status: status,
        errorMessage: 'fixture-internal-identity-error',
      );
      final service = _FakeMyIdService(state);
      final pending = Completer<MyIdState>();
      service.pending = pending.future;
      await tester.pumpWidget(
        TestLanguageApp(home: MyIdPage(myIdService: service)),
      );
      await tester.pump();
      expect(find.textContaining('正在同步'), findsNothing);
      expect(find.textContaining('核实后自动更新'), findsNothing);
      expect(find.text('fixture-internal-identity-error'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      pending.complete(state);
      await tester.pumpAndSettle();
      expect(find.text('fixture-internal-identity-error'), findsNothing);
      expect(find.text('身份验证失败，请重试'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.byType(RefreshIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  Finder card(MyIdTier tier) =>
      find.byKey(ValueKey<String>('passport-card-${tier.name}'));

  double cardTop(WidgetTester tester, MyIdTier tier) =>
      tester.getTopLeft(card(tier)).dy;

  Future<void> pumpPage(
    WidgetTester tester,
    MyIdState state, {
    Size? surfaceSize,
  }) async {
    if (surfaceSize != null) {
      tester.view.physicalSize = surfaceSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: _FakeMyIdService(state))),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('身份页没有独立恢复入口，打开与下拉复用公开同步', (tester) async {
    final service = _FakeMyIdService(_votingState);
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('恢复服务'), findsNothing);
    expect(service.refreshes, 1);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 2);
    expect(find.text(_votingState.cidNumber!), findsOneWidget);
  });

  testWidgets('刷新期间切换账户丢弃旧结果并读取当前展示', (tester) async {
    final service = _FakeMyIdService(_votingState);
    final current = _PageCurrentUser();
    await tester.pumpWidget(
      Provider<CurrentUserContext>.value(
        value: current,
        child: TestLanguageApp(home: MyIdPage(myIdService: service)),
      ),
    );
    await tester.pumpAndSettle();
    final pending = Completer<MyIdState>();
    service.pending = pending.future;
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    current.selectedAccountId = '0x${'22' * 32}';
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: 'CID-NEW',
    );
    IdentityBadgeSnapshotStore.revision.value++;
    pending.complete(_votingState);
    await refresh;
    await tester.pumpAndSettle();
    expect(find.text('CID-NEW'), findsOneWidget);
    expect(find.text(_votingState.cidNumber!), findsNothing);
    expect(find.text('身份验证失败，请重试'), findsNothing);
  });

  testWidgets('换绑只执行原流程，完成并回读新身份后才提示成功，重新进入仍显示CID', (tester) async {
    const initial = MyIdState(
      tier: MyIdTier.visitor,
      status: MyIdStatus.normal,
      cidNumber: 'CN583-CTZN2-763721825-2026',
      accounts: ['0xa1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1'],
    );
    final service = _RebindPageService(initial);
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '更换').first);
    await tester.pumpAndSettle();
    expect(find.text('选择更换方式'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('选择更换方式')).textAlign,
      TextAlign.center,
    );
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.byType(Divider)), findsOneWidget);
    final selfButton = find.widgetWithText(TextButton, '自签更换');
    final dualButton = find.widgetWithText(TextButton, '双签更换');
    final buttonRow = find.ancestor(
      of: selfButton,
      matching: find.byWidgetPredicate(
        (widget) => widget is Row &&
            widget.mainAxisAlignment == MainAxisAlignment.spaceEvenly,
      ),
    );
    final row = tester.getRect(buttonRow);
    final self = tester.getRect(selfButton);
    final dual = tester.getRect(dualButton);
    expect(dual.left - self.right, closeTo(self.left - row.left, 0.01));
    expect(row.right - dual.right, closeTo(self.left - row.left, 0.01));
    await tester.tap(find.text('自签更换'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('目标热账户'));
    await tester.pump();
    expect(service.calls, 1);
    expect(find.text('换绑完成'), findsNothing);
    service.publish(const MyIdState(tier: MyIdTier.visitor));
    await tester.pump();
    expect(
      find.text(formatIdentityCidText(initial.cidNumber!)),
      findsOneWidget,
      reason: '提交期间迟到广播不能清空原CID',
    );
    service.state = initial;
    service.finished.complete();
    await tester.pumpAndSettle();
    expect(
      find.text(formatIdentityCidText(initial.cidNumber!)),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextButton, '更换'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
    expect(find.text('换绑完成'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(formatIdentityCidText(initial.cidNumber!)),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextButton, '更换'), findsOneWidget);
    expect(service.calls, 1);
    expect(
      service.state.cidNumber,
      initial.cidNumber,
      reason: '显示格式不改变完整业务CID',
    );
  });

  testWidgets('三张卡显示账户槽位，只有当前卡显示截断地址和按钮', (tester) async {
    final main = '0x${'11' * 32}';
    final service = _FakeMyIdService(MyIdState(
      tier: MyIdTier.visitor, cidNumber: 'CN583-CTZN2-763721825-2026',
      accounts: [main],
    ));
    await tester.pumpWidget(TestLanguageApp(home: MyIdPage(myIdService: service)));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '绑定'), findsNWidgets(2));
    expect(find.widgetWithText(TextButton, '更换'), findsOneWidget);
    expect(find.text('2.副'), findsNWidgets(3));
    expect(find.text('3.副'), findsNWidgets(3));
    service.state = MyIdState(
      tier: MyIdTier.visitor, cidNumber: 'CN583-CTZN2-763721825-2026',
      accounts: [main, '0x${'22' * 32}', '0x${'33' * 32}'],
    );
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
    const addresses = [
      _mainAddressLabel,
      '2.副 0x22222222.....222222222222222',
      '3.副 0x33333333.....333333333333333',
    ];
    for (final tier in MyIdTier.values) {
      final identityCard = card(tier);
      final current = tier == MyIdTier.visitor;
      expect(
        find.descendant(
          of: identityCard,
          matching: find.text('绑定账户'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: identityCard,
          matching: find.widgetWithText(TextButton, '更换'),
        ),
        current ? findsNWidgets(3) : findsNothing,
      );
      for (var slot = 0; slot < _slotLabels.length; slot++) {
        expect(
          find.descendant(of: identityCard, matching: find.text(addresses[slot])),
          current ? findsOneWidget : findsNothing,
        );
        expect(
          find.descendant(
            of: identityCard,
            matching: find.text(_slotLabels[slot]),
          ),
          current ? findsNothing : findsOneWidget,
        );
      }
    }
  });

  for (final cancel in [true, false]) {
    testWidgets(cancel ? '单签后退出双签页不提交' : '第二个账户签名后只提交一次', (tester) async {
      const cid = 'CN583-CTZN2-763721825-2026';
      final accounts = [_mainAccount, _nextAccount, '0x${'33' * 32}'];
      final target = '0x${'44' * 32}';
      final service = _DualRebindPageService(MyIdState(
        tier: MyIdTier.visitor, cidNumber: cid, accounts: accounts,
      ));
      final network = testCitizenNetwork;
      await tester.pumpWidget(Provider<CitizenNetwork>.value(
        value: network,
        child: TestLanguageApp(home: MyIdPage(myIdService: service)),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '更换').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('双签更换'));
      await tester.pumpAndSettle();
      expect(find.text('新地址'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField), citizenCc58FromAccountId(network, target),
      );
      await tester.tap(find.widgetWithText(TextButton, '签名').first);
      await tester.pumpAndSettle();
      expect(find.text('已签名'), findsOneWidget);
      expect(service.firstSigner, _nextAccount);
      expect(service.submissions, 0);

      if (cancel) {
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(service.submissions, 0);
        expect(find.text('换绑完成'), findsNothing);
      } else {
        await tester.tap(find.widgetWithText(TextButton, '签名'));
        await tester.pumpAndSettle();
        expect(service.submissions, 1);
        expect(service.target, target);
        expect(find.text('换绑完成'), findsOneWidget);
      }
      expect(find.text('新地址'), findsNothing);
    });
  }

  testWidgets('三张身份卡始终存在且旧访客文案彻底删除', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));

    expect(find.text('身份 · 访客'), findsOneWidget);
    expect(
      find.descendant(
        of: card(MyIdTier.voting),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: card(MyIdTier.candidate),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
    // 旧文案零残留 / Zero residue of old copywriting
    expect(find.text('匿名访客'), findsNothing);
    expect(find.text('注册身份·访客'), findsNothing);
    expect(find.text('公民 · 投票身份'), findsNothing);
    expect(find.text('公民 · 竞选身份'), findsNothing);
    expect(find.text('没有公民身份信息'), findsNothing);
    // 访客卡改用“匿名”小标签替代整段空态 / The visitor card replaces the whole empty state with the "anonymous" small label.
    expect(
      find.byKey(const ValueKey<String>('passport-anonymous-tag')),
      findsOneWidget,
    );
    expect(find.text('匿名'), findsOneWidget);
    for (final (name, label, icon, color) in [
      ('voting', '投票', Icons.how_to_vote_outlined, AppTheme.identityVoting),
      ('candidate', '竞选', Icons.campaign_outlined, AppTheme.gold),
    ]) {
      final tag = find.byKey(ValueKey<String>('passport-$name-tag'));
      expect(tag, findsOneWidget);
      expect(
        find.descendant(of: tag, matching: find.text(label)),
        findsOneWidget,
      );
      final glyph = tester.widget<Icon>(
        find.descendant(of: tag, matching: find.byIcon(icon)),
      );
      expect(glyph.color, color);
      expect(
        tester
            .widget<Text>(find.descendant(of: tag, matching: find.text(label)))
            .style!
            .color,
        color,
      );
    }
    expect(find.text('公民身份 · 投票'), findsNothing);
    expect(find.text('公民身份 · 竞选'), findsNothing);
  });

  testWidgets('访客当前卡排第一且公民卡只显示字段名称', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));

    expect(
      cardTop(tester, MyIdTier.visitor),
      lessThan(cardTop(tester, MyIdTier.voting)),
    );
    expect(
      cardTop(tester, MyIdTier.voting),
      lessThan(cardTop(tester, MyIdTier.candidate)),
    );
    // 纯访客(无 CID)当前卡置顶但不挂「当前身份」徽章。 / Pure visitors (without CID) are currently pinned to the top but do not hang the "current identity" badge.
    expect(find.text('当前身份'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('current-identity-visitor')),
      findsNothing,
    );
    expect(find.text('绑定账户'), findsNWidgets(3));
    for (final label in _slotLabels) {
      expect(find.text(label), findsNWidgets(3));
    }
    expect(find.text('公民姓名'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets('投票身份卡置顶，蓝卡显示实际绑定和投票属性', (tester) async {
    await pumpPage(tester, _votingState);

    expect(
      cardTop(tester, MyIdTier.voting),
      lessThan(cardTop(tester, MyIdTier.visitor)),
    );
    expect(
      cardTop(tester, MyIdTier.visitor),
      lessThan(cardTop(tester, MyIdTier.candidate)),
    );
    expect(
      find.byKey(const ValueKey<String>('current-identity-voting')),
      findsOneWidget,
    );
    expect(find.text('当前身份'), findsOneWidget);
    expect(find.text(_mainAddressLabel), findsOneWidget);
    expect(
      find.descendant(
        of: card(MyIdTier.voting),
        matching: find.text(_mainAddressLabel),
      ),
      findsOneWidget,
    );
    expect(find.text('CID-2026-0715'), findsOneWidget);
    expect(
      tester
          .getTopLeft(
            find.descendant(
              of: card(MyIdTier.voting),
              matching: find.text('身份CID号'),
            ),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.descendant(
                of: card(MyIdTier.voting),
                matching: find.text('绑定账户'),
              ),
            )
            .dy,
      ),
    );
    expect(find.text('中枢省 · 固市 · 和平镇'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('2026年07月15日 至 2036年07月14日'), findsOneWidget);

    final candidateCard = card(MyIdTier.candidate);
    expect(
      find.descendant(of: candidateCard, matching: find.text('公民姓名')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: candidateCard, matching: find.text('CID-2026-0715')),
      findsNothing,
    );
  });

  testWidgets('竞选身份卡显示实际绑定，蓝红字段名称沿用黄卡颜色', (tester) async {
    await pumpPage(tester, _candidateState);

    expect(
      cardTop(tester, MyIdTier.candidate),
      lessThan(cardTop(tester, MyIdTier.visitor)),
    );
    expect(
      cardTop(tester, MyIdTier.visitor),
      lessThan(cardTop(tester, MyIdTier.voting)),
    );
    expect(
      find.byKey(const ValueKey<String>('current-identity-candidate')),
      findsOneWidget,
    );
    expect(find.text('当前身份'), findsOneWidget);
    expect(find.text(_mainAddressLabel), findsOneWidget);
    expect(
      find.descendant(
        of: card(MyIdTier.candidate),
        matching: find.text(_mainAddressLabel),
      ),
      findsOneWidget,
    );
    expect(find.text('CID-2026-0715'), findsOneWidget);
    expect(find.text('张三'), findsOneWidget);
    expect(find.text('男'), findsOneWidget);
    expect(find.text('1992年05月18日'), findsOneWidget);
    expect(
      tester
          .getTopLeft(
            find.descendant(
              of: card(MyIdTier.candidate),
              matching: find.text('身份CID号'),
            ),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.descendant(
                of: card(MyIdTier.candidate),
                matching: find.text('绑定账户'),
              ),
            )
            .dy,
      ),
    );

    final votingCard = card(MyIdTier.voting);
    expect(
      find.descendant(of: votingCard, matching: find.text('绑定账户')),
      findsOneWidget,
    );
    expect(find.text('2.副'), findsNWidgets(3));
    expect(find.text('3.副'), findsNWidgets(3));
    expect(
      find.descendant(of: votingCard, matching: find.text('CID-2026-0715')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: votingCard,
        matching: find.text(_mainAddressLabel),
      ),
      findsNothing,
    );

    final yellowLabel = tester.widget<Text>(
      find.descendant(of: card(MyIdTier.visitor), matching: find.text('绑定账户')),
    );
    for (final tier in [MyIdTier.voting, MyIdTier.candidate]) {
      for (final label in [
        '身份CID号',
        '绑定账户',
        '居住选区',
        '身份状态',
        '身份有效期',
        if (tier == MyIdTier.candidate) ...['公民姓名', '性别', '出生日期', '出生地'],
      ]) {
        final field = tester.widget<Text>(
          find.descendant(of: card(tier), matching: find.text(label)),
        );
        expect(field.style?.color, yellowLabel.style?.color, reason: label);
      }
    }
  });

  testWidgets('链读失败不降级访客，三卡都没有当前身份和真实值', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '链上身份读取失败',
      ),
    );

    expect(find.text('身份验证失败，请重试'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('当前身份'), findsNothing);
    expect(find.text('身份 · 访客'), findsNothing);
    expect(
      find.descendant(of: card(MyIdTier.visitor), matching: find.text('身份')),
      findsOneWidget,
    );
    expect(find.text('注册身份·访客'), findsNothing);
    expect(
      find.descendant(
        of: card(MyIdTier.voting),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: card(MyIdTier.candidate),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
    expect(find.text('—'), findsNothing);
  });

  testWidgets('没有默认热钱包的纯访客不挂徽章且无提示横幅', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(tier: MyIdTier.visitor, errorMessage: '请先创建钱包'),
    );

    expect(find.text('请先创建钱包'), findsNothing);
    // 纯访客(无 CID)不挂「当前身份」徽章。 / Pure visitors (no CID) do not hang the "current identity" badge.
    expect(
      find.byKey(const ValueKey<String>('current-identity-visitor')),
      findsNothing,
    );
    expect(find.text('当前身份'), findsNothing);
    // 空态文案已删，访客卡改以“匿名”小标签呈现 / The blank copy has been deleted, and the visitor card is displayed with an "anonymous" small label.
    expect(find.text('没有公民身份信息'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('passport-anonymous-tag')),
      findsOneWidget,
    );
  });

  testWidgets('过期和吊销只改变当前卡状态，不改变身份排序', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.voting,
        status: MyIdStatus.expired,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        cidNumber: 'CID-2026-0715',
        residenceDistrict: '中枢省 · 固市 · 和平镇',
        passportValidFrom: '2020-01-01',
        passportValidUntil: '2025-01-01',
      ),
    );

    expect(
      cardTop(tester, MyIdTier.voting),
      lessThan(cardTop(tester, MyIdTier.visitor)),
    );
    expect(find.text('已过期'), findsOneWidget);
  });

  testWidgets('窄屏和长字段不会产生布局溢出', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.candidate,
        status: MyIdStatus.normal,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        cidNumber: 'CID-VERY-LONG-2026-0715-EXAMPLE',
        residenceDistrict: '中枢省 · 很长的城市名称 · 很长的乡镇名称',
        passportValidFrom: '2026-07-15',
        passportValidUntil: '2036-07-14',
        familyName: '这是一个用于验证窄屏自动换行的较长公民',
        givenName: '姓名',
        citizenSexLabel: '男',
        birthDistrict: '中枢省 · 很长的出生城市名称 · 很长的出生乡镇名称',
        citizenBirthDate: '1992-05-18',
      ),
      surfaceSize: const Size(320, 1600),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.descendant(
        of: card(MyIdTier.candidate),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
  });

  // 余额用例通过合成人验结果与Siteverify边界进入真实编排，不保存人验状态。 / The balance use case enters the real arrangement through the synthetic verification results and the Siteverify boundary, and the verification status is not saved.
  Future<void> pumpRegistration(
    WidgetTester tester,
    _RegisterFlowService service, {
    void Function(String)? onTopup,
  }) async {
    final api = Api([]);
    final store = MemoryStore([]);
    service.api = api;
    addTearDown(api.close);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<RegistrationCoordinator>.value(
            value: VerifiedCoordinator(api: api, store: store),
          ),
          Provider<FinalizedIdentityResolver>.value(
            value: _UnregisteredIdentity(),
          ),
        ],
        child: TestLanguageApp(
          home: MyIdPage(
            myIdService: service,
            openRegistrationTopup: (_, accountId) async =>
                onTopup?.call(accountId),
          ),
        ),
      ),
    );
  }

  testWidgets('余额不足 → 不提交注册，先引导去链上充值', (tester) async {
    // 占号是自签自付的链上交易，余额不够连入池预检都过不了；先充值再注册。 / The account number is a self-signed and self-paid on-chain transaction. If the balance is not enough, you can't even pass the pre-inspection of entering the pool; recharge first and then register.
    final service = _RegisterFlowService(balanceFen: 0);
    String? topupAccount;
    await pumpRegistration(tester, service, onTopup: (id) => topupAccount = id);
    await tester.pumpAndSettle();

    await tester.tap(find.text('注册'));
    await tester.pumpAndSettle();
    await chooseRegistrationBackups(tester, mainId: registrationContext().accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();

    expect(service.registerCalls, 0);
    expect(topupAccount, isNull);
    await tester.ensureVisible(find.text('充值/USDT'));
    await tester.tap(find.text('充值/USDT'));
    await tester.pumpAndSettle();
    expect(topupAccount, registrationContext().accountId);
    expect(find.textContaining('注册失败：钱包余额不足'), findsOneWidget);
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
  });

  testWidgets('余额读取失败 → 既不提交也不跳充值，只提示重试(fail-closed)', (tester) async {
    final service = _RegisterFlowService(affordabilityThrows: true);
    await pumpRegistration(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.text('注册'));
    await tester.pumpAndSettle();
    await chooseRegistrationBackups(tester, mainId: registrationContext().accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();

    expect(service.registerCalls, 0);
    expect(find.textContaining('余额读取失败'), findsOneWidget);
    expect(find.textContaining('钱包余额不足'), findsNothing);
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
    expect(find.text('链上充值'), findsNothing);
  });

  testWidgets('余额达标 → 正常提交注册', (tester) async {
    final service = _RegisterFlowService(balanceFen: 121);
    await pumpRegistration(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.text('注册'));
    await tester.pumpAndSettle();
    await chooseRegistrationBackups(tester, mainId: registrationContext().accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();

    expect(service.registerCalls, 1);
  });

  testWidgets('不出现已下线的登记、换钱包和扫码入口', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));
    expect(find.text('护照号'), findsNothing);
    expect(find.text('选择钱包'), findsNothing);
    expect(find.text('更换钱包'), findsNothing);
    expect(find.text('扫码签名'), findsNothing);
  });

  testWidgets('页面改名为「身份」,不再叫电子护照', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));
    expect(find.widgetWithText(AppBar, '身份'), findsOneWidget);
    expect(find.text('电子护照'), findsNothing);
  });

  testWidgets('纯访客右上是「注册」按钮,访客卡无 CID 行', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));
    expect(find.widgetWithText(TextButton, '注册'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '更换'), findsNothing);
    // 访客卡内不含 CID 行(其余卡的字段名不算)。 / The CID line is not included in the visitor card (the field names of the rest of the cards are not included).
    expect(
      find.descendant(
        of: card(MyIdTier.visitor),
        matching: find.text('身份CID号'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: card(MyIdTier.visitor), matching: find.text('绑定账户')),
      findsOneWidget,
    );
  });

  testWidgets('匿名已注册：绑定账户旁显示更换，身份卡显示公民号', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        accounts: [_mainAccount],
        cidNumber: 'CN000-CTZN1-000000001-2026',
      ),
    );
    expect(find.widgetWithText(TextButton, '更换'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
    // 匿名已注册(有 CID)访客卡挂「当前身份」徽章。 / Anonymously registered (with CID) visitor card with "current identity" badge.
    expect(find.text('当前身份'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('current-identity-visitor')),
      findsOneWidget,
    );
    final visitorCard = card(MyIdTier.visitor);
    expect(
      find.descendant(of: visitorCard, matching: find.text('身份 · 公民')),
      findsOneWidget,
    );
    expect(find.text('身份 · 访客'), findsNothing);
    expect(
      find.descendant(
        of: visitorCard,
        matching: find.text(_mainAddressLabel),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .getTopLeft(
            find.descendant(of: visitorCard, matching: find.text('身份CID号')),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(
              find.descendant(of: visitorCard, matching: find.text('绑定账户')),
            )
            .dy,
      ),
    );
    expect(
      find.descendant(of: visitorCard, matching: find.text('身份CID号')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: visitorCard,
        matching: find.text('CN000-CTZN1-000000001'),
      ),
      findsOneWidget,
    );
    // 已注册公民显示公民标题，匿名标签与卡片颜色沿用。 / Registered citizens display the citizen title, and the anonymous label and card color are used.
    expect(
      find.byKey(const ValueKey<String>('passport-anonymous-tag')),
      findsOneWidget,
    );
  });

  testWidgets('投票身份的绑定账户旁显示更换', (tester) async {
    await pumpPage(tester, _votingState);
    expect(find.widgetWithText(TextButton, '更换'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
  });

  testWidgets('已注册居民的名单未核对时仅显示三行槽位名称', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        cidNumber: 'CN000-NATP1-000000001-2026',
      ),
      surfaceSize: const Size(390, 844),
    );
    final visitorCard = card(MyIdTier.visitor);
    expect(
      find.descendant(of: visitorCard, matching: find.text('身份 · 居民')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: visitorCard, matching: find.text('绑定账户')),
      findsOneWidget,
    );
    for (final label in _slotLabels) {
      expect(
        find.descendant(of: visitorCard, matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
    expect(find.widgetWithText(TextButton, '更换'), findsNothing);
    expect(find.text('身份 · 访客'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换CID同时更新标题及绑定地址，未知状态不冒充访客', (tester) async {
    final service = _FakeMyIdService(
      const MyIdState(
        tier: MyIdTier.visitor,
        cidNumber: 'CN000-CTZN1-000000001-2026',
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        accounts: [_mainAccount],
      ),
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: card(MyIdTier.visitor),
        matching: find.text('身份 · 公民'),
      ),
      findsOneWidget,
    );
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: 'CN000-NATP1-000000002-2026',
      votingAccountId: '12345678ABCDEFGHIJKLabcdefghijkl',
      accounts: [_nextAccount],
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('身份 · 居民'), findsOneWidget);
    expect(find.text('1.主 0x22222222.....222222222222222'), findsOneWidget);
    expect(find.text(_mainAddressLabel), findsNothing);
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      status: MyIdStatus.unknown,
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('身份 · 访客'), findsNothing);
    expect(find.text('身份 · 居民'), findsOneWidget);
    expect(find.text('1.主 0x22222222.....222222222222222'), findsOneWidget);
  });

  testWidgets('链读失败态右上不显示注册/更换按钮', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '链上身份读取失败',
      ),
    );
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
    expect(find.widgetWithText(TextButton, '更换'), findsNothing);
  });

  testWidgets('身份卡CID字段使用统一标签且值保持单行', (tester) async {
    await pumpPage(tester, _votingState);
    final votingCard = card(MyIdTier.voting);
    final label = find.descendant(
      of: votingCard,
      matching: find.text('身份CID号'),
    );
    final value = find.descendant(
      of: votingCard,
      matching: find.text('CID-2026-0715'),
    );
    expect(label, findsOneWidget);
    final valueText = tester.widget<Text>(value);
    expect(valueText.maxLines, 1);
    expect(valueText.softWrap, isFalse);
    expect(
      tester.getTopLeft(value).dy,
      closeTo(tester.getTopLeft(label).dy, 1),
    );
    expect(
      tester.getTopLeft(value).dx - tester.getTopRight(label).dx,
      lessThanOrEqualTo(8),
      reason: '公民号键值间距应保持紧凑',
    );
    expect(find.text('公民号'), findsNothing);
  });

  testWidgets('三类身份卡字段值紧随名称并保持左对齐', (tester) async {
    void expectCompactField(Finder identityCard, String label, String value) {
      final labelFinder = find.descendant(
        of: identityCard,
        matching: find.text(label),
      );
      final valueFinder = find.descendant(
        of: identityCard,
        matching: find.text(value),
      );
      expect(tester.widget<Text>(valueFinder).textAlign, TextAlign.left);
      final actualGap =
          tester.getTopLeft(valueFinder).dx -
          tester.getTopRight(labelFinder).dx;
      final expectedGap = AppLayout.scaled(tester.element(identityCard), 6);
      expect(actualGap, closeTo(expectedGap, 0.1));
    }

    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        cidNumber: 'CN000-CTZN1-000000001-2026',
      ),
    );
    expectCompactField(
      card(MyIdTier.visitor),
      '身份CID号',
      'CN000-CTZN1-000000001',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpPage(tester, _votingState);
    expectCompactField(card(MyIdTier.voting), '身份CID号', 'CID-2026-0715');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpPage(tester, _candidateState);
    expectCompactField(card(MyIdTier.candidate), '公民姓名', '张三');
  });

  testWidgets('打开先读本地并同步，主动刷新失败保留已显示公民号', (tester) async {
    final service = _FakeMyIdService(_votingState);
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(service.localReads, 1);
    expect(service.refreshes, 1);
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 2);
    expect(find.text('CID-2026-0715'), findsOneWidget);
    service.refreshFails = true;
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 3);
    expect(find.text('CID-2026-0715'), findsOneWidget);
    expect(find.text(_mainAddressLabel), findsOneWidget);
    expect(find.widgetWithText(TextButton, '绑定'), findsNWidgets(2));
    expect(find.text('身份验证失败，请重试'), findsNothing);
  });

  testWidgets('失败与缓存广播均不显示提示，后台完整同步仍交付身份', (tester) async {
    final service = _FakeMyIdService(_votingState)..refreshFails = true;
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    IdentityBadgeSnapshotStore.revision.value++;
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    service.publish(_votingState);
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    expect(service.refreshes, 1);
    expect(find.text(_votingState.cidNumber!), findsOneWidget);
  });

  testWidgets('刷新期间后台成功不被旧失败覆盖，失效结果不交付', (tester) async {
    final service = _FakeMyIdService(_votingState);
    final pending = Completer<MyIdState>();
    service.pending = pending.future;
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pump();
    service.publish(_candidateState);
    pending.complete(
      const MyIdState(tier: MyIdTier.visitor, status: MyIdStatus.queryFailed),
    );
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    service.refreshFails = true;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    service.syncCurrent = false;
    service.publish(_votingState);
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
  });

  testWidgets('空闲时切账户保持静默且不触发额外链查询', (tester) async {
    final service = _FakeMyIdService(_votingState)..refreshFails = true;
    final current = _PageCurrentUser();
    await tester.pumpWidget(
      Provider<CurrentUserContext>.value(
        value: current,
        child: TestLanguageApp(home: MyIdPage(myIdService: service)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    current.selectedAccountId = '0x${'22' * 32}';
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: 'CID-NEW',
    );
    IdentityBadgeSnapshotStore.revision.value++;
    await tester.pumpAndSettle();
    expect(find.text('身份验证失败，请重试'), findsNothing);
    expect(find.text('CID-NEW'), findsOneWidget);
    expect(find.text(_votingState.cidNumber!), findsNothing);
    expect(service.refreshes, 1);
  });

  testWidgets('身份页支持下拉刷新', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));
    expect(find.byType(RefreshIndicator), findsOneWidget);
  });
}

/// 三个余额用例的链上前置事实明确为未注册，不绕过入口的身份核实。 / The pre-chain facts of the three balance use cases are clearly unregistered, and the identity verification does not bypass the entrance.
class _UnregisteredIdentity implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async => FinalizedIdentity(
    accountId: registrationContext().accountId,
    accountAddress: 'cc58-demo',
    snapshot: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 驱动注册前余额闸三分支的假 service：可配门槛、余额与链读失败。 / The fake service of the three branches of the driver's balance gate before registration: can match the threshold, balance and chain reading failure.
class _RegisterFlowService extends _FakeMyIdService {
  _RegisterFlowService({this.balanceFen = 0, this.affordabilityThrows = false})
    : super(const MyIdState(tier: MyIdTier.visitor));

  /// 门槛固定 121 分(链上最低费 10 + ED 111);本用例只驱动余额侧三分支。 / The threshold is fixed at 121 points (the minimum fee on the chain is 10 + ED 111); this use case only drives the three branches on the balance side.
  static const int requiredFen = 121;

  final int balanceFen;
  final bool affordabilityThrows;
  int registerCalls = 0;
  late Api api;

  @override
  Future<void> synchronizeIdentity(FinalizedIdentity identity) async {
    expect(identity.accountId, registrationContext().accountId);
    expect(identity.isRegistered, isFalse);
    // 同步链身份不依赖保存过的人验状态。 / The identity of the synchronization chain does not depend on the saved verification status.
  }

  @override
  Future<MyIdState> getState() async => const MyIdState(tier: MyIdTier.visitor);

  @override
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() async =>
      registrationTestAccounts(mainId: registrationContext().accountId);

  @override
  Future<({BigInt balanceFen, BigInt requiredFen})>
  fetchRegistrationAffordability(String bindAccountId) async {
    if (affordabilityThrows) throw StateError('CitizenSDK 链状态未就绪');
    return (
      requiredFen: BigInt.from(requiredFen),
      balanceFen: BigInt.from(balanceFen),
    );
  }

  @override
  Future<String> registerAnonymousCid({
    required BuildContext? context,
    required String institution,
    String? bindAccountId,
    List<String> backups = const [],
  }) async {
    registerCalls++;
    return 'CN220-CTZN2-100000001-2026';
  }

  @override
  Future<String> registrationChainScope() async =>
      registrationContext().chainScope;
  @override
  Future<Future<void> Function()> registrationGuard(String accountId, {List<String> backups = const []}) async =>
      () async {
        expect(accountId, registrationContext().accountId);
      };
  @override
  Future<FinalizedRegistration?> readRegistrationIdentity(
    String accountId, {List<String> backups = const []}
  ) async => null;
  @override
  Future<FinalizedRegistration> registerCid({
    required BuildContext? context,
    required String institution,
    required String accountId,
    List<String> backups = const [],
    required Future<void> Function(Map<String, dynamic>) onCheckpoint,
  }) async {
    final cid = await registerAnonymousCid(
      context: context,
      institution: institution,
      bindAccountId: accountId,
      backups: backups,
    );
    return FinalizedRegistration(
      binding: IdentityBinding(
        genesisHash: registrationContext().chainScope,
        cidNumber: cid,
        bindRev: 1,
        accountId: accountId,
      ),
      blockHash: '0x${'aa' * 32}',
    );
  }

  @override
  Future<bool> canRetryRegistration(Map<String, dynamic>? checkpoint) async =>
      false;
}

class _FakeMyIdService implements MyIdService {
  _FakeMyIdService(this.state);

  @override
  final ValueNotifier<MyIdSync?> sync = ValueNotifier<MyIdSync?>(null);

  bool syncCurrent = true;
  @override
  Future<bool> isCurrentSync(MyIdSync result) async =>
      syncCurrent && identical(sync.value, result);

  void publish(MyIdState next) {
    state = next;
    sync.value = MyIdSync(
      accountId: '0x${'11' * 32}',
      walletRevision: BigInt.one,
      identityRevision: 1,
      state: next,
    );
  }

  MyIdState state;

  @override
  Future<MyIdState> getState() async {
    localReads++;
    return state;
  }

  int localReads = 0;
  int refreshes = 0;
  bool refreshFails = false;
  Future<MyIdState>? pending;

  @override
  Future<MyIdState> refreshState() async {
    refreshes++;
    if (refreshFails) throw StateError('测试断网');
    if (pending != null) return pending!;
    return state;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 页面只核对本机账户，快照广播不能吞掉同账户失败，也不能触发链解析。 / The page only checks the local account. The snapshot broadcast cannot swallow the same account failure, nor can it trigger chain parsing.
class _PageCurrentUser implements CurrentUserContext {
  String selectedAccountId = '0x${'11' * 32}';
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: selectedAccountId,
      cc58Address: 'synthetic',
      name: '测试账户',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    ),
    binding: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 原两次签名已由服务/SDK回归覆盖；页面只驱动同一次换绑和收尾。 / The two original signatures are already covered by service/SDK regressions; the page drives the same rebinding and completion flow only once.
class _RebindPageService extends _FakeMyIdService {
  _RebindPageService(super.state);
  final finished = Completer<void>();
  int calls = 0;
  @override
  Future<List<CitizenWalletStateAccount>> listRebindTargets() async => [
    CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 2,
      accountIndex: 0,
      accountId: '0x${'22' * 32}',
      cc58Address: 'target-cc58',
      name: '目标热账户',
      createdAtMillis: BigInt.zero,
      isDefault: false,
    ),
  ];
  @override
  Future<void> rebindCidTo({
    required BuildContext? buildContext,
    required String cidNumber,
    required String newAccountId,
    int slot = 0,
    ValueChanged<String>? onProgress,
  }) async {
    calls++;
    expect(newAccountId, '0x${'22' * 32}');
    await finished.future;
  }
}

class _DualRebindPageService extends _FakeMyIdService {
  _DualRebindPageService(super.state);

  String? firstSigner;
  String? target;
  int submissions = 0;

  @override
  Future<({
    SelfRebindAuthorizationContext binding,
    String submitter,
    Uint8List signature,
  })> authorizeDualRebind(
    BuildContext context, String cid, int slot, String address, String signer, {
    ValueChanged<String>? onProgress,
  }) async {
    expect(cid, state.cidNumber);
    expect(slot, 0);
    firstSigner = signer;
    return (
      binding: SelfRebindAuthorizationContext(
        genesisHash: Uint8List(32),
        currentAccountId: state.accounts.first,
        expectedBindingRevision: BigInt.one,
        backups: state.accounts.skip(1).toList(),
      ),
      submitter: state.accounts.last,
      signature: Uint8List(64),
    );
  }

  @override
  Future<void> submitDualRebind(
    BuildContext context,
    String cid,
    int slot,
    String address,
    ({SelfRebindAuthorizationContext binding, String submitter, Uint8List signature}) proof, {
    ValueChanged<String>? onProgress,
  }) async {
    expect(cid, state.cidNumber);
    expect(slot, 0);
    expect(proof.submitter, state.accounts.last);
    submissions++;
    target = address;
  }
}

// 验证换绑目标空态和选中账户返回。 / Verify the empty state of the target and the return of the selected account.

CitizenWalletStateAccount _account({
  int index = 5,
  String name = '账户5',
  String accountId =
      '0x1111111111111111111111111111111111111111111111111111111111111111',
}) {
  return CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: 0,
    accountIndex: index,
    accountId: accountId,
    cc58Address: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
    name: name,
    createdAtMillis: BigInt.zero,
    isDefault: index == 0,
  );
}

void suite86() {
  testWidgets('空 targets 显示「暂无可换绑」提示', (tester) async {
    await tester.pumpWidget(
      const TestLanguageApp(
        home: Scaffold(body: RebindAccountSheet(targets: [])),
      ),
    );
    expect(find.text('更换身份CID号绑定的账户'), findsOneWidget);
    expect(
      find.text(
        '更换身份CID号绑定的签名账户为以下选中的账户，更换绑定需当前钱包账户与目标钱包账户'
        '各签名一次（共两次生物识别授权）。',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('暂无可换绑'), findsOneWidget);
  });

  testWidgets('点选账户回传其 accountId', (tester) async {
    String? picked = 'UNSET';
    final account = _account();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async => picked = await showRebindAccountSheet(
                  context,
                  targets: [account],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('账户5'), findsOneWidget);
    expect(find.text('#5'), findsOneWidget);

    await tester.tap(find.text('账户5'));
    await tester.pumpAndSettle();
    expect(picked, account.accountId);
  });
}

// 验证身份与会员徽章配色、图形和非法档位回退。 / Verify the identity and member badge color matching, graphics and illegal gear back.

IdentityBadgeStyle _style(
  String? identity,
  String? membership, {
  bool active = true,
}) {
  return identityBadgeStyle(
    cidLevel: identity,
    memberLevel: membership,
    membergateActive: active,
  )!;
}

void suite81() {
  group('identityBadgeStyle 会员档位徽章', () {
    test('有效会员按自由金 / 民主蓝 / 薪火红显示并带白色对勾', () {
      final freedom = _style('candidate', 'freedom');
      expect(freedom.color, AppTheme.identityVisitor);
      expect(freedom.checked, isTrue);
      expect(freedom.checkColor, Colors.white);

      final democracy = _style('visitor', 'democracy');
      expect(democracy.color, AppTheme.identityVoting);
      expect(democracy.checked, isTrue);

      final spark = _style('voting', 'spark');
      expect(spark.color, AppTheme.identityCandidate);
      expect(spark.checked, isTrue);
    });

    test('无有效会员时按竞选红 / 投票蓝 / 访客金显示身份小人', () {
      final candidate = _style('candidate', 'spark', active: false);
      expect(candidate.color, AppTheme.identityCandidate);
      expect(candidate.checked, isFalse);

      final voting = _style('voting', null, active: false);
      expect(voting.color, AppTheme.identityVoting);
      expect(voting.checked, isFalse);

      final visitor = _style(null, null, active: false);
      expect(visitor.color, AppTheme.identityVisitor);
      expect(visitor.checked, isFalse);
    });

    test('会员有效态缺少合法档位时失败关闭并回落身份徽章', () {
      final s = _style('candidate', 'unknown');
      expect(s.checked, isFalse);
      expect(s.color, AppTheme.identityCandidate);
    });

    test('提示文案同时说明身份和具体会员档位', () {
      expect(
        identityBadgeLabel(
          cidLevel: 'candidate',
          memberLevel: 'spark',
          checked: true,
        ),
        '竞选公民 · 薪火会员',
      );
      expect(
        identityBadgeLabel(
          cidLevel: 'voting',
          memberLevel: null,
          checked: false,
        ),
        '投票公民',
      );
    });
  });
}
