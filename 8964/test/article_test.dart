import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import '../../user/test/member_fixtures.dart' show resourceAuthorizationFixture;

import 'dart:async';
import 'dart:convert';
import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/article.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/post.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/user.dart';
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../user/test/profile.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

// 验证富文本段落与图集视频关联及旧平铺结构拒绝。 / Verify the association of rich text paragraphs with the atlas video and the rejection of the old tile structure.

// 验证富文本段落与图集视频关联及旧平铺结构拒绝。 / Verify the association of rich text paragraphs with the atlas video and the rejection of the old tile structure.

SquareLocalMediaDraft _img(String name) => SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.image,
  path: '/tmp/$name',
  fileName: name,
  contentType: 'image/jpeg',
  byteSize: 100,
);

SquareLocalMediaDraft _videoArticleModels(String name) => SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.video,
  path: '/tmp/$name',
  fileName: name,
  contentType: 'video/mp4',
  byteSize: 200,
  videoSecs: 30,
);

List<Map<String, Object?>> _delta(String text) => [
  {'insert': text},
  const {'insert': '\n'},
];

void _registerArticleModels() {
  group('buildArticleManifest 段落拍平', () {
    test('富文本后关联图集并保留媒体索引', () {
      final cover = _img('cover.jpg');
      final a = _img('a.jpg');
      final b = _img('b.jpg');
      final parts = buildArticleManifest(
        cover: cover,
        sections: [
          ArticleDraftSection(
            delta: _delta('第一段正文内容满足十字'),
            media: ArticleDraftGallery([a, b]),
          ),
          ArticleDraftSection(delta: _delta('第二段正文内容满足十字')),
        ],
      );
      expect(parts.mediaDrafts, [cover, a, b]);
      expect(parts.contentSections.first['gallery_media_indices'], [1, 2]);
      expect(parts.contentSections.first['text_delta'], _delta('第一段正文内容满足十字'));
      expect(parts.text, '第一段正文内容满足十字\n\n第二段正文内容满足十字');
    });

    test('视频属于同一段落而不是独立块', () {
      final cover = _img('cover.jpg');
      final video = _videoArticleModels('body.mp4');
      final parts = buildArticleManifest(
        cover: cover,
        sections: [
          ArticleDraftSection(
            delta: _delta('视频前面的正文满足十字'),
            media: ArticleDraftVideo(video),
          ),
        ],
      );
      expect(parts.mediaDrafts, [cover, video]);
      expect(parts.contentSections.single['video_media_index'], 1);
    });
  });

  group('parseArticleContentSections', () {
    test('解析富文本与图集关系', () {
      final sections = parseArticleContentSections([
        {
          'text_delta': _delta('这是满足十个字的正文内容'),
          'gallery_media_indices': [2, 3],
        },
      ]);
      expect(sections.single.galleryMediaIndices, [2, 3]);
      expect(sections.single.textDelta, _delta('这是满足十个字的正文内容'));
    });

    test('拒绝同段图集和视频及旧平铺块', () {
      expect(
        parseArticleContentSections([
          {
            'text_delta': _delta('这是满足十个字的正文内容'),
            'gallery_media_indices': [1],
            'video_media_index': 2,
          },
        ]),
        isEmpty,
      );
      expect(
        parseArticleContentSections([
          {'t': 'text', 'text': '旧块'},
        ]),
        isEmpty,
      );
    });
  });
}

// 归并广场原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the merge square retains various source use cases, assertions and independent lifecycles.

// 验证规范Delta、字号和登记字体的真实只读渲染。 / Verify the real read-only rendering of Delta, font size and registered font.

void _registerArticleRichTextView() {
  testWidgets('字体真实登记名与消费者文本样式一致', (tester) async {
    final manifest =
        (jsonDecode(await rootBundle.loadString('FontManifest.json')) as List)
            .cast<Map>();
    for (final entry in {
      'kaiti': 'LXGWWenKaiLite',
      'jinglei': 'FZJingLeiS',
    }.entries) {
      final family = 'packages/citizen_assets/${entry.value}';
      expect(manifest.where((row) => row['family'] == family), hasLength(1));
      await tester.pumpWidget(
        TestLanguageApp(
          home: Scaffold(
            body: ArticleRichTextView(
              delta: [
                {
                  'insert': '字体正文',
                  'attributes': {'font': entry.key},
                },
                {'insert': '\n'},
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      final families = <String?>[];
      void collect(InlineSpan span) {
        if (span is TextSpan) {
          if (span.text?.contains('字体正文') == true) {
            families.add(span.style?.fontFamily);
          }
          for (final child in span.children ?? <InlineSpan>[]) {
            collect(child);
          }
        }
      }

      for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
        collect(rich.text);
      }
      expect(families, [family]);
    }
  });
  testWidgets('只读文章富文本渲染规范 Delta', (tester) async {
    await tester.pumpWidget(
      const TestLanguageApp(
        home: Scaffold(
          body: ArticleRichTextView(
            delta: [
              {
                'insert': '静蕾体正文内容满足十字',
                'attributes': {'font': 'jinglei', 'color': 'primary'},
              },
              {'insert': '\n'},
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(QuillEditor), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('五档规范字号按14至24像素真实渲染', (tester) async {
    await tester.pumpWidget(
      const TestLanguageApp(
        home: Scaffold(
          body: ArticleRichTextView(
            delta: [
              {
                'insert': '小',
                'attributes': {'size': 'small'},
              },
              {
                'insert': '正文',
                'attributes': {'size': 'body'},
              },
              {
                'insert': '大',
                'attributes': {'size': 'large'},
              },
              {
                'insert': '副标题',
                'attributes': {'size': 'subtitle'},
              },
              {
                'insert': '标题',
                'attributes': {'size': 'title'},
              },
              {'insert': '\n'},
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final sizes = <String, double?>{};
    void collect(InlineSpan span) {
      if (span case TextSpan(:final text, :final style, :final children)) {
        if (text != null && text.isNotEmpty) sizes[text] = style?.fontSize;
        for (final child in children ?? const <InlineSpan>[]) {
          collect(child);
        }
      }
    }

    for (final richText in tester.widgetList<RichText>(find.byType(RichText))) {
      collect(richText.text);
    }
    expect(sizes['小'], 14);
    expect(sizes['正文'], 16);
    expect(sizes['大'], 18);
    expect(sizes['副标题'], 20);
    expect(sizes['标题'], 24);
  });
}

// 验证文章Delta样式白名单、规范换行及字号编辑。 / Verify the delta style whitelist of the article, standard line line change and font size editing.

void _registerArticleSectionEditor() {
  test('主题颜色由App主题提供，持久化仍使用primary协议令牌', () {
    final controller = articleQuillController([
      {
        'insert': '主题文字',
        'attributes': {'color': 'primary'},
      },
      {'insert': '\n'},
    ]);
    addTearDown(controller.dispose);
    expect(
      controller.document.toDelta().toJson().first['attributes']['color'],
      '#019473',
    );
    expect(articleControllerDelta(controller).first['attributes'], {
      'color': 'primary',
    });
  });
  test('资源包字体仅在Quill消费侧限定包名，持久协议不变', () {
    for (final entry in {
      'kaiti': 'LXGWWenKaiLite',
      'jinglei': 'FZJingLeiS',
    }.entries) {
      final controller = articleQuillController([
        {
          'insert': '字体',
          'attributes': {'font': entry.key},
        },
        {'insert': '\n'},
      ]);
      addTearDown(controller.dispose);
      expect(
        controller.document.toDelta().toJson().first['attributes']['font'],
        'packages/citizen_assets/${entry.value}',
      );
      expect(articleControllerDelta(controller).first['attributes'], {
        'font': entry.key,
      });
    }
  });
  group('文章 Delta 规范化', () {
    test('保留开放样式并删除任意值、链接和媒体嵌入', () {
      final normalized = normalizeArticleDelta([
        {
          'insert': '规范文字',
          'attributes': {
            'bold': true,
            'font': 'jinglei',
            'size': 99,
            'color': '#123456',
            'link': 'https://invalid.test',
          },
        },
        {
          'insert': {'image': 'x'},
        },
        const {
          'insert': '\n',
          'attributes': {'align': 'center'},
        },
      ]);
      expect(normalized, [
        {
          'insert': '规范文字',
          'attributes': {'bold': true, 'font': 'jinglei'},
        },
        const {
          'insert': '\n',
          'attributes': {'align': 'center'},
        },
      ]);
    });

    test('块格式只留在换行符并始终补规范结尾', () {
      expect(
        normalizeArticleDelta([
          const {
            'insert': '正文',
            'attributes': {'list': 'bullet'},
          },
        ]),
        [
          const {'insert': '正文'},
          const {'insert': '\n'},
        ],
      );
    });

    test('纯文本按 Unicode 内容提取', () {
      expect(
        articleDeltaPlainText([
          const {'insert': '你好🙂'},
          const {'insert': '\n'},
        ]),
        '你好🙂',
      );
    });
  });

  testWidgets('字号菜单把选中文字写为规范标题字号', (tester) async {
    final controller = articleQuillController([
      const {'insert': '规范文字'},
      const {'insert': '\n'},
    ]);
    addTearDown(controller.dispose);
    controller.updateSelection(
      const TextSelection(baseOffset: 0, extentOffset: 4),
      ChangeSource.local,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(body: ArticleRichTextToolbar(controller: controller)),
      ),
    );

    await tester.tap(find.byIcon(Icons.format_size));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标题'));
    await tester.pumpAndSettle();

    expect(articleControllerDelta(controller), [
      const {
        'insert': '规范文字',
        'attributes': {'size': 'title'},
      },
      const {'insert': '\n'},
    ]);
  });
}

void _registerArticleEditor() {
  group("article_rich_text_view_test", _registerArticleRichTextView);
  group("compose/article_section_editor_test", _registerArticleSectionEditor);
}

// 验证文章内容规格、首图和段落媒体编辑交互。 / Verify the content specification of the article, the first picture and the media editing interaction of the paragraph.

// 验证文章内容规格、首图和段落媒体编辑交互。 / Verify the content specification of the article, the first picture and the media editing interaction of the paragraph.

class _ArticleMediaPickerFake extends ImagePicker
    implements ComposeMediaPicker {
  _ArticleMediaPickerFake({
    this.cover,
    this.media = const <XFile>[],
    this.replacementImages = const <XFile>[],
  });

  final XFile? cover;
  final List<XFile> media;
  final List<XFile> replacementImages;
  int callCount = 0;
  int imageCallCount = 0;

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async => cover;

  @override
  Future<List<XFile>> pickImages(BuildContext context, int maxImages) async {
    imageCallCount += 1;
    return replacementImages.take(maxImages).toList(growable: false);
  }

  @override
  Future<ComposeImageSelection?> pickImagesWithSelection(
    BuildContext context,
    int maxImages, {
    List<String> selectedPhotoManagerAssetIds = const <String>[],
  }) async {
    imageCallCount += 1;
    final selectedIds = selectedPhotoManagerAssetIds.toSet();
    final files = <XFile>[
      ...media.where(
        (file) =>
            file.mimeType?.startsWith('image/') == true &&
            selectedIds.contains(file.path),
      ),
      ...replacementImages,
    ].take(maxImages).toList(growable: false);
    return ComposeImageSelection(
      selected: [
        for (final file in files)
          ComposePickedMedia(
            file: file,
            mediaKind: SquareMediaKind.image,
            assetId: file.path,
          ),
      ],
    );
  }

  @override
  Future<List<ComposePickedMedia>> pickArticleMedia(
    BuildContext context,
  ) async {
    callCount += 1;
    return media
        .map(
          (file) => ComposePickedMedia(
            file: file,
            mediaKind: file.mimeType?.startsWith('video/') == true
                ? SquareMediaKind.video
                : SquareMediaKind.image,
            assetId: file.path,
          ),
        )
        .toList(growable: false);
  }
}

Future<SquareLocalMediaDraft> _buildDraft(
  XFile file,
  SquareMediaKind mediaKind,
) async => SquareLocalMediaDraft(
  mediaKind: mediaKind,
  path: file.path,
  fileName: file.name,
  contentType: mediaKind == SquareMediaKind.image ? 'image/jpeg' : 'video/mp4',
  byteSize: 1,
  videoSecs: mediaKind == SquareMediaKind.video ? 30 : null,
);

Widget _articleEditor({
  required GlobalKey<SquareArticleComposeBodyState> key,
  required _ArticleMediaPickerFake picker,
  String initialText = '这是满足十个字的正文内容',
}) => TestLanguageApp(
  home: Scaffold(
    body: SquareArticleComposeBody(
      key: key,
      initialTitle: '这是满足十个字的标题',
      initialText: initialText,
      imagePicker: picker,
      mediaPicker: picker,
      mediaDraftBuilder: _buildDraft,
    ),
  ),
);

String? _validate({
  String title = '标题标题标题标题标题',
  bool cover = true,
  String body = '正文内容',
}) {
  return articleValidationError(title: title, hasCover: cover, body: body);
}

void _registerArticleCompose() {
  MembershipHost.current = const UserMembershipHost();
  TestCitizenSdkHarness();
  group('articleValidationError', () {
    test('passes with valid title, cover and body', () {
      expect(_validate(), isNull);
    });

    test('rejects a title shorter than 10 chars', () {
      expect(_validate(title: '短标题'), '标题需 10–50 字');
    });

    test('rejects a title longer than 50 chars', () {
      expect(_validate(title: 'x' * 51), '标题需 10–50 字');
    });

    test('requires a cover image', () {
      expect(_validate(cover: false), '请选择 1 张首图');
    });

    test('requires non-empty body', () {
      expect(_validate(body: '   '), '正文不能为空');
    });

    test('rejects a body over 30000 chars', () {
      expect(_validate(body: 'x' * 30001), '正文不能超过 30000 字');
    });

    test('counts non-BMP body characters as one Unicode scalar', () {
      expect(_validate(body: '🌱' * 30000), isNull);
      expect(_validate(body: '🌱' * 30001), '正文不能超过 30000 字');
    });
  });

  group('CitizenApp 文章会员用量强校验', () {
    test('手机端解析服务端的档位与当前用量快照', () async {
      final api = SquareContentClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode(resourceAuthorizationFixture(level: 'democracy')),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      final state = await api.fetchResourceAuthorization(
        const SquareSession(
          deviceId: testMlsDeviceId,
          sessionToken: 'token',
          userIdentity: ServiceUserIdentity(
            cidNumber: 'CN220-CTZN2-198805200-2026',
            chainId: 'fixture-chain',
            genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
          ),

          accountId: '0x1111111111111111111111111111111111111111111111111111111111111111',
          expiresAt: 9999999999999,
          // MockClient 只验证响应解析，不校验设备请求签名头。 / MockClient only verifies response parsing and does not check the device request signature header.
          authenticateRequest: fakeMlsRequestHeaders,
        ),
      );
      expect(state.plan!.article.maxVideos, 3);
      expect(state.plan!.video.videoMaxSeconds, 1800);
      expect(state.plan!.video.videoMaxBytes, 200 * 1024 * 1024);
      expect(state.plan!.dailyLimits.length, 4);
      expect(state.plan!.usage.storageBytes, 1024 * 1024 * 1024 * 1024);
      expect(state.usageState!.toJson().containsKey('used_images'), isFalse);
      expect(
        state.usageState!.toJson().containsKey('used_video_seconds'),
        isFalse,
      );
      expect(state.usageState!.toJson().containsKey('active_uploads'), isFalse);
    });

    test('民主会员单篇允许3个视频但拒绝4个', () {
      expect(_validateUpload(videoCount: 3), isNull);
      expect(_validateUpload(videoCount: 4), '当前会员每篇文章最多插入 3 个视频');
    });

    test('首图计入单篇图片总数且图集每组最多9张', () {
      expect(_validateUpload(imageCount: 50), isNull);
      expect(_validateUpload(imageCount: 51), '文章图片总数不能超过 50 张');
      expect(
        _validateUpload(gallerySize: 10, imageCount: 11),
        '文章每个图集必须包含 1-9 张图片',
      );
    });

    test('保留正文边界，发布不再检查周期和会员并发额度', () {
      expect(_validateUpload(textBlock: '不足十字'), '文章每个段落不少于 10 个字');
      expect(_validateUpload(imageCount: 50, videoCount: 3), isNull);
    });
  });

  group('文章发布编辑器', () {
    testWidgets('标题透明两行且硬限50字，媒体入口固定在段落右下角', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      final picker = _ArticleMediaPickerFake(
        cover: XFile('/tmp/cover.jpg', mimeType: 'image/jpeg'),
      );
      await tester.pumpWidget(_articleEditor(key: key, picker: picker));

      await tester.enterText(
        find.byKey(const ValueKey('article-title-field')),
        '标' * 55,
      );
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('article-title-field')),
      );
      expect(field.controller!.text.characters.length, articleTitleMax);
      expect(find.text('50/50'), findsOneWidget);
      expect(find.byKey(const ValueKey('article-insert-image')), findsNothing);
      expect(find.byKey(const ValueKey('article-insert-video')), findsNothing);
      expect(
        find.byKey(const ValueKey('article-insert-media-0')),
        findsOneWidget,
      );
      final addMedia = find.byKey(const ValueKey('article-insert-media-0'));
      expect(find.byKey(const ValueKey('article-add-section')), findsNothing);
      final cover = find.byKey(const ValueKey('article-cover-picker'));
      final section = find.byKey(const ValueKey('article-section-0'));
      expect(cover, findsOneWidget);
      expect(
        tester.getCenter(addMedia).dx,
        greaterThan(tester.getSize(find.byType(Scaffold)).width * 0.75),
      );
      final mediaRightGap =
          tester.getTopRight(section).dx - tester.getTopRight(addMedia).dx;
      final mediaBottomGap =
          tester.getBottomRight(section).dy -
          tester.getBottomRight(addMedia).dy;
      // 段落 1px 边框属于框本身；按钮与右、下边框的视觉间距必须一致。 / Paragraph 1px The frame belongs to the box itself; the visual spacing of the button and the right and lower borders must be consistent.
      expect(mediaRightGap, inInclusiveRange(0, 1));
      expect(mediaBottomGap, closeTo(mediaRightGap, 0.5));
      final titleField = tester.widget<TextField>(
        find.byKey(const ValueKey('article-title-field')),
      );
      expect(titleField.minLines, 1);
      expect(titleField.maxLines, 2);
      expect(titleField.decoration?.hintText, '请输入文章标题');
      expect(titleField.decoration?.filled, isFalse);
      expect(titleField.decoration?.fillColor, Colors.transparent);
      expect(titleField.decoration?.border, InputBorder.none);
      expect(
        tester.getCenter(cover).dx,
        greaterThan(
          tester
              .getCenter(find.byKey(const ValueKey('article-title-field')))
              .dx,
        ),
      );
      expect(tester.widget<ComposeMediaAddButton>(addMedia).iconSize, 24);
      expect(
        find.byKey(const ValueKey('article-title-divider')),
        findsOneWidget,
      );
      final divider = find.byKey(const ValueKey('article-title-divider'));
      final bodyCounter = find.byKey(const ValueKey('article-body-counter'));
      final titleCounter = find.byKey(const ValueKey('article-title-counter'));
      expect(
        tester.getTopLeft(divider).dx,
        lessThan(tester.getTopLeft(bodyCounter).dx),
      );
      expect(
        tester.getTopRight(divider).dx,
        greaterThan(tester.getTopRight(titleCounter).dx),
      );
      expect(
        tester.getCenter(bodyCounter).dy,
        closeTo(tester.getCenter(titleCounter).dy, 0.5),
      );
      final toolbar = find.byKey(const ValueKey('article-bottom-toolbar'));
      final connector = find.byKey(
        const ValueKey('article-section-connector-0'),
      );
      expect(toolbar, findsOneWidget);
      expect(
        tester.getTopLeft(toolbar).dy,
        greaterThan(tester.getBottomLeft(connector).dy),
      );
    });

    testWidgets('正文上滑只收起标题首图分隔线，下滑恢复且计数始终显示', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(key: key, picker: _ArticleMediaPickerFake()),
      );
      for (var index = 0; index < 7; index++) {
        key.currentState!.addTextSection();
      }
      await tester.pump();

      final list = find.byKey(const ValueKey('article-sections-list'));
      final titleRegion = find.byKey(const ValueKey('article-title-region'));
      final bodyCounter = find.byKey(const ValueKey('article-body-counter'));
      final titleCounter = find.byKey(const ValueKey('article-title-counter'));
      expect(tester.getSize(titleRegion).height, greaterThan(0));

      await tester.drag(list, const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(tester.getSize(titleRegion).height, closeTo(0, 0.5));
      expect(tester.getSize(bodyCounter).height, greaterThan(0));
      expect(tester.getSize(titleCounter).height, greaterThan(0));

      await tester.drag(list, const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(tester.getSize(titleRegion).height, greaterThan(0));
    });

    testWidgets('320宽度与放大字体下标题两行和首图入口不溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final key = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(key: key, picker: _ArticleMediaPickerFake()),
      );
      await tester.enterText(
        find.byKey(const ValueKey('article-title-field')),
        '标题' * 25,
      );
      await tester.pump();

      final field = find.byKey(const ValueKey('article-title-field'));
      final cover = find.byKey(const ValueKey('article-cover-picker'));
      expect(tester.getSize(field).height, greaterThan(52));
      expect(tester.getTopRight(cover).dx, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });

    testWidgets('段落竖虚线随同组媒体高度自动伸长', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: key,
          picker: _ArticleMediaPickerFake(
            media: [XFile('/tmp/connector.jpg', mimeType: 'image/jpeg')],
          ),
        ),
      );
      final connector = find.byKey(
        const ValueKey('article-section-connector-0'),
      );
      final textOnlyHeight = tester.getSize(connector).height;

      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();

      expect(tester.getSize(connector).height, greaterThan(textOnlyHeight));
    });

    testWidgets('一次选择多图生成一个可滑动图集并可逐张删除', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      final picker = _ArticleMediaPickerFake(
        cover: XFile('/tmp/cover.jpg', mimeType: 'image/jpeg'),
        media: [
          XFile('/tmp/1.jpg', mimeType: 'image/jpeg'),
          XFile('/tmp/2.jpg', mimeType: 'image/jpeg'),
          XFile('/tmp/3.jpg', mimeType: 'image/jpeg'),
        ],
      );
      await tester.pumpWidget(_articleEditor(key: key, picker: picker));

      await key.currentState!.pickCover();
      await tester.pumpAndSettle();
      expect(key.currentState!.isContentValid, isTrue);
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();

      expect(picker.callCount, 1);
      expect(find.byType(SquareMediaCarousel), findsOneWidget);
      expect(
        find.byKey(const ValueKey('square-media-carousel-dot-2')),
        findsOneWidget,
      );
      final firstGallery = key.currentState!.snapshot().contentSections!.first;
      expect(firstGallery['gallery_media_indices'], orderedEquals([1, 2, 3]));

      final removeButton = find.byWidgetPredicate(
        (widget) =>
            widget is ComposeMediaRemoveButton && widget.tooltip == '删除图片',
      );
      expect(removeButton, findsOneWidget);
      await tester.tap(removeButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('square-media-carousel-dot-2')),
        findsNothing,
      );
      final reducedGallery = key.currentState!
          .snapshot()
          .contentSections!
          .first;
      expect(reducedGallery['gallery_media_indices'], orderedEquals([1, 2]));
      expect(picker.imageCallCount, 0);
    });

    testWidgets('轻点已有图集原位替换，横滑不打开相册且保留段落文本', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      final picker = _ArticleMediaPickerFake(
        media: [
          XFile('/tmp/old-1.jpg', mimeType: 'image/jpeg'),
          XFile('/tmp/old-2.jpg', mimeType: 'image/jpeg'),
        ],
        replacementImages: [
          XFile('/tmp/new-1.jpg', mimeType: 'image/jpeg'),
          XFile('/tmp/new-2.jpg', mimeType: 'image/jpeg'),
          XFile('/tmp/new-3.jpg', mimeType: 'image/jpeg'),
        ],
      );
      await tester.pumpWidget(_articleEditor(key: key, picker: picker));
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();

      final gallery = find.byKey(const ValueKey('article-replace-gallery-0'));
      final before = key.currentState!.snapshot();
      final beforeDelta = before.contentSections!.single['text_delta'];
      expect(before.media.map((item) => item.path), [
        '/tmp/old-1.jpg',
        '/tmp/old-2.jpg',
      ]);

      await tester.drag(gallery, const Offset(-180, 0));
      await tester.pumpAndSettle();
      expect(picker.imageCallCount, 0);

      await tester.tap(gallery);
      await tester.pumpAndSettle();
      final replaced = key.currentState!.snapshot();
      expect(picker.imageCallCount, 1);
      expect(replaced.contentSections, hasLength(1));
      expect(replaced.contentSections!.single['text_delta'], beforeDelta);
      // 重新打开相册时原图保持选中，用户可在此基础上继续添加。 / When reopening the album, the original picture remains selected, and users can continue to add it on this basis.
      expect(replaced.media.map((item) => item.path), [
        '/tmp/old-1.jpg',
        '/tmp/old-2.jpg',
        '/tmp/new-1.jpg',
        '/tmp/new-2.jpg',
        '/tmp/new-3.jpg',
      ]);
      expect(
        replaced.contentSections!.single['gallery_media_indices'],
        orderedEquals([0, 1, 2, 3, 4]),
      );
    });

    testWidgets('重新选择图集时取消保持原图集', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      final picker = _ArticleMediaPickerFake(
        media: [XFile('/tmp/keep.jpg', mimeType: 'image/jpeg')],
      );
      await tester.pumpWidget(_articleEditor(key: key, picker: picker));
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();

      final before = key.currentState!.snapshot();
      await tester.tap(find.byKey(const ValueKey('article-replace-gallery-0')));
      await tester.pumpAndSettle();

      expect(picker.imageCallCount, 1);
      expect(
        key.currentState!.snapshot().media.single.path,
        before.media.single.path,
      );
      expect(
        key.currentState!.snapshot().contentSections,
        before.contentSections,
      );
    });

    testWidgets('图片视频混选直接拒绝，多次选择单视频保留多个视频块', (tester) async {
      final mixedKey = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: mixedKey,
          picker: _ArticleMediaPickerFake(
            media: [
              XFile('/tmp/image.jpg', mimeType: 'image/jpeg'),
              XFile('/tmp/video.mp4', mimeType: 'video/mp4'),
            ],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();
      expect(find.text('一次只能选择 1 个视频，或 1–9 张图片'), findsOneWidget);
      expect(mixedKey.currentState!.snapshot().media, isEmpty);

      final videoKey = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: videoKey,
          picker: _ArticleMediaPickerFake(
            media: [XFile('/tmp/video.mp4', mimeType: 'video/mp4')],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();
      videoKey.currentState!.addTextSection();
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -220));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('article-insert-media-1')));
      await tester.pumpAndSettle();
      expect(
        videoKey.currentState!.snapshot().contentSections!.where(
          (section) => section['video_media_index'] != null,
        ),
        hasLength(2),
      );
    });

    testWidgets('段落不足10字时标记并聚焦', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: key,
          picker: _ArticleMediaPickerFake(),
          initialText: '不足十字',
        ),
      );

      expect(key.currentState!.collect().error, '文章每个段落不少于 10 个字');
      expect(key.currentState!.isContentValid, isFalse);
      await tester.pump();
      expect(find.text('输入内容后至少需要 10 个字'), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isTrue);
    });

    testWidgets('删除媒体时有文字保留段落，空文字删除所属段落', (tester) async {
      final textKey = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: textKey,
          picker: _ArticleMediaPickerFake(
            media: [XFile('/tmp/one.jpg', mimeType: 'image/jpeg')],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ComposeMediaRemoveButton));
      await tester.pumpAndSettle();
      final kept = textKey.currentState!.snapshot();
      expect(kept.contentSections, hasLength(1));
      expect(kept.contentSections!.single['gallery_media_indices'], isNull);

      final emptyKey = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: emptyKey,
          initialText: '',
          picker: _ArticleMediaPickerFake(
            media: [XFile('/tmp/empty.jpg', mimeType: 'image/jpeg')],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ComposeMediaRemoveButton));
      await tester.pumpAndSettle();
      expect(emptyKey.currentState!.snapshot().contentSections, isEmpty);
    });

    testWidgets('左滑有文字段落二次确认，确认后连同媒体删除', (tester) async {
      final key = GlobalKey<SquareArticleComposeBodyState>();
      await tester.pumpWidget(
        _articleEditor(
          key: key,
          picker: _ArticleMediaPickerFake(
            media: [XFile('/tmp/swipe.jpg', mimeType: 'image/jpeg')],
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('article-insert-media-0')));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Dismissible).first, const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.text('删除这一段？'), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      final snapshot = key.currentState!.snapshot();
      expect(snapshot.contentSections, isEmpty);
      expect(snapshot.media, isEmpty);
    });
  });
}

String? _validateUpload({
  int imageCount = 1,
  int videoCount = 0,
  int gallerySize = 0,
  String textBlock = '这是满足十个字的正文内容',
}) {
  final media = <SquareLocalMediaDraft>[
    for (var index = 0; index < imageCount; index++) _image(index),
    for (var index = 0; index < videoCount; index++)
      _videoArticleCompose(index),
  ];
  final bodyIndices = [for (var index = 1; index < imageCount; index++) index];
  final galleries = gallerySize > 0
      ? [bodyIndices.take(gallerySize).toList()]
      : [
          for (var start = 0; start < bodyIndices.length; start += 9)
            bodyIndices.skip(start).take(9).toList(),
        ];
  return validateSquarePostContent(
    postType: SquarePostType.article,
    title: '这是满足十个字的文章标题',
    text: textBlock,
    mediaDrafts: media,
    contentSections: [
      {
        'text_delta': [
          {'insert': textBlock},
          {'insert': '\n'},
        ],
        if (galleries.isNotEmpty && galleries.first.isNotEmpty)
          'gallery_media_indices': galleries.first,
      },
      for (final indices in galleries.skip(1))
        {
          'text_delta': [
            {'insert': textBlock},
            {'insert': '\n'},
          ],
          'gallery_media_indices': indices,
        },
      for (var index = 0; index < videoCount; index++)
        {
          'text_delta': [
            {'insert': textBlock},
            {'insert': '\n'},
          ],
          'video_media_index': imageCount + index,
        },
    ],
    plan: _democracyPlan,
    usageState: SquareMembershipUsageState(),
  );
}

SquareLocalMediaDraft _image(int index) => SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.image,
  path: '/tmp/$index.jpg',
  fileName: '$index.jpg',
  contentType: 'image/jpeg',
  byteSize: 100,
);

SquareLocalMediaDraft _videoArticleCompose(int index) => SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.video,
  path: '/tmp/$index.mp4',
  fileName: '$index.mp4',
  contentType: 'video/mp4',
  byteSize: 100,
  videoSecs: 30,
);

const _democracyPlan = SquareMembershipPlan(
  memberLevel: 'democracy',
  displayName: '民主会员',
  fileLimit: 1,
  groupMemberLimit: 1919,
  chat: SquareChatQuota(
    textEnabled: true,
    emojiEnabled: true,
    stickerEnabled: true,
    imageEnabled: true,
    voiceSecs: 180,
    videoSecs: 180,
    voiceCallEnabled: true,
    videoCallEnabled: true,
  ),
  document: SquareDocumentQuota(
    textMaxChars: 300,
    imageQuality: 'hd',
    maxImages: 9,
  ),
  video: SquareVideoQuota(
    textMaxChars: 300,
    videoQuality: 'hd',
    videoMaxSeconds: 1800,
    videoMaxBytes: 1024,
  ),
  article: SquareArticleQuota(
    titleMinChars: 10,
    titleMaxChars: 50,
    bodyMaxChars: 30000,
    coverQuality: 'hd',
    imageQuality: 'hd',
    maxImages: 50,
    maxVideos: 3,
  ),
  usage: SquareMembershipUsageQuota(storageBytes: 1099511627776),
);

// 验证文章帖子详情的权限、身份撤销、刷新和本人离线读取。 / Verify the permissions, identity revocation, refresh and offline reading of the details of the article post.

// 验证文章帖子详情的权限、身份撤销、刷新和本人离线读取。 / Verify the permissions, identity revocation, refresh and offline reading of the details of the article post.

// 标题/正文实际出现才算加载完成；同时推进HTTP/SDK回包，不能用无限动画的settle判成功。 / The actual appearance of the title/body is considered to be loaded; at the same time, HTTP/SDK return package is promoted, and the settlement of infinite animation cannot be used to judge success.
Future<void> _pumpArticle(WidgetTester tester) async {
  for (
    var attempt = 0;
    find.byType(ArticleRichTextView).evaluate().isEmpty && attempt < 50;
    attempt++
  ) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(ArticleRichTextView), findsWidgets);
}

class _DetailSecurity extends Fake implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
}

class _DetailSessions extends FakeSessionProvider {
  _DetailSessions() : super(fakeSession());
  SquareSession active = fakeSession();
  @override
  Future<String?> currentCitizenId() async => active.cidNumber;
  @override
  Future<SquareSession?> ensureSession() async => active;
}

class _DetailApi extends SquareContentClient {
  _DetailApi()
    : super(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient(
          (_) async => http.Response(
            '{"is_ok":true,"items":[]}',
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
  int calls = 0;
  Object error = const SquareApiException('denied', statusCode: 403);
  Completer<SquarePost>? pending;
  @override
  Future<SquarePost> fetchPostDetail({
    required SquareSession session,
    SquarePost? summary,
    String? postId,
  }) async {
    calls++;
    if (pending != null) return pending!.future;
    throw error;
  }
}

void _registerArticlePage() {
  MembershipHost.current = const UserMembershipHost();
  testWidgets('详情由服务端会员门禁拒绝，会员GET为0且不显示初始正文', (tester) async {
    var membershipRequests = 0;
    var detailRequests = 0;
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/membergate/status')) {
          membershipRequests++;
          fail('详情不应前置会员GET');
        }
        expect(request.url.path, '/api/citizenserve/8964/posts/p1');
        detailRequests++;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'is_ok': false,
              'error_code': 'square_membergate_required',
              'message': '非会员禁止使用广场功能',
            }),
          ),
          403,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: SquareArticleDetailPage(
          post: samplePost(
            postType: SquarePostType.article,
            title: '不可显示的初始标题',
            text: '不可显示的初始正文',
          ),
          api: api,
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('文章加载失败：非会员禁止使用广场功能'), findsOneWidget);
    expect(find.text('不可显示的初始标题'), findsNothing);
    expect(find.textContaining('不可显示的初始正文'), findsNothing);
    expect(membershipRequests, 0);
    expect(detailRequests, 1);
  });

  for (final article in [false, true]) {
    Widget detail(
      SquarePost post,
      _DetailApi api,
      _DetailSessions sessions, {
      SquareDetailRead? initialRead,
    }) => article
        ? SquareArticleDetailPage(
            post: post,
            api: api,
            sessionProvider: sessions,
            initialRead: initialRead,
          )
        : SquarePostDetailPage(
            post: post,
            api: api,
            sessionProvider: sessions,
            initialRead: initialRead,
          );
    SquarePost content() => SquarePost(
      postId: 'p1',
      author: samplePost().author,
      postCategory: SquarePostCategory.normal,
      postType: article ? SquarePostType.article : SquarePostType.document,
      text: '已经获准读取的受保护正文',
      title: article ? '受保护标题' : null,
      publishedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      contentSections: article
          ? [
              ArticleContentSection(
                textDelta: [
                  {'insert': '已经获准读取的受保护正文\n'},
                ],
              ),
            ]
          : [],
    );
    for (final status in [401, 403, 404, 503]) {
      testWidgets('${article ? "文章" : "动态"}刷新$status按拒绝或故障处理旧正文', (
        tester,
      ) async {
        final api = _DetailApi()
          ..error = SquareApiException('fixture', statusCode: status);
        final sessions = _DetailSessions();
        await tester.pumpWidget(
          TestLanguageApp(
            home: detail(
              content(),
              api,
              sessions,
              initialRead: SquareDetailRead(
                session: sessions.active,
                postId: 'p1',
                revision: null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          api.calls,
          0,
        ); // 通知预读绑定相同，不重复GET。 / The notification pre-read binding is the same, and the GET is not repeated.
        expect(
          find.textContaining('已经获准读取的受保护正文', findRichText: true),
          findsWidgets,
        );
        await tester.tap(find.byTooltip('刷新'));
        await tester.pumpAndSettle();
        expect(api.calls, 1);
        expect(
          find.textContaining('已经获准读取的受保护正文', findRichText: true),
          status == 503 ? findsWidgets : findsNothing,
        );
        final menu = tester.widget<PopupMenuButton>(
          find.byWidgetPredicate((widget) => widget is PopupMenuButton).first,
        );
        expect(menu.enabled, status == 503);
        if (status != 503) {
          api.error = const SquareApiException('offline', statusCode: 503);
          await tester.tap(find.text('重试'));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('已经获准读取的受保护正文', findRichText: true),
            findsNothing,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
    testWidgets('${article ? "文章" : "动态"}身份修订立即隐藏正文且丢弃迟到读取', (tester) async {
      final api = _DetailApi()..pending = Completer<SquarePost>();
      final sessions = _DetailSessions();
      final security = _DetailSecurity();
      await tester.pumpWidget(
        Provider<AccountSecurityService>.value(
          value: security,
          child: TestLanguageApp(
            home: detail(
              content(),
              api,
              sessions,
              initialRead: SquareDetailRead(
                session: sessions.active,
                postId: 'p1',
                revision: 0,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, 0);
      await tester.tap(find.byTooltip('刷新'));
      await tester.pump();
      sessions.active = fakeSession(cidNumber: 'CN002');
      security.revision.value++;
      await tester.pump();
      api.pending!.complete(content());
      await tester.pumpAndSettle();
      expect(
        find.textContaining('已经获准读取的受保护正文', findRichText: true),
        findsNothing,
      );
      expect(find.textContaining('当前身份已变化'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      security.revision.dispose();
    });
    testWidgets('${article ? "文章" : "动态"}回前台先隐藏旧正文并复核拉黑', (tester) async {
      final api = _DetailApi()..pending = Completer<SquarePost>();
      final sessions = _DetailSessions()
        ..active = fakeSession(cidNumber: 'CN002');
      await tester.pumpWidget(
        TestLanguageApp(
          home: detail(
            content(),
            api,
            sessions,
            initialRead: SquareDetailRead(
              session: sessions.active,
              postId: 'p1',
              revision: null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final body = find.textContaining('已经获准读取的受保护正文', findRichText: true);
      expect(body, findsWidgets);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(api.calls, 1);
      expect(body, findsNothing);
      api.pending!.completeError(
        const SquareApiException('blocked', statusCode: 404),
      );
      await tester.pumpAndSettle();
      expect(body, findsNothing);
    });
    testWidgets('${article ? "文章" : "动态"}通知预读不能跨身份复用', (tester) async {
      final api = _DetailApi(), sessions = _DetailSessions();
      await tester.pumpWidget(
        TestLanguageApp(
          home: detail(
            content(),
            api,
            sessions,
            initialRead: SquareDetailRead(
              session: fakeSession(cidNumber: 'CN002'),
              postId: 'p1',
              revision: null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, 1);
      expect(
        find.textContaining('已经获准读取的受保护正文', findRichText: true),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  TestCitizenSdkHarness();
  useIsolatedIsar();
  // Isar使用真实异步IO；在Widget虚拟时钟启动前打开数据库，避免把未完成的打开任务带入tearDown。 / Isar uses real asynchronous IO; opens the database before the Widget virtual clock starts to avoid bringing unfinished opening tasks into tearDown.
  setUp(() async {
    await UserIsar.instance.db();
    await SocialIsar.instance.db();
  });
  for (final type in ['document', 'article']) {
    testWidgets('本人$type详情离线读取数据库，刷新失败保留正文', (tester) async {
      var requests = 0;
      final bytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'schema': SquarePostStore.manifestSchema,
            'cid_number': fakeSession().cidNumber,
            'post_type': type,
            'text': '本地已保存的详情正文',
            if (type == 'article') 'post_title': '本地文章标题',
            if (type == 'article')
              'content_sections': [
                {
                  'text_delta': [
                    {'insert': '本地已保存的详情正文\n'},
                  ],
                },
              ],
            'media_items': type == 'article'
                ? [
                    {
                      'media_kind': 'image',
                      'file_name': 'cover.png',
                      'content_type': 'image/png',
                      'byte_size': 1,
                      'body_hash': 'a' * 64,
                    },
                  ]
                : [],
          }),
        ),
      );
      final local = SquareLocalPost(
        postId: 'local-detail',
        cidNumber: fakeSession().cidNumber,
        accountId: kOwner,
        postCategory: 'normal',
        postType: type,
        manifestBytes: bytes,
        contentHash: sha256.convert(bytes).toString(),
        receiptId: 'receipt-local',
        chainBlock: 1,
        publishedAt: 1000,
        postState: SquarePostStore.publishedState,
      );
      await tester.runAsync(() => const SquarePostStore().save(local));
      final post = const SquareLocalPostPresenter().present(local).post;
      final api = SquareContentClient(
        baseUrl: 'https://square.test/api/citizenserve',
        httpClient: MockClient((_) async {
          requests++;
          throw StateError('不应请求远端');
        }),
      );
      final wrongSession = FakeSessionProvider(null, citizenId: 'CN002');
      await tester.pumpWidget(
        TestLanguageApp(
          home: type == 'article'
              ? SquareArticleDetailPage(
                  post: post,
                  api: api,
                  sessionProvider: wrongSession,
                )
              : SquarePostDetailPage(
                  post: post,
                  api: api,
                  sessionProvider: wrongSession,
                ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('本地已保存的详情正文', findRichText: true),
        findsNothing,
      );
      expect(find.textContaining('只能读取当前用户的本地内容'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      // 无会话：普通阅读仍能完成；主动刷新失败应保留原正文。 / No session: Ordinary reading can still be completed; the original text should be retained if the active refresh fails.
      final session = FakeSessionProvider(
        null,
        citizenId: post.author.cidNumber,
      );
      await tester.pumpWidget(
        TestLanguageApp(
          home: type == 'article'
              ? SquareArticleDetailPage(
                  post: post,
                  api: api,
                  sessionProvider: session,
                )
              : SquarePostDetailPage(
                  post: post,
                  api: api,
                  sessionProvider: session,
                ),
        ),
      );
      for (
        var i = 0;
        i < 50 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.textContaining('本地已保存的详情正文', findRichText: true),
        findsWidgets,
      );
      expect(requests, 0);
      if (type == 'article') {
        // 正文先到达，封面读库仍可能在进行；等到缺图终态再刷新和销毁页面。 / The text arrives first, and the cover reading library may still be in progress; wait until the missing picture is finally refreshed and destroy the page.
        for (
          var attempt = 0;
          attempt < 100 && find.text('本地尚未保存媒体').evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(find.text('本地尚未保存媒体'), findsOneWidget);
      }
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(find.text('刷新失败，已保留本地内容'), findsOneWidget);
      expect(
        find.textContaining('本地已保存的详情正文', findRichText: true),
        findsWidgets,
      );
      expect(requests, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('renders the article title and body', (tester) async {
    var detailRequests = 0;
    await tester.pumpWidget(
      TestLanguageApp(
        home: SquareArticleDetailPage(
          post: samplePost(
            postType: SquarePostType.article,
            title: '标题X',
            text: '正文内容正文内容正文',
          ),
          api: SquareContentClient(
            baseUrl: 'https://square.test/api/citizenserve',
            httpClient: MockClient((request) async {
              expect(request.url.path.endsWith('/membergate/status'), isFalse);
              expect(request.url.path, '/api/citizenserve/8964/posts/p1');
              detailRequests++;
              return http.Response(
                '''{"is_ok":true,"post":{"post_id":"p1","account_id":"$kOwner","cid_number":"CN001-CTZN-000000001-2026","post_category":"normal","post_type":"article","post_title":"标题X","content_hash":"${List<String>.filled(64, '1').join()}","receipt_id":"sqr_1","chain_block":1,"published_at":1000,"post_state":"published",
                "post_visibility": "public","media_items":[{"media_kind":"image","url":"https://media.test/cover.jpg"}]},"manifest":{"schema":"citizenapp.square.post","cid_number":"CN001-CTZN-000000001-2026","post_type":"article","text":"正文内容正文内容正文","media_items":[],"post_title":"标题X","content_sections":[{"text_delta":[{"insert":"正文内容正文内容正文"},{"insert":"\\n"}]}]}}''',
                200,
                headers: {'content-type': 'application/json'},
              );
            }),
          ),
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await _pumpArticle(tester);
    expect(detailRequests, 1);

    expect(find.text('标题X'), findsOneWidget);
    expect(find.byType(ArticleRichTextView), findsOneWidget);
  });

  testWidgets('公开文章按块保留多图轮播关系和多个视频', (tester) async {
    var detailRequests = 0;
    final hash = List<String>.filled(64, '2').join();
    await tester.pumpWidget(
      TestLanguageApp(
        home: SquareArticleDetailPage(
          post: samplePost(
            postType: SquarePostType.article,
            title: '图集文章',
            text: '这是满足十个字的正文内容',
          ),
          api: SquareContentClient(
            baseUrl: 'https://square.test/api/citizenserve',
            httpClient: MockClient((request) async {
              expect(request.url.path.endsWith('/membergate/status'), isFalse);
              expect(request.url.path, '/api/citizenserve/8964/posts/p1');
              detailRequests++;
              return http.Response(
                '''{"is_ok":true,"post":{"post_id":"p1","account_id":"$kOwner","cid_number":"CN001-CTZN-000000001-2026","post_category":"normal","post_type":"article","post_title":"图集文章","content_hash":"$hash","receipt_id":"sqr_2","chain_block":2,"published_at":1000,"post_state":"published",
                "post_visibility": "public","media_items":[{"media_kind":"image","url":"https://media.test/cover.jpg"},{"media_kind":"image","url":"https://media.test/1.jpg"},{"media_kind":"image","url":"https://media.test/2.jpg"},{"media_kind":"image","url":"https://media.test/3.jpg"},{"media_kind":"video","url":"https://media.test/1.m3u8","preview_url":"https://media.test/1.jpg"},{"media_kind":"video","url":"https://media.test/2.m3u8","preview_url":"https://media.test/2.jpg"}]},"manifest":{"schema":"citizenapp.square.post","cid_number":"CN001-CTZN-000000001-2026","post_type":"article","text":"这是满足十个字的正文内容","media_items":[],"post_title":"图集文章","content_sections":[{"text_delta":[{"insert":"图集前面的正文内容满足十字"},{"insert":"\\n"}],"gallery_media_indices":[1,2,3]},{"text_delta":[{"insert":"第一个视频正文内容满足十字"},{"insert":"\\n"}],"video_media_index":4},{"text_delta":[{"insert":"第二个视频正文内容满足十字"},{"insert":"\\n"}],"video_media_index":5}]}}''',
                200,
                headers: {'content-type': 'application/json'},
              );
            }),
          ),
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await _pumpArticle(tester);
    expect(detailRequests, 1);

    expect(find.byType(SquareMediaCarousel), findsOneWidget);
    expect(
      find.byKey(const ValueKey('square-media-carousel-dot-2')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNWidgets(2));
  });
}

void main() {
  group('article models', _registerArticleModels);
  group('article editor', _registerArticleEditor);
  group('article compose', _registerArticleCompose);
  group('article page', _registerArticlePage);
}
