// 验证提案读取、存储、投票和失败边界。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../storage/test/database.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_citizen/institution.dart'
    show
        InstitutionChangeInfo,
        InstitutionDetailRow,
        InstitutionProposalInfo,
        kNrc;
import 'package:citizen_citizen/proposal.dart'
    show
        EligibleVoterTicket,
        InternalVoteQueryService,
        InternalVoteService,
        LocalProposalSummary,
        ProposalDetailLocalStore,
        ProposalDetailSnapshot,
        ProposalDisplayMeta,
        ProposalLocalStore,
        ProposalMeta,
        ProposalQueryService,
        ProposalWithDetail;
import 'package:citizen_system/sdk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polkadart/polkadart.dart' show Hasher;

void main() {
  group('服务', _registerServiceTests);
  group('存储', _registerStoreTests);
  group('投票', _registerVoteTests);
}

// 验证最终块提案读取、u128编号、冻结票据及缺失损坏区分。 / Verify the final block proposal reading, u128 number, frozen bill and missing damage distinction.

final signer = Uint8List.fromList(List.filled(32, 1));
final block = CitizenBlockRef(
  hash: '0x${'ab' * 32}',
  number: BigInt.from(50),
  finality: CitizenBlockFinality.finalized,
);
CitizenPreparedTransaction prepared() => CitizenPreparedTransaction(
  preparationId: 'prepared',
  sourceAccountId: signer,
  callDataHash: Uint8List(32),
  bestBlock: block,
  runtimeSpecNumber: 1,
  transactionFormatNumber: 1,
  nonce: BigInt.from(3),
);
CitizenTransactionExecutionCompleted completed({
  CitizenTransactionResolution resolution =
      CitizenTransactionResolution.finalizedSuccess,
  CitizenExecution? execution,
  bool missing = false,
}) => CitizenTransactionExecutionCompleted(
  executionId: 'execution',
  sourceAccountId: signer,
  callDataHash: Uint8List(32),
  transactionHash: Uint8List(32),
  resolution: resolution,
  execution: missing
      ? null
      : execution ??
            CitizenExecution(
              status: CitizenExecutionStatus.success,
              block: block,
              extrinsicIndex: 2,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
  poolRejectionReason: null,
  replacementHash: null,
);
CitizenTransactionExternalSigningPending pending() =>
    CitizenTransactionExternalSigningPending(
      executionId: 'execution',
      sourceAccountId: signer,
      callDataHash: Uint8List(32),
      qrRequest: 'synthetic-qr',
      expiresAt: DateTime.utc(2027),
    );
TestCitizenTransactionFlow flow({
  bool cold = false,
  CitizenTransactionExecutionCompleted? result,
}) => TestCitizenTransactionFlow()
  ..prepare = ((_, _) async => prepared())
  ..execute = ((_) async => cold ? pending() : result ?? completed())
  ..consume = ((_, _) async => result ?? completed())
  ..cancel = ((_) async {});

Uint8List eventBytes({
  int index = 2,
  int event = 8,
  int id = 7,
  bool approve = true,
  int who = 1,
  int phase = 0,
  int body = 0,
  String role = 'DIRECTOR',
}) => Uint8List.fromList([
  4,
  phase,
  if (phase == 0) ...[index, 0, 0, 0],
  26,
  event,
  id,
  ...List.filled(15, 0),
  if (event == 1) ...[body, 0, 0, 0],
  ...List.filled(32, who),
  if (event == 1) ...[utf8.encode(role).length << 2, ...utf8.encode(role)],
  approve ? 1 : 0,
  0,
]);

class Chain extends TestChainReads {
  Uint8List? data;
  Uint8List? events;
  CitizenBlockRef? contextBlock;
  final reads = <CitizenBlockRef>[];
  @override
  Future<CitizenBlockRef> getFinalizedHead() async => block;
  @override
  Future<Uint8List?> getStorage(CitizenBlockRef ref, Uint8List key) async {
    reads.add(ref);
    return data;
  }

  @override
  Future<Uint8List?> getSystemEvents(CitizenBlockRef ref) async {
    reads.add(ref);
    return events;
  }

  @override
  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef ref) =>
      TestSdkBoundary.runtimeContext(contextBlock ?? ref);
}

void _registerServiceTests() {
  test('删除核验只认最终块的空存储结果且透传读取失败', () async {
    final block = CitizenBlockRef(
      hash: '0x${'11' * 32}',
      number: BigInt.from(240),
      finality: CitizenBlockFinality.finalized,
    );
    var fail = false;
    var calls = 0;
    final query = ProposalQueryService(
      getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
      getStorageBatch: (at, keys) async {
        expect(at, same(block));
        expect(keys, hasLength(2));
        calls++;
        if (fail) throw StateError('合成读取失败');
        return [
          Uint8List.fromList([1]),
          null,
        ];
      },
    );
    final ids = [BigInt.one, BigInt.from(2)];
    expect(await query.deletedProposalIds(block, ids), {BigInt.from(2)});
    fail = true;
    await expectLater(query.deletedProposalIds(block, ids), throwsStateError);
    expect(calls, 2);
  });

  test('立法计票只读事件涉及的键及同一最终块', () async {
    final runtime = await TestSdkBoundary.legislateRuntimeContext(block);
    final id = BigInt.from(7);
    final key = runtime
        .storageKey('LegislateVote', 'RepresentativeTallies', [id, 2])
        .join(',');
    final read = <String>[];
    final query = ProposalQueryService(
      getStorageRuntimeContext: TestSdkBoundary.legislateRuntimeContext,
      getStorage: (at, storageKey) async {
        expect(at, same(block));
        final requested = storageKey.join(',');
        read.add(requested);
        return requested == key
            ? Uint8List.fromList([3, 0, 0, 0, 2, 0, 0, 0])
            : null;
      },
    );
    const event = CitizenSystemEvent(
      eventIndex: 0,
      extrinsicIndex: 0,
      pallet: 'LegislateVote',
      name: 'RepresentativeVoteCast',
      fields: {'proposal_id': '7', 'body_index': '2'},
    );
    expect(await query.trackTalliesAt(block, id, [event]), {
      'representative_2_yes': 3,
      'representative_2_no': 2,
    });
    expect(read, [key]);
  });

  final candidateMetadata = Platform.environment['CITIZENSDK_METADATA_OUTPUT'];
  test(
    '公民投票的选举计票只读涉及的候选人和同一最终块',
    () async {
      final hex = File(candidateMetadata!).readAsStringSync().trim();
      final runtime = CitizenRuntimeContext(
        block: block,
        specVersion: 1,
        transactionVersion: 1,
        metadata: Uint8List.fromList([
          for (var i = 2; i < hex.length; i += 2)
            int.parse(hex.substring(i, i + 2), radix: 16),
        ]),
      );
      final id = BigInt.from(7);
      final cid = utf8.encode('CN220');
      final data = <String, Uint8List>{
        runtime.storageKey('CitizenVote', 'ElectionTallyStore', [id]).join(','):
            Uint8List.fromList([5, 0, 0, 0]),
        runtime
            .storageKey('CitizenVote', 'ElectionCandidateTallies', [id, cid])
            .join(','): Uint8List.fromList([4, 0, 0, 0]),
      };
      final read = <String>[];
      final query = ProposalQueryService(
        getStorageRuntimeContext: (at) async {
          expect(at, same(block));
          return runtime;
        },
        getStorage: (at, key) async {
          expect(at, same(block));
          read.add(key.join(','));
          return data[key.join(',')];
        },
      );
      final event = CitizenSystemEvent(
        eventIndex: 0,
        extrinsicIndex: 0,
        pallet: 'CitizenVote',
        name: 'ElectionVoteCast',
        fields: {
          'proposal_id': '7',
          'candidate_subject': {
            'cid_number': cid.map((byte) => '$byte').toList(),
          },
        },
      );
      expect(await query.trackTalliesAt(block, id, [event]), {
        'election_casted': 5,
        'candidate_CN220': 4,
      });
      expect(read, unorderedEquals(data.keys));
    },
    skip: candidateMetadata == null ? '需要本地 Runtime 导出的候选 metadata' : false,
  );

  test('详情按冻结岗位去重批量取名，缺失、失败和错CID不增删票据；列表不取名', () async {
    final fixture =
        jsonDecode(
              File(
                '${Platform.environment['CITIZENCHAIN_ROOT']}/runtime/genesis/gold/permission.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    Uint8List fixtureBytes(String name) {
      final entry = (fixture['cases'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((row) => row['name'] == name);
      final hex = entry['encoded_hex'] as String;
      return Uint8List.fromList([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
    }

    List<int> text(String value) => [
      ...CitizenScale.compact(utf8.encode(value).length),
      ...utf8.encode(value),
    ];
    final institution = kNrc.first;
    final runtime = await TestSdkBoundary.runtimeContext(block);
    final planKey = base64.encode(
      runtime.storageKey('VoteEngine', 'ProposalVotePlans', [BigInt.one]),
    );
    final snapshotKey = base64.encode(
      runtime.storageKey('VoteEngine', 'RoleVoters', [
        BigInt.one,
        (scale: fixtureBytes('role_subject_nrc_committee')),
      ]),
    );
    final roleKey = runtime.storageKey('PublicEntity', 'InstitutionRoles', [
      Uint8List.fromList(utf8.encode(institution.cidNumber)),
      Uint8List.fromList(utf8.encode('COMMITTEE_MEMBER')),
    ]);
    final snapshot = Uint8List.fromList([
      8,
      ...text('CN220-CTZN2-198805200-2026'),
      ...text('CN951-CTZN1-539598435-2026'),
    ]);
    const voters = ['CN220-CTZN2-198805200-2026', 'CN951-CTZN1-539598435-2026'];
    final bindingKeys = [
      for (final person in voters)
        [
          for (final entry in ['AccountIdByCid', 'CidRegistry'])
            runtime.storageKey('Identity', entry, [Uint8List.fromList(utf8.encode(person))]),
        ],
    ];
    final jointKeys = [
      for (final person in voters)
        runtime.storageKey('JointVote', 'JointVotesByTicket', [
          BigInt.one,
          [
            [
              Uint8List.fromList(utf8.encode(institution.cidNumber)),
              Uint8List.fromList(utf8.encode('COMMITTEE_MEMBER')),
            ],
            Uint8List.fromList(utf8.encode(person)),
          ],
        ]),
    ];
    final resultKey = base64.encode(
      runtime.storageKey('JointVote', 'JointVotesByInstitution', [
        BigInt.one,
        Uint8List.fromList(utf8.encode(institution.cidNumber)),
      ]),
    );
    final tallyKey = base64.encode(
      runtime.storageKey('JointVote', 'JointInstitutionTallies', [
        BigInt.one,
        Uint8List.fromList(utf8.encode(institution.cidNumber)),
      ]),
    );
    for (final mode in ['ready', 'missing', 'failed', 'wrongCid']) {
      var roleReads = 0;
      final query = ProposalQueryService(
        block: block,
        getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
        getStorage: (at, key) async {
          expect(at.hash, block.hash);
          final id = base64.encode(key);
          if (id == planKey) {
            return fixtureBytes('vote_plan_resolution_issuance_joint');
          }
          if (id == snapshotKey) return snapshot;
          if (id == resultKey) return Uint8List.fromList([1]);
          if (id == tallyKey) {
            return Uint8List.fromList([1, 0, 0, 0, 1, 0, 0, 0]);
          }
          throw StateError('不应读取当前管理员姓名或额外storage');
        },
        getStorageBatch: (at, keys) async {
          // 身份绑定与联合投票各读两个键，按实际键区分。 / Identify two-key batches by storage keys.
          expect(at.hash, block.hash);
          if (bindingKeys.any((pair) => equals(pair).matches(keys, {}))) {
            return [null, null];
          }
          if (keys.length == 2) {
            expect(keys, jointKeys, reason: '联合投票主键必须为冻结人员CID，不能传当前钱包');
            return [
              Uint8List.fromList([1]),
              Uint8List.fromList([0]),
            ];
          }
          roleReads++;
          expect(at.hash, block.hash);
          expect(keys, hasLength(1), reason: '同岗位两张票据只读一次名称');
          expect(keys.single, roleKey);
          if (mode == 'failed') throw StateError('synthetic role failure');
          return [
            mode == 'missing'
                ? null
                : Uint8List.fromList([
                    ...text(
                      mode == 'wrongCid' ? 'OTHER-CID' : institution.cidNumber,
                    ),
                    ...text('COMMITTEE_MEMBER'),
                    ...text('委员'),
                    0,
                    1,
                    19,
                    0,
                    0,
                    0,
                    // 已停用岗位仍可为历史冻结票据提供名称，不代表当前授予投票资格。 / Disabled positions can still provide names for historical frozen tickets, which does not represent the current voting qualification.
                  ]),
          ];
        },
      );
      final plain = await query.fetchEligibleVoterTickets(
        BigInt.one,
        institution,
      );
      expect(roleReads, 0);
      final named = await query.fetchEligibleVoterTickets(
        BigInt.one,
        institution,
        includeRoleNames: true,
      );
      expect(roleReads, 1);
      expect(
        named.map((ticket) => ticket.ticketKey),
        plain.map((ticket) => ticket.ticketKey),
      );
      expect(named.map((ticket) => ticket.voterAccountId), [null, null]);
      expect(named.map((ticket) => ticket.personCid), [
        'CN220-CTZN2-198805200-2026',
        'CN951-CTZN1-539598435-2026',
      ]);
      for (final ticket in named) {
        expect(ticket.voterRoleName, mode == 'ready' ? '委员' : isNull);
      }
      if (mode == 'ready') {
        for (final status in [0, 2]) {
          final joint = await query.jointInstitutionAt(
            block,
            ProposalMeta(
              proposalId: BigInt.one,
              kind: 1,
              stage: 1,
              status: status,
            ),
            institution,
            named,
          );
          expect(
            joint.tickets.map((ticket) => ticket.personCid),
            named.map((ticket) => ticket.personCid),
          );
          expect(joint.tickets.map((ticket) => ticket.voterAccountId), [
            null,
            null,
          ]);
          expect(joint.votes, {
            named[0].ticketKey: true,
            named[1].ticketKey: false,
          });
          expect(joint.result, true);
          expect(joint.tally, (yes: 1, no: 1));
        }
        expect(roleReads, 1, reason: '联合票据读取不增加展示名称读取');
      }
    }
  });

  test('提案ID列表完整保留u128且拒绝旧宽度', () {
    final id = (BigInt.one << 127) + BigInt.from(19);
    final raw = Uint8List.fromList([4, ...CitizenScale.unsigned(id, 16)]);
    expect(ProposalQueryService.decodeActiveProposalIds(raw), [id]);
    expect(
      ProposalQueryService.decodeActiveProposalIds(
        Uint8List.fromList([4, ...List.filled(8, 0)]),
      ),
      isNull,
    );
  });

  test('绑定块查询，缺失与损坏提案严格区分', () async {
    final chain = Chain(),
        query = (() {
          final reads0 = Chain();
          return ProposalQueryService(
            getSystemEvents: reads0.getSystemEvents,
            getRuntimeContext: reads0.getRuntimeContext,
            getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
            getFinalizedHead: reads0.getFinalizedHead,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
            block: block,
          );
        })();
    expect(await query.fetchProposalMeta(BigInt.from(7)), isNull);
    chain.data = Uint8List.fromList([
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...List.filled(8, 0),
    ]);
    final anchored = ProposalQueryService(
      getSystemEvents: chain.getSystemEvents,
      getRuntimeContext: chain.getRuntimeContext,
      getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
      getFinalizedHead: chain.getFinalizedHead,
      getStorage: chain.getStorage,
      getStorageBatch: chain.getStorageBatch,
      block: block,
    );
    expect((await anchored.fetchProposalMeta(BigInt.from(7)))!.status, 0);
    expect(chain.reads.single, same(block));
    for (final value in [
      <int>[],
      <int>[0],
      [...chain.data!, 0],
      [0, 0, 9, ...chain.data!.skip(3)],
    ]) {
      chain.data = Uint8List.fromList(value);
      await expectLater(
        anchored.fetchProposalMeta(BigInt.from(7)),
        throwsFormatException,
      );
    }
  });
  test('计票、阈值和NextProposalId损坏不伪装成零或缺失', () async {
    final chain = Chain()..data = Uint8List(1),
        query = (() {
          final reads0 = Chain();
          return ProposalQueryService(
            getSystemEvents: reads0.getSystemEvents,
            getRuntimeContext: reads0.getRuntimeContext,
            getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
            getFinalizedHead: reads0.getFinalizedHead,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
            block: block,
          );
        })();
    expect(await query.fetchNextProposalId(), BigInt.from(0));
    final anchored = ProposalQueryService(
      getSystemEvents: chain.getSystemEvents,
      getRuntimeContext: chain.getRuntimeContext,
      getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
      getFinalizedHead: chain.getFinalizedHead,
      getStorage: chain.getStorage,
      getStorageBatch: chain.getStorageBatch,
      block: block,
    );
    await expectLater(anchored.fetchNextProposalId(), throwsFormatException);
    await expectLater(
      anchored.fetchVoteTally(BigInt.from(7)),
      throwsFormatException,
    );
    await expectLater(
      anchored.fetchInternalThresholdSnapshot(BigInt.from(7)),
      throwsFormatException,
    );
  });
  test('真实metadata字段名、稀疏事件索引和交易索引完整保留', () async {
    final chain = Chain()..events = eventBytes();
    final events = await ProposalQueryService(
      getSystemEvents: chain.getSystemEvents,
      getRuntimeContext: chain.getRuntimeContext,
      getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
      getFinalizedHead: chain.getFinalizedHead,
      getStorage: chain.getStorage,
      getStorageBatch: chain.getStorageBatch,
    ).fetchExecutionEvents(completed().execution!);
    expect(events.single.extrinsicIndex, 2);
    expect(events.single.name, 'LegislationOverrideSigned');
    expect((events.single.fields as Map)['approve'], true);
    expect(chain.reads.single, same(block));
  });
  test('坏Phase、截断、尾随字节及metadata块不符立即失败', () async {
    for (final value in [
      eventBytes(phase: 3),
      eventBytes().sublist(0, 10),
      Uint8List.fromList([...eventBytes(), 0]),
    ]) {
      final chain = Chain()..events = value;
      await expectLater(
        ProposalQueryService(
          getSystemEvents: chain.getSystemEvents,
          getRuntimeContext: chain.getRuntimeContext,
          getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
          getFinalizedHead: chain.getFinalizedHead,
          getStorage: chain.getStorage,
          getStorageBatch: chain.getStorageBatch,
        ).fetchExecutionEvents(completed().execution!),
        throwsA(anything),
      );
    }
    final chain = Chain()
      ..events = eventBytes()
      ..contextBlock = CitizenBlockRef(
        hash: 'other',
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      );
    await expectLater(
      ProposalQueryService(
        getSystemEvents: chain.getSystemEvents,
        getRuntimeContext: chain.getRuntimeContext,
        getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
        getFinalizedHead: chain.getFinalizedHead,
        getStorage: chain.getStorage,
        getStorageBatch: chain.getStorageBatch,
      ).fetchExecutionEvents(completed().execution!),
      throwsStateError,
    );
  });
}

void _registerStoreTests() {
  group('proposal_local_store_test', _registerLocal);
  group('proposal_detail_local_store_test', _registerDetail);
}

// 验证提案摘要、机构索引及最终游标的并发持久状态。 / Verify concurrent persistent state for proposal summaries, institution indices, and the finalized cursor.

void _registerLocal() {
  useIsolatedIsar();
  TestWidgetsFlutterBinding.ensureInitialized();
  final nationalCouncil = kNrc.first;

  test('空提案流保留最终区块进度且与其他钱包隔离', () async {
    final store = ProposalLocalStore.instance;
    final key = ProposalLocalStore.feedKey('chain-a', 'wallet-a');
    CitizenBlockRef block(int height, [String hash = 'block']) =>
        CitizenBlockRef(
          hash: hash,
          number: BigInt.from(height),
          finality: CitizenBlockFinality.finalized,
        );
    expect(await store.readFeed(key), isNull);
    await store.saveFeed(key: key, block: block(12), summaries: []);
    final saved = (await store.readFeed(key))!;
    expect(saved.ids, isEmpty);
    expect(saved.finalizedHeight, BigInt.from(12));
    expect(saved.finalizedHash, 'block');
    await store.saveFeed(key: key, block: block(11), summaries: []);
    expect((await store.readFeed(key))!.finalizedHeight, BigInt.from(12));
    await expectLater(
      store.saveFeed(key: key, block: block(12, 'other'), summaries: []),
      throwsStateError,
    );
    expect(
      await store.readFeed(ProposalLocalStore.feedKey('chain-a', 'wallet-b')),
      isNull,
    );
  });

  test('已核验删除保留较新游标及并发加入的提案，机构缓存不覆盖提案状态', () async {
    final store = ProposalLocalStore.instance;
    final key = ProposalLocalStore.feedKey('chain', null);
    CitizenBlockRef at(int height) => CitizenBlockRef(
      hash: 'block-$height',
      number: BigInt.from(height),
      finality: CitizenBlockFinality.finalized,
    );
    LocalProposalSummary item(int id, int status) =>
        LocalProposalSummary.fromProposal(
          ProposalWithDetail(
            meta: ProposalMeta(
              proposalId: BigInt.from(id),
              kind: 0,
              stage: 0,
              status: status,
            ),
          ),
          detailPending: status == 3,
        );
    final terminal = item(1, 3);
    final fresh = item(2, 0);
    await store.saveFeed(key: key, block: at(1), summaries: [terminal]);
    await store.putInstitutionIndex('institution', [terminal.proposalId]);
    await store.upsertSummaries([item(1, 0)]);
    final stored = await store.readSummariesForIds([terminal.proposalId]);
    expect(stored.single.status, 3);
    expect(stored.single.detailPending, true);
    await store.saveFeed(
      key: key,
      block: at(2),
      summaries: [fresh],
      added: [fresh.proposalId],
    );
    await store.removeConfirmed({terminal.proposalId});
    await store.saveFeed(key: key, block: at(3), summaries: [terminal]);
    final index = (await store.readFeed(key))!;
    expect(index.finalizedHeight, BigInt.from(3));
    expect(index.ids, [fresh.proposalId]);
    expect((await store.readInstitutionIndex('institution'))?.ids, isEmpty);
    expect(await store.readSummariesForIds([terminal.proposalId]), isEmpty);
  });

  test('提案摘要按 ID 持久化读取', () async {
    final summary = LocalProposalSummary.fromProposal(
      ProposalWithDetail(
        meta: ProposalMeta(
          proposalId: BigInt.from(12),
          kind: 1,
          stage: 1,
          status: 0,
          internalCode: 'NRC',
          actorCidNumber: nationalCouncil.cidNumber,
          executionAccountId: Uint8List(32),
          subjectCidNumbers: const ['LN001-NRC0G-000000001-2026'],
          displayMeta: ProposalDisplayMeta(
            year: 2026,
            seqInYear: BigInt.from(3),
          ),
        ),
      ),
      institution: nationalCouncil,
    );

    await ProposalLocalStore.instance.upsertSummaries([summary]);

    final page = await ProposalLocalStore.instance.readSummariesForIds([
      BigInt.from(12),
    ]);

    expect(page, hasLength(1));
    expect(page.single.proposalId, BigInt.from(12));
    expect(page.single.displayId, '2026000003');
    expect(page.single.fullName, nationalCouncil.fullName);
    expect(page.single.subjectCidNumbers, ['LN001-NRC0G-000000001-2026']);
  });

  test('提案摘要按机构索引持久化读取', () async {
    final summary = LocalProposalSummary.fromProposal(
      ProposalWithDetail(
        meta: ProposalMeta(
          proposalId: BigInt.from(33),
          kind: 0,
          stage: 0,
          status: 1,
          internalCode: 'NRC',
          actorCidNumber: nationalCouncil.cidNumber,
          executionAccountId: Uint8List(32),
          displayMeta: ProposalDisplayMeta(
            year: 2026,
            seqInYear: BigInt.from(9),
          ),
        ),
      ),
      institution: nationalCouncil,
    );

    await ProposalLocalStore.instance.upsertSummaries([summary]);
    await ProposalLocalStore.instance.putInstitutionIndex(
      nationalCouncil.cidNumber,
      [BigInt.from(33)],
    );

    final list = await ProposalLocalStore.instance.readInstitutionSummaries(
      nationalCouncil.cidNumber,
    );

    expect(list, hasLength(1));
    expect(list.single.proposalId, BigInt.from(33));
    expect(list.single.status, 1);
    expect(
      await ProposalLocalStore.instance.isInstitutionIndexFresh(
        nationalCouncil.cidNumber,
      ),
      isTrue,
    );
  });
}

// 验证提案详情持久化、冻结岗位票据及种类隔离。 / Verify the persistence of the details of the proposal, freeze the post bills and types of isolation.

void _registerDetail() {
  test('最终块状态更新只替换计票值，保留正文和冻结岗位票据', () async {
    final id = BigInt.from(23);
    final snapshot = ProposalDetailSnapshot(
      proposalId: id,
      proposalKind: 'runtime_upgrade',
      updatedAt: 1,
      status: 0,
      yesCount: 2,
      noCount: 0,
      detail: {'reason': '本机正文'},
    );
    final ticket = EligibleVoterTicket(
      voterAccountId: 'account',
      personCid: 'person-A',
      cidNumber: 'institution',
      voterRoleCode: 'COMMITTEE_MEMBER',
    );
    final state = ProposalMeta(proposalId: id, kind: 1, stage: 1, status: 3);
    final updated = snapshot.withState(
      state,
      tally: (yes: 3, no: 1),
      tickets: [ticket],
      votes: {ticket.ticketKey: true},
    );
    final store = ProposalDetailLocalStore.instance;
    await store.put(updated);
    final restored = (await store.read('runtime_upgrade', id))!;
    expect(restored.status, 3);
    expect(restored.yesCount, 3);
    expect(restored.noCount, 1);
    expect(restored.detail, snapshot.detail);
    expect(restored.voterTickets.single.ticketKey, ticket.ticketKey);
    expect(restored.adminVotes[ticket.ticketKey], isTrue);
  });

  test('机构人员未绑定钱包仍保留冻结票据和已投记录', () {
    const ticket = EligibleVoterTicket(
      voterAccountId: null,
      personCid: 'person-A',
      cidNumber: 'institution',
      voterRoleCode: 'COMMITTEE_MEMBER',
    );
    final id = BigInt.from(24);
    final original =
        ProposalDetailSnapshot(
          proposalId: id,
          proposalKind: 'transfer',
          updatedAt: 1,
        ).withState(
          ProposalMeta(proposalId: id, kind: 0, stage: 0, status: 0),
          tickets: [ticket],
          votes: {ticket.ticketKey: true},
        );
    final restored = ProposalDetailSnapshot.fromJsonString(
      jsonEncode(original.toJson()),
      proposalKind: 'transfer',
      proposalId: id,
    )!;
    expect(restored.voterTickets.single.personCid, 'person-A');
    expect(restored.voterTickets.single.voterAccountId, isNull);
    expect(restored.adminVotes[ticket.ticketKey], isTrue);
  });

  test('缺少人员CID的旧机构缓存失效，不从钱包倒推身份', () {
    final snapshot = ProposalDetailSnapshot(
      proposalId: BigInt.one,
      proposalKind: 'transfer',
      updatedAt: 1,
      extra: const {
        'voter_tickets': [
          {
            'account_id': 'wallet',
            'cid_number': 'institution',
            'role_code': 'MEMBER',
          },
        ],
      },
    );
    expect(
      ProposalDetailSnapshot.fromJsonString(
        jsonEncode(snapshot.toJson()),
        proposalKind: 'transfer',
        proposalId: BigInt.one,
      ),
      isNull,
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  test('政策详情和完整状态指纹经通用缓存保存，计票更新不改业务正文', () async {
    final info = InstitutionChangeInfo(
      proposalId: BigInt.from(91),
      actorCidNumber: 'LN001-CGOV0-944805165-2026',
      action: 5,
      rows: [
        const InstitutionDetailRow('完整替换原生权限', 'R_POLICY'),
        InstitutionDetailRow('期望机构状态指纹', '0x${'09' * 32}', copyable: true),
      ],
    );
    final snapshot = ProposalDetailSnapshot(
      proposalId: info.proposalId,
      proposalKind: 'institution_multisig',
      updatedAt: 1,
      status: 0,
      threshold: 2,
      detail: info.toJson(),
    );
    await ProposalDetailLocalStore.instance.put(snapshot);
    final saved = (await ProposalDetailLocalStore.instance.read(
      'institution_multisig',
      info.proposalId,
    ))!;
    expect(
      InstitutionProposalInfo.fromJson(
        testCitizenNetwork,
        info.proposalId,
        saved.detail,
      )?.toJson(),
      info.toJson(),
    );
    final changed = saved.withState(
      ProposalMeta(proposalId: info.proposalId, kind: 0, stage: 0, status: 1),
      tally: (yes: 2, no: 0),
    );
    expect(changed.detail, saved.detail);
    expect(changed.threshold, 2);
  });

  test('同一钱包的岗位票据键完整保留CID和岗位大小写，不按地址去重', () async {
    final account = '0x${'ab' * 32}';
    final first = 'TEST-CID:COMMITTEE_MEMBER:$account';
    final second = 'TEST-CID:DIRECTOR:$account';
    final snapshot = ProposalDetailSnapshot(
      proposalId: BigInt.from(78),
      proposalKind: 'transfer',
      updatedAt: 1,
      admins: [account],
      adminVotes: {first: true, second: false},
    );
    await ProposalDetailLocalStore.instance.put(snapshot);
    final loaded = await ProposalDetailLocalStore.instance.read(
      'transfer',
      BigInt.from(78),
    );
    expect(loaded!.adminVotes, {first: true, second: false});
    expect(loaded.admins, [account]);
  });

  test('提案详情快照可持久化管理员投票和业务详情', () async {
    final snapshot = ProposalDetailSnapshot(
      proposalId: BigInt.from(77),
      proposalKind: 'transfer',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      status: 0,
      yesCount: 2,
      noCount: 1,
      threshold: 6,
      admins: const ['aa', 'bb'],
      adminVotes: const {'aa': true, 'bb': null},
      pendingPublicKeys: const ['bb'],
      detail: const {'kind': 'transfer', 'amount_fen': '12300'},
    );

    await ProposalDetailLocalStore.instance.put(snapshot);

    final loaded = await ProposalDetailLocalStore.instance.read(
      'transfer',
      BigInt.from(77),
    );

    expect(loaded, isNotNull);
    expect(loaded!.proposalId, BigInt.from(77));
    expect(loaded.adminVotes['aa'], isTrue);
    expect(loaded.adminVotes['bb'], isNull);
    expect(loaded.detail['amount_fen'], '12300');
    expect(loaded.isFresh(ProposalDetailLocalStore.activeTtl), isTrue);
  });

  test('相同提案号按种类隔离，覆盖本种类不影响另一种类', () async {
    final store = ProposalDetailLocalStore.instance;
    for (final kind in ['transfer', 'institution_multisig', 'personal']) {
      await store.put(
        ProposalDetailSnapshot(
          proposalId: BigInt.from(77),
          proposalKind: kind,
          updatedAt: 1,
          status: 0,
          detail: {'kind': kind},
        ),
      );
    }
    await store.put(
      ProposalDetailSnapshot(
        proposalId: BigInt.from(77),
        proposalKind: 'transfer',
        updatedAt: 2,
        status: 1,
        detail: {'amount_fen': '12300'},
      ),
    );
    final transfer = (await store.read('transfer', BigInt.from(77)))!;
    final institution = (await store.read(
      'institution_multisig',
      BigInt.from(77),
    ))!;
    expect(transfer.updatedAt, 2);
    expect(transfer.isFinal, true);
    expect(transfer.detail['amount_fen'], '12300');
    expect(institution.updatedAt, 1);
    expect(institution.isFinal, false);
    expect(institution.detail['kind'], 'institution_multisig');
    final personal = (await store.read('personal', BigInt.from(77)))!;
    expect(personal.detail['kind'], 'personal');
    expect(personal.updatedAt, 1);
    expect(await store.read('transfer', BigInt.from(78)), isNull);
  });
}

void _registerVoteTests() {
  group('internal_vote_query_service_test', _registerQuery);
  group('internal_vote_service_test', _registerService);
}

// 验证准确机构岗位票据键、批量读取及缺项或坏数据拒绝。 / Verify the accurate institutional position ticket key, batch reading and missing items or bad data rejection.

final queryBlock = CitizenBlockRef(
  hash: 'block',
  number: BigInt.one,
  finality: CitizenBlockFinality.finalized,
);
final account = '0x${'01' * 32}';

class QueryChain extends TestChainReads {
  Uint8List? value;
  int heads = 0, batches = 0;
  bool short = false;
  Uint8List? key;
  final refs = <CitizenBlockRef>[];
  @override
  Future<CitizenBlockRef> getFinalizedHead() async {
    heads++;
    return queryBlock;
  }

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef ref, Uint8List bytes) async {
    refs.add(ref);
    key = bytes;
    return value;
  }

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef ref,
    List<Uint8List> keys,
  ) async {
    refs.add(ref);
    batches++;
    return List.filled(short ? 0 : keys.length, value);
  }
}

void _registerQuery() {
  const personCid = 'CN220-CTZN2-198805200-2026';
  const cid = 'CID-A';
  const role = 'DIRECTOR';
  const ticket = EligibleVoterTicket(
    voterAccountId: null,
    cidNumber: cid,
    voterRoleCode: role,
    personCid: personCid,
  );
  test('缺失、赞成与反对严格按SCALE bool读取，确认查询不换链头', () async {
    final chain = QueryChain(),
        query = (() {
          final reads0 = QueryChain();
          return InternalVoteQueryService(
            getFinalizedHead: reads0.getFinalizedHead,
            getRuntimeContext: TestSdkBoundary.runtimeContext,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
            block: queryBlock,
          );
        })();
    expect(
      await query.fetchInstitutionTicketVote(BigInt.from(7), cid, role, personCid),
      null,
    );
    for (final value in [0, 1]) {
      chain.value = Uint8List.fromList([value]);
      expect(
        await InternalVoteQueryService(
          getFinalizedHead: chain.getFinalizedHead,
          getRuntimeContext: TestSdkBoundary.runtimeContext,
          getStorage: chain.getStorage,
          getStorageBatch: chain.getStorageBatch,
          block: queryBlock,
        ).fetchInstitutionTicketVote(
          BigInt.from(7),
          cid,
          role,
          personCid,
        ),
        value == 1,
      );
    }
    expect(chain.heads, 0);
    expect(chain.refs.every((r) => identical(r, queryBlock)), true);
  });
  for (final bytes in [
    <int>[],
    <int>[2],
    <int>[1, 0],
  ]) {
    test('坏投票$bytes不会被当成未投票', () async {
      final chain = QueryChain()..value = Uint8List.fromList(bytes);
      await expectLater(
        InternalVoteQueryService(
          getFinalizedHead: chain.getFinalizedHead,
          getRuntimeContext: TestSdkBoundary.runtimeContext,
          getStorage: chain.getStorage,
          getStorageBatch: chain.getStorageBatch,
        ).fetchInstitutionTicketVote(
          BigInt.from(7),
          cid,
          role,
          personCid,
        ),
        throwsFormatException,
      );
    });
  }
  test('机构票据包含机构CID、岗位及人员CID，文本按UTF-8编码', () async {
    final chain = QueryChain();
    await InternalVoteQueryService(
      getFinalizedHead: chain.getFinalizedHead,
      getRuntimeContext: TestSdkBoundary.runtimeContext,
      getStorage: chain.getStorage,
      getStorageBatch: chain.getStorageBatch,
    ).fetchInstitutionTicketVote(
      BigInt.from(7),
      '机构',
      '岗位',
      'CN220-CTZN2-198805200-2026',
    );
    final suffix = [
      2,
      utf8.encode('机构').length << 2,
      ...utf8.encode('机构'),
      utf8.encode('岗位').length << 2,
      ...utf8.encode('岗位'),
      utf8.encode(personCid).length << 2,
      ...utf8.encode(personCid),
    ];
    expect(chain.key!.sublist(chain.key!.length - suffix.length), suffix);
  });
  test('批量按100分块，仅一次选链头且保持重复机构票据去重', () async {
    final chain = QueryChain()..value = Uint8List.fromList([0]);
    final tickets = List.generate(
      201,
      (i) => EligibleVoterTicket(
        voterAccountId: null,
        cidNumber: cid,
        voterRoleCode: '$role-$i',
        personCid: personCid,
      ),
    );
    final result = await InternalVoteQueryService(
      getFinalizedHead: chain.getFinalizedHead,
      getRuntimeContext: TestSdkBoundary.runtimeContext,
      getStorage: chain.getStorage,
      getStorageBatch: chain.getStorageBatch,
    ).fetchTicketVotesBatch(BigInt.from(7), [...tickets, tickets.first]);
    expect(result.length, 201);
    expect(chain.batches, 3);
    expect(chain.heads, 1);
    expect(result.values.every((x) => x == false), true);
  });
  test('批量响应缺件必须失败，不越界或制造null', () async {
    await expectLater(
      (() {
        final reads0 = QueryChain()..short = true;
        return InternalVoteQueryService(
          getFinalizedHead: reads0.getFinalizedHead,
          getRuntimeContext: TestSdkBoundary.runtimeContext,
          getStorage: reads0.getStorage,
          getStorageBatch: reads0.getStorageBatch,
        );
      })().fetchTicketVotesBatch(BigInt.from(7), [ticket]),
      throwsFormatException,
    );
  });
  test('坏账户、空岗位和负提案号在读取前拒绝', () async {
    final chain = QueryChain(),
        query = (() {
          final reads0 = QueryChain();
          return InternalVoteQueryService(
            getFinalizedHead: reads0.getFinalizedHead,
            getRuntimeContext: TestSdkBoundary.runtimeContext,
            getStorage: reads0.getStorage,
            getStorageBatch: reads0.getStorageBatch,
          );
        })();
    await expectLater(
      query.fetchAdminVote(BigInt.from(7), '01'),
      throwsFormatException,
    );
    await expectLater(
      InternalVoteQueryService(
        getFinalizedHead: chain.getFinalizedHead,
        getRuntimeContext: TestSdkBoundary.runtimeContext,
        getStorage: chain.getStorage,
        getStorageBatch: chain.getStorageBatch,
      ).fetchInstitutionTicketVote(BigInt.from(7), 'CID', '', account),
      throwsArgumentError,
    );
    await expectLater(
      InternalVoteQueryService(
        getFinalizedHead: chain.getFinalizedHead,
        getRuntimeContext: TestSdkBoundary.runtimeContext,
        getStorage: chain.getStorage,
        getStorageBatch: chain.getStorageBatch,
      ).fetchAdminVote(BigInt.from(-1), account),
      throwsArgumentError,
    );
    expect(chain.refs, isEmpty);
  });
}

// 验证当前签名账户的内部投票及执行事件，取消或未知结果不重播。 / Verify the internal voting and execution events of the current signed account, and cancel or unknown results will not be replayed.

final _voteSigner = Uint8List.fromList(List.filled(32, 1));
final _voteBlock = CitizenBlockRef(
  hash: '0x${'ab' * 32}',
  number: BigInt.from(50),
  finality: CitizenBlockFinality.finalized,
);
CitizenPreparedTransaction _votePrepared() => CitizenPreparedTransaction(
  preparationId: 'prepared',
  sourceAccountId: _voteSigner,
  callDataHash: Uint8List(32),
  bestBlock: _voteBlock,
  runtimeSpecNumber: 1,
  transactionFormatNumber: 1,
  nonce: BigInt.from(3),
);
CitizenTransactionExecutionCompleted _voteCompleted({
  CitizenTransactionResolution resolution =
      CitizenTransactionResolution.finalizedSuccess,
  CitizenExecution? execution,
  bool missing = false,
}) => CitizenTransactionExecutionCompleted(
  executionId: 'execution',
  sourceAccountId: _voteSigner,
  callDataHash: Uint8List(32),
  transactionHash: Uint8List(32),
  resolution: resolution,
  execution: missing
      ? null
      : execution ??
            CitizenExecution(
              status: CitizenExecutionStatus.success,
              block: _voteBlock,
              extrinsicIndex: 2,
              dispatchVariant: null,
              palletIndex: null,
              errorIndex: null,
            ),
  poolRejectionReason: null,
  replacementHash: null,
);
CitizenTransactionExternalSigningPending _votePending() =>
    CitizenTransactionExternalSigningPending(
      executionId: 'execution',
      sourceAccountId: _voteSigner,
      callDataHash: Uint8List(32),
      qrRequest: 'synthetic-qr',
      expiresAt: DateTime.utc(2027),
    );
TestCitizenTransactionFlow _voteFlow({
  bool cold = false,
  CitizenTransactionExecutionCompleted? result,
}) => TestCitizenTransactionFlow()
  ..prepare = ((_, _) async => _votePrepared())
  ..execute = ((_) async => cold ? _votePending() : result ?? _voteCompleted())
  ..consume = ((_, _) async => result ?? _voteCompleted())
  ..cancel = ((_) async {});

/// 按 SDK 所属 V15 Runtime 金标的布局构造独立事件输入。 / Construct independent event input according to the layout of V15 Runtime golden fixtures belonging to the SDK.
/// 历史票据键不参与此事件的who；who始终是当前交易签名账户。 / The historical bill key is not involved in this event; who is always the current transaction signature account.
Uint8List voteEvents({
  bool joint = false,
  String? role = 'DIRECTOR',
  String cid = 'CID-A',
  int who = 1,
  int id = 7,
  int index = 2,
  int phase = 0,
  bool approve = true,
  bool twice = false,
}) {
  final row = <int>[
    phase,
    if (phase == 0) ...[index, 0, 0, 0],
    joint ? 21 : 20,
    0,
    id,
    ...List.filled(15, 0),
    if (joint) ...[utf8.encode(cid).length << 2, ...utf8.encode(cid)],
    ...List.filled(32, who),
    if (!joint) role == null ? 0 : 1,
    if (role != null) ...[utf8.encode(role).length << 2, ...utf8.encode(role)],
    approve ? 1 : 0,
    0,
  ];
  return Uint8List.fromList([twice ? 8 : 4, ...row, if (twice) ...row]);
}

class _InternalVoteChain extends TestChainReads {
  Uint8List? events;
  String? cid = 'CID-A';
  int heads = 0;
  CitizenBlockRef? contextBlock;
  final reads = <CitizenBlockRef>[];
  @override
  Future<CitizenBlockRef> getFinalizedHead() async {
    heads++;
    throw StateError('不得重新选链头');
  }

  @override
  Future<Uint8List?> getSystemEvents(CitizenBlockRef ref) async {
    reads.add(ref);
    return events;
  }

  @override
  Future<CitizenRuntimeContext> getRuntimeContext(CitizenBlockRef ref) =>
      TestSdkBoundary.runtimeContext(contextBlock ?? ref);
  @override
  Future<Uint8List?> getStorage(CitizenBlockRef ref, Uint8List key) async {
    reads.add(ref);
    // 只交付真实提案元数据；若实现再用签名公钥查历史票据，此夹具立即失败。 / Only deliver the real proposal metadata; if the signature public key is used to check the historical bills, this fixtures will fail immediately.
    expect(key.sublist(0, 16), Hasher.twoxx128.hashString('VoteEngine'));
    expect(key.sublist(16, 32), Hasher.twoxx128.hashString('Proposals'));
    expect(key.sublist(key.length - 16), [7, ...List.filled(15, 0)]);
    return Uint8List.fromList([
      0,
      0,
      0,
      0,
      cid == null ? 0 : 1,
      if (cid != null) ...[utf8.encode(cid!).length << 2, ...utf8.encode(cid!)],
      0,
      0,
      ...List.filled(8, 0),
    ]);
  }
}

void _registerService() {
  for (final cold in [false, true]) {
    test('换绑后当前签名人投票冷热签，不猜历史票据主键：$cold', () async {
      final tx = _voteFlow(cold: cold);
      final chain = _InternalVoteChain()..events = voteEvents();
      final result =
          await InternalVoteService(
            buildCall: _buildCall,
            queryFactory: (block) => ProposalQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: chain.getRuntimeContext,
              getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            prepareTransaction: tx.prepareTransaction,
            executePreparedTransaction: tx.executePreparedTransaction,
            cancelPreparedTransactionExecution:
                tx.cancelPreparedTransactionExecution,
            consumePreparedTransactionQrResponse:
                tx.consumePreparedTransactionQrResponse,
          ).submit(
            proposalId: BigInt.from(7),
            approve: true,
            actorCidNumber: 'CID-A',
            voterRoleCode: 'DIRECTOR',
            signerPublicKey: _voteSigner,
            externalSigning: (_) async => 'synthetic-response',
          );
      expect(result.blockHash, _voteBlock.hash);
      expect(result.usedNonce, 3);
      expect(chain.heads, 0);
      expect(chain.reads.length, 2);
      expect(chain.reads.every((ref) => identical(ref, _voteBlock)), true);
      expect(tx.consumeCount, cold ? 1 : 0);
      expect(tx.callData!.last, 1);
      expect(tx.callData![18], 1);
    });
    for (final fields in [
      (null, 'DIRECTOR'),
      ('CID-A', null),
      ('', 'DIRECTOR'),
      ('CID-A', ''),
      ('CID-A', 'x' * 65),
    ]) {
      test('机构参数$fields在SDK准备前失败', () async {
        final tx = _voteFlow();
        await expectLater(
          (() {
            final reads0 = _InternalVoteChain();
            return InternalVoteService(
              buildCall: _buildCall,
              queryFactory: (block) => ProposalQueryService(
                block: block,
                getSystemEvents: reads0.getSystemEvents,
                getRuntimeContext: reads0.getRuntimeContext,
                getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
                getFinalizedHead: reads0.getFinalizedHead,
                getStorage: reads0.getStorage,
                getStorageBatch: reads0.getStorageBatch,
              ),
              prepareTransaction: tx.prepareTransaction,
              executePreparedTransaction: tx.executePreparedTransaction,
              cancelPreparedTransactionExecution:
                  tx.cancelPreparedTransactionExecution,
              consumePreparedTransactionQrResponse:
                  tx.consumePreparedTransactionQrResponse,
            );
          })().submit(
            proposalId: BigInt.from(7),
            approve: true,
            actorCidNumber: fields.$1,
            voterRoleCode: fields.$2,
            signerPublicKey: _voteSigner,
            externalSigning: (_) async => null,
          ),
          throwsArgumentError,
        );
        expect(tx.prepareCount, 0);
      });
    }
    for (final bad in [
      'missing',
      'direction',
      'signer',
      'proposal',
      'role',
      'index',
      'phase',
      'twice',
      'cid',
      'context',
    ]) {
      test('内部投票事件或提案$bad不匹配不能成功：$cold', () async {
        final chain = _InternalVoteChain()
          ..events = bad == 'missing'
              ? Uint8List.fromList([0])
              : voteEvents(
                  approve: bad != 'direction',
                  who: bad == 'signer' ? 2 : 1,
                  id: bad == 'proposal' ? 8 : 7,
                  role: bad == 'role' ? 'OTHER' : 'DIRECTOR',
                  index: bad == 'index' ? 3 : 2,
                  phase: bad == 'phase' ? 1 : 0,
                  twice: bad == 'twice',
                );
        if (bad == 'cid') chain.cid = 'CID-B';
        if (bad == 'context') {
          chain.contextBlock = CitizenBlockRef(
            hash: 'other',
            number: BigInt.one,
            finality: CitizenBlockFinality.finalized,
          );
        }
        await expectLater(
          (() {
            final reads0 = _voteFlow(cold: cold);
            return InternalVoteService(
              buildCall: _buildCall,
              queryFactory: (block) => ProposalQueryService(
                block: block,
                getSystemEvents: chain.getSystemEvents,
                getRuntimeContext: chain.getRuntimeContext,
                getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
                getFinalizedHead: chain.getFinalizedHead,
                getStorage: chain.getStorage,
                getStorageBatch: chain.getStorageBatch,
              ),
              prepareTransaction: reads0.prepareTransaction,
              executePreparedTransaction: reads0.executePreparedTransaction,
              cancelPreparedTransactionExecution:
                  reads0.cancelPreparedTransactionExecution,
              consumePreparedTransactionQrResponse:
                  reads0.consumePreparedTransactionQrResponse,
            );
          })().submit(
            proposalId: BigInt.from(7),
            actorCidNumber: 'CID-A',
            voterRoleCode: 'DIRECTOR',
            approve: true,
            signerPublicKey: _voteSigner,
            externalSigning: (_) async => 'synthetic-response',
          ),
          throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
        );
      });
    }
    for (final cancel in [true, false]) {
      test('冷签取消或回调异常取消pending且不重播：$cancel', () async {
        final tx = _voteFlow(cold: true);
        await expectLater(
          (() {
            final reads0 = _InternalVoteChain();
            return InternalVoteService(
              buildCall: _buildCall,
              queryFactory: (block) => ProposalQueryService(
                block: block,
                getSystemEvents: reads0.getSystemEvents,
                getRuntimeContext: reads0.getRuntimeContext,
                getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
                getFinalizedHead: reads0.getFinalizedHead,
                getStorage: reads0.getStorage,
                getStorageBatch: reads0.getStorageBatch,
              ),
              prepareTransaction: tx.prepareTransaction,
              executePreparedTransaction: tx.executePreparedTransaction,
              cancelPreparedTransactionExecution:
                  tx.cancelPreparedTransactionExecution,
              consumePreparedTransactionQrResponse:
                  tx.consumePreparedTransactionQrResponse,
            );
          })().submit(
            proposalId: BigInt.from(7),
            actorCidNumber: 'CID-A',
            voterRoleCode: 'DIRECTOR',
            approve: false,
            signerPublicKey: _voteSigner,
            externalSigning: (_) async {
              if (cancel) return null;
              throw StateError('合成回调失败');
            },
          ),
          throwsStateError,
        );
        expect(tx.cancelCount, 1);
        expect(tx.consumeCount, 0);
        expect(tx.executeCount, 1);
      });
    }
  }
  for (final resolution in CitizenTransactionResolution.values.where(
    (x) => x != CitizenTransactionResolution.finalizedSuccess,
  )) {
    test('执行非成功终态不查询业务记录：$resolution', () async {
      final chain = _InternalVoteChain();
      await expectLater(
        (() {
          final reads0 = _voteFlow(
            result: _voteCompleted(resolution: resolution),
          );
          return InternalVoteService(
            buildCall: _buildCall,
            queryFactory: (block) => ProposalQueryService(
              block: block,
              getSystemEvents: chain.getSystemEvents,
              getRuntimeContext: chain.getRuntimeContext,
              getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
              getFinalizedHead: chain.getFinalizedHead,
              getStorage: chain.getStorage,
              getStorageBatch: chain.getStorageBatch,
            ),
            prepareTransaction: reads0.prepareTransaction,
            executePreparedTransaction: reads0.executePreparedTransaction,
            cancelPreparedTransactionExecution:
                reads0.cancelPreparedTransactionExecution,
            consumePreparedTransactionQrResponse:
                reads0.consumePreparedTransactionQrResponse,
          );
        })().submit(
          proposalId: BigInt.from(7),
          actorCidNumber: 'CID-A',
          voterRoleCode: 'DIRECTOR',
          approve: true,
          signerPublicKey: _voteSigner,
          externalSigning: (_) async => null,
        ),
        throwsStateError,
      );
      expect(chain.reads, isEmpty);
    });
  }
  test('准备与未知执行异常原样传播，禁止重签或自动取消广播', () async {
    for (final stage in ['prepare', 'execute']) {
      final failure = StateError('合成未知结果'), tx = _voteFlow();
      if (stage == 'prepare') {
        tx.prepare = (_, _) async => throw failure;
      } else {
        tx.execute = (_) async => throw failure;
      }
      await expectLater(
        (() {
          final reads0 = _InternalVoteChain();
          return InternalVoteService(
            buildCall: _buildCall,
            queryFactory: (block) => ProposalQueryService(
              block: block,
              getSystemEvents: reads0.getSystemEvents,
              getRuntimeContext: reads0.getRuntimeContext,
              getStorageRuntimeContext: TestSdkBoundary.runtimeContext,
              getFinalizedHead: reads0.getFinalizedHead,
              getStorage: reads0.getStorage,
              getStorageBatch: reads0.getStorageBatch,
            ),
            prepareTransaction: tx.prepareTransaction,
            executePreparedTransaction: tx.executePreparedTransaction,
            cancelPreparedTransactionExecution:
                tx.cancelPreparedTransactionExecution,
            consumePreparedTransactionQrResponse:
                tx.consumePreparedTransactionQrResponse,
          );
        })().submit(
          proposalId: BigInt.from(7),
          actorCidNumber: 'CID-A',
          voterRoleCode: 'DIRECTOR',
          approve: true,
          signerPublicKey: _voteSigner,
          externalSigning: (_) async => null,
        ),
        throwsA(same(failure)),
      );
      expect(tx.prepareCount, 1);
      expect(tx.executeCount, stage == 'prepare' ? 0 : 1);
      expect(tx.cancelCount, 0);
    }
  });
}

Future<Uint8List> _buildCall(
  String pallet,
  String method,
  Object fields,
) async {
  final runtime = await TestSdkBoundary.runtimeContext(
    CitizenBlockRef(
      hash: '0x${'11' * 32}',
      number: BigInt.one,
      finality: CitizenBlockFinality.finalized,
    ),
  );
  return runtime.encodeCall(pallet, method, fields);
}
