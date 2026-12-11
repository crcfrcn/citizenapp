// 提案模型、详情缓存及余额校验。 / Proposal model, detail cache and balance verification.

import 'package:citizen_citizen/proposal.dart' show TransferProposalInfo;
import 'package:citizen_system/sdk.dart';

// 缓存多签转账业务详情，隔离通用提案和其他业务缓存。 / Cache the details of multi-sign transfer business, and isolate general proposals and other business caches.

/// 多签转账提案详情缓存。 / Multi-sign transfer proposal details cache.
///
/// 只缓存 Multisig pallet 解码出的业务详情；通用提案 meta、 / Only cache the business details decoded by Multisig pallet; general proposal meta,
/// runtime 升级和多签管理缓存仍由 proposal/shared 自己维护。 / Runtime upgrade and multi-sign management cache are still maintained by proposal/shared itself.
class MultisigTransferCache {
  static final Map<BigInt, TransferProposalInfo> _transferDetailCache = {};

  /// 获取普通多签转账提案详情。 / Get the details of the ordinary multi-sign transfer proposal.
  static TransferProposalInfo? getTransferDetail(BigInt proposalId) =>
      _transferDetailCache[proposalId];

  /// 存入普通多签转账提案详情。 / Deposit the details of the ordinary multi-sign transfer proposal.
  static void putTransferDetail(BigInt proposalId, TransferProposalInfo detail) =>
      _transferDetailCache[proposalId] = detail;

  /// 清空多签转账缓存。 / Empty the multi-sign transfer cache.
  static void clear() {
    _transferDetailCache.clear();
  }

  /// 使单个多签转账提案缓存失效。 / Invalidate the cache of a single multi-sign transfer proposal.
  static void invalidate(BigInt proposalId) {
    _transferDetailCache.remove(proposalId);
  }
}

// 按提案实际付款账户核对可支配余额并提示不足。 / Check the disposable balance of the actual payment account according to the proposal and prompt it to be insufficient.

/// 按提案的付款账户提示余额不足。 / According to the proposed payment account, the balance is insufficient.
class MultisigTransferBalanceGuard {
  const MultisigTransferBalanceGuard._();

  static BigInt institutionPayAccountRequiredFen(
    CitizenFeeSnapshot fees,
    BigInt additionalDebitFen,
  ) => fees.minimumSelfPayFen + additionalDebitFen;

  static Future<String?> checkInstitutionPayAccountBalance({
    required String payAccountId,
    required String actionLabel,
    required BigInt additionalDebitFen,
    required CitizenFeeSnapshot fees,
    required CitizenSdk chain,
  }) async {
    final balance = await chain.getAccountBalance(
      payAccountId,
      forceRefresh: true,
    );
    final requiredFen = institutionPayAccountRequiredFen(
      fees,
      additionalDebitFen,
    );
    if (balance.freeFen >= requiredFen) return null;
    return '机构公民付账户余额不足，不能$actionLabel。当前余额 '
        '${formatFen(balance.freeFen)} 元，至少需要 ${formatFen(requiredFen)} 元'
        '（含操作费 ${formatFen(fees.minimumFeeFen)} 元、'
        '后续支出 ${formatFen(additionalDebitFen)} 元，支付后须保留 ED）。';
  }

  static Future<String?> checkAdminWalletBalance({
    required CitizenWalletStateAccount wallet,
    required BigInt requiredFeeFen,
    required BigInt edFen,
    required String actionLabel,
    required CitizenSdk chain,
  }) async {
    final balance = await chain.getAccountBalance(
      wallet.accountId,
      forceRefresh: true,
    );
    final requiredFen = requiredFeeFen + edFen;
    if (balance.freeFen >= requiredFen) return null;
    return '管理员钱包余额不足，不能$actionLabel。当前余额 '
        '${formatFen(balance.freeFen)} 元，至少需要 ${formatFen(requiredFen)} 元'
        '（交易费 ${formatFen(requiredFeeFen)} 元，支付后须保留 ED）。';
  }
}
