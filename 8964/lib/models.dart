// 帖子、作者、发布范围与媒体共用的数据模型。

import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_user/user.dart' show ProfilePresentation;

// 定义帖子、媒体、评论和信息流的原业务模型。 / Define the original business model of posts, media, comments and information flow.

// 定义广场分类、发布范围、帖子、媒体和发布阶段模型。 / Define the square classification, publication scope, post, media and release stage model.

/// 广场前端模型。 / Square front-end model.
///
/// 广场正文和媒体进入 R2，发布索引和内容哈希由服务端确认。 / The server confirms publication metadata and the content digest.
enum SquareFeedKind {
  recommended('推荐', 'recommended'),
  circle('公民圈', 'circle'),
  following('关注', 'following'),
  campaign('竞选', 'campaign'),
  // 内容型分类：服务端仍取推荐流（workerValue=recommended），前端按明确发布类型过滤。 / Content classification: The server still takes the recommended stream (workerValue=recommended), and the front-end filters according to the explicit release type.
  article('文章', 'recommended'),
  videos('视频', 'recommended'),
  notifications('互动', 'notifications');

  const SquareFeedKind(this.label, this.workerValue);

  final String label;
  final String workerValue;
}

/// 单条动态阅读范围；分类只决定候选内容，不替代权限。 / Single dynamic reading range; classification only determines the candidate content and does not replace the authority.
enum SquarePostVisibility {
  public('公开可见'),
  circle('公民圈可见'),
  profile('仅主页可见');

  const SquarePostVisibility(this.label);
  final String label;
  static SquarePostVisibility parse(Object? value) {
    for (final v in values) {
      if (v.name == value) return v;
    }
    throw const FormatException('post_visibility不合法');
  }
}

class SquareFeedPage {
  const SquareFeedPage({required this.posts, this.nextCursor});
  final List<SquarePost> posts;
  final String? nextCursor;
}

enum SquarePostCategory {
  normal('普通', 'normal'),
  campaign('竞选', 'campaign');

  const SquarePostCategory(this.label, this.workerValue);

  final String label;
  final String workerValue;
}

/// 用户在广场发布入口选择的唯一内容类型。 / The only content type selected by the user at the entrance of the square.
///
/// [SquarePostCategory] 是服务端按发布者身份派生的普通／竞选分类。 / [SquarePostCategory] is a general/election classification derived from the identity of the publisher of runtime, and the two are orthogonal;
/// 客户端只能选择本枚举，不能选择或伪造发布分类。 / The client can only select this enumeration, and cannot select or falsify the publication classification.
enum SquarePostType {
  document('公文', 'document'),
  article('文章', 'article'),
  video('视频', 'video');

  const SquarePostType(this.label, this.workerValue);

  final String label;
  final String workerValue;
}

enum SquareMediaKind {
  image('图片', 'image'),
  video('视频', 'video');

  const SquareMediaKind(this.label, this.workerValue);

  final String label;
  final String workerValue;
}

enum SquarePublishStage {
  idle('待发布'),
  signingIn('检查服务会话'),
  processingMedia('处理媒体'),
  preparingStorage('准备存储'),
  uploadingMedia('上传媒体'),
  completingStorage('确认存储'),
  confirmingPost('提交发布'),
  completed('已发布');

  const SquarePublishStage(this.label);

  final String label;
}

class SquareAuthor {
  const SquareAuthor({
    required this.accountId,
    this.cidNumber,
    this.userIdentity,
    this.displayName,
    this.avatarKey,
    this.cidLevel,
    this.memberLevel,
    this.membergateActive = false,
  });

  final String accountId;
  final String? cidNumber;
  final ServiceUserIdentity? userIdentity;
  final String? displayName;

  /// 作者头像对象键（profile.json 的 avatar_key）；缺失或读取失败时由 / The author's avatar object key (avatar_key of profile.json); missing or failed to read by
  /// ProfileAvatar 优先按永久 CID 稳定选择本地默认照片；纯访客才按账户兜底。 / ProfileAvatar selects a stable local default photo by permanent CID first; only unregistered guests fall back to their account.
  final String? avatarKey;

  /// 作者链上身份档：visitor/voting/candidate/null；无有效会员时用于徽章颜色。 / Identity file on the author chain: visitor/voting/candidate/null; used for badge color when there is no valid member.
  final String? cidLevel;

  /// 作者已购买会员档：freedom/democracy/spark/null；会员有效时用于徽章颜色。 / The author has purchased the membership file: freedom/democracy/spark/null; when the membership is valid, it is used for the badge color.
  final String? memberLevel;

  /// 作者会员是否有效。 / Whether the author's membership is valid.
  final bool membergateActive;

  bool get isCertified {
    final level = cidLevel;
    if (level != null) return level != 'visitor';
    return cidNumber != null && cidNumber!.isNotEmpty;
  }

  String get title {
    // 默认昵称稳定种子按身份主键 cid_number（与资料页/头像一致）；cid 缺失回落账户。 / The default nickname stable seed presses the identity primary key cid_number (consistent with the information page/avatar); cid is missing the return account.
    return ProfilePresentation.forIdentityKey(
      cidNumber ?? accountId,
    ).resolveDisplayName(publicName: displayName);
  }
}

class SquareMediaItem {
  const SquareMediaItem({
    required this.mediaKind,
    required this.url,
    this.previewUrl,
    this.byteSize,
    this.pixelWidth,
    this.pixelHeight,
    this.cidNumber,
    this.postId,
    this.mediaIndex,
  });

  final SquareMediaKind mediaKind;
  final String url;
  final String? previewUrl;
  final int? byteSize;

  /// 本地展示以内容槽位寻址数据库；不把数据库标识拼成远端URL。 / The local display addresses the database with the content slot; the database identification is not assembled into a remote URL.
  final String? cidNumber;
  final String? postId;
  final int? mediaIndex;
  bool get isLocal => cidNumber != null && postId != null && mediaIndex != null;

  /// 媒体原始像素宽/高（Worker LimitTicket 上传时落库并随 feed 回传）。 / Original media width and height in pixels, persisted by the Worker during a LimitTicket upload and returned with the feed.
  /// 广场卡片据此判横竖屏；缺失时按横屏兜底。 / Square cards use these dimensions to determine orientation; use landscape as the fallback if dimensions are missing.
  final int? pixelWidth;
  final int? pixelHeight;

  /// 竖屏 = 高严格大于宽；宽高缺失或非正数时按横屏处理。 / Vertical screen = height strictly greater than width; when the width and height are missing or not positive, it is treated as a horizontal screen.
  bool get isPortrait {
    final w = pixelWidth;
    final h = pixelHeight;
    if (w == null || h == null || w <= 0 || h <= 0) return false;
    return h > w;
  }
}

class SquareLocalMediaDraft {
  const SquareLocalMediaDraft({
    required this.mediaKind,
    required this.path,
    required this.fileName,
    required this.contentType,
    required this.byteSize,
    this.videoSecs,
    this.pixelWidth,
    this.pixelHeight,
    this.assetId,
    this.bodyHash,
  });

  final SquareMediaKind mediaKind;
  final String path;

  /// 持久化媒体的数据库标识；path 只允许作为本次处理/预览的可再生文件。 / Database identification of persistent media; path is only allowed as a renewable file for this processing/preview.
  final String? bodyHash;
  final String fileName;
  final String contentType;
  final int byteSize;
  final int? videoSecs;
  final int? pixelWidth;
  final int? pixelHeight;

  /// 设备相册 Photo Manager 的 `AssetEntity.id`；只用于本机重新选择时恢复勾选。 / `AssetEntity.id` of the device album Photo Manager; only used to restore check when re-selecting on the machine.
  final String? assetId;

  SquareLocalMediaDraft copyWith({String? assetId}) => SquareLocalMediaDraft(
    mediaKind: mediaKind,
    path: path,
    bodyHash: bodyHash,
    fileName: fileName,
    contentType: contentType,
    byteSize: byteSize,
    videoSecs: videoSecs,
    pixelWidth: pixelWidth,
    pixelHeight: pixelHeight,
    assetId: assetId ?? this.assetId,
  );

  String get fileExt {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    return fileName.substring(dot + 1).toLowerCase();
  }
}

/// 阅读侧文章段落：富文本在前，后面最多附属一个图集或视频。 / Reading side article paragraphs: the rich text is in the front, followed by an atlas or video at most.
final class ArticleContentSection {
  ArticleContentSection({
    required List<Map<String, Object?>> textDelta,
    List<int>? galleryMediaIndices,
    this.videoMediaIndex,
  }) : textDelta = List<Map<String, Object?>>.unmodifiable(textDelta),
       galleryMediaIndices = galleryMediaIndices == null
           ? null
           : List<int>.unmodifiable(galleryMediaIndices);

  final List<Map<String, Object?>> textDelta;
  final List<int>? galleryMediaIndices;
  final int? videoMediaIndex;
}

/// 只解析唯一 `content_sections`，旧平铺块不兼容。 / Only parse the only `content_sections`, and the old tile blocks are incompatible.
List<ArticleContentSection> parseArticleContentSections(Object? raw) {
  if (raw is! List) return const <ArticleContentSection>[];
  final out = <ArticleContentSection>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final rawDelta = item['text_delta'];
    if (rawDelta is! List || rawDelta.isEmpty) continue;
    final delta = <Map<String, Object?>>[];
    for (final operation in rawDelta) {
      if (operation is! Map || operation['insert'] is! String) {
        delta.clear();
        break;
      }
      delta.add(operation.map((key, value) => MapEntry(key.toString(), value)));
    }
    if (delta.isEmpty) continue;
    List<int>? galleryIndices;
    int? videoIndex;
    final rawIndices = item['gallery_media_indices'];
    if (rawIndices != null) {
      if (rawIndices is! List || rawIndices.isEmpty || rawIndices.length > 9) {
        continue;
      }
      final indices = <int>[];
      for (final rawIndex in rawIndices) {
        final index = rawIndex is int
            ? rawIndex
            : int.tryParse(rawIndex?.toString() ?? '');
        if (index == null || index <= 0) {
          indices.clear();
          break;
        }
        indices.add(index);
      }
      if (indices.isEmpty) continue;
      galleryIndices = indices;
    }
    final rawIndex = item['video_media_index'];
    if (rawIndex != null) {
      if (galleryIndices != null) continue;
      final index = rawIndex is int
          ? rawIndex
          : int.tryParse(rawIndex?.toString() ?? '');
      if (index == null || index <= 0) continue;
      videoIndex = index;
    }
    out.add(
      ArticleContentSection(
        textDelta: delta,
        galleryMediaIndices: galleryIndices,
        videoMediaIndex: videoIndex,
      ),
    );
  }
  return out;
}

class SquarePost {
  const SquarePost({
    required this.postId,
    required this.author,
    required this.postCategory,
    required this.postType,
    required this.text,
    required this.publishedAt,
    this.title,
    this.contentSections = const <ArticleContentSection>[],
    this.mediaItems = const <SquareMediaItem>[],
    this.contentHash,
    this.receiptId,
    this.chainBlock,
    this.campaignInstitutionCid,
    this.campaignPosition,
    this.isLocal = false,
    this.hasPublishedIdentity = false,
    this.postVisibility = SquarePostVisibility.public,
  });

  final String postId;

  /// 仅表示展示来源，不能用于写操作身份授权。 / It only indicates the display source and cannot be used for writing operation identity authorization.
  final bool isLocal;
  final bool hasPublishedIdentity;
  final SquareAuthor author;
  final SquarePostCategory postCategory;
  final SquarePostVisibility postVisibility;

  /// 用户选择的发布类型；普通／竞选分类由服务端派生。 / The release type selected by the user; the general/campaign classification is independently derived from runtime.
  final SquarePostType postType;

  /// 文章标题；公文和视频为空。 / The title of the article; the official document and video are empty.
  final String? title;

  /// 文章正文段落（富文本 + 可选媒体）；公文和视频为空。 / Article body paragraphs (rich text + optional media); official documents and videos are empty.
  final List<ArticleContentSection> contentSections;

  final String text;
  final DateTime publishedAt;
  final List<SquareMediaItem> mediaItems;
  final String? contentHash;
  final String? receiptId;
  final int? chainBlock;

  // 竞选目标（待公民身份上链完成后由 Worker 回填与校验）：竞选哪个机构的哪个岗位。 / Campaign goal (after the completion of the citizenship on-chain, it will be backfilled and verified by Worker): which position in which institution to run for.
  // 公民 CID 复用 author.cid_number。 / Citizen CID reuses author.cid_number.

  /// 竞选目标机构 CID（预留，暂不入 UI）。 / Campaign target agency CID (retale, temporarily not included in UI).
  final String? campaignInstitutionCid;

  /// 竞选目标岗位；竞选卡头部有值时展示（如"市长候选人"），Worker 暂未回传则为空只显时间。 / The target position of the campaign; it is displayed when the head of the campaign card is valuable (such as "mayor candidate"), and if the Worker is not returned for the time being, it is empty and only the time is displayed.
  final String? campaignPosition;
}

/// 服务端发布回执。正文和媒体仍使用本次已保存的原始清单。
class SquarePublishReceipt {
  const SquarePublishReceipt({
    required this.postId,
    required this.owner,
    required this.contentHash,
    required this.postCategory,
    required this.postType,
    required this.postVisibility,
    required this.publishedAt,
    required this.storageUntil,
  });

  final String postId;
  final ServiceUserIdentity owner;
  final String contentHash;
  final SquarePostCategory postCategory;
  final SquarePostType postType;
  final SquarePostVisibility postVisibility;
  final int publishedAt;
  final int storageUntil;
}

/// 评论/回复唯一客户端模型；已删除正文必须为空，坏响应不能冒充空评论列表。 / Comment/reply unique client model; the deleted body must be empty, and bad responses cannot be impersonated as an empty comment list.
class SquareComment {
  const SquareComment({
    required this.commentId,
    required this.postId,
    required this.authorCid,
    required this.replyText,
    required this.replyState,
    required this.displayName,
    required this.createdAt,
    this.replyTo,
  });
  final int createdAt;
  final String commentId, postId, authorCid, replyText, replyState, displayName;
  final String? replyTo;
  factory SquareComment.fromJson(Map<String, dynamic> value) {
    for (final key in [
      'comment_id',
      'post_id',
      'cid_number',
      'reply_text',
      'reply_state',
    ]) {
      if (value[key] is! String) throw const FormatException('评论响应字段无效');
    }
    if (value['created_at'] is! int ||
        (value['created_at'] as int) <= 0 ||
        !['active', 'deleted'].contains(value['reply_state']) ||
        (value['reply_state'] == 'deleted' && value['reply_text'] != '') ||
        (value['reply_text'] as String).runes.length > 2000) {
      throw const FormatException('评论响应无效');
    }
    return SquareComment(
      commentId: value['comment_id'] as String,
      postId: value['post_id'] as String,
      authorCid: value['cid_number'] as String,
      replyText: value['reply_text'] as String,
      replyState: value['reply_state'] as String,
      displayName: (value['display_name'] as String?) ?? '',
      createdAt: value['created_at'] as int,
      replyTo: value['reply_to'] as String?,
    );
  }
  Map<String, Object?> toJson() => {
    'comment_id': commentId,
    'post_id': postId,
    'cid_number': authorCid,
    'reply_text': replyText,
    'reply_state': replyState,
    'display_name': displayName,
    'created_at': createdAt,
    'reply_to': replyTo,
  };
}
