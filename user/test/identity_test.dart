
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'package:citizen_chain/service.dart';
import 'package:citizen_chat/chat.dart';
import 'package:citizen_citizen/directory.dart' show AdminDivisionStore;
import 'package:citizen_system/auth.dart' show bytesToHex, hexToBytes;
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession, SquareSessionStatus;
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart' as user_store show Identity;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/sign.dart' show maxQrRequestLifetimeSeconds;
import 'package:citizen_system/theme.dart';
import '../../chat/test/runtime.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'member_fixtures.dart' show resourceAuthorizationFixture;
import 'package:citizen_topup/page.dart';
import 'package:citizen_user/user.dart'
    show
        AccountSecurityService,
        CidBusinessDecision,
        CidBusinessGate,
        CidBusinessStatus,
        CitizenIdentityConsentLevel,
        CitizenIdentitySignException,
        CitizenIdentitySignService,
        CitizenIdentityTransaction,
        CitizenOccupySignException,
        CitizenOccupySignService,
        CitizenServiceGate,
        CurrentUser,
        CurrentUserContext,
        FinalizedIdentity,
        FinalizedIdentityResolver,
        FinalizedRegistration,
        IdentityBadge,
        IdentityBadgeKind,
        IdentityBadgeSnapshot,
        IdentityBadgeSnapshotStore,
        IdentityBadgeStyle,
        IdentityBinding,
        MyIdPage,
        MyIdService,
        MyIdState,
        MyIdStatus,
        MyIdSync,
        MyIdTier,
        RebindAccountSheet,
        RegisterChoice,
        RegisterIdentitySheet,
        RegistrationApi,
        RegistrationContext,
        RegistrationCoordinator,
        RegistrationException,
        RegistrationPage,
        RegistrationRecord,
        RegistrationStore,
        RegistrationSubmitOutcome,
        RegistrationVerification,
        SelfRebindAuthorizationContext,
        SquareSessionProvider,
        UserRegistrationChain,
        SquareSessionResolution,
        VotingIdentityConsentPayload,
        ensureCidRegisteredOrPrompt,
        generateCitizenCid,
        identityBadgeLabel,
        identityBadgeStyle,
        kCidInstitutionCitizen,
        kCidInstitutionResident,
        showRebindAccountSheet,
        showRegisterIdentitySheet,
        startCidRegistrationFlow;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_svg/flutter_svg.dart'
    show SvgAssetLoader, SvgPicture, vg;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:isar_community/isar.dart' hide byte;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('page', identityPageTests);
  group('registration', identityRegistrationTests);
  group('signing', identitySigningTests);
  group('state', identityStateTests);
  group('transaction', identityTransactionTests);
  group('goldens', identityGoldensTests);
}

// 验证身份页、徽章及换绑弹窗。 / Verify the identity page, badge and change the binding pop-up window.

void identityPageTests() {
  group('myid_page_test', suite84);
  group('rebind_account_sheet_test', suite86);
  group('identity_badge_test', suite81);
}

// 验证身份展示、账户绑定及刷新后的状态交付。

const _mainAccount =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _nextAccount =
    '0x2222222222222222222222222222222222222222222222222222222222222222';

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

  final overview = find.byKey(const ValueKey('identity-overview'));
  Future<void> openBindings(WidgetTester tester) async {
    final entry = find.byKey(const ValueKey('identity-account-bindings'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  Future<void> closeBindings(WidgetTester tester) async {
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('identity-account-bindings')), findsOneWidget);
  }

  Finder slot(int slot) => find.byKey(ValueKey('identity-account-slot-$slot'));
  Finder bindingArrow(int index) => find.descendant(
    of: slot(index),
    matching: find.byIcon(Icons.chevron_right),
  );

  void expectBindingActionAtRight(WidgetTester tester, int index) {
    final row = slot(index);
    final arrow = bindingArrow(index);
    final bind = find.descendant(of: row, matching: find.text('绑定'));
    if (bind.evaluate().isNotEmpty) {
      expect(
        tester.getTopLeft(arrow).dx - tester.getTopRight(bind).dx,
        closeTo(AppLayout.scaledValue(4), 0.5),
      );
      expect(
        tester.getCenter(bind).dy,
        closeTo(tester.getCenter(arrow).dy, 0.1),
      );
    }
    expect(
      tester.getTopRight(arrow).dx,
      closeTo(tester.getTopRight(row).dx - AppLayout.scaledValue(16), 0.5),
    );
  }

  void expectBoundAddressSpacing(
    WidgetTester tester,
    int index,
    Finder address,
  ) {
    final label = find.descendant(
      of: slot(index),
      matching: find.text(index == 0 ? '主账户' : '副账户'),
    );
    final arrow = bindingArrow(index);
    final leftGap =
        tester.getTopLeft(address).dx - tester.getTopRight(label).dx;
    final addressArea = find
        .ancestor(of: address, matching: find.byType(FittedBox))
        .first;
    final rightGap =
        tester.getTopLeft(arrow).dx - tester.getTopRight(addressArea).dx;
    expect(leftGap, closeTo(AppLayout.spaceSm, 0.5));
    expect(rightGap, closeTo(AppLayout.spaceMd, 0.5));
    expect(
      tester.getCenter(address).dy,
      closeTo(tester.getCenter(arrow).dy, 0.5),
    );
  }

  Finder detail(String name) => find.byKey(ValueKey('identity-detail-$name'));
  Finder inOverview(Finder matching) =>
      find.descendant(of: overview, matching: matching);
  Finder identityTag(IdentityBadgeKind kind, {bool realName = false}) =>
      find.byKey(ValueKey('identity-tag-${kind.name}${realName ? '-real-name' : ''}'));
  Finder visibleCid(String cid) =>
      inOverview(find.text(formatIdentityCidText(cid)));
  Finder boundAddress(String address) => find.byWidgetPredicate(
    (widget) => widget is Text && widget.semanticsLabel == address,
  );
  Finder cardFor(Finder item) => find
      .ancestor(
        of: item,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Material && widget.shape is RoundedRectangleBorder,
        ),
      )
      .first;

  void expectIdentityCapsule(
    WidgetTester tester,
    IdentityBadgeKind kind, {
    bool realName = false,
    Color color = AppTheme.primary,
  }) {
    final tag = identityTag(kind, realName: realName);
    final decoration =
        tester.widget<Container>(tag).decoration! as BoxDecoration;
    expect(decoration.color, color.withAlpha(20));
    expect(
      decoration.border,
      Border.all(color: color.withAlpha(64)),
    );
    final label = tester.widget<Text>(
      find.descendant(of: tag, matching: find.byType(Text)),
    );
    expect(label.style?.color, color);

    final asset = switch (kind) {
      IdentityBadgeKind.anonymousResident => 'person-private.svg',
      IdentityBadgeKind.votingCitizen => 'voteinfo.svg',
      IdentityBadgeKind.candidateCitizen => 'star.svg',
      IdentityBadgeKind.anonymousCitizen => null,
    };
    if (asset == null) {
      final glyph = find.descendant(
        of: tag,
        matching: find.byType(CustomPaint),
      );
      expect(glyph, findsOneWidget);
      expect(tester.getSize(glyph), Size.square(AppLayout.scaledValue(10)));
      final slot = find
          .ancestor(of: glyph, matching: find.byType(Center))
          .first;
      expect(tester.getSize(slot), Size.square(AppLayout.scaledValue(12)));
      expect(
        (tester.getCenter(glyph) - tester.getCenter(slot)).distance,
        lessThan(0.01),
      );
    } else {
      final glyphFinder = find.descendant(
        of: tag,
        matching: find.byType(SvgPicture),
      );
      final glyph = tester.widget<SvgPicture>(glyphFinder);
      expect(
        tester.getSize(glyphFinder),
        Size.square(AppLayout.scaledValue(12)),
      );
      expect(
        (glyph.bytesLoader as SvgAssetLoader).assetName,
        'packages/citizen_assets/icons/$asset',
      );
      expect(
        glyph.colorFilter,
        ColorFilter.mode(color, BlendMode.srcIn),
      );
    }
  }

  Future<void> pumpPage(
    WidgetTester tester,
    MyIdState state, {
    Size? surfaceSize,
    double? textScale,
  }) async {
    if (surfaceSize != null) {
      tester.view.physicalSize = surfaceSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }
    await tester.pumpWidget(
      TestLanguageApp(
        builder: textScale == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
        home: MyIdPage(myIdService: _FakeMyIdService(state)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('身份页没有独立恢复入口，打开不联网，下拉才查询', (tester) async {
    final service = _FakeMyIdService(
      const MyIdState(tier: MyIdTier.visitor, status: MyIdStatus.unknown),
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('恢复服务'), findsNothing);
    expect(find.text('核对身份'), findsNothing);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
    expect(service.refreshes, 0);
    service.state = _votingState;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 1);
    expect(visibleCid(_votingState.cidNumber!), findsOneWidget);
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
    expect(visibleCid('CID-NEW'), findsOneWidget);
    expect(visibleCid(_votingState.cidNumber!), findsNothing);
    expect(find.text('身份验证失败，请重试'), findsNothing);
  });

  testWidgets('换绑只执行原流程，完成并回读新身份后才提示成功，重新进入仍显示CID', (tester) async {
    const initial = MyIdState(
      tier: MyIdTier.visitor,
      status: MyIdStatus.normal,
      cidNumber: 'CN583-CTZN2-763721825-2026',
      accounts: [
        '0xa1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1',
      ],
    );
    final service = _RebindPageService(initial);
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    await openBindings(tester);
    await tester.tap(bindingArrow(0));
    await tester.pumpAndSettle();
    expect(find.text('选择更换方式'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('选择更换方式')).textAlign,
      TextAlign.center,
    );
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(Divider)),
      findsOneWidget,
    );
    final selfButton = find.widgetWithText(TextButton, '自签更换');
    final dualButton = find.widgetWithText(TextButton, '双签更换');
    final buttonRow = find.ancestor(
      of: selfButton,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Row &&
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
      find.text(formatIdentityCidText(initial.cidNumber!), skipOffstage: false),
      findsOneWidget,
      reason: '提交期间迟到广播不能清空原CID',
    );
    service.state = initial;
    service.finished.complete();
    await tester.pumpAndSettle();
    expect(find.text(formatIdentityCidText(initial.cidNumber!), skipOffstage: false), findsOneWidget);
    expect(find.text('更换'), findsNothing);
    expect(bindingArrow(0), findsOneWidget);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
    expect(find.text('换绑完成'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(visibleCid(initial.cidNumber!), findsOneWidget);
    expect(find.text('更换'), findsNothing);
    await openBindings(tester);
    expect(bindingArrow(0), findsOneWidget);
    expect(service.calls, 1);
    expect(
      service.state.cidNumber,
      initial.cidNumber,
      reason: '显示格式不改变完整业务CID',
    );
  });

  testWidgets('绑定组仅为未绑定的副账户显示绑定按钮，三个箭头同款', (tester) async {
    const cid = 'CN583-CTZN2-763721825-2026';
    final service = _FakeMyIdService(
      const MyIdState(
        tier: MyIdTier.visitor,
        cidNumber: cid,
        accounts: [_mainAccount],
      ),
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(find.text('账户绑定'), findsOneWidget);
    expect(find.text('主账户'), findsNothing);
    final overviewArrowSize = tester.widget<Icon>(
      inOverview(find.byIcon(Icons.chevron_right)),
    ).size;
    await openBindings(tester);
    expect(find.text('主账户'), findsOneWidget);
    expect(find.text('副账户'), findsNWidgets(2));
    final slotCards = [
      for (var index = 0; index < 3; index++)
        tester.widget<Material>(cardFor(slot(index))),
    ];
    expect(slotCards.toSet(), hasLength(3));
    expect(find.widgetWithText(TextButton, '绑定'), findsNWidgets(2));
    expect(find.text('更换'), findsNothing);
    expect(bindingArrow(0), findsOneWidget);
    for (var index = 0; index < 3; index++) {
      expect(
        find.descendant(
          of: slot(index),
          matching: find.byIcon(
            index == 0 ? Icons.verified_user_outlined : Icons.shield_outlined,
          ),
        ),
        findsOneWidget,
      );
      final arrow = bindingArrow(index);
      expect(arrow, findsOneWidget);
      expectBindingActionAtRight(tester, index);
      expect(
        tester.widget<Icon>(arrow).size,
        overviewArrowSize,
      );
    }
    final address = boundAddress(_mainAccount);
    expectBoundAddressSpacing(tester, 0, address);
    expect(tester.widget<Text>(address).semanticsLabel, _mainAccount);

    await closeBindings(tester);
    service.state = MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: cid,
      accounts: [_mainAccount, _nextAccount, '0x${'33' * 32}'],
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    await openBindings(tester);
    expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
    expect(find.text('更换'), findsNothing);
    final bound = [_mainAccount, _nextAccount, '0x${'33' * 32}'];
    for (var index = 0; index < bound.length; index++) {
      expect(boundAddress(bound[index]), findsOneWidget);
      expectBindingActionAtRight(tester, index);
      expectBoundAddressSpacing(tester, index, boundAddress(bound[index]));
    }
    await tester.tap(bindingArrow(2));
    await tester.pumpAndSettle();
    expect(find.text('选择更换方式'), findsOneWidget);
  });

  testWidgets('主副账户地址固定两侧间距，窄屏用六个点中间截断', (tester) async {
    const accounts = [
      'w5C95Qnc8wGT4gHpWvi1Dk2DKLiZj7qTw8d4GiJFjmfpqpC65',
      'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
      '0x0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    ];
    const state = MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: 'CN583-CTZN2-763721825-2026',
      accounts: accounts,
    );
    await pumpPage(tester, state, surfaceSize: const Size(800, 600));
    await openBindings(tester);
    for (var index = 0; index < accounts.length; index++) {
      expectBindingActionAtRight(tester, index);
      expectBoundAddressSpacing(tester, index, boundAddress(accounts[index]));
    }
    final widerTails = <String>[];
    for (final account in accounts) {
      final visible = tester.widget<Text>(boundAddress(account)).data!;
      final parts = visible.split('......');
      if (parts.length == 2) expect(parts.first.length, 8);
      widerTails.add(parts.last);
    }

    for (final (width, scale) in [(430.0, 1.0), (375.0, 1.0), (320.0, 1.5)]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(
        tester,
        state,
        surfaceSize: Size(width, 640),
        textScale: scale,
      );
      final subtitleStyle = tester
          .widget<Text>(visibleCid(state.cidNumber!))
          .style!;
      await openBindings(tester);
      for (var index = 0; index < accounts.length; index++) {
        expectBindingActionAtRight(tester, index);
        final account = accounts[index];
        final address = boundAddress(account);
        final text = tester.widget<Text>(address);
        final visible = text.data!;
        final parts = visible.split('......');
        expect(text.style?.fontSize, subtitleStyle.fontSize);
        expect(text.style?.color, subtitleStyle.color);
        expect(parts, hasLength(2));
        expect(parts.every((part) => part.isNotEmpty), isTrue);
        expect(account.startsWith(parts.first), isTrue);
        expect(account.endsWith(parts.last), isTrue);
        expect(
          parts.first.length,
          min(8, (parts.first.length + parts.last.length) ~/ 2),
        );
        expect(parts.last.length, lessThan(widerTails[index].length));

        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: address, matching: find.byType(RichText)),
        );
        final tail = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: visible.length - parts.last.length,
            extentOffset: visible.length,
          ),
        );
        expect(tail, isNotEmpty);
        expect(tail.last.right, lessThanOrEqualTo(paragraph.size.width + 0.5));
        expect(paragraph.didExceedMaxLines, isFalse);

        expectBoundAddressSpacing(tester, index, address);
        final paintedTailEnd = paragraph.localToGlobal(
          Offset(tail.last.right, tail.last.top),
        );
        expect(paintedTailEnd.dx, closeTo(tester.getTopRight(address).dx, 0.5));
      }
    }
  });

  testWidgets('任一副账户的绑定按钮仍连续选择两个账户并只提交一次', (tester) async {
    final service = _BindBackupsPageService();
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();

    await openBindings(tester);
    await tester.tap(find.descendant(of: slot(2), matching: find.text('绑定')));
    await tester.pumpAndSettle();
    expect(find.text('选择副账户 2'), findsOneWidget);
    await tester.tap(find.text('测试冷账户二'));
    await tester.pumpAndSettle();
    expect(find.text('选择副账户 3'), findsOneWidget);
    expect(find.text('测试冷账户二'), findsNothing);
    expect(service.calls, 0);
    await tester.tap(find.text('测试冷账户三'));
    await tester.pumpAndSettle();

    expect(service.calls, 1);
    expect(service.bound, [_nextAccount, _BindBackupsPageService.thirdAccount]);
    expect(find.text('绑定完成'), findsOneWidget);
    expect(find.text('绑定'), findsNothing);
    expect(find.text('更换'), findsNothing);
    for (var index = 0; index < 3; index++) {
      expect(bindingArrow(index), findsOneWidget);
    }
  });

  for (final cancel in [true, false]) {
    testWidgets(cancel ? '单签后退出双签页不提交' : '第二个账户签名后只提交一次', (tester) async {
      const cid = 'CN583-CTZN2-763721825-2026';
      final accounts = [_mainAccount, _nextAccount, '0x${'33' * 32}'];
      final target = '0x${'44' * 32}';
      final service = _DualRebindPageService(
        MyIdState(tier: MyIdTier.visitor, cidNumber: cid, accounts: accounts),
      );
      final network = testCitizenNetwork;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: network,
          child: TestLanguageApp(home: MyIdPage(myIdService: service)),
        ),
      );
      await tester.pumpAndSettle();
      await openBindings(tester);
      await tester.tap(
        boundAddress(citizenCc58FromAccountId(network, _mainAccount)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('双签更换'));
      await tester.pumpAndSettle();
      expect(find.text('新地址'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        citizenCc58FromAccountId(network, target),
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

  testWidgets('用户身份首行只在箭头左侧显示当前身份的胶囊', (tester) async {
    final samples = [
      (
        const MyIdState(
          tier: MyIdTier.visitor,
          cidNumber: 'CN583-CTZN2-763721825-2026',
          realNameIdentity: true,
        ),
        IdentityBadgeKind.anonymousCitizen,
      ),
      (
        const MyIdState(
          tier: MyIdTier.visitor,
          cidNumber: 'CN000-NATP1-000000001-2026',
          realNameIdentity: true,
        ),
        IdentityBadgeKind.anonymousResident,
      ),
      (
        const MyIdState(tier: MyIdTier.voting, cidNumber: 'CID-0715', realNameIdentity: true),
        IdentityBadgeKind.votingCitizen,
      ),
      (
        const MyIdState(tier: MyIdTier.candidate, cidNumber: 'CID-0715', realNameIdentity: true),
        IdentityBadgeKind.candidateCitizen,
      ),
    ];
    for (final (state, kind) in samples) {
      final realName = !state.isCitizen;
      const color = AppTheme.identityBadgeWithoutMembership;
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(tester, state, surfaceSize: const Size(375, 812));
      final badge = inOverview(find.byType(IdentityBadge));
      expect(badge, findsOneWidget);
      expect(tester.widget<IdentityBadge>(badge).style.color, color);
      expect(tester.widget<IdentityBadge>(badge).style.kind, kind);
      final glyph = find.descendant(
        of: badge,
        matching: kind == IdentityBadgeKind.anonymousCitizen
            ? find.byWidgetPredicate(
                (widget) => widget is CustomPaint && widget.size != Size.zero,
              )
            : find.byType(SvgPicture),
      );
      final fraction = switch (kind) {
        IdentityBadgeKind.anonymousCitizen => 0.34,
        IdentityBadgeKind.anonymousResident ||
        IdentityBadgeKind.votingCitizen => 0.60,
        IdentityBadgeKind.candidateCitizen => 0.64,
      };
      expect(
        tester.getSize(glyph).width,
        closeTo(tester.getSize(badge).width * fraction, 0.01),
      );
      final frame = find.ancestor(
        of: badge,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).color ==
                  color.withAlpha(20),
        ),
      );
      expect(frame, findsOneWidget);
      expect(
        (tester.widget<Container>(frame).decoration! as BoxDecoration)
            .borderRadius,
        BorderRadius.circular(AppLayout.scaledValue(8)),
      );
      expect(
        tester.getSize(frame).width,
        greaterThan(tester.getSize(badge).width),
      );
      expect(visibleCid(state.cidNumber!), findsOneWidget);
      expect(inOverview(find.text('公民')), findsNothing);
      expect(inOverview(find.text('居民')), findsNothing);
      final arrow = inOverview(find.byIcon(Icons.chevron_right));
      for (final item in IdentityBadgeKind.values) {
        expect(
          inOverview(identityTag(item, realName: realName)),
          item == kind ? findsOneWidget : findsNothing,
        );
      }
      expectIdentityCapsule(tester, kind, realName: realName);
      expect(inOverview(find.text('实名')), realName ? findsOneWidget : findsNothing);
      final rect = tester.getRect(inOverview(identityTag(kind, realName: realName)));
      expect(
        rect.left,
        greaterThan(tester.getTopRight(inOverview(find.text('用户身份'))).dx),
      );
      final cardCenter = tester.getCenter(overview).dy;
      expect(rect.center.dy, closeTo(cardCenter, 0.5));
      expect(tester.getCenter(arrow).dy, closeTo(cardCenter, 0.5));
      expect(
        tester.getTopLeft(arrow).dx - rect.right,
        closeTo(AppLayout.scaledValue(4), 0.1),
      );
      expect(
        tester.getCenter(visibleCid(state.cidNumber!)).dy,
        greaterThan(cardCenter),
      );
      expect(
        tester.getSize(overview).height,
        greaterThanOrEqualTo(AppLayout.scaledValue(60)),
      );
      final shape =
          tester.widget<Material>(cardFor(overview)).shape!
              as RoundedRectangleBorder;
      expect(
        shape.borderRadius,
        BorderRadius.circular(AppLayout.scaledValue(AppTheme.radiusMd)),
      );
    }
  });

  testWidgets('身份徽章离线读取同一身份和钱包的会员档位', (tester) async {
    const cid = 'CN583-CTZN2-763721825-2026';
    const user = ServiceUserIdentity(
      cidNumber: cid,
      chainId: 'fixture-chain',
      genesisHash: '0x1111111111111111111111111111111111111111111111111111111111111111',
    );
    const foreign = ServiceUserIdentity(
      cidNumber: cid,
      chainId: 'fixture-chain',
      genesisHash: '0x2222222222222222222222222222222222222222222222222222222222222222',
    );
    final current = _PageCurrentUser()..identity = user;
    final otherWallet = '0x${'22' * 32}';
    final expiredWallet = '0x${'33' * 32}';
    String key(ServiceUserIdentity identity, String account) =>
        'member.display.${jsonEncode([identity.toJson(), account])}';
    String membership(String level, {bool expired = false}) => jsonEncode({
      'active': true,
      'paid_until': DateTime.now().millisecondsSinceEpoch + (expired ? -10000 : 60000),
      'level': level,
      'charge_at': 0,
      'plans': resourceAuthorizationFixture()['plans'],
    });
    SharedPreferences.setMockInitialValues({
      key(user, current.selectedAccountId): membership('freedom'),
      key(user, otherWallet): membership('democracy'),
      key(foreign, otherWallet): membership('spark'),
      key(foreign, expiredWallet): membership('spark', expired: true),
    });
    final service = _FakeMyIdService(
      const MyIdState(tier: MyIdTier.visitor, cidNumber: cid),
    );
    await tester.pumpWidget(
      Provider<CurrentUserContext>.value(
        value: current,
        child: TestLanguageApp(home: MyIdPage(myIdService: service)),
      ),
    );
    await tester.pumpAndSettle();

    IdentityBadge badge() =>
        tester.widget<IdentityBadge>(inOverview(find.byType(IdentityBadge)));
    expect(badge().style.kind, IdentityBadgeKind.anonymousCitizen);
    expect(badge().style.color, AppTheme.primary);
    expect(badge().style.memberLevel, 'freedom');
    expect(badge().tooltip, '匿名公民 · 自由会员');

    current.selectedAccountId = otherWallet;
    IdentityBadgeSnapshotStore.revision.value++;
    await tester.pumpAndSettle();
    expect(badge().style.color, AppTheme.identityVoting);
    expect(badge().style.memberLevel, 'democracy');

    current.identity = foreign;
    IdentityBadgeSnapshotStore.revision.value++;
    await tester.pumpAndSettle();
    expect(badge().style.color, AppTheme.identityCandidate);
    expect(badge().style.memberLevel, 'spark');

    current.selectedAccountId = expiredWallet;
    IdentityBadgeSnapshotStore.revision.value++;
    await tester.pumpAndSettle();
    expect(badge().style.kind, IdentityBadgeKind.anonymousCitizen);
    expect(badge().style.color, AppTheme.identityBadgeWithoutMembership);
    expect(badge().style.memberLevel, isNull);
    expect(service.refreshes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('身份介绍四张卡片，居民和公民同排展示匿名与实名', (tester) async {
    await pumpPage(tester, _votingState, surfaceSize: const Size(375, 812));
    await tester.tap(overview);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, '身份介绍'), findsOneWidget);
    final badges = tester.widgetList<IdentityBadge>(find.byType(IdentityBadge));
    const kinds = [
      IdentityBadgeKind.anonymousResident,
      IdentityBadgeKind.anonymousCitizen,
      IdentityBadgeKind.votingCitizen,
      IdentityBadgeKind.candidateCitizen,
    ];
    expect(badges.map((badge) => badge.style.kind), kinds);
    expect(
      badges.map((badge) => badge.style.color),
      everyElement(AppTheme.identityBadgeWithoutMembership),
    );
    expect(find.text('居民'), findsOneWidget);
    expect(find.text('公民'), findsNWidgets(3));
    expect(find.text('匿名'), findsNWidgets(2));
    expect(find.text('实名'), findsNWidgets(2));
    expect(find.text('投票'), findsOneWidget);
    expect(find.text('竞选'), findsOneWidget);
    const descriptions = [
      '注册身份CID号为居民类型的用户，通过绑定钱包账户管理身份，可以永久保持匿名，也可以前往身份注册局线下办理实名认证。无论是否实名，居民均无法升级为投票或竞选公民身份。',
      '注册身份CID号为公民类型的用户，通过绑定钱包账户管理身份，可以保持匿名，也可以前往身份注册局线下办理实名认证。符合条件的实名公民可申请升级为投票或竞选公民身份。',
      '投票公民身份必须登记居住选区，必须上链居住选区、身份状态、身份有效期，符合身份、选区和提案投票资格条件的，可参与投票。',
      '竞选公民身份在投票公民身份的基础上增加登记并上链公民姓名、性别、出生日期和出生地，符合相应资格的，可参与投票或竞选公职人员。',
    ];
    const capsuleLabels = [
      ['匿名', '实名'],
      ['匿名', '实名'],
      ['投票'],
      ['竞选'],
    ];
    final positions = [
      for (final value in descriptions) tester.getTopLeft(find.text(value)).dy,
    ];
    for (final (index, value) in descriptions.indexed) {
      final card = cardFor(find.text(value));
      final kind = kinds[index];
      expect(
        find.descendant(of: card, matching: find.text(index == 0 ? '居民' : '公民')),
        findsOneWidget,
      );
      for (final label in capsuleLabels[index]) {
        final realName = label == '实名';
        final tag = find.descendant(
          of: card,
          matching: identityTag(kind, realName: realName),
        );
        expect(find.descendant(of: tag, matching: find.text(label)), findsOneWidget);
        expectIdentityCapsule(
          tester,
          kind,
          realName: realName,
          color: label == '匿名' ? AppTheme.textSecondary : AppTheme.primary,
        );
      }
      if (capsuleLabels[index].length == 2) {
        final anonymous = tester.getRect(identityTag(kind));
        final realName = tester.getRect(identityTag(kind, realName: true));
        expect(realName.left, greaterThan(anonymous.right));
        expect(realName.center.dy, closeTo(anonymous.center.dy, 0.1));
      }
      expect(
        tester.getSize(card).height,
        greaterThan(AppLayout.scaledValue(80)),
      );
    }
    expect(positions, orderedEquals(positions.toList()..sort()));
    final last = find.text(descriptions.last);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(visibleCid(_votingState.cidNumber!), findsOneWidget);
    expect(find.text('更换'), findsNothing);
    await openBindings(tester);
    expect(bindingArrow(0), findsOneWidget);
  });

  testWidgets('身份介绍在横屏放大字体时保留双胶囊与可滚动文案', (tester) async {
    await pumpPage(
      tester,
      _votingState,
      surfaceSize: const Size(667, 375),
      textScale: 2,
    );
    await tester.tap(overview);
    await tester.pumpAndSettle();
    for (final kind in [
      IdentityBadgeKind.anonymousResident,
      IdentityBadgeKind.anonymousCitizen,
    ]) {
      final anonymous = tester.getRect(identityTag(kind));
      final realName = tester.getRect(identityTag(kind, realName: true));
      expect(realName.left, greaterThan(anonymous.right));
      expect(realName.center.dy, closeTo(anonymous.center.dy, 0.1));
    }
    final candidate = identityTag(IdentityBadgeKind.candidateCitizen);
    await tester.ensureVisible(candidate);
    await tester.pumpAndSettle();
    expect(candidate.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('七行按身份显示值，卡片加高收圆角，图标边框与图标同色', (tester) async {
    const fields = [
      ('residence', '居住选区', '中枢省 · 固市 · 和平镇'),
      ('status', '身份状态', '正常'),
      ('validity', '身份有效期', '2026年07月15日 至\n2036年07月14日 止'),
      ('name', '公民姓名', '张三'),
      ('sex', '性别', '男'),
      ('birth-date', '出生日期', '1992年05月18日'),
      ('birth-place', '出生地', '中枢省 · 固市 · 和平镇'),
    ];
    for (final (state, visible) in [
      (
        const MyIdState(
          tier: MyIdTier.visitor,
          cidNumber: 'CN583-CTZN2-763721825-2026',
        ),
        0,
      ),
      (_votingState, 3),
      (_candidateState, 7),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(tester, state, surfaceSize: const Size(390, 1100));
      double iconGap(Finder icon, Finder label) =>
          tester.getTopLeft(label).dx - tester.getTopRight(icon).dx;
      final residence = detail('residence');
      final fieldGap = iconGap(
        find.descendant(of: residence, matching: find.byType(Icon)),
        find.descendant(of: residence, matching: find.text('居住选区')),
      );
      expect(
        iconGap(
          inOverview(find.byType(IdentityBadge)),
          inOverview(find.text('用户身份')),
        ),
        closeTo(fieldGap, 0.01),
      );
      await openBindings(tester);
      for (var index = 0; index < 3; index++) {
        final row = slot(index);
        expect(
          iconGap(
            find.descendant(
              of: row,
              matching: find.byIcon(
                index == 0 ? Icons.verified_user_outlined : Icons.shield_outlined,
              ),
            ),
            find.descendant(
              of: row,
              matching: find.text(index == 0 ? '主账户' : '副账户'),
            ),
          ),
          closeTo(fieldGap, 0.01),
        );
      }
      await closeBindings(tester);
      final arrow = find.descendant(
        of: find.byKey(const ValueKey('identity-account-bindings')),
        matching: find.byIcon(Icons.chevron_right),
      );
      final arrowBox = tester.getRect(arrow);
      final arrowRight = arrowBox.left + arrowBox.width * 15.984375 / 24;
      for (var index = 0; index < fields.length; index++) {
        final (key, title, value) = fields[index];
        final row = detail(key);
        expect(
          find.descendant(of: row, matching: find.text(title)),
          findsOneWidget,
        );
        final valueText = find.descendant(of: row, matching: find.text(value));
        expect(valueText, index < visible ? findsOneWidget : findsNothing);
        if (index < visible) {
          final paragraph = tester.renderObject<RenderParagraph>(valueText);
          final textBoxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: value.length),
          );
          final right = textBoxes
              .map((box) => box.right)
              .reduce((a, b) => a > b ? a : b);
          expect(
            paragraph.localToGlobal(Offset(right, 0)).dx,
            closeTo(arrowRight, 0.25),
            reason: key,
          );
        }
        final card = cardFor(row);
        if (key == 'validity') {
          expect(
            tester.getSize(card).height,
            closeTo(AppLayout.scaledValue(60), 0.01),
          );
        }
        expect(
          tester.getSize(card).height,
          greaterThanOrEqualTo(AppLayout.scaledValue(60)),
        );
        expect(
          (tester.widget<Material>(card).shape! as RoundedRectangleBorder)
              .borderRadius,
          BorderRadius.circular(AppLayout.scaledValue(AppTheme.radiusMd)),
        );
        final icon = find.descendant(of: row, matching: find.byType(Icon));
        expect(
          iconGap(icon, find.descendant(of: row, matching: find.text(title))),
          closeTo(fieldGap, 0.01),
        );
        if (key == 'name') {
          expect(tester.widget<Icon>(icon).icon, Icons.person_outline_rounded);
        }
        if (key == 'sex') {
          expect(tester.widget<Icon>(icon).icon, Icons.wc_outlined);
        }
        expect(
          tester.widget<Icon>(icon).color,
          index < 3 ? AppTheme.identityVoting : AppTheme.identityCandidate,
        );
        final tile = find.descendant(of: row, matching: find.byType(Container));
        expect(
          (tester.widget<Container>(tile).decoration! as BoxDecoration).border,
          Border.all(
            color:
                (index < 3
                        ? AppTheme.identityVoting
                        : AppTheme.identityCandidate)
                    .withAlpha(128),
          ),
        );
      }
      expect(find.byIcon(Icons.fact_check_outlined), findsOneWidget);
    }
  });

  testWidgets('身份未知或读取失败只显示灰色人像，不显示旧身份或操作按钮', (tester) async {
    for (final status in [MyIdStatus.unknown, MyIdStatus.queryFailed]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(
        tester,
        MyIdState(
          tier: MyIdTier.candidate,
          cidNumber: 'CID-STALE',
          status: status,
          accounts: [_mainAccount],
          familyName: '不应显示',
        ),
      );
      expect(inOverview(find.byType(IdentityBadge)), findsNothing);
      for (final kind in IdentityBadgeKind.values) {
        expect(inOverview(identityTag(kind)), findsNothing);
      }
      final placeholder = inOverview(find.byIcon(Icons.person_outline_rounded));
      expect(placeholder, findsOneWidget);
      expect(tester.widget<Icon>(placeholder).color, AppTheme.textSecondary);
      expect(visibleCid('CID-STALE'), findsNothing);
      expect(find.text('不应显示'), findsNothing);
      expect(find.text('访客'), findsNothing);
      expect(find.widgetWithText(TextButton, '更换'), findsNothing);
      expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
      expect(find.widgetWithText(TextButton, '注册'), findsNothing);
      expect(find.text('核对身份'), findsNothing);
    }
  });

  testWidgets('过期和吊销保留身份档位，显示对应状态', (tester) async {
    for (final (status, text) in [
      (MyIdStatus.expired, '已过期'),
      (MyIdStatus.revoked, '已吊销'),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpPage(
        tester,
        MyIdState(
          tier: MyIdTier.voting,
          status: status,
          cidNumber: 'CID-2026-0715',
        ),
      );
      expect(inOverview(find.text('投票')), findsOneWidget);
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('窄屏和长字段不会产生布局溢出', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.candidate,
        status: MyIdStatus.normal,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        cidNumber: 'CID-VERY-LONG-2026-0715-EXAMPLE',
        accounts: [_mainAccount],
        residenceDistrict: '中枢省 · 很长的城市名称 · 很长的乡镇名称',
        passportValidFrom: '2026-07-15',
        passportValidUntil: '2036-07-14',
        familyName: '这是一个用于验证窄屏自动换行的较长公民',
        givenName: '姓名',
        citizenSexLabel: '男',
        birthDistrict: '中枢省 · 很长的出生城市名称 · 很长的出生乡镇名称',
        citizenBirthDate: '1992-05-18',
      ),
      surfaceSize: const Size(320, 640),
      textScale: 1.5,
    );

    expect(tester.takeException(), isNull);
    final arrow = inOverview(find.byIcon(Icons.chevron_right));
    final capsule = inOverview(identityTag(IdentityBadgeKind.candidateCitizen));
    expect(capsule, findsOneWidget);
    final cardCenter = tester.getCenter(overview).dy;
    expect(tester.getCenter(capsule).dy, closeTo(cardCenter, 0.5));
    expect(tester.getCenter(arrow).dy, closeTo(cardCenter, 0.5));
    expect(
      tester.getTopRight(capsule).dx,
      lessThan(tester.getTopLeft(arrow).dx),
    );
    await tester.tap(overview);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '身份介绍'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
    await chooseRegistrationBackups(
      tester,
      mainId: registrationContext().accountId,
    );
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
    await chooseRegistrationBackups(
      tester,
      mainId: registrationContext().accountId,
    );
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
    await chooseRegistrationBackups(
      tester,
      mainId: registrationContext().accountId,
    );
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

  testWidgets('纯访客保留注册入口，绑定组只显示三个槽位', (tester) async {
    await pumpPage(tester, const MyIdState(tier: MyIdTier.visitor));
    expect(find.widgetWithText(TextButton, '注册'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '更换'), findsNothing);
    expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
    expect(inOverview(find.text('访客')), findsOneWidget);
    expect(
      inOverview(find.byIcon(Icons.person_outline_rounded)),
      findsOneWidget,
    );
    expect(inOverview(find.byType(IdentityBadge)), findsNothing);
    expect(inOverview(find.text('匿名')), findsOneWidget);
    expect(inOverview(find.textContaining('CID ')), findsNothing);
    expect(find.text('账户绑定'), findsOneWidget);
    await openBindings(tester);
    expect(find.text('主账户'), findsOneWidget);
    expect(find.text('副账户'), findsNWidgets(2));
  });

  testWidgets('投票身份的已绑定行显示地址和箭头', (tester) async {
    await pumpPage(tester, _votingState);
    expect(find.text('更换'), findsNothing);
    await openBindings(tester);
    expect(bindingArrow(0), findsOneWidget);
    expect(find.widgetWithText(TextButton, '注册'), findsNothing);
  });

  testWidgets('已注册居民未核对绑定名单时保留三个槽位，不允许操作', (tester) async {
    await pumpPage(
      tester,
      const MyIdState(
        tier: MyIdTier.visitor,
        cidNumber: 'CN000-NATP1-000000001-2026',
      ),
      surfaceSize: const Size(390, 844),
    );
    final badge = tester.widget<IdentityBadge>(
      inOverview(find.byType(IdentityBadge)),
    );
    expect(badge.style.kind, IdentityBadgeKind.anonymousResident);
    await openBindings(tester);
    expect(find.text('主账户'), findsOneWidget);
    expect(find.text('副账户'), findsNWidgets(2));
    expect(find.widgetWithText(TextButton, '绑定'), findsNothing);
    expect(find.widgetWithText(TextButton, '更换'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换CID同时更新胶囊及绑定地址，未知状态不冒充访客', (tester) async {
    final service = _FakeMyIdService(
      const MyIdState(
        tier: MyIdTier.visitor,
        cidNumber: 'CN000-CTZN1-000000001-2026',
        realNameIdentity: false,
        votingAccountId: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
        accounts: [_mainAccount],
      ),
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    final badge = inOverview(find.byType(IdentityBadge));
    expect(
      tester.widget<IdentityBadge>(badge).style.kind,
      IdentityBadgeKind.anonymousCitizen,
    );
    final citizen = inOverview(identityTag(IdentityBadgeKind.anonymousCitizen));
    final resident = inOverview(
      identityTag(IdentityBadgeKind.anonymousResident),
    );
    expect(citizen, findsOneWidget);
    expectIdentityCapsule(tester, IdentityBadgeKind.anonymousCitizen, color: AppTheme.textSecondary);
    expect(resident, findsNothing);
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: 'CN000-NATP1-000000002-2026',
      realNameIdentity: false,
      votingAccountId: '12345678ABCDEFGHIJKLabcdefghijkl',
      accounts: [_nextAccount],
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(
      tester.widget<IdentityBadge>(badge).style.kind,
      IdentityBadgeKind.anonymousResident,
    );
    expect(citizen, findsNothing);
    expect(resident, findsOneWidget);
    await openBindings(tester);
    expect(boundAddress(_nextAccount), findsOneWidget);
    expect(boundAddress(_mainAccount), findsNothing);
    await closeBindings(tester);
    service.state = const MyIdState(
      tier: MyIdTier.visitor,
      status: MyIdStatus.unknown,
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(inOverview(find.text('访客')), findsNothing);
    expect(
      tester.widget<IdentityBadge>(badge).style.kind,
      IdentityBadgeKind.anonymousResident,
    );
    expect(resident, findsOneWidget);
    await openBindings(tester);
    expect(boundAddress(_nextAccount), findsOneWidget);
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

  testWidgets('缺少 CID 时身份胶囊仍保留原来的位置', (tester) async {
    const cid = 'CN000-CTZN1-000000001-2026';
    final service = _FakeMyIdService(
      const MyIdState(tier: MyIdTier.visitor, cidNumber: cid, realNameIdentity: false),
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    final capsule = inOverview(
      find.byKey(const ValueKey('identity-tag-anonymousCitizen')),
    );
    final initial = tester.getTopLeft(capsule);
    expect(visibleCid(cid), findsOneWidget);

    service.state = const MyIdState(tier: MyIdTier.visitor);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    final withoutCid = tester.getTopLeft(capsule);
    expect(visibleCid(cid), findsNothing);
    expect(withoutCid.dx, closeTo(initial.dx, 0.1));
    expect(withoutCid.dy, closeTo(initial.dy, 0.1));
  });

  testWidgets('身份副标题只显示短号并与用户身份标题左对齐', (tester) async {
    const cid = 'CN000-CTZN1-000000001-2026';
    await pumpPage(
      tester,
      const MyIdState(tier: MyIdTier.visitor, cidNumber: cid),
    );
    final number = visibleCid(cid);
    final subtitle = tester.widget<Text>(number);
    expect(subtitle.data, 'CN000-CTZN1-000000001');
    expect(inOverview(find.textContaining('CID ')), findsNothing);
    expect(subtitle.textAlign, TextAlign.start);
    expect(
      tester.getTopLeft(number).dx,
      closeTo(tester.getTopLeft(inOverview(find.text('用户身份'))).dx, 0.01),
    );
    expect(subtitle.maxLines, 1);
    expect(subtitle.style?.fontSize, AppLayout.scaledValue(12));
    expect(subtitle.style?.color, AppTheme.textTertiary);
  });

  testWidgets('打开只读本地，主动刷新失败保留已显示公民号', (tester) async {
    final service = _FakeMyIdService(_votingState);
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    expect(service.localReads, 1);
    expect(service.refreshes, 0);
    expect(service.recoveryRefreshes, 0);
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 1);
    expect(service.recoveryRefreshes, 1);
    expect(visibleCid('CID-2026-0715'), findsOneWidget);
    service.refreshFails = true;
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(service.refreshes, 2);
    expect(visibleCid('CID-2026-0715'), findsOneWidget);
    await openBindings(tester);
    expect(boundAddress(_mainAccount), findsOneWidget);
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
    expect(service.refreshes, 0);
    expect(visibleCid(_votingState.cidNumber!), findsOneWidget);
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
    expect(visibleCid('CID-NEW'), findsOneWidget);
    expect(visibleCid(_votingState.cidNumber!), findsNothing);
    expect(service.refreshes, 0);
  });

  testWidgets('打开只读本地，下拉只查服务端用户，断网保留CID，零链解析', (tester) async {
    final resolver = _FakeIdentityResolver(null);
    final sessions = _IdentityPageSession();
    final current = _PageCurrentUser()..selectedAccountId = _validAccountId;
    final wallet = _FakeWalletManager((await current.resolve())!.account);
    final service = MyIdService(
      getWalletState: wallet.getWalletState,
      accountSecurity: wallet,
      currentUserContext: current,
      identityResolver: resolver,
      sessionProvider: sessions,
      badgeSnapshotStore: _EmptyIdentityPageCache(),
      onChatBindingChanged: (_, {required existingOnly}) async {
        fail('身份查看不能更新聊天绑定');
      },
    );
    await tester.pumpWidget(
      TestLanguageApp(home: MyIdPage(myIdService: service)),
    );
    await tester.pumpAndSettle();
    final cid = find.text(formatIdentityCidText(_IdentityPageSession.cid));
    expect(cid, findsNothing);
    expect(sessions.reads, isEmpty);

    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    expect(boundAddress(_validAccountId), findsNothing);
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(cid, findsOneWidget);
    await openBindings(tester);
    for (final (index, account) in _IdentityPageSession.walletAccounts.indexed) {
      expect(
        find.descendant(of: slot(index), matching: boundAddress(account)),
        findsOneWidget,
      );
    }
    await closeBindings(tester);
    sessions.offline = true;
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(cid, findsOneWidget);
    await openBindings(tester);
    expect(boundAddress(_validAccountId), findsOneWidget);
    expect(sessions.reads, [true, true]);
    expect(resolver.reads, 0);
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
  Future<Future<void> Function()> registrationGuard(
    String accountId, {
    List<String> backups = const [],
  }) async => () async {
    expect(accountId, registrationContext().accountId);
  };
  @override
  Future<FinalizedRegistration?> readRegistrationIdentity(
    String accountId, {
    List<String> backups = const [],
  }) async => null;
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
  int recoveryRefreshes = 0;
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
  Future<MyIdState> recoverState() {
    recoveryRefreshes++;
    return refreshState();
  }

  @override
  Future<MyIdState> refreshFinalizedState() => refreshState();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 页面只核对本机账户，快照广播不能吞掉同账户失败，也不能触发链解析。 / The page only checks the local account. The snapshot broadcast cannot swallow the same account failure, nor can it trigger chain parsing.
class _PageCurrentUser implements CurrentUserContext {
  String selectedAccountId = '0x${'11' * 32}';
  ServiceUserIdentity? identity;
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
    binding: switch (identity) {
      final user? => IdentityBinding(
        cidNumber: user.cidNumber,
        chainId: user.chainId,
        genesisHash: user.genesisHash,
        accountId: selectedAccountId,
      ),
      null => null,
    },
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

class _BindBackupsPageService extends _FakeMyIdService {
  _BindBackupsPageService()
    : super(
        const MyIdState(
          tier: MyIdTier.visitor,
          cidNumber: cid,
          accounts: [_mainAccount],
        ),
      );

  static const cid = 'CN583-CTZN2-763721825-2026';
  static const thirdAccount =
      '0x3333333333333333333333333333333333333333333333333333333333333333';
  int calls = 0;
  List<String>? bound;

  @override
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() async => [
    for (final (index, account, name) in [
      (2, _nextAccount, '测试冷账户二'),
      (3, thirdAccount, '测试冷账户三'),
    ])
      CitizenWalletStateAccount(
        signMode: CitizenWalletSignMode.cold,
        walletIndex: index,
        accountIndex: 0,
        accountId: account,
        cc58Address: 'test-address-$index',
        name: name,
        createdAtMillis: BigInt.zero,
        isDefault: false,
      ),
  ];

  @override
  Future<void> bindBackupsTo(
    BuildContext context,
    String cid,
    List<String> backups, {
    ValueChanged<String>? onProgress,
  }) async {
    expect(cid, _BindBackupsPageService.cid);
    calls++;
    bound = backups;
    state = MyIdState(
      tier: MyIdTier.visitor,
      cidNumber: cid,
      accounts: [_mainAccount, ...backups],
    );
  }
}

class _DualRebindPageService extends _FakeMyIdService {
  _DualRebindPageService(super.state);

  String? firstSigner;
  String? target;
  int submissions = 0;

  @override
  Future<
    ({
      SelfRebindAuthorizationContext binding,
      String submitter,
      Uint8List signature,
    })
  >
  authorizeDualRebind(
    BuildContext context,
    String cid,
    int slot,
    String address,
    String signer, {
    ValueChanged<String>? onProgress,
  }) async {
    expect(cid, state.cidNumber);
    expect(slot, 0);
    firstSigner = signer;
    return (
      binding: SelfRebindAuthorizationContext(
        genesisHash: Uint8List(32),
        currentAccountId: state.accounts.first,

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
    ({
      SelfRebindAuthorizationContext binding,
      String submitter,
      Uint8List signature,
    })
    proof, {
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

void suite81() {
  group('身份内芯与会员底色', () {
    const residentCid = 'CN000-NATP1-000000001-2026';
    const citizenCid = 'CN000-CTZN1-000000001-2026';

    test('三款徽章 SVG 能通过 App 的矢量加载器解码', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      for (final asset in ['person-private.svg', 'voteinfo.svg', 'star.svg']) {
        final picture = await vg.loadPicture(
          SvgAssetLoader('packages/citizen_assets/icons/$asset'),
          null,
        );
        expect(picture.size.isEmpty, isFalse);
        picture.picture.dispose();
      }
    });

    test('四种身份与会员档位独立组合', () {
      for (final (cid, tier, kind) in [
        (residentCid, 'visitor', IdentityBadgeKind.anonymousResident),
        (citizenCid, 'visitor', IdentityBadgeKind.anonymousCitizen),
        (citizenCid, 'voting', IdentityBadgeKind.votingCitizen),
        (citizenCid, 'candidate', IdentityBadgeKind.candidateCitizen),
      ]) {
        for (final (level, color) in [
          (null, AppTheme.identityBadgeWithoutMembership),
          ('freedom', AppTheme.primary),
          ('democracy', AppTheme.identityVoting),
          ('spark', AppTheme.identityCandidate),
        ]) {
          final style = identityBadgeStyle(
            cidNumber: cid,
            cidLevel: tier,
            memberLevel: level,
            membergateActive: level != null,
          )!;
          expect(style.kind, kind);
          expect(style.color, color);
          expect(style.memberLevel, level);
        }
      }
    });

    test('未生效或未知档位显示青色并保留身份内芯', () {
      for (final (level, active) in [('spark', false), ('unknown', true)]) {
        final style = identityBadgeStyle(
          cidNumber: citizenCid,
          cidLevel: 'candidate',
          memberLevel: level,
          membergateActive: active,
        )!;
        expect(style.kind, IdentityBadgeKind.candidateCitizen);
        expect(style.color, AppTheme.identityBadgeWithoutMembership);
        expect(style.memberLevel, isNull);
      }
    });

    test('无注册身份不展示徽章，提示保留身份和会员档位', () {
      expect(
        identityBadgeStyle(
          cidLevel: 'visitor',
          memberLevel: 'freedom',
          membergateActive: true,
        ),
        isNull,
      );
      final style = identityBadgeStyle(
        cidNumber: residentCid,
        cidLevel: 'visitor',
        memberLevel: 'spark',
        membergateActive: true,
      )!;
      expect(identityBadgeLabel(style), '匿名居民 · 薪火会员');
      expect(
        identityBadgeLabel(
          const IdentityBadgeStyle(
            kind: IdentityBadgeKind.votingCitizen,
            color: AppTheme.identityBadgeWithoutMembership,
          ),
        ),
        '投票公民',
      );
    });
  });
}

// 验证CID生成、人验、注册流程及注册界面。 / Verify CID generation, human verification, registration process and registration interface.

void identityRegistrationTests() {
  group('cid_generator_golden_test', suite76);
  group('register_identity_flow_test', suite87);
  group('register_identity_sheet_test', suite88);
  group('registration_api_test', suite89);
  group('registration_coordinator_test', suite90);
  group('registration_page_test', suite91);
  group('registration_store_test', suite92);
}

// 以链端黄金向量验证人主体CID生成和年份范围。 / Use the chain-end gold vector to verify the generation of the human body CID and the year range.

void suite76() {
  // model B dev //0 账户公钥(与链端 golden `public_key` 逐字节一致)。 / Model B dev //0 account public key (consistent with the chain golden `public_key` by byte).
  const accountId =
      '0x2afba9278e30ccf6a6ceb3a8b6e336b70068f045c666f2e7f4f9cc5f47db8972';

  group('generateCitizenCid 金标 (硬门禁)', () {
    test('CTZN 2026 == 链端钉死金标 CN951-CTZN1-539598435-2026', () {
      final cid = generateCitizenCid(
        accountId: accountId,
        institution: 'CTZN',
        year: 2026,
      );
      expect(cid, 'CN951-CTZN1-539598435-2026');
    });

    test('CTZN 号形完整校验:CN 前缀 + R5 全数字 + N9 全数字 + 定长', () {
      final cid = generateCitizenCid(
        accountId: accountId,
        institution: 'CTZN',
        year: 2026,
      );
      // 总长 = R5(5)+'-'+seg2(5)+'-'+N9(9)+'-'+year(4) + 3 个连字符 = 26。 / Total length = R5(5)+'-'+seg2(5)+'-'+N9(9)+'-'+year(4) + 3 hyphens = 26.
      expect(cid.length, 26);
      final segments = cid.split('-');
      expect(segments, hasLength(4));
      final r5 = segments[0];
      expect(r5.substring(0, 2), 'CN');
      expect(RegExp(r'^[0-9]{3}$').hasMatch(r5.substring(2, 5)), isTrue);
      expect(RegExp(r'^[0-9]{9}$').hasMatch(segments[2]), isTrue);
      expect(segments[3], '2026');
    });

    test('NATP 同账户同年:CN 前缀 + segment2 = NATP+digit + 号形回环', () {
      final cid = generateCitizenCid(
        accountId: accountId,
        institution: 'NATP',
        year: 2026,
      );
      expect(cid.startsWith('CN'), isTrue);
      final segments = cid.split('-');
      expect(segments, hasLength(4));
      // segment2 = 'NATP' + 单个 digit(Profit 策略 ⇒ M1 是数字)。 / Segment2 = 'NATP' + single digit (Profit strategy ⇒ M1 is a number).
      expect(segments[1].substring(0, 4), 'NATP');
      expect(RegExp(r'^[0-9]$').hasMatch(segments[1].substring(4)), isTrue);
      // 整体格式 CN\d{3}-NATP\d-\d{9}-2026。 / Overall format CN\d{3}-NATP\d-\d{9}-2026.
      expect(
        RegExp(r'^CN[0-9]{3}-NATP[0-9]-[0-9]{9}-2026$').hasMatch(cid),
        isTrue,
      );
    });

    test('非人主体机构码与非法年份被拒', () {
      expect(
        () => generateCitizenCid(
          accountId: accountId,
          institution: 'SFGF',
          year: 2026,
        ),
        throwsArgumentError,
      );
      expect(
        () => generateCitizenCid(
          accountId: accountId,
          institution: 'CTZN',
          year: 202,
        ),
        throwsArgumentError,
      );
    });
  });
}

// 验证既有CID恢复、统一注册入口及明确取消和失败不重复授权。 / Verify the existing CID recovery, unified registration entrance, and clear cancellation and failure do not repeat authorization.

const _accountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';

/// 已注册:resolve 返回带链上闭环快照的身份。 / Registered: resolve returns the identity of the closed-loop snapshot on the chain.
class _RegisteredCache implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async => FinalizedIdentity(
    accountId: _accountId,
    accountAddress: 'cc58-demo',
    snapshot: CitizenIdentityChainSnapshot(
      cidNumber: 'CN220-CTZN2-100000001-2026',
      accountId: Uint8List.fromList(List.filled(32, 0x11)),

      votingIdentity: null,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 未注册:resolve 命中缓存但快照为空(链读结论=全账户未占号,回退账户0)。 / Unregistered: resolve hit the cache but the snapshot is empty (chain reading conclusion = the whole account is not occupied, roll back to account 0).
class _UnregisteredCache implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async => const FinalizedIdentity(
    accountId: _accountId,
    accountAddress: 'cc58-demo',
    snapshot: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 链读失败:fail-closed,绝不冒充"未注册"。 / Chain reading failure: fail-closed, never pretend to be "unregistered".
class _ThrowingCache implements FinalizedIdentityResolver {
  @override
  Future<FinalizedIdentity?> resolve() async => throw Exception('链读失败');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 注册流程 fake:余额充足,占号直接成功。与 myid_page_test 同款口径。 / Registration process fake: the balance is sufficient, and the account is directly successful. The same caliber as myid_page_test.
class _FlowService implements MyIdService {
  _FlowService({this.guardFailure, this.accountsPending});
  final Object? guardFailure;
  final Future<List<CitizenWalletStateAccount>>? accountsPending;
  int registerCalls = 0;
  int synchronizations = 0;
  @override
  Future<void> synchronizeIdentity(FinalizedIdentity identity) async {
    synchronizations++;
  }

  @override
  Future<List<CitizenWalletStateAccount>> listBindableAccounts() async =>
      accountsPending == null
      ? registrationTestAccounts(mainId: _accountId)
      : await accountsPending!;

  @override
  Future<({BigInt balanceFen, BigInt requiredFen})>
  fetchRegistrationAffordability(String bindAccountId) async =>
      (requiredFen: BigInt.from(121), balanceFen: BigInt.from(10000));

  @override
  Future<String> registerAnonymousCid({
    required BuildContext? context,
    required String institution,
    String? bindAccountId,
    List<String> backups = const [],
  }) async {
    registerCalls++;
    return 'CN220-CTZN2-100000009-2026';
  }

  @override
  Future<String> registrationChainScope() async => '0x${'22' * 32}';
  @override
  Future<Future<void> Function()> registrationGuard(
    String accountId, {
    List<String> backups = const [],
  }) async {
    if (guardFailure != null) throw guardFailure!;
    return () async {};
  }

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
        genesisHash: '0x${'22' * 32}',
        cidNumber: cid,

        accountId: accountId,
      ),
      chainId: 'fixture-chain',
      blockHash: '0x${'aa' * 32}',
    );
  }

  @override
  Future<FinalizedRegistration?> readRegistrationIdentity(
    String accountId, {
    List<String> backups = const [],
  }) async => null;
  @override
  Future<bool> canRetryRegistration(Map<String, dynamic>? checkpoint) async =>
      false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Widget测试替换编排边界，真实验证/保存/取消/恢复顺序另由coordinator测试覆盖。 / Widget test replaces the arrangement boundary, and the real verification/save/cancel/restore order is overwritten by the coordinator test.
class _FlowCoordinator extends RegistrationCoordinator {
  _FlowCoordinator() : super(store: _FlowRegistrationStore());
  @override
  Future<FinalizedRegistration> run({
    required RegistrationContext context,
    required Future<void> Function() requireCurrent,
    required Future<RegistrationVerification?> Function() showVerification,
    required Future<void> Function() requireAffordable,
    required Future<FinalizedRegistration?> Function() readFinalized,
    required Future<FinalizedRegistration> Function(
      Future<void> Function(Map<String, dynamic>),
    )
    registerCid,
    Future<bool> Function(Map<String, dynamic>?)? canRetryChain,
  }) async {
    await requireCurrent();
    await requireAffordable();
    return registerCid((_) async {});
  }
}

class _FlowRegistrationStore extends RegistrationStore {
  @override
  Future<void> rememberPendingEnrollment(FinalizedRegistration result) async {}

  @override
  Future<void> finishPendingEnrollment(FinalizedRegistration result) async {}

  @override
  Future<String> issueUserCode(
    IdentityBinding binding,
    SquareSession session,
    CitizenSdk sdk,
  ) async {
    expect(binding.userIdentity, session.userIdentity);
    expect(binding.chainId, 'fixture-chain');
    return 'fixture-user-code';
  }
}

class _ReadySession implements SquareSessionProvider {
  _ReadySession({
    this.missing = false,
    this.cancel = false,
    this.cid = 'CN220-CTZN2-100000001-2026',
    this.unavailable,
  });
  bool missing, cancel;
  final String cid;
  final SquareSessionStatus? unavailable;
  ServiceUserIdentity? userIdentity;
  int registrations = 0;
  @override
  Future<SquareSession?> registerCurrentDevice({
    String? expectedAccountId,
    UserRegistrationChain? createUser,
  }) async {
    registrations++;
    if (cancel) {
      throw const CitizenSdkException(
        code: CitizenSdkErrorCode.authenticationCancelled,
        message: '合成用户取消',
      );
    }
    missing = false;
    if (createUser != null) {
      userIdentity = ServiceUserIdentity(
        cidNumber: cid,
        chainId: createUser.chainId,
        genesisHash: createUser.genesisHash,
      );
    }
    return (await resolveSession()).session;
  }

  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async => unavailable != null
      ? SquareSessionResolution(unavailable!)
      : missing
      ? const SquareSessionResolution(
          SquareSessionStatus.deviceUnavailable,
          errorCode: 'device_not_registered',
        )
      : SquareSessionResolution(
          SquareSessionStatus.ready,
          session: SquareSession(
            sessionToken: 'ordinary',

            accountId: _accountId,
            deviceId: '33' * 32,
            expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
            userIdentity:
                userIdentity ??
                const ServiceUserIdentity(
                  cidNumber: "unscoped",
                  chainId: "",
                  genesisHash: "",
                ),
          ),
        );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 挂一个按钮驱动 [ensureCidRegisteredOrPrompt],把返回值收进 [results]。 / Hang a button to drive [ensureCidRegisteredOrPrompt] and enter the return value into [results].
Widget _harness(
  List<bool> results,
  MyIdService service,
  FinalizedIdentityResolver resolver, {
  bool directRegistration = false,
  _ReadySession? sessions,
  CurrentUserContext? currentUser,
  CitizenSdk? sdk,
}) {
  return MultiProvider(
    providers: [
      if (currentUser != null)
        Provider<CurrentUserContext>.value(value: currentUser),
      Provider<FinalizedIdentityResolver>.value(value: resolver),
      Provider<RegistrationCoordinator>.value(value: _FlowCoordinator()),
      if (sdk != null) Provider<CitizenSdk>.value(value: sdk),
      Provider<SquareSessionProvider>.value(
        value:
            sessions ??
            _ReadySession(
              unavailable: switch (resolver) {
                _UnregisteredCache() => SquareSessionStatus.identityUnbound,
                _ThrowingCache() => SquareSessionStatus.identityUnavailable,
                _ => null,
              },
            ),
      ),
    ],
    child: TestLanguageApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              results.add(
                await (directRegistration
                    ? startCidRegistrationFlow(context, myIdService: service)
                    : ensureCidRegisteredOrPrompt(context)),
              );
            },
            child: const Text('触发动作'),
          ),
        ),
      ),
    ),
  );
}

class _VisitorRegistrationResolver extends _ThrowingCache {
  bool switchedAccount = false;
  int chainReads = 0;

  @override
  Future<FinalizedIdentity?> resolve() async {
    chainReads++;
    return FinalizedIdentity(
      accountId: _accountId,
      accountAddress: 'cc58-demo',
      snapshot: null,
      walletRevision: BigInt.one,
    );
  }

  @override
  Future<void> assertCurrent(FinalizedIdentity identity) async {
    expect(identity.accountId, _accountId);
    expect(identity.walletRevision, BigInt.one);
    if (switchedAccount) {
      throw const AccountSecurityException('当前用户已变化，请重试');
    }
  }
}

void suite87() {
  final core = TestCitizenSdkHarness();
  testWidgets('已确认访客先弹注册，等待钱包目录时禁用提交，账户变动后拒绝旧表单', (tester) async {
    final accountDirectory = Completer<List<CitizenWalletStateAccount>>();
    final service = _FlowService(accountsPending: accountDirectory.future);
    final resolver = _VisitorRegistrationResolver();
    final results = <bool>[];
    await tester.pumpWidget(
      _harness(
        results,
        service,
        resolver,
        directRegistration: true,
        currentUser: _Current(
          CurrentUser(
            account: _accountRegistration(id: _accountId),
            binding: null,
            verifiedUnregistered: true,
            walletRevision: BigInt.one,
          ),
        ),
      ),
    );
    final open = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '触发动作'))
        .onPressed!;
    open();
    open();
    await tester.pump();
    await tester.pump();
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final submit = find.widgetWithText(FilledButton, '确认注册');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(resolver.chainReads, 1);
    expect(service.synchronizations, 1);
    expect(results, [false]);

    accountDirectory.complete(registrationTestAccounts(mainId: _accountId));
    await tester.pumpAndSettle();
    await chooseRegistrationBackups(tester, mainId: _accountId);
    resolver.switchedAccount = true;
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('当前用户已变化，请重试'), findsOneWidget);
    expect(service.registerCalls, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(results, [false, false]);
  });

  testWidgets('已有公民号点击注册也不打开面板或再次占号', (tester) async {
    final results = <bool>[], service = _FlowService();
    await tester.pumpWidget(
      _harness(results, service, _RegisteredCache(), directRegistration: true),
    );
    await tester.tap(find.text('触发动作'));
    await tester.pumpAndSettle();
    expect(results, [true]);
    expect(service.registerCalls, 0);
    expect(find.text('确认注册'), findsNothing);
  });
  testWidgets('已注册 → 放行返回 true,不弹注册面板', (tester) async {
    final results = <bool>[];
    await tester.pumpWidget(
      _harness(results, _FlowService(), _RegisteredCache()),
    );

    await tester.tap(find.text('触发动作'));
    await tester.pumpAndSettle();

    expect(results, [true]);
    expect(find.text('确认注册'), findsNothing);
  });

  for (final cancelled in [false, true]) {
    testWidgets('只有明确业务点击可登记设备，取消=$cancelled且不重复占号', (tester) async {
      final service = _FlowService();
      final sessions = _ReadySession(missing: true, cancel: cancelled);
      final results = <bool>[];
      await tester.pumpWidget(
        _harness(results, service, _RegisteredCache(), sessions: sessions),
      );
      await tester.pumpAndSettle();
      expect(sessions.registrations, 0);
      await tester.tap(find.text('触发动作'));
      await tester.pumpAndSettle();
      expect(sessions.registrations, 1);
      expect(service.synchronizations, 0);
      expect(service.registerCalls, 0);
      expect(results, [!cancelled]);
      if (cancelled) expect(find.text('设备授权已取消，可再次主动发起'), findsOneWidget);
      await tester.pump();
      expect(sessions.registrations, 1, reason: '渲染和重连不能自动重复授权');
    });
  }

  testWidgets('未注册动作不越过统一注册页面直接打开面板', (tester) async {
    final results = <bool>[];
    final service = _FlowService();
    await tester.pumpWidget(_harness(results, service, _UnregisteredCache()));

    await tester.tap(find.text('触发动作'));
    await tester.pumpAndSettle();

    expect(find.text('确认注册'), findsNothing);
    expect(results, [false]);
    expect(service.synchronizations, 0);
    expect(service.registerCalls, 0);
  });

  testWidgets('统一注册入口确认占号:只提交一次，缓存收敛归服务层', (tester) async {
    final cache = _UnregisteredCache();
    final service = _FlowService();
    final results = <bool>[];
    await tester.pumpWidget(
      _harness(
        results,
        service,
        cache,
        directRegistration: true,
        sdk: core.sdk,
        sessions: _ReadySession(cid: 'CN220-CTZN2-100000009-2026'),
      ),
    );

    await tester.tap(find.text('触发动作'));
    await tester.pumpAndSettle();
    await chooseRegistrationBackups(tester, mainId: _accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();

    expect(service.registerCalls, 1);
    // Widget 流程不抢在 finalized 闭环前失效缓存或广播；MyIdService 在完整闭环成立后 / The Widget process does not fail the cache or broadcast before the finalized closed loop; MyIdService is established after the complete closed loop is established.
    // 统一执行，相关“一次失效 + 一次 revision”由 myid_service_test 单独钉死。 / Unified execution, the relevant "one failure + one revision" is nailed separately by myid_service_test.
    expect(find.textContaining('身份CID号 已注册'), findsOneWidget);
  });

  for (final failure in <(CitizenSdkErrorCode, String)>[
    (CitizenSdkErrorCode.network, '链网络连接失败'),
    (CitizenSdkErrorCode.keyInvalidated, '钱包签名密钥已失效'),
  ]) {
    testWidgets('SDK ${failure.$1.name} 失败显示具体原因并留在注册面板', (tester) async {
      final service = _FlowService(
        guardFailure: CitizenSdkException(
          code: failure.$1,
          message: '内部错误正文不得直接展示',
        ),
      );
      await tester.pumpWidget(
        _harness(
          <bool>[],
          service,
          _UnregisteredCache(),
          directRegistration: true,
        ),
      );
      await tester.tap(find.text('触发动作'));
      await tester.pumpAndSettle();
      await chooseRegistrationBackups(tester, mainId: _accountId);
      await tester.tap(find.text('确认注册'));
      await tester.pumpAndSettle();
      expect(find.textContaining(failure.$2), findsOneWidget);
      expect(find.textContaining('内部错误正文'), findsNothing);
      expect(find.text('注册身份'), findsOneWidget);
      expect(service.registerCalls, 0);
    });
  }

  testWidgets('普通服务身份不可用时提示重试，不打开注册面板', (tester) async {
    final results = <bool>[];
    await tester.pumpWidget(
      _harness(results, _FlowService(), _ThrowingCache()),
    );

    await tester.tap(find.text('触发动作'));
    await tester.pumpAndSettle();

    expect(results, [false]);
    expect(find.text('确认注册'), findsNothing);
    expect(find.text('身份同步中，请稍后重试'), findsOneWidget);
  });
}

// 验证主体账户选择、单次提交、失败留页及余额不足充值交互。 / Verify the main account selection, single submission, failed page retention and insufficient balance recharge interaction.

CitizenWalletStateAccount _accountRegistration({
  int index = 0,
  String? id,
  CitizenWalletSignMode mode = CitizenWalletSignMode.hot,
}) => CitizenWalletStateAccount(
  signMode: mode,
  walletIndex: 0,
  accountIndex: index,
  accountId: id ?? '0x${index.toRadixString(16).padLeft(64, '0')}',
  cc58Address: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E-$index',
  name: '账户$index',
  createdAtMillis: BigInt.zero,
  isDefault: index == 0,
);

List<CitizenWalletStateAccount> registrationTestAccounts({String? mainId}) => [
  _accountRegistration(id: mainId),
  _accountRegistration(index: 1, mode: CitizenWalletSignMode.cold),
  _accountRegistration(index: 2, mode: CitizenWalletSignMode.cold),
];

Future<void> chooseRegistrationAccount(
  WidgetTester tester,
  Finder field,
  String accountId,
) async {
  await tester.ensureVisible(field);
  await tester.tap(field);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('register-account-option-$accountId')));
  await tester.pumpAndSettle();
}

Future<void> chooseRegistrationBackups(
  WidgetTester tester, {
  required String mainId,
  List<int> indices = const [1, 2],
}) async {
  for (final (slot, index) in indices.indexed) {
    await chooseRegistrationAccount(
      tester,
      find.byKey(ValueKey('register-backup-$slot-$mainId')),
      _accountRegistration(index: index).accountId,
    );
  }
}

void suite88() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 面板提交回调读取选择；成功后才关闭，失败会留在当前面板。 / The panel submits the callback to read the selection; it will be closed after success, and the failure will remain in the current panel.
  Future<void> openSheet(
    WidgetTester tester,
    void Function(RegisterChoice) sink, {
    List<CitizenWalletStateAccount>? accounts,
    ThemeData? theme,
    bool selectBackups = true,
    RegistrationSubmitOutcome outcome = const RegistrationSubmitOutcome.success(
      '已注册',
    ),
    Future<RegistrationSubmitOutcome> Function(BuildContext, RegisterChoice)?
    submit,
  }) async {
    await tester.pumpWidget(
      TestLanguageApp(
        theme: theme,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  await showRegisterIdentitySheet(
                    context,
                    accounts: accounts ?? registrationTestAccounts(),
                    onSubmit: (sheetContext, choice) async {
                      sink(choice);
                      if (submit != null) {
                        return await submit(sheetContext, choice);
                      }
                      return outcome;
                    },
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (selectBackups) {
      await chooseRegistrationBackups(
        tester,
        mainId: _accountRegistration().accountId,
      );
    }
  }

  testWidgets('主账户可选冷钱包，副账户只选其他冷钱包', (tester) async {
    final hot = _accountRegistration();
    final cold = _accountRegistration(
      index: 1,
      mode: CitizenWalletSignMode.cold,
    );
    final third = _accountRegistration(
      index: 3,
      mode: CitizenWalletSignMode.cold,
    );
    RegisterChoice? choice;
    await openSheet(
      tester,
      (value) => choice = value,
      accounts: [...registrationTestAccounts(), third],
    );
    await chooseRegistrationAccount(
      tester,
      find.byKey(const ValueKey('register-main-account')),
      cold.accountId,
    );
    final confirm = find.widgetWithText(FilledButton, '确认注册');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    final backup = find.byKey(ValueKey('register-backup-0-${cold.accountId}'));
    await tester.ensureVisible(backup);
    await tester.tap(backup);
    await tester.pumpAndSettle();
    for (final excluded in [hot.accountId, cold.accountId]) {
      expect(
        find.byKey(ValueKey('register-account-option-$excluded')),
        findsNothing,
      );
    }
    await tester.tap(
      find.byKey(ValueKey('register-account-option-${third.accountId}')),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(choice?.bindAccountId, cold.accountId);
    expect(choice?.backups, [
      third.accountId,
      _accountRegistration(index: 2).accountId,
    ]);
  });

  testWidgets('注册账户三组等距，窄屏名称和账号同排且保留账号首尾', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 920);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final main = _accountRegistration();
    final otherHot = _accountRegistration(index: 5);
    await openSheet(
      tester,
      (_) {},
      theme: AppTheme.lightTheme,
      accounts: [
        ...registrationTestAccounts(),
        otherHot,
        for (var index = 6; index <= 10; index++)
          _accountRegistration(index: index, mode: CitizenWalletSignMode.cold),
      ],
      selectBackups: false,
    );

    final mainGroup = find.byKey(const ValueKey('register-main-account'));
    final backupGroups = [
      for (var slot = 0; slot < 2; slot++)
        find.byKey(ValueKey('register-backup-$slot-${main.accountId}')),
    ];
    final residentCard = find.widgetWithText(InkWell, '居民');
    final mainTitle = find.text('主账户（热钱包或冷钱包）');
    final backupTitles = find.text('副账户（冷钱包）');
    expect(backupTitles, findsNWidgets(2));
    expect(
      tester.getTopLeft(mainTitle).dy - tester.getBottomRight(residentCard).dy,
      closeTo(AppLayout.scaledValue(16), 0.1),
    );
    expect(
      tester.getTopLeft(backupTitles.first).dy -
          tester.getBottomRight(mainGroup).dy,
      closeTo(AppLayout.scaledValue(16), 0.1),
    );
    expect(
      tester.getTopLeft(backupTitles.last).dy -
          tester.getBottomRight(backupGroups.first).dy,
      closeTo(AppLayout.scaledValue(16), 0.1),
    );
    final confirm = find.widgetWithText(FilledButton, '确认注册');
    expect(
      tester.getTopLeft(confirm).dy -
          tester.getBottomRight(backupGroups.last).dy,
      closeTo(AppLayout.scaledValue(32), 0.1),
    );
    final typeRadius = BorderRadius.circular(AppLayout.scaledValue(12));
    for (final choice in ['公民', '居民']) {
      final card = tester.widget<InkWell>(find.widgetWithText(InkWell, choice));
      expect(card.borderRadius, typeRadius);
      expect(
        ((card.child! as Container).decoration! as BoxDecoration).borderRadius,
        typeRadius,
      );
    }
    final dropdownRadius = BorderRadius.circular(AppLayout.scaledValue(10));
    for (final group in [mainGroup, ...backupGroups]) {
      final field = tester.widget<InputDecorator>(
        find.descendant(of: group, matching: find.byType(InputDecorator)),
      );
      for (final border in [
        field.decoration.border,
        field.decoration.enabledBorder,
        field.decoration.focusedBorder,
      ]) {
        expect((border! as OutlineInputBorder).borderRadius, dropdownRadius);
      }
    }

    Finder addressText(Finder row, String address) => find.descendant(
      of: row,
      matching: find.byWidgetPredicate(
        (widget) => widget is Text && widget.semanticsLabel == address,
      ),
    );

    void expectMiddleEllipsis(Finder text, String address) {
      final parts = tester.widget<Text>(text).data!.split('…');
      expect(parts, hasLength(2));
      expect(parts.first, isNotEmpty);
      expect(parts.last, isNotEmpty);
      expect(address, startsWith(parts.first));
      expect(address, endsWith(parts.last));
    }

    final field = find.descendant(
      of: mainGroup,
      matching: find.byType(InputDecorator),
    );
    final arrow = find.descendant(
      of: mainGroup,
      matching: find.byType(RotatedBox),
    );
    final name = find.descendant(of: mainGroup, matching: find.text(main.name));
    final address = addressText(mainGroup, main.cc58Address);
    expectMiddleEllipsis(address, main.cc58Address);
    final nameRect = tester.getRect(name);
    final addressRect = tester.getRect(address);
    final leadInset = nameRect.left - tester.getRect(field).left;
    final trailInset = tester.getRect(arrow).left - addressRect.right;
    expect(leadInset, closeTo(AppLayout.scaledValue(12), 0.1));
    expect(trailInset, closeTo(leadInset, 0.1));
    expect(addressRect.left - nameRect.right, inInclusiveRange(0, 22));

    expect(tester.widget<RotatedBox>(arrow).quarterTurns, 0);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(arrow).quarterTurns, 1);
    final option = find.byKey(
      ValueKey('register-account-option-${otherHot.accountId}'),
    );
    final optionName = find.descendant(
      of: option,
      matching: find.text(otherHot.name),
    );
    final optionAddress = addressText(option, otherHot.cc58Address);
    expectMiddleEllipsis(optionAddress, otherHot.cc58Address);
    final optionRect = tester.getRect(option);
    expect(
      tester.getRect(optionName).left - optionRect.left,
      closeTo(optionRect.right - tester.getRect(optionAddress).right, 0.1),
    );
    expect(
      find.byKey(
        ValueKey(
          'register-account-option-${_accountRegistration(index: 1).accountId}',
        ),
      ),
      findsOneWidget,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(arrow).quarterTurns, 0);
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);

    final bottomField = find.descendant(
      of: backupGroups.last,
      matching: find.byType(InputDecorator),
    );
    final bottomArrow = find.descendant(
      of: backupGroups.last,
      matching: find.byType(RotatedBox),
    );
    await tester.tap(bottomField);
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(bottomArrow).quarterTurns, 1);
    final cold = _accountRegistration(index: 1);
    final coldOption = find.byKey(
      ValueKey('register-account-option-${cold.accountId}'),
    );
    expect(
      tester.getRect(coldOption).bottom,
      lessThan(tester.getRect(bottomField).top),
    );
    expect(
      find.byKey(ValueKey('register-account-option-${otherHot.accountId}')),
      findsNothing,
    );
    await tester.tap(coldOption);
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(bottomArrow).quarterTurns, 0);
    expectMiddleEllipsis(
      addressText(backupGroups.last, cold.cc58Address),
      cold.cc58Address,
    );
  });

  testWidgets('默认选公民 + 默认绑账户0,确认返回 CTZN', (tester) async {
    RegisterChoice? picked;
    await openSheet(tester, (v) => picked = v, selectBackups: false);

    expect(find.text('公民'), findsOneWidget);
    expect(find.text('居民'), findsOneWidget);
    expect(find.text('主账户（热钱包或冷钱包）'), findsOneWidget);
    final confirm = find.widgetWithText(FilledButton, '确认注册');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await chooseRegistrationBackups(
      tester,
      mainId: _accountRegistration().accountId,
    );

    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();
    expect(picked?.institution, kCidInstitutionCitizen);
    expect(picked?.bindAccountId, _accountRegistration().accountId);
    expect(picked?.backups, [
      _accountRegistration(index: 1).accountId,
      _accountRegistration(index: 2).accountId,
    ]);
  });

  testWidgets('确认按钮连续点击只提交一个选择', (tester) async {
    var calls = 0;
    await openSheet(tester, (_) => calls++);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认注册'),
    );
    button.onPressed!();
    button.onPressed!();
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('选居民后确认返回 NATP', (tester) async {
    RegisterChoice? picked;
    await openSheet(tester, (v) => picked = v);

    await tester.tap(find.text('居民'));
    await tester.pump();
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();
    expect(picked?.institution, kCidInstitutionResident);
  });

  testWidgets('注册失败仍停留身份面板并展示准确原因', (tester) async {
    await openSheet(
      tester,
      (_) {},
      outcome: const RegistrationSubmitOutcome.failure('余额读取失败，请重试'),
    );
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
    expect(find.text('余额读取失败，请重试'), findsOneWidget);
  });

  testWidgets('提交期间系统返回与遮罩点击不关闭面板，结束后可主动取消', (tester) async {
    final pending = Completer<RegistrationSubmitOutcome>();
    await openSheet(tester, (_) {}, submit: (_, _) => pending.future);
    await tester.tap(find.text('确认注册'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(8, 8));
    await tester.pump();
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
          .onPressed,
      isNull,
    );

    pending.complete(const RegistrationSubmitOutcome.failure('注册服务超时，请重试'));
    await tester.pumpAndSettle();
    expect(find.text('注册服务超时，请重试'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterIdentitySheet), findsNothing);
  });

  testWidgets('余额不足先显示两种U入口，所选币种进入同一两行弹窗并返回注册面板', (tester) async {
    final target = _accountRegistration(index: 5);
    await openSheet(
      tester,
      (_) {},
      accounts: [...registrationTestAccounts(), target],
      selectBackups: false,
      outcome: const RegistrationSubmitOutcome.failure(
        '注册失败：钱包余额不足',
        recharge: true,
      ),
    );
    await chooseRegistrationAccount(
      tester,
      find.byKey(const ValueKey('register-main-account')),
      target.accountId,
    );
    await chooseRegistrationBackups(tester, mainId: target.accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pump();
    expect(find.byType(TopupSheet), findsNothing);
    await tester.ensureVisible(find.text('充值/USDC'));
    await tester.tap(find.text('充值/USDC'));
    await tester.pumpAndSettle();
    final topup = tester.widget<TopupSheet>(find.byType(TopupSheet));
    expect(topup.accountId, target.accountId);
    expect(topup.token, 'USDC');
    expect(find.byType(BottomSheet), findsNWidgets(2));
    expect(find.byType(Scaffold), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(RegisterIdentitySheet), findsOneWidget);
    expect(find.textContaining('钱包余额不足'), findsOneWidget);
  });

  testWidgets('多账户时露出绑定账户选择,可选非0账户', (tester) async {
    RegisterChoice? picked;
    final a5 = _accountRegistration(
      index: 5,
      id: '0x5555555555555555555555555555555555555555555555555555555555555555',
    );
    await openSheet(
      tester,
      (v) => picked = v,
      accounts: [...registrationTestAccounts(), a5],
      selectBackups: false,
    );

    expect(find.text('主账户（热钱包或冷钱包）'), findsOneWidget);
    await chooseRegistrationAccount(
      tester,
      find.byKey(const ValueKey('register-main-account')),
      a5.accountId,
    );
    await chooseRegistrationBackups(tester, mainId: a5.accountId);
    await tester.tap(find.text('确认注册'));
    await tester.pumpAndSettle();
    expect(picked?.bindAccountId, a5.accountId);
  });

  testWidgets('新说明和身份类型标题，取消在标题行右侧且不提交注册', (tester) async {
    var submits = 0;
    await openSheet(tester, (_) => submits++, selectBackups: false);
    expect(
      find.text('身份CID号是公民App的唯一用户账号，所绑定的钱包是唯一登录与控制凭证，请妥善保存。'),
      findsOneWidget,
    );
    expect(find.text('身份类型'), findsOneWidget);
    expect(find.text('主体类型'), findsNothing);
    expect(find.textContaining('占用一个匿名身份CID号'), findsNothing);
    expect(find.textContaining('自助注册只产生匿名身份'), findsNothing);
    final cancel = find.widgetWithText(TextButton, '取消');
    expect(cancel, findsOneWidget);
    final titleRect = tester.getRect(find.text('注册身份'));
    final descriptionRect = tester.getRect(
      find.text('身份CID号是公民App的唯一用户账号，所绑定的钱包是唯一登录与控制凭证，请妥善保存。'),
    );
    final typeRect = tester.getRect(find.text('身份类型'));
    final upperGap = descriptionRect.top - titleRect.bottom;
    final lowerGap = typeRect.top - descriptionRect.bottom;
    expect(upperGap, greaterThan(4));
    expect(upperGap, lessThan(lowerGap));
    expect(tester.getSize(cancel).height, greaterThanOrEqualTo(48));
    expect(
      tester.getCenter(find.text('取消')).dy,
      closeTo(titleRect.center.dy - AppLayout.scaledValue(6), 1),
    );
    expect(
      tester.getCenter(cancel).dx,
      greaterThan(tester.getCenter(find.text('注册身份')).dx),
    );
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(find.byType(RegisterIdentitySheet), findsNothing);
    expect(submits, 0);
  });
}

// 验证Siteverify精确字段、成功闭集及错误正文和超限拒绝。 / Verify the exact field of Siteverify, successful closed set and error body and over-limit rejection.

RegistrationContext registrationContext() => RegistrationContext(
  accountId: '0x${'11' * 32}',
  orgCode: 'CTZN',
  chainScope: '0x${'22' * 32}',
);
RegistrationVerification verification() => RegistrationVerification(
  checkId: '11111111-1111-4111-8111-111111111111',
  token: 'ephemeral-cloudflare-token',
);
void suite89() {
  test('默认Siteverify仅两字段，成功只接受is_ok，无任务或后续令牌', () async {
    final requests = <http.Request>[];
    final api = RegistrationApi(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response('{"is_ok":true}', 200);
      }),
    );
    addTearDown(api.close);
    await api.verify(registrationContext(), verification());
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/citizenserve/user/registration/verify');
    expect(requests.single.url.hasQuery, false);
    expect(jsonDecode(requests.single.body), {
      'check_id': verification().checkId,
      'turnstile_token': verification().token,
    });
  });
  test('未通过、错误成功正文、附加字段和超限均不能放行', () async {
    for (final body in [
      '{"is_ok":false}',
      '{"is_ok":true,"credential":"x"}',
      '{}',
      'x' * 4097,
    ]) {
      final api = RegistrationApi(
        client: MockClient((_) async => http.Response(body, 200)),
      );
      addTearDown(api.close);
      await expectLater(
        api.verify(registrationContext(), verification()),
        throwsA(isA<Exception>()),
      );
    }
  });
  test('403和服务故障明确失败且不透传原始响应', () async {
    for (final status in [400, 403, 429, 503]) {
      final api = RegistrationApi(
        client: MockClient(
          (_) async => http.Response('private-cloudflare-details', status),
        ),
      );
      addTearDown(api.close);
      await expectLater(
        api.verify(registrationContext(), verification()),
        throwsA(
          isA<RegistrationException>()
              .having((e) => e.code, '固定代码', 'registration_http_$status')
              .having(
                (e) => e.message,
                '正文隔离',
                isNot(contains('private-cloudflare-details')),
              ),
        ),
      );
    }
  });
  test('CF结果限制UUID和令牌，页面URL无能力查询', () {
    expect(
      () => RegistrationVerification(checkId: 'invalid', token: 'x'),
      throwsFormatException,
    );
    expect(
      () =>
          RegistrationVerification(checkId: verification().checkId, token: ''),
      throwsFormatException,
    );
    expect(RegistrationApi.pageUri().path, '/api/citizenserve/user/registration/page');
    expect(RegistrationApi.pageUri().hasQuery, false);
  });
}

// 验证一次人验和原链交易，未知结果只恢复同一交易。 / Verify a human verification and the original chain transaction, and the unknown result only restores the same transaction.

class Api extends RegistrationApi {
  Api(this.events);
  final List<String> events;
  bool acceptVerification = true;
  @override
  Future<void> verify(RegistrationContext c, RegistrationVerification v) async {
    events.add('siteverify');
    if (!acceptVerification) {
      throw const RegistrationException('未通过', code: 'verification_failed');
    }
  }
}

class MemoryStore extends RegistrationStore {
  MemoryStore(this.events);
  final List<String> events;
  RegistrationRecord? value;
  bool failWrite = false;
  @override
  Future<RegistrationRecord?> read(RegistrationContext c) async => value;
  @override
  Future<void> save(
    RegistrationRecord? previous,
    RegistrationRecord next,
  ) async {
    if (failWrite) throw StateError('storage');
    if (value != previous) throw StateError('CAS');
    RegistrationRecord.decode(next.encode());
    value = next;
    events.add(next.finalized == null ? 'checkpoint' : 'finalized');
  }
}

/// Widget业务测试只替换人验页面交付，不跳过实际Siteverify编排。 / Widget business test only replaces the delivery of the verification page and does not skip the actual Siteverify arrangement.
class VerifiedCoordinator extends RegistrationCoordinator {
  VerifiedCoordinator({required super.api, required super.store});
  @override
  Future<FinalizedRegistration> run({
    required RegistrationContext context,
    required Future<void> Function() requireCurrent,
    required Future<RegistrationVerification?> Function() showVerification,
    required Future<void> Function() requireAffordable,
    required Future<FinalizedRegistration?> Function() readFinalized,
    required Future<FinalizedRegistration> Function(
      Future<void> Function(Map<String, dynamic>),
    )
    registerCid,
    Future<bool> Function(Map<String, dynamic>?)? canRetryChain,
  }) => super.run(
    context: context,
    requireCurrent: requireCurrent,
    showVerification: () async => verification(),
    requireAffordable: requireAffordable,
    readFinalized: readFinalized,
    registerCid: registerCid,
    canRetryChain: canRetryChain,
  );
}

FinalizedRegistration chainResult() => FinalizedRegistration(
  binding: IdentityBinding(
    genesisHash: registrationContext().chainScope,
    cidNumber: 'CN220-CTZN2-100000001-2026',

    accountId: registrationContext().accountId,
  ),
  blockHash: '0x${'aa' * 32}',
  txHash: '0x${'bb' * 32}',
);
void suite90() {
  late List<String> events;
  late Api api;
  late MemoryStore store;
  late RegistrationCoordinator coordinator;
  int wallets = 0, pages = 0;
  bool exists = false, cancel = false, guardOk = true;
  Future<FinalizedRegistration> run() => coordinator.run(
    context: registrationContext(),
    requireCurrent: () async {
      if (!guardOk) throw StateError('account changed');
    },
    showVerification: () async {
      pages++;
      events.add('page');
      return cancel ? null : verification();
    },
    requireAffordable: () async {
      events.add('balance');
    },
    readFinalized: () async {
      events.add('chain');
      return exists ? chainResult() : null;
    },
    registerCid: (save) async {
      final point = {
        'preparation_id': 'prepared-id',
        'account_id': registrationContext().accountId,
        'call_data_hash': '0x${'cc' * 32}',
        'state': 'prepared',
      };
      await save(point);
      await save({...point, 'state': 'executing'});
      wallets++;
      events.add('wallet');
      exists = true;
      return chainResult();
    },
    canRetryChain: (_) async => false,
  );
  setUp(() {
    events = [];
    api = Api(events);
    store = MemoryStore(events);
    coordinator = RegistrationCoordinator(api: api, store: store);
    wallets = pages = 0;
    exists = cancel = false;
    guardOk = true;
  });
  tearDown(() => api.close());
  test('一次人验通过后原交易，以持久化的最终结果收尾', () async {
    final result = await run();
    expect(result.binding.cidNumber, chainResult().binding.cidNumber);
    expect(wallets, 1);
    expect(pages, 1);
    expect(events.indexOf('siteverify'), lessThan(events.indexOf('balance')));
    expect(events.indexOf('balance'), lessThan(events.indexOf('wallet')));
    expect(events.last, 'finalized');
    final encoded = store.value!.encode();
    for (final text in [
      'reg_id',
      'recovery_token',
      'human_verified',
      'turnstile_token',
      'context_hash',
      'job_state',
    ]) {
      expect(encoded, isNot(contains(text)));
    }
  });
  test('人验失败与取消均零链交易、零存储', () async {
    api.acceptVerification = false;
    await expectLater(run(), throwsA(isA<RegistrationException>()));
    expect(wallets, 0);
    expect(store.value, isNull);
    api.acceptVerification = true;
    cancel = true;
    await expectLater(run(), throwsA(isA<RegistrationException>()));
    expect(events.where((e) => e == 'siteverify'), hasLength(1));
    expect(wallets, 0);
  });
  test('已保存的最终结果可以恢复且不再次注册', () async {
    final first = await run();
    final second = await run();
    expect(second.blockHash, first.blockHash);
    expect(wallets, 1);
    expect(pages, 1);
    expect(store.value!.finalized!.blockHash, chainResult().blockHash);
  });
  test('未知执行只恢复原交易，不再人验或签名', () async {
    store.value = RegistrationRecord(
      context: registrationContext(),
      checkpoint: {
        'preparation_id': 'p',
        'execution_id': 'e',
        'account_id': registrationContext().accountId,
        'call_data_hash': '0x${'cc' * 32}',
        'state': 'executing',
      },
    );
    await expectLater(
      run(),
      throwsA(
        isA<RegistrationException>().having(
          (e) => e.code,
          '代码',
          'chain_pending',
        ),
      ),
    );
    expect(pages, 0);
    expect(wallets, 0);
  });
  test('链读取失败与本机检查点失败不进入钱包签名', () async {
    await expectLater(
      coordinator.run(
        context: registrationContext(),
        requireCurrent: () async {},
        showVerification: () async {
          pages++;
          return verification();
        },
        requireAffordable: () async {},
        readFinalized: () async => throw StateError('chain offline'),
        registerCid: (_) async {
          wallets++;
          return chainResult();
        },
      ),
      throwsStateError,
    );
    expect(pages, 0);
    store.failWrite = true;
    await expectLater(run(), throwsStateError);
    expect(wallets, 0);
  });
  test('已有公民号保存最终结果，账户变化停止后续动作', () async {
    exists = true;
    await run();
    expect(pages, 0);
    expect(wallets, 0);
    guardOk = false;
    await expectLater(run(), throwsStateError);
  });
  test('同一账户在途合并，结束后释放', () async {
    final gate = Completer<void>();
    var calls = 0;
    Future<FinalizedRegistration> call() => coordinator.run(
      context: registrationContext(),
      requireCurrent: () async {},
      showVerification: () async => verification(),
      requireAffordable: () async {},
      readFinalized: () async {
        calls++;
        await gate.future;
        return chainResult();
      },
      registerCid: (_) async => throw StateError('unexpected'),
    );
    final first = call(), second = call();
    expect(identical(first, second), true);
    expect(coordinator.isRegistering, true);
    gate.complete();
    await Future.wait([first, second]);
    expect(calls, 1);
    expect(coordinator.isRegistering, false);
  });
}

// 验证核验页面只接纳本次UUID和令牌，拒绝伪成功及附加字段。 / The verification page only accepts this UUID and token, and rejects pseudo-success and additional fields.

void suite91() {
  const id = '11111111-1111-4111-8111-111111111111';
  test('默认页面只接受本次CF的UUID及token', () {
    final value = RegistrationPage.verificationFromMessage(
      jsonEncode({'check_id': id, 'token': 'ephemeral-token'}),
    );
    expect(value!.checkId, id);
    expect(value.token, 'ephemeral-token');
    expect(RegistrationApi.pageUri().hasQuery, false);
  });
  test('未知字段、伪造成功、无效ID和超限令牌不能放行', () {
    for (final value in [
      <String, Object>{'is_ok': true},
      {'check_id': 'invalid', 'token': 'x'},
      {'check_id': id, 'token': ''},
      {'check_id': id, 'token': 'x' * 2049},
      {'check_id': id, 'token': 'x', 'credential': 'x'},
    ]) {
      expect(
        RegistrationPage.verificationFromMessage(jsonEncode(value)),
        isNull,
      );
    }
  });
}

// 验证注册事实原生CAS、重启持久化及跨链和记录闭集。 / Verify the registration fact native CAS, restart persistence and cross-chain and record closed set.

void suite92() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('registration_chain_');
    root = Directory(await root.resolveSymbolicLinks());
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  RegistrationStore store() => RegistrationStore(
    records: SystemProtectedRecordStore(
      'registration.json',
      directory: () async => root.path,
    ),
  );
  RegistrationRecord record() => RegistrationRecord(
    context: registrationContext(),
    checkpoint: {
      'preparation_id': 'p',
      'account_id': registrationContext().accountId,
      'call_data_hash': '0x${'cc' * 32}',
      'state': 'executing',
    },
    finalized: chainResult(),
  );
  test('服务端未确认的建档检查点可跨实例读取，确认后清除', () async {
    final original = chainResult();
    final enrollment = FinalizedRegistration(
      binding: original.binding,
      chainId: 'fixture-chain',
      blockHash: original.blockHash,
      txHash: original.txHash,
    );
    await store().rememberPendingEnrollment(enrollment);
    final binding = enrollment.binding;
    final restored = await store().pendingEnrollment(
      binding.genesisHash,
      binding.accountId,
    );
    expect(restored?.toJson(), enrollment.toJson());
    await store().finishPendingEnrollment(enrollment);
    expect(
      await store().pendingEnrollment(binding.genesisHash, binding.accountId),
      isNull,
    );
    final chainRecord = record().next(
      finalized: enrollment,
      serviceEnrollmentPending: true,
    );
    await store().save(null, chainRecord);
    expect(
      (await store().pendingEnrollment(
        binding.genesisHash,
        binding.accountId,
      ))?.toJson(),
      enrollment.toJson(),
    );
    await store().finishPendingEnrollment(enrollment);
    expect(
      (await store().read(chainRecord.context))?.serviceEnrollmentPending,
      false,
    );
    expect(
      await store().pendingEnrollment(binding.genesisHash, binding.accountId),
      isNull,
    );
  });
  test('原生保护记录CAS并发只有一个胜者，重启保留真实交易事实', () async {
    final value = record();
    final wins = await Future.wait([
      store().save(null, value).then((_) => true, onError: (_) => false),
      store().save(null, value).then((_) => true, onError: (_) => false),
    ]);
    expect(wins.where((v) => v), hasLength(1));
    expect(
      (await store().read(value.context))!.finalized!.txHash,
      value.finalized!.txHash,
    );
    expect(await File('${root.path}/registration.json.part').exists(), false);
  });
  test('无本机登记回执时使用已确认会话补码，重开读取相同字节', () async {
    final codeStore = store();
    final sdk = await openTestSdk(modules: CitizenSdkModules.qr);
    addTearDown(sdk.sdk.close);
    final savedBinding = chainResult().binding;
    final binding = IdentityBinding(
      genesisHash: savedBinding.genesisHash,
      cidNumber: savedBinding.cidNumber,
      accountId: savedBinding.accountId,
      chainId: 'registration-chain',
    );
    SquareSession session(
      String cid, {
      String? chainId,
      String? genesisHash,
      String? accountId,
      int? expiresAt,
    }) => SquareSession(
          sessionToken: 'public-registration-fixture',
          accountId: accountId ?? binding.accountId,
          userIdentity: ServiceUserIdentity(
            cidNumber: cid,
            chainId: chainId ?? binding.chainId!,
            genesisHash: genesisHash ?? binding.genesisHash,
          ),
          deviceId: 'ab' * 32,
          expiresAt: expiresAt ?? DateTime.now().millisecondsSinceEpoch + 60000,
        );
    for (final invalid in [
      session('wrong-cid'),
      session(binding.cidNumber, chainId: 'other-chain'),
      session(binding.cidNumber, genesisHash: '0x${'bc' * 32}'),
      session(binding.cidNumber, accountId: '0x${'ad' * 32}'),
      session(binding.cidNumber, expiresAt: 1),
    ]) {
      await expectLater(
        codeStore.issueUserCode(binding, invalid, sdk.sdk),
        throwsA(isA<RegistrationException>()),
      );
    }
    expect(await codeStore.readUserCode(binding), isNull);
    expect(
      await codeStore.pendingEnrollment(binding.genesisHash, binding.accountId),
      isNull,
    );
    final valid = session(binding.cidNumber);
    await Future.wait([
      codeStore.resumeUserCode(binding, valid, sdk.sdk),
      store().resumeUserCode(binding, valid, sdk.sdk),
    ]);
    final saved = await store().readUserCode(binding);
    expect(jsonDecode(saved!), {
      'p': 'QR_V1',
      'k': 3,
      'b': {
        'c': binding.cidNumber,
        'chain_id': 'registration-chain',
        'genesis_hash': binding.genesisHash,
      },
    });
    expect(await codeStore.issueUserCode(binding, valid, sdk.sdk), saved);
    expect(await store().readUserCode(binding), saved);
  });
  test('链账户自然键不因切机构绕过交易；跨链隔离，损坏和链接拒绝', () async {
    await store().save(null, record());
    final c = registrationContext();
    final other = RegistrationContext(
      accountId: c.accountId,
      orgCode: 'NATP',
      chainScope: c.chainScope,
    );
    expect((await store().read(other))!.checkpoint, isNotNull);
    final otherChain = RegistrationContext(
      accountId: c.accountId,
      orgCode: c.orgCode,
      chainScope: '0x${'33' * 32}',
    );
    expect(await store().read(otherChain), isNull);
    await File('${root.path}/registration.json').writeAsString('{');
    await expectLater(store().read(c), throwsFormatException);
    await File('${root.path}/registration.json').delete();
    await Link('${root.path}/registration.json').create('${root.path}/outside');
    await expectLater(store().read(c), throwsStateError);
  });
  test('仅当前链记录闭集，不保存人验、登记凭据或接受附加字段', () async {
    final value = record(),
        raw = jsonDecode(record().encode()) as Map<String, dynamic>;
    for (final key in [
      'reg_id',
      'recovery_token',
      'turnstile_token',
      'response',
      'job_state',
    ]) {
      expect(
        () => RegistrationRecord.decode(jsonEncode({...raw, key: 'forbidden'})),
        throwsFormatException,
      );
    }
    final bad = RegistrationRecord(
      context: value.context,
      checkpoint: {...value.checkpoint!, 'signature': 'forbidden'},
    );
    await expectLater(store().save(null, bad), throwsFormatException);
    expect(await store().read(value.context), isNull);
  });
}

// 验证身份授权审阅、载荷及拒绝边界。 / Verify identity authorization review, payload and reject the boundary.

void identitySigningTests() {
  group('citizen_identity_sign_service_test', suite112);
  group('citizen_occupy_sign_service_test', suite113);
  group('voting_identity_payload_test', suite94);
}

// 验证身份授权完整审阅、指定账户和动作拒绝。 / Verify the identity and authorize the complete review, specify the account and refuse the action.

class _FakeWallet extends TestWalletReads {
  _FakeWallet({this.account});

  final CitizenWalletStateAccount? account;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: account == null
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: account == null ? const [] : [account!],
        ),
      );
}

// 仅提供业务所假定的外部签名结果，协议编码与解析仍经真实Core。 / Only provide the external signature results assumed by the business, and the protocol coding and parsing are still through the real Core.
class _FakeSigning {
  String? signedAccountId;

  Future<Uint8List> sign(
    String accountId,
    Uint8List payload,
    int action,
    BuildContext? context,
  ) async {
    signedAccountId = accountId;
    return Uint8List(64);
  }
}

Future<CitizenQrDocument> _request(
  CitizenSdk qr, {
  required int action,
  required List<int> payload,
}) async {
  final encoded = await qr.encodeDocument(
    CitizenQrContent.signRequest(
      requestId: 'citizen-request-000001',
      expiresAt: BigInt.from(
        DateTime.now().millisecondsSinceEpoch ~/ 1000 +
            maxQrRequestLifetimeSeconds,
      ),
      signerAccountId: '0x${'11' * 32}',
      action: action,
      reviewPayload: Uint8List.fromList(payload),
    ),
  );
  return (await qr.parseForPurpose(
    encoded.canonicalText,
    CitizenQrScanPurpose.signingRequest,
  )).document;
}

List<int> _u32Le(int value) => [
  value & 0xff,
  (value >> 8) & 0xff,
  (value >> 16) & 0xff,
  (value >> 24) & 0xff,
];

List<int> _u64Le(int value) => [
  for (var i = 0; i < 8; i++) (value >> (i * 8)) & 0xff,
];

List<int> _scaleText(String value) => [
  value.codeUnits.length << 2,
  ...value.codeUnits,
];

/// 内层 `VotingIdentityPayload` SCALE 字节，**不是**公民实际签名的内容。 / The inner layer `VotingIdentityPayload` SCALE byte, **is not the content of ** citizens' actual signature.
List<int> _votingIdentityPayload() => [
  ..._scaleText('CN220-CTZN2-198805200-2026'),
  ...List<int>.filled(32, 0x11),
  ..._u32Le(20260728),
  ..._u32Le(20360728),
  0,
  ..._scaleText('CN22'),
  ..._scaleText('CN2201'),
  ..._scaleText('CN220101'),
];

const _genesisHashByte = 0xaa;
const _expectedIdentityVersion = 7;
const _authorizationExpiresAt = 1893456000;

/// 公民实际签名覆盖的**完整授权字节**，逐字节镜像唯一写入端 / The **complete authorization byte** covered by the citizen's actual signature, and the byte-by-byte mirroring unique write end
/// `onstate/src/domains/citizens/chain_identity.rs`
/// 的 `build_citizen_identity_authorization_bytes`： / `build_citizen_identity_authorization_bytes`:
/// `genesis_hash(32) ++ payload ++ expected_identity_version(8) ++ expires_at(8)`。
///
/// 本夹具曾只喂内层 payload，防重放三件套落地后长期红着 —— 夹具必须照写入端 / This fixtures only fed the inner payload, and the anti-reload three-piece set was red for a long time after landing - fixtures must be written to the end.
/// 真实字节形态，否则「解码通过」证明不了任何跨端一致性。 / Real byte form, otherwise "decoding pass" cannot prove any cross-end consistency.
Uint8List _validAuthorizationBytes() => Uint8List.fromList([
  ...List<int>.filled(32, _genesisHashByte),
  ..._votingIdentityPayload(),
  ..._u64Le(_expectedIdentityVersion),
  ..._u64Le(_authorizationExpiresAt),
]);

void suite112() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final encoding = TestCitizenSdkHarness();

  late CitizenIdentitySignService service;
  setUp(() {
    service = CitizenIdentitySignService(
      network: testCitizenNetwork,
      qr: encoding.sdk,
    );
  });

  test('公民身份确认文案使用共享动作注册表', () async {
    final account = CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: '0x${'11' * 32}',
      cc58Address: 'w5CitizenAccount',
      name: '账户0',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    );
    final prep = await service.prepare(
      await _request(
        encoding.sdk,
        action: CitizenQrActions.citizenIdentity,
        payload: _validAuthorizationBytes(),
      ),
      null,
      getWalletState: (_FakeWallet(account: account)).getWalletState,
    );
    expect(prep.actionLabel, '公民签名确认');
  });

  test('非公民签名动作在读取钱包前即拒绝', () async {
    await expectLater(
      service.prepare(
        await _request(
          encoding.sdk,
          action: CitizenQrActions.login,
          payload: Uint8List(1),
        ),
        null,
        getWalletState: (_FakeWallet()).getWalletState,
      ),
      throwsA(isA<CitizenIdentitySignException>()),
    );
  });

  test('无法完整解码的公民身份载荷禁止签名', () async {
    await expectLater(
      service.prepare(
        await _request(
          encoding.sdk,
          action: CitizenQrActions.citizenIdentity,
          payload: Uint8List(1),
        ),
        null,
        getWalletState: (_FakeWallet()).getWalletState,
      ),
      throwsA(
        isA<CitizenIdentitySignException>().having(
          (error) => error.message,
          'message',
          contains('无法完整中文展示'),
        ),
      ),
    );
  });

  test('缺少防重放三件套的裸载荷禁止签名', () async {
    await expectLater(
      service.prepare(
        await _request(
          encoding.sdk,
          action: CitizenQrActions.citizenIdentity,
          payload: _votingIdentityPayload(),
        ),
        null,
        getWalletState: (_FakeWallet()).getWalletState,
      ),
      throwsA(
        isA<CitizenIdentitySignException>().having(
          (error) => error.message,
          'message',
          contains('无法完整中文展示'),
        ),
      ),
    );
  });

  test('卡片指定账户与请求一致时按该 account_id 签名', () async {
    final account = CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 5,
      accountId: '0x${'11' * 32}',
      cc58Address: 'w5CitizenAccount',
      name: '账户5',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    );
    final wallet = _FakeWallet(account: account);
    final signing = _FakeSigning();
    final request = await _request(
      encoding.sdk,
      action: CitizenQrActions.citizenIdentity,
      payload: _validAuthorizationBytes(),
    );
    final prep = await service.prepare(
      request,
      null,
      requiredAccount: account,
      getWalletState: (wallet).getWalletState,
    );
    await service.sign(prep, null, null, payloadSigner: (signing).sign);
    expect(prep.account.accountIndex, 5);
    expect(signing.signedAccountId, account.accountId);
    // 防重放三件套必须原样解出来并展示，不能只是"跳过了外层字节"。 / The anti-replay three-piece set must be solved and displayed as it is, and it can't just "skip the outer byte".
    expect(prep.decoded.genesisHashHex, '0x${'aa' * 32}');
    expect(prep.decoded.expectedIdentityVersion, _expectedIdentityVersion);
    expect(prep.decoded.authorizationExpiresAt, _authorizationExpiresAt);
  });
}

// 验证占号换绑模板、当前账户和防重放字段及过期范围。 / Verify the account replacement template, the current account and the anti-replay field and the expiration range.

const _cid = 'CN220-CTZN2-198805200-2026';

CitizenWalletStateAccount _accountSigning({
  int index = 0,
  int accountByte = 0xab,
}) => CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 0,
  accountIndex: index,
  accountId: '0x${_hexByte(accountByte) * 32}',
  cc58Address: 'w5FhTestAddress',
  name: '账户$index',
  createdAtMillis: BigInt.zero,
  isDefault: index == 0,
);

class _OccupyFakeWallet extends TestWalletReads {
  _OccupyFakeWallet({this.currentAccount});

  final CitizenWalletStateAccount? currentAccount;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: currentAccount == null
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: BigInt.one,
          hotProfile: null,
          accounts: currentAccount == null ? const [] : [currentAccount!],
        ),
      );
}

// 仅提供业务所假定的外部签名结果，协议编码与解析仍经真实Core。 / Only provide the external signature results assumed by the business, and the protocol coding and parsing are still through the real Core.
class _OccupyFakeSigning {
  String? signedAccountId;
  Uint8List? signedPayload;
  final List<String> signedAccountIds = <String>[];
  final List<Uint8List> signedPayloads = <Uint8List>[];

  Future<Uint8List> sign(
    String accountId,
    Uint8List payload,
    int action,
    BuildContext? context,
  ) async {
    signedAccountId = accountId;
    signedPayload = Uint8List.fromList(payload);
    signedAccountIds.add(accountId);
    signedPayloads.add(Uint8List.fromList(payload));
    return Uint8List(64);
  }
}

String _hexByte(int value) => value.toRadixString(16).padLeft(2, '0');

List<int> _occupyU64Le(int value) =>
    List<int>.generate(8, (index) => (value >> (index * 8)) & 0xff);

List<int> _occupyTemplate({int backupFlag = 0, required int expiresAt}) => [
  ...List<int>.filled(32, 0x44),
  _cid.length << 2,
  ..._cid.codeUnits,
  ...List<int>.filled(32, 0xab),
  ...List<int>.filled(32, 0x66),
  ...List<int>.filled(32, 0x77),
  backupFlag,
  ..._occupyU64Le(expiresAt),
];

List<int> _rebindTemplate({
  int slot = 0,
  int targetByte = 0xab,
  required int expiresAt,
}) => [
  ...List<int>.filled(32, 0x44),
  _cid.length << 2,
  ..._cid.codeUnits,
  slot,
  ...List<int>.filled(32, 0x55),
  ...List<int>.filled(32, targetByte),
  1, ...List<int>.filled(32, 0x55),
  0, 0,
  ..._occupyU64Le(expiresAt),
];

/// 合成授权模板交由真实SDK编码；测试不持有App协议实现。 / The synthetic authorization template is handed over to the real SDK coding; the test does not hold the App protocol implementation.
Future<CitizenQrDocument> _occupyRequest(
  CitizenSdk qr, {
  int? action,
  List<int>? payload,
  required int expiresAt,
}) async {
  final actualAction = action ?? CitizenQrActions.citizenOccupy;
  final authorization =
      payload ??
      (actualAction == CitizenQrActions.citizenOccupy
          ? _occupyTemplate(expiresAt: expiresAt)
          : _rebindTemplate(expiresAt: expiresAt));
  final encoded = await qr.encodeDocument(
    CitizenQrContent.signRequest(
      requestId: 'citizen-occupy-req-000001',
      expiresAt: BigInt.from(expiresAt),
      action: actualAction,
      reviewPayload: Uint8List.fromList(authorization),
    ),
  );
  return (await qr.parseForPurpose(
    encoded.canonicalText,
    CitizenQrScanPurpose.signingRequest,
  )).document;
}

void suite113() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final encoding = TestCitizenSdkHarness();

  late CitizenOccupySignService service;
  late int expiresAt;
  setUp(() {
    expiresAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 +
        maxQrRequestLifetimeSeconds;
    service = CitizenOccupySignService(qr: encoding.sdk);
  });

  test('SDK占号与换绑公开动作保留原QR_V1数值', () {
    expect(CitizenQrActions.citizenOccupy, 10);
    expect(CitizenQrActions.citizenRebind, 11);
  });

  test('prepare 严格解出占号完整授权模板并展示全部防重放字段', () async {
    final prep = await service.prepare(
      await _occupyRequest(encoding.sdk, expiresAt: expiresAt),
      _accountSigning(),
    );
    expect(prep.cidNumber, _cid);
    expect(prep.isOccupy, isTrue);
    expect(prep.genesisHash, '0x${'44' * 32}');
    expect(prep.currentAccountId, isNull);
    expect(prep.expiresAt, BigInt.from(expiresAt));
    expect(prep.account.accountId, '0x${'ab' * 32}');
  });

  test('prepare 严格解出换绑当前账户和有效期', () async {
    final prep = await service.prepare(
      await _occupyRequest(
        encoding.sdk,
        expiresAt: expiresAt,
        action: CitizenQrActions.citizenRebind,
      ),
      _accountSigning(),
    );
    expect(prep.isOccupy, isFalse);
    expect(prep.cidNumber, _cid);
    expect(prep.genesisHash, '0x${'44' * 32}');
    expect(prep.currentAccountId, '0x${'55' * 32}');
    expect(prep.expiresAt, BigInt.from(expiresAt));
  });

  test('非占号/换绑动作即拒', () async {
    final encoded = await encoding.sdk.encodeDocument(
      CitizenQrContent.signRequest(
        requestId: 'citizen-identity-req-0001',
        signerAccountId: '0x${'11' * 32}',
        reviewPayload: Uint8List.fromList([1, 2, 3, 4]),
        action: CitizenQrActions.citizenIdentity,
        expiresAt: BigInt.from(expiresAt),
      ),
    );
    final request = (await encoding.sdk.parseForPurpose(
      encoded.canonicalText,
      CitizenQrScanPurpose.signingRequest,
    )).document;
    await expectLater(
      service.prepare(request, _accountSigning()),
      throwsA(isA<CitizenOccupySignException>()),
    );
  });

  test('旧 CID-only 载荷即拒，不恢复末尾追加账户协议', () async {
    await expectLater(
      service.prepare(
        await _occupyRequest(
          encoding.sdk,
          expiresAt: expiresAt,
          payload: [_cid.length << 2, ..._cid.codeUnits],
        ),
        _accountSigning(),
      ),
      throwsA(isA<CitizenOccupySignException>()),
    );
  });

  test('外层 e 与内层 expires_at 不一致即拒', () async {
    await expectLater(
      service.prepare(
        await _occupyRequest(
          encoding.sdk,
          expiresAt: expiresAt,
          payload: _occupyTemplate(expiresAt: expiresAt - 1),
        ),
        _accountSigning(),
      ),
      throwsA(
        isA<CitizenOccupySignException>().having(
          (error) => error.message,
          'message',
          contains('过期时间'),
        ),
      ),
    );
  });

  test('零账户、尾字节、非法副账户标记和非法换绑槽位均拒绝', () async {
    final zeroAccount = _occupyTemplate(expiresAt: expiresAt)
      ..fillRange(32 + 1 + _cid.length, 32 + 1 + _cid.length + 32, 0);
    final malformed = <List<int>>[
      zeroAccount,
      [..._occupyTemplate(expiresAt: expiresAt), 0xff],
      _occupyTemplate(backupFlag: 1, expiresAt: expiresAt),
      _rebindTemplate(slot: 3, expiresAt: expiresAt),
    ];
    for (var index = 0; index < malformed.length; index++) {
      await expectLater(
        service.prepare(
          await _occupyRequest(
            encoding.sdk,
            expiresAt: expiresAt,
            action: index == malformed.length - 1
                ? CitizenQrActions.citizenRebind
                : CitizenQrActions.citizenOccupy,
            payload: malformed[index],
          ),
          _accountSigning(),
        ),
        throwsA(isA<CitizenOccupySignException>()),
        reason: 'malformed template #$index must reject',
      );
    }
  });

  test('换绑选择账户与 current_account_id 相同即拒', () async {
    await expectLater(
      service.prepare(
        await _occupyRequest(
          encoding.sdk,
          expiresAt: expiresAt,
          action: CitizenQrActions.citizenRebind,
          payload: _rebindTemplate(targetByte: 0x55, expiresAt: expiresAt),
        ),
        _accountSigning(accountByte: 0x55),
      ),
      throwsA(
        isA<CitizenOccupySignException>().having(
          (error) => error.message,
          'message',
          contains('不得与当前绑定账户相同'),
        ),
      ),
    );
  });

  test('账户卡锁定的子账户按原始完整占号授权签名', () async {
    final account = _accountSigning(index: 5);
    final signing = _OccupyFakeSigning();
    final prep = await service.prepare(
      await _occupyRequest(encoding.sdk, expiresAt: expiresAt),
      account,
    );
    await service.sign(prep, null, null, payloadSigner: (signing).sign);
    expect(prep.account.accountIndex, 5);
    expect(signing.signedAccountId, account.accountId);
    final exactAuthorization = _occupyTemplate(expiresAt: expiresAt);
    expect(
      signing.signedPayload,
      (await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidOccupy,
          scalePayload: Uint8List.fromList(exactAuthorization),
        ),
      )),
    );
  });

  test('注册局换绑在同一次扫码中收集当前与新账户对同一授权的双签名', () async {
    final newAccount = _accountSigning(accountByte: 0xab);
    final currentAccount = _accountSigning(accountByte: 0x55);
    final wallet = _OccupyFakeWallet(currentAccount: currentAccount);
    final signing = _OccupyFakeSigning();
    final prep = await service.prepare(
      await _occupyRequest(
        encoding.sdk,
        expiresAt: expiresAt,
        action: CitizenQrActions.citizenRebind,
      ),
      newAccount,
      null,
      (wallet).getWalletState,
    );

    expect(prep.currentAccount?.accountId, currentAccount.accountId);
    final raw = await service.sign(
      prep,
      null,
      null,
      payloadSigner: (signing).sign,
    );
    expect(signing.signedAccountIds, <String>[
      newAccount.accountId,
      currentAccount.accountId,
    ]);

    final exactAuthorization = _rebindTemplate(expiresAt: expiresAt);
    expect(
      signing.signedPayloads[0],
      (await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidAdminRebind,
          scalePayload: Uint8List.fromList(exactAuthorization),
        ),
      )),
    );
    expect(
      signing.signedPayloads[1],
      (await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: Uint8List.fromList(exactAuthorization),
        ),
      )),
    );

    final response = await encoding.sdk.parseQr(raw);
    expect(response.signerAccountId, newAccount.accountId);
    expect(response.currentAccountId, currentAccount.accountId);
    expect(response.currentAccountSignature, Uint8List(64));
  });

  test('当前钱包不在本机时注册局仍可强制换绑，但响应不伪造当前账户签名', () async {
    final wallet = _OccupyFakeWallet();
    final signing = _OccupyFakeSigning();
    final prep = await service.prepare(
      await _occupyRequest(
        encoding.sdk,
        expiresAt: expiresAt,
        action: CitizenQrActions.citizenRebind,
      ),
      _accountSigning(accountByte: 0xab),
      null,
      (wallet).getWalletState,
    );
    expect(prep.currentAccount, isNull);

    final response = await encoding.sdk.parseQr(
      await service.sign(prep, null, null, payloadSigner: (signing).sign),
    );
    expect(signing.signedAccountIds, <String>['0x${'ab' * 32}']);
    expect(response.currentAccountId, isNull);
    expect(response.currentAccountSignature, isNull);
  });
}

// 验证身份完整授权审阅、公开字段及状态日期边界。 / Verify the identity complete authorization review, public field and status date boundary.

/// 公民实际签名覆盖的完整授权字节(与链端 `CitizenIdentityAuthorization` 一致): / The complete authorization byte covered by the citizen's actual signature (consistent with the chain `CitizenIdentityAuthorization`):
/// genesis_hash(32) || payload || expected_identity_version(u64le) ||
/// expires_at(u64le)。三者分别锁链身份、锁身份版本、锁授权时间窗。 / expires_at(u64le). The three are chain identity, identity version, and authorization time window respectively.
Uint8List wrapAuthorization(
  List<int> payloadBytes, {
  int identityVersion = 3,
  int expiresAt = 1800000000,
}) {
  void pushU64Le(List<int> out, int value) {
    for (var i = 0; i < 8; i++) {
      out.add((value >> (i * 8)) & 0xff);
    }
  }

  final out = <int>[
    ...List.filled(32, 0x11), // genesis_hash
    ...payloadBytes,
  ];
  pushU64Le(out, identityVersion);
  pushU64Le(out, expiresAt);
  return Uint8List.fromList(out);
}

/// 按 onstate `build_voting_identity_payload` 的字节布局构造裸载荷: / Construct the bare load according to the byte layout of onstate `build_voting_identity_payload`:
/// compact(len)+cid || publicKey(32) || valid_from(u32le) ||
/// valid_until(u32le) || status(1) || compact+province || compact+city ||
/// compact+town。长度均 < 64,compact 恒为单字节 len<<2。 / Compact+town. The length is < 64, and compact is always a single-byte len<<2.
Uint8List buildVotingPayloadRaw({
  String cidNumber = 'BJ110198512345678',
  int? publicKeyByte,
  int validFrom = 20260101,
  int validUntil = 20360101,
  int status = 0,
  String province = '11',
  String city = '01',
  String town = '001',
}) {
  final out = <int>[];
  void pushVec(String text) {
    final bytes = utf8.encode(text);
    out.add(bytes.length << 2);
    out.addAll(bytes);
  }

  void pushU32Le(int value) {
    out.addAll([
      value & 0xff,
      (value >> 8) & 0xff,
      (value >> 16) & 0xff,
      (value >> 24) & 0xff,
    ]);
  }

  pushVec(cidNumber);
  out.addAll(List.filled(32, publicKeyByte ?? 0xaa));
  pushU32Le(validFrom);
  pushU32Le(validUntil);
  out.add(status);
  pushVec(province);
  pushVec(city);
  pushVec(town);
  return Uint8List.fromList(out);
}

/// 解码入口收的是完整授权字节，故夹具默认返回已包壳的形态。 / The decoding entrance receives complete authorization bytes, so fixtures return the form of the shell by default.
Uint8List buildPayload({
  String cidNumber = 'BJ110198512345678',
  int? publicKeyByte,
  int validFrom = 20260101,
  int validUntil = 20360101,
  int status = 0,
  String province = '11',
  String city = '01',
  String town = '001',
}) => wrapAuthorization(
  buildVotingPayloadRaw(
    cidNumber: cidNumber,
    publicKeyByte: publicKeyByte,
    validFrom: validFrom,
    validUntil: validUntil,
    status: status,
    province: province,
    city: city,
    town: town,
  ),
);

Uint8List buildCandidatePayload() {
  final out = <int>[...buildVotingPayloadRaw()];
  void pushVec(String text) {
    final bytes = utf8.encode(text);
    out.add(bytes.length << 2);
    out.addAll(bytes);
  }

  pushVec('11');
  pushVec('01');
  pushVec('002');
  pushVec('测');
  pushVec('试公民');
  out.add(1);
  // 出生日期字段birth_date：小端u32，格式为YYYYMMDD，示例值20000131。 / birth_date: u32 YYYYMMDD(LE),20000131。
  const birthDate = 20000131;
  out.addAll([
    birthDate & 0xff,
    (birthDate >> 8) & 0xff,
    (birthDate >> 16) & 0xff,
    (birthDate >> 24) & 0xff,
  ]);
  return wrapAuthorization(out);
}

void suite94() {
  // 直接验证扫码审阅结果，不在身份对象里重新拼装中文字段。
  Map<String, String> review(Uint8List payload) {
    final result = QrReviewService(context: ReviewContext(
      networkByGenesis: (_) => null,
      encodeAddress: (_, _) => throw StateError('未知链无地址前缀'),
    )).verifyPayload(SignReviewRequest(
      action: CitizenQrActions.citizenIdentity, payloadBytes: payload,
      signerAccountId: '0x${'aa' * 32}', expiresAt: 1800000000,
    ));
    expect(result.canSign, isTrue, reason: result.rejectReason);
    return {for (final row in result.entries) row.label: row.value};
  }

  group('VotingIdentityConsentPayload.decode', () {
    test('解码完整载荷并生成中文确认条目', () {
      final decoded = VotingIdentityConsentPayload.decode(
        testCitizenNetwork,
        buildPayload(),
      );

      expect(decoded, isNotNull);
      expect(decoded!.cidLevel, CitizenIdentityConsentLevel.voting);
      expect(decoded.cidNumber, 'BJ110198512345678');
      expect(decoded.accountId, '0x${'aa' * 32}');
      expect(
        decoded.accountAddress,
        citizenCc58FromAccountIdBytes(
          testCitizenNetwork,
          List.filled(32, 0xaa),
        ),
      );
      expect(decoded.statusNormal, isTrue);
      expect(decoded.provinceCode, '11');
      expect(decoded.cityCode, '01');
      expect(decoded.townCode, '001');

      final entries = review(buildPayload());
      expect(entries['护照有效期'], '2026-01-01 至 2036-01-01');
      expect(entries['身份状态'], '正常');
      expect(entries['居住地'], '11 / 01 / 001');
      // 中文标签必须全量存在,禁止英文 key 直出。 / Chinese labels must exist in full quantity, and English keys are prohibited from coming out directly.
      expect(entries['身份CID号'], decoded.cidNumber);
      expect(entries['账户'], decoded.accountId);
      expect(entries['签名账户'], decoded.accountId);
    });

    test('解码参选身份载荷并展示额外公开档案字段', () {
      final decoded = VotingIdentityConsentPayload.decode(
        testCitizenNetwork,
        buildCandidatePayload(),
      );

      expect(decoded, isNotNull);
      expect(decoded!.cidLevel, CitizenIdentityConsentLevel.candidate);
      expect(decoded.isCandidate, isTrue);
      expect(decoded.birthProvinceCode, '11');
      expect(decoded.birthCityCode, '01');
      expect(decoded.birthTownCode, '002');
      expect(decoded.familyName, '测');
      expect(decoded.givenName, '试公民');
      expect(decoded.citizenSexLabel, '女');
      expect(decoded.birthDate, 20000131);

      final entries = review(buildCandidatePayload());
      expect(entries['身份类型'], '参选身份');
      expect(entries['出生地'], '11 / 01 / 002');
      expect(entries['出生日期'], '2000-01-31');
      expect(entries['姓'], '测');
      expect(entries['名'], '试公民');
      expect(entries['公民性别'], '女');
    });

    test('注销状态展示为注销', () {
      final decoded = VotingIdentityConsentPayload.decode(
        testCitizenNetwork,
        buildPayload(status: 1),
      );
      expect(decoded, isNotNull);
      expect(decoded!.statusNormal, isFalse);
    });

    test('拒绝未知状态值', () {
      expect(
        VotingIdentityConsentPayload.decode(
          testCitizenNetwork,
          buildPayload(status: 2),
        ),
        isNull,
      );
    });

    test('拒绝有效期倒挂', () {
      expect(
        VotingIdentityConsentPayload.decode(
          testCitizenNetwork,
          buildPayload(validFrom: 20360101, validUntil: 20260101),
        ),
        isNull,
      );
    });

    test('拒绝非法日期', () {
      expect(
        VotingIdentityConsentPayload.decode(
          testCitizenNetwork,
          buildPayload(validFrom: 20261301),
        ),
        isNull,
      );
    });

    test('拒绝截断载荷', () {
      final full = buildPayload();
      final truncated = Uint8List.sublistView(full, 0, full.length - 1);
      expect(
        VotingIdentityConsentPayload.decode(testCitizenNetwork, truncated),
        isNull,
      );
    });

    test('拒绝尾部残留字节', () {
      final withTrailing = Uint8List.fromList([...buildPayload(), 0x00]);
      expect(
        VotingIdentityConsentPayload.decode(testCitizenNetwork, withTrailing),
        isNull,
      );
    });

    test('拒绝空 CID', () {
      final bytes = buildPayload(cidNumber: '');
      expect(
        VotingIdentityConsentPayload.decode(testCitizenNetwork, bytes),
        isNull,
      );
    });
  });
}

// 验证身份事实、最终块闭环、缓存及业务门禁。 / Verify identity facts, final block closed loop, cache and business access control.

void identityStateTests() {
  group('cid_business_gate_test', suite75);
  group('finalized_identity_resolver_test', suite79);
  group('identity_badge_snapshot_store_test', suite80);
  group('myid_service_test', suite85);
}

// 验证CID就绪、未知与未注册区分及并发恢复和身份变化。 / Verify CID readiness, the distinction between unknown and unregistered states, concurrent recovery, and identity changes.

const accountId =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const otherAccountId =
    '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const cidNumber = 'CN220-CTZN2-100000001-2026';
const genesisHash =
    '0xcccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

CitizenWalletStateAccount account(String id) => CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 0,
  accountIndex: 0,
  accountId: id,
  cc58Address: 'w5BekTimvtfYZvFpkDzy7ypqUntPgTbjRFCt9weR8vMgf7o8E',
  name: '当前账户',
  createdAtMillis: BigInt.zero,
  isDefault: true,
);

const binding = IdentityBinding(
  genesisHash: genesisHash,
  cidNumber: cidNumber,

  accountId: accountId,
);

CitizenIdentityChainSnapshot snapshot() => CitizenIdentityChainSnapshot(
  cidNumber: cidNumber,
  accountId: Uint8List.fromList(List<int>.filled(32, 0xaa)),

  votingIdentity: null,
  candidateIdentity: null,
);

class _Current implements CurrentUserContext {
  CurrentUser? value;
  int invalidations = 0;
  _Current(this.value);

  @override
  Future<CurrentUser?> resolve() async => value;

  @override
  void invalidate() => invalidations++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FixedGate implements CidBusinessGate {
  _FixedGate(this.decision);
  CidBusinessDecision decision;
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  @override
  Future<CidBusinessDecision> resolve() async => decision;
}

void suite75() {
  for (final status in [
    CidBusinessStatus.unregistered,
    CidBusinessStatus.unavailable,
  ]) {
    testWidgets('${status.name} 不挂载公民服务业务内容', (tester) async {
      await tester.pumpWidget(
        Provider<CidBusinessGate>.value(
          value: _FixedGate(CidBusinessDecision(status)),
          child: const TestLanguageApp(
            home: CitizenServiceGate(
              title: '用户主页',
              description: '注册后即可查看用户主页。',
              child: Text('受保护的业务内容'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('受保护的业务内容'), findsNothing);
      if (status == CidBusinessStatus.unregistered) {
        expect(find.text('尚未注册'), findsOneWidget);
        expect(find.text('注册'), findsOneWidget);
      } else {
        expect(find.textContaining('暂时无法核实'), findsOneWidget);
        expect(find.text('注册'), findsNothing);
      }
    });
  }

  testWidgets('身份修订后统一引导与业务子页按新门禁结论切换', (tester) async {
    final gate = _FixedGate(
      const CidBusinessDecision(CidBusinessStatus.unregistered),
    );
    await tester.pumpWidget(
      Provider<CidBusinessGate>.value(
        value: gate,
        child: const TestLanguageApp(
          home: CitizenServiceGate(
            title: '内容详情',
            description: '注册后即可查看内容。',
            child: Text('已授权内容'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('尚未注册'), findsOneWidget);
    gate.decision = const CidBusinessDecision(
      CidBusinessStatus.ready,
      cidNumber: cidNumber,
    );
    gate.revision.value++;
    await tester.pump();
    await tester.pump();
    expect(find.text('已授权内容'), findsOneWidget);
    gate.decision = const CidBusinessDecision(CidBusinessStatus.unregistered);
    gate.revision.value++;
    await tester.pump();
    await tester.pump();
    expect(find.text('尚未注册'), findsOneWidget);
    expect(find.text('已授权内容'), findsNothing);
  });

  test('业务门禁只读取当前本机身份，缺缓存与确认无 CID 分开', () async {
    final current = _Current(null);
    final revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);
    final gate = CidBusinessGate(
      currentUserContext: current,
      revision: revision,
    );
    expect((await gate.resolve()).status, CidBusinessStatus.noWallet);

    current.value = CurrentUser(account: account(accountId), binding: null);
    expect((await gate.resolve()).status, CidBusinessStatus.unavailable);

    current.value = CurrentUser(
      account: account(accountId),
      binding: null,
      verifiedUnregistered: true,
    );
    expect((await gate.resolve()).status, CidBusinessStatus.unregistered);

    current.value = CurrentUser(account: account(accountId), binding: binding);
    final ready = await gate.resolve();
    expect(ready.status, CidBusinessStatus.ready);
    expect(ready.cidNumber, cidNumber);
    expect(current.invalidations, 0);
  });
}

// 验证最终身份闭环、同次验真合并及账户和修订切换隔离。 / Verification of the final identity closed-loop, simultaneous verification merger, and account and revision switching isolation.

const _account0 =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _account5 =
    '0x5555555555555555555555555555555555555555555555555555555555555555';

/// 金标：链上创世 `CidRegistry[CN220-CTZN2-198805200-2026]` 逐字节实测值 / Golden fixtures: On-chain Genesis `CidRegistry[CN220-CTZN2-198805200-2026]` Byte-by-byte actual measurement value
/// （2026-07-31 于 127.0.0.1:9944 finalized 读出，共 67 字节）。 / (Read out on 2026-07-31 at 127.0.0.1:9944 finalized, a total of 67 bytes).
///
/// registrar "ZS001-FRG07-249474503-2026" | commitment 32B | 省码空 | 市码空 / Registrar "ZS001-FRG07-249474503-2026" | commitment 32B | provincial code blank | city code blank
/// | status=Active | registered_at=0 | revoked_at=None。
const _genesisCidRecordHex =
    '685a533030312d46524730372d3234393437343530332d323032'
    '3693c7cc569ee4c38bead016a83ffd5e76d1c6a628555b55805cf18d3f06779a66'
    '0000000000000000';

const _genesisCid = 'CN220-CTZN2-198805200-2026';
const _genesisAccountId =
    '0x0cb1d05c0c9c7f05679b60d6f24c7e5719a3985264e41c5e899d4822dca4b06b';

final _genesisDefaultAccount = CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 1,
  accountIndex: 0,
  name: '钱包1',
  cc58Address: 'cc58-genesis',
  accountId: _genesisAccountId,
  createdAtMillis: BigInt.zero,
  isDefault: true,
);

final _default0 = CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.hot,
  walletIndex: 1,
  accountIndex: 0,
  name: '账户0',
  cc58Address: 'cc58-0',
  accountId: _account0,
  createdAtMillis: BigInt.zero,
  isDefault: true,
);

final _default5 = CitizenWalletStateAccount(
  signMode: CitizenWalletSignMode.cold,
  walletIndex: 2,
  accountIndex: null,
  name: '冷账户5',
  cc58Address: 'cc58-5',
  accountId: _account5,
  createdAtMillis: BigInt.zero,
  isDefault: true,
);

CitizenIdentityChainSnapshot _anonSnapshot() => CitizenIdentityChainSnapshot(
  cidNumber: 'CID-TEST-0001',
  accountId: Uint8List(32),

  votingIdentity: null,
  candidateIdentity: null,
);

void suite79() {
  ({FinalizedIdentityResolver resolver, _FakeReader reader}) resolver({
    CitizenWalletStateAccount? account,
    bool noAccount = false,
    Map<String, CitizenIdentityChainSnapshot> chain = const {},
    String? throwFor,
  }) {
    final reader = _FakeReader(chain, throwFor: throwFor);
    return (
      resolver: (() {
        final reads0 = _FakeWalletState(
          noAccount ? null : account ?? _default0,
        );
        return FinalizedIdentityResolver(
          getWalletState: reads0.getWalletState,
          chainReader: reader,
        );
      })(),
      reader: reader,
    );
  }

  test('共享会员批次未就绪时只读取当前账户身份，不等待整批刷新', () async {
    final reader = _FakeReader({_account0: _anonSnapshot()});
    final reads = _FakeWalletState(_default0);
    final subject = FinalizedIdentityResolver(
      getWalletState: reads.getWalletState,
      chainReader: reader,
    );
    final result = await subject.resolve();
    expect(result!.snapshot!.cidNumber, 'CID-TEST-0001');
    expect(reader.calls, [_account0]);
  });

  test('同账户同版本并发验真合并，完成后的新操作重新验真', () async {
    final reader = _DelayedReader();
    final subject = (() {
      final reads0 = _FakeWalletState(_default0);
      return FinalizedIdentityResolver(
        getWalletState: reads0.getWalletState,
        chainReader: reader,
      );
    })();
    final first = subject.resolve();
    final second = subject.resolve();
    await reader.started.future;
    expect(reader.calls, 1);
    reader.answer.complete(null);
    await Future.wait([first, second]);
    await subject.resolve();
    expect(reader.calls, 2);
  });

  test('查询期间切换账户或身份版本，旧结果必须拒绝', () async {
    final reader = _DelayedReader();
    final wallet = _FakeWalletState(_default0);
    final revision = ValueNotifier(0);
    final subject = FinalizedIdentityResolver(
      getWalletState: wallet.getWalletState,
      chainReader: reader,
      identityRevision: revision,
    );
    final first = subject.resolve();
    final rejected = expectLater(first, throwsStateError);
    await reader.started.future;
    wallet.account = _default5;
    wallet.walletRevision += BigInt.one;
    revision.value++;
    reader.answer.complete(null);
    await rejected;
    revision.dispose();
  });

  test('身份验证失败不留下可复用的完成授权', () async {
    final reader = _DelayedReader();
    final subject = (() {
      final reads0 = _FakeWalletState(_default0);
      return FinalizedIdentityResolver(
        getWalletState: reads0.getWalletState,
        chainReader: reader,
      );
    })();
    final first = subject.resolve();
    final rejected = expectLater(first, throwsStateError);
    await reader.started.future;
    reader.answer.completeError(StateError('测试断网'));
    await rejected;
    await expectLater(subject.resolve(), throwsStateError);
    expect(reader.calls, 2);
  });

  test('默认账户绑 CID → 当前用户命中且只读取该账户一次', () async {
    final fixture = resolver(chain: {_account0: _anonSnapshot()});
    final r = await fixture.resolver.resolve();
    expect(r, isNotNull);
    expect(r!.accountId, _account0);
    expect(r.isRegistered, isTrue);
    expect(fixture.reader.calls, [_account0]);
  });

  test('默认账户无 CID 时保持访客，禁止扫描另一个有 CID 的账户', () async {
    final fixture = resolver(chain: {_account5: _anonSnapshot()});
    final r = await fixture.resolver.resolve();
    expect(r!.accountId, _account0);
    expect(r.isRegistered, isFalse);
    expect(r.snapshot, isNull);
    expect(fixture.reader.calls, [_account0]);
  });

  test('冷钱包也可成为默认账户并解析其 CID', () async {
    final fixture = resolver(
      account: _default5,
      chain: {_account5: _anonSnapshot()},
    );
    final r = await fixture.resolver.resolve();
    expect(r!.accountId, _account5);
    expect(r.isRegistered, isTrue);
    expect(fixture.reader.calls, [_account5]);
  });

  test('没有任何默认账户 → null', () async {
    final r = await resolver(noAccount: true).resolver.resolve();
    expect(r, isNull);
  });

  test('链读异常上抛,绝不吞成访客/未注册', () async {
    await expectLater(
      resolver(throwFor: _account0).resolver.resolve(),
      throwsA(isA<StateError>()),
    );
  });

  test('按 CID 读取绑定锚定同一 finalized 区块并校验双向闭环', () async {
    const cidNumber = 'CN220-CTZN2-100000001-2026';
    final accountId = Uint8List.fromList(List<int>.filled(32, 0xaa));
    final cidScale = CitizenIdentityChainReader.encodeBoundedBytes(
      cidNumber.codeUnits,
    );
    final chainRpc = _BindingChain(<String, Uint8List>{
      _identityKey('AccountIdByCid', cidScale): accountId,
      _identityKey('CidRegistry', cidScale): _activeCidRecord(),

      _identityKey('CidByAccountId', accountId):
          CitizenIdentityChainReader.encodeBoundedBytes(cidNumber.codeUnits),
    });

    final result = await CitizenIdentityChainReader(
      getRuntimeContext: TestSdkBoundary.runtimeContext,
      getFinalizedHead: chainRpc.getFinalizedHead,
      getStorageBatch: chainRpc.getStorageBatch,
      getStorage: chainRpc.getStorage,
    ).readBindingByCidNumber(cidNumber);

    expect(result, isNotNull);
    expect(result!.accountIdText, citizenAccountIdFromBytes(accountId));
    expect(chainRpc.blockHashes.toSet(), {
      '0x${List<String>.filled(32, '00').join()}',
    });
  });

  test('按 CID 读取时反向账户映射不一致必须失败关闭', () async {
    const cidNumber = 'CN220-CTZN2-100000001-2026';
    final accountId = Uint8List.fromList(List<int>.filled(32, 0xbb));
    final cidScale = CitizenIdentityChainReader.encodeBoundedBytes(
      cidNumber.codeUnits,
    );
    final chainRpc = _BindingChain(<String, Uint8List>{
      _identityKey('AccountIdByCid', cidScale): accountId,
      _identityKey('CidRegistry', cidScale): _activeCidRecord(),

      _identityKey('CidByAccountId', accountId):
          CitizenIdentityChainReader.encodeBoundedBytes('OTHER-CID'.codeUnits),
    });

    final result = await CitizenIdentityChainReader(
      getRuntimeContext: TestSdkBoundary.runtimeContext,
      getFinalizedHead: chainRpc.getFinalizedHead,
      getStorageBatch: chainRpc.getStorageBatch,
      getStorage: chainRpc.getStorage,
    ).readBindingByCidNumber(cidNumber);

    expect(result, isNull);
  });

  group('CidRecord 解析', () {
    test('创世金标:居住省/市码为空的 Active 记录判 Active', () {
      final record = hexToBytes(_genesisCidRecordHex);
      expect(record.length, 67);
      expect(CitizenIdentityChainReader.cidRecordIsActive(record), isTrue);
    });

    test('居住省/市码非空同样判 Active', () {
      final record = Uint8List.fromList([
        ..._bounded('FEDERAL_REGISTRY-CID'),
        ...List<int>.filled(32, 7),
        ..._bounded('GD'),
        ..._bounded('0755'),
        0,
        1,
        0,
        0,
        0,
        0,
      ]);
      expect(CitizenIdentityChainReader.cidRecordIsActive(record), isTrue);
    });

    test('记录不存在判非 Active,不抛异常', () {
      expect(CitizenIdentityChainReader.cidRecordIsActive(null), isFalse);
    });

    test('status=Revoked 判非 Active', () {
      final record = hexToBytes(_genesisCidRecordHex);
      record[61] = 1; // CidRecordStatus::Revoked
      expect(CitizenIdentityChainReader.cidRecordIsActive(record), isFalse);
    });

    test('Active 却带撤销块号 → 自相矛盾判非 Active', () {
      final record = Uint8List.fromList([
        ...hexToBytes(_genesisCidRecordHex).sublist(0, 66),
        1, 9, 0, 0, 0, // 撤销块号为Some(9)。 / revoked_at = Some(9)
      ]);
      expect(CitizenIdentityChainReader.cidRecordIsActive(record), isFalse);
    });

    test('布局截断上抛,绝不吞成非 Active', () {
      expect(
        () => CitizenIdentityChainReader.cidRecordIsActive(
          hexToBytes(_genesisCidRecordHex).sublist(0, 62),
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('尾随字节非法上抛', () {
      expect(
        () => CitizenIdentityChainReader.cidRecordIsActive(
          Uint8List.fromList([...hexToBytes(_genesisCidRecordHex), 0]),
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('创世匿名身份端到端', () {
    Map<String, Uint8List> genesisStorage() {
      final accountId = citizenAccountIdBytes(_genesisAccountId);
      final cidScale = CitizenIdentityChainReader.encodeBoundedBytes(
        _genesisCid.codeUnits,
      );
      // VotingIdentityByCid / CandidateIdentityByCid 故意缺席 = 匿名已注册。 / VotingIdentityByCid / CandidateIdentityByCid Intentionally absent = anonymously registered.
      return <String, Uint8List>{
        _identityKey(
          'CidByAccountId',
          accountId,
        ): CitizenIdentityChainReader.encodeBoundedBytes(
          _genesisCid.codeUnits,
        ),
        _identityKey('AccountIdByCid', cidScale): accountId,
        _identityKey('CidRegistry', cidScale): hexToBytes(_genesisCidRecordHex),

      };
    }

    test('readByAccountId 命中匿名快照', () async {
      final snapshot = await (() {
        final reads0 = _BindingChain(genesisStorage());
        return CitizenIdentityChainReader(
          getRuntimeContext: TestSdkBoundary.runtimeContext,
          getFinalizedHead: reads0.getFinalizedHead,
          getStorageBatch: reads0.getStorageBatch,
          getStorage: reads0.getStorage,
        );
      })().readByAccountId(_genesisAccountId);

      expect(snapshot, isNotNull);
      expect(snapshot!.cidNumber, _genesisCid);
      expect(snapshot.isAnonymous, isTrue);
    });

    test('门禁判据 isRegistered = true(不再误判未注册)', () async {
      final r = await (() {
        final reads0 = _FakeWalletState(_genesisDefaultAccount);
        return FinalizedIdentityResolver(
          getWalletState: reads0.getWalletState,
          chainReader: (() {
            final reads0 = _BindingChain(genesisStorage());
            return CitizenIdentityChainReader(
              getRuntimeContext: TestSdkBoundary.runtimeContext,
              getFinalizedHead: reads0.getFinalizedHead,
              getStorageBatch: reads0.getStorageBatch,
              getStorage: reads0.getStorage,
            );
          })(),
        );
      })().resolve();

      expect(r, isNotNull);
      expect(r!.accountId, _genesisAccountId);
      expect(r.isRegistered, isTrue);
    });
  });
}

List<int> _bounded(String value) =>
    CitizenIdentityChainReader.encodeBoundedBytes(value.codeUnits);

/// 链上真实形态的 Active `CidRecord`。 / Active `CidRecord` in the real form on the chain.
///
/// 居住省码/市码**恒为空**：创世 `initial_cid_bindings`、`self_occupy_cid` 与 / Residence province code/city code **Hengweikong**: Genesis `initial_cid_bindings`, `self_occupy_cid` and
/// 注册局占号都写 `AreaCodeBound::default()`。夹具必须照此，写非空省市码会让 / The account number of the registry is written `AreaCodeBound::default()`. Fixtures must be as follows, and writing non-empty province and city code will let
/// 「空 BoundedVec 解析」这条真实路径永远测不到。 / The real path of "empty BoundedVec analysis" can never be measured.
Uint8List _activeCidRecord() => Uint8List.fromList([
  ..._bounded('FEDERAL_REGISTRY-CID'),
  ...List<int>.filled(32, 7), // 身份承诺值 / commitment
  0, // residence_province_code 空 / residence_province_code empty
  0, // residence_city_code 空 / residence_city_code empty
  0, // 状态为有效：status=Active。 / status = Active
  1, 0, 0, 0, // registered_at
  0, // 无撤销块号：revoked_at = None / revoked_at = None
]);

String _identityKey(String storageName, Uint8List data) {
  final key = [
    ...CitizenScale.storagePrefix('Identity', storageName),
    ...CitizenScale.blake2b128(data),
    ...data,
  ];
  return '0x${bytesToHex(key)}';
}

class _FakeWalletState extends TestWalletReads {
  _FakeWalletState(this.account);
  CitizenWalletStateAccount? account;
  BigInt walletRevision = BigInt.one;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: account == null
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: walletRevision,
          hotProfile: null,
          accounts: account == null ? const [] : [account!],
        ),
      );
}

class _FakeReader extends CitizenIdentityChainReader {
  _FakeReader(this._chain, {this.throwFor}) : super();
  final Map<String, CitizenIdentityChainSnapshot> _chain;
  final String? throwFor;
  final List<String> calls = <String>[];

  @override
  Future<CitizenIdentityChainSnapshot?> readByAccountId(
    String accountId, {
    CitizenBlockRef? at,
  }) async {
    calls.add(accountId);
    if (accountId == throwFor) throw StateError('chain down');
    return _chain[accountId];
  }
}

class _BindingChain extends TestChainReads {
  _BindingChain(this.storage);

  final Map<String, Uint8List> storage;
  final List<String> blockHashes = <String>[];

  @override
  Future<CitizenBlockRef> getFinalizedHead() async => CitizenBlockRef(
    hash: '0x${'00' * 32}',
    number: BigInt.from(7),
    finality: CitizenBlockFinality.finalized,
  );

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef block, Uint8List key) async {
    blockHashes.add(block.hash);
    return storage[_hex(key)];
  }

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    blockHashes.addAll(List<String>.filled(keys.length, block.hash));
    return keys.map((key) => storage[_hex(key)]).toList(growable: false);
  }

  String _hex(List<int> bytes) =>
      '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
}

class _DelayedReader extends CitizenIdentityChainReader {
  _DelayedReader() : super();
  final started = Completer<void>();
  final answer = Completer<CitizenIdentityChainSnapshot?>();
  int calls = 0;
  @override
  Future<CitizenIdentityChainSnapshot?> readByAccountId(
    String accountId, {
    CitizenBlockRef? at,
  }) {
    calls++;
    if (!started.isCompleted) started.complete();
    return answer.future;
  }
}

// 验证身份快照持久化、CID和账户隔离及损坏或过期拒绝。 / Verify identity snapshot persistence, CID and account isolation and damage or expiration rejection.

void suite80() {
  const cidA = 'GD-CTZN1-000000001-2026';
  const cidB = 'GD-CTZN1-000000002-2026';

  useIsolatedIsar();

  test('同一 CID 代次保留主账户和副账户的已核实展示', () async {
    final members = [
      for (final byte in [0xaa, 0xbb, 0xcc])
        Uint8List.fromList(List<int>.filled(32, byte)),
    ];
    final binding = CitizenBindingChainSnapshot(
      cidNumber: cidA,
      accountId: members.first,

      backups: members.skip(1).toList(),
    );
    final store = IdentityBadgeSnapshotStore();
    for (final account in members) {
      await store.writeVerified(
        accountId: citizenAccountIdFromBytes(account),
        identity: CitizenIdentityChainSnapshot(
          cidNumber: cidA,
          accountId: account,

          votingIdentity: null,
          binding: binding,
        ),
        isCurrent: () => true,
      );
    }
    await (await UserIsar.instance.db()).close();
    for (final account in members) {
      final saved = await store.readForAccountId(
        citizenAccountIdFromBytes(account),
      );
      expect(saved?.identity?.binding?.accounts, members);
    }
  });

  test('完整身份持久化、未注册和换绑结果按账户隔离', () async {
    final a =
            '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        b = '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    CitizenIdentityChainSnapshot snapshot(int byte, int version) =>
        CitizenIdentityChainSnapshot(
          cidNumber: cidA,
          accountId: Uint8List.fromList(List.filled(32, byte)),

          votingIdentity: null,
        );
    final store = IdentityBadgeSnapshotStore();
    await store.writeVerified(
      accountId: a,
      identity: snapshot(0xaa, 1),
      isCurrent: () => true,
    );
    // 真正关闭后重开数据库，不能只用新服务实例证明持久保存。 / After really closing and reopening the database, you can't only use new service instances to prove persistent storage.
    await (await UserIsar.instance.db()).close();
    final reopened = IdentityBadgeSnapshotStore();
    expect((await reopened.readForAccountId(a))?.identity?.cidNumber, cidA);
    await store.writeVerified(
      accountId: b,
      identity: null,
      isCurrent: () => true,
    );
    expect((await reopened.readForAccountId(b))?.verified, isTrue);
    expect((await reopened.readForAccountId(b))?.identity, isNull);
    await store.writeVerified(
      accountId: b,
      identity: snapshot(0xbb, 2),
      isCurrent: () => true,
    );
    expect((await reopened.readForAccountId(a))?.identity, isNull);
    expect((await reopened.read(cidA))?.accountId, b);
    await store.writeVerified(
      accountId: b,
      identity: null,
      isCurrent: () => true,
    );
    expect(await reopened.read(cidA), isNull);
    expect((await reopened.readForAccountId(b))?.verified, isTrue);
  });

  test('过期上下文和损坏完整快照不能覆盖成功数据或伪装未注册', () async {
    final account =
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final store = IdentityBadgeSnapshotStore();
    await store.writeVerified(
      accountId: account,
      identity: CitizenIdentityChainSnapshot(
        cidNumber: cidA,
        accountId: Uint8List.fromList(List.filled(32, 0xaa)),

        votingIdentity: null,
      ),
      isCurrent: () => true,
    );
    await expectLater(
      store.writeVerified(
        accountId: account,
        identity: null,
        isCurrent: () => false,
      ),
      throwsStateError,
    );
    expect((await store.readForAccountId(account))?.cidNumber, cidA);
    await UserIsar.instance.writeTxn((isar) async {
      final row = await isar
          .collection<user_store.Identity>()
          .filter()
          .accountIdEqualTo(account)
          .findFirst();
      row!.identityData = '{broken';
      await isar.collection<user_store.Identity>().put(row);
    });
    expect(await store.readForAccountId(account), isNull);
  });

  test('身份徽章快照按永久 CID 隔离', () async {
    final store = IdentityBadgeSnapshotStore(
      nowProvider: () => DateTime.fromMillisecondsSinceEpoch(1234),
    );

    await store.write(cidNumber: cidA, cidLevel: 'voting');
    await store.write(cidNumber: cidB, cidLevel: 'candidate');

    final citizenA = await store.read(cidA);
    final citizenB = await store.read(cidB);
    expect(citizenA?.cidLevel, 'voting');
    expect(citizenA?.updatedAt, 1234);
    expect(citizenB?.cidLevel, 'candidate');
  });

  test('损坏快照按无展示处理且读取路径不删除事实', () async {
    final store = IdentityBadgeSnapshotStore();
    await UserIsar.instance.writeTxn((isar) async {
      await isar.collection<user_store.Identity>().put(
        user_store.Identity()
          ..cidNumber = cidA
          ..identityData = '{"cid_level":"broken"}'
          ..updatedAt = -1,
      );
    });
    expect(await store.read(cidA), isNull);
    final retained = await UserIsar.instance.read(
      (isar) async => isar
          .collection<user_store.Identity>()
          .filter()
          .cidNumberEqualTo(cidA)
          .findFirst(),
    );
    expect(retained, isNotNull);
    expect(retained?.identityData, '{"cid_level":"broken"}');
  });

  test('不接受非正式身份档', () async {
    final store = IdentityBadgeSnapshotStore();

    await expectLater(
      store.write(cidNumber: cidA, cidLevel: 'admin'),
      throwsArgumentError,
    );
    expect(await store.read(cidA), isNull);
  });
}

// 验证身份验真与绑定先保存后广播、并发合并及失败主动重试。 / Verify that identity proofs and bindings are saved before broadcasting, concurrent requests are coalesced, and failures allow explicit retries.

const _validAccountId =
    '0xd43593c715fdd31c61141abd04a99fd6822c8558854ccde39a5684e7a56da27d';
final _validAddress = citizenCc58FromAccountId(
  testCitizenNetwork,
  _validAccountId,
);

CitizenWalletStateAccount _testAccount({
  required String accountId,
  required String accountAddress,
  required int accountIndex,
  required String name,
  CitizenWalletSignMode mode = CitizenWalletSignMode.hot,
}) => CitizenWalletStateAccount(
  signMode: mode,
  walletIndex: 1,
  accountIndex: accountIndex,
  accountId: accountId,
  cc58Address: accountAddress,
  name: name,
  createdAtMillis: BigInt.zero,
  isDefault: accountIndex == 0,
);

final _aliceWallet = _testAccount(
  accountId: _validAccountId,
  accountAddress: _validAddress,
  accountIndex: 0,
  name: '账户0',
);

void suite85() {
  final core = TestCitizenSdkHarness();
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();

  MyIdService buildService({
    CitizenWalletStateAccount? wallet,
    bool noWallet = false,
    Uint8List? voting,
    Uint8List? candidate,
    bool chainThrows = false,
    bool mismatchWallet = false,
    int cidStatus = 0,
    bool hasCid = false,
    DateTime? now,
  }) {
    final walletManager = _FakeWalletManager(
      noWallet ? null : wallet ?? _aliceWallet,
    );
    final chainRpc = _FakeChain(
      voting: voting,
      candidate: candidate,
      throws: chainThrows,
      mismatchWallet: mismatchWallet,
      cidStatus: cidStatus,
      hasCid: hasCid,
    );
    return (() {
      final reads0 = TestTransactionCalls();
      return MyIdService(
        getWalletState: walletManager.getWalletState,
        signing: core.sdk,
        payloadSigner: walletManager.signPayload,
        accountSecurity: walletManager,
        currentUserContext: _InvalidationCountingIdentityCache(),
        sessionProvider: _UnusedSessionProvider(),
        getFeeSnapshot: chainRpc.getFeeSnapshot,
        getGenesisHash: chainRpc.getGenesisHash,
        getFinalizedHead: chainRpc.getFinalizedHead,
        getAccountBalance: chainRpc.getAccountBalance,
        getStorage: chainRpc.getStorage,
        getStorageBatch: chainRpc.getStorageBatch,
        prepareTransaction: reads0.prepareTransaction,
        executePreparedTransaction: reads0.executePreparedTransaction,
        cancelPreparedTransactionExecution:
            reads0.cancelPreparedTransactionExecution,
        consumePreparedTransactionQrResponse:
            reads0.consumePreparedTransactionQrResponse,
        identityResolver: FinalizedIdentityResolver(
          getWalletState: walletManager.getWalletState,
          chainReader: CitizenIdentityChainReader(
            getFinalizedHead: chainRpc.getFinalizedHead,
            getRuntimeContext: TestSdkBoundary.runtimeContext,
            getStorage: chainRpc.getStorage,
            getStorageBatch: chainRpc.getStorageBatch,
          ),
        ),
        divisionStore: _FakeDivisionStore(),
        badgeSnapshotStore: _FakeBadgeStore(),
        nowProvider: () => now ?? DateTime.utc(2026, 6, 1),
        onChatBindingChanged: (binding, {required existingOnly}) async {
          final ChatRuntime? runtime = existingOnly
              ? null
              : (() => _BindingRuntime())();
          await runtime?.convergeFinalizedBinding(
            ChatBinding.fromIdentity(binding),
          );
        },
      );
    })();
  }

  MyIdService testService({
    CitizenSdk? signing,
    bool useDefaultSigner = false,
    bool sdkSwitchesDefault = true,
    bool reportBinding = false,
    _FakeWalletManager? wallet,
    TestChainReads? chain,
    FinalizedIdentityResolver? identityResolver,
    CitizenIdentityTransaction? identityTransaction,
    CurrentUserContext? currentUserContext,
    int Function()? cidYearProvider,
    IdentityBadgeSnapshotStore? badgeSnapshotStore,
    ChatRuntime? runtime,
    SquareSessionProvider? sessionProvider,
  }) {
    final actualWallet = wallet ?? _FakeWalletManager(_aliceWallet);
    if (identityTransaction is _FakeIdentityTransaction && sdkSwitchesDefault) {
      identityTransaction.onSdkDefaultCommitted = (target) {
        actualWallet._wallet = actualWallet.accounts.singleWhere(
          (a) => a.accountId == target,
        );
        actualWallet.catalogRevision += BigInt.one;
      };
    }
    final actualChain = chain ?? _FakeChain();
    final actualRuntime = runtime ?? _BindingRuntime();
    final receiptDirectory = reportBinding
        ? Directory.systemTemp.createTempSync('binding-report-')
        : null;
    if (receiptDirectory != null) {
      addTearDown(() => receiptDirectory.deleteSync(recursive: true));
    }
    addTearDown(actualRuntime.close);
    return (() {
      final reads0 = TestTransactionCalls();
      return MyIdService(
        getWalletState: actualWallet.getWalletState,
        signing: signing ?? core.sdk,
        registrationNetwork: reportBinding
            ? CitizenNetwork.fromConfiguration(
                'CN',
                Uint8List.fromList(
                  utf8.encode(
                    jsonEncode({
                      'id': 'fixture-chain',
                      'properties': {'genesisHash': '0x${'42' * 32}'},
                    }),
                  ),
                ),
              )
            : null,
        bindingReportStore: receiptDirectory == null
            ? null
            : SystemProtectedRecordStore(
                'registration.json',
                directory: () => receiptDirectory.resolveSymbolicLinks(),
              ),
        payloadSigner: useDefaultSigner ? null : actualWallet.signPayload,
        accountSecurity: actualWallet,
        currentUserContext:
            currentUserContext ?? _InvalidationCountingIdentityCache(),
        identityResolver: identityResolver ?? _FakeIdentityResolver(null),
        sessionProvider: sessionProvider ?? _UnusedSessionProvider(),
        getFeeSnapshot: actualChain.getFeeSnapshot,
        getGenesisHash: actualChain.getGenesisHash,
        getFinalizedHead: actualChain.getFinalizedHead,
        getRuntimeContext: TestSdkBoundary.runtimeContext,
        getAccountBalance: actualChain.getAccountBalance,
        getStorage: actualChain.getStorage,
        getStorageBatch: actualChain.getStorageBatch,
        prepareTransaction: reads0.prepareTransaction,
        executePreparedTransaction: reads0.executePreparedTransaction,
        cancelPreparedTransactionExecution:
            reads0.cancelPreparedTransactionExecution,
        consumePreparedTransactionQrResponse:
            reads0.consumePreparedTransactionQrResponse,
        divisionStore: _FakeDivisionStore(),
        badgeSnapshotStore: badgeSnapshotStore ?? _FakeBadgeStore(),
        identityTransaction: identityTransaction,
        cidYearProvider: cidYearProvider,
        onChatBindingChanged: (binding, {required existingOnly}) async {
          final ChatRuntime? runtime = existingOnly
              ? null
              : (() => actualRuntime)();
          await runtime?.convergeFinalizedBinding(
            ChatBinding.fromIdentity(binding),
          );
        },
      );
    })();
  }

  for (final result in ['registered', 'unregistered', 'network', 'changed']) {
    test('公开身份同步只验真一次且不登记设备，$result保持正确状态', () async {
      final wallet = _FakeWalletManager(_aliceWallet);
      final current = CurrentUserContext(
        getWalletState: wallet.getWalletState,
        accountSecurity: wallet,
      );
      final identity = _registeredIdentity(_validAccountId);
      final resolver = _SyncResolver(
        result == 'unregistered'
            ? FinalizedIdentity(
                accountId: _validAccountId,
                accountAddress: _validAddress,
                snapshot: null,
              )
            : identity,
        failure: result == 'network',
        changed: result == 'changed',
      );
      final sessions = _SyncSessions(identity);
      final service = testService(
        wallet: wallet,
        currentUserContext: current,
        identityResolver: resolver,
        sessionProvider: sessions,
      );
      if (result == 'registered') {
        final state = await service.refreshFinalizedState();
        expect(state.status, isNot(MyIdStatus.queryFailed));
        final synced = service.sync.value;
        expect(synced, isNotNull);
        expect(synced!.accountId, _validAccountId);
        expect(identical(synced.state, state), isTrue);
        expect(await service.isCurrentSync(synced), isTrue);
        wallet.revision.value++;
        expect(await service.isCurrentSync(synced), isFalse);
        expect(sessions.registrations, 0);
        expect(
          (await current.resolve())?.cidNumber,
          identity.snapshot!.cidNumber,
        );
      } else {
        final state = await service.refreshFinalizedState();
        expect(
          state.status,
          result == 'network' || result == 'changed'
              ? MyIdStatus.queryFailed
              : isNot(MyIdStatus.queryFailed),
        );
        expect(sessions.registrations, 0);
        if (result == 'network' || result == 'changed') {
          expect(service.sync.value, isNull);
        } else {
          expect(service.sync.value, isNotNull);
        }
      }
      expect(resolver.reads, 1);
      expect(wallet.signCalls, 0);
    });
  }

  test('同步失败后主动重试可写入绑定，不请求钱包签名或登记', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final resolver = _SyncResolver(
      _registeredIdentity(_validAccountId),
      failure: true,
    );
    final service = testService(wallet: wallet, identityResolver: resolver);
    expect(
      (await service.refreshFinalizedState()).status,
      MyIdStatus.queryFailed,
    );
    expect(wallet.bindings, isEmpty);
    resolver.failure = false;
    expect(
      (await service.refreshFinalizedState()).cidNumber,
      resolver.identity.snapshot!.cidNumber,
    );
    expect(resolver.reads, 2);
    expect(
      wallet.activeBinding!.cidNumber,
      resolver.identity.snapshot!.cidNumber,
    );
    expect(wallet.signCalls, 0);
    expect(wallet.mlsDeviceRegistrationCalls, 0);
  });

  for (final code in [
    CitizenSdkErrorCode.notReady,
    CitizenSdkErrorCode.integrity,
  ]) {
    test('SDK ${code.name} 区分同步未就绪与完整性失败', () async {
      final service = testService(
        identityResolver: _SdkErrorResolver(
          _registeredIdentity(_validAccountId),
          code,
        ),
      );
      expect(
        (await service.refreshFinalizedState()).status,
        code == CitizenSdkErrorCode.notReady
            ? MyIdStatus.unknown
            : MyIdStatus.queryFailed,
      );
    });
  }

  test('展示快照发布时业务绑定必须已经保存', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final store = _OrderedBadgeStore(wallet);
    final service = testService(
      wallet: wallet,
      badgeSnapshotStore: store,
      identityResolver: _SyncResolver(_registeredIdentity(_validAccountId)),
    );
    await service.refreshFinalizedState();
    expect(store.publishedAfterBinding, isTrue);
  });

  test('同一账户并发刷新共用完整同步，不只合并链读取', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final resolver = _SyncResolver(_registeredIdentity(_validAccountId))
      ..pending = Completer<FinalizedIdentity?>();
    final service = testService(wallet: wallet, identityResolver: resolver);
    final requests = [
      service.refreshFinalizedState(),
      service.refreshFinalizedState(),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(resolver.reads, 1);
    final gateSynchronization = service.synchronizeIdentity(resolver.identity);
    resolver.pending!.complete(resolver.identity);
    final states = await Future.wait(requests);
    await gateSynchronization;
    expect(states.map((state) => state.cidNumber).toSet(), {
      resolver.identity.snapshot!.cidNumber,
    });
    expect(wallet.bindings, hasLength(1));
    expect(wallet.identityNotifications, 1);
  });

  test('相同绑定的重复身份刷新保留会话和身份版本', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final identity = _registeredIdentity(_validAccountId);
    final sessions = _SyncSessions(identity);
    final current = _InvalidationCountingIdentityCache();
    final service = testService(
      wallet: wallet,
      identityResolver: _SyncResolver(identity),
      sessionProvider: sessions,
      currentUserContext: current,
    );
    await service.refreshFinalizedState();
    final revision = wallet.revision.value;
    final invalidations = current.invalidateCalls;
    await service.refreshFinalizedState();
    await service.synchronizeIdentity(identity);
    expect(wallet.revision.value, revision);
    expect(wallet.identityNotifications, 1);
    expect(wallet.bindings, hasLength(1));
    expect(sessions.invalidatedAccounts, isEmpty);
    expect(current.invalidateCalls, invalidations);
    expect(service.sync.value?.state.cidNumber, identity.snapshot!.cidNumber);
  });

  test('同一账户重复确认未注册不重复失效会话或广播身份变化', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final current = _InvalidationCountingIdentityCache();
    final store = IdentityBadgeSnapshotStore();
    final identity = FinalizedIdentity(
      accountId: _validAccountId,
      accountAddress: _validAddress,
      snapshot: null,
    );
    final service = testService(
      wallet: wallet,
      currentUserContext: current,
      badgeSnapshotStore: store,
      identityResolver: _SyncResolver(identity),
    );
    await service.refreshFinalizedState();
    final revision = wallet.revision.value;
    final invalidations = current.invalidateCalls;
    expect(wallet.identityNotifications, 1);
    await service.refreshFinalizedState();
    await service.synchronizeIdentity(identity);
    expect(wallet.identityNotifications, 1);
    expect(wallet.revision.value, revision);
    expect(current.invalidateCalls, invalidations);
    expect((await store.readForAccountId(_validAccountId))?.verified, isTrue);
  });

  test('绑定不变的身份等级更新仍刷新展示，不清会话或增加版本', () async {
    final identity = _registeredIdentity(_validAccountId);
    final updated = FinalizedIdentity(
      accountId: identity.accountId,
      accountAddress: identity.accountAddress,
      snapshot: CitizenIdentityChainSnapshot(
        cidNumber: identity.snapshot!.cidNumber,
        accountId: identity.snapshot!.accountId,

        votingIdentity: _encodeVoting(
          from: 20260101,
          until: 20310101,
          status: 0,
          province: 'GD',
          city: '001',
          town: '001',
        ),
      ),
    );
    final wallet = _FakeWalletManager(_aliceWallet);
    final sessions = _SyncSessions(identity);
    final store = IdentityBadgeSnapshotStore();
    final resolver = _SyncResolver(identity);
    final service = testService(
      wallet: wallet,
      identityResolver: resolver,
      sessionProvider: sessions,
      badgeSnapshotStore: store,
    );
    expect((await service.refreshFinalizedState()).tier, MyIdTier.visitor);
    final revision = wallet.revision.value;
    resolver.identity = updated;
    expect((await service.refreshFinalizedState()).tier, MyIdTier.voting);
    expect(
      (await store.readForAccountId(identity.accountId))?.cidLevel,
      'voting',
    );
    expect(wallet.revision.value, revision);
    expect(sessions.invalidatedAccounts, isEmpty);
  });

  test('实际换绑只失效一次，再次读取同一绑定保持会话', () async {
    final identity = _registeredIdentity(_validAccountId);
    final nextAccount = '0x${'22' * 32}';
    final updated = _registeredIdentity(nextAccount);
    final wallet = _FakeWalletManager(_aliceWallet);
    final sessions = _SyncSessions(identity);
    final resolver = _SyncResolver(identity);
    final service = testService(
      wallet: wallet,
      identityResolver: resolver,
      sessionProvider: sessions,
    );
    await service.refreshFinalizedState();
    await service.refreshFinalizedState();
    expect(wallet.identityNotifications, 1);
    expect(sessions.invalidatedAccounts, isEmpty);
    wallet._wallet = _testAccount(
      accountId: nextAccount,
      accountAddress: updated.accountAddress,
      accountIndex: 1,
      name: '新账户',
    );
    wallet.catalogRevision += BigInt.one;
    resolver.identity = updated;
    await service.refreshFinalizedState();
    final revision = wallet.revision.value;
    expect(wallet.identityNotifications, 2);
    expect(wallet.activeBinding?.walletAccounts, [nextAccount]);
    expect(sessions.invalidatedAccounts, [identity.accountId]);
    await service.refreshFinalizedState();
    expect(wallet.revision.value, revision);
    expect(wallet.bindings, hasLength(2));
    expect(sessions.invalidatedAccounts, [identity.accountId]);
  });

  test('激活绑定已经发出身份通知时不重复增加版本', () async {
    final wallet = _NotifyingWalletManager(_aliceWallet);
    final service = testService(
      wallet: wallet,
      identityResolver: _SyncResolver(_registeredIdentity(_validAccountId)),
    );
    await service.refreshFinalizedState();
    expect(wallet.revision.value, 1);
    expect(wallet.identityNotifications, 1);
    await service.refreshFinalizedState();
    expect(wallet.revision.value, 1);
    expect(wallet.identityNotifications, 1);
  });

  test('相同绑定的展示缓存写入失败也保留会话和身份版本', () async {
    final identity = _registeredIdentity(_validAccountId);
    final wallet = _FakeWalletManager(_aliceWallet);
    final sessions = _SyncSessions(identity);
    final store = _FailingBadgeStore();
    final service = testService(
      wallet: wallet,
      identityResolver: _SyncResolver(identity),
      sessionProvider: sessions,
      badgeSnapshotStore: store,
    );
    await service.refreshFinalizedState();
    final revision = wallet.revision.value;
    store.fail = true;
    expect(
      (await service.refreshFinalizedState()).status,
      MyIdStatus.queryFailed,
    );
    expect(wallet.revision.value, revision);
    expect(sessions.invalidatedAccounts, isEmpty);
  });

  test('排队时默认账户变化不能把新账户结果作为旧任务成功，重试才接管', () async {
    final wallet = _FakeWalletManager(_aliceWallet);
    final resolver = _SyncResolver(_registeredIdentity(_validAccountId))
      ..pending = Completer<FinalizedIdentity?>();
    final service = testService(wallet: wallet, identityResolver: resolver);
    final pending = service.refreshFinalizedState();
    await Future<void>.delayed(Duration.zero);
    final nextId = '0x${'22' * 32}';
    wallet._wallet = _testAccount(
      accountId: nextId,
      accountAddress: citizenCc58FromAccountId(testCitizenNetwork, nextId),
      accountIndex: 0,
      name: '新账户',
    );
    resolver.pending!.complete(_registeredIdentity(nextId));
    expect((await pending).status, MyIdStatus.queryFailed);
    expect(wallet.bindings, isEmpty);
    final current = await service.refreshFinalizedState();
    expect(current.status, isNot(MyIdStatus.queryFailed));
    expect(wallet.activeBinding!.accountId, nextId);
    expect(
      current.votingAccountId,
      citizenCc58FromAccountId(testCitizenNetwork, nextId),
    );
    expect(current.cidNumber, _registeredIdentity(nextId).snapshot!.cidNumber);
  });

  test('公开同步保存完整竞选快照，绑定收尾不能降为匿名', () async {
    final base = _registeredIdentity(_validAccountId);
    final identity = FinalizedIdentity(
      accountId: base.accountId,
      accountAddress: base.accountAddress,
      snapshot: CitizenIdentityChainSnapshot(
        cidNumber: base.snapshot!.cidNumber,
        accountId: base.snapshot!.accountId,

        votingIdentity: _encodeVoting(
          from: 20260101,
          until: 20310101,
          status: 0,
          province: 'GD',
          city: '001',
          town: '001',
        ),
        candidateIdentity: _encodeCandidate(
          province: 'GD',
          city: '001',
          town: '001',
          familyName: '张',
          givenName: '三',
          sex: 0,
        ),
      ),
    );
    final store = IdentityBadgeSnapshotStore();
    final service = testService(
      identityResolver: _SyncResolver(identity),
      badgeSnapshotStore: store,
    );
    expect((await service.refreshFinalizedState()).tier, MyIdTier.candidate);
    final saved = await service.getState();
    expect(saved.tier, MyIdTier.candidate);
    expect(saved.familyName, '张');
    expect(saved.givenName, '三');
    expect(saved.passportValidUntil, '2031-01-01');
  });

  test('本地公民号与完整快照重进复用且不调用验真', () async {
    final store = IdentityBadgeSnapshotStore();
    final reader = _FakeIdentityResolver(null);
    final snapshot = CitizenIdentityChainSnapshot(
      cidNumber: 'CID-DISPLAY-TEST',
      accountId: Uint8List.fromList([
        for (var i = 2; i < _validAccountId.length; i += 2)
          int.parse(_validAccountId.substring(i, i + 2), radix: 16),
      ]),

      votingIdentity: null,
    );
    await store.writeVerified(
      accountId: _validAccountId,
      identity: snapshot,
      isCurrent: () => true,
    );
    for (var i = 0; i < 3; i++) {
      final service = testService(
        identityResolver: reader,
        badgeSnapshotStore: IdentityBadgeSnapshotStore(),
      );
      final state = await service.getState();
      expect(state.cidNumber, 'CID-DISPLAY-TEST');
      expect(state.votingAccountId, _validAddress);
    }
    expect(reader.reads, 0);
  });

  test('完整投票身份从持久快照恢复有效期和选区，重进不验真', () async {
    final store = IdentityBadgeSnapshotStore();
    final resolver = _FakeIdentityResolver(null);
    await store.writeVerified(
      accountId: _validAccountId,
      identity: CitizenIdentityChainSnapshot(
        cidNumber: 'CID-DISPLAY-TEST',
        accountId: Uint8List.fromList([
          for (var i = 2; i < _validAccountId.length; i += 2)
            int.parse(_validAccountId.substring(i, i + 2), radix: 16),
        ]),

        votingIdentity: _encodeVoting(
          from: 20260101,
          until: 20310101,
          status: 0,
          province: 'GD',
          city: '0755',
          town: '001',
        ),
      ),
      isCurrent: () => true,
    );
    final service = testService(
      identityResolver: resolver,
      badgeSnapshotStore: IdentityBadgeSnapshotStore(),
    );
    final state = await service.getState();
    expect(state.tier, MyIdTier.voting);
    expect(state.passportValidUntil, '2031-01-01');
    expect(state.votingAccountId, _validAddress);
    expect(state.residenceDistrict, contains('N(0755)'));
    expect(resolver.reads, 0);
  });

  test('无本地身份为未知而非未注册，且不偷偷查链', () async {
    final reader = _FakeIdentityResolver(null);
    final service = testService(
      identityResolver: reader,
      badgeSnapshotStore: IdentityBadgeSnapshotStore(),
      currentUserContext: _LocalCurrentUser(null),
    );
    expect((await service.getState()).status, MyIdStatus.unknown);
    expect(reader.reads, 0);
  });

  test('仅有持久绑定时仍直接显示CID且不查链', () async {
    final reader = _FakeIdentityResolver(null);
    final current = CurrentUser(
      account: _aliceWallet,
      binding: const IdentityBinding(
        genesisHash:
            '0x0000000000000000000000000000000000000000000000000000000000000000',
        cidNumber: 'CID-LOCAL-TEST',

        accountId: _validAccountId,
      ),
    );
    final service = testService(
      identityResolver: reader,
      badgeSnapshotStore: IdentityBadgeSnapshotStore(),
      currentUserContext: _LocalCurrentUser(current),
    );
    final state = await service.getState();
    expect(state.cidNumber, 'CID-LOCAL-TEST');
    expect(state.votingAccountId, _validAddress);
    expect(reader.reads, 0);
  });

  group('注册前余额闸 fetchRegistrationAffordability', () {
    test('门槛取自链上常量,余额旁路缓存读取', () async {
      final rpc = _FakeChain()
        ..minSelfPayFen = BigInt.from(121)
        ..balanceFen = BigInt.from(121);
      final service = testService(chain: rpc);
      final result = await service.fetchRegistrationAffordability(
        _validAccountId,
      );
      expect(result.requiredFen, BigInt.from(121));
      expect(result.balanceFen, BigInt.from(121));
    });

    test('链读失败必须上抛,绝不静默当成余额充足或不足', () async {
      final rpc = _FakeChain()..balanceThrows = true;
      final service = testService(chain: rpc);
      await expectLater(
        service.fetchRegistrationAffordability(_validAccountId),
        throwsA(isA<StateError>()),
      );
    });
  });

  test('无默认账户时为访客并提示创建钱包', () async {
    final state = await buildService(noWallet: true).refreshFinalizedState();
    expect(state.tier, MyIdTier.visitor);
    expect(state.votingAccountId, isNull);
    expect(state.errorMessage, '请先创建钱包');
  });

  test('MyId 身份只读不构造 ChatRuntime', () async {
    final liveChatRuntimeCount = ChatRuntime.debugLiveInstanceCount;
    final service = buildService(noWallet: true);
    await service.refreshFinalizedState();
    expect(
      ChatRuntime.debugLiveInstanceCount,
      lessThanOrEqualTo(liveChatRuntimeCount),
      reason: 'Wallet/MyId 普通读取不得惰性之外构造 ChatRuntime',
    );
  });

  test('默认账户链上无投票身份时为访客轻节点', () async {
    final state = await buildService(voting: null).refreshFinalizedState();
    expect(state.tier, MyIdTier.visitor);
    expect(state.votingAccountId, isNull);
    expect(state.status, isNull);
    expect(state.isAnonymousRegistered, isFalse);
    expect(state.cidNumber, isNull);
  });

  test('有 CID、绑定闭环但无投票身份时为匿名已注册(访客卡显 CID)', () async {
    final state = await buildService(
      voting: null,
      hasCid: true,
    ).refreshFinalizedState();
    // 仍是访客档(不新增卡/色),但已占匿名 CID → isAnonymousRegistered。 / It is still a visitor file (no new card/color), but it has occupied anonymous CID → isAnonymousRegistered.
    expect(state.tier, MyIdTier.visitor);
    expect(state.isAnonymousRegistered, isTrue);
    expect(state.cidNumber, 'GD-CTZN1-8F3A2B');
    expect(state.votingAccountId, _validAddress);
    expect(state.status, isNull);
  });

  test('有投票身份、无候选身份时为投票公民并解出全部字段', () async {
    final state = await buildService(
      voting: _encodeVoting(
        from: 20260101,
        until: 20310101,
        status: 0,
        province: 'GD',
        city: '0755',
        town: '001',
      ),
    ).refreshFinalizedState();

    expect(state.tier, MyIdTier.voting);
    expect(state.status, MyIdStatus.normal);
    expect(state.votingAccountId, _validAddress);
    expect(state.cidNumber, 'GD-CTZN1-8F3A2B');
    expect(state.passportValidFrom, '2026-01-01');
    expect(state.passportValidUntil, '2031-01-01');
    // 居住选区经字典 join:省名 + 市名 + 镇名(fake 字典把 code 映射成 N(code))。 / Residential constituency through dictionary join: province name + city name + town name (fake dictionary maps code to N(code)).
    expect(state.residenceDistrict, contains('N(0755)'));
    expect(state.residenceDistrict, contains('N(001)'));
    // 投票公民无候选专属字段。 / There is no candidate-only field for voting citizens.
    expect(state.familyName, isNull);
    expect(state.givenName, isNull);
    expect(state.birthDistrict, isNull);
  });

  test('同时有候选身份时为竞选公民并解出姓名/性别/出生地', () async {
    final state = await buildService(
      voting: _encodeVoting(
        from: 20260101,
        until: 20310101,
        status: 0,
        province: 'GD',
        city: '0755',
        town: '001',
      ),
      candidate: _encodeCandidate(
        province: 'GD',
        city: '0020',
        town: '005',
        familyName: '陈',
        givenName: '明',
        sex: 0,
      ),
    ).refreshFinalizedState();

    expect(state.tier, MyIdTier.candidate);
    expect(state.familyName, '陈');
    expect(state.givenName, '明');
    expect(state.citizenSexLabel, '男');
    expect(state.birthDistrict, contains('N(0020)'));
    expect(state.citizenBirthDate, '2000-01-31');
  });

  test('护照未生效/已过期/已吊销状态派生正确', () async {
    Uint8List voting({required int status}) => _encodeVoting(
      from: 20260101,
      until: 20310101,
      status: status,
      province: 'GD',
      city: '0755',
      town: '001',
    );

    final notYet = await buildService(
      voting: voting(status: 0),
      now: DateTime.utc(2025),
    ).refreshFinalizedState();
    expect(notYet.status, MyIdStatus.notYetValid);

    final expired = await buildService(
      voting: voting(status: 0),
      now: DateTime.utc(2032),
    ).refreshFinalizedState();
    expect(expired.status, MyIdStatus.expired);

    final revoked = await buildService(
      voting: voting(status: 1),
    ).refreshFinalizedState();
    expect(revoked.status, MyIdStatus.revoked);
  });

  test('链上读取失败时不静默降级访客,而是标记读取失败', () async {
    final state = await buildService(chainThrows: true).refreshFinalizedState();
    expect(state.status, MyIdStatus.queryFailed);
    expect(state.errorMessage, '身份同步失败，请重试');
  });

  test('反向钱包错配或 CID 已吊销时不承认公民身份', () async {
    final voting = _encodeVoting(
      from: 20260101,
      until: 20310101,
      status: 0,
      province: 'GD',
      city: '0755',
      town: '001',
    );

    final mismatch = await buildService(
      voting: voting,
      mismatchWallet: true,
    ).refreshFinalizedState();
    final revoked = await buildService(
      voting: voting,
      cidStatus: 1,
    ).refreshFinalizedState();

    expect(mismatch.tier, MyIdTier.visitor);
    expect(revoked.tier, MyIdTier.visitor);
  });

  test('空居住镇码不会把公民误判为访客', () async {
    final state = await buildService(
      voting: _encodeVoting(
        from: 20260101,
        until: 20310101,
        status: 0,
        province: 'GD',
        city: '0755',
        town: '', // 空镇码 / Empty town code
      ),
    ).refreshFinalizedState();
    expect(state.tier, MyIdTier.voting);
    expect(state.cidNumber, 'GD-CTZN1-8F3A2B');
  });

  test('注册匿名 CID:用账户0 accountId + UTC 年生成金标 CID 并提交自签占号', () async {
    final identityCache = _InvalidationCountingIdentityCache();
    final fakeWallet = _FakeWalletManager(
      _aliceWallet,
      accounts: _coldRegistrationAccounts(),
    );
    final fakeRpc = _FakeIdentityTransaction();
    final expected = generateCitizenCid(
      accountId: _validAccountId,
      institution: kCidInstitutionCitizen,
      year: 2026,
    );
    final service = testService(
      wallet: fakeWallet,
      chain: _FakeChain(),
      identityTransaction: fakeRpc,
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(
          _validAccountId,
          cidNumber: expected,
          backups: _registrationBackups,
        ),
      ),
      currentUserContext: identityCache,
      cidYearProvider: () => 2026,
    );

    final cid = await service.registerAnonymousCid(
      context: null,
      institution: kCidInstitutionCitizen,
      backups: _registrationBackups,
    );

    // 与 cid_generator 金标同源:account_id=_validAccountId, CTZN, 2026。 / Same source as cid_generator golden fixtures: account_id=_validAccountId, CTZN, 2026.
    expect(cid, expected);
    expect(fakeRpc.occupiedCid, expected);
    expect(fakeRpc.occupiedAccountId, _validAccountId);
    expect(fakeRpc.occupiedBackups, _registrationBackups);
    expect(fakeRpc.occupySignatures, hasLength(2));
    // 公开绑定激活前与finally广播前各失效一次；身份通知仍仅发送一次。 / It fails once before the public binding is activated and before the finally broadcast; the identity notification is still only sent once.
    expect(identityCache.invalidateCalls, 2);
    expect(fakeWallet.identityNotifications, 1);
  });

  test('MyIdService默认签名入口签完整授权的0x11摘要，真实SDK外部会话验签通过', () async {
    final hot = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      vaultMode: 1,
    );
    const mnemonic =
        'bottom drive obey lake curtain smoke basket hold race lonely fit walk';
    final profile = await hot.sdk.importWallet(mnemonic: mnemonic).result;
    final old = profile.accounts.firstWhere((a) => a.index == 1).accountId;
    final target = profile.accounts.firstWhere((a) => a.index == 2).accountId;
    final wallet = _FakeWalletManager(
      _testAccount(
        accountId: old,
        accountAddress: citizenCc58FromAccountId(testCitizenNetwork, old),
        accountIndex: 0,
        name: '原账户',
      ),
      accounts: [
        _testAccount(
          accountId: target,
          accountAddress: citizenCc58FromAccountId(testCitizenNetwork, target),
          accountIndex: 2,
          name: '目标账户',
        ),
      ],
    );
    final transaction = _FakeIdentityTransaction(currentAccountId: old);
    final service = testService(
      signing: hot.sdk,
      useDefaultSigner: true,
      reportBinding: true,
      wallet: wallet,
      identityTransaction: transaction,
      identityResolver: _SequenceResolver([
        _registeredIdentity(target),
      ]),
    );
    await service.rebindCidTo(
      buildContext: null,
      cidNumber: 'GD-CTZN1-8F3A2B',
      newAccountId: target,
    );
    expect(wallet.signCalls, 0, reason: '必须走生产默认签名入口');
    final authorization = CitizenIdentityTransaction.buildRebindAuthorization(
      genesisHash: Uint8List.fromList(List.filled(32, 0x42)),
      cidNumber: 'GD-CTZN1-8F3A2B',
      currentAccountId: old,
      newAccountId: target,
      accounts: [old],
      expiresAt: _FakeIdentityTransaction.expiry,

    );
    final verifier = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      vaultMode: 1,
    );
    await verifier.sdk.importColdAccount(old).result;
    final pending =
        await verifier.sdk
                .beginSigning(
                  CitizenSigningIntent(
                    accountId: old,
                    payload: authorization,
                    opaqueAction: CitizenQrActions.cidRebind,
                    externalSignerTransport:
                        CitizenExternalSignerTransport.qrV1,
                    transform: CitizenSigningTransform.blake2Domain(
                      await CitizenSdk.encodePayload(
                        CitizenSigningPayload.binaryPrefix(kOpSignCidRebind),
                      ),
                    ),
                  ),
                )
                .result
            as CitizenExternalSigningPending;
    final response = await verifier.sdk.encodeDocument(
      CitizenQrContent.signResponse(
        requestId: pending.sessionId,
        expiresAt: pending.expiresAt,
        signerAccountId: old,
        signature: transaction.reboundSignature!,
      ),
    );
    final verified = await verifier.sdk
        .consumeExternalSignature(
          sessionId: pending.sessionId,
          response: response.canonicalText,
        )
        .result;
    expect(verified.signature, transaction.reboundSignature);
    expect(wallet.bindings.single.accountId, target);
  });

  test('自主换绑保留当前账户授权；finalized 后仅由新账户接管', () async {
    final newAccount = _testAccount(
      accountIndex: 5,
      accountId: '0x${'11' * 32}',
      accountAddress: 'new-cc58',
      name: '账户5',
    );
    final fakeRpc = _FakeIdentityTransaction();
    final fakeWallet = _FakeWalletManager(_aliceWallet, accounts: [newAccount]);
    final resolver = _SequenceResolver(<FinalizedIdentity>[
      _registeredIdentity(newAccount.accountId),
    ]);
    final metadataRuntime = _BindingRuntime();
    final service = testService(
      runtime: metadataRuntime,
      reportBinding: true,
      badgeSnapshotStore: IdentityBadgeSnapshotStore(),
      wallet: fakeWallet,
      chain: _FakeChain(),
      identityTransaction: fakeRpc,
      identityResolver: resolver,
    );

    await service.rebindCidTo(
      buildContext: null,
      cidNumber: 'GD-CTZN1-8F3A2B',
      newAccountId: newAccount.accountId,
    );

    // 原账户交付完整授权，动作19与签名域0x11保持独立。 / The original account is fully authorized, and the action 19 remains independent of the signature domain 0x11.
    expect(fakeWallet.signedAction, CitizenQrActions.cidRebind);
    expect(fakeWallet.signedAction, 19);
    expect(fakeWallet.signedAccount, _validAccountId);
    expect(
      fakeWallet.signedPayload,
      CitizenIdentityTransaction.buildRebindAuthorization(
        genesisHash: Uint8List.fromList(List<int>.filled(32, 0x42)),
        cidNumber: 'GD-CTZN1-8F3A2B',
        currentAccountId: _validAccountId,
        newAccountId: newAccount.accountId,
        accounts: [_validAccountId],
        expiresAt: BigInt.from(1800000000),

      ),
    );
    expect(fakeWallet.signedPayload!.length, greaterThan(32));

    // 链上换绑参数传对。 / On-chain replacement parameters are passed to pairs.
    expect(fakeRpc.reboundCid, 'GD-CTZN1-8F3A2B');
    expect(fakeRpc.reboundOld, _validAccountId);
    expect(fakeRpc.reboundNew, newAccount.accountId);
    // runtime 调用参数仍包含当前绑定账户，证明自主换绑授权没有被接管阶段替代。 / The runtime call parameter still contains the current binding account, which proves that the autonomous binding authorization has not been replaced by the takeover stage.
    expect(fakeRpc.reboundOld, _validAccountId);
    // finalized 激活新绑定后同步原设备，不重新占号或创建设备。 / Finalized synchronizes the original device after activating the new binding, without reoccupying the number or creating the device.
    expect(fakeWallet.bindings.single.accountId, newAccount.accountId);
    expect(fakeWallet.mlsDeviceRegistrationCalls, 1);
    expect(metadataRuntime.observed!.userId, 'GD-CTZN1-8F3A2B');
    expect(metadataRuntime.observed!.accountId, newAccount.accountId);
    expect(fakeRpc.occupiedCid, isNull, reason: '已有公民号换绑收敛不得再次占号');
    expect(
      (await fakeWallet.getWalletState().result).defaultAccount?.accountId,
      newAccount.accountId,
    );
    expect((await service.getState()).cidNumber, 'GD-CTZN1-8F3A2B');
    expect(fakeWallet.signCalls, 1, reason: '仅原账户授权，默认切换不得再请求签名');
  });

  test('链上换绑完成但SDK未切默认时，不激活展示或报告完整成功', () async {
    final target = _testAccount(
      accountId: '0x${'11' * 32}',
      accountAddress: 'new-cc58',
      accountIndex: 5,
      name: '目标账户',
    );
    final wallet = _FakeWalletManager(_aliceWallet, accounts: [target]);
    final service = testService(
      wallet: wallet,
      sdkSwitchesDefault: false,
      reportBinding: true,
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(_validAccountId),
      ),
      identityTransaction: _FakeIdentityTransaction(),
    );
    await expectLater(
      service.rebindCidTo(
        buildContext: null,
        cidNumber: 'GD-CTZN1-8F3A2B',
        newAccountId: target.accountId,
      ),
      throwsA(isA<AccountSecurityException>()),
    );
    expect(wallet.bindings, isEmpty);
    expect(wallet.bindingSyncs, isEmpty);
    expect(wallet.identityNotifications, 0);
    expect(wallet.signCalls, 1);
    expect(
      (await wallet.getWalletState().result).defaultAccount?.accountId,
      _validAccountId,
    );
  });

  test('换绑 finalized 后立即同步原设备绑定，不等待会话失败', () async {
    final newAccount = _testAccount(
      accountIndex: 5,
      accountId: '0x${'11' * 32}',
      accountAddress: 'new-cc58',
      name: '账户5',
    );
    final fakeWallet = _FakeWalletManager(_aliceWallet, accounts: [newAccount]);
    final resolver = _MutableResolver(_validAccountId);
    final service = testService(
      wallet: fakeWallet,
      chain: _FakeChain(),
      reportBinding: true,
      identityTransaction: _FakeIdentityTransaction(
        onRebound: () =>
            resolver.setAccountId(newAccount.accountId),
      ),
      identityResolver: resolver,
    );

    fakeWallet.bindingSyncSucceeds = false;
    await expectLater(
      service.rebindCidTo(
        buildContext: null,
        cidNumber: 'GD-CTZN1-8F3A2B',
        newAccountId: newAccount.accountId,
      ),
      throwsStateError,
    );
    expect(fakeWallet.bindings.single.accountId, newAccount.accountId);
    expect(fakeWallet.mlsDeviceRegistrationCalls, 1);
    expect(
      fakeWallet.bindingReports.single?.bindingTransaction?.signer,
      newAccount.accountId,
    );
    fakeWallet.bindingSyncSucceeds = true;
    await service.refreshFinalizedState();
    expect(fakeWallet.bindingReports, hasLength(2));
    expect(fakeWallet.bindingReports.last, fakeWallet.bindingReports.first);
    expect(fakeWallet.signCalls, 1, reason: '同步重试不得重新提交链上换绑');
  });

  test('换绑 extrinsic finalized 但目标状态未确认时绝不迁移本地数据', () async {
    final newAccount = _testAccount(
      accountIndex: 5,
      accountId: '0x${'11' * 32}',
      accountAddress: 'new-cc58',
      name: '账户5',
    );
    final fakeWallet = _FakeWalletManager(_aliceWallet, accounts: [newAccount]);
    final service = testService(
      wallet: fakeWallet,
      chain: _FakeChain(),
      identityTransaction: _FakeIdentityTransaction(
        rebindError: StateError('finalized 目标绑定未生效'),
      ),
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(_validAccountId),
      ),
    );

    await expectLater(
      service.rebindCidTo(
        buildContext: null,
        cidNumber: 'GD-CTZN1-8F3A2B',
        newAccountId: newAccount.accountId,
      ),
      throwsA(isA<StateError>()),
    );

    expect(fakeWallet.mlsDeviceRegistrationCalls, 0);
    expect(fakeWallet.bindingSyncs, isEmpty);
    expect(fakeWallet.bindings, isEmpty);
  });

  test('换绑目标 == 当前身份账户时拒', () async {
    final self = _testAccount(
      accountIndex: 0,
      accountId: _validAccountId,
      accountAddress: _validAddress,
      name: '账户0',
    );
    final wallet = _FakeWalletManager(_aliceWallet, accounts: [self]);
    final identityRpc = _FakeIdentityTransaction();
    final service = testService(
      wallet: wallet,
      chain: _FakeChain(),
      identityTransaction: identityRpc,
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(_validAccountId),
      ),
    );

    await expectLater(
      service.rebindCidTo(
        buildContext: null,
        cidNumber: 'GD-CTZN1-8F3A2B',
        newAccountId: _validAccountId,
      ),
      throwsA(isA<AccountSecurityException>()),
    );
    expect(wallet.signCalls, 0, reason: '相同 account_id 必须在读取私钥前拒绝');
    expect(identityRpc.fetchRebindContextCalls, 0);
  });

  test('listRebindTargets 排除当前身份账户', () async {
    final self = _testAccount(
      accountIndex: 0,
      accountId: _validAccountId,
      accountAddress: _validAddress,
      name: '账户0',
    );
    final other = _testAccount(
      accountIndex: 1,
      accountId: '0x${'22' * 32}',
      accountAddress: 'other-cc58',
      name: '账户1',
    );
    final service = testService(
      wallet: _FakeWalletManager(_aliceWallet, accounts: [self, other]),
      chain: _FakeChain(),
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(_validAccountId),
      ),
    );

    final targets = await service.listRebindTargets();
    expect(targets.map((account) => account.accountId).toList(), [
      other.accountId,
    ]);
  });

  test('listBindableAccounts 返回全部本地账户(含账户0)', () async {
    final acc0 = _testAccount(
      accountIndex: 0,
      accountId: _validAccountId,
      accountAddress: _validAddress,
      name: '账户0',
    );
    final acc5 = _testAccount(
      accountIndex: 5,
      accountId: '0x${'55' * 32}',
      accountAddress: 'ss5-addr',
      name: '账户5',
    );
    final service = testService(
      wallet: _FakeWalletManager(_aliceWallet, accounts: [acc0, acc5]),
      chain: _FakeChain(),
    );

    final accounts = await service.listBindableAccounts();
    expect(accounts.map((a) => a.accountIndex).toList(), [0, 5]);
  });

  test('注册匿名 CID 可绑到所选子账户 //5(非账户0)', () async {
    final acc5 = _testAccount(
      accountIndex: 5,
      accountId: '0x${'55' * 32}',
      accountAddress: 'ss5-addr',
      name: '账户5',
    );
    final fakeRpc = _FakeIdentityTransaction();
    final expected = generateCitizenCid(
      accountId: acc5.accountId,
      institution: kCidInstitutionCitizen,
      year: 2026,
    );
    final service = testService(
      wallet: _FakeWalletManager(
        _aliceWallet,
        accounts: [acc5, ..._coldRegistrationAccounts()],
      ),
      chain: _FakeChain(
        hasCid: true,
        registeredCid: expected,
        boundAccountId: acc5.accountId,
        backups: _registrationBackups,
      ),
      identityTransaction: fakeRpc,
      identityResolver: _FakeIdentityResolver(
        _registeredIdentity(acc5.accountId, cidNumber: expected),
      ),
      cidYearProvider: () => 2026,
    );

    final cid = await service.registerAnonymousCid(
      context: null,
      institution: kCidInstitutionCitizen,
      bindAccountId: acc5.accountId,
      backups: _registrationBackups,
    );

    expect(cid, expected);
    expect(fakeRpc.occupiedCid, expected);
    // 绑到子账户 //5,而非默认账户0。 / Bind to the sub-account //5, not the default account 0.
    expect(fakeRpc.occupiedAccountId, acc5.accountId);
  });
}

// ── SCALE 编码夹具(镜像 citizen-identity pallet 的 VotingIdentity/CandidateIdentity 布局) ── / ── SCALE coding fixtures (mirroring citizen-identity pallet's VotingIdentity/CandidateIdentity layout) ──

List<int> _compact(int n) {
  if (n < 64) return [n << 2];
  if (n < 16384) {
    final x = (n << 2) | 1;
    return [x & 0xff, (x >> 8) & 0xff];
  }
  throw ArgumentError('测试夹具只覆盖短向量');
}

List<int> _vec(String s) {
  final bytes = utf8.encode(s);
  return [..._compact(bytes.length), ...bytes];
}

List<int> _u32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

Uint8List _encodeVoting({
  required int from,
  required int until,
  required int status,
  required String province,
  required String city,
  required String town,
  int updatedAt = 1,
}) {
  return Uint8List.fromList([
    ..._u32(from),
    ..._u32(until),
    status,
    ..._vec(province),
    ..._vec(city),
    ..._vec(town),
    ..._u32(updatedAt),
  ]);
}

Uint8List _encodeCandidate({
  required String province,
  required String city,
  required String town,
  required String familyName,
  required String givenName,
  required int sex,
  int birthDate = 20000131,
  int updatedAt = 1,
}) {
  return Uint8List.fromList([
    ..._vec(province),
    ..._vec(city),
    ..._vec(town),
    ..._vec(familyName),
    ..._vec(givenName),
    sex,
    ..._u32(birthDate),
    ..._u32(updatedAt),
  ]);
}

// 测试替身 / ── Fakes ──

class _FakeWalletManager extends TestWalletReads
    implements AccountSecurityService {
  _FakeWalletManager(
    this._wallet, {
    this.accounts = const <CitizenWalletStateAccount>[],
  });
  CitizenWalletStateAccount? _wallet;
  @override
  final revision = ValueNotifier<int>(0);
  final List<CitizenWalletStateAccount> accounts;
  BigInt catalogRevision = BigInt.one;

  int mlsDeviceRegistrationCalls = 0;
  final bindingSyncs = <IdentityBinding>[];
  final bindingReports = <UserRegistrationChain?>[];
  bool bindingSyncSucceeds = true;

  /// finalized公开绑定激活记录。 / Finalized public binding activation record.
  final List<({String cidNumber, String accountId})>
  bindings = [];
  final List<String> events = <String>[];
  int signCalls = 0;
  Uint8List? signedPayload;
  int? signedAction;
  String? signedAccount;
  int identityNotifications = 0;
  IdentityBinding? activeBinding;

  @override
  CitizenSdkOperation<CitizenWalletState> getWalletState() =>
      testCitizenOperation(
        () async => CitizenWalletState(
          initializationState: _wallet == null && accounts.isEmpty
              ? CitizenWalletInitializationState.empty
              : CitizenWalletInitializationState.ready,
          cleanupPending: false,
          revision: catalogRevision,
          hotProfile: null,
          accounts: <CitizenWalletStateAccount>[
            ?_wallet,
            ...accounts.where(
              (account) => account.accountId != _wallet?.accountId,
            ),
          ],
        ),
      );

  Future<Uint8List> signPayload(
    String accountId,
    Uint8List payload,
    int action,
    BuildContext? context,
  ) async {
    signCalls++;
    signedPayload = Uint8List.fromList(payload);
    signedAction = action;
    signedAccount = accountId;
    return Uint8List(64);
  }

  @override
  Future<void> activateIdentityBinding({
    required String genesisHash,
    required String cidNumber,

    String? chainId,
    required String accountId,
    bool notify = true,
    List<String> finalizedAccounts = const [],
  }) async {
    expect(genesisHash, '0x${'42' * 32}');
    events.add('activate');
    bindings.add((
      cidNumber: cidNumber,

      accountId: accountId,
    ));
    activeBinding = IdentityBinding(
      genesisHash: genesisHash,
      chainId: chainId,
      cidNumber: cidNumber,
      walletAccounts: finalizedAccounts.isEmpty ? null : List.unmodifiable(finalizedAccounts),
      accountId: accountId,
    );
  }

  @override
  Future<IdentityBinding?> readIdentityBindingForCid(String cidNumber) async =>
      activeBinding?.cidNumber == cidNumber ? activeBinding : null;

  @override
  Future<IdentityBinding?> readIdentityBindingForAccountId(
    String accountId,
  ) async => activeBinding?.accountId == accountId ? activeBinding : null;

  @override
  Future<bool> synchronizeMlsBinding(IdentityBinding binding) async {
    expect(activeBinding?.accountId, binding.accountId);
    expect(_wallet?.accountId, binding.accountId);
    bindingSyncs.add(binding);
    return bindingSyncSucceeds;
  }

  @override
  Future<void> registerMlsDeviceForBinding(
    IdentityBinding binding, {
    UserRegistrationChain? createUser,
    bool userInitiated = false,
  }) async {
    mlsDeviceRegistrationCalls++;
    bindingReports.add(createUser);
    if (createUser?.bindingTransaction != null && !bindingSyncSucceeds) {
      throw StateError('服务端暂时不可用');
    }
  }

  @override
  void notifyIdentityBindingChanged() {
    identityNotifications++;
    revision.value++;
  }
}

class _NotifyingWalletManager extends _FakeWalletManager {
  _NotifyingWalletManager(super.wallet);

  @override
  Future<void> activateIdentityBinding({
    required String genesisHash,
    required String cidNumber,

    String? chainId,
    required String accountId,
    bool notify = true,
    List<String> finalizedAccounts = const [],
  }) async {
    await super.activateIdentityBinding(
      genesisHash: genesisHash,
      chainId: chainId,
      cidNumber: cidNumber,

      accountId: accountId,
      notify: notify,
      finalizedAccounts: finalizedAccounts,
    );
    if (notify) notifyIdentityBindingChanged();
  }
}

class _UnusedChatHost implements ChatRuntimeFixture {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedSessionProvider implements SquareSessionProvider {
  @override
  void invalidateAccount(String accountId) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdentityPageSession extends _UnusedSessionProvider {
  static const cid = 'CID-FROM-SERVER';
  static final walletAccounts = ['0x${'44' * 32}', _validAccountId, '0x${'55' * 32}'];
  final reads = <bool>[];
  bool offline = false;

  @override
  Future<IdentityBinding?> readServiceUser({bool recover = false}) async {
    reads.add(recover);
    if (offline) throw StateError('测试断网');
    return IdentityBinding(
      genesisHash: '0x${'42' * 32}',
      chainId: 'fixture-chain',
      cidNumber: cid,
      accountId: _validAccountId,
      walletAccounts: recover ? walletAccounts : null,
    );
  }
}

class _EmptyIdentityPageCache extends _FakeBadgeStore {
  @override
  Future<IdentityBadgeSnapshot?> readForAccountId(String accountId) async =>
      null;
}

/// 预设身份账户解析结果的假 resolver(换绑/列举目标测试用,绕开真链读序列)。 / Preset the fake resolver of the analysis result of the identity account (for changing the binding/enumeration target test, bypassing the real chain to read the sequence).
class _FakeIdentityResolver implements FinalizedIdentityResolver {
  _FakeIdentityResolver(this._resolved);
  final FinalizedIdentity? _resolved;
  int reads = 0;
  @override
  Future<FinalizedIdentity?> resolve() async {
    reads++;
    return _resolved;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InvalidationCountingIdentityCache implements CurrentUserContext {
  int invalidateCalls = 0;

  @override
  Future<CurrentUser?> resolve() async => null;

  @override
  void invalidate() {
    invalidateCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SequenceResolver implements FinalizedIdentityResolver {
  _SequenceResolver(this._values);
  final List<FinalizedIdentity> _values;
  int _index = 0;

  @override
  Future<FinalizedIdentity?> resolve() async {
    final index = _index < _values.length ? _index++ : _values.length - 1;
    return _values[index];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 可变身份账户的假 resolver(对账测试:换绑前后链上身份账户切换)。 / Fake resolver of variable identity account (reconciliation test: switching of identity accounts on the chain before and after binding).
class _MutableResolver implements FinalizedIdentityResolver {
  _MutableResolver(this._accountId);
  String _accountId;
  void setAccountId(String accountId) {
    _accountId = accountId;
  }

  @override
  Future<FinalizedIdentity?> resolve() async => _registeredIdentity(_accountId);

  @override
  Future<void> assertCurrent(FinalizedIdentity identity) async {
    if (identity.accountId != _accountId) {
      throw const AccountSecurityException('合成账户已变化', code: 'identityChanged');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _registrationBackups = ['0x${'66' * 32}', '0x${'77' * 32}'];

List<CitizenWalletStateAccount> _coldRegistrationAccounts() => [
  for (final (index, id) in _registrationBackups.indexed)
    _testAccount(
      accountId: id,
      accountAddress: 'cold-$index',
      accountIndex: index + 1,
      name: '副账户',
      mode: CitizenWalletSignMode.cold,
    ),
];

/// 造一个「已注册(匿名)身份账户」解析结果:account_id 绑了 CID(snapshot 非空)。 / Create a "registered (anonymous) identity account" analysis result: account_id binds CID (snapshot non-empty).
FinalizedIdentity _registeredIdentity(
  String accountId, {
  String cidNumber = 'GD-CTZN1-8F3A2B',

  List<String> backups = const [],
}) => FinalizedIdentity(
  accountId: accountId,
  accountAddress: citizenCc58FromAccountId(testCitizenNetwork, accountId),
  snapshot: CitizenIdentityChainSnapshot(
    cidNumber: cidNumber,
    accountId: Uint8List.fromList(
      List.generate(
        32,
        (i) => int.parse(accountId.substring(2 + i * 2, 4 + i * 2), radix: 16),
      ),
    ),

    votingIdentity: null,
    candidateIdentity: null,
    binding: CitizenBindingChainSnapshot(
      cidNumber: cidNumber,
      accountId: citizenAccountIdBytes(accountId),

      backups: backups.map(citizenAccountIdBytes).toList(),
    ),
  ),
);

/// 记录占号 / 换绑调用参数的假 RPC(不上链),验证 service 编排把账户与 CID 传对。 / Record the false RPC (not on the chain) of the account number / change the binding call parameters, and verify the service arrangement to pair the account with CID.
class _FakeIdentityTransaction extends CitizenIdentityTransaction {
  _FakeIdentityTransaction({
    this.rebindError,
    this.onRebound,
    this.currentAccountId = _validAccountId,
  }) : super();

  static final expiry = BigInt.from(1800000000);
  final String currentAccountId;
  Uint8List? reboundSignature;

  final Object? rebindError;
  final void Function()? onRebound;
  void Function(String)? onSdkDefaultCommitted;
  String? occupiedCid;
  String? occupiedAccountId;
  List<String>? occupiedBackups;
  List<Uint8List>? occupySignatures;
  String? reboundCid;
  String? reboundOld;
  String? reboundNew;
  int fetchRebindContextCalls = 0;

  @override
  Future<SelfRebindAuthorizationContext> registrationContext(
    String main,
  ) async => SelfRebindAuthorizationContext(
    genesisHash: Uint8List.fromList(List<int>.filled(32, 0x42)),
    currentAccountId: main,

    expiresAt: BigInt.from(1800000000),
  );

  @override
  Future<({String txHash, int usedNonce, String blockHash})> selfOccupyCid({
    required String cidNumber,
    required String accountId,
    List<String> backups = const [],
    List<Uint8List> signatures = const [],
    BigInt? expiresAt,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    occupiedCid = cidNumber;
    occupiedAccountId = accountId;
    occupiedBackups = backups;
    occupySignatures = signatures;
    return (txHash: '0xtx', usedNonce: 0, blockHash: '0xblk');
  }

  @override
  Future<({String txHash, int usedNonce, String blockHash})>
  selfRebindCidAccount({
    required String cidNumber,
    required String newAccountId,
    required String currentAccountId,
    required SelfRebindAuthorizationContext context,
    required Uint8List currentAccountSignature,
    int slot = 0,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
  }) async {
    final error = rebindError;
    if (error != null) throw error;
    reboundCid = cidNumber;
    reboundNew = newAccountId;
    reboundOld = currentAccountId;
    reboundSignature = Uint8List.fromList(currentAccountSignature);
    onRebound?.call();
    if (slot == 0) onSdkDefaultCommitted?.call(newAccountId);
    return (txHash: '0xtx', usedNonce: 0, blockHash: '0xblk');
  }

  @override
  Future<SelfRebindAuthorizationContext> fetchSelfRebindAuthorizationContext(
    String cidNumber,
  ) async {
    fetchRebindContextCalls++;
    return SelfRebindAuthorizationContext(
      genesisHash: Uint8List.fromList(List<int>.filled(32, 0x42)),
      currentAccountId: currentAccountId,
      expiresAt: expiry,
    );
  }
}

class _FakeChain extends TestChainReads {
  _FakeChain({
    this.voting,
    this.candidate,
    this.throws = false,
    this.mismatchWallet = false,
    this.cidStatus = 0,
    this.hasCid = false,
    this.registeredCid,
    this.boundAccountId,
    this.backups = const [],
  });
  final Uint8List? voting;
  final Uint8List? candidate;
  final bool throws;
  static const String cidNumber = 'GD-CTZN1-8F3A2B';
  final bool mismatchWallet;
  final int cidStatus;

  /// 是否存在 `CidByAccountId`。有 voting 必有 cid;匿名态显式置 true 表示 / Does `CidByAccountId` exist? If there is voting, there must be cid; the anonymous state explicitly sets true to indicate
  /// 「有 CID 且绑定闭环、但无 voting」,用来驱动 reader 的匿名已注册分支。 / "There is a CID and it is bound to a closed loop, but there is no voting", which is used to drive the anonymous registered branch of the reader.
  final bool hasCid;
  final String? registeredCid;
  final String? boundAccountId;
  final List<String> backups;

  /// 链上下发的自付门槛(分)与账户余额(分),供注册前余额闸用例驱动三分支。 / The self-payment threshold (points) and account balance (points) issued on and off the chain are provided for the pre-registration balance gate use case to drive the three branches.
  BigInt minSelfPayFen = BigInt.from(121);
  BigInt balanceFen = BigInt.zero;
  bool balanceThrows = false;

  @override
  Future<String> getGenesisHash() async => '0x${'42' * 32}';

  @override
  Future<CitizenFeeSnapshot> getFeeSnapshot() async {
    if (balanceThrows) throw StateError('metadata 未就绪');
    return CitizenFeeSnapshot(
      bestBlock: _bestBlock,
      feeRateParts: 1000000,
      minimumFeeFen: BigInt.from(10),
      existentialDepositFen: minSelfPayFen - BigInt.from(10),
      FLAT_FEE: BigInt.from(100),
      feeFen: BigInt.from(10),
      minimumSelfPayFen: minSelfPayFen,
    );
  }

  @override
  Future<CitizenAccountBalance> getAccountBalance(String accountId) async {
    if (balanceThrows) throw StateError('CitizenSDK 链状态未就绪');
    return CitizenAccountBalance(
      accountId: accountId,
      block: _finalizedBlock,
      freeFen: balanceFen,
      reservedFen: BigInt.zero,
      totalFen: balanceFen,
    );
  }

  @override
  Future<CitizenBlockRef> getFinalizedHead() async => _finalizedBlock;

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef block, Uint8List key) async {
    if (throws) throw StateError('CitizenSDK 链状态未就绪');
    final cid = Uint8List.fromList(_vec(registeredCid ?? cidNumber));
    final primary = citizenAccountIdBytes(boundAccountId ?? _validAccountId);
    final main = Uint8List.fromList(primary);
    if (mismatchWallet) main[0] ^= 0xff;
    final reverse = [primary, ...backups.map(citizenAccountIdBytes)];
    final storage = <String, Uint8List?>{
      for (final account in reverse)
        _identityKey('CidByAccountId', account): voting != null || hasCid ? cid : null,
      _identityKey('AccountIdByCid', cid): main,
      _identityKey('CidRegistry', cid): Uint8List.fromList([
        ..._vec('FEDERAL_REGISTRY-CID'),
        ...List<int>.filled(32, 7),
        ..._vec('GD'),
        ..._vec('0755'),
        cidStatus,
        ..._u32(1),
        0,
      ]),
      _identityKey('VotingIdentityByCid', cid): voting,
      _identityKey('CandidateIdentityByCid', cid): candidate,
      _identityKey('BackupAccountsByCid', cid): backups.isEmpty
          ? null
          : Uint8List.fromList(backups.expand(citizenAccountIdBytes).toList()),
    };
    final keyText = '0x${bytesToHex(key)}';
    if (!storage.containsKey(keyText)) throw StateError('未知身份存储键');
    return storage[keyText];
  }

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async => Future.wait(keys.map((key) => getStorage(block, key)));

  static final CitizenBlockRef _finalizedBlock = CitizenBlockRef(
    hash: '0x${'00' * 32}',
    number: BigInt.one,
    finality: CitizenBlockFinality.finalized,
  );

  static final CitizenBlockRef _bestBlock = CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: CitizenBlockFinality.best,
  );
}

class _FakeDivisionStore implements AdminDivisionStore {
  @override
  Future<String> regionName({
    required String provinceCode,
    String cityCode = '',
    String townCode = '',
  }) async =>
      'N(${townCode.isNotEmpty
          ? townCode
          : cityCode.isNotEmpty
          ? cityCode
          : provinceCode})';
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _FakeBadgeStore extends IdentityBadgeSnapshotStore {
  @override
  Future<void> writeVerified({
    required String accountId,
    required CitizenIdentityChainSnapshot? identity,
    required bool Function() isCurrent,
  }) async {}

  @override
  Future<void> write({
    required String cidNumber,
    required String cidLevel,
  }) async {}
  @override
  Future<IdentityBadgeSnapshot?> read(String cidNumber) async => null;
}

class _FailingBadgeStore extends _FakeBadgeStore {
  bool fail = false;

  @override
  Future<void> writeVerified({
    required String accountId,
    required CitizenIdentityChainSnapshot? identity,
    required bool Function() isCurrent,
  }) async {
    if (fail) throw StateError('synthetic display cache failure');
  }
}

class _LocalCurrentUser implements CurrentUserContext {
  _LocalCurrentUser(this.current);
  final CurrentUser? current;
  @override
  Future<CurrentUser?> resolve() async => current;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BindingRuntime extends TestChatRuntime {
  _BindingRuntime() : super(host: _UnusedChatHost());
  ChatBinding? observed;
  @override
  Future<void> convergeFinalizedBinding(ChatBinding current) async {
    observed = current;
  }
}

/// 公开同步用例仍核对每次本机代际；错误不会触发第二次链读取。 / The public synchronization use case still checks each time the local generation is intergenerational; the error will not trigger the second chain reading.
class _SyncResolver implements FinalizedIdentityResolver {
  _SyncResolver(this.identity, {this.failure = false, this.changed = false});
  FinalizedIdentity identity;
  bool failure, changed;
  Completer<FinalizedIdentity?>? pending;
  int reads = 0;
  @override
  Future<FinalizedIdentity?> resolve() async {
    reads++;
    if (failure) throw const FormatException('合成链故障');
    if (pending != null) return pending!.future;
    return identity;
  }

  @override
  Future<void> assertCurrent(FinalizedIdentity identity) async {
    if (changed) {
      throw const AccountSecurityException('当前用户已变化', code: 'identityChanged');
    }
  }
}

class _SyncSessions implements SquareSessionProvider {
  _SyncSessions(this.identity);
  final FinalizedIdentity identity;
  int registrations = 0;
  final invalidatedAccounts = <String>[];
  @override
  void invalidateAccount(String accountId) =>
      invalidatedAccounts.add(accountId);
  @override
  Future<SquareSession?> registerCurrentDevice({
    String? expectedAccountId,
    UserRegistrationChain? createUser,
  }) async {
    registrations++;
    return SquareSession(
      sessionToken: 'ordinary',
      userIdentity: ServiceUserIdentity(
        cidNumber: identity.snapshot!.cidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),
      accountId: identity.accountId,

      deviceId: 'ab' * 32,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OrderedBadgeStore extends _FakeBadgeStore {
  _OrderedBadgeStore(this.wallet);
  final _FakeWalletManager wallet;
  bool publishedAfterBinding = false;
  @override
  Future<void> writeVerified({
    required String accountId,
    required CitizenIdentityChainSnapshot? identity,
    required bool Function() isCurrent,
  }) async {
    publishedAfterBinding =
        wallet.activeBinding?.accountId == accountId &&
        wallet.activeBinding?.cidNumber == identity?.cidNumber;
  }
}

class _SdkErrorResolver extends _SyncResolver {
  _SdkErrorResolver(super.identity, this.code);
  final CitizenSdkErrorCode code;
  @override
  Future<FinalizedIdentity?> resolve() async =>
      throw CitizenSdkException(code: code, message: '合成错误');
}

// 验证身份交易构造、准备及最终结果处理。 / Verify the structure, preparation and final result processing of identity transactions.

// 验证自助占号和换绑SCALE布局、完整授权域及版本绑定。 / Verify the self-service account and rebind SCALE layout, complete authorization domain and version binding.

CitizenIdentityTransaction _transaction(TestChainReads chain) => (() {
  final reads0 = TestTransactionCalls();
  return CitizenIdentityTransaction(
    getFinalizedHead: chain.getFinalizedHead,
    getRuntimeContext: TestSdkBoundary.runtimeContext,
    getGenesisHash: chain.getGenesisHash,
    getStorageBatch: chain.getStorageBatch,
    prepareTransaction: reads0.prepareTransaction,
    executePreparedTransaction: reads0.executePreparedTransaction,
    cancelPreparedTransactionExecution:
        reads0.cancelPreparedTransactionExecution,
    consumePreparedTransactionQrResponse:
        reads0.consumePreparedTransactionQrResponse,
  );
})();

CitizenBlockRef _finalized(String hash, [int number = 88]) => CitizenBlockRef(
  hash: hash,
  number: BigInt.from(number),
  finality: CitizenBlockFinality.finalized,
);

void identityTransactionTests() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  late CitizenRuntimeContext runtime;
  setUpAll(() async {
    runtime = await TestSdkBoundary.runtimeContext(
      _finalized('0x${'01' * 32}'),
    );
  });

  // 采用链端 CTZN 金标号做样本(26 字节 ASCII)。 / Use the chain-end CTZN golden fixtures number as a sample (26-byte ASCII).
  const cid = 'CN951-CTZN1-539598435-2026';
  final cidBytes = Uint8List.fromList(cid.codeUnits);
  // 26 < 64 ⇒ 单字节 SCALE compact = len << 2 = 104。 / 26 < 64 ⇒ Single byte SCALE compact = len << 2 = 104.
  const compactCid = 26 << 2; // 0x68

  group('self_occupy_cid call data', () {
    final backupOne = Uint8List.fromList(List<int>.filled(32, 0x33));
    final backupTwo = Uint8List.fromList(List<int>.filled(32, 0x44));
    final backups = ['0x${'33' * 32}', '0x${'44' * 32}'];
    final sigOne = Uint8List.fromList(List<int>.filled(64, 0xAB));
    final sigTwo = Uint8List.fromList(List<int>.filled(64, 0xCD));
    final signatures = [sigOne, sigTwo];
    final expires = BigInt.from(0x01020304);

    test('主账户一次提交两个副账户地址、期限和签名', () async {
      final call = CitizenIdentityTransaction.buildSelfOccupyCidCall(
        cid,
        runtime: runtime,
        backups: backups,
        signatures: signatures,
        expiresAt: expires,
      );
      expect(call, <int>[
        10,
        5,
        compactCid,
        ...cidBytes,
        ...backupOne,
        ...backupTwo,
        4,
        3,
        2,
        1,
        0,
        0,
        0,
        0,
        1,
        1,
        ...sigOne,
        1,
        1,
        ...sigTwo,
      ]);
    });

    test('空 / 超 32 字节 cid 被拒', () async {
      expect(
        () => CitizenIdentityTransaction.buildSelfOccupyCidCall(
          '',
          runtime: runtime,
          backups: backups,
          signatures: signatures,
          expiresAt: expires,
        ),
        throwsArgumentError,
      );
      expect(
        () => CitizenIdentityTransaction.buildSelfOccupyCidCall(
          'X' * 33,
          runtime: runtime,
          backups: backups,
          signatures: signatures,
          expiresAt: expires,
        ),
        throwsArgumentError,
      );
    });
  });

  group('self_rebind_cid_account_id call data', () {
    final sig = Uint8List(64)..fillRange(0, 64, 0xAB);
    final revision = BigInt.from(0x01020304);

    test('布局 [10,9,cid,slot,expires_at:u64LE,sig]', () async {
      final call = CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
        runtime: runtime,
        cidNumber: cid,
        expiresAt: revision,
        slot: 2,
        currentAccountSignature: sig,
      );
      expect(call.sublist(0, 2), <int>[10, 9]);
      expect(call[2], compactCid);
      expect(call.sublist(3, 3 + 26), cidBytes);
      expect(call[3 + 26], 2);
      const revisionStart = 4 + 26;
      expect(call.sublist(revisionStart, revisionStart + 8), <int>[
        0x04,
        0x03,
        0x02,
        0x01,
        0,
        0,
        0,
        0,
      ]);
      const sigStart = revisionStart + 8;
      expect(call.sublist(sigStart, sigStart + 2), <int>[0x01, 0x01]);
      expect(call.sublist(sigStart + 2), sig);
      expect(call.length, sigStart + 2 + 64);
    });

    test('非 64 字节签名或越界 u64 被拒', () async {
      expect(
        () => CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
          runtime: runtime,
          cidNumber: cid,
          expiresAt: revision,

          currentAccountSignature: Uint8List(63),
        ),
        throwsArgumentError,
      );
      expect(
        () => CitizenIdentityTransaction.buildSelfRebindCidAccountCall(
          runtime: runtime,
          cidNumber: cid,
          expiresAt: BigInt.one << 64,

          currentAccountSignature: sig,
        ),
        throwsArgumentError,
      );
    });
  });

  group('rebind 完整授权与原摘要', () {
    final genesisHash = Uint8List.fromList(List<int>.filled(32, 0x22));
    const currentAccount =
        '0x3333333333333333333333333333333333333333333333333333333333333333';
    const newAccount =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    final currentAccountBytes = Uint8List.fromList(List<int>.filled(32, 0x33));
    final newAccountBytes = Uint8List.fromList(List<int>.filled(32, 0x11));
    final revision = BigInt.from(0x01020304);

    test('op=0x11 且字段逐字节对齐 CidRebindAuthorization SCALE', () async {
      final authorization = CitizenIdentityTransaction.buildRebindAuthorization(
        genesisHash: genesisHash,
        cidNumber: cid,
        currentAccountId: currentAccount,
        newAccountId: newAccount,
        accounts: [currentAccount],
        expiresAt: revision,
      );
      expect(kOpSignCidRebind, 0x11);
      expect(authorization.length, 168);

      final payload = <int>[
        1,
        ...genesisHash,
        compactCid,
        ...cidBytes,
        0,
        ...currentAccountBytes,
        ...newAccountBytes,
        1, ...currentAccountBytes, 0, 0,
        0x04,
        0x03,
        0x02,
        0x01,
        0,
        0,
        0,
        0,
      ];
      final expected = (await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: Uint8List.fromList(payload),
        ),
      ));
      expect(authorization, payload);
      final digest = await CitizenSdk.encodePayload(
        CitizenSigningPayload.message(
          opTag: kOpSignCidRebind,
          scalePayload: authorization,
        ),
      );
      expect(digest, expected);
      expect(
        digest.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
        'fc0046b5cd513fd657734fd85c3fc8eb5eec43ee9f96d2a089767f729c16fc4a',
      );
    });

    test('创世/当前账户/截止时间 任一变化均改变完整授权', () async {
      Uint8List authorization({
        Uint8List? genesis,
        String? old,
        BigInt? revisionValue,
      }) => CitizenIdentityTransaction.buildRebindAuthorization(
        genesisHash: genesis ?? genesisHash,
        cidNumber: cid,
        currentAccountId: old ?? currentAccount,
        newAccountId: newAccount,
        accounts: [old ?? currentAccount],
        expiresAt: revisionValue ?? revision,
      );

      final baseline = authorization();
      expect(authorization(genesis: Uint8List(32)..[0] = 1), isNot(baseline));
      expect(authorization(old: '0x${'44' * 32}'), isNot(baseline));
      expect(
        authorization(revisionValue: revision + BigInt.one),
        isNot(baseline),
      );
    });

    test('非法 newAccountId 文本被拒', () {
      // 完整授权在交付签名端前同步拒绝非法账户。 / Full authorization rejects illegal accounts synchronously before delivering the signature terminal.
      expect(
        () => CitizenIdentityTransaction.buildRebindAuthorization(
          genesisHash: genesisHash,
          cidNumber: cid,
          currentAccountId: currentAccount,
          newAccountId: 'not-hex',
          accounts: [currentAccount],
          expiresAt: revision,
        ),
        throwsArgumentError,
      );
    });
  });

  test('换绑上下文同块读取当前账户名单，不读取区块时间', () async {
    final rpc = _RebindContextChain();
    final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final context = await _transaction(
      rpc,
    ).fetchSelfRebindAuthorizationContext(cid);
    final after = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    expect(context.genesisHash, Uint8List.fromList(List<int>.filled(32, 0x22)));
    expect(context.currentAccountId, '0x${'33' * 32}');
    expect(context.accounts, ['0x${'33' * 32}', '0x${'44' * 32}', '0x${'55' * 32}']);
    expect(context.expiresAt?.toInt(), inInclusiveRange(
      before + maxQrRequestLifetimeSeconds,
      after + maxQrRequestLifetimeSeconds,
    ));
    expect(rpc.readBlockHashes, List<String>.filled(6, '0x${'55' * 32}'));
    expect(rpc.storageKeys.toSet(), rpc.storage.keys.toSet());
    expect(rpc.batchCalls, 2);
  });

  test('最终块反向索引缺失时拒绝签名', () async {
    final rpc = _RebindContextChain(missingReverse: true);
    await expectLater(
      _transaction(rpc).fetchSelfRebindAuthorizationContext(cid),
      throwsA(isA<StateError>()),
    );
  });

  group('finalized 目标绑定后置核验', () {
    const newAccount =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    const blockHash =
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    test('当前主钱包精确命中才通过', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x11);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,

          finalizedBlock: _finalized(blockHash),
        ),
        completes,
      );
      expect(rpc.readBlockHashes, List<String>.filled(4, blockHash));
      expect(rpc.batchCalls, 2);
    });

    test('extrinsic 已 finalized 但绑定仍是此前账户 时拒绝', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x33);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,

          finalizedBlock: _finalized(blockHash),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('目标主钱包已生效但副钱包名单不同仍拒绝', () async {
      final rpc = _FinalizedBindingChain(accountByte: 0x11, backupBytes: [0x33,0x44]);
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,

          finalizedBlock: _finalized(blockHash),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('首次占号核对主账户和两个副账户', () async {
      final rpc = _FinalizedBindingChain(
        accountByte: 0x11,
        backupBytes: [0x33, 0x44],
      );
      await expectLater(
        _transaction(rpc).verifyFinalizedBindingState(
          cidNumber: cid,
          expectedAccountId: newAccount,
          expectedBackups: ['0x${'33' * 32}', '0x${'44' * 32}'],

          finalizedBlock: _finalized(blockHash),
        ),
        completes,
      );
    });
  });
}

const _fixtureCid = 'CN951-CTZN1-539598435-2026';

Uint8List _activeCidRecordTransaction() => Uint8List.fromList([
  4, 0x41, // 单字节注册局代号。 / One-byte registrar code.
  ...List<int>.filled(32, 0),
  0, 0, // 空地区码。 / Empty area codes.
  0, 1, 0, 0, 0, 0, // Active，登记块 1，无撤销。 / Active, block 1, no revocation.
]);

Uint8List _reverseCid() =>
    Uint8List.fromList([_fixtureCid.length << 2, ..._fixtureCid.codeUnits]);

Map<String, Uint8List?> _finalizedBindingStorage(
  int main,
  List<int> backups, {
  bool missingReverse = false,
}) {
  final cid = _reverseCid();
  Uint8List account(int value) => Uint8List.fromList(List<int>.filled(32, value));
  return {
    _identityKey('AccountIdByCid', cid): account(main),
    _identityKey('CidRegistry', cid): _activeCidRecordTransaction(),
    _identityKey('BackupAccountsByCid', cid): backups.isEmpty
        ? null
        : Uint8List.fromList(backups.expand(account).toList()),
    for (final value in [main, ...backups])
      _identityKey('CidByAccountId', account(value)):
          missingReverse && value == main ? null : cid,
  };
}

class _RebindContextChain extends TestChainReads {
  _RebindContextChain({this.missingReverse = false});

  final bool missingReverse;
  late final storage = _finalizedBindingStorage(
    0x33,
    [0x44, 0x55],
    missingReverse: missingReverse,
  );
  final List<String> readBlockHashes = <String>[];
  final List<String> storageKeys = <String>[];
  int batchCalls = 0;

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    batchCalls++;
    return Future.wait(keys.map((key) => getStorage(block, key)));
  }

  @override
  Future<CitizenBlockRef> getFinalizedHead() async =>
      _finalized('0x${'55' * 32}');

  @override
  Future<String> getGenesisHash() async => '0x${'22' * 32}';

  @override
  Future<Uint8List?> getStorage(
    CitizenBlockRef block,
    Uint8List storageKey,
  ) async {
    final key = '0x${bytesToHex(storageKey)}';
    storageKeys.add(key);
    readBlockHashes.add(block.hash);
    if (!storage.containsKey(key)) throw StateError('未知换绑存储键');
    return storage[key];
  }
}

class _FinalizedBindingChain extends TestChainReads {
  _FinalizedBindingChain({
    required this.accountByte,
    this.backupBytes = const [],
  });

  final int accountByte;
  final List<int> backupBytes;
  late final storage = _finalizedBindingStorage(accountByte, backupBytes);
  final List<String> readBlockHashes = <String>[];
  int batchCalls = 0;

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    batchCalls++;
    return Future.wait(keys.map((key) => getStorage(block, key)));
  }

  @override
  Future<Uint8List?> getStorage(
    CitizenBlockRef block,
    Uint8List storageKey,
  ) async {
    readBlockHashes.add(block.hash);
    final key = '0x${bytesToHex(storageKey)}';
    if (!storage.containsKey(key)) throw StateError('未知换绑存储键');
    return storage[key];
  }
}

// 验证跨功能签名域、通用SCALE编码及黄金向量。 / Verify cross-functional signature domains, general SCALE coding and golden vectors.

void identityGoldensTests() {
  group('binary_prefix_domain_golden_test', suite111);
  group('scale_codec_golden_test', suite115);
  group('signing_golden_test', suite116);
}

// 原二进制前缀及载荷金标仍逐字节比较；实际编码只调用SDK Core。 / The original binary prefix and load golden fixtures are still compared by byte; the actual encoding only calls SDK Core.

const _fixturePath = 'user/test/binary.json';

void suite111() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  final file = File(_fixturePath);
  if (!file.existsSync()) {
    throw StateError('缺少原金标$_fixturePath');
  }

  final root = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final vectors = (root['vectors'] as List).cast<Map<String, dynamic>>();
  final byName = {for (final v in vectors) v['name'] as String: v};

  group('二进制前缀域金标(链端 node ↔ 冷钱包 ↔ citizenapp 逐字节对齐)', () {
    test('fixture 域常量为 GMB,与 Dart kGmbSignDomain 一致', () async {
      expect(root['domain'], 'GMB');
      expect(kGmbSignDomain, equals(const [0x47, 0x4D, 0x42]));
      expect(kBinaryPrefixLen, 4);
    });

    test('binaryDomainPrefix(0x18) == ROLE_ACCESS fixture prefix', () async {
      final v = byName['ROLE_ACCESS']!;
      expect(kOpSignRoleAccess, 0x18);
      expect(
        _hexLower(
          (await CitizenSdk.encodePayload(
            CitizenSigningPayload.binaryPrefix(kOpSignRoleAccess),
          )),
        ),
        (v['prefix_hex'] as String).toLowerCase(),
      );
    });

    test('ROLE_ACCESS payload 逐字节 == fixture == Rust', () async {
      final v = byName['ROLE_ACCESS']!;
      final inputs = v['sample_inputs'] as Map<String, dynamic>;
      final payload = (await CitizenSdk.encodePayload(
        CitizenSigningPayload.roleAccess(
          cidNumber: inputs['cid_number'] as String,
          institutionCode: _hexToBytes(
            inputs['institution_code_hex'] as String,
          ),
          kind: inputs['kind'] as int,
          signerPublicKey: _hexToBytes(inputs['pubkey_hex'] as String),
          timestamp: BigInt.from(inputs['timestamp'] as int),
          nonce: _hexToBytes(inputs['nonce_hex'] as String),
        ),
      ));
      expect(payload.length, v['total_len'] as int);
      expect(_hexLower(payload), (v['payload_hex'] as String).toLowerCase());
    });

  });
}

Uint8List _hexToBytes(String hex) {
  final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _hexLower(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// 通过真实Core核对冻结SCALE字符串和u64边界。 / Freeze the SCALE string and u64 boundary through the real Core check.

// 保留原SCALE金标输入及边界，公开Dart调用最终由真实SDK Core计算。 / Keep the original SCALE golden fixtures input and boundary, and the public Dart call is finally calculated by the real SDK Core.
// 测试桥只搬运C ABI字节，不恢复App编码器；只读原向量，不修改其所有者。 / The test bridge only carries C ABI bytes and does not restore the App encoder; it only reads the original vector and does not modify its owner.

String _bytesToHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void suite115() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  // 工具根与源码根不同；只读准确主仓金标，不在中央目录复制 Runtime 数据。 / The tool root differs from the source root; read golden fixtures from the exact primary repository, without copying Runtime data into the central directory.
  final root = Platform.environment['CITIZENCHAIN_ROOT'];
  if (root == null || !root.startsWith('/')) {
    throw StateError('SCALE 金标检查缺少准确 CITIZENCHAIN_ROOT');
  }
  final file = File('$root/runtime/genesis/gold/scale.json');
  final canonical = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final compactVectors = (canonical['compact_u32'] as List)
      .cast<Map<String, dynamic>>();
  final stringVectors = (canonical['scale_string'] as List)
      .cast<Map<String, dynamic>>();
  final u64Vectors = (canonical['u64_le'] as List).cast<Map<String, dynamic>>();

  group('SCALE 编码原语与链端一致(直读 citizenchain 真源)', () {
    test('真源三组向量均可读且非空', () async {
      // 读成空数组时下面的循环一条用例都不生成而整体显示通过,这条挡住金标静默失效。 / When read as an empty array, none of the following loop use cases is generated and the whole is displayed as a pass, which blocks the golden fixtures silent invalidation.
      expect(
        file.existsSync(),
        isTrue,
        reason: '真源不可达,cwd=${Directory.current.path}',
      );
      expect(compactVectors, isNotEmpty);
      expect(stringVectors, isNotEmpty);
      expect(u64Vectors, isNotEmpty);
    });

    for (final vector in stringVectors) {
      final value = vector['value'] as String;
      final label = value.length > 24 ? '${value.substring(0, 24)}…' : value;
      test(
        'scaleString(${jsonEncode(label)}) 共 ${vector['utf8_len']} 字节',
        () async {
          expect(
            _bytesToHex(
              (await CitizenSdk.encodePayload(
                CitizenSigningPayload.scaleString(value),
              )),
            ),
            vector['hex'],
          );
        },
      );
    }

    for (final vector in u64Vectors) {
      test('u64Le(${vector['value']})', () async {
        expect(
          _bytesToHex(
            (await CitizenSdk.encodePayload(
              CitizenSigningPayload.u64Le(BigInt.from(vector['value'] as int)),
            )),
          ),
          vector['hex'],
        );
      });
    }
  });

  group('compact 长度前缀覆盖全部三档', () {
    // 通过SDK公开scaleString入口检查真实Core的compact(len) ++ utf8结果， / Check the compact(len) ++ utf8 results of the real Core through the SDK public scaleString entrance,
    // 用长度恰为向量取值的 ASCII 串反推前缀,即可把三档分支(< 2^6 / < 2^14 / < 2^30) / Push back the prefix with the ASCII string with the right length to take the value of the vector, and you can split the three-speed branch (< 2^6 / < 2^14 / < 2^30)
    // 的边界全部锁住。把 `<` 写成 `<=` 会让 63/64、16383/16384 中的一对编错字节数。 / All the boundaries are locked. Writing `<` as `<=` will lead to the number of pairs of miscompiled bytes in 63/64 and 16383/16384.
    for (final vector in compactVectors) {
      final length = vector['value'] as int;
      final expectedPrefix = vector['hex'] as String;
      // 4 字节档的上界是 2^30-1,构造那么长的字符串不现实;只覆盖可构造的长度。 / The upper bound of the 4-byte file is 2^30-1. It is unrealistic to construct such a long string; it only covers the length that can be constructed.
      if (length > 65535) {
        continue;
      }
      test('长度 $length 的字符串前缀为 $expectedPrefix', () async {
        final encoded = (await CitizenSdk.encodePayload(
          CitizenSigningPayload.scaleString('x' * length),
        ));
        expect(
          _bytesToHex(encoded).substring(0, expectedPrefix.length),
          expectedPrefix,
        );
        // 前缀之后必须是原始字节,长度与前缀声明一致。 / The prefix must be followed by the original byte, and the length is consistent with the prefix declaration.
        expect(encoded.length, expectedPrefix.length ~/ 2 + length);
      });
    }
  });

  group('SCALE 编码原语的 fail-closed 边界', () {
    // 真源向量只覆盖合法取值。非法输入必须抛错而不是产出错误字节 —— / True source vectors only cover legal values. Illegal input must throw errors instead of outputting wrong bytes--
    // 静默产出会让一笔语义错误的交易被签名。 / Silent output will sign a transaction with semantic errors.
    test('u64Le 拒绝负数', () async {
      await expectLater(
        CitizenSdk.encodePayload(CitizenSigningPayload.u64Le(BigInt.from(-1))),
        throwsA(
          isA<CitizenSdkException>().having(
            (error) => error.code,
            'code',
            CitizenSdkErrorCode.invalidArgument,
          ),
        ),
      );
    });

    // 本App回归只构造65535字节以内的字符串，不把未执行的1GB边界宣称为通过。 / This App regression testing only constructs strings within 65535 bytes, and does not declare the unexecuted 1GB boundary as passed.
  });
}

// 原签名域金标逐字节比较SDK Core真实结果；不保留App哈希镜像或预填答案。 / The original signature domain golden fixtures compares the real results of SDK Core by byte; do not keep the App hash mirror image or pre-fill the answer.

const _goldenFixturePath = 'user/test/domain.json';

void suite116() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestCitizenSdkHarness();
  final file = File(_goldenFixturePath);
  if (!file.existsSync()) {
    throw StateError('缺少原金标$_goldenFixturePath');
  }

  final root = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final registered = (root['vectors'] as List).cast<Map<String, dynamic>>();
  final rejected = (root['rejected_vectors'] as List)
      .cast<Map<String, dynamic>>();
  final vectors = [...registered, ...rejected];

  group('签名消息金标向量(链端 genesis::sign ↔ Dart 逐字节对齐)', () {
    test('fixture 域常量为 GMB,与 Dart kGmbSignDomain 一致', () async {
      expect(root['domain'], 'GMB');
      expect(kGmbSignDomain, equals(const [0x47, 0x4D, 0x42]));
    });

    test('现行域闭集与已撤销域分别登记，不以旧域补足有效覆盖', () {
      // 与 crates/protocol/src/sign.rs 的 SIGN_OP_TAGS 逐项核对，禁止重复或省略。
      expect(registered.map((row) => row['op_tag']), [
        '0x10', '0x11', '0x12', '0x13', '0x14', '0x15', '0x16', '0x17',
        '0x1c', '0x1d', '0x1e', '0x1f', '0x20', '0x23', '0x24',
        '0x26', '0x27', '0x28', '0x29',
      ]);
      expect(registered.any((row) => row['op_tag'] == '0x25'), isFalse);
      expect(rejected.map((row) => row['op_tag']), ['0x25']);
    });

    for (final v in vectors) {
      final name = v['name'] as String;
      final opTag = int.parse((v['op_tag'] as String).substring(2), radix: 16);
      final scalePayload = _goldenHexBytes(v['scale_payload_hex'] as String);
      final expectedHex = (v['message_hex'] as String).toLowerCase();

      test(
        '$name (op_tag=0x${opTag.toRadixString(16)}) → $expectedHex',
        () async {
          final actual = (await CitizenSdk.encodePayload(
            CitizenSigningPayload.message(
              opTag: opTag,
              scalePayload: scalePayload,
            ),
          ));
          expect(_goldenHexLower(actual), expectedHex);
        },
      );
    }
  });
}

Uint8List _goldenHexBytes(String hex) {
  final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _goldenHexLower(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
