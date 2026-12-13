// 读取应用版本、查询商店更新，管理更新状态和徽标。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_system/log.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

// 定义设备及商店版本模型，解析并按数值比较版本。 / Define the device and store version model, analyze and compare the version numerically.

class AppVersionInfo {
  const AppVersionInfo({
    required this.packageName,
    required this.versionName,
    required this.versionCode,
  });
  final String packageName;
  final String versionName;
  final int versionCode;
  String get label => 'v$versionName';
}

/// 商店已向当前设备提供更新；Android商店不返回软件版本名称。 / The store has provided updates to the current device; the Android store does not return the software version name.
class AppUpdateInfo {
  const AppUpdateInfo({this.version});
  final String? version;
}

// Apple商店允许简短版本表示；仅比较时按缺省零分量处理，不改写展示值。 / The Apple Store allows short version representation; only the comparison is treated as the default zero component, and the display value is not rewritten.
List<BigInt> versionParts(String value) {
  if (!RegExp(r'^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){0,2}$').hasMatch(value)) {
    throw const FormatException('商店或安装包版本无效');
  }
  final result = value.split('.').map(BigInt.parse).toList();
  while (result.length < 3) {
    result.add(BigInt.zero);
  }
  return result;
}

bool newerVersion(String candidate, String current) {
  final left = versionParts(candidate), right = versionParts(current);
  for (var i = 0; i < 3; i++) {
    final comparison = left[i].compareTo(right[i]);
    if (comparison != 0) return comparison > 0;
  }
  return false;
}

// 通过原生通道读取设备版本、检查更新并打开对应商店。 / Read the device version through the native channel, check for updates and open the corresponding store.

/// 原生更新通道只读取设备/商店状态和打开商店，不下载或安装应用包。 / The native update channel only reads the device/store status and opens the store, and does not download or install the application package.
class AppUpdateInstaller {
  static const MethodChannel _channel = MethodChannel('citizenapp/update');

  Future<AppVersionInfo> getPackageInfo() async {
    final value = await _channel.invokeMapMethod<String, Object?>(
      'getPackageInfo',
    );
    if (value == null ||
        value['packageName'] is! String ||
        value['versionName'] is! String ||
        value['versionCode'] is! int ||
        (value['versionCode'] as int) <= 0) {
      throw const FormatException('无法读取当前应用版本');
    }
    final name = value['versionName'] as String;
    versionParts(name);
    return AppVersionInfo(
      packageName: value['packageName'] as String,
      versionName: name,
      versionCode: value['versionCode'] as int,
    );
  }

  Future<Map<String, Object?>> checkStoreUpdate() async {
    return await _channel.invokeMapMethod<String, Object?>(
          'checkStoreUpdate',
        ) ??
        (throw const FormatException('无法读取Google Play更新状态'));
  }

  Future<Map<String, Object?>> getStoreInfo() async {
    return await _channel.invokeMapMethod<String, Object?>('getStoreInfo') ??
        (throw const FormatException('无法读取App Store登记'));
  }

  Future<bool> openStore() async =>
      await _channel.invokeMethod<bool>('openStore') ?? false;
}

// 依据当前设备商店的真实上架状态判断可用更新。 / Determine whether the update is available according to the actual shelf status of the current device store.

class AppUpdateService {
  AppUpdateService({
    AppUpdateInstaller? installer,
    http.Client? client,
    bool? isAndroid,
  }) : _installer = installer ?? AppUpdateInstaller(),
       _client = client ?? http.Client(),
       _isAndroid = isAndroid ?? Platform.isAndroid;
  final AppUpdateInstaller _installer;
  final http.Client _client;
  final bool _isAndroid;

  Future<AppVersionInfo> readCurrentVersion() => _installer.getPackageInfo();

  /// 是否可更新以当前设备商店为准，GitHub发布或商店草稿不代表已上架。 / Whether it can be updated is subject to the current device store. GitHub release or store draft does not mean that it has been on the shelves.
  Future<AppUpdateInfo?> checkUpdate(AppVersionInfo current) async {
    if (_isAndroid) {
      final value = await _installer.checkStoreUpdate().timeout(
        const Duration(seconds: 15),
      );
      if (value['available'] is! bool) {
        throw const FormatException('Google Play状态无效');
      }
      if (value['available'] == false) return null;
      final code = value['versionCode'];
      if (code is! int || code <= 0) {
        throw const FormatException('Google Play构建号无效');
      }
      return code > current.versionCode ? const AppUpdateInfo() : null;
    }
    final store = await _installer.getStoreInfo().timeout(
      const Duration(seconds: 15),
    );
    final id = store['appId'], country = store['country'];
    if (id is! String ||
        !RegExp(r'^[0-9]+$').hasMatch(id) ||
        country is! String ||
        !RegExp(r'^[A-Z]{2}$').hasMatch(country)) {
      throw const FormatException('App Store商品或地区不可用');
    }
    final uri = Uri.https('itunes.apple.com', '/lookup', {
      'id': id,
      'country': country,
    });
    final request = http.Request('GET', uri)..followRedirects = false;
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw const HttpException('读取App Store版本失败');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        throw const FormatException('商店响应过大');
      }
      bytes.addAll(chunk);
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic> || value['results'] is! List) {
      throw const FormatException('App Store响应无效');
    }
    final rows = value['results'] as List;
    if (rows.isEmpty) {
      return null; // 当前商店尚未上架或不可安装，不显示更新。 / The current store is not on the shelves or cannot be installed, and no updates are displayed.
    }
    if (rows.length != 1 || rows.first is! Map<String, dynamic>) {
      throw const FormatException('商店商品不唯一');
    }
    final app = rows.first as Map<String, dynamic>;
    if (app['trackId'].toString() != id ||
        app['bundleId'] != current.packageName ||
        app['version'] is! String) {
      throw const FormatException('App Store商品与当前应用不符');
    }
    final version = app['version'] as String;
    return newerVersion(version, current.versionName)
        ? AppUpdateInfo(version: version)
        : null;
  }

  Future<bool> openStore() => _installer.openStore();
}

// 导出应用商店更新相关接口和模型。 / Export the relevant interfaces and models to update the application store.

// 维护设备版本和商店更新状态，保留查询失败及重试。 / Maintain the device version and store update status, and keep the query failure and retry.

enum AppUpdateStatus { idle, checking, available, opening, error }

class AppUpdateState {
  const AppUpdateState({
    required this.status,
    this.currentVersion,
    this.update,
    this.errorMessage,
  });
  const AppUpdateState.idle()
    : status = AppUpdateStatus.idle,
      currentVersion = null,
      update = null,
      errorMessage = null;
  final AppUpdateStatus status;
  final AppVersionInfo? currentVersion;
  final AppUpdateInfo? update;
  final String? errorMessage;
  bool get hasUpdate => update != null;
  String get versionLabel => currentVersion?.label ?? 'v...';
}

class AppUpdateController extends ChangeNotifier {
  AppUpdateController._({AppUpdateService? service})
    : _service = service ?? AppUpdateService();
  @visibleForTesting
  factory AppUpdateController.forTesting({required AppUpdateService service}) =>
      AppUpdateController._(service: service);
  static final AppUpdateController instance = AppUpdateController._();
  final AppUpdateService _service;
  AppUpdateState _state = const AppUpdateState.idle();
  AppUpdateState get state => _state;

  Future<void> readInstalledVersion() async {
    if (_state.currentVersion != null || _state.status != AppUpdateStatus.idle) {
      return;
    }
    try {
      final installed = await _service.readCurrentVersion();
      if (_state.currentVersion == null && _state.status == AppUpdateStatus.idle) {
        _setState(
          AppUpdateState(status: AppUpdateStatus.idle, currentVersion: installed),
        );
      }
    } on Object catch (error) {
      AppLog.d('[AppUpdate] 读取本机版本失败: $error');
    }
  }

  Future<void> check({bool force = false}) async {
    if (_state.status == AppUpdateStatus.opening ||
        (!force && _state.status == AppUpdateStatus.checking)) {
      return;
    }
    var current = _state.currentVersion;
    var knownUpdate = _state.update;
    _setState(
      AppUpdateState(
        status: AppUpdateStatus.checking,
        currentVersion: current,
        update: knownUpdate,
      ),
    );
    try {
      final installed = await _service.readCurrentVersion();
      if (installed.versionName != current?.versionName ||
          installed.versionCode != current?.versionCode) {
        knownUpdate = null;
      }
      current = installed;
      // 先显示设备版本，商店断网或尚未上架不会改变它。 / Display the device version first. If the store is disconnected or not on the shelves, it will not change it.
      _setState(
        AppUpdateState(
          status: AppUpdateStatus.checking,
          currentVersion: current,
          update: knownUpdate,
        ),
      );
      final update = await _service.checkUpdate(current);
      _setState(
        AppUpdateState(
          status: update == null
              ? AppUpdateStatus.idle
              : AppUpdateStatus.available,
          currentVersion: current,
          update: update,
        ),
      );
    } catch (error) {
      AppLog.d('[AppUpdate] 商店检查失败: $error');
      _setState(
        AppUpdateState(
          status: AppUpdateStatus.error,
          currentVersion: current,
          update: knownUpdate,
          errorMessage: '检查商店更新失败：$error',
        ),
      );
    }
  }

  Future<bool> openStore() async {
    if (!_state.hasUpdate || _state.status == AppUpdateStatus.opening) {
      return false;
    }
    final update = _state.update;
    _setState(
      AppUpdateState(
        status: AppUpdateStatus.opening,
        currentVersion: _state.currentVersion,
        update: update,
      ),
    );
    try {
      final opened = await _service.openStore();
      _setState(
        AppUpdateState(
          status: opened ? AppUpdateStatus.available : AppUpdateStatus.error,
          currentVersion: _state.currentVersion,
          update: update,
          errorMessage: opened ? null : '无法打开应用商店',
        ),
      );
      return opened;
    } catch (error) {
      _setState(
        AppUpdateState(
          status: AppUpdateStatus.error,
          currentVersion: _state.currentVersion,
          update: update,
          errorMessage: '无法打开应用商店：$error',
        ),
      );
      return false;
    }
  }

  void _setState(AppUpdateState state) {
    _state = state;
    notifyListeners();
  }
}

// 根据当前可安装更新状态显示提醒红点。 / Display a red dot of the reminder according to the current installation update status.

/// 更新提醒红点，只表达“当前仍有可安装更新”。 / The red dot of the update reminder only means "there are still updates that can be installed".
///
/// 红点不承担已读状态；是否显示完全由更新检查结果驱动。 / The red dot does not assume the read status; whether the display is completely driven by the update check results.
class UpdateDotBadge extends StatelessWidget {
  const UpdateDotBadge({
    super.key,
    required this.show,
    required this.child,
    this.dotKey,
  });

  final bool show;
  final Widget child;
  final Key? dotKey;

  @override
  Widget build(BuildContext context) {
    if (!show) {
      return child;
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          top: -2,
          right: -2,
          child: Container(
            key: dotKey,
            width: AppLayout.scaled(context, 8),
            height: AppLayout.scaled(context, 8),
            decoration: BoxDecoration(
              color: AppTheme.danger,
              shape: BoxShape.circle,
              border: Border.all(color: AppTheme.surfaceCard, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}
