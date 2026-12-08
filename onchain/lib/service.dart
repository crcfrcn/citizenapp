// 转账界面使用的状态文案和账户选择结果。

import 'package:citizen_system/sdk.dart';

/// 页面只按已进入的真实交易步骤解释 SDK 错误，不把准备失败写成已发送失败。 / The page only explains the SDK error according to the real transaction steps that have been entered, and does not write the preparation failure as sent failure.
enum OnchainPaymentStep { preparation, execution, externalSignature }

String onchainPaymentFailureText(
  OnchainPaymentStep step,
  CitizenSdkErrorCode code,
) {
  final action = switch (step) {
    OnchainPaymentStep.preparation => '交易准备',
    OnchainPaymentStep.execution => '交易执行',
    OnchainPaymentStep.externalSignature => '交易签名',
  };
  final reason = switch (code) {
    CitizenSdkErrorCode.decode => '链上数据解析异常',
    CitizenSdkErrorCode.network ||
    CitizenSdkErrorCode.unavailable ||
    CitizenSdkErrorCode.notReady ||
    CitizenSdkErrorCode.timeout => '区块链暂不可用',
    CitizenSdkErrorCode.invalidArgument => '交易参数无效或可用余额不足',
    CitizenSdkErrorCode.conflict => '请重新核对本次转账后确认',
    CitizenSdkErrorCode.authenticationCancelled ||
    CitizenSdkErrorCode.cancelled => '操作已取消',
    CitizenSdkErrorCode.authenticationRequired ||
    CitizenSdkErrorCode.permissionDenied => '需要完成授权',
    _ => '请稍后重试',
  };
  return '$action失败：$reason';
}

/// 选择结果只属于当前表单；目录修订用于拒绝选择期间目录变化，不更改SDK默认账户。 / The selection result only belongs to the current form; the directory revision is used to reject the directory change during the selection period and does not change the SDK default account.
class PaymentAccountSelection {
  const PaymentAccountSelection({
    required this.accountId,
    required this.revision,
  });
  final String accountId;
  final BigInt revision;
}
