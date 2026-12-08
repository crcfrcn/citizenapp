// 原订单持久化、恢复及回执归属。 / The persistence, recovery and receipt of the original order.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:isar_community/isar.dart';
import 'package:citizen_storage/user.dart' as storage;
import 'package:citizen_topup/data.dart';

// 持久化原充值订单及付款事实，协调验款、发币回执和删除隔离。 / Persistent the original top-up order and payment facts, and coordinate payment verification, coin receipt and deletion quarantine.

/// 已支付只表示付款链验款成功；发币请求结果不改写真实付款事实。 / Payment only means that the payment chain has been verified successfully; the result of the coin request does not change the actual payment fact.
enum TopupProgress { pending, paid, completed }

enum TopupCheck { acceptance, payment, arrival }

class TopupRecord {
  const TopupRecord({
    required this.payment,
    required this.walletId,
    required this.recoveryToken,
    required this.accountSignature,
    this.receipt,
    this.origin = TopupConfig.origin,
    this.progress = TopupProgress.pending,
    this.payer,
    this.txid,
    this.wire,
    this.proof,
    this.requestAt,
    this.checkCount = 0,
    this.checkAt,
    this.failureCode,
  });
  final TopupPayment payment;
  final String origin, walletId, recoveryToken, accountSignature;
  final TopupProgress progress;
  final TopupReceipt? receipt;
  final String? payer, txid, wire, failureCode;
  final TopupProof? proof;
  final int? requestAt, checkAt;
  final int checkCount;
  String get key => '$origin|${payment.orderId}';
  String get signText => topupSignText(payment.toJson(), recoveryToken);
  String get binding => topupBinding(signText, accountSignature);
  // 未知付款结果仍可补回原请求的广播事实；它不授予再次付款的资格。 / The unknown payment result can still make up for the broadcast fact of the original request; it does not qualify for re-payment.
  bool get isUnverified =>
      progress == TopupProgress.pending &&
      const {
        'payment_unverified',
        'client_payment_unverified',
        'wallet_view_closed',
      }.contains(failureCode);
  bool get terminal =>
      progress != TopupProgress.pending || failureCode != null && !isUnverified;
  bool get isPaid =>
      progress != TopupProgress.pending &&
      proof != null &&
      payer != null &&
      txid != null &&
      proof!.matches(payment, payer!, txid!) &&
      proof!.binding == binding;
  TopupCheck? get nextCheck {
    if (txid == null ||
        wire == null ||
        progress == TopupProgress.completed ||
        progress == TopupProgress.pending && terminal) {
      return null;
    }
    if (receipt == null) return TopupCheck.acceptance;
    return isPaid ? TopupCheck.arrival : TopupCheck.payment;
  }

  factory TopupRecord.signed(
    TopupDraft draft,
    String walletId,
    String signature, {
    int? now,
  }) {
    if (walletId != TopupWallet.id) {
      throw const FormatException('钱包选择无效');
    }
    return TopupRecord(
      payment: TopupPayment.signed(draft, signature, now: now),
      walletId: walletId,
      recoveryToken: draft.recoveryToken,
      accountSignature: signature,
    );
  }
  TopupRecord update({
    TopupProgress? progress,
    String? payer,
    String? txid,
    String? wire,
    TopupProof? proof,
    int? requestAt,
    int? checkCount,
    int? checkAt,
    TopupReceipt? receipt,
    String? failureCode,
    bool clearFailure = false,
    bool clearCheck = false,
  }) => TopupRecord(
    payment: payment,
    walletId: walletId,
    recoveryToken: recoveryToken,
    accountSignature: accountSignature,
    origin: origin,
    progress: progress ?? this.progress,
    payer: payer ?? this.payer,
    txid: txid ?? this.txid,
    wire: wire ?? this.wire,
    proof: proof ?? this.proof,
    requestAt: requestAt ?? this.requestAt,
    checkCount: checkCount ?? this.checkCount,
    checkAt: clearCheck ? null : checkAt ?? this.checkAt,
    receipt: receipt ?? this.receipt,
    failureCode: clearFailure ? failureCode : failureCode ?? this.failureCode,
  );
  Map<String, Object?> toJson() => {
    'origin': origin,
    'payment': payment.toJson(),
    'wallet_id': walletId,
    'recovery_token': recoveryToken,
    'account_signature': accountSignature,
    'progress': progress.name,
    'payer': payer,
    'txid': txid,
    'wire': wire,
    'proof': proof?.toJson(),
    'request_at': requestAt,
    'check_count': checkCount,
    'check_at': checkAt,
    'receipt': receipt?.toJson(),
    'failure_code': failureCode,
  };
  String encode() => jsonEncode(toJson());
  factory TopupRecord.decode(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    exactTopupFields(j, const {
      'origin',
      'payment',
      'wallet_id',
      'recovery_token',
      'account_signature',
      'progress',
      'payer',
      'txid',
      'wire',
      'proof',
      'request_at',
      'check_count',
      'check_at',
      'receipt',
      'failure_code',
    });
    final payment = TopupPayment.fromJson(j['payment'] as Map<String, dynamic>);
    final record = TopupRecord(
      payment: payment,
      walletId: j['wallet_id'] as String,
      recoveryToken: j['recovery_token'] as String,
      accountSignature: j['account_signature'] as String,
      origin: topupOrigin(j['origin'] as String),
      progress: TopupProgress.values.byName(j['progress'] as String),
      payer: j['payer'] as String?,
      txid: j['txid'] as String?,
      wire: j['wire'] as String?,
      requestAt: j['request_at'] as int?,
      checkCount: j['check_count'] as int,
      checkAt: j['check_at'] as int?,
      failureCode: j['failure_code'] as String?,
      proof: j['proof'] == null
          ? null
          : TopupProof.fromJson(j['proof'] as Map<String, dynamic>),
      receipt: j['receipt'] == null
          ? null
          : TopupReceipt.fromJson(j['receipt'] as Map<String, dynamic>),
    );
    if (record.checkCount < 0 ||
        record.checkCount > 30 ||
        (record.checkCount == 0) != (record.checkAt == null) ||
        record.checkAt != null && record.checkAt! < payment.createdAt ||
        record.walletId != TopupWallet.id ||
        record.origin != TopupConfig.origin ||
        record.payment.orderId != 'top_${record.binding.substring(0, 32)}' ||
        record.payer != null &&
            payment.network.address(record.payer!) != record.payer ||
        record.txid != null && !payment.network.transaction(record.txid!) ||
        record.progress != TopupProgress.pending && !record.isPaid ||
        record.proof != null && !record.isPaid ||
        record.requestAt != null &&
            (record.txid == null || record.requestAt! < payment.createdAt) ||
        record.wire != null && record.wire!.isEmpty ||
        record.txid != null && record.wire == null) {
      throw const FormatException('本地充值订单事实无效');
    }
    record.receipt?.matches(payment, record.txid ?? '');
    if (record.receipt != null && record.requestAt == null ||
        record.progress == TopupProgress.completed &&
            (record.receipt?.state != 'paid' ||
                record.receipt?.sealed != true)) {
      throw const FormatException('订单结果缺少原付款及封存事实');
    }
    return record;
  }
  Map<String, Object?> request({Map<String, Object?>? notify}) {
    if (txid == null || payer == null || wire == null || requestAt == null) {
      throw StateError('原付款定位尚未保存');
    }
    return {
      ...payment.toJson(),
      'payer_address': payer,
      'payment_txid': txid,
      'recovery_token': recoveryToken,
      'notify': notify,
      'account_signature': accountSignature,
    };
  }
}

/// 已删除记录的迟到付款回调不能创建第二份订单。 / The late payment callback with deleted records cannot create a second order.
class TopupDeletedException implements Exception {
  const TopupDeletedException();
}

/// 充值恢复和交易展示共用entry，原始凭据仅保留在order_data。 / Recharge recovery and transaction display shared entry, and the original credentials are only kept in order_data.
class TopupStore {
  TopupStore();
  static final TopupStore shared = TopupStore();
  static final Expando<Set<String>> _deleted = Expando<Set<String>>();
  static Set<String> _deletedIn(Isar isar) => _deleted[isar] ??= <String>{};
  static final StreamController<TopupChange> _changes =
      StreamController<TopupChange>.broadcast(sync: true);
  static Stream<TopupChange> get changes => _changes.stream;

  static Future<storage.Entry?> _find(
    Isar isar,
    String origin,
    String orderId,
  ) async {
    final rows = await isar
        .collection<storage.Entry>()
        .where()
        .serviceOriginOrderIdEqualTo(origin, orderId)
        .limit(2)
        .findAll();
    if (rows.length > 1) throw StateError('同一充值订单存在重复记录');
    if (rows.isNotEmpty && rows.single.entryKind != 'topup') {
      throw const FormatException('原订单定位被其他业务占用');
    }
    return rows.singleOrNull;
  }

  /// 到账关联只认服务端给出的准确交易哈希、目标和金额，不用备注猜测。 / The account arrival association only recognizes the accurate transaction hash, target and amount given by the server, and does not need to guess.
  static bool matchesPayment(storage.Entry order, storage.Entry event) =>
      order.entryKind == 'topup' &&
      event.entryKind == 'transfer' &&
      event.entrySource == 'sdk_finalized_event' &&
      event.entryState == 'finalized' &&
      order.txHash != null &&
      order.txHash == event.txHash &&
      order.accountId == event.accountId &&
      order.transferAmount == event.transferAmount &&
      event.amountDelta == event.transferAmount;

  static void attachPayment(storage.Entry order, storage.Entry event) {
    if (!matchesPayment(order, event)) throw StateError('充值到账事件与订单不一致');
    order
      ..amountDelta = event.amountDelta
      ..confirmedAt = event.confirmedAt
      ..blockHash = event.blockHash
      ..blockNumber = event.blockNumber
      ..eventIndex = event.eventIndex
      ..extrinsicIndex = event.extrinsicIndex;
  }

  static void publish(storage.Entry row, {List<int> removedIds = const []}) =>
      _changes.add(
        TopupChange(
          row.accountId,
          row,
          row.rowId,
          row.serviceOrigin!,
          row.orderId!,
          removedIds,
        ),
      );

  static storage.Entry toEntry(TopupRecord record, {storage.Entry? previous}) {
    final body = record.toJson()
      ..remove('origin')
      ..remove('progress')
      ..remove('failure_code');
    final row = storage.Entry()
      ..accountId = record.payment.accountId
      ..entryKind = 'topup'
      ..entrySource = 'topup_order'
      ..serviceOrigin = record.origin
      ..orderId = record.payment.orderId
      ..entryState = record.progress.name
      ..transferAmount = record.payment.coinFen
      ..amountDelta = previous?.amountDelta ?? '0'
      ..txHash = record.progress == TopupProgress.completed
          ? record.receipt?.gmbTxHash
          : previous?.txHash
      ..failReason = record.failureCode
      ..createdAt = record.payment.createdAt
      ..confirmedAt = previous?.confirmedAt
      ..blockHash = previous?.blockHash
      ..blockNumber = previous?.blockNumber
      ..eventIndex = previous?.eventIndex
      ..extrinsicIndex = previous?.extrinsicIndex
      ..orderData = jsonEncode(body);
    if (previous != null) row.rowId = previous.rowId;
    return row;
  }

  static TopupRecord fromEntry(storage.Entry row) {
    if (row.entryKind != 'topup' ||
        row.serviceOrigin == null ||
        row.orderId == null ||
        row.orderData == null) {
      throw const FormatException('充值交易记录不完整');
    }
    final body = jsonDecode(row.orderData!) as Map<String, dynamic>;
    if (body.containsKey('origin') || body.containsKey('progress')) {
      throw const FormatException('订单正文不能覆盖原行来源或状态');
    }
    final record = TopupRecord.decode(
      jsonEncode({
        'origin': row.serviceOrigin,
        'progress': row.entryState,
        'failure_code': row.failReason,
        ...body,
      }),
    );
    if (row.orderId != record.payment.orderId ||
        row.accountId != record.payment.accountId ||
        row.createdAt != record.payment.createdAt ||
        row.transferAmount != record.payment.coinFen) {
      throw const FormatException('充值公共列与订单不一致');
    }
    return record;
  }

  Future<List<TopupRecord>> list(String origin, String account) async {
    final rows = await storage.UserIsar.instance.read(
      (isar) => isar
          .collection<storage.Entry>()
          .where()
          .accountIdEqualTo(account)
          .filter()
          .entryKindEqualTo('topup')
          .serviceOriginEqualTo(origin)
          .sortByCreatedAtDesc()
          .findAll(),
    );
    return [for (final row in rows) fromEntry(row)];
  }

  /// 签名会话在内存完成；签后订单、签名字节和完整付款请求仅保存一次。 / The signature session is completed in memory; the signed order, signature byte and full payment request are only saved once.
  /// 签名失败/会话失效不保存订单或恢复凭据。 / Signature failure/session failure does not save the order or restore credentials.
  Future<TopupRecord> signOrder(
    TopupDraft draft,
    String walletId,
    Future<Uint8List> Function(Uint8List) signer, {
    bool Function()? active,
    int? now,
  }) async {
    final signature = await signer(
      Uint8List.fromList(utf8.encode(draft.signText)),
    );
    if (active != null && !active()) throw const TopupDeletedException();
    final encoded =
        '0x${signature.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
    final record = TopupRecord.signed(draft, walletId, encoded, now: now);
    final prepared = record.update(
      wire: jsonEncode(erc20Transaction(record.payment, record.binding)),
    );
    await save(prepared);
    return prepared;
  }

  Future<void> save(TopupRecord record, {TopupRecord? before}) =>
      _save(record, before: before);
  Future<void> _save(
    TopupRecord record, {
    TopupRecord? before,
    VerifiedTopupReceipt? verified,
    storage.Entry? arrival,
  }) async {
    final verifiedUpdate =
        verified != null && identical(verified.receipt, record.receipt);
    TopupRecord.decode(record.encode());
    if (record.encode().length > 24576) throw const FormatException('充值记录超限');
    if (before == null && record.progress != TopupProgress.pending) {
      throw StateError('新订单必须是已签名的待支付订单');
    }
    if (before?.progress != record.progress &&
        record.progress == TopupProgress.completed &&
        arrival == null) {
      throw StateError('完成状态需要公民链最终入账事件');
    }
    if (record.receipt?.sealed == true &&
        !identical(before?.receipt, record.receipt) &&
        !verifiedUpdate) {
      throw StateError('封存结果必须先验真');
    }
    if (before != null) {
      final sameFacts =
          jsonEncode(record.payment.toJson()) ==
              jsonEncode(before.payment.toJson()) &&
          record.origin == before.origin &&
          record.walletId == before.walletId &&
          record.recoveryToken == before.recoveryToken &&
          record.accountSignature == before.accountSignature &&
          (before.payer == null || record.payer == before.payer) &&
          (before.txid == null || record.txid == before.txid) &&
          (before.wire == null || record.wire == before.wire) &&
          (before.proof == null ||
              jsonEncode(record.proof?.toJson()) ==
                  jsonEncode(before.proof!.toJson())) &&
          (record.checkCount == before.checkCount &&
                  (record.checkAt == before.checkAt ||
                      before.checkAt != null &&
                          record.checkAt != null &&
                          record.checkAt! >= before.checkAt!) ||
              record.progress == before.progress &&
                  record.progress != TopupProgress.completed &&
                  record.checkCount == before.checkCount + 1 &&
                  record.checkAt != null &&
                  (before.checkAt == null ||
                      record.checkAt! >= before.checkAt!) ||
              record.checkCount == 0 &&
                  record.checkAt == null &&
                  (before.receipt == null && record.receipt != null ||
                      before.progress == TopupProgress.pending &&
                          record.isPaid)) &&
          (before.requestAt == null || record.requestAt == before.requestAt) &&
          (before.receipt == null ||
              record.receipt != null &&
                  record.receipt!.publicKey == before.receipt!.publicKey &&
                  record.receipt!.revision >= before.receipt!.revision);
      // 仅未知结果可补同一原单的有效哈希，或收束为明确取消/失败；终态不复活。 / Only unknown results can make up for the valid hash of the same original order, or the convergence is clear cancellation/failure; the final state is not revived.
      final resolvesUnknown =
          before.isUnverified &&
          record.progress == TopupProgress.pending &&
          (record.txid != null && record.failureCode == null ||
              record.txid == before.txid &&
                  const {
                    'payment_cancelled',
                    'payment_failed',
                    'wallet_unauthorized',
                  }.contains(record.failureCode));
      if (!sameFacts ||
          record.progress.index < before.progress.index ||
          before.progress == TopupProgress.pending &&
              record.progress == TopupProgress.completed ||
          before.progress == TopupProgress.pending &&
              before.failureCode != null &&
              before.encode() != record.encode() &&
              !resolvesUnknown) {
        throw StateError('原订单事实不能替换或重新付款');
      }
    }
    storage.Entry? changed;
    final removedIds = <int>[];
    await storage.UserIsar.instance.writeTxn((isar) async {
      final hash = arrival?.txHash;
      final rows = hash == null
          ? [?await _find(isar, record.origin, record.payment.orderId)]
          : await isar
                .collection<storage.Entry>()
                .filter()
                .group(
                  (q) => q
                      .serviceOriginEqualTo(record.origin)
                      .orderIdEqualTo(record.payment.orderId),
                )
                .or()
                .group(
                  (q) => q
                      .accountIdEqualTo(record.payment.accountId)
                      .txHashEqualTo(hash)
                      .entryKindEqualTo('transfer')
                      .entrySourceEqualTo('sdk_finalized_event'),
                )
                .limit(4)
                .findAll();
      final orders = rows.where((row) => row.entryKind == 'topup').toList();
      if (orders.length > 1) throw StateError('同一充值订单存在重复记录');
      final current = orders.singleOrNull;
      if (_deletedIn(isar).contains(record.key) ||
          current == null && before != null) {
        throw const TopupDeletedException();
      }
      final encoded = current == null ? null : fromEntry(current).encode();
      final events = rows.where((row) => row.entryKind != 'topup').toList();
      // 更新必须消费当前快照；同毫秒重复验款也不能重新生成请求能力。 / The update must consume the current snapshot; repeated verification in the same millisecond cannot regenerate the request capability.
      if (before != null && encoded != before.encode() ||
          before == null && encoded != null && encoded != record.encode()) {
        throw StateError('充值记录已变化，不能覆盖原订单');
      }
      if (encoded == record.encode() && events.isEmpty) return;
      final next = toEntry(record, previous: current);
      if (events.length > 1 ||
          events.any((event) => !matchesPayment(next, event))) {
        throw StateError('充值到账事件与订单不一致');
      }
      for (final event in events) {
        attachPayment(next, event);
        await isar.collection<storage.Entry>().delete(event.rowId);
        removedIds.add(event.rowId);
      }
      if (arrival != null) {
        if (events.any(
              (event) =>
                  event.blockHash != arrival.blockHash ||
                  event.eventIndex != arrival.eventIndex,
            ) ||
            next.confirmedAt != null &&
                (next.blockHash != arrival.blockHash ||
                    next.eventIndex != arrival.eventIndex)) {
          throw StateError('原到账事件不能替换');
        }
        attachPayment(next, arrival);
      }
      await isar.collection<storage.Entry>().put(next);
      changed = next;
    });
    final row = changed;
    if (row != null) publish(row, removedIds: removedIds);
  }

  /// 保存本机独立验款结果，进入到账查询。 / Save the independent local payment proof.
  Future<TopupRecord> markPaid(TopupRecord submitted, TopupProof proof) async {
    if (submitted.receipt == null ||
        submitted.progress != TopupProgress.pending ||
        submitted.failureCode != null ||
        submitted.wire == null ||
        submitted.txid == null ||
        (!proof.matches(submitted.payment, proof.payer, submitted.txid!) ||
            proof.binding != submitted.binding ||
            submitted.payer != null && submitted.payer != proof.payer)) {
      throw StateError('付款证据不属于原订单');
    }
    final paid = submitted.update(
      progress: TopupProgress.paid,
      payer: proof.payer,
      proof: proof,
      checkCount: 0,
      clearCheck: true,
    );
    await save(paid, before: submitted);
    return paid;
  }

  /// HTTPS受理先固化服务公钥；封存结果由SDK纯验签，网络/密码学都在事务外。 / HTTPS acceptance first solidifies the service public key; the sealing result is pure signature verification by SDK, and the network/cryptography is outside the transaction.
  Future<TopupRecord> acceptReceipt(
    TopupRecord before,
    TopupReceipt receipt,
  ) async {
    if (before.txid == null || before.requestAt == null) {
      throw StateError('未提交原单禁止接收发币结果');
    }
    receipt.matches(before.payment, before.txid!);
    final prior = before.receipt;
    if (prior != null &&
        (receipt.publicKey != prior.publicKey ||
            receipt.revision < prior.revision ||
            prior.sealed &&
                !prior.sameResult(receipt) &&
                !receipt.isIssueSuccess(prior))) {
      throw StateError('结果身份或封存原件不可替换');
    }
    final verified = receipt.sealed
        ? await receipt.verify(before.payment, before.txid!)
        : null;
    final first = before.receipt == null;
    final next = before.update(
      receipt: receipt,
      checkCount: first ? 0 : null,
      clearCheck: first,
    );
    await _save(next, before: before, verified: verified);
    return next;
  }

  Future<TopupRecord> confirmArrival(
    TopupRecord before,
    storage.Entry event,
  ) async {
    final receipt = before.receipt;
    final expected = toEntry(before)..txHash = receipt?.gmbTxHash;
    if (!before.isPaid ||
        before.progress != TopupProgress.paid ||
        receipt?.sealed != true ||
        receipt?.state != 'paid' ||
        receipt?.gmbBlockNumber == null ||
        event.blockNumber != receipt!.gmbBlockNumber ||
        event.blockHash == null ||
        event.eventIndex == null ||
        event.confirmedAt == null ||
        !matchesPayment(expected, event)) {
      throw StateError('原单缺少匹配的公民链最终入账事件');
    }
    final next = before.update(
      progress: TopupProgress.completed,
      clearFailure: true,
    );
    await _save(next, before: before, arrival: event);
    return next;
  }

  Future<List<TopupRecord>> all() async {
    final rows = await storage.UserIsar.instance.read(
      (isar) => isar
          .collection<storage.Entry>()
          .filter()
          .entryKindEqualTo('topup')
          .findAll(),
    );
    final records = <TopupRecord>[];
    for (final row in rows) {
      try {
        records.add(fromEntry(row));
      } on Object {
        /* 损坏记录由交易列表展示错误，不能进入资金流程。 / The damage record is displayed by the transaction list and cannot enter the fund process. */
      }
    }
    return records;
  }

  Future<void> delete(storage.Entry snapshot) async {
    final origin = snapshot.serviceOrigin, orderId = snapshot.orderId;
    if (snapshot.entryKind != 'topup' || origin == null || orderId == null) {
      throw const FormatException('充值删除目标不完整');
    }
    final key = '$origin|${validateOrderId(orderId)}';
    Isar? database;
    await storage.UserIsar.instance.writeTxn((isar) async {
      database = isar;
      final current = await isar.collection<storage.Entry>().get(
        snapshot.rowId,
      );
      if (current == null) return;
      if (current.orderId != snapshot.orderId ||
          current.serviceOrigin != snapshot.serviceOrigin ||
          current.accountId != snapshot.accountId) {
        throw StateError('充值删除目标已变化');
      }
      await isar.collection<storage.Entry>().delete(current.rowId);
    });
    _deletedIn(database!).add(key);
    _changes.add(
      TopupChange(snapshot.accountId, null, snapshot.rowId, origin, orderId),
    );
  }
}

/// 事务成功后交付同一行快照；页面直接更新内存，不为订单变化重新读库。 / After the transaction is successful, the same line snapshot is delivered; the page directly updates the memory and does not re-read the library for order changes.
class TopupChange {
  const TopupChange(
    this.accountId,
    this.record,
    this.rowId,
    this.origin,
    this.orderId, [
    this.removedIds = const [],
  ]);
  final String accountId, origin, orderId;
  final storage.Entry? record;
  final int rowId;
  final List<int> removedIds;
  List<storage.Entry> apply(List<storage.Entry> current, {required int limit}) {
    final result = current
        .where(
          (entry) => entry.rowId != rowId && !removedIds.contains(entry.rowId),
        )
        .toList();
    final next = record;
    if (next != null) result.add(next);
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result.take(limit).toList();
  }
}
