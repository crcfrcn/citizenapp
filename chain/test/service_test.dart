// 验证同步调度、会员价格缓存、并发、过期及生命周期。 / Verify synchronization scheduling, membership-price caching, concurrency, expiration, and lifecycle behavior.

import 'dart:async';
import 'package:citizen_chain/service.dart';
import 'package:citizen_system/sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import './fixtures.dart' as f;

void main() {
  group('同步调度', _syncTests);
}

// 验证共享同步、账户代次、后台暂停及失败保留和重试。 / Verify shared synchronization, account generation, background suspension and failed retention and retry.

void _syncTests() {
  late StreamController<CitizenSdkEvent> events;
  late f.Reader reader;
  late f.Store store;
  late ChainDataService service;
  late String owner;
  late String genesis;
  late int headReads;
  late CitizenBlockRef head;
  setUp(() {
    events = StreamController.broadcast(sync: true);
    reader = f.Reader();
    store = f.Store();
    owner = f.account(1);
    genesis = f.hash(0);
    headReads = 0;
    head = f.block(103);
    service = ChainDataService(
      reader: reader,
      store: store,
      getAccount: () async => owner,
      getGenesisHash: () async => genesis,
      getFinalizedHead: () async {
        headReads++;
        return head;
      },
      events: events.stream,
    );
  });
  tearDown(() async {
    await service.close();
    await events.close();
  });
  test('同一最终块合并读取，只有业务数据改变才写库或通知', () async {
    var notifications = 0;
    service.addListener(() => notifications++);
    await service.start();
    final release = service.watchCitizen(f.cidA);
    addTearDown(release);
    final headsBeforeRefresh = headReads;
    await Future.wait([service.refresh(), service.refresh()]);
    expect(headReads - headsBeforeRefresh, 1);
    expect(reader.calls.length, 1);
    expect(store.writes.length, 1);
    final before = notifications;
    head = f.block(104);
    events.add(CitizenSdkFinalizedBlockChanged(sequence: 1, finalized: head));
    await f.flush();
    expect(service.snapshot!.block.number, BigInt.from(104));
    expect(store.writes.length, 1);
    expect(notifications, before);
  });
  test('读取中连续最终块只追随最新块，跳过中间块', () async {
    await service.start();
    final pending = Completer<ChainDataSnapshot>();
    reader.behavior = (a, b, c, d) => b.number == BigInt.from(104)
        ? pending.future
        : Future.value(f.snapshot(b, a, citizens: c));
    head = f.block(104);
    events.add(CitizenSdkFinalizedBlockChanged(sequence: 1, finalized: head));
    await f.flush();
    events.add(
      CitizenSdkFinalizedBlockChanged(sequence: 2, finalized: f.block(105)),
    );
    head = f.block(106);
    events.add(CitizenSdkFinalizedBlockChanged(sequence: 3, finalized: head));
    pending.complete(f.snapshot(f.block(104), owner));
    await f.flush();
    expect(reader.calls.map((e) => e.$2), [103, 104, 106]);
    expect(service.snapshot!.block.number, BigInt.from(106));
  });
  test('换账户立即撤下旧状态，迟到读取不能写回', () async {
    await service.start();
    final pending = Completer<ChainDataSnapshot>();
    reader.behavior = (a, b, c, d) => a == f.account(1)
        ? pending.future
        : Future.value(f.snapshot(b, a, citizens: c));
    head = f.block(104);
    events.add(CitizenSdkFinalizedBlockChanged(sequence: 1, finalized: head));
    await f.flush();
    owner = f.account(2);
    events.add(const CitizenSdkWalletChanged(sequence: 2));
    expect(service.snapshot, isNull);
    await f.flush();
    expect(service.snapshot!.accountId, owner); // 新账户不等待旧账户的请求。 / The new account does not wait for the request of the old account.
    pending.complete(f.snapshot(head, f.account(1)));
    await f.flush();
    expect(service.snapshot!.accountId, owner);
    expect(store.writes.map((e) => e.accountId), [f.account(1), f.account(2)]);
  });
  test('读取失败保留成功状态并标记陈旧，重试恢复', () async {
    await service.start();
    reader.behavior = (_, _, _, _) =>
        Future.error(StateError('proof unavailable'));
    head = f.block(104);
    await expectLater(service.refresh(), throwsStateError);
    expect(service.snapshot!.block.number, BigInt.from(103));
    expect(service.isStale, isTrue);
    reader.behavior = null;
    await service.refresh();
    expect(service.isStale, isFalse);
    expect(service.snapshot!.block.number, BigInt.from(104));
  });
  test('后台暂停业务读取，恢复直接追到最新最终块', () async {
    await service.start();
    service.setForeground(false);
    head = f.block(110);
    events.add(CitizenSdkFinalizedBlockChanged(sequence: 1, finalized: head));
    await f.flush();
    expect(reader.calls.length, 1);
    service.setForeground(true);
    await f.flush();
    expect(reader.calls.map((e) => e.$2), [103, 110]);
  });
  test('恢复缓存仍需轻节点核验，不能把缓存当作新最终块', () async {
    store.cached = f.snapshot(f.block(86), owner);
    reader.behavior = (_, _, _, _) => Future.error(StateError('offline'));
    await expectLater(service.start(), throwsStateError);
    expect(service.snapshot!.block.number, BigInt.from(86));
    expect(service.isStale, isTrue);
  });
  test('按需关注可移除，下一块不再读取已离开的目标', () async {
    await service.start();
    final release = service.watchCitizen(f.cidB);
    await service.refresh();
    expect(service.snapshot!.citizens.containsKey(f.cidB), isTrue);
    release();
    head = f.block(104);
    await service.refresh();
    expect(service.snapshot!.citizens.containsKey(f.cidB), isFalse);
  });
  test('同账户切换链不复用旧链缓存，也不把旧链高度当成新链高度', () async {
    await service.start();
    await service.refresh();
    genesis = f.hash(1);
    head = f.block(86);
    await service.refresh();
    expect(service.snapshot!.genesisHash, genesis);
    expect(service.snapshot!.block.number, BigInt.from(86));
    await service.refresh();
    expect(service.snapshot!.genesisHash, genesis);
    await service.close();
    await expectLater(service.refresh(), throwsStateError);
  });

  test('关闭不等待未返回的SDK请求，迟到结果不写库或通知', () async {
    await service.start();
    final pending = Completer<ChainDataSnapshot>();
    reader.behavior = (_, _, _, _) => pending.future;
    head = f.block(104);
    final refresh = service.refresh();
    final rejected = expectLater(refresh, throwsStateError);
    await f.flush();
    await service.close().timeout(const Duration(seconds: 1));
    await rejected;
    pending.complete(f.snapshot(head, owner));
    await f.flush();
    expect(store.writes.length, 1);
  });
}
