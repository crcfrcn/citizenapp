// 验证公共目录页面。 / Verify the public directory page.

import 'package:citizen_storage/user.dart' as app_store show Entity;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_citizen/public/page.dart'
    show CityInstitutionListPage, PublicTab;
import 'package:citizen_citizen/public/service.dart'
    show PublicInstitutionRepository;
import 'package:citizen_testing/institution/store.dart';

import 'package:citizen_testing/institution/navigation.dart';
import 'package:citizen_testing/language.dart';

void main() {
  group('city_institution_list_page_test', _registerCity);
  group('public_page_test', _registerPublic);
}

// 验证城市目录未返回时立即呈现列表页结构。 / Verify that the list page structure is displayed immediately when the city directory is not returned.

class _PendingCityRepository extends PublicInstitutionRepository {
  _PendingCityRepository() : super(store: FakePublicInstitutionStore());

  final Completer<List<app_store.Entity>> completer =
      Completer<List<app_store.Entity>>();

  @override
  Future<List<app_store.Entity>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) => completer.future;
}

void _registerCity() {
  testWidgets('城市目录未返回时直接显示列表页且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: CityInstitutionListPage(
          provinceCode: 'ZS',
          cityCode: '001',
          cityName: '中央',
          repository: _PendingCityRepository(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('中央公权机构'), findsOneWidget);
    expect(find.text('正在读取公权机构'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('city-institution-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}

// 验证省市和关注导航及行政字典迟到后的名称更新。 / Verify the name update after the province and city and pay attention to navigation and administrative dictionary late.

// 公权机构导航 widget 测试。 / Public authority navigation widget test.
//
// 行政区目录:机构只存 code(中枢省=ZS,链上常量派生);省名走链上常量、市名走字典。 / Administrative region directory: the institution only stores code (central province = ZS, constants on the chain); the province name goes to the constant on the chain, and the city name goes to the dictionary.

Widget _wrap(Widget child) => TestLanguageApp(home: Scaffold(body: child));

class _PendingPublicRepository extends PublicInstitutionRepository {
  _PendingPublicRepository() : super(store: FakePublicInstitutionStore());

  final Completer<List<app_store.Entity>> completer =
      Completer<List<app_store.Entity>>();

  @override
  Future<bool> ensureSynced() async => false;

  @override
  Future<List<app_store.Entity>> listSubscribed(String cidNumber) =>
      completer.future;
}

void _registerPublic() {
  testWidgets('关注目录未返回时直接显示公权导航且不使用整页转圈', (tester) async {
    await tester.pumpWidget(
      _wrap(
        PublicTab(
          repository: _PendingPublicRepository(),
          cidNumberProvider: () async => 'CID-USER',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('公权机构'), findsOneWidget);
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('中枢'), findsOneWidget);
    expect(find.text('正在读取公权机构目录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('public-directory-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('字典延迟就绪:先回退 code,ensureSynced 完成后回刷成市名(时序回归)', (tester) async {
    // 回归 20260623 时序 bug:首装字典(4.2 万条)还在灌库时市名回退 code(001), / Regression for the 20260623 timing bug: while the initial dictionary import of 42,000 entries is still running, city names fall back to code (001),
    // 同步完成后 _syncThenRefresh 须清脏缓存按就绪字典重 join,否则永远停在 001。 / After the synchronization is completed, _syncThenRefresh must clear the dirty cache and rejoin according to the ready dictionary, otherwise it will always stop at 001.
    final gate = Completer<void>();
    final repo = await buildLateDictRepo(
      provinceOrder: const ['ZS'],
      institutions: [seedDto('A', provinceCode: 'ZS', cityCode: '001')],
      lateCityNames: const {'ZS|001': '中央'},
      gate: gate.future,
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    // 字典未就绪(gate 未开):进省看市,市名回退 code,且这种脏列表不入缓存。 / The dictionary is not ready (gate is not opened): enter the province to see the city, the city name is reverted code, and this kind of dirty list is not cached.
    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();
    expect(find.text('001'), findsOneWidget);
    expect(find.text('中央'), findsNothing);

    // 字典灌完(gate 打开)→ _syncThenRefresh 清脏缓存重 join → 显示市名。 / After the dictionary is filled (gate open) → _syncThenRefresh clean the dirty cache and join → display the city name.
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('中央'), findsOneWidget);
    expect(find.text('001'), findsNothing);
  });

  testWidgets('顶部显示"公权机构"标题 + 左栏 关注 + 规范省份(对称治理)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [seedDto('A', provinceCode: 'ZS', cityCode: '001')],
      cityNames: const {'ZS|001': '中央'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    // 标题与治理 tab"治理机构"对称。 / The title is symmetrical with the governance tab "Governance Agency".
    expect(find.text('公权机构'), findsWidgets);
    // 左栏:关注 + 省名展示**不带"省"**(中枢/岭南),来自链上常量。 / Left column: Follow + province name display ** without "provincial" ** (hub/Lingnan), from the constant on the chain.
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('中枢'), findsOneWidget);
    expect(find.text('岭南'), findsOneWidget);
    expect(find.text('中枢省'), findsNothing);
    // 关注默认选中 + 无订阅空态。 / Pay attention to the default selection + no subscription blank state.
    expect(find.text('还没有关注的公权机构'), findsOneWidget);
  });

  testWidgets('选中某省 → 右侧显示该省市列表(市名来自字典)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001'),
        seedDto('B', provinceCode: 'ZS', cityCode: '002'),
      ],
      cityNames: const {'ZS|001': '中央', 'ZS|002': '北区'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();

    expect(find.text('中央'), findsOneWidget);
    expect(find.text('北区'), findsOneWidget);
  });

  testWidgets('点市 → 进入该市公权机构列表页', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001', name: '中枢省人民政府'),
      ],
      cityNames: const {'ZS|001': '中央'},
    );
    await tester.pumpWidget(
      _wrap(PublicTab(repository: repo, cidNumberProvider: () async => null)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('中枢'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中央'));
    await tester.pumpAndSettle();

    expect(find.text('中央公权机构'), findsOneWidget); // AppBar 标题 / AppBar title
    expect(find.text('中枢省人民政府'), findsOneWidget);
  });

  testWidgets('关注分组渲染我订阅的机构(所属地 省名·市名 字典 join)', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['ZS'],
      institutions: [
        seedDto('A', provinceCode: 'ZS', cityCode: '001', name: '中枢省人民政府'),
      ],
      cityNames: const {'ZS|001': '中央'},
      subscriptions: const {'CID-USER': 'A'},
    );
    await tester.pumpWidget(
      _wrap(
        PublicTab(repository: repo, cidNumberProvider: () async => 'CID-USER'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('中枢省人民政府'), findsOneWidget);
    expect(find.text('中枢 · 中央'), findsOneWidget);
  });
}
