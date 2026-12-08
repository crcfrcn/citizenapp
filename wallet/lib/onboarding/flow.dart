// 创建、导入共用流程。 / Create and import shared processes.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security/access.dart';
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';
import 'package:citizen_wallet/history/service.dart'
    show walletRefreshRequester;

// 协调SDK钱包准备和提交及原备份界面的保护生命周期。 / Coordinate the preparation and submission of SDK wallets and the protection lifecycle of the original backup interface.

/// 只映射SDK事实到原提示；App不再根据数据库错误字符串猜测底层状态。 / Only map the SDK fact to the original prompt; the App no longer guesses the underlying state according to the database error string.
bool isWalletLocalStoreError(Object? error) =>
    error is CitizenSdkException && error.code == CitizenSdkErrorCode.storage;

String walletLocalStoreErrorMessage(Object? error) {
  if (error is TimeoutException) return '本地钱包读取超时，请重试';
  if (error is CitizenSdkException) {
    return switch (error.code) {
      CitizenSdkErrorCode.busy ||
      CitizenSdkErrorCode.queueFull => '本地钱包正忙，请稍后重试',
      CitizenSdkErrorCode.storage => '本地钱包存储读取失败，请重试',
      CitizenSdkErrorCode.timeout => '本地钱包读取超时，请重试',
      CitizenSdkErrorCode.integrity => '本地钱包记录校验失败，请查看诊断',
      CitizenSdkErrorCode.panic ||
      CitizenSdkErrorCode.internal => '本地钱包读取失败，请查看诊断后重试',
      CitizenSdkErrorCode.cancelled => '本地钱包读取已取消，请重试',
      _ => '本地钱包读取失败，请重试',
    };
  }
  return '本地钱包读取失败，请重试';
}

String walletOperationErrorMessage(Object error) {
  if (isWalletLocalStoreError(error)) {
    return walletLocalStoreErrorMessage(error);
  }
  if (error is CitizenSdkException) return error.message;
  return '$error';
}

/// 只负责原备份界面的可见期；系统认证尚未显示秘密时允许临时失焦。 / Only responsible for the visible period of the original backup interface; temporary out-of-focus is allowed when the system authentication has not shown the secret.
class _WalletBackupLifecycle extends WidgetsBindingObserver {
  _WalletBackupLifecycle(this.revoke, this.isVisible);
  final VoidCallback revoke;
  final bool Function() isVisible;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (state == AppLifecycleState.inactive && !isVisible()) return;
    revoke();
  }
}

/// 保留原创建成功后显示备份的顺序；准备、派生和持久提交全部由SDK执行。 / Keep the order in which the backup is displayed after the original creation is successful; preparation, derivation and persistent submission are all executed by the SDK.
/// 备份文本只在原弹窗存续期使用，不持久化、不复制到日志；普通签名不走此通道。 / The backup text is only used in the original pop-up window for renewal. It is not persistent and does not copy to the log; ordinary signatures do not use this channel.
Future<CitizenWalletProfile> runCreateWalletFlow(
  BuildContext context, {
  required int wordCount,
  String password = '',
  CitizenSdkOperation<CitizenSdkPreparedWallet> Function({
    required CitizenWalletWordCount wordCount,
    String password,
  })?
  prepareWallet,
  Future<CitizenWalletProfile> Function(CitizenSdkPreparedWallet prepared)?
  commitWallet,
}) async {
  final sdk = context.read<CitizenSdk>();
  final wallet = sdk;
  CitizenSdkPreparedWallet? prepared;
  CitizenSdkRecoveryPhrase? phrase;
  var protected = false;
  var mnemonic = '';
  var revoked = false;
  ModalRoute<void>? backupRoute;
  void revoke() {
    revoked = true;
    mnemonic = '';
    final route = backupRoute;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    final owned = phrase;
    if (owned != null) unawaited(owned.release().catchError((Object _) {}));
  }

  final lifecycle = _WalletBackupLifecycle(revoke, () => backupRoute != null);
  WidgetsBinding.instance.addObserver(lifecycle);
  try {
    prepared = await (prepareWallet ?? wallet.prepareWalletCreation)(
      wordCount: CitizenWalletWordCount.values.singleWhere(
        (value) => value.value == wordCount,
      ),
      password: password,
    ).result;
    if (!context.mounted || revoked) {
      throw const CitizenSdkException(
        code: CitizenSdkErrorCode.cancelled,
        message: '创建页面已关闭',
      );
    }
    phrase = await prepared.recoveryPhrase();
    if (!context.mounted || revoked) {
      throw const CitizenSdkException(
        code: CitizenSdkErrorCode.cancelled,
        message: '创建页面已关闭',
      );
    }
    final refresh = walletRefreshRequester(context);
    final created = await (commitWallet ?? ((value) => value.commit().result))(
      prepared,
    );
    refresh(created.accounts.map((account) => account.accountId));
    if (!context.mounted || revoked) return created;
    if (phrase.isClosed) return created;
    unawaited(phrase.closed.then((_) => revoke()));
    mnemonic = utf8.decode(phrase.bytes);
    await ScreenshotGuard.enable();
    protected = true;
    if (!context.mounted || revoked) return created;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        backupRoute = ModalRoute.of<void>(context);
        // showDialog接纳与首次build之间也可能退后台；不得再展示迟到秘密。 / ShowDialog may also withdraw from the background between acceptance and the first build; do not show the late secret anymore.
        if (revoked) scheduleMicrotask(revoke);
        return AlertDialog(
          title: Text(Language.of(context).walletBackUpYourRecovery),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(Language.of(context).walletCitizenappDoesNotStore),
              SizedBox(height: AppLayout.scaled(context, 12)),
              Text(
                mnemonic,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(Language.of(context).uiIHaveBackedUp),
            ),
          ],
        );
      },
    );
    return created;
  } finally {
    revoked = true;
    mnemonic = '';
    WidgetsBinding.instance.removeObserver(lifecycle);
    backupRoute = null;
    try {
      await phrase?.release();
    } finally {
      try {
        await prepared?.release();
      } finally {
        if (protected) await ScreenshotGuard.disable();
      }
    }
  }
}
