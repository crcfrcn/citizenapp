// 验证账户详情三卡片及操作交互。 / Verify three account-detail cards and their actions.

import 'dart:async';

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:citizen_testing/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:citizen_scanner/display.dart' show AppQrImage;
import 'package:citizen_wallet/account/card.dart'
    show
        WalletDetailBody,
        buildWalletAccountQrData,
        WalletActionCard,
        WalletActionCardState;

import 'package:citizen_system/theme.dart';
import 'package:citizen_testing/sdk.dart';

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:citizen_offchain/bank.dart'
    show
        ClearingBankBinding,
        ClearingBankDirectory,
        ClearingBankNodeEndpoint,
        ClearingBankBindingSnapshot,
        ClearingBankPrefs;

import 'package:citizen_offchain/rpc.dart' show ClearingBalances;
import 'package:citizen_offchain/balance.dart' show WithdrawPage;
import 'package:citizen_storage/user.dart';
import 'package:citizen_testing/database.dart';

void main() {
  group('wallet_detail_header_test', suite26);
  group('wallet_action_card_test', suite27);
}

// 验证三卡片布局、精确付款账户、只读名称及原账户码。 / Verify the three-card layout, exact payer, read-only name and original account code.

/// 按已确认的三卡片样式验收，二维码继续使用SDK原协议。 / Verify the approved three-card design while retaining the SDK QR protocol.
void suite26() {
  useIsolatedIsar();
  final core = TestCitizenSdkHarness();
  late CitizenSdk sdk;
  setUp(() {
    sdk = core.sdk;
    SharedPreferences.setMockInitialValues({});
  });
  final wallet = CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: 0,
    accountIndex: 5,
    name: '日常账户',
    cc58Address: 'w5FSaGABE2SVAogLtyW4ZSuVnXQRURpNyyrRtTcQKSui6EH6m',
    accountId:
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    createdAtMillis: BigInt.zero,
    isDefault: false,
  );
  final transferred = <String>[];
  Completer<void>? transferWait;
  Future<void> pumpCard(
    WidgetTester tester, {
    String? name,
    Size size = const Size(390, 844),
    double textScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final navigation = WalletNavigation(
      transfer: (_, {required accountId}) async {
        transferred.add(accountId);
        await transferWait?.future;
      },
      history: ({required accountAddress, required accountId}) =>
          const SizedBox.shrink(),
      topup: (_, {required accountId, required token}) async => false,
      pettyWallet: ({required accountId}) => const SizedBox.shrink(),
      identity: () => const SizedBox.shrink(),
      recordDetail: ({required record}) => const SizedBox.shrink(),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<CitizenNetwork>.value(value: testCitizenNetwork),
          Provider<CitizenSdk>.value(value: sdk),
          Provider<WalletNavigation>.value(value: navigation),
          Provider<ClearingBankDirectory>.value(value: _BankDirectory()),
        ],
        child: TestLanguageApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: WalletDetailBody(
              account: wallet,
              name: name ?? wallet.name,
              onRefresh: () async {},
              actionKey: GlobalKey<WalletActionCardState>(),
              records: const [],
              balanceLoader: (id) async => CitizenAccountBalance(
                accountId: id,
                block: CitizenBlockRef(
                  hash: '0x${'11' * 32}',
                  number: BigInt.one,
                  finality: CitizenBlockFinality.finalized,
                ),
                freeFen: BigInt.from(999900),
                reservedFen: BigInt.from(100),
                totalFen: BigInt.from(1000000),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三卡片四角圆角、四周与卡间等距，精确绿色及账户总余额', (tester) async {
    await pumpCard(tester);
    expect(find.text(wallet.name), findsOneWidget);
    expect(find.text('账户余额'), findsOneWidget);
    expect(find.text('10,000.00'), findsOneWidget);
    expect(find.text('元'), findsOneWidget);
    expect(find.text('GMB'), findsNothing);
    expect(find.text(wallet.cc58Address), findsNothing);
    expect(find.byIcon(Icons.qr_code_rounded), findsNothing);
    final cards = [
      'wallet-detail-header',
      'wallet-action-card',
      'wallet-recent-records-card',
    ];
    final rects = [
      for (final key in cards) tester.getRect(find.byKey(ValueKey(key))),
    ];
    final gap = rects.first.left;
    expect(
      gap,
      AppLayout.scaled(tester.element(find.byType(WalletDetailBody)), 12),
    );
    for (var i = 0; i < cards.length; i++) {
      final card = tester.widget<Container>(find.byKey(ValueKey(cards[i])));
      final decoration = card.decoration! as BoxDecoration;
      expect(
        decoration.borderRadius,
        BorderRadius.circular(AppLayout.scaledValue(16)),
      );
      expect(card.clipBehavior, Clip.antiAlias);
      expect(rects[i].left, gap);
      expect(390 - rects[i].right, closeTo(gap, .01));
      if (i > 0) expect(rects[i].top - rects[i - 1].bottom, closeTo(gap, .01));
    }
    final header = tester.widget<Container>(
      find.byKey(const ValueKey('wallet-detail-header')),
    );
    expect(
      (header.decoration! as BoxDecoration).color,
      const Color(0xFF019473),
    );
    final transfer = tester.widget<FilledButton>(
      find.byKey(const ValueKey('wallet-transfer-button')),
    );
    expect(transfer.style!.backgroundColor!.resolve({}), Colors.white);
    expect(
      transfer.style!.foregroundColor!.resolve({}),
      const Color(0xFF019473),
    );
    final left = tester.getSize(
      find.byKey(const ValueKey('wallet-transfer-button')),
    );
    final right = tester.getSize(
      find.byKey(const ValueKey('wallet-receive-button')),
    );
    expect(left, right);
    expect(left.height, greaterThanOrEqualTo(48));
  });

  testWidgets('转账固定非默认详情账户，进行中拒绝重复打开', (tester) async {
    transferred.clear();
    transferWait = Completer<void>();
    await pumpCard(tester);
    await tester.tap(find.text('转账'));
    await tester.pump();
    expect(transferred, [wallet.accountId]);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-transfer-button')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-receive-button')),
          )
          .onPressed,
      isNull,
    );
    transferWait!.complete();
    transferWait = null;
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('wallet-transfer-button')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('收款沿用固定账户码、地址复制和关闭弹窗', (tester) async {
    await pumpCard(tester);
    await tester.tap(find.text('收款'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    final address = tester.widget<SelectableText>(
      find.byKey(const ValueKey('wallet-account-address')),
    );
    expect(address.textAlign, TextAlign.center);
    final raw = tester
        .widget<AppQrImage>(find.byKey(const ValueKey('wallet-account-qr')))
        .data;
    final parsed = await sdk.parseForPurpose(
      raw,
      CitizenQrScanPurpose.coldAccountImport,
    );
    expect(parsed.document.kind, CitizenQrKind.accountId);
    expect(parsed.accountId, wallet.accountId);
    expect(raw, isNot(contains(wallet.name)));
    expect(raw, isNot(contains('cc58_address')));
    final closeRect = tester.getRect(find.widgetWithText(TextButton, '关闭'));
    final copyRect = tester.getRect(find.widgetWithText(TextButton, '复制'));
    expect(closeRect.width, closeTo(copyRect.width, 0.01));
    expect(closeRect.height, closeTo(copyRect.height, 0.01));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  test('二维码载荷固定为k5且不携带本机名称和CC58', () async {
    final raw = await buildWalletAccountQrData(sdk, wallet.accountId);
    final parsed = await sdk.parseForPurpose(
      raw,
      CitizenQrScanPurpose.coldAccountImport,
    );
    expect(parsed.document.kind, CitizenQrKind.accountId);
    expect(parsed.document.requestId, isNull);
    expect(parsed.document.expiresAt, isNull);
    expect(parsed.accountId, wallet.accountId);
    expect(raw, isNot(contains(wallet.name)));
    expect(raw, isNot(contains('cc58_address')));
  });

  testWidgets('详情名称只读，外部更新后显示新名称', (tester) async {
    await pumpCard(tester);
    await tester.tap(find.text(wallet.name));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    await pumpCard(tester, name: '账户新名称');
    expect(find.text('账户新名称'), findsOneWidget);
  });

  for (final size in [const Size(375, 812), const Size(844, 390)]) {
    testWidgets('三卡片在$size及大字体下可滚动且无溢出', (tester) async {
      await pumpCard(tester, size: size, textScale: 2);
      await tester.ensureVisible(find.text('转账'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('交易记录'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

// 验证双币及零钱包布局、准确账户和共享防重复门禁。 / Verify the layout of dual currency and coin purse, accurate account and shared anti-duplication access control.

/// 验证双币入口、精确账户、共有余额及原零钱包绑定门禁，不调用真实付款。 / Verify the dual-currency entrance, accurate account, total balance and original coin purse binding access control, and do not call real payment.
void suite27() {
  useIsolatedIsar();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const accountId =
      '0x0404040404040404040404040404040404040404040404040404040404040404';
  const address = '5DummyAddress';
  final opened = <String>[];
  final openedPetty = <String>[];
  Completer<bool?>? waiting;
  Future<void> pumpCard(
    WidgetTester tester, {
    _BankDirectory? directory,
  }) async {
    opened.clear();
    openedPetty.clear();
    final navigation = WalletNavigation(
      transfer: (_, {required accountId}) async {},
      history: ({required accountAddress, required accountId}) =>
          const SizedBox.shrink(),
      topup: (context, {required accountId, required token}) async {
        opened.add('$accountId:$token');
        return waiting == null ? false : await waiting!.future;
      },
      pettyWallet: ({required accountId}) {
        openedPetty.add(accountId);
        return const Scaffold(body: Text('测试零钱包'));
      },
      identity: () => const SizedBox.shrink(),
      recordDetail: ({required record}) => const SizedBox.shrink(),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: MultiProvider(
          providers: [
            Provider.value(value: navigation),
            Provider<ClearingBankDirectory>.value(
              value: directory ?? _BankDirectory(),
            ),
          ],
          child: TestLanguageApp(
            home: Scaffold(
              body: ListView(
                children: [WalletActionCard(accountId: accountId)],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三个入口统一圆形图标，零钱包为实色圆底白图形', (tester) async {
    await pumpCard(tester);
    expect(find.text('充值/USDT'), findsOneWidget);
    expect(find.text('充值/USDC'), findsOneWidget);
    expect(find.text('提现'), findsNothing);
    expect(find.byType(SvgPicture), findsNWidgets(2));
    expect(find.byIcon(Icons.account_balance_wallet_outlined), findsOneWidget);
    final icon = tester.widget<Container>(
      find.byKey(const ValueKey('wallet-petty-icon')),
    );
    expect((icon.decoration! as BoxDecoration).shape, BoxShape.circle);
    expect((icon.decoration! as BoxDecoration).color, AppTheme.primary);
    expect(
      tester
          .widget<Icon>(find.byIcon(Icons.account_balance_wallet_outlined))
          .color,
      Colors.white,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('wallet-petty-icon'))),
      tester.getSize(find.byType(SvgPicture).first),
    );
  });
  for (final token in ['USDT', 'USDC']) {
    testWidgets('$token充值不要求清算行绑定且传递准确目标账户', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.text('充值/$token'));
      await tester.pumpAndSettle();
      expect(opened, ['$accountId:$token']);
      expect(find.textContaining('请先'), findsNothing);
    });
  }
  testWidgets('两个入口共享进行中门禁，不同时开启两次充值', (tester) async {
    waiting = Completer<bool?>();
    await pumpCard(tester);
    await tester.tap(find.text('充值/USDT'));
    await tester.tap(find.text('充值/USDC'));
    expect(opened, ['$accountId:USDT']);
    waiting!.complete(false);
    await tester.pumpAndSettle();
    waiting = null;
  });
  testWidgets('充值返回释放入口，下一次仍准确使用发起账户', (tester) async {
    waiting = Completer<bool?>();
    await pumpCard(tester);
    await tester.tap(find.text('充值/USDC'));
    waiting!.complete(true);
    await tester.pumpAndSettle();
    expect(opened, ['$accountId:USDC']);
    waiting = null;
    await tester.tap(find.text('充值/USDC'));
    await tester.pumpAndSettle();
    expect(opened, ['$accountId:USDC', '$accountId:USDC']);
  });
  testWidgets('充值区无重复链上金额，三图标与两条40短线居中', (tester) async {
    await pumpCard(tester);
    final first = tester.getCenter(find.byType(SvgPicture).first);
    final second = tester.getCenter(find.byType(SvgPicture).last);
    final petty = tester.getCenter(
      find.byKey(const ValueKey('wallet-petty-icon')),
    );
    final short = find.byKey(const ValueKey('wallet-topup-divider'));
    final long = find.byKey(const ValueKey('wallet-petty-divider'));
    expect(find.byKey(const ValueKey('wallet-onchain-balance')), findsNothing);
    expect(find.text('1,280.35 元'), findsNothing);
    expect(first.dy, closeTo(second.dy, .1));
    expect(second.dy, closeTo(petty.dy, .1));
    expect(tester.getCenter(short).dy, closeTo(first.dy, .1));
    expect(tester.getCenter(long).dy, closeTo(petty.dy, .1));
    expect(
      tester.getSize(short).height,
      closeTo(tester.getSize(long).height, .1),
    );
    final iconHeight = tester.getSize(find.byType(SvgPicture).first).height;
    expect(tester.getSize(short).height, closeTo(iconHeight * 40 / 48, .1));
    expect(tester.getSize(short).height, lessThan(iconHeight));
    expect(tester.getCenter(long).dx, closeTo((second.dx + petty.dx) / 2, .1));
    expect(second.dx - first.dx, closeTo(petty.dx - second.dx, .1));
  });
  testWidgets('零钱包未绑定仍显示原状态并提示绑定', (tester) async {
    await pumpCard(tester);
    expect(find.text('未绑定'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(find.text('请先在“清算行”页面绑定清算行'), findsOneWidget);
    expect(opened, isEmpty);
  });

  testWidgets('绑定读取失败保持待核对，不冒充未绑定或放行', (tester) async {
    final directory = _BankDirectory()..fail = true;
    await pumpCard(tester, directory: directory);
    expect(find.text('绑定待核对'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(find.text('无法核对当前清算行，请重试'), findsOneWidget);
    expect(openedPetty, isEmpty);
  });

  testWidgets('无快照或快照旧端点时仍只用当前链上 WSS 并打开同账户', (tester) async {
    const binding = ClearingBankBindingSnapshot(
      cidNumber: 'test-bank',
      fullName: '测试清算行',
      shortName: '',
      mainAccountId: accountId,
      feeAccountId: accountId,
      peerId: 'test-peer',
      rpcDomain: 'clearing.example',
      rpcPort: 443,
      boundAtMs: 1,
      lastVerifiedAtMs: 1,
    );
    final directory = _BankDirectory()
      ..binding = (
        endpoint: const ClearingBankNodeEndpoint(
          cidNumber: 'test-bank',
          peerId: 'test-peer',
          rpcDomain: 'current.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
        title: '测试清算行',
      );
    final current = directory.binding!.endpoint.wssUrl;
    await tester.runAsync(() async {
      await UserIsar.instance.writeClearingBalance(
        accountId,
        current,
        BigInt.from(425),
      );
      await UserIsar.instance.writeClearingBalance(
        accountId,
        binding.wssUrl,
        BigInt.from(900),
      );
      await ClearingBalances.instance
          .state(
            network: testCitizenNetwork,
            accountId: accountId,
            wssUrl: current,
          )
          .load();
    });
    addTearDown(ClearingBalances.instance.invalidateAll);
    await pumpCard(tester, directory: directory);
    expect(find.text('4.25 元'), findsOneWidget);
    await tester.runAsync(
      () => ClearingBankPrefs.saveSnapshot(accountId, binding),
    );
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pumpAndSettle();
    expect(openedPetty, [accountId]);
    expect(find.text('测试零钱包'), findsOneWidget);
    expect(directory.accounts, everyElement(accountId));
    expect(directory.accounts.length, 2);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('提现前核对到新端点时切换余额并要求重新确认', (tester) async {
    const old = ClearingBankNodeEndpoint(
      cidNumber: 'test-bank',
      peerId: 'peer',
      rpcDomain: 'old.example',
      rpcPort: 9944,
      registeredAt: 1,
      registeredBy: '',
    );
    const current = ClearingBankNodeEndpoint(
      cidNumber: 'test-bank',
      peerId: 'peer',
      rpcDomain: 'current.example',
      rpcPort: 9944,
      registeredAt: 2,
      registeredBy: '',
    );
    final directory = _BankDirectory()
      ..binding = (endpoint: current, title: '测试清算行');
    await tester.runAsync(() async {
      for (final (node, cents) in [(old, 900), (current, 425)]) {
        await UserIsar.instance.writeClearingBalance(
          accountId,
          node.wssUrl,
          BigInt.from(cents),
        );
        await ClearingBalances.instance
            .state(
              network: testCitizenNetwork,
              accountId: accountId,
              wssUrl: node.wssUrl,
            )
            .load();
      }
    });
    addTearDown(ClearingBalances.instance.invalidateAll);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: WithdrawPage(
            accountId: accountId,
            directory: directory,
            bank: (endpoint: old, title: '测试清算行'),
          ),
        ),
      ),
    );
    expect(find.textContaining('¥9.00'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '1.00');
    await tester.tap(find.text('确认提现'));
    await tester.pumpAndSettle();
    expect(directory.accounts, [accountId]);
    expect(find.text('清算行已变化，请重新确认'), findsOneWidget);
    expect(find.textContaining('¥9.00'), findsNothing);
    expect(find.textContaining('¥4.25'), findsOneWidget);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('统一详情仅顶部显示链上余额，交易记录四角完整', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    final account = CitizenWalletStateAccount(
      signMode: CitizenWalletSignMode.hot,
      walletIndex: 0,
      accountIndex: 0,
      accountId: accountId,
      cc58Address: address,
      name: '测试账户',
      createdAtMillis: BigInt.zero,
      isDefault: true,
    );
    Future<({List<int> pixels, int width, int height})> pixels() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final value = (
          pixels: data!.buffer.asUint8List() as List<int>,
          width: image.width,
          height: image.height,
        );
        image.dispose();
        return value;
      }))!;
    }

    Widget host(Widget body) => RepaintBoundary(
      key: boundaryKey,
      child: TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(body: body),
      ),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: host(
          WalletDetailBody(
            account: account,
            name: account.name,
            onRefresh: () async {},
            actionKey: GlobalKey<WalletActionCardState>(),
            records: const [],
            balanceLoader: (id) async => CitizenAccountBalance(
              accountId: id,
              block: CitizenBlockRef(
                hash: '0x${'11' * 32}',
                number: BigInt.one,
                finality: CitizenBlockFinality.finalized,
              ),
              freeFen: BigInt.from(128035),
              reservedFen: BigInt.zero,
              totalFen: BigInt.from(128035),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1,280.35'), findsOneWidget);
    expect(find.byKey(const ValueKey('wallet-onchain-balance')), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    final rect = tester.getRect(
      find.byKey(const ValueKey('wallet-recent-records-card')),
    );
    final actual = await pixels();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: host(
          Stack(
            children: [
              Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final expected = await pixels();
    var differences = 0;
    for (var x = 1; x < 12; x++) {
      for (var y = 1; y < 12; y++) {
        for (final p in [
          (rect.left.round() + x, rect.top.round() + y),
          (rect.right.round() - 1 - x, rect.top.round() + y),
          (rect.left.round() + x, rect.bottom.round() - 1 - y),
          (rect.right.round() - 1 - x, rect.bottom.round() - 1 - y),
        ]) {
          final index = (p.$2 * actual.width + p.$1) * 4;
          if (List.generate(
            4,
            (c) =>
                (actual.pixels[index + c] - expected.pixels[index + c]).abs(),
          ).any((d) => d > 2)) {
            differences++;
          }
        }
      }
    }
    expect(differences, 0, reason: '共用交易记录卡四角边框完整');
  });
}

class _BankDirectory extends ClearingBankDirectory {
  final accounts = <String>[];
  ClearingBankBinding? binding;
  bool fail = false;

  @override
  Future<ClearingBankBinding?> fetchUserBank(String accountId) async {
    accounts.add(accountId);
    if (fail) throw StateError('链读取失败');
    return binding;
  }
}
