// 验证充值弹窗交互和失败处理。 / Verify the interaction and failure handling of the recharge pop-up window.

import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../../system/test/language.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:citizen_topup/web.dart';
import 'package:citizen_topup/page.dart';
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/store.dart';

// 验证充值表单、宿主预备、金额换算及键盘和图标布局。 / Verify the top-up form, host preparation, amount conversion, and keyboard and icon layout.

class FakeApi extends TopupApi {
  int requests = 0;
  @override
  Future<Object?> paymentRpc(
    TopupNetwork network,
    String method,
    List<Object?> params,
  ) async {
    requests++;
    throw StateError('unexpected payment request');
  }

  @override
  Future<TopupReceipt> requestIssuance(
    TopupRecord order, {
    Map<String, Object?>? notify,
  }) async {
    requests++;
    throw StateError('unexpected issuance request');
  }
}

class MemoryStore extends TopupStore {
  MemoryStore([this.values = const []]);
  final List<TopupRecord> values;
  @override
  Future<void> save(TopupRecord record, {TopupRecord? before}) async {}
  @override
  Future<List<TopupRecord>> list(String origin, String account) async => values;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('打开真实充值弹窗只预备一次本地宿主，不签名建单或访问接口', (tester) async {
    final session = TopupWalletSession(),
        api = FakeApi(),
        store = MemoryStore();
    var preparations = 0;
    session.addListener(() => preparations++);
    Widget app() => ChangeNotifierProvider<TopupWalletSession>.value(
      value: session,
      child: TestLanguageApp(
        home: Scaffold(
          body: TopupSheet(
            accountId: '0x${'04' * 32}',
            token: 'USDT',
            api: api,
            store: store,
          ),
        ),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump();
    expect(session.started, true);
    expect(preparations, 1);
    expect(api.requests, 0);
    expect(find.byType(TopupWebviewPage), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pump();
    expect(preparations, 1);
    expect(api.requests, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    session.close();
    session.dispose();
  });
  testWidgets('App付款宿主只请求创建一次，关闭会唤醒等待者且不访问充值接口', (tester) async {
    final session = TopupWalletSession(),
        api = FakeApi(),
        store = MemoryStore();
    var starts = 0;
    session.addListener(() => starts++);
    await tester.pumpWidget(
      TestLanguageApp(
        home: Builder(
          builder: (value) {
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final selection = TopupSelection(
      token: 'USDT',
      package: TopupConfig.local().packageById('pkg_10'),
      network: TopupNetwork.ethereum,
    );
    final record = TopupRecord.signed(
      TopupDraft.create(selection, '0x${'04' * 32}'),
      TopupWallet.id,
      '0x${'01' * 64}',
      now: 1000000,
    );
    final first = session.pay(record, store);
    final second = session.pay(record, store);
    final firstError = expectLater(first, throwsStateError),
        secondError = expectLater(second, throwsStateError);
    expect(session.started, true);
    expect(starts, 1);
    expect(api.requests, 0);
    session.close();
    await firstError;
    await secondError;
    expect(find.byType(TopupWebviewPage), findsNothing);
    session.dispose();
  });
  testWidgets('以太坊与MetaMask官方SVG实际渲染原色', (tester) async {
    final key = GlobalKey();
    for (final name in ['ethereum', 'metamask']) {
      await tester.pumpWidget(
        TestLanguageApp(
          home: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 80,
                height: 80,
                child: ColoredBox(
                  color: Colors.transparent,
                  child: name == 'metamask'
                      ? SvgPicture.string(TopupWallet.logo, fit: BoxFit.contain)
                      : SvgPicture.asset(
                          'packages/citizen_assets/icons/$name.svg',
                          fit: BoxFit.contain,
                        ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!;
      });
      var colored = 0;
      for (var i = 0; i < pixels!.lengthInBytes; i += 4) {
        final r = pixels.getUint8(i),
            g = pixels.getUint8(i + 1),
            b = pixels.getUint8(i + 2);
        final matches = switch (name) {
          'ethereum' => b > r && b > g && b < 245,
          'metamask' => r > 200 && g > 50 && g < 180 && b < 100,
          _ => (g > 140 && r < 130 && b > 80) || (r > 80 && b > 100 && g < 130),
        };
        if (matches) colored++;
      }
      expect(colored, greaterThan(20), reason: name);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('初始空输入、三处文案与中文图标；无效金额不建单，合法金额实时换算', (tester) async {
    final api = FakeApi(), store = MemoryStore();
    var opened = 0;
    await tester.pumpWidget(
      TestLanguageApp(
        home: TopupSheet(
          accountId: '0x${'04' * 32}',
          token: 'USDT',
          api: api,
          store: store,
          paymentOpener: (_) async {
            opened++;
            return null;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('充值1美元获得1000元公民币。'), findsNothing);
    expect(find.text('充值1美元获得1000元公民币，充值仅限1000的整数倍。'), findsOneWidget);
    expect(find.text('请输入充值金额'), findsOneWidget);
    expect(find.text('0.00USDT'), findsOneWidget);
    final field = find.byKey(const ValueKey('topup-amount'));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('以太坊'), findsOneWidget);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    final icon = find.byKey(const ValueKey('topup-network-ethereum'));
    expect(tester.getSize(icon), const Size(20, 20));
    final decoration =
        tester.widget<Container>(icon).decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xFF627EEA));
    expect(decoration.borderRadius, BorderRadius.circular(4));
    expect(
      tester
          .widgetList<SvgPicture>(find.byType(SvgPicture))
          .map((v) => v.width),
      [24.0, 13.0],
    );
    final confirm = find.byKey(const ValueKey('topup-confirm'));
    final handle = find.byKey(const ValueKey('topup-handle'));
    expect(
      tester.getTopLeft(handle).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('topup-metamask-logo'))).dy,
      ),
    );
    for (final bad in [
      '',
      '0',
      '999',
      '1100',
      '1500',
      '1000.01',
      '-1000',
      '1e3',
      '184467440737096000',
    ]) {
      await tester.enterText(field, bad);
      await tester.pump();
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      expect(find.text('0.00USDT'), findsOneWidget);
      expect(opened, 0);
    }
    for (final (amount, displayed, payment) in [
      ('1000', '1,000', '1.00USDT'),
      ('2000', '2,000', '2.00USDT'),
      ('1234000', '1,234,000', '1,234.00USDT'),
    ]) {
      await tester.enterText(field, amount);
      await tester.pump();
      expect(find.text(displayed), findsOneWidget);
      expect(find.text(payment), findsOneWidget);
    }
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, '1,234,000.00');
    await tester.enterText(field, '1e3');
    await tester.pump();
    expect(find.text('0.00USDT'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    expect(api.requests, 0);
    expect(store.values, isEmpty);
    api.close();
  });
  testWidgets('两行标题对齐控件中心，小字右移一字，两币种付款量分别显示', (tester) async {
    for (final scale in [1.0, 1.4]) {
      for (final token in ['USDT', 'USDC']) {
        await tester.pumpWidget(
          TestLanguageApp(
            key: UniqueKey(),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(480, 900),
                textScaler: TextScaler.linear(scale),
              ),
              child: TopupSheet(
                accountId: '0x${'04' * 32}',
                token: token,
                paymentOpener: (_) async => null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(const ValueKey('topup-amount'));
        expect(
          tester.getCenter(find.text('充值金额')).dy,
          closeTo(tester.getCenter(field).dy, 0.01),
        );
        final icon = find.byKey(const ValueKey('topup-network-ethereum'));
        final coin = find.text('以太坊');
        final amount = find.byKey(const ValueKey('topup-pay-amount'));
        final quote = find.byKey(const ValueKey('topup-pay-column'));
        final network = find.text('支付网络');
        expect(tester.getTopLeft(icon).dx, tester.getTopLeft(field).dx);
        expect(find.text('支付金额'), findsNothing);
        for (final aligned in [coin, amount, network]) {
          expect(
            tester.getCenter(aligned).dy,
            closeTo(tester.getCenter(icon).dy, 0.01),
          );
        }
        expect(
          tester.getTopLeft(coin).dx,
          greaterThan(tester.getTopRight(icon).dx),
        );
        expect(
          tester.getTopLeft(quote).dx,
          closeTo(
            (tester.getTopLeft(network).dx + tester.getTopRight(field).dx) / 2,
            0.01,
          ),
        );
        expect(
          tester.getTopLeft(amount).dx,
          greaterThanOrEqualTo(tester.getTopRight(coin).dx),
        );
        expect(
          tester.widgetList<Padding>(
            find.ancestor(of: network, matching: find.byType(Padding)),
          ),
          contains(
            isA<Padding>().having(
              (widget) => widget.padding,
              'padding',
              const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        );
        expect(
          tester.getTopRight(amount).dx,
          closeTo(tester.getTopRight(field).dx, 0.01),
        );
        expect(
          tester.getTopLeft(find.text('充值1美元获得1000元公民币，充值仅限1000的整数倍。')).dx -
              tester.getTopLeft(field).dx,
          closeTo(12 * scale, 0.01),
        );
        expect(find.text('0.00$token'), findsOneWidget);
        for (final amount in [1000, 2000, 10000]) {
          await tester.enterText(field, '$amount');
          await tester.pump();
          expect(find.text('${amount ~/ 1000}.00$token'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    }
  });
  testWidgets('真实底部弹窗默认聚焦，输入框与确认按钮均在键盘上方', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showTopup(
                context,
                accountId: '0x${'04' * 32}',
                token: 'USDC',
                paymentOpener: (_) async => null,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    const keyboardHeight = 250.0;
    tester.view.viewInsets = FakeViewPadding(
      bottom: keyboardHeight * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('topup-amount'));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    final confirm = find.byKey(const ValueKey('topup-confirm'));
    final keyboardTop =
        tester.view.physicalSize.height / tester.view.devicePixelRatio -
        keyboardHeight;
    expect(tester.getRect(field).bottom, lessThanOrEqualTo(keyboardTop));
    expect(tester.getRect(confirm).bottom, lessThanOrEqualTo(keyboardTop));
    expect(
      tester.getRect(confirm).top,
      greaterThan(tester.getRect(find.text('支付网络')).bottom),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('两个币种用确认按钮付款，图标仅展示且连点只交付一次', (tester) async {
    var combinations = 0;
    for (final token in ['USDT', 'USDC']) {
      for (var package = 0; package < 2; package++) {
        final api = FakeApi(), opened = <TopupSelection>[];
        final waiting = Completer<TopupRecord?>();
        await tester.pumpWidget(
          TestLanguageApp(
            key: UniqueKey(),
            home: TopupSheet(
              accountId: '0x${'04' * 32}',
              token: token,
              api: api,
              store: MemoryStore(),
              paymentOpener: (selection) {
                opened.add(selection);
                return waiting.future;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('topup-amount')),
          package == 0 ? '1000' : '2000',
        );
        await tester.pump();
        final confirm = find.byKey(const ValueKey('topup-confirm'));
        await tester.tap(find.byKey(const ValueKey('topup-network-ethereum')));
        await tester.pump();
        expect(opened, isEmpty);
        await tester.tap(confirm);
        await tester.pump();
        await tester.tap(confirm);
        expect(opened.length, 1);
        expect(opened.single.toJson(), {
          'token': token,
          'package_id': package == 0 ? 'pkg_1' : 'pkg_2',
          'network': 'ethereum',
        });
        expect(api.requests, 0);
        combinations++;
        api.close();
      }
    }
    expect(combinations, 4);
  });
  testWidgets('签名或本地保存失败停留原弹窗并恢复确认按钮', (tester) async {
    final api = FakeApi();
    await tester.pumpWidget(
      TestLanguageApp(
        home: TopupSheet(
          accountId: '0x${'04' * 32}',
          token: 'USDC',
          api: api,
          store: MemoryStore(),
          paymentOpener: (_) async =>
              throw StateError('synthetic signing failure'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('topup-amount')), '1000');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('topup-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('充值未完成，请核实本地订单'), findsOneWidget);
    expect(find.byType(TopupWebviewPage), findsNothing);
    expect(api.requests, 0);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('topup-confirm')))
          .onPressed,
      isNotNull,
    );
    api.close();
  });
  testWidgets('窄屏大字体和键盘下能滚动输入及点击确认', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      TestLanguageApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            viewInsets: EdgeInsets.only(bottom: 240),
            textScaler: TextScaler.linear(2),
          ),
          child: TopupSheet(
            accountId: '0x${'04' * 32}',
            token: 'USDT',
            api: FakeApi(),
            store: MemoryStore(),
            paymentOpener: (_) => Completer<TopupRecord?>().future,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('topup-amount')),
      '1000000',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('topup-confirm')));
    await tester.tap(find.byKey(const ValueKey('topup-confirm')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('付款结束关闭唯一充值弹窗，返回原账户详情，不打开结果页', (tester) async {
    final api = FakeApi();
    var opened = 0;
    await tester.pumpWidget(
      TestLanguageApp(
        home: Builder(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('原账户详情')),
            body: TextButton(
              onPressed: () => showTopup(
                context,
                accountId: '0x${'04' * 32}',
                token: 'USDC',
                api: api,
                store: MemoryStore(),
                paymentOpener: (selection) async {
                  opened++;
                  return null;
                },
              ),
              child: const Text('充值入口'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('充值入口'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      find.byKey(const ValueKey('topup-confirm')).hitTestable(),
      findsOneWidget,
    );
    await tester.enterText(find.byKey(const ValueKey('topup-amount')), '1000');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('topup-confirm')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('原账户详情'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(TopupDetails), findsNothing);
    expect(api.requests, 0);
    api.close();
  });
}
