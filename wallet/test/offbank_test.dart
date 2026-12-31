// 验证绑定缓存与清算行设置。 / Verify the binding cache and offbank line settings.

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:provider/provider.dart';
import 'package:citizen_wallet/offbank_rpc.dart';
import '../../storage/test/database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:citizen_wallet/offbank.dart'
    show
        OffbankSearchPage,
        OffbankBinding,
        OffbankBindingSnapshot,
        OffbankPrefs,
        OffbankCandidate,
        OffbankDirectory,
        OffbankNodeEndpoint;

import 'package:citizen_system/sdk.dart';
import '../../system/test/sdk.dart';
import '../../system/test/language.dart';
import 'package:flutter/material.dart';

void main() {
  test('统一域名不把两个机构或重登记视为同一清算行', () {
    OffbankNodeEndpoint endpoint(String cid, int registration, {int port = 443, String? epoch}) =>
        OffbankNodeEndpoint(
          cidNumber: cid, peerId: 'fixture-peer', rpcDomain: 'offbanks.crcfrcn.com',
          rpcPort: port, registeredAt: registration, registeredBy: _accountA, registrationId: epoch,
        );
    final a = endpoint('fixture-a', 8);
    final b = endpoint('fixture-b', 8);
    expect(a.origin, b.origin);
    expect(a.sameTarget(b), isFalse);
    expect(a.sameTarget(endpoint('fixture-a', 9)), isFalse);
    expect(a.sameTarget(endpoint('fixture-a', 8)), isTrue);
    expect(endpoint('fixture-a', 8, epoch:'01'*32).sameTarget(endpoint('fixture-a', 8, epoch:'02'*32)),isFalse);
    expect(endpoint('fixture-a', 8, port: 9443).origin, endsWith(':9443'));
  });

  testWidgets('App 会话清空后凭原设备和最终登记编号自动恢复', (tester) async {
    final directory=_RecoveryDirectory();
    final epoch='21'*32;
    final endpoint=OffbankNodeEndpoint(
      cidNumber:'fixture-a',peerId:'fixture-peer',rpcDomain:'offbanks.crcfrcn.com',
      rpcPort:443,registeredAt:8,registeredBy:_accountA,registrationId:epoch,
    );
    const channel=MethodChannel('citizenapp/security');
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var existing=true;
    var signatures=0;
    messenger.setMockMethodCallHandler(channel,(call) async {
      final args=call.arguments as Map;
      if (call.method=='offbankDeviceKey'){
        expect(args['existing'],isTrue);
        return existing ? Uint8List(65) : null;
      }
      expect(call.method,'offbankDeviceSign');
      expect(args['message'],startsWith('offbank/request/v1\noffbank/resume/v1/$_accountA/$epoch\n/session\n'));
      signatures++;
      return Uint8List.fromList([4,5,6]);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel,null);
      OffbankSession.clear();
    });
    OffbankSession session()=>OffbankSession.forWallet(
      directory.network.genesisHash,endpoint.cidNumber,_accountA,endpoint.origin);
    expect(await session().restore(directory,endpoint),isTrue);
    expect(session().active,isTrue);
    OffbankSession.clear();
    expect(session().active,isFalse);
    expect(await session().restore(directory,endpoint),isTrue);
    expect(signatures,2);
    expect(directory.requests,2);
    expect(directory.lastWallet,_accountA);
    OffbankSession.clear();
    existing=false;
    expect(await session().restore(directory,endpoint),isFalse);
    expect(directory.requests,2);
  });

  group('offbank_prefs_test', _registerPrefs);
  group('offbank_settings_page_test', _registerSettings);
}

// 验证清算快照账户隔离、HTTPS 源站和缓存读写失败。

const _accountA =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _accountB =
    '0x2222222222222222222222222222222222222222222222222222222222222222';
const _mainAccountId =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _payAccountId =
    '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

OffbankBindingSnapshot _snapshot({
  required String cidNumber,
  String mainAccountId = _mainAccountId,
  String payAccountId = _payAccountId,
  String rpcDomain = '127.0.0.1',
}) {
  return OffbankBindingSnapshot(
    cidNumber: cidNumber,
    fullName: '测试清算行',
    shortName: '测试清算行',
    mainAccountId: mainAccountId,
    payAccountId: payAccountId,
    peerId: '12D3KooWTest',
    rpcDomain: rpcDomain,
    rpcPort: 9944,
    boundAtMs: 1,
    lastVerifiedAtMs: 2,
  );
}

void _registerPrefs() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    OffbankPrefs.debugRemoveForTest = null;
    OffbankPrefs.debugSetForTest = null;
  });

  tearDown(() {
    OffbankPrefs.debugRemoveForTest = null;
    OffbankPrefs.debugSetForTest = null;
  });

  group('OffbankPrefs', () {
    test('loadSnapshot returns null when key absent', () async {
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNull);
    });

    test('完整快照按 account_id 隔离', () async {
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'GD001-SCB05-000000001-2026'),
      );
      await OffbankPrefs.saveSnapshot(
        _accountB,
        _snapshot(cidNumber: 'BJ001-SCB0U-000000002-2026'),
      );
      expect(
        (await OffbankPrefs.loadSnapshot(_accountA))?.cidNumber,
        'GD001-SCB05-000000001-2026',
      );
      expect(
        (await OffbankPrefs.loadSnapshot(_accountB))?.cidNumber,
        'BJ001-SCB0U-000000002-2026',
      );
    });

    test('写入返回 false 时抛错，不得伪装缓存已更新', () async {
      OffbankPrefs.debugSetForTest = (_, _, _) async => false;
      await expectLater(
        OffbankPrefs.saveSnapshot(_accountA, _snapshot(cidNumber: 'AAA')),
        throwsStateError,
      );
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNull);
    });

    test('clear removes only the specified account_id', () async {
      await OffbankPrefs.saveSnapshot(_accountA, _snapshot(cidNumber: 'AAA'));
      await OffbankPrefs.saveSnapshot(_accountB, _snapshot(cidNumber: 'BBB'));
      await OffbankPrefs.clear(_accountA);
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNull);
      expect((await OffbankPrefs.loadSnapshot(_accountB))?.cidNumber, 'BBB');
    });

    test('clear 在 remove=false 时抛错，不得伪装已删除', () async {
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'REMOVE-FALSE'),
      );
      OffbankPrefs.debugRemoveForTest = (_, _) async => false;

      await expectLater(
        OffbankPrefs.clear(_accountA),
        throwsA(isA<StateError>()),
      );
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNotNull);
    });

    test('clear 回读前并发重建键时抛错，上层不得 ack', () async {
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'BEFORE-REAPPEAR'),
      );
      OffbankPrefs.debugRemoveForTest = (prefs, key) async {
        final removed = await prefs.remove(key);
        await prefs.setString(key, '{"cid_number":"REAPPEARED"}');
        return removed;
      };

      await expectLater(
        OffbankPrefs.clear(_accountA),
        throwsA(isA<StateError>()),
      );
      expect(
        (await SharedPreferences.getInstance()).containsKey(
          'offbank_binding_$_accountA',
        ),
        isTrue,
      );
    });

    test('saveSnapshot overwrites previous value (切换清算行)', () async {
      await OffbankPrefs.saveSnapshot(_accountA, _snapshot(cidNumber: 'OLD'));
      await OffbankPrefs.saveSnapshot(_accountA, _snapshot(cidNumber: 'NEW'));
      expect((await OffbankPrefs.loadSnapshot(_accountA))?.cidNumber, 'NEW');
    });

    test('saveSnapshot stores endpoint data', () async {
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'GD001-SCB05-000000001-2026'),
      );

      final snapshot = await OffbankPrefs.loadSnapshot(_accountA);
      expect(snapshot, isNotNull);
      expect(snapshot!.cidNumber, 'GD001-SCB05-000000001-2026');
      expect(snapshot.origin, 'https://127.0.0.1:9944');
      expect(snapshot.mainAccountId, _mainAccountId);
      expect(snapshot.payAccountId, _payAccountId);
    });

    // 快照读回后仍使用 HTTPS，本机和局域网也不降级。
    for (final domain in [
      '127.0.0.1',
      'localhost',
      '192.168.1.10',
      'offbank.test',
    ]) {
      test('清算行快照读回 $domain 端点仍使用 HTTPS', () async {
        await OffbankPrefs.saveSnapshot(
          _accountA,
          _snapshot(cidNumber: 'TEST-OFFBANK', rpcDomain: domain),
        );
        final snapshot = await OffbankPrefs.loadSnapshot(_accountA);
        expect(snapshot, isNotNull);
        expect(snapshot!.origin, 'https://$domain:9944');
        final endpoint = OffbankNodeEndpoint(
          cidNumber: 'TEST-OFFBANK',
          peerId: '12D3KooWTest',
          rpcDomain: domain,
          rpcPort: 9944,
          registeredAt: 1,
          registeredBy: _mainAccountId,
        );
        expect(endpoint.origin, snapshot.origin);
      });
    }

    test('缺少公民付账户的旧快照必须拒绝', () async {
      SharedPreferences.setMockInitialValues({
        'offbank_binding_$_accountA':
            '{"cid_number":"GD001-SCB05-000000001-2026",'
            '"main_account_id":"$_mainAccountId",'
            '"rpc_domain":"127.0.0.1","rpc_port":9944}',
      });
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNull);
    });
  });
}

// 验证清算目录、同块绑定和节点读取及Runtime调用编码。 / Verify the offbank directory, same-block binding and node reading and Runtime call coding.

const _offbankA = 'GD001-SCB01-000000001-2026';
const _offbankB = 'GD001-SCB01-000000002-2026';

void _registerSettings() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() => OffbankPrefs.debugSetForTest = null);

  test('清算动作与共享协议一致', () {
    expect(
      [
        CitizenQrActions.openOffbank,
        CitizenQrActions.depositOffbank,
        CitizenQrActions.withdrawOffbank,
        CitizenQrActions.closeOffbank,
        CitizenQrActions.registerOffbank,
        CitizenQrActions.updateOffbankEndpoint,
        CitizenQrActions.unregisterOffbank,
      ],
      [0x1300, 0x1301, 0x1302, 0x1303, 0x1307, 0x1308, 0x1309],
    );
  });

  testWidgets('未开户也能从总额卡进入搜索并选择开户行', (tester) async {
    final directory = _SettingsDirectory();
    await tester.pumpWidget(
      Provider<OffbankDirectory>.value(
        value: directory,
        child: const TestLanguageApp(
          home: PettyWalletPage(accountId: _accountA),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('0.00 元'), findsOneWidget);
    expect(find.text('开户的银行'), findsOneWidget);
    expect(find.text('尚未开户'), findsOneWidget);
    await tester.tap(find.text('开户'));
    await tester.pumpAndSettle();
    expect(directory.queries, isEmpty);
    expect(find.text('请输入银行CID号或名称搜索'), findsOneWidget);
    await tester.enterText(find.byType(TextField), _offbankB.toLowerCase());
    await tester.pumpAndSettle();
    expect(directory.queries, isEmpty);
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(directory.queries, [_offbankB.toLowerCase()]);
    await tester.tap(find.widgetWithText(ListTile, _offbankB));
    await tester.pumpAndSettle();
    expect(find.text('开户并登录本行'), findsOneWidget);
    expect(find.byType(OffbankSearchPage), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.textContaining(_offbankB), findsWidgets);
    expect(find.textContaining('清算账户'), findsOneWidget);
  });

  testWidgets('开户目录查询失败时不显示尚未开户', (tester) async {
    final directory = _SettingsDirectory()..openedFails = true;
    await tester.pumpWidget(
      Provider<OffbankDirectory>.value(
        value: directory,
        child: const TestLanguageApp(
          home: PettyWalletPage(accountId: _accountA),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('查询失败'), findsOneWidget);
    expect(find.text('开户的银行'), findsOneWidget);
    expect(find.text('尚未开户'), findsNothing);
  });

  group('多行账户列表', () {
    useIsolatedIsar();
    testWidgets('开户成功回执返回后重新读取银行列表和总余额', (tester) async {
      final directory = _SettingsDirectory();
      final balances = OffbankBalances(rpc: (url) => _BalanceRpc(url));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<OffbankDirectory>.value(value: directory),
            Provider<CitizenNetwork>.value(value: testCitizenNetwork),
            Provider<OffbankBalances>.value(value: balances),
          ],
          child: const TestLanguageApp(
            home: PettyWalletPage(accountId: _accountA),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('尚未开户'), findsOneWidget);
      await tester.tap(find.text('开户'));
      await tester.pumpAndSettle();
      directory.allOpen = true;
      // 模拟子页已确认成功返回，测试首页回读，不签署任何交易。
      Navigator.of(tester.element(find.byType(OffbankSearchPage))).pop(true);
      for (var i = 0; i < 40 && find.text('3.75 元').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('3.75 元'), findsOneWidget);
      expect(find.text('尚未开户'), findsNothing);
    });

    testWidgets('总金额和各行地址、余额及操作同屏展示', (tester) async {
      final directory = _SettingsDirectory()..allOpen = true;
      final balances = OffbankBalances(rpc: (url) => _BalanceRpc(url));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<OffbankDirectory>.value(value: directory),
            Provider<CitizenNetwork>.value(value: testCitizenNetwork),
            Provider<OffbankBalances>.value(value: balances),
          ],
          child: const TestLanguageApp(
            home: PettyWalletPage(accountId: _accountA),
          ),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 40 && find.text('3.75 元').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('3.75 元'), findsOneWidget);
      expect(find.text('开户的银行'), findsOneWidget);
      expect(find.text('尚未开户'), findsNothing);
      expect(find.text('1.25 元'), findsOneWidget);
      expect(find.text('2.50 元'), findsOneWidget);
      for (final offbank in directory.offbanks) {
        expect(find.text(offbank.fullName), findsOneWidget);
        expect(find.textContaining(offbank.offbankAddress), findsOneWidget);
      }
      for (final label in ['收款码', '充值', '提现', '销户']) {
        expect(find.text(label), findsNWidgets(2));
      }
      // 锁定第二行卡片并确认按钮已滚入可点击区域，避免误点第一行。
      final receive = find.descendant(
        of: find.byKey(const ValueKey(_offbankB)),
        matching: find.text('收款码'),
      );
      await tester.ensureVisible(receive);
      await tester.pumpAndSettle();
      expect(receive.hitTestable(), findsOneWidget);
      await tester.tap(receive);
      await tester.pumpAndSettle();
      expect(find.text('收款行 $_offbankB'), findsOneWidget);
      final generate = find.widgetWithText(FilledButton, '生成收款码');
      for (final value in ['0', '-1', '1.001', '1.25']) {
        await tester.enterText(find.byType(TextField), value);
        await tester.pump();
        expect(
          tester.widget<FilledButton>(generate).onPressed != null,
          value == '1.25',
        );
      }
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('搜索按清算行名称与 CID 过滤，已开户行不能重复开户', (tester) async {
    final directory = _SettingsDirectory();
    await tester.pumpWidget(
      TestLanguageApp(
        home: OffbankSearchPage(
          directory: directory,
          opened: const {_offbankA},
          buildForm: (bank, _) => Text(bank.cidNumber),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(directory.queries, isEmpty);
    await tester.enterText(find.byType(TextField), '清算行');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('已开户'), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, _offbankA)).enabled,
      isFalse,
    );
    await tester.enterText(find.byType(TextField), _offbankB.toLowerCase());
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text(_offbankA), findsNothing);
    expect(find.text(_offbankB), findsOneWidget);
    await tester.enterText(find.byType(TextField), '不存在的银行');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('没有找到'), findsOneWidget);
  });
}

class _BalanceRpc extends OffbankRpc {
  _BalanceRpc(super.origin);
  @override
  Future<BigInt> queryBalance(String offbankCid, String accountId) async =>
      BigInt.from(origin.contains('old.example') ? 125 : 250);
}

class _SettingsDirectory extends OffbankDirectory {
  _SettingsDirectory() : super(network: testCitizenNetwork);
  bool allOpen = false;
  bool openedFails = false;
  final queries = <String>[];
  @override
  Future<List<OffbankBinding>> opened(String accountId) async {
    if (openedFails) throw StateError('开户目录不可用');
    return [
      if (allOpen)
        for (final bank in offbanks)
          (endpoint: bank.endpoint, title: bank.fullName),
    ];
  }

  final offbanks = [
    for (final cid in [_offbankA, _offbankB])
      OffbankCandidate(
        network: testCitizenNetwork,
        cidNumber: cid,
        fullName: '清算行 $cid',
        shortName: null,
        areaPath: '',
        endpoint: OffbankNodeEndpoint(
          cidNumber: cid,
          peerId: 'peer',
          rpcDomain: cid == _offbankA ? 'old.example' : 'new.example',
          rpcPort: 443,
          registeredAt: 1,
          registeredBy: '',
        ),
      ),
  ];

  @override
  Future<List<OffbankCandidate>> search(String query) async {
    queries.add(query);
    final keyword = query.toLowerCase();
    return offbanks
        .where(
          (bank) =>
              bank.cidNumber.toLowerCase().contains(keyword) ||
              bank.fullName.toLowerCase().contains(keyword),
        )
        .toList();
  }
}


class _RecoveryDirectory extends OffbankDirectory {
  _RecoveryDirectory():super(network:testCitizenNetwork);
  int requests=0;
  String? lastWallet;

  @override
  Future<Map<String,dynamic>> request(OffbankNodeEndpoint endpoint,String path,String body,
    {String? token,String? cookie,String? proof}) async {
    requests++;
    expect(path,'/session');
    expect(token,isNull);
    expect(cookie,isNull);
    expect(proof,isNotNull);
    final data=jsonDecode(body) as Map;
    expect(data['resume'],isTrue);
    expect(data['device'],hasLength(130));
    lastWallet=data['wallet'] as String;
    return {'status':200,'body':jsonEncode({'token':'fixture-session',
      'expiresAtMs':DateTime.now().millisecondsSinceEpoch+60000})};
  }
}
