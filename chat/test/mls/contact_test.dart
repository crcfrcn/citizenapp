// 以真实MLS验证同CID通讯录同步、丢失回执恢复和精确设备移除。 / Synchronization with CID contacts with real MLS verification, lost receipt recovery and precise device removal.

import 'dart:convert';
import 'dart:io';

import 'package:chat/mls/contact.dart';
import 'package:chat/mls/native.dart';
import 'package:chat/mls/protocol.dart';
import 'package:chat/mls/store.dart';
import 'package:citizen_testing/chat/native.dart';
import 'package:flutter_test/flutter_test.dart';

// 以真实MLS验证同CID通讯录同步、丢失回执恢复和精确设备移除。 / Synchronization with CID contacts with real MLS verification, lost receipt recovery and precise device removal.

void main() {
  requireMlsTestLibrary();

  test('同CID真实MLS Welcome、快照、丢回执重启和精确叶子移除', () async {
    final temporary = await Directory.systemTemp.createTemp('contact_mls_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final relay = TestContactRelay();
    final devices = <ChatDevice>[];
    final stores = <MlsStateStore>[];
    final cryptos = <MlsCrypto>[];
    for (var index = 0; index < 3; index++) {
      final directory = await Directory('${root.path}/$index').create();
      final store = MlsStateStore(directory, ownerUserId: 'CID-A');
      final identity = await store.prepareIdentity();
      stores.add(store);
      devices.add(identity);
      cryptos.add(MlsCrypto(identity: identity, stateStore: store));
    }
    final received = [<String>[], <String>[], <String>[]];
    Future<List<List<int>>> sync(int index, {bool current = true}) =>
        MlsContactSync(
          identity: devices[index],
          crypto: cryptos[index],
          exchange: (request) async {
            // 通讯录HTTP闭集来自现行服务协议；不把原生收据/密文载荷当HTTP字段。 / The address book HTTP closed set comes from the current service agreement; the native receipt/ciphertext load is not used as an HTTP field.
            const requestFields = {
              'publish': {'action', 'key_package'},
              'state': {'action'},
              'reserve': {'action', 'group_rev', 'op_kind', 'target_devices'},
              'commit': {'action', 'op_id', 'member_devices', 'messages'},
              'ack': {'action', 'op_id', 'message_type'},
            };
            const responseFields = {
              'publish': {'is_ok'},
              'state': {
                'is_ok',
                'group_id',
                'group_rev',
                'creator_device',
                'member_devices',
                'eligible_device_ids',
                'key_packages',
                'messages',
                'pending',
                'busy',
              },
              'reserve': {
                'is_ok',
                'op_id',
                'op_kind',
                'target_devices',
                'group_rev',
              },
              'commit': {'is_ok', 'group_rev'},
              'ack': {'is_ok'},
            };
            final action = request['action'];
            expect(request.keys.toSet(), requestFields[action]);
            final result = await relay.call(devices[index].deviceId, request);
            expect(result.keys.toSet(), responseFields[action]);
            return result;
          },
          requireCurrent: () async {
            if (!current) throw StateError('owner changed');
          },
        ).synchronize(
          snapshots: () async => [utf8.encode('snapshot-$index')],
          apply: (payload) async {
            received[index].add(utf8.decode(payload));
          },
        );
    await sync(0);
    await expectLater(sync(1), throwsStateError);
    await expectLater(sync(2), throwsStateError);
    relay.loseCommitReply = true;
    await expectLater(sync(0), throwsStateError);
    final identityBefore = await stores[0].readIdentity();
    cryptos[0] = MlsCrypto(identity: identityBefore, stateStore: stores[0]);
    await sync(0);
    relay.rejectNextAckFor = devices[1].deviceId;
    await expectLater(sync(1), throwsStateError);
    cryptos[1] = MlsCrypto(
      identity: await stores[1].readIdentity(),
      stateStore: stores[1],
    );
    await sync(1);
    await sync(2);
    expect(received[1], contains('snapshot-0'));
    expect(
      received[1].where((payload) => payload == 'snapshot-0'),
      hasLength(1),
    );
    expect(received[2], contains('snapshot-0'));
    expect(
      relay.members,
      containsAll(devices.map((device) => device.deviceId)),
    );
    relay.eligible.remove(devices[1].deviceId);
    relay.packages.remove(devices[1].deviceId);
    await sync(0);
    await sync(2);
    expect(
      (await cryptos[0].groupState(relay.group)).memberIdentities,
      unorderedEquals(
        [devices[0], devices[2]].map((device) => 'CID-A:${device.deviceId}'),
      ),
    );
    expect(
      (await cryptos[2].groupState(relay.group)).memberIdentities,
      unorderedEquals(
        [devices[0], devices[2]].map((device) => 'CID-A:${device.deviceId}'),
      ),
    );
    expect(
      (await stores[0].readIdentity()).publicKey,
      identityBefore.publicKey,
    );
    final calls = relay.receipts.length;
    await expectLater(sync(0, current: false), throwsStateError);
    expect(relay.receipts.length, calls);
  });

  test('拒绝旧HTTP成功字段后沿原身份和原KeyPackage恢复', () async {
    final temporary = await Directory.systemTemp.createTemp('contact_wire_');
    final root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    final device = await createTestMlsDevice(root, 'owner');
    final relay = TestContactRelay();
    var legacyResponse = true;
    Future<List<List<int>>> sync() => MlsContactSync(
      identity: device.identity,
      crypto: device.crypto,
      exchange: (request) async {
        final result = await relay.call(device.identity.deviceId, request);
        return legacyResponse && request['action'] == 'publish'
            ? {'ok': true}
            : result;
      },
      requireCurrent: () async {},
    ).synchronize(snapshots: () async => [], apply: (_) async {});
    await expectLater(sync(), throwsStateError);
    final keyPackage = relay.packages[device.identity.deviceId];
    legacyResponse = false;
    await sync();
    expect(relay.revision, 1);
    expect(relay.packages[device.identity.deviceId], keyPackage);
    expect(
      (await device.store.readIdentity()).deviceId,
      device.identity.deviceId,
    );
  });
}
