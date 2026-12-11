import 'package:citizen_system/session.dart' show ServiceUserIdentity;
import 'package:citizen_system/http.dart' show SquareApiConfig;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/models.dart';
import '../../chat/test/authentication.dart';
import 'package:citizen_square/api.dart' show SquareContentClient, SquarePreparedMediaUpload;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// 归并广场原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the merge square retains various source use cases, assertions and independent lifecycles.

// 验证公民圈、通知、讨论串和点赞使用准确接口及当前会话证明。 / Verify the use of accurate interfaces and current session certificates for citizens' circles, notifications, discussion strings and likes.

void _registerSquareCircleApi() {
  test('公民圈请求专用接口并使用当前身份会话', () async {
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/8964/feed/circle');
        expect(request.url.queryParameters, {'limit': '20'});
        expect(request.headers['authorization'], 'Bearer circle-session');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(
          '{"is_ok":true,"items":[],"next_cursor":null}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.close);
    final posts = await api.fetchFeed(
      feedKind: SquareFeedKind.circle,
      session: const SquareSession(
        deviceId: testMlsDeviceId,
        sessionToken: 'circle-session',
        userIdentity: ServiceUserIdentity(
          cidNumber: testMlsCidNumber,
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),

        accountId: '0x8888888888888888888888888888888888888888888888888888888888888888',
        expiresAt: 1800000000000,
        authenticateRequest: fakeMlsRequestHeaders,
      ),
    );
    expect(posts.posts, isEmpty);
  });
  test('通知分层、讨论串与点赞接口保留当前会话证明及准确请求目标', () async {
    final requests = <http.Request>[];
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        requests.add(request);
        expect(request.headers['authorization'], 'Bearer interaction-session');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(
          '{"is_ok":true,"items":[],"comments":[],"state":{"post_id":"p","like_count":0}}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.close);
    const session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'interaction-session',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId:
          '0x8888888888888888888888888888888888888888888888888888888888888888',
      expiresAt: 1800000000000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    await api.fetchNotifications(
      session: session,
      groupByPost: true,
      through: 10,
      cursor: 'opaque.cursor',
    );
    expect(requests.last.url.queryParameters, {
      'limit': '20',
      'cursor': 'opaque.cursor',
      'group': 'post',
    });
    await api.markNotifyRead(
      session: session,
      scope: 'post',
      postId: 'p',
      through: 10,
    );
    final body = jsonDecode(requests.last.body) as Map;
    expect(body['scope'], 'post');
    expect(body['post_id'], 'p');
    expect(body['through'], 10);
    await api.fetchComments(
      session: session,
      postId: 'p',
      mode: 'thread',
      thread: 'root',
      cursor: 'thread+/=',
    );
    expect(requests.last.url.path, '/api/8964/posts/p/comments');
    expect(requests.last.url.queryParameters['cursor'], 'thread+/=');
    await api.fetchPostInteractions(session: session, postIds: ['p']);
    expect(jsonDecode(requests.last.body), {
      'post_ids': ['p'],
    });
    await api.fetchLikes(session: session, postId: 'p', cursor: 'likes+/=');
    expect(requests.last.url.path, '/api/8964/posts/p/likes');
    await api.setLike(session: session, postId: 'p', liked: true);
    expect(requests.last.method, 'PUT');
    expect(jsonDecode(requests.last.body), {});
    await api.setLike(session: session, postId: 'p', liked: false);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '/api/8964/posts/p/like');
    expect(requests, hasLength(7));
  });
}

// 验证信息流和全文解析、严格媒体合同及单文件上传重试。 / Verify the information flow and full-text analysis, strict media contracts and single file upload and retry.

// 受保护请求统一在本地预检后使用当前会话的设备请求签名器， / The protected request uses the device request signer of the current session after the local pre-check.
// 缺失即抛「设备请求签名器缺失」。测试用固定假签名占位；MockClient 不校验签名头。 / If it is missing, you will throw away "The device request signer is missing". Test uses a fixed fake signature to occupy the place; MockClient does not proofread the signature verification name.
SquareSession _session() => const SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'sqs_test',
  userIdentity: ServiceUserIdentity(
    cidNumber: "CN220-CTZN2-198805200-2026",
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId:
      '0x8888888888888888888888888888888888888888888888888888888888888888',
  expiresAt: 1800000000000,
  authenticateRequest: fakeMlsRequestHeaders,
);

void _registerSquareFeedService() {
  test('SquareContentClient 解析 Worker feed 内容和媒体元数据', () async {
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/8964/feed/recommended');
        expect(request.url.queryParameters['limit'], '20');
        expect(request.headers['authorization'], 'Bearer sqs_test');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(
          '''
          {
            "is_ok": true,
            "feed_kind": "recommended",
            "next_cursor": null,
            "items": [
              {
                "post_id": "sqp_001",
                "account_id": "0x0101010101010101010101010101010101010101010101010101010101010101",
                "cid_number": "CN001-CTZN-000000001-2026",
                "display_name": "林正华",
                "avatar_key": "profile/1111111111111111111111111111111111111111111111111111111111111111/avatar",
                "post_category": "campaign",
                "post_type": "document",
                "post_excerpt": "竞选公文摘要",
                "content_hash": "0x1111",
                "receipt_id": "sqr_001",
                "chain_block": 88,
                "published_at": 1800000000000,
                "post_state": "published",
                "post_visibility": "public",
                "media_items": [
                  {
                    "media_kind": "image",
                    "url": "https://media.crcfrcn.com/square/cid/posts/sqp_001/media/0/source.webp",
                    "preview_url": "https://media.crcfrcn.com/square/cid/posts/sqp_001/media/0/thumbnail.webp",
                    "byte_size": 1024,
                    "pixel_width": 1080,
                    "pixel_height": 1920
                  }
                ]
              }
            ]
          }
          ''',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final posts = await client.fetchFeed(
      feedKind: SquareFeedKind.recommended,
      session: _session(),
    );

    expect(posts.posts, hasLength(1));
    expect(posts.posts.first.postCategory, SquarePostCategory.campaign);
    expect(posts.posts.first.text, '竞选公文摘要');
    expect(posts.posts.first.author.cidNumber, 'CN001-CTZN-000000001-2026');
    // 真数据：作者展示名与头像键随 feed 回传并解析。 / True data: The author's display name and avatar key are returned and parsed with the feed.
    expect(posts.posts.first.author.displayName, '林正华');
    expect(
      posts.posts.first.author.avatarKey,
      'profile/1111111111111111111111111111111111111111111111111111111111111111/avatar',
    );
    expect(posts.posts.first.chainBlock, 88);
    expect(
      posts.posts.first.mediaItems.single.mediaKind,
      SquareMediaKind.image,
    );
    expect(
      posts.posts.first.mediaItems.single.url,
      'https://media.crcfrcn.com/square/cid/posts/sqp_001/media/0/source.webp',
    );
    expect(
      posts.posts.first.mediaItems.single.previewUrl,
      'https://media.crcfrcn.com/square/cid/posts/sqp_001/media/0/thumbnail.webp',
    );
    expect(posts.posts.first.mediaItems.single.byteSize, 1024);
    // 横竖屏所需宽高解析：高>宽 → 竖屏。 / Analysis of the width and height required for horizontal and vertical screens: height > width → vertical screen.
    expect(posts.posts.first.mediaItems.single.isPortrait, isTrue);
  });

  test('SquareContentClient 详情接口读取全文并保留 Feed 作者资料', () async {
    final summary = SquarePost(
      postId: 'sqp_detail',
      author: const SquareAuthor(
        accountId:
            '0x0101010101010101010101010101010101010101010101010101010101010101',
        cidNumber: 'CN001-CTZN-000000001-2026',
        displayName: '林正华',
      ),
      postCategory: SquarePostCategory.normal,
      postType: SquarePostType.article,
      title: '文章标题标题标题',
      text: '列表摘要',
      publishedAt: DateTime.fromMillisecondsSinceEpoch(1800000000000),
    );
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api/8964/posts/sqp_detail');
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'post': {
              'post_id': 'sqp_detail',
              'account_id': summary.author.accountId,
              'cid_number': summary.author.cidNumber,
              'post_category': 'normal',
              'post_type': 'article',
              'content_hash': List<String>.filled(64, '1').join(),
              'receipt_id': 'sqr_detail',
              'chain_block': 88,
              'published_at': 1800000000000,
              'post_state': 'published',
              'post_visibility': 'public',
              'media_items': [
                {
                  'media_kind': 'image',
                  'url': 'https://media.test/cover.jpg',
                  'pixel_width': 1920,
                  'pixel_height': 1080,
                },
              ],
            },
            'manifest': {
              'schema': 'citizenapp.square.post',
              'cid_number': summary.author.cidNumber,
              'post_type': 'article',
              'media_items': <Object>[],
              'post_title': '文章标题标题标题',
              'text': 'R2 规范全文',
              'content_sections': [
                {
                  'text_delta': [
                    {'insert': 'R2 规范全文满足十个字'},
                    {'insert': '\n'},
                  ],
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final detail = await client.fetchPostDetail(
      session: _session(),
      summary: summary,
    );

    expect(detail.text, 'R2 规范全文');
    expect(detail.contentSections, hasLength(1));
    expect(detail.author.displayName, '林正华');
  });

  test('SquareContentClient 拒绝缺少必填首图的文章 Feed', () async {
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'is_ok': true,
            'feed_kind': 'recommended',
            'items': [
              {
                'post_id': 'article_without_cover',
                'account_id':
                    '0x0101010101010101010101010101010101010101010101010101010101010101',
                'post_category': 'normal',
                'post_type': 'article',
                'post_title': '缺少首图的非法文章',
                'excerpt': '这条数据不得作为正常文章进入动态流',
                'published_at': 1800000000000,
                'media_items': <Object>[],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );

    await expectLater(
      client.fetchFeed(
        feedKind: SquareFeedKind.recommended,
        session: _session(),
      ),
      throwsA(
        isA<SquareApiException>().having(
          (error) => error.message,
          'message',
          '文章首图缺失',
        ),
      ),
    );
  });

  test('SquareApiConfig 只允许HTTPS /api根，包括本机', () {
    expect(
      SquareApiConfig.normalizeBaseUrl('https://square.example/api/'),
      'https://square.example/api',
    );
    expect(
      SquareApiConfig.normalizeBaseUrl('https://127.0.0.1:8787/api/'),
      'https://127.0.0.1:8787/api',
    );
    for (final root in [
      'http://square.example/api',
      'http://localhost:8787/api',
      'ws://localhost:8787/api',
      'https://square.example',
      'https://square.example/square',
      'https://square.example/api?other=1',
      'https://square.example/api#other',
      'https://account@square.example/api',
    ]) {
      expect(
        () => SquareApiConfig.normalizeBaseUrl(root),
        throwsFormatException,
      );
    }
  });

  test('原始清单接口只提交一次正文并解析精确媒体目标', () async {
    final raw = Uint8List.fromList(utf8.encode('{"text":"原件"}'));
    final tx = '0x${'11' * 32}';
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.method, 'PUT');
        expect(request.url.path, '/api/8964/uploads/sqp_test/manifest');
        expect(request.url.queryParameters, {
          'tx_hash': tx,
          'post_visibility': 'public',
        });
        expect(request.bodyBytes, raw);
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'uploads': [
              for (final role in ['source', 'thumbnail'])
                {
                  'media_index': 0,
                  'object_role': role,
                  'object_key': 'sqp_test/0/$role',
                  'upload': {
                    'http_method': 'PUT',
                    'url': 'https://upload.test/$role',
                    'expires_at': 1800000000000,
                    'headers': {'content-type': 'image/webp'},
                  },
                },
            ],
          }),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final targets = await client.beginUpload(
      postVisibility: SquarePostVisibility.public,
      session: _session(),
      postId: 'sqp_test',
      txHash: tx,
      manifest: raw,
    );
    expect(targets.map((e) => e.objectKey), [
      'sqp_test/0/source',
      'sqp_test/0/thumbnail',
    ]);
  });

  test('SquareContentClient 对 R2 临时 5xx 只重试当前文件上传', () async {
    final root = await Directory.systemTemp.createTemp('square_r2_retry_');
    final file = File('${root.path}/source.webp');
    await file.writeAsBytes(const [1, 2, 3, 4]);
    var attempts = 0;
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        attempts += 1;
        expect(request.method, 'PUT');
        expect(request.bodyBytes, const [1, 2, 3, 4]);
        return http.Response('', attempts == 1 ? 503 : 200);
      }),
    );
    try {
      await client.uploadMedia(
        session: _session(),
        upload: const SquarePreparedMediaUpload(
          mediaIndex: 0,
          objectRole: 'source',
          objectKey: 'square/cid/posts/sqp_test/media/0/source.webp',
          httpMethod: 'PUT',
          url: 'https://upload.test/source.webp',
          expiresAt: 1800000000000,
          headers: {'content-type': 'image/webp', 'content-length': '4'},
        ),
        byteSize: 4,
        body: file.openRead,
      );
      expect(attempts, 2);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('SquareContentClient deletePost 使用登录态删除指定内容', () async {
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.method, 'DELETE');
        expect(request.url.path, '/api/8964/posts/sqp_old');
        expect(request.headers['authorization'], 'Bearer sqs_test');
        return http.Response(
          jsonEncode({'is_ok': true, 'post_id': 'sqp_old'}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    await client.deletePost(session: _session(), postId: 'sqp_old');
  });

  test('SquareContentClient 严格解析本人副本原始字节并携带设备请求证明', () async {
    final manifestBytes = utf8.encode(
      jsonEncode({
        'schema': 'citizenapp.square.post',
        'cid_number': _session().cidNumber,
        'post_type': 'document',
        'text': '本人原始正文',
        'media_items': const <Object>[],
      }),
    );
    final contentHash = sha256.convert(manifestBytes).toString();
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        expect(request.method, 'GET');
        if (request.url.path == '/api/8964/posts/sqp_self/manifest') {
          return http.Response.bytes(
            manifestBytes,
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        expect(request.url.path, '/api/8964/posts/self');
        expect(request.url.queryParameters['limit'], '5');
        expect(request.headers['authorization'], 'Bearer sqs_test');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        return http.Response(
          jsonEncode({
            'is_ok': true,
            'items': [
              {
                'post_id': 'sqp_self',
                'cid_number': _session().cidNumber,
                'account_id': _session().accountId,
                'post_category': 'normal',
                'post_type': 'document',
                'content_hash': contentHash,
                'receipt_id': 'sqr_self',
                'chain_block': 88,
                'published_at': 1800000000000,
                'post_state': 'published',
                'post_visibility': 'public',
              },
            ],
            'next_cursor': null,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final page = await client.fetchSelfPublishedPostCopies(session: _session());

    expect(page.items.single.manifestBytes, orderedEquals(manifestBytes));
    expect(page.items.single.contentHash, contentHash);
    expect(page.items.single.publishedAt, 1800000000000);
    expect(page.nextCursor, isNull);
  });

  test('SquareContentClient 本人副本任一条字段漂移时拒绝整页', () async {
    final client = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'is_ok': true,
            'items': [
              {
                'post_id': 'sqp_wrong',
                'cid_number': 'OTHER-CID',
                'account_id': _session().accountId,
                'post_category': 'normal',
                'post_type': 'document',
                'content_hash': '11' * 32,
                'receipt_id': 'sqr_wrong',
                'chain_block': 88,
                'published_at': 1800000000000,
                'post_state': 'published',
                'post_visibility': 'public',
              },
            ],
            'next_cursor': null,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );

    await expectLater(
      client.fetchSelfPublishedPostCopies(session: _session()),
      throwsA(isA<SquareApiException>()),
    );
  });
}

void _registerSquarePublishingApi() {
  test('发布确认直接核对同一交易和正文，无额外详情查询', () async {
    final paths = <String>[];
    final hash = '11' * 32, block = '0x${'22' * 32}', tx = '0x${'33' * 32}';
    final session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'synthetic',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),
      accountId: testMlsAccountId,

      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    final index = <String, dynamic>{
      'post_id': 'post',
      'account_id': testMlsAccountId,
      'cid_number': testMlsCidNumber,
      'post_category': 'normal',
      'post_type': 'document',
      'post_title': null,
      'post_excerpt': '摘要',
      'content_hash': hash,
      'receipt_id': 'receipt',
      'chain_block': 1,
      'block_hash': block,
      'tx_hash': tx,
      'published_at': 1000,
      'post_state': 'published',
      'post_visibility': 'public',
      'media_items': <Object>[],
    };
    final manifest = <String, dynamic>{
      'schema': 'citizenapp.square.post',
      'cid_number': testMlsCidNumber,
      'post_type': 'document',
      'text': '真实清单正文',
      'media_items': <Object>[],
    };
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        paths.add('${request.method} ${request.url.path}');
        return http.Response(
          jsonEncode({'is_ok': true, 'post': index, 'manifest': manifest}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(api.close);
    final post = await api.confirmPublishedPost(
      session: session,
      postId: 'post',
      blockHash: block,
      txHash: tx,
    );
    expect(post.text, '真实清单正文');
    expect(post.contentHash, hash);
    expect(paths, ['POST /api/8964/posts/confirm']);
    for (final bad in ['block', 'tx', 'schema', 'author', 'type', 'http']) {
      final calls = <String>[];
      final invalidIndex = {...index};
      final invalidManifest = {...manifest};
      switch (bad) {
        case 'block':
          invalidIndex['block_hash'] = '0x${'44' * 32}';
        case 'tx':
          invalidIndex['tx_hash'] = '0x${'44' * 32}';
        case 'schema':
          invalidManifest['schema'] = 'unknown';
        case 'author':
          invalidManifest['cid_number'] = 'other';
        case 'type':
          invalidManifest['post_type'] = 'article';
      }
      final invalid = SquareContentClient(
        baseUrl: 'https://square.test/api',
        httpClient: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'post': invalidIndex,
              'manifest': invalidManifest,
            }),
            bad == 'http' ? 503 : 200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      try {
        await expectLater(
          invalid.confirmPublishedPost(
            session: session,
            postId: 'post',
            blockHash: block,
            txHash: tx,
          ),
          throwsA(isA<SquareApiException>()),
        );
        expect(calls, ['POST /api/8964/posts/confirm']);
      } finally {
        invalid.close();
      }
    }
    final old = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'is_ok': true,
            'post': {...index, 'text': '旧内联正文'},
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
    addTearDown(old.close);
    await expectLater(
      old.fetchPostDetail(session: session, postId: 'post'),
      throwsA(isA<SquareApiException>()),
    );
  });

  test('上传签名绑定帖子、交易哈希和原始正文，complete只签空正文', () async {
    final requests = <http.Request>[];
    final session = SquareSession(
      sessionToken: 'ordinary',
      userIdentity: ServiceUserIdentity(
        cidNumber: testMlsCidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: testMlsAccountId,
      deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    final api = SquareContentClient(
      baseUrl: 'https://square.test/api',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode(
            request.method == 'PUT'
                ? {'is_ok': true, 'uploads': []}
                : {'is_ok': true, 'state': 'complete'},
          ),
          200,
        );
      }),
    );
    addTearDown(api.close);
    final hash = '0x${'ab' * 32}';
    final raw = Uint8List.fromList(utf8.encode('{"text":"正文"}'));
    expect(
      await api.beginUpload(
        postVisibility: SquarePostVisibility.public,
        session: session,
        postId: 'post',
        txHash: hash,
        manifest: raw,
      ),
      isEmpty,
    );
    expect(requests.single.url.path, '/api/8964/uploads/post/manifest');
    expect(requests.single.url.queryParameters, {
      'tx_hash': hash,
      'post_visibility': 'public',
    });
    expect(requests.single.bodyBytes, raw);
    expect(await api.completeUpload(session: session, postId: 'post'), isTrue);
    expect(requests.last.url.path, '/api/8964/uploads/post/complete');
    expect(requests.last.bodyBytes, isEmpty);
  });
}

void main() {
  group("square_publishing_api_test", _registerSquarePublishingApi);
  group("square_circle_api_test", _registerSquareCircleApi);
  group("square_feed_service_test", _registerSquareFeedService);
}
