// 展示本人身份卡和钱包换绑交互。 / Show the interaction between your identity card and wallet.

import 'dart:typed_data';

import 'package:citizen_system/format.dart';
import 'package:citizen_system/security/access.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chat/chat.dart';
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_user/identity/state.dart'
    show
        FinalizedIdentityResolver,
        IdentityBadgeSnapshotStore,
        MyIdService,
        MyIdState,
        MyIdStatus,
        MyIdSync,
        MyIdTier;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/identity/registration.dart'
    show startCidRegistrationFlow;
import 'package:citizen_user/identity/transaction.dart'
    show SelfRebindAuthorizationContext;
import 'package:citizen_scanner/scan.dart' show AddressScanButton;
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/identity/badge.dart'
    show IdentityBadge, identityBadgeStyle;
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:language/language.dart';

// 展示访客、投票和竞选三档身份卡及当前身份操作。 / Display the three identity cards and current identity operations of visitors, voting and campaigning.

/// 身份页(原电子护照)。 / Identity page (original electronic passport).
///
/// 三张卡均显示主、副账户槽位，只有当前卡展示实际 CID、地址和账户操作。 / All three cards show the main and backup slots; the current card shows the CID, addresses and account actions.
/// 当前卡排在首位；链读取失败时保留核实失败状态。 / The current card appears first; failed chain reads retain the failure state.
///
/// 纯访客从右上角注册；已注册身份从绑定行绑定或更换账户。 / Visitors register from the top right; registered users bind or replace wallets from the account rows.
/// 顶部支持下拉刷新。 / The top supports drop-down refresh.
class MyIdPage extends StatefulWidget {
  const MyIdPage({super.key, this.myIdService, this.openRegistrationTopup});

  final MyIdService? myIdService;

  /// 仅测试注入；正式流程始终打开所选账户的充值弹窗。 / Only test injection; the formal process always opens the recharge pop-up window of the selected account.
  final Future<void> Function(BuildContext, String)? openRegistrationTopup;

  @override
  State<MyIdPage> createState() => _MyIdPageState();
}

class _MyIdPageState extends State<MyIdPage> {
  static const List<MyIdTier> _baseTierOrder = <MyIdTier>[
    MyIdTier.visitor,
    MyIdTier.voting,
    MyIdTier.candidate,
  ];

  MyIdService? _myIdService;
  AccountSecurityService? _accountSecurity;
  MyIdState _state = const MyIdState(tier: MyIdTier.visitor);
  bool _loading = true;
  bool _submitting = false;
  String? _bindingProgress;
  int _loadGeneration = 0;

  bool get _isQueryFailed => _state.status == MyIdStatus.queryFailed;
  bool get _hasCid => _state.cidNumber?.trim().isNotEmpty ?? false;

  /// 纯访客从右上角注册，已注册账户在绑定行旁操作。 / Visitors register at the top right; registered wallets have actions beside their rows.
  String? get _actionLabel {
    if (_isQueryFailed || _state.status == MyIdStatus.unknown) return null;
    if (_state.tier == MyIdTier.visitor && !_state.isAnonymousRegistered) {
      return '注册';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    IdentityBadgeSnapshotStore.revision.addListener(_onSnapshotChanged);
    if (widget.myIdService != null) {
      _myIdService = widget.myIdService;
      _myIdService!.sync.addListener(_onSyncChanged);
      _openIdentity();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_myIdService != null) return;
    final sdk = context.read<CitizenSdk>();
    final accountSecurity = context.read<AccountSecurityService>();
    _accountSecurity = accountSecurity;
    _myIdService =
        context.read<MyIdService?>() ??
        MyIdService(
          wallet: sdk,
          signing: sdk,
          chain: sdk,
          transactions: sdk,
          accountSecurity: accountSecurity,
          currentUserContext: context.read<CurrentUserContext>(),
          identityResolver: context.read<FinalizedIdentityResolver>(),
          sessionProvider: context.read<SquareSessionProvider>(),
          onChatBindingChanged: (binding, {required existingOnly}) async {
            final ChatRuntime? runtime = existingOnly
                ? null
                : (() => context.read<ChatRuntime>())();
            await runtime?.convergeFinalizedBinding(
              ChatBinding.fromIdentity(binding),
            );
          },
        );
    // 身份账户切换必须让身份页立即重排，和广场、聊天共用同一身份版本号。 / The identity account switch must be rearranted immediately on the identity page and share the same identity version number with the square and chat.
    accountSecurity.revision.addListener(_onIdentityChanged);
    _myIdService!.sync.addListener(_onSyncChanged);
    _openIdentity();
  }

  @override
  void dispose() {
    IdentityBadgeSnapshotStore.revision.removeListener(_onSnapshotChanged);
    _accountSecurity?.revision.removeListener(_onIdentityChanged);
    _myIdService?.sync.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSnapshotChanged() {
    if (_myIdService != null && !_refreshing && !_submitting) {
      _loadState();
    }
  }

  MyIdSync? _pendingSync;

  void _onSyncChanged() {
    if (_submitting) return;
    final result = _myIdService!.sync.value;
    if (result == null) return;
    if (_refreshing) {
      _pendingSync = result;
    } else {
      _applySync(result);
    }
  }

  Future<void> _applySync(MyIdSync result) async {
    final generation = _loadGeneration;
    try {
      if (!await _myIdService!.isCurrentSync(result) ||
          !mounted ||
          generation != _loadGeneration) {
        return;
      }
      setState(() {
        ++_loadGeneration;
        _state = result.state;
        _loading = false;
      });
    } on Object {
      // 本机上下文暂不可读不能把旧失败改为成功。 / The context of this machine is temporarily unreadable and cannot change the old failure to success.
    }
  }

  bool _refreshing = false;
  bool _identityChanged = false;

  Future<void> _openIdentity() async {
    await _loadState();
    if (mounted) await _refreshState();
  }

  void _onIdentityChanged() {
    if (_submitting) return;
    if (_refreshing) {
      _identityChanged = true;
    } else {
      _loadState();
    }
  }

  Future<void> _refreshState() async {
    if (_refreshing || _submitting) return;
    _refreshing = true;
    final generation = ++_loadGeneration;
    final currentUser = context.read<CurrentUserContext?>();
    String? account;
    setState(() {
      _loading = true;
    });
    try {
      account = (await currentUser?.resolve())?.accountId;
      if (!mounted || generation != _loadGeneration) return;
      final result = await _myIdService!.refreshState();
      if (!mounted || generation != _loadGeneration) return;
      if (currentUser != null &&
          (await currentUser.resolve())?.accountId != account) {
        await _loadState();
        return;
      }
      setState(() {
        if (result.status != MyIdStatus.queryFailed &&
            result.status != MyIdStatus.unknown) {
          _state = result;
        }
      });
    } catch (_) {
      // 核实失败保留当前身份展示，不新增提示。 / If the verification fails, the current identity will be displayed and no new prompts will be added.
    } finally {
      _refreshing = false;
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
      if (_identityChanged && mounted) {
        _identityChanged = false;
        await _loadState();
      }
      final pending = _pendingSync;
      _pendingSync = null;
      if (pending != null && mounted) await _applySync(pending);
    }
  }

  Future<void> _loadState() async {
    final generation = ++_loadGeneration;
    if (mounted) setState(() => _loading = true);
    MyIdState nextState;
    try {
      await context.read<CurrentUserContext?>()?.resolve();
      nextState = await _myIdService!.getState();
    } on Object {
      // 本地展示读取失败时保留错误状态，不能把未知误认成访客。 / The local display retains the error state when the reading fails, and the unknown cannot be mistaken for a visitor.
      nextState = const MyIdState(
        tier: MyIdTier.visitor,
        status: MyIdStatus.queryFailed,
        errorMessage: '本地身份读取失败',
      );
    }
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _state = nextState;
      _loading = false;
    });
  }

  /// 右上角注册入口。 / Registration from the top right of the page.
  Future<void> _onPrimaryAction() async {
    if (_submitting || _loading) return;
    await _onRegister();
  }

  /// 注册走全 App 唯一共享流程(弹窗、余额闸、占号提交、缓存失效、成败提示全在 / Register for the only sharing process of the whole App (pop-up window, balance gate, number submission, cache invalidation, success or failure prompts are all in
  /// [startCidRegistrationFlow] 单源);本页只驱动提交阶段转圈与成功后回刷。 / [startCidRegistrationFlow] Single source); This page only drives the rotation of the submission stage and the flashback after success.
  ///
  /// [_submitting] 只跟随提交阶段(onSubmitting 回调),与旧实现一致:面板打开 / [_Submitting] Only follow the submission stage (onSubmitting callback), consistent with the old implementation: open the panel
  /// 期间不转圈;选择阶段的重入由模态面板天然阻挡。 / Do not turn around during the period; the re-entry of the selection stage is naturally blocked by the modal panel.
  Future<void> _onRegister() async {
    final registered = await startCidRegistrationFlow(
      context,
      myIdService: _myIdService,
      openTopup: widget.openRegistrationTopup,
      onSubmitting: (submitting) {
        if (mounted) setState(() => _submitting = submitting);
      },
    );
    if (registered && mounted) await _loadState();
  }

  Future<void> _onRebind(int slot) async {
    final cid = _state.cidNumber;
    if (cid == null || cid.trim().isEmpty || _submitting || _loading) return;
    final method = await showDialog<bool>(
      context: context,
      builder: (context) {
        const buttonHeight = 32.0;
        final inset = AppLayout.scaled(context, 24);
        final methodButtonStyle = TextButton.styleFrom(
          minimumSize: const Size(AppLayout.minimumTapTarget, buttonHeight),
          fixedSize: const Size.fromHeight(buttonHeight),
          foregroundColor: AppTheme.textOnPrimary,
          backgroundColor: Color.lerp(
            AppTheme.primary,
            AppTheme.textPrimary,
            0.18,
          ),
          disabledForegroundColor: AppTheme.textOnPrimary,
          disabledBackgroundColor: AppTheme.textSecondary,
          side: const BorderSide(color: AppTheme.primary),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppLayout.scaled(context, 7)),
          ),
        );
        return AlertDialog(
          scrollable: true,
          titlePadding: EdgeInsets.symmetric(horizontal: inset),
          title: Padding(
            padding: EdgeInsets.symmetric(
              vertical: AppLayout.scaled(context, 12),
            ),
            child: const Text('选择更换方式', textAlign: TextAlign.center),
          ),
          contentPadding: EdgeInsets.zero,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Divider(height: 1, thickness: 1),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  AppLayout.scaled(context, 16),
                  inset,
                  AppLayout.scaled(context, 20),
                ),
                child: const Text(
                  '自签更换：旧钱包与新钱包签名。\n双签更换：另外两个绑定钱包共同签名。',
                ),
              ),
            ],
          ),
          actionsPadding: EdgeInsets.only(bottom: AppLayout.scaled(context, 6)),
          actions: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Flexible(
                  child: TextButton(
                    style: methodButtonStyle,
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('自签更换'),
                  ),
                ),
                Flexible(
                  child: TextButton(
                    style: methodButtonStyle,
                    onPressed: _state.accounts.length == 3
                        ? () => Navigator.pop(context, true)
                        : null,
                    child: const Text('双签更换'),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
    if (!mounted || method == null) return;
    if (method) {
      final message = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => _DualRebindPage(
          service: _myIdService!, cid: cid, slot: slot,
          accounts: _state.accounts, network: context.read<CitizenNetwork>(),
        ),
      ));
      if (!mounted || message == null) return;
      await _refreshState();
      if (mounted) _showSnack(message);
      return;
    }
    final targets = await _myIdService!.listRebindTargets();
    if (!mounted) return;
    final mode = slot == 0 ? CitizenWalletSignMode.hot : CitizenWalletSignMode.cold;
    final newAccountId = await showRebindAccountSheet(
      context,
      targets: targets
          .where(
            (account) => account.signMode == mode &&
                !_state.accounts.contains(account.accountId),
          )
          .toList(growable: false),
    );
    if (newAccountId == null || !mounted) return;
    await _runSubmit((onProgress) async {
      await _myIdService!.rebindCidTo(
        buildContext: context,
        cidNumber: cid,
        newAccountId: newAccountId,
        slot: slot,
        onProgress: onProgress,
      );
      return '换绑完成';
    });
  }

  Future<void> _onBindBackups() async {
    final cid = _state.cidNumber;
    if (cid == null || _state.accounts.length != 1 || _submitting || _loading) return;
    final main = _state.accounts.single;
    final targets = (await _myIdService!.listBindableAccounts())
        .where(
          (account) => account.signMode == CitizenWalletSignMode.cold &&
              account.accountId != main,
        )
        .toList(growable: false);
    if (!mounted) return;
    if (targets.length < 2) {
      _showSnack('请先导入两个不同的冷钱包账户', isError: true);
      return;
    }
    final first = await showRebindAccountSheet(context, targets: targets, title: '选择副账户 2');
    if (!mounted || first == null) return;
    final second = await showRebindAccountSheet(
      context, targets: targets.where((account) => account.accountId != first).toList(),
      title: '选择副账户 3',
    );
    if (!mounted || second == null) return;
    await _runSubmit((onProgress) async {
      await _myIdService!.bindBackupsTo(
        context, cid, [first, second], onProgress: onProgress,
      );
      return '绑定完成';
    });
  }

  Widget _bindingRows({required bool current}) {
    const slotLabels = ['1.主', '2.副', '3.副'];
    const addressHeadLength = 10;
    const addressTailLength = 15;
    const addressEllipsis = '.....';
    final shortenedLength =
        addressHeadLength + addressEllipsis.length + addressTailLength;
    final accounts = current && _hasCid ? _state.accounts : const <String>[];
    final canAct = !_submitting && !_loading;
    final network = context.read<CitizenNetwork?>();
    final rowHeight = AppLayout.scaled(context, 28);
    final rowIndent = AppLayout.scaled(context, 6);
    final rowGap = AppLayout.scaled(context, AppLayout.spaceXs);
    final buttonStyle = TextButton.styleFrom(
      minimumSize: Size(0, rowHeight),
      padding: EdgeInsets.only(
        left: AppLayout.scaled(context, 8),
        right: AppLayout.scaled(context, 4),
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...List.generate(slotLabels.length, (slot) {
          final label = slotLabels[slot];
          final accountId = slot < accounts.length ? accounts[slot] : null;
          final address = accountId == null || network == null
              ? accountId
              : citizenCc58FromAccountId(network, accountId);
          final displayAddress = address != null && address.length > shortenedLength
              ? '${address.substring(0, addressHeadLength)}$addressEllipsis'
                  '${address.substring(address.length - addressTailLength)}'
              : address;
          final action = accountId == null
              ? _onBindBackups
              : () => _onRebind(slot);
          return Container(
            margin: EdgeInsets.only(
              left: rowIndent,
              bottom: slot < slotLabels.length - 1 ? rowGap : 0,
            ),
            constraints: BoxConstraints(minHeight: rowHeight),
            child: Row(
              children: [
                Expanded(
                  child: _PassportFieldValue(
                    semanticsLabel: address == null ? null : '$label $address',
                    field: _PassportField(
                      label: '绑定账户',
                      value: displayAddress == null
                          ? label
                          : '$label $displayAddress',
                      mono: true,
                      singleLine: true,
                    ),
                  ),
                ),
                if (accountId != null || (slot > 0 && accounts.length == 1))
                  TextButton(
                    style: buttonStyle,
                    onPressed: canAct ? action : null,
                    child: Text(accountId == null ? '绑定' : '更换'),
                  ),
              ],
            ),
          );
        }),
        if (current && _bindingProgress != null)
          _BindingProgress(_bindingProgress!),
      ],
    );
  }

  /// 统一提交外壳：动作与本地身份回刷均完成后才报告成功;不吞异常。 / Unified submission of the shell: the action and the local identity flashback are completed before the success is reported; do not swallow the abnormality.
  Future<void> _runSubmit(
    Future<String> Function(ValueChanged<String> onProgress) action,
  ) async {
    setState(() {
      _submitting = true;
      _bindingProgress = '正在核对链上绑定';
    });
    try {
      final message = await action((progress) {
        if (mounted) setState(() => _bindingProgress = progress);
      });
      if (!mounted) return;
      final cid = _state.cidNumber;
      final updated = await _myIdService!.refreshState();
      if (!mounted) return;
      setState(() => _state = updated);
      if (_state.status == MyIdStatus.queryFailed ||
          _state.cidNumber != cid) {
        throw const AccountSecurityException('链上已换绑，身份显示尚未同步，请勿重复换绑');
      }
      _showSnack(message);
    } on Object catch (error) {
      if (!mounted) return;
      _showSnack(_describeError(error), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _bindingProgress = null;
        });
      }
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(identityCidUiText(message)),
        backgroundColor: isError ? AppTheme.danger : null,
      ),
    );
  }

  String _describeError(Object error) {
    if (error is AccountSecurityException) return error.message;
    final text = error.toString();
    const prefix = 'Exception: ';
    return text.startsWith(prefix) ? text.substring(prefix.length) : text;
  }

  List<MyIdTier> _orderedTiers() {
    if (_isQueryFailed) return _baseTierOrder;
    return <MyIdTier>[
      _state.tier,
      ..._baseTierOrder.where((tier) => tier != _state.tier),
    ];
  }

  bool _isCurrent(MyIdTier tier) =>
      !_isQueryFailed &&
      _state.status != MyIdStatus.unknown &&
      tier == _state.tier;

  String get _visitorTitle {
    final cid = _state.cidNumber?.trim() ?? '';
    final parts = cid.split('-');
    if (parts.length == 4 && parts[1].length == 5) {
      switch (parts[1].substring(0, 4)) {
        case 'CTZN':
          return '身份 · 公民';
        case 'NATP':
          return '身份 · 居民';
      }
    }
    if (cid.isNotEmpty ||
        _state.status == MyIdStatus.unknown ||
        _isQueryFailed) {
      return '身份';
    }
    return '身份 · 访客';
  }

  @override
  Widget build(BuildContext context) {
    final tiers = _orderedTiers();
    final fieldLabelColor = _isCurrent(MyIdTier.visitor)
        ? AppTheme.textSecondary
        : AppTheme.textPrimary;
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiIdentity),
        centerTitle: true,
        actions: [
          if (_actionLabel != null)
            _submitting
                ? Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 18),
                    ),
                    child: Center(
                      child: SizedBox(
                        width: AppLayout.scaled(context, 18),
                        height: AppLayout.scaled(context, 18),
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : Padding(
                    padding: EdgeInsets.only(
                      right: AppLayout.scaled(context, 4),
                    ),
                    child: TextButton(
                      onPressed: _loading ? null : _onPrimaryAction,
                      child: Text(_actionLabel!),
                    ),
                  ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshState,
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 12),
            vertical: AppLayout.scaled(context, 14),
          ),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_loading)
              LinearProgressIndicator(minHeight: AppLayout.scaled(context, 2))
            else
              SizedBox(height: AppLayout.scaled(context, 2)),
            SizedBox(height: AppLayout.scaled(context, 14)),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: AppLayout.scaled(context, 560),
                ),
                child: Column(
                  children: [
                    for (var index = 0; index < tiers.length; index++) ...[
                      _PassportIdentityCard(
                        key: ValueKey<String>(
                          'passport-card-${tiers[index].name}',
                        ),
                        tier: tiers[index],
                        current: _isCurrent(tiers[index]),
                        showActualValues: _isCurrent(tiers[index]),
                        fields: _fieldsFor(tiers[index]),
                        visitorTitle: _visitorTitle,
                        fieldLabelColor: fieldLabelColor,
                        bindingRows: _bindingRows(
                          current: _isCurrent(tiers[index]),
                        ),
                      ),
                      if (index != tiers.length - 1)
                        SizedBox(height: AppLayout.scaled(context, 14)),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_PassportField> _fieldsFor(MyIdTier tier) {
    if (tier == MyIdTier.visitor && !_state.isAnonymousRegistered) {
      return const <_PassportField>[];
    }
    final showValues = _isCurrent(tier);
    final fields = <_PassportField>[
      _PassportField(
        label: '身份CID号',
        value: showValues
            ? formatIdentityCidText(_displayValue(_state.cidNumber))
            : null,
        mono: true,
        singleLine: true,
      ),
    ];
    if (tier == MyIdTier.visitor) return fields;
    fields.addAll([
      _PassportField(
        label: '居住选区',
        value: showValues ? _displayValue(_state.residenceDistrict) : null,
      ),
      _PassportField(
        label: '身份状态',
        value: showValues ? _statusText(_state.status) : null,
      ),
      _PassportField(
        label: '身份有效期',
        value: showValues ? _validityText() : null,
      ),
    ]);
    if (tier == MyIdTier.candidate) {
      fields.addAll(<_PassportField>[
        _PassportField(
          label: '公民姓名',
          value: showValues
              ? _displayValue(
                  '${_state.familyName ?? ''}${_state.givenName ?? ''}',
                )
              : null,
        ),
        _PassportField(
          label: '性别',
          value: showValues ? _displayValue(_state.citizenSexLabel) : null,
        ),
        _PassportField(
          label: '出生日期',
          value: showValues
              ? (_formatDate(_state.citizenBirthDate) ?? '—')
              : null,
        ),
        _PassportField(
          label: '出生地',
          value: showValues ? _displayValue(_state.birthDistrict) : null,
        ),
      ]);
    }
    return fields;
  }

  String _validityText() {
    final from = _formatDate(_state.passportValidFrom);
    final until = _formatDate(_state.passportValidUntil);
    if (from == null || until == null) return '—';
    return '$from 至 $until';
  }

  static String _displayValue(String? input) {
    final value = input?.trim() ?? '';
    return value.isEmpty ? '—' : value;
  }

  static String _statusText(MyIdStatus? status) => switch (status) {
    MyIdStatus.normal => '正常',
    MyIdStatus.notYetValid => '未生效',
    MyIdStatus.expired => '已过期',
    MyIdStatus.revoked => '已吊销',
    _ => '—',
  };

  static String? _formatDate(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    final parts = value.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return '${year.toString().padLeft(4, '0')}年'
        '${month.toString().padLeft(2, '0')}月'
        '${day.toString().padLeft(2, '0')}日';
  }
}

class _PassportIdentityCard extends StatelessWidget {
  const _PassportIdentityCard({
    super.key,
    required this.tier,
    required this.current,
    required this.showActualValues,
    required this.fields,
    required this.visitorTitle,
    required this.fieldLabelColor,
    required this.bindingRows,
  });

  final MyIdTier tier;
  final bool current;
  final bool showActualValues;
  final List<_PassportField> fields;
  final String visitorTitle;
  final Color fieldLabelColor;
  final Widget bindingRows;

  String get _title => switch (tier) {
    MyIdTier.visitor => visitorTitle,
    MyIdTier.voting || MyIdTier.candidate => '身份 · 公民',
  };

  Color get _color => switch (tier) {
    MyIdTier.visitor => AppTheme.identityVisitor,
    MyIdTier.voting => AppTheme.identityVoting,
    MyIdTier.candidate => AppTheme.identityCandidate,
  };

  String get _identityLevel => switch (tier) {
    MyIdTier.visitor => 'visitor',
    MyIdTier.voting => 'voting',
    MyIdTier.candidate => 'candidate',
  };

  /// 已注册的当前身份卡显示徽章。 / Show the badge on the current registered identity card.
  bool get _showsCurrentBadge => current && fields.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final badgeStyle = identityBadgeStyle(
      cidLevel: _identityLevel,
      memberLevel: null,
      membergateActive: false,
    )!;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      width: double.infinity,
      padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
      decoration: BoxDecoration(
        color: Color.alphaBlend(_color.withAlpha(8), AppTheme.surfaceCard),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: _color, width: current ? 2 : 1),
        boxShadow: [
          BoxShadow(
            color: _color.withAlpha(current ? 38 : 13),
            blurRadius: AppLayout.scaledValue(current ? 18 : 8),
            offset: Offset(0, AppLayout.scaledValue(current ? 8 : 3)),
          ),
        ],
      ),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                // 徽章不挂时不预留其 88px 位置，避免纯访客卡标题行右侧留空。 / When the badge is not hung, do not reserve its 88px position to avoid leaving the right side of the title line of the pure visitor card blank.
                padding: EdgeInsets.only(
                  right: AppLayout.scaledValue(_showsCurrentBadge ? 88 : 0),
                ),
                child: Row(
                  children: [
                    IdentityBadge(
                      style: badgeStyle,
                      size: AppLayout.scaled(context, 44),
                      tooltip: _title,
                    ),
                    SizedBox(width: AppLayout.scaled(context, 12)),
                    // Flexible（非 Expanded）让标题只占内容宽度，类型胶囊紧贴标题右侧， / Flexible (non-Expanded) makes the title only occupy the width of the content, and the type capsule is close to the right side of the title,
                    // 而不是被撑到卡片最右端；标题过长时仍走省略号避免溢出。 / Instead of being supported to the rightmost end of the card; when the title is too long, the ellipsis is still used to avoid overflowing.
                    Flexible(
                      child: Text(
                        _title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 18),
                          height: 1.2,
                          fontWeight: FontWeight.w800,
                          color: _color,
                        ),
                      ),
                    ),
                    SizedBox(width: AppLayout.scaled(context, 8)),
                    _IdentityTag(tier: tier),
                  ],
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              _PassportFieldRow(
                topField: fields.firstOrNull,
                field: const _PassportField(label: '绑定账户'),
                color: _color,
                labelColor: fieldLabelColor,
                showValue: showActualValues,
                details: bindingRows,
              ),
              for (final field in fields.skip(1)) ...[
                SizedBox(height: AppLayout.scaled(context, 6)),
                _PassportFieldRow(
                  field: field,
                  color: _color,
                  labelColor: fieldLabelColor,
                  showValue: showActualValues,
                ),
              ],
            ],
          ),
          if (_showsCurrentBadge)
            Positioned(
              top: 0,
              right: 0,
              child: Container(
                key: ValueKey<String>('current-identity-${tier.name}'),
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 9),
                  vertical: AppLayout.scaled(context, 5),
                ),
                decoration: BoxDecoration(
                  color: _color,
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(7)),
                ),
                child: Text(
                  Language.of(context).uiCurrentStatus,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: AppLayout.scaled(context, 11),
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 身份类型胶囊：匿名金色、投票蓝色、竞选黄色，各配对应图标。 / Identity type capsule: anonymous gold, voting blue, campaign yellow, each with corresponding icons.
class _IdentityTag extends StatelessWidget {
  const _IdentityTag({required this.tier});

  final MyIdTier tier;

  @override
  Widget build(BuildContext context) {
    final (name, label, icon, color) = switch (tier) {
      MyIdTier.visitor => (
        'anonymous',
        '匿名',
        Icons.visibility_off_outlined,
        AppTheme.identityVisitor,
      ),
      MyIdTier.voting => (
        'voting',
        '投票',
        Icons.how_to_vote_outlined,
        AppTheme.identityVoting,
      ),
      MyIdTier.candidate => (
        'candidate',
        '竞选',
        Icons.campaign_outlined,
        AppTheme.gold,
      ),
    };
    return Container(
      key: ValueKey<String>('passport-$name-tag'),
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 8),
        vertical: AppLayout.scaled(context, 3),
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(999)),
        border: Border.all(color: color.withAlpha(64)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: AppLayout.scaled(context, 12), color: color),
          SizedBox(width: AppLayout.scaled(context, 3)),
          Text(
            label,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 11),
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _PassportField {
  const _PassportField({
    required this.label,
    this.value,
    this.mono = false,
    this.singleLine = false,
  });

  final String label;
  final String? value;
  final bool mono;
  final bool singleLine;
}

class _PassportFieldRow extends StatelessWidget {
  const _PassportFieldRow({
    required this.field,
    required this.color,
    required this.labelColor,
    required this.showValue,
    this.details,
    this.topField,
  });

  final _PassportField field;
  final Color color;
  final Color labelColor;
  final bool showValue;
  final Widget? details;
  final _PassportField? topField;

  @override
  Widget build(BuildContext context) {
    Widget contentFor(_PassportField field, {Widget? details}) {
      final label = Text(
        field.label,
        style: TextStyle(
          fontSize: AppLayout.scaled(context, 12),
          height: showValue ? 1.4 : 1.35,
          color: labelColor,
          fontWeight: FontWeight.w600,
        ),
      );
      final Widget content;
      if (details != null) {
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [label, details],
        );
      } else if (showValue) {
        content = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            label,
            SizedBox(width: AppLayout.scaled(context, 6)),
            Expanded(child: _PassportFieldValue(field: field)),
          ],
        );
      } else {
        content = label;
      }
      return content;
    }

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 10),
        vertical: AppLayout.scaled(context, 7),
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(showValue ? 10 : 7),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
        border: Border.all(color: color.withAlpha(24)),
      ),
      child: topField == null
          ? contentFor(field, details: details)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                contentFor(topField!),
                SizedBox(height: AppLayout.scaled(context, 8)),
                contentFor(field, details: details),
              ],
            ),
    );
  }
}

class _PassportFieldValue extends StatelessWidget {
  const _PassportFieldValue({required this.field, this.semanticsLabel});

  final _PassportField field;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final value = Text(
      field.value ?? '—',
      semanticsLabel: semanticsLabel,
      maxLines: field.singleLine ? 1 : null,
      softWrap: !field.singleLine,
      textAlign: TextAlign.left,
      style: TextStyle(
        fontSize: AppLayout.scaledValue(field.mono ? 12 : 13),
        height: 1.4,
        fontFamily: field.mono ? 'monospace' : null,
        color: AppTheme.textPrimary,
        fontWeight: FontWeight.w600,
      ),
    );
    if (!field.singleLine) return value;
    // 窄屏只缩小显示值，保留完整 CID 或已截断地址的首尾。 / Scale the display text to fit narrow screens, preserving the CID or both ends of the shortened address.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: value,
    );
  }
}

// 从已过滤的本机其他账户中选择CID换绑目标。 / Select the CID replacement target from the other local accounts that have been filtered.

/// 弹出“更换身份CID号绑定的账户”底部面板：从本地其他账户中挑选新的签名账户。 / Pop up the bottom panel of "Change the account bound by the identity CID number": choose a new signed account from other local accounts.
///
/// 返回选定账户的 `accountId`;取消 / 无可选账户返回 `null`。授权与提交由调用方 / Return the `accountId` of the selected account; cancel / return `null` without optional account. Authorization and submission are made by the caller
/// ([MyIdService.rebindCidTo])承接;目标账户已由调用方过滤掉当前身份账户。 / ([MyIdService.rebindCidTo]) Undertake; The target account has been filtered out of the current identity account by the caller.
class _DualRebindPage extends StatefulWidget {
  const _DualRebindPage({
    required this.service, required this.cid, required this.slot,
    required this.accounts, required this.network,
  });

  final MyIdService service;
  final String cid;
  final int slot;
  final List<String> accounts;
  final CitizenNetwork network;

  @override
  State<_DualRebindPage> createState() => _DualRebindPageState();
}

class _DualRebindPageState extends State<_DualRebindPage> {
  final _address = TextEditingController();
  ({SelfRebindAuthorizationContext binding, String submitter, Uint8List signature})? _proof;
  String? _error;
  String? _progress;
  bool _busy = false;
  bool _submitting = false;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    _proof = null;
    _error = null;
  });

  Future<void> _sign(String signer) async {
    if (_busy) return;
    final String target;
    try {
      target = citizenAccountIdFromBytes(
        citizenAccountIdBytesFromCc58(widget.network, _address.text.trim()),
      );
      if (widget.accounts.contains(target)) throw const FormatException('新地址不能是当前绑定账户');
    } on FormatException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    final pending = _proof;
    setState(() {
      _busy = true;
      _error = null;
      _progress = '正在核对链上绑定';
    });
    if (pending == null) {
      try {
        final proof = await widget.service.authorizeDualRebind(
          context, widget.cid, widget.slot, target, signer,
          onProgress: _showProgress,
        );
        if (mounted) setState(() => _proof = proof);
      } on Object catch (error) {
        if (mounted) {
          setState(() {
            _error = error is AccountSecurityException
                ? error.message
                : error.toString();
          });
        }
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
            _progress = null;
          });
        }
      }
      return;
    }
    if (signer != pending.submitter) {
      setState(() {
        _busy = false;
        _progress = null;
      });
      return;
    }
    setState(() => _submitting = true);
    var result = '换绑完成';
    try {
      await widget.service.submitDualRebind(
        context, widget.cid, widget.slot, target, pending,
        onProgress: _showProgress,
      );
    } on Object catch (error) {
      result = error.toString().contains('交易失败')
          ? '换绑失败'
          : '换绑未确认：${error.toString()}';
    }
    if (!mounted) return;
    setState(() => _submitting = false);
    Navigator.of(context).pop(result);
  }

  void _showProgress(String progress) {
    if (mounted) setState(() => _progress = progress);
  }

  @override
  Widget build(BuildContext context) {
    final retained = [...widget.accounts]..removeAt(widget.slot);
    return PopScope(
      canPop: !_submitting,
      child: Scaffold(
        appBar: AppBar(title: const Text('双签更换')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('新地址'),
            TextField(
              controller: _address,
              enabled: !_busy,
              onChanged: (_) => _changed(),
              decoration: InputDecoration(
                errorText: _error,
                suffixIcon: _busy ? null : AddressScanButton(onAddressScanned: (value) {
                  _address.text = value;
                  _changed();
                }),
              ),
            ),
            if (_progress != null) _BindingProgress(_progress!),
            for (final account in retained)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(citizenCc58FromAccountId(widget.network, account)),
                trailing: TextButton(
                  onPressed: _busy || (_proof != null && _proof!.submitter != account)
                      ? null : () => _sign(account),
                  child: Text(_proof != null && _proof!.submitter != account ? '已签名' : '签名'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BindingProgress extends StatelessWidget {
  const _BindingProgress(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          const SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    ),
  );
}

Future<String?> showRebindAccountSheet(
  BuildContext context, {
  required List<CitizenWalletStateAccount> targets,
  String? title,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (_) => RebindAccountSheet(targets: targets, title: title),
  );
}

class RebindAccountSheet extends StatelessWidget {
  const RebindAccountSheet({super.key, required this.targets, this.title});

  final List<CitizenWalletStateAccount> targets;
  final String? title;

  static String _rebindShortAddress(String value) {
    if (value.length <= 18) return value;
    return '${value.substring(0, 8)}…${value.substring(value.length - 8)}';
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: AppLayout.scaled(context, 36),
                height: AppLayout.scaled(context, 4),
                margin: EdgeInsets.only(bottom: AppLayout.scaled(context, 16)),
                decoration: BoxDecoration(
                  color: AppTheme.textTertiary,
                  borderRadius: BorderRadius.circular(AppLayout.scaledValue(2)),
                ),
              ),
            ),
            Text(
              title ?? Language.of(context).uiChangeTheAccountBound,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 17),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 6)),
            Text(
              Language.of(context).changeTheSigningAccount,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 12),
                color: AppTheme.textSecondary,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            if (targets.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                decoration: AppTheme.bannerDecoration(AppTheme.warning),
                child: Text(
                  Language.of(context).uiThereIsCurrentlyNo,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.5,
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              ...targets.map(
                (account) => Padding(
                  padding: EdgeInsets.only(
                    bottom: AppLayout.scaled(context, 10),
                  ),
                  child: _AccountOption(
                    account: account,
                    shortAddress: _rebindShortAddress(account.cc58Address),
                    onTap: () => Navigator.of(context).pop(account.accountId),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 单个可换绑账户行:账户名 + 序号 + 短地址,点击即选中并回传。 / A single rebindable account line: account name + serial number + short address, click to select and send back.
class _AccountOption extends StatelessWidget {
  const _AccountOption({
    required this.account,
    required this.shortAddress,
    required this.onTap,
  });

  final CitizenWalletStateAccount account;
  final String shortAddress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          account.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 15),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        '#${account.accountIndex}',
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 12),
                          color: AppTheme.textTertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 3)),
                  Text(
                    shortAddress,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      fontFamily: 'monospace',
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              color: AppTheme.textTertiary,
              size: AppLayout.scaled(context, 20),
            ),
          ],
        ),
      ),
    );
  }
}
