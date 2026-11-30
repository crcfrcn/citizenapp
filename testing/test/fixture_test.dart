// 验证通用夹具定位、平台路径边界及真实数据库的用例隔离。 / Verify the general fixtures positioning, platform path boundary and use case isolation of the real database.

import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/fixture.dart';
import 'package:citizen_storage/chat.dart';
import 'package:citizen_testing/database.dart';

void main() {
  group('fixture', _registerFixture);
  group('platform', _registerPlatform);
  group('database', _registerDatabase);
}

// 验证不同Pub URI和启动目录定位同一所属夹具。 / Verify that different Pub URI and boot directory locate the same fixtures.

void _registerFixture() {
  test('包配置相对/绝对URI及不同启动目录定位同一所属夹具', () {
    final work = Directory.systemTemp.createTempSync('citizen-fixture-');
    addTearDown(() => work.deleteSync(recursive: true));
    Directory('${work.path}/.dart_tool').createSync();
    final member = Directory('${work.path}/owner with space')..createSync();
    Directory('${member.path}/test').createSync();
    final expected = File('${member.path}/test/vector.json')
      ..writeAsStringSync('{}');
    final config = File('${work.path}/.dart_tool/package_config.json');
    for (final root in ['../owner%20with%20space', member.uri.toString()]) {
      config.writeAsStringSync(
        jsonEncode({
          'packages': [
            {'name': 'owner', 'rootUri': root},
          ],
        }),
      );
      for (final from in [work, member]) {
        expect(
          fixtureFile('owner', 'vector.json', from: from).path,
          expected.path,
        );
      }
      expect(
        () => fixtureFile('missing', 'vector.json', from: work),
        throwsStateError,
      );
      expect(
        () => fixtureFile('owner', 'missing.json', from: work),
        throwsStateError,
      );
    }
    for (final path in [
      '',
      '../vector.json',
      '/vector.json',
      'a/../vector.json',
    ]) {
      expect(() => fixtureFile('owner', path, from: work), throwsArgumentError);
    }
    config.writeAsStringSync(
      jsonEncode({
        'packages': [
          {'name': 'owner'},
          {'name': 'owner'},
        ],
      }),
    );
    expect(
      () => fixtureFile('owner', 'vector.json', from: work),
      throwsStateError,
    );
  });
}

// 验证平台路径边界及缺失原件不返回伪造空文本。 / Verify that the path boundary of the platform and the missing original do not return the forged empty text.

void _registerPlatform() {
  test('平台夹具拒绝跨目录和非平台路径', () {
    for (final path in [
      'ios/../outside',
      'android/./file',
      'lib/main.dart',
      'ios//file',
    ]) {
      expect(() => platformInput(path), throwsArgumentError, reason: path);
    }
  });
  test('缺失平台原件不能伪造为空文本', () {
    expect(() => platformInput('ios/no-such-platform-input'), throwsStateError);
  });
}

// 验证真实Isar测试夹具的持久数据在各用例间隔离。 / Verify that the persistent data of the real Isar test fixtures is isolated between each use case.

void _registerDatabase() {
  useIsolatedChatIsar();
  test('隔离夹具使用真实库保存本测试的数据', () async {
    final database = await ChatIsar.instance.db();
    final route = ChatRouteCacheEntity()
      ..ownerUserId = 'fixture-owner'
      ..peerUserId = 'fixture-peer'
      ..routeDisplayName = 'fixture'
      ..deviceId = 'fixture-device'
      ..safetyNumber = 'fixture'
      ..createdAtMillis = 1
      ..updatedAtMillis = 1;
    await database.writeTxn(() => database.chatRouteCacheEntitys.put(route));
    expect(await database.chatRouteCacheEntitys.count(), 1);
  });
  test('下个测试实际读取不到前个测试的持久数据', () async {
    final database = await ChatIsar.instance.db();
    expect(await database.chatRouteCacheEntitys.count(), 0);
  });
}
