part of 'chat.dart';

// 展示聊天入口、会话列表及原账户绑定状态。 / Display the chat entrance, session list and the binding status of the original account.

// 展示聊天列表和加号动作菜单，连接真实搜索、通讯录及创建入口。 / Display the chat list and the plus action menu, connect real search, address book and create entrance.

/// 聊天页加号菜单 4 个动作的可注入入口。 / The chat page plus menu has 4 actions that can be injected into the entrance.
///
/// 默认全为 null，各动作走真实实现；测试整体替换后即可断言路由， / The default is all null, and each action is actually implemented; after testing the overall replacement, assertions can be routed,
/// 而不会真的拉起相机、建群页或通讯录（它们会触发 Isar / ChatRuntime / 相机）。 / And it won't really pull up the camera, build a group page or address book (they will trigger Isar / ChatRuntime / camera).
class ChatEntryOpeners {
  const ChatEntryOpeners({
    this.openScan,
    this.openReceivePay,
    this.openChat,
    this.openAddFriend,
  });

  /// 扫一扫 = 交易·扫一扫统一分派（扫到用户码按收款人进入转账）。 / Scan = transaction · Scan unified distribution (scan to the user code to enter the transfer according to the payee).
  final ChatEntryOpener? openScan;

  /// 收付款 = 展示本账户账户码（收款码 `k=4` 生成方待实现）。 / Receipt and payment = display the account code of this account (the collection code `k=4` generator to be realized).
  final ChatEntryOpener? openReceivePay;

  /// 发起聊天 = 同一通讯录多选页，单人私聊、多人建群。 / Initiate a chat = multiple pages of the same address book, single-person private chat, multi-person group building.
  final ChatEntryOpener? openChat;

  /// 加好友 = 扫对方二维码写入本人通讯录。 / Add friends = Scan the QR code of the other party and write it into your address book.
  final ChatEntryOpener? openAddFriend;
}

/// 加号菜单单个动作的入口签名；默认钱包等依赖一律由真实实现内部解析， / The entrance signature of a single action in the plus menu; default wallets and other dependencies are all realized internally by reality,
/// 注入替身时不触碰 CitizenSDK 钱包、Isar 或相机。 / Do not touch the CitizenSDK wallet, Isar or camera when injecting a stand-in.
typedef ChatEntryOpener = Future<void> Function(BuildContext context);

/// 公民“聊天”Tab。 / Citizen "Chat" Tab.
///
/// 顶部为搜索框（进入 [ChatSearchPage]），右上角加号弹出 4 个入口： / At the top is the search box (enter [ChatSearchPage]), and the plus sign in the upper right corner pops up 4 entrances:
/// 扫一扫 / 收付款 / 加好友 / 发起聊天。会话列表在其下方。 / Scan / Receive payment / Add friends / Start a chat. The list of sessions is below it.
class ChatTab extends StatefulWidget {
  ChatTab({
    super.key,
    ChatStore? store,
    this.wallet,
    this.cidNumber,
    this.accountId,
    required this.runtime,
    this.selectedTab,
    this.tabIndex = 2,
    this.openers,
    this.profileApi,
    this.profileCache,
    this.profileMediaCache,
    this.sessionProvider,
    this.contactService,
  }) : store = store ?? runtime.store;

  /// 生产固定使用同一 ChatRuntime 的 Store；显式值只用于不启动原生运行时的组件测试。 / Production fixed Store using the same ChatRuntime; explicit values are only used for component testing without starting the native runtime.
  final ChatStore store;
  final CitizenSdk? wallet;
  final String? cidNumber;
  final String? accountId;
  final ChatRuntime runtime;
  final ValueListenable<int>? selectedTab;
  final int tabIndex;

  /// 加号菜单动作入口；仅测试注入，正式运行为 null 走真实实现。 / Plus menu action entrance; only test injection, officially run for null real implementation.
  final ChatEntryOpeners? openers;
  final CitizenProfileApi? profileApi;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquareSessionProvider? sessionProvider;
  final UserContactService? contactService;

  @override
  State<ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends State<ChatTab> {
  List<ChatConversationPreview> _conversations = const [];
  // 旧快照在删除事务提交前隐藏；附件清理期间允许新会话出现。
  final Set<String> _conversationDeletesInFlight = <String>{};
  late final CitizenProfileCache _profileCache =
      widget.profileCache ?? const CitizenProfileCache();
  late final CitizenProfileMediaCache _profileMediaCache =
      widget.profileMediaCache ?? CitizenProfileMediaCache();
  late final CitizenProfileApi _profileApi =
      widget.profileApi ?? CitizenProfileApi();
  Future<void> _profileRestore = Future<void>.value();
  SquareSessionProvider? _sessionProvider;
  UserContactService? _contactService;
  CitizenSdk? _wallet;
  AccountSecurityService? _accountSecurity;
  CurrentUserContext? _currentUserContext;
  bool _dependenciesReady = false;
  final Map<String, CitizenProfile> _peerProfiles = <String, CitizenProfile>{};
  final Map<String, CitizenProfileMediaSnapshot> _peerProfileMedia =
      <String, CitizenProfileMediaSnapshot>{};
  final Set<String> _resolvedPeerCidNumbers = <String>{};
  final Map<String, String> _peerContactRemarks = <String, String>{};
  String _cidNumber = '';
  String _accountId = '';

  late ChatConversationListController _listController;
  int _controllerGeneration = 0, _identityProbe = 0, _cacheSequence = 0;
  bool _checkingIdentity = false;
  StreamSubscription<bool>? _conversationChanges;
  int _previewRead = 0;
  final _profileRequests = <String, int>{};

  bool get _isTabSelected =>
      widget.selectedTab == null ||
      widget.selectedTab!.value == widget.tabIndex;

  bool get _isActive => _listController.isActive;

  @override
  void initState() {
    super.initState();
    _createListController();
    MembershipRevision.instance.listenable.addListener(_onMembershipChanged);
    widget.selectedTab?.addListener(_onSelectedTabChanged);
    CitizenProfileCache.revision.addListener(_onProfileRevision);
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestCoordinate());
  }

  void _onConnectionState() {
    if (mounted) {
      setState(() {});
    }
  }

  void _createListController() {
    final generation = ++_controllerGeneration;
    _listController = ChatConversationListController(
      runtime: widget.runtime,
      onCoordinate: () => _reload(syncFirst: true),
      onRefresh: (account) => _syncAndRefresh(account, generation),
    );
    _listController.addListener(_onConnectionState);
    _listController.start(visible: _isTabSelected);
  }

  void _resetScope() {
    _stopWatchingConversations();
    _reloadGeneration++;
    _listController.dispose();
    _createListController();
    _conversations = const [];
    _peerProfiles.clear();
    _peerProfileMedia.clear();
    _resolvedPeerCidNumbers.clear();
    _profileRequests.clear();
    _peerContactRemarks.clear();
    _conversationDeletesInFlight.clear();
    _cidNumber = '';
    _accountId = '';
  }

  bool _displayCurrent(int generation, String cid, String account) =>
      mounted &&
      !_checkingIdentity &&
      generation == _reloadGeneration &&
      cid == _cidNumber &&
      account == _accountId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) {
      return;
    }
    _blocksApi = context.read<SquareApiClient?>();
    _blocksApi?.blockRevision.addListener(_onBlocksChanged);
    if (widget.cidNumber != null && widget.accountId != null) {
      _wallet = widget.wallet;
      _currentUserContext = context.read<CurrentUserContext?>();
      _sessionProvider = widget.sessionProvider;
      _contactService = widget.contactService;
      _dependenciesReady = true;
      return;
    }
    final runtime = context.read<CitizenSdk>();
    final accountSecurity = context.read<AccountSecurityService>();
    final currentUserContext = context.read<CurrentUserContext>();
    _currentUserContext = currentUserContext;
    _wallet = widget.wallet ?? runtime;
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _contactService =
        widget.contactService ??
        context.read<UserContactService?>() ??
        UserContactService(
          accountSecurity: accountSecurity,
          currentUserContext: currentUserContext,
          sessionProvider: _sessionProvider!,
        );
    _accountSecurity = accountSecurity;
    accountSecurity.revision.addListener(_onWalletsChanged);
    _dependenciesReady = true;
  }

  @override
  void didUpdateWidget(covariant ChatTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTab != widget.selectedTab) {
      oldWidget.selectedTab?.removeListener(_onSelectedTabChanged);
      widget.selectedTab?.addListener(_onSelectedTabChanged);
    }
    if (oldWidget.cidNumber != widget.cidNumber ||
        oldWidget.accountId != widget.accountId ||
        oldWidget.runtime != widget.runtime ||
        oldWidget.store != widget.store) {
      _identityProbe++;
      _checkingIdentity = false;
      _resetScope();
      _sessionProvider = widget.sessionProvider ?? _sessionProvider;
      _contactService = widget.contactService ?? _contactService;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _requestCoordinate();
        }
      });
    }
    _onSelectedTabChanged();
  }

  @override
  void dispose() {
    _blocksApi?.blockRevision.removeListener(_onBlocksChanged);
    MembershipRevision.instance.listenable.removeListener(_onMembershipChanged);
    CitizenProfileCache.revision.removeListener(_onProfileRevision);
    _accountSecurity?.revision.removeListener(_onWalletsChanged);
    widget.selectedTab?.removeListener(_onSelectedTabChanged);
    _stopWatchingConversations();
    _listController.dispose();
    super.dispose();
  }

  void _onMembershipChanged() {
    final event = MembershipRevision.instance.listenable.value;
    if (mounted && event != null && event.cidNumber == _cidNumber) {
      setState(() {});
    }
  }

  void _onProfileRevision() {
    final event = CitizenProfileCache.revision.value;
    if (!mounted || event == null) {
      return;
    }
    final matches = _conversations.any(
      (preview) => !preview.isGroup && preview.peerUserId == event.cidNumber,
    );
    if (!matches) {
      return;
    }
    unawaited(_readCachedPeerProfiles(_conversations, force: true));
  }

  void _onSelectedTabChanged() {
    _listController.setVisible(_isTabSelected);
    if (_isActive) {
      _requestCoordinate();
    } else {
      _pauseSync();
    }
  }

  /// init、进入 Tab、App resume 全部汇入同一个 coordinator；同一时刻只允许 / Init, enter Tab, App resume are all transferred to the same coordinator; only allowed at the same time
  /// 一个 reload/sync 链，避免系统 UI 导致 lifecycle 抖动时重复初始化。 / A reload/sync chain to avoid repeated initialization when the system UI causes lifecycle jitter.
  void _requestCoordinate() => _listController.requestCoordinate();

  Future<void> _onWalletsChanged() async {
    final probe = ++_identityProbe;
    setState(() => _checkingIdentity = true);
    try {
      final identity = await _readIdentity();
      if (!mounted || probe != _identityProbe) {
        return;
      }
      if (identity.accountId == _accountId &&
          identity.cidNumber == _cidNumber) {
        return;
      }
      final previous = _accountId;
      setState(_resetScope);
      if (previous.isNotEmpty) {
        await widget.runtime.invalidateAccount(previous);
      }
      if (!mounted || probe != _identityProbe) {
        return;
      }
      _checkingIdentity = false;
      _requestCoordinate();
    } on Object catch (error) {
      debugPrint(
        '[ChatTrace] direction=local stage=identity code=${chatDiagnosticCode(error)}',
      );
      if (mounted && probe == _identityProbe) {
        setState(() {
          _resetScope();
        });
      }
    } finally {
      if (mounted && probe == _identityProbe) {
        setState(() => _checkingIdentity = false);
        unawaited(_listController.refreshLocal(_accountId));
      }
    }
  }

  /// 本地加载世代号。切默认钱包后并发 reload 乱序完成时，旧身份不得覆写 / Local load generation. When concurrent reloads finish out of order after changing the default wallet, results for an old identity must not overwrite
  /// 新身份；网络与 MLS 后台任务由 聊天列表控制器的内部世代隔离。 / New identity; network and MLS background tasks are isolated by the internal generation of the chat list controller.
  SquareApiClient? _blocksApi;

  void _onBlocksChanged() {
    if (mounted) setState(() {});
  }

  bool _visibleConversation(ChatConversationPreview preview) =>
      preview.isGroup ||
      _blocksApi?.isBlocked(_cidNumber, preview.peerUserId) != true;

  int _reloadGeneration = 0;

  List<ChatConversationPreview> _withoutDeletingConversations(
    Iterable<ChatConversationPreview> conversations,
  ) => conversations
      .where(
        (preview) =>
            !_conversationDeletesInFlight.contains(preview.conversationId),
      )
      .toList(growable: false);

  Future<void> _reload({bool syncFirst = false}) async {
    if (!_isActive) {
      return;
    }
    final generation = ++_reloadGeneration;
    setState(() {});
    String? serviceAccountId;
    String? serviceCidNumber;
    var phase = 'read_identity';
    try {
      final identity = await _readIdentity();
      final activeWallet = widget.accountId ?? identity.accountId;
      final ownerUserId = widget.cidNumber ?? identity.cidNumber;
      if (!_isActive) {
        return;
      }
      if (!mounted || generation != _reloadGeneration) {
        return;
      }
      setState(() {
        if (_cidNumber != ownerUserId || _accountId != activeWallet) {
          _stopWatchingConversations();
          _conversations = const [];
          _peerContactRemarks.clear();
          _peerProfiles.clear();
          _peerProfileMedia.clear();
          _resolvedPeerCidNumbers.clear();
          _profileRequests.clear();
        }
        _cidNumber = ownerUserId;
        _accountId = activeWallet;
      });
      if (ownerUserId.isEmpty) {
        // 默认账户未注册 CID 是合法状态；禁止回退到其他账户，必须在此 / The default account is not registered. CID is in a legal state; it is forbidden to return to other accounts. It must be here.
        // 短路。会话存储读取第一步就要解析密钥绑定,对未注册身份必抛 / Short circuit. The first step of session storage reading is to parse the key binding, and the unregistered identity must be thrown away.
        // 缺失身份时保持所属账户隔离，不读其它账户缓存或启动实时连接。 / When the identity is missing, keep the account isolated, do not read the cache of other accounts or start the real-time connection.
        _pauseSync();
        return;
      }
      // 本地阶段只读 ChatIsar。发送队列、Realtime、MLS、FCM 与唤醒端点 / Only read ChatIsar in the local stage. Sending queue, Realtime, MLS, FCM and wake-up endpoint
      // 全部在本地结果显示后静默执行，不得延长本地加载过程。 / All of them will be executed silently after the local results are displayed, and the local loading process shall not be extended.
      unawaited(
        _loadChatBlocks(
          _blocksApi,
          _sessionProvider,
          ownerUserId,
          activeWallet,
          refresh: syncFirst,
        ),
      );
      if (activeWallet.isNotEmpty) {
        serviceAccountId = activeWallet;
        serviceCidNumber = ownerUserId;
      }
      phase = 'read_preview';
      await _readConversationPreviews(
        accountId: activeWallet,
        owner: ownerUserId,
        controllerGeneration: _controllerGeneration,
        refreshRemote: syncFirst,
      );
    } catch (error, stack) {
      logChatPreviewFailure('tab', phase, error, stack);
      if (mounted && generation == _reloadGeneration) {
        debugPrint(
          '[ChatTrace] direction=local stage=preview code=${chatDiagnosticCode(error)}',
        );
      }
    }
    if (serviceAccountId != null &&
        serviceCidNumber != null &&
        mounted &&
        _isActive &&
        generation == _reloadGeneration) {
      _listController.configureScope(serviceAccountId);
      _watchConversations(serviceCidNumber, serviceAccountId);
    }
  }

  /// 本地首屏完成后静默收敛聊天服务。该 Future 不进入页面 loading/error， / After the completion of the local first screen, the chat service will converge silently. The Future does not enter the page loading/error,
  /// 服务失败时保留已经显示的本地列表，由后续连接恢复或下一次进入页面重试。 / When the service fails, keep the local list that has been displayed and restore it by subsequent connections or try again the next time you enter the page.
  Iterable<String> _directPeerCidNumbers(
    List<ChatConversationPreview> conversations,
  ) sync* {
    final seen = <String>{};
    for (final preview in conversations) {
      final cidNumber = preview.peerUserId.trim();
      if (!preview.isGroup && cidNumber.isNotEmpty && seen.add(cidNumber)) {
        yield cidNumber;
      }
    }
  }

  /// Chat UI 只按 CID 联合读取 UserIsar 公开资料；不会向 ChatIsar 增加头像、昵称或会员列。 / Chat UI only reads UserIsar public information jointly according to CID; it will not add avatars, nicknames or member columns to ChatIsar.
  Future<void> _readCachedPeerProfiles(
    List<ChatConversationPreview> conversations, {
    bool force = false,
  }) async {
    final generation = _reloadGeneration,
        owner = _cidNumber,
        account = _accountId;
    final profiles = widget.profileCache ?? _profileCache;
    final mediaCache = widget.profileMediaCache ?? _profileMediaCache;
    await Future.wait(
      _directPeerCidNumbers(conversations).map((peer) async {
        if (!force && _resolvedPeerCidNumbers.contains(peer)) {
          final profile = _peerProfiles[peer];
          final path = _peerProfileMedia[peer]?.avatarPath;
          if (profile?.avatarKey?.trim().isNotEmpty != true ||
              path != null && File(path).existsSync()) {
            return;
          }
        }
        final request = ++_cacheSequence;
        _profileRequests[peer] = request;
        try {
          final profile = await profiles.read(peer);
          if (profile == null ||
              profile.cidNumber != peer ||
              !_displayCurrent(generation, owner, account) ||
              _profileRequests[peer] != request) {
            return;
          }
          final media = await mediaCache.read(profile);
          if (!_displayCurrent(generation, owner, account) ||
              _profileRequests[peer] != request) {
            return;
          }
          final previous = _peerProfiles[peer];
          if (previous != null && previous.profileAt > profile.profileAt) {
            return;
          }
          _peerProfiles[peer] = profile;
          _peerProfileMedia[peer] = media;
          _resolvedPeerCidNumbers.add(peer);
        } on Object {
          /* 单个本地资料故障不阻塞本机消息列表。 / A single local data failure does not block the local message list. */
        }
      }),
    );
    if (force && _displayCurrent(generation, owner, account)) {
      setState(() {});
    }
  }

  /// 会话标题先用 ChatIsar 已有预览立即显示；公开资料缓存随后把中性头像替换为真实 / The conversation title is displayed immediately with ChatIsar's preview; the public information cache then replaces the neutral avatar with the real one.
  /// 头像。进入页的远端补齐在本地结果之后执行，沿用资料模块的限速及持久存储。 / Avatar. The remote replenishment of the page is executed after the local results, following the speed limit and persistent storage of the data module.
  Future<void> _hydratePeerProfiles(
    List<ChatConversationPreview> conversations, {
    bool refreshRemote = false,
  }) async {
    final generation = _reloadGeneration,
        owner = _cidNumber,
        account = _accountId;
    unawaited(_hydrateContactRemarks(conversations));
    try {
      await _readCachedPeerProfiles(conversations, force: refreshRemote);
      if (_displayCurrent(generation, owner, account)) {
        setState(() {});
        if (refreshRemote && _isActive) {
          _restorePeerProfiles(conversations, generation, owner, account);
        }
      }
    } on Exception {
      // 公开资料是 Chat UI 的联合展示数据；失败不影响加密会话本身。 / Public data is the joint display data of Chat UI; failure does not affect the encryption session itself.
    }
  }

  /// 同一页面批次排队、最多两个读取；迟到结果不得跨CID或账户回填。 / Batch queues on the same page, up to two readings; late results cannot be filled back across CID or accounts.
  void _restorePeerProfiles(
    List<ChatConversationPreview> conversations,
    int generation,
    String owner,
    String account,
  ) {
    final entries = <String, ChatConversationPreview>{
      for (final preview in conversations)
        if (!preview.isGroup && preview.peerUserId.trim().isNotEmpty)
          preview.peerUserId: preview,
    }.values.toList(growable: false);
    bool current() => _displayCurrent(generation, owner, account) && _isActive;
    _profileRestore = _profileRestore.then((_) async {
      try {
        if (!current() || entries.isEmpty) return;
        final user = await _currentUserContext?.resolve();
        final binding = user?.binding;
        final sessions = _sessionProvider;
        if (!current() ||
            binding == null ||
            sessions == null ||
            binding.cidNumber != owner ||
            binding.accountId != account) {
          return;
        }
        var next = 0;
        Future<void> read() async {
          while (current() && next < entries.length) {
            final preview = entries[next++];
            try {
              final result = await _profileApi.refreshOnEntry(
                preview.peerUserId,
                binding: binding,
                sessions: sessions,
                cache: widget.profileCache ?? _profileCache,
                mediaCache: widget.profileMediaCache ?? _profileMediaCache,
                isCurrentIdentity: current,
              );
              if (!current()) return;
              if (result != null) {
                await _readCachedPeerProfiles([preview], force: true);
              }
            } on Object {
              // 单个头像恢复失败保持原本地展示，不显示连接或资料提示。 / If a single avatar recovery fails, it will remain displayed in its original state, and the connection or data prompt will not be displayed.
            }
          }
        }

        await Future.wait([read(), read()]);
      } on Object {
        // 当前身份尚未就绪时保持本地列表，下次进入沿原资料入口恢复。 / Maintain the local list when the current identity is not ready, and restore it along the original data entrance next time.
      }
    });
  }

  /// 通讯录备注是本机私人数据，只与当前 CID 下的直接会话联合展示。读取失败不阻塞 / The address book notes are local private data and are only displayed in conjunction with the direct session under the current CID. Reading failure does not block
  /// ChatIsar 首屏，也不允许用 CID 代替昵称回退到界面。 / On the first screen of ChatIsar, it is also not allowed to use CID instead of nicknames to revert to the interface.
  Future<void> _hydrateContactRemarks(
    List<ChatConversationPreview> conversations,
  ) async {
    final ownerUserId = _cidNumber,
        generation = _reloadGeneration,
        account = _accountId;
    if (ownerUserId.isEmpty) {
      return;
    }
    final contactService = _contactService;
    if (contactService == null) {
      return;
    }
    final peers = _directPeerCidNumbers(conversations).toSet();
    try {
      final contacts = await contactService.getContacts();
      if (!_displayCurrent(generation, ownerUserId, account)) {
        return;
      }
      final remarks = <String, String>{
        for (final contact in contacts)
          if (peers.contains(contact.cidNumber) &&
              contact.contactRemark.trim().isNotEmpty)
            contact.cidNumber: contact.contactRemark.trim(),
      };
      setState(() {
        _peerContactRemarks
          ..removeWhere((cidNumber, _) => peers.contains(cidNumber))
          ..addAll(remarks);
      });
    } on Exception {
      // 通讯录不可用不影响消息收发；卡片继续显示公开昵称或稳定默认昵称。 / The unavailability of the address book does not affect the sending and receiving of messages; the card continues to display public nicknames or stable default nicknames.
    }
  }

  void _stopWatchingConversations() {
    unawaited(_conversationChanges?.cancel());
    _conversationChanges = null;
  }

  void _watchConversations(String owner, String account) {
    if (_conversationChanges != null) return;
    final controller = _listController;
    _conversationChanges = widget.store
        .watchConversationChanges(ownerUserId: owner, currentAccountId: account)
        .asyncMap((_) => controller.refreshLocal(account))
        .listen(
          (_) {},
          onError: (Object error) {
            debugPrint(
              '[ChatTrace] direction=local stage=preview code=${chatDiagnosticCode(error)}',
            );
            if (mounted &&
                identical(controller, _listController) &&
                owner == _cidNumber &&
                account == _accountId) {
              _stopWatchingConversations();
            }
          },
        );
  }

  Future<bool> _syncAndRefresh(String accountId, int controllerGeneration) =>
      _readConversationPreviews(
        accountId: accountId,
        owner: _cidNumber,
        controllerGeneration: controllerGeneration,
      );

  Future<bool> _readConversationPreviews({
    required String accountId,
    required String owner,
    required int controllerGeneration,
    bool refreshRemote = false,
  }) async {
    final generation = _reloadGeneration;
    if (controllerGeneration != _controllerGeneration) {
      return false;
    }
    if (!_isActive || _accountId != accountId) {
      return false;
    }
    final request = ++_previewRead;
    final conversations = await widget.store.readConversationPreviews(
      ownerUserId: owner,
      currentAccountId: accountId,
    );
    if (request != _previewRead ||
        !_displayCurrent(generation, owner, accountId) ||
        !_isActive ||
        controllerGeneration != _controllerGeneration) {
      return false;
    }
    final visible = _withoutDeletingConversations(conversations);
    final refreshProfiles =
        refreshRemote ||
        _directPeerCidNumbers(
          visible,
        ).any((peer) => !_resolvedPeerCidNumbers.contains(peer));
    setState(() {
      _conversations = visible;
    });
    unawaited(_hydratePeerProfiles(visible, refreshRemote: refreshProfiles));
    return true;
  }

  void _pauseSync() {
    _listController.pause();
  }

  Future<({String cidNumber, String accountId})> _readIdentity() async {
    if (widget.cidNumber != null && widget.accountId != null) {
      return (cidNumber: widget.cidNumber!, accountId: widget.accountId!);
    }
    final currentUserContext = _currentUserContext;
    if (currentUserContext != null) {
      return _resolveChatIdentity(currentUserContext);
    }
    final current = await widget.runtime.readCurrentUser();
    return (cidNumber: current.userId, accountId: current.accountId);
  }

  /// 确认后先隐藏旧卡片，事务提交后按本机会话表显示后续消息。
  Future<void> _deleteConversationInBackground(String conversationId) async {
    final generation = _controllerGeneration,
        cid = _cidNumber,
        account = _accountId;
    bool current() =>
        mounted &&
        generation == _controllerGeneration &&
        cid == _cidNumber &&
        account == _accountId;
    if (!_conversationDeletesInFlight.add(conversationId)) {
      return;
    }
    setState(() {
      _conversations = _conversations
          .where((item) => item.conversationId != conversationId)
          .toList(growable: false);
    });
    var committed = false;
    try {
      await widget.runtime.deleteLocalConversation(
        conversationId,
        onCommitted: () {
          committed = true;
          if (current()) {
            _conversationDeletesInFlight.remove(conversationId);
            unawaited(_listController.refreshLocal(account));
          }
        },
      );
    } catch (error) {
      debugPrint(
        '[ChatTrace] direction=local stage=delete code=${chatDiagnosticCode(error)}',
      );
      if (current() && !committed) {
        _conversationDeletesInFlight.remove(conversationId);
        if (!_checkingIdentity) await _reload();
      }
    }
  }

  Future<void> _confirmAndDeleteConversation(
    ChatConversationPreview preview,
  ) async {
    final generation = _controllerGeneration,
        cid = _cidNumber,
        account = _accountId;
    final confirmed = await _confirmDeleteConversationList(context);
    if (!confirmed ||
        !mounted ||
        _checkingIdentity ||
        generation != _controllerGeneration ||
        cid != _cidNumber ||
        account != _accountId) {
      return;
    }
    unawaited(_deleteConversationInBackground(preview.conversationId));
  }

  Future<void> _toggleConversationPin(
    ChatConversationPreview preview,
    int generation,
    String cid,
    String account,
  ) async {
    bool current() =>
        mounted &&
        !_checkingIdentity &&
        _isActive &&
        generation == _controllerGeneration &&
        cid == _cidNumber &&
        account == _accountId;
    if (!current()) return;
    try {
      await widget.store.setConversationPinned(
        ownerUserId: cid,
        currentAccountId: account,
        conversationId: preview.conversationId,
        isPinned: !preview.isPinned,
      );
      if (!current()) return;
      final conversations = await widget.store.readConversationPreviews(
        ownerUserId: cid,
        currentAccountId: account,
      );
      if (current()) {
        setState(
          () => _conversations = _withoutDeletingConversations(conversations),
        );
      }
    } on Object catch (error) {
      debugPrint(
        '[ChatTrace] direction=local stage=delete code=${chatDiagnosticCode(error)}',
      );
    }
  }

  void _openConversation(ChatConversationPreview preview) {
    if (!_requireChatIdentity()) {
      return;
    }
    if (preview.isGroup) {
      openGroupChat(
        context,
        groupId: preview.conversationId,
        title: preview.title,
        onDeleteConversation: () =>
            _deleteConversationInBackground(preview.conversationId),
      ).then((_) => _reload());
      return;
    }
    _openDirectConversation(preview);
  }

  /// 没有默认钱包账户时不发起业务动作；冷热钱包均可作为当前账户。 / When there is no default wallet account, do not initiate business actions; hot and cold wallets can be used as current accounts.
  bool _requireAccount() {
    if (_checkingIdentity) {
      return false;
    }
    if (_accountId.isEmpty) {
      return false;
    }
    return true;
  }

  /// 聊天业务先由公民号门禁判定；私信、群聊、加好友动作继续复核账户与 CID。 / Chat business will be judged by the citizen account access control first; private message, group chat, and friend addition actions will continue to review the account and CID.
  ///
  /// 未注册时只保留页面内统一注册引导；动作不得绕过引导直接弹注册面板。 / If you are not registered, only keep the unified registration guide on the page; the action must not bypass the guide and directly pop up the registration panel.
  bool _requireChatIdentity() {
    if (!_requireAccount()) {
      return false;
    }
    if (_cidNumber.isEmpty) {
      _requestCoordinate();
      return false;
    }
    return true;
  }

  /// 加号菜单动作分派。 / The action of the plus sign menu is assigned.
  Future<void> _onEntryAction(_ChatEntryAction action) async {
    switch (action) {
      case _ChatEntryAction.scan:
        await _openScan();
      case _ChatEntryAction.receivePay:
        await _openReceivePay();
      case _ChatEntryAction.startChat:
        await _openCidEntry(_openChat);
      case _ChatEntryAction.addFriend:
        await _openCidEntry(_openAddFriend);
    }
  }

  Future<void> _openCidEntry(Future<void> Function() open) async {
    if (_requireAccount() && _cidNumber.isNotEmpty) {
      await open();
      return;
    }
    final ready = await allowCidActionOrOpenRegistration(
      context,
      onRegistered: _requestCoordinate,
    );
    if (!mounted || !ready) return;
    await _reload();
    if (mounted) await open();
  }

  /// 扫一扫 = 交易·扫一扫统一分派；扫到用户码按收款人进入转账。 / Scan = transaction · Scan unified distribution; scan the user code to enter the transfer according to the payee.
  Future<void> _openScan() async {
    final opener = widget.openers?.openScan;
    if (opener != null) {
      await opener(context);
      return;
    }
    final walletPort = _wallet;
    if (walletPort == null) {
      return;
    }
    final wallet = (await walletPort.getWalletState().result).defaultAccount;
    if (!mounted) {
      return;
    }
    await context.read<ScanDispatch>().openScanDispatchFlow(
      context: context,
      paymentWallet: wallet,
    );
  }

  /// 收付款 = 展示本账户账户码（`k=5`），他人扫码后按账户向我转账。 / Receive and pay = display the account code of this account (`k=5`), and transfer money to me according to the account after others scan the code.
  ///
  /// 本入口最终归属是收款码（`k=4`，带金额与备注、临时有效），当前其生成方尚未实现， / The final attribution of this entrance is the collection code (`k=4`, with amount and remarks, temporarily valid). At present, its generator has not been realized.
  /// 暂出账户码；收款码落地时只切这一处，码型契约由共享 QR registry 固定。 / Temporary account code; only this place is cut when the collection code is landed, and the code-type contract is fixed by the shared QR registry.
  Future<void> _openReceivePay() async {
    if (!_requireAccount()) {
      return;
    }
    final opener = widget.openers?.openReceivePay;
    if (opener != null) {
      await opener(context);
      return;
    }
    final walletPort = _wallet;
    if (walletPort == null) {
      return;
    }
    final wallet = (await walletPort.getWalletState().result).defaultAccount;
    if (!mounted) {
      return;
    }
    if (wallet == null) {
      return;
    }
    await showWalletQrDialog(
      context,
      accountId: wallet.accountId,
      accountName: wallet.name,
    );
  }

  /// 统一选择联系人；选择页退出后以当前有效上下文打开原聊天页面。 / Select the contact person uniformly; after exiting the selection page, open the original chat page with the current valid context.
  Future<void> _openChat() async {
    if (!_requireChatIdentity()) return;
    final opener = widget.openers?.openChat;
    if (opener != null) {
      await opener(context);
      return;
    }
    final result = await Navigator.of(context).push<ChatCreateResult>(
      MaterialPageRoute<ChatCreateResult>(
        builder: (_) => ChatCreatePage(
          runtime: widget.runtime,
          contactService: _contactService,
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result.isGroup) {
      await openGroupChat(
        context,
        groupId: result.targetId,
        title: result.title,
        expectedOwner: result.owner,
      );
    } else {
      await openDirectChat(
        context,
        peerUserId: result.targetId,
        title: result.title,
        expectedOwner: result.owner,
      );
    }
    if (mounted) await _reload();
  }

  /// 加好友 = 扫对方二维码写入本人密文通讯录。 / Add friends = Scan the other party's QR code and write it into your password address book.
  Future<void> _openAddFriend() async {
    if (!_requireChatIdentity()) {
      return;
    }
    final opener = widget.openers?.openAddFriend;
    if (opener != null) {
      await opener(context);
      return;
    }
    await scanAndAddContact(context);
  }

  /// 搜索 = 进入独立搜索页；透传 store 与账户，避免搜索页重复解析依赖。 / Search = enter the independent search page; pass through the store and account to avoid the search page's repeated parsing dependencies.
  Future<void> _openSearch() async {
    if (!_requireChatIdentity()) {
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ChatSearchPage(
          store: widget.store,
          cidNumber: _cidNumber,
          accountId: _accountId,
          contactService: _contactService,
        ),
      ),
    );
  }

  void _openGroupManage(ChatConversationPreview preview) {
    if (!_requireChatIdentity()) {
      return;
    }
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => GroupManagePage(
              groupId: preview.conversationId,
              cidNumber: _cidNumber,
            ),
          ),
        )
        .then((_) => _reload());
  }

  void _openDirectConversation(ChatConversationPreview preview) {
    if (!_visibleConversation(preview)) return;
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (_) => ChatConversationPage(
                conversationId: ChatRuntime.directConversationId(
                  _cidNumber,
                  preview.peerUserId,
                ),
                runtime: widget.runtime,
                initialProfile: _peerProfiles[preview.peerUserId],
                initialProfileMedia: _peerProfileMedia[preview.peerUserId],
                profileApi: widget.profileApi,
                profileCache: _profileCache,
                profileMediaCache: _profileMediaCache,
                sessionProvider: _sessionProvider,

                currentUserId: _cidNumber,
                accountId: _accountId,
                peerUserId: preview.peerUserId,
                title: preview.title,
                onDeleteConversation: () =>
                    _deleteConversationInBackground(preview.conversationId),
              ),
            ),
          )
          .then((_) => _reload()),
    );
  }

  ChatConversationListItem _conversationItem(
    BuildContext context,
    ChatConversationPreview preview,
  ) {
    final profile = _peerProfiles[preview.peerUserId];
    final media = _peerProfileMedia[preview.peerUserId];
    final resolved = _resolvedPeerCidNumbers.contains(preview.peerUserId);
    final publicName = preview.isGroup
        ? preview.title
        : ProfilePresentation.forIdentityKey(
            preview.peerUserId,
          ).resolveDisplayName(
            publicName: profile?.displayName ?? preview.title,
          );
    final remark = _peerContactRemarks[preview.peerUserId]?.trim() ?? '';
    final title = !preview.isGroup && remark.isNotEmpty
        ? '$remark（$publicName）'
        : publicName;
    final leading = preview.isGroup
        ? CircleAvatar(
            radius: AppLayout.scaled(context, 22),
            backgroundColor: AppTheme.primary.withAlpha(20),
            child: const Icon(Icons.groups_outlined, color: AppTheme.primary),
          )
        : ProfileAvatar(
            size: AppLayout.scaled(context, 44),
            seed: preview.peerUserId,
            memberUser: profile?.userIdentity,
            resolveMemberUser: true,
            imagePath: media?.avatarPath,
            userImageSet: resolved
                ? profile?.avatarKey?.trim().isNotEmpty == true
                : true,
            cidLevel: profile?.cidLevel,
            memberLevel: profile?.memberLevel,
            membergateActive: profile?.membergateActive ?? false,
            showBadge: resolved,
            badgeOverflow: ProfileAvatar.compactBadgeOverflow,
          );
    final generation = _controllerGeneration,
        cid = _cidNumber,
        account = _accountId;
    return ChatConversationListItem(
      id: preview.conversationId,
      isPinned: preview.isPinned,
      onTogglePin: () =>
          _toggleConversationPin(preview, generation, cid, account),
      onVoice: () {},
      onVideo: () {},
      title: title,
      subtitle: preview.lastMessage,
      updatedAt: preview.lastUpdatedAt,
      unreadCount: preview.unreadCount,
      leading: leading,
      onTap: () => _openConversation(preview),
      onDelete: () => _confirmAndDeleteConversation(preview),
      onLongPress: preview.isGroup ? () => _openGroupManage(preview) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ChatConversationOverview(
      key: ValueKey('$_cidNumber:$_accountId'),
      showConnectionIndicator: _listController.connectionLabel != null,
      header: ChatSectionHeader<_ChatEntryAction>(
        onAction: _onEntryAction,
        actions: [
          for (final item in _chatEntryItems)
            ChatHeaderAction<_ChatEntryAction>(
              value: item.action,
              label: item.label,
              icon: item.asset != null
                  ? SvgPicture.asset(
                      item.asset!,
                      width: AppLayout.scaled(context, 18),
                      height: AppLayout.scaled(context, 18),
                      colorFilter: const ColorFilter.mode(
                        Colors.white,
                        BlendMode.srcIn,
                      ),
                    )
                  : Icon(
                      item.icon,
                      size: AppLayout.scaled(context, 20),
                      color: Colors.white,
                    ),
            ),
        ],
      ),
      onRefresh: () => _reload(syncFirst: true),
      onSearch: () => unawaited(_openSearch()),
      items: [
        for (final preview
            in _checkingIdentity ? <ChatConversationPreview>[] : _conversations)
          if (_visibleConversation(preview))
            _conversationItem(context, preview),
      ],
    );
  }
}

/// 加号菜单的 4 个动作。 / The 4 actions of the plus menu.
enum _ChatEntryAction { scan, receivePay, startChat, addFriend }

/// 加号菜单的一项：图标 + 文案。 / One item of the plus menu: icon + copy.
///
/// [asset] 与 [icon] 二选一：扫一扫必须用与「交易 → 扫一扫」同一份 / [Asset] and [icon] choose one: Scanning must use the same copy as "Transaction → Scan"
/// `assets/icons/scan-line.svg`（扫码图标），不能拿 Material 的二维码图标顶替。 / `assets/icons/scan-line.svg` (scan icon), cannot be replaced by the QR code icon of Material.
class _ChatEntryItem {
  const _ChatEntryItem(this.action, this.label, {this.icon, this.asset});

  final _ChatEntryAction action;
  final String label;
  final IconData? icon;
  final String? asset;
}

const List<_ChatEntryItem> _chatEntryItems = [
  _ChatEntryItem(
    _ChatEntryAction.scan,
    '扫一扫',
    asset: 'packages/citizen_assets/icons/scan-line.svg',
  ),
  _ChatEntryItem(
    _ChatEntryAction.receivePay,
    '收付款',
    icon: Icons.payments_outlined,
  ),
  _ChatEntryItem(
    _ChatEntryAction.addFriend,
    '加好友',
    icon: Icons.person_add_alt_1_outlined,
  ),
  // 与底部导航「聊天」tab 同一个图标，保持同一语义同一形。 / The same icon as the "Chat" tab at the bottom of the navigation, maintaining the same semantics and shape.
  _ChatEntryItem(
    _ChatEntryAction.startChat,
    '发起聊天',
    icon: Icons.textsms_outlined,
  ),
];

Future<bool> _confirmDeleteConversationList(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(Language.of(context).uiDeleteChatHistory),
      content: Text(Language.of(context).uiAreYouSureYou449),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(MaterialLocalizations.of(context).deleteButtonTooltip),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// 群聊打开器；测试可注入替身，正式运行走 [openGroupChat]。 / Group chat opener; the test can inject the alias and officially run [openGroupChat].

// 展示会话列表、菜单与连接状态。 / Display the session list, menu and connection status.

// 呈现会话概览、搜索和滑动操作，协调菜单布局及防重复动作。 / Present session overview, search and sliding operations, and coordinate menu layout and anti-duplication actions.

class ChatHeaderAction<T> {
  const ChatHeaderAction({
    required this.value,
    required this.label,
    required this.icon,
  });

  final T value;
  final String label;
  final Widget icon;
}

/// 聊天概览使用的可复用标题与锚定操作菜单。 / Reusable title and anchored action menu for a chat overview.
class ChatSectionHeader<T> extends StatelessWidget {
  static const contentPadding = EdgeInsets.fromLTRB(20, 18, 24, 12);

  const ChatSectionHeader({
    super.key,
    required this.actions,
    required this.onAction,
    this.title = '聊天',
  });

  final String title;
  final List<ChatHeaderAction<T>> actions;
  final ValueChanged<T> onAction;

  Future<void> _open(BuildContext buttonContext) async {
    final box = buttonContext.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final selected = await showGeneralDialog<T>(
      context: buttonContext,
      barrierDismissible: true,
      barrierLabel: '关闭新建菜单',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (_, _, _) => _ChatEntryMenu<T>(
        anchorCenterX: origin.dx + box.size.width / 2,
        top: origin.dy + box.size.height + 2,
        actions: actions,
      ),
      transitionBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );
    if (selected != null) onAction(selected);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: contentPadding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 24),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          Builder(
            builder: (buttonContext) => Container(
              key: const ValueKey('chat-add-button'),
              width: AppLayout.scaled(context, 28),
              height: AppLayout.scaled(context, 28),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: AppTheme.primary, width: 1.25),
              ),
              child: IconButton(
                tooltip: Language.of(buttonContext).uiNew,
                padding: EdgeInsets.zero,
                iconSize: AppLayout.scaled(context, 16),
                constraints: BoxConstraints.tightFor(
                  width: AppLayout.scaled(context, 28),
                  height: AppLayout.scaled(context, 28),
                ),
                icon: Icon(Icons.add_rounded, color: AppTheme.primary),
                onPressed: () => _open(buttonContext),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ChatConversationListItem {
  const ChatConversationListItem({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.updatedAt,
    required this.unreadCount,
    required this.leading,
    required this.onTap,
    required this.onDelete,
    this.onLongPress,
    this.isPinned = false,
    this.onTogglePin,
    this.onVoice,
    this.onVideo,
  });

  final String id;
  final String title;
  final String subtitle;
  final DateTime updatedAt;
  final int unreadCount;
  final Widget leading;
  final VoidCallback onTap;
  final Future<void> Function() onDelete;
  final VoidCallback? onLongPress;
  final bool isPinned;
  final Future<void> Function()? onTogglePin;
  final VoidCallback? onVoice;
  final VoidCallback? onVideo;
}

/// 可复用的会话列表、搜索入口、状态和未读界面。 / Reusable conversation list, search entry, status and unread UI.
class ChatConversationOverview extends StatelessWidget {
  const ChatConversationOverview({
    super.key,
    required this.header,
    required this.onRefresh,
    required this.onSearch,
    required this.items,
    this.showConnectionIndicator = false,
  });

  final Widget header;
  final bool showConnectionIndicator;
  final Future<void> Function() onRefresh;
  final VoidCallback onSearch;
  final List<ChatConversationListItem> items;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ColoredBox(
        color: AppTheme.scaffoldBg,
        child: Stack(
          children: [
            RefreshIndicator(
              onRefresh: onRefresh,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(child: header),
                  SliverToBoxAdapter(child: _SearchEntry(onTap: onSearch)),
                  if (items.isNotEmpty)
                    SliverList.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) => _ConversationTile(
                        key: ValueKey(items[index].id),
                        item: items[index],
                        isFirst: index == 0,
                        isLast: index == items.length - 1,
                      ),
                    ),
                ],
              ),
            ),
            if (showConnectionIndicator)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: ColoredBox(
                      color: AppTheme.scaffoldBg,
                      child: ChatConnectionIndicator(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ConversationTile extends StatefulWidget {
  const _ConversationTile({
    super.key,
    required this.item,
    required this.isFirst,
    required this.isLast,
  });
  final ChatConversationListItem item;
  final bool isFirst;
  final bool isLast;
  @override
  State<_ConversationTile> createState() => _ConversationTileState();
}

class _ConversationTileState extends State<_ConversationTile> {
  double _offset = 0;
  bool _dragging = false;
  bool _busy = false;
  static const _duration = Duration(milliseconds: 180);
  ChatConversationListItem get item => widget.item;

  /// 先收起卡片再执行动作，取消删除后恢复原位，并防止重复触发。 / Puty the card first and then perform the action. After canceling the deletion, restore it to its original position and prevent repeated triggering.
  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _dragging = false;
      _offset = 0;
    });
    await Future<void>.delayed(_duration);
    if (!mounted) return;
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _action(
    String label,
    IconData icon,
    Color color,
    Future<void> Function() action,
    double width, {
    double leftOverlap = 0,
    double rightOverlap = 0,
  }) => SizedBox(
    width: width,
    // 底色延伸到卡片圆角下方，由前景卡片遮盖形成同半径的互补圆弧。 / The background color extends below the rounded corners of the card and is covered by the foreground card to form a complementary arc with the same radius.
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -leftOverlap,
          right: -rightOverlap,
          child: ColoredBox(color: color),
        ),
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: _busy ? null : () => _runAction(action),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, color: Colors.white),
                    const SizedBox(height: 4),
                    Text(label, style: const TextStyle(color: Colors.white)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.vertical(
      top: widget.isFirst
          ? Radius.circular(AppLayout.scaled(context, 12))
          : Radius.zero,
      bottom: widget.isLast
          ? Radius.circular(AppLayout.scaled(context, 12))
          : Radius.zero,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final actionWidth = math.min(AppLayout.scaled(context, 80), width * .3);
        final panelWidth = actionWidth * 2;
        return GestureDetector(
          key: ValueKey('chat-conversation-${item.id}'),
          onHorizontalDragStart: _busy
              ? null
              : (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: _busy
              ? null
              : (details) => setState(() {
                  _offset = (_offset + details.delta.dx).clamp(-width, width);
                }),
          onHorizontalDragCancel: () => setState(() {
            _dragging = false;
            _offset = 0;
          }),
          onHorizontalDragEnd: _busy
              ? null
              : (_) {
                  if (_offset.abs() >= width * .78) {
                    if (_offset < 0) {
                      _runAction(item.onDelete);
                    } else {
                      _runAction(() async {
                        item.onVoice?.call();
                      });
                    }
                  } else {
                    setState(() {
                      _dragging = false;
                      _offset = _offset.abs() < actionWidth / 2
                          ? 0
                          : (_offset < 0 ? -panelWidth : panelWidth);
                    });
                  }
                },
          child: ClipRect(
            child: Stack(
              children: [
                if (_offset != 0)
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: AppLayout.scaled(context, 16),
                      ),
                      child: ClipRRect(
                        borderRadius: radius,
                        child: Align(
                          alignment: _offset < 0
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: _offset < 0
                                ? [
                                    _action(
                                      item.isPinned ? '取消置顶' : '置顶',
                                      Icons.push_pin_outlined,
                                      Colors.orange.shade700,
                                      () async {
                                        await item.onTogglePin?.call();
                                      },
                                      actionWidth,
                                      leftOverlap: math.max(
                                        radius.topRight.x,
                                        radius.bottomRight.x,
                                      ),
                                    ),
                                    _action(
                                      '删除',
                                      Icons.delete_outline_rounded,
                                      Colors.red.shade600,
                                      item.onDelete,
                                      actionWidth,
                                    ),
                                  ]
                                : [
                                    _action(
                                      '语音',
                                      Icons.call_outlined,
                                      Colors.green.shade600,
                                      () async {
                                        item.onVoice?.call();
                                      },
                                      actionWidth,
                                    ),
                                    _action(
                                      '视频',
                                      Icons.videocam_outlined,
                                      Colors.blue.shade600,
                                      () async {
                                        item.onVideo?.call();
                                      },
                                      actionWidth,
                                      rightOverlap: math.max(
                                        radius.topLeft.x,
                                        radius.bottomLeft.x,
                                      ),
                                    ),
                                  ],
                          ),
                        ),
                      ),
                    ),
                  ),
                AnimatedContainer(
                  duration: _dragging ? Duration.zero : _duration,
                  curve: Curves.easeOut,
                  transform: Matrix4.translationValues(_offset, 0, 0),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppLayout.scaled(context, 16),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceCard,
                        borderRadius: radius,
                        border: Border.all(color: AppTheme.borderLight),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: radius,
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          borderRadius: radius,
                          onTap: _busy
                              ? null
                              : () {
                                  if (_offset == 0) {
                                    item.onTap();
                                  } else {
                                    setState(() => _offset = 0);
                                  }
                                },
                          onLongPress: _busy || _offset != 0
                              ? null
                              : item.onLongPress,
                          child: Padding(
                            padding: EdgeInsets.all(
                              AppLayout.scaled(context, 14),
                            ),
                            child: Row(
                              children: [
                                item.leading,
                                SizedBox(width: AppLayout.scaled(context, 12)),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              item.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.textPrimary,
                                              ),
                                            ),
                                          ),
                                          if (item.isPinned) ...[
                                            SizedBox(
                                              width: AppLayout.scaled(
                                                context,
                                                4,
                                              ),
                                            ),
                                            Tooltip(
                                              message: Language.of(
                                                context,
                                              ).uiPinned,
                                              child: Icon(
                                                Icons.push_pin_rounded,
                                                key: ValueKey(
                                                  'chat-pinned-${item.id}',
                                                ),
                                                size: AppLayout.scaled(
                                                  context,
                                                  16,
                                                ),
                                                color: AppTheme.primary,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      SizedBox(
                                        height: AppLayout.scaled(context, 4),
                                      ),
                                      Text(
                                        item.subtitle.trim().isEmpty
                                            ? Language.of(context).noMessagesYet
                                            : item.subtitle.trim(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: AppLayout.scaled(
                                            context,
                                            13,
                                          ),
                                          color: AppTheme.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(width: AppLayout.scaled(context, 10)),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      chatConversationTime(item.updatedAt),
                                      style: TextStyle(
                                        fontSize: AppLayout.scaled(context, 12),
                                        color: AppTheme.textSecondary,
                                      ),
                                    ),
                                    if (item.unreadCount > 0) ...[
                                      SizedBox(
                                        height: AppLayout.scaled(context, 6),
                                      ),
                                      CircleAvatar(
                                        radius: AppLayout.scaled(context, 10),
                                        backgroundColor: AppTheme.primary,
                                        child: Text(
                                          '${item.unreadCount}',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: AppLayout.scaled(
                                              context,
                                              11,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SearchEntry extends StatelessWidget {
  const _SearchEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppLayout.scaled(context, 10)),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppLayout.scaled(context, 10)),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaled(context, 16),
              vertical: AppLayout.scaled(context, 12),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: AppLayout.scaled(context, 20),
                  color: AppTheme.textTertiary,
                ),
                SizedBox(width: AppLayout.scaled(context, 8)),
                Expanded(
                  child: Text(
                    Language.of(context).uiSearchConversationsContactsAnd,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textTertiary,
                      fontSize: AppLayout.scaled(context, 15),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatEntryMenu<T> extends StatelessWidget {
  const _ChatEntryMenu({
    required this.anchorCenterX,
    required this.top,
    required this.actions,
  });

  final double anchorCenterX;
  final double top;
  final List<ChatHeaderAction<T>> actions;

  static const double _width = 116;
  static const double _caretWidth = 14;
  static const double _caretHeight = 7;
  static const double _edgeGap = 8;
  static const double _panelRadius = 12;

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    // 按实际字形、文字倍率和图标测量，保留原基准最小宽度及屏幕边界。 / According to the actual glyph, text magnification and icon measurement, the original minimum width and screen boundary are retained.
    final labelStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: Colors.white,
      fontSize: AppLayout.scaled(context, 15),
    );
    final maximumWidth = math.max(0.0, screenWidth - _edgeGap * 2);
    final contentInset =
        38 + AppLayout.scaled(context, 20) + AppLayout.scaled(context, 12);
    var labelWidth = 0.0;
    var labelHeight = 0.0;
    for (final action in actions) {
      final painter = TextPainter(
        text: TextSpan(text: action.label, style: labelStyle),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
        locale: Localizations.localeOf(context),
      );
      try {
        painter.layout(maxWidth: math.max(0.0, maximumWidth - contentInset));
        labelWidth = math.max(labelWidth, painter.width);
        labelHeight = math.max(labelHeight, painter.height);
      } finally {
        painter.dispose();
      }
    }
    final width = math.min(
      maximumWidth,
      math.max(_width, (contentInset + labelWidth).ceilToDouble()),
    );
    // 正常行高仍为40基准像素；大字只补足文字空间，不裁切菜单文案。 / The normal line height is still 40 reference pixels; large characters only supplement the text space and do not crop the menu copy.
    final rowHeight = math.max(
      AppLayout.scaled(context, 40),
      labelHeight.ceilToDouble() + AppLayout.scaled(context, 8),
    );
    final rawLeft = anchorCenterX - width + 24;
    final left = rawLeft.clamp(_edgeGap, screenWidth - width - _edgeGap);
    final caretCenter = (anchorCenterX - left).clamp(
      _panelRadius + _caretWidth / 2,
      width - _panelRadius - _caretWidth / 2,
    );
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(left: caretCenter - _caretWidth / 2),
                child: CustomPaint(
                  size: const Size(_caretWidth, _caretHeight),
                  painter: _CaretPainter(const Color(0xFF66727D)),
                ),
              ),
              Material(
                color: const Color(0xFF66727D),
                borderRadius: BorderRadius.circular(
                  AppLayout.scaled(context, 12),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: width,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(height: AppLayout.scaled(context, 4)),
                      for (final action in actions)
                        InkWell(
                          onTap: () =>
                              Navigator.of(context).pop<T>(action.value),
                          child: SizedBox(
                            height: rowHeight,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 22, 0),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: AppLayout.scaled(context, 20),
                                    height: AppLayout.scaled(context, 20),
                                    child: Center(child: action.icon),
                                  ),
                                  SizedBox(
                                    width: AppLayout.scaled(context, 12),
                                  ),
                                  Flexible(
                                    child: Text(
                                      action.label,
                                      style: labelStyle,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      SizedBox(height: AppLayout.scaled(context, 4)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CaretPainter extends CustomPainter {
  const _CaretPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const tipInset = 2.2;
    final half = size.width / 2;
    final path = Path()
      ..moveTo(0, size.height)
      ..lineTo(half - tipInset, tipInset)
      ..quadraticBezierTo(half, 0, half + tipInset, tipInset)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CaretPainter oldDelegate) => oldDelegate.color != color;
}

String chatConversationTime(DateTime value, {DateTime? now}) {
  final local = value.toLocal();
  final localNow = (now ?? DateTime.now()).toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(localNow.year, localNow.month, localNow.day);
  final difference = today.difference(day).inDays;
  if (difference == 0) {
    return '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }
  if (difference == 1) return '昨天';
  if (difference > 1 && difference < 7) {
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return weekdays[local.weekday - 1];
  }
  return '${local.month}/${local.day}';
}

/// 仅聊天Tab头部在真实连接失败时挂载；离页或连接成功后销毁动画。 / Only the chat Tab header is mounted when the real connection fails; the animation is destroyed after leaving the page or connecting successfully.
class ChatConnectionIndicator extends StatefulWidget {
  const ChatConnectionIndicator({super.key});
  @override
  State<ChatConnectionIndicator> createState() =>
      _ChatConnectionIndicatorState();
}

class _ChatConnectionIndicatorState extends State<ChatConnectionIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();
  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (context, child) {
      final count = (_animation.value * 3).floor() + 1;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(width: 23),
          Text(
            Language.of(context).uiConnecting,
            style: TextStyle(color: AppTheme.primary),
          ),
          const SizedBox(width: 2),
          ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(
                3,
                (i) => Opacity(
                  key: ValueKey('chat-connection-dot-$i'),
                  opacity: i < count ? 1 : 0,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: SizedBox(
                      width: 3,
                      height: 3,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppTheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

// 展示聊天搜索分组、结果及提示。 / Display chat search groups, results and tips.

// 按分区展示聊天搜索结果及提示。 / Display chat search results and prompts by subdivision.

class ChatSearchItem {
  const ChatSearchItem({
    required this.key,
    required this.leading,
    required this.title,
    required this.onTap,
    this.subtitle,
  });

  final Key key;
  final Widget leading;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
}

class ChatSearchSection {
  const ChatSearchSection({required this.title, required this.items});

  final String title;
  final List<ChatSearchItem> items;
}

/// 可复用的本地搜索页面；宿主注入已授权的数据和导航。 / Reusable local search screen; hosts inject authorized data and navigation.
class ChatSearchView extends StatelessWidget {
  const ChatSearchView({
    super.key,
    required this.controller,
    required this.query,
    required this.onQueryChanged,
    required this.onClear,
    required this.sections,
    this.loading = false,
    this.searching = false,
    this.error,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClear;
  final List<ChatSearchSection> sections;
  final bool loading;
  final bool searching;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final hasQuery = query.isNotEmpty;
    final noHit =
        hasQuery && sections.every((section) => section.items.isEmpty);
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(MaterialLocalizations.of(context).searchFieldLabel),
        actions: [
          if (hasQuery)
            TextButton(
              onPressed: onClear,
              child: Text(Language.of(context).uiClear),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              key: const ValueKey('chat-search-input'),
              controller: controller,
              autofocus: true,
              onChanged: onQueryChanged,
              decoration: InputDecoration(
                hintText: Language.of(
                  context,
                ).uiSearchConversationsContactsChat,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: AppLayout.scaled(context, 20),
                ),
              ),
            ),
          ),
          if (loading || searching)
            LinearProgressIndicator(
              key: const ValueKey('chat-search-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(error!, style: TextStyle(color: AppTheme.danger)),
            ),
          Expanded(
            child: !hasQuery
                ? _SearchHint()
                : (loading || searching) && noHit
                ? Center(
                    child: Text(Language.of(context).uiSearchingLocalContent),
                  )
                : noHit
                ? Center(
                    child: Text(Language.of(context).uiNoRelevantContentFound),
                  )
                : ListView(
                    padding: EdgeInsets.only(
                      bottom: AppLayout.scaled(context, 24),
                    ),
                    children: [
                      for (final section in sections)
                        if (section.items.isNotEmpty) ...[
                          _SectionHeader(title: section.title),
                          for (final item in section.items)
                            ListTile(
                              key: item.key,
                              leading: item.leading,
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: item.subtitle == null
                                  ? null
                                  : Text(
                                      item.subtitle!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              onTap: item.onTap,
                            ),
                        ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        title,
        style: TextStyle(
          color: AppTheme.textTertiary,
          fontSize: AppLayout.scaled(context, 12),
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SearchHint extends StatelessWidget {
  const _SearchHint();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaled(context, 32),
        ),
        child: Text(
          Language.of(context).uiEnterKeywordsToSearch,
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      ),
    );
  }
}

// 提供聊天搜索页面及原身份绑定复核。 / Provide chat search page and original identity binding review.

// 搜索本机会话、联系人及已解密聊天记录。 / Search for this opportunity, contacts and decrypted chat records.

typedef GroupChatOpener =
    Future<void> Function(
      BuildContext context, {
      required String groupId,
      required String title,
    });

/// 聊天搜索页：一个输入框，三段结果 —— 会话 / 联系人 / 聊天记录。 / Chat search page: one input box, three results - session / contact / chat record.
///
/// - 会话与联系人在内存里过滤（进页时一次性载入，数据量小）。 / - Sessions and contacts are filtered in memory (one-time loading when entering the page, and the amount of data is small).
/// - 聊天记录走 [ChatStore.searchMessages] 跨会话检索本机已解密消息。 / - Chat records go [ChatStore.searchMessages] to retrieve the decrypted messages on the machine across sessions.
/// - 点任一结果都复用既有打开收口：群聊 [openGroupChat]、单聊 [openDirectChat]， / - Click any result to reuse the existing open and close: group chat [openGroupChat], single chat [openDirectChat],
///   不在本页复刻 ChatConversationPage 装配。 / Do not reproduce the ChatConversationPage assembly on this page.
/// - 聊天记录命中当前**只打开所在会话**，不定位到具体消息（消息级锚点需 / - The chat record hits the current ** only open the current session **, and does not locate the specific message (the message-level anchoring point needs
///   ChatConversationPage 支持滚动定位，单列后续任务）。 / ChatConversationPage supports scrolling positioning and single-column follow-up tasks).
class ChatSearchPage extends StatefulWidget {
  const ChatSearchPage({
    super.key,
    this.store,
    this.contactService,
    this.cidNumber,
    this.accountId,
    this.directChatOpener,
    this.groupChatOpener,
  });

  final ChatStore? store;
  final UserContactService? contactService;

  /// 当前永久身份主键；不传则页面只读本地当前用户快照。 / The current permanent identity primary key; if not passed, the page will only read the local current user snapshot.
  final String? cidNumber;

  /// 当前身份账户（CID 绑定账户）；不传则页面自行读取。 / Current identity account (CID binding account); if it is not transmitted, the page will read by itself.
  final String? accountId;
  final DirectChatOpener? directChatOpener;
  final GroupChatOpener? groupChatOpener;

  @override
  State<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends State<ChatSearchPage> {
  late ChatStore _store = widget.store ?? ChatStore();
  CurrentUserContext? _currentUserContext;
  AccountSecurityService? _security;
  SquareApiClient? _blocksApi;

  bool _blocked(String peer) => _blocksApi?.isBlocked(_cidNumber, peer) == true;

  void _blocksChanged() {
    if (mounted) setState(() {});
  }

  int _loadGeneration = 0;
  UserContactService? _contactService;
  bool _dependenciesReady = false;
  final TextEditingController _controller = TextEditingController();

  String _accountId = '';
  String _cidNumber = '';
  List<ChatConversationPreview> _conversations =
      const <ChatConversationPreview>[];
  List<UserContact> _contacts = const <UserContact>[];
  List<ChatStoredMessage> _messageHits = const <ChatStoredMessage>[];
  String _query = '';
  bool _loading = true;
  bool _searching = false;
  String? _error;

  /// 消息检索是异步的：用递增序号丢弃过期结果， / Message retrieval is asynchronous: use the incremental serial number to discard the expired results,
  /// 避免快速输入时旧关键词的结果覆盖新关键词的结果。 / Avoid quickly entering the results of old keywords overwriting the results of new keywords.
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _blocksApi = context.read<SquareApiClient?>();
    _blocksApi?.blockRevision.addListener(_blocksChanged);
    _contactService =
        widget.contactService ?? _contactServiceFromContextOrNull(context);
    _currentUserContext = context.read<CurrentUserContext?>();
    _security = context.read<AccountSecurityService?>();
    if (_currentUserContext != null) {
      _security?.revision.addListener(_identityChanged);
    }
    _dependenciesReady = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _blocksApi?.blockRevision.removeListener(_blocksChanged);
    if (_currentUserContext != null) {
      _security?.revision.removeListener(_identityChanged);
    }
    _loadGeneration++;
    _searchSeq++;
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ChatSearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cidNumber != widget.cidNumber ||
        oldWidget.accountId != widget.accountId ||
        oldWidget.store != widget.store ||
        oldWidget.contactService != widget.contactService) {
      _store = widget.store ?? _store;
      _contactService =
          widget.contactService ?? _contactServiceFromContextOrNull(context);
      unawaited(_load());
    }
  }

  void _identityChanged() {
    if (mounted) unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration,
        store = _store,
        contactsService = _contactService;
    _searchSeq++;
    setState(() {
      _accountId = '';
      _cidNumber = '';
      _conversations = const [];
      _contacts = const [];
      _messageHits = const [];
      _loading = true;
      _searching = false;
      _error = null;
    });
    var phase = 'read_identity';
    try {
      final source = _currentUserContext;
      final identity = source != null ? await source.resolve() : null;
      final account = source != null ? identity?.accountId : widget.accountId;
      final cid = source != null ? identity?.cidNumber : widget.cidNumber;
      if (account == null || account.isEmpty || cid == null || cid.isEmpty) {
        throw StateError('本机身份不可用');
      }
      if (!mounted || generation != _loadGeneration) return;
      phase = 'prepare_blocks';
      unawaited(
        _loadChatBlocks(
          _blocksApi,
          context.read<SquareSessionProvider?>(),
          cid,
          account,
        ),
      );
      phase = 'read_preview';
      final conversations = await store.readConversationPreviews(
        ownerUserId: cid,
        currentAccountId: account,
      );
      if (!mounted || generation != _loadGeneration) return;
      phase = 'finish_load';
      List<UserContact> contacts;
      try {
        contacts = await contactsService?.getContacts() ?? const [];
      } on Object {
        contacts = const [];
      }
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _accountId = account;
        _cidNumber = cid;
        _conversations = conversations;
        _contacts = contacts;
        _loading = false;
      });
      if (_query.isNotEmpty) unawaited(_onQueryChanged(_query));
    } on Object catch (error, stack) {
      logChatPreviewFailure('search', phase, error, stack);
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loading = false;
          _error = '本地聊天数据读取失败';
        });
      }
    }
  }

  Future<void> _onQueryChanged(String value) async {
    final query = value.trim();
    if (query.isEmpty || _loading || _cidNumber.isEmpty) {
      ++_searchSeq;
      setState(() {
        _query = query;
        _messageHits = const <ChatStoredMessage>[];
        _searching = false;
        _error = null;
      });
      return;
    }
    final seq = ++_searchSeq, generation = _loadGeneration;
    final cid = _cidNumber, account = _accountId, store = _store;
    setState(() {
      _query = query;
      _searching = true;
      _error = null;
    });
    try {
      final hits = await store.searchMessages(
        ownerUserId: cid,
        currentAccountId: account,
        keyword: query,
      );
      if (!mounted ||
          seq != _searchSeq ||
          generation != _loadGeneration ||
          cid != _cidNumber ||
          account != _accountId) {
        return;
      }
      setState(() {
        _messageHits = hits;
        _searching = false;
      });
    } on Exception {
      if (!mounted ||
          seq != _searchSeq ||
          generation != _loadGeneration ||
          cid != _cidNumber ||
          account != _accountId) {
        return;
      }
      setState(() {
        _messageHits = const <ChatStoredMessage>[];
        _searching = false;
        _error = '聊天记录搜索失败';
      });
    }
  }

  List<ChatConversationPreview> get _conversationHits {
    if (_query.isEmpty) return const <ChatConversationPreview>[];
    final needle = _query.toLowerCase();
    return _conversations
        .where(
          (item) =>
              (item.isGroup || !_blocked(item.peerUserId)) &&
              (item.title.toLowerCase().contains(needle) ||
                  item.lastMessage.toLowerCase().contains(needle)),
        )
        .toList(growable: false);
  }

  List<UserContact> get _contactHits {
    if (_query.isEmpty) return const <UserContact>[];
    final needle = _query.toLowerCase();
    // 联系人只按本地备注或 CID 搜索。 / Contacts are only searched by local notes or CID.
    return _contacts
        .where(
          (item) =>
              !_blocked(item.cidNumber) &&
              (item.contactRemark.toLowerCase().contains(needle) ||
                  item.cidNumber.toLowerCase().contains(needle)),
        )
        .toList(growable: false);
  }

  Future<void> _openConversation(ChatConversationPreview preview) async {
    if (preview.isGroup) {
      final opener = widget.groupChatOpener ?? openGroupChat;
      await opener(
        context,
        groupId: preview.conversationId,
        title: preview.title,
      );
      return;
    }
    final opener = widget.directChatOpener ?? openDirectChat;
    await opener(context, peerUserId: preview.peerUserId, title: preview.title);
  }

  Future<void> _openContact(UserContact contact) async {
    final opener = widget.directChatOpener ?? openDirectChat;
    final title = contact.contactRemark.isEmpty
        ? ProfilePresentation.forIdentityKey(contact.cidNumber).fallbackName
        : contact.contactRemark;
    await opener(context, peerUserId: contact.cidNumber, title: title);
  }

  /// 聊天记录命中：只打开消息所在会话，不定位到具体消息。 / Chat record hit: only open the session where the message is located, and do not locate the specific message.
  Future<void> _openMessageHit(ChatStoredMessage message) async {
    ChatConversationPreview? preview;
    for (final item in _conversations) {
      if (item.conversationId == message.conversationId) {
        preview = item;
        break;
      }
    }
    if (preview == null) return;
    await _openConversation(preview);
  }

  bool _visibleMessage(ChatStoredMessage message) {
    if (!message.conversationId.startsWith('dm:')) return true;
    final peer = message.senderUserId == _cidNumber
        ? message.recipientUserId
        : message.senderUserId;
    return !_blocked(peer);
  }

  @override
  Widget build(BuildContext context) {
    return ChatSearchView(
      controller: _controller,
      query: _query,
      onQueryChanged: (value) => unawaited(_onQueryChanged(value)),
      onClear: () {
        _controller.clear();
        unawaited(_onQueryChanged(''));
      },
      loading: _loading,
      searching: _searching,
      error: _error,
      sections: [
        ChatSearchSection(
          title: '会话',
          items: [
            for (final item in _conversationHits)
              ChatSearchItem(
                key: ValueKey('search-conversation-${item.conversationId}'),
                leading: Icon(
                  item.isGroup ? Icons.groups_rounded : Icons.person_rounded,
                  color: AppTheme.textSecondary,
                ),
                title: item.title,
                subtitle: item.lastMessage,
                onTap: () => unawaited(_openConversation(item)),
              ),
          ],
        ),
        ChatSearchSection(
          title: '联系人',
          items: [
            for (final item in _contactHits)
              ChatSearchItem(
                key: ValueKey('search-contact-${item.cidNumber}'),
                leading: const Icon(
                  Icons.account_circle_rounded,
                  color: AppTheme.textSecondary,
                ),
                title: item.contactRemark.isEmpty
                    ? ProfilePresentation.forIdentityKey(
                        item.cidNumber,
                      ).fallbackName
                    : item.contactRemark,
                subtitle: formatIdentityCidText(item.cidNumber),
                onTap: () => unawaited(_openContact(item)),
              ),
          ],
        ),
        ChatSearchSection(
          title: '聊天记录',
          items: [
            for (final item in _messageHits.where(_visibleMessage))
              ChatSearchItem(
                key: ValueKey('search-message-${item.messageId}'),
                leading: const Icon(
                  Icons.chat_bubble_outline_rounded,
                  color: AppTheme.textSecondary,
                ),
                title: ChatPayloadCodec.decode(item.plaintext ?? '').summary,
                onTap: () => unawaited(_openMessageHit(item)),
              ),
          ],
        ),
      ],
    );
  }
}
