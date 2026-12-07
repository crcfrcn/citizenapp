// 展示聊天会话及对象资料标题，保留页面生命周期。 / Display the chat session and object information title, and keep the page lifecycle.

part of '../chat.dart';

// 装配完整会话的消息、输入、媒体和录音交互及产品资格动作。 / Assemble the message, input, media and recording interaction and product qualification actions of the complete session.

typedef ChatPickMediaCallback = Future<ChatMediaDraft?> Function();
typedef ChatDeleteConversationCallback = Future<void> Function();

/// 聊天包的完整会话页。 / The full conversation page of the chat package.
///
/// 文本、表情、贴纸、媒体选择、录音、下载、删除和消息渲染均在此收口； / Text, emojis, stickers, media selection, recording, download, deletion and message rendering are all closed here;
/// App只注入产品资料、发送资格与产品专属动作。 / The App only injects product information, sends qualifications and product-specific actions.
class ChatConversationPage extends StatefulWidget {
  const ChatConversationPage({
    super.key,
    required this.runtime,
    required this.conversationId,
    required this.currentUserId,
    required this.accountId,
    required this.peerUserId,
    required this.title,
    this.initialProfile,
    this.initialProfileMedia,
    this.profileApi,
    this.profileCache,
    this.profileMediaCache,
    this.sessionProvider,
    this.isGroup = false,
    this.pickMedia,
    this.onDeleteConversation,
  });

  /// 页面直接持有唯一 ChatRuntime；App不得再拼装发送、补拉、ACK 或实时连接回调。 / The page directly holds the unique ChatRuntime; the App is no longer allowed to assemble and send, make-up, ACK or real-time connection callback.
  final ChatRuntime runtime;
  final String conversationId;
  final String currentUserId;
  final String accountId;
  final String peerUserId;
  final String title;
  final bool isGroup;
  final CitizenProfile? initialProfile;
  final CitizenProfileMediaSnapshot? initialProfileMedia;
  final CitizenProfileApi? profileApi;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquareSessionProvider? sessionProvider;
  final ChatPickMediaCallback? pickMedia;
  final ChatDeleteConversationCallback? onDeleteConversation;

  @override
  State<ChatConversationPage> createState() => _ChatConversationPageState();
}

class _ChatConversationPageState extends State<ChatConversationPage> {
  Widget? _actionIcon(
    BuildContext context,
    ChatComposerAction action,
    Color color,
    double size,
  ) {
    if (action != ChatComposerAction.transfer) {
      return null;
    }
    return Image.asset(
      'packages/citizen_assets/logo/mark256.png',
      key: const ValueKey('chat-action-transfer-gmb-mark'),
      width: size,
      height: size,
      color: color,
      colorBlendMode: BlendMode.srcIn,
      filterQuality: FilterQuality.high,
    );
  }

  late final ChatConversationController _conversationController;
  late final VoiceRecorder _voiceRecorder;
  late final MediaCompressor _mediaCompressor;
  final MediaPicker _mediaPicker = MediaPicker();
  final MediaProbe _mediaProbe = MediaProbe();
  final TextEditingController _composerController = TextEditingController();
  final FocusNode _composerFocusNode = FocusNode();
  ChatComposerPanel _openPanel = ChatComposerPanel.none;
  ChatExpressionTab _expressionTab = ChatExpressionTab.emoji;
  ChatInputMode _inputMode = ChatInputMode.keyboard;
  VoiceRecordingState _voiceState = VoiceRecordingState.idle;
  Future<void>? _voiceStartInFlight;
  bool _deleting = false;
  bool _blocking = false;
  late final bool Function() _attachmentContextCurrent;

  /// 头像只消费现有资料入口；FutureBuilder隔离迟到结果，公开缓存事件负责刷新。 / The avatar only consumes the existing data entrance; FutureBuilder quarantines the late results, and the public cache event is responsible for refreshing.
  Widget _buildAvatar(BuildContext context, String sender) {
    final initial =
        sender == widget.peerUserId &&
            widget.initialProfile?.cidNumber == sender
        ? widget.initialProfile
        : null;
    final initialMedia = initial == null
        ? const CitizenProfileMediaSnapshot()
        : widget.initialProfileMedia ?? const CitizenProfileMediaSnapshot();
    return ValueListenableBuilder<CitizenProfileRevisionEvent?>(
      key: ValueKey((
        'chat-message-avatar',
        widget.currentUserId,
        widget.accountId,
        widget.conversationId,
        sender,
      )),
      valueListenable: CitizenProfileCache.revision,
      builder: (context, _, _) => FutureBuilder(
        future: _readAvatar(sender),
        initialData: (profile: initial, media: initialMedia),
        builder: (context, snapshot) {
          final profile = snapshot.data?.profile;
          return ProfileAvatar(
            seed: sender,
            size: AppLayout.scaled(context, 32),
            imagePath: snapshot.data?.media.avatarPath,
            userImageSet: profile == null
                ? true
                : profile.avatarKey?.trim().isNotEmpty == true,
            cidLevel: profile?.cidLevel,
            memberLevel: profile?.memberLevel,
            membergateActive: profile?.membergateActive ?? false,
            showBadge: profile != null,
          );
        },
      ),
    );
  }

  Future<({CitizenProfile? profile, CitizenProfileMediaSnapshot media})>
  _readAvatar(String sender) async {
    final profiles = widget.profileCache ?? const CitizenProfileCache();
    final mediaCache = widget.profileMediaCache ?? CitizenProfileMediaCache();
    final userContext = context.read<CurrentUserContext?>();
    final sessions =
        widget.sessionProvider ?? context.read<SquareSessionProvider?>();
    final origin = (
      widget.currentUserId,
      widget.accountId,
      widget.conversationId,
      widget.runtime,
    );
    bool current() =>
        mounted &&
        origin ==
            (
              widget.currentUserId,
              widget.accountId,
              widget.conversationId,
              widget.runtime,
            );
    CitizenProfile? profile =
        sender == widget.peerUserId &&
            widget.initialProfile?.cidNumber == sender
        ? widget.initialProfile
        : null;
    var media = profile == null
        ? const CitizenProfileMediaSnapshot()
        : widget.initialProfileMedia ?? const CitizenProfileMediaSnapshot();
    try {
      final cached = await profiles.read(sender);
      if (cached?.cidNumber == sender &&
          cached!.profileAt >= (profile?.profileAt ?? -1)) {
        profile = cached;
      }
      if (profile != null) media = await mediaCache.read(profile);
      if (!current()) {
        return (profile: null, media: const CitizenProfileMediaSnapshot());
      }
      if (profile == null ||
          profile.avatarKey?.trim().isNotEmpty == true &&
              (media.avatarPath == null ||
                  !File(media.avatarPath!).existsSync())) {
        final user = await userContext?.resolve();
        final binding = user?.binding;
        if (current() &&
            binding != null &&
            sessions != null &&
            binding.cidNumber == widget.currentUserId &&
            binding.accountId == widget.accountId) {
          final result = await (widget.profileApi ?? CitizenProfileApi())
              .refreshOnEntry(
                sender,
                binding: binding,
                sessions: sessions,
                cache: profiles,
                mediaCache: mediaCache,
                isCurrentIdentity: current,
              );
          if (current() && result?.profile.profile.cidNumber == sender) {
            profile = result!.profile.profile;
            media = await mediaCache.read(profile);
          }
        }
      }
    } on Object {
      // 缺失或读取失败保持本地头像/中性占位，不增加界面提示。 / Missing or failed to read, keep the local avatar/neutral placeholder, and do not add interface prompts.
    }
    return (profile: profile, media: media);
  }

  @override
  void initState() {
    super.initState();
    final origin = (
      widget.currentUserId,
      widget.accountId,
      widget.conversationId,
      widget.runtime,
    );
    _attachmentContextCurrent = () =>
        mounted &&
        origin ==
            (
              widget.currentUserId,
              widget.accountId,
              widget.conversationId,
              widget.runtime,
            );
    _voiceRecorder = VoiceRecorder(onMaximumReached: _sendVoiceResult);
    _voiceRecorder.state.addListener(_onVoiceStateChanged);
    _mediaCompressor = MediaCompressor(
      limitForKind: widget.runtime.mediaLimits.limitForKind,
    );
    _conversationController = ChatConversationController(
      conversationId: widget.conversationId,
      currentUserId: widget.currentUserId,
      loadSnapshot: () async {
        final batch = await widget.runtime.store.readMessagesForDisplay(
          ownerUserId: widget.currentUserId,
          currentAccountId: widget.accountId,
          conversationId: widget.conversationId,
        );
        return (
          messages: batch.messages,
          integrityFailureCount: batch.integrityFailureCount,
        );
      },
      onSendText: (text) async {
        if (widget.isGroup) {
          await widget.runtime.sendGroupText(
            groupId: widget.conversationId,
            text: text,
          );
        } else {
          await widget.runtime.sendText(
            peerUserId: widget.peerUserId,
            conversationId: widget.conversationId,
            text: text,
          );
        }
      },
      onSendMedia: (media, {onLocalCommitted}) async {
        if (widget.isGroup) {
          await widget.runtime.sendGroupAttachment(
            groupId: widget.conversationId,
            media: media,
            onLocalCommitted: onLocalCommitted,
          );
        } else {
          await widget.runtime.sendMedia(
            peerUserId: widget.peerUserId,
            conversationId: widget.conversationId,
            media: media,
            onLocalCommitted: onLocalCommitted,
          );
        }
      },
      onSendSticker: (packId, stickerId) async {
        if (widget.isGroup) {
          await widget.runtime.sendGroupSticker(
            groupId: widget.conversationId,
            packId: packId,
            stickerId: stickerId,
          );
        } else {
          await widget.runtime.sendSticker(
            peerUserId: widget.peerUserId,
            conversationId: widget.conversationId,
            packId: packId,
            stickerId: stickerId,
          );
        }
      },
      onSync: () => widget.runtime.retryOutgoing(
        conversationId: widget.conversationId,
        recipientUserId: widget.isGroup ? null : widget.peerUserId,
      ),
      onStartRealtime: ({required onNotice, onConnectionChanged}) =>
          widget.runtime.startRealtimeSync(
            onNotice: onNotice,
            onConnectionChanged: onConnectionChanged,
          ),
      onDownloadAttachment: (controlPlaintext) =>
          widget.runtime.downloadAttachment(
            conversationId: widget.conversationId,
            controlPlaintext: controlPlaintext,
          ),
      onResolveMediaPaths: (contents) => widget.runtime.resolveCachedMediaPaths(
        conversationId: widget.conversationId,
        contents: contents,
      ),
      onMarkRead: (readThroughMillis) => widget.runtime.markConversationRead(
        conversationId: widget.conversationId,
        readThroughMillis: readThroughMillis,
      ),
      isVisible: () => mounted && (ModalRoute.of(context)?.isCurrent ?? false),
      onPause: _cancelVoiceRecording,
      mediaLimits: widget.runtime.mediaLimits,
    );
    _conversationController.addListener(_refresh);
    _conversationController.start();
  }

  void _recordFailure(Object error) {
    if (mounted) {
      debugPrint(
        '[ChatTrace] direction=ui stage=conversation code=${chatDiagnosticCode(error)}',
      );
    }
  }

  void _refresh() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onVoiceStateChanged() {
    if (mounted) {
      setState(() => _voiceState = _voiceRecorder.state.value);
    }
  }

  @override
  void dispose() {
    _conversationController.removeListener(_refresh);
    _conversationController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    _voiceRecorder.state.removeListener(_onVoiceStateChanged);
    unawaited(_voiceRecorder.dispose());
    super.dispose();
  }

  Future<void> _sendText(String text) async {
    await _conversationController.sendText(text);
  }

  Future<void> _sendSticker(String packId, String stickerId) async {
    await _conversationController.sendSticker(packId, stickerId);
  }

  Future<bool> _prepareAttachment() async {
    if (!_attachmentContextCurrent()) {
      return false;
    }
    await widget.runtime.prepareAttachmentForUser(
      userId: widget.currentUserId,
      accountId: widget.accountId,
    );
    // 整个附件动作归本页初始会话；选取/录音期间换账户也不能交给新会话。 / The entire attachment action belongs to the initial session of this page; changing the account during the selection/recording period cannot be handed over to the new session.
    return _attachmentContextCurrent();
  }

  Future<void> _sendMediaDrafts(Iterable<ChatMediaDraft> drafts) async {
    if (_conversationController.attachmentBusy) {
      return;
    }
    if (!await _prepareAttachment() || _conversationController.attachmentBusy) {
      return;
    }
    final prepared = drafts.toList(growable: false);
    for (final draft in prepared) {
      if (widget.runtime.mediaLimits.exceedsForKind(
        draft.kind,
        draft.byteSize,
      )) {
        return;
      }
      final durationMs = draft.durationMs;
      if (durationMs != null &&
          durationMs > chatMessageMaximumDuration.inMilliseconds) {
        return;
      }
    }
    await _conversationController.sendMediaDrafts(prepared);
  }

  Future<void> _pickGallery() async {
    if (widget.pickMedia != null) {
      final draft = await widget.pickMedia!.call();
      if (draft != null) {
        await _sendMediaDrafts([draft]);
      }
      return;
    }
    final picked = await _mediaPicker.gallery(context);
    if (picked.isEmpty) {
      return;
    }
    final drafts = <ChatMediaDraft>[];
    for (final item in picked) {
      drafts.add(await _buildMediaDraft(item));
    }
    await _sendMediaDrafts(drafts);
  }

  Future<void> _capture() async {
    final picked = await openChatCameraCapture(context);
    if (picked == null || !mounted) {
      return;
    }
    ChatMediaDraft? draft;
    try {
      draft = await _buildMediaDraft(picked);
      await _sendMediaDrafts([draft]);
    } finally {
      final paths = <String>{picked.path, if (draft != null) draft.sourcePath};
      for (final path in paths) {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
        }
      }
    }
  }

  Future<void> _pickFile() async {
    final file = await const ChatAttachmentPlatform().pickFile(
      maxBytes: widget.runtime.mediaLimits.limitForKind(ChatMessageKind.file),
    );
    if (file == null) {
      return;
    }
    ChatMediaDraft? draft;
    try {
      final mime = file.mime == 'application/octet-stream'
          ? mimeFromFileName(file.fileName)
          : file.mime;
      draft = await _buildMediaDraft(
        PickedMediaFile(
          path: file.path,
          fileName: file.fileName,
          mime: mime,
          kind: mediaKindFromMime(mime),
        ),
      );
      await _sendMediaDrafts([draft]);
    } finally {
      final paths = <String>{file.path, if (draft != null) draft.sourcePath};
      for (final path in paths) {
        final temporary = File(path);
        if (await temporary.exists()) {
          await temporary.delete();
        }
      }
    }
  }

  Future<ChatMediaDraft> _buildMediaDraft(PickedMediaFile picked) async {
    if (!await _prepareAttachment()) {
      throw StateError('聊天会话已变化');
    }
    final path = await _mediaCompressor.ensureWithinLimit(
      path: picked.path,
      kind: picked.kind,
    );
    final probe = await _mediaProbe.probe(path: path, kind: picked.kind);
    final durationMs = probe.durationMs;
    if (durationMs != null &&
        durationMs > chatMessageMaximumDuration.inMilliseconds) {
      throw ChatMediaTooLongException(
        kind: picked.kind,
        durationMs: durationMs,
      );
    }
    return ChatMediaDraft(
      kind: picked.kind,
      fileName: picked.fileName,
      contentType: picked.mime,
      sourcePath: path,
      byteSize: await File(path).length(),
      width: probe.width,
      height: probe.height,
      durationMs: durationMs,
      blurhash: probe.blurhash,
    );
  }

  Future<void> _handleAction(ChatComposerAction action) async {
    if (action == ChatComposerAction.transfer) {
      setState(() => _openPanel = ChatComposerPanel.none);
      _composerFocusNode.unfocus();
    } else {
      _togglePanel(ChatComposerPanel.none);
    }
    try {
      if ((action == ChatComposerAction.gallery ||
              action == ChatComposerAction.capture ||
              action == ChatComposerAction.file) &&
          !await _prepareAttachment()) {
        return;
      }
      if (!mounted) {
        return;
      }
      switch (action) {
        case ChatComposerAction.gallery:
          await _pickGallery();
        case ChatComposerAction.capture:
          await _capture();
        case ChatComposerAction.file:
          await _pickFile();
        case ChatComposerAction.transfer:
          if (!widget.isGroup) {
            final runtime = widget.runtime;
            final sender = widget.currentUserId;
            final peer = widget.peerUserId;
            final conversationId = widget.conversationId;
            await showOnchainTransferDialog(
              context,
              accountId: widget.accountId,
              chatParties: (payerCid: sender, recipientCid: peer),
              onTransferRecorded: (transfer) async {
                await runtime.sendTransfer(
                  senderUserId: sender,
                  peerUserId: peer,
                  conversationId: conversationId,
                  transfer: transfer,
                );
                if (mounted && widget.conversationId == conversationId) {
                  await _conversationController.reloadMessages();
                }
              },
            );
          }
        case ChatComposerAction.location:
          final action = null;
          if (action != null) {
            await action(context, widget.peerUserId);
          }
        case ChatComposerAction.voiceCall:
        case ChatComposerAction.videoCall:
          return;
      }
    } on ChatMediaTooLargeException catch (error) {
      _recordFailure(error);
    } on ChatMediaTooLongException catch (error) {
      _recordFailure(error);
    } catch (error) {
      _recordFailure(error);
    }
  }

  void _togglePanel(ChatComposerPanel panel) {
    final close = _openPanel == panel;
    setState(() {
      _openPanel = close ? ChatComposerPanel.none : panel;
    });
    if (_openPanel == ChatComposerPanel.none) {
      _requestKeyboard();
    } else {
      _composerFocusNode.unfocus();
    }
  }

  void _handleTextInputTap() {
    if (_openPanel == ChatComposerPanel.none) {
      return;
    }
    setState(() => _openPanel = ChatComposerPanel.none);
    _requestKeyboard();
  }

  void _requestKeyboard() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _inputMode == ChatInputMode.keyboard) {
        _composerFocusNode.requestFocus();
      }
    });
  }

  void _toggleInputMode() {
    unawaited(_cancelVoiceRecording());
    setState(() {
      _inputMode = _inputMode == ChatInputMode.keyboard
          ? ChatInputMode.voice
          : ChatInputMode.keyboard;
      _openPanel = ChatComposerPanel.none;
    });
    if (_inputMode == ChatInputMode.voice) {
      _composerFocusNode.unfocus();
    } else {
      _composerFocusNode.requestFocus();
    }
  }

  Future<void> _startVoiceRecording() async {
    if (_voiceStartInFlight != null || _voiceState.recording) {
      return;
    }
    late final Future<void> pending;
    pending = () async {
      if (await _prepareAttachment()) {
        await _voiceRecorder.start();
      }
    }();
    _voiceStartInFlight = pending;
    try {
      await pending;
    } catch (error) {
      _recordFailure(error);
    } finally {
      if (identical(_voiceStartInFlight, pending)) {
        _voiceStartInFlight = null;
      }
    }
  }

  Future<void> _finishVoiceRecording(bool cancel) async {
    try {
      final starting = _voiceStartInFlight;
      if (starting != null) {
        await starting;
      }
      final result = await _voiceRecorder.stop(cancel: cancel);
      if (result == null) {
        return;
      }
      if (result.duration < const Duration(milliseconds: 800)) {
        await File(result.path).delete();
        return;
      }
      await _sendVoiceResult(result);
    } catch (error) {
      _recordFailure(error);
    }
  }

  Future<void> _cancelVoiceRecording() async {
    try {
      final starting = _voiceStartInFlight;
      if (starting != null) {
        await starting;
      }
      await _voiceRecorder.cancel();
    } catch (_) {
      // 页面退出时只收口录音资源，不向已销毁页面写入异步错误。 / When the page exits, only the recording resources are collected, and the asynchronous error is not written to the destroyed page.
    }
  }

  Future<void> _sendVoiceResult(VoiceRecordingResult result) async {
    final file = File(result.path);
    try {
      if (!await _prepareAttachment()) {
        return;
      }
      await _sendMediaDrafts([
        ChatMediaDraft(
          kind: ChatMessageKind.audio,
          fileName: result.path.split(Platform.pathSeparator).last,
          contentType: 'audio/mp4',
          sourcePath: result.path,
          byteSize: await file.length(),
          durationMs: result.duration.inMilliseconds.clamp(
            1,
            chatMessageMaximumDuration.inMilliseconds,
          ),
        ),
      ]);
    } finally {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<void> _downloadMedia(String controlPlaintext) async {
    await _conversationController.downloadAttachment(controlPlaintext);
  }

  Future<void> _blockPeer() async {
    final api = context.read<SquareApiClient?>();
    final sessions =
        widget.sessionProvider ?? context.read<SquareSessionProvider?>();
    if (_blocking || widget.isGroup || api == null || sessions == null) return;
    setState(() => _blocking = true);
    try {
      final session = await sessions.ensureContactSession();
      if (session == null ||
          session.cidNumber != widget.currentUserId ||
          session.accountId != widget.accountId) {
        throw StateError('没有当前身份会话');
      }
      if (!mounted) return;
      await api.setBlocked(session, widget.peerUserId, true);
      if (mounted) Navigator.of(context).pop();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).uiFailedToBlockUser)),
        );
      }
    } finally {
      if (mounted) setState(() => _blocking = false);
    }
  }

  Future<void> _deleteConversation() async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(Language.of(context).uiDeleteChatHistory),
            content: Text(Language.of(context).uiAreYouSureYou449),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(
                  MaterialLocalizations.of(context).deleteButtonTooltip,
                ),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) {
      return;
    }
    final deleter = widget.onDeleteConversation;
    if (deleter == null) {
      return;
    }
    setState(() => _deleting = true);
    _conversationController.pause();
    final deletion = deleter();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      unawaited(deletion.catchError((Object _) {}));
      return;
    }
    await deletion;
    await _conversationController.chatController.setMessages(
      const [],
      animated: false,
    );
    if (mounted) {
      setState(() => _deleting = false);
    }
  }

  Widget _buildComposer(BuildContext context) {
    final panel = switch (_openPanel) {
      ChatComposerPanel.none => null,
      ChatComposerPanel.expression => ChatExpressionPanel(
        controller: _composerController,
        selectedTab: _expressionTab,
        onTabChanged: (tab) => setState(() => _expressionTab = tab),
        onStickerPick: (packId, stickerId) =>
            unawaited(_sendSticker(packId, stickerId)),
        onSendText: (text) => unawaited(_sendText(text)),
      ),
      ChatComposerPanel.actions => ComposerActionPanel(
        isGroup: widget.isGroup,
        callsEnabled: false,
        onAction: (action) => unawaited(_handleAction(action)),
        iconBuilder: _actionIcon,
      ),
    };
    return ComposerBar(
      controller: _composerController,
      focusNode: _composerFocusNode,
      inputMode: _inputMode,
      expressionOpen: _openPanel == ChatComposerPanel.expression,
      actionsOpen: _openPanel == ChatComposerPanel.actions,
      recording: _voiceState.recording,
      recordingDuration: _voiceState.duration,
      onToggleInputMode: _toggleInputMode,
      onToggleExpression: () => _togglePanel(ChatComposerPanel.expression),
      onToggleActions: () => _togglePanel(ChatComposerPanel.actions),
      onTextInputTap: _handleTextInputTap,
      onSendText: (text) => unawaited(_sendText(text)),
      onVoicePressStart: () => unawaited(_startVoiceRecording()),
      onVoicePressEnd: (cancel) => unawaited(_finishVoiceRecording(cancel)),
      panel: panel,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        backgroundColor: AppTheme.surfaceCard,
        foregroundColor: AppTheme.textPrimary,
        elevation: 0,
        titleSpacing: 0,
        title: _CitizenChatHeader(
          peerUserId: widget.peerUserId,
          title: widget.title,
          isGroup: widget.isGroup,
          initialProfile: widget.initialProfile,
          initialProfileMedia: widget.initialProfileMedia,
          profileApi: widget.profileApi,
          profileCache: widget.profileCache,
          profileMediaCache: widget.profileMediaCache,
          sessionProvider: widget.sessionProvider,
        ),
        actions: [
          PopupMenuButton<_ChatMenuAction>(
            tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
            icon: const Icon(Icons.more_vert_rounded),
            enabled: !_deleting && !_blocking,
            onSelected: (action) => unawaited(
              action == _ChatMenuAction.blockUser
                  ? _blockPeer()
                  : _deleteConversation(),
            ),
            itemBuilder: (_) => [
              if (!widget.isGroup && context.read<SquareApiClient?>() != null)
                PopupMenuItem(
                  value: _ChatMenuAction.blockUser,
                  child: Row(
                    children: [
                      Icon(Icons.block_outlined, size: 18),
                      SizedBox(width: 10),
                      Text(Language.of(context).uiBlockUsers),
                    ],
                  ),
                ),
              PopupMenuItem(
                value: _ChatMenuAction.deleteConversation,
                child: Row(
                  children: [
                    Icon(Icons.delete_outline_rounded, size: 18),
                    SizedBox(width: 10),
                    Text(Language.of(context).uiDeleteChatHistory),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: ChatMessageListView(
        avatarBuilder: _buildAvatar,
        currentUserId: widget.currentUserId,
        chatController: _conversationController.chatController,
        onMessageSend: _sendText,
        resolveUser: (id) => Future.value(
          User(
            id: id,
            name: id == widget.currentUserId
                ? '我'
                : ProfilePresentation.forIdentityKey(id).resolveDisplayName(
                    publicName: !widget.isGroup && id == widget.peerUserId
                        ? widget.title
                        : null,
                  ),
          ),
        ),
        composerBuilder: _buildComposer,
        onDownloadAttachment: _downloadMedia,
        onMessagesChanged: _conversationController.reloadMessages,
        isGroup: widget.isGroup,
        groupSenderBuilder: widget.isGroup
            ? (context, userId) => Username(
                userId: userId,
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 11),
                  color: AppTheme.textSecondary,
                ),
              )
            : null,
      ),
    );
  }
}

enum _ChatMenuAction { blockUser, deleteConversation }

// 读取并展示聊天对象产品资料，连接统一主页入口。 / Read and display the product information of the chat object, and connect to the unified homepage entrance.

/// 公民资料标题只负责产品资料读取和主页入口，不持有消息运行逻辑。 / The title of citizen information is only responsible for product information reading and homepage entrance, and does not hold the message operation logic.
class _CitizenChatHeader extends StatefulWidget {
  const _CitizenChatHeader({
    required this.peerUserId,
    required this.title,
    required this.isGroup,
    this.initialProfile,
    this.initialProfileMedia,
    this.profileApi,
    this.profileCache,
    this.profileMediaCache,
    this.sessionProvider,
  });

  final String peerUserId;
  final String title;
  final bool isGroup;
  final CitizenProfile? initialProfile;
  final CitizenProfileMediaSnapshot? initialProfileMedia;
  final CitizenProfileApi? profileApi;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquareSessionProvider? sessionProvider;

  @override
  State<_CitizenChatHeader> createState() => _CitizenChatHeaderState();
}

class _CitizenChatHeaderState extends State<_CitizenChatHeader> {
  late final CitizenProfileApi _profileApi =
      widget.profileApi ?? CitizenProfileApi();
  late final CitizenProfileCache _profileCache =
      widget.profileCache ?? const CitizenProfileCache();
  late final CitizenProfileMediaCache _profileMediaCache =
      widget.profileMediaCache ?? CitizenProfileMediaCache();
  late final SquareSessionProvider? _sessionProvider;
  CitizenProfile? _profile;
  CitizenProfileMediaSnapshot _media = const CitizenProfileMediaSnapshot();
  bool _resolved = false;
  bool _dependenciesReady = false;

  @override
  void initState() {
    super.initState();
    _profile = widget.initialProfile?.cidNumber == widget.peerUserId
        ? widget.initialProfile
        : null;
    _media = _profile == null
        ? const CitizenProfileMediaSnapshot()
        : (widget.initialProfileMedia ?? const CitizenProfileMediaSnapshot());
    _resolved = _profile != null;
    CitizenProfileCache.revision.addListener(_onRevision);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider?>();
    _dependenciesReady = true;
    if (!widget.isGroup) unawaited(_readCache());
  }

  @override
  void dispose() {
    CitizenProfileCache.revision.removeListener(_onRevision);
    super.dispose();
  }

  void _onRevision() {
    final event = CitizenProfileCache.revision.value;
    if (event?.cidNumber == widget.peerUserId) unawaited(_readCache());
  }

  int _cacheGeneration = 0;
  @override
  void didUpdateWidget(covariant _CitizenChatHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerUserId != widget.peerUserId ||
        oldWidget.isGroup != widget.isGroup ||
        oldWidget.initialProfile != widget.initialProfile ||
        oldWidget.initialProfileMedia != widget.initialProfileMedia ||
        oldWidget.profileCache != widget.profileCache ||
        oldWidget.profileMediaCache != widget.profileMediaCache) {
      _cacheGeneration++;
      _profile = widget.initialProfile?.cidNumber == widget.peerUserId
          ? widget.initialProfile
          : null;
      _media = _profile == null
          ? const CitizenProfileMediaSnapshot()
          : (widget.initialProfileMedia ?? const CitizenProfileMediaSnapshot());
      _resolved = _profile != null;
      if (!widget.isGroup) unawaited(_readCache());
    }
  }

  Future<void> _readCache() async {
    final generation = ++_cacheGeneration, peer = widget.peerUserId;
    final profiles = widget.profileCache ?? _profileCache;
    final mediaCache = widget.profileMediaCache ?? _profileMediaCache;
    bool current() =>
        mounted && generation == _cacheGeneration && peer == widget.peerUserId;
    try {
      final profile = await profiles.read(peer);
      if (profile == null || profile.cidNumber != peer || !current()) return;
      final media = await mediaCache.read(profile);
      if (!current()) return;
      if (_profile != null && _profile!.profileAt > profile.profileAt) return;
      setState(() {
        _profile = profile;
        _media = media;
        _resolved = true;
      });
    } on Object {
      /* 资料缓存失败不影响本机历史，继续使用已知资料或中性占位。 / Data cache failure does not affect the local history. Continue to use known data or neutral placeore. */
    }
  }

  Future<void> _openProfile() async {
    if (widget.isGroup || !mounted) return;
    await UserProfilePage.open(
      context,
      UserProfilePage(
        cidNumber: widget.peerUserId,
        isSelf: false,
        initialProfile: _profile,
        initialProfileMedia: _media,
        api: widget.profileApi ?? _profileApi,
        cache: widget.profileCache ?? _profileCache,
        mediaCache: widget.profileMediaCache ?? _profileMediaCache,
        sessionProvider: widget.sessionProvider ?? _sessionProvider,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isGroup) {
      return Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final name = ProfilePresentation.forIdentityKey(
      widget.peerUserId,
    ).resolveDisplayName(publicName: _profile?.displayName ?? widget.title);
    return InkWell(
      key: const ValueKey('chat-peer-profile-entry'),
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
      onTap: _openProfile,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ProfileAvatar(
            seed: widget.peerUserId,
            size: AppLayout.scaled(context, 36),
            imagePath: _media.avatarPath,
            userImageSet: _resolved
                ? _profile?.avatarKey?.trim().isNotEmpty == true
                : true,
            cidLevel: _profile?.cidLevel,
            memberLevel: _profile?.memberLevel,
            membergateActive: _profile?.membergateActive ?? false,
            showBadge: _resolved,
          ),
          SizedBox(width: AppLayout.scaled(context, 9)),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 17),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  Language.of(context).uiIdentityCidNumber(
                    (formatIdentityCidText(widget.peerUserId)).toString(),
                  ),
                  style: TextStyle(
                    fontSize: AppLayout.scaled(context, 12),
                    color: AppTheme.textSecondary,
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
