import 'package:citizen_system/sdk.dart' show CitizenStorageScope;
// 验证用户库关闭、重开及恢复。 / Verify the closure, reopening and recovery of the user library.

import '../../system/test/sdk.dart' show testCitizenScope;
import 'dart:convert';

import 'package:citizen_storage/core.dart';
import 'package:isar_community/isar.dart';
import 'package:citizen_storage/user.dart' as app_store;
import './database.dart';
import 'package:flutter_test/flutter_test.dart';

// 验证当前数据库结构重开、游标和提案历史保留。 / Verify the current database structure reopening, cursor and proposal history retention.

void main() {
  useIsolatedIsar();

  test('管理员激活重开仍保留，按完整账户精确清理且可重复执行', () async {
    final first = '0x${'11' * 32}', second = '0x${'22' * 32}';
    final keys = {
      'network-a/institution-a/$first',
      'network-b/institution-b/$first',
      'network-a/institution-a/$second',
      'network-a/institution-a/${first}x',
    };
    for (final key in keys) {
      await app_store.Admin.activate(key);
    }
    await (await app_store.UserIsar.instance.db()).close();
    expect(await app_store.Admin.load(), keys);
    await app_store.Admin.removeAccounts([]);
    expect(await app_store.Admin.load(), keys);
    await app_store.Admin.removeAccounts([first]);
    final remaining = {
      'network-a/institution-a/$second',
      'network-a/institution-a/${first}x',
    };
    expect(await app_store.Admin.load(), remaining);
    await app_store.Admin.removeAccounts([first]);
    expect(await app_store.Admin.load(), remaining);
    await (await app_store.UserIsar.instance.db()).close();
    expect(await app_store.Admin.load(), remaining);
  });

  test('当前游标格式关闭重开后原进度完整保留', () async {
    final opened = await app_store.UserIsar.instance.db();
    await opened.writeTxn(() async {
      await opened.collection<app_store.WalletCursor>().put(
        app_store.WalletCursor()
          ..rowId = 1
          ..accountId = '0x${'aa' * 32}'
          ..createdAt = 4000
          ..genesisHash = 'genesis'
          ..cursorBlock = 99
          ..blockHash = '0x${'aa' * 32}',
      );
    });
    await opened.close();
    final reopened = await app_store.UserIsar.instance.db();
    final saved = await reopened.collection<app_store.WalletCursor>().get(1);
    expect(saved!.blockHash, '0x${'aa' * 32}');
    expect(saved.cursorBlock, 99);
    expect(saved.createdAt, 4000);
    expect(saved.genesisHash, 'genesis');
  });

  test('原名 UserIsar 保存目录状态后连续关闭重开，不触发旧版本键冲突', () async {
    final first = await app_store.UserIsar.instance.db();
    expect(first.name, 'citizenapp_user');
    await first.writeTxn(() async {
      await first.versions.putByDataKind(
        app_store.Version()
          ..dataKind = 'public_institution'
          ..globalVersion = 'synthetic-snapshot'
          ..provinceData = '{"ZS":"synthetic-shard"}',
      );
    });
    await first.close();

    for (var round = 0; round < 3; round++) {
      final reopened = await app_store.UserIsar.instance.db();
      expect(reopened.name, 'citizenapp_user');
      final saved = await reopened.versions.getByDataKind('public_institution');
      expect(saved?.globalVersion, 'synthetic-snapshot');
      expect(saved?.provinceData, '{"ZS":"synthetic-shard"}');
      await reopened.close();
    }
  });

  test('原余额正文中的两类快照独立更新和删除', () async {
    final store = app_store.UserIsar.instance;
    final id = '0x${'11' * 32}';
    final cacheKey =
        '${testCitizenScope.network.genesisHash}/A/https://offbank.example';
    final chain = {
      'block_hash': '0x${'22' * 32}',
      'block_number': '10',
      'free_fen': '100',
      'reserved_fen': '7',
    };
    await store.writeTxn((isar) async {
      await isar.balances.putByAccountId(
        app_store.Balance()
          ..accountId = id
          ..bodyData = jsonEncode({
            'chains': {
              testCitizenScope.value: {
                'scope': testCitizenScope.value,
                'chain': chain,
              },
            },
            'offbank_balances': {cacheKey: '10'},
          }),
      );
    });
    final next = {...chain, 'free_fen': '102'};
    await Future.wait<void>([
      store.writeBalance(testCitizenScope, id, (old) {
        expect(jsonDecode(old!), {
          'scope': testCitizenScope.value,
          'chain': chain,
        });
        return jsonEncode({'scope': testCitizenScope.value, 'chain': next});
      }),
      store.writeOffbankBalance(id, cacheKey, BigInt.from(15)),
    ]);
    final row = await store.read((isar) => isar.balances.getByAccountId(id));
    expect(jsonDecode(row!.bodyData), {
      'chains': {
        testCitizenScope.value: {
          'scope': testCitizenScope.value,
          'chain': next,
        },
      },
      'offbank_balances': {cacheKey: '15'},
    });

    await store.writeBalance(testCitizenScope, id, (_) => null);
    expect(await store.readBalance(testCitizenScope, id), isNull);
    expect(await store.readOffbankBalance(id, cacheKey), BigInt.from(15));
    await store.removeOffbankBalances(id);
    expect(
      await store.read((isar) => isar.balances.getByAccountId(id)),
      isNull,
    );
  });

  test('清算余额按钱包、链、银行和 HTTPS 源站隔离，销户只清本行', () async {
    final store = app_store.UserIsar.instance;
    final wallet = '0x${'11' * 32}', other = '0x${'22' * 32}';
    final genesis = testCitizenScope.network.genesisHash;
    final prefix = '$genesis/A/';
    final first = '${prefix}https://offbank.example';
    final changed = '${prefix}https://offbank.example:9443';
    final second = '$genesis/B/https://offbank.example';
    final anotherChain = '0x${'33' * 32}/A/https://offbank.example';

    await store.writeOffbankBalance(wallet, first, BigInt.one);
    expect(await store.readOffbankBalance(wallet, changed), isNull);
    await store.writeOffbankBalance(wallet, changed, BigInt.two);
    await store.writeOffbankBalance(wallet, second, BigInt.from(3));
    await store.writeOffbankBalance(other, first, BigInt.from(4));
    await store.writeOffbankBalance(wallet, anotherChain, BigInt.from(5));
    expect(await store.readOffbankBalance(wallet, first), BigInt.one);
    expect(await store.readOffbankBalance(wallet, changed), BigInt.two);

    await store.removeOffbankBalance(wallet, prefix);
    expect(await store.readOffbankBalance(wallet, first), isNull);
    expect(await store.readOffbankBalance(wallet, changed), isNull);
    expect(await store.readOffbankBalance(wallet, second), BigInt.from(3));
    expect(await store.readOffbankBalance(other, first), BigInt.from(4));
    expect(await store.readOffbankBalance(wallet, anotherChain), BigInt.from(5));
  });

  test('同一账户的不同SDK空间余额互不覆盖，错误归属原子拒绝', () async {
    final store = app_store.UserIsar.instance;
    const id =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    final first = testCitizenScope;
    final second = CitizenStorageScope(
      first.network,
      '${first.value.substring(0, first.value.lastIndexOf('/') + 1)}${'b' * 32}',
    );
    String body(CitizenStorageScope scope, String free) => jsonEncode({
      'scope': scope.value,
      'chain': {'free_fen': free},
    });
    await store.writeBalance(first, id, (_) => body(first, '1'));
    await store.writeBalance(second, id, (_) => body(second, '2'));
    expect(await store.readBalance(first, id), body(first, '1'));
    expect(await store.readBalance(second, id), body(second, '2'));
    await expectLater(
      store.writeBalance(first, id, (_) => body(second, '3')),
      throwsStateError,
    );
    expect(await store.readBalance(first, id), body(first, '1'));
    expect(await store.readBalance(second, id), body(second, '2'));
    await store.writeBalance(first, id, (_) => null);
    expect(await store.readBalance(first, id), isNull);
    expect(await store.readBalance(second, id), body(second, '2'));
  });

  test('当前四类提案格式关闭重开后完整保留且可重复打开', () async {
    final store = app_store.UserIsar.instance;
    final schemas = <CollectionSchema<dynamic>>[
      app_store.SummarySchema,
      app_store.ProposalListSchema,
      app_store.ProposalSchema,
      app_store.ActionSchema,
      app_store.VersionSchema,
      app_store.BalanceSchema,
    ];
    expect(schemas.take(4).map((schema) => schema.name), [
      'summary',
      'list',
      'proposal',
      'action',
    ]);
    expect(schemas[0].id, 7630605597744450915);
    expect(schemas[1].id, -5742266293228518431);
    expect(schemas[2].id, 7845892132956556269);
    expect(schemas[3].id, -2948318935682215514);
    for (final schema in schemas.take(4)) {
      expect(
        schema.properties.keys.any((name) => name.contains('proposal_id_text')),
        false,
      );
      expect(
        schema
            .properties[schema.name == 'list' ? 'proposal_ids' : 'proposal_id']!
            .type,
        schema.name == 'list' ? IsarType.stringList : IsarType.string,
      );
    }
    expect(schemas[0].indexes['proposal_id']!.unique, false);
    expect(schemas[2].indexes['proposal_id']!.unique, false);
    expect(schemas[3].indexes['proposal_id']!.unique, false);
    final accountA = '0x${'11' * 32}', accountB = '0x${'22' * 32}';
    final summaryBody = jsonEncode({
      'kind': 0,
      'stage': 0,
      'status': 3,
      'title': '原提案',
      'subtitle': '原副标题',
      'list_subtitle': '原列表',
      'icon_kind': 'transfer',
      'updated_at': 123,
    });
    final detailBody = jsonEncode({
      'updated_at': 456,
      'status': 3,
      'detail': {'remark': '原详情'},
    });
    final actionBody = jsonEncode({'remark': '原业务快照', 'amount_fen': '100'});
    // 直接使用当前官方生成schema，断言正文、主键、列表、票数及进度完整重开。 / Directly use the current official generated schema, and the assertions body, primary key, list, number of votes and progress are completely reopened.
    final current = Isar.openSync(
      schemas,
      name: 'citizenapp_user',
      directory: await IsarCoreBootstrap.resolveDirectory(),
      relaxedDurability: false,
    );
    await current.writeTxn(() async {
      await current.collection<app_store.Summary>().importJson([
        {'id': 101, 'proposal_id': '0', 'body_data': summaryBody},
        {'id': 102, 'proposal_id': '7', 'body_data': summaryBody},
      ]);
      await current.collection<app_store.ProposalList>().importJson([
        {
          'id': 201,
          'cid_number': 'LN001-NRC0G-944805165-2026',
          'proposal_ids': ['0', '7'],
          'synced_at': 123,
        },
        {
          'id': 202,
          'cid_number': '另一机构',
          'proposal_ids': ['7', '42'],
          'synced_at': 456,
        },
      ]);
      await current.collection<app_store.Proposal>().importJson([
        {
          'id': 301,
          'proposal_kind': 'transfer',
          'proposal_id': '7',
          'body_data': detailBody,
        },
        {
          'id': 302,
          'proposal_kind': 'upgrade',
          'proposal_id': '7',
          'body_data': detailBody,
        },
        {
          'id': 303,
          'proposal_kind': 'transfer',
          'proposal_id': '0',
          'body_data': detailBody,
        },
      ]);
      await current.collection<app_store.Action>().importJson([
        {
          'id': 401,
          'account_id': accountA,
          'proposal_id': '7',
          'action_kind': 'transfer',
          'proposal_state': 'executed',
          'yes_count': 13,
          'no_count': 2,
          'created_at': 1000,
          'final_at': 1010,
          'snapshot_data': actionBody,
        },
        {
          'id': 402,
          'account_id': accountB,
          'proposal_id': '7',
          'action_kind': 'create',
          'proposal_state': 'voting',
          'yes_count': 1,
          'no_count': 0,
          'created_at': 2000,
          'final_at': null,
          'snapshot_data': actionBody,
        },
      ]);
      await current.versions.put(
        app_store.Version()
          ..rowId = 501
          ..dataKind = 'public_institution'
          ..globalVersion = 'unrelated-original'
          ..provinceData = '{}',
      );
      await current.balances.put(
        app_store.Balance()
          ..rowId = 601
          ..accountId = accountA
          ..bodyData = '{"chain":{"free_fen":"100"}}',
      );
    });
    await current.close();
    for (var round = 0; round < 3; round++) {
      final reopened = await store.db();
      final summaries = await reopened
          .collection<app_store.Summary>()
          .where()
          .findAll();
      expect(summaries.map((row) => row.rowId).toSet(), {101, 102});
      expect(summaries.map((row) => row.proposalId).toSet(), {
        BigInt.zero,
        BigInt.from(7),
      });
      expect(summaries.every((row) => row.bodyData == summaryBody), true);
      final lists = await reopened
          .collection<app_store.ProposalList>()
          .where()
          .findAll();
      expect(lists.map((row) => row.rowId).toSet(), {201, 202});
      final firstList = lists.singleWhere((row) => row.rowId == 201);
      expect(firstList.cidNumber, 'LN001-NRC0G-944805165-2026');
      expect(firstList.proposalIds, [BigInt.zero, BigInt.from(7)]);
      expect(firstList.syncedAt, 123);
      expect(lists.singleWhere((row) => row.rowId == 202).proposalIds, [
        BigInt.from(7),
        BigInt.from(42),
      ]);
      final details = await reopened
          .collection<app_store.Proposal>()
          .where()
          .findAll();
      expect(details.map((row) => row.rowId).toSet(), {301, 302, 303});
      expect(
        details
            .where((row) => row.proposalId == BigInt.from(7))
            .map((row) => row.proposalKind)
            .toSet(),
        {'transfer', 'upgrade'},
      );
      expect(
        details.singleWhere((row) => row.rowId == 303).proposalId,
        BigInt.zero,
      );
      expect(details.every((row) => row.bodyData == detailBody), true);
      final actions = await reopened
          .collection<app_store.Action>()
          .where()
          .findAll();
      expect(actions.map((row) => row.rowId).toSet(), {401, 402});
      expect(
        actions.every(
          (row) =>
              row.proposalId == BigInt.from(7) &&
              row.snapshotData == actionBody,
        ),
        true,
      );
      final actionA = actions.singleWhere((row) => row.accountId == accountA);
      expect(
        (
          actionA.actionKind,
          actionA.proposalState,
          actionA.yesCount,
          actionA.noCount,
          actionA.createdAt,
          actionA.finalAt,
        ),
        ('transfer', 'executed', 13, 2, 1000, 1010),
      );
      final actionB = actions.singleWhere((row) => row.accountId == accountB);
      expect(
        (
          actionB.actionKind,
          actionB.proposalState,
          actionB.yesCount,
          actionB.noCount,
          actionB.createdAt,
          actionB.finalAt,
        ),
        ('create', 'voting', 1, 0, 2000, null),
      );
      expect(
        (await reopened.versions.get(501))!.globalVersion,
        'unrelated-original',
      );
      expect(
        (await reopened.balances.get(601))!.bodyData,
        '{"chain":{"free_fen":"100"}}',
      );
      await reopened.close();
    }
    final huge = (BigInt.one << 127) + BigInt.from(17);
    final upgraded = await store.db();
    await upgraded.writeTxn(() async {
      await upgraded.collection<app_store.Summary>().put(
        app_store.Summary()
          ..proposalId = huge
          ..bodyData = summaryBody,
      );
      await upgraded.collection<app_store.Proposal>().put(
        app_store.Proposal()
          ..proposalKind = 'transfer'
          ..proposalId = huge
          ..bodyData = detailBody,
      );
      await upgraded.collection<app_store.Action>().put(
        app_store.Action()
          ..accountId = accountA
          ..proposalId = huge
          ..actionKind = 'transfer'
          ..proposalState = 'voting'
          ..yesCount = 0
          ..noCount = 0
          ..createdAt = 3000
          ..snapshotData = actionBody,
      );
      final list = (await upgraded.collection<app_store.ProposalList>().get(
        201,
      ))!;
      list.proposalIds = [...list.proposalIds, huge];
      await upgraded.collection<app_store.ProposalList>().put(list);
    });
    await upgraded.close();
    final again = await store.db();
    expect(await again.collection<app_store.Summary>().count(), 3);
    expect(await again.collection<app_store.Proposal>().count(), 4);
    expect(await again.collection<app_store.Action>().count(), 3);
    expect(
      (await again.collection<app_store.Summary>().where().findAll())
          .singleWhere((row) => row.proposalId == huge)
          .bodyData,
      summaryBody,
    );
    expect(
      (await again.collection<app_store.Proposal>().where().findAll())
          .singleWhere((row) => row.proposalId == huge)
          .bodyData,
      detailBody,
    );
    expect(
      (await again.collection<app_store.Action>().where().findAll())
          .singleWhere((row) => row.proposalId == huge)
          .snapshotData,
      actionBody,
    );
    expect(
      (await again.collection<app_store.ProposalList>().get(201))!.proposalIds,
      [BigInt.zero, BigInt.from(7), huge],
    );
  });
}
