// 主页动态、视频和文章列表，按当前会话维持原分页与缓存边界。
import 'dart:async';

import 'package:citizen_system/session.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/user.dart'
    show
        CitizenProfileApi,
        CitizenServiceGate,
        CurrentUserContext,
        ProfileTab,
        UserProfileContent;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:language/language.dart';

import 'api.dart';
import 'article.dart';
import 'media.dart';
import 'models.dart';
import 'post.dart';
import 'store.dart';

/// 作者列表读取及头像显示入口。
abstract interface class SquareProfilePostsSource {
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  });
  Future<List<SquareLocalPost>> fetchLocalPublishedPosts(String cidNumber);
  ImageProvider mediaImage(
    String objectKey, {
    required SquareSession session,
    int? updatedAt,
  });
}

class _SquareProfilePostsSource implements SquareProfilePostsSource {
  _SquareProfilePostsSource(this.profile);

  final CitizenProfileApi profile;
  static const _store = SquarePostStore();

  @override
  ImageProvider mediaImage(
    String objectKey, {
    required SquareSession session,
    int? updatedAt,
  }) => profile.mediaImage(objectKey, session: session, updatedAt: updatedAt);

  /// 按作者身份主键 cid_number 分页拉帖；[postType] 由 Worker 在分页前过滤。 / Page and pull posts according to the author's identity primary key cid_number; [postType] is filtered by Worker before paging.
  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) {
    return SquareContentClient.readAuthorPosts(
      profile.client,
      cidNumber: cidNumber,
      postCategory: category,
      postType: postType,
      limit: limit,
      cursor: cursor,
      session: session,
    );
  }

  /// 只供“本人主页”读取已校验的本地发布副本。 / Only for "My Homepage" to read the verified local published copy.
  ///
  /// 是否属于本人由页面层拿当前 session CID 判定；他人主页和公共信息流禁止调用， / Whether it belongs to you is determined by the current session CID of the page layer; other people's homepages and public information flows are prohibited from calling,
  /// 防止本机私有副本变成第二个公开数据源。 / Prevent the private copy of the machine from becoming the second public data source.
  @override
  Future<List<SquareLocalPost>> fetchLocalPublishedPosts(String cidNumber) {
    return _store.listByCid(cidNumber);
  }
}

/// 在用户主页装配广场帖子和详情。
class SquareProfileContent implements UserProfileContent {
  SquareProfileContent(CitizenProfileApi profile)
    : _posts = profile is SquareProfilePostsSource
          ? profile as SquareProfilePostsSource
          : _SquareProfilePostsSource(profile);

  final SquareProfilePostsSource _posts;

  @override
  Future<void> warmLocalPosts(String cidNumber) async {
    await _posts.fetchLocalPublishedPosts(cidNumber);
  }

  @override
  Future<void> syncOwnPosts(SquareSession session, bool Function() isCurrent) =>
      SquarePostSyncService().sync(
        session,
        userInitiated: true,
        isCurrent: isCurrent,
      );

  Future<void> _openPost(
    BuildContext context,
    SquarePost post,
    VoidCallback onChanged,
  ) async {
    final result = await Navigator.of(context).push<SquarePostDetailResult>(
      MaterialPageRoute<SquarePostDetailResult>(
        builder: (_) => CitizenServiceGate(
          title: '内容详情',
          description: '注册后即可查看广场内容。',
          child: SquarePostDetailPage(post: post),
        ),
      ),
    );
    if (result != null && context.mounted) onChanged();
  }

  Future<void> _openArticle(
    BuildContext context,
    SquarePost post,
    VoidCallback onChanged,
  ) async {
    final result = await Navigator.of(context).push<SquarePostDetailResult>(
      MaterialPageRoute<SquarePostDetailResult>(
        builder: (_) => CitizenServiceGate(
          title: '内容详情',
          description: '注册后即可查看广场内容。',
          child: SquareArticleDetailPage(post: post),
        ),
      ),
    );
    if (result != null && context.mounted) onChanged();
  }

  @override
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
  }) {
    switch (tab) {
      case ProfileTab.posts:
        return ProfilePostsTab(
          key: ValueKey('posts:$revision'),
          cidNumber: cidNumber,
          api: _posts,
          category: SquarePostCategory.normal,
          postType: SquarePostType.document,
          emptyLabel: '暂无公文内容，请在广场发布',
          session: session,
          sessionReady: sessionReady,
          onSessionExpired: onSessionExpired,
          onAccessDenied: onAccessDenied,
          isSelf: isSelf,
          refreshFailed: refreshFailed,
          onOpenPost: (post) => _openPost(context, post, onChanged),
        );
      case ProfileTab.campaign:
        return ProfilePostsTab(
          key: ValueKey('campaign:$revision'),
          cidNumber: cidNumber,
          api: _posts,
          category: SquarePostCategory.campaign,
          emptyLabel: '暂无竞选内容，请在广场发布',
          session: session,
          sessionReady: sessionReady,
          onSessionExpired: onSessionExpired,
          onAccessDenied: onAccessDenied,
          isSelf: isSelf,
          refreshFailed: refreshFailed,
          onOpenPost: (post) => _openPost(context, post, onChanged),
        );
      case ProfileTab.videos:
        return ProfilePostsTab(
          key: ValueKey('videos:$revision'),
          cidNumber: cidNumber,
          api: _posts,
          category: SquarePostCategory.normal,
          postType: SquarePostType.video,
          mediaKind: SquareMediaKind.video,
          emptyLabel: '暂无视频内容，请在广场发布',
          session: session,
          sessionReady: sessionReady,
          onSessionExpired: onSessionExpired,
          onAccessDenied: onAccessDenied,
          isSelf: isSelf,
          refreshFailed: refreshFailed,
          onOpenPost: (post) => _openPost(context, post, onChanged),
        );
      case ProfileTab.articles:
        return ProfilePostsTab(
          key: ValueKey('articles:$revision'),
          cidNumber: cidNumber,
          api: _posts,
          category: SquarePostCategory.normal,
          postType: SquarePostType.article,
          emptyLabel: '暂无文章内容，请在广场发布',
          session: session,
          sessionReady: sessionReady,
          onSessionExpired: onSessionExpired,
          onAccessDenied: onAccessDenied,
          isSelf: isSelf,
          refreshFailed: refreshFailed,
          onOpenPost: (post) => _openArticle(context, post, onChanged),
        );
    }
  }
}

// 按作者和内容分类分页读取帖子并触底续页。 / Read the post by author and content classification and click the bottom to continue the page.

/// 单个分类 Tab 的内容：按作者分页拉帖，游标触底加载。 / The content of a single classification Tab: page the post according to the author, and the cursor touches the bottom to load.
///
/// [mediaKind] 为空 → 帖子卡列表；视频页按 [postType] 在 Worker / [mediaKind] is empty → post card list; press [postType] on the video page in Worker
/// 分页前过滤，避免客户端分页后筛选造成漏项和错误空态。 / Filter before paging to avoid missing items and error blanks caused by screening after the client paging.
class ProfilePostsTab extends StatefulWidget {
  const ProfilePostsTab({
    super.key,
    required this.cidNumber,
    required this.api,
    required this.emptyLabel,
    required this.session,
    required this.sessionReady,
    required this.isSelf,
    this.onSessionExpired,
    this.onAccessDenied,
    this.category,
    this.postType,
    this.mediaKind,
    this.onOpenPost,
    this.refreshFailed = false,
  });

  /// 作者身份主键 cid_number（按 cid 分页拉该身份的帖子）。 / The primary key of the author's identity is cid_number (page the post of the identity according to cid).
  final String cidNumber;
  final SquareProfilePostsSource api;
  final String emptyLabel;

  /// 可选浏览会话：只用于远端请求和受保护媒体，不是本人本地副本的读取凭证。 / Optional browsing session: only for remote requests and protected media, not for reading credentials of your local copy.
  ///
  /// 本人身份已经由上层以永久 `cid_number` 判定；断网或 Worker 不可用时会话可能为空， / My identity has been determined by the upper layer with permanent `cid_number`; the session may be empty when the network is disconnected or Worker is unavailable.
  /// 此时仍必须允许本人读取本机已校验的发布副本。 / At this time, I must still be allowed to read the verified release copy of this machine.
  final SquareSession? session;

  /// 上层是否已经完成首次会话解析。false 表示仍在握手，禁止拿 null 抢跑远端请求； / Whether the upper layer has completed the first session analysis. False means that he is still shaking hands, and it is forbidden to grab the remote request with null;
  /// true + null 表示本次确实没有可用钱包会话。 / True + null means that there is indeed no available wallet session this time.
  final bool sessionReady;

  /// Worker 明确返回 401 时由上层清理缓存并重新握手；每个请求最多调用一次。 / When Worker clearly returns 401, the upper layer cleans up the cache and re-shakes; each request is called at most once.
  final Future<SquareSession?> Function()? onSessionExpired;

  /// 作者列表明确拒绝主页权限时，让父页关闭整页及资料媒体。 / When the author list clearly rejects the homepage permission, let the parent page close the whole page and information media.
  final void Function(SquareApiException)? onAccessDenied;
  final bool isSelf;

  /// 页面远端刷新失败不伪装成正常空列表。 / The failure of the page remote refresh is not disguised as a normal empty list.
  final bool refreshFailed;
  final SquarePostCategory? category;
  final SquarePostType? postType;
  final SquareMediaKind? mediaKind;
  final void Function(SquarePost post)? onOpenPost;

  @override
  State<ProfilePostsTab> createState() => _ProfilePostsTabState();
}

class _ProfilePostsTabState extends State<ProfilePostsTab> {
  static const int _pageSize = 20;
  static const SquareLocalPostPresenter _localPresenter =
      SquareLocalPostPresenter();

  final List<SquarePost> _posts = [];
  String? _cursor;
  bool _loading = false;
  bool _done = false;
  bool _failedFirst = false;
  bool _sessionUnavailable = false;
  int _loadGeneration = 0;
  SquareSession? _requestSession;

  @override
  void initState() {
    super.initState();
    SquarePostStore.revision.addListener(_onLocalPostsChanged);
    _requestSession = widget.session;
    unawaited(_loadFirst());
  }

  void _onLocalPostsChanged() {
    if (mounted &&
        widget.isSelf &&
        SquarePostStore.revision.value?.cidNumber == widget.cidNumber) {
      unawaited(_loadFirst());
    }
  }

  @override
  void dispose() {
    SquarePostStore.revision.removeListener(_onLocalPostsChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ProfilePostsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final contractChanged =
        oldWidget.cidNumber != widget.cidNumber ||
        oldWidget.api != widget.api ||
        oldWidget.category != widget.category ||
        oldWidget.postType != widget.postType ||
        oldWidget.mediaKind != widget.mediaKind ||
        oldWidget.isSelf != widget.isSelf ||
        (oldWidget.session != null &&
            widget.session != null &&
            oldWidget.session?.userIdentity != widget.session?.userIdentity);
    final incomingSessionChanged =
        _sessionKey(widget.session) != _sessionKey(_requestSession) ||
        oldWidget.sessionReady != widget.sessionReady;
    if (!contractChanged && !incomingSessionChanged) return;
    _requestSession = widget.session;
    // 身份或分类变化不能沿用旧列表；会话变化不影响本人的本地内容。 / Identity or classification changes cannot follow the old list; conversation changes do not affect your local content.
    if (contractChanged) _posts.clear();
    if (!widget.isSelf || contractChanged) {
      unawaited(_loadFirst(reloadLocal: contractChanged));
    }
  }

  Future<void> _loadFirst({bool reloadLocal = true}) async {
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _failedFirst = false;
      _sessionUnavailable = false;
      _cursor = null;
      _done = false;
      if (reloadLocal && !widget.isSelf) {
        _posts.clear();
      }
    });
    var localHasContent = _posts.isNotEmpty;
    if (widget.isSelf && reloadLocal) {
      try {
        final owner =
            widget.session?.userIdentity ??
            (await context.read<CurrentUserContext?>()?.resolve())
                ?.binding
                ?.userIdentity;
        if (!mounted || generation != _loadGeneration) return;
        final selectedCid = widget.cidNumber;
        final localCopies = await widget.api.fetchLocalPublishedPosts(
          selectedCid,
        );
        final presentations = localCopies
            .where(
              (item) => item.cidNumber == selectedCid && item.owner == owner,
            )
            .map(_localPresenter.present)
            .where(_matchesLocalFilters)
            .toList(growable: false);
        localHasContent = presentations.isNotEmpty;
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _posts
            ..clear()
            ..addAll(presentations.map((item) => item.post));
        });
      } catch (_) {
        if (mounted && generation == _loadGeneration) {
          setState(() => _failedFirst = true);
          if (_posts.isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  Language.of(context).uiContentLoadingFailedPlease,
                ),
              ),
            );
          }
        }
      }
    }

    if (widget.isSelf) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loading = false;
          _done = true;
        });
      }
      return;
    }
    final session = _requestSession;
    if (!widget.sessionReady || session == null) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        // 本人已有本地副本时直接展示；其余情况在握手完成前保持加载态。 / Display it directly when I already have a local copy; the rest of the situation is maintained in the loading state before the handshake is completed.
        _loading = !widget.sessionReady && _posts.isEmpty;
        _sessionUnavailable = widget.sessionReady && session == null;
      });
      return;
    }

    try {
      final page = await _fetchRemotePage(
        generation: generation,
        session: session,
      );
      if (page == null || !mounted || generation != _loadGeneration) return;
      setState(() {
        _mergeRemotePosts(page.posts);
        _cursor = page.nextCursor;
        _done = page.nextCursor == null;
        _loading = false;
      });
    } on Exception catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      if (error is SquareApiException &&
          const [
            'profile_private',
            'profile_followers_required',
            'profile_mutual_required',
          ].contains(error.errorCode)) {
        widget.onAccessDenied?.call(error);
      }
      setState(() {
        _loading = false;
        _failedFirst = _posts.isEmpty && !localHasContent;
      });
    }
  }

  Future<void> _loadMore() async {
    final session = _requestSession;
    if (widget.isSelf ||
        _loading ||
        _done ||
        _cursor == null ||
        session == null) {
      return;
    }
    final generation = _loadGeneration;
    setState(() => _loading = true);
    try {
      final page = await _fetchRemotePage(
        generation: generation,
        session: session,
        cursor: _cursor,
      );
      if (page == null || !mounted || generation != _loadGeneration) return;
      setState(() {
        _mergeRemotePosts(page.posts);
        _cursor = page.nextCursor;
        _done = page.nextCursor == null;
        _loading = false;
      });
    } on Exception catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      if (error is SquareApiException &&
          const [
            'profile_private',
            'profile_followers_required',
            'profile_mutual_required',
          ].contains(error.errorCode)) {
        widget.onAccessDenied?.call(error);
      }
      setState(() => _loading = false);
    }
  }

  /// 按当前 Tab 契约拉一页；401 只委托上层刷新一次 Session，第二次失败直接上抛。 / Pull a page according to the current Tab contract; 401 only entrusts the upper layer to refresh Session once, and the second failure is directly thrown up.
  Future<({List<SquarePost> posts, String? nextCursor})?> _fetchRemotePage({
    required int generation,
    required SquareSession session,
    String? cursor,
  }) async {
    Future<({List<SquarePost> posts, String? nextCursor})> request(
      SquareSession activeSession,
    ) {
      return widget.api.fetchAuthorPosts(
        widget.cidNumber,
        category: widget.category,
        postType: widget.postType,
        limit: _pageSize,
        cursor: cursor,
        session: activeSession,
      );
    }

    try {
      return await request(session);
    } on SquareApiException catch (error) {
      if (!mounted || generation != _loadGeneration) return null;
      final refresh = widget.onSessionExpired;
      if (error.statusCode != 401 || refresh == null) rethrow;
      final refreshed = await refresh();
      if (!mounted || generation != _loadGeneration) return null;
      if (refreshed == null) rethrow;
      _requestSession = refreshed;
      return request(refreshed);
    }
  }

  String? _sessionKey(SquareSession? session) => session == null
      ? null
      : '${session.accountId}:${session.userIdentity.chainId}:${session.userIdentity.genesisHash}:${session.cidNumber}:${session.sessionToken}';

  bool _matchesLocalFilters(SquareLocalPostPresentation presentation) {
    final post = presentation.post;
    if (widget.category != null && post.postCategory != widget.category) {
      return false;
    }
    if (widget.postType != null && post.postType != widget.postType) {
      return false;
    }
    final mediaKind = widget.mediaKind;
    return mediaKind == null ||
        post.mediaItems.any((item) => item.mediaKind == mediaKind);
  }

  /// 他人主页分页合并；本人列表只读取本地持久副本。 / Other people's homepages are paged and merged; my list only reads local persistent copies.
  void _mergeRemotePosts(List<SquarePost> remotePosts) {
    final byPostId = <String, SquarePost>{
      for (final post in _posts) post.postId: post,
    };
    for (final remote in remotePosts) {
      byPostId[remote.postId] = remote;
    }
    final merged = byPostId.values.toList()
      ..sort((left, right) {
        final byCreatedAt = right.publishedAt.compareTo(left.publishedAt);
        if (byCreatedAt != 0) return byCreatedAt;
        return right.postId.compareTo(left.postId);
      });
    _posts
      ..clear()
      ..addAll(merged);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - 400) {
      _loadMore();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: CustomScrollView(
        key: PageStorageKey<String>(
          '${widget.category?.name ?? 'all'}:'
          '${widget.postType?.name ?? 'all'}:'
          '${widget.mediaKind?.name ?? 'posts'}',
        ),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverOverlapInjector(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
          ),
          if (_loading)
            SliverToBoxAdapter(
              child: LinearProgressIndicator(
                key: const ValueKey('profile-posts-load-progress'),
                minHeight: AppLayout.scaled(context, 2),
              ),
            ),
          ..._contentSlivers(),
        ],
      ),
    );
  }

  List<Widget> _contentSlivers() {
    if (_loading && _posts.isEmpty) {
      return [_message('正在读取内容')];
    }
    if ((_failedFirst || widget.refreshFailed) && _posts.isEmpty) {
      return [_message('内容加载失败，请下拉刷新')];
    }
    if (_sessionUnavailable && _posts.isEmpty) {
      return [_message('内容暂未加载，请下拉刷新')];
    }
    if (widget.mediaKind != null) {
      return _mediaSlivers();
    }
    if (_posts.isEmpty) {
      return [_message(widget.emptyLabel)];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        sliver: SliverList.separated(
          itemCount: _posts.length,
          separatorBuilder: (_, _) =>
              SizedBox(height: AppLayout.scaledValue(10)),
          itemBuilder: (context, index) {
            final post = _posts[index];
            final avatarKey = post.author.avatarKey;
            final session = widget.session;
            final avatarImage =
                post.isLocal || avatarKey == null || session == null
                ? null
                : widget.api.mediaImage(avatarKey, session: session);
            // 媒体和头像均交给所属受保护读取器，不在UI保存鉴权头。 / The media and avatars are given to the protected reader, and the authentication head is not saved in the UI.

            if (widget.postType == SquarePostType.article) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SquareArticleCard(
                    post: post,
                    onTap: () => widget.onOpenPost?.call(post),
                    onAuthorTap: () => widget.onOpenPost?.call(post),

                    avatarImage: avatarImage,
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SquarePostCard(
                  post: post,
                  onTap: () => widget.onOpenPost?.call(post),
                  onAuthorTap: () => widget.onOpenPost?.call(post),

                  avatarImage: avatarImage,
                ),
              ],
            );
          },
        ),
      ),
      _footer(),
    ];
  }

  List<Widget> _mediaSlivers() {
    final entries = <({SquarePost post, SquareMediaItem media})>[];
    for (final post in _posts) {
      for (final media in post.mediaItems) {
        if (media.mediaKind == widget.mediaKind) {
          entries.add((post: post, media: media));
        }
      }
    }
    if (entries.isEmpty) {
      // 本人列表只读本地副本，缺少视频不能推断远端没有视频。 / My list only reads a local copy, and the lack of video cannot infer that there is no video at the remote end.
      return [_message(widget.emptyLabel)];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: AppLayout.scaledValue(6),
            mainAxisSpacing: AppLayout.scaledValue(6),
          ),
          delegate: SliverChildBuilderDelegate((context, index) {
            final entry = entries[index];
            return _MediaTile(
              media: entry.media,
              onTap: () => widget.onOpenPost?.call(entry.post),
            );
          }, childCount: entries.length),
        ),
      ),
      _footer(),
    ];
  }

  Widget _footer() {
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  Widget _message(String text) {
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: Text(text, style: const TextStyle(color: AppTheme.textTertiary)),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({required this.media, this.onTap});

  final SquareMediaItem media;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SquareMediaTile(
        item: media,
        radius: BorderRadius.circular(AppTheme.radiusSm),
      ),
    );
  }
}
