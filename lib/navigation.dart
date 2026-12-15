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
    show TransactionNavigation, showOnchainTransferDialog;
import 'package:citizen_wallet/history.dart'
    show LocalTxRecordDetailPage, TransactionHistoryPage;
import 'package:citizen_topup/page.dart';
import 'package:citizen_wallet/clearing.dart' show PettyWalletPage;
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

import 'package:flutter/material.dart';
import 'package:citizen_chat/chat.dart';
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sign.dart' show showQrSigningReview;
import 'package:citizen_system/qr.dart';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart' show IdentityBinding;
import 'package:citizen_wallet/payment.dart' show proceedOffchainPayment;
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
            chain: context.read<CitizenSdk>(), transactions: context.read<CitizenSdk>(),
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
      await proceedOffchainPayment(
        context: context,
        wallet: paymentWallet,
        result: scanned,
      );
      return;
    }
    if (scanned is CitizenQrScanResult) {
      await _dispatchSignRequest(context, scanned.document, signingAccount);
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
          actionLabel: result.review.actionLabel!,
          reviewEntries: result.entries,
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
      if (current != null && expectedAccounts.contains(target.accountId) &&
          listEquals(current.accounts.map(citizenAccountIdFromBytes).toList(), expectedAccounts)) {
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
  CitizenSdk wallet,
) async {
  final accounts = (await wallet.getWalletState().result).accounts;
  if (!context.mounted) {
    return null;
  }
  if (accounts.isEmpty) {
    _snack(context, '本机没有可绑定的钱包账户');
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
              Language.of(sheetContext).uiSelectTheAccountTo,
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
