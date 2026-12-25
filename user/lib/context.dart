part of 'user.dart';

// 定义当前用户快照、公开绑定及跨功能导航接口。 / Define the current user snapshot, public binding and cross-functional navigation interface.

// 提供聊天、通讯录及主页共用的本机当前用户绑定快照。 / Provide a snapshot of the current user binding shared by chat, address book and homepage.

/// 普通业务的当前用户快照；账户直接使用 CitizenSDK 公开模型。 / Current user snapshots of general business; the account directly uses the CitizenSDK public model.
final class CurrentUser implements MembershipUser {
  const CurrentUser({
    required this.account,
    required this.binding,
    this.verifiedUnregistered = false,
    this.walletRevision,
  });

  final CitizenWalletStateAccount account;
  @override
  final IdentityBinding? binding;

  /// 仅完整验真得到空身份才成立；本机缺绑定仍是未知。 / Only a complete verification can be established to obtain an empty identity; the lack of binding of this machine is still unknown.
  final bool verifiedUnregistered;
  final BigInt? walletRevision;

  @override
  String get accountId => account.accountId;
  String get accountAddress => account.cc58Address;
  String get cidNumber => binding?.cidNumber ?? '';

  bool get isRegistered => binding != null;
  @override
  bool get isUnregistered => binding == null && verifiedUnregistered;
}

typedef CurrentUserBindingReader =
    Future<IdentityBinding?> Function(String accountId);

/// Chat、通讯录、主页和动态共用的本机当前用户入口。 / Chat, address book, homepage and dynamically shared local current user entrance.
///
/// 默认账户来自 CitizenSDK 全局顺序第一项；绑定是 CitizenApp 自己的 finalized 业务缓存。 / The default account comes from the first item of CitizenSDK global order; the binding is CitizenApp's own finalized business cache.
interface class CurrentUserContext implements MembershipUserContext {
  CurrentUserContext({
    CitizenSdk? wallet,
    required AccountSecurityService accountSecurity,
    CurrentUserBindingReader? bindingReader,
    Future<IdentityBadgeSnapshot?> Function(String)? identityReader,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
  }) : _accountSecurity = accountSecurity,
       _bindingReader = bindingReader,
       _identityReader = identityReader,
       _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState'));
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;

  final AccountSecurityService _accountSecurity;
  final CurrentUserBindingReader? _bindingReader;
  final Future<IdentityBadgeSnapshot?> Function(String)? _identityReader;

  CurrentUser? _cached;
  int _cachedRevision = -1;
  Future<CurrentUser?>? _inflight;
  int _generation = 0;

  @override
  Future<CurrentUser?> resolve() async {
    final revision = _accountSecurity.revision.value;
    final cached = _cached;
    if (cached != null && _cachedRevision == revision) return cached;
    final inflight = _inflight;
    if (inflight != null) return inflight;
    final generation = _generation;
    final future = _resolveFresh(revision, generation);
    _inflight = future;
    try {
      return await future;
    } finally {
      if (identical(_inflight, future)) _inflight = null;
    }
  }

  Future<String?> accountId() async => (await resolve())?.accountId;

  Future<IdentityBinding?> binding() async => (await resolve())?.binding;

  Future<CurrentUser?> _resolveFresh(int revision, int generation) async {
    final wallet = await _getWalletState().result;
    final account = wallet.defaultAccount;
    if (account == null) return null;
    var binding =
        await (_bindingReader?.call(account.accountId) ??
            _accountSecurity.readIdentityBindingForAccountId(
              account.accountId,
            ));
    IdentityBadgeSnapshot? saved;
    try {
      saved =
          await (_identityReader?.call(account.accountId) ??
              IdentityBadgeSnapshotStore().readForAccountId(account.accountId));
    } on Object {
      // 展示库不可读不能触发查链，也不能把缓存缺失认作未注册。 / The display library is unreadable and cannot trigger the check chain, and the missing cache cannot be regarded as unregistered.
    }
    final unregistered =
        saved?.verified == true &&
        saved?.identity == null;
    if (unregistered) binding = null;
    final current = CurrentUser(
      account: account,
      binding: binding,
      verifiedUnregistered: unregistered,
      walletRevision: wallet.revision,
    );
    if (_generation == generation &&
        _accountSecurity.revision.value == revision) {
      _cached = current;
      _cachedRevision = revision;
      return current;
    }
    // 迟到快照不能展示或授权；这是重试异常，不能把已有钱包误判为未注册。 / A late snapshot may neither be displayed nor authorize an operation; it is a retryable error, not proof that an existing wallet is unregistered.
    throw const AccountSecurityException(
      '当前用户已变化，请重试',
      code: 'identityChanged',
    );
  }

  void invalidate() {
    _generation += 1;
    _cached = null;
    _cachedRevision = -1;
    _inflight = null;
  }
}

// 表示链上已确认的公开CID与账户绑定。 / Indicates that the public CID that has been confirmed on the chain is bound to the account.

/// 链上已确认的公开身份绑定；不含任何钱包或数据秘密。 / Confirmed public identity binding on the chain; does not contain any wallet or data secrets.
final class IdentityBinding implements MembershipBinding {
  const IdentityBinding({
    required this.genesisHash,
    required this.cidNumber,

    required this.accountId,
    this.chainId,
    this.walletAccounts,
    this.realNameIdentity,
  });
  @override
  final String genesisHash;
  final String? chainId;
  @override
  final String cidNumber;
  @override
  final String accountId;

  /// 身份绑定名单按主、副账户排列，独立于用户手动选择的钱包顺序。
  final List<String>? walletAccounts;
  /// 服务端确认的实名展示状态。空值表示没有核验结果。
  final bool? realNameIdentity;

  IdentityBinding _withRealNameIdentity(bool? value) => IdentityBinding(
    genesisHash: genesisHash,
    chainId: chainId,
    cidNumber: cidNumber,
    accountId: accountId,
    walletAccounts: walletAccounts,
    realNameIdentity: value,
  );

  @override
  ServiceUserIdentity? get userIdentity {
    final chain = chainId;
    if (chain == null) return null;
    return ServiceUserIdentity(
      cidNumber: cidNumber,
      chainId: chain,
      genesisHash: genesisHash,
    );
  }

  static final _hash = RegExp(r'^0x[0-9a-f]{64}$');
  void validate() {
    final accounts = walletAccounts;
    if (!_hash.hasMatch(genesisHash) ||
        userIdentity?.isValid == false ||
        (realNameIdentity != null && chainId == null) ||
        !isCitizenAccountId(accountId) ||
        !RegExp(r'^[!-9;-~]{1,32}$').hasMatch(cidNumber) ||
        (accounts != null &&
            (chainId == null ||
                (accounts.length != 1 && accounts.length != 3) ||
                !accounts.every(isCitizenAccountId) ||
                accounts.toSet().length != accounts.length ||
                !accounts.contains(accountId)))) {
      throw const FormatException('公开身份绑定格式无效');
    }
  }

  Map<String, Object> toJson() => {
    'genesis_hash': genesisHash,
    'chain_id': ?chainId,
    'cid_number': cidNumber,

    'account_id': accountId,
  };

  Map<String, Object> _storedJson() => {
    ...toJson(),
    'wallet_accounts': ?walletAccounts,
    'real_name_identity': ?realNameIdentity,
  };
  static IdentityBinding? fromJson(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic>) return null;
      final accounts = value['wallet_accounts'];
      final realName = value['real_name_identity'];
      if (value.length !=
              3 + (value.containsKey('chain_id') ? 1 : 0) +
                  (value.containsKey('wallet_accounts') ? 1 : 0) +
                  (value.containsKey('real_name_identity') ? 1 : 0) ||
          (value.containsKey('chain_id') && value['chain_id'] is! String) ||
          (value.containsKey('real_name_identity') && realName is! bool) ||
          value['genesis_hash'] is! String ||
          value['cid_number'] is! String ||
          value['account_id'] is! String ||
          (value.containsKey('wallet_accounts') &&
              (accounts is! List || accounts.any((item) => item is! String)))) {
        return null;
      }
      final binding = IdentityBinding(
        genesisHash: value['genesis_hash'] as String,
        chainId: value['chain_id'] as String?,
        cidNumber: value['cid_number'] as String,

        accountId: value['account_id'] as String,
        walletAccounts: accounts is List
            ? List<String>.unmodifiable(accounts)
            : null,
        realNameIdentity: realName as bool?,
      );
      binding.validate();
      return binding;
    } on FormatException {
      return null;
    }
  }
}

// 声明用户模块的聊天、支付、主页和联系人选择导航意图。 / Declare the chat, payment, homepage and contact selection navigation intentions of the user module.

typedef DirectChatOpener =
    Future<void> Function(
      BuildContext context, {
      required String peerUserId,
      required String title,
    });

// 用户模块只描述用户动作，具体聊天和支付页面由根App装配。 / The user module only describes the user's actions, and the specific chat and payment pages are assembled by the root App.
final class UserNavigation {
  const UserNavigation({
    required this.openDirectChat,
    required this.openTransfer,
    required this.onChatBindingChanged,
    required this.clearChatHistory,
    required this.clearPublishedPosts,
    required this.profileContent,
  });
  final DirectChatOpener openDirectChat;
  final Future<void> Function(BuildContext context, {required String cidNumber})
  openTransfer;
  final Future<void> Function(IdentityBinding binding) onChatBindingChanged;
  final Future<void> Function({
    required String userId,
    required String accountId,
  })
  clearChatHistory;
  final Future<int> Function(String cidNumber) clearPublishedPosts;
  final UserProfileContent Function(CitizenProfileApi api) profileContent;

  static Future<void> convergeChatBinding(
    BuildContext context,
    IdentityBinding binding, {
    required bool existingOnly,
  }) async {
    if (existingOnly) return;
    await context.read<UserNavigation>().onChatBindingChanged(binding);
  }
}

/// 通讯录页使用模式。 / The usage mode of the address book page.
enum ContactPickMode {
  /// 常规浏览:点联系人进主页,卡片带「转账/私信/改名/删除」操作菜单。 / General browsing: Click the contact person to enter the homepage, and the card has a "transfer/private message/name change/delete" operation menu.
  browse,

  /// 选收款人(交易页发起):点联系人即返回公民号，由调用方选择收款人。 / Select the payee (initiated by the transaction page): Click the contact person to return to the citizen number, and the caller selects the payee.
  pickForTransfer,

  /// 发起聊天内嵌多选列表；只交付选中联系人，不负责打开聊天。 / Launch a chat embedded multiple-choice list; only deliver selected contacts, not responsible for opening the chat.
  pickForChat,
}

// 协调公开身份存储、设备授权、账户切换及所属记录清理。 / Coordinate public identity storage, device authorization, account switching and belonging record cleaning.

// 协调公开身份、换绑后的服务端同步、MLS设备授权及所属记录清理。 / Coordinate the disclosure of identity, server-side synchronization after tying, MLS device authorization and record cleaning.

typedef AppBindingReceipt = ({String txHash, String blockHash, String signer});
typedef UserRegistrationChain = ({
  String chainId,
  String genesisHash,
  AppBindingReceipt? bindingTransaction,
});

typedef AccountMlsDeviceRegistrar = Future<void> Function({
  required ServiceUserIdentity user,
  required String accountId,
  UserRegistrationChain? createUser,
  required Future<String> Function({
    required Uint8List payload,
    required Uint8List signingMessage,
    required String publicKey,
    required int issuedAtMillis,
  })
  signBinding,
});
typedef ColdMlsDeviceBindingSigner = Future<String> Function({
  required IdentityBinding binding,
  required Uint8List payload,
  required Uint8List signingMessage,
  required String publicKey,
  required int issuedAtMillis,
});

/// 协调公开身份、MLS设备绑定同步与所属记录清理；钱包能力仍归CitizenSDK。 / Coordinate public identity, MLS device binding synchronization and belonging record cleaning; wallet capability still belongs to CitizenSDK.
interface class AccountSecurityService {
  AccountSecurityService({
    CitizenSdk? wallet,
    CitizenSdkOperation<CitizenWalletState> Function()? getWalletState,
    CitizenSdk? signing,
    PayloadSigner? payloadSigner,
    required AccountMlsDeviceRegistrar mlsDeviceRegistrar,
    required ColdMlsDeviceBindingSigner coldMlsDeviceBindingSigner,
    required Future<void> Function(Iterable<String>) removeOffbankBalances,
    required Future<void> Function(String) clearOffbankBinding,
    PublicIdentityRecordStore? blobStore,
  }) : _getWalletState =
           getWalletState ??
           wallet?.getWalletState ??
           (() => throw StateError('未配置getWalletState')),
       _signing = signing ?? wallet,
       _payloadSigner = payloadSigner,
       _mlsDeviceRegistrar = mlsDeviceRegistrar,
       _coldMlsDeviceBindingSigner = coldMlsDeviceBindingSigner,
       _removeOffbankBalances = removeOffbankBalances,
       _clearOffbankBinding = clearOffbankBinding,
       _records = blobStore ?? SystemPublicIdentityRecordStore() {
    _bindings = PublicIdentityStore(_records);
  }
  final CitizenSdkOperation<CitizenWalletState> Function() _getWalletState;
  final CitizenSdk? _signing;
  final PayloadSigner? _payloadSigner;
  final AccountMlsDeviceRegistrar _mlsDeviceRegistrar;
  final ColdMlsDeviceBindingSigner _coldMlsDeviceBindingSigner;
  final Future<void> Function(Iterable<String>) _removeOffbankBalances;
  final Future<void> Function(String) _clearOffbankBinding;
  final PublicIdentityRecordStore _records;
  late final PublicIdentityStore _bindings;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final Map<String, Future<void>> _registrationFlights = {};
  static const _pendingCleanup = 'identity.account_cleanup';

  void notifyIdentityBindingChanged() => revision.value++;
  void notifyDefaultAccountChanged() => revision.value++;
  Future<CitizenWalletStateAccount?> _account(String accountId) async {
    for (final account in (await _getWalletState().result).accounts) {
      if (account.accountId == accountId) return account;
    }
    return null;
  }

  /// 完整公开同步可延后通知，待绑定和展示均收尾后由调用方统一广播一次。 / Complete public synchronization may defer notifications until both binding and display are complete, allowing the caller to broadcast once.
  Future<void> activateIdentityBinding({
    required String genesisHash,
    required String cidNumber,

    String? chainId,
    required String accountId,
    bool notify = true,
    List<String> finalizedAccounts = const [],
  }) async {
    final network = _signing?.network;
    final next = IdentityBinding(
      genesisHash: genesisHash,
      chainId:
          chainId ??
          (network?.genesisHash == genesisHash ? network?.chainId : null),
      cidNumber: cidNumber,
      accountId: accountId,
      walletAccounts:
          finalizedAccounts.isEmpty || (chainId ?? network?.chainId) == null
          ? null
          : List.unmodifiable(finalizedAccounts),
    );
    next.validate();
    if (await _account(accountId) == null) {
      throw const AccountSecurityException('当前绑定账户不在本机钱包中');
    }
    final old = await _bindings.readForCid(
      cidNumber,
      chainId: next.chainId,
      genesisHash: next.genesisHash,
    );
    if (old != null &&
        jsonEncode(old.toJson()) == jsonEncode(next.toJson()) &&
        (finalizedAccounts.isEmpty ||
            listEquals(old.walletAccounts, finalizedAccounts))) {
      return;
    }
    await _bindings.activate(next, finalizedAccounts: finalizedAccounts);
    if (notify) notifyIdentityBindingChanged();
  }

  Future<IdentityBinding?> readIdentityBindingForCid(String cid) async {
    final network = _signing?.network;
    return _withRegistrationChain(
      await _bindings.readForCid(
        cid,
        chainId: network?.chainId,
        genesisHash: network?.genesisHash,
      ),
    );
  }

  Future<IdentityBinding?> readIdentityBindingForAccountId(
    String accountId,
  ) async {
    final network = _signing?.network;
    return _withRegistrationChain(
      await _bindings.readForAccountId(
        accountId,
        chainId: network?.chainId,
        genesisHash: network?.genesisHash,
      ),
    );
  }

  IdentityBinding? _withRegistrationChain(IdentityBinding? binding) {
    final network = _signing?.network;
    if (binding == null ||
        binding.chainId != null ||
        network == null ||
        network.genesisHash != binding.genesisHash) {
      return binding;
    }
    return IdentityBinding(
      genesisHash: binding.genesisHash,
      chainId: network.chainId,
      cidNumber: binding.cidNumber,

      accountId: binding.accountId,
    );
  }

  Future<IdentityBinding> identityBindingForAccountId(String accountId) async {
    final value = await readIdentityBindingForAccountId(accountId);
    if (value == null) throw const AccountSecurityException('当前身份公开绑定尚未确认');
    return value;
  }

  String _owner(IdentityBinding b) => jsonEncode(b.toJson());
  Future<void> _requireCurrent(IdentityBinding binding, int generation) async {
    final current = _withRegistrationChain(
      await _bindings.readForCid(
        binding.cidNumber,
        chainId: binding.chainId,
        genesisHash: binding.genesisHash,
      ),
    );
    if (revision.value != generation ||
        current == null ||
        _owner(current) != _owner(binding) ||
        await _account(binding.accountId) == null) {
      throw const AccountSecurityException(
        '登记期间身份已变化',
        code: 'identityChanged',
      );
    }
  }

  /// 换绑后的同一设备复用既有接口；服务端确认后保存本机完成记录。 / The same device after rebinding reuses the existing interface; the server confirms and saves the completion record of the machine.
  Future<bool> synchronizeMlsBinding(IdentityBinding binding) async {
    try {
      binding.validate();
      final generation = revision.value;
      await _requireCurrent(binding, generation);
      final key = 'mls.binding.sync:${Uri.encodeComponent(binding.cidNumber)}';
      final owner = _owner(binding);
      final previous = await _records.read(key);
      if (previous == owner) return true;
      await registerMlsDeviceForBinding(binding);
      await _requireCurrent(binding, generation);
      if (!await _records.compareAndSet(key, expected: previous, next: owner)) {
        return await _records.read(key) == owner;
      }
      return await _records.read(key) == owner;
    } on Object {
      // 未确认不标记成功。下次会话先查服务端设备状态，重新登记才需要新授权。
      return false;
    }
  }

  /// 明确未登记或已确认换绑时复用；并发请求合并，不派生其他材料。 / Reuse this when nonregistration is explicit or rebinding is confirmed; coalesce concurrent requests without deriving other material.
  Future<void> registerMlsDeviceForBinding(
    IdentityBinding binding, {
    UserRegistrationChain? createUser,
    bool userInitiated = false,
  }) {
    binding.validate();
    if (createUser != null && createUser.genesisHash != binding.genesisHash) {
      throw const AccountSecurityException('服务端用户登记链与绑定不一致');
    }
    final user = binding.userIdentity;
    if (user == null ||
        !user.isValid ||
        (createUser != null && user.chainId != createUser.chainId)) {
      throw const AccountSecurityException('设备登记缺少完整登记链');
    }
    final key = jsonEncode([
      user.toJson(),
      binding.accountId,
      createUser?.bindingTransaction?.txHash,
    ]);
    final existing = _registrationFlights[key];
    if (existing != null) return existing;
    late final Future<void> created;
    created =
        _register(
          binding,
          user,
          createUser: createUser,
          userInitiated: userInitiated,
        ).whenComplete(() {
          if (identical(_registrationFlights[key], created)) {
            _registrationFlights.remove(key);
          }
        });
    _registrationFlights[key] = created;
    return created;
  }

  Future<void> _register(
    IdentityBinding binding,
    ServiceUserIdentity user, {
    UserRegistrationChain? createUser,
    required bool userInitiated,
  }) async {
    final generation = revision.value;
    await _requireCurrent(binding, generation);
    final account = (await _account(binding.accountId))!;
    await _mlsDeviceRegistrar(
      user: user,
      accountId: binding.accountId,
      createUser: createUser,
      signBinding:
          ({
            required payload,
            required signingMessage,
            required publicKey,
            required issuedAtMillis,
          }) async {
            await _requireCurrent(binding, generation);
            // 尝试归属实际设备公钥；新设备不能被上一设备的尝试永久阻断。 / Try to attribute the actual device public key; the new device cannot be permanently blocked by the previous device's attempt.
            final attempt = 'mls.registration.attempt:${_owner(binding)}';
            final previousAttempt = createUser == null
                ? await _records.read(attempt)
                : null;
            if (createUser == null &&
                ((!userInitiated &&
                        (previousAttempt == 'attempted' ||
                            previousAttempt == publicKey)) ||
                    !await _records.compareAndSet(
                      attempt,
                      expected: previousAttempt,
                      next: publicKey,
                    ) ||
                    await _records.read(attempt) != publicKey)) {
              throw const AccountSecurityException(
                '首次登记授权已尝试，不能自动重复',
                code: 'authenticationRequired',
              );
            }
            await _requireCurrent(binding, generation);
            try {
              final String signature;
              if (account.signMode == CitizenWalletSignMode.hot) {
                // 使用既有钱包签署接口完成已批准的0x1C MLS设备登记授权。 / Use the existing wallet signing interface to complete the approved 0x1C MLS device registration authorization.
                final Uint8List signed;
                if (_payloadSigner != null) {
                  signed = await _payloadSigner(
                    binding.accountId,
                    signingMessage,
                    CitizenQrActions.mlsDeviceBind,
                    null,
                  );
                } else {
                  final result = await _signing!
                      .beginSigning(
                        CitizenSigningIntent(
                          accountId: binding.accountId,
                          payload: signingMessage,
                          transform: CitizenSigningTransform.raw(),
                        ),
                      )
                      .result;
                  if (result is! CitizenSigningCompleted ||
                      result.accountId != binding.accountId) {
                    throw const AccountSecurityException(
                      'MLS登记钱包授权无效',
                      code: 'integrity',
                    );
                  }
                  signed = result.signature;
                }
                // 无论结果来源，SDK仍核验签名；业务函数不能授予虚假成功权限。 / Regardless of the source of the result, the SDK still checks the signature verification name; the business function cannot grant false success permission.
                if (!await CitizenSdk.verify(
                  accountId: binding.accountId,
                  signature: signed,
                  payload: signingMessage,
                )) {
                  throw const AccountSecurityException(
                    'MLS登记钱包授权无效',
                    code: 'integrity',
                  );
                }
                signature = '0x${bytesToHex(signed)}';
              } else {
                signature = await _coldMlsDeviceBindingSigner(
                  binding: binding,
                  payload: payload,
                  signingMessage: signingMessage,
                  publicKey: publicKey,
                  issuedAtMillis: issuedAtMillis,
                );
              }
              await _requireCurrent(binding, generation);
              return signature;
            } on Object catch (error) {
              final cancelled =
                  error is CitizenSdkException &&
                      (error.code ==
                              CitizenSdkErrorCode.authenticationCancelled ||
                          error.code == CitizenSdkErrorCode.cancelled) ||
                  error is AccountSecurityException &&
                      error.code == 'authenticationCancelled';
              // 这里只捕获签名回调尚未交付的明确取消；已签回执和未知失败绝不删除。 / Only the clear cancellation of the signature callback that has not been delivered here; the signed receipt and unknown failure will never be deleted.
              if (cancelled &&
                  createUser == null &&
                  !await _records.compareAndSet(
                    attempt,
                    expected: publicKey,
                    next: previousAttempt,
                  )) {
                throw const AccountSecurityException(
                  '设备授权取消状态保存失败，请重试',
                  code: 'device_proof_storage',
                );
              }
              rethrow;
            }
          },
    );
    await _requireCurrent(binding, generation);
  }

  /// 钱包现有删除流程的准备记录；这里只登记公开范围，不删除钱包私钥。 / The preparation record of the existing deletion process of the wallet; only the public scope is registered here, and the wallet private key is not deleted.
  Future<void> prepareAccountCleanup({
    required List<String> accountIds,
    required Set<int> walletIndexes,
    required bool deleteWalletWideKey,
  }) async {
    if (accountIds.isEmpty) return;
    if (deleteWalletWideKey && walletIndexes.length != 1) {
      throw const AccountSecurityException('整钱包清理必须只包含一个wallet_index');
    }
    final value = jsonEncode({
      'account_ids': accountIds,
      'wallet_indices': walletIndexes.toList()..sort(),
      'delete_wallet_wide_key': deleteWalletWideKey,
    });
    final old = await _records.read(_pendingCleanup);
    if (old != null && old != value) {
      throw const AccountSecurityException('已有其他账户清理未完成');
    }
    if (!await _records.compareAndSet(
      _pendingCleanup,
      expected: old,
      next: value,
    )) {
      throw const AccountSecurityException('账户清理范围并发变化');
    }
  }

  Future<bool> get hasPendingAccountCleanup async =>
      await _records.read(_pendingCleanup) != null;
  Future<void> reconcileAccountCleanup({CitizenWalletState? receipt}) async {
    final raw = await _records.read(_pendingCleanup);
    if (raw == null) return;
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.length != 3 ||
        value['account_ids'] is! List ||
        value['wallet_indices'] is! List ||
        value['delete_wallet_wide_key'] is! bool) {
      throw const AccountSecurityException('清理范围损坏');
    }
    final ids = (value['account_ids'] as List).cast<String>().toSet();
    final indexes = (value['wallet_indices'] as List).cast<int>().toSet();
    final state = receipt ?? await _getWalletState().result;
    if (!state.isRemovalSettled(ids, indexes)) {
      throw const AccountSecurityException('钱包安全清理尚未完成');
    }
    // 跨重启或清理失败后重试时，SDK 和 App 各清除所属余额。 / When restarting or retrying after cleaning failure, the SDK and App will each clear the balance.
    if (receipt == null) {
      final signing = _signing;
      await Future.wait<void>([
        if (signing != null) signing.balances.remove(ids),
        _removeOffbankBalances(ids),
      ]);
    }
    for (final binding in await _bindings.readAll()) {
      if (ids.contains(binding.accountId)) {
        await _clearPublicBinding(binding);
      }
    }
    for (final id in ids) {
      await UserIsar.instance.deleteWalletLocalHistory(id);
      await _clearOffbankBinding(id);
    }
    await Admin.removeAccounts(ids);
    if (!await _records.compareAndSet(_pendingCleanup, expected: raw)) {
      throw const AccountSecurityException('清理范围已变化');
    }
    notifyIdentityBindingChanged();
  }

  Future<void> cancelAccountCleanup() => _records.delete(_pendingCleanup);
  Future<void> _clearPublicBinding(IdentityBinding binding) async {
    await _records.delete(
      deviceRegistrationProofKey(
        binding.cidNumber,
        binding.accountId,
      ),
    );
    await _records.delete('mls.registration.attempt:${_owner(binding)}');
    await _records.delete(
      'mls.binding.sync:${Uri.encodeComponent(binding.cidNumber)}',
    );
    await _bindings.clear(binding);
  }

  /// 既有全量擦除仅清App所属公开记录；真正MLS状态由SDK已有擦除入口承担。 / There is a full amount of erasure and only the public records belonging to the App; the real MLS status is borne by the SDK that has already been erased.
  Future<void> wipeAllDeviceMaterial() async {
    for (final binding in await _bindings.readAll()) {
      await _clearPublicBinding(binding);
    }
    await _records.delete(_pendingCleanup);
    // 全量设备擦除也撤销本机注册恢复能力；删除失败不得继续报告成功。 / All-volume device erasure also revokes the local registration recovery ability; failure to delete cannot continue to report success.
    await SystemProtectedRecordStore.registration.deleteAll();
    if ((await SystemProtectedRecordStore.registration.readAll()).isNotEmpty) {
      throw StateError("注册恢复记录未完全擦除");
    }
    await SystemProtectedStorage.eraseObsoleteDataMaterial();
    notifyIdentityBindingChanged();
  }

  void dispose() => revision.dispose();
}

// 原子保存公开绑定和当前设备钱包授权回执，校验属主及CAS修订。 / Atomically save the public binding and the current device's wallet-authorization receipt, checking ownership and the CAS revision.

/// 这里只允许公开绑定和钱包授权签名回执；不是秘密或密钥存储。 / Only public binding and wallet authorization signature receipts are allowed here; not secret or key storage.
abstract interface class PublicIdentityRecordStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  });
}

final class SystemPublicIdentityRecordStore
    implements PublicIdentityRecordStore {
  SystemPublicIdentityRecordStore([SystemProtectedRecordStore? records])
    : _publicRecords = records ?? SystemProtectedRecordStore.identity;
  final SystemProtectedRecordStore _publicRecords;
  @override
  Future<String?> read(String key) => _publicRecords.read(key);
  @override
  Future<void> write(String key, String value) =>
      _publicRecords.write(key, value);
  @override
  Future<void> delete(String key) => _publicRecords.delete(key);
  @override
  Future<bool> compareAndSet(
    String key, {
    required String? expected,
    String? next,
  }) => _publicRecords.compareAndSet(key, expected: expected, next: next);
}

/// 同绑定只保存当前实际设备回执；替换必须CAS，旧设备签名不能用于新公钥。 / The same binding only saves the current actual device receipt; the replacement must be CAS, and the old device signature cannot be used for the new public key.
String deviceRegistrationProofKey(
  String cidNumber,
  String accountId, {
  UserRegistrationChain? createUser,
}) {
  final key =
      'mls.registration:${Uri.encodeComponent(cidNumber)}:$accountId';
  return createUser == null
      ? key
      : '$key:${Uri.encodeComponent(createUser.chainId)}:${createUser.genesisHash}:${createUser.bindingTransaction?.txHash ?? ''}';
}

final class PublicIdentityStore {
  PublicIdentityStore(this._publicRecords);
  final PublicIdentityRecordStore _publicRecords;
  static const _publicBindings = 'identity.bindings';
  static Map<String, IdentityBinding> _decode(
    String? raw, {
    IdentityBinding? confirmed,
  }) {
    if (raw == null) return {};
    final List<dynamic> values;
    try {
      final value = jsonDecode(raw);
      if (value is! List) throw const FormatException('公开绑定记录损坏');
      values = value;
    } on FormatException {
      if (confirmed == null) rethrow;
      AppLog.failure(stage: 'identity', code: 'shape', operation: 'identity');
      return {};
    }
    final result = <String, IdentityBinding>{};
    final duplicates = <String>{};
    var invalidEntry = false;
    for (final item in values) {
      // 已确认的用户以服务端回执重建。其他绑定仅保留有效且唯一的缓存项。
      final matchesReceipt = confirmed != null &&
          item is Map<String, dynamic> &&
          item['cid_number'] == confirmed.cidNumber &&
          item['genesis_hash'] == confirmed.genesisHash &&
          (item['chain_id'] == null ||
              item['chain_id'] == confirmed.chainId);
      final binding = IdentityBinding.fromJson(jsonEncode(item));
      if (matchesReceipt &&
          (binding == null || binding.chainId != confirmed.chainId)) {
        continue;
      }
      if (binding == null) {
        if (confirmed == null) throw const FormatException('公开绑定属主不一致');
        invalidEntry = true;
        continue;
      }
      final key = _key(binding);
      if (duplicates.contains(key)) continue;
      if (result.containsKey(key)) {
        if (confirmed == null) throw const FormatException('公开绑定属主不一致');
        duplicates.add(key);
        result.remove(key);
        continue;
      }
      result[key] = binding;
    }
    if (invalidEntry) {
      AppLog.failure(stage: 'identity', code: 'type', operation: 'identity');
    }
    if (duplicates.isNotEmpty) {
      AppLog.failure(
        stage: 'identity',
        code: 'identity_binding_conflict',
        operation: 'identity',
      );
    }
    return result;
  }

  Future<Map<String, IdentityBinding>> _read() async =>
      _decode(await _publicRecords.read(_publicBindings));

  static String _key(IdentityBinding binding) =>
      jsonEncode([binding.cidNumber, binding.chainId, binding.genesisHash]);

  bool _scope(IdentityBinding binding, String? chainId, String? genesisHash) =>
      (genesisHash == null || binding.genesisHash == genesisHash) &&
      (chainId == null ||
          binding.chainId == null ||
          binding.chainId == chainId);

  IdentityBinding? _unique(Iterable<IdentityBinding> values) {
    if (values.length > 1) throw StateError('公开绑定缺少唯一登记链');
    return values.isEmpty ? null : values.single;
  }

  Future<IdentityBinding?> readForCid(
    String cid, {
    String? chainId,
    String? genesisHash,
  }) async => _unique(
    (await _read()).values.where(
      (binding) =>
          binding.cidNumber == cid && _scope(binding, chainId, genesisHash),
    ),
  );

  Future<IdentityBinding?> readForAccountId(
    String accountId, {
    String? chainId,
    String? genesisHash,
  }) async => _unique(
    (await _read()).values.where(
      (binding) =>
          binding.accountId == accountId &&
          _scope(binding, chainId, genesisHash),
    ),
  );

  Future<List<IdentityBinding>> readAll() async =>
      (await _read()).values.toList(growable: false);
  Future<void> _update(
    void Function(Map<String, IdentityBinding>) mutate, {
    IdentityBinding? confirmed,
    Future<void> Function()? requireCurrent,
  }) async {
    for (var attempt = 0; attempt < 16; attempt++) {
      final raw = await _publicRecords.read(_publicBindings);
      final decoded = _decode(raw, confirmed: confirmed);
      mutate(decoded);
      await requireCurrent?.call();
      if (await _publicRecords.compareAndSet(
        _publicBindings,
        expected: raw,
        next: jsonEncode(decoded.values.map((b) => b._storedJson()).toList()),
      )) {
        return;
      }
    }
    throw StateError('公开绑定并发提交失败');
  }

  Future<IdentityBinding> _restore(
    IdentityBinding confirmed,
    Future<void> Function() requireCurrent,
  ) async {
    confirmed.validate();
    var saved = confirmed;
    try {
      await _update(
        (values) {
          final key = _key(confirmed);
          final old = values[key];
          final oldStatus = old?.accountId == confirmed.accountId
              ? old?.realNameIdentity
              : null;
          // 同一有效 CID 的实名是终态，迟到的匿名或未知回执不能覆盖它。
          final status = oldStatus == true
              ? true
              : confirmed.realNameIdentity ?? oldStatus;
          saved = confirmed._withRealNameIdentity(status);
          values[key] = saved;
        },
        confirmed: confirmed,
        requireCurrent: requireCurrent,
      );
      return saved;
    } on FormatException {
      // 外层保护记录失败必须保留原文件，避免丢失同文件的设备授权回执。
      AppLog.failure(stage: 'identity', code: 'format', operation: 'store');
      rethrow;
    }
  }

  Future<void> activate(
    IdentityBinding next, {
    List<String> finalizedAccounts = const [],
  }) async {
    next.validate();
    await _update((values) {
      final key = _key(next);
      final legacy = next.chainId == null
          ? null
          : values.values
                .where(
                  (row) =>
                      row.cidNumber == next.cidNumber &&
                      row.chainId == null &&
                      row.genesisHash == next.genesisHash,
                )
                .firstOrNull;
      if (finalizedAccounts.isNotEmpty &&
          !finalizedAccounts.contains(next.accountId)) {
        throw StateError('当前钱包不在最终区块的绑定名单中');
      }
      if (legacy != null) values.remove(_key(legacy));
      values[key] =
          finalizedAccounts.isEmpty || next.chainId == null
                ? next
                : IdentityBinding(
                    genesisHash: next.genesisHash,
                    chainId: next.chainId,
                    cidNumber: next.cidNumber,
                    accountId: next.accountId,
                    walletAccounts: List.unmodifiable(finalizedAccounts),
                    realNameIdentity:
                        next.realNameIdentity ?? values[key]?.realNameIdentity,
                  )
            ..validate();
    });
  }

  Future<void> clear(IdentityBinding binding) => _update((values) {
    values.remove(_key(binding));
  });
}

// 把通用用户能力交给会员包，身份与会话仍使用应用现有入口。

final class UserMembershipHost implements MembershipHost {
  const UserMembershipHost();

  @override
  MembershipClient client() => SquareApiClient();

  @override
  MembershipSessionProvider? session(BuildContext context) =>
      context.read<SquareSessionProvider?>();

  @override
  MembershipUserContext? user(BuildContext context) =>
      context.read<CurrentUserContext?>();

  @override
  ValueListenable<int>? revision(BuildContext context) =>
      context.read<AccountSecurityService?>()?.revision;

  @override
  Future<({bool ready, bool unregistered, String? cidNumber})> resolveCid(
    BuildContext context,
  ) async {
    final decision = await context.read<CidBusinessGate?>()?.resolve();
    return (
      ready: decision?.status == CidBusinessStatus.ready,
      unregistered: decision?.status == CidBusinessStatus.unregistered,
      cidNumber: decision?.cidNumber,
    );
  }

  @override
  Future<MembershipSessionResolution> resolveAction(
    BuildContext context,
    MembershipSessionProvider provider,
  ) => resolveCitizenSessionForAction(
    context,
    provider: provider as SquareSessionProvider,
  );

  @override
  String sessionError(Object error) =>
      SquareSessionResolution.fromError(error).message;

  @override
  Future<bool> register(BuildContext context) =>
      startCidRegistrationFlow(context);

  @override
  Future<bool> ensureRegistered(BuildContext context) =>
      ensureCidRegisteredOrPrompt(context);

  @override
  Widget registration({
    required String description,
    required VoidCallback onRegistered,
  }) => IdentityRegisterGuide(
    description: description,
    onRegistered: onRegistered,
  );

  @override
  Widget badge({
    Key? key,
    required String? level,
    required String tooltip,
    double? size,
    String? cidNumber,
    String? cidLevel,
  }) {
    final userStyle = identityBadgeStyle(
      cidNumber: cidNumber,
      cidLevel: cidLevel,
      memberLevel: level,
      membergateActive: true,
    );
    return IdentityBadge(
      key: key,
      style:
          userStyle ??
          IdentityBadgeStyle(
            color:
                membershipTierColor(level) ??
                AppTheme.identityBadgeWithoutMembership,
            memberLevel: level,
          ),
      tooltip: userStyle == null ? tooltip : identityBadgeLabel(userStyle),
      size: size ?? 24,
    );
  }
}

/// 创作者操作使用用户包既有的会话及 MLS 请求传输。
final class UserCreatorHost implements CreatorHost {
  const UserCreatorHost();

  @override
  Future<SquareSession?> session(BuildContext context) async =>
      context.read<SquareSessionProvider?>()?.ensureContactSession();

  @override
  ValueListenable<int>? revision(BuildContext context) =>
      context.read<AccountSecurityService?>()?.revision;

  @override
  Future<Map<String, dynamic>> request(
    SquareSession session, String method, String path, {Map<String, Object?>? body}
  ) async {
    final client = SquareApiClient();
    try {
      return await switch (method) {
        'GET' => client.getProtectedJson(path, session: session),
        'POST' => client.postProtectedJson(path, body!, session: session),
        'PUT' => client.putProtectedJson(path, body!, session: session),
        _ => throw UnsupportedError(method),
      };
    } finally {
      client.close();
    }
  }
}
