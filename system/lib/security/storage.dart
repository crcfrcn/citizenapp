// 受保护存储及记录编解码。 / Protected storage and record coding and decoding.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

// 访问App受保护私有记录，校验路径并协调原生原子提交和擦除。 / Access protected private app records, validate paths, and coordinate native atomic commits and erasure.

/// 仅处理App自有私有路径；平台校验失败不得继续开库或记录写入。 / Only handle the App's own private path; if the platform verification fails, do not continue to open the library or write records.
abstract final class SystemProtectedStorage {
  static const chatChannel = MethodChannel('citizenapp/chat/storage');
  static Future<Directory> prepareChatDataDirectory() async {
    final path = await chatChannel.invokeMethod<String>('prepareDataStorage');
    if (path == null ||
        !path.startsWith(Platform.pathSeparator) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError('聊天系统保护目录不可用');
    }
    return Directory(await Directory(path).resolveSymbolicLinks());
  }

  static Future<void> verifyChatDirectory(Directory directory) async {
    final root = await prepareChatDataDirectory();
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
