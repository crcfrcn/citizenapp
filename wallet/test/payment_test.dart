// 验证付款页面及意图编码金标。 / Verify the payment page and intention to code golden fixtures.

import 'package:citizen_wallet/offbank.dart'
    show OffbankDirectory, OffbankBinding, OffbankNodeEndpoint;
import 'package:citizen_system/scan.dart' show QrScanTransferResult;
import 'dart:async';
import 'package:citizen_system/sign.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_system/sdk.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_wallet/offbank_rpc.dart' show OffbankReceipt, OffbankRefusal, OffbankRpc, pendingPaymentKey;
import 'package:citizen_wallet/payment.dart'
    show OffbankPayPage, offbankFee, proceedOffbankPayment;
import '../../system/test/language.dart';
import 'package:flutter/material.dart' show AppBar, SizedBox, Builder, Navigator, MaterialPageRoute, TextButton, Text, Offset, Scaffold;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  test('按节点规则四舍五入至分并应用最低费用', () {
    expect(offbankFee(BigInt.from(1500), 10, BigInt.from(1)), BigInt.two);
    expect(offbankFee(BigInt.from(1499), 10, BigInt.from(1)), BigInt.one);
    expect(offbankFee(BigInt.one, 1, BigInt.from(3)), BigInt.from(3));
    expect(
      () => offbankFee(BigInt.one, 0, BigInt.from(1)),
      throwsFormatException,
    );
  });
  group('offbank_pay_page_test', _registerPayment);
  group('资金合同', _registerFunding);
}

// 验证付款发送后的未知状态及发送前取消不被误判成功。 / Verify that the unknown status after the payment is sent and the cancellation before sending is not misjudged successfully.

class Rpc extends OffbankRpc {
  Rpc(this.mode) : super('https://offbank.example:9944');
  final String mode;
  int submissions = 0;
  int signatures = 0;
  @override
  Future<dynamic> call(String method, List<dynamic> params) async {
    switch (method) {
      case 'offbank_queryFeeRate':
        return {'rate_bp': 10, 'min_fee_fen': '1'};
      case 'offbank_challenge':
        expect(params, ['OFFBANK', '0x${'01' * 32}', 35]);
        return {
          'challengeId': '11' * 32,
          'validUntilMs': DateTime.now().millisecondsSinceEpoch + 240000,
        };
      case 'offbank_pay':
        submissions++;
        if (mode == 'unavailable') throw const OffbankRefusal(-32036);
        if (mode == 'reserved') throw const OffbankRefusal(-32035);
        if (mode == 'transport') throw TimeoutException('中断');
        if (mode == 'rpcerror') throw StateError('结果未知');
        return {
          'requestId': mode == 'wrong' ? 'ff' * 32 : '11' * 32,
          if (mode != 'missing') 'receiptId': 'ab' * 32,
          'amount': mode == 'amount' ? '101' : '100',
          'fee': '1',
          'paidAtMs': 1700000000000,
          'settlement': mode == 'match' ? 'pending' : 'internal',
          if (mode == 'match') 'recipientCredited': true,
        };
      default:
        throw StateError('未配置清算方法');
    }
  }
}

class _PayerDirectory extends OffbankDirectory {
  _PayerDirectory() : super(network: testCitizenNetwork);

  @override
  Future<List<OffbankBinding>> opened(String accountId) async => [
    for (final cid in ['A', 'B'])
      (
        title: '付款行 $cid',
        endpoint: OffbankNodeEndpoint(
          cidNumber: cid,
          peerId: cid,
          rpcDomain: 'offbank.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
      ),
  ];
}

void _registerPayment() {
  var signFails = false;
  final harness = TestCitizenSdkHarness();
  final directory = OffbankDirectory(
    network: testCitizenNetwork,
    getRuntimeContext: TestSdkBoundary.offbankRuntimeContext,
    getFinalizedHead: () async => CitizenBlockRef(
      hash: '0x${'ab' * 32}',
      number: BigInt.from(50),
      finality: CitizenBlockFinality.finalized,
    ),
    getStorage: (block, key) async {
      final runtime=await TestSdkBoundary.offbankRuntimeContext(block);
      final epochKey=runtime.storageKey('Offbank','RegistrationId');
      if (key.length>=epochKey.length &&
          List.generate(epochKey.length,(i)=>key[i]==epochKey[i]).every((same)=>same)) {
        return Uint8List.fromList(List.filled(32,4));
      }
      if (key.length >= 32 &&
          [1, 2].any((n) => key.skip(key.length - 32).every((b) => b == n))) {
        return Uint8List(16);
      }
      List<int> text(String value) => [
        utf8.encode(value).length << 2,
        ...utf8.encode(value),
      ];
      return Uint8List.fromList([
        ...text('peer'),
        ...text('offbank.example'),
        216,
        38,
        1,
        0,
        0,
        0,
        ...List.filled(32, 3),
      ]);
    },
  );
  setUp(
    () {
      signFails = false;
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
    },
  ); // SDK纯编码仍走真实Core，不在App复制签名或SCALE算法。 / The pure coding of SDK still follows the real Core, and does not copy the signature or SCALE algorithm in the App.
  final address = citizenCc58FromAccountIdBytes(
    testCitizenNetwork,
    List.filled(32, 2),
  );
  final wallet = CitizenWalletStateAccount(
    signMode: CitizenWalletSignMode.hot,
    walletIndex: 0,
    accountIndex: 0,
    name: '合成账户',
    cc58Address: citizenCc58FromAccountIdBytes(testCitizenNetwork, List.filled(32, 1)),
    accountId: '0x${'01' * 32}',
    createdAtMillis: BigInt.zero,
    isDefault: true,
  );
  testWidgets('收款行 C 不限制付款行 A、B，取消选行不进入签名', (tester) async {
    await tester.pumpWidget(
      Provider<OffbankDirectory>.value(
        value: _PayerDirectory(),
        child: TestLanguageApp(
          home: Scaffold(body: Builder(
            builder: (context) => TextButton(
              onPressed: () => proceedOffbankPayment(
                context: context,
                wallet: wallet,
                result: QrScanTransferResult(
                  toAddress: address,
                  offbank: 'C',
                  amount: '1.00',
                  symbol: 'GMB',
                ),
              ),
              child: const Text('扫码'),
            ),
          )),
        ),
      ),
    );
    await tester.tap(find.text('扫码'));
    await tester.pumpAndSettle();
    expect(find.text('付款行 A'), findsOneWidget);
    expect(find.text('付款行 B'), findsOneWidget);
    expect(find.text('付款行 C'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(OffbankPayPage), findsNothing);
  });

  Future<void> open(WidgetTester tester, Rpc rpc, {String target = 'OFFBANK'}) async {
    final page = OffbankPayPage(
      wallet: wallet,
      toAddress: address,
      payerOffbankCidNumber: 'OFFBANK',
      recipientOffbankCidNumber: target,
      offbankOrigin: rpc.origin,
      initialAmountYuan: '1',
      nodeRpc: rpc,
      directory: directory,
      payloadSigner: (id, deadline, recipient, amount, fee) async {
        if (signFails) throw StateError('合成签名取消');
        rpc.signatures++;
        expect(id, '11' * 32);
        expect(amount, BigInt.from(100));
        expect(fee, BigInt.one);
        return {'payload': '0x01', 'signature': '0x02'};
      },
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: harness.sdk,
          child: TestLanguageApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.push<String>(
                    context, MaterialPageRoute(builder: (_) => page),
                  ),
                  child: const Text('进入付款'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入付款'));
    await tester.pumpAndSettle();
    expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
    expect(find.text('收款账户'), findsOneWidget);
    expect(find.text(address), findsOneWidget);
    expect(find.text(wallet.cc58Address), findsOneWidget);
    expect(find.text('付款账户'), findsOneWidget);
    expect(find.text('清算行身份CID号'), findsOneWidget);
    expect(find.text('收款清算行身份CID号'), findsOneWidget);
    expect(find.text('预计手续费'), findsOneWidget);
    expect(find.text('确认并签名付款'), findsOneWidget);
    await tester.ensureVisible(find.text('确认并签名付款'));
    await tester.tap(find.text('确认并签名付款'));
    await tester.pumpAndSettle();
  }

  testWidgets('跨行已记账保留回执，相同挑战再次出现时不签名、不扣款', (tester) async {
    final rpc = Rpc('match');
    await open(tester, rpc, target: 'OTHER');
    final prefs = await SharedPreferences.getInstance();
    final genesis = testCitizenNetwork.genesisHash;
    final receipt = OffbankReceipt(genesis, 'OFFBANK', wallet.accountId, '11' * 32);
    expect(prefs.containsKey(pendingPaymentKey(genesis, 'OFFBANK', wallet.accountId)), isFalse);
    expect(receipt.read(prefs)?['receiptId'], 'ab' * 32);
    expect(receipt.read(prefs)?['settlement'], 'pending');
    expect(rpc.submissions, 1);
    await tester.tap(find.text('进入付款'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('确认并签名付款'));
    await tester.tap(find.text('确认并签名付款'));
    await tester.pumpAndSettle();
    expect(find.textContaining('该请求已记账'), findsOneWidget);
    expect(rpc.signatures, 1);
    expect(rpc.submissions, 1);
  });

  testWidgets('首次付款返回 -32036 仅解除本笔阻塞，重新进入可手动付款', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'pay:${testCitizenNetwork.genesisHash}:OFFBANK:${wallet.accountId}';
    final other = 'pay:${testCitizenNetwork.genesisHash}:B:${wallet.accountId}';
    await prefs.setString(other, 'other');
    final rpc = Rpc('unavailable');
    await open(tester, rpc, target: 'OTHER');
    expect(rpc.submissions, 1);
    expect(find.text('跨行服务暂不可用，本笔付款未受理'), findsOneWidget);
    expect(find.text('查询原付款'), findsNothing);
    expect(prefs.containsKey(key), isFalse);
    expect(prefs.getString(other), 'other');
    await tester.pumpWidget(const SizedBox.shrink());
    final next = Rpc('reserved');
    await open(tester, next, target: 'OTHER');
    expect(next.submissions, 1);
    expect(find.text('查询原付款'), findsOneWidget);
    expect(find.text('确认并签名付款'), findsNothing);
    expect(jsonDecode(prefs.getString(key)!)['requestId'], '11' * 32);
    expect(prefs.getString(other), 'other');
  });

  testWidgets('跨行只向付款行提交一次，未知时保留原收款行和钱包', (tester) async {
    final rpc = Rpc('transport');
    await open(tester, rpc, target: 'OTHER');
    expect(rpc.submissions, 1);
    final prefs = await SharedPreferences.getInstance();
    final key = 'pay:${testCitizenNetwork.genesisHash}:OFFBANK:${wallet.accountId}';
    final row = jsonDecode(prefs.getString(key)!) as Map;
    expect(row['recipientOffbank'], 'OTHER');
    expect(row['recipient'], '0x${'02' * 32}');
    expect(row['requestId'], '11' * 32);
    expect(find.text('查询原付款'), findsOneWidget);
    expect(find.text('确认并签名付款'), findsNothing);
  });

  testWidgets('跨行拒绝同行回执', (tester) async {
    final rpc = Rpc('internal');
    await open(tester, rpc, target: 'OTHER');
    expect(rpc.submissions, 1);
    expect(find.text('查询原付款'), findsOneWidget);
  });

  for (final mode in [
    'match',
    'wrong',
    'missing',
    'amount',
    'transport',
    'rpcerror',
  ]) {
    testWidgets('付款发送后$mode均不能假报成功或允许再次付款', (tester) async {
      final rpc = Rpc(mode);
      await open(tester, rpc);
      expect(rpc.submissions, 1);
      expect(find.text('付款结果未核实，请勿重复付款。请核对本笔交易记录。'), findsOneWidget);
      expect(find.text('查询原付款'), findsOneWidget);
      expect(find.textContaining('支付已受理'), findsNothing);
      expect(find.text('确认并签名付款'), findsNothing);
      await tester.pumpAndSettle();
      expect(rpc.submissions, 1);
    });
  }
  testWidgets('发送前签名取消属于未提交失败，不伪造已发送', (tester) async {
    final rpc = Rpc('match');
    signFails = true;
    await open(tester, rpc);
    expect(rpc.submissions, 0);
    expect(find.textContaining('提交失败'), findsOneWidget);
    expect(find.textContaining('付款结果未核实'), findsNothing);
  });
}

void _registerFunding() {
  test('资金回执严格校验请求号、字段集合、金额和结算状态', () {
    final id = 'ab' * 32;
    final charge = <String, dynamic>{
      'receiptId': 'cd' * 32,
      'requestId': id,
      'amount': '100',
      'fee': '1',
      'paidAtMs': 1700000000000,
      'settlement': 'internal',
    };
    void check(Map<String, dynamic> r, {bool same = true}) =>
        checkOffbankCharge(r, id, BigInt.from(100), BigInt.one, sameOffbank: same);
    check(charge);
    check({...charge, 'settlement': 'pending'}, same: false);
    check({...charge, 'settlement': 'settled'}, same: false);
    for (final bad in [
      {'requestId': 'invalid'},
      {'receiptId': '0x$id'},
      {'unknown': id},
      {'fee': '2'},
      {'amount': '0100'},
      {'settlement': 'pending'},
      {'paidAtMs': 0},
    ]) {
      expect(() => check({...charge, ...bad}), throwsFormatException);
    }
  });
  test('银行登录原文严格绑定当前网络、钱包、银行、编号和截止时间', () {
    final id = 'ab' * 32, wallet = '0x${'a1' * 32}', genesis = '0x${'11' * 32}';
    const offbank = 'GD001-SFGF3-665544817-2026';
    final system = 'offbank/$genesis/$offbank';
    final doc = CitizenQrDocument(
      kind: CitizenQrKind.signRequest,
      canonicalText: '',
      action: 1,
      requestId: id,
      signerAccountId: wallet,
      expiresAt: 1896048300,
      reviewPayload: Uint8List.fromList(utf8.encode(system)),
    );
    expect(
      utf8.decode(
        offbankLoginMessage(doc, genesis, offbank, wallet, id, 1896048300000),
      ),
      'QR_V1|2|$id|$system|1896048300|${wallet.substring(2)}',
    );
    expect(
      () => offbankLoginMessage(doc, genesis, 'wrong', wallet, id, 1896048300000),
      throwsFormatException,
    );
    expect(
      () => offbankLoginMessage(doc, genesis, offbank, wallet, id, 1896048300001),
      throwsFormatException,
    );
    expect(
      () => offbankLoginMessage(
        doc,
        genesis,
        offbank,
        wallet,
        'aa' * 32,
        1896048300000,
      ),
      throwsFormatException,
    );
  });
}
