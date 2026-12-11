// 在同一最终区块读取链时间并装配本地已建立的身份。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_system/sdk.dart';
import 'data.dart';
import 'identity.dart';

typedef ChainStorageRead =
    Future<List<Uint8List?>> Function(CitizenBlockRef, List<Uint8List>);

/// 每次读取固定一个finalized锚；动态绑定反查和档位名自然合并为后续批次。 / A finalized anchor is fixed for each reading; dynamic binding reverse check and file name are naturally merged into subsequent batches.
class ChainDataReader {
  ChainDataReader({
    required this.getRuntimeContext,
    required this.getStorageBatch,
  });
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  getRuntimeContext;
  final ChainStorageRead getStorageBatch;
  Future<ChainDataSnapshot> read({
    required String genesisHash,
    required String accountId,
    required CitizenBlockRef block,
    Set<String> citizens = const {},
    ({String cidNumber, CitizenIdentityChainSnapshot? snapshot})? localIdentity,
  }) async {
    if (block.finality != CitizenBlockFinality.finalized) {
      throw StateError('只接受最终区块');
    }
    final runtime = await getRuntimeContext(block);
    if (runtime.block.hash != block.hash ||
        runtime.block.number != block.number) {
      throw StateError('runtime区块不一致');
    }
    final batch = _BlockStorage(block, getStorageBatch);
    final ownCid = localIdentity?.cidNumber;
    final data = {
      for (final cid in {...citizens, if (ownCid != null) ownCid})
        cid: ChainCitizenData(
          cidNumber: cid,
          identity: cid == ownCid ? localIdentity?.snapshot : null,
        ),
    };
    final now = await batch.single(
      block,
      runtime.storageKey('Timestamp', 'Now'),
    );
    if (now == null || now.length != 8) {
      throw const FormatException('链时间无效');
    }
    final chainNow = CitizenScale.readUnsigned(now, 0, 8).toInt();
    if (chainNow <= 0 || chainNow > 9007199254740991) {
      throw const FormatException('链时间越界');
    }
    return ChainDataSnapshot(
      genesisHash: genesisHash,
      accountId: accountId,
      block: block,
      chainNowMs: chainNow,
      ownCid: ownCid,
      citizens: data,
      runtimeSpecVersion: runtime.specVersion,
      runtimeTransactionVersion: runtime.transactionVersion,
    );
  }
}

final class _BlockStorage {
  _BlockStorage(this.block, this.fetch);
  final CitizenBlockRef block;
  final ChainStorageRead fetch;
  final _values = <String, Future<Uint8List?>>{};
  final _pending = <String, (Uint8List, Completer<Uint8List?>)>{};
  bool _scheduled = false;
  Future<Uint8List?> single(CitizenBlockRef at, Uint8List key) async =>
      (await read(at, [key])).single;
  Future<List<Uint8List?>> read(CitizenBlockRef at, List<Uint8List> keys) {
    if (at.hash != block.hash) {
      throw StateError('禁止跨块混读');
    }
    return Future.wait([for (final key in keys) _value(key)]);
  }

  Future<Uint8List?> _value(Uint8List key) {
    final id = base64Encode(key);
    return _values.putIfAbsent(id, () {
      final done = Completer<Uint8List?>();
      _pending[id] = (key, done);
      if (!_scheduled) {
        _scheduled = true;
        scheduleMicrotask(_flush);
      }
      return done.future;
    });
  }

  Future<void> _flush() async {
    _scheduled = false;
    final work = _pending.values.toList();
    _pending.clear();
    for (var offset = 0; offset < work.length; offset += 256) {
      final chunk = work.skip(offset).take(256).toList();
      try {
        final values = await fetch(block, [for (final e in chunk) e.$1]);
        if (values.length != chunk.length) {
          throw StateError('批量存储响应缺失');
        }
        for (var i = 0; i < chunk.length; i++) {
          chunk[i].$2.complete(values[i]);
        }
      } on Object catch (e, st) {
        for (final item in chunk) {
          item.$2.completeError(e, st);
        }
      }
    }
  }
}
