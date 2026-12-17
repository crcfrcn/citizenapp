// 验证机构模型、账户、任职、链上服务和页面。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'institution.dart';
import 'package:citizen_citizen/data.dart' show kReservedNameFcsf;
import 'package:citizen_citizen/directory.dart'
    show PublicInstitutionAssignmentsPage, PublicInstitutionDto;
import 'package:citizen_citizen/institution.dart'
    show
        CloseProposalInfo,
        Institution,
        InstitutionAccounts,
        InstitutionAccountsPage,
        InstitutionAssignment,
        InstitutionAssignmentCard,
        InstitutionAssignmentSource,
        InstitutionAssignmentsPage,
        InstitutionChainService,
        InstitutionChainState,
        InstitutionChangeInfo,
        InstitutionDetailPage,
        InstitutionDetailRow,
        InstitutionIdentity,
        InstitutionInfo,
        InstitutionPersonView,
        InstitutionProposalCodec,
        InstitutionProposalInfo,
        InstitutionProposalSummary,
        InstitutionRepository,
        InstitutionRole,
        InstitutionRoleStatus,
        InstitutionRoleStorageCodec,
        InstitutionRoster,
        OrgType,
        RolePermissionOperation,
        VotingEngineKind;
import 'package:citizen_citizen/proposal.dart'
    show
        MultisigProposalDetailPage,
        ProposalCapabilityRegistry,
        ProposalCardHeader,
        ProposalContext,
        ProposalContextResolver,
        ProposalDetailLocalStore,
        ProposalDetailSnapshot,
        ProposalKind,
        ProposalSubject,
        ProposalVoteActions;
import 'package:citizen_storage/user.dart' show Admin, UserIsar;
import 'package:citizen_storage/user.dart' as app_store show Entity;
import 'package:citizen_system/format.dart' show formatIdentityCidText;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart' show QrSignSessionPage;
import 'package:citizen_system/theme.dart' show AppLayout, AppTheme;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  group('数据与编解码', _registerDataTests);
  group('页面', _registerPageTests);
  group('服务', _registerServiceTests);
}

void _registerDataTests() {
  group('institution_info_test', _registerInfo);
  group('institution_role_storage_codec_test', _registerRoles);
  group('institution_proposal_test', _registerProposal);
}

// 验证机构CID和个人多签身份、真实名称及提案能力。 / Verify the identity, real name and proposal ability of the agency CID and individuals.

void _registerInfo() {
  test('注册机构以 CID 为身份，主/费账户只作为其账户集合', () {
    final address = '0x${'11' * 32}';
    const cidNumber = 'GD001-CGOV0-123456789-2026';
    final institution = InstitutionInfo(
      fullName: '机构',
      shortName: '机构',
      fullNameZh: '测试机构全称',
      shortNameZh: '测试机构',
      fullNameEn: 'Institution',
      shortNameEn: 'Institution',
      cidNumber: cidNumber,
      orgType: OrgType.institution,
      adminCode: 'CGOV',
      accounts: InstitutionAccounts(
        mainAccountId: address,
        payAccountId: '0x${'12' * 32}',
      ),
    );
    expect(institution.cidNumber, cidNumber);
    expect(institution.mainAccountId, address);
    expect(institution.isRegisteredInstitution, isTrue);
  });

  test('FRG/NJD 是固定治理机构且使用制度阈值，不误判为注册机构', () {
    InstitutionInfo fixed(String code) => InstitutionInfo(
      fullName: code,
      shortName: code,
      fullNameZh: '测试机构全称',
      shortNameZh: '测试机构',
      fullNameEn: code,
      shortNameEn: code,
      cidNumber: 'ZS001-${code}00-123456789-2026',
      orgType: OrgType.institution,
      adminCode: code,
      accounts: InstitutionAccounts(
        mainAccountId: '0x${'31' * 32}',
        payAccountId: '0x${'32' * 32}',
      ),
    );

    final frg = fixed('FRG');
    final njd = fixed('NJD');
    expect(frg.internalThreshold, 3);
    expect(njd.internalThreshold, 8);
    expect(frg.isRegisteredInstitution, isFalse);
    expect(njd.isRegisteredInstitution, isFalse);
  });

  group('ProposalCapabilityRegistry', () {
    InstitutionInfo info({
      required String code,
      required String accountId,
      int orgType = OrgType.institution,
      String? cidNumber,
    }) {
      return InstitutionInfo(
        fullName: code,
        shortName: code,
        fullNameZh: '测试机构全称',
        shortNameZh: '测试机构',
        fullNameEn: code,
        shortNameEn: code,
        cidNumber: cidNumber ?? 'GD001-${code}0-123456789-2026',
        orgType: orgType,
        adminCode: code,
        accounts: InstitutionAccounts(
          mainAccountId: accountId,
          payAccountId: '0x${'fe' * 32}',
        ),
      );
    }

    Set<ProposalKind> kinds(ProposalSubject subject) {
      return ProposalCapabilityRegistry.capabilitiesForSubject(
        subject,
      ).map((capability) => capability.kind).toSet();
    }

    test('reserve committees expose only their current proposal capabilities', () {
      final subject = ProposalSubject.fromInstitution(
        institution: info(
          code: 'NRC',
          accountId: '0x${'33' * 32}',
          orgType: OrgType.nrc,
          cidNumber: 'LN001-NRC0G-944805165-2026',
        ),
        orgCode: 'NRC',
      );
      final result = kinds(subject);
      expect(subject.cidNumber, 'LN001-NRC0G-944805165-2026');
      expect(result, {
        ProposalKind.transfer,
        ProposalKind.safetyFundTransfer,
        ProposalKind.resolutionIssuance,
        ProposalKind.resolutionDestroy,
        ProposalKind.runtimeUpgrade,
      });

      final provincial = ProposalSubject.fromInstitution(
        institution: info(
          code: 'PRC',
          accountId: '0x${'34' * 32}',
          orgType: OrgType.prc,
        ),
        orgCode: 'PRC',
      );
      expect(kinds(provincial), {
        ProposalKind.transfer,
        ProposalKind.resolutionIssuance,
        ProposalKind.resolutionDestroy,
        ProposalKind.runtimeUpgrade,
      });
    });

    test('city registry is public institution, not governance', () {
      final subject = ProposalSubject.fromInstitution(
        institution: info(code: 'CREG', accountId: '0x${'44' * 32}'),
        orgCode: 'CREG',
      );
      final result = kinds(subject);
      expect(subject.cidNumber, 'GD001-CREG0-123456789-2026');
      expect(result, contains(ProposalKind.transfer));
      expect(result, isNot(contains(ProposalKind.adminsChange)));
      expect(result, isNot(contains(ProposalKind.runtimeUpgrade)));
    });

    test(
      'private institution gets only generic active-account capabilities',
      () {
        final subject = ProposalSubject.fromInstitution(
          institution: info(code: 'SFGQ', accountId: '0x${'55' * 32}'),
          orgCode: 'SFGQ',
        );
        final result = kinds(subject);
        expect(subject.cidNumber, 'GD001-SFGQ0-123456789-2026');
        expect(result, contains(ProposalKind.transfer));
        expect(result, isNot(contains(ProposalKind.adminsChange)));
        expect(result, isNot(contains(ProposalKind.resolutionIssuance)));
      },
    );

    test('unincorporated code does not auto-enable admins change', () {
      final subject = ProposalSubject.fromInstitution(
        institution: info(code: 'UNIN', accountId: '0x${'66' * 32}'),
        orgCode: 'UNIN',
      );
      final result = kinds(subject);
      expect(result, contains(ProposalKind.transfer));
      expect(result, isNot(contains(ProposalKind.adminsChange)));
    });
  });
}

// 验证岗位、任职、管理员及投票计划的严格SCALE布局。 / Verify the strict SCALE layout of positions, positions, administrators and voting plans.

void _registerRoles() {
  List<int> bytes(String text) => [
    (utf8.encode(text).length << 2),
    ...utf8.encode(text),
  ];

  List<int> compact(int value) {
    if (value < 64) return [value << 2];
    final encoded = (value << 2) | 1;
    return [encoded & 0xff, (encoded >> 8) & 0xff];
  }

  Map<String, dynamic> readRolePermissionFixture() {
    // 只读实际仓库的单一金标位置，不受本端中央工作根影响。 / Only read the single golden fixtures position of the actual repository, which is not affected by the central working root of this terminal.
    final root = Platform.environment['CITIZENCHAIN_ROOT'];
    if (root == null || !root.startsWith('/')) {
      throw StateError('岗位金标检查缺少准确 CITIZENCHAIN_ROOT');
    }
    final file = File(
      '$root/runtime/genesis/gold/permission.json',
    );
    return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  }

  Uint8List fixtureBytes(Map<String, dynamic> fixture, String name) {
    final cases = fixture['cases']! as List<dynamic>;
    final entry = cases.cast<Map<String, dynamic>>().singleWhere(
      (item) => item['name'] == name,
    );
    final hex = entry['encoded_hex']! as String;
    return Uint8List.fromList([
      for (var index = 0; index < hex.length; index += 2)
        int.parse(hex.substring(index, index + 2), radix: 16),
    ]);
  }

  test('岗位权限与 VotePlan 严格解码统一 SCALE fixture', () {
    final fixture = readRolePermissionFixture();
    final role = InstitutionRoleStorageCodec.decodeRoleSubject(
      fixtureBytes(fixture, 'role_subject_nrc_committee'),
    )!;
    expect(role.cidNumber, 'LN001-NRC0G-944805165-2026');
    expect(role.roleCode, 'COMMITTEE_MEMBER');

    final action = InstitutionRoleStorageCodec.decodeBusinessActionId(
      fixtureBytes(fixture, 'business_action_resolution_issuance'),
    )!;
    expect(action.moduleTag, 'res-iss');
    expect(action.actionCode, 0);

    final permission = InstitutionRoleStorageCodec.decodeRoleBusinessPermission(
      fixtureBytes(fixture, 'permission_resolution_issuance_propose'),
    )!;
    expect(permission.operation, RolePermissionOperation.propose);
    expect(permission.roleSubject.roleCode, 'COMMITTEE_MEMBER');

    final personal = InstitutionRoleStorageCodec.decodeAuthorizationSubject(
      fixtureBytes(fixture, 'authorization_personal_multisig'),
    )!;
    expect(personal.isInstitution, isFalse);
    expect(personal.accountId, '07' * 32);

    final plan = InstitutionRoleStorageCodec.decodeVotePlan(
      fixtureBytes(fixture, 'vote_plan_resolution_issuance_joint'),
    )!;
    expect(plan.businessActionId.moduleTag, 'res-iss');
    expect(plan.proposalOwner, 'res-iss');
    expect(plan.proposerSubject.roleSubject!.roleCode, 'COMMITTEE_MEMBER');
    expect(plan.voterSubjects, hasLength(3));
    expect(plan.voterSubjects.last.roleSubject!.roleCode, 'DIRECTOR');
    expect(plan.votingEngine, VotingEngineKind.joint);
    expect(plan.businessObjectHash, 'ab' * 32);

    final withTrailingByte = Uint8List.fromList([
      ...fixtureBytes(fixture, 'vote_plan_resolution_issuance_joint'),
      0,
    ]);
    expect(
      InstitutionRoleStorageCodec.decodeVotePlan(withTrailingByte),
      isNull,
    );
  });

  test('岗位权限 storage 向量严格解码并拒绝重复项', () {
    final fixture = readRolePermissionFixture();
    final permission = fixtureBytes(
      fixture,
      'permission_resolution_issuance_propose',
    );
    final decoded = InstitutionRoleStorageCodec.decodeRolePermissions(
      Uint8List.fromList([4, ...permission]),
    )!;
    expect(decoded, hasLength(1));
    expect(decoded.single.businessActionId.moduleTag, 'res-iss');

    expect(
      InstitutionRoleStorageCodec.decodeRolePermissions(
        Uint8List.fromList([8, ...permission, ...permission]),
      ),
      isNull,
    );
  });

  test('人员CID快照拒绝旧钱包名册、合并姓名、重复和尾随布局', () {
    const person = 'CN220-CTZN2-198805200-2026';
    final encoded = Uint8List.fromList([4, ...bytes(person)]);
    expect(InstitutionRoleStorageCodec.decodePersons(encoded), [person]);
    for (final raw in [
      [...utf8.encode('CGOV'), 4, ...List.filled(32, 7)],
      [4, ...bytes('管理员'), ...List.filled(32, 7)],
      [8, ...bytes(person), ...bytes(person)],
      [...encoded, 0],
      [4, 4, 0xff],
    ]) {
      expect(
        InstitutionRoleStorageCodec.decodePersons(Uint8List.fromList(raw)),
        isNull,
      );
    }
    for (var length = 0; length < encoded.length; length++) {
      expect(
        InstitutionRoleStorageCodec.decodePersons(
          Uint8List.sublistView(encoded, 0, length),
        ),
        isNull,
      );
    }
    expect(
      InstitutionRoleStorageCodec.isPersonCid(person, private: false),
      true,
    );
    const resident = 'CN220-NATP2-198805200-2026';
    expect(InstitutionRoleStorageCodec.isPersonCid(resident), true);
    expect(
      InstitutionRoleStorageCodec.isPersonCid(resident, private: false),
      false,
    );
  });

  test('岗位和任职分别按 entity 布局解码', () {
    final role = InstitutionRoleStorageCodec.decodeRole(
      Uint8List.fromList([
        ...bytes('CID-1'),
        ...bytes('DIRECTOR'),
        ...bytes('董事'),
        1,
        0,
        1,
        0,
        0,
        0,
      ]),
    )!;
    expect(role.roleName, '董事');
    expect(role.termRequired, isTrue);

    final assignment = InstitutionRoleStorageCodec.decodeAssignments(
      Uint8List.fromList([
        4,
        ...bytes('CID-1'),
        ...bytes('CN220-CTZN2-198805200-2026'),
        ...bytes('DIRECTOR'),
        10,
        0,
        0,
        0,
        20,
        0,
        0,
        0,
        1,
        ...bytes('REG-1'),
        0,
      ]),
    )!.single;
    expect(assignment.source, InstitutionAssignmentSource.registry);
    expect(assignment.personCid, 'CN220-CTZN2-198805200-2026');
  });

  test('任职向量允许已核实空集，截断或尾随字节必须拒绝', () {
    final encoded = Uint8List.fromList([
      4,
      ...bytes('CID-1'),
      ...bytes('CN220-CTZN2-198805200-2026'),
      ...bytes('MEMBER'),
      ...List.filled(8, 0),
      0,
      ...bytes(''),
      0,
    ]);
    expect(
      InstitutionRoleStorageCodec.decodeAssignments(Uint8List.fromList([0])),
      isEmpty,
    );
    for (var length = 0; length < encoded.length; length++) {
      expect(
        InstitutionRoleStorageCodec.decodeAssignments(
          Uint8List.sublistView(encoded, 0, length),
        ),
        isNull,
        reason: '截断任职不得被当作空岗位',
      );
    }
    expect(
      InstitutionRoleStorageCodec.decodeAssignments(
        Uint8List.fromList([...encoded, 0]),
      ),
      isNull,
    );
    expect(
      InstitutionRoleStorageCodec.decodeAssignments(encoded)!.single.personCid,
      'CN220-CTZN2-198805200-2026',
    );
  });

  for (final value in <(List<int>, String)>[
    ([], ''),
    (utf8.encode('登记-甲'), '登记-甲'),
    ([0x80, 0, 0, 0, 0, 0, 0, 0], '0x8000000000000000'),
    ([0x0a], '0x0a'),
    ([0x7f], '0x7f'),
    ([0xc2, 0x85], '0xc285'),
  ]) {
    test('任职来源引用按可读文本或完整二进制显示：${value.$2}', () {
      final raw = Uint8List.fromList([
        4,
        ...bytes('CID-1'),
        ...bytes('CN220-CTZN2-198805200-2026'),
        ...bytes('MEMBER'),
        ...List.filled(8, 0),
        0,
        ...compact(value.$1.length),
        ...value.$1,
        0,
      ]);
      final decoded = InstitutionRoleStorageCodec.decodeAssignments(raw)!;
      expect(decoded.single.sourceRef, value.$2);
      expect(decoded.single.personCid, 'CN220-CTZN2-198805200-2026');
      expect(decoded.single.roleCode, 'MEMBER');
      expect(
        InstitutionRoleStorageCodec.decodeAssignments(
          Uint8List.fromList([...raw, 0]),
        ),
        isNull,
      );
    });
  }

  test('任期窗口包含起止日且无任期岗位只接受零值', () {
    final base = InstitutionAssignment(
      cidNumber: 'CID-1',
      personCid: 'CN220-CTZN2-198805200-2026',
      roleCode: 'ROLE-1',
      termStart: 10,
      termEnd: 20,
      source: InstitutionAssignmentSource.institutionGovernance,
      sourceRef: 'proposal',
      active: true,
      termRequired: true,
    );
    expect(base.isEffectiveOnDay(10), isTrue);
    expect(base.isEffectiveOnDay(20), isTrue);
    expect(base.isEffectiveOnDay(21), isFalse);
    expect(base.termLabel, '1970/01/11-1970/01/21');
    final nonTerm = InstitutionAssignment(
      cidNumber: 'CID-1',
      personCid: 'CN220-CTZN2-198805200-2026',
      roleCode: 'ROLE-2',
      termStart: 0,
      termEnd: 0,
      source: InstitutionAssignmentSource.institutionGovernance,
      sourceRef: 'proposal',
      active: true,
    );
    expect(nonTerm.isEffectiveOnDay(20), isTrue);
    expect(nonTerm.termLabel, '无固定任期');
  });

  test('任期显示使用UTC日期并正确处理闰日和未写入端点', () {
    String label(int start, int end) => InstitutionAssignment(
      cidNumber: 'CID-1',
      personCid: 'CN220-CTZN2-198805200-2026',
      roleCode: 'MEMBER',
      termStart: start,
      termEnd: end,
      termRequired: true,
      source: InstitutionAssignmentSource.genesis,
      sourceRef: '',
      active: true,
    ).termLabel;
    final leap =
        DateTime.utc(2028, 2, 29).millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
    expect(label(leap, leap + 1), '2028/02/29-2028/03/01');
    expect(label(0, 0), '待写入');
    expect(label(0, leap), '—-2028/02/29');
  });

  test('岗位身份文本拒绝畸形 UTF-8 和非法 bool', () {
    final malformedCid = Uint8List.fromList([
      4,
      0xff,
      ...bytes('DIRECTOR'),
      ...bytes('董事'),
      1,
      0,
    ]);
    expect(InstitutionRoleStorageCodec.decodeRole(malformedCid), isNull);

    final invalidBool = Uint8List.fromList([
      ...bytes('CID-1'),
      ...bytes('DIRECTOR'),
      ...bytes('董事'),
      2,
      0,
    ]);
    expect(InstitutionRoleStorageCodec.decodeRole(invalidBool), isNull);
  });

  test('机构命名账户关闭动作保留 actor CID 与具体机构账户', () {
    const actorCidNumber = 'GD001-CGOV0-123456789-2026';
    final actorCidBytes = utf8.encode(actorCidNumber);
    final body = <int>[
      ...utf8.encode('pub-mgmt'),
      InstitutionChainService.actionClose,
      ...compact(actorCidBytes.length),
      ...actorCidBytes,
      ...List.filled(32, 0x21),
      ...List.filled(32, 0x22),
      ...List.filled(32, 0x23),
    ];
    final raw = Uint8List.fromList([...compact(body.length), ...body]);
    final decoded = InstitutionChainService(
      network: testCitizenNetwork,
    ).decodeManageProposalData(BigInt.from(7), raw);
    expect(decoded, isA<CloseProposalInfo>());
    final close = decoded! as CloseProposalInfo;
    expect(close.actorCidNumber, actorCidNumber);
    expect(close.institutionAccountId, '21' * 32);

    expect(
      InstitutionChainService(
        network: testCitizenNetwork,
      ).decodeManageProposalData(
        BigInt.from(7),
        Uint8List.fromList([...raw, 0]),
      ),
      isNull,
    );
  });
}

// 核对Runtime真实编码金标、四类详情及未知/损坏数据的拒绝边界。 / Check the real code of Runtime golden fixtures, four types of details and the rejection boundary of unknown/damaged data.

Uint8List raw(Map<String, dynamic> row) {
  final text = row['encoded_hex'] as String;
  return Uint8List.fromList([
    for (var i = 0; i < text.length; i += 2)
      int.parse(text.substring(i, i + 2), radix: 16),
  ]);
}

void _registerProposal() {
  final source =
      jsonDecode(
            File('citizen/test/institution_proposals.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  final cases = (source['cases'] as List).cast<Map<String, dynamic>>();
  test('八个公私权管理载荷完整解码，保留原始内容及缓存回读', () {
    expect(cases, hasLength(8));
    for (final row in cases) {
      final bytes = raw(row),
          info = InstitutionProposalCodec.decode(
            testCitizenNetwork,
            BigInt.one,
            raw(row),
          );
      expect(bytes.length, row['byte_length']);
      expect(info, isNotNull, reason: row['name'] as String);
      expect(info!.actorCidNumber, row['cid_number']);
      expect(info.rows, isNotEmpty);
      final saved =
          jsonDecode(jsonEncode(info.toJson())) as Map<String, dynamic>;
      final restored = InstitutionProposalInfo.fromJson(
        testCitizenNetwork,
        BigInt.one,
        saved,
      );
      expect(restored?.toJson(), info.toJson());
      final values = info.rows.map((r) => r.value).join('；');
      if (row['action'] == 3) {
        for (final value in [
          '财务岗',
          'R_CONFIG',
          '新名称',
          'R_DELETE',
          '日序100—200',
          'CN220-CTZN2-198805200-2026',
        ]) {
          expect(values, contains(value));
        }
      }
      if (row['action'] == 5) {
        expect(values, contains('multisig / 0 / 发起'));
        expect(values, contains('multisig / 0 / 表决'));
        expect(values, contains('原阈值批准'));
        expect(values, contains('09' * 32));
      }
      if (row['action'] == 2) expect(info, isA<CloseProposalInfo>());
    }
  });
  test('每一截断位置、尾随及错误命名空间都拒绝，不降级成关闭', () {
    for (final row in cases) {
      final bytes = raw(row);
      for (var length = 0; length < bytes.length; length++) {
        expect(
          InstitutionProposalCodec.decode(
            testCitizenNetwork,
            BigInt.one,
            Uint8List.sublistView(bytes, 0, length),
          ),
          isNull,
        );
      }
      expect(
        InstitutionProposalCodec.decode(
          testCitizenNetwork,
          BigInt.one,
          Uint8List.fromList([...bytes, 0]),
        ),
        isNull,
      );
      final bad = Uint8List.fromList(bytes),
          offset = CitizenScale.readCompact(bytes, 0).$2;
      bad[offset] = 0;
      expect(
        InstitutionProposalCodec.decode(testCitizenNetwork, BigInt.one, bad),
        isNull,
      );
      bad.setAll(0, bytes);
      bad[offset + 8] = 255;
      expect(
        InstitutionProposalCodec.decode(testCitizenNetwork, BigInt.one, bad),
        isNull,
      );
    }
  });
  test('治理未知枚举和机构码错配拒绝；缓存未知类型不成为权限', () {
    final bytes = raw(cases.firstWhere((r) => r['action'] == 3));
    final offset = CitizenScale.readCompact(bytes, 0).$2;
    final bad = Uint8List.fromList(bytes);
    bad[offset + 9] = 0;
    expect(
      InstitutionProposalCodec.decode(testCitizenNetwork, BigInt.one, bad),
      isNull,
    );
    bad.setAll(0, bytes);
    var cursor = offset + 13;
    final (length, size) = CitizenScale.readCompact(bytes, cursor);
    cursor += length + size;
    cursor += CitizenScale.readCompact(bytes, cursor).$2;
    bad[cursor] = 4;
    expect(
      InstitutionProposalCodec.decode(testCitizenNetwork, BigInt.one, bad),
      isNull,
    );
    expect(
      InstitutionProposalInfo.fromJson(testCitizenNetwork, BigInt.one, {
        'kind': 'unknown',
        'actor_cid_number': 'somewhere',
      }),
      isNull,
    );
    expect(
      InstitutionProposalInfo.fromJson(testCitizenNetwork, BigInt.one, {
        'kind': 'institution_change',
        'action': 5,
        'actor_cid_number': 'somewhere',
        'rows': [
          {'label': '权限', 'value': 1, 'copyable': true},
        ],
      }),
      isNull,
    );
  });
}

// 验证机构详情、人员任职及当前钱包展示，保留账户、余额和关注回归。 / Verify the details of the institution, the position of the personnel and the current wallet display, keep the account, balance and pay attention to regression testing.

const _cid = 'LN001-CREG0-944805165-2026';
const _adminAccountId =
    '0xabababababababababababababababababababababababababababababababab';
const _fscCid = 'ZS001-FSC0W-434172688-2026';
const _fcsfAccountId =
    '0xc0e4ce3c11401ad661ae139081bbc797db51d0efe71df3ffb107f3dcb0064802';

InstitutionPersonView _person(
  String? wallet, {
  List<String> roles = const ['MEMBER'],
}) => InstitutionPersonView(
  personCid: 'CN220-CTZN2-198805200-2026',
  accountId: wallet,
  assignments: [
    for (final role in roles)
      InstitutionAssignment(
        cidNumber: _cid,
        personCid: 'CN220-CTZN2-198805200-2026',
        roleCode: role,
        roleName: role == 'MEMBER' ? '委员' : '主任',
        termStart: 0,
        termEnd: 0,
        source: InstitutionAssignmentSource.genesis,
        sourceRef: '',
        active: true,
      ),
  ],
);

InstitutionRole _role({
  String code = 'MEMBER',
  String name = '委员',
  int seats = 1,
}) => InstitutionRole(
  cidNumber: _cid,
  roleCode: code,
  roleName: name,
  termRequired: false,
  status: InstitutionRoleStatus.active,
  seats: seats,
);

class _FakeChainState implements InstitutionChainState {
  _FakeChainState({
    this.wallets = const [],
    this.proposalList = const [],
    this.balanceByAccountId = const {},
  });
  List<String> wallets;
  Future<List<InstitutionPersonView>> Function(Institution)? reader;
  final List<InstitutionProposalSummary> proposalList;
  final Map<String, BigInt> balanceByAccountId;
  int rosterReads = 0;
  CitizenBalances? _balances;
  CitizenBalances get balances => _balances ??= CitizenBalances(
    scope: testCitizenScope,
    getAccountBalances: (ids) async => [
      for (final id in ids)
        CitizenAccountBalance(
          accountId: id,
          block: CitizenBlockRef(
            hash: '0x${'11' * 32}',
            number: BigInt.one,
            finality: CitizenBlockFinality.finalized,
          ),
          freeFen: balanceByAccountId[id] ?? BigInt.from(1250),
          reservedFen: BigInt.zero,
          totalFen: balanceByAccountId[id] ?? BigInt.from(1250),
        ),
    ],
  );
  @override
  Future<InstitutionRoster> roster(Institution institution) async {
    rosterReads++;
    return InstitutionRoster(
      roles: [_role()],
      persons: reader == null
          ? wallets.map((wallet) => _person(wallet)).toList()
          : await reader!(institution),
      block: CitizenBlockRef(
        hash: '0x${'11' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      ),
    );
  }

  @override
  Future<List<InstitutionProposalSummary>> proposals(
    Institution institution,
  ) async => proposalList;
}

app_store.Entity _fscEntity() =>
    PublicInstitutionDto.fromJson(<String, dynamic>{
      'full_name_zh': '测试机构全称',
      'short_name_zh': '测试机构',
      'full_name_en': 'Test Institution',
      'short_name_en': 'Test Inst.',

      'cid_number': _fscCid,
      'full_name': '总统府联邦安全局',
      'short_name': '联邦安全局',
      'province_code': 'ZS',
      'city_code': '001',
      'institution_code': 'FSC',
      'account_count': 3,
      'custom_account_names': [kReservedNameFcsf],
    }).toEntity();

Widget _wrap(
  Widget child, {
  ThemeData? theme,
  CitizenBalances? balances,
}) => MultiProvider(
  providers: [
    Provider<CitizenBalances>.value(
      value:
          balances ??
          _FakeChainState(
            balanceByAccountId: {_fcsfAccountId: BigInt.from(1000000000000)},
          ).balances,
    ),
  ],
  child: TestLanguageApp(
    theme: theme,
    builder: (context, child) =>
        Provider<CitizenNetwork>.value(value: testCitizenNetwork, child: child),
    home: child,
  ),
);

Future<void> _mountDetails(WidgetTester tester, Widget page) async {
  await tester.runAsync(() => tester.pumpWidget(page));
  await tester.pumpAndSettle();
  final genesis = testCitizenNetwork.genesisHash;
  // 等页面依次启动的名册和提案快照读取离开 Isar 队列。
  await tester.runAsync(() async {
    await UserIsar.instance.readInstitutionRoster(genesis, _cid);
    await UserIsar.instance.readInstitutionProposalList(genesis, _cid);
  });
  await tester.pumpAndSettle();
}

Future<void> _refreshDetails(
  WidgetTester tester, {
  Future<void> Function()? duringRefresh,
}) async {
  expect(find.text('读取最新'), findsNothing);
  final indicator = tester.widget<RefreshIndicator>(
    find.byType(RefreshIndicator),
  );
  // 名册与提案快照使用真实 Isar，测试须等本轮读写完成。
  await tester.runAsync(() async {
    final refresh = indicator.onRefresh();
    try {
      await duringRefresh?.call();
    } finally {
      await refresh;
    }
  });
  await tester.pumpAndSettle();
}

Future<void> _openDetails(WidgetTester tester, _FakeChainState chain) async {
  final directory = await buildSeededRepo(
    provinceOrder: const ['LN'],
    institutions: [
      PublicInstitutionDto.fromJson({
        'short_name': '测试机构',
        'full_name_zh': '测试机构全称',
        'short_name_zh': '测试机构',
        'full_name_en': 'Test Institution',
        'short_name_en': 'Test Inst.',

        'cid_number': _cid,
        'full_name': '合成机构',
        'province_code': 'LN',
        'city_code': '001',
        'institution_code': 'CREG',
        'account_count': 2,
      }),
    ],
  );
  await _mountDetails(
    tester,
    MultiProvider(
      providers: [Provider<CitizenBalances>.value(value: chain.balances)],
      child: TestLanguageApp(
        builder: (context, child) => Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: child,
        ),
        home: InstitutionDetailPage(
          cidNumber: _cid,
          repository: InstitutionRepository(
            network: testCitizenNetwork,
            directory: directory,
          ),
          chainState: chain,
          subscriberCidNumberProvider: () async => null,
        ),
      ),
    ),
  );
}

void _registerPageTests() {
  useIsolatedIsar();
  const localIdentity = InstitutionIdentity(
    cidNumber: _cid,
    orgCode: 'CREG',
    kind: 0,
  );
  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    bool multiple = false,
  }) async {
    for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(finder, multiple ? findsWidgets : findsOneWidget);
  }

  Future<String> createAccount(WidgetTester tester, CitizenSdk sdk) async =>
      (await tester.runAsync(() async {
        final prepared = await sdk
            .prepareWalletCreation(wordCount: CitizenWalletWordCount.words12)
            .result;
        try {
          await prepared.commit().result;
        } finally {
          await prepared.release();
        }
        return (await sdk.getWalletState().result).accounts.first.accountId;
      }))!;

  testWidgets('本机钱包匹配管理员，真实热签成功后显示已激活且不请求节点', (tester) async {
    final core = (await tester.runAsync(
      () => openTestSdk(
        modules:
            CitizenSdkModules.wallet |
            CitizenSdkModules.signing |
            CitizenSdkModules.qr,
        vaultMode: 1,
      ),
    ))!;
    final account = await createAccount(tester, core.sdk);
    await tester.pumpWidget(
      Provider<CitizenSdk>.value(
        value: core.sdk,
        child: _wrap(
          InstitutionAssignmentsPage(
            persons: [_person(account)],
            roles: [_role()],
            identity: localIdentity,
          ),
        ),
      ),
    );
    await waitFor(tester, find.text('激活'));
    expect(
      tester.getSize(find.widgetWithText(TextButton, '激活')).height,
      lessThanOrEqualTo(24),
    );
    await tester.tap(find.text('激活'));
    await waitFor(tester, find.text('已激活'));
    expect(find.text('激活'), findsNothing);
    final active = await tester.runAsync(
      () => InstitutionChainService(
        chain: core.sdk,
      ).activatedAccounts(localIdentity, [account]),
    );
    expect(active, {account});
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  for (final cancel in [true, false]) {
    testWidgets('冷签取消或SDK拒绝无效签名回执均不激活：取消=$cancel', (tester) async {
      final core = (await tester.runAsync(
        () => openTestSdk(
          modules:
              CitizenSdkModules.wallet |
              CitizenSdkModules.qr |
              CitizenSdkModules.signing,
          vaultMode: 1,
        ),
      ))!;
      const account = _adminAccountId;
      await tester.runAsync(() => core.sdk.importColdAccount(account).result);
      await tester.pumpWidget(
        Provider<CitizenSdk>.value(
          value: core.sdk,
          child: _wrap(
            InstitutionAssignmentsPage(
              persons: [_person(account)],
              roles: [_role()],
              identity: localIdentity,
            ),
          ),
        ),
      );
      await waitFor(tester, find.text('激活'));
      await tester.tap(find.text('激活'));
      await waitFor(tester, find.byType(QrSignSessionPage));
      if (cancel) {
        await tester.tap(find.text('取消'));
      } else {
        // 只替代扫码路由交付的外部文本，回执拒绝与会话消费仍由真实SDK执行。
        Navigator.of(
          tester.element(find.byType(QrSignSessionPage)),
        ).pop('invalid-signature-response');
      }
      await waitFor(tester, find.text('激活失败'), multiple: true);
      await tester.pumpAndSettle();
      expect(find.text('激活失败'), findsOneWidget);
      expect(find.text('已激活'), findsNothing);
      final active = await tester.runAsync(
        () => InstitutionChainService(
          chain: core.sdk,
        ).activatedAccounts(localIdentity, [account]),
      );
      expect(active, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }
  testWidgets('政策缓存展示完整权限及指纹，错误机构正文不能出现投票按钮', (tester) async {
    final institution = InstitutionInfo(
      fullName: '测试机构',
      shortName: '测试',
      fullNameZh: '测试机构全称',
      shortNameZh: '测试机构',
      fullNameEn: 'Test',
      shortNameEn: 'Test',
      cidNumber: _cid,
      orgType: OrgType.institution,
      adminCode: 'CREG',
      accounts: const InstitutionAccounts(
        mainAccountId: _adminAccountId,
        payAccountId: _fcsfAccountId,
      ),
      internalThresholdOverride: 2,
    );
    final id = BigInt.from(9901);
    Future<void> seed(String cid) async {
      final info = InstitutionChangeInfo(
        proposalId: id,
        actorCidNumber: cid,
        action: 5,
        rows: [
          const InstitutionDetailRow('完整替换原生权限', 'R_POLICY；multisig / 0 / 表决'),
          InstitutionDetailRow('期望机构状态指纹', '0x${'09' * 32}', copyable: true),
        ],
      );
      await ProposalDetailLocalStore.instance.put(
        ProposalDetailSnapshot(
          proposalId: id,
          proposalKind: 'institution_multisig',
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          status: 0,
          threshold: 2,
          detail: info.toJson(),
          extra: {
            'voter_tickets': [
              {
                'account_id': null,
                'person_cid': 'CN220-CTZN2-198805200-2026',
                'cid_number': _cid,
                'role_code': 'R_POLICY',
                'role_name': '业务岗位',
              },
            ],
          },
        ),
      );
    }

    Widget page() => _wrap(
      MultisigProposalDetailPage(
        institution: institution,
        proposalId: id,
        proposalContext: ProposalContext(institution: institution),
        resolveVoteContext: () async =>
            ProposalContext(institution: institution),
      ),
    );
    Future<void> waitFor(Finder result) async {
      // Isar通过原生异步回调读取；模拟时钟推进不能代替真实I/O完成。 / Isar reads through native asynchronous callback; analog clock advancement cannot replace real I/O.
      for (var i = 0; i < 50 && result.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(result, findsOneWidget);
      await tester.pumpAndSettle();
    }

    await tester.runAsync(() => seed(_cid));
    await tester.pumpWidget(page());
    await waitFor(find.text('原生权限与共同阈值政策'));
    expect(find.text('原生权限与共同阈值政策'), findsOneWidget);
    expect(find.text('R_POLICY；multisig / 0 / 表决'), findsOneWidget);
    expect(find.text('0x${'09' * 32}'), findsOneWidget);
    expect(find.text('关闭多签提案信息'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.runAsync(() => seed('another-institution'));
    await tester.pumpWidget(page());
    await waitFor(find.text('该提案的本机记录已不可用'));
    expect(find.text('该提案的本机记录已不可用'), findsOneWidget);
    expect(find.byType(ProposalVoteActions), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('卡片只显示当前岗位，个人CID独立于钱包', (tester) async {
    final person = _person(_adminAccountId, roles: ['MEMBER', 'DIRECTOR']);
    await tester.pumpWidget(
      _wrap(InstitutionAssignmentCard(person: person, role: _role(), index: 1)),
    );
    expect(find.text(formatIdentityCidText(person.personCid)), findsOneWidget);
    expect(find.text(person.personCid), findsNothing);
    expect(find.text('任期：无固定任期'), findsOneWidget);
    expect(find.textContaining('主任'), findsNothing);
    expect(find.text('来源：创世'), findsOneWidget);
    for (final (text, label, value) in [
      ('来源：创世', '来源：', '创世'),
      ('任期：无固定任期', '任期：', '无固定任期'),
    ]) {
      final span = tester.widget<Text>(find.text(text)).textSpan! as TextSpan;
      final name = span.children!.first as TextSpan;
      final data = span.children!.last as TextSpan;
      expect(name.text, label);
      expect(name.style?.color, AppTheme.textSecondary);
      expect(data.text, value);
      expect(data.style?.color, isNull);
    }
    for (final label in ['账户余额：', '身份CID号：', '绑定账户：']) {
      expect(
        tester.widget<Text>(find.text(label)).style?.color,
        AppTheme.textSecondary,
      );
    }
    final card = tester.getRect(find.byType(Card));
    expect(
      tester.getTopLeft(find.text('任期：无固定任期')).dx,
      closeTo(card.center.dx + 8, 0.1),
    );
    final address = citizenCc58FromAccountId(
      testCitizenNetwork,
      person.accountId!,
    );
    expect(
      tester.getTopLeft(find.text(address)).dx,
      closeTo(tester.getTopRight(find.text('绑定账户：')).dx, 0.1),
    );
    expect(
      tester.getTopLeft(find.text(formatIdentityCidText(person.personCid))).dx,
      closeTo(tester.getTopRight(find.text('身份CID号：')).dx, 0.1),
    );
  });
  for (final dark in [false, true]) {
    for (final size in [
      const Size(375, 812),
      const Size(812, 375),
      const Size(320, 900),
    ]) {
      testWidgets('任职卡片窄屏横屏及大字号保持完整：$dark/$size', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _wrap(
            Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: const TextScaler.linear(3),
                  disableAnimations: true,
                ),
                child: SingleChildScrollView(
                  child: InstitutionAssignmentCard(
                    person: _person(_adminAccountId),
                    role: _role(),
                    index: 1,
                    balanceFen: BigInt.from(123),
                  ),
                ),
              ),
            ),
            theme: dark ? ThemeData.dark() : AppTheme.lightTheme,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('来源：创世'), findsOneWidget);
        expect(find.text('任期：无固定任期'), findsOneWidget);
        expect(
          find.text(formatIdentityCidText(_person(_adminAccountId).personCid)),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('人员缺当前绑定仍显示任职，但不能激活本机管理员', (tester) async {
    final person = _person(null);
    await tester.pumpWidget(
      _wrap(
        InstitutionAssignmentsPage(
          persons: [person],
          roles: [_role()],
          identity: const InstitutionIdentity(
            cidNumber: _cid,
            orgCode: 'CREG',
            kind: 0,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(formatIdentityCidText(person.personCid)), findsOneWidget);
    expect(find.text('共 1 席'), findsOneWidget);
    expect(find.text('节点访问授权'), findsNothing);
    expect(find.text('激活'), findsNothing);
  });
  testWidgets('公开机构列表复用同一人员任职卡', (tester) async {
    await tester.pumpWidget(
      _wrap(
        PublicInstitutionAssignmentsPage(
          persons: [_person(null)],
          roles: [_role()],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InstitutionAssignmentCard), findsOneWidget);
    expect(find.text('共 1 席'), findsOneWidget);
  });
  testWidgets('容量取岗位定义，空席保留卡片、CID和绑定账户字段，窄屏无溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        InstitutionAssignmentsPage(
          persons: [_person(null)],
          roles: [_role(seats: 3)],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('委员列表'), findsOneWidget);
    expect(find.text('共 3 席'), findsOneWidget);
    expect(find.byType(InstitutionAssignmentCard), findsNWidgets(3));
    expect(find.textContaining('暂无任职'), findsNWidgets(2));
    expect(find.text('身份CID号：'), findsNWidgets(3));
    expect(find.text('绑定账户：'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('董事空席与已任职姓名、余额失败和字段顺序保持一致', (tester) async {
    final role = _role(code: 'DIRECTOR', name: '董事', seats: 2);
    final source = _person(_adminAccountId, roles: ['DIRECTOR']);
    final person = InstitutionPersonView(
      personCid: source.personCid,
      accountId: source.accountId,
      assignments: source.assignments,
      familyName: '张',
      givenName: '明',
    );
    await tester.pumpWidget(
      _wrap(
        Column(
          children: [
            InstitutionAssignmentCard(
              person: person,
              role: role,
              index: 1,
              balanceError: true,
            ),
            InstitutionAssignmentCard(role: role, index: 2),
          ],
        ),
      ),
    );
    expect(find.text('董事 · 张明'), findsOneWidget);
    expect(find.byType(Divider), findsNWidgets(2));
    final cards = find.byType(Card);
    final firstSurface = find
        .descendant(of: cards.first, matching: find.byType(Material))
        .first;
    final secondSurface = find
        .descendant(of: cards.at(1), matching: find.byType(Material))
        .first;
    expect(
      tester.getTopLeft(secondSurface).dy -
          tester.getBottomLeft(firstSurface).dy,
      closeTo(AppLayout.scaled(tester.element(cards.first), 16), 0.1),
    );
    expect(find.text('董事 · 暂无任职'), findsOneWidget);
    expect(find.text('读取失败'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('账户余额：').first).dy,
      lessThan(tester.getTopLeft(find.text('身份CID号：').first).dy),
    );
    expect(
      tester.getTopLeft(find.text('身份CID号：').first).dy,
      lessThan(tester.getTopLeft(find.text('绑定账户：').first).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('任职未完成时不伪造0人，完成后才显示真实空集', (tester) async {
    final result = Completer<List<InstitutionPersonView>>.sync();
    final chain = _FakeChainState()..reader = (_) => result.future;
    await _openDetails(tester, chain);
    expect(chain.rosterReads, 0);
    expect(find.text('尚无已核验数据'), findsOneWidget);
    await _refreshDetails(
      tester,
      duringRefresh: () async {
        try {
          expect(chain.rosterReads, 1);
          await tester.pump();
          expect(find.text('正在读取任职'), findsOneWidget);
          expect(find.text('共 0 位人员'), findsNothing);
        } finally {
          result.complete([]);
        }
      },
    );
    expect(find.text('共 0 位人员'), findsOneWidget);
    expect(chain.rosterReads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await _openDetails(tester, chain);
    expect(find.text('共 0 位人员'), findsOneWidget);
    expect(chain.rosterReads, 1);
  });
  testWidgets('任职读失败保留机构资料，不以失败冒充0人', (tester) async {
    final chain = _FakeChainState()
      ..reader = (_) async => throw StateError('人员链读失败');
    await _openDetails(tester, chain);
    await _refreshDetails(tester);
    expect(find.text('人员任职暂不可用'), findsOneWidget);
    expect(find.text('共 0 位人员'), findsNothing);
    expect(find.text('合成机构'), findsWidgets);
  });
  testWidgets('退出详情后迟到任职不回填已销毁页面', (tester) async {
    final result = Completer<List<InstitutionPersonView>>.sync();
    final chain = _FakeChainState()..reader = (_) => result.future;
    await _openDetails(tester, chain);
    await _refreshDetails(
      tester,
      duringRefresh: () async {
        try {
          expect(chain.rosterReads, 1);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          result.complete([_person(null)]);
        }
      },
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('联邦安全局全部账户页显示 FCSF 正确余额', (tester) async {
    final institution = Institution.fromPublicEntity(
      testCitizenNetwork,
      _fscEntity(),
    );
    final balances = _FakeChainState(
      balanceByAccountId: {_fcsfAccountId: BigInt.from(1000000000000)},
    ).balances;
    await tester.runAsync(() => balances.getAccountBalance(_fcsfAccountId));
    await tester.pumpWidget(
      _wrap(
        InstitutionAccountsPage(institution: institution),
        balances: balances,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('全部账户'), findsOneWidget);
    expect(find.text(kReservedNameFcsf), findsOneWidget);
    expect(find.text('10,000,000,000.00 元'), findsOneWidget);
  });

  testWidgets('详情页展示机构资料、账户、人员任职与提案列表', (tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = await buildSeededRepo(
      provinceOrder: const ['GD'],
      institutions: [
        PublicInstitutionDto.fromJson(<String, dynamic>{
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': _cid,
          'full_name': '辽宁省身份注册局',
          'short_name': '辽省注册局',
          'province_code': 'GD',
          'city_code': '001',
          'institution_code': 'CREG',
          'account_count': 4,
          'legal_representative': {
            'family_name': '王',
            'given_name': '法人',
            'cid_number': 'CID-1',
            'account': '11',
          },
          'custom_account_names': ['业务专户'],
        }),
      ],
      cityNames: const {'GD|001': '中央'},
    );
    final chain = _FakeChainState(
      wallets: const [_adminAccountId],
      proposalList: [
        InstitutionProposalSummary(
          proposalId: BigInt.from(7),
          idLabel: '提案 #7',
          status: 1,
        ),
      ],
    );
    await _mountDetails(
      tester,
      _wrap(
        InstitutionDetailPage(
          cidNumber: _cid,
          repository: InstitutionRepository(
            network: testCitizenNetwork,
            directory: repo,
          ),
          chainState: chain,
          subscriberCidNumberProvider: () async => 'CID-USER',
        ),
      ),
    );
    expect(
      find.text('辽宁省身份注册局'),
      findsWidgets,
    ); // AppBar 简称回退全称 + 全称行 / AppBar abbreviation back full name + full name line
    expect(find.text('LN001-CREG0-944805165'), findsOneWidget);
    expect(find.text(_cid), findsNothing);
    expect(find.text('全称'), findsOneWidget);
    expect(find.text('身份CID号'), findsOneWidget);
    expect(find.text('身份ID'), findsNothing);
    expect(find.text('主账户'), findsOneWidget);
    expect(find.text('主账户余额'), findsOneWidget);
    expect(chain.rosterReads, 0);
    expect(find.text('法定代表人'), findsOneWidget);
    expect(find.text('王法人'), findsOneWidget);
    expect(find.text('所属地'), findsOneWidget);
    expect(find.text('广东省 · 中央'), findsOneWidget);
    // 机构账户入口:主+费+1自定义=3。 / Institutional account entrance: main + fee + 1 custom = 3.
    expect(find.text('机构账户'), findsOneWidget);
    expect(find.text('共 3 个账户'), findsOneWidget);
    // 提案入口(公权占位)。 / The entrance of the proposal (public power occupies the position).
    expect(find.text('发起提案'), findsOneWidget);
    // 人员任职入口。 / Personnel's entry.
    expect(find.text('人员任职'), findsOneWidget);
    await _refreshDetails(tester);
    expect(find.text('共 1 位人员'), findsOneWidget);
    // 提案列表。 / List of proposals.
    expect(find.text('提案列表'), findsOneWidget);
    expect(find.text('提案 #7'), findsOneWidget);
    final header = find.byType(ProposalCardHeader);
    expect(header, findsOneWidget);
    final name = find.descendant(of: header, matching: find.text('辽省注册局'));
    expect(name, findsOneWidget);
    expect(
      tester.getRect(name).right,
      lessThan(tester.getRect(find.text('提案 #7')).left),
    );
  });

  testWidgets('人员任职入口进入统一人员列表页', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['LN'],
      institutions: [
        PublicInstitutionDto.fromJson(<String, dynamic>{
          'short_name': '测试机构',
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': _cid,
          'full_name': '辽宁省身份注册局',
          'province_code': 'LN',
          'city_code': '001',
          'institution_code': 'CREG',
          'account_count': 2,
        }),
      ],
      cityNames: const {'LN|001': '中央'},
    );
    await _mountDetails(
      tester,
      _wrap(
        InstitutionDetailPage(
          cidNumber: _cid,
          repository: InstitutionRepository(
            network: testCitizenNetwork,
            directory: repo,
          ),
          chainState: _FakeChainState(wallets: const [_adminAccountId]),
          subscriberCidNumberProvider: () async => 'CID-USER',
        ),
      ),
    );
    await _refreshDetails(tester);
    await tester.ensureVisible(find.text('人员任职'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('人员任职'));
    await tester.pumpAndSettle();
    expect(find.text('人员任职'), findsOneWidget);
    expect(find.text('共 1 席'), findsOneWidget);
  });

  testWidgets('订阅按钮切换写入 store', (tester) async {
    final repo = await buildSeededRepo(
      provinceOrder: const ['LN'],
      institutions: [
        PublicInstitutionDto.fromJson(<String, dynamic>{
          'short_name': '测试机构',
          'full_name_zh': '测试机构全称',
          'short_name_zh': '测试机构',
          'full_name_en': 'Test Institution',
          'short_name_en': 'Test Inst.',

          'cid_number': _cid,
          'full_name': '辽宁省身份注册局',
          'province_code': 'LN',
          'city_code': '001',
          'institution_code': 'CREG',
          'account_count': 2,
        }),
      ],
      cityNames: const {'LN|001': '中央'},
    );
    await tester.pumpWidget(
      _wrap(
        InstitutionDetailPage(
          cidNumber: _cid,
          repository: InstitutionRepository(
            network: testCitizenNetwork,
            directory: repo,
          ),
          chainState: _FakeChainState(),
          subscriberCidNumberProvider: () async => 'CID-USER',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(await repo.isSubscribed('CID-USER', _cid), isFalse);
    await tester.tap(find.byIcon(Icons.bookmark_border));
    await tester.pumpAndSettle();
    expect(await repo.isSubscribed('CID-USER', _cid), isTrue);

    await tester.tap(find.byIcon(Icons.bookmark));
    await tester.pumpAndSettle();
    expect(await repo.isSubscribed('CID-USER', _cid), isFalse);
  });
}

// 验证人员CID任职、同块当前钱包绑定、岗位席位及失败闭环。 / Verification personnel CID position, current wallet binding in the same block, position seat and failure closed loop.

const institution = 'LN001-NRC0G-944805165-2026';
const person = 'CN220-CTZN2-198805200-2026';
const resident = 'CN220-NATP2-198805200-2026';
Uint8List text(String value) => Uint8List.fromList(utf8.encode(value));
List<int> vec(String value) => [
  ...CitizenScale.compact(utf8.encode(value).length),
  ...utf8.encode(value),
];
List<int> uint(int value, int length) =>
    List.generate(length, (i) => (value >> (i * 8)) & 255);
String hex(List<int> value) =>
    value.map((v) => v.toRadixString(16).padLeft(2, '0')).join();

class Chain extends TestChainReads {
  final block = CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: CitizenBlockFinality.finalized,
  );
  final rows = <String, Uint8List>{};
  final calls = <CitizenBlockRef>[];
  final roles = <Uint8List>[];
  int heads = 0;
  bool shortBatch = false, duplicatePage = false;
  late CitizenRuntimeContext runtime;
  String pallet = 'PublicEntity';
  Future<void> seed({
    String who = person,
    bool private = false,
    int owner = 1,
    int termEnd = 0,
    bool term = false,
  }) async {
    runtime = await TestSdkBoundary.runtimeContext(block);
    pallet = private ? 'PrivateEntity' : 'PublicEntity';
    roles.clear();
    rows.clear();
    role('MEMBER', who: who, term: term, termEnd: termEnd);
    binding(who, owner);
    put('Timestamp', 'Now', [], uint(100 * Duration.millisecondsPerDay, 8));
  }

  Uint8List key(String pallet, String name, List<Object> fields) =>
      runtime.storageKey(pallet, name, fields);
  void put(String pallet, String name, List<Object> fields, List<int> value) =>
      rows[hex(key(pallet, name, fields))] = Uint8List.fromList(value);
  void role(
    String code, {
    String who = person,
    bool term = false,
    int termEnd = 0,
  }) {
    final k = key(pallet, 'InstitutionRoles', [text(institution), text(code)]);
    roles.add(k);
    rows[hex(k)] = Uint8List.fromList([
      ...vec(institution),
      ...vec(code),
      ...vec('岗位'),
      term ? 1 : 0,
      0,
      ...uint(1, 4),
    ]);
    put(
      pallet,
      'InstitutionRoleAssignments',
      [text(institution), text(code)],
      [
        4,
        ...vec(institution),
        ...vec(who),
        ...vec(code),
        ...uint(term ? 90 : 0, 4),
        ...uint(termEnd, 4),
        0,
        0,
        0,
      ],
    );
  }

  void binding(
    String who,
    int owner, {
    bool reverse = true,
    bool active = true,
  }) {
    final account = Uint8List.fromList(List.filled(32, owner));
    put('Identity', 'AccountIdByCid', [text(who)], account);
    put(
      'Identity',
      'CidRegistry',
      [text(who)],
      [
        ...vec(institution),
        ...List.filled(32, 0),
        0,
        0,
        active ? 0 : 1,
        ...uint(0, 4),
        0,
      ],
    );
    if (reverse) put('Identity', 'CidByAccountId', [account], vec(who));
  }

  @override
  Future<CitizenBlockRef> getFinalizedHead() async {
    heads++;
    return block;
  }

  @override
  Future<Uint8List?> getStorage(CitizenBlockRef at, Uint8List key) async {
    calls.add(at);
    return rows[hex(key)];
  }

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef at,
    List<Uint8List> keys,
  ) async {
    calls.add(at);
    return shortBatch ? [] : [for (final key in keys) rows[hex(key)]];
  }

  @override
  Future<List<Uint8List>> getStorageKeysPaged(
    CitizenBlockRef at,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit = 1000,
  }) async {
    calls.add(at);
    final sorted = roles.toList()..sort((a, b) => hex(a).compareTo(hex(b)));
    return duplicatePage && sorted.isNotEmpty
        ? [sorted.first, sorted.first]
        : sorted;
  }

  InstitutionChainService service({
    Future<List<String>> Function(String)? nameSources,
  }) => InstitutionChainService(
    network: testCitizenNetwork,
    getNameInstitutions: nameSources ?? (_) async => [],
    getFinalizedHead: getFinalizedHead,
    getRuntimeContext: TestSdkBoundary.runtimeContext,
    getStorage: getStorage,
    getStorageBatch: getStorageBatch,
    getStorageKeysPaged: getStorageKeysPaged,
  );
  InstitutionIdentity get identity => InstitutionIdentity(
    cidNumber: institution,
    orgCode: pallet == 'PublicEntity' ? 'NRC' : 'SFGQ',
    kind: pallet == 'PublicEntity' ? 0 : 1,
  );
}

void _registerServiceTests() {
  TestCitizenSdkHarness();
  useIsolatedIsar();
  test('管理员激活仅存本机，提案只使用已激活且仍持有的钱包', () async {
    final c = Chain();
    await c.seed();
    final service = c.service();
    final resolver = ProposalContextResolver(
      institutionService: service,
      getWalletState: () => testCitizenOperation(testCitizenWalletState),
    );
    final info = InstitutionInfo(
      fullName: '测试',
      shortName: '测试',
      fullNameZh: '测试',
      shortNameZh: '测试',
      fullNameEn: 'Test',
      shortNameEn: 'Test',
      cidNumber: institution,
      orgType: 0,
      adminCode: 'NRC',
      accounts: InstitutionAccounts(
        mainAccountId: testCitizenAccountId,
        payAccountId: testCitizenAccountId,
      ),
    );
    expect(
      (await resolver.resolve(
        actorCidNumber: institution,
        knownInstitution: info,
      )).isAdmin,
      isFalse,
    );
    final reads = c.calls.length, heads = c.heads;
    await service.activate(c.identity, testCitizenAccountId);
    expect(c.calls.length, reads);
    expect(c.heads, heads);
    expect(
      (await resolver.resolve(
        actorCidNumber: institution,
        knownInstitution: info,
      )).isAdmin,
      isTrue,
    );
    expect(
      await service.activatedAccounts(c.identity, [testCitizenAccountId]),
      {testCitizenAccountId},
    );
    await c.seed(owner: 2);
    expect(
      (await resolver.resolve(
        actorCidNumber: institution,
        knownInstitution: info,
      )).isAdmin,
      isTrue,
    );
    // 本机入口激活不随链上名册读取变化；实际业务操作仍走各自提案流程。
    expect(
      await service.activatedAccounts(c.identity, [testCitizenAccountId]),
      {testCitizenAccountId},
    );
    expect(c.calls.length, reads);
    expect(c.heads, heads);
    await (await UserIsar.instance.db()).close();
    final reopened = ProposalContextResolver(
      institutionService: service,
      getWalletState: () => testCitizenOperation(testCitizenWalletState),
    );
    expect(
      (await reopened.resolve(
        actorCidNumber: institution,
        knownInstitution: info,
      )).isAdmin,
      isTrue,
    );
    await Admin.removeAccounts([testCitizenAccountId]);
    expect(
      (await reopened.resolve(
        actorCidNumber: institution,
        knownInstitution: info,
      )).isAdmin,
      isFalse,
    );
  });
  test('名册保留链上总席位和姓名，空席不伪造成任职', () async {
    final c = Chain();
    await c.seed();
    final key = c.roles.single;
    final role = c.rows[hex(key)]!;
    role[role.length - 4] = 7;
    c.put(
      'Identity',
      'CandidateIdentityByCid',
      [text(person)],
      [
        ...vec('LN'),
        ...vec('001'),
        ...vec('001'),
        ...vec('张'),
        ...vec('明'),
        0,
        ...uint(19900101, 4),
        ...uint(1, 4),
      ],
    );
    final roster = await c.service().fetchRoster(c.identity);
    expect(roster.roles.single.seats, 7);
    expect(roster.persons.single.familyName, '张');
    expect(roster.persons.single.givenName, '明');
    expect(roster.persons.single.personCid, person);
    c.put(
      c.pallet,
      'InstitutionRoleAssignments',
      [text(institution), text('MEMBER')],
      [0],
    );
    final empty = await c.service().fetchRoster(c.identity);
    expect(empty.roles.single.seats, 7);
    expect(empty.persons, isEmpty);
  });

  test('缺少个人档案时只显示同块同一人员的法代姓名，冲突拒绝', () async {
    final c = Chain();
    await c.seed();
    List<int> info({String who = person, String given = '明'}) => [
      for (final value in ['机构', '简称', '机构', '简称', 'Test', 'Test', ''])
        ...vec(value),
      1,
      ...vec('张'),
      ...vec(given),
      ...vec(who),
      78,
      82,
      67,
      0,
      ...uint(1, 4),
    ];
    final service = c.service(
      nameSources: (cid) async {
        expect(cid, person);
        return [institution];
      },
    );
    c.put('PublicEntity', 'Institutions', [text(institution)], info());
    var roster = await service.fetchRoster(c.identity);
    expect(roster.persons.single.familyName, '张');
    expect(roster.persons.single.givenName, '明');
    expect(c.calls.every((at) => identical(at, c.block)), isTrue);

    c.put('PublicEntity', 'Institutions', [
      text(institution),
    ], info(who: resident));
    roster = await service.fetchRoster(c.identity);
    expect(roster.persons.single.familyName, isEmpty);
    expect(roster.persons.single.givenName, isEmpty);

    c.put('PublicEntity', 'Institutions', [text(institution)], info());
    c.put('PrivateEntity', 'Institutions', [
      text(institution),
    ], info(given: '华'));
    await expectLater(service.fetchRoster(c.identity), throwsFormatException);
  });

  test('本机激活沿用SDK的0x18签名载荷，已知机构分类时不请求节点', () async {
    final c = Chain();
    await c.seed();
    final account = '0x${'01' * 32}';
    final payload = await c.service().buildRoleAccessPayload(
      identity: c.identity,
      accountId: account,
    );
    expect(payload.length, 97);
    expect(payload.take(4), [0x47, 0x4d, 0x42, 0x18]);
    expect(payload.sublist(36, 40), [78, 82, 67, 0]);
    expect(payload[40], 0);
    expect(c.calls, isEmpty);
    expect(c.heads, 0);
  });

  test('当前链上人员绑定匹配任职，所有读固定同一最终块', () async {
    final c = Chain();
    await c.seed();
    final views = await c.service().fetchPersonViews(c.identity);
    expect(views.single.personCid, person);
    expect(views.single.accountId, '0x${'01' * 32}');
    expect(views.single.assignments.single.roleCode, 'MEMBER');
    expect(c.heads, 1);
    expect(c.calls.every((at) => identical(at, c.block)), true);
  });
  test('人员换绑后旧钱包失去资格，新钱包承接同一人员任职', () async {
    final c = Chain();
    await c.seed();
    final service = c.service();
    c.binding(person, 2);
    final matches = await service.walletAssignments(c.identity, [
      '0x${'01' * 32}',
      '0x${'02' * 32}',
    ]);
    expect(matches.keys, ['0x${'02' * 32}']);
    expect(matches.values.single.single.personCid, person);
  });
  test('同人跨岗位各占一席，不合并或重复创建机构人员', () async {
    final c = Chain();
    await c.seed();
    c.role('DIRECTOR');
    final views = await c.service().fetchPersonViews(c.identity);
    expect(views, hasLength(1));
    expect(views.single.assignments, hasLength(2));
  });
  for (final private in [false, true]) {
    test('居民任职只允许私权：$private', () async {
      final c = Chain();
      await c.seed(who: resident, private: private);
      if (private) {
        expect(
          (await c.service().fetchPersonViews(c.identity)).single.personCid,
          resident,
        );
      } else {
        await expectLater(
          c.service().fetchPersonViews(c.identity),
          throwsFormatException,
        );
      }
    });
  }
  for (final missing in [
    'AccountIdByCid',
    'CidRegistry',
  ]) {
    test('缺少$missing不授予钱包资格', () async {
      final c = Chain();
      await c.seed();
      c.rows.remove(hex(c.key('Identity', missing, [text(person)])));
      expect(
        await c.service().walletAssignments(c.identity, ['0x${'01' * 32}']),
        isEmpty,
      );
    });
  }
  test('反向错配及撤销状态不授予资格', () async {
    final c = Chain();
    await c.seed();
    c.put('Identity', 'CidByAccountId', [
      Uint8List.fromList(List.filled(32, 1)),
    ], vec(resident));
    expect(
      await c.service().walletAssignments(c.identity, ['0x${'01' * 32}']),
      isEmpty,
    );
    c.binding(person, 1, active: false);
    expect(
      await c.service().walletAssignments(c.identity, ['0x${'01' * 32}']),
      isEmpty,
    );
  });
  test('岗位资料与键主体不符、重复分页及不完整批读均失败', () async {
    final c = Chain();
    await c.seed();
    c.shortBatch = true;
    await expectLater(
      c.service().fetchAssignments(c.identity),
      throwsFormatException,
    );
    c.shortBatch = false;
    c.duplicatePage = true;
    await expectLater(
      c.service().fetchAssignments(c.identity),
      throwsFormatException,
    );
    c.duplicatePage = false;
    c.rows[hex(c.roles.single)] = Uint8List.fromList([
      ...vec(institution),
      ...vec('OTHER'),
      ...vec('岗位'),
      0,
      0,
      ...uint(1, 4),
    ]);
    await expectLater(
      c.service().fetchAssignments(c.identity),
      throwsFormatException,
    );
  });
  test('任期依据最终块Timestamp，不使用设备日期', () async {
    final c = Chain();
    await c.seed(term: true, termEnd: 100);
    expect(await c.service().fetchAssignments(c.identity), hasLength(1));
    await c.seed(term: true, termEnd: 99);
    expect(await c.service().fetchAssignments(c.identity), isEmpty);
  });
}
