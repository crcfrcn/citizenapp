// 验证清算RPC及连接生命周期。 / Verify the liquidation RPC and connect the lifecycle.

import 'package:citizen_wallet/offbank.dart'
    show
        OffbankBinding,
        OffbankDirectory,
        OffbankNodeEndpoint,
        OffbankPrefs;
import '../../system/test/language.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:citizen_wallet/offbank_rpc.dart'
    show
        OffbankSession,
        OffbankRecords,
        OffbankReceipt,
        OffbankRefusal,
        pendingPaymentKey,
        recoverOffbankPayment,
        OffbankBalances,
        OffbankBalanceSubscription,
        DepositPage,
        OffbankRpc,
        WithdrawPage;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart';
import '../../system/test/sdk.dart'
    show openTestSdk, testCitizenNetwork, testCitizenAccountId;
import '../../storage/test/database.dart';
import 'package:flutter_test/flutter_test.dart';

// 验证清算 RPC 并发、账户清理、nonce 和费率，以及付款 ACK 的格式和交易标识。

class Rpc extends OffbankRpc {
  Rpc(this.value, {this.onCall, super.session})
    : super('https://offbank.example');
  Object? value;
  final void Function(List<dynamic>)? onCall;
  final calls = <String>[];
  @override
  Future<dynamic> call(String method, List<dynamic> params) async {
    calls.add(method);
    onCall?.call(params);
    return value;
  }
}

// 这些回调也在 tester.pump 的受控时钟内执行，使用同步断言检查真实请求。
class OffbankClient implements HttpClient {
  OffbankClient(this.frames, {this.connect});
  final Stream<dynamic> frames;
  final Future<void> Function()? connect;
  Uri? target;
  final sent = <String>[];
  bool closed = false;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    target = url;
    expectSync(url.scheme, 'https');
    expectSync(url.path, '/');
    await connect?.call();
    return OffbankRequest(this);
  }

  @override
  void close({bool force = false}) {
    expectSync(force, isTrue);
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class OffbankHeaders implements HttpHeaders {
  @override
  ContentType? contentType;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class OffbankRequest implements HttpClientRequest {
  OffbankRequest(this.client);
  final OffbankClient client;
  @override
  final headers = OffbankHeaders();
  @override
  bool followRedirects = true;
  @override
  int contentLength = -1;
  @override
  void add(List<int> bytes) {
    expectSync(followRedirects, isFalse);
    expectSync(contentLength, bytes.length);
    expectSync(headers.contentType, ContentType.json);
    client.sent.add(utf8.decode(bytes));
  }

  @override
  Future<HttpClientResponse> close() async => OffbankResponse(client.frames);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

class OffbankResponse extends Stream<List<int>> implements HttpClientResponse {
  OffbankResponse(this.frames);
  final Stream<dynamic> frames;
  @override
  int get statusCode => 200;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => frames.map<List<int>>((value) =>
      value is String ? utf8.encode(value) : value as List<int>).listen(
        onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError,
      );
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

void main() {
  group('跨行结算跟踪', () {
    final genesis = testCitizenNetwork.genesisHash;
    final wallet = testCitizenAccountId;
    final id = '11' * 32;
    final receipt = OffbankReceipt(genesis, 'A', wallet, id);
    final charge = <String, dynamic>{
      'requestId': id,
      'receiptId': 'ab' * 32,
      'amount': '100',
      'fee': '1',
      'paidAtMs': 1700000000000,
      'settlement': 'pending',
    };
    final creditedCharge = {...charge, 'recipientCredited': true};
    final entry = <String, dynamic>{
      'entryId': '1',
      'type': 'debit',
      'requestId': id,
      'receiptId': charge['receiptId'],
      'amount': '100',
      'fee': '1',
      'postedAtMs': 1700000000100,
      'counterpartyOffbankCid': 'B',
      'counterpartyAccountId': '0x${'02' * 32}',
      'originalReceiptId': null,
    };
    late OffbankSession session;
    late SharedPreferences prefs;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      session = OffbankSession.forWallet(genesis, 'A', wallet, 'https://offbank.example');
    });
    tearDown(() => OffbankSession.clear(wallet: wallet, offbank: 'A', genesis: genesis));

    testWidgets('恢复待结算回执，流水按原号查询并在重新进入后保留最终状态', (tester) async {
      final key = pendingPaymentKey(genesis, 'A', wallet);
      await prefs.setString(key, jsonEncode({
        'requestId': id,
        'recipientOffbank': 'B',
        'recipient': entry['counterpartyAccountId'],
        'amount': '100',
        'maxFee': '2',
      }));
      final rpc = Rpc(creditedCharge, session: session);
      expect(await recoverOffbankPayment(rpc, id), '原付款成功');
      expect(prefs.containsKey(key), isFalse);
      expect(receipt.read(prefs), charge);
      Future<void> open() async {
        rpc.value = {'items': [entry], 'nextCursor': null};
        await tester.pumpWidget(TestLanguageApp(
          home: OffbankRecords(
            offbank: const (
              title: '付款行',
              endpoint: OffbankNodeEndpoint(
                cidNumber: 'A', peerId: 'peer', rpcDomain: 'offbank.example',
                rpcPort: 443, registeredAt: 1, registeredBy: '',
              ),
            ),
            wallet: wallet,
            rpc: rpc,
            authorizations: false,
          ),
        ));
        await tester.pumpAndSettle();
      }
      await open();
      expect(find.text('付款 · 已记账，待结算'), findsOneWidget);
      rpc.value = {...charge, 'settlement': 'settled'};
      await tester.tap(find.text('查询结算'));
      await tester.pumpAndSettle();
      expect(find.text('付款 · 已最终结算'), findsOneWidget);
      expect(receipt.read(prefs), rpc.value);
      await tester.pumpWidget(const SizedBox.shrink());
      await open();
      expect(find.text('付款 · 已最终结算'), findsOneWidget);
      expect(rpc.calls, List.filled(4, 'offbank_receipt'));
    });

    test('无缓存按流水恢复，断网、空结果、错回执和状态回退均不覆盖原单', () async {
      final rpc = Rpc(creditedCharge, session: session, onCall: (args) {
        expect(args, ['A', {'kind': 'payment', 'requestId': id}]);
      });
      expect(await receipt.query(rpc, entry), 'pending');
      final offline = Rpc(null, session: session, onCall: (_) {
        throw TimeoutException('断网');
      });
      await expectLater(receipt.query(offline, entry), throwsA(isA<TimeoutException>()));
      expect(offline.calls, ['offbank_receipt']);
      rpc.value = null;
      await expectLater(receipt.query(rpc, entry), throwsStateError);
      for (final changes in [
        {'receiptId': 'cd' * 32}, {'requestId': 'ee' * 32},
        {'fee': '0'}, {'amount': '101'}, {'paidAtMs': 1700000000001},
        {'settlement': 'internal'},
      ]) {
        rpc.value = {...creditedCharge, ...changes};
        await expectLater(receipt.query(rpc, entry), throwsFormatException);
        expect(receipt.read(prefs), charge);
      }
      rpc.value = {...charge, 'settlement': 'settled'};
      expect(await receipt.query(rpc, entry), 'settled');
      rpc.value = creditedCharge;
      await expectLater(receipt.query(rpc, entry), throwsFormatException);
      expect(receipt.read(prefs)?['settlement'], 'settled');
      expect(rpc.calls, everyElement('offbank_receipt'));
      expect(OffbankReceipt(genesis, 'B', wallet, id).read(prefs), isNull);
    });
  });

  test('跨行恢复只查原请求，未找到和处理中保留，结算后仅清本行', () async {
    final genesis = testCitizenNetwork.genesisHash;
    final id = '11' * 32;
    final session = OffbankSession.forWallet(
      genesis, 'A', testCitizenAccountId, 'https://offbank.example',
    );
    final key = pendingPaymentKey(genesis, 'A', testCitizenAccountId);
    final other = pendingPaymentKey(genesis, 'B', testCitizenAccountId);
    final saved = jsonEncode({
      'requestId': id,
      'recipientOffbank': 'B',
      'recipient': '0x${'02' * 32}',
      'amount': '100',
      'maxFee': '1',
    });
    SharedPreferences.setMockInitialValues({key: saved, other: saved});
    final prefs = await SharedPreferences.getInstance();
    final rpc = Rpc(null, session: session, onCall: (args) {
      expect(args, ['A', {'kind': 'payment', 'requestId': id}]);
    });
    expect(await recoverOffbankPayment(rpc, id), isNull);
    expect(rpc.calls, ['offbank_receipt']);
    expect(prefs.getString(key), saved);
    // 查单接口暂不可用也不能清除已预留或状态未知的原付款。
    for (final code in [-32035, -32036]) {
      final pending = Rpc(null, session: session, onCall: (args) {
        expect(args, ['A', {'kind': 'payment', 'requestId': id}]);
        throw OffbankRefusal(code);
      });
      await expectLater(
        recoverOffbankPayment(pending, id),
        throwsA(isA<OffbankRefusal>().having((e) => e.code, 'code', code)),
      );
      expect(pending.calls, ['offbank_receipt']);
      expect(prefs.getString(key), saved);
      expect(prefs.getString(other), saved);
    }
    final paid = Rpc({
      'requestId': id,
      'receiptId': 'ab' * 32,
      'amount': '100',
      'fee': '1',
      'paidAtMs': 1700000000000,
      'settlement': 'settled',
    }, session: session);
    expect(await recoverOffbankPayment(paid, id), '原付款成功');
    expect(paid.calls, ['offbank_receipt']);
    expect(prefs.containsKey(key), isFalse);
    expect(prefs.getString(other), saved);
    OffbankSession.clear(wallet: testCitizenAccountId, offbank: 'A', genesis: genesis);
  });
  group('零钱包充值与提现', _registerFunds);
  group('App 清算余额', () {
    useIsolatedIsar();
    const first = 'https://offbank.example';
    const second = 'https://other.example';

    test('零钱包刷新只应用当前账户的绑定，旧查询返回后不订阅余额', () async {
      final subscription = OffbankBalanceSubscription();
      addTearDown(subscription.dispose);
      final old = Completer<List<OffbankBinding>>();
      final stale = subscription.refresh(
        accountId: testCitizenAccountId,
        readOffbanks: (_) => old.future,
        readNetwork: () => fail('旧绑定不能订阅节点余额'),
        forceRefresh: false,
      );
      expect(subscription.loading, isTrue);
      subscription.reset();
      final current = await subscription.refresh(
        accountId: '0x${'22' * 32}',
        readOffbanks: (_) async => [],
        readNetwork: () => fail('未绑定账户不能订阅节点余额'),
        forceRefresh: true,
      );
      expect(current, isTrue);
      old.complete([
        (
          endpoint: const OffbankNodeEndpoint(
            cidNumber: 'test-offbank',
            peerId: 'peer',
            rpcDomain: 'old.example',
            rpcPort: 443,
            registeredAt: 1,
            registeredBy: '',
          ),
          title: '旧清算行',
        ),
      ]);
      expect(await stale, isFalse);
      expect(subscription.loading, isFalse);
      expect(subscription.loaded, isTrue);
      expect(subscription.failed, isFalse);
      expect(subscription.rows, isEmpty);
      expect(subscription.totalText, "0.00 元");
    });

    test('多行按分求和，销户只清本行，缺失余额不能显示部分和', () async {
      final id = testCitizenAccountId;
      SharedPreferences.setMockInitialValues({});
      final balances = OffbankBalances(
        rpc: (url) => Rpc({
          'available': url.contains('bad') ? '-1' : '125',
          'frozen': '0',
        }),
      );
      final sub = OffbankBalanceSubscription(balances: balances);
      addTearDown(sub.dispose);
      Future<void> load(List<String> cids) async {
        await sub.refresh(
          accountId: id,
          readNetwork: () => testCitizenNetwork,
          forceRefresh: true,
          readOffbanks: (_) async => [
            for (final cid in cids)
              (
                title: cid,
                endpoint: OffbankNodeEndpoint(
                  cidNumber: cid,
                  peerId: cid,
                  rpcDomain: cid == 'C' ? 'bad.example' : 'same.example',
                  rpcPort: 443,
                  registeredAt: 1,
                  registeredBy: '',
                ),
              ),
          ],
        );
      }

      await load(['A', 'B']);
      expect(sub.totalText, '2.50 元');
      expect(sub.rows['A']!.balance, isNot(same(sub.rows['B']!.balance)));
      final previous = SharedPreferencesAsyncPlatform.instance;
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final key = 'authorized:citizenpay:${testCitizenNetwork.genesisHash}:';
      for (final b in ['A', 'B']) {
        await prefs.setString('$key$b', jsonEncode({'wallet': id, 'offbank': b}));
      }
      final local = await SharedPreferences.getInstance();
      final request = '11' * 32;
      final a = OffbankReceipt(testCitizenNetwork.genesisHash, 'A', id, request);
      final b = OffbankReceipt(testCitizenNetwork.genesisHash, 'B', id, request);
      for (final receipt in [a, b]) {
        await receipt.save(local, {
          'requestId': request, 'receiptId': 'ab' * 32, 'amount': '100',
          'fee': '1', 'paidAtMs': 1700000000000, 'settlement': 'settled',
        });
      }
      await balances.forget(id, testCitizenNetwork, 'A');
      expect(a.read(local), isNull);
      expect(b.read(local)?['requestId'], request);
      expect(await prefs.getString('${key}A'), isNull);
      expect(await prefs.getString('${key}B'), isNotNull);
      expect(sub.rows['A']!.balance.value, isNull);
      expect(sub.rows['B']!.balance.value, BigInt.from(125));
      await load(['B', 'C']);
      expect(sub.totalText, '部分余额不可用');
      await load(['B']);
      expect(sub.totalText, '1.25 元');
    });

    test('提现加入磁盘读取时仍合并成一次节点查询，端点和失败值隔离', () async {
      final id = testCitizenAccountId;
      final store = UserIsar.instance;
      await store.writeOffbankBalance(
        id,
        '${testCitizenNetwork.genesisHash}/test-offbank/$first',
        BigInt.one,
      );
      final other = Rpc({'available': '44', 'frozen': '0'});
      final ok = Rpc({
        'available': '300',
        'frozen': '5',
      }, onCall: (args) => expect(args, ['test-offbank', id]));
      var primary = ok;
      final balances = OffbankBalances(
        rpc: (url) => url == first ? primary : other,
      );
      final state = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        offbankCid: 'test-offbank',
        origin: first,
      );
      expect(
        balances.state(
          network: testCitizenNetwork,
          accountId: id,
          offbankCid: 'test-offbank',
          origin: first,
        ),
        same(state),
      );

      final release = Completer<void>();
      final held = store.read((_) => release.future);
      final display = state.load();
      await Future<void>.delayed(Duration.zero);
      final fresh = state.refresh();
      expect(state.refresh(), same(fresh));
      release.complete();
      await held;
      await display;
      expect(await fresh, BigInt.from(300));
      expect(ok.calls, ['offbank_queryBalance']);
      expect(state.value, BigInt.from(300));

      final separate = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        offbankCid: 'test-offbank',
        origin: second,
      );
      expect(await separate.refresh(), BigInt.from(44));
      expect(
        await store.readOffbankBalance(
          id,
          '${testCitizenNetwork.genesisHash}/test-offbank/$first',
        ),
        BigInt.from(300),
      );
      expect(
        await store.readOffbankBalance(
          id,
          '${testCitizenNetwork.genesisHash}/test-offbank/$second',
        ),
        BigInt.from(44),
      );

      primary = Rpc({'available': '-1', 'frozen': '0'});
      await expectLater(state.refresh(), throwsFormatException);
      expect(state.hasError, isTrue);
      expect(state.value, BigInt.from(300));
      expect(
        await store.readOffbankBalance(
          id,
          '${testCitizenNetwork.genesisHash}/test-offbank/$first',
        ),
        BigInt.from(300),
      );
    });

    test('账户清理后迟到的节点结果不能回填状态或记录', () async {
      final id = testCitizenAccountId;
      final reply = Completer<Object?>();
      final started = Completer<void>();
      final balances = OffbankBalances(
        rpc: (_) => Rpc(reply.future, onCall: (_) => started.complete()),
      );
      final store = UserIsar.instance;
      await store.writeOffbankBalance(
        id,
        '${testCitizenNetwork.genesisHash}/test-offbank/$first',
        BigInt.one,
      );
      final state = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        offbankCid: 'test-offbank',
        origin: first,
      );
      await state.load();
      expect(state.value, BigInt.one);
      final refreshing = expectLater(state.refresh(), throwsStateError);
      await started.future;
      await balances.remove([id]);
      reply.complete({'available': '99', 'frozen': '0'});
      await refreshing;
      expect(state.value, isNull);
      expect(
        await store.readOffbankBalance(
          id,
          '${testCitizenNetwork.genesisHash}/test-offbank/$first',
        ),
        isNull,
      );
      expect(
        balances.state(
          network: testCitizenNetwork,
          accountId: id,
          offbankCid: 'test-offbank',
          origin: first,
        ),
        isNot(same(state)),
      );
    });
  });

  test('银行确认传输允许两种签名上限并拒绝越界及非规范十六进制', () async {
    for (final size in [136, 200, 5333, 5397]) {
      final approval = '0x${'ab' * size}';
      final rpc = Rpc({'nonce': 1, 'approval': approval});
      expect((await rpc.prepare('OFFBANK', null)).approval, approval);
    }
    for (final value in [
      for (final n in [135, 201, 5332, 5398]) '0x${'ab' * n}',
      '0x${'AB' * 136}', '0x1', '0x',
    ]) {
      await expectLater(Rpc({'nonce': 1, 'approval': value}).prepare('OFFBANK', null),
          throwsFormatException);
    }
  });
  test('准备提现必须返回原 nonce 和确认，不允许伪造序号或默认为 1', () async {
    for (final value in [null, 'invalid', 1.5, -1, 4294967296]) {
      await expectLater(
        Rpc({'nonce': value, 'approval': '0x${'ab' * 136}'}).prepare('OFFBANK', BigInt.one),
        throwsFormatException,
      );
    }
    final rpc = Rpc({
      'nonce': 0,
      'approval': '0x${'ab' * 136}',
    }, onCall: (args) => expect(args, ['OFFBANK', '100']));
    expect((await rpc.prepare('OFFBANK', BigInt.from(100))).nonce, 0);
    expect(rpc.calls, ['offbank_prepareWithdraw']);
    final close = Rpc({
      'nonce': 3,
      'approval': '0x${'ab' * 136}',
    }, onCall: (args) => expect(args, ['OFFBANK']));
    expect((await close.prepare('OFFBANK', null)).nonce, 3);
    expect(close.calls, ['offbank_prepareClose']);
  });
  test('余额与账户序号使用指定银行和钱包，保留 u128 及 u64 上界', () async {
    final max = (BigInt.one << 128) - BigInt.one;
    final end = (BigInt.one << 64) - BigInt.one;
    final responses = ['{"available":"$max","frozen":"0"}', '["1","$end"]'];
    final clients = <OffbankClient>[];
    final rpc = OffbankRpc(
      'https://offbank.example',
      client: () {
        final client = OffbankClient(
          Stream.value(
            '{"jsonrpc":"2.0","id":1,"result":${responses.removeAt(0)}}',
          ),
        );
        clients.add(client);
        return client;
      },
    );
    expect(await rpc.queryBalance('OFFBANK', testCitizenAccountId), max);
    expect(
      (await rpc.queryAccount('OFFBANK', testCitizenAccountId))?.withdrawal,
      end,
    );
    for (final client in clients) {
      expect(jsonDecode(client.sent.single)['params'], [
        'OFFBANK',
        testCitizenAccountId,
      ]);
    }
    await expectLater(
      Rpc({
        'available': (max + BigInt.one).toString(),
        'frozen': '0',
      }).queryBalance('OFFBANK', testCitizenAccountId),
      throwsFormatException,
    );
    await expectLater(
      Rpc([1, -1]).queryAccount('OFFBANK', testCitizenAccountId),
      throwsFormatException,
    );
  });

  test('授权挑战、签名取消及原单查询只使用本行 RPC', () async {
    final id = 'ab' * 32;
    final until = DateTime.now().millisecondsSinceEpoch + 240000;
    final challenge = Rpc({
      'challengeId': id,
      'validUntilMs': until,
    }, onCall: (args) => expect(args, ['OFFBANK', testCitizenAccountId, 33]));
    expect(await challenge.challenge('OFFBANK', testCitizenAccountId, 33), (
      id: id,
      deadline: until,
    ));
    expect(challenge.calls, ['offbank_challenge']);
    await expectLater(
      Rpc({
        'challengeId': id,
        'validUntilMs': 1,
      }).challenge('OFFBANK', testCitizenAccountId, 33),
      throwsFormatException,
    );
    final deferred = Rpc({'authorizationId': id, 'state': 'active', 'receipt': null});
    await deferred.authorize('OFFBANK', id, '0x00', '0x01', immediate: false);
    expect(deferred.calls, ['offbank_authorize']);
    await expectLater(
      deferred.authorize('OFFBANK', id, '0x00', '0x01', immediate: true),
      throwsFormatException,
    );
    final reader = Rpc(
      null,
      onCall: (args) => expect(args, [
        'OFFBANK',
        {'kind': 'payment', 'requestId': id},
      ]),
    );
    expect(await reader.receipt('OFFBANK', id), isNull);
    expect(reader.calls, ['offbank_receipt']);
  });

  test('费率只消费所属RPC的snake_case字段，不接受缺失或损坏数据', () async {
    for (final value in [
      {},
      {'rateBp': 10, 'minFeeFen': 1},
      {'rate_bp': -1, 'min_fee_fen': 1},
    ]) {
      await expectLater(
        Rpc(value).queryFeeRate('synthetic-offbank'),
        throwsFormatException,
      );
    }
  });
  test('原付款、原授权、授权列表及流水使用互斥查询对象', () async {
    final id = 'a1' * 32;
    final auth = Rpc(
      {'authorizationId': id, 'state': 'active', 'receipt': null},
      onCall: (p) => expect(p, [
        'OFFBANK',
        {'kind': 'authorization', 'authorizationId': id},
      ]),
    );
    expect((await auth.authorization('OFFBANK', id))?['receipt'], isNull);
    for (final list in [true, false]) {
      final rpc = Rpc(
        {'items': [], 'nextCursor': null},
        onCall: (p) => expect(p, [
          'OFFBANK',
          {
            'kind': list ? 'authorizations' : 'entries',
            if (list) 'state': 'all' else 'type': null,
            'cursor': null,
            'limit': 20,
          },
        ]),
      );
      expect((await rpc.page('OFFBANK', authorizations: list)).items, isEmpty);
      await expectLater(
        rpc.page('OFFBANK', authorizations: list, limit: 101),
        throwsFormatException,
      );
      expect(rpc.calls, ['offbank_receipt']);
    }
    await expectLater(
      Rpc({'requestId': '00' * 32}).receipt('OFFBANK', id),
      throwsFormatException,
    );
  });
  test('授权号与挑战用途不得混用，金额和序号禁止隐式转换', () async {
    final rpc = Rpc(null);
    await expectLater(
      rpc.challenge('OFFBANK', testCitizenAccountId, 34),
      throwsFormatException,
    );
    await expectLater(
      rpc.receipt('OFFBANK', '0x${'11' * 32}'),
      throwsFormatException,
    );
    expect(rpc.calls, isEmpty);
    for (final bad in [0, '01', 1.5, '-1']) {
      await expectLater(
        Rpc({
          'available': bad,
          'frozen': '0',
        }).queryBalance('OFFBANK', testCitizenAccountId),
        throwsFormatException,
      );
      await expectLater(
        Rpc([bad, '1']).queryAccount('OFFBANK', testCitizenAccountId),
        throwsFormatException,
      );
    }
  });
  test('资金请求保留登记的 HTTPS 主机与非默认端口', () async {
    final client = OffbankClient(Stream.value(
      '{"jsonrpc":"2.0","id":1,"result":null}',
    ));
    final rpc = OffbankRpc(
      'https://offbank.example:9443',
      client: () => client,
    );
    expect(await rpc.queryAccount('OFFBANK', testCitizenAccountId), isNull);
    expect(client.target, Uri.parse('https://offbank.example:9443/'));
    expect(client.sent, hasLength(1));
    expect(client.closed, isTrue);
  });

  test('银行登录和资金请求只接受 HTTPS 源站', () {
    final genesis = testCitizenNetwork.genesisHash;
    OffbankSession session(String origin) =>
        OffbankSession.forWallet(genesis, 'OFFBANK', testCitizenAccountId, origin);
    addTearDown(() => OffbankSession.clear(
      genesis: genesis, offbank: 'OFFBANK', wallet: testCitizenAccountId,
    ));
    for (final origin in ['https://offbank.example', 'https://offbank.example:9443']) {
      final rpc = OffbankRpc(origin, session: session(origin));
      expect(rpc.origin, origin);
      expect(rpc.session!.origin, origin);
    }
    for (final invalid in [
      'http://offbank.example',
      'ws://offbank.example',
      'wss://offbank.example',
      'https:',
      'https://offbank.example:0',
      'https://offbank.example:65536',
      'https://offbank.example/path',
      'https://user@offbank.example',
      'https://offbank.example?query',
      'https://offbank.example#fragment',
      'invalid',
    ]) {
      expect(() => OffbankRpc(invalid), throwsArgumentError);
      expect(() => session(invalid), throwsArgumentError);
    }
  });
  test('真实方法名和snake_case响应，规范整数不取默认值', () async {
    expect(await Rpc(null).queryAccount('offbank', testCitizenAccountId), isNull);
    expect(await Rpc({'rate_bp': 0, 'min_fee_fen': '1'}).queryFeeRate('offbank'), (
      rateBp: 0,
      minFeeFen: BigInt.one,
    ));
    final pay = Rpc({
      'requestId': 'ab' * 32,
    }, onCall: (args) => expect(args, ['0x01', '0x02']));
    expect((await pay.pay('0x01', '0x02'))['requestId'], 'ab' * 32);
    expect(pay.calls, ['offbank_pay']);
  });
  test('HTTPS传输请求及响应ID一致，成功和协议/远端/流失败均关闭连接', () async {
    for (final mode in [
      'ok',
      'id',
      'jsonrpc',
      'missing',
      'both',
      'error',
      'binary',
      'json',
      'stream',
    ]) {
      final response = <String, dynamic>{
        'jsonrpc': mode == 'jsonrpc' ? '1.0' : '2.0',
        'id': mode == 'id' ? 2 : 1,
        'result': ['3', '1'],
      };
      if (mode == 'missing') response.remove('result');
      if (mode == 'both' || mode == 'error') {
        response['error'] = {'code': -1, 'message': '合成远端错误'};
        if (mode == 'error') response.remove('result');
      }
      final client = OffbankClient(
        mode == 'stream'
            ? Stream.error(StateError('合成断流'))
            : Stream.value(
                mode == 'binary'
                    ? <int>[0]
                    : mode == 'json'
                    ? 'invalid'
                    : jsonEncode(response),
              ),
      );
      final rpc = OffbankRpc(
        'https://offbank.example',
        client: () => client,
      );
      if (mode == 'ok') {
        expect(
          (await rpc.queryAccount('OFFBANK', testCitizenAccountId))?.deposit,
          BigInt.from(3),
        );
      } else {
        await expectLater(
          rpc.queryAccount('OFFBANK', testCitizenAccountId),
          throwsA(anything),
        );
      }
      expect(client.closed, true);
      expect(jsonDecode(client.sent.single), {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'offbank_queryAccount',
        'params': ['OFFBANK', testCitizenAccountId],
      });
    }
  });
  test('连接失败原样传播，没有自动重试付款', () async {
    var calls = 0;
    final failure = StateError('合成连接失败');
    final rpc = OffbankRpc(
      'https://offbank.example',
      client: () => OffbankClient(const Stream.empty(), connect: () async {
        calls++;
        throw failure;
      }),
    );
    await expectLater(rpc.pay('0x01', '0x02'), throwsA(same(failure)));
    expect(calls, 1);
  });
  testWidgets('响应超时关闭本次连接，不自动重发', (tester) async {
    final frames = StreamController<dynamic>();
    final hanging = OffbankClient(frames.stream);
    final rpc = OffbankRpc(
      'https://offbank.example',
      client: () => hanging,
    );
    final result = expectLater(
      rpc.queryAccount('OFFBANK', testCitizenAccountId),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await result;
    expect(hanging.closed, true);
    expect(hanging.sent.length, 1);
    await frames.close();
  });
  testWidgets('连接超时后的迟到请求关闭，零付款请求', (tester) async {
    final connection = Completer<void>();
    final client = OffbankClient(const Stream.empty(), connect: () => connection.future);
    final rpc = OffbankRpc(
      'https://offbank.example',
      client: () => client,
    );
    final result = expectLater(
      rpc.queryAccount('OFFBANK', testCitizenAccountId),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await result;
    connection.complete();
    await tester.pump();
    expect(client.closed, true);
    expect(client.sent, isEmpty);
  });
}

void _registerFunds() {
  group('充值', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() => OffbankPrefs.debugSetForTest = null);
    const accountId =
        '0x0000000000000000000000000000000000000000000000000000000000000000';
    const offbankA = 'GD001-SCB01-000000001-2026';
    const offbankB = 'GD001-SCB01-000000002-2026';

    testWidgets('充值发现目标变化不跳转到其他银行且不请求签名', (tester) async {
      final core = (await tester.runAsync(() => openTestSdk()))!;
      const offbank = OffbankNodeEndpoint(
        cidNumber: offbankA,
        peerId: 'peer',
        rpcDomain: 'old.example',
        rpcPort: 443,
        registeredAt: 1,
        registeredBy: '',
      );
      final directory = _FundsDirectory((
        endpoint: const OffbankNodeEndpoint(
          cidNumber: offbankB,
          peerId: 'peer',
          rpcDomain: 'new.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
        title: '清算行 $offbankB',
      ));
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: core.sdk,
          child: TestLanguageApp(
            home: DepositPage(
              accountId: accountId,
              directory: directory,
              offbank: (endpoint: offbank, title: '清算行 $offbankA'),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '1.00');
      final callsBeforeConfirm = core.fixture.calls.length;
      await tester.tap(find.text('确认充值'));
      await tester.pumpAndSettle();
      expect(find.text('转入 清算行 $offbankA'), findsOneWidget);
      expect(find.text('清算行已变化，请重新确认'), findsOneWidget);
      expect(
        core.fixture.calls.skip(callsBeforeConfirm),
        isEmpty,
        reason: '清算行变化时不得请求 SDK 费用、交易准备或签名',
      );
    });
  });

  group('提现', () {
    useIsolatedIsar();
    setUp(() => SharedPreferences.setMockInitialValues({}));
    const accountId =
        '0x0404040404040404040404040404040404040404040404040404040404040404';

    testWidgets('提现前核对到新端点时切换余额并要求重新确认', (tester) async {
      const old = OffbankNodeEndpoint(
        cidNumber: 'test-offbank',
        peerId: 'peer',
        rpcDomain: 'old.example',
        rpcPort: 9944,
        registeredAt: 1,
        registeredBy: '',
      );
      const current = OffbankNodeEndpoint(
        cidNumber: 'test-offbank',
        peerId: 'peer',
        rpcDomain: 'current.example',
        rpcPort: 9944,
        registeredAt: 2,
        registeredBy: '',
      );
      final directory = _FundsDirectory((endpoint: current, title: '测试清算行'));
      await tester.runAsync(() async {
        for (final (node, cents) in [(old, 900), (current, 425)]) {
          await UserIsar.instance.writeOffbankBalance(
            accountId,
            '${testCitizenNetwork.genesisHash}/test-offbank/${node.origin}',
            BigInt.from(cents),
          );
          await OffbankBalances.instance
              .state(
                network: testCitizenNetwork,
                accountId: accountId,
                offbankCid: 'test-offbank',
                origin: node.origin,
              )
              .load();
        }
      });
      addTearDown(OffbankBalances.instance.invalidateAll);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: WithdrawPage(
              accountId: accountId,
              directory: directory,
              offbank: (endpoint: old, title: '测试清算行'),
            ),
          ),
        ),
      );
      expect(find.textContaining('¥9.00'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '1.00');
      await tester.tap(find.text('确认提现'));
      await tester.pumpAndSettle();
      expect(directory.accounts, [accountId]);
      expect(find.text('清算行已变化，请重新确认'), findsOneWidget);
      expect(find.textContaining('¥9.00'), findsNothing);
      expect(find.textContaining('¥4.25'), findsOneWidget);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
    });
  });
}

class _FundsDirectory extends OffbankDirectory {
  _FundsDirectory(this.binding);

  final OffbankBinding binding;
  final accounts = <String>[];

  @override
  Future<OffbankBinding?> current(String accountId, String offbankCid) async {
    accounts.add(accountId);
    return binding;
  }
}
