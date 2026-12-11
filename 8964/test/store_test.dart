import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart'
    as social_store
    show Draft, Media, Post, PostSchema, Publish;
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import 'package:citizen_square/api.dart' show SquareContentClient, SquarePostDeletionService;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

// 验证发布副本完整性、可见范围、媒体事务和删除后不复活。 / Verify the integrity, visible scope, media transactions and non-resurrection after deletion of the published copy.

// 验证发布副本完整性、可见范围、媒体事务和删除后不复活。 / Verify the integrity, visible scope, media transactions and non-resurrection after deletion of the published copy.

const _accountA =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _accountB =
    '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _cidA = 'R5-K3P1C1-N9-D4';
const _cidB = 'R5-K3P1C1-N8-D5';

Uint8List _manifest({
  String cidNumber = _cidA,
  String postType = 'document',
  String text = '本人发布的正文',
}) {
  return Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'schema': SquarePostStore.manifestSchema,
        'cid_number': cidNumber,
        'post_type': postType,
        'text': text,
        'media_items': [
          {
            'media_kind': 'image',
            'file_name': 'photo.jpg',
            'content_type': 'image/jpeg',
            'byte_size': 1234,
            'body_hash':
                'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
          },
        ],
      }),
    ),
  );
}

SquareLocalPost _postPostStore({
  String postId = 'sqp_a',
  String cidNumber = _cidA,
  String accountId = _accountA,
  String postCategory = 'normal',
  String postType = 'document',
  String postVisibility = 'public',
  Uint8List? manifestBytes,
  String? contentHash,
  String receiptId = 'sr_a',
  int? chainBlock = 123,
  int createdAt = 1000,
  String postState = SquarePostStore.publishedState,
}) {
  final bytes =
      manifestBytes ?? _manifest(cidNumber: cidNumber, postType: postType);
  return SquareLocalPost(
    postId: postId,
    cidNumber: cidNumber,
    accountId: accountId,
    postCategory: postCategory,
    postType: postType,
    postVisibility: postVisibility,
    manifestBytes: bytes,
    contentHash: contentHash ?? sha256.convert(bytes).toString(),
    receiptId: receiptId,
    chainBlock: chainBlock,
    publishedAt: createdAt,
    postState: postState,
  );
}

void _registerPostStore() {
  useIsolatedIsar();
  TestWidgetsFlutterBinding.ensureInitialized();

  const store = SquarePostStore();

  test('三档范围真实写入副本，展示不改变范围且禁止同ID改范围', () async {
    for (final visibility in SquarePostVisibility.values) {
      final post = _postPostStore(
        postId: 'scope-${visibility.name}',
        postVisibility: visibility.name,
      );
      await store.save(post);
      final saved = await store.read(cidNumber: _cidA, postId: post.postId);
      expect(saved!.postVisibility, visibility.name);
      expect(
        const SquareLocalPostPresenter().present(saved).post.postVisibility,
        visibility,
      );
    }
    await expectLater(
      store.save(
        _postPostStore(postId: 'scope-circle', postVisibility: 'public'),
      ),
      throwsA(isA<SquarePostStoreException>()),
    );
    await expectLater(
      store.save(
        _postPostStore(postId: 'bad-scope', postVisibility: 'followers'),
      ),
      throwsA(isA<SquarePostStoreException>()),
    );
  });
  test('持久写入、单条及用户删除后按CID通知，失败写入不通知', () async {
    final notices = <String>[];
    void listener() => notices.add(SquarePostStore.revision.value!.cidNumber);
    SquarePostStore.revision.addListener(listener);
    try {
      await store.save(_postPostStore());
      await store.save(
        _postPostStore(postId: 'other', cidNumber: _cidB, accountId: _accountB),
      );
      await store.delete(cidNumber: _cidA, postId: 'sqp_a');
      await store.deleteAllByCid(_cidB);
      expect(notices, [_cidA, _cidB, _cidA, _cidB]);
      await expectLater(
        store.save(_postPostStore(contentHash: 'invalid')),
        throwsA(isA<SquarePostStoreException>()),
      );
      expect(notices.length, 4);
    } finally {
      SquarePostStore.revision.removeListener(listener);
    }
  });

  test('删除确认持久保存，晚到同步和重复保存不能复活正文', () async {
    final post = _postPostStore();
    await store.save(post);
    await store.recordDeletion(_cidA, post.postId, confirmed: true);
    await store.delete(cidNumber: _cidA, postId: post.postId);
    await (await SocialIsar.instance.db()).close();
    await store.save(post);
    await store.saveSyncedPage([post], {post.postId: []});
    expect(await store.listByCid(_cidA), isEmpty);
    expect(
      (await store.readDeletion(_cidA, post.postId))!.jobState,
      'confirmed',
    );
  });

  test('帖子删除原子解绑媒体，共享原件保留到最后引用删除', () async {
    const media = SquareMediaStore();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final hash = sha256.convert(bytes).toString();
    await media.saveStream(
      SquareStoredMedia(
        cidNumber: _cidA,

        mediaKind: 'image',
        contentType: 'image/png',
        byteSize: bytes.length,
        bodyHash: hash,
      ),
      Stream.value(bytes),
    );
    for (final id in ['first', 'second']) {
      await store.save(_postPostStore(postId: id));
      await SocialIsar.instance.writeTxn(
        (db) => SquareMediaStore.replaceReferencesInTransaction(
          db,
          cidNumber: _cidA,
          contentKind: 'post',
          contentId: id,
          references: [
            SquareMediaReference(
              cidNumber: _cidA,
              bodyHash: hash,
              contentKind: 'post',
              contentId: id,
              mediaIndex: 0,
              mediaRole: 'main',
            ),
          ],
        ),
      );
    }
    await store.delete(cidNumber: _cidA, postId: 'first');
    expect(await media.get(cidNumber: _cidA, bodyHash: hash), isNotNull);
    await store.delete(cidNumber: _cidA, postId: 'second');
    expect(await media.get(cidNumber: _cidA, bodyHash: hash), isNull);
  });

  for (final damage in [false, true]) {
    test('发布收尾事务${damage ? '失败时保留草稿与恢复事实' : '保存正文与媒体后删除草稿'}', () async {
      const mediaStore = SquareMediaStore();
      final content = Uint8List.fromList([1, 2, 3, 4]);
      final thumb = Uint8List.fromList([5, 6]);
      Future<String> saveBytes(Uint8List bytes) async {
        final hash = sha256.convert(bytes).toString();
        await mediaStore.saveStream(
          SquareStoredMedia(
            cidNumber: _cidA,

            mediaKind: 'image',
            contentType: 'image/webp',
            byteSize: bytes.length,
            bodyHash: hash,
          ),
          Stream.value(bytes),
        );
        return hash;
      }

      final mainId = await saveBytes(content);
      final thumbId = await saveBytes(thumb);
      final manifest = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'schema': SquarePostStore.manifestSchema,
            'cid_number': _cidA,
            'post_type': 'document',
            'text': '已发布正文',
            'media_items': [
              {
                'media_kind': 'image',
                'content_type': 'image/webp',
                'byte_size': content.length,
                'body_hash': mainId,
                'file_name': 'synthetic.webp',
              },
            ],
          }),
        ),
      );
      await SocialIsar.instance.writeTxn((db) async {
        await db.collection<social_store.Draft>().put(
          social_store.Draft()
            ..cidNumber = _cidA
            ..draftId = 'draft-publish'
            ..postType = 'document'
            ..text = '未完成前保留'
            ..mediaData = '[]'
            ..updatedAt = 1000,
        );
      });
      final row = social_store.Publish()
        ..cidNumber = _cidA
        ..draftId = 'draft-publish'
        ..accountId = _accountA
        ..postId = 'post-published'
        ..postType = 'document'
        ..contentHash = sha256.convert(manifest).toString()
        ..manifestBytes = manifest
        ..receiptId = 'receipt'
        ..uploadId = 'upload'
        ..jobState = 'prepared';
      await store.savePublication(
        row,
        references: [
          SquareMediaReference(
            cidNumber: _cidA,
            bodyHash: mainId,
            contentKind: 'publication',
            contentId: row.postId,
            mediaIndex: 0,
            mediaRole: 'main',
          ),
          SquareMediaReference(
            cidNumber: _cidA,
            bodyHash: thumbId,
            contentKind: 'publication',
            contentId: row.postId,
            mediaIndex: 0,
            mediaRole: 'thumbnail',
          ),
        ],
      );
      row.jobState = 'submitting';
      await store.savePublication(row);
      row
        ..jobState = 'finalized'
        ..txHash = 'synthetic-transaction'
        ..blockHash = 'synthetic-block';
      await store.savePublication(row);
      row
        ..jobState = 'confirmed'
        ..postCategory = 'normal'
        ..publishedAt = 1001
        ..chainBlock = 1;
      await store.savePublication(row);
      if (damage) {
        await SocialIsar.instance.writeTxn(
          (db) => db.collection<social_store.Media>().deleteByCidNumberBodyHash(
            _cidA,
            thumbId,
          ),
        );
        await expectLater(
          store.save(
            SquarePostStore.confirmedPublication(row),
            draftId: row.draftId,
          ),
          throwsA(isA<SquarePostStoreException>()),
        );
        expect(await store.read(cidNumber: _cidA, postId: row.postId), isNull);
        expect(
          (await store.readPublication(_cidA, row.draftId))!.jobState,
          'confirmed',
        );
      } else {
        await store.save(
          SquarePostStore.confirmedPublication(row),
          draftId: row.draftId,
        );
        await (await SocialIsar.instance.db()).close();
        expect(
          (await store.read(
            cidNumber: _cidA,
            postId: row.postId,
          ))!.manifestBytes,
          manifest,
        );
        expect(
          await mediaStore.readRange(
            cidNumber: _cidA,
            bodyHash: mainId,
            offset: 0,
            length: 4,
          ),
          content,
        );
        expect(await store.readPublication(_cidA, row.draftId), isNull);
        expect(
          await mediaStore.referencesForContent(
            cidNumber: _cidA,
            contentKind: 'post',
            contentId: row.postId,
          ),
          hasLength(2),
        );
      }
      final draft = await SocialIsar.instance.read(
        (db) => db.collection<social_store.Draft>().getByCidNumberDraftId(
          _cidA,
          'draft-publish',
        ),
      );
      expect(draft, damage ? isNotNull : isNull);
    });
  }

  test('展示转换器只解析正文与媒体声明，不伪造本地媒体 URL', () {
    const presenter = SquareLocalPostPresenter();
    final presentation = presenter.present(
      _postPostStore(createdAt: 1700000000123),
    );

    expect(presentation.post.text, '本人发布的正文');
    expect(presentation.post.isLocal, isTrue);
    expect(
      presentation.post.mediaItems.single.mediaKind,
      SquareMediaKind.image,
    );
    expect(presentation.post.mediaItems.single.cidNumber, _cidA);
    expect(presentation.post.mediaItems.single.url, isEmpty);
    expect(presentation.post.publishedAt.millisecondsSinceEpoch, 1700000000123);
  });

  test('展示转换器拒绝缺少首图声明的本地文章', () {
    const presenter = SquareLocalPostPresenter();
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schema': SquarePostStore.manifestSchema,
          'cid_number': _cidA,
          'post_type': 'article',
          'post_title': '本地文章标题标题标题',
          'text': '本地文章正文内容满足最低要求',
          'media_items': <Object>[],
        }),
      ),
    );

    expect(
      () => presenter.present(
        _postPostStore(
          postType: 'article',
          manifestBytes: bytes,
          contentHash: sha256.convert(bytes).toString(),
        ),
      ),
      throwsA(
        isA<SquareLocalPostPresenterException>().having(
          (error) => error.message,
          'message',
          '本地文章首图声明缺失',
        ),
      ),
    );
  });

  test('原始 manifest 字节逐字节持久化，Worker 时间和链锚不被改写', () async {
    final bytes = _manifest(text: '含中文与 emoji 🧭');
    await store.save(
      _postPostStore(
        manifestBytes: bytes,
        createdAt: 1700000000123,
        chainBlock: 456,
      ),
    );

    final saved = await store.read(cidNumber: _cidA, postId: 'sqp_a');
    expect(saved, isNotNull);
    expect(saved!.manifestBytes, orderedEquals(bytes));
    expect(saved.contentHash, sha256.convert(bytes).toString());
    expect(saved.publishedAt, 1700000000123);
    expect(saved.chainBlock, 456);
    expect(saved.postState, SquarePostStore.publishedState);
  });

  test('同一发布事实可幂等重放，post_id 不得被另一内容或 CID 覆盖', () async {
    final original = _postPostStore(createdAt: 1000);
    await store.save(original);
    await store.save(original);
    final conflictingBytes = _manifest(text: '试图覆盖不可变正文');
    expect(
      () => store.save(
        _postPostStore(
          manifestBytes: conflictingBytes,
          contentHash: sha256.convert(conflictingBytes).toString(),
          createdAt: 2000,
        ),
      ),
      throwsA(isA<SquarePostStoreException>()),
    );
    final otherCidBytes = _manifest(cidNumber: _cidB, text: '越权覆盖');
    expect(
      () => store.save(
        _postPostStore(
          cidNumber: _cidB,
          accountId: _accountB,
          manifestBytes: otherCidBytes,
        ),
      ),
      throwsA(isA<SquarePostStoreException>()),
    );
    await store.save(
      _postPostStore(
        postId: 'sqp_b',
        cidNumber: _cidB,
        accountId: _accountB,
        manifestBytes: _manifest(cidNumber: _cidB, text: '另一个 CID'),
        createdAt: 9999,
      ),
    );

    final own = await store.listByCid(_cidA);
    expect(own.map((post) => post.postId), ['sqp_a']);
    expect(own.single.manifestBytes, orderedEquals(original.manifestBytes));
    expect(await store.read(cidNumber: _cidB, postId: 'sqp_a'), isNull);
  });

  test('列表只用 Worker created_at 排序，同毫秒按 post_id 稳定排序', () async {
    await store.save(_postPostStore(postId: 'sqp_a', createdAt: 1000));
    await store.save(_postPostStore(postId: 'sqp_c', createdAt: 3000));
    await store.save(_postPostStore(postId: 'sqp_b', createdAt: 3000));

    final posts = await store.listByCid(_cidA);
    expect(posts.map((post) => post.postId), ['sqp_c', 'sqp_b', 'sqp_a']);
  });

  test('哈希、schema、CID 和 post_type 不一致均拒绝且不覆盖正确副本', () async {
    final original = _postPostStore();
    await store.save(original);

    final invalidCases = <SquareLocalPost>[
      _postPostStore(
        manifestBytes: _manifest(text: '被篡改'),
        contentHash: original.contentHash,
      ),
      _postPostStore(
        manifestBytes: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'schema': 'legacy.square.post',
              'cid_number': _cidA,
              'post_type': 'document',
              'text': '旧 schema',
              'media_items': [],
            }),
          ),
        ),
      ),
      _postPostStore(manifestBytes: _manifest(cidNumber: _cidB)),
      _postPostStore(
        postType: 'article',
        manifestBytes: _manifest(postType: 'document'),
      ),
    ];

    for (final invalid in invalidCases) {
      expect(
        () => store.save(
          SquareLocalPost(
            postId: invalid.postId,
            cidNumber: invalid.cidNumber,
            accountId: invalid.accountId,
            postCategory: invalid.postCategory,
            postType: invalid.postType,
            manifestBytes: invalid.manifestBytes,
            contentHash: invalid.contentHash == original.contentHash
                ? invalid.contentHash
                : sha256.convert(invalid.manifestBytes).toString(),
            receiptId: invalid.receiptId,
            chainBlock: invalid.chainBlock,
            publishedAt: invalid.publishedAt,
            postState: invalid.postState,
          ),
        ),
        throwsA(isA<SquarePostStoreException>()),
      );
    }

    final saved = await store.read(cidNumber: _cidA, postId: 'sqp_a');
    expect(saved!.manifestBytes, orderedEquals(original.manifestBytes));
  });

  test('非 published、非法 UTF-8 JSON 和不完整 manifest 均不得入库', () async {
    expect(
      () => store.save(_postPostStore(postState: 'draft')),
      throwsA(isA<SquarePostStoreException>()),
    );
    expect(
      () => store.save(
        _postPostStore(manifestBytes: Uint8List.fromList([0xff, 0xfe])),
      ),
      throwsA(isA<SquarePostStoreException>()),
    );
    final incomplete = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'schema': SquarePostStore.manifestSchema,
          'cid_number': _cidA,
          'post_type': 'document',
          'text': '缺少 media_items',
        }),
      ),
    );
    expect(
      () => store.save(_postPostStore(manifestBytes: incomplete)),
      throwsA(isA<SquarePostStoreException>()),
    );
  });

  test('磁盘行被篡改后读取 fail-closed，不静默返回空白内容', () async {
    await store.save(_postPostStore());
    await SocialIsar.instance.writeTxn((isar) async {
      final entity = await isar.collection<social_store.Post>().getByPostId(
        'sqp_a',
      );
      entity!.manifestBytes = utf8.encode('{"broken":true}');
      await isar.collection<social_store.Post>().put(entity);
    });

    expect(
      () => store.read(cidNumber: _cidA, postId: 'sqp_a'),
      throwsA(isA<SquarePostStoreException>()),
    );
  });

  test('删除必须匹配 CID，注销清理只删除目标 CID', () async {
    await store.save(_postPostStore(postId: 'sqp_a'));
    await store.save(_postPostStore(postId: 'sqp_b', createdAt: 2000));
    final otherBytes = _manifest(cidNumber: _cidB, text: '另一个 CID');
    await store.save(
      _postPostStore(
        postId: 'sqp_other',
        cidNumber: _cidB,
        accountId: _accountB,
        manifestBytes: otherBytes,
        createdAt: 3000,
      ),
    );

    expect(await store.delete(cidNumber: _cidB, postId: 'sqp_a'), isFalse);
    expect(await store.delete(cidNumber: _cidA, postId: 'sqp_a'), isTrue);
    expect(await store.deleteAllByCid(_cidA), 1);
    expect(await store.listByCid(_cidA), isEmpty);
    expect((await store.listByCid(_cidB)).single.postId, 'sqp_other');
  });

  test('关闭重开 Isar 后副本仍存在且实体没有媒体文件或 URL 字段', () async {
    await store.save(_postPostStore());
    final first = await SocialIsar.instance.db();
    await first.close();

    final reopened = await SocialIsar.instance.db();
    final entity = await reopened.collection<social_store.Post>().getByPostId(
      'sqp_a',
    );
    expect(entity, isNotNull);
    expect(entity!.manifestBytes, isNotEmpty);
    expect(
      social_store.PostSchema.properties.keys,
      isNot(
        containsAll(<String>['mediaPath', 'mediaUrl', 'coverUrl', 'cachedAt']),
      ),
    );
  });
}

// 归并广场原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the merge square retains various source use cases, assertions and independent lifecycles.

// 验证远端删除、准确不存在回执及本地清理恢复和CID边界。 / Verify remote deletion, accurate non-receipt and local cleanup recovery and CID boundaries.

const _cidNumber = 'CN001-CTZN-000000001-2026';
const _otherCidNumber = 'CN002-CTZN-000000002-2026';
const _accountId =
    '0xd43593c715fdd31c61141abd04a99fd6822c8558854ccde39a5684e7a56da27d';

SquareSession _session() => const SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'session',
  userIdentity: ServiceUserIdentity(
    cidNumber: _cidNumber,
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId: _accountId,
  expiresAt: 4102444800000,
);

class _FakeRemoteDeletion implements SquarePostDeletionService {
  _FakeRemoteDeletion({this.error});

  final SquareApiException? error;
  int calls = 0;

  @override
  Future<void> deletePost({
    required SquareSession session,
    required String postId,
  }) async {
    calls += 1;
    if (error != null) throw error!;
  }
}

class _FakeLocalStore implements SquareLocalPostDeletionStore {
  bool fail = false;
  int deleteCalls = 0;
  String? deletedCidNumber;
  String? deletedPostId;

  @override
  Future<bool> delete({
    required String cidNumber,
    required String postId,
  }) async {
    deleteCalls += 1;
    if (fail) throw StateError('本地事务失败');
    deletedCidNumber = cidNumber;
    deletedPostId = postId;
    return true;
  }
}

void _registerSquarePostDeletionCoordinator() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  test('远端成功本地失败，重启后只重试本地删除', () async {
    final remote = _FakeRemoteDeletion();
    final local = _FakeLocalStore()..fail = true;
    await expectLater(
      SquarePostDeletionCoordinator(
        remoteDeletion: remote,
        localStore: local,
      ).delete(
        session: _session(),
        cidNumber: _cidNumber,
        postId: 'pending-delete',
      ),
      throwsStateError,
    );
    expect(
      (await const SquarePostStore().readDeletion(
        _cidNumber,
        'pending-delete',
      ))!.jobState,
      'confirmed',
    );
    await (await SocialIsar.instance.db()).close();
    local.fail = false;
    await SquarePostDeletionCoordinator(
      remoteDeletion: remote,
      localStore: local,
    ).delete(
      session: _session(),
      cidNumber: _cidNumber,
      postId: 'pending-delete',
    );
    expect(remote.calls, 1);
    expect(local.deleteCalls, 2);
  });
  test('Worker 删除成功后删除同 CID 本地副本', () async {
    final remote = _FakeRemoteDeletion();
    final local = _FakeLocalStore();
    final coordinator = SquarePostDeletionCoordinator(
      remoteDeletion: remote,
      localStore: local,
    );

    await coordinator.delete(
      session: _session(),
      cidNumber: _cidNumber,
      postId: 'post-1',
    );

    expect(remote.calls, 1);
    expect(local.deleteCalls, 1);
    expect(local.deletedCidNumber, _cidNumber);
    expect(local.deletedPostId, 'post-1');
  });

  test('Worker 精确返回 404/post_not_found 时允许清理本人本地残留', () async {
    final remote = _FakeRemoteDeletion(
      error: const SquareApiException(
        '帖子不存在',
        statusCode: 404,
        errorCode: 'post_not_found',
      ),
    );
    final local = _FakeLocalStore();
    final coordinator = SquarePostDeletionCoordinator(
      remoteDeletion: remote,
      localStore: local,
    );

    await coordinator.delete(
      session: _session(),
      cidNumber: _cidNumber,
      postId: 'post-2',
    );

    expect(local.deleteCalls, 1);
  });

  test('权限、会话或网络错误必须保留本地副本', () async {
    final remote = _FakeRemoteDeletion(
      error: const SquareApiException(
        '无权删除',
        statusCode: 403,
        errorCode: 'post_owner_mismatch',
      ),
    );
    final local = _FakeLocalStore();
    final coordinator = SquarePostDeletionCoordinator(
      remoteDeletion: remote,
      localStore: local,
    );

    await expectLater(
      coordinator.delete(
        session: _session(),
        cidNumber: _cidNumber,
        postId: 'post-3',
      ),
      throwsA(isA<SquareApiException>()),
    );

    expect(local.deleteCalls, 0);
  });

  test('请求 CID 与会话 CID 不同则在访问 Worker 前拒绝', () async {
    final remote = _FakeRemoteDeletion();
    final local = _FakeLocalStore();
    final coordinator = SquarePostDeletionCoordinator(
      remoteDeletion: remote,
      localStore: local,
    );

    await expectLater(
      coordinator.delete(
        session: _session(),
        cidNumber: _otherCidNumber,
        postId: 'post-4',
      ),
      throwsA(
        isA<SquareApiException>().having(
          (error) => error.errorCode,
          'errorCode',
          'post_owner_mismatch',
        ),
      ),
    );

    expect(remote.calls, 0);
    expect(local.deleteCalls, 0);
  });
}

// 验证三类帖子增量回灌、媒体哈希、逐页原子提交和检查点。 / Verify incremental restoration of all three post types, media hashes, atomic page commits, and checkpoints.

const _cid = 'R5-K3P1C1-N9-D4';
const _account =
    '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _syncSession = SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'sqs_sync',
  userIdentity: ServiceUserIdentity(
    cidNumber: _cid,
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId: _account,
  expiresAt: 1900000000000,
);

SquareLocalPost _postPostSync(
  String postId,
  int createdAt, {
  String cid = _cid,
  String postVisibility = 'public',
  List<Map<String, Object>> media = const [],
}) {
  final bytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'schema': SquarePostStore.manifestSchema,
        'cid_number': cid,
        'post_type': 'document',
        'text': '正文 $postId',
        'media_items': media,
      }),
    ),
  );
  return SquareLocalPost(
    postId: postId,
    cidNumber: cid,
    accountId: _account,
    postCategory: 'normal',
    postType: 'document',
    postVisibility: postVisibility,
    manifestBytes: bytes,
    contentHash: sha256.convert(bytes).toString(),
    receiptId: 'sqr_$postId',
    chainBlock: createdAt,
    publishedAt: createdAt,
    postState: SquarePostStore.publishedState,
  );
}

class _MediaApi extends SquareContentClient {
  _MediaApi(this.post, this.main, this.preview);
  final SquareLocalPost post;
  final Uint8List main;
  final Uint8List preview;
  bool corrupt = false;
  int downloads = 0;
  @override
  Future<List<Map<String, dynamic>>> fetchPostMedia({
    required SquareSession session,
    required SquareLocalPost post,
  }) async {
    final manifest = jsonDecode(utf8.decode(post.manifestBytes)) as Map;
    return (manifest['media_items'] as List)
        .map(
          (item) => <String, dynamic>{
            ...Map<String, dynamic>.from(item as Map),
            'url': 'https://example.com/main',
            'preview_url': 'https://example.com/preview',
          },
        )
        .toList();
  }

  @override
  Future<http.StreamedResponse> openPostMedia(
    String url, {
    required SquareSession session,
    String? range,
    int? expectedBytes,
  }) async {
    downloads++;
    final bytes = url.endsWith('/main')
        ? (corrupt
              ? Uint8List.fromList(List.filled(main.length, 9))
              : main)
        : preview;
    return http.StreamedResponse(
      Stream.value(bytes),
      200,
      contentLength: bytes.length,
      headers: {'content-type': 'image/png'},
    );
  }
}

void _registerSquarePostSyncService() {
  useIsolatedIsar();
  TestWidgetsFlutterBinding.ensureInitialized();

  test('本人回灌三类动态不漏范围，重开数据库保持原值', () async {
    final posts = [
      _postPostSync('scope-open', 3, postVisibility: 'public'),
      _postPostSync('scope-circle', 2, postVisibility: 'circle'),
      _postPostSync('scope-home', 1, postVisibility: 'profile'),
    ];
    final sync = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) async =>
          SquareLocalPostPage(items: posts, nextCursor: null),
    );
    await sync.sync(_syncSession, userInitiated: true);
    await (await SocialIsar.instance.db()).close();
    final saved = await const SquarePostStore().listByCid(_cid);
    expect(saved.map((p) => p.postVisibility).toSet(), {
      'public',
      'circle',
      'profile',
    });
  });

  test('普通加载拒绝联网，用户刷新跨实例复用同CID任务', () async {
    final gate = Completer<SquareLocalPostPage>();
    var calls = 0;
    Future<SquareLocalPostPage> load({
      required SquareSession session,
      String? cursor,
      required int limit,
    }) {
      calls++;
      return gate.future;
    }

    final a = SquarePostSyncService(pageLoader: load),
        b = SquarePostSyncService(pageLoader: load);
    expect(() => a.sync(_syncSession, userInitiated: false), throwsStateError);
    expect(calls, 0);
    final first = a.sync(_syncSession, userInitiated: true);
    final second = b.sync(_syncSession, userInitiated: true);
    expect(identical(first, second), isTrue);
    gate.complete(const SquareLocalPostPage(items: [], nextCursor: null));
    await first;
    expect(calls, 1);
  });

  for (final kind in ['image', 'video']) {
    test('$kind实际字节入库并跨重启保留，哈希错误不得提交正文或推进检查点', () async {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final preview = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
      );
      final hash = sha256.convert(bytes).toString();
      final post = _postPostSync(
        'media-post',
        2000,
        media: [
          {
            'media_kind': kind,
            'file_name': kind == 'image' ? 'photo.png' : 'video.mp4',
            'byte_size': bytes.length,
            'body_hash': hash,
          },
        ],
      );
      final api = _MediaApi(post, bytes, preview)..corrupt = true;
      final sync = SquarePostSyncService(
        api: api,
        pageLoader: ({required session, cursor, required limit}) async =>
            SquareLocalPostPage(items: [post], nextCursor: null),
      );
      await expectLater(
        sync.sync(_syncSession, userInitiated: true),
        throwsA(isA<Exception>()),
      );
      const store = SquarePostStore();
      expect(await store.listByCid(_cid), isEmpty);
      expect(await store.readSyncCheckpoint(_cid), isNull);
      api.corrupt = false;
      await sync.sync(_syncSession, userInitiated: true);
      await (await SocialIsar.instance.db()).close();
      const media = SquareMediaStore();
      expect(
        await media.readRange(
          cidNumber: _cid,
          bodyHash: hash,
          offset: 0,
          length: bytes.length,
        ),
        bytes,
      );
      expect(
        (await media.referencesForContent(
          cidNumber: _cid,
          contentKind: 'post',
          contentId: post.postId,
        )).length,
        2,
      );
      final downloads = api.downloads;
      await sync.sync(_syncSession, userInitiated: true);
      expect(api.downloads, downloads);
    });
  }

  test('首次回灌完整分页，后续只扫描到旧检查点且保留本地历史', () async {
    final firstCursors = <String?>[];
    final firstSync = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) async {
        expect(session.cidNumber, _cid);
        expect(limit, 5);
        firstCursors.add(cursor);
        if (cursor == null) {
          return SquareLocalPostPage(
            items: [_postPostSync('sqp_3', 3000), _postPostSync('sqp_2', 2000)],
            nextCursor: 'cursor_2',
          );
        }
        expect(cursor, 'cursor_2');
        return SquareLocalPostPage(
          items: [_postPostSync('sqp_1', 1000)],
          nextCursor: null,
        );
      },
    );

    await firstSync.sync(_syncSession, userInitiated: true);
    expect(firstCursors, [null, 'cursor_2']);
    expect(
      (await const SquarePostStore().listByCid(
        _cid,
      )).map((post) => post.postId),
      ['sqp_3', 'sqp_2', 'sqp_1'],
    );
    final firstCheckpoint = await const SquarePostStore().readSyncCheckpoint(
      _cid, owner: _syncSession.userIdentity,
    );
    expect(firstCheckpoint?.postId, 'sqp_3');
    expect(firstCheckpoint?.publishedAt, 3000);

    var secondPageCalls = 0;
    final incrementalSync = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) async {
        secondPageCalls += 1;
        expect(cursor, isNull);
        return SquareLocalPostPage(
          items: [_postPostSync('sqp_4', 4000), _postPostSync('sqp_3', 3000)],
          nextCursor: 'must_not_be_requested',
        );
      },
    );
    await incrementalSync.sync(_syncSession, userInitiated: true);

    expect(secondPageCalls, 1);
    expect(
      (await const SquarePostStore().listByCid(
        _cid,
      )).map((post) => post.postId),
      ['sqp_4', 'sqp_3', 'sqp_2', 'sqp_1'],
    );
    final nextCheckpoint = await const SquarePostStore().readSyncCheckpoint(
      _cid, owner: _syncSession.userIdentity,
    );
    expect(nextCheckpoint?.postId, 'sqp_4');
    expect(nextCheckpoint?.publishedAt, 4000);
  });

  test('一页任一条归属错误时整页不落盘且不推进检查点', () async {
    final service = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) async =>
          SquareLocalPostPage(
            items: [
              _postPostSync('sqp_good', 2000),
              _postPostSync('sqp_wrong_owner', 1000, cid: 'R5-K3P1C1-N8-D5'),
            ],
            nextCursor: null,
          ),
    );

    await expectLater(
      service.sync(_syncSession, userInitiated: true),
      throwsA(isA<SquarePostStoreException>()),
    );
    expect(await const SquarePostStore().listByCid(_cid), isEmpty);
    expect(await const SquarePostStore().readSyncCheckpoint(_cid), isNull);
  });

  test('远端为空只更新空检查点，不删除会员到期前已落盘的本地副本', () async {
    const store = SquarePostStore();
    await store.save(_postPostSync('sqp_local', 1000));
    final service = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) async =>
          const SquareLocalPostPage(items: [], nextCursor: null),
    );

    await service.sync(_syncSession, userInitiated: true);

    expect((await store.listByCid(_cid)).single.postId, 'sqp_local');
    final checkpoint = await store.readSyncCheckpoint(_cid, owner: _syncSession.userIdentity);
    expect(checkpoint?.postId, isNull);
    expect(checkpoint?.publishedAt, 0);
  });

  test('注销清理同时删除本人副本和同步检查点', () async {
    const store = SquarePostStore();
    await store.save(_postPostSync('sqp_local', 1000));
    await store.writeSyncCheckpoint(
      cidNumber: _cid,
      checkpoint: const SquarePostSyncCheckpoint(
        postId: 'sqp_local',
        publishedAt: 1000,
      ),
    );

    expect(await store.deleteAllByCid(_cid), 1);
    expect(await store.listByCid(_cid), isEmpty);
    expect(await store.readSyncCheckpoint(_cid), isNull);
  });

  test('同一 CID 并发启动复用同一个回灌任务', () async {
    final pageCompleter = Completer<SquareLocalPostPage>();
    var calls = 0;
    final service = SquarePostSyncService(
      pageLoader: ({required session, cursor, required limit}) {
        calls += 1;
        return pageCompleter.future;
      },
    );

    final first = service.sync(_syncSession, userInitiated: true);
    final second = service.sync(_syncSession, userInitiated: true);
    expect(identical(first, second), isTrue);
    pageCompleter.complete(
      const SquareLocalPostPage(items: [], nextCursor: null),
    );
    await Future.wait([first, second]);

    expect(calls, 1);
  });
}

void _registerPostSync() {
  group(
    "square_post_deletion_coordinator_test",
    _registerSquarePostDeletionCoordinator,
  );
  group("square_post_sync_service_test", _registerSquarePostSyncService);
}

void main() {
  group('post store', _registerPostStore);
  group('post sync', _registerPostSync);
}
