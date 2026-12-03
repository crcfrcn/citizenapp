// 展示他人主页的创作者订阅交互。 / Creators who show other people's homepages subscribe to interaction.

import 'package:citizen_chain/service.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/creator/subscription.dart'
    show CreatorSubscribeException, CreatorSubscribeService;
import 'package:citizen_user/creator/service.dart'
    show
        BillingPeriod,
        BillingPeriodKey,
        CreatorPlan,
        CreatorSubscriptionState,
        CreatorTier,
        creatorPlanFromChain;
import 'package:citizen_user/identity/registration.dart'
    show ensureCidRegisteredOrPrompt;
import 'package:citizen_user/identity/state.dart'
    show FinalizedIdentityResolver;
import 'package:citizen_system/theme.dart';
import 'package:language/language.dart';

// 在他人主页展示创作者订阅、取消和换档交互。 / Show the creator's subscription, cancellation and file change interaction on other people's homepages.

/// 广场他人主页的创作者订阅入口（订阅者侧）。 / The creator's subscription entrance (subscriber side) of the homepage of others in the square.
///
/// 有档才显示；订阅、取消、更换分别只提交一笔账户签名交易。档位、价格和当前订阅展示 / It is only displayed if there is a file; subscription, cancellation and replacement only submit one account signature transaction respectively. Gear, price and current subscription display
/// 统一由 citizen_chain 的最终块读模型提供。 / Unifiedly provided by the final block reading model of citizen_chain.
class CreatorSubscribeButton extends StatefulWidget {
  const CreatorSubscribeButton({
    super.key,
    required this.creatorCid,
    this.enabled = true,
    CreatorSubscribeService? service,
    SquareSessionProvider? sessionProvider,
  }) : _service = service,
       _sessionProvider = sessionProvider;

  final String creatorCid;

  /// false=置灰不可点（以他人视角看自己时，订阅自己无意义）。 / False = put the gray without pointing (when looking at yourself from the perspective of others, it is meaningless to subscribe to yourself).
  final bool enabled;
  final CreatorSubscribeService? _service;
  final SquareSessionProvider? _sessionProvider;

  @override
  State<CreatorSubscribeButton> createState() => _CreatorSubscribeButtonState();
}

class _CreatorSubscribeButtonState extends State<CreatorSubscribeButton> {
  ChainDataService? _chainData;
  VoidCallback? _unwatch;
  CreatorSubscribeService? _service;
  SquareSessionProvider? _session;
  bool _dependenciesReady = false;

  bool _loading = true;
  bool _busy = false;
  CreatorPlan? _plan;
  CreatorSubscriptionState? _subscription;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) {
      return;
    }
    _chainData = context.read<ChainDataService?>();
    _unwatch = _chainData?.watchCreator(widget.creatorCid);
    _chainData?.addListener(_onChainData);
    final injectedService = widget._service;
    final injectedSession = widget._sessionProvider;
    if (injectedService != null && injectedSession != null) {
      _service = injectedService;
      _session = injectedSession;
      _dependenciesReady = true;
      _load();
      return;
    }
    final session =
        widget._sessionProvider ?? context.read<SquareSessionProvider?>();
    final sdk = context.read<CitizenSdk?>();
    final identityResolver = context.read<FinalizedIdentityResolver?>();
    _session = session;
    if (session == null ||
        (injectedService == null &&
            (sdk == null || identityResolver == null))) {
      // 独立 Widget/预览没有完整产品依赖时只隐藏远端订阅入口；正式 App 根始终 / Independent Widget/Preview only hides the remote subscription entrance when there is no complete product dependency; the official App root is always
      // 提供三项依赖，钱包、链和交易仍只来自同一个 CitizenSDK 实例。 / Three dependencies are provided. Wallet, chain and transaction still only come from the same CitizenSDK instance.
      _loading = false;
      _dependenciesReady = true;
      return;
    }
    final resolvedSdk = sdk!;
    final resolvedIdentity = identityResolver!;
    _service =
        injectedService ??
        CreatorSubscribeService(
          wallet: resolvedSdk,
          chain: resolvedSdk,
          transactions: resolvedSdk,
          identityResolver: resolvedIdentity,
          sessionProvider: session,
        );
    _dependenciesReady = true;
    _load();
  }

  void _onChainData() {
    final data = _chainData?.snapshot;
    if (!mounted ||
        data == null ||
        !data.citizens.containsKey(widget.creatorCid)) {
      return;
    }
    final target = data.citizens[widget.creatorCid]!,
        sub = data.subscriptions[widget.creatorCid];
    setState(() {
      _plan = data.memberActive(widget.creatorCid)
          ? creatorPlanFromChain(target.creatorTiers)
          : null;
      _subscription = sub == null
          ? null
          : CreatorSubscriptionState(
              tierId: sub.plan.tierId!,
              billingPeriod: sub.plan.billingPeriod!,
              subState: sub.subState,
              paidUntil: sub.paidUntil,
            );
      _loading = false;
    });
  }

  @override
  void dispose() {
    _unwatch?.call();
    _chainData?.removeListener(_onChainData);
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final sessionProvider = _session;
    final service = _service;
    if (sessionProvider == null || service == null) {
      if (mounted) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final session = await sessionProvider.ensureSession();
      if (session == null) {
        if (mounted) {
          setState(() => _loading = false);
        }
        return;
      }
      final view = await service.fetchView(session, widget.creatorCid);
      if (!mounted) {
        return;
      }
      setState(() {
        _plan = view.plan;
        _subscription = view.subscription;
        _loading = false;
      });
    } on Exception {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 服务端只有在创作者平台会员有效时才返回档位；无档或读取失败一律隐藏。 / The server will only return to the gear when the member of the creator platform is valid; if there is no file or reading failure, it will be hidden.
    if (_loading || _plan == null || _plan!.tiers.isEmpty) {
      return const SizedBox.shrink();
    }
    final actionable =
        widget.enabled &&
        !_busy &&
        (_chainData == null || !_chainData!.isStale);
    final subscribed = _subscription?.subState == 'active';
    // 顶部操作栏只保留一个紧凑入口，并固定在通知图标左侧。是否已订阅只决定 / The top operation bar retains only one compact entrance and is fixed on the left side of the notification icon. Whether you have subscribed or not depends on
    // 点击后的操作面板，不能在主页头部展开成两个按钮或增加纵向高度。 / The operation panel after clicking cannot be expanded into two buttons or increase the vertical height at the head of the home page.
    return SizedBox(
      height: AppLayout.scaled(context, 34),
      child: OutlinedButton(
        onPressed: actionable
            ? (subscribed ? _openSubscribedActions : _openPicker)
            : null,
        style: OutlinedButton.styleFrom(
          minimumSize: Size(0, AppLayout.scaled(context, 34)),
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 12),
          ),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(Language.of(context).uiSubscribe, maxLines: 1),
      ),
    );
  }

  /// 已订阅时把“更换会员档 / 取消订阅”收进二级操作面板，主页只显示单一订阅入口。 / When subscribed, "Change membership file / unsubscribe" is entered into the secondary operation panel, and only a single subscription entrance is displayed on the homepage.
  Future<void> _openSubscribedActions() async {
    final action = await showModalBottomSheet<_SubscribedAction>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: Text(Language.of(sheetContext).uiChangeMembershipTier),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_SubscribedAction.changePlan),
            ),
            ListTile(
              leading: const Icon(
                Icons.cancel_outlined,
                color: AppTheme.danger,
              ),
              title: Text(
                Language.of(sheetContext).uiUnsubscribe,
                style: TextStyle(color: AppTheme.danger),
              ),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_SubscribedAction.cancel),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case _SubscribedAction.changePlan:
        await _openPicker();
      case _SubscribedAction.cancel:
        await _cancel();
    }
  }

  Future<void> _openPicker() async {
    // 未注册 CID:先于选档返回所属页的统一注册引导，不由动作直接弹面板； / Unregistered CID: Return to the unified registration guidance of the page to which the file is selected before selecting the file, and directly pop the panel without action;
    // 占号成功后订阅由用户重新发起。取消订阅无需此门(未注册者不可能有订阅)。 / After the account is successfully occupied, the subscription will be re-initiated by the user. This door is not required to unsubscribe (unregistered people can't have a subscription).
    if (!await ensureCidRegisteredOrPrompt(context)) {
      return;
    }
    if (!mounted) {
      return;
    }
    final selection = await showModalBottomSheet<_TierPeriodSelection>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TierPeriodPicker(plan: _plan!),
    );
    if (selection == null || !mounted) {
      return;
    }
    final current = _subscription;
    final samePlan =
        current?.tierId == selection.tierId &&
        current?.billingPeriod == selection.period.key;
    final shouldChange =
        (current?.subState == 'active' || current?.subState == 'cancelled') &&
        !samePlan;
    final service = _service;
    if (service == null) {
      return;
    }
    await _run(
      () => shouldChange
          ? service.changePlan(
              context: context,
              creatorCid: widget.creatorCid,
              tierId: selection.tierId,
              period: selection.period.key,
              priceFen: selection.priceFen,
            )
          : service.subscribe(
              context: context,
              creatorCid: widget.creatorCid,
              tierId: selection.tierId,
              period: selection.period.key,
              priceFen: selection.priceFen,
            ),
    );
  }

  Future<void> _cancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiUnsubscribe),
        content: Text(Language.of(dialogContext).cancelThisSubscriptionThe),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(Language.of(dialogContext).uiThinkAgain),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(Language.of(dialogContext).uiUnsubscribe),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final service = _service;
    if (service == null) {
      return;
    }
    await _run(
      () => service.cancel(context: context, creatorCid: widget.creatorCid),
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) {
        return;
      }
      await _load();
    } on CreatorSubscribeException catch (e) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }
}

class _TierPeriodSelection {
  const _TierPeriodSelection(this.tierId, this.period, this.priceFen);
  final String tierId;
  final BillingPeriod period;
  final int priceFen;
}

enum _SubscribedAction { changePlan, cancel }

/// 选档 + 周期底部弹窗：列出每档可用的月/季/年选项，点选即返回。 / File selection + cycle bottom pop-up window: list the monthly/season/year options available for each file, and click to return.
class _TierPeriodPicker extends StatelessWidget {
  const _TierPeriodPicker({required this.plan});

  final CreatorPlan plan;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: AppLayout.scaled(context, 38),
                height: AppLayout.scaled(context, 4),
                decoration: BoxDecoration(
                  color: AppTheme.border,
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(4)),
                ),
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 14)),
            Text(
              Language.of(context).uiSelectMembershipProfileAnd,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 16),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 4)),
            Text(
              Language.of(context).uiAfterSubscribingTheBlockchain,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 14)),
            for (final tier in plan.tiers) _tierBlock(context, tier),
          ],
        ),
      ),
    );
  }

  Widget _tierBlock(BuildContext context, CreatorTier tier) {
    final periods = BillingPeriod.values
        .where((period) => tier.hasPeriod(period))
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tier.tierName.isEmpty
                ? Language.of(context).unnamedTier
                : tier.tierName,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 15),
              fontWeight: FontWeight.w600,
              color: AppTheme.textPrimary,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          Wrap(
            spacing: AppLayout.scaled(context, 8),
            runSpacing: AppLayout.scaled(context, 8),
            children: periods.map((period) {
              final fen = tier.priceFenOf(period)!;
              return OutlinedButton(
                onPressed: () => Navigator.of(
                  context,
                ).pop(_TierPeriodSelection(tier.tierId, period, fen)),
                style: OutlinedButton.styleFrom(
                  minimumSize: Size(0, AppLayout.scaled(context, 40)),
                  padding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaled(context, 14),
                  ),
                ),
                child: Text(
                  Language.of(context).uiYuan958(
                    (period.label).toString(),
                    (formatFen(
                      BigInt.from(fen),
                      group: false,
                      trimZeros: true,
                    )).toString(),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
