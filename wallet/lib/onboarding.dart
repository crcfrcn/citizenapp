// 创建钱包、导入冷热账户，处理助记词、钱包密码和备份流程。

import 'dart:async';
import 'dart:convert';

import 'package:citizen_system/scan.dart' show QrScanMode, QrScanPage;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_wallet/history.dart' show walletRefreshRequester;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart' show SvgPicture;
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 提供首次钱包词数选择、创建及冷账户导入入口并等待备份完成。 / Provide the first wallet word selection, creation and cold account import entrance and wait for the backup to be completed.

/// 首次没有冷热账户时承载原初始化UI；SDK负责真实状态与输入、持久化规则。 / When there is no hot and cold account for the first time, it carries the original initialization UI; SDK is responsible for the real state, input and persistence rules.
/// 顶部复用公民Logo，助记词与冷钱包导入入口同排；冷入口不依赖本机热金库。 / The top reuses the citizen Logo, and the mnemonic phrase is in the same row as the cold wallet import entrance; the cold entrance does not rely on the local hot vault.
class CreateWalletOnboardingPage extends StatefulWidget {
  const CreateWalletOnboardingPage({
    super.key,
    required this.onCreated,
    this.deviceSecureProbe,
    this.passwordValidator,
    this.prepareWallet,
    this.commitWallet,
  });

  /// 钱包就绪回调（创建或导入成功后触发，WalletGate 收到翻转到主界面）。 / Wallet ready callback (triggered after successful creation or import, WalletGate receives flip to the main interface).
  final VoidCallback onCreated;

  /// UI测试可注入探测；正式运行只读取SDK的系统安全能力事实。 / UI tests may inject probes; production reads only the SDK's reported system-security capabilities.
  final Future<bool> Function()? deviceSecureProbe;

  /// 页面只接收操作及读取边界；默认仍使用SDK真实准备资源与原备份流程。 / The page only receives operations and read boundaries; by default, it still uses SDK real preparation resources and the original backup process.
  final Future<void> Function(String password)? passwordValidator;
  final CitizenSdkOperation<CitizenSdkPreparedWallet> Function({
    required CitizenWalletWordCount wordCount,
    String password,
  })?
  prepareWallet;
  final Future<CitizenWalletProfile> Function(
    CitizenSdkPreparedWallet prepared,
  )?
  commitWallet;

  @override
  State<CreateWalletOnboardingPage> createState() =>
      _CreateWalletOnboardingPageState();
}

class _CreateWalletOnboardingPageState extends State<CreateWalletOnboardingPage>
    with WidgetsBindingObserver {
  /// null = 检测中；createWallet 前置要求系统锁屏已开启，未开启时禁用创建。 / Null = detecting; createWallet front requires that the system lock screen is turned on, and the creation is disabled when it is not turned on.
  bool? _deviceSecure;
  bool _creating = false;
  bool _createInFlight = false;
  int _wordCount = 12;
  String? _createError;
  final TextEditingController _createPasswordController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _probeDeviceSecure();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _createPasswordController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 用户去系统设置开完锁屏回到前台，自动复检。 / The user goes to the system settings and returns to the front desk after opening the lock screen for automatic re-examination.
    if (state == AppLifecycleState.resumed) {
      _probeDeviceSecure();
    }
  }

  Future<void> _probeDeviceSecure() async {
    bool secure;
    try {
      final probe = widget.deviceSecureProbe;
      if (probe != null) {
        secure = await probe();
      } else {
        final capabilities = await context.read<CitizenSdk>().getCapabilities();
        secure =
            capabilities[CitizenCapabilityName.hardwareVault].available &&
            capabilities[CitizenCapabilityName.userAuthentication].available;
      }
    } catch (_) {
      // 探测不可用按未开锁屏处理（fail-closed），与 createWallet 的前置一致。 / Detection is not available for fail-closed screen processing, which is consistent with the front of createWallet.
      secure = false;
    }
    if (!mounted) return;
    setState(() => _deviceSecure = secure);
  }

  Future<void> _create() async {
    // SDK校验是异步的；只锁住本次入口，不提前改变原按钮文案或密码确认时序。 / SDK verification is asynchronous; only lock this entrance, do not change the original button copy or password confirmation timing in advance.
    if (_createInFlight) return;
    _createInFlight = true;
    try {
      late final String password;
      try {
        password = _createPasswordController.text;
        await (widget.passwordValidator ??
            ((value) => validateWalletPasswordInput(context, value)))(password);
        if (!mounted) return;
      } catch (e) {
        if (!mounted) return;
        setState(() => _createError = '$e');
        return;
      }
      if (!await confirmWalletPasswordUse(context, password) || !mounted) {
        return;
      }
      // 确认后立即清空可见输入；原始输入只交SDK校验和规范化，不把 password / Empty the visible input immediately after confirmation; the original input only submits the SDK checksum for normalization, and do not put the password
      // 留在页面 controller、钱包数据库或安全存储。 / Stay in the page controller, wallet database or secure storage.
      _createPasswordController.clear();
      setState(() {
        _creating = true;
        _createError = null;
      });
      try {
        await runCreateWalletFlow(
          context,
          wordCount: _wordCount,
          password: password,
          prepareWallet: widget.prepareWallet,
          commitWallet: widget.commitWallet,
        );
        if (!mounted) return;
        widget.onCreated();
      } catch (e) {
        AppLog.d('onboarding wallet create failed');
        if (!mounted) return;
        setState(() => _createError = walletOperationErrorMessage(e));
        // 创建失败常见原因是锁屏状态变化，顺手复检刷新警示卡。 / The common reason for the failure of creation is the change in the status of the lock screen, and the refresh of the warning card by the way.
        _probeDeviceSecure();
        // fail-closed：钱包失败及恢复事实由SDK维护，弹窗提示后停留创建页可重试。 / Fail-closed: The fact of wallet failure and recovery is maintained by SDK. After the pop-up window prompts, you can stay on the creation page and try again.
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(Language.of(context).uiFailedToCreateWallet),
            content: Text(walletOperationErrorMessage(e)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        );
      } finally {
        if (mounted) {
          setState(() => _creating = false);
        }
      }
    } finally {
      _createInFlight = false;
    }
  }

  Future<void> _openImport() async {
    // 复用 ImportWalletPage：其内部 importWallet 为 fail-closed（钱包本地落库成功才 / Reuse ImportWalletPage: its internal importWallet fails closed and only succeeds after the wallet has been persisted locally,
    // pop(true)，失败弹窗并保留助记词）。导入不发起MLS设备登记；实际业务确认 / Pop(true), failure pop-up window and keep mnemonic phrase). Import does not initiate MLS device registration; actual business confirmation
    // 本机设备未登记时才进入获准登记，页面门禁不参与。 / Only when the equipment of this machine is not registered can it be approved for registration, and the page access control does not participate.
    // 返回 true 即钱包就绪，放行进 App。 / Return true, that is, the wallet is ready, and the app is released.
    final imported = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => const ImportWalletPage()));
    if (!mounted) return;
    if (imported == true) {
      widget.onCreated();
    }
  }

  Future<void> _openColdImport() async {
    final imported = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const ImportColdWalletPage()),
    );
    if (mounted && imported == true) widget.onCreated();
  }

  @override
  Widget build(BuildContext context) {
    final canCreate = _deviceSecure == true && !_creating;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppTheme.scaffoldBg,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: AppLayout.scaled(context, 420),
              ),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
                children: [
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(14),
                      ),
                      child: Image.asset(
                        'packages/citizen_assets/logo/icon180.png',
                        width: AppLayout.scaled(context, 56),
                        height: AppLayout.scaled(context, 56),
                      ),
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 16)),
                  Text(
                    Language.of(context).uiCreateWallet,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 20),
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  Text(
                    Language.of(context).walletWalletAccountsAreThe,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      height: 1.6,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 24)),
                  if (_deviceSecure == false) ...[
                    _buildDeviceLockWarning(),
                    SizedBox(height: AppLayout.scaled(context, 16)),
                  ],
                  Text(
                    Language.of(context).walletRecoveryPhraseLength,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.textTertiary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  _WordCountCard(
                    wordCount: 12,
                    subtitle: '128 位熵 · 标准安全强度',
                    recommended: true,
                    selected: _wordCount == 12,
                    onTap: () => setState(() => _wordCount = 12),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 10)),
                  _WordCountCard(
                    wordCount: 18,
                    subtitle: '192 位熵 · 安全性更高',
                    recommended: false,
                    selected: _wordCount == 18,
                    onTap: () => setState(() => _wordCount = 18),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 10)),
                  _WordCountCard(
                    wordCount: 24,
                    subtitle: '256 位熵 · 安全性更高',
                    recommended: false,
                    selected: _wordCount == 24,
                    onTap: () => setState(() => _wordCount = 24),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 16)),
                  WalletPasswordField(controller: _createPasswordController),
                  SizedBox(height: AppLayout.scaled(context, 20)),
                  const _SecurityNoteRow(
                    icon: Icons.vpn_key_outlined,
                    text: '账户私钥经硬件加密储存在本机，本机不会保存助记词',
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  const _SecurityNoteRow(
                    icon: Icons.lock_outline,
                    text: '每次动钱动权（转账/投票/发布）需通过指纹或人脸验证',
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  const _SecurityNoteRow(
                    icon: Icons.edit_outlined,
                    text: '请手抄助记词；设置密码时还必须单独记住密码',
                  ),
                  SizedBox(height: AppLayout.scaled(context, 24)),
                  if (_createError != null) ...[
                    Text(
                      _createError!,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 12),
                        color: AppTheme.danger,
                      ),
                    ),
                    SizedBox(height: AppLayout.scaled(context, 8)),
                  ],
                  SizedBox(
                    height: AppLayout.scaled(context, 48),
                    child: FilledButton(
                      onPressed: canCreate ? _create : null,
                      child: Text(
                        _creating
                            ? Language.of(context).creating
                            : Language.of(context).uiCreateWallet,
                      ),
                    ),
                  ),
                  if (_deviceSecure == false) ...[
                    SizedBox(height: AppLayout.scaled(context, 10)),
                    Text(
                      Language.of(context).uiYouCanCreateIt,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 11),
                        color: AppTheme.textTertiary,
                      ),
                    ),
                  ],
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  // 等宽入口两侧各收两个字宽，使按钮中心各向中间移动一个字宽。 / Both sides of the equal-width entrance are two words wide, so that the center of the button is moved one word wide to the middle.
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 28),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: canCreate ? _openImport : null,
                            child: Text(
                              Language.of(context).walletImportRecoveryPhrase,
                            ),
                          ),
                        ),
                        Expanded(
                          child: TextButton(
                            onPressed: _creating ? null : _openColdImport,
                            child: Text(
                              Language.of(context).uiImportColdWallet,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceLockWarning() {
    return Container(
      padding: EdgeInsets.all(AppLayout.scaledValue(14)),
      decoration: AppTheme.bannerDecoration(AppTheme.warning),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: AppLayout.scaledValue(18),
                color: AppTheme.warning,
              ),
              SizedBox(width: AppLayout.scaledValue(8)),
              Expanded(
                child: Text(
                  Language.of(context).uiSystemLockScreenNot,
                  style: TextStyle(
                    fontSize: AppLayout.scaledValue(13),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppLayout.scaledValue(6)),
          Padding(
            padding: EdgeInsets.only(left: AppLayout.scaledValue(26)),
            child: Text(
              Language.of(context).walletWalletKeysDependOn,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12),
                height: 1.55,
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(10)),
          Padding(
            padding: EdgeInsets.only(left: AppLayout.scaledValue(26)),
            child: OutlinedButton(
              onPressed: _probeDeviceSecure,
              child: Text(Language.of(context).uiRetest),
            ),
          ),
        ],
      ),
    );
  }
}

class _WordCountCard extends StatelessWidget {
  const _WordCountCard({
    required this.wordCount,
    required this.subtitle,
    required this.recommended,
    required this.selected,
    required this.onTap,
  });

  final int wordCount;
  final String subtitle;
  final bool recommended;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surfaceCard,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 14),
            vertical: AppLayout.scaled(context, 12),
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            border: Border.all(
              color: selected ? AppTheme.primary : AppTheme.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          Language.of(
                            context,
                          ).walletRecoveryWords((wordCount).toString()),
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 15),
                            fontWeight: FontWeight.w600,
                            color: selected
                                ? AppTheme.primary
                                : AppTheme.textPrimary,
                          ),
                        ),
                        if (recommended) ...[
                          SizedBox(width: AppLayout.scaled(context, 6)),
                          Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: AppLayout.scaled(context, 7),
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.primary,
                              borderRadius: BorderRadius.circular(
                                AppLayout.scaledValue(8),
                              ),
                            ),
                            child: Text(
                              Language.of(context).uiRecommended,
                              style: TextStyle(
                                fontSize: AppLayout.scaled(context, 10.5),
                                fontWeight: FontWeight.w500,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: AppLayout.scaled(context, 2)),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 11.5),
                        color: selected
                            ? AppTheme.primary
                            : AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.check_circle : Icons.circle_outlined,
                size: AppLayout.scaled(context, 20),
                color: selected ? AppTheme.primary : AppTheme.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SecurityNoteRow extends StatelessWidget {
  const _SecurityNoteRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: AppLayout.scaled(context, 15),
          color: AppTheme.primary,
        ),
        SizedBox(width: AppLayout.scaled(context, 8)),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11.5),
              height: 1.5,
              color: AppTheme.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

// 采集助记词和可选密码，等待SDK真实导入成功后返回。 / Collect mnemonic phrase and optional password, and return after the real import of SDK is successful.

/// 导入热钱包页：输入助记词 → 验证 → 落库。 / Hot-wallet import page: enter the mnemonic, validate it, then persist the wallet.
///
/// **fail-closed**：`importWallet` 保证钱包本地落库成功才返回，此时 `pop(true)` / Fail closed: importWallet guarantees the wallet is persisted locally before returning; at that point pop(true)
/// 交由调用方（钱包页 / 首启门禁）决定进入；失败按SDK真实终态抛出，弹窗提示后停留 / Leave it to the caller (wallet page / first open access control) to decide to enter; failure is thrown according to the real final state of SDK, and the pop-up window prompts to stay.
/// 本页、助记词保留在输入框（仅成功路径 clear），用户可直接重试。MLS设备不在导入时 / this page, retaining the mnemonic in the input box, which is cleared only on success, so the user can retry directly. The MLS device is not, during import,
/// 登记；普通认证复用已有MLS身份，实际业务确认未登记时才进入获准登记，不增加页面授权流程。 / Registration; General authentication reuses existing MLS identity, and the actual business confirms that it is not registered until it is approved for registration, and the page authorization process is not increased.
class ImportWalletPage extends StatefulWidget {
  const ImportWalletPage({super.key, this.importWallet});

  /// 业务操作边界；缺省使用SDK实际导入并保留其取消与终态。 / Business operation boundary; default to use SDK to actually import and keep its cancellation and end state.
  final CitizenSdkOperation<CitizenWalletProfile> Function({
    required String mnemonic,
    String password,
  })?
  importWallet;

  @override
  State<ImportWalletPage> createState() => _ImportWalletPageState();
}

class _ImportWalletPageState extends State<ImportWalletPage> {
  final TextEditingController _mnemonicController = TextEditingController();
  final TextEditingController _importPasswordController =
      TextEditingController();
  bool _isImporting = false;
  String? _importError;
  CitizenSdkOperation<CitizenWalletProfile>? _operation;

  @override
  void initState() {
    super.initState();
    // 本页始终承载助记词与可选钱包密码，进入即持有进程级截屏保护。 / This page always carries mnemonic phrase and optional wallet password, and you can hold process-level screenshot protection when you enter.
    unawaited(ScreenshotGuard.enable());
  }

  Future<void> _import() async {
    setState(() {
      _importError = null;
      _isImporting = true;
    });
    try {
      final password = _importPasswordController.text;
      await validateWalletPasswordInput(context, password);
      if (!mounted) return;
      if (!await confirmWalletPasswordUse(context, password) || !mounted) {
        return;
      }
      final refresh = walletRefreshRequester(context);
      final mnemonic = _mnemonicController.text;
      final operation =
          (widget.importWallet ?? context.read<CitizenSdk>().importWallet)(
            mnemonic: mnemonic,
            password: password,
          );
      _operation = operation;
      final imported = await operation.result;
      refresh(imported.accounts.map((account) => account.accountId));
      if (!mounted) return;
      // 钱包名是本机标签，导入后保留本机默认值；公开昵称由 cid_number 对应的 / The wallet name is the local label, and the default value of the local machine is retained after importing; the public nickname is corresponding to cid_number.
      // display_name 独立恢复，本流程不得联网改写钱包标签。 / display_name is restored independently, and this process is not allowed to rewrite the wallet label online.
      _mnemonicController.clear();
      _importPasswordController.clear();
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importError = walletOperationErrorMessage(e);
      });
      // fail-closed：钱包失败与恢复事实由SDK维护。弹窗提示后停留导入页， / Fail-closed: Wallet failure and recovery facts are maintained by SDK. Stay on the import page after the pop-up window prompts,
      // 助记词保留在输入框（仅成功路径 clear），用户可直接重试。 / Mnemonic phrase is kept in the input box (only the success path is clear), and users can try again directly.
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(Language.of(context).uiImportFailed),
          content: Text(walletOperationErrorMessage(e)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(Language.of(context).retry),
            ),
          ],
        ),
      );
    } finally {
      _operation = null;
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  @override
  void dispose() {
    final operation = _operation;
    if (operation != null) {
      unawaited(
        operation.cancel().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
    unawaited(ScreenshotGuard.disable());
    _mnemonicController.clear();
    _importPasswordController.clear();
    _mnemonicController.dispose();
    _importPasswordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).walletEnterRecoveryPhrase),
      ),
      body: ListView(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        children: [
          Bip39InputField(controller: _mnemonicController, wordCount: 0),
          SizedBox(height: AppLayout.scaled(context, 12)),
          WalletPasswordField(controller: _importPasswordController),
          SizedBox(height: AppLayout.scaled(context, 12)),
          if (_importError != null)
            Text(_importError!, style: const TextStyle(color: AppTheme.danger)),
          FilledButton(
            onPressed: _isImporting ? null : _import,
            child: Text(
              _isImporting
                  ? Language.of(context).importing
                  : Language.of(context).confirmImport,
            ),
          ),
        ],
      ),
    );
  }
}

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

// 提供由SDK词表驱动的助记词输入和单词补全。 / Provide mnemonic phrase input and word complement driven by SDK word list.

/// BIP39 助记词输入组件，支持单词自动补全。 / BIP39 mnemonic phrase input component, which supports automatic word filling.
///
/// 用户输入字母时，自动展示匹配的 BIP39 单词供选择。 / When the user enters letters, the matching BIP39 words are automatically displayed for selection.
/// 选中后自动补全并跳到下一个单词。 / After selecting, it will automatically complete and jump to the next word.
class Bip39InputField extends StatefulWidget {
  const Bip39InputField({
    super.key,
    required this.controller,
    this.wordCount = 12,
  });

  final TextEditingController controller;

  /// 期望的助记词单词数量（12、18或24）。 / The desired number of mnemonic phrase words (12, 18 or 24).
  final int wordCount;

  @override
  State<Bip39InputField> createState() => _Bip39InputFieldState();
}

class _Bip39InputFieldState extends State<Bip39InputField> {
  List<String> _suggestions = [];

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  Future<void> _onTextChanged() async {
    final text = widget.controller.text;
    final currentWord = _currentWord(text);

    if (currentWord.isEmpty) {
      if (_suggestions.isNotEmpty) setState(() => _suggestions = []);
      return;
    }

    final prefix = currentWord.toLowerCase();
    List<String> matches;
    try {
      matches = await context.read<CitizenSdk>().wordSuggestions(prefix);
    } catch (_) {
      matches = const [];
    }
    if (!mounted || widget.controller.text != text) return;
    setState(() => _suggestions = matches);
  }

  /// 提取末尾未完成单词；保留原交互，不按任意光标位置另算候选。 / Extract unfinished words at the end; keep the original interaction, and do not count the candidates according to any cursor position.
  String _currentWord(String text) {
    if (text.isEmpty) return '';
    // 如果末尾是空格，说明上一个单词已输完 / If there is a space at the end, it means that the previous word has been entered.
    if (text.endsWith(' ')) return '';
    final parts = text.split(RegExp(r'\s+'));
    return parts.isEmpty ? '' : parts.last;
  }

  void _selectWord(String word) {
    final text = widget.controller.text;
    final trimmed = text.trimRight();
    final parts = trimmed.split(RegExp(r'\s+'));

    // 替换最后一个不完整的单词 / Replace the last incomplete word
    if (parts.isNotEmpty) {
      parts[parts.length - 1] = word;
    } else {
      parts.add(word);
    }

    final newText = '${parts.join(' ')} ';
    widget.controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: newText.length),
    );
    setState(() => _suggestions = []);
  }

  int get _enteredWordCount {
    final text = widget.controller.text.trim();
    if (text.isEmpty) return 0;
    return text.split(RegExp(r'\s+')).length;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: widget.controller,
          maxLines: 4,
          decoration: InputDecoration(
            hintText: Language.of(context).walletEnterTheRecoveryPhrase,
            counterText: Language.of(context).ofWords(
              (_enteredWordCount).toString(),
              (widget.wordCount > 0 ? widget.wordCount : "12、18 或 24")
                  .toString(),
            ),
          ),
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
        ),
        if (_suggestions.isNotEmpty) ...[
          SizedBox(height: AppLayout.scaled(context, 8)),
          Wrap(
            spacing: AppLayout.scaled(context, 8),
            runSpacing: AppLayout.scaled(context, 4),
            children: _suggestions
                .map((word) {
                  return ActionChip(
                    label: Text(
                      word,
                      style: const TextStyle(color: AppTheme.primary),
                    ),
                    backgroundColor: AppTheme.primary.withAlpha(15),
                    side: BorderSide(color: AppTheme.primary.withAlpha(40)),
                    onPressed: () => _selectWord(word),
                  );
                })
                .toList(growable: false),
          ),
        ],
      ],
    );
  }
}

// 呈现可选钱包密码输入和风险确认，映射SDK校验结果。 / Present optional wallet password input and risk confirmation, and map the SDK verification results.

/// 这里只映射原提示文案；密码校验、字符集和规范化均由SDK完成。 / Only the original prompt copy is mapped here; password verification, character set and normalization are all completed by SDK.
Future<void> validateWalletPasswordInput(
  BuildContext context,
  String raw,
) async {
  final result = await context.read<CitizenSdk>().validatePassword(raw);
  if (result.isValid) return;
  final message = switch (result.reason) {
    CitizenWalletInputReason.passwordLength ||
    CitizenWalletInputReason.inputTooLong => '密码长度必须为 6–30 位',
    CitizenWalletInputReason.passwordNormalization => '密码包含规范化后无法安全恢复的字符',
    _ => '密码只能使用大写字母、小写字母、数字、指定符号或汉字',
  };
  throw WalletPasswordException(message);
}

final class WalletPasswordException implements Exception {
  const WalletPasswordException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 四端共用的单次可选 password 输入框。 / The single optional password input box shared by the four ends.
class WalletPasswordField extends StatefulWidget {
  const WalletPasswordField({super.key, required this.controller});
  final TextEditingController controller;

  @override
  State<WalletPasswordField> createState() => _WalletPasswordFieldState();
}

class _WalletPasswordFieldState extends State<WalletPasswordField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: _obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: Language.of(context).walletWalletPasswordOptional,
        helperText: Language.of(context).uiCharactersUppercaseAndLowercase,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: _obscure ? '显示密码' : '隐藏密码',
          onPressed: () => setState(() => _obscure = !_obscure),
          icon: Icon(
            _obscure
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }
}

/// 非空 password 才提示风险；只确认一次，不要求用户再次输入。 / Non-empty password prompts risk; it is only confirmed once, and users are not required to enter it again.
Future<bool> confirmWalletPasswordUse(
  BuildContext context,
  String password,
) async {
  if (password.isEmpty) return true;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            Language.of(context).walletConfirmWalletPassword,
            textAlign: TextAlign.center,
          ),
          content: Text(Language.of(context).walletThisPasswordIsUsed),
          actions: [
            // 两个决定具有同等布局权重，固定等宽并左右对齐，避免文字宽度影响按钮位置。 / The two decisions have the same layout weight, fixed equal width and left and right alignment to avoid the text width affecting the button position.
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(
                      MaterialLocalizations.of(context).cancelButtonLabel,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(Language.of(context).confirmTransfer),
                  ),
                ),
              ],
            ),
          ],
        ),
      ) ??
      false;
}

/// 冷钱包导入表单。手填或扫码填表后，由用户确认并交给 SDK 导入。 / Cold wallet import form. After filling in the form by hand or scanning the code, it will be confirmed by the user and handed over to the SDK for import.
class ImportColdWalletPage extends StatefulWidget {
  const ImportColdWalletPage({super.key});

  @override
  State<ImportColdWalletPage> createState() => _ImportColdWalletPageState();
}

class _ImportColdWalletPageState extends State<ImportColdWalletPage> {
  final TextEditingController _accountController = TextEditingController();
  bool _isImporting = false;
  String? _error;

  Future<void> _scanAccount() async {
    final result = await Navigator.of(context).push<CitizenQrScanResult>(
      MaterialPageRoute(
        builder: (_) => const QrScanPage(
          mode: QrScanMode.coldAccountImport,
          customTitle: '扫描钱包二维码',
        ),
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    final accountId = result.accountId;
    if (accountId == null) {
      setState(() {
        _error = '未识别到可导入的账户';
      });
      return;
    }

    setState(() {
      _accountController.value = TextEditingValue(
        text: accountId,
        selection: TextSelection.collapsed(offset: accountId.length),
      );
      _error = null;
    });
  }

  Future<void> _import() async {
    if (_isImporting) {
      return;
    }
    setState(() {
      _error = null;
      _isImporting = true;
    });
    try {
      final sdk = context.read<CitizenSdk>();
      final refresh = walletRefreshRequester(context);
      final input = _accountController.text;
      final state = await sdk.importColdAccount(input).result;
      final address = input.trim();
      refresh(
        state.accounts
            .where(
              (a) =>
                  a.accountId == address.toLowerCase() ||
                  a.cc58Address == address,
            )
            .map((a) => a.accountId),
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error =
            e is CitizenSdkException &&
                (e.code == CitizenSdkErrorCode.invalidArgument ||
                    e.code == CitizenSdkErrorCode.decode)
            ? '钱包地址无效，请检查后重试'
            : walletOperationErrorMessage(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _accountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const prompt = '请输入 AccountId 或公民链 CC58 地址';
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiImportColdWallet),
        actions: [
          IconButton(
            tooltip: Language.of(context).uiScanTheCodeTo,
            onPressed: _isImporting ? null : _scanAccount,
            icon: SvgPicture.asset(
              'packages/citizen_assets/icons/scan-line.svg',
              width: AppLayout.scaled(context, 22),
              height: AppLayout.scaled(context, 22),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(prompt),
            SizedBox(height: AppLayout.scaled(context, 8)),
            Text(
              Language.of(context).walletThePrivateKeyIs,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: AppLayout.scaled(context, 13),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            TextField(
              controller: _accountController,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: prompt,
                border: OutlineInputBorder(),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 12)),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: AppTheme.danger)),
            FilledButton(
              onPressed: _isImporting ? null : _import,
              child: Text(
                _isImporting
                    ? Language.of(context).importing
                    : Language.of(context).confirmImport,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
