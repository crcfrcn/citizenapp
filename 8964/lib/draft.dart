// 草稿箱、草稿与附件的本机持久化。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:citizen_square/media.dart';
import 'package:citizen_square/models.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart'
    as social_store
    show Cleanup, Draft, Media, Publish;
import 'package:citizen_system/theme.dart';
import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:flutter/material.dart';
import 'package:isar_community/isar.dart';
import 'package:language/language.dart';
import 'package:path_provider/path_provider.dart';

// 导入草稿媒体并保留受控临时文件和擦除生命周期。 / Import draft media and retain controlled temporary files and lifecycle deletion.

// 将草稿素材导入数据库，管理受控临时文件和擦除生命周期。 / Import draft materials into the database, manage controlled temporary files and erase lifecycle.

enum _ComposeDraftMediaLifecycle { active, closing, closed }

/// 草稿媒体数据库导入与临时处理文件域。 / Draft media database import and temporary processing file domain.
/// 持久内容只在 SocialIsar，临时文件丢失后从数据库重新生成。 / Persistent content is only available on SocialIsar and is regenerated from the database after temporary files are lost.
///
/// 文件操作使用独立串行队列和终态，数据库事务之外才进行文件操作。AppLock 显式擦除一旦进入 / File operations use a separate serial queue and terminal state, and run only outside database transactions. Once an explicit AppLock wipe enters
/// closing，新写入会同步拒绝；晚到 copy 也会清除自己产生的目录，不能在擦除后复活。 / Closing, new entries will be rejected synchronously; late arrivals will also delete the directories they created themselves, and cannot be revived after deletion.
class ComposeDraftMedia {
  const ComposeDraftMedia();

  static final Object _operationZoneKey = Object();
  static Future<void> _operationTail = Future<void>.value();
  static _ComposeDraftMediaLifecycle _lifecycle =
      _ComposeDraftMediaLifecycle.active;
  static int _generation = 0;
  static Future<void>? _closing;

  static const Duration _drainTimeout = Duration(seconds: 2);

  @visibleForTesting
  static Future<Directory> Function()? debugDocumentsDirectoryProvider;

  static Future<Directory> _documentsDirectory(
    Future<Directory> Function()? override,
  ) =>
      (override ??
      debugDocumentsDirectoryProvider ??
      getApplicationDocumentsDirectory)();

  static Future<Directory> _root({
    required bool create,
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    final docs = await _documentsDirectory(documentsDirectoryProvider);
    final dir = Directory('${docs.path}/square_drafts');
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.link ||
        type == FileSystemEntityType.file) {
      throw StateError('广场草稿根路径不是目录，拒绝继续文件操作。');
    }
    if (create && type == FileSystemEntityType.notFound) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<Directory> _draftDir(
    String cidNumber,
    String draftId, {
    required bool create,
    bool temporary = false,
  }) async {
    _validatePathSegment(cidNumber, 'cid_number');
    _validatePathSegment(draftId, 'draft_id');
    final root = temporary
        ? await _temporaryRoot(create: create)
        : await _root(create: create);
    final ownerDir = Uri.encodeComponent(cidNumber);
    final encodedDraftId = Uri.encodeComponent(draftId);
    final owner = Directory('${root.path}/$ownerDir');
    final ownerType = await FileSystemEntity.type(
      owner.path,
      followLinks: false,
    );
    if (ownerType == FileSystemEntityType.link ||
        ownerType == FileSystemEntityType.file) {
      throw StateError('广场草稿属主路径不是目录，拒绝继续文件操作。');
    }
    if (create && ownerType == FileSystemEntityType.notFound) {
      await owner.create(recursive: true);
    }
    final dir = Directory('${owner.path}/$encodedDraftId');
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.link ||
        type == FileSystemEntityType.file) {
      throw StateError('广场草稿媒体路径不是目录，拒绝继续文件操作。');
    }
    if (create && type == FileSystemEntityType.notFound) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static void _validatePathSegment(String value, String field) {
    if (value.trim().isEmpty ||
        value.trim() != value ||
        value == '.' ||
        value == '..') {
      throw ArgumentError.value(value, field, '不是合法的草稿路径标识');
    }
  }

  static Future<Directory> _temporaryRoot({
    required bool create,
    Future<Directory> Function()? directoryProvider,
  }) async {
    final parent =
        await (directoryProvider ??
            debugDocumentsDirectoryProvider ??
            getTemporaryDirectory)();
    final root = Directory('${parent.path}/square_media_work');
    final type = await FileSystemEntity.type(root.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw StateError('媒体临时路径不是目录');
    }
    if (create && type == FileSystemEntityType.notFound) await root.create();
    return root;
  }

  /// 先校验并提交数据库，再生成可删除的处理文件；外部原文件不在这里删除。 / First verify and submit to the database, then generate the processing files that can be deleted; the original files from the outside will not be deleted here.
  static Future<SquareLocalMediaDraft> persist(
    String cidNumber,
    String draftId,
    SquareLocalMediaDraft media,
  ) {
    Directory? createdDirectory;
    return _enqueueMutation(
      () async {
        const store = SquareMediaStore();
        final stored = media.bodyHash == null
            ? await store.saveFile(
                cidNumber: cidNumber,
                path: media.path,
                mediaKind: media.mediaKind.workerValue,
                contentType: media.contentType,
                byteSize: media.byteSize,
              )
            : await store.get(cidNumber: cidNumber, bodyHash: media.bodyHash!);
        if (stored == null ||
            !stored.isComplete ||
            stored.byteSize != media.byteSize ||
            stored.mediaKind != media.mediaKind.workerValue ||
            stored.contentType != media.contentType) {
          throw StateError('草稿媒体归属或完整性不匹配');
        }
        final dir = await _draftDir(
          cidNumber,
          draftId,
          create: true,
          temporary: true,
        );
        createdDirectory = dir;
        final ext = RegExp(r'^[a-zA-Z0-9]{1,10}$').hasMatch(media.fileExt)
            ? media.fileExt
            : 'bin';
        final target = File('${dir.path}/${stored.bodyHash}.$ext');
        if (await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.link) {
          throw StateError('媒体临时文件不能是符号链接');
        }
        final output = target.openWrite();
        try {
          for (
            var offset = 0;
            offset < stored.byteSize;
            offset += SquareMediaStore.chunkSize
          ) {
            output.add(
              await store.readRange(
                cidNumber: cidNumber,
                bodyHash: stored.bodyHash,
                offset: offset,
                length: math.min(
                  SquareMediaStore.chunkSize,
                  stored.byteSize - offset,
                ),
              ),
            );
            await output.flush();
          }
        } finally {
          await output.close();
        }
        return SquareLocalMediaDraft(
          mediaKind: media.mediaKind,
          path: target.path,
          bodyHash: stored.bodyHash,
          fileName: media.fileName,
          contentType: media.contentType,
          byteSize: media.byteSize,
          videoSecs: media.videoSecs,
          pixelWidth: media.pixelWidth,
          pixelHeight: media.pixelHeight,
          assetId: media.assetId,
        );
      },
      onInvalidated: () async {
        final dir = createdDirectory;
        if (dir != null && await dir.exists()) {
          await dir.delete(recursive: true);
        }
      },
    );
  }

  /// 删除一条草稿的整个媒体目录；路径不存在时不创建任何目录。 / Delete the entire media directory of a draft; no directory is created if the path does not exist.
  static Future<void> deleteDir(String cidNumber, String draftId) {
    return _enqueueMutation(() async {
      final dir = await _draftDir(cidNumber, draftId, create: false);
      if (await dir.exists()) await dir.delete(recursive: true);
      final work = await _draftDir(
        cidNumber,
        draftId,
        create: false,
        temporary: true,
      );
      if (await work.exists()) await work.delete(recursive: true);
    });
  }

  static Future<T> _enqueueMutation<T>(
    Future<T> Function() action, {
    Future<void> Function()? onInvalidated,
  }) {
    if (identical(Zone.current[_operationZoneKey], true)) {
      throw StateError('禁止在广场草稿文件操作内再次进入同一文件队列。');
    }
    if (_lifecycle != _ComposeDraftMediaLifecycle.active) {
      throw StateError('广场草稿文件域已关闭，禁止继续写入。');
    }

    final generation = _generation;
    final previous = _operationTail;
    final completer = Completer<T>();
    _operationTail = completer.future.then<void>((_) {}, onError: (_) {});
    () async {
      try {
        await previous.catchError((_) {});
        if (_lifecycle != _ComposeDraftMediaLifecycle.active ||
            generation != _generation) {
          throw StateError('广场草稿文件域已关闭，排队操作已取消。');
        }
        final result = await runZoned(
          action,
          zoneValues: <Object?, Object?>{_operationZoneKey: true},
        );
        if (_lifecycle != _ComposeDraftMediaLifecycle.active ||
            generation != _generation) {
          throw StateError('广场草稿文件域已关闭，旧操作结果已取消。');
        }
        completer.complete(result);
      } catch (error, stackTrace) {
        // 擦除后晚到的操作即使在数据库读取阶段失败，也必须清除已创建的处理目录。 / Even if the operation that was delayed after deletion fails during the database read phase, the created processing directory must be cleared.
        if (_lifecycle != _ComposeDraftMediaLifecycle.active ||
            generation != _generation) {
          try {
            await onInvalidated?.call();
          } catch (cleanupError, cleanupStack) {
            completer.completeError(cleanupError, cleanupStack);
            return;
          }
        }
        completer.completeError(error, stackTrace);
      }
    }();
    return completer.future;
  }

  /// AppLock 显式安全擦除调用；只删除草稿目录和可再生的媒体工作目录。 / AppLock explicit secure wipe calls; only deletes the Draft directory and the recoverable media work directory.
  static Future<void> closeAndDeleteAll({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) {
    final inFlight = _closing;
    if (_lifecycle == _ComposeDraftMediaLifecycle.closing && inFlight != null) {
      return inFlight;
    }

    _lifecycle = _ComposeDraftMediaLifecycle.closing;
    _generation += 1;
    late final Future<void> task;
    task = _closeAndDeleteInternal(documentsDirectoryProvider).whenComplete(() {
      _lifecycle = _ComposeDraftMediaLifecycle.closed;
      if (identical(_closing, task)) _closing = null;
    });
    _closing = task;
    return task;
  }

  static Future<void> _closeAndDeleteInternal(
    Future<Directory> Function()? documentsDirectoryProvider,
  ) async {
    try {
      await _operationTail.timeout(_drainTimeout);
    } on TimeoutException {
      // 晚到写入会在完成后检查 generation 并删除自己创建的草稿目录。 / After the late-arrival write operation is completed, the generation will be checked and the draft directory you created will be deleted.
    }
    final root = await _root(
      create: false,
      documentsDirectoryProvider: documentsDirectoryProvider,
    );
    if (await root.exists()) await root.delete(recursive: true);
    final work = await _temporaryRoot(
      create: false,
      directoryProvider: documentsDirectoryProvider,
    );
    if (await work.exists()) await work.delete(recursive: true);
  }

  @visibleForTesting
  static Future<void> resetForTest({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    await closeAndDeleteAll(
      documentsDirectoryProvider: documentsDirectoryProvider,
    );
    _operationTail = Future<void>.value();
    _closing = null;
    _generation += 1;
    _lifecycle = _ComposeDraftMediaLifecycle.active;
  }
}

// 保存和读取原草稿模型、媒体标识及持久状态。 / Save and read the original draft model, media identifiers and persistence state.

// 定义固定发布类型和可见范围的本地草稿及完整内容往返。 / Define the local drafts and complete content exchange with fixed publishing types and visibility ranges.

/// 广场草稿箱的一条草稿；发布类型在创建时固定为公文、文章或视频。 / A draft in the Square Draftbox; the publication type is fixed as a document, article or video when created.
///
/// 与发布 manifest 同构，便于恢复到发布页并直接发布： / Compatible with the publish manifest, making it easy to revert to the publish page and publish directly:
/// media 顺序 = [首图, ...正文媒体]（文章）/ 图集（公文）/ 单视频（视频）； / media sequence = [first picture, ...main text media] (article) / collection (official document) / single video (video);
/// contentSections 仅文章使用：每段保存 text_delta 与一个可选媒体引用。 / contentSections is only used for articles: each paragraph saves text_delta with an optional media citation.
class SquareComposeDraft {
  const SquareComposeDraft({
    required this.draftId,
    required this.cidNumber,
    this.owner,
    required this.postType,
    this.postVisibility = SquarePostVisibility.public,
    this.title,
    required this.text,
    required this.media,
    this.contentSections,
    required this.updatedAt,
  });

  final String draftId;

  /// 新草稿记录完整服务端用户；旧草稿可缺少登记链。
  final String cidNumber;
  final ServiceUserIdentity? owner;
  final SquarePostType postType;
  final SquarePostVisibility postVisibility;
  final String? title;
  final String text;
  final List<SquareLocalMediaDraft> media;
  final List<Map<String, Object?>>? contentSections;
  final int updatedAt;

  bool get isArticle => postType == SquarePostType.article;

  bool get isEmpty =>
      text.trim().isEmpty && media.isEmpty && (title?.trim().isEmpty ?? true);

  String get typeLabel => postType.label;

  /// 卡片摘要：文章优先标题，否则正文。 / Card summary: The article's priority title, otherwise the main text.
  String get summary {
    final trimmedTitle = title?.trim();
    if (isArticle && trimmedTitle != null && trimmedTitle.isNotEmpty) {
      return trimmedTitle;
    }
    return text.trim();
  }

  SquareComposeDraft copyWith({
    List<SquareLocalMediaDraft>? media,
    List<Map<String, Object?>>? contentSections,
    int? updatedAt,
    SquarePostVisibility? postVisibility,
  }) {
    return SquareComposeDraft(
      draftId: draftId,
      cidNumber: cidNumber,
      owner: owner,
      postType: postType,
      postVisibility: postVisibility ?? this.postVisibility,
      title: title,
      text: text,
      media: media ?? this.media,
      contentSections: contentSections ?? this.contentSections,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => {
    'draft_id': draftId,
    'cid_number': cidNumber,
    if (owner != null) 'owner': owner!.toJson(),
    'post_type': postType.workerValue,
    'post_visibility': postVisibility.name,
    if (title != null) 'title': title,
    'text': text,
    'media': media.map(_mediaToJson).toList(),
    if (contentSections != null) 'content_sections': contentSections,
    'updated_at': updatedAt,
  };

  String toJsonString() => jsonEncode(toJson());

  static SquareComposeDraft? fromJsonString(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return SquareComposeDraft.fromJson(decoded);
    } on FormatException {
      return null;
    }
  }

  factory SquareComposeDraft.fromJson(Map<String, dynamic> json) {
    final rawMedia = json['media'];
    final rawSections = json['content_sections'];
    final draftId = json['draft_id']?.toString() ?? '';
    final cidNumber = json['cid_number']?.toString() ?? '';
    final updatedAt = json['updated_at'] is int
        ? json['updated_at'] as int
        : int.tryParse(json['updated_at']?.toString() ?? '') ?? 0;
    if (draftId.isEmpty ||
        cidNumber.isEmpty ||
        updatedAt <= 0 ||
        rawMedia is! List ||
        (rawSections != null && rawSections is! List)) {
      throw const FormatException('草稿主键或时间不合法');
    }
    final rawOwner = json['owner'];
    final owner = ServiceUserIdentity.fromJson(rawOwner);
    if (rawOwner != null && (owner == null || owner.cidNumber != cidNumber)) {
      throw const FormatException('草稿登记链归属不一致');
    }
    return SquareComposeDraft(
      draftId: draftId,
      cidNumber: cidNumber,
      owner: owner,
      postType: _postTypeFromJson(json['post_type']),
      postVisibility: SquarePostVisibility.parse(json['post_visibility']),
      title: json['title']?.toString(),
      text: json['text']?.toString() ?? '',
      media: rawMedia.map((item) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('草稿媒体条目损坏');
        }
        return _mediaFromJson(item);
      }).toList(),
      contentSections: rawSections is List
          ? rawSections.map((e) {
              if (e is! Map) throw const FormatException('草稿文章条目损坏');
              return e.map((k, v) => MapEntry(k.toString(), v));
            }).toList()
          : null,
      updatedAt: updatedAt,
    );
  }

  static SquarePostType _postTypeFromJson(Object? value) {
    for (final postType in SquarePostType.values) {
      if (postType.workerValue == value) return postType;
    }
    throw const FormatException('草稿 post_type 不合法');
  }

  static Map<String, Object?> _mediaToJson(SquareLocalMediaDraft draft) => {
    'media_kind': draft.mediaKind.workerValue,
    'body_hash': draft.bodyHash ?? (throw const FormatException('草稿媒体尚未入库')),
    'file_name': draft.fileName,
    'content_type': draft.contentType,
    'byte_size': draft.byteSize,
    if (draft.pixelWidth != null) 'pixel_width': draft.pixelWidth,
    if (draft.pixelHeight != null) 'pixel_height': draft.pixelHeight,
    if (draft.assetId != null) 'asset_id': draft.assetId,
    if (draft.videoSecs != null) 'video_secs': draft.videoSecs,
  };

  static SquareLocalMediaDraft _mediaFromJson(Map<String, dynamic> json) {
    final mediaKind = switch (json['media_kind']) {
      'image' => SquareMediaKind.image,
      'video' => SquareMediaKind.video,
      _ => throw const FormatException('草稿 media_kind 不合法'),
    };
    return SquareLocalMediaDraft(
      mediaKind: mediaKind,
      // 持久草稿只引用已入库内容；路径仅在本次预览时再生。 / The permanent draft only references content that has been in stock; the path is only replayed during this preview.
      path: '',
      bodyHash: json['body_hash'] as String?,
      pixelWidth: json['pixel_width'] as int?,
      pixelHeight: json['pixel_height'] as int?,
      fileName: json['file_name']?.toString() ?? '',
      contentType: json['content_type']?.toString() ?? '',
      byteSize: json['byte_size'] is int
          ? json['byte_size'] as int
          : int.tryParse(json['byte_size']?.toString() ?? '') ?? 0,
      videoSecs: json['video_secs'] is int
          ? json['video_secs'] as int
          : int.tryParse(json['video_secs']?.toString() ?? ''),
      assetId: json['asset_id']?.toString().trim().isEmpty == false
          ? json['asset_id']?.toString()
          : null,
    );
  }
}

// 按CID保存和恢复广场草稿，协调媒体引用及待重试清理。 / Save and restore the plaza draft by CID, coordinate media references and pending retry cleanup.

/// 广场草稿箱存储契约（便于测试注入）。 / Square Draft Storage Agreement (for easy testing injection).
abstract class SquareComposeDraftRepository {
  Future<void> save(SquareComposeDraft draft);
  Future<List<SquareComposeDraft>> list(String cidNumber);
  Future<void> delete(String cidNumber, String draftId);

  /// 真实本地仓库处理待重试文件事实；测试仓库可使用空实现。 / Real local repository handles the fact of pending retry files; the test repository can use an empty implementation.
  Future<void> retryPendingFileCleanup({String? cidNumber}) async {}
}

class SquareComposeDraftStoreException implements Exception {
  const SquareComposeDraftStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 广场草稿的 SocialIsar 类型化仓库。 / SocialIsar type-typed repository for the square draft.
///
/// [list] 是严格纯读取：损坏行会 fail-closed 并原样保留，绝不在读取中修复、迁移、 / [list] is strictly pure reading: damaged lines will fail-close and be retained in their original state, never repaired, migrated, or modified during reading.
/// 删除数据库行或媒体。未发布草稿不按数量淘汰；用户明确删除时才写入文件清理事实， / Delete database rows or media. Unpublished drafts are not deleted based on quantity; only when users explicitly delete them are the deletion facts written into the file for cleanup,
/// 再于事务外尝试删除媒体目录。 / Additionally, try to delete the media directory outside of business matters.
class SquareComposeDraftStore implements SquareComposeDraftRepository {
  SquareComposeDraftStore._();

  static final SquareComposeDraftStore instance = SquareComposeDraftStore._();

  static const String _draftDirectoryCleanup = 'draft_directory';

  /// 与发布成功收尾共用的文件清理事实；调用方已处于 Social 写事务。 / File-cleanup records shared with successful publication completion; the caller is already inside a Social write transaction.
  static Future<void> planCleanupInTransaction(
    Isar db,
    String cid,
    String draftId,
  ) async {
    await db.collection<social_store.Cleanup>().putByCidNumberDraftId(
      _newCleanup(
        cidNumber: cid,
        draftId: draftId,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  @override
  Future<void> save(SquareComposeDraft draft) async {
    _validateIdentity(cidNumber: draft.cidNumber, draftId: draft.draftId);
    if (draft.owner != null &&
        (draft.owner?.isValid != true ||
            draft.owner?.cidNumber != draft.cidNumber)) {
      throw const SquareComposeDraftStoreException('草稿登记链归属不一致');
    }
    if (draft.updatedAt <= 0) {
      throw const SquareComposeDraftStoreException('草稿时间不合法');
    }
    final normalizedMedia = <SquareLocalMediaDraft>[];
    final importingFiles = draft.media.any((item) => item.bodyHash == null);
    for (final item in draft.media) {
      normalizedMedia.add(
        item.bodyHash == null
            ? await ComposeDraftMedia.persist(
                draft.cidNumber,
                draft.draftId,
                item,
              )
            : item,
      );
    }
    final normalized = draft.copyWith(media: normalizedMedia);
    final prepared = _toEntity(normalized);
    final cleanupIds = <Id>[];
    await SocialIsar.instance.writeTxn((isar) async {
      final publishing = await isar
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(draft.cidNumber, draft.draftId);
      if (publishing != null) {
        throw const SquareComposeDraftStoreException('该草稿正在恢复发布结果，不能覆盖内容');
      }
      for (final item in normalizedMedia) {
        final stored = await isar
            .collection<social_store.Media>()
            .getByCidNumberBodyHash(draft.cidNumber, item.bodyHash!);
        if (stored == null ||
            stored.byteSize != item.byteSize ||
            stored.mediaKind != item.mediaKind.workerValue ||
            stored.contentType != item.contentType) {
          throw const SquareMediaStoreException('草稿媒体声明与数据库不一致');
        }
      }
      await SquareMediaStore.replaceReferencesInTransaction(
        isar,
        cidNumber: draft.cidNumber,
        contentKind: 'draft',
        contentId: draft.draftId,
        references: [
          for (var i = 0; i < normalizedMedia.length; i++)
            SquareMediaReference(
              cidNumber: draft.cidNumber,
              bodyHash: normalizedMedia[i].bodyHash!,
              contentKind: 'draft',
              contentId: draft.draftId,
              mediaIndex: i,
              mediaRole: 'main',
            ),
        ],
      );
      final existing = await isar
          .collection<social_store.Draft>()
          .getByCidNumberDraftId(prepared.cidNumber, prepared.draftId);
      if (existing != null) {
        if (existing.chainId != prepared.chainId ||
            existing.genesisHash != prepared.genesisHash) {
          throw const SquareComposeDraftStoreException('旧草稿归属无法确认，已保留原件');
        }
        prepared.rowId = existing.rowId;
      }
      await isar.collection<social_store.Draft>().putByCidNumberDraftId(
        prepared,
      );

      // 重新保存同一 draft_id 即声明它仍是有效草稿，撤销尚未执行的旧清理事实。 / Saving the same draft_id again declares that it is still an effective draft and cancels the previously unexecuted old cleanup facts.
      final staleCleanup = await isar
          .collection<social_store.Cleanup>()
          .getByCidNumberDraftId(draft.cidNumber, draft.draftId);
      if (staleCleanup != null) {
        await isar.collection<social_store.Cleanup>().delete(
          staleCleanup.rowId,
        );
      }

      if (importingFiles) {
        final cleanup = _newCleanup(
          cidNumber: draft.cidNumber,
          draftId: draft.draftId,
          createdAt: draft.updatedAt,
        );
        cleanupIds.add(
          await isar.collection<social_store.Cleanup>().putByCidNumberDraftId(
            cleanup,
          ),
        );
      }
    });
    await _runCleanupIds(cleanupIds);
  }

  /// 当前草稿只从本地内容库生成临时处理文件，读取不回填或改写草稿记录。 / The current draft only generates temporary processing files from the local content library, reading and not editing or updating the draft records.
  Future<SquareComposeDraft> restore(SquareComposeDraft draft) async {
    _validateIdentity(cidNumber: draft.cidNumber, draftId: draft.draftId);
    if (draft.media.any((item) => item.bodyHash == null)) {
      throw const FormatException('草稿媒体缺少本地内容索引');
    }
    final media = <SquareLocalMediaDraft>[];
    for (final item in draft.media) {
      media.add(
        await ComposeDraftMedia.persist(draft.cidNumber, draft.draftId, item),
      );
    }
    return draft.copyWith(media: media);
  }

  @override
  Future<List<SquareComposeDraft>> list(String cidNumber) async {
    _validateIdentity(cidNumber: cidNumber);
    final entities = await SocialIsar.instance.read((isar) async {
      final rows = await isar
          .collection<social_store.Draft>()
          .filter()
          .cidNumberEqualTo(cidNumber)
          .findAll();
      return rows.map(_copyEntity).toList(growable: false);
    });

    final drafts = entities.map(_fromEntity).toList(growable: false);
    drafts.sort((left, right) {
      final byTime = right.updatedAt.compareTo(left.updatedAt);
      if (byTime != 0) return byTime;
      return right.draftId.compareTo(left.draftId);
    });
    return drafts;
  }

  @override
  Future<void> delete(String cidNumber, String draftId) async {
    _validateIdentity(cidNumber: cidNumber, draftId: draftId);
    late Id cleanupId;
    final createdAt = DateTime.now().millisecondsSinceEpoch;
    await SocialIsar.instance.writeTxn((isar) async {
      final publishing = await isar
          .collection<social_store.Publish>()
          .getByCidNumberDraftId(cidNumber, draftId);
      if (publishing != null) throw StateError('请先恢复该草稿的发布结果');
      await SquareMediaStore.removeContentInTransaction(
        isar,
        cidNumber: cidNumber,
        contentKind: 'draft',
        contentId: draftId,
      );
      final entity = await isar
          .collection<social_store.Draft>()
          .getByCidNumberDraftId(cidNumber, draftId);
      if (entity != null) {
        await isar.collection<social_store.Draft>().delete(entity.rowId);
      }
      cleanupId = await isar
          .collection<social_store.Cleanup>()
          .putByCidNumberDraftId(
            _newCleanup(
              cidNumber: cidNumber,
              draftId: draftId,
              createdAt: createdAt,
            ),
          );
    });
    await _runCleanupIds([cleanupId]);
  }

  /// 重试此前由明确删除动作留下的文件清理事实。 / Re-examine the facts of file cleanup left by the previous clear deletion action.
  ///
  /// 本方法不会由 [list] 或普通启动隐式调用；调用方应在用户明确重试或同一删除流程中 / This method will not be implicitly called by [list] or ordinary startup; the caller should retry explicitly by the user or within the same deletion process.
  /// 调用。全部计划都会尝试，最后聚合报告失败项。 / Call. All planned tasks will be attempted, and the failed items in the final aggregation report will be reported.
  @override
  Future<void> retryPendingFileCleanup({String? cidNumber}) async {
    if (cidNumber != null) _validateIdentity(cidNumber: cidNumber);
    final rowIds = await SocialIsar.instance.read((isar) async {
      final rows = cidNumber == null
          ? await isar.collection<social_store.Cleanup>().where().findAll()
          : await isar
                .collection<social_store.Cleanup>()
                .filter()
                .cidNumberEqualTo(cidNumber)
                .findAll();
      return rows.map((row) => row.rowId).toList(growable: false);
    });
    await _runCleanupIds(rowIds);
  }

  Future<void> _runCleanupIds(List<Id> rowIds) async {
    final failures = <String>[];
    for (final rowId in rowIds) {
      final plan = await SocialIsar.instance.read((isar) async {
        final row = await isar.collection<social_store.Cleanup>().get(rowId);
        return row == null ? null : _copyCleanup(row);
      });
      if (plan == null) continue;
      if (plan.cleanupKind != _draftDirectoryCleanup) {
        failures.add('$rowId：未知清理类型 ${plan.cleanupKind}');
        continue;
      }

      try {
        await ComposeDraftMedia.deleteDir(plan.cidNumber, plan.draftId);
        await SocialIsar.instance.writeTxn((isar) async {
          final current = await isar.collection<social_store.Cleanup>().get(
            rowId,
          );
          if (current != null && current.rowId == plan.rowId) {
            await isar.collection<social_store.Cleanup>().delete(current.rowId);
          }
        });
      } catch (error) {
        failures.add('$rowId：$error');
        await SocialIsar.instance.writeTxn((isar) async {
          final current = await isar.collection<social_store.Cleanup>().get(
            rowId,
          );
          if (current == null || current.rowId != plan.rowId) return;
          current
            ..tryCount += 1
            ..lastError = error.toString();
          await isar.collection<social_store.Cleanup>().putByCidNumberDraftId(
            current,
          );
        });
      }
    }
    if (failures.isNotEmpty) {
      throw SquareComposeDraftStoreException(
        '草稿事实已更新，但媒体清理尚未全部完成：${failures.join('；')}',
      );
    }
  }

  static social_store.Draft _toEntity(SquareComposeDraft draft) {
    _validateIdentity(cidNumber: draft.cidNumber, draftId: draft.draftId);
    if (draft.updatedAt <= 0) {
      throw const SquareComposeDraftStoreException('草稿时间不合法');
    }
    final json = draft.toJson();
    return social_store.Draft()
      ..cidNumber = draft.cidNumber
      ..chainId = draft.owner?.chainId
      ..genesisHash = draft.owner?.genesisHash
      ..draftId = draft.draftId
      ..postType = draft.postType.workerValue
      ..postVisibility = draft.postVisibility.name
      ..title = draft.title
      ..text = draft.text
      ..mediaData = jsonEncode(json['media'])
      ..sectionData = json['content_sections'] == null
          ? null
          : jsonEncode(json['content_sections'])
      ..updatedAt = draft.updatedAt;
  }

  static void _validateIdentity({required String cidNumber, String? draftId}) {
    final invalidCid =
        cidNumber.trim().isEmpty ||
        cidNumber.trim() != cidNumber ||
        utf8.encode(cidNumber).length > 32 ||
        cidNumber == '.' ||
        cidNumber == '..';
    final invalidDraft =
        draftId != null &&
        (draftId.trim().isEmpty ||
            draftId.trim() != draftId ||
            draftId == '.' ||
            draftId == '..');
    if (invalidCid || invalidDraft) {
      throw const SquareComposeDraftStoreException('草稿主键不合法');
    }
  }

  static SquareComposeDraft _fromEntity(social_store.Draft entity) {
    try {
      final media = jsonDecode(entity.mediaData);
      final sections = entity.sectionData == null
          ? null
          : jsonDecode(entity.sectionData!);
      if (media is! List || (sections != null && sections is! List)) {
        throw const FormatException('草稿嵌套字段不是目标结构');
      }
      return SquareComposeDraft.fromJson(<String, dynamic>{
        'draft_id': entity.draftId,
        'cid_number': entity.cidNumber,
        if (entity.chainId != null || entity.genesisHash != null)
          'owner': {
            'cid_number': entity.cidNumber,
            'chain_id': entity.chainId,
            'genesis_hash': entity.genesisHash,
          },
        'post_type': entity.postType,
        'post_visibility': entity.postVisibility,
        if (entity.title != null) 'title': entity.title,
        'text': entity.text,
        'media': media,
        'content_sections': ?sections,
        'updated_at': entity.updatedAt,
      });
    } on Object catch (error) {
      throw SquareComposeDraftStoreException(
        '草稿 ${entity.draftId} 数据损坏，已原样保留：$error',
      );
    }
  }

  static social_store.Draft _copyEntity(social_store.Draft source) =>
      social_store.Draft()
        ..rowId = source.rowId
        ..cidNumber = source.cidNumber
        ..chainId = source.chainId
        ..genesisHash = source.genesisHash
        ..draftId = source.draftId
        ..postType = source.postType
        ..postVisibility = source.postVisibility
        ..title = source.title
        ..text = source.text
        ..mediaData = source.mediaData
        ..sectionData = source.sectionData
        ..updatedAt = source.updatedAt;

  static social_store.Cleanup _newCleanup({
    required String cidNumber,
    required String draftId,
    required int createdAt,
  }) => social_store.Cleanup()
    ..cidNumber = cidNumber
    ..draftId = draftId
    ..cleanupKind = _draftDirectoryCleanup
    ..createdAt = createdAt
    ..tryCount = 0;

  static social_store.Cleanup _copyCleanup(social_store.Cleanup source) =>
      social_store.Cleanup()
        ..rowId = source.rowId
        ..cidNumber = source.cidNumber
        ..draftId = source.draftId
        ..cleanupKind = source.cleanupKind
        ..createdAt = source.createdAt
        ..tryCount = source.tryCount
        ..lastError = source.lastError;
}

// 展示草稿箱并保留原打开、删除及清理交互。 / Show the draft box and retain the original open, delete and clean interaction.

// 按更新时间展示本人草稿，支持恢复、滑动删除和清理重试。 / Display your own draft based on the update time, supporting recovery, sliding delete and cleanup retry.

/// 草稿箱：全类型缩略卡，新→旧；右滑删除；点击返回该草稿供发布页恢复。 / Draft: All type thumbnail cards, new→old; swipe right to delete; click to return to the draft for restoration on the publishing page.
class DraftsPage extends StatefulWidget {
  const DraftsPage({
    super.key,
    required this.cidNumber,
    required this.postType,
    this.owner,
    this.store,
  });

  final String cidNumber;
  final ServiceUserIdentity? owner;
  final SquarePostType postType;
  final SquareComposeDraftRepository? store;

  @override
  State<DraftsPage> createState() => _DraftsPageState();
}

class _DraftsPageState extends State<DraftsPage> {
  late SquareComposeDraftRepository _store;
  int _generation = 0;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _snack;
  late Future<List<SquareComposeDraft>> _future;

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? SquareComposeDraftStore.instance;
    _future = _loadDrafts();
  }

  @override
  void didUpdateWidget(covariant DraftsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cidNumber != widget.cidNumber ||
        oldWidget.postType != widget.postType ||
        oldWidget.store != widget.store) {
      _generation++;
      _snack?.close();
      _snack = null;
      _store = widget.store ?? SquareComposeDraftStore.instance;
      _future = _loadDrafts();
    }
  }

  Future<List<SquareComposeDraft>> _loadDrafts() {
    final cid = widget.cidNumber, type = widget.postType, store = _store;
    return store
        .list(cid)
        .then(
          (drafts) => drafts
              .where(
                (draft) =>
                    draft.cidNumber == cid &&
                    draft.postType == type &&
                    draft.owner == widget.owner,
              )
              .toList(growable: false),
        );
  }

  bool _current(int generation) => mounted && generation == _generation;
  void _reloadAfterDelete(int generation) {
    if (_current(generation)) {
      setState(() {
        _future = _loadDrafts();
      });
    }
  }

  void _message(
    String Function(BuildContext) message, {
    SnackBarAction? action,
  }) {
    _snack?.close();
    final handle = ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message(context)), action: action));
    _snack = handle;
    unawaited(
      handle.closed.then((_) {
        if (identical(_snack, handle)) _snack = null;
      }),
    );
  }

  Future<bool?> _confirmDelete(SquareComposeDraft draft) async {
    final generation = _generation, store = _store, cid = widget.cidNumber;
    if (draft.cidNumber != cid || draft.postType != widget.postType) {
      return false;
    }
    try {
      await store.delete(cid, draft.draftId);
      if (!_current(generation)) return false;
      _reloadAfterDelete(generation);
      return true;
    } on SquareComposeDraftStoreException {
      if (!_current(generation)) return false;
      _reloadAfterDelete(generation);
      _message(
        (context) => Language.of(context).uiDraftDeletedButLocal,
        action: SnackBarAction(
          label: '重试清理',
          onPressed: () => _retryFileCleanup(generation, store, cid),
        ),
      );
      return true;
    } on Object {
      if (_current(generation)) {
        _message((context) => Language.of(context).uiDraftDeletionFailedPlease);
      }
      return false;
    }
  }

  void _retryFileCleanup(
    int generation,
    SquareComposeDraftRepository store,
    String cid,
  ) {
    if (!_current(generation)) return;
    store
        .retryPendingFileCleanup(cidNumber: cid)
        .then<void>(
          (_) {
            if (_current(generation)) {
              _message(
                (context) => Language.of(context).uiLocalMediaCleanupCompleted,
              );
            }
          },
          onError: (Object _) {
            if (_current(generation)) {
              _message((context) => Language.of(context).uiTheLocalMediaHas);
            }
          },
        );
  }

  @override
  void dispose() {
    _generation++;
    _snack?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).uiDraftBox),
        centerTitle: true,
      ),
      body: FutureBuilder<List<SquareComposeDraft>>(
        key: ValueKey(_generation),
        future: _future,
        builder: (context, snapshot) {
          final loading = snapshot.connectionState != ConnectionState.done;
          final drafts = snapshot.data ?? const <SquareComposeDraft>[];
          final Widget content;
          if (loading && drafts.isEmpty) {
            content = Center(
              child: Text(
                Language.of(context).uiReadingLocalDraft,
                style: TextStyle(color: AppTheme.textTertiary),
              ),
            );
          } else if (snapshot.hasError) {
            content = Center(
              child: Text(
                Language.of(context).uiDraftReadingFailedPlease,
                style: TextStyle(color: AppTheme.textTertiary),
              ),
            );
          } else if (drafts.isEmpty) {
            content = Center(
              child: Text(
                Language.of(context).uiNoDraftYet,
                style: TextStyle(color: AppTheme.textTertiary),
              ),
            );
          } else {
            content = ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              itemCount: drafts.length,
              separatorBuilder: (_, _) =>
                  SizedBox(height: AppLayout.scaled(context, 10)),
              itemBuilder: (context, index) {
                final draft = drafts[index];
                return Dismissible(
                  key: ValueKey((widget.cidNumber, draft.draftId)),
                  direction: DismissDirection.endToStart,
                  background: Container(
                    alignment: Alignment.centerRight,
                    padding: EdgeInsets.only(
                      right: AppLayout.scaled(context, 20),
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.danger,
                      borderRadius: BorderRadius.circular(
                        AppLayout.scaledValue(12),
                      ),
                    ),
                    child: const Icon(
                      Icons.delete_outline,
                      color: Colors.white,
                    ),
                  ),
                  confirmDismiss: (_) => _confirmDelete(draft),
                  child: _DraftCard(
                    draft: draft,
                    onTap: () {
                      if (draft.cidNumber == widget.cidNumber &&
                          draft.postType == widget.postType) {
                        Navigator.of(context).pop(draft);
                      }
                    },
                  ),
                );
              },
            );
          }
          // 草稿是本地内容，页面结构立即显示；磁盘读取只占顶部细进度，不替换整页。 / The draft is local content, the page structure is displayed immediately; disk reading only occupies the top progress bar, and does not replace the entire page.
          return Stack(
            children: [
              Positioned.fill(child: content),
              if (loading)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(
                    key: const ValueKey('drafts-load-progress'),
                    minHeight: AppLayout.scaled(context, 2),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({required this.draft, required this.onTap});

  final SquareComposeDraft draft;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: Container(
        padding: EdgeInsets.all(AppLayout.scaled(context, 10)),
        decoration: BoxDecoration(
          color: AppTheme.surfaceCard,
          border: Border.all(color: AppTheme.border),
          borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
        ),
        child: Row(
          children: [
            _Thumb(draft: draft),
            SizedBox(width: AppLayout.scaled(context, 10)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _TypeChip(label: draft.typeLabel),
                      const Spacer(),
                      Text(
                        _relativeTime(draft.updatedAt),
                        style: TextStyle(
                          color: AppTheme.textTertiary,
                          fontSize: AppLayout.scaled(context, 11),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: AppLayout.scaled(context, 4)),
                  Text(
                    draft.summary.isEmpty
                        ? Language.of(context).noText
                        : draft.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: AppLayout.scaled(context, 13),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _relativeTime(int millis) {
    final diff = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(millis),
    );
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    return '${diff.inDays} 天前';
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.draft});

  final SquareComposeDraft draft;

  @override
  Widget build(BuildContext context) {
    final media = draft.media.isNotEmpty ? draft.media.first : null;
    final isVideo = media?.mediaKind == SquareMediaKind.video;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(8)),
      child: SizedBox(
        width: AppLayout.scaled(context, 48),
        height: AppLayout.scaled(context, 48),
        child: (media != null && !isVideo && File(media.path).existsSync())
            ? Image.file(File(media.path), fit: BoxFit.cover)
            : ColoredBox(
                color: AppTheme.surfaceElevated,
                child: Icon(
                  isVideo
                      ? Icons.play_circle_fill_rounded
                      : draft.isArticle
                      ? Icons.article_outlined
                      : Icons.image_outlined,
                  color: AppTheme.textTertiary,
                ),
              ),
      ),
    );
  }
}

class _TypeChip extends StatelessWidget {
  const _TypeChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    const color = AppTheme.primary;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 7),
        vertical: 1,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(0x1F),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(20)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: AppLayout.scaled(context, 10),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
