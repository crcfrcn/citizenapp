// 管理机构目录、链上状态、账户、任职及编解码。

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:citizen_chain/balance.dart';
import 'package:citizen_citizen/data.dart'
    show
        deriveInstitutionAccountIdByName,
        deriveInstitutionFeeAccountId,
        deriveInstitutionMainAccountId,
        kReservedNameFee,
        kReservedNameHe,
        kReservedNameMain,
        kReservedNameSafetyFund,
        kReservedNameStake;
import 'package:citizen_citizen/directory.dart'
    show
        PublicInstitutionAssignmentsPage,
        PublicInstitutionRepository,
        formatAreaPath,
        provinceFullNameByCode;
import 'package:citizen_citizen/legislation.dart'
    show LawListPage, LawRegion, LawTier;
import 'package:citizen_citizen/page.dart' show GovernanceNavigation;
import 'package:citizen_citizen/proposal.dart'
    show
        GovernanceProposalFeed,
        LocalProposalSummary,
        ProposalCardHeader,
        ProposalContext,
        ProposalContextResolver,
        ProposalDisplayMeta,
        ProposalEntryPage,
        ProposalLocalStore,
        ProposalRole,
        ProposalWithDetail;
import 'package:citizen_citizen/runtime.dart' show RuntimeUpgradeDetailPage;
import 'package:citizen_storage/user.dart'
    as app_store
    show Admin, Entity, UserIsar;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

part 'registry.dart';

// 严格解码机构管理冻结载荷；底层SCALE读取复用SDK，不从当前任职倒推提案内容。 / Strictly decode the agency to manage the frozen load; the underlying SCALE reads and reuses the SDK, and does not reverse the content of the proposal from the current position.

class InstitutionProposalCodec {
  InstitutionProposalCodec._();

  static InstitutionProposalInfo? decode(
    CitizenNetwork network,
    BigInt id,
    Uint8List raw,
  ) {
    try {
      final outer = _Reader(raw);
      final length = outer.count(102400);
      final data = outer.take(length);
      outer.finish();
      final read = _Reader(data);
      final tag = utf8.decode(read.take(8));
      if (tag != 'pub-mgmt' && tag != 'pri-mgmt') {
        throw const FormatException('机构管理域无效');
      }
      final action = read.byte();
      if (action == 2) {
        final cid = read.text(32);
        final account = citizenAccountIdFromBytes(read.take(32)).substring(2);
        final beneficiary = citizenCc58FromAccountIdBytes(
          network,
          read.take(32),
        );
        final proposer = citizenCc58FromAccountIdBytes(network, read.take(32));
        read.finish();
        return CloseProposalInfo(
          network: network,
          proposalId: id,
          actorCidNumber: cid,
          institutionAccountId: account,
          beneficiary: beneficiary,
          proposer: proposer,
        );
      }
      final rows = <InstitutionDetailRow>[];
      String cid;
      if (action == 3 || action == 5) {
        final codeBytes = read.take(4);
        final code = InstitutionCodeLabel.codeToString(codeBytes);
        cid = read.text(32);
        final parts = cid.split('-');
        final canonical = InstitutionCodeLabel.codeBytes(code);
        if (code.isEmpty ||
            !List.generate(
              4,
              (i) => canonical[i] == codeBytes[i],
            ).every((v) => v) ||
            parts.length != 4 ||
            parts[1].length != 5 ||
            parts[1].substring(0, 4) != code.padRight(4, '0')) {
          throw const FormatException('机构码与CID不一致');
        }
        if (action == 3) {
          _governance(read, rows, tag == 'pub-mgmt');
        } else {
          final changes = read.count(64);
          final roles = <String>{};
          for (var i = 0; i < changes; i++) {
            final role = read.text(64);
            if (!role.startsWith('R_') || !roles.add(role)) {
              throw const FormatException('政策岗位无效或重复');
            }
            rows.add(InstitutionDetailRow('完整替换原生权限', role));
            _permissions(read, rows);
          }
          final threshold = read.option();
          if (!threshold && changes == 0) throw const FormatException('政策为空');
          if (threshold) {
            final value = read.u32();
            if (value < 2) throw const FormatException('共同阈值无效');
            rows.add(
              InstitutionDetailRow('目标共同阈值', '$value（由原阈值批准，执行后影响后续提案）'),
            );
          } else {
            rows.add(const InstitutionDetailRow('共同阈值', '保持不变'));
          }
          rows.add(
            InstitutionDetailRow(
              '期望机构状态指纹',
              _hex(read.take(32)),
              copyable: true,
            ),
          );
        }
      } else if (action == 4) {
        cid = read.text(32);
        final count = read.count(1989);
        if (count == 0) throw const FormatException('账户集合为空');
        final names = <String>{}, accounts = <String>{};
        for (var i = 0; i < count; i++) {
          final name = read.text(128),
              bytes = read.take(32),
              account = _hex(bytes);
          if (!names.add(name) || !accounts.add(account)) {
            throw const FormatException('账户重复');
          }
          rows.add(
            InstitutionDetailRow(
              '新增账户：$name',
              citizenCc58FromAccountIdBytes(network, bytes),
              copyable: true,
            ),
          );
        }
        rows.add(
          InstitutionDetailRow(
            '发起账户',
            citizenCc58FromAccountIdBytes(network, read.take(32)),
            copyable: true,
          ),
        );
      } else {
        throw const FormatException('未知机构管理动作');
      }
      read.finish();
      return InstitutionChangeInfo(
        proposalId: id,
        actorCidNumber: cid,
        action: action,
        rows: rows,
      );
    } on Object {
      return null;
    }
  }

  static void _governance(
    _Reader read,
    List<InstitutionDetailRow> rows,
    bool public,
  ) {
    final mutations = read.count(1989), seen = <String>{};
    for (var i = 0; i < mutations; i++) {
      final kind = read.byte();
      if (kind == 0) {
        final name = read.text(128), term = read.boolean(), seats = read.u32();
        if (seats == 0 || seats > 1989) throw const FormatException('席位无效');
        rows.add(
          InstitutionDetailRow(
            '创建岗位',
            '$name；席位$seats；${term ? '要求任期' : '无任期'}；岗位码由执行时生成',
          ),
        );
        _permissions(read, rows);
        final count = _assignments(read, rows, public, term: term);
        if (count > seats) throw const FormatException('任职超过席位');
      } else if ([1, 2, 3].contains(kind)) {
        final code = read.text(64);
        if (!seen.add(code)) throw const FormatException('岗位操作重复');
        if (kind == 1) {
          rows.add(InstitutionDetailRow('岗位改名：$code', read.text(128)));
        } else if (kind == 2) {
          rows.add(InstitutionDetailRow('删除岗位', '$code；同时删除当前权限及任职，岗位码不复用'));
        } else {
          final term = read.boolean(), seats = read.u32(), status = read.byte();
          if (!code.startsWith('R_') ||
              seats == 0 ||
              seats > 1989 ||
              status > 1) {
            throw const FormatException('岗位属性无效');
          }
          rows.add(
            InstitutionDetailRow(
              '配置岗位：$code',
              '席位$seats；${term ? '要求任期' : '无任期'}；${status == 0 ? '启用' : '停用'}',
            ),
          );
        }
      } else {
        throw const FormatException('未知岗位操作');
      }
    }
    final changes = read.count(1989), roles = <String>{};
    for (var i = 0; i < changes; i++) {
      final code = read.text(64);
      if (!roles.add(code)) throw const FormatException('任职集合重复');
      rows.add(InstitutionDetailRow('完整替换岗位任职', code));
      final count = _assignments(read, rows, public);
      if (count == 0) rows.add(const InstitutionDetailRow('目标任职', '清空'));
    }
    final representative = read.option();
    if (representative) {
      final kind = read.byte();
      if (kind == 0) {
        final family = read.text(128),
            given = read.text(128),
            person = _person(read, public);
        rows.add(InstitutionDetailRow('任命法定代表人', '$family$given；$person'));
      } else if (kind == 1) {
        rows.add(const InstitutionDetailRow('法定代表人', '解除'));
      } else {
        throw const FormatException('法代操作无效');
      }
    }
    if (mutations == 0 && changes == 0 && !representative) {
      throw const FormatException('治理内容为空');
    }
  }

  static void _permissions(_Reader read, List<InstitutionDetailRow> rows) {
    final count = read.count(256), seen = <String>{};
    if (count == 0) throw const FormatException('链上岗位权限为空');
    for (var i = 0; i < count; i++) {
      final module = read.text(32),
          action = read.u32(),
          operation = read.byte();
      if (operation > 1 || !seen.add('$module:$action:$operation')) {
        throw const FormatException('权限无效或重复');
      }
      rows.add(
        InstitutionDetailRow(
          '原生权限',
          '$module / $action / ${operation == 0 ? '发起' : '表决'}',
        ),
      );
    }
  }

  static int _assignments(
    _Reader read,
    List<InstitutionDetailRow> rows,
    bool public, {
    bool? term,
  }) {
    final count = read.count(1989), seen = <String>{};
    for (var i = 0; i < count; i++) {
      final person = _person(read, public),
          start = read.u32(),
          end = read.u32(),
          source = read.byte();
      final reference = read.bytes(128), status = read.byte();
      if (!seen.add(person) ||
          source > 5 ||
          status > 1 ||
          !((start == 0 && end == 0) || (start > 0 && end >= start)) ||
          (term == true && start == 0) ||
          (term == false && start != 0)) {
        throw const FormatException('任职数据无效');
      }
      const origins = ['创世', '注册局', '普选', '互选', '提名任免', '机构治理'];
      rows.add(
        InstitutionDetailRow(
          '任职人员',
          '$person；日序$start—$end；${origins[source]}；${status == 0 ? '有效' : '停用'}；来源引用${reference.isEmpty ? '由本次业务生成' : _hex(reference)}',
        ),
      );
    }
    return count;
  }

  static String _person(_Reader read, bool public) {
    final person = read.text(32);
    if (!InstitutionRoleStorageCodec.isPersonCid(person) ||
        (public && !person.split('-')[1].startsWith('CTZN'))) {
      throw const FormatException('人员CID无效');
    }
    return person;
  }

  static String _hex(List<int> data) =>
      '0x${data.map((v) => v.toRadixString(16).padLeft(2, '0')).join()}';
}

/// 仅集中业务边界和游标检查，整数及compact编码由SDK唯一实现读取。 / Only centralize business boundary and cursor check, and integer and compact code are uniquely read by SDK.
class _Reader {
  _Reader(this.data);
  final Uint8List data;
  int offset = 0;
  Uint8List take(int length) {
    if (length < 0 || offset + length > data.length) {
      throw const FormatException('载荷截断');
    }
    final value = Uint8List.sublistView(data, offset, offset + length);
    offset += length;
    return value;
  }

  int byte() => take(1)[0];
  int u32() => CitizenScale.readUnsigned(take(4), 0, 4).toInt();
  bool boolean() {
    final value = byte();
    if (value > 1) throw const FormatException('bool无效');
    return value == 1;
  }

  bool option() => boolean();
  int count(int maximum) {
    final (value, size) = CitizenScale.readCompact(data, offset);
    if (size <= 0 || value < 0 || value > maximum) {
      throw const FormatException('集合长度无效');
    }
    offset += size;
    return value;
  }

  Uint8List bytes(int maximum) => take(count(maximum));
  String text(int maximum) {
    final value = utf8.decode(bytes(maximum));
    if (value.isEmpty) throw const FormatException('文本为空');
    return value;
  }

  void finish() {
    if (offset != data.length) throw const FormatException('载荷有尾随字节');
  }
}

// 严格解码机构岗位、人员CID任职及投票计划的SCALE布局。 / Strictly decode the SCALE layout of institutional positions, personnel CID positions and voting plans.

/// 机构岗位和人员任职的严格SCALE解码器。 / Strict SCALE decoder for institutional positions and personnel.
class InstitutionRoleStorageCodec {
  InstitutionRoleStorageCodec._();

  static InstitutionRole? decodeRole(Uint8List data) {
    try {
      var offset = 0;
      final cid = _readBytes(data, offset, minLength: 1, maxLength: 32);
      if (cid == null) return null;
      offset = cid.$2;
      final code = _readBytes(data, offset, minLength: 1, maxLength: 64);
      if (code == null) return null;
      offset = code.$2;
      final name = _readBytes(data, offset, minLength: 1, maxLength: 128);
      if (name == null) return null;
      offset = name.$2;
      if (offset + 6 != data.length ||
          data[offset] > 1 ||
          data[offset + 1] > 1 ||
          CitizenScale.readUnsigned(data, offset + 2, 4) == BigInt.zero) {
        return null;
      }
      return InstitutionRole(
        cidNumber: utf8.decode(cid.$1),
        roleCode: utf8.decode(code.$1),
        roleName: utf8.decode(name.$1),
        termRequired: data[offset] == 1,
        status: InstitutionRoleStatus.values[data[offset + 1]],
        seats: CitizenScale.readUnsigned(data, offset + 2, 4).toInt(),
      );
    } on FormatException {
      return null;
    }
  }

  static List<InstitutionAssignment>? decodeAssignments(Uint8List data) {
    var offset = 0;
    final count = _readCompact(data, offset);
    if (count == null) return null;
    offset += count.$2;
    final out = <InstitutionAssignment>[];
    final seats = <String>{};
    for (var i = 0; i < count.$1; i++) {
      final cid = _readBytes(data, offset, minLength: 1, maxLength: 32);
      if (cid == null) return null;
      offset = cid.$2;
      final person = _readUtf8(data, offset, minLength: 1, maxLength: 32);
      if (person == null || !isPersonCid(person.$1)) return null;
      offset = person.$2;
      final code = _readBytes(data, offset, minLength: 1, maxLength: 64);
      if (code == null) return null;
      offset = code.$2;
      if (offset + 9 > data.length) return null;
      final termStart = CitizenScale.readUnsigned(data, offset, 4).toInt();
      offset += 4;
      final termEnd = CitizenScale.readUnsigned(data, offset, 4).toInt();
      offset += 4;
      final source = data[offset++];
      final sourceRef = _readBytes(data, offset, maxLength: 128);
      if (sourceRef == null) return null;
      offset = sourceRef.$2;
      if (offset >= data.length ||
          source >= InstitutionAssignmentSource.values.length) {
        return null;
      }
      final status = data[offset++];
      if (status > 1) return null;
      try {
        if (!seats.add(
          '${utf8.decode(cid.$1)}:${utf8.decode(code.$1)}:${person.$1}',
        )) {
          return null;
        }
        out.add(
          InstitutionAssignment(
            cidNumber: utf8.decode(cid.$1),
            personCid: person.$1,
            roleCode: utf8.decode(code.$1),
            termStart: termStart,
            termEnd: termEnd,
            source: InstitutionAssignmentSource.values[source],
            sourceRef: _displaySourceRef(sourceRef.$1),
            active: status == 0,
          ),
        );
      } on FormatException {
        return null;
      }
    }
    return offset == data.length ? out : null;
  }

  /// 公权只允许CTZN；私权还允许NATP，机构码必须取完整CID中的四位类型。 / Public rights only allow CTZN; private rights also allow NATP, and the institution code must take the four-digit type in the complete CID.
  static bool isPersonCid(String cid, {bool private = true}) {
    final parts = cid.split('-');
    if (parts.length != 4 ||
        !RegExp(r'^[A-Z]{2}[0-9]{3}$').hasMatch(parts[0]) ||
        !RegExp(r'^[0-9]{9}$').hasMatch(parts[2]) ||
        !RegExp(r'^[0-9]{4}$').hasMatch(parts[3]) ||
        !RegExp(r'^(CTZN|NATP)[0-9A-Z]$').hasMatch(parts[1])) {
      return false;
    }
    return parts[1].startsWith('CTZN') ||
        (private && parts[1].startsWith('NATP'));
  }

  /// 冻结选民按人员CID解码，同一岗位重复人员和尾随字节均拒绝。 / Frozen voters are decoded according to personnel CID, and duplicate personnel and tailing bytes in the same position are rejected.
  static List<String>? decodePersons(Uint8List data) {
    final count = _readCompact(data, 0);
    if (count == null || count.$1 > data.length) return null;
    var offset = count.$2;
    final persons = <String>[];
    for (var i = 0; i < count.$1; i++) {
      final person = _readUtf8(data, offset, minLength: 1, maxLength: 32);
      if (person == null ||
          !isPersonCid(person.$1) ||
          persons.contains(person.$1)) {
        return null;
      }
      offset = person.$2;
      persons.add(person.$1);
    }
    return offset == data.length ? persons : null;
  }

  /// 来源引用是业务字节：可读文本原样显示，其余与 Node 一样展示完整十六进制。 / The source reference is a business byte: the readable text is displayed as it is, and the rest display the complete hexadecimal system like Node.
  /// 仅此字段允许二进制；CID、岗位码及其余 SCALE 边界仍严格解码。 / ONLY THIS FIELD ALLOWS BINDARY; CID, JOB CODE AND OTHER SCALE BOUNDARIES ARE STILL STRICTLY DECOCTED.
  static String _displaySourceRef(List<int> bytes) {
    try {
      final text = utf8.decode(bytes);
      if (!RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(text)) return text;
    } on FormatException {
      // 合法来源引用可以是提案编号等二进制数据，不属于结构解码错误。 / The legal source reference can be binary data such as proposal number, which is not a structural decoding error.
    }
    return '0x${_hex(bytes)}';
  }

  /// 严格解码完整机构岗位授权主体。 / Strictly decode the authorized subject of the complete institutional post.
  static RoleSubject? decodeRoleSubject(Uint8List data) {
    final decoded = _decodeRoleSubjectAt(data, 0);
    return decoded != null && decoded.$2 == data.length ? decoded.$1 : null;
  }

  /// 严格解码业务动作标识。 / Strictly decode the business action identification.
  static BusinessActionId? decodeBusinessActionId(Uint8List data) {
    final decoded = _decodeBusinessActionIdAt(data, 0);
    return decoded != null && decoded.$2 == data.length ? decoded.$1 : null;
  }

  /// 严格解码岗位业务权限。 / Strictly decode the business authority of the position.
  static RoleBusinessPermission? decodeRoleBusinessPermission(Uint8List data) {
    final decoded = _decodeRoleBusinessPermissionAt(data, 0);
    return decoded != null && decoded.$2 == data.length ? decoded.$1 : null;
  }

  /// 严格解码 `InstitutionRolePermissions[(cid, role_code)]` 的完整向量值。 / Strictly decode the complete vector value of `InstitutionRolePermissions[(cid, role_code)]`.
  static List<RoleBusinessPermission>? decodeRolePermissions(Uint8List data) {
    final count = _readCompact(data, 0);
    if (count == null || count.$1 > 256) return null;
    var offset = count.$2;
    final permissions = <RoleBusinessPermission>[];
    final seen = <String>{};
    for (var index = 0; index < count.$1; index++) {
      final permission = _decodeRoleBusinessPermissionAt(data, offset);
      if (permission == null) return null;
      offset = permission.$2;
      final item = permission.$1;
      final key =
          '${item.roleSubject.cidNumber}:${item.roleSubject.roleCode}:'
          '${item.businessActionId.moduleTag}:${item.businessActionId.actionCode}:'
          '${item.operation.index}';
      if (!seen.add(key)) return null;
      permissions.add(item);
    }
    return offset == data.length ? List.unmodifiable(permissions) : null;
  }

  static (RoleBusinessPermission, int)? _decodeRoleBusinessPermissionAt(
    Uint8List data,
    int offset,
  ) {
    final role = _decodeRoleSubjectAt(data, offset);
    if (role == null) return null;
    final action = _decodeBusinessActionIdAt(data, role.$2);
    if (action == null || action.$2 >= data.length) return null;
    final operation = data[action.$2];
    if (operation >= RolePermissionOperation.values.length) return null;
    return (
      RoleBusinessPermission(
        roleSubject: role.$1,
        businessActionId: action.$1,
        operation: RolePermissionOperation.values[operation],
      ),
      action.$2 + 1,
    );
  }

  /// 严格解码机构岗位或个人多签授权主体。 / Strictly decode the institutional position or the individual multi-signing authorization subject.
  static AuthorizationSubject? decodeAuthorizationSubject(Uint8List data) {
    final decoded = _decodeAuthorizationSubjectAt(data, 0);
    return decoded != null && decoded.$2 == data.length ? decoded.$1 : null;
  }

  /// 严格解码业务模块绑定的投票计划。 / Strictly decode the voting plan bound by the business module.
  static VotePlan? decodeVotePlan(Uint8List data) {
    final action = _decodeBusinessActionIdAt(data, 0);
    if (action == null) return null;
    final accountId = _readUtf8(data, action.$2, minLength: 1, maxLength: 32);
    if (accountId == null || accountId.$1 != action.$1.moduleTag) return null;
    final proposer = _decodeAuthorizationSubjectAt(data, accountId.$2);
    if (proposer == null) return null;
    final count = _readCompact(data, proposer.$2);
    if (count == null || count.$1 < 1 || count.$1 > 256) return null;
    var offset = proposer.$2 + count.$2;
    final voters = <AuthorizationSubject>[];
    final voterKeys = <String>{};
    for (var index = 0; index < count.$1; index++) {
      final voter = _decodeAuthorizationSubjectAt(data, offset);
      if (voter == null) return null;
      offset = voter.$2;
      final key = voter.$1.isInstitution
          ? 'i:${voter.$1.roleSubject!.cidNumber}:${voter.$1.roleSubject!.roleCode}'
          : 'p:${voter.$1.accountId}';
      if (!voterKeys.add(key)) return null;
      voters.add(voter.$1);
    }
    if (offset >= data.length) return null;
    final engine = data[offset++];
    if (engine >= VotingEngineKind.values.length ||
        offset + 32 != data.length) {
      return null;
    }
    if (proposer.$1.isInstitution) {
      if (voters.any((voter) => !voter.isInstitution)) return null;
    } else {
      if (voters.length != 1 ||
          voters.single.isInstitution ||
          voters.single.accountId != proposer.$1.accountId) {
        return null;
      }
    }
    return VotePlan(
      businessActionId: action.$1,
      proposalOwner: accountId.$1,
      proposerSubject: proposer.$1,
      voterSubjects: List.unmodifiable(voters),
      votingEngine: VotingEngineKind.values[engine],
      businessObjectHash: _hex(data.sublist(offset, offset + 32)),
    );
  }

  static (RoleSubject, int)? _decodeRoleSubjectAt(Uint8List data, int offset) {
    final cid = _readUtf8(data, offset, minLength: 1, maxLength: 32);
    if (cid == null) return null;
    final roleCode = _readUtf8(data, cid.$2, minLength: 1, maxLength: 64);
    if (roleCode == null) return null;
    return (RoleSubject(cidNumber: cid.$1, roleCode: roleCode.$1), roleCode.$2);
  }

  static (BusinessActionId, int)? _decodeBusinessActionIdAt(
    Uint8List data,
    int offset,
  ) {
    final moduleTag = _readUtf8(data, offset, minLength: 1, maxLength: 32);
    if (moduleTag == null || moduleTag.$2 + 4 > data.length) return null;
    final actionCode = CitizenScale.readUnsigned(data, moduleTag.$2, 4).toInt();
    return (
      BusinessActionId(moduleTag: moduleTag.$1, actionCode: actionCode),
      moduleTag.$2 + 4,
    );
  }

  static (AuthorizationSubject, int)? _decodeAuthorizationSubjectAt(
    Uint8List data,
    int offset,
  ) {
    if (offset >= data.length) return null;
    final kind = data[offset++];
    if (kind == 0) {
      final role = _decodeRoleSubjectAt(data, offset);
      return role == null
          ? null
          : (AuthorizationSubject.institution(role.$1), role.$2);
    }
    if (kind == 1 && offset + 32 <= data.length) {
      return (
        AuthorizationSubject.personalMultisig(
          _hex(data.sublist(offset, offset + 32)),
        ),
        offset + 32,
      );
    }
    return null;
  }

  static (String, int)? _readUtf8(
    Uint8List data,
    int offset, {
    required int minLength,
    required int maxLength,
  }) {
    final value = _readBytes(
      data,
      offset,
      minLength: minLength,
      maxLength: maxLength,
    );
    if (value == null) return null;
    try {
      return (utf8.decode(value.$1), value.$2);
    } on FormatException {
      return null;
    }
  }

  static (Uint8List, int)? _readBytes(
    Uint8List data,
    int offset, {
    int minLength = 0,
    required int maxLength,
  }) {
    final compact = _readCompact(data, offset);
    if (compact == null) return null;
    if (compact.$1 < minLength || compact.$1 > maxLength) return null;
    final start = offset + compact.$2;
    final end = start + compact.$1;
    if (end > data.length) return null;
    return (Uint8List.sublistView(data, start, end), end);
  }

  static (int, int)? _readCompact(Uint8List data, int offset) {
    try {
      final decoded = CitizenScale.readCompact(data, offset);
      return decoded.$2 <= 4 ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

// 统一表示按CID分类的机构资料及固定治理账户。 / Unified representation of institutional information and fixed governance accounts classified by CID.

// 统一机构实体(机构界面整合)——合并公权 `entity` 与治理 / Unify institutional entities (institutional interface integration) - merge public power `entity` and governance
// `InstitutionInfo` 两套并行模型为一套。 / `InstitutionInfo` two sets of parallel models are one set.
//
//
// - 所有机构本质都是按 CID `institution_code` 分类的公权多签账户,差异只在权责。 / - All institutions are essentially public authority multiple accounts classified according to CID `institution_code`, and the difference is only in authority and responsibility.
//   本实体是五子 tab(广场/立法/选举/治理/公权)与统一详情页的唯一机构模型。 / This entity is the only institutional model of the five sub-tab (square/legislation/election/governance/public power) and the unified detail page.
// - 身份字段来自 finalized 链快照目录 + Isar;创世治理机构的固定账户 hex / - The identity field comes from the finalized chain snapshot directory + Isar; the fixed account hex of the creation governance agency
//   由 [builtinAccounts] 承载(china 创世常量,不可派生),其余机构主/费/自定义账户 / Carried by [builtinAccounts] (china Genesis constant, non-derivable), the rest of the institution owner/fee/custom account
//   一律本地派生(account_derivation,零网络)。 / All local derivation (account_derivation, zero network).
// - 机构分类(是否固定治理 / 是否机构账户)统一从机构码派生, / - Institutional classification (whether fixed governance / whether institutional account) is uniformly derived from the institutional code,
//   单一源 = 本文件的 InstitutionCodeLabel，绝不另立第二套。 / The single source is InstitutionCodeLabel in this file; do not introduce a second classification.

/// 单个机构的统一信息载体(不可变)。 / The unified information carrier of a single institution (immutable).
class Institution {
  const Institution({
    required this.network,
    required this.cidNumber,
    required this.fullName,
    required this.orgCode,
    required this.shortName,
    required this.fullNameZh,
    required this.shortNameZh,
    required this.fullNameEn,
    required this.shortNameEn,
    this.status = 'ACTIVE',
    this.provinceCode = '',
    this.cityCode = '',
    this.townCode = '',
    this.parentCid,
    this.familyName,
    this.givenName,
    this.legalCid,
    this.legalAccount,
    this.accountCount = 0,
    this.accountNames = const [],
    this.builtinAccounts,
  });

  final CitizenNetwork network;

  /// 链上身份标识(CID 号,机构码内含于第二段)。 / On-chain identification (CID number, the institution code is included in the second paragraph).
  final String cidNumber;

  /// 机构全称(与链端 `full_name` 对齐)。 / The full name of the institution (aligned with the chain end `full_name`).
  final String fullName;

  /// 机构本国语言简称；与链端 short_name 一致，必填且不以其它字段补值。
  final String shortName;
  final String fullNameZh;
  final String shortNameZh;
  final String fullNameEn;
  final String shortNameEn;

  /// 机构码(CID 号第二段,如 NRC/PRC/PRB/CGOV/NLG…)。机构分类唯一依据。 / Agency code (the second paragraph of CID, such as NRC/PRC/PRB/CGOV/NLG...). The only basis for institutional classification.
  final String orgCode;

  final String status;

  /// 所属省/市/镇 code(行政区唯一真源键;名字由字典 join,见 行政区目录)。 / Province/city/town code (the only true source key of the administrative region; the name is joined by the dictionary, see the administrative region directory).
  final String provinceCode;
  final String cityCode;
  final String townCode;

  /// 所属上级法人 CID 号(仅非法人 UNIN 机构有值;法人为 null)。 / The CID number of the superior legal person (only the unincorporated UNIN institution is valuable; the legal person is null).
  final String? parentCid;

  /// 法定代表人的姓、名(公开目录字段,无则详情页留空)。 / The surname and first name of the legal representative (public directory field, if there is no detail page left blank).
  final String? familyName;
  final String? givenName;
  final String? legalCid;
  final String? legalAccount;

  final int accountCount;
  final List<String> accountNames;

  /// 创世治理机构的链上固定账户集合(china 创世常量,不可派生)。 / The collection of on-chain fixed accounts of Genesis governance institutions (china Genesis constant, non-derivable).
  /// 普通机构为 null —— 账户走本地派生。由仓库在加载创世治理机构时附加。 / The general institution is null - the account is derived locally. It is added by the repository when loading the creation governance agency.
  final InstitutionAccounts? builtinAccounts;

  /// 储备治理三档旧 UI 类型;其它机构统一返回 account,真实分类看 org_code。 / Reserve the old UI type of the third gear; other institutions return the account uniformly, and see org_code for the real classification.
  int get orgType {
    switch (orgCode) {
      case 'NRC':
        return OrgType.nrc;
      case 'PRC':
        return OrgType.prc;
      case 'PRB':
        return OrgType.prb;
      default:
        return OrgType.institution;
    }
  }

  /// 是否链端固定治理档。 / Whether the chain end is fixed in the management file.
  bool get isFixedGovernance => InstitutionCodeLabel.isFixedGovernance(orgCode);

  /// 是否非法人机构(挂上级法人;详情页加显「所属上级法人全称」)。 / Whether it is an unincorporated organization (hang a superior legal person; add "the full name of the superior legal person" on the details page).
  bool get isUnincorporated => parentCid != null && parentCid!.isNotEmpty;

  /// 详情页直接显示机构本国语言简称；六字段已在读取时完整校验。

  /// 主账户 AccountId:创世治理机构用 china 固定 hex,其余本地派生。 / Main account AccountId: The creation governance agency uses china to fix the hex, and the rest is derived locally.
  Uint8List mainAccountIdBytes() {
    final baked = builtinAccounts?.mainAccountId;
    if (baked != null && baked.isNotEmpty) {
      return citizenAccountIdBytes(baked);
    }
    return deriveInstitutionMainAccountId(network, cidNumber);
  }

  /// 主账户 ID（小写 `0x` + 64 位 hex）。 / Main account ID (small `0x` + 64-bit hex).
  String get mainAccountId => citizenAccountIdFromBytes(mainAccountIdBytes());

  /// 附加创世固定账户集合。 / Additional Genesis fixed account collection.
  Institution withBuiltinAccounts(InstitutionAccounts accounts) => Institution(
    network: network,
    fullNameZh: fullNameZh,
    shortNameZh: shortNameZh,
    fullNameEn: fullNameEn,
    shortNameEn: shortNameEn,
    cidNumber: cidNumber,
    fullName: fullName,
    orgCode: orgCode,
    shortName: shortName,
    status: status,
    provinceCode: provinceCode,
    cityCode: cityCode,
    townCode: townCode,
    parentCid: parentCid,
    familyName: familyName,
    givenName: givenName,
    legalCid: legalCid,
    legalAccount: legalAccount,
    accountCount: accountCount,
    accountNames: accountNames,
    builtinAccounts: accounts,
  );

  /// 由创世静态账户项构造(回退路径:目录未同步时仍可展示)。 / Constructed by Genesis static account items (regress path: it can still be displayed when the directory is not synchronized).
  /// 地域 code 注册表项不带,留空 → 所属地按目录就绪后回填;账户用 baked 集合。 / The geographical code registration form item is not included, leave it blank → the place of affiliation is ready according to the directory and filled in; the account is collected with baked.
  factory Institution.fromGovernanceInfo(
    CitizenNetwork network,
    InstitutionInfo info,
  ) {
    final code = switch (info.orgType) {
      OrgType.nrc => 'NRC',
      OrgType.prc => 'PRC',
      OrgType.prb => 'PRB',
      _ => info.adminCode ?? '',
    };
    return Institution(
      network: network,
      cidNumber: info.cidNumber,
      fullName: info.fullName,
      shortName: info.shortName,
      fullNameZh: info.fullNameZh,
      shortNameZh: info.shortNameZh,
      fullNameEn: info.fullNameEn,
      shortNameEn: info.shortNameEn,
      orgCode: code,
      builtinAccounts: info.accounts,
    );
  }

  /// 由公权目录 Isar 实体构造(统一路径:全部机构身份来自目录)。 / Constructed by the public authority directory Isar entity (unified path: all institutional identities come from the directory).
  factory Institution.fromPublicEntity(
    CitizenNetwork network,
    app_store.Entity e,
  ) {
    return Institution(
      network: network,
      cidNumber: e.cidNumber,
      fullName: e.fullName,
      shortName: e.shortName,
      fullNameZh: e.fullNameZh,
      shortNameZh: e.shortNameZh,
      fullNameEn: e.fullNameEn,
      shortNameEn: e.shortNameEn,
      orgCode: e.orgCode,
      status: e.cidState,
      provinceCode: e.provinceCode,
      cityCode: e.cityCode,
      townCode: e.townCode,
      parentCid: e.parentCid,
      familyName: e.familyName,
      givenName: e.givenName,
      legalCid: e.legalCid,
      legalAccount: e.legalAccount,
      accountCount: e.accountCount,
      accountNames: e.accountNames,
    );
  }
}

// 定义机构和多签共用资料、账户集合及公开身份编码工具。 / Define institutions and multiple signatures to share information, account collection and public identity coding tools.

/// 提案展示号格式化（双层 ID）：`2026000123` 风格。 / Proposal display number formatting (double-layer ID): `2026000123` style.
///
/// 主键 `proposal_id` 是全局单调 u128,与展示无关。展示号由链上 / The primary key `proposal_id` is a global monotone u128, which has nothing to do with the display. The display number is on the chain.
/// `ProposalDisplayId[id] = ProposalDisplayMeta { year, seq_in_year }`
/// 反查得到,本函数把它拼成纯数字字符串(年份 + 6 位补零序号)。 / It can be checked that this function spells it into a pure number string (year + 6-digit zero serial number).
///
/// 当 `seq_in_year` 突破 6 位(>=1_000_000)时自动扩展到 7、8 位等, / When `seq_in_year` breaks through 6 bits (>=1_000_000), it automatically expands to 7, 8 bits, etc.
/// 不会截断。 / It won't be cut off.
String formatProposalId(ProposalDisplayMeta? meta) {
  if (meta == null) return '—';
  final seq = meta.seqInYear.toString().padLeft(6, '0');
  return '${meta.year}$seq';
}

class OrgType {
  OrgType._();

  /// 国家储委会 National Reserve Committee / National Reserve Committee
  static const int nrc = 0;

  /// 省储委会 Provincial Reserve Committee / Provincial Reserve Committee
  static const int prc = 1;

  /// 省储行 Provincial Reserve Bank / Provincial Reserve Bank Provincial Reserve Bank
  static const int prb = 2;

  /// 其它机构（包括注册机构与非储备类固定治理机构）。 / Other institutions (including registered institutions and non-reserve fixed governance institutions).
  static const int institution = 3;

  static String label(int orgType) {
    switch (orgType) {
      case nrc:
        return '国家储委会';
      case prc:
        return '省储委会';
      case prb:
        return '省储行';
      case institution:
        return '机构';
      default:
        return '未知';
    }
  }
}

/// 治理机构及多签账户的制度账户集合。 / A collection of institutional accounts of governance institutions and multi-signed accounts.
///
/// 内置治理机构没有笼统的 `account`；链端按主账户、费用账户、 / There is no general `account` in the built-in governance institution; the chain end is based on the main account, fee account,
/// 国家储委会安全基金/两和基金账户、省储行永久质押账户分别建模。 / Model the National Reserve Committee safety fund and Reconciliation Fund accounts and the Provincial Reserve Bank permanent-staking accounts separately.
/// 所有机构强制具有主账户与费用账户；个人多签不使用本类型。 / All institutions are required to have a main account and a fee account; individuals do not use this type for multiple signatures.
class InstitutionAccounts {
  const InstitutionAccounts({
    required this.mainAccountId,
    required this.feeAccountId,
    this.safetyFundAccountId,
    this.heAccountId,
    this.stakeAccountId,
  });

  /// 主账户 AccountId（规范形式：小写 `0x` + 64 位十六进制）。 / Main account AccountId (standard form: lowercase `0x` + 64-bit hexadecimal).
  final String mainAccountId;

  /// 费用账户 AccountId hex；所有机构强制存在。 / Fee account AccountId hex; all institutions are required to exist.
  final String feeAccountId;

  /// 安全基金账户 AccountId hex；仅国家储委会存在。 / Safety fund account AccountId hex; only the National Reserve Committee exists.
  final String? safetyFundAccountId;

  /// 两和基金账户 hex（Reconciliation Fund，链端 NRC_HE_ACCOUNT）；仅国家储委会存在。 / Reconciliation Fund account hex (NRC_HE_ACCOUNT on-chain); available only for the National Reserve Committee.
  final String? heAccountId;

  /// 永久质押账户 AccountId hex；仅省储行存在。 / Permanent staking account AccountId hex; only Provincial Reserve Bank exists.
  final String? stakeAccountId;
}

/// 单个机构或多签账户的结构化信息。 / Structured information of a single institution or multiple accounts.
class InstitutionInfo {
  const InstitutionInfo({
    required this.fullName,
    required this.shortName,
    required this.fullNameZh,
    required this.shortNameZh,
    required this.fullNameEn,
    required this.shortNameEn,
    required this.cidNumber,
    required this.orgType,
    required this.accounts,
    this.adminCode,
    this.internalThresholdOverride,
  });

  /// 机构全称,与后端/链端 `full_name` 对齐。 / The full name of the institution is aligned with the back-end/chain end `full_name`.
  final String fullName;

  /// 机构简称,与后端/链端 `short_name` 对齐。 / The abbreviation of the mechanism is aligned with the back-end/chain end `short_name`.
  final String shortName;
  final String fullNameZh;
  final String shortNameZh;

  /// 机构英文全称,与后端/链端 `full_name_en` 对齐。 / The full English name of the institution is aligned with the back-end/chain end `full_name_en`.
  final String fullNameEn;

  /// 机构英文简称,与后端/链端 `short_name_en` 对齐。 / The English abbreviation of the institution is aligned with the back-end/chain end `short_name_en`.
  final String shortNameEn;

  /// 链上机构身份唯一主键（与 Rust `cid_number` 完全一致）。 / The unique primary key of the identity of the on-chain institution (exactly consistent with Rust `cid_number`).
  /// 任何主/费/安全基金/两和基金/质押/自定义账户都不得替代本字段。 / No main, fee, safety fund, Reconciliation Fund, staking, or custom account may substitute for this field.
  final String cidNumber;

  /// 机构类型：0=NRC, 1=PRC, 2=PRB。 / Institution type: 0=NRC, 1=PRC, 2=PRB.
  final int orgType;

  /// 注册机构账户管理员更换使用的机构码（如 "CGOV"/"CGOV" 等注册机构 CID 码）。 / The agency code used by the account administrator of the registered institution (such as the CID code of the registered institution such as "CGOV"/"CGOV").
  final String? adminCode;

  /// 制度账户集合。 / System account collection.
  ///
  /// 所有机构使用完整账户集合；个人多签不使用本字段。 / All institutions use a complete account collection; individuals do not use this field for multiple signatures.
  final InstitutionAccounts accounts;

  /// 机构资金操作的默认主账户。 / The default main account of institutional fund operation.
  /// 本字段只是账户参数，不得替代机构 `cid_number`。 / This field is only an account parameter and cannot replace the institution `cid_number`.
  String get mainAccountId => accounts.mainAccountId;

  /// 机构账户的动态阈值覆盖。 / Dynamic threshold coverage of institutional accounts.
  final int? internalThresholdOverride;

  /// 是否为链上注册机构。个人多签不属于机构。 / Whether it is an on-chain registration agency. Individuals who sign more than one do not belong to the institution.
  bool get isRegisteredInstitution =>
      orgType == OrgType.institution &&
      !InstitutionCodeLabel.isFixedGovernance(adminCode ?? '');

  /// 内部投票通过阈值。 / Internal vote to pass the threshold.
  int get internalThreshold {
    if (internalThresholdOverride != null) return internalThresholdOverride!;
    final fixedByCode = InstitutionCodeLabel.fixedGovernanceThreshold(
      adminCode ?? '',
    );
    if (fixedByCode != null) return fixedByCode;
    switch (orgType) {
      case OrgType.nrc:
        return 13;
      case OrgType.prc:
        return 6;
      case OrgType.prb:
        return 6;
      case OrgType.institution:
        return 0;
      default:
        return 0;
    }
  }

  /// 联合投票中的机构权重。 / Institutional weight in joint voting.
  int get jointVoteWeight {
    switch (orgType) {
      case OrgType.nrc:
        return 19;
      case OrgType.prc:
      case OrgType.prb:
        return 1;
      default:
        return 0;
    }
  }

  InstitutionInfo copyWith({
    String? fullName,
    String? shortName,
    String? fullNameZh,
    String? shortNameZh,
    String? fullNameEn,
    String? shortNameEn,
    String? cidNumber,
    int? orgType,
    InstitutionAccounts? accounts,
    String? adminCode,
    int? internalThresholdOverride,
  }) {
    return InstitutionInfo(
      fullName: fullName ?? this.fullName,
      shortName: shortName ?? this.shortName,
      fullNameZh: fullNameZh ?? this.fullNameZh,
      shortNameZh: shortNameZh ?? this.shortNameZh,
      fullNameEn: fullNameEn ?? this.fullNameEn,
      shortNameEn: shortNameEn ?? this.shortNameEn,
      cidNumber: cidNumber ?? this.cidNumber,
      orgType: orgType ?? this.orgType,
      accounts: accounts ?? this.accounts,
      adminCode: adminCode ?? this.adminCode,
      internalThresholdOverride:
          internalThresholdOverride ?? this.internalThresholdOverride,
    );
  }
}

// 定义机构内部管理提案的完整展示内容；不以本机详情授予投票资格。 / Define the complete display content of the internal management proposal of the institution; do not grant voting qualifications with local details.

/// 一行冻结业务内容。原始值完整保存，页面可另行决定布局和复制方式。 / One line freezes the business content. The original value is saved intact, and the layout and copying method of the page can be decided separately.
class InstitutionDetailRow {
  const InstitutionDetailRow(this.label, this.value, {this.copyable = false});
  final String label;
  final String value;
  final bool copyable;
  Map<String, Object?> toJson() => {
    'label': label,
    'value': value,
    'copyable': copyable,
  };
}

/// 机构管理共用详情接口；状态、票据和阈值快照仍由投票引擎提供。 / Institutional management shared detail interface; status, bills and threshold snapshots are still provided by the voting engine.
abstract interface class InstitutionProposalInfo {
  BigInt get proposalId;
  String get actorCidNumber;
  String get title;
  List<InstitutionDetailRow> get rows;
  Map<String, Object?> toJson();

  static InstitutionProposalInfo? fromJson(
    CitizenNetwork network,
    BigInt id,
    Map<String, Object?> json,
  ) {
    try {
      final cid = json['actor_cid_number'];
      if (cid is! String || cid.isEmpty) return null;
      if (json['kind'] == 'institution_close') {
        final account = json['institution_account_id'],
            beneficiary = json['beneficiary'],
            proposer = json['proposer'];
        if (account is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(account) ||
            beneficiary is! String ||
            beneficiary.isEmpty ||
            proposer is! String ||
            proposer.isEmpty) {
          return null;
        }
        return CloseProposalInfo(
          network: network,
          proposalId: id,
          actorCidNumber: cid,
          institutionAccountId: account,
          beneficiary: beneficiary,
          proposer: proposer,
        );
      }
      final action = json['action'], values = json['rows'];
      if (json['kind'] != 'institution_change' ||
          action is! int ||
          ![3, 4, 5].contains(action) ||
          values is! List ||
          values.isEmpty ||
          values.length > 8192) {
        return null;
      }
      final rows = <InstitutionDetailRow>[];
      for (final row in values) {
        if (row is! Map ||
            row['label'] is! String ||
            (row['label'] as String).isEmpty ||
            row['value'] is! String ||
            row['copyable'] is! bool) {
          return null;
        }
        rows.add(
          InstitutionDetailRow(
            row['label'] as String,
            row['value'] as String,
            copyable: row['copyable'] as bool,
          ),
        );
      }
      return InstitutionChangeInfo(
        proposalId: id,
        actorCidNumber: cid,
        action: action,
        rows: rows,
      );
    } on Object {
      return null;
    }
  }
}

/// 岗位、账户新增和原生政策只保存载荷中真实存在的目标内容，不倒推历史人员。 / Posts, new accounts and native policies only preserve the real target content in the payload, and do not reverse the historical personnel.
class InstitutionChangeInfo implements InstitutionProposalInfo {
  InstitutionChangeInfo({
    required this.proposalId,
    required this.actorCidNumber,
    required this.action,
    required List<InstitutionDetailRow> rows,
  }) : rows = List.unmodifiable(rows);
  @override
  final BigInt proposalId;
  @override
  final String actorCidNumber;
  final int action;
  @override
  final List<InstitutionDetailRow> rows;
  @override
  String get title => switch (action) {
    3 => '岗位与任职治理',
    4 => '新增机构账户',
    5 => '原生权限与共同阈值政策',
    _ => throw StateError('未知机构管理动作'),
  };
  @override
  Map<String, Object?> toJson() => {
    'kind': 'institution_change',
    'actor_cid_number': actorCidNumber,
    'action': action,
    'rows': rows.map((r) => r.toJson()).toList(),
  };
}

/// 公权/私权机构 关闭机构多签账户提案详情（从链上 ProposalData 解码）。 / Public/private institutions close the details of the multi-signing account proposal of the institution (decoded from ProposalData on the chain).
///
/// 链上 SCALE 布局（`pub-mgmt`/`pri-mgmt` + ACTION_CLOSE = 2 前缀之后）： / On-chain SCALE layout (after `pub-mgmt`/`pri-mgmt` + ACTION_CLOSE = 2 prefix):
///   actor_cid_number + institution_account_id: AccountId32(32)
///   + beneficiary: AccountId32(32) + proposer: AccountId32(32)
class CloseProposalInfo implements InstitutionProposalInfo {
  const CloseProposalInfo({
    required this.network,
    required this.proposalId,
    required this.actorCidNumber,
    required this.institutionAccountId,
    required this.beneficiary,
    required this.proposer,
    this.status,
  });

  @override
  final BigInt proposalId;
  @override
  final String actorCidNumber;

  final CitizenNetwork network;

  /// 销户提案的公开结果及快照使用 64 位小写十六进制正文。 / The public results and snapshots of the cancellation proposal use 64-digit lowercase hexadecimal text.
  final String institutionAccountId;

  /// 受益人 CC58 地址。 / The address of the beneficiary is CC58.
  final String beneficiary;

  /// 发起人 CC58 地址。 / The address of the promoter CC58.
  final String proposer;

  /// 0表示投票中，1表示通过，2表示否决，null表示未知。 / 0=voting, 1=passed, 2=rejected, null=unknown。
  final int? status;

  @override
  String get title => '关闭机构账户';
  @override
  List<InstitutionDetailRow> get rows => [
    InstitutionDetailRow(
      '机构账户',
      citizenCc58FromAccountIdBytes(network, institutionBytes),
      copyable: true,
    ),
    InstitutionDetailRow('受益账户', beneficiary, copyable: true),
    InstitutionDetailRow('发起账户', proposer, copyable: true),
  ];
  @override
  Map<String, Object?> toJson() => {
    'kind': 'institution_close',
    'actor_cid_number': actorCidNumber,
    'institution_account_id': institutionAccountId,
    'beneficiary': beneficiary,
    'proposer': proposer,
  };

  /// 机构多签 AccountId32。 / The institution signs more than AccountId32.
  Uint8List get institutionBytes =>
      citizenAccountIdBytes('0x$institutionAccountId');

  CloseProposalInfo copyWithStatus(int? newStatus) {
    return CloseProposalInfo(
      network: network,
      proposalId: proposalId,
      actorCidNumber: actorCidNumber,
      institutionAccountId: institutionAccountId,
      beneficiary: beneficiary,
      proposer: proposer,
      status: newStatus,
    );
  }
}

// 按机构码将统一目录分类到立法、治理和公权视图。 / Classify the unified catalog into legislative, governance and public power views according to the institutional code.

/// 机构所属的子 tab 业务分组(仅机构视图三类;公权为全集不单列)。 / The sub-tab business grouping to which the institution belongs (only the three categories of institutional views; the public power is not a single list).
enum InstitutionTabGroup {
  /// 立法机构:立法律条文(国家/省立法院含参众议会、市立法会、国家公民教育委员会)。 / Legislative body: make legal provisions (national/provincial legislative courts including the Senate, the Municipal Legislative Council, and the National Civic Education Commission).
  legislation,

  /// 治理机构:区块链/货币治理(国家储委会/省储委会/省储行)。≠ 宪法「自治政府」(机构界面整合)。 / Governance Agency: Blockchain/Monetary Governance (National Reserve Board/Provincial Reserve Bank/Provincial Reserve Bank). ≠ Constitution "autonomous government" (institutional interface integration).
  governance,

  /// 其它公权机构(行政/司法/监察/公安…),只在公权 tab 出现。 / Other public authority (administration/judiciary/supervision/public security...) only appears in the public power tab.
  other,
}

/// 立法 tab 机构码集合(机构界面整合):国家/省立法院(含参众议会)、市立法会、 / Legislative tab institutional code collection (institutional interface integration): national/provincial legislative court (including the Senate), municipal legislative council,
/// 国家公民教育委员会(起草教育类法案,宪法第十/四十四条 → 立法职能)。 / National Civil Education Commission (Drafting Education Acts, Articles 10/44 of the Constitution → Legislative Functions).
const Set<String> kLegislationCodes = <String>{
  'NLG', // 国家立法院 / National Legislative Yuan
  'NSN', // 国家参议会 / National Councilors
  'NRP', // 国家众议会 / National Assembly
  'PLG', // 省立法院 / Provincial Legislative Yuan
  'PSN', // 省参议会 / Provincial Council
  'PRP', // 省众议会 / Provincial Assembly
  'CLEG', // 市立法会(市公民立法委员会) / Municipal Legislative Council (City Citizens Legislative Committee)
  'NED', // 国家公民教育委员会 / National Civic Education Commission
};

/// 治理 tab 机构码集合:仅储备治理三档,不等同于链端全部固定治理档。 / Governance tab institutional code collection: only reserve three governance files, which is not equivalent to all fixed governance files at the chain end.
const Set<String> kGovernanceCodes = <String>{'NRC', 'PRC', 'PRB'};

/// 机构分类工具(纯函数,单一源)。 / Institutional classification tool (pure function, single source).
class InstitutionClassification {
  const InstitutionClassification._();

  /// 是否立法机构(立法 tab 过滤谓词)。 / Whether it is a legislative body (legislative tab filter predicates).
  static bool isLegislation(String orgCode) =>
      kLegislationCodes.contains(orgCode);

  /// 是否治理机构(治理 tab 过滤谓词)。 / Whether to govern the institution (governance tab filter predicate).
  static bool isGovernance(String orgCode) =>
      kGovernanceCodes.contains(orgCode);

  /// 机构所属业务分组(立法/治理/其它)。公权 tab 不依赖本分组(全集)。 / Business groups to which the institution belongs (legislation/governance/others). Public power tab does not depend on this group (complete collection).
  static InstitutionTabGroup groupOf(String orgCode) {
    if (isLegislation(orgCode)) return InstitutionTabGroup.legislation;
    if (isGovernance(orgCode)) return InstitutionTabGroup.governance;
    return InstitutionTabGroup.other;
  }

  /// 机构码人机展示标签(复用单一源:固定治理/个人多签特化中文,其余返回码本身)。 / Institutional code man-machine display label (reuse single source: fixed governance/personal multi-sign specialized Chinese, the rest return code itself).
  static String label(String orgCode) =>
      InstitutionCodeLabel.codeLabel(orgCode);
}

// 定义机构岗位、任职、业务权限及投票计划的链协议模型。 / Define the chain protocol model of institutional positions, positions, business authority and voting plans.

/// 机构岗位状态，序号与 entity runtime 枚举一致。 / The position status of the institution, the serial number is consistent with the entity runtime enumeration.
enum InstitutionRoleStatus { active, inactive }

/// 岗位对一个业务动作拥有的权限操作，序号与 runtime SCALE 枚举一致。 / The position has the permission to operate a business action, and the serial number is consistent with the runtime SCALE enumeration.
enum RolePermissionOperation { propose, vote }

/// 业务模块静态指定的投票引擎，序号与 runtime SCALE 枚举一致。 / The serial number of the statically specified voting engine of the business module is consistent with the runtime SCALE enumeration.
enum VotingEngineKind { internal, joint, election, legislation }

/// 完整机构岗位授权主体；CID 和岗位码缺一不可。 / Complete institutional position authorization subject; CID and post code are indispensable.
class RoleSubject {
  const RoleSubject({required this.cidNumber, required this.roleCode});

  final String cidNumber;
  final String roleCode;
}

/// 业务模块与模块内动作的稳定标识。 / Stable identification of business modules and actions in the module.
class BusinessActionId {
  const BusinessActionId({required this.moduleTag, required this.actionCode});

  final String moduleTag;
  final int actionCode;
}

/// 一条完整岗位业务权限。 / A complete position business authority.
class RoleBusinessPermission {
  const RoleBusinessPermission({
    required this.roleSubject,
    required this.businessActionId,
    required this.operation,
  });

  final RoleSubject roleSubject;
  final BusinessActionId businessActionId;
  final RolePermissionOperation operation;
}

/// 机构岗位或个人多签授权主体。 / Institutional positions or individuals sign more than authorized subjects.
///
/// 两个字段只允许存在其一；构造器固定分支，避免调用方混合主体。 / Only one of the two fields is allowed to exist; the constructor fixes the branch to avoid the caller mixing the subject.
class AuthorizationSubject {
  const AuthorizationSubject.institution(this.roleSubject) : accountId = null;

  const AuthorizationSubject.personalMultisig(this.accountId)
    : roleSubject = null;

  final RoleSubject? roleSubject;
  final String? accountId;

  bool get isInstitution => roleSubject != null;
}

/// 业务模块创建提案时绑定的投票计划。 / The voting plan bound when the business module creates the proposal.
class VotePlan {
  const VotePlan({
    required this.businessActionId,
    required this.proposalOwner,
    required this.proposerSubject,
    required this.voterSubjects,
    required this.votingEngine,
    required this.businessObjectHash,
  });

  final BusinessActionId businessActionId;
  final String proposalOwner;
  final AuthorizationSubject proposerSubject;
  final List<AuthorizationSubject> voterSubjects;
  final VotingEngineKind votingEngine;
  final String businessObjectHash;
}

/// 管理员任职来源，序号与 entity runtime 枚举一致。 / The service source of the administrator, the serial number is consistent with the entity runtime enumeration.
enum InstitutionAssignmentSource {
  genesis,
  registry,
  popularElection,
  mutualElection,
  nominationAppointment,
  institutionGovernance,
}

extension InstitutionAssignmentSourceLabel on InstitutionAssignmentSource {
  String get label => switch (this) {
    InstitutionAssignmentSource.genesis => '创世',
    InstitutionAssignmentSource.registry => '注册局',
    InstitutionAssignmentSource.popularElection => '普选',
    InstitutionAssignmentSource.mutualElection => '互选',
    InstitutionAssignmentSource.nominationAppointment => '提名任免',
    InstitutionAssignmentSource.institutionGovernance => '机构内部治理',
  };
}

/// 机构岗位定义；岗位只在所属机构 CID 内唯一。 / Definition of institutional position; the position is only unique in the CID of the institution to which it belongs.
class InstitutionRole {
  const InstitutionRole({
    required this.cidNumber,
    required this.roleCode,
    required this.roleName,
    required this.termRequired,
    required this.status,
    required this.seats,
  });

  final String cidNumber;
  final String roleCode;
  final String roleName;
  final bool termRequired;
  final InstitutionRoleStatus status;
  final int seats;
}

/// 管理员钱包与机构岗位的一条任职关系。 / A relationship between the administrator's wallet and the position of the institution.
class InstitutionAssignment {
  const InstitutionAssignment({
    required this.cidNumber,
    required this.personCid,
    required this.roleCode,
    required this.termStart,
    required this.termEnd,
    required this.source,
    required this.sourceRef,
    required this.active,
    this.roleName = '',
    this.termRequired = false,
  });

  final String cidNumber;
  final String personCid;
  final String roleCode;
  final String roleName;
  final bool termRequired;
  final int termStart;
  final int termEnd;
  final InstitutionAssignmentSource source;
  final String sourceRef;
  final bool active;

  /// 日序只用于链上比较；展示统一转换为 UTC 公历日期。 / The daily order is only used for on-chain comparison; the display is uniformly converted into UTC Gregorian date.
  String get termLabel {
    if (!termRequired) return '无固定任期';
    if (termStart == 0 && termEnd == 0) return '待写入';
    String day(int value) {
      if (value == 0) return '—';
      final date = DateTime.fromMillisecondsSinceEpoch(
        value * Duration.millisecondsPerDay,
        isUtc: true,
      );
      return '${date.year.toString().padLeft(4, '0')}/'
          '${date.month.toString().padLeft(2, '0')}/'
          '${date.day.toString().padLeft(2, '0')}';
    }

    return '${day(termStart)}-${day(termEnd)}';
  }

  /// 与 runtime 一致按 UTC 纪元日判断有效任职；起止日均包含在任期内。 / Consistent with runtime, valid tenure is judged according to the UTC era; the start and end dates are included in the term of office.
  bool isEffectiveOnDay(int currentDay) {
    if (!active) return false;
    if (!termRequired) return termStart == 0 && termEnd == 0;
    return termStart > 0 && termStart <= currentDay && currentDay <= termEnd;
  }

  InstitutionAssignment withRole(InstitutionRole role) => InstitutionAssignment(
    cidNumber: cidNumber,
    personCid: personCid,
    roleCode: roleCode,
    roleName: role.roleName,
    termRequired: role.termRequired,
    termStart: termStart,
    termEnd: termEnd,
    source: source,
    sourceRef: sourceRef,
    active: active,
  );
}

/// 机构查询主体仅保存机构CID及所属公私权类别，不保存独立管理员钱包。 / The inquiry subject of the institution only saves the CID of the institution and its public and private rights categories, and does not save the wallet of the independent administrator.
class InstitutionIdentity {
  const InstitutionIdentity({
    required this.cidNumber,
    required this.orgCode,
    this.kind,
    this.accountLabel = '',
  });
  factory InstitutionIdentity.fromInstitution(InstitutionInfo institution) =>
      InstitutionIdentity(
        cidNumber: institution.cidNumber,
        orgCode:
            institution.adminCode ??
            switch (institution.orgType) {
              0 => 'NRC',
              1 => 'PRC',
              2 => 'PRB',
              _ => throw ArgumentError('机构缺少机构码'),
            },
        kind: institution.adminCode == null
            ? 0
            : InstitutionCodeLabel.isUnincorporated(institution.adminCode!)
            ? null
            : InstitutionCodeLabel.entityKind(institution.adminCode!),
        accountLabel: institution.shortName,
      );
  final String cidNumber;
  final String orgCode;
  final int? kind;
  final String accountLabel;
  String get pallet => switch (kind) {
    0 => 'PublicEntity',
    1 => 'PrivateEntity',
    _ => throw StateError('机构所属公私权类别尚未查链'),
  };
}

/// 同一人员在一个机构的有效任职；当前钱包只是同块链上解析结果。 / The same person has a valid position in an institution; the current wallet is only parsing the results on the same blockchain.
class InstitutionPersonView {
  const InstitutionPersonView({
    required this.personCid,
    required this.accountId,
    required this.assignments,
    this.familyName = '',
    this.givenName = '',
  });
  final String familyName;
  final String givenName;
  final String personCid;
  final String? accountId;
  final List<InstitutionAssignment> assignments;
}

/// 同一最终块的岗位容量与有效任职人员，空席不丢失。 / The position capacity and effective personnel of the same final block, and the vacant seats will not be lost.
class InstitutionRoster {
  const InstitutionRoster({
    required this.roles,
    required this.persons,
    this.block,
  });
  final List<InstitutionRole> roles;
  final List<InstitutionPersonView> persons;
  final CitizenBlockRef? block;

  String encode() => jsonEncode({
    'version': 1,
    'number': block!.number.toString(),
    'hash': block!.hash,
    'roles': [
      for (final r in roles)
        [
          r.cidNumber,
          r.roleCode,
          r.roleName,
          r.termRequired,
          r.status.name,
          r.seats,
        ],
    ],
    'persons': [
      for (final p in persons)
        [
          p.personCid,
          p.accountId,
          p.familyName,
          p.givenName,
          [
            for (final a in p.assignments)
              [
                a.cidNumber,
                a.roleCode,
                a.termStart,
                a.termEnd,
                a.source.name,
                a.sourceRef,
                a.active,
              ],
          ],
        ],
    ],
  });

  static InstitutionRoster? decode(String? raw, String cid) {
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      if (json['version'] != 1) return null;
      final roles = <String, InstitutionRole>{};
      for (final List<dynamic> row in json['roles'] as List) {
        if (row[0] != cid || roles.containsKey(row[1]) || (row[5] as int) <= 0)
          return null;
        roles[row[1] as String] = InstitutionRole(
          cidNumber: cid,
          roleCode: row[1] as String,
          roleName: row[2] as String,
          termRequired: row[3] as bool,
          status: InstitutionRoleStatus.values.byName(row[4] as String),
          seats: row[5] as int,
        );
      }
      final persons = <InstitutionPersonView>[];
      for (final List<dynamic> row in json['persons'] as List) {
        final person = row[0] as String;
        final account = row[1] as String?;
        if (account != null && !isCitizenAccountId(account)) return null;
        final assignments = <InstitutionAssignment>[];
        for (final List<dynamic> assignment in row[4] as List) {
          final role = roles[assignment[1]];
          if (assignment[0] != cid || role == null) return null;
          assignments.add(
            InstitutionAssignment(
              cidNumber: cid,
              personCid: person,
              roleCode: role.roleCode,
              termStart: assignment[2] as int,
              termEnd: assignment[3] as int,
              source: InstitutionAssignmentSource.values.byName(
                assignment[4] as String,
              ),
              sourceRef: assignment[5] as String,
              active: assignment[6] as bool,
            ).withRole(role),
          );
        }
        persons.add(
          InstitutionPersonView(
            personCid: person,
            accountId: account,
            familyName: row[2] as String,
            givenName: row[3] as String,
            assignments: List.unmodifiable(assignments),
          ),
        );
      }
      final hash = json['hash'] as String;
      final number = BigInt.parse(json['number'] as String);
      if (!RegExp(r'^0x[0-9a-fA-F]{64}$').hasMatch(hash) || number.isNegative)
        return null;
      return InstitutionRoster(
        roles: List.unmodifiable(roles.values),
        persons: List.unmodifiable(persons),
        block: CitizenBlockRef(
          hash: hash,
          number: number,
          finality: CitizenBlockFinality.finalized,
        ),
      );
    } on Object {
      return null;
    }
  }
}

// 按机构CID组合链上名册和提案状态，余额交由SDK独立管理。 / According to the status of the roster and proposal on the CID combination chain of the institution, the balance is managed independently by SDK.

/// 机构提案摘要(详情页提案列表用)。 / Summary of institutional proposals (for the list of proposals on the details page).
class InstitutionProposalSummary {
  const InstitutionProposalSummary({
    required this.proposalId,
    required this.idLabel,
    required this.status,
  });

  final BigInt proposalId;
  final String idLabel;

  /// 0=表决中 1=通过 2=否决 3=已执行 4=执行失败。 / 0=in voting 1=pass 2=veto 3=executed 4=execution failed.
  final int status;

  String get statusLabel => switch (status) {
    1 => '已通过',
    2 => '已否决',
    3 => '已执行',
    4 => '执行失败',
    _ => '表决中',
  };
}

/// 统一机构链态读服务接口(可注入 fake 单测)。 / Unified mechanism chain state reading service interface (can inject fake single test).
abstract interface class InstitutionChainState {
  /// 同一最终块读取岗位容量与有效任职人员。 / The same final block reads the job capacity and the effective staff.
  Future<InstitutionRoster> roster(Institution institution);

  /// 该机构当年提案(按 subject_cid_numbers 包含机构 CID 过滤当年缓存)。 / The proposal of the institution in that year (filter the cache of the year by subject_cid_numbers containing the CID of the institution).
  Future<List<InstitutionProposalSummary>> proposals(Institution institution);
}

/// 生产实现:复用既有链读基础设施。链读需联网,真机验证。 / Production realization: reuse the existing chain reading infrastructure. Chain reading needs to be networked and verified by real machine.
class LiveInstitutionChainState implements InstitutionChainState {
  LiveInstitutionChainState({
    required CitizenSdk chain,
    InstitutionChainService? adminService,
    required GovernanceProposalFeed? feed,
  }) : _adminService = adminService ?? InstitutionChainService(chain: chain),
       _feed = feed;

  final InstitutionChainService _adminService;
  final GovernanceProposalFeed? _feed;

  @override
  Future<InstitutionRoster> roster(Institution institution) {
    return _adminService.fetchRoster(institutionIdentityOf(institution));
  }

  @override
  Future<List<InstitutionProposalSummary>> proposals(
    Institution institution,
  ) async {
    final feed = _feed;
    if (feed == null) throw StateError('机构提案读取入口未装配');
    final all = await feed.currentYearProposals();
    final out = <InstitutionProposalSummary>[];
    for (final p in all) {
      if (p.meta.subjectCidNumbers.contains(institution.cidNumber)) {
        out.add(
          InstitutionProposalSummary(
            proposalId: p.meta.proposalId,
            idLabel: '提案 #${p.meta.proposalId}',
            status: p.meta.status,
          ),
        );
      }
    }
    return out;
  }
}

/// 机构 → 管理员账户身份(单一路由,机构码决定): / Agency → Administrator account identity (single route, agency code decision):
/// 所有机构统一以 CID 构造管理员主体，具体账户不进入授权身份。 / All institutions use CID to construct the administrator's main body, and specific accounts do not enter the authorized identity.
InstitutionIdentity institutionIdentityOf(Institution institution) {
  return InstitutionIdentity(
    cidNumber: institution.cidNumber,
    orgCode: institution.orgCode,
    kind: InstitutionCodeLabel.isUnincorporated(institution.orgCode)
        ? null
        : InstitutionCodeLabel.entityKind(institution.orgCode),
    accountLabel: institution.fullName,
  );
}

// 组合机构制度账户和命名账户的统一展示行。 / A unified display line of combined institutional system accounts and named accounts.

/// 单个机构账户行（标签 + AccountId + CC58 + 可选余额）。 / Single institutional account line (label + AccountId + CC58 + optional balance).
class InstitutionAccountRow {
  const InstitutionAccountRow({
    required this.label,
    required this.accountId,
    required this.accountAddress,
  });

  final String label;
  final String accountId;
  final String accountAddress;
}

/// 由机构构造全部账户行:固定治理档用 china 固定账户,普通机构本地派生。 / All account lines are constructed by the institution: the fixed governance file uses china fixed account, and the ordinary institution is derived locally.
List<InstitutionAccountRow> institutionAccountIdRows(Institution inst) {
  final network = inst.network;
  final baked = inst.builtinAccounts;
  if (baked != null) {
    final rows = <InstitutionAccountRow>[
      _rowFromAccountId(network, kReservedNameMain, baked.mainAccountId),
      _rowFromAccountId(network, kReservedNameFee, baked.feeAccountId),
    ];
    final safety = baked.safetyFundAccountId;
    if (safety != null) {
      rows.add(_rowFromAccountId(network, kReservedNameSafetyFund, safety));
    }
    final he = baked.heAccountId;
    if (he != null) rows.add(_rowFromAccountId(network, kReservedNameHe, he));
    final stake = baked.stakeAccountId;
    if (stake != null) {
      rows.add(_rowFromAccountId(network, kReservedNameStake, stake));
    }
    return rows;
  }

  // 普通机构:主 + 费用 + 链快照列出的附加账户(本地派生)。 / General institution: main + fee + additional account listed in the chain snapshot (local derivative).
  // custom_account_names 是快照字段名，不代表其中每项都允许用户自定义注册： / custom_account_names is a snapshot field name, which does not mean that each of them allows users to customize registration:
  // 制度账户必须先按保留名路由到专用 op_tag，普通名称才回落 OP_NAME。 / The system account must first be routed to the dedicated op_tag according to the reserved name, and the ordinary name must return to OP_NAME.
  final rows = <InstitutionAccountRow>[];
  final main = deriveInstitutionMainAccountId(network, inst.cidNumber);
  rows.add(
    InstitutionAccountRow(
      label: kReservedNameMain,
      accountId: citizenAccountIdFromBytes(main),
      accountAddress: citizenCc58FromAccountIdBytes(network, main),
    ),
  );
  final feeId = deriveInstitutionFeeAccountId(network, inst.cidNumber);
  rows.add(
    InstitutionAccountRow(
      label: kReservedNameFee,
      accountId: citizenAccountIdFromBytes(feeId),
      accountAddress: citizenCc58FromAccountIdBytes(network, feeId),
    ),
  );
  for (final name in inst.accountNames) {
    if (name.isEmpty || name == kReservedNameMain || name == kReservedNameFee) {
      continue;
    }
    final id = deriveInstitutionAccountIdByName(network, inst.cidNumber, name);
    rows.add(
      InstitutionAccountRow(
        label: name,
        accountId: citizenAccountIdFromBytes(id),
        accountAddress: citizenCc58FromAccountIdBytes(network, id),
      ),
    );
  }
  return rows;
}

InstitutionAccountRow _rowFromAccountId(
  CitizenNetwork network,
  String label,
  String accountId,
) {
  return InstitutionAccountRow(
    label: label,
    accountId: accountId,
    accountAddress: citizenCc58FromAccountId(network, accountId),
  );
}

// 提供固定治理机构目录、制度账户、联合投票常量及反向查找。 / Provide a directory of fixed governance institutions, institutional accounts, joint voting constants and reverse search.

/// 链上联合投票总票数。 / The total number of votes for joint voting on the chain.
int get jointVoteTotal => 19 + kPrcs.length + kProvincialBanks.length;

/// 链上联合投票立即通过阈值。 / The on-chain joint vote immediately passed the threshold.
const int jointVotePassThreshold = 105;

/// 通过机构唯一 CID 查找内置治理机构。 / Find the built-in governance agency through the unique CID of the institution.
InstitutionInfo? findInstitutionByCidNumber(String cidNumber) {
  for (final inst in [
    ...kNrc,
    ...kPrcs,
    ...kProvincialBanks,
    ...kFixedGovernanceInstitutions,
  ]) {
    if (inst.cidNumber == cidNumber) return inst;
  }
  return null;
}

/// 把明确属于个人多签的 32 字节执行账户包装为个人多签上下文。 / Package the 32-byte execution account that clearly belongs to the personal multi-signature into the personal multi-sign context.
///
/// 机构提案禁止调用本函数；机构只能按 `actor_cid_number` 查找，不能从 / The institutional proposal prohibits the call of this function; the institution can only search by `actor_cid_number`, not from
/// execution account、主账户或管理员钱包回落反推身份。 / The execution account, the main account or the administrator's wallet goes back and pushes the identity.

// 定义机构码的中文名称及治理分类展示。 / Define the Chinese name of the institution code and the governance classification display.

/// 机构码(CID institution_code)热钱包端表示与治理分类，由本文件 InstitutionCodeLabel 定义。 / InstitutionCodeLabel in this file defines the hot-wallet representation and governance classification of CID institution_code values.
///
/// 机构码取值与冷钱包 `citizenwallet/lib/signing/registry.dart` 对齐，沿用同一套 104 个码。
/// 链上治理按 4 字节 `institution_code` 派生固定治理、个人多签和机构账户分类。
///
/// 字节表示：机构码是 3~4 个大写 ASCII 字符，统一用 4 字节，3 字符码右补 `0`： / Byte representation: The institutional code is 3 to 4 uppercase ASCII characters, 4 bytes are uniformly used, and the 3 character code is right `0`:
///   NRC → [78,82,67,0]  CGOV → [67,71,79,86]  PMUL → [80,77,85,76]
class InstitutionCodeLabel {
  const InstitutionCodeLabel._();
  // 治理相关机构码常量(4 字节,3 字符码末位补 0) / Governance-related institutional code constants (4 bytes, 3 character code last bit supplement 0)
  /// 国家储委会(固定治理档)。"NRC\0"。 / National Reserve Commission (fixed governance file). NRC\0".
  static const List<int> nrc = [78, 82, 67, 0];

  /// 省公民储备委员会(固定治理档)。"PRC\0"。 / Provincial Citizen Reserve Committee (fixed governance file). PRC\0".
  static const List<int> prc = [80, 82, 67, 0];

  /// 省公民储备银行(固定治理档)。"PRB\0"。 / Provincial Citizen Reserve Bank (fixed governance file)." PRB\0".
  static const List<int> prb = [80, 82, 66, 0];

  /// 个人多签账户(不发号，仅链上/后端分类常量)。"PMUL"。 / Individual multi-signing account (no number, only on-chain/back-end classification constant)." PMUL".
  static const List<int> pmul = [80, 77, 85, 76];
  // 字节 ↔ 字符串 / Byte ↔ String
  /// 取前 4 字节，去掉尾部 0 字节，UTF-8 → 大写字符串。 / Take the first 4 bytes, remove the last 0 bytes, UTF-8 → capital string.
  static String codeToString(List<int> bytes) {
    var end = bytes.length < 4 ? bytes.length : 4;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    if (end == 0) return '';
    return utf8
        .decode(bytes.sublist(0, end), allowMalformed: true)
        .toUpperCase();
  }

  /// 字符串机构码 → 4 字节(右补 0，超 4 截断)。 / String mechanism code → 4 bytes (right supplement 0, more than 4 truncated).
  static List<int> codeBytes(String code) {
    final raw = utf8.encode(code.toUpperCase());
    final out = Uint8List(4);
    for (var i = 0; i < 4 && i < raw.length; i++) {
      out[i] = raw[i];
    }
    return out;
  }

  // 机构码分类清单(与链端 PUBLIC/PRIVATE/UNINCORPORATED 同源) / Organization code classification list (same source as the chain-end PUBLIC/PRIVATE/UNINCORPORATED)
  /// 公权法人机构码(A 国家级 38 + B 省级 17 + C 市级 17 + D 镇级 14 + 公立大学/学校 2)= 88。 / Public legal person code (A national level 38 + B provincial level 17 + C municipal level 17 + D town level 14 + public university/school 2) = 88.
  static const Set<String> _publicLegalCodes = <String>{
    // A 国家级单体(38) / A National Monomer (38)
    'PRS', 'FSC', 'FIB', 'FSS', 'FPR', 'FRG', 'MFA', 'MDF',
    'ARM', 'NAV', 'AIR', 'SPF', 'JOS', 'ARC', 'NVC', 'AFC',
    'SFC', 'MHS', 'NGB', 'NGC', 'MCW', 'FDA', 'MHU', 'MAG',
    'MCM', 'MFT', 'MEN', 'MTR', 'NLG', 'NSN', 'NRP', 'NJD',
    'NSP', 'FAC', 'FAU', 'FIV', 'NED', 'NRC',
    // B 省级类型(17) / B Provincial type (17)
    'PGV', 'PLG', 'PSN', 'PRP', 'PJD', 'PSP', 'PRC', 'PRB',
    'PDF', 'PHS', 'PCW', 'PHU', 'PAG', 'PCM', 'PFT', 'PEN',
    'PTR',
    // C 市级类型(17) / C Municipal type (17)
    'CGOV', 'CLEG', 'CSUP', 'CJUD', 'CEDU', 'CSLF', 'CDEF', 'CHSC', 'CCWF',
    'CHUD', 'CAGR', 'CCOM', 'CFIN', 'CENR', 'CTRN', 'CREG', 'CPOL',
    // D 镇级类型(14) / D Town-level type (14)
    'TGOV', 'TCWF', 'THUD', 'TAGR', 'TFIN', 'TDEF', 'THSC', 'TCOM', 'TENR',
    'TTRN', 'TPOL', 'TSLF', 'TSUP', 'TJUD',
    // 公立大学 / 公立学校 / Public universities / public schools
    'GUN', 'GSCH',
  };

  /// 私权法人机构码(有限合伙/股权/股份/公益/注册协会 + 私立/教会大学/学校)= 9。 / Private legal person code (limited partnership/equity/shares/public welfare/registered association + private/church university/school) = 9.
  static const Set<String> _privateLegalCodes = <String>{
    'SFLP',
    'SFGQ',
    'SFGF',
    'SFGY',
    'SFAS',
    'SUN',
    'JUN',
    'SFSC',
    'JSCH',
  };

  /// 非法人机构码(个体经营/无限合伙/非法人组织)= 3。 / Unincorporated organization code (self-employed/unlimited partnership/unincorporated organization) = 3.
  static const Set<String> _unincorporatedCodes = <String>{
    'SFGT',
    'SFGP',
    'UNIN',
  };
  // 治理策略派生(纯函数，热钱包唯一分类来源) / Governance strategy derivation (pure function, the only classification source of hot wallet)
  /// 是否为固定治理档机构码(国家储委会/省储委会/省储行/联邦注册局/国家司法院)。 / Whether it is a fixed governance file institution code (National Reserve Commission/Provincial Reserve Bank/Provincial Reserve Bank/Federal Registry/National Court of Justice).
  static bool isFixedGovernance(String code) {
    return code == 'NRC' ||
        code == 'PRC' ||
        code == 'PRB' ||
        code == 'FRG' ||
        code == 'NJD';
  }

  /// 固定治理档制度阈值，逐字镜像 runtime / Fixed governance file system threshold, word-by-word mirroring runtime
  /// `fixed_governance_pass_threshold`；其它机构返回 null 并读取链上动态阈值。 / `fixed_governance_pass_threshold`; other institutions return null and read the dynamic threshold on the chain.
  static int? fixedGovernanceThreshold(String code) => switch (code) {
    'NRC' => 13,
    'PRC' || 'PRB' => 6,
    'FRG' => 3,
    'NJD' => 8,
    _ => null,
  };

  /// 是否为个人多签账户机构码(PMUL)。 / Whether to sign the account institution code (PMUL) for an individual.

  /// 是否为公权法人机构码。 / Whether it is a public legal entity code.
  static bool isPublicLegal(String code) => _publicLegalCodes.contains(code);

  /// 是否为私权法人机构码。 / Whether it is a private legal person code.
  static bool isPrivateLegal(String code) => _privateLegalCodes.contains(code);

  /// 是否为非法人机构码。 / Whether it is an unincorporated institution code.
  static bool isUnincorporated(String code) =>
      _unincorporatedCodes.contains(code);

  /// 是否为机构账户机构码(公权/私权/非法人法人实体，经机构管理(public/private-manage)注册多签)。 / Whether it is the institutional account institution code (public rights/private rights/incorporated legal entities, registered and multi-signed by institutional management (public/private-manage).
  ///
  /// 个人/个人多签不算机构账户； / Individual/personal multi-signation is not counted as an institutional account;
  /// 固定治理档(NRC/PRC/PRB/FRG/NJD)是 china 内建创世账户，走固定治理路径，也不算机构账户。 / Fixed governance file (NRC/PRC/PRB/FRG/NJD) is a built-in Genesis account in China, which follows a fixed governance path and is not an institutional account.
  static bool isInstitution(String code) {
    if (isFixedGovernance(code)) return false;
    return isPublicLegal(code) ||
        isPrivateLegal(code) ||
        _unincorporatedCodes.contains(code);
  }

  /// 是否为注册多签动态阈值账户机构码(个人多签 或 机构账户)。 / Whether it is a registered multi-sign dynamic threshold account institution code (individual multi-sign or institutional account).
  /// 固定治理档不在内。镜像链端 `is_registered_multisig_code`。 / The fixed governance file is not in it. Mirror chain terminal `is_registered_multisig_code`.
  static bool isRegisteredMultisig(String code) {
    return isInstitution(code);
  }

  /// 公权法人和固定治理机构的人员任职由PublicEntity管理。 / The personnel of public legal persons and fixed governance institutions are managed by PublicEntity.
  static bool isPublicEntityCode(String code) =>
      isPublicLegal(code) || isFixedGovernance(code);
  static bool isPrivateEntityCode(String code) => isPrivateLegal(code);

  /// 非法人机构必须以实际链上所属模块确定类别，不能由机构码猜测。 / Unincorporated institutions must determine the category by the module to which they belong to the actual chain, and cannot be guessed by the institutional code.
  static int entityKind(String code) {
    if (isPublicEntityCode(code)) return 0;
    if (isPrivateEntityCode(code)) return 1;
    throw ArgumentError('机构所属类别需要查链: $code');
  }

  /// 机构码人机展示标签：固定治理档/个人多签特化为中文名，其余返回码字符串本身。 / Institutional code man-machine display label: fixed governance file/personal multi-sign specialization into Chinese name, and the rest returns the code string itself.
  static String codeLabel(String code) {
    switch (code) {
      case 'NRC':
        return '国家储委会';
      case 'PRC':
        return '省储委会';
      case 'PRB':
        return '省储行';
      case 'FRG':
        return '联邦注册局';
      case 'NJD':
        return '国家司法院';
      default:
        return code;
    }
  }
}

// 组合机构资料、账户、管理员、提案和关注等统一详情。 / Combine institutional information, accounts, administrators, proposals and concerns and other unified details.

/// 统一机构详情页(机构界面整合)——替代公权 `PublicInstitutionDetailPage` / Unified institutional details page (institutional interface integration) - alternative public power `PublicInstitutionDetailPage`
/// 与治理 `InstitutionDetailPage` 两套。 / Two sets of `InstitutionDetailPage` and governance.
///
/// 公共壳(信息卡/账户/管理员/提案列表/关注)对全部机构统一;按机构类型 / Public shell (information card/account/administrator/proposal list/follow) is unified for all institutions; according to the type of institution
/// dispatch 重型流: / Dispatch heavy flow:
/// - 储备治理三档(NRC/PRC/PRB):提案列表可点→`_openProposalDetail`; / - Reserve governance third gear (NRC/PRC/PRB): the list of proposals can be clicked →`_openProposalDetail`;
/// - 其余注册机构:提案列表仍走只读摘要,但发起提案/管理员激活共用统一入口。 / - Other registraries: the proposal list is still read-only summary, but the initiation of the proposal/administrator activates the shared unified entrance.
/// 提案能力由 `ProposalCapabilityRegistry` 判断,详情页不再散落机构码 if。 / The proposal capacity is judged by `ProposalCapabilityRegistry`, and the details page is no longer scattered with the institution code if.
class InstitutionDetailPage extends StatefulWidget {
  const InstitutionDetailPage({
    super.key,
    required this.cidNumber,
    required this.repository,
    this.chainState,
    this.subscriberCidNumberProvider,
    this.contextResolver,
  });

  final String cidNumber;
  final InstitutionRepository repository;

  /// 链态读服务(余额/管理员/提案);测试注入,默认 Live。 / Chain state reading service (balance/administrator/proposal); test injection, default Live.
  final InstitutionChainState? chainState;

  /// 可注入原角色/激活接口；测试与生产共用同一名册和权限加载路径。 / The original role/activation interface can be injected; the test and production share the same register and permission loading path.
  final ProposalContextResolver? contextResolver;

  /// 当前已注册公民的永久 CID（只用于本地关注关系归属）。 / Permanent CID of currently registered citizens (only used for local concern relationship attribution).
  ///
  /// 账户换绑后 CID 不变，因此关注列表不会随签名账户切换而分叉。 / The CID remains unchanged after the account is changed, so the follow list will not fork with the switching of the signature account.
  final Future<String?> Function()? subscriberCidNumberProvider;

  @override
  State<InstitutionDetailPage> createState() => _InstitutionDetailPageState();
}

class _InstitutionDetailPageState extends State<InstitutionDetailPage> {
  late final InstitutionChainState _chainState;
  GovernanceProposalFeed? _multisigTransferFeed;
  ProposalContextResolver? _contextResolver;
  bool _dependenciesReady = false;

  Institution? _inst;

  /// 提案/管理员入口使用的链上主体信息。所有机构都以目录或静态注册表中的 / The main information on the chain used by the proposal/administrator entrance. All institutions use the directory or static registry in
  /// CID 为唯一身份；账户集合只用于具体资金操作。 / CID is the only identity; the account collection is only used for specific fund operations.
  InstitutionInfo? _govInfo;
  bool get _isGovernance =>
      InstitutionClassification.isGovernance(_inst?.orgCode ?? '');

  bool _loading = true;

  String? _subscriberCidNumber;
  bool _subscribed = false;

  List<InstitutionAccountRow> _accounts = const [];
  String _areaPath = '';

  List<InstitutionPersonView> _adminViews = const [];
  List<InstitutionRole> _rosterRoles = const [];
  bool _assignmentsLoaded = false;
  bool _assignmentsLoading = false;
  bool _assignmentsFailed = false;
  CitizenBlockRef? _rosterBlock;
  CitizenBlockRef? _latestFinalized;
  bool _refreshingInstitution = false;
  CitizenSdk? _sdk;
  int _adminGeneration = 0;
  int _roleGeneration = 0;
  bool _roleLoading = false;
  bool _roleFailed = false;
  bool _openingProposal = false;
  StreamSubscription<CitizenSdkEvent>? _roleEvents;

  // 治理路径专用(管理员角色 / 激活 / 富提案列表)。 / Dedicated to governance path (administrator role / activation / rich proposal list).
  List<CitizenWalletStateAccount> _adminWallets = const [];
  bool _isCurrentUserAdmin = false;
  List<LocalProposalSummary> _govProposals = const [];
  Map<BigInt, ProposalWithDetail> _govProposalDetailsById = const {};

  // 公权路径专用(只读提案摘要)。 / Dedicated to the public power path (read-only abstract of the proposal).
  List<InstitutionProposalSummary> _publicProposals = const [];

  InstitutionIdentity? get _accountIdentity {
    final info = _govInfo;
    if (info == null) return null;
    try {
      return InstitutionIdentity.fromInstitution(info);
    } on ArgumentError {
      // 非治理且非注册账户身份暂无法解析 → 优雅降级(提案入口仍开,但需激活后才能发起)。 / Non-governance and non-registered account identity cannot be parsed for the time being → elegant downgrade (the proposal entrance is still open, but it needs to be activated before it can be launched).
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk?>();
    if (sdk == null) {
      final injectedChainState = widget.chainState;
      if (injectedChainState == null) {
        throw StateError('机构详情缺少 CitizenSDK');
      }
      // 只读 Widget 夹具可直接注入已经完成链投影的 InstitutionChainState； / Read-only Widget fixtures can directly inject the InstitutionChainState that has completed the chain projection;
      // 正式 App 根始终走下方唯一 CitizenSDK 实例。 / The official App root always follows the only CitizenSDK instance below.
      _chainState = injectedChainState;
      _dependenciesReady = true;
      _load();
      return;
    }
    _sdk = sdk;
    _latestFinalized = sdk.latestKnownFinalized;
    final wallet = sdk;
    final multisigFeed = context.read<GovernanceNavigation?>()?.proposalFeed(
      sdk,
      skipPersonal: false,
    );
    _multisigTransferFeed = multisigFeed;
    final adminService = InstitutionChainService(chain: sdk);
    _chainState =
        widget.chainState ??
        LiveInstitutionChainState(
          chain: sdk,
          adminService: adminService,
          feed: multisigFeed,
        );
    _contextResolver =
        widget.contextResolver ??
        ProposalContextResolver(
          wallet: wallet,
          institutionService: adminService,
        );
    _roleEvents = sdk.events.listen((event) {
      if (event is CitizenSdkFinalizedBlockChanged && mounted) {
        setState(() => _latestFinalized = event.finalized);
      }
    });
    _dependenciesReady = true;
    _load();
  }

  @override
  void dispose() {
    unawaited(_roleEvents?.cancel());
    super.dispose();
  }

  Future<String?> _resolveSubscriberCidNumber() async {
    final provider = widget.subscriberCidNumberProvider;
    if (provider != null) return provider();
    return context.read<GovernanceNavigation?>()?.subscriberCidNumber(context);
  }

  Future<void> _load() async {
    final inst = await widget.repository.getByCid(widget.cidNumber);
    final cidNumber = await _resolveSubscriberCidNumber();
    if (!mounted) return;
    if (inst == null) {
      setState(() => _loading = false);
      return;
    }
    // 全机构统一开提案入口:固定治理档使用静态档(含安全基金等专户),其余机构 / The whole institution opens a unified proposal entrance: fixed governance files use static files (including safety fund and other special accounts), and the rest of the institutions
    // 由目录 CID 派生主体。是否能发起某类提案交给 ProposalCapabilityRegistry。 / The main body is derived from the directory CID. Can you initiate a certain type of proposal and submit it to ProposalCapabilityRegistry?
    final govInfo =
        widget.repository.governanceInfo(inst.cidNumber) ??
        _infoFromInstitution(inst);
    final subscribed = cidNumber == null
        ? false
        : await widget.repository.isSubscribed(cidNumber, inst.cidNumber);
    final areaPath = await widget.repository.institutionAreaPath(inst);
    if (!mounted) return;
    setState(() {
      _inst = inst;
      _govInfo = govInfo;
      _subscriberCidNumber = cidNumber;
      _subscribed = subscribed;
      _accounts = institutionAccountIdRows(inst);
      _areaPath = areaPath;
      _loading = false;
    });
    await _readSnapshots(inst);
  }

  /// 为非治理注册机构从 Institution 派生 InstitutionInfo。 / InstitutionInfo is derived from Institution for non-governance registration institutions.
  /// CID 始终是机构主键，主/费账户只进入具体账户操作。 / CID is always the primary key of the institution, and the main/paid account can only enter the specific account operation.
  InstitutionInfo _infoFromInstitution(Institution inst) {
    final rows = institutionAccountIdRows(inst);
    if (rows.length < 2) {
      throw StateError('机构账户集合缺少主账户或费用账户: ${inst.cidNumber}');
    }
    final main = rows.first.accountId;
    final fee = rows[1].accountId;
    return InstitutionInfo(
      fullName: inst.fullName,
      shortName: inst.shortName,
      fullNameZh: inst.fullNameZh,
      shortNameZh: inst.shortNameZh,
      fullNameEn: inst.fullNameEn,
      shortNameEn: inst.shortNameEn,
      cidNumber: inst.cidNumber,
      orgType: inst.orgType,
      accounts: InstitutionAccounts(mainAccountId: main, feeAccountId: fee),
      adminCode: inst.orgCode,
    );
  }

  Future<void> _readSnapshots(Institution inst) async {
    final cid = inst.cidNumber;
    final genesis = widget.repository.network.genesisHash;
    final raw = await app_store.UserIsar.instance.readInstitutionRoster(
      genesis,
      cid,
    );
    final roster = InstitutionRoster.decode(raw, cid);
    final proposals = _isGovernance
        ? await ProposalLocalStore.instance.readInstitutionSummaries(cid)
        : const <LocalProposalSummary>[];
    final publicProposals = _isGovernance
        ? const <InstitutionProposalSummary>[]
        : _decodePublicProposals(
            await app_store.UserIsar.instance.readInstitutionProposalList(
              genesis,
              cid,
            ),
          );
    if (!mounted || _inst?.cidNumber != cid) return;
    setState(() {
      if (roster != null &&
          (_rosterBlock == null ||
              roster.block!.number >= _rosterBlock!.number)) {
        _setRoster(roster);
      }
      _govProposals = proposals;
      _publicProposals = publicProposals;
    });
  }

  void _setRoster(InstitutionRoster roster) {
    _adminViews = roster.persons;
    _rosterRoles = roster.roles;
    _rosterBlock = roster.block;
    _assignmentsLoaded = true;
  }

  Future<void> _refreshInstitution() async {
    final inst = _inst;
    if (inst == null || _refreshingInstitution) return;
    setState(() => _refreshingInstitution = true);
    try {
      await Future.wait<void>([
        _loadAssignments().then<void>((_) {}),
        _refreshAccounts(),
        if (_isGovernance)
          _loadGovernanceProposals(force: true)
        else
          _loadPublicProposals(inst),
      ]);
    } on Object {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('部分机构数据暂未更新')));
    } finally {
      if (mounted) setState(() => _refreshingInstitution = false);
    }
  }

  Future<void> _refreshAccounts() async {
    final sdk = _sdk;
    if (sdk == null || _accounts.isEmpty) return;
    await sdk.balances.getAccountBalances(
      _accounts.map((row) => row.accountId).toList(),
      forceRefresh: true,
    );
  }

  /// 所有机构名册只由这一条路径写入；失败保留旧名单，未核实不显示0人。 / The roster of all institutions is only written by this path; if it fails, the old list will be kept, and 0 people will not be displayed without verification.
  Future<InstitutionRoster?> _loadAssignments() async {
    final inst = _inst;
    if (inst == null || _assignmentsLoading) return null;
    final generation = ++_adminGeneration;
    setState(() {
      _assignmentsLoading = true;
      _assignmentsFailed = false;
    });
    try {
      var roster = await _chainState.roster(inst);
      if (!mounted || generation != _adminGeneration) return null;
      final block = roster.block;
      if (block != null) {
        final genesis = widget.repository.network.genesisHash;
        final cid = inst.cidNumber;
        await app_store.UserIsar.instance.writeInstitutionRoster(genesis, cid, (
          raw,
        ) {
          if (!mounted || generation != _adminGeneration) return null;
          final cached = InstitutionRoster.decode(raw, cid);
          if (cached != null && cached.block!.number >= block.number) {
            if (cached.block!.number == block.number &&
                cached.block!.hash != block.hash) {
              throw StateError('机构快照最终块冲突');
            }
            roster = cached;
            return null;
          }
          return roster.encode();
        });
      }
      if (!mounted || generation != _adminGeneration) return null;
      setState(() {
        _setRoster(roster);
        _assignmentsLoading = false;
      });
      return roster;
    } on Object {
      if (!mounted || generation != _adminGeneration) return null;
      setState(() {
        _assignmentsLoading = false;
        _assignmentsFailed = true;
      });
      return null;
    }
  }

  /// 从本机激活记录恢复入口；刷新过程中保留已读状态，钱包删除事件会重新读取。
  Future<void> _loadRole({bool force = false}) async {
    final identity = _accountIdentity;
    final govInfo = _govInfo;
    final resolver = _contextResolver;
    if (identity == null || govInfo == null || resolver == null) {
      return;
    }
    final generation = ++_roleGeneration;
    setState(() {
      _roleLoading = true;
      _roleFailed = false;
    });
    try {
      final ctx = await resolver.resolve(
        actorCidNumber: govInfo.cidNumber,
        knownInstitution: govInfo,
      );
      if (!mounted || generation != _roleGeneration) return;
      setState(() {
        _govInfo = ctx.institution ?? govInfo;
        _adminWallets = ctx.adminWallets;
        _isCurrentUserAdmin = ctx.isAdmin;
        _roleLoading = false;
      });
    } on Object {
      if (!mounted || generation != _roleGeneration) return;
      setState(() {
        _roleLoading = false;
        _roleFailed = true;
      });
    }
  }

  Future<void> _loadGovernanceProposals({bool force = false}) async {
    final govInfo = _govInfo;
    final feed = _multisigTransferFeed;
    if (govInfo == null || feed == null) return;
    try {
      final proposals = await feed.fetchInstitutionVisibleProposals(
        govInfo,
        forceRefresh: force,
      );
      final summaries = proposals
          .map(
            (p) => LocalProposalSummary.fromProposal(p, institution: govInfo),
          )
          .toList(growable: false);
      await ProposalLocalStore.instance.upsertSummaries(summaries);
      await ProposalLocalStore.instance.putInstitutionIndex(
        govInfo.cidNumber,
        summaries.map((s) => s.proposalId).toList(growable: false),
      );
      if (!mounted) return;
      setState(() {
        _govProposals = summaries;
        _govProposalDetailsById = {
          for (final p in proposals) p.meta.proposalId: p,
        };
      });
    } catch (_) {
      // 同上,保持空。 / Same as above, keep it empty.
    }
  }

  // ──── 注册机构路径加载 ──── / ──── Registration agency path loading ────

  Future<void> _loadPublicProposals(Institution inst) async {
    try {
      final proposals = await _chainState.proposals(inst);
      if (!mounted) return;
      await app_store.UserIsar.instance.writeInstitutionProposalList(
        widget.repository.network.genesisHash,
        inst.cidNumber,
        jsonEncode([
          for (final p in proposals)
            [p.proposalId.toString(), p.idLabel, p.status],
        ]),
      );
      if (mounted) setState(() => _publicProposals = proposals);
    } on Object {
      // 保持空。 / Keep it empty.
    }
  }

  List<InstitutionProposalSummary> _decodePublicProposals(String? raw) {
    if (raw == null) return const [];
    try {
      return [
        for (final List<dynamic> row in jsonDecode(raw) as List)
          InstitutionProposalSummary(
            proposalId: BigInt.parse(row[0] as String),
            idLabel: row[1] as String,
            status: row[2] as int,
          ),
      ];
    } on Object {
      return const [];
    }
  }

  Future<void> _toggleSubscribe() async {
    final inst = _inst;
    final cidNumber = _subscriberCidNumber;
    if (inst == null || cidNumber == null) return;
    if (_subscribed) {
      await widget.repository.unsubscribe(cidNumber, inst.cidNumber);
    } else {
      await widget.repository.subscribe(cidNumber, inst.cidNumber);
    }
    if (!mounted) return;
    setState(() => _subscribed = !_subscribed);
  }

  @override
  Widget build(BuildContext context) {
    final inst = _inst;
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(inst?.shortName ?? Language.of(context).institution),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
        actions: [
          if (inst != null && _subscriberCidNumber != null)
            IconButton(
              tooltip: _subscribed ? '取消关注' : '订阅关注',
              icon: Icon(
                _subscribed ? Icons.bookmark : Icons.bookmark_border,
                color: _subscribed ? AppTheme.primary : AppTheme.textSecondary,
              ),
              onPressed: _toggleSubscribe,
            ),
        ],
      ),
      body: _buildBody(inst),
    );
  }

  Widget _buildBody(Institution? inst) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (inst == null) {
      return Center(
        child: Text(
          Language.of(context).uiTheOrganizationWasNot,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refreshInstitution,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(AppLayout.scaledValue(16)),
        children: [
          if (_rosterBlock case final block?)
            Text(
              '任职快照 #${block.number}${_latestFinalized != null && _latestFinalized!.hash != block.hash ? ' · 有更新' : ''}',
            ),
          _infoCard(inst),
          SizedBox(height: AppLayout.scaledValue(12)),
          _accountsEntry(inst),
          SizedBox(height: AppLayout.scaledValue(12)),
          _proposalEntry(),
          // 法律原文(仅立法机构):查看该机构全部法律。发起立法=类B,归口提案入口 / Original text of the law (Legislative body only): View all the laws of the institution. Initiate legislation = Class B, return to the entrance of the proposal
          // (proposal_entry_page,按 registry 立法机构→发起立法),不在详情页另设入口。 / (proposal_entry_page, according to the registry legislature → initiate legislation), there is no separate entrance on the details page.
          if (_lawTarget(inst) != null) ...[
            SizedBox(height: AppLayout.scaledValue(12)),
            _lawOriginalEntry(inst),
          ],
          SizedBox(height: AppLayout.scaledValue(12)),
          _assignmentsEntry(),
          SizedBox(height: AppLayout.scaledValue(12)),
          _proposalList(),
        ],
      ),
    );
  }

  // ── ① 机构信息卡(全称/身份CID号/主账户/余额/法代/所属地;非法人 +所属上级法人) ── / ── 1 Institutional information card (full name/identity CID number/main account/balance/legal representative/place of affiliation; illegal person + affiliated superior legal person) ──

  Widget _infoCard(Institution inst) {
    final mainCc58 = _accounts.isNotEmpty
        ? _accounts.first.accountAddress
        : '—';
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.18)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(14),
          vertical: AppLayout.scaledValue(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoTile(
              icon: Icons.account_balance_outlined,
              label: '全称',
              value: inst.fullName,
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.badge_outlined,
              label: '身份CID号',
              value: formatIdentityCidText(inst.cidNumber),
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.account_balance_wallet_outlined,
              label: '主账户',
              value: mainCc58,
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.payments_outlined,
              label: '主账户余额',
              value: '',
              valueWidget: ChainBalanceText(
                accountId: _accounts.first.accountId,
                snapshotOnly: true,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(13),
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.person_outline,
              label: '法定代表人',
              value: '${inst.familyName ?? ''}${inst.givenName ?? ''}',
            ),
            Divider(height: AppLayout.scaledValue(18)),
            _infoTile(
              icon: Icons.place_outlined,
              label: '所属地',
              value: _areaPath,
            ),
            // 非法人加显「所属上级法人全称」(机构界面整合)。 / Incorporated persons add the "full name of the superior legal person" (institutional interface integration).
            if (inst.isUnincorporated) ...[
              Divider(height: AppLayout.scaledValue(18)),
              _infoTile(
                icon: Icons.account_tree_outlined,
                label: '所属上级法人',
                value: inst.parentCid ?? '',
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ──── ② 机构账户入口 ──── / ──── 2 Institutional account entrance ────

  Widget _accountsEntry(Institution inst) {
    return _entryCard(
      icon: Icons.account_balance_wallet_outlined,
      title: '机构账户',
      subtitle: '共 ${_accounts.length} 个账户',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => InstitutionAccountsPage(institution: inst),
        ),
      ),
    );
  }

  // ──── ③ 提案入口(按主体能力统一展示)──── / ──── 3 Proposal entrance (unified display according to the main body's ability) ────

  Widget _proposalEntry() {
    return _entryCard(
      icon: Icons.how_to_vote_outlined,
      title: '发起提案',
      subtitle: _isCurrentUserAdmin
          ? '转账 / 管理员更换 / …（链上按岗位授权）'
          : _roleFailed
          ? '当前钱包权限暂不可用，请重试'
          : _roleLoading
          ? '正在读取本机激活状态'
          : '选择提案类型并核验权限',
      onTap: _openingProposal ? null : _openProposalTypes,
    );
  }

  // ──── 法律原文入口(仅立法机构,机构界面整合)──── / ──—— Entrance to the original text of the law (legislative body only, institutional interface integration) ────

  /// 法律列表范围使用原省码和省内市号；非立法机构不提供入口。 / The scope of the legal list uses the original provincial code and the provincial city code; non-legislative institutions do not provide access.
  ({LawTier tier, LawRegion region})? _lawTarget(Institution inst) {
    const national = {'NLG', 'NRP', 'NSN', 'NED'};
    const provincial = {'PLG', 'PRP', 'PSN'};
    const municipal = {'CLEG'};
    final code = inst.orgCode;
    final tier = national.contains(code)
        ? LawTier.national
        : provincial.contains(code)
        ? LawTier.provincial
        : municipal.contains(code)
        ? LawTier.municipal
        : null;
    if (tier == null) return null;
    return (
      tier: tier,
      region: LawRegion.fromCodes(tier, inst.provinceCode, inst.cityCode),
    );
  }

  Widget _lawOriginalEntry(Institution inst) {
    final target = _lawTarget(inst)!;
    return _entryCard(
      icon: Icons.menu_book_outlined,
      title: '法律原文',
      subtitle: '该机构制定的全部法律',
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LawListPage(
            tier: target.tier,
            region: target.region,
            title: '${inst.shortName} · 法律原文',
          ),
        ),
      ),
    );
  }

  Future<void> _openProposalTypes() async {
    if (_openingProposal) return;
    final govInfo = _govInfo;
    if (govInfo == null) return;
    setState(() => _openingProposal = true);
    try {
      await _loadRole(force: true);
      if (!mounted) return;
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => ProposalEntryPage(
            institution: govInfo,
            orgCode: _inst?.orgCode ?? '',
            icon: Icons.account_balance,
            badgeColor: AppTheme.primary,
            adminWallets: _adminWallets,
            isActivated: _isCurrentUserAdmin,
          ),
        ),
      );
      final inst = _inst;
      if (mounted && inst != null) await _readSnapshots(inst);
    } finally {
      if (mounted) setState(() => _openingProposal = false);
    }
  }

  // ──── ④ 管理员入口(治理→AdminListPage 含激活;公权→只读列表)──── / ──── 4 Administrator entrance (governance → AdminListPage with activation; public power → read-only list) ────

  /// 管理员入口保持单一卡片；岗位/权限故障不增加外部按钮，也不能伪造零人。 / The administrator's entrance maintains a single card; the position/permission failure does not add external buttons, and does not forge zero people.
  Widget _assignmentsEntry() => _entryCard(
    icon: Icons.people_outline,
    title: '人员任职',
    subtitle: _assignmentsLoaded
        ? '共 ${_adminViews.length} 位人员'
        : _assignmentsLoading
        ? '正在读取任职'
        : _assignmentsFailed
        ? '人员任职暂不可用'
        : '尚无已核验数据',
    onTap: _accountIdentity != null
        ? _openGovernanceAdminList
        : _openPublicAdminList,
  );

  Future<void> _openGovernanceAdminList() async {
    final govInfo = _govInfo;
    final identity = _accountIdentity;
    if (govInfo == null || identity == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InstitutionAssignmentsPage(
          institution: govInfo,
          identity: identity,
          persons: _adminViews,
          roles: _rosterRoles,
          snapshotBlock: _rosterBlock,
          refreshRoster: _loadAssignments,
        ),
      ),
    );
  }

  Future<void> _openPublicAdminList() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicInstitutionAssignmentsPage(
          persons: _adminViews,
          roles: _rosterRoles,
          identity: _accountIdentity,
          snapshotBlock: _rosterBlock,
          refreshRoster: _loadAssignments,
        ),
      ),
    );
  }

  // ──── ⑤ 提案列表 ──── / ──── 5 List of proposals ────

  Widget _proposalList() {
    final hasGov = _isGovernance && _govProposals.isNotEmpty;
    final hasPublic = !_isGovernance && _publicProposals.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: AppLayout.scaledValue(2),
            bottom: AppLayout.scaledValue(12),
          ),
          child: Text(
            Language.of(context).uiProposalList,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(16),
              fontWeight: FontWeight.w700,
              color: AppTheme.primary,
            ),
          ),
        ),
        if (!hasGov && !hasPublic)
          _emptyProposalState()
        else if (_isGovernance)
          ...List.generate(_govProposals.length, (i) {
            final s = _govProposals[i];
            return Padding(
              padding: EdgeInsets.only(
                bottom: AppLayout.scaledValue(
                  i < _govProposals.length - 1 ? 10 : 0,
                ),
              ),
              child: _govProposalCard(s),
            );
          })
        else
          ...List.generate(_publicProposals.length, (i) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: AppLayout.scaledValue(
                  i < _publicProposals.length - 1 ? 10 : 0,
                ),
              ),
              child: _publicProposalCard(_publicProposals[i]),
            );
          }),
      ],
    );
  }

  Widget _emptyProposalState() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(AppLayout.scaledValue(24)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceMuted,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        children: [
          Icon(
            Icons.ballot_outlined,
            size: AppLayout.scaledValue(40),
            color: AppTheme.textTertiary,
          ),
          SizedBox(height: AppLayout.scaledValue(8)),
          Text(
            Language.of(context).uiNoProposalsYet,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(14),
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  // 治理:可点卡片 → _openProposalDetail。 / Governance: Click the card → _openProposalDetail.
  Widget _govProposalCard(LocalProposalSummary s) {
    final statusColor = AppTheme.proposalStatusColor(s.status);
    return InkWell(
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      onTap: () => _openProposalDetail(s),
      child: _proposalCardBody(
        title: s.displayId,
        subtitle: s.listSubtitle,
        statusColor: statusColor,
        statusLabel: _statusLabel(s.status),
        trailingChevron: true,
      ),
    );
  }

  // 公权:只读卡片。 / Public institutions: read-only cards.
  Widget _publicProposalCard(InstitutionProposalSummary p) {
    final statusColor = AppTheme.proposalStatusColor(p.status);
    return _proposalCardBody(
      title: p.idLabel,
      subtitle: null,
      statusColor: statusColor,
      statusLabel: p.statusLabel,
      trailingChevron: false,
    );
  }

  Widget _proposalCardBody({
    required String title,
    required String? subtitle,
    required Color statusColor,
    required String statusLabel,
    required bool trailingChevron,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(14),
        vertical: AppLayout.scaledValue(12),
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: statusColor.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Container(
            width: AppLayout.scaledValue(36),
            height: AppLayout.scaledValue(36),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
            ),
            child: Icon(
              Icons.how_to_vote_outlined,
              size: AppLayout.scaledValue(18),
              color: statusColor,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ProposalCardHeader(
                  subjectName: _inst?.shortName,
                  proposalNumber: title,
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  SizedBox(height: AppLayout.scaledValue(2)),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(8)),
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(8),
              vertical: AppLayout.scaledValue(2),
            ),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
            ),
            child: Text(
              statusLabel,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(11),
                fontWeight: FontWeight.w600,
                color: statusColor,
              ),
            ),
          ),
          if (trailingChevron) ...[
            SizedBox(width: AppLayout.scaledValue(4)),
            Icon(
              Icons.chevron_right,
              size: AppLayout.scaledValue(20),
              color: AppTheme.textTertiary,
            ),
          ],
        ],
      ),
    );
  }

  String _statusLabel(int status) => switch (status) {
    1 => '已通过',
    2 => '已拒绝',
    3 => '已执行',
    4 => '执行失败',
    _ => '投票中',
  };

  // ──── 治理提案详情路由(port 自治理详情页)──── / ──—— Governance Proposal Detail Routing (port Self-Governance Details Page)────

  Future<void> _openProposalDetail(LocalProposalSummary summary) async {
    final govInfo = _govInfo;
    if (govInfo == null) return;
    final proposal = await _resolveProposalDetail(summary);
    if (!mounted) return;
    if (proposal == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiFailedToReadProposal)),
      );
      return;
    }
    final proposalId = proposal.meta.proposalId;
    // 仅恢复本机激活钱包。实际投票仍由投票入口现场核验。
    await _loadRole();
    if (!mounted) return;
    final ctx = ProposalContext(
      institution: govInfo,
      adminWallets: _adminWallets,
      role: _isCurrentUserAdmin ? ProposalRole.admin : ProposalRole.viewer,
    );
    final navigation = context.read<GovernanceNavigation?>();
    if (proposal.runtimeUpgradeDetail != null) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RuntimeUpgradeDetailPage(
            proposalId: proposalId,
            proposalContext: ctx,
          ),
        ),
      );
    } else if (navigation != null &&
        navigation.matchesTransferProposal(proposal)) {
      await navigation.openTransferProposal(
        context,
        proposal: proposal,
        institution: govInfo,
        proposalContext: ctx,
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiTheJointProposalDetails)),
      );
      return;
    }
    if (!mounted) return;
    final inst = _inst;
    if (inst != null) await _readSnapshots(inst);
  }

  Future<ProposalWithDetail?> _resolveProposalDetail(
    LocalProposalSummary summary,
  ) async {
    final cached = _govProposalDetailsById[summary.proposalId];
    if (cached != null) return cached;
    final feed = _multisigTransferFeed;
    if (feed == null) return null;
    try {
      final fresh = await feed.fetchProposalsByIds([summary.proposalId]);
      if (fresh.isEmpty) return null;
      final proposal = fresh.first;
      if (mounted) {
        setState(() {
          _govProposalDetailsById = {
            ..._govProposalDetailsById,
            proposal.meta.proposalId: proposal,
          };
        });
      }
      return proposal;
    } catch (_) {
      return null;
    }
  }

  // ──── 公用零件 ──── / ──── Public parts ────

  Widget _infoTile({
    required IconData icon,
    required String label,
    required String value,
    Widget? valueWidget,
  }) {
    return Row(
      children: [
        Container(
          width: AppLayout.scaledValue(32),
          height: AppLayout.scaledValue(32),
          decoration: BoxDecoration(
            color: AppTheme.surfaceMuted,
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(9)),
          ),
          child: Icon(
            icon,
            size: AppLayout.scaledValue(16),
            color: AppTheme.primary,
          ),
        ),
        SizedBox(width: AppLayout.scaledValue(10)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(11),
                  color: AppTheme.textTertiary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: AppLayout.scaledValue(2)),
              valueWidget ??
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: AppLayout.scaledValue(13),
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _entryCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaledValue(14),
            vertical: AppLayout.scaledValue(12),
          ),
          child: Row(
            children: [
              Container(
                width: AppLayout.scaledValue(36),
                height: AppLayout.scaledValue(36),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: Icon(
                  icon,
                  size: AppLayout.scaledValue(18),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaledValue(12)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(15),
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primary,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaledValue(2)),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: AppLayout.scaledValue(12),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaledValue(20),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 展示机构全部账户并通过SDK可见性订阅读取余额。 / Display all accounts of the institution and read the balance through SDK visibility subscription.

/// 统一机构「全部账户」页(机构界面整合)——替代公权/治理两套账户页。 / Unified institutional "all accounts" page (institutional interface integration) - alternative public power/governance two sets of account pages.
///
/// 账户行由 [institutionAccountIdRows] 统一构造(固定治理档用 china 固定 / The account line is unified by [institutionAccountIdRows] (fixed governance file is fixed by china
/// 账户、普通机构本地派生);余额由 SDK 统一订阅服务批量读取(批量读取与快照 精确整键批量)。 / Local derivation of accounts and ordinary institutions); the balance is read in batches by the SDK unified subscription service (batch reading and snapshots, accurate whole key batch).
class InstitutionAccountsPage extends StatefulWidget {
  const InstitutionAccountsPage({super.key, required this.institution});

  final Institution institution;

  @override
  State<InstitutionAccountsPage> createState() =>
      _InstitutionAccountsPageState();
}

class _InstitutionAccountsPageState extends State<InstitutionAccountsPage> {
  late final List<InstitutionAccountRow> _rows = institutionAccountIdRows(
    widget.institution,
  );
  bool _refreshing = false;

  Future<void> _refresh() async {
    if (_refreshing) return;
    final sdk = context.read<CitizenSdk?>();
    if (sdk == null) return;
    setState(() => _refreshing = true);
    try {
      await sdk.balances.getAccountBalances(
        _rows.map((row) => row.accountId).toList(),
        forceRefresh: true,
      );
    } on Object {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('机构账户余额暂未更新')));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(Language.of(context).uiAllAccounts),
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          itemCount: _rows.length,
          separatorBuilder: (_, _) =>
              SizedBox(height: AppLayout.scaled(context, 10)),
          itemBuilder: (context, i) => _AccountCard(row: _rows[i]),
        ),
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.row});

  final InstitutionAccountRow row;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                row.label,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 14),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              ChainBalanceText(
                accountId: row.accountId,
                snapshotOnly: true,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 13.5),
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primary,
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaled(context, 6)),
          Text(
            row.accountAddress,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11.5),
              color: AppTheme.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

// 展示机构任职；本机管理员钱包签名后写入本地激活记录，提案入口消费同一记录。

class InstitutionAssignmentsPage extends StatefulWidget {
  const InstitutionAssignmentsPage({
    super.key,
    required this.persons,
    required this.roles,
    this.identity,
    this.institution,
    this.snapshotBlock,
    this.refreshRoster,
  });
  final List<InstitutionPersonView> persons;
  final List<InstitutionRole> roles;
  final InstitutionIdentity? identity;
  final InstitutionInfo? institution;
  final CitizenBlockRef? snapshotBlock;
  final Future<InstitutionRoster?> Function()? refreshRoster;

  @override
  State<InstitutionAssignmentsPage> createState() =>
      _InstitutionAssignmentsPageState();
}

class _InstitutionAssignmentsPageState
    extends State<InstitutionAssignmentsPage> {
  Set<String> _walletAccounts = {};
  Set<String> _activatedAccounts = {};
  String? _activating;
  int _activationGeneration = 0;
  StreamSubscription<CitizenSdkEvent>? _walletEvents;
  InstitutionRoster? _updatedRoster;
  bool _refreshing = false;
  List<InstitutionPersonView> get _persons =>
      _updatedRoster?.persons ?? widget.persons;
  List<InstitutionRole> get _roles => _updatedRoster?.roles ?? widget.roles;

  Future<void> _refresh() async {
    final load = widget.refreshRoster;
    if (load == null || _refreshing) return;
    final sdk = context.read<CitizenSdk?>();
    setState(() => _refreshing = true);
    try {
      final roster = await load();
      if (!mounted) return;
      if (roster == null) throw StateError('人员任职暂未更新');
      setState(() => _updatedRoster = roster);
      if (sdk != null)
        await sdk.balances.getAccountBalances(
          _persons.map((p) => p.accountId).whereType<String>().toList(),
          forceRefresh: true,
        );
    } on Object {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('部分任职资料暂未更新')));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  InstitutionChainService get _service =>
      InstitutionChainService(chain: context.read<CitizenSdk>());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sdk = context.read<CitizenSdk?>();
    if (sdk != null && _walletEvents == null) {
      unawaited(_loadActivation());
      _walletEvents = sdk.events.listen((event) {
        if (event is CitizenSdkWalletChanged) unawaited(_loadActivation());
      });
    }
  }

  @override
  void dispose() {
    unawaited(_walletEvents?.cancel());
    super.dispose();
  }

  Future<void> _loadActivation() async {
    if (!mounted) return;
    final identity = widget.identity;
    final sdk = context.read<CitizenSdk?>();
    if (identity == null || sdk == null) return;
    final generation = ++_activationGeneration;
    try {
      final state = await sdk.getWalletState().result;
      final accounts = state.accounts.map((wallet) => wallet.accountId).toSet();
      if (!mounted || generation != _activationGeneration) return;
      setState(() => _walletAccounts = accounts);
      final activated = await _service.activatedAccounts(identity, accounts);
      if (!mounted || generation != _activationGeneration) return;
      setState(() {
        _walletAccounts = accounts;
        _activatedAccounts = activated;
      });
    } on Object {
      if (!mounted || generation != _activationGeneration) return;
    }
  }

  Future<void> _activate(InstitutionPersonView person) async {
    final subject = widget.identity, account = person.accountId;
    if (subject == null ||
        account == null ||
        _activating != null ||
        !_walletAccounts.contains(account)) {
      return;
    }
    setState(() => _activating = account);
    try {
      final sdk = context.read<CitizenSdk>();
      final service = InstitutionChainService(chain: sdk);
      final wallets = (await sdk.getWalletState().result).accounts;
      if (!wallets.any((wallet) => wallet.accountId == account)) return;
      final payload = await service.buildRoleAccessPayload(
        identity: subject,
        accountId: account,
      );
      if (!mounted) return;
      final signature = await signCitizenPayload(
        signing: sdk,
        context: context,
        accountId: account,
        payload: payload,
        action: CitizenQrActions.roleAccess,
      );
      if (!mounted) return;
      if (signature.isEmpty) throw StateError('管理员激活签名为空');
      final current = await sdk.getWalletState().result;
      if (!current.accounts.any((wallet) => wallet.accountId == account)) {
        throw StateError('签名期间本机钱包已变化');
      }
      if (!mounted) return;
      if (!identical(context.read<CitizenSdk>(), sdk)) {
        throw StateError('签名期间所属网络已变化');
      }
      await service.activate(subject, account);
      if (!mounted) return;
      await _loadActivation();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).uiActivationFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _activating = null);
    }
  }

  List<Widget> _cards(
    BuildContext context,
    InstitutionRole role,
    CitizenBalances balances,
  ) {
    final assigned = _persons
        .where((p) => p.assignments.any((a) => a.roleCode == role.roleCode))
        .toList();
    return List.generate(role.seats, (index) {
      final person = index < assigned.length ? assigned[index] : null;
      final account = person?.accountId;
      final balance = account == null ? null : balances.accountState(account);
      return InstitutionAssignmentCard(
        person: person,
        role: role,
        index: index + 1,
        balanceFen: balance?.value?.freeFen,
        balanceError: balance?.hasError ?? false,
        trailing:
            widget.identity == null ||
                account == null ||
                person == null ||
                !_walletAccounts.contains(account)
            ? null
            : _activatedAccounts.contains(account)
            ? Text(
                Language.of(context).uiActivated,
                style: const TextStyle(color: AppTheme.primary),
              )
            : TextButton(
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _activating == null
                    ? () => unawaited(_activate(person))
                    : null,
                child: Text(Language.of(context).uiActivate),
              ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    snapshotOnly: true,
    accountIds: _persons.map((p) => p.accountId).whereType<String>(),
    builder: (context, balances) => Scaffold(
      appBar: AppBar(title: Text(Language.of(context).uiPersonnelAppointment)),
      body: _buildRoster(context, balances),
    ),
  );

  Widget _buildRoster(BuildContext context, CitizenBalances balances) {
    final list = ListView(
      physics: widget.refreshRoster != null
          ? const AlwaysScrollableScrollPhysics()
          : null,
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.institution != null) Text(widget.institution!.fullName),
        if ((_updatedRoster?.block ?? widget.snapshotBlock) case final block?)
          Text('任职快照 #${block.number}'),
        if (_roles.isEmpty)
          Text(
            _updatedRoster != null || widget.snapshotBlock != null
                ? '暂无任职'
                : '尚无已核验数据',
          ),
        for (final role in _roles) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  Language.of(context).uiList((role.roleName).toString()),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(width: 12),
                Text(
                  Language.of(context).uiTotalSeats((role.seats).toString()),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          ..._cards(context, role, balances),
        ],
      ],
    );
    return widget.refreshRoster == null
        ? list
        : RefreshIndicator(onRefresh: _refresh, child: list);
  }
}

// 同一岗位按链上席位展示任职卡；空席保留字段，人员CID不以钱包替代。 / The same position displays the service card according to the seat on the chain; the empty seat reserves the field, and the personnel CID is not replaced by the wallet.

class InstitutionAssignmentCard extends StatelessWidget {
  const InstitutionAssignmentCard({
    super.key,
    this.person,
    required this.role,
    required this.index,
    this.balanceFen,
    this.balanceError = false,
    this.trailing,
  });
  final InstitutionPersonView? person;
  final InstitutionRole role;
  final int index;
  final BigInt? balanceFen;
  final bool balanceError;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final current = person;
    final assignments = current?.assignments.where(
      (a) => a.roleCode == role.roleCode,
    );
    final assignment = assignments == null || assignments.isEmpty
        ? null
        : assignments.first;
    final name = current == null
        ? '暂无任职'
        : '${current.familyName}${current.givenName}'.trim();
    const labelStyle = TextStyle(color: AppTheme.textSecondary);
    final language = Language.of(context);
    Widget inlineField(String label, String value) => Text.rich(
      TextSpan(
        children: [
          TextSpan(text: label, style: labelStyle),
          TextSpan(text: value),
        ],
      ),
    );
    Widget field(String label, String value) {
      final title = Text(label, style: labelStyle);
      if (MediaQuery.textScalerOf(context).scale(14) > 18) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, Text(value)],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          Expanded(child: Text(value)),
        ],
      );
    }

    return Card(
      margin: EdgeInsets.only(bottom: AppLayout.scaled(context, 16)),
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircleAvatar(
                    child: Text('$index', style: const TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${role.roleName} · ${name.isEmpty ? '未填写' : name}',
                  ),
                ),
                if (current != null && trailing != null) trailing!,
              ],
            ),
            SizedBox(height: AppLayout.scaled(context, 8)),
            const Divider(height: 1, thickness: 1),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: inlineField(
                    language.uiSource(''),
                    assignment?.source.label ?? '暂无',
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: inlineField(
                    language.uiTerm(''),
                    assignment?.termLabel ?? '暂无',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            field(
              '账户余额：',
              current == null || current.accountId == null
                  ? '暂无'
                  : balanceError
                  ? '读取失败'
                  : balanceFen == null
                  ? '—'
                  : '${formatFen(balanceFen!)} 元',
            ),
            const SizedBox(height: 10),
            field('身份CID号：', formatIdentityCidText(current?.personCid ?? '暂无')),
            const SizedBox(height: 10),
            field(
              '绑定账户：',
              current?.accountId == null
                  ? '暂无'
                  : citizenCc58FromAccountId(
                      context.read<CitizenNetwork>(),
                      current!.accountId!,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// 按最终块读取机构人员任职及当前身份绑定，解码机构管理提案。 / Read the position of the institutional personnel and the current identity binding according to the final block, and decode the institutional management proposal.

/// 机构管理提案解码服务（公权/私权共用）。 / Institutional management proposal decoding service (public rights/private rights sharing).
///
/// 机构身份只能由 `cid_number` 表示；具体命名账户只是提案的 / The identity of the institution can only be represented by `cid_number`; the specific named account is only for the proposal.
/// `institution_account_id` 参数，不反向作为机构主键。 / The `institution_account_id` parameter is not reversed as the main key of the institution.
///
/// 任职人员投票一律走 `InternalVote::cast`（经 InternalVoteService），不在本服务。 / All employees vote through `InternalVote::cast` (via InternalVoteService), not in this service.
class InstitutionChainService {
  final CitizenNetwork? _network;

  /// 现行关闭账户动作，仍供机构管理调用方使用。 / The current account closure action is still available for the institutional management caller.
  static const actionClose = 2;

  InstitutionChainService({
    CitizenSdk? chain,
    CitizenNetwork? network,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef, Uint8List)? getStorage,
    Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>)?
    getStorageBatch,
    Future<List<Uint8List>> Function(
      CitizenBlockRef,
      Uint8List, {
      Uint8List? startKey,
      int limit,
    })?
    getStorageKeysPaged,
    Future<List<String>> Function(String)? getNameInstitutions,
  }) : _network = network ?? chain?.network,
       _head =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置最终块读取')),
       _runtime =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置metadata读取')),
       _storage =
           getStorage ??
           chain?.getStorage ??
           ((_, _) => throw StateError('未配置链存储读取')),
       _batch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((_, _) => throw StateError('未配置链批读')),
       _nameInstitutions = getNameInstitutions ?? app_store.Entity.nameSources,
       _keys =
           getStorageKeysPaged ??
           chain?.getStorageKeysPaged ??
           ((_, _, {Uint8List? startKey, int limit = 256}) =>
               throw StateError('未配置链键分页'));
  final Future<CitizenBlockRef> Function() _head;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef) _runtime;
  final Future<Uint8List?> Function(CitizenBlockRef, Uint8List) _storage;
  final Future<List<String>> Function(String) _nameInstitutions;
  final Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>)
  _batch;
  final Future<List<Uint8List>> Function(
    CitizenBlockRef,
    Uint8List, {
    Uint8List? startKey,
    int limit,
  })
  _keys;

  Future<CitizenRuntimeContext> finalizedRuntime() async {
    final block = await _head();
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('机构资格必须读取最终块');
    }
    return _runtime(block);
  }

  Future<InstitutionIdentity> _resolveIdentity(
    InstitutionIdentity identity,
    CitizenRuntimeContext runtime,
  ) async {
    if (identity.kind != null) return identity;
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    final rows = await _batch(runtime.block, [
      runtime.storageKey('PublicEntity', 'Institutions', [cid]),
      runtime.storageKey('PrivateEntity', 'Institutions', [cid]),
    ]);
    if (rows.length != 2 || (rows[0] == null) == (rows[1] == null)) {
      throw const FormatException('非法人机构所属公私权模块缺失或重复');
    }
    return InstitutionIdentity(
      cidNumber: identity.cidNumber,
      orgCode: identity.orgCode,
      kind: rows[0] != null ? 0 : 1,
      accountLabel: identity.accountLabel,
    );
  }

  /// 当前有效双向绑定与登记状态全部来自同一最终块；不消费本机激活记录。 / The current valid two-way binding and registration status are all from the same final block; do not consume the activation record of this machine.
  Future<String?> personCid(
    String accountId,
    CitizenRuntimeContext runtime,
  ) async {
    final raw = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'CidByAccountId', [
        citizenAccountIdBytes(accountId),
      ]),
    );
    if (raw == null) return null;
    final (length, offset) = CitizenScale.readCompact(raw, 0);
    if (offset + length != raw.length || length > 32) {
      throw const FormatException('人员反向绑定编码无效');
    }
    final cid = utf8.decode(raw.sublist(offset));
    if (!InstitutionRoleStorageCodec.isPersonCid(cid)) return null;
    final main = await personAccount(cid, runtime);
    if (main == null) return null;
    if (main == accountId) return cid;
    final backups = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'BackupAccountsByCid', [
        Uint8List.fromList(utf8.encode(cid)),
      ]),
    );
    if (backups == null) return null;
    if (backups.length != 64) throw const FormatException('人员副账户编码无效');
    final first = citizenAccountIdFromBytes(
      Uint8List.sublistView(backups, 0, 32),
    );
    final second = citizenAccountIdFromBytes(
      Uint8List.sublistView(backups, 32),
    );
    if ({main, first, second}.length != 3) {
      throw const FormatException('人员绑定账户重复');
    }
    return accountId == first || accountId == second ? cid : null;
  }

  /// 正向绑定、登记状态及钱包反向绑定必须同时有效。 / Forward binding, registration status and wallet reverse binding must be valid at the same time.
  Future<String?> personAccount(
    String personCid,
    CitizenRuntimeContext runtime,
  ) async {
    if (!InstitutionRoleStorageCodec.isPersonCid(personCid)) return null;
    final cid = Uint8List.fromList(utf8.encode(personCid));
    final entries = ['AccountIdByCid', 'BindingRevisionByCid', 'CidRegistry'];
    final rows = await _batch(runtime.block, [
      for (final entry in entries) runtime.storageKey('Identity', entry, [cid]),
    ]);
    final account = _personBinding(runtime, rows);
    if (account == null) return null;
    final reverse = await _storage(
      runtime.block,
      runtime.storageKey('Identity', 'CidByAccountId', [account]),
    );
    return _matchesPerson(personCid, reverse)
        ? citizenAccountIdFromBytes(account)
        : null;
  }

  Uint8List? _personBinding(
    CitizenRuntimeContext runtime,
    List<Uint8List?> rows,
  ) {
    if (rows.length != 3) throw const FormatException('人员绑定批读不完整');
    final account = rows[0], revision = rows[1], record = rows[2];
    if (account == null || revision == null || record == null) return null;
    if (account.length != 32 ||
        revision.length != 8 ||
        CitizenScale.readUnsigned(revision, 0, 8) == BigInt.zero) {
      throw const FormatException('人员绑定记录无效');
    }
    final decoded = runtime.decodeStorage('Identity', 'CidRegistry', record);
    if (decoded is! Map<String, dynamic> ||
        decoded['status'] is! Map ||
        (decoded['status'] as Map)['variant'] != 'Active') {
      return null;
    }
    return account;
  }

  bool _matchesPerson(String personCid, Uint8List? reverse) {
    if (reverse == null) return false;
    final (count, prefix) = CitizenScale.readCompact(reverse, 0);
    return prefix + count == reverse.length &&
        utf8.decode(reverse.sublist(prefix)) == personCid;
  }

  Future<List<Uint8List?>> _readBatches(
    CitizenRuntimeContext runtime,
    List<Uint8List> keys,
  ) async {
    final result = <Uint8List?>[];
    for (var offset = 0; offset < keys.length; offset += 100) {
      final part = keys.sublist(offset, min(offset + 100, keys.length));
      final rows = await _batch(runtime.block, part);
      if (rows.length != part.length) throw const FormatException('机构批读不完整');
      result.addAll(rows);
    }
    return result;
  }

  /// 从机构岗位直接读取任职，不读取已删除的独立管理员名册。 / Read the position directly from the institutional position, and do not read the deleted independent administrator list.
  Future<List<InstitutionAssignment>> fetchAssignments(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async => (await _readAssignments(identity, at: at)).assignments;

  Future<
    ({List<InstitutionRole> roles, List<InstitutionAssignment> assignments})
  >
  _readAssignments(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async {
    final runtime = at ?? await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    final prefix = runtime.storageKey(identity.pallet, 'InstitutionRoles', [
      cid,
    ]);
    final keys = <Uint8List>[];
    Uint8List? start;
    while (true) {
      final page = await _keys(
        runtime.block,
        prefix,
        startKey: start,
        limit: 256,
      );
      if (page.isEmpty) break;
      for (final key in page) {
        if (key.length < prefix.length ||
            !_same(key.sublist(0, prefix.length), prefix) ||
            (keys.isNotEmpty && _compare(keys.last, key) >= 0)) {
          throw const FormatException('机构岗位分页键无效或重复');
        }
        keys.add(key);
      }
      if (page.length < 256) break;
      start = page.last;
    }
    final roles = <InstitutionRole>[];
    for (var offset = 0; offset < keys.length; offset += 100) {
      final slice = keys.sublist(offset, (offset + 100).clamp(0, keys.length));
      final values = await _batch(runtime.block, slice);
      if (values.length != slice.length) throw const FormatException('岗位批读不完整');
      for (var index = 0; index < values.length; index++) {
        final value = values[index];
        final role = value == null
            ? null
            : InstitutionRoleStorageCodec.decodeRole(value);
        if (role == null ||
            role.cidNumber != identity.cidNumber ||
            role.seats < 1 ||
            !_same(
              slice[index],
              runtime.storageKey(identity.pallet, 'InstitutionRoles', [
                cid,
                Uint8List.fromList(utf8.encode(role.roleCode)),
              ]),
            )) {
          throw const FormatException('岗位值与存储键不一致');
        }
        if (role.status == InstitutionRoleStatus.active) roles.add(role);
      }
    }
    final assignmentRows = await _readBatches(runtime, [
      runtime.storageKey('Timestamp', 'Now'),
      for (final role in roles)
        runtime.storageKey(identity.pallet, 'InstitutionRoleAssignments', [
          cid,
          Uint8List.fromList(utf8.encode(role.roleCode)),
        ]),
    ]);
    final now = assignmentRows.first;
    if (now == null || now.length != 8) throw const FormatException('最终块时间无效');
    final day =
        CitizenScale.readUnsigned(now, 0, 8).toInt() ~/
        Duration.millisecondsPerDay;
    final assignments = <InstitutionAssignment>[];
    for (var i = 0; i < roles.length; i++) {
      final role = roles[i];
      final value = assignmentRows[i + 1];
      if (value == null) continue;
      final decoded = InstitutionRoleStorageCodec.decodeAssignments(value);
      if (decoded == null || decoded.length > role.seats) {
        throw const FormatException('任职资料或席位数量无效');
      }
      for (final assignment in decoded) {
        if (assignment.cidNumber != identity.cidNumber ||
            assignment.roleCode != role.roleCode ||
            !InstitutionRoleStorageCodec.isPersonCid(
              assignment.personCid,
              private: identity.kind == 1,
            )) {
          throw const FormatException('任职人员类型或主体不一致');
        }
        final effective = assignment.withRole(role);
        if (effective.isEffectiveOnDay(day)) assignments.add(effective);
      }
    }
    return (roles: roles, assignments: assignments);
  }

  Future<List<InstitutionPersonView>> fetchPersonViews(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async => (await fetchRoster(identity, at: at)).persons;

  Future<InstitutionRoster> fetchRoster(
    InstitutionIdentity identity, {
    CitizenRuntimeContext? at,
  }) async {
    final runtime = at ?? await finalizedRuntime();
    final groups = <String, List<InstitutionAssignment>>{};
    final roster = await _readAssignments(identity, at: runtime);
    for (final assignment in roster.assignments) {
      groups.putIfAbsent(assignment.personCid, () => []).add(assignment);
    }
    final views = <InstitutionPersonView>[];
    final perPerson = groups.entries.toList();
    const fields = [
      'CandidateIdentityByCid',
      'AccountIdByCid',
      'BindingRevisionByCid',
      'CidRegistry',
    ];
    final personRows = await _readBatches(runtime, [
      for (final person in perPerson)
        for (final field in fields)
          runtime.storageKey('Identity', field, [
            Uint8List.fromList(utf8.encode(person.key)),
          ]),
    ]);
    final bindings = <int, Uint8List>{};
    for (var i = 0; i < perPerson.length; i++) {
      final offset = i * fields.length;
      final account = _personBinding(
        runtime,
        personRows.sublist(offset + 1, offset + 4),
      );
      if (account != null) bindings[i] = account;
    }
    final reverses = await _readBatches(runtime, [
      for (final account in bindings.values)
        runtime.storageKey('Identity', 'CidByAccountId', [account]),
    ]);
    var reverseIndex = 0;
    final accounts = <int, String>{};
    for (final entry in bindings.entries) {
      if (_matchesPerson(perPerson[entry.key].key, reverses[reverseIndex++])) {
        accounts[entry.key] = citizenAccountIdFromBytes(entry.value);
      }
    }
    for (var i = 0; i < perPerson.length; i++) {
      final person = perPerson[i];
      final raw = personRows[i * fields.length];
      var profile = raw == null
          ? null
          : runtime.decodeStorage('Identity', 'CandidateIdentityByCid', raw);
      if (profile != null && profile is! Map<String, dynamic>) {
        throw const FormatException('人员姓名资料无效');
      }
      if (profile == null) {
        final sources = (await _nameInstitutions(person.key)).toSet();
        Map<String, dynamic>? found;
        for (final cid in sources) {
          for (final pallet in ['PublicEntity', 'PrivateEntity']) {
            final key = runtime.storageKey(pallet, 'Institutions', [
              Uint8List.fromList(utf8.encode(cid)),
            ]);
            final bytes = await _storage(runtime.block, key);
            if (bytes == null) continue;
            final info = runtime.decodeStorage(pallet, 'Institutions', bytes);
            if (info is! Map<String, dynamic>) {
              throw const FormatException('机构姓名来源无效');
            }
            final option = info['legal_representative'];
            if (option is Map && option['variant'] == 'None') continue;
            if (option is! Map ||
                option['variant'] != 'Some' ||
                option['fields'] is! List ||
                (option['fields'] as List).length != 1) {
              throw const FormatException('法代公开资料编码无效');
            }
            final representative = (option['fields'] as List).single;
            if (representative is! Map<String, dynamic>) {
              throw const FormatException('法代公开资料无效');
            }
            String text(dynamic value) {
              while (value is List &&
                  value.length == 1 &&
                  value.first is List) {
                value = value.first;
              }
              if (value is! List) throw const FormatException('法代公开字段无效');
              return utf8.decode(
                value.map((item) => int.parse(item as String)).toList(),
              );
            }

            if (text(representative['person_cid']) != person.key) continue;
            if (text(representative['family_name']).isEmpty ||
                text(representative['given_name']).isEmpty) {
              throw const FormatException('法代姓名不完整');
            }
            if (found != null &&
                (text(found['family_name']) !=
                        text(representative['family_name']) ||
                    text(found['given_name']) !=
                        text(representative['given_name']))) {
              throw const FormatException('同一人员公开姓名不一致');
            }
            found = representative;
          }
        }
        profile = found;
      }
      // SDK元数据解码保留BoundedVec的单字段包装，整数按十进制字符串交付。 / SDK metadata decoding retains the single-field packaging of BoundedVec, and integers are delivered according to decimal strings.
      String name(String field) {
        dynamic value = (profile as Map<String, dynamic>?)?[field];
        if (value == null) return '';
        while (value is List && value.length == 1 && value.first is List) {
          value = value.first;
        }
        if (value is! List) throw const FormatException('人员姓名编码无效');
        final bytes = <int>[];
        for (final item in value) {
          final byte = item is String ? int.tryParse(item) : null;
          if (byte == null || byte < 0 || byte > 255) {
            throw const FormatException('人员姓名字节无效');
          }
          bytes.add(byte);
        }
        return utf8.decode(bytes);
      }

      views.add(
        InstitutionPersonView(
          personCid: person.key,
          familyName: name('family_name'),
          givenName: name('given_name'),
          accountId: accounts[i],
          assignments: List.unmodifiable(person.value),
        ),
      );
    }
    return InstitutionRoster(
      roles: List.unmodifiable(roster.roles),
      persons: List.unmodifiable(views),
      block: runtime.block,
    );
  }

  Future<Map<String, List<InstitutionAssignment>>> walletAssignments(
    InstitutionIdentity identity,
    Iterable<String> accounts, {
    CitizenRuntimeContext? at,
  }) async {
    final local = accounts.toSet();
    final runtime = at ?? await finalizedRuntime();
    return {
      for (final view in await fetchPersonViews(identity, at: runtime))
        if (view.accountId != null && local.contains(view.accountId))
          view.accountId!: view.assignments,
    };
  }

  /// 按操作给出的签名账户、岗位和业务动作查证，不读取展示名册。
  Future<InstitutionIdentity> requireProposalPermission({
    required InstitutionIdentity identity,
    required CitizenRuntimeContext runtime,
    required String accountId,
    required String roleCode,
    required BusinessActionId action,
  }) async {
    identity = await _resolveIdentity(identity, runtime);
    final person = await personCid(accountId, runtime);
    if (person == null ||
        !InstitutionRoleStorageCodec.isPersonCid(
          person,
          private: identity.kind == 1,
        )) {
      throw StateError('签名钱包没有有效的人员绑定');
    }
    final cid = Uint8List.fromList(utf8.encode(identity.cidNumber));
    final roleKey = [cid, Uint8List.fromList(utf8.encode(roleCode))];
    final values = await _batch(runtime.block, [
      runtime.storageKey(identity.pallet, 'Institutions', [cid]),
      runtime.storageKey(identity.pallet, 'InstitutionRoles', roleKey),
      runtime.storageKey(
        identity.pallet,
        'InstitutionRoleAssignments',
        roleKey,
      ),
      runtime.storageKey(
        identity.pallet,
        'InstitutionRolePermissions',
        roleKey,
      ),
      runtime.storageKey('Timestamp', 'Now'),
    ]);
    if (values.length != 5 || values.any((value) => value == null)) {
      throw StateError('机构、岗位或发起权限已不存在');
    }
    final role = InstitutionRoleStorageCodec.decodeRole(values[1]!);
    final assignments = InstitutionRoleStorageCodec.decodeAssignments(
      values[2]!,
    );
    final permissions = InstitutionRoleStorageCodec.decodeRolePermissions(
      values[3]!,
    );
    final timestamp = values[4]!;
    if (role == null ||
        role.cidNumber != identity.cidNumber ||
        role.roleCode != roleCode ||
        role.status != InstitutionRoleStatus.active ||
        assignments == null ||
        assignments.length > role.seats ||
        permissions == null ||
        timestamp.length != 8) {
      throw StateError('岗位状态或权限数据无效');
    }
    final day =
        CitizenScale.readUnsigned(timestamp, 0, 8).toInt() ~/
        Duration.millisecondsPerDay;
    final appointed = assignments.any(
      (assignment) =>
          assignment.cidNumber == identity.cidNumber &&
          assignment.roleCode == roleCode &&
          assignment.personCid == person &&
          assignment.withRole(role).isEffectiveOnDay(day),
    );
    final allowed = permissions.any(
      (permission) =>
          permission.roleSubject.cidNumber == identity.cidNumber &&
          permission.roleSubject.roleCode == roleCode &&
          permission.businessActionId.moduleTag == action.moduleTag &&
          permission.businessActionId.actionCode == action.actionCode &&
          permission.operation == RolePermissionOperation.propose,
    );
    if (!appointed || !allowed) throw StateError('该钱包当前没有此提案的发起权限');
    return identity;
  }

  Future<int?> fetchThreshold(InstitutionIdentity identity) async {
    final runtime = await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final data = await _storage(
      runtime.block,
      runtime.storageKey(identity.pallet, 'InstitutionGovernanceThresholds', [
        Uint8List.fromList(utf8.encode(identity.cidNumber)),
      ]),
    );
    if (data == null) return null;
    if (data.length != 4) throw const FormatException('机构治理阈值无效');
    return CitizenScale.readUnsigned(data, 0, 4).toInt();
  }

  Future<Map<String, String>> fetchRoleNames(
    InstitutionIdentity identity,
    Iterable<String> codes, {
    CitizenRuntimeContext? at,
  }) async {
    final unique = codes.toSet().toList();
    if (unique.isEmpty) return const {};
    final runtime = at ?? await finalizedRuntime();
    identity = await _resolveIdentity(identity, runtime);
    final names = <String, String>{};
    for (var start = 0; start < unique.length; start += 100) {
      final group = unique.sublist(start, min(start + 100, unique.length));
      final rows = await _batch(runtime.block, [
        for (final code in group)
          runtime.storageKey(identity.pallet, 'InstitutionRoles', [
            Uint8List.fromList(utf8.encode(identity.cidNumber)),
            Uint8List.fromList(utf8.encode(code)),
          ]),
      ]);
      if (rows.length != group.length) throw const FormatException('岗位名称批读不完整');
      for (var index = 0; index < group.length; index++) {
        final code = group[index], data = rows[index];
        if (data == null) continue;
        final role = InstitutionRoleStorageCodec.decodeRole(data);
        if (role == null ||
            role.cidNumber != identity.cidNumber ||
            role.roleCode != code) {
          throw const FormatException('岗位名称资料无效');
        }
        names[code] = role.roleName;
      }
    }
    return names;
  }

  String _activationKey(InstitutionIdentity identity, String accountId) =>
      '${(_network ?? (throw StateError('未配置所属网络'))).genesisHash}/${identity.cidNumber}/$accountId';

  /// 本机激活记录按所属网络、机构和当前钱包匹配，实际提案沿用原业务处理。
  Future<Set<String>> activatedAccounts(
    InstitutionIdentity identity,
    Iterable<String> accounts,
  ) async {
    final keys = await app_store.Admin.load();
    return accounts
        .where((account) => keys.contains(_activationKey(identity, account)))
        .toSet();
  }

  /// 只在SDK签名成功后调用；激活仅写App本机记录，不发送节点请求或链上交易。
  Future<void> activate(InstitutionIdentity identity, String accountId) async {
    await app_store.Admin.activate(_activationKey(identity, accountId));
  }

  /// 编码本机激活使用的0x18账户控制证明，冷热签名继续归SDK原流程。
  Future<Uint8List> buildRoleAccessPayload({
    required InstitutionIdentity identity,
    required String accountId,
  }) async {
    // 非法人机构码不区分公私权，缺失分类时沿用现有机构资料读取。
    if (identity.kind == null) {
      identity = await _resolveIdentity(identity, await finalizedRuntime());
    }
    final random = Random.secure();
    return CitizenSdk.encodePayload(
      CitizenSigningPayload.roleAccess(
        cidNumber: identity.cidNumber,
        institutionCode: Uint8List.fromList(
          InstitutionCodeLabel.codeBytes(identity.orgCode),
        ),
        kind: identity.kind!,
        signerPublicKey: citizenAccountIdBytes(accountId),
        timestamp: BigInt.from(DateTime.now().millisecondsSinceEpoch ~/ 1000),
        nonce: Uint8List.fromList(
          List.generate(kBinaryNonceLength, (_) => random.nextInt(256)),
        ),
      ),
    );
  }

  static bool _same(List<int> a, List<int> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);
  static int _compare(List<int> a, List<int> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return a.length.compareTo(b.length);
  }

  /// 仅委托本包唯一的机构管理载荷解码器；未知或损坏内容不伪装为关闭。 / Only entrust the only institution of this package to manage the load decoder; unknown or damaged content is not disguised as off.
  InstitutionProposalInfo? decodeManageProposalData(
    BigInt proposalId,
    Uint8List raw,
  ) => InstitutionProposalCodec.decode(
    _network ?? (throw StateError("未提供所属网络")),
    proposalId,
    raw,
  );
}

// 从本地最终链目录构造统一机构，并附加创世固定账户。 / Construct a unified institution from the local final chain catalog, and add a Genesis fixed account.

// 统一机构仓库门面(机构界面整合)——finalized 链快照 + Isar 产出统一 [Institution]; / Unified institutional repository facade (institutional interface integration) - finalized chain snapshot + Isar output unification [Institution];
// 为创世治理机构附 china 固定账户。 / Attach a china fixed account to the creation governance institution.
//
//
// - 包装现有 [PublicInstitutionRepository](已是本地优先秒开的目录仓库),逐步替代 / - Package the existing [PublicInstitutionRepository] (which is already a local priority to open the directory repository), gradually replace
//   公权/治理两套并行数据源。 / Public power/governance two sets of parallel data sources.
// - 静态表只保留「创世固定账户来源」一职:china 固定账户 hex 不可派生, / - The static table only retains the function of "Genesis Fixed Account Source": China fixed account hex cannot be derived,
//   必须附到对应机构上;列表仍由目录决定。 / It must be attached to the corresponding institution; the list is still determined by the catalog.
// - 订阅、行政区所属地 join 等读路径直接复用底层 [directory],不另造。 / - Subscription, administrative region join and other reading paths are directly reused at the bottom [directory], without creating separately.

class InstitutionRepository {
  InstitutionRepository({
    required this.network,
    PublicInstitutionRepository? directory,
  }) : directory = directory ?? PublicInstitutionRepository();

  /// 底层目录仓库(订阅 / 行政区所属地 join / 后台同步 直接复用)。 / Bottom directory repository (subscription / administrative region join / background synchronization direct reuse).
  final PublicInstitutionRepository directory;
  final CitizenNetwork network;

  /// 创世治理机构按 cid_number 索引的静态账户项(构建一次)。 / The static account items indexed by cid_number of the Genesis governance agency (build once).
  /// 用途:① 取 china 固定账户附到统一机构上;② 发起提案/管理员页需要 `InstitutionInfo`。 / Purpose: 1 Take the china fixed account and attach it to the unified institution; 2 `InstitutionInfo` is required to initiate the proposal/administrator page.
  static final Map<String, InstitutionInfo> _governanceInfo = {
    for (final i in <InstitutionInfo>[
      ...kNrc,
      ...kPrcs,
      ...kProvincialBanks,
      ...kFixedGovernanceInstitutions,
    ])
      i.cidNumber: i,
  };

  /// 固定治理机构的静态账户项;非固定治理机构返回 null。 / Static account items of fixed governance institutions; non-fixed governance institutions return null.
  InstitutionInfo? governanceInfo(String cidNumber) =>
      _governanceInfo[cidNumber];

  /// 按 CID 号取统一机构(目录身份 + 固定治理档附 china 账户)。 / Take the unified institution according to the CID number (catalog identity + fixed governance file with china account).
  /// 目录未命中时,治理机构回退静态注册表,保证治理 tab 不丢机构(行为保持)。 / When the directory is not hit, the governance agency will return to the static registry to ensure that the governance tab does not lose the institution (behavior maintenance).
  Future<Institution?> getByCid(String cidNumber) async {
    final entity = await directory.getByCid(cidNumber);
    if (entity != null) return _toInstitution(entity);
    final gov = _governanceInfo[cidNumber];
    if (gov != null) return Institution.fromGovernanceInfo(network, gov);
    return null;
  }

  /// 某市机构列表(统一 Institution)。 / List of institutions in a city (unified Institution).
  Future<List<Institution>> listInstitutionsByCity(
    String provinceCode,
    String cityCode,
  ) async {
    final rows = await directory.listInstitutionsByCity(provinceCode, cityCode);
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 按机构码集合取统一机构列表(治理/立法 tab 视图过滤入口,机构界面整合)。 / Take a unified list of institutions according to the collection of institutional codes (governance/legislation tab view filter entrance, institutional interface integration).
  Future<List<Institution>> listByCodes(Set<String> institutionCodes) async {
    final rows = await directory.listByInstitutionCodes(institutionCodes);
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 某省内按机构码集合取统一机构列表(立法 tab 省导航,机构界面整合)。 / A unified list of institutions in a province is collected according to the institutional code (legislative tab provincial navigation, institutional interface integration).
  Future<List<Institution>> listByProvinceAndCodes(
    String provinceCode,
    Set<String> institutionCodes,
  ) async {
    final rows = await directory.listByProvinceAndCodes(
      provinceCode,
      institutionCodes,
    );
    return rows.map(_toInstitution).toList(growable: false);
  }

  /// 某公民 CID 关注的机构列表（统一 Institution）。 / List of institutions that a citizen CID focuses on (unified Institution).
  Future<List<Institution>> listSubscribed(String cidNumber) async {
    final rows = await directory.listSubscribed(cidNumber);
    return rows.map(_toInstitution).toList(growable: false);
  }

  // ── 订阅(关注)passthrough ── / ── Subscribe (follow) passthrough ──
  Future<bool> isSubscribed(String cidNumber, String peerCid) =>
      directory.isSubscribed(cidNumber, peerCid);
  Future<void> subscribe(String cidNumber, String peerCid) =>
      directory.subscribe(cidNumber, peerCid);
  Future<void> unsubscribe(String cidNumber, String peerCid) =>
      directory.unsubscribe(cidNumber, peerCid);

  /// 机构所属地显示路径(详情页 所属地行;省名带"省"全名 + 字典市/镇名,行政区目录)。 / The location of the institution shows the path (detail page, the place and bank; the province name with the full name of "provincial" + dictionary city/town name, administrative directory).
  Future<String> institutionAreaPath(Institution inst) {
    return formatAreaPath(
      directory.divisionStore,
      provinceName: provinceFullNameByCode(inst.provinceCode),
      provinceCode: inst.provinceCode,
      cityCode: inst.cityCode,
      townCode: inst.townCode,
    );
  }

  Institution _toInstitution(app_store.Entity e) {
    final inst = Institution.fromPublicEntity(network, e);
    if (inst.isFixedGovernance) {
      final baked = _governanceInfo[inst.cidNumber]?.accounts;
      if (baked != null) return inst.withBuiltinAccounts(baked);
    }
    return inst;
  }
}
