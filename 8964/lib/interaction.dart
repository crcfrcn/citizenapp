// 帖子操作、评论、点赞、互动通知及通知导航。

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:citizen_system/session.dart' show SquareSession;
import 'package:citizen_square/article.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/post.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart' as social_store show Reply;
import 'package:citizen_system/theme.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_user/user.dart' show CurrentUserContext;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show NotificationListSnapshot, NotificationScope, Notifications;
import 'package:citizen_user/user.dart' show CitizenProfileApi;
import 'package:citizen_user/user.dart' show UserProfilePage;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

// 提交原帖子互动动作并展示对应操作组件。 / Submit the original post's interactive action and show the corresponding action component.

// 按浏览者CID读写点赞、收藏等互动状态。 / Read, write, like, favorite and other interactive status according to the viewer's CID.

/// 互动状态按浏览者CID归属，不写入帖子manifest或改变信息流顺序。 / Interaction status is assigned by the visitor CID, and does not be written into the post manifest or change the information flow order.
class SquareInteractionService extends ChangeNotifier {
  static final instance = SquareInteractionService();
  final _states = <String, Map<String, dynamic>>{};
  final _busy = <String>{};
  final _versions = <String, int>{};
  final _pending = <String, Completer<void>>{};
  final _reading = <String, Future<void>>{};
  SquareContentClient? _api;
  SquareSessionProvider? _sessions;
  Map<String, dynamic>? state(String post) =>
      _states['${Notifications.instance.scope?.cidNumber}:$post'];
  bool busy(String post) =>
      _busy.contains('${Notifications.instance.scope?.cidNumber}:$post');
  Future<void> load(
    String post,
    SquareContentClient api,
    SquareSessionProvider sessions,
  ) {
    final existing = _pending[post];
    if (existing != null) return existing.future;
    _api = api;
    _sessions = sessions;
    final c = Completer<void>();
    _pending[post] = c;
    if (_pending.length == 1) scheduleMicrotask(_flush);
    return c.future;
  }

  Future<void> _flush() async {
    final work = Map<String, Completer<void>>.of(_pending);
    _pending.clear();
    final api = _api, sessions = _sessions;
    try {
      if (api == null ||
          sessions == null ||
          !await Notifications.instance.restore()) {
        return;
      }
      final session = await sessions.ensureSession();
      if (session == null) return;
      final owner = Notifications.instance.scope;
      if (owner == null ||
          owner.cidNumber != session.cidNumber ||
          owner.userIdentity != session.userIdentity) {
        return;
      }
      final ids = work.keys.toList();
      const batchSize = 8;
      for (var at = 0; at < ids.length; at += batchSize) {
        final versions = {
          for (final id in ids.skip(at).take(batchSize))
            '${session.cidNumber}:$id':
                _versions['${session.cidNumber}:$id'] ?? 0,
        };
        final result = await api.fetchPostInteractions(
          session: session,
          postIds: ids.skip(at).take(batchSize).toList(),
        );
        await session.validateCurrent();
        if (!Notifications.instance.isCurrent(owner)) return;
        for (final item in (result['items'] as List).whereType<Map>()) {
          final row = item.cast<String, dynamic>();
          final key = '${session.cidNumber}:${row['post_id']}';
          if (!_busy.contains(key) && (_versions[key] ?? 0) == versions[key]) {
            _states[key] = row;
          }
        }
      }
      notifyListeners();
    } on Object {
      /* 互动失败不阻断正文；用户可通过原下拉刷新重试。 / The interaction failure does not block the text; users can refresh and try again through the original drop-down. */
    } finally {
      for (final c in work.values) {
        if (!c.isCompleted) c.complete();
      }
    }
  }

  void install(SquareSession session, Map<String, dynamic> row) {
    final owner = Notifications.instance.scope;
    if (owner == null ||
        owner.cidNumber != session.cidNumber ||
        owner.userIdentity != session.userIdentity) {
      return;
    }
    final post = row['post_id'];
    if (post is! String) return;
    final key = '${session.cidNumber}:$post';
    if (_busy.contains(key)) return;
    _versions[key] = (_versions[key] ?? 0) + 1;
    _states[key] = Map.unmodifiable({...?_states[key], ...row});
    notifyListeners();
  }

  Future<void> toggle(
    String post,
    SquareContentClient api,
    SquareSessionProvider sessions,
  ) async {
    if (!await Notifications.instance.restore()) throw StateError('当前身份不可用');
    final owner = Notifications.instance.scope!;
    final key = '${owner.cidNumber}:$post';
    if (!_busy.add(key)) return;
    _versions[key] = (_versions[key] ?? 0) + 1;
    notifyListeners();
    try {
      final session = await sessions.ensureSession();
      if (session == null ||
          session.cidNumber != owner.cidNumber ||
          session.userIdentity != owner.userIdentity) {
        throw StateError('身份已变化');
      }
      final result = await api.setLike(
        session: session,
        postId: post,
        liked:
            !(_states[key]?['liked_by_me'] == true ||
                _states[key]?['liked_by_me'] == 1),
      );
      await session.validateCurrent();
      if (Notifications.instance.isCurrent(owner)) {
        _states[key] = {
          ...?_states[key],
          ...(result['state'] as Map).cast<String, dynamic>(),
        };
      }
    } finally {
      _busy.remove(key);
      notifyListeners();
    }
  }

  Future<void> viewed(String post, {int? through}) {
    final owner = Notifications.instance.scope;
    if (owner == null) return Future.value();
    final bound = through ?? Notifications.instance.through;
    final key = '$owner:$post:$bound';
    return _reading[key] ??= _viewed(
      post,
      owner,
      bound,
    ).whenComplete(() => _reading.remove(key));
  }

  Future<void> _viewed(
    String post,
    NotificationScope owner,
    int through,
  ) async {
    if (through <= 0) return;
    final key = '${owner.cidNumber}:$post';
    _versions[key] = (_versions[key] ?? 0) + 1;
    final queued = await Notifications.instance.read(
      owner: owner,
      scope: 'post',
      postId: post,
      through: through,
    );
    if (queued && Notifications.instance.isCurrent(owner)) {
      final key = '${owner.cidNumber}:$post';
      final previous = _states[key];
      if (previous != null && ((previous['through'] as int?) ?? 0) <= through) {
        _states[key] = {...previous, 'comment_unread': 0};
      }
      notifyListeners();
    }
  }
}

// 呈现帖子点赞、评论和收藏的共用互动栏。 / Display a shared interaction column showing likes, comments and favorites on posts.

/// 广场卡片底部互动栏（点赞 / 评论 / 收藏），图片/视频/文章卡共用同一版式。 / The interactive bar at the bottom of the plaza card (like / comment / bookmark) shares the same layout for images/videos/article cards.
class SquarePostActions extends StatefulWidget {
  const SquarePostActions({super.key, this.onComment, this.postId});
  final String? postId;
  final VoidCallback? onComment;

  @override
  State<SquarePostActions> createState() => _SquarePostActionsState();
}

class _SquarePostActionsState extends State<SquarePostActions> {
  final service = SquareInteractionService.instance;
  SquareContentClient? api;
  SquareSessionProvider? sessions;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      api = context.read<SquareContentClient>();
      sessions = context.read<SquareSessionProvider>();
    } on Object {
      /* 测试/离线展示允许没有业务提供器。 / Testing/offline display allows without a business provider. */
    }
    if (widget.postId != null && api != null && sessions != null) {
      unawaited(service.load(widget.postId!, api!, sessions!));
    }
  }

  @override
  void didUpdateWidget(covariant SquarePostActions old) {
    super.didUpdateWidget(old);
    if (old.postId != widget.postId &&
        widget.postId != null &&
        api != null &&
        sessions != null) {
      unawaited(service.load(widget.postId!, api!, sessions!));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([service, Notifications.instance]),
    builder: (context, _) {
      final state = widget.postId == null
          ? null
          : service.state(widget.postId!);
      final liked = state?['liked_by_me'] == true || state?['liked_by_me'] == 1;
      final unread = (state?['comment_unread'] as int?) ?? 0;
      final count = (state?['like_count'] as int?) ?? 0;

      return Row(
        children: [
          Tooltip(
            message: liked ? '取消点赞' : '点赞',
            child: InkResponse(
              onTap:
                  widget.postId == null ||
                      api == null ||
                      sessions == null ||
                      service.busy(widget.postId!)
                  ? null
                  : () async {
                      try {
                        await service.toggle(widget.postId!, api!, sessions!);
                      } on Object {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                Language.of(
                                  context,
                                ).uiLikeOperationFailedPlease,
                              ),
                            ),
                          );
                        }
                      }
                    },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    liked ? Icons.thumb_up_alt : Icons.thumb_up_alt_outlined,
                    size: AppLayout.scaled(context, 18),
                    color: liked ? AppTheme.primary : AppTheme.textTertiary,
                  ),
                  if (count > 0) Text(' $count'),
                ],
              ),
            ),
          ),
          SizedBox(width: AppLayout.scaled(context, 18)),
          Tooltip(
            message: Language.of(context).uiComment,
            child: InkResponse(
              onTap: widget.onComment,
              radius: AppLayout.scaled(context, 24),
              child: Badge(
                isLabelVisible: unread > 0,
                label: Text(unread > 99 ? '99+' : '$unread'),
                child: Icon(
                  Icons.mode_comment_outlined,
                  size: AppLayout.scaled(context, 18),
                  color: AppTheme.textTertiary,
                ),
              ),
            ),
          ),
          SizedBox(width: AppLayout.scaled(context, 18)),
          Icon(
            Icons.bookmark_border_rounded,
            size: AppLayout.scaled(context, 18),
            color: AppTheme.textTertiary,
          ),
        ],
      );
    },
  );
}

// 展示评论与讨论串，并保留原评论操作围栏。 / Display comments and discussion strings, and keep the original comment operation fence.

// 展示本地优先的评论区，协调分页、回复和当前身份草稿。 / Display locally prioritized comment sections, coordinate pagination, replies, and current identity drafts.

typedef CommentCacheWriter =
    Future<void> Function(
      String cid,
      String post,
      String page,
      String? pending, {
      required bool Function() isCurrent,
    });

/// 所有帖子详情共用评论区；先读本地，缺失、主动刷新及相关新通知才获取远端。 / All post details share the comment area; read the local first, missing, active refresh and relevant new notifications to get the remote end.
class Comments extends StatefulWidget {
  const Comments({
    super.key,
    required this.postId,
    this.api,
    this.sessionProvider,
    this.ownerCid,
    this.initialCommentId,
    this.cacheWriter,
    this.threadId,
    this.notificationThrough,
  });
  final String postId;
  final SquareContentClient? api;
  final SquareSessionProvider? sessionProvider;
  final String? ownerCid;
  final String? initialCommentId;
  final CommentCacheWriter? cacheWriter;
  final String? threadId;
  final int? notificationThrough;
  @override
  State<Comments> createState() => _CommentsState();
}

class _CommentsState extends State<Comments> with WidgetsBindingObserver {
  late final SquareContentClient _api;
  late final SquareSessionProvider _sessions;
  final _text = TextEditingController();
  final _keys = <String, GlobalKey>{};
  final _random = Random.secure();
  List<SquareComment> _rows = [];
  Map<String, dynamic>? _pending;
  SquareComment? _reply;
  String _cid = '';
  String? _next, _notifiedNext;
  int? _loadedThrough;
  final Set<String> _pinned = {};
  int _generation = 0, _notice = 0, _revision = 0;
  int _noticeRevision = 0;
  bool _ready = false, _loading = false, _sending = false;
  String? _error;
  NotificationScope? _ownerScope;
  bool _reloadPending = false;
  bool _abandoning = false;
  bool get _visible =>
      ModalRoute.isCurrentOf(context) != false &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready) {
      if (_reloadPending && _visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _visible) unawaited(_load(reset: true));
        });
      }
      return;
    }
    _ready = true;
    _api = widget.api ?? context.read<SquareContentClient>();
    _sessions = widget.sessionProvider ?? context.read<SquareSessionProvider>();
    Notifications.instance.addListener(_onNotice);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final generation = ++_generation;
    final previousCid = _cid,
        draft = _text.text,
        pending = _pending,
        reload = _reloadPending;
    // 身份尚未确认时立即隐藏旧输入；同一CID核对通过后再恢复其本机草稿。 / Immediately hide old input when identity is not confirmed; restore the original draft of the same CID after verification.
    setState(() {
      _cid = '';
      _rows = [];
      _ownerScope = null;
      _pending = null;
      _reply = null;
      _next = null;
      _loading = true;
      _sending = false;
      _abandoning = false;
      _error = null;
      _text.clear();
      _keys.clear();
      _pinned.clear();
      _notifiedNext = null;
      _notice = 0;
      _reloadPending = false;
    });
    try {
      final owner =
          widget.ownerCid ??
          (await context.read<CurrentUserContext>().resolve())?.cidNumber;
      if (!mounted || generation != _generation) return;
      if (owner == null || owner.isEmpty) {
        setState(() {
          _cid = '';
          _rows = [];
          _loading = false;
        });
        return;
      }
      final restored = await Notifications.instance.restore();
      if (!mounted || generation != _generation) return;
      if (!restored || Notifications.instance.scope?.cidNumber != owner) {
        // 旧详情的ownerCid不能把新身份切换回旧草稿或继续发送。 / The ownerCid of the old details cannot switch back to the new identity to the old draft or continue sending.
        setState(() {
          _cid = '';
          _loading = false;
          _pending = null;
          _text.clear();
          _error = '评论身份已变化，请重新打开详情';
        });
        return;
      }
      final scope = Notifications.instance.scope!;
      _ownerScope = scope;
      _notice = Notifications.instance.interactionSequence;
      final saved = await SocialIsar.instance.read(
        (db) async => await db
            .collection<social_store.Reply>()
            .getByCidNumberPostId(owner, widget.postId),
      );
      if (!mounted ||
          generation != _generation ||
          !Notifications.instance.isCurrent(scope)) {
        return;
      }
      // 完整缓存校验后才安装CID；失败保留原记录并阻断操作。 / CID will only be installed after complete cache verification; if failed, the original record will be retained and the operation will be blocked.
      _ownerScope = scope;
      if (owner == previousCid) {
        _reloadPending = _reloadPending || reload;
        _pending = pending;
        _text.text = pending?['reply_text'] as String? ?? draft;
      }
      if (saved != null) {
        final page = jsonDecode(saved.pageData) as Map<String, dynamic>;
        _rows = widget.threadId == null ? _decode(page) : [];
        _next = page['next_cursor'] as String?;
        if (saved.pendingData != null) {
          _pending = (jsonDecode(saved.pendingData!) as Map)
              .cast<String, dynamic>();
          const fields = {'op_id', 'reply_text', 'reply_to'};
          if (_pending!.length != fields.length ||
              !_pending!.keys.every(fields.contains) ||
              _pending!['op_id'] is! String ||
              _pending!['reply_text'] is! String ||
              (_pending!['reply_to'] != null &&
                  _pending!['reply_to'] is! String)) {
            throw const FormatException('评论待发记录无效');
          }
          _text.text = _pending!['reply_text'] as String;
        }
        _afterLayout();
      }
      if (!mounted ||
          generation != _generation ||
          !Notifications.instance.isCurrent(scope)) {
        return;
      }
      _cid = owner;
      setState(() => _loading = false);
      if (_reloadPending ||
          widget.threadId != null ||
          widget.notificationThrough != null ||
          saved == null ||
          (widget.initialCommentId != null &&
              !_rows.any((r) => r.commentId == widget.initialCommentId))) {
        await _load(reset: true, target: widget.initialCommentId);
      }
    } on Object {
      if (mounted && generation == _generation) {
        setState(() {
          // 校验失败撤销内存操作入口；刷新须重新读取完整快照。 / If the verification fails, the memory operation entrance will be canceled; the refresh must read the full snapshot again.
          _cid = '';
          _ownerScope = null;
          _rows = [];
          _pending = null;
          _reply = null;
          _next = null;
          _text.clear();
          _loading = false;
          _error = '评论暂时不可用，请刷新重试';
        });
      }
    }
  }

  List<SquareComment> _decode(Map<String, dynamic> page) {
    final raw = page['items'];
    if (raw is! List || raw.length > 50) throw const FormatException('评论分页无效');
    final rows = raw
        .map(
          (value) =>
              SquareComment.fromJson((value as Map).cast<String, dynamic>()),
        )
        .toList();
    if (rows.any((r) => r.postId != widget.postId)) {
      throw const FormatException('评论不属于当前帖子');
    }
    return rows;
  }

  Future<SquareSession> _session() async {
    final session = await _sessions.ensureSession();
    if (session == null || session.cidNumber != _cid) {
      throw StateError('评论身份已变化');
    }
    await session.validateCurrent();
    return session;
  }

  Future<void> _load({bool reset = false, String? target}) async {
    if (_cid.isEmpty) return;
    if (!_visible) {
      if (reset) _reloadPending = true;
      return;
    }
    if (_loading || _sending) {
      if (reset) _reloadPending = true;
      return;
    }
    _reloadPending = false;
    final generation = _generation, revision = _revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final session = await _session();
      if (!mounted || generation != _generation) return;
      if (!_visible) {
        _reloadPending = true;
        return;
      }
      final readThrough = Notifications.instance.through;
      final page = await _api.fetchComments(
        session: session,
        postId: widget.postId,
        cursor: reset ? null : _next,
        target: widget.threadId != null ? null : target,
        mode: widget.threadId == null ? null : 'thread',
        thread: widget.threadId,
      );
      await session.validateCurrent();
      if (!mounted || generation != _generation) return;
      // 同帖写操作在途或已完成时，旧GET不能覆盖新评论和删除结果。 / When the operation in the same thread is in progress or completed, the old GET cannot cover new comments and deletion results.
      if (_sending || revision != _revision) {
        _reloadPending = true;
        return;
      }
      final incoming = _decode(page), merged = <String, SquareComment>{};
      if (!reset) {
        for (final row in _rows) {
          merged[row.commentId] = row;
        }
      }
      for (final row in incoming) {
        merged[row.commentId] = row;
      }
      if (widget.threadId == null &&
          (widget.notificationThrough ?? 0) > 0 &&
          reset) {
        final notified = await _api.fetchComments(
          session: session,
          postId: widget.postId,
          mode: 'notified',
          through: widget.notificationThrough,
        );
        await session.validateCurrent();
        if (!mounted || generation != _generation || revision != _revision) {
          return;
        }
        _pinned.clear();
        for (final row in _decode(notified)) {
          _pinned.add(row.commentId);
          merged[row.commentId] = row;
        }
        _notifiedNext = notified['next_cursor'] as String?;
      }
      _loadedThrough = readThrough;
      _rows = merged.values.toList()..sort(_compareRows);
      _next = page['next_cursor'] as String?;
      setState(() {});
      await _save();
      _afterLayout();
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _error = '评论读取失败，已保留本地内容');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        _reloadIfNeeded();
      }
    }
  }

  void _reloadIfNeeded() {
    if (mounted &&
        _reloadPending &&
        _cid.isNotEmpty &&
        !_loading &&
        !_sending &&
        _visible) {
      unawaited(_load(reset: true));
    }
  }

  Future<void> _save({bool completed = false}) async {
    final generation = _generation, cid = _cid;
    final page = jsonEncode({
      'items': _rows.take(50).map((r) => r.toJson()).toList(),
      'next_cursor': _rows.length > 50 ? null : _next,
    });
    final pending = completed || _pending == null ? null : jsonEncode(_pending);
    if (widget.cacheWriter != null) {
      await widget.cacheWriter!(
        cid,
        widget.postId,
        page,
        pending,
        isCurrent: () => mounted && generation == _generation,
      );
      return;
    }
    await SocialIsar.instance.writeTxn((db) async {
      if (generation != _generation || cid.isEmpty) return;
      final saved = await db
          .collection<social_store.Reply>()
          .getByCidNumberPostId(cid, widget.postId);
      final row =
          saved ??
          (social_store.Reply()
            ..pageData = jsonEncode({'items': [], 'next_cursor': null}));
      if (!mounted || generation != _generation) return;
      row
        ..cidNumber = cid
        ..postId = widget.postId
        ..pendingData = pending;
      if (widget.threadId == null && widget.notificationThrough == null) {
        row.pageData = page;
      }

      await db.collection<social_store.Reply>().put(row);
    });
  }

  Future<void> _send() async {
    try {
      await SquareCommentService.run(_cid, widget.postId, _sendUnlocked);
    } on Object {
      if (mounted) setState(() => _error = '评论操作正在提交，请稍后重试');
    }
  }

  Future<void> _sendUnlocked() async {
    if (_sending || _cid.isEmpty) return;
    final body = _text.text.trim();
    if (body.isEmpty ||
        body.runes.length > 2000 ||
        utf8.encode(body).length > 8192) {
      return;
    }
    final generation = _generation;
    var submitted = false;
    _pending ??= {
      'op_id': List.generate(
        16,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      'reply_text': body,
      'reply_to': _reply?.commentId ?? widget.threadId,
    };
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _save();
      if (!mounted || generation != _generation) return;
      final session = await _session();
      if (!mounted || generation != _generation) return;
      final pending = _pending!;
      final result = await _api.createComment(
        session: session,
        postId: widget.postId,
        opId: pending['op_id'] as String,
        replyText: pending['reply_text'] as String,
        replyTo: pending['reply_to'] as String?,
      );
      await session.validateCurrent();
      if (!mounted || generation != _generation) return;
      final row = SquareComment.fromJson(
        (result['comment'] as Map).cast<String, dynamic>(),
      );
      if (row.postId != widget.postId || row.authorCid != _cid) {
        throw StateError('评论回执不一致');
      }
      submitted = true;
      _revision++;
      _rows = [row, ..._rows.where((r) => r.commentId != row.commentId)]
        ..sort(_compareRows);
      // 原操作保留到完成状态落盘；失败仍按同一ID核对服务端结果。 / The original operation is kept until it is completed; failure is still checked with the server results according to the same ID.
      await _save(completed: true);
      if (!mounted || generation != _generation) return;
      _pending = null;
      _reply = null;
      _text.clear();
      setState(() {});
      _afterLayout();
    } on Object {
      if (mounted && generation == _generation) {
        setState(
          () => _error = submitted ? '服务端已确认，本机保存失败，请重试原操作' : '发送失败，原评论已保留，请重试',
        );
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _sending = false);
        _reloadIfNeeded();
      }
    }
  }

  /// 放弃的是本机重试意图；保存失败仍保留原操作，不自动换ID或声称撤回服务端。 / Only the local retry intent is abandoned. If saving fails, retain the original operation; do not automatically change its ID or claim it was retracted on the server.
  Future<void> _abandon() async {
    if (_cid.isEmpty || _sending || _pending == null) {
      return;
    }
    final generation = _generation, previous = _pending, reply = _reply;
    setState(() {
      _sending = true;
      _abandoning = true;
    });
    try {
      _pending = null;
      _reply = null;
      await _save();
      if (mounted && generation == _generation) {
        setState(() => _error = '已放弃本机待发记录，请先刷新核对服务端结果');
      }
    } on Object {
      if (mounted && generation == _generation) {
        _pending = previous;
        _reply = reply;
        setState(() => _error = '本机保存失败，原待发记录仍保留');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _sending = false;
          _abandoning = false;
        });
        _reloadIfNeeded();
      }
    }
  }

  Future<void> _delete(SquareComment row) async {
    try {
      await SquareCommentService.run(
        _cid,
        widget.postId,
        () => _deleteUnlocked(row),
      );
    } on Object {
      if (mounted) setState(() => _error = '评论操作正在提交，请稍后重试');
    }
  }

  Future<void> _deleteUnlocked(SquareComment row) async {
    if (row.authorCid != _cid || _sending) return;
    final generation = _generation;
    try {
      final session = await _session();
      if (!mounted || generation != _generation) return;
      await _api.deleteComment(
        session: session,
        postId: widget.postId,
        commentId: row.commentId,
      );
      await session.validateCurrent();
      if (!mounted || generation != _generation) return;
      _revision++;
      final data = row.toJson()
        ..['reply_text'] = ''
        ..['reply_state'] = 'deleted';
      _rows = [
        for (final current in _rows)
          current.commentId == row.commentId
              ? SquareComment.fromJson(data)
              : current,
      ];
      await _save();
      setState(() {});
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _error = '删除失败，请重试');
      }
    }
  }

  void _onNotice() {
    if (!mounted) return;
    final notifications = Notifications.instance;
    if ((_ownerScope != null && !notifications.isCurrent(_ownerScope)) ||
        (_cid.isNotEmpty && notifications.cidNumber != _cid)) {
      _rows = [];
      unawaited(_restore());
      return;
    }
    if (_ownerScope != notifications.scope && notifications.cidNumber == _cid) {
      _ownerScope = notifications.scope;
      _afterLayout();
    }
    // 统一互动序号覆盖同批多帖；当前可见区补取一次，隐藏页面只记意图。 / The unified interactive number covers multiple posts in the same batch; the current visible area is replenished once, and the hidden page only records the intention.
    if (notifications.interactionSequence > _notice ||
        notifications.noticeRev > _noticeRevision) {
      _noticeRevision = notifications.noticeRev;
      _notice = notifications.interactionSequence;
      _reloadPending = true;
      if (_visible) {
        unawaited(_load(reset: true));
      }
    }
  }

  void _afterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _keys[widget.initialCommentId]?.currentContext;
      if (target != null) unawaited(Scrollable.ensureVisible(target));
      if (_visible && _cid.isNotEmpty) {
        unawaited(
          SquareInteractionService.instance.viewed(
            widget.postId,
            through: _loadedThrough,
          ),
        );
      }
    });
  }

  int _compareRows(SquareComment a, SquareComment b) {
    if (widget.threadId != null ||
        (_pinned.contains(a.commentId) && _pinned.contains(b.commentId))) {
      final time = a.createdAt.compareTo(b.createdAt);
      return time != 0 ? time : a.commentId.compareTo(b.commentId);
    }
    if (_pinned.contains(a.commentId) != _pinned.contains(b.commentId)) {
      return _pinned.contains(a.commentId) ? -1 : 1;
    }
    final time = b.createdAt.compareTo(a.createdAt);
    return time != 0 ? time : a.commentId.compareTo(b.commentId);
  }

  Future<void> _moreNotified() async {
    if (_notifiedNext == null || _loading || _sending) return;
    final generation = _generation, revision = _revision;
    setState(() => _loading = true);
    try {
      final session = await _session();
      final page = await _api.fetchComments(
        session: session,
        postId: widget.postId,
        mode: 'notified',
        through: widget.notificationThrough,
        cursor: _notifiedNext,
      );
      await session.validateCurrent();
      if (!mounted || generation != _generation || revision != _revision) {
        return;
      }
      final merged = {for (final row in _rows) row.commentId: row};
      for (final row in _decode(page)) {
        _pinned.add(row.commentId);
        merged[row.commentId] = row;
      }
      setState(() {
        _rows = merged.values.toList()..sort(_compareRows);
        _notifiedNext = page['next_cursor'] as String?;
      });
    } on Object {
      if (mounted) setState(() => _error = '通知评论读取失败，请重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _afterLayout();
      if (_reloadPending && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_load(reset: true));
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    Notifications.instance.removeListener(_onNotice);
    WidgetsBinding.instance.removeObserver(this);
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(child: Text(Language.of(context).uiComment)),
          IconButton(
            tooltip: Language.of(context).uiRefreshComments,
            onPressed: _loading
                ? null
                : () =>
                      unawaited(_cid.isEmpty ? _restore() : _load(reset: true)),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      if (_loading) const LinearProgressIndicator(),
      if (_error != null) Text(_error!),
      if (_rows.isEmpty && !_loading && _error == null)
        Text(Language.of(context).uiNoCommentsYet836),
      if (_notifiedNext != null)
        TextButton(
          onPressed: _loading ? null : _moreNotified,
          child: Text(Language.of(context).uiMoreCommentsReceived),
        ),
      for (final row in _rows)
        ListTile(
          key: _keys.putIfAbsent(row.commentId, GlobalKey.new),
          onTap: widget.threadId != null
              ? null
              : () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => SquareCommentThreadPage(
                      postId: widget.postId,
                      commentId: row.commentId,
                      api: _api,
                      sessions: _sessions,
                      ownerCid: _cid,
                    ),
                  ),
                ),
          title: Text(
            row.displayName.trim().isEmpty
                ? Language.of(context).citizenTab
                : row.displayName,
          ),
          subtitle: Text(
            row.replyState == 'deleted'
                ? Language.of(context).commentDeleted
                : row.replyText,
          ),
          trailing: row.replyState == 'active'
              ? PopupMenuButton<String>(
                  onSelected: (action) {
                    if (action == 'reply') {
                      setState(() => _reply = row);
                    } else {
                      unawaited(_delete(row));
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'reply',
                      child: Text(Language.of(context).uiReply),
                    ),
                    if (row.authorCid == _cid)
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          MaterialLocalizations.of(context).deleteButtonTooltip,
                        ),
                      ),
                  ],
                )
              : null,
        ),
      if (_next != null)
        TextButton(
          onPressed: _loading ? null : () => unawaited(_load()),
          child: Text(
            widget.threadId == null
                ? Language.of(context).earlierComments
                : Language.of(context).moreReplies,
          ),
        ),
      if (_reply != null)
        Row(
          children: [
            Expanded(
              child: Text(
                Language.of(context).uiReply842(
                  (_reply!.displayName.trim().isEmpty
                          ? '公民'
                          : _reply!.displayName)
                      .toString(),
                ),
              ),
            ),
            IconButton(
              onPressed: _sending ? null : () => setState(() => _reply = null),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      if (_pending != null)
        TextButton(
          onPressed: _cid.isEmpty || _sending
              ? null
              : () => unawaited(_abandon()),
          child: Text(Language.of(context).uiAbandonTheLocalMachine),
        ),
      TextField(
        key: const ValueKey('comment-input'),
        controller: _text,
        readOnly: _cid.isEmpty || _sending || _pending != null,
        maxLength: 2000,
        minLines: 1,
        maxLines: 5,
        decoration: InputDecoration(
          hintText: Language.of(context).uiLeaveAComment,
        ),
      ),
      FilledButton(
        key: const ValueKey('comment-send'),
        onPressed: _cid.isEmpty || _sending ? null : () => unawaited(_send()),
        child: Text(
          _abandoning
              ? Language.of(context).saving
              : _sending
              ? '发送中'
              : _pending == null
              ? '发送'
              : '重试发送',
        ),
      ),
    ],
  );
}

// 展示指定评论的讨论串和回复交互。 / Display the discussion thread and reply interaction for the specified comments.

class SquareCommentThreadPage extends StatelessWidget {
  const SquareCommentThreadPage({
    super.key,
    required this.postId,
    required this.commentId,
    required this.api,
    required this.sessions,
    required this.ownerCid,
  });
  final String postId, commentId, ownerCid;
  final SquareContentClient api;
  final SquareSessionProvider sessions;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(Language.of(context).uiCommentConversation)),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Comments(
          postId: postId,
          api: api,
          sessionProvider: sessions,
          ownerCid: ownerCid,
          threadId: commentId,
        ),
      ],
    ),
  );
}

/// 主评论区与讨论串共享每个CID/内容的写操作围栏；重试仍使用原op_id。 / The main comments view and each thread share the write-operation fence for each CID/content pair; retries reuse the original op_id.
class SquareCommentService {
  static final _active = <String>{};
  static Future<void> run(
    String cid,
    String post,
    Future<void> Function() action,
  ) async {
    final key = '$cid:$post';
    if (!_active.add(key)) throw StateError('该内容的评论操作正在提交，请稍后重试');
    try {
      await action();
    } finally {
      _active.remove(key);
    }
  }
}

// 展示点赞条和列表，保留原身份与访问复核。 / Display like bars and lists, retain original identity and access verification.

// 展示帖子点赞用户列表并连接主页入口。 / Display the list of users who like the post and connect to the homepage entrance.

Widget squareLikerAvatar(
  Map<String, dynamic> row,
  SquareContentClient api,
  SquareSession? session,
) {
  final key = row['avatar_key'] as String?;
  return CircleAvatar(
    backgroundImage: key == null || session == null
        ? null
        : CitizenProfileApi(client: api).mediaImage(key, session: session),
    child: key == null ? const Icon(Icons.person_outline) : null,
  );
}

void openSquareLiker(BuildContext context, String cid, String? self) {
  unawaited(
    UserProfilePage.open(
      context,
      UserProfilePage(cidNumber: cid, isSelf: cid == self),
    ),
  );
}

class SquareLikesPage extends StatefulWidget {
  const SquareLikesPage({
    super.key,
    required this.postId,
    required this.api,
    required this.sessions,
  });
  final String postId;
  final SquareContentClient api;
  final SquareSessionProvider sessions;
  @override
  State<SquareLikesPage> createState() => _SquareLikesPageState();
}

class _SquareLikesPageState extends State<SquareLikesPage> {
  final _rows = <Map<String, dynamic>>[];
  String? _next;
  int _total = 0;
  bool _loading = false;
  String? _error;
  SquareSession? _session;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final session = await widget.sessions.ensureSession();
      if (session == null) throw StateError('当前身份不可用');
      final page = await widget.api.fetchLikes(
        session: session,
        postId: widget.postId,
        cursor: reset ? null : _next,
      );
      await session.validateCurrent();
      if (!mounted) return;
      if (_session != null && _session!.cidNumber != session.cidNumber) {
        throw StateError('身份已变化，请重新打开');
      }
      final rows = (page['items'] as List).map(
        (v) => (v as Map).cast<String, dynamic>(),
      );
      setState(() {
        _session = session;
        final byCid = {
          for (final r in reset ? <Map<String, dynamic>>[] : _rows)
            r['cid_number']: r,
          for (final r in rows) r['cid_number']: r,
        };
        _rows
          ..clear()
          ..addAll(byCid.values);
        _next = page['next_cursor'] as String?;
        _total = ((page['state'] as Map)['like_count'] as int);
      });
    } on Object {
      if (mounted) setState(() => _error = '点赞列表读取失败，请重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(Language.of(context).uiLike((_total).toString())),
    ),
    body: RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            ListTile(
              title: Text(_error!),
              onTap: () => _load(reset: _rows.isEmpty),
            ),
          if (_rows.isEmpty && !_loading && _error == null)
            ListTile(title: Text(Language.of(context).uiNoLikesYet)),
          for (final row in _rows)
            ListTile(
              leading: squareLikerAvatar(row, widget.api, _session),
              title: Text(
                (row['display_name'] as String?)?.isNotEmpty == true
                    ? row['display_name'] as String
                    : Language.of(context).citizenTab,
              ),
              onTap: () => openSquareLiker(
                context,
                row['cid_number'] as String,
                _session?.cidNumber,
              ),
            ),
          if (_next != null)
            TextButton(
              onPressed: _loading ? null : () => _load(),
              child: Text(Language.of(context).uiMoreUsersWhoLike),
            ),
        ],
      ),
    ),
  );
}

// 展示帖子点赞头像及点赞列表入口。 / Display the post's like avatar and like list entry.

class SquareLikesStrip extends StatefulWidget {
  const SquareLikesStrip({
    super.key,
    required this.postId,
    required this.api,
    required this.sessions,
    this.showLikeButton = true,
  });
  final String postId;
  final bool showLikeButton;
  final SquareContentClient api;
  final SquareSessionProvider sessions;
  @override
  State<SquareLikesStrip> createState() => _SquareLikesStripState();
}

class _SquareLikesStripState extends State<SquareLikesStrip> {
  List<Map<String, dynamic>> _rows = [];
  SquareSession? _session;
  String? _error;
  int _total = 0;
  bool _loading = false, _reloadPending = false;
  NotificationScope? _owner;
  final service = SquareInteractionService.instance;
  bool? _liked;
  @override
  void initState() {
    super.initState();
    service.addListener(_changed);
    Notifications.instance.addListener(_identityChanged);
    _owner = Notifications.instance.scope;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reloadPending && ModalRoute.isCurrentOf(context) != false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_load());
      });
    }
  }

  void _identityChanged() {
    final owner = Notifications.instance.scope;
    if (owner == _owner) return;
    _owner = owner;
    setState(() {
      _liked = null;
      _session = null;
    });
    _reloadPending = true;
    if (owner != null && ModalRoute.isCurrentOf(context) != false) {
      unawaited(_load());
    }
  }

  void _changed() {
    final state = service.state(widget.postId);
    if (state == null) return;
    final liked = state['liked_by_me'] == true || state['liked_by_me'] == 1;
    if (_reloadPending || liked != _liked || state['like_count'] != _total) {
      _liked = liked;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (_loading) {
      _reloadPending = true;
      return;
    }
    if (ModalRoute.isCurrentOf(context) == false) {
      _reloadPending = true;
      return;
    }
    _reloadPending = false;
    _loading = true;
    try {
      final session = await widget.sessions.ensureSession();
      if (session == null) return;
      final previous = service.state(widget.postId);
      final page = await widget.api.fetchLikes(
        session: session,
        postId: widget.postId,
        limit: 8,
      );
      await session.validateCurrent();
      if (!mounted) return;
      final owner = Notifications.instance.scope;
      if (owner != null &&
          (owner.cidNumber != session.cidNumber ||
              owner.userIdentity != session.userIdentity)) {
        return;
      }
      if (!identical(previous, service.state(widget.postId)) ||
          service.busy(widget.postId)) {
        _reloadPending = true;
        return;
      }
      setState(() {
        _session = session;
        _rows = (page['items'] as List)
            .map((r) => (r as Map).cast<String, dynamic>())
            .toList();
        _total = (page['state'] as Map)['like_count'] as int;
        _liked =
            (page['state'] as Map)['liked_by_me'] == true ||
            (page['state'] as Map)['liked_by_me'] == 1;
        _error = null;
      });
      service.install(session, (page['state'] as Map).cast<String, dynamic>());
    } on Object {
      if (mounted) setState(() => _error = '点赞信息暂时不可用');
    } finally {
      _loading = false;
      if (mounted &&
          _reloadPending &&
          !service.busy(widget.postId) &&
          Notifications.instance.scope != null &&
          ModalRoute.isCurrentOf(context) != false) {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    service.removeListener(_changed);
    Notifications.instance.removeListener(_identityChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(Language.of(context).uiLike824((_total).toString())),
            if (widget.showLikeButton)
              IconButton(
                tooltip: _liked == true ? '取消点赞' : '点赞',
                onPressed: service.busy(widget.postId)
                    ? null
                    : () async {
                        try {
                          await service.toggle(
                            widget.postId,
                            widget.api,
                            widget.sessions,
                          );
                        } on Object {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  Language.of(
                                    context,
                                  ).uiLikeOperationFailedPlease,
                                ),
                              ),
                            );
                          }
                        }
                      },
                icon: Icon(
                  _liked == true
                      ? Icons.thumb_up_alt
                      : Icons.thumb_up_alt_outlined,
                ),
              ),
          ],
        ),
        if (_error != null) TextButton(onPressed: _load, child: Text(_error!)),
        LayoutBuilder(
          builder: (context, c) {
            final count = ((c.maxWidth - 64) / 44).floor().clamp(
              0,
              _rows.length,
            );
            return Row(
              children: [
                for (final row in _rows.take(count))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: GestureDetector(
                      onTap: () => openSquareLiker(
                        context,
                        row['cid_number'] as String,
                        _session?.cidNumber,
                      ),
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: squareLikerAvatar(row, widget.api, _session),
                      ),
                    ),
                  ),
                if (_rows.isEmpty && _error == null)
                  Text(Language.of(context).uiNoLikesYet),
                const Spacer(),
                TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => SquareLikesPage(
                          postId: widget.postId,
                          api: widget.api,
                          sessions: widget.sessions,
                        ),
                      ),
                    );
                    if (mounted) unawaited(_load());
                  },
                  child: Text(
                    MaterialLocalizations.of(context).moreButtonTooltip,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    ),
  );
}

// 展示原通知分组、角标及刷新流程。 / Show the original notification grouping, badges and refresh process.

// 展示广场通知，协调分页、当前身份缓存和独立已读范围。 / Display Square notification, coordinate paging, current identity cache and independent read range.

class SquareNotificationsPage extends StatefulWidget {
  const SquareNotificationsPage({
    super.key,
    required this.api,
    required this.sessions,
    required this.onOpenPost,
    this.selectedTab,
    this.tabIndex = 0,
  });
  final SquareContentClient api;
  final SquareSessionProvider? sessions;
  final ValueListenable<int>? selectedTab;
  final int tabIndex;
  final Future<void> Function(String postId, int through) onOpenPost;
  @override
  State<SquareNotificationsPage> createState() =>
      SquareNotificationsPageState();
}

class SquareNotificationsPageState extends State<SquareNotificationsPage>
    with WidgetsBindingObserver {
  final _rows = <Map<String, dynamic>>[];
  String? _next;
  int? _through;
  int _revision = -1,
      _observedRevision = -1,
      _observedSequence = -1,
      _request = 0;
  bool _loading = false, _dirty = true, _scheduled = false;
  bool _wasVisible = false;
  bool _networkStarted = false,
      _resetFlight = false,
      _resetRequested = false,
      _forceRefresh = false;
  Future<void>? _loadFlight;
  String? _error;
  NotificationScope? _owner, _observedOwner;

  bool get _visible =>
      mounted &&
      (widget.selectedTab == null ||
          widget.selectedTab!.value == widget.tabIndex) &&
      ModalRoute.isCurrentOf(context) != false &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  @override
  void initState() {
    super.initState();
    final notifications = Notifications.instance;
    _observedOwner = notifications.scope;
    _observedRevision = notifications.listRevision;
    _observedSequence = notifications.interactionSequence;
    notifications.addListener(_changed);
    widget.selectedTab?.addListener(_activityChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _activityChanged();
  }

  @override
  void didUpdateWidget(covariant SquareNotificationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTab != widget.selectedTab) {
      oldWidget.selectedTab?.removeListener(_activityChanged);
      widget.selectedTab?.addListener(_activityChanged);
    }
    if (oldWidget.api != widget.api || oldWidget.sessions != widget.sessions) {
      _request++;
      _loadFlight = null;
      _loading = false;
      _dirty = true;
      _forceRefresh = true;
    }
    if (oldWidget.selectedTab != widget.selectedTab ||
        oldWidget.tabIndex != widget.tabIndex) {
      _activityChanged();
    } else {
      _scheduleRefresh();
    }
  }

  void _activityChanged() {
    final entered = _visible && !_wasVisible;
    _wasVisible = _visible;
    if (entered) {
      // 通知序列只反映通知写入，关系变化不会推进该序列。 / The notification sequence only reflects the write of notifications, and changes in relationships will not advance the sequence.
      _dirty = true;
      _forceRefresh = true;
      if (_rows.isNotEmpty) setState(() => _rows.clear());
    }
    _scheduleRefresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _wasVisible = false;
      return;
    }
    _activityChanged();
  }

  void _scheduleRefresh() {
    if (!_dirty || _loading || _scheduled || !_visible) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _dirty && !_loading && _visible) {
        unawaited(_load(reset: true));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _changed() {
    if (!mounted) return;
    final notifications = Notifications.instance, owner = notifications.scope;
    if (owner != _observedOwner) {
      _request++;
      _loadFlight = null;
      _observedOwner = owner;
      setState(() {
        _owner = null;
        _revision = -1;
        _rows.clear();
        _next = null;
        _through = null;
        _error = null;
        _loading = false;
        _networkStarted = false;
        _forceRefresh = false;
        _resetRequested = false;
      });
      _dirty = true;
    } else if (notifications.listRevision != _observedRevision ||
        notifications.interactionSequence != _observedSequence) {
      _dirty = true;
    }
    _observedRevision = notifications.listRevision;
    _observedSequence = notifications.interactionSequence;
    _scheduleRefresh();
  }

  bool _isCurrent(int request, NotificationScope owner) =>
      mounted && request == _request && Notifications.instance.isCurrent(owner);
  Future<void> refresh() async {
    if (!_visible) {
      _dirty = true;
      _forceRefresh = true;
      return;
    }
    if (_loading) {
      final owner = Notifications.instance.scope;
      final needsReset = !_resetFlight || !_networkStarted;
      if (!_networkStarted) {
        _forceRefresh = true;
        _dirty = true;
      }
      if (!_resetFlight) {
        _resetRequested = true;
        _dirty = true;
        _forceRefresh = true;
      }
      await _loadFlight;
      if (needsReset &&
          mounted &&
          _visible &&
          Notifications.instance.isCurrent(owner)) {
        if (_loading && _resetFlight) {
          await _loadFlight;
        } else if (_dirty && _forceRefresh) {
          await _load(reset: true);
        }
      }
      return;
    }
    _forceRefresh = true;
    await _load(reset: true);
  }

  void _install(NotificationScope owner, NotificationListSnapshot snapshot) {
    setState(() {
      _owner = owner;
      _revision = snapshot.revision;
      _through = snapshot.through;
      _next = snapshot.nextCursor;
      _rows
        ..clear()
        ..addAll(snapshot.items);
    });
  }

  Future<void> _readVisible() async {
    final owner = _owner, through = _through, request = _request;
    if (owner == null ||
        through == null ||
        through <= 0 ||
        !_visible ||
        !_isCurrent(request, owner) ||
        Notifications.instance.notificationUnread <= 0) {
      return;
    }
    await WidgetsBinding.instance.endOfFrame;
    if (_isCurrent(request, owner) && _visible) {
      await Notifications.instance.read(
        owner: owner,
        scope: 'notifications',
        through: through,
      );
    }
  }

  Future<void> _load({bool reset = false}) {
    if (_loading) return _loadFlight ?? Future<void>.value();
    if (!_visible) return Future<void>.value();
    final request = ++_request;
    _resetFlight = reset;
    _networkStarted = false;
    _resetRequested = false;
    setState(() {
      _loading = true;
      _error = null;
    });
    _dirty = false;
    late final Future<void> task;
    task = _loadCurrent(request, reset).whenComplete(() {
      if (mounted && request == _request) {
        setState(() => _loading = false);
        if (identical(_loadFlight, task)) _loadFlight = null;
        _scheduleRefresh();
      }
    });
    _loadFlight = task;
    return task;
  }

  Future<void> _loadCurrent(int request, bool reset) async {
    NotificationScope? owner;
    final notifications = Notifications.instance;
    try {
      if (!await notifications.restore()) throw StateError('当前身份不可用');
      if (!mounted || request != _request) return;
      owner = notifications.scope!;
      _networkStarted = true;
      _forceRefresh = false;
      final session = await widget.sessions?.ensureSession();
      if (!_isCurrent(request, owner)) return;
      if (session == null ||
          session.cidNumber != owner.cidNumber ||
          session.accountId != owner.accountId ||
          session.userIdentity != owner.userIdentity) {
        throw StateError('互动身份已变化');
      }
      final page = await widget.api.fetchNotifications(
        session: session,
        groupByPost: true,
        cursor: reset ? null : _next,
      );
      await session.validateCurrent();
      if (!_isCurrent(request, owner)) return;
      final state = page;
      if (!Notifications.valid(state, owner.cidNumber) ||
          state['bind_rev'] != owner.bindRev) {
        throw const FormatException('互动列表状态无效');
      }
      final merged = {
        for (final row in reset ? <Map<String, dynamic>>[] : _rows)
          row['post_id']: row,
        for (final raw in page['items'] as List)
          (raw as Map)['post_id']: raw.cast<String, dynamic>(),
      };
      final bound = page['list_through'] as int;
      final sequence = state['interaction_sequence'] as int;
      final snapshot = NotificationListSnapshot(
        revision: state['notice_rev'] as int,
        sequence: sequence <= bound ? sequence : bound,
        through: bound,
        nextCursor: page['next_cursor'] as String?,
        items: merged.values,
      );
      await notifications.accept(state, listChanged: false);
      if (!_isCurrent(request, owner)) return;
      if (notifications.listRevision > snapshot.revision ||
          notifications.interactionSequence > snapshot.sequence ||
          (_owner == owner && snapshot.revision < _revision)) {
        _dirty = true;
        return;
      }
      _dirty = _resetRequested;
      final stored = await notifications.cacheList(
        owner,
        snapshot,
        isCurrentRequest: () => _isCurrent(request, owner!),
      );
      if (!_isCurrent(request, owner)) return;
      if (!stored) {
        _dirty = true;
        return;
      }
      if (notifications.listRevision > snapshot.revision ||
          notifications.interactionSequence > snapshot.sequence) {
        _dirty = true;
        return;
      }
      _install(owner, snapshot);
      _dirty = _resetRequested;
      await _readVisible();
    } on Object {
      if (mounted &&
          request == _request &&
          (owner == null || notifications.isCurrent(owner))) {
        setState(() => _error = '互动读取失败，请下拉重试');
      }
    }
  }

  @override
  void dispose() {
    _request++;
    Notifications.instance.removeListener(_changed);
    widget.selectedTab?.removeListener(_activityChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: refresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) ListTile(title: Text(_error!), onTap: refresh),
        if ((_owner == null || _rows.isEmpty) && !_loading && _error == null)
          ListTile(title: Text(Language.of(context).uiNoCommentsYet)),
        for (final row in _owner == null ? <Map<String, dynamic>>[] : _rows)
          Card(
            child: ListTile(
              title: Text(
                (row['post_title'] as String?)?.isNotEmpty == true
                    ? row['post_title'] as String
                    : (row['post_excerpt'] as String? ?? '内容'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                Language.of(context).uiReceivedCommentInteractions(
                  (row['notice_count']).toString(),
                ),
              ),
              trailing: Badge(
                isLabelVisible: (row['comment_unread'] as int) > 0,
                label: Text(
                  (row['comment_unread'] as int) > 99
                      ? '99+'
                      : '${row['comment_unread']}',
                ),
                child: const Icon(Icons.mode_comment_outlined),
              ),
              onTap: () =>
                  widget.onOpenPost(row['post_id'] as String, _through ?? 0),
            ),
          ),
        if (_next != null)
          TextButton(
            onPressed: _loading ? null : () => _load(),
            child: Text(Language.of(context).uiMoreInteractions),
          ),
      ],
    ),
  );
}

/// 推送与通知列表共用一个详情读取；目标评论由共用评论区定位。 / The list of pushes and notifications shares a detail reading; the target comments are located in the shared comment area.
Future<void> openSquareNotification(
  BuildContext context, {
  required String postId,
  String? commentId,
  int? notificationThrough,
}) async {
  try {
    final api = context.read<SquareContentClient>();
    final security = context.read<AccountSecurityService?>();
    final revision = security?.revision.value;
    final session = await context.read<SquareSessionProvider>().ensureSession();
    if (session == null || !context.mounted) return;
    final post = await api.fetchPostDetail(session: session, postId: postId);
    await session.validateCurrent();
    if (!context.mounted || revision != security?.revision.value) return;
    final initialRead = SquareDetailRead(
      session: session,
      postId: postId,
      revision: revision,
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => post.postType == SquarePostType.article
            ? SquareArticleDetailPage(
                post: post,
                initialRead: initialRead,
                initialCommentId: commentId,
                notificationThrough: notificationThrough,
              )
            : SquarePostDetailPage(
                post: post,
                initialRead: initialRead,
                initialCommentId: commentId,
                notificationThrough: notificationThrough,
              ),
      ),
    );
  } on Object {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Language.of(context).uiNotificationContentIsTemporarily,
          ),
        ),
      );
    }
  }
}
