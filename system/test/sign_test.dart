// 验证签名审阅、二维码呈现、响应预检和取消。

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:citizen_system/qr.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import './language.dart';
import './sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 验证冷签倒计时、响应预检、取消及不提前消费或提交。 / Verify the countdown of cold signatures, respond to pre-inspection, cancellation and do not consume or submit in advance.

const _account =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _requestId = 'synthetic-request-1';

/// 页面用例只控制SDK验签事实；实际密码学校验由Core及公共ABI测试覆盖。 / The page use case only controls the fact of SDK signature verification; the actual password school verification is covered by Core and public ABI tests.
class _Validation {
  final List<String> responses = [];
  bool reject = true;
  Future<void> validateSignResponse({
    required String sessionId,
    required String response,
  }) async {
    expect(sessionId, _requestId);
    responses.add(response);
    if (reject) {
      throw const CitizenSdkException(
        code: CitizenSdkErrorCode.integrity,
        message: '合成签名无效',
      );
    }
  }
}

CitizenQrDocument _request({int? expiresAt}) => CitizenQrDocument(
  kind: CitizenQrKind.signRequest,
  canonicalText: 'synthetic-request',
  requestId: _requestId,
  expiresAt: expiresAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000 + maxQrRequestLifetimeSeconds,
  action: 0x0400,
  signerAccountId: _account,
  reviewPayload: Uint8List.fromList([4, 0, 1]),
);

Uint8List _nodeTransferPayload({required bool batch}) {
  final remark = utf8.encode('审阅测试备注');
  return Uint8List.fromList([
    if (batch) ...[0x1b, 0, 4],
    4, 0,
    ...List.filled(32, 2),
    0xd2, 4, ...List.filled(14, 0),
    remark.length << 2, ...remark,
    // Immortal era, nonce, extensions, runtime versions and hashes.
    0, 0, 0, 0, 1, 0, 0, 0, 4, 0, 0, 0,
    ...List.filled(64, 0x11),
    0,
  ]);
}

void main() {
  final core = TestCitizenSdkHarness();
  for (final batch in [false, true]) {
    testWidgets('节点转账批量=$batch：无顶栏大字和摘要，完整字段仍可审阅', (tester) async {
      tester.view.physicalSize = batch
          ? const Size(568, 320)
          : const Size(375, 650);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final setup = (await tester.runAsync(() async {
        final opened = await openTestSdk(
          modules:
              CitizenSdkModules.wallet |
              CitizenSdkModules.signing |
              CitizenSdkModules.qr,
          vaultMode: 1,
        );
        final sdk = opened.sdk;
        final prepared = await sdk
            .prepareWalletCreation(wordCount: CitizenWalletWordCount.words12)
            .result;
        final profile = await prepared.commit().result;
        await prepared.release();
        final account = profile.accounts.first.accountId;
        final encoded = await sdk.encodeDocument(
          CitizenQrContent.signRequest(
            requestId: 'app-preview-transfer',
            expiresAt: BigInt.from(
              DateTime.now().millisecondsSinceEpoch ~/ 1000 +
                  maxQrRequestLifetimeSeconds,
            ),
            action: batch ? 0x1b00 : 0x0400,
            signerAccountId: account,
            reviewPayload: _nodeTransferPayload(batch: batch),
          ),
        );
        return (
          sdk: sdk,
          account: account,
          request: await sdk.parseQr(encoded.canonicalText),
        );
      }))!;
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: setup.sdk,
          child: TestLanguageApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showQrSigningReview(
                    context,
                    request: setup.request,
                    accountId: setup.account,
                  ),
                  child: const Text('打开签名审阅'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开签名审阅'));
      final confirm = find.byKey(const ValueKey('qr-confirm-signing'));
      for (var attempt = 0; attempt < 60; attempt++) {
        await tester.pump(const Duration(milliseconds: 20));
        if (confirm.evaluate().isNotEmpty &&
            tester.widget<FilledButton>(confirm).onPressed != null) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
      }
      expect(find.byKey(const ValueKey('qr-signing-error')), findsNothing);
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
      expect(find.byType(BackButton), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'^转账 .+ 给 |^\d+笔转账，本金')),
        findsNothing,
      );
      final rows = tester.widget<QrReviewFields>(find.byType(QrReviewFields)).entries;
      expect(rows.map((row) => row.key).take(3),
          ['action_type', 'genesis_hash', 'signer_public_key']);
      expect(rows.map((row) => row.key).toSet(), hasLength(rows.length));
      expect(rows.singleWhere((row) => row.key == 'signer_public_key').value, setup.account);
      expect(find.text('操作类型'), findsOneWidget);
      expect(find.text(batch ? '遇错停止' : '转账'), findsOneWidget);
      expect(find.text('金额'), findsOneWidget);
      expect(find.textContaining('审阅测试备注'), findsOneWidget);
      expect(find.text(batch ? '完整转账清单' : '收款账户'), findsOneWidget);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      expect(confirm.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('实际 SDK 会话保留共享审阅顺序，未知目标链不借用转出链前缀', () async {
    final opened = await openTestSdk(
      modules: CitizenSdkModules.wallet | CitizenSdkModules.signing | CitizenSdkModules.qr,
      vaultMode: 1,
    );
    final sdk = opened.sdk;
    final prepared = await sdk.prepareWalletCreation(
        wordCount: CitizenWalletWordCount.words12).result;
    final profile = await prepared.commit().result;
    await prepared.release();
    final account = profile.accounts.first.accountId;
    final network = testCitizenNetwork;
    final genesis = citizenAccountIdBytes(network.genesisHash);
    final payload = Uint8List.fromList([
      28, 2, ...List.filled(32, 0xbb), ...genesis, ...List.filled(32, 2),
      100, ...List.filled(15, 0), ...List.filled(8, 1),
      0, 4, 0, 0, 1, 0, 0, 0, 8, 0, 0, 0, ...genesis, ...genesis, 0,
    ]);
    final request = await sdk.encodeDocument(CitizenQrContent.signRequest(
      requestId: 'app-crosschain-review',
      expiresAt: BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000 + 240),
      action: GeneratedQrActionRegistry.actionCodeForKey('crosschain_send')!,
      signerAccountId: account, reviewPayload: payload,
    ));
    final session = sdk.openQrSigning(request, accountId: account);
    addTearDown(session.close);
    final review = await session.ready;
    expect(review.recipientNetwork, isNull);
    final values = {for (final row in review.entries) row.key: row.value};
    expect(values.keys.take(4), ['action_type', 'genesis_hash',
        'destination_genesis_hash', 'signer_public_key']);
    expect(values['recipient_account_id'], '0x${'02' * 32}');
    expect(values['destination_genesis_hash'], '0x${'bb' * 32}');
    expect(values['signer_public_key'], citizenCc58FromAccountId(network, account));
    expect(values.containsKey('asset_origin'), isFalse);
    expect(() => review.entries.clear(), throwsUnsupportedError);
    expect(session.secondsLeft, inInclusiveRange(1, 240));
  });

  testWidgets('登录按原请求倒计时，恢复前台不延长签名期限', (tester) async {
    final setup = (await tester.runAsync(() async {
      final opened = await openTestSdk(
        modules: CitizenSdkModules.wallet | CitizenSdkModules.signing | CitizenSdkModules.qr,
        vaultMode: 1,
      );
      final sdk = opened.sdk;
      final prepared = await sdk.prepareWalletCreation(
          wordCount: CitizenWalletWordCount.words12).result;
      final profile = await prepared.commit().result;
      await prepared.release();
      final account = profile.accounts.first.accountId;
      final end = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3;
      final request = await sdk.encodeDocument(CitizenQrContent.signRequest(
        requestId: 'app-login-review-ttl',
        expiresAt: BigInt.from(end), action: CitizenQrActions.login,
        signerAccountId: account, reviewPayload: Uint8List.fromList(utf8.encode('onstate')),
      ));
      return (sdk: sdk, request: request, account: account, end: end);
    }))!;
    await tester.pumpWidget(Provider<CitizenSdk>.value(
      value: setup.sdk,
      child: TestLanguageApp(home: Builder(builder: (context) => Scaffold(
        body: TextButton(onPressed: () => showQrSigningReview(context,
            request: setup.request, accountId: setup.account), child: const Text('登录审阅')),
      ))),
    ));
    await tester.tap(find.text('登录审阅'));
    final confirm = find.byKey(const ValueKey('qr-confirm-signing'));
    for (var i = 0; i < 60 && find.text('确认登录').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    }
    expect(find.text('确认登录'), findsOneWidget);
    expect(find.text('链上中国平台'), findsOneWidget);
    expect(find.text('所属链'), findsNothing);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.runAsync(() => Future<void>.delayed(
        DateTime.fromMillisecondsSinceEpoch(setup.end * 1000 + 50).difference(DateTime.now())));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byKey(const ValueKey('qr-signing-error')), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('付款预览按需显示完整字段，窄屏弹窗不截断地址', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final address = '0x${'ff' * 32}';
    await tester.pumpWidget(TestLanguageApp(home: Builder(builder: (context) =>
      AlertDialog(scrollable: true, content: QrReviewFields.preview(context, {
        'recipient_account_id': address,
        'remark': '',
        'amount_yuan': '1.00 元',
      })),
    )));
    expect(find.text(address), findsOneWidget);
    expect(find.text('备注'), findsNothing);
    expect(find.text('签名账户'), findsNothing);
    expect(tester.getTopLeft(find.text(address)).dy,
        greaterThan(tester.getTopLeft(find.text('收款账户')).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('审阅按主体显示完整 CID，并保留机构标签和角色前缀', (tester) async {
    const cid = 'CN220-CTZN2-100000001-2026';
    const institution = 'CN220-CREGM-123456789-2026';
    const fields = {
      'cid_number': cid,
      'payer_cid': cid,
      'actor_cid_number': institution,
      'recipient_cid_number': institution,
    };
    await tester.pumpWidget(TestLanguageApp(
      home: Scaffold(body: SingleChildScrollView(child: QrReviewFields(
        entries: [for (final field in fields.entries)
          (key: field.key, label: GeneratedQrActionRegistry.fieldLabelForKey(field.key)!, value: field.value)],
      ))),
    ));
    expect(find.text(cid), findsNWidgets(2));
    expect(find.text(institution), findsNWidgets(2));
    for (final label in ['CID', '付款方CID', '操作机构身份CID号', '收款方身份CID号']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('审阅名称和值各自左对齐，长值完整换行', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: QrReviewFields(
              entries: [
                (key: 'signer_public_key', label: '签名账户', value: 'a' * 100),
                (key: 'amount_yuan', label: '金额', value: '100.00 GMB'),
              ],
            ),
          ),
        ),
      ),
    );
    expect(
      tester.getTopLeft(find.text('签名账户')).dx,
      tester.getTopLeft(find.text('金额')).dx,
    );
    expect(
      tester.getTopLeft(find.text('a' * 100)).dx,
      tester.getTopLeft(find.text('100.00 GMB')).dx,
    );
    expect(
      tester.getSize(find.text('a' * 100)).height,
      greaterThan(tester.getSize(find.text('100.00 GMB')).height),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('App二维码使用唯一主题绿且像素仍由SDK解出原文', (tester) async {
    const message = 'public-app-theme-qr';
    final boundary = GlobalKey();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundary,
              child: SizedBox(
                width: 240,
                height: 240,
                child: AppQrImage(data: message, size: 240, qr: core.sdk),
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 1);
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      final rgb = Uint8List(image.width * image.height * 3);
      final colours = <int>{};
      for (var i = 0; i < image.width * image.height; i++) {
        rgb.setRange(i * 3, i * 3 + 3, bytes, i * 4);
        colours.add(
          (bytes[i * 4] << 16) | (bytes[i * 4 + 1] << 8) | bytes[i * 4 + 2],
        );
      }
      expect(colours, contains(0x019473));
      expect(colours, contains(0xffffff));
      expect(
        core.fixture.decodeRgb(rgb, width: image.width, height: image.height),
        contains(message),
      );
      image.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('真实UR播放器每800毫秒原子换图，支持暂停、单帧和关闭', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: AppQrImage(
            data: List.filled(400, 'public-signing-message').join(),
            signing: true,
            qr: core.sdk,
            size: 320,
          ),
        ),
      ),
    );
    Future<void> flushImage() async {
      for (var attempt = 0; attempt < 10; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
      }
    }

    CustomPainter painter() => tester
        .widget<CustomPaint>(
          find
              .descendant(
                of: find.byType(AppQrImage),
                matching: find.byType(CustomPaint),
              )
              .first,
        )
        .painter!;
    await flushImage();
    expect(find.text('暂停'), findsOneWidget);
    final first = painter();
    await tester.pump(const Duration(milliseconds: 799));
    expect(painter().shouldRepaint(first), isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    await flushImage();
    final second = painter();
    expect(second.shouldRepaint(first), isTrue);
    await tester.tap(find.text('暂停'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    expect(painter().shouldRepaint(second), isFalse);
    await tester.tap(find.text('下一帧'));
    await flushImage();
    expect(painter().shouldRepaint(second), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1600));
    expect(tester.takeException(), isNull);
  });
  late CitizenQrScanResult response;
  setUp(() async {
    final encoded = await core.sdk.encodeDocument(
      CitizenQrContent.signResponse(
        requestId: _requestId,
        expiresAt: BigInt.from(
          DateTime.now().millisecondsSinceEpoch ~/ 1000 + maxQrRequestLifetimeSeconds,
        ),
        signerAccountId: _account,
        signature: Uint8List(64),
      ),
    );
    response = await core.sdk.parseForPurpose(
      encoded.canonicalText,
      CitizenQrScanPurpose.externalSignature,
    );
  });
  Future<void> open(
    WidgetTester tester,
    _Validation qr, {
    int? expiresAt,
    required ValueChanged<String?> completed,
    Future<CitizenQrScanResult?> Function(BuildContext)? scan,
  }) async {
    await tester.pumpWidget(
      TestLanguageApp(
        theme: AppTheme.lightTheme,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final request = _request(expiresAt: expiresAt);
                completed(
                  await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => QrSignSessionPage(
                        request: request,
                        requestData: request.canonicalText,
                        qr: core.sdk,
                        responseValidator: qr.validateSignResponse,
                        scanResponse: scan ?? (_) async => response,
                      ),
                    ),
                  ),
                );
              },
              child: const Text('打开原冷签页'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开原冷签页'));
    await tester.pumpAndSettle();
  }

  testWidgets('扫码页面沿用 SDK 签发的 600 秒期限', (tester) async {
    final validator = _Validation();
    final before = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await open(
      tester,
      validator,
      expiresAt: before + maxQrRequestLifetimeSeconds,
      completed: (_) {},
    );
    final after = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final request = tester
        .widget<QrSignSessionPage>(find.byType(QrSignSessionPage))
        .request;
    // 路由动画可能跨秒，截止时间仍由 SDK 签发。 / Routing may span seconds; the SDK still issues the deadline.
    expect(request.expiresAt, inInclusiveRange(before + 600, after + 600));
    final label = tester.widget<Text>(find.textContaining('签名请求有效期剩余：')).data!;
    final remaining = int.parse(
      RegExp(r'：(\d+)s$').firstMatch(label)!.group(1)!,
    );
    expect(remaining, lessThanOrEqualTo(600));
    expect(
      remaining,
      inInclusiveRange(request.expiresAt! - after, request.expiresAt! - before),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('签名请求二维码顶部只留返回，错签名留页重扫', (tester) async {
    final qr = _Validation();
    var completed = false;
    await open(tester, qr, completed: (_) => completed = true);
    expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.byIcon(Icons.timer_outlined), findsOneWidget);
    expect(find.text('用离线设备扫此码，再扫描签名响应。'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    await tester.tap(find.text('扫描响应'));
    await tester.pumpAndSettle();
    expect(find.text('签名响应解析失败'), findsOneWidget);
    expect(find.text('合成签名无效'), findsOneWidget);
    expect(tester.widget<AlertDialog>(find.byType(AlertDialog)).title, isNull);
    expect(completed, isFalse);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.byType(QrSignSessionPage), findsOneWidget);
    qr.reject = false;
    await tester.tap(find.text('扫描响应'));
    await tester.pumpAndSettle();
    expect(qr.responses, [response.canonicalText, response.canonicalText]);
    expect(completed, isTrue);
    expect(find.byType(QrSignSessionPage), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('预检成功后按原流程返回原文，不在页面提前消费或提交交易', (tester) async {
    final qr = _Validation()..reject = false;
    String? result;
    await open(tester, qr, completed: (value) => result = value);
    await tester.tap(find.text('扫描响应'));
    await tester.pumpAndSettle();
    expect(result, response.canonicalText);
    expect(qr.responses, [response.canonicalText]);
  });

  testWidgets('原取消返回null，不调用预检', (tester) async {
    final qr = _Validation();
    Object? result = Object();
    await open(tester, qr, completed: (value) => result = value);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(qr.responses, isEmpty);
  });

  testWidgets('扫码路由取消后留在原请求页', (tester) async {
    final qr = _Validation();
    var completed = false;
    await open(
      tester,
      qr,
      completed: (_) => completed = true,
      scan: (_) async => null,
    );
    await tester.tap(find.text('扫描响应'));
    await tester.pumpAndSettle();
    expect(completed, isFalse);
    expect(qr.responses, isEmpty);
    expect(find.byType(QrSignSessionPage), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('过期显示原提示和禁用按钮，不发起预检', (tester) async {
    final qr = _Validation();
    await open(tester, qr, expiresAt: 1, completed: (_) {});
    expect(find.byIcon(Icons.timer_off), findsOneWidget);
    expect(find.text('签名请求已过期，请返回重新提交'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '扫描响应'),
    );
    expect(button.onPressed, isNull);
    expect(qr.responses, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
}
