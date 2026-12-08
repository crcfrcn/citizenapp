// 验证转账界面文案和机构账户费用规则。
import 'package:citizen_onchain/service.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_multisig/data.dart' show MultisigTransferBalanceGuard;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('交易失败文案只使用真实步骤和一次原因', () {
    for (final (step, code, message) in [
      (
        OnchainPaymentStep.preparation,
        CitizenSdkErrorCode.decode,
        '交易准备失败：链上数据解析异常',
      ),
      (
        OnchainPaymentStep.execution,
        CitizenSdkErrorCode.network,
        '交易执行失败：区块链暂不可用',
      ),
      (
        OnchainPaymentStep.externalSignature,
        CitizenSdkErrorCode.cancelled,
        '交易签名失败：操作已取消',
      ),
      (
        OnchainPaymentStep.preparation,
        CitizenSdkErrorCode.internal,
        '交易准备失败：请稍后重试',
      ),
    ]) {
      expect(onchainPaymentFailureText(step, code), message);
    }
  });
  suiteInstitution();
}

void suiteInstitution() {
  test('机构费用账户承担操作费和执行支出，不承担主账户本金', () {
    final fees = CitizenFeeSnapshot(
      bestBlock: CitizenBlockRef(
        hash: '0x${'11' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.best,
      ),
      feeRateParts: 1000000,
      minimumFeeFen: BigInt.from(30),
      existentialDepositFen: BigInt.from(132),
      FLAT_FEE: BigInt.from(110),
      feeFen: BigInt.from(51),
      minimumSelfPayFen: BigInt.from(162),
    );
    expect(
      MultisigTransferBalanceGuard.institutionFeeAccountRequiredFen(
        fees,
        fees.feeFen,
      ),
      BigInt.from(213),
    );
    expect(
      MultisigTransferBalanceGuard.institutionFeeAccountRequiredFen(
        fees,
        BigInt.from(50000) + fees.feeFen,
      ),
      BigInt.from(50213),
    );
    expect(
      MultisigTransferBalanceGuard.institutionFeeAccountRequiredFen(
        fees,
        fees.feeFen + fees.FLAT_FEE,
      ),
      BigInt.from(323),
    );
  });
}
