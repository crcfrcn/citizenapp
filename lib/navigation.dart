// 跨业务页面工厂及二维码业务分派。 / Cross-business page factory and QR code business distribution.

import 'package:citizen_personal/chain.dart';
import 'package:provider/provider.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_personal/accounts.dart';
import 'package:citizen_personal/proposals.dart';
import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:citizen_wallet/account/page.dart' show WalletTab;
import 'package:citizen_onchain/page.dart' show TransactionNavigation;
import 'package:citizen_wallet/history/page.dart'
    show LocalTxRecordDetailPage, TransactionHistoryPage;
import 'package:citizen_topup/page.dart';
import 'package:citizen_offchain/balance.dart' show PettyWalletPage;
import 'package:citizen_multisig/page.dart' show MultisigTransferPage;
import 'package:citizen_multisig/sweep.dart' show SweepToMainPage;
import 'package:citizen_multisig/fund.dart' show SafetyFundTransferPage;
import 'package:citizen_citizen/page.dart'
    show GovernanceNavigation, InstitutionPayment;
import 'package:citizen_citizen/proposal/detail.dart'
    show MultisigProposalDetailPage;
import 'package:citizen_user/identity/page.dart' show MyIdPage;
import 'package:citizen_user/contacts/page.dart' show ContactBookPage;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/security/access.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:chat/chat.dart';
import 'package:citizen_scanner/scan.dart';
import 'package:citizen_scanner/display.dart';
import 'package:citizen_user/profile/action.dart'
    show
        SquareActionSignException,
        SquareActionSignPrep,
        SquareActionSignService;
import 'package:citizen_user/identity/signing.dart'
    show
        CitizenIdentitySignException,
        CitizenIdentitySignService,
        CitizenOccupySignException,
        CitizenOccupySignService;

import 'package:citizen_chain/service.dart';
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_user/context.dart' show IdentityBinding;
import 'package:citizen_offchain/payment.dart' show proceedOffchainPayment;
import 'package:citizen_system/theme.dart';

// 提供跨业务页面工厂，保持导航装配集中于根应用。 / Provide a cross-business page factory to keep the navigation assembly concentrated in the root application.

// 全部工厂仅构造原有页面，不保留账户、余额或业务授权副本。 / All factories only construct the original page and do not keep copies of accounts, balances or business authorizations.
final walletNavigation = WalletNavigation(
  history: ({required accountAddress, required accountId}) =>
      TransactionHistoryPage(
        accountAddress: accountAddress,
        accountId: accountId,
      ),
  topup: (context, {required accountId, required token}) =>
      showTopup(context, accountId: accountId, token: token),
  pettyWallet: ({required accountId}) => PettyWalletPage(accountId: accountId),
  identity: () => const MyIdPage(),
  recordDetail: ({required record}) => LocalTxRecordDetailPage(record: record),
);
final governanceNavigation = GovernanceNavigation(
  skipBusinessData: (id, raw) =>
      PersonalManageService().decodePersonalProposalData(id, raw) != null,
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
        InstitutionPayment.sweep => SweepToMainPage(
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
    if (scanned == null || !context.mounted) return;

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
    if (scanned == null || !context.mounted) return;
    await _dispatchSignRequest(context, scanned.document, account);
  }
}

Future<void> _dispatchSignRequest(
  BuildContext context,
  CitizenQrDocument request,
  CitizenWalletStateAccount? requiredAccount,
) async {
  final action = request.action;
  if (request.kind != CitizenQrKind.signRequest || action == null) {
    _snack(context, '请扫描公民 App 业务签名请求');
    return;
  }
  if (action == CitizenQrActions.citizenIdentity) {
    await _handleCitizenIdentitySignRequest(context, request, requiredAccount);
  } else if (CitizenQrActions.isSelfAccountDomainAction(action)) {
    await _handleOccupySignRequest(context, request, requiredAccount);
  } else {
    await _handleSquareActionSignRequest(context, request, requiredAccount);
  }
}

Future<void> _handleSquareActionSignRequest(
  BuildContext context,
  CitizenQrDocument request,
  CitizenWalletStateAccount? requiredAccount,
) async {
  final sdk = context.read<CitizenSdk>();
  final service = SquareActionSignService(qr: sdk);

  final SquareActionSignPrep prep;
  try {
    prep = await service.prepare(
      request,
      sdk,
      requiredAccount: requiredAccount,
    );
  } on SquareActionSignException catch (e) {
    if (context.mounted) _snack(context, e.message);
    return;
  }
  if (!context.mounted) return;

  final confirmed = await _showActionConfirm(context, prep);
  if (confirmed != true || !context.mounted) return;

  final String responseData;
  try {
    // 动钱动权 → 读硬件金库、弹一次生物识别。 / Move money and move power → read the hardware vault and bounce biometric identification once.
    responseData = await service.sign(prep, sdk, context);
  } on AccountSecurityException catch (e) {
    if (context.mounted) _snack(context, e.message);
    return;
  } on Exception catch (e) {
    // 兜底：任何签名异常都必须有反馈，永不静默。 / Safety net: always surface signature errors; never fail silently.
    if (context.mounted) _snack(context, '签名失败：$e');
    return;
  }
  if (!context.mounted) return;

  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => QrSignResponsePage(
        responseData: responseData,
        actionLabel: prep.actionLabel,
        reviewEntries: prep.decoded.reviewFields!
            .map((field) => (field.label, field.value))
            .toList(),
      ),
    ),
  );
}

Future<void> _handleCitizenIdentitySignRequest(
  BuildContext context,
  CitizenQrDocument request,
  CitizenWalletStateAccount? signingAccount,
) async {
  final sdk = context.read<CitizenSdk>();
  final service = CitizenIdentitySignService(qr: sdk);
  try {
    final prep = await service.prepare(
      request,
      sdk,
      requiredAccount: signingAccount,
    );
    if (!context.mounted) return;
    final fields = prep.decoded.reviewEntries;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(identityCidUiText(prep.actionLabel)),
        content: Text(
          fields
              .map(
                (field) =>
                    '${identityCidUiText(field.$1)}：${identityCidReviewText(field.$1, field.$2)}',
              )
              .join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确认签名'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final response = await service.sign(prep, sdk, context);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => QrSignResponsePage(
          responseData: response,
          actionLabel: prep.actionLabel,
          reviewEntries: fields,
        ),
      ),
    );
  } on CitizenIdentitySignException catch (error) {
    if (context.mounted) _snack(context, error.message);
  } on AccountSecurityException catch (error) {
    if (context.mounted) _snack(context, error.message);
  } on Exception catch (error) {
    if (context.mounted) _snack(context, '签名失败：$error');
  }
}

/// 注册局占号/换绑：请求 b.u 留空，完整授权模板内的账户槽必须为零；用户选择本机 / Registration office account/change binding: request b.u to leave blank, the account slot in the complete authorization template must be zero; the user selects this machine
/// 热账户后，服务把账户原位填入并签名。确认页展示全部防重放字段，禁止盲签。 / After the hot account, the service will fill in the account in place and sign it. The confirmation page displays all the anti-replay fields, and blind signature is prohibited.
Future<void> _handleOccupySignRequest(
  BuildContext context,
  CitizenQrDocument request,
  CitizenWalletStateAccount? requiredAccount,
) async {
  final sdk = context.read<CitizenSdk>();
  final accountSecurity = context.read<AccountSecurityService>();
  final service = CitizenOccupySignService(qr: sdk);

  final selected = requiredAccount ?? await _pickBindingAccount(context, sdk);
  if (selected == null || !context.mounted) return;

  // 选择账户期间可能已过期，使用 SDK 给出的截止时间关闭原确认入口。 / The account selection period may have expired. Use the deadline given by the SDK to close the original confirmation entrance.
  final expiresAt = request.expiresAt;
  if (expiresAt == null ||
      expiresAt <= DateTime.now().millisecondsSinceEpoch ~/ 1000) {
    _snack(context, '签名请求已过期，请重新扫描');
    return;
  }

  try {
    final prep = await service.prepare(request, selected, sdk);
    if (!context.mounted) return;
    final reviewEntries = <(String, String)>[
      ('创世哈希', prep.genesisHash),
      ('身份CID号', prep.cidNumber),
      if (prep.currentAccountId != null)
        ('当前绑定账户', citizenCc58FromAccountId(prep.currentAccountId!)),
      ('预期绑定版本', prep.expectedBindingRevision.toString()),
      ('过期时间（Unix 秒）', prep.expiresAt.toString()),
      (prep.isOccupy ? '绑定账户' : '新绑定账户', prep.account.cc58Address),
    ];
    final reviewText = reviewEntries
        .map((entry) => '${identityCidUiText(entry.$1)}：${entry.$2}')
        .join('\n');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(identityCidUiText(prep.actionLabel)),
        content: SingleChildScrollView(
          child: IdentityCidSelectableText(
            '${prep.isOccupy ? '把此身份CID号占号绑定到你的账户' : '把此身份CID号换绑到你的新账户'}\n'
            '$reviewText',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确认签名'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final response = await service.sign(prep, sdk, context);
    if (!prep.isOccupy && prep.currentAccount != null) {
      if (!context.mounted) return;
      final chain = context.read<CitizenSdk>();
      final chatRuntime = context.read<ChatRuntime>();
      final target = IdentityBinding(
        genesisHash: prep.genesisHash,
        cidNumber: prep.cidNumber,
        bindRev: prep.expectedBindingRevision.toInt() + 1,
        accountId: prep.account.accountId,
      );
      // 钱包签署响应保持；随后只等待finalized公开绑定，不暂存或重加密私有数据。 / The wallet's signature response is maintained; then only wait for the finalized public binding, and the private data is not temporarily stored or re-encrypted.
      unawaited(
        _completeRegistryBinding(
          chain: chain,
          accountSecurity: accountSecurity,
          chatRuntime: chatRuntime,
          target: target,
          expiresAt: prep.expiresAt.toInt(),
        ),
      );
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => QrSignResponsePage(
          responseData: response,
          actionLabel: prep.actionLabel,
          reviewEntries: reviewEntries,
        ),
      ),
    );
  } on CitizenOccupySignException catch (error) {
    if (context.mounted) _snack(context, error.message);
  } on AccountSecurityException catch (error) {
    if (context.mounted) _snack(context, error.message);
  } on Exception catch (error) {
    if (context.mounted) _snack(context, '签名失败：$error');
  }
}

Future<void> _completeRegistryBinding({
  required CitizenSdk chain,
  required AccountSecurityService accountSecurity,
  required ChatRuntime chatRuntime,
  required IdentityBinding target,
  required int expiresAt,
}) async {
  final reader = CitizenIdentityChainReader(chain: chain);
  while (DateTime.now().millisecondsSinceEpoch ~/ 1000 <= expiresAt + 600) {
    try {
      final current = await reader.readBindingByCidNumber(target.cidNumber);
      if (current?.accountIdText == target.accountId &&
          current?.bindRev == target.bindRev) {
        await accountSecurity.activateIdentityBinding(
          genesisHash: target.genesisHash,
          cidNumber: target.cidNumber,
          bindRev: target.bindRev,
          accountId: target.accountId,
        );
        await chatRuntime.convergeFinalizedBinding(
          ChatBinding(
            bindingScope: target.genesisHash,
            userId: target.cidNumber,
            bindingRevision: target.bindRev,
            accountId: target.accountId,
          ),
        );
        accountSecurity.notifyIdentityBindingChanged();
        return;
      }
      if (current != null && current.bindRev > target.bindRev) {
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
  if (!context.mounted) return null;
  if (accounts.isEmpty) {
    _snack(context, '本机没有可绑定的钱包账户');
    return null;
  }
  return showModalBottomSheet<CitizenWalletStateAccount>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.all(AppLayout.scaledValue(16)),
            child: Text(
              '选择要绑定到该身份CID号的账户',
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 16),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final account in accounts)
            ListTile(
              title: Text(account.name),
              subtitle: Text(_shortAddress(account.cc58Address)),
              onTap: () => Navigator.of(sheetContext).pop(account),
            ),
          SizedBox(height: AppLayout.scaled(context, 8)),
        ],
      ),
    ),
  );
}

Future<bool?> _showActionConfirm(
  BuildContext context,
  SquareActionSignPrep prep,
) {
  final fieldLines = prep.decoded.reviewFields!
      .map(
        (field) =>
            '${identityCidUiText(field.label)}：${identityCidFieldText(field.key, field.value)}',
      )
      .join('\n');
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('确认签名'),
      content: Text(
        '账户：${_shortAddress(prep.account.cc58Address)}\n'
        '动作：${identityCidUiText(prep.actionLabel)}\n'
        '$fieldLines\n\n'
        '确认后将用本机钱包对此操作签名。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('确认签名'),
        ),
      ],
    ),
  );
}

String _shortAddress(String address) {
  if (address.length <= 12) return address;
  return '${address.substring(0, 6)}…${address.substring(address.length - 6)}';
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
