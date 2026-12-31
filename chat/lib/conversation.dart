part of 'chat.dart';

// 展示聊天会话及对象资料标题，保留页面生命周期。 / Display the chat session and object information title, and keep the page lifecycle.

// 装配完整会话的消息、输入、媒体和录音交互及产品资格动作。 / Assemble the message, input, media and recording interaction and product qualification actions of the complete session.

typedef ChatPickMediaCallback = Future<ChatMediaDraft?> Function();
typedef ChatDeleteConversationCallback = Future<void> Function();
typedef _OwnAvatarBadge = ({
  String? cidLevel,
  SquareMembershipState? membership,
});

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
    this.contactRemark,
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
  final String? contactRemark;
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
  (CurrentUserContext?, String, String, int?, int)? _ownBadgeKey;
  Future<_OwnAvatarBadge?>? _ownBadgeRead;

  /// 本人消息的徽章只读钱包和本机展示快照，头像文件缺失也能显示徽章。
  Widget _buildAvatar(BuildContext context, String sender) {
    final isOwn = sender == widget.currentUserId;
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
          const overflow = ProfileAvatar.compactBadgeOverflow;
          Widget avatar(_OwnAvatarBadge? ownBadge) {
            final membership = ownBadge?.membership;
            final active = membership?.displayActive;
            // 为右下角留出绘制空间，避免消息行的尺寸动画把徽章裁掉。
            return Padding(
              padding: const EdgeInsets.only(right: overflow, bottom: overflow),
              child: ProfileAvatar(
                seed: sender,
                memberUser: isOwn ? null : profile?.userIdentity,
                memberAccountId: isOwn ? widget.accountId : null,
                resolveMemberUser: !isOwn,
                size: AppLayout.scaled(context, ChatMessageListView.avatarSize),
                imagePath: snapshot.data?.media.avatarPath,
                userImageSet: profile == null
                    ? true
                    : profile.avatarKey?.trim().isNotEmpty == true,
                cidLevel: isOwn ? ownBadge?.cidLevel : profile?.cidLevel,
                memberLevel: isOwn
                    ? membership?.memberLevel
                    : profile?.memberLevel,
                membergateActive: isOwn
                    ? active == true
                    : profile?.membergateActive ?? false,
                membershipKnown: isOwn && active != null,
                showBadge: isOwn ? ownBadge != null : profile != null,
                watchChain: !isOwn,
                badgeOverflow: overflow,
              ),
            );
          }

          if (!isOwn) return avatar(null);
          final users = context.read<CurrentUserContext?>();
          final accountRevision =
              context.read<AccountSecurityService?>()?.revision;
          return ListenableBuilder(
            listenable: Listenable.merge([
              accountRevision,
              IdentityBadgeSnapshotStore.revision,
            ]),
            builder: (context, _) {
              final accountId = widget.accountId;
              final key = (
                users,
                sender,
                accountId,
                accountRevision?.value,
                IdentityBadgeSnapshotStore.revision.value,
              );
              // 同一会话的本人消息共用一次读取，换钱包时丢弃旧结果。
              if (key != _ownBadgeKey) {
                _ownBadgeKey = key;
                _ownBadgeRead = _readOwnBadge(users, sender, accountId);
              }
              return FutureBuilder(
                key: ValueKey(key),
                future: _ownBadgeRead,
                builder: (context, saved) => avatar(saved.data),
              );
            },
          );
        },
      ),
    );
  }

  Future<_OwnAvatarBadge?> _readOwnBadge(
    CurrentUserContext? users,
    String sender,
    String accountId,
  ) async {
    try {
      final badges =
          context.read<IdentityBadgeSnapshotStore?>() ??
          IdentityBadgeSnapshotStore();
      final current = await users?.resolve();
      final binding = current?.binding;
      final user = binding?.userIdentity;
      if (current?.accountId != accountId ||
          binding?.accountId != accountId ||
          user == null ||
          !user.isValid ||
          user.cidNumber != sender) {
        return null;
      }
      final membership = await SubscriptionService().readDisplay(
        user,
        accountId,
      );
      IdentityBadgeSnapshot? identity;
      try {
        identity = await badges.readForAccountId(accountId);
      } on Object {
        // 身份快照不可读时，徽章仍可使用已确认的 CID 和会员快照。
      }
      return (
        cidLevel: identity != null &&
                identity.verified &&
                identity.identity?.cidNumber == user.cidNumber
            ? identity.cidLevel
            : null,
        membership: membership,
      );
    } on Object {
      return null;
    }
  }

  Future<({CitizenProfile? profile, CitizenProfileMediaSnapshot media})>
  _readAvatar(String sender) async {
    final profiles = widget.profileCache ?? const CitizenProfileCache();
    final mediaCache = widget.profileMediaCache ?? CitizenProfileMediaCache();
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
    final isOwn = sender == widget.currentUserId;
    final userContext = isOwn ? null : context.read<CurrentUserContext?>();
    final sessions = isOwn
        ? null
        : widget.sessionProvider ?? context.read<SquareSessionProvider?>();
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
      if (isOwn) return (profile: profile, media: media);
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
            onConnectionChanged: (ready) async {
              await onConnectionChanged?.call(ready);
              if (ready && mounted && !widget.isGroup &&
                  ModalRoute.of(context)?.isCurrent == true) {
                unawaited(widget.runtime.precheckDirectDevices(
                  accountId: widget.accountId,
                  conversationId: widget.conversationId,
                  peer: widget.peerUserId,
                ));
              }
            },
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

  Future<void> _voiceFileAction(
    String messageId,
    String control,
    bool outgoing,
  ) async {
    final label = outgoing ? '导出原语音' : '从本机文件恢复';
    final selected = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListTile(
          title: Text(label),
          onTap: () => Navigator.pop(sheet, true),
        ),
      ),
    );
    if (selected != true || !mounted) return;
    var feedback = outgoing ? '原语音已导出' : '原语音已恢复';
    File? selectedCopy;
    try {
      if (outgoing) {
        final saved = await widget.runtime.exportVoiceAttachment(
          conversationId: widget.conversationId,
          messageId: messageId,
          controlPlaintext: control,
        );
        if (!saved) return;
      } else {
        final voice = ChatPayloadCodec.decode(control);
        final picked = await const ChatAttachmentPlatform().pickFile(
          maxBytes: voice.byteSize!,
        );
        if (picked == null) return;
        selectedCopy = File(picked.path);
        if (!mounted) return;
        final restored = await widget.runtime.restoreVoiceAttachment(
          conversationId: widget.conversationId,
          messageId: messageId,
          controlPlaintext: control,
          source: selectedCopy,
        );
        if (mounted) {
          await _conversationController._applyAttachmentPath(
            restored,
            control,
            messageId: messageId,
          );
        }
      }
    } catch (error) {
      _recordFailure(error);
      feedback = chatDiagnosticCode(error) == 'attachment_voice_copy_mismatch'
          ? '所选文件与原语音不一致'
          : '$label失败';
    } finally {
      if (selectedCopy != null) {
        await AttachmentVault.releasePlain(selectedCopy);
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(feedback)));
    }
  }

  Future<void> _pickFile() async {
    if (!_attachmentContextCurrent()) return;
    final file = await widget.runtime.pickAttachmentForUser(
      userId: widget.currentUserId,
      accountId: widget.accountId,
      isCurrent: _attachmentContextCurrent,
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
              action == ChatComposerAction.capture) &&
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
      if (mounted && action == ChatComposerAction.file) {
        final feedback = switch (error) {
          SquareApiException(errorCode: 'attachment_membergate_required') =>
            '发送附件需要会员',
          SquareApiException(errorCode: 'attachment_file_limit_unavailable') =>
            '附件规则暂不可用',
          ChatFilePickerException() => '无法打开文件选择器',
          _ => '暂无法发送附件',
        };
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(feedback)),
        );
      }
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
          contactRemark: widget.contactRemark,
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
            onSelected: (action) {
              switch (action) {
                case _ChatMenuAction.blockUser:
                  unawaited(_blockPeer());
                case _ChatMenuAction.deleteConversation:
                  unawaited(_deleteConversation());
              }
            },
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
        onDownloadAttachment: _conversationController.downloadAttachment,
        onMessagesChanged: _conversationController.reloadMessages,
        onVoiceFileAction: _voiceFileAction,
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
    this.contactRemark,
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
  final String? contactRemark;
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
  UserContact? _contact;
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
    if (!widget.isGroup) {
      unawaited(_readCache());
      unawaited(_readRemark());
    }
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
        oldWidget.contactRemark != widget.contactRemark ||
        oldWidget.isGroup != widget.isGroup) {
      _contact = null;
      if (!widget.isGroup) unawaited(_readRemark());
    }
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

  Future<void> _readRemark() async {
    if (widget.contactRemark != null) return;
    final contacts = _contactServiceFromContextOrNull(context);
    if (contacts == null) return;
    final peer = widget.peerUserId;
    try {
      final matches = (await contacts.getContacts()).where(
        (item) => item.cidNumber == peer,
      );
      if (!mounted ||
          widget.isGroup ||
          widget.peerUserId != peer ||
          widget.contactRemark != null) {
        return;
      }
      setState(() => _contact = matches.singleOrNull);
    } on Object {
      // 通讯录读取失败时继续展示已知昵称。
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
    final remark =
        (widget.contactRemark ??
            (_profile == null || _contact?.userIdentity == _profile?.userIdentity
                ? _contact?.contactRemark
                : null))
            ?.trim() ??
        '';
    return InkWell(
      key: const ValueKey('chat-peer-profile-entry'),
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
      onTap: _openProfile,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ProfileAvatar(
            seed: widget.peerUserId,
            memberUser: _profile?.userIdentity,
            resolveMemberUser: true,
            size: AppLayout.scaled(context, 36),
            imagePath: _media.avatarPath,
            userImageSet: _resolved
                ? _profile?.avatarKey?.trim().isNotEmpty == true
                : true,
            cidLevel: _profile?.cidLevel,
            memberLevel: _profile?.memberLevel,
            membergateActive: _profile?.membergateActive ?? false,
            showBadge: _resolved,
            badgeOverflow: ProfileAvatar.compactBadgeOverflow,
          ),
          SizedBox(width: AppLayout.scaled(context, 9)),
          Flexible(
            child: Text(
              remark.isEmpty || remark == name ? name : '$remark（$name）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppLayout.scaled(context, 17),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 协调聊天创建、会话与群详情导航。 / Coordinate chat creation, session and group details navigation.

// 协调聊天创建、会话及群详情导航，复核原身份绑定快照。 / Coordinate chat creation, session and group details navigation, and review the original identity binding snapshot.

UserContactService _contactServiceFromContext(BuildContext context) =>
    _contactServiceFromContextOrNull(context) ?? (throw StateError('通讯录依赖不可用'));

UserContactService? _contactServiceFromContextOrNull(BuildContext context) {
  final accountSecurity = context.read<AccountSecurityService?>();
  final currentUserContext = context.read<CurrentUserContext?>();
  final sessionProvider = context.read<SquareSessionProvider?>();
  final runtime = context.read<CitizenSdk?>();
  if (accountSecurity == null ||
      currentUserContext == null ||
      sessionProvider == null ||
      runtime == null) {
    return null;
  }
  return context.read<UserContactService?>() ??
      UserContactService(
        accountSecurity: accountSecurity,
        currentUserContext: currentUserContext,
        sessionProvider: sessionProvider,
      );
}

/// 创建动作只携带原绑定快照；不是新的身份或权限缓存。 / The creation action only carries the original binding snapshot; it is not a new identity or permission cache.
typedef ChatOwner = ({
  String genesisHash,
  String cidNumber,
  String accountId,
});
ChatOwner? _chatOwner(CurrentUser? user) {
  final binding = user?.binding;
  return binding == null || binding.accountId != user!.accountId
      ? null
      : (
          genesisHash: binding.genesisHash,
          cidNumber: binding.cidNumber,
          accountId: binding.accountId,
        );
}

({String cidNumber, String accountId}) _chatIdentity(CurrentUser? identity) {
  if (identity == null) return (cidNumber: '', accountId: '');
  if (identity.isRegistered) {
    return (cidNumber: identity.cidNumber, accountId: identity.accountId);
  }
  if (identity.isUnregistered) {
    return (cidNumber: '', accountId: identity.accountId);
  }
  throw const SquareApiException(
    '身份信息暂不可用，请在身份页刷新后重试',
    errorCode: 'identity_local_missing',
    stage: SquareApiStage.identity,
  );
}

Future<({String cidNumber, String accountId})> _resolveChatIdentity(
  CurrentUserContext currentUser,
) async => _chatIdentity(await currentUser.resolve());

Future<({String cidNumber, String accountId})?> _readChatEntryIdentity(
  BuildContext context, {
  ChatOwner? expectedOwner,
}) async {
  try {
    final revision = context.read<AccountSecurityService?>()?.revision;
    final generation = revision?.value;
    final user = await context.read<CurrentUserContext>().resolve();
    if (!context.mounted || revision?.value != generation) return null;
    if (expectedOwner != null && _chatOwner(user) != expectedOwner) return null;
    return _chatIdentity(user);
  } on Exception catch (error) {
    debugPrint(
      '[ChatTrace] direction=ui stage=identity code=${chatDiagnosticCode(error)}',
    );
    return null;
  }
}

/// 打开群聊详情；产品身份解析留在 CitizenApp，完整页面链路由 聊天路由组装。 / Open the group chat details; the product identity analysis is left in CitizenApp, and the full page chain routing chat routing assembly.
Future<void> openGroupChat(
  BuildContext context, {
  required String groupId,
  required String title,
  ChatDeleteConversationCallback? onDeleteConversation,
  ChatOwner? expectedOwner,
}) async {
  final identity = await _readChatEntryIdentity(
    context,
    expectedOwner: expectedOwner,
  );
  if (identity == null) return;
  final accountId = identity.accountId;
  final currentUserId = identity.cidNumber;
  if (!context.mounted) return;
  if (accountId.isEmpty || currentUserId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accountId.isEmpty
                ? Language.of(context).uiPleaseAddAWallet
                : Language.of(context).theDefaultAccountHas,
          ),
        ),
      );
    }
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ChatConversationPage(
        runtime: context.read<ChatRuntime>(),
        sessionProvider: context.read<SquareSessionProvider?>(),

        currentUserId: currentUserId,
        accountId: accountId,
        conversationId: groupId,
        peerUserId: groupId,
        isGroup: true,
        title: title,
        onDeleteConversation: onDeleteConversation,
      ),
    ),
  );
}

Future<void> _loadChatBlocks(
  SquareApiClient? api,
  SquareSessionProvider? sessions,
  String cid,
  String account, {
  bool refresh = false,
}) async {
  if (api == null || sessions == null || cid.isEmpty) return;
  try {
    final session = await sessions.ensureContactSession();
    if (session?.cidNumber == cid && session?.accountId == account) {
      await api.blockedUsers(session!, refresh: refresh);
    }
  } on Object {
    // 本地聊天仍可读取，后续刷新重试；发送权限以服务端为准。 / The local chat can still be read, and the subsequent refresh and try again; the sending permission is subject to the server.
  }
}

/// 打开私聊详情；产品身份与自聊门禁留在 CitizenApp，消息链路由 聊天路由组装。 / Open the details of the private chat; the product identity and self-chat access control remain in CitizenApp, message chain routing chat routing assembly.
Future<void> openDirectChat(
  BuildContext context, {
  required String peerUserId,
  required String title,
  ChatOwner? expectedOwner,
}) async {
  final identity = await _readChatEntryIdentity(
    context,
    expectedOwner: expectedOwner,
  );
  if (identity == null) return;
  final accountId = identity.accountId;
  final currentUserId = identity.cidNumber;
  if (!context.mounted) return;
  if (accountId.isEmpty || currentUserId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accountId.isEmpty
                ? Language.of(context).addAWalletAccount
                : Language.of(context).theDefaultAccountHas,
          ),
        ),
      );
    }
    return;
  }
  if (peerUserId.trim() == currentUserId) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Language.of(context).uiCanTStartA)),
      );
    }
    return;
  }
  final api = context.read<SquareApiClient?>();
  if (!context.mounted) return;
  if (api?.isBlocked(currentUserId, peerUserId) == true) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).uiUnblockThisPersonIn)),
    );
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ChatConversationPage(
        conversationId: ChatRuntime.directConversationId(
          currentUserId,
          peerUserId,
        ),
        runtime: context.read<ChatRuntime>(),
        sessionProvider: context.read<SquareSessionProvider?>(),

        currentUserId: currentUserId,
        accountId: accountId,
        peerUserId: peerUserId,
        title: title,
      ),
    ),
  );
}

// 协调消息快照、会话列表及刷新动作。 / Coordinate message snapshots, session lists and refresh actions.

// 管理会话本地快照、乐观消息、通知刷新和前后台生命周期。 / Manage session local snapshots, optimistic messages, notification refreshes and front-end lifecycle.

typedef ChatMessageSnapshot = ({
  List<ChatStoredMessage> messages,
  int integrityFailureCount,
});
typedef ChatLoadMessageSnapshotCallback =
    Future<ChatMessageSnapshot> Function();
typedef ChatSendTextCallback = Future<void> Function(String text);
typedef ChatSendMediaCallback =
    Future<void> Function(
      ChatMediaDraft media, {
      ChatMediaLocalCommitNotifier? onLocalCommitted,
    });
typedef ChatSendStickerCallback =
    Future<void> Function(String packId, String stickerId);
typedef ChatSyncCallback = Future<int> Function();
typedef ChatStartRealtimeCallback =
    Future<Future<void> Function()?> Function({
      required Future<void> Function() onNotice,
      Future<void> Function(bool ready)? onConnectionChanged,
    });
typedef ChatDownloadAttachmentCallback =
    Future<ChatDownloadedAttachment> Function(String controlPlaintext);
typedef ChatResolveMediaPathsCallback =
    Future<Map<String, String>> Function(List<ChatContent> contents);
typedef ChatMarkReadCallback = Future<void> Function(int readThroughMillis);
typedef ChatControllerPauseCallback = Future<void> Function();

/// 单个会话的通用 UI 运行控制器。 / The general UI running controller for a single session.
///
/// 控制器只管理本地消息快照、乐观气泡、WSS 通知、数据刷新和前后台生命周期。 / The controller only manages local message snapshots, optimistic bubbles, WSS notifications, data refresh and front-end lifecycle.
/// 完整会话页从同一 ChatRuntime 生成这些运行回调；产品App只提供展示、发送资格和产品动作。 / The complete session page generates these run callbacks from the same ChatRuntime; the product app only provides display, sending qualifications and product actions.
class ChatConversationController extends ChangeNotifier
    with WidgetsBindingObserver {
  ChatConversationController({
    required this.conversationId,
    required this.currentUserId,
    required this.loadSnapshot,
    required this.onSendText,
    required this.onSendMedia,
    required this.onSendSticker,
    required this.onSync,
    required this.onStartRealtime,
    required this.onDownloadAttachment,
    required this.onResolveMediaPaths,
    required this.onMarkRead,
    required this.isVisible,
    this.onPause,
  });

  final String conversationId;
  final String currentUserId;
  final ChatLoadMessageSnapshotCallback loadSnapshot;
  final ChatSendTextCallback? onSendText;
  final ChatSendMediaCallback? onSendMedia;
  final ChatSendStickerCallback? onSendSticker;
  final ChatSyncCallback? onSync;
  final ChatStartRealtimeCallback? onStartRealtime;
  final ChatDownloadAttachmentCallback? onDownloadAttachment;
  final ChatResolveMediaPathsCallback? onResolveMediaPaths;
  final ChatMarkReadCallback? onMarkRead;
  final bool Function() isVisible;
  final ChatControllerPauseCallback? onPause;

  final InMemoryChatController chatController = InMemoryChatController();
  final Map<String, String> _resolvedMediaPaths = <String, String>{};
  final Map<String, Message> _optimisticMessages = <String, Message>{};
  Future<void> Function()? _stopRealtime;
  Future<void>? _openCoordinatorInFlight;
  bool _started = false;
  bool _disposed = false;
  bool _appResumed = false;
  bool _realtimeConnecting = false;
  bool _realtimeConnected = false;
  bool _loading = true;
  bool _attachmentBusy = false;
  int _messageReloadGeneration = 0;
  int? _renderedMessageFingerprint;
  int _optimisticMessageSequence = 0;

  bool get loading => _loading;
  bool get attachmentBusy => _attachmentBusy;
  int get optimisticMessageCount => _optimisticMessages.length;

  /// 启动一次控制器。重复调用不会重复注册生命周期或建立实时订阅。 / Start the controller once. Repeated calls will not duplicate lifecycle registration or real-time subscriptions.
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _requestOpenCoordinate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) {
      return;
    }
    if (state == AppLifecycleState.resumed) {
      _appResumed = true;
      _requestOpenCoordinate();
      return;
    }
    _appResumed = false;
    if (onPause != null) {
      unawaited(onPause!());
    }
    _pauseSync();
  }

  void _recordFailure(Object error) {
    debugPrint(
      '[ChatTrace] direction=ui stage=conversation code=${chatDiagnosticCode(error)}',
    );
  }

  /// 主动暂停实时订阅；再次进入前台时由生命周期统一恢复。 / Actively suspend real-time subscription; when entering the front desk again, it will be restored by lifecycle.
  void pause() {
    if (_disposed) {
      return;
    }
    if (onPause != null) {
      unawaited(onPause!());
    }
    _pauseSync();
  }

  void _requestOpenCoordinate() {
    if (_disposed || !_appResumed || _openCoordinatorInFlight != null) {
      return;
    }
    late final Future<void> created;
    created = _syncOnOpen().whenComplete(() {
      if (identical(_openCoordinatorInFlight, created)) {
        _openCoordinatorInFlight = null;
      }
    });
    _openCoordinatorInFlight = created;
    unawaited(created.catchError((_) {}));
  }

  /// 读取本地真值并原位刷新消息。网络通知只负责触发此方法。 / Read the local truth and refresh the message in place. Network notifications are only responsible for triggering this method.
  Future<void> reloadMessages() async {
    if (_disposed) {
      return;
    }
    final generation = ++_messageReloadGeneration;
    try {
      final batch = await loadSnapshot();
      if (_disposed || generation != _messageReloadGeneration) {
        return;
      }
      final messages = batch.messages;
      final fingerprint = Object.hashAll(
        messages.map(
          (message) => Object.hash(
            message.messageId,
            message.direction,
            message.messageKind,
            message.deliveryState,
            message.createdAtMillis,
            message.plaintext,
          ),
        ),
      );
      if (_renderedMessageFingerprint != fingerprint) {
        await chatController.setMessages(
          _visibleMessages(messages),
          animated: false,
        );
        if (_disposed || generation != _messageReloadGeneration) {
          return;
        }
        _renderedMessageFingerprint = fingerprint;
      }
      unawaited(_resolveAndApplyMediaPaths(messages, generation));
      _commitReloadState(generation);
      unawaited(_markRead(messages, generation));
    } catch (error) {
      _recordFailure(error);
      _commitReloadState(generation);
    }
  }

  Future<void> _markRead(
    List<ChatStoredMessage> messages,
    int generation,
  ) async {
    final callback = onMarkRead;
    if (callback == null || messages.isEmpty || !_appResumed || !isVisible()) {
      return;
    }
    final readThroughMillis = messages
        .map((message) => message.createdAtMillis)
        .reduce((left, right) => left > right ? left : right);
    try {
      await callback(readThroughMillis);
    } catch (_) {
      // 已读写入失败时保留未读数；下次当前页快照刷新会自然重试。 / If the read and write fails, the unread number will be kept; the next time the current page snapshot is refreshed, it will retry naturally.
    }
    if (_disposed || generation != _messageReloadGeneration) {
      return;
    }
  }

  void _commitReloadState(int generation) {
    if (_disposed || generation != _messageReloadGeneration) {
      return;
    }
    if (!_loading) {
      return;
    }
    _loading = false;
    notifyListeners();
  }

  Future<void> _resolveAndApplyMediaPaths(
    List<ChatStoredMessage> messages,
    int generation,
  ) async {
    final resolver = onResolveMediaPaths;
    if (resolver == null) {
      return;
    }
    try {
      final contents = <ChatContent>[];
      for (final message in messages) {
        final content = ChatPayloadCodec.decode(message.plaintext ?? '');
        final attachmentId = content.attachmentId ?? '';
        if (!content.isMedia || attachmentId.isEmpty) {
          continue;
        }
        if (!_resolvedMediaPaths.containsKey(attachmentId)) {
          contents.add(content);
        }
      }
      if (contents.isEmpty) {
        return;
      }
      final paths = await resolver(contents);
      if (_disposed ||
          generation != _messageReloadGeneration ||
          paths.isEmpty) {
        return;
      }
      _resolvedMediaPaths.addAll(paths);
      await chatController.setMessages(
        _visibleMessages(messages),
        animated: false,
      );
    } catch (_) {
      // 媒体尚未到达时保留占位，不把附件缓存状态误报为正文读取失败。 / When the media has not arrived, it will retain the placehold, and the cache status of the attachment will not be misreported as a text reading failure.
    }
  }

  Future<void> _syncOnOpen() async {
    await Future.wait([reloadMessages(), if (!_disposed) _startRealtime()]);
  }

  Future<bool> _startRealtime() async {
    final starter = onStartRealtime;
    if (!_appResumed || starter == null || _disposed) {
      return false;
    }
    if (_stopRealtime != null || _realtimeConnecting) {
      return _realtimeConnected;
    }
    _realtimeConnecting = true;
    try {
      final stop = await starter(
        onNotice: reloadMessages,
        onConnectionChanged: (ready) async {
          if (_disposed || !_appResumed) {
            return;
          }
          _realtimeConnected = ready;
        },
      );
      if (_disposed || !_appResumed) {
        await stop?.call();
        return false;
      }
      _stopRealtime = stop;
      return stop != null;
    } catch (_) {
      // 实时连接由Runtime静默恢复；连接状态只在聊天列表展示。 / The real-time connection is silently restored by Runtime; the connection status is only displayed in the chat list.
      return false;
    } finally {
      _realtimeConnecting = false;
    }
  }

  /// 用户重试复用原会话发送入口；网络恢复仍由账户Hub单飞处理。 / The user retrys to reuse the original session to send the entrance; the network recovery is still handled by the account Hub alone.
  Future<void> retry() async {
    await _syncAndReload(silent: false);
  }

  Future<bool> _syncAndReload({required bool silent}) async {
    final ok = await _syncOnly(silent: silent);
    if (!ok) {
      return false;
    }
    await reloadMessages();
    return true;
  }

  Future<bool> _syncOnly({required bool silent}) async {
    final sync = onSync;
    if (sync == null) {
      if (!silent) {}
      return false;
    }
    try {
      await sync();
      return true;
    } catch (error) {
      if (!silent) {
        _recordFailure(error);
      }
      return false;
    }
  }

  void _pauseSync() {
    final stop = _stopRealtime;
    _stopRealtime = null;
    if (stop != null) {
      unawaited(stop());
    }
  }

  List<Message> _visibleMessages(List<ChatStoredMessage> storedMessages) {
    final messages = <Message>[
      ...storedMessagesToChatMessages(
        storedMessages,
        currentUserId: currentUserId,
        resolveLocalMediaPath: (content) =>
            _resolvedMediaPaths[content.attachmentId],
      ),
      ..._optimisticMessages.values,
    ];
    messages.sort((left, right) {
      final leftAt = left.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final rightAt = right.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return leftAt.compareTo(rightAt);
    });
    return messages;
  }

  String _nextOptimisticMessageId() {
    _optimisticMessageSequence += 1;
    return 'local:$conversationId:'
        '${DateTime.now().microsecondsSinceEpoch}:$_optimisticMessageSequence';
  }

  Map<String, dynamic> _optimisticMetadata(ChatMessageKind kind) =>
      <String, dynamic>{
        'conversation_id': conversationId,
        'direction': 'outgoing',
        'is_mine': true,
        'message_kind': kind.name,
        'optimistic': true,
      };

  Message _optimisticTextMessage(String text) => Message.text(
    id: _nextOptimisticMessageId(),
    authorId: currentUserId,
    createdAt: DateTime.now().toUtc(),
    text: text,
    metadata: _optimisticMetadata(ChatMessageKind.text),
  );

  Message _optimisticStickerMessage(String packId, String stickerId) =>
      Message.custom(
        id: _nextOptimisticMessageId(),
        authorId: currentUserId,
        createdAt: DateTime.now().toUtc(),
        metadata: <String, dynamic>{
          ..._optimisticMetadata(ChatMessageKind.sticker),
          'pack_id': packId,
          'sticker_id': stickerId,
        },
      );

  Message _optimisticMediaMessage(ChatMediaDraft draft) {
    final id = _nextOptimisticMessageId();
    final createdAt = DateTime.now().toUtc();
    final metadata = <String, dynamic>{
      ..._optimisticMetadata(draft.kind),
      'attachment_id': id,
      'file_name': draft.fileName,
    };
    return switch (draft.kind) {
      ChatMessageKind.image => Message.image(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        width: draft.width?.toDouble(),
        height: draft.height?.toDouble(),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.video => Message.video(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        name: draft.fileName,
        width: draft.width?.toDouble(),
        height: draft.height?.toDouble(),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.audio => Message.audio(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        duration: Duration(milliseconds: draft.durationMs ?? 0),
        size: draft.byteSize,
        metadata: metadata,
      ),
      ChatMessageKind.file => Message.file(
        id: id,
        authorId: currentUserId,
        createdAt: createdAt,
        source: draft.sourcePath,
        name: draft.fileName,
        size: draft.byteSize,
        mimeType: draft.contentType,
        metadata: metadata,
      ),
      ChatMessageKind.text ||
      ChatMessageKind.sticker ||
      ChatMessageKind.transfer => throw StateError('非媒体消息不能进入媒体气泡'),
    };
  }

  Future<void> _insertOptimisticMessage(Message message) async {
    _optimisticMessages[message.id] = message;
    await chatController.insertMessage(message, animated: false);
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> _discardOptimisticMessages(Iterable<String> messageIds) async {
    var removed = false;
    for (final messageId in messageIds) {
      removed = _optimisticMessages.remove(messageId) != null || removed;
    }
    if (removed && !_disposed) {
      await reloadMessages();
    }
  }

  Future<void> sendText(String text) async {
    final normalized = text.trim();
    if (normalized.isEmpty || _disposed) {
      return;
    }
    final sender = onSendText;
    if (sender == null) {
      return;
    }
    final optimistic = _optimisticTextMessage(normalized);
    await _insertOptimisticMessage(optimistic);
    try {
      await sender(normalized);
      await _discardOptimisticMessages(<String>[optimistic.id]);
    } catch (error) {
      await _discardOptimisticMessages(<String>[optimistic.id]);
      _recordFailure(error);
    }
  }

  Future<void> sendMediaDrafts(Iterable<ChatMediaDraft> drafts) async {
    if (_attachmentBusy || _disposed) {
      return;
    }
    final sender = onSendMedia;
    if (sender == null) {
      return;
    }
    final prepared = drafts.toList(growable: false);
    _attachmentBusy = true;
    notifyListeners();
    final pending = <({ChatMediaDraft draft, Message message})>[];
    for (final draft in prepared) {
      final message = _optimisticMediaMessage(draft);
      pending.add((draft: draft, message: message));
      await _insertOptimisticMessage(message);
    }
    try {
      for (final item in pending) {
        var reconciled = false;
        await sender(
          item.draft,
          onLocalCommitted: () async {
            if (reconciled) {
              return;
            }
            reconciled = true;
            await _discardOptimisticMessages(<String>[item.message.id]);
          },
        );
        if (!reconciled) {
          await _discardOptimisticMessages(<String>[item.message.id]);
        }
      }
    } catch (error) {
      await _discardOptimisticMessages(pending.map((item) => item.message.id));
      _recordFailure(error);
    } finally {
      if (!_disposed) {
        _attachmentBusy = false;
        notifyListeners();
      }
    }
  }

  Future<void> sendSticker(String packId, String stickerId) async {
    if (_disposed) {
      return;
    }
    final sender = onSendSticker;
    if (sender == null) {
      return;
    }
    final optimistic = _optimisticStickerMessage(packId, stickerId);
    await _insertOptimisticMessage(optimistic);
    try {
      await sender(packId, stickerId);
      await _discardOptimisticMessages(<String>[optimistic.id]);
    } catch (error) {
      await _discardOptimisticMessages(<String>[optimistic.id]);
      _recordFailure(error);
    }
  }

  Future<ChatDownloadedAttachment?> downloadAttachment(
    String controlPlaintext,
  ) async {
    final downloader = onDownloadAttachment;
    if (downloader == null) {
      return null;
    }
    try {
      final content = ChatPayloadCodec.decode(controlPlaintext);
      final attachmentId = content.attachmentId;
      final cachedPaths = content.kind == ChatMessageKind.video
          ? await onResolveMediaPaths?.call([content])
          : null;
      final cachedPath = cachedPaths?[attachmentId];
      if (_disposed) return null;
      final downloaded = cachedPath != null && cachedPath.isNotEmpty
          ? ChatDownloadedAttachment(
              attachmentId: attachmentId!,
              fileName: content.fileName!,
              contentType: content.mime!,
              clearByteSize: content.byteSize!,
              filePath: cachedPath,
            )
          : await downloader(controlPlaintext);
      if (content.kind != ChatMessageKind.file &&
          !await _applyAttachmentPath(downloaded, controlPlaintext)) {
        await reloadMessages();
      }
      return _disposed ? null : downloaded;
    } catch (error) {
      _recordFailure(error);
      return null;
    }
  }

  Future<bool> _applyAttachmentPath(
    ChatDownloadedAttachment attachment,
    String controlPlaintext, {
    String? messageId,
  }) async {
    if (_disposed) return false;
    for (final message in chatController.messages) {
      if ((messageId != null && message.id != messageId) ||
          message.metadata?['attachment_id'] != attachment.attachmentId ||
          message.metadata?['attachment_control_plaintext'] !=
              controlPlaintext) {
        continue;
      }
      final updated = switch (message) {
        AudioMessage() => message.copyWith(source: attachment.filePath),
        VideoMessage() => message.copyWith(source: attachment.filePath),
        _ => null,
      };
      if (updated == null) continue;
      // 正文不变时也把已核验路径直接交给当前会话中的原卡片。
      _resolvedMediaPaths[attachment.attachmentId] = attachment.filePath;
      await chatController.updateMessage(message, updated);
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _messageReloadGeneration += 1;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _pauseSync();
    chatController.dispose();
    super.dispose();
  }
}

typedef ChatConversationListCoordinateCallback = Future<void> Function();
typedef ChatConversationListRefreshCallback =
    Future<bool> Function(String scope);

/// 会话列表只协调生命周期、WSS订阅和本地刷新；恢复与补发由Runtime唯一处理。 / The session list only coordinates lifecycle, WSS subscription and local refresh; recovery and reissue are only handled by Runtime.
///
/// 控制器直接持有同一 ChatRuntime；产品列表只提供业务数据刷新，不接触具体实时连接入口。 / The controller directly holds the same ChatRuntime; the product list only provides business data refresh and does not touch the specific real-time connection entrance.
class ChatConversationListController extends ChangeNotifier
    with WidgetsBindingObserver {
  ChatConversationListController({
    required ChatRuntime runtime,
    required this.onCoordinate,
    required this.onRefresh,
  }) : _runtime = runtime;

  final ChatRuntime _runtime;
  final ChatConversationListCoordinateCallback onCoordinate;
  final ChatConversationListRefreshCallback onRefresh;
  Future<void> Function()? _stopRealtime;
  Future<void>? _coordinatorInFlight;
  String? _scope;
  bool _started = false;
  bool _disposed = false;
  bool _visible = false;
  bool _appResumed = false;
  bool _realtimeConnecting = false;
  bool _realtimeConnected = false;
  int _realtimeGeneration = 0;
  bool _realtimeFailed = false;

  /// 初次握手和正常重连静默；实际尝试失败后只交付列表顶部的中性状态文字。 / The first handshake and normal reconnection are silent; after the actual attempt fails, only the neutral state text at the top of the list is delivered.
  String? get connectionLabel =>
      isActive && _scope != null && _realtimeFailed ? '连接中' : null;

  bool get isActive => !_disposed && _visible && _appResumed;

  void start({required bool visible}) {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _visible = visible;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void setVisible(bool visible) {
    if (_disposed || _visible == visible) {
      return;
    }
    _visible = visible;
    if (isActive) {
      requestCoordinate();
    } else {
      _stopSync(clearScope: false);
    }
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) {
      return;
    }
    _appResumed = state == AppLifecycleState.resumed;
    if (isActive) {
      requestCoordinate();
    } else {
      _stopSync(clearScope: false);
    }
    notifyListeners();
  }

  void requestCoordinate() {
    if (!isActive || _coordinatorInFlight != null) {
      return;
    }
    late final Future<void> created;
    created = onCoordinate().whenComplete(() {
      if (identical(_coordinatorInFlight, created)) {
        _coordinatorInFlight = null;
      }
    });
    _coordinatorInFlight = created;
    unawaited(created.catchError((_) {}));
  }

  void configureScope(String scope) {
    final normalized = scope.trim();
    if (!isActive || normalized.isEmpty) {
      pause();
      return;
    }
    if (_scope != normalized) {
      _stopSync(clearScope: true);
      _scope = normalized;
    }
    unawaited(_startRealtime(normalized));
  }

  void pause() => _stopSync(clearScope: true);

  Future<bool> _startRealtime(String scope) async {
    if (!isActive || scope != _scope) {
      return false;
    }
    if (_stopRealtime != null || _realtimeConnecting) {
      return _realtimeConnected;
    }
    _realtimeConnecting = true;
    final generation = _realtimeGeneration;
    bool current() =>
        isActive && _scope == scope && generation == _realtimeGeneration;
    try {
      final stop = await _runtime.startRealtimeSync(
        onNotice: () async {},
        onConnectionChanged: (ready) async {
          if (!current()) {
            return;
          }
          _realtimeConnected = ready;
          _realtimeFailed = !ready;
          notifyListeners();
        },
      );
      if (!current()) {
        await stop?.call();
        return false;
      }
      _stopRealtime = stop;
      return _realtimeConnected;
    } catch (_) {
      if (current()) {
        _realtimeConnected = false;
        _realtimeFailed = true;
      }
      return false;
    } finally {
      if (current()) {
        _realtimeConnecting = false;
        notifyListeners();
      }
    }
  }

  Future<bool> refreshLocal(String scope) async {
    if (!isActive || _scope != scope) {
      return false;
    }
    try {
      return await onRefresh(scope);
    } catch (_) {
      return false;
    }
  }

  void _stopSync({required bool clearScope}) {
    _realtimeGeneration++;
    _realtimeConnecting = false;
    _realtimeConnected = false;
    _realtimeFailed = false;
    final stop = _stopRealtime;
    _stopRealtime = null;
    if (clearScope) {
      _scope = null;
    }
    if (stop != null) {
      unawaited(stop());
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _stopSync(clearScope: true);
    super.dispose();
  }
}

// 处理聊天输入、录音及发送交互。 / Handle chat input, recording and sending interaction.

// 统一文本、语音、表情和功能输入，管理录音手势及面板布局。 / Unify text, voice, expression and function input, and manage recording gestures and panel layout.

enum ChatInputMode { keyboard, voice }

enum _VoiceDragTarget { none, cancel, send }

/// 文本态与语音态共用的唯一输入控件高度，禁止两种模式各自漂移。 / The unique input control height shared by the text state and the voice state prohibits the two modes from drifting separately.
const double _inputControlHeight = 42;
const double _inputTextFontSize = 15;
const double _inputTextLineHeight = 22;

/// 聊天页唯一输入栏：语音/键盘、输入区、表情/贴纸、加号按固定顺序排列。 / The unique input bar on the chat page: voice/keyboard, input area, emoji/sticker, plus sign are arranged in a fixed order.
class ComposerBar extends StatefulWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.inputMode,
    required this.expressionOpen,
    required this.actionsOpen,
    required this.recording,
    required this.recordingDuration,
    required this.onToggleInputMode,
    required this.onToggleExpression,
    required this.onToggleActions,
    required this.onTextInputTap,
    required this.onSendText,
    required this.onVoicePressStart,
    required this.onVoicePressEnd,
    this.panel,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ChatInputMode inputMode;
  final bool expressionOpen;
  final bool actionsOpen;
  final bool recording;
  final Duration recordingDuration;
  final VoidCallback onToggleInputMode;
  final VoidCallback onToggleExpression;
  final VoidCallback onToggleActions;
  final VoidCallback onTextInputTap;
  final ValueChanged<String> onSendText;
  final VoidCallback onVoicePressStart;
  final ValueChanged<bool> onVoicePressEnd;
  final Widget? panel;

  @override
  State<ComposerBar> createState() => _ComposerBarState();
}

class _ComposerBarState extends State<ComposerBar> {
  final _measureKey = GlobalKey();
  final _voiceCancelTargetKey = GlobalKey();
  final _voiceSendTargetKey = GlobalKey();
  int? _voicePointer;
  Offset? _voiceStart;
  bool _cancelBySlide = false;
  _VoiceDragTarget _voiceDragTarget = _VoiceDragTarget.none;
  OverlayEntry? _voiceOverlayEntry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void didUpdateWidget(covariant ComposerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    if (widget.recording != oldWidget.recording) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.recording) {
          _showVoiceOverlay();
        } else {
          _hideVoiceOverlay();
        }
      });
    } else if (widget.recording &&
        widget.recordingDuration != oldWidget.recordingDuration) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _voiceOverlayEntry?.markNeedsBuild();
      });
    }
  }

  @override
  void dispose() {
    _hideVoiceOverlay();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final panelOpen = widget.panel != null;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        key: _measureKey,
        color: Theme.of(context).colorScheme.surface,
        elevation: 4,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 确认稿的唯一垂直顺序：输入栏在上，表达/功能面板在下。 / The unique vertical order of the confirmation draft: the input column is at the top, and the expression/function panel is at the bottom.
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppLayout.scaled(context, 8),
                AppLayout.scaled(context, 7),
                AppLayout.scaled(context, 8),
                AppLayout.scaled(context, 7) + (panelOpen ? 0 : safeBottom),
              ),
              child: Row(
                // 按钮与可变高度输入区始终共用同一水平中心线。 / The button and the variable height input area always share the same horizontal center line.
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _roundIconButton(
                    key: const ValueKey('chat-input-mode-toggle'),
                    tooltip: widget.inputMode == ChatInputMode.keyboard
                        ? '切换到语音'
                        : '切换到键盘',
                    icon: widget.inputMode == ChatInputMode.keyboard
                        ? Icons.mic_none_rounded
                        : Icons.keyboard_alt_outlined,
                    onTap: widget.onToggleInputMode,
                  ),
                  SizedBox(width: AppLayout.scaled(context, 6)),
                  Expanded(child: _buildInputArea(context)),
                  SizedBox(width: AppLayout.scaled(context, 6)),
                  _roundIconButton(
                    key: const ValueKey('chat-actions-toggle'),
                    tooltip: '更多功能',
                    icon: Icons.add_circle_outline_rounded,
                    active: widget.actionsOpen,
                    onTap: widget.onToggleActions,
                  ),
                ],
              ),
            ),
            if (panelOpen)
              Padding(
                padding: EdgeInsets.only(bottom: safeBottom),
                child: widget.panel!,
              ),
          ],
        ),
      ),
    );
  }

  /// 文本/语音两态共用同一胶囊表面，表情入口固定在内部右侧。 / The text/voice both states share the same capsule surface, and the expression entrance is fixed on the right side of the interior.
  Widget _buildInputArea(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: AppLayout.scaled(context, _inputControlHeight),
      ),
      child: DecoratedBox(
        key: const ValueKey('chat-input-surface'),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          // 输入区是紧凑圆角长方形，不使用胶囊形大圆角。 / The input area is a compact rounded rectangle, and does not use capsule-shaped large rounded corners.
          borderRadius: BorderRadius.circular(AppLayout.scaled(context, 10)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: widget.inputMode == ChatInputMode.keyboard
                  ? _buildTextField(context)
                  : _buildVoiceButton(context),
            ),
            _roundIconButton(
              key: const ValueKey('chat-expression-toggle'),
              tooltip: '表情和贴纸',
              icon: Icons.emoji_emotions_outlined,
              active: widget.expressionOpen,
              onTap: widget.onToggleExpression,
              buttonHeight: _inputControlHeight,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField(BuildContext context) {
    final lineHeight = AppLayout.scaled(context, _inputTextLineHeight);
    return ConstrainedBox(
      // 单行文本态与语音态统一为 42px；多行内容仍可向上增长至 4 行。 / The single-line text state and the voice state are unified to 42px; the multi-line content can still be increased to 4 lines.
      constraints: BoxConstraints(
        minHeight: AppLayout.scaled(context, _inputControlHeight),
      ),
      child: TextField(
        key: const ValueKey('chat-text-input'),
        controller: widget.controller,
        focusNode: widget.focusNode,
        minLines: 1,
        maxLines: 4,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(
          fontSize: AppLayout.scaled(context, _inputTextFontSize),
          height: _inputTextLineHeight / _inputTextFontSize,
        ),
        strutStyle: StrutStyle(
          fontSize: AppLayout.scaled(context, _inputTextFontSize),
          height: _inputTextLineHeight / _inputTextFontSize,
          forceStrutHeight: true,
        ),
        cursorHeight: lineHeight,
        textInputAction: TextInputAction.send,
        onTap: widget.onTextInputTap,
        // Flutter 对 send 的默认 onEditingComplete 会主动 unfocus。聊天必须 / Flutter's default onEditingComplete for send will actively unfocus. Chat must
        // 覆盖该默认行为，让用户发送后继续保持键盘和输入焦点。 / Override the default behavior and let the user continue to focus on the keyboard and input after sending.
        onEditingComplete: () {},
        onSubmitted: _submit,
        decoration: InputDecoration(
          hintText: Language.of(context).uiEnterMessage,
          isDense: true,
          isCollapsed: true,
          // 聊天输入栏必须覆盖全局表单 52px 最小高度，否则正式主题会把 / The chat input bar must cover the minimum height of the global form 52px, otherwise the official theme will
          // 42px 输入区重新撑高，并把按 42px 计算的文字/光标留在上半部。 / The 42px input area is held high again, and the text/cursor calculated by 42px is left in the upper half.
          constraints: BoxConstraints(
            minHeight: AppLayout.scaled(context, _inputControlHeight),
          ),
          // 42px 输入区减去 22px 文字行，剩余空间上下各 10px；提示文字、 / 42px input area minus 22px text lines, the remaining space is 10px each; prompt text,
          // 输入文字和光标因此共用输入区的真实几何中心线。 / Therefore, the input text and the cursor share the real geometric center line of the input area.
          contentPadding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 14),
            vertical: AppLayout.scaled(context, 10),
          ),
          // 中间区域只由外层 chat-input-surface 绘制一层圆角长方形背景。 / In the middle area, only a rounded rectangular background is drawn from the outer chat-input-surface.
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    );
  }

  Widget _buildVoiceButton(BuildContext context) {
    final label = widget.recording
        ? _cancelBySlide
              ? '松开 取消'
              : '松开 发送  ${_formatDuration(widget.recordingDuration)}'
        : '按住 说话';
    return Listener(
      key: const ValueKey('chat-hold-to-talk'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (_voicePointer != null) return;
        _voicePointer = event.pointer;
        _voiceStart = event.position;
        _cancelBySlide = false;
        _setVoiceDragTarget(_VoiceDragTarget.none);
        widget.onVoicePressStart();
      },
      onPointerMove: (event) {
        if (_voicePointer != event.pointer || _voiceStart == null) return;
        final target = _voiceTargetAt(event.position);
        _setVoiceDragTarget(target);
        // 浮层尚未出现时保留原上滑 48px 取消兜底；浮层出现后只认真实目标。 / Before the overlay appears, keep the existing 48px upward-swipe cancellation fallback; once it appears, use only the actual target.
        final cancel =
            target == _VoiceDragTarget.cancel ||
            (_voiceOverlayEntry == null &&
                event.position.dy < _voiceStart!.dy - 48);
        if (cancel != _cancelBySlide) {
          setState(() => _cancelBySlide = cancel);
        }
      },
      onPointerUp: (event) {
        if (_voicePointer != event.pointer) return;
        _finishVoice(_cancelBySlide);
      },
      onPointerCancel: (event) {
        if (_voicePointer != event.pointer) return;
        _finishVoice(true);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: AppLayout.scaled(context, _inputControlHeight),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: widget.recording
              ? _cancelBySlide
                    ? Colors.red.withValues(alpha: 0.14)
                    : Theme.of(
                        context,
                      ).colorScheme.secondary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppLayout.scaled(context, 10)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppLayout.scaled(context, 14),
            fontWeight: FontWeight.w600,
            color: _cancelBySlide
                ? Colors.red
                : Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _roundIconButton({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
    double buttonHeight = 44,
  }) {
    return SizedBox(
      key: key,
      width: AppLayout.scaled(context, 44),
      height: AppLayout.scaled(context, buttonHeight),
      child: IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        style: IconButton.styleFrom(
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        color: active
            ? Theme.of(context).colorScheme.secondary
            : Theme.of(context).colorScheme.onSurface,
        onPressed: onTap,
        icon: Icon(icon, size: AppLayout.scaled(context, 30)),
      ),
    );
  }

  void _submit(String value) {
    final text = value.trim();
    if (text.isEmpty) return;
    widget.onSendText(text);
    widget.controller.clear();
  }

  void _finishVoice(bool cancel) {
    _voicePointer = null;
    _voiceStart = null;
    _hideVoiceOverlay();
    _setVoiceDragTarget(_VoiceDragTarget.none);
    widget.onVoicePressEnd(cancel);
    if (_cancelBySlide) setState(() => _cancelBySlide = false);
  }

  void _showVoiceOverlay() {
    if (_voiceOverlayEntry != null || !widget.recording) return;
    final entry = OverlayEntry(
      builder: (context) => _VoiceRecordingOverlay(
        duration: widget.recordingDuration,
        target: _voiceDragTarget,
        cancelTargetKey: _voiceCancelTargetKey,
        sendTargetKey: _voiceSendTargetKey,
      ),
    );
    _voiceOverlayEntry = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  void _hideVoiceOverlay() {
    _voiceOverlayEntry?.remove();
    _voiceOverlayEntry = null;
  }

  _VoiceDragTarget _voiceTargetAt(Offset globalPosition) {
    if (_targetRect(_voiceCancelTargetKey)?.contains(globalPosition) ?? false) {
      return _VoiceDragTarget.cancel;
    }
    if (_targetRect(_voiceSendTargetKey)?.contains(globalPosition) ?? false) {
      return _VoiceDragTarget.send;
    }
    return _VoiceDragTarget.none;
  }

  Rect? _targetRect(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    // 稍微扩展命中区域，手指遮挡目标时也能稳定选中。 / Slightly expand the hit area, and it can also be selected stably when the finger covers the target.
    return (box.localToGlobal(Offset.zero) & box.size).inflate(
      AppLayout.scaled(context, 10),
    );
  }

  void _setVoiceDragTarget(_VoiceDragTarget target) {
    if (_voiceDragTarget == target) return;
    _voiceDragTarget = target;
    _voiceOverlayEntry?.markNeedsBuild();
    if (target != _VoiceDragTarget.none) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  void _measure() {
    if (!mounted) return;
    final box = _measureKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    context.read<ComposerHeightNotifier>().setHeight(
      box.size.height - safeBottom,
    );
  }
}

String _formatDuration(Duration duration) {
  final seconds = duration.inSeconds.clamp(0, 180);
  final minutes = seconds ~/ 60;
  final remainder = seconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:'
      '${remainder.toString().padLeft(2, '0')}';
}

class _VoiceRecordingOverlay extends StatelessWidget {
  const _VoiceRecordingOverlay({
    required this.duration,
    required this.target,
    required this.cancelTargetKey,
    required this.sendTargetKey,
  });

  final Duration duration;
  final _VoiceDragTarget target;
  final GlobalKey cancelTargetKey;
  final GlobalKey sendTargetKey;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.secondary;
    final cancelSelected = target == _VoiceDragTarget.cancel;
    final sendSelected = target == _VoiceDragTarget.send;
    final centerColor = cancelSelected
        ? Colors.redAccent
        : sendSelected
        ? accent
        : Colors.white;
    return Positioned.fill(
      child: IgnorePointer(
        child: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              // 浮层位于屏幕下半部，但与输入栏保留明确间隔；既不回到屏幕 / The floating layer is located in the lower half of the screen, but it is clearly separated from the input bar; it does not return to the screen.
              // 正中，也不能贴住“按住 说话”按钮。 / In the middle, you can't stick to the "Speak" button.
              padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 148)),
              child: Material(
                key: const ValueKey('chat-voice-recording-overlay'),
                color: Colors.transparent,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: AppLayout.scaled(context, 14),
                    vertical: AppLayout.scaled(context, 16),
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xEE172126),
                    borderRadius: BorderRadius.circular(
                      AppLayout.scaled(context, 24),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.24),
                        blurRadius: AppLayout.scaled(context, 24),
                        offset: Offset(0, AppLayout.scaled(context, 10)),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _arcTarget(
                        context,
                        key: cancelTargetKey,
                        icon: Icons.close_rounded,
                        label: cancelSelected ? '松开取消' : '取消',
                        color: Colors.redAccent,
                        selected: cancelSelected,
                        leftArc: true,
                      ),
                      SizedBox(width: AppLayout.scaled(context, 16)),
                      SizedBox(
                        width: AppLayout.scaled(context, 70),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.mic_rounded,
                              key: const ValueKey('chat-voice-recording-mic'),
                              color: centerColor,
                              size: AppLayout.scaled(context, 38),
                            ),
                            SizedBox(height: AppLayout.scaled(context, 6)),
                            Text(
                              _formatDuration(duration),
                              key: const ValueKey('chat-voice-recording-timer'),
                              style: TextStyle(
                                color: centerColor,
                                fontSize: AppLayout.scaled(context, 16),
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: AppLayout.scaled(context, 16)),
                      _arcTarget(
                        context,
                        key: sendTargetKey,
                        icon: Icons.send_rounded,
                        label: sendSelected ? '松开发送' : '发送',
                        color: accent,
                        selected: sendSelected,
                        leftArc: false,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _arcTarget(
    BuildContext context, {
    required GlobalKey key,
    required IconData icon,
    required String label,
    required Color color,
    required bool selected,
    required bool leftArc,
  }) {
    final outerRadius = Radius.circular(AppLayout.scaled(context, 34));
    final innerRadius = Radius.circular(AppLayout.scaled(context, 12));
    return Semantics(
      key: ValueKey(
        leftArc ? 'chat-voice-cancel-target' : 'chat-voice-send-target',
      ),
      label: label,
      selected: selected,
      child: AnimatedContainer(
        key: key,
        duration: const Duration(milliseconds: 120),
        width: AppLayout.scaled(context, 82),
        height: AppLayout.scaled(context, 64),
        decoration: BoxDecoration(
          color: color.withValues(alpha: selected ? 0.34 : 0.14),
          border: Border.all(
            color: color.withValues(alpha: selected ? 1 : 0.56),
            width: AppLayout.scaled(context, selected ? 2 : 1),
          ),
          borderRadius: BorderRadius.only(
            topLeft: leftArc ? outerRadius : innerRadius,
            bottomLeft: leftArc ? outerRadius : innerRadius,
            topRight: leftArc ? innerRadius : outerRadius,
            bottomRight: leftArc ? innerRadius : outerRadius,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: AppLayout.scaled(context, 24)),
            SizedBox(height: AppLayout.scaled(context, 2)),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : color,
                fontSize: AppLayout.scaled(context, 11),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 展示聊天动作、表情及贴纸选择面板。 / Display the chat action, expression and sticker selection panel.

// 展示聊天功能面板及各动作图标和选择回调。 / Display the chat function panel and various action icons and select callback.

/// 私聊或群聊的默认操作集合。 / Default action set for a direct or group conversation.
enum ChatComposerAction {
  gallery,
  capture,
  videoCall,
  voiceCall,
  transfer,
  location,
  file,
}

/// 允许宿主替换单个图标，无需接管面板布局。 / Allows a host to replace one icon without owning the panel layout.
///
/// 返回null时使用公民聊天默认的Material图标。 / Return null to use 公民聊天's default Material icon.
typedef ChatComposerActionIconBuilder =
    Widget? Function(
      BuildContext context,
      ChatComposerAction action,
      Color color,
      double size,
    );

/// 四列操作网格，群聊隐藏转账，未启用的动作只显示提示。 / Four-column action grid. Groups hide transfers, and unavailable actions only show a message.
class ComposerActionPanel extends StatelessWidget {
  const ComposerActionPanel({
    super.key,
    required this.isGroup,
    required this.onAction,
    this.iconBuilder,
  });

  final bool isGroup;
  final ValueChanged<ChatComposerAction> onAction;
  final ChatComposerActionIconBuilder? iconBuilder;

  static const _items = <_ActionItem>[
    _ActionItem(
      ChatComposerAction.gallery,
      Icons.photo_library_rounded,
      '相册',
      Color(0xFF3964B5),
    ),
    _ActionItem(
      ChatComposerAction.capture,
      Icons.photo_camera_rounded,
      '拍摄',
      Color(0xFFB65232),
    ),
    _ActionItem(ChatComposerAction.videoCall, Icons.videocam_rounded, '视频通话'),
    _ActionItem(ChatComposerAction.voiceCall, Icons.call_rounded, '语音通话'),
    _ActionItem(
      ChatComposerAction.transfer,
      Icons.currency_exchange_rounded,
      '转账',
      Color(0xFF007D66),
    ),
    _ActionItem(ChatComposerAction.location, Icons.location_on_rounded, '位置'),
    _ActionItem(
      ChatComposerAction.file,
      Icons.insert_drive_file_rounded,
      '文件',
      Color(0xFF906320),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final items = [
      for (final item in _items)
        if (!(isGroup && item.action == ChatComposerAction.transfer)) item,
    ];
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      key: const ValueKey('chat-composer-action-panel'),
      color: colors.surface,
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          AppLayout.scaled(context, 18),
          AppLayout.scaled(context, 18),
          AppLayout.scaled(context, 18),
          AppLayout.scaled(context, 22),
        ),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 4,
          mainAxisExtent: AppLayout.scaled(context, 86),
          mainAxisSpacing: AppLayout.scaled(context, 12),
          crossAxisSpacing: AppLayout.scaled(context, 14),
        ),
        itemCount: items.length,
        itemBuilder: (context, index) => _ActionButton(
          item: items[index],
          iconBuilder: iconBuilder,
          onTap: () => onAction(items[index].action),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.item,
    required this.onTap,
    this.iconBuilder,
  });

  final _ActionItem item;
  final VoidCallback onTap;
  final ChatComposerActionIconBuilder? iconBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color =
        item.color ?? Color.lerp(colors.surface, colors.onSurface, 0.6)!;
    final iconSize = AppLayout.scaled(context, 25);
    final customIcon = iconBuilder?.call(context, item.action, color, iconSize);
    void activate() {
      if (!item.unavailable) {
        onTap();
        return;
      }
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('该功能尚未启用，敬请期待。')));
    }

    return Semantics(
      button: true,
      label: item.unavailable ? '${item.label}，尚未启用' : item.label,
      onTap: activate,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('chat-action-${item.action.name}'),
        borderRadius: BorderRadius.circular(AppLayout.scaled(context, 14)),
        onTap: activate,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: AppLayout.scaled(context, 56),
              height: AppLayout.scaled(context, 56),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(
                  AppLayout.scaled(context, 14),
                ),
                border: Border.all(color: color),
              ),
              alignment: Alignment.center,
              child:
                  customIcon ?? Icon(item.icon, size: iconSize, color: color),
            ),
            SizedBox(height: AppLayout.scaled(context, 6)),
            Text(
              item.label,
              maxLines: 1,
              style: TextStyle(
                color: color,
                fontSize: AppLayout.scaled(context, 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionItem {
  const _ActionItem(this.action, this.icon, this.label, [this.color]);

  final ChatComposerAction action;
  final IconData icon;
  final String label;
  final Color? color;
  bool get unavailable => color == null;
}

// 展示并切换聊天表情与贴纸选择面板。 / Display and switch the chat emoji and sticker selection panel.

enum ChatComposerPanel { none, expression, actions }

enum ChatExpressionTab { emoji, sticker }

/// 可复用的表情与贴纸面板；产品权益仍由宿主负责。 / Reusable emoji/sticker panel. Product entitlement remains a host concern.
class ChatExpressionPanel extends StatelessWidget {
  const ChatExpressionPanel({
    super.key,
    required this.controller,
    required this.selectedTab,
    required this.onTabChanged,
    required this.onStickerPick,
    required this.onSendText,
  });

  final TextEditingController controller;
  final ChatExpressionTab selectedTab;
  final ValueChanged<ChatExpressionTab> onTabChanged;
  final void Function(String packId, String stickerId) onStickerPick;
  final ValueChanged<String> onSendText;

  @override
  Widget build(BuildContext context) {
    final height = math.min(304.0, MediaQuery.sizeOf(context).height * 0.44);
    return SizedBox(
      key: const ValueKey('chat-expression-panel'),
      height: height,
      child: Column(
        children: [
          SizedBox(
            height: AppLayout.scaled(context, 42),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _tabButton(context, ChatExpressionTab.emoji, '表情'),
                SizedBox(width: AppLayout.scaled(context, 18)),
                _tabButton(context, ChatExpressionTab.sticker, '贴纸'),
              ],
            ),
          ),
          Expanded(
            child: selectedTab == ChatExpressionTab.emoji
                ? Column(
                    children: [
                      Expanded(
                        child: EmojiPicker(
                          key: const ValueKey('chat-emoji-picker'),
                          textEditingController: controller,
                          config: Config(
                            height: height - AppLayout.scaled(context, 90),
                            checkPlatformCompatibility: true,
                            emojiViewConfig: EmojiViewConfig(
                              columns: 8,
                              backgroundColor: AppTheme.surfaceCard,
                            ),
                            categoryViewConfig: CategoryViewConfig(
                              backgroundColor: AppTheme.surfaceCard,
                              indicatorColor: AppTheme.primary,
                              iconColorSelected: AppTheme.primary,
                              backspaceColor: AppTheme.primary,
                            ),
                            bottomActionBarConfig: const BottomActionBarConfig(
                              enabled: false,
                            ),
                          ),
                        ),
                      ),
                      _bottomActionBar(context),
                    ],
                  )
                : StickerPanel(
                    height: height - AppLayout.scaled(context, 42),
                    onPick: onStickerPick,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _bottomActionBar(BuildContext context) {
    return SizedBox(
      height: AppLayout.scaled(context, 48),
      child: ColoredBox(
        color: AppTheme.surfaceCard,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            BackspaceButton(
              key: const ValueKey('chat-emoji-backspace'),
              const Config(),
              () => _deleteText(deleteWord: false),
              () => _deleteText(deleteWord: true),
              AppTheme.textSecondary,
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, child) => IconButton(
                key: const ValueKey('chat-emoji-send'),
                tooltip: Language.of(context).uiSend,
                color: AppTheme.primary,
                disabledColor: AppTheme.textTertiary,
                onPressed: value.text.trim().isEmpty ? null : _sendDraft,
                icon: const Icon(Icons.send_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabButton(BuildContext context, ChatExpressionTab tab, String label) {
    final selected = selectedTab == tab;
    return TextButton(
      key: ValueKey('chat-expression-${tab.name}'),
      onPressed: () => onTabChanged(tab),
      child: Text(
        label,
        style: TextStyle(
          color: selected ? AppTheme.primary : AppTheme.textSecondary,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  void _deleteText({required bool deleteWord}) {
    final value = controller.value;
    final text = value.text;
    if (text.isEmpty) return;
    final selection = value.selection;
    final hasSelection = selection.isValid && !selection.isCollapsed;
    final start = hasSelection
        ? math.min(selection.start, selection.end)
        : (selection.isValid ? selection.extentOffset : text.length).clamp(
            0,
            text.length,
          );
    final end = hasSelection ? math.max(selection.start, selection.end) : start;
    if (hasSelection) {
      final next = text.replaceRange(start, end, '');
      controller.value = value.copyWith(
        text: next,
        selection: TextSelection.collapsed(offset: start),
        composing: TextRange.empty,
      );
      return;
    }
    if (start == 0) return;
    final before = text.substring(0, start);
    final retained = deleteWord
        ? before.replaceFirst(RegExp(r'(?:\s+|\S+\s*)$'), '')
        : before.characters.skipLast(1).toString();
    final next = '$retained${text.substring(start)}';
    controller.value = value.copyWith(
      text: next,
      selection: TextSelection.collapsed(offset: retained.length),
      composing: TextRange.empty,
    );
  }

  void _sendDraft() {
    final text = controller.text.trim();
    if (text.isEmpty) return;
    controller.clear();
    onSendText(text);
  }
}
