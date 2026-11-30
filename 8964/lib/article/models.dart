// 定义文章块、图集和视频清单的原草稿模型。 / Define the original draft model for article blocks, image sets, and video lists.

import 'package:citizen_square/article/editor.dart';
import 'package:citizen_square/post/models.dart';

// 规范文章段落和关联媒体，校验并生成发布Manifest结构。 / Standardize article paragraphs and associated media, validate and generate a publish Manifest structure.

const int articleTitleMin = 10;
const int articleTitleMax = 50;
const int articleBodyMax = 30000;
const int articleSectionTextMin = 10;

/// 文章发布校验（纯函数，便于双端边界测试）。 / Article release verification (pure function, convenient for two-sided boundary testing).
String? articleValidationError({
  required String title,
  required bool hasCover,
  required String body,
}) {
  final titleLength = title.trim().runes.length;
  if (titleLength < articleTitleMin || titleLength > articleTitleMax) {
    return '标题需 $articleTitleMin–$articleTitleMax 字';
  }
  if (!hasCover) return '请选择 1 张首图';
  final trimmedBody = body.trim();
  if (trimmedBody.isEmpty) return '正文不能为空';
  if (trimmedBody.runes.length > articleBodyMax) {
    return '正文不能超过 $articleBodyMax 字';
  }
  return null;
}

sealed class ArticleDraftSectionMedia {
  const ArticleDraftSectionMedia();
}

final class ArticleDraftGallery extends ArticleDraftSectionMedia {
  ArticleDraftGallery(List<SquareLocalMediaDraft> drafts)
    : drafts = List<SquareLocalMediaDraft>.unmodifiable(drafts);

  final List<SquareLocalMediaDraft> drafts;
}

final class ArticleDraftVideo extends ArticleDraftSectionMedia {
  const ArticleDraftVideo(this.draft);
  final SquareLocalMediaDraft draft;
}

/// 一个文章段落始终包含富文本；媒体是该段落的可选附属内容。 / An article paragraph always contains rich text; media is optional supplementary content to the paragraph.
final class ArticleDraftSection {
  ArticleDraftSection({required Object delta, this.media})
    : delta = List<Map<String, Object?>>.unmodifiable(
        normalizeArticleDelta(delta),
      );

  final List<Map<String, Object?>> delta;
  final ArticleDraftSectionMedia? media;

  String get plainText => articleDeltaPlainText(delta);
}

class ArticleManifestParts {
  const ArticleManifestParts({
    required this.mediaDrafts,
    required this.contentSections,
    required this.text,
  });

  final List<SquareLocalMediaDraft> mediaDrafts;
  final List<Map<String, Object?>> contentSections;
  final String text;
}

/// 拍平首图和段落单元；每个段落先写 text_delta，再写可选媒体引用。 / Flatten the first image and paragraph units; each paragraph should first write text_delta, then write optional media citations.
ArticleManifestParts buildArticleManifest({
  required SquareLocalMediaDraft cover,
  required List<ArticleDraftSection> sections,
}) {
  final mediaDrafts = <SquareLocalMediaDraft>[cover];
  final contentSections = <Map<String, Object?>>[];
  final textParts = <String>[];
  for (final section in sections) {
    final plainText = section.plainText;
    if (plainText.isEmpty) continue;
    final encoded = <String, Object?>{'text_delta': section.delta};
    switch (section.media) {
      case ArticleDraftGallery(:final drafts):
        final indices = <int>[];
        for (final draft in drafts) {
          mediaDrafts.add(draft);
          indices.add(mediaDrafts.length - 1);
        }
        encoded['gallery_media_indices'] = indices;
      case ArticleDraftVideo(:final draft):
        mediaDrafts.add(draft);
        encoded['video_media_index'] = mediaDrafts.length - 1;
      case null:
        break;
    }
    contentSections.add(encoded);
    textParts.add(plainText);
  }
  return ArticleManifestParts(
    mediaDrafts: mediaDrafts,
    contentSections: contentSections,
    text: textParts.join('\n\n'),
  );
}
