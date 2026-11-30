// 数据库目录定位及Isar Core加载，保持各业务实例独立。 / Database directory positioning and Isar Core loading keep each business instance independent.

import 'dart:ffi';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:isar_community/isar.dart';
import 'package:path_provider/path_provider.dart';

// 定位业务数据库目录并加载Isar Core，保持各业务实例独立。 / Locate the business database directory and load Isar Core to keep each business instance independent.

/// CitizenApp 各业务 Isar 实例共用的底层启动能力。 / The underlying startup capability shared by each business Isar instance of CitizenApp.
///
/// 本类只负责定位数据库目录和 Flutter 测试期加载 Isar Core，不保存任何业务状态， / This class is only responsible for locating the database directory and loading Isar Core during the Flutter test period, and does not save any business status.
/// 也不提供跨业务数据库的统一操作队列。每个业务数据库必须拥有独立的打开、读写和 / It also does not provide a unified operation queue across business databases. Each business database must have independent opening, reading and writing and
/// 关闭生命周期，禁止借本类重新形成全 App 活性依赖。 / Turn off lifecycle, and it is forbidden to use this class to re-form the active dependence of the whole App.
class IsarCoreBootstrap {
  IsarCoreBootstrap._();

  /// 仅测试使用：让同一测试文件内的多个业务数据库落入同一个隔离临时目录。 / Test use only: let multiple business databases in the same test file fall into the same isolated temporary directory.
  static String? debugTestDirectoryOverride;

  static Future<void>? _testCoreInitialization;

  static bool get isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Flutter 测试没有移动端插件自动加载 Isar Core，所有业务库共用一次初始化。 / Flutter test does not automatically load Isar Core without mobile plug-ins, and all business libraries share one initialization.
  static Future<void> ensureTestCoreInitialized() async {
    if (!isFlutterTest) return;
    final inflight = _testCoreInitialization;
    if (inflight != null) return inflight;

    final task = _initializeTestCore();
    _testCoreInitialization = task;
    try {
      await task;
    } catch (_) {
      if (identical(_testCoreInitialization, task)) {
        _testCoreInitialization = null;
      }
      rethrow;
    }
  }

  static Future<String> resolveDirectory() async {
    if (kIsWeb) return '.';
    if (isFlutterTest) {
      return debugTestDirectoryOverride ?? Directory.systemTemp.path;
    }
    return (await getApplicationSupportDirectory()).path;
  }

  static Future<void> _initializeTestCore() async {
    final localPath = _resolveLocalIsarCorePath();
    if (localPath == null) {
      throw StateError(
        'Flutter测试缺少本轮锁定的Isar Core动态库，请通过产品入口准备。',
      );
    }
    await Isar.initializeIsarCore(
      libraries: <Abi, String>{Abi.current(): localPath},
    );
  }

  /// 仅消费本轮产品入口按Pub锁解析的显式库，不扫描用户缓存或猜测版本。 / Only consume the explicit library parsed by the Pub lock at the entrance of this round of products, and do not scan the user's cache or guess the version.
  static String? _resolveLocalIsarCorePath() {
    final path = Platform.environment['ISAR_CORE_LIB_PATH'];
    final work = Platform.environment['CITIZENAPP_TEST_WORK_DIR'];
    if (path == null || work == null || !File(path).isAbsolute || !Directory(work).isAbsolute) return null;
    final file = File(path);
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file ||
        file.resolveSymbolicLinksSync() != path || Directory(work).resolveSymbolicLinksSync() != work ||
        !path.startsWith('$work${Platform.pathSeparator}')) {
      return null;
    }
    return path;
  }
}
