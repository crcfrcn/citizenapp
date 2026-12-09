// 充值弹窗及订单结果页面。 / Top-up pop-up window and order result page.

import 'package:citizen_system/sign.dart' show signCitizenPayload;
import 'package:citizen_system/log.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_topup/api.dart';
import 'package:citizen_topup/data.dart';
import 'package:citizen_topup/web.dart';
import 'package:citizen_topup/store.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_storage/user.dart' show Entry;
import 'package:citizen_system/format.dart'
    show formatMillisFull, ThousandSeparatorFormatter;
import 'package:language/language.dart';

// 采集充值金额和支付网络，签后建单并打开MetaMask付款。 / Collect the recharge amount and payment network, sign and make an order and open MetaMask to pay.

/// 币种由充值入口确定，确认支付后使用以太坊签名建单并打开 MetaMask。 / The entry selects the token. Confirmation signs the Ethereum top-up order and opens MetaMask.
Future<bool?> showTopup(
  BuildContext context, {
  required String accountId,
  required String token,
  TopupApi? api,
  TopupStore? store,
  Future<TopupRecord?> Function(TopupSelection)? paymentOpener,
}) {
  if (!const ['USDT', 'USDC'].contains(token)) {
    throw ArgumentError.value(token, 'token', '不支持的充值币种');
  }
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    requestFocus: true,
    useSafeArea: true,
    backgroundColor: AppTheme.surfaceCard,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: TopupSheet(
        accountId: accountId,
        token: token,
        api: api,
        store: store,
        paymentOpener: paymentOpener,
      ),
    ),
  );
}

class TopupSheet extends StatefulWidget {
  const TopupSheet({
    super.key,
    required this.accountId,
    required this.token,
    this.api,
    this.store,
    this.paymentOpener,
  });
  final String accountId, token;
  final TopupApi? api;
  final TopupStore? store;
  final Future<TopupRecord?> Function(TopupSelection)? paymentOpener;
  @override
  State<TopupSheet> createState() => _TopupSheetState();
}

class _TopupSheetState extends State<TopupSheet> {
  static const _labelWidth = 80.0;
  static final _amountFormatter = TextInputFormatter.withFunction((old, next) {
    // 保留非法输入供报价判为无效，避免粘贴失败后继续显示上一笔报价。
    if (!next.composing.isCollapsed || groupAmountInput(next.text) == null) {
      return next;
    }
    return const ThousandSeparatorFormatter().formatEditUpdate(old, next);
  });

  late final TopupStore _store = widget.store ?? TopupStore.shared;
  final _amount = TextEditingController();
  final _amountFocus = FocusNode();
  void _normalizeAmount() {
    if (_amountFocus.hasFocus) return;
    final quote = _quote;
    if (quote != null) _amount.text = _displayCoin(quote);
  }

  String _displayCoin(TopupPackage quote) =>
      groupAmountInput(quote.coinDisplay)!;

  TopupPackage? get _quote {
    if (!_amount.value.composing.isCollapsed) return null;
    try {
      return TopupPackage.input(_amount.text.replaceAll(',', ''));
    } on FormatException {
      return null;
    }
  }

  bool _sheetBusy = false;
  String? _sheetError;
  TopupWalletSession? _wallet;
  String? _orderId;
  @override
  void initState() {
    super.initState();
    _amountFocus.addListener(_normalizeAmount);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.paymentOpener == null) {
        _wallet = context.read<TopupWalletSession?>();
        _wallet?.prepare();
      }
    });
  }

  @override
  void dispose() {
    if (_orderId != null) _wallet?.leave(_orderId!);
    _amountFocus.removeListener(_normalizeAmount);
    _amountFocus.dispose();
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final limit =
        (MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom) *
        .85;
    final quote = _quote;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: Material(
        color: AppTheme.surfaceCard,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(
                      child: Container(
                        key: const ValueKey('topup-handle'),
                        width: AppLayout.scaled(context, 36),
                        height: AppLayout.scaled(context, 4),
                        margin: EdgeInsets.only(
                          bottom: AppLayout.scaled(context, 16),
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.textTertiary,
                          borderRadius: BorderRadius.circular(
                            AppLayout.scaledValue(2),
                          ),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(Language.of(context).uiUse),
                        SvgPicture.string(
                          TopupWallet.logo,
                          key: const ValueKey('topup-metamask-logo'),
                          width: 24,
                          height: 24,
                          semanticsLabel: 'MetaMask',
                        ),
                        Flexible(
                          child: Text(
                            Language.of(context).walletPayWithMetamaskWallet,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 说明独立放在下一行，让左侧标题只与输入框本身水平居中对齐。 / The instructions are placed independently in the next line, so that the left title is only horizontally aligned with the input box itself.
                    _row(
                      '充值金额',
                      TextField(
                        key: const ValueKey('topup-amount'),
                        controller: _amount,
                        focusNode: _amountFocus,
                        autofocus: true,
                        enabled: !_sheetBusy,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [_amountFormatter],
                        decoration: InputDecoration(
                          hintText: Language.of(context).walletEnterTheTopUp,
                        ),
                        onChanged: (_) => setState(() => _sheetError = null),
                        onEditingComplete: () {
                          final quote = _quote;
                          if (quote != null) _amount.text = _displayCoin(quote);
                          FocusScope.of(context).unfocus();
                          setState(() {});
                        },
                      ),
                      bottom: 4,
                    ),
                    Padding(
                      // 与输入框左边缘相比右移一个12号汉字，跟随系统文字缩放。 / Compared with the left edge of the input box, move a No. 12 Chinese character to the right and zoom with the system text.
                      padding: EdgeInsets.only(
                        left:
                            _labelWidth +
                            MediaQuery.textScalerOf(context).scale(12),
                        bottom: 8,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          Language.of(context).walletEachUsDollarBuys,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textTertiary,
                          ),
                        ),
                      ),
                    ),
                    _networkRow(quote),
                    if (_sheetError != null)
                      Text(
                        _sheetError!,
                        style: const TextStyle(color: AppTheme.danger),
                      ),
                  ],
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('topup-confirm'),
                    onPressed: _sheetBusy || quote == null ? null : _pay,
                    child: const Text('确认支付'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _networkRow(TopupPackage? quote) {
    final payment = groupAmountInput('${quote?.payDisplay ?? '0'}.00')!;
    return _row(
      '支付网络',
      LayoutBuilder(
        builder: (context, constraints) {
          // 右侧金额从整行中线起获得宽度，网络名称在其左侧适应窄屏。
          final networkWidth = ((constraints.maxWidth - _labelWidth) / 2).clamp(
            0.0,
            constraints.maxWidth,
          );
          return Row(
            children: [
              SizedBox(
                width: networkWidth,
                child: Row(
                  children: [
                    Flexible(
                      child: Container(
                        key: const ValueKey('topup-network-ethereum'),
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xFF627EEA),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: SvgPicture.asset(
                          'packages/citizen_assets/icons/ethereum.svg',
                          width: 13,
                          height: 13,
                          excludeFromSemantics: true,
                          colorFilter: const ColorFilter.mode(
                            Colors.white,
                            BlendMode.srcIn,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Flexible(
                      flex: 2,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text('以太坊', style: TextStyle(fontSize: 14)),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Semantics(
                  key: const ValueKey('topup-pay-column'),
                  label: '支付金额',
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      '$payment${widget.token}',
                      key: const ValueKey('topup-pay-amount'),
                      style: const TextStyle(
                        color: AppTheme.primary,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
      top: 14,
      bottom: 14,
    );
  }

  Widget _row(
    String title,
    Widget value, {
    double top = 8,
    double bottom = 8,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(0, top, 0, bottom),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: _labelWidth,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(title, style: const TextStyle(fontSize: 14)),
          ),
        ),
        Expanded(child: value),
      ],
    ),
  );

  Future<void> _pay() async {
    final quote = _quote;
    if (_sheetBusy || quote == null) return;
    _amount.text = _displayCoin(quote);
    FocusScope.of(context).unfocus();
    final route = ModalRoute.of(context);
    final accountId = widget.accountId;
    final selection = TopupSelection(
      token: widget.token,
      package: quote,
      network: TopupNetwork.ethereum,
    );
    setState(() {
      _sheetBusy = true;
      _sheetError = null;
    });
    try {
      TopupRecord? record;
      if (widget.paymentOpener != null) {
        record = await widget.paymentOpener!(selection);
      } else {
        AppLog.topupOrder('signing');
        final created = await _store.signOrder(
          TopupDraft.create(selection, accountId),
          TopupWallet.id,
          (payload) async {
            final signature = await signCitizenPayload(
              signing: context.read<CitizenSdk>(),
              context: context,
              accountId: accountId,
              payload: payload,
              action: TopupDraft.action,
              transform: CitizenSigningTransform.raw(),
            );
            AppLog.topupOrder('signed');
            return signature;
          },
          active: () =>
              mounted &&
              widget.accountId == accountId &&
              widget.token == selection.token,
        );
        AppLog.topupOrder('saved');
        if (!mounted) return;
        _orderId = created.payment.orderId;
        _wallet ??= context.read<TopupWalletSession>();
        record = await _wallet!.pay(
          created,
          _store,
          presenting: () => mounted && (route?.isCurrent ?? false),
        );
      }
      if (mounted) _finished(record, null);
    } on Object catch (error) {
      if (_orderId == null) {
        AppLog.topupOrder(
          'failed',
          sdkCode: error is CitizenSdkException ? error.code : null,
        );
      }
      const reasons = {
        '付款组件初始化超时',
        '付款钱包初始化失败',
        '付款组件启动失败',
        '本次付款已结束',
        '付款通信已关闭',
        '充值签名或保存未完成，未创建订单',
      };
      final message = error is StateError && reasons.contains(error.message)
          ? error.message
          : '充值未完成，请核实本地订单';
      if (mounted) _finished(null, message);
    }
  }

  void _finished(TopupRecord? record, String? error) {
    if (!mounted) return;
    if (record != null || error == null) {
      Navigator.of(context).pop(record?.progress == TopupProgress.completed);
      return;
    }
    setState(() {
      _sheetBusy = false;
      _sheetError = error;
    });
  }
}

// 展示原充值明细，仅可补充原付款定位并独立核验，不再次付款。 / Display the original recharge details, only the original payment positioning can be supplemented and verified independently, and will not be paid again.

/// 本地充值详情正文；原交易详情拥有行快照、变更监听、复制和删除。 / The text of the local recharge details; the original transaction details have line snapshots, change monitoring, copying and deletion.
/// 未知原单可补录交易哈希；输入不会直接改变支付状态。 / The transaction hash of unknown original orders can be supplemented; input will not directly change the payment status.
class TopupDetails extends StatefulWidget {
  const TopupDetails({super.key, required this.record, required this.row});
  final Entry record;
  final Widget Function(
    BuildContext context, {
    required String label,
    required String value,
    bool copyable,
  })
  row;
  @override
  State<TopupDetails> createState() => _TopupDetailsState();
}

class _TopupDetailsState extends State<TopupDetails> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      TopupRecord order;
      try {
        order = TopupStore.fromEntry(widget.record);
      } on Object {
        return;
      }
      context.read<TopupUpdates?>()?.refreshIssue(order);
    });
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    final row = widget.row;
    final TopupRecord order;
    try {
      order = TopupStore.fromEntry(record);
    } on Object {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(Language.of(context).walletTheLocalTopUp),
          if (record.orderId != null)
            row(context, label: '订单号', value: record.orderId!),
        ],
      );
    }
    final payment = order.payment;
    return ListView(
      padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
      children: [
        Center(
          child: Text(
            topupPaymentLabel(order),
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 28),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(child: Text(topupRecordStatusLabel(order))),
        const SizedBox(height: 24),
        const Divider(height: 1),
        row(context, label: '订单号', value: payment.orderId, copyable: true),
        row(context, label: '付款币种', value: payment.token),
        row(context, label: '付款网络', value: payment.network.label),
        row(context, label: '付款金额', value: topupPaymentLabel(order)),
        row(
          context,
          label: order.progress == TopupProgress.completed ? '到账公民币' : '预计公民币',
          value: '${formatFen(BigInt.parse(payment.coinFen))} 公民币',
        ),
        row(
          context,
          label: '目标账户',
          value: citizenCc58FromAccountId(
            context.read<CitizenNetwork>(),
            payment.accountId,
          ),
          copyable: true,
        ),
        row(
          context,
          label: '付款地址',
          value: order.payer ?? '付款人尚未确认',
          copyable: true,
        ),
        row(context, label: '收款地址', value: payment.recvAddress, copyable: true),
        row(context, label: '服务来源', value: order.origin),
        row(context, label: '创建时间', value: formatMillisFull(record.createdAt)),
        if (order.nextCheck case final phase?)
          if (order.checkCount > 0)
            row(
              context,
              label: switch (phase) {
                TopupCheck.acceptance => '服务端受理',
                TopupCheck.payment => '付款验证',
                TopupCheck.arrival => '到账核验',
              },
              value: '${order.checkCount}/30轮',
            ),
        if (order.progress == TopupProgress.pending &&
            !order.terminal &&
            order.txid == null &&
            order.wire != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () async {
                final updates = context.read<TopupUpdates>();
                final found = await showDialog<bool>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) =>
                      _RecoverPayment(order: order, updates: updates),
                );
                if (found == true && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        Language.of(context).walletTheOriginalPaymentIs,
                      ),
                    ),
                  );
                }
              },
              child: Text(Language.of(context).walletVerifyTheOriginalPayment),
            ),
          ),
        if (order.requestAt != null)
          row(
            context,
            label: '发币请求',
            value: order.receipt == null ? '请求结果待核实' : '请求已受理',
          ),
        if (order.receipt != null)
          row(
            context,
            label: '发币处理',
            value: order.progress == TopupProgress.completed
                ? '公民币已最终到账'
                : order.receipt?.state == 'paid'
                ? '服务端已发币，等待本机核对到账'
                : order.receipt!.message,
          ),
        if (order.txid != null)
          row(context, label: '付款交易', value: order.txid!, copyable: true),
        if (record.txHash != null)
          row(context, label: '到账交易', value: record.txHash!, copyable: true),
        if (record.confirmedAt != null)
          row(
            context,
            label: '到账时间',
            value: formatMillisFull(record.confirmedAt!),
          ),
        if (record.failReason != null &&
            order.progress != TopupProgress.completed)
          row(
            context,
            label: '异常原因',
            value: switch (record.failReason) {
              'payment_cancelled' => '本次付款已取消，未上传服务端',
              'payment_failed' => '付款链验证未通过，请核实原交易',
              'issuance_request_unresolved' => '服务端受理结果待核实',
              'arrival_unresolved' => '本机尚未核实公民币到账',
              'wallet_probe_failed' => 'MetaMask 未通过付款前检查，本单未发送付款请求',
              'wallet_unauthorized' => '钱包授权已失效，请重新发起充值并完成 MetaMask 授权',
              _ => '付款结果尚未核实，请保留原交易',
            },
          ),
      ],
    );
  }
}

/// 恢复只读原交易；错误就地显示，等待中禁止重复提交。 / Restore read-only original transactions; errors are displayed on the spot, and repeated submission is prohibited while waiting.
class _RecoverPayment extends StatefulWidget {
  const _RecoverPayment({required this.order, required this.updates});
  final TopupRecord order;
  final TopupUpdates updates;
  @override
  State<_RecoverPayment> createState() => _RecoverPaymentState();
}

class _RecoverPaymentState extends State<_RecoverPayment> {
  final _input = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _resultBusy = false;
  String? _resultError;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    if (_resultBusy || !_form.currentState!.validate()) {
      return;
    }
    setState(() {
      _resultBusy = true;
      _resultError = null;
    });
    try {
      await widget.updates.recoverPayment(widget.order, _input.text);
      if (mounted) {
        Navigator.pop(context, true);
      }
    } on Object {
      if (mounted) {
        setState(() {
          _resultBusy = false;
          _resultError = '未能核实原付款，请核对交易哈希或稍后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_resultBusy,
    child: AlertDialog(
      title: Text(Language.of(context).walletVerifyTheOriginalPayment),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(Language.of(context).walletIfYouPaidWith),
              const SizedBox(height: 16),
              TextFormField(
                controller: _input,
                enabled: !_resultBusy,
                maxLength: 66,
                minLines: 1,
                maxLines: 2,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: Language.of(context).uiTransactionHash,
                  hintText: '0x…',
                  errorMaxLines: 3,
                ),
                validator: (value) =>
                    RegExp(r'^0x[0-9a-fA-F]{64}$').hasMatch(value?.trim() ?? '')
                    ? null
                    : '请输入0x开头的64位交易哈希',
                onFieldSubmitted: (_) => _verify(),
              ),
              if (_resultError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _resultError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: _resultBusy ? null : () => Navigator.pop(context, false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: _resultBusy ? null : _verify,
          child: _resultBusy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 8),
                    Text(Language.of(context).uiUnderVerification),
                  ],
                )
              : Text(Language.of(context).uiVerify),
        ),
      ],
    ),
  );
}

String topupPaymentLabel(TopupRecord record) {
  final decimals = TopupConfig.decimals;
  final amount = BigInt.parse(record.payment.payAmount);
  final unit = BigInt.from(10).pow(decimals);
  final fraction = (amount % unit)
      .toString()
      .padLeft(decimals, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '${amount ~/ unit}${fraction.isEmpty ? '' : '.$fraction'} ${record.payment.token}';
}

String topupRecordStatusLabel(TopupRecord record) {
  return switch (record.progress) {
    TopupProgress.pending => record.txid == null ? '待支付' : '待确认',
    TopupProgress.paid => '已确认',
    TopupProgress.completed => '已完成',
  };
}
