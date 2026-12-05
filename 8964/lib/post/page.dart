// 展示帖子详情并保留原本地原件、互动及访问复核。 / Display the details of the post and keep the original, interaction and access review.

import 'dart:async';

import 'package:citizen_square/compose/page.dart';
import 'package:citizen_square/interaction/actions.dart';
import 'package:citizen_square/interaction/comments.dart';
import 'package:citizen_square/interaction/likes.dart';
import 'package:citizen_square/post/card.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_square/post/store.dart';
import 'package:citizen_square/post/sync.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/api.dart'
    show SquareApiClient, SquareApiException, SquareSession;
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_user/identity/badge.dart' show CitizenServiceGate;
import 'package:citizen_user/identity/session.dart'
    show SquareSessionProvider, SquareSessionResolution, SquareSessionStatus;
import 'package:citizen_user/membership/service.dart'
    show MembershipBusinessGate, SubscriptionService;
import 'package:citizen_user/notifications.dart' show Notifications;
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:language/language.dart';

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
      session.bindRev == current.bindRev;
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
  final SquareApiClient? api;
  final SquareSessionProvider? sessionProvider;
  final SquarePostDeleteCoordinator? deletionCoordinator;

  @override
  State<SquarePostDetailPage> createState() => _SquarePostDetailPageState();
}

class _SquarePostDetailPageState extends State<SquarePostDetailPage>
    with WidgetsBindingObserver {
  late final SquareApiClient _api;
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
  int? _viewerBindRev;
  bool _verifiedLocal = false;
  bool _hasContent = false;
  bool _wasCurrent = false;

  SquarePost get post => _post;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _post = widget.post;
    _api = widget.api ?? SquareApiClient();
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
    if (!_hasContent || _verifiedLocal || _post.author.cidNumber == _viewerCid) {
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
                  _viewerBindRev != localUser.bindRev)) {
        _hasContent = false;
        _verifiedLocal = false;
        throw StateError('当前身份已变化，请重新打开内容');
      }
      _viewerCid = cidNumber;
      if (localUser != null) {
        _viewerAccount = localUser.accountId;
        _viewerBindRev = localUser.bindRev;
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
                      session.bindRev != _viewerBindRev)) {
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
                  session.bindRev != _viewerBindRev)) {
        _hasContent = false;
        _verifiedLocal = false;
        throw StateError('当前身份已变化，请重新打开内容');
      }
      _viewerAccount = session.accountId;
      _viewerBindRev = session.bindRev;
      await SubscriptionService.requireSquareSession(session, client: _api);
      await Notifications.instance.restore();
      final notificationOwner = Notifications.instance.scope;
      await session.validateCurrent();
      if (notificationOwner != null &&
          (notificationOwner.cidNumber != session.cidNumber ||
              notificationOwner.bindRev != session.bindRev ||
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
                if (!post.isLocal || post.chainBlock != null)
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
      client: _api,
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
