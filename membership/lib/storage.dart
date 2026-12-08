import 'dart:convert';

import 'package:citizen_storage/user.dart';
import 'package:isar_community/isar.dart';

/// 保存创作者概览与待登记关系，复用共享 Isar 事务。
abstract final class MembershipStorage {
  static Future<String?> _readState(String cidNumber, String stateKind) =>
      UserIsar.instance.read(
        (db) async => (await db.members.getByCidNumberStateKind(
          cidNumber,
          stateKind,
        ))?.bodyData,
      );

  static Future<Map<String, int>> pendingCreators(String cid) async {
    final raw = await _readState(cid, 'registration');
    if (raw == null) {
      return {};
    }
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.values.any((v) => v is! int || v < 0)) {
      throw const FormatException('登记待办无效');
    }
    return value.cast<String, int>();
  }

  static Future<void> pendCreator(String cid, String creator, int block) =>
      UserIsar.instance.writeTxn((db) async {
        final row =
            await db.members.getByCidNumberStateKind(cid, 'registration') ??
            (Member()
              ..cidNumber = cid
              ..stateKind = 'registration'
              ..bodyData = '{}');
        final value = (jsonDecode(row.bodyData) as Map<String, dynamic>);
        final old = value[creator] as int?;
        if (old != null && old >= block) {
          return;
        }
        value[creator] = block;
        row.bodyData = jsonEncode(value);
        await db.members.putByCidNumberStateKind(row);
      });
  static Future<void> finishCreator(String cid, String creator) =>
      UserIsar.instance.writeTxn((db) async {
        final row = await db.members.getByCidNumberStateKind(
          cid,
          'registration',
        );
        if (row == null) {
          return;
        }
        final value = jsonDecode(row.bodyData) as Map<String, dynamic>;
        if (!value.containsKey(creator)) {
          return;
        }
        value.remove(creator);
        if (value.isEmpty) {
          await db.members.delete(row.rowId);
        } else {
          row.bodyData = jsonEncode(value);
          await db.members.put(row);
        }
      });

  static Future<Map<String, dynamic>?> readSummary(String cid) =>
      UserIsar.instance.read((db) async {
        final row = await db.creators.getByCidNumber(cid);
        return row == null
            ? null
            : (jsonDecode(row.bodyData) as Map<String, dynamic>);
      });
  static Future<void> saveSummary(
    String cid,
    Map<String, dynamic> value,
    bool Function() current,
  ) => UserIsar.instance.writeTxn((db) async {
    if (!current()) {
      return;
    }
    final encoded = jsonEncode(value);
    final row =
        await db.creators.getByCidNumber(cid) ?? (Creator()..cidNumber = cid);
    if (row.rowId != Isar.autoIncrement && row.bodyData == encoded) {
      return;
    }
    row.bodyData = encoded;
    if (!current()) {
      return;
    }
    await db.creators.putByCidNumber(row);
    if (!current()) {
      throw StateError('统计归属变化');
    }
  });
}
