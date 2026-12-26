// 装配「我的」与设置页面，处理资料、账户和隐私入口。

import 'package:citizen_creator/creator.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizenapp/main.dart' show AppLanguage;
import 'package:citizen_system/format.dart';
import 'package:provider/provider.dart';
import 'package:citizen_system/sdk.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:citizen_system/log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:local_auth/local_auth.dart';




import 'package:citizen_storage/user.dart';
import 'package:citizenapp/security.dart';
import 'package:citizen_system/security.dart';
import 'package:language/language.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_system/update.dart';
import 'package:citizen_wallet/account.dart' show WalletTab;

// 展示我的资料和设置，管理隐私、黑名单、首页偏好及账户相关导航。 / Display my profile and settings, manage privacy, blacklist, homepage preferences and account-related navigation.

class MyTab extends StatefulWidget {
  const MyTab({
    super.key,
    this.showSettingsUpdateDot = false,
    this.wallet,
    this.walletStateReader,
    this.badgeSnapshotStore,
    this.profileApi,
    this.profileCache,
    this.profileMediaCache,
    this.sessionProvider,
    this.squareApi,
    this.subscriptionService,
    this.creatorService,
    this.currentUserContext,
    this.selectedTab,
  });

  static const int tabIndex = 4;
  final bool showSettingsUpdateDot;
  final CitizenSdk? wallet;
  final CitizenSdkOperation<CitizenWalletState> Function()? walletStateReader;
  final IdentityBadgeSnapshotStore? badgeSnapshotStore;
  final CitizenProfileApi? profileApi;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquareSessionProvider? sessionProvider;
  final SquareApiClient? squareApi;
  final SubscriptionService? subscriptionService;
  final CreatorService? creatorService;
  final CurrentUserContext? currentUserContext;
  final ValueListenable<int>? selectedTab;

  @override
  State<MyTab> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<MyTab> {
  late final CitizenSdk _wallet;
  late final IdentityBadgeSnapshotStore _badgeSnapshotStore;
  late final CitizenProfileApi _profileApi;
  late final CitizenProfileCache _profileCache;
  late final CitizenProfileMediaCache _profileMediaCache;
  late final SquareSessionProvider _sessionProvider;

  CitizenWalletStateAccount? _defaultWallet;
  IdentityBinding? _memberBinding;
  SquareMembershipState? _memberDisplay;
  String? _defaultWalletIdentityLevel;
  CitizenProfile? _publicProfile;
  CitizenProfileMediaSnapshot _publicProfileMedia =
      const CitizenProfileMediaSnapshot();

  /// 云端业务资源预检与交易确认。 / Pre-inspection of cloud business resources and transaction confirmation.
  late final SubscriptionService _subscriptionService;
  late final CurrentUserContext _currentUserContext;
  AccountSecurityService? _accountSecurity;
  bool _dependenciesReady = false;

  /// _loadState 世代号：本地钱包、资料和徽章快照并发重载时，旧结果 / The _loadState generation: when local wallet, profile, and badge snapshots reload concurrently, old results
  /// 不得覆盖新默认钱包。 / The new default wallet must not be overwritten.
  int _loadGeneration = 0;

  /// 身份账户 ID 来自当前默认账户的本机绑定；普通“我的”页面不读取链。 / The identity account ID comes from the local binding of the current default account; the ordinary "My" page does not read the chain.
  String _identityAccountId = '';

  /// 当前身份永久 CID；徽章、公开资料和业务数据都以它作为归属主键。 / The current identity is permanent CID; badges, public information and business data all take it as the primary key.
  String _identityCidNumber = '';

  /// 用户身份账户 ID（展示口径）= 当前身份账户（CID 绑定账户，非恒账户0）。 / User identity account ID (display caliber) = current identity account (CID binding account, non-permanent account 0).
  String get _communicationAccountId => _identityAccountId;

  /// 公开昵称唯一真源是 CID 资料的 display_name；资料尚未缓存时稳定兜底。 / The sole source of truth for the public nickname is display_name in the CID profile; use a stable fallback while the profile is not cached.
  /// 本机 walletName 只用于钱包列表，绝不进入此展示链路。 / This walletName is only used for the wallet list, and never enter this display link.
  String get _nickname => ProfilePresentation.forIdentityKey(
    _publicProfile?.cidNumber ?? _communicationAccountId,
  ).resolveDisplayName(publicName: _publicProfile?.displayName);

  String? get _identityLabel => switch (_defaultWalletIdentityLevel) {
    'candidate' => '竞选身份',
    'voting' => '投票身份',
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    _badgeSnapshotStore =
        widget.badgeSnapshotStore ?? IdentityBadgeSnapshotStore();
    _profileApi = widget.profileApi ?? CitizenProfileApi();
    _profileCache = widget.profileCache ?? const CitizenProfileCache();
    _profileMediaCache = widget.profileMediaCache ?? CitizenProfileMediaCache();
    CitizenProfileCache.revision.addListener(_onPublicProfileChanged);
    IdentityBadgeSnapshotStore.revision.addListener(_onIdentitySnapshotChanged);
    widget.selectedTab?.addListener(_onTabSelected);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final injectedWallet = widget.wallet;
    final injectedSession = widget.sessionProvider;
    final injectedSubscription = widget.subscriptionService;
    final injectedCurrentUser = widget.currentUserContext;
    if ((injectedWallet != null || widget.walletStateReader != null) &&
        injectedSession != null &&
        injectedSubscription != null &&
        injectedCurrentUser != null) {
      _wallet = injectedWallet ?? context.read<CitizenSdk>();
      _sessionProvider = injectedSession;
      _subscriptionService = injectedSubscription;
      _currentUserContext = injectedCurrentUser;
      _dependenciesReady = true;
      _loadState();
      return;
    }
    final sdk = context.read<CitizenSdk>();
    final accountSecurity = context.read<AccountSecurityService>();
    _wallet = widget.wallet ?? sdk;
    _currentUserContext =
        widget.currentUserContext ?? context.read<CurrentUserContext>();
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _subscriptionService =
        widget.subscriptionService ??
        SubscriptionService(api: widget.squareApi ?? SquareApiClient());
    // 本页常驻 IndexedStack；SDK 账户目录或 finalized CID 绑定变化后重读身份。 / This page resides in IndexedStack; re-read the identity after the SDK account directory or finalized CID binding changes.
    _accountSecurity = accountSecurity;
    accountSecurity.revision.addListener(_onWalletsChanged);
    _dependenciesReady = true;
    _loadState();
  }

  @override
  void dispose() {
    widget.selectedTab?.removeListener(_onTabSelected);
    _accountSecurity?.revision.removeListener(_onWalletsChanged);
    CitizenProfileCache.revision.removeListener(_onPublicProfileChanged);
    IdentityBadgeSnapshotStore.revision.removeListener(
      _onIdentitySnapshotChanged,
    );
    super.dispose();
  }

  /// 编辑资料成功后缓存会先于路由返回提交。MyTab 常驻 IndexedStack，按 CID 定向 / After the editing data is successful, the cache will return the submission before the route. MyTab resides in IndexedStack, oriented by CID
  /// 重读即可原地更新头像、背景和昵称，不等待页面重建或再次请求 Worker。 / Reread to update the avatar, background and nickname in place without waiting for the page to rebuild or request Worker again.
  void _onPublicProfileChanged() {
    final event = CitizenProfileCache.revision.value;
    if (!mounted || event == null || event.cidNumber != _identityCidNumber) {
      return;
    }
    unawaited(_reloadCachedPublicProfile(event.cidNumber, _loadGeneration));
  }

  Future<void> _onWalletsChanged() async {
    // revision 同时覆盖钱包列表与 finalized CID 绑定。注册前后默认账户可能完全相同， / Revision also overwrites the wallet list and finalized CID binding. The default account before and after registration may be exactly the same.
    // 不能只比钱包 account_id；必须重读并比较 cid_number + 身份账户。 / You can't just compare wallet account_id; you must reread and compare cid_number + identity account.
    final wallet =
        (await (widget.walletStateReader?.call() ?? _wallet.getWalletState())
                .result)
            .defaultAccount;
    final identity = await _currentUserContext.resolve();
    if (!mounted) return;
    final identityAccountId = identity?.accountId ?? wallet?.accountId ?? '';
    final identityCidNumber = identity?.cidNumber ?? '';
    if (wallet?.accountId == _defaultWallet?.accountId &&
        identityAccountId == _identityAccountId &&
        identityCidNumber == _identityCidNumber &&
        identity?.binding?.userIdentity == _memberBinding?.userIdentity) {
      return;
    }
    await _loadState();
  }

  void _onIdentitySnapshotChanged() {
    if (_dependenciesReady) _loadState();
  }

  bool get _tabSelected =>
      widget.selectedTab == null || widget.selectedTab!.value == MyTab.tabIndex;

  void _onTabSelected() {
    if (_dependenciesReady && _tabSelected) unawaited(_loadState());
  }

  Future<void> _loadState({bool readProfileCache = true}) async {
    final generation = ++_loadGeneration;
    final defaultWallet =
        (await (widget.walletStateReader?.call() ?? _wallet.getWalletState())
                .result)
            .defaultAccount;
    // CID 是快照归属主键；当前绑定账户只负责链读和签名。 / CID is the primary key of snapshot ownership; the current binding account is only responsible for chain reading and signing.
    final identity = await _currentUserContext.resolve();
    if (identity != null && identity.accountId != defaultWallet?.accountId) return;
    final identityAccountId =
        identity?.accountId ?? defaultWallet?.accountId ?? '';
    final saved = identityAccountId.isEmpty
        ? null
        : await _badgeSnapshotStore.readForAccountId(identityAccountId);
    final identityCidNumber = saved?.verified == true
        ? saved!.identity?.cidNumber ?? ''
        : identity?.cidNumber ?? '';
    String? cidLevel;
    try {
      final snapshot = identityCidNumber.isEmpty
          ? null
          : await _badgeSnapshotStore.read(identityCidNumber);
      cidLevel = switch (snapshot?.cidLevel) {
        'voting' || 'candidate' => snapshot!.cidLevel,
        _ => null,
      };
    } catch (e) {
      AppLog.d('profile badge snapshot load failed: $e');
    }
    if (!mounted || generation != _loadGeneration) {
      return;
    }
    final identityChanged =
        identityAccountId != _identityAccountId ||
        identityCidNumber != _identityCidNumber ||
        identity?.binding?.userIdentity != _memberBinding?.userIdentity;
    final binding = identity?.binding;
    final memberUser = binding?.userIdentity;
    final memberDisplay = memberUser == null ||
            binding?.accountId != defaultWallet?.accountId ||
            binding?.cidNumber != identityCidNumber
        ? null
        : await _subscriptionService.readDisplay(memberUser, binding!.accountId);
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _defaultWallet = defaultWallet;
      _memberBinding = binding != null &&
              binding.accountId == defaultWallet?.accountId &&
              binding.cidNumber == identityCidNumber
          ? binding
          : null;
      _memberDisplay = memberDisplay ?? (identityChanged ? null : _memberDisplay);
      _identityAccountId = identityAccountId;
      _identityCidNumber = identityCidNumber;
      _defaultWalletIdentityLevel = cidLevel;
      if (identityChanged) {
        _publicProfile = null;
        _publicProfileMedia = const CitizenProfileMediaSnapshot();
      }
    });
    // 昵称、头像和背景继续从本机业务资料缓存读取。 / Nicknames, avatars and backgrounds continue to be read from the local business data cache.
    if (readProfileCache && identityCidNumber.isNotEmpty) {
      unawaited(_reloadCachedPublicProfile(identityCidNumber, generation));
    }
  }

  // 显式下拉才核对最终块。首位钱包变化后旧任务不能登记设备或覆盖新页面。
  Future<void> _refreshMine() async {
    final identityService = context.read<MyIdService?>();
    final readWallet = widget.walletStateReader ?? _wallet.getWalletState;
    final CitizenWalletState initial;
    try {
      initial = await readWallet().result;
    } on Object {
      _refreshFailure('my_identity', '无法读取当前钱包，已保留本地资料');
      return;
    }
    final account = initial.defaultAccount?.accountId;
    Future<bool> current() async {
      if (!mounted) return false;
      try {
        final latest = await readWallet().result;
        return mounted &&
            latest.revision == initial.revision &&
            latest.defaultAccount?.accountId == account;
      } on Object {
        _refreshFailure('my_identity', '无法核对当前钱包，已保留本地资料');
        return false;
      }
    }

    var stage = 'my_identity';
    String? verifiedCid;
    try {
      if (!mounted) return;
      if (account == null) {
        await _loadState();
        return;
      }
      if (identityService != null) {
        final state = await identityService.refreshFinalizedState();
        if (!await current()) return;
        if (state.status == MyIdStatus.unknown ||
            state.status == MyIdStatus.queryFailed) {
          _refreshFailure(stage, '链上身份查询失败，已保留本地资料');
          return;
        }
        verifiedCid = state.cidNumber;
        if (verifiedCid == null || verifiedCid.isEmpty) {
          await _loadState();
          return;
        }
      }
      final user = await _currentUserContext.resolve();
      if (!await current() || user?.accountId != account) return;
      if (user!.isUnregistered) {
        await _loadState();
        return;
      }
      if (user.binding?.userIdentity == null) {
        final recovered = await _sessionProvider.readServiceUser(recover: true);
        if (!await current()) return;
        if (recovered?.accountId != account ||
            recovered?.userIdentity == null) {
          _refreshFailure(stage, '身份信息暂不可用，请在身份页核对');
          return;
        }
      }
      await _loadState(readProfileCache: false);
      if (!await current() || _identityAccountId != account) return;
      final binding = _memberBinding;
      if (binding?.userIdentity == null ||
          (verifiedCid != null && binding?.cidNumber != verifiedCid)) {
        _refreshFailure(stage, '身份信息暂不可用，请在身份页核对');
        return;
      }
      stage = 'my_session';
      final session = await _sessionProvider.registerCurrentDevice(
        expectedAccountId: account,
      );
      if (!await current() ||
          _memberBinding?.userIdentity != binding!.userIdentity) {
        return;
      }
      if (session == null ||
          session.accountId != account ||
          session.userIdentity != binding.userIdentity ||
          session.cidNumber != _identityCidNumber) {
        _refreshFailure(stage, '登录身份已变化，请重新验证');
        return;
      }
      final generation = _loadGeneration;
      // 资料和会员互不阻塞。只刷新会员展示，不恢复或发起付款。
      final failures = await Future.wait([
        _refreshPart(
          'my_profile',
          () => _loadPublicProfile(session, generation),
        ),
        _refreshPart('my_membership', () async {
          // 下拉刷新保留错误分类；头像后台刷新使用的静默入口会吞掉异常。
          final display = (await _subscriptionService.load(
            session,
            forceRefresh: true,
            recoverPayment: false,
          )).state;
          if (mounted &&
              generation == _loadGeneration &&
              _memberBinding?.userIdentity == binding.userIdentity) {
            setState(() => _memberDisplay = display);
          }
        }),
      ]);
      if (!await current() || !mounted || generation != _loadGeneration) return;
      final failed = failures.whereType<String>().toList();
      if (failed.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${failed.join('、')}刷新失败，已保留本地资料')),
        );
      }
    } on Object catch (error) {
      if (!mounted || !await current()) return;
      final failure = SquareSessionResolution.fromError(error);
      if (failure.errorCode == 'identity_unregistered' ||
          failure.errorCode == 'identityChanged') {
        return;
      }
      _refreshFailure(
        stage,
        stage == 'my_identity' ? '身份刷新失败，已保留本地资料' : failure.message,
        failure,
      );
    }
  }

  void _refreshFailure(
    String stage,
    String message, [
    SquareSessionResolution? failure,
  ]) {
    if (!mounted) return;
    AppLog.failure(
      stage: stage,
      code: failure?.errorCode,
      statusCode: failure?.statusCode,
    );
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<String?> _refreshPart(
    String stage,
    Future<void> Function() load,
  ) async {
    try {
      await load();
      return null;
    } on Object catch (error) {
      final failure = SquareSessionResolution.fromError(error);
      AppLog.failure(
        stage: stage,
        code: failure.errorCode,
        statusCode: failure.statusCode,
      );
      return stage == 'my_profile' ? '个人资料' : '会员信息';
    }
  }

  /// 仅用户下拉刷新时读取远端；统一接收结果保留较新的本机资料并如实提示保存状态。 / Only the user pulls down to read the remote end when refreshing; the unified reception results retain the newer local data and truthfully prompt the saving status.
  Future<void> _loadPublicProfile(SquareSession session, int generation) async {
    final result = await _profileApi.refreshProfile(
      session.cidNumber,
      session: session,
      userInitiated: true,
      cache: _profileCache,
      mediaCache: _profileMediaCache,
      isCurrent: () =>
          mounted &&
          generation == _loadGeneration &&
          session.cidNumber == _identityCidNumber,
    );
    if (!mounted ||
        generation != _loadGeneration ||
        session.cidNumber != _identityCidNumber) {
      return;
    }
    setState(() => _publicProfile = result.profile);
    await _loadPublicProfileMedia(result.profile, generation: generation);
    if (mounted && generation == _loadGeneration && result.hasWarning) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(result.refreshMessage!)));
    }
  }

  Future<void> _reloadCachedPublicProfile(
    String cidNumber,
    int generation,
  ) async {
    final CitizenProfile? profile;
    try {
      profile = await _profileCache.read(cidNumber);
    } catch (_) {
      // 本地读取失败保留当前显示，不能以隐式联网掩盖数据库错误。 / Local reading failure retains the current display, and database errors cannot be covered up by implicit networking.
      return;
    }
    if (profile == null ||
        profile.cidNumber != cidNumber ||
        (_memberBinding?.userIdentity != null &&
            profile.userIdentity != null &&
            profile.userIdentity != _memberBinding?.userIdentity) ||
        !mounted ||
        generation != _loadGeneration ||
        cidNumber != _identityCidNumber) {
      return;
    }
    setState(() => _publicProfile = profile);
    await _loadPublicProfileMedia(profile, generation: generation);
  }

  Future<void> _loadPublicProfileMedia(
    CitizenProfile profile, {
    required int generation,
  }) async {
    try {
      final local = await _profileMediaCache.read(profile);
      if (mounted &&
          generation == _loadGeneration &&
          _publicProfile?.cidNumber == profile.cidNumber &&
          _publicProfile?.profileAt == profile.profileAt) {
        setState(() => _publicProfileMedia = local);
      }
    } catch (_) {
      /* 读取失败保留既有显示，不发起下载。 / If the reading fails, the existing display will be kept and the download will not be initiated. */
    }
  }

  Future<void> _openContacts() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const ContactBookPage()));
    await _loadState();
  }

  Future<void> _openMyProfile() async {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final cid = _identityCidNumber;
    final readWallet = widget.walletStateReader ?? _wallet.getWalletState;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UserProfilePage(
          cidNumber: cid,
          isSelf: true,
          currentUserContext: _currentUserContext,
          isCurrentAccount: (accountId) async =>
              (await readWallet().result).defaultAccount?.accountId == accountId,
          badgeSnapshotStore: _badgeSnapshotStore,
          initialCidLevel: _defaultWalletIdentityLevel,
          initialProfile: _publicProfile?.cidNumber == cid
              ? _publicProfile
              : null,
          initialProfileMedia: _publicProfile?.cidNumber == cid
              ? _publicProfileMedia
              : null,
          api: _profileApi,
          sessionProvider: _sessionProvider,
          cache: _profileCache,
          mediaCache: _profileMediaCache,
          subscriptionService: _subscriptionService,
        ),
      ),
    );
    if (mounted) await _loadState();
  }

  Future<void> _openMyUserCode() async {
    final identity = await _currentUserContext.resolve();
    final binding = identity?.binding;
    if (!mounted) return;
    if (binding == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('用户码尚未生成')));
      return;
    }
    final store = context.read<RegistrationStore?>() ?? RegistrationStore();
    final document = await store.resolveUserCode(binding, _wallet);
    final current = await _currentUserContext.resolve();
    if (!mounted ||
        !_tabSelected ||
        ModalRoute.of(context)?.isCurrent == false ||
        current?.binding?.userIdentity != binding.userIdentity ||
        current?.accountId != binding.accountId) {
      return;
    }
    if (document == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('用户码尚未生成')));
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UserQrPage(
          document: document,
          displayName: _nickname,
          isSelf: true,
        ),
      ),
    );
  }

  Future<void> _openMembership() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MembershipPage(
          currentUserContext: _currentUserContext,
          sessionProvider: _sessionProvider,
          subscriptionService: _subscriptionService,
        ),
      ),
    );
    await _loadState();
  }

  void _openCreator() {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CreatorPage(
          service: widget.creatorService,
          loadMemberLevel: _subscriptionService.loadMemberLevel,
          onSubscribe: _openMembership,
          loadPayAccount: (account) {
            final network = context.read<CitizenNetwork>();
            if (network.chainId != account.chainId ||
                network.genesisHash != account.genesisHash) {
              throw StateError('当前链与公民付账户登记链不一致');
            }
            return (
              address: citizenCc58FromAccountId(network, account.accountId),
              balance: _wallet
                  .getAccountBalance(account.accountId)
                  .then((balance) => balance.freeFen),
            );
          },
          membershipBadge: (context, level, cidNumber) =>
              MembershipHost.current.badge(
                key: const ValueKey('creator-membership-badge'),
                level: level,
                tooltip: membershipTierName(level) ?? '会员',
                cidNumber: cidNumber,
              ),
        ),
      ),
    );
  }

  Widget _buildProfileCard() {
    final identityLabel = _identityLabel;
    final membership = _memberDisplay?.displayActive;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openMyProfile,
            child: ProfileAvatar(
              imagePath: _publicProfileMedia.avatarPath,
              imageUrl: null,

              userImageSet: _publicProfile?.avatarKey?.trim().isNotEmpty == true,
              // 与用户主页统一为 80 逻辑像素；主页的 4px 边框会让默认徽章视觉上多 / Unified with the user's homepage to 80 logical pixels; the 4px border of the homepage will make the default badge visually more
              // 外露约 4px，“我的”无边框，因此在这里补偿同等右下外溢距离。 / The exposure is about 4px, "my" is borderless, so it compensates for the same lower-right overflow distance here.
              size: 80,
              badgeOverflow: 6,
              seed: _identityCidNumber.isEmpty
                  ? _communicationAccountId
                  : _identityCidNumber,
              cidLevel: _defaultWalletIdentityLevel,
              memberUser: _memberBinding?.userIdentity,
              memberAccountId: _memberBinding?.accountId,
              memberLevel: _memberDisplay?.memberLevel,
              membergateActive: membership == true,
              membershipKnown: membership != null,
              watchChain: false,
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _nickname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: AppLayout.scaledValue(20),
                    fontWeight: FontWeight.w700,
                    shadows: [
                      Shadow(
                        color: const Color(0x80000000),
                        blurRadius: AppLayout.scaledValue(10),
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
                if (identityLabel != null) ...[
                  SizedBox(height: AppLayout.scaledValue(6)),
                  Text(
                    identityLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: AppLayout.scaledValue(14),
                      fontWeight: FontWeight.w500,
                      shadows: [
                        Shadow(
                          color: const Color(0x99000000),
                          blurRadius: AppLayout.scaledValue(8),
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(
            height: 80,
            child: Center(
              child: InkWell(
                key: const ValueKey('my-profile-chevron'),
                onTap: _openMyProfile,
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
                child: Padding(
                  padding: EdgeInsets.all(AppLayout.scaledValue(4)),
                  child: Icon(
                    Icons.chevron_right,
                    size: AppLayout.scaledValue(24),
                    color: Colors.white,
                    shadows: [
                      Shadow(
                        color: const Color(0x80000000),
                        blurRadius: AppLayout.scaledValue(10),
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrimaryEntry({
    required Widget leading,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      key: ValueKey<String>('my-primary-entry-$title'),
      height: AppLayout.primaryEntryCardHeight(context),
      child: Container(
        decoration: AppTheme.cardDecoration(),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(12),
                vertical: AppLayout.scaledValue(14),
              ),
              child: Row(
                children: [
                  Container(
                    width: AppLayout.primaryEntryIconBox,
                    height: AppLayout.primaryEntryIconBox,
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withAlpha(14),
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    ),
                    child: Center(child: leading),
                  ),
                  SizedBox(width: AppLayout.scaledValue(10)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: AppLayout.scaledValue(15),
                            color: AppTheme.textPrimary,
                            height: AppLayout.compactLineHeight,
                          ),
                        ),
                        SizedBox(height: AppLayout.scaledValue(3)),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppLayout.scaledValue(12),
                            color: AppTheme.textSecondary,
                            height: AppLayout.subtitleLineHeight,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: AppLayout.iconSmall,
                    color: AppTheme.textTertiary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildServiceEntry({
    required Widget leading,
    required String title,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return SizedBox(
      key: ValueKey<String>('my-service-entry-$title'),
      height: AppLayout.serviceEntryHeight(context),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(14),
              vertical: AppLayout.scaledValue(14),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: AppLayout.scaledValue(36),
                  height: AppLayout.scaledValue(36),
                  child: Center(child: leading),
                ),
                SizedBox(width: AppLayout.scaledValue(12)),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: AppLayout.scaledValue(15),
                      color: AppTheme.textPrimary,
                      height: AppLayout.compactLineHeight,
                    ),
                  ),
                ),
                trailing ??
                    Icon(
                      Icons.chevron_right,
                      size: AppLayout.scaledValue(20),
                      color: AppTheme.textTertiary,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    final headerHeight = topPadding + 260.0;
    final myTitleStyle = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        color: Colors.white,
        fontSize: AppLayout.scaled(context, 20),
        fontWeight: FontWeight.w700,
        // 显式锁定页面原有 1.4 行高，使定位测量和 Scaffold 内真实 Text 完全一致。 / The explicit pinned page is originally 1.4 lines high, so that the positioning measurement and the real Text in Scaffold are exactly the same.
        height: AppLayout.bodyLineHeight,
        shadows: [
          Shadow(
            color: const Color(0x66000000),
            blurRadius: AppLayout.scaled(context, 12),
            offset: Offset(0, AppLayout.scaledValue(2)),
          ),
        ],
      ),
    );
    final myTitlePainter = TextPainter(
      text: TextSpan(text: Language.of(context).myTab, style: myTitleStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final userCodeButtonSize = AppLayout.scaled(context, 44);
    final userCodeIconSize = AppLayout.scaled(context, 22);
    // 可见图标位于点击区正中；按标题实际行高计算按钮顶部，使二维码顶部 / The visible icon is located in the middle of the click area; calculate the actual line height of the button according to the title, so that the top of the QR code
    // 始终落在“我的”文字底部之后，系统文字倍率变化时也不重新重叠。 / After it always falls at the bottom of the "My" text, it does not overlap again when the system text magnification changes.
    final userCodeButtonTop =
        topPadding +
        AppLayout.scaled(context, 10) +
        myTitlePainter.height -
        (userCodeButtonSize - userCodeIconSize) / 2 +
        AppLayout.scaled(context, 1);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Scaffold(
        body: RefreshIndicator(
          onRefresh: _refreshMine,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            children: [
              SizedBox(
                height: headerHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      key: const ValueKey('my-profile-background'),
                      onTap: _openMyProfile,
                      child: _HeaderBackground(
                        path: _publicProfileMedia.bannerPath,

                        userImageSet:
                            _publicProfile?.bannerKey?.trim().isNotEmpty ==
                            true,
                        height: headerHeight,
                        seed: _identityCidNumber.isEmpty
                            ? _communicationAccountId
                            : _identityCidNumber,
                      ),
                    ),
                    // 用户可选任意明暗的背景图；状态栏区域固定叠加暗色渐隐，保证白色 / Users can choose any bright and dark background map; the status bar area is fixedly superimposed on the dark color to ensure white.
                    // 时间、信号和电池图标不会落在浅色天空或高光区域后失去对比度。 / The time, signal and battery icons will not lose contrast after falling on the light sky or highlight area.
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: topPadding + 72,
                      child: const IgnorePointer(
                        child: DecoratedBox(
                          key: ValueKey('my-header-status-bar-scrim'),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0x66000000), Color(0x00000000)],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: topPadding + 10,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Text(
                          Language.of(context).myTab,
                          style: myTitleStyle,
                        ),
                      ),
                    ),
                    Positioned(
                      // 整个点击区随可见二维码下移；不能只挪图标造成点击位置错位。 / The whole click area moves down with the visible QR code; you can't just move the icon to cause the click position to be misaligned.
                      // 右边距使其中心与下方资料卡右箭头严格垂直对齐。 / The right distance makes its center strictly vertically aligned with the right arrow of the data card below.
                      top: userCodeButtonTop,
                      right: AppLayout.scaled(context, 24),
                      child: SizedBox(
                        width: userCodeButtonSize,
                        height: userCodeButtonSize,
                        child: IconButton(
                          key: const ValueKey('my-header-user-code-button'),
                          tooltip: Language.of(context).uiMyUserCode,
                          padding: EdgeInsets.zero,
                          onPressed: _openMyUserCode,
                          icon: Icon(
                            Icons.qr_code_2_rounded,
                            size: userCodeIconSize,
                            color: Colors.white,
                            shadows: [
                              Shadow(
                                color: const Color(0x80000000),
                                blurRadius: AppLayout.scaled(context, 10),
                                offset: Offset(0, AppLayout.scaledValue(2)),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: AppLayout.scaled(context, 16),
                      right: AppLayout.scaled(context, 16),
                      bottom: AppLayout.scaled(context, 22),
                      child: _buildProfileCard(),
                    ),
                  ],
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 12)),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 16),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _buildPrimaryEntry(
                        leading: SvgPicture.asset(
                          'packages/citizen_assets/icons/wallet.svg',
                          width: AppLayout.scaled(context, 24),
                          height: AppLayout.scaled(context, 24),
                          colorFilter: const ColorFilter.mode(
                            AppTheme.primary,
                            BlendMode.srcIn,
                          ),
                        ),
                        title: '钱包',
                        subtitle: '管理账户',
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const WalletTab(),
                            ),
                          );
                        },
                      ),
                    ),
                    SizedBox(width: AppLayout.scaled(context, 10)),
                    Expanded(
                      child: _buildPrimaryEntry(
                        leading: Icon(
                          Icons.badge_outlined,
                          color: AppTheme.primary,
                          size: AppLayout.scaled(context, 24),
                        ),
                        title: '身份',
                        subtitle: '注册与查看',
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const MyIdPage()),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 10),
                child: Text(
                  Language.of(context).personalServices,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: AppLayout.scaled(context, 17),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 16),
                ),
                child: Container(
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                  child: Column(
                    children: [
                      _buildServiceEntry(
                        leading: Icon(
                          Icons.edit_outlined,
                          color: AppTheme.primary,
                          size: AppLayout.scaled(context, 22),
                        ),
                        title: '创作者',
                        onTap: _openCreator,
                      ),
                      Divider(
                        height: 1,
                        indent: AppLayout.scaled(context, 62),
                        endIndent: AppLayout.scaled(context, 14),
                      ),
                      _buildServiceEntry(
                        leading: SvgPicture.asset(
                          'packages/citizen_assets/icons/contact-round.svg',
                          width: AppLayout.scaled(context, 22),
                          height: AppLayout.scaled(context, 22),
                          colorFilter: const ColorFilter.mode(
                            AppTheme.primary,
                            BlendMode.srcIn,
                          ),
                        ),
                        title: '通讯录',
                        onTap: _openContacts,
                      ),
                      Divider(
                        height: 1,
                        indent: AppLayout.scaled(context, 62),
                        endIndent: AppLayout.scaled(context, 14),
                      ),
                      _buildServiceEntry(
                        leading: Icon(
                          Icons.workspace_premium_outlined,
                          color: AppTheme.primary,
                          size: AppLayout.scaled(context, 22),
                        ),
                        title: '会员｜订阅',
                        onTap: _openMembership,
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 16)),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 16),
                ),
                child: Container(
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                  child: _buildServiceEntry(
                    leading: UpdateDotBadge(
                      show: widget.showSettingsUpdateDot,
                      dotKey: const Key('settings-entry-update-dot'),
                      child: Icon(
                        Icons.settings_outlined,
                        color: AppTheme.textSecondary,
                        size: AppLayout.scaled(context, 22),
                      ),
                    ),
                    title: '设置',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const SettingsPage()),
                      );
                    },
                  ),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 32)),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderBackground extends StatelessWidget {
  const _HeaderBackground({
    required this.path,
    required this.userImageSet,
    required this.height,
    required this.seed,
  });

  final String? path;
  final bool userImageSet;
  final double height;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final hasImage = path != null && path!.trim().isNotEmpty;
    final file = hasImage ? File(path!) : null;
    final validImage = file != null && file.existsSync();

    final Widget background;
    if (validImage) {
      background = Image.file(file, fit: BoxFit.cover);
    } else if (userImageSet) {
      background = const ColoredBox(color: AppTheme.surfaceMuted);
    } else {
      background = Image.asset(
        ProfilePresentation.forIdentityKey(seed).bannerAsset,
        fit: BoxFit.cover,
      );
    }
    return SizedBox(
      width: double.infinity,
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          background,
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Colors.black.withValues(alpha: 0.08),
                  Colors.black.withValues(alpha: 0.18),
                ],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.homeTabPreferenceReader,
    this.homeTabPreferenceWriter,
    this.privacyApi,
    this.privacySessionProvider,
    this.privacyUserContext,
    this.privacyRevision,
  });

  /// 测试只替换 UserIsar 读写；产品运行始终使用 UserIsar 唯一真源。 / The test only replaces UserIsar reading and writing; product operation always uses the only true source of UserIsar.
  @visibleForTesting
  final Future<bool> Function()? homeTabPreferenceReader;

  @visibleForTesting
  final Future<void> Function(bool value)? homeTabPreferenceWriter;

  final SquareApiClient? privacyApi;
  final SquareSessionProvider? privacySessionProvider;
  final CurrentUserContext? privacyUserContext;
  final Listenable? privacyRevision;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const String _deviceLockKey = 'device_lock_enabled';
  final LocalAuthentication _localAuth = LocalAuthentication();
  final AppUpdateController _updateController = AppUpdateController.instance;
  bool _deviceLockEnabled = false;
  bool _pinLockEnabled = false;
  bool _duressModeEnabled = false;
  bool _openChatOnLaunch = false;
  bool _savingHomeTab = false;
  bool _loading = true;
  // 目录来自SDK公开接口，每次进入设置只读取一次。 / Read the public SDK catalogue once per settings page.
  late final List<CitizenCountry> _networks = CitizenSdk.networks();
  SquareApiClient? _ownedPrivacyApi;
  SquareApiClient get _privacyApi =>
      widget.privacyApi ??
      context.read<SquareApiClient?>() ??
      (_ownedPrivacyApi ??= SquareApiClient());
  Listenable? _privacyRevision;
  bool _privacyInitialized = false;
  int _dmPolicyEdits = 0;
  int _profileVisibilityEdits = 0;
  bool _privacyReceiptReceived = false;
  Future<void> _privacyWrites = Future<void>.value();
  DmPolicy _dmPolicy = DmPolicy.all;
  ProfileVisibility _profileVisibility = ProfileVisibility.public;
  int _privacyGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_privacyInitialized) return;
    _privacyInitialized = true;
    _privacyRevision =
        widget.privacyRevision ??
        context.read<AccountSecurityService?>()?.revision;
    _privacyRevision?.addListener(_reloadLocalPrivacy);
    unawaited(_reloadLocalPrivacy());
  }

  Future<IdentityBinding?> _privacyBinding() async {
    final users = widget.privacyUserContext ?? context.read<CurrentUserContext?>();
    return (await users?.resolve())?.binding;
  }

  Future<SquareSession> _privacySession({bool refresh = false}) async {
    final users =
        widget.privacyUserContext ?? context.read<CurrentUserContext>();
    final sessions =
        widget.privacySessionProvider ?? context.read<SquareSessionProvider>();
    final user = await users.resolve();
    if (user?.binding == null) throw StateError('没有当前公民身份');
    final resolution = await sessions.resolveSession(refresh: refresh);
    final session = resolution.session;
    if (session == null ||
        session.cidNumber != user!.cidNumber ||
        session.accountId != user.accountId ||
        session.userIdentity != user.binding?.userIdentity) {
      throw StateError('隐私会话与当前身份不一致');
    }
    return session;
  }

  Future<void> _reloadLocalPrivacy() async {
    final generation = ++_privacyGeneration;
    setState(() {
      _dmPolicy = DmPolicy.all;
      _profileVisibility = ProfileVisibility.public;
      _dmPolicyEdits = 0;
      _profileVisibilityEdits = 0;
      _privacyReceiptReceived = false;
    });
    try {
      final binding = await _privacyBinding();
      final owner = binding?.userIdentity;
      if (!mounted || generation != _privacyGeneration || owner == null) return;
      final privacy = await _privacyApi.readPrivacyDisplay(
        owner,
        binding!.accountId,
      );
      if (!mounted ||
          generation != _privacyGeneration ||
          _privacyReceiptReceived ||
          privacy == null) {
        return;
      }
      setState(() {
        if (_dmPolicyEdits == 0) _dmPolicy = privacy.dmPolicy;
        if (_profileVisibilityEdits == 0) {
          _profileVisibility = privacy.profileVisibility;
        }
      });
    } on Object {
      // 本机快照无法读取时保留本页当前显示。
    }
  }

  TextStyle get _settingValueStyle => TextStyle(
    fontSize: AppLayout.scaledValue(13),
    color: AppTheme.textSecondary,
  );

  Future<void> _openPrivacyAction(Future<void> Function() open) async {
    final generation = _privacyGeneration;
    final ready = await allowCidActionOrOpenRegistration(
      context,
      currentUserContext: widget.privacyUserContext,
      onRegistered: () {
        if (generation == _privacyGeneration) unawaited(_reloadLocalPrivacy());
      },
    );
    if (mounted && ready) await open();
  }

  Future<void> _chooseDmPolicy() async {
    final generation = _privacyGeneration;
    final owner = await _privacyBinding();
    if (!mounted || generation != _privacyGeneration) return;
    final policy = await showDialog<DmPolicy>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(Language.of(context).directMessagePrivacy),
        children: [
          RadioGroup<DmPolicy>(
            groupValue: _dmPolicy,
            onChanged: (value) {
              if (value != null) Navigator.of(dialog).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in DmPolicy.values)
                  RadioListTile<DmPolicy>(
                    title: Text(value.label, style: _settingValueStyle),
                    value: value,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!mounted ||
        generation != _privacyGeneration ||
        policy == null ||
        policy == _dmPolicy) {
      return;
    }
    setState(() {
      _dmPolicy = policy;
      _dmPolicyEdits++;
    });
    await _savePrivacy(generation, owner, dmPolicy: policy);
  }

  Future<void> _chooseProfileVisibility() async {
    final generation = _privacyGeneration;
    final owner = await _privacyBinding();
    if (!mounted || generation != _privacyGeneration) return;
    final selected = await showDialog<ProfileVisibility>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(Language.of(context).profileVisibility),
        children: [
          RadioGroup<ProfileVisibility>(
            groupValue: _profileVisibility,
            onChanged: (value) {
              if (value != null) Navigator.of(dialog).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in ProfileVisibility.values)
                  RadioListTile<ProfileVisibility>(
                    title: Text(value.label, style: _settingValueStyle),
                    value: value,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!mounted ||
        generation != _privacyGeneration ||
        selected == null ||
        selected == _profileVisibility) {
      return;
    }
    setState(() {
      _profileVisibility = selected;
      _profileVisibilityEdits++;
    });
    await _savePrivacy(generation, owner, profileVisibility: selected);
  }

  // 选择立即反映在本页；后台依次保存，失败不提示或回滚后续选择。 / The selection will be reflected on this page immediately; the background will be saved in order, and the failure will not prompt or roll back the subsequent selection.
  Future<void> _savePrivacy(
    int generation,
    IdentityBinding? owner, {
    DmPolicy? dmPolicy,
    ProfileVisibility? profileVisibility,
  }) {
    final dmEdits = _dmPolicyEdits;
    final visibilityEdits = _profileVisibilityEdits;
    final pending = _privacyWrites
        .then((_) async {
          if (!mounted || generation != _privacyGeneration) return;
          final session = await _privacySession();
          if (!mounted || generation != _privacyGeneration) return;
          if (owner?.userIdentity != session.userIdentity ||
              owner?.accountId != session.accountId) {
            return;
          }
          final api = _privacyApi;
          final saved = await api.savePrivacy(
            session,
            dmPolicy: dmPolicy,
            profileVisibility: profileVisibility,
          );
          await session.validateCurrent();
          if (mounted && generation == _privacyGeneration) {
            setState(() {
              _privacyReceiptReceived = true;
              if (dmEdits == _dmPolicyEdits) _dmPolicy = saved.dmPolicy;
              if (visibilityEdits == _profileVisibilityEdits) {
                _profileVisibility = saved.profileVisibility;
              }
            });
          }
          await api.writePrivacyDisplay(
            session.userIdentity,
            session.accountId,
            saved,
          );
        })
        .catchError((Object _) {
          // 保留当前选择，不增加失败提示。 / Keep the current selection and do not add failure prompts.
        });
    _privacyWrites = pending;
    return pending;
  }

  Future<void> _openBlocks() async {
    try {
      final generation = _privacyGeneration;
      final binding = await _privacyBinding();
      if (!mounted || generation != _privacyGeneration) return;
      final user = binding?.userIdentity;
      final cached = user == null
          ? null
          : _privacyApi.readBlockedUsers(user, binding!.accountId);
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _BlockedUsersPage(
            api: _privacyApi,
            resolveSession: _privacySession,
            cachedUsers: cached,
            revision: _privacyRevision,
          ),
        ),
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiBlacklistReadingFailedPlease),
          ),
        );
      }
    }
  }

  Widget _privacyIcon(IconData icon) => Container(
    width: AppLayout.scaledValue(36),
    height: AppLayout.scaledValue(36),
    decoration: BoxDecoration(
      color: AppTheme.primary.withAlpha(20),
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
    ),
    child: Icon(icon, size: AppLayout.scaledValue(20), color: AppTheme.primary),
  );

  Widget _buildPrivacy() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.only(
          left: AppLayout.scaled(context, 4),
          bottom: AppLayout.scaled(context, 10),
        ),
        child: Row(
          children: [
            Icon(
              Icons.privacy_tip_outlined,
              size: AppLayout.scaled(context, 16),
              color: AppTheme.primary,
            ),
            SizedBox(width: AppLayout.scaled(context, 8)),
            Text(
              Language.of(context).privacy,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 13),
                fontWeight: FontWeight.w600,
                color: AppTheme.primary,
              ),
            ),
          ],
        ),
      ),
      Container(
        decoration: AppTheme.cardDecoration(radius: AppTheme.radiusLg),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              ListTile(
                key: const ValueKey('blocked-users-setting'),
                leading: _privacyIcon(Icons.block_outlined),
                title: Text(Language.of(context).blockedUsers),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openBlocks,
              ),
              const Divider(height: 1, indent: 56, endIndent: 16),
              ListTile(
                key: const ValueKey('dm-policy-setting'),
                leading: _privacyIcon(Icons.textsms_outlined),
                title: Text(Language.of(context).directMessagePrivacy),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_dmPolicy.label, style: _settingValueStyle),
                    const Icon(Icons.chevron_right),
                  ],
                ),
                onTap: () => _openPrivacyAction(_chooseDmPolicy),
              ),
              const Divider(height: 1, indent: 56, endIndent: 16),
              ListTile(
                key: const ValueKey('profile-visibility-setting'),
                leading: _privacyIcon(Icons.public),
                title: Text(Language.of(context).profileVisibility),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _profileVisibility.label,
                      style: _settingValueStyle,
                    ),
                    const Icon(Icons.chevron_right),
                  ],
                ),
                onTap: () => _openPrivacyAction(_chooseProfileVisibility),
              ),
            ],
          ),
        ),
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    AppLanguage.instance.addListener(_onLanguageChanged);
    _updateController.addListener(_handleUpdateStateChanged);
    _loadSettings();
    unawaited(_updateController.readInstalledVersion());
  }

  @override
  void dispose() {
    AppLanguage.instance.removeListener(_onLanguageChanged);
    _privacyGeneration++;
    _privacyRevision?.removeListener(_reloadLocalPrivacy);
    _ownedPrivacyApi?.close();
    _updateController.removeListener(_handleUpdateStateChanged);
    super.dispose();
  }

  void _handleUpdateStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _loadSettings() async {
    // 四项读取先同时启动，新增首页偏好不能延长原有三项安全设置的串行等待。 / The four readings are started at the same time, and the new homepage preferences cannot extend the serial waiting of the original three security settings.
    final values = await Future.wait<Object?>([
      SystemProtectedRecordStore.lock.read(_deviceLockKey),
      AppLockService.isPinSet(),
      AppLockService.isDuressModeEnabled(),
      (widget.homeTabPreferenceReader ??
          UserIsar.instance.readOpenChatOnLaunch)(),
    ]);
    if (!mounted) return;
    setState(() {
      _deviceLockEnabled = values[0] == 'true';
      _pinLockEnabled = values[1]! as bool;
      _duressModeEnabled = values[2]! as bool;
      _openChatOnLaunch = values[3]! as bool;
      _loading = false;
    });
  }

  Future<void> _toggleHomeTab(bool value) async {
    if (_savingHomeTab) return;
    setState(() => _savingHomeTab = true);
    try {
      await (widget.homeTabPreferenceWriter ??
          UserIsar.instance.writeOpenChatOnLaunch)(value);
      if (!mounted) return;
      setState(() => _openChatOnLaunch = value);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiFailedToSaveHomepage)),
      );
    } finally {
      if (mounted) setState(() => _savingHomeTab = false);
    }
  }

  Future<void> _toggleDeviceLock(bool value) async {
    if (value) {
      final canCheck = await _localAuth.canCheckBiometrics;
      final isDeviceSupported = await _localAuth.isDeviceSupported();
      if (!canCheck && !isDeviceSupported) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).yourDeviceDoesNot)),
        );
        return;
      }

      if (!mounted) return;
      try {
        final authenticated = await _localAuth.authenticate(
          localizedReason: Language.of(context).authenticateToEnableLock,
          authMessages: BiometricAuthText.messages(context),
          biometricOnly: false,
          persistAcrossBackgrounding: true,
          sensitiveTransaction: true,
        );
        if (!authenticated) return;
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              Language.of(context).authenticationFailed((e).toString()),
            ),
          ),
        );
        return;
      }
    }

    await SystemProtectedRecordStore.lock.write(
      _deviceLockKey,
      value.toString(),
    );
    if (!mounted) return;
    setState(() => _deviceLockEnabled = value);
  }

  Future<void> _togglePinLock(bool value) async {
    if (value) {
      // 开启：进入设置 PIN 页面 / Open: Enter the setting PIN page
      final result = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => const PinInputPage(mode: PinInputMode.setup),
        ),
      );
      if (result == true && mounted) {
        setState(() {
          _pinLockEnabled = true;
          _duressModeEnabled = false;
        });
      }
    } else {
      // 关闭：进入验证 PIN 页面（验证通过后删除） / Close: Enter the verification PIN page (delete after the verification is passed)
      final result = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => const PinInputPage(mode: PinInputMode.remove),
        ),
      );
      if (result == true && mounted) {
        setState(() {
          _pinLockEnabled = false;
          _duressModeEnabled = false;
        });
      }
    }
  }

  Future<void> _handlePinLockAreaTap() async {
    if (_deviceLockEnabled || _duressModeEnabled) return;
    if (!_pinLockEnabled) {
      await _togglePinLock(true);
      return;
    }
    final saved = await showDuressModeSetupDialog(context);
    if (saved && mounted) setState(() => _duressModeEnabled = true);
  }

  Future<void> _openUpdateStore() async {
    final started = await _updateController.openStore();
    if (!mounted) return;

    final error = _updateController.state.errorMessage;
    if (!started) {
      if (error != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error)));
      }
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).uiTheAppStoreHas)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).settings),
        centerTitle: true,
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppTheme.primary),
            )
          : ListView(
              padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
              children: [
                // 安全区标题 / Title of the safe zone
                Padding(
                  padding: EdgeInsets.only(
                    left: AppLayout.scaled(context, 4),
                    bottom: AppLayout.scaled(context, 10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.security_rounded,
                        size: AppLayout.scaled(context, 16),
                        color: AppTheme.primary,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        Language.of(context).security,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                  child: Column(
                    children: [
                      _buildSettingTile(
                        icon: Icons.fingerprint_rounded,
                        title: '设备锁',
                        subtitle: _pinLockEnabled
                            ? '请先关闭应用锁'
                            : '启动应用时需要生物识别或设备密码',
                        value: _deviceLockEnabled,
                        onChanged: _pinLockEnabled ? null : _toggleDeviceLock,
                      ),
                      Divider(
                        height: 1,
                        indent: AppLayout.scaled(context, 56),
                        endIndent: AppLayout.scaled(context, 16),
                      ),
                      _buildSettingTile(
                        icon: Icons.pin_outlined,
                        title: _pinLockEnabled && _duressModeEnabled
                            ? '应用锁（防共匪模式）'
                            : '应用锁（防共匪锁）',
                        subtitle: _deviceLockEnabled
                            ? '请先关闭设备锁'
                            : !_pinLockEnabled
                            ? '启动应用时需要输入 6 位数字密码'
                            : _duressModeEnabled
                            ? '防共匪模式已开启'
                            : '点击设置防共匪密码',
                        value: _pinLockEnabled,
                        onChanged: _deviceLockEnabled ? null : _togglePinLock,
                        onTap: _deviceLockEnabled
                            ? null
                            : _handlePinLockAreaTap,
                      ),
                    ],
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 28)),
                _buildPrivacy(),
                SizedBox(height: AppLayout.scaled(context, 28)),
                Padding(
                  key: const ValueKey('application-settings-title'),
                  padding: EdgeInsets.only(
                    left: AppLayout.scaled(context, 4),
                    bottom: AppLayout.scaled(context, 10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.apps_rounded,
                        size: AppLayout.scaled(context, 16),
                        color: AppTheme.primary,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        Language.of(context).applicationSettings,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  key: const ValueKey('home-language-settings-card'),
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                  child: Column(
                    children: [
                      _buildHomeTabTile(),
                      Divider(
                        height: 1,
                        indent: AppLayout.scaledValue(56),
                        endIndent: AppLayout.scaledValue(16),
                      ),
                      _buildLanguageTile(),
                      Divider(
                        height: 1,
                        indent: AppLayout.scaledValue(56),
                        endIndent: AppLayout.scaledValue(16),
                      ),
                      _buildNetworkTile(),
                    ],
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 28)),
                // 关于区标题 / About the district title
                Padding(
                  padding: EdgeInsets.only(
                    left: AppLayout.scaled(context, 4),
                    bottom: AppLayout.scaled(context, 10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: AppLayout.scaled(context, 16),
                        color: AppTheme.primary,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 8)),
                      Text(
                        Language.of(context).about,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 13),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
                  decoration: AppTheme.cardDecoration(
                    radius: AppTheme.radiusLg,
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Container(
                            width: AppLayout.scaled(context, 36),
                            height: AppLayout.scaled(context, 36),
                            decoration: BoxDecoration(
                              gradient: AppTheme.primaryGradient,
                              borderRadius: BorderRadius.circular(
                                AppLayout.scaledValue(8),
                              ),
                            ),
                            child: Icon(
                              Icons.how_to_vote_rounded,
                              color: Colors.white,
                              size: AppLayout.scaled(context, 18),
                            ),
                          ),
                          SizedBox(width: AppLayout.scaled(context, 12)),
                          Text(
                            Language.of(context).citizenTab,
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: AppLayout.scaled(context, 16),
                            ),
                          ),
                          const Spacer(),
                          _buildUpdateButton(),
                          SizedBox(width: AppLayout.scaled(context, 8)),
                          Text(
                            _updateController.state.versionLabel,
                            style: TextStyle(
                              color: AppTheme.textTertiary,
                              fontSize: AppLayout.scaled(context, 13),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: AppLayout.scaled(context, 10)),
                      Row(
                        children: [
                          SizedBox(width: AppLayout.scaled(context, 48)),
                          Text(
                            Language.of(context).uiCitizenGovernanceOnChain,
                            style: TextStyle(
                              color: AppTheme.textTertiary,
                              fontSize: AppLayout.scaled(context, 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildSettingTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
    VoidCallback? onTap,
  }) {
    final disabled = onChanged == null && onTap == null;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(16),
        vertical: AppLayout.scaledValue(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
              child: Row(
                children: [
                  Container(
                    width: AppLayout.scaledValue(36),
                    height: AppLayout.scaledValue(36),
                    decoration: BoxDecoration(
                      color: disabled
                          ? AppTheme.surfaceElevated
                          : AppTheme.primary.withAlpha(20),
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(8),
                      ),
                    ),
                    child: Icon(
                      icon,
                      size: AppLayout.scaledValue(20),
                      color: disabled
                          ? AppTheme.textTertiary
                          : AppTheme.primary,
                    ),
                  ),
                  SizedBox(width: AppLayout.scaledValue(14)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: AppLayout.scaledValue(15),
                            fontWeight: FontWeight.w500,
                            color: disabled
                                ? AppTheme.textTertiary
                                : AppTheme.textPrimary,
                          ),
                        ),
                        SizedBox(height: AppLayout.scaledValue(2)),
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: AppLayout.scaledValue(12),
                            color: AppTheme.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  // 根App和设置页共用同一语言状态。 / Root App and settings share one locale controller.
  void _onLanguageChanged() {
    if (mounted) setState(() {});
  }

  // 语言下拉和网络弹层共用设置行；菜单交互分别由各自入口持有。
  Widget _buildChoiceRow({
    required String name,
    required IconData icon,
    required String title,
    required Widget trailing,
    VoidCallback? onTap,
  }) {
    final row = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaledValue(16),
        vertical: AppLayout.scaledValue(4),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _privacyIcon(icon),
          SizedBox(width: AppLayout.scaledValue(14)),
          Expanded(
            child: Text(
              title,
              key: ValueKey('$name-setting-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(15),
                fontWeight: FontWeight.w500,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          Flexible(child: trailing),
        ],
      ),
    );
    return SizedBox(
      key: ValueKey('$name-setting-tile'),
      height: AppLayout.serviceEntryHeight(context),
      child: onTap == null ? row : InkWell(onTap: onTap, child: row),
    );
  }

  Widget _buildChoiceTile<T>({
    required String name,
    required IconData icon,
    required String title,
    required T? value,
    required List<DropdownMenuItem<T>> items,
    required List<Widget> Function(BuildContext) selectedItemBuilder,
    required ValueChanged<T?>? onChanged,
  }) => _buildChoiceRow(
    name: name,
    icon: icon,
    title: title,
    trailing: DropdownButton<T>(
      key: ValueKey('$name-setting-dropdown'),
      value: value,
      menuMaxHeight: AppLayout.scaled(context, 700),
      borderRadius: BorderRadius.circular(
        AppLayout.scaledValue(AppTheme.radiusLg),
      ),
      icon: Icon(Icons.chevron_right, key: ValueKey('$name-setting-arrow')),
      underline: const SizedBox.shrink(),
      isExpanded: true,
      alignment: AlignmentDirectional.centerEnd,
      style: _settingValueStyle,
      items: items,
      selectedItemBuilder: selectedItemBuilder,
      onChanged: onChanged,
    ),
  );

  Widget _choiceValue(String name, String label, bool selected) => Align(
    alignment: AlignmentDirectional.centerEnd,
    child: Text(
      label,
      key: selected ? ValueKey('$name-setting-value') : null,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
  );

  // 两种菜单共用同一旗帜槽位，不改变原选项行高；CN使用仓库的宪法旗图。
  Widget _flagLabel(String? country, String label, {bool enabled = true}) =>
      Row(
        children: [
          ExcludeSemantics(
            child: SizedBox(
              width: 20,
              height: 14,
              child: country == null
                  ? const Icon(Icons.devices, size: 14)
                  : country == 'CN'
                  ? ClipRect(
                      child: Transform.scale(
                        scale: 1.6,
                        child: Image.asset(
                          'packages/language/flags/cn.png',
                          fit: BoxFit.cover,
                        ),
                      ),
                    )
                  : SvgPicture.asset(
                      'packages/language/flags/${country.toLowerCase()}.svg',
                      fit: BoxFit.contain,
                    ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: enabled
                  ? null
                  : const TextStyle(color: AppTheme.textTertiary),
            ),
          ),
        ],
      );

  Widget _buildLanguageTile() {
    final language = AppLanguage.instance;
    final strings = Language.of(context);
    final locales = Language.menuLocales;
    return _buildChoiceTile<String?>(
      name: 'language',
      icon: Icons.translate_rounded,
      title: strings.languageSettings,
      value: language.selectedTag,
      items: [
        DropdownMenuItem<String?>(
          value: null,
          child: _flagLabel(null, strings.followSystem),
        ),
        for (final locale in locales)
          DropdownMenuItem<String?>(
            value: locale.toLanguageTag(),
            child: _flagLabel(
              Language.countryOf(locale),
              lookupAppStrings(locale).languageName,
            ),
          ),
      ],
      selectedItemBuilder: (_) => [
        _choiceValue(
          'language',
          language.strings.languageName,
          language.selectedTag == null,
        ),
        for (final locale in locales)
          _choiceValue(
            'language',
            lookupAppStrings(locale).languageName,
            language.selectedTag == locale.toLanguageTag(),
          ),
      ],
      onChanged: language.saving
          ? null
          : (tag) async {
              try {
                await language.select(tag);
              } catch (_) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Row(
                      children: [
                        const Icon(Icons.error_outline, color: Colors.white),
                        const SizedBox(width: 8),
                        Text(Language.of(context).languageSettings),
                      ],
                    ),
                  ),
                );
              }
            },
    );
  }

  String _networkLabel(CitizenCountry country) {
    final strings = Language.of(context);
    // 中国公民链是用户指定的界面文案，不改写链规中的国家六字段。
    // The requested China chain label does not replace the specification's six country-name fields.
    if (country.countryCode == 'CN') return strings.chinaCitizenChain;
    final language = Localizations.localeOf(context).languageCode;
    final key = language == 'zh'
        ? 'short_name_zh'
        : language == 'en'
        ? 'short_name_en'
        : 'short_name';
    return strings.citizenChain(country.countryName[key]!);
  }

  String _networkOptionLabel(CitizenCountry country) {
    final label = _networkLabel(country), number = country.cc58Format;
    return number == null ? label : '$label（#$number）';
  }

  Future<void> _chooseNetwork(CitizenNetwork current) async {
    var query = '';
    final strings = Language.of(context);
    await showModalBottomSheet<CitizenCountry>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, updateSearch) {
          final countries =
              _networks
                  .where(
                    (country) =>
                        query.isEmpty ||
                        _networkOptionLabel(
                          country,
                        ).toLowerCase().contains(query) ||
                        country.countryName.values.any(
                          (name) => name.toLowerCase().contains(query),
                        ) ||
                        country.name.toLowerCase().contains(query) ||
                        country.countryCode.toLowerCase().contains(query) ||
                        (country.cc58Format?.toString().contains(query) ??
                            false),
                  )
                  .toList()
                ..sort((a, b) {
                  if (a.cc58Format == 2027) {
                    return b.cc58Format == 2027 ? 0 : -1;
                  }
                  if (b.cc58Format == 2027) return 1;
                  return (a.cc58Format ?? 65535).compareTo(
                    b.cc58Format ?? 65535,
                  );
                });
          return SafeArea(
            child: SizedBox(
              key: const ValueKey('network-picker'),
              height: (MediaQuery.sizeOf(sheetContext).height * 0.7 + 72).clamp(
                0.0,
                MediaQuery.sizeOf(sheetContext).height * 0.95,
              ),
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppTheme.textTertiary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: TextField(
                      key: const ValueKey('network-search-field'),
                      style: const TextStyle(
                        fontSize: 16,
                        height: 1.5,
                        letterSpacing: 0.5,
                        fontWeight: FontWeight.w400,
                      ),
                      decoration: InputDecoration(
                        hintText: strings.networkSearchHint,
                        prefixIcon: const Icon(Icons.search_rounded, size: 24),
                        constraints: const BoxConstraints(minHeight: 0),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        hintStyle: const TextStyle(
                          fontSize: 16,
                          height: 1.5,
                          letterSpacing: 0.5,
                          fontWeight: FontWeight.w400,
                          color: AppTheme.textTertiary,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppTheme.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: AppTheme.primary,
                            width: 1.5,
                          ),
                        ),
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (value) => updateSearch(() {
                        query = value.trim().toLowerCase();
                      }),
                    ),
                  ),
                  if (countries.isEmpty)
                    Expanded(child: Center(child: Text(strings.networkNoMatch)))
                  else
                    Expanded(
                      child: ListView.builder(
                        key: const ValueKey('network-options'),
                        itemCount: countries.length,
                        itemBuilder: (_, index) {
                          final country = countries[index];
                          final selected =
                              country.countryCode == current.countryCode;
                          return ListTile(
                            key: ValueKey(
                              'network-option-${country.countryCode}',
                            ),
                            minTileHeight: kMinInteractiveDimension,
                            contentPadding: const EdgeInsetsDirectional.only(
                              start: 16,
                              end: 24,
                            ),
                            horizontalTitleGap: 16,
                            titleTextStyle: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.textSecondary,
                            ),
                            title: _flagLabel(
                              country.countryCode,
                              _networkOptionLabel(country),
                              enabled: country.enabled,
                            ),
                            selected: selected,
                            trailing: selected
                                ? const Icon(Icons.check_rounded, size: 24)
                                : null,
                            enabled: country.enabled,
                            // 保留实际SDK网络和启用限制；当前可用项只关闭弹层。
                            onTap: country.enabled
                                ? () => Navigator.of(sheetContext).pop(country)
                                : null,
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNetworkTile() {
    final current = context.read<CitizenNetwork?>();
    final country = current == null
        ? null
        : _networks
              .where((v) => v.countryCode == current.countryCode)
              .firstOrNull;
    return _buildChoiceRow(
      name: 'network',
      icon: Icons.language_rounded,
      title: Language.of(context).networkSettings,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: DefaultTextStyle(
              style: _settingValueStyle,
              child: _choiceValue(
                'network',
                country == null ? '' : _networkLabel(country),
                true,
              ),
            ),
          ),
          Icon(
            Icons.chevron_right,
            key: const ValueKey('network-setting-arrow'),
          ),
        ],
      ),
      onTap: current == null ? null : () => _chooseNetwork(current),
    );
  }

  Widget _buildHomeTabTile() {
    return SizedBox(
      key: const ValueKey('home-tab-setting-tile'),
      // 与“我的”主页的“设置”入口复用同一高度令牌，禁止两处随屏幕缩放后分叉。 / Reuse the same height token as the "Settings" entrance of the "My" homepage, and prohibit the two forks after scaling with the screen.
      height: AppLayout.serviceEntryHeight(context),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaledValue(16),
          // Switch 保持与安全设置同款视觉和触控区；少量上下留白只负责内部居中， / Switch maintains the same visual and touch area as the security settings; a small amount of upper and lower white is only responsible for the internal chering,
          // 卡片最终行高统一由 serviceEntryHeight 控制。 / The final line height of the card is unified by serviceEntryHeight.
          vertical: AppLayout.scaledValue(4),
        ),
        child: Row(
          children: [
            Container(
              width: AppLayout.scaledValue(36),
              height: AppLayout.scaledValue(36),
              decoration: BoxDecoration(
                color: AppTheme.primary.withAlpha(20),
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
              ),
              child: Icon(
                Icons.home_outlined,
                size: AppLayout.scaledValue(20),
                color: AppTheme.primary,
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(14)),
            Expanded(
              child: Text(
                Language.of(context).homeSettings,
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(15),
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
            Text(
              _openChatOnLaunch
                  ? Language.of(context).chatTab
                  : Language.of(context).squareTab,
              key: const ValueKey('home-tab-setting-value'),
              style: _settingValueStyle,
            ),
            SizedBox(width: AppLayout.scaledValue(8)),
            Switch(
              key: const ValueKey('home-tab-setting-switch'),
              value: _openChatOnLaunch,
              onChanged: _savingHomeTab ? null : _toggleHomeTab,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUpdateButton() {
    final state = _updateController.state;
    if (!state.hasUpdate) {
      return IconButton(
        key: const ValueKey('update-query'),
        tooltip: '${Language.of(context).update} · ${MaterialLocalizations.of(context).refreshIndicatorSemanticLabel}',
        onPressed: state.status == AppUpdateStatus.checking ? null : _checkUpdates,
        icon: const Icon(Icons.system_update_alt_rounded),
      );
    }

    final opening = state.status == AppUpdateStatus.opening;

    return SizedBox(
      height: AppLayout.scaledValue(30),
      child: FilledButton.icon(
        onPressed: opening ? null : _openUpdateStore,
        icon: const Icon(Icons.system_update_alt_rounded),
        label: Text(
          opening ? Language.of(context).opening : Language.of(context).update,
        ),
        style: FilledButton.styleFrom(
          padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(10)),
          textStyle: TextStyle(
            fontSize: AppLayout.scaledValue(12),
            fontWeight: FontWeight.w600,
          ),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  Future<void> _checkUpdates() async {
    await _updateController.check(force: true);
    if (!mounted) return;
    final error = _updateController.state.errorMessage;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
    }
  }
}

class _BlockedUsersPage extends StatefulWidget {
  const _BlockedUsersPage({
    required this.api,
    required this.resolveSession,
    this.cachedUsers,
    this.revision,
  });
  final SquareApiClient api;
  final Future<SquareSession> Function({bool refresh}) resolveSession;
  final Set<String>? cachedUsers;
  final Listenable? revision;

  @override
  State<_BlockedUsersPage> createState() => _BlockedUsersPageState();
}

class _BlockedUsersPageState extends State<_BlockedUsersPage> {
  List<String>? _users;
  bool _failed = false;
  bool _changed = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    widget.revision?.addListener(_identityChanged);
    _users = widget.cachedUsers?.toList();
  }

  @override
  void dispose() {
    widget.revision?.removeListener(_identityChanged);
    super.dispose();
  }

  void _identityChanged() {
    setState(() {
      _changed = true;
      _users = null;
    });
  }

  Future<void> _load() async {
    if (_changed || _loading) return;
    setState(() {
      _failed = false;
      _loading = true;
    });
    try {
      var session = await widget.resolveSession();
      if (!mounted || _changed) return;
      Set<String> rows;
      try {
        rows = await widget.api.blockedUsers(session, refresh: true);
      } on SquareApiException catch (error) {
        if (error.statusCode != 401) rethrow;
        // 仅明确401刷新一次；503和普通失败保留原重试入口，不反复握手。 / Refresh once only after an explicit 401; preserve the existing retry entry point for 503 and ordinary failures, without repeated handshakes.
        session = await widget.resolveSession(refresh: true);
        if (!mounted || _changed) return;
        rows = await widget.api.blockedUsers(session, refresh: true);
      }
      if (mounted && !_changed) setState(() => _users = rows.toList());
    } on Object {
      if (mounted && !_changed) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _unblock(String cid) async {
    if (_changed) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(Language.of(context).uiUnblock),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(Language.of(context).uiUnblock),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _changed) return false;
    try {
      final session = await widget.resolveSession();
      if (!mounted || _changed) return false;
      await widget.api.setBlocked(session, cid, false);
      return mounted && !_changed;
    } on Object {
      if (mounted && !_changed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiUnblockingFailedPleaseTry),
          ),
        );
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    final users = _users;
    return Scaffold(
      appBar: AppBar(title: Text(language.blockedUsers)),
      body: _changed
          ? Center(child: Text(language.uiTheIdentityHasBeen))
          : RefreshIndicator(
              onRefresh: _load,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (users == null || users.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: _failed
                            ? Text(language.uiBlacklistReadingFailedPlease)
                            : users == null
                            ? const SizedBox.shrink()
                            : Text(language.uiBlacklistIsEmpty),
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: users.length,
                      itemBuilder: (_, index) {
                        final cid = users[index];
                        return Dismissible(
                          key: ValueKey(cid),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            color: AppTheme.danger,
                            alignment: Alignment.centerRight,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              Language.of(context).uiUnblock,
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                          confirmDismiss: (_) => _unblock(cid),
                          onDismissed: (_) => setState(() => _users?.remove(cid)),
                          child: ListTile(title: Text(formatIdentityCidText(cid))),
                        );
                      },
                    ),
                ],
              ),
            ),
    );
  }
}
