part of 'user.dart';

// 管理公开资料、媒体缓存与资料页交互。 / Own public profile data, media caches, and profile page interactions.

// 定义公开用户资料、关系条目及资料图片键解析模型。 / Define the analysis model of public user information, relationship entries and data picture keys.

/// 用户主页公开资料模型（对应 Worker `UserProfileResponse`）。 / User homepage public information model (corresponding to Worker `UserProfileResponse`).
///
/// App 侧只读展示，写入走 `PUT /api/citizenserve/user/profile`。 / The app side is read-only display, and write to `PUT /api/citizenserve/user/profile`.
class CitizenProfile {
  static final _asset = RegExp(
    r'^i/([A-Za-z0-9][A-Za-z0-9-]{0,31})/(avatar|banner)/([a-f0-9]{64})$',
  );

  /// 解析服务端交付的唯一资料图片键。 / Analyze the unique data picture key delivered by the server.
  static ({String cid, String kind, String hash})? parseAssetKey(String key) {
    final match = _asset.firstMatch(key);
    if (match == null || match.end != key.length) return null;
    return (cid: match[1]!, kind: match[2]!, hash: match[3]!);
  }

  const CitizenProfile({
    required this.accountId,
    required this.displayName,
    required this.profileBio,
    required this.avatarKey,
    required this.bannerKey,
    required this.cidNumber,
    this.userIdentity,
    required this.isCertified,
    required this.cidLevel,
    required this.memberLevel,
    required this.membergateActive,
    required this.following,
    required this.followers,
    required this.mutualFollowing,
    required this.posts,
    required this.campaigns,
    required this.videos,
    required this.articles,
    required this.isFollowing,
    required this.isFollowedBy,
    required this.isNotifying,
    required this.profileAt,
  });

  final String accountId;
  final String displayName;
  final String profileBio;
  final String? avatarKey;
  final String? bannerKey;
  final String? cidNumber;
  final ServiceUserIdentity? userIdentity;
  final bool isCertified;

  /// 链上身份档位：visitor 未认证 / voting 认证投票公民 / candidate 认证竞选公民。 / On-chain identity file: visitor uncertified / voting certified voting citizen / candidate certified campaign citizen.
  /// 认证真源=链上；无有效会员时，徽章据此分色（访客金/投票蓝/竞选红）。 / Authentication source = on the chain; when there is no valid member, the badge is colored according to this (visitor gold/voting blue/election red).
  final String cidLevel;

  /// 已购买的会员档位（公开）：freedom/democracy/spark/null（未购买）。 / Purchased membership slot (public): freedom/democracy/spark/null (not purchased).
  /// 会员独立边界 规定与链上身份档彻底解耦；有效会员徽章按本字段分色并显示对勾。 / The independent boundary of members is completely decoupled from the identity file on the chain; the valid member badge is colored according to this field and the check mark is displayed.
  final String? memberLevel;

  /// 会员是否当前有效。 / Whether the membership is currently valid.
  final bool membergateActive;

  final int following;
  final int followers;
  final int mutualFollowing;
  final int posts;
  final int campaigns;
  final int videos;
  final int articles;
  final bool isFollowing;

  /// 主页用户是否关注当前登录者；关系与三项计数均沿用服务端确认结果。 / Whether the home page user pays attention to the current loginer; the relationship and the three counts follow the server confirmation results.
  final bool isFollowedBy;

  /// 当前登录者是否对该账户开启发帖通知（= 已关注且未静音）；本人不展示通知按钮。 / Whether the current loginer has turned on the posting notification for the account (= followed and not muted); I do not show the notification button.
  final bool isNotifying;
  final int profileAt;

  /// `display_name` 是公开昵称唯一真源；缺失时按 CID（无 CID 才按账户） / `display_name` is the only true source of the public nickname; if it is missing, press CID (if there is no CID, press the account)
  /// 生成稳定默认昵称，绝不把钱包名、完整账户或截断账户当昵称。 / Generate a stable default nickname, and never use the wallet name, complete account or truncated account as a nickname.
  String get resolvedDisplayName {
    return ProfilePresentation.forIdentityKey(
      cidNumber ?? accountId,
    ).resolveDisplayName(publicName: displayName);
  }

  factory CitizenProfile.fromJson(Map<String, dynamic> json) {
    final counts = json['counts'];
    if (json['profile_bio'] is! String ||
        counts is! Map<String, dynamic> ||
        !counts.containsKey('following') ||
        !counts.containsKey('followers') ||
        !counts.containsKey('mutual_following') ||
        !counts.containsKey('posts') ||
        !counts.containsKey('campaigns') ||
        !counts.containsKey('videos') ||
        !counts.containsKey('articles') ||
        json['is_followed_by'] is! bool) {
      throw const FormatException('用户主页响应缺少关系、内容分类统计或互关状态');
    }
    final countsMap = counts;
    return CitizenProfile(
      accountId: '',
      displayName: _asString(json['display_name']),
      profileBio: _asString(json['profile_bio']),
      avatarKey: _asNullableString(json['avatar_key']),
      bannerKey: _asNullableString(json['banner_key']),
      cidNumber: _asNullableString(json['cid_number']),
      userIdentity: _verifiedProfileOwner(json['user'], json['cid_number']),
      isCertified: false,
      cidLevel: 'visitor',
      memberLevel: null,
      membergateActive: false,
      following: responseInt(countsMap['following']),
      followers: responseInt(countsMap['followers']),
      mutualFollowing: responseInt(countsMap['mutual_following']),
      posts: responseInt(countsMap['posts']),
      campaigns: responseInt(countsMap['campaigns']),
      videos: responseInt(countsMap['videos']),
      articles: responseInt(countsMap['articles']),
      isFollowing: json['is_following'] == true,
      isFollowedBy: json['is_followed_by'] == true,
      isNotifying: json['is_notifying'] == true,
      profileAt: responseInt(json['profile_at']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'display_name': displayName,
    'profile_bio': profileBio,
    'avatar_key': avatarKey,
    'banner_key': bannerKey,
    'cid_number': cidNumber,
    if (userIdentity case final user?) 'user': user.toJson(),
    'counts': <String, dynamic>{
      'following': following,
      'followers': followers,
      'mutual_following': mutualFollowing,
      'posts': posts,
      'campaigns': campaigns,
      'videos': videos,
      'articles': articles,
    },
    'is_following': isFollowing,
    'is_followed_by': isFollowedBy,
    'is_notifying': isNotifying,
    'profile_at': profileAt,
  };

  CitizenProfile copyWith({
    String? displayName,
    String? profileBio,
    Object? avatarKey = _sentinel,
    Object? bannerKey = _sentinel,
    Object? memberLevel = _sentinel,
    bool? membergateActive,
    bool? isFollowing,
    bool? isFollowedBy,
    bool? isNotifying,
    int? following,
    int? followers,
    int? mutualFollowing,
    int? posts,
    int? campaigns,
    int? videos,
    int? articles,
    int? profileAt,
  }) {
    return CitizenProfile(
      accountId: accountId,
      displayName: displayName ?? this.displayName,
      profileBio: profileBio ?? this.profileBio,
      avatarKey: identical(avatarKey, _sentinel)
          ? this.avatarKey
          : avatarKey as String?,
      bannerKey: identical(bannerKey, _sentinel)
          ? this.bannerKey
          : bannerKey as String?,
      cidNumber: cidNumber,
      userIdentity: userIdentity,
      isCertified: isCertified,
      cidLevel: cidLevel,
      memberLevel: identical(memberLevel, _sentinel)
          ? this.memberLevel
          : memberLevel as String?,
      membergateActive: membergateActive ?? this.membergateActive,
      following: following ?? this.following,
      followers: followers ?? this.followers,
      mutualFollowing: mutualFollowing ?? this.mutualFollowing,
      posts: posts ?? this.posts,
      campaigns: campaigns ?? this.campaigns,
      videos: videos ?? this.videos,
      articles: articles ?? this.articles,
      isFollowing: isFollowing ?? this.isFollowing,
      isFollowedBy: isFollowedBy ?? this.isFollowedBy,
      isNotifying: isNotifying ?? this.isNotifying,
      profileAt: profileAt ?? this.profileAt,
    );
  }
}

/// 关注、关注者或互关列表的一行（对应 Worker follows 列表项 `entries`，项 = 身份主键 / One line of the list of followers, followers or interconnects (corresponding to the Worker follows list item `entries`, item = identity primary key
/// peer_cid + created_at）。
class SquareFollowEntry {
  const SquareFollowEntry({required this.peerCid, required this.createdAt});

  final String peerCid;
  final int createdAt;

  factory SquareFollowEntry.fromJson(Map<String, dynamic> json) {
    final peerCid = json['peer_cid'];
    final createdAt = json['created_at'];
    if (peerCid is! String ||
        peerCid.isEmpty ||
        createdAt is! int ||
        createdAt < 0) {
      throw const FormatException('关注列表字段无效');
    }
    return SquareFollowEntry(peerCid: peerCid, createdAt: createdAt);
  }
}

const Object _sentinel = Object();

String _asString(Object? value) => value?.toString() ?? '';

String? _asNullableString(Object? value) {
  final normalized = value?.toString().trim() ?? '';
  return normalized.isEmpty ? null : normalized;
}

ServiceUserIdentity? _verifiedProfileOwner(Object? input, Object? cid) {
  final user = ServiceUserIdentity.fromJson(input);
  return user != null && user.cidNumber == cid ? user : null;
}

/// 聊天显示模型只用于最小名片及聊天缓存。
final class CitizenProfileCard extends CitizenProfile {
  CitizenProfileCard(Map<String, dynamic> card, {ServiceUserIdentity? user})
    : super(
        accountId: '',
        cidNumber: card['cid_number'] as String,
        userIdentity: user,
        displayName: card['display_name'] as String,
        avatarKey: card['avatar_key'] as String?,
        profileAt: card['profile_at'] as int,
        profileBio: '',
        bannerKey: null,
        isCertified: false,
        cidLevel: 'visitor',
        memberLevel: null,
        membergateActive: false,
        following: 0,
        followers: 0,
        mutualFollowing: 0,
        posts: 0,
        campaigns: 0,
        videos: 0,
        articles: 0,
        isFollowing: false,
        isFollowedBy: false,
        isNotifying: false,
      );
}

// 聚合主页资料和更新，按每次入口独立检查访问权限。

class ProfileEntryRefreshResult {
  const ProfileEntryRefreshResult(this.profile, this.session);
  final CitizenProfileLoadResult profile;
  final SquareSession session;
}

bool _profileMatchesRegistry(
  ServiceUserIdentity target,
  SquareSession session,
) {
  final viewer = session.userIdentity;
  return target.isValid &&
      target.chainId == viewer.chainId &&
      target.genesisHash == viewer.genesisHash;
}

/// 用户主页的资料读取、媒体和更新入口。
///
/// 网络细节（登录态、解析、Worker 地址）复用 [SquareApiClient]，本类只做语义聚合。 / Network details (login state, parsing, Worker address) are reused [SquareApiClient], and this class only uses semantic aggregation.
class CitizenProfileApi {
  /// 每次进入主页独立检查，不能使用资料刷新限速或缓存关系授予访问。 / Every time you enter the homepage for independent check, you can't use the data refresh speed limit or cache relationship to grant access.
  Future<void> requireProfileAccess(String targetCid, SquareSession session) =>
      _client.requireProfileAccess(targetCid, session);
  CitizenProfileApi({SquareApiClient? client, DateTime Function()? now})
    : _client = client ?? SquareApiClient(),
      _now = now ?? DateTime.now;

  final SquareApiClient _client;

  /// 作者帖子与资料请求沿用同一服务地址、传输和关闭状态。
  SquareApiClient get client => _client;

  static final Map<String, Future<CitizenProfileLoadResult>> _refreshes = {};
  final DateTime Function() _now;
  static const entryRefreshInterval = Duration(minutes: 10);
  static final Map<String, Future<ProfileEntryRefreshResult?>> _entryRefreshes =
      {};

  @visibleForTesting
  static void resetEntryRefreshMemory() {
    _entryRefreshes.clear();
    _refreshes.clear();
  }

  /// 跨页面、API实例及进程重启限速；失败也占用本次十分钟窗口。 / Cross-page, API instance and process restart speed limit; failure also occupies this ten-minute window.
  Future<ProfileEntryRefreshResult?> refreshOnEntry(
    String targetCid, {
    required IdentityBinding binding,
    required SquareSessionProvider sessions,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrentIdentity,
    bool contactCard = false,
    ServiceUserIdentity? contactUser,
  }) {
    final address = contactUser != null
        ? [
            _client.baseUrl,
            contactCard ? 'card' : 'profile',
            binding.cidNumber,
            binding.chainId,
            binding.genesisHash,
            binding.accountId,
            contactUser.cidNumber,
            contactUser.chainId,
            contactUser.genesisHash,
          ]
        : [
            _client.baseUrl,
            binding.genesisHash,
            binding.cidNumber,
            binding.accountId,
            targetCid,
          ];
    final key =
        'profile.entry.${sha256.convert(utf8.encode(jsonEncode(address)))}';
    final running = _entryRefreshes[key];
    if (running != null) return running;
    late final Future<ProfileEntryRefreshResult?> task;
    task = Future<ProfileEntryRefreshResult?>.microtask(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final now = _now().millisecondsSinceEpoch;
        final previous = prefs.getInt(key);
        if (previous != null &&
            now - previous < entryRefreshInterval.inMilliseconds) {
          return null;
        }
        if (!(isCurrentIdentity?.call() ?? true)) return null;
        if (!await prefs.setInt(key, now)) throw StateError('自动刷新限速记录保存失败');
        final session = contactUser != null
            ? await sessions.ensureContactSession()
            : (await sessions.resolveSession()).session;
        if (!(isCurrentIdentity?.call() ?? true) ||
            session == null ||
            session.cidNumber != binding.cidNumber ||
            session.accountId != binding.accountId ||
            (contactUser != null
                ? session.userIdentity != binding.userIdentity ||
                      contactUser.cidNumber != targetCid ||
                      !_profileMatchesRegistry(contactUser, session)
                : session.userIdentity != binding.userIdentity)) {
          throw StateError('主页刷新身份尚未就绪');
        }
        if (contactCard) {
          final peer = contactUser;
          if (peer == null) return null;
          final card = await fetchContactCard(peer, session);
          await session.validateCurrent();
          if (!(isCurrentIdentity?.call() ?? true)) return null;
          final stored = await (cache ?? const CitizenProfileCache()).read(
            targetCid,
          );
          final visible =
              stored != null &&
                  stored.userIdentity == peer &&
                  stored.profileAt >= card.profileAt
              ? stored
              : card;
          if (mediaCache != null) {
            try {
              await refreshCardMedia(
                card,
                session: session,
                cache: mediaCache,
                contactUser: peer,
              );
            } on Object {
              // 头像请求失败时仍可展示已取得的名片。
            }
          }
          if (!(isCurrentIdentity?.call() ?? true)) return null;
          return ProfileEntryRefreshResult(
            CitizenProfileLoadResult(visible, CitizenProfileLoadStatus.updated),
            session,
          );
        }
        final result = await refreshProfile(
          targetCid,
          session: session,
          userInitiated: false,
          cache: cache,
          mediaCache: mediaCache,
          isCurrent: isCurrentIdentity,
        );
        return ProfileEntryRefreshResult(result, session);
      } finally {
        if (identical(_entryRefreshes[key], task)) _entryRefreshes.remove(key);
      }
    });
    _entryRefreshes[key] = task;
    return task;
  }

  /// 云端校准共用入口；进入页须通过refreshOnEntry限速，手动/写入后刷新可主动调用。 / Cloud calibration shared entrance; entering the page must be limited through the refreshOnEntry speed, and the refresh can be actively called after manual/writing.
  Future<CitizenProfileLoadResult> refreshProfile(
    String cidNumber, {
    required SquareSession session,
    required bool userInitiated,
    bool Function()? isCurrent,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
  }) {
    final key = jsonEncode([
      _client.baseUrl,
      cidNumber,
      session.cidNumber,
      session.accountId,
      sha256.convert(utf8.encode(session.sessionToken)).toString(),
      CitizenProfileCache.readGeneration(cidNumber),
    ]);
    void check() {
      if (!session.isUsable || !(isCurrent?.call() ?? true)) {
        throw StateError('资料刷新身份已变化');
      }
    }

    check();
    final running = _refreshes[key];
    if (running != null) return running;
    late final Future<CitizenProfileLoadResult> task;
    task = Future<CitizenProfileLoadResult>.microtask(() async {
      try {
        return await loadProfile(
          cidNumber,
          session: session,
          cache: cache,
          mediaCache: mediaCache,
          isCurrent: isCurrent,
          refreshMedia: true,
        );
      } finally {
        if (identical(_refreshes[key], task)) _refreshes.remove(key);
      }
    });
    _refreshes[key] = task;
    return task;
  }

  /// 主页访问和显式刷新共用：先完成原始业务鉴权，再接收远端资料并返回有效展示快照。 / Home page access and explicit refresh sharing: complete the original business authentication first, and then receive remote data and return effective snapshots.
  Future<CitizenProfileLoadResult> loadProfile(
    String cidNumber, {
    required SquareSession session,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrent,
    bool refreshMedia = false,
  }) async {
    void check() {
      if (!session.isUsable || !(isCurrent?.call() ?? true)) {
        throw StateError('资料刷新身份已变化');
      }
    }

    check();
    final order = CitizenProfileCache.beginRead(cidNumber);
    final target = cache ?? const CitizenProfileCache();
    final remote = await fetchProfile(cidNumber, session: session);
    await session.validateCurrent();
    check();
    void checkRead() {
      check();
      if (!CitizenProfileCache.acceptsRead(cidNumber, order)) {
        throw StateError('资料读取已被较新操作取代');
      }
    }

    late CitizenProfileLoadResult result;
    try {
      checkRead();
      result = await target.receiveRemote(
        remote,
        expectedCid: cidNumber,
        assertCurrent: checkRead,
        authorizedViewer: session.cidNumber == cidNumber
            ? null
            : (user: session.userIdentity, accountId: session.accountId),
      );
    } catch (_) {
      check();
      if (CitizenProfileCache.acceptsRead(cidNumber, order)) rethrow;
      final local = await target.read(cidNumber);
      await session.validateCurrent();
      check();
      if (local == null || local.userIdentity != remote.userIdentity) rethrow;
      // 迟到结果只能返回同一登记身份的本地快照。
      return CitizenProfileLoadResult(
        local,
        CitizenProfileLoadStatus.unchanged,
        usedLocal: true,
      );
    }
    await session.validateCurrent();
    check();
    final profile = result.profile;
    if (refreshMedia &&
        result.acceptedRemote &&
        profile.profileAt > 0 &&
        (profile.avatarKey != null || profile.bannerKey != null)) {
      final reader = _client.profileMediaClient(session);
      try {
        await (mediaCache ?? CitizenProfileMediaCache()).refresh(
          client: reader,
          profile: profile,
          avatarUrl: profile.avatarKey == null
              ? null
              : _client.resolveProfileMedia(profile.avatarKey!).url,
          bannerUrl: profile.bannerKey == null
              ? null
              : _client.resolveProfileMedia(profile.bannerKey!).url,
        );
      } catch (error, stackTrace) {
        await session.validateCurrent();
        check();
        AppLog.profileLoadFailure(
          stage: 'cache_write',
          error: error,
          stackTrace: stackTrace,
        );
        return CitizenProfileLoadResult(
          profile,
          CitizenProfileLoadStatus.saveFailed,
        );
      } finally {
        reader.close();
      }
    }
    await session.validateCurrent();
    check();
    return result;
  }

  /// 完整资料图片按对象键中的用途限制读取大小；每次实际加载均逐请求签名。 / The read size of the complete data picture is limited by the purpose in the object key; each actual loading is requested to be signed one by one.
  /// 缓存键按会话、资料版本和内容哈希隔离，诊断文本省略签名凭据。 / The cache key is isolated by session, data version and content hash, and the diagnostic text omits the signature credentials.
  ImageProvider mediaImage(
    String objectKey, {
    required SquareSession session,
    int? updatedAt,
  }) {
    final asset = _client.resolveProfileMedia(objectKey);
    return SignedCitizenMediaImage(
      session,
      asset.url,
      asset.kind,
      updatedAt,
      contentHash: asset.hash,
      open: () => _client.openProfileMedia(asset.url, session: session),
      limit: CitizenProfileMediaCache.maxBytesFor(asset.kind),
    );
  }

  /// 名片缓存刷新同样使用现签读取器；存储层不再拥有普通HTTP兜底或鉴权头。 / Refreshing profile-card caches also uses the freshly signed reader; the storage layer no longer owns a generic HTTP fallback or authorization headers.
  Future<CitizenProfileMediaSnapshot> refreshCardMedia(
    CitizenProfile profile, {
    required SquareSession session,
    required CitizenProfileMediaCache cache,
    ServiceUserIdentity? contactUser,
  }) async {
    final reader = _client.profileMediaClient(session);
    try {
      return await cache.refresh(
        client: reader,
        profile: profile,
        avatarUrl: profile.avatarKey == null
            ? null
            : cardMediaUrl(profile.avatarKey!, contactUser: contactUser),
        bannerUrl: null,
      );
    } finally {
      reader.close();
    }
  }

  Future<CitizenProfileCard> fetchContactCard(
    ServiceUserIdentity user,
    SquareSession session,
  ) => _client.fetchUserCard(
    cidNumber: user.cidNumber,
    session: session,
    contactUser: user,
  );

  Future<CitizenProfileCard> fetchCard(
    String cidNumber, {
    SquareSession? session,
  }) => _client.fetchUserCard(cidNumber: cidNumber, session: session);

  String cardMediaUrl(
    String objectKey, {
    int? updatedAt,
    ServiceUserIdentity? contactUser,
  }) {
    final asset = CitizenProfile.parseAssetKey(objectKey);
    if (asset == null ||
        asset.kind != 'avatar' ||
        (contactUser != null && contactUser.cidNumber != asset.cid)) {
      throw const SquareApiException('名片只能读取本人头像');
    }
    return _client.cardAvatarUrl(asset.cid, contactUser: contactUser);
  }

  /// 拉取主页资料（按身份主键 cid_number）；[session] 存在时响应附带 is_following。 / Pull the home page information (by identity primary key cid_number); [session] responds with is_following when it exists.
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    final known = session == null || session.cidNumber == cidNumber
        ? null
        : await const CitizenProfileCache()._readVisited(
            session.userIdentity,
            session.accountId,
            cidNumber,
          );
    if (known == null) {
      return _client.fetchUserProfile(cidNumber: cidNumber, session: session);
    }
    return (await _client._fetchProfile(
      cidNumber: cidNumber,
      session: session,
      known: known,
    )).profile;
  }

  /// 关注一个身份（目标身份主键 cid_number）。 / Follow an identity (target identity primary key cid_number).
  Future<void> followUser({
    required SquareSession session,
    required String peerCid,
  }) {
    return _client.followUser(session: session, peerCid: peerCid);
  }

  /// 取消关注一个身份（目标身份主键 cid_number）。 / Unfollow an identity (target identity primary key cid_number).
  Future<void> unfollowUser({
    required SquareSession session,
    required String peerCid,
  }) {
    return _client.unfollowUser(session: session, peerCid: peerCid);
  }

  /// 开/关对某关注的发帖通知（须已关注；目标身份主键 cid_number）。 / Turn on/off the posting notification of a certain follow (must have been followed; the primary key of the target identity cid_number).
  Future<void> setNotify({
    required SquareSession session,
    required String peerCid,
    required bool enabled,
  }) {
    return _client.setNotify(
      session: session,
      peerCid: peerCid,
      enabled: enabled,
    );
  }

  /// 拉取关注、关注者或互关列表（目标身份主键 cid_number；列表项也是 cid_number）。 / Pull the list of followers, followers or mutual concerns (the primary key of the target identity is cid_number; the list item is also cid_number).
  Future<({List<SquareFollowEntry> entries, String? nextCursor})> fetchFollows(
    String cidNumber, {
    required String type,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) {
    return _client.fetchFollows(
      cidNumber: cidNumber,
      type: type,
      limit: limit,
      cursor: cursor,
      session: session,
    );
  }

  /// 更新本人公开资料，返回更新后的完整主页资料。 / Update your public information and return to the updated complete homepage information.
  Future<CitizenProfile> updateProfile({
    required SquareSession session,
    String? displayName,
    String? profileBio,
    String? avatarHash,
    String? bannerHash,
  }) {
    return _client.updateProfile(
      session: session,
      displayName: displayName,
      profileBio: profileBio,
      avatarHash: avatarHash,
      bannerHash: bannerHash,
    );
  }
}

/// 图片缓存保存解码图片而不保存一次性证明；失败后的重新加载会重新现签。 / The picture cache saves the decoded picture without saving the one-time certificate; reloading after failure will be re-signed.
final class SignedCitizenMediaImage
    extends ImageProvider<SignedCitizenMediaImage> {
  const SignedCitizenMediaImage(
    this.session,
    this.url,
    this.role,
    this.version, {
    this.contentHash,
    required this.open,
    required this.limit,
  });
  final Future<http.StreamedResponse> Function() open;
  final int limit;
  final SquareSession session;
  final String url;
  final String role;
  final int? version;
  final String? contentHash;
  @override
  Future<SignedCitizenMediaImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(
    SignedCitizenMediaImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: '公民资料图片',
  );
  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      final response = await open();
      if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
        await response.stream.listen(null).cancel();
        throw SquareApiException('资料图片读取失败', statusCode: response.statusCode);
      }
      final bytes = BytesBuilder(copy: false);
      var length = 0;
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        await session.validateCurrent();
        length += chunk.length;
        if (length > limit) throw const FormatException('资料图片超出大小限制');
        bytes.add(chunk);
      }
      await session.validateCurrent();
      if (length == 0) throw const FormatException('资料图片为空');
      if (!session.isUsable) {
        throw const SquareApiException(
          '资料媒体会话已失效',
          errorCode: 'session_expired',
        );
      }
      final codec = await decode(
        await ui.ImmutableBuffer.fromUint8List(bytes.takeBytes()),
      );
      try {
        await session.validateCurrent();
        if (!session.isUsable) {
          throw const SquareApiException(
            '资料媒体会话已失效',
            errorCode: 'session_expired',
          );
        }
        return codec;
      } on Object {
        codec.dispose();
        rethrow;
      }
    } on Object {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SignedCitizenMediaImage &&
      identical(session, other.session) &&
      role == other.role &&
      url == other.url &&
      version == other.version &&
      contentHash == other.contentHash;
  @override
  int get hashCode => Object.hash(session, role, url, version, contentHash);
  @override
  String toString() => '公民资料图片';
}

/// 保护媒体统一沿现有会话和图片缓存读取；没有会话时保持占位，不直连网络。 / Protect the media to read along the existing session and picture cache; when there is no session, keep the placeholder and do not directly connect to the network.
class CitizenRemoteImage extends StatefulWidget {
  const CitizenRemoteImage({
    super.key,
    required this.url,
    required this.role,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
  });
  final String url, role;
  final BoxFit fit;
  final double? width, height;
  @override
  State<CitizenRemoteImage> createState() => _CitizenRemoteImageState();
}

class _CitizenRemoteImageState extends State<CitizenRemoteImage> {
  SquareApiClient? _client;
  bool _ownsClient = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_client == null) {
      _client = context.read<SquareApiClient?>();
      _ownsClient = _client == null;
      _client ??= SquareApiClient();
    }
  }

  @override
  void dispose() {
    if (_ownsClient) _client?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = MembershipAccess.currentSession;
    if (session == null) return const ColoredBox(color: Colors.transparent);
    return Image(
      image: SignedCitizenMediaImage(
        session,
        widget.url,
        widget.role,
        null,
        open: () => widget.role == 'card'
            ? _client!.openCardMedia(widget.url, session: session)
            : _client!.openProfileMedia(widget.url, session: session),
        limit: CitizenProfileMediaCache.maxBytesFor(
          widget.role == 'card' ? 'avatar' : widget.role,
        ),
      ),
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      errorBuilder: (_, _, _) => const ColoredBox(color: Colors.transparent),
    );
  }
}

// 持久保存公开资料和媒体展示快照，协调本地读取及版本通知。 / Persistently save public information and media display snapshots, and coordinate local reading and version notifications.

enum CitizenProfileLoadStatus {
  updated,
  unchanged,
  remoteMissing,
  remoteOlder,
  saveFailed,
}

/// 远端读取的有效资料与落盘结果；不进入资料正文或数据库表结构。 / Remotely read valid data and disk results; do not enter the data body or database table structure.
class CitizenProfileLoadResult {
  const CitizenProfileLoadResult(
    this.profile,
    this.status, {
    this.usedLocal = false,
  });

  final CitizenProfile profile;
  final CitizenProfileLoadStatus status;
  final bool usedLocal;

  bool get acceptedRemote =>
      status == CitizenProfileLoadStatus.updated ||
      status == CitizenProfileLoadStatus.unchanged;

  bool get hasWarning => status == CitizenProfileLoadStatus.saveFailed;

  String? get refreshMessage => switch (status) {
    CitizenProfileLoadStatus.remoteMissing ||
    CitizenProfileLoadStatus.remoteOlder => null,
    CitizenProfileLoadStatus.saveFailed => '资料已加载，本机保存失败，请重试',
    _ => '刷新完成',
  };
}

@immutable
class CitizenProfileRevisionEvent {
  const CitizenProfileRevisionEvent({
    required this.cidNumber,
    required this.revision,
  });
  final String cidNumber;
  final int revision;
}

/// 公开资料唯一持久存储入口。读取只访问本地，缺失不触发下载或身份验真。 / The only permanent storage entrance for public information. Reading only accesses local, and missing will not trigger download or identity verification.
/// 既有集合名保留以保存用户数据；记录没有TTL，也不作容量淘汰。 / The existing set name is reserved to save user data; there is no TTL in the record, and there is no capacity elimination.
class CitizenProfileCache {
  const CitizenProfileCache();
  static const _visitsField = 'authorized_homepage_views';

  static String _viewerKey(ServiceUserIdentity viewer, String accountId) =>
      jsonEncode([viewer.toJson(), accountId]);

  Future<CitizenProfile?> _readVisited(
    ServiceUserIdentity viewer,
    String accountId,
    String cidNumber,
  ) async {
    if (cidNumber.trim().isEmpty) return null;
    try {
      final cid = _cid(cidNumber);
      final raw = await UserIsar.instance.read(
        (db) async =>
            (await db.collection<user_store.Profile>().getByCidNumber(cid))
                ?.profileData,
      );
      if (raw == null) return null;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final visits = data[_visitsField] as Map<String, dynamic>?;
      final saved = visits?[_viewerKey(viewer, accountId)];
      if (saved is! Map<String, dynamic>) return null;
      final profile = CitizenProfile.fromJson(saved);
      final owner = profile.userIdentity;
      return profile.profileAt >= 0 &&
              owner?.cidNumber == cid &&
              owner?.chainId == viewer.chainId &&
              owner?.genesisHash == viewer.genesisHash
          ? profile
          : null;
    } on Object {
      return null;
    }
  }

  Future<void> _forgetVisited(
    ServiceUserIdentity viewer,
    String accountId,
    String cid,
  ) async {
    await UserIsar.instance.writeTxn((db) async {
      final profiles = db.collection<user_store.Profile>();
      final row = await profiles.getByCidNumber(cid);
      if (row == null) return;
      final data = jsonDecode(row.profileData) as Map<String, dynamic>;
      final visits = data[_visitsField] as Map<String, dynamic>?;
      if (visits?.remove(_viewerKey(viewer, accountId)) == null) return;
      row.profileData = jsonEncode(data);
      await profiles.put(row);
    });
  }

  static String _encodeProfile(
    CitizenProfile profile,
    Map<String, dynamic>? visits,
  ) {
    final data = profile.toJson()..remove('cid_number');
    if (visits != null && visits.isNotEmpty) data[_visitsField] = visits;
    return jsonEncode(data);
  }
  static final ValueNotifier<CitizenProfileRevisionEvent?> revision =
      ValueNotifier<CitizenProfileRevisionEvent?>(null);
  static int _revision = 0;
  static int _readSequence = 0;
  static final Map<String, ({int generation, int read})> _reads = {};

  /// 只用于本进程的请求排序；不进入资料正文、HTTP字段或Isar。 / It is only used for the request sorting of this process; do not enter the data body, HTTP field or Isar.
  static int readGeneration(String cid) => _reads[cid]?.generation ?? 0;
  static int beginRead(String cid) {
    final order = ++_readSequence;
    _reads[cid] = (generation: readGeneration(cid), read: order);
    return order;
  }

  static bool acceptsRead(String cid, int order) => _reads[cid]?.read == order;
  static void invalidateReads(String cid) {
    final order = ++_readSequence;
    _reads[cid] = (generation: order, read: order);
  }

  static const _updateFields = {
    'display_name',
    'profile_bio',
    'avatar_hash',
    'banner_hash',
  };

  /// 请求与选图先于远端PUT落盘；同CID只允许一个未完成修改。 / The request and picture selection fall before the far-end PUT; only one incomplete modification is allowed with CID.
  Future<void> prepareUpdate(
    String cidNumber, {
    required Map<String, String> request,
    Uint8List? avatarBytes,
    Uint8List? bannerBytes,
  }) async {
    final cid = _cid(cidNumber);
    final epoch = CitizenProfileMediaCache._epoch(cid);
    if (request.isEmpty ||
        request.keys.any((key) => !_updateFields.contains(key))) {
      throw ArgumentError('资料修改字段不合法');
    }
    final row = user_store.Edit()
      ..cidNumber = cid
      ..jobState = 'pending'
      ..requestData = jsonEncode(request)
      ..avatarBytes = Uint8List.fromList(avatarBytes ?? [])
      ..bannerBytes = Uint8List.fromList(bannerBytes ?? []);
    for (final role in ['avatar', 'banner']) {
      final bytes = role == 'avatar' ? row.avatarBytes : row.bannerBytes;
      if (bytes.isEmpty) {
        if (request.containsKey('${role}_hash')) {
          throw ArgumentError('修改图片必须持有完整字节');
        }
      } else {
        if (bytes.length > _limit(role) ||
            request['${role}_hash'] != sha256.convert(bytes).toString()) {
          throw ArgumentError('待保存图片声明不一致');
        }
        _contentType(bytes);
      }
    }
    row.contentHash = _updateHash(row);
    await UserIsar.instance.writeTxn((db) async {
      CitizenProfileMediaCache._check(cid, epoch);
      final old = await db.collection<user_store.Edit>().getByCidNumber(cid);
      if (old != null) {
        if (old.contentHash != row.contentHash) throw StateError('请先恢复上次资料修改');
        return;
      }
      await db.collection<user_store.Edit>().put(row);
    });
  }

  static String _updateHash(user_store.Edit row) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            row.cidNumber,
            row.requestData,
            sha256.convert(row.avatarBytes).toString(),
            sha256.convert(row.bannerBytes).toString(),
          ]),
        ),
      )
      .toString();

  Future<user_store.Edit?> readUpdate(String cidNumber) async {
    final cid = _cid(cidNumber);
    final row = await UserIsar.instance.read(
      (db) => db.collection<user_store.Edit>().getByCidNumber(cid),
    );
    if (row != null &&
        (row.cidNumber != cid ||
            row.contentHash != _updateHash(row) ||
            !{'pending', 'confirmed'}.contains(row.jobState) ||
            (row.jobState == 'confirmed' && row.responseData == null))) {
      throw StateError('资料恢复记录损坏');
    }
    if (row != null) {
      final request = jsonDecode(row.requestData);
      if (request is! Map<String, dynamic> ||
          request.isEmpty ||
          request.keys.any((key) => !_updateFields.contains(key))) {
        throw StateError('资料恢复字段无效');
      }
    }
    return row;
  }

  bool updateMatches(user_store.Edit row, CitizenProfile profile) {
    // 版本0是只读占位，不能证明这次修改已经写入R2。 / Version 0 is read-only, which cannot prove that this modification has been written to R2.
    if (row.cidNumber != profile.cidNumber || profile.profileAt <= 0) {
      return false;
    }
    final request = jsonDecode(row.requestData) as Map<String, dynamic>;
    final actual = profile.toJson();
    return request.entries.every((entry) {
      if (!entry.key.endsWith('_hash')) return actual[entry.key] == entry.value;
      final role = entry.key.split('_').first;
      return actual['${role}_key'] == 'i/${row.cidNumber}/$role/${entry.value}';
    });
  }

  Future<void> confirmUpdate(CitizenProfile profile) async {
    final row = await readUpdate(profile.cidNumber ?? '');
    if (row == null || !updateMatches(row, profile)) {
      throw StateError('远端资料未确认本次修改');
    }
    final response = jsonEncode(profile.toJson());
    await UserIsar.instance.writeTxn((db) async {
      final current = await db.collection<user_store.Edit>().getByCidNumber(
        row.cidNumber,
      );
      if (current == null || current.contentHash != row.contentHash) {
        throw StateError('资料修改上下文已变化');
      }
      current
        ..jobState = 'confirmed'
        ..responseData = response;
      await db.collection<user_store.Edit>().put(current);
    });
  }

  /// 已确认修改只在本地收尾，资料、图片与恢复行删除同事务提交。 / An acknowledged update completes locally only; commit the profile, images, and deletion of the recovery record in the same transaction.
  Future<CitizenProfile> finishUpdate(String cidNumber) async {
    final row = await readUpdate(cidNumber);
    if (row == null || row.jobState != 'confirmed') {
      throw StateError('资料修改尚未确认');
    }
    final profile = CitizenProfile.fromJson(
      jsonDecode(row.responseData!) as Map<String, dynamic>,
    );
    if (!updateMatches(row, profile)) throw StateError('资料确认响应与请求不一致');
    final media = <user_store.ProfileMedia>[
      if (row.avatarBytes.isNotEmpty)
        CitizenProfileMediaCache._prepare(
          profile,
          'avatar',
          Uint8List.fromList(row.avatarBytes),
        ),
      if (row.bannerBytes.isNotEmpty)
        CitizenProfileMediaCache._prepare(
          profile,
          'banner',
          Uint8List.fromList(row.bannerBytes),
        ),
    ];
    await _commit(profile, media, completeUpdate: row);
    return profile;
  }

  static void _notify(String cid) {
    revision.value = CitizenProfileRevisionEvent(
      cidNumber: cid,
      revision: ++_revision,
    );
  }

  Future<CitizenProfile?> read(String cidNumber) async {
    if (cidNumber.trim().isEmpty) return null;
    final cid = _cid(cidNumber);
    final raw = await UserIsar.instance.read(
      (db) async => (await db.collection<user_store.Profile>().getByCidNumber(
        cid,
      ))?.profileData,
    );
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      // CID只存自然索引，正文出现第二份归属即拒绝；读取从不改写持久记录。 / CID only stores the natural index, and the second attribution in the text is rejected; the reading never rewrites the persistent record.
      if (decoded.containsKey('cid_number')) return null;
      final profile = CitizenProfile.fromJson({'cid_number': cid, ...decoded});
      if (profile.profileAt < 0) return null;
      return profile;
    } on FormatException {
      // 损坏记录保留，不将读取失败推断为注销，也不自动联网修复。 / The damage record is kept, and the reading failure is not deduced to logout, and it is not automatically networked for repair.
      return null;
    }
  }

  Future<void> write(CitizenProfile profile) async {
    if (profile is CitizenProfileCard) {
      return;
    } // 最小资料不能覆盖完整主页事实。 / The minimum data cannot cover the full homepage facts.
    if (profile.cidNumber == null || profile.cidNumber!.isEmpty) return;
    final cid = _cid(profile.cidNumber!);
    final epoch = CitizenProfileMediaCache._epoch(cid);
    await _commit(
      profile,
      const [],
      assertCurrent: () => CitizenProfileMediaCache._check(cid, epoch),
    );
  }

  /// 同一完整用户键内按版本保留正文。跨登记身份的资料版本独立。
  static CitizenProfileLoadResult selectRemote(
    CitizenProfile? local,
    CitizenProfile remote,
  ) {
    final cid = _cid(remote.cidNumber ?? '');
    if (remote is CitizenProfileCard || remote.profileAt < 0) {
      throw ArgumentError('远端完整资料或版本无效');
    }
    if (local != null &&
        (local.cidNumber != cid ||
            local.profileAt < 0 ||
            local is CitizenProfileCard)) {
      throw StateError('本地资料归属或版本无效');
    }
    final matchingLocal = local?.userIdentity == remote.userIdentity
        ? local
        : null;
    if (remote.profileAt == 0 ||
        matchingLocal != null && matchingLocal.profileAt > remote.profileAt) {
      // 资料正文按R2版本保留；SQL计数与关系独立，只取本次已鉴权响应。 / The body of the data is kept according to the R2 version; the SQL count is independent of the relationship, and only the authentication response is taken.
      final effective = (matchingLocal ?? remote).copyWith(
        following: remote.following,
        followers: remote.followers,
        mutualFollowing: remote.mutualFollowing,
        posts: remote.posts,
        campaigns: remote.campaigns,
        videos: remote.videos,
        articles: remote.articles,
        isFollowing: remote.isFollowing,
        isFollowedBy: remote.isFollowedBy,
        isNotifying: remote.isNotifying,
      );
      return CitizenProfileLoadResult(
        effective,
        remote.profileAt == 0
            ? CitizenProfileLoadStatus.remoteMissing
            : CitizenProfileLoadStatus.remoteOlder,
        usedLocal: matchingLocal != null,
      );
    }
    return CitizenProfileLoadResult(
      remote,
      matchingLocal != null &&
              jsonEncode(matchingLocal.toJson()) == jsonEncode(remote.toJson())
          ? CitizenProfileLoadStatus.unchanged
          : CitizenProfileLoadStatus.updated,
    );
  }

  /// 只供已通过服务端访问校验的读取；比较与保存共用一个事务，避免迟到结果覆盖新资料。 / Only for reading that has been accessed and verified by the server; compare and save share a transaction to avoid late results covering new data.
  Future<CitizenProfileLoadResult> receiveRemote(
    CitizenProfile remote, {
    required String expectedCid,
    void Function()? assertCurrent,
    ({ServiceUserIdentity user, String accountId})? authorizedViewer,
  }) async {
    final cid = _cid(expectedCid);
    if (remote.cidNumber != cid) throw StateError('远端资料归属不一致');
    selectRemote(null, remote);
    final epoch = CitizenProfileMediaCache._epoch(cid);
    void check() {
      CitizenProfileMediaCache._check(cid, epoch);
      assertCurrent?.call();
    }

    check();
    CitizenProfileLoadResult? selected;
    int? localVersion;
    var saved = false;
    try {
      final result = await UserIsar.instance.writeTxn((db) async {
        check();
        final row = await db.collection<user_store.Profile>().getByCidNumber(
          cid,
        );
        CitizenProfile? local;
        Map<String, dynamic> visits = {};
        if (row != null) {
          final data = jsonDecode(row.profileData);
          if (data is! Map<String, dynamic> || data.containsKey('cid_number')) {
            throw const FormatException('本地资料记录无效');
          }
          local = CitizenProfile.fromJson({'cid_number': cid, ...data});
          localVersion = local.profileAt;
          visits = (data[_visitsField] as Map<String, dynamic>?) ?? {};
        }
        final decision = selectRemote(local, remote);
        selected = decision;
        // SQL社交事实独立于资料版本；保存已选择的完整结果，保留较新的正文及图片引用。 / SQL social facts are independent of the data version; save the selected complete results and keep the newer text and picture references.
        saved =
            decision.status == CitizenProfileLoadStatus.updated ||
            local != null &&
                jsonEncode(local.toJson()) !=
                    jsonEncode(decision.profile.toJson());
        var savedVisit = false;
        final owner = decision.profile.userIdentity;
        if (authorizedViewer != null &&
            owner != null &&
            owner.chainId == authorizedViewer.user.chainId &&
            owner.genesisHash == authorizedViewer.user.genesisHash) {
          final key = _viewerKey(
            authorizedViewer.user,
            authorizedViewer.accountId,
          );
          final previous = visits[key];
          final next = decision.profile.toJson();
          if (previous is! Map<String, dynamic> ||
              responseInt(previous['profile_at']) <=
                      decision.profile.profileAt &&
                  jsonEncode(previous) != jsonEncode(next)) {
            visits[key] = next;
            savedVisit = true;
          }
        }
        if (saved || savedVisit) {
          await db.collection<user_store.Profile>().putByCidNumber(
            user_store.Profile()
              ..cidNumber = cid
              ..profileData = _encodeProfile(decision.profile, visits),
          );
        }
        check();
        return decision;
      });
      check();
      if (saved) _notify(cid);
      AppLog.profileLoadResult(
        state: result.status.name,
        localVersion: localVersion,
        remoteVersion: remote.profileAt,
      );
      return result;
    } catch (error, stackTrace) {
      // 身份失效/显式擦除必须继续失败，不能被“本机保存失败”掩盖。 / Identity invalidation/explicit erasure must continue to fail and cannot be covered up by "failure of local saving".
      check();
      AppLog.profileLoadFailure(
        stage: 'cache_write',
        error: error,
        stackTrace: stackTrace,
      );
      return CitizenProfileLoadResult(
        selected?.profile ?? remote,
        CitizenProfileLoadStatus.saveFailed,
        usedLocal: selected?.usedLocal ?? false,
      );
    }
  }

  /// 资料编辑唯一提交入口；所有字节校验完成后才进入原子事务。 / The sole commit entry point for profile edits; validate all bytes before entering the atomic transaction.
  Future<void> writeWithMedia(
    CitizenProfile profile, {
    Uint8List? avatarBytes,
    Uint8List? bannerBytes,
  }) async {
    final cid = _cid(profile.cidNumber ?? '');
    final epoch = CitizenProfileMediaCache._epoch(cid);
    final rows = <user_store.ProfileMedia>[
      if (avatarBytes != null)
        CitizenProfileMediaCache._prepare(profile, 'avatar', avatarBytes),
      if (bannerBytes != null)
        CitizenProfileMediaCache._prepare(profile, 'banner', bannerBytes),
    ];
    await _commit(
      profile,
      rows,
      assertCurrent: () => CitizenProfileMediaCache._check(cid, epoch),
    );
  }

  /// 媒体在事务外校验；完整资料及本次所选图片只提交一次，再通知展示端。 / The media will check outside the transaction; the complete information and the selected picture will only be submitted once, and the display end will be notified.
  static Future<void> _commit(
    CitizenProfile profile,
    List<user_store.ProfileMedia> media, {
    void Function()? assertCurrent,
    user_store.Edit? completeUpdate,
  }) async {
    final cid = _cid(profile.cidNumber ?? '');
    if (profile.profileAt < 0) throw ArgumentError('资料版本无效');
    final response = jsonEncode(profile.toJson());
    final changed = await UserIsar.instance.writeTxn((db) async {
      assertCurrent?.call();
      if (completeUpdate != null) {
        final row = await db.collection<user_store.Edit>().getByCidNumber(cid);
        if (row == null ||
            row.contentHash != completeUpdate.contentHash ||
            row.jobState != 'confirmed' ||
            row.responseData != response) {
          throw StateError('资料恢复事实已变化');
        }
      }
      final current = await db.collection<user_store.Profile>().getByCidNumber(
        cid,
      );
      Map<String, dynamic>? visits;
      if (current != null) {
        final data = jsonDecode(current.profileData) as Map<String, dynamic>;
        visits = data[_visitsField] as Map<String, dynamic>?;
        if (data.containsKey('cid_number')) throw StateError('本地资料归属重复');
        final old = CitizenProfile.fromJson({'cid_number': cid, ...data});
        if (old.profileAt > profile.profileAt) {
          final error = StateError('旧资料不能覆盖较新的本地版本');
          AppLog.profileLoadFailure(
            stage: 'cache_version',
            error: error,
            stackTrace: StackTrace.current,
            localVersion: old.profileAt,
            remoteVersion: profile.profileAt,
          );
          throw error;
        }
      }
      final payload = _encodeProfile(profile, visits);
      var changed = current?.profileData != payload;
      for (final row in media) {
        if (row.cidNumber != cid ||
            row.profileAt != profile.profileAt ||
            row.objectKey != _objectKey(profile, row.mediaRole)) {
          throw StateError('资料媒体与当前资料归属不一致');
        }
        changed = await CitizenProfileMediaCache._put(db, row) || changed;
      }
      if (current?.profileData != payload) {
        await db.collection<user_store.Profile>().putByCidNumber(
          user_store.Profile()
            ..cidNumber = cid
            ..profileData = payload,
        );
      }
      assertCurrent?.call();
      if (completeUpdate != null) {
        await db.collection<user_store.Edit>().delete(completeUpdate.rowId);
      }
      // 与资料提交串行：已有GET即使稍后返回也不能覆盖本次已确认写入。 / Serial with data submission: Even if you return later, you can't cover the confirmed write this time.
      invalidateReads(cid);
      return changed;
    });
    if (changed) _notify(cid);
  }

  /// 显式删除只处理指定CID，同时删除所属图片；迟到下载不得复活已删除资料。 / Emplicit deletion only processes the specified CID and deletes the pictures belonging to it at the same time; late downloads are not allowed to revive the deleted data.
  Future<void> clear(String cidNumber) async {
    if (cidNumber.trim().isEmpty) return;
    final cid = _cid(cidNumber);
    CitizenProfileMediaCache._invalidate(cid);
    invalidateReads(cid);
    final changed = await UserIsar.instance.writeTxn((db) async {
      final removed = await db
          .collection<user_store.Profile>()
          .deleteByCidNumber(cid);
      await db.collection<user_store.Edit>().deleteByCidNumber(cid);
      final images = await db
          .collection<user_store.ProfileMedia>()
          .filter()
          .cidNumberEqualTo(cid)
          .deleteAll();
      return removed || images != 0;
    });
    if (changed) _notify(cid);
  }
}

@immutable
class CitizenProfileMediaSnapshot {
  const CitizenProfileMediaSnapshot({this.avatarPath, this.bannerPath});

  /// 当前展示的可再生临时文件，持久字节及归属只在UserIsar。 / The currently displayed renewable temporary files, persistent bytes and attribution are only available in UserIsar.
  final String? avatarPath;
  final String? bannerPath;
}

/// UserIsar资料图片唯一读写入口，按CID、用途、版本分条保存完整字节。 / The only read and write entrance of UserIsar data pictures saves complete bytes according to CID, purpose and version.
/// 网络、哈希和文件操作均在数据库事务外，普通read绝不联网。 / Network, hash and file operations are all outside the database transaction, and ordinary read will never be connected to the Internet.
class CitizenProfileMediaCache {
  CitizenProfileMediaCache({
    Future<Directory> Function()? supportDirectoryProvider,
    Future<Directory> Function()? temporaryDirectoryProvider,
  }) : _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ??
           supportDirectoryProvider ??
           getTemporaryDirectory;

  final Future<Directory> Function() _supportDirectoryProvider;
  final Future<Directory> Function() _temporaryDirectoryProvider;

  /// 与持久资料图片复用原大小边界，网络ImageProvider不能另建额度值。 / With the original size boundary of persistent data pictures, the network ImageProvider cannot build a separate quota value.
  static int maxBytesFor(String role) => _limit(role);
  static int _generation = 0;
  static final Map<String, int> _cidGenerations = {};
  static void _invalidate(String cid) =>
      _cidGenerations[cid] = (_cidGenerations[cid] ?? 0) + 1;
  static String _epoch(String cid) =>
      '$_generation-${_cidGenerations[cid] ?? 0}';
  static void _check(String cid, String epoch) {
    if (_epoch(cid) != epoch) throw StateError('用户资料已清除，拒绝迟到结果');
  }

  Future<void> clearCid(String cidNumber) async {
    final cid = _cid(cidNumber);
    _invalidate(cid);
    await UserIsar.instance.writeTxn((db) async {
      await db
          .collection<user_store.ProfileMedia>()
          .filter()
          .cidNumberEqualTo(cid)
          .deleteAll();
    });
    await _deleteExactTree(p.join((await _mediaRoot()).path, _cidHash(cid)));
    await _deleteExactTree(p.join((await _workRoot()).path, _cidHash(cid)));
    CitizenProfileCache._notify(cid);
  }

  /// AppLock先关闭并擦除UserIsar，再清除临时域；这里不重新打开数据库。 / AppLock closes and erases UserIsar first, and then clears the temporary domain; the database is not reopened here.
  /// 代次检查阻止此前下载或文件写入在擦除后复活用户图片。 / Substitute check to prevent previously downloaded or file writing to revive the user's picture after erasing.
  Future<void> closeAndDeleteAll() async {
    _generation++;
    await _deleteExactTree((await _mediaRoot()).path);
    await _deleteExactTree((await _workRoot()).path);
  }

  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async {
    if (profile.cidNumber == null || profile.cidNumber!.isEmpty) {
      return const CitizenProfileMediaSnapshot();
    }
    final cid = _cid(profile.cidNumber ?? '');
    final epoch = _epoch(cid);
    final avatar = await _readBest(profile, 'avatar', epoch);
    final banner = await _readBest(profile, 'banner', epoch);
    _check(cid, epoch);
    return CitizenProfileMediaSnapshot(avatarPath: avatar, bannerPath: banner);
  }

  /// 编辑成功已有原始字节，资料和图片同事务提交，不下载已持有的图片。 / After a successful edit, the original bytes are already available. Commit the profile and images in the same transaction without downloading images already held locally.
  Future<CitizenProfileMediaSnapshot> rememberSelected({
    required CitizenProfile profile,
    Uint8List? avatarBytes,
    Uint8List? bannerBytes,
  }) async {
    await const CitizenProfileCache().writeWithMedia(
      profile,
      avatarBytes: avatarBytes,
      bannerBytes: bannerBytes,
    );
    return read(profile);
  }

  /// 只由显式远端操作调用；下载有长度上限，失败保留已有数据库图片。 / Only called by explicit remote operation; there is an upper limit on the length of the download, and the existing database picture is retained if it fails.
  Future<CitizenProfileMediaSnapshot> refresh({
    required CitizenProfile profile,
    required String? avatarUrl,
    required String? bannerUrl,
    required http.Client client,
  }) async {
    final cid = _cid(profile.cidNumber ?? '');
    final epoch = _epoch(cid);
    for (final entry in {'avatar': avatarUrl, 'banner': bannerUrl}.entries) {
      final role = entry.key;
      final url = entry.value;
      if (_objectKey(profile, role) == null || url == null || url.isEmpty) {
        continue;
      }
      if (await _exact(profile, role) != null) continue;
      final uri = Uri.parse(url);
      if (uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw ArgumentError('资料图片地址必须使用HTTPS');
      }
      try {
        final request = http.Request('GET', uri)..followRedirects = false;
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          await response.stream.listen(null).cancel();
          continue;
        }
        final limit = _limit(role);
        if ((response.contentLength ?? 0) > limit) {
          await response.stream.listen(null).cancel();
          continue;
        }
        final output = BytesBuilder(copy: false);
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          if (output.length + chunk.length > limit) {
            throw const FormatException('资料图片超出大小限制');
          }
          output.add(chunk);
        }
        final row = _prepare(profile, role, output.takeBytes());
        final changed = await UserIsar.instance.writeTxn((db) async {
          _check(cid, epoch);
          return _put(db, row);
        });
        if (changed) CitizenProfileCache._notify(cid);
      } on Exception {
        // 下载失败不修改旧字节，不能由网络错误推断云端已删除。 / If the download fails, the old byte will not be modified, and the network error cannot infer that the cloud has been deleted.
      }
    }
    _check(cid, epoch);
    return read(profile);
  }

  static user_store.ProfileMedia _prepare(
    CitizenProfile profile,
    String role,
    Uint8List input,
  ) {
    final cid = _cid(profile.cidNumber ?? '');
    final key = _objectKey(profile, role);
    if (key == null || profile.profileAt < 0) {
      throw ArgumentError('资料图片缺少归属或版本');
    }
    // 复制后计算摘要，防止调用方修改缓冲区导致入库字节与哈希不一致。 / After copying, calculate the summary to prevent the caller from modifying the buffer, resulting in inconsistency between the database bytes and the hash.
    final bytes = Uint8List.fromList(input);
    if (bytes.isEmpty || bytes.length > _limit(role)) {
      throw const FormatException('资料图片大小无效');
    }
    _contentType(bytes);
    return user_store.ProfileMedia()
      ..cidNumber = cid
      ..mediaRole = role
      ..objectKey = key
      ..profileAt = profile.profileAt
      ..bodyHash = sha256.convert(bytes).toString()
      ..mediaBytes = bytes;
  }

  /// 已处于User写事务；调用方先在事务外校验字节，同版本只接受完全相同的内容。 / Already in the user write transaction; the caller first checks the byte outside the transaction, and only accepts exactly the same content in the same version.
  static Future<bool> _put(Isar db, user_store.ProfileMedia row) async {
    final previous = await db
        .collection<user_store.ProfileMedia>()
        .getByCidNumberMediaRoleProfileAt(
          row.cidNumber,
          row.mediaRole,
          row.profileAt,
        );
    if (previous != null) {
      if (previous.bodyHash != row.bodyHash ||
          previous.objectKey != row.objectKey ||
          previous.profileAt != row.profileAt ||
          !listEquals(previous.mediaBytes, row.mediaBytes)) {
        throw StateError('同一资料图片版本的内容冲突，保留原记录');
      }
      return false;
    }
    row.rowId = Isar.autoIncrement;
    await db.collection<user_store.ProfileMedia>().put(row);
    return true;
  }

  Future<user_store.ProfileMedia?> _exact(
    CitizenProfile profile,
    String role,
  ) async {
    final cid = _cid(profile.cidNumber ?? '');
    final row = await UserIsar.instance.read(
      (db) => db
          .collection<user_store.ProfileMedia>()
          .getByCidNumberMediaRoleProfileAt(cid, role, profile.profileAt),
    );
    if (row != null) {
      _validate(row, cid, role);
      if (row.objectKey != _objectKey(profile, role)) {
        throw StateError('同一资料版本的对象归属冲突');
      }
    }
    return row;
  }

  static void _validate(user_store.ProfileMedia row, String cid, String role) {
    if (row.cidNumber != cid ||
        row.mediaRole != role ||
        row.profileAt < 0 ||
        row.mediaBytes.isEmpty ||
        row.mediaBytes.length > _limit(role) ||
        sha256.convert(row.mediaBytes).toString() != row.bodyHash) {
      throw StateError('本地资料图片归属或完整性校验失败');
    }
    _contentType(row.mediaBytes);
  }

  Future<String?> _readBest(
    CitizenProfile profile,
    String role,
    String epoch,
  ) async {
    final cid = _cid(profile.cidNumber ?? '');
    if (_objectKey(profile, role) == null) return null;
    var row = await _exact(profile, role);
    // 刷新失败可显示同CID已有图片，但不把它登记为新版本下载成功。 / If the refresh fails, it can show the existing picture with the CID, but do not register it as the new version of the successful download.
    row ??= await UserIsar.instance.read(
      (db) => db
          .collection<user_store.ProfileMedia>()
          .filter()
          .cidNumberEqualTo(cid)
          .mediaRoleEqualTo(role)
          .profileAtLessThan(profile.profileAt, include: true)
          .sortByProfileAtDesc()
          .findFirst(),
    );
    if (row == null) return null;
    _validate(row, cid, role);
    _check(cid, epoch);
    final root = await _workRoot(create: true);
    final owner = await _directory(
      p.join(root.path, _cidHash(cid)),
      create: true,
    );
    final dir = await _directory(p.join(owner.path, epoch), create: true);
    final target = File(p.join(dir.path, '${row.mediaRole}_${row.rowId}'));
    Directory? staging;
    try {
      _check(cid, epoch);
      final type = await FileSystemEntity.type(target.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw StateError('资料临时文件不是普通文件');
      }
      if (type == FileSystemEntityType.notFound ||
          await target.length() != row.mediaBytes.length ||
          sha256.convert(await target.readAsBytes()).toString() !=
              row.bodyHash) {
        // 同一图片可被多个页面同时读取，用独立临时文件原子替换，避免显示半份字节。 / Multiple pages may read the same image concurrently; atomically replace it using a separate temporary file to prevent partially written bytes from being displayed.
        staging = await dir.createTemp('writing-');
        final temporary = File(p.join(staging.path, 'image'));
        await temporary.writeAsBytes(row.mediaBytes, flush: true);
        _check(cid, epoch);
        await temporary.rename(target.path);
      }
      _check(cid, epoch);
      return target.path;
    } catch (_) {
      if (_epoch(cid) != epoch && await target.exists()) await target.delete();
      rethrow;
    } finally {
      if (staging != null && await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  /// 安全擦除仍覆盖既有持久媒体目录；不读取、导入或改写旧格式。 / Secure erasure still covers the existing persistent media directory; does not read, import or rewrite the old format.
  Future<Directory> _mediaRoot() async {
    final parent = await _supportDirectoryProvider();
    final user = await _directory(p.join(parent.path, 'user'), create: false);
    return _directory(p.join(user.path, 'profile_media'), create: false);
  }

  Future<Directory> _workRoot({bool create = false}) async {
    final parent = await _temporaryDirectoryProvider();
    return _directory(
      p.join(parent.path, 'profile_media_work'),
      create: create,
    );
  }

  static Future<Directory> _directory(
    String path, {
    required bool create,
  }) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw StateError('资料媒体目录类型异常');
    }
    final dir = Directory(path);
    if (create && type == FileSystemEntityType.notFound) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<void> _deleteExactTree(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else if (type != FileSystemEntityType.notFound) {
      await File(path).delete();
    }
  }
}

String _cid(String value) {
  if (value.isEmpty ||
      value.trim() != value ||
      utf8.encode(value).length > 32) {
    throw ArgumentError('资料CID无效');
  }
  return value;
}

String _cidHash(String cid) => sha256.convert(utf8.encode(cid)).toString();
int _limit(String role) => switch (role) {
  'avatar' => 512 * 1024,
  'banner' => 1536 * 1024,
  _ => throw ArgumentError('资料媒体用途无效'),
};
String? _objectKey(CitizenProfile profile, String role) {
  _limit(role);
  final key = role == 'avatar' ? profile.avatarKey : profile.bannerKey;
  return key == null || key.trim().isEmpty ? null : key.trim();
}

/// 只接受现有选图链路输出的PNG/JPEG/WebP，类型不取自URL扩展名或响应声明。 / Only PNG/JPEG/WebP output by the existing picture selection link is accepted, and the type is not taken from the URL extension or response declaration.
String _contentType(List<int> bytes) {
  if (bytes.length >= 8 &&
      listEquals(bytes.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10])) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[2] == 255) {
    return 'image/jpeg';
  }
  if (bytes.length >= 12 &&
      ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
    return 'image/webp';
  }
  throw const FormatException('资料图片格式不支持');
}

// 计算头像背景摘要，申请上传授权并核对R2对象回执。 / Calculate the background summary of the avatar, apply for upload authorization and check the receipt of the R2 object.

class ProfileAssetResult {
  const ProfileAssetResult({required this.contentHash, required this.bytes});

  final String contentHash;
  final Uint8List bytes;
}

/// 头像/背景资产上传编排：算 sha256 → 申请授权 → PUT 字节 → 核对对象键并返回原摘要。 / Avatar/background asset upload arrangement: calculate sha256 → apply for authorization → PUT byte → check the object key and return the original summary.
/// 内容只进 R2，不上链。 / The content can only be entered into R2, not in the chain.
class ProfileAssetService {
  ProfileAssetService({
    SquareApiClient? client,
    Future<Uint8List> Function(Uint8List, int, int, int)? compress,
  }) : _assetClient = client ?? SquareApiClient(),
       _compress = compress ?? _compressWebp;
  final Future<Uint8List> Function(Uint8List, int, int, int) _compress;
  static Future<Uint8List> _compressWebp(
    Uint8List bytes,
    int width,
    int height,
    int quality,
  ) => FlutterImageCompress.compressWithList(
    bytes,
    minWidth: width,
    minHeight: height,
    quality: quality,
    format: CompressFormat.webp,
    keepExif: false,
  );

  final SquareApiClient _assetClient;

  Future<ProfileAssetResult> upload({
    required SquareSession session,
    required String uploadKind,
    required Uint8List bytes,
    required String contentType,
  }) async {
    if (!const {'avatar', 'banner'}.contains(uploadKind)) {
      throw const SquarePreflightException('资料图片类型无效', 'invalid_profile_kind');
    }
    final rules = MembershipAccess.resourceGate.profileMedia(
      _assetClient.baseUri.origin,
      session,
    );
    final maxBytes = rules?['${uploadKind}_bytes'];
    if (maxBytes is! int ||
        maxBytes <= 0 ||
        rules?['content_type'] != 'image/webp') {
      throw const SquarePreflightException(
        '资料媒体规格暂不可用，请稍后重试',
        'profile_media_unavailable',
      );
    }
    if (bytes.isEmpty) {
      throw const SquarePreflightException('资料图片不能为空', 'invalid_profile_media');
    }
    if (contentType != 'image/webp' || bytes.length > maxBytes) {
      final source = bytes;
      Uint8List? compressed;
      for (final quality in [75, 60, 45, 30]) {
        final candidate = await _compress(
          source,
          uploadKind == 'avatar' ? 1024 : 1920,
          uploadKind == 'avatar' ? 1024 : 720,
          quality,
        );
        if (candidate.isNotEmpty && candidate.length <= maxBytes) {
          compressed = candidate;
          break;
        }
      }
      if (compressed == null) {
        throw const SquarePreflightException(
          '资料图片压缩后仍超出上限',
          'profile_media_limit',
        );
      }
      bytes = compressed;
      contentType = 'image/webp';
    }
    await session.validateCurrent();
    final sha = sha256.convert(bytes).toString();
    final prepared = await _assetClient.prepareProfileAsset(
      session: session,
      uploadKind: uploadKind,
      contentType: contentType,
      byteSize: bytes.length,
      contentHash: sha,
    );
    await _assetClient.uploadProfileAsset(
      prepared.uploadUrl,
      bytes,
      contentType,
      session: session,
      objectKey: prepared.objectKey,
    );
    return ProfileAssetResult(contentHash: sha, bytes: bytes);
  }
}

// 从永久CID稳定派生缺失资料的展示值，不用于授权或持久资料。 / The display value of missing data derived from permanent CID stability is not used for authorization or persistent data.

/// 用户公开资料缺失时的唯一展示规则。 / The only display rule when the user's public information is missing.
///
/// 默认昵称、头像和背景由永久 CID 稳定派生；无 CID 的访客才用当前账户兜底。 / Derive stable default nicknames, avatars, and backgrounds from the permanent CID; only guests without a CID fall back to the current account.
/// 这些展示值不持久化、不上传，也不参与身份或权限判断。 / These display values are not persistent, uploaded, and do not participate in identity or permission judgment.
class ProfilePresentation {
  const ProfilePresentation._({
    required this.identityKey,
    required this.fallbackName,
    required this.avatarAsset,
    required this.bannerAsset,
  });

  /// 永久 CID；仅未注册访客允许传当前 `account_id` 作为稳定兜底。 / The permanent CID; only unregistered guests may supply the current account_id as a stable fallback.
  final String identityKey;
  final String fallbackName;
  final String avatarAsset;
  final String bannerAsset;

  static final RegExp _addressLikePattern = RegExp(
    r'^[1-9A-HJ-NP-Za-km-z]{40,64}$',
  );

  static const List<String> _namePrefixes = <String>[
    '晨光',
    '青松',
    '星河',
    '云海',
    '远山',
    '清风',
    '春雨',
    '秋叶',
    '白露',
    '暖阳',
    '碧海',
    '长空',
    '新月',
    '流云',
    '萤火',
    '曙光',
    '南风',
    '北辰',
    '夏木',
    '冬雪',
  ];

  static const List<String> _nameSuffixes = <String>[
    '旅人',
    '行者',
    '朋友',
    '伙伴',
    '邻居',
    '来客',
    '信使',
    '守望者',
    '探索者',
    '漫游者',
    '远客',
    '听风者',
    '逐光者',
    '观星者',
    '寻路者',
    '拾光者',
    '筑梦者',
    '摆渡人',
    '追云者',
    '望山人',
  ];

  /// 用户指定的本地图片池；头像和背景共用资源，但按不同盐值选图。 / User-specified local picture pool; avatars and backgrounds share resources, but select pictures according to different salt values.
  static const List<String> assets = <String>[
    'packages/citizen_assets/profiles/xiserge-silver-gull-7787328_1280.jpg',
    'packages/citizen_assets/profiles/paul_reuss-patagonia-10020972_1280.jpg',
    'packages/citizen_assets/profiles/anneef-meadow-10272037_1280.jpg',
    'packages/citizen_assets/profiles/arweltatty-lonely-tree-10293271_1280.jpg',
    'packages/citizen_assets/profiles/ahmetyuksek-prague-10204909_1280.jpg',
    'packages/citizen_assets/profiles/bluestone-canadian-rockies-9855618_1280.jpg',
    'packages/citizen_assets/profiles/wal_172619-ferris-wheel-10340490_1280.jpg',
    'packages/citizen_assets/profiles/nunziog666-lake-10349715_1280.jpg',
    'packages/citizen_assets/profiles/wj_y2017fufu-mountain-9784922_1280.jpg',
    'packages/citizen_assets/profiles/nunziog666-banff-10349707_1920.jpg',
    'packages/citizen_assets/profiles/couleur-tomatoes-10368988_1280.jpg',
  ];

  factory ProfilePresentation.forIdentityKey(String identityKey) {
    identityKey = identityKey.trim();
    // 空身份键只用于页面尚未完成加载时的稳定占位，不代表真实用户。 / The empty identity key is only used for stable place occupation when the page has not been loaded, and does not represent real users.
    final seed = identityKey.isEmpty
        ? 'citizenapp-default-profile'
        : identityKey;
    final namePrefix = _stableHash(seed, 0x4e414d45) % _namePrefixes.length;
    final nameSuffix = _stableHash(seed, 0x4e49434b) % _nameSuffixes.length;
    final avatarIndex = _stableHash(seed, 0x41564154) % assets.length;
    var bannerIndex = _stableHash(seed, 0x42414e4e) % assets.length;
    if (bannerIndex == avatarIndex) {
      bannerIndex = (bannerIndex + 1) % assets.length;
    }
    return ProfilePresentation._(
      identityKey: identityKey,
      fallbackName: '${_namePrefixes[namePrefix]}${_nameSuffixes[nameSuffix]}',
      avatarAsset: assets[avatarIndex],
      bannerAsset: assets[bannerIndex],
    );
  }

  /// 公开昵称唯一真源是 `display_name`；缺失时使用稳定默认昵称。 / The only true source of the public nickname is `display_name`; if it is missing, use a stable default nickname.
  ///
  /// 本机钱包名不得传入本方法。任何账户本身或截断账户也不会被接受为昵称。 / The name of the wallet of this machine shall not be transmitted to this method. Any account itself or truncated account will not be accepted as a nickname.
  String resolveDisplayName({String? publicName}) {
    final normalized = publicName?.trim() ?? '';
    if (normalized.isNotEmpty && !_isIdentityOrAccountDerived(normalized)) {
      return normalized;
    }
    return fallbackName;
  }

  bool _isIdentityOrAccountDerived(String candidate) {
    if (isCitizenAccountId(candidate) ||
        _addressLikePattern.hasMatch(candidate)) {
      return true;
    }
    if (identityKey.isEmpty) return false;
    if (candidate == identityKey) return true;
    if (identityKey.length <= 12) return false;
    final prefix = identityKey.substring(0, 6);
    final suffix = identityKey.substring(identityKey.length - 6);
    return candidate == '$prefix...$suffix' || candidate == '$prefix…$suffix';
  }

  /// FNV-1a 32 位哈希只用于稳定分桶，不承担密码学安全职责。 / FNV-1a 32-bit hash is only used to stabilize the bucket and does not bear the responsibility of cryptographic security.
  static int _stableHash(String value, int salt) {
    var hash = (0x811c9dc5 ^ salt) & 0xffffffff;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash & 0x7fffffff;
  }
}

// 编辑本人公开资料、头像和背景。 / Edit my public information, avatar and background.

// 编辑本人公开昵称、签名、头像及背景并提交资料更新。 / Edit your own nickname, signature, avatar and background and submit information updates.

/// 编辑本人公开资料：公开昵称 + 签名 + 头像 + 背景。 / Edit my public information: public nickname + signature + avatar + background.
///
/// 公开昵称唯一真源是按 `cid_number` 寻址的 `display_name`；本机钱包名只是 / The only true source of the public nickname is `display_name` addressed by `cid_number`; the name of the local wallet is only
/// 钱包标签，本页不得读取或修改它。 / Wallet label, this page is not allowed to read or modify it.
/// 头像/背景上传到 R2（不上链），保存时随 `PUT /user/profile` 提交内容哈希。 / The avatar/background is uploaded to R2 (not on the chain), and the content is submitted with `PUT /user/profile` when saving.
class CitizenProfileEditPage extends StatefulWidget {
  const CitizenProfileEditPage({
    super.key,
    required this.cidNumber,
    this.initialProfile,
    this.api,
    this.cache,
    this.sessionProvider,
    this.assetService,
    this.imagePicker,
  });

  /// 主页身份主键 cid_number（默认头像/背景的稳定派生种子，也是资料寻址主键）。 / The main key of the home page identity is cid_number (the stable derived seed of the default avatar/background, which is also the primary key of data addressing).
  final String cidNumber;
  final CitizenProfile? initialProfile;
  final CitizenProfileApi? api;
  final CitizenProfileCache? cache;
  final SquareSessionProvider? sessionProvider;
  final ProfileAssetService? assetService;
  final ImagePicker? imagePicker;

  @override
  State<CitizenProfileEditPage> createState() => _CitizenProfileEditPageState();
}

class _PendingImage {
  const _PendingImage({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

class _CitizenProfileEditPageState extends State<CitizenProfileEditPage> {
  static const int _displayNameMax = 40;
  static const int _bioMax = 160;

  // 与现有服务端一致按UTF-16计长；只校验，不截断表情或改写输入法组合区。 / Consistent with the existing server, it is calculated according to UTF-16; only verify, do not truncate the expression or rewrite the input method combination area.
  String? _bioError(String bio) =>
      bio.length > _bioMax ? '个性签名长度超过$_bioMax，请缩短后保存' : null;

  late final CitizenProfileApi _api;
  late final CitizenProfileCache _cache;
  late final SquareSessionProvider _sessionProvider;
  late final ProfileAssetService _assetService;
  late final ImagePicker _imagePicker;
  late final TextEditingController _nameController;
  late final TextEditingController _bioController;

  _PendingImage? _pendingAvatar;
  _PendingImage? _pendingBanner;
  CitizenProfileMediaSnapshot _media = const CitizenProfileMediaSnapshot();
  CitizenProfile? _savedRemotely;
  bool _saving = false;
  bool _dependenciesReady = false;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? CitizenProfileApi();
    _cache = widget.cache ?? const CitizenProfileCache();
    _assetService = widget.assetService ?? ProfileAssetService();
    _imagePicker = widget.imagePicker ?? ImagePicker();
    // 公开昵称只从资料真源预填；空资料使用稳定默认昵称，不读取本机钱包标签。 / The public nickname is only pre-filled from the real source of the data; the blank data uses a stable default nickname and does not read the local wallet label.
    _nameController = TextEditingController(
      text: widget.initialProfile?.displayName ?? '',
    );
    _bioController = TextEditingController(
      text: widget.initialProfile?.profileBio ?? '',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _dependenciesReady = true;
    _loadLocalMedia();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  Future<void> _loadLocalMedia() async {
    final profile = widget.initialProfile;
    if (profile == null) return;
    try {
      final local = await CitizenProfileMediaCache().read(profile);
      if (mounted) setState(() => _media = local);
    } catch (_) {
      /* 缺失时保持占位，编辑页不自动下载。 / When missing, keep the placeholder, and the editing page will not be downloaded automatically. */
    }
  }

  Future<void> _pickImage(bool isAvatar) async {
    try {
      final picked = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: isAvatar ? 1024 : 1920,
        maxHeight: isAvatar ? 1024 : 720,
        imageQuality: isAvatar ? 70 : 75,
      );
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      final pending = _PendingImage(
        bytes: bytes,
        contentType: _contentTypeForPath(picked.path),
      );
      setState(() {
        if (isAvatar) {
          _pendingAvatar = pending;
        } else {
          _pendingBanner = pending;
        }
      });
    } on Exception catch (error) {
      _snack('选择图片失败：$error');
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final pending = await _cache.readUpdate(widget.cidNumber);
      // 同页已持有成功回执时，只重试本地收尾；重新进入则先核对云端事实。 / If the current page already holds a successful receipt, retry local completion only; when reopening the page, first verify the cloud facts.
      if (pending?.jobState == 'confirmed' &&
          _savedRemotely != null &&
          _cache.updateMatches(pending!, _savedRemotely!)) {
        await _saveLocal();
        return;
      }
      if (pending == null) {
        final error = _bioError(_bioController.text);
        if (error != null) {
          _snack(error);
          return;
        }
      }
      final session = await _sessionProvider.ensureSession();
      if (session == null) {
        _snack('请先在「我的 → 我的钱包」创建热钱包');
        return;
      }
      if (session.cidNumber != widget.cidNumber || !session.isUsable) {
        throw StateError('资料修改身份已变化');
      }
      if (pending != null) {
        // 重启后先读取远端事实；未能证明成功时不自动重放PUT。 / After restarting, read the remote fact first; if it fails to prove success, the PUT will not be automatically replayed.
        final remote = await _api.fetchProfile(
          widget.cidNumber,
          session: session,
        );
        if (_cache.updateMatches(pending, remote)) {
          await _cache.confirmUpdate(remote);
          await _saveLocal();
          return;
        }
        if (!mounted) return;
        final resume = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(Language.of(context).uiRevertLastModification),
            content: Text(Language.of(context).uiTheRemoteDataIs),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(Language.of(context).uiContinueToSave),
              ),
            ],
          ),
        );
        if (resume != true) return;
        final request = Map<String, String>.from(
          jsonDecode(pending.requestData) as Map,
        );
        // 用户确认恢复后重传原始已规范化图片，不能假设旧R2媒体仍存在。 / After the user confirms the recovery, the original standardized picture will be retransmitted. It cannot be assumed that the old R2 media still exists.
        for (final role in ['avatar', 'banner']) {
          final hash = request['${role}_hash'];
          if (hash == null || hash.isEmpty) continue;
          final bytes = role == 'avatar'
              ? pending.avatarBytes
              : pending.bannerBytes;
          if (bytes.isEmpty) {
            throw const SquarePreflightException(
              '原图片不完整，无法恢复上次保存',
              'profile_media_missing',
            );
          }
          final asset = await _assetService.upload(
            session: session,
            uploadKind: role,
            bytes: Uint8List.fromList(bytes),
            contentType: 'image/webp',
          );
          if (asset.contentHash != hash) {
            throw const SquarePreflightException(
              '恢复图片内容与原修改不一致',
              'profile_media_mismatch',
            );
          }
        }
        final updated = await _sendUpdate(session, request);
        await _cache.confirmUpdate(updated);
        _savedRemotely = updated;
        await _saveLocal();
        return;
      }

      String? avatarHash;
      if (_pendingAvatar != null) {
        final result = await _assetService.upload(
          session: session,
          uploadKind: 'avatar',
          bytes: _pendingAvatar!.bytes,
          contentType: _pendingAvatar!.contentType,
        );
        _pendingAvatar = _PendingImage(
          bytes: result.bytes,
          contentType: 'image/webp',
        );
        avatarHash = result.contentHash;
      }

      String? bannerHash;
      if (_pendingBanner != null) {
        final result = await _assetService.upload(
          session: session,
          uploadKind: 'banner',
          bytes: _pendingBanner!.bytes,
          contentType: _pendingBanner!.contentType,
        );
        _pendingBanner = _PendingImage(
          bytes: result.bytes,
          contentType: 'image/webp',
        );
        bannerHash = result.contentHash;
      }

      final nickname = _nameController.text.trim();
      final request = <String, String>{
        'display_name': nickname,
        'profile_bio': _bioController.text.trim(),
        'avatar_hash': ?avatarHash,
        'banner_hash': ?bannerHash,
      };
      await _cache.prepareUpdate(
        widget.cidNumber,
        request: request,
        avatarBytes: _pendingAvatar?.bytes,
        bannerBytes: _pendingBanner?.bytes,
      );
      final updated = await _sendUpdate(session, request);

      // 远端成功后保留响应；本地失败时只重试本地事务，不再次上传或修改远端。 / Retain the response after remote success. If local work fails, retry only the local transaction; do not upload again or modify the remote data again.
      await _cache.confirmUpdate(updated);
      _savedRemotely = updated;
      await _saveLocal();
    } on SquarePreflightException catch (error) {
      if (mounted) {
        _snack(error.message);
      }
    } on SquareApiException catch (error) {
      if (!mounted) return;
      _snack(error.message);
    } catch (_) {
      if (!mounted) return;
      _snack(
        _savedRemotely == null ? '保存未完成，点击保存可恢复上次修改' : '远端已保存，本机收尾未完成，点击保存可恢复',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 远端成功后的本地收尾只提交一次资料和图片，失败保持页面供重试。 / After remote success, local completion commits the profile and images only once; on failure, keep the page available for retry.
  Future<CitizenProfile> _sendUpdate(
    SquareSession session,
    Map<String, String> request,
  ) {
    // 已准备请求的恢复也执行相同校验，不把超限正文再次发送给服务端。 / The recovery that has been prepared to be requested will also perform the same verification, and the over-limit text will not be sent to the server again.
    final error = _bioError(request['profile_bio'] ?? '');
    if (error != null) {
      throw SquarePreflightException(error, 'profile_field_too_long');
    }
    return _api.updateProfile(
      session: session,
      displayName: request['display_name'],
      profileBio: request['profile_bio'],
      avatarHash: request['avatar_hash'],
      bannerHash: request['banner_hash'],
    );
  }

  Future<void> _saveLocal() async {
    final profile = await _cache.finishUpdate(widget.cidNumber);
    if (mounted) Navigator.of(context).pop(profile);
  }

  void _snack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  String _contentTypeForPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  @override
  Widget build(BuildContext context) {
    final avatarKey = widget.initialProfile?.avatarKey;
    final bannerKey = widget.initialProfile?.bannerKey;
    final defaults = ProfilePresentation.forIdentityKey(widget.cidNumber);
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiEditProfile),
        centerTitle: true,
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? SizedBox(
                    width: AppLayout.scaled(context, 18),
                    height: AppLayout.scaled(context, 18),
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
      body: IgnorePointer(
        ignoring: _saving || _savedRemotely != null,
        child: ListView(
          padding: EdgeInsets.all(AppLayout.scaled(context, 16)),
          children: [
            _AssetRow(
              label: '背景',
              width: double.infinity,
              height: AppLayout.scaled(context, 120),
              radius: AppTheme.radiusMd,
              preview: _pendingBanner?.bytes,
              imagePath: _media.bannerPath,
              userImageSet: bannerKey != null,
              fallbackAsset: defaults.bannerAsset,
              onTap: () => _pickImage(false),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            _AssetRow(
              label: '头像',
              width: AppLayout.scaled(context, 84),
              height: AppLayout.scaled(context, 84),
              radius: AppLayout.scaled(context, 16),
              preview: _pendingAvatar?.bytes,
              imagePath: _media.avatarPath,
              userImageSet: avatarKey != null,
              fallbackAsset: defaults.avatarAsset,
              onTap: () => _pickImage(true),
            ),
            SizedBox(height: AppLayout.scaled(context, 20)),
            TextField(
              controller: _nameController,
              maxLength: _displayNameMax,
              decoration: InputDecoration(
                labelText: Language.of(context).uiPublicNickname,
                hintText: Language.of(context).uiGiveYourselfAName,
              ),
            ),
            SizedBox(height: AppLayout.scaled(context, 16)),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _bioController,
              builder: (context, value, child) => TextField(
                controller: _bioController,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: Language.of(context).bio,
                  alignLabelWithHint: true,
                  counterText: '${value.text.length}/$_bioMax',
                  errorText: _bioError(value.text),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssetRow extends StatelessWidget {
  const _AssetRow({
    required this.label,
    required this.width,
    required this.height,
    required this.radius,
    required this.preview,
    required this.imagePath,
    required this.userImageSet,
    required this.fallbackAsset,
    required this.onTap,
  });

  final String label;
  final double width;
  final double height;
  final double radius;
  final Uint8List? preview;
  final String? imagePath;
  final bool userImageSet;
  final String fallbackAsset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 15),
            color: AppTheme.textPrimary,
          ),
        ),
        const Spacer(),
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Container(
            width: width == double.infinity ? 200 : width,
            height: height,
            decoration: BoxDecoration(
              color: AppTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: AppTheme.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: _buildContent(context),
          ),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    final bytes = preview;
    if (bytes != null) {
      return Image.memory(bytes, fit: BoxFit.cover);
    }
    final path = imagePath;
    if (path != null && File(path).existsSync()) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            Center(child: Text(Language.of(context).couldNotReadThe74)),
      );
    }
    if (userImageSet) {
      return Center(child: Text(Language.of(context).theImageHasNot));
    }
    return _fallback();
  }

  Widget _fallback() {
    return Image.asset(fallbackAsset, fit: BoxFit.cover);
  }
}

// 分页展示关注、关注者及互关列表。

// 分页展示关注、关注者或互关，连接统一用户主页入口。 / Paging shows followers, followers or mutual connections, and connects to the entrance of the unified user's homepage.

enum FollowsType {
  following('关注', 'following'),
  followers('关注者', 'followers'),
  mutualFollowing('互关', 'mutual_following');

  const FollowsType(this.label, this.workerValue);

  final String label;
  final String workerValue;
}

/// 关注、关注者和互关列表页。列表项为身份主键 cid_number；缺少公开资料时仍使用与主页 / Follow, follower and mutual list page. The list item is the identity primary key cid_number; when there is no public information, it is still used with the home page.
/// 一致的稳定默认昵称和头像，身份号显示在副标题，点击进入唯一用户主页。 / Consistent and stable default nicknames and avatars, the identity number is displayed in the subtitle, and click to enter the unique user's homepage.
class FollowsListPage extends StatefulWidget {
  const FollowsListPage({
    super.key,
    required this.cidNumber,
    required this.type,
    required this.session,
    this.api,
  });

  /// 被查看列表的所有者身份主键 cid_number（三类关系均按 cid 拉取）。 / The primary key of the owner's identity of the viewed list is cid_number (all three types of relationships are pulled by cid).
  final String cidNumber;
  final FollowsType type;
  final SquareSession session;
  final CitizenProfileApi? api;

  @override
  State<FollowsListPage> createState() => _FollowsListPageState();
}

class _FollowsListPageState extends State<FollowsListPage> {
  late final CitizenProfileApi _api;
  final List<SquareFollowEntry> _entries = [];
  final Map<String, CitizenProfile> _profiles = <String, CitizenProfile>{};
  String? _followsCursor;
  bool _followsLoading = false;
  bool _followsDone = false;
  bool _followsFailedFirst = false;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? CitizenProfileApi();
    MembershipRevision.instance.listenable.addListener(_onMembershipChanged);
    _followsLoadFirst();
  }

  @override
  void dispose() {
    MembershipRevision.instance.listenable.removeListener(_onMembershipChanged);
    super.dispose();
  }

  /// 当前列表可见 CID 的会员镜像变化时只重取该行公开资料。 / The current list shows that when the member mirror of CID changes, only the public information of the line is re-retained.
  void _onMembershipChanged() {
    final event = MembershipRevision.instance.listenable.value;
    if (!mounted || event == null) return;
    final matching = _entries
        .where((entry) => entry.peerCid == event.cidNumber)
        .toList(growable: false);
    if (matching.isEmpty) return;
    _profiles.remove(event.cidNumber);
    unawaited(_loadProfiles(matching));
  }

  Future<void> _followsLoadFirst() async {
    setState(() {
      _followsLoading = true;
      _followsFailedFirst = false;
    });
    try {
      final page = await _api.fetchFollows(
        widget.cidNumber,
        type: widget.type.workerValue,
        limit: 20,
        session: widget.session,
      );
      if (!mounted) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(page.entries);
        _followsCursor = page.nextCursor;
        _followsDone = page.nextCursor == null;
        _followsLoading = false;
      });
      unawaited(_loadProfiles(page.entries));
    } on Exception {
      if (!mounted) return;
      setState(() {
        _followsLoading = false;
        _followsFailedFirst = _entries.isEmpty;
      });
    }
  }

  Future<void> _followsLoadMore() async {
    if (_followsLoading || _followsDone || _followsCursor == null) return;
    setState(() => _followsLoading = true);
    try {
      final page = await _api.fetchFollows(
        widget.cidNumber,
        type: widget.type.workerValue,
        limit: 20,
        cursor: _followsCursor,
        session: widget.session,
      );
      if (!mounted) return;
      setState(() {
        _entries.addAll(page.entries);
        _followsCursor = page.nextCursor;
        _followsDone = page.nextCursor == null;
        _followsLoading = false;
      });
      unawaited(_loadProfiles(page.entries));
    } on Exception {
      if (!mounted) return;
      setState(() => _followsLoading = false);
    }
  }

  bool _followsOnScroll(ScrollNotification notification) {
    if (notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - 300) {
      _followsLoadMore();
    }
    return false;
  }

  /// 关注关系接口只返回目标身份主键 peer_cid；公开资料按当前分页并行补齐（按 cid 拉、 / The attention relationship interface only returns the primary key peer_cid of the target identity; the public information is supplemented in parallel according to the current paging (press cid to pull,
  /// 按 cid 去重）。单个资料失败时保留稳定本地默认展示，不阻塞列表及其他用户。 / Re-weight according to cid). When a single data fails, it retains a stable local default display and does not block the list and other users.
  Future<void> _loadProfiles(List<SquareFollowEntry> entries) async {
    await Future.wait(
      entries.map((entry) async {
        if (_profiles.containsKey(entry.peerCid)) return;
        try {
          final profile = await _api.fetchCard(
            entry.peerCid,
            session: widget.session,
          );
          _profiles[entry.peerCid] = profile;
        } on Exception {
          // 公开资料不可用时由 ProfilePresentation 稳定兜底。 / Use ProfilePresentation's stable fallback when the public profile is unavailable.
        }
      }),
    );
    if (mounted) setState(() {});
  }

  void _openProfile(String cidNumber) {
    unawaited(
      UserProfilePage.open(
        context,
        UserProfilePage(
          cidNumber: cidNumber,
          isSelf: false,
          initialProfile: _profiles[cidNumber],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.type.label), centerTitle: true),
      body: Stack(
        children: [
          Positioned.fill(child: _body()),
          if (_followsLoading)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                key: const ValueKey('follows-load-progress'),
                minHeight: AppLayout.scaled(context, 2),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_followsLoading && _entries.isEmpty) {
      return Center(
        child: Text(
          Language.of(context).uiReadingTheFollowingRelationship,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_followsFailedFirst) {
      return Center(
        child: Text(
          Language.of(context).uiLoadingFailedPleaseGo,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      );
    }
    if (_entries.isEmpty) {
      return Center(
        child: Text(switch (widget.type) {
          FollowsType.following => '还没有关注任何人',
          FollowsType.followers => '还没有关注者',
          FollowsType.mutualFollowing => '还没有互关用户',
        }, style: const TextStyle(color: AppTheme.textTertiary)),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _followsOnScroll,
      child: ListView.separated(
        itemCount: _entries.length + (_followsLoading ? 1 : 0),
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          if (index >= _entries.length) {
            return Padding(
              padding: EdgeInsets.symmetric(
                vertical: AppLayout.scaled(context, 12),
              ),
              child: LinearProgressIndicator(
                key: const ValueKey('follows-more-progress'),
                minHeight: AppLayout.scaled(context, 2),
              ),
            );
          }
          final entry = _entries[index];
          final profile = _profiles[entry.peerCid];
          final presentation = ProfilePresentation.forIdentityKey(
            entry.peerCid,
          );
          final avatarKey = profile?.avatarKey;
          return ListTile(
            leading: ProfileAvatar(
              seed: entry.peerCid,
              size: AppLayout.scaled(context, 42),
              imageUrl: avatarKey == null ? null : _api.cardMediaUrl(avatarKey),

              cidLevel: profile?.cidLevel,
              memberUser: profile?.userIdentity,
              resolveMemberUser: true,
              memberLevel: profile?.memberLevel,
              membergateActive: profile?.membergateActive ?? false,
            ),
            title: Text(
              presentation.resolveDisplayName(publicName: profile?.displayName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(entry.peerCid),
            trailing: Icon(
              Icons.chevron_right,
              size: AppLayout.scaled(context, 20),
            ),
            onTap: () => _openProfile(entry.peerCid),
          );
        },
      ),
    );
  }
}

// 展示用户主页、头部、头像、用户码及关系操作。 / Display the user's homepage, header, avatar, user code and relationship operation.

// 按当前身份和访问结果呈现用户主页、分类内容及关系操作。 / Present the user's homepage, classified content and relationship operation according to the current identity and access results.

/// 推特式用户主页。 / Twitter-style user homepage.
///
/// 折叠虚化头部 + 圆角方形头像/背景 + 认证勾 + 展示名/地址/签名/计数 + / Folding boke head + rounded square avatar/background + authentication check + display name/address/signature/count +
/// 三图标（本人 通知/聊天/关注 · 他人 关注/消息）+ ⋮（用户码/编辑资料）+ / Three icons (personal notification/chat/follow · others follow/message) + ⋮ (user code/edit data) +
/// 公文/竞选/视频/文章四个互斥 Tab（“公文”底层仍为 posts）。身份主键 = CID 号 / Official document/election/video/article four mutually exclusive Tab (the bottom of "official document" is still posts). Identity primary key = CID number
/// （cid_number）。重访先展示同一浏览者上次获准读取的资料，后台重新检查访问权限和版本。
/// 关注复用登录 session 静默签名；资料远端存储不上链。链上订阅/私信/ / Pay attention to the reuse of login session and silent signature; the data is not stored on the chain. On-chain subscription/private message/
/// 用户码读取公民 App 注册时保存的码。注销使用当前服务端会话。
class UserProfilePage extends StatefulWidget {
  /// 导航前准备本地资料。服务端会话在首帧之后准备。
  static Future<void> open(BuildContext context, UserProfilePage page) async {
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return;
    final security = context.read<AccountSecurityService?>();
    final revision = security?.revision.value;
    final snapshot = page.isSelf
        ? null
        : await _readOpeningSnapshot(context, page);
    if (!context.mounted ||
        route?.isCurrent == false ||
        security?.revision.value != revision) {
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: RouteSettings(arguments: _ProfileOpening(snapshot)),
        builder: (_) => page,
      ),
    );
  }

  static Future<_VisitedProfileSnapshot?> _readOpeningSnapshot(
    BuildContext context,
    UserProfilePage page,
  ) async {
    final currentUser =
        page.currentUserContext ?? context.read<CurrentUserContext?>();
    final levels =
        context.read<AvatarMemberLevels?>() ?? MembershipAccess.avatarLevels;
    final chain = context.read<ChainDataService?>();
    try {
      final binding = (await currentUser?.resolve())?.binding;
      final viewer = binding?.userIdentity;
      if (binding == null ||
          viewer == null ||
          viewer.cidNumber == page.cidNumber) {
        return null;
      }
      final cache = page.cache ?? const CitizenProfileCache();
      final profile = await cache._readVisited(
        viewer,
        binding.accountId,
        page.cidNumber,
      );
      final owner = profile?.userIdentity;
      if (profile == null ||
          owner == null ||
          page.contactIdentity != null && page.contactIdentity != owner) {
        return null;
      }
      final live = chain?.snapshot;
      final snapshot =
          live != null &&
              live.genesisHash == owner.genesisHash &&
              live.accountId == binding.accountId &&
              live.citizens.containsKey(owner.cidNumber)
          ? Future.value(live)
          : IsarChainDataStore()
                .read(owner.genesisHash, binding.accountId)
                .onError((_, _) => null);
      final (media, chainSnapshot, _) = await (
        (page.mediaCache ?? CitizenProfileMediaCache())
            .read(profile)
            .onError((_, _) => const CitizenProfileMediaSnapshot()),
        snapshot,
        levels.restore(viewer, binding.accountId),
      ).wait;
      return _VisitedProfileSnapshot(
        profile,
        media,
        chainSnapshot?.identityBadgeLevel(owner.cidNumber),
        levels.view(viewer, binding.accountId, owner),
      );
    } on Object {
      return null;
    }
  }

  static const _membershipAccessMessage = '查看他人主页需要有效会员';

  static String _accessMessage(Object error) => switch (error) {
    SquareApiException(
      statusCode: 403,
      errorCode: 'profile_membergate_required',
    ) => _membershipAccessMessage,
    SquareApiException(
      statusCode: 403,
      errorCode: 'profile_private' ||
          'profile_followers_required' ||
          'profile_mutual_required',
    ) =>
      '用户尚未开放主页访问，请稍后重试。',
    SquareApiException(statusCode: 404, errorCode: 'user_not_found') =>
      '用户主页暂不可用',
    _ => '内容加载失败，请下拉刷新',
  };

  static void _logAccessFailure(Object error) {
    if (error case SquareApiException(statusCode: 403, :final errorCode)) {
      AppLog.failure(stage: 'profile_access', statusCode: 403, code: errorCode);
    }
  }

  static bool _privacyDenied(Object error) =>
      error is SquareApiException &&
      (error.statusCode == 403 &&
              const [
                'profile_private',
                'profile_followers_required',
                'profile_mutual_required',
              ].contains(error.errorCode) ||
          error.statusCode == 404 && error.errorCode == 'user_not_found');

  const UserProfilePage({
    super.key,
    required this.cidNumber,
    required this.isSelf,
    this.initialProfile,
    this.initialCidLevel,
    this.contactIdentity,
    this.initialProfileMedia,
    this.api,
    this.profileContent,
    this.cache,
    this.mediaCache,
    this.sessionProvider,
    this.subscriptionService,
    this.initialMembershipDecision,
    this.initialMembershipState,
    this.onOpenDirectChat,
    this.currentUserContext,
    this.isCurrentAccount,
    this.badgeSnapshotStore,
  });

  /// 主页身份主键 = CID 号（cid_number）。资料/关注/帖子全按此 cid 寻址。 / Home page identity primary key = CID number (cid_number). All information/follow/posts are located according to this cid.
  final String cidNumber;

  /// 本人主页（可编辑资料）还是他人主页。 / My homepage (editable information) or someone else's homepage.
  final bool isSelf;
  final ServiceUserIdentity? contactIdentity;

  /// 当前浏览者账户加载器（测试可注入）；默认取本机默认热钱包地址。 / Current browser account loader (test can be injected); default to the default hot wallet address of the local machine.
  /// 用于判定「他人视角看的其实是自己账户」时把动作按钮置灰。 / It is used to turn the action button gray when determining that "other people's perspective is actually your own account".

  /// 首屏可选注入的资料（缓存或上层已拉到的）。 / The first screen can select the injected data (cached or the upper layer has been pulled).
  final CitizenProfile? initialProfile;
  final String? initialCidLevel;
  final CitizenProfileMediaSnapshot? initialProfileMedia;

  /// 数据入口，测试可注入替身。 / Data entry, the test can be injected into the double.
  final CitizenProfileApi? api;
  final UserProfileContent Function(CitizenProfileApi api)? profileContent;
  final CitizenProfileCache? cache;
  final CitizenProfileMediaCache? mediaCache;
  final SquareSessionProvider? sessionProvider;
  final SubscriptionService? subscriptionService;

  /// 可选的已确认会员展示，空值表示尚未核验。
  final MembershipDisplayDecision? initialMembershipDecision;
  final SquareMembershipState? initialMembershipState;

  /// 私聊入口，测试可注入 spy；默认交给本地 chat。 / Private chat entrance, the test can be injected spy; by default, it is given to the local chat.
  final DirectChatOpener? onOpenDirectChat;
  final CurrentUserContext? currentUserContext;
  final Future<bool> Function(String accountId)? isCurrentAccount;

  /// 仅用于核对本人缓存展示，不能恢复绑定或授予业务操作资格。 / It is only used to check the cache display of the person, and cannot restore binding or grant business operation qualifications.
  final IdentityBadgeSnapshotStore? badgeSnapshotStore;

  @override
  State<UserProfilePage> createState() => _UserProfilePageState();
}

enum _SelfStatus { other, cached, verified }

class _ProfileOpening {
  const _ProfileOpening(this.snapshot);
  final _VisitedProfileSnapshot? snapshot;
}

class _VisitedProfileSnapshot {
  const _VisitedProfileSnapshot(
    this.profile,
    this.media,
    this.cidLevel,
    this.membership,
  );
  final CitizenProfile profile;
  final CitizenProfileMediaSnapshot media;
  final String? cidLevel;
  final AvatarMemberLevel? membership;
}

class _UserProfilePageState extends State<UserProfilePage> {
  /// 顶部头图高度（不含状态栏）。 / The height of the top header (excluding the status bar).
  static const double _bannerHeight = 128;

  late final CitizenProfileApi _api;
  UserProfileContent? _profileContent;
  late final CitizenProfileCache _cache;
  late final CitizenProfileMediaCache _mediaCache;
  late final SquareSessionProvider _sessionProvider;
  SubscriptionService? _subscriptionService;
  late final DirectChatOpener _directChat;
  CitizenProfile? _profile;
  CitizenProfileMediaSnapshot _profileMedia =
      const CitizenProfileMediaSnapshot();
  SquareSession? _session;
  SquareSessionStatus? _sessionStatus;
  Future<SquareSession?>? _sessionFuture;
  bool _sessionResolved = false;
  int _postsRevision = 0;
  bool _refreshing = false;
  bool _followBusy = false;
  bool _contentRefreshFailed = false;
  int _profileLoadGeneration = 0;
  int _mediaLoadGeneration = 0;
  IdentityBinding? _selfBinding;
  String? _selfCidLevel;
  SquareMembershipState? _memberDisplay;

  /// 本人缓存展示与已验证绑定分开，展示快照不能授予操作资格。 / My cache display is separated from the verified binding, and the display snapshot cannot be granted operation qualification.
  bool _relationsReady = false;
  CurrentUserContext? _currentUser;
  bool _accessAllowed = false;
  bool _showVisitedProfile = false;
  bool get _showProfile => _accessAllowed || _showVisitedProfile;
  String? _peerCidLevel;
  AvatarMemberLevel? _peerMembership;
  bool _queryingAccess = false;
  _SelfStatus _selfStatus = _SelfStatus.other;
  bool get _verifiedSelf => _selfStatus == _SelfStatus.verified;
  bool get _isSelf => _selfStatus != _SelfStatus.other;
  String? _accessError;
  String? _viewerCid;
  int _accessGeneration = 0;
  AccountSecurityService? _profileSecurity;
  bool _dependenciesReady = false;
  String? _resolvedSelfCid;
  String get _cidNumber => _resolvedSelfCid ?? widget.cidNumber;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? CitizenProfileApi();
    _cache = widget.cache ?? const CitizenProfileCache();
    _mediaCache = widget.mediaCache ?? CitizenProfileMediaCache();
    _directChat =
        widget.onOpenDirectChat ??
        (context, {required peerUserId, required title}) => context
            .read<UserNavigation>()
            .openDirectChat(context, peerUserId: peerUserId, title: title);
    _profile = widget.initialProfile?.cidNumber == _cidNumber
        ? widget.initialProfile
        : null;
    _profileMedia = _profile == null
        ? const CitizenProfileMediaSnapshot()
        : widget.initialProfileMedia ?? const CitizenProfileMediaSnapshot();
    MembershipRevision.instance.listenable.addListener(_onMembershipChanged);
    CitizenProfileCache.revision.addListener(_onProfileChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) {
      return;
    }
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    final profileContent =
        widget.profileContent ??
        context.read<UserNavigation?>()?.profileContent;
    _profileContent = profileContent?.call(_api);
    final injectedSubscription = widget.subscriptionService;
    if (injectedSubscription != null) {
      _subscriptionService = injectedSubscription;
    } else {
      _subscriptionService = SubscriptionService(api: _api._client);
    }
    _currentUser =
        widget.currentUserContext ?? context.read<CurrentUserContext?>();
    _dependenciesReady = true;
    _profileSecurity = context.read<AccountSecurityService?>();
    _profileSecurity?.revision.addListener(_invalidatePageAccess);
    final opening = ModalRoute.of(context)?.settings.arguments;
    final visited = opening is _ProfileOpening ? opening.snapshot : null;
    if (visited != null) {
      _profile = visited.profile;
      _profileMedia = visited.media;
      _peerCidLevel = visited.cidLevel;
      _peerMembership = visited.membership;
      _showVisitedProfile = true;
    } else {
      unawaited(_load());
    }
    final generation = _accessGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _accessGeneration) {
        unawaited(_resolvePageAccess(query: opening is _ProfileOpening));
      }
    });
  }

  void _invalidatePageAccess() {
    _accessGeneration++;
    _profileLoadGeneration++;
    if (!mounted) return;
    setState(() {
      _resolvedSelfCid = null;
      _accessAllowed = false;
      _showVisitedProfile = false;
      _peerCidLevel = null;
      _peerMembership = null;
      _queryingAccess = false;
      _relationsReady = false;
      _selfStatus = _SelfStatus.other;
      _selfBinding = null;
      _selfCidLevel = null;
      _memberDisplay = null;
      _profile = null;
      _profileMedia = const CitizenProfileMediaSnapshot();
      _session = null;
      _sessionFuture = null;
      _sessionResolved = false;
    });
    unawaited(_load());
    unawaited(_resolvePageAccess());
  }

  Future<void> _resolvePageAccess({bool query = false}) async {
    if (query && _queryingAccess) return;
    final generation = ++_accessGeneration;
    final revision = _profileSecurity?.revision.value;
    bool current() => mounted && generation == _accessGeneration &&
        revision == _profileSecurity?.revision.value;
    if (query) setState(() => _queryingAccess = true);
    try {
      final local = await _currentUser?.resolve();
      final localBinding = local?.binding;
      final peer = widget.contactIdentity;
      var citizen = local?.cidNumber;
      var cachedSelf = false;
      final store = widget.badgeSnapshotStore ?? IdentityBadgeSnapshotStore();
      if (local != null && localBinding == null && !local.isUnregistered) {
        // 仅完整匹配的本人快照可用于离线展示。
        final saved = await store.readForAccountId(local.accountId);
        final identity = saved?.identity;
        if (saved?.verified == true &&
            saved?.accountId == local.accountId &&
            identity != null &&
            (identity.cidNumber == _cidNumber ||
                widget.isSelf && widget.cidNumber.isEmpty) &&
            citizenAccountIdFromBytes(identity.accountId) == local.accountId) {
          citizen = identity.cidNumber;
          cachedSelf = true;
        }
      } else if (local == null) {
        citizen = await _sessionProvider.currentCitizenId();
      }
      if (!current()) return;
      if (citizen == null || citizen.isEmpty) throw StateError('当前公民身份尚未就绪');
      _viewerCid = citizen;
      final ownWithoutCid = widget.isSelf && widget.cidNumber.isEmpty;
      final isSelf = peer == null
          ? citizen == _cidNumber || ownWithoutCid
          : localBinding?.userIdentity == peer;
      if (isSelf) {
        final validateAccount = widget.isCurrentAccount;
        if (validateAccount != null &&
            (local == null || !await validateAccount(local.accountId))) {
          throw StateError('当前公民账户已变化');
        }
        if (!current()) return;
        final user = localBinding?.userIdentity;
        setState(() {
          if (ownWithoutCid) _resolvedSelfCid = citizen;
          _selfStatus = cachedSelf ? _SelfStatus.cached : _SelfStatus.verified;
          _selfBinding = cachedSelf ? null : localBinding;
          _selfCidLevel = widget.initialCidLevel;
          final owner = _profile?.userIdentity;
          if (_profile?.cidNumber != citizen ||
              user != null && owner != null && owner != user) {
            _profile = null;
            _profileMedia = const CitizenProfileMediaSnapshot();
          }
          _accessAllowed = true;
          _accessError = null;
          _sessionResolved = true;
        });
        if (ownWithoutCid) unawaited(_load());
        unawaited(_readMemberDisplay(_selfBinding, current));
        return;
      }

      if (widget.isSelf) throw StateError('当前公民身份已变化');
      if (!query) {
        setState(() {
          _accessError = null;
          _sessionResolved = true;
        });
        return;
      }
      final session = await _ensureSession();
      if (!current()) return;
      if (session == null || session.cidNumber != citizen ||
          (peer != null && (peer.cidNumber != _cidNumber ||
              !_profileMatchesRegistry(peer, session))) ||
          (localBinding != null && (session.accountId != localBinding.accountId ||
              session.userIdentity != localBinding.userIdentity))) {
        throw StateError('当前公民会话不可用');
      }
      final result = await _api.refreshProfile(
        _cidNumber,
        session: session,
        userInitiated: true,
        cache: _cache,
        mediaCache: _mediaCache,
        isCurrent: current,
      );
      await session.validateCurrent();
      if (!current()) return;
      ++_profileLoadGeneration;
      setState(() {
        _session = session;
        _sessionStatus = SquareSessionStatus.ready;
        _sessionResolved = true;
        final owner = _profile?.userIdentity;
        if (owner != null && !_profileMatchesRegistry(owner, session)) {
          _profile = null;
          _profileMedia = const CitizenProfileMediaSnapshot();
        }
        _profile = result.profile;
        _showVisitedProfile = false;
        _relationsReady = true;
        _accessAllowed = true;
        _accessError = null;
      });
      await Future.wait<void>([
        _loadProfileMedia(result.profile),
        _refreshPeerBadge(session),
      ]);
    } on Object catch (error, stackTrace) {
      if (!current()) return;
      UserProfilePage._logAccessFailure(error);
      if (UserProfilePage._privacyDenied(error)) {
        _denyAccess(error);
        return;
      }
      AppLog.profileLoadFailure(stage: 'access', error: error, stackTrace: stackTrace);
      setState(() {
        _sessionResolved = true;
        _relationsReady = false;
        if (!_accessAllowed) _accessError = UserProfilePage._accessMessage(error);
      });
    } finally {
      if (query && current()) setState(() => _queryingAccess = false);
    }
  }

  Future<void> _readMemberDisplay(
    IdentityBinding? binding,
    bool Function() current,
  ) async {
    final user = binding?.userIdentity;
    if (user == null) return;
    try {
      final membership = await _subscriptionService?.readDisplay(
        user,
        binding!.accountId,
      );
      if (current() && _memberDisplay == null && membership != null) {
        setState(() => _memberDisplay = membership);
      }
    } on Object {
      // 无可用快照时仍保留已展示的本人资料。
    }
  }

  String _profileFailureMessage(Object error) {
    if (error is SquareApiException) {
      if (error.statusCode == 403 &&
          error.errorCode == 'profile_membergate_required') {
        return UserProfilePage._accessMessage(error);
      }
      if (error.statusCode == 404) return '该用户不存在';
      if (error.statusCode == 401) return '会话已失效，请下拉重试';
      if (error.statusCode == 403) return '当前用户主页不可访问';
    }
    return '内容加载失败，请下拉刷新';
  }

  @override
  void dispose() {
    _accessGeneration++;
    _profileSecurity?.revision.removeListener(_invalidatePageAccess);
    _profileLoadGeneration++;
    MembershipRevision.instance.listenable.removeListener(_onMembershipChanged);
    CitizenProfileCache.revision.removeListener(_onProfileChanged);
    super.dispose();
  }

  void _denyAccess(Object error) {
    if (!mounted) return;
    final session = _session;
    if (!_isSelf && session != null) {
      unawaited(
        _cache
            ._forgetVisited(session.userIdentity, session.accountId, _cidNumber)
            .catchError((Object error, StackTrace stack) {
              AppLog.profileLoadFailure(
                stage: 'cache_write',
                error: error,
                stackTrace: stack,
              );
            }),
      );
    }
    setState(() {
      _accessAllowed = false;
      _showVisitedProfile = false;
      _peerCidLevel = null;
      _peerMembership = null;
      _accessError = UserProfilePage._accessMessage(error);
      _queryingAccess = false;
      _sessionResolved = true;
      _selfStatus = _SelfStatus.other;
      _selfBinding = null;
      _relationsReady = false;
      _profile = null;
      _profileMedia = const CitizenProfileMediaSnapshot();
      _accessGeneration++;
      _profileLoadGeneration++;
      _mediaLoadGeneration++;
    });
  }

  /// 当前主页 CID 的会员镜像变化时重读资料，并重建当前内容 Tab 的作者徽章。 / Reread the materials when the member mirror of the current homepage CID changes, and rebuild the author badge of the current content Tab.
  void _onMembershipChanged() {
    if (!mounted) return;
    if (MembershipRevision.instance.listenable.value?.cidNumber == _viewerCid) {
      if (_isSelf) {
        setState(() => _postsRevision += 1);
        return;
      }
      setState(() => _relationsReady = false);
      unawaited(_load());
      return;
    }

    final event = MembershipRevision.instance.listenable.value;
    if (!mounted || event == null || event.cidNumber != _cidNumber) {
      return;
    }
    setState(() => _postsRevision += 1);

    unawaited(_load());
  }

  bool? get _confirmedMembershipActive {
    if (!_isSelf) {
      return switch (_peerMembership?.status) {
        AvatarMemberStatus.active => true,
        AvatarMemberStatus.inactive => false,
        _ => null,
      };
    }
    final display = _memberDisplay;
    if (display != null) return display.displayActive;
    return switch (widget.initialMembershipDecision) {
      MembershipDisplayDecision.activeConfirmed => true,
      MembershipDisplayDecision.inactiveConfirmed => false,
      null => null,
    };
  }

  ServiceUserIdentity? get _avatarMemberUser {
    if (!_accessAllowed) return null;
    if (_isSelf) return _selfBinding?.userIdentity;
    final owner = widget.contactIdentity ?? _profile?.userIdentity;
    return owner?.cidNumber == _cidNumber ? owner : null;
  }

  Future<void> _refreshPeerBadge(SquareSession session) async {
    if (_isSelf) return;
    final peer = _avatarMemberUser;
    if (peer != null && _profileMatchesRegistry(peer, session)) {
      final levels =
          context.read<AvatarMemberLevels?>() ?? MembershipAccess.avatarLevels;
      final chain = context.read<ChainDataService?>()?.snapshot;
      final generation = _accessGeneration;
      await levels.refresh(session, [peer]);
      if (!mounted ||
          generation != _accessGeneration ||
          _avatarMemberUser != peer) {
        return;
      }
      setState(() {
        if (chain != null &&
            chain.genesisHash == peer.genesisHash &&
            chain.accountId == session.accountId) {
          _peerCidLevel =
              chain.identityBadgeLevel(peer.cidNumber) ?? _peerCidLevel;
        }
        _peerMembership =
            levels.view(session.userIdentity, session.accountId, peer) ??
            _peerMembership;
      });
    }
  }

  Future<void> _refreshAvatarMembership(
    IdentityBinding binding, {
    required SquareSession session,
    bool forceRefresh = false,
  }) async {
    final user = binding.userIdentity;
    if (user == null) return;
    final generation = _accessGeneration;
    try {
      final state = await _subscriptionService?.refreshAvatarMembership(
        session,
        user: user,
        accountId: binding.accountId,
        forceRefresh: forceRefresh,
      );
      if (mounted && generation == _accessGeneration && state != null) {
        setState(() => _memberDisplay = state);
      }
    } on Object {
      // 会话准备失败只影响徽章，资料和内容照常展示。
    }
  }

  void _onProfileChanged() {
    if (CitizenProfileCache.revision.value?.cidNumber == _cidNumber) {
      unawaited(_load());
    }
  }

  /// 首屏与revision通知只读本地；不触发远端刷新或清除已有展示。 / The first screen and revision notification are read-only local; do not trigger remote refresh or clear the existing display.
  Future<void> _load() async {
    if (_cidNumber.isEmpty || _showVisitedProfile && !_accessAllowed) return;
    final generation = ++_profileLoadGeneration;
    try {
      final local = await _cache.read(_cidNumber);
      if (!mounted || generation != _profileLoadGeneration) return;
      final session = _session;
      final target = widget.contactIdentity;
      final owner = local?.userIdentity;
      final self = _selfBinding?.userIdentity;
      final sameScope = target != null
          ? owner == target
          : self != null
          ? owner == null || owner == self
          : session == null ||
              (owner == null ? _isSelf : _profileMatchesRegistry(owner, session));
      if (local != null &&
          sameScope &&
          local.cidNumber == _cidNumber &&
          (_profile == null ||
              _profile is CitizenProfileCard ||
              local.profileAt >= _profile!.profileAt)) {
        final relationship = _profile;
        setState(
          () => _profile = local.copyWith(
            isFollowing: _relationsReady
                ? relationship?.isFollowing ?? false
                : false,
            isFollowedBy: _relationsReady
                ? relationship?.isFollowedBy ?? false
                : false,
            isNotifying: _relationsReady
                ? relationship?.isNotifying ?? false
                : false,
          ),
        );
        await _loadProfileMedia(_profile!);
      } else if (_profile != null) {
        await _loadProfileMedia(_profile!);
      }
    } on Object catch (error, stackTrace) {
      AppLog.profileLoadFailure(
        stage: 'local_read',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 主动刷新同时覆盖本地读取和远端同步；页面拥有完整操作状态，不随Tab重建消失。 / Active refresh covers local reading and remote synchronization at the same time; the page has a complete operation state and does not disappear with Tab reconstruction.
  Future<void> _syncMemberCloudPosts(
    SquareSession session,
    bool Function() current,
  ) async {
    try {
      await _subscriptionService!.requireSquareAccess(session);
      if (!current()) {
        return;
      }
      await _profileContent?.syncOwnPosts(session, current);
    } on SquareApiException catch (error) {
      if (error.errorCode != 'square_membergate_required') {
        rethrow;
      }
    }
  }

  bool Function() _identityCurrentFor(SquareSession session) {
    final security = _profileSecurity;
    final revision = security?.revision.value;
    return () => session.isUsable && revision == security?.revision.value;
  }

  Future<void> _refresh() async {
    // 资料刷新与关系写入互斥，避免复用写入前已发出的旧资料请求。 / Data refresh and relational writing are mutually exclusive to avoid reusing old data requests that have been sent before writing.
    if (_refreshing || _followBusy) {
      return;
    }
    if (!_accessAllowed) {
      // 错误页也可重试；他人访问的原业务请求完成后无需再发第二遍资料GET。 / The error page can also be tried again; there is no need to send the data for the second time after the original business request accessed by others is completed.
      await _resolvePageAccess(query: true);
      return;
    }
    setState(() {
      _refreshing = true;
      _contentRefreshFailed = false;
      _postsRevision++;
    });
    try {
      // 手动刷新先恢复本地，再独立校准云端；失败不清空缓存UI。 / Manual refresh restores the local one first, and then calibrates the cloud independently; failure does not empty the cache UI.
      await _load();
      final session = await _ensureSession();
      if (session == null) {
        throw StateError('当前无法建立服务会话');
      }
      if (_isSelf && session.cidNumber != _cidNumber) {
        throw StateError('当前用户已变化');
      }
      final accessGeneration = _accessGeneration;
      final revision = _profileSecurity?.revision.value;
      bool current() =>
          mounted &&
          accessGeneration == _accessGeneration &&
          revision == _profileSecurity?.revision.value &&
          _session?.cidNumber == session.cidNumber &&
          _session?.accountId == session.accountId &&
          _session?.sessionToken == session.sessionToken;
      if (widget.contactIdentity case final peer?) {
        if (peer.cidNumber != _cidNumber ||
            !_profileMatchesRegistry(peer, session)) {
          throw StateError('当前联系人服务端归属已变化');
        }
      }
      CitizenProfileLoadResult? profileResult;
      await Future.wait<void>([
        _api
            .refreshProfile(
              _cidNumber,
              session: session,
              userInitiated: true,
              isCurrent: _identityCurrentFor(session),
              cache: _cache,
              mediaCache: _mediaCache,
            )
            .then<void>((result) {
              profileResult = result;
            }),
        if (_isSelf && _subscriptionService != null)
          _syncMemberCloudPosts(session, current),
        if (_selfBinding case final binding?)
          _refreshAvatarMembership(
            binding,
            session: session,
            forceRefresh: true,
          ),
      ]);
      if (!current()) {
        return;
      }
      final result = profileResult!;
      ++_profileLoadGeneration;
      setState(() {
        _profile = result.profile;

        _relationsReady = true;
      });
      await Future.wait<void>([
        _loadProfileMedia(result.profile),
        _refreshPeerBadge(session),
      ]);
      if (_isSelf) {
        await _profileContent?.warmLocalPosts(_cidNumber);
      }
      if (!current()) {
        return;
      }
      if (mounted) {
        setState(() => _postsRevision++);
        final message = result.refreshMessage;
        if (message != null) _snack(message);
      }
    } catch (error) {
      if (mounted) {
        UserProfilePage._logAccessFailure(error);
        if (UserProfilePage._privacyDenied(error)) {
          _denyAccess(error);
          return;
        }
        setState(() {
          _contentRefreshFailed = true;
          _relationsReady = false;
        });
        _snack(_profileFailureMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _loadProfileMedia(CitizenProfile profile) async {
    final generation = ++_mediaLoadGeneration;
    if (profile.avatarKey == null && profile.bannerKey == null) {
      if (_profileMedia.avatarPath != null || _profileMedia.bannerPath != null) {
        setState(() => _profileMedia = const CitizenProfileMediaSnapshot());
      }
      return;
    }
    try {
      final local = await _mediaCache.read(profile);
      if (mounted &&
          generation == _mediaLoadGeneration &&
          _profile?.cidNumber == profile.cidNumber &&
          _profile?.profileAt == profile.profileAt &&
          _profile?.avatarKey == profile.avatarKey &&
          _profile?.bannerKey == profile.bannerKey) {
        setState(
          () => _profileMedia = CitizenProfileMediaSnapshot(
            avatarPath: profile.avatarKey == null
                ? null
                : local.avatarPath ?? _profileMedia.avatarPath,
            bannerPath: profile.bannerKey == null
                ? null
                : local.bannerPath ?? _profileMedia.bannerPath,
          ),
        );
      }
    } catch (_) {
      /* 读取失败不触发下载，也不丢弃已保存图片。 / Reading failure does not trigger the download, nor does it discard the saved pictures. */
    }
  }

  /// 默认热钱包静默登录换 Session；同一时刻只允许一个握手。首次结果落地前 / By default, the hot wallet silently logs in to change Session; only one handshake is allowed at the same time. Before the first result lands
  /// [_sessionResolved] 保持 false，让帖子 Tab 等待而不是用 null 抢跑请求 Worker。 / [_sessionResolved] Keep false and let the post Tab wait instead of using null to rush the request Worker.
  Future<SquareSession?> _ensureSession({bool refresh = false}) {
    final pending = _sessionFuture;
    if (pending != null) {
      return pending;
    }
    if (refresh && mounted) {
      setState(() => _sessionResolved = false);
    }
    late final Future<SquareSession?> future;
    future = _resolveSession(refresh).whenComplete(() {
      if (identical(_sessionFuture, future)) {
        _sessionFuture = null;
      }
    });
    _sessionFuture = future;
    return future;
  }

  /// 首次握手仍由本页统一持有，但失败原因必须保留给内容区，禁止把远端故障伪装成无钱包。 / The first handshake is still held by this page, but the reason for failure must be reserved for the content area, and it is forbidden to disguise the remote failure as no wallet.
  Future<SquareSession?> _resolveSession(bool refresh) async {
    final generation = _accessGeneration;
    final revision = _profileSecurity?.revision.value;
    final SquareSessionResolution resolution;
    if (widget.contactIdentity == null) {
      resolution = await _sessionProvider.resolveSession(refresh: refresh);
    } else {
      resolution = await _resolveContactProfileSession(refresh);
    }
    if (!mounted ||
        generation != _accessGeneration ||
        revision != _profileSecurity?.revision.value) {
      return null;
    }
    if (mounted) {
      setState(() {
        _session = resolution.session;
        _sessionStatus = resolution.status;
        _sessionResolved = true;
      });
    }
    return resolution.session;
  }

  Future<SquareSessionResolution> _resolveContactProfileSession(
    bool refresh,
  ) async {
    try {
      final session = await (refresh
          ? _sessionProvider.refreshContactSession()
          : _sessionProvider.ensureContactSession());
      if (session == null) {
        return const SquareSessionResolution(SquareSessionStatus.noWallet);
      }
      final peer = widget.contactIdentity!;
      if (peer.cidNumber != _cidNumber ||
          !_profileMatchesRegistry(peer, session)) {
        throw const AccountSecurityException(
          '当前联系人服务端归属已变化',
          code: 'identityChanged',
        );
      }
      return SquareSessionResolution(
        SquareSessionStatus.ready,
        session: session,
      );
    } on Object catch (error) {
      return SquareSessionResolution.fromError(error);
    }
  }

  /// 帖子请求收到 401 时清缓存并只重新握手一次；新 Session 仍由本页统一持有。 / When the post request receives 401, the cache is cleared and only shakes again once; the new Session is still held by this page.
  Future<SquareSession?> _refreshSessionAfterUnauthorized() =>
      _ensureSession(refresh: true);

  Future<void> _toggleFollow() async {
    var before = _profile;
    if (!_accessAllowed ||
        (!_relationsReady && !_verifiedSelf) ||
        before == null ||
        _followBusy ||
        _refreshing) {
      return;
    }
    final target = _cidNumber;
    final generation = _accessGeneration;
    setState(() => _followBusy = true);
    try {
      final session = _session ?? await _ensureSession();
      if (!mounted) {
        return;
      }
      if (session == null) {
        _snack(_sessionStatus?.message ?? '公民服务暂时不可用，请稍后重试');
        return;
      }
      if (_isSelf && session.cidNumber != target) {
        _snack('当前用户已变化，请重新进入主页');
        return;
      }
      bool current() =>
          mounted &&
          generation == _accessGeneration &&
          _cidNumber == target &&
          _session?.cidNumber == session.cidNumber &&
          _session?.accountId == session.accountId &&
          _session?.sessionToken == session.sessionToken;
      if (!current()) {
        return;
      }
      if (!_relationsReady) {
        // 冷启动的关注按钮只表达关注意图，先在点击后确认关系，避免已关注时误取关。
        try {
          final fresh = await _api.refreshProfile(
            target,
            session: session,
            userInitiated: true,
            isCurrent: current,
            cache: _cache,
            mediaCache: _mediaCache,
          );
          if (!current()) return;
          before = fresh.profile;
          setState(() {
            _profile = fresh.profile;
            _relationsReady = true;
          });
          if (fresh.profile.isFollowing) return;
        } on Exception {
          if (current()) _snack('关注状态读取失败，请重试');
          return;
        }
      }
      final previous = before;
      final wasFollowing = previous.isFollowing;
      // 只即时切换关系图标；三项计数不手算，等待同一次服务端资料确认。 / Only switch the relationship icon instantly; the three counts are not calculated by hand, waiting for the confirmation of the same server data.
      setState(
        () => _profile = previous.copyWith(
          isFollowing: !wasFollowing,
          isNotifying: !wasFollowing,
        ),
      );
      try {
        if (wasFollowing) {
          await _api.unfollowUser(session: session, peerCid: target);
        } else {
          await _api.followUser(session: session, peerCid: target);
        }
      } on Exception {
        if (current()) {
          setState(() => _profile = previous);
          _snack('操作失败，请重试');
        }
        return;
      }
      // 写入成功立即废弃旧关系下的列表，不等待资料回读成功。 / If the writing is successful, the list under the old relationship will be abandoned immediately, and the data will be read back successfully.
      if (!current()) return;
      setState(() => _postsRevision++);
      try {
        final fresh = await _api.refreshProfile(
          target,
          session: session,
          userInitiated: true,
          isCurrent: _identityCurrentFor(session),
          cache: _cache,
          mediaCache: _mediaCache,
        );
        if (current()) {
          setState(() {
            _profile = fresh.profile;
          });
          await _loadProfileMedia(fresh.profile);
          if (current() && fresh.hasWarning) _snack(fresh.refreshMessage!);
        }
      } on Exception catch (error) {
        // 写入已经成功，资料回读失败不能反向撤销用户的关注/取关。 / The writing has been successful, and the data return failure cannot reverse the user's attention/unfollowing.
        if (UserProfilePage._privacyDenied(error)) {
          _denyAccess(error);
          return;
        }
        if (current()) {
          _snack('关注已更新，资料刷新失败，请下拉刷新');
        }
      }
    } finally {
      if (mounted) {
        setState(() => _followBusy = false);
      }
    }
  }

  /// 开/关该用户的发帖通知（红点+声音）。通知归属挂在关注关系上：未关注先提示去关注； / Turn on/off the user's posting notification (red dot + sound). The notification of attribution hangs on the follow-up relationship: if you don't follow, you will be prompted to follow first;
  /// 关注后铃铛按用户静音/取消静音，静音不影响其内容在关注流展示。 / After following, the bell will be muted/unmuted by the user. Mute will not affect the display of its content in the follow stream.
  Future<void> _toggleNotify() async {
    if (!_accessAllowed || !_relationsReady) return;
    final current = _profile;
    if (current == null) {
      return;
    }
    if (!current.isFollowing) {
      _snack('请先关注 TA 再开启通知');
      return;
    }
    final session = _session ?? await _ensureSession();
    if (!mounted) {
      return;
    }
    if (session == null) {
      _snack(_sessionStatus?.message ?? '公民服务暂时不可用，请稍后重试');
      return;
    }
    final wasNotifying = current.isNotifying;
    // 乐观更新。 / Optimistic update.
    setState(() {
      _profile = current.copyWith(isNotifying: !wasNotifying);
    });
    try {
      await _api.setNotify(
        session: session,
        peerCid: _cidNumber,
        enabled: !wasNotifying,
      );
    } on Exception {
      if (!mounted) {
        return;
      }
      setState(() => _profile = current); // 失败回滚。 / Fail to roll back.
      _snack('操作失败，请重试');
    }
  }

  Future<void> _openEditProfile() async {
    if (!_accessAllowed || !_verifiedSelf) return;
    final updated = await Navigator.of(context).push<CitizenProfile>(
      MaterialPageRoute<CitizenProfile>(
        builder: (_) => CitizenProfileEditPage(
          cidNumber: _cidNumber,
          initialProfile: _profile,
          api: _api,
          cache: _cache,
          sessionProvider: _sessionProvider,
        ),
      ),
    );
    if (updated == null || !mounted) {
      return;
    }
    setState(() => _profile = updated);
    await _loadProfileMedia(updated);
  }

  /// 注销用户（仅本人）：二次确认 → 主钥签名(生物识别) → 服务端硬删 → 清本地 → 回落空态。 / Log out of users (only myself): second confirmation → master key signature (biometric identification) → server hard deletion → clear local → return to empty state.
  /// 无冷静期、硬删不可逆；链上数据与本地钱包不受影响。 / There is no cooling-off period, hard deletion is irreversible; on-chain data and local wallets are not affected.
  Future<void> _openDeleteAccount() async {
    // 本机钱包签署当前服务端用户的注销授权，由服务端会话确定删除属主。
    final local = await context.read<CurrentUserContext?>()?.resolve();
    if (!mounted) {
      return;
    }
    final selfAccountId = local?.cidNumber == _cidNumber
        ? local?.binding?.accountId ?? ''
        : '';
    if (selfAccountId.isEmpty) {
      _snack('本机服务端身份尚未恢复，请刷新重试');
      return;
    }
    final sdk = context.read<CitizenSdk>();
    final walletState = await sdk.getWalletState().result;
    if (!mounted) {
      return;
    }
    if (!walletState.accounts.any(
      (account) => account.accountId == selfAccountId,
    )) {
      _snack('未找到当前身份钱包账户，无法注销');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiLogOutUser),
        content: Text(Language.of(dialogContext).uiLoggingOutWillImmediately),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(Language.of(dialogContext).uiConfirmLogout),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }

    try {
      final users = context.read<CurrentUserContext>();
      final binding = (await users.resolve())?.binding;
      if (!mounted) {
        return;
      }
      if (binding == null ||
          binding.cidNumber != _cidNumber ||
          binding.accountId != selfAccountId) {
        _snack('当前身份与本人主页不一致，请刷新后重试');
        return;
      }
      Future<void> requireDeletionBinding() async {
        final current = (await users.resolve())?.binding;
        if (current == null ||
            current.cidNumber != binding.cidNumber ||
            current.accountId != binding.accountId ||
            current.genesisHash != binding.genesisHash) {
          throw const SquareApiException('当前身份已变化，请重新打开本人主页');
        }
      }

      final navigation = context.read<UserNavigation>();
      await SquareAccountDeletionService(
        clearChatHistory: navigation.clearChatHistory,
        clearPublishedPosts: navigation.clearPublishedPosts,
      ).deleteAccount(
        binding: binding,
        requireCurrent: requireDeletionBinding,
        // 账户注销签名统一交给 CitizenSDK，冷热模式不在页面分支。 / The account cancellation signature is uniformly handed over to CitizenSDK, and the hot and cold mode is not in the page branch.
        signAction: (message, expiryMillis) async =>
            '0x${bytesToHex(await signCitizenPayload(signing: sdk, context: context, accountId: selfAccountId, payload: message, action: CitizenQrActions.squareAccountAction, expiresAtSeconds: expiryMillis ~/ 1000))}',
      );
    } on SquareAccountDeletionPendingException catch (e) {
      if (mounted) {
        _snack(e.message);
      }
      return;
    } on SquareAccountLocalCleanupException catch (e) {
      // Worker 已经完成不可逆注销；此时不能误报“注销失败”诱导用户重复提交。 / Worker has completed irreversible logout; at this time, it cannot falsely report "logout failure" to induce users to submit repeatedly.
      if (mounted) {
        _snack(e.toString());
      }
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      return;
    } on SquareApiException catch (e) {
      if (mounted) {
        _snack('注销失败：${e.message}');
      }
      return;
    } on CitizenSdkException catch (e) {
      if (mounted) {
        _snack('注销已取消：${e.message}');
      }
      return;
    } on Exception catch (e) {
      // 兜底：注销签名的任何异常都必须有反馈，永不静默。 / Safety net: always surface errors in the logout signature flow; never fail silently.
      if (mounted) {
        _snack('注销失败：$e');
      }
      return;
    }

    if (!mounted) {
      return;
    }
    _snack('账户已注销');
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _openUserCode() async {
    final identity = await _currentUser?.resolve();
    final binding = identity?.binding;
    if (!mounted) return;
    final sdk = context.read<CitizenSdk?>();
    if (binding == null ||
        binding.cidNumber != _cidNumber ||
        sdk == null) {
      _snack('用户码尚未生成');
      return;
    }
    final store = context.read<RegistrationStore?>() ?? RegistrationStore();
    final document = await store.resolveUserCode(binding, sdk);
    final current = await _currentUser?.resolve();
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent == false ||
        current?.binding?.userIdentity != binding.userIdentity ||
        current?.accountId != binding.accountId) {
      return;
    }
    if (document == null) {
      _snack('用户码尚未生成');
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UserQrPage(
          document: document,
          displayName: _displayName,
          isSelf: true,
        ),
      ),
    );
  }

  void _openChatWithUser() {
    final peerCidNumber = _cidNumber.trim();
    if (peerCidNumber.isEmpty) {
      _snack('轻节点绑定尚未核验，请刷新重试');
      return;
    }
    _directChat(context, peerUserId: peerCidNumber, title: _displayName);
  }

  Future<void> _openFollows(FollowsType type) async {
    final session = await _ensureSession();
    if (!mounted) {
      return;
    }
    if (session == null) {
      _snack(
        _sessionStatus == SquareSessionStatus.noWallet
            ? '需要钱包账户才能浏览关注列表'
            : _sessionStatus?.message ?? '公民服务暂时不可用，请稍后重试',
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FollowsListPage(
          cidNumber: _cidNumber,
          type: type,
          session: session,
          api: _api,
        ),
      ),
    );
  }

  void _snack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 公开昵称只取后端 `display_name`；缺失时按 CID 稳定生成本地占位昵称。 / The public nickname only takes the back-end `display_name`; when missing, the local placeholding nickname is generated stably according to CID.
  String get _displayName {
    return ProfilePresentation.forIdentityKey(
      _cidNumber,
    ).resolveDisplayName(publicName: _profile?.displayName);
  }

  String get _title =>
      _showProfile ? _displayName : Language.of(context).uiUserHomepage;

  Widget _bannerWidget() {
    final fallback = Image.asset(
      ProfilePresentation.forIdentityKey(_cidNumber).bannerAsset,
      fit: BoxFit.cover,
    );
    final objectKey = _showProfile ? _profile?.bannerKey?.trim() : null;
    if (objectKey == null || objectKey.isEmpty) {
      return fallback;
    }
    final path = _profileMedia.bannerPath;
    if (path != null && File(path).existsSync()) {
      return Image.file(File(path), fit: BoxFit.cover);
    }
    return const ColoredBox(color: AppTheme.surfaceMuted);
  }

  /// 创作者计划通过独立的服务端入口查询。
  Widget? _creatorSubscribeButton() {
    final session = _session ?? MembershipAccess.currentSession;
    if (!_accessAllowed || _isSelf || session == null) return null;
    final viewer = session.userIdentity;
    final creator = widget.contactIdentity ?? ServiceUserIdentity(
      cidNumber: _cidNumber.trim(),
      chainId: viewer.chainId,
      genesisHash: viewer.genesisHash,
    );
    if (!creator.isValid || creator == viewer) return null;
    return CreatorSubscribeButton(
      key: ValueKey(creator),
      creator: creator,
    );
  }

  Widget _tabBody(ProfileTab tab) {
    if (!_accessAllowed) {
      final error = _accessError;
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: _queryingAccess
                  ? const SizedBox(width: 72, child: LinearProgressIndicator())
                  : error == null
                  ? const SizedBox.shrink()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(error),
                        TextButton(
                          key: const ValueKey('profile-query'),
                          onPressed: _refresh,
                          child: Text(Language.of(context).retry),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      );
    }
    if (_selfStatus == _SelfStatus.cached) {
      return Center(
        child: Text(Language.of(context).uiDisplayUpdatesAfterIdentity),
      );
    }
    final content = _profileContent;
    if (content == null) return const SizedBox.shrink();
    final revision = _postsRevision;
    return content.buildTab(
      context,
      tab: tab,
      revision: revision,
      cidNumber: _cidNumber,
      session: _session,
      sessionReady: _sessionResolved,
      onSessionExpired: _refreshSessionAfterUnauthorized,
      onAccessDenied: (error) {
        // 旧请求的迟到拒绝不能关闭已刷新关系的主页。
        if (revision == _postsRevision &&
            UserProfilePage._privacyDenied(error)) {
          _denyAccess(error);
        }
      },
      isSelf: _verifiedSelf,
      refreshFailed: _contentRefreshFailed,
      onChanged: () {
        if (mounted) setState(() => _postsRevision += 1);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = _showProfile ? _profile : null;
    final expandedHeight =
        _bannerHeight +
        ProfileCategoryTabs.height +
        ProfileHeaderCard.requiredHeight(
          context,
          cidNumber: _cidNumber,
          profileBio: profile?.profileBio ?? '',
        );
    return DefaultTabController(
      length: ProfileTab.values.length,
      child: Scaffold(
        body: RefreshIndicator(
          onRefresh: _refresh,
          // 外层与当前内层的纵向通知均由页面接收，刷新图标绘制在头图之上。 / The vertical notifications of the outer layer and the current inner layer are received by the page, and the refresh icon is drawn on the header.
          notificationPredicate: (notification) =>
              notification.metrics.axis == Axis.vertical &&
              notification.depth <= 2,
          child: Stack(
            children: [
              NestedScrollView(
                headerSliverBuilder: (context, innerBoxIsScrolled) => [
                  SliverOverlapAbsorber(
                    handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                      context,
                    ),
                    sliver: SliverAppBar(
                      pinned: true,
                      expandedHeight: expandedHeight,
                      // 品牌色只作为所有图片均失败时的最底层兜底；完全折叠态由 / Use the brand color only as the final fallback after every image fails; the fully collapsed state is handled by
                      // CollapsibleHeader 明确绘制真实背景，不再依赖透明 Material 透出页面。 / CollapsibleHeader clearly draws the real background and no longer relies on transparent Material to see the page.
                      backgroundColor: AppTheme.primary,
                      surfaceTintColor: Colors.transparent,
                      scrolledUnderElevation: 0,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      leading: IconButton(
                        icon: const Icon(Icons.chevron_left),
                        // 背景图明暗不定：加半透明深色圆形底衬保证白色返回箭头始终可读。 / The background picture is bright and dark: add a translucent dark round background to ensure that the white return arrow is always readable.
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withValues(alpha: 0.32),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      actions: [
                        ProfileKebabMenu(
                          isSelf: _isSelf,
                          onUserCode: _accessAllowed && _verifiedSelf
                              ? _openUserCode
                              : null,
                          onEditProfile: _accessAllowed && _verifiedSelf
                              ? _openEditProfile
                              : null,
                          onDeleteAccount: _accessAllowed && _verifiedSelf
                              ? _openDeleteAccount
                              : null,
                        ),
                      ],
                      // 展开头图和固定折叠头图各自明确渲染；不能再以透明背景替代真实图片。 / The unfolded header picture and the fixed folding header picture are clearly rendered respectively; the real picture can no longer be replaced with a transparent background.
                      flexibleSpace: CollapsibleHeader(
                        expandedHeight: expandedHeight,
                        bannerHeight: _bannerHeight,
                        bottomHeight: ProfileCategoryTabs.height,
                        collapsedTitle: _title,
                        banner: _bannerWidget(),
                        collapsedBanner: _bannerWidget(),
                        foreground: ProfileHeaderCard(
                          cidNumber: _cidNumber,
                          profile: profile,
                          watchChain: _accessAllowed && !_isSelf,
                          cidLevel: _selfCidLevel ?? _peerCidLevel,
                          avatarPath: _showProfile
                              ? _profileMedia.avatarPath
                              : null,
                          avatarImage: null,
                          confirmedMembershipLevel:
                              _memberDisplay?.memberLevel ??
                              _peerMembership?.level ??
                              widget.initialMembershipState?.memberLevel,
                          memberUser: _accessAllowed ? _avatarMemberUser : null,
                          badgeUserContext: _currentUser,
                          memberAccountId: _verifiedSelf
                              ? _selfBinding?.accountId ?? _session?.accountId
                              : null,
                          confirmedMembershipActive: _confirmedMembershipActive,
                          onFollowing: _accessAllowed
                              ? () => _openFollows(FollowsType.following)
                              : null,
                          onFollowers: _accessAllowed
                              ? () => _openFollows(FollowsType.followers)
                              : null,
                          onMutualFollowing: _accessAllowed
                              ? () => _openFollows(FollowsType.mutualFollowing)
                              : null,
                          actions: ProfileActionIcons(
                            isSelf: _isSelf,
                            enabled:
                                _accessAllowed &&
                                (_relationsReady || _verifiedSelf) &&
                                !_refreshing,
                            isFollowing:
                                _relationsReady &&
                                (_profile?.isFollowing ?? false),
                            isNotifying:
                                _relationsReady &&
                                (_profile?.isNotifying ?? false),
                            // 有有效创作者计划时在通知左侧就地出现；不存在时完全不占位。 / When there is a valid creator plan, it appears on the left side of the notification; when it does not exist, it does not occupy the place at all.
                            leading: _creatorSubscribeButton(),
                            onNotify: _toggleNotify,
                            onChat: _openChatWithUser,
                            onToggleFollow:
                                _followBusy || _refreshing || _profile == null
                                ? null
                                : _toggleFollow,
                          ),
                        ),
                      ),
                      bottom: ProfileCategoryTabs(
                        posts: profile?.posts ?? 0,
                        campaigns: profile?.campaigns ?? 0,
                        videos: profile?.videos ?? 0,
                        articles: profile?.articles ?? 0,
                      ),
                    ),
                  ),
                ],
                body: TabBarView(
                  children: [
                    for (final tab in ProfileTab.values) _tabBody(tab),
                  ],
                ),
              ),
              if (_refreshing)
                Positioned(
                  top: MediaQuery.paddingOf(context).top,
                  left: 0,
                  right: 0,
                  child: const LinearProgressIndicator(
                    key: ValueKey('profile-refresh-progress'),
                    semanticsLabel: '正在刷新内容',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// 展示头图、头像、身份、昵称、签名及统计和主页动作。 / Display the head picture, avatar, identity, nickname, signature and statistics and homepage actions.

/// 推特式资料卡：头图下方白底，圆角方形头像跨压头图下缘 + 认证勾 + / Twitter-style information card: white background under the header, rounded square avatar across the lower edge of the header + authentication check +
/// 展示名/CID/签名/计数 + 右上三图标。 / Display name/identity CID number/signature/count + three icons in the upper right corner.
///
/// 头像用 [Positioned] 上移半个身位跨到头图上；文字为深色（落在白底）； / The avatar uses [Positioned] to move up half of the body to the head picture; the text is dark (falling on a white background);
/// 数据来自已加载的 [profile]（可空 → 占位）。 / The data comes from the loaded [profile] (empty → placening).
class ProfileHeaderCard extends StatelessWidget {
  const ProfileHeaderCard({
    super.key,
    required this.cidNumber,
    this.watchChain = true,
    this.cidLevel,
    required this.profile,
    required this.actions,
    this.avatarPath,
    this.avatarUrl,

    this.avatarImage,
    this.confirmedMembershipLevel,
    this.confirmedMembershipActive,
    this.memberUser,
    this.memberAccountId,
    this.badgeUserContext,
    this.onFollowing,
    this.onFollowers,
    this.onMutualFollowing,
  });

  /// 主页身份主键 cid_number（默认昵称/头像的稳定派生种子）。展示用的当前绑定 / Homepage identity primary key cid_number (stable derived seed of default nickname/avatar). The current binding for display
  /// 钱包账户从 [profile].account_id 取。 / The wallet account is taken from [profile].account_id.
  final String cidNumber;
  final bool watchChain;
  final String? cidLevel;
  final CitizenProfile? profile;

  /// 已校验的本机用户头像缓存；存在时优先于网络 URL。 / The verified local user avatar cache; it takes precedence over the network URL when it exists.
  final String? avatarPath;

  /// 头像图片 URL（object_key 解析后的公开媒体地址）；为空显示占位。 / Avatar picture URL (public media address after object_key parsing); empty display space.
  final String? avatarUrl;

  /// 完整资料媒体的签名读取器；不携带可复用的一次性证明头。 / Signature reader for complete media documents; does not carry reusable disposable proof head.
  final ImageProvider? avatarImage;

  /// 页面可传入已核验的本机会员展示提示，正式App头像订阅统一轻节点读模型。 / The page can be transmitted to the verified local member display prompts, and the official App avatar subscription is a unified light node reading model.
  /// null 表示尚未确认；提示不授予业务权限，也不从公开资料恢复链上状态。 / Null means that it has not been confirmed; the prompt does not grant business permissions and does not restore the status on the chain from public data.
  final String? confirmedMembershipLevel;
  final bool? confirmedMembershipActive;
  final ServiceUserIdentity? memberUser;
  final String? memberAccountId;
  final CurrentUserContext? badgeUserContext;

  /// 右上三图标（[ProfileActionIcons]）。 / Three icons in the upper right ([ProfileActionIcons]).
  final Widget actions;

  final VoidCallback? onFollowing;
  final VoidCallback? onFollowers;
  final VoidCallback? onMutualFollowing;

  /// 头像尺寸；上移半个身位跨压头图。 / The size of the head; move up half of the body across the head picture.
  static const double _avatarSize = 80;
  static const double _avatarOverlap = 40;

  /// 统计文字底部到分类文字顶部的产品视觉间距。 / Count the product visual distance from the bottom of the text to the top of the classified text.
  static const double statsToCategoryVisualGap = 15;

  /// 资料主体在展开态需要的最小高度。 / The minimum height required for the data subject in the unfolding state.
  ///
  /// SliverAppBar 不能从 FlexibleSpaceBar 的子项反向取得自然高度，因此这里按 / SliverAppBar cannot get the natural height in reverse from the sub-item of FlexibleSpaceBar, so here according to
  /// 与真实 Column 完全相同的文字样式测量。头像操作带、各段间距、统计与底部留白 / The text style measurement is exactly the same as the real Column. Avatar operation belt, spacing of each section, statistics and white space at the bottom
  /// 均固定，个性签名按完整文字的实际行数计算高度。 / They are all fixed, and the height of the personalized signature is calculated according to the actual number of lines of the complete text.
  static double requiredHeight(
    BuildContext context, {
    required String cidNumber,
    required String profileBio,
  }) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final baseStyle = Theme.of(context).textTheme.bodyMedium!;
    double textHeight(
      String text,
      TextStyle style, {
      int? maxLines = 1,
      double maxWidth = double.infinity,
      bool rich = false,
    }) {
      final painter = TextPainter(
        // 测量在Scaffold外调用，显式使用Material正文样式，并保持统计Text.rich的根样式。 / The measurement is called outside the Scaffold, the Material body style is explicitly used, and the root style of the statistics Text.rich is maintained.
        text: rich
            ? TextSpan(
                style: baseStyle,
                children: [TextSpan(text: text, style: style)],
              )
            : TextSpan(text: text, style: baseStyle.merge(style)),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: maxLines,
      )..layout(maxWidth: maxWidth);
      return painter.height;
    }

    final nameStyle = TextStyle(
      fontSize: AppLayout.scaled(context, 18),
      fontWeight: FontWeight.w600,
    );
    final cidStyle = TextStyle(fontSize: AppLayout.scaled(context, 12));
    final bioStyle = TextStyle(
      fontSize: AppLayout.scaled(context, 13),
      height: 1.45,
    );
    final statStyle = TextStyle(
      fontSize: AppLayout.scaled(context, 13),
      fontWeight: FontWeight.w600,
    );
    final normalizedBio = profileBio.trim();
    final bioHeight = normalizedBio.isEmpty
        ? 0.0
        : 8 +
              textHeight(
                normalizedBio,
                bioStyle,
                maxLines: null,
                maxWidth: MediaQuery.sizeOf(context).width - 32,
              );
    // SliverAppBar.bottom 与 flexible space 叠层会吃掉约 2.5px；外部高度需同时 / SliverAppBar.bottom and flexible space stacking will eat about 2.5px; the external height needs to be simultaneously
    // 扣除分类文字内部顶部间距并补回叠层，才能得到产品定义的 15px 视觉间距。 / Only by deducting the top spacing inside the classified text and making up for the layering, the 15px visual spacing defined by the product can be obtained.
    const statsToCategoryOuterGap =
        statsToCategoryVisualGap - ProfileCategoryTabs.labelTopPadding + 2.5;
    return 44 +
        8 +
        textHeight('昵称', nameStyle) +
        3 +
        textHeight(
          _IdentityDetails.label(context, cidNumber),
          cidStyle,
          maxLines: null,
          maxWidth: MediaQuery.sizeOf(context).width - 32,
        ) +
        bioHeight +
        12 +
        textHeight('0 关注者', statStyle, rich: true) +
        statsToCategoryOuterGap;
  }

  /// 链上身份档位；无有效会员时徽章据此分色（访客金/投票蓝/竞选红）。 / On-chain identity file; when there is no valid member, the badge will be colored according to this (visitor gold/voting blue/election red).
  String? get _identityLevel => cidLevel ?? profile?.cidLevel;

  /// 会员信号；有效态与合法档位共同决定会员徽章的档位色和对勾。 / Member signal; the valid status and the legal gear jointly determine the gear color and check of the member badge.
  String? get _membershipLevel => confirmedMembershipActive == true
      ? confirmedMembershipLevel
      : profile?.memberLevel;
  bool get _membershipActive =>
      confirmedMembershipActive ?? profile?.membergateActive ?? false;

  String get _name {
    return ProfilePresentation.forIdentityKey(
      cidNumber,
    ).resolveDisplayName(publicName: profile?.displayName);
  }

  @override
  Widget build(BuildContext context) {
    final profileBio = profile?.profileBio.trim() ?? '';
    return ColoredBox(
      color: AppTheme.surfaceCard,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 头像下半部与右上三图标同处一带；头像另由 Positioned 跨压头图。 / The lower half of the avatar is in the same place as the three icons in the upper right corner; the avatar is also positioned across the header.
                SizedBox(
                  height: _avatarOverlap + 4,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: AppLayout.scaled(context, 10),
                      ),
                      child: actions,
                    ),
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 8)),
                Text(
                  _name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: AppLayout.scaled(context, 18),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: AppLayout.scaled(context, 3)),
                _IdentityDetails(cidNumber: cidNumber),
                if (profileBio.isNotEmpty) ...[
                  SizedBox(height: AppLayout.scaled(context, 8)),
                  Text(
                    profileBio,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: AppLayout.scaled(context, 13),
                      height: 1.45,
                    ),
                  ),
                ],
                SizedBox(height: AppLayout.scaled(context, 12)),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _Stat(
                        value: profile?.mutualFollowing ?? 0,
                        label: '互关',
                        onTap: onMutualFollowing,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 18)),
                      _Stat(
                        value: profile?.following ?? 0,
                        label: '关注',
                        onTap: onFollowing,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 18)),
                      _Stat(
                        value: profile?.followers ?? 0,
                        label: '关注者',
                        onTap: onFollowers,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            left: AppLayout.scaled(context, 16),
            top: -_avatarOverlap,
            child: ProfileAvatar(
              size: _avatarSize,
              watchChain: watchChain,
              cidLevel: _identityLevel,
              memberLevel: _membershipLevel,
              memberUser: memberUser,
              memberAccountId: memberAccountId,
              badgeUserContext: badgeUserContext,
              membershipKnown: confirmedMembershipActive != null,
              membergateActive: _membershipActive,
              imagePath: avatarPath,
              imageUrl: avatarUrl,

              imageProvider: avatarImage,
              userImageSet: profile?.avatarKey?.trim().isNotEmpty == true,
              seed: cidNumber,
              borderColor: AppTheme.surfaceCard,
              borderWidth: 4,
              borderRadius: 14,
            ),
          ),
        ],
      ),
    );
  }
}

class _IdentityDetails extends StatelessWidget {
  const _IdentityDetails({required this.cidNumber});

  final String cidNumber;

  static String label(BuildContext context, String value) {
    final cid = value.trim();
    final language = Language.of(context);
    return cid.isEmpty
        ? language.cidUnavailable
        : language.uiIdentityCidNumber(cid);
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      label(context, cidNumber),
      style: TextStyle(
        color: AppTheme.textTertiary,
        fontSize: AppLayout.scaled(context, 12),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, this.onTap});

  final int value;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      // 三项关系统计必须保持同一行；大字体下允许横向查看完整内容，不能把 / The three-term relationship statistics must be kept in the same line; the full content is allowed to be viewed horizontally under the large font, and the full content cannot be
      // 系统已经放大的文字再缩回去。 / The text that has been enlarged by the system will be retracted.
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$value ',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: AppLayout.scaled(context, 13),
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(
              text: label,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: AppLayout.scaled(context, 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 绘制折叠虚化头图和渐变资料区及居中标题。 / Draw the folded boke header and gradient data area and the title in the middle.

/// 推特式折叠头部：顶部短头图（折叠时渐进虚化）+ 头图下方白底资料区。 / Twitter-style folding head: short header at the top (gradual blur when folded) + white background data area below the header.
///
/// 展开态呈「短头图在上、白底资料在下、头像跨压头图下缘」的推特结构；上滑时 / The unfolded state shows the Twitter structure of "the short header picture is at the top, the white background data is at the bottom, and the avatar spans the bottom edge of the head picture"; when sliding up
/// 头图渐进虚化、资料区淡出，折叠满时浮现居中标题（分类标签由外层 SliverAppBar / The header picture gradually blurs, the data area fades out, and the central title emerges when it is full (the classification label is from the outer layer SliverAppBar
/// 的 bottom 固定吸顶）。虚化只作用于头图单图层（[ImageFiltered]），不使用全屏 / The bottom is fixed to the ceiling). Bokeh only works on the single layer of the header ([ImageFiltered]) and does not use the full screen.
/// [BackdropFilter]，避免每帧重算整屏。 / [BackdropFilter], avoid recalculation of the whole screen per frame.
class CollapsibleHeader extends StatelessWidget {
  const CollapsibleHeader({
    super.key,
    required this.expandedHeight,
    required this.bannerHeight,
    required this.bottomHeight,
    required this.foreground,
    required this.collapsedTitle,
    this.banner,
    this.collapsedBanner,
  });

  /// SliverAppBar 的 expandedHeight（不含状态栏），用于换算折叠比例。 / The expandedHeight of SliverAppBar (without the status bar) is used to calculate the folding ratio.
  final double expandedHeight;

  /// 顶部头图高度（不含状态栏）；资料区从头图下缘开始。 / The height of the top header (excluding the status bar); the data area starts from the lower edge of the header.
  final double bannerHeight;

  /// SliverAppBar 底部分类栏高度；折叠比例必须把它计入最小高度。 / The height of the classification bar at the bottom of SliverAppBar; the folding ratio must be included in the minimum height.
  final double bottomHeight;

  /// 头图下方的白底资料主体（头像/名/计数等），随折叠淡出。 / The white background data body (avatar/name/count, etc.) below the head picture fades out with folding.
  final Widget foreground;

  /// 折叠满时浮现的居中标题。 / The central title that emerges when the fold is full.
  final String collapsedTitle;

  /// 头图图层；为空时纯品牌色平铺。 / Head map layer; flat for empty time pure brand color.
  final Widget? banner;

  /// 完全折叠后固定铺在状态栏安全区和工具栏下方的同一真实背景图。 / After being completely folded, the same real background picture is laid under the status bar safety area and the toolbar.
  ///
  /// 该图层不参与展开头图的强模糊，也不依赖 AppBar 透明色“透出”页面。 / The layer does not participate in the strong blurring of the unfolding header, nor does it rely on the AppBar transparent color "through" page.
  final Widget? collapsedBanner;

  static const double _maxBlurSigma = 18;

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    final toolbarExtent = kToolbarHeight + topPadding;
    final minHeight = toolbarExtent + bottomHeight;
    final maxHeight = expandedHeight + topPadding;
    final bannerBottom = topPadding + bannerHeight;

    return LayoutBuilder(
      builder: (context, constraints) {
        final span = (maxHeight - minHeight).clamp(1.0, double.infinity);
        final scroll = (maxHeight - constraints.maxHeight).clamp(0.0, span);
        final collapse = scroll / span;
        // 长资料先滚动完超屏部分，再按原规则淡出；普通高度的位移仍为0。 / The long data scrolls through the super-screen part first, and then fades out according to the original rules; the displacement of the normal height is still 0.
        final viewport =
            MediaQuery.sizeOf(context).height -
            MediaQuery.paddingOf(context).bottom;
        final overflow = (maxHeight - viewport).clamp(0.0, span - 1);
        final offset = scroll.clamp(0.0, overflow);
        final foregroundCollapse = ((scroll - overflow) / (span - overflow))
            .clamp(0.0, 1.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            // 白底铺满，头图下方即为白色资料区。 / The white background is covered, and below the header is the white data area.
            const Positioned.fill(
              child: ColoredBox(color: AppTheme.surfaceCard),
            ),
            // 顶部短头图：折叠时渐进虚化。 / Short header at the top: gradual blur when folding.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: bannerBottom,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: _maxBlurSigma * collapse,
                  sigmaY: _maxBlurSigma * collapse,
                  tileMode: TileMode.decal,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 品牌色平铺兜底：无背景图或加载失败时透出。 / Flat brand-color fallback, visible when there is no background image or when loading fails.
                    const ColoredBox(color: AppTheme.primary),
                    if (banner != null) Positioned.fill(child: banner!),
                    // 压暗层保证返回/菜单/标题白字在头图上可读。 / The dark layer ensures that the return/menu/title white characters are readable on the header picture.
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x22000000), Color(0x38000000)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // 完全折叠态必须明确绘制真实背景，不能把“Material 透明”等同于“显示背景”。 / The completely folded state must clearly draw the real background, and "Material transparency" cannot be equimated with "display background".
            // 独立固定层只覆盖状态栏安全区和工具栏，分类栏仍由外层保持白底。 / The independent fixed layer only covers the status bar security area and toolbar, and the classification bar is still white from the outer layer.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: toolbarExtent,
              child: Opacity(
                key: const ValueKey('profile-collapsed-background-opacity'),
                opacity: collapse,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: AppTheme.primary),
                    if (collapsedBanner != null)
                      Positioned.fill(child: collapsedBanner!),
                  ],
                ),
              ),
            ),
            // 折叠满时浮现的居中标题。 / The central title that emerges when the fold is full.
            Positioned(
              top: topPadding,
              left: AppLayout.scaled(context, 56),
              right: AppLayout.scaled(context, 56),
              height: kToolbarHeight,
              child: Opacity(
                opacity: collapse,
                child: Center(
                  child: Text(
                    collapsedTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: AppLayout.scaled(context, 16),
                      fontWeight: FontWeight.w600,
                      shadows: const [
                        Shadow(
                          color: Color(0x99000000),
                          blurRadius: 8,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 资料区：超屏时先随原页面上移，读完后淡出；头像仍跨压头图下缘。 / Data area: When the screen is over, move to the original page first, and fade out after reading; the avatar still crosses the lower edge of the header picture.
            Positioned(
              top: bannerBottom - offset,
              left: 0,
              right: 0,
              child: Opacity(
                opacity: 1 - foregroundCollapse,
                child: IgnorePointer(
                  ignoring: foregroundCollapse > 0.5,
                  child: foreground,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// 按帖子语义展示竞选、文章、视频和公文互斥分类。 / Display campaigns, articles, videos and official documents according to the semantics of posts.

/// 用户主页四类互斥内容：竞选优先，普通文章归文章，普通视频归视频， / There are four types of mutually exclusive content on the user's homepage: election priority, ordinary articles belong to articles, ordinary videos belong to videos,
/// 其余普通公文（纯文字或图片）归公文。底层使用 / The rest of the ordinary official documents (pure text or pictures) are official documents. Use at the bottom
/// posts 数据语义，避免展示文案调整污染 API 与存储契约。 / Posts data semantics, avoid display copy adjustment pollution API and storage contract.
/// 用户主页装配帖子内容所需的入口。
abstract interface class UserProfileContent {
  Widget buildTab(
    BuildContext context, {
    required ProfileTab tab,
    required int revision,
    required String cidNumber,
    required SquareSession? session,
    required bool sessionReady,
    required Future<SquareSession?> Function() onSessionExpired,
    required void Function(SquareApiException) onAccessDenied,
    required bool isSelf,
    required bool refreshFailed,
    required VoidCallback onChanged,
  });
  Future<void> warmLocalPosts(String cidNumber);
  Future<void> syncOwnPosts(SquareSession session, bool Function() isCurrent);
}

enum ProfileTab {
  posts('公文'),
  campaign('竞选'),
  videos('视频'),
  articles('文章');

  const ProfileTab(this.label);

  final String label;
}

/// 折叠头下方固定的分类标签栏（挂在 SliverAppBar.bottom，折叠后固定）。 / The fixed classification tab bar under the folding head (hangs on SliverAppBar.bottom, fixed after folding).
///
/// 屏幕边缘到首尾文字、相邻分类文字之间共五段视觉空隙必须相等。间距按当前 / A total of five visual gaps between the edge of the screen and the first and last text and the adjacent classified text must be equal. The spacing is according to the current
/// 可用宽度、平台字体和系统文字倍率动态计算，不能依赖等宽 Tab 或固定像素。 / It can be dynamically calculated with width, platform font and system text magnification, and cannot rely on equal width Tab or fixed pixels.
class ProfileCategoryTabs extends StatelessWidget
    implements PreferredSizeWidget {
  const ProfileCategoryTabs({
    super.key,
    this.controller,
    this.posts = 0,
    this.campaigns = 0,
    this.videos = 0,
    this.articles = 0,
  });

  final TabController? controller;
  final int posts;
  final int campaigns;
  final int videos;
  final int articles;

  /// 分类栏保持紧凑，避免 Tab 默认高度在统计文字下方制造假空白。 / The classification bar should be compact to avoid the default height of Tab from creating fake spaces under the statistical text.
  static const double height = 36;

  /// 增高后的分类栏上下留白保持均衡，不恢复 Material 默认的过高 Tab。 / Leave white white above and below in the increased classification bar to maintain balance, and do not restore the default overheight Tab of Material.
  static const double labelTopPadding = 8;

  static final TextStyle _labelStyle = TextStyle(
    fontSize: AppLayout.scaledValue(16),
    fontWeight: FontWeight.w700,
  );

  /// 数量作为分类名称的次级信息，字号和字重必须明显更轻，不与分类名称争夺层级。 / As the secondary information of the classification name, the font size and word weight must be significantly lighter, and do not compete with the classification name for the hierarchy.
  static final TextStyle _countStyle = TextStyle(
    color: AppTheme.textTertiary,
    fontSize: AppLayout.scaledValue(11),
    fontWeight: FontWeight.w400,
  );

  /// Flutter 可滚动 TabBar 对混合字号 TextSpan 的实际取整宽度比 TextPainter 汇总值 / Flutter scrollable TabBar The actual whole width of the mixed font size TextSpan is better than the summary value of TextPainter
  /// 多 2.2px；计算间距时先扣除，避免仅最右侧空隙比其余四段更窄。 / 2.2px more; deduct first when calculating the spacing to avoid only the rightmost gap being narrower than the other four segments.
  static const double _trailingLayoutBoundary = 2.2;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  int _countOf(ProfileTab tab) => switch (tab) {
    ProfileTab.posts => posts,
    ProfileTab.campaign => campaigns,
    ProfileTab.videos => videos,
    ProfileTab.articles => articles,
  };

  TextSpan _labelSpan(ProfileTab tab) => TextSpan(
    children: [
      TextSpan(text: tab.label, style: _labelStyle),
      TextSpan(text: '{${_countOf(tab)}}', style: _countStyle),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.surfaceCard,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textDirection = Directionality.of(context);
          final textScaler = MediaQuery.textScalerOf(context);
          final labelsWidth = ProfileTab.values.fold<double>(0, (sum, tab) {
            final painter = TextPainter(
              text: _labelSpan(tab),
              textDirection: textDirection,
              textScaler: textScaler,
              maxLines: 1,
            )..layout();
            return sum + painter.width;
          });
          // 四项复合文字形成左外侧、三段内部、右外侧共五段空隙。TabBar 的外部 / The four composite characters form a total of five gaps on the left outer side, three insides, and on the right outer side. The outside of TabBar
          // padding 与每个标签的单侧 padding 各取空隙的一半，组合后恰好相等。 / The padding and the single-sided padding of each label take half of the gap, which is exactly equal after combination.
          final visualGap =
              ((constraints.maxWidth - labelsWidth - _trailingLayoutBoundary) /
                      (ProfileTab.values.length + 1))
                  .clamp(0.0, double.infinity)
                  .toDouble();
          final halfGap = visualGap / 2;
          final gapInsets = EdgeInsetsDirectional.symmetric(
            horizontal: halfGap,
          );
          return TabBar(
            controller: controller,
            isScrollable: true,
            // 显式使用 start，禁止 Material 3 默认 startOffset 再注入 52px。 / Explicitly use start, prohibiting Material 3 default startOffset and then injecting 52px.
            tabAlignment: TabAlignment.start,
            padding: gapInsets,
            labelPadding: gapInsets,
            labelColor: AppTheme.primary,
            unselectedLabelColor: AppTheme.textPrimary,
            indicatorColor: AppTheme.primary,
            indicatorSize: TabBarIndicatorSize.label,
            dividerColor: AppTheme.divider,
            labelStyle: _labelStyle,
            unselectedLabelStyle: _labelStyle,
            tabs: [
              for (final tab in ProfileTab.values)
                Tab(
                  height: height,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(top: labelTopPadding),
                      child: Text.rich(
                        _labelSpan(tab),
                        key: ValueKey<String>('profile-tab-${tab.name}'),
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// 呈现关注、私信及发帖通知开关，协调当前关系动作。 / Present follow, private message and posting notification switches to coordinate the current relationship actions.

/// 头像行右上角对主页主人的操作；本人仅显示通用关注/取关入口。 / The operation of the owner of the homepage in the upper right corner of the avatar line; I only show the general follow/releaving entrance.
///
/// 通知 = 关注后收其发帖通知（红点+声音）、聊天 = 给该用户发消息、关注 = 关注/取关该用户。 / Notification = receive their posting notification (red dot + sound) after following, chat = send a message to the user, follow = follow/unfollow the user.
/// 通知归属挂在关注关系上：关注即默认开通知，铃铛按用户静音/取消静音；未关注时点铃铛提示先关注。 / Notification attribution hangs on the follow-up relationship: if you follow, the notification will be turned on by default, and the bell will be muted/unmute by the user; when you are not following, press the bell to prompt you to follow first.
/// 本人不显示通知、私信和订阅入口；编辑资料仍在右上 ⋮ 菜单。 / I don't show notifications, private messages and subscription entrances; editing materials are still in the upper right corner ⋮ menu.
class ProfileActionIcons extends StatelessWidget {
  const ProfileActionIcons({
    super.key,
    required this.isSelf,
    required this.isFollowing,
    this.isNotifying = false,
    this.enabled = true,
    this.leading,
    this.onNotify,
    this.onChat,
    this.onToggleFollow,
  });

  final bool isSelf;
  final bool isFollowing;

  /// 是否已开启该用户的发帖通知（= 已关注且未静音）；铃铛据此高亮/实心。 / Whether the user's posting notification has been turned on (= followed and not muted); the bell is highlighted/solid according to this.
  final bool isNotifying;

  /// false=操作暂不可用；本人关系由isSelf控制，不禁止自关注。 / false=Operation is temporarily unavailable; my relationship is controlled by isSelf, and self-following is not prohibited.
  final bool enabled;

  /// 可选的创作者订阅入口；有有效创作者计划才构建，固定在通知图标左侧。 / Optional creator subscription entrance; only built with a valid creator plan, fixed on the left side of the notification icon.
  /// 入口只占本操作行的横向空间，不得改变主页资料区高度。 / The entrance only occupies the horizontal space of this operation line, and the height of the home page data area must not be changed.
  final Widget? leading;

  /// 通知：开/关该用户发帖通知（须已关注）。 / Notice: Turn on/off the user's posting notification (must have been followed).
  final VoidCallback? onNotify;

  /// 聊天：给该用户发消息。 / Chat: Send a message to the user.
  final VoidCallback? onChat;

  /// 关注：关注/取关该用户。 / Follow: Follow/ Unfollow the user.
  final VoidCallback? onToggleFollow;

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[
      if (!isSelf)
        _CircleIcon(
          icon: isNotifying
              ? Icons.notifications_active
              : Icons.notifications_outlined,
          tooltip: isNotifying ? '已开启通知' : '通知',
          active: enabled && isNotifying,
          onTap: enabled ? onNotify : null,
        ),
      if (!isSelf)
        _CircleIcon(
          icon: Icons.chat_bubble_outline,
          tooltip: '发消息',
          onTap: enabled ? onChat : null,
        ),
      _CircleIcon(
        icon: isFollowing ? Icons.how_to_reg : Icons.person_add_alt,
        tooltip: isFollowing ? '已关注' : '关注',
        active: enabled && isFollowing,
        onTap: enabled ? onToggleFollow : null,
      ),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isSelf) ?leading,
        for (final button in buttons)
          Padding(
            padding: EdgeInsets.only(left: AppLayout.scaled(context, 8)),
            child: button,
          ),
      ],
    );
  }
}

class _CircleIcon extends StatelessWidget {
  const _CircleIcon({
    required this.icon,
    required this.tooltip,
    this.active = false,
    this.onTap,
  });

  final IconData icon;
  final String tooltip;

  /// 激活态（如已关注）用品牌色描边与图标高亮。 / The activation state (if it has been followed) is highlighted with brand color strokes and icons.
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // onTap==null 视为禁用：图标与描边转灰，不可点。 / onTap==null is considered disabled: icons and strokes turn gray and cannot be clicked.
    final disabled = onTap == null;
    final color = disabled
        ? AppTheme.textTertiary
        : (active ? AppTheme.primary : AppTheme.textSecondary);
    return Material(
      color: AppTheme.surfaceCard,
      shape: CircleBorder(
        side: BorderSide(
          color: disabled
              ? AppTheme.border
              : (active ? AppTheme.primary : AppTheme.border),
          width: active ? 1 : 0.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(AppLayout.scaled(context, 7)),
          child: Icon(
            icon,
            color: color,
            size: AppLayout.scaled(context, 20),
            semanticLabel: tooltip,
          ),
        ),
      ),
    );
  }
}

// 展示用户码及按本人权限提供的资料编辑和注销菜单。 / Display the user code and the information editing and logout menu provided by yourself.

enum ProfileMenuAction { userCode, editProfile, deleteAccount }

/// 右上角竖三点菜单：用户码常驻；编辑资料和注销用户仅本人。 / Vertical three-point menu in the upper right corner: the user code is permanent; the user who edits and logs out is only for himself.
class ProfileKebabMenu extends StatelessWidget {
  const ProfileKebabMenu({
    super.key,
    required this.isSelf,
    this.onUserCode,
    this.onEditProfile,
    this.onDeleteAccount,
  });

  final bool isSelf;
  final VoidCallback? onUserCode;
  final VoidCallback? onEditProfile;

  /// 注销用户（仅本人，破坏性）：硬删除该用户在 Cloudflare 的全部数据。 / Log out of the user (only myself, destructive): hard delete all the data of the user in Cloudflare.
  final VoidCallback? onDeleteAccount;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<ProfileMenuAction>(
      // 背景图明暗不定：三点图标套一枚半透明深色圆形底衬，保证白色图标始终可读。 / The background picture is uncertain: the three-point icon is covered with a translucent dark round background to ensure that the white icon is always readable.
      padding: EdgeInsets.zero,
      icon: CircleAvatar(
        radius: AppLayout.scaled(context, 18),
        backgroundColor: Colors.black.withValues(alpha: 0.32),
        child: Icon(
          Icons.more_vert,
          size: AppLayout.scaled(context, 22),
          color: Colors.white,
        ),
      ),
      onSelected: (action) {
        switch (action) {
          case ProfileMenuAction.userCode:
            onUserCode?.call();
            break;
          case ProfileMenuAction.editProfile:
            onEditProfile?.call();
            break;
          case ProfileMenuAction.deleteAccount:
            onDeleteAccount?.call();
            break;
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          enabled: onUserCode != null,
          value: ProfileMenuAction.userCode,
          child: _MenuRow(icon: Icons.qr_code_2, label: '用户码'),
        ),
        if (isSelf)
          PopupMenuItem(
            enabled: onEditProfile != null,
            value: ProfileMenuAction.editProfile,
            child: _MenuRow(icon: Icons.edit_outlined, label: '编辑资料'),
          ),
        // 注销放末位（破坏性），仅本人可见，红色区分。 / Cancel the last position (destructive), only the person can see, red is distinguished.
        if (isSelf)
          PopupMenuItem(
            enabled: onDeleteAccount != null,
            value: ProfileMenuAction.deleteAccount,
            child: _MenuRow(
              icon: Icons.no_accounts,
              label: '注销用户',
              color: AppTheme.danger,
            ),
          ),
      ],
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;

  /// 行主色；破坏性项传 [AppTheme.danger]，其余用默认次要色。 / The main color; destructive item transmission [AppTheme.danger], and the rest use the default secondary color.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final rowColor = color ?? AppTheme.textSecondary;
    return Row(
      children: [
        Icon(icon, size: AppLayout.scaled(context, 20), color: rowColor),
        SizedBox(width: AppLayout.scaled(context, 12)),
        Text(label, style: TextStyle(color: color)),
      ],
    );
  }
}

// 统一显示受保护头像、默认图形和身份徽章。 / Uniform display of protected avatars, default graphics and identity badges.

/// 用户公开资料统一头像。用户主页与通讯录共用同一套圆角、默认头像和身份徽章， / Users' public information unifies the avatar. The user's homepage and address book share the same set of rounded corners, default avatars and identity badges.
/// 避免不同入口把同一个用户展示成两套视觉身份。 / Avoid different entrances showing the same user into two sets of visual identities.
class ProfileAvatar extends StatefulWidget {
  /// 聊天和通讯录小头像的徽章外露距离。
  static const double compactBadgeOverflow = 4;

  const ProfileAvatar({
    super.key,
    required this.seed,
    required this.size,
    this.imagePath,
    this.imageUrl,

    this.imageProvider,
    this.userImageSet,
    this.cidLevel,
    this.memberLevel,
    this.membergateActive = false,
    this.memberUser,
    this.memberAccountId,
    this.badgeUserContext,
    this.resolveMemberUser = false,
    this.membershipKnown = false,
    this.borderColor,
    this.borderWidth = 0,
    this.borderRadius,
    this.showBadge = true,
    this.watchChain = true,
    this.badgeOverflow = 2,
  });

  final String seed;
  final double size;
  final String? imagePath;
  final String? imageUrl;

  /// 资料和名片图片统一使用当前会话的受保护读取器。 / Data and business card pictures use the protected reader of the current session uniformly.
  final ImageProvider? imageProvider;

  /// null 时按 imagePath/imageUrl/imageProvider 推导。明确为 true 表示用户已经设置图片；即使本机 / Derive by imagePath/imageUrl/imageProvider when null. It is clear that true means that the user has set the picture; even if the machine
  /// 缓存和网络暂不可用，也只能显示中性占位，不能冒充“从未设置”回退内置随机图。 / If both cache and network are temporarily unavailable, show only a neutral placeholder; never pretend the image was never set and substitute a built-in random image.
  final bool? userImageSet;
  final String? cidLevel;
  final String? memberLevel;
  final bool membergateActive;
  final ServiceUserIdentity? memberUser;

  /// 本人头像同时匹配当前账户与完整用户身份。
  final String? memberAccountId;
  final CurrentUserContext? badgeUserContext;
  final bool resolveMemberUser;
  final bool membershipKnown;
  final Color? borderColor;
  final double borderWidth;
  final double? borderRadius;
  final bool showBadge;
  final bool watchChain;

  /// 徽章向头像右下角外溢的逻辑像素。默认值保持各公共列表现状；需要抵消头像边框或 / The logical pixel overflowing from the badge to the lower right corner of the avatar. The default value maintains the status of each public list; it needs to offset the avatar border or
  /// 特殊头部视觉边界时，由调用入口明确覆盖，徽章样式和身份判断仍只有一套实现。 / When the visual boundary of the special head is clearly covered by the call entrance, there is still only one set of badge style and identity judgment.
  final double badgeOverflow;

  @override
  State<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<ProfileAvatar> {
  ChainDataService? _source;
  AvatarMemberLevels? _avatarLevels;
  CurrentUserContext? _badgeUsers;
  Listenable? _badgeIdentityRevision;
  IdentityBinding? _badgeViewer;
  int _badgeGeneration = 0;
  VoidCallback? _release;
  @override
  void initState() {
    super.initState();
    MembershipRevision.instance.listenable.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final levels =
        context.read<AvatarMemberLevels?>() ?? MembershipAccess.avatarLevels;
    if (!identical(_avatarLevels, levels)) {
      _avatarLevels?.removeListener(_changed);
      _avatarLevels = levels;
      levels.addListener(_changed);
    }
    _updateBadgeViewer();
    _updateChainSource();
  }

  void _updateBadgeViewer() {
    final readsPeer = widget.showBadge &&
        widget.memberAccountId == null &&
        (widget.memberUser != null || widget.resolveMemberUser);
    final users = readsPeer
        ? widget.badgeUserContext ?? context.read<CurrentUserContext?>()
        : null;
    final revision = users == null
        ? null
        : context.read<AccountSecurityService?>()?.revision;
    if (identical(_badgeUsers, users) &&
        identical(_badgeIdentityRevision, revision)) {
      return;
    }
    _badgeIdentityRevision?.removeListener(_badgeIdentityChanged);
    _badgeIdentityRevision = revision;
    revision?.addListener(_badgeIdentityChanged);
    _badgeUsers = users;
    _badgeViewer = null;
    unawaited(_readBadgeViewer());
  }

  void _badgeIdentityChanged() {
    if (!mounted) return;
    setState(() => _badgeViewer = null);
    unawaited(_readBadgeViewer());
  }

  Future<void> _readBadgeViewer() async {
    final generation = ++_badgeGeneration;
    try {
      final binding = (await _badgeUsers?.resolve())?.binding;
      final user = binding?.userIdentity;
      if (!mounted || generation != _badgeGeneration || user == null) return;
      await _avatarLevels?.restore(user, binding!.accountId);
      if (mounted && generation == _badgeGeneration) {
        setState(() => _badgeViewer = binding);
      }
    } on Object {
      // 当前身份未核实则保持中性徽章，渲染过程不联网。
    }
  }

  void _updateChainSource() {
    final source = widget.watchChain ? context.read<ChainDataService?>() : null;
    if (!identical(source, _source)) {
      _source?.removeListener(_changed);
      _release?.call();
      _source = source;
      _source?.addListener(_changed);
      _bind();
    }
  }

  @override
  void didUpdateWidget(ProfileAvatar old) {
    super.didUpdateWidget(old);
    _updateBadgeViewer();
    if (old.watchChain != widget.watchChain) {
      _updateChainSource();
    } else if (old.seed != widget.seed || old.showBadge != widget.showBadge) {
      _bind();
    }
  }

  void _bind() {
    _release?.call();
    _release = null;
    final yearText = widget.seed.split('-').last;
    final year = int.tryParse(yearText);
    if (widget.showBadge &&
        RegExp(
          r'^[A-Z0-9]+-[A-Z0-9]+-[0-9]{9}-[0-9]{4,10}$',
        ).hasMatch(widget.seed) &&
        // CID 年份采用 u32 的规范十进制，旧四位年份保持不变。 / The CID year adopts the standard decimal system of u32, and the old four-digit year remains unchanged.
        year != null &&
        year <= 0xffffffff &&
        year.toString().padLeft(4, '0') == yearText) {
      _release = _source?.watchCitizen(widget.seed);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _release?.call();
    _source?.removeListener(_changed);
    MembershipRevision.instance.listenable.removeListener(_changed);
    _avatarLevels?.removeListener(_changed);
    _badgeIdentityRevision?.removeListener(_badgeIdentityChanged);
    _badgeGeneration++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _source?.snapshot;
    final radius = widget.borderRadius ?? widget.size * 0.22;
    final cidLevel = _source == null
        ? widget.cidLevel
        : snapshot?.identityBadgeLevel(widget.seed);
    // 本人页使用明确传入的展示快照，短期授权变化不影响该颜色。
    final membership = widget.memberAccountId == null
        ? MembershipAccess.confirmedAvatarMembership(widget.memberUser)
        : null;
    final viewer = _badgeViewer;
    final user = viewer?.userIdentity;
    final supplied = widget.memberUser;
    final useTargetLookup = widget.memberAccountId == null &&
        (widget.resolveMemberUser || supplied != null && supplied != user);
    final target = supplied ??
        (widget.resolveMemberUser && user != null
            ? ServiceUserIdentity(
                cidNumber: widget.seed,
                chainId: user.chainId,
                genesisHash: user.genesisHash,
              )
            : null);
    final other = widget.showBadge &&
            useTargetLookup &&
            user != null &&
            target != null
        ? _avatarLevels?.view(user, viewer!.accountId, target)
        : null;
    final status = other?.status;
    final peerMembershipKnown =
        status == AvatarMemberStatus.active ||
        status == AvatarMemberStatus.inactive;
    final badge = identityBadgeStyle(
      cidNumber: widget.seed,
      cidLevel: cidLevel ?? widget.cidLevel,
      memberLevel:
          membership?.plan?.memberLevel ??
          (peerMembershipKnown ? other?.level : widget.memberLevel),
      membergateActive:
          membership?.allowed ??
          (peerMembershipKnown
              ? status == AvatarMemberStatus.active
              : widget.membergateActive),
      membershipKnown:
          membership != null ||
          peerMembershipKnown ||
          widget.membershipKnown ||
          widget.membergateActive,
    );
    final path = widget.imagePath?.trim();
    final file = path == null || path.isEmpty ? null : File(path);
    final validFile = file?.existsSync() == true;
    final url = widget.imageUrl?.trim();
    final hasUserImage =
        widget.userImageSet ??
        validFile ||
            widget.imageProvider != null ||
            (url != null && url.isNotEmpty);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius + widget.borderWidth),
            border: widget.borderWidth <= 0
                ? null
                : Border.all(
                    color: widget.borderColor ?? AppTheme.surfaceCard,
                    width: widget.borderWidth,
                  ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: validFile
                ? Image.file(
                    file!,
                    fit: BoxFit.cover,
                    width: widget.size,
                    height: widget.size,
                  )
                : widget.imageProvider != null ||
                      (url != null && url.isNotEmpty)
                ? widget.imageProvider == null
                      ? CitizenRemoteImage(
                          url: url!,
                          role: Uri.parse(url).path.contains('/cards/')
                              ? 'card'
                              : 'avatar',
                          width: widget.size,
                          height: widget.size,
                        )
                      : Image(
                          image: widget.imageProvider!,
                          fit: BoxFit.cover,
                          width: widget.size,
                          height: widget.size,
                          frameBuilder: (context, child, frame, syncLoaded) =>
                              syncLoaded || frame != null
                              ? child
                              : const _UserImagePlaceholder(),
                          errorBuilder: (_, _, _) =>
                              const _UserImagePlaceholder(),
                        )
                : hasUserImage
                ? const _UserImagePlaceholder()
                : _StableDefaultAvatar(seed: widget.seed, size: widget.size),
          ),
        ),
        if (widget.showBadge && badge != null)
          Positioned(
            right: -widget.badgeOverflow,
            bottom: -widget.badgeOverflow,
            child: IdentityBadge(
              style: badge,
              size: (widget.size * 0.34).clamp(18, 28),
              tooltip: identityBadgeLabel(badge),
            ),
          ),
      ],
    );
  }
}

class _UserImagePlaceholder extends StatelessWidget {
  const _UserImagePlaceholder();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(color: AppTheme.surfaceMuted);
  }
}

class _StableDefaultAvatar extends StatelessWidget {
  const _StableDefaultAvatar({required this.seed, required this.size});

  final String seed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      ProfilePresentation.forIdentityKey(seed).avatarAsset,
      width: size,
      height: size,
      fit: BoxFit.cover,
    );
  }
}

/// 展示公民 App 注册时保存的用户码。
class UserQrPage extends StatelessWidget {
  const UserQrPage({
    super.key,
    required this.displayName,
    required this.document,
    this.isSelf = false,
  });

  final CitizenQrDocument document;
  final String displayName;
  final bool isSelf;

  @override
  Widget build(BuildContext context) => QrDisplayScaffold(
    title: isSelf ? '我的用户码' : '用户码',
    headline: displayName,
    qrData: document.canonicalText,
    fields: [
      (label: 'CID', value: document.cidNumber!),
      (label: '链ID', value: document.chainId!),
      (label: '创世哈希', value: document.genesisHash!),
    ],
    lastRowVerticalPadding: 4,
    footerText: '扫描此二维码可添加联系人',
  );
}

mixin _ProfileApi on _UserTransport {
  /// 一次解析私有资料图片键，取得门禁 URL、媒体用途和内容哈希。 / One-time analysis of private data picture keys to obtain access control URL, media use and content hash.
  /// 广场帖子媒体由 Worker 返回受CID及会员门禁保护的 HTTPS 绝对地址，不经过本方法。 / The square post media returns the HTTPS absolute address protected by the citizen number and member access control by the Worker without going through this method.
  @override
  ({String url, String kind, String hash}) resolveProfileMedia(
    String objectKey,
  ) {
    final asset = CitizenProfile.parseAssetKey(objectKey);
    if (asset == null) {
      throw const SquareApiException('资料资源必须属于准确CID和类型');
    }
    return (
      url: '$baseUrl/user/profiles/${asset.cid}/assets/${asset.kind}',
      kind: asset.kind,
      hash: asset.hash,
    );
  }

  /// 获取当前服务登记域的最小名片及目标的完整用户键。
  Future<CitizenProfileCard> fetchUserCard({
    required String cidNumber,
    SquareSession? session,
    ServiceUserIdentity? contactUser,
  }) async {
    final data = await getProtectedJson(
      '/user/cards/${Uri.encodeComponent(cidNumber)}${_cardScope(contactUser)}',
      session: session,
    );
    final card = data['card'];
    if (data['is_ok'] != true ||
        card is! Map<String, dynamic> ||
        card['cid_number'] != cidNumber ||
        card['display_name'] is! String ||
        card['profile_at'] is! int) {
      throw const SquareApiException('聊天资料卡响应无效');
    }
    final user = _verifiedProfileOwner(data['user'], cidNumber);
    if (user != null &&
        (contactUser != null && user != contactUser ||
            session != null && !_profileMatchesRegistry(user, session))) {
      throw const SquareApiException('名片身份归属不一致');
    }
    return CitizenProfileCard(card, user: user);
  }

  String _cardScope(ServiceUserIdentity? user) {
    if (user == null) return '';
    return '?${Uri(queryParameters: {'chain_id': user.chainId, 'genesis_hash': user.genesisHash}).query}';
  }

  String cardAvatarUrl(String cidNumber, {ServiceUserIdentity? contactUser}) =>
      '$baseUrl/user/cards/${Uri.encodeComponent(cidNumber)}/avatar${_cardScope(contactUser)}';

  Future<CitizenProfile> fetchUserProfile({
    required String cidNumber,
    SquareSession? session,
  }) async =>
      (await _fetchProfile(cidNumber: cidNumber, session: session)).profile;

  Future<({CitizenProfile profile, bool? realNameIdentity})> _fetchProfile({
    required String cidNumber,
    SquareSession? session,
    bool readRealName = false,
    CitizenProfile? known,
  }) async {
    final path = '/user/profiles/${Uri.encodeComponent(cidNumber)}';
    final generation = CitizenProfileCache.readGeneration(cidNumber);
    Map<String, dynamic> data;
    try {
      data = await getProtectedJson(
        known == null ? path : '$path?known_profile_at=${known.profileAt}',
        session: session,
        generation: generation,
      );
    } on SquareApiException catch (error) {
      if (known == null ||
          error.statusCode != 400 ||
          error.errorCode != 'invalid_api_target') {
        rethrow;
      }
      data = await getProtectedJson(
        path,
        session: session,
        generation: generation,
      );
    }
    final user = _verifiedProfileOwner(data['user'], cidNumber);
    if (user != null &&
        session != null &&
        !_profileMatchesRegistry(user, session)) {
      throw const SquareApiException('主页身份归属不一致');
    }
    final state = data['profile_state'];
    final body = data['profile'];
    final Map<String, dynamic> profile;
    if (body is Map<String, dynamic>) {
      profile = body;
    } else if (known != null &&
        user != null &&
        user == known.userIdentity &&
        state is Map<String, dynamic> &&
        state['profile_at'] is int &&
        (state['profile_at'] as int) >= 0 &&
        (state['profile_at'] as int) <= known.profileAt) {
      profile = {
        ...known.toJson(),
        'counts': state['counts'],
        'is_following': state['is_following'],
        'is_followed_by': state['is_followed_by'],
        'is_notifying': state['is_notifying'],
      };
    } else {
      throw const SquareApiException('用户主页响应缺少资料数据');
    }
    final status = readRealName ? data['real_name_identity'] : null;
    if (readRealName &&
        (!data.containsKey('real_name_identity') ||
            (status != null && status is! bool))) {
      throw const SquareApiException('服务端实名回执无效');
    }
    return (
      profile: CitizenProfile.fromJson({...profile, 'user': user?.toJson()}),
      realNameIdentity: status as bool?,
    );
  }

  /// 申请头像/背景上传授权：返回object_key与短期上传URL；请求摘要只有原成品一份。 / Apply for avatar/background upload authorization: return object_key and short-term upload URL; request only one original finished product.
  Future<({String objectKey, String uploadUrl})> prepareProfileAsset({
    required SquareSession session,
    required String uploadKind,
    required String contentType,
    required int byteSize,
    required String contentHash,
  }) async {
    final data = await postProtectedJson('/user/profile/assets', {
      'upload_kind': uploadKind,
      'content_type': contentType,
      'byte_size': byteSize,
      'content_hash': contentHash,
    }, session: session);
    final key = requireResponseString(data, 'object_key');
    if (key != 'i/${session.cidNumber}/$uploadKind/$contentHash') {
      throw const SquareApiException('资料上传授权与请求不一致');
    }
    return (objectKey: key, uploadUrl: _profileUploadUrl(data));
  }

  String _profileUploadUrl(Map<String, dynamic> data) {
    final id = requireResponseString(data, 'upload_id');
    if (data['http_method'] != 'PUT' ||
        responseInt(data['expires_at']) <=
            DateTime.now().millisecondsSinceEpoch) {
      throw const SquareApiException('资料上传授权无效或过期');
    }
    return CitizenServeApiConfig.capability(
      baseUrl,
      requireResponseString(data, 'upload_url'),
      '/user/profile/assets/${Uri.encodeComponent(id)}',
    ).toString();
  }

  /// 仅完整资料头像/背景的只读传输。读取器不持有证明头；外层每次重试都会重新send。 / Read-only transport for complete profile avatars/backgrounds only. The reader holds no proof headers; the outer layer sends a fresh request for every retry.
  /// 底层沿用本客户端的HTTPS传输，重试包装须放在此读取器外层以逐次获取证明。 / The bottom layer follows the HTTPS transmission of this client, and the retry packaging must be placed on the outer layer of this reader to obtain the certificate one by one.
  http.Client profileMediaClient(SquareSession session) =>
      _ProfileMediaClient(this, session);

  /// 每次GET（含Range/条件请求）现签实际方法、原始路径及空正文，不复用证明。 / Each GET (including Range/conditional request) now signs the actual method, original path and empty text, and does not reuse the proof.
  Future<http.StreamedResponse> openProfileMedia(
    String url, {
    required SquareSession session,
    String? range,
    String? ifRange,
    String? ifNoneMatch,
  }) async {
    final uri = Uri.tryParse(url);
    final prefix = '${baseUri.path}/user/profiles/';
    final tail = uri?.path.startsWith(prefix) == true
        ? uri!.path.substring(prefix.length)
        : '';
    final target = RegExp(
      r'^([A-Za-z0-9][A-Za-z0-9-]{0,31})/assets/(avatar|banner)$',
    ).firstMatch(tail);
    if (uri == null ||
        target == null ||
        uri.scheme != 'https' ||
        uri.origin != baseUri.origin ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.toString() !=
            serviceUri(
              '/user/profiles/${target.group(1)}/assets/${target.group(2)}',
            ).toString()) {
      throw const SquareApiException('资料媒体地址必须是当前服务的准确头像或背景路径');
    }
    if (!session.isUsable) {
      throw const SquareApiException('资料媒体会话已失效', errorCode: 'session_expired');
    }
    final request = http.Request('GET', uri)..followRedirects = false;
    if (range != null) request.headers['range'] = range;
    if (ifRange != null) request.headers['if-range'] = ifRange;
    if (ifNoneMatch != null) request.headers['if-none-match'] = ifNoneMatch;
    final response = await sendProtected(request, session);
    return response;
  }

  Future<http.StreamedResponse> openCardMedia(
    String url, {
    required SquareSession session,
  }) async {
    final uri = Uri.parse(url);
    final target = RegExp(r'^/api/citizenserve/user/cards/([A-Za-z0-9-]+)/avatar$')
        .firstMatch(uri.path);
    final signedIn = session.userIdentity;
    final scoped = target != null
        ? ServiceUserIdentity(
            cidNumber: target.group(1)!,
            chainId: signedIn.chainId,
            genesisHash: signedIn.genesisHash,
          )
        : null;
    if (target == null ||
        uri.origin != baseUri.origin ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (uri.hasQuery &&
            (scoped == null ||
                url != cardAvatarUrl(scoped.cidNumber, contactUser: scoped)))) {
      throw const SquareApiException('名片图片地址无效');
    }
    return sendProtected(
      http.Request('GET', uri)..followRedirects = false,
      session,
    );
  }

  /// 用户小文件只允许 PUT 到同域 Worker，并对原始字节生成设备请求签名。 / User small files only allow PUT to the same domain Worker and request a signature for the original byte generation device.
  Future<void> uploadProfileAsset(
    String uploadUrl,
    Uint8List bytes,
    String contentType, {
    required SquareSession session,
    required String objectKey,
  }) async {
    final uri = baseUri.resolve(uploadUrl);
    if (uri.origin != baseUri.origin ||
        !uri.path.startsWith('${baseUri.path}/user/profile/assets/')) {
      throw const SquareApiException('资源上传地址必须是当前 Worker 的资料上传入口');
    }
    final request = http.Request('PUT', uri)
      ..followRedirects = false
      ..headers['content-type'] = contentType
      ..bodyBytes = bytes;
    final response = await http.Response.fromStream(
      await sendProtected(request, session),
    );
    await session.validateCurrent();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SquareApiException(
        '资源上传失败：${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    if (decodeServiceResponse(response)['object_key'] != objectKey) {
      throw const SquareApiException('资料上传内容回执不一致');
    }
  }

  /// 更新本人公开资料（仅传要改的字段；account_id 由 Worker 从 session 派生）。 / Update your public information (only pass the fields to be changed; account_id is derived from the session by Worker).
  Future<CitizenProfile> updateProfile({
    required SquareSession session,
    String? displayName,
    String? profileBio,
    String? avatarHash,
    String? bannerHash,
  }) async {
    final body = <String, Object?>{
      'display_name': ?displayName,
      'profile_bio': ?profileBio,
      'avatar_hash': ?avatarHash,
      'banner_hash': ?bannerHash,
    };
    final data = await putProtectedJson(
      '/user/profile',
      body,
      session: session,
    );
    final profile = data['profile'];
    if (profile is! Map<String, dynamic>) {
      throw const SquareApiException('更新资料响应缺少资料数据');
    }
    final updated = CitizenProfile.fromJson(profile);
    if (data['is_ok'] != true ||
        updated.cidNumber != session.cidNumber ||
        updated.profileAt <= 0) {
      throw const SquareApiException('资料尚未确认写入云端，请重试');
    }
    CitizenProfileCache.invalidateReads(session.cidNumber);
    return updated;
  }

  /// 关注一个身份（写接口带 session；关注者 cid 由 Worker 从 session 派生， / Follow an identity (write interface with session; the follower cid is derived from the session by Worker,
  /// 请求体只带目标身份主键 peer_cid）。 / The request body only has the primary key of the target identity peer_cid).
  Future<void> followUser({
    required SquareSession session,
    required String peerCid,
  }) async {
    await postProtectedJson('/8964/follows', {
      'peer_cid': peerCid,
    }, session: session);
    CitizenProfileCache.invalidateReads(session.cidNumber);
    CitizenProfileCache.invalidateReads(peerCid);
  }

  /// 取消关注一个身份（路径末段 = 目标身份主键 cid_number）。 / Unfollow an identity (the end of the path = the primary key of the target identity cid_number).
  Future<void> unfollowUser({
    required SquareSession session,
    required String peerCid,
  }) async {
    await deleteProtectedJson(
      '/8964/follows/${Uri.encodeComponent(peerCid)}',
      session: session,
    );
    CitizenProfileCache.invalidateReads(session.cidNumber);
    CitizenProfileCache.invalidateReads(peerCid);
  }

  /// 开/关对某关注的发帖通知（通知归属挂在关注关系上；须已关注，未关注 Worker 回 409）。 / Turn on/off the posting notification of a certain follow (the attribution of the notice hangs on the follow relationship; must have been followed, and the worker who has not followed replies 409).
  /// 路径前段 = 目标身份主键 cid_number。 / Path front section = target identity primary key cid_number.
  Future<void> setNotify({
    required SquareSession session,
    required String peerCid,
    required bool enabled,
  }) async {
    await putProtectedJson(
      '/8964/follows/${Uri.encodeComponent(peerCid)}/notify',
      {'enabled': enabled},
      session: session,
    );
    CitizenProfileCache.invalidateReads(session.cidNumber);
    CitizenProfileCache.invalidateReads(peerCid);
  }

  /// 拉取关注、关注者或互关列表（路由末段 = 目标身份主键 cid_number；列表项为 / Pull the list of followers, followers or interconnects (the last segment of the route = the target identity primary key cid_number; the list item is
  /// 目标身份主键 peer_cid）。 / The primary key of the target identity is peer_cid).
  Future<({List<SquareFollowEntry> entries, String? nextCursor})> fetchFollows({
    required String cidNumber,
    required String type,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async {
    final params = <String, String>{
      'cid_number': cidNumber,
      'type': type,
      'limit': '$limit',
    };
    if (cursor != null) {
      params['cursor'] = cursor;
    }
    final query = params.entries
        .map((entry) => '${entry.key}=${Uri.encodeQueryComponent(entry.value)}')
        .join('&');
    final data = await getProtectedJson(
      '/8964/follows?$query',
      session: session,
    );
    final rawEntries = data['items'];
    if (rawEntries is! List) {
      throw const SquareApiException('关注列表响应缺少 entries 列表');
    }
    return (
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(SquareFollowEntry.fromJson)
          .toList(growable: false),
      nextCursor: data['next_cursor'] as String?,
    );
  }
}

/// 同一个请求对象再次send也重建实际GET；旧authorization/证明头永不透传。 / The same request object sends again and rebuilds the actual GET; the old authorization/certificate header will never be transmitted.
/// close只关闭此轻量读取器，不关闭SquareApiClient持有的共享HTTPS客户端。 / Close only turns off this lightweight reader, not the shared HTTPS client held by SquareApiClient.
final class _ProfileMediaClient extends http.BaseClient {
  _ProfileMediaClient(this.api, this.session);
  final _ProfileApi api;
  final SquareSession session;
  bool _closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (_closed || request.method != 'GET' || request.contentLength != 0) {
      throw http.ClientException('资料媒体读取器只接受无正文GET');
    }
    if (request.url.path.startsWith('/api/citizenserve/user/cards/')) {
      return api.openCardMedia(request.url.toString(), session: session);
    }
    return api.openProfileMedia(
      request.url.toString(),
      session: session,
      range: request.headers['range'],
      ifRange: request.headers['if-range'],
      ifNoneMatch: request.headers['if-none-match'],
    );
  }

  @override
  void close() {
    _closed = true;
  }
}
