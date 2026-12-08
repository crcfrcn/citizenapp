// 验证持久化、恢复及迟到结果隔离。 / Verify persistence, recovery and late result isolation.

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:citizen_testing/reference_keyring.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' as storage;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:citizen_testing/database.dart';
import 'package:citizen_testing/fixture.dart';
import 'package:citizen_wallet/history/store.dart' show LocalTxStore;
import 'package:citizen_topup/store.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/api.dart';

// 验证原订单签后落库、付款真实性、回执恢复及防重复和删除边界。 / Verify persistence after signing the original order, payment authenticity, receipt recovery, duplicate prevention, and deletion boundaries.

// 真实存储计数端口：签后建单与完整付款请求在同一次保存中提交。 / Real storage counting port: after signing, the order and the complete payment request are submitted in the same save.
class SigningStore extends TopupStore {
  int saves = 0;
  @override
  Future<void> save(TopupRecord record, {TopupRecord? before}) {
    saves++;
    return super.save(record, before: before);
  }
}

// 恢复读取失败不逃逸到根界面；下一次恢复必须能够重新读取。 / If the recovery reading fails, it will not escape to the root interface; the next recovery must be able to read again.
class RestoringStore extends TopupStore {
  int reads = 0;
  @override
  Future<List<TopupRecord>> all() async {
    reads++;
    if (reads == 1) {
      throw StateError('synthetic read failure');
    }
    return [];
  }
}

// 显式测试端口只驱动App调度；EVM真实解析另由付款链夹具回归覆盖。 / The explicit test port only drives App scheduling; EVM real analysis is also covered by payment chain fixtures regression testing.
class PaymentApi extends TopupApi {
  PaymentApi(this.verify, {required super.httpClient});
  final Future<TopupProof> Function(TopupRecord) verify;
  @override
  Future<TopupProof> verifyPayment(
    TopupRecord record, {
    bool Function()? isActive,
    int? now,
  }) => verify(record);
}

class PaymentTimer implements Timer {
  PaymentTimer(this.delay, this.callback);
  final Duration delay;
  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int get tick => isActive ? 0 : 1;
  @override
  void cancel() => isActive = false;
  void fire() {
    if (isActive) {
      isActive = false;
      callback();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late TopupRecord record;
  late TopupStore store;
  setUp(() {
    store = TopupStore();
    final catalog = TopupConfig.local();
    record = TopupRecord.signed(
      TopupDraft.create(
        TopupSelection(
          token: 'USDC',
          package: catalog.packageById('pkg_10'),
          network: TopupNetwork.base,
        ),
        '0x${'04' * 32}',
      ),
      TopupWallet.id,
      '0x${'01' * 64}',
      now: 1000000,
    );
  });
  test('旧签名未返回不占用新订单：新签名成功后独立落库，旧签名失败不生成订单', () async {
    final catalog = TopupConfig.local();
    TopupDraft draft() => TopupDraft.create(
      TopupSelection(
        token: 'USDC',
        package: catalog.packageById('pkg_10'),
        network: TopupNetwork.base,
      ),
      '0x${'04' * 32}',
    );
    final firstSignature = Completer<Uint8List>();
    final old = store.signOrder(
      draft(),
      TopupWallet.id,
      (_) => firstSignature.future,
    );
    final failure = expectLater(old, throwsStateError);
    final created = await store.signOrder(
      draft(),
      TopupWallet.id,
      (_) async => Uint8List.fromList(List.filled(64, 1)),
    );
    expect(created.progress, TopupProgress.pending);
    expect(
      (await store.list(
        created.origin,
        created.payment.accountId,
      )).map((value) => value.payment.orderId),
      [created.payment.orderId],
    );
    firstSignature.completeError(StateError('synthetic signature rejection'));
    await failure;
    expect(
      (await store.list(created.origin, created.payment.accountId)).length,
      1,
    );
  });
  TopupProof proof(TopupRecord value) => TopupProof.fromJson({
    'network': value.payment.network.wire,
    'payment_txid': value.txid,
    'payer_address': value.payer,
    'asset': value.payment.asset,
    'recv_address': value.payment.recvAddress,
    'pay_amount': value.payment.payAmount,
    'binding_hash': value.binding,
    'block_hash': '0x${'03' * 32}',
    'block_number': 10,
    'block_at': 1000000,
    'transfer_index': 0,
    'checked_at': 1000000,
    'finalized': true,
    'succeeded': true,
  });
  Future<TopupRecord> submitted({TopupRecord? before}) async {
    final signed = record.update(
      wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
    );
    await store.save(signed, before: before);
    final sent = signed.update(payer: '0x${'01' * 20}', txid: '0x${'02' * 32}');
    await store.save(sent, before: signed);
    return sent;
  }

  test('广播回执可先保存哈希，验款后同一事务固化真实付款人及已支付', () async {
    await store.save(record);
    final sent = record.update(
      wire: 'synthetic original transaction',
      txid: '0x${'02' * 32}',
    );
    await store.save(sent, before: record);
    expect(TopupRecord.decode(sent.encode()).payer, isNull);
    final verified = proof(sent.update(payer: '0x${'01' * 20}'));
    final paid = await store.markPaid(sent, verified);
    expect(paid.record.payer, verified.payer);
    expect(paid.record.isPaid, true);
    expect(paid.record.progress, TopupProgress.paid);
    expect(paid.record.request()['payer_address'], verified.payer);
  });
  Map<String, dynamic> response(TopupRecord paid, {String? publicKey}) => {
    'is_ok': true,
    'order_id': paid.payment.orderId,
    'order_rev': 1,
    'order_state': 'verifying',
    'payment_txid': paid.txid,
    'gmb_tx_hash': null,
    'coin_fen': paid.payment.coinFen,
    'exception_reason': null,
    'is_reused': false,
    'auto_final': false,
    'chain_state': 'unverified',
    'result_ack': 0,
    'result_publickey': publicKey ?? '0x${'03' * 32}',
    'result': null,
    'result_signature': null,
  };
  Future<TopupReceipt> sealed(TopupRecord paid, {String state = 'paid', int revision = 4}) async {
    // 官方公开开发向量；不连接网络，不使用任何环境签名账户。 / Officially open to develop vectors; do not connect to the network and do not use any environment signature accounts.
    final pair = await ReferenceKeyring().fromUri('//Alice');
    String hex(List<int> bytes) =>
        '0x${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
    final key = hex(pair.publicKey.bytes),
        result = <String, dynamic>{
          'service_origin': paid.origin,
          'order_id': paid.payment.orderId,
          'result_rev': revision,
          'account_id': paid.payment.accountId,
          'payment_txid': paid.txid,
          'gmb_tx_hash': state == 'paid' ? '0x${'09' * 32}' : null,
          'coin_fen': paid.payment.coinFen,
          'order_state': state,
          'chain_state': state == 'paid' ? 'finalized_success' : 'unverified',
          'exception_reason': state == 'paid'
              ? null
              : 'topup_gmb_confirmation_timeout',
          'finished_at': 1001000,
        };
    final body = {
      ...response(paid, publicKey: key),
      'order_rev': revision,
      'order_state': state,
      'auto_final': true,
      'chain_state': result['chain_state'],
      'gmb_tx_hash': result['gmb_tx_hash'],
      'exception_reason': result['exception_reason'],
      'result': result,
      'result_signature': '0x${'00' * 64}',
    };
    final draft = TopupReceipt.fromJson(body);
    body['result_signature'] = hex(
      pair.sign(Uint8List.fromList(utf8.encode(draft.signedText))),
    );
    return TopupReceipt.fromJson(body);
  }

  Future<TopupRecord> accepted(TopupRecord sent, TopupReceipt result) async {
    final saved = await store.markPaid(sent, proof(sent));
    return store.acceptReceipt(
      saved.record,
      TopupReceipt.fromJson(
        response(saved.record, publicKey: result.publicKey),
      ),
    );
  }

  test('真实SDK验真结果后更新原行再ACK，重复通知零重复收入和零额外ACK', () async {
    final sent = await submitted(),
        result = await sealed(await Future.value(sent));
    final paid = await accepted(sent, result);
    var calls = 0;
    final api = TopupApi(
      httpClient: MockClient((r) async {
        calls++;
        expect(r.url.path, '/api/topup/status');
        final body = jsonDecode(r.body) as Map;
        expect(body.keys.toSet(), {
          'order_id',
          'recovery_token',
          'ack_rev',
          'notify',
        });
        expect(body['ack_rev'], 4);
        expect(
          (await LocalTxStore.queryByAccountId(record.payment.accountId))
              .single
              .entryState,
          'completed',
        );
        return http.Response(
          jsonEncode({...result.toJson(), 'result_ack': result.revision}),
          200,
        );
      }),
    );
    final updates = TopupUpdates(api: api, store: store)..start();
    final payload = <String, dynamic>{
      'kind': 'topup_result',
      'result': result.toJson()['result'],
      'result_signature': result.resultSignature,
    };
    try {
      expect(await updates.receive(payload), true);
      await updates.settle();
      var rows = await LocalTxStore.queryByAccountId(record.payment.accountId);
      expect(rows.length, 1);
      expect(rows.single.entryState, 'completed');
      expect(rows.single.amountDelta, paid.payment.coinFen);
      expect(TopupStore.fromEntry(rows.single).receipt!.acknowledged, true);
      expect(calls, 1);
      await updates.receive(payload);
      await updates.settle();
      await updates.resume();
      await updates.settle();
      rows = await LocalTxStore.queryByAccountId(record.payment.accountId);
      expect(rows.length, 1);
      expect(calls, 1);
    } finally {
      await updates.close();
    }
  });
  test('伪签名、换目标、推送自带公钥和旧修订均不落库、不ACK', () async {
    final sent = await submitted(),
        result = await sealed(await Future.value(sent));
    await accepted(sent, result);
    var calls = 0;
    final updates = TopupUpdates(
      api: TopupApi(
        httpClient: MockClient((r) async {
          calls++;
          throw StateError('unexpected');
        }),
      ),
      store: store,
    )..start();
    final raw = result.toJson()['result'] as Map<String, dynamic>;
    try {
      for (final payload in <Map<String, dynamic>>[
        {
          'kind': 'topup_result',
          'result': raw,
          'result_signature': '0x${'00' * 64}',
        },
        {
          'kind': 'topup_result',
          'result': {...raw, 'account_id': '0x${'08' * 32}'},
          'result_signature': result.resultSignature,
        },
        {
          'kind': 'topup_result',
          'result': raw,
          'result_signature': result.resultSignature,
          'result_publickey': result.publicKey,
        },
        {
          'kind': 'topup_result',
          'result': {...raw, 'result_rev': 0},
          'result_signature': result.resultSignature,
        },
      ]) {
        await updates.receive(payload);
        await updates.settle();
      }
      expect(calls, 0);
      expect(
        (await LocalTxStore.queryByAccountId(record.payment.accountId))
            .single
            .entryState,
        'paid',
      );
    } finally {
      await updates.close();
    }
  });
  test('服务端确认超时的签名结果保留已支付事实，不伪造链上失败', () async {
    final sent = await submitted(),
        result = await sealed(await Future.value(sent), state: 'exception');
    final paid = await accepted(sent, result);
    final end = await store.acceptReceipt(paid, result);
    expect(end.progress, TopupProgress.paid);
    expect(end.isPaid, true);
    final row = (await LocalTxStore.queryByAccountId(record.payment.accountId))
        .single;
    expect(row.amountDelta, '0');
    expect(end.receipt!.toJson()['chain_state'], 'unverified');
  });
  test('回前台只恢复已支付原单，同轮并发恢复合并且不发第二次发币请求', () async {
    var calls = 0;
    final gate = Completer<void>();
    TopupRecord? sent;
    final updates = TopupUpdates(
      api: TopupApi(
        httpClient: MockClient((r) async {
          calls++;
          expect(r.url.path, '/api/topup/status');
          await gate.future;
          return http.Response(jsonEncode(response(sent!)), 200);
        }),
      ),
      store: store,
    )..start();
    try {
      await store.save(record);
      await updates.resume();
      expect(calls, 0);
      sent = await submitted(before: record);
      await store.markPaid(sent, proof(sent));
      final first = updates.resume(), second = updates.resume();
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await Future.wait([first, second]);
      await updates.settle();
      expect(calls, 1);
    } finally {
      await updates.close();
    }
  });
  test('删除后的合法通知不能重建原单或发送ACK', () async {
    final sent = await submitted(),
        result = await sealed(await Future.value(sent));
    await accepted(sent, result);
    var calls = 0;
    final updates = TopupUpdates(
      api: TopupApi(
        httpClient: MockClient((r) async {
          calls++;
          throw StateError('unexpected');
        }),
      ),
      store: store,
    )..start();
    try {
      await store.delete(
        (await LocalTxStore.queryByAccountId(record.payment.accountId)).single,
      );
      await updates.receive({
        'kind': 'topup_result',
        'result': result.toJson()['result'],
        'result_signature': result.resultSignature,
      });
      await updates.settle();
      expect(calls, 0);
      expect(
        await LocalTxStore.queryByAccountId(record.payment.accountId),
        isEmpty,
      );
    } finally {
      await updates.close();
    }
  });
  test('到账事件先到时一事务合并，保留原订单主键并只显示一次收入', () async {
    final sent = await submitted(),
        result = await sealed(await Future.value(sent));
    final paid = await accepted(sent, result);
    final original = (await LocalTxStore.queryByAccountId(
      record.payment.accountId,
    )).single;
    final event = storage.Entry()
      ..accountId = record.payment.accountId
      ..entryKind = 'transfer'
      ..entrySource = 'sdk_finalized_event'
      ..entryState = 'finalized'
      ..txHash = result.gmbTxHash
      ..transferAmount = record.payment.coinFen
      ..amountDelta = record.payment.coinFen
      ..createdAt = 1001000
      ..confirmedAt = 1001000
      ..blockHash = '0x${'05' * 32}'
      ..blockNumber = 10
      ..eventIndex = 0
      ..extrinsicIndex = 0;
    await LocalTxStore.upsert(event);
    await store.acceptReceipt(paid, result);
    final rows = await LocalTxStore.queryByAccountId(record.payment.accountId);
    expect(rows.length, 1);
    expect(rows.single.rowId, original.rowId);
    expect(rows.single.confirmedAt, 1001000);
  });
  test('公民签名失败或离页不创建订单；成功后订单与付款请求只保存一次', () async {
    store = SigningStore();
    final config = TopupConfig.local();
    final selection = TopupSelection(
      token: 'USDC',
      package: config.packageById('pkg_10'),
      network: TopupNetwork.base,
    );
    final pair = await ReferenceKeyring().fromUri('//Alice');
    final account = citizenAccountIdFromBytes(pair.publicKey.bytes);
    final draft = TopupDraft.create(selection, account);
    expect(draft.signText.split('\n').length, 14);
    expect(draft.signText, isNot(contains('order_id=')));
    expect(draft.signText, isNot(contains('created_at=')));
    expect(TopupProgress.values.map((v) => v.name), [
      'pending',
      'paid',
      'completed',
    ]);
    var calls = 0;
    await expectLater(
      store.signOrder(draft, TopupWallet.id, (payload) async {
        calls++;
        throw StateError('synthetic cancelled');
      }),
      throwsStateError,
    );
    expect(await LocalTxStore.queryByAccountId(account), isEmpty);
    await expectLater(
      store.signOrder(
        draft,
        TopupWallet.id,
        (payload) async => pair.sign(payload),
        active: () => false,
      ),
      throwsA(isA<TopupDeletedException>()),
    );
    expect(await LocalTxStore.queryByAccountId(account), isEmpty);
    final signed = await store.signOrder(
      draft,
      TopupWallet.id,
      (payload) async => pair.sign(payload),
      now: 1000000,
    );
    expect(calls, 1);
    expect(signed.progress, TopupProgress.pending);
    expect(signed.payment.orderId, 'top_${signed.binding.substring(0, 32)}');
    expect(signed.binding.length, 64);
    expect((store as SigningStore).saves, 1);
    expect(
      jsonDecode(signed.wire!),
      erc20Transaction(signed.payment, signed.binding),
    );
    expect(
      await CitizenSdk.verify(
        accountId: account,
        signature: topupSignatureBytes(signed.accountSignature),
        payload: Uint8List.fromList(utf8.encode(draft.signText)),
      ),
      true,
    );
    expect((await LocalTxStore.queryByAccountId(account)).length, 1);
  });
  test('本地创建即出现在既有entry，原子提交后只发一份同一快照，重复保存不发事件', () async {
    final changes = <TopupChange>[],
        sub = TopupStore.changes.listen(changes.add);
    try {
      await store.save(record);
      final rows = await LocalTxStore.queryByAccountId(
        record.payment.accountId,
      );
      expect(rows.length, 1);
      expect(changes.length, 1);
      expect(changes.single.record!.rowId, rows.single.rowId);
      expect(TopupStore.fromEntry(rows.single).encode(), record.encode());
      expect(rows.single.amountDelta, '0');
      await store.save(record, before: record);
      expect(changes.length, 1);
    } finally {
      await sub.cancel();
    }
  });
  test('订单正文不能覆盖entry原行的来源或状态', () {
    for (final field in ['origin', 'progress']) {
      final row = TopupStore.toEntry(record);
      final body = jsonDecode(row.orderData!) as Map<String, dynamic>;
      body[field] = field == 'origin' ? record.origin : 'paid';
      row.orderData = jsonEncode(body);
      expect(() => TopupStore.fromEntry(row), throwsFormatException);
    }
  });
  test('付款链首次立即且15/30/60秒封顶，30轮未验真零服务端请求', () async {
    final sent = await submitted();
    final fixture = jsonDecode(
      fixtureFile('citizen_topup', 'contract.json').readAsStringSync(),
    ) as Map;
    final policy = fixture['payment_checks'] as Map;
    final intervals = (policy['intervals_seconds'] as List).cast<int>();
    final timers = <PaymentTimer>[];
    var now = 1000000, checks = 0, requests = 0;
    final api = PaymentApi(
      (record) async {
        checks++;
        expect(record.progress, TopupProgress.pending);
        expect(record.checkCount, checks);
        now += 7000; // 每轮模拟真实查询耗时，退避不能少等这7秒。 / Each round of simulation real query takes time, and you can't wait less than 7 seconds for retreat.
        throw const FormatException('synthetic not finalized');
      },
      httpClient: MockClient((r) async {
        requests++;
        throw StateError('unexpected service');
      }),
    );
    final updates = TopupUpdates(
      api: api,
      store: store,
      now: () => now,
      timer: (delay, callback) {
        final timer = PaymentTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    );
    try {
      updates.verifyPayment(sent);
      updates.verifyPayment(sent);
      await updates.settle();
      expect(checks, 1);
      for (final seconds in intervals) {
        final timer = timers.last;
        expect(timer.isActive, true);
        expect(timer.delay, Duration(seconds: seconds));
        now += seconds * 1000;
        timer.fire();
        await updates.settle();
      }
      expect(checks, policy['max_rounds']);
      expect(requests, 0);
      expect(timers.where((t) => t.isActive), isEmpty);
      final failed = (await store.all()).single;
      expect(failed.progress, TopupProgress.pending);
      expect(failed.failureCode, 'payment_failed');
      expect(failed.checkCount, 30);
      expect(failed.requestAt, isNull);
      await updates.resume();
      await updates.settle();
      expect(checks, 30);
      expect(requests, 0);
    } finally {
      await updates.close();
    }
  });
  test('未最终确认后成功即保存已支付并只发一次；前台恢复不重置到期时间', () async {
    final sent = await submitted();
    final timers = <PaymentTimer>[];
    var now = 1000000, checks = 0, requests = 0;
    PaymentApi api() => PaymentApi(
      (record) async {
        checks++;
        if (checks == 1) throw const FormatException('synthetic not finalized');
        return proof(record);
      },
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/topup/status') {
          return http.Response(
            jsonEncode(response((await store.all()).single)),
            200,
          );
        }
        requests++;
        expect(request.url.path, '/api/topup/confirm');
        final current = (await store.all()).single;
        expect(current.progress, TopupProgress.paid);
        expect(current.proof, isNotNull);
        expect((jsonDecode(request.body) as Map).length, 16);
        return http.Response(jsonEncode(response(current)), 200);
      }),
    );
    TopupUpdates updates() => TopupUpdates(
      api: api(),
      store: store,
      now: () => now,
      timer: (delay, callback) {
        final timer = PaymentTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    );
    final first = updates();
    first.verifyPayment(sent);
    await first.settle();
    expect(checks, 1);
    await first.close();
    now += 5000;
    final resumed = updates();
    try {
      await resumed.resume();
      expect(timers.last.delay, const Duration(seconds: 10));
      await resumed.resume();
      expect(timers.last.delay, const Duration(seconds: 10));
      now += 10000;
      timers.last.fire();
      await resumed.settle();
      expect(checks, 2);
      expect(requests, 1);
      final paid = (await store.all()).single;
      expect(paid.progress, TopupProgress.paid);
      // 付款次数在验真后结束，当前计数属于结果读取阶段。 / The number of payments ends after verification, and the current count is in the result reading stage.
      expect(paid.checkCount, 1);
      expect(paid.receipt, isNotNull);
      expect(
        timers.where((t) => t.isActive).single.delay,
        const Duration(seconds: 15),
      );
      await resumed.resume();
      expect(checks, 2);
      expect(requests, 1);
    } finally {
      await resumed.close();
    }
  });
  test('删除待验款订单会取消退避，迟到回执不重建或请求发币', () async {
    final sent = await submitted(), pending = Completer<TopupProof>();
    var requests = 0;
    final api = PaymentApi(
      (_) => pending.future,
      httpClient: MockClient((r) async {
        requests++;
        throw StateError('unexpected service');
      }),
    );
    final updates = TopupUpdates(api: api, store: store);
    try {
      updates.verifyPayment(sent);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final row = (await LocalTxStore.queryByAccountId(
        record.payment.accountId,
      )).single;
      await store.delete(row);
      pending.complete(proof(sent));
      await updates.settle();
      expect(await store.all(), isEmpty);
      expect(requests, 0);
    } finally {
      if (!pending.isCompleted) pending.complete(proof(sent));
      await updates.close();
    }
  });
  test('付款页客户端关闭不取消App已支付请求；重复能力零额外HTTP', () async {
    final sent = await submitted();
    final paid = await store.markPaid(sent, proof(sent));
    final release = Completer<void>();
    var requests = 0;
    final pageApi = TopupApi();
    final api = TopupApi(
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/topup/status') {
          return http.Response(
            jsonEncode(response((await store.all()).single)),
            200,
          );
        }
        requests++;
        expect(request.url.path, '/api/topup/confirm');
        final row = (await LocalTxStore.queryByAccountId(
          record.payment.accountId,
        )).single;
        expect(row.entryState, 'paid');
        expect(TopupStore.fromEntry(row).proof, isNotNull);
        await release.future;
        return http.Response(jsonEncode(response(paid.record)), 200);
      }),
    );
    final updates = TopupUpdates(api: api, store: store)..start();
    try {
      pageApi.close();
      final sending = updates.issue(paid);
      await Future<void>.delayed(Duration.zero);
      expect(requests, 1);
      release.complete();
      await sending;
      await updates.issue(paid);
      expect(requests, 1);
      final current = (await store.all()).single;
      expect(current.progress, TopupProgress.paid);
      expect(current.receipt, isNotNull);
    } finally {
      if (!release.isCompleted) release.complete();
      await updates.close();
    }
  });
  test('已支付快照不能再次生成发币请求能力', () async {
    final sent = await submitted();
    await store.markPaid(sent, proof(sent));
    await expectLater(store.markPaid(sent, proof(sent)), throwsStateError);
  });
  test('完整阶段更新保留同一主键；已支付证据和请求占位一起持久化', () async {
    final sent = await submitted();
    final before = (await LocalTxStore.queryByAccountId(
      record.payment.accountId,
    )).single;
    final saved = await store.markPaid(sent, proof(sent));
    final row = (await LocalTxStore.queryByAccountId(record.payment.accountId))
        .single;
    expect(row.rowId, before.rowId);
    expect(row.entryState, 'paid');
    expect(row.amountDelta, '0');
    expect(row.txHash, isNull);
    expect(TopupStore.fromEntry(row).isPaid, true);
    expect(saved.record.requestAt, isNotNull);
  });
  test('HTTP仅在已支付实际落库后发送一次，重复使用能力零额外HTTP', () async {
    final sent = await submitted(),
        saved = await store.markPaid(await Future.value(sent), proof(sent));
    var requests = 0;
    final api = TopupApi(
      httpClient: MockClient((request) async {
        requests++;
        expect(request.method, 'POST');
        expect(request.url.path, '/api/topup/confirm');
        final rows = await LocalTxStore.queryByAccountId(
          record.payment.accountId,
        );
        expect(TopupStore.fromEntry(rows.single).isPaid, true);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body.keys.toSet(), {
          ...record.payment.toJson().keys,
          'payer_address',
          'payment_txid',
          'recovery_token',
          'notify',
          'account_signature',
        });
        expect(body['notify'], isNull);
        expect(body['recovery_token'], saved.record.recoveryToken);
        expect(body['account_signature'], record.accountSignature);
        expect(body['account_id'], record.payment.accountId);
        return http.Response(jsonEncode(response(saved.record)), 200);
      }),
    );
    try {
      await api.requestIssuance(saved);
      await expectLater(api.requestIssuance(saved), throwsStateError);
      expect(requests, 1);
    } finally {
      api.close();
    }
  });
  test('受理公钥与原恢复凭据随同一原单保存，之后不得被替换', () async {
    final sent = await submitted(),
        saved = await store.markPaid(await Future.value(sent), proof(sent));
    final receipt = TopupReceipt.fromJson(response(saved.record));
    final accepted = saved.record.update(receipt: receipt);
    await store.save(accepted, before: saved.record);
    final row = (await LocalTxStore.queryByAccountId(record.payment.accountId))
        .single;
    final loaded = TopupStore.fromEntry(row);
    expect(loaded.receipt!.publicKey, receipt.publicKey);
    expect(loaded.recoveryToken, saved.record.recoveryToken);
    expect(loaded.isPaid, true);
    expect(row.amountDelta, '0');
    final replaced = TopupReceipt.fromJson(
      response(accepted, publicKey: '0x${'04' * 32}'),
    );
    await expectLater(
      store.save(accepted.update(receipt: replaced), before: accepted),
      throwsStateError,
    );
  });
  test('服务端返回异常仍保留已支付，不新增业务状态', () async {
    final sent = await submitted(),
        saved = await store.markPaid(await Future.value(sent), proof(sent));
    final receipt = TopupReceipt.fromJson({
      ...response(saved.record),
      'order_state': 'exception',
      'auto_final': true,
      'exception_reason': 'topup_gmb_confirmation_timeout',
    });
    await store.save(
      saved.record.update(receipt: receipt),
      before: saved.record,
    );
    final loaded = TopupStore.fromEntry(
      (await LocalTxStore.queryByAccountId(record.payment.accountId)).single,
    );
    expect(loaded.progress, TopupProgress.paid);
    expect(loaded.receipt!.message, '充值处理异常，请核实原订单');
  });
  for (final mode in ['http', 'unknown', 'mismatch']) {
    test('发币请求$mode不重试，已支付真实事实继续保存在本机', () async {
      final sent = await submitted(),
          saved = await store.markPaid(await Future.value(sent), proof(sent));
      var requests = 0;
      final api = TopupApi(
        httpClient: MockClient((r) async {
          requests++;
          if (mode == 'unknown') {
            throw const SocketException('synthetic unavailable');
          }
          return http.Response(
            jsonEncode({
              'is_ok': mode == 'mismatch',
              'order_id': 'other',
              'payment_txid': sent.txid,
            }),
            mode == 'http' ? 503 : 200,
          );
        }),
      );
      try {
        await expectLater(
          api.requestIssuance(saved),
          throwsA(isA<Exception>()),
        );
        await expectLater(api.requestIssuance(saved), throwsStateError);
        expect(requests, 1);
        expect(
          TopupStore.fromEntry(
            (await LocalTxStore.queryByAccountId(record.payment.accountId))
                .single,
          ).isPaid,
          true,
        );
      } finally {
        api.close();
      }
    });
  }
  test('未验款订单不能取得单次发币能力或伪造已支付', () async {
    await store.save(record);
    final sent = record.update(
      progress: TopupProgress.pending,
      payer: '0x${'01' * 20}',
      txid: '0x${'02' * 32}',
    );
    await expectLater(store.markPaid(sent, proof(sent)), throwsStateError);
    expect(
      (await store.list(
        record.origin,
        record.payment.accountId,
      )).single.progress,
      TopupProgress.pending,
    );
    await expectLater(store.save(sent, before: record), throwsFormatException);
  });
  test('明确取消与失败保持本地终态；重充是新订单，原单不能恢复付款', () async {
    for (final code in [
      'payment_cancelled',
      'payment_failed',
      'wallet_unauthorized',
    ]) {
      final catalog = TopupConfig.local();
      final created = TopupRecord.signed(
        TopupDraft.create(
          TopupSelection(
            token: 'USDC',
            package: catalog.packageById('pkg_10'),
            network: TopupNetwork.base,
          ),
          record.payment.accountId,
        ),
        TopupWallet.id,
        '0x${'01' * 64}',
      );
      final fresh = created.update(
        wire: jsonEncode(erc20Transaction(created.payment, created.binding)),
      );
      await store.save(fresh);
      final end = fresh.update(failureCode: code);
      await store.save(end, before: fresh);
      expect(end.terminal, true);
      await expectLater(store.save(fresh, before: end), throwsStateError);
      await expectLater(
        store.save(
          end.update(txid: '0x${'02' * 32}', clearFailure: true),
          before: end,
        ),
        throwsStateError,
      );
      expect(end.isPaid, false);
      expect(() => end.request(), throwsStateError);
    }
    expect(
      (await store.list(record.origin, record.payment.accountId)).length,
      3,
    );
  });
  for (final code in [
    'payment_unverified',
    'client_payment_unverified',
    'wallet_view_closed',
  ]) {
    test('未知结果$code仅可补原单回执，不能清空错误重新付款或直接变已支付', () async {
      final signed = record.update(
        wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
      );
      await store.save(signed);
      final unknown = signed.update(failureCode: code);
      await store.save(unknown, before: signed);
      expect(unknown.terminal, false);
      expect(unknown.isUnverified, true);
      expect(() => unknown.request(), throwsStateError);
      await expectLater(
        store.save(unknown.update(clearFailure: true), before: unknown),
        throwsStateError,
      );
      await expectLater(
        store.save(
          unknown.update(
            txid: '0x${'02' * 32}',
            wire: 'different',
            clearFailure: true,
          ),
          before: unknown,
        ),
        throwsStateError,
      );
      final sent = unknown.update(
        txid: '0x${'02' * 32}',
        payer: '0x${'01' * 20}',
        clearFailure: true,
      );
      await expectLater(
        store.save(
          sent.update(progress: TopupProgress.paid, proof: proof(sent)),
          before: unknown,
        ),
        throwsStateError,
      );
      await store.save(sent, before: unknown);
      expect(sent.progress, TopupProgress.pending);
      expect(sent.isPaid, false);
      final paid = await store.markPaid(sent, proof(sent));
      expect(paid.record.isPaid, true);
      expect(paid.record.payment.orderId, signed.payment.orderId);
      expect(paid.record.signText, signed.signText);
      expect(
        (await store.list(record.origin, record.payment.accountId)).length,
        1,
      );
    });
  }
  for (final code in [
    'payment_cancelled',
    'payment_failed',
    'wallet_unauthorized',
  ]) {
    test('未知结果收到原请求$code后终态，迟到哈希不能复活', () async {
      final signed = record.update(
        wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
      );
      await store.save(signed);
      final unknown = signed.update(failureCode: 'payment_unverified');
      await store.save(unknown, before: signed);
      final ended = unknown.update(failureCode: code);
      await store.save(ended, before: unknown);
      expect(ended.terminal, true);
      await expectLater(
        store.save(
          ended.update(txid: '0x${'02' * 32}', clearFailure: true),
          before: ended,
        ),
        throwsStateError,
      );
      expect(
        (await store.list(
          record.origin,
          record.payment.accountId,
        )).single.failureCode,
        code,
      );
    });
  }
  test('付款人、原交易、原签名字节与付款证据不可覆盖', () async {
    final sent = await submitted();
    await expectLater(
      store.save(sent.update(payer: '0x${'08' * 20}'), before: sent),
      throwsStateError,
    );
    await expectLater(
      store.save(sent.update(txid: '0x${'09' * 32}'), before: sent),
      throwsStateError,
    );
    final saved = await store.markPaid(sent, proof(sent));
    await expectLater(
      store.save(
        saved.record.update(progress: TopupProgress.pending),
        before: saved.record,
      ),
      throwsFormatException,
    );
  });
  test('删除后晚到验款/保存均不能复活订单，也不能取得请求能力', () async {
    final sent = await submitted(),
        row = (await LocalTxStore.queryByAccountId(record.payment.accountId))
            .single;
    await store.delete(row);
    await expectLater(
      store.markPaid(sent, proof(sent)),
      throwsA(isA<TopupDeletedException>()),
    );
    await expectLater(
      store.save(sent, before: sent),
      throwsA(isA<TopupDeletedException>()),
    );
    expect(
      await LocalTxStore.queryByAccountId(record.payment.accountId),
      isEmpty,
    );
  });
  test('损坏明细仍按精确本地身份删除，删除事件直接移除原行', () async {
    await store.save(record);
    final row = (await LocalTxStore.queryByAccountId(
      record.payment.accountId,
    )).single..orderData = '{';
    final changes = <TopupChange>[],
        sub = TopupStore.changes.listen(changes.add);
    try {
      await store.delete(row);
      expect(changes.single.apply([row], limit: 20), isEmpty);
    } finally {
      await sub.cancel();
    }
  });
  test('到账关联只接受同一公民币交易、账户、金额和SDK最终事件', () {
    final row = TopupStore.toEntry(record)..txHash = '0x${'09' * 32}';
    final event = TopupStore.toEntry(record)
      ..entryKind = 'transfer'
      ..entrySource = 'sdk_finalized_event'
      ..entryState = 'finalized'
      ..txHash = row.txHash
      ..amountDelta = record.payment.coinFen
      ..confirmedAt = 2000000;
    expect(TopupStore.matchesPayment(row, event), true);
    TopupStore.attachPayment(row, event);
    expect(row.confirmedAt, 2000000);
    event.txHash = '0x${'08' * 32}';
    expect(TopupStore.matchesPayment(row, event), false);
  });
  test('原单补录先核对冻结交易，错误哈希零事实覆盖且不调用付款钱包', () async {
    final original = record.update(
      wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
      failureCode: 'payment_unverified',
    );
    await store.save(original);
    final hash = '0x${'12' * 32}';
    var matched = false, lookups = 0, paymentChecks = 0;
    final timers = <PaymentTimer>[];
    final api = PaymentApi(
      (value) async {
        paymentChecks++;
        throw const FormatException('synthetic pending');
      },
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        expect(body['method'], 'eth_getTransactionByHash');
        lookups++;
        return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {
              'hash': hash,
              'to': record.payment.asset,
              'value': '0x0',
              'from': '0x${'01' * 20}',
              'input': matched
                  ? erc20Transaction(record.payment, record.binding)['data']
                  : '0x',
            },
          }),
          200,
        );
      }),
    );
    final updates = TopupUpdates(
      api: api,
      store: store,
      timer: (delay, callback) {
        final value = PaymentTimer(delay, callback);
        timers.add(value);
        return value;
      },
    );
    try {
      await expectLater(
        updates.recoverPayment(original, 'invalid'),
        throwsFormatException,
      );
      expect(lookups, 0);
      await expectLater(
        updates.recoverPayment(original, hash),
        throwsFormatException,
      );
      expect((await store.all()).single.encode(), original.encode());
      matched = true;
      await updates.recoverPayment(original, hash);
      await updates.settle();
      final saved = (await store.all()).single;
      expect(saved.txid, hash);
      expect(saved.payment.orderId, original.payment.orderId);
      expect(saved.progress, TopupProgress.pending);
      expect(saved.proof, isNull);
      expect(saved.requestAt, isNull);
      expect(saved.failureCode, isNull);
      expect(paymentChecks, 1);
      expect(lookups, 2);
      await expectLater(
        updates.recoverPayment(saved, '0x${'13' * 32}'),
        throwsFormatException,
      );
      expect((await store.all()).single.txid, hash);
    } finally {
      await updates.close();
    }
  });

  for (final successfulRound in [1, 30, null]) {
    test('结果只读查询30轮且成功立即停止：$successfulRound', () async {
      final sent = await submitted();
      final paid = await store.markPaid(sent, proof(sent));
      final result = await sealed(paid.record);
      var reads = 0, acks = 0, now = 2000000;
      final timers = <PaymentTimer>[];
      final api = PaymentApi(
        (_) async {
          throw StateError('已支付禁止重查付款链');
        },
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/topup/status');
          final body = jsonDecode(request.body) as Map;
          if (body['ack_rev'] != null) {
            acks++;
            return http.Response(
              jsonEncode({...result.toJson(), 'result_ack': result.revision}),
              200,
            );
          }
          reads++;
          final current = (await store.all()).single;
          return http.Response(
            jsonEncode(
              reads == successfulRound
                  ? result.toJson()
                  : response(current, publicKey: result.publicKey),
            ),
            200,
          );
        }),
      );
      final updates = TopupUpdates(
        api: api,
        store: store,
        now: () => now,
        timer: (delay, callback) {
          final value = PaymentTimer(delay, callback);
          timers.add(value);
          return value;
        },
      );
      try {
        await updates.resume();
        await updates.settle();
        for (var round = 2; round <= (successfulRound ?? 30); round++) {
          final timer = timers.last;
          expect(
            timer.delay,
            Duration(
              seconds: round == 2
                  ? 15
                  : round == 3
                  ? 30
                  : 60,
            ),
          );
          now += timer.delay.inMilliseconds;
          timer.fire();
          await updates.settle();
        }
        expect(reads, successfulRound ?? 30);
        expect(timers.where((value) => value.isActive), isEmpty);
        final current = (await store.all()).single;
        expect(current.checkCount, successfulRound ?? 30);
        expect(
          current.progress,
          successfulRound == null
              ? TopupProgress.paid
              : TopupProgress.completed,
        );
        expect(acks, successfulRound == null ? 0 : 1);
        if (successfulRound == null) {
          expect(current.failureCode, 'issuance_request_unresolved');
        }
        await updates.resume();
        await updates.settle();
        expect(reads, successfulRound ?? 30);
      } finally {
        await updates.close();
      }
    });
  }
  test('已封存的签名前失败可接收同一原单的新到账回执', () async {
    final key = await ReferenceKeyring().fromUri('//Alice');
    const channel = MethodChannel('citizenapp/sdk');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'verify');
      final args = Map<String, Object?>.from(call.arguments as Map);
      expect(args['accountId'], key.publicKey.bytes);
      return key.verify(args['message']! as Uint8List, args['signature']! as Uint8List);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final sent = await submitted();
    final paid = await store.markPaid(sent, proof(sent));
    final failure = await sealed(paid.record, state: 'exception');
    final acknowledged = TopupReceipt.fromJson({
      ...failure.toJson(),
      'result_ack': failure.revision,
    });
    final failed = await store.acceptReceipt(paid.record, acknowledged);
    final success = await sealed(paid.record, revision: failure.revision + 2);
    final notification = TopupReceipt.notification({
      'kind': 'topup_result',
      'result': success.toJson()['result'],
      'result_signature': success.resultSignature,
    }, acknowledged);
    expect(notification.acknowledged, false);
    final completed = await store.acceptReceipt(failed, notification);
    expect(completed.progress, TopupProgress.completed);
    expect(completed.payment.orderId, failed.payment.orderId);
    expect(completed.txid, failed.txid);
    expect(completed.receipt!.gmbTxHash, success.gmbTxHash);
    expect(completed.receipt!.message, '已完成');
    await expectLater(store.acceptReceipt(completed, failure), throwsStateError);
  });

  test('ACK消费整数修订号，布尔及不匹配修订均拒绝', () async {
    final sent = await submitted();
    final paid = await store.markPaid(sent, proof(sent));
    final result = await sealed(paid.record);
    expect(result.acknowledged, false);
    final accepted = TopupReceipt.fromJson({
      ...result.toJson(),
      'result_ack': result.revision,
    });
    expect(accepted.acknowledged, true);
    for (final invalid in [false, true, -1, result.revision + 1]) {
      expect(
        () =>
            TopupReceipt.fromJson({...result.toJson(), 'result_ack': invalid}),
        throwsFormatException,
      );
    }
    expect(
      () => TopupReceipt.fromJson({...response(paid.record), 'result_ack': 1}),
      throwsFormatException,
    );
  });
  test('本地恢复读取失败保持原界面，下一次恢复可重试', () async {
    final local = RestoringStore();
    final updates = TopupUpdates(store: local);
    try {
      await updates.resume();
      await updates.resume();
      expect(local.reads, 2);
    } finally {
      await updates.close();
    }
  });
}
