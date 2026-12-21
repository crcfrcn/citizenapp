// 广场本机帖子副本、同步、清理和展示投影。

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareApiException, SquareSession;
import 'package:citizen_square/draft.dart';
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart'
    as social_store
    show Draft, Erase, Media, MediaLink, Post, PostCursor, Publish;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_square/api.dart'
    show SquareContentClient, SquarePostDeletionService;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:isar_community/isar.dart';

// 保存已发布原始Manifest与媒体关联，并校验转换本地只读展示。 / Save the published original manifest and media association, and check and convert the local read-only display.

// 保存已发布帖子的原始Manifest及媒体关联，维护删除事实和同步检查点。 / Save the original Manifest and media association of published posts, and maintain deleted facts and synchronize checkpoints.

/// 本人已发布广场内容的只读值对象。 / I have published the read-only value object of the square content.
///
/// 正文、标题、文章块和媒体声明的唯一内容真源是 [manifestBytes]；调用方若需展示， / The only source of the content of the body, title, article block and media statement is [manifestBytes]; if the caller needs to display,
/// 必须从这份已经通过哈希校验的原始 manifest 解析，不能另存一套本地正文字段。 / It must be parsed from the original manifest that has passed the hash check, and a set of local body fields cannot be saved.
class SquareLocalPost {
  SquareLocalPost({
    required this.postId,
    required this.cidNumber,
    required this.accountId,
    required this.postCategory,
    required this.postType,
    this.postVisibility = 'public',
    required Uint8List manifestBytes,
    required this.contentHash,
    this.receiptId = '',
    this.chainBlock,
    this.owner,
    this.storageUntil,
    required this.publishedAt,
    required this.postState,
  }) : manifestBytes = Uint8List.fromList(manifestBytes);

  final String postId;
  final String cidNumber;
  final String accountId;
  final String postCategory;
  final String postType;
  final String postVisibility;
  final Uint8List manifestBytes;
  final String contentHash;
  final String receiptId;
  final int? chainBlock;
  final ServiceUserIdentity? owner;
  final int? storageUntil;
  final int publishedAt;
  final String postState;
}

/// Worker 本人副本接口的一页结果。 / Worker's one-page result of my copy interface.
///
/// [nextCursor] 是 Worker 签发的稳定分页游标，客户端只原样回传，不解析或自行构造。 / [nextCursor] is a stable paging cursor issued by Worker. The client only returns as it is, not parsing or constructing by itself.
class SquareLocalPostPage {
  const SquareLocalPostPage({required this.items, required this.nextCursor});

  final List<SquareLocalPost> items;
  final String? nextCursor;
}

/// 已完成一次完整回灌时记录的远端最新发布事实。 / The latest fact of the remote release recorded when a complete backfill has been completed.
///
/// 它只用于缩短后续增量扫描，不是本地内容真源，也不含设备时间。远端为空时 / It is only used to shorten the subsequent incremental scanning. It is not the real source of local content, and it does not include device time. When the far end is empty
/// [postId] 为 null、[publishedAt] 为 0。 / [postId] is null, [publishedAt] is 0.
class SquarePostSyncCheckpoint {
  const SquarePostSyncCheckpoint({
    required this.postId,
    required this.publishedAt,
  });

  final String? postId;
  final int publishedAt;
}

/// 发布链路写入本人副本所需的最小边界，便于隔离测试失败与重试语义。 / The minimum boundary required to publish the link to write to my copy is convenient to isolate test failure and retry semantics.
abstract class SquareLocalPostWriter {
  Future<void> save(SquareLocalPost post, {String? draftId});
}

/// 单帖删除所需的最小本地边界。 / The minimum local boundary required for single post deletion.
abstract class SquareLocalPostDeletionStore {
  Future<bool> delete({required String cidNumber, required String postId});
}

/// 注销时按永久 CID 删除全部本人副本和同步检查点的最小边界。 / When logging out, delete all copies of yourself and the minimum boundary of the synchronous checkpoint according to the permanent CID.
abstract class SquareLocalPostBulkDeletionStore {
  Future<int> deleteAllByCid(String cidNumber);
}

class SquarePostStoreException implements Exception {
  const SquarePostStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 本人广场内容的本地持久化边界。 / The local lasting boundary of the content of my square.
///
/// 这里同时承担写入前完整性闸门：只有 Worker 已确认的 `published` 内容可以入库， / At the same time, it undertakes the pre-write integrity gate: only the `published` content confirmed by Worker can be warehoused,
/// 且原始 manifest 的 SHA-256、CID 和发布类型必须与外层已确认字段一致。 / And the SHA-256, CID and release type of the original manifest must be consistent with the outer confirmed fields.
/// 任何不一致都在进入 Isar 写事务前失败，绝不覆盖已有正确副本。 / Fail on any inconsistency before entering the Isar write transaction; never overwrite an existing correct local copy.
class SquarePostStore
    implements
        SquareLocalPostWriter,
        SquareLocalPostDeletionStore,
        SquareLocalPostBulkDeletionStore {
  const SquarePostStore();

  /// 事务提交后按CID通知页面重读；不由通知触发远端同步。 / After the transaction commits, notify pages for that CID to reread local data; the notification must not trigger remote synchronization.
  static final revision = ValueNotifier<({String cidNumber, int revision})?>(
    null,
  );
  static int _revision = 0;
  static void _notify(String cid) =>
      revision.value = (cidNumber: cid, revision: ++_revision);

  static const String publishedState = 'published';
  static const String manifestSchema = 'citizenapp.square.post';

  /// 保存或幂等覆盖一条本人已发布内容。 / Save or idempotently replace one item of the current user's published content.
  ///
  /// [created_at] 必须来自 Worker `square_posts.created_at`，本方法不读取设备时间。 / [Created_at] must come from Worker `square_posts.created_at`. This method does not read the device time.
  @override
  Future<void> save(SquareLocalPost post, {String? draftId}) async {
    if (draftId == null) {
      await saveAll(<SquareLocalPost>[post]);
      return;
    }
    final normalized = validate(post);
    await SocialIsar.instance.writeTxn((db) async {
      final pending = await db
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(post.cidNumber, draftId);
      if (pending == null ||
          pending.jobState != 'confirmed' ||
          pending.postId != post.postId ||
          publicationOwner(pending) != post.owner ||
          (post.owner == null && pending.accountId != post.accountId) ||
          pending.contentHash != post.contentHash ||
          pending.receiptId != post.receiptId ||
          pending.postCategory != post.postCategory ||
          pending.postVisibility != post.postVisibility ||
          pending.publishedAt != post.publishedAt ||
          pending.chainBlock != post.chainBlock ||
          pending.storageUntil != post.storageUntil) {
        throw const SquarePostStoreException('发布恢复事实与帖子不一致');
      }
      final refs = await db
          .collection<social_store.MediaLink>()
          .where()
          .contentIdCidNumberContentKindEqualTo(
            post.postId,
            post.cidNumber,
            'publication',
          )
          .findAll();
      await _validateMediaReferences(
        db,
        normalized.manifestBytes,
        post.cidNumber,
        refs,
      );
      await _putPost(db, normalized);
      // 修改产生新帖；本地收尾与旧帖删除意图同事务，退出后仍能显式恢复。 / Editing creates a new post. Local completion and the intent to delete the old post are committed in the same transaction, so explicit recovery remains possible after exiting.
      final replaced = pending.replaceId;
      if (replaced != null &&
          replaced.isNotEmpty &&
          replaced != post.postId &&
          await db.collection<social_store.Erase>().getByCidNumberPostId(
                post.cidNumber,
                replaced,
              ) ==
              null) {
        await db.collection<social_store.Erase>().put(
          social_store.Erase()
            ..cidNumber = post.cidNumber
            ..chainId = post.owner?.chainId
            ..genesisHash = post.owner?.genesisHash
            ..postId = replaced
            ..jobState = 'pending',
        );
      }
      await SquareMediaStore.replaceReferencesInTransaction(
        db,
        cidNumber: post.cidNumber,
        contentKind: 'post',
        contentId: post.postId,
        references: refs
            .map(
              (r) => SquareMediaReference(
                cidNumber: r.cidNumber,
                bodyHash: r.bodyHash,
                contentKind: 'post',
                contentId: post.postId,
                mediaIndex: r.mediaIndex,
                mediaRole: r.mediaRole,
              ),
            )
            .toList(),
      );
      await SquareMediaStore.removeContentInTransaction(
        db,
        cidNumber: post.cidNumber,
        contentKind: 'publication',
        contentId: post.postId,
      );
      final draft = await db
          .collection<social_store.Draft>()
          .getByCidNumberDraftId(post.cidNumber, draftId);
      if (draft == null
          ? post.owner == null
          : _owner(draft.cidNumber, draft.chainId, draft.genesisHash) ==
                post.owner) {
        await SquareMediaStore.removeContentInTransaction(
          db,
          cidNumber: post.cidNumber,
          contentKind: 'draft',
          contentId: draftId,
        );
        await db.collection<social_store.Draft>().deleteByCidNumberDraftId(
          post.cidNumber,
          draftId,
        );
        await SquareComposeDraftStore.planCleanupInTransaction(
          db,
          post.cidNumber,
          draftId,
        );
      }
      await db.collection<social_store.Publish>().delete(pending.rowId);
    });
    _notify(post.cidNumber);
  }

  static ServiceUserIdentity? publicationOwner(social_store.Publish row) =>
      _owner(row.cidNumber, row.chainId, row.genesisHash);

  static ServiceUserIdentity? _owner(
    String cid,
    String? chain,
    String? genesis,
  ) {
    if (chain == null && genesis == null) return null;
    final owner = ServiceUserIdentity.fromJson({
      'cid_number': cid,
      'chain_id': chain,
      'genesis_hash': genesis,
    });
    if (owner == null) throw const SquarePostStoreException('广场记录缺少完整的登记链归属');
    return owner;
  }

  Future<social_store.Publish?> readPublication(
    String cid,
    String draftId, {
    ServiceUserIdentity? owner,
  }) {
    _validateCidNumber(cid);
    _requireNonEmpty(draftId, 'draft_id');
    return SocialIsar.instance.read((db) async {
      final row = await db
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(cid, draftId);
      if (row == null) return null;
      if (owner != null && publicationOwner(row) != owner) {
        throw const SquarePostStoreException('原发布记录已保留，请用当前用户的新草稿发帖');
      }
      _validatePublication(row);
      return row;
    });
  }

  /// 先提交发布意图与媒体引用，再允许上传/交易；阶段只前进、不推断交易失败。 / Submit the publication intention and media citation first, and then allow uploading/transaction; only move forward in the stage, do not infer the transaction failure.
  Future<void> savePublication(
    social_store.Publish row, {
    List<SquareMediaReference>? references,
  }) async {
    _validatePublication(row);
    final owner = publicationOwner(row);
    final states = _publicationStates(owner);
    final next = states.indexOf(row.jobState);
    await SocialIsar.instance.writeTxn((db) async {
      final current = await db
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(row.cidNumber, row.draftId);
      if (current != null) {
        final old = states.indexOf(current.jobState);
        if (old < 0 ||
            current.postId != row.postId ||
            publicationOwner(current) != owner ||
            (owner == null && current.accountId != row.accountId) ||
            current.contentHash != row.contentHash ||
            current.postVisibility != row.postVisibility ||
            current.receiptId != row.receiptId ||
            current.uploadId != row.uploadId ||
            current.replaceId != row.replaceId ||
            (current.txHash != null && current.txHash != row.txHash) ||
            (current.blockHash != null && current.blockHash != row.blockHash) ||
            (current.jobState == 'confirmed' &&
                (current.storageUntil != row.storageUntil ||
                    current.publishedAt != row.publishedAt ||
                    current.postCategory != row.postCategory ||
                    current.chainBlock != row.chainBlock)) ||
            next < old ||
            next > old + 1) {
          throw const SquarePostStoreException('发布恢复记录禁止覆盖或倒退');
        }
        row.rowId = current.rowId;
      } else if (next > 1 || references == null) {
        throw const SquarePostStoreException('发布恢复记录缺少准备阶段');
      } else {
        // 调用方传来的数据库行号不能覆盖其它 CID 的记录。 / The database row number sent by the caller cannot overwrite the records of other CIDs.
        row.rowId = Isar.autoIncrement;
      }
      if (references != null) {
        if (current != null && next != 0) {
          throw const SquarePostStoreException('提交后不能替换发布媒体');
        }
        await SquareMediaStore.replaceReferencesInTransaction(
          db,
          cidNumber: row.cidNumber,
          contentKind: 'publication',
          contentId: row.postId,
          references: references,
        );
        final refs = await db
            .collection<social_store.MediaLink>()
            .where()
            .contentIdCidNumberContentKindEqualTo(
              row.postId,
              row.cidNumber,
              'publication',
            )
            .findAll();
        await _validateMediaReferences(
          db,
          Uint8List.fromList(row.manifestBytes),
          row.cidNumber,
          refs,
        );
      }
      await db.collection<social_store.Publish>().put(row);
    });
  }

  static void _validatePublication(social_store.Publish row) {
    if (!const ['public', 'circle', 'profile'].contains(row.postVisibility)) {
      throw const SquarePostStoreException('post_visibility不合法');
    }
    _validateCidNumber(row.cidNumber);
    _requireNonEmpty(row.draftId, 'draft_id');
    _requireNonEmpty(row.postId, 'post_id');
    if (!isCitizenAccountId(row.accountId) ||
        sha256.convert(row.manifestBytes).toString() != row.contentHash) {
      throw const SquarePostStoreException('发布恢复记录完整性不合法');
    }
    final manifest = _decodeManifest(Uint8List.fromList(row.manifestBytes));
    if (manifest['schema'] != manifestSchema ||
        manifest['cid_number'] != row.cidNumber ||
        manifest['post_type'] != row.postType) {
      throw const SquarePostStoreException('发布恢复记录归属不一致');
    }
    final owner = publicationOwner(row);
    final next = _publicationStates(owner).indexOf(row.jobState);
    if (next < 0 ||
        (owner == null &&
            next >= 2 &&
            (row.txHash == null || row.blockHash == null)) ||
        (owner != null &&
            (row.txHash != null ||
                row.blockHash != null ||
                row.chainBlock != null)) ||
        (row.jobState == 'confirmed' &&
            (row.publishedAt == null ||
                row.postCategory == null ||
                (owner != null &&
                    (row.storageUntil ?? 0) <= row.publishedAt!)))) {
      throw const SquarePostStoreException('发布恢复阶段缺少确认事实');
    }
  }

  static List<String> _publicationStates(ServiceUserIdentity? owner) =>
      owner == null
      ? const ['prepared', 'submitting', 'finalized', 'confirmed']
      : const ['prepared', 'uploaded', 'confirmed'];

  /// 只在尚未提交或服务端/SDK已明确确认失败的当前动作中释放准备记录。 / Release the preparation record only in the current action that has not been submitted or the server/SDK has clearly confirmed the failure.
  Future<void> discardPublication(
    String cid,
    String draftId,
    String postId, {
    bool definitiveFailure = false,
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cid);
    await SocialIsar.instance.writeTxn((db) async {
      final row = await db
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(cid, draftId);
      if (row == null) return;
      if (row.postId != postId ||
          (owner != null && publicationOwner(row) != owner) ||
          (row.jobState != 'prepared' &&
              !(definitiveFailure &&
                  {
                    'submitting',
                    'finalized',
                    'uploaded',
                  }.contains(row.jobState)))) {
        throw const SquarePostStoreException('发布结果未明确失败，不能丢弃发布记录');
      }
      await SquareMediaStore.removeContentInTransaction(
        db,
        cidNumber: cid,
        contentKind: 'publication',
        contentId: row.postId,
      );
      await db.collection<social_store.Publish>().delete(row.rowId);
    });
  }

  static SquareLocalPost confirmedPublication(social_store.Publish row) {
    if (row.jobState != 'confirmed') {
      throw const SquarePostStoreException('远端发布尚未确认');
    }
    return validate(
      SquareLocalPost(
        postId: row.postId,
        cidNumber: row.cidNumber,
        accountId: row.accountId,
        postCategory: row.postCategory!,
        postType: row.postType,
        postVisibility: row.postVisibility,
        manifestBytes: Uint8List.fromList(row.manifestBytes),
        contentHash: row.contentHash,
        receiptId: row.receiptId,
        chainBlock: row.chainBlock,
        owner: publicationOwner(row),
        storageUntil: row.storageUntil,
        publishedAt: row.publishedAt!,
        postState: publishedState,
      ),
    );
  }

  static Future<void> _validateMediaReferences(
    Isar db,
    Uint8List bytes,
    String cid,
    List<social_store.MediaLink> refs,
  ) async {
    final manifest = _decodeManifest(bytes);
    final items = manifest['media_items'];
    if (items is! List) throw const SquarePostStoreException('媒体声明缺失');
    if (refs.length != items.length * 2) {
      throw const SquarePostStoreException('发布媒体或衍生图未完整入库');
    }
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item is! Map) throw const SquarePostStoreException('媒体声明损坏');
      final main = refs
          .where((r) => r.mediaIndex == i && r.mediaRole == 'main')
          .single;
      final derivativeRole = item['media_kind'] == 'video'
          ? 'cover'
          : 'thumbnail';
      final derivative = refs
          .where((r) => r.mediaIndex == i && r.mediaRole == derivativeRole)
          .single;
      final media = await db
          .collection<social_store.Media>()
          .getByCidNumberBodyHash(cid, main.bodyHash);
      final preview = await db
          .collection<social_store.Media>()
          .getByCidNumberBodyHash(cid, derivative.bodyHash);
      if (media == null ||
          !media.isComplete ||
          media.bodyHash != item['body_hash'] ||
          media.byteSize != item['byte_size'] ||
          media.mediaKind != item['media_kind'] ||
          preview == null ||
          !preview.isComplete ||
          preview.mediaKind != 'image') {
        throw const SquarePostStoreException('发布媒体与正文声明不一致');
      }
    }
  }

  static Future<void> _putPost(Isar db, SquareLocalPost post) async {
    // 用户已发起删除的内容不得被较早发出的同步请求重新写回。 / The content that the user has initiated to delete shall not be rewritten by the earlier synchronization request.
    if (await db.collection<social_store.Erase>().getByCidNumberPostId(
          post.cidNumber,
          post.postId,
        ) !=
        null) {
      return;
    }
    final existing = await db.collection<social_store.Post>().getByPostId(
      post.postId,
    );
    if (existing != null) _assertSamePublishedFact(existing, post);
    final entity = existing ?? social_store.Post();
    entity
      ..postId = post.postId
      ..cidNumber = post.cidNumber
      ..chainId = post.owner?.chainId
      ..genesisHash = post.owner?.genesisHash
      ..storageUntil = post.storageUntil
      ..accountId = post.accountId
      ..postCategory = post.postCategory
      ..postType = post.postType
      ..postVisibility = post.postVisibility
      ..manifestBytes = post.manifestBytes
      ..contentHash = post.contentHash
      ..receiptId = post.receiptId
      ..chainBlock = post.chainBlock
      ..publishedAt = post.publishedAt
      ..postState = post.postState;
    await db.collection<social_store.Post>().put(entity);
  }

  /// 原子保存一整页 Worker 回灌结果。 / Atomically save an entire page of results restored from the Worker.
  ///
  /// 所有条目会先在事务外完成完整性校验；任一条不合法或同页 post_id 重复时整页拒绝， / Validate every item for integrity outside the transaction first. Reject the entire page if any item is invalid or if a post_id occurs twice in that page,
  /// 保证同步中断后最多留下完整页，不会留下半页空洞。 / Ensure that the whole page will be left at most after the synchronous interruption, and half a page will not be left blank.
  Future<void> saveAll(List<SquareLocalPost> posts) async {
    if (posts.isEmpty) return;
    final normalizedPosts = posts.map(validate).toList(growable: false);
    final postIds = <String>{};
    for (final post in normalizedPosts) {
      if (!postIds.add(post.postId)) {
        throw const SquarePostStoreException('同一回灌页包含重复 post_id');
      }
    }

    await SocialIsar.instance.writeTxn((isar) async {
      for (final normalized in normalizedPosts) {
        await _putPost(isar, normalized);
      }
    });
    for (final cid in posts.map((post) => post.cidNumber).toSet()) {
      _notify(cid);
    }
  }

  /// 同步页的正文与已验证媒体关联一起提交；下载和SHA校验在事务外完成。 / Commit the synchronized page's content and its verified media references together; downloads and SHA verification occur outside the transaction.
  Future<void> saveSyncedPage(
    List<SquareLocalPost> posts,
    Map<String, List<SquareMediaReference>> references,
  ) async {
    final normalized = posts.map(validate).toList();
    if (normalized.map((p) => p.postId).toSet().length != normalized.length) {
      throw const SquarePostStoreException('同步页包含重复帖子');
    }
    await SocialIsar.instance.writeTxn((db) async {
      for (final post in normalized) {
        if (await db.collection<social_store.Erase>().getByCidNumberPostId(
              post.cidNumber,
              post.postId,
            ) !=
            null) {
          continue;
        }
        final refs = references[post.postId];
        if (refs == null) throw const SquarePostStoreException('同步页缺少媒体完成事实');
        await SquareMediaStore.replaceReferencesInTransaction(
          db,
          cidNumber: post.cidNumber,
          contentKind: 'post',
          contentId: post.postId,
          references: refs,
        );
        final rows = await db
            .collection<social_store.MediaLink>()
            .where()
            .contentIdCidNumberContentKindEqualTo(
              post.postId,
              post.cidNumber,
              'post',
            )
            .findAll();
        await _validateMediaReferences(
          db,
          post.manifestBytes,
          post.cidNumber,
          rows,
        );
        await _putPost(db, post);
      }
    });
    for (final cid in posts.map((post) => post.cidNumber).toSet()) {
      _notify(cid);
    }
  }

  Future<social_store.Erase?> readDeletion(
    String cid,
    String postId, {
    ServiceUserIdentity? owner,
  }) {
    _validateCidNumber(cid);
    _requireNonEmpty(postId, 'post_id');
    return SocialIsar.instance.read((db) async {
      final row = await db
          .collection<social_store.Erase>()
          .getByCidNumberPostId(cid, postId);
      if (row == null || owner == null) return row;
      return _owner(row.cidNumber, row.chainId, row.genesisHash) == owner
          ? row
          : null;
    });
  }

  /// 删除意图先落盘；confirmed永久保留，既用于本地失败重试，也阻止旧同步复活。 / Persist the deletion intent first. Retain confirmed records permanently, both to support retries after local failures and to prevent old synchronization results from resurrecting deleted content.
  Future<void> recordDeletion(
    String cid,
    String postId, {
    bool confirmed = false,
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cid);
    _requireNonEmpty(postId, 'post_id');
    await SocialIsar.instance.writeTxn((db) async {
      final current = await db
          .collection<social_store.Erase>()
          .getByCidNumberPostId(cid, postId);
      final row =
          current ??
          (social_store.Erase()
            ..cidNumber = cid
            ..chainId = owner?.chainId
            ..genesisHash = owner?.genesisHash
            ..postId = postId);
      if (current != null &&
          owner != null &&
          _owner(current.cidNumber, current.chainId, current.genesisHash) !=
              owner) {
        throw const SquarePostStoreException('删除记录归属不一致，已保留旧记录');
      }
      if (current != null &&
          !{'pending', 'confirmed'}.contains(current.jobState)) {
        throw const SquarePostStoreException('删除恢复状态损坏');
      }
      row.jobState = confirmed || current?.jobState == 'confirmed'
          ? 'confirmed'
          : 'pending';
      await db.collection<social_store.Erase>().put(row);
    });
  }

  Future<List<social_store.Erase>> deletionsToRecover(
    String cid, {
    ServiceUserIdentity? owner,
  }) {
    _validateCidNumber(cid);
    return SocialIsar.instance.read((db) async {
      final rows = await db
          .collection<social_store.Erase>()
          .filter()
          .cidNumberEqualTo(cid)
          .findAll();
      final result = <social_store.Erase>[];
      for (final row in rows) {
        if (owner != null &&
            _owner(row.cidNumber, row.chainId, row.genesisHash) != owner) {
          continue;
        }
        if (!{'pending', 'confirmed'}.contains(row.jobState)) {
          throw const SquarePostStoreException('删除恢复状态损坏');
        }
        if (row.jobState == 'pending' ||
            await db.collection<social_store.Post>().getByPostId(row.postId) !=
                null) {
          result.add(row);
        }
      }
      return result;
    });
  }

  /// 读取已完成回灌检查点；损坏值 fail-closed，禁止把错误标记当作同步完成。 / Read the completed backfill checkpoint; the damaged value is fail-closed, and it is forbidden to treat the error mark as synchronous completion.
  Future<SquarePostSyncCheckpoint?> readSyncCheckpoint(
    String cidNumber, {
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cidNumber);
    return SocialIsar.instance.read((isar) async {
      final entity = await isar
          .collection<social_store.PostCursor>()
          .getByCidNumberChainIdGenesisHash(
            cidNumber,
            owner?.chainId,
            owner?.genesisHash,
          );
      if (entity == null) return null;
      final postId = entity.postId;
      final createdAt = entity.publishedAt;
      final validEmpty = postId == null && createdAt == 0;
      final validPost =
          postId != null && postId.trim().isNotEmpty && createdAt > 0;
      if (!validEmpty && !validPost) {
        throw const SquarePostStoreException('本人副本同步检查点损坏');
      }
      return SquarePostSyncCheckpoint(postId: postId, publishedAt: createdAt);
    });
  }

  /// 仅在所有目标页成功落盘后更新检查点，不写设备时间。 / Only update the checkpoints after the successful landing of all target pages, and do not write the device time.
  Future<void> writeSyncCheckpoint({
    required String cidNumber,
    required SquarePostSyncCheckpoint checkpoint,
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cidNumber);
    final postId = checkpoint.postId;
    final validEmpty = postId == null && checkpoint.publishedAt == 0;
    final validPost =
        postId != null &&
        postId.trim().isNotEmpty &&
        checkpoint.publishedAt > 0;
    if (!validEmpty && !validPost) {
      throw const SquarePostStoreException('本人副本同步检查点不合法');
    }
    await SocialIsar.instance.writeTxn((isar) async {
      final entity =
          await isar
              .collection<social_store.PostCursor>()
              .getByCidNumberChainIdGenesisHash(
                cidNumber,
                owner?.chainId,
                owner?.genesisHash,
              ) ??
          social_store.PostCursor();
      entity
        ..cidNumber = cidNumber
        ..chainId = owner?.chainId
        ..genesisHash = owner?.genesisHash
        ..postId = postId
        ..publishedAt = checkpoint.publishedAt;
      await isar
          .collection<social_store.PostCursor>()
          .putByCidNumberChainIdGenesisHash(entity);
    });
  }

  Future<SquareLocalPost?> read({
    required String cidNumber,
    required String postId,
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cidNumber);
    _requireNonEmpty(postId, 'post_id');
    return SocialIsar.instance.read((isar) async {
      final entity = await isar.collection<social_store.Post>().getByPostId(
        postId,
      );
      if (entity == null ||
          entity.cidNumber != cidNumber ||
          (owner != null &&
              _owner(entity.cidNumber, entity.chainId, entity.genesisHash) !=
                  owner)) {
        return null;
      }
      return _fromEntity(entity);
    });
  }

  /// 按 Worker 时间倒序、post_id 倒序返回指定 CID 的全部本人副本。 / Return all copies of the specified CID in reverse order of Worker time and post_id.
  ///
  /// 排序不用设备时间；post_id 是同毫秒发布时的稳定次级排序键。 / Sorting does not use device time; post_id is a stable secondary sorting key when released in milliseconds.
  Future<List<SquareLocalPost>> listByCid(
    String cidNumber, {
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cidNumber);
    return SocialIsar.instance.read((isar) async {
      final entities = await isar
          .collection<social_store.Post>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .findAll();
      entities.sort((left, right) {
        final byCreatedAt = right.publishedAt.compareTo(left.publishedAt);
        if (byCreatedAt != 0) return byCreatedAt;
        return right.postId.compareTo(left.postId);
      });
      return entities
          .where(
            (post) =>
                owner == null ||
                _owner(post.cidNumber, post.chainId, post.genesisHash) == owner,
          )
          .map(_fromEntity)
          .toList(growable: false);
    });
  }

  /// 仅在帖子确属指定 CID 时删除，禁止只凭全局 post_id 越过归属边界。 / It is only deleted when the post is indeed a specified CID, and it is forbidden to cross the attribution boundary only by global post_id.
  @override
  Future<bool> delete({
    required String cidNumber,
    required String postId,
    ServiceUserIdentity? owner,
  }) async {
    _validateCidNumber(cidNumber);
    _requireNonEmpty(postId, 'post_id');
    final removed = await SocialIsar.instance.writeTxn((isar) async {
      final entity = await isar.collection<social_store.Post>().getByPostId(
        postId,
      );
      if (entity != null &&
          (entity.cidNumber != cidNumber ||
              (owner != null &&
                  _owner(
                        entity.cidNumber,
                        entity.chainId,
                        entity.genesisHash,
                      ) !=
                      owner))) {
        return false;
      }
      await SquareMediaStore.removeContentInTransaction(
        isar,
        cidNumber: cidNumber,
        contentKind: 'post',
        contentId: postId,
      );
      return entity == null
          ? false
          : await isar.collection<social_store.Post>().delete(entity.rowId);
    });
    _notify(cidNumber);
    return removed;
  }

  /// 用户注销的本地清理入口；服务端硬删除成功后按永久 CID 一次删净。 / The local cleaning entrance of the user's logout; after the server's hard deletion is successful, press the permanent CID to delete it at once.
  @override
  Future<int> deleteAllByCid(String cidNumber) async {
    _validateCidNumber(cidNumber);
    final deleted = await SocialIsar.instance.writeTxn((isar) async {
      final entities = await isar
          .collection<social_store.Post>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .findAll();
      for (final entity in entities) {
        await SquareMediaStore.removeContentInTransaction(
          isar,
          cidNumber: cidNumber,
          contentKind: 'post',
          contentId: entity.postId,
        );
      }
      await isar
          .collection<social_store.Erase>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .deleteAll();
      final deleted = entities.isEmpty
          ? 0
          : await isar.collection<social_store.Post>().deleteAll(
              entities.map((entity) => entity.rowId).toList(),
            );
      await isar
          .collection<social_store.PostCursor>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .deleteAll();
      return deleted;
    });
    _notify(cidNumber);
    return deleted;
  }

  static SquareLocalPost validate(SquareLocalPost post) {
    if (!const ['public', 'circle', 'profile'].contains(post.postVisibility)) {
      throw const SquarePostStoreException('post_visibility不合法');
    }
    _requireNonEmpty(post.postId, 'post_id');
    _validateCidNumber(post.cidNumber);
    if (!isCitizenAccountId(post.accountId)) {
      throw const SquarePostStoreException('account_id 格式不合法');
    }
    if (post.postCategory != 'normal' && post.postCategory != 'campaign') {
      throw const SquarePostStoreException('post_category 不合法');
    }
    if (post.postType != 'document' &&
        post.postType != 'article' &&
        post.postType != 'video') {
      throw const SquarePostStoreException('post_type 不合法');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(post.contentHash)) {
      throw const SquarePostStoreException('content_hash 格式不合法');
    }
    if (post.owner == null) {
      _requireNonEmpty(post.receiptId, 'receipt_id');
    } else if (post.owner?.isValid != true ||
        post.owner?.cidNumber != post.cidNumber ||
        (post.storageUntil ?? 0) <= post.publishedAt) {
      throw const SquarePostStoreException('服务端帖子归属或保存期限不合法');
    }
    if (post.chainBlock != null && post.chainBlock! < 0) {
      throw const SquarePostStoreException('chain_block 不合法');
    }
    if (post.publishedAt <= 0) {
      throw const SquarePostStoreException('published_at 不合法');
    }
    if (post.postState != publishedState) {
      throw const SquarePostStoreException('post_state 只允许 published');
    }

    final bytes = Uint8List.fromList(post.manifestBytes);
    final actualHash = sha256.convert(bytes).toString();
    if (actualHash != post.contentHash) {
      throw const SquarePostStoreException('manifest 与 content_hash 不一致');
    }

    final manifest = _decodeManifest(bytes);
    if (manifest['schema'] != manifestSchema) {
      throw const SquarePostStoreException('manifest schema 不合法');
    }
    if (manifest['cid_number'] != post.cidNumber) {
      throw const SquarePostStoreException('manifest cid_number 不一致');
    }
    if (manifest['post_type'] != post.postType) {
      throw const SquarePostStoreException('manifest post_type 不一致');
    }
    if (manifest['text'] is! String || manifest['media_items'] is! List) {
      throw const SquarePostStoreException('manifest 正文或媒体声明不完整');
    }

    return SquareLocalPost(
      postId: post.postId,
      cidNumber: post.cidNumber,
      accountId: post.accountId,
      postCategory: post.postCategory,
      postType: post.postType,
      postVisibility: post.postVisibility,
      manifestBytes: bytes,
      contentHash: post.contentHash,
      receiptId: post.receiptId,
      chainBlock: post.chainBlock,
      owner: post.owner,
      storageUntil: post.storageUntil,
      publishedAt: post.publishedAt,
      postState: post.postState,
    );
  }

  static Map<String, dynamic> _decodeManifest(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: false));
      if (decoded is! Map<String, dynamic>) {
        throw const SquarePostStoreException('manifest 必须是 JSON 对象');
      }
      return decoded;
    } on SquarePostStoreException {
      rethrow;
    } on Object {
      throw const SquarePostStoreException('manifest 不是合法 UTF-8 JSON');
    }
  }

  static SquareLocalPost _fromEntity(social_store.Post entity) {
    final post = SquareLocalPost(
      postId: entity.postId,
      cidNumber: entity.cidNumber,
      accountId: entity.accountId,
      postCategory: entity.postCategory,
      postType: entity.postType,
      postVisibility: entity.postVisibility,
      manifestBytes: Uint8List.fromList(entity.manifestBytes),
      contentHash: entity.contentHash,
      receiptId: entity.receiptId,
      chainBlock: entity.chainBlock,
      owner: _owner(entity.cidNumber, entity.chainId, entity.genesisHash),
      storageUntil: entity.storageUntil,
      publishedAt: entity.publishedAt,
      postState: entity.postState,
    );
    // 磁盘行也必须重新过完整性闸门；损坏数据不得以空白正文等方式静默降级。 / The disk line must also go through the integrity gate again; damaged data must not be silently downgraded in blank text and other ways.
    return validate(post);
  }

  /// `post_id` 对应链上不可变发布事实；重复同步只允许逐字段完全相同。 / `post_id` corresponds to the immutable publication of facts on the chain; repeated synchronization only allows exactly the same field by field.
  ///
  /// 这既阻止另一 CID 复用同一编号覆盖本人内容，也禁止把“编辑”误实现为原地改正文； / This not only prevents another CID from reusing the same number to overwrite my own content, but also prohibits "editing" from being mistaken into an in-place correction text;
  /// 广场编辑必须发布新 post_id，再按已确认删除流程清理旧帖。 / The square editor must publish a new post_id, and then clean up the old posts according to the confirmed deletion process.
  static void _assertSamePublishedFact(
    social_store.Post existing,
    SquareLocalPost incoming,
  ) {
    if (existing.cidNumber != incoming.cidNumber ||
        (incoming.owner == null && existing.accountId != incoming.accountId) ||
        existing.postCategory != incoming.postCategory ||
        existing.postType != incoming.postType ||
        existing.postVisibility != incoming.postVisibility ||
        !_bytesEqual(existing.manifestBytes, incoming.manifestBytes) ||
        existing.contentHash != incoming.contentHash ||
        existing.receiptId != incoming.receiptId ||
        _owner(existing.cidNumber, existing.chainId, existing.genesisHash) !=
            incoming.owner ||
        existing.storageUntil != incoming.storageUntil ||
        existing.chainBlock != incoming.chainBlock ||
        existing.publishedAt != incoming.publishedAt ||
        existing.postState != incoming.postState) {
      throw const SquarePostStoreException('post_id 已绑定另一条不可变发布事实');
    }
  }

  static bool _bytesEqual(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  static void _validateCidNumber(String cidNumber) {
    final bytes = utf8.encode(cidNumber);
    // CID 号码格式真源在 OnChina/链上；App 这里只复用跨端载荷的 1..32 UTF-8 / The original source of the CID number format is on OnChina/chain; the App only reuses the cross-end load of 1..32 UTF-8
    // 字节边界，不维护第二份号码正则。 / Byte boundary, do not maintain the second number regular rule.
    if (cidNumber.trim() != cidNumber || bytes.isEmpty || bytes.length > 32) {
      throw const SquarePostStoreException('cid_number 格式不合法');
    }
  }

  static void _requireNonEmpty(String value, String field) {
    if (value.trim().isEmpty || value.trim() != value) {
      throw SquarePostStoreException('$field 不能为空');
    }
  }
}

// 将已通过哈希校验的本地Manifest转换为只读帖子和媒体引用。 / Convert the local manifest that has passed the hash check into read-only posts and media citations.

class SquareLocalPostPresenterException implements Exception {
  const SquareLocalPostPresenterException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 本人本地发布副本的展示结果。 / The display results of my local release copy.
///
/// 媒体按CID/帖子/槽位交给数据库读取组件；缺失不能推断为远端删除。 / The media is handed over to the database to read the component by CID/post/slot; the omission cannot be inferred to be remote deletion.
class SquareLocalPostPresentation {
  const SquareLocalPostPresentation({required this.post});

  final SquarePost post;
}

/// 把通过 [SquarePostStore] 完整性闸门的原始 manifest 转成广场只读展示模型。 / Convert the original manifest through the [SquarePostStore] integrity gate into a square read-only display model.
///
/// 本转换仍会复核 SHA-256 和关键外层字段，防止调用方绕过 Store 直接构造损坏值。 / This conversion will still review SHA-256 and key outer fields to prevent the caller from bypassing the Store and directly constructing the damaged value.
/// 转换只解析声明，实际字节由媒体组件查询；不生成远端地址。 / The conversion only parses the declaration, and the actual byte is queried by the media component; the remote address is not generated.
class SquareLocalPostPresenter {
  const SquareLocalPostPresenter();

  SquareLocalPostPresentation present(SquareLocalPost local) {
    final actualHash = sha256.convert(local.manifestBytes).toString();
    if (actualHash != local.contentHash) {
      throw const SquareLocalPostPresenterException(
        '本地 manifest 与 content_hash 不一致',
      );
    }

    final manifest = _decodeManifest(local);
    final postCategory = _parsePostCategory(local.postCategory);
    final postType = _parsePostType(local.postType);
    final text = manifest['text'];
    final mediaItems = manifest['media_items'];
    if (text is! String || mediaItems is! List) {
      throw const SquareLocalPostPresenterException('本地 manifest 正文或媒体声明不完整');
    }

    final media = <SquareMediaItem>[];
    for (final item in mediaItems) {
      if (item is! Map) {
        throw const SquareLocalPostPresenterException('本地 manifest 媒体声明损坏');
      }
      final mediaKind = item['media_kind'];
      if (mediaKind != SquareMediaKind.image.workerValue &&
          mediaKind != SquareMediaKind.video.workerValue) {
        throw const SquareLocalPostPresenterException(
          '本地 manifest media_kind 不合法',
        );
      }
      media.add(
        SquareMediaItem(
          mediaKind: mediaKind == 'image'
              ? SquareMediaKind.image
              : SquareMediaKind.video,
          url: '',
          cidNumber: local.cidNumber,
          postId: local.postId,
          mediaIndex: media.length,
          byteSize: item['byte_size'] as int?,
          pixelWidth: item['pixel_width'] as int?,
          pixelHeight: item['pixel_height'] as int?,
        ),
      );
    }

    final title = manifest['post_title'];
    if (title != null && title is! String) {
      throw const SquareLocalPostPresenterException('本地 manifest title 不合法');
    }
    if (postType == SquarePostType.article &&
        (title is! String || title.trim().isEmpty)) {
      throw const SquareLocalPostPresenterException('本地文章标题不能为空');
    }
    // 规范 manifest 必须声明首项图片；否则该文章 / The specification manifest must declare the first picture; otherwise, the article
    // 不具备首图真源，不能作为正常文章进入本人内容列表。 / Without the original source of the first picture, it cannot be entered into my content list as a normal article.
    if (postType == SquarePostType.article &&
        (mediaItems.isEmpty ||
            mediaItems.first is! Map ||
            (mediaItems.first as Map)['media_kind'] !=
                SquareMediaKind.image.workerValue)) {
      throw const SquareLocalPostPresenterException('本地文章首图声明缺失');
    }

    return SquareLocalPostPresentation(
      post: SquarePost(
        postId: local.postId,
        isLocal: true,
        mediaItems: media,
        author: SquareAuthor(
          accountId: local.accountId,
          cidNumber: local.cidNumber,
          userIdentity: local.owner,
        ),
        postCategory: postCategory,
        postType: postType,
        postVisibility: SquarePostVisibility.parse(local.postVisibility),
        title: title as String?,
        text: text,
        contentSections: parseArticleContentSections(
          manifest['content_sections'],
        ),
        publishedAt: DateTime.fromMillisecondsSinceEpoch(local.publishedAt),
        contentHash: local.contentHash,
        receiptId: local.receiptId,
        chainBlock: local.chainBlock,
        hasPublishedIdentity: local.owner != null || local.chainBlock != null,
      ),
    );
  }

  static Map<String, dynamic> _decodeManifest(SquareLocalPost local) {
    try {
      final decoded = jsonDecode(
        utf8.decode(local.manifestBytes, allowMalformed: false),
      );
      if (decoded is! Map<String, dynamic> ||
          decoded['schema'] != SquarePostStore.manifestSchema ||
          decoded['cid_number'] != local.cidNumber ||
          decoded['post_type'] != local.postType) {
        throw const SquareLocalPostPresenterException('本地 manifest 与发布事实不一致');
      }
      return decoded;
    } on SquareLocalPostPresenterException {
      rethrow;
    } on Object {
      throw const SquareLocalPostPresenterException(
        '本地 manifest 不是合法 UTF-8 JSON',
      );
    }
  }

  static SquarePostCategory _parsePostCategory(String value) {
    for (final category in SquarePostCategory.values) {
      if (category.workerValue == value) return category;
    }
    throw const SquareLocalPostPresenterException('本地 post_category 不合法');
  }

  static SquarePostType _parsePostType(String value) {
    for (final postType in SquarePostType.values) {
      if (postType.workerValue == value) return postType;
    }
    throw const SquareLocalPostPresenterException('本地 post_type 不合法');
  }
}

// 同步本人帖子原件并协调原删除事实和检查点。 / Synchronize the original of my post and coordinate the original deletion facts and checkpoints.

// 按CID增量恢复远端发布事实，逐页原子落盘且保留本地历史。 / Incrementally restore remote publication facts by CID, atomically persist each page, and preserve local history.

typedef SquareSelfPostPageLoader =
    Future<SquareLocalPostPage> Function({
      required SquareSession session,
      String? cursor,
      required int limit,
    });

/// 本人已发布广场内容的增量回灌协调器。 / I have released the incremental backfill coordinator of the square content.
///
/// 同步只会补写 Worker 仍保留的发布事实，绝不会因为会员到期或远端删除而反向删除 / Synchronization will only supplement the publication facts that Worker still retains, and will never be deleted in reverse due to membership expiration or remote deletion.
/// 本地副本。每页原子落盘，全部目标页成功后才推进检查点；中途失败时下次从远端 / local copies. Persist each page atomically and advance the checkpoint only after all target pages succeed; after an intermediate failure, the next attempt scans the remote
/// 最新位置重新扫描，已落盘页依靠 post_id 不可变事实幂等重放。 / latest position again, replaying persisted pages idempotently using immutable facts keyed by post_id.
class SquarePostSyncService {
  SquarePostSyncService({
    SquareSelfPostPageLoader? pageLoader,
    SquarePostStore? store,
    SquareContentClient? api,
  }) : _pageLoader =
           pageLoader ??
           (api ?? SquareContentClient()).fetchSelfPublishedPostCopies,
       _store = store ?? const SquarePostStore(),
       _api = api ?? SquareContentClient();

  static const int pageSize = 5;

  List<Map<String, dynamic>> _declarations(SquareLocalPost post) {
    if (sha256.convert(post.manifestBytes).toString() != post.contentHash) {
      throw StateError('正文哈希不一致');
    }
    final raw = jsonDecode(utf8.decode(post.manifestBytes));
    if (raw is! Map ||
        raw['cid_number'] != post.cidNumber ||
        raw['schema'] != SquarePostStore.manifestSchema ||
        raw['media_items'] is! List) {
      throw StateError('正文归属或媒体声明损坏');
    }
    return (raw['media_items'] as List).map((value) {
      if (value is! Map<String, dynamic> ||
          !{'image', 'video'}.contains(value['media_kind']) ||
          value['byte_size'] is! int ||
          (value['byte_size'] as int) <= 0 ||
          value['body_hash'] is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(value['body_hash'])) {
        throw StateError('媒体声明损坏');
      }
      return value;
    }).toList();
  }

  Future<List<SquareMediaReference>?> _existingMedia(
    SquareLocalPost post,
  ) async {
    final declarations = _declarations(post);
    final refs = await _media.referencesForContent(
      cidNumber: post.cidNumber,
      contentKind: 'post',
      contentId: post.postId,
    );
    if (refs.length != declarations.length * 2) return null;
    for (var i = 0; i < declarations.length; i++) {
      final item = declarations[i];
      for (final role in [
        'main',
        item['media_kind'] == 'video' ? 'cover' : 'thumbnail',
      ]) {
        final matching = refs
            .where((r) => r.mediaIndex == i && r.mediaRole == role)
            .toList();
        if (matching.length != 1) return null;
        final stored = await _media.get(
          cidNumber: post.cidNumber,
          bodyHash: matching.single.bodyHash,
        );
        if (stored == null || !stored.isComplete) return null;
        if (role != 'main' && stored.mediaKind != 'image') return null;
        if (role == 'main' &&
            (stored.bodyHash != item['body_hash'] ||
                stored.byteSize != item['byte_size'] ||
                stored.mediaKind != item['media_kind'])) {
          return null;
        }
      }
    }
    return refs;
  }

  /// 主媒体对照已确认manifest；衍生图由HTTPS详情指定，计算本地完整性摘要后入库。 / The main media comparison has been confirmed manifest; the derivative diagram is specified by HTTPS details, and the local integrity summary is calculated and entered into the library.
  /// 详情当前没有衍生图哈希，不能把本地摘要宣称成链上或manifest对衍生图的承诺。 / There is no derivative diagram hash for details at present, and the local summary cannot be declared as a commitment to the derivative diagram on the chain or manifest.
  Future<List<SquareMediaReference>> _restoreMedia(
    SquareSession session,
    SquareLocalPost post,
    void Function() check,
  ) async {
    final existing = await _existingMedia(post);
    if (existing != null) return existing;
    final declarations = _declarations(post);
    final remote = await _api.fetchPostMedia(session: session, post: post);
    if (remote.length != declarations.length) throw StateError('远端媒体数量不一致');
    final refs = <SquareMediaReference>[];
    for (var i = 0; i < declarations.length; i++) {
      check();
      final item = declarations[i];
      final source = remote[i];
      for (final field in ['media_kind', 'byte_size', 'body_hash']) {
        if (source[field] != item[field]) throw StateError('远端媒体与正文声明不一致');
      }
      final descriptor = SquareStoredMedia(
        cidNumber: post.cidNumber,

        mediaKind: item['media_kind'] as String,
        contentType: item['media_kind'] == 'video' ? 'video/mp4' : 'image/webp',
        byteSize: item['byte_size'] as int,
        bodyHash: item['body_hash'] as String,
      );
      final stored = await _media.get(
        cidNumber: post.cidNumber,
        bodyHash: descriptor.bodyHash,
      );
      if (stored?.isComplete != true) {
        // 上轮下载可能留下错误字节；本次显式重试只重建未完成、无引用的媒体。 / The previous download may have left incorrect bytes. This explicit retry rebuilds only incomplete, unreferenced media.
        // 完成的本地原件永远不因此删除，引用检查由仓库原子执行。 / Never delete a completed local original for this reason; the repository checks its references atomically.
        if (stored != null) {
          await _media.deleteUnused(
            cidNumber: post.cidNumber,
            bodyHash: descriptor.bodyHash,
          );
        }
        final response = await _api.openPostMedia(
          source['url'] as String,
          session: session,
          expectedBytes: descriptor.byteSize,
        );
        if (response.contentLength != null &&
            response.contentLength != descriptor.byteSize) {
          await response.stream.listen(null).cancel();
          throw StateError('媒体响应长度不一致');
        }
        await _media.saveStream(
          descriptor,
          response.stream.timeout(const Duration(seconds: 30)).map((chunk) {
            check();
            return chunk;
          }),
        );
      }
      final role = descriptor.mediaKind == 'video' ? 'cover' : 'thumbnail';
      if (source['preview_url'] is! String) {
        throw StateError('衍生图声明不一致');
      }
      final preview = await _api.openPostMedia(
        source['preview_url'] as String,
        session: session,
      );
      const limit = 4 * 1024 * 1024;
      if ((preview.contentLength ?? 0) > limit) {
        await preview.stream.listen(null).cancel();
        throw StateError('衍生图超出大小限制');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in preview.stream.timeout(
        const Duration(seconds: 30),
      )) {
        check();
        if (bytes.length + chunk.length > limit) throw StateError('衍生图超出大小限制');
        bytes.add(chunk);
      }
      final data = bytes.takeBytes();
      final type = preview.headers['content-type']?.split(';').first.trim();
      if (data.isEmpty ||
          !{'image/jpeg', 'image/png', 'image/webp'}.contains(type)) {
        throw StateError('衍生图格式无效');
      }
      final validHeader = switch (type) {
        'image/png' =>
          data.length >= 8 &&
              data.take(8).join(',') == '137,80,78,71,13,10,26,10',
        'image/jpeg' =>
          data.length >= 3 &&
              data[0] == 255 &&
              data[1] == 216 &&
              data[2] == 255,
        'image/webp' =>
          data.length >= 12 &&
              ascii.decode(data.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
              ascii.decode(data.sublist(8, 12), allowInvalid: true) == 'WEBP',
        _ => false,
      };
      if (!validHeader ||
          (preview.contentLength != null &&
              preview.contentLength != data.length)) {
        throw StateError('衍生图字节与响应声明不一致');
      }
      final digest = sha256.convert(data).toString();
      await _media.saveStream(
        SquareStoredMedia(
          cidNumber: post.cidNumber,

          mediaKind: 'image',
          contentType: type!,
          byteSize: data.length,
          bodyHash: digest,
        ),
        Stream.value(data),
      );
      refs.addAll([
        SquareMediaReference(
          cidNumber: post.cidNumber,
          bodyHash: descriptor.bodyHash,
          contentKind: 'post',
          contentId: post.postId,
          mediaIndex: i,
          mediaRole: 'main',
        ),
        SquareMediaReference(
          cidNumber: post.cidNumber,
          bodyHash: digest,
          contentKind: 'post',
          contentId: post.postId,
          mediaIndex: i,
          mediaRole: role,
        ),
      ]);
    }
    return refs;
  }

  final SquareSelfPostPageLoader _pageLoader;
  final SquarePostStore _store;
  final SquareContentClient _api;
  static const _media = SquareMediaStore();
  static final _inflight = <ServiceUserIdentity, Future<void>>{};

  static final _bindings = <ServiceUserIdentity, String>{};

  /// 只接受明确的用户操作；同CID和绑定的在途刷新跨服务实例合并。 / Only clear user operations are accepted; merge with CID and bound in-the-way refresh cross-service instances.
  Future<void> sync(
    SquareSession session, {
    required bool userInitiated,
    bool Function()? isCurrent,
  }) {
    if (!userInitiated) throw StateError('普通加载不得启动本人内容同步');
    final binding =
        '${session.accountId}:${session.userIdentity.chainId}:${session.userIdentity.genesisHash}:${session.sessionToken}';
    void check() {
      if (!session.isUsable || !(isCurrent?.call() ?? true)) {
        throw StateError('同步身份已变化');
      }
    }

    check();
    final owner = session.userIdentity;
    final running = _inflight[owner];
    if (running != null) {
      if (_bindings[owner] != binding) {
        throw StateError('不能共用旧身份的同步任务');
      }
      return running;
    }
    _bindings[owner] = binding;

    late final Future<void> task;
    task = () async {
      try {
        await _sync(session, check);
      } finally {
        if (identical(_inflight[owner], task)) {
          _inflight.remove(owner);
          _bindings.remove(owner);
        }
      }
    }();
    _inflight[owner] = task;
    return task;
  }

  Future<void> _sync(SquareSession session, void Function() check) async {
    // 删除恢复先于拉取，避免同轮把用户已删除内容重新导入。 / Delete and restore before pulling, to avoid re-importing the user's deleted content in the same round.
    await SquarePostDeletionCoordinator(remoteDeletion: _api).recover(session);
    check();
    final checkpoint = await _store.readSyncCheckpoint(
      session.cidNumber,
      owner: session.userIdentity,
    );
    var repairMedia = false;
    for (final post in await _store.listByCid(
      session.cidNumber,
      owner: session.userIdentity,
    )) {
      if (await _existingMedia(post) == null) {
        repairMedia = true;
        break;
      }
    }
    final seenCursors = <String>{};
    String? cursor;
    SquareLocalPost? remoteNewest;
    SquareLocalPost? previousItem;

    while (true) {
      check();
      final page = await _pageLoader(
        session: session,
        cursor: cursor,
        limit: pageSize,
      );
      if (page.items.length > pageSize) {
        throw const SquarePostStoreException('本人副本回灌页超过客户端上限');
      }

      for (final item in page.items) {
        if (item.cidNumber != session.cidNumber ||
            (item.owner != null && item.owner != session.userIdentity)) {
          throw const SquarePostStoreException('回灌内容不属于当前会话 CID');
        }
        final previous = previousItem;
        if (previous != null &&
            (item.publishedAt > previous.publishedAt ||
                (item.publishedAt == previous.publishedAt &&
                    item.postId.compareTo(previous.postId) <= 0))) {
          throw const SquarePostStoreException('本人副本回灌顺序不稳定');
        }
        previousItem = item;
        remoteNewest ??= item;
      }

      final references = <String, List<SquareMediaReference>>{};
      for (final post in page.items) {
        check();
        if (await _store.readDeletion(post.cidNumber, post.postId) != null) {
          references[post.postId] = [];
          continue;
        }
        references[post.postId] = await _restoreMedia(session, post, check);
      }
      check();
      await _store.saveSyncedPage(page.items, references);

      final reachedCheckpoint =
          checkpoint?.postId != null &&
          page.items.any(
            (item) =>
                item.postId == checkpoint!.postId &&
                item.publishedAt == checkpoint.publishedAt,
          );
      if ((!repairMedia && reachedCheckpoint) || page.nextCursor == null) {
        break;
      }
      final nextCursor = page.nextCursor!;
      if (!seenCursors.add(nextCursor)) {
        throw const SquarePostStoreException('本人副本回灌游标发生循环');
      }
      cursor = nextCursor;
    }

    // 检查点只记录 Worker 最新发布事实，不记录本次设备同步时间。 / The checkpoint only records the latest release facts of Worker, and does not record the synchronization time of this device.
    check();
    await _store.writeSyncCheckpoint(
      cidNumber: session.cidNumber,
      owner: session.userIdentity,
      checkpoint: SquarePostSyncCheckpoint(
        postId: remoteNewest?.postId,
        publishedAt: remoteNewest?.publishedAt ?? 0,
      ),
    );
  }
}

// 确认远端删除后清理同CID本地副本，保留失败恢复。 / After confirming the remote deletion, clean up the local copy with the CID and keep the failure recovery.

/// 帖子删除的统一生命周期边界，供详情页和“编辑后替换旧帖”共同使用。 / The unified lifecycle boundary of post deletion is for the joint use of the detail page and the "replace old posts after editing".
abstract class SquarePostDeleteCoordinator {
  Future<void> delete({
    required SquareSession session,
    required String cidNumber,
    required String postId,
  });
}

/// 先确认 Worker 已删除（或明确已不存在），再删除同 CID 的本地副本。 / First confirm that Worker has been deleted (or clearly no longer exists), and then delete the local copy of the same CID.
///
/// 归属唯一以 CID 判断，不能用可换绑的 account_id。只有 Worker 精确返回 / The only one is judged by CID, and the exchangeable account_id cannot be used. Only Worker returns accurately.
/// `404/post_not_found` 才视为远端已不存在；权限、会话、网络等错误一律保留本地副本。 / `404/post_not_found` is considered to be far-end no longer existent; permissions, sessions, networks and other errors will be kept as local copies.
class SquarePostDeletionCoordinator implements SquarePostDeleteCoordinator {
  SquarePostDeletionCoordinator({
    SquarePostDeletionService? remoteDeletion,
    SquareLocalPostDeletionStore? localStore,
  }) : _remoteDeletion = remoteDeletion ?? SquareContentClient(),
       _localStore = localStore ?? const SquarePostStore();

  final SquarePostDeletionService _remoteDeletion;
  final SquareLocalPostDeletionStore _localStore;
  static const _journal = SquarePostStore();

  /// 仅显式刷新或用户继续操作时恢复；confirmed只重试本地，不重复访问远端。 / Recover only on an explicit refresh or when the user continues the operation; confirmed records retry only local work without contacting the remote service again.
  Future<void> recover(SquareSession session) async {
    for (final row in await _journal.deletionsToRecover(
      session.cidNumber,
      owner: session.userIdentity,
    )) {
      await delete(
        session: session,
        cidNumber: row.cidNumber,
        postId: row.postId,
      );
    }
  }

  @override
  Future<void> delete({
    required SquareSession session,
    required String cidNumber,
    required String postId,
  }) async {
    if (cidNumber != session.cidNumber) {
      throw const SquareApiException(
        '只能删除本人内容',
        statusCode: 403,
        errorCode: 'post_owner_mismatch',
      );
    }

    await session.validateCurrent();
    final owner = session.userIdentity;
    await _journal.recordDeletion(cidNumber, postId, owner: owner);
    final record = await _journal.readDeletion(cidNumber, postId, owner: owner);
    if (record!.jobState != 'confirmed') {
      try {
        await _remoteDeletion.deletePost(session: session, postId: postId);
      } on SquareApiException catch (error) {
        final alreadyAbsent =
            error.statusCode == 404 && error.errorCode == 'post_not_found';
        if (!alreadyAbsent) rethrow;
      }
      await _journal.recordDeletion(
        cidNumber,
        postId,
        confirmed: true,
        owner: owner,
      );
    }

    await session.validateCurrent();
    final local = _localStore;
    if (local is SquarePostStore) {
      await local.delete(cidNumber: cidNumber, postId: postId, owner: owner);
    } else {
      await local.delete(cidNumber: cidNumber, postId: postId);
    }
  }
}
