import 'dart:async';
// 机构转账请求的链上审阅和逐笔签名。

import 'dart:typed_data';

import 'package:citizen_citizen/institution.dart' show InstitutionInfo;
import 'package:citizen_citizen/proposal.dart' show ProposalContext;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/sign.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'service.dart';

enum MultisigTransferKind { transfer, safetyFund }

class MultisigTransferDetailPage extends StatefulWidget {
  const MultisigTransferDetailPage({
    super.key,
    required this.institution,
    required this.proposalId,
    required this.proposalContext,
    this.resolveVoteContext,
    this.kind = MultisigTransferKind.transfer,
    this.readBlock,
    this.readService,
  });

  final InstitutionInfo institution;
  final BigInt proposalId;
  final ProposalContext proposalContext;
  final Future<ProposalContext> Function()? resolveVoteContext;
  final MultisigTransferKind kind;
  final Future<CitizenBlockRef?> Function(Future<void> cancelled)? readBlock;
  final MultisigTransferService Function(CitizenBlockRef block)? readService;

  @override
  State<MultisigTransferDetailPage> createState() =>
      _MultisigTransferDetailPageState();
}

class _MultisigTransferDetailPageState extends State<MultisigTransferDetailPage> {
  InstitutionTransferRequest? _request;
  CitizenWalletStateAccount? _wallet;
  List<CitizenWalletStateAccount> _wallets = [];
  String? _error;
  bool _busy = true;
  final _closed = Completer<void>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _closed.complete();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { _busy = true; _error = null; });
    try {
      final block = await (widget.readBlock?.call(_closed.future) ??
          context.read<CitizenSdk>().getFinalizedHead());
      if (!mounted || block == null) return;
      final service = widget.readService?.call(block)
          ?? MultisigTransferService(chain: context.read<CitizenSdk>(), getFinalizedHead: () async => block);
      final request = await service.fetchTransferRequest(widget.institution.cidNumber, widget.proposalId);
      final scope = await (widget.resolveVoteContext?.call() ?? Future.value(widget.proposalContext));
      if (!mounted) return;
      setState(() {
        _request = request;
        _wallets = scope.adminWallets;
        _wallet = _wallets.length == 1 ? _wallets.single : null;
        _error = request == null ? '该机构转账请求不存在' : null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sign() async {
    final request = _request;
    final wallet = _wallet;
    if (_busy || request == null || wallet == null || request.executed || request.expired) return;
    final sdk = context.read<CitizenSdk>();
    setState(() { _busy = true; _error = null; });
    try {
      await MultisigTransferService(chain: sdk, transactions: sdk).signTransferRequest(
        cid: widget.institution.cidNumber,
        id: widget.proposalId,
        request: request,
        signer: Uint8List.fromList(citizenAccountIdBytes(wallet.accountId)),
        externalSigning: (pending) => showCitizenSdkQrResponse(context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
        ),
      );
      if (mounted) await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    return Scaffold(
      appBar: AppBar(title: const Text('机构转账请求'), actions: [
        IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('请求 ${widget.proposalId}'),
        if (request != null) ...[
          ListTile(title: const Text('付款账户'), subtitle: SelectableText(request.source)),
          ListTile(title: const Text('收款账户'), subtitle: SelectableText(request.recipient)),
          ListTile(title: const Text('收款金额'), subtitle: Text('${request.amount} 分')),
          if (request.remark.isNotEmpty) ListTile(title: const Text('备注'), subtitle: Text(request.remark)),
          ListTile(title: const Text('签署进度'), subtitle: Text('${request.signed}/${request.required}')),
          if (request.executed) const Text('已结算')
          else if (request.expired) const Text('已过期')
          else ...[
            DropdownButton<CitizenWalletStateAccount>(
              value: _wallet, hint: const Text('选择账户管理员钱包'),
              items: [for (final wallet in _wallets) DropdownMenuItem(value: wallet,
                child: Text(wallet.accountId, overflow: TextOverflow.ellipsis))],
              isExpanded: true,
              onChanged: _busy ? null : (wallet) => setState(() => _wallet = wallet),
            ),
            FilledButton(onPressed: _busy || _wallet == null || _error != null ? null : _sign, child: const Text('签署转账')),
          ],
        ],
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Text(_error!),
      ]),
    );
  }
}
