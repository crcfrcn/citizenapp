// 帖子卡片、作者头部和公文、视频详情。

import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:async';

import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession, SquareSessionStatus;
import 'package:citizen_square/interaction.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/publish.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_user/user.dart' show CurrentUserContext;
import 'package:citizen_user/user.dart' show CitizenServiceGate;
import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution;
import 'package:citizen_user/user.dart' show Notifications;
import 'package:citizen_user/user.dart'
    show
        CitizenProfile,
        CitizenProfileCache,
        CitizenProfileMediaCache,
        CitizenProfileMediaSnapshot;
import 'package:citizen_user/user.dart' show ProfileAvatar;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 展示帖子卡片和作者标题，保留原操作与资料入口。 / Display post cards and author titles, retaining the original operation and data entry point.

// 按信息流或详情模式展示公文和视频及其竞选变体。 / Display official documents and videos and their campaign variants in information flow or details mode.

/// 动态流与详情页的显示模式。 / Dynamic flow and display mode of the detail page.
enum SquarePostCardDisplayMode { feed, detail }

/// 广场公文/视频卡（含竞选变体）。 / Square official document/video card (including campaign variants).
///
/// 公文固定“正文 → 照片”，视频固定“封面 → 配文”。Feed 中公文正文最多 3 行、 / The official text is fixed to "Main text → Photo", and the video is fixed to "Cover → Caption". The official text in the feed can be up to 3 lines,
/// 视频配文最多 2 行，真实溢出才显示展开入口；详情页显示完整文字。 / The video is full of 2 lines, and the full text is displayed only when the real overflow is displayed; the full text is displayed on the details page.
class SquarePostCard extends StatelessWidget {
  const SquarePostCard({
    super.key,
    required this.post,
    this.onTap,
    this.onAuthorTap,
    this.avatarUrl,

    this.avatarImage,

    this.displayMode = SquarePostCardDisplayMode.feed,
  });

  final SquarePost post;
  final VoidCallback? onTap;

  /// 点击作者头像/名进入其用户主页。 / Click on the author's avatar/name to enter their user homepage.
  final VoidCallback? onAuthorTap;

  /// 作者头像地址；实际请求由当前会话的受保护读取器拥有。 / Author avatar address; the actual request is read by the protected reader of the current session.
  final String? avatarUrl;

  /// 完整资料媒体的签名读取器；不携带可复用的一次性证明头。 / Signature reader for complete media documents; does not carry reusable disposable proof head.
  final ImageProvider? avatarImage;

  final SquarePostCardDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SquarePostHeader(
                post: post,
                onAuthorTap: onAuthorTap,
                avatarUrl: avatarUrl,

                avatarImage: avatarImage,
              ),
              _buildBody(context),
              SizedBox(height: AppLayout.scaled(context, 12)),
              SquarePostActions(
                postId: post.hasPublishedIdentity || !post.isLocal
                    ? post.postId
                    : null,
                onComment: onTap,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final media = post.mediaItems;
    final caption = post.text.trim();
    final isVideo = post.postType == SquarePostType.video;

    if (media.isEmpty) {
      if (caption.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: AppLayout.scaledValue(12)),
        child: _caption(context, caption, isVideo: isVideo),
      );
    }

    final mediaWidget = SquareMediaGrid(
      mediaItems: media,

      enableVideoPlayback: displayMode == SquarePostCardDisplayMode.detail,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isVideo) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          mediaWidget,
          if (caption.isNotEmpty) ...[
            SizedBox(height: AppLayout.scaledValue(12)),
            _caption(context, caption, isVideo: true),
          ],
        ] else ...[
          if (caption.isNotEmpty) ...[
            SizedBox(height: AppLayout.scaledValue(12)),
            _caption(context, caption, isVideo: false),
          ],
          SizedBox(height: AppLayout.scaledValue(12)),
          mediaWidget,
        ],
      ],
    );
  }

  Widget _caption(BuildContext context, String text, {required bool isVideo}) {
    final style = TextStyle(
      color: AppTheme.textPrimary,
      fontSize: AppLayout.scaledValue(15),
      height: 1.45,
    );
    if (displayMode == SquarePostCardDisplayMode.detail) {
      return Text(text, style: style);
    }
    return _ExpandableFeedText(
      key: ValueKey('${post.postType.workerValue}-feed-text'),
      text: text,
      style: style,
      maxLines: isVideo ? 2 : 3,
      expandLabel: isVideo ? '展开' : '展开全文',
      onExpand: onTap,
    );
  }
}

/// 按当前真实宽度、系统字体倍率和字体样式判断文字是否溢出，禁止用字符数猜测。 / Judge whether the text overflows based on the current actual width, system font scale and font style, and prohibit guessing by character count.
class _ExpandableFeedText extends StatelessWidget {
  const _ExpandableFeedText({
    super.key,
    required this.text,
    required this.style,
    required this.maxLines,
    required this.expandLabel,
    this.onExpand,
  });

  final String text;
  final TextStyle style;
  final int maxLines;
  final String expandLabel;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          maxLines: maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflowed = painter.didExceedMaxLines;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              text,
              key: ValueKey('$expandLabel-text'),
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
            if (overflowed)
              Semantics(
                button: true,
                label: expandLabel,
                child: InkWell(
                  key: ValueKey('$expandLabel-action'),
                  onTap: onExpand,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: AppLayout.scaledValue(4),
                      right: AppLayout.scaledValue(8),
                      bottom: AppLayout.scaledValue(4),
                    ),
                    child: Text(
                      expandLabel,
                      style: TextStyle(
                        color: AppTheme.primary,
                        fontSize: AppLayout.scaledValue(14),
                        fontWeight: FontWeight.w600,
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
}

// 统一展示作者头像、身份徽章、竞选信息和更多操作。 / Display the author's profile picture, identity badge, election information and more operations in a unified way.

/// 广场卡片统一作者头部：方形圆角头像 + 右下角扇贝身份勋章、昵称、 / Square card unified author head: square rounded corner avatar + scallop in the lower right corner identity medal, nickname,
/// 竞选药丸（仅竞选公民）、竞选岗位/时间、右上角更多按钮。 / Campaign pills (only for campaign citizens), campaign positions/times, more buttons in the top right corner.
///
/// 图片/视频/文章及其竞选变体共用同一头部，保证身份表达一致。 / Pictures/videos/articles and their campaign variants share the same head to ensure the consistency of identity expression.
class SquarePostHeader extends StatefulWidget {
  const SquarePostHeader({
    super.key,
    required this.post,
    this.onAuthorTap,
    this.onMore,
    this.avatarUrl,

    this.avatarImage,
  });

  final SquarePost post;

  /// 点击头像/昵称区进入作者主页。 / Click on the avatar/nickname area to enter the author's homepage.
  final VoidCallback? onAuthorTap;

  /// 右上角更多菜单；为 null 时按钮仍展示但不响应。 / More menu in the upper right corner; the button still shows but does not respond when null.
  final VoidCallback? onMore;

  /// 作者头像已解析的可读地址（由页面据 avatar_key + session 生成）； / The readable address of the author's avatar has been parsed (generated by the page based on avatar_key + session);
  /// 用户已设置但缺失时保留占位，只有从未设置才显示稳定默认照片。 / The user has set it but retains the placeholder when it is missing, and only stable default photos that have never been set will be displayed.
  final String? avatarUrl;

  /// 完整资料媒体的签名读取器；不携带可复用的一次性证明头。 / Signature reader for complete media documents; does not carry reusable disposable proof head.
  final ImageProvider? avatarImage;

  @override
  State<SquarePostHeader> createState() => _SquarePostHeaderState();
}

class _SquarePostHeaderState extends State<SquarePostHeader> {
  CitizenProfile? _profile;
  CitizenProfileMediaSnapshot _media = const CitizenProfileMediaSnapshot();
  int _generation = 0;
  SquarePost get post => widget.post;
  bool get _isCampaign => post.postCategory == SquarePostCategory.campaign;

  @override
  void initState() {
    super.initState();
    CitizenProfileCache.revision.addListener(_changed);
    _readLocal();
  }

  void _changed() {
    if (CitizenProfileCache.revision.value?.cidNumber ==
        post.author.cidNumber) {
      _readLocal();
    }
  }

  @override
  void didUpdateWidget(covariant SquarePostHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.post.isLocal != post.isLocal ||
        oldWidget.post.author.cidNumber != post.author.cidNumber) {
      _profile = null;
      _media = const CitizenProfileMediaSnapshot();
      _readLocal();
    }
  }

  /// 本人帖子作者资料复用UserIsar入口；头部更新不获取会话或远端图片。 / The author information of my post is reused from the UserIsar portal; if the head update does not retrieve the session or remote images.
  Future<void> _readLocal() async {
    final generation = ++_generation;
    final cid = post.author.cidNumber;
    if (!post.isLocal || cid == null) return;
    try {
      final profile = await const CitizenProfileCache().read(cid);
      if (profile?.cidNumber != cid) return;
      final media = await CitizenProfileMediaCache().read(profile!);
      if (mounted && generation == _generation) {
        setState(() {
          _profile = profile;
          _media = media;
        });
      }
    } catch (_) {
      /* 保留既有显示，不下载或写入第二套资料。 / Keep the existing display and do not download or write to the second set of materials. */
    }
  }

  @override
  void dispose() {
    _generation++;
    CitizenProfileCache.revision.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final author = post.author;
    return Row(
      // start 对齐让更多按钮贴近卡片上边缘。 / Start alignment makes more buttons closer to the edge of the card.
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: GestureDetector(
            onTap: widget.onAuthorTap,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                ProfileAvatar(
                  // 头像稳定种子按身份主键 cid_number（与资料页一致，换绑不变）； / The stable seed for the avatar is based on the identity key cid_number (consistent with the data page, unchanged after binding);
                  // cid 缺失（本地草稿等）回落当前账户。 / cid missing (local drafts, etc.) returned to the current account.
                  seed: author.cidNumber ?? author.accountId,
                  memberUser: author.userIdentity,
                  size: AppLayout.scaled(context, 40),
                  imagePath: _media.avatarPath,
                  imageUrl: post.isLocal ? null : widget.avatarUrl,

                  imageProvider: post.isLocal ? null : widget.avatarImage,
                  userImageSet:
                      (_profile?.avatarKey ?? author.avatarKey)?.isNotEmpty ==
                      true,
                  cidLevel: _profile?.cidLevel ?? author.cidLevel,
                  memberLevel: _profile?.memberLevel ?? author.memberLevel,
                  membergateActive:
                      _profile?.membergateActive ?? author.membergateActive,
                  borderRadius: 12,
                ),
                SizedBox(width: AppLayout.scaled(context, 11)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              _profile?.displayName.trim().isNotEmpty == true
                                  ? _profile!.displayName
                                  : author.title,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: AppLayout.scaled(context, 14),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          // 药丸只有竞选公民显示；投票/访客靠头像勋章表达。 / Pills can only be displayed by campaigning citizens; voting/visitors are expressed by avatar medals.
                          if (_isCampaign) ...[
                            SizedBox(width: AppLayout.scaled(context, 6)),
                            const _CampaignPill(),
                          ],
                        ],
                      ),
                      SizedBox(height: AppLayout.scaled(context, 2)),
                      Text(
                        _subtitle(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textTertiary,
                          fontSize: AppLayout.scaled(context, 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        IconButton(
          onPressed: widget.onMore,
          icon: Icon(
            Icons.more_horiz,
            size: AppLayout.scaled(context, 20),
            color: AppTheme.textTertiary,
          ),
          padding: EdgeInsets.zero,
          constraints: BoxConstraints(
            minWidth: AppLayout.scaled(context, 28),
            minHeight: AppLayout.scaled(context, 20),
          ),
          visualDensity: VisualDensity.compact,
          tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
        ),
      ],
    );
  }

  /// 竞选岗位只有竞选公民且有值时展示，否则只显示时间。 / Only candidates who are eligible to run for office and have a valid time displayed will be shown, otherwise only the time will be displayed.
  String _subtitle() {
    final time = _formatCreatedAt(post.publishedAt);
    final position = post.campaignPosition?.trim();
    if (_isCampaign && position != null && position.isNotEmpty) {
      return '$position · $time';
    }
    return time;
  }

  String _formatCreatedAt(DateTime createdAt) {
    final now = DateTime.now();
    final diff = now.difference(createdAt);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    return '${createdAt.year}-${createdAt.month.toString().padLeft(2, '0')}-${createdAt.day.toString().padLeft(2, '0')}';
  }
}

class _CampaignPill extends StatelessWidget {
  const _CampaignPill();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 7),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: AppTheme.danger.withAlpha(0x1F),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(20)),
      ),
      child: Text(
        Language.of(context).uiCampaign,
        style: TextStyle(
          color: AppTheme.danger,
          fontSize: AppLayout.scaled(context, 11),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

// 展示帖子详情并保留原本地原件、互动及访问复核。 / Display the details of the post and keep the original, interaction and access review.

// 编排帖子详情、链索引展示和编辑删除，复核当前身份与访问权限。 / Arrange post details, chain index display and edit deletion, and review the current identity and access rights.

/// 本页面编排广场帖子详情加载、链上索引展示以及编辑和删除入口； / This page arranges the loading of square post details, on-chain index display, and editing and deleting entrances;
/// 正文与媒体操作仍经 Square API 协调，钱包会话和区块链底层不在页面内实现。 / The text and media operations are still coordinated by Square API, and the wallet session and the bottom layer of the blockchain are not implemented on the page.
class SquarePostDetailResult {
  const SquarePostDetailResult({this.deleted = false, this.replacement});

  final bool deleted;
  final SquarePost? replacement;
}

/// 通知入口已读取详情的本次身份；只在同一帖子、绑定与身份修订下复用。 / The notification entrance has read the details of this identity; it can only be reused under the same post, binding and identity revision.
class SquareDetailRead {
  const SquareDetailRead({
    required this.session,
    required this.postId,
    required this.revision,
  });
  final SquareSession session;
  final String postId;
  final int? revision;

  bool matches(SquareSession current, int? currentRevision, String target) =>
      session.isUsable &&
      revision == currentRevision &&
      postId == target &&
      session.cidNumber == current.cidNumber &&
      session.accountId == current.accountId &&
      session.userIdentity == current.userIdentity;
}

enum _PostDetailAction { edit, delete }

class SquarePostDetailPage extends StatefulWidget {
  const SquarePostDetailPage({
    super.key,
    required this.post,
    this.api,
    this.sessionProvider,
    this.deletionCoordinator,
    this.initialRead,
    this.initialCommentId,
    this.notificationThrough,
  });

  final SquarePost post;
  final SquareDetailRead? initialRead;
  final String? initialCommentId;
  final int? notificationThrough;
  final SquareContentClient? api;
  final SquareSessionProvider? sessionProvider;
  final SquarePostDeleteCoordinator? deletionCoordinator;

  @override
  State<SquarePostDetailPage> createState() => _SquarePostDetailPageState();
}

class _SquarePostDetailPageState extends State<SquarePostDetailPage>
    with WidgetsBindingObserver {
  late final SquareContentClient _api;
  late final SquareSessionProvider _sessionProvider;
  late final SquarePostDeleteCoordinator _deletionCoordinator;
  late SquarePost _post;
  bool _loading = true;
  Object? _loadError;
  bool _deleting = false;
  bool _dependenciesReady = false;
  AccountSecurityService? _security;
  CurrentUserContext? _currentUser;
  int _loadGeneration = 0;
  String? _viewerCid;
  String? _viewerAccount;
  ServiceUserIdentity? _viewerIdentity;
  bool _verifiedLocal = false;
  bool _hasContent = false;
  bool _wasCurrent = false;

  SquarePost get post => _post;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _post = widget.post;
    _api = widget.api ?? SquareContentClient();
    _deletionCoordinator =
        widget.deletionCoordinator ??
        SquarePostDeletionCoordinator(remoteDeletion: _api);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) != false;
    final returned = current && !_wasCurrent;
    _wasCurrent = current;
    if (_dependenciesReady) {
      if (returned) _recheckDetail();
      return;
    }
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _dependenciesReady = true;
    _security = context.read<AccountSecurityService?>();
    _currentUser = context.read<CurrentUserContext?>();
    _security?.revision.addListener(_onIdentityChanged);
    unawaited(_loadDetail());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadGeneration++;
    _security?.revision.removeListener(_onIdentityChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _wasCurrent) _recheckDetail();
  }

  void _recheckDetail() {
    if (!_hasContent ||
        _verifiedLocal ||
        _post.author.cidNumber == _viewerCid) {
      return;
    }
    // 回到他人详情先隐藏旧正文，沿同一个读取入口校验当前权限。 / When returning to the details of another person, first hide the old main text, and verify the current permissions by following the same reading entry.
    _hasContent = false;
    unawaited(_loadDetail(refresh: true));
  }

  void _onIdentityChanged() {
    // 立即卸载旧正文与媒体，不等待新会话或云端响应。 / Immediately uninstall the old content and media, without waiting for a new conversation or cloud response.
    _loadGeneration++;
    if (!mounted) return;
    setState(() {
      _verifiedLocal = false;
      _hasContent = false;
      _loading = false;
      _loadError = StateError('当前身份已变化，请重新打开内容');
    });
  }

  Future<void> _loadDetail({bool refresh = false}) async {
    final generation = ++_loadGeneration;
    final revision = _security?.revision.value;
    bool current() =>
        mounted &&
        generation == _loadGeneration &&
        revision == _security?.revision.value;
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      // 本人离线副本先核对本机身份，不以isLocal标志或作者CID代替当前用户。 / The offline copy of this person first verifies the identity of this person, and does not replace the current user with the isLocal flag or author CID.
      final localUser = await _currentUser?.resolve();
      final cidNumber =
          localUser?.cidNumber ?? await _sessionProvider.currentCitizenId();
      if (!current()) return;
      if (cidNumber == null ||
          cidNumber.isEmpty ||
          _viewerCid != null && _viewerCid != cidNumber ||
          localUser != null &&
              _viewerAccount != null &&
              (_viewerAccount != localUser.accountId ||
                  _viewerIdentity != localUser.binding?.userIdentity)) {
        _hasContent = false;
        _verifiedLocal = false;
        throw StateError('当前身份已变化，请重新打开内容');
      }
      _viewerCid = cidNumber;
      if (localUser != null) {
        _viewerAccount = localUser.accountId;
        _viewerIdentity = localUser.binding?.userIdentity;
      }
      if (_post.isLocal) {
        final cid = _post.author.cidNumber!;
        if (cidNumber != cid) {
          _hasContent = false;
          _verifiedLocal = false;
          throw StateError('只能读取当前用户的本地内容');
        }
        if (refresh) {
          final session = await _sessionProvider.ensureSession();
          if (!current()) return;
          if (session == null) throw StateError('当前无法建立服务会话');
          if (session.cidNumber != cid ||
              _viewerAccount != null &&
                  (session.accountId != _viewerAccount ||
                      session.userIdentity != _viewerIdentity)) {
            _hasContent = false;
            _verifiedLocal = false;
            throw StateError('当前用户已变化');
          }
          await SquarePostSyncService().sync(
            session,
            userInitiated: true,
            isCurrent: current,
          );
        }
        final local = await const SquarePostStore().read(
          cidNumber: cid,
          postId: _post.postId,
          owner: _post.author.userIdentity,
        );
        if (local == null) throw StateError('本地尚未保存内容');
        final presentation = const SquareLocalPostPresenter().present(local);
        if (current()) {
          setState(() {
            _verifiedLocal = true;
            _hasContent = true;
            _post = presentation.post;
            _loading = false;
          });
        }
        return;
      }
      final session = await _sessionProvider.ensureSession();
      if (!current()) return;
      if (session == null) throw const SquareApiException('请先选择默认钱包账户');
      if (session.cidNumber != cidNumber ||
          _viewerAccount != null &&
              (session.accountId != _viewerAccount ||
                  session.userIdentity != _viewerIdentity)) {
        _hasContent = false;
        _verifiedLocal = false;
        throw StateError('当前身份已变化，请重新打开内容');
      }
      _viewerAccount = session.accountId;
      _viewerIdentity = session.userIdentity;
      await MembershipAccess.requireSquareSession(session);
      await Notifications.instance.restore();
      final notificationOwner = Notifications.instance.scope;
      await session.validateCurrent();
      if (notificationOwner != null &&
          (notificationOwner.cidNumber != session.cidNumber ||
              notificationOwner.userIdentity != session.userIdentity ||
              notificationOwner.accountId != session.accountId)) {
        _hasContent = false;
        _verifiedLocal = false;
        throw StateError('内容详情身份已变化');
      }
      final readThrough = Notifications.instance.through;
      final detail =
          !refresh &&
              widget.initialRead?.matches(session, revision, _post.postId) ==
                  true
          ? _post
          : await _api.fetchPostDetail(session: session, summary: _post);
      await session.validateCurrent();
      if (!current() ||
          (notificationOwner != null &&
              !Notifications.instance.isCurrent(notificationOwner))) {
        return;
      }
      setState(() {
        _post = detail;
        _hasContent = true;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (current() && ModalRoute.of(context)?.isCurrent == true) {
          unawaited(
            SquareInteractionService.instance.viewed(
              post.postId,
              through: readThrough,
            ),
          );
          unawaited(
            Notifications.instance.read(
              owner: notificationOwner,
              postIds: [post.postId],
            ),
          );
        }
      });
    } catch (error) {
      if (!mounted || !current()) return;
      // 明确拒绝远端内容时关闭旧正文；本人已核对的离线副本不因云端故障丢失。 / When clearly rejecting remote content, close the old main text; the offline copy that I have verified will not be lost due to cloud failure.
      if (SquareSessionResolution.fromError(error).status ==
          SquareSessionStatus.identityChanged) {
        _hasContent = false;
        _verifiedLocal = false;
      }
      final denied =
          !_verifiedLocal &&
          error is SquareApiException &&
          const [401, 403, 404].contains(error.statusCode);
      if (denied) _hasContent = false;
      final keepContent = refresh && _hasContent && !denied;
      if (keepContent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(Language.of(context).uiRefreshFailedLocalContent),
          ),
        );
      }
      setState(() {
        _loadError = keepContent ? null : error;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = Scaffold(
      appBar: AppBar(
        title: Text(post.postType.label),
        actions: [
          IconButton(
            tooltip: MaterialLocalizations.of(
              context,
            ).refreshIndicatorSemanticLabel,
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _loadDetail(refresh: true),
          ),
          PopupMenuButton<_PostDetailAction>(
            enabled: !_deleting && !_loading && _loadError == null,
            onSelected: _handleAction,
            itemBuilder: (context) => [
              PopupMenuItem(
                value: _PostDetailAction.edit,
                child: ListTile(
                  leading: Icon(Icons.edit_outlined),
                  title: Text(Language.of(context).uiModify),
                ),
              ),
              PopupMenuItem(
                value: _PostDetailAction.delete,
                child: ListTile(
                  leading: Icon(Icons.delete_outline),
                  title: Text(
                    MaterialLocalizations.of(context).deleteButtonTooltip,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? _PostDetailLoadError(
              error: _loadError!,
              onRetry: () => _loadDetail(refresh: true),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                SquarePostCard(
                  post: post,

                  displayMode: SquarePostCardDisplayMode.detail,
                ),
                if (!post.isLocal || post.hasPublishedIdentity)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SquareLikesStrip(
                        showLikeButton: false,
                        postId: post.postId,
                        api: _api,
                        sessions: _sessionProvider,
                      ),
                      Comments(
                        postId: post.postId,
                        api: _api,
                        sessionProvider: _sessionProvider,
                        initialCommentId: widget.initialCommentId,
                        notificationThrough: widget.notificationThrough,
                      ),
                    ],
                  ),
                SizedBox(height: AppLayout.scaled(context, 12)),
                Container(
                  padding: EdgeInsets.all(AppLayout.scaled(context, 14)),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceCard,
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        Language.of(context).uiOnChainIndex,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: AppLayout.scaled(context, 15),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: AppLayout.scaled(context, 10)),
                      _DetailRow(label: 'post_id', value: post.postId),
                      _DetailRow(
                        label: 'content_hash',
                        value: post.contentHash ?? '',
                      ),
                      _DetailRow(
                        label: 'storage_receipt_id',
                        value: post.receiptId ?? '',
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
    // 身份未核实及错误状态不挂载媒体，也不触发本地副本的会员握手。 / If the identity is not verified and the status is wrong, the media will not be mounted, and the local copy of the member's handshake will not be triggered.
    if (_loading || _loadError != null) return content;
    return MembershipBusinessGate(
      localContent: _verifiedLocal,
      sessionProvider: _sessionProvider,
      child: content,
    );
  }

  Future<void> _handleAction(_PostDetailAction action) async {
    if (_loading || _loadError != null) return;
    switch (action) {
      case _PostDetailAction.edit:
        await _editPost();
        break;
      case _PostDetailAction.delete:
        await _deletePost();
        break;
    }
  }

  Future<void> _editPost() async {
    final replacement = await Navigator.of(context).push<SquarePost>(
      MaterialPageRoute<SquarePost>(
        builder: (_) => CitizenServiceGate(
          title: '编辑内容',
          description: '注册后即可编辑广场内容。',
          child: SquareComposePage(
            postType: post.postType,
            initialTitle: post.title,
            initialText: post.text,
            replaceId: post.postId,
            initialVisibility: post.postVisibility,
          ),
        ),
      ),
    );
    if (replacement == null || !mounted) return;
    Navigator.of(context).pop(SquarePostDetailResult(replacement: replacement));
  }

  Future<void> _deletePost() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiRemoveContent),
        content: Text(Language.of(dialogContext).uiAfterDeletionTheLocal),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.delete_outline),
            label: Text(
              MaterialLocalizations.of(dialogContext).deleteButtonTooltip,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      final session = await _sessionProvider.ensureSession();
      if (session == null) {
        throw const SquareApiException('请先选择默认热钱包');
      }
      final authorCidNumber = post.author.cidNumber;
      if (authorCidNumber == null || authorCidNumber.isEmpty) {
        throw const SquareApiException('只能删除本人内容');
      }
      await _deletionCoordinator.delete(
        session: session,
        cidNumber: authorCidNumber,
        postId: post.postId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiDeleted),
          backgroundColor: AppTheme.primary,
        ),
      );
      Navigator.of(context).pop(const SquarePostDetailResult(deleted: true));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiDeleteFailed((error).toString()),
          ),
          backgroundColor: AppTheme.danger,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _deleting = false);
      }
    }
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppLayout.scaled(context, 120),
            child: Text(
              label,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: AppLayout.scaled(context, 12),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '-' : value,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: AppLayout.scaled(context, 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PostDetailLoadError extends StatelessWidget {
  const _PostDetailLoadError({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            Language.of(context).uiContentLoadingFailed((error).toString()),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onRetry,
            child: Text(Language.of(context).retry),
          ),
        ],
      ),
    ),
  );
}
