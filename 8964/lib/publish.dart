// 发布菜单、统一发布页与服务端发布编排。

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareApiException, SquareSession;
import 'package:citizen_square/article.dart';
import 'package:citizen_square/draft.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart' as social_store show Publish;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_square/api.dart'
    show SquareContentClient, SquarePublicationService;
import 'package:citizen_user/user.dart' show CurrentUserContext;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show SquareIdentityService, SquareIdentityState;
import 'package:citizen_user/user.dart'
    show CitizenProfileCache, CitizenProfileMediaCache;
import 'package:citizen_user/user.dart' show ProfileAvatar;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart'
    show SquareMembershipState, SubscriptionService;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

class SquarePublishException implements Exception {
  const SquarePublishException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SquarePublishResult {
  const SquarePublishResult({required this.post, this.completionWarning});

  final SquarePost post;
  final String? completionWarning;
}

class SquarePublishService {
  SquarePublishService({
    required SquareContentUploader uploadService,
    SquarePublicationService? publicationService,
    SquarePostDeleteCoordinator? postDeletionCoordinator,
    SquareLocalPostWriter? localPostWriter,
  }) : _uploadService = uploadService,
       _publicationService = publicationService ?? SquareContentClient(),
       _postDeletionCoordinator =
           postDeletionCoordinator ?? SquarePostDeletionCoordinator(),
       _localPostWriter = localPostWriter ?? const SquarePostStore();

  final SquareContentUploader _uploadService;
  final SquarePublicationService _publicationService;
  final SquarePostDeleteCoordinator _postDeletionCoordinator;
  final SquareLocalPostWriter _localPostWriter;
  static const _postStore = SquarePostStore();
  static final _inFlight =
      <
        (ServiceUserIdentity, String),
        ({SquareSession session, Future<SquarePublishResult> result})
      >{};

  Future<void> cancelMediaProcessing() async {
    final uploader = _uploadService;
    if (uploader is SquareMediaProcessingController) {
      await (uploader as SquareMediaProcessingController)
          .cancelMediaProcessing();
    }
  }

  Future<SquarePublishResult> publish({
    required SquareSession session,
    required String draftId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    String? title,
    List<Map<String, Object?>>? contentSections,
    String? replaceId,
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    await _requireCurrent(session);
    final key = (session.userIdentity, draftId);
    final pending = _inFlight[key];
    if (pending != null) {
      if (pending.session.sessionToken != session.sessionToken ||
          pending.session.deviceId != session.deviceId) {
        throw const SquarePublishException('原发布正在结束，请使用当前会话重试');
      }
      return pending.result;
    }
    final publication = _publish(
      session: session,
      draftId: draftId,
      postType: postType,
      postVisibility: postVisibility,
      text: text,
      mediaDrafts: mediaDrafts,
      title: title,
      contentSections: contentSections,
      replaceId: replaceId,
      onStage: onStage,
    );
    _inFlight[key] = (session: session, result: publication);
    try {
      return await publication;
    } finally {
      if (identical(_inFlight[key]?.result, publication)) _inFlight.remove(key);
    }
  }

  Future<SquarePublishResult> _publish({
    required SquareSession session,
    required String draftId,
    required SquarePostType postType,
    required SquarePostVisibility postVisibility,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    required String? title,
    required List<Map<String, Object?>>? contentSections,
    required String? replaceId,
    required void Function(SquarePublishStage stage)? onStage,
  }) async {
    final owner = session.userIdentity;
    final pending = await _postStore.readPublication(
      owner.cidNumber,
      draftId,
      owner: owner,
    );
    await _requireCurrent(session);
    if (pending?.jobState == 'confirmed') {
      return _complete(pending!, session, onStage);
    }

    late final social_store.Publish row;
    late final SquarePublishReceipt receipt;
    social_store.Publish? saved;
    try {
      if (pending == null) {
        final trimmed = text.trim();
        if (trimmed.isEmpty && mediaDrafts.isEmpty) {
          throw const SquarePublishException('发布内容不能为空');
        }
        final prepared = await _uploadService.preparePostContent(
          accountId: session.accountId,
          postType: postType,
          postVisibility: postVisibility,
          text: trimmed,
          mediaDrafts: mediaDrafts,
          sessionForAccount: (_) async => session,
          title: title,
          contentSections: contentSections,
          onStage: onStage,
        );
        try {
          await _requireCurrent(session);
          _verifyPrepared(prepared, session, postVisibility);
          row = social_store.Publish()
            ..cidNumber = owner.cidNumber
            ..chainId = owner.chainId
            ..genesisHash = owner.genesisHash
            ..draftId = draftId
            ..accountId = session.accountId
            ..postId = prepared.postId
            ..postType = postType.workerValue
            ..postVisibility = postVisibility.name
            ..contentHash = prepared.contentHash
            ..receiptId = prepared.postId
            ..uploadId = prepared.postId
            ..manifestBytes = prepared.manifestBytes
            ..jobState = 'prepared'
            ..replaceId = replaceId;
          await _postStore.savePublication(
            row,
            references: prepared.mediaReferences,
          );
          saved = row;
          await _upload(row, prepared, session, onStage);
        } finally {
          await prepared.deleteTemporaryMedia();
        }
      } else {
        row = pending;
        saved = row;
        if (row.jobState == 'prepared') {
          await _resumeUpload(row, session, onStage);
        }
      }

      onStage?.call(SquarePublishStage.confirmingPost);
      await _requireCurrent(session);
      try {
        receipt = await _publicationService.publishPost(
          session: session,
          postId: row.postId,
        );
      } on SquareApiException catch (error) {
        if (error.errorCode != 'post_not_ready') rethrow;
        // 档位变化或素材未就绪时，复核原上传，再以同一发布 ID 提交一次。
        await _resumeUpload(row, session, onStage);
        await _requireCurrent(session);
        onStage?.call(SquarePublishStage.confirmingPost);
        receipt = await _publicationService.publishPost(
          session: session,
          postId: row.postId,
        );
      }
    } on SquareApiException catch (error) {
      if (error.errorCode == 'post_publication_expired' && saved != null) {
        await _requireCurrent(session);
        await _postStore.discardPublication(
          owner.cidNumber,
          draftId,
          saved.postId,
          owner: owner,
          definitiveFailure: true,
        );
      }
      rethrow;
    }
    await _requireCurrent(session);
    if (receipt.postId != row.postId ||
        receipt.owner != owner ||
        receipt.contentHash != row.contentHash ||
        receipt.postType.workerValue != row.postType ||
        receipt.postVisibility.name != row.postVisibility) {
      throw const SquarePublishException('远端确认与本机发布记录不一致');
    }
    row
      ..jobState = 'confirmed'
      ..postCategory = receipt.postCategory.workerValue
      ..publishedAt = receipt.publishedAt
      ..storageUntil = receipt.storageUntil;
    try {
      await _postStore.savePublication(row);
    } catch (error) {
      AppLog.d('[SquarePublishService] save receipt pending: $error');
      final local = SquarePostStore.confirmedPublication(row);
      return SquarePublishResult(
        post: const SquareLocalPostPresenter().present(local).post,
        completionWarning: '内容已发布，本地收尾尚未完成；请从草稿重试恢复',
      );
    }
    return _complete(row, session, onStage);
  }

  Future<void> _resumeUpload(
    social_store.Publish row,
    SquareSession session,
    void Function(SquarePublishStage)? onStage,
  ) async {
    final visibility = SquarePostVisibility.parse(row.postVisibility);
    final prepared = await _uploadService.resumePreparedContent(
      session,
      row.postId,
      row.contentHash,
      Uint8List.fromList(row.manifestBytes),
      visibility,
    );
    _verifyPrepared(prepared, session, visibility);
    await _upload(row, prepared, session, onStage);
  }

  Future<void> _upload(
    social_store.Publish row,
    SquarePreparedContent prepared,
    SquareSession session,
    void Function(SquarePublishStage)? onStage,
  ) async {
    await _requireCurrent(session);
    final uploaded = await _uploadService.uploadPreparedContent(
      prepared,
      onStage: onStage,
    );
    await _requireCurrent(session);
    if (uploaded.session.userIdentity != session.userIdentity ||
        uploaded.postId != row.postId ||
        uploaded.contentHash != row.contentHash) {
      throw const SquarePublishException('上传结果与本机发布记录不一致');
    }
    if (row.jobState == 'prepared') {
      row.jobState = 'uploaded';
      await _postStore.savePublication(row);
    }
  }

  static void _verifyPrepared(
    SquarePreparedContent prepared,
    SquareSession session,
    SquarePostVisibility visibility,
  ) {
    if (prepared.session.userIdentity != session.userIdentity ||
        prepared.session.sessionToken != session.sessionToken ||
        prepared.postVisibility != visibility) {
      throw const SquarePublishException('发布准备与当前会话或范围不一致');
    }
  }

  static Future<void> _requireCurrent(SquareSession session) async {
    await session.validateCurrent();
    if (!session.isUsable || !session.userIdentity.isValid) {
      throw const SquarePublishException('当前公民服务会话不可用');
    }
  }

  Future<SquarePublishResult> _complete(
    social_store.Publish row,
    SquareSession session,
    void Function(SquarePublishStage)? onStage,
  ) async {
    await _requireCurrent(session);
    final local = SquarePostStore.confirmedPublication(row);
    final warning = await _finishLocal(row);
    final cleanup = warning == null
        ? await _deleteReplacedPostAfterSuccess(
            session: session,
            newPostId: row.postId,
            replaceId: row.replaceId,
          )
        : null;
    await _requireCurrent(session);
    onStage?.call(SquarePublishStage.completed);
    final warnings = <String>[?warning, ?cleanup];
    return SquarePublishResult(
      post: const SquareLocalPostPresenter().present(local).post,
      completionWarning: warnings.isEmpty ? null : warnings.join('\n'),
    );
  }

  Future<String?> _finishLocal(social_store.Publish row) async {
    try {
      await _localPostWriter.save(
        SquarePostStore.confirmedPublication(row),
        draftId: row.draftId,
      );
    } catch (_) {
      return '内容已发布，本地收尾尚未完成；请从草稿重试恢复，不会重复发布';
    }
    try {
      await SquareComposeDraftStore.instance.retryPendingFileCleanup(
        cidNumber: row.cidNumber,
      );
      return null;
    } catch (_) {
      return '内容已发布并保存在数据库，临时媒体文件仍待清理';
    }
  }

  Future<String?> _deleteReplacedPostAfterSuccess({
    required SquareSession session,
    required String newPostId,
    required String? replaceId,
  }) async {
    final oldPostId = replaceId?.trim();
    if (oldPostId == null || oldPostId.isEmpty || oldPostId == newPostId) {
      return null;
    }
    try {
      // 修改视为重新发布：新帖成功后再清旧帖，避免发布失败导致原内容丢失。 / Modifying is considered a repost: delete old posts after a new post is successfully published to avoid losing the original content due to a failed post.
      await _postDeletionCoordinator.delete(
        session: session,
        cidNumber: session.cidNumber,
        postId: oldPostId,
      );
      return null;
    } catch (error) {
      final message = '新内容已发布，但旧内容清理失败：${_messageOf(error)}';
      AppLog.d('[SquarePublishService] $message');
      return message;
    }
  }

  static String _messageOf(Object error) {
    if (error is SquarePublishException) return error.message;
    if (error is SquareApiException) return error.message;
    return error.toString();
  }
}

// 编辑公文和视频正文，保留原快照收集合同。 / Edit the official documents and video text, and retain the original snapshot collection.

// 编辑最多300字和9张图片的公文，校验非空内容。 / Edit a document with up to 300 characters and 9 pictures, and check the non-empty content.

const int documentTextMax = 300;
const int documentMaxImages = 9;

/// 公文编辑器：只允许纯文字、纯图片或图文，不接收视频。 / Document editor: only allows pure text, pure pictures or text and pictures, and does not accept videos.
class SquareDocumentComposeBody extends StatefulWidget {
  const SquareDocumentComposeBody({
    super.key,
    this.initialText,
    this.initialMedia = const <SquareLocalMediaDraft>[],
    this.onChanged,
    this.persistMedia,
    this.mediaPicker = const DeviceComposeMediaPicker(),
    this.mediaDraftBuilder = buildSquareMediaDraft,
    this.onMediaCountChanged,
  });

  final String? initialText;
  final List<SquareLocalMediaDraft> initialMedia;
  final VoidCallback? onChanged;
  final ComposeMediaPersistor? persistMedia;
  final ComposeMediaPicker mediaPicker;
  final SquareMediaDraftBuilder mediaDraftBuilder;
  final ValueChanged<int>? onMediaCountChanged;

  @override
  State<SquareDocumentComposeBody> createState() =>
      SquareDocumentComposeBodyState();
}

class SquareDocumentComposeBodyState extends State<SquareDocumentComposeBody>
    implements ComposeBodyCollector {
  final TextEditingController _text = TextEditingController();
  final List<SquareLocalMediaDraft> _media = [];

  @override
  void initState() {
    super.initState();
    _text.text = widget.initialText ?? '';
    _media.addAll(
      widget.initialMedia.where(
        (item) => item.mediaKind == SquareMediaKind.image,
      ),
    );
    _text.addListener(() => widget.onChanged?.call());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onMediaCountChanged?.call(_media.length);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void restore(SquareComposeDraft draft) {
    if (draft.postType != SquarePostType.document ||
        draft.media.any((item) => item.mediaKind != SquareMediaKind.image)) {
      throw const FormatException('公文草稿类型或媒体不合法');
    }
    setState(() {
      _text.text = draft.text;
      _media
        ..clear()
        ..addAll(draft.media);
    });
    widget.onMediaCountChanged?.call(_media.length);
  }

  @override
  bool get isContentValid {
    final text = _text.text.trim();
    return text.runes.length <= documentTextMax &&
        _media.length <= documentMaxImages &&
        _media.every((item) => item.mediaKind == SquareMediaKind.image) &&
        (text.isNotEmpty || _media.isNotEmpty);
  }

  @override
  ComposePayload collect() {
    final text = _text.text.trim();
    if (text.runes.length > documentTextMax) {
      return const ComposePayload.invalid('公文文字不能超过300字');
    }
    if (_media.length > documentMaxImages) {
      return const ComposePayload.invalid('公文图片不能超过9张');
    }
    if (_media.any((item) => item.mediaKind != SquareMediaKind.image)) {
      return const ComposePayload.invalid('公文只能使用图片');
    }
    if (text.isEmpty && _media.isEmpty) {
      return const ComposePayload.invalid('公文内容不能为空');
    }
    return ComposePayload.ok(
      text: text,
      mediaDrafts: List<SquareLocalMediaDraft>.unmodifiable(_media),
    );
  }

  @override
  ComposeSnapshot snapshot() => ComposeSnapshot(
    text: _text.text,
    media: List<SquareLocalMediaDraft>.of(_media),
  );

  Future<void> pickImages() async {
    final remaining = documentMaxImages - _media.length;
    if (remaining <= 0) return;
    // 选择器与落盘逻辑都按剩余数量截断，避免平台实现忽略 limit 时突破 9 张。 / The selector and the landing logic both cut off based on the remaining quantity, avoiding the platform from breaking through 9 cards when ignoring the limit.
    final images = await widget.mediaPicker.pickImages(context, remaining);
    if (images.isEmpty || !mounted) return;
    final next = <SquareLocalMediaDraft>[];
    for (final image in images.take(remaining)) {
      var draft = await widget.mediaDraftBuilder(image, SquareMediaKind.image);
      final persist = widget.persistMedia;
      if (persist != null) draft = await persist(draft);
      next.add(draft);
    }
    if (!mounted) return;
    setState(() {
      _media.addAll(next);
    });
    widget.onMediaCountChanged?.call(_media.length);
    widget.onChanged?.call();
  }

  void _remove(int index) {
    setState(() => _media.removeAt(index));
    widget.onMediaCountChanged?.call(_media.length);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        TextField(
          key: const ValueKey('document-text-field'),
          controller: _text,
          minLines: 5,
          maxLines: 10,
          maxLength: documentTextMax,
          decoration: InputDecoration(
            hintText: Language.of(context).uiWriteYourOfficialDocument,
          ),
        ),
        if (_media.isNotEmpty) ...[
          SizedBox(height: AppLayout.scaled(context, 10)),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _media.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: AppLayout.scaled(context, 6),
              mainAxisSpacing: AppLayout.scaled(context, 6),
            ),
            itemBuilder: (context, index) => ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    File(_media[index].path),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: AppTheme.surfaceElevated,
                      child: Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          color: AppTheme.textTertiary,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 3,
                    right: 3,
                    child: ComposeMediaRemoveButton(
                      tooltip: '删除图片',
                      onPressed: () => _remove(index),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// 编辑单个视频及最多300字配文，并校验必需视频。 / Edit a single video and up to 300-character caption, and verify the required video.

const int videoTextMax = 300;

/// 视频编辑器：固定一个视频，可附带最多300字配文，不接受图片。 / Video editor: Fixed a video, with a maximum of 300-character caption, no pictures are accepted.
class SquareVideoComposeBody extends StatefulWidget {
  const SquareVideoComposeBody({
    super.key,
    this.initialText,
    this.initialMedia = const <SquareLocalMediaDraft>[],
    this.onChanged,
    this.persistMedia,
    this.imagePicker,
    this.mediaDraftBuilder = buildSquareMediaDraft,
    this.onVideoChanged,
  });

  final String? initialText;
  final List<SquareLocalMediaDraft> initialMedia;
  final VoidCallback? onChanged;
  final ComposeMediaPersistor? persistMedia;
  final ImagePicker? imagePicker;
  final SquareMediaDraftBuilder mediaDraftBuilder;
  final ValueChanged<SquareLocalMediaDraft?>? onVideoChanged;

  @override
  State<SquareVideoComposeBody> createState() => SquareVideoComposeBodyState();
}

class SquareVideoComposeBodyState extends State<SquareVideoComposeBody>
    implements ComposeBodyCollector {
  final TextEditingController _text = TextEditingController();
  late final ImagePicker _picker;
  SquareLocalMediaDraft? _video;

  @override
  void initState() {
    super.initState();
    _picker = widget.imagePicker ?? ImagePicker();
    _text.text = widget.initialText ?? '';
    if (widget.initialMedia.length == 1 &&
        widget.initialMedia.single.mediaKind == SquareMediaKind.video) {
      _video = widget.initialMedia.single;
    }
    _text.addListener(() => widget.onChanged?.call());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onVideoChanged?.call(_video);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void restore(SquareComposeDraft draft) {
    if (draft.postType != SquarePostType.video ||
        draft.media.length != 1 ||
        draft.media.single.mediaKind != SquareMediaKind.video) {
      throw const FormatException('视频草稿类型或媒体不合法');
    }
    setState(() {
      _text.text = draft.text;
      _video = draft.media.single;
    });
    widget.onVideoChanged?.call(_video);
  }

  @override
  bool get isContentValid {
    final video = _video;
    return _text.text.trim().runes.length <= videoTextMax &&
        video != null &&
        video.mediaKind == SquareMediaKind.video;
  }

  @override
  ComposePayload collect() {
    final text = _text.text.trim();
    if (text.runes.length > videoTextMax) {
      return const ComposePayload.invalid('视频配文不能超过300字');
    }
    final video = _video;
    if (video == null || video.mediaKind != SquareMediaKind.video) {
      return const ComposePayload.invalid('请选择1个视频');
    }
    return ComposePayload.ok(text: text, mediaDrafts: [video]);
  }

  @override
  ComposeSnapshot snapshot() =>
      ComposeSnapshot(text: _text.text, media: [?_video]);

  Future<void> pickVideo() async {
    final file = await _picker.pickVideo(source: ImageSource.gallery);
    if (file == null || !mounted) return;
    var draft = await widget.mediaDraftBuilder(file, SquareMediaKind.video);
    final persist = widget.persistMedia;
    if (persist != null) draft = await persist(draft);
    if (!mounted) return;
    setState(() => _video = draft);
    widget.onVideoChanged?.call(_video);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        TextField(
          key: const ValueKey('video-text-field'),
          controller: _text,
          minLines: 4,
          maxLines: 8,
          maxLength: videoTextMax,
          decoration: InputDecoration(
            hintText: Language.of(context).uiAddVideoCaptions,
          ),
        ),
        SizedBox(height: AppLayout.scaled(context, 12)),
        if (video != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ComposeLocalVideoPreview(
                    key: const ValueKey('video-local-preview'),
                    path: video.path,
                    interactive: true,
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: ComposeMediaRemoveButton(
                      tooltip: '删除视频',
                      onPressed: () {
                        setState(() => _video = null);
                        widget.onVideoChanged?.call(null);
                        widget.onChanged?.call();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// 装配统一发布页面及原正文收集合同。 / Uniformly publish the configuration and collect the original text on the unified release page.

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
  ServiceUserIdentity? get owner => identity?.userIdentity;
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
  final _subscriptions = SubscriptionService();
  late Future<SquareIdentityState> _identityFuture;
  late Future<SquareMembershipState?> _membershipFuture;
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
          (old.userIdentity != null || identity.userIdentity != null
              ? old.userIdentity == identity.userIdentity
              : (old.cidNumber?.isNotEmpty == true
                    ? old.cidNumber == identity.cidNumber
                    : old.accountId == identity.accountId));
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
    // 会员快照只更新头像徽章，不占用编辑或准备发布的流程。
    _membershipFuture = _identityFuture.then((identity) {
      final user = identity.userIdentity;
      if (!mounted ||
          generation != _identityGeneration ||
          user == null ||
          !user.isValid ||
          user.cidNumber != identity.cidNumber ||
          !identity.hasWallet) {
        return null;
      }
      return _subscriptions.readDisplay(user, identity.accountId);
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
        owner: draft.owner,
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
                    membership: _membershipFuture,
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
              owner: draft?.owner,
              postType: draft!.type,
              store: draft.store,
            );
          },
        ),
      ),
    );
    if (selected == null || !mounted || _changingIdentity) return;
    final owner = _draft;
    if (selected.cidNumber != owner.cid ||
        selected.owner != owner.owner ||
        selected.postType != owner.type) {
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
      owner: owner.owner,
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
    final api = context.read<SquareContentClient?>() ?? SquareContentClient();
    final created = SquarePublishService(
      publicationService: api,
      uploadService: SquareUploadService(apiClient: api),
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
    ServiceUserIdentity? owner;
    try {
      await _saveChain;
      if (!_current(draft) ||
          _changingIdentity ||
          draft.identity?.accountId != identity.accountId) {
        throw StateError('发布身份已变化');
      }
      var session = await sessions.ensureContactSession();
      owner = session?.userIdentity;
      if (session == null ||
          session.accountId != identity.accountId ||
          session.cidNumber != identity.cidNumber ||
          (identity.userIdentity != null &&
              session.userIdentity != identity.userIdentity)) {
        throw const SquarePublishException('请先恢复当前公民服务会话');
      }
      final cid = session.cidNumber;
      final pending = await const SquarePostStore().readPublication(
        cid,
        draft.id,
        owner: owner,
      );
      if (pending == null && session.localMembergate == null) {
        final refreshed = await sessions.refreshContactSession();
        if (refreshed == null ||
            refreshed.accountId != session.accountId ||
            refreshed.userIdentity != owner) {
          throw const SquarePublishException('请先恢复当前公民服务会话');
        }
        session = refreshed;
      }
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
        session: session,
        postType: draft.type,
        postVisibility: draft.visibility,
        text: payload.text,
        title: payload.title,
        contentSections: payload.contentSections,
        mediaDrafts: payload.mediaDrafts,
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
      if (cid != null && owner != null) {
        try {
          final pending = await const SquarePostStore().readPublication(
            cid,
            draft.id,
            owner: owner,
          );
          draft.recovering = pending != null;
          if (mounted && _current(draft)) setState(() {});
        } on SquarePostStoreException {
          // 保留原记录及原错误，由用户显式恢复。
        }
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
    required this.membership,
    required this.avatarPath,
    required this.avatarSet,
    required this.mediaAction,
    required this.visibility,
    required this.onVisibility,
  });

  final SquareIdentityState identity;
  final Future<SquareMembershipState?> membership;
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
            FutureBuilder<SquareMembershipState?>(
              future: membership,
              builder: (context, snapshot) {
                final display = snapshot.connectionState == ConnectionState.done
                    ? snapshot.data
                    : null;
                return ProfileAvatar(
                  key: const ValueKey('compose-user-avatar'),
                  imagePath: avatarPath,
                  userImageSet: avatarSet,
                  size: 40,
                  seed: identity.cidNumber ?? identity.accountId,
                  borderRadius: 20,
                  cidLevel: identity.cidLevel,
                  memberAccountId: identity.accountId,
                  memberLevel: display?.memberLevel,
                  membergateActive: display?.displayActive == true,
                  membershipKnown: identity.isCertified,
                  watchChain: false,
                );
              },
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

/// 右下角发布按钮的三项等半径圆弧菜单；只管理本地动画和类型导航， / The three-item radius arc menu in the publish button in the bottom right corner; only manages local animations and type navigation,
/// 不触发任何网络或链读取。 / Does not trigger any network or chain read.
class SquarePublishMenu extends StatefulWidget {
  const SquarePublishMenu({
    super.key,
    required this.enabled,
    required this.expanded,
    this.onToggle,
    this.onSelected,
  }) : assert(!enabled || (onToggle != null && onSelected != null));

  final bool enabled;
  final bool expanded;
  final VoidCallback? onToggle;
  final ValueChanged<SquarePostType>? onSelected;

  static const _duration = Duration(milliseconds: 220);

  @override
  State<SquarePublishMenu> createState() => _SquarePublishMenuState();
}

class _SquarePublishMenuState extends State<SquarePublishMenu> {
  bool _itemsVisible = false;

  @override
  void initState() {
    super.initState();
    _itemsVisible = widget.enabled && widget.expanded;
  }

  @override
  void didUpdateWidget(covariant SquarePublishMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _itemsVisible = false;
      return;
    }
    if (widget.expanded) {
      // 本轮 build 会立即把入口挂回主按钮位置，再沿圆弧展开。 / This round of build will immediately hang the entrance back to the main button position and then unfold along the arc.
      _itemsVisible = true;
      return;
    }
    if (oldWidget.expanded) {
      // 先播放归位/淡出动画，结束后再移出命中测试与语义树。 / First play the return/fade animation, then move out of the hit test and semantic tree after that.
      Future<void>.delayed(SquarePublishMenu._duration, () {
        if (!mounted || widget.expanded) return;
        setState(() => _itemsVisible = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = AppLayout.scaled(context, 190);
    final mainSize = AppLayout.scaled(context, 56);
    final itemSize = AppLayout.scaled(context, 46);
    final radius = AppLayout.scaled(context, 100);
    final origin = size - mainSize / 2;
    final labelGap = AppLayout.scaled(context, 2);
    final labelSize = AppLayout.scaled(context, 12);
    // 公文入口的完整下缘包含文字；圆弧整体上移同等高度后，其完整下边距才与 / The complete lower edge of the official document entrance contains the text; after the whole arc moves up to the same height, its complete lower margin is
    // 视频圆形入口的右边距一致。三个圆心仍使用同一虚拟圆心和标准等分角度。 / The distance from the right side of the video circular entrance is consistent. The three centers still use the same virtual center and standard equal-angle spacing.
    final arcOriginY = origin - labelGap - labelSize;
    const entries = <({SquarePostType postType, IconData icon})>[
      (postType: SquarePostType.document, icon: Icons.description_outlined),
      (postType: SquarePostType.article, icon: Icons.article_outlined),
      (postType: SquarePostType.video, icon: Icons.videocam_outlined),
    ];
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        // 水平端点的标签允许使用主按钮下方既有安全空白，圆心无需为避让文字偏离圆弧。 / The labels at the horizontal endpoints allow the use of existing safe space below the main button, with the center not needed to avoid the text from deviating from the arc.
        clipBehavior: Clip.none,
        children: [
          for (var index = 0; index < entries.length; index++)
            _item(
              context,
              postType: entries[index].postType,
              icon: entries[index].icon,
              // 标准四分之一圆弧按 0° / 45° / 90° 等分，两个相邻弦长必然相同。 / The standard quarter-circle is divided into 0° / 45° / 90° etc., and the lengths of two adjacent chords are necessarily equal.
              angleDegrees: 90 * index / (entries.length - 1),
              originX: origin,
              originY: arcOriginY,
              collapsedOrigin: origin,
              radius: radius,
              size: itemSize,
              labelGap: labelGap,
              labelSize: labelSize,
            ),
          Positioned(
            right: 0,
            bottom: 0,
            child: SizedBox(
              width: mainSize,
              height: mainSize,
              child: FloatingActionButton(
                key: const ValueKey('square-publish-main-button'),
                heroTag: 'square-publish-main',
                shape: const CircleBorder(),
                onPressed: widget.enabled ? widget.onToggle : null,
                tooltip: widget.expanded ? '收起发布菜单' : '发布',
                backgroundColor: widget.enabled
                    ? AppTheme.primary
                    : AppTheme.surfaceMuted,
                foregroundColor: widget.enabled
                    ? Colors.white
                    : AppTheme.textTertiary,
                child: AnimatedRotation(
                  turns: widget.expanded ? 0.125 : 0,
                  duration: SquarePublishMenu._duration,
                  child: Icon(
                    widget.expanded ? Icons.close : Icons.edit_rounded,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(
    BuildContext context, {
    required SquarePostType postType,
    required IconData icon,
    required double angleDegrees,
    required double originX,
    required double originY,
    required double collapsedOrigin,
    required double radius,
    required double size,
    required double labelGap,
    required double labelSize,
  }) {
    // 角度从主按钮正左方向向上递增；三个圆心到主按钮圆心的距离完全相同。 / The angle increases upwards from the left direction of the main button; the distance between the three centers and the center of the main button is exactly the same.
    final radians = angleDegrees * math.pi / 180;
    final left = originX - radius * math.cos(radians) - size / 2;
    final top = originY - radius * math.sin(radians) - size / 2;
    final collapsed = collapsedOrigin - size / 2;
    return AnimatedPositioned(
      duration: SquarePublishMenu._duration,
      curve: Curves.easeOutCubic,
      left: widget.expanded ? left : collapsed,
      top: widget.expanded ? top : collapsed,
      child: Offstage(
        offstage: !_itemsVisible,
        child: ExcludeSemantics(
          excluding: !widget.enabled || !widget.expanded,
          child: IgnorePointer(
            ignoring: !widget.enabled || !widget.expanded,
            child: AnimatedScale(
              duration: SquarePublishMenu._duration,
              scale: widget.expanded ? 1 : 0.72,
              child: AnimatedOpacity(
                duration: SquarePublishMenu._duration,
                opacity: widget.expanded ? 1 : 0,
                child: Semantics(
                  button: true,
                  label: '发布${postType.label}',
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Material(
                        key: ValueKey('square-publish-${postType.workerValue}'),
                        color: AppTheme.surfaceCard,
                        elevation: 3,
                        shadowColor: Colors.black26,
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: widget.enabled
                              ? () => widget.onSelected?.call(postType)
                              : null,
                          child: SizedBox(
                            width: size,
                            height: size,
                            child: Icon(
                              icon,
                              size: AppLayout.scaled(context, 22),
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: labelGap),
                      Text(
                        postType.label,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: labelSize,
                          height: 1,
                          fontWeight: FontWeight.w600,
                        ),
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
}
