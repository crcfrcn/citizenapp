// 管理清算行目录和多行开户，并通过 SDK 执行清算业务链上调用。

import 'dart:convert';

import 'package:citizen_citizen/data.dart'
    show
        deriveInstitutionClearingAccountId,
        deriveInstitutionPayAccountId,
        deriveInstitutionMainAccountId;
import 'package:citizen_citizen/institution.dart'
    show Institution, InstitutionRepository;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 目录和展示快照共用链上登记的清算行 HTTPS 源站。
String _offbankOrigin(String domain, int port) {
  if (domain.isEmpty || port < 1 || port > 65535) {
    throw const FormatException('清算行域名或端口无效');
  }
  return Uri(scheme: 'https', host: domain, port: port).toString();
}

/// 清算行节点链上声明。 / Declaration on the node chain of the liquidation line.
///
/// 该结构直接解码 finalized 链状态 / The structure directly decodes the finalized chain state.
/// `Offbank::OffbankNodes[cid_number]`。
class OffbankNodeEndpoint {
  const OffbankNodeEndpoint({
    required this.cidNumber,
    required this.peerId,
    required this.rpcDomain,
    required this.rpcPort,
    required this.registeredAt,
    required this.registeredBy,
    this.registrationId,
  });

  final String cidNumber;
  final String peerId;
  final String rpcDomain;
  final int rpcPort;
  final int registeredAt;
  final String registeredBy;
  final String? registrationId;

  String get origin => _offbankOrigin(rpcDomain, rpcPort);

  bool sameTarget(OffbankNodeEndpoint other) =>
      cidNumber == other.cidNumber &&
      peerId == other.peerId &&
      rpcDomain == other.rpcDomain &&
      rpcPort == other.rpcPort &&
      registeredAt == other.registeredAt &&
      registeredBy == other.registeredBy &&
      registrationId == other.registrationId;
}

/// 节点来自已验证区块。名称只供展示，不参与路由或授权。 / The node comes from the verified block. The name is for display only, and does not participate in routing or authorization.
typedef OffbankBinding = ({OffbankNodeEndpoint endpoint, String title});

/// 链上清算行声明与 finalized 机构快照的组合结果。 / The combination result of the on-chain offbank line statement and the finalized institutional snapshot.
class OffbankCandidate {
  const OffbankCandidate({
    required this.network,
    required this.cidNumber,
    required this.fullName,
    required this.shortName,
    required this.areaPath,
    required this.endpoint,
  });

  final String cidNumber;
  final CitizenNetwork network;
  final String fullName;
  final String? shortName;
  final String areaPath;
  final OffbankNodeEndpoint endpoint;

  String get displayTitle {
    final shortLabel = shortName?.trim() ?? '';
    if (shortLabel.isNotEmpty) return shortLabel;
    final fullLabel = fullName.trim();
    return fullLabel.isEmpty ? cidNumber : fullLabel;
  }

  /// 机构账户由链统一派生规则确定。 / Institutional accounts are determined by chain unified derived rules.
  String get offbankAddress => citizenCc58FromAccountIdBytes(
    network,
    deriveInstitutionClearingAccountId(network, cidNumber),
  );

  String get mainAccountId => citizenAccountIdFromBytes(
    deriveInstitutionMainAccountId(network, cidNumber),
  );

  String get payAccountId => citizenAccountIdFromBytes(
    deriveInstitutionPayAccountId(network, cidNumber),
  );
}

/// CitizenApp 清算行目录服务。 / CitizenApp offbank line directory service.
///
/// 搜索、端点和用户绑定状态全部来自 finalized 链状态；机构目录只补充名称与行政区 / The search, endpoint and user binding status all come from the finalized chain status; the institutional directory only supplements the name and administrative region.
/// 展示，不参与清算行资格判断。关键操作每次重新读链，不保留长 TTL 权限缓存。 / Display, do not participate in the qualification judgment of the liquidation offbank. The key operation rereads the chain every time, and does not keep the long TTL permission cache.
class OffbankDirectory {
  final CitizenNetwork? _network;
  final CitizenSdk? _chain;
  CitizenNetwork get network => _network ?? (throw StateError("未提供所属网络"));
  OffbankDirectory({
    CitizenSdk? chain,
    CitizenNetwork? network,
    InstitutionRepository? institutionRepository,
    Future<CitizenBlockRef> Function()? getFinalizedHead,
    Future<CitizenRuntimeContext> Function(CitizenBlockRef)? getRuntimeContext,
    Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)?
    getStorage,
    Future<List<Uint8List>> Function(
      CitizenBlockRef block,
      Uint8List prefix, {
      Uint8List? startKey,
      int limit,
    })?
    getStorageKeysPaged,
    Future<List<Uint8List?>> Function(
      CitizenBlockRef block,
      List<Uint8List> keys,
    )?
    getStorageBatch,
  }) : _network = network ?? chain?.network,
       _chain = chain,
       _repository = institutionRepository,
       _getFinalizedHead =
           getFinalizedHead ??
           chain?.getFinalizedHead ??
           (() => throw StateError('未配置getFinalizedHead')),
       _getRuntimeContext =
           getRuntimeContext ??
           chain?.getRuntimeContext ??
           ((_) => throw StateError('未配置getRuntimeContext')),
       _getStorage =
           getStorage ??
           chain?.getStorage ??
           ((CitizenBlockRef block, Uint8List key) =>
               throw StateError('未配置getStorage')),
       _getStorageKeysPaged =
           getStorageKeysPaged ??
           chain?.getStorageKeysPaged ??
           ((
             CitizenBlockRef block,
             Uint8List prefix, {
             Uint8List? startKey,
             int limit = 1000,
           }) => throw StateError('未配置getStorageKeysPaged')),
       _getStorageBatch =
           getStorageBatch ??
           chain?.getStorageBatch ??
           ((CitizenBlockRef block, List<Uint8List> keys) =>
               throw StateError('未配置getStorageBatch'));
  final Future<CitizenBlockRef> Function() _getFinalizedHead;
  final Future<CitizenRuntimeContext> Function(CitizenBlockRef)
  _getRuntimeContext;
  final Future<Uint8List?> Function(CitizenBlockRef block, Uint8List key)
  _getStorage;
  final Future<List<Uint8List>> Function(
    CitizenBlockRef block,
    Uint8List prefix, {
    Uint8List? startKey,
    int limit,
  })
  _getStorageKeysPaged;
  final Future<List<Uint8List?>> Function(
    CitizenBlockRef block,
    List<Uint8List> keys,
  )
  _getStorageBatch;

  InstitutionRepository? _repository;
  InstitutionRepository get _institutionRepository =>
      _repository ??= InstitutionRepository(network: network);

  static const int _pageSize = 256;
  static const int _batchSize = 100;

  Future<List<OffbankCandidate>> search(String query) async {
    try {
      await _institutionRepository.directory.ensureSynced();
    } catch (_) {
      // 名称目录不可用时仍可按链上 CID 搜索。
    }
    final endpoints = await _fetchAllEndpoints();
    final keyword = query.trim().toLowerCase();
    final candidates = <OffbankCandidate>[];

    for (final endpoint in endpoints) {
      Institution? institution;
      try {
        institution = await _institutionRepository.getByCid(endpoint.cidNumber);
      } catch (_) {
        institution = null;
      }
      final candidate = await _candidate(endpoint, institution);
      if (keyword.isEmpty ||
          candidate.cidNumber.toLowerCase().contains(keyword) ||
          candidate.fullName.toLowerCase().contains(keyword) ||
          (candidate.shortName?.toLowerCase().contains(keyword) ?? false)) {
        candidates.add(candidate);
      }
    }

    candidates.sort((a, b) => a.cidNumber.compareTo(b.cidNumber));
    return candidates;
  }

  Future<OffbankCandidate> _candidate(
    OffbankNodeEndpoint endpoint,
    Institution? institution,
  ) async {
    var areaPath = '';
    if (institution != null) {
      try {
        areaPath = await _institutionRepository.institutionAreaPath(
          institution,
        );
      } on Exception {
        areaPath = '';
      }
    }
    return OffbankCandidate(
      network: network,
      cidNumber: endpoint.cidNumber,
      fullName: institution?.fullName ?? endpoint.cidNumber,
      shortName: institution?.shortName,
      areaPath: areaPath,
      endpoint: endpoint,
    );
  }

  /// 精确读取付款方所选收款行的链上节点声明。 / Accurately read the on-chain node declaration of the recipient bank selected by the payer.
  Future<OffbankNodeEndpoint?> fetchEndpoint(String cidNumber) async {
    final finalized = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(finalized);
    return _readEndpoint(finalized, runtime, cidNumber);
  }

  Future<Map<String, dynamic>> request(
    OffbankNodeEndpoint endpoint, String path, String body, {
    String? token, String? cookie, String? proof,
  }) async {
    final latest = await fetchEndpoint(endpoint.cidNumber);
    if (latest == null || !latest.sameTarget(endpoint)) {
      throw StateError('清算行端点已变化');
    }
    final sdk = _chain;
    final epoch = latest.registrationId;
    if (sdk == null || epoch == null) throw StateError('银行登记代次不可用');
    final raw = await sdk.offbankRequest(jsonEncode({
      'identity': {
        'genesisHash': network.genesisHash.replaceFirst(RegExp(r'^0x'), ''),
        'offbankCid': endpoint.cidNumber,
        'peerId': endpoint.peerId,
      },
      'registrationId': epoch,
      'domain': endpoint.rpcDomain,
      'port': endpoint.rpcPort,
      'path': path,
      'body': body,
      'token': token,
      'cookie': cookie,
      'proof': proof,
    }));
    final result = jsonDecode(raw) as Map<String, dynamic>;
    final reply = result['reply'];
    if (reply is! Map<String, dynamic>) {
      throw StateError(result['error'] as String? ?? '银行安全传输不可用');
    }
    return reply;
  }

  Future<OffbankNodeEndpoint?> _readEndpoint(
    CitizenBlockRef finalized,
    CitizenRuntimeContext runtime,
    String cidNumber,
  ) async {
    final key = runtime.storageKey('Offbank', 'OffbankNodes', [
      Uint8List.fromList(utf8.encode(cidNumber)),
    ]);
    final raw = await _getStorage(finalized, key);
    if (raw == null || raw.isEmpty) return null;
    final generation = await _getStorage(finalized, _registrationKey(runtime,cidNumber));
    return _decodeEndpoint(cidNumber,raw,_registrationId(generation));
  }

  Uint8List _registrationKey(CitizenRuntimeContext runtime,String cid) =>
      runtime.storageKey('Offbank','RegistrationId',[Uint8List.fromList(utf8.encode(cid))]);

  String _registrationId(Uint8List? raw) {
    if (raw==null || raw.length!=32) throw const FormatException('清算行缺少最终登记编号');
    return raw.map((byte)=>byte.toRadixString(16).padLeft(2,'0')).join();
  }

  // 同一最终块分页枚举节点并批量读取 Accounts[银行][钱包]，不受搜索页数量限制。
  Future<List<OffbankBinding>> opened(String accountId) async {
    final account = citizenAccountIdBytes(accountId);
    final block = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(block);
    final endpoints = await _endpoints(block, runtime);
    final offbanks = <OffbankNodeEndpoint>[];
    for (var i = 0; i < endpoints.length; i += _batchSize) {
      final page = endpoints.sublist(
        i,
        (i + _batchSize).clamp(0, endpoints.length),
      );
      final keys = [
        for (final e in page)
          runtime.storageKey('Offbank', 'Accounts', [
            Uint8List.fromList(utf8.encode(e.cidNumber)),
            account,
          ]),
      ];
      final values = await _getStorageBatch(block, keys);
      if (values.length != page.length) throw StateError('清算账户查询不完整');
      for (var n = 0; n < page.length; n++) {
        final raw = values[n];
        if (raw == null) continue;
        if (raw.length != 16) throw const FormatException('清算账户序号无效');
        offbanks.add(page[n]);
      }
    }
    if (offbanks.isEmpty) return [];
    try {
      await _institutionRepository.directory.ensureSynced();
    } catch (_) {
      // 名称读取失败不影响已开户事实。
    }
    return Future.wait(
      offbanks.map((endpoint) async {
        var title = endpoint.cidNumber;
        try {
          final name = (await _institutionRepository.getByCid(
            endpoint.cidNumber,
          ))?.fullName.trim();
          if (name != null && name.isNotEmpty) title = name;
        } catch (_) {}
        return (endpoint: endpoint, title: title);
      }),
    );
  }

  Future<OffbankBinding?> current(String accountId, String offbankCid) async {
    final block = await _getFinalizedHead();
    final runtime = await _getRuntimeContext(block);
    final key = runtime.storageKey('Offbank', 'Accounts', [
      Uint8List.fromList(utf8.encode(offbankCid)),
      citizenAccountIdBytes(accountId),
    ]);
    final raw = await _getStorage(block, key);
    if (raw == null) return null;
    if (raw.length != 16) throw const FormatException('清算账户序号无效');
    final endpoint = await _readEndpoint(block, runtime, offbankCid);
    if (endpoint == null) throw StateError('清算行节点不可用');
    return (endpoint: endpoint, title: offbankCid);
  }

  Future<List<OffbankNodeEndpoint>> _fetchAllEndpoints() async {
    final finalized = await _getFinalizedHead();
    return _endpoints(finalized, await _getRuntimeContext(finalized));
  }

  Future<List<OffbankNodeEndpoint>> _endpoints(
    CitizenBlockRef finalized,
    CitizenRuntimeContext runtime,
  ) async {
    final prefix = runtime.storageKey('Offbank', 'OffbankNodes');
    final keys = <Uint8List>[];
    Uint8List? startKey;
    while (true) {
      final page = await _getStorageKeysPaged(
        finalized,
        prefix,
        startKey: startKey,
        limit: _pageSize,
      );
      if (page.isEmpty) break;
      keys.addAll(page);
      if (page.length < _pageSize) break;
      startKey = page.last;
    }

    final values = <Uint8List?>[];
    for (var offset = 0; offset < keys.length; offset += _batchSize) {
      final end = (offset + _batchSize).clamp(0, keys.length);
      values.addAll(
        await _getStorageBatch(finalized, keys.sublist(offset, end)),
      );
    }
    if (values.length != keys.length) throw StateError('清算行目录不完整');
    final cids=keys.map((key)=>_decodeBlake2MapStringKey(key) ??
      (throw const FormatException('清算行目录不完整'))).toList();
    final epochs=<Uint8List?>[];
    for(var offset=0;offset<cids.length;offset+=_batchSize){
      final end=(offset+_batchSize).clamp(0,cids.length);
      epochs.addAll(await _getStorageBatch(finalized,[
        for(final cid in cids.sublist(offset,end)) _registrationKey(runtime,cid),
      ]));
    }
    if(epochs.length!=cids.length) throw const FormatException('清算行登记编号不完整');
    final out=<OffbankNodeEndpoint>[];
    for(var i=0;i<cids.length;i++){
      final raw=values[i];
      if(raw==null) throw const FormatException('清算行目录不完整');
      final endpoint=_decodeEndpoint(cids[i],raw,_registrationId(epochs[i]));
      if(endpoint==null) throw const FormatException('清算行节点无效');
      out.add(endpoint);
    }
    return out;
  }

  OffbankNodeEndpoint? _decodeEndpoint(String cidNumber,Uint8List raw,String registrationId) {
    var offset = 0;
    final (peerId, peerNext) = _readUtf8Vec(raw, offset, maxLength: 64);
    if (peerId == null) return null;
    offset = peerNext;
    final (domain, domainNext) = _readUtf8Vec(raw, offset, maxLength: 128);
    if (domain == null) return null;
    offset = domainNext;
    if (offset + 2 + 4 + 32 != raw.length) return null;
    final port = CitizenScale.readUnsigned(raw, offset, 2).toInt();
    offset += 2;
    final registeredAt = CitizenScale.readUnsigned(raw, offset, 4).toInt();
    offset += 4;
    final registeredBy = citizenCc58FromAccountIdBytes(
      network,
      raw.sublist(offset, offset + 32),
    );
    return OffbankNodeEndpoint(
      cidNumber: cidNumber,
      peerId: peerId,
      rpcDomain: domain,
      rpcPort: port,
      registeredAt: registeredAt,
      registeredBy: registeredBy,
      registrationId: registrationId,
    );
  }

  static String? _decodeBlake2MapStringKey(Uint8List bytes) {
    const valueOffset = 32 + 16;
    if (bytes.length <= valueOffset) return null;
    final (value, next) = _readUtf8Vec(bytes, valueOffset, maxLength: 32);
    return next == bytes.length ? value : null;
  }

  static (String?, int) _readUtf8Vec(
    Uint8List bytes,
    int offset, {
    required int maxLength,
  }) {
    final (len, lenSize) = _decodeCompactU32(bytes, offset);
    if (lenSize == 0 || len <= 0 || len > maxLength) return (null, offset);
    offset += lenSize;
    if (offset + len > bytes.length) return (null, offset);
    try {
      return (utf8.decode(bytes.sublist(offset, offset + len)), offset + len);
    } on FormatException {
      return (null, offset);
    }
  }

  static (int, int) _decodeCompactU32(Uint8List bytes, int offset) {
    try {
      final decoded = CitizenScale.readCompact(bytes, offset);
      return decoded.$2 <= 4 ? decoded : (0, 0);
    } on FormatException {
      return (0, 0);
    }
  }
}

/// 展示快照不参与付款选行。开户关系以最终块 Accounts[银行][钱包] 为准。
class OffbankBindingSnapshot {
  const OffbankBindingSnapshot({
    required this.cidNumber,
    required this.fullName,
    required this.shortName,
    required this.mainAccountId,
    required this.payAccountId,
    required this.peerId,
    required this.rpcDomain,
    required this.rpcPort,
    required this.boundAtMs,
    required this.lastVerifiedAtMs,
  });

  final String cidNumber;
  final String fullName;
  final String shortName;
  final String mainAccountId;
  final String payAccountId;
  final String peerId;
  final String rpcDomain;
  final int rpcPort;
  final int boundAtMs;
  final int lastVerifiedAtMs;

  String get origin => _offbankOrigin(rpcDomain, rpcPort);

  String get displayTitle {
    final cidShort = shortName.trim();
    if (cidShort.isNotEmpty) return cidShort;
    final cidFull = fullName.trim();
    return cidFull.isEmpty ? cidNumber : cidFull;
  }

  Map<String, dynamic> toJson() => {
    'cid_number': cidNumber,
    'full_name': fullName,
    'short_name': shortName,
    'main_account_id': mainAccountId,
    'pay_account_id': payAccountId,
    'peer_id': peerId,
    'rpc_domain': rpcDomain,
    'rpc_port': rpcPort,
    'bound_at_ms': boundAtMs,
    'last_verified_at_ms': lastVerifiedAtMs,
  };

  factory OffbankBindingSnapshot.fromJson(Map<String, dynamic> json) {
    return OffbankBindingSnapshot(
      cidNumber: (json['cid_number'] as String?) ?? '',
      fullName: (json['full_name'] as String?) ?? '',
      shortName: (json['short_name'] as String?) ?? '',
      mainAccountId: (json['main_account_id'] as String?) ?? '',
      payAccountId: (json['pay_account_id'] as String?) ?? '',
      peerId: (json['peer_id'] as String?) ?? '',
      rpcDomain: (json['rpc_domain'] as String?) ?? '',
      rpcPort: (json['rpc_port'] as num?)?.toInt() ?? 0,
      boundAtMs: (json['bound_at_ms'] as num?)?.toInt() ?? 0,
      lastVerifiedAtMs: (json['last_verified_at_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 钱包移除流程使用的本地快照清理入口，不代表当前开户行。
class OffbankPrefs {
  OffbankPrefs._();

  static const String _keyPrefix = 'offbank_binding_';

  @visibleForTesting
  static Future<bool> Function(SharedPreferences prefs, String key)?
  debugRemoveForTest;

  @visibleForTesting
  static Future<bool> Function(
    SharedPreferences prefs,
    String key,
    String value,
  )?
  debugSetForTest;

  /// 写入完整绑定快照。[accountId] 为该绑定账户的链账户主键(0x+64hex)。 / Write to the complete binding snapshot. [ accountId] is the main key of the chain account of the binding account (0x+64hex).
  static Future<void> saveSnapshot(
    String accountId,
    OffbankBindingSnapshot snapshot,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_keyPrefix$accountId';
    final value = jsonEncode(snapshot.toJson());
    final set = debugSetForTest;
    final saved = await (set == null
        ? prefs.setString(key, value)
        : set(prefs, key, value));
    if (!saved) throw StateError('清算行缓存写入未提交');
  }

  /// 读取完整绑定快照。[accountId] 为该账户的链账户主键(0x+64hex)。 / Read the full binding snapshot. [ accountId] is the main key of the chain account (0x+64hex) of the account.
  static Future<OffbankBindingSnapshot?> loadSnapshot(String accountId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_keyPrefix$accountId');
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final snapshot = OffbankBindingSnapshot.fromJson(json);
      if (snapshot.cidNumber.isEmpty ||
          snapshot.mainAccountId.isEmpty ||
          snapshot.payAccountId.isEmpty ||
          snapshot.rpcDomain.isEmpty ||
          snapshot.rpcPort <= 0) {
        return null;
      }
      return snapshot;
    } catch (_) {
      return null;
    }
  }

  /// 清除本地快照，链上绑定状态独立存储。 / Clear the local snapshot and store the binding status on the chain independently.
  static Future<void> clear(String accountId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_keyPrefix$accountId';
    if (!prefs.containsKey(key)) return;
    final remove = debugRemoveForTest;
    final removed = await (remove == null
        ? prefs.remove(key)
        : remove(prefs, key));
    if (!removed) {
      throw StateError('清算行缓存删除未提交');
    }
    // remove 返回 true 也不代表当前事实已不存在；并发写入或异常后端 / Even remove returning true does not prove that the current record is absent; concurrent writes or a faulty backend
    // 可在回读前重建该键。只要值仍存在就必须抛错，上层 pending 不得 ack。 / The key can be rebuilt before reading back. As long as the value still exists, the error must be thrown, and the upper layer pending must not be ack.
    if (prefs.containsKey(key)) {
      throw StateError('清算行缓存删除后回读仍存在');
    }
  }
}

/// 由 SDK 负责准备交易、冷热钱包签名及最终确认。确认材料只能由对应行提供。
class OnchainOffbankChain {
  OnchainOffbankChain({required this.transactions});
  final CitizenSdk transactions;

  Future<String> submit(
    BuildContext context,
    OffbankOperation operation,
    String wallet,
    String offbankCid, {
    BigInt? amount,
    String? approval,
    int? expectedNonce,
  }) async {
    final prepared = await transactions.prepareOffbank(
      operation: operation,
      wallet: wallet,
      offbankCid: offbankCid,
      amount: amount,
      approval: approval,
    );
    if (!context.mounted ||
        (expectedNonce != null &&
            prepared.nonce != BigInt.from(expectedNonce)) ||
        citizenAccountIdFromBytes(prepared.sourceAccountId) != wallet) {
      await transactions.cancelPreparedTransaction(prepared.preparationId);
      throw StateError('清算交易账户已变化');
    }
    final started = await transactions.executePreparedTransaction(
      prepared.preparationId,
    );
    final result = await completeCitizenTransaction(
      started,
      requestResponse: (pending) async {
        if (!context.mounted) return null;
        return showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        );
      },
      consumeResponse: transactions.consumePreparedTransactionQrResponse,
      cancelExecution: transactions.cancelPreparedTransactionExecution,
    );
    if (result == null) throw StateError('已取消签名');
    if (result.resolution != CitizenTransactionResolution.finalizedSuccess) {
      throw StateError(result.poolRejectionReason ?? '清算交易未成功');
    }
    return citizenAccountIdFromBytes(result.transactionHash);
  }
}

/// 在同一页面搜索、选择银行并办理开户。
class OffbankSearchPage extends StatefulWidget {
  const OffbankSearchPage({
    super.key,
    required this.directory,
    required this.opened,
    required this.buildForm,
  });

  final OffbankDirectory directory;
  final Set<String> opened;
  final Widget Function(OffbankCandidate bank, ValueChanged<bool> onSubmitting)
  buildForm;

  @override
  State<OffbankSearchPage> createState() => _OffbankSearchPageState();
}

class _OffbankSearchPageState extends State<OffbankSearchPage> {
  final _input = TextEditingController();
  Future<List<OffbankCandidate>>? _results;
  OffbankCandidate? _selected;
  bool _submitting = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _search() {
    final query = _input.text.trim();
    if (_submitting || query.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _selected = null;
      _results = Future.sync(() => widget.directory.search(query));
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('开户')),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    enabled: !_submitting,
                    decoration: InputDecoration(
                      hintText: '请输入银行CID号或名称搜索',
                      hintStyle: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: _submitting ? null : _search,
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<List<OffbankCandidate>>(
              future: _results,
              builder: (context, snapshot) {
                if (_results == null) return const SizedBox.shrink();
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return const Center(child: Text('搜索失败，请重试'));
                }
                final rows = snapshot.data ?? const <OffbankCandidate>[];
                if (rows.isEmpty) {
                  return const Center(child: Text('没有找到'));
                }
                final selected = _selected;
                if (selected != null) {
                  return ListView(
                    key: const ValueKey('offbank-opening-form'),
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _submitting
                              ? null
                              : () => setState(() => _selected = null),
                          child: const Text('更换银行'),
                        ),
                      ),
                      KeyedSubtree(
                        key: ValueKey(selected.cidNumber),
                        child: widget.buildForm(selected, (submitting) {
                          if (mounted) setState(() => _submitting = submitting);
                        }),
                      ),
                    ],
                  );
                }
                return ListView.builder(
                  key: const ValueKey('offbank-search-results'),
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final bank = rows[index];
                    final opened = widget.opened.contains(bank.cidNumber);
                    return ListTile(
                      title: Text(bank.fullName),
                      subtitle: Text(bank.cidNumber),
                      enabled: !opened,
                      trailing: opened
                          ? const Text('已开户')
                          : const Icon(Icons.chevron_right),
                      onTap: opened
                          ? null
                          : () => setState(() => _selected = bank),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
