// 扫码付款分派及确认页面。 / Scan the payment distribution and confirmation page.

import 'package:citizen_sdk/citizen_sdk.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_offchain/rpc.dart' show OffchainClearingBankRpc;
import 'package:citizen_offchain/data.dart' show NodePaymentIntent, bytesToHex;
import 'package:citizen_offchain/bank.dart' show ClearingBankDirectory;
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_scanner/scan.dart';
import 'package:language/language.dart';

// 审阅清算付款并签发原支付意图，保留发送后的未知结果。 / Review the liquidation payment and issue the original payment intention, and keep the unknown results after sending.

/// 扫码支付清算体系付款确认页。 / Scan the payment confirmation page of the payment clearing system.
///
///
/// - 入口：本文件 proceedOffchainPayment 验证扫码结果后跳转过来 / - Entry point: proceedOffchainPayment in this file validates the scan result before opening this page.
///   (商户码 `UserTransferBody` 的 `bank` 字段是收款方清算行 `cid_number`)。 / (The `bank` field of the merchant code `UserTransferBody` is the clearing bank of the recipient `cid_number`).
/// - Step 3 范围:同行 / 跨行都提交到**收款方清算行节点**,与 runtime / - Step 3 Scope: Peer/cross-bank submission to **payee clearing line node**, and runtime
///   `submit_offchain_batch` 的收款方主导模型对齐。 / The recipient's dominant model alignment of `submit_offchain_batch`.
/// - 流程: / - Process:
///   1. 连清算行节点 RPC,查 `offchain_queryUserBank(user)` 得付款方清算行 / 1. Connect the clearing bank node RPC, check `offchain_queryUserBank(user)` to the clearing bank of the payer
///      `payer_bank_cid`（未绑定 → 结束）; / `payer_bank_cid` (unbound → end);
///   2. 重读 finalized `ClearingBankNodes[cid_number]`，核对收款方清算行声明; / 2. Reread finalized `ClearingBankNodes[cid_number]` and check the statement of the payee's clearing bank;
///   3. 付款方和收款方清算行都使用机构 CID，不混用主账户地址; / 3. Both the payer and the payee's clearing bank use the institutional CID, and the main account address is not mixed;
///   4. 查 `offchain_queryFeeRate(recipient_bank_cid)` 得 `(rate_bp, min_fee_fen)`，由 SDK / 4. Check `offchain_queryFeeRate(recipient_bank_cid)` get `(rate_bp, min_fee_fen)`, by SDK
///      计算 `fee_fen`(与 runtime 一致的四舍五入); / Calculate `fee_fen` (the rounding consistent with runtime);
///   5. 展示确认 UI(金额 / 手续费 / 合计 / 收款方地址 / 备注); / Five. Display confirmation UI (amount / handling fee / total / recipient address / remarks);
///   6. 用户点确认 → 查 `offchain_queryNextNonce(user)` → 构造 / 6. User click confirmation → check `offchain_queryNextNonce(user)` → construct
///      `NodePaymentIntent`(随机 tx_id + `expires_at = currentBlock + 100`) → / `NodePaymentIntent`(random tx_id + `expires_at = currentBlock + 100`) →
///      `signingHash()` → 热钱包 `_signSigningHash` → 提交 / signingHash() -> hot-wallet _signSigningHash -> submit
///      `offchain_submitPayment(intent_hex, sig_hex)` → 显示结果。 / `offchain_submitPayment(intent_hex, sig_hex)` → Display results.
class OffchainClearingPayPage extends StatefulWidget {
  const OffchainClearingPayPage({
    super.key,
    required this.wallet,
    required this.toAddress,
    required this.recipientBankCidNumber,
    required this.clearingNodeWssUrl,
    this.initialAmountYuan,
    this.memo,
    this.nodeRpc,
    this.directory,
    this.payloadSigner,
    this.bestHeadReader,
  });

  /// 付款方当前钱包(仅支持热钱包)。 / The current wallet of the payer (only hot wallet is supported).
  final CitizenWalletStateAccount wallet;

  /// 商户 QR `UserTransferBody.account_address` 收款方 CC58 展示地址。 / Merchant QR `UserTransferBody.account_address` recipient CC58 display address.
  final String toAddress;

  /// 商户 QR `UserTransferBody.bank` 收款方清算行 `cid_number`。 / Merchant QR `UserTransferBody.bank` Receiver clearing bank `cid_number`.
  final String recipientBankCidNumber;

  /// 收款方清算行节点 WSS URL。 / The recipient's clearing bank node WSS URL.
  final String clearingNodeWssUrl;

  /// 商户 QR 预填金额(元,字符串)。空 → 由用户输入。 / Merchant QR pre-filled amount (yuan, string). Empty → Enter by the user.
  final String? initialAmountYuan;

  final String? memo;

  /// 可由调用方交付同一公开清算RPC客户端；正式入口按已声明WSS创建。 / The same public clearing RPC client can be delivered by the caller; the official entrance is created according to the declared WSS.
  final OffchainClearingBankRpc? nodeRpc;
  final ClearingBankDirectory? directory;
  final PayloadSigner? payloadSigner;
  final Future<CitizenBlockRef> Function()? bestHeadReader;

  @override
  State<OffchainClearingPayPage> createState() =>
      _OffchainClearingPayPageState();
}

enum _PageState { loading, ready, submitting, unverified, error }

class _OffchainClearingPayPageState extends State<OffchainClearingPayPage> {
  static const int _expiresInBlocks =
      100; // 仅按块高留余量，不承诺固定墙钟有效期 / Only leave the margin according to the height of the block, and do not promise to fix the validity period of the wall clock.

  _PageState _state = _PageState.loading;
  String _errorMessage = '';

  // 预取:付款方绑定的清算行 CID / Pre-pickup: the clearing bank CID bound by the payer
  String? _payerBankCid;
  // 预取:QR 收款方清算行 CID / Pre-collection: QR Recipient Clearing Bank CID
  String? _recipientBankCid;
  // 预取:费率 / Pre-pickup: Rate
  late int _rateBp;
  late int _minFeeFen;
  // 预取:当前最新块高(用于 expires_at) / Pre-pickup: current latest block height (used for expires_at)
  int _currentBlockNumber = 0;

  // 金额输入(元,字符串) / Amount input (yuan, string)
  final TextEditingController _amountCtrl = TextEditingController();

  // 提交结果 / Submit the results
  String? _resultTxId;
  bool _submissionAttempted = false;

  late final OffchainClearingBankRpc _nodeRpc =
      widget.nodeRpc ?? OffchainClearingBankRpc(widget.clearingNodeWssUrl);

  @override
  void initState() {
    super.initState();
    _amountCtrl.text = widget.initialAmountYuan ?? '';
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
      // 1. 付款方绑定的清算行 / 1. The clearing bank bound by the payer
      final payerBank = await _nodeRpc.queryUserBank(widget.wallet.cc58Address);
      if (payerBank == null || payerBank.isEmpty) {
        _setError('您尚未绑定清算行,请先返回"选择/绑定清算行"完成绑定');
        return;
      }

      // 2. 付款前重新确认收款方仍有链上清算行声明，主账户只按链统一原语派生。 / 2. Before payment, it is reconfirmed that the recipient still has an on-chain clearing bank statement, and the main account is only derived according to the unified original language of the chain.
      final endpoint =
          await (widget.directory ?? ClearingBankDirectory(chain: chain))
              .fetchEndpoint(widget.recipientBankCidNumber);
      if (endpoint == null) {
        _setError('收款方清算行未在链上声明节点,无法付款');
        return;
      }
      // 身份主键=CID:付款方 CID 来自 queryUserBank,收款方 CID 来自扫码入参。 / Identity primary key = CID: the payer CID comes from queryUserBank, and the payee CID comes from scanning the code.
      _payerBankCid = payerBank;
      _recipientBankCid = widget.recipientBankCidNumber;

      // 3. 费率按收款方清算行计算;同行 / 跨行都由收款方清算行拿 fee 并付 gas。 / 3. The rate is calculated according to the clearing bank of the payee; peer/cross-bank is taken by the clearing bank of the payee and paid gas.
      final rate = await _nodeRpc.queryFeeRate(_recipientBankCid!);
      if (rate.rateBp <= 0) {
        _setError('清算行费率未配置(rate_bp=${rate.rateBp}),请联系清算行运维');
        return;
      }
      _rateBp = rate.rateBp;
      _minFeeFen = rate.minFeeFen;

      // 5. 当前块高 / Five. Current block height
      final latest = await (widget.bestHeadReader ?? chain.getBestHead)();
      _currentBlockNumber = latest.number.toInt();

      if (mounted) {
        setState(() => _state = _PageState.ready);
      }
    } catch (e) {
      _setError('加载支付信息失败:$e');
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
      return clearingFeeFen(amountFen, _rateBp, _minFeeFen);
    } catch (_) {
      return null;
    }
  }

  Future<void> _confirmAndSubmit() async {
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
      final payer = citizenAccountIdBytes(widget.wallet.accountId);
      final recipient = citizenAccountIdBytesFromCc58(
        context.read<CitizenNetwork>(),
        widget.toAddress.trim(),
      );
      final nonce = await _nodeRpc.queryNextNonce(widget.wallet.cc58Address);
      final payerBankCidBytes = Uint8List.fromList(utf8.encode(_payerBankCid!));
      final recipientBankCidBytes = Uint8List.fromList(
        utf8.encode(_recipientBankCid!),
      );

      final intent = NodePaymentIntent(
        txId: NodePaymentIntent.randomTxId(),
        payer: payer,
        payerBankCid: payerBankCidBytes,
        recipient: recipient,
        recipientBankCid: recipientBankCidBytes,
        amount: amountFen,
        fee: feeAmount,
        nonce: BigInt.from(nonce),
        expiresAt: _currentBlockNumber + _expiresInBlocks,
      );

      // 8. 签名:热钱包直签;冷钱包不能独立验证 PaymentIntent hash,必须拒绝。 / 8. Signature: Hot wallet direct signature; Cold wallet cannot independently verify PaymentIntent hash and must be rejected.
      final sig = await _signSigningHash(
        signingHash: await intent.signingHash(),
        amountFen: amountFen,
        feeAmount: feeAmount,
      );
      if (sig.length != 64) {
        throw Exception('签名长度异常:${sig.length}');
      }

      // 9. 提交 / Nine. Submit
      // 请求可能已经被节点受理；从发送起，失败不能被解释成未付款并诱导重试。 / The node may already have accepted the request. Once sending begins, a failure must not be presented as nonpayment or used to prompt a retry.
      _resultTxId = bytesToHex(intent.txId);
      _submissionAttempted = true;
      await _nodeRpc.submitPayment(
        expectedTxId: _resultTxId!,
        intentHex: bytesToHex(intent.scaleEncode()),
        payerSigHex: bytesToHex(sig),
      );

      if (!mounted) return;
      setState(() {
        // 现行公开合同未交付可信ACK签名身份；格式与tx_id匹配仍不能证明已受理。 / The current public contract has not delivered the trusted ACK signature identity; the format matches tx_id and still cannot prove that it has been accepted.
        _state = _PageState.unverified;
      });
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
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).walletScanToPayThrough),
      ),
      body: _body(),
    );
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
            SizedBox(height: AppLayout.scaledValue(8)),
            SelectableText(
              'tx_id: ${_resultTxId ?? ''}',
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
          _kv('收款方地址', widget.toAddress),
          if (_payerBankCid != null) _kv('付款方清算行', _payerBankCid!),
          _kv('收款方清算行', widget.recipientBankCidNumber),
          if (_payerBankCid != null && _recipientBankCid != null)
            _kv('清算类型', _payerBankCid == _recipientBankCid ? '同行' : '跨行'),
          if (widget.memo != null && widget.memo!.isNotEmpty)
            _kv('备注', widget.memo!),
          Divider(height: AppLayout.scaledValue(32)),
          TextField(
            controller: _amountCtrl,
            enabled:
                widget.initialAmountYuan == null ||
                widget.initialAmountYuan!.isEmpty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: Language.of(context).walletAmountYuan,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          _kv('费率', '$_rateBp bp (万分之 $_rateBp)'),
          _kv(
            '手续费',
            feeAmount == null ? '—' : '${formatFen(feeAmount, group: false)} 元',
          ),
          _kv(
            '合计扣款',
            totalFen == null ? '—' : '${formatFen(totalFen, group: false)} 元',
          ),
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

  Widget _kv(String key, String value) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(4)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppLayout.scaledValue(96),
            child: Text(key, style: const TextStyle(color: Colors.grey)),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontFamily: 'monospace')),
          ),
        ],
      ),
    );
  }

  /// 热钱包 / 冷钱包统一签名入口。 / Hot wallet/cold wallet unified signature entrance.
  ///
  /// - 热钱包:交给 CitizenSDK 按精确 account_id 完成设备认证与签名。 / - Hot wallet: Give it to CitizenSDK to complete device authentication and signature according to the exact account_id.
  /// - 清算行付款 payload 当前是 32 字节 signing_hash,冷钱包无法从 hash 独立还原 / - The payment payload of the clearing bank is currently 32 bytes signing_hash, and the cold wallet cannot be restored independently from the hash.
  ///   PaymentIntent 业务字段,因此不生成离线签名二维码。 / PaymentIntent business field, so it does not generate an offline signature QR code.
  Future<Uint8List> _signSigningHash({
    required Uint8List signingHash,
    required BigInt amountFen,
    required BigInt feeAmount,
  }) async {
    final wallet = widget.wallet;
    if (wallet.signMode == CitizenWalletSignMode.hot) {
      return (widget.payloadSigner ??
          ((id, payload, action, ctx) => signCitizenPayload(
            signing: context.read<CitizenSdk>(),
            context: ctx,
            accountId: id,
            payload: payload,
            action: action,
          )))(wallet.accountId, signingHash, kOpSignL3Pay, context);
    }

    throw Exception('清算行付款签名必须使用本机热钱包；冷钱包无法独立验证付款 hash');
  }
}

// 校验已解析收款码中的清算行和节点，再进入付款确认页。 / Check that the clearing line and node in the collection code have been resolved, and then enter the payment confirmation page.

/// 链下支付尾段：已拿到收款码解析结果后，校验清算行 → 查节点 → 跳付款确认页。 / Under-chain payment end: After getting the analysis result of the collection code, check the clearing line → check the node → jump to the payment confirmation page.
///
/// 扫码入口统一收口在聊天 tab「扫一扫」分发器（[openScanDispatchFlow]）：识别为收款/ / Scan the code entrance to collect the mouth in the chat tab "scan" distributor ([openScanDispatchFlow]): identified as collection/
/// 支付码后调本函数。真正的校验清算行、查收款方节点、跳付款确认页都留在 offchain 域。 / After paying the code, adjust the function. The real verification clearing line, the recipient node, and the payment confirmation page are all left in the offchain domain.
/// 扫码结果必须携带 `UserTransferBody.bank`（收款方清算行 `cid_number`）。 / The scanning result must carry `UserTransferBody.bank` (recipient's clearing bank `cid_number`).
Future<void> proceedOffchainPayment({
  required BuildContext context,
  required CitizenWalletStateAccount wallet,
  required QrScanTransferResult result,
}) async {
  if (result.bank == null || result.bank!.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).walletThisQrCodeDoes)),
    );
    return;
  }

  final directory = ClearingBankDirectory(chain: context.read<CitizenSdk>());
  final endpoint = await directory.fetchEndpoint(result.bank!);
  if (!context.mounted) return;
  if (endpoint == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(Language.of(context).walletTheRecipientSClearing),
      ),
    );
    return;
  }

  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => OffchainClearingPayPage(
        wallet: wallet,
        toAddress: result.toAddress,
        recipientBankCidNumber: result.bank!,
        clearingNodeWssUrl: endpoint.wssUrl,
        initialAmountYuan: result.amount,
        memo: result.memo,
      ),
    ),
  );
}
