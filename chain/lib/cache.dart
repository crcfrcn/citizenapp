// 按链和账户隔离持久化快照，并维护独立价格缓存。 / Isolate persistent snapshots by chain and account, and maintain independent price cache.

import 'dart:convert';

import 'package:isar_community/isar.dart';
import 'package:citizen_storage/user.dart';

import 'data.dart';

// 按链和账户持久化验证读模型，并隔离独立价格快照。 / Verify the reading model by chain and account persistence, and isolate independent price snapshots.

abstract interface class ChainDataStore {
  Future<ChainDataSnapshot?> read(String genesis, String account);
  Future<void> write(ChainDataSnapshot value, bool Function() isCurrent);
  Future<ChainPriceSnapshot?> readPrices(String genesis);
  Future<void> writePrices(ChainPriceSnapshot value, bool Function() isCurrent);
}

final class IsarChainDataStore implements ChainDataStore {
  @override
  Future<ChainDataSnapshot?> read(String genesis, String account) async {
    final raw = await UserIsar.instance.read(
      (db) async =>
          (await db.collection<ChainState>().getByStateKey('$genesis:$account'))
              ?.stateData,
    );
    if (raw == null) {
      return null;
    }
    try {
      return ChainDataSnapshot.decode(raw, genesis, account);
    } on Object {
      return null;
    }
  }

  @override
  Future<ChainPriceSnapshot?> readPrices(String genesis) async {
    final raw = await UserIsar.instance.read(
      (db) async =>
          (await db.collection<ChainState>().getByStateKey('prices:$genesis'))
              ?.stateData,
    );
    if (raw == null) return null;
    try {
      return ChainPriceSnapshot.decode(raw, genesis);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> writePrices(
    ChainPriceSnapshot value,
    bool Function() isCurrent,
  ) => UserIsar.instance.writeTxn((db) async {
    if (!isCurrent()) return;
    final rows = db.collection<ChainState>();
    final key = 'prices:${value.genesisHash}';
    final old = await rows.getByStateKey(key);
    if (old != null) {
      ChainPriceSnapshot? cached;
      try {
        cached = ChainPriceSnapshot.decode(old.stateData, value.genesisHash);
      } on Object {
        /* 损坏行可由已验证价格替换。 / The damaged line can be replaced by the verified price. */
      }
      if (cached != null) {
        if (cached.block.number > value.block.number) return;
        if (cached.block.number == value.block.number &&
            cached.block.hash != value.block.hash) {
          throw StateError('价格最终区块冲突');
        }
      }
    }
    if (!isCurrent()) return;
    await rows.putByStateKey(
      ChainState()
        ..stateKey = key
        ..stateData = jsonEncode(value.toJson()),
    );
    if (!isCurrent()) throw StateError('价格缓存归属已变化');
  });

  @override
  Future<void> write(ChainDataSnapshot value, bool Function() isCurrent) =>
      UserIsar.instance.writeTxn((db) async {
        if (!isCurrent()) {
          return;
        }
        final key = '${value.genesisHash}:${value.accountId}';
        final IsarCollection<ChainState> rows = db.collection<ChainState>();
        final old = await rows.getByStateKey(key);
        ChainDataSnapshot? cached;
        if (old != null) {
          try {
            cached = ChainDataSnapshot.decode(
              old.stateData,
              value.genesisHash,
              value.accountId,
            );
          } on Object {
            /* 损坏缓存由本次已验证结果替换。 / The damaged cache will be replaced by the verified result this time. */
          }
        }
        if (cached != null) {
          if (cached.block.number > value.block.number) {
            return;
          }
          if (cached.block.number == value.block.number &&
              cached.block.hash != value.block.hash) {
            throw StateError('最终区块冲突');
          }
        }
        if (!isCurrent()) {
          return;
        }
        await rows.putByStateKey(
          ChainState()
            ..stateKey = key
            ..stateData = jsonEncode(value.toJson()),
        );
        if (!isCurrent()) {
          throw StateError('链上读模型归属已变化');
        }
      });
}
