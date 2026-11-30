// 定位所属包夹具并读取本轮平台输入，拒绝路径越界和缺失。 / Locate the package fixtures and read the platform input of this round, rejecting the path boundary and missing.

import 'dart:convert';
import 'dart:io';

/// 按真实Pub配置定位所属包的测试夹具；不依赖从仓库根还是包目录启动。 / Locate the test fixtures of the package according to the real Pub configuration; it does not depend on starting from the repository root or the package directory.
File fixtureFile(String package, String path, {Directory? from}) {
  if (path.isEmpty ||
      path.startsWith('/') ||
      path
          .split('/')
          .any((part) => part.isEmpty || part == '..' || part == '.')) {
    throw ArgumentError.value(path, 'path', '须为包内测试相对路径');
  }
  var directory = (from ?? Directory.current).absolute;
  while (!File('${directory.path}/.dart_tool/package_config.json')
      .existsSync()) {
    final parent = directory.parent;
    if (parent.path == directory.path) throw StateError('测试需要产品Pub包配置');
    directory = parent;
  }
  final config = File('${directory.path}/.dart_tool/package_config.json');
  final rows =
      (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
  final matches = rows
      .cast<Map>()
      .where((row) => row['name'] == package)
      .toList();
  if (matches.length != 1) throw StateError('夹具所属包缺失或重复：$package');
  final root = config.uri.resolve(matches.single['rootUri'] as String);
  final file = File.fromUri(
    Uri.directory(root.toFilePath()).resolve('test/$path'),
  );
  if (!file.existsSync()) throw StateError('所属包夹具缺失：$package/$path');
  return file;
}

// 从明确工程根读取真实平台文件，拒绝越界和缺失输入。 / Read the real platform file from the clear project root, and reject cross-boundary and missing input.


// 从明确工程根读取真实平台文件，拒绝越界和缺失输入。 / Read the real platform file from the clear project root, and reject cross-boundary and missing input.

/// 测试直接回读本轮普通工程中的真实平台文件，不解析构建脚本或模块。 / The test directly reads back the real platform files in this round of general engineering without parsing the construction scripts or modules.
String platformInput(String destination) {
  final parts = destination.split('/');
  if (!['ios', 'android'].contains(parts.first) ||
      parts.any((part) => part.isEmpty || part == '..' || part == '.')) {
    throw ArgumentError.value(destination, 'destination', '平台输入路径无效');
  }
  // 使用Runner的实际资源位置及Android的标准限定目录。 / Use the actual resource location of Runner and the standard qualified directory of Android.
  final path = destination
      .replaceFirst(RegExp(r'^ios/source/Info\.plist$'), 'ios/Runner/Info.plist')
      .replaceFirst('/res/values-en_', '/res/values-en/')
      .replaceFirst('/res/values-night_', '/res/values-night/');
  final file = File(path);
  if (!file.existsSync()) throw StateError('本轮平台输入缺失：$path');
  return file.readAsStringSync();
}
