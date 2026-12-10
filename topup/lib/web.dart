// 钱包连接页面、桥接及链接校验。 / Wallet connection page, bridge and link verification.

library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/store.dart';

// 装配随包付款文档和受限桥接，隔离导航及跨文档调用。 / Assemble package payment documents and restricted bridging, isolated navigation and cross-document calls.

/// 文档在本地组装，脚本取自随包资产；HTTPS 基址只设置来源。 / The document is assembled locally with the packaged script; the HTTPS base URL only establishes its origin.
/// 随机标记只留在当前文档内；相同域名的其它网页不能取得桥接权限。 / Random tags only remain in the current document; other web pages with the same domain name cannot obtain bridging permissions.
class TopupDocument {
  TopupDocument(List<int> script, String nonce)
    : _nonce = nonce,
      html = _render(script, nonce);

  static const baseUrl = 'https://www.crcfrcn.com/';
  final String html;
  final String _nonce;
  String? _url;
  bool _loaded = false, _scriptReady = false, _invalid = false;
  bool get canBegin => !_invalid && _loaded && _scriptReady && !started;
  void loaded(String url) {
    if (mayNavigate(url, mainFrame: true)) _loaded = true;
  }

  void ready(Map<String, dynamic> value) {
    if (ownsReady(value) && value['ready'] == true) _scriptReady = true;
  }

  bool get started => _url != null;

  static String _render(List<int> script, String nonce) {
    if (!RegExp(r'^[A-Za-z0-9+/]{22,}={0,2}$').hasMatch(nonce) ||
        script.isEmpty) {
      throw const FormatException('连接页面资源无效');
    }
    final encoded = base64Encode(script);
    return '''
<!doctype html>
<html lang="zh-CN" data-topup-document="$nonce">
<head>
<meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-$nonce'; connect-src https: wss:; img-src https: data:; base-uri 'none'; form-action 'none'">
</head>
<body>
<script nonce="$nonce" src="data:application/javascript;base64,$encoded"></script>
<script nonce="$nonce">
window.TopupBridge.postMessage(JSON.stringify({kind:'document_ready',nonce:document.documentElement.getAttribute('data-topup-document'),ready:typeof window.CitizenTopup?.start==='function'}));
</script>
</body>
</html>
''';
  }

  String get markerCheck =>
      'window === window.top && '
      'document.documentElement.getAttribute("data-topup-document") === ${jsonEncode(_nonce)}';
  String get check =>
      '($markerCheck) && window.origin === ${jsonEncode(Uri.parse(baseUrl).origin)} && '
      'typeof window.CitizenTopup?.start === "function"';

  // 初次装配仍须完整JS验真；绑定后禁止主框架导航和子框架，重载立即失效。 / The first assembly still requires complete JS verification; after binding, the main frame navigation and subframe are prohibited, and the overload will be invalidated immediately.
  bool mayNavigate(String url, {required bool mainFrame}) =>
      !_invalid &&
      mainFrame &&
      !started &&
      (url == baseUrl || url == 'about:blank');

  void navigating() {
    if (started) _invalid = true;
  }

  bool begin(String beforeUrl, String? currentUrl, Object proof) {
    if (!canBegin ||
        beforeUrl != currentUrl ||
        proof != true ||
        !mayNavigate(beforeUrl, mainFrame: true)) {
      return false;
    }
    _url = currentUrl;
    return true;
  }

  // 回执使用已验真的本地文档绑定与原生URL；不等后台WebView再执行JS证明。 / The receipt uses the verified local document to bind to the native URL; do not wait for the background WebView to execute the JS certificate.
  bool accepts(String? currentUrl) =>
      !_invalid && started && currentUrl == _url;

  bool ownsReady(Map<String, dynamic> value) =>
      value.length == 3 &&
      value['kind'] == 'document_ready' &&
      value['nonce'] == _nonce &&
      value['ready'] is bool;
}

/// App根层复用连接；付款只接收已经签名保存的真实订单。 / App root layer reuse connection; payment only receives real orders that have been signed and saved.
class TopupWalletSession extends ChangeNotifier {
  Future<TopupRecord?> Function(TopupRecord, TopupStore, bool Function())? _pay;
  void Function(String)? _leave;
  final _attached = Completer<void>();
  bool _closed = false, _started = false;
  bool get started => _started;
  void prepare() {
    if (!_closed && !_started) {
      _started = true;
      notifyListeners();
    }
  }

  Future<TopupRecord?> pay(
    TopupRecord record,
    TopupStore store, {
    bool Function()? presenting,
  }) async {
    if (_closed) throw StateError('付款通信已关闭');
    prepare();
    await _attached.future;
    if (_closed) throw StateError('本次付款已结束');
    return _pay!(record, store, presenting ?? () => true);
  }

  void leave(String orderId) => _leave?.call(orderId);
  void close() {
    _closed = true;
    if (!_attached.isCompleted) _attached.complete();
  }
}

// 记录、完成回执和界面归属均按签后真实order_id隔离。 / The record, completion receipt and interface attribution are all isolated according to the real order_id after signing.
class _Payment {
  _Payment(TopupRecord original, this.store, this.presenting)
    : record = original,
      orderId = original.payment.orderId;

  final String orderId;
  TopupRecord? record;
  final TopupStore store;
  final bool Function() presenting;
  final completion = Completer<TopupRecord?>();
  bool dispatched = false, stopped = false, executionRequested = false;
  DateTime? deadline;
  Timer? timer;
  Future<void>? expiry;
  final launches = <String, Future<WalletLinkResult>>{};
}

class TopupWebviewPage extends StatefulWidget {
  const TopupWebviewPage({super.key, required this.session});
  final TopupWalletSession session;
  @override
  State<TopupWebviewPage> createState() => _TopupWebviewPageState();
}

class _TopupWebviewPageState extends State<TopupWebviewPage>
    with WidgetsBindingObserver {
  late final WebViewController _controller;
  late final WalletLinkDispatcher _links;
  final _session = List.generate(
    16,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final _payments = <String, _Payment>{};
  final _seen = <int>{};
  final _ready = Completer<void>();
  static const _storage = MethodChannel('citizenapp/metamask');
  TopupDocument? _document;
  String? _error;
  bool _closed = false;
  bool get _active => mounted && !_closed && !widget.session._closed;
  StreamSubscription<TopupChange>? _recordChanges;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLog.topupReadiness('loading');
    widget.session._pay = _pay;
    widget.session._leave = _leave;
    if (!widget.session._attached.isCompleted) {
      widget.session._attached.complete();
    }
    _recordChanges = TopupStore.changes.listen((change) {
      final payment = _payments[change.orderId],
          record = _payments[change.orderId]?.record;
      if (payment == null ||
          record == null ||
          change.accountId != record.payment.accountId ||
          change.origin != record.origin) {
        return;
      }
      if (change.record != null) {
        payment.record = TopupStore.fromEntry(change.record!);
      } else {
        payment.timer?.cancel();
        payment.record = null;
        payment.stopped = true;
        _releaseExecution(payment);
        if (!payment.completion.isCompleted) payment.completion.complete(null);
        _cancel(change.orderId);
      }
    });
    _links = WalletLinkDispatcher(
      launcher: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
    );
    _controller = WebViewController();
    unawaited(_loadDocument());
  }

  void _cancel(String orderId) {
    final doc = _document;
    if (doc != null && doc.started) {
      unawaited(
        _controller
            .runJavaScript(
              'if (${doc.check}) CitizenTopup.cancel(${jsonEncode(orderId)})',
            )
            .catchError((Object _) {}),
      );
    }
  }

  void _leave(String orderId) => unawaited(_leavePayment(orderId));

  Future<void> _leavePayment(String orderId) async {
    final payment = _payments[orderId];
    if (payment == null || payment.stopped) return;
    if (payment.dispatched) {
      // 由JS原子裁决是否已交付SDK，避免关闭弹窗与发送交易竞态。 / Let JS atomically decide whether the request has been handed to the SDK, preventing a race between closing the dialog and sending the transaction.
      try {
        final doc = _document!;
        final cancelled = await _controller.runJavaScriptReturningResult(
          '${doc.check} && CitizenTopup.cancelPending(${jsonEncode(orderId)})',
        );
        if (cancelled != true || payment.stopped) return;
      } on Object {
        return;
      }
    }
    payment.stopped = true;
    payment.timer?.cancel();
    _releaseExecution(payment);
    _cancel(orderId);
    final record = payment.record;
    if (record != null && !record.terminal && record.txid == null) {
      unawaited(
        payment.store
            .save(
              record.update(failureCode: 'wallet_view_closed'),
              before: record,
            )
            .catchError((Object _) {}),
      );
    }
    if (!payment.completion.isCompleted) payment.completion.complete(record);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    AppLog.topupPhase('app_active');
    for (final payment in _payments.values) {
      final deadline = payment.deadline;
      if (deadline != null && !DateTime.now().isBefore(deadline)) {
        unawaited(_expire(payment));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closed = true;
    widget.session.close();
    if (!_ready.isCompleted) _ready.complete();
    unawaited(_recordChanges?.cancel());
    final doc = _document;
    if (doc != null && doc.started) {
      unawaited(
        _controller
            .runJavaScript('if (${doc.check}) CitizenTopup.close()')
            .catchError((Object _) {}),
      );
    }
    for (final payment in _payments.values) {
      payment.timer?.cancel();
      _releaseExecution(payment);
      final record = payment.record;
      if (!payment.stopped &&
          record != null &&
          !record.terminal &&
          record.txid == null) {
        unawaited(
          payment.store
              .save(
                record.update(failureCode: 'wallet_view_closed'),
                before: record,
              )
              .catchError((Object _) {}),
        );
      }
      payment.stopped = true;
      if (!payment.completion.isCompleted) payment.completion.complete(record);
    }
    super.dispose();
  }

  Future<void> _loadDocument() async {
    try {
      // 就绪消息可能紧随内存文档执行；必须先等待系统模式、通道及委托实际注册完成。 / The ready message may follow the execution of the memory document; you must wait for the system mode, channel and entrustment to complete the actual registration.
      await _controller.setBackgroundColor(AppTheme.surfaceCard);
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.addJavaScriptChannel(
        'TopupBridge',
        onMessageReceived: (message) {
          // 每条回执独立处理，签名或其他订单的等待不能占用本条消息。 / Each receipt is processed independently, and the waiting for signatures or other orders cannot occupy this message.
          unawaited(
            _message(message).catchError((Object _) {
              AppLog.d('topup_bridge_stopped');
            }),
          );
        },
      );
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => _document?.navigating(),
          onPageFinished: (url) {
            _document?.loaded(url);
            AppLog.topupReadiness('loaded');
            unawaited(_start());
          },
          onNavigationRequest: (r) async {
            if (_document?.mayNavigate(r.url, mainFrame: r.isMainFrame) ==
                true) {
              return NavigationDecision.navigate;
            }
            // 外部主框架网页没有桥接权限，不能因HTTPS域名相同就放行。 / The external main framework web page does not have the bridging permission and cannot be released because the HTTPS domain name is the same.
            return NavigationDecision.prevent;
          },
        ),
      );
      final bytes = await rootBundle.load(
        'packages/citizen_topup/web/metamask.js',
      );
      final nonce = base64Encode(
        List.generate(16, (_) => Random.secure().nextInt(256)),
      );
      if (!_active) return;
      final document = TopupDocument(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        nonce,
      );
      _document = document;
      await _controller.loadHtmlString(
        document.html,
        baseUrl: TopupDocument.baseUrl,
      );
    } on Object {
      if (_active) {
        _error = '付款钱包初始化失败';
        AppLog.topupReadiness('failed');
        if (!_ready.isCompleted) _ready.complete();
      }
    }
  }

  Future<bool> _trusted() async {
    final document = _document;
    if (!_active || document == null || !document.started) return false;
    try {
      final url = await _controller.currentUrl();
      return _active && identical(_document, document) && document.accepts(url);
    } on Object {
      return false;
    }
  }

  Future<void> _start() async {
    final document = _document;
    if (!_active || document == null || !document.canBegin) return;
    try {
      final current = await _controller.currentUrl();
      // 就绪消息只触发检查；准入以真实当前文档及JS证明为准。 / The ready message only triggers the check; access is subject to the real current document and JS certificate.
      if (current == null || !document.mayNavigate(current, mainFrame: true)) {
        return;
      }
      if (await _controller.runJavaScriptReturningResult(
            document.markerCheck,
          ) !=
          true) {
        return;
      }
      final proof = await _controller.runJavaScriptReturningResult(
        document.check,
      );
      if (proof != true) throw const FormatException('连接页面来源或脚本无效');
      if (!_active ||
          !identical(_document, document) ||
          !document.begin(current, await _controller.currentUrl(), proof)) {
        return;
      }
    } on Object {
      if (_active) {
        _error = '付款钱包初始化失败';
        AppLog.topupReadiness('failed');
        if (!_ready.isCompleted) _ready.complete();
      }
      return;
    }
    if (!_active) return;
    if (!_ready.isCompleted) {
      _ready.complete();
      AppLog.topupReadiness('ready');
    }
  }

  Future<void> _expire(_Payment payment) async {
    if (!_active ||
        payment.stopped ||
        payment.expiry != null ||
        payment.completion.isCompleted) {
      return;
    }
    AppLog.topupFailure('submitted', 'other', detail: 'wallet_timeout');
    final expiry = payment.expiry = _failure(payment, 'payment_unverified');
    await expiry;
    _finish(payment);
  }

  Future<TopupRecord?> _pay(
    TopupRecord record,
    TopupStore store,
    bool Function() presenting,
  ) async {
    final id = record.payment.orderId;
    final existing = _payments[id];
    if (existing != null) {
      // 同一实际订单不能被重新付款；其他订单不受它的等待或结果影响。 / The same actual order cannot be repaid; other orders are not affected by its waiting or result.
      if (existing.record?.wire != record.wire ||
          existing.record?.accountSignature != record.accountSignature) {
        throw const FormatException('订单与原签名不一致');
      }
      return existing.completion.future;
    }
    if (record.terminal ||
        record.failureCode != null ||
        record.txid != null ||
        record.wire != jsonEncode(_transaction(record))) {
      throw const FormatException('订单不能再次发起付款');
    }
    final payment = _Payment(record, store, presenting);
    _payments[id] = payment;
    try {
      await _ready.future.timeout(const Duration(seconds: 30));
      if (_error != null) throw StateError(_error!);
      if (!_active || payment.stopped) return payment.record;
      if (!presenting()) {
        _leave(id);
        return payment.record;
      }
      final doc = _document!;
      // 两端使用同一脚本提供的时限，即使 WebView 挂起也按绝对截止时间收束。
      final limit = await _controller.runJavaScriptReturningResult(
        '${doc.check} ? CitizenTopup.walletTimeout : 0',
      );
      if (limit is! num ||
          limit != limit.toInt() ||
          limit <= 0 ||
          limit >= 170000) {
        throw StateError('付款等待时限无效');
      }
      if (!_active || !presenting()) return payment.record;
      final duration = Duration(milliseconds: limit.toInt());
      final deadline = DateTime.now().add(duration);
      payment.deadline = deadline;
      payment.timer = Timer(duration, () => unawaited(_expire(payment)));
      if (Platform.isAndroid) {
        final ready = await _holdExecution(payment);
        if (!_active || payment.stopped) return payment.record;
        if (!presenting()) {
          await _leavePayment(id);
          return payment.record;
        }
        if (!ready) throw StateError('付款组件启动失败');
      }
      if (payment.completion.isCompleted ||
          !DateTime.now().isBefore(deadline)) {
        await _expire(payment);
        return await payment.completion.future;
      }
      final cfg = {
        'session': _session,
        'order_id': id,
        'deadline_ms': deadline.millisecondsSinceEpoch,
        'selection': {
          'token': record.payment.token,
          'network': record.payment.network.wire,
          'package_id': record.payment.packageId,
        },
        'transaction': _transaction(record),
        'networks': {
          for (final network in TopupNetwork.values)
            network.caip2: TopupRpcConfig.endpoint(network),
        },
      };
      // 交付后由根层等待本单回执，不因弹窗离页丢弃在途付款结果。 / After delivery, the root layer will wait for the receipt of this order, and the payment result in transit will not be discarded due to the pop-up window.
      payment.dispatched = true;
      await _controller.runJavaScript(
        'if (${doc.check}) CitizenTopup.start(${jsonEncode(cfg)})',
      );
    } on Object {
      await _failure(payment, 'client_payment_unverified');
      _finish(payment);
    }
    return payment.completion.future;
  }

  Future<void> _reply(int id, {Object? value, String? error}) async {
    final doc = _document;
    if (doc == null) return;
    AppLog.topupPhase('reply_requested');
    try {
      if (!await _trusted()) {
        AppLog.topupPhase('reply_untrusted');
        return;
      }
      await _controller.runJavaScript(
        'if (${doc.check}) CitizenTopup.reply(${jsonEncode(_session)},$id,${jsonEncode({'ok': error == null, 'value': value, 'error': error})})',
      );
      AppLog.topupPhase('reply_completed');
    } on Object {
      // JS确认不可用不能撤销已经落库的广播事实。 / Unavailable JS confirmation cannot undo a broadcast fact that has already been persisted.
      AppLog.d('topup_reply_unavailable');
    }
  }

  Future<void> _failure(_Payment payment, String code) async {
    final record = payment.record;
    // 已知广播哈希交由付款链验款裁决，界面/通信错误不能覆盖这一事实。 / It is known that the broadcast hash is submitted to the payment chain for verification and adjudication, and the fact that the interface/communication error cannot be covered.
    if (record == null || record.terminal || record.txid != null) return;
    final next = record.update(failureCode: code);
    try {
      await payment.store.save(next, before: record);
      payment.record = next;
    } on Object {
      /* 原行已经改变/删除时不覆盖或重新插入。 / Do not overwrite or reinsert when the original line has been changed/deleted. */
    }
  }

  Future<void> _message(JavaScriptMessage message) async {
    if (!_active || _document == null || message.message.length > 32768) return;
    Map<String, dynamic> data;
    try {
      data = jsonDecode(message.message) as Map<String, dynamic>;
    } on Object {
      return;
    }
    final doc = _document!;
    if (data['kind'] == 'document_ready') {
      if (!doc.ownsReady(data) || doc.started) return;
      if (data['ready'] != true) {
        _error = '付款组件初始化失败';
        if (!_ready.isCompleted) _ready.complete();
        return;
      }
      doc.ready(data);
      AppLog.topupReadiness('script_ready');
      await _start();
      return;
    }
    final id = data['id'];
    if (data['session'] != _session ||
        id is! int ||
        id <= 0 ||
        !_seen.add(id)) {
      return;
    }
    if (data['kind'] == 'probe_phase') {
      final order = _payments[data['order_id']];
      if (order != null && order.dispatched && !order.stopped) {
        AppLog.topupProbe(data['rpc_id'], data['state'], data['elapsed_ms']);
      }
      return;
    }
    if (data['kind'] == 'phase') {
      final payment = _payments[data['order_id']];
      // 仅观察固定阶段，不等待再次执行JS，也不授予存储、唤起或订单更新权限。 / Only observe the fixed stage, do not wait for JS to be executed again, and do not grant storage, recall or order update permissions.
      // 这是Dart收到消息的时刻，不能当成钱包端响应的物理时刻。 / This is the moment when Dart receives the message, and it cannot be regarded as the physical moment of the wallet-side response.
      if (payment != null &&
          payment.record != null &&
          !payment.stopped &&
          payment.dispatched &&
          const {
            'connect_requested',
            'connect_ready',
            'connect_resolved',
            'connect_expired',
            'session_reused',
            'probe_requested',
            'probe_published',
            'probe_ready',
            'probe_failed',
            'transaction_requested',
            'result_received',
          }.contains(data['state'])) {
        AppLog.topupPhase(data['state']);
      }
      return;
    }
    AppLog.topupPhase('bridge_received');
    if (!await _trusted()) {
      AppLog.topupPhase('bridge_untrusted');
      return;
    }
    AppLog.topupPhase('bridge_verified');
    if (data['kind'] == 'wallet_storage') {
      try {
        final key = data['key'];
        if (key is! String ||
            !RegExp(r'^mwp/[A-Za-z0-9._:/-]{1,252}$').hasMatch(key)) {
          throw const FormatException();
        }
        if (data.containsKey('value')) {
          final value = data['value'];
          if (value != null &&
              (value is! String || utf8.encode(value).length > 16384)) {
            throw const FormatException();
          }
          await _storage.invokeMethod<void>('write', {
            'key': key,
            'value': value,
          });
          await _reply(id);
        } else {
          final value = await _storage.invokeMethod<String>('read', {
            'key': key,
          });
          await _reply(id, value: value);
        }
      } on Object {
        await _reply(id, error: '钱包会话保存不可用');
      }
      return;
    }
    final payment = _payments[data['order_id']];
    if (data['kind'] == 'wallet_link') {
      final record = payment?.record;
      final rawUrl = data['url'], stage = data['stage'];
      if (payment == null ||
          record == null ||
          record.terminal ||
          record.failureCode != null ||
          record.txid != null ||
          payment.stopped ||
          !payment.dispatched ||
          payment.completion.isCompleted ||
          !DateTime.now().isBefore(payment.deadline!) ||
          !payment.presenting() ||
          rawUrl is! String ||
          !const {'connect', 'probe', 'payment'}.contains(stage)) {
        AppLog.topupPhase('link_inactive');
        await _reply(id, error: '未能打开付款钱包');
        return;
      }
      // 按阶段去重：官方同一链接可能分别用于恢复授权和付款。 / Reuse by stage: The same official link may be used to restore authorization and payment respectively.
      final result = await payment.launches.putIfAbsent(
        stage as String,
        () => _openWallet(rawUrl, payment),
      );
      if (stage == 'probe') {
        AppLog.topupPhase(
          result == WalletLinkResult.opened
              ? 'probe_link_delivered'
              : 'probe_link_failed',
        );
      }
      await _reply(
        id,
        error: result == WalletLinkResult.opened ? null : '未能打开付款钱包',
      );
      return;
    }
    if (payment == null || payment.stopped) return;
    // 迟到哈希须消费超时写入后的原单快照，避免同一行的并发写入互相覆盖。
    if (data['kind'] == 'submitted' && payment.expiry != null) {
      await payment.expiry;
    }
    final record = payment.record;
    if (record == null || payment.stopped) return;
    try {
      if (data['kind'] == 'error') {
        if (data['detail'] == 'wallet_timeout') {
          await _expire(payment);
          return;
        }
        // 已保存的广播事实不能被较晚的界面超时覆盖，更不能改成发币请求失败。 / The saved broadcast fact cannot be overwritten by the later interface timeout, let alone changed to the failure of the coin request.
        if (record.txid != null || record.isPaid) return;
        AppLog.topupFailure(
          data['stage'],
          data['code'],
          rpcCode: data['rpc_code'],
          detail: data['detail'],
        );
        if (Platform.isIOS && data['code'] == 'user_rejected') {
          final lifecycle = WidgetsBinding.instance.lifecycleState;
          AppLog.topupPhase(
            lifecycle == AppLifecycleState.paused ||
                    lifecycle == AppLifecycleState.hidden
                ? 'ios_cancel_background'
                : 'ios_cancel_not_background',
          );
        }
        await _failure(
          payment,
          data['code'] == 'user_rejected'
              ? 'payment_cancelled'
              : data['code'] == 'wallet_unauthorized'
              ? 'wallet_unauthorized'
              : const {'probe_timeout', 'probe_failed'}.contains(data['detail'])
              ? 'wallet_probe_failed'
              : data['code'] == 'payment_failed'
              ? 'payment_failed'
              : 'payment_unverified',
        );
        _finish(payment);
        return;
      }
      final expected = _transaction(record), transaction = data['transaction'];
      if (transaction is! Map ||
          transaction.length != expected.length ||
          expected.entries.any(
            (entry) => transaction[entry.key] != entry.value,
          )) {
        throw const FormatException('付款交易与原签名订单不一致');
      }
      if (data['kind'] != 'submitted') throw const FormatException('未知钱包操作');
      final tx = data['txid'], payer = data['payer'];
      if (!payment.dispatched ||
          data['network'] != record.payment.network.wire ||
          data['chain'] != record.payment.network.caip2 ||
          tx is! String ||
          !record.payment.network.transaction(tx) ||
          payer != null &&
              (payer is! String ||
                  record.payment.network.address(payer) != payer)) {
        throw const FormatException('付款回执与原交易不一致');
      }
      if (!mounted) return;
      final updates = context.read<TopupUpdates>();
      final saved = await updates.savePayment(
        record,
        tx,
        payer as String?,
        paymentStore: payment.store,
      );
      if (!payment.stopped && payment.record?.txid == null) {
        payment.record = saved.record;
      }
      // 落库后立即提交原单，结束界面等待并保留首轮受理所需的执行租约。
      _finish(payment, after: saved.attempt);
      await _reply(id, value: {'submitted': true});
    } on Object {
      await _failure(
        payment,
        record.isPaid
            ? 'issuance_request_unresolved'
            : 'client_payment_unverified',
      );
      _finish(payment);
      await _reply(id, error: '本次操作未完成，请核实原订单');
    }
  }

  Future<bool> _holdLease(String leaseId, DateTime deadline) async {
    final remaining = deadline.difference(DateTime.now()).inMilliseconds;
    if (remaining <= 0) return false;
    try {
      return await _storage
              .invokeMethod<bool>('hold', {
                'lease_id': leaseId,
                'duration_ms': remaining,
              })
              .timeout(const Duration(seconds: 5)) ==
          true;
    } on Object {
      return false;
    }
  }

  void _releaseLease(String leaseId) {
    unawaited(
      _storage
          .invokeMethod<void>('release', {'lease_id': leaseId})
          .catchError((Object _) {}),
    );
  }

  Future<bool> _holdExecution(_Payment payment) async {
    payment.executionRequested = true;
    final granted = await _holdLease(payment.orderId, payment.deadline!);
    if (Platform.isIOS) {
      AppLog.topupPhase(granted ? 'ios_hold_ready' : 'ios_hold_unavailable');
    } else if (!granted) {
      AppLog.topupPhase('android_hold_unavailable');
    }
    return granted;
  }

  void _releaseExecution(_Payment payment) {
    if (!payment.executionRequested) return;
    payment.executionRequested = false;
    _releaseLease(payment.orderId);
  }

  Future<WalletLinkResult> _openWallet(String url, _Payment payment) async {
    if (Platform.isIOS) {
      await _holdExecution(payment);
      if (!_active ||
          payment.stopped ||
          payment.completion.isCompleted ||
          !DateTime.now().isBefore(payment.deadline!) ||
          !payment.presenting()) {
        AppLog.topupPhase('link_inactive');
        return WalletLinkResult.systemRejected;
      }
    }
    AppLog.topupPhase('link_requested');
    final result = await _links.open(url);
    AppLog.topupPhase(
      result == WalletLinkResult.opened
          ? 'link_delivered'
          : 'link_${result.name}',
    );
    return result;
  }

  Map<String, Object> _transaction(TopupRecord record) =>
      erc20Transaction(record.payment, record.binding);
  void _finish(_Payment payment, {Future<void>? after}) {
    payment.timer?.cancel();
    final record = payment.record;
    // 待核实只结束界面等待，原请求的迟到回执仍可进入本单；不允许重新付款。 / To be verified, only the interface is waiting at the end, and the late receipt of the original request can still be entered into this order; re-payment is not allowed.
    if (record != null && (record.txid != null || record.terminal)) {
      payment.stopped = true;
    }
    if (after == null || !payment.executionRequested) {
      _releaseExecution(payment);
    } else {
      unawaited(
        after
            .timeout(
              payment.deadline!.difference(DateTime.now()),
              onTimeout: () {},
            )
            .catchError((Object _) => AppLog.d('topup_check_unavailable'))
            .whenComplete(() => _releaseExecution(payment)),
      );
    }
    if (!payment.completion.isCompleted) payment.completion.complete(record);
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _controller);
}

// 校验官方MetaMask配对或会话链接，按单次唤起返回固定结果。 / Check the official MetaMask pairing or session link, and return the fixed result by single call.

enum WalletLinkResult {
  opened,
  urlInvalid,
  parameterInvalid,
  systemRejected,
  systemError,
}

/// 仅接受官方 MWP 配对或已有会话的链接。 / Only official MWP pairing or links to existing sessions are accepted.
class WalletLinkDispatcher {
  WalletLinkDispatcher({required Future<bool> Function(Uri) launcher})
    : _launcher = launcher;

  final Future<bool> Function(Uri) _launcher;

  Uri _parse(String rawUrl) {
    if (rawUrl.length > 16384) throw WalletLinkResult.urlInvalid;
    final uri = Uri.parse(rawUrl);
    if (uri.scheme != 'metamask' ||
        uri.authority != 'connect' ||
        uri.path != '/mwp' ||
        uri.hasFragment) {
      throw WalletLinkResult.urlInvalid;
    }
    final query = uri.queryParametersAll;
    if (query.values.any((values) => values.length != 1)) {
      throw WalletLinkResult.parameterInvalid;
    }
    final id = query['id']?.single;
    final payload = query['p']?.single;
    final wake =
        query.length == 1 &&
        id != null &&
        RegExp(
          r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
          caseSensitive: false,
        ).hasMatch(id);
    final pairing =
        query.length == 2 &&
        query['c']?.single == '1' &&
        payload != null &&
        RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(payload);
    if (!wake && !pairing) throw WalletLinkResult.parameterInvalid;
    return uri;
  }

  Future<WalletLinkResult> open(String rawUrl) async {
    final Uri uri;
    try {
      uri = _parse(rawUrl);
    } on WalletLinkResult catch (result) {
      return result;
    } on Object {
      return WalletLinkResult.urlInvalid;
    }
    try {
      return await _launcher(uri)
          ? WalletLinkResult.opened
          : WalletLinkResult.systemRejected;
    } on Object {
      return WalletLinkResult.systemError;
    }
  }
}
