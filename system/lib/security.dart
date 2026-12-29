// 管理系统认证提示、截图防护、紧急擦除通道和受保护记录。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_system/sdk.dart';
import 'package:flutter/material.dart'
    show BuildContext, Locale, MaterialLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:language/language.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';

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

// 访问App受保护私有记录，校验路径并协调原生原子提交和擦除。 / Access protected private app records, validate paths, and coordinate native atomic commits and erasure.

/// 仅处理App自有私有路径；平台校验失败不得继续开库或记录写入。 / Only handle the App's own private path; if the platform verification fails, do not continue to open the library or write records.
abstract final class SystemProtectedStorage {
  static const chatChannel = MethodChannel('citizenapp/chat/storage');
  static Future<Directory> prepareChatDataDirectory() => _chatDirectory('tree');

  static Future<Directory> chatDataDirectory() => _chatDirectory('root');

  static Future<void> verifyChatDatabase() async {
    await _chatDirectory('database');
  }

  static Future<Directory> _chatDirectory(String scope, {String? leaseName}) async {
    final path = await chatChannel.invokeMethod<String>(
      'prepareDataStorage',
      {'scope': scope, 'lease': ?leaseName},
    );
    if (path == null ||
        !path.startsWith(Platform.pathSeparator) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError('聊天系统保护目录不可用');
    }
    return Directory(await Directory(path).resolveSymbolicLinks());
  }

  static Future<void> verifyChatDirectory(
    Directory directory, {
    bool verifyTree = true,
    String? leaseName,
  }) async {
    final root = await (verifyTree
        ? prepareChatDataDirectory()
        : _chatDirectory('root', leaseName: leaseName));
    if ((directory.path != root.path &&
            !directory.path.startsWith(root.path + Platform.pathSeparator)) ||
        await directory.resolveSymbolicLinks() != directory.path) {
      throw StateError('拒绝聊天保护域以外或链接目录');
    }
  }

  static const channel = MethodChannel('citizenapp/system_protected_data');
  static Future<String> recordsDirectory() async {
    final path = await channel.invokeMethod<String>('prepareRecords');
    if (path == null || path.isEmpty || !path.startsWith('/')) {
      throw StateError('系统保护记录目录不可用');
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('系统保护记录路径不可用');
    }
    // 拒绝链接目录后统一使用Dart规范路径，避免系统路径别名被误判。 / After refusing to link the directory, use the Dart standard path uniformly to avoid the system path alias being misjudged.
    return Directory(path).resolveSymbolicLinks();
  }

  static Future<void> protectUserDatabase(String directory) => channel
      .invokeMethod<void>('protectUserDatabase', {'directory': directory});

  /// 只删旧App非钱包材料；平台实现不得生成、读取或解封旧秘密。 / Only delete old App non-wallet materials; platform implementation is not allowed to generate, read or unblock old secrets.
  static Future<void> eraseObsoleteDataMaterial() =>
      channel.invokeMethod<void>('eraseObsoleteDataMaterial');
}

/// 系统保护原子记录；同isolate排队，生产提交在原生文件锁内比较完整快照。 / A system-protected atomic record; queue operations in the same isolate, and compare the complete snapshot under a native file lock when committing in production.
/// Dart不持有原生提交所需的锁；跨isolate竞争只由原生完整快照CAS裁决。 / Dart does not hold the lock required for native submission; cross-isolate competition is only ruled by native complete snapshot CAS.
final class SystemProtectedRecordStore {
  SystemProtectedRecordStore(this.name, {Future<String> Function()? directory})
    : _directory = directory;
  static final identity = SystemProtectedRecordStore('identity.json');
  static final lock = SystemProtectedRecordStore('lock.json');
  static final registration = SystemProtectedRecordStore('registration.json');
  final String name;
  final Future<String> Function()? _directory;
  static final Map<String, Future<void>> _tails = {};
  bool _closed = false;
  int _generation = 0;
  void _require(int generation) {
    if (_closed || generation != _generation) throw StateError('保护记录已关闭');
  }

  Future<String> _path() async {
    if (name != 'identity.json' &&
        name != 'lock.json' &&
        name != 'registration.json') {
      throw ArgumentError('记录名称无效');
    }
    if (_directory != null &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('记录目录替身仅限测试');
    }
    final root =
        await (_directory?.call() ?? SystemProtectedStorage.recordsDirectory());
    if (await Directory(root).resolveSymbolicLinks() != root) {
      throw StateError('记录根路径无效');
    }
    return '$root/$name';
  }

  Future<T> _transaction<T>(
    Future<T> Function(Map<String, String>, File, int, String?) action,
  ) async {
    final generation = _generation;
    _require(generation);
    final path = await _path();
    _require(generation);
    final previous = _tails[path] ?? Future<void>.value();
    final done = Completer<void>();
    _tails[path] = done.future;
    try {
      await previous;
      _require(generation);
      final file = File(path);
      final lockFile = File('$path.lock');
      for (final target in [file, lockFile, File('$path.part')]) {
        final type = await FileSystemEntity.type(
          target.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.file) {
          throw StateError('保护记录拒绝非普通文件');
        }
      }
      // 原生提交会锁定同一.lock文件；持外层锁等待平台回执会造成重入死锁。 / Native submission will pinned the same .lock file; holding the outer lock and waiting for the platform's receipt will cause re-entry deadlock.
      // rename保证读取完整记录，读后发生的并发变化由原生expected比较拒绝。 / rename guarantees reads see a complete record; native expected-value comparison rejects concurrent changes made after the read.
      // 未提交临时文件没有读取资格；禁止以残片替换完整记录。 / If you have not submitted temporary documents, you are not qualified to read them; it is forbidden to replace the complete record with fragments.
      final values = <String, String>{};
      String? expected;
      if (await file.exists()) {
        if (await file.length() > 262144) {
          throw const FormatException('记录体积超限');
        }
        expected = await file.readAsString();
        final decoded = jsonDecode(expected);
        if (decoded is! Map<String, dynamic> ||
            decoded.values.any((v) => v is! String)) {
          throw const FormatException('保护记录格式损坏');
        }
        values.addAll(decoded.cast<String, String>());
      }
      final result = await action(values, file, generation, expected);
      _require(generation);
      return result;
    } finally {
      done.complete();
      if (identical(_tails[path], done.future)) _tails.remove(path);
    }
  }

  Future<bool> _commit(
    Map<String, String> values,
    File file,
    int generation,
    String? expected,
  ) async {
    final encoded = utf8.encode(jsonEncode(values));
    if (encoded.length > 262144) throw const FormatException('记录体积超限');
    if (_directory == null) {
      _require(generation);
      final committed = await SystemProtectedStorage.channel.invokeMethod<bool>(
        'compareRecords',
        {'name': name, 'expected': expected, 'next': utf8.decode(encoded)},
      );
      _require(generation);
      if (committed == null) throw StateError('原生记录提交未确认');
      return committed;
    }
    final part = File('${file.path}.part');
    _require(generation);
    await part.writeAsBytes(encoded, flush: true);
    _require(generation);
    await part.rename(file.path);
    _require(generation);
    if (await file.readAsString() != utf8.decode(encoded)) {
      throw StateError('保护记录回读失败');
    }
    return true;
  }

  Future<String?> read(String key) =>
      _transaction((values, _, _, _) async => values[key]);
  Future<Map<String, String>> readAll() => _transaction(
    (values, _, _, _) async => Map<String, String>.unmodifiable(values),
  );
  Future<void> write(String key, String value) =>
      _transaction((values, file, generation, expectedRecord) async {
        values[key] = value;
        if (!await _commit(values, file, generation, expectedRecord)) {
          throw StateError('保护记录并发变化，请重试');
        }
      });
  Future<void> delete(String key) =>
      _transaction((values, file, generation, expectedRecord) async {
        values.remove(key);
        if (!await _commit(values, file, generation, expectedRecord)) {
          throw StateError('保护记录并发变化，请重试');
        }
      });
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  }) => _transaction((values, file, generation, expectedRecord) async {
    if (values[key] != expected) return false;
    if (next == null) {
      values.remove(key);
    } else {
      values[key] = next;
    }
    return _commit(values, file, generation, expectedRecord);
  });

  /// 普通清除保持记录服务可用；终态关闭会拒绝所有正在等待的旧操作。 / Normal clearing and keeping the record service is available; the shutdown of the terminal state will reject all waiting old operations.
  Future<void> deleteAll() =>
      _transaction((values, file, generation, expectedRecord) async {
        values.clear();
        if (!await _commit(values, file, generation, expectedRecord)) {
          throw StateError('保护记录并发变化，请重试');
        }
      });
  void close() {
    _closed = true;
    _generation++;
  }
}
