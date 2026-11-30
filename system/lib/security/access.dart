// 认证文案、异常及原生安全保护。 / Authentication copywriting, abnormal and native security protection.

import 'dart:ui' show Locale, PlatformDispatcher;
import 'package:flutter/foundation.dart' show visibleForTesting;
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

// 按系统语言提供统一中英文生物识别弹窗文案。 / Provide unified Chinese and English biometric pop-up window copywriting according to the system language.

// AuthMessages 基类由 local_auth_android 一并导出,无需再单独引 platform_interface。 / The AuthMessages base class is exported by local_auth_android together, and there is no need to lead platform_interface separately.

/// 生物识别系统对话框的文案单源。 / Copywriting single source of the biometric system dialog box.
///
/// **口径(全端统一)**:默认中文;只有手机系统语言是英文时才显示英文,其余语言 / **Caliber (all-end unified)**: Default Chinese; English is only displayed when the mobile phone system language is English, and the rest of the languages
/// (日、法、德…)一律回落中文。与 iOS `zh-Hans.lproj`/`en.lproj`、Android / (Japanese, French, German...) All fall back to Chinese. With iOS `zh-Hans.lproj`/`en.lproj`, Android
/// `values/`(中文默认)+ `values-en/` 的回落规则完全一致。 / The drop rule of `values/` (Chinese default) + `values-en/` is exactly the same.
///
/// **为什么需要它**:`localizedReason` 只是对话框中间那句解释,而标题、提示、 / **Why do you need it**: `localizedReason` is just the explanation in the middle of the dialog box, and the title, prompt,
/// 取消按钮等**框架文字由 local_auth 插件提供,默认是英文硬编码串** —— 不传 / Cancel button and other **frame text is provided by the local_auth plug-in, and the default is English hard-coded string** - not transmitted
/// [messages] 就会出现"中文解释 + 英文标题/按钮"的混排。 / [Messages] There will be a mixed arrangement of "Chinese explanation + English title/button".
///
/// 语言判定用 [PlatformDispatcher.instance.locale](设备当前语言),不依赖 / Language judgment [PlatformDispatcher.instance.locale] (the current language of the device), does not depend on
/// `BuildContext`：部分非 Widget 业务层也要复用平台认证文案。 / `BuildContext`: Some non-Widget business layers also need to reuse platform authentication copywriting.
class BiometricAuthText {
  const BiometricAuthText._();

  /// 语言判定的唯一规则:**只有英文为真**,其余语言(日、法、德…)一律按中文处理。 / The only rule of language judgment: **Only English is true**, and the rest of the languages (Japanese, French, German...) are all processed in Chinese.
  /// 抽成纯函数,便于逐语言钉死回落行为。 / Extracted into pure functions, it is convenient to nail back the behavior language by language.
  static bool isEnglishLocale(Locale locale) => locale.languageCode == 'en';

  /// 设备语言来源。生产恒为 [PlatformDispatcher.instance] 的当前语言; / Device language source. The current language that is always [PlatformDispatcher.instance] is produced;
  /// 测试注入用(与仓库 `debugXxx` 惯例一致),`tearDown` 里置 null 复位。 / For test injection (in line with the repository `debugXxx` convention), `tearDown` is reset to null.
  ///
  /// 之所以需要这个接缝:生产直读 `PlatformDispatcher.instance` 时, / The reason why this seam is needed: when the production directly reads `PlatformDispatcher.instance`,
  /// `TestPlatformDispatcher.localeTestValue` 覆写的是测试包装器而非真单例, / `TestPlatformDispatcher.localeTestValue` is a test wrapper, not a true single instance,
  /// 覆盖不到本类 —— 不留接缝这段逻辑就完全不可测。 / It can't cover this category - the logic of leaving no seams is completely unfathomable.
  @visibleForTesting
  static Locale Function()? debugLocale;

  static Locale get _locale =>
      debugLocale?.call() ?? PlatformDispatcher.instance.locale;

  /// 仅英文手机为真;其余语言一律按中文处理(默认语言)。 / Only English mobile phones are true; the rest of the languages are treated in Chinese (default language).
  static bool get isEnglish => isEnglishLocale(_locale);

  /// 按当前语言二选一。调用方用它给 `localizedReason` 取值。 / Choose one according to the current language. The caller uses it to give the value of `localizedReason`.
  static String pick({required String zh, required String en}) =>
      isEnglish ? en : zh;

  /// 传给 `LocalAuthentication.authenticate(authMessages: ...)`。 / Pass to `LocalAuthentication.authenticate(authMessages: ...) `.
  ///
  /// local_auth 3.x 的 Android 文案字段已收敛为标题、提示和取消按钮；iOS / The Android copy field of local_auth 3.x has been converged into titles, prompts and cancel buttons; iOS
  /// 继续显式提供设备密码回退标题，保持 CitizenApp 既有 `biometricOnly: false` / Continue to explicitly provide the device password return title, and keep CitizenApp existing `biometricOnly: false`
  /// 行为，不把依赖升级误改成冷钱包的纯生物识别策略。 / Behavior, do not mistakenly change the pure biometric strategy of relying on upgrades to cold wallets.
  static List<AuthMessages> messages() => <AuthMessages>[
        AndroidAuthMessages(
          signInTitle: pick(zh: '身份验证', en: 'Authentication required'),
          signInHint: pick(zh: '验证您的身份', en: 'Verify your identity'),
          cancelButton: pick(zh: '取消', en: 'Cancel'),
        ),
        IOSAuthMessages(
          cancelButton: pick(zh: '取消', en: 'Cancel'),
          localizedFallbackTitle: pick(zh: '使用设备密码', en: 'Use passcode'),
        ),
      ];
}

// 桥接原生后台生命周期以协助完成已触发的数据擦除。 / Bridge the native background lifecycle to help complete the triggered data erasure.

/// 防共匪擦除期间的原生生命周期桥。 / The original lifecycle bridge during the erasure of anti-communist bandits.
///
/// Android 会把任务移到后台但保留 Flutter 引擎；iOS 只申请系统允许的有限后台 / Android will move the task to the background but keep the Flutter engine; iOS only applies for the limited background allowed by the system.
/// 执行时间。平台桥只是提高本进程完成概率，真正的不可逆保证仍由持久门闩提供。 / Execution time. The platform bridge only improves the probability of completion of this process, and the real irreversible guarantee is still provided by the long-lasting lat.
final class EmergencyWipePlatform {
  EmergencyWipePlatform._();

  static const MethodChannel _wipeChannel = MethodChannel('citizenapp/security');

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

  static const MethodChannel _screenChannel = MethodChannel('citizenapp/security');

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
