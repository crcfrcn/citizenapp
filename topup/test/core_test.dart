import '../../system/test/sdk.dart' show testCitizenNetwork;
// 验证模型、接口、付款校验及链接策略。 / Verify the model, interface, payment verification and link strategy.

import '../../system/test/fixture.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import '../../system/test/language.dart';
import 'package:provider/provider.dart';
import 'package:citizen_topup/page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/web.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart'
    show CitizenNetwork, CitizenSdkErrorCode;

class RecoveryUpdates extends TopupUpdates {
  final attempts = <TopupRecord>[];
  Completer<void>? pending;

  @override
  Future<void> recoverPayment(TopupRecord original) {
    attempts.add(original);
    return (pending = Completer<void>()).future;
  }
}

// 验证精确充值报价、固定配置指纹及六条币轨的单轮验款。 / Verify the accurate recharge quotation, fixed configuration fingerprints and single-round verification of six currency tracks.

TopupPayment payment(TopupNetwork network, {String? token}) =>
    TopupPayment.signed(
      TopupDraft.create(
        TopupSelection(
          token: token ?? 'USDT',
          package: TopupConfig.local().packageById('pkg_10'),
          network: network,
        ),
        '0x${'04' * 32}',
      ),
      '0x${'01' * 64}',
      now: 1000000,
    );
Map<String, dynamic> evmFacts(
  TopupPayment p,
  String payer,
  String tx, {
  required String input,
  String timestamp = '0x3e8',
}) {
  final hash = '0x${'07' * 32}';
  final amount = BigInt.parse(p.payAmount).toRadixString(16).padLeft(64, '0');
  return {
    'transaction': {
      'hash': tx,
      'from': payer,
      'to': p.asset,
      'value': '0x0',
      'input': input,
      'blockHash': hash,
      'blockNumber': '0xa',
      'transactionIndex': '0x0',
    },
    'receipt': {
      'transactionHash': tx,
      'status': '0x1',
      'blockNumber': '0xa',
      'blockHash': hash,
      'transactionIndex': '0x0',
      'logs': [
        {
          'address': p.asset,
          'removed': false,
          'topics': [
            '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef',
            '0x${payer.substring(2).padLeft(64, '0')}',
            '0x${p.recvAddress.substring(2).padLeft(64, '0')}',
          ],
          'data': '0x$amount',
          'transactionHash': tx,
          'blockHash': hash,
          'blockNumber': '0xa',
          'transactionIndex': '0x0',
          'logIndex': '0x0',
        },
      ],
    },
    'block': {
      'hash': hash,
      'number': '0xa',
      'timestamp': timestamp,
      'transactions': [tx],
    },
    'head': {'hash': hash, 'number': '0xb'},
  };
}

void main() {
  _documentTests();
  test('输入只接受最低1000及1000整数倍，u64边界精确且禁止浮点写法', () {
    for (final input in [
      '1000',
      '1000.00',
      '2000',
      '10000',
      '184467440737095000',
    ]) {
      final q = TopupPackage.input(input);
      expect(TopupConfig.local().packageById(q.packageId).coinFen, q.coinFen);
    }
    for (final input in [
      '',
      '999',
      '1100',
      '1500',
      '1000.01',
      '-1000',
      '1e3',
      'NaN',
      '1000.0',
      '184467440737096000',
    ]) {
      expect(() => TopupPackage.input(input), throwsFormatException);
    }
    for (final id in [
      'pkg_0',
      'pkg_01',
      'pkg_-1',
      'pkg_1.1',
      'pkg_184467440737096',
    ]) {
      expect(() => TopupConfig.local().packageById(id), throwsFormatException);
    }
  });

  test('失败日志仅保留新流程固定阶段，旧意图/授权及异常正文零输出', () {
    final lines = <String>[];
    runZoned(
      () {
        expect(AppLog.topupFailure('create_order', 'other'), true);
        expect(AppLog.topupFailure('submitted', 'user_rejected'), true);
        expect(AppLog.topupFailure('submitted', 'payment_failed'), true);
        expect(
          AppLog.topupFailure(
            'submitted',
            'wallet_unauthorized',
            rpcCode: 4100,
          ),
          true,
        );
        expect(
          AppLog.topupFailure('submitted', 'other', rpcCode: -32602),
          true,
        );
        expect(
          AppLog.topupFailure('submitted', 'other', detail: 'wallet_timeout'),
          true,
        );
        expect(
          AppLog.topupFailure('submitted', 'other', rpcCode: 12345678),
          false,
        );
        expect(
          AppLog.topupFailure(
            'submitted',
            'other',
            detail: 'synthetic-private',
          ),
          false,
        );
        for (final step in ['intent', 'authorization', 'synthetic-private']) {
          expect(AppLog.topupFailure(step, 'other'), false);
        }
        expect(AppLog.topupFailure('submitted', 'synthetic-private'), false);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => lines.add(line),
      ),
    );
    expect(lines.length, 6);
    expect(lines.join(), isNot(contains('synthetic-private')));
  });
  test('配置指纹逐字匹配服务端公开8行规范，JSON/显示顺序不影响结果', () {
    final fixture =
        jsonDecode(
              fixtureFile('citizen_topup', 'contract.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    final config = fixture['config'] as Map<String, dynamic>;
    final value = TopupConfig.fromJson(config);
    expect(value.hash, config['config_hash']);
    expect(value.fingerprint.split('\n')[2], 'genesis_hash=${TopupConfig.genesis}');
    final old = {...config, 'chain_genesis_hash': TopupConfig.genesis};
    for (final invalid in [
      old,
      {...old}..remove('genesis_hash'),
      {...config, 'genesis_hash': '0x${'01' * 32}'},
      {...config, 'config_hash': '00' * 32},
      {...config, 'service_origin': 'https://example.org'},
    ]) {
      expect(() => TopupConfig.fromJson(invalid), throwsFormatException);
    }
    final draft = TopupDraft.create(
      TopupSelection(token: 'USDC', package: value.packageById('pkg_10'),
          network: TopupNetwork.ethereum),
      '0x${'04' * 32}',
    );
    expect(draft.signText.split('\n'), hasLength(14));
    expect(draft.signText.split('\n')[2], 'genesis_hash=${TopupConfig.genesis}');
    final local = TopupConfig.local();
    for (final pack in [
      value.packageById('pkg_1'),
      value.packageById('pkg_2'),
      value.packageById('pkg_10'),
      value.packageById('pkg_1000'),
    ]) {
      expect(local.packageById(pack.packageId).payments, pack.payments);
    }
    expect(value.fingerprint.split('\n').length, 9);
    expect(value.fingerprint.endsWith('\n'), true);
    final reordered = TopupConfig(
      ready: false,
      rails: value.rails.reversed.toList(),
    );
    expect(reordered.hash, value.hash);
  });
  test('以太坊两条币轨支持整数报价，资金字段篡改拒绝', () {
    final catalog = TopupConfig.local();
    expect(catalog.rails.length, 2);
    expect(catalog.packageById('pkg_1').coinFen, '100000');
    for (final rail in catalog.rails) {
      for (final pack in [
        catalog.packageById('pkg_1'),
        catalog.packageById('pkg_2'),
        catalog.packageById('pkg_10'),
        catalog.packageById('pkg_1000'),
      ]) {
        final p = TopupPayment.signed(
          TopupDraft.create(
            TopupSelection(
              token: rail.token,
              package: pack,
              network: rail.network,
            ),
            '0x${'04' * 32}',
          ),
          '0x${'01' * 64}',
          now: 1000000,
        );
        p.validateCatalog(catalog);
        expect(TopupPayment.fromJson(p.toJson()).toJson(), p.toJson());
        for (final field in ['pay_amount', 'coin_fen']) {
          final j = Map<String, dynamic>.from(p.toJson())..[field] = '1';
          expect(
            () => TopupPayment.fromJson(j).validateCatalog(catalog),
            throwsFormatException,
          );
        }
      }
    }
  });
  test('签后身份由摘要派生，无服务端意图，钱包必须在闭集', () {
    final p = payment(TopupNetwork.ethereum),
        q = payment(TopupNetwork.ethereum);
    expect(p.orderId, isNot(q.orderId));
    final record = TopupRecord.signed(
      TopupDraft.create(
        TopupSelection.fromPayment(p, TopupConfig.local()),
        p.accountId,
      ),
      TopupWallet.id,
      '0x${'01' * 64}',
      now: 1000000,
    );
    expect(record.progress, TopupProgress.pending);
    expect(record.toJson().containsKey('intent'), false);
    expect(() => record.request(), throwsStateError);
    expect(
      () => TopupRecord.signed(
        TopupDraft.create(
          TopupSelection.fromPayment(p, TopupConfig.local()),
          p.accountId,
        ),
        'outside',
        '0x${'01' * 64}',
      ),
      throwsFormatException,
    );
  });
  for (final network in TopupNetwork.values) {
    test('${network.wire}一轮成功准确6次RPC，不读取服务端或公民链', () async {
      final p = payment(network);
      final payer = '0x${'01' * 20}',
          tx = '0x${'02' * 32}',
          binding = '0b' * 32;
      const amount = '989680';
      final input =
          '0xa9059cbb${'0' * 24}${p.recvAddress.substring(2)}'
          '${amount.padLeft(64, '0')}$binding';
      expect(erc20Transaction(p, binding), {
        'to': p.asset,
        'value': '0x0',
        'chainId': '0x${network.evmId.toRadixString(16)}',
        'data': input,
      });
      expect(input.length, 202);
      final facts = evmFacts(p, payer, tx, input: input);
      final calls = <String>[];
      final proof = await verifyErc20Payment(
        p,
        payer,
        tx,
        (method, params) async {
          calls.add(method);
          return switch (method) {
            'eth_chainId' => '0x${network.evmId.toRadixString(16)}',
            'eth_getTransactionReceipt' => facts['receipt'],
            'eth_getTransactionByHash' => facts['transaction'],
            _ => params.first == 'finalized' ? facts['head'] : facts['block'],
          };
        },
        now: 1000000,
        binding: binding,
      );
      expect(proof.matches(p, payer, tx), true);
      expect(proof.toJson(), {
        'binding_hash': binding,
        'network': network.wire,
        'payment_txid': tx,
        'payer_address': payer,
        'asset': p.asset,
        'recv_address': p.recvAddress,
        'pay_amount': p.payAmount,
        'block_hash': '0x${'07' * 32}',
        'block_number': 10,
        'block_at': 1000000,
        'transfer_index': 0,
        'checked_at': 1000000,
        'finalized': true,
        'succeeded': true,
      });
      expect(calls, [
        'eth_chainId',
        'eth_getTransactionReceipt',
        'eth_getTransactionByHash',
        'eth_getBlockByNumber',
        'eth_getBlockByNumber',
        'eth_getBlockByNumber',
      ]);
    });
  }
  test('以太坊两币种四档报价均可由真实付款交易确定付款人，仍准确6次RPC', () async {
    final catalog = TopupConfig.local();
    for (final rail in catalog.rails) {
      for (final pack in [
        catalog.packageById('pkg_1'),
        catalog.packageById('pkg_2'),
        catalog.packageById('pkg_10'),
        catalog.packageById('pkg_1000'),
      ]) {
        final p = TopupPayment.signed(
          TopupDraft.create(
            TopupSelection(
              token: rail.token,
              package: pack,
              network: rail.network,
            ),
            '0x${'04' * 32}',
          ),
          '0x${'01' * 64}',
          now: 1000000,
        );
        final payer = '0x${'01' * 20}',
            tx = '0x${'02' * 32}',
            binding = '0b' * 32;
        final facts = evmFacts(
          p,
          payer,
          tx,
          input: erc20Transaction(p, binding)['data'] as String,
        );
        var calls = 0;
        final proof = await verifyErc20Payment(
          p,
          null,
          tx,
          (method, params) async {
            calls++;
            return switch (method) {
              'eth_chainId' => '0x${rail.network.evmId.toRadixString(16)}',
              'eth_getTransactionReceipt' => facts['receipt'],
              'eth_getTransactionByHash' => facts['transaction'],
              _ => params.first == 'finalized' ? facts['head'] : facts['block'],
            };
          },
          binding: binding,
          now: 1000000,
        );
        expect(proof.payer, payer);
        expect(proof.matches(p, payer, tx), true);
        expect(calls, 6);
      }
    }
  });
  test('官方 MWP 配对与会话唤起原样交给系统', () async {
    final delivered = <String>[];
    final dispatcher = WalletLinkDispatcher(
      launcher: (uri) async {
        delivered.add(uri.toString());
        return true;
      },
    );
    const pair = 'metamask://connect/mwp?p=Ab%2B%2F%3D%3D&c=1';
    const wake =
        'metamask://connect/mwp?id=00000000-0000-4000-8000-000000000001';
    expect(await dispatcher.open(pair), WalletLinkResult.opened);
    expect(await dispatcher.open(wake), WalletLinkResult.opened);
    expect(delivered, [pair, wake]);
  });
  test('非 MWP、额外参数、重复参数与不合法目标均不能启动钱包', () async {
    var prepared = 0, opened = 0;
    final dispatcher = WalletLinkDispatcher(
      launcher: (_) async {
        opened++;
        return true;
      },
    );
    for (final url in [
      'https://connect/mwp?p=AA&c=1',
      'metamask://other/mwp?p=AA&c=1',
      'metamask://connect:3/mwp?p=AA&c=1',
      'metamask://connect/mwp?p=AA&c=1#',
      'metamask://connect?p=AA&c=1',
      'metamask://connect/mwp?p=AA&c=0',
      'metamask://connect/mwp?p=AA&p=AA&c=1',
      'metamask://connect/mwp?p=AA&c=1&id=x',
      'metamask://connect/mwp?id=x',
    ]) {
      expect(
        await dispatcher.open(
          url,
          beforeLaunch: () async {
            prepared++;
            return true;
          },
        ),
        isNot(WalletLinkResult.opened),
      );
    }
    expect(prepared, 0);
    expect(opened, 0);
  });
  test('准备结束后只按原单是否仍有效决定交付钱包链接', () async {
    const link = 'metamask://connect/mwp?p=AA&c=1';
    var opened = 0;
    final dispatcher = WalletLinkDispatcher(
      launcher: (_) async {
        opened++;
        return true;
      },
    );
    for (final active in [true, false]) {
      final prepared = Completer<bool>();
      final result = dispatcher.open(link, beforeLaunch: () => prepared.future);
      expect(opened, 0);
      prepared.complete(active);
      expect(
        await result,
        active ? WalletLinkResult.opened : WalletLinkResult.inactive,
      );
      expect(opened, active ? 1 : 0);
      opened = 0;
    }
  });
  test('系统拒绝与启动异常分别报告', () async {
    const link = 'metamask://connect/mwp?p=AA&c=1';
    expect(
      await WalletLinkDispatcher(launcher: (_) async => false).open(link),
      WalletLinkResult.systemRejected,
    );
    expect(
      await WalletLinkDispatcher(
        launcher: (_) async => throw StateError('启动失败'),
      ).open(link),
      WalletLinkResult.systemError,
    );
  });

  test('订单绑定必须为32字节小写十六进制，错误绑定不读取RPC', () async {
    final p = payment(TopupNetwork.ethereum);
    final tx = '0x${'02' * 32}';
    var calls = 0;
    for (final binding in ['', '0b' * 31, '0B' * 32, '0b' * 33]) {
      expect(() => erc20Transaction(p, binding), throwsFormatException);
      await expectLater(
        verifyErc20Payment(p, null, tx, (_, _) async {
          calls++;
          return null;
        }, binding: binding),
        throwsFormatException,
      );
    }
    expect(calls, 0);
  });
  for (final kind in [
    'missing_binding',
    'wrong_binding',
    'before_order',
    'reverted',
    'not_finalized',
  ]) {
    test('原订单拒绝$kind，不补查不重试', () async {
      final p = payment(TopupNetwork.ethereum);
      final payer = '0x${'01' * 20}',
          tx = '0x${'02' * 32}',
          binding = '0b' * 32;
      final input = erc20Transaction(p, binding)['data'] as String;
      final actualInput = switch (kind) {
        'missing_binding' => input.substring(0, input.length - 64),
        'wrong_binding' => erc20Transaction(p, '0c' * 32)['data'] as String,
        _ => input,
      };
      final facts = evmFacts(
        p,
        payer,
        tx,
        input: actualInput,
        timestamp: kind == 'before_order' ? '0x3e7' : '0x3e8',
      );
      if (kind == 'reverted') (facts['receipt'] as Map)['status'] = '0x0';
      if (kind == 'not_finalized') (facts['head'] as Map)['number'] = '0x9';
      var calls = 0;
      await expectLater(
        verifyErc20Payment(
          p,
          payer,
          tx,
          (method, params) async {
            calls++;
            return switch (method) {
              'eth_chainId' => '0x1',
              'eth_getTransactionReceipt' => facts['receipt'],
              'eth_getTransactionByHash' => facts['transaction'],
              _ => params.first == 'finalized' ? facts['head'] : facts['block'],
            };
          },
          now: 1000000,
          binding: binding,
        ),
        throwsFormatException,
      );
      expect(calls, switch (kind) {
        'reverted' => 2,
        'before_order' || 'not_finalized' => 5,
        _ => 3,
      });
    });
  }
  test('付款回跳及网页paid布尔值不能构造已支付证据', () {
    final p = payment(TopupNetwork.ethereum);
    final record = TopupRecord(
      payment: p,
      walletId: TopupWallet.id,
      accountSignature: '0x${'01' * 64}',
      recoveryToken: randomTopupHex(32),
      progress: TopupProgress.paid,
      payer: '0x${'01' * 20}',
      txid: '0x${'02' * 32}',
    );
    expect(() => TopupRecord.decode(record.encode()), throwsFormatException);
  });
  test('HTTP付款节点失败只一次，任意方法/非HTTPS服务地址在出站前拒绝', () async {
    var requests = 0;
    final api = TopupApi(
      httpClient: MockClient((r) async {
        requests++;
        expect(r.url.host, 'ethereum-rpc.publicnode.com');
        return http.Response('{}', 503);
      }),
    );
    await expectLater(
      api.paymentRpc(TopupNetwork.ethereum, 'eth_getTransactionReceipt', [
        '0x${'02' * 32}',
      ]),
      throwsA(isA<TopupApiException>()),
    );
    expect(requests, 1);
    await expectLater(
      api.paymentRpc(TopupNetwork.ethereum, 'author_submitExtrinsic', []),
      throwsFormatException,
    );
    expect(requests, 1);
    api.close();
    expect(
      () => TopupApi(baseUrl: 'http://example.test/api/citizenserve'),
      throwsFormatException,
    );
  });
  test('原生验款只接受已提交原付款，取消/创建/失败阶段零HTTP', () async {
    var requests = 0;
    final api = TopupApi(
      httpClient: MockClient((r) async {
        requests++;
        throw StateError('unexpected');
      }),
    );
    final p = payment(TopupNetwork.ethereum);
    for (final reason in [null, 'payment_cancelled', 'payment_failed']) {
      await expectLater(
        api.verifyPayment(
          TopupRecord(
            payment: p,
            walletId: TopupWallet.id,
            accountSignature: '0x${'01' * 64}',
            recoveryToken: randomTopupHex(32),
            failureCode: reason,
          ),
        ),
        throwsStateError,
      );
    }
    expect(requests, 0);
    api.close();
  });
}

void _documentTests() {
  const nonce = 'syntheticDocumentNonce0001';
  TopupDocument document() => TopupDocument(utf8.encode('void 0;'), nonce)
    ..loaded(TopupDocument.baseUrl)
    ..ready({'kind': 'document_ready', 'nonce': nonce, 'ready': true});

  test('HTTPS文档仅嵌入原随包字节，脚本中的HTML结束符不会截断文档', () {
    final script = utf8.encode('/* </script><!-- 中文 */ void 0;');
    final doc = TopupDocument(script, nonce);
    expect(TopupDocument.baseUrl, 'https://www.crcfrcn.com/');
    expect(doc.html, isNot(contains('{{TOPUP_')));
    expect(doc.html, contains("script-src 'nonce-$nonce'"));
    expect(doc.html, contains('data-topup-document="$nonce"'));
    final tag = RegExp(
      r'<script nonce="([^"]+)" src="data:application/javascript;base64,([^"]+)"></script>',
    ).firstMatch(doc.html)!;
    expect(tag.group(1), nonce);
    expect(base64Decode(tag.group(2)!), script);
    expect(doc.html, contains('document_ready'));
    expect(doc.html, isNot(contains(RegExp(r'<script[^>]+src="https?:'))));
    expect(doc.html, isNot(contains('id="wallets"')));
    expect(doc.html, isNot(contains('取消连接')));
    expect(doc.html, isNot(contains('/* </script>')));
    expect(doc.check, contains('window.origin === "https://www.crcfrcn.com"'));
    expect(doc.check, contains('window === window.top'));
    expect(doc.check, contains('data-topup-document'));
    expect(doc.check, contains('CitizenTopup?.start'));
  });
  test('脚本和页面加载事件任意先后，只有两者到齐才开始，不在早到消息时静默丢失入口', () {
    for (final scriptFirst in [false, true]) {
      final doc = TopupDocument(utf8.encode('void 0;'), nonce);
      final ready = <String, dynamic>{
        'kind': 'document_ready',
        'nonce': nonce,
        'ready': true,
      };
      expect(
        doc.begin(TopupDocument.baseUrl, TopupDocument.baseUrl, true),
        false,
      );
      if (scriptFirst) {
        doc.ready(ready);
      } else {
        doc.loaded(TopupDocument.baseUrl);
      }
      expect(doc.canBegin, false);
      if (scriptFirst) {
        doc.loaded(TopupDocument.baseUrl);
      } else {
        doc.ready(ready);
      }
      expect(doc.canBegin, true);
      expect(
        doc.begin(TopupDocument.baseUrl, TopupDocument.baseUrl, true),
        true,
      );
      expect(doc.canBegin, false);
    }
  });
  test('本地组件阶段诊断不接受异常、地址或其他自由文本', () {
    for (final phase in [
      'connect_requested',
      'connect_ready',
      'session_reused',
      'transaction_requested',
      'result_received',
      'bridge_received',
      'bridge_verified',
      'bridge_untrusted',
      'reply_requested',
      'reply_completed',
      'reply_untrusted',
      'link_requested',
      'link_delivered',
      'link_inactive',
      'link_urlInvalid',
      'link_parameterInvalid',
      'link_systemRejected',
      'link_systemError',
      'app_inactive',
      'app_active',
    ]) {
      expect(AppLog.topupPhase(phase), true);
    }
    expect(AppLog.topupPhase('synthetic-private'), false);
    expect(AppLog.topupPhase({'url': 'synthetic-private'}), false);
    expect(AppLog.topupReadiness('ready'), true);
    expect(AppLog.topupReadiness('synthetic-private'), false);
    expect(AppLog.topupOrder('signing'), true);
    expect(
      AppLog.topupOrder('failed', sdkCode: CitizenSdkErrorCode.integrity),
      true,
    );
    expect(AppLog.topupOrder('synthetic-private'), false);
    expect(AppLog.topupOrder('failed', sdkCode: 'synthetic-private'), false);
    expect(AppLog.topupReadiness({'nonce': 'synthetic-private'}), false);
  });
  test('实际构建JS完整装入文档，不访问网站同名脚本', () {
    final script = File('topup/web/metamask.js').readAsBytesSync();
    final doc = TopupDocument(script, nonce);
    // 数MB的真实bundle不使用无界捕获正则，避免测试引擎递归栈溢出。 / The real bundle of several MB does not use boundless capture regulars to avoid the recursive stack overflow of the test engine.
    const prefix = 'src="data:application/javascript;base64,';
    final start = doc.html.indexOf(prefix);
    expect(start, greaterThanOrEqualTo(0));
    final from = start + prefix.length;
    final encoded = doc.html.substring(from, doc.html.indexOf('"', from));
    expect(base64Decode(encoded), script);
    expect(RegExp(r'<script\b').allMatches(doc.html).length, 2);
  });
  test('来源/文档证明缺失、导航中地址变化和外部地址均不能启动连接', () {
    for (final url in [
      'file:///assets/topup/foreign.html',
      'https://other.example/',
      'https://www.crcfrcn.com/remote',
      'https://www.crcfrcn.com/?q=1',
      'https://www.crcfrcn.com/#x',
      'https://www.crcfrcn.com:444/',
      'https://user@www.crcfrcn.com/',
    ]) {
      final doc = document();
      expect(doc.mayNavigate(url, mainFrame: true), false);
      expect(doc.begin(url, url, true), false);
      expect(doc.accepts(url), false);
    }
    for (final proof in [false, 'true', 1]) {
      final doc = document();
      expect(
        doc.begin(TopupDocument.baseUrl, TopupDocument.baseUrl, proof),
        false,
      );
      expect(doc.started, false);
    }
    final doc = document();
    expect(doc.begin(TopupDocument.baseUrl, 'about:blank', true), false);
    expect(doc.accepts(TopupDocument.baseUrl), false);
  });
  test('两端内存文档地址均须通过实际证明，仅启动一次，完成后禁止主框架导航', () {
    for (final url in [TopupDocument.baseUrl, 'about:blank']) {
      final doc = document();
      expect(doc.begin(url, url, true), true);
      expect(doc.started, true);
      expect(doc.begin(url, url, true), false);
      expect(doc.mayNavigate(url, mainFrame: true), false);
      expect(doc.mayNavigate('https://other.example/', mainFrame: true), false);
      expect(doc.accepts(url), true);
      expect(doc.mayNavigate(url, mainFrame: false), false);
      expect(doc.accepts('https://www.crcfrcn.com/remote'), false);
      expect(doc.accepts(null), false);
      doc.navigating();
      expect(doc.accepts(url), false);
      expect(doc.canBegin, false);
      expect(doc.begin(url, url, true), false);
    }
  });
  test('首次页面开始不误伤初始化，绑定后同地址重载也不能沿用回执权限', () {
    final doc = document();
    doc.navigating();
    expect(doc.begin(TopupDocument.baseUrl, TopupDocument.baseUrl, true), true);
    expect(doc.accepts(TopupDocument.baseUrl), true);
    doc.navigating();
    doc.loaded(TopupDocument.baseUrl);
    doc.ready({'kind': 'document_ready', 'nonce': nonce, 'ready': true});
    expect(doc.accepts(TopupDocument.baseUrl), false);
    expect(doc.canBegin, false);
  });
  test('随包脚本就绪消息只接受本次nonce及精确字段，不以旧文档或字符串布尔启动', () {
    final doc = document();
    final ready = <String, dynamic>{
      'kind': 'document_ready',
      'nonce': nonce,
      'ready': true,
    };
    expect(doc.ownsReady(ready), true);
    expect(doc.ownsReady({...ready, 'ready': false}), true);
    expect(
      doc.ownsReady({...ready, 'nonce': 'syntheticPreviousNonce001'}),
      false,
    );
    expect(doc.ownsReady({...ready, 'ready': 'true'}), false);
    expect(doc.ownsReady({...ready, 'kind': 'connected'}), false);
    expect(doc.ownsReady({...ready, 'extra': true}), false);
  });
  test('不完整资产和不安全nonce在加载前失败', () {
    for (final bad in ['', 'short', 'syntheticNonce" injection']) {
      expect(() => TopupDocument([1], bad), throwsFormatException);
    }
    expect(() => TopupDocument([], nonce), throwsFormatException);
  });
  testWidgets('核验原付款直接查原单，窄屏横屏及大字体无输入弹窗', (tester) async {
    final draft = TopupDraft.create(
      TopupSelection(
        token: 'USDT',
        package: TopupConfig.local().packageById('pkg_1'),
        network: TopupNetwork.ethereum,
      ),
      '0x${'04' * 32}',
    );
    final signed = TopupRecord.signed(
      draft,
      TopupWallet.id,
      '0x${'01' * 64}',
      now: 1000000,
    );
    final original = signed.update(
      wire: jsonEncode(erc20Transaction(signed.payment, signed.binding)),
      failureCode: 'payment_unverified',
    );
    final entry = TopupStore.toEntry(original);
    final updates = RecoveryUpdates();
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    try {
      for (final size in [const Size(375, 812), const Size(812, 375)]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              theme: size.width > size.height
                  ? ThemeData.dark()
                  : ThemeData.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(2),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Provider<TopupUpdates>.value(
                value: updates,
                child: Scaffold(
                  body: TopupDetails(
                    record: entry,
                    row:
                        (
                          context, {
                          required label,
                          required value,
                          bool copyable = false,
                        }) => Text('$label：$value'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.scrollUntilVisible(
          find.text('核验原付款'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        final button = find.widgetWithText(OutlinedButton, '核验原付款');
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        final count = updates.attempts.length;
        await tester.tap(button);
        await tester.pump();
        expect(updates.attempts.length, count + 1);
        expect(updates.attempts.last.payment.orderId, original.payment.orderId);
        expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        updates.pending!.complete();
        await tester.pumpAndSettle();
        expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
      }
    } finally {
      await updates.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
