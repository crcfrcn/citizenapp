// 广场业务请求、协议解析和媒体上传。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:citizen_membership/membership.dart'
    show SquarePreflightException;
import 'package:citizen_system/http.dart' show CitizenServeApiConfig;
import 'package:citizen_system/session.dart';
import 'package:citizen_user/user.dart'
    show
        CitizenProfileCache,
        SquareApiClient,
        requireResponseString,
        requireExactResponseString,
        responseInt,
        optionalResponseInt;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'store.dart';

/// 主文件及预览各自对应一个服务端签发的上传目标。
class SquarePreparedMediaUpload {
  const SquarePreparedMediaUpload({
    required this.mediaIndex,
    required this.objectRole,
    required this.objectKey,
    required this.url,
    required this.httpMethod,
    required this.headers,
    required this.expiresAt,
  });
  final int mediaIndex;
  final String objectRole;
  final String objectKey;
  final String url;
  final String httpMethod;
  final Map<String, String> headers;
  final int expiresAt;
}

/// 公民业务 HTTPS 服务地址，拒绝明文或降级连接。 / Citizen business HTTPS service address, rejects plaintext or downgrade connection.
// 保留既有业务接口；MLS改造只替换普通认证，不删除广场业务能力。 / Retain the existing business interface; MLS transformation only replaces ordinary authentication and does not delete the business capabilities of the square.
abstract class SquareFeedSource {
  Future<SquareFeedPage> fetchFeed({
    required SquareFeedKind feedKind,
    String? cursor,
    int limit,
    SquareSession? session,
  });
}

abstract class SquarePublicationConfirmer {
  /// 仅查询已发布事实；未知结果必须保留本机恢复记录，不得重新发交易。 / Only query the published facts; unknown results must keep the local recovery record, and the transaction must not be reissued.
  Future<({SquarePost post, String blockHash, String txHash})>
  readPublishedProof({required SquareSession session, required String postId});
  Future<SquarePost> confirmPublishedPost({
    required SquareSession session,
    required String postId,
    required String blockHash,
    required String txHash,
    String? signerAccountId,
  });

  /// 删除没有形成 finalized 发布事实的当前 CID 上传；服务端必须再次查链后决定。 / Delete the current CID upload that has not formed the finalized release fact; the server must check the chain again and make a decision.
  Future<void> abortUpload({
    required SquareSession session,
    required String uploadId,
  });
}

abstract class SquarePostDeletionService {
  Future<void> deletePost({
    required SquareSession session,
    required String postId,
  });
}

// 钱包敏感动作保持既有签名器合同与流程，普通请求认证不使用该入口。 / Wallet sensitive actions maintain the existing signer contract and process, and ordinary request authentication does not use this entrance.

class SquareContentClient extends SquareApiClient
    implements
        SquareFeedSource,
        SquarePublicationConfirmer,
        SquarePostDeletionService {
  SquareContentClient({super.baseUrl, super.httpClient});

  static const int _r2UploadAttempts = 3;

  Future<List<SquarePreparedMediaUpload>> beginUpload({
    required SquareSession session,
    required String postId,
    required String txHash,
    required Uint8List manifest,
    required SquarePostVisibility postVisibility,
  }) async {
    final request =
        http.Request(
            'PUT',
            serviceUri(
              '/8964/uploads/${Uri.encodeComponent(postId)}/manifest?tx_hash=$txHash&post_visibility=${postVisibility.name}',
            ),
          )
          ..followRedirects = false
          ..headers['content-type'] = 'application/json'
          ..bodyBytes = manifest;
    final result = decodeServiceResponse(
      await protectedJsonRequest(request, session),
    );
    final targets = result['uploads'];
    if (targets is! List || targets.length > 220) {
      throw const SquareApiException('上传授权不完整');
    }
    return [
      for (final target in targets)
        _parsePreparedMedia(target as Map<String, dynamic>),
    ];
  }

  Future<SquarePreparedMediaUpload?> refreshUpload({
    required SquareSession session,
    required String postId,
    required SquarePreparedMediaUpload target,
  }) async {
    final result = await postProtectedJson('/8964/uploads', {
      'post_id': postId,
      'media_index': target.mediaIndex,
      'preview': target.objectRole != 'source',
    }, session: session);
    final value = result['upload'];
    if (value == null) return null;
    final next = _parsePreparedMedia(value as Map<String, dynamic>);
    if (next.objectKey != target.objectKey ||
        next.mediaIndex != target.mediaIndex ||
        next.objectRole != target.objectRole) {
      throw const SquareApiException('补传目标与原对象不一致');
    }
    return next;
  }

  /// 主文件与预览共用同一有界上传/重试实现；长度来自已经持有的本地声明。 / The main file and the preview share the same bounded upload/retry implementation; the length comes from the local declaration already held.
  Future<void> uploadMedia({
    required SquareSession session,
    required SquarePreparedMediaUpload upload,
    required Stream<List<int>> Function() body,
    required int byteSize,
  }) async {
    final uri = Uri.tryParse(upload.url);
    if (upload.httpMethod != 'PUT' ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        upload.expiresAt <= DateTime.now().millisecondsSinceEpoch ||
        (upload.headers.containsKey('content-length') &&
            upload.headers['content-length'] != '$byteSize')) {
      throw const SquareApiException('媒体上传目标无效');
    }
    await _retryR2Upload<void>(
      () => _uploadFileToR2(
        session: session,
        uploadUrl: upload.url,
        body: body,
        contentLength: byteSize,
        headers: upload.headers,
      ),
    );
  }

  Future<bool> completeUpload({
    required SquareSession session,
    required String postId,
  }) async {
    final response = await protectedJsonRequest(
      http.Request(
        'POST',
        serviceUri('/8964/uploads/${Uri.encodeComponent(postId)}/complete'),
      )..followRedirects = false,
      session,
    );
    final state = decodeServiceResponse(response)['state'];
    if (state != 'complete' && state != 'pending') {
      throw const SquareApiException('上传完成响应无效');
    }
    return state == 'complete';
  }

  @override
  Future<SquarePost> confirmPublishedPost({
    required SquareSession session,
    required String postId,
    required String blockHash,
    required String txHash,
    String? signerAccountId,
  }) async {
    final data = await postProtectedJson('/8964/posts/confirm', {
      'post_id': postId,
      'block_hash': blockHash,
      'tx_hash': txHash,
      if (signerAccountId != null && signerAccountId != session.accountId)
        'signer_account_id': signerAccountId,
    }, session: session);
    if (data['state'] == 'failed') {
      throw const SquareApiException(
        '发布交易最终失败，服务端正在清理本次上传',
        errorCode: 'post_chain_failed',
      );
    }
    final post = _publishedProof(
      data,
      postId,
      session,
      txHash: txHash,
      blockHash: blockHash,
    ).post;
    CitizenProfileCache.invalidateReads(session.cidNumber);
    return post;
  }

  @override
  Future<void> abortUpload({
    required SquareSession session,
    required String uploadId,
  }) async {
    await deleteProtectedJson(
      '/8964/uploads/${Uri.encodeComponent(uploadId)}',
      session: session,
    );
  }

  /// 拉取本人已发布内容的规范 manifest 原始字节。 / Pull the original byte of the specification manifest of the content I have published.
  ///
  /// 请求沿用 [getProtectedJson] 的 Bearer + MLS设备证明；响应逐字段严格解析，任何一项 / Request to use the Bearer + MLS device certificate of [getProtectedJson]; respond to strict field-by-field analysis, any item
  /// 缺失、类型漂移或 CID 越界都会拒绝整页，不把部分结果交给本地仓库。 / Missing, type drift or CID cross-border will reject the whole page and do not hand over some results to the local repository.
  Future<SquareLocalPostPage> fetchSelfPublishedPostCopies({
    required SquareSession session,
    String? cursor,
    int limit = 5,
  }) async {
    if (limit < 1 || limit > 5) {
      throw const SquareApiException('本人副本回灌 limit 必须为 1..5');
    }
    final params = <String, String>{'limit': '$limit'};
    if (cursor != null) {
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(cursor)) {
        throw const SquareApiException('本人副本回灌 cursor 不合法');
      }
      params['cursor'] = cursor;
    }
    final query = params.entries
        .map((entry) => '${entry.key}=${Uri.encodeQueryComponent(entry.value)}')
        .join('&');
    final data = await getProtectedJson(
      '/8964/posts/self?$query',
      session: session,
    );
    final rawItems = data['items'];
    if (data['is_ok'] != true || rawItems is! List || rawItems.length > limit) {
      throw const SquareApiException('本人帖子分页无效');
    }
    final items = <SquareLocalPost>[];
    for (final post in rawItems) {
      if (post is! Map<String, dynamic> ||
          post['cid_number'] != session.cidNumber) {
        throw const SquareApiException('本人帖子归属不一致');
      }
      final postId = requireExactResponseString(post, 'post_id');
      final request = http.Request(
        'GET',
        serviceUri('/8964/posts/${Uri.encodeComponent(postId)}/manifest'),
      )..followRedirects = false;
      final response = await sendProtected(request, session);
      if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw SquareApiException('原始正文读取失败', statusCode: response.statusCode);
      }
      final manifest = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 20),
      )) {
        if (manifest.length + chunk.length > 256 * 1024) {
          throw const SquareApiException('原始正文大小超限');
        }
        manifest.add(chunk);
      }
      items.add(
        SquarePostStore.validate(
          SquareLocalPost(
            postId: postId,
            cidNumber: session.cidNumber,
            accountId: requireExactResponseString(post, 'account_id'),
            postCategory: requireExactResponseString(post, 'post_category'),
            postType: requireExactResponseString(post, 'post_type'),
            postVisibility: SquarePostVisibility.parse(
              post['post_visibility'],
            ).name,
            manifestBytes: manifest.takeBytes(),
            contentHash: requireExactResponseString(post, 'content_hash'),
            receiptId: requireExactResponseString(post, 'receipt_id'),
            chainBlock: optionalResponseInt(post['chain_block']),
            publishedAt: responseInt(post['published_at']),
            postState: requireExactResponseString(post, 'post_state'),
          ),
        ),
      );
    }
    final rawNextCursor = data['next_cursor'];
    if (rawNextCursor != null &&
        (rawNextCursor is! String ||
            !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(rawNextCursor))) {
      throw const SquareApiException('本人副本回灌 next_cursor 不合法');
    }
    return SquareLocalPostPage(
      items: List<SquareLocalPost>.unmodifiable(items),
      nextCursor: rawNextCursor as String?,
    );
  }

  @override
  Future<void> deletePost({
    required SquareSession session,
    required String postId,
  }) async {
    await deleteProtectedJson(
      '/8964/posts/${Uri.encodeComponent(postId)}',
      session: session,
    );
    CitizenProfileCache.invalidateReads(session.cidNumber);
  }

  Future<SquarePost> fetchPostDetail({
    required SquareSession session,
    SquarePost? summary,
    String? postId,
  }) async {
    final target = postId ?? summary?.postId;
    if (target == null ||
        (postId != null && summary != null && postId != summary.postId)) {
      throw const SquareApiException('内容ID不一致');
    }
    final data = await getProtectedJson(
      '/8964/posts/${Uri.encodeComponent(target)}',
      session: session,
    );
    final post = data['post'];
    final manifest = data['manifest'];
    if (post is! Map<String, dynamic> ||
        post['post_id'] != target ||
        manifest is! Map<String, dynamic>) {
      throw const SquareApiException('内容详情响应不完整，请重试');
    }
    return _parsePost(
      this,
      post,
      manifest: manifest,
      fallbackAuthor: summary?.author,
    );
  }

  /// 显式恢复读取服务器已确认的发布证明，不签名、不重新提交交易。 / The explicit recovery of reading the release certificate confirmed by the server does not sign or resubmit the transaction.
  @override
  Future<({SquarePost post, String blockHash, String txHash})>
  readPublishedProof({
    required SquareSession session,
    required String postId,
  }) async {
    final data = await getProtectedJson(
      '/8964/posts/${Uri.encodeComponent(postId)}',
      session: session,
    );
    return _publishedProof(data, postId, session);
  }

  ({SquarePost post, String blockHash, String txHash}) _publishedProof(
    Map<String, dynamic> data,
    String postId,
    SquareSession session, {
    String? txHash,
    String? blockHash,
  }) {
    final raw = data['post'];
    if (raw is! Map<String, dynamic> ||
        raw['post_id'] != postId ||
        raw['cid_number'] != session.cidNumber ||
        raw['post_state'] != 'published') {
      throw const SquareApiException('发布证明归属或状态不一致');
    }
    final block = raw['block_hash'];
    final tx = raw['tx_hash'];
    if (block is! String ||
        tx is! String ||
        (blockHash != null && blockHash != block) ||
        (txHash != null && txHash != tx) ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(block) ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(tx)) {
      throw const SquareApiException('发布证明缺少区块或交易哈希');
    }
    final manifest = data['manifest'];
    if (manifest is! Map<String, dynamic>) {
      throw const SquareApiException('发布证明缺少清单');
    }
    return (
      post: _parsePost(this, raw, manifest: manifest),
      blockHash: block,
      txHash: tx,
    );
  }

  /// 正文已由原始manifest验真；详情只提供下载位置，媒体声明仍必须逐项匹配manifest。 / The text has been verified by the original manifest; the details only provide the download location, and the media statement must still match the manifest item by item.
  Future<List<Map<String, dynamic>>> fetchPostMedia({
    required SquareSession session,
    required SquareLocalPost post,
  }) async {
    final data = await getProtectedJson(
      '/8964/posts/${Uri.encodeComponent(post.postId)}',
      session: session,
    );
    final raw = data['post'];
    if (raw is! Map<String, dynamic> ||
        raw['post_id'] != post.postId ||
        raw['cid_number'] != post.cidNumber ||
        raw['content_hash'] != post.contentHash ||
        raw['media_items'] is! List) {
      throw const SquareApiException('媒体详情与本人发布事实不一致');
    }
    return (raw['media_items'] as List)
        .map((item) {
          if (item is! Map<String, dynamic>) {
            throw const SquareApiException('媒体详情条目损坏');
          }
          return {
            ...item,
            'url': _resolveMediaUrl(this, requireResponseString(item, 'url')),
            'preview_url': _resolveMediaUrl(
              this,
              requireResponseString(item, 'preview_url'),
            ),
          };
        })
        .toList(growable: false);
  }

  /// 帖子媒体只向批准来源交付当前会话，服务端在CID之后核验会员，拒绝重定向。 / The post media only delivers the current session to the approved source, and the server verifies the member after CID and refuses redirection.
  Future<http.StreamedResponse> openPostMedia(
    String url, {
    required SquareSession session,
    String? range,
    int? expectedBytes,
  }) async {
    final uri = Uri.parse(url);
    final request = http.Request('GET', uri)..followRedirects = false;
    if (range != null) request.headers['range'] = range;
    final response = await sendProtected(
      request,
      session,
      expectedBytes: expectedBytes,
    );
    if (response.statusCode != (range == null ? 200 : 206)) {
      await response.stream.listen(null).cancel();
      throw SquareApiException('媒体读取失败', statusCode: response.statusCode);
    }
    return response;
  }

  @override
  Future<SquareFeedPage> fetchFeed({
    required SquareFeedKind feedKind,
    String? cursor,
    int limit = 20,
    SquareSession? session,
  }) async {
    final data = await getProtectedJson(
      '/8964/feed/${feedKind.workerValue}?limit=$limit${cursor == null ? '' : '&cursor=${Uri.encodeQueryComponent(cursor)}'}',
      session: session,
    );
    final posts = data['items'];
    if (posts is! List) {
      throw const SquareApiException('广场 feed 响应缺少内容列表');
    }
    final next = data['next_cursor'];
    if (next != null && (next is! String || next.isEmpty)) {
      throw const SquareApiException('信息流游标无效');
    }
    return SquareFeedPage(
      nextCursor: next as String?,
      posts: posts
          .whereType<Map<String, dynamic>>()
          .map((post) => _parsePost(this, post))
          .toList(growable: false),
    );
  }

  /// 按作者身份主键 cid_number 分页拉帖。[postCategory]/[postType] / Page and pull posts according to the main key of the author's identity cid_number. [ postCategory]/[postType]
  /// 为空表示不过滤；[cursor] 为上一页 nextCursor。 / Empty means no filtering; [cursor] is the nextCursor of the previous page.
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts({
    required String cidNumber,
    SquarePostCategory? postCategory,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) => readAuthorPosts(
    this,
    cidNumber: cidNumber,
    postCategory: postCategory,
    postType: postType,
    limit: limit,
    cursor: cursor,
    session: session,
  );

  /// 主页使用资料 API 持有的客户端发送分页请求并解析媒体地址。
  static Future<({List<SquarePost> posts, String? nextCursor})> readAuthorPosts(
    SquareApiClient client, {
    required String cidNumber,
    SquarePostCategory? postCategory,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async {
    final params = <String, String>{'cid_number': cidNumber, 'limit': '$limit'};
    if (postCategory != null) {
      params['post_category'] = postCategory.workerValue;
    }
    if (postType != null) {
      params['post_type'] = postType.workerValue;
    }
    if (cursor != null) {
      params['cursor'] = cursor;
    }
    final query = params.entries
        .map((entry) => '${entry.key}=${Uri.encodeQueryComponent(entry.value)}')
        .join('&');
    final data = await client.requestAuthenticatedJson(
      '/8964/posts?$query',
      session,
    );
    final posts = data['items'];
    if (posts is! List) {
      throw const SquareApiException('用户主页响应缺少内容列表');
    }
    return (
      posts: posts
          .whereType<Map<String, dynamic>>()
          .map((post) => _parsePost(client, post))
          .toList(growable: false),
      nextCursor: data['next_cursor'] as String?,
    );
  }

  Future<Map<String, dynamic>> fetchComments({
    required SquareSession session,
    required String postId,
    String? cursor,
    String? target,
    String? mode,
    String? thread,
    int? through,
  }) {
    final params = <String, String>{
      'limit': '20',
      'cursor': ?cursor,
      'target': ?target,
      'mode': ?mode,
      'thread': ?thread,
      if (through != null) 'through': '$through',
    };
    return getProtectedJson(
      '/8964/posts/${Uri.encodeComponent(postId)}/comments?${Uri(queryParameters: params).query}',
      session: session,
    );
  }

  Future<Map<String, dynamic>> fetchPostInteractions({
    required SquareSession session,
    required List<String> postIds,
  }) => postProtectedJson('/8964/posts/interactions', {
    'post_ids': postIds,
  }, session: session);
  Future<Map<String, dynamic>> fetchLikes({
    required SquareSession session,
    required String postId,
    String? cursor,
    int limit = 20,
  }) => getProtectedJson(
    '/8964/posts/${Uri.encodeComponent(postId)}/likes?limit=$limit${cursor == null ? '' : '&cursor=${Uri.encodeQueryComponent(cursor)}'}',
    session: session,
  );
  Future<Map<String, dynamic>> setLike({
    required SquareSession session,
    required String postId,
    required bool liked,
  }) async {
    final path = '/8964/posts/${Uri.encodeComponent(postId)}/like';
    if (liked) return putProtectedJson(path, {}, session: session);
    final response = await protectedJsonRequest(
      http.Request('DELETE', serviceUri(path)),
      session,
    );
    await session.validateCurrent();
    return decodeServiceResponse(response);
  }

  Future<Map<String, dynamic>> createComment({
    required SquareSession session,
    required String postId,
    required String opId,
    required String replyText,
    String? replyTo,
  }) => postProtectedJson(
    '/8964/posts/${Uri.encodeComponent(postId)}/comments',
    {'op_id': opId, 'reply_text': replyText, 'reply_to': replyTo},
    session: session,
  );
  Future<void> deleteComment({
    required SquareSession session,
    required String postId,
    required String commentId,
  }) async {
    final uri = serviceUri(
      '/8964/posts/${Uri.encodeComponent(postId)}/comments/${Uri.encodeComponent(commentId)}',
    );
    final response = await protectedJsonRequest(
      http.Request('DELETE', uri),
      session,
    );
    await session.validateCurrent();
    decodeServiceResponse(response);
  }

  SquarePreparedMediaUpload _parsePreparedMedia(Map<String, dynamic> item) {
    final upload = item['upload'];
    if (upload is! Map<String, dynamic> ||
        item['media_index'] is! int ||
        upload['expires_at'] is! int ||
        upload['headers'] is! Map ||
        (upload['headers'] as Map).entries.any(
          (e) => e.key is! String || e.value is! String,
        )) {
      throw const SquareApiException('媒体上传目标签发不完整');
    }
    return SquarePreparedMediaUpload(
      mediaIndex: item['media_index'] as int,
      objectRole: requireResponseString(item, 'object_role'),
      objectKey: requireResponseString(item, 'object_key'),
      url: requireResponseString(upload, 'url'),
      httpMethod: requireResponseString(upload, 'http_method'),
      headers: Map<String, String>.from(upload['headers'] as Map),
      expiresAt: upload['expires_at'] as int,
    );
  }

  static SquarePost _parsePost(
    SquareApiClient client,
    Map<String, dynamic> data, {
    Map<String, dynamic>? manifest,
    SquareAuthor? fallbackAuthor,
  }) {
    if (manifest != null &&
        (manifest['schema'] != SquarePostStore.manifestSchema ||
            manifest['cid_number'] != data['cid_number'] ||
            manifest['post_type'] != data['post_type'] ||
            manifest['text'] is! String)) {
      throw const SquareApiException('内容详情核验失败，请重试');
    }
    final postType = _parsePostType(data['post_type']);
    final rawMediaItems = data['media_items'];
    final mediaItems = rawMediaItems is List
        ? rawMediaItems
              .whereType<Map<String, dynamic>>()
              .map((item) => _parseMediaItem(client, item))
              .toList(growable: false)
        : const <SquareMediaItem>[];
    // 文章首图是发布协议的必填项。Worker 已在 prepare/complete 两次校验，客户端 / The first picture of the article is a required item for the release agreement. Worker has checked twice in prepare/complete, the client
    // 仍需对 Feed/详情响应失败关闭，禁止把损坏数据伪装成“无首图文章”正常展示。 / It is still necessary to turn off the failure of Feed/detail response, and it is forbidden to disguise the damaged data as "article without the first picture" for normal display.
    if (postType == SquarePostType.article &&
        (mediaItems.isEmpty ||
            mediaItems.first.mediaKind != SquareMediaKind.image ||
            mediaItems.first.url.isEmpty)) {
      throw const SquareApiException('文章首图缺失');
    }
    return SquarePost(
      postId: requireResponseString(data, 'post_id'),
      author: SquareAuthor(
        accountId: requireResponseString(data, 'account_id'),
        cidNumber: data['cid_number']?.toString(),
        // 昵称与头像引用来自Worker的user_data作者投影；缺失时 / Nickname and avatar quoted from Worker's user_data author projection; when missing
        // Flutter 优先按作者永久 CID 稳定选择本地默认昵称和照片；纯访客才按账户兜底。 / Flutter selects stable local default nicknames and photos by the author's permanent CID first; only guests fall back to their account.
        displayName:
            (data['display_name']?.toString().trim().isNotEmpty ?? false)
            ? data['display_name'].toString().trim()
            : fallbackAuthor?.displayName,
        avatarKey: (data['avatar_key']?.toString().isNotEmpty ?? false)
            ? data['avatar_key'].toString()
            : fallbackAuthor?.avatarKey,
      ),
      postCategory: _parseCategory(data['post_category']),
      postType: postType,
      postVisibility: SquarePostVisibility.parse(data['post_visibility']),
      title:
          ((manifest == null ? data['post_title'] : manifest['post_title'])
                  ?.toString()
                  .trim()
                  .isNotEmpty ??
              false)
          ? (manifest == null ? data['post_title'] : manifest['post_title'])
                .toString()
                .trim()
          : null,
      contentSections: manifest != null
          ? parseArticleContentSections(manifest['content_sections'])
          : const <ArticleContentSection>[],
      text:
          (manifest == null ? data['post_excerpt'] : manifest['text'])
              ?.toString() ??
          '',
      publishedAt: DateTime.fromMillisecondsSinceEpoch(
        responseInt(data['published_at']),
      ),
      mediaItems: mediaItems,
      contentHash: data['content_hash']?.toString(),
      receiptId: data['receipt_id']?.toString(),
      chainBlock: optionalResponseInt(data['chain_block']),
      // 竞选目标（预留）：Worker 暂未返回，待公民身份上链落地后填充。 / Campaign goal (reserved): Worker has not returned for the time being, and will be filled in after the citizenship is on-chain.
      campaignInstitutionCid: data['campaign_institution_cid']?.toString(),
      campaignPosition: data['campaign_position']?.toString(),
    );
  }

  static SquareMediaItem _parseMediaItem(
    SquareApiClient client,
    Map<String, dynamic> data,
  ) {
    final url = requireResponseString(data, 'url');
    final previewUrl = data['preview_url']?.toString() ?? '';
    return SquareMediaItem(
      mediaKind: data['media_kind'] == 'video'
          ? SquareMediaKind.video
          : SquareMediaKind.image,
      url: _resolveMediaUrl(client, url),
      previewUrl: previewUrl.isEmpty
          ? null
          : _resolveMediaUrl(client, previewUrl),
      byteSize: optionalResponseInt(data['byte_size']),
      // 横竖屏判定所需原始尺寸；Worker feed 已随 media_items 回传。 / The horizontal and vertical screen determines the required original size; the Worker feed has been sent back with media_items.
      pixelWidth: optionalResponseInt(data['pixel_width']),
      pixelHeight: optionalResponseInt(data['pixel_height']),
    );
  }

  static SquarePostType _parsePostType(Object? value) {
    for (final postType in SquarePostType.values) {
      if (value == postType.workerValue) return postType;
    }
    throw const SquareApiException('post_type 不合法');
  }

  Future<void> _uploadFileToR2({
    required SquareSession session,
    required String uploadUrl,
    required Stream<List<int>> Function() body,
    required int contentLength,
    required Map<String, String> headers,
  }) async {
    if (contentLength <= 0) {
      throw const SquareApiException('媒体实际大小与上传授权不一致');
    }
    final uri = Uri.parse(uploadUrl);
    await session.validateCurrent();
    final lease = await SquareApiClient.resourceGate?.reserve(
      origin: baseUri.origin,
      session: session,
      operation: 'square',
    );
    final abort = Completer<void>();
    final request =
        http.AbortableStreamedRequest('PUT', uri, abortTrigger: abort.future)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..contentLength = contentLength;
    try {
      await session.validateCurrent();
      if (!session.isUsable) {
        throw const SquarePreflightException('上传会话已失效', 'session_expired');
      }
      lease?.sent();
      final responseFuture = sendPresignedUpload(request).timeout(
        const Duration(hours: 4),
        onTimeout: () {
          if (!abort.isCompleted) {
            abort.complete();
          }
          throw TimeoutException('媒体上传超时');
        },
      );
      unawaited(
        responseFuture.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
      await request.sink.addStream(
        body().asyncMap((bytes) async {
          await session.validateCurrent();
          return bytes;
        }),
      );
      await request.sink.close();
      final response = await responseFuture;
      lease?.finish(
        headers: response.headers,
        accepted: response.statusCode >= 200 && response.statusCode < 300,
      );
      await session.validateCurrent();
      // 条件写回执可能丢失。原键已有对象时交给 complete 验证原大小和哈希。 / The conditional write receipt may be lost. When the original key already has an object, give it to complete to verify the original size and hash.
      if (response.statusCode != 412 &&
          (response.statusCode < 200 || response.statusCode >= 300)) {
        await response.stream.drain<void>();
        throw SquareApiException('媒体上传失败', statusCode: response.statusCode);
      }
      await response.stream.drain<void>();
    } on Object {
      if (!abort.isCompleted) {
        abort.complete();
      }
      lease?.cancel();
      rethrow;
    }
  }

  Future<T> _retryR2Upload<T>(Future<T> Function() operation) async {
    Object? lastError;
    for (var attempt = 1; attempt <= _r2UploadAttempts; attempt++) {
      try {
        return await operation();
      } catch (error) {
        lastError = error;
        if (attempt == _r2UploadAttempts || !_isRetryableR2Error(error)) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
      }
    }
    throw SquareApiException('R2 上传失败：$lastError');
  }

  bool _isRetryableR2Error(Object error) {
    if (error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException) {
      return true;
    }
    if (error is SquareApiException) {
      final status = error.statusCode;
      return status == 408 ||
          status == 429 ||
          (status != null && status >= 500);
    }
    return false;
  }

  static String _resolveMediaUrl(SquareApiClient client, String value) {
    if (value.isEmpty) return '';
    if (value.startsWith('/square/')) {
      return '${CitizenServeApiConfig.mediaOrigin}$value';
    }
    final uri = Uri.tryParse(value);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      return value;
    }
    return client.resolveProfileMedia(value).url;
  }

  static SquarePostCategory _parseCategory(Object? value) {
    return value == 'campaign'
        ? SquarePostCategory.campaign
        : SquarePostCategory.normal;
  }
}
