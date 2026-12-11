// 根据 SDK 钱包状态决定进入钱包页或初始化页，处理读取失败和重试。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_system/sdk.dart';
import 'package:provider/provider.dart';
import 'package:citizen_wallet/account.dart' show WalletTab;
import 'package:citizen_wallet/onboarding.dart'
    show CreateWalletOnboardingPage, walletLocalStoreErrorMessage;
import 'package:citizen_wallet/view.dart' show WalletNavigation;
import 'package:language/language.dart';

// 根据SDK真实目录决定初始化、就绪或恢复界面，等待原备份流程结束。 / Decide to initialize, prepare or restore the interface according to the real directory of the SDK, and wait for the end of the original backup process.

/// 原门禁UI由App承载；SDK的真实目录决定empty/ready/recovering，冷热同权。 / The original access control UI is carried by the App; the real directory of SDK determines empty/ready/recovering, and cold and hot have the same power.
/// 初始化页面仍等待原备份/导入交互结束，再切换页面；不弹SDK窗口。 / The initialization page still waits for the end of the original backup/import interaction, and then switches the page; the SDK window does not pop up.
class WalletGate extends StatefulWidget {
  const WalletGate({
    super.key,
    required this.child,
    this.walletStateLoader,
    this.walletOperation,
    this.diagnosticsLoader,
    this.onWalletReady,
    this.onInitialized,
    this.loadTimeout = const Duration(seconds: 5),
  });

  final Widget child;

  /// SDK状态加载测试接线，不复制钱包状态或判定规则。 / SDK status loading test wiring, do not copy the wallet status or judgment rules.
  final Future<CitizenWalletState> Function()? walletStateLoader;

  /// 可取消的本地读取边界；缺省仍使用同一SDK真实操作。 / Cancelable local read boundary; by default, the same SDK is still used for real operation.
  final CitizenSdkOperation<CitizenWalletState> Function()? walletOperation;

  /// 只读诊断边界，与钱包读取、初始化及修复分离。 / Read-only diagnostic boundaries are separated from wallet reading, initialization and repair.
  final Future<List<CitizenSdkDiagnostic>> Function()? diagnosticsLoader;

  /// 只在用户完成创建或导入后通知宿主，普通启动读取目录不会触发。
  final Future<void> Function(CitizenWalletState state)? onWalletReady;

  /// 测试可替换首次初始化后的一次性导航。热钱包打开「我的钱包」，冷钱包沿用身份引导。 / The test can replace the one-time navigation after the first initialization. The hot wallet opens "My Wallet", and the cold wallet follows the identity guidance.
  final void Function(BuildContext context)? onInitialized;

  /// 只限制一次本地钱包事实读取的等待时间；超时继续 fail-closed 并显示重试， / Limit the waiting time for the fact reading of the local wallet only once; the timeout continues to fail-closed and displays a retry,
  /// 绝不能把未知状态当作“没有钱包”或直接放行。 / Never treat the unknown state as "no wallet" or let it go directly.
  @visibleForTesting
  final Duration loadTimeout;

  @override
  State<WalletGate> createState() => _WalletGateState();
}

enum _GateStatus { checking, needsWallet, ready }

class _WalletGateState extends State<WalletGate> {
  _GateStatus _status = _GateStatus.checking;
  String? _error;
  String? _failure;
  bool _diagnosticsLoading = false;
  StreamSubscription<CitizenSdkEvent>? _walletEvents;
  Future<CitizenWalletState>? _stateRead;
  CitizenSdkOperation<CitizenWalletState>? _stateOperation;

  @override
  void initState() {
    super.initState();
    _walletEvents = context.read<CitizenSdk>().events.listen((event) {
      if (event is CitizenSdkWalletChanged) _onWalletsChanged();
    });
    unawaited(_check());
  }

  @override
  void dispose() {
    unawaited(_walletEvents?.cancel());
    final operation = _stateOperation;
    if (operation != null) {
      unawaited(operation.cancel().catchError((Object _) => false));
    }
    super.dispose();
  }

  Future<CitizenWalletState> _loadState() {
    if (_stateRead != null) {
      return Future<CitizenWalletState>.error(
        const CitizenSdkException(
          code: CitizenSdkErrorCode.busy,
          message: 'wallet read is draining',
        ),
      );
    }
    final loader = widget.walletStateLoader;
    final operation = loader == null
        ? (widget.walletOperation ??
              context.read<CitizenSdk>().getWalletState)()
        : null;
    final read = loader == null
        ? operation!.result
        : Future<CitizenWalletState>.sync(loader);
    _stateRead = read;
    _stateOperation = operation;
    // 真实请求退出前不叠加重试；迟到结果只排空，不能把未知状态当成空目录。 / Do not layer another retry over an actual request that has not exited; drain late results only, and never interpret an unknown state as an empty directory.
    unawaited(
      read.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(_stateRead, read)) {
          _stateRead = null;
          _stateOperation = null;
        }
      }),
    );
    return read.timeout(
      widget.loadTimeout,
      onTimeout: () {
        // 取消本身也可能等待原生；页面超时不能继续等待取消确认。 / The cancellation itself may also wait for the native; the page timeout cannot continue to wait for the cancellation confirmation.
        if (operation != null) {
          unawaited(operation.cancel().catchError((Object _) => false));
        }
        throw TimeoutException('本地钱包读取超时', widget.loadTimeout);
      },
    );
  }

  _GateStatus _statusFor(CitizenWalletState state) {
    return switch (state.initializationState) {
      CitizenWalletInitializationState.empty => _GateStatus.needsWallet,
      CitizenWalletInitializationState.ready => _GateStatus.ready,
      CitizenWalletInitializationState.recovering =>
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.notReady,
          message: '钱包仍有未完成的本机操作计划',
        ),
    };
  }

  Future<void> _check() async {
    try {
      final wallet = await _loadState();
      if (!mounted) return;
      setState(() {
        _error = null;
        _failure = null;
        _status = _statusFor(wallet);
      });
    } catch (e) {
      // 本地库读取失败既不能误判成「无钱包」（会把老用户锁进创建页）， / The local library reading failure can not be misjudged as "no wallet" (it will lock the old user into the creation page),
      // 也不能直接放行（无身份进广场），停在错误态由用户重试。 / It can't be released directly (entering the square without identity), stopping in the wrong state and retrying by the user.
      if (!mounted) return;
      _showFailure(e);
    }
  }

  /// 运行期钱包增删（我的 → 钱包列表）后重判。 / During the running period, the wallet is added or deleted (My → Wallet List) and then re-judged.
  /// 只在已放行状态下才需要重判——其余状态本就没进 App。 / Only in the released state needs to be re-judged - the rest of the state has not been entered into the App.
  void _onWalletsChanged() {
    if (!mounted || _status != _GateStatus.ready) return;
    unawaited(_kickOutIfNoWallet());
  }

  Future<void> _kickOutIfNoWallet() async {
    CitizenWalletState wallet;
    try {
      wallet = await _loadState();
    } catch (e) {
      if (!mounted) return;
      _showFailure(e);
      return;
    }
    if (!mounted) return;
    if (wallet.initializationState == CitizenWalletInitializationState.ready) {
      return;
    }
    if (wallet.initializationState ==
        CitizenWalletInitializationState.recovering) {
      _showFailure(
        const CitizenSdkException(
          code: CitizenSdkErrorCode.notReady,
          message: '钱包仍有未完成的本机操作计划',
        ),
        message: '本地钱包读取失败：钱包仍有未完成的本机操作计划',
      );
      return;
    }
    // 踢回前必须清空 AppShell 内已 push 的页面栈：删钱包这个动作本身就发生在 / Before kicking back, you must empty the pushed page stack in AppShell: the action of deleting the wallet itself occurs in
    // 深层页面（我的 → 钱包列表），不清栈的话初始化页会被旧页面盖住， / Deep page (My → Wallet List), if the stack is not clear, the initialization page will be covered by the old page.
    // 用户看上去仍留在 App 里。 / It seems that the user is still in the App.
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (!mounted) return;
    setState(() => _status = _GateStatus.needsWallet);
  }

  void _retry() {
    setState(() {
      _error = null;
      _failure = null;
      _status = _GateStatus.checking;
    });
    _check();
  }

  Future<void> _afterCreated() async {
    if (_status != _GateStatus.needsWallet || _stateRead != null) return;
    try {
      final state = await _loadState();
      if (!mounted) return;
      if (state.initializationState != CitizenWalletInitializationState.ready) {
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.notReady,
          message: '钱包初始化尚未完成',
        );
      }
      setState(() => _status = _GateStatus.ready);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final onWalletReady = widget.onWalletReady;
        if (onWalletReady != null) await onWalletReady(state);
        if (!mounted) return;
        final onInitialized = widget.onInitialized;
        if (onInitialized != null) {
          onInitialized(context);
          return;
        }
        final hasHotWallet = state.hotProfile != null;
        Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => hasHotWallet
                ? const WalletTab()
                : context.read<WalletNavigation>().identity(),
          ),
        );
      });
    } catch (error) {
      if (mounted) _showFailure(error);
    }
  }

  void _showFailure(Object error, {String? message}) {
    final failure = AppLog.walletFailure(error);
    setState(() {
      _error = message ?? walletLocalStoreErrorMessage(error);
      _failure = failure;
    });
  }

  /// 直接使用SDK已有只读诊断接口；查看不重试钱包、不执行初始化或修复。 / Use the SDK's existing read-only diagnostics interface directly; viewing diagnostics must not retry the wallet, initialize it, or repair it.
  Future<void> _showDiagnostics() async {
    if (_diagnosticsLoading) return;
    final failure = _failure;
    setState(() => _diagnosticsLoading = true);
    String details;
    try {
      final rows =
          await (widget.diagnosticsLoader ??
              context.read<CitizenSdk>().readDiagnostics)();
      details = rows.isEmpty
          ? '暂无安全诊断记录'
          : rows.map((row) => row.toString()).join('\n');
    } on Object {
      details = '安全诊断暂不可读取';
    } finally {
      if (mounted) setState(() => _diagnosticsLoading = false);
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText([?failure, details].join('\n')),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        backgroundColor: AppTheme.scaffoldBg,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.error_outline,
                size: AppLayout.scaled(context, 40),
                color: AppTheme.textTertiary,
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 32),
                ),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 14),
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 24)),
              FilledButton(
                onPressed: _retry,
                child: Text(Language.of(context).retry),
              ),
              TextButton(
                key: const ValueKey('wallet-gate-diagnostics'),
                onPressed: _diagnosticsLoading ? null : _showDiagnostics,
                child: Text(Language.of(context).uiViewDiagnostics),
              ),
            ],
          ),
        ),
      );
    }

    switch (_status) {
      case _GateStatus.checking:
        return Scaffold(
          body: Center(
            child: SizedBox(
              width: AppLayout.scaled(context, 24),
              height: AppLayout.scaled(context, 24),
              child: const CircularProgressIndicator(
                strokeWidth: 2.5,
                color: AppTheme.primary,
              ),
            ),
          ),
        );
      case _GateStatus.needsWallet:
        return CreateWalletOnboardingPage(
          onCreated: () => unawaited(_afterCreated()),
        );
      case _GateStatus.ready:
        return widget.child;
    }
  }
}
