// 广场内容、草稿及待处理事实存储。 / Square content, draft and pending fact storage.

import 'dart:async';

import 'package:isar_community/isar.dart';
import 'package:citizen_storage/core.dart';
part 'social.g.dart';

// 持久化广场帖子副本、草稿、评论及待重试和删除事实。 / Persistent square post copies, drafts, comments and retry and delete facts.

/// 按浏览者CID和帖子保存已读取评论与待重试操作；公开内容不写入聊天历史。 / Store read comments and pending retry operations by viewer CID and post; never write public content into chat history.
@Name('reply')
@collection
class Reply {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(composite: [CompositeIndex('postId')], unique: true, replace: true)
  late String cidNumber;
  @Name('post_id')
  late String postId;
  @Name('page_data')
  late String pageData;
  @Name('pending_data')
  String? pendingData;
}

/// 用户明确删除的持久事实；确认后保留以阻止迟到同步复活帖子。 / The persistent fact that the user clearly deletes; keep it after confirmation to prevent late synchronous resurrection posts.
@Name('erase')
@collection
class Erase {
  @Name('id')
  Id rowId = Isar.autoIncrement;
  @Name('cid_number')
  @Index(composite: [CompositeIndex('postId')], unique: true)
  late String cidNumber;
  @Name('chain_id')
  String? chainId;
  @Name('genesis_hash')
  String? genesisHash;
  @Name('post_id')
  late String postId;
  @Name('job_state')
  late String jobState;
}

/// 本人已发布广场内容的设备本地副本。 / I have released a local copy of the equipment of the content of the square.
///
/// 新发布使用 CID 和登记链记录归属，账户只辅助本地展示。 / [cidNumber] is the content belonging to the true source, and [accountId] only records the fact of the on-chain signature account at the time of publication.
/// 正文与媒体声明只保存已经由内容哈希确认的原始 manifest 字节。 / Text and media statements only save the original manifest bytes that have been confirmed by the content hash.
@Name('post')
@collection
class Post {
  @Name('post_visibility')
  String postVisibility = 'public';

  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('post_id')
  @Index(unique: true, replace: true)
  late String postId;

  @Name('cid_number')
  @Index()
  late String cidNumber;
  @Name('chain_id')
  String? chainId;
  @Name('genesis_hash')
  String? genesisHash;

  @Name('account_id')
  late String accountId;
  @Name('post_category')
  late String postCategory;
  @Name('post_type')
  late String postType;
  @Name('manifest_bytes')
  late List<byte> manifestBytes;
  @Name('content_hash')
  late String contentHash;
  @Name('receipt_id')
  late String receiptId;
  @Name('chain_block')
  int? chainBlock;

  @Name('published_at')
  @Index()
  late int publishedAt;

  @Name('post_state')
  late String postState;
  @Name('storage_until')
  int? storageUntil;
}

/// 广场发帖草稿。 / Post the draft in the square.
///
/// 草稿属于 Social 域，不得借用 UserIsar 或通用数据库。媒体与文章块使用规范 JSON 保存 / The draft belongs to the Social domain and must not borrow UserIsar or the general database. Media and article block usage specification JSON save
/// 是因为它们本身是有序嵌套结构；主键、类型、正文和时间均为显式字段，禁止再把整条 / Because they themselves are ordered nested structures; the primary key, type, body and time are all explicit fields, and it is forbidden to put the whole
/// 草稿塞进通用 KV。 / The draft is stuffed into the general KV.
@Name('draft')
@collection
class Draft {
  @Name('post_visibility')
  String postVisibility = 'public';

  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('draftId')], unique: true, replace: true)
  late String cidNumber;
  @Name('chain_id')
  String? chainId;
  @Name('genesis_hash')
  String? genesisHash;

  @Name('draft_id')
  late String draftId;
  @Name('post_type')
  late String postType;
  @Name('post_title')
  String? title;
  @Name('post_text')
  late String text;
  @Name('media_data')
  late String mediaData;
  @Name('section_data')
  String? sectionData;

  @Name('updated_at')
  @Index()
  late int updatedAt;
}

/// 本人广场副本的远端同步检查点。 / The remote synchronous checkpoint of the copy of my square.
///
/// 它只记录一次完整回灌结束时的远端事实，不保存设备当前时间。 / It only records the far-end facts at the end of a complete backfill and does not save the current time of the device.
@Name('cursor')
@collection
class PostCursor {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('chainId'), CompositeIndex('genesisHash')], unique: true, replace: true)
  late String cidNumber;
  @Name('chain_id')
  String? chainId;
  @Name('genesis_hash')
  String? genesisHash;

  @Name('post_id')
  String? postId;
  @Name('published_at')
  late int publishedAt;
}

/// 用户明确删除草稿或发布成功后留下的文件清理事实。 / The user clearly deletes the draft or the file left after successful publication to clean up the facts.
///
/// 数据库事务先删除草稿并写入本行，事务外再删除媒体目录；文件系统失败时保留本行， / The database transaction first deletes the draft and writes it to this line, and then deletes the media directory outside the transaction; keep this line when the file system fails,
/// 后续显式重试仍能精确定位。禁止持久化应用容器绝对路径。 / The subsequent explicit retry can still be accurately located. It is forbidden to persist the absolute path of the application container.
@Name('cleanup')
@collection
class Cleanup {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('draftId')], unique: true, replace: true)
  late String cidNumber;

  @Name('draft_id')
  late String draftId;
  @Name('cleanup_kind')
  late String cleanupKind;
  @Name('created_at')
  late int createdAt;
  @Name('try_count')
  late int tryCount;
  @Name('last_error')
  String? lastError;
}

/// 广场媒体描述；实际内容位于分块集合，不在列表查询中加载。 / Square media description; the actual content is located in the block collection and is not loaded in the list query.
///
/// 同一媒体标识可以属于不同 CID。isComplete 只由完整长度和 SHA-256 校验推进， / The same media identification can belong to different CIDs. isComplete is only promoted by full length and SHA-256 verification,
/// 不代表上传状态；未完成记录允许显式续写，不允许展示或绑定内容。 / It does not represent the upload status; unfinished records are allowed to be explicitly continued, and the display or binding content is not allowed.
@Name('media')
@collection
class Media {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('bodyHash')], unique: true)
  late String cidNumber;

  @Name('media_kind')
  late String mediaKind;
  @Name('content_type')
  late String contentType;
  @Name('byte_size')
  late int byteSize;
  @Name('body_hash')
  late String bodyHash;
  @Name('is_complete')
  bool isComplete = false;
}

/// 一个媒体字节块，最多 1 MiB；part_index 从零开始。 / A media byte block, up to 1 MiB; part_index starts from scratch.
///
/// 唯一索引禁止不同用户或不同块互相覆盖。末块长度由媒体描述确定；分块哈希 / The unique index prohibits different users or different blocks from overwriting each other. The length of the last block is determined by the media description; block hash
/// 用于范围读取校验，不能替代媒体完成前的整体哈希校验。 / It is used for range reading verification and cannot replace the overall hash verification before the media is completed.
@Name('chunk')
@collection
class Chunk {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(
    composite: [CompositeIndex('bodyHash'), CompositeIndex('partIndex')],
    unique: true,
  )
  late String cidNumber;

  @Name('body_hash')
  late String bodyHash;
  @Name('part_index')
  late int partIndex;
  @Name('part_bytes')
  late List<byte> partBytes;
  @Name('part_hash')
  late String partHash;
}

/// 草稿或帖子内的媒体槽位；主图、缩略图、视频封面分别关联。 / The media slot in the draft or post; the main picture, thumbnail and video cover are linked separately.
///
/// 槽位由CID、内容类型、内容标识、媒体序号及用途的自然字段唯一确定。 / The slot is uniquely determined by the natural fields of CID, content type, content identification, media serial number and purpose.
/// 删除槽位不删除媒体；仅无引用的媒体才允许显式删除。 / Deleting slots does not delete media; only media without references are allowed to be explicitly deleted.
@Name('link')
@collection
class MediaLink {
  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  late String cidNumber;

  @Name('body_hash')
  @Index(composite: [CompositeIndex('cidNumber')])
  late String bodyHash;

  @Name('content_id')
  @Index(
    composite: [CompositeIndex('cidNumber'), CompositeIndex('contentKind')],
  )
  late String contentId;

  @Name('content_kind')
  late String contentKind;
  @Name('media_index')
  late int mediaIndex;
  @Name('media_role')
  late String mediaRole;
}

/// 一次发布的持久恢复事实。上传和重试共用发布 ID，会话凭据不落盘。 / The persistent recovery fact of a single release does not save the session credentials; it is forbidden to re-initiate the same draft after the transaction is submitted.
/// 远端确认后与帖子、媒体关联及草稿删除在同一事务中收尾。 / After remote confirmation, complete the post, media references, and draft deletion within the same transaction.
@Name('publish')
@collection
class Publish {
  @Name('post_visibility')
  String postVisibility = 'public';

  @Name('id')
  Id rowId = Isar.autoIncrement;

  @Name('cid_number')
  @Index(composite: [CompositeIndex('draftId')], unique: true)
  late String cidNumber;
  @Name('chain_id')
  String? chainId;
  @Name('genesis_hash')
  String? genesisHash;
  @Name('draft_id')
  late String draftId;
  @Name('account_id')
  late String accountId;
  @Name('post_id')
  late String postId;
  @Name('post_type')
  late String postType;
  @Name('content_hash')
  late String contentHash;
  @Name('receipt_id')
  late String receiptId;
  @Name('upload_id')
  late String uploadId;
  @Name('manifest_bytes')
  late List<byte> manifestBytes;
  @Name('job_state')
  late String jobState;
  @Name('replace_id')
  String? replaceId;
  @Name('block_hash')
  String? blockHash;
  @Name('tx_hash')
  String? txHash;
  @Name('post_category')
  String? postCategory;
  @Name('chain_block')
  int? chainBlock;
  @Name('published_at')
  int? publishedAt;
  @Name('storage_until')
  int? storageUntil;
}

enum _SocialIsarLifecycle { active, closing, closed }

class _SocialOpeningCancelled implements Exception {
  const _SocialOpeningCancelled([this.cleanupError]);

  final Object? cleanupError;
}

/// 广场域独立数据库。 / Square domain independent database.
///
/// SocialIsar 拥有自己的数据库文件、schema、串行队列和关闭终态。广场操作挂起时不得 / SocialIsar owns its database file, schema, serial queue, and terminal closed state. While a Square operation is suspended, do not
/// 占用 App、钱包、聊天或用户数据库的队列。回调内只允许访问 SocialIsar；网络、平台、 / Queues that occupy the app, wallet, chat or user database. Only access to SocialIsar is allowed in the callback; network, platform,
/// 文件和跨域读取必须在回调外完成。 / File and cross-domain reading must be completed outside the callback.
class SocialIsar {
  SocialIsar._();

  static final SocialIsar instance = SocialIsar._();

  static final Object _operationZoneKey = Object();

  Isar? _isar;
  Future<Isar>? _opening;
  Future<bool>? _deleteInFlight;
  Future<void>? _closing;
  Future<void> _operationTail = Future<void>.value();
  bool _operationActive = false;
  _SocialIsarLifecycle _lifecycle = _SocialIsarLifecycle.active;
  int _generation = 0;

  static const Duration _gracefulDrainTimeout = Duration(milliseconds: 250);
  static const Duration _openingSettleTimeout = Duration(seconds: 2);
  static const Duration _forcedDeleteTimeout = Duration(seconds: 2);

  static const List<Duration> _busyRetryDelays = <Duration>[
    Duration(milliseconds: 80),
    Duration(milliseconds: 160),
    Duration(milliseconds: 320),
    Duration(milliseconds: 640),
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2400),
    Duration(milliseconds: 3600),
    Duration(milliseconds: 5000),
  ];

  /// Social 域的唯一 schema 清单。 / The unique schema list of the Social domain.
  static const List<CollectionSchema<dynamic>> _schemas =
      <CollectionSchema<dynamic>>[
        PostSchema,
        EraseSchema,
        DraftSchema,
        PostCursorSchema,
        CleanupSchema,
        MediaSchema,
        ChunkSchema,
        MediaLinkSchema,
        PublishSchema,
        ReplySchema,
      ];

  bool get hasActiveOperation => _operationActive;

  Future<Isar> db() async {
    _ensureActive();

    final current = _isar;
    if (current != null && current.isOpen) return current;

    final opening = _opening;
    if (opening != null) return opening;

    final generation = _generation;
    final task = _openForGeneration(generation);
    _opening = task;
    try {
      final opened = await task;
      if (_lifecycle != _SocialIsarLifecycle.active ||
          generation != _generation) {
        throw const _SocialOpeningCancelled();
      }
      _isar = opened;
      return opened;
    } finally {
      if (identical(_opening, task)) _opening = null;
    }
  }

  Future<T> read<T>(Future<T> Function(Isar isar) action) {
    return _enqueue(() async {
      final isar = await db();
      return action(isar);
    });
  }

  Future<T> writeTxn<T>(Future<T> Function(Isar isar) action) {
    return _enqueue(() async {
      final isar = await db();
      return isar.writeTxn<T>(() => action(isar));
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    if (identical(Zone.current[_operationZoneKey], this)) {
      throw StateError('禁止在 SocialIsar 操作回调内再次进入 SocialIsar；请先返回快照。');
    }
    _ensureActive();

    final generation = _generation;
    final previous = _operationTail;
    final completer = Completer<T>();
    _operationTail = completer.future.then<void>((_) {}, onError: (_) {});

    () async {
      try {
        await previous.catchError((_) {});
        if (_lifecycle != _SocialIsarLifecycle.active ||
            generation != _generation) {
          throw StateError('SocialIsar 已关闭，禁止继续执行或重新打开数据库。');
        }
        _operationActive = true;
        final result = await runZoned(
          () => _runWithBusyRetry(action),
          zoneValues: <Object?, Object?>{_operationZoneKey: this},
        );
        if (_lifecycle != _SocialIsarLifecycle.active ||
            generation != _generation) {
          throw StateError('SocialIsar 已关闭，旧操作结果已取消。');
        }
        completer.complete(result);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (generation == _generation) _operationActive = false;
      }
    }();

    return completer.future;
  }

  Future<T> _runWithBusyRetry<T>(Future<T> Function() action) async {
    for (var attempt = 0; attempt <= _busyRetryDelays.length; attempt++) {
      try {
        return await action();
      } catch (error) {
        if (!_isBusyError(error) || attempt == _busyRetryDelays.length) {
          rethrow;
        }
        await Future<void>.delayed(_busyRetryDelays[attempt]);
      }
    }
    throw StateError('unreachable');
  }

  bool _isBusyError(Object error) {
    final raw = error.toString().toLowerCase();
    return raw.contains('mdbxerror (11)') ||
        raw.contains('try again') ||
        raw.contains('active transaction');
  }

  void _ensureActive() {
    if (_lifecycle != _SocialIsarLifecycle.active) {
      throw StateError('SocialIsar 已关闭，禁止继续执行或重新打开数据库。');
    }
  }

  Future<Isar> _openForGeneration(int generation) async {
    final opened = await _open();
    if (_lifecycle == _SocialIsarLifecycle.active &&
        generation == _generation) {
      return opened;
    }
    try {
      final deleted = await _deleteInstance(opened)
          .timeout(_forcedDeleteTimeout);
      if (!deleted) throw StateError('Social 数据库仍被其它实例持有，未实际删除。');
      throw const _SocialOpeningCancelled();
    } catch (error) {
      if (error is _SocialOpeningCancelled) rethrow;
      throw _SocialOpeningCancelled(error);
    }
  }

  Future<bool> _deleteInstance(Isar isar) {
    final deleting = _deleteInFlight;
    if (deleting != null) return deleting;
    if (!isar.isOpen) return Future<bool>.value(true);

    final task = isar.close(deleteFromDisk: true);
    _deleteInFlight = task;
    task.then<void>(
      (_) {
        if (identical(_deleteInFlight, task)) _deleteInFlight = null;
      },
      onError: (Object _, StackTrace _) {
        if (identical(_deleteInFlight, task)) _deleteInFlight = null;
      },
    );
    return task;
  }

  Future<Isar> _open() async {
    await IsarCoreBootstrap.ensureTestCoreInitialized();

    final existing = Isar.getInstance('citizenapp_social');
    if (existing != null && existing.isOpen) {
      try {
        existing.posts;
        existing.erases;
        existing.drafts;
        existing.postCursors;
        existing.cleanups;
        existing.medias;
        existing.chunks;
        existing.mediaLinks;
        existing.publishs;
        existing.replys;
      } catch (error) {
        throw StateError('已打开的 SocialIsar 不是当前完整 schema：$error');
      }
      return existing;
    }

    // Isar 3.3.2 异步开库共用 FFI 输出指针；同步取得本域句柄后继续独立读写。 / Isar 3.3.2 Asynchronous library shares the FFI output pointer; continue to read and write independently after obtaining the domain handle synchronously.
    return Isar.openSync(
      _schemas,
      name: 'citizenapp_social',
      directory: await IsarCoreBootstrap.resolveDirectory(),
      // 媒体完整标记只能在持久提交后返回；不能用异步落盘承诺允许清理原内容。 / Media complete tags can only be returned after persistent submission; they cannot be allowed to clean up the original content with asynchronous disk drop promises.
      relaxedDurability: false,
      // 媒体分块仍共享一个广场库；容量达到上限时明确失败，禁止淘汰用户内容。 / Media blocks still share a square library; when the capacity reaches the upper limit, it clearly fails, and it is forbidden to eliminate user content.
      // 两端统一4GiB映射上限，容纳既有3GB单视频；真机验证映射与容量边界。 / The upper limit of 4GiB mapping is unified at both ends, which accommodates the existing 3GB single video; the real machine verifies the mapping and capacity boundary.
      maxSizeMiB: 4096,
    );
  }

  Future<void> resetForTest() async {
    if (!IsarCoreBootstrap.isFlutterTest) return;
    await closeAndDeleteFromDisk();
    _isar = null;
    _opening = null;
    _deleteInFlight = null;
    _closing = null;
    _operationTail = Future<void>.value();
    _operationActive = false;
    _generation += 1;
    _lifecycle = _SocialIsarLifecycle.active;
  }

  /// 既有 AppLock 显式擦除入口调用；普通启动和读取绝不调用本方法。 / The existing AppLock explicitly erases the entrance call; this method is never called for ordinary startup and reading.
  Future<void> closeAndDeleteFromDisk() {
    final inFlight = _closing;
    if (_lifecycle == _SocialIsarLifecycle.closing && inFlight != null) {
      return inFlight;
    }

    _lifecycle = _SocialIsarLifecycle.closing;
    _generation += 1;
    late final Future<void> task;
    task = _closeAndDeleteInternal().whenComplete(() {
      _lifecycle = _SocialIsarLifecycle.closed;
      if (identical(_closing, task)) _closing = null;
    });
    _closing = task;
    return task;
  }

  Future<void> _closeAndDeleteInternal() async {
    final failures = <String>[];
    final tailAtClose = _operationTail;
    var deleteWasAttempted = false;

    try {
      await tailAtClose.timeout(_gracefulDrainTimeout);
    } on TimeoutException {
      // 永久等待的 Social 操作不能阻止显式安全擦除继续关闭本数据库。 / The Social operation that is waiting forever cannot prevent the explicit security erasure from continuing to close the database.
    } catch (error) {
      failures.add('等待 Social 操作队列失败：$error');
    }

    final openingAtClose = _opening;
    if (openingAtClose != null) {
      try {
        await openingAtClose.timeout(_openingSettleTimeout);
      } on _SocialOpeningCancelled catch (error) {
        if (error.cleanupError != null) {
          failures.add('取消 Social 数据库打开后的删除失败：${error.cleanupError}');
        }
      } catch (error) {
        failures.add('等待 Social 数据库打开任务失败：$error');
      }
    }

    final candidates = <Isar>[];
    final tracked = _isar;
    final registered = Isar.getInstance('citizenapp_social');
    if (tracked != null) candidates.add(tracked);
    if (registered != null && !identical(registered, tracked)) {
      candidates.add(registered);
    }
    for (final candidate in candidates) {
      if (!candidate.isOpen) continue;
      deleteWasAttempted = true;
      try {
        final deleted = await _deleteInstance(candidate)
            .timeout(_forcedDeleteTimeout);
        if (!deleted) failures.add('Social 数据库仍被其它实例持有，未实际删除。');
      } catch (error) {
        failures.add('强制删除 Social 数据库失败：$error');
      }
    }

    final deleting = _deleteInFlight;
    if (deleting != null) {
      deleteWasAttempted = true;
      try {
        final deleted = await deleting.timeout(_forcedDeleteTimeout);
        if (!deleted) failures.add('Social 数据库删除没有落盘。');
      } catch (error) {
        failures.add('等待 Social 数据库删除落盘失败：$error');
      }
    }

    if (!deleteWasAttempted) {
      try {
        final coldDatabase = await _open().timeout(_openingSettleTimeout);
        final deleted = await coldDatabase
            .close(deleteFromDisk: true)
            .timeout(_forcedDeleteTimeout);
        if (!deleted) failures.add('Social 冷数据库删除没有落盘。');
      } catch (error) {
        failures.add('打开并删除 Social 冷数据库失败：$error');
      }
    }

    if ((_isar?.isOpen ?? false) == false) _isar = null;
    if (failures.isNotEmpty) throw StateError(failures.join('\n'));
  }
}
