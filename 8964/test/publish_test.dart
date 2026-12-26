import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:image/image.dart' as img;
import '../../user/test/member_fixtures.dart' show membergatePlansFixture;
import 'dart:typed_data';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/draft.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/publish.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_user/user.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 归并广场原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the merge square retains various source use cases, assertions and independent lifecycles.

// 验证公文字数、非空及图片上限和删除后补选。 / Verify the number of public characters, non-empty and the upper limit of pictures and make-up selection after deletion.

class _ImagePickerFake extends ComposeMediaPicker {
  _ImagePickerFake(this.files);

  final List<XFile> files;
  int callCount = 0;
  final List<int> requestedLimits = [];

  @override
  Future<List<XFile>> pickImages(BuildContext context, int maxImages) async {
    callCount += 1;
    requestedLimits.add(maxImages);
    return files;
  }

  @override
  Future<List<ComposePickedMedia>> pickArticleMedia(BuildContext context) =>
      throw UnimplementedError();
}

SquareLocalMediaDraft _draftFor(XFile file) => SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.image,
  path: file.path,
  fileName: file.name,
  contentType: 'image/jpeg',
  byteSize: 1,
);

void _registerDocumentComposeBody() {
  testWidgets('公文支持纯文字并固定300字上限', (tester) async {
    final key = GlobalKey<SquareDocumentComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareDocumentComposeBody(key: key, initialText: '公文正文'),
        ),
      ),
    );

    final valid = key.currentState!.collect();
    expect(valid.isValid, isTrue);
    expect(valid.text, '公文正文');
    expect(valid.mediaDrafts, isEmpty);

    final overflowKey = GlobalKey<SquareDocumentComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareDocumentComposeBody(
            key: overflowKey,
            initialText: '甲' * (documentTextMax + 1),
          ),
        ),
      ),
    );
    expect(overflowKey.currentState!.collect().error, '公文文字不能超过300字');
  });

  testWidgets('公文不允许空内容', (tester) async {
    final key = GlobalKey<SquareDocumentComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(body: SquareDocumentComposeBody(key: key)),
      ),
    );

    expect(key.currentState!.collect().error, '公文内容不能为空');
  });

  testWidgets('公文选择器和本地状态双重限制最多9张', (tester) async {
    final key = GlobalKey<SquareDocumentComposeBodyState>();
    final picker = _ImagePickerFake(
      List<XFile>.generate(12, (index) => XFile('/tmp/image-$index.jpg')),
    );
    final counts = <int>[];
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareDocumentComposeBody(
            key: key,
            mediaPicker: picker,
            mediaDraftBuilder: (file, mediaKind) async => _draftFor(file),
            onMediaCountChanged: counts.add,
          ),
        ),
      ),
    );
    await tester.pump();

    await key.currentState!.pickImages();

    expect(picker.requestedLimits.single, documentMaxImages);
    expect(
      key.currentState!.collect().mediaDrafts,
      hasLength(documentMaxImages),
    );
    expect(counts.last, documentMaxImages);

    // 达到上限后不再唤起系统相册，防止继续选择。 / After reaching the upper limit, the system album will no longer be called up to prevent further selection.
    await key.currentState!.pickImages();
    expect(picker.callCount, 1);
  });

  testWidgets('公文9张删除1张后可立即补选1张', (tester) async {
    final key = GlobalKey<SquareDocumentComposeBodyState>();
    final picker = _ImagePickerFake(
      List<XFile>.generate(12, (index) => XFile('/tmp/image-$index.jpg')),
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareDocumentComposeBody(
            key: key,
            mediaPicker: picker,
            mediaDraftBuilder: (file, mediaKind) async => _draftFor(file),
          ),
        ),
      ),
    );
    await key.currentState!.pickImages();
    await tester.pump();
    await tester.tap(find.byType(ComposeMediaRemoveButton).first);
    await tester.pump();
    await key.currentState!.pickImages();

    expect(picker.requestedLimits, [9, 1]);
    expect(key.currentState!.collect().mediaDrafts, hasLength(9));
  });
}

// 验证单视频、配文字数及统一预览和删除交互。 / Verify single videos, match the number of text, and unify preview and delete interactions.

const _video = SquareLocalMediaDraft(
  mediaKind: SquareMediaKind.video,
  path: '/tmp/video.mp4',
  fileName: 'video.mp4',
  contentType: 'video/mp4',
  byteSize: 1024,
  videoSecs: 30,
);

class _VideoPickerFake extends ImagePicker {
  @override
  Future<XFile?> pickVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async => XFile(_video.path);
}

void _registerVideoComposeBody() {
  testWidgets('视频发布必须且只带一个视频', (tester) async {
    final key = GlobalKey<SquareVideoComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareVideoComposeBody(
            key: key,
            initialText: '视频配文',
            initialMedia: const [_video],
          ),
        ),
      ),
    );

    final payload = key.currentState!.collect();
    expect(key.currentState!.isContentValid, isTrue);
    expect(payload.isValid, isTrue);
    expect(payload.text, '视频配文');
    expect(payload.mediaDrafts, const [_video]);
  });

  testWidgets('视频缺失或配文超过300字时拒绝', (tester) async {
    final emptyKey = GlobalKey<SquareVideoComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(body: SquareVideoComposeBody(key: emptyKey)),
      ),
    );
    expect(emptyKey.currentState!.collect().error, '请选择1个视频');
    expect(emptyKey.currentState!.isContentValid, isFalse);

    final overflowKey = GlobalKey<SquareVideoComposeBodyState>();
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareVideoComposeBody(
            key: overflowKey,
            initialText: '甲' * (videoTextMax + 1),
            initialMedia: const [_video],
          ),
        ),
      ),
    );
    expect(overflowKey.currentState!.collect().error, '视频配文不能超过300字');
    expect(overflowKey.currentState!.isContentValid, isFalse);
  });

  testWidgets('选中后显示真实视频区域并使用统一圆形叉号删除', (tester) async {
    final key = GlobalKey<SquareVideoComposeBodyState>();
    final changes = <SquareLocalMediaDraft?>[];
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: SquareVideoComposeBody(
            key: key,
            imagePicker: _VideoPickerFake(),
            mediaDraftBuilder: (_, _) async => _video,
            onVideoChanged: changes.add,
          ),
        ),
      ),
    );
    await tester.pump();

    await key.currentState!.pickVideo();
    await tester.pump();

    expect(find.byType(ComposeLocalVideoPreview), findsOneWidget);
    expect(find.byType(ComposeMediaRemoveButton), findsOneWidget);
    expect(changes.last, _video);

    await tester.tap(find.byType(ComposeMediaRemoveButton));
    await tester.pump();
    expect(find.byType(ComposeLocalVideoPreview), findsNothing);
    expect(changes.last, isNull);
  });
}

void _registerComposeBody() {
  group("compose/document_compose_body_test", _registerDocumentComposeBody);
  group("compose/video_compose_body_test", _registerVideoComposeBody);
}

// 验证发布身份栏样式、范围草稿及CID切换后的编辑和迟到操作隔离。 / Verify the publication of identity bar style, scope draft and editing and late operation isolation after CID switching.

// 验证发布身份栏样式、范围草稿及CID切换后的编辑和迟到操作隔离。 / Verify the publication of identity bar style, scope draft and editing and late operation isolation after CID switching.

const cidA = 'CN220-CTZN2-100000001-2026', cidB = 'CN220-CTZN2-100000002-2026';
SquareIdentityState identity(String cid) => SquareIdentityState(
  accountId: '0x${(cid == cidA ? '11' : '22') * 32}',
  cidNumber: cid,
  signMode: CitizenWalletSignMode.hot,
);

class LocalIdentity implements SquareIdentityService {
  SquareIdentityState current = identity(cidA);
  final held = <Completer<SquareIdentityState>>[];
  int calls = 0;
  @override
  Future<SquareIdentityState> loadCurrent() {
    final number = calls++;
    return number < held.length ? held[number].future : Future.value(current);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected identity operation');
}

class LocalDrafts implements SquareComposeDraftRepository {
  final rows = <(String, String), SquareComposeDraft>{};
  final writes = <SquareComposeDraft>[],
      listed = <String>[],
      deleted = <(String, String)>[];
  Completer<void>? saveGate;
  @override
  Future<void> save(SquareComposeDraft draft) async {
    writes.add(draft);
    await saveGate?.future;
    rows[(draft.cidNumber, draft.draftId)] = draft;
  }

  @override
  Future<List<SquareComposeDraft>> list(String cid) async {
    listed.add(cid);
    return rows.values.where((r) => r.cidNumber == cid).toList();
  }

  @override
  Future<void> delete(String cid, String id) async {
    deleted.add((cid, id));
    rows.remove((cid, id));
  }

  @override
  Future<void> retryPendingFileCleanup({String? cidNumber}) async {}
}

Future<void> drain(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void _registerComposePage() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  late LocalIdentity local;
  late LocalDrafts drafts;
  late ValueNotifier<int> revision;
  setUp(() {
    local = LocalIdentity();
    drafts = LocalDrafts();
    revision = ValueNotifier(0);
  });
  tearDown(() => revision.dispose());
  Widget page({
    SquarePostType type = SquarePostType.document,
    LocalDrafts? store,
    String? initial,
    SquarePublishService? publisher,
    TargetPlatform? platform,
  }) => TestLanguageApp(
    theme: platform == null ? null : ThemeData(platform: platform),
    home: SquareComposePage(
      key: const ValueKey('compose'),
      postType: type,
      identityService: local,
      identityRevision: revision,
      draftStore: store ?? drafts,
      publishService: publisher,
      initialText: initial,
    ),
  );

  const badgeUser = ServiceUserIdentity(
    cidNumber: cidA,
    chainId: 'fixture-chain',
    genesisHash: '0x1111111111111111111111111111111111111111111111111111111111111111',
  );
  String badgeKey(ServiceUserIdentity user, String account) =>
      'member.display.${jsonEncode([user.toJson(), account])}';
  String badgeSnapshot(String level, {bool expired = false}) => jsonEncode({
    'active': true,
    'paid_until':
        DateTime.now().millisecondsSinceEpoch + (expired ? -10000 : 60000),
    'level': level,
    'charge_at': 0,
    'plans': [for (final plan in membergatePlansFixture()) plan.toJson()],
  });
  SquareIdentityState badgeIdentity(
    ServiceUserIdentity user,
    String account, {
    String cidLevel = 'visitor',
  }) =>
      SquareIdentityState(
        accountId: account,
        cidNumber: user.cidNumber,
        userIdentity: user,
        cidLevel: cidLevel,
        signMode: CitizenWalletSignMode.hot,
      );
  final avatar = find.byKey(const ValueKey('compose-user-avatar'));
  final badge = find.descendant(of: avatar, matching: find.byType(IdentityBadge));

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final type in SquarePostType.values) {
      testWidgets('$platform ${type.label}发布页只读本人自由会员徽章', (tester) async {
        final account = identity(cidA).accountId;
        local.current = badgeIdentity(badgeUser, account);
        SharedPreferences.setMockInitialValues({
          badgeKey(badgeUser, account): badgeSnapshot('freedom'),
        });
        addTearDown(() => SharedPreferences.setMockInitialValues({}));
        final sessions = _RegisteredSessions();
        final publisher = _HeldPublisher();
        await tester.pumpWidget(
          Provider<SquareSessionProvider>.value(
            value: sessions,
            child: page(type: type, publisher: publisher, platform: platform),
          ),
        );
        await drain(tester);

        final shown = tester.widget<IdentityBadge>(badge);
        expect(shown.style.kind, IdentityBadgeKind.anonymousCitizen);
        expect(shown.style.color, AppTheme.primary);
        expect(shown.style.memberLevel, 'freedom');
        expect(shown.tooltip, '匿名公民 · 自由会员');
        expect(tester.widget<ProfileAvatar>(avatar).watchChain, isFalse);
        expect(sessions.calls, 0);
        expect(publisher.calls, 0);

        await tester.pumpWidget(const SizedBox());
        await drain(tester);
      });
    }
  }

  testWidgets('发布徽章在同号切换钱包或登记链时只使用对应快照', (tester) async {
    final firstAccount = identity(cidA).accountId;
    final secondAccount = identity(cidB).accountId;
    const otherChain = ServiceUserIdentity(
      cidNumber: cidA,
      chainId: 'other-chain',
      genesisHash: '0x2222222222222222222222222222222222222222222222222222222222222222',
    );
    local.current = badgeIdentity(badgeUser, firstAccount);
    SharedPreferences.setMockInitialValues({
      badgeKey(badgeUser, firstAccount): badgeSnapshot('freedom'),
      badgeKey(badgeUser, secondAccount): badgeSnapshot('democracy'),
      badgeKey(otherChain, secondAccount): badgeSnapshot('spark', expired: true),
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    await tester.pumpWidget(page());
    await drain(tester);
    expect(tester.widget<IdentityBadge>(badge).style.memberLevel, 'freedom');

    local.current = badgeIdentity(badgeUser, secondAccount);
    revision.value++;
    await drain(tester);
    expect(tester.widget<IdentityBadge>(badge).style.memberLevel, 'democracy');

    local.current = badgeIdentity(
      otherChain,
      secondAccount,
      cidLevel: 'candidate',
    );
    revision.value++;
    await drain(tester);
    final shown = tester.widget<IdentityBadge>(badge).style;
    expect(shown.kind, IdentityBadgeKind.candidateCitizen);
    expect(shown.color, AppTheme.identityBadgeWithoutMembership);
    expect(shown.memberLevel, isNull);

    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });

  for (final type in SquarePostType.values) {
    testWidgets('${type.label}头像右侧默认公开，选择只提供三档', (tester) async {
      await tester.pumpWidget(page(type: type));
      await drain(tester);
      final control = find.byKey(const ValueKey('compose-visibility'));
      final avatar = find.byKey(const ValueKey('compose-user-avatar'));
      expect(tester.getTopLeft(control).dx, tester.getTopRight(avatar).dx + 8);
      expect(
        find.descendant(of: control, matching: find.text('公开可见')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: control,
          matching: find.byIcon(Icons.chevron_right),
        ),
        findsOneWidget,
      );
      final button = tester.widget<TextButton>(control);
      expect(button.style?.shape?.resolve({}), isA<StadiumBorder>());
      expect(
        button.style?.backgroundColor?.resolve({}),
        Theme.of(tester.element(control)).scaffoldBackgroundColor,
      );
      expect(button.style?.foregroundColor?.resolve({}), AppTheme.primary);
      expect(button.style?.side?.resolve({})?.color, AppTheme.primary);
      expect(tester.widget<ProfileAvatar>(avatar).size, 40);
      expect(
        find.byKey(const ValueKey('compose-visibility-chevron')),
        findsOneWidget,
      );
      final chevron = tester.widget<RotatedBox>(
        find.byKey(const ValueKey('compose-visibility-chevron')),
      );
      expect(chevron.quarterTurns, 1);
      final label = tester.widget<Text>(
        find.descendant(of: control, matching: find.text('公开可见')),
      );
      final theme = Theme.of(tester.element(control));
      expect(
        label.style?.fontSize,
        theme.inputDecorationTheme.hintStyle?.fontSize ??
            theme.textTheme.bodyLarge?.fontSize,
      );
      await tester.tap(control);
      await tester.pumpAndSettle();
      expect(
        find.byType(RadioListTile<SquarePostVisibility>),
        findsNWidgets(3),
      );
      expect(find.text('关注我的可见'), findsNothing);
      await tester.tap(find.text('公民圈可见'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: control, matching: find.text('公民圈可见')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(of: control, matching: find.text('公民圈可见')),
            )
            .style,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      await drain(tester);
    });
  }

  testWidgets('范围随草稿保存，切换身份不沿用原范围', (tester) async {
    await tester.pumpWidget(page(initial: '已输入正文'));
    await drain(tester);
    await tester.tap(find.byKey(const ValueKey('compose-visibility')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅主页可见'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 850));
    await drain(tester);
    expect(drafts.writes.last.postVisibility, SquarePostVisibility.profile);
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('compose-visibility')),
        matching: find.text('公开可见'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('切CID保存原内容到原CID，编辑器清空且新内容归属新CID', (tester) async {
    await tester.pumpWidget(page(initial: '初始内容'));
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '甲的草稿',
    );
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('document-text-field')),
    );
    expect(field.controller!.text, isEmpty);
    expect(
      drafts.writes.any((r) => r.cidNumber == cidA && r.text == '甲的草稿'),
      isTrue,
    );
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '乙的草稿',
    );
    await tester.pump(const Duration(milliseconds: 850));
    await drain(tester);
    expect(
      drafts.writes
          .where((r) => r.cidNumber == cidB)
          .every((r) => r.text == '乙的草稿'),
      isTrue,
    );
    expect(
      drafts.writes.any((r) => r.cidNumber == cidB && r.text == '乙的草稿'),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('草稿箱打开期间跟随CID切换，选中的内容回到正确编辑身份', (tester) async {
    for (final (cid, text) in [(cidA, '甲已有草稿'), (cidB, '乙已有草稿')]) {
      drafts.rows[(cid, 'saved')] = SquareComposeDraft(
        cidNumber: cid,
        draftId: 'saved',
        postType: SquarePostType.document,
        text: text,
        media: const [],
        updatedAt: 1,
      );
    }
    await tester.pumpWidget(page());
    await drain(tester);
    await tester.tap(find.text('草稿'));
    await drain(tester);
    expect(find.text('甲已有草稿'), findsOneWidget);
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    expect(find.text('甲已有草稿'), findsNothing);
    expect(find.text('乙已有草稿'), findsOneWidget);
    await tester.tap(find.text('乙已有草稿'));
    await drain(tester);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('document-text-field')),
    );
    expect(field.controller!.text, '乙已有草稿');
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
    expect(
      drafts.writes
          .where((r) => r.text == '乙已有草稿')
          .every((r) => r.cidNumber == cidB),
      isTrue,
    );
  });
  testWidgets('迟到保存只更新原草稿标记，不删除新CID空草稿', (tester) async {
    drafts.saveGate = Completer<void>();
    await tester.pumpWidget(page());
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '慢保存',
    );
    await tester.pump(const Duration(milliseconds: 850));
    await drain(tester);
    expect(drafts.writes, hasLength(1));
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    await tester.tap(find.text('草稿'));
    await tester.pump();
    drafts.saveGate!.complete();
    await drain(tester);
    expect(find.byType(DraftsPage), findsOneWidget);
    expect(drafts.listed.last, cidB);
    expect(drafts.deleted, isEmpty);
    expect(drafts.writes.every((r) => r.cidNumber == cidA), isTrue);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('旧本地身份迟到只补存原CID，不覆盖新CID编辑器', (tester) async {
    local.held.add(Completer<SquareIdentityState>());
    await tester.pumpWidget(page());
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '等待甲身份的文字',
    );
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    local.held[0].complete(identity(cidA));
    await drain(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('document-text-field')))
          .controller!
          .text,
      isEmpty,
    );
    expect(
      drafts.writes.any((r) => r.cidNumber == cidA && r.text == '等待甲身份的文字'),
      isTrue,
    );
    expect(drafts.writes.any((r) => r.cidNumber == cidB), isFalse);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('发布回执迟到不关闭新CID编辑器，也不清除新CID草稿', (tester) async {
    final publishing = _HeldPublisher();
    await tester.pumpWidget(
      Provider<SquareSessionProvider>.value(
        value: _RegisteredSessions(),
        child: page(publisher: publishing),
      ),
    );
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '甲发布的内容',
    );
    await drain(tester);
    await tester.tap(find.text('发布'));
    await drain(tester);
    expect(publishing.calls, 1);
    local.current = identity(cidB);
    revision.value++;
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '乙未发布的草稿',
    );
    await tester.tap(find.text('草稿'));
    await drain(tester);
    expect(find.byType(DraftsPage), findsOneWidget);
    expect(drafts.listed.last, cidB);
    Navigator.of(tester.element(find.byType(DraftsPage))).pop();
    await drain(tester);
    publishing.result.complete(SquarePublishResult(post: _PublishedPost()));
    await drain(tester);
    expect(find.byType(SquareComposePage), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('document-text-field')))
          .controller!
          .text,
      '乙未发布的草稿',
    );
    await tester.pump(const Duration(milliseconds: 850));
    await drain(tester);
    expect(
      drafts.writes.any((r) => r.cidNumber == cidB && r.text == '乙未发布的草稿'),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('同CID本地身份更新保留正在编辑的文字', (tester) async {
    await tester.pumpWidget(page());
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '同一身份的内容',
    );
    revision.value++;
    await drain(tester);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('document-text-field')))
          .controller!
          .text,
      '同一身份的内容',
    );
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
  testWidgets('切仓库旧保存仍写原仓库，新仓库不接收旧内容', (tester) async {
    final other = LocalDrafts();
    await tester.pumpWidget(page());
    await drain(tester);
    await tester.enterText(
      find.byKey(const ValueKey('document-text-field')),
      '原仓库内容',
    );
    await tester.pumpWidget(page(store: other));
    await drain(tester);
    expect(drafts.writes.any((r) => r.text == '原仓库内容'), isTrue);
    expect(other.writes, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await drain(tester);
  });
}

class _HeldPublisher implements SquarePublishService {
  final result = Completer<SquarePublishResult>();
  int calls = 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #publish) {
      calls++;
      return result.future;
    }
    throw StateError('unexpected publish operation');
  }
}

class _RegisteredSessions implements SquareSessionProvider {
  int calls = 0;

  @override
  Future<SquareSession?> ensureContactSession() async {
    calls++;
    return _registeredSession();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls++;
    throw StateError('unexpected session operation');
  }
}

class _PublishedPost implements SquarePost {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('stale result must not be rendered');
}

final _publicationPlan = membergatePlansFixture().firstWhere(
  (plan) => plan.memberLevel == 'democracy',
);

SquareSession _registeredSession({
  String cid = cidA,
  String chainId = 'fixture-chain',
  bool localMembergate = true,
  Future<void> Function()? requireCurrent,
}) {
  final account = identity(cid).accountId;
  final fixture = fakeSquareSession(account);
  return SquareSession(
    userIdentity: ServiceUserIdentity(
      cidNumber: cid,
      chainId: chainId,
      genesisHash: '0x${'00' * 32}',
    ),
    accountId: account,
    sessionToken: fixture.sessionToken,
    deviceId: fixture.deviceId,
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
    localMembergate: localMembergate
        ? (
            origin: 'https://square.test',
            fingerprint: sha256
                .convert(utf8.encode(fixture.sessionToken))
                .toString(),
          )
        : null,
    authenticateRequest: fixture.authenticateRequest,
    requireCurrent: requireCurrent,
  );
}

class _PublicationFixture {
  _PublicationFixture(this.session, {this.lostFirstReceipt = false});
  final SquareSession session;
  final bool lostFirstReceipt;
  final calls = <String>[];
  String? postId;
  String? visibility;
  Uint8List? original;
  final uploaded = <String, Uint8List>{};
  int submitCount = 0;
  int rulesReads = 0;

  SquareContentClient client() => SquareContentClient(
    baseUrl: 'https://square.test/api/citizenserve',
    httpClient: MockClient((request) async {
      final path = request.url.path;
      calls.add('${request.method} $path');
      if (request.url.host == 'upload.test') {
        expect(request.method, 'PUT');
        expect(request.headers.containsKey('authorization'), isFalse);
        uploaded[path] = request.bodyBytes;
        return http.Response('', 200);
      }
      expect(
        request.headers['authorization'],
        'Bearer ${session.sessionToken}',
      );
      expect(request.headers['x-mls-proof'], isNotEmpty);
      final manifestPath = RegExp(
        r'^/api/citizenserve/8964/uploads/([0-9a-f]{32})/manifest$',
      ).firstMatch(path);
      if (request.method == 'PUT' && manifestPath != null) {
        expect(request.url.queryParameters.keys, ['post_visibility']);
        visibility = request.url.queryParameters['post_visibility'];
        postId = manifestPath.group(1)!;
        original = Uint8List.fromList(request.bodyBytes);
        final manifest =
            jsonDecode(utf8.decode(original!)) as Map<String, dynamic>;
        final items = manifest['media_items'] as List;
        return _json({
          'is_ok': true,
          'uploads': [
            for (var i = 0; i < items.length; i++)
              for (final role in ['source', 'thumbnail'])
                if (!uploaded.containsKey('/$postId/$i/$role'))
                  {
                    'media_index': i,
                    'object_role': role,
                    'object_key': '$postId/$i/$role',
                    'upload': {
                      'http_method': 'PUT',
                      'url': 'https://upload.test/$postId/$i/$role',
                      'expires_at': session.expiresAt,
                      'headers': {'content-type': 'image/webp'},
                    },
                  },
          ],
        });
      }
      if (request.method == 'POST' &&
          path == '/api/citizenserve/8964/uploads/$postId/complete') {
        expect(request.bodyBytes, isEmpty);
        return _json({'is_ok': true, 'state': 'complete'});
      }
      if (request.method == 'POST' && path == '/api/citizenserve/8964/posts') {
        expect(jsonDecode(request.body), {'post_id': postId});
        submitCount++;
        if (lostFirstReceipt && submitCount == 1) {
          return _json({
            'is_ok': false,
            'error_code': 'publication_result_unknown',
          }, 503);
        }
        return _json({
          'is_ok': true,
          'post': {
            ...session.userIdentity.toJson(),
            'post_id': postId,
            'post_type': 'document',
            'post_category': 'campaign',
            'post_visibility': visibility,
            'post_state': 'published',
            'content_hash': sha256.convert(original!).toString(),
            'published_at': 1800000000000,
            'storage_until': 1800100000000,
          },
        });
      }
      if (request.method == 'DELETE' && path == '/api/citizenserve/8964/posts/old-post') {
        return _json({'is_ok': true, 'state': 'pending'});
      }
      throw StateError('发帖不允许请求 ${request.url}');
    }),
  );

  Future<SquareResourceAuthorization> rules(SquareSession current) async {
    expect(current.userIdentity, session.userIdentity);
    rulesReads++;
    return SquareResourceAuthorization(
      allowed: true,
      validUntil: current.expiresAt,
      plan: _publicationPlan,
      usageState: const SquareMembershipUsageState(),
    );
  }
}

class _RecoveringWriter implements SquareLocalPostWriter {
  int attempts = 0;

  @override
  Future<void> save(SquareLocalPost post, {String? draftId}) async {
    if (++attempts == 1) throw StateError('isolated local write failure');
    await const SquarePostStore().save(post, draftId: draftId);
  }
}

http.Response _json(Map<String, Object?> value, [int status = 200]) =>
    http.Response(
      jsonEncode(value),
      status,
      headers: {'content-type': 'application/json'},
    );

void _registerComposeService() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();

  test('真实会话证明、现有上传和服务端提交，全程只走允许的 HTTPS 请求', () async {
    final session = _registeredSession();
    final fixture = _PublicationFixture(session);
    final api = fixture.client();
    final result =
        await SquarePublishService(
          uploadService: SquareUploadService(
            apiClient: api,
            loadRules: fixture.rules,
          ),
          publicationService: api,
        ).publish(
          session: session,
          draftId: 'direct',
          postType: SquarePostType.document,
          text: '测试发布',
          mediaDrafts: const [],
        );
    expect(fixture.calls, [
      'PUT /api/citizenserve/8964/uploads/${fixture.postId}/manifest',
      'POST /api/citizenserve/8964/uploads/${fixture.postId}/complete',
      'POST /api/citizenserve/8964/posts',
    ]);
    expect(fixture.rulesReads, 1);
    expect(result.post.hasPublishedIdentity, isTrue);
    expect(result.post.postCategory, SquarePostCategory.campaign);
    expect(result.post.chainBlock, isNull);
    final saved = await const SquarePostStore().read(
      cidNumber: cidA,
      postId: fixture.postId!,
    );
    expect(saved?.owner, session.userIdentity);
    expect(saved?.manifestBytes, orderedEquals(fixture.original!));
    expect(saved?.storageUntil, 1800100000000);
  });

  test('图片直传原件与缩略图，服务端提交与重试沿用同一 ID', () async {
    final session = _registeredSession();
    final fixture = _PublicationFixture(session);
    final api = fixture.client();
    final dir = await Directory.systemTemp.createTemp(
      'square-publication-media-',
    );
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/source.png');
    await source.writeAsBytes(img.encodePng(img.Image(width: 48, height: 36)));
    final processor = SquareMediaProcessor(
      temporaryDirectoryFactory: () async =>
          Directory('${dir.path}/processing'),
      imageCompressOperation:
          ({
            required inputPath,
            required outputPath,
            required width,
            required height,
            required quality,
          }) async {
            final output = File(outputPath);
            await output.writeAsBytes(
              img.encodePng(img.Image(width: width, height: height)),
            );
            return XFile(output.path);
          },
    );
    final service = SquarePublishService(
      uploadService: SquareUploadService(
        apiClient: api,
        mediaProcessor: processor,
        loadRules: fixture.rules,
      ),
      publicationService: api,
    );
    final result = await service.publish(
      session: session,
      draftId: 'photo',
      postType: SquarePostType.document,
      text: '图片帖子',
      mediaDrafts: [
        SquareLocalMediaDraft(
          mediaKind: SquareMediaKind.image,
          path: source.path,
          fileName: 'source.png',
          contentType: 'image/png',
          byteSize: await source.length(),
        ),
      ],
    );
    final id = result.post.postId;
    expect(fixture.calls, [
      'PUT /api/citizenserve/8964/uploads/$id/manifest',
      'PUT /$id/0/source',
      'PUT /$id/0/thumbnail',
      'POST /api/citizenserve/8964/uploads/$id/complete',
      'POST /api/citizenserve/8964/posts',
    ]);
    final raw =
        jsonDecode(utf8.decode(fixture.original!)) as Map<String, dynamic>;
    final media = (raw['media_items'] as List).single as Map<String, dynamic>;
    expect(media.keys, [
      'file_name',
      'media_kind',
      'byte_size',
      'body_hash',
      'pixel_width',
      'pixel_height',
      'video_secs',
      'preview_bytes',
      'preview_hash',
    ]);
    expect(media['video_secs'], isNull);
    expect(
      sha256.convert(fixture.uploaded['/$id/0/source']!).toString(),
      media['body_hash'],
    );
    expect(
      sha256.convert(fixture.uploaded['/$id/0/thumbnail']!).toString(),
      media['preview_hash'],
    );
    expect(result.post.mediaItems, hasLength(1));
    expect(await Directory('${dir.path}/processing').exists(), isFalse);
  });

  test('提交回执丢失后复用原发布 ID，接续不重取权益、不重新上传', () async {
    final session = _registeredSession();
    final fixture = _PublicationFixture(session, lostFirstReceipt: true);
    final api = fixture.client();
    final publisher = SquarePublishService(
      uploadService: SquareUploadService(
        apiClient: api,
        loadRules: fixture.rules,
      ),
      publicationService: api,
    );
    Future<SquarePublishResult> post(SquarePostVisibility visibility) =>
        publisher.publish(
          session: session,
          draftId: 'lost',
          postType: SquarePostType.document,
          postVisibility: visibility,
          text: '测试发布',
          mediaDrafts: const [],
        );
    await expectLater(
      post(SquarePostVisibility.circle),
      throwsA(isA<SquareApiException>()),
    );
    final pending = await const SquarePostStore().readPublication(
      cidA,
      'lost',
      owner: session.userIdentity,
    );
    expect(pending?.jobState, 'uploaded');
    final result = await post(SquarePostVisibility.public);
    expect(result.post.postId, pending?.postId);
    expect(result.post.postVisibility, SquarePostVisibility.circle);
    expect(fixture.rulesReads, 1);
    expect(fixture.calls.where((call) => call.startsWith('PUT')).length, 1);
    expect(fixture.submitCount, 2);
  });

  test('未接入本地权益时拒绝发帖，不访问旧会员门禁', () async {
    final session = _registeredSession(localMembergate: false);
    final fixture = _PublicationFixture(session);
    final api = fixture.client();
    final uploader = SquareUploadService(apiClient: api);
    await expectLater(
      SquarePublishService(
        uploadService: uploader,
        publicationService: api,
      ).publish(
        session: session,
        draftId: 'disabled',
        postType: SquarePostType.document,
        text: '测试发布',
        mediaDrafts: const [],
      ),
      throwsA(
        isA<SquareApiException>().having(
          (error) => error.errorCode,
          'code',
          'square_local_entitlement_unavailable',
        ),
      ),
    );
    expect(fixture.calls, isEmpty);
  });

  test('发布成功但本机收尾失败，再试只存本机副本', () async {
    final session = _registeredSession();
    final fixture = _PublicationFixture(session);
    final api = fixture.client();
    final writer = _RecoveringWriter();
    final service = SquarePublishService(
      uploadService: SquareUploadService(
        apiClient: api,
        loadRules: fixture.rules,
      ),
      publicationService: api,
      localPostWriter: writer,
    );
    Future<SquarePublishResult> publish() => service.publish(
      session: session,
      draftId: 'local-recovery',
      postType: SquarePostType.document,
      text: '发布已完成',
      mediaDrafts: const [],
    );
    final first = await publish();
    expect(first.completionWarning, isNotNull);
    final calls = List.of(fixture.calls);
    final second = await publish();
    expect(second.completionWarning, isNull);
    expect(second.post.postId, first.post.postId);
    expect(fixture.calls, calls);
    expect(writer.attempts, 2);
  });

  test('同 CID 的另一登记链不能恢复已保存的发布 ID', () async {
    final session = _registeredSession();
    final fixture = _PublicationFixture(session, lostFirstReceipt: true);
    final api = fixture.client();
    final publisher = SquarePublishService(
      uploadService: SquareUploadService(
        apiClient: api,
        loadRules: fixture.rules,
      ),
      publicationService: api,
    );
    Future<SquarePublishResult> publish(SquareSession current) =>
        publisher.publish(
          session: current,
          draftId: 'isolated',
          postType: SquarePostType.document,
          text: '测试发布',
          mediaDrafts: const [],
        );
    await expectLater(publish(session), throwsA(isA<SquareApiException>()));
    final calls = fixture.calls.length;
    await expectLater(
      publish(_registeredSession(chainId: 'other-chain')),
      throwsA(isA<SquarePostStoreException>()),
    );
    expect(fixture.calls, hasLength(calls));
  });
}

void main() {
  group('compose body', _registerComposeBody);
  group('compose page', _registerComposePage);
  group('compose service', _registerComposeService);
}
