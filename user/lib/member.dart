part of 'user.dart';

/// 会员使用会话、已核验身份与通用签名能力，由 App 组合根接入。
abstract interface class MembershipHost {
  static late MembershipHost current;

  MembershipClient client();
  MembershipSessionProvider? session(BuildContext context);
  MembershipResolver? identity(BuildContext context);
  MembershipUserContext? user(BuildContext context);
  ValueListenable<int>? revision(BuildContext context);
  Future<({bool ready, bool unregistered, String? cidNumber})> resolveCid(
    BuildContext context,
  );
  Future<MembershipSessionResolution> resolveAction(
    BuildContext context,
    MembershipSessionProvider provider,
  );
  String sessionError(Object error);
  Future<bool> register(BuildContext context);
  Future<bool> ensureRegistered(BuildContext context);
  Widget registration({
    required String description,
    required VoidCallback onRegistered,
  });
  Widget badge({
    Key? key,
    required String? level,
    required String tooltip,
    double? size,
    String? cidNumber,
    String? cidLevel,
  });
  Future<CitizenWalletStateAccount> signer(
    MembershipIdentity identity,
    CitizenWalletState wallet,
    BuildContext? context,
  );
}

abstract interface class MembershipIdentity {
  String get accountId;
  bool get isRegistered;
  CitizenIdentityChainSnapshot? get snapshot;
}

abstract interface class MembershipResolver {
  Future<MembershipIdentity?> resolve();
  Future<void> assertCurrent(covariant MembershipIdentity identity);
}

abstract interface class MembershipBinding {
  String get genesisHash;
  ServiceUserIdentity? get userIdentity;
  String get cidNumber;
  String get accountId;
  int get bindRev;
}

abstract interface class MembershipUser {
  MembershipBinding? get binding;
  bool get isUnregistered;
  String get accountId;
}

abstract interface class MembershipUserContext {
  Future<MembershipUser?> resolve();
}

abstract interface class MembershipSessionResolution {
  SquareSessionStatus get status;
  SquareSession? get session;
  String get message;
  String? get errorCode;
}

abstract interface class MembershipSessionProvider {
  Future<MembershipSessionResolution> resolveSession({bool refresh = false});
  Future<SquareSession?> ensureSession();
}

class SubscriptionException implements Exception {
  const SubscriptionException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class MembershipAccess {
  /// 唯一预检实例：规则/用量来自服务端，未决预留只在本进程存活。 / The only pre-inspection instance: the rule/dosage comes from the server, and the outstanding reservation only survives in this process.
  static final MembershipResourceGate resourceGate = MembershipResourceGate();
  static final AvatarMemberLevels avatarLevels = AvatarMemberLevels();

  /// 唯一请求/权限缓存；离线展示快照不参与授权。所有消费者共用同一个进行中Future。 / Unique request/permission cache; offline display snapshots do not participate in authorization. All consumers share the same in progress Future.
  static final Map<String, _ResourceAuthorization> _authorizations = {};
  static String? _currentAuthorizedCidNumber;
  static final Map<String, SquareSession> _citizenSessions = {};
  static final Map<String, Map<String, SquareMembershipPlan>> _plans = {};

  /// 图片渲染只读取已有会话，不触发登录、设备登记、PIN或会员请求。 / Picture rendering only reads existing sessions and does not trigger login, device registration, PIN or member requests.
  static SquareSession? get currentSession {
    final session = _citizenSessions[_currentAuthorizedCidNumber];
    return session?.isUsable == true ? session : null;
  }

  /// Badge facts are only available for the authenticated subject.
  static SquareResourceAuthorization? confirmedAvatarMembership(
    ServiceUserIdentity? user,
  ) {
    final current = currentSession;
    if (user == null || current == null || current.userIdentity != user) {
      return null;
    }
    return cachedResourcesFor(user: user, accountId: current.accountId);
  }

  static int _cacheGeneration = 0;

  @visibleForTesting
  static int Function()? nowForTesting;
  static int _now() =>
      nowForTesting?.call() ?? DateTime.now().millisecondsSinceEpoch;

  static bool _sameSession(SquareSession left, SquareSession right) =>
      left.cidNumber.trim() == right.cidNumber.trim() &&
      left.accountId == right.accountId &&
      left.userIdentity == right.userIdentity &&
      left.deviceId == right.deviceId &&
      left.localMembergate == right.localMembergate &&
      left.expiresAt == right.expiresAt &&
      left.sessionToken == right.sessionToken;

  static Future<void> _validateSession(SquareSession session) async {
    await session.validateCurrent();
    if (session.cidNumber.trim().isEmpty ||
        session.sessionToken.isEmpty ||
        session.expiresAt <= _now()) {
      throw const SquareApiException(
        '当前公民会话不可用',
        statusCode: 401,
        errorCode: 'invalid_session',
      );
    }
  }

  /// 普通业务直接请求原接口，由服务端门禁决定；这里不前置GET会员。 / Ordinary business directly requests the original interface, which is decided by the server access control; there is no pre-GET membership here.
  static Future<void> requireSquareSession(SquareSession session) async {
    await _validateSession(session);
    rememberCitizenSession(session);
  }

  /// 全部业务共享当前公民会话引用；切账户/令牌/设备后旧Future不得写回。 / All business shares the current citizen session reference; the old Future shall not be written back after cutting the account/token/device.
  static void rememberCitizenSession(SquareSession session) {
    final cid = session.cidNumber.trim();
    if (cid.isEmpty) {
      return;
    }
    final old = _citizenSessions[cid];
    if ((_currentAuthorizedCidNumber != null &&
            _currentAuthorizedCidNumber != cid) ||
        (old != null && !_sameSession(old, session))) {
      final previous = _citizenSessions[_currentAuthorizedCidNumber];
      if (previous != null) avatarLevels.invalidate(previous.accountId);
      _cacheGeneration++;
      _authorizations.clear();
      _plans.clear();
    }
    _citizenSessions.removeWhere((key, _) => key != cid);
    _citizenSessions[cid] = session;
    _currentAuthorizedCidNumber = cid;
  }

  static void invalidateCitizenAccount(String accountId) {
    if (_squarePublicationRules?.session.accountId == accountId)
      _squarePublicationRules = null;
    resourceGate.invalidate(accountId);
    _cacheGeneration++;
    _authorizations.clear();
    _citizenSessions.removeWhere((_, value) => value.accountId == accountId);
  }

  /// 只有明确失效路径调用；MembershipRevision表示缓存已推进，不能反向删除它。 / Only clear failure path calls; MembershipRevision indicates that the cache has been advanced and cannot be deleted in reverse.
  static void invalidateBusinessMembership(String? cidNumber) {
    if (cidNumber == null ||
        _squarePublicationRules?.session.cidNumber == cidNumber) {
      _squarePublicationRules = null;
    }
    resourceGate.expireMember(cidNumber);
    if (cidNumber == null) {
      return;
    }
    _cacheGeneration++;
    _authorizations.remove(cidNumber.trim());
  }

  static bool chatAuthorizationResolvedFor(String cidNumber) =>
      _citizenSessions.containsKey(cidNumber.trim());
  static bool chatAuthorizedFor(String cidNumber) {
    final session = _citizenSessions[cidNumber.trim()];
    return session != null && session.expiresAt > _now();
  }

  static bool _activeBusinessMembership(SquareResourceAuthorization state) =>
      state.allowed && state.validUntil > _now();

  static int chatFileMaxBytesFor(String cidNumber) {
    final session = _citizenSessions[cidNumber];
    return session == null ? 0 : _authorizedPlan(session)?.fileLimit ?? 0;
  }

  static SquareMembershipPlan? _authorizedPlan(SquareSession session) {
    final authorization = cachedResourcesFor(
      user: session.userIdentity,
      accountId: session.accountId,
    );
    return authorization?.allowed == true ? authorization?.plan : null;
  }

  static int get currentChatFileMaxBytes => _currentAuthorizedCidNumber == null
      ? 0
      : chatFileMaxBytesFor(_currentAuthorizedCidNumber!);
  static String get currentChatFileSizeLabel =>
      _chatFileSizeLabel(currentChatFileMaxBytes);
  static String chatFileSizeLabelFor(String cidNumber) =>
      _chatFileSizeLabel(chatFileMaxBytesFor(cidNumber));
  static void markAttachmentAuthorizationUnavailable(String cidNumber) {
    _currentAuthorizedCidNumber = cidNumber.trim();
    invalidateBusinessMembership(cidNumber);
    _plans.remove(cidNumber);
  }

  /// SDK异步附件钩子使用同一入口；文字/表情/打开聊天不调用。 / SDK asynchronous attachment hooks use the same entrance; text/emoji/open chat are not called.
  static Future<void> prepareAttachment(
    SquareSession session, {
    SubscriptionService? service,
  }) async {
    await _validateSession(session);
    rememberCitizenSession(session);
    final authorization = service == null
        ? await _authorizeSession(
            session,
            client: MembershipHost.current.client(),
          )
        : await service.authorizeResources(session);
    await _validateSession(session);
    if (!authorization.allowed || (authorization.plan?.fileLimit ?? 0) <= 0) {
      throw const SquareApiException(
        '附件规则尚未取得',
        errorCode: 'resource_rules_unknown',
      );
    }
  }

  /// 自动补发只派生唯一缓存；不建立会话、不查询会员、不把展示快照当授权。 / Automatic reissue only derives a unique cache; does not establish a session, does not query members, and does not authorize the display of snapshots.
  static Future<bool> cachedAttachmentAuthorized({
    required ServiceUserIdentity? user,
    required String accountId,
    String? expectedDeviceId,
  }) async {
    final cidNumber = user?.cidNumber;
    if (cidNumber == null) return false;
    final s = _citizenSessions[cidNumber];
    if (s == null ||
        s.accountId != accountId ||
        s.userIdentity != user ||
        expectedDeviceId != null && s.deviceId != expectedDeviceId ||
        chatFileMaxBytesFor(cidNumber) <= 0) {
      return false;
    }
    await _validateSession(s);
    return chatFileMaxBytesFor(cidNumber) > 0;
  }

  static String _chatFileSizeLabel(int bytes) =>
      SquareMembershipPlan.formatBytes(bytes);

  /// 会员页的只读展示入口：不建立会话、不联网，也不代替链上订阅事实。 / The read-only display entrance of the membership page: does not establish a conversation, does not connect to the Internet, and does not replace the fact of subscription on the chain.
  static SquareResourceAuthorization? cachedResourcesFor({
    required ServiceUserIdentity? user,
    required String accountId,
  }) {
    final entry = _authorizations[user?.cidNumber];
    final now = _now();
    if (entry == null ||
        entry.pending ||
        entry.failed ||
        entry.session.accountId != accountId ||
        entry.session.userIdentity != user ||
        !_currentEntry(entry) ||
        now < entry.checkedAt ||
        now >= entry.deadline) {
      return null;
    }
    return entry.resolved;
  }

  static bool _currentEntry(_ResourceAuthorization entry) {
    final cid = entry.session.cidNumber.trim(), session = _citizenSessions[cid];
    return identical(_authorizations[cid], entry) &&
        entry.generation == _cacheGeneration &&
        session != null &&
        _sameSession(session, entry.session) &&
        entry.session.expiresAt > _now();
  }

  static void _install(
    _ResourceAuthorization entry,
    SquareResourceAuthorization state,
  ) {
    final now = _now();
    final previous = entry.resolved;
    entry.checkedAt = now;
    entry.resolved = state;
    entry.failed = false;
    final active = _activeBusinessMembership(state);
    var end = now + (active ? 60000 : 30000);
    if (state.validUntil < end) {
      end = state.validUntil;
    }
    if (entry.session.expiresAt < end) {
      end = entry.session.expiresAt;
    }
    entry.deadline = end;
    if (previous?.allowed != state.allowed ||
        previous?.plan?.memberLevel != state.plan?.memberLevel) {
      MembershipRevision.instance.notifyChanged(entry.session.cidNumber);
    }
  }

  static ({
    SquareSession session,
    Future<SquareResourceAuthorization> Function(SquareSession) load,
    Future<SquareResourceAuthorization> future,
  })?
  _squarePublicationRules;

  /// The publication path only shares results from its injected local entitlement reader.
  static Future<SquareResourceAuthorization> squarePublicationRules(
    SquareSession session,
    Future<SquareResourceAuthorization> Function(SquareSession) load,
  ) async {
    await _validateSession(session);
    final cached = _squarePublicationRules;
    if (cached != null &&
        cached.load == load &&
        _sameSession(cached.session, session)) {
      final rules = await cached.future;
      await _validateSession(session);
      if (!identical(_squarePublicationRules?.future, cached.future)) {
        throw const SubscriptionException('广场会员许可已变化');
      }
      if (rules.validUntil > _now()) return rules;
      if (identical(_squarePublicationRules?.future, cached.future))
        _squarePublicationRules = null;
      return squarePublicationRules(session, load);
    }
    final request = Future<SquareResourceAuthorization>.sync(
      () => load(session),
    );
    _squarePublicationRules = (session: session, load: load, future: request);
    try {
      final rules = await request;
      await _validateSession(session);
      if (!identical(_squarePublicationRules?.future, request)) {
        throw const SubscriptionException('广场会员许可已变化');
      }
      return rules;
    } catch (_) {
      if (identical(_squarePublicationRules?.future, request))
        _squarePublicationRules = null;
      rethrow;
    }
  }

  static void invalidateSquarePublicationRules(SquareSession session) {
    final cached = _squarePublicationRules;
    if (cached != null && _sameSession(cached.session, session)) {
      _squarePublicationRules = null;
    }
  }

  static Future<SquareResourceAuthorization> _authorizeSession(
    SquareSession session, {
    required MembershipClient client,
    bool forceRefresh = false,
  }) async {
    await _validateSession(session);
    rememberCitizenSession(session);
    final cid = session.cidNumber.trim(), now = _now();
    final existing = _authorizations[cid];
    if (existing != null &&
        _currentEntry(existing) &&
        _sameSession(existing.session, session) &&
        (existing.pending ||
            ((!forceRefresh || existing.failed) &&
                now >= existing.checkedAt &&
                now < existing.deadline))) {
      final state = await existing.state;
      await _validateSession(session);
      if (!_currentEntry(existing)) {
        throw const SubscriptionException('会员会话已变化');
      }
      return state;
    }
    final entry = _ResourceAuthorization(session, _cacheGeneration);
    _authorizations[cid] = entry;
    entry.state = () async {
      try {
        final state = await client.fetchResourceAuthorization(session);
        await _validateSession(session);
        if (!_currentEntry(entry)) {
          throw const SubscriptionException('会员会话已变化');
        }
        _install(entry, state);
        entry.pending = false;
        return state;
      } on Object catch (error) {
        if (_currentEntry(entry)) {
          entry.pending = false;
          entry.failed = true;
          entry.resolved = null;
          entry.checkedAt = _now();
          final retry = _now() + 5000;
          entry.deadline = retry < session.expiresAt
              ? retry
              : session.expiresAt;
          // 限流、全部服务端临时故障及无HTTP响应沿用同一5秒失败Future。 / Flow limitation, temporary failure of all servers and no HTTP response follow the same 5-second failure Future.
          if (error is SquareApiException &&
              error.statusCode != null &&
              error.statusCode != 429 &&
              (error.statusCode! < 500 || error.statusCode! > 599)) {
            _authorizations.remove(cid);
          }
        }
        rethrow;
      }
    }();
    return entry.state;
  }
}

enum MembershipDisplayDecision { activeConfirmed, inactiveConfirmed }

class _ResourceAuthorization {
  _ResourceAuthorization(this.session, this.generation);
  final SquareSession session;
  final int generation;
  late final Future<SquareResourceAuthorization> state;
  int checkedAt = 0;
  int deadline = 0;
  bool pending = true;
  bool failed = false;
  SquareResourceAuthorization? resolved;
}

/// 广场及云端详情的共同显示门禁；已校验的本人本地副本保持原离线呈现。 / The common display access control of the details of the square and the cloud; the verified local copy of the person remains the original offline display.
@immutable
class MembershipRevisionEvent {
  const MembershipRevisionEvent({
    required this.cidNumber,
    required this.revision,
  });

  final String cidNumber;
  final int revision;
}

/// CitizenApp 会员缓存刷新唯一广播器。 / CitizenApp member cache refreshes the unique broadcaster.
///
/// 钱包 revision 只表示钱包／身份绑定变化，不能混入纯会员变化；CitizenServe 快照写入 / Wallet revision only indicates the change of wallet/identity binding, and cannot be mixed into the change of pure membership; CitizenServe snapshot writing
/// 统一缓存后通过本广播器按 CID 定向刷新页面；监听器不得先删除新缓存再查询。 / After unifying the cache, refresh the page according to the CID direction through this broadcaster; the listener must not delete the new cache before querying.
/// 显式失效由身份/会员操作执行，广播本身不触发网络读取。 / Explicit failure is performed by identity/member operation, and the broadcast itself does not trigger network reading.
class MembershipRevision {
  MembershipRevision._();

  static final MembershipRevision instance = MembershipRevision._();

  final ValueNotifier<MembershipRevisionEvent?> listenable =
      ValueNotifier<MembershipRevisionEvent?>(null);

  int _revision = 0;

  void notifyChanged(String cidNumber) {
    final normalized = cidNumber.trim();
    if (normalized.isEmpty) return;
    listenable.value = MembershipRevisionEvent(
      cidNumber: normalized,
      revision: ++_revision,
    );
  }
}

/// 本地预检失败没有HTTP状态；服务端仍对每次实际请求独立校验。 / There is no HTTP status for local pre-check failure; the server still checks each actual request independently.
class SquarePreflightException implements Exception {
  const SquarePreflightException(this.message, this.code);
  final String message;
  final String code;
  @override
  String toString() => message;
}

/// 由会员模块拥有实现；网络层只交付真实请求和响应事实。 / It is owned and implemented by the member module; the network layer only delivers real requests and response facts.
abstract interface class SquareResourceGate {
  Future<SquareResourceLease> reserve({
    required String origin,
    required SquareSession session,
    required String operation,
    String? target,
    String? operationId,
    Map<String, int> costs = const {},
    Map<String, Map<String, int>> actions = const {},
  });
  void observe(
    String origin,
    SquareSession session,
    Map<String, dynamic> data, {
    String? path,
    int? sample,
  });
  int sample(String origin, SquareSession session);
  void invalidate(String accountId);
}

abstract interface class SquareResourceLease {
  void sent();
  void finish({
    Map<String, String>? headers,
    ResourceUsage? receipt,
    bool accepted = true,
    bool uncertain = false,
  });
  void cancel();
}

class SquareResourceAuthorization {
  const SquareResourceAuthorization({
    required this.allowed,
    required this.validUntil,
    this.plan,
    this.plans = const [],
    this.usageState,
    this.cleanupAfter,
  });
  final bool allowed;
  final int validUntil;
  final SquareMembershipPlan? plan;
  final List<SquareMembershipPlan> plans;
  final SquareMembershipUsageState? usageState;
  final int? cleanupAfter;
}

/// 会员订阅态（会员独立边界：与身份彻底解耦）。只描述付费订阅本身，不含任何链上身份信息； / Member subscription state (member independent boundary: completely decoupled from identity). Only describe the paid subscription itself, without any on-chain identity information;
/// 身份展示由身份页（myid）单独负责。 / Identity display is solely responsible for the identity page (myid).
class SquareMembershipState {
  const SquareMembershipState({
    required this.active,
    required this.paidUntil,
    this.memberLevel,
    this.subState,
    this.chargeAt = 0,
    this.plans = const <SquareMembershipPlan>[],
    this.usageState,
    this.cleanupAfter,
  });

  final bool active;
  final int paidUntil;
  final String? memberLevel;

  /// 订阅生命周期态（链上单源镜像）：`active`=自动续费授权有效 / / Subscription lifecycle state (single-source mirroring on the chain): `active`= automatic renewal authorization is valid /
  /// `terminated`=到期扣款失败并终止 / `cancelled`=用户已签名取消。 / `terminated`=due deduction failed and terminated / `cancelled`=the user has signed to cancel.
  /// 按钮双态与横幅文案据此判定。 / Button dual state and banner copy are judged according to this.
  final String? subState;

  /// 最近一次真实扣款时间（毫秒）；与 [paidUntil] 组成会员卡当前已付周期展示。 / The latest real deduction time (milliseconds); and [paidUntil] constitute the current paid cycle display of the membership card.
  final int chargeAt;

  final List<SquareMembershipPlan> plans;
  final SquareMembershipUsageState? usageState;
  final int? cleanupAfter;

  SquareMembershipPlan? planForLevel(String? level) {
    if (level == null) return null;
    for (final plan in plans) {
      if (plan.memberLevel == level) return plan;
    }
    return null;
  }

  SquareMembershipPlan? get activePlan =>
      active ? planForLevel(memberLevel) : null;

  /// 有可展示的订阅起止窗口（已支付且起止时间齐备）。 / There is a subscription start and end window that can be displayed (paid and the start and end time is complete).
  bool get hasSubscriptionWindow => active && chargeAt > 0 && paidUntil > 0;
}

class SquareMembershipPlan {
  const SquareMembershipPlan({
    required this.memberLevel,
    required this.displayName,
    required this.fileLimit,
    required this.chat,
    required this.document,
    required this.video,
    required this.article,
    required this.usage,
    this.imageBytes = 0,
    this.imageDimension = 0,
    this.media = const {},
    this.resources = const {},
    this.dailyLimits = const {},
    this.priceFen,
  });

  final String memberLevel;
  final String displayName;

  /// 聊天文件大小上限（字节，会员权益之一，会员独立边界）：自由 10MiB / 民主 100MiB / 薪火 5GiB。 / The upper limit of the chat file size (byte, one of the member's rights and interests, member's independent boundary): free 10MiB / democracy 100MiB / salary fire 5GiB.
  final int fileLimit;
  final SquareChatQuota chat;
  final SquareDocumentQuota document;
  final SquareVideoQuota video;
  final SquareArticleQuota article;
  final SquareMembershipUsageQuota usage;
  final int imageBytes;
  final int imageDimension;

  /// 服务端下发的成品规格及资源额度；空值表示尚未取得，不能授予默认权益。 / The finished product specifications and resource quota issued by the server; the empty value indicates that it has not been obtained and cannot be granted the default rights and interests.
  final Map<String, int> media;
  final Map<String, int> resources;
  final Map<String, int> dailyLimits;

  Map<String, dynamic> toJson() => {
    'member_level': memberLevel,
    'price_fen': priceFen,
    'plan': {
      'member_level': memberLevel,
      'file_limit': fileLimit,
      'video_max_seconds': video.videoMaxSeconds,
      'video_max_bytes': video.videoMaxBytes,
      'article_max_images': article.maxImages,
      'article_max_videos': article.maxVideos,
    },
    'limits': {
      ...media,
      'image_bytes': imageBytes,
      'image_dimension': imageDimension,
      'storage_bytes': usage.storageBytes,
    },
    'resources': resources,
    'daily_limits': dailyLimits,
  };

  /// 原服务端真实价格；未知保持null，不能以0代替。 / The real price of the original server; the unknown remains null and cannot be replaced by 0.
  final int? priceFen;

  /// 提炼展示用短串（卡片与详情页共用，杜绝口径漂移）。 / Refine the short string for display (the card is shared with the detail page to eliminate the caliber drift).
  String get fileSizeLabel => formatBytes(fileLimit);
  String get chatVoiceLabel => _duration(chat.voiceSecs);
  String get chatVideoLabel => _duration(chat.videoSecs);
  String get documentImageLabel => document.imageQuality;
  String get imageBytesLabel => formatBytes(imageBytes);
  String get videoQualityLabel => video.videoQuality;
  String get videoDurationLabel => _duration(video.videoMaxSeconds);
  String get videoBytesLabel => formatBytes(video.videoMaxBytes);
  String get articleImageLabel => article.imageQuality;
  String get articleCoverLabel => article.coverQuality;

  String get storageSizeLabel => formatBytes(usage.storageBytes);

  String get chatFileLabel => '聊天附件：单个 ≤ ${formatBytes(fileLimit)}';

  String get documentLabel =>
      '公文：${document.textMaxChars} 字、${document.maxImages} 张${document.imageQuality}图片';

  String get videoLabel =>
      '视频：${video.textMaxChars} 字配文、1 个${_duration(video.videoMaxSeconds)}${video.videoQuality}视频';

  String get articleLabel =>
      '文章：${article.bodyMaxChars} 字、${article.maxImages} 张${article.imageQuality}图片（含首图）、${article.maxVideos} 个视频、标题 ${article.titleMinChars}-${article.titleMaxChars} 字';

  static String _duration(int seconds) {
    if (seconds >= 3600) return '${seconds ~/ 3600} 小时';
    if (seconds >= 60) return '${seconds ~/ 60} 分钟';
    return '$seconds 秒';
  }

  /// 文件、流量、存储共用1024进制显示；整数额度不以四舍五入改变上限。 / Files, traffic and storage are shared by 1024 decimal display; the integer amount does not change the upper limit by rounding.
  static String formatBytes(int bytes) {
    const units = {
      'TiB': 1024 * 1024 * 1024 * 1024,
      'GiB': 1024 * 1024 * 1024,
      'MiB': 1024 * 1024,
      'KiB': 1024,
    };
    for (final entry in units.entries) {
      if (bytes >= entry.value && bytes % entry.value == 0) {
        return '${bytes ~/ entry.value} ${entry.key}';
      }
    }
    for (final entry in units.entries) {
      if (bytes >= entry.value) {
        return '${(bytes / entry.value).toStringAsFixed(2)} ${entry.key}';
      }
    }
    return '$bytes B';
  }
}

/// CitizenServe 下发的聊天权益。只有 [SquareMembershipState.activePlan] 存在时才可使用； / Chat rights issued by CitizenServe. It can only be used when [SquareMembershipState.activePlan] exists;
/// 无会员不会构造虚假的自由会员权益。 / No members will not construct false free membership rights and interests.
class SquareChatQuota {
  const SquareChatQuota({
    required this.textEnabled,
    required this.emojiEnabled,
    required this.stickerEnabled,
    required this.imageEnabled,
    required this.voiceSecs,
    required this.videoSecs,
    required this.voiceCallEnabled,
    required this.videoCallEnabled,
  });

  final bool textEnabled;
  final bool emojiEnabled;
  final bool stickerEnabled;
  final bool imageEnabled;
  final int voiceSecs;
  final int videoSecs;
  final bool voiceCallEnabled;
  final bool videoCallEnabled;
}

/// 公文额度结构与 Worker `document` 对象逐字段对应。 / The official document quota structure corresponds to the Worker `document` object field by field.
class SquareDocumentQuota {
  const SquareDocumentQuota({
    required this.textMaxChars,
    required this.imageQuality,
    required this.maxImages,
  });

  final int textMaxChars;
  final String imageQuality;
  final int maxImages;
}

/// 视频额度结构与 Worker `video` 对象逐字段对应。 / The video quota structure corresponds to the Worker `video` object field by field.
class SquareVideoQuota {
  const SquareVideoQuota({
    required this.textMaxChars,
    required this.videoQuality,
    required this.videoMaxSeconds,
    required this.videoMaxBytes,
  });

  final int textMaxChars;
  final String videoQuality;
  final int videoMaxSeconds;

  /// 单个发布视频体积上限（整数字节，1024进制展示）：自由 12MiB / 民主 200MiB / 薪火 1800MiB。 / Single published video volume limit (integer byte, 1024 decimal display): free 12MiB / democracy 200MiB / fire 1800MiB.
  final int videoMaxBytes;
}

/// 文章额度结构与 Worker `article` 对象逐字段对应。 / The article quota structure corresponds to the Worker `article` object field by field.
class SquareArticleQuota {
  const SquareArticleQuota({
    required this.titleMinChars,
    required this.titleMaxChars,
    required this.bodyMaxChars,
    required this.coverQuality,
    required this.imageQuality,
    required this.maxImages,
    required this.maxVideos,
  });

  final int titleMinChars;
  final int titleMaxChars;
  final int bodyMaxChars;
  final String coverQuality;
  final String imageQuality;
  final int maxImages;
  final int maxVideos;
}

/// 服务端唯一广场空间上限；不再包含周期或并发额度。 / The server's sole square-storage capacity limit; it no longer includes periodic or concurrency quotas.
class SquareMembershipUsageQuota {
  const SquareMembershipUsageQuota({required this.storageBytes});

  /// 当前档位允许占用的总存储空间（整数字节，1024进制展示），不随订阅周期重置。 / The current gear allows the total storage space occupied (integer bytes, 1024 decimal display), which is not reset with the subscription cycle.
  final int storageBytes;
}

/// 当前会员已用量与未过期上传预留的合计；手机端只用于发布前预检。 / The total amount of current members' usage and unexpired uploads reserved; the mobile terminal is only used for pre-inspection before release.
class SquareMembershipUsageState {
  const SquareMembershipUsageState({
    this.usedBytes = 0,
    this.reservedBytes = 0,
    this.dayStart = 0,
    this.daily = const {},
    this.observedAt = 0,
    this.attachment,
  });

  final int usedBytes;
  final int reservedBytes;
  final int dayStart;
  final Map<String, int> daily;
  final int observedAt;
  final Map<String, dynamic>? attachment;

  Map<String, dynamic> toJson() => {
    'used_bytes': usedBytes,
    'reserved_bytes': reservedBytes,
    'day_start': dayStart,
    'daily': daily,
    'observed_at': observedAt,
    if (attachment != null) 'attachment': attachment,
  };
}

/// 复用已认证 HTTP 传输读取当前会话的资源许可。
mixin MembershipClient {
  Future<Map<String, dynamic>> requestAuthenticatedJson(
    String path,
    SquareSession session,
  );

  Future<Map<String, dynamic>> writeMemberRequest(
    String path,
    SquareSession session,
    Map<String, Object?> data,
  ) => Future.error(UnsupportedError('会员写入接口未配置'));

  /// 服务端只交付本次资源许可、规则和实际用量。 / The server only delivers the resource license, rules and actual usage.
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async {
    return MembershipApi.decodeResourceAuthorization(
      await requestAuthenticatedJson('/membergate', session),
    );
  }
}

abstract final class MembershipApi {
  static SquareResourceAuthorization decodeLocalPublicationAuthorization(
    Map<String, dynamic> data,
    SquareSession session,
  ) {
    if (!session.matchesLocalMembergate(data['gate'])) {
      throw const SquareApiException(
        '本地会员门禁响应与当前会话不一致',
        errorCode: 'square_local_entitlement_unavailable',
      );
    }
    final authorization = decodeResourceAuthorization(data);
    if (authorization.validUntil > session.expiresAt) {
      throw const SquareApiException('本地会员门禁期限超过当前会话');
    }
    return authorization;
  }

  static SquareResourceAuthorization decodeResourceAuthorization(
    Map<String, dynamic> data,
  ) {
    final authorization = data['authorization'];
    final gate = data['gate'];
    if (data['is_ok'] != true ||
        authorization is! Map<String, dynamic> ||
        authorization['allowed'] is! bool ||
        gate is! Map<String, dynamic> ||
        gate['valid_until'] is! int ||
        (gate['valid_until'] as int) <= 0 ||
        (gate['valid_until'] as int) > 9007199254740991 ||
        data['usage'] is! Map<String, dynamic> ||
        data.containsKey('membergate') ||
        data.containsKey('membergate_active') ||
        data.containsKey('final_hash')) {
      throw const SquareApiException('资源授权响应不完整');
    }
    final plans = decodeMembershipPlans(data['plans']);
    final raw = authorization['plan'];
    if (authorization['allowed'] == true && raw is! Map<String, dynamic> ||
        authorization['allowed'] == false && raw != null) {
      throw const SquareApiException('资源授权档位无效');
    }
    return SquareResourceAuthorization(
      allowed: authorization['allowed'] as bool,
      validUntil: gate['valid_until'] as int,
      plan: raw == null
          ? null
          : _parseMembershipPlan(raw as Map<String, dynamic>),
      plans: plans,
      usageState: decodeMembershipUsage(data['usage']),
      cleanupAfter: decodeCleanupNotice(data['storage_cleanup_notice']),
    );
  }

  static int? decodeCleanupNotice(Object? value) {
    if (value == null) return null;
    if (value is! Map<String, dynamic> ||
        value['notified_at'] is! int ||
        value['cleanup_after'] is! int ||
        value['storage_limit_bytes'] is! int ||
        (value['storage_limit_bytes'] as int) <= 0 ||
        (value['notified_at'] as int) <= 0 ||
        value['cleanup_after'] != (value['notified_at'] as int) + 86400000) {
      throw const SquareApiException('会员存储清理提醒无效');
    }
    return value['cleanup_after'] as int;
  }

  static List<SquareMembershipPlan> decodeMembershipPlans(Object? value) {
    if (value is! List || value.any((row) => row is! Map<String, dynamic>)) {
      throw const SquareApiException("会员档位响应不完整");
    }
    final plans = value
        .whereType<Map<String, dynamic>>()
        .map(_parseMembershipPlan)
        .toList(growable: false);
    if (plans.length != 3 ||
        plans.map((p) => p.memberLevel).toSet().length != 3) {
      throw const SquareApiException('会员三档额度响应不完整');
    }
    return List.unmodifiable(plans);
  }

  static Map<String, int> _quotaMap(Object? value, List<String> fields) {
    if (value is! Map<String, dynamic> ||
        fields.any((key) => !value.containsKey(key))) {
      throw const SquareApiException('会员额度或用量响应不完整');
    }
    final result = <String, int>{};
    for (final entry in value.entries) {
      if (entry.value is! int ||
          entry.value < 0 ||
          entry.value > 9007199254740991) {
        throw const SquareApiException('会员额度或用量无效');
      }
      result[entry.key] = entry.value as int;
    }
    return Map.unmodifiable(result);
  }

  static SquareMembershipPlan _parseMembershipPlan(Map<String, dynamic> data) {
    final level = _requireString(data, 'member_level');
    final name =
        membershipTierName(level) ?? (throw const SquareApiException('会员档位未知'));
    final plan = data['plan'], limits = data['limits'];
    const planKeys = {
      'member_level',
      'file_limit',
      'video_max_seconds',
      'video_max_bytes',
      'article_max_images',
      'article_max_videos',
    };
    if (plan is Map &&
        (plan.length != planKeys.length ||
            !plan.keys.every(planKeys.contains))) {
      throw const SquareApiException('会员规格版本不一致');
    }

    if (plan is! Map<String, dynamic> ||
        limits is! Map<String, dynamic> ||
        plan['member_level'] != level) {
      throw const SquareApiException('会员额度响应不完整');
    }
    int quota(Map<String, dynamic> source, String key) {
      final value = source[key];
      if (value is! int || value < 0 || value > 9007199254740991) {
        throw const SquareApiException('会员额度无效');
      }
      return value;
    }

    final media = _quotaMap(limits, const [
      'image_bytes',
      'image_dimension',
      'storage_bytes',
      'image_quality',
      'thumbnail_bytes',
      'thumbnail_dimension',
      'thumbnail_quality',
      'cover_bytes',
      'cover_dimension',
      'cover_quality',
      'video_width',
      'video_height',
      'video_total_bitrate',
      'video_peak_bitrate',
      'audio_bitrate',
      'video_frame_rate',
      'keyframe_secs',
      'audio_sample_rate',
    ]);
    final resources = _quotaMap(data['resources'], const ['attachment_bytes']);
    final dailyLimits = _quotaMap(
      data['daily_limits'],
      data['daily_limits'] is Map
          ? (data['daily_limits'] as Map).keys.cast<String>().toList()
          : const [],
    );
    if (dailyLimits.isEmpty || dailyLimits.values.any((v) => v <= 0)) {
      throw const SquareApiException('每日资源额度无效');
    }
    final imageQuality = '${quota(limits, 'image_dimension')}px';
    final videoQuality = '${quota(limits, 'video_height')}p';
    return SquareMembershipPlan(
      memberLevel: level,
      displayName: name,
      fileLimit: quota(plan, 'file_limit'),
      imageBytes: quota(limits, 'image_bytes'),
      imageDimension: quota(limits, 'image_dimension'),
      media: media,
      resources: resources,
      dailyLimits: dailyLimits,
      // 保留既有三档聊天展示能力；授权仍由实际会话和宿主聊天许可决定。 / Retain the existing three-file chat display capability; the authorization is still determined by the actual session and the host chat license.
      chat: const SquareChatQuota(
        textEnabled: true,
        emojiEnabled: true,
        stickerEnabled: true,
        imageEnabled: true,
        voiceSecs: 180,
        videoSecs: 180,
        voiceCallEnabled: true,
        videoCallEnabled: true,
      ),
      // 文本/标题上限来自既有发布协议，动态媒体/周期/存储额度只读服务器plan/limits。 / The text/title upper limit comes from the existing release protocol, and the dynamic media/cycle/storage quota is read-only server plan/limits.
      document: SquareDocumentQuota(
        textMaxChars: 300,
        imageQuality: imageQuality,
        maxImages: 9,
      ),
      video: SquareVideoQuota(
        textMaxChars: 300,
        videoQuality: videoQuality,
        videoMaxSeconds: quota(plan, 'video_max_seconds'),
        videoMaxBytes: quota(plan, 'video_max_bytes'),
      ),
      article: SquareArticleQuota(
        titleMinChars: 10,
        titleMaxChars: 50,
        bodyMaxChars: 30000,
        coverQuality: '${quota(limits, 'cover_dimension')}px',
        imageQuality: imageQuality,
        maxImages: quota(plan, 'article_max_images'),
        maxVideos: quota(plan, 'article_max_videos'),
      ),
      usage: SquareMembershipUsageQuota(
        storageBytes: quota(limits, 'storage_bytes'),
      ),
    );
  }

  static SquareMembershipUsageState decodeMembershipUsage(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const SquareApiException('会员用量响应缺失');
    }
    for (final field in [
      'used_bytes',
      'reserved_bytes',
      'day_start',
      'observed_at',
    ]) {
      final count = value[field];
      if (count is! int || count < 0 || count > 9007199254740991) {
        throw const SquareApiException('会员用量响应无效');
      }
    }
    final attachment = value['attachment'];
    if (attachment != null) {
      if (attachment is! Map<String, dynamic> ||
          !const {'available', 'unavailable'}.contains(attachment['status'])) {
        throw const SquareApiException('聊天存量状态无效');
      }
      if (attachment['status'] == 'available') {
        for (final key in ['observed_at', 'bytes']) {
          final n = attachment[key];
          if (n is! int || n < 0 || n > 9007199254740991) {
            throw const SquareApiException('聊天存量无效');
          }
        }
      }
    }
    return SquareMembershipUsageState(
      usedBytes: value['used_bytes'] as int,
      reservedBytes: value['reserved_bytes'] as int,
      dayStart: value['day_start'] as int,
      daily: _quotaMap(
        value['daily'],
        value['daily'] is Map
            ? (value['daily'] as Map).keys.cast<String>().toList()
            : const [],
      ),
      observedAt: value['observed_at'] as int,
      attachment: attachment == null
          ? null
          : Map<String, dynamic>.unmodifiable(
              attachment as Map<String, dynamic>,
            ),
    );
  }

  static String _requireString(Map<String, dynamic> data, String key) {
    final value = data[key];
    if (value is String && value.isNotEmpty) return value;
    throw SquareApiException('广场服务响应缺少 $key');
  }
}

class MembershipBusinessGate extends StatefulWidget {
  const MembershipBusinessGate({
    super.key,
    required this.child,
    this.localContent = false,
    this.sessionProvider,
  });
  final Widget child;
  final bool localContent;
  final MembershipSessionProvider? sessionProvider;
  @override
  State<MembershipBusinessGate> createState() => _MembershipBusinessGateState();
}

class _MembershipBusinessGateState extends State<MembershipBusinessGate> {
  bool _unregistered = false;
  int _generation = 0;
  bool _ready = false;
  String? _error;
  Future<void>? _actionFlight;
  ValueListenable<int>? _security;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_generation != 0) {
      return;
    }
    _security = MembershipHost.current.revision(context);
    _security?.addListener(_changed);
    MembershipRevision.instance.listenable.addListener(_changed);
    _check();
  }

  void _changed() {
    _generation++;
    if (mounted) {
      setState(() {
        _ready = false;
        _error = null;
      });
    }
    _check();
  }

  Future<void> _retry() {
    final existing = _actionFlight;
    if (existing != null) {
      return existing;
    }
    late final Future<void> task;
    task = _check(userInitiated: true).whenComplete(() {
      if (identical(_actionFlight, task)) {
        _actionFlight = null;
      }
    });
    _actionFlight = task;
    return task;
  }

  Future<void> _check({bool userInitiated = false}) async {
    final generation = ++_generation;
    _unregistered = false;
    final revision = _security?.value;
    try {
      if (!widget.localContent) {
        final provider =
            widget.sessionProvider ?? MembershipHost.current.session(context);
        final resolution = provider == null
            ? null
            : userInitiated
            ? await MembershipHost.current.resolveAction(context, provider)
            : await provider.resolveSession();
        if (!mounted ||
            generation != _generation ||
            revision != _security?.value) {
          return;
        }
        final session = resolution?.session;
        if (session == null) {
          setState(() {
            _ready = false;
            _error =
                resolution?.message ?? SquareSessionStatus.noWallet.message;
            _unregistered = resolution?.errorCode == 'identity_unregistered';
          });
          return;
        }
        await MembershipAccess.requireSquareSession(session);
      }
      if (!mounted ||
          generation != _generation ||
          revision != _security?.value) {
        return;
      }
      setState(() {
        _ready = true;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted ||
          generation != _generation ||
          revision != _security?.value) {
        return;
      }
      setState(() {
        _ready = false;
        _error = MembershipHost.current.sessionError(error);
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    _security?.removeListener(_changed);
    MembershipRevision.instance.listenable.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return widget.child;
    }
    if (_unregistered) {
      return Scaffold(
        body: MembershipHost.current.registration(
          description: '注册后即可使用公民服务。',
          onRegistered: _changed,
        ),
      );
    }
    return Scaffold(
      body: _error == null
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) => RefreshIndicator(
                onRefresh: _retry,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    SizedBox(
                      height: constraints.maxHeight,
                      child: Center(
                        child: Text(_error!, textAlign: TextAlign.center),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// 服务端规则的本地执行器。原账本是确认值，预留是尚未确认的本机请求；两者不互相冒充。 / The local actuator of the server-side rules. The original ledger is the confirmed value, and the reserved is an unconfirmed local request; the two do not impersonate each other.
/// 所有数值上限均消费gate/plan，不按会员名称推导，不持久化授权或另建用量表。 / All numerical upper limits consume gate/plan, not derived according to the member name, no permanent authorization or separate scale.
final class MembershipResourceGate implements SquareResourceGate {
  static const _stockMetrics = {'storage_bytes', 'attachment_bytes'};
  final Map<String, _ResourceScope> _scopes = {};
  String _key(String origin, SquareSession s) => jsonEncode([
    origin,
    s.userIdentity.toJson(),
    s.accountId,
    s.deviceId,
    s.sessionToken,
  ]);

  @override
  void invalidate(String accountId) {
    MembershipAccess.avatarLevels.invalidate(accountId);
    _scopes.removeWhere((_, scope) => scope.session.accountId == accountId);
    MembershipAccess._citizenSessions.removeWhere(
      (_, session) => session.accountId == accountId,
    );
    MembershipAccess._authorizations.removeWhere(
      (_, entry) => entry.session.accountId == accountId,
    );
  }

  void expireMember(String? cid) {
    for (final scope in _scopes.values) {
      if (scope.session.cidNumber == cid) {
        scope.invalidateStock();
      }
    }
  }

  @override
  int sample(String origin, SquareSession session) =>
      _scopes[_key(origin, session)]?.stockRevision ?? 0;

  /// 用真实服务端时间锚定单调时钟；手机系统时间跳变不能延长服务端许可。 / Use the real server time to anchor the monotone clock; the time jump of the mobile phone system cannot extend the server license.
  @override
  void observe(
    String origin,
    SquareSession session,
    Map<String, dynamic> data, {
    String? path,
    int? sample,
  }) {
    if (path != null &&
        (RegExp(r'^/api/8964/uploads/[^/]+/(complete|abort)$').hasMatch(path) ||
            RegExp(r'^/api/8964/posts/[^/]+/delete$').hasMatch(path))) {
      expireMember(session.cidNumber);
      MembershipAccess._authorizations.remove(session.cidNumber);
    }
    final raw = data['gate'];
    if (raw is! Map<String, dynamic> ||
        raw['version'] != 3 ||
        ServiceUserIdentity.fromJson(raw['user']) != session.userIdentity ||
        raw['session'] !=
            sha256.convert(utf8.encode(session.sessionToken)).toString() ||
        raw['account_id'] != session.accountId ||
        raw['device_id'] != session.deviceId) {
      return;
    }
    final now = raw['server_time'],
        end = raw['valid_until'],
        day = raw['day_millis'];
    if (!_number(now) ||
        !_number(end) ||
        !_number(day) ||
        day == 0 ||
        end <= now ||
        raw['rules'] is! Map ||
        raw['resource_actions'] is! Map ||
        raw['daily_limits'] is! Map ||
        raw['base_daily_limits'] is! Map ||
        raw['device_limits'] is! Map ||
        raw['profile_media'] is! Map) {
      return;
    }
    MembershipAccess.rememberCitizenSession(session);
    if (raw['plans'] is List) {
      final plans = MembershipApi.decodeMembershipPlans(raw['plans']);
      MembershipAccess._plans[session.cidNumber] = {
        for (final p in plans) p.memberLevel: p,
      };
    }
    final key = _key(origin, session);
    var scope = _scopes[key];
    if (scope != null && now < scope.anchor) {
      return;
    }
    scope ??= _ResourceScope(session);
    _scopes[key] = scope;
    scope.session = session;
    scope.anchor = now as int;
    scope.clock = Stopwatch()..start();
    scope.receivedAt = DateTime.now().millisecondsSinceEpoch;
    scope.deadline = end as int;
    scope.gate = raw;
    final usage = data['usage'];
    if (usage is Map && _number(usage['day_start']) && usage['daily'] is Map) {
      final window = usage['day_start'] as int;
      for (final entry in (usage['daily'] as Map).entries) {
        if (entry.key is String && _number(entry.value)) {
          scope.confirm(entry.key as String, window, entry.value as int);
        }
      }
    }
    if (data['authorization'] is Map) {
      try {
        final member = MembershipApi.decodeResourceAuthorization(data);
        final u = member.usageState;
        // 在途变更可能已经包含在快照中，不能把快照再与其预留相加。 / In-the-way changes may already be included in the snapshot, and the snapshot cannot be added to its reservation.
        // 变更结束前继续使用原基线；结束后只接受本代次发起的新采样。 / Continue to use the original baseline before the end of the change; only accept new samples initiated by this generation after the end.
        final currentSample = sample == null || sample == scope.stockRevision;
        final pendingStock = scope.holds.any(
          (h) => h.amounts.keys.any((k) => _stockMetrics.contains(k.$1)),
        );
        if (u != null && currentSample && !pendingStock) {
          scope.gauges = {'storage_bytes': u.usedBytes + u.reservedBytes};
        }
        final attachment = currentSample && !pendingStock && usage is Map
            ? usage['attachment']
            : null;
        scope.attachmentAvailable =
            attachment is Map && attachment['status'] == 'available';
        if (scope.attachmentAvailable) {
          for (final entry in const {'bytes': 'attachment_bytes'}.entries) {
            if (_number(attachment[entry.key])) {
              scope.gauges[entry.value] = attachment[entry.key] as int;
            }
          }
        }
      } on Object {
        scope.gauges.clear();
      }
    }
  }

  /// 规则未知时不伪造会员或零用量；普通操作仍到原服务端校验。 / When the rules are unknown, the membership or zero usage is not faked; ordinary operations still go to the original server for verification.
  /// 聊天使用会员门禁许可；其它业务按现有轻节点快照和静态规则预检。 / Chat uses member access control license; other services are pre-checked according to existing light node snapshots and static rules.
  @override
  Future<SquareResourceLease> reserve({
    required String origin,
    required SquareSession session,
    required String operation,
    String? target,
    String? operationId,
    Map<String, int> costs = const {},
    Map<String, Map<String, int>> actions = const {},
  }) async {
    await session.validateCurrent();
    final key = _key(origin, session);
    final scope = _scopes[key];
    if (!session.isUsable) {
      throw const SquarePreflightException('当前公民会话已失效', 'session_expired');
    }
    if (scope == null || scope.now >= scope.deadline) {
      return _LocalResourceLease(null, const {}, null);
    }
    final current = scope;
    final basic = switch (operation) {
      'contacts' || 'card' || 'card_avatar' || 'account' => true,
      _ => false,
    };
    final plan = basic ? null : MembershipAccess._authorizedPlan(session);
    final limits = <String, int>{};
    _copyNumbers(
      current.gate[basic ? 'base_daily_limits' : 'daily_limits'],
      limits,
    );
    if (plan != null) limits.addAll(plan.dailyLimits);
    final device = current.gate['device_limits'] as Map;
    final minute = device['window_millis'];
    if (_number(minute) && minute > 0) {
      for (final e in const {
        'frames': 'device_frames',
        'frame_bytes': 'device_frame_bytes',
        'pings': 'device_pings',
      }.entries) {
        if (_number(device[e.key])) {
          limits[e.value] = device[e.key] as int;
        }
      }
    }
    if (plan != null) {
      limits.addAll({'storage_bytes': plan.usage.storageBytes});
      limits.addAll(plan.resources);
    }
    final amounts = <String, int>{...costs};
    final actionRules = current.gate['resource_actions'] as Map;
    for (final action in actions.entries) {
      final rules = actionRules[action.key];
      if (rules is! List) {
        continue;
      }
      for (final raw in rules) {
        if (raw is! Map ||
            raw['metric'] is! String ||
            raw['amount'] is! String) {
          continue;
        }
        if (raw['when'] == 'begin_attachment' &&
            action.value['begin_attachment'] != 1) {
          continue;
        }
        final amount = raw['amount'] == 'one' ? 1 : action.value[raw['amount']];
        if (amount == null || amount == 0 && raw['when'] == 'positive') {
          continue;
        }
        if (amount < 0) {
          throw const SquarePreflightException(
            '资源请求不合法',
            'invalid_resource_cost',
          );
        }
        amounts.update(
          raw['metric'] as String,
          (v) => v + amount,
          ifAbsent: () => amount,
        );
      }
    }
    final day = current.gate['day_millis'] as int;
    final reserved = <(String, int), int>{};
    final chargeAt = current.now;
    // 同一附件许可仅有一份本地预留；重试仍逐次检查设备帧并交服务端核对指纹。 / There is only one local reservation for the same attachment license; try to check the device frame one by one and submit it to the server to check the fingerprint.
    final previous = operationId == null
        ? null
        : current.operations[operationId];
    for (final entry in amounts.entries) {
      if (entry.value < 0 || entry.value > 9007199254740991) {
        throw const SquarePreflightException(
          '资源请求不合法',
          'invalid_resource_cost',
        );
      }
      final metric = entry.key;
      if (previous != null &&
          (metric == 'attachment_begins' ||
              metric == 'attachment_bytes' &&
                  !previous._done &&
                  previous.amounts.keys.any((k) => k.$1 == metric))) {
        continue;
      }
      final gauge = _stockMetrics.contains(metric);
      final window = gauge
          ? -1
          : chargeAt ~/
                (metric.startsWith('device_') && _number(minute) && minute > 0
                    ? minute as int
                    : day) *
                (metric.startsWith('device_') && _number(minute) && minute > 0
                    ? minute as int
                    : day);
      final id = (metric, window);
      final used = gauge
          ? current.gauges[metric] ?? 0
          : current.confirmed[id] ?? 0;
      final pending = current.holds.fold<int>(
        0,
        (v, hold) => v + (hold.amounts[id] ?? 0),
      );
      final limit = limits[metric];
      if (limit != null && used + pending + entry.value > limit) {
        throw SquarePreflightException('当前资源用量已达上限，请查看会员用量', 'resource_limit');
      }
      reserved[id] = entry.value;
    }
    final lease = _LocalResourceLease(
      current,
      reserved,
      () =>
          identical(_scopes[key], current) &&
          MembershipAccess._sameSession(current.session, session),
    );
    lease.previous = previous;
    if (operationId != null && previous == null) {
      current.operations[operationId] = lease;
    }
    if (reserved.keys.any((k) => _stockMetrics.contains(k.$1))) {
      current.stockRevision++;
    }
    current.holds.add(lease);
    return lease;
  }

  Map<String, dynamic>? profileMedia(String origin, SquareSession session) {
    final scope = _scopes[_key(origin, session)];
    return scope != null
        ? Map<String, dynamic>.from(scope.gate['profile_media'] as Map)
        : null;
  }

  static bool _number(Object? v) => v is int && v >= 0 && v <= 9007199254740991;
  static void _copyNumbers(Object? source, Map<String, int> to) {
    if (source is Map) {
      for (final e in source.entries) {
        if (e.key is String && _number(e.value)) {
          to[e.key as String] = e.value as int;
        }
      }
    }
  }
}

final class _ResourceScope {
  _ResourceScope(this.session);
  SquareSession session;
  int anchor = 0, deadline = 0;
  Stopwatch clock = Stopwatch();
  int receivedAt = DateTime.now().millisecondsSinceEpoch;
  int get now {
    final wall = DateTime.now().millisecondsSinceEpoch - receivedAt;
    return anchor +
        (wall > clock.elapsedMilliseconds ? wall : clock.elapsedMilliseconds);
  }

  Map<String, dynamic> gate = {};
  bool attachmentAvailable = false;
  Map<String, int> gauges = {};
  final Map<(String, int), int> confirmed = {};
  final List<_LocalResourceLease> holds = [];
  final Map<String, _LocalResourceLease> operations = {};
  int stockRevision = 0;
  void invalidateStock() {
    stockRevision++;
    gauges.clear();
    MembershipAccess._authorizations.remove(session.cidNumber);
  }

  void confirm(String metric, int window, int used) {
    final key = (metric, window);
    if (used > (confirmed[key] ?? -1)) {
      confirmed[key] = used;
    }
  }
}

final class _LocalResourceLease implements SquareResourceLease {
  _LocalResourceLease(this.scope, this.amounts, this.current);
  final _ResourceScope? scope;
  final Map<(String, int), int> amounts;
  final bool Function()? current;
  _LocalResourceLease? previous;
  bool _sent = false, _done = false;
  void _unknownStock() {
    final s = scope;
    if (s == null) {
      return;
    }
    var changed = false;
    for (final key in amounts.keys.toList()) {
      if (MembershipResourceGate._stockMetrics.contains(key.$1)) {
        s.gauges.remove(key.$1);
        amounts.remove(key);
        changed = true;
      }
    }
    // 存量不是不可逆日扣量。未知存量明确失效，下一次按需采样或交服务端判定；日扣量仍保留。 / The stock is not irreversible daily deduction. The unknown stock is clearly invalid, and the next on-demand sampling or delivery to the server for judgment; the daily deduction is still retained.
    if (changed) {
      s.invalidateStock();
    }
  }

  @override
  void sent() {
    if (current?.call() == false) {
      throw const SquarePreflightException('当前用户已变化', 'identity_changed');
    }
    _sent = true;
  }

  @override
  void cancel() {
    if (_sent && !_done) {
      _unknownStock();
    }
    if (!_sent && !_done) {
      _done = true;
      scope?.holds.remove(this);
      scope?.operations.removeWhere((_, value) => identical(value, this));
    }
  }

  @override
  void finish({
    Map<String, String>? headers,
    ResourceUsage? receipt,
    bool accepted = true,
    bool uncertain = false,
  }) {
    if (_done || current?.call() == false) {
      return;
    }
    final raw = headers?['x-citizenserve-usage'];
    if (receipt == null && raw != null && raw.length <= 8192) {
      try {
        final v = jsonDecode(raw);
        if (v is Map<String, dynamic> &&
            MembershipResourceGate._number(v['server_time_millis']) &&
            v['counters'] is List &&
            (v['counters'] as List).every(
              (c) =>
                  c is Map &&
                  c['metric'] is String &&
                  MembershipResourceGate._number(c['window_start_millis']) &&
                  MembershipResourceGate._number(c['used']) &&
                  MembershipResourceGate._number(c['charged']),
            )) {
          // 官方Proto解析直接进入WSS使用的同一类型，不逐字段回抄。 / The official Proto parsing directly enters the same type used by WSS, and does not copy back by field.
          receipt = ResourceUsage()..mergeFromProto3Json(v);
        }
      } on FormatException {
        /* 损坏回执不退款。 / The damaged receipt will not be refunded. */
      }
    }
    final s = scope;
    if (s != null && receipt != null) {
      if (receipt.userId != s.session.cidNumber ||
          receipt.deviceId != s.session.deviceId ||
          receipt.accountId != s.session.accountId ||
          !MembershipResourceGate._number(receipt.serverTimeMillis.toInt())) {
        return;
      }
      for (final c in receipt.counters) {
        if (c.metric.isEmpty ||
            !MembershipResourceGate._number(c.windowStartMillis.toInt()) ||
            !MembershipResourceGate._number(c.used.toInt()) ||
            !MembershipResourceGate._number(c.charged.toInt()) ||
            c.charged > c.used) {
          return;
        }
      }
      final counters = receipt.counters;
      for (final c in counters) {
        s.confirm(c.metric, c.windowStartMillis.toInt(), c.used.toInt());
      }
      if (uncertain) {
        // 部分回执只结算其准确窗口；未知剩余继续预留，不重复累计已确认成本。 / Part of the receipt only settles its accurate window; the unknown surplus continues to be reserved, and the cumulative confirmed cost is not repeated.
        amounts.removeWhere(
          (key, _) => counters.any(
            (c) => c.metric == key.$1 && c.windowStartMillis.toInt() == key.$2,
          ),
        );
        _unknownStock();
        if (amounts.isNotEmpty) {
          return;
        }
      }
    } else if (raw != null || uncertain && _sent) {
      _unknownStock();
      if (amounts.isNotEmpty) {
        return;
      }
    }
    // 重试回执结算原许可，不把同一操作的未知日扣量留成第二份消耗。 / Retry receipt settlement against the original grant, rather than counting the same operation's unknown daily usage as a second consumption.
    final licensed =
        accepted ||
        receipt != null &&
            receipt.counters.any((c) => c.metric == 'attachment_begins');
    final prior = previous;
    if (licensed &&
        prior != null &&
        !prior._done &&
        identical(prior.scope, s)) {
      // 新会话的真实同身份回执也能结算旧令牌的未知预留；旧令牌本身仍不可发送。 / The real identity receipt of the new session can also settle the unknown reservation of the old token; the old token itself still cannot be sent.
      prior._unknownStock();
      prior._done = true;
      s?.holds.remove(prior);
    }
    if (amounts.keys.any(
      (k) => MembershipResourceGate._stockMetrics.contains(k.$1),
    )) {
      _unknownStock();
    }
    if (!licensed && !uncertain) {
      s?.operations.removeWhere((_, value) => identical(value, this));
    }
    _done = true;
    s?.holds.remove(this);
  }
}

// 在会员交易后按CID通知页面重新核验资源授权。 / After the member transaction, re-check the resource authorization according to the CID notification page.

/// 会员交易确认后资源授权需要重新核验的定向事件。 / After the member transaction is confirmed, the resource authorization needs to be re-checked for directional events.
///
/// 事件只通知已挂载页面按永久 [cidNumber] 重读本机统一缓存；它不携带会员档位、 / The event only notifies the mounted page to reread the local unified cache according to permanent [cidNumber]; it does not carry the member file,
/// 有效态或到期时间，避免各页面复制第二份会员状态。 / Valid status or expiration time, avoid copying the second membership status on each page.

/// 将已确定的请求定位映射到会员操作及资源预扣。
({
  String operation,
  String? target,
  Map<String, int> costs,
  Map<String, Map<String, int>> actions,
  bool connectionPreview,
})
membershipRequestPolicy(
  String path,
  String method,
  Uri uri,
  String Function() body, {
  required bool media,
  required int? expectedBytes,
}) {
  var connectionPreview = false;
  var operation = 'account';
  String? target;
  final actions = <String, Map<String, int>>{};
  final costs = <String, int>{};
  if (path == '/chat/access') {
    operation = 'chat';
    actions['chat_connect'] = const {};
    connectionPreview =
        true; // 仅预留后续连接，实际扣量由WS握手回执确认。 / Only the follow-up connection is reserved, and the actual amount of deduction is confirmed by the WS handshake receipt.
  } else if (path.startsWith('/membergate')) {
    operation = 'membergate';
  } else if (path == '/user/contacts' || path.startsWith('/user/contacts/')) {
    operation = 'contacts';
  } else if (path.startsWith('/user/cards/')) {
    target = path.split('/')[3];
    operation = path.endsWith('/avatar') ? 'card_avatar' : 'card';
  } else if (RegExp(r'^/user/profiles/[^/]+/access$').hasMatch(path)) {
    operation = 'account';
  } else if (path.startsWith('/user/profiles/')) {
    target = path.split('/')[3];
    operation = path.contains('/assets/') ? 'profile_asset' : 'profile';
  } else if (media) {
    operation = 'media';
    actions['media_request'] = const {};
    if (method != 'HEAD') {
      actions['media_body'] = {'bytes': expectedBytes ?? 1};
    }
  } else if (path == '/notify' &&
      method == 'GET' &&
      uri.queryParameters['group'] == 'post') {
    operation =
        'square'; // 含帖子摘要的通知分组沿广场会员规则。 / The notification with the summary of the post is grouped along the square membership rules.
  } else if (path.startsWith('/8964/') &&
      path != '/8964/blocks' &&
      !path.startsWith('/8964/blocks/')) {
    operation =
        path.contains('/feed/') || path == '/8964/posts' && method == 'GET'
        ? 'square_feed'
        : RegExp(r'^/8964/posts/[^/]+$').hasMatch(path) && method == 'GET'
        ? 'square_post'
        : path == '/8964/posts' && method == 'POST'
        ? 'square_publish'
        : 'square';
  }
  if (operation == 'profile_asset' || operation == 'card_avatar') {
    actions['profile_read'] = const {};
    if (method != 'HEAD') {
      actions['media_body'] = {'bytes': expectedBytes ?? 1};
    }
  }
  return (
    operation: operation,
    target: target,
    costs: costs,
    actions: actions,
    connectionPreview: connectionPreview,
  );
}

/// 报价与已付权益由服务端确认。交易提交后保留原订单用于核销。
class SubscriptionService {
  SubscriptionService({MembershipClient? api}) : _suppliedClient = api;

  final MembershipClient? _suppliedClient;
  late final MembershipClient _api =
      _suppliedClient ?? MembershipHost.current.client();

  Future<void> requireSquareAccess(SquareSession session) =>
      MembershipAccess.requireSquareSession(session);

  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) => MembershipAccess._authorizeSession(
    session,
    client: _api,
    forceRefresh: forceRefresh,
  );

  Future<MemberSubscriptionView> load(SquareSession session) async {
    final results = await Future.wait([
      authorizeResources(session, forceRefresh: true),
      _api.requestAuthenticatedJson('/member/subscription', session),
      _api.requestAuthenticatedJson('/member/plans', session),
    ]);
    await session.validateCurrent();
    final resources = results[0] as SquareResourceAuthorization;
    final member = results[1] as Map<String, dynamic>;
    final record = member['subscription'];
    final pending = member['pending'];
    await _restorePending(session, pending);
    final prices = (results[2] as Map<String, dynamic>)['prices'];
    if (prices is! List || record != null && record is! Map<String, dynamic>) {
      throw const SubscriptionException('平台会员响应无效');
    }
    final byLevel = <String, MemberPrice>{};
    for (final raw in prices) {
      if (raw is! Map<String, dynamic> ||
          !_tierOrder.contains(raw['level']) ||
          raw['price_fen'] is! int ||
          (raw['price_fen'] as int) <= 0 ||
          raw['version'] is! int ||
          (raw['version'] as int) <= 0) {
        throw const SubscriptionException('平台会员价格无效');
      }
      byLevel[raw['level'] as String] = MemberPrice(
        raw['price_fen'] as int,
        raw['version'] as int,
      );
    }
    final state = record as Map<String, dynamic>?;
    final renew = state?['renew'] == true;
    return MemberSubscriptionView(
      SquareMembershipState(
        active: resources.allowed,
        memberLevel: state?['level'] as String?,
        subState: state == null
            ? null
            : renew
            ? 'active'
            : 'cancelled',
        chargeAt: (state?['paid_from'] as int?) ?? 0,
        paidUntil: (state?['paid_until'] as int?) ?? 0,
        plans: resources.plans,
        usageState: resources.usageState,
        cleanupAfter: resources.cleanupAfter,
      ),
      byLevel,
      pending as Map<String, dynamic>?,
    );
  }

  Future<void> _restorePending(SquareSession session, Object? remote) async {
    final local = await _readMemberIntent(session);
    if (remote == null) {
      final id = local?['request_id'];
      if (local?['submitted'] == true && id is String) {
        await confirm(session, id);
      }
      return;
    }
    if (remote is! Map<String, dynamic> ||
        remote['quote'] is! Map<String, dynamic>) {
      throw const SubscriptionException('平台待核验订单无效');
    }
    final data = remote['quote'] as Map<String, dynamic>;
    final id = data['request_id'];
    if (id is! String) throw const SubscriptionException('平台待核验订单无效');
    final quote = MemberPaymentQuote.read(data, session, id);
    if ((await _readMemberIntent(session)) == null &&
        remote['state'] == 'pending') {
      await _writeMemberIntent(session, {
        'request_id': id,
        'action': quote.action == 'cancel' ? 'cancel' : 'subscribe',
        if (quote.action != 'cancel') 'level': quote.level,
        if (quote.action != 'cancel') 'price_version': quote.priceVersion,
      });
    }
  }

  Future<MemberPaymentQuote> begin(
    SquareSession session,
    String level,
    MemberPrice price,
  ) => _quote(session, level: level, price: price);

  Future<MemberPaymentQuote> cancel(SquareSession session) => _quote(session);

  Future<MemberPaymentQuote> _quote(
    SquareSession session, {
    String? level,
    MemberPrice? price,
  }) async {
    final pending = await _readMemberIntent(session);
    final action = level == null ? 'cancel' : 'subscribe';
    if (pending != null &&
        (pending['action'] != action ||
            pending['level'] != level ||
            pending['price_version'] != price?.version ||
            pending['submitted'] == true)) {
      throw const SubscriptionException('请先核对上一次办理的结果');
    }
    final id = pending?['request_id'] as String? ?? _memberRequestId();
    final input = <String, dynamic>{
      'request_id': id,
      if (level != null) 'level': level,
      if (price != null) 'price_version': price.version,
    };
    await _writeMemberIntent(session, {...input, 'action': action});
    try {
      final data = await _api.writeMemberRequest(
        level == null
            ? '/member/subscription/cancel'
            : '/member/subscription/intents',
        session,
        input,
      );
      final quote = MemberPaymentQuote.read(data['intent'], session, id);
      if (data['state'] != 'pending' ||
          (quote.action == 'cancel') != (action == 'cancel') ||
          (level != null &&
              (quote.level != level || quote.priceVersion != price?.version))) {
        throw const SubscriptionException('平台订单已发生变化');
      }
      return quote;
    } on SquareApiException catch (error) {
      if ([
        'member_price_changed',
        'member_quote_changed',
        'member_payment_conflict',
        'member_payment_unavailable',
        'member_payment_contract_unavailable',
      ].contains(error.errorCode)) {
        await _writeMemberIntent(session, null);
      }
      rethrow;
    }
  }

  Future<String> authorize(
    SquareSession session,
    MemberPaymentQuote quote,
    Future<bool> Function() submit,
  ) async {
    final pending = await _readMemberIntent(session);
    if (pending == null ||
        pending['request_id'] != quote.id ||
        pending['submitted'] == true ||
        session.userIdentity != quote.user) {
      throw const SubscriptionException('平台订单已发生变化');
    }
    // 提交状态不明时只核销原订单，避免网络中断后重复发起签约。
    await _writeMemberIntent(session, {...pending, 'submitted': true});
    if (!await submit()) {
      await _writeMemberIntent(session, pending);
      return 'signing_cancelled';
    }
    return confirm(session, quote.id);
  }

  Future<String> confirm(SquareSession session, String id) async {
    final response = await _api.writeMemberRequest(
      '/member/subscription/confirmations',
      session,
      {'request_id': id},
    );
    final value = response['state'];
    if (response['is_ok'] != true ||
        value is! String ||
        !const {
          'pending',
          'withdrawn',
          'expired',
          'applied',
          'failed',
        }.contains(value)) {
      throw const SubscriptionException('平台核销结果无效');
    }
    if (const {'applied', 'expired', 'failed'}.contains(value)) {
      if ((await _readMemberIntent(session))?['request_id'] == id) {
        await _writeMemberIntent(session, null);
      }
      if (value == 'applied') {
        MembershipAccess.invalidateBusinessMembership(session.cidNumber);
        MembershipRevision.instance.notifyChanged(session.cidNumber);
      }
    }
    return value;
  }

  Future<String> cancelPending(SquareSession session, String id) async {
    final pending = await _readMemberIntent(session);
    if (pending?['submitted'] == true) return confirm(session, id);
    await _api.writeMemberRequest(
      '/member/subscription/intents/cancel',
      session,
      {'request_id': id},
    );
    if (pending?['request_id'] == id) await _writeMemberIntent(session, null);
    return confirm(session, id);
  }
}

final class MemberPaymentQuote {
  MemberPaymentQuote._(Map<String, dynamic> data, this.user)
    : payload = Map.unmodifiable(data);
  final Map<String, dynamic> payload;
  final ServiceUserIdentity user;

  String get id => payload['request_id'] as String;
  String get action => payload['action'] as String;
  String get level => payload['level'] as String;
  int get priceVersion => payload['price_version'] as int;
  int get amount => payload['amount_fen'] as int;
  int get renewal => payload['renewal_fen'] as int;
  int get nextDue => payload['quoted_paid_until'] as int;
  String get recipient =>
      (payload['merchant'] as Map)['recipient_cid'] as String;

  static MemberPaymentQuote read(
    Object? raw,
    SquareSession session,
    String id,
  ) {
    final rawMerchant = raw is Map<String, dynamic> ? raw['merchant'] : null;
    final hex = RegExp(r'^0x[0-9a-f]{64}$');
    if (raw is! Map<String, dynamic> ||
        raw['request_id'] != id ||
        ServiceUserIdentity.fromJson(raw['user']) != session.userIdentity ||
        !const {'start', 'change', 'cancel'}.contains(raw['action']) ||
        !_tierOrder.contains(raw['level']) ||
        raw['authorization_id'] is! String ||
        !hex.hasMatch(raw['authorization_id'] as String) ||
        raw['quote_digest'] is! String ||
        !hex.hasMatch(raw['quote_digest'] as String) ||
        rawMerchant is! Map<String, dynamic> ||
        rawMerchant['recipient_cid'] is! String ||
        rawMerchant['recipient_account'] is! String ||
        !hex.hasMatch(rawMerchant['recipient_account'] as String)) {
      throw const SubscriptionException('平台付款条款无效');
    }
    for (final field in const [
      'amount_fen',
      'renewal_fen',
      'price_version',
      'quoted_at',
      'expires_at',
      'quoted_paid_until',
    ]) {
      final n = raw[field];
      if (n is! int || n < 0 || n > 9007199254740991) {
        throw const SubscriptionException('平台付款金额或期限无效');
      }
    }
    final quote = MemberPaymentQuote._(raw, session.userIdentity);
    final quotedAt = raw['quoted_at'] as int;
    final expiresAt = raw['expires_at'] as int;
    final previous = raw['previous_terms'];
    if (quote.renewal == 0 || quotedAt >= expiresAt ||
        (quote.action == 'start' && (quote.amount == 0 || previous != null)) ||
        (quote.action == 'change' && quote.nextDue <= quotedAt) ||
        (quote.action == 'cancel' && quote.amount != 0)) {
      throw const SubscriptionException('平台付款金额或期限无效');
    }
    if (quote.action != 'start' &&
        (previous is! Map<String, dynamic> ||
            previous['agreement_id'] is! String ||
            !hex.hasMatch(previous['agreement_id'] as String) ||
            !_positivePaymentInteger(previous['terms_revision']) ||
            !_positivePaymentInteger(previous['next_period']) ||
            !_positivePaymentInteger(previous['next_due']))) {
      throw const SubscriptionException('平台订阅合约状态无效');
    }
    return MemberPaymentQuote._({
      ...raw,
      if (previous is Map<String, dynamic>)
        'previous_terms': Map<String, dynamic>.unmodifiable(previous),
      'user': Map<String, dynamic>.unmodifiable(quote.user.toJson()),
      'merchant': Map<String, dynamic>.unmodifiable(rawMerchant),
    }, quote.user);
  }

  static bool _positivePaymentInteger(Object? value) =>
      value is int && value > 0 && value <= 9007199254740991;
}

class MemberPrice {
  const MemberPrice(this.fen, this.version);
  final int fen;
  final int version;
}

class MemberSubscriptionView {
  const MemberSubscriptionView(this.state, this.prices, this.pending);
  final SquareMembershipState state;
  final Map<String, MemberPrice> prices;
  final Map<String, dynamic>? pending;
}

String _memberRequestId() => List.generate(
  16,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

String _memberIntentKey(SquareSession session) =>
    'member.citizenpay.intent.${jsonEncode(session.userIdentity.toJson())}';

Future<Map<String, dynamic>?> _readMemberIntent(SquareSession session) async {
  await session.validateCurrent();
  final raw = (await SharedPreferences.getInstance()).getString(
    _memberIntentKey(session),
  );
  if (raw == null) return null;
  final value = jsonDecode(raw);
  return value is Map<String, dynamic> ? value : null;
}

Future<void> _writeMemberIntent(
  SquareSession session,
  Map<String, dynamic>? value,
) async {
  await session.validateCurrent();
  final store = await SharedPreferences.getInstance();
  await session.validateCurrent();
  final key = _memberIntentKey(session);
  if (value == null) {
    await store.remove(key);
  } else {
    await store.setString(key, jsonEncode(value));
  }
}

const _tierOrder = ['freedom', 'democracy', 'spark'];
const _tierForeground = Colors.white;

class MembershipPage extends StatefulWidget {
  const MembershipPage({
    super.key,
    MembershipSessionProvider? sessionProvider,
    SubscriptionService? subscriptionService,
    this.currentUserContext,
  }) : _sessionProvider = sessionProvider,
       _subscriptionService = subscriptionService;
  final MembershipSessionProvider? _sessionProvider;
  final SubscriptionService? _subscriptionService;
  final MembershipUserContext? currentUserContext;
  @override
  State<MembershipPage> createState() => _MembershipPageState();
}

class _MembershipPageState extends State<MembershipPage>
    with SingleTickerProviderStateMixin {
  late final MembershipSessionProvider _sessionProvider;
  late final SubscriptionService _subscriptionService;
  ValueListenable<int>? _accountSecurity;
  bool _dependenciesReady = false;
  bool _loading = true, _unregistered = false, _busy = false;
  MembershipUserContext? _currentUser;
  SquareSession? _memberSession;
  Map<String, MemberPrice> _prices = {};
  Map<String, dynamic>? _pending;
  int _generation = 0;
  String? _loadFailure;
  bool get _canSubscribe => !_loading && _memberSession != null;
  String get _unavailableLabel => _unregistered
      ? '注册后可订阅'
      : _loading
      ? '会员状态同步中'
      : '会员服务暂不可用';
  late final AnimationController _snapController;
  Animation<double>? _snapAnim;
  double _page = 0;
  int _cardCount = 0;
  SquareMembershipState _state = _emptyMembershipState;

  @override
  void initState() {
    super.initState();
    _snapController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 320),
        )..addListener(() {
          final anim = _snapAnim;
          if (anim != null && mounted) {
            setState(() => _page = anim.value);
          }
        });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _currentUser =
        widget.currentUserContext ?? MembershipHost.current.user(context);
    _sessionProvider =
        widget._sessionProvider ?? MembershipHost.current.session(context)!;
    _subscriptionService = widget._subscriptionService ?? SubscriptionService();
    _accountSecurity = MembershipHost.current.revision(context);
    _accountSecurity?.addListener(_onIdentityChanged);
    _dependenciesReady = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _accountSecurity?.removeListener(_onIdentityChanged);
    _snapController.dispose();
    super.dispose();
  }

  void _onIdentityChanged() {
    if (!mounted) return;
    setState(() {
      _memberSession = null;
      _prices = {};
      _pending = null;
      _unregistered = false;
      _busy = false;
      _state = _emptyMembershipState;
      _page = 0;
    });
    unawaited(_load());
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadFailure = null;
    });
    try {
      final user = await _currentUser?.resolve();
      if (!_current(generation)) return;
      _unregistered = user?.isUnregistered == true;
      if (_unregistered) return;
      final resolution = await _sessionProvider.resolveSession();
      if (!_current(generation)) return;
      final session = resolution.session;
      if (session == null) throw SubscriptionException(resolution.message);
      final data = await _subscriptionService.load(session);
      if (!_current(generation)) return;
      _memberSession = session;
      _prices = data.prices;
      _pending = data.pending;
      if (_state.memberLevel != data.state.memberLevel) {
        _page = _tierIndexOfLevel(data.state.memberLevel).toDouble();
      }
      _state = data.state;
    } on Object {
      if (_current(generation)) {
        _memberSession = null;
        _prices = {};
        _loadFailure = '会员状态暂不可用，请重试';
      }
    } finally {
      if (_current(generation)) setState(() => _loading = false);
    }
  }

  Future<void> _handleAction(
    String level,
    _SubscribeAction requested, {
    bool pendingOnly = false,
    bool withdraw = false,
  }) async {
    final session = _memberSession;
    if (_busy || session == null || !_canSubscribe) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      final String state;
      if (pendingOnly) {
        final order = _pending?['quote'];
        final id = order is Map ? order['request_id'] : null;
        if (id is! String) return;
        state = withdraw
            ? await _subscriptionService.cancelPending(session, id)
            : await _subscriptionService.confirm(session, id);
      } else {
        final price = _prices[level];
        if (requested != _SubscribeAction.cancel && price == null) {
          throw const SubscriptionException('当前平台价格尚未发布');
        }
        final quote = requested == _SubscribeAction.cancel
            ? await _subscriptionService.cancel(session)
            : await _subscriptionService.begin(session, level, price!);
        if (!_current(generation) || !await _reviewPayment(quote)) return;
        if (!_current(generation)) return;
        state = await _executePayment(session, quote, generation);
      }
      if (!_current(generation)) return;
      final message = switch (state) {
        'applied' => '付款或取消结果已核验',
        'expired' => '原办理申请已到期，请重新报价',
        'failed' => '付款未完成，请重新报价',
        'signing_cancelled' => '已取消本次签名',
        'withdrawn' => '已申请撤回，等待链上核对',
        _ => '正在核验链上结果',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } on Object catch (error) {
      if (_current(generation)) {
        final message = switch (error) {
          SquareApiException(errorCode: 'payment_revocation_required') =>
            '已付权益保留，后续扣款授权待撤销',
          SubscriptionException(:final message) => message,
          _ => '会员操作失败，请重试',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (_current(generation)) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<bool> _reviewPayment(MemberPaymentQuote quote) async {
    String amount(int fen) =>
        '${fen ~/ 100}.${(fen % 100).toString().padLeft(2, '0')} 元';
    final date = DateTime.fromMillisecondsSinceEpoch(quote.nextDue).toLocal();
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(quote.action == 'cancel' ? '确认取消续费' : '确认平台订阅'),
            content: Text(
              quote.action == 'cancel'
                  ? '终止后续自动扣款，已付权益持续到期。取消交易费由所选签名钱包承担。'
                  : '收款机构 ${quote.recipient}\n'
                        '本次支付 ${amount(quote.amount)}\n'
                        '以后每期 ${amount(quote.renewal)}\n'
                        '${quote.action == 'start' ? '预计续费日' : '下一扣款日'} ${date.toString().substring(0, 16)}\n'
                        '由该 CID 当前主钱包支付订阅费。所选签名钱包需有链上余额。'
                        '${quote.amount == 0 ? '\n本次变更的交易费由签名钱包承担。' : ''}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('返回'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('选择签名钱包'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<String> _executePayment(
    SquareSession session,
    MemberPaymentQuote quote,
    int generation,
  ) async {
    final sdk = context.read<CitizenSdk>();
    final resolver = MembershipHost.current.identity(context);
    final identity = await resolver?.resolve();
    final snapshot = identity?.snapshot;
    if (!_current(generation) ||
        identity == null ||
        snapshot?.binding == null ||
        snapshot?.cidNumber != session.cidNumber) {
      throw const SubscriptionException('当前 CID 钱包绑定尚未确认');
    }
    final wallet = await sdk.getWalletState().result;
    if (!_current(generation)) throw const SubscriptionException('当前身份已变化');
    final signer = await MembershipHost.current.signer(
      identity,
      wallet,
      context,
    );
    await session.validateCurrent();
    if (!_current(generation)) throw const SubscriptionException('当前身份已变化');
    final prepared = await sdk.prepareCitizenAppSubscription(
      genesisHash: quote.user.genesisHash,
      signer: signer.accountId,
      quote: quote.payload,
    );
    try {
      if (citizenAccountIdFromBytes(prepared.sourceAccountId) !=
          signer.accountId) {
        throw const SubscriptionException('公民付签名钱包不一致');
      }
      return await _subscriptionService.authorize(session, quote, () async {
        await session.validateCurrent();
        if (!_current(generation)) return false;
        final started = await sdk.executePreparedTransaction(
          prepared.preparationId,
        );
        final completed = await completeCitizenTransaction(
          started,
          requestResponse: (pending) async {
            if (!_current(generation)) return null;
            return showCitizenSdkQrResponse(
              context,
              request: pending.qrRequest,
              expiresAt: BigInt.from(
                pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
              ),
            );
          },
          consumeResponse: (id, receipt) async {
            await session.validateCurrent();
            if (!_current(generation))
              throw const SubscriptionException('当前身份已变化');
            return sdk.consumePreparedTransactionQrResponse(id, receipt);
          },
          cancelExecution: sdk.cancelPreparedTransactionExecution,
        );
        if (completed == null) return false;
        if (completed.resolution != CitizenTransactionResolution.finalizedSuccess) {
          throw const SubscriptionException('链上未确认本次交易成功，可核对原订单结果');
        }
        return true;
      });
    } finally {
      try {
        await sdk.cancelPreparedTransaction(prepared.preparationId);
      } on CitizenSdkException catch (error) {
        if (error.code != CitizenSdkErrorCode.invalidHandle &&
            error.code != CitizenSdkErrorCode.invalidState)
          rethrow;
      }
    }
  }

  /// 打开该档「会员详情页」（完整权益只读展示 + 订阅入口，订阅动作仍走本页 [_handleAction]）。 / Open the "member details page" (full rights and interests are read-only display + subscription entrance, and the subscription action is still on this page [_handleAction]).
  void _openDetail(
    String level,
    SquareMembershipPlan? plan,
    int? priceFen,
    SquareMembershipState state,
  ) {
    final generation = _generation;
    final action = _actionFor(state, level);
    final label = _canSubscribe ? _actionLabel(action) : _unavailableLabel;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MembershipDetailPage(
          memberLevel: level,
          plan: plan,
          usageState: state.memberLevel == level ? state.usageState : null,
          priceFen: priceFen,
          actionLabel: label,
          subscribeEnabled: _canSubscribe,
          onSubscribe: () {
            if (_current(generation)) _handleAction(level, action);
          },
        ),
      ),
    );
  }

  void _animateToPage(int target) {
    final clamped = target.clamp(0, (_cardCount - 1).clamp(0, 99)).toDouble();
    _snapAnim = Tween<double>(begin: _page, end: clamped).animate(
      CurvedAnimation(parent: _snapController, curve: Curves.easeOutCubic),
    );
    _snapController.forward(from: 0);
  }

  void _onDragUpdate(DragUpdateDetails details, double dragUnit) {
    setState(() {
      _page = (_page - details.primaryDelta! / dragUnit).clamp(
        0.0,
        (_cardCount - 1).toDouble(),
      );
    });
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final int target;
    if (velocity.abs() > 320) {
      target = velocity < 0 ? _page.ceil() : _page.floor();
    } else {
      target = _page.round();
    }
    _animateToPage(target);
  }

  @override
  Widget build(BuildContext context) {
    // 三张套餐卡始终显示；未注册入口放在标题栏，加载状态不替换卡片。 / Three package cards are always displayed; the unregistered entrance is placed in the title bar, and the loading status does not replace the card.
    // 展示只消费本机缓存，订阅按钮触发最新链上状态与价格校验。
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiMemberSubscription),
        centerTitle: true,
        actions: [
          if (_unregistered)
            Padding(
              padding: EdgeInsets.only(right: AppLayout.scaled(context, 4)),
              child: TextButton(
                onPressed: () async {
                  if (await MembershipHost.current.register(context) &&
                      mounted) {
                    await _load();
                  }
                },
                child: Text(Language.of(context).uiRegister),
              ),
            )
          else
            IconButton(
              tooltip: MaterialLocalizations.of(
                context,
              ).refreshIndicatorSemanticLabel,
              onPressed: _loading || _busy ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final state = _state;
    // 卡片身份来自固定三档；服务端缺档只让该档权益未知，不能删除卡片。 / The identity of the card comes from the fixed three files; the missing file on the server side only makes the rights and interests of the file unknown, and the card cannot be deleted.
    _cardCount = _tierOrder.length;
    final size = MediaQuery.of(context).size;
    final cardWidth = (size.width * 0.8).clamp(280.0, 360.0);
    final bandHeight = (size.height * 0.60).clamp(430.0, 540.0);
    final peek = cardWidth * 0.40;
    final frontIndex = _page.round().clamp(0, _tierOrder.length - 1);
    final activeColor = _tierColor(_tierOrder[frontIndex]);

    // 绘制顺序：离最上层越远越先画（在下层），当前卡最后画（压在最上层）。 / Drawing order: the farther away from the top layer, draw first (in the lower layer), and draw the current card at the end (press on the top layer).
    final drawOrder = List<int>.generate(_tierOrder.length, (i) => i)
      ..sort((a, b) => (b - _page).abs().compareTo((a - _page).abs()));

    return Column(
      children: [
        if (_loadFailure != null)
          _LoadFailureBanner(
            key: const ValueKey('membership-load-failure-banner'),
            message: _loadFailure!,
            onRetry: _load,
          ),
        if (state.cleanupAfter case final deadline?)
          ListTile(
            title: Text(Language.of(context).uiMemberStorageExcess),
            subtitle: Text(
              Language.of(context).uiPleaseReduceStorageUsage(
                (MaterialLocalizations.of(context).formatMediumDate(
                  DateTime.fromMillisecondsSinceEpoch(deadline),
                )).toString(),
                (MaterialLocalizations.of(context).formatTimeOfDay(
                  TimeOfDay.fromDateTime(
                    DateTime.fromMillisecondsSinceEpoch(deadline),
                  ),
                )).toString(),
              ),
            ),
          ),
        if (state.hasSubscriptionWindow) _ActiveMembershipBanner(state: state),
        if (_pending != null)
          TextButton(
            onPressed: _busy
                ? null
                : () => _handleAction(
                    '',
                    _SubscribeAction.cancel,
                    pendingOnly: true,
                  ),
            child: const Text('待办理 · 核对结果'),
          ),
        if (_pending?['state'] == 'pending')
          TextButton(
            onPressed: _busy ? null : () => _handleAction(
              '', _SubscribeAction.cancel, pendingOnly: true, withdraw: true,
            ),
            child: const Text('撤回待办理申请'),
          ),
        Expanded(
          child: GestureDetector(
            key: const ValueKey('membership-tier-stack-gesture'),
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (_) => _snapController.stop(),
            onHorizontalDragUpdate: (d) => _onDragUpdate(d, cardWidth),
            onHorizontalDragEnd: _onDragEnd,
            child: Center(
              child: SizedBox(
                height: bandHeight,
                width: double.infinity,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    for (final index in drawOrder)
                      _buildStackedCard(
                        index: index,
                        level: _tierOrder[index],
                        plan: state.planForLevel(_tierOrder[index]),
                        state: state,
                        priceFen: _prices[_tierOrder[index]]?.fen,
                        canSubscribe: _canSubscribe,
                        unavailableLabel: _unavailableLabel,
                        cardWidth: cardWidth,
                        cardHeight: bandHeight,
                        peek: peek,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _PageDots(
          count: _tierOrder.length,
          activeIndex: frontIndex,
          activeColor: activeColor,
        ),
        SizedBox(height: AppLayout.scaledValue(10)),
        Text(
          Language.of(context).uiSwipeLeftOrRight,
          style: TextStyle(
            color: AppTheme.textTertiary,
            fontSize: AppLayout.scaledValue(12),
          ),
        ),
        SizedBox(height: AppLayout.scaledValue(20)),
      ],
    );
  }

  Widget _buildStackedCard({
    required int index,
    required String level,
    required SquareMembershipPlan? plan,
    required SquareMembershipState state,
    required int? priceFen,
    required bool canSubscribe,
    required String unavailableLabel,
    required double cardWidth,
    required double cardHeight,
    required double peek,
  }) {
    final off = index - _page;
    final absOff = off.abs();
    final scale = (1.0 - 0.16 * absOff).clamp(0.68, 1.0);
    final opacity = (1.0 - 0.55 * absOff).clamp(0.0, 1.0);
    final isFront = absOff < 0.5;

    final visual = Transform.translate(
      offset: Offset(off * peek, 0),
      child: Transform.scale(
        scale: scale,
        child: Opacity(
          opacity: opacity,
          child: SizedBox(
            width: cardWidth,
            height: cardHeight,
            child: _MembershipTierCard(
              memberLevel: level,
              plan: plan,
              state: state,
              priceFen: priceFen,
              canSubscribe: canSubscribe,
              unavailableLabel: unavailableLabel,
              busy: _busy,
              onTapAction: () => _handleAction(level, _actionFor(state, level)),
              onViewDetail: () => _openDetail(level, plan, priceFen, state),
              elevated: isFront,
            ),
          ),
        ),
      ),
    );

    if (isFront) {
      // 当前卡在最上层，内部按钮可点。 / The current card is at the top, and the internal button can be clicked.
      return KeyedSubtree(
        key: const ValueKey('membership-front-card'),
        child: visual,
      );
    }
    // 下层候选卡：点击整卡切到最上层（拦掉内部按钮点击）。 / Lower candidate card: click the whole card to cut to the top layer (block the internal button and click).
    return IgnorePointer(
      ignoring: opacity < 0.05,
      child: GestureDetector(
        onTap: () => _animateToPage(index),
        child: IgnorePointer(child: visual),
      ),
    );
  }
}

/// 单张会员档卡（会员独立边界）：一张卡 = 一个订阅档（自由/民主/薪火）。档色顶带 + 大字档名 / Single membership file card (member independent boundary): one card = one subscription file (freedom/democracy/fire). File color top band + large file name
/// + 会员权益（完整聊天矩阵 / 公文 / 文章 / 视频）+ 公民币月价 + 订阅按钮。无任何身份字段。 / + Membership rights and interests (complete chat matrix / official document / article / video) + monthly price of citizen currency + subscription button. There is no identity field.
class _MembershipTierCard extends StatelessWidget {
  const _MembershipTierCard({
    required this.memberLevel,
    required this.plan,
    required this.state,
    required this.priceFen,
    required this.canSubscribe,
    required this.unavailableLabel,
    required this.busy,
    required this.onTapAction,
    required this.onViewDetail,
    this.elevated = true,
  });

  final String memberLevel;
  final SquareMembershipPlan? plan;
  final SquareMembershipState state;

  /// 服务端当前月价，单位为分。
  final int? priceFen;

  /// 是否已有可执行订阅动作的默认钱包账户会话。 / Whether there is already a default wallet account session that can perform subscription actions.
  final bool canSubscribe;

  final String unavailableLabel;

  /// 订阅 / 取消上链进行中：禁用按钮并显示进度圈。 / Subscription / Unchaining in progress: Disable the button and display the progress circle.
  final bool busy;

  final VoidCallback onTapAction;

  /// 点击「查看详细权益」进入该档会员详情页。 / Click "View Detailed Rights and Interests" to enter the member details page of this file.
  final VoidCallback onViewDetail;

  /// 是否在最上层（决定投影强度）。 / Whether it is at the top (determining the projection intensity).
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final level = memberLevel;
    final plan = this.plan;
    final benefits = membershipBenefits(level, plan);
    final tierColor = _tierColor(level);
    // 当前所购且有效的档：高亮边框 + 顶带「当前会员」标记。 / Currently purchased and valid files: highlight the border + the "current member" mark on the top.
    final isCurrentTier = state.active && state.memberLevel == level;
    final action = _actionFor(state, level);
    final actionLabel = canSubscribe ? _actionLabel(action) : unavailableLabel;

    return Container(
      key: ValueKey('membership-tier-card-$level'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(
          color: isCurrentTier ? tierColor : AppTheme.border,
          width: isCurrentTier ? 2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: elevated ? 0.22 : 0.08),
            blurRadius: AppLayout.scaledValue(elevated ? 24 : 8),
            offset: Offset(0, AppLayout.scaledValue(elevated ? 12 : 4)),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, level, tierColor, isCurrentTier, priceFen),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _MemberSectionLabel(
                            icon: Icons.workspace_premium_outlined,
                            text: '会员权益',
                            color: tierColor,
                          ),
                          SizedBox(height: AppLayout.scaled(context, 10)),
                          // 原七行顺序、图标和排版保持；只更新文案，完整权益见详情。 / The original seven-line order, icons and typesetting are maintained; only the copy is updated, and see details for complete rights and interests.
                          _ParamLine(
                            icon: Icons.chat_bubble_outline,
                            color: tierColor,
                            text: '聊天 文字/表情/贴纸/图片',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.mic_none_outlined,
                            color: tierColor,
                            text: '语音/视频消息 ${benefits.voice} · 语音/视频通话',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.attach_file_outlined,
                            color: tierColor,
                            text: '聊天附件 每个 ${benefits.file}',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.videocam_outlined,
                            color: tierColor,
                            text:
                                '视频 ${benefits.videoDuration} · ${benefits.videoQuality} · ${benefits.videoSize}',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.photo_outlined,
                            color: tierColor,
                            text:
                                '公文 ${benefits.documentText} · ${benefits.documentImages}图',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.article_outlined,
                            color: tierColor,
                            text:
                                '文章 ${benefits.articleBody} · ${benefits.articleImages}图 · ${benefits.articleVideos}视频',
                          ),
                          SizedBox(height: AppLayout.scaled(context, 8)),
                          _ParamLine(
                            icon: Icons.storage_outlined,
                            color: tierColor,
                            text: '广场存储 ${benefits.storage}',
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  // 查看详细权益：整行可点，进入该档会员详情页。 / View detailed rights and interests: Click the whole line to enter the member details page of this file.
                  InkWell(
                    onTap: onViewDetail,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: AppLayout.scaled(context, 8),
                      ),
                      child: Row(
                        children: [
                          Text(
                            Language.of(context).uiViewDetailedBenefits,
                            style: TextStyle(
                              color: tierColor,
                              fontSize: AppLayout.scaled(context, 13),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Icon(
                            Icons.chevron_right,
                            size: AppLayout.scaled(context, 18),
                            color: tierColor,
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 12)),
                  SizedBox(
                    width: double.infinity,
                    child: _SubscribeButton(
                      label: actionLabel,
                      color: tierColor,
                      busy: busy,
                      action: action,
                      enabled: canSubscribe,
                      onTap: onTapAction,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    String level,
    Color tierColor,
    bool isCurrentTier,
    int? priceFen,
  ) {
    const onTier = _tierForeground;
    final titleColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          Language.of(context).membershipSubscription,
          style: TextStyle(
            color: onTier.withValues(alpha: 0.82),
            fontSize: AppLayout.scaledValue(12),
            fontWeight: FontWeight.w500,
            letterSpacing: 0.4,
          ),
        ),
        SizedBox(height: AppLayout.scaledValue(4)),
        Row(
          key: ValueKey('membership-tier-title-$level'),
          mainAxisSize: MainAxisSize.min,
          children: [
            // 会员名称复用全 App 唯一八花瓣徽章；浅色底衬只解决同色头部上的对比度。 / The member name reuses the only eight-petal badge of the whole App; the light-colored lining only solves the contrast on the head of the same color.
            Container(
              width: AppLayout.scaledValue(26),
              height: AppLayout.scaledValue(26),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppTheme.surfaceCard.withValues(alpha: 0.92),
                shape: BoxShape.circle,
              ),
              child: MembershipHost.current.badge(
                key: ValueKey('membership-tier-badge-$level'),
                level: level,
                size: AppLayout.scaledValue(22),
                tooltip: plan?.displayName ?? membershipTitle(level),
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(8)),
            Text(
              plan?.displayName ?? membershipTitle(level),
              style: TextStyle(
                color: onTier,
                fontSize: AppLayout.scaledValue(22),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (isCurrentTier) ...[
          SizedBox(height: AppLayout.scaledValue(10)),
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(10),
              vertical: AppLayout.scaledValue(4),
            ),
            decoration: BoxDecoration(
              color: onTier.withAlpha(38),
              borderRadius: BorderRadius.circular(AppLayout.scaledValue(999)),
            ),
            child: Text(
              Language.of(context).currentMembership,
              style: TextStyle(
                color: onTier,
                fontSize: AppLayout.scaledValue(11),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
    final priceColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 标志只辅助识别，价格文本继续承担金额和无障碍语义。 / The logo only assists in identification, and the price text continues to bear the amount and barrier-free semantics.
            ExcludeSemantics(
              child: Image.asset(
                'packages/citizen_assets/logo/mark256.png',
                key: ValueKey('membership-price-gmb-mark-$level'),
                width: 18,
                height: 18,
                color: onTier,
                colorBlendMode: BlendMode.srcIn,
                filterQuality: FilterQuality.high,
              ),
            ),
            SizedBox(width: AppLayout.scaledValue(6)),
            Text(
              priceFen == null
                  ? '价格待发布'
                  : Language.of(context).yuan(formatFen(BigInt.from(priceFen))),
              style: TextStyle(
                color: onTier,
                fontSize: AppLayout.scaledValue(17),
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        Text(
          Language.of(context).month,
          style: TextStyle(
            color: onTier.withValues(alpha: 0.82),
            fontSize: AppLayout.scaledValue(11),
          ),
        ),
      ],
    );
    return Container(
      key: ValueKey('membership-colored-header-$level'),
      color: tierColor,
      // 宣传语下方只保留紧凑边距，避免彩色头部在白色内容区上方虚高。 / Only keep a compact margin under the slogan to avoid the color head being high above the white content area.
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              // 窄屏时价格独占下一行，避免通过缩小徽章或标题牺牲可读性。 / When the screen is narrow, the price is exclusive to the next line, avoiding sacrificing readability by reducing the badge or title.
              if (constraints.maxWidth < 270) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    titleColumn,
                    SizedBox(height: AppLayout.scaledValue(8)),
                    Align(alignment: Alignment.centerRight, child: priceColumn),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: titleColumn),
                  SizedBox(width: AppLayout.scaledValue(12)),
                  // 常规宽度价格保持右上角；宣传语在下方独占全宽。 / The regular width price is kept in the upper right corner; the slogan is exclusive to the full width at the bottom.
                  priceColumn,
                ],
              );
            },
          ),
          SizedBox(height: AppLayout.scaledValue(6)),
          _buildCenteredMotto(level, onTier),
        ],
      ),
    );
  }

  /// 宣传语中的 ASCII 句点不能继续跟随字体基线落在文字底部。 / The ASCII period in the propaganda language cannot continue to follow the font baseline and fall at the bottom of the text.
  ///
  /// 原文中的句点供无障碍朗读，视觉层使用独立居中的圆点。
  /// 在固定行盒中精确上下、左右居中。长宣传语只整体缩小，不换行、不改变头部高度。 / In the fixed row box, it is precisely up and down, left and right in the middle. The long propaganda language only shrinks as a whole, does not change the line and does not change the height of the head.
  Widget _buildCenteredMotto(String level, Color onTier) {
    final motto = _membershipMotto(level);
    final segments = motto.split('.');
    final textStyle = TextStyle(
      color: onTier.withValues(alpha: 0.86),
      fontSize: AppLayout.scaledValue(11),
      fontWeight: FontWeight.w500,
      height: 1,
    );
    return Semantics(
      label: motto,
      child: ExcludeSemantics(
        child: SizedBox(
          key: ValueKey('membership-motto-$level'),
          width: double.infinity,
          height: AppLayout.scaledValue(14),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.center,
            child: Row(
              key: ValueKey('membership-motto-content-$level'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var index = 0; index < segments.length; index++) ...[
                  Text(segments[index], maxLines: 1, style: textStyle),
                  if (index < segments.length - 1)
                    SizedBox(
                      key: ValueKey('membership-motto-dot-$level-$index'),
                      width: AppLayout.scaledValue(11),
                      height: AppLayout.scaledValue(14),
                      child: Center(
                        child: Container(
                          key: ValueKey(
                            'membership-motto-dot-shape-$level-$index',
                          ),
                          width: AppLayout.scaledValue(3),
                          height: AppLayout.scaledValue(3),
                          decoration: BoxDecoration(
                            color: onTier.withValues(alpha: 0.86),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 同一业务操作只签一次：新订阅、取消当前订阅、换到另一档分别提交一笔链上交易。 / The same business operation can only be signed once: new subscription, cancel the current subscription, and change to another file to submit an on-chain transaction respectively.
enum _SubscribeAction { subscribe, change, cancel }

_SubscribeAction _actionFor(SquareMembershipState state, String level) {
  if (state.subState == 'active') {
    return state.memberLevel == level
        ? _SubscribeAction.cancel
        : _SubscribeAction.change;
  }
  if (state.subState == 'cancelled' && state.memberLevel != level) {
    return _SubscribeAction.change;
  }
  return _SubscribeAction.subscribe;
}

String _actionLabel(_SubscribeAction action) => switch (action) {
  _SubscribeAction.subscribe => '订阅',
  _SubscribeAction.change => '更换为此档',
  _SubscribeAction.cancel => '取消订阅',
};

class _SubscribeButton extends StatelessWidget {
  const _SubscribeButton({
    required this.label,
    required this.color,
    required this.busy,
    required this.action,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool busy;

  final _SubscribeAction action;

  /// 链上价格未就绪时禁止发起订阅；取消既有订阅不依赖当前价格。 / It is forbidden to initiate subscriptions when the on-chain price is not ready; canceling existing subscriptions does not depend on the current price.
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: busy || !enabled ? null : onTap,
      icon: busy
          ? SizedBox(
              width: AppLayout.scaled(context, 16),
              height: AppLayout.scaled(context, 16),
              child: const CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : Icon(switch (action) {
              _SubscribeAction.subscribe => Icons.workspace_premium_outlined,
              _SubscribeAction.change => Icons.swap_horiz,
              _SubscribeAction.cancel => Icons.cancel_outlined,
            }, size: AppLayout.scaled(context, 16)),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: _tierForeground,
        minimumSize: Size.fromHeight(AppLayout.scaled(context, 46)),
        textStyle: TextStyle(
          fontSize: AppLayout.scaled(context, 14),
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 卡内分区小标题（会员权益）。 / Subtitle of the subdivision in the card (membership rights and interests).
class _MemberSectionLabel extends StatelessWidget {
  const _MemberSectionLabel({
    required this.icon,
    required this.text,
    required this.color,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: AppLayout.scaled(context, 15), color: color),
        SizedBox(width: AppLayout.scaled(context, 6)),
        Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: AppLayout.scaled(context, 12),
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }
}

class _ParamLine extends StatelessWidget {
  const _ParamLine({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: AppLayout.scaled(context, 16), color: color),
        ),
        SizedBox(width: AppLayout.scaled(context, 8)),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: AppLayout.scaled(context, 13),
              height: 1.5,
            ),
          ),
        ),
      ],
    );
  }
}

class _PageDots extends StatelessWidget {
  const _PageDots({
    required this.count,
    required this.activeIndex,
    required this.activeColor,
  });

  final int count;
  final int activeIndex;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(count, (index) {
        final active = index == activeIndex;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          margin: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 3),
          ),
          width: AppLayout.scaledValue(active ? 18 : 6),
          height: AppLayout.scaled(context, 6),
          decoration: BoxDecoration(
            color: active ? activeColor : AppTheme.border,
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(999)),
          ),
        );
      }),
    );
  }
}

/// 订阅起止横幅（会员独立边界）：展示当前有效会员的档位、续费态与订阅起止日期。 / Subscription start and end banner (member independent boundary): shows the gear, renewal status and subscription start and end date of the current valid members.
/// 会员操作（订阅 / 取消）已在 App 内卡片按钮完成，横幅只读展示。 / The membership operation (subscription / cancellation) has been completed on the in-app card button, and the banner is read-only.
/// 首载失败横幅:与 [_ActiveMembershipBanner] 同款卡式,不遮挡三张静态卡。 / The first failure banner: the same card as [_ActiveMembershipBanner], without covering three static cards.
class _LoadFailureBanner extends StatelessWidget {
  const _LoadFailureBanner({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: AppTheme.bannerDecoration(AppTheme.warning),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            size: AppLayout.scaled(context, 18),
            color: AppTheme.warning,
          ),
          SizedBox(width: AppLayout.scaled(context, 8)),
          Expanded(
            child: Text(
              identityCidUiText(message),
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 13),
                color: AppTheme.textSecondary,
              ),
            ),
          ),
          TextButton(
            onPressed: onRetry,
            child: Text(Language.of(context).retry),
          ),
        ],
      ),
    );
  }
}

class _ActiveMembershipBanner extends StatelessWidget {
  const _ActiveMembershipBanner({required this.state});

  final SquareMembershipState state;

  @override
  Widget build(BuildContext context) {
    final plan = state.planForLevel(state.memberLevel);
    // 已知链上档位直接展示固定名称，不等待资源授权的套餐资料。 / It is known that the gear on the chain directly displays the fixed name without waiting for the package information authorized by resources.
    final name =
        plan?.displayName ??
        (_tierOrder.contains(state.memberLevel)
            ? membershipTitle(state.memberLevel!)
            : '会员');
    // 用户订阅授权未取消时，runtime 按链上真实公历到期时间自动扣款。 / When the user's subscription authorization is not canceled, the runtime will be automatically deducted according to the real Gregorian expiration time on the chain.
    final route = switch (state.subState) {
      'cancelled' => '已取消 · 到期终止',
      'terminated' => '扣款失败 · 订阅已终止',
      'suspended' => '已挂起 · 待重新签名或充值',
      'issuerPaused' => '创作者暂停 · 恢复后自动续',
      _ => '链上到期自动续费',
    };
    final window =
        '订阅 ${_formatYmd(state.chargeAt)} ~ ${_formatYmd(state.paidUntil)}';
    final color = membershipTierColor(state.memberLevel) ?? AppTheme.info;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
      decoration: AppTheme.bannerDecoration(color),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.event_available,
            size: AppLayout.scaled(context, 18),
            color: color,
          ),
          SizedBox(width: AppLayout.scaled(context, 8)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$name · $route',
                  style: TextStyle(
                    color: color,
                    fontSize: AppLayout.scaled(context, 12),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 2)),
                Text(
                  window,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: AppLayout.scaled(context, 12),
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 毫秒时间戳格式化为本地 YYYY-MM-DD。 / The millisecond timestamp is formatted as local YYYY-MM-DD.
String _formatYmd(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  final mm = d.month.toString().padLeft(2, '0');
  final dd = d.day.toString().padLeft(2, '0');
  return '${d.year}-$mm-$dd';
}

// 缺少真实快照只表示未知；三档UI不生成套餐额度或本地授权。 / The lack of real snapshots only means unknown; the third UI does not generate package quota or local authorization.
const SquareMembershipState _emptyMembershipState = SquareMembershipState(
  active: false,
  paidUntil: 0,
);
Color _tierColor(String level) =>
    membershipTierColor(level) ?? AppTheme.primary;

/// 会员宣传语是稳定的本地 UI 文案，不进入会员套餐 DTO 或订阅契约。 / The member's slogan is a stable local UI copy, and does not enter the membership package DTO or subscription contract.
String _membershipMotto(String level) => switch (level) {
  'freedom' => '生命诚可贵.爱情价更高.若为自由故.两者皆可抛',
  'democracy' => '民主不是万能的.没有民主是万万不能的',
  'spark' => '自由民主.薪火相传',
  _ => '',
};

/// 会员档在固定档序中的下标；未知/无订阅归 0（自由）。 / The subscript of the membership file in the fixed file order; unknown/no subscription returns to 0 (free).
int _tierIndexOfLevel(String? level) {
  final index = _tierOrder.indexOf(level ?? '');
  return index < 0 ? 0 : index;
}

// 展示会员各档完整权益说明，并消费已确认套餐事实。 / Display the complete description of the rights and interests of each member, and confirm the facts of the package for consumption.

/// 会员详情页：展开某一档（自由/民主/薪火）的**完整权益**（聊天 / 公文 / 文章 / 视频 / 用量额度）。 / Member details page: Expand the **complete rights and interests** of a file (freedom/democracy/salary fire) (chat / official document / article / video / usage quota).
///
/// 完整权益复用会员卡的展示文案；真实套餐优先，缺少套餐也保留已确认的三档介绍。 / The display copy of the complete rights and interests reuse of the membership card; the real package will be given priority, and the confirmed three-file introduction will also be retained if the package is missing.
/// 展示文案不构造套餐、价格、当前已用量或订阅资格。 / The display copy does not construct the package, price, current usage or subscription qualification.
/// 订阅动作不在本页实现：点击底部按钮返回会员页并触发原订阅流程（[onSubscribe]）， / The subscription action is not implemented on this page: click the bottom button to return to the membership page and trigger the original subscription process ([onSubscribe]),
/// 避免把签名/上链逻辑复制到详情页。 / Avoid copying the signature/chain logic to the detail page.
class MembershipDetailPage extends StatelessWidget {
  const MembershipDetailPage({
    super.key,
    required this.memberLevel,
    required this.plan,
    required this.priceFen,
    required this.actionLabel,
    required this.subscribeEnabled,
    required this.onSubscribe,
    this.usageState,
  });

  final String memberLevel;
  final SquareMembershipPlan? plan;
  final SquareMembershipUsageState? usageState;

  /// 会员详情的展示月价，单位为分。
  final int? priceFen;
  final String actionLabel;
  final bool subscribeEnabled;
  final VoidCallback onSubscribe;

  @override
  Widget build(BuildContext context) {
    final level = memberLevel;
    final plan = this.plan;
    final benefits = membershipBenefits(level, plan);
    final tierColor = _tierColor(level);
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiMemberDetails),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          _header(context, level, tierColor),
          SizedBox(height: AppLayout.scaled(context, 16)),
          _section(tierColor, Icons.chat_bubble_outline, '聊天', [
            _row('消息', '文字、表情、贴纸、图片'),
            _row('语音消息', '最长 ${benefits.voice}'),
            _row('视频消息', '最长 ${benefits.videoMessage}'),
            _row('单个附件', '最大 ${benefits.file}'),
            _row('语音通话', benefits.voiceCall),
            _row('视频通话', benefits.videoCall),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.description_outlined, '公文', [
            _row('文字', '最多 ${benefits.documentText}'),
            _row(
              '图片',
              '${benefits.documentImages} · 最长边 ${benefits.imageDimension}',
            ),
            _row('单图片体积', '最大 ${benefits.imageSize}'),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.videocam_outlined, '视频', [
            _row('配文', '最多 ${benefits.videoText}'),
            _row(
              '视频',
              '1 个 · ${benefits.videoDuration} · ${benefits.videoQuality}',
            ),
            _row('单视频体积', '最大 ${benefits.videoSize}'),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.article_outlined, '文章', [
            _row('正文', '最多 ${benefits.articleBody}'),
            _row(
              '配图',
              '${benefits.articleImages}（含首图）· 最长边 ${benefits.imageDimension}',
            ),
            _row('视频', '最多 ${benefits.articleVideos}'),
            _row('标题', benefits.articleTitle),
            _row('首图', '必须有，计入配图数量'),
            _row('图片与视频规格', '与本档公文图片、发布视频相同'),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.storage_outlined, '用量额度', [
            _row('广场存储空间', benefits.storage),
            _row('聊天附件存储', benefits.attachments),
            _row('重置规则', '存储空间不随每日或订阅周期重置'),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.today_outlined, '每日会员额度', [
            _row('媒体访问', benefits.mediaRequests),
            _row('媒体下载流量', benefits.downloads),
            _row('聊天附件上传流量', benefits.uploads),
            _row('附件新建额度', benefits.begins),
            _row('重置规则', '同一身份CID号跨设备累计，UTC 零点重置'),
          ]),
          SizedBox(height: AppLayout.scaled(context, 12)),
          _section(tierColor, Icons.info_outline, '计量说明', [
            _row('容量单位', 'KiB／MiB／GiB／TiB，逐级 1024'),
            _row('单个聊天附件', '按明文大小计算'),
            _row('附件上传与存储', '按密文大小计算'),
          ]),
          if (usageState case final usage?) ...[
            SizedBox(height: AppLayout.scaled(context, 12)),
            _section(tierColor, Icons.data_usage_outlined, '服务端用量快照', [
              _row('已用存储', _meterValue('delivery_bytes', usage.usedBytes)),
              _row(
                '上传预留存储',
                _meterValue('delivery_bytes', usage.reservedBytes),
              ),
              _row(
                '服务端采样时间',
                usage.observedAt > 0
                    ? DateTime.fromMillisecondsSinceEpoch(
                        usage.observedAt,
                        isUtc: true,
                      ).toIso8601String()
                    : '未知',
              ),
              if (usage.attachment case final stock?) ...[
                if (stock['status'] == 'available') ...[
                  _row(
                    '聊天附件存储',
                    _meterValue('delivery_bytes', stock['bytes'] as int),
                  ),
                ] else
                  _row('聊天附件存量', '暂不可用'),
              ],
              _row(
                '统计日（UTC）',
                DateTime.fromMillisecondsSinceEpoch(
                  usage.dayStart,
                  isUtc: true,
                ).toIso8601String().substring(0, 10),
              ),
              for (final entry in usage.daily.entries.where(
                (entry) => _dailyDisplay.containsKey(entry.key),
              ))
                _row(
                  _dailyDisplay[entry.key]!,
                  _meterValue(entry.key, entry.value),
                ),
            ]),
          ],
          SizedBox(height: AppLayout.scaled(context, 20)),
          _subscribeButton(context, tierColor),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, String level, Color tierColor) {
    const onTier = _tierForeground;
    return Container(
      key: ValueKey('membership-detail-header-$level'),
      padding: EdgeInsets.all(AppLayout.scaledValue(16)),
      decoration: BoxDecoration(
        color: tierColor,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(14)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  Language.of(context).membershipSubscription,
                  style: TextStyle(
                    color: onTier.withValues(alpha: 0.82),
                    fontSize: AppLayout.scaledValue(12),
                  ),
                ),
                SizedBox(height: AppLayout.scaledValue(4)),
                Text(
                  plan?.displayName ?? membershipTitle(level),
                  style: TextStyle(
                    color: onTier,
                    fontSize: AppLayout.scaledValue(24),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 标志只辅助识别，价格文本继续承担金额和无障碍语义。 / The logo only assists in identification, and the price text continues to bear the amount and barrier-free semantics.
                  ExcludeSemantics(
                    child: Image.asset(
                      'packages/citizen_assets/logo/mark256.png',
                      key: ValueKey('membership-detail-price-gmb-mark-$level'),
                      width: 18,
                      height: 18,
                      color: onTier,
                      colorBlendMode: BlendMode.srcIn,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                  SizedBox(width: AppLayout.scaledValue(6)),
                  Text(
                    priceFen == null
                        ? '—'
                        : Language.of(
                            context,
                          ).yuan(formatFen(BigInt.from(priceFen!))),
                    style: TextStyle(
                      color: onTier,
                      fontSize: AppLayout.scaledValue(18),
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              if (priceFen != null)
                Text(
                  Language.of(context).month,
                  style: TextStyle(
                    color: onTier.withValues(alpha: 0.82),
                    fontSize: AppLayout.scaledValue(11),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _section(
    Color tierColor,
    IconData icon,
    String title,
    List<Widget> rows,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(14)),
        border: Border.all(color: AppTheme.border),
      ),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(6)),
            child: Row(
              children: [
                Icon(icon, size: AppLayout.scaledValue(16), color: tierColor),
                SizedBox(width: AppLayout.scaledValue(6)),
                Text(
                  title,
                  style: TextStyle(
                    color: tierColor,
                    fontSize: AppLayout.scaledValue(13),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          for (final row in rows) ...[
            const Divider(height: 1, color: AppTheme.border),
            row,
          ],
        ],
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: AppLayout.scaledValue(9)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: AppLayout.scaledValue(14),
            ),
          ),
          SizedBox(width: AppLayout.scaledValue(12)),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: AppLayout.scaledValue(14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _subscribeButton(BuildContext context, Color tierColor) {
    return Material(
      color: subscribeEnabled ? tierColor : AppTheme.border,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        onTap: subscribeEnabled && plan != null
            ? () {
                // 订阅流程在会员页：先返回,再触发原 _handleAction。 / The subscription process is on the membership page: return first, and then trigger the original _handleAction.
                Navigator.of(context).pop();
                onSubscribe();
              }
            : null,
        child: Padding(
          padding: EdgeInsets.symmetric(
            vertical: AppLayout.scaled(context, 14),
          ),
          child: Center(
            child: Text(
              // 价格已经在详情头部单独展示；按钮只表达动作或不可用原因，避免把 / The price has been displayed separately in the header of the details; the button only expresses the action or the reason why it is not available, avoid
              // “服务不可用/添加钱包”等状态与金额拼成一句错误文案。 / The status of "service is not available/add wallet" and the amount are put together into a wrong copy.
              actionLabel,
              style: TextStyle(
                color: subscribeEnabled
                    ? _tierForeground
                    : AppTheme.textTertiary,
                fontSize: AppLayout.scaled(context, 15),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 卡片摘要和完整详情共用的纯展示文本，不能传给额度预检或订阅授权。 / The pure display text shared by the card summary and complete details cannot be transmitted to the quota pre-inspection or subscription authorization.
typedef MembershipBenefits = ({
  String voice,
  String videoMessage,
  String voiceCall,
  String videoCall,
  String file,
  String documentText,
  String documentImages,
  String imageDimension,
  String imageSize,
  String videoText,
  String videoDuration,
  String videoQuality,
  String videoSize,
  String articleBody,
  String articleTitle,
  String articleImages,
  String articleVideos,
  String storage,
  String attachments,
  String mediaRequests,
  String downloads,
  String uploads,
  String begins,
});

/// 无套餐时使用用户确认的最新三档介绍；真实套餐或缓存到达后按原值展示。 / When there is no package, use the latest three-file introduction confirmed by the user; after the real package or cache arrives, it will be displayed according to the original value.
/// 这里只生成文案，不构造 SquareMembershipPlan，也不填充价格、用量或资格。 / Only copywriting is generated here, SquareMembershipPlan is not constructed, and the price, usage or qualification are not filled in.
MembershipBenefits membershipBenefits(
  String level,
  SquareMembershipPlan? plan,
) {
  final copy = switch (level) {
    'freedom' => (
      file: '10 MiB',
      imageDimension: '1280px',
      imageSize: '400 KiB',
      videoDuration: '3 分钟',
      videoQuality: '480p',
      videoSize: '12 MiB',
      articleImages: 20,
      articleVideos: 1,
      storage: '256 GiB',
      mediaRequests: 5000,
      downloads: '1 GiB',
      uploads: '512 MiB',
      begins: 128,
    ),
    'democracy' => (
      file: '100 MiB',
      imageDimension: '1600px',
      imageSize: '800 KiB',
      videoDuration: '30 分钟',
      videoQuality: '720p',
      videoSize: '200 MiB',
      articleImages: 50,
      articleVideos: 3,
      storage: '1 TiB',
      mediaRequests: 15000,
      downloads: '5 GiB',
      uploads: '2 GiB',
      begins: 256,
    ),
    'spark' => (
      file: '5 GiB',
      imageDimension: '1920px',
      imageSize: '1200 KiB',
      videoDuration: '3 小时',
      videoQuality: '1080p',
      videoSize: '1800 MiB',
      articleImages: 100,
      articleVideos: 10,
      storage: '10 TiB',
      mediaRequests: 50000,
      downloads: '50 GiB',
      uploads: '10 GiB',
      begins: 1024,
    ),
    _ => throw ArgumentError.value(level, 'level', '会员档位未知'),
  };
  String daily(String metric, String description) {
    if (plan == null) return description;
    final value = plan.dailyLimits[metric];
    return value == null ? '待获取' : _meterValue(metric, value);
  }

  final attachmentBytes = plan?.resources['attachment_bytes'];
  return (
    voice: plan?.chatVoiceLabel ?? '3 分钟',
    videoMessage: plan?.chatVideoLabel ?? '3 分钟',
    voiceCall: plan == null || plan.chat.voiceCallEnabled ? '支持' : '不支持',
    videoCall: plan == null || plan.chat.videoCallEnabled ? '支持' : '不支持',
    file: plan?.fileSizeLabel ?? copy.file,
    documentText: '${plan?.document.textMaxChars ?? 300} 字',
    documentImages: '${plan?.document.maxImages ?? 9} 张',
    imageDimension: plan?.documentImageLabel ?? copy.imageDimension,
    imageSize: plan?.imageBytesLabel ?? copy.imageSize,
    videoText: '${plan?.video.textMaxChars ?? 300} 字',
    videoDuration: plan?.videoDurationLabel ?? copy.videoDuration,
    videoQuality: plan?.videoQualityLabel ?? copy.videoQuality,
    videoSize: plan?.videoBytesLabel ?? copy.videoSize,
    articleBody: _wan(plan?.article.bodyMaxChars ?? 30000),
    articleTitle:
        '${plan?.article.titleMinChars ?? 10}–${plan?.article.titleMaxChars ?? 50} 字',
    articleImages: '${plan?.article.maxImages ?? copy.articleImages} 张',
    articleVideos: '${plan?.article.maxVideos ?? copy.articleVideos} 个',
    storage: plan?.storageSizeLabel ?? copy.storage,
    attachments: attachmentBytes == null
        ? '待获取'
        : SquareMembershipPlan.formatBytes(attachmentBytes),
    mediaRequests: daily(
      'media_requests',
      '${_thousands(copy.mediaRequests)} 次',
    ),
    downloads: daily('delivery_bytes', copy.downloads),
    uploads: daily('upload_bytes', copy.uploads),
    begins: daily('attachment_begins', '${_thousands(copy.begins)} 次'),
  );
}

// 指标名称和单位只用于当前真实已用量的展示，不参与权益文案或授权。 / The indicator name and unit are only used for the display of the current real usage, and do not participate in rights copywriting or authorization.
// 界面只展示用户能直接理解的媒体请求与流量；完整计数仍保留在同一服务端快照中。 / The interface only shows the media requests and traffic that users can directly understand; the complete count is still kept in the same server snapshot.
const _dailyDisplay = {
  'media_requests': '媒体读取请求',
  'upload_bytes': '聊天附件上传总大小',
  'delivery_bytes': '媒体下发总大小',
  'attachment_begins': '新建聊天附件次数',
};
String _meterValue(String metric, int value) => metric.endsWith('_bytes')
    ? SquareMembershipPlan.formatBytes(value)
    : '${_thousands(value)} 次';

/// 整数千分号：5000 → "5,000"。 / Integer thousands separators: 5000 becomes "5,000".
String _thousands(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

/// 字数「万」简写：30000 → "3 万字"；非整万回退千分号原值。 / Abbreviate character counts in units of 10,000: 30000 becomes 3 such units; other values retain the full count with thousands separators.
String _wan(int chars) => chars >= 10000 && chars % 10000 == 0
    ? '${chars ~/ 10000} 万字'
    : '${_thousands(chars)} 字';

/// 固定档名仅用于展示，不包含价格、用量或授权信息。 / The fixed file name is for display only and does not include price, usage or authorization information.
String membershipTitle(String level) =>
    membershipTierName(level) ??
    (throw ArgumentError.value(level, 'level', '会员档位未知'));

String? membershipTierName(String? level) => switch (level) {
  'freedom' => '自由会员',
  'democracy' => '民主会员',
  'spark' => '薪火会员',
  _ => null,
};

Color? membershipTierColor(String? level) => switch (level) {
  'freedom' => AppTheme.primary,
  'democracy' => AppTheme.identityVoting,
  'spark' => AppTheme.identityCandidate,
  _ => null,
};

enum AvatarMemberStatus { active, inactive, unknown }

final class AvatarMemberLevel {
  const AvatarMemberLevel(this.status, this.level, this.validForMs);

  final AvatarMemberStatus status;
  final String? level;
  final int validForMs;

  factory AvatarMemberLevel._decode(Map<String, dynamic> row) {
    final level = row['level'];
    final ttl = row['valid_for_ms'];
    final raw = row['status'];
    final status = AvatarMemberStatus.values.asNameMap()[raw];
    if (status == null ||
        ttl is! int ||
        ttl < 0 ||
        ttl > 15000 ||
        status == AvatarMemberStatus.unknown && ttl != 0 ||
        status != AvatarMemberStatus.unknown && ttl == 0 ||
        status == AvatarMemberStatus.active && !_tierOrder.contains(level) ||
        status != AvatarMemberStatus.active && level != null) {
      throw const FormatException('头像档位或有效期无效');
    }
    return AvatarMemberLevel(status, level as String?, ttl);
  }
}

typedef _AvatarSample = ({AvatarMemberLevel fact, int expires});
typedef _AvatarTarget = ({ServiceUserIdentity? key, int expires});

/// 短期展示缓存；旧会话和过期颜色都不能参与后续展示。
final class AvatarMemberLevels extends ChangeNotifier {
  AvatarMemberLevels({SquareApiClient Function()? client})
    : _client = client ?? SquareApiClient.new;

  final SquareApiClient Function() _client;
  final _clock = Stopwatch()..start();
  final _facts = <ServiceUserIdentity, _AvatarSample>{};
  final _cardKeys = <String, _AvatarTarget>{};
  final _pending = <ServiceUserIdentity>{};
  final _unresolved = <String>{};
  SquareSession? _viewer;
  Timer? _expiry;
  bool _working = false;
  int _generation = 0;

  void invalidate(String accountId) {
    if (_viewer?.accountId != accountId) return;
    _reset(null);
    scheduleMicrotask(notifyListeners);
  }

  void _reset(SquareSession? viewer) {
    _generation++;
    _viewer = viewer;
    _facts.clear();
    _cardKeys.clear();
    _pending.clear();
    _unresolved.clear();
    _expiry?.cancel();
    _working = false;
  }

  AvatarMemberLevel? view(
    SquareSession viewer, {
    ServiceUserIdentity? target,
    String? scopedCid,
  }) {
    if (!viewer.isUsable) return null;
    final current = _viewer;
    if (current == null || !MembershipAccess._sameSession(current, viewer)) {
      _reset(viewer);
    }
    final now = _clock.elapsedMilliseconds;
    if (target == null && scopedCid != null) {
      final candidate = ServiceUserIdentity(
        cidNumber: scopedCid,
        chainId: viewer.userIdentity.chainId,
        genesisHash: viewer.userIdentity.genesisHash,
      );
      if (!candidate.isValid) return null;
      final row = _cardKeys[scopedCid];
      if (row == null || row.expires <= now) {
        if (_unresolved.length < 128) _unresolved.add(scopedCid);
        _kick();
        return null;
      }
      target = row.key;
    }
    if (target == null || !target.isValid) return null;
    final fact = _facts[target];
    if (fact != null && fact.expires > now) return fact.fact;
    if (_pending.length < 128) _pending.add(target);
    _kick();
    return null;
  }

  void _kick() {
    final viewer = _viewer;
    if (_working || viewer == null || (_pending.isEmpty && _unresolved.isEmpty))
      return;
    _working = true;
    final generation = _generation;
    scheduleMicrotask(() => unawaited(_load(viewer, generation)));
  }

  Future<void> _load(SquareSession viewer, int generation) async {
    if (generation != _generation) return;
    final keys = _pending.take(32).toSet();
    final unresolved = _unresolved.take(8).toSet();
    final client = _client();
    try {
      // 仅持有裸 CID 的调用必须先取得当前服务确认过的目标身份。
      await Future.wait(
        unresolved.map((cid) async {
          ServiceUserIdentity? target;
          try {
            final card = await client.fetchUserCard(
              cidNumber: cid,
              session: viewer,
            );
            target = card.userIdentity;
          } on Object {
            // 查不到目标时维持未知。
          }
          if (generation == _generation) {
            _cardKeys[cid] = (
              key: target,
              expires:
                  _clock.elapsedMilliseconds + (target == null ? 15000 : 60000),
            );
            if (target != null) _pending.add(target);
          }
        }),
      );
      if (generation != _generation) return;
      final began = _clock.elapsedMilliseconds;
      if (keys.isNotEmpty) {
        final levels = await client.fetchAvatarMemberLevels(viewer, keys);
        if (generation != _generation) return;
        final now = _clock.elapsedMilliseconds;
        for (final entry in levels.entries) {
          final fact = entry.value;
          final expiry = began + fact.validForMs;
          _facts[entry.key] =
              fact.status == AvatarMemberStatus.unknown || expiry <= now
              ? (
                  fact: const AvatarMemberLevel(
                    AvatarMemberStatus.unknown,
                    null,
                    0,
                  ),
                  expires: now + 15000,
                )
              : (fact: fact, expires: expiry);
        }
      }
    } on Object {
      if (generation == _generation) {
        final retryAt = _clock.elapsedMilliseconds + 15000;
        for (final target in keys) {
          _facts[target] = (
            fact: const AvatarMemberLevel(AvatarMemberStatus.unknown, null, 0),
            expires: retryAt,
          );
        }
      }
    } finally {
      client.close();
      if (generation == _generation) {
        _pending.removeAll(keys);
        _unresolved.removeAll(unresolved);
        while (_facts.length > 512) {
          _facts.remove(_facts.keys.first);
        }
        while (_cardKeys.length > 512) {
          _cardKeys.remove(_cardKeys.keys.first);
        }
        _working = false;
        _scheduleExpiry();
        notifyListeners();
        _kick();
      }
    }
  }

  void _scheduleExpiry() {
    _expiry?.cancel();
    final now = _clock.elapsedMilliseconds;
    final upcoming = [
      for (final value in _facts.values) value.expires,
      for (final value in _cardKeys.values) value.expires,
    ].where((deadline) => deadline > now);
    if (upcoming.isEmpty) return;
    final next = upcoming.reduce(min);
    _expiry = Timer(Duration(milliseconds: next - now), () {
      final now = _clock.elapsedMilliseconds;
      _facts.removeWhere((_, value) => value.expires <= now);
      _cardKeys.removeWhere((_, value) => value.expires <= now);
      _scheduleExpiry();
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _reset(null);
    super.dispose();
  }
}
