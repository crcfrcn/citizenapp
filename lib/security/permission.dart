// 首次权限策略、说明及申请入口。 / The first permission policy, instructions and application entrance.

import 'package:citizen_storage/user.dart' as user_store show Setting;
import 'package:flutter/services.dart';
import 'package:citizen_storage/user.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 维护首次启动权限策略及通知权限申请状态。 / Maintain the first start-up permission policy and notify the permission application status.

/// App 首次启动权限策略。 / App starts the permission policy for the first time.
///
///
/// - 网络权限是 Android 普通权限，只能声明，不能也不需要运行时弹窗。 / - Network permissions are Android ordinary permissions, which can only be declared, and do not need runtime pop-up windows.
/// - 通知权限需要运行时申请，因此放在首启说明后的用户动作里。 / - Notification permission needs to be applied at runtime, so it is placed in the user action after the first instruction.
/// - 相机与相册权限保持功能触发时申请，避免用户刚安装就被索取敏感权限。 / - Apply when the camera and album permission maintenance function is triggered to avoid sensitive permissions requested by users as soon as they are installed.
class AppPermissionBootstrap {
  AppPermissionBootstrap._();

  static const MethodChannel _channel = MethodChannel('citizenapp/permissions');

  static Future<bool> shouldShowGuide() async {
    return UserIsar.instance.read((isar) async {
      final settings = await isar.collection<user_store.Setting>().get(0);
      return !(settings?.guideSeen ?? false);
    });
  }

  static Future<void> markGuideSeen() async {
    await UserIsar.instance.writeTxn((isar) async {
      final settings =
          await isar.collection<user_store.Setting>().get(0) ??
          user_store.Setting();
      settings
        ..rowId = 0
        ..guideSeen = true;
      await isar.collection<user_store.Setting>().put(settings);
    });
  }

  static Future<bool> requestNotificationPermission() async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        'requestNotificationPermission',
      );
      return granted ?? false;
    } on MissingPluginException {
      // 测试环境或不支持的平台没有原生通道时，不把权限申请失败当成启动失败。 / When the test environment or the platform that is not supported does not have a native channel, the failure of the permission application is not regarded as a startup failure.
      return false;
    } on PlatformException {
      return false;
    }
  }
}

// 展示首次权限说明并由用户动作申请通知权限。 / Display the first permission description and apply for notification permission by the user's action.

/// 首次启动权限说明入口。 / Start the permission description entrance for the first time.
///
/// 该页只解释并申请通知权限；网络权限由系统安装时自动授予， / This page only explains and applies for notification permissions; network permissions are automatically granted when the system is installed.
/// 相机和相册等敏感权限仍在用户进入扫码、选图、保存二维码时由对应功能申请。 / Sensitive permissions such as cameras and albums are still applied by the corresponding functions when users scan codes, select pictures and save QR codes.
class AppPermissionGate extends StatefulWidget {
  const AppPermissionGate({
    super.key,
    required this.child,
    this.guideStateLoader,
    this.guideStateWriter,
    this.notificationPermissionRequester,
    this.operationTimeout = const Duration(seconds: 5),
  });

  final Widget child;

  /// 以下注入点只用于钉死 UserIsar 永久 pending/重试语义；生产固定使用 / The following injection points are only used to nail UserIsar permanent pending/retry semantics; production fixed use
  /// [AppPermissionBootstrap]，不会绕过用户设置真源。 / [AppPermissionBootstrap] will not bypass the user to set the true source.
  @visibleForTesting
  final Future<bool> Function()? guideStateLoader;

  @visibleForTesting
  final Future<void> Function()? guideStateWriter;

  @visibleForTesting
  final Future<bool> Function()? notificationPermissionRequester;

  @visibleForTesting
  final Duration operationTimeout;

  @override
  State<AppPermissionGate> createState() => _AppPermissionGateState();
}

class _AppPermissionGateState extends State<AppPermissionGate> {
  bool _loading = true;
  bool _showGuide = false;
  bool _requesting = false;
  String? _error;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadGuideState();
  }

  Future<void> _loadGuideState() async {
    final generation = ++_loadGeneration;
    try {
      final shouldShow =
          await (widget.guideStateLoader ??
                  AppPermissionBootstrap.shouldShowGuide)()
              .timeout(widget.operationTimeout);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _showGuide = shouldShow;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      // 正式包只输出错误类别和白名单通道码，不开启自由文本日志或打印异常内容。 / The official package only outputs error categories and whitelist channel codes, and does not turn on free text logs or print abnormal content.
      final kind = error is TimeoutException ? 'timeout' : error.runtimeType;
      final code = error is PlatformException
          ? switch (error.code) {
              'system_protection_unavailable' =>
                'system_protection_unavailable',
              'channel-error' => 'channel-error',
              _ => 'other',
            }
          : 'none';
      debugPrint('permission_guide:read_failed type=$kind code=$code');
      setState(() {
        _loading = false;
        _error = '用户设置读取失败，请重试';
      });
    }
  }

  Future<void> _continue({required bool requestNotification}) async {
    if (_requesting) return;
    setState(() => _requesting = true);
    try {
      if (requestNotification) {
        await (widget.notificationPermissionRequester ??
                AppPermissionBootstrap.requestNotificationPermission)()
            .timeout(widget.operationTimeout);
      }
      await (widget.guideStateWriter ?? AppPermissionBootstrap.markGuideSeen)()
          .timeout(widget.operationTimeout);
      if (!mounted) return;
      setState(() {
        _showGuide = false;
        _requesting = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _requesting = false;
        _error = '用户设置保存失败，请重试';
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _requesting = false;
      _error = null;
    });
    _loadGuideState();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return Scaffold(
        backgroundColor: AppTheme.scaffoldBg,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.error_outline,
                size: 40,
                color: AppTheme.textTertiary,
              ),
              const SizedBox(height: 16),
              Text(
                error,
                key: const ValueKey('permission-gate-error'),
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 20),
              FilledButton(
                key: const ValueKey('permission-gate-retry'),
                onPressed: _retry,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: AppTheme.primary,
          ),
        ),
      );
    }

    if (!_showGuide) {
      return widget.child;
    }

    return Scaffold(
      backgroundColor: AppTheme.surfaceCard,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: AppLayout.scaled(context, 56),
                height: AppLayout.scaled(context, 56),
                decoration: BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(16),
                  ),
                ),
                child: Icon(
                  Icons.notifications_active_outlined,
                  color: Colors.white,
                  size: AppLayout.scaled(context, 28),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 28)),
              Text(
                '权限设置',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: AppLayout.scaled(context, 24),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 12)),
              Text(
                '网络权限用于链同步和版本更新，系统会自动授予，不会弹窗。通知权限用于后续交易、投票和更新提醒；相机与相册会在扫码、选图或保存二维码时再申请。',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: AppLayout.scaled(context, 15),
                  height: 1.55,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 24)),
              const _PermissionRow(
                icon: Icons.public_rounded,
                title: '网络',
                body: '安装时自动授予，用于轻节点和更新检查。',
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              const _PermissionRow(
                icon: Icons.notifications_none_rounded,
                title: '通知',
                body: '现在可授权；拒绝后仍可正常进入应用。',
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              const _PermissionRow(
                icon: Icons.photo_camera_outlined,
                title: '相机与相册',
                body: '扫码、选图、保存二维码时按功能申请。',
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _requesting
                      ? null
                      : () => _continue(requestNotification: true),
                  child: _requesting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 18),
                          height: AppLayout.scaled(context, 18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('开启通知并继续'),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 10)),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: _requesting
                      ? null
                      : () => _continue(requestNotification: false),
                  child: const Text('稍后再说'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: AppLayout.scaled(context, 38),
          height: AppLayout.scaled(context, 38),
          decoration: BoxDecoration(
            color: AppTheme.primary.withAlpha(20),
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
          ),
          child: Icon(
            icon,
            color: AppTheme.primary,
            size: AppLayout.scaled(context, 20),
          ),
        ),
        SizedBox(width: AppLayout.scaled(context, 12)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: AppLayout.scaled(context, 15),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 2)),
              Text(
                body,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: AppLayout.scaled(context, 13),
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
