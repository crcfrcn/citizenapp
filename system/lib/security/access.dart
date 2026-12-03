// 认证文案、异常及原生安全保护。 / Authentication copywriting, abnormal and native security protection.

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart'
    show BuildContext, Locale, MaterialLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:language/language.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:flutter/services.dart';

/// 身份/登记编排失败；不吞掉SDK原始失败，也不自动重复钱包授权。 / Identity/registration arrangement failed; do not swallow the original failure of SDK, and do not automatically repeat the wallet authorization.
class AccountSecurityException implements Exception {
  const AccountSecurityException(
    this.message, {
    this.code = 'accountSecurityFailed',
    this.stage,
  });
  final String message;
  final String code;
  final String? stage;
  @override
  String toString() => 'AccountSecurityException: $message';
}

/// App传给认证对话框的文案跟随当前界面语言。系统认证和设备密码回退策略保持原调用配置。
/// App-provided authentication copy uses the current app language.
class BiometricAuthText {
  const BiometricAuthText._();

  static Future<void> setWalletPrompt(CitizenSdk sdk, Locale locale) async {
    final strings = lookupAppStrings(locale);
    final material = await GlobalMaterialLocalizations.delegate.load(locale);
    await sdk.setWalletPrompt(
      title: strings.authenticationTitle,
      addAccounts: strings.authenticateToAddAccounts,
      authorize: strings.authenticateWalletOperation,
      cancel: material.cancelButtonLabel,
    );
  }

  static List<AuthMessages> messages(BuildContext context) {
    final strings = Language.of(context);
    final cancel = MaterialLocalizations.of(context).cancelButtonLabel;
    return <AuthMessages>[
      AndroidAuthMessages(
        signInTitle: strings.authenticationTitle,
        signInHint: strings.authenticationHint,
        cancelButton: cancel,
      ),
      IOSAuthMessages(
        cancelButton: cancel,
        localizedFallbackTitle: strings.devicePasscode,
      ),
    ];
  }
}

// 桥接原生后台生命周期以协助完成已触发的数据擦除。 / Bridge the native background lifecycle to help complete the triggered data erasure.

/// 防共匪擦除期间的原生生命周期桥。 / The original lifecycle bridge during the erasure of anti-communist bandits.
///
/// Android 会把任务移到后台但保留 Flutter 引擎；iOS 只申请系统允许的有限后台 / Android will move the task to the background but keep the Flutter engine; iOS only applies for the limited background allowed by the system.
/// 执行时间。平台桥只是提高本进程完成概率，真正的不可逆保证仍由持久门闩提供。 / Execution time. The platform bridge only improves the probability of completion of this process, and the real irreversible guarantee is still provided by the long-lasting lat.
final class EmergencyWipePlatform {
  EmergencyWipePlatform._();

  static const MethodChannel _wipeChannel = MethodChannel(
    'citizenapp/security',
  );

  static Future<void> beginProtectedExecution() =>
      _bestEffort('beginEmergencyWipe');

  static Future<void> finishProtectedExecution() =>
      _bestEffort('finishEmergencyWipe');

  static Future<void> _bestEffort(String method) async {
    try {
      await _wipeChannel.invokeMethod<void>(method);
    } on MissingPluginException {
      // 测试、桌面端或旧原生壳没有桥时仍必须在当前 isolate 完成擦除。 / When there is no bridge in the test, desktop or old native shell, it must still be erased in the current isolate.
    } on PlatformException {
      // 门闩已经落盘；平台生命周期加固失败不能取消不可逆擦除。 / The latch has been dropped; the failure of platform lifecycle reinforcement cannot be canceled and irreversible erasure.
    }
  }
}

// 按引用计数管理屏幕保护，统一监听截屏和录屏事件。 / Manage screen savers according to the citation count, and uniformly monitor screenshots and screen recording events.

/// 截屏保护工具（进程级全局资源，引用计数管理）。 / Screenshot protection tool (process-level global resources, reference count management).
///
/// - Android: 通过 FLAG_SECURE 阻止截屏和屏幕录制。 / - Android: Block screenshots and screen recording through FLAG_SECURE.
/// - iOS: 进入后台时添加模糊遮罩，检测截屏事件。 / - iOS: Add a blur mask when entering the background to detect screenshot events.
///
/// 敏感页面可能嵌套打开；每个页面各持有一次引用，只有最后一个页面退出时才关闭 / Sensitive pages may be nested to open; each page holds a reference and only closes when the last page exits.
/// 原生保护，避免子页面退出后误把父页面仍需的保护一并关闭。 / Native protection, to avoid the sub-page from accidentally closing the protection that the parent page still needs after exiting.
class ScreenshotGuard {
  const ScreenshotGuard._();

  static const MethodChannel _screenChannel = MethodChannel(
    'citizenapp/security',
  );

  static int _refCount = 0;

  /// 启用截屏保护。每次调用持有一个引用，首次持有时才切换原生开关。 / Enable screenshot protection. Each call holds a reference, and the native switch is switched when it is held for the first time.
  static Future<void> enable() async {
    _refCount++;
    if (_refCount != 1) return;
    try {
      await _screenChannel.invokeMethod('enableScreenshotProtection');
    } on PlatformException {
      // 平台不支持，忽略。 / The platform does not support it. Ignore it.
    } on MissingPluginException {
      // 非移动端测试环境没有原生实现，忽略。 / There is no native implementation of the non-mobile test environment, so ignore it.
    }
  }

  /// 释放一次截屏保护引用；引用归零时才关闭原生开关。 / Release a screenshot to protect the reference; only turn off the native switch when the reference is zeroed.
  static Future<void> disable() async {
    if (_refCount == 0) return;
    _refCount--;
    if (_refCount != 0) return;
    try {
      await _screenChannel.invokeMethod('disableScreenshotProtection');
    } on PlatformException {
      // 平台不支持，忽略。 / The platform does not support it. Ignore it.
    } on MissingPluginException {
      // 非移动端测试环境没有原生实现，忽略。 / There is no native implementation of the non-mobile test environment, so ignore it.
    }
  }

  /// 检测设备是否已 root（Android）或越狱（iOS）。 / Detect whether the device has been rooted (Android) or jailbroken (iOS).
  static Future<bool> isDeviceRooted() async {
    try {
      final result = await _screenChannel.invokeMethod<bool>('isDeviceRooted');
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
