// 验证真实 SDK 的二维码编码、业务域及请求响应绑定。

import 'dart:typed_data';

import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart' show maxQrRequestLifetimeSeconds;
import './sdk.dart';
import 'package:flutter_test/flutter_test.dart';

// 通过真实SDK验证业务二维码域、模板和请求响应绑定。 / Verify the business QR code domain, template and request response binding through the real SDK.

// 原App协议实现已删除；这里通过SDK公开入口检验同一Core真实协议，不恢复App解析器。 / The original App protocol implementation has been deleted; here, the same Core real protocol is checked through the SDK public entrance, and the App parser is not restored.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final encoding = TestCitizenSdkHarness();

  const accountId =
      '0x1111111111111111111111111111111111111111111111111111111111111111';

  test('通用SDK编码签名请求，冷导入用途仍只允许账户码', () async {
    final request = await encoding.sdk.encodeDocument(
      CitizenQrContent.signRequest(
        requestId: 'business-request-000001',
        signerAccountId: accountId,
        reviewPayload: Uint8List.fromList([1]),
        action: CitizenQrActions.squareAccountAction,
        expiresAt: BigInt.from(
          DateTime.now().millisecondsSinceEpoch ~/ 1000 +
              maxQrRequestLifetimeSeconds,
        ),
      ),
    );
    expect(
      (await encoding.sdk.parseForPurpose(
        request.canonicalText,
        CitizenQrScanPurpose.signingRequest,
      )).document.action,
      CitizenQrActions.squareAccountAction,
    );
    await expectLater(
      encoding.sdk.parseForPurpose(
        request.canonicalText,
        CitizenQrScanPurpose.coldAccountImport,
      ),
      throwsA(isA<CitizenSdkException>()),
    );
  });

  test('公民身份与广场签名域由真实Core隔离，不生成App镜像算法', () async {
    final payload = Uint8List.fromList([1, 2, 3]);
    final identity = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: kOpSignCitizenIdentity,
        scalePayload: payload,
      ),
    );
    final square = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: kOpSignSquareAction,
        scalePayload: payload,
      ),
    );
    expect(identity, hasLength(32));
    expect(square, hasLength(32));
    expect(identity, isNot(square));
  });

  test('注册局占号由明确名单中的账户签署原始载荷', () async {
    const cid = 'CN220-CTZN2-100000001-2026';
    final payload = Uint8List.fromList([
      ...List<int>.filled(32, 0x44),
      cid.length << 2,
      ...cid.codeUnits,
      ...List<int>.filled(32, 0xaa),
      ...List<int>.filled(32, 0x72),
      ...List<int>.filled(32, 0x73),
      0,
      1,
      ...List<int>.filled(7, 0),
    ]);
    final result = await encoding.sdk.prepareAccountAuthorization(
      action: CitizenQrActions.citizenOccupy,
      payload: payload,
      accountId: '0x${'aa' * 32}',
    );
    expect(result.reason, CitizenQrAuthorizationReason.valid);
    expect(result.materializedPayload, payload);
    expect(result.walletAccounts, ['0x${'aa' * 32}', '0x${'72' * 32}', '0x${'73' * 32}']);
    final invalid = await encoding.sdk.prepareAccountAuthorization(
      action: CitizenQrActions.citizenOccupy,
      payload: payload.sublist(1),
      accountId: accountId,
    );
    expect(invalid.reason, CitizenQrAuthorizationReason.invalidTemplate);
    expect(invalid.materializedPayload, isNull);
  });

  test('业务请求和响应保持同一request id、期限及签名账户', () async {
    final request = await encoding.sdk.encodeDocument(
      CitizenQrContent.signRequest(
        requestId: 'business-request-000002',
        signerAccountId: accountId,
        reviewPayload: Uint8List.fromList([1, 2]),
        action: CitizenQrActions.squareAccountAction,
        expiresAt: BigInt.from(
          DateTime.now().millisecondsSinceEpoch ~/ 1000 +
              maxQrRequestLifetimeSeconds,
        ),
      ),
    );
    final response = await encoding.sdk.encodeDocument(
      CitizenQrContent.signResponse(
        requestId: request.requestId!,
        expiresAt: BigInt.from(request.expiresAt!),
        signerAccountId: accountId,
        signature: Uint8List(64)..fillRange(0, 64, 0x22),
      ),
    );
    expect(response.requestId, request.requestId);
    expect(response.expiresAt, request.expiresAt);
    expect(response.signerAccountId, accountId);
  });
}
