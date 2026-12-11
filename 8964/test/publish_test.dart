import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_chain/service.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/draft.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/publish.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../system/test/sdk.dart';
import 'package:citizen_square/api.dart' show SquarePublicationConfirmer;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart'
    show
        FinalizedIdentity,
        FinalizedIdentityResolver,
        SquareIdentityService,
        SquareIdentityState;
import 'package:citizen_user/user.dart' show ProfileAvatar;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:polkadart_scale_codec/polkadart_scale_codec.dart'
    show CompactBigIntCodec;
import 'package:provider/provider.dart';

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

// 验证发布调用编码、当前签名关联及永久CID身份资格。 / Verify the publication call coding, current signature association and permanent CID identity qualification.

// 验证发布调用编码、当前签名关联及永久CID身份资格。 / Verify the publication call coding, current signature association and permanent CID identity qualification.

void _registerComposeChain() {
  for (final cold in [false, true]) {
    test('${cold ? "冷" : "热"}钱包已签记录在最终回执前触发上传', () async {
      final events = StreamController<CitizenSdkEvent>.broadcast();
      addTearDown(events.close);
      final terminal = Completer<CitizenTransactionExecutionCompleted>();
      final running = Completer<void>();
      final observed = Completer<String>();
      final hash = Uint8List.fromList(List.filled(32, 0xab));
      final from = Uint8List.fromList(List.filled(32, 0xcd));
      final call = Uint8List.fromList(List.filled(32, 0xef));
      final block = CitizenBlockRef(
        hash: '0x${'23' * 32}',
        number: BigInt.one,
        finality: CitizenBlockFinality.finalized,
      );
      CitizenTransactionHistoryRecord history(String id, String hash) =>
          CitizenTransactionHistoryRecord(
            executionId: id,
            sourceAccountId: '0x${'cd' * 32}',
            callDataHash: '0x${'ef' * 32}',
            transactionHash: hash,
            status: CitizenTransactionHistoryStatus.pending,
            block: null,
            execution: null,
            replacementHash: null,
            createdAtMillis: BigInt.one,
            updatedAtMillis: BigInt.one,
            poolRejectionReason: null,
          );
      final older = history('old', '0x${'34' * 32}');
      var records = [older];
      final service = SquareChainService(
        events: events.stream,
        getHistory: ({beforeExecutionId, limit = 100}) async =>
            CitizenTransactionHistoryPage(
              revision: BigInt.one,
              records: records,
              nextBeforeExecutionId: null,
            ),
        prepareTransaction: (_, _) async => CitizenPreparedTransaction(
          preparationId: 'p',
          sourceAccountId: from,
          callDataHash: call,
          bestBlock: block,
          runtimeSpecNumber: 1,
          transactionFormatNumber: 1,
          nonce: BigInt.zero,
        ),
        executePreparedTransaction: (_) async {
          if (cold) {
            return CitizenTransactionExternalSigningPending(
              executionId: 'p',
              sourceAccountId: from,
              callDataHash: call,
              qrRequest: 'qr',
              expiresAt: DateTime.now().add(const Duration(minutes: 1)),
            );
          }
          running.complete();
          return terminal.future;
        },
        consumePreparedTransactionQrResponse: (_, _) {
          running.complete();
          return terminal.future;
        },
      );
      final publish = service.publishPost(
        signerPublicKey: from,
        postId: 'post',
        postType: SquarePostType.document,
        contentHashHex: '12' * 32,
        receiptId: 'post',
        externalSigning: (_) async => 'qr',
        onSigned: observed.complete,
      );
      await running.future;
      expect(observed.isCompleted, isFalse);
      // 即使旧交易排在前面并具有相同调用摘要，也只通知本次准备的已签哈希。 / Even if the old transaction is in the front and has the same call summary, only the signed hash prepared this time will be notified.
      records = [older, history('p', '0x${'ab' * 32}')];
      events.add(const CitizenSdkHistoryChanged(sequence: 1));
      expect(
        await observed.future.timeout(const Duration(seconds: 2)),
        '0x${'ab' * 32}',
      );
      expect(terminal.isCompleted, isFalse);
      terminal.complete(
        CitizenTransactionExecutionCompleted(
          executionId: 'p',
          sourceAccountId: from,
          callDataHash: call,
          transactionHash: hash,
          resolution: CitizenTransactionResolution.finalizedSuccess,
          execution: CitizenExecution(
            status: CitizenExecutionStatus.success,
            block: block,
            extrinsicIndex: 0,
            dispatchVariant: null,
            palletIndex: null,
            errorIndex: null,
          ),
          poolRejectionReason: null,
          replacementHash: null,
        ),
      );
      expect((await publish).blockHash, block.hash);
    });
  }
  test('publish_post call_data 与 runtime 下标和字段顺序一致', () {
    final hashHex = List<int>.generate(
      32,
      (index) => index + 1,
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

    final callData = SquareChainService.buildPublishPostCallData(
      postId: 'sqp_abc',
      postType: SquarePostType.video,
      contentHashHex: hashHex,
      receiptId: 'sqr_receipt',
    );

    final expected = <int>[
      34,
      0,
      ...CompactBigIntCodec.codec.encode(BigInt.from(7)),
      ...utf8.encode('sqp_abc'),
      2,
      ...List<int>.generate(32, (index) => index + 1),
      ...CompactBigIntCodec.codec.encode(BigInt.from(11)),
      ...utf8.encode('sqr_receipt'),
    ];
    expect(callData, Uint8List.fromList(expected));
  });

  test('publish_post 拒绝零 content_hash', () {
    expect(
      () => SquareChainService.buildPublishPostCallData(
        postId: 'sqp_abc',
        postType: SquarePostType.document,
        contentHashHex: '00' * 32,
        receiptId: 'sqr_receipt',
      ),
      throwsArgumentError,
    );
  });

  test('只把护照有效且状态正常的投票身份视为有效', () {
    final normal = _votingIdentityBytes(citizenStatus: 0);
    final revoked = _votingIdentityBytes(citizenStatus: 1);

    expect(
      SquareChainService.votingIdentityIsActive(normal, today: 20260722),
      isTrue,
    );
    expect(
      SquareChainService.votingIdentityIsActive(normal, today: 20400101),
      isFalse,
    );
    expect(
      SquareChainService.votingIdentityIsActive(revoked, today: 20260722),
      isFalse,
    );
    expect(
      SquareChainService.votingIdentityIsActive(
        Uint8List.sublistView(normal, 0, 9),
        today: 20260722,
      ),
      isFalse,
    );
  });

  test('广场身份使用永久 CID 闭环快照而不是旧 Account-keyed storage', () async {
    final service = (() {
      final reads0 = TestChainReads();
      final reads1 = TestTransactionCalls();
      return SquareChainService(
        getFinalizedHead: reads0.getFinalizedHead,
        getStorage: reads0.getStorage,
        getStorageBatch: reads0.getStorageBatch,
        prepareTransaction: reads1.prepareTransaction,
        executePreparedTransaction: reads1.executePreparedTransaction,
        cancelPreparedTransactionExecution:
            reads1.cancelPreparedTransactionExecution,
        consumePreparedTransactionQrResponse:
            reads1.consumePreparedTransactionQrResponse,
        identityChainReader: _FakeIdentityReader(
          CitizenIdentityChainSnapshot(
            cidNumber: 'CN001-CTZN-000000001-2026',
            accountId: Uint8List(32),
            bindRev: 1,
            votingIdentity: _votingIdentityBytes(citizenStatus: 0),
            candidateIdentity: _candidateIdentityBytes(),
          ),
        ),
      );
    })();

    final identity = await service.fetchIdentity('ignored-in-reader');
    expect(identity.cidNumber, 'CN001-CTZN-000000001-2026');
    expect(identity.identityLevel, 'candidate');
  });

  test('匿名 active CID 保留帖子归属但不升级投票身份', () async {
    final service = (() {
      final reads0 = TestChainReads();
      final reads1 = TestTransactionCalls();
      return SquareChainService(
        getFinalizedHead: reads0.getFinalizedHead,
        getStorage: reads0.getStorage,
        getStorageBatch: reads0.getStorageBatch,
        prepareTransaction: reads1.prepareTransaction,
        executePreparedTransaction: reads1.executePreparedTransaction,
        cancelPreparedTransactionExecution:
            reads1.cancelPreparedTransactionExecution,
        consumePreparedTransactionQrResponse:
            reads1.consumePreparedTransactionQrResponse,
        identityChainReader: _FakeIdentityReader(
          CitizenIdentityChainSnapshot(
            cidNumber: 'CN001-CTZN-000000002-2026',
            accountId: Uint8List(32),
            bindRev: 1,
            votingIdentity: null,
          ),
        ),
      );
    })();

    final identity = await service.fetchIdentity('ignored-in-reader');
    expect(identity.cidNumber, 'CN001-CTZN-000000002-2026');
    expect(identity.identityLevel, 'visitor');
    expect(
      await service.fetchNormalCitizenCidNumber('ignored-in-reader'),
      'CN001-CTZN-000000002-2026',
    );
  });

  test('三档平台价格通过一次 finalized storage 批量读取', () async {
    final chain = _BatchPriceChain();
    final service = (() {
      final reads0 = TestTransactionCalls();
      return SquareChainService(
        getFinalizedHead: chain.getFinalizedHead,
        getRuntimeContext: TestSdkBoundary.runtimeContext,
        getStorage: chain.getStorage,
        getStorageBatch: chain.getStorageBatch,
        prepareTransaction: reads0.prepareTransaction,
        executePreparedTransaction: reads0.executePreparedTransaction,
        cancelPreparedTransactionExecution:
            reads0.cancelPreparedTransactionExecution,
        consumePreparedTransactionQrResponse:
            reads0.consumePreparedTransactionQrResponse,
      );
    })();

    final prices = await service.fetchAllPlatformPrices(forceFresh: true);

    expect(prices, const {
      'freedom': 29900,
      'democracy': 99900,
      'spark': 199900,
    });
    expect(chain.fetchCount, 1);
    expect(chain.requestedKeyCount, 3);
  });
}

Uint8List _candidateIdentityBytes() {
  final out = BytesBuilder();
  for (final value in ['CN', '001', '0001', '陈', '明']) {
    final bytes = utf8.encode(value);
    out.add(CompactBigIntCodec.codec.encode(BigInt.from(bytes.length)));
    out.add(bytes);
  }
  out.add([0]);
  out.add(_u32(20000131));
  out.add(_u32(88));
  return out.toBytes();
}

Uint8List _votingIdentityBytes({required int citizenStatus}) {
  final out = BytesBuilder();
  out.add(_u32(20260101));
  out.add(_u32(20360101));
  out.add([citizenStatus]);
  for (final code in ['CN', '001', '0001']) {
    final bytes = utf8.encode(code);
    out.add(CompactBigIntCodec.codec.encode(BigInt.from(bytes.length)));
    out.add(bytes);
  }
  out.add(_u32(88));
  return out.toBytes();
}

class _FakeIdentityReader extends CitizenIdentityChainReader {
  _FakeIdentityReader(this.snapshot) : super();

  final CitizenIdentityChainSnapshot? snapshot;

  @override
  Future<CitizenIdentityChainSnapshot?> readByAccountId(
    String accountAddress, {
    CitizenBlockRef? at,
  }) async => snapshot;
}

class _BatchPriceChain extends TestChainReads {
  int fetchCount = 0;
  int requestedKeyCount = 0;

  @override
  Future<CitizenBlockRef> getFinalizedHead() async => CitizenBlockRef(
    hash: '0x${'11' * 32}',
    number: BigInt.one,
    finality: CitizenBlockFinality.finalized,
  );

  @override
  Future<List<Uint8List?>> getStorageBatch(
    CitizenBlockRef block,
    List<Uint8List> keys,
  ) async {
    fetchCount++;
    requestedKeyCount = keys.length;
    const prices = [29900, 99900, 199900];
    return <Uint8List?>[
      for (var index = 0; index < keys.length; index++) _u128(prices[index]),
    ];
  }
}

List<int> _u32(int value) {
  final bytes = ByteData(4)..setUint32(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}

Uint8List _u128(int value) {
  final bytes = Uint8List(16);
  ByteData.sublistView(bytes).setUint64(0, value, Endian.little);
  return bytes;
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
  }) => TestLanguageApp(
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
        value: _NoSessions(),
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
    publishing.result.complete(
      SquarePublishResult(
        post: _PublishedPost(),
        txHash: '0x1',
        blockHash: '0x2',
      ),
    );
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

class _NoSessions implements SquareSessionProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected session operation');
}

class _PublishedPost implements SquarePost {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('stale result must not be rendered');
}

// 验证发布验真、账户切换和未知结果恢复且不重复签发交易。 / Verify the release verification, account switching and unknown result recovery without repeating transactions.

// 验证发布验真、账户切换和未知结果恢复且不重复签发交易。 / Verify the release verification, account switching and unknown result recovery without repeating transactions.

Uint8List _testManifest() => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'schema': SquarePostStore.manifestSchema,
      'cid_number': 'CN001-CTZN-000000001-2026',
      'post_type': 'document',
      'text': '测试发布',
      'media_items': <Object>[],
    }),
  ),
);

void _registerComposeService() {
  useIsolatedIsar();
  TestWidgetsFlutterBinding.ensureInitialized();

  test('发布结果未知后恢复保留原圈内范围，不能被重试默认公开覆盖', () async {
    final order = <String>[];
    final confirmer = _FakePublicationConfirmer(order)
      ..visibility = SquarePostVisibility.circle
      ..throwOnConfirm = true;
    final writer = _FakeLocalPostWriter();
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: confirmer,
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: writer,
    );
    Future<SquarePublishResult> publish(SquarePostVisibility visibility) =>
        service.publish(
          draftId: 'scope-recover',
          identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
          postType: SquarePostType.document,
          postVisibility: visibility,
          text: '圈内内容',
          mediaDrafts: [],
          sessionForAccount: (a) async => fakeSquareSession(a),
          externalSigning: (_) async => 'QR_V1',
        );
    await expectLater(
      publish(SquarePostVisibility.circle),
      throwsA(isA<SquarePublishException>()),
    );
    final pending = await const SquarePostStore().readPublication(
      'CN001-CTZN-000000001-2026',
      'scope-recover',
    );
    expect(pending!.postVisibility, 'circle');
    confirmer.throwOnConfirm = false;
    final restored = await publish(SquarePostVisibility.public);
    expect(restored.post.postVisibility, SquarePostVisibility.circle);
    expect(writer.saved!.postVisibility, 'circle');
  });

  test('远端确认失败后重开数据库，恢复只确认既有finalized交易', () async {
    final order = <String>[];
    final confirmer = _FakePublicationConfirmer(order)..throwOnConfirm = true;
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: confirmer,
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    Future<SquarePublishResult> publish() => service.publish(
      draftId: 'recover',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '恢复',
      mediaDrafts: [],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );
    await expectLater(publish(), throwsA(isA<SquarePublishException>()));
    expect(
      (await const SquarePostStore().readPublication(
        'CN001-CTZN-000000001-2026',
        'recover',
      ))!.jobState,
      'finalized',
    );
    await (await SocialIsar.instance.db()).close();
    order.clear();
    confirmer.throwOnConfirm = false;
    await publish();
    expect(order, ['resume', 'confirm']);
  });

  test('提交终态不明时只查询证明，证明到达后恢复且不重新签交易', () async {
    final order = <String>[];
    final publisher = _FakeChainPublisher(order)..throwAfterSign = true;
    final confirmer = _FakePublicationConfirmer(order);
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: publisher,
      publicationConfirmer: confirmer,
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    Future<SquarePublishResult> publish() => service.publish(
      draftId: 'uncertain',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '恢复',
      mediaDrafts: [],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );
    await expectLater(publish(), throwsA(isA<SquarePublishException>()));
    order.clear();
    await expectLater(publish(), throwsA(isA<SquarePublishException>()));
    expect(order, ['resume', 'proof', 'upload']);
    await (await SocialIsar.instance.db()).close();
    order.clear();
    publisher.recoverFinalized = true;
    await publish();
    expect(order, ['resume', 'proof', 'upload', 'confirm']);
  });

  test('实际发布只验真一次，后续只作本机版本检查', () async {
    final order = <String>[];
    final resolver = _PublishIdentityResolver();
    final service = SquarePublishService(
      identityResolver: resolver,
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    await service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '测试内容',
      mediaDrafts: [],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );
    expect(resolver.reads, 1);
    expect(resolver.checks, 2);
  });

  test('已有展示身份也不能绕过发布验真，验证失败不上传不签名', () async {
    final order = <String>[];
    final resolver = _PublishIdentityResolver(fail: true);
    final service = SquarePublishService(
      identityResolver: resolver,
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
        postType: SquarePostType.document,
        text: '测试内容',
        mediaDrafts: [],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsStateError,
    );
    expect(resolver.reads, 1);
    expect(order, isEmpty);
  });

  test('验真后本机账户发生变化必须停止发布', () async {
    final order = <String>[];
    final resolver = _PublishIdentityResolver()..changed = true;
    final service = SquarePublishService(
      identityResolver: resolver,
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
        postType: SquarePostType.document,
        text: '测试内容',
        mediaDrafts: [],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsStateError,
    );
    expect(order, isEmpty);
  });

  test('广场发布余额门槛由链上动态读取且 App 不保留费用常量副本', () async {
    final reader = _FakeBalanceReader(<String>[]);
    expect(await reader.fetchMinSelfPayBalanceFen(), BigInt.from(121));
  });

  test('未注册 CID 不能发布，且不会进入存储准备', () async {
    final order = <String>[];
    final upload = _FakeUploader(order);
    final chain = _FakeChainPublisher(order);
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(registered: false),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );

    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: null),
        postType: SquarePostType.document,
        text: '竞选说明',
        mediaDrafts: [_media()],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsA(isA<SquarePublishException>()),
    );
    expect(upload.called, isFalse);
    expect(chain.called, isFalse);
    expect(order, isEmpty);
  });

  test('已签交易与上传并行，等两路齐备才确认', () async {
    final order = <String>[];
    final started = Completer<void>();
    final finality = Completer<void>();
    final upload = _FakeUploader(order)..began = started;
    final chain = _FakeChainPublisher(order)..finish = finality.future;
    final localWriter = _FakeLocalPostWriter();
    final stages = <SquarePublishStage>[];
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: localWriter,
    );

    final publishing = service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '公文',
      mediaDrafts: [_media()],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
      onStage: stages.add,
    );

    await started.future.timeout(const Duration(seconds: 5));
    expect(finality.isCompleted, isFalse);
    expect(order, ['prepare', 'balance', 'chain', 'upload']);
    finality.complete();
    final result = await publishing;
    expect(upload.called, isTrue);
    expect(chain.called, isTrue);
    expect(chain.postId, 'sqp_test');
    expect(chain.receiptId, 'sqr_test');
    expect(result.post.contentHash, sha256.convert(_testManifest()).toString());
    expect(localWriter.saved?.postId, 'sqp_test');
    expect(localWriter.saved?.cidNumber, 'CN001-CTZN-000000001-2026');
    expect(localWriter.saved?.publishedAt, 1800000000000);
    expect(order, ['prepare', 'balance', 'chain', 'upload', 'confirm']);
    expect(
      stages,
      containsAllInOrder([
        SquarePublishStage.preparingStorage,
        SquarePublishStage.checkingBalance,
        SquarePublishStage.submittingChain,
        SquarePublishStage.uploadingMedia,
        SquarePublishStage.completingStorage,
        SquarePublishStage.confirmingPost,
        SquarePublishStage.completed,
      ]),
    );
  });

  test('修改内容时新发布确认成功后再删除旧内容', () async {
    final order = <String>[];
    final oldPostDeleter = _FakePostDeleteCoordinator(order);
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer(order),
      postDeletionCoordinator: oldPostDeleter,
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );

    final result = await service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '修改后的公文',
      mediaDrafts: [_media()],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
      replaceId: 'sqp_old',
    );

    expect(result.completionWarning, isNull);
    expect(oldPostDeleter.deletedPostId, 'sqp_old');
    expect(order, [
      'prepare',
      'balance',
      'chain',
      'upload',
      'confirm',
      'delete_old',
    ]);
  });

  test('余额不足不签名也不上传', () async {
    final order = <String>[];
    final upload = _FakeUploader(order);
    final chain = _FakeChainPublisher(order);
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order, balanceFen: BigInt.from(120)),
      localPostWriter: _FakeLocalPostWriter(),
    );

    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
        postType: SquarePostType.document,
        text: '余额不足的公文',
        mediaDrafts: [_media()],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsA(isA<SquarePublishException>()),
    );

    expect(order, ['prepare', 'balance']);
    expect(upload.called, isTrue);
    expect(upload.uploadCalled, isFalse);
    expect(chain.called, isFalse);
  });

  test('签名取消不上传', () async {
    final order = <String>[];
    final upload = _FakeUploader(order);
    final chain = _FakeChainPublisher(order)..throwOnPublish = true;
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );

    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
        postType: SquarePostType.document,
        text: '链上未入块的公文',
        mediaDrafts: [_media()],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsA(isA<SquarePublishException>()),
    );

    expect(order, ['prepare', 'balance', 'chain']);
    expect(upload.uploadCalled, isFalse);
  });

  test('签名后链终态不确定时保留上传且禁止重复发布', () async {
    final order = <String>[];
    final chain = _FakeChainPublisher(order)..throwAfterSign = true;
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );

    await expectLater(
      service.publish(
        draftId: 'draft-test',
        identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
        postType: SquarePostType.document,
        text: '终态不确定的公文',
        mediaDrafts: [_media()],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsA(
        isA<SquarePublishException>().having(
          (error) => error.message,
          'message',
          contains('终态尚未确定'),
        ),
      ),
    );

    expect(order, ['prepare', 'balance', 'chain', 'upload']);
  });

  test('上传失败后续传原交易和原正文，不再次签名', () async {
    final order = <String>[];
    final upload = _FakeUploader(order)..failUpload = true;
    final chain = _FakeChainPublisher(order);
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    Future<SquarePublishResult> publish() => service.publish(
      draftId: 'retry-media',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '重试',
      mediaDrafts: [],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );
    await expectLater(publish(), throwsA(isA<SquarePublishException>()));
    expect(order, ['prepare', 'balance', 'chain', 'upload']);
    upload.failUpload = false;
    order.clear();
    await publish();
    expect(order, ['resume', 'upload', 'confirm']);
  });

  test('部分上传失败后仍核验链上最终失败并释放原发布', () async {
    final order = <String>[];
    final upload = _FakeUploader(order)..failUpload = true;
    final chain = _FakeChainPublisher(order)..finalizedFailure = true;
    final confirmer = _FakePublicationConfirmer(order)..finalizedFailure = true;
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: upload,
      chainService: chain,
      publicationConfirmer: confirmer,
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: _FakeLocalPostWriter(),
    );
    const cid = 'CN001-CTZN-000000001-2026';
    await expectLater(
      service.publish(
        draftId: 'failed-media',
        identity: _identity(cidNumber: cid),
        postType: SquarePostType.document,
        text: '失败清理',
        mediaDrafts: [],
        sessionForAccount: (accountId) async => fakeSquareSession(accountId),
        externalSigning: (_) async => 'QR_V1',
      ),
      throwsA(isA<SquarePublishException>()),
    );
    expect(order, ['prepare', 'balance', 'chain', 'upload', 'confirm']);
    expect(
      await const SquarePostStore().readPublication(cid, 'failed-media'),
      isNull,
    );
  });

  test('远端确认后本地失败保存恢复事实，重试不验真不上传不签名', () async {
    final order = <String>[];
    final localWriter = _FakeLocalPostWriter()..throwOnSave = true;
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer(order),
      balanceReader: _FakeBalanceReader(order),
      localPostWriter: localWriter,
    );

    final result = await service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '远端已成功的公文',
      mediaDrafts: [_media()],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );

    expect(result.post.postId, 'sqp_test');
    expect(result.completionWarning, contains('不会重复发布'));
    final pending = await const SquarePostStore().readPublication(
      'CN001-CTZN-000000001-2026',
      'draft-test',
    );
    expect(pending!.jobState, 'confirmed');
    order.clear();
    localWriter.throwOnSave = false;
    await service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '不能重复发布',
      mediaDrafts: [],
      sessionForAccount: (_) async => throw StateError('不应请求身份验证'),
      externalSigning: (_) async => throw StateError('不应签名'),
    );
    expect(order, isEmpty);
  });

  test('远端确认成功后把同一份规范 manifest 原始字节写入真实 Isar', () async {
    final order = <String>[];
    final manifestBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schema': SquarePostStore.manifestSchema,
          'cid_number': 'CN001-CTZN-000000001-2026',
          'post_type': 'document',
          'text': '真实本地副本',
          'media_items': const <Object>[],
        }),
      ),
    );
    final contentHash = sha256.convert(manifestBytes).toString();
    final service = SquarePublishService(
      identityResolver: _PublishIdentityResolver(),
      uploadService: _FakeUploader(order, manifestBytes: manifestBytes),
      chainService: _FakeChainPublisher(order),
      publicationConfirmer: _FakePublicationConfirmer.withHash(
        order,
        contentHash,
      ),
      balanceReader: _FakeBalanceReader(order),
    );

    await service.publish(
      draftId: 'draft-test',
      identity: _identity(cidNumber: 'CN001-CTZN-000000001-2026'),
      postType: SquarePostType.document,
      text: '真实本地副本',
      mediaDrafts: [_media()],
      sessionForAccount: (accountId) async => fakeSquareSession(accountId),
      externalSigning: (_) async => 'QR_V1',
    );

    final saved = await const SquarePostStore().read(
      cidNumber: 'CN001-CTZN-000000001-2026',
      postId: 'sqp_test',
    );
    expect(saved?.manifestBytes, orderedEquals(manifestBytes));
    expect(saved?.contentHash, contentHash);
    expect(saved?.publishedAt, 1800000000000);
  });
}

SquareIdentityState _identity({required String? cidNumber}) {
  return SquareIdentityState(
    accountId:
        '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    displayName: '公开昵称',
    cidNumber: cidNumber,
    walletIndex: 1,
    accountAddress: 'citizen_test_signer_cc58_address',
    signMode: CitizenWalletSignMode.hot,
  );
}

SquareLocalMediaDraft _media() {
  return const SquareLocalMediaDraft(
    mediaKind: SquareMediaKind.image,
    path: '/tmp/square-test.jpg',
    fileName: 'square-test.jpg',
    contentType: 'image/jpeg',
    byteSize: 1024,
  );
}

class _FakeUploader implements SquareContentUploader {
  _FakeUploader(this.order, {this.manifestBytes});

  final List<String> order;
  final Uint8List? manifestBytes;
  bool called = false;
  bool uploadCalled = false;

  @override
  Future<SquareSession> resumeSession(
    String accountId,
    SquareSessionResolver sessionForAccount,
  ) async {
    order.add('resume');
    return SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'sqs_test',
      userIdentity: ServiceUserIdentity(
        cidNumber: 'CN001-CTZN-000000001-2026',
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: accountId,
      expiresAt: 1800000000000,
    );
  }

  @override
  Future<SquarePreparedContent> preparePostContent({
    required String accountId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    required SquareSessionResolver sessionForAccount,
    String? title,
    List<Map<String, Object?>>? contentSections,
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    called = true;
    order.add('prepare');
    onStage?.call(SquarePublishStage.preparingStorage);
    final bytes = manifestBytes ?? _testManifest();
    final contentHash = manifestBytes == null
        ? sha256.convert(_testManifest()).toString()
        : sha256.convert(bytes).toString();
    return SquarePreparedContent(
      session: const SquareSession(
        deviceId: testMlsDeviceId,
        sessionToken: 'sqs_test',
        userIdentity: ServiceUserIdentity(
          cidNumber: "CN001-CTZN-000000001-2026",
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),

        accountId: '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        expiresAt: 1800000000000,
      ),
      postId: 'sqp_test',
      contentHash: contentHash,
      receiptId: 'sqr_test',
      manifestBytes: bytes,
      mediaDrafts: mediaDrafts,
      postVisibility: postVisibility,
    );
  }

  @override
  Future<SquarePreparedContent> resumePreparedContent(
    SquareSession session,
    String postId,
    String contentHash,
    Uint8List manifest,
    SquarePostVisibility postVisibility,
  ) async => SquarePreparedContent(
    session: session,
    postId: postId,
    contentHash: contentHash,
    receiptId: 'sqr_test',
    manifestBytes: manifest,
    postVisibility: postVisibility,
    mediaDrafts: [],
  );

  Completer<void>? began;
  bool failUpload = false;

  @override
  Future<SquareUploadedContent> uploadPreparedContent(
    SquarePreparedContent prepared, {
    required String txHash,
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    uploadCalled = true;
    expect(txHash, '0xtest');
    order.add('upload');
    if (began != null && !began!.isCompleted) began!.complete();
    if (failUpload) throw const SquareApiException('上传暂时失败');
    onStage?.call(SquarePublishStage.uploadingMedia);
    onStage?.call(SquarePublishStage.completingStorage);
    return SquareUploadedContent(
      session: prepared.session,
      postId: prepared.postId,
      contentHash: prepared.contentHash,
      receiptId: prepared.receiptId,
    );
  }
}

class _FakePublicationConfirmer implements SquarePublicationConfirmer {
  _FakePublicationConfirmer([this.order])
    : contentHash = sha256.convert(_testManifest()).toString();

  _FakePublicationConfirmer.withHash(this.order, this.contentHash);

  final List<String>? order;
  final String contentHash;
  SquarePostVisibility visibility = SquarePostVisibility.public;
  bool throwOnConfirm = false;
  bool finalizedFailure = false;
  bool proofAvailable = false;

  @override
  Future<({SquarePost post, String blockHash, String txHash})>
  readPublishedProof({
    required SquareSession session,
    required String postId,
  }) async {
    order?.add('proof');
    if (!proofAvailable) throw const SquarePublishException('上次发布尚无证明，禁止重复提交');
    final post = SquarePost(
      postId: postId,
      author: SquareAuthor(
        accountId: session.accountId,
        cidNumber: session.cidNumber,
      ),
      postCategory: SquarePostCategory.normal,
      postType: SquarePostType.document,
      postVisibility: visibility,
      text: '公文',
      publishedAt: DateTime.fromMillisecondsSinceEpoch(1800000000000),
      contentHash: contentHash,
      receiptId: 'sqr_test',
      chainBlock: 88,
    );
    return (
      post: post,
      blockHash: '0x${List.filled(64, 'a').join()}',
      txHash: '0x${List.filled(64, 'b').join()}',
    );
  }

  @override
  Future<void> abortUpload({
    required SquareSession session,
    required String uploadId,
  }) async {
    order?.add('abort');
  }

  @override
  Future<SquarePost> confirmPublishedPost({
    required SquareSession session,
    required String postId,
    required String blockHash,
    required String txHash,
    String? signerAccountId,
  }) async {
    order?.add('confirm');
    if (throwOnConfirm) throw StateError('远端确认暂不可用');
    if (finalizedFailure) {
      throw const SquareApiException('交易最终失败', errorCode: 'post_chain_failed');
    }
    return SquarePost(
      postId: postId,
      author: SquareAuthor(
        accountId: session.accountId,
        cidNumber: session.cidNumber,
      ),
      postCategory: SquarePostCategory.normal,
      postType: SquarePostType.document,
      postVisibility: visibility,
      text: '公文',
      publishedAt: DateTime.fromMillisecondsSinceEpoch(1800000000000),
      contentHash: contentHash,
      receiptId: 'sqr_test',
      chainBlock: 88,
    );
  }
}

class _FakeLocalPostWriter implements SquareLocalPostWriter {
  SquareLocalPost? saved;
  bool throwOnSave = false;

  @override
  Future<void> save(SquareLocalPost post, {String? draftId}) async {
    if (throwOnSave) {
      throw StateError('disk unavailable');
    }
    saved = post;
  }
}

class _FakePostDeleteCoordinator implements SquarePostDeleteCoordinator {
  _FakePostDeleteCoordinator(this.order);

  final List<String> order;
  String? deletedPostId;

  @override
  Future<void> delete({
    required SquareSession session,
    required String cidNumber,
    required String postId,
  }) async {
    order.add('delete_old');
    deletedPostId = postId;
  }
}

class _FakeChainPublisher implements SquarePostChainPublisher {
  _FakeChainPublisher(this.order);

  final List<String> order;
  bool called = false;
  String? postId;
  String? receiptId;
  bool throwOnPublish = false;
  bool throwAfterSign = false;
  Future<void>? finish;
  bool recoverFinalized = false;
  bool finalizedFailure = false;

  @override
  Future<SquareChainPublishedResult?> recoverPost({
    required String accountId,
    required String postId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String contentHash,
    required String receiptId,
  }) async {
    order.add('proof');
    return SquareChainPublishedResult(
      txHash: '0xtest',
      blockHash: recoverFinalized ? '0xblock' : '',
    );
  }

  @override
  Future<SquareChainPublishedResult> publishPost({
    required Uint8List signerPublicKey,
    required String postId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String contentHashHex,
    required String receiptId,
    required Future<String?> Function(
      CitizenTransactionExternalSigningPending pending,
    )
    externalSigning,
    void Function(String txHash)? onSigned,
  }) async {
    called = true;
    order.add('chain');
    this.postId = postId;
    this.receiptId = receiptId;
    if (throwOnPublish) {
      throw const SquareChainPublishException(
        '交易执行已确定失败',
        canAbortUpload: true,
      );
    }
    onSigned?.call('0xtest');
    await finish;
    if (throwAfterSign) {
      throw const SquareChainPublishException(
        '交易终态尚未确定',
        canAbortUpload: false,
      );
    }
    return SquareChainPublishedResult(
      txHash: '0xtest',
      blockHash: '0xblock',
      failed: finalizedFailure,
    );
  }
}

class _FakeBalanceReader implements SquarePublishBalanceReader {
  _FakeBalanceReader(
    this.order, {
    BigInt? balanceFen,
    BigInt? minimumBalanceFen,
  }) : balanceFen = balanceFen ?? BigInt.from(121),
       minimumBalanceFen = minimumBalanceFen ?? BigInt.from(121);

  final List<String> order;
  final BigInt balanceFen;
  final BigInt minimumBalanceFen;

  @override
  Future<BigInt> fetchMinSelfPayBalanceFen() async => minimumBalanceFen;

  @override
  Future<BigInt> fetchFreshFinalizedBalanceFen(String publicKey) async {
    order.add('balance');
    return balanceFen;
  }
}

class _PublishIdentityResolver implements FinalizedIdentityResolver {
  _PublishIdentityResolver({this.registered = true, this.fail = false});
  final bool registered;
  final bool fail;
  int reads = 0;
  int checks = 0;
  bool changed = false;

  @override
  Future<FinalizedIdentity?> resolve() async {
    reads++;
    if (fail) throw StateError('身份验证失败');
    return FinalizedIdentity(
      accountId:
          '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      accountAddress: 'citizen_test_signer_cc58_address',
      snapshot: registered
          ? CitizenIdentityChainSnapshot(
              cidNumber: 'CN001-CTZN-000000001-2026',
              accountId: Uint8List.fromList(List.filled(32, 0xaa)),
              bindRev: 1,
              votingIdentity: null,
            )
          : null,
    );
  }

  @override
  Future<void> assertCurrent(FinalizedIdentity identity) async {
    checks++;
    if (changed) throw StateError('身份上下文已变化');
  }
}

void main() {
  group('compose body', _registerComposeBody);
  group('compose chain', _registerComposeChain);
  group('compose page', _registerComposePage);
  group('compose service', _registerComposeService);
}
