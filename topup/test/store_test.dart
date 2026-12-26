// 验证持久化、恢复及迟到结果隔离。 / Verify persistence, recovery and late result isolation.

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import './keyring.dart';
import '../../system/test/sdk.dart' show TestSdkBoundary;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' as storage;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import '../../storage/test/database.dart';
import '../../system/test/fixture.dart';
import 'package:citizen_wallet/history.dart' show LocalTxStore;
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

class RecoveryRpc {
  RecoveryRpc(this.order);
  final TopupRecord order;
  static final payer = '0x${'01' * 20}', otherPayer = '0x${'04' * 20}';
  static final hash = '0x${'12' * 32}', otherHash = '0x${'13' * 32}';
  static const transfer =
      '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
  static String quantity(int value) => '0x${value.toRadixString(16)}';
  static String topic(String value) =>
      '0x${value.substring(2).padLeft(64, '0')}';
  static String blockHash(int height) =>
      '0x${height.toRadixString(16).padLeft(64, '0')}';
  static http.Response reply(Object? result) => http.Response(
    jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': result}),
    200,
  );

  Map<String, Object?> log(String tx, {int height = 3, String? sender}) => {
    'address': order.payment.asset,
    'topics': [
      transfer,
      topic(sender ?? payer),
      topic(order.payment.recvAddress),
    ],
    'data':
        '0x${BigInt.parse(order.payment.payAmount).toRadixString(16).padLeft(64, '0')}',
    'transactionHash': tx,
    'transactionIndex': '0x1',
    'blockNumber': quantity(height),
    'blockHash': blockHash(height),
    'removed': false,
  };

  Map<String, Object?> transaction(String hash) {
    final wire = erc20Transaction(order.payment, order.binding);
    return {
      'hash': hash,
      'from': payer,
      'to': wire['to'],
      'value': wire['value'],
      'input': wire['data'],
      'chainId': wire['chainId'],
      'transactionIndex': '0x1',
      'blockNumber': '0x3',
      'blockHash': blockHash(3),
    };
  }

  Object? block(Object? tag, {int head = 4, bool changed = false}) {
    final height = tag == 'latest'
        ? head
        : int.parse((tag as String).substring(2), radix: 16);
    expect(height, inInclusiveRange(0, head));
    return {
      'number': quantity(height),
      'timestamp': quantity(998 + height),
      'hash': blockHash(changed ? height + 1 : height),
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late TopupRecord record;
  late TopupStore store;
  setUp(() {
    final sdk = TestSdkBoundary()..install();
    addTearDown(sdk.dispose);
    store = TopupStore();
    final catalog = TopupConfig.local();
    record = TopupRecord.signed(
      TopupDraft.create(
        TopupSelection(
          token: 'USDC',
          package: catalog.packageById('pkg_10'),
          network: TopupNetwork.ethereum,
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
        network: TopupNetwork.ethereum,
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
  Future<TopupReceipt> sealed(
    TopupRecord paid, {
    String state = 'paid',
    int revision = 4,
  }) async {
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
      'gmb_block_number': state == 'paid' ? 10 : null,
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

  Future<TopupRecord> requesting(TopupRecord sent) async {
    final pending = sent.update(requestAt: sent.payment.createdAt);
    await store.save(pending, before: sent);
    return pending;
  }

  Future<TopupRecord> acknowledged(
    TopupRecord sent, {
    String? publicKey,
  }) async {
    final pending = await requesting(sent);
    return store.acceptReceipt(
      pending,
      TopupReceipt.fromJson(response(pending, publicKey: publicKey)),
    );
  }

  Future<TopupRecord> accepted(TopupRecord sent, TopupReceipt result) async {
    final saved = await acknowledged(sent, publicKey: result.publicKey);
    return store.markPaid(saved, proof(saved));
  }

  storage.Entry arrival(
    TopupRecord order,
    TopupReceipt result, {
    String? hash,
  }) => storage.Entry()
    ..accountId = order.payment.accountId
    ..entryKind = 'transfer'
    ..entrySource = 'sdk_finalized_event'
    ..entryState = 'finalized'
    ..txHash = hash ?? result.gmbTxHash
    ..transferAmount = order.payment.coinFen
    ..amountDelta = order.payment.coinFen
    ..createdAt = 1001000
    ..confirmedAt = 1001000
    ..blockHash = '0x${'05' * 32}'
    ..blockNumber = 10
    ..eventIndex = 0
    ..extrinsicIndex = 0;

  test('封存回执早于App验款持久化，原单必须查到实际到账才完成', () async {
    final sent = await submitted(), result = await sealed(sent);
    final pending = await requesting(sent);
    final received = await store.acceptReceipt(pending, result);
    expect(received.nextCheck, TopupCheck.payment);
    expect(received.isPaid, false);
    final paid = await store.markPaid(received, proof(received));
    expect(paid.nextCheck, TopupCheck.arrival);
    expect(TopupStore.toEntry(paid).amountDelta, '0');
    await expectLater(
      store.confirmArrival(paid, arrival(paid, result, hash: '0x${'08' * 32}')),
      throwsStateError,
    );
    await expectLater(
      store.confirmArrival(paid, arrival(paid, result)..amountDelta = '1'),
      throwsStateError,
    );
    final event = arrival(paid, result);
    await LocalTxStore.upsert(event);
    final original = TopupStore.toEntry(paid);
    final before = (await LocalTxStore.queryByAccountId(
      paid.payment.accountId,
    )).singleWhere((row) => row.orderId == original.orderId);
    final completed = await store.confirmArrival(paid, event);
    expect(completed.progress, TopupProgress.completed);
    final rows = await LocalTxStore.queryByAccountId(paid.payment.accountId);
    expect(rows.single.rowId, before.rowId);
    expect(rows.single.amountDelta, paid.payment.coinFen);
    expect(rows.single.confirmedAt, event.confirmedAt);
  });

  test('充值查询遵守联网、前后台和服务端等待时间，最终块到达后核对', () async {
    final sent = await submitted(), result = await sealed(sent);
    final paid = await accepted(sent, result);
    var now = 1000000, checks = 0, arrivals = 0;
    final timers = <PaymentTimer>[];
    final updates = TopupUpdates(
      store: store,
      now: () => now,
      timer: (delay, callback) {
        final timer = PaymentTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
      readArrival: (_, _, _) async {
        arrivals++;
        return arrival(paid, result);
      },
      api: TopupApi(
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/topup/status');
          final body = jsonDecode(request.body) as Map;
          if (body['ack_rev'] != null) {
            return http.Response(
              jsonEncode({...result.toJson(), 'result_ack': result.revision}),
              200,
            );
          }
          checks++;
          return http.Response(
            jsonEncode(checks == 1
                ? response(paid, publicKey: result.publicKey)
                : result.toJson()),
            200,
            headers: checks == 1 ? {'Retry-After': '120'} : {},
          );
        }),
      ),
    );
    addTearDown(updates.close);
    updates.setForeground(false);
    await updates.track(paid);
    updates.setOnline(false);
    updates.setForeground(true);
    await updates.resume();
    expect(checks, 0);
    updates.setOnline(true);
    await updates.settle();
    expect(checks, 1);
    expect(timers.last.delay, const Duration(seconds: 120));

    updates.setForeground(false);
    final paused = timers.last;
    expect(paused.isActive, false);
    now += 120000;
    paused.fire();
    expect(checks, 1);
    updates.onFinalized(BigInt.from(9));
    updates.setForeground(true);
    await updates.settle();
    expect(checks, 2);
    expect(arrivals, 0);

    updates.onFinalized(BigInt.from(10));
    await updates.settle();
    expect(checks, 2);
    expect(arrivals, 1);
    expect((await store.all()).single.progress, TopupProgress.completed);
  });
  test('收到真实签名通知后回传ACK，重播通知不会重复计入到账', () async {
    final sent = await submitted(), result = await sealed(sent);
    final paid = await accepted(sent, result);
    var acks = 0, arrivals = 0;
    final updates = TopupUpdates(
      store: store,
      readArrival: (account, hash, height) async {
        expect(account, paid.payment.accountId);
        expect(hash, result.gmbTxHash);
        expect(height, 10);
        arrivals++;
        return arrival(paid, result);
      },
      api: TopupApi(
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api/citizenserve/topup/status');
          final body = jsonDecode(request.body) as Map;
          if (body['ack_rev'] != null) {
            expect(body['ack_rev'], result.revision);
            acks++;
          }
          return http.Response(
            jsonEncode({
              ...result.toJson(),
              'result_ack': body['ack_rev'] ?? 0,
            }),
            200,
          );
        }),
      ),
    );
    final payload = <String, dynamic>{
      'kind': 'topup_result',
      'result': result.toJson()['result'],
      'result_signature': result.resultSignature,
    };
    try {
      await updates.receive(payload);
      await updates.settle();
      final completed = (await store.all()).single;
      expect(completed.progress, TopupProgress.completed);
      expect(completed.receipt!.acknowledged, true);
      await updates.receive(payload);
      await updates.resume();
      await updates.settle();
      expect(acks, 1);
      expect(arrivals, 1);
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
        (await LocalTxStore.queryByAccountId(
          record.payment.accountId,
        )).single.entryState,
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
    final row = (await LocalTxStore.queryByAccountId(
      record.payment.accountId,
    )).single;
    expect(row.amountDelta, '0');
    expect(end.receipt!.toJson()['chain_state'], 'unverified');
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
  test('公民签名失败或离页不创建订单；成功后订单与付款请求只保存一次', () async {
    store = SigningStore();
    final config = TopupConfig.local();
    final selection = TopupSelection(
      token: 'USDC',
      package: config.packageById('pkg_10'),
      network: TopupNetwork.ethereum,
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
  for (final signatureLength in [64, 5261]) {
    test('原始签名 ${signatureLength}B 同单重发并在重启后续跑全部阶段', () async {
      record = TopupRecord.signed(
        TopupDraft.create(
          TopupSelection(
            token: 'USDC',
            package: TopupConfig.local().packageById('pkg_10'),
            network: TopupNetwork.ethereum,
          ),
          record.payment.accountId,
        ),
        TopupWallet.id,
        '0x${'ab' * signatureLength}',
        now: 1000000,
      );
      final sent = await submitted(), result = await sealed(sent);
      var now = 1000000, paymentChecks = 0, arrivalChecks = 0, acks = 0;
      final timers = <PaymentTimer>[], bodies = <String>[];
      final firstRequest = Completer<void>(), firstResponse = Completer<void>();
      TopupUpdates updater() => TopupUpdates(
        store: store,
        now: () => now,
        timer: (delay, callback) {
          final timer = PaymentTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
        readArrival: (account, hash, height) async {
          expect(account, sent.payment.accountId);
          expect(hash, result.gmbTxHash);
          expect(height, 10);
          arrivalChecks++;
          return arrivalChecks == 1 ? null : arrival(sent, result);
        },
        api: PaymentApi(
          (current) async {
            expect(current.receipt, isNotNull);
            paymentChecks++;
            if (paymentChecks == 1) throw const FormatException('not final');
            return proof(current);
          },
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map;
            if (request.url.path == '/api/citizenserve/topup/confirm') {
              expect(body.keys.toSet(), {
                ...sent.payment.toJson().keys,
                'account_signature',
                'payer_address',
                'payment_txid',
                'recovery_token',
                'notify',
              });
              expect(body['account_signature'], sent.accountSignature);
              expect(body['payment_txid'], sent.txid);
              expect(body['payer_address'], sent.payer);
              final saved = (await store.all()).single;
              expect(saved.isPaid, false);
              expect(saved.txid, sent.txid);
              expect(body['order_id'], saved.payment.orderId);
              bodies.add(request.body);
              if (bodies.length == 1) {
                firstRequest.complete();
                await firstResponse.future;
                throw const SocketException('receipt lost');
              }
              return http.Response(
                jsonEncode(response(sent, publicKey: result.publicKey)),
                200,
              );
            }
            expect(request.url.path, '/api/citizenserve/topup/status');
            if (body['ack_rev'] != null) acks++;
            return http.Response(
              jsonEncode({
                ...result.toJson(),
                'result_ack': body['ack_rev'] ?? 0,
              }),
              200,
            );
          }),
        ),
      );

      var updates = updater();
      try {
        var finished = 0;
        final attempts = [
          updates.track(sent).then((_) => finished++),
          updates.track(sent).then((_) => finished++),
        ];
        await firstRequest.future;
        expect(finished, 0);
        expect(paymentChecks, 0);
        expect(bodies, hasLength(1));
        firstResponse.complete();
        await Future.wait(attempts);
        expect(finished, 2);
        var current = (await store.all()).single;
        expect(current.nextCheck, TopupCheck.acceptance);
        expect(current.checkCount, 1);
        expect(bodies.length, 1);
        expect(paymentChecks, 0);
        expect(timers.last.delay, const Duration(seconds: 15));

        Future<void> reopenAndFire() async {
          await updates.close();
          now += 5000;
          updates = updater();
          await updates.resume();
          expect(
            timers.where((timer) => timer.isActive).single.delay,
            const Duration(seconds: 10),
          );
          now += 10000;
          timers.last.fire();
          await updates.settle();
        }

        await reopenAndFire();
        current = (await store.all()).single;
        expect(bodies, [bodies.first, bodies.first]);
        expect(paymentChecks, 1);
        expect(current.nextCheck, TopupCheck.payment);
        expect(current.checkCount, 1);
        expect(current.proof, isNull);

        await reopenAndFire();
        current = (await store.all()).single;
        expect(paymentChecks, 2);
        expect(arrivalChecks, 1);
        expect(current.nextCheck, TopupCheck.arrival);
        expect(current.progress, TopupProgress.paid);
        expect(current.checkCount, 1);
        expect(TopupStore.toEntry(current).amountDelta, '0');

        await reopenAndFire();
        current = (await store.all()).single;
        expect(current.progress, TopupProgress.completed);
        expect(current.nextCheck, isNull);
        expect(TopupStore.toEntry(current).txHash, result.gmbTxHash);
        expect(
          (await LocalTxStore.queryByAccountId(
            sent.payment.accountId,
          )).single.amountDelta,
          sent.payment.coinFen,
        );
        expect(paymentChecks, 2);
        expect(bodies.length, 2);
        expect(arrivalChecks, 2);
        expect(acks, 1);
        await updates.resume();
        expect(timers.where((timer) => timer.isActive), isEmpty);
      } finally {
        if (!firstResponse.isCompleted) firstResponse.complete();
        await updates.close();
      }
    });
  }

  test('服务端明确拒绝原单时停止重发，不查询付款链也不捏造已确认', () async {
    final sent = await submitted();
    var requests = 0;
    final updates = TopupUpdates(
      store: store,
      api: PaymentApi(
        (_) async => throw StateError('unexpected payment verification'),
        httpClient: MockClient((request) async {
          requests++;
          expect(request.url.path, '/api/citizenserve/topup/confirm');
          return http.Response('{}', 409);
        }),
      ),
    );
    try {
      await updates.resume();
      await updates.settle();
      await updates.resume();
      final current = (await store.all()).single;
      expect(requests, 1);
      expect(current.txid, sent.txid);
      expect(current.checkCount, 1);
      expect(current.failureCode, 'issuance_request_unresolved');
      expect(current.nextCheck, isNull);
      expect(current.isPaid, false);
    } finally {
      await updates.close();
    }
  });

  test('未有受理和独立证明均不能直接确认，已受理后不可覆盖服务公钥', () async {
    final sent = await submitted();
    await expectLater(store.markPaid(sent, proof(sent)), throwsStateError);
    final accepted = await acknowledged(sent);
    final replaced = TopupReceipt.fromJson(
      response(accepted, publicKey: '0x${'04' * 32}'),
    );
    await expectLater(
      store.acceptReceipt(accepted, replaced),
      throwsStateError,
    );
    final saved = await store.markPaid(accepted, proof(accepted));
    expect(saved.isPaid, true);
    expect(saved.nextCheck, TopupCheck.arrival);
    await expectLater(store.markPaid(saved, proof(saved)), throwsStateError);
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
            network: TopupNetwork.ethereum,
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
      final ack = await acknowledged(sent);
      final paid = await store.markPaid(ack, proof(ack));
      expect(paid.isPaid, true);
      expect(paid.payment.orderId, signed.payment.orderId);
      expect(paid.signText, signed.signText);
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
    final ack = await acknowledged(sent);
    final saved = await store.markPaid(ack, proof(ack));
    await expectLater(
      store.save(saved.update(progress: TopupProgress.pending), before: saved),
      throwsFormatException,
    );
  });
  test('删除后晚到验款/保存均不能复活订单，也不能取得请求能力', () async {
    final sent = await submitted(),
        row = (await LocalTxStore.queryByAccountId(
          record.payment.accountId,
        )).single;
    final ack = await acknowledged(sent);
    await store.delete(row);
    await expectLater(
      store.markPaid(ack, proof(ack)),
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
  for (final scenario in [
    '唯一匹配',
    '零条候选',
    '错网络',
    '错合约',
    '错收款地址',
    '错付款地址',
    '交易与日志付款方不符',
    '错金额',
    '错绑定',
    '同额异单',
    '两笔匹配',
    '重复日志',
    '批次未读全',
    '区块重组',
  ]) {
    test('链上核验 $scenario', () async {
      final original = record.update(
        wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
        failureCode: 'payment_unverified',
        payer: scenario == '错付款地址' ? RecoveryRpc.otherPayer : null,
      );
      await store.save(original);
      final fixture = RecoveryRpc(original);
      final hash = RecoveryRpc.hash, otherHash = RecoveryRpc.otherHash;
      final head = scenario == '批次未读全' ? 2002 : 4;
      var submits = 0, paymentChecks = 0, batches = 0;
      final updates = TopupUpdates(
        store: store,
        api: PaymentApi(
          (located) async {
            expect(located.receipt, isNotNull);
            paymentChecks++;
            throw const FormatException('synthetic not finalized');
          },
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map;
            if (request.url.path == '/api/citizenserve/topup/confirm') {
              submits++;
              final saved = (await store.all()).single;
              expect(saved.txid, hash);
              expect(saved.payer, RecoveryRpc.payer);
              expect(body['order_id'], original.payment.orderId);
              expect(body['payment_txid'], hash);
              return http.Response(jsonEncode(response(saved)), 200);
            }
            expect(request.url.toString(), TopupRpcConfig.ethereum);
            final params = body['params'] as List;
            switch (body['method']) {
              case 'eth_chainId':
                return RecoveryRpc.reply(scenario == '错网络' ? '0x2' : '0x1');
              case 'eth_getBlockByNumber':
                return RecoveryRpc.reply(
                  fixture.block(
                    params.first,
                    head: head,
                    changed:
                        scenario == '区块重组' &&
                        params.first == RecoveryRpc.quantity(head),
                  ),
                );
              case 'eth_getLogs':
                final filter = params.single as Map;
                expect(filter['address'], original.payment.asset);
                expect(filter['topics'], [
                  RecoveryRpc.transfer,
                  original.payer == null
                      ? null
                      : RecoveryRpc.topic(original.payer!),
                  RecoveryRpc.topic(original.payment.recvAddress),
                ]);
                if (++batches == 2) {
                  expect(filter['fromBlock'], '0x7d2');
                  return http.Response('{}', 503);
                }
                expect(filter['fromBlock'], '0x2');
                expect(
                  filter['toBlock'],
                  scenario == '批次未读全' ? '0x7d1' : '0x4',
                );
                final log = fixture.log(hash);
                if (scenario == '错金额') log['data'] = '0x${'00' * 32}';
                if (scenario == '错合约') log['address'] = RecoveryRpc.otherPayer;
                if (scenario == '错收款地址') {
                  (log['topics'] as List)[2] = RecoveryRpc.topic(
                    RecoveryRpc.otherPayer,
                  );
                }
                return RecoveryRpc.reply([
                  if (scenario == '同额异单') fixture.log(otherHash),
                  if (scenario != '零条候选') log,
                  if (scenario == '两笔匹配') fixture.log(otherHash),
                  if (scenario == '重复日志') log,
                ]);
              case 'eth_getTransactionByHash':
                final transaction = fixture.transaction(
                  params.single as String,
                );
                if (scenario == '错绑定' ||
                    scenario == '同额异单' && params.single == otherHash) {
                  final input = transaction['input'] as String;
                  transaction['input'] =
                      '${input.substring(0, input.length - 64)}${'ff' * 32}';
                }
                if (scenario == '交易与日志付款方不符') {
                  transaction['from'] = RecoveryRpc.otherPayer;
                }
                return RecoveryRpc.reply(transaction);
            }
            fail('unexpected request');
          }),
        ),
      );
      try {
        await updates.recoverPayment(original);
        await updates.settle();
        final saved = (await store.all()).single;
        if (const {'唯一匹配', '同额异单', '重复日志'}.contains(scenario)) {
          expect(submits, 1);
          expect(paymentChecks, 1);
          expect(saved.payment.orderId, original.payment.orderId);
          expect(saved.txid, hash);
          expect(saved.failureCode, isNull);
          expect(saved.progress, TopupProgress.pending);
          expect(saved.proof, isNull);
          await updates.recoverPayment(original);
          await updates.settle();
          expect(submits, 1);
        } else {
          expect(submits, 0);
          expect(paymentChecks, 0);
          expect(saved.encode(), original.encode());
        }
      } finally {
        await updates.close();
      }
    });
  }

  for (final walletFirst in [true, false]) {
    test('链上核验和迟到回执并发时只提交一次（${walletFirst ? '钱包先到' : '链上先到'}）', () async {
      final original = record.update(
        wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
        failureCode: 'payment_unverified',
      );
      await store.save(original);
      final fixture = RecoveryRpc(original);
      final hash = RecoveryRpc.hash, payer = RecoveryRpc.payer;
      final lookupStarted = Completer<void>(), lookupReply = Completer<void>();
      final confirmStarted = Completer<void>(),
          confirmReply = Completer<void>();
      var submits = 0, paymentChecks = 0;
      final updates = TopupUpdates(
        store: store,
        api: PaymentApi(
          (located) async {
            expect(located.receipt, isNotNull);
            paymentChecks++;
            throw const FormatException('synthetic not finalized');
          },
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map;
            if (request.url.path == '/api/citizenserve/topup/confirm') {
              submits++;
              final saved = (await store.all()).single;
              expect(saved.txid, hash);
              expect(body['order_id'], original.payment.orderId);
              expect(body['payment_txid'], hash);
              if (!confirmStarted.isCompleted) confirmStarted.complete();
              await confirmReply.future;
              return http.Response(jsonEncode(response(saved)), 200);
            }
            final params = body['params'] as List;
            switch (body['method']) {
              case 'eth_chainId':
                return RecoveryRpc.reply('0x1');
              case 'eth_getBlockByNumber':
                return RecoveryRpc.reply(fixture.block(params.first));
              case 'eth_getLogs':
                return RecoveryRpc.reply([fixture.log(hash)]);
              case 'eth_getTransactionByHash':
                lookupStarted.complete();
                await lookupReply.future;
                return RecoveryRpc.reply(fixture.transaction(hash));
            }
            fail('unexpected request');
          }),
        ),
      );
      try {
        final recovered = updates.recoverPayment(original);
        await lookupStarted.future;
        if (!walletFirst) {
          lookupReply.complete();
          await recovered;
        }
        final wallet = await updates.savePayment(original, hash, payer);
        if (walletFirst) lookupReply.complete();
        await recovered;
        expect(wallet.record.txid, hash);
        await confirmStarted.future;
        expect(submits, 1);
        expect(paymentChecks, 0);
        await expectLater(
          updates.savePayment(original, RecoveryRpc.otherHash, payer),
          throwsFormatException,
        );
        confirmReply.complete();
        await wallet.attempt;
        await updates.settle();
        expect(submits, 1);
        expect(paymentChecks, 1);
        final saved = (await store.all()).single;
        expect(saved.payment.orderId, original.payment.orderId);
        expect(saved.txid, hash);
      } finally {
        if (!lookupReply.isCompleted) lookupReply.complete();
        if (!confirmReply.isCompleted) confirmReply.complete();
        await updates.close();
      }
    });
  }

  for (final phase in TopupCheck.values) {
    test('${phase.name} 独立退避最多30轮，重启延续原次数和到期时间', () async {
      final sent = await submitted(), result = await sealed(sent);
      if (phase != TopupCheck.acceptance) {
        final accepted = await acknowledged(sent, publicKey: result.publicKey);
        if (phase == TopupCheck.arrival) {
          await store.markPaid(accepted, proof(accepted));
        }
      }
      final fixture =
          jsonDecode(
                fixtureFile(
                  'citizen_topup',
                  'contract.json',
                ).readAsStringSync(),
              )
              as Map;
      final policy = fixture['payment_checks'] as Map;
      final intervals = (policy['intervals_seconds'] as List).cast<int>();
      final timers = <PaymentTimer>[];
      var now = 2000000, rounds = 0;
      TopupUpdates updater() => TopupUpdates(
        store: store,
        now: () => now,
        timer: (delay, callback) {
          final timer = PaymentTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
        api: PaymentApi(
          (_) async {
            expect(phase, TopupCheck.payment);
            rounds++;
            now += 7000;
            throw const FormatException('not final');
          },
          httpClient: MockClient((request) async {
            expect(
              request.url.path,
              phase == TopupCheck.acceptance
                  ? '/api/citizenserve/topup/confirm'
                  : '/api/citizenserve/topup/status',
            );
            rounds++;
            now += 7000;
            return http.Response('{}', 503);
          }),
        ),
      );
      var updates = updater();
      try {
        await updates.resume();
        await updates.settle();
        expect(rounds, 1);
        for (final seconds in intervals) {
          if (rounds == 29) {
            await updates.close();
            updates = updater();
            await updates.resume();
            expect(rounds, 29);
          }
          final timer = timers.where((timer) => timer.isActive).single;
          expect(timer.delay, Duration(seconds: seconds));
          now += timer.delay.inMilliseconds;
          timer.fire();
          await updates.settle();
        }
        expect(rounds, policy['max_rounds']);
        final current = (await store.all()).single;
        expect(current.checkCount, 30);
        expect(current.failureCode, switch (phase) {
          TopupCheck.acceptance => 'issuance_request_unresolved',
          TopupCheck.payment => 'payment_failed',
          TopupCheck.arrival => 'arrival_unresolved',
        });
        await updates.resume();
        await updates.settle();
        expect(rounds, 30);
        expect(timers.where((timer) => timer.isActive), isEmpty);
      } finally {
        await updates.close();
      }
    });
  }
  test('已封存的签名前失败可接收同一原单的新到账回执', () async {
    final sent = await submitted();
    final failure = await sealed(sent, state: 'exception');
    final paid = await accepted(sent, failure);
    final ack = TopupReceipt.fromJson({
      ...failure.toJson(),
      'result_ack': failure.revision,
    });
    final failed = await store.acceptReceipt(paid, ack);
    final success = await sealed(paid, revision: failure.revision + 2);
    final notification = TopupReceipt.notification({
      'kind': 'topup_result',
      'result': success.toJson()['result'],
      'result_signature': success.resultSignature,
    }, ack);
    expect(notification.acknowledged, false);
    final updated = await store.acceptReceipt(failed, notification);
    expect(updated.progress, TopupProgress.paid);
    expect(updated.receipt!.gmbBlockNumber, isNull);
    final located = await store.acceptReceipt(updated, success);
    final completed = await store.confirmArrival(
      located,
      arrival(located, success),
    );
    expect(completed.progress, TopupProgress.completed);
    expect(completed.payment.orderId, failed.payment.orderId);
    expect(completed.txid, failed.txid);
    expect(completed.receipt!.gmbTxHash, success.gmbTxHash);
    expect(completed.receipt!.message, '已完成');
    await expectLater(
      store.acceptReceipt(completed, failure),
      throwsStateError,
    );
  });

  test('ACK消费整数修订号，布尔及不匹配修订均拒绝', () async {
    final sent = await submitted();
    final ack = await acknowledged(sent);
    final paid = await store.markPaid(ack, proof(ack));
    final result = await sealed(paid);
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
      () => TopupReceipt.fromJson({...response(paid), 'result_ack': 1}),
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
