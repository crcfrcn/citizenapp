// 验证真实SDK资源共享、未声明调用拒绝及原生库加载。 / Verify the real SDK resource sharing, undeclared call rejection and native library loading.

import 'package:citizen_system/sdk.dart';
import 'package:citizen_testing/sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/chat/native.dart';

void main() {
  group('transport', _registerTransport);
  group('native', _registerNative);
}

// 验证多个真实SDK共享物理通道及未声明业务调用立即失败。 / Verify that multiple real SDKs share physical channels and undeclared business calls will fail immediately.

// 公共夹具只交付明确业务函数；协议能力来自本轮真实Core。 / Public fixtures only deliver clear business functions; protocol capabilities come from this round of real Core.
void _registerTransport() {
  final core = TestCitizenSdkHarness();
  test('同例多个真实会话不替换仍在使用的物理通道', () async {
    final extra = await openTestSdk();
    expect(identical(extra.fixture, core.fixture), isTrue);
    await extra.sdk.close();
    final wire = await core.sdk.encodeAccountId(testCitizenAccountId);
    expect((await core.sdk.parseQr(wire)).accountId, testCitizenAccountId);
  });
  test('公开创建准备、提交与关闭使用真实Core并保留备份生命周期', () async {
    final opened = await openTestSdk(
      modules:
          CitizenSdkModules.wallet |
          CitizenSdkModules.signing |
          CitizenSdkModules.qr,
      vaultMode: 1,
    );
    final prepared = await opened.sdk
        .prepareWalletCreation(wordCount: CitizenWalletWordCount.values.first)
        .result;
    final phrase = await prepared.recoveryPhrase();
    expect(phrase.bytes.isNotEmpty, isTrue);
    final profile = await prepared.commit().result;
    expect(profile.accounts, isNotEmpty);
    await phrase.release();
    await prepared.release();
    expect((await opened.sdk.getWalletState().result).hotProfile, isNotNull);
  });
  test('未声明的链事实和交易调用立即失败', () {
    expect(
      () => const TestChainReads().getFinalizedHead(),
      throwsUnimplementedError,
    );
    expect(
      () => const TestWalletReads().getWalletState(),
      throwsUnimplementedError,
    );
    expect(
      () => const TestTransactionCalls().executePreparedTransaction('missing'),
      throwsUnimplementedError,
    );
  });
  test('App公开通道原样交付Core未启用模块错误', () async {
    await expectLater(
      core.sdk.getWalletState().result,
      throwsA(
        isA<CitizenSdkException>().having(
          (e) => e.code,
          'code',
          CitizenSdkErrorCode.unsupported,
        ),
      ),
    );
    expect(core.fixture.calls.where((m) => m == 'operation'), ['operation']);
    final text = await core.sdk.encodeAccountId(testCitizenAccountId);
    expect((await core.sdk.parseQr(text)).accountId, testCitizenAccountId);
  });
}

// 验证加载本轮原生库及成功检查结果复用。 / Verify the loading of this round of native libraries and the reuse of successful inspection results.

void _registerNative() {
  test('原生检查真实加载本轮库，重复检查复用成功结果', () {
    requireMlsTestLibrary();
    requireMlsTestLibrary();
  });
}
