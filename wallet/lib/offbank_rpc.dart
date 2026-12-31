import 'package:citizen_system/format.dart';
// 管理零钱包、充值和提现，以及清算余额和银行 HTTPS 调用。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:citizen_system/qr.dart' show AppQrImage;

import 'package:citizen_storage/user.dart' show UserIsar;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:citizen_citizen/data.dart'
    show deriveInstitutionClearingAccountId;
import 'offbank.dart';

final class OffbankRefusal implements Exception {
  const OffbankRefusal(this.code);
  final int code;
  // 仅用于首次 pay 的直接响应。查单失败不能据此判定原付款未受理。
  bool get paymentRejected => switch (code) {
    -32036 || -32037 => true, // 跨行未受理或已核实拒收并解冻。
    -32035 => false, // 已预留或结果未知，保留原请求查单。
    -32602 || -32020 || -32021 || -32022 || -32033 => true,
    _ => false,
  };
  String get message => switch (code) {
    -32021 || -32022 => '余额不足',
    -32028 => '资金请求冲突，请核对原单',
    -32029 => '已有待处理冻结',
    -32030 => '当前账户尚未结清',
    -32033 => '手续费超过上限',
    -32035 => '付款结果待确认',
    -32036 => '跨行服务暂不可用',
    -32037 => '跨行未入账，款项已解冻',
    _ => '清算行暂时无法办理',
  };
  @override
  String toString() => message;
}

// 登录与资金请求只接受 HTTPS 源站，业务路径由客户端指定。
void _validateOrigin(String origin) {
  final uri = Uri.tryParse(origin);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw ArgumentError('清算行必须使用有效的 HTTPS 源站');
  }
}

/// 登录凭据只保留在内存，以链、行、钱包和已核实的源站隔离。
class OffbankSession {
  OffbankSession._(this.offbank, this.wallet, this.origin, this.genesis);
  final String offbank, wallet, origin, genesis;
  static final _sessions = <(String, String, String, String), OffbankSession>{};
  static OffbankSession forWallet(
    String genesis,
    String offbank,
    String wallet,
    String origin,
  ) {
    _validateOrigin(origin);
    return _sessions.putIfAbsent((
      genesis,
      offbank,
      wallet,
      origin,
    ), () => OffbankSession._(offbank, wallet, origin, genesis));
  }

  static void clear({String? wallet, String? offbank, String? genesis}) {
    _sessions.removeWhere((key, value) {
      if ((wallet != null && wallet != value.wallet) ||
          (offbank != null && offbank != value.offbank) ||
          (genesis != null && genesis != value.genesis)) {
        return false;
      }
      value._reset();
      return true;
    });
  }

  int _expires = 0, _absolute = 0, _generation = 0;
  String? _token;
  Future<void>? _rotating;
  Future<bool>? _restoring;
  int get _now => DateTime.now().millisecondsSinceEpoch;
  bool get active => _token != null && _expires > _now && _absolute > _now;
  void _reset() {
    _generation++;
    _token = null;
    _restoring = null;
    _expires = 0;
    _absolute = 0;
  }

  OffbankDirectory? _directory;
  OffbankNodeEndpoint? _endpoint;
  String get _scope => offbankDigest('$genesis/$offbank/$wallet');

  Future<Map<String, dynamic>> _request(
    String path, String body, {String? token, String? cookie, String? loginId}
  ) async {
    final directory = _directory;
    final endpoint = _endpoint;
    if (directory == null || endpoint == null) throw StateError('银行端点未核验');
    final generation = _generation;
    final credential = token ?? loginId;
    String? proof;
    if (credential != null) {
      final now = _now;
      final random = Random.secure();
      final nonce = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      final signature = await offbankDevice(_scope,
        message: 'offbank/request/v1\n$credential\n$path\n${offbankDigest(body)}\n$now\n$nonce');
      proof = '$now.$nonce.$signature';
    }
    if (generation != _generation) throw StateError('银行会话已失效');
    final reply = await directory.request(endpoint, path, body,
      token: token, cookie: cookie, proof: proof);
    if (generation != _generation) throw StateError('银行会话已失效');
    if (reply['status'] == 401 && token != null && token == _token) _reset();
    if (reply['status'] != 200) throw StateError('银行请求失败');
    return reply;
  }

  void _install(Map<String, dynamic> response, int generation) {
    final token = response['token'], end = response['expiresAtMs'];
    if (generation != _generation ||
        response.length != 2 ||
        token is! String ||
        token.isEmpty ||
        token.contains(RegExp(r'\s')) ||
        end is! int ||
        end <= _now ||
        end > _now + 900000 ||
        end > _absolute) {
      throw const FormatException('银行会话无效');
    }
    _token = token;
    _expires = end;
  }

  Future<String> bearer() async {
    if (!active) throw StateError('请先登录本行');
    if (_expires - _now < 60000 && _absolute > _expires) {
      await (_rotating ??= _rotate().whenComplete(() => _rotating = null));
    }
    if (!active) throw StateError('请重新登录本行');
    return _token!;
  }

  Future<void> _rotate() async {
    final generation = _generation;
    try {
      final reply = await _request('/session', '{}', token: _token);
      _install(jsonDecode(reply['body'] as String) as Map<String, dynamic>, generation);
    } catch (_) {
      if (generation == _generation) _reset();
      rethrow;
    }
  }

  /// 只准备链下登录签名。开户路径等原交易最终确认后才兑换会话。
  Future<Future<void> Function()?> _prepareLogin(
    BuildContext context, OffbankDirectory directory, OffbankNodeEndpoint endpoint,
  ) async {
    final sdk = context.read<CitizenSdk>();
    if (genesis != directory.network.genesisHash || endpoint.origin != origin ||
        endpoint.cidNumber != offbank) throw StateError('开户行或端点已变化');
    if (_endpoint != null && !_endpoint!.sameTarget(endpoint)) _reset();
    _directory = directory;
    _endpoint = endpoint;
    if (active) return null;
    final generation = ++_generation;
    final device = await offbankDevice(_scope);
    if (!context.mounted || generation != _generation) return null;
    final start = await _request('/session', jsonEncode({
      'offbank': offbank, 'wallet': wallet, 'device': device,
    }));
    final challenge = jsonDecode(start['body'] as String) as Map<String, dynamic>;
    final loginId = challenge['loginId'], ms = challenge['expiresAtMs'];
    final cookie = start['cookie'];
    final nonce = challenge['nonce'];
    if (challenge.length != 4 || !fundingId(loginId) || !fundingId(nonce) ||
        offbankDigest('offbank/device/v1\n$device\n$nonce') != loginId ||
        cookie is! String || ms is! int || ms % 1000 != 0 ||
        ms <= _now || ms > _now + 600000 || !context.mounted) {
      throw const FormatException('登录请求无效');
    }
    final doc = await sdk.parseQr(challenge['requestJson'] as String);
    final message = offbankLoginMessage(doc,genesis,offbank,wallet,loginId as String,ms);
    if (!context.mounted || generation != _generation) return null;
    final signature = await signCitizenPayload(
      signing: sdk, context: context, accountId: wallet, payload: message,
      action: CitizenQrActions.login, expiresAtSeconds: ms ~/ 1000,
    );
    if (ms <= _now || generation != _generation ||
        (doc.algorithmHint != null && doc.algorithmHint != 0 &&
         doc.algorithmHint != (signature.length == 64 ? 1 : 2))) {
      throw const FormatException('登录签名已失效');
    }
    final response = await sdk.encodeDocument(CitizenQrContent.signResponse(
      requestId: loginId, expiresAt: BigInt.from(ms ~/ 1000),
      signerAccountId: wallet, signature: signature,
    ));
    final stage = await _request('/session', jsonEncode({
      'loginId': loginId,
      'responseJson': response.canonicalText,
    }), cookie: cookie, loginId: loginId);
    if ((jsonDecode(stage['body'] as String) as Map)['prepared'] != true) {
      throw StateError('开户登录授权未核验');
    }
    return () async {
      for (var attempt=0; attempt<4; attempt++) {
        if (generation != _generation || ms <= _now) break;
        if (await restore(directory,endpoint)) return;
        if (attempt<3) await Future<void>.delayed(const Duration(seconds:2));
      }
      throw StateError('已开户，登录待恢复');
    };
  }

  /// 不在 App 磁盘保留登录回签或 Cookie。重启后用已有设备钥恢复银行暂存的授权。
  Future<bool> restore(OffbankDirectory directory,OffbankNodeEndpoint endpoint) async {
    final epoch=endpoint.registrationId;
    if (epoch==null || endpoint.cidNumber!=offbank || endpoint.origin!=origin ||
        directory.network.genesisHash!=genesis) return false;
    if (_endpoint!=null && !_endpoint!.sameTarget(endpoint)) _reset();
    if (active) return true;
    final restoring=_restoring;
    if (restoring!=null) return restoring;
    _directory=directory;
    _endpoint=endpoint;
    final generation=_generation;
    final request=() async {
      try {
        final device=await offbankDevice(_scope,existing:true);
        if (generation!=_generation) return false;
        final body=jsonEncode({'resume':true,'wallet':wallet,'device':device});
        final credential='offbank/resume/v1/$wallet/$epoch';
        final response=await _request('/session',body,loginId:credential);
        _absolute=_now+86400000;
        _install(jsonDecode(response['body'] as String) as Map<String,dynamic>,generation);
        return true;
      } catch (_) {
        return false;
      }
    }();
    _restoring=request;
    try {
      return await request;
    } finally {
      if (identical(_restoring,request)) _restoring=null;
    }
  }

  Future<void> login(BuildContext context, OffbankDirectory directory) async {
    final latest = await directory.current(wallet,offbank);
    if (!context.mounted) return;
    if (latest == null || latest.endpoint.origin != origin) {
      throw const FormatException('开户行或端点已变化');
    }
    if (await restore(directory,latest.endpoint) || !context.mounted) return;
    final confirmed = await showDialog<bool>(
      context:context,
      builder:(dialog)=>AlertDialog(
        title:const Text('清算行登录'),
        content:SelectableText('$offbank\n${citizenCc58FromAccountId(directory.network,wallet)}\n仅查询和准备办理'),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const Text('取消')),
          FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const Text('确认登录')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final finish=await _prepareLogin(context,directory,latest.endpoint);
    if (finish!=null) await finish();
  }

}

/// 最终块登记的节点提供 host 和端口，银行请求统一使用独立 HTTPS 源站。
class OffbankRpc {
  OffbankRpc(this.origin, {this.session, HttpClient Function()? client})
    : _client = client, _directory = null, _endpoint = null {
    _validateOrigin(origin);
  }
  final String origin;
  final OffbankSession? session;
  BigInt frozen = BigInt.zero;
  final HttpClient Function()? _client;
  final OffbankDirectory? _directory;
  final OffbankNodeEndpoint? _endpoint;

  OffbankRpc.verified(OffbankDirectory directory, OffbankNodeEndpoint endpoint)
    : origin = endpoint.origin, session = null, _client = null, _directory = directory, _endpoint = endpoint;


  Future<BigInt> queryBalance(String offbankCid, String accountId) async {
    if (!isCitizenAccountId(accountId) || offbankCid.isEmpty) {
      throw const FormatException('清算账户无效');
    }
    final raw = await call('offbank_queryBalance', [offbankCid, accountId]);
    final row = _object(raw);
    if (row.length != 2) throw const FormatException('余额响应无效');
    final value = fundingFen(row['available']);
    frozen = fundingFen(row['frozen']);
    return value;
  }

  Future<({BigInt deposit, BigInt withdrawal})?> queryAccount(
    String offbank,
    String wallet,
  ) async {
    final raw = await call('offbank_queryAccount', [offbank, wallet]);
    if (raw == null) return null;
    if (raw is! List || raw.length != 2) {
      throw const FormatException('清算账户响应无效');
    }
    BigInt sequence(Object? input) {
      if (input is! String ||
          !RegExp(r'^(0|[1-9][0-9]{0,19})$').hasMatch(input)) {
        throw const FormatException('清算序号无效');
      }
      final n = BigInt.tryParse(input.toString());
      if (n == null || n.isNegative || n.bitLength > 64) {
        throw const FormatException('清算序号越界');
      }
      return n;
    }

    return (deposit: sequence(raw.first), withdrawal: sequence(raw.last));
  }

  /// 用途由共享协议限定。挑战仅可作为本次授权号或普通付款请求号。
  Future<({String id, int deadline})> challenge(
    String offbank,
    String wallet,
    int action,
  ) async {
    if (!isCitizenAccountId(wallet) ||
        offbank.isEmpty ||
        (action != CitizenQrActions.authorize &&
            action != CitizenQrActions.offbankPay)) {
      throw const FormatException('银行挑战用途无效');
    }
    final raw = _object(
      await call('offbank_challenge', [offbank, wallet, action]),
    );
    final id = raw['challengeId'];
    final deadline = raw['validUntilMs'];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (raw.length != 2 ||
        !fundingId(id) ||
        deadline is! int ||
        deadline <= now ||
        deadline > now + 600000) {
      throw const FormatException('银行挑战无效或已过期');
    }
    return (id: id as String, deadline: deadline);
  }

  Future<void> authorize(String offbank, String id, String payload, String signature,
      {required bool immediate}) async {
    if (!fundingId(id)) throw const FormatException('授权号无效');
    final row = _object(await call('offbank_authorize', [
      offbank, {'payload': payload, 'signature': signature}, id,
    ]));
    if (row['authorizationId'] != id || row['state'] != 'active' ||
        (immediate ? row['receipt'] is! Map : row['receipt'] != null)) {
      throw const FormatException('银行尚未确认授权');
    }
    if (immediate && _paymentReceipt(row['receipt'])['requestId'] != id) {
      throw const FormatException('付款回执不匹配');
    }
  }

  Future<Map<String, dynamic>?> receipt(
    String offbank,
    String requestId,
  ) async {
    if (!fundingId(requestId)) throw const FormatException('付款请求号无效');
    final value = await call('offbank_receipt', [
      offbank,
      {'kind': 'payment', 'requestId': requestId},
    ]);
    if (value == null) return null;
    final row = _paymentReceipt(value);
    if (row['requestId'] != requestId) throw const FormatException('付款回执不匹配');
    return row;
  }

  Future<Map<String, dynamic>?> authorization(
    String offbank,
    String authorizationId,
  ) async {
    if (!fundingId(authorizationId)) throw const FormatException('授权号无效');
    final value = await call('offbank_receipt', [
      offbank,
      {'kind': 'authorization', 'authorizationId': authorizationId},
    ]);
    if (value == null) return null;
    final row = _object(value);
    if (row['authorizationId'] != authorizationId ||
        !const {'active', 'revoked', 'expired'}.contains(row['state']) ||
        !row.containsKey('receipt') ||
        row.length != 3) {
      throw const FormatException('授权结果无效');
    }
    return row;
  }

  Future<({List<Map<String, dynamic>> items, String? next})> page(
    String offbank, {
    required bool authorizations,
    String? cursor,
    int limit = 20,
  }) async {
    if (limit < 1 || limit > 100 || cursor == '') {
      throw const FormatException('分页参数无效');
    }
    final row = _object(
      await call('offbank_receipt', [
        offbank,
        {
          'kind': authorizations ? 'authorizations' : 'entries',
          if (authorizations) 'state': 'all' else 'type': null,
          'cursor': cursor,
          'limit': limit,
        },
      ]),
    );
    final items = row['items'];
    final next = row['nextCursor'];
    if (row.length != 2 ||
        !row.containsKey('nextCursor') ||
        items is! List ||
        items.length > limit ||
        (next != null &&
            (next is! String ||
                next.isEmpty ||
                next == cursor ||
                items.isEmpty))) {
      throw const FormatException('银行分页响应无效');
    }
    return (items: items.map(_object).toList(), next: next as String?);
  }

  Future<({int rateBp, BigInt minFeeFen})> queryFeeRate(
    String offbankCid,
  ) async {
    final value = _object(await call('offbank_queryFeeRate', [offbankCid]));
    final rate = value['rate_bp'];
    final minimum = fundingFen(value['min_fee_fen']);
    if (rate is! int || rate < 0 || rate > 0xffffffff || minimum < BigInt.one) {
      throw const FormatException('清算费率无效');
    }
    return (rateBp: rate, minFeeFen: minimum);
  }

  Future<Map<String, dynamic>> pay(String payload, String signature) async {
    if (![
      payload,
      signature,
    ].every((v) => RegExp(r'^0x(?:[0-9a-f]{2})+$').hasMatch(v))) {
      throw const FormatException('付款原文或签名无效');
    }
    return _paymentReceipt(await call('offbank_pay', [payload, signature]));
  }

  Future<void> reauthorize(String offbank, Uint8List payload, Uint8List signature) async {
    if (await call('offbank_reauthorize', [
          offbank, {'payload': _hexBytes(payload), 'signature': _hexBytes(signature)},
        ]) != true) {
      throw const FormatException('银行尚未确认结算补签');
    }
  }

  static String _hexBytes(List<int> bytes) =>
      '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';

  static Map<String, dynamic> _paymentReceipt(Object? value) {
    final row = Map<String, dynamic>.of(_object(value));
    final credited = row.remove('recipientCredited');
    if (row['settlement'] == 'pending' && credited != true) {
      throw const FormatException('收款行尚未确认到账');
    }
    return row;
  }

  Future<({int nonce, String approval})> prepare(
    String offbank,
    BigInt? amount,
  ) async {
    if (amount != null && (amount <= BigInt.zero || amount.bitLength > 128)) {
      throw const FormatException('提现金额无效');
    }
    final row = _object(
      await call(
        amount == null ? 'offbank_prepareClose' : 'offbank_prepareWithdraw',
        [offbank, if (amount != null) amount.toString()],
      ),
    );
    final nonce = row['nonce'], approval = row['approval'];
    if (row.length != 2 ||
        nonce is! int ||
        nonce < 0 ||
        nonce > 0xffffffff ||
        approval is! String ||
        // 仅做传输边界检查。SDK 全量解码、核对岗位及验签。
        approval.length > 2 + 2 * 5397 ||
        !RegExp(
          r'^0x(?:(?:[0-9a-f]{2}){136,200}|(?:[0-9a-f]{2}){5333,5397})$',
        ).hasMatch(approval)) {
      throw const FormatException('银行确认无效');
    }
    return (nonce: nonce, approval: approval);
  }

  /// 每次请求独占 HTTPS 客户端，超时关闭且不自动重发。
  Future<dynamic> call(String method, List<dynamic> params) async {
    final current = session;
    if (current != null) {
      if (current.origin != origin ||
          params.first != current.offbank ||
          (method == 'offbank_queryBalance' && params[1] != current.wallet)) {
        throw StateError('银行会话范围不符');
      }
    }
    final token = await current?.bearer();
    final body = jsonEncode({'jsonrpc':'2.0','id':1,'method':method,'params':params});
    final clientFactory = _client;
    if (clientFactory == null) {
      final directory=_directory;
      final endpoint=_endpoint;
      if (current==null && (directory==null || endpoint==null)) {
        throw StateError('缺少已核验清算行端点');
      }
      final reply = current != null
          ? await current._request('/',body,token:token)
          : await directory!.request(endpoint!,'/',body);
      if (reply['status'] == 401 && current != null && current._token == token) {
        current._reset();
      }
      if (reply['status'] != 200) throw StateError('银行请求失败');
      if (current != null && (!current.active || current._token != token)) {
        throw StateError('银行会话已失效');
      }
      return result(reply['body'] as String);
    }
    final client = clientFactory();
    try {
      final uri = Uri.parse(origin).resolve('/');
      final req = await client
          .postUrl(uri)
          .timeout(const Duration(seconds: 10));
      req.followRedirects = false;
      req.headers.contentType = ContentType.json;
      if (token != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (current != null && (!current.active || current._token != token)) {
        throw StateError('银行会话已失效');
      }
      final bytes = utf8.encode(body);
      if (bytes.length > 65536) throw const FormatException('银行请求过大');
      req.contentLength = bytes.length;
      req.add(bytes);
      final response = await req.close().timeout(const Duration(seconds: 15));
      if (response.statusCode == 401 &&
          current != null &&
          current._token == token) {
        current._reset();
      }
      if (response.statusCode != 200) throw StateError('银行请求失败');
      final raw = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 15));
      if (current != null && (!current.active || current._token != token)) {
        throw StateError('银行会话已失效');
      }
      return result(raw);
    } finally {
      client.close(force: true);
    }
  }

  static Object? result(String frame) {
    final value = _object(jsonDecode(frame));
    if (value['jsonrpc'] != '2.0' ||
        value['id'] != 1 ||
        value['id'] is! int ||
        value.containsKey('result') == value.containsKey('error')) {
      throw const FormatException('清算JSON-RPC响应不匹配');
    }
    if (value.containsKey('error')) {
      final error = _object(value['error']);
      if (error['code'] is! int || error['message'] is! String) {
        throw const FormatException('清算RPC错误格式无效');
      }
      // 不将付款参数或任意远端正文交给日志出口。 / Do not give the payment parameters or any remote text to the log export.
      throw OffbankRefusal(error['code'] as int);
    }
    return value['result'];
  }

  static Map<String, dynamic> _object(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('清算RPC对象格式无效');
    }
    return value;
  }
}

/// 零钱包、提现和钱包操作卡共用同一账户与清算行端点的余额状态。 / Coin purse, cash withdrawal and wallet operation card share the balance status of the same account and offbank line endpoint.
final class OffbankBalances {
  OffbankBalances({OffbankRpc Function(String)? rpc}) : _rpc = rpc;

  static final instance = OffbankBalances();
  final OffbankRpc Function(String)? _rpc;
  final _states = <(String, String, String, String), OffbankBalance>{};
  final _removals = <String, Future<void>>{};

  OffbankBalance state({
    required CitizenNetwork network,
    required String accountId,
    required String origin,
    required String offbankCid,
  }) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写十六进制账户');
    }
    _validateOrigin(origin);
    if (_removals.containsKey(accountId)) {
      return OffbankBalance._(network, accountId, offbankCid, origin, _rpc)
        .._invalidate();
    }
    return _states.putIfAbsent((
      accountId,
      origin,
      network.genesisHash,
      offbankCid,
    ), () => OffbankBalance._(network, accountId, offbankCid, origin, _rpc));
  }

  Future<void> forget(
    String accountId,
    CitizenNetwork network,
    String offbankCid,
  ) async {
    OffbankSession.clear(
      wallet: accountId,
      offbank: offbankCid,
      genesis: network.genesisHash,
    );
    final keys = _states.keys
        .where(
          (k) =>
              k.$1 == accountId &&
              k.$3 == network.genesisHash &&
              k.$4 == offbankCid,
        )
        .toList();
    for (final key in keys) {
      _states.remove(key)?._invalidate();
    }
    // 仅清理本行、本钱包的授权索引、跨行回执及未决付款。
    final prefs = SharedPreferencesAsync();
    for (final key in await prefs.getKeys()) {
      if (!key.startsWith('authorized:citizenpay:${network.genesisHash}:') &&
          !key.startsWith('citizenpay:${network.genesisHash}:')) {
        continue;
      }
      final raw = await prefs.getString(key);
      if (raw == null) continue;
      final saved = jsonDecode(raw);
      if (saved is Map &&
          saved['wallet'] == accountId &&
          saved['offbank'] == offbankCid) {
        await prefs.remove(key);
      }
    }
    await _clearReceipts(
      _receiptPrefix(accountId, network.genesisHash, offbankCid),
    );
    await (await SharedPreferences.getInstance()).remove(
      pendingPaymentKey(network.genesisHash, offbankCid, accountId),
    );
    await UserIsar.instance.removeOffbankBalance(
      accountId,
      '${network.genesisHash}/$offbankCid/',
    );
  }

  Future<void> remove(Iterable<String> accountIds) async {
    await Future.wait(accountIds.toSet().map(_remove));
  }

  Future<void> _remove(String accountId) => _removals.putIfAbsent(
    accountId,
    () => Future<void>.microtask(() async {
      try {
        OffbankSession.clear(wallet: accountId);
        final keys = _states.keys.where((key) => key.$1 == accountId).toList();
        for (final key in keys) {
          _states.remove(key)?._invalidate();
        }
        // 先禁用旧状态，再将清理排在已入队的余额写入之后。 / Disable the old state first, and then clean up the balance that has been queued after writing.
        await _clearReceipts('receipt:$accountId:');
        await UserIsar.instance.removeOffbankBalances(accountId);
      } finally {
        _removals.remove(accountId);
      }
    }),
  );

  /// 整库擦除沿用 UserIsar 关闭流程。尚未入队的旧响应立即失效。 / The whole library is erased according to the UserIsar closing process. The old response that has not yet joined the team will be invalidated immediately.
  void invalidateAll() {
    OffbankSession.clear();
    final states = _states.values.toList();
    _states.clear();
    for (final state in states) {
      state._invalidate();
    }
  }
}

final class OffbankBalance extends ChangeNotifier {
  OffbankBalance._(
    this.network,
    this._accountId,
    this.offbankCid,
    this._origin,
    this._rpc,
  ) : _cacheKey = '${network.genesisHash}/$offbankCid/$_origin';
  final String offbankCid;
  final String _cacheKey;

  final CitizenNetwork network;
  final String _accountId;
  final String _origin;
  final OffbankRpc Function(String)? _rpc;
  BigInt? _value;
  BigInt? frozen;
  bool _hasError = false;
  bool _valid = true;
  bool _forceRefresh = false;
  Future<BigInt>? _loading;

  BigInt? get value => _value;
  bool get hasError => _hasError;

  Future<void> load({bool forceRefresh = false}) async {
    try {
      await _read(forceRefresh: forceRefresh);
    } catch (_) {
      // 展示通过 hasError 提示失败，保留最后一次成功金额。 / Display the failure through hasError prompt, and keep the last successful amount.
    }
  }

  /// 提现预检必须取得本次节点结果。失败直接交给提交方。 / The pre-check of cash withdrawal must obtain the results of this node. Failure is directly handed over to the submitter.
  Future<BigInt> refresh() => _read(forceRefresh: true);

  Future<BigInt> _read({required bool forceRefresh}) {
    if (!_valid) return Future.error(StateError('清算余额已失效'));
    final cached = _value;
    if (!forceRefresh && cached != null && !_hasError) {
      return Future.value(cached);
    }
    final loading = _loading;
    if (loading != null) {
      // 提现可能加入正在读磁盘的首屏任务。该轮必须继续查询节点。 / Withdrawal may be added to the first screen task of the reading disk. This round must continue to query the node.
      if (forceRefresh) _forceRefresh = true;
      return loading;
    }
    _forceRefresh = forceRefresh;
    return _loading = Future<BigInt>.microtask(() async {
      try {
        _requireValid();
        _hasError = false;
        notifyListeners();
        final rpc =
            _rpc?.call(_origin) ??
            OffbankRpc(
              _origin,
              session: OffbankSession.forWallet(
                network.genesisHash,
                offbankCid,
                _accountId,
                _origin,
              ),
            );
        final store = UserIsar.instance;
        var fen = _forceRefresh
            ? null
            : await store.readOffbankBalance(_accountId, _cacheKey);
        _requireValid();
        if (_forceRefresh || fen == null || cached != null) {
          fen = await rpc.queryBalance(offbankCid, _accountId);
          frozen = rpc.frozen;
          _requireValid();
          await store.writeOffbankBalance(_accountId, _cacheKey, fen);
        }
        _requireValid();
        _value = fen;
        return fen;
      } catch (_) {
        if (_valid) _hasError = true;
        rethrow;
      } finally {
        _loading = null;
        if (_valid) notifyListeners();
      }
    });
  }

  void _requireValid() {
    if (!_valid) throw StateError('清算余额已失效');
  }

  void _invalidate() {
    _valid = false;
    _value = null;
    frozen = null;
    _hasError = false;
    notifyListeners();
  }
}

/// 所有已开户行共用一次目录快照。节点失败时不把部分和显示成总额。
final class OffbankBalanceSubscription extends ChangeNotifier {
  OffbankBalanceSubscription({OffbankBalances? balances})
    : _balances = balances ?? OffbankBalances.instance;
  final OffbankBalances _balances;
  final rows = <String, ({OffbankBinding offbank, OffbankBalance balance})>{};
  bool loading = false;
  bool loaded = false;
  bool failed = false;
  int _revision = 0;

  String get totalText {
    if (failed) return '查询失败';
    if (!loaded) return '—';
    var total = BigInt.zero;
    for (final row in rows.values) {
      if (row.balance.hasError) return '部分余额不可用';
      final value = row.balance.value;
      if (value == null) return '—';
      total += value;
    }
    return '${formatFen(total)} 元';
  }

  Future<bool> refresh({
    required String accountId,
    required Future<List<OffbankBinding>> Function(String) readOffbanks,
    required CitizenNetwork Function() readNetwork,
    required bool forceRefresh,
  }) async {
    final revision = ++_revision;
    loading = true;
    notifyListeners();
    try {
      final offbanks = await readOffbanks(accountId);
      if (revision != _revision) return false;
      _detach();
      for (final offbank in offbanks) {
        final cid = offbank.endpoint.cidNumber;
        if (rows.containsKey(cid)) throw StateError('清算行目录重复');
        final balance = _balances.state(
          network: readNetwork(),
          accountId: accountId,
          offbankCid: cid,
          origin: offbank.endpoint.origin,
        );
        rows[cid] = (offbank: offbank, balance: balance);
        balance.addListener(notifyListeners);
      }
      loaded = true;
      failed = false;
      notifyListeners();
      final states = rows.values.map((row) => row.balance).toList();
      await Future.wait(
        states.map((balance) => balance.load(forceRefresh: forceRefresh)),
      );
    } catch (_) {
      if (revision != _revision) return false;
      failed = true;
      _detach();
    } finally {
      if (revision == _revision) {
        loading = false;
        notifyListeners();
      }
    }
    return revision == _revision && !failed;
  }

  void _detach() {
    for (final row in rows.values) {
      row.balance.removeListener(notifyListeners);
    }
    rows.clear();
  }

  void reset() {
    _revision++;
    _detach();
    loaded = loading = failed = false;
  }

  @override
  void dispose() {
    reset();
    super.dispose();
  }
}

String pendingPaymentKey(String genesis, String offbank, String wallet) =>
    'pay:$genesis:$offbank:$wallet';

// 已记账回执按原请求独立保存，不占用本行待核实付款的位置。
String _receiptPrefix(String wallet, String genesis, String offbank) =>
    'receipt:$wallet:$genesis:$offbank:';

Future<void> _clearReceipts(String prefix) async {
  final prefs = await SharedPreferences.getInstance();
  for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
    if (!await prefs.remove(key)) throw StateError('付款回执清理失败');
  }
}

class OffbankReceipt {
  const OffbankReceipt(this.genesis, this.offbank, this.wallet, this.requestId);

  final String genesis, offbank, wallet, requestId;

  String get _key => '${_receiptPrefix(wallet, genesis, offbank)}$requestId';

  Map<String, dynamic>? read(SharedPreferences prefs) {
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    final charge = jsonDecode(raw);
    if (charge is! Map<String, dynamic>) {
      throw const FormatException('付款回执格式无效');
    }
    _validate(charge);
    return charge;
  }

  void _validate(Map<String, dynamic> charge) {
    checkOffbankCharge(
      charge,
      requestId,
      fundingFen(charge['amount']),
      fundingFen(charge['fee']),
      sameOffbank: false,
    );
  }

  // 首次付款与断网恢复都先保存已核验回执，再解除原请求占用。
  Future<void> save(
    SharedPreferences prefs,
    Map<String, dynamic> charge,
  ) async {
    _validate(charge);
    final previous = read(prefs);
    if (previous != null) {
      for (final field in ['receiptId', 'paidAtMs', 'amount', 'fee']) {
        if (previous[field] != charge[field]) {
          throw const FormatException('原付款回执不一致');
        }
      }
      if (previous['settlement'] == 'settled' &&
          charge['settlement'] != 'settled') {
        throw const FormatException('结算状态回退');
      }
    }
    if (!await prefs.setString(_key, jsonEncode(charge))) {
      throw StateError('付款回执保存失败');
    }
  }

  // 以银行流水核对原请求，即使本机没有缓存也可查单。
  void verify(Map<String, dynamic> charge, Map<String, dynamic> entry) {
    checkOffbankCharge(
      charge,
      requestId,
      fundingFen(entry['amount']),
      fundingFen(entry['fee']),
      sameOffbank: false,
    );
    if (entry['type'] != 'debit' ||
        entry['requestId'] != requestId ||
        entry['counterpartyOffbankCid'] == offbank ||
        entry['counterpartyOffbankCid'] == null ||
        entry['receiptId'] != charge['receiptId'] ||
        entry['fee'] != charge['fee']) {
      throw const FormatException('银行回执与流水不符');
    }
  }

  Future<String> query(OffbankRpc rpc, Map<String, dynamic> entry) async {
    final session = rpc.session!;
    if (session.genesis != genesis ||
        session.offbank != offbank ||
        session.wallet != wallet) {
      throw StateError('付款行会话不符');
    }
    final prefs = await SharedPreferences.getInstance();
    final charge = await rpc.receipt(offbank, requestId);
    if (charge == null) throw StateError('结算状态待核实');
    verify(charge, entry);
    await save(prefs, charge);
    return charge['settlement'] as String;
  }
}

/// 扫码页和流水页共用原单查询。跨行已记账后转由流水跟踪最终结算。
Future<String?> recoverOffbankPayment(OffbankRpc rpc, String id) async {
  final session = rpc.session!;
  final offbank = session.offbank;
  final key = pendingPaymentKey(session.genesis, offbank, session.wallet);
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString(key);
  if (saved == null) return null;
  final row = jsonDecode(saved) as Map;
  final target = row['recipientOffbank'];
  if (target is! String ||
      target.isEmpty ||
      !isCitizenAccountId(row['recipient'] as String) ||
      row['requestId'] != id ||
      !fundingId(id)) {
    throw const FormatException('原付款信息无效');
  }
  String message;
  try {
    final result = await rpc.receipt(offbank, id);
    if (result == null) return null;
    checkOffbankCharge(
      result,
      id,
      fundingFen(row['amount']),
      fundingFen(row['maxFee']),
      sameOffbank: offbank == target,
    );
    if (offbank != target) {
      if (prefs.getString(key) != saved) return null;
      await OffbankReceipt(
        session.genesis,
        offbank,
        session.wallet,
        id,
      ).save(prefs, result);
    }
    message = '原付款成功';
  } on OffbankRefusal catch (e) {
    // 鉴权失败、请求冲突、未找到和处理中均不能证明未付款。
    if (!const {-32021, -32033, -32037}.contains(e.code)) rethrow;
    message = e.message;
  }
  if (prefs.getString(key) != saved || !await prefs.remove(key)) return null;
  return message;
}

Future<OffbankRpc> authenticatedOffbank(
  BuildContext context,
  OffbankDirectory directory,
  OffbankNodeEndpoint offbank,
  String wallet,
) async {
  final session = OffbankSession.forWallet(
    directory.network.genesisHash,
    offbank.cidNumber,
    wallet,
    offbank.origin,
  );
  await session.login(context, directory);
  if (!session.active || !context.mounted) throw StateError('银行登录未完成');
  return OffbankRpc(offbank.origin, session: session);
}

class PettyWalletPage extends StatefulWidget {
  const PettyWalletPage({super.key, required this.accountId});
  final String accountId;
  @override
  State<PettyWalletPage> createState() => _PettyWalletPageState();
}

class _PettyWalletPageState extends State<PettyWalletPage> {
  late final _offbank = OffbankBalanceSubscription(
    balances: context.read<OffbankBalances?>(),
  );
  late final _directory =
      context.read<OffbankDirectory?>() ??
      OffbankDirectory(chain: context.read<CitizenSdk>());
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(PettyWalletPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId) {
      _offbank.reset();
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _offbank.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await _offbank.refresh(
      accountId: widget.accountId,
      readOffbanks: (wallet) async {
        final bindings=await _directory.opened(wallet);
        if (!mounted || widget.accountId!=wallet) return bindings;
        await Future.wait(bindings.map((binding){
          final endpoint=binding.endpoint;
          return OffbankSession.forWallet(_directory.network.genesisHash,
            endpoint.cidNumber,wallet,endpoint.origin).restore(_directory,endpoint);
        }));
        return bindings;
      },
      readNetwork: () => context.read<CitizenNetwork>(),
      forceRefresh: true,
    );
  }

  // 用户从本行卡片生成普通收款码，码标识与银行付款挑战相互独立。
  Future<void> _receive(OffbankBinding offbank) async {
    if (_busy) return;
    setState(() => _busy = true);
    final wallet = widget.accountId;
    final cid = offbank.endpoint.cidNumber;
    try {
      BigInt? amount;
      final fen = await showDialog<BigInt>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('收款码'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('收款行 $cid'),
                TextField(
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [const ThousandSeparatorFormatter()],
                  decoration: const InputDecoration(labelText: '收款金额（元）'),
                  onChanged: (text) => update(() => amount = parseFen(text)),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: (amount ?? BigInt.zero) > BigInt.zero
                    ? () => Navigator.pop(dialog, amount)
                    : null,
                child: const Text('生成收款码'),
              ),
            ],
          ),
        ),
      );
      if (fen == null || !mounted || widget.accountId != wallet) return;
      final sdk = context.read<CitizenSdk>();
      final current = await _directory.current(wallet, cid);
      if (current == null || !current.endpoint.sameTarget(offbank.endpoint)) {
        throw StateError('收款行已变化');
      }
      final random = Random.secure();
      final value = formatFen(fen, group: false);
      final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 120;
      final code = await sdk.encodeDocument(
        CitizenQrContent.userTransfer(
          requestId: List.generate(
            16,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join(),
          expiresAt: BigInt.from(expires),
          accountId: wallet,
          amount: value,
          symbol: 'GMB',
          offbankCidNumber: cid,
        ),
      );
      if (!mounted || widget.accountId != wallet) return;
      final end = DateTime.fromMillisecondsSinceEpoch(expires * 1000);
      final until = [
        end.hour,
        end.minute,
        end.second,
      ].map((part) => part.toString().padLeft(2, '0')).join(':');
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text('收款 $value 元'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('收款行 $cid'),
              AppQrImage(qr: sdk, data: code.canonicalText, size: 240),
              Text('有效至 $until'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法生成收款码，请刷新开户行')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inspect(OffbankBinding offbank, bool? authorizations) async {
    if (_busy) return;
    final wallet = widget.accountId;
    setState(() => _busy = true);
    try {
      final rpc = await authenticatedOffbank(
        context,
        _directory,
        offbank.endpoint,
        wallet,
      );
      if (!mounted || widget.accountId != wallet) return;
      if (authorizations != null) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OffbankRecords(
              offbank: offbank,
              wallet: wallet,
              rpc: rpc,
              authorizations: authorizations,
            ),
          ),
        );
      }
      if (mounted && widget.accountId == wallet) await _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法查询本行账户')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _act(OffbankOperation op, [OffbankBinding? selected]) async {
    if (_busy) return;
    setState(() => _busy = true);
    final id = widget.accountId;
    try {
      if (op == OffbankOperation.open) {
        final opened = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => OffbankSearchPage(
              directory: _directory,
              opened: _offbank.rows.keys.toSet(),
              buildForm: (bank, onSubmitting) => Padding(
                padding: const EdgeInsets.all(16),
                child: _DepositForm(
                  accountId: id,
                  directory: _directory,
                  offbank: (endpoint: bank.endpoint, title: bank.fullName),
                  opening: true,
                  onSubmitting: onSubmitting,
                ),
              ),
            ),
          ),
        );
        if (opened == true && mounted && widget.accountId == id) {
          await _refresh();
        }
        return;
      }
      final offbank = selected!;
      final cid = offbank.endpoint.cidNumber;
      if (op == OffbankOperation.close) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('确认销户'),
            content: Text('${offbank.title}\n$cid'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('销户'),
              ),
            ],
          ),
        );
        if (!mounted || id != widget.accountId || confirmed != true) return;
        final current = await _directory.current(id, cid);
        if (!mounted || id != widget.accountId) return;
        if (current == null || !offbank.endpoint.sameTarget(current.endpoint)) {
          throw StateError('清算行已变化，请刷新');
        }
        final rpc = await authenticatedOffbank(
          context,
          _directory,
          offbank.endpoint,
          id,
        );
        final approval = await rpc.prepare(cid, null);
        if (!mounted || id != widget.accountId) return;
        final network = context.read<CitizenNetwork>();
        await OnchainOffbankChain(
          transactions: context.read<CitizenSdk>(),
        ).submit(
          context,
          op,
          id,
          cid,
          approval: approval.approval,
          expectedNonce: approval.nonce,
        );
        await OffbankBalances.instance.forget(id, network, cid);
      } else {
        final ok = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => op == OffbankOperation.withdraw
                ? WithdrawPage(
                    accountId: id,
                    directory: _directory,
                    offbank: offbank,
                  )
                : DepositPage(
                    accountId: id,
                    directory: _directory,
                    offbank: offbank,
                  ),
          ),
        );
        if (ok != true) return;
      }
      if (mounted && widget.accountId == id) await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e is StateError ? e.message : '操作未完成，请刷新后重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(Language.of(context).pettyWallet)),
    body: SafeArea(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: ListenableBuilder(
          listenable: _offbank,
          builder: (context, _) {
            final rows = _offbank.rows.values.toList();
            final gap = AppLayout.scaled(context, AppLayout.spaceMd);
            return CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gap, gap, gap, 0),
                  sliver: SliverToBoxAdapter(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(20, 12, 16, 20),
                      decoration: AppTheme.cardDecoration(
                        radius: AppTheme.radiusLg,
                      ).copyWith(color: AppTheme.primary),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  '总余额',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: AppTheme.primary,
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => _act(OffbankOperation.open),
                                child: const Text('开户'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Text(
                              _offbank.totalText,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: AppLayout.scaled(context, 38),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gap, gap, gap, 0),
                  sliver: SliverToBoxAdapter(
                    child: Text(
                      '开户的银行',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ),
                if (rows.isEmpty &&
                    _offbank.loaded &&
                    !_offbank.loading &&
                    !_offbank.failed)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        '尚未开户',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                if (rows.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gap, 0, gap, gap),
                    sliver: SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final offbank = row.offbank;
                        final cid = offbank.endpoint.cidNumber;
                        final address = citizenCc58FromAccountIdBytes(
                          row.balance.network,
                          deriveInstitutionClearingAccountId(
                            row.balance.network,
                            cid,
                          ),
                        );
                        final amount = row.balance.value;
                        return Container(
                          key: ValueKey(cid),
                          margin: EdgeInsets.only(top: gap),
                          padding: const EdgeInsets.all(16),
                          decoration: AppTheme.cardDecoration(
                            radius: AppTheme.radiusLg,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                offbank.title,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 6),
                              SelectableText('CID 号  $cid'),
                              const SizedBox(height: 6),
                              SelectableText('清算账户  $address'),
                              const SizedBox(height: 14),
                              Text(
                                row.balance.hasError
                                    ? '余额不可用'
                                    : amount == null
                                    ? '—'
                                    : '${formatFen(amount)} 元',
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                              if (row.balance.frozen != null &&
                                  !row.balance.hasError)
                                Text('冻结 ${formatFen(row.balance.frozen!)} 元'),
                              Wrap(
                                children: [
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _receive(offbank),
                                    child: const Text('收款码'),
                                  ),
                                  if (row.balance.hasError)
                                    TextButton(
                                      onPressed: _busy
                                          ? null
                                          : () => _inspect(offbank, null),
                                      child: const Text('登录查询'),
                                    ),
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _inspect(offbank, false),
                                    child: const Text('流水'),
                                  ),
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _inspect(offbank, true),
                                    child: const Text('授权管理'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  for (final action in const [
                                    (OffbankOperation.deposit, '充值'),
                                    (OffbankOperation.withdraw, '提现'),
                                    (OffbankOperation.close, '销户'),
                                  ])
                                    Expanded(
                                      child: TextButton(
                                        onPressed: _busy
                                            ? null
                                            : () => _act(action.$1, offbank),
                                        child: Text(
                                          action.$2,
                                          style:
                                              action.$1 ==
                                                  OffbankOperation.close
                                              ? TextStyle(
                                                  color: Theme.of(
                                                    context,
                                                  ).colorScheme.error,
                                                )
                                              : null,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

/// 本人流水与授权列表只读本行快照。
class OffbankRecords extends StatefulWidget {
  const OffbankRecords({
    super.key,
    required this.offbank,
    required this.wallet,
    required this.rpc,
    required this.authorizations,
  });
  final OffbankBinding offbank;
  final String wallet;
  final OffbankRpc rpc;
  final bool authorizations;
  @override
  State<OffbankRecords> createState() => _OffbankRecordsState();
}

class _OffbankRecordsState extends State<OffbankRecords> {
  final rows = <String, Map<String, dynamic>>{};
  String? next, pendingId;
  bool busy = false, failed = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool more = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final offbank = widget.offbank.endpoint.cidNumber;
      final prefs = widget.authorizations
          ? null
          : await SharedPreferences.getInstance();
      if (!more && !widget.authorizations) {
        final key = pendingPaymentKey(
          widget.rpc.session!.genesis,
          offbank,
          widget.wallet,
        );
        final raw = prefs!.getString(key);
        if (!mounted) return;
        pendingId = raw == null
            ? null
            : (jsonDecode(raw) as Map)['requestId'] as String;
      }
      final page = await widget.rpc.page(
        offbank,
        authorizations: widget.authorizations,
        cursor: more ? next : null,
      );
      final values = <String, Map<String, dynamic>>{};
      for (final item in page.items) {
        final id = item[widget.authorizations ? 'authorizationId' : 'entryId'];
        if (id is! String ||
            id.isEmpty ||
            values.containsKey(id) ||
            (more && rows.containsKey(id))) {
          throw const FormatException('流水标识错误');
        }
        if (widget.authorizations) {
          if (!fundingId(id) ||
              !const {'active', 'revoked', 'expired'}.contains(item['state'])) {
            throw const FormatException('授权状态错误');
          }
          final info = reviewStoredAuthorization(
            item['payload'],
            widget.rpc.session!.genesis,
            widget.wallet,
            offbank,
            id,
          );
          values[id] = {'state': item['state'], 'label': info};
        } else {
          const types = {
            'deposit': '充值',
            'withdraw': '提现',
            'debit': '付款',
            'credit': '收款',
            'freeze': '冻结',
            'release': '解冻',
            'refund': '退款',
          };
          final type = types[item['type']];
          final at = item['postedAtMs'];
          if (type == null || at is! int || at < 1 || at > 253402300799999) {
            throw const FormatException('流水格式错误');
          }
          final account = item['counterpartyAccountId'];
          final offbankId = item['counterpartyOffbankCid'];
          final request = item['requestId'];
          final original = item['originalReceiptId'];
          if ((account != null &&
                  (account is! String || !isCitizenAccountId(account))) ||
              (offbankId != null &&
                  (offbankId is! String || offbankId.isEmpty)) ||
              (request != null && !fundingId(request)) ||
              (item['receiptId'] != null && !fundingId(item['receiptId'])) ||
              (original != null && !fundingId(original)) ||
              (item['type'] == 'refund' && original == null)) {
            throw const FormatException('流水关联信息错误');
          }
          OffbankReceipt? receipt;
          String? settlement;
          if (item['type'] == 'debit' &&
              offbankId != null &&
              offbankId != offbank &&
              request is String &&
              fundingId(item['receiptId'])) {
            receipt = OffbankReceipt(
              widget.rpc.session!.genesis,
              offbank,
              widget.wallet,
              request,
            );
            try {
              final cached = receipt.read(prefs!);
              if (cached != null) {
                receipt.verify(cached, item);
                settlement = cached['settlement'] as String;
              }
            } on FormatException {
              // 缓存与流水不符时不展示未经核实的状态。
            }
          }
          values[id] = {
            'state': type,
            if (receipt != null) ...{
              'tracking': receipt,
              'entry': item,
              'settlement': settlement,
            },
            if (receipt == null && item['settlementBlocked'] == true) 'entry': item,
            'label':
                '${formatFen(fundingFen(item['amount']))} 元 · 手续费 ${formatFen(fundingFen(item['fee']))} 元\n${DateTime.fromMillisecondsSinceEpoch(at).toLocal()}'
                '${offbankId == null ? "" : "\n对手行 $offbankId"}'
                '${account == null ? "" : "\n对手账户 $account"}'
                '${request == null ? "" : "\n请求号 $request"}'
                '${original == null ? "" : "\n原回执 $original"}',
            'receipt': item['receiptId'],
          };
        }
      }
      if (mounted) {
        setState(() {
          if (!more) rows.clear();
          rows.addAll(values);
          next = page.next;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _settlement(Map<String, dynamic> row) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final receipt = row['tracking'] as OffbankReceipt;
      final state = await receipt.query(
        widget.rpc,
        row['entry'] as Map<String, dynamic>,
      );
      if (mounted) setState(() => row['settlement'] = state);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法核实结算状态')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _reauthorize(Map<String, dynamic> row) async {
    if (busy) return;
    setState(() => busy = true);
    final sdk = context.read<CitizenSdk>();
    final entry = row['entry'] as Map<String, dynamic>;
    final bank = widget.offbank.endpoint.cidNumber;
    try {
      final material = await sdk.reviewOffbankPay(
        wallet: widget.wallet,
        offbankCid: bank,
        recipientOffbankCid: entry['counterpartyOffbankCid'] as String? ?? bank,
        recipientAccountId: entry['counterpartyAccountId'] as String,
        amount: fundingFen(entry['amount']),
        maxFee: fundingFen(entry['fee']),
        requestId: entry['requestId'] as String,
        validUntilMs: DateTime.now().millisecondsSinceEpoch + 300000,
      );
      if (!mounted) return;
      final proof = await signCitizenPayload(
        signing: sdk,
        context: context,
        accountId: widget.wallet,
        payload: material.payload,
        action: material.action,
        expiresAtSeconds: material.deadline,
        transform: CitizenSigningTransform.blake2Domain(material.domain),
      );
      await widget.rpc.reauthorize(bank, material.payload, proof);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('结算补签未完成')));
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await _load();
      }
    }
  }

  Future<void> _recover(String id) async {
    if (busy) return;
    setState(() => busy = true);
    String? message;
    try {
      message = await recoverOffbankPayment(widget.rpc, id);
    } catch (_) {
      // 保留未决记录，下次仍按原请求查询。
    }
    if (!mounted) return;
    setState(() => busy = false);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message ?? '原付款尚未核实')));
    if (message != null) await _load();
  }

  Future<void> _revoke(String id, String label) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final offbank = widget.offbank.endpoint.cidNumber;
      final current = await widget.rpc.authorization(offbank, id);
      if (!mounted || current?['state'] != 'active') return;
      await context.read<CancelMandate>()(
        context,
        offbank,
        widget.wallet,
        id,
        label,
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请刷新核对原授权状态')));
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await _load();
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.authorizations ? '授权管理' : '账户流水')),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ListTile(
            title: Text(widget.offbank.title),
            subtitle: Text(widget.offbank.endpoint.cidNumber),
          ),
          if (pendingId case final id?)
            ListTile(
              title: const Text('查询原付款'),
              subtitle: Text(id),
              onTap: busy ? null : () => _recover(id),
            ),
          for (final row in rows.entries)
            ListTile(
              title: Text(
                widget.authorizations
                    ? switch (row.value['state']) {
                        'active' => '持续授权',
                        'expired' => '已到期',
                        _ => '已撤销',
                      }
                    : switch (row.value['settlement']) {
                        'pending' => '付款 · 已记账，待结算',
                        'settled' => '付款 · 已最终结算',
                        _ => row.value['state'] as String,
                      },
              ),
              subtitle: SelectableText(
                '${row.value['label']}\n${row.value['receipt'] ?? row.key}',
              ),
              trailing: widget.authorizations && row.value['state'] == 'active'
                  ? TextButton(
                      onPressed: busy
                          ? null
                          : () => _revoke(row.key, row.value['label']),
                      child: const Text('撤销'),
                    )
                  : row.value['entry'] is Map &&
                        (row.value['entry'] as Map)['settlementBlocked'] == true
                  ? TextButton(
                      onPressed: () => _reauthorize(row.value),
                      child: const Text('补签结算'),
                    )
                  : row.value['tracking'] != null
                  ? TextButton(
                      onPressed: busy ? null : () => _settlement(row.value),
                      child: const Text('查询结算'),
                    )
                  : null,
            ),
          if (busy)
            const LinearProgressIndicator()
          else if (failed || next != null)
            TextButton(
              onPressed: () => _load(more: next != null),
              child: Text(failed ? '重试' : '加载更多'),
            )
          else if (rows.isEmpty)
            const Center(child: Text('暂无记录')),
        ],
      ),
    ),
  );
}

class DepositPage extends StatelessWidget {
  const DepositPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.offbank,
    this.opening = false,
  });

  /// L3 用户的规范 AccountId，用于读取绑定和签名。 / L3 user's specification AccountId is used to read binding and signature.
  final String accountId;
  final bool opening;
  final OffbankDirectory directory;
  final OffbankBinding offbank;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(opening ? '开户' : Language.of(context).reviewDepositToOffbank),
    ),
    body: SingleChildScrollView(
      padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
      child: _DepositForm(
        accountId: accountId,
        directory: directory,
        offbank: offbank,
        opening: opening,
      ),
    ),
  );
}

class _DepositForm extends StatefulWidget {
  const _DepositForm({
    required this.accountId,
    required this.directory,
    required this.offbank,
    required this.opening,
    this.onSubmitting,
  });

  final String accountId;
  final OffbankDirectory directory;
  final OffbankBinding offbank;
  final bool opening;
  final ValueChanged<bool>? onSubmitting;

  @override
  State<_DepositForm> createState() => _DepositFormState();
}

class _DepositFormState extends State<_DepositForm> {
  final TextEditingController _depositAmountCtrl = TextEditingController();
  bool _depositSubmitting = false;
  BigInt? _depositFeeFen;

  @override
  void dispose() {
    _depositAmountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        widget.opening
            ? widget.offbank.title
            : Language.of(context).transferFundsInto(widget.offbank.title),
        style: const TextStyle(color: Colors.grey),
      ),
      if (widget.opening) ...[
        SelectableText('CID 号  ${widget.offbank.endpoint.cidNumber}'),
        SelectableText(
          '清算账户  ${citizenCc58FromAccountIdBytes(widget.directory.network, deriveInstitutionClearingAccountId(widget.directory.network, widget.offbank.endpoint.cidNumber))}',
        ),
      ],
      SizedBox(height: AppLayout.scaled(context, 16)),
      TextField(
        controller: _depositAmountCtrl,
        enabled: !_depositSubmitting,
        onChanged: (_) => setState(() => _depositFeeFen = null),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [const ThousandSeparatorFormatter()],
        decoration: InputDecoration(
          labelText: widget.opening
              ? "首次充值金额（元，可选）"
              : Language.of(context).walletDepositAmountYuan,
          hintText: Language.of(context).uiForExample,
        ),
      ),
      SizedBox(height: AppLayout.scaled(context, 24)),
      FilledButton(
        onPressed: _depositSubmitting ? null : _depositSubmit,
        child: _depositSubmitting
            ? SizedBox(
                width: AppLayout.scaled(context, 20),
                height: AppLayout.scaled(context, 20),
                child: const CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(
                widget.opening
                    ? '开户并登录本行'
                    : Language.of(context).walletConfirmDeposit,
              ),
      ),
      SizedBox(height: AppLayout.scaled(context, 12)),
      Text(
        _depositFeeFen == null
            ? Language.of(context).readTheOnChain
            : Language.of(
                context,
              ).estimatedOnChainFee((formatFen(_depositFeeFen!)).toString()),
        style: TextStyle(
          fontSize: AppLayout.scaled(context, 12),
          color: Colors.grey,
        ),
      ),
    ],
  );

  Future<void> _depositSubmit() async {
    if (_depositSubmitting) return;
    final amountFen = widget.opening && _depositAmountCtrl.text.trim().isEmpty
        ? BigInt.zero
        : parseFen(_depositAmountCtrl.text);
    if (amountFen == null ||
        amountFen.bitLength > 128 ||
        amountFen.isNegative ||
        (!widget.opening && amountFen == BigInt.zero)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).walletEnterAValidDeposit)),
      );
      return;
    }

    setState(() {
      _depositSubmitting = true;
      _depositFeeFen = null;
    });
    widget.onSubmitting?.call(true);
    try {
      final cid = widget.offbank.endpoint.cidNumber;
      final latest = await widget.directory.current(widget.accountId, cid);
      if (!mounted) return;
      if (widget.opening) {
        if (latest != null) throw StateError('该行已开户');
        final endpoint = await widget.directory.fetchEndpoint(cid);
        if (!mounted) return;
        if (endpoint == null || !widget.offbank.endpoint.sameTarget(endpoint)) {
          throw StateError('清算行已变化，请重新选择');
        }
      } else if (latest == null ||
          !widget.offbank.endpoint.sameTarget(latest.endpoint)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('清算行已变化，请重新确认')));
        return;
      }
      final sdk = context.read<CitizenSdk>();
      final fees = amountFen == BigInt.zero
          ? await sdk.getFeeSnapshot()
          : await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _depositFeeFen = fees.feeFen);
      Future<void> Function()? finishLogin;
      if (widget.opening) {
        final endpoint = widget.offbank.endpoint;
        final session = OffbankSession.forWallet(
          widget.directory.network.genesisHash,cid,widget.accountId,endpoint.origin,
        );
        finishLogin = await session._prepareLogin(context,widget.directory,endpoint);
        if (!mounted) return;
        if (finishLogin == null) throw StateError('开户登录签署未完成');
      }
      final chain = OnchainOffbankChain(transactions: sdk);
      final hash = await chain.submit(
        context,
        widget.opening ? OffbankOperation.open : OffbankOperation.deposit,
        widget.accountId,
        cid,
        amount: amountFen,
      );
      if (finishLogin != null) {
        try {
          await finishLogin();
        } catch (_) {
          // 链上已开户，重入时凭设备钥恢复银行暂存的会话授权。
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('已开户，登录待重试')));
            Navigator.pop(context,true);
          }
          return;
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.opening
                ? '开户成功'
                : Language.of(context).walletDepositSubmittedTransaction(
                    (_depositShort(hash)).toString(),
                  ),
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletDepositFailed((e).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _depositSubmitting = false);
        widget.onSubmitting?.call(false);
      }
    }
  }

  static String _depositShort(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}

// 填写并执行当前清算行存款提现，按SDK链报价展示费用。 / Fill in and execute the current offbank deposit withdrawal, and display the fee according to the SDK chain quotation.

/// 提现将完整本金转入自持钱包，清算存款承担本金及执行费。 / A withdrawal sends full principal to the wallet and debits principal and fee from the deposit.
///
/// `withdraw(amount)` 只签到账本金，执行费按 SDK 读取的链上报价预检。 / Only the principal is signed, with the execution fee checked against the SDK quote.
/// 签名前重新核对当前绑定，并向该行节点刷新存款余额。 / Recheck the bank binding and refresh the deposit balance before signing.
class WithdrawPage extends StatefulWidget {
  const WithdrawPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.offbank,
  });

  /// L3 用户链账户主键(0x+64hex):由 CitizenSDK 分流签名并构造 signerPublicKey。 / L3 User chain account primary key (0x+64hex): Signed and constructed by CitizenSDK.
  final String accountId;
  final OffbankDirectory directory;
  final OffbankBinding offbank;

  @override
  State<WithdrawPage> createState() => _WithdrawPageState();
}

class _WithdrawPageState extends State<WithdrawPage> {
  final TextEditingController _withdrawAmountCtrl = TextEditingController();
  bool _withdrawSubmitting = false;
  BigInt? _withdrawFeeFen;
  late OffbankBinding? _withdrawBinding = widget.offbank;
  OffbankBalance? _withdrawBalance;

  @override
  void initState() {
    super.initState();
    _setOffbank(widget.offbank);
  }

  void _setOffbank(OffbankBinding? offbank) {
    _withdrawBalance?.removeListener(_withdrawChanged);
    _withdrawBinding = offbank;
    final balance = offbank == null
        ? null
        : OffbankBalances.instance.state(
            network: context.read<CitizenNetwork>(),
            accountId: widget.accountId,
            offbankCid: offbank.endpoint.cidNumber,
            origin: offbank.endpoint.origin,
          );
    _withdrawBalance = balance;
    balance?.addListener(_withdrawChanged);
    if (balance != null) unawaited(balance.load());
  }

  void _withdrawChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _withdrawBalance?.removeListener(_withdrawChanged);
    _withdrawAmountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).reviewWithdrawFromOffbank),
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_withdrawBinding case final offbank?) Text(offbank.title),
            _buildBalanceLine(),
            SizedBox(height: AppLayout.scaled(context, 16)),
            TextField(
              controller: _withdrawAmountCtrl,
              enabled: !_withdrawSubmitting,
              onChanged: (_) => setState(() => _withdrawFeeFen = null),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [const ThousandSeparatorFormatter()],
              decoration: InputDecoration(
                labelText: Language.of(context).walletWithdrawalAmountYuan,
                hintText: Language.of(context).uiForExample2158,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 24)),
            FilledButton(
              onPressed: _withdrawSubmitting ? null : _withdrawSubmit,
              child: _withdrawSubmitting
                  ? SizedBox(
                      width: AppLayout.scaled(context, 20),
                      height: AppLayout.scaled(context, 20),
                      child: const CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(Language.of(context).walletConfirmWithdrawal),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Text(
              _withdrawFeeFen == null
                  ? Language.of(context).readTheOnChain
                  : Language.of(context).estimatedOnChainFee(
                      (formatFen(_withdrawFeeFen!)).toString(),
                    ),
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: Colors.grey,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBalanceLine() {
    final balance = _withdrawBalance;
    if (balance == null) {
      return Text(
        Language.of(context).walletOffbankDepositBalance,
        style: TextStyle(color: Colors.grey),
      );
    }
    if (balance.hasError && balance.value == null) {
      return Text(
        Language.of(context).walletBalanceLookupFailedThe,
        style: TextStyle(color: Colors.red),
      );
    }
    if (balance.value == null) {
      return Text(
        Language.of(context).walletLookingUpTheOffbank,
        style: TextStyle(color: Colors.grey),
      );
    }
    return Text(
      Language.of(
        context,
      ).walletCurrentOffbankDeposit((formatFen(balance.value!)).toString()),
      style: TextStyle(fontSize: AppLayout.scaledValue(14)),
    );
  }

  Future<void> _withdrawSubmit() async {
    if (_withdrawSubmitting) return;
    final amountFen = parseFen(_withdrawAmountCtrl.text);
    if (amountFen == null ||
        amountFen.bitLength > 128 ||
        amountFen <= BigInt.zero) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).walletEnterAValidWithdrawal),
        ),
      );
      return;
    }

    setState(() {
      _withdrawSubmitting = true;
      _withdrawFeeFen = null;
    });
    try {
      final cid = widget.offbank.endpoint.cidNumber;
      final latest = await widget.directory.current(widget.accountId, cid);
      if (!mounted) return;
      if (latest != null && latest.endpoint.cidNumber != cid) {
        throw StateError('清算账户不匹配');
      }
      if (latest == null ||
          _withdrawBinding?.endpoint.sameTarget(latest.endpoint) != true) {
        setState(() => _setOffbank(latest));
        final message = latest == null ? '该行尚未开户' : '清算行已变化，请重新确认';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }

      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _withdrawFeeFen = fees.feeFen);
      final rpc = await authenticatedOffbank(
        context,
        widget.directory,
        latest.endpoint,
        widget.accountId,
      );
      final balance = await _withdrawBalance!.refresh();
      if (!mounted) return;
      if (amountFen + fees.feeFen > balance) {
        throw StateError('零钱包余额不足以支付提现本金和手续费');
      }
      final chain = OnchainOffbankChain(transactions: sdk);
      final approval = await rpc.prepare(cid, amountFen);
      if (!mounted) return;
      final hash = await chain.submit(
        context,
        OffbankOperation.withdraw,
        widget.accountId,
        cid,
        amount: amountFen,
        approval: approval.approval,
        expectedNonce: approval.nonce,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletWithdrawalSubmittedTransaction(
              (_withdrawShort(hash)).toString(),
            ),
          ),
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletWithdrawalFailed((e).toString()),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _withdrawSubmitting = false);
    }
  }

  static String _withdrawShort(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}
