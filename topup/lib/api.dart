// 充值接口、订单查询及付款事实校验。 / Recharge interface, order inquiry and payment fact verification.

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:citizen_system/http.dart';
import 'package:citizen_storage/user.dart' show Entry;
import 'package:citizen_system/log.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/store.dart';

// 访问固定付款网络及发币服务，核验单轮链事实和签名通知。 / Access the fixed payment network and coin issuance service to verify the single-wheel chain facts and signature notifications.

class TopupApiException implements Exception {
  const TopupApiException(this.message, {this.rejected = false});
  final String message;
  final bool rejected;
  @override
  String toString() => message;
}

/// 付款链与发币服务分离。这里没有付款前配置、预建单或公民链读取接口。 / The payment chain is separated from the coin issuance service. There is no pre-payment configuration, pre-built order or CitizenChain reading interface here.
class TopupApi {
  TopupApi({
    String baseUrl = CitizenServeApiConfig.production,
    http.Client? httpClient,
  }) : baseUrl = CitizenServeApiConfig.normalize(baseUrl),
       _http = HttpsOnlyClient(httpClient ?? http.Client());
  final String baseUrl;
  final http.Client _http;
  void close() => _http.close();

  /// 单轮只访问所选付款网络；未验真不能标为已支付，30轮调度归App。 / Only access the selected payment network for a single round; it cannot be marked as paid without verification, and the 30 rounds of scheduling belong to the App.
  Future<TopupProof> verifyPayment(
    TopupRecord record, {
    bool Function()? isActive,
    int? now,
  }) async {
    if (record.progress != TopupProgress.pending ||
        record.txid == null ||
        record.terminal) {
      throw StateError('只有钱包已提交的原付款可以验款');
    }
    record.payment.validateCatalog(TopupConfig.local());
    Future<Object?> rpc(String method, List<Object?> params) async {
      if (isActive != null && !isActive()) throw const TopupDeletedException();
      final result = await paymentRpc(record.payment.network, method, params);
      if (isActive != null && !isActive()) throw const TopupDeletedException();
      return result;
    }

    final payment = record.payment;
    final proof = await verifyErc20Payment(
      payment,
      record.payer,
      record.txid!,
      rpc,
      binding: record.binding,
      now: now,
    );
    if (!proof.matches(payment, proof.payer, record.txid!) ||
        record.payer != null && record.payer != proof.payer) {
      throw const FormatException('付款证据不属于原充值订单');
    }
    return proof;
  }

  /// 生产调用只接受固定网络/闭集方法，不接收网页给出的URL。 / Production calls only accept fixed network/closed set methods, and do not receive the URL given by the web page.
  Future<Object?> paymentRpc(
    TopupNetwork network,
    String method,
    List<Object?> params,
  ) async {
    const allowed = {
      'eth_chainId',
      'eth_getTransactionReceipt',
      'eth_getTransactionByHash',
      'eth_getBlockByNumber',
      'eth_getLogs',
    };
    if (!allowed.contains(method)) throw const FormatException('未允许的付款节点请求');
    final endpoint = TopupRpcConfig.endpoint(network);
    final response = await _http
        .post(
          Uri.parse(endpoint),
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': method,
            'params': params,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 || response.bodyBytes.length > 1024 * 1024) {
      throw const TopupApiException('付款网络未返回可核实结果');
    }
    final value = jsonDecode(response.body);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('付款网络返回结构无效');
    }
    if (value['jsonrpc'] != '2.0' ||
        value['id'] != 1 ||
        value.containsKey('error') ||
        !value.containsKey('result')) {
      throw const TopupApiException('付款网络暂未返回可核实结果');
    }
    return value['result'];
  }

  /// 日志只用来找候选，完整交易输入才决定是否属于原单。
  Future<({String hash, String payer})?> findPayment(
    TopupRecord record, {
    required bool Function() isActive,
  }) async {
    final payment = record.payment, network = record.payment.network;
    payment.validateCatalog(TopupConfig.local());
    final expected = erc20Transaction(payment, record.binding);
    if (record.wire != jsonEncode(expected)) {
      throw const FormatException('冻结付款与原单不一致');
    }

    Future<Object?> rpc(String method, List<Object?> params) async {
      if (!isActive()) throw const TopupDeletedException();
      return paymentRpc(network, method, params);
    }

    String quantity(int number) => '0x${number.toRadixString(16)}';
    int number(Object? value) {
      final parsed = value is String && _evmQuantity.hasMatch(value)
          ? int.tryParse(value.substring(2), radix: 16)
          : null;
      if (parsed == null || parsed < 0 || parsed > 9007199254740991) {
        throw const FormatException('以太坊区块数量无效');
      }
      return parsed;
    }

    Future<({int height, int time, String hash})> block(String tag) async {
      final result = await rpc('eth_getBlockByNumber', [tag, false]);
      if (result is! Map ||
          result['hash'] is! String ||
          !network.transaction(result['hash'] as String) ||
          tag != 'latest' && result['number'] != tag) {
        throw const FormatException('以太坊区块定位无效');
      }
      return (
        height: number(result['number']),
        time: number(result['timestamp']),
        hash: result['hash'] as String,
      );
    }

    if (await rpc('eth_chainId', []) != expected['chainId']) {
      throw const FormatException('付款网络不一致');
    }
    final head = await block('latest'), created = payment.createdAt ~/ 1000;
    if (head.time < created) return null;
    var first = 0, last = head.height;
    // 近期订单从链头向后夹定创建区块，减少逐次查询的延迟。
    for (var distance = 1; last > 0; distance *= 2) {
      final previous = (head.height - distance).clamp(0, last - 1);
      if ((await block(quantity(previous))).time < created) {
        first = previous + 1;
        break;
      }
      last = previous;
    }
    while (first < last) {
      final middle = (first + last) ~/ 2;
      if ((await block(quantity(middle))).time < created) {
        first = middle + 1;
      } else {
        last = middle;
      }
    }

    const transfer =
        '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
    String topic(String address) =>
        '0x${address.substring(2).padLeft(64, '0')}';
    final receiver = topic(payment.recvAddress);
    final sender = record.payer == null ? null : topic(record.payer!);
    final amount =
        '0x${BigInt.parse(payment.payAmount).toRadixString(16).padLeft(64, '0')}';
    final checked = <(String, String)>{};
    ({String hash, String payer})? match;
    const batch = 2000;
    for (var from = first; from <= head.height; from += batch) {
      final to = (from + batch - 1).clamp(from, head.height);
      final logs = await rpc('eth_getLogs', [
        {
          'fromBlock': quantity(from),
          'toBlock': quantity(to),
          'address': payment.asset,
          'topics': [transfer, sender, receiver],
        },
      ]);
      if (logs is! List) throw const FormatException('转账日志无效');
      for (final log in logs) {
        if (log is! Map) throw const FormatException('转账日志无效');
        if (log['data'] != amount) continue;
        final topics = log['topics'], hash = log['transactionHash'];
        final height = number(log['blockNumber']);
        final blockHash = log['blockHash'];
        if (log['removed'] != false ||
            log['address'] != payment.asset ||
            topics is! List ||
            topics.length != 3 ||
            topics[0] != transfer ||
            topics[1] is! String ||
            !_evmAddressTopic.hasMatch(topics[1] as String) ||
            topics[2] != receiver ||
            height < from ||
            height > to ||
            hash is! String ||
            !network.transaction(hash) ||
            blockHash is! String ||
            !network.transaction(blockHash)) {
          throw const FormatException('转账日志定位不一致');
        }
        if (sender != null && topics[1] != sender) continue;
        if (!checked.add((hash, topics[1] as String))) continue;
        final tx = await rpc('eth_getTransactionByHash', [hash]);
        if (tx is! Map ||
            tx['hash'] != hash ||
            tx['blockNumber'] != log['blockNumber'] ||
            tx['blockHash'] != blockHash ||
            number(tx['transactionIndex']) != number(log['transactionIndex'])) {
          throw const FormatException('转账与交易定位不一致');
        }
        final payer = _matchingPayer(record, hash, tx, expected);
        if (payer == null || topics[1] != topic(payer)) continue;
        if (match != null) return null;
        match = (hash: hash, payer: payer);
      }
    }
    // 区块重组或未完整读到任一批次时，不能依据部分结果落盘。
    return match != null &&
            (await block(quantity(head.height))).hash == head.hash
        ? match
        : null;
  }

  static final _evmQuantity = RegExp(r'^0x(?:0|[1-9a-f][0-9a-f]*)$');
  static final _evmAddressTopic = RegExp(r'^0x0{24}[0-9a-f]{40}$');

  String? _matchingPayer(
    TopupRecord record,
    String hash,
    Object? value,
    Map<String, Object> expected,
  ) {
    if (value is! Map ||
        value['hash'] != hash ||
        value['to'] is! String ||
        (value['to'] as String).toLowerCase() != expected['to'] ||
        value['input'] is! String ||
        (value['input'] as String).toLowerCase() != expected['data'] ||
        value['chainId'] != null && value['chainId'] != expected['chainId'] ||
        value['value'] != '0x0' ||
        value['from'] is! String) {
      return null;
    }
    final payer = record.payment.network.address(value['from'] as String);
    return payer != '0x${'0' * 40}' &&
            (record.payer == null || record.payer == payer)
        ? payer
        : null;
  }

  // 钱包回执缺付款地址时，仍可按已经落盘的哈希查同一笔交易。
  Future<String> _originalPayer(TopupRecord record, String hash) async {
    final value = await paymentRpc(
      record.payment.network,
      'eth_getTransactionByHash',
      [hash],
    );
    return _matchingPayer(
          record,
          hash,
          value,
          erc20Transaction(record.payment, record.binding),
        ) ??
        (throw const FormatException('交易不属于原充值订单'));
  }

  /// 幂等上报只消费已持久化的原付款定位。 / Report only a persisted original payment.
  Future<TopupReceipt> requestIssuance(
    TopupRecord record, {
    Map<String, Object?>? notify,
  }) {
    if (record.origin != Uri.parse(baseUrl).origin || record.receipt != null) {
      throw StateError('只能向原服务报告尚未受理的原单');
    }
    return _sendReceipt('confirm', record.request(notify: notify), record);
  }

  Future<TopupReceipt> recover(
    TopupRecord record, {
    bool acknowledge = false,
    Map<String, Object?>? notify,
  }) {
    if (record.receipt == null ||
        record.requestAt == null ||
        record.origin != Uri.parse(baseUrl).origin) {
      throw StateError('禁止查询尚未受理的原单');
    }
    if (acknowledge && record.receipt?.sealed != true) {
      throw StateError('结果落库前禁止ACK');
    }
    return _sendReceipt('status', {
      'order_id': record.payment.orderId,
      'recovery_token': record.recoveryToken,
      'ack_rev': acknowledge ? record.receipt!.revision : null,
      'notify': notify,
    }, record);
  }

  Future<TopupReceipt> _sendReceipt(
    String path,
    Map<String, Object?> body,
    TopupRecord record,
  ) async {
    final response = await _http
        .post(
          Uri.parse('$baseUrl/topup/$path'),
          headers: const {'content-type': 'application/json; charset=utf-8'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    if (response.bodyBytes.length > 65536) {
      throw const TopupApiException('发币服务响应过大，原付款保留');
    }
    final code = response.statusCode;
    if (code < 200 || code >= 300) {
      throw TopupApiException(
        '发币请求未确认，原单保留',
        rejected: code >= 400 && code < 500 && code != 408 && code != 429,
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['is_ok'] != true ||
        data['order_id'] != record.payment.orderId ||
        data['payment_txid'] != record.txid) {
      throw const TopupApiException('发币请求未确认，原单保留');
    }
    final retryAfter = response.headers.entries
        .where((header) => header.key.toLowerCase() == 'retry-after')
        .firstOrNull;
    final seconds = int.tryParse(retryAfter?.value ?? '');
    final receipt = TopupReceipt.fromJson(
      data,
      retryAfter: seconds != null && seconds > 0 && seconds <= 300
          ? Duration(seconds: seconds)
          : null,
    );
    receipt.matches(record.payment, record.txid!);
    // 只确认请求受理；不得由普通HTTP回执宣称公民币到账。 / Only confirm the acceptance of the request; ordinary HTTP receipts cannot declare the arrival of citizen coins.
    return receipt;
  }
}

/// 受理、付款链验款、公民链到账各自持久化退避轮次。 / Persist the retry schedule of each stage.
class TopupUpdates {
  TopupUpdates({
    TopupApi? api,
    Future<Entry?> Function(String account, String hash, int block)?
    readArrival,
    TopupStore? store,
    int Function()? now,
    Timer Function(Duration, void Function())? timer,
  }) : api = api ?? TopupApi(),
       store = store ?? TopupStore.shared,
       _readArrival = readArrival,
       _now = now ?? (() => DateTime.now().millisecondsSinceEpoch),
       _timer = timer ?? ((delay, callback) => Timer(delay, callback));
  static const limit = 30;
  static int delay(int count) => count == 1
      ? 15000
      : count == 2
      ? 30000
      : 60000;
  final TopupApi api;
  final TopupStore store;
  final Future<Entry?> Function(String account, String hash, int block)?
  _readArrival;
  final int Function() _now;
  final Timer Function(Duration, void Function()) _timer;
  final _timers = <String, Timer>{};
  final _checks = <String, Future<void>>{};
  final _records = <String, TopupRecord>{};
  final _deleted = <String>{}, _recovering = <String>{};
  final _acks = <String, Future<void>>{};
  StreamSubscription<TopupChange>? _changes;
  Future<void> _tail = Future<void>.value();
  Future<void>? _loading, _restoring;
  bool _loaded = false, _active = true;
  bool _foreground = true, _online = true;
  BigInt? _finalizedHeight;
  Map<String, Object?>? notify;

  bool get _canSchedule => _active && _foreground && _online;

  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _availabilityChanged();
  }

  void setOnline(bool online) {
    if (_online == online) return;
    _online = online;
    _availabilityChanged();
  }

  void _availabilityChanged() {
    if (!_canSchedule) {
      _cancelTimers();
    } else if (_loaded) {
      _restoreSchedule();
    } else {
      unawaited(resume());
    }
  }

  void _cancelTimers() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }

  void onFinalized(BigInt height) {
    final previous = _finalizedHeight;
    if (previous != null && height <= previous) return;
    _finalizedHeight = height;
    if (!_canSchedule || _readArrival == null) return;
    for (final record in _records.values) {
      final block = record.receipt?.gmbBlockNumber;
      if (record.nextCheck != TopupCheck.arrival || block == null) continue;
      final arrivalHeight = BigInt.from(block);
      if (arrivalHeight <= height &&
          (previous == null || arrivalHeight > previous)) {
        _startCheck(record.key);
      }
    }
  }

  bool _waitingForFinality(TopupRecord record) {
    final height = _finalizedHeight;
    final block = record.receipt?.gmbBlockNumber;
    return record.nextCheck == TopupCheck.arrival &&
        _readArrival != null &&
        height != null &&
        block != null &&
        BigInt.from(block) > height;
  }

  void start() {
    _changes ??= TopupStore.changes.listen((change) {
      final key = '${change.origin}|${change.orderId}';
      if (change.record == null) {
        _records.remove(key);
        _deleted.add(key);
        _timers.remove(key)?.cancel();
        return;
      }
      try {
        final record = TopupStore.fromEntry(change.record!);
        _records[key] = record;
        if (record.nextCheck == null) _timers.remove(key)?.cancel();
      } on Object {
        _records.remove(key);
      }
    });
  }

  Future<void> _load() => _loaded
      ? Future<void>.value()
      : _loading ??= () async {
          start();
          for (final record in await store.all()) {
            if (_active && !_deleted.contains(record.key)) {
              _records.putIfAbsent(record.key, () => record);
            }
          }
          _loaded = true;
        }().whenComplete(() => _loading = null);
  Future<void> _queue(
    Future<void> Function() operation, {
    bool propagate = false,
  }) {
    final next = _tail.then((_) async {
      if (_active) {
        await operation();
      }
    });
    _tail = next.catchError((Object _) {
      AppLog.d('topup_result_unavailable');
    });
    return propagate ? next : _tail;
  }

  /// 立即调度已落库订单，返回本次已启动检查的完成信号。
  Future<void> track(TopupRecord record) async {
    start();
    if (_deleted.contains(record.key)) {
      return;
    }
    _records.putIfAbsent(record.key, () => record);
    _schedule(_records[record.key]!);
    await _checks[record.key];
  }

  /// 钱包回执与链上找回的哈希共用一次原单写入，并共用已启动的受理请求。
  Future<({TopupRecord record, Future<void> attempt})> savePayment(
    TopupRecord original,
    String hash,
    String? payer, {
    TopupStore? paymentStore,
  }) async {
    start();
    final key = original.key;
    ({TopupRecord record, Future<void> attempt})? saved;
    await _queue(() async {
      if (_deleted.contains(key)) throw const TopupDeletedException();
      final current = _records[key] ?? original;
      if (current.payer != null && payer != null && current.payer != payer) {
        throw const FormatException('原付款已变化');
      }
      if (current.txid == hash) {
        saved = (
          record: current,
          attempt: _checks[key] ?? Future<void>.value(),
        );
        return;
      }
      if (current.txid != null || current.terminal || current.wire == null) {
        throw const FormatException('原付款已变化');
      }
      final located = current.update(
        txid: hash,
        payer: payer,
        clearFailure: true,
      );
      await (paymentStore ?? store).save(located, before: current);
      saved = (record: located, attempt: track(located));
    }, propagate: true);
    return saved ?? (throw StateError('原付款已结束'));
  }

  /// 只在链上找到唯一匹配后保存哈希，后续按原单独立验款。
  Future<void> recoverPayment(TopupRecord original) async {
    try {
      await _load();
    } on Object {
      AppLog.d('topup_restore_unavailable');
      return;
    }
    final key = original.key, record = _records[original.key] ?? original;
    bool active() => _active && !_deleted.contains(key);
    if (!active() ||
        record.txid != null ||
        record.terminal ||
        record.wire == null ||
        !_recovering.add(key)) {
      return;
    }
    try {
      final match = await api.findPayment(record, isActive: active);
      if (match != null && active()) {
        await savePayment(record, match.hash, match.payer);
      }
    } on Object {
      AppLog.d('topup_restore_unavailable');
    } finally {
      _recovering.remove(key);
    }
  }

  void _schedule(TopupRecord record) {
    final key = record.key;
    _timers.remove(key)?.cancel();
    final phase = record.nextCheck;
    if (!_canSchedule ||
        _deleted.contains(key) ||
        _checks.containsKey(key) ||
        phase == null ||
        record.failureCode == 'arrival_unresolved' ||
        _waitingForFinality(record)) {
      return;
    }
    if (record.checkCount >= limit) {
      unawaited(_endRound(key, phase, stop: true));
      return;
    }
    final wait = (record.checkAt ?? _now()) - _now();
    if (wait > 0) {
      _timers[key] = _timer(Duration(milliseconds: wait), () {
        _timers.remove(key);
        _startCheck(key);
      });
    } else {
      _startCheck(key);
    }
  }

  void _startCheck(String key) {
    final record = _records[key];
    if (!_canSchedule ||
        record == null ||
        _checks.containsKey(key) ||
        _waitingForFinality(record)) {
      return;
    }
    _timers.remove(key)?.cancel();
    _checks[key] = _runCheck(key).then<void>((_) {
      _checks.remove(key);
      final current = _records[key];
      if (current != null) _schedule(current);
    });
  }

  Future<void> _runCheck(String key) async {
    TopupRecord? started;
    TopupCheck? phase;
    await _queue(() async {
      final current = _records[key];
      phase = current?.nextCheck;
      if (!_canSchedule ||
          current == null ||
          phase == null ||
          current.checkCount >= limit ||
          current.failureCode == 'arrival_unresolved' ||
          _waitingForFinality(current)) {
        return;
      }
      final count = current.checkCount + 1;
      final now = _now();
      final next = current.update(
        requestAt:
            current.requestAt ??
            (now < current.payment.createdAt ? current.payment.createdAt : now),
        checkCount: count,
        checkAt: now + delay(count),
      );
      await store.save(next, before: current);
      _records[key] = started = next;
    });
    final record = started;
    final stage = phase;
    if (record == null || stage == null) return;
    var stop = false;
    Duration? retryAfter;
    try {
      switch (stage) {
        case TopupCheck.acceptance:
          var submitted = record;
          if (submitted.payer == null) {
            final payer = await api._originalPayer(submitted, submitted.txid!);
            await _queue(() async {
              final current = _records[key];
              if (current == null || current.nextCheck != stage) return;
              final next = current.update(payer: payer);
              await store.save(next, before: current);
              _records[key] = submitted = next;
            });
          }
          if (!_active || _deleted.contains(key)) return;
          await _accept(
            key,
            await api.requestIssuance(submitted, notify: notify),
          );
        case TopupCheck.payment:
          final proof = await api.verifyPayment(
            record,
            isActive: () => _active && !_deleted.contains(key),
          );
          await _queue(() async {
            final current = _records[key];
            if (current == null || current.nextCheck != stage) return;
            _records[key] = await store.markPaid(current, proof);
          });
        case TopupCheck.arrival:
          retryAfter = await _checkArrival(key, record);
      }
    } on TopupApiException catch (error) {
      stop = stage == TopupCheck.acceptance && error.rejected;
    } on Object {
      AppLog.d('topup_check_unavailable');
    }
    await _endRound(key, stage, stop: stop, retryAfter: retryAfter);
    _ack(key);
  }

  Future<void> _endRound(
    String key,
    TopupCheck phase, {
    required bool stop,
    Duration? retryAfter,
  }) =>
      _queue(() async {
        final current = _records[key];
        if (current == null ||
            current.nextCheck != phase ||
            current.failureCode == 'arrival_unresolved') {
          return;
        }
        final localDelay = delay(current.checkCount);
        final serverDelay = retryAfter?.inMilliseconds ?? 0;
        final next = stop || current.checkCount >= limit
            ? current.update(
                failureCode: switch (phase) {
                  TopupCheck.acceptance => 'issuance_request_unresolved',
                  TopupCheck.payment => 'payment_failed',
                  TopupCheck.arrival => 'arrival_unresolved',
                },
              )
            : current.update(
                checkAt:
                    _now() + (serverDelay > localDelay ? serverDelay : localDelay),
              );
        await store.save(next, before: current);
        _records[key] = next;
      });

  Future<Duration?> _checkArrival(String key, TopupRecord record) async {
    Duration? retryAfter;
    if (record.receipt?.gmbBlockNumber == null) {
      final receipt = await api.recover(record, notify: notify);
      retryAfter = receipt.retryAfter;
      await _accept(key, receipt);
    }
    final current = _records[key];
    final read = _readArrival;
    if (!_active ||
        current == null ||
        !current.isPaid ||
        read == null ||
        current.progress == TopupProgress.completed ||
        _waitingForFinality(current)) {
      return retryAfter;
    }
    final receipt = current.receipt;
    final block = receipt?.gmbBlockNumber;
    final hash = receipt?.gmbTxHash;
    if (receipt?.sealed != true ||
        receipt?.state != 'paid' ||
        block == null ||
        hash == null) {
      return retryAfter;
    }
    final event = await read(current.payment.accountId, hash, block);
    if (event == null) return retryAfter;
    await _queue(() async {
      final latest = _records[key];
      if (latest == null || latest.progress == TopupProgress.completed) return;
      _records[key] = await store.confirmArrival(latest, event);
    });
    return null;
  }

  Future<void> _accept(String key, TopupReceipt receipt) =>
      _queue(() => _saveReceipt(key, receipt));

  Future<void> _saveReceipt(String key, TopupReceipt receipt) async {
    final current = _records[key];
    if (current == null || _deleted.contains(key)) return;
    final prior = current.receipt;
    if (prior != null &&
        (receipt.revision < prior.revision ||
            prior.sealed &&
                !prior.sameResult(receipt) &&
                !receipt.isIssueSuccess(prior) ||
            prior.acknowledged &&
                prior.sameResult(receipt) &&
                !receipt.acknowledged)) {
      return;
    }
    _records[key] = await store.acceptReceipt(current, receipt);
  }

  Future<bool> receive(Map<String, dynamic> payload) async {
    if (payload['kind'] != 'topup_result') return false;
    await _queue(() async {
      await _load();
      final result = payload['result'];
      if (result is! Map) return;
      final key = '${result['service_origin']}|${result['order_id']}';
      final prior = _records[key]?.receipt;
      if (prior == null) return;
      await _saveReceipt(key, TopupReceipt.notification(payload, prior));
      final current = _records[key];
      if (current != null) {
        if (current.failureCode == 'arrival_unresolved' &&
            current.receipt?.isIssueSuccess(prior) == true) {
          unawaited(refreshIssue(current));
        } else if (current.nextCheck == TopupCheck.arrival &&
            current.receipt?.sealed == true &&
            !current.receipt!.sameResult(prior)) {
          _startCheck(key);
        } else {
          _schedule(current);
        }
      }
      _ack(key);
    });
    return true;
  }

  void _ack(String key) {
    final record = _records[key];
    if (!_canSchedule ||
        record == null ||
        !record.isPaid ||
        record.receipt?.sealed != true ||
        record.receipt?.acknowledged == true ||
        _acks.containsKey(key)) {
      return;
    }
    _acks[key] =
        () async {
          try {
            final receipt = await api.recover(
              record,
              acknowledge: true,
              notify: notify,
            );
            if (receipt.acknowledged) await _accept(key, receipt);
          } on Object {
            AppLog.d('topup_restore_unavailable');
          }
        }().whenComplete(() {
          _acks.remove(key);
        });
  }

  /// 手动补发完成后，打开原单可核对同一笔到账，不重置后台轮次。
  Future<void> refreshIssue(TopupRecord record) async {
    if (!record.isPaid ||
        record.progress == TopupProgress.completed ||
        record.receipt?.canReceiveIssue != true && record.checkCount < limit) {
      return;
    }
    try {
      await _load();
      await _checkArrival(record.key, _records[record.key] ?? record);
      _ack(record.key);
    } on Object {
      AppLog.d('topup_restore_unavailable');
    }
  }

  void _restoreSchedule() {
    if (!_canSchedule) return;
    for (final record in _records.values.toList()) {
      _schedule(record);
      _ack(record.key);
    }
  }

  Future<void> resume() => _restoring ??=
      () async {
            await _load();
            _restoreSchedule();
            await Future.wait([..._checks.values, ..._acks.values]);
            await _tail;
          }()
          .catchError((Object _) {
            AppLog.d('topup_restore_unavailable');
          })
          .whenComplete(() => _restoring = null);

  Future<void> settle() async {
    do {
      await Future.wait([..._checks.values, ..._acks.values]);
      await _tail;
    } while (_checks.isNotEmpty || _acks.isNotEmpty);
  }

  Future<void> close() async {
    _active = false;
    _cancelTimers();
    api.close();
    await _changes?.cancel();
    await Future.wait([..._checks.values, ..._acks.values]);
    await _tail;
  }
}
