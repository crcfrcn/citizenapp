// 装配统一发布页面及原正文收集合同。 / Uniformly publish the configuration and collect the original text on the unified release page.

import 'dart:async';

import 'package:citizen_chain/service.dart';
import 'package:citizen_scanner/sign.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_square/article/compose.dart';
import 'package:citizen_square/compose/body.dart';
import 'package:citizen_square/compose/media.dart';
import 'package:citizen_square/compose/service.dart';
import 'package:citizen_square/draft/media.dart';
import 'package:citizen_square/draft/page.dart';
import 'package:citizen_square/draft/store.dart';
import 'package:citizen_square/media/upload.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_square/post/store.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/context.dart' show CurrentUserContext;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/identity/state.dart'
    show FinalizedIdentityResolver, SquareIdentityService, SquareIdentityState, selectCidSigner;

import 'package:citizen_user/membership/service.dart' show SubscriptionService;
import 'package:citizen_user/profile/data.dart'
    show CitizenProfileCache, CitizenProfileMediaCache;
import 'package:citizen_user/profile/page.dart' show ProfileAvatar;
import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:language/language.dart';

// 装配固定类型发布编辑器，按CID隔离草稿、媒体和发布生命周期。 / Install a fixed type publishing editor that isolates drafts, media, and publishing lifecycle by CID.

/// 广场发布页公共外壳；[postType] 由广场圆弧入口决定，页面内不可切换。 / The public shell of the plaza announcement page; [postType] is determined by the plaza arc entrance, and the page cannot be switched inside.
class SquareComposePage extends StatefulWidget {
  const SquareComposePage({
    super.key,
    required this.postType,
    this.identityService,
    this.identityRevision,
    this.publishService,
    this.draftStore,
    this.profileCache,
    this.profileMediaCache,
    this.initialText,
    this.initialTitle,
    this.replaceId,
    this.initialVisibility = SquarePostVisibility.public,
  });

  final SquareIdentityService? identityService;
  final Listenable? identityRevision;
  final SquarePublishService? publishService;
  final SquareComposeDraftRepository? draftStore;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquarePostType postType;

  /// 编辑既有帖时预填正文/标题；媒体需重选（远端资源无法转回本地草稿）。 / When editing existing posts, pre-fill the text/title; media needs to be re-selected (remote resources cannot be transferred back to the local draft).
  final String? initialText;
  final String? initialTitle;
  final String? replaceId;
  final SquarePostVisibility initialVisibility;

  @override
  State<SquareComposePage> createState() => _SquareComposePageState();
}

/// 一次本地编辑的归属；排队写入只消费此对象，不重读当前页面的CID、类型或仓库。 / Ownership of a local edit; queued writes consume only this object, without re-reading the CID, type or repository of the current page.
class _DraftEditor {
  _DraftEditor({
    required this.id,
    required this.type,
    required this.store,
    this.initialText,
    this.initialTitle,
    this.replaceId,
    this.visibility = SquarePostVisibility.public,
  });
  final String id;
  final SquarePostType type;
  final SquareComposeDraftRepository store;
  final String? initialText, initialTitle, replaceId;
  SquarePostVisibility visibility;
  SquareIdentityState? identity;
  ComposeSnapshot? snapshot;
  bool saved = false,
      pendingIdentity = false,
      published = false,
      recovering = false,
      installing = false;
  String? get cid => identity?.cidNumber;
}

class _SquareComposePageState extends State<SquareComposePage>
    with WidgetsBindingObserver {
  var _documentKey = GlobalKey<SquareDocumentComposeBodyState>();
  var _articleKey = GlobalKey<SquareArticleComposeBodyState>();
  var _videoKey = GlobalKey<SquareVideoComposeBodyState>();

  SquarePublishService? _publishService;
  late SquareIdentityService _identityService;
  late CitizenProfileCache _profileCache;
  late CitizenProfileMediaCache _profileMediaCache;
  late Future<SquareIdentityState> _identityFuture;
  late _DraftEditor _draft;
  final _boxOwner = ValueNotifier<_DraftEditor?>(null);
  Listenable? _identityRevision;
  int _identityGeneration = 0;
  bool _changingIdentity = false;
  _DraftEditor? _publishingEditor;
  SquareIdentityState? get _identity => _draft.identity;
  bool get _publishing => identical(_publishingEditor, _draft);
  Timer? _autosaveTimer;
  Future<void> _saveChain = Future<void>.value();
  String? _avatarPath;
  bool _avatarSet = false;
  int _documentImageCount = 0;
  SquareLocalMediaDraft? _selectedVideo;

  SquarePublishStage _stage = SquarePublishStage.idle;
  bool _contentValid = false;
  bool _dependenciesReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _draft = _newDraft(seed: true);
    _profileCache = widget.profileCache ?? const CitizenProfileCache();
    _profileMediaCache = widget.profileMediaCache ?? CitizenProfileMediaCache();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final injectedIdentity = widget.identityService;
    if (injectedIdentity != null) {
      _identityService = injectedIdentity;
    } else {
      final sdk = context.read<CitizenSdk>();
      _identityService = SquareIdentityService(
        wallet: sdk,
        currentUserContext: context.read<CurrentUserContext>(),
      );
    }
    _publishService = widget.publishService;
    _identityRevision =
        widget.identityRevision ??
        context.read<AccountSecurityService?>()?.revision;
    _identityRevision?.addListener(_onIdentityChanged);
    _reloadIdentity();
    _dependenciesReady = true;
  }

  _DraftEditor _newDraft({bool seed = false}) => _DraftEditor(
    id: 'd${DateTime.now().microsecondsSinceEpoch}',
    type: widget.postType,
    store: widget.draftStore ?? SquareComposeDraftStore.instance,
    initialText: seed ? widget.initialText : null,
    initialTitle: seed ? widget.initialTitle : null,
    replaceId: seed ? widget.replaceId : null,
    visibility: seed ? widget.initialVisibility : SquarePostVisibility.public,
  );
  bool _current(_DraftEditor draft) => identical(draft, _draft);
  void _resetEditor({bool seed = false}) {
    _draft = _newDraft(seed: seed);
    _documentKey = GlobalKey<SquareDocumentComposeBodyState>();
    _articleKey = GlobalKey<SquareArticleComposeBodyState>();
    _videoKey = GlobalKey<SquareVideoComposeBodyState>();
    _avatarPath = null;
    _avatarSet = false;
    _documentImageCount = 0;
    _selectedVideo = null;
    _contentValid = false;
    _stage = SquarePublishStage.idle;
  }

  @override
  void didUpdateWidget(covariant SquareComposePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identityRevision != widget.identityRevision) {
      _identityRevision?.removeListener(_onIdentityChanged);
      _identityRevision =
          widget.identityRevision ??
          context.read<AccountSecurityService?>()?.revision;
      _identityRevision?.addListener(_onIdentityChanged);
    }
    if (oldWidget.postType != widget.postType ||
        oldWidget.draftStore != widget.draftStore ||
        oldWidget.identityService != widget.identityService ||
        oldWidget.identityRevision != widget.identityRevision) {
      _captureLatestSnapshot();
      _autosaveTimer?.cancel();
      _saveInBackground(_draft);
      if (oldWidget.postType != widget.postType ||
          oldWidget.draftStore != widget.draftStore) {
        _resetEditor(seed: true);
      } else if (_draft.identity == null) {
        _resetEditor();
      }
      if (widget.identityService != null) {
        _identityService = widget.identityService!;
      }
      _reloadIdentity(changing: true);
    }
  }

  void _onIdentityChanged() {
    if (!mounted) return;
    _captureLatestSnapshot();
    _autosaveTimer?.cancel();
    _saveInBackground(_draft);
    if (_draft.identity == null) _resetEditor();
    setState(() => _reloadIdentity(changing: true));
  }

  void _reloadIdentity({bool changing = false}) {
    final generation = ++_identityGeneration, original = _draft;
    _changingIdentity = changing;
    if (changing) {
      _avatarPath = null;
      _avatarSet = false;
      _boxOwner.value = null;
    }
    _identityFuture = _identityService.loadCurrent().then((identity) {
      if (generation != _identityGeneration || !_current(original)) {
        if (generation != _identityGeneration &&
            original.identity == null &&
            original.pendingIdentity) {
          unawaited(_saveRetiredIdentity(original, identity));
        }
        return identity;
      }
      final old = original.identity;
      final sameOwner =
          old == null ||
          (old.cidNumber?.isNotEmpty == true &&
              old.cidNumber == identity.cidNumber) ||
          (old.cidNumber?.isNotEmpty != true &&
              old.accountId == identity.accountId);
      if (!sameOwner) _resetEditor();
      final draft = _draft;
      draft.identity = identity;
      _changingIdentity = false;
      if (mounted) {
        _boxOwner.value = draft;
        unawaited(_loadAvatar(identity, generation));
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _refreshEditorState(draft),
        );
      }
      // 系统返回后本地身份才到达时，仍为退出时的编辑保存，不读取已销毁子组件。 / When the local identity reaches the system after returning, it is still saved as an edit at the time of exit and does not read the destroyed subcomponents.
      if (draft.pendingIdentity) _saveInBackground(draft);
      return identity;
    });
  }

  Future<void> _saveRetiredIdentity(
    _DraftEditor draft,
    SquareIdentityState identity,
  ) async {
    final cid = identity.cidNumber;
    if (cid == null || cid.isEmpty) return;
    try {
      // 迟到的本地读取只补全原编辑对象；当前编辑对象和页面不采用此结果。 / Delayed local read only fills in the original editing object; the current editing object and page do not use this result.
      draft.identity = identity;
      await _flushDraft(draft);
    } on Object {
      /* 原仓库失败不能改写当前草稿归属。 / The original repository failed and cannot be rewritten to change the current draft's ownership. */
    }
  }

  /// 发布页只读当前 CID 的公开资料与已验证媒体缓存，不额外联网，也不建立本机头像 / The post editor reads only the current CID's public profile and verified media cache; it makes no additional network requests and does not establish a local avatar
  /// 第二真源。用户已设置但缓存暂缺时显示中性占位，不能回退内置随机头像。 / a second source of truth. If the user has set an avatar but its cache is temporarily missing, show a neutral placeholder; never fall back to a built-in random avatar.
  Future<void> _loadAvatar(SquareIdentityState identity, int generation) async {
    final cidNumber = identity.cidNumber?.trim() ?? '';
    if (cidNumber.isEmpty) return;
    try {
      final profile = await _profileCache.read(cidNumber);
      if (profile == null) return;
      final media = await _profileMediaCache.read(profile);
      if (mounted &&
          generation == _identityGeneration &&
          _identity?.cidNumber == identity.cidNumber) {
        setState(() {
          _avatarPath = media.avatarPath;
          _avatarSet = profile.avatarKey?.trim().isNotEmpty == true;
        });
      }
    } on Exception {
      // 头像缓存读取失败不阻塞发布编辑。 / The failed reading of the avatar cache does not block the release editing.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _identityRevision?.removeListener(_onIdentityChanged);
    _boxOwner.dispose();
    _autosaveTimer?.cancel();
    // 路由被系统手势直接移除时，使用已缓存快照继续排队保存；不再读取已销毁子组件。 / When the routing is removed by the system gesture, continue queuing to save using the cached snapshot; no longer read the destroyed subcomponents.
    _saveInBackground(_draft);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _autosaveTimer?.cancel();
      _refreshEditorState();
      _saveInBackground(_draft);
    }
  }

  ComposeBodyCollector? get _activeBody => switch (_draft.type) {
    SquarePostType.document =>
      _documentKey.currentState as ComposeBodyCollector?,
    SquarePostType.article => _articleKey.currentState as ComposeBodyCollector?,
    SquarePostType.video => _videoKey.currentState as ComposeBodyCollector?,
  };

  Future<SquareLocalMediaDraft> _persistMedia(
    _DraftEditor draft,
    SquareLocalMediaDraft media,
  ) async {
    if (!_current(draft) || _changingIdentity) return media;
    if (draft.cid?.isNotEmpty != true) await _identityFuture;
    if (!_current(draft) ||
        _changingIdentity ||
        draft.cid?.isNotEmpty != true) {
      return media;
    }
    return ComposeDraftMedia.persist(draft.cid!, draft.id, media);
  }

  /// 内容变化同时更新发布按钮和最新快照，再防抖 800ms 持久化草稿。 / Content changes are simultaneously updated and published buttons and the latest snapshots, and then prevent shaking 800ms durable drafts.
  void _handleBodyChanged(_DraftEditor draft) {
    if (!_current(draft) || _changingIdentity || draft.installing) return;
    // 文本监听器触发时先同步缓存，保证同一帧立刻发生系统返回也能取得最后一个字符； / When the text listener triggers, the synchronization cache is first synchronized to ensure that the last character can be obtained immediately after the system returns for the same frame;
    // 发布按钮的 setState 延到下一帧，避免在子组件构建阶段重建父组件。 / The setState of the publish button is deferred to the next frame to avoid rebuilding the parent component during the construction phase of the child component.
    _captureLatestSnapshot();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _refreshEditorState(draft),
    );
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(
      const Duration(milliseconds: 800),
      () => _saveInBackground(draft),
    );
  }

  void _refreshEditorState([_DraftEditor? owner]) {
    if (!mounted || _changingIdentity || (owner != null && !_current(owner))) {
      return;
    }
    final valid = _captureLatestSnapshot();
    if (valid == null) return;
    // 即使合法性未变化也重建顶部媒体入口，使首图缩略图等子编辑器状态即时同步。 / Even if the legality doesn't change, it rebuilds the top media entry point, making the subeditor state of thumbnails and other subeditors like the homepage update in real time.
    setState(() => _contentValid = valid);
  }

  /// 只同步读取子编辑器，不触发布局；用于输入事件与退出事件之间的零帧窗口。 / Synchronous reading of subeditors only, without touching the hub; used for a zero-frame window between input and exit events.
  bool? _captureLatestSnapshot() {
    final collector = _activeBody;
    if (collector == null) return null;
    _draft.snapshot = collector.snapshot();
    final valid = collector.isContentValid;
    return valid;
  }

  /// 快照当前内容存草稿；空内容不存（已存过则删除）。 / The snapshot saves the current content as a draft; empty content is not saved (delete if it has been saved).
  Future<void> _saveDraft() async {
    _refreshEditorState();
    await _flushLatestSnapshot();
  }

  void _saveInBackground(_DraftEditor draft) {
    unawaited(
      _flushDraft(draft).catchError((Object _) {
        if (mounted && _current(draft) && !_changingIdentity) {
          _showError('草稿保存失败，请重试');
        }
      }),
    );
  }

  Future<void> _flushLatestSnapshot() => _flushDraft(_draft);

  /// 每份快照固定发起时的CID、草稿、类型及仓库；保存链只负责顺序，不改变归属。 / The CID, draft, type and repository of each snapshot when it is fixedly initiated; the save chain only takes care of the order, and does not change the attribution.
  Future<void> _flushDraft(_DraftEditor draft) async {
    if (identical(_publishingEditor, draft) ||
        draft.published ||
        draft.recovering ||
        draft.installing) {
      return;
    }
    final cid = draft.cid, snapshot = draft.snapshot;
    final visibility = draft.visibility;
    if (cid == null || cid.isEmpty) {
      draft.pendingIdentity = snapshot != null && !snapshot.isEmpty;
      return;
    }
    if (snapshot == null) return;
    draft.pendingIdentity = false;
    _saveChain = _saveChain
        .catchError((_) {})
        .then((_) => _writeSnapshot(draft, cid, snapshot, visibility));
    await _saveChain;
  }

  Future<void> _writeSnapshot(
    _DraftEditor draft,
    String cid,
    ComposeSnapshot snapshot,
    SquarePostVisibility visibility,
  ) async {
    if (snapshot.isEmpty) {
      if (draft.saved) {
        await draft.store.delete(cid, draft.id);
        draft.saved = false;
      }
      return;
    }
    await draft.store.save(
      SquareComposeDraft(
        draftId: draft.id,
        cidNumber: cid,
        postType: draft.type,
        postVisibility: visibility,
        title: snapshot.title,
        text: snapshot.text,
        media: snapshot.media,
        contentSections: snapshot.contentSections,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    draft.saved = true;
  }

  /// 退出/取消前把待保存的草稿立即落盘。 / Save the draft you're working on immediately before exiting/canceling.
  Future<void> _flushAndPop() async {
    final draft = _draft;
    _autosaveTimer?.cancel();
    try {
      await _saveDraft();
      if (mounted && _current(draft)) Navigator.of(context).maybePop();
    } on Object {
      if (mounted && _current(draft)) _showError('草稿保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _saveInBackground(_draft);
      },
      child: Scaffold(
        body: SafeArea(
          child: FutureBuilder<SquareIdentityState>(
            future: _identityFuture,
            builder: (context, snapshot) {
              final identity = snapshot.connectionState == ConnectionState.done
                  ? (snapshot.data ?? const SquareIdentityState(accountId: ''))
                  : const SquareIdentityState(accountId: '');
              return Column(
                children: [
                  _TopBar(
                    title: '发${widget.postType.label}',
                    publishing: _publishing,
                    recovering: _draft.recovering,
                    canCancel:
                        !_publishing ||
                        _stage == SquarePublishStage.processingMedia,
                    stageLabel: _stage.label,
                    onCancel:
                        _publishing &&
                            _stage == SquarePublishStage.processingMedia
                        ? _cancelMediaProcessing
                        : _flushAndPop,
                    onDrafts: _openDrafts,
                    onPublish:
                        identity.hasWallet &&
                            identity.signMode != null &&
                            identity.cidNumber?.isNotEmpty == true &&
                            _contentValid &&
                            _publishingEditor == null &&
                            !_changingIdentity
                        ? () => _publish(identity)
                        : null,
                  ),
                  _IdentityBar(
                    identity: identity,
                    avatarPath: _avatarPath,
                    avatarSet: _avatarSet,
                    visibility: _draft.visibility,
                    onVisibility:
                        _publishing || _draft.recovering || _changingIdentity
                        ? null
                        : _chooseVisibility,
                    mediaAction:
                        _publishing || _draft.recovering || _changingIdentity
                        ? null
                        : _buildMediaAction(),
                  ),
                  Expanded(
                    child: Visibility(
                      visible: !_changingIdentity,
                      maintainState: true,
                      replacement: Center(
                        child: Text(
                          snapshot.hasError
                              ? Language.of(context).couldNotReadThe
                              : Language.of(context).readingTheIdentityOn,
                        ),
                      ),
                      child: IgnorePointer(
                        ignoring: _publishing || _draft.recovering,
                        child: _buildBody(),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final draft = _draft;
    return switch (draft.type) {
      SquarePostType.document => SquareDocumentComposeBody(
        key: _documentKey,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
        onMediaCountChanged: (count) {
          if (mounted && _current(draft) && count != _documentImageCount) {
            setState(() => _documentImageCount = count);
          }
        },
      ),
      SquarePostType.article => SquareArticleComposeBody(
        key: _articleKey,
        initialTitle: draft.initialTitle,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
      ),
      SquarePostType.video => SquareVideoComposeBody(
        key: _videoKey,
        initialText: draft.initialText,
        onChanged: () => _handleBodyChanged(draft),
        persistMedia: (media) => _persistMedia(draft, media),
        onVideoChanged: (video) {
          if (mounted && _current(draft) && video != _selectedVideo) {
            setState(() => _selectedVideo = video);
          }
        },
      ),
    };
  }

  /// 原类型胶囊位置只承载当前编辑器的媒体入口，不重复显示内容类型。 / The original type capsule position only carries the media entry of the current editor and does not display the content type repeatedly.
  Widget? _buildMediaAction() => switch (_draft.type) {
    SquarePostType.document => ComposeMediaAddButton(
      key: const ValueKey('document-add-images'),
      icon: Icons.add_photo_alternate_outlined,
      tooltip: _documentImageCount >= documentMaxImages
          ? '最多选择 $documentMaxImages 张图片'
          : '添加图片',
      onPressed: _documentImageCount >= documentMaxImages
          ? null
          : () => _documentKey.currentState?.pickImages(),
    ),
    SquarePostType.video =>
      _selectedVideo == null
          ? ComposeMediaAddButton(
              key: const ValueKey('video-picker'),
              icon: Icons.video_library_outlined,
              tooltip: '选择视频',
              onPressed: () => _videoKey.currentState?.pickVideo(),
            )
          : ComposeVideoThumbnailButton(
              key: const ValueKey('video-picker-thumbnail'),
              path: _selectedVideo!.path,
              onPressed: () => _videoKey.currentState?.pickVideo(),
            ),
    SquarePostType.article => ComposeMediaAddButton(
      key: const ValueKey('article-add-section'),
      icon: Icons.post_add_outlined,
      iconSize: 25,
      tooltip: '添加图文框',
      onPressed: () => _articleKey.currentState?.addTextSection(),
    ),
  };

  Future<void> _chooseVisibility() async {
    final owner = _draft;
    final selected = await showDialog<SquarePostVisibility>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(Language.of(context).uiSelectVisible),
        children: [
          RadioGroup<SquarePostVisibility>(
            groupValue: owner.visibility,
            onChanged: (value) {
              if (value != null) Navigator.of(dialog).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final value in SquarePostVisibility.values)
                  RadioListTile<SquarePostVisibility>(
                    title: Text(value.label),
                    value: value,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!mounted ||
        !_current(owner) ||
        _changingIdentity ||
        _publishing ||
        owner.recovering ||
        selected == null) {
      return;
    }
    setState(() => owner.visibility = selected);
    _handleBodyChanged(owner);
  }

  Future<void> _openDrafts() async {
    final original = _draft;
    if (_changingIdentity || original.cid?.isNotEmpty != true || _publishing) {
      return;
    }
    _autosaveTimer?.cancel();
    try {
      await _saveDraft();
    } on Object {
      if (mounted && _current(original)) _showError('草稿保存失败，请重试');
      return;
    }
    if (!mounted || !_current(original) || _changingIdentity) return;
    final selected = await Navigator.of(context).push<SquareComposeDraft>(
      MaterialPageRoute(
        builder: (_) => ValueListenableBuilder<_DraftEditor?>(
          valueListenable: _boxOwner,
          builder: (context, draft, _) {
            final cid = draft?.cid;
            if (cid == null || cid.isEmpty) {
              return Scaffold(
                appBar: AppBar(title: Text(Language.of(context).uiDraftBox)),
                body: Center(
                  child: Text(
                    Language.of(context).uiLocalIdentityInformationIs,
                  ),
                ),
              );
            }
            return DraftsPage(
              cidNumber: cid,
              postType: draft!.type,
              store: draft.store,
            );
          },
        ),
      ),
    );
    if (selected == null || !mounted || _changingIdentity) return;
    final owner = _draft;
    if (selected.cidNumber != owner.cid || selected.postType != owner.type) {
      _showError('草稿身份或类型已变化，请重新选择');
      return;
    }
    var restored = selected;
    try {
      final store = owner.store;
      if (store is SquareComposeDraftStore) {
        restored = await store.restore(selected);
      }
    } on Object {
      if (mounted && _current(owner)) _showError('草稿媒体读取失败，原数据已保留');
      return;
    }
    if (!mounted || !_current(owner) || _changingIdentity) return;
    final pending = await const SquarePostStore().readPublication(
      selected.cidNumber,
      restored.draftId,
    );
    if (!mounted || !_current(owner) || _changingIdentity) return;
    final draft =
        _DraftEditor(id: restored.draftId, type: owner.type, store: owner.store)
          ..visibility = restored.postVisibility
          ..identity = owner.identity
          ..saved = true
          ..recovering = pending != null
          ..installing = true;
    _autosaveTimer?.cancel();
    setState(() => _draft = draft);
    _boxOwner.value = draft;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_current(draft) || _changingIdentity) return;
      switch (draft.type) {
        case SquarePostType.document:
          _documentKey.currentState?.restore(restored);
        case SquarePostType.article:
          _articleKey.currentState?.restore(restored);
        case SquarePostType.video:
          _videoKey.currentState?.restore(restored);
      }
      draft.installing = false;
      _refreshEditorState(draft);
    });
  }

  SquarePublishService _requirePublishService() {
    final existing = _publishService;
    if (existing != null) return existing;
    final sdk = context.read<CitizenSdk>();
    final created = SquarePublishService(
      identityResolver: context.read<FinalizedIdentityResolver>(),
      chain: sdk,
      transactions: sdk,
      uploadService: SquareUploadService(
        subscriptionService: SubscriptionService(
          wallet: sdk,
          chain: sdk,
          transactions: sdk,
          identityResolver: context.read<FinalizedIdentityResolver>(),
          chainData: context.read<ChainDataService>(),
        ),
      ),
    );
    _publishService = created;
    return created;
  }

  Future<void> _publish(SquareIdentityState identity) async {
    if (_publishingEditor != null || _changingIdentity) return;
    final draft = _draft;
    final collector = _activeBody;
    if (collector == null) return;
    final payload = collector.collect();
    if (!payload.isValid) {
      _showError(payload.error!);
      return;
    }
    final service = _requirePublishService();
    _captureLatestSnapshot();
    _autosaveTimer?.cancel();
    setState(() {
      _publishingEditor = draft;
      _stage = SquarePublishStage.signingIn;
    });
    final sessions = context.read<SquareSessionProvider>();
    try {
      await _saveChain;
      if (!_current(draft) ||
          _changingIdentity ||
          draft.identity?.accountId != identity.accountId) {
        throw StateError('发布身份已变化');
      }
      final cid = identity.cidNumber;
      if (cid == null) throw StateError('保存发布草稿前必须取得 CID');
      final pending = await const SquarePostStore().readPublication(
        cid,
        draft.id,
      );
      if (pending == null && draft.snapshot != null) {
        await _writeSnapshot(draft, cid, draft.snapshot!, draft.visibility);
      }
      if (!_current(draft) ||
          _changingIdentity ||
          draft.identity?.accountId != identity.accountId) {
        throw StateError('发布身份已变化');
      }
      final result = await service.publish(
        draftId: draft.id,
        identity: identity,
        chooseSigner: (verified) async {
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          final wallet = await context.read<CitizenSdk>().getWalletState().result;
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          final signer = await selectCidSigner(verified, wallet, context);
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          return signer.accountId;
        },
        postType: draft.type,
        postVisibility: draft.visibility,
        text: payload.text,
        title: payload.title,
        contentSections: payload.contentSections,
        mediaDrafts: payload.mediaDrafts,
        sessionForAccount: (accountId) async =>
            await sessions.ensureSessionForAccountId(accountId) ??
            (throw StateError('MLS会话不可用')),
        externalSigning: (pending) {
          if (!mounted || !_current(draft) || _changingIdentity) {
            throw StateError('发布身份已变化');
          }
          return showCitizenSdkQrResponse(
            context,
            request: pending.qrRequest,
            expiresAt: BigInt.from(
              pending.expiresAt.millisecondsSinceEpoch ~/ 1000,
            ),
          );
        },
        replaceId: draft.replaceId,
        onStage: (stage) {
          if (mounted && _current(draft)) setState(() => _stage = stage);
        },
      );
      // 帖子、媒体引用和草稿删除已由服务端结果驱动的本地事务处理。 / Posts, media citations and drafts are deleted by server-driven local transaction processing.
      // 关闭快照，避免 dispose/生物识别生命周期回调把已发布草稿重新写回。 / Turn off snapshots to avoid the dispose/biorecognition lifecycle callback rewriting the published draft.
      draft.published = true;
      draft.snapshot = null;
      draft.saved = false;
      if (!mounted || !_current(draft)) return;
      _autosaveTimer?.cancel();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.completionWarning ?? Language.of(context).published,
          ),
          backgroundColor: AppTheme.primary,
        ),
      );
      Navigator.of(context).pop(result.post);
    } catch (e) {
      // 失败保留已提交草稿；存在发布恢复行时重试只继续确认/收尾，禁止重发。 / On failure, retain the submitted draft. If a publication recovery record exists, retries may only resume confirmation or local completion; never publish it again.
      final cid = identity.cidNumber;
      if (cid != null) {
        final pending = await const SquarePostStore().readPublication(
          cid,
          draft.id,
        );
        draft.recovering = pending != null;
        if (mounted && _current(draft)) setState(() {});
      }
      if (mounted && _current(draft)) _showError('发布未完成：$e');
    } finally {
      _publishingEditor = null;
      if (mounted) setState(() => _stage = SquarePublishStage.idle);
    }
  }

  Future<void> _cancelMediaProcessing() async {
    await _requirePublishService().cancelMediaProcessing();
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppTheme.danger),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.publishing,
    required this.recovering,
    required this.canCancel,
    required this.stageLabel,
    required this.onCancel,
    required this.onDrafts,
    required this.onPublish,
  });

  final String title;
  final bool publishing;
  final bool recovering;
  final bool canCancel;
  final String stageLabel;
  final VoidCallback onCancel;
  final VoidCallback onDrafts;
  final VoidCallback? onPublish;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 54,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 标题以整屏宽度的几何中心定位，不受左右操作区宽度影响。 / The title is positioned at the geometric center of the full screen width, unaffected by the width of the left and right operating areas.
          Transform.translate(
            offset: Offset(0, -AppLayout.scaled(context, 4)),
            child: Center(
              child: Text(
                title,
                key: const ValueKey('compose-centered-title'),
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 18),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(left: AppLayout.scaled(context, 8)),
              child: TextButton(
                onPressed: canCancel ? onCancel : null,
                child: Text(
                  publishing
                      ? Language.of(context).stop
                      : MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: EdgeInsets.only(right: AppLayout.scaled(context, 12)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: publishing ? null : onDrafts,
                    child: Text(Language.of(context).uiDraft),
                  ),
                  SizedBox(width: AppLayout.scaled(context, 2)),
                  Tooltip(
                    message: publishing
                        ? stageLabel
                        : recovering
                        ? '恢复上次发布'
                        : '发布',
                    child: FilledButton(
                      key: const ValueKey('compose-publish-button'),
                      onPressed: onPublish,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        disabledBackgroundColor: const Color(0xFFCBD5E1),
                        disabledForegroundColor: Colors.white,
                        minimumSize: const Size(56, 32),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        visualDensity: VisualDensity.standard,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: Text(
                        publishing
                            ? Language.of(context).publishing
                            : recovering
                            ? '恢复'
                            : '发布',
                      ),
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
}

class _IdentityBar extends StatelessWidget {
  const _IdentityBar({
    required this.identity,
    required this.avatarPath,
    required this.avatarSet,
    required this.mediaAction,
    required this.visibility,
    required this.onVisibility,
  });

  final SquareIdentityState identity;
  final String? avatarPath;
  final bool avatarSet;
  final Widget? mediaAction;
  final SquarePostVisibility visibility;
  final VoidCallback? onVisibility;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('compose-fixed-identity-bar'),
      height: AppLayout.scaled(context, 50),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            ProfileAvatar(
              key: const ValueKey('compose-user-avatar'),
              imagePath: avatarPath,
              userImageSet: avatarSet,
              size: 40,
              seed: identity.cidNumber ?? identity.accountId,
              borderRadius: 20,
              showBadge: false,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('compose-visibility'),
                  onPressed: onVisibility,
                  style: TextButton.styleFrom(
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    disabledBackgroundColor: Theme.of(
                      context,
                    ).scaffoldBackgroundColor,
                    foregroundColor: AppTheme.primary,
                    disabledForegroundColor: AppTheme.primary,
                    side: const BorderSide(color: AppTheme.primary),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 28),
                    shape: const StadiumBorder(),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        visibility.label,
                        style: visibility == SquarePostVisibility.public
                            ? TextStyle(
                                fontSize:
                                    Theme.of(context)
                                        .inputDecorationTheme
                                        .hintStyle
                                        ?.fontSize ??
                                    Theme.of(
                                      context,
                                    ).textTheme.bodyLarge?.fontSize,
                              )
                            : null,
                      ),
                      const SizedBox(width: 5),
                      const RotatedBox(
                        key: ValueKey('compose-visibility-chevron'),
                        quarterTurns: 1,
                        child: Icon(
                          Icons.chevron_right,
                          color: AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            ?mediaAction,
          ],
        ),
      ),
    );
  }
}

// 定义编辑器提交载荷、不可变快照及草稿媒体保存接口。 / Define the editor submission load, immutable snapshot, and draft media storage interface.

/// 选中媒体后把临时文件持久化到当前 CID 草稿目录；null 时沿用原路径。 / After selecting a media, the temporary file is persisted to the current CID draft directory; otherwise, it is used with the original path.
typedef ComposeMediaPersistor =
    Future<SquareLocalMediaDraft> Function(SquareLocalMediaDraft media);

/// 各模式子编辑器交给发布壳的统一载荷：校验失败带 [error]，否则带发布所需字段。 / Each mode sub-editor is given a unified payload to the release shell: error message [error] if validation fails, otherwise include the fields required for release.
class ComposePayload {
  const ComposePayload.ok({
    required this.text,
    this.title,
    required this.mediaDrafts,
    this.contentSections,
  }) : error = null;

  const ComposePayload.invalid(this.error)
    : text = '',
      title = null,
      mediaDrafts = const <SquareLocalMediaDraft>[],
      contentSections = null;

  /// 校验错误文案；null 表示通过。 / Validation error message; null means passed.
  final String? error;

  /// 供 feed 摘要/搜索的正文纯文本（文章为各文本块拼接）。 / The feed summary/search text is a pure text (the article is concatenated from each text block).
  final String text;

  /// 文章标题；公文和视频为 null。 / Article title; official documents and videos are null.
  final String? title;

  /// media_items 顺序（文章=[首图,...正文媒体]；公文=图集；视频=单视频）。 / media_items order (article=[first picture,...main text media]; official document=collection of pictures; video=single video).
  final List<SquareLocalMediaDraft> mediaDrafts;

  /// 文章正文段落单元；公文和视频为 null。 / Article main paragraph unit; public documents and videos are null.
  final List<Map<String, Object?>>? contentSections;

  bool get isValid => error == null;
}

/// 自动保存草稿用的内容快照（不校验，允许不完整，如文章未选首图）。 / Automatic snapshot of the content used for saving the draft (without verification, allowing incomplete content, such as if the article does not select the first picture).
class ComposeSnapshot {
  const ComposeSnapshot({
    required this.text,
    this.title,
    required this.media,
    this.contentSections,
  });

  final String text;
  final String? title;
  final List<SquareLocalMediaDraft> media;
  final List<Map<String, Object?>>? contentSections;

  bool get isEmpty =>
      text.trim().isEmpty && media.isEmpty && (title?.trim().isEmpty ?? true);
}

/// 子编辑器对外暴露的接口（发布壳按当前类型调用）：发布校验 + 自动保存快照。 / Interfaces exposed to the child editor (published shell calls by current type): published verification + automatic snapshot saving.
abstract class ComposeBodyCollector {
  /// 当前编辑内容能否进入发布动作；必须是无副作用的实时检查，不能抢焦点或弹提示。 / Can the current editing content enter the publishing action; it must be a real-time check without side effects, and cannot grab the focus or pop-up prompts.
  bool get isContentValid;

  ComposePayload collect();
  ComposeSnapshot snapshot();
}
