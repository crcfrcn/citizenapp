// 个人多签创建、注销及生命周期界面。 / Personal multi-sign creation, logout and lifecycle interface.

import 'package:citizen_sdk/citizen_sdk.dart';
import 'dart:async';
import 'dart:convert';
import 'package:citizen_scanner/scan.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_storage/user.dart' as wallet_store;
import 'package:citizen_storage/user.dart' hide Group;
import 'package:citizen_system/format.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_widgets/balance.dart';
import 'package:citizen_widgets/progress.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'accounts.dart';
import 'members.dart';
import 'proposals.dart';
import 'chain.dart';
import 'storage.dart';
import 'package:language/language.dart';

// 选择管理员及阈值，准备无需CID的个人多签创建提案。 / Select the administrator and threshold to prepare a personal multi-sign to create a proposal without CID.

/// 个人多签账户创建页面（无需 CID）。 / Personal multi-sign account creation page (no CID required).
class PersonalAccountCreatePage extends StatefulWidget {
  const PersonalAccountCreatePage({
    super.key,
    this.walletStateLoader,
    this.manageService,
    this.amountReads,
  });

  /// Widget 测试可只注入公开钱包目录；正式运行从根 CitizenSDK 读取。 / Widget test can only inject into the public wallet directory; officially run to read from the root CitizenSDK.
  final Future<CitizenWalletState> Function()? walletStateLoader;
  final PersonalManageService? manageService;

  /// Widget 回归注入公开链事实；正式运行使用同一 SDK 会话。 / Widget regression testing injects public chain facts; the official operation uses the same SDK session.
  @visibleForTesting
  final ({
    Future<CitizenFeeSnapshot> Function(BigInt) quote,
    Future<BigInt> Function(CitizenBlockRef) minimum,
    Future<CitizenAccountBalance> Function(String) balance,
  })?
  amountReads;

  @override
  State<PersonalAccountCreatePage> createState() =>
      _PersonalAccountCreatePageState();
}

class _PersonalAccountCreatePageState extends State<PersonalAccountCreatePage> {
  final _nameController = TextEditingController();
  final _amountController = TextEditingController();
  final _thresholdController = TextEditingController();

  PersonalManageService? _manageService;
  late final Future<CitizenWalletState> Function() _walletStateLoader;
  bool _dependenciesReady = false;

  bool _submitting = false;
  bool _thresholdEdited = false;
  final List<PersonalMember> _admins = [];
  CitizenWalletStateAccount? _selectedWallet;
  List<CitizenWalletStateAccount> _wallets = [];

  /// 创建人规范 AccountId（始终占管理员列表第一位，不可移除）。 / The creator specification AccountId (always occupies the first place in the administrator list and cannot be removed).
  String? _creatorAccountId;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final injectedWalletLoader = widget.walletStateLoader;
    if (injectedWalletLoader != null) {
      _walletStateLoader = injectedWalletLoader;
      _manageService = widget.manageService;
      _dependenciesReady = true;
      _loadWallets();
      return;
    }
    final sdk = context.read<CitizenSdk>();
    _walletStateLoader = () => sdk.getWalletState().result;
    _manageService =
        widget.manageService ??
        PersonalManageService(chain: sdk, transactions: sdk);
    _dependenciesReady = true;
    _loadWallets();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
    _thresholdController.dispose();
    super.dispose();
  }

  Future<void> _loadWallets() async {
    final wallets = (await _walletStateLoader()).accounts;
    if (!mounted) return;
    setState(() {
      _wallets = wallets;
      if (wallets.isNotEmpty) {
        _selectedWallet = wallets.first;
        _syncCreatorAdmin(wallets.first);
        _syncThresholdInput();
      }
    });
  }

  /// 钱包切换时同步更新创建人在管理员列表中的位置。 / When the wallet is switched, the position of the creator in the administrator list is synchronously updated.
  void _syncCreatorAdmin(CitizenWalletStateAccount wallet) {
    final accountId = wallet.accountId;
    // 移除旧创建人 / Remove the old creator
    if (_creatorAccountId != null) {
      _admins.removeWhere((admin) => admin.accountId == _creatorAccountId);
    }
    _creatorAccountId = accountId;
    _admins.removeWhere(
      (admin) => admin.accountId == accountId,
    ); // 防重复 / Anti-duplication
    _admins.insert(
      0,
      PersonalMember(accountId: accountId, familyName: '管理', givenName: '员'),
    );
  }

  // ──── 地址预览 ──── / ──── Address Preview ────

  String? _previewAddress() {
    final wallet = _selectedWallet;
    final name = _nameController.text.trim();
    if (wallet == null || name.isEmpty) return null;

    try {
      return citizenCc58FromAccountIdBytes(
        context.read<CitizenNetwork>(),
        derivePersonalAccountId(
          network: context.read<CitizenNetwork>(),
          creatorAccount: citizenAccountIdBytes(wallet.accountId),
          accountName: name,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  // ──── 管理员管理 ──── / ──── Administrator management ────

  Future<void> _addAdminByQr() async {
    final result = await Navigator.push<CitizenQrScanResult>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            const QrScanPage(mode: QrScanMode.wallet, customTitle: '扫码添加管理员'),
      ),
    );
    if (result == null || !mounted) return;

    final accountId = result.accountId;
    if (result.document.kind != CitizenQrKind.accountId || accountId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiPleaseScanTheWallet)),
      );
      return;
    }
    await _promptAdminNamesAndAdd(accountId);
  }

  Future<void> _promptAdminNamesAndAdd(String accountId) async {
    final names = await _editNamesDialog();
    if (names == null || !mounted) return;
    _addAdmin(
      PersonalMember(
        accountId: accountId,
        familyName: names.$1,
        givenName: names.$2,
      ),
    );
  }

  void _addAdmin(PersonalMember admin) {
    if (_admins.any((item) => item.accountId == admin.accountId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiTheAdministratorIsAlready),
        ),
      );
      return;
    }
    if (_admins.length >= 64) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiTheNumberOfAdministrators),
        ),
      );
      return;
    }
    setState(() {
      _admins.add(admin);
      _syncThresholdInput();
    });
  }

  void _removeAdmin(int index) {
    // 创建人不可移除 / The creator cannot be removed.
    if (_admins[index].accountId == _creatorAccountId) return;
    setState(() {
      _admins.removeAt(index);
      _syncThresholdInput();
    });
  }

  Future<(String, String)?> _editNamesDialog({PersonalMember? admin}) async {
    final familyController = TextEditingController(
      text: admin?.familyName ?? '管理',
    );
    final givenController = TextEditingController(
      text: admin?.givenName ?? '员',
    );
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiAdministratorName),
        content: Row(
          children: [
            Expanded(
              child: TextField(
                controller: familyController,
                decoration: InputDecoration(
                  labelText: Language.of(dialogContext).uiLastName,
                ),
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(8)),
            Expanded(
              child: TextField(
                controller: givenController,
                decoration: InputDecoration(
                  labelText: Language.of(dialogContext).uiName,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () {
              final family = familyController.text.trim();
              final given = givenController.text.trim();
              Navigator.pop(dialogContext, (
                family.isEmpty ? '管理' : family,
                given.isEmpty ? '员' : given,
              ));
            },
            child: Text(MaterialLocalizations.of(dialogContext).okButtonLabel),
          ),
        ],
      ),
    );
    familyController.dispose();
    givenController.dispose();
    return result;
  }

  Future<void> _editAdminNames(int index) async {
    final current = _admins[index];
    final names = await _editNamesDialog(admin: current);
    if (names == null || !mounted) return;
    setState(() {
      _admins[index] = current.copyWith(
        familyName: names.$1,
        givenName: names.$2,
      );
    });
  }

  int? get _minimumRegularThreshold {
    final count = _admins.length;
    if (count < 2) return null;
    return PersonalManageService.minimumRegularThreshold(count);
  }

  int? get _regularThreshold {
    if (_admins.length < 2) return null;
    return int.tryParse(_thresholdController.text.trim());
  }

  /// 管理员数量变化时只把普通阈值拉回合法范围， / When the number of administrators changes, only pull the ordinary threshold back to the legal range.
  /// 不把阈值固定死；用户仍可在1到全员之间自由输入。 / The threshold is not fixed; users can still enter freely between 1 and all.
  void _syncThresholdInput() {
    final min = _minimumRegularThreshold;
    if (min == null) {
      _thresholdController.clear();
      return;
    }
    final max = _admins.length;
    final current = int.tryParse(_thresholdController.text.trim());
    final next = !_thresholdEdited || current == null
        ? max
        : current < min
        ? min
        : current > max
        ? max
        : current;
    _thresholdController.text = next.toString();
  }

  // ──── 提交 ──── / ──── Submit ────

  String? _validate() {
    final name = _nameController.text.trim();
    if (name.isEmpty) return '请输入多签账户名称';
    if (utf8.encode(name).length > 128) return '名称超过最大长度（128 字节）';
    if (_admins.length < 2) return '管理员至少 2 人';
    if (_admins.length > 64) return '管理员最多 64 人';
    if (_selectedWallet == null) return '请先导入钱包';
    final minThreshold = _minimumRegularThreshold;
    final regularThreshold = _regularThreshold;
    if (minThreshold == null || regularThreshold == null) {
      return '请输入有效的普通阈值';
    }
    if (regularThreshold < minThreshold) {
      return '普通阈值不能小于 $minThreshold';
    }
    if (regularThreshold > _admins.length) {
      return '普通阈值不能超过管理员数量';
    }

    return null;
  }

  Future<void> _submit() async {
    final chain = context.read<CitizenSdk>();
    if (_submitting) return;
    final amountFen = parseFen(_amountController.text);
    final error =
        _validate() ??
        (amountFen == null || amountFen <= BigInt.zero ? '请输入有效金额' : null);
    if (error != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error)));
      return;
    }

    setState(() => _submitting = true);

    try {
      final manageService = _manageService;
      if (manageService == null) {
        throw StateError('个人多签交易服务不可用');
      }
      final wallet = _selectedWallet!;
      final nameText = _nameController.text.trim();
      final nameBytes = Uint8List.fromList(utf8.encode(nameText));
      final regularThreshold = _regularThreshold!;
      final createThreshold = _admins.length;
      final initialAmountFen = amountFen!;
      final admins = List<PersonalMember>.of(_admins);
      final reads = widget.amountReads;
      final fees =
          await (reads?.quote(initialAmountFen) ??
              chain.getFeeSnapshot(amountFen: initialAmountFen));
      if (!mounted) return;
      // 最低入金是同一报价块的业务常量，ED 仍只参与钱包余额校验。 / The minimum deposit is the business constant of the same quotation block, and ED still only participates in the wallet balance verification.
      final minimumFen =
          await (reads?.minimum(fees.bestBlock) ??
              chain
                  .getRuntimeContext(fees.bestBlock)
                  .then(
                    (runtime) =>
                        runtime.unsignedConstant('Personal', 'MinCreateAmount'),
                  ));
      if (!mounted) return;
      if (initialAmountFen < minimumFen) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(
                context,
              ).uiTheInitialCapitalCannot((formatFen(minimumFen)).toString()),
            ),
          ),
        );
        return;
      }
      final balance =
          await (reads?.balance(wallet.accountId) ??
              chain.getAccountBalance(wallet.accountId, forceRefresh: true));
      if (!mounted) return;
      final requiredFen =
          initialAmountFen + fees.feeFen + fees.minimumSelfPayFen;
      if (balance.freeFen < requiredFen) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(context).theInitiatingWalletHas(
                (formatFen(balance.freeFen)).toString(),
                (formatFen(requiredFen)).toString(),
              ),
            ),
            backgroundColor: AppTheme.danger,
          ),
        );
        return;
      }

      final publicKeyBytes = citizenAccountIdBytes(wallet.accountId);

      final result = await manageService.submitProposeCreatePersonal(
        accountName: nameBytes,
        admins: admins,
        regularThreshold: regularThreshold,
        amountFen: initialAmountFen,
        signerPublicKey: publicKeyBytes,
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      final accountId = result.accountId;
      await UserIsar.instance.writeTxn((isar) async {
        final entity = wallet_store.Account()
          ..accountId = accountId
          ..accountName = nameText
          ..creatorAccount = wallet.accountId
          ..addedAt = DateTime.now().millisecondsSinceEpoch;
        await isar.collection<wallet_store.Account>().put(entity);
        await PersonalMultisigLocalState.putStatusInTxn(
          isar,
          accountId,
          PersonalMultisigLocalState.statusPending,
        );
      });

      // 只有入块并确认 个人账户创建成功事件 事件后，才写本地 / Only after entering the block and confirming that the personal account has created a successful event can you write the local event.
      // 创建提案；proposal_id 使用链上事件返回值，不能再预测 NextProposalId。 / Create a proposal; proposal_id uses the on-chain event to return the value, and NextProposalId can no longer be predicted.
      await PersonalProposalHistoryService(chain: chain).recordOrUpdate(
        accountId: accountId,
        proposalId: result.proposalId,
        actionKind: PersonalProposalAction.create,
        status: PersonalProposalStatus.voting,
        // runtime 投票引擎创建提案后会在同一事务自动给发起人记一票赞成。 / After creating a proposal, the runtime voting engine automatically records an affirmative vote for the proposer within the same transaction.
        yesCount: 1,
        noCount: 0,
        snapshot: {
          'name': nameText,
          'admins_len': admins.length,
          'regular_threshold': regularThreshold,
          'create_threshold': createThreshold,
          'amount_fen': initialAmountFen.toString(),
        },
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiProposalConfirmed(
              (result.proposalId).toString(),
              (_truncateAddress(result.txHash)).toString(),
            ),
          ),
          backgroundColor: AppTheme.primary,
        ),
      );
      Navigator.of(context).pop(accountId);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiSubmissionFailed((e).toString()),
          ),
          backgroundColor: AppTheme.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // 用户界面 / ──── UI ────

  @override
  Widget build(BuildContext context) {
    final preview = _previewAddress();
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiCreateAPersonalMulti,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 17),
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
        backgroundColor: Colors.white,
        foregroundColor: AppTheme.primary,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _buildSectionTitle('多签账户名称'),
          SizedBox(height: AppLayout.scaled(context, 8)),
          TextField(
            controller: _nameController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: Language.of(context).uiEnterANameE,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
              ),
              contentPadding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaled(context, 12),
                vertical: AppLayout.scaled(context, 10),
              ),
            ),
          ),
          if (preview != null) ...[
            SizedBox(height: AppLayout.scaled(context, 8)),
            Container(
              padding: EdgeInsets.all(AppLayout.scaled(context, 10)),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Language.of(context).uiDeriveAMultiSignature,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      color: AppTheme.primary,
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 4)),
                  Text(
                    preview,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 12),
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
          ],
          SizedBox(height: AppLayout.scaled(context, 20)),
          _buildAdminSectionHeader(),
          SizedBox(height: AppLayout.scaled(context, 8)),
          ..._admins.asMap().entries.map((entry) {
            final admin = entry.value;
            final cc58 = citizenCc58FromAccountId(
              context.read<CitizenNetwork>(),
              admin.accountId,
            );
            final isCreator = admin.accountId == _creatorAccountId;
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                radius: AppLayout.scaled(context, 14),
                backgroundColor: AppTheme.primary.withValues(alpha: 0.08),
                child: Text(
                  '${entry.key + 1}',
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 11),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      _truncateAddress(cc58),
                      style: TextStyle(fontSize: AppLayout.scaled(context, 13)),
                    ),
                  ),
                  if (isCreator) ...[
                    SizedBox(width: AppLayout.scaled(context, 6)),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: AppLayout.scaled(context, 5),
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.success.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(
                          AppLayout.scaledValue(6),
                        ),
                      ),
                      child: Text(
                        Language.of(context).uiCreator,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 10),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.success,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Text('${admin.familyName}${admin.givenName}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: Language.of(context).uiEditName,
                    icon: Icon(
                      Icons.edit_outlined,
                      size: AppLayout.scaled(context, 18),
                    ),
                    onPressed: () => _editAdminNames(entry.key),
                  ),
                  if (!isCreator)
                    IconButton(
                      icon: Icon(
                        Icons.close,
                        size: AppLayout.scaled(context, 18),
                        color: AppTheme.danger,
                      ),
                      onPressed: () => _removeAdmin(entry.key),
                    ),
                ],
              ),
            );
          }),
          SizedBox(height: AppLayout.scaled(context, 20)),
          _buildSectionTitle('阈值规则', note: '注册须全员同意'),
          SizedBox(height: AppLayout.scaled(context, 8)),
          _buildThresholdPreview(),
          SizedBox(height: AppLayout.scaled(context, 20)),
          _buildSectionTitle('初始资金（元）'),
          SizedBox(height: AppLayout.scaled(context, 8)),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [ThousandSeparatorFormatter()],
            decoration: InputDecoration(
              hintText: Language.of(context).uiEnterInitialFunds,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
              ),
              contentPadding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaled(context, 12),
                vertical: AppLayout.scaled(context, 10),
              ),
            ),
          ),
          if (_wallets.length > 1) ...[
            SizedBox(height: AppLayout.scaled(context, 20)),
            _buildSectionTitle('签名钱包'),
            SizedBox(height: AppLayout.scaled(context, 8)),
            DropdownButtonFormField<CitizenWalletStateAccount>(
              initialValue: _selectedWallet,
              items: _wallets
                  .map(
                    (w) => DropdownMenuItem(
                      value: w,
                      child: Text(
                        '${w.name} (${_truncateAddress(w.cc58Address)})',
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                        ),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (w) {
                if (w != null) {
                  setState(() {
                    _selectedWallet = w;
                    _syncCreatorAdmin(w);
                    _syncThresholdInput();
                  });
                }
              },
              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 12),
                  vertical: AppLayout.scaled(context, 10),
                ),
              ),
            ),
          ],
          SizedBox(height: AppLayout.scaled(context, 28)),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _submitting ? null : _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  vertical: AppLayout.scaled(context, 14),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(12),
                  ),
                ),
              ),
              child: _submitting
                  ? SizedBox(
                      width: AppLayout.scaled(context, 18),
                      height: AppLayout.scaled(context, 18),
                      child: const CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      Language.of(context).uiInitiateAProposal,
                      style: TextStyle(
                        fontSize: AppLayout.scaled(context, 16),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, {String? note}) => Row(
    children: [
      Text(
        title,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(14),
          fontWeight: FontWeight.w600,
          color: AppTheme.primary,
        ),
      ),
      if (note != null) ...[
        SizedBox(width: AppLayout.scaledValue(8)),
        Text(
          note,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(12),
            color: AppTheme.textTertiary,
          ),
        ),
      ],
    ],
  );

  /// 管理员扫码入口属于列表操作，固定收进标题行右侧，避免独立按钮挤占列表纵向空间。 / The administrator's scanning entrance belongs to the list operation, which is fixed on the right side of the title line to avoid independent buttons crowding up the vertical space of the list.
  Widget _buildAdminSectionHeader() => Row(
    children: [
      Expanded(
        child: Text(
          Language.of(
            context,
          ).uiAdministratorList81((_admins.length).toString()),
          style: TextStyle(
            fontSize: AppLayout.scaledValue(14),
            fontWeight: FontWeight.w600,
            color: AppTheme.primary,
          ),
        ),
      ),
      IconButton(
        key: const ValueKey('personal-admin-scan-button'),
        tooltip: Language.of(context).uiScanTheQrCode,
        onPressed: _addAdminByQr,
        icon: SvgPicture.asset(
          'packages/citizen_assets/icons/scan-line.svg',
          width: AppLayout.scaled(context, 20),
          height: AppLayout.scaled(context, 20),
          colorFilter: const ColorFilter.mode(
            AppTheme.primary,
            BlendMode.srcIn,
          ),
        ),
      ),
    ],
  );

  Widget _buildThresholdPreview() {
    final count = _admins.length;
    final min = _minimumRegularThreshold;
    final createText = count < 2 ? '至少添加 2 名管理员' : '$count/$count';
    return Container(
      padding: EdgeInsets.all(AppLayout.scaledValue(12)),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: 0.04),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.12)),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _thresholdController,
            enabled: count >= 2,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() => _thresholdEdited = true),
            decoration: InputDecoration(
              labelText: Language.of(context).uiNormalProposalThreshold,
              hintText: min == null ? '至少添加 2 名管理员' : '$min 到 $count',
              helperText: min == null
                  ? '至少添加 2 名管理员'
                  : '可输入 $min/$count 到 $count/$count',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
              ),
              contentPadding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(12),
                vertical: AppLayout.scaledValue(10),
              ),
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(8)),
          _buildThresholdRow('注册提案阈值', createText),
        ],
      ),
    );
  }

  Widget _buildThresholdRow(String label, String value) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(13),
            color: AppTheme.textSecondary,
          ),
        ),
      ),
      Text(
        value,
        style: TextStyle(
          fontSize: AppLayout.scaledValue(13),
          fontWeight: FontWeight.w700,
          color: AppTheme.primary,
        ),
      ),
    ],
  );

  String _truncateAddress(String a) => a.length <= 14
      ? a
      : '${a.substring(0, 6)}...${a.substring(a.length - 6)}';
}

// 采集受益地址并准备个人多签关闭提案，复核资金余额。 / Collect the beneficiary addresses and prepare individuals to sign more closing proposals to review the balance of funds.

/// 关闭个人多签账户提案页面。 / Close the personal multi-sign account proposal page.
///
/// 指定受益人地址后发起个人多签账户关闭提案。 / After specifying the beneficiary's address, initiate a proposal to close the personal multi-sign account.
class PersonalAccountClosePage extends StatefulWidget {
  const PersonalAccountClosePage({
    super.key,
    required this.account,
    required this.adminWallets,
  });

  final PersonalAccountInfo account;
  final List<CitizenWalletStateAccount> adminWallets;

  @override
  State<PersonalAccountClosePage> createState() =>
      _PersonalAccountClosePageState();
}

class _PersonalAccountClosePageState extends State<PersonalAccountClosePage> {
  final _beneficiaryController = TextEditingController();
  late final PersonalManageService _manageService;
  bool _dependenciesReady = false;

  bool _submitting = false;
  String? _addressError;
  CitizenChainSyncStatus? _chainProgress;
  String? _chainProgressError;

  late CitizenWalletStateAccount _selectedWallet;
  late String _accountCc58;

  @override
  void initState() {
    super.initState();
    _selectedWallet = widget.adminWallets.first;
    _accountCc58 = citizenCc58FromAccountId(
      context.read<CitizenNetwork>(),
      widget.account.accountId,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final sdk = context.read<CitizenSdk>();
    _manageService = PersonalManageService(chain: sdk, transactions: sdk);
    _dependenciesReady = true;
  }

  @override
  void dispose() {
    _beneficiaryController.dispose();
    super.dispose();
  }

  /// 页面进入读取 wallet 持久余额，交易前校验由既有余额守卫强制刷新。 / The page enters to read the wallet persistent balance, and the pre-transaction verification is forcibly refreshed by the existing balance guard.
  CitizenBalanceState<CitizenAccountBalance> get _balance => context
      .read<CitizenSdk>()
      .balances
      .accountState(widget.account.accountId);
  BigInt? get _availableBalance => _balance.value?.freeFen;
  bool get _loadingBalance => _balance.value == null && !_balance.hasError;

  // ──── 校验 ──── / ──── Verification ────

  bool _validateAddress(String address) {
    if (address.isEmpty) {
      setState(() => _addressError = '请输入受益人地址');
      return false;
    }
    try {
      citizenAccountIdBytesFromCc58(context.read<CitizenNetwork>(), address);
    } catch (_) {
      setState(() => _addressError = '地址格式无效');
      return false;
    }

    // 受益人不能是多签账户本身 / The beneficiary cannot be the multi-signing account itself.
    if (address == _accountCc58) {
      setState(() => _addressError = '受益人不能与个人多签账户相同');
      return false;
    }

    setState(() => _addressError = null);
    return true;
  }

  // ──── 提交 ──── / ──── Submit ────

  Future<void> _submit() async {
    final chain = context.read<CitizenSdk>();
    final blockedReason = _submitBlockedReason;
    if (blockedReason != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(blockedReason)));
      return;
    }

    if (_submitting) return;
    final beneficiary = _beneficiaryController.text.trim();
    if (!_validateAddress(beneficiary)) return;
    final wallet = _selectedWallet;
    setState(() => _submitting = true);

    try {
      await context.read<CitizenSdk>().getAccountBalance(
        widget.account.accountId,
      );
      if (!mounted) return;
      final balanceFen = _availableBalance!;
      final fees = await chain.getFeeSnapshot(amountFen: balanceFen);
      if (!mounted ||
          wallet != _selectedWallet ||
          beneficiary != _beneficiaryController.text.trim()) {
        return;
      }
      final requiredFen = fees.feeFen + fees.existentialDepositFen;
      if (balanceFen < requiredFen) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(context).insufficientAccountBalanceThe(
                (formatFen(requiredFen)).toString(),
              ),
            ),
          ),
        );
        return;
      }
      final publicKeyBytes = citizenAccountIdBytes(wallet.accountId);

      final result = await _manageService.submitProposeClosePersonal(
        accountId: widget.account.accountId,
        beneficiaryAddress: beneficiary,
        signerPublicKey: Uint8List.fromList(publicKeyBytes),
        externalSigning: (pending) => showCitizenSdkQrResponse(
          context,
          request: pending.qrRequest,
          expiresAt: BigInt.from(
            pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      );

      // 写入 Isar `action`,详情页提案列表才能显示。 / Write Isar `action`, and the list of proposals on the details page can be displayed.
      await PersonalProposalHistoryService(chain: chain).recordOrUpdate(
        accountId: widget.account.accountId,
        proposalId: result.proposalId,
        actionKind: PersonalProposalAction.close,
        status: PersonalProposalStatus.voting,
        // 发起关闭提案签名成功后，投票引擎已自动记录发起人的赞成票。 / After the successful signing of the closing proposal, the voting engine has automatically recorded the sponsor's vote in favor.
        yesCount: 1,
        noCount: 0,
        snapshot: {'beneficiary': beneficiary},
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(
              context,
            ).uiProposalSubmitted((_truncateAddress(result.txHash)).toString()),
          ),
          backgroundColor: AppTheme.primary,
        ),
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiSubmissionFailed((e).toString()),
          ),
          backgroundColor: AppTheme.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _handleChainProgressChanged(CitizenChainSyncStatus? progress) {
    if (!mounted) return;
    setState(() {
      _chainProgress = progress;
    });
  }

  void _handleChainProgressErrorChanged(String? error) {
    if (!mounted) return;
    setState(() {
      _chainProgressError = error;
    });
  }

  bool get _canSubmit => !_submitting && _submitBlockedReason == null;

  /// 关闭个人多签会直接动到账户资金，链不同步时不允许继续发起。 / Closing personal multi-signing will directly move to the account funds, and continue to initiate when the chain is not synchronized.
  String? get _submitBlockedReason {
    final progress = _chainProgress;
    if (progress == null) {
      return _chainProgressError ?? '正在读取区块链状态，请稍后再试';
    }
    if (progress.peerCount == BigInt.zero) {
      return '轻节点尚未连接到区块链网络，暂不能发起关闭个人多签提案';
    }
    if (progress.isSyncing) {
      return '轻节点仍在验证或同步链状态，完成后才能发起关闭个人多签提案';
    }
    if (!progress.isUsable) {
      return _chainProgressError ?? '区块链状态尚未就绪，暂不能发起关闭个人多签提案';
    }
    return null;
  }

  // 用户界面 / ──── UI ────

  @override
  Widget build(BuildContext context) => ChainBalanceScope(
    accountIds: [widget.account.accountId],
    builder: _buildBalanceView,
  );
  Widget _buildBalanceView(BuildContext context, CitizenBalances balances) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(
          Language.of(context).uiClosePersonalMultiSignature,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 17),
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
        backgroundColor: Colors.white,
        foregroundColor: AppTheme.primary,
        elevation: 0,
        scrolledUnderElevation: 0.5,
      ),
      body: Stack(
        children: [
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              // 个人多签账户（只读） / Individual multi-sign account (read-only)
              _buildSectionTitle('个人多签账户'),
              SizedBox(height: AppLayout.scaled(context, 8)),
              Container(
                padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceMuted,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: Text(
                  _accountCc58,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 13),
                    fontFamily: 'monospace',
                    color: AppTheme.textSecondary,
                  ),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),
              // 当前余额 / Current balance
              _buildSectionTitle('个人多签余额'),
              SizedBox(height: AppLayout.scaled(context, 8)),
              Container(
                padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceMuted,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(10),
                  ),
                ),
                child: _loadingBalance
                    ? SizedBox(
                        height: AppLayout.scaled(context, 16),
                        width: AppLayout.scaled(context, 16),
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        _availableBalance != null
                            ? Language.of(
                                context,
                              ).yuan((formatFen(_availableBalance!)).toString())
                            : Language.of(context).lookupFailed,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w600,
                          color: _availableBalance != null
                              ? AppTheme.primary
                              : AppTheme.danger,
                        ),
                      ),
              ),
              SizedBox(height: AppLayout.scaled(context, 20)),
              _buildSectionTitle('阈值规则', note: '注销须全员同意'),
              SizedBox(height: AppLayout.scaled(context, 20)),
              // 受益人地址 / The address of the beneficiary
              _buildSectionTitle('受益人地址'),
              SizedBox(height: AppLayout.scaled(context, 8)),
              TextField(
                controller: _beneficiaryController,
                decoration: InputDecoration(
                  hintText: Language.of(context).uiEnterOrScanThe,
                  errorText: _addressError,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaledValue(10),
                    ),
                  ),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaled(context, 12),
                    vertical: AppLayout.scaled(context, 10),
                  ),
                  suffixIcon: AddressScanButton(
                    onAddressScanned: (accountAddress) => setState(
                      () => _beneficiaryController.text = accountAddress,
                    ),
                  ),
                ),
              ),
              if (widget.adminWallets.length > 1) ...[
                SizedBox(height: AppLayout.scaled(context, 20)),
                _buildSectionTitle('签名钱包'),
                SizedBox(height: AppLayout.scaled(context, 8)),
                DropdownButtonFormField<CitizenWalletStateAccount>(
                  initialValue: _selectedWallet,
                  items: widget.adminWallets.map((w) {
                    return DropdownMenuItem(
                      value: w,
                      child: Text(
                        '${w.name} (${_truncateAddress(w.cc58Address)})',
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                        ),
                      ),
                    );
                  }).toList(),
                  onChanged: (w) {
                    if (w != null) setState(() => _selectedWallet = w);
                  },
                  decoration: InputDecoration(
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(10),
                      ),
                    ),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 12),
                      vertical: AppLayout.scaled(context, 10),
                    ),
                  ),
                ),
              ],
              SizedBox(height: AppLayout.scaled(context, 28)),
              // 提交按钮 / Submit button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _canSubmit ? _submit : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.danger,
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.symmetric(
                      vertical: AppLayout.scaled(context, 14),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(12),
                      ),
                    ),
                  ),
                  child: _submitting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 18),
                          height: AppLayout.scaled(context, 18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          Language.of(context).uiInitiateAndClosePersonal,
                          style: TextStyle(
                            fontSize: AppLayout.scaled(context, 16),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
              if (_submitBlockedReason != null) ...[
                SizedBox(height: AppLayout.scaled(context, 10)),
                Text(
                  _submitBlockedReason!,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.4,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ],
          ),
          ChainProgressBanner(
            busy: _submitting || _loadingBalance,
            onProgressChanged: _handleChainProgressChanged,
            onErrorChanged: _handleChainProgressErrorChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, {String? note}) {
    return Row(
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(14),
            fontWeight: FontWeight.w600,
            color: AppTheme.primary,
          ),
        ),
        if (note != null) ...[
          SizedBox(width: AppLayout.scaledValue(8)),
          Text(
            note,
            style: TextStyle(
              fontSize: AppLayout.scaledValue(12),
              color: AppTheme.textTertiary,
            ),
          ),
        ],
      ],
    );
  }

  // ──── 工具 ──── / ──── Tools ────

  String _truncateAddress(String address) {
    if (address.length <= 14) return address;
    return '${address.substring(0, 6)}...${address.substring(address.length - 6)}';
  }
}
