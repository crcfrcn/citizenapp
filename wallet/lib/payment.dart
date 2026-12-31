import 'package:citizen_system/format.dart';
// 处理扫码链下付款、付款意图编码和提交结果。

import 'dart:convert';

import 'dart:typed_data';

import 'package:citizen_system/qr.dart' show QrReviewFields;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

import 'offbank.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'offbank_rpc.dart';

String bytesToHex(Uint8List bytes) {
  final buf = StringBuffer('0x');
  for (final b in bytes) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// 使用 SDK 生成动作 35；不在客户端构造银行 SCALE 或付款序号。
typedef PaymentSigner =
    Future<Map<String, String>> Function(
      String requestId,
      int deadline,
      String recipient,
      BigInt amount,
      BigInt fee,
    );

class OffbankPayPage extends StatefulWidget {
  const OffbankPayPage({
    super.key,
    required this.wallet,
    required this.toAddress,
    required this.recipientOffbankCidNumber,
    required this.payerOffbankCidNumber,
    required this.offbankOrigin,
    this.initialAmountYuan,
    this.memo,
    this.nodeRpc,
    this.offbanks = const [],
    this.directory,
    this.payloadSigner,
  });

  /// 当前付款钱包，冷热签名均通过 SDK。
  final CitizenWalletStateAccount wallet;

  /// 商户 QR `UserTransferBody.account_address` 收款方 CC58 展示地址。 / Merchant QR `UserTransferBody.account_address` recipient CC58 display address.
  final String toAddress;

  /// 商户 QR `UserTransferBody.offbank` 收款方清算行 `cid_number`。 / Merchant QR `UserTransferBody.offbank` Receiver offbank `cid_number`.
  final String recipientOffbankCidNumber;
  final String payerOffbankCidNumber;

  /// 付款行登记端点。
  final String offbankOrigin;

  /// 商户 QR 预填金额(元,字符串)。空 → 由用户输入。 / Merchant QR pre-filled amount (yuan, string). Empty → Enter by the user.
  final String? initialAmountYuan;

  final String? memo;

  /// 当前钱包全部已开户行，收款行固定取自收款码。
  final List<OffbankBinding> offbanks;
  final OffbankRpc? nodeRpc;
  final OffbankDirectory? directory;
  final PaymentSigner? payloadSigner;

  @override
  State<OffbankPayPage> createState() =>
      _OffbankPayPageState();
}

enum _PageState { loading, ready, submitting, unverified, error }

class _OffbankPayPageState extends State<OffbankPayPage> {
  _PageState _state = _PageState.loading;
  String _errorMessage = '';

  // 预取:付款方绑定的清算行 CID / Pre-pickup: the offbank CID bound by the payer
  String? _payerOffbankCid;
  // 预取:费率 / Pre-pickup: Rate
  late int _rateBp;
  late BigInt _minFeeFen;

  // 金额输入(元,字符串) / Amount input (yuan, string)
  final TextEditingController _amountCtrl = TextEditingController();

  // 提交结果 / Submit the results
  String? _resultTxId;
  String get _pendingKey => pendingPaymentKey(
    context.read<CitizenNetwork>().genesisHash,
    _payerOffbankCid ?? widget.payerOffbankCidNumber,
    widget.wallet.accountId,
  );

  bool _submissionAttempted = false;

  late OffbankRpc _nodeRpc;
  late String _origin = widget.offbankOrigin;

  @override
  void initState() {
    super.initState();
    _amountCtrl.text = groupAmountInput(widget.initialAmountYuan ?? '') ?? '';
    _loadPrerequisites();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrerequisites() async {
    final chain = context.read<CitizenSdk>();
    try {
      final payerOffbank = _payerOffbankCid ?? widget.payerOffbankCidNumber;
      if (payerOffbank.isEmpty) throw StateError('未选择付款清算行');
      _payerOffbankCid = payerOffbank;
      // 先按原付款行恢复，收款行离线也能查询。
      final key = _pendingKey;
      final pending = (await SharedPreferences.getInstance()).getString(key);
      if (pending != null) {
        _resultTxId = (jsonDecode(pending) as Map)['requestId'] as String;
        if (mounted) setState(() => _state = _PageState.unverified);
        return;
      }
      final directory = widget.directory ?? OffbankDirectory(chain: chain);
      await _verifyOffbanks(directory, payerOffbank);
      final rate = await _nodeRpc.queryFeeRate(payerOffbank);
      if (rate.rateBp <= 0) throw const FormatException('清算费率不可用');
      _rateBp = rate.rateBp;
      _minFeeFen = rate.minFeeFen;
      if (mounted) {
        setState(() => _state = _PageState.ready);
      }
    } catch (e) {
      _setError('加载支付信息失败:$e');
    }
  }

  Future<void> _verifyOffbanks(OffbankDirectory directory, String offbank) async {
    final payer = await directory.current(widget.wallet.accountId, offbank);
    if (payer == null || payer.endpoint.origin != _origin) {
      throw StateError('付款账户或清算行已变化');
    }
    _nodeRpc = widget.nodeRpc ?? OffbankRpc.verified(directory,payer.endpoint);
    final recipient = citizenAccountIdFromBytes(
      citizenAccountIdBytesFromCc58(directory.network, widget.toAddress.trim()),
    );
    if (await directory.current(recipient, widget.recipientOffbankCidNumber) == null) {
      throw StateError('收款钱包未在指定清算行开户');
    }
  }

  void _setError(String msg) {
    if (!mounted) return;
    setState(() {
      _state = _PageState.error;
      _errorMessage = msg;
    });
  }

  BigInt? _parseAmountFen() {
    final fen = parseFen(_amountCtrl.text);
    return fen != null && fen > BigInt.zero ? fen : null;
  }

  BigInt? _computeFeeFen(BigInt amountFen) {
    try {
      final fee = offbankFee(amountFen, _rateBp, _minFeeFen);
      return (amountFen + fee).bitLength <= 128 ? fee : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _confirmAndSubmit() async {
    if (_state != _PageState.ready || _submissionAttempted) return;
    final amountFen = _parseAmountFen();
    if (amountFen == null) {
      _showSnack('请输入有效金额');
      return;
    }
    final feeAmount = _computeFeeFen(amountFen);
    if (feeAmount == null) {
      _showSnack('手续费计算失败');
      return;
    }

    setState(() => _state = _PageState.submitting);
    try {
      final sdk = context.read<CitizenSdk>();
      final wallet = widget.wallet.accountId;
      final recipient = citizenAccountIdFromBytes(
        citizenAccountIdBytesFromCc58(
          context.read<CitizenNetwork>(),
          widget.toAddress.trim(),
        ),
      );
      final offbank = _payerOffbankCid!;
      final key = _pendingKey;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(key)) throw StateError('请先核对上次付款');
      final directory = widget.directory ?? OffbankDirectory(chain: sdk);
      await _verifyOffbanks(directory, offbank);
      final challenge = await _nodeRpc.challenge(
        offbank,
        wallet,
        CitizenQrActions.offbankPay,
      );
      final receipt = OffbankReceipt(directory.network.genesisHash, offbank, wallet, challenge.id);
      if (receipt.read(prefs) != null) {
        throw StateError('该请求已记账，请从流水查询结算');
      }
      final Map<String, String> proof;
      if (widget.payloadSigner case final signer?) {
        proof = await signer(
          challenge.id,
          challenge.deadline,
          recipient,
          amountFen,
          feeAmount,
        );
      } else {
        final material = await sdk.reviewOffbankPay(
          wallet: wallet,
          offbankCid: offbank,
          recipientOffbankCid: widget.recipientOffbankCidNumber,
          recipientAccountId: recipient,
          amount: amountFen,
          maxFee: feeAmount,
          requestId: challenge.id,
          validUntilMs: challenge.deadline,
        );
        if (!mounted) return;
        final sig = await signCitizenPayload(
          signing: sdk,
          context: context,
          accountId: wallet,
          payload: material.payload,
          action: material.action,
          expiresAtSeconds: material.deadline,
          transform: CitizenSigningTransform.blake2Domain(material.domain),
        );
        proof = {
          'payload': bytesToHex(material.payload),
          'signature': bytesToHex(sig),
        };
      }
      if (!mounted) return;
      // 冷签返回时开户关系可能已改变，提交前再核对一次。
      await _verifyOffbanks(directory, offbank);
      if (!mounted) return;
      if (DateTime.now().millisecondsSinceEpoch >= challenge.deadline ||
          prefs.containsKey(key) || receipt.read(prefs) != null) {
        throw StateError('付款请求已过期或已有付款待确认');
      }
      final same = offbank == widget.recipientOffbankCidNumber;
      final record = jsonEncode({
        'requestId': challenge.id,
        'amount': amountFen.toString(),
        'maxFee': feeAmount.toString(),
        'recipientOffbank': widget.recipientOffbankCidNumber,
        'recipient': recipient,
      });
      if (!await prefs.setString(key, record)) throw StateError('无法保存付款请求');
      _resultTxId = challenge.id;
      _submissionAttempted = true;
      final Map<String, dynamic> result;
      try {
        result = await _nodeRpc.pay(proof['payload']!, proof['signature']!);
      } on OffbankRefusal catch (e) {
        if (e.paymentRejected &&
            prefs.getString(key) == record &&
            await prefs.remove(key)) {
          _setError(e.code == -32036 ? '跨行服务暂不可用，本笔付款未受理' : e.message);
          return;
        }
        rethrow;
      }
      checkOffbankCharge(
        result,
        challenge.id,
        amountFen,
        feeAmount,
        sameOffbank: same,
      );
      if (!same) {
        if (prefs.getString(key) != record) throw StateError('付款记录已变化');
        await receipt.save(prefs, result);
      }
      if (prefs.getString(key) != record || !await prefs.remove(key)) {
        throw StateError('付款记录已变化');
      }
      if (!mounted) return;
      _showSnack('付款成功');
      Navigator.pop(context, offbank);
    } on OffbankRefusal catch (e) {
      if (_submissionAttempted && mounted) {
        setState(() => _state = _PageState.unverified);
      } else {
        _setError(e.message);
      }
    } catch (e) {
      if (_submissionAttempted) {
        if (mounted) setState(() => _state = _PageState.unverified);
      } else {
        _setError('提交失败:$e');
      }
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(appBar: AppBar(), body: _body());
  }

  Widget _body() {
    switch (_state) {
      case _PageState.loading:
        return const Center(child: CircularProgressIndicator());
      case _PageState.error:
        return _errorView();
      case _PageState.submitting:
        return Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const CircularProgressIndicator(),
              SizedBox(height: AppLayout.scaledValue(12)),
              Text(Language.of(context).walletSigningAndSubmittingTo),
            ],
          ),
        );
      case _PageState.unverified:
        return _unverifiedView();
      case _PageState.ready:
        return _confirmView();
    }
  }

  Widget _errorView() {
    return Padding(
      padding: EdgeInsets.all(AppLayout.scaledValue(24)),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: AppLayout.scaledValue(48),
              color: Colors.red,
            ),
            SizedBox(height: AppLayout.scaledValue(16)),
            Text(_errorMessage, textAlign: TextAlign.center),
            SizedBox(height: AppLayout.scaledValue(16)),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).backButtonTooltip),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _recoverPayment() async {
    if (_state != _PageState.unverified) return;
    final offbank = _payerOffbankCid!;
    final directory =
        widget.directory ??
        OffbankDirectory(chain: context.read<CitizenSdk>());
    setState(() => _state = _PageState.submitting);
    try {
      final endpoint = await directory.fetchEndpoint(offbank);
      if (!mounted) return;
      if (endpoint == null || endpoint.cidNumber != offbank) {
        throw const FormatException();
      }
      final rpc = await authenticatedOffbank(
        context,
        directory,
        endpoint,
        widget.wallet.accountId,
      );
      final message = await recoverOffbankPayment(rpc, _resultTxId!);
      if (message == null) throw const FormatException();
      if (!mounted) return;
      _showSnack(message);
      Navigator.pop(context, offbank);
    } catch (_) {
      if (!mounted) return;
      setState(() => _state = _PageState.unverified);
      _showSnack('原付款尚未核实，请稍后查询');
    }
  }

  Widget _unverifiedView() {
    return Padding(
      padding: EdgeInsets.all(AppLayout.scaledValue(24)),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.help_outline,
              size: AppLayout.scaledValue(48),
              color: Colors.orange,
            ),
            SizedBox(height: AppLayout.scaledValue(16)),
            Text(Language.of(context).walletThePaymentResultIs),
            TextButton(onPressed: _recoverPayment, child: const Text("查询原付款")),
            SizedBox(height: AppLayout.scaledValue(8)),
            SelectableText(
              '付款请求号 ${_resultTxId ?? ''}',
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: AppLayout.scaledValue(12),
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(16)),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(Language.of(context).done),
            ),
          ],
        ),
      ),
    );
  }

  Widget _confirmView() {
    final amountFen = _parseAmountFen();
    final feeAmount = (amountFen != null) ? _computeFeeFen(amountFen) : null;
    final totalFen = (amountFen != null && feeAmount != null)
        ? amountFen + feeAmount
        : null;
    return SingleChildScrollView(
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.offbanks.length > 1)
            DropdownButton<String>(
              isExpanded: true,
              value: _payerOffbankCid,
              items: [
                for (final row in widget.offbanks)
                  DropdownMenuItem(
                    value: row.endpoint.cidNumber,
                    child: Text(row.title, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (cid) {
                if (cid == null || cid == _payerOffbankCid) return;
                final row = widget.offbanks.singleWhere(
                  (b) => b.endpoint.cidNumber == cid,
                );
                setState(() {
                  _state = _PageState.loading;
                  _payerOffbankCid = cid;
                  _origin = row.endpoint.origin;
                });
                _loadPrerequisites();
              },
            ),
          QrReviewFields.preview(context, {
            'offbank_cid_number': ?_payerOffbankCid,
            'recipient_offbank_cid': widget.recipientOffbankCidNumber,
            'payer_account_id': widget.wallet.cc58Address,
            'recipient_account_id': widget.toAddress,
            if (widget.memo != null) 'remark': widget.memo!,
          }),
          if (_payerOffbankCid != null)
            Text('清算类型 ${_payerOffbankCid == widget.recipientOffbankCidNumber ? '同行' : '跨行'}'),
          Divider(height: AppLayout.scaledValue(32)),
          TextField(
            controller: _amountCtrl,
            enabled:
                widget.initialAmountYuan == null ||
                widget.initialAmountYuan!.isEmpty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [const ThousandSeparatorFormatter()],
            decoration: InputDecoration(
              labelText: Language.of(context).walletAmountYuan,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          Text('费率 $_rateBp bp (万分之 $_rateBp)'),
          if (feeAmount != null)
            QrReviewFields.preview(context, {'fee_yuan': '${formatFen(feeAmount)} 元'}),
          if (totalFen != null) Text('合计扣款 ${formatFen(totalFen)} 元'),
          SizedBox(height: AppLayout.scaledValue(24)),
          ElevatedButton(
            onPressed: (amountFen != null && feeAmount != null)
                ? _confirmAndSubmit
                : null,
            child: Text(Language.of(context).walletConfirmAndSignPayment),
          ),
        ],
      ),
    );
  }


}

/// 根应用把聊天扫一扫识别出的收款码交给钱包，钱包核对清算行后打开付款确认页。
/// [result] 必须带有收款方清算行 CID。
Future<void> proceedOffbankPayment({
  required BuildContext context,
  required CitizenWalletStateAccount wallet,
  required QrScanTransferResult result,
}) async {
  if (result.offbank == null || result.offbank!.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).walletThisQrCodeDoes)),
    );
    return;
  }

  final amount = parseFen(result.amount ?? '');
  if (result.symbol != 'GMB' || amount == null || amount <= BigInt.zero) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('收款码金额或币种无效')),
    );
    return;
  }
  final directory = context.read<OffbankDirectory?>() ??
      OffbankDirectory(chain: context.read<CitizenSdk>());
  final List<OffbankBinding> offbanks;
  try {
    offbanks = await directory.opened(wallet.accountId);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂时无法查询付款行')),
      );
    }
    return;
  }
  if (!context.mounted) return;
  if (offbanks.isEmpty) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PettyWalletPage(accountId: wallet.accountId),
      ),
    );
    return;
  }
  final offbank = offbanks.length == 1
      ? offbanks.single
      : await showModalBottomSheet<OffbankBinding>(
          context: context,
          builder: (sheet) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(title: Text('选择付款行')),
                for (final row in offbanks)
                  ListTile(
                    title: Text(row.title),
                    subtitle: Text(row.endpoint.cidNumber),
                    onTap: () => Navigator.pop(sheet, row),
                  ),
              ],
            ),
          ),
        );
  if (offbank == null || !context.mounted) return;
  final paidOffbank = await Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => OffbankPayPage(
        wallet: wallet,
        toAddress: result.toAddress,
        recipientOffbankCidNumber: result.offbank!,
        payerOffbankCidNumber: offbank.endpoint.cidNumber,
        offbankOrigin: offbank.endpoint.origin,
        initialAmountYuan: result.amount,
        memo: result.memo,
        directory: directory,
        offbanks: offbanks,
      ),
    ),
  );
  if (paidOffbank != null && context.mounted) {
    final paid = offbanks.singleWhere((b) => b.endpoint.cidNumber == paidOffbank);
    await OffbankBalances.instance
        .state(
          network: directory.network,
          accountId: wallet.accountId,
          offbankCid: paidOffbank,
          origin: paid.endpoint.origin,
        )
        .load(forceRefresh: true);
  }
}

BigInt offbankFee(BigInt amount, int rate, BigInt minimum) {
  if (rate <= 0 || minimum < BigInt.one || amount <= BigInt.zero) {
    throw const FormatException('清算费率不可用');
  }
  final fee =
      (amount * BigInt.from(rate) + BigInt.from(5000)) ~/ BigInt.from(10000);
  return fee < minimum ? minimum : fee;
}

Future<PaymentSource?> selectPaymentSource(
  BuildContext context,
  List<String> wallets,
) async {
  final sdk = context.read<CitizenSdk>();
  final directory = OffbankDirectory(chain: sdk);
  final accounts = (await sdk.getWalletState().result).accounts
      .where((w) => wallets.contains(w.accountId))
      .toList();
  if (accounts.isEmpty) throw const FormatException('没有可用的绑定钱包');
  final sources = <PaymentSource>[];
  for (final w in accounts) {
    for (final b in await directory.opened(w.accountId)) {
      sources.add((wallet: w.accountId, offbank: b.endpoint.cidNumber));
    }
  }
  if (!context.mounted) return null;
  if (sources.isEmpty) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PettyWalletPage(accountId: accounts.first.accountId),
      ),
    );
    return null;
  }
  if (sources.length == 1) return sources.single;
  return showModalBottomSheet<PaymentSource>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final row in sources)
            ListTile(
              title: Text(
                accounts.firstWhere((a) => a.accountId == row.wallet).name,
              ),
              subtitle: Text(row.offbank),
              onTap: () => Navigator.pop(ctx, row),
            ),
        ],
      ),
    ),
  );
}

Future<MandateProof?> checkoutMandate(
  BuildContext context,
  FundingTerms terms,
  FundingCheck? beforeSign,
) async {
  terms.validate();
  final sdk = context.read<CitizenSdk>();
  final directory = OffbankDirectory(chain: sdk);
  final wallet = terms.wallet.accountId;
  final cid = terms.offbank;
  while (context.mounted) {
    final offbank = await directory.current(wallet, cid);
    if (offbank == null) throw const FormatException('付款行不可用');
    final origin = offbank.endpoint.origin;
    final rpc = OffbankRpc.verified(directory,offbank.endpoint);
    if (await rpc.queryAccount(cid, wallet) == null) {
      throw const FormatException('付款账户不可用');
    }
    final rate = await rpc.queryFeeRate(cid);
    final fee = offbankFee(terms.amount, rate.rateBp, rate.minFeeFen);
    if (fee > terms.maxFee) throw const FormatException('手续费超过授权上限');
    final session = OffbankSession.forWallet(directory.network.genesisHash, cid, wallet, origin);
    BigInt? balance;
    if (session.active) {
      try {
        balance = await OffbankRpc(origin, session: session).queryBalance(cid, wallet);
      } on Object {
        // 余额预览失败时仍由清算行在付款时核对可用余额。
        balance = null;
      }
    }
    if (!context.mounted) return null;
    final needsFunds = terms.immediate && balance != null && balance < terms.amount + fee;
    final minimum = terms.amount + terms.maxFee;
    var capText = minimum.toString();
    final firstChargeAt = terms.firstChargeAt ?? 0;
    final remaining = firstChargeAt - DateTime.now().millisecondsSinceEpoch;
    var hoursText = (24 + (remaining > 0 ? remaining ~/ Duration.millisecondsPerHour + 1 : 0)).toString();
    var recipientBank = terms.recipientOffbank ?? '';
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('确认持续资金授权'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(terms.wallet.name),
            QrReviewFields.preview(dialog, {
              'offbank_cid_number': offbank.title == cid ? cid : '${offbank.title} · $cid',
              'payer_cid': terms.payerCid,
              'recipient_kind': terms.recipientKind == 'person' ? '个人' : '机构',
              'recipient_cid_number': terms.recipientCid,
              'payer_account_id': terms.wallet.cc58Address,
              'recipient_account_id': citizenCc58FromAccountId(directory.network, terms.recipient),
              'amount_yuan': '${formatFen(terms.amount)} 元',
              'max_fee_yuan': '${formatFen(terms.maxFee)} 元',
              'immediate': terms.immediate ? '是' : '否',
              if (recipientBank.isNotEmpty) 'recipient_offbank_cid': recipientBank,
            }),
            if (balance != null) Text('余额 ${formatFen(balance)} 元'),
            TextFormField(
              initialValue: capText,
              decoration: const InputDecoration(labelText: '累计上限（含手续费，分）'),
              keyboardType: TextInputType.number,
              onChanged: (value) => capText = value.trim(),
            ),
            TextFormField(
              initialValue: hoursText,
              decoration: const InputDecoration(labelText: '有效小时数'),
              keyboardType: TextInputType.number,
              onChanged: (value) => hoursText = value.trim(),
            ),
            if (beforeSign == null && terms.recipientOffbank == null && terms.recipientKind == 'person')
              TextFormField(
                decoration: const InputDecoration(labelText: '收款清算行 CID（选填）'),
                onChanged: (value) => recipientBank = value.trim(),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, !needsFunds),
            child: Text(needsFunds ? '充值' : '确认授权'),
          ),
        ],
      ),
    );
    if (!context.mounted || approved == null) return null;
    if (approved == false) {
      final ok = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => DepositPage(
            accountId: wallet,
            directory: directory,
            offbank: offbank,
          ),
        ),
      );
      if (ok != true) return null;
      continue;
    }
    final cap = BigInt.tryParse(capText);
    final hours = int.tryParse(hoursText);
    final now = DateTime.now().millisecondsSinceEpoch;
    final maximumHours = (253402300799999 - now) ~/ Duration.millisecondsPerHour;
    if (cap == null || cap < minimum || cap.bitLength > 128 ||
        hours == null || hours < 1 || hours > maximumHours ||
        now + hours * Duration.millisecondsPerHour <= firstChargeAt) {
      throw const FormatException('累计上限或有效期无效');
    }
    if (beforeSign == null && recipientBank.isEmpty) {
      throw const FormatException('缺少收款清算行');
    }
    final current = await directory.current(wallet, cid);
    if (current == null ||
        !current.endpoint.sameTarget(offbank.endpoint)) {
      throw const FormatException('清算行已变化，请重新确认');
    }
    final challenge = await rpc.challenge(
      cid,
      wallet,
      CitizenQrActions.authorize,
    );

    final material = await sdk.reviewMandate(
      wallet: wallet,
      offbankCid: cid,
      authorizationId: challenge.id,
      validUntilMs: challenge.deadline,
      terms: {
        'payerCid': terms.payerCid,
        'recipientSubject': {
          'kind': terms.recipientKind,
          'cid': terms.recipientCid,
        },
        'recipient': terms.recipient,
        'amount': terms.amount.toString(),
        'maxFee': terms.maxFee.toString(),
        'immediate': terms.immediate,
        'recipientOffbankCid': recipientBank,
        'totalLimit': cap.toString(),
        'expiresAtMs': now + hours * Duration.millisecondsPerHour,
      },
    );
    if (!context.mounted) return null;
    if (beforeSign != null) {
      await beforeSign(challenge.id, bytesToHex(material.payload), material.digest);
    }
    if (!context.mounted) return null;
    final sig = await signCitizenPayload(
      signing: sdk,
      context: context,
      accountId: wallet,
      payload: material.payload,
      action: material.action,
      expiresAtSeconds: material.deadline,
      transform: CitizenSigningTransform.blake2Domain(material.domain),
    );
    if (beforeSign == null) {
      if (!context.mounted) return null;
      final authenticated = await authenticatedOffbank(context, directory, current.endpoint, wallet);
      await authenticated.authorize(cid, challenge.id, bytesToHex(material.payload),
        bytesToHex(sig), immediate: terms.immediate);
    }
    return (
      wallet: wallet,
      offbank: cid,
      authorizationId: challenge.id,
      signature: bytesToHex(sig),
    );
  }
  return null;
}

Future<Map<String, String>?> cancelMandate(
  BuildContext context,
  String offbank,
  String wallet,
  String id,
  String description,
) async {
  final sdk = context.read<CitizenSdk>();
  final directory = OffbankDirectory(chain: sdk);
  final current = await directory.current(wallet, offbank);
  if (current == null || !context.mounted) return null;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('撤销资金授权'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (description.isNotEmpty) SelectableText(description),
          QrReviewFields.preview(dialog, {
            'offbank_cid_number': offbank,
            'payer_account_id': citizenCc58FromAccountId(directory.network, wallet),
            'authorization_id': id,
          }),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('返回'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('确认撤销'),
        ),
      ],
    ),
  );
  if (accepted != true || !context.mounted) return null;
  final call = await sdk.reviewMandateRevocation(
    wallet: wallet,
    offbankCid: offbank,
    authorizationId: id,
  );
  if (!context.mounted) return null;
  final prepared = await sdk.prepareTransaction(
    citizenAccountIdBytes(wallet), call,
  );
  if (!context.mounted) {
    await sdk.cancelPreparedTransaction(prepared.preparationId);
    return null;
  }
  final result = await completeCitizenTransaction(
    await sdk.executePreparedTransaction(prepared.preparationId),
    requestResponse: (pending) async {
      if (!context.mounted) return null;
      return showCitizenSdkQrResponse(context, request: pending.qrRequest,
        expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000));
    },
    consumeResponse: sdk.consumePreparedTransactionQrResponse,
    cancelExecution: sdk.cancelPreparedTransactionExecution,
  );
  if (result == null) return null;
  if (result.resolution != CitizenTransactionResolution.finalizedSuccess) {
    throw StateError(result.poolRejectionReason ?? '撤销未成功');
  }
  return {'transactionHash': bytesToHex(result.transactionHash)};
}
