// 展示评论与讨论串，并保留原评论操作围栏。 / Display comments and discussion strings, and keep the original comment operation fence.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:citizen_square/interaction/actions.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_storage/social.dart' as social_store show Reply;
import 'package:citizen_storage/social.dart';
import 'package:citizen_user/api.dart' show SquareApiClient, SquareSession;
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/notifications.dart'
    show NotificationScope, Notifications;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:language/language.dart';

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
  final SquareApiClient? api;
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
  late final SquareApiClient _api;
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
    _api = widget.api ?? context.read<SquareApiClient>();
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
  final SquareApiClient api;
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
