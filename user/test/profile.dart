// 提供用户资料、会话、作者帖子和资料缓存测试夹具。

import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:async';

import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession, SquareSessionStatus;
import 'package:citizen_square/models.dart';
import 'package:citizen_square/profile.dart' show SquareProfilePostsSource;
import 'package:citizen_square/store.dart';
import '../../chat/test/authentication.dart';
import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution;
import 'package:citizen_user/user.dart'
    show
        CitizenProfile,
        CitizenProfileCard,
        SquareFollowEntry,
        CitizenProfileApi,
        CitizenProfileCache,
        CitizenProfileLoadResult,
        CitizenProfileLoadStatus;

// 提供用户资料、会话和缓存的合成测试实现。 / Provide synthetic test implementation of user data, session and cache.

const String kOwner =
    '0xd43593c715fdd31c61141abd04a99fd6822c8558854ccde39a5684e7a56da27d';

SquareSession fakeSession({String? cidNumber}) => SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'tok',
  userIdentity: ServiceUserIdentity(
    cidNumber: cidNumber ?? "CN220-CTZN2-198805200-2026",
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId: kOwner,
  expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  authenticateRequest: fakeMlsRequestHeaders,
);

class FakeSessionProvider implements SquareSessionProvider {
  FakeSessionProvider(this.session, {this.citizenId});

  final SquareSession? session;
  final String? citizenId;

  @override
  Future<String?> currentCitizenId() async => citizenId ?? session?.cidNumber;

  @override
  Future<SquareSession?> ensureSession() async => session;

  @override
  Future<SquareSession?> refreshSession() async => session;

  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async => session == null
      ? const SquareSessionResolution(SquareSessionStatus.noWallet)
      : SquareSessionResolution(SquareSessionStatus.ready, session: session);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SquarePost samplePost({
  String id = 'p1',
  SquarePostCategory category = SquarePostCategory.normal,
  SquarePostType postType = SquarePostType.document,
  String? title,
  String text = '内容',
  String displayName = '轻节点',
  List<SquareMediaItem> media = const [],
}) {
  return SquarePost(
    postId: id,
    author: SquareAuthor(
      accountId: kOwner,
      cidNumber: 'CN001-CTZN-000000001-2026',
      displayName: displayName,
    ),
    postCategory: category,
    postType: postType,
    title: title,
    text: text,
    publishedAt: DateTime.fromMillisecondsSinceEpoch(1000),
    mediaItems: media,
  );
}

CitizenProfile sampleProfile({
  String? cidNumber,
  bool certified = true,
  bool following = false,
  bool followedBy = false,
  bool notifying = false,
  int mutualFollowing = 8,
  int campaigns = 6,
  int videos = 4,
  int articles = 12,
  String displayName = '轻节点',
  String profileBio = '链上公民',
  String accountId = kOwner,
  String? avatarKey,
  String? bannerKey,
  String? cidLevel,
  String? memberLevel,
  bool? membergateActive,
}) {
  return CitizenProfile(
    accountId: accountId,
    displayName: displayName,
    profileBio: profileBio,
    avatarKey: avatarKey,
    bannerKey: bannerKey,
    cidNumber: cidNumber ?? (certified ? 'CN001-CTZN-000000001-2026' : null),
    isCertified: certified,
    // 认证真源=链上身份档位；默认认证=投票公民，未认证=访客。 / Authentication of true source = on-chain identity gear; default authentication = voting citizen, unauthentication = visitor.
    cidLevel: cidLevel ?? (certified ? 'voting' : 'visitor'),
    // 会员默认未购买；传合法 member_level 才显示对应档位色与对勾。 / The member did not purchase by default; the legal member_level only shows the corresponding gear color and check mark.
    memberLevel: memberLevel,
    membergateActive: membergateActive ?? (memberLevel != null),
    following: 2,
    followers: 128,
    mutualFollowing: mutualFollowing,
    posts: 36,
    campaigns: campaigns,
    videos: videos,
    articles: articles,
    isFollowing: following,
    isFollowedBy: followedBy,
    isNotifying: notifying,
    profileAt: 1,
  );
}

class FakeProfileApi extends CitizenProfileApi
    implements SquareProfilePostsSource {
  Object? accessError;
  Completer<void>? accessPending;
  int accessCalls = 0;
  @override
  Future<void> requireProfileAccess(
    String targetCid,
    SquareSession session,
  ) async {
    accessCalls++;
    if (accessError != null) throw accessError!;
    if (accessPending != null) await accessPending!.future;
  }

  FakeProfileApi(
    this.result, {
    super.client,
    this.authorPosts = const [],
    this.localPosts = const [],
    this.follows = const [],
    this.throwOnFollow = false,
    this.throwOnProfile = false,
    this.throwOnAuthorPosts = false,
    this.unauthorizedAuthorPosts = 0,
  });

  final CitizenProfile result;
  final List<SquarePost> authorPosts;
  final List<SquareLocalPost> localPosts;
  final List<SquareFollowEntry> follows;
  final bool throwOnFollow;
  final bool throwOnProfile;
  final bool throwOnAuthorPosts;
  final int unauthorizedAuthorPosts;
  int calls = 0;
  int followCalls = 0;
  int unfollowCalls = 0;
  int notifyCalls = 0;
  int localPostCalls = 0;
  int authorPostCalls = 0;
  final List<SquareSession?> authorPostSessions = [];
  final List<SquarePostType?> authorPostTypes = [];
  bool? lastNotifyEnabled;
  String? lastFollowsType;
  Map<String, String?>? lastUpdate;

  @override
  Future<CitizenProfileCard> fetchCard(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    if (throwOnProfile) throw const SquareApiException('profile failed');
    return CitizenProfileCard(result.toJson());
  }

  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    if (session != null && (accessError != null || accessPending != null)) {
      await requireProfileAccess(cidNumber, session);
    }
    calls++;
    if (throwOnProfile) {
      throw const SquareApiException('profile failed');
    }
    return result;
  }

  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async {
    authorPostCalls++;
    authorPostSessions.add(session);
    authorPostTypes.add(postType);
    if (authorPostCalls <= unauthorizedAuthorPosts) {
      throw const SquareApiException(
        'session expired',
        statusCode: 401,
        errorCode: 'expired_session',
      );
    }
    if (throwOnAuthorPosts) {
      throw const SquareApiException('author posts failed');
    }
    final filtered = authorPosts
        .where((post) => category == null || post.postCategory == category)
        .where((post) => postType == null || post.postType == postType)
        .toList();
    return (posts: filtered, nextCursor: null);
  }

  @override
  Future<List<SquareLocalPost>> fetchLocalPublishedPosts(
    String cidNumber,
  ) async {
    localPostCalls++;
    return localPosts
        .where((post) => post.cidNumber == cidNumber)
        .toList(growable: false);
  }

  @override
  Future<void> followUser({
    required SquareSession session,
    required String peerCid,
  }) async {
    followCalls++;
    if (throwOnFollow) {
      throw const SquareApiException('follow failed');
    }
  }

  @override
  Future<void> unfollowUser({
    required SquareSession session,
    required String peerCid,
  }) async {
    unfollowCalls++;
    if (throwOnFollow) {
      throw const SquareApiException('unfollow failed');
    }
  }

  @override
  Future<void> setNotify({
    required SquareSession session,
    required String peerCid,
    required bool enabled,
  }) async {
    notifyCalls++;
    lastNotifyEnabled = enabled;
    if (throwOnFollow) {
      throw const SquareApiException('notify failed');
    }
  }

  @override
  Future<({List<SquareFollowEntry> entries, String? nextCursor})> fetchFollows(
    String cidNumber, {
    required String type,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async {
    lastFollowsType = type;
    return (entries: follows, nextCursor: null);
  }

  @override
  Future<CitizenProfile> updateProfile({
    required SquareSession session,
    String? displayName,
    String? profileBio,
    String? avatarHash,
    String? bannerHash,
  }) async {
    lastUpdate = {
      'display_name': displayName,
      'profile_bio': profileBio,
      'avatar_hash': ?avatarHash,
      'banner_hash': ?bannerHash,
    };
    return result.copyWith(
      displayName: displayName,
      profileBio: profileBio,
      avatarKey: avatarHash == null
          ? result.avatarKey
          : 'i/${session.cidNumber}/avatar/$avatarHash',
      bannerKey: bannerHash == null
          ? result.bannerKey
          : 'i/${session.cidNumber}/banner/$bannerHash',
    );
  }
}

class FakeProfileCache extends CitizenProfileCache {
  FakeProfileCache([this.seed]) : super();

  CitizenProfile? seed;
  bool wrote = false;

  @override
  Future<CitizenProfile?> read(String cidNumber) async => seed;

  @override
  Future<void> write(CitizenProfile profile) async {
    seed = profile;
    wrote = true;
  }

  @override
  Future<CitizenProfileLoadResult> receiveRemote(
    CitizenProfile remote, {
    required String expectedCid,
    void Function()? assertCurrent,
    ({ServiceUserIdentity user, String accountId})? authorizedViewer,
  }) async {
    assertCurrent?.call();
    if (remote.cidNumber != expectedCid) throw StateError('远端资料归属不一致');
    final result = CitizenProfileCache.selectRemote(seed, remote);
    if (result.status == CitizenProfileLoadStatus.updated) {
      await write(result.profile);
    }
    assertCurrent?.call();
    return result;
  }

  @override
  Future<void> clear(String cidNumber) async {
    seed = null;
  }
}
