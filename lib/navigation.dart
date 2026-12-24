import 'package:citizen_system/format.dart';
import 'package:flutter/foundation.dart' show listEquals;
// 构造跨业务页面，分派扫码结果和对应跳转。

import 'package:citizen_personal/chain.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_personal/accounts.dart';
import 'package:citizen_personal/proposals.dart';
import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:citizen_wallet/account.dart' show WalletTab;
import 'package:citizen_wallet/transfer.dart'
    show TransactionNavigation, showOnchainTransferDialog, OnchainPaymentPanel;
import 'package:citizen_wallet/history.dart'
    show LocalTxRecordDetailPage, TransactionHistoryPage;
import 'package:citizen_topup/page.dart';
import 'package:citizen_wallet/offbank_rpc.dart' show PettyWalletPage;
import 'package:citizen_multisig/page.dart' show MultisigTransferPage;
import 'package:citizen_multisig/proposal.dart'
    show MultisigTransferProposalAdapter, MultisigTransferProposalFeed;
import 'package:citizen_multisig/service.dart' show MultisigTransferService;
import 'package:citizen_multisig/fund.dart' show SafetyFundTransferPage;
import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, InstitutionPayment;
import 'package:citizen_citizen/proposal.dart' show MultisigProposalDetailPage;
import 'package:citizen_user/user.dart'
    show CurrentUserContext, MyIdPage, MyIdService, RegistrationCoordinator;
import 'package:citizen_user/user.dart' show ContactBookPage;
import 'package:citizen_system/security.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:citizen_chat/chat.dart';
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sign.dart'
    show
        showCitizenSdkQrResponse,
        showQrSigningReview;
import 'dart:math' show Random;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:citizen_system/qr.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart' show IdentityBinding;
import 'package:citizen_wallet/payment.dart' show proceedOffbankPayment;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 提供跨业务页面工厂，保持导航装配集中于根应用。 / Provide a cross-business page factory to keep the navigation assembly concentrated in the root application.

// 工厂只装配页面与弹窗，不保留账户、余额或业务授权副本。 / Factories compose pages and dialogs without retaining account, balance or authorization copies.
final walletNavigation = WalletNavigation(
  transfer: (context, {required accountId}) =>
      showOnchainTransferDialog(context, accountId: accountId),
  history: ({required accountAddress, required accountId}) =>
      TransactionHistoryPage(
        accountAddress: accountAddress,
        accountId: accountId,
      ),
  topup: (context, {required accountId, required token}) =>
      showTopup(context, accountId: accountId, token: token),
  pettyWallet: ({required accountId}) => PettyWalletPage(accountId: accountId),
  identity: () => const MyIdPage(),
  onWalletReady: completeWalletIdentity,
  recordDetail: ({required record}) => LocalTxRecordDetailPage(record: record),
);

Future<void> completeWalletIdentity(
  BuildContext context,
  CitizenWalletState wallet,
) async {
  final identity = context.read<MyIdService?>();
  if (identity == null) return;
  try {
    await identity.completeExistingUser(
      wallet,
      context.read<RegistrationCoordinator>().store,
      context.read<CitizenSdk>(),
    );
  } on Object {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(const SnackBar(content: Text('公民 App 用户登记尚未完成')));
  }
}

final governanceNavigation = GovernanceNavigation(
  subscriberCidNumber: (context) async =>
      (await context.read<CurrentUserContext>().resolve())?.cidNumber,
  proposalFeed: (sdk, {required skipPersonal}) => MultisigTransferProposalFeed(
    service: MultisigTransferService(
      chain: sdk,
      transactions: sdk,
      skipBusinessData: skipPersonal
          ? (_, raw) => PersonalManageService.isRetiredLifecycleRecord(raw)
          : null,
    ),
  ),
  matchesTransferProposal: MultisigTransferProposalAdapter.matches,
  openTransferProposal: MultisigTransferProposalAdapter.openDetail,
  openLocalTransferProposal: MultisigTransferProposalAdapter.openLocalDetail,
  payment:
      (
        kind, {
        required institution,
        required icon,
        required badgeColor,
        required adminWallets,
      }) => switch (kind) {
        InstitutionPayment.transfer => MultisigTransferPage(
          institution: institution,
          icon: icon,
          badgeColor: badgeColor,
          adminWallets: adminWallets,
        ),
        InstitutionPayment.safety => SafetyFundTransferPage(
          institution: institution,
          icon: icon,
          badgeColor: badgeColor,
          adminWallets: adminWallets,
        ),
      },
  proposalDetail:
      ({required institution, required proposalId, required proposalContext}) =>
          MultisigProposalDetailPage(
            institution: institution,
            proposalId: proposalId,
            proposalContext: proposalContext,
          ),
);
final transactionNavigation = TransactionNavigation(
  walletPicker: () => const WalletTab(selectForTrade: true),
  contactPicker: (mode) => ContactBookPage(mode: mode),
);

final personalNavigation = PersonalNavigation(
  transfer:
      ({
        required account,
        required icon,
        required badgeColor,
        required adminWallets,
        required onCreated,
      }) => Builder(
        builder: (context) => MultisigTransferPage.account(
          accountId: account.accountId,
          accountName: account.shortName,
          accountCode: 'PMUL',
          submitPersonal: PersonalManageService(
            chain: context.read<CitizenSdk>(),
            transactions: context.read<CitizenSdk>(),
          ).submitTransfer,
          icon: icon,
          badgeColor: badgeColor,
          adminWallets: adminWallets,
          onProposed: (id, beneficiary, amount) async {
            await PersonalProposalHistoryService(
              chain: context.read<CitizenSdk>(),
            ).recordTransferIfKnown(
              accountId: account.accountId,
              proposalId: id,
              beneficiary: beneficiary,
              amountFen: amount,
            );
            await onCreated(id);
          },
        ),
      ),
);

// 按二维码协议分派到身份、账户和支付等业务页面。 / Assement to business pages such as identity, account and payment according to the QR code agreement.

// 根App拥有扫码后的账户、身份及支付页面组合。 / Root App has a combination of account, identity and payment page after scanning the code.
class AppScanDispatch implements ScanDispatch {
  const AppScanDispatch();

  /// 聊天 tab「扫一扫」统一入口：扫码 → 按协议分派。 / Chat tab "scan" unified entrance: scan the code → assign according to the protocol.
  ///
  /// - 收款 / 链下支付码 → 现有链下支付流程（用 [paymentWallet]）。 / - Collection / off-chain payment code → existing off-chain payment process (with [paymentWallet]).
  /// - signRequest → 用 QR `u` 对应的本机 CitizenWalletStateAccount 签名，与付款钱包无关。 / - signRequest → Sign with the local CitizenWalletStateAccount corresponding to QR `u`, which has nothing to do with the payment wallet.
  /// - 未来其它类型只需在此加分支。 / - In the future, other types only need to add branches here.
  ///
  /// 交易页不再走本分发器：那里的扫码收进收款地址输入框（[AddressScanButton]）， / The transaction page no longer goes to this distributor: scan the code there to receive the collection address input box ([AddressScanButton]),
  /// 只填地址；签名请求（广场账户动作 / 公民身份 / 注册局占号换绑）统一由本入口承接。 / Only fill in the address; the signature request (square account operation / citizenship / registry account change) shall be undertaken by this entrance.
  @override
  Future<void> openScanDispatchFlow({
    required BuildContext context,
    required CitizenWalletStateAccount? paymentWallet,
    CitizenWalletStateAccount? signingAccount,
  }) async {
    final scanned = await Navigator.of(context).push<Object?>(
      MaterialPageRoute(
        builder: (_) => const QrScanPage(mode: QrScanMode.dispatch),
      ),
    );
    if (scanned == null || !context.mounted) {
      return;
    }

    if (scanned is QrScanTransferResult) {
      // 支付分支：此处才要求付款钱包（签名分支不需要）。 / Payment branch: The payment wallet is required here (the signature branch is not required).
      if (paymentWallet == null) {
        _snack(context, '请先选择付款钱包');
        return;
      }
      if (scanned.offbank == null) {
        if (scanned.amount != null ||
            scanned.symbol != null ||
            scanned.memo != null) {
          _snack(context, '收款码缺少清算行');
          return;
        }
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OnchainPaymentPanel(
              title: '确认付款',
              accountId: paymentWallet.accountId,
              initialToAddress: scanned.toAddress,
            ),
          ),
        );
        return;
      }
      await proceedOffbankPayment(
        context: context,
        wallet: paymentWallet,
        result: scanned,
      );
      return;
    }
    if (scanned is CitizenQrScanResult) {
      if (scanned.document.kind == CitizenQrKind.payAccount) {
        await _payAccount(context, scanned.document, paymentWallet);
      } else {
        await _dispatchSignRequest(context, scanned.document, signingAccount);
      }
    }
  }

  /// 我的钱包账户卡“扫码签名”：保留扫码页原 UI，只把业务边界收紧为签名请求。 / My wallet account card "scan code signature": keep the original UI of the code scanning page, and only tighten the business boundary into a signature request.
  ///
  /// 直接分派 SDK 识别的签名请求。 / Directly assign signature requests identified by SDK.
  @override
  Future<void> openAccountScanSignFlow({
    required BuildContext context,
    required CitizenWalletStateAccount account,
  }) async {
    final scanned = await Navigator.of(context).push<CitizenQrScanResult>(
      MaterialPageRoute(
        builder: (_) =>
            const QrScanPage(mode: QrScanMode.signRequest, customTitle: '扫码签名'),
      ),
    );
    if (scanned == null || !context.mounted) {
      return;
    }
    await _dispatchSignRequest(context, scanned.document, account);
  }
}

// 同一链上按实际付款钱包和固定收款账户隔离。锁只属于取得它的付款流程。
final class AccountPayment {
  AccountPayment(String genesis, this.payer, String recipient)
    : key = 'citizenpay:$genesis:$payer:$recipient';

  final String payer;
  final String key;
  static final _active = <String>{};
  bool _held = false;

  bool acquire() {
    if (!_active.add(key)) return false;
    _held = true;
    return true;
  }

  void release() {
    if (_held) _active.remove(key);
    _held = false;
  }

  // 签名前保存原执行定位信息。调用摘要由 SDK 生成，恢复时与来源钱包一起核对。
  String attempt(String executionId, String callHash) =>
      jsonEncode({'executionId': executionId, 'callHash': callHash});

  // 保存失败禁止签名。冷签回扫交给 SDK 前尚未广播，可安全取消。
  // 发起执行或交付回扫后若失联，只允许查原交易。
  Future<CitizenTransactionExecutionCompleted?> execute({
    required CitizenPreparedTransaction prepared,
    required Future<void> Function(String, String) save,
    required Future<void> Function(String) remove,
    required Future<CitizenTransactionExecution> Function() start,
    required Future<String?> Function(CitizenTransactionExternalSigningPending) scan,
    required Future<CitizenTransactionExecutionCompleted> Function(String, String) consume,
    required Future<void> Function(String) cancel,
  }) async {
    if (citizenAccountIdFromBytes(prepared.sourceAccountId) != payer) {
      throw const FormatException('签名账户与付款钱包不一致');
    }
    final id = prepared.preparationId;
    await save(key, attempt(id, citizenAccountIdFromBytes(prepared.callDataHash)));
    var awaitingScan = false;
    try {
      final result = await completeCitizenTransaction(
        await start(),
        requestResponse: (pending) {
          awaitingScan = true;
          return scan(pending);
        },
        consumeResponse: (executionId, response) {
          awaitingScan = false;
          return consume(executionId, response);
        },
        cancelExecution: cancel,
      );
      await remove(key);
      return result;
    } on Object {
      if (awaitingScan) await remove(key);
      rethrow;
    }
  }

  Future<String?> recover({
    required Future<String?> Function(String) load,
    required Future<void> Function(String) remove,
    required Future<CitizenTransactionHistoryPage> Function() sync,
    required CitizenHistoryReader read,
  }) async {
    final raw = await load(key);
    if (raw == null) return null;
    final Object? saved = jsonDecode(raw);
    if (saved case {'executionId': String id, 'callHash': String hash}
        when id.isNotEmpty && RegExp(r'^0x[0-9a-f]{64}$').hasMatch(hash)) {
      final record = await findCitizenTransactionRecord(
        executionId: id,
        account: payer,
        callHash: hash,
        read: ({String? beforeExecutionId, int limit = 100}) =>
            beforeExecutionId == null
                ? sync()
                : read(beforeExecutionId: beforeExecutionId, limit: limit),
      );
      // 截止时间只限制新签名。历史暂缺或仅入块都不能证明原交易失败。
      if (record == null) return '正在核对原付款结果';
      final message = switch (record.status) {
        CitizenTransactionHistoryStatus.finalizedSuccess => '付款已完成',
        CitizenTransactionHistoryStatus.finalizedFailed => '付款已最终失败',
        CitizenTransactionHistoryStatus.poolRejected => '付款交易未被接收',
        CitizenTransactionHistoryStatus.pending ||
        CitizenTransactionHistoryStatus.inBlock => null,
      };
      if (message != null) await remove(key);
      return "${message ?? '原付款交易待确认'}\n${record.transactionHash}";
    }
    throw const FormatException('原付款记录无法核对');
  }
}

Future<void> _payAccount(
  BuildContext context,
  CitizenQrDocument code,
  CitizenWalletStateAccount? initial,
) async {
  final sdk = context.read<CitizenSdk>();
  final network = context.read<CitizenNetwork>();
  final genesis = network.genesisHash;
  if (code.genesisHash != genesis) {
    _snack(context, '收款码与当前链不一致');
    return;
  }
  final recipient = code.accountId!;
  final cid = code.cidNumber!;
  final kind = code.recipientKind!;
  final payee = {
    'recipient_kind': kind == 'person' ? '个人' : '机构',
    'recipient_cid_number': cid,
    'recipient_account_id': citizenCc58FromAccountId(network, recipient),
  };
  final state = await sdk.getWalletState().result;
  if (!context.mounted) return;
  final preferred = initial ?? state.defaultAccount;
  if (preferred == null ||
      !state.accounts.any((a) => a.accountId == preferred.accountId)) {
    _snack(context, '没有可用付款钱包');
    return;
  }
  final prefs = SharedPreferencesAsync();
  var wallet = preferred;
  BigInt? entered;
  while (context.mounted) {
    final payer = wallet.accountId;
    final payment = AccountPayment(genesis, payer, recipient);
    final key = payment.key;
    String? preparationId;
    var executing = false;
    try {
      if (!payment.acquire()) {
        if (context.mounted) _snack(context, '该钱包正在付款');
        return;
      }
      String? recovery;
      try {
        recovery = await payment.recover(
          load: prefs.getString,
          remove: prefs.remove,
          sync: sdk.syncTransactionHistory,
          read: sdk.getTransactionHistory,
        );
      } on Object {
        recovery = '原付款记录无法核对';
      }
      if (!context.mounted) return;
      if (recovery != null) {
        _snack(context, recovery);
        if (state.accounts.length == 1) return;
        payment.release();
        final next = await _pickBindingAccount(context, sdk, payment: true);
        if (next == null || next.accountId == payer) return;
        wallet = next;
        continue;
      }
      var input = '';
      final principal = entered ?? await showDialog<BigInt>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('公民付付款'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            QrReviewFields.preview(dialog, payee),
            TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: '付款金额（元）'),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [const ThousandSeparatorFormatter()],
              onChanged: (text) => input = text,
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
            FilledButton(onPressed: () {
              final value = parseFen(input);
              if (value == null || value <= BigInt.zero) {
                _snack(context, '请输入有效付款金额');
                return;
              }
              Navigator.pop(dialog, value);
            }, child: const Text('下一步')),
          ],
        ),
      );
      if (principal == null || !context.mounted) return;
      entered = principal;
      final amount = formatFen(principal);
      final balanceFuture = sdk.getAccountBalance(payer);
      final feeFuture = sdk.getFeeSnapshot(amountFen: principal);
      final (balance, fees) = await (balanceFuture, feeFuture).wait;
      final enough = balance.freeFen >= principal + fees.feeFen;
      if (!context.mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('确认付款'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              QrReviewFields.preview(dialog, {
                ...payee,
                'payer_account_id': wallet.cc58Address,
                'amount_yuan': '$amount 元',
                'fee_yuan': '${formatFen(fees.feeFen)} 元',
              }),
              Text('可用余额 ${formatFen(balance.freeFen)} 元'),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(wallet.name),
                trailing: state.accounts.length > 1
                    ? const Icon(Icons.chevron_right)
                    : null,
                onTap: state.accounts.length > 1
                    ? () => Navigator.pop(dialog, false)
                    : null,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: enough ? () => Navigator.pop(dialog, true) : null,
              child: Text(enough ? '确认付款' : '余额不足'),
            ),
          ],
        ),
      );
      if (!context.mounted || approved == null) return;
      if (!approved) {
        payment.release();
        final next = await _pickBindingAccount(context, sdk, payment: true);
        if (next == null) return;
        wallet = next;
        continue;
      }
      // 切换钱包并核对未决记录后，才为新付款生成一次授权。
      final random = Random.secure();
      final authorization = citizenAccountIdFromBytes(
        List.generate(32, (_) => random.nextInt(256)),
      );
      final sync = await sdk.getSyncStatus();
      if (!sync.isUsable) throw const FormatException('请等待链同步');
      final deadline = await sdk.getBlockTimestamp(sync.finalized) + 900000;
      if (!context.mounted) return;
      void ensureCurrent() {
        if (DateTime.now().millisecondsSinceEpoch >= deadline) {
          throw const FormatException('付款请求已过期，请重新扫码');
        }
      }

      ensureCurrent();
      final prepared = await sdk.prepareCitizenPayOnce(
        genesisHash: genesis,
        payer: payer,
        recipient: recipient,
        recipientKind: kind,
        recipientCid: cid,
        amount: principal.toString(),
        authorizationId: authorization,
        validUntilMs: deadline,
      );
      preparationId = prepared.preparationId;
      if (!context.mounted) return;
      ensureCurrent();
      final result = await payment.execute(
        prepared: prepared,
        save: prefs.setString,
        remove: prefs.remove,
        start: () async {
          if (!context.mounted) {
            await prefs.remove(key);
            throw const FormatException('付款已取消');
          }
          executing = true;
          return sdk.executePreparedTransaction(prepared.preparationId);
        },
        scan: (pending) async {
          if (!context.mounted) return null;
          final response = await showCitizenSdkQrResponse(
            context,
            request: pending.qrRequest,
            expiresAt: BigInt.from(pending.expiresAt.millisecondsSinceEpoch ~/ 1000),
          );
          if (response != null) ensureCurrent();
          return response;
        },
        consume: sdk.consumePreparedTransactionQrResponse,
        cancel: sdk.cancelPreparedTransactionExecution,
      );
      if (!context.mounted || result == null) return;
      final message = switch (result.resolution) {
        CitizenTransactionResolution.finalizedSuccess => '付款已完成',
        CitizenTransactionResolution.finalizedFailed => '付款已最终失败',
        CitizenTransactionResolution.poolRejected => '付款交易未被接收',
      };
      _snack(
        context,
        '$message\n${citizenAccountIdFromBytes(result.transactionHash)}',
      );
      return;
    } on Object catch (error) {
      if (context.mounted) {
        _snack(
          context,
          error is FormatException
              ? error.message
              : executing
              ? '原付款结果待核对，请重新扫描账户码查看'
              : '暂时无法发起付款',
        );
      }
    } finally {
      try {
        if (!executing && preparationId != null) {
          await sdk.cancelPreparedTransaction(preparationId);
        }
      } finally {
        payment.release();
      }
    }
  }
}

Future<void> _dispatchSignRequest(
  BuildContext context,
  CitizenQrDocument request,
  CitizenWalletStateAccount? requiredAccount,
) async {
  if (request.kind != CitizenQrKind.signRequest || request.action == null) {
    _snack(context, '请扫描签名请求二维码');
    return;
  }
  final sdk = context.read<CitizenSdk>();
  try {
    CitizenWalletStateAccount? account = requiredAccount;
    if (account == null) {
      if (CitizenQrActions.isSelfAccountDomainAction(request.action!) &&
          request.signerAccountId == null) {
        account = await _pickBindingAccount(context, sdk);
      } else {
        final state = await sdk.getWalletState().result;
        for (final candidate in state.accounts) {
          if (candidate.accountId == request.signerAccountId) {
            account = candidate;
            break;
          }
        }
      }
    }
    if (!context.mounted) {
      return;
    }
    if (account == null) {
      _snack(context, '此签名请求的账户不在本机');
      return;
    }
    final result = await showQrSigningReview(
      context,
      request: request,
      accountId: account.accountId,
    );
    if (result == null || !context.mounted) {
      return;
    }
    // 换绑仍按原流程等待finalized绑定；扫码审阅和签名已统一，不建立另一套签名实现。
    // Preserve finalized binding observation after the common signing flow.
    if (request.action == CitizenQrActions.citizenRebind &&
        request.signerAccountId == null) {
      final response = await sdk.parseQr(result.signed.canonicalText);
      final fields = result.review.decoded?.fields;
      if (context.mounted &&
          response.currentAccountSignature != null &&
          fields != null) {
        unawaited(
          _completeRegistryBinding(
            chain: sdk,
            accountSecurity: context.read<AccountSecurityService>(),
            chatRuntime: context.read<ChatRuntime>(),
            target: IdentityBinding(
              genesisHash: fields['genesis_hash']!,
              cidNumber: fields['cid_number']!,
              accountId: result.accountId,
            ),
            expectedAccounts: [
              fields['account_id']!,
              ...?fields['backup_accounts']?.split(' / '),
            ]..[int.parse(fields['slot']!) - 1] = result.accountId,
            expiresAt: request.expiresAt!,
          ),
        );
      }
    }
    if (!context.mounted) {
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => QrSignResponsePage(
          responseData: result.signed.canonicalText,
          reviewEntries: result.review.entries,
        ),
      ),
    );
  } on CitizenSdkException catch (error) {
    if (context.mounted) {
      _snack(context, error.message);
    }
  } on AccountSecurityException catch (error) {
    if (context.mounted) {
      _snack(context, error.message);
    }
  } on Exception {
    if (context.mounted) {
      _snack(context, '扫码签名失败，请重新扫描');
    }
  }
}

Future<void> _completeRegistryBinding({
  required CitizenSdk chain,
  required AccountSecurityService accountSecurity,
  required ChatRuntime chatRuntime,
  required IdentityBinding target,
  required List<String> expectedAccounts,
  required int expiresAt,
}) async {
  final reader = CitizenIdentityChainReader(chain: chain);
  while (DateTime.now().millisecondsSinceEpoch ~/ 1000 <= expiresAt + 600) {
    try {
      final current = await reader.readBindingByCidNumber(target.cidNumber);
      if (current != null &&
          expectedAccounts.contains(target.accountId) &&
          listEquals(
            current.accounts.map(citizenAccountIdFromBytes).toList(),
            expectedAccounts,
          )) {
        await accountSecurity.activateIdentityBinding(
          genesisHash: target.genesisHash,
          cidNumber: target.cidNumber,
          finalizedAccounts: expectedAccounts,
          accountId: target.accountId,
        );
        await chatRuntime.convergeFinalizedBinding(
          ChatBinding(
            bindingScope: target.genesisHash,
            userId: target.cidNumber,
            accountId: target.accountId,
          ),
        );
        accountSecurity.notifyIdentityBindingChanged();
        return;
      }
    } catch (_) {
      // 链暂不可用时继续等待；不猜测生效、不回退绑定或清除所属私有数据。 / Continue to wait when the chain is temporarily unavailable; do not guess to take effect, do not return the binding or clear the private data to which it belongs.
    }
    await Future<void>.delayed(const Duration(seconds: 5));
  }
}

/// 通用扫一扫遇到占号/换绑时，从唯一热钱包的全部账户中选一个；账户卡入口则直接 / When you encounter a number/change the binding, choose one from all the accounts of the unique hot wallet; the account card entrance is directly
/// 使用卡片账户，不进入本选择器。 / Use the card account and do not enter this selector.
Future<CitizenWalletStateAccount?> _pickBindingAccount(
  BuildContext context,
  CitizenSdk wallet, {
  bool payment = false,
}) async {
  final accounts = (await wallet.getWalletState().result).accounts;
  if (!context.mounted) {
    return null;
  }
  if (accounts.isEmpty) {
    _snack(context, payment ? '本机没有可付款的钱包账户' : '本机没有可绑定的钱包账户');
    return null;
  }
  return showModalBottomSheet<CitizenWalletStateAccount>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: EdgeInsets.all(AppLayout.scaledValue(16)),
            child: Text(
              payment
                  ? '选择付款钱包'
                  : Language.of(sheetContext).uiSelectTheAccountTo,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 16),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final account in accounts)
            ListTile(
              title: Text(account.name),
              subtitle: Text(account.cc58Address),
              onTap: () => Navigator.of(sheetContext).pop(account),
            ),
          SizedBox(height: AppLayout.scaled(context, 8)),
        ],
      ),
    ),
  );
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
