// 管理零钱包、充值和提现，以及清算余额和共用 WSS 调用。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:citizen_storage/user.dart' show UserIsar;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

import 'bank.dart'
    show ClearingBankBinding, ClearingBankDirectory, OnchainClearingBankChain;

// 通过独占WSS调用清算RPC，校验响应并关闭所有迟到连接。 / Clear the RPC by calling the exclusive WSS, check the response and close all late connections.

/// 清算行所属JSON-RPC客户端；方法与字段直接沿用节点公开合同。 / The JSON-RPC client belonging to the clearing bank; the method and field directly follow the node disclosure contract.
class OffchainClearingBankRpc {
  OffchainClearingBankRpc(
    this.wssUrl, {
    Future<WebSocket> Function(String)? connect,
  }) : _connect = connect ?? WebSocket.connect {
    final uri = Uri.tryParse(wssUrl);
    if (uri == null ||
        uri.scheme != 'wss' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw ArgumentError('清算端点必须为有效WSS地址');
    }
  }
  final String wssUrl;
  final Future<WebSocket> Function(String) _connect;

  Future<BigInt> queryBalance(String accountAddress) async {
    final raw = await call('offchain_queryBalance', [accountAddress]);
    final value = raw is int
        ? BigInt.from(raw)
        : raw is String
        ? BigInt.tryParse(raw)
        : null;
    if (value == null || value.isNegative) {
      throw const FormatException('清算行余额必须为非负整数分');
    }
    return value;
  }

  Future<int> queryNextNonce(String userAccountId) async =>
      _integer(await call('offchain_queryNextNonce', [userAccountId]), min: 1);

  Future<int> queryPendingCount() async =>
      _integer(await call('offchain_queryPendingCount', const []));

  Future<String?> queryUserBank(String userAccountId) async {
    final result = await call('offchain_queryUserBank', [userAccountId]);
    if (result == null) return null;
    if (result is! String || result.isEmpty) {
      throw const FormatException('清算行CID响应无效');
    }
    return result;
  }

  Future<({int rateBp, int minFeeFen})> queryFeeRate(String bankCid) async {
    final value = _object(await call('offchain_queryFeeRate', [bankCid]));
    final rate = _integer(value['rate_bp']);
    if (rate > 0xffffffff) throw const FormatException('清算费率超出u32');
    return (rateBp: rate, minFeeFen: _integer(value['min_fee_fen'], min: 1));
  }

  Future<({String txId, String l2AckSig, int acceptedAt})> submitPayment({
    required String expectedTxId,
    required String intentHex,
    required String payerSigHex,
  }) async {
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(expectedTxId)) {
      throw ArgumentError('本次付款交易标识无效');
    }
    final value = _object(
      await call('offchain_submitPayment', [intentHex, payerSigHex]),
    );
    final txId = value['tx_id'], signature = value['l2_ack_sig'];
    if (txId is! String ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(txId) ||
        txId != expectedTxId ||
        signature is! String ||
        !RegExp(r'^0x[0-9a-f]{128}$').hasMatch(signature)) {
      throw const FormatException('清算付款ACK交易标识不匹配或签名格式无效');
    }
    return (
      txId: txId,
      l2AckSig: signature,
      acceptedAt: _integer(value['accepted_at']),
    );
  }

  /// 每次调用独占WSS连接；验证JSON-RPC身份、响应ID与互斥结果，所有出口关闭连接。 / Each time you call the exclusive WSS connection; verify the JSON-RPC identity, response ID and mutual exclusion results, and close the connection at all exits.
  Future<dynamic> call(String method, List<dynamic> params) async {
    final connecting = _connect(wssUrl);
    final ws = await connecting.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        // 超时后才建立的连接也属于本次调用，关闭它且绝不发送迟到请求。 / The connection established after the timeout also belongs to this call. Close it and never send late requests.
        unawaited(
          connecting.then<void>((late) async {
            try {
              await late.close();
            } catch (_) {}
          }, onError: (Object _) {}),
        );
        throw TimeoutException('清算行连接超时');
      },
    );
    try {
      ws.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          'params': params,
        }),
      );
      final frame = await ws.first.timeout(const Duration(seconds: 15));
      if (frame is! String) throw const FormatException('清算RPC必须返回JSON文本');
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
        throw StateError('清算行RPC失败：${error['code']}');
      }
      return value['result'];
    } finally {
      await ws.close();
    }
  }

  static Map<String, dynamic> _object(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('清算RPC对象格式无效');
    }
    return value;
  }

  static int _integer(Object? value, {int min = 0}) {
    final int? number = value is int
        ? value
        : value is String && RegExp(r'^(0|[1-9][0-9]*)$').hasMatch(value)
        ? int.tryParse(value)
        : null;
    if (number == null || number < min) {
      throw const FormatException('清算RPC整数无效');
    }
    return number;
  }
}

/// 零钱包、提现和钱包操作卡共用同一账户与清算行端点的余额状态。 / Coin purse, cash withdrawal and wallet operation card share the balance status of the same account and clearing line endpoint.
final class ClearingBalances {
  ClearingBalances({OffchainClearingBankRpc Function(String)? rpc})
    : _rpc = rpc ?? OffchainClearingBankRpc.new;

  static final instance = ClearingBalances();
  final OffchainClearingBankRpc Function(String) _rpc;
  final _states = <(String, String, String), ClearingBalance>{};
  final _removals = <String, Future<void>>{};

  ClearingBalance state({
    required CitizenNetwork network,
    required String accountId,
    required String wssUrl,
  }) {
    if (!isCitizenAccountId(accountId)) {
      throw const FormatException('account_id 必须为小写十六进制账户');
    }
    if (_removals.containsKey(accountId)) {
      return ClearingBalance._(network, accountId, wssUrl, _rpc).._invalidate();
    }
    return _states.putIfAbsent((
      accountId,
      wssUrl,
      network.genesisHash,
    ), () => ClearingBalance._(network, accountId, wssUrl, _rpc));
  }

  Future<void> remove(Iterable<String> accountIds) async {
    await Future.wait(accountIds.toSet().map(_remove));
  }

  Future<void> _remove(String accountId) => _removals.putIfAbsent(
    accountId,
    () => Future<void>.microtask(() async {
      try {
        final keys = _states.keys.where((key) => key.$1 == accountId).toList();
        for (final key in keys) {
          _states.remove(key)?._invalidate();
        }
        // 先禁用旧状态，再将清理排在已入队的余额写入之后。 / Disable the old state first, and then clean up the balance that has been queued after writing.
        await UserIsar.instance.removeClearingBalances(accountId);
      } finally {
        _removals.remove(accountId);
      }
    }),
  );

  /// 整库擦除沿用 UserIsar 关闭流程。尚未入队的旧响应立即失效。 / The whole library is erased according to the UserIsar closing process. The old response that has not yet joined the team will be invalidated immediately.
  void invalidateAll() {
    final states = _states.values.toList();
    _states.clear();
    for (final state in states) {
      state._invalidate();
    }
  }
}

final class ClearingBalance extends ChangeNotifier {
  ClearingBalance._(this.network, this._accountId, this._wssUrl, this._rpc);

  final CitizenNetwork network;
  final String _accountId;
  final String _wssUrl;
  final OffchainClearingBankRpc Function(String) _rpc;
  BigInt? _value;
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
    if (!forceRefresh && cached != null) return Future.value(cached);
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
        final rpc = _rpc(_wssUrl);
        final store = UserIsar.instance;
        var fen = _forceRefresh
            ? null
            : await store.readClearingBalance(_accountId, _wssUrl);
        _requireValid();
        if (_forceRefresh || fen == null) {
          fen = await rpc.queryBalance(
            citizenCc58FromAccountId(network, _accountId),
          );
          _requireValid();
          await store.writeClearingBalance(_accountId, _wssUrl, fen);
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
    _hasError = false;
    notifyListeners();
  }
}

/// 在同一账户和当前清算行端点之间维护余额订阅，只发布最近一次绑定读取。
final class ClearingBalanceSubscription extends ChangeNotifier {
  ClearingBankBinding? _binding;
  ClearingBalance? _balance;
  bool _loading = false;
  bool _loaded = false;
  bool _failed = false;
  int _revision = 0;

  ClearingBankBinding? get binding => _binding;
  ClearingBalance? get balance => _balance;
  bool get loading => _loading;
  bool get loaded => _loaded;
  bool get failed => _failed;

  Future<bool> refresh({
    required String accountId,
    required Future<ClearingBankBinding?> Function(String) readBinding,
    required CitizenNetwork Function() readNetwork,
    required bool forceRefresh,
  }) async {
    final revision = ++_revision;
    _loading = true;
    notifyListeners();
    ClearingBankBinding? bank;
    var failed = false;
    try {
      bank = await readBinding(accountId);
    } catch (_) {
      failed = true;
    }
    if (revision != _revision) return false;
    final next = bank == null
        ? null
        : ClearingBalances.instance.state(
            network: readNetwork(),
            accountId: accountId,
            wssUrl: bank.endpoint.wssUrl,
          );
    _balance?.removeListener(notifyListeners);
    _binding = bank;
    _balance = next;
    next?.addListener(notifyListeners);
    _loading = false;
    _loaded = true;
    _failed = failed;
    notifyListeners();
    await next?.load(forceRefresh: forceRefresh);
    return revision == _revision;
  }

  void reset() {
    _revision++;
    _balance?.removeListener(notifyListeners);
    _balance = null;
    _binding = null;
    _loading = false;
    _loaded = false;
    _failed = false;
  }

  @override
  void dispose() {
    reset();
    super.dispose();
  }
}

// 展示零钱包余额、充值和提现入口。

/// 零钱包详情页(链下清算行零钱包)。 / Coin purse details page (off-chain clearing line coin purse).
///
/// 从账户详情「零钱包」按钮进入。承接原动作卡上的「充值到清算行」入口,并提供: / Enter from the account details "Coin Wallet" button. Undertake the entrance of "top-up to the clearing bank" on the original action card, and provide:
/// - 零钱包余额(节点端 `offchain_queryBalance`); / - Coin wallet balance (node end `offchain_queryBalance`);
/// - 充值到清算行(链上账户 → 清算行零钱包,原 `DepositPage`); / - Recharge to the clearing bank (on-chain account → clearing bank coin purse, original `DepositPage`);
/// - 提现到链上(清算行 → 链上账户,`WithdrawPage`)。 / - Withdraw cash to the chain (clearing line → on-chain account, `WithdrawPage`).
/// 一律按 `account_id` 键控,单钱包多账户下每账户独立零钱包。 / All are controlled by pressing `account_id`, and each account is independent coin purse under multiple accounts in a single wallet.
class PettyWalletPage extends StatefulWidget {
  const PettyWalletPage({super.key, required this.accountId});

  /// 该账户链账户主键(0x+64hex)。 / The primary key of the account chain (0x+64hex).
  final String accountId;

  @override
  State<PettyWalletPage> createState() => _PettyWalletPageState();
}

class _PettyWalletPageState extends State<PettyWalletPage> {
  late final ClearingBankDirectory _directory;
  final _clearing = ClearingBalanceSubscription();
  bool _opening = false;

  String get _balanceText {
    if (_clearing.loading || !_clearing.loaded) return '查询中';
    if (_clearing.failed) return '绑定待核对';
    if (_clearing.binding == null) return '未绑定';
    final value = _clearing.balance?.value;
    if (value != null) return '¥${formatFen(value)}';
    return _clearing.balance?.hasError == true ? '节点不可达' : '查询中';
  }

  @override
  void initState() {
    super.initState();
    _directory =
        context.read<ClearingBankDirectory?>() ??
        ClearingBankDirectory(chain: context.read<CitizenSdk>());
    _clearing.addListener(_walletChanged);
    unawaited(_loadBalance());
  }

  void _walletChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant PettyWalletPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId) {
      _clearing.reset();
      unawaited(_loadBalance());
    }
  }

  @override
  void dispose() {
    _clearing.dispose();
    super.dispose();
  }

  // 下拉和返回都重新核对清算行节点，再刷新余额。
  Future<bool> _loadBalance({bool forceRefresh = false}) => _clearing.refresh(
    accountId: widget.accountId,
    readBinding: _directory.fetchUserBank,
    readNetwork: () => context.read<CitizenNetwork>(),
    forceRefresh: forceRefresh,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).pettyWallet),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadBalance(forceRefresh: true),
        child: ListView(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Container(
              padding: EdgeInsets.all(AppLayout.scaled(context, 20)),
              decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _clearing.binding?.title ??
                        Language.of(context).uiClearingBank,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 10)),
                  Text(
                    _balanceText,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 28),
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 4)),
                  Text(
                    Language.of(context).walletPettyWalletBalanceOff,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            _ActionTile(
              icon: Icons.arrow_circle_down_outlined,
              title: '充值到清算行',
              subtitle: '从链上账户转入清算行零钱包',
              onTap: () => _open(withdraw: false),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            _ActionTile(
              icon: Icons.arrow_circle_up_outlined,
              title: '提现到链上',
              subtitle: '从零钱包提现回链上账户',
              onTap: () => _open(withdraw: true),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open({required bool withdraw}) async {
    if (_opening) return;
    _opening = true;
    final accountId = widget.accountId;
    try {
      final current = await _loadBalance();
      if (!mounted || widget.accountId != accountId || !current) {
        return;
      }
      final bank = _clearing.binding;
      if (bank == null || _clearing.loading) {
        final message = _clearing.failed || _clearing.loading
            ? '无法核对当前清算行，请重试'
            : '请先绑定清算行';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final submitted = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => withdraw
              ? WithdrawPage(
                  accountId: accountId,
                  directory: _directory,
                  bank: bank,
                )
              : DepositPage(
                  accountId: accountId,
                  directory: _directory,
                  bank: bank,
                ),
        ),
      );
      if (mounted) await _loadBalance(forceRefresh: submitted == true);
    } finally {
      _opening = false;
    }
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
          child: Row(
            children: [
              Container(
                width: AppLayout.scaled(context, 44),
                height: AppLayout.scaled(context, 44),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withAlpha(26),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: AppLayout.scaled(context, 22),
                  color: AppTheme.primary,
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 14)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 16),
                        fontWeight: FontWeight.w600,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaled(context, 2)),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: AppLayout.scaled(context, 18),
                color: AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 填写并确认向当前绑定清算行充值，提交前复核链状态及费用。 / Fill in and confirm the recharge to the current binding clearing bank, and review the chain status and fees before submission.

/// 扫码支付清算体系 Step 1 新增:**充值** L3 自持账户 → 清算行主账户。 / Scan code payment clearing system Step 1 New addition: ** top-up ** L3 self-holding account → clearing bank main account.
///
///
/// - 充值前重新核对清算行，资金由链端按当前绑定划入清算账户。 / - Recheck the clearing bank before recharging, and the funds will be transferred from the chain to the clearing account according to the current binding.
/// - 链上费由 SDK 读取链上报价，由 runtime 唯一 `RuntimeFeeRouter` 指定签名者付款。 / - The on-chain fee is read by the SDK and paid by the unique `RuntimeFeeRouter` designated signer of runtime.
/// - 钱包账户由 CitizenSDK 严格分流：热账户本机签名，冷账户交给独立公民钱包扫码。 / - Wallet accounts are strictly diverted by CitizenSDK: hot accounts are signed locally, and cold accounts are handed over to independent CitizenWallet to scan the code.
class DepositPage extends StatefulWidget {
  const DepositPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.bank,
  });

  /// L3 用户的规范 AccountId，用于读取绑定和签名。 / L3 user's specification AccountId is used to read binding and signature.
  final String accountId;
  final ClearingBankDirectory directory;
  final ClearingBankBinding bank;

  @override
  State<DepositPage> createState() => _DepositPageState();
}

class _DepositPageState extends State<DepositPage> {
  final TextEditingController _depositAmountCtrl = TextEditingController();
  bool _depositSubmitting = false;
  BigInt? _depositFeeFen;
  late ClearingBankBinding? _depositBinding = widget.bank;

  @override
  void dispose() {
    _depositAmountCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).reviewDepositToClearingBank),
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _depositBinding == null
                  ? Language.of(context).linkAClearingBank
                  : Language.of(
                      context,
                    ).transferFundsInto((_depositBinding!.title).toString()),
              style: const TextStyle(color: Colors.grey),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            TextField(
              controller: _depositAmountCtrl,
              enabled: !_depositSubmitting,
              onChanged: (_) => setState(() => _depositFeeFen = null),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: Language.of(context).walletDepositAmountYuan,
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
                  : Text(Language.of(context).walletConfirmDeposit),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            Text(
              _depositFeeFen == null
                  ? Language.of(context).readTheOnChain
                  : Language.of(context).estimatedOnChainFee(
                      (formatFen(_depositFeeFen!)).toString(),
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

  Future<void> _depositSubmit() async {
    if (_depositSubmitting) return;
    final amountFen = parseFen(_depositAmountCtrl.text);
    if (amountFen == null || amountFen <= BigInt.zero) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).walletEnterAValidDeposit)),
      );
      return;
    }

    setState(() {
      _depositSubmitting = true;
      _depositFeeFen = null;
    });
    try {
      final latest = await widget.directory.fetchUserBank(widget.accountId);
      if (!mounted) return;
      if (latest == null ||
          _depositBinding?.endpoint.sameTarget(latest.endpoint) != true) {
        setState(() => _depositBinding = latest);
        final message = latest == null ? '请先绑定清算行' : '清算行已变化，请重新确认';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final publicKeyBytes = citizenAccountIdBytes(widget.accountId);
      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _depositFeeFen = fees.feeFen);
      final chain = OnchainClearingBankChain(transactions: sdk);
      final result = await chain.deposit(
        signerPublicKey: publicKeyBytes,
        amountFen: amountFen,
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletDepositSubmittedTransaction(
              (_depositShort(result.txHash)).toString(),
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
      if (mounted) setState(() => _depositSubmitting = false);
    }
  }

  static String _depositShort(String h) {
    if (h.length <= 14) return h;
    return '${h.substring(0, 8)}…${h.substring(h.length - 4)}';
  }
}

// 填写并执行当前清算行存款提现，按SDK链报价展示费用。 / Fill in and execute the current clearing bank deposit withdrawal, and display the fee according to the SDK chain quotation.

/// 扫码支付清算体系 Step 1 新增:**提现** 清算行主账户 → L3 自持账户。 / Scan the code to pay the clearing system Step 1 New: ** Withdraw cash ** Clearing bank main account → L3 self-held account.
///
///
/// - 调链上 `withdraw(amount)`(call_index 32)。 / - `withdraw(amount)`(call_index 32) on the tuning chain.
/// - 链上费由 SDK 读取链上报价。 / - The on-chain fee is read by the SDK on-chain quotation.
/// - 提现前重新核对当前绑定，并向该行节点刷新余额。 / - Recheck the current binding before withdrawing and refresh the balance to the line node.
class WithdrawPage extends StatefulWidget {
  const WithdrawPage({
    super.key,
    required this.accountId,
    required this.directory,
    required this.bank,
  });

  /// L3 用户链账户主键(0x+64hex):由 CitizenSDK 分流签名并构造 signerPublicKey。 / L3 User chain account primary key (0x+64hex): Signed and constructed by CitizenSDK.
  final String accountId;
  final ClearingBankDirectory directory;
  final ClearingBankBinding bank;

  @override
  State<WithdrawPage> createState() => _WithdrawPageState();
}

class _WithdrawPageState extends State<WithdrawPage> {
  final TextEditingController _withdrawAmountCtrl = TextEditingController();
  bool _withdrawSubmitting = false;
  BigInt? _withdrawFeeFen;
  late ClearingBankBinding? _withdrawBinding = widget.bank;
  ClearingBalance? _withdrawBalance;

  @override
  void initState() {
    super.initState();
    _setBank(widget.bank);
  }

  void _setBank(ClearingBankBinding? bank) {
    _withdrawBalance?.removeListener(_withdrawChanged);
    _withdrawBinding = bank;
    final balance = bank == null
        ? null
        : ClearingBalances.instance.state(
            network: context.read<CitizenNetwork>(),
            accountId: widget.accountId,
            wssUrl: bank.endpoint.wssUrl,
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
        title: Text(Language.of(context).reviewWithdrawFromClearingBank),
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_withdrawBinding case final bank?) Text(bank.title),
            _buildBalanceLine(),
            SizedBox(height: AppLayout.scaled(context, 16)),
            TextField(
              controller: _withdrawAmountCtrl,
              enabled: !_withdrawSubmitting,
              onChanged: (_) => setState(() => _withdrawFeeFen = null),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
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
        Language.of(context).walletClearingBankDepositBalance,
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
        Language.of(context).walletLookingUpTheClearing,
        style: TextStyle(color: Colors.grey),
      );
    }
    return Text(
      Language.of(context).walletCurrentClearingBankDeposit(
        (formatFen(balance.value!)).toString(),
      ),
      style: TextStyle(fontSize: AppLayout.scaledValue(14)),
    );
  }

  Future<void> _withdrawSubmit() async {
    if (_withdrawSubmitting) return;
    final amountFen = parseFen(_withdrawAmountCtrl.text);
    if (amountFen == null || amountFen <= BigInt.zero) {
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
      final latest = await widget.directory.fetchUserBank(widget.accountId);
      if (!mounted) return;
      if (latest == null ||
          _withdrawBinding?.endpoint.sameTarget(latest.endpoint) != true) {
        setState(() => _setBank(latest));
        final message = latest == null ? '请先绑定清算行' : '清算行已变化，请重新确认';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      final publicKeyBytes = citizenAccountIdBytes(widget.accountId);
      final sdk = context.read<CitizenSdk>();
      final fees = await sdk.getFeeSnapshot(amountFen: amountFen);
      if (!mounted) return;
      setState(() => _withdrawFeeFen = fees.feeFen);
      final balance = await _withdrawBalance!.refresh();
      if (!mounted) return;
      if (amountFen > balance) throw StateError('零钱包余额不足');
      final chain = OnchainClearingBankChain(transactions: sdk);
      final result = await chain.withdraw(
        signerPublicKey: publicKeyBytes,
        amountFen: amountFen,
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).walletWithdrawalSubmittedTransaction(
              (_withdrawShort(result.txHash)).toString(),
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
