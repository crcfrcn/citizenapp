// 验证清算RPC及连接生命周期。 / Verify the liquidation RPC and connect the lifecycle.

import 'package:citizen_wallet/bank.dart'
    show
        ClearingBankBinding,
        ClearingBankDirectory,
        ClearingBankNodeEndpoint,
        ClearingBankPrefs;
import '../../system/test/language.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:citizen_wallet/clearing.dart'
    show
        ClearingBalances,
        ClearingBalanceSubscription,
        DepositPage,
        OffchainClearingBankRpc,
        WithdrawPage;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart';
import '../../system/test/sdk.dart'
    show openTestSdk, testCitizenNetwork, testCitizenAccountId;
import '../../storage/test/database.dart';
import 'package:flutter_test/flutter_test.dart';

// 验证清算 RPC 并发、账户清理、nonce 和费率，以及付款 ACK 的格式和交易标识。

class Rpc extends OffchainClearingBankRpc {
  Rpc(this.value, {this.onCall}) : super('wss://clearing.example');
  final Object? value;
  final void Function(List<dynamic>)? onCall;
  final calls = <String>[];
  @override
  Future<dynamic> call(String method, List<dynamic> params) async {
    calls.add(method);
    onCall?.call(params);
    return value;
  }
}

class Socket extends Stream<dynamic> implements WebSocket {
  Socket(this.frames);
  final Stream<dynamic> frames;
  final sent = <String>[];
  bool closed = false;
  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => frames.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  void add(dynamic value) {
    sent.add(value as String);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnimplementedError('未配置WebSocket能力');
}

void main() {
  group('零钱包充值与提现', _registerFunds);
  group('App 清算余额', () {
    useIsolatedIsar();
    const first = 'wss://clearing.example';
    const second = 'wss://other.example';

    test('零钱包刷新只应用当前账户的绑定，旧查询返回后不订阅余额', () async {
      final subscription = ClearingBalanceSubscription();
      addTearDown(subscription.dispose);
      final old = Completer<ClearingBankBinding?>();
      final stale = subscription.refresh(
        accountId: testCitizenAccountId,
        readBinding: (_) => old.future,
        readNetwork: () => fail('旧绑定不能订阅节点余额'),
        forceRefresh: false,
      );
      expect(subscription.loading, isTrue);
      subscription.reset();
      final current = await subscription.refresh(
        accountId: '0x${'22' * 32}',
        readBinding: (_) async => null,
        readNetwork: () => fail('未绑定账户不能订阅节点余额'),
        forceRefresh: true,
      );
      expect(current, isTrue);
      old.complete((
        endpoint: const ClearingBankNodeEndpoint(
          cidNumber: 'test-bank',
          peerId: 'peer',
          rpcDomain: 'old.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
        title: '旧清算行',
      ));
      expect(await stale, isFalse);
      expect(subscription.loading, isFalse);
      expect(subscription.loaded, isTrue);
      expect(subscription.failed, isFalse);
      expect(subscription.binding, isNull);
      expect(subscription.balance, isNull);
    });

    test('提现加入磁盘读取时仍合并成一次节点查询，端点和失败值隔离', () async {
      final id = testCitizenAccountId;
      final store = UserIsar.instance;
      await store.writeClearingBalance(id, first, BigInt.one);
      final other = Rpc(44);
      final ok = Rpc(
        '300',
        onCall: (args) =>
            expect(args, [citizenCc58FromAccountId(testCitizenNetwork, id)]),
      );
      var primary = ok;
      final balances = ClearingBalances(
        rpc: (url) => url == first ? primary : other,
      );
      final state = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        wssUrl: first,
      );
      expect(
        balances.state(
          network: testCitizenNetwork,
          accountId: id,
          wssUrl: first,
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
      expect(ok.calls, ['offchain_queryBalance']);
      expect(state.value, BigInt.from(300));

      final separate = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        wssUrl: second,
      );
      expect(await separate.refresh(), BigInt.from(44));
      expect(await store.readClearingBalance(id, first), BigInt.from(300));
      expect(await store.readClearingBalance(id, second), BigInt.from(44));

      primary = Rpc('-1');
      await expectLater(state.refresh(), throwsFormatException);
      expect(state.hasError, isTrue);
      expect(state.value, BigInt.from(300));
      expect(await store.readClearingBalance(id, first), BigInt.from(300));
    });

    test('账户清理后迟到的节点结果不能回填状态或记录', () async {
      final id = testCitizenAccountId;
      final reply = Completer<Object?>();
      final started = Completer<void>();
      final balances = ClearingBalances(
        rpc: (_) => Rpc(reply.future, onCall: (_) => started.complete()),
      );
      final store = UserIsar.instance;
      await store.writeClearingBalance(id, first, BigInt.one);
      final state = balances.state(
        network: testCitizenNetwork,
        accountId: id,
        wssUrl: first,
      );
      await state.load();
      expect(state.value, BigInt.one);
      final refreshing = expectLater(state.refresh(), throwsStateError);
      await started.future;
      await balances.remove([id]);
      reply.complete(99);
      await refreshing;
      expect(state.value, isNull);
      expect(await store.readClearingBalance(id, first), isNull);
      expect(
        balances.state(
          network: testCitizenNetwork,
          accountId: id,
          wssUrl: first,
        ),
        isNot(same(state)),
      );
    });
  });

  test('RPC拒绝缺失、非整数和负nonce，不用默认1冒充真实响应', () async {
    for (final value in [null, 'invalid', 1.5, -1]) {
      await expectLater(
        Rpc(value).queryNextNonce('synthetic-account'),
        throwsFormatException,
      );
    }
  });
  test('费率只消费所属RPC的snake_case字段，不接受缺失或损坏数据', () async {
    for (final value in [
      {},
      {'rateBp': 10, 'minFeeFen': 1},
      {'rate_bp': -1, 'min_fee_fen': 1},
    ]) {
      await expectLater(
        Rpc(value).queryFeeRate('synthetic-bank'),
        throwsFormatException,
      );
    }
  });
  test('付款ACK缺少签名或接受时间必须拒绝', () async {
    await expectLater(
      Rpc({'tx_id': '0x${'01' * 32}'}).submitPayment(
        expectedTxId: '0x${'01' * 32}',
        intentHex: '0x00',
        payerSigHex: '0x00',
      ),
      throwsFormatException,
    );
  });
  test('别笔有效ACK不能冒充本笔付款，坏本地标识在发送前拒绝', () async {
    final rpc = Rpc({
      'tx_id': '0x${'02' * 32}',
      'l2_ack_sig': '0x${'03' * 64}',
      'accepted_at': 10,
    });
    await expectLater(
      rpc.submitPayment(
        expectedTxId: '0x${'01' * 32}',
        intentHex: '0x00',
        payerSigHex: '0x00',
      ),
      throwsFormatException,
    );
    final unsent = Rpc(null);
    await expectLater(
      unsent.submitPayment(
        expectedTxId: 'bad',
        intentHex: '0x00',
        payerSigHex: '0x00',
      ),
      throwsArgumentError,
    );
    expect(unsent.calls, isEmpty);
  });
  test('构造时拒绝明文或无效清算端点', () {
    for (final url in [
      'ws://clearing.example',
      'https://clearing.example',
      'wss:',
      'invalid',
    ]) {
      expect(() => OffchainClearingBankRpc(url), throwsArgumentError);
    }
  });
  test('真实方法名和snake_case响应，规范整数不取默认值', () async {
    expect(await Rpc(3).queryNextNonce('account'), 3);
    expect(await Rpc('0').queryPendingCount(), 0);
    expect(await Rpc(null).queryUserBank('account'), null);
    expect(await Rpc({'rate_bp': 0, 'min_fee_fen': '1'}).queryFeeRate('bank'), (
      rateBp: 0,
      minFeeFen: 1,
    ));
    final receipt =
        await Rpc({
          'tx_id': '0x${'01' * 32}',
          'l2_ack_sig': '0x${'02' * 64}',
          'accepted_at': 10,
        }).submitPayment(
          expectedTxId: '0x${'01' * 32}',
          intentHex: '0x00',
          payerSigHex: '0x00',
        );
    expect(receipt.acceptedAt, 10);
  });
  test('WSS传输请求及响应ID一致，成功和协议/远端/流失败均关闭连接', () async {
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
        'result': 3,
      };
      if (mode == 'missing') response.remove('result');
      if (mode == 'both' || mode == 'error') {
        response['error'] = {'code': -1, 'message': '合成远端错误'};
        if (mode == 'error') response.remove('result');
      }
      final socket = Socket(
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
      final rpc = OffchainClearingBankRpc(
        'wss://clearing.example',
        connect: (url) async {
          expect(url, 'wss://clearing.example');
          return socket;
        },
      );
      if (mode == 'ok') {
        expect(await rpc.queryNextNonce('account'), 3);
      } else {
        await expectLater(rpc.queryNextNonce('account'), throwsA(anything));
      }
      expect(socket.closed, true);
      expect(jsonDecode(socket.sent.single), {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'offchain_queryNextNonce',
        'params': ['account'],
      });
    }
  });
  test('连接失败原样传播，没有自动重试付款', () async {
    var calls = 0;
    final failure = StateError('合成连接失败');
    final rpc = OffchainClearingBankRpc(
      'wss://clearing.example',
      connect: (_) async {
        calls++;
        throw failure;
      },
    );
    await expectLater(
      rpc.submitPayment(
        expectedTxId: '0x${'01' * 32}',
        intentHex: '0x00',
        payerSigHex: '0x00',
      ),
      throwsA(same(failure)),
    );
    expect(calls, 1);
  });
  testWidgets('响应超时关闭本次连接，不自动重发', (tester) async {
    final frames = StreamController<dynamic>();
    final hanging = Socket(frames.stream);
    final rpc = OffchainClearingBankRpc(
      'wss://clearing.example',
      connect: (_) async => hanging,
    );
    final result = expectLater(
      rpc.queryPendingCount(),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await result;
    expect(hanging.closed, true);
    expect(hanging.sent.length, 1);
    await frames.close();
  });
  testWidgets('连接超时后的迟到socket关闭，零付款请求', (tester) async {
    final connection = Completer<WebSocket>(),
        socket = Socket(const Stream.empty());
    final rpc = OffchainClearingBankRpc(
      'wss://clearing.example',
      connect: (_) => connection.future,
    );
    final result = expectLater(
      rpc.queryPendingCount(),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await result;
    connection.complete(socket);
    await tester.pump();
    expect(socket.closed, true);
    expect(socket.sent, isEmpty);
  });
}

void _registerFunds() {
  group('充值', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() => ClearingBankPrefs.debugSetForTest = null);
    const accountId =
        '0x0000000000000000000000000000000000000000000000000000000000000000';
    const bankA = 'GD001-SCB01-000000001-2026';
    const bankB = 'GD001-SCB01-000000002-2026';

    testWidgets('充值确认前发现目标变化，先更新展示且不请求签名', (tester) async {
      final core = (await tester.runAsync(() => openTestSdk()))!;
      const bank = ClearingBankNodeEndpoint(
        cidNumber: bankA,
        peerId: 'peer',
        rpcDomain: 'old.example',
        rpcPort: 443,
        registeredAt: 1,
        registeredBy: '',
      );
      final directory = _FundsDirectory((
        endpoint: const ClearingBankNodeEndpoint(
          cidNumber: bankB,
          peerId: 'peer',
          rpcDomain: 'new.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
        title: '清算行 $bankB',
      ));
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: core.sdk,
          child: TestLanguageApp(
            home: DepositPage(
              accountId: accountId,
              directory: directory,
              bank: (endpoint: bank, title: '清算行 $bankA'),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '1.00');
      final callsBeforeConfirm = core.fixture.calls.length;
      await tester.tap(find.text('确认充值'));
      await tester.pumpAndSettle();
      expect(find.text('转入 清算行 $bankB'), findsOneWidget);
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
      const old = ClearingBankNodeEndpoint(
        cidNumber: 'test-bank',
        peerId: 'peer',
        rpcDomain: 'old.example',
        rpcPort: 9944,
        registeredAt: 1,
        registeredBy: '',
      );
      const current = ClearingBankNodeEndpoint(
        cidNumber: 'test-bank',
        peerId: 'peer',
        rpcDomain: 'current.example',
        rpcPort: 9944,
        registeredAt: 2,
        registeredBy: '',
      );
      final directory = _FundsDirectory((endpoint: current, title: '测试清算行'));
      await tester.runAsync(() async {
        for (final (node, cents) in [(old, 900), (current, 425)]) {
          await UserIsar.instance.writeClearingBalance(
            accountId,
            node.wssUrl,
            BigInt.from(cents),
          );
          await ClearingBalances.instance
              .state(
                network: testCitizenNetwork,
                accountId: accountId,
                wssUrl: node.wssUrl,
              )
              .load();
        }
      });
      addTearDown(ClearingBalances.instance.invalidateAll);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: WithdrawPage(
              accountId: accountId,
              directory: directory,
              bank: (endpoint: old, title: '测试清算行'),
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

class _FundsDirectory extends ClearingBankDirectory {
  _FundsDirectory(this.binding);

  final ClearingBankBinding binding;
  final accounts = <String>[];

  @override
  Future<ClearingBankBinding?> fetchUserBank(String accountId) async {
    accounts.add(accountId);
    return binding;
  }
}
