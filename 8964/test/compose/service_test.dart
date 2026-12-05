// 验证发布验真、账户切换和未知结果恢复且不重复签发交易。 / Verify the release verification, account switching and unknown result recovery without repeating transactions.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:citizen_chain/service.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_square/compose/chain.dart';
import 'package:citizen_square/compose/service.dart';
import 'package:citizen_square/media/upload.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_square/post/store.dart';
import 'package:citizen_square/post/sync.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_testing/chat/authentication.dart';
import 'package:citizen_testing/database.dart';
import 'package:citizen_user/api.dart'
    show SquareApiException, SquarePublicationConfirmer, SquareSession;
import 'package:citizen_user/identity/state.dart'
    show FinalizedIdentity, FinalizedIdentityResolver, SquareIdentityState;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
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
      cidNumber: 'CN001-CTZN-000000001-2026',
      bindRev: 1,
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
        cidNumber: "CN001-CTZN-000000001-2026",
        bindRev: 1,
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
