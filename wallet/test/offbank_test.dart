// 验证绑定缓存与清算行设置。 / Verify the binding cache and offbank line settings.

import 'package:flutter_test/flutter_test.dart';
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
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'AAA'),
      );
      await OffbankPrefs.saveSnapshot(
        _accountB,
        _snapshot(cidNumber: 'BBB'),
      );
      await OffbankPrefs.clear(_accountA);
      expect(await OffbankPrefs.loadSnapshot(_accountA), isNull);
      expect(
        (await OffbankPrefs.loadSnapshot(_accountB))?.cidNumber,
        'BBB',
      );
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
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'OLD'),
      );
      await OffbankPrefs.saveSnapshot(
        _accountA,
        _snapshot(cidNumber: 'NEW'),
      );
      expect(
        (await OffbankPrefs.loadSnapshot(_accountA))?.cidNumber,
        'NEW',
      );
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
    await tester.tap(find.text('开户'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_offbankB));
    await tester.pumpAndSettle();
    expect(find.text('确认开户'), findsOneWidget);
    expect(find.textContaining(_offbankB), findsWidgets);
    expect(find.textContaining('清算账户'), findsOneWidget);
  });

  group('多行账户列表', () {
    useIsolatedIsar();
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
      final receive = find.descendant(of: find.byKey(const ValueKey(_offbankB)), matching: find.text('收款码'));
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
        expect(tester.widget<FilledButton>(generate).onPressed != null, value == '1.25');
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
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已开户'), findsOneWidget);
    await tester.tap(find.text(_offbankA));
    await tester.pumpAndSettle();
    expect(find.text('搜索清算行'), findsOneWidget);
    await tester.enterText(find.byType(TextField), _offbankB.toLowerCase());
    await tester.pumpAndSettle();
    expect(find.text(_offbankA), findsNothing);
    expect(find.text(_offbankB), findsOneWidget);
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
  @override
  Future<List<OffbankBinding>> opened(String accountId) async => [
    if (allOpen)
      for (final b in offbanks) (endpoint: b.endpoint, title: b.fullName),
  ];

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
  Future<List<OffbankCandidate>> search(String query) async => offbanks;
}
