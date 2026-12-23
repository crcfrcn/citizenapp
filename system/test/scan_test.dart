// 验证扫码预览、设备资源关闭、码型校验和结果分派。

import 'dart:async';
import 'dart:typed_data';

import 'package:citizen_system/qr.dart';
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import './language.dart';
import './sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 验证各扫码用途的码型拒绝、签名指引及文档分派。 / Verify the code rejection, signature guidelines and document distribution for each scanning purpose.

/// 扫码填地址时扫到签名请求:必须给明确去向,不得用「无法识别」含糊过去。 / When scanning the code to fill in the address, scan the signature request: the address must be clearly given, and should not be vaguely passed with "unrecognizable".
///
/// 签名请求(广场动作 / 公民身份 / 注册局占号换绑)统一在「聊天 → 扫一扫」处理; / Signature requests (square action / citizenship / registry account change) are processed in "Chat → Scan";
/// 交易页与多签各页的地址框扫码都走 [QrScanMode.transfer],共用这一条提示。 / Scan the code of the transaction page and the address box of each page [QrScanMode.transfer], and share this prompt.
late TestCitizenSdkHarness _core;

void _registerScan() {
  _core = TestCitizenSdkHarness(physicalUi: true);
  late String signRequestCode;
  late String accountCode;
  setUp(() async {
    accountCode = await _core.sdk.encodeAccountId(testCitizenAccountId);
    signRequestCode = (await _core.sdk.encodeDocument(
      CitizenQrContent.signRequest(
        requestId: 'hint-request-00001',
        expiresAt: BigInt.from(
          DateTime.now().millisecondsSinceEpoch ~/ 1000 +
              maxQrRequestLifetimeSeconds,
        ),
        signerAccountId: testCitizenAccountId,
        action: CitizenQrActions.squareAccountAction,
        reviewPayload: Uint8List.fromList([1]),
      ),
    )).canonicalText;
  });

  testWidgets('transfer 模式扫到签名请求:指路聊天扫一扫,不回传结果', (tester) async {
    QrScanTransferResult? popped;
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      TestLanguageApp(
        navigatorKey: navigatorKey,
        home: const SizedBox.shrink(),
      ),
    );

    unawaitedPush(navigatorKey, signRequestCode).then((value) {
      popped = value;
    });
    await tester.pumpAndSettle();

    expect(find.text('这是签名请求'), findsOneWidget);
    expect(find.text('此处只扫收款地址。请到「聊天 → 扫一扫」。'), findsOneWidget);
    expect(tester.widget<AlertDialog>(find.byType(AlertDialog)).title, isNull);
    // 未识别文案不得同时出现:两条提示并存等于没给去向。 / Unrecognized copywriting shall not appear at the same time: the coexistence of two prompts is equivalent to no direction.
    expect(find.text('无法识别二维码'), findsNothing);

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    // 扫码页停留在原地继续扫,不带结果返回调用方。 / The scanning page stays in place and continues to scan, and returns to the caller without results.
    expect(find.byType(QrScanPage), findsOneWidget);
    expect(popped, isNull);
  });

  testWidgets('通讯录和用户码入口扫到签名请求保持各自原错误弹窗', (tester) async {
    for (final mode in [QrScanMode.contact, QrScanMode.userContactValue]) {
      final navigatorKey = await pumpScannerHost(tester);
      unawaitedPushMode(navigatorKey, signRequestCode, mode);
      await tester.pumpAndSettle();
      expect(
        find.text(mode == QrScanMode.contact ? '无法识别二维码' : '这不是用户码'),
        findsOneWidget,
      );
      expect(find.text('请扫描当前入口支持的二维码'), findsNothing);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.byType(QrScanPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('账户目标入口拒绝签名请求码', (tester) async {
    final navigatorKey = await pumpScannerHost(tester);
    unawaitedPushMode(navigatorKey, signRequestCode, QrScanMode.accountTarget);
    await tester.pumpAndSettle();
    expect(find.text('二维码类型不符'), findsOneWidget);
    expect(find.text('请扫描账户码'), findsOneWidget);
  });

  testWidgets('签名入口拒绝账户码', (tester) async {
    final navigatorKey = await pumpScannerHost(tester);
    unawaitedPushMode(navigatorKey, accountCode, QrScanMode.signRequest);
    await tester.pumpAndSettle();
    expect(find.text('二维码类型不符'), findsOneWidget);
    expect(find.text('请扫描签名请求二维码'), findsOneWidget);
  });

  testWidgets('用户资料入口拒绝账户码并提示扫描用户码', (tester) async {
    final navigatorKey = await pumpScannerHost(tester);
    unawaitedPushMode(navigatorKey, accountCode, QrScanMode.userContactValue);
    await tester.pumpAndSettle();
    expect(find.text('这不是用户码'), findsOneWidget);
    expect(find.textContaining('只有「用户主页」出示的用户码'), findsOneWidget);
  });

  testWidgets('钱包用途只返回SDK钱包地址，内容不需要CID', (tester) async {
    final nav = await pumpScannerHost(tester);
    final route = unawaitedPushMode(nav, accountCode, QrScanMode.wallet);
    await tester.pumpAndSettle();
    final result = await route as CitizenQrScanResult;
    expect(result.document.kind, CitizenQrKind.accountId);
    expect(result.accountId, testCitizenAccountId);
    expect(result.document.cidNumber, isNull);
  });

  for (final kind in ['用户码', '收款码']) {
    testWidgets('钱包用途拒绝$kind，保持扫码页面', (tester) async {
      final content = kind == '用户码'
          ? CitizenQrContent.userContact(
              cidNumber: 'TEST-CID',
              chainId: testCitizenNetwork.chainId,
              genesisHash: testCitizenNetwork.genesisHash,
            )
          : CitizenQrContent.userTransfer(
              requestId: 'wallet-scan-reject',
              expiresAt: BigInt.from(
                DateTime.now().millisecondsSinceEpoch ~/ 1000 + 120,
              ),
              accountId: testCitizenAccountId,
              amount: '1.00',
              symbol: 'GMB',
              offbankCidNumber: 'TEST-OFFBANK',
            );
      final code = (await _core.sdk.encodeDocument(content)).canonicalText;
      final nav = await pumpScannerHost(tester);
      Object? result;
      unawaited(
        unawaitedPushMode(
          nav,
          code,
          QrScanMode.wallet,
        ).then((value) => result = value),
      );
      await tester.pumpAndSettle();
      expect(find.text('请扫描钱包码'), findsWidgets);
      expect(find.byType(QrScanPage), findsOneWidget);
      expect(result, isNull);
    });
  }

  // 创世哈希与地址刻意不同，避免字段互换时仍通过断言。
  final genesis = '0x${'11' * 32}';
  final recipient = '0x${'22' * 32}';
  for (final (kind, cid, subject) in [
    (1, 'CN220-CTZN2-198805200-2026', 'person'),
    (0, 'GD018-SFGF0-201206100-2026', 'institution'),
  ]) {
    final fixed = '{"p":"QR_V1","k":8,"b":{"g":"$genesis","n":"$recipient","c":"$cid","s":$kind}}';
    testWidgets('扫一扫回传长期公民付账户码 $subject', (tester) async {
      final nav = await pumpScannerHost(tester);
      final route = unawaitedPushMode(nav, fixed, QrScanMode.dispatch);
      await tester.pumpAndSettle();
      final result = await route as CitizenQrScanResult;
      expect(result.document.kind, CitizenQrKind.payAccount);
      expect(result.document.genesisHash, genesis);
      expect(result.document.accountId, recipient);
      expect(result.document.cidNumber, cid);
      expect(result.document.recipientKind, subject);
      expect(result.document.expiresAt, isNull);
    });
    testWidgets('签名入口拒绝固定公民付账户码 $subject', (tester) async {
      final nav = await pumpScannerHost(tester);
      unawaitedPushMode(nav, fixed, QrScanMode.signRequest);
      await tester.pumpAndSettle();
      expect(find.text('二维码类型不符'), findsOneWidget);
    });
    test('公民付账户码拒绝附加金额及非法主体 $subject', () async {
      for (final field in ['"s":2', '"s":"$kind"', '"s":$kind,"amount":1']) {
        await expectLater(_core.sdk.parseQr(fixed.replaceFirst('"s":$kind', field)),
            throwsA(isA<CitizenSdkException>()));
      }
    });
  }

  testWidgets('扫一扫把签名请求作为 SDK 文档交给调用方', (tester) async {
    final navigatorKey = await pumpScannerHost(tester);
    final route = unawaitedPushMode(
      navigatorKey,
      signRequestCode,
      QrScanMode.dispatch,
    );
    await tester.pumpAndSettle();
    final result = await route as CitizenQrScanResult;
    expect(result.document.kind, CitizenQrKind.signRequest);
    expect(result.document.action, CitizenQrActions.squareAccountAction);
    expect(result.document.signerAccountId, testCitizenAccountId);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform冷钱包账户码返回后不残留排队错误且不清调用页成功提示', (tester) async {
      final nav = GlobalKey<NavigatorState>();
      final messenger = GlobalKey<ScaffoldMessengerState>();
      final directions = _recordOrientation(tester);
      final orientation = platform == TargetPlatform.android
          ? ScanOrientationObserver()
          : null;
      final host = TestLanguageApp(
        navigatorKey: nav,
        navigatorObservers: [?orientation],
        scaffoldMessengerKey: messenger,
        theme: ThemeData(platform: platform),
        home: const Scaffold(body: Text('钱包调用页')),
      );
      await tester.pumpWidget(
        orientation == null
            ? host
            : Provider<ScanOrientationObserver>.value(
                value: orientation,
                child: host,
              ),
      );
      Object? result;
      var returns = 0;
      unawaited(
        nav.currentState!
            .push<Object?>(
              MaterialPageRoute(
                builder: (_) => QrScanPage(
                  mode: QrScanMode.coldAccountImport,
                  qr: _core.sdk,
                ),
              ),
            )
            .then((value) {
              result = value;
              returns++;
              messenger.currentState!.showSnackBar(
                const SnackBar(content: Text('调用页成功提示')),
              );
            }),
      );
      await tester.pumpAndSettle();
      await scannerUntil(
        tester,
        () => find.byType(Texture).evaluate().isNotEmpty,
      );
      expect(directions, [
        if (orientation != null) ...[_portraitDirection, _scanDirections],
      ]);
      for (var i = 0; i < 4; i++) {
        _core.fixture.emit('qrCaptureError', [
          'camera',
          CitizenSdkErrorCode.unavailable.index + 1,
          'synthetic camera failure',
          CitizenSdkFailureStage.admission.index + 1,
        ]);
      }
      await scannerUntil(tester, () => find.text('扫码失败').evaluate().isNotEmpty);
      expect(find.text('扫码失败'), findsOneWidget);
      _core.fixture.scanText(
        accountCode,
        CitizenQrScanPurpose.coldAccountImport,
      );
      _core.fixture.scanText(
        accountCode,
        CitizenQrScanPurpose.coldAccountImport,
      );
      await scannerUntil(tester, () => returns == 1);
      await tester.pumpAndSettle();
      final scanned = result as CitizenQrScanResult;
      expect(scanned.purpose, CitizenQrScanPurpose.coldAccountImport);
      expect(scanned.document.kind, CitizenQrKind.accountId);
      expect(scanned.accountId, testCitizenAccountId);
      expect(returns, 1);
      expect(directions, [
        if (orientation != null) ...[
          _portraitDirection,
          _scanDirections,
          _portraitDirection,
        ],
      ]);
      expect(find.text('调用页成功提示'), findsOneWidget);
      expect(find.text('扫码失败'), findsNothing);
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpAndSettle();
      expect(find.text('扫码失败'), findsNothing);
      await scannerUntil(tester, () => _core.fixture.nativeResources.isEmpty);
    });
  }
  testWidgets('取消扫码只销毁本页错误提示，保留外层已有提示', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final messenger = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      TestLanguageApp(
        navigatorKey: nav,
        scaffoldMessengerKey: messenger,
        home: const Scaffold(body: Text('调用页')),
      ),
    );
    messenger.currentState!.showSnackBar(
      const SnackBar(content: Text('外层已有提示'), duration: Duration(minutes: 1)),
    );
    await tester.pumpAndSettle();
    unawaited(
      nav.currentState!.push<Object?>(
        MaterialPageRoute(
          builder: (_) =>
              QrScanPage(mode: QrScanMode.coldAccountImport, qr: _core.sdk),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await scannerUntil(
      tester,
      () => find.byType(Texture).evaluate().isNotEmpty,
    );
    _core.fixture.emit('qrCaptureError', [
      'camera',
      CitizenSdkErrorCode.permissionDenied.index + 1,
      'synthetic permission failure',
      CitizenSdkFailureStage.admission.index + 1,
    ]);
    await scannerUntil(tester, () => find.text('扫码失败').evaluate().isNotEmpty);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('外层已有提示'), findsOneWidget);
    expect(find.text('扫码失败'), findsNothing);
    await scannerUntil(tester, () => _core.fixture.nativeResources.isEmpty);
    messenger.currentState!.removeCurrentSnackBar();
    await tester.pumpAndSettle();
  });
}

Future<GlobalKey<NavigatorState>> pumpScannerHost(WidgetTester tester) async {
  final navigatorKey = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    TestLanguageApp(navigatorKey: navigatorKey, home: const SizedBox.shrink()),
  );
  return navigatorKey;
}

Future<Object?> unawaitedPushMode(
  GlobalKey<NavigatorState> navigatorKey,
  String initialCode,
  QrScanMode mode,
) {
  return navigatorKey.currentState!.push<Object?>(
    MaterialPageRoute(
      builder: (_) => QrScanPage(
        mode: mode,
        initialCode: initialCode,
        qr: _qrFor(initialCode),
      ),
    ),
  );
}

Future<QrScanTransferResult?> unawaitedPush(
  GlobalKey<NavigatorState> navigatorKey,
  String initialCode,
) {
  return navigatorKey.currentState!.push<QrScanTransferResult>(
    MaterialPageRoute(
      builder: (_) => QrScanPage(
        mode: QrScanMode.transfer,
        initialCode: initialCode,
        qr: _qrFor(initialCode),
      ),
    ),
  );
}

// 页面提示只读取真实Core的文档类别，不在App另写解析器。 / Page hints use only the document kind reported by the actual Core; do not implement another parser in the app.
CitizenSdk _qrFor(String code) => _core.sdk;

Future<void> scannerUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

// 验证地址扫码唯一入口、用途、返回账户及取消不回调。 / Verify the address to scan the unique entrance, purpose, return to the account and cancel without callback.

/// 全仓「扫码填地址」唯一组件的契约测试。 / Contract test of the only component of "scan the code to fill in the address" in the whole warehouse.
///
/// 三处调用方(链上支付、多签转账、安全基金转账)都只经此组件扫码,所以这里钉住的 / The three callers (on-chain payment, multi-sign transfer, safety fund transfer) only scan the code through this component, so it is pinned here.
/// 是全仓行为:只进 [QrScanMode.transfer](绝不进签名分支)、只回传 CC58、空结果不回调。 / It is a full warehouse behavior: only enter [QrScanMode.transfer] (never enter the signature branch), only send back CC58, and do not call back the empty result.
void _registerAddress() {
  final core = TestCitizenSdkHarness(physicalUi: true);
  late CitizenSdk sdk;
  setUp(() => sdk = core.sdk);
  Widget host({required ValueChanged<String> onAddressScanned}) {
    return Provider<CitizenSdk>.value(
      value: sdk,
      child: TestLanguageApp(
        home: Scaffold(
          body: TextField(
            decoration: InputDecoration(
              suffixIcon: AddressScanButton(onAddressScanned: onAddressScanned),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('渲染为带扫码提示的按钮', (tester) async {
    await tester.pumpWidget(host(onAddressScanned: (_) {}));

    final button = tester.widget<IconButton>(find.byType(IconButton));
    expect(button.tooltip, '扫码填入收款地址');
  });

  testWidgets('点击进入 transfer 扫码页,标题为扫码填入收款地址', (tester) async {
    await tester.pumpWidget(host(onAddressScanned: (_) {}));

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();

    final page = tester.widget<QrScanPage>(find.byType(QrScanPage));
    // 只认地址类码:签名请求在此模式下会被扫码页挡回,不会走到调用方。 / Only recognize the address code: The signature request will be blocked by the scanning page in this mode and will not go to the caller.
    expect(page.mode, QrScanMode.transfer);
    expect(page.customTitle, '扫码填入收款地址');
  });

  testWidgets('扫码页回传收款码结果时只把 CC58 交给调用方', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    final scanned = <String>[];
    await tester.pumpWidget(
      Provider<CitizenSdk>.value(
        value: sdk,
        child: TestLanguageApp(
          navigatorKey: navigatorKey,
          home: Scaffold(
            body: TextField(
              decoration: InputDecoration(
                suffixIcon: AddressScanButton(onAddressScanned: scanned.add),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop(
      const QrScanTransferResult(
        toAddress: '5GrwvaEF5zXb26Fz9rcQpDWS57CtERHpNehXCPcNoHGKutQY',
        amount: '100.50',
        symbol: 'GMB',
        memo: '房租',
        offbank: 'CN001-SFGF-000000001-2026',
      ),
    );
    await tester.pumpAndSettle();

    // 金额、备注、清算行一律丢弃:本组件只负责填地址,不承接支付。 / The amount, remarks and offbank are all discarded: This component is only responsible for filling in the address and does not undertake payment.
    expect(scanned, ['5GrwvaEF5zXb26Fz9rcQpDWS57CtERHpNehXCPcNoHGKutQY']);
  });

  testWidgets('用户取消扫码时不回调', (tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    var callCount = 0;
    await tester.pumpWidget(
      Provider<CitizenSdk>.value(
        value: sdk,
        child: TestLanguageApp(
          navigatorKey: navigatorKey,
          home: Scaffold(
            body: TextField(
              decoration: InputDecoration(
                suffixIcon: AddressScanButton(
                  onAddressScanned: (_) => callCount += 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    expect(callCount, 0);
  });
}

void main() {
  group('扫码设备与预览', _captureTests);
  group('扫码用途', _registerScan);
  group('地址按钮', _registerAddress);
  testWidgets('Android 扫码方向跟随全屏路由并忽略扫码弹窗', (tester) async {
    final directions = _recordOrientation(tester);
    final navigatorKey = GlobalKey<NavigatorState>();
    final orientation = ScanOrientationObserver();
    addTearDown(orientation.dispose);
    await tester.pumpWidget(
      Provider<ScanOrientationObserver>.value(
        value: orientation,
        child: TestLanguageApp(
          navigatorKey: navigatorKey,
          navigatorObservers: [orientation],
          home: const Scaffold(body: Text('首页')),
        ),
      ),
    );
    final navigator = navigatorKey.currentState!;
    MaterialPageRoute<void> scanner() => MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: ScanLayout(
          preview: const SizedBox.expand(),
          hint: '扫码',
          tools: ScanTools(onGallery: () {}, onTorch: () {}, torchOn: false),
        ),
      ),
    );
    MaterialPageRoute<void> regular() =>
        MaterialPageRoute<void>(builder: (_) => const Scaffold());
    void showError() {
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(ScanLayout)),
          builder: (_) => const AlertDialog(title: Text('请继续扫码')),
        ),
      );
    }

    expect(directions, [_portraitDirection]);
    unawaited(navigator.push(scanner()));
    await tester.pumpAndSettle();
    expect(directions, [_portraitDirection, _scanDirections]);
    showError();
    await tester.pumpAndSettle();
    expect(directions, [_portraitDirection, _scanDirections]);

    unawaited(navigator.push(regular()));
    await tester.pumpAndSettle();
    expect(directions, [
      _portraitDirection,
      _scanDirections,
      _portraitDirection,
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(directions.last, _scanDirections);
    final count = directions.length;
    navigator.pop();
    await tester.pumpAndSettle();
    expect(directions, hasLength(count));

    unawaited(navigator.pushReplacement<void, void>(regular()));
    await tester.pumpAndSettle();
    expect(directions.last, _portraitDirection);

    final removed = scanner();
    unawaited(navigator.push(removed));
    await tester.pumpAndSettle();
    showError();
    await tester.pumpAndSettle();
    navigator.removeRoute(removed);
    await tester.pumpAndSettle();
    expect(directions, [
      _portraitDirection,
      _scanDirections,
      _portraitDirection,
      _scanDirections,
      _portraitDirection,
      _scanDirections,
      _portraitDirection,
    ]);
  });
}

const _portraitDirection = ['DeviceOrientation.portraitUp'];
const _scanDirections = [
  ..._portraitDirection,
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];

List<List<String>> _recordOrientation(WidgetTester tester) {
  final requests = <List<String>>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemChrome.setPreferredOrientations') {
      requests.add(List<String>.from(call.arguments as List));
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return requests;
}

// 验证迟到采集关闭、真实排空和更换SDK时的资源隔离。 / Verify the resource isolation when late collection is closed, real emptying and replacing the SDK.

// 使用真实SDK采集资源；只控制物理相机打开、排空及会话归属。 / Use real SDK to collect resources; only control the physical camera opening, emptying and session ownership.
Widget _controllerView(
  CitizenSdk sdk, {
  ValueChanged<CitizenQrScanResult>? value,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: ScannerView(
    qr: sdk,
    purpose: CitizenQrScanPurpose.generalScan,
    onResult: value ?? (_) {},
  ),
);
Future<void> _controllerUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void _registerController() {
  final core = TestCitizenSdkHarness(physicalUi: true);
  testWidgets('打开尚未完成便退出，迟到摄像资源必须关闭且不展示', (tester) async {
    final opening = Completer<void>();
    core.fixture.cameraOpen = opening;
    final values = <CitizenQrScanResult>[];
    await tester.pumpWidget(_controllerView(core.sdk, value: values.add));
    await _controllerUntil(
      tester,
      () => core.fixture.calls.contains('openCapture'),
    );
    await tester.pumpWidget(const SizedBox());
    expect(core.fixture.nativeResources, isNotEmpty);
    opening.complete();
    await _controllerUntil(tester, () => core.fixture.nativeResources.isEmpty);
    expect(core.fixture.resourceCalls('camera', 'closeResource'), hasLength(1));
    expect(values, isEmpty);
    expect(find.byType(Texture), findsNothing);
  });
  testWidgets('dispose不伪造SDK排空，close未完成时资源仍是未关闭', (tester) async {
    final drain = Completer<void>();
    core.fixture.cameraDrain = drain;
    await tester.pumpWidget(_controllerView(core.sdk));
    await _controllerUntil(
      tester,
      () => find.byType(Texture).evaluate().isNotEmpty,
    );
    await tester.pumpWidget(const SizedBox());
    await _controllerUntil(
      tester,
      () => core.fixture.resourceCalls('camera', 'closeResource').isNotEmpty,
    );
    expect(core.fixture.nativeResources, isNotEmpty);
    drain.complete();
    await _controllerUntil(tester, () => core.fixture.nativeResources.isEmpty);
    expect(core.fixture.resourceCalls('camera', 'closeResource'), hasLength(1));
  });
  testWidgets('更换SDK前先关闭前一个预览，不向新页面交付旧流', (tester) async {
    final peer = await CitizenSdk.open(modules: CitizenSdkModules.qr);
    final oldHost = core.fixture.handles.keys.first,
        newHost = core.fixture.handles.keys.last;
    final drain = Completer<void>();
    try {
      await tester.pumpWidget(_controllerView(core.sdk));
      await _controllerUntil(
        tester,
        () => find.byType(Texture).evaluate().isNotEmpty,
      );
      core.fixture.cameraDrain = drain;
      await tester.pumpWidget(_controllerView(peer));
      await _controllerUntil(
        tester,
        () => core.fixture.resourceCalls('camera', 'closeResource').isNotEmpty,
      );
      expect(core.fixture.calls.where((m) => m == 'openCapture'), hasLength(1));
      expect(core.fixture.nativeResources, contains('$oldHost:camera'));
      drain.complete();
      await _controllerUntil(
        tester,
        () => core.fixture.calls.where((m) => m == 'openCapture').length == 2,
      );
      expect(core.fixture.nativeResources, isNot(contains('$oldHost:camera')));
      expect(core.fixture.nativeResources, contains('$newHost:camera'));
      await tester.pumpWidget(const SizedBox());
      await _controllerUntil(
        tester,
        () => core.fixture.nativeResources.isEmpty,
      );
      expect(
        core.fixture.resourceCalls('camera', 'closeResource'),
        hasLength(2),
      );
    } finally {
      if (!drain.isCompleted) drain.complete();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await peer.close();
    }
  });
}

// 验证SDK纹理方向、结构化结果、错误及前后台和退出时序。 / Verify the SDK texture direction, structured results, errors, front-end and exit timing.

Widget _view(
  CitizenSdk sdk, {
  ValueChanged<CitizenQrScanResult>? result,
  ValueChanged<CitizenQrCapture?>? capture,
  ValueChanged<ScannerFailure>? failure,
  CitizenQrScanPurpose purpose = CitizenQrScanPurpose.generalScan,
}) => TestLanguageApp(
  home: ScannerView(
    qr: sdk,
    purpose: purpose,
    onResult: result ?? (_) {},
    onCapture: capture,
    onFailure: failure,
  ),
);
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void _registerPreview() {
  final core = TestCitizenSdkHarness(physicalUi: true);
  for (final response in [false, true]) {
    final page = response ? '签名响应扫码页' : '通用扫码页';
    testWidgets('$page 的分片进度固定在工具卡片上方', (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final sdk = core.sdk;
      final directions = _recordOrientation(tester);
      final orientation = ScanOrientationObserver();
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<CitizenSdk>.value(value: sdk),
            Provider<ScanOrientationObserver>.value(value: orientation),
          ],
          child: TestLanguageApp(
            navigatorKey: navigatorKey,
            navigatorObservers: [orientation],
            home: response
                ? QrSignSessionPage(
                    request: CitizenQrDocument(
                      kind: CitizenQrKind.signRequest,
                      canonicalText: 'fixture-request',
                      expiresAt:
                          DateTime.now().millisecondsSinceEpoch ~/ 1000 +
                              maxQrRequestLifetimeSeconds,
                    ),
                    requestData: 'fixture-request',
                    qr: sdk,
                  )
                : const Scaffold(),
          ),
        ),
      );
      expect(directions, [_portraitDirection]);
      if (response) {
        await tester.tap(find.text('扫描响应'));
      } else {
        unawaited(
          navigatorKey.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => QrScanPage(mode: QrScanMode.dispatch, qr: sdk),
            ),
          ),
        );
      }
      await tester.pumpAndSettle();
      await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
      expect(directions, [_portraitDirection, _scanDirections]);
      final card = find.descendant(
        of: find.byType(ScanTools),
        matching: find.byType(Container),
      );
      final progress = find.text('正在接收二维码 37%');
      final scanFrame = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.painter.runtimeType.toString() == '_ScanCornerPainter',
      );
      final scanner = find.byType(ScannerView);
      final scannerState = tester.state(scanner);
      final originalCard = tester.getRect(card);
      final originalFrame = tester.getRect(scanFrame);
      final originalPreview = tester.getRect(find.byType(Texture));
      expect(originalCard.size, const Size(279, 83));
      expect(originalCard.bottom, 655);
      expect(originalFrame.width, closeTo(236.25, 0.01));
      expect(originalFrame.center.dy, closeTo(56 + 611 * 0.37, 0.01));
      expect(progress, findsNothing);

      core.fixture.emit('qrCaptureProgress', ['camera', 37]);
      await _until(tester, () => progress.evaluate().isNotEmpty);
      final caption = tester.getRect(progress);
      expect(tester.getRect(card), originalCard);
      expect(tester.getRect(find.byType(Texture)), originalPreview);
      expect(originalCard.top - caption.bottom, 8);
      expect(caption.center.dx, originalCard.center.dx);
      expect(tester.widget<Text>(progress).style?.fontSize, 13);
      expect(tester.widget<Text>(progress).style?.color, Colors.white);

      for (final (size, safe, cardWidth) in [
        (const Size(667, 375), const FakeViewPadding(), 266.8),
        (
          const Size(568, 320),
          const FakeViewPadding(left: 20, right: 12, bottom: 18),
          214.4,
        ),
      ]) {
        tester.view.physicalSize = size;
        tester.view.padding = safe;
        await tester.pump();
        final frame = tester.getRect(scanFrame);
        final tools = tester.getRect(card);
        final caption = tester.getRect(progress);
        expect(tester.state(scanner), same(scannerState));
        expect(tools.width, closeTo(cardWidth, 0.01));
        expect(tools.height, 83);
        expect(tools.right, closeTo(size.width - safe.right, 0.01));
        expect(tools.bottom, closeTo(size.height - safe.bottom - 12, 0.01));
        expect(tools.left - tester.getRect(scanner).right, closeTo(16, 0.01));
        expect(frame.left, greaterThanOrEqualTo(safe.left + 8));
        expect(frame.width, greaterThan(0));
        expect(frame.width, closeTo(frame.height, 0.01));
        expect(frame.right, lessThan(caption.left));
        expect(frame.overlaps(tools), isFalse);
        expect(tools.top - caption.bottom, 8);
        expect(caption.center.dx, closeTo(tools.center.dx, 0.01));
        expect(
          find.ancestor(
            of: progress,
            matching: find.byWidgetPredicate(
              (widget) => widget is ColoredBox && widget.color == Colors.black,
            ),
          ),
          findsOneWidget,
        );
      }

      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pump();
      final largeCaption = tester.getRect(progress);
      expect(tester.getRect(scanFrame).right, lessThan(largeCaption.left));
      expect(tester.getRect(card).top - largeCaption.bottom, 8);
      expect(tester.takeException(), isNull);
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.pump();

      core.fixture.emit('qrCaptureProgress', ['camera', 100]);
      final landscapeCard = tester.getRect(card);
      final landscapeFrame = tester.getRect(scanFrame);
      await _until(tester, () => progress.evaluate().isEmpty);
      expect(tester.getRect(card), landscapeCard);
      expect(tester.getRect(scanFrame), landscapeFrame);

      tester.view.physicalSize = const Size(375, 667);
      tester.view.resetPadding();
      await tester.pump();
      expect(tester.getRect(card), originalCard);
      expect(tester.getRect(scanFrame), originalFrame);
      expect(tester.getRect(find.byType(Texture)), originalPreview);
      expect(core.fixture.calls.where((m) => m == 'openCapture'), hasLength(1));
      expect(directions, [_portraitDirection, _scanDirections]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ScanLayout), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await _until(tester, () => core.fixture.nativeResources.isEmpty);
      expect(directions, [
        _portraitDirection,
        _scanDirections,
        _portraitDirection,
      ]);
    });
  }
  testWidgets('预览只应用SDK剩余角度并保留纹理比例，方向事件更新同一资源', (tester) async {
    await tester.pumpWidget(_view(core.sdk));
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    for (final rotation in [0, 270, 180, 90, 0]) {
      core.fixture.emit('qrCapturePreview', ['camera', 480, 640, rotation]);
      await _until(tester, () {
        final box = tester.widget<RotatedBox>(find.byType(RotatedBox));
        final size = box.child! as SizedBox;
        return box.quarterTurns == rotation ~/ 90 &&
            size.width == 480 &&
            size.height == 640;
      });
      final rotated = tester.widget<RotatedBox>(find.byType(RotatedBox));
      final size = rotated.child! as SizedBox;
      expect(size.width, 480);
      expect(size.height, 640);
      expect((size.child! as Texture).textureId, 4);
    }
    expect(core.fixture.calls.where((m) => m == 'openCapture'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => core.fixture.nativeResources.isEmpty);
    expect(core.fixture.resourceCalls('camera', 'closeResource'), hasLength(1));
  });
  testWidgets('SDK纹理与结构化扫码结果原样转发', (tester) async {
    final values = <CitizenQrScanResult>[];
    CitizenQrCapture? capture;
    await tester.pumpWidget(
      _view(core.sdk, result: values.add, capture: (value) => capture = value),
    );
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 4);
    final wire = await core.sdk.encodeAccountId(testCitizenAccountId);
    final captured = capture!.results.first;
    core.fixture.scanText(wire, CitizenQrScanPurpose.generalScan);
    await _until(tester, () => values.isNotEmpty);
    expect(values.single, same(await captured));
    expect(values.single.accountId, testCitizenAccountId);
    expect(values.single.purpose, CitizenQrScanPurpose.generalScan);
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => core.fixture.nativeResources.isEmpty);
  });
  testWidgets('SDK权限/设备错误按稳定类别投影，不读取异常字符串猜测', (tester) async {
    core.fixture.cameraError = CitizenSdkErrorCode.permissionDenied;
    final failures = <ScannerFailure>[];
    await tester.pumpWidget(_view(core.sdk, failure: failures.add));
    await _until(tester, () => failures.isNotEmpty);
    expect(failures.single.kind, ScannerFailureKind.permissionDenied);
    expect(find.byType(Texture), findsNothing);
    expect(core.fixture.nativeResources, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('前后台只转发SDK暂停恢复，退出等待真实资源close', (tester) async {
    await tester.pumpWidget(_view(core.sdk));
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    final before = core.fixture.calls.where((m) => m == 'pauseCapture').length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await _until(
      tester,
      () =>
          core.fixture.calls.where((m) => m == 'pauseCapture').length > before,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _until(tester, () => core.fixture.calls.contains('resumeCapture'));
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => core.fixture.nativeResources.isEmpty);
    expect(core.fixture.resourceCalls('camera', 'closeResource'), hasLength(1));
  });
  testWidgets('换轮排空旧资源时不投递旧错误，新轮真实错误仍投递', (tester) async {
    final failures = <ScannerFailure>[];
    await tester.pumpWidget(_view(core.sdk, failure: failures.add));
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    final drain = Completer<void>();
    core.fixture.cameraDrain = drain;
    await tester.pumpWidget(
      _view(
        core.sdk,
        failure: failures.add,
        purpose: CitizenQrScanPurpose.coldAccountImport,
      ),
    );
    await tester.pump();
    core.fixture.emit('qrCaptureError', [
      'camera',
      CitizenSdkErrorCode.unavailable.index + 1,
      'synthetic stale frame',
      CitizenSdkFailureStage.admission.index + 1,
    ]);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(failures, isEmpty);
    core.fixture.cameraDrain = null;
    drain.complete();
    await _until(
      tester,
      () => core.fixture.calls.where((x) => x == 'openCapture').length == 2,
    );
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    core.fixture.emit('qrCaptureError', [
      'camera',
      CitizenSdkErrorCode.permissionDenied.index + 1,
      'synthetic current error',
      CitizenSdkFailureStage.admission.index + 1,
    ]);
    await _until(tester, () => failures.isNotEmpty);
    expect(failures.single.kind, ScannerFailureKind.permissionDenied);
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => core.fixture.nativeResources.isEmpty);
  });
  testWidgets('离开预览后延迟采集错误不再进入已销毁页面', (tester) async {
    final failures = <ScannerFailure>[];
    await tester.pumpWidget(_view(core.sdk, failure: failures.add));
    await _until(tester, () => find.byType(Texture).evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    await _until(tester, () => core.fixture.nativeResources.isEmpty);
    core.fixture.emit('qrCaptureError', [
      'camera',
      CitizenSdkErrorCode.unavailable.index + 1,
      'synthetic closed frame',
      CitizenSdkFailureStage.admission.index + 1,
    ]);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(failures, isEmpty);
  });
}

// 布局用例使用失败占位保留二维码区域，独立于相机和原生渲染。
class _LayoutSdk implements CitizenSdk {
  @override
  Never get qrProfile => throw StateError('layout fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _captureTests() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform 扫码卡片小屏大字体', (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var galleries = 0;
      var torch = false;
      await tester.pumpWidget(
        TestLanguageApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              padding: const EdgeInsets.only(bottom: 34),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => ScanTools(
                onGallery: () => galleries++,
                onTorch: () => setState(() => torch = !torch),
                torchOn: torch,
              ),
            ),
          ),
        ),
      );
      final gallery = find.widgetWithText(TextButton, '相册');
      final flashlight = find.widgetWithText(TextButton, '手电筒');
      expect(
        tester.getCenter(gallery).dx,
        lessThan(tester.getCenter(flashlight).dx),
      );
      expect(tester.getRect(flashlight).bottom, lessThanOrEqualTo(446));
      expect(tester.getSize(gallery).width, tester.getSize(flashlight).width);
      await tester.tap(gallery);
      expect(galleries, 1);
      await tester.tap(flashlight);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextButton, '关闭'), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.flashlight_on_rounded)).color,
        const Color(0xfff0b429),
      );
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({platform}));

    testWidgets('$platform 小屏大字体下二维码区域和主要操作可见', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final sdk = _LayoutSdk();
      Future<void> pump(Widget page) => tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: sdk,
          child: TestLanguageApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                padding: EdgeInsets.only(
                  bottom: platform == TargetPlatform.iOS ? 34 : 24,
                ),
              ),
              child: child!,
            ),
            home: page,
          ),
        ),
      );

      await pump(
        QrSignSessionPage(
          request: CitizenQrDocument(
            kind: CitizenQrKind.signRequest,
            canonicalText: 'fixture-request',
            expiresAt: DateTime.now().millisecondsSinceEpoch ~/ 1000 +
                maxQrRequestLifetimeSeconds,
          ),
          requestData: 'fixture-request',
          qr: sdk,
        ),
      );
      await tester.pump();
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
      expect(find.byType(AppQrImage).hitTestable(), findsOneWidget);
      expect(find.text('扫描响应').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pump(
        const QrSignResponsePage(
          responseData: 'fixture-response',
          reviewEntries: [
            (key: 'action_type', label: '操作类型', value: '签名动作'),
            (key: 'signer_public_key', label: '签名账户', value: '公开账户标识'),
            (key: 'amount_yuan', label: '金额', value: '123.00 GMB'),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
      expect(find.byType(AppQrImage).hitTestable(), findsOneWidget);
      expect(find.text('完成').hitTestable(), findsOneWidget);
      expect(find.text('签名动作'), findsNothing);
      expect(find.text('123.00 GMB'), findsNothing);
      await tester.ensureVisible(find.text('签名内容'));
      await tester.tap(find.text('签名内容'));
      await tester.pumpAndSettle();
      expect(find.text('操作类型'), findsOneWidget);
      expect(find.text('签名动作'), findsOneWidget);
      expect(find.text('公开账户标识'), findsOneWidget);
      expect(find.text('123.00 GMB'), findsOneWidget);
      expect(find.text('完成').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({platform}));
  }

  group('采集关闭', _registerController);
  group('采集预览', _registerPreview);
}
