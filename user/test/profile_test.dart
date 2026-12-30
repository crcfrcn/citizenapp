import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import '../../user/test/member_fixtures.dart'
    show CreatorTestSecurity, CreatorTestUser, preflightGateFixture, resourceAuthorizationFixture;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:citizen_chain/service.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart'
    show
        SquareApiException,
        SquareSession,
        SquareSessionStatus,
        SquareSessionStatusText;
import 'package:citizen_system/qr.dart' show AppQrImage;
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_square/models.dart';
import 'package:citizen_square/profile.dart'
    show SquareProfileContent, SquareProfilePostsSource;
import 'package:citizen_square/post.dart';
import 'package:citizen_square/store.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/user.dart';
import 'package:citizen_storage/user.dart'
    as user_store
    show Edit, Profile, ProfileMedia;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import '../../chain/test/fixtures.dart' as f;
import '../../chat/test/authentication.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import './profile.dart';
import '../../system/test/sdk.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';
import 'package:http/testing.dart';
import 'package:isar_community/isar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // 分类栏的样式在首次构建时取窗口倍率。固定初始化视口，避免测试顺序影响字号断言。
  setUpAll(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final view = binding.platformDispatcher.implicitView!;
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(
      AppLayout.designWidth,
      AppLayout.designHeight,
    );
    try {
      await binding.runTest(() async {
        binding.attachRootWidget(
          binding.wrapWithDefaultView(
            const MaterialApp(
              home: DefaultTabController(
                length: 4,
                child: Scaffold(body: ProfileCategoryTabs()),
              ),
            ),
          ),
        );
        binding.scheduleFrame();
        await binding.pump();
      }, () {});
    } finally {
      binding.postTest();
      view.resetPhysicalSize();
      view.resetDevicePixelRatio();
    }
  });

  test('资料资源按CID和用途寻址，拒绝无效对象键', () {
    final api = SquareApiClient(baseUrl: 'https://square.test/api/citizenserve');
    addTearDown(api.close);
    final hash = 'a' * 64;
    final asset = api.resolveProfileMedia('i/$testMlsCidNumber/avatar/$hash');
    expect(
      asset.url,
      'https://square.test/api/citizenserve/user/profiles/$testMlsCidNumber/assets/avatar',
    );
    for (final objectKey in [
      'i/$testMlsCidNumber/../../outside',
      'i/$testMlsCidNumber/other/$hash',
      'i/$testMlsCidNumber/avatar/$hash/extra',
    ]) {
      expect(
        () => api.resolveProfileMedia(objectKey),
        throwsA(isA<SquareApiException>()),
      );
    }
  });

  group('page', profilePageTests);
  group('data', profileDataTests);
  group('edit', profileEditTests);
  group('list', profileListTests);
  group('visited profile', visitedProfileTests);
}

void visitedProfileTests() {
  useIsolatedIsar();

  testWidgets('重开数据库后首帧显示月亮、签名和已保存徽章，再按版本更新', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final viewer = fakeSession(cidNumber: f.cidB);
    final target = ServiceUserIdentity(
      cidNumber: f.cidA,
      chainId: viewer.userIdentity.chainId,
      genesisHash: viewer.userIdentity.genesisHash,
    );
    final requests = <Uri>[];
    Completer<http.Response>? pending;
    http.Response profile(String name, int version) => _ok({
      'user': target.toJson(),
      'profile': {
        ..._profileJson(displayName: name, cidNumber: target.cidNumber),
        'profile_bio': '月亮的签名',
        'avatar_key': null,
        'profile_at': version,
      },
    });
    SquareApiClient client() => SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/${target.cidNumber}')) {
          requests.add(request.url);
          return pending?.future ?? profile('月亮', 123);
        }
        final keys = (jsonDecode(request.body) as Map)['targets'] as List;
        return _ok({
          'is_ok': true,
          'levels': [
            for (final key in keys)
              {
                'target': key,
                'status': 'active',
                'level': 'spark',
                'valid_for_ms': 10000,
              },
          ],
        });
      }),
    );

    late BuildContext entry;
    late UserProfilePage page;
    Future<void> mount() async {
      final levels = AvatarMemberLevels(client: client);
      addTearDown(levels.dispose);
      final transport = client();
      addTearDown(transport.close);
      page = UserProfilePage(
        cidNumber: target.cidNumber,
        isSelf: false,
        api: CitizenProfileApi(client: transport),
        sessionProvider: FakeSessionProvider(viewer),
        currentUserContext: _ProfileTestUser()
          ..cidNumber = viewer.cidNumber
          ..ownerAccountId = viewer.accountId,
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<AvatarMemberLevels>.value(
          value: levels,
          child: Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: TestLanguageApp(
              home: Builder(
                builder: (context) {
                  entry = context;
                  return const Scaffold();
                },
              ),
            ),
          ),
        ),
      );
    }

    Future<void> until(bool Function() completed) async {
      for (var attempt = 0; attempt < 200 && !completed(); attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(completed(), isTrue);
    }

    Future<void> open() async {
      await tester.runAsync(() async {
        unawaited(UserProfilePage.open(entry, page));
      });
      await tester.pump();
      await until(() => find.byType(ProfileHeaderCard).evaluate().isNotEmpty);
    }

    void expectCachedHeader() {
      final header = tester.widget<ProfileHeaderCard>(
        find.byType(ProfileHeaderCard),
      );
      expect(header.profile?.displayName, '月亮');
      expect(header.profile?.profileBio, '月亮的签名');
      expect(header.confirmedMembershipLevel, 'spark');
      expect(header.confirmedMembershipActive, isTrue);
      final badge = tester.widget<IdentityBadge>(
        find.descendant(
          of: find.byType(ProfileHeaderCard),
          matching: find.byType(IdentityBadge),
        ),
      );
      expect(badge.style.memberLevel, 'spark');
    }

    await mount();
    await open();
    await until(
      () =>
          find.byType(ProfileHeaderCard).evaluate().isNotEmpty &&
          tester
                  .widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard))
                  .confirmedMembershipActive ==
              true,
    );
    expect(requests.single.query, isEmpty);
    expectCachedHeader();
    await tester.pumpWidget(const SizedBox.shrink());
    Isar? database;
    unawaited(UserIsar.instance.read((db) async => db).then((db) => database = db));
    await until(() => database != null);
    await tester.runAsync(() async {
      expect(await database!.close(), isTrue);
      CitizenProfileApi.resetEntryRefreshMemory();
    });

    pending = Completer<http.Response>();
    await mount();
    await open();
    expectCachedHeader();
    expect(find.text('月亮'), findsWidgets);
    await until(() => requests.length == 2);
    expect(requests.last.queryParameters['known_profile_at'], '123');
    expectCachedHeader();
    pending.complete(profile('满月', 124));
    await until(() => find.text('满月').evaluate().isNotEmpty);
    expect(find.text('月亮'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    pending = Completer<http.Response>()
      ..complete(
        _ok({
          'user': target.toJson(),
          'profile_state': {
            'profile_at': 124,
            'counts': _profileJson()['counts'],
            'is_following': false,
            'is_followed_by': false,
            'is_notifying': false,
          },
        }),
      );
    final transport = client();
    addTearDown(transport.close);
    CitizenProfileLoadResult? unchanged;
    unawaited(
      CitizenProfileApi(client: transport)
          .loadProfile(target.cidNumber, session: viewer)
          .then((result) => unchanged = result),
    );
    await until(() => unchanged != null);
    expect(requests.last.queryParameters['known_profile_at'], '124');
    expect(unchanged?.profile.displayName, '满月');
    expect(unchanged?.status, CitizenProfileLoadStatus.unchanged);
  });
}

// 验证公开资料、缓存及媒体资产服务。 / Verify public information, cache and media asset services.

void profileDataTests() {
  MembershipHost.current = const UserMembershipHost();
  group('citizen_profile_test', suite97);
  group('profile_asset_service_test', suite101);
}

// 验证公开资料和名片协议、缓存严格性及每次媒体请求的新鲜证明。 / Verify the public information and business card protocol, cache strictness and fresh proof of each media request.

// 固定1×1 PNG测试素材，不来自用户图片。 / Fixed 1×1 PNG test material, not from user pictures.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
);

const String _owner =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
final _photoHash = sha256.convert(_png).toString();
const String _profileCid = 'CN001-CTZN-000000001-2026';

Map<String, dynamic> _profileJson({
  String displayName = '轻节点',
  String? cidNumber = 'CN001-CTZN-000000001-2026',
  bool isFollowing = false,
  bool isFollowedBy = false,
  int following = 2,
  int followers = 128,
  int mutualFollowing = 8,
  int posts = 36,
  int campaigns = 6,
  int videos = 4,
  int articles = 12,
  String cidLevel = 'voting',
  String? memberLevel = 'democracy',
  bool membergateActive = true,
}) {
  return <String, dynamic>{
    'account_id': _owner,
    'display_name': displayName,
    'profile_bio': '链上公民',
    'avatar_key': cidNumber == null ? null : 'i/$cidNumber/avatar/$_photoHash',
    'banner_key': null,
    'cid_number': cidNumber,
    'is_certified': cidNumber != null,
    'cid_level': cidLevel,
    'member_level': memberLevel,
    'membergate_active': membergateActive,
    'counts': {
      'following': following,
      'followers': followers,
      'mutual_following': mutualFollowing,
      'posts': posts,
      'campaigns': campaigns,
      'videos': videos,
      'articles': articles,
    },
    'is_following': isFollowing,
    'is_followed_by': isFollowedBy,
    'profile_at': 123,
  };
}

SquareContentClient _client(MockClient mock) =>
    SquareContentClient(baseUrl: 'https://example.com/api/citizenserve', httpClient: mock);

/// http.Response(String) 默认按 Latin1 编码，中文会抛异常；显式声明 utf-8。 / http.Response(String) is encoded according to Latin1 by default, and Chinese will throw anomalies; explicitly declare utf-8.
http.Response _ok(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

// 资料普通请求与媒体GET均通过原MLS认证器；每次实际网络读取单独调用，证明不缓存。 / Data ordinary requests and media GET pass the original MLS authenticator; each actual network reading is called separately to prove that it is not cached.
// `_headers` 对带 session 的请求强制要求设备请求签名器（发布会员体系后新增硬校验）； / `_headers` requires the device to request a signer for requests with session (hard verification is added after the release of the membership system);
// 测试用固定假签名占位，MockClient 不校验签名头。 / The test uses a fixed fake signature to occupy the place, and MockClient does not proofread the signature verification name.
SquareSession _session() => SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'tok',
  userIdentity: ServiceUserIdentity(
    cidNumber: "CN220-CTZN2-198805200-2026",
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId: _owner,
  expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  authenticateRequest: fakeMlsRequestHeaders,
);

void suite97() {
  test('非空关注报文按peer_cid解析；旧键、缺失目标和坏时间拒绝', () async {
    final client = _client(
      MockClient(
        (request) async => _ok({
          'is_ok': true,
          'items': [
            {'peer_cid': _profileCid, 'created_at': 123},
          ],
          'next_cursor': '123',
        }),
      ),
    );
    addTearDown(client.close);
    final page = await client.fetchFollows(
      cidNumber: _profileCid,
      type: 'following',
      session: _session(),
    );
    expect(page.entries.single.peerCid, _profileCid);
    expect(page.entries.single.createdAt, 123);
    expect(page.nextCursor, '123');
    for (final row in [
      {'cid_number': _profileCid, 'created_at': 123},
      {'peer_cid': '', 'created_at': 123},
      {'peer_cid': _profileCid, 'created_at': -1},
      {'peer_cid': _profileCid, 'created_at': '123'},
    ]) {
      expect(() => SquareFollowEntry.fromJson(row), throwsFormatException);
    }
  });

  TestCitizenSdkHarness();
  useIsolatedIsar();

  test('恢复记录拒绝旧字段且不改写，完整性损坏同样拒绝', () async {
    const cache = CitizenProfileCache();
    await cache.prepareUpdate(_profileCid, request: {'profile_bio': '保留待恢复资料'});
    await UserIsar.instance.writeTxn((db) async {
      final row = (await db.collection<user_store.Edit>().getByCidNumber(
        _profileCid,
      ))!;
      row.requestData = jsonEncode({'bio': '保留待恢复资料'});
      row.contentHash = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                row.cidNumber,
                row.requestData,
                sha256.convert(row.avatarBytes).toString(),
                sha256.convert(row.bannerBytes).toString(),
              ]),
            ),
          )
          .toString();
      await db.collection<user_store.Edit>().put(row);
    });
    await expectLater(cache.readUpdate(_profileCid), throwsStateError);
    final saved = await UserIsar.instance.read(
      (db) => db.collection<user_store.Edit>().getByCidNumber(_profileCid),
    );
    expect(jsonDecode(saved!.requestData), {'bio': '保留待恢复资料'});
    expect(saved.jobState, 'pending');
    expect(saved.avatarBytes, isEmpty);
    expect(saved.bannerBytes, isEmpty);
    await UserIsar.instance.writeTxn((db) async {
      final current = (await db.collection<user_store.Edit>().getByCidNumber(
        _profileCid,
      ))!;
      current.contentHash = 'bad';
      await db.collection<user_store.Edit>().put(current);
    });
    await expectLater(cache.readUpdate(_profileCid), throwsStateError);
  });

  test('旧资料缓存拒绝展示且原样保留，读取不升级或删除', () async {
    final old = _profileJson();
    old['bio'] = old.remove('profile_bio');
    expect(() => CitizenProfile.fromJson(old), throwsFormatException);
    final raw = jsonEncode(old);
    await UserIsar.instance.writeTxn((db) async {
      await db.collection<user_store.Profile>().put(
        user_store.Profile()
          ..cidNumber = _profileCid
          ..profileData = raw,
      );
    });
    expect(await const CitizenProfileCache().read(_profileCid), isNull);
    final saved = await UserIsar.instance.read(
      (db) => db.collection<user_store.Profile>().getByCidNumber(_profileCid),
    );
    expect(saved!.profileData, raw);
  });

  test('最小名片使用独立路径并保留昵称徽标，不覆盖完整主页缓存', () async {
    final full = CitizenProfile.fromJson(_profileJson());
    await const CitizenProfileCache().write(full);
    final client = _client(
      MockClient((request) async {
        expect(request.url.path, '/api/citizenserve/user/cards/$_profileCid');
        expect(request.headers['authorization'], 'Bearer tok');
        final card = Map<String, dynamic>.from(_profileJson())
          ..remove('profile_bio')
          ..remove('counts')
          ..remove('banner_key');
        return _ok({'is_ok': true, 'card': card});
      }),
    );
    final card = await client.fetchUserCard(
      cidNumber: _profileCid,
      session: _session(),
    );
    expect(card, isA<CitizenProfileCard>());
    expect(card.displayName, full.displayName);
    expect(card.cidLevel, full.cidLevel);
    expect(card.memberLevel, full.memberLevel);
    expect(card.profileBio, isEmpty);
    expect(card.posts, 0);
    expect(card.bannerKey, isNull);
    await const CitizenProfileCache().write(card);
    expect(
      (await const CitizenProfileCache().read(_profileCid))?.profileBio,
      full.profileBio,
    );
    expect(
      client.cardAvatarUrl(_profileCid),
      'https://example.com/api/citizenserve/user/cards/$_profileCid/avatar',
    );
    expect(
      () => CitizenProfileApi(
        client: client,
      ).cardMediaUrl('i/$_profileCid/banner/$_photoHash'),
      throwsA(isA<SquareApiException>()),
    );
  });
  test('最小名片的CID错配和缺字段不能作为公开资料返回', () async {
    for (final card in [
      {'cid_number': 'OTHER'},
      {'cid_number': _profileCid, 'account_id': _owner, 'display_name': 'name'},
    ]) {
      final client = _client(
        MockClient((_) async => _ok({'is_ok': true, 'card': card})),
      );
      await expectLater(
        client.fetchUserCard(cidNumber: _profileCid, session: _session()),
        throwsA(isA<SquareApiException>()),
      );
    }
  });

  group('完整资料媒体逐请求MLS传输', () {
    final url =
        'https://example.com/api/citizenserve/user/profiles/$_profileCid/assets/avatar';
    SquareSession authorized(
      Future<Map<String, String>> Function({
        required String method,
        required Uri uri,
        required List<int> body,
        required String sessionToken,
      })
      sign, {
      Future<void> Function()? current,
      int? expiry,
    }) => SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'tok',
      userIdentity: ServiceUserIdentity(
        cidNumber: _profileCid,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: _owner,
      expiresAt: expiry ?? DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: sign,
      requireCurrent: current,
    );
    test('相同请求对象的GET、Range与条件读取每次现签，旧证明不透传', () async {
      var signed = 0;
      final requests = <http.Request>[];
      final api = _client(
        MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(
            request.headers.containsKey('if-none-match') ? [] : _png,
            request.headers.containsKey('if-none-match')
                ? 304
                : request.headers.containsKey('range')
                ? 206
                : 200,
            headers: {
              'content-type': 'image/png',
              if (request.headers.containsKey('range'))
                'content-range': 'bytes 0-1/2',
            },
          );
        }),
      );
      final session = authorized(({
        required method,
        required uri,
        required body,
        required sessionToken,
      }) async {
        expect(method, 'GET');
        expect(uri.toString(), url);
        expect(body, isEmpty);
        expect(sessionToken, 'tok');
        return {'x-mls-proof': 'fresh-${++signed}'};
      });
      final reader = api.profileMediaClient(session);
      final request = http.Request('GET', Uri.parse(url))
        ..headers.addAll({
          'x-mls-proof': 'stale',
          'authorization': 'Bearer old',
        });
      await (await reader.send(request)).stream.drain<void>();
      request.headers.addAll({'range': 'bytes=0-1', 'if-range': '"original"'});
      final partial = await reader.send(request);
      expect(partial.statusCode, 206);
      await partial.stream.drain<void>();
      await (await reader.send(request)).stream.drain<void>();
      request.headers['if-none-match'] = '"original"';
      final unchanged = await reader.send(request);
      expect(unchanged.statusCode, 304);
      await unchanged.stream.drain<void>();
      expect(signed, 4);
      expect(requests.map((r) => r.headers['x-mls-proof']), [
        'fresh-1',
        'fresh-2',
        'fresh-3',
        'fresh-4',
      ]);
      expect(
        requests.every(
          (r) =>
              r.headers['authorization'] == 'Bearer tok' && r.bodyBytes.isEmpty,
        ),
        isTrue,
      );
      expect(requests[1].headers['range'], 'bytes=0-1');
      expect(requests[1].headers['if-range'], '"original"');
      expect(requests[3].headers['if-none-match'], '"original"');
      reader.close();
      await expectLater(
        reader.get(Uri.parse(url)),
        throwsA(isA<http.ClientException>()),
      );
    });
    test('真实RetryClient每次失败重试都调用新的认证器，拒绝重定向跟随', () async {
      var signed = 0;
      final proofs = <String?>[];
      var attempts = 0;
      final api = _client(
        MockClient((request) async {
          expect(request.followRedirects, isFalse);
          proofs.add(request.headers['x-mls-proof']);
          attempts++;
          return http.Response.bytes(_png, attempts == 1 ? 503 : 200);
        }),
      );
      final session = authorized(
        ({
          required method,
          required uri,
          required body,
          required sessionToken,
        }) async => {'x-mls-proof': 'attempt-${++signed}'},
      );
      final retry = RetryClient(
        api.profileMediaClient(session),
        retries: 1,
        delay: (_) => Duration.zero,
      );
      expect((await retry.get(Uri.parse(url))).statusCode, 200);
      expect(proofs, ['attempt-1', 'attempt-2']);
      expect(signed, 2);
      retry.close();
      final redirectApi = _client(
        MockClient((request) async {
          expect(request.followRedirects, isFalse);
          return http.Response(
            '',
            302,
            headers: {'location': 'https://other.test/resource'},
          );
        }),
      );
      final response = await redirectApi.openProfileMedia(
        url,
        session: session,
      );
      expect(response.statusCode, 302);
      await response.stream.drain<void>();
    });
    test('错源、路径别名、能力查询、非GET或正文在签名/HTTP前拒绝', () async {
      var signed = 0, requests = 0;
      final api = _client(
        MockClient((_) async {
          requests++;
          return http.Response('', 200);
        }),
      );
      final session = authorized(({
        required method,
        required uri,
        required body,
        required sessionToken,
      }) async {
        signed++;
        return {'x-mls-proof': 'unused'};
      });
      for (final bad in [
        'http://example.com/api/citizenserve/user/profiles/$_profileCid/assets/avatar',
        url.replaceFirst('example.com', 'other.test'),
        '$url?token=forbidden',
        '$url#fragment',
        url.replaceFirst('https://', 'https://user@'),
        url.replaceFirst('/profiles/', '/cards/'),
        url.replaceFirst('/assets/avatar', '/assets/other'),
        url.replaceFirst('/api/', '/api/%75ser/'),
        url.replaceFirst('example.com', 'example.com:444'),
      ]) {
        await expectLater(
          api.openProfileMedia(bad, session: session),
          throwsA(isA<SquareApiException>()),
        );
      }
      final reader = api.profileMediaClient(session);
      await expectLater(
        reader.post(Uri.parse(url)),
        throwsA(isA<http.ClientException>()),
      );
      final withBody = http.Request('GET', Uri.parse(url))..body = 'not empty';
      expect(() => reader.send(withBody), throwsA(isA<http.ClientException>()));
      expect(signed, 0);
      expect(requests, 0);
      reader.close();
    });
    test('签名期间账户改变及过期会话均不发出媒体请求', () async {
      var requests = 0;
      var current = true;
      final entered = Completer<void>();
      final proof = Completer<Map<String, String>>();
      final api = _client(
        MockClient((_) async {
          requests++;
          return http.Response.bytes(_png, 200);
        }),
      );
      final session = authorized(
        ({
          required method,
          required uri,
          required body,
          required sessionToken,
        }) {
          entered.complete();
          return proof.future;
        },
        current: () async {
          if (!current) throw StateError('synthetic account changed');
        },
      );
      final pending = api.openProfileMedia(url, session: session);
      final rejected = expectLater(pending, throwsStateError);
      await entered.future;
      current = false;
      proof.complete({'x-mls-proof': 'late'});
      await rejected;
      expect(requests, 0);
      final expired = authorized(
        ({
          required method,
          required uri,
          required body,
          required sessionToken,
        }) async => throw StateError('不得为过期会话签名'),
        expiry: 0,
      );
      await expectLater(
        api.openProfileMedia(url, session: expired),
        throwsA(isA<SquareApiException>()),
      );
      expect(requests, 0);
      final missing = SquareSession(
        deviceId: testMlsDeviceId,
        sessionToken: 'tok',
        userIdentity: ServiceUserIdentity(
          cidNumber: _profileCid,
          chainId: 'fixture-chain',
          genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
        ),

        accountId: _owner,
        expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      );
      await expectLater(
        api.openProfileMedia(url, session: missing),
        throwsA(isA<SquareApiException>()),
      );
      expect(requests, 0);
    });
    test('正文到达期间失效不交付后续字节，读取器不输出证明或令牌诊断', () async {
      var current = true;
      final stream = StreamController<List<int>>();
      final api = SquareApiClient(
        baseUrl: 'https://example.com/api/citizenserve',
        httpClient: _ProfileStreamClient(stream.stream),
      );
      final session = authorized(
        ({
          required method,
          required uri,
          required body,
          required sessionToken,
        }) async => {'x-mls-proof': 'synthetic-proof'},
        current: () async {
          if (!current) throw StateError('synthetic account changed');
        },
      );
      final response = await api.openProfileMedia(url, session: session);
      final bytes = response.stream.toBytes();
      final rejected = expectLater(bytes, throwsStateError);
      current = false;
      stream.add(_png);
      await stream.close();
      await rejected;
      final image = CitizenProfileApi(
        client: api,
      ).mediaImage('i/$_profileCid/avatar/$_photoHash', session: session);
      expect(image.toString(), isNot(contains('synthetic-proof')));
      expect(image.toString(), isNot(contains('tok')));
    });
  });

  testWidgets('同一资料图片跨客户端复用一次GET，会话、版本和内容隔离', (tester) async {
    final png = await tester.runAsync(
      () => File('assets/logo/mark256.png').readAsBytes(),
    );
    var requests = 0, signed = 0;
    SquareApiClient client() => _client(
      MockClient((_) async {
        requests++;
        return http.Response.bytes(
          png!,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    final firstClient = client(), secondClient = client();
    addTearDown(firstClient.close);
    addTearDown(secondClient.close);
    final session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'synthetic-shared-image',
      userIdentity: ServiceUserIdentity(
        cidNumber: _profileCid,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: _owner,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: ({
        required method,
        required uri,
        required body,
        required sessionToken,
      }) async => {'x-mls-proof': 'shared-image-${++signed}'},
    );
    final a = CitizenProfileApi(client: firstClient),
        b = CitizenProfileApi(client: secondClient);
    final first = a.mediaImage(
      'i/$_profileCid/avatar/$_photoHash',
      session: session,
      updatedAt: 606,
    );
    final second = b.mediaImage(
      'i/$_profileCid/avatar/$_photoHash',
      session: session,
      updatedAt: 606,
    );
    expect(second, first);
    expect(second.hashCode, first.hashCode);
    expect(
      b.mediaImage(
        'i/$_profileCid/avatar/$_photoHash',
        session: _session(),
        updatedAt: 606,
      ),
      isNot(first),
    );
    expect(
      b.mediaImage(
        'i/$_profileCid/avatar/$_photoHash',
        session: session,
        updatedAt: 607,
      ),
      isNot(first),
    );
    expect(
      b.mediaImage(
        'i/$_profileCid/banner/$_photoHash',
        session: session,
        updatedAt: 606,
      ),
      isNot(first),
    );
    final otherHash = sha256.convert(png!).toString();
    expect(otherHash, isNot(_photoHash));
    expect(
      b.mediaImage(
        'i/$_profileCid/avatar/$otherHash',
        session: session,
        updatedAt: 606,
      ),
      isNot(first),
    );
    Future<void> decode(ImageProvider image) async {
      final received = Completer<ImageInfo>();
      final stream = image.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (info, _) => received.complete(info),
        onError: (Object e, StackTrace? st) => received.completeError(e, st),
      );
      stream.addListener(listener);
      try {
        (await received.future.timeout(const Duration(seconds: 10))).dispose();
      } finally {
        stream.removeListener(listener);
      }
    }

    await tester.runAsync(() => Future.wait([decode(first), decode(second)]));
    expect(requests, 1);
    expect(signed, 1);
    await tester.runAsync(() => decode(second));
    expect(requests, 1);
    expect(signed, 1);
    await first.evict();
  });

  testWidgets('图片读取器失败后重试现签，命中图片缓存不产生新GET或保存证明', (tester) async {
    final png = await tester.runAsync(
      () => File('assets/logo/mark256.png').readAsBytes(),
    );
    var signed = 0;
    var requests = 0;
    final proofs = <String?>[];
    final client = _client(
      MockClient((request) async {
        proofs.add(request.headers['x-mls-proof']);
        requests++;
        return http.Response.bytes(
          png!,
          requests == 1 ? 503 : 200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    final session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'synthetic-image-token',
      userIdentity: ServiceUserIdentity(
        cidNumber: _profileCid,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: _owner,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: ({
        required method,
        required uri,
        required body,
        required sessionToken,
      }) async => {'x-mls-proof': 'image-${++signed}'},
    );
    final api = CitizenProfileApi(client: client);
    final image = api.mediaImage(
      'i/$_profileCid/avatar/$_photoHash',
      session: session,
      updatedAt: 1,
    );
    expect(
      image,
      api.mediaImage(
        'i/$_profileCid/avatar/$_photoHash',
        session: session,
        updatedAt: 1,
      ),
    );
    expect(
      image,
      isNot(
        api.mediaImage(
          'i/$_profileCid/avatar/$_photoHash',
          session: _session(),
          updatedAt: 1,
        ),
      ),
    );
    Future<Object?> decode() async {
      final result = Completer<ImageInfo>();
      final stream = image.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (info, _) => result.complete(info),
        onError: (Object e, StackTrace? st) => result.completeError(e, st),
      );
      stream.addListener(listener);
      try {
        final info = await result.future.timeout(const Duration(seconds: 10));
        info.dispose();
        return null;
      } catch (error) {
        return error;
      } finally {
        stream.removeListener(listener);
      }
    }

    expect(
      await tester.runAsync(decode),
      isA<SquareApiException>().having((error) => error.statusCode, '状态码', 503),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(await tester.runAsync(decode), isNull);
    expect(await tester.runAsync(decode), isNull);
    expect(proofs, ['image-1', 'image-2']);
    expect(requests, 2);
    expect(signed, 2);
    expect(image.toString(), isNot(contains('synthetic-image-token')));
    await image.evict();
  });
  test('显式资料刷新逐张签名并复用原持久图片校验', () async {
    // 使用本测试独占目录提供真实图片缓存所需的平台路径，不访问应用或用户目录。 / Use the exclusive directory of this test to provide the platform path required for real picture cache, and do not access the application or user directory.
    final directory = Directory.systemTemp.createTempSync('signed-profile-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getApplicationSupportDirectory' ||
              call.method == 'getTemporaryDirectory') {
            return directory.path;
          }
          throw MissingPluginException();
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      directory.deleteSync(recursive: true);
    });
    var signed = 0;
    final paths = <String>[];
    final proofs = <String?>[];
    final json = _profileJson()
      ..['banner_key'] = 'i/$_profileCid/banner/$_photoHash';
    final client = _client(
      MockClient((request) async {
        paths.add(request.url.path);
        proofs.add(request.headers['x-mls-proof']);
        if (request.url.path == '/api/citizenserve/user/profiles/$_profileCid') {
          return _ok({'profile': json});
        }
        return http.Response.bytes(
          _png,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    final session = SquareSession(
      deviceId: testMlsDeviceId,
      sessionToken: 'tok',
      userIdentity: ServiceUserIdentity(
        cidNumber: _profileCid,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: _owner,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) async {
            expect(method, 'GET');
            expect(body, isEmpty);
            return {'x-mls-proof': 'refresh-${++signed}'};
          },
    );
    final profile = await CitizenProfileApi(
      client: client,
    ).refreshProfile(_profileCid, session: session, userInitiated: true);
    final saved = await CitizenProfileMediaCache().read(profile.profile);
    expect(paths, [
      '/api/citizenserve/user/profiles/$_profileCid',
      '/api/citizenserve/user/profiles/$_profileCid/assets/avatar',
      '/api/citizenserve/user/profiles/$_profileCid/assets/banner',
    ]);
    expect(proofs, ['refresh-1', 'refresh-2', 'refresh-3']);
    expect(await File(saved.avatarPath!).readAsBytes(), _png);
    expect(await File(saved.bannerPath!).readAsBytes(), _png);
  });

  test('主页访问和下拉刷新共用接收策略，版本0不覆盖资料且不请求旧版本图片', () async {
    const cache = CitizenProfileCache();
    final local = CitizenProfile.fromJson(
      _profileJson(displayName: '本机Rhett'),
    ).copyWith(profileAt: 1793472841955);
    await cache.write(local);
    final remote = _profileJson()
      ..['profile_at'] = 0
      ..['display_name'] = ''
      ..['profile_bio'] = ''
      ..['avatar_key'] = null;
    final paths = <String>[];
    final client = _client(
      MockClient((request) async {
        paths.add(request.url.path);
        expect(request.url.path, '/api/citizenserve/user/profiles/$_profileCid');
        return _ok({'profile': remote});
      }),
    );
    addTearDown(client.close);
    final api = CitizenProfileApi(client: client);
    final opened = await api.loadProfile(
      _profileCid,
      session: _session(),
      cache: cache,
    );
    final refreshed = await api.refreshProfile(
      _profileCid,
      session: _session(),
      userInitiated: true,
      cache: cache,
    );
    for (final result in [opened, refreshed]) {
      expect(result.status, CitizenProfileLoadStatus.remoteMissing);
      expect(result.profile.displayName, local.displayName);
      expect(result.profile.avatarKey, local.avatarKey);
      expect(result.profile.profileAt, local.profileAt);
    }
    expect(paths, hasLength(2));
    expect((await cache.read(_profileCid))!.profileAt, local.profileAt);
  });

  test('服务端拒绝原业务请求时不得用本地资料绕过鉴权', () async {
    const cache = CitizenProfileCache();
    final local = CitizenProfile.fromJson(
      _profileJson(),
    ).copyWith(profileAt: 200);
    await cache.write(local);
    final revision = CitizenProfileCache.revision.value;
    final client = _client(
      MockClient(
        (request) async => http.Response(
          jsonEncode({'error_code': 'profile_membergate_required'}),
          403,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      CitizenProfileApi(
        client: client,
      ).loadProfile(_profileCid, session: _session(), cache: cache),
      throwsA(
        isA<SquareApiException>().having(
          (error) => error.statusCode,
          'HTTP',
          403,
        ),
      ),
    );
    expect(CitizenProfileCache.revision.value, same(revision));
    expect((await cache.read(_profileCid))!.profileAt, 200);
  });

  test('公开资料显式刷新跨实例合并，普通读取不发请求', () async {
    final gate = Completer<http.Response>();
    var requests = 0;
    final client = _client(
      MockClient((_) {
        requests++;
        return gate.future;
      }),
    );
    final firstApi = CitizenProfileApi(client: client),
        secondApi = CitizenProfileApi(client: client);
    const cid = 'CN001-CTZN-000000001-2026';
    expect(await const CitizenProfileCache().read(cid), isNull);
    expect(requests, 0);
    final first = firstApi.refreshProfile(
      cid,
      session: _session(),
      userInitiated: true,
    );
    final second = secondApi.refreshProfile(
      cid,
      session: _session(),
      userInitiated: true,
    );
    expect(identical(first, second), isTrue);
    final json = _profileJson()..['avatar_key'] = null;
    gate.complete(_ok({'profile': json}));
    await first;
    expect(requests, 1);
    expect((await const CitizenProfileCache().read(cid))!.displayName, '轻节点');
  });
  test('资料修改原件跨重启保留，已确认恢复原子保存资料和图片并清除操作行', () async {
    const cache = CitizenProfileCache();
    final profile = CitizenProfile.fromJson(_profileJson(displayName: '新名'));
    final cid = profile.cidNumber!;
    final request = {
      'display_name': '新名',
      'avatar_hash': sha256.convert(_png).toString(),
    };
    await cache.prepareUpdate(cid, request: request, avatarBytes: _png);
    await (await UserIsar.instance.db()).close();
    final pending = await cache.readUpdate(cid);
    expect(pending!.avatarBytes, _png);
    expect(pending.jobState, 'pending');
    await expectLater(
      cache.prepareUpdate(cid, request: {'display_name': '另一修改'}),
      throwsStateError,
    );
    expect(cache.updateMatches(pending, profile), isTrue);
    expect(
      cache.updateMatches(
        pending,
        profile.copyWith(avatarKey: 'i/$cid/avatar/${'b' * 64}'),
      ),
      isFalse,
    );
    await cache.confirmUpdate(profile);
    await (await UserIsar.instance.db()).close();
    await cache.finishUpdate(cid);
    expect((await cache.read(cid))!.displayName, '新名');
    expect(await cache.readUpdate(cid), isNull);
    final rows = await UserIsar.instance.read(
      (db) => db.collection<user_store.ProfileMedia>().where().findAll(),
    );
    expect(rows.single.mediaBytes, _png);
  });

  test('清除指定CID同时清除待修改原件，不波及其他CID', () async {
    const cache = CitizenProfileCache();
    const a = 'CN001-CTZN-000000001-2026', b = 'CN002-CTZN-000000002-2026';
    await cache.prepareUpdate(a, request: {'display_name': 'A'});
    await cache.prepareUpdate(b, request: {'display_name': 'B'});
    await cache.clear(a);
    expect(await cache.readUpdate(a), isNull);
    expect(await cache.readUpdate(b), isNotNull);
  });
  test('旧GET迟到不覆盖较新响应的SQL计数和关系', () async {
    const cache = CitizenProfileCache();
    await cache.write(CitizenProfile.fromJson(_profileJson()));
    final gates = [Completer<http.Response>(), Completer<http.Response>()];
    final entered = Completer<void>();
    var calls = 0;
    final client = _client(
      MockClient((_) {
        final gate = gates[calls++];
        if (calls == 2) entered.complete();
        return gate.future;
      }),
    );
    addTearDown(client.close);
    final api = CitizenProfileApi(client: client);
    final old = api.loadProfile(_profileCid, session: _session(), cache: cache);
    final current = api.loadProfile(
      _profileCid,
      session: _session(),
      cache: cache,
    );
    await entered.future;
    gates[1].complete(
      _ok({
        'profile': _profileJson(
          following: 9,
          followers: 90,
          mutualFollowing: 9,
          posts: 90,
          campaigns: 9,
          videos: 9,
          articles: 9,
          isFollowing: true,
        ),
      }),
    );
    await current;
    gates[0].complete(_ok({'profile': _profileJson(following: 1)}));
    final result = await old;
    expect(
      [
        result.profile.following,
        result.profile.followers,
        result.profile.mutualFollowing,
        result.profile.posts,
        result.profile.campaigns,
        result.profile.videos,
        result.profile.articles,
      ],
      [9, 90, 9, 90, 9, 9, 9],
    );
    expect(result.profile.isFollowing, isTrue);
    expect((await cache.read(_profileCid))!.following, 9);
  });

  test('写入后刷新不合并旧GET且迟到响应不能回退计数', () async {
    const cache = CitizenProfileCache();
    final session = _session(), cid = _session().cidNumber;
    await cache.write(CitizenProfile.fromJson(_profileJson(cidNumber: cid)));
    final firstEntered = Completer<void>(), secondEntered = Completer<void>();
    final oldGate = Completer<http.Response>(),
        newGate = Completer<http.Response>();
    var reads = 0;
    final changed = _profileJson(
      cidNumber: cid,
      displayName: '新资料',
      following: 9,
    )..['avatar_key'] = null;
    final client = _client(
      MockClient((request) async {
        if (request.method == 'PUT') {
          return _ok({'is_ok': true, 'profile': changed});
        }
        if (++reads == 1) {
          firstEntered.complete();
          return oldGate.future;
        }
        secondEntered.complete();
        return newGate.future;
      }),
    );
    addTearDown(client.close);
    final api = CitizenProfileApi(client: client);
    final old = api.refreshProfile(
      cid,
      session: session,
      userInitiated: true,
      cache: cache,
    );
    await firstEntered.future;
    final updated = await client.updateProfile(
      session: session,
      displayName: '新资料',
    );
    await cache.write(updated);
    final current = api.refreshProfile(
      cid,
      session: session,
      userInitiated: true,
      cache: cache,
    );
    expect(identical(old, current), isFalse);
    await secondEntered.future;
    newGate.complete(_ok({'profile': changed}));
    await current;
    oldGate.complete(
      _ok({
        'profile': _profileJson(cidNumber: cid, following: 1)
          ..['avatar_key'] = null,
      }),
    );
    final result = await old;
    expect(reads, 2);
    expect(result.profile.displayName, '新资料');
    expect(result.profile.following, 9);
    expect((await cache.read(cid))!.following, 9);
  });

  test('明确清除资料后迟到GET不得重新创建记录', () async {
    const cache = CitizenProfileCache();
    await cache.write(CitizenProfile.fromJson(_profileJson()));
    final entered = Completer<void>(), gate = Completer<http.Response>();
    final client = _client(
      MockClient((_) {
        entered.complete();
        return gate.future;
      }),
    );
    addTearDown(client.close);
    final pending = CitizenProfileApi(
      client: client,
    ).loadProfile(_profileCid, session: _session(), cache: cache);
    await entered.future;
    await cache.clear(_profileCid);
    final checked = expectLater(pending, throwsStateError);
    gate.complete(_ok({'profile': _profileJson()}));
    await checked;
    expect(await cache.read(_profileCid), isNull);
  });

  group('CitizenProfile model', () {
    test('maps counts, certification and follow state from json', () {
      final profile = CitizenProfile.fromJson(
        _profileJson(isFollowing: true, isFollowedBy: true),
      );

      expect(profile.accountId, isEmpty);
      expect(profile.isCertified, isFalse);
      expect(profile.cidNumber, 'CN001-CTZN-000000001-2026');
      expect(profile.isFollowing, isTrue);
      expect(profile.isFollowedBy, isTrue);
      expect(profile.following, 2);
      expect(profile.followers, 128);
      expect(profile.mutualFollowing, 8);
      expect(profile.posts, 36);
      expect(profile.campaigns, 6);
      expect(profile.videos, 4);
      expect(profile.articles, 12);
    });

    test('resolvedDisplayName uses public truth then stable local name', () {
      final named = CitizenProfile.fromJson(_profileJson(displayName: '张三'));
      expect(named.resolvedDisplayName, '张三');

      final unnamed = CitizenProfile.fromJson(_profileJson(displayName: ''));
      final fallback = ProfilePresentation.forIdentityKey(
        'CN001-CTZN-000000001-2026',
      ).fallbackName;
      expect(unnamed.resolvedDisplayName, fallback);
      expect(fallback, isNot(contains(_owner.substring(0, 6))));
    });

    test('local defaults are stable and reject account-derived nicknames', () {
      const cidNumber = 'CN001-CTZN-000000001-2026';
      final first = ProfilePresentation.forIdentityKey(cidNumber);
      final second = ProfilePresentation.forIdentityKey(cidNumber);
      final short =
          '${cidNumber.substring(0, 6)}...${cidNumber.substring(cidNumber.length - 6)}';
      const accountId =
          '0x2222222222222222222222222222222222222222222222222222222222222222';

      expect(second.fallbackName, first.fallbackName);
      expect(second.avatarAsset, first.avatarAsset);
      expect(second.bannerAsset, first.bannerAsset);
      expect(first.avatarAsset, isNot(first.bannerAsset));
      expect(
        first.resolveDisplayName(publicName: accountId),
        first.fallbackName,
      );
      expect(first.resolveDisplayName(publicName: _owner), first.fallbackName);
      expect(
        first.resolveDisplayName(publicName: cidNumber),
        first.fallbackName,
      );
      expect(first.resolveDisplayName(publicName: short), first.fallbackName);
      expect(ProfilePresentation.assets, hasLength(11));
    });

    test('SquareAuthor never falls back to its wallet account', () {
      const author = SquareAuthor(
        accountId: _owner,
        cidNumber: 'CN001-CTZN-000000001-2026',
        displayName: '',
      );
      expect(
        author.title,
        ProfilePresentation.forIdentityKey(author.cidNumber!).fallbackName,
      );
      expect(author.title, isNot(_owner));
    });

    test('survives a json round-trip', () {
      final original = CitizenProfile.fromJson(_profileJson());
      final restored = CitizenProfile.fromJson(
        jsonDecode(jsonEncode(original.toJson())),
      );
      expect(restored.displayName, original.displayName);
      expect(restored.followers, original.followers);
      expect(restored.mutualFollowing, original.mutualFollowing);
      expect(restored.campaigns, original.campaigns);
      expect(restored.videos, original.videos);
      expect(restored.articles, original.articles);
      expect(restored.avatarKey, original.avatarKey);
    });
  });

  group('CitizenProfileCache', () {
    test('版本0字段即使匹配也不能确认保存，正版本才可提交本地', () async {
      const cache = CitizenProfileCache();
      await cache.prepareUpdate(
        _profileCid,
        request: {'display_name': '', 'profile_bio': ''},
      );
      final empty = CitizenProfile.fromJson({
        ..._profileJson(),
        'display_name': '',
        'profile_bio': '',
        'avatar_key': null,
        'banner_key': null,
        'profile_at': 0,
      });
      final row = (await cache.readUpdate(_profileCid))!;
      expect(cache.updateMatches(row, empty), isFalse);
      await expectLater(cache.confirmUpdate(empty), throwsStateError);
      expect((await cache.readUpdate(_profileCid))!.jobState, 'pending');
      expect(await cache.read(_profileCid), isNull);
      await cache.confirmUpdate(empty.copyWith(profileAt: 1));
      await cache.finishUpdate(_profileCid);
      expect((await cache.read(_profileCid))!.profileAt, 1);
      expect(await cache.readUpdate(_profileCid), isNull);
    });

    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    // 缓存主键 = 身份主键 cid_number（_profileJson 的 cid_number）。 / Cache primary key = identity primary key cid_number (cid_number of _profileJson).
    const cid = 'CN001-CTZN-000000001-2026';

    CitizenProfile missingProfile() => CitizenProfile.fromJson({
      ..._profileJson(),
      'display_name': '',
      'profile_bio': '',
      'avatar_key': null,
      'banner_key': null,
      'profile_at': 0,
      'is_following': false,
      'is_followed_by': true,
      'is_notifying': false,
      'counts': {
        'following': 0,
        'followers': 0,
        'mutual_following': 0,
        'posts': 0,
        'campaigns': 0,
        'videos': 0,
        'articles': 0,
      },
    });

    test('SQL计数不受R2资料旧版本限制，七项均使用当前响应', () {
      final local = CitizenProfile.fromJson(_profileJson()).copyWith(
        profileAt: 200,
        displayName: '本机较新资料',
        following: 9,
        followers: 9,
        mutualFollowing: 9,
        posts: 9,
        campaigns: 9,
        videos: 9,
        articles: 9,
      );
      for (final version in [0, 100, 200]) {
        final remote = local.copyWith(
          profileAt: version,
          displayName: '远端资料',
          following: 1,
          followers: 2,
          mutualFollowing: 3,
          posts: 4,
          campaigns: 5,
          videos: 6,
          articles: 7,
        );
        final result = CitizenProfileCache.selectRemote(local, remote);
        expect(
          [
            result.profile.following,
            result.profile.followers,
            result.profile.mutualFollowing,
            result.profile.posts,
            result.profile.campaigns,
            result.profile.videos,
            result.profile.articles,
          ],
          [1, 2, 3, 4, 5, 6, 7],
        );
        if (version < 200) {
          expect(result.profile.profileAt, 200);
          expect(result.profile.displayName, '本机较新资料');
        }
      }
    });

    test('主页缓存只比较完整用户键相同的资料版本', () async {
      const cache = CitizenProfileCache();
      final target = ServiceUserIdentity(
        cidNumber: cid,
        chainId: 'registry',
        genesisHash: f.hash(0),
      );
      final otherChain = ServiceUserIdentity(
        cidNumber: cid,
        chainId: 'other-registry',
        genesisHash: target.genesisHash,
      );
      final otherGenesis = ServiceUserIdentity(
        cidNumber: cid,
        chainId: target.chainId,
        genesisHash: f.hash(1),
      );
      for (final cachedOwner in [otherChain, otherGenesis, null, target]) {
        for (final version in [0, 100]) {
          await cache.write(CitizenProfile.fromJson({
            ..._profileJson(displayName: '本地高版本'),
            'user': cachedOwner?.toJson(),
            'profile_at': 200,
          }));
          final remote = CitizenProfile.fromJson({
            ..._profileJson(displayName: '当前登记链'),
            'user': target.toJson(),
            'profile_at': version,
          });
          final result = await cache.receiveRemote(remote, expectedCid: cid);
          final matches = cachedOwner == target;
          expect(result.profile.userIdentity, target);
          expect(result.usedLocal, matches);
          expect(result.profile.profileAt, matches ? 200 : version);
          expect(
            result.profile.displayName,
            matches ? '本地高版本' : '当前登记链',
          );
          expect((await cache.read(cid))?.userIdentity, target);
        }
      }
    });

    test('远端版本0保留本机资料正文，使用本次SQL计数与浏览者关系', () async {
      const cache = CitizenProfileCache();
      final local = CitizenProfile.fromJson(
        _profileJson(displayName: 'Rhett本机资料', isFollowing: true),
      ).copyWith(profileAt: 1793472841955, isNotifying: true);
      await cache.write(local);
      final before = await UserIsar.instance.read(
        (db) async => (await db.collection<user_store.Profile>().getByCidNumber(
          cid,
        ))!.profileData,
      );
      final revision = CitizenProfileCache.revision.value;
      final result = await cache.receiveRemote(
        missingProfile(),
        expectedCid: cid,
      );
      expect(result.status, CitizenProfileLoadStatus.remoteMissing);
      expect(result.profile.displayName, local.displayName);
      expect(result.profile.profileBio, local.profileBio);
      expect(result.profile.avatarKey, local.avatarKey);
      expect(result.profile.profileAt, local.profileAt);
      expect(result.profile.followers, 0);
      expect(result.profile.isFollowing, isFalse);
      expect(result.profile.isFollowedBy, isTrue);
      expect(result.profile.isNotifying, isFalse);
      expect(result.refreshMessage, isNull);
      expect(result.hasWarning, isFalse);
      final after = await UserIsar.instance.read(
        (db) async => (await db.collection<user_store.Profile>().getByCidNumber(
          cid,
        ))!.profileData,
      );
      final oldData = jsonDecode(before) as Map<String, dynamic>;
      final newData = jsonDecode(after) as Map<String, dynamic>;
      for (final field in [
        'display_name',
        'profile_bio',
        'avatar_key',
        'banner_key',
        'profile_at',
      ]) {
        expect(newData[field], oldData[field]);
      }
      expect(newData['counts'], missingProfile().toJson()['counts']);
      expect(newData['is_following'], false);
      expect(CitizenProfileCache.revision.value, isNot(same(revision)));
    });

    test('无本机资料时版本0只返回默认展示，不创建占位持久记录', () async {
      const cache = CitizenProfileCache();
      final result = await cache.receiveRemote(
        missingProfile(),
        expectedCid: cid,
      );
      expect(result.status, CitizenProfileLoadStatus.remoteMissing);
      expect(result.usedLocal, isFalse);
      expect(result.profile.resolvedDisplayName, isNotEmpty);
      expect(result.refreshMessage, isNull);
      expect(result.hasWarning, isFalse);
      expect(await cache.read(cid), isNull);
    });

    test('远端缺失时已保存的头像完整字节和版本原样保留', () async {
      const cache = CitizenProfileCache();
      final local = CitizenProfile.fromJson(
        _profileJson(),
      ).copyWith(profileAt: 200);
      await cache.writeWithMedia(local, avatarBytes: _png);
      await cache.receiveRemote(missingProfile(), expectedCid: cid);
      final media = await UserIsar.instance.read(
        (db) => db
            .collection<user_store.ProfileMedia>()
            .getByCidNumberMediaRoleProfileAt(cid, 'avatar', 200),
      );
      expect(media!.mediaBytes, _png);
      expect(media.objectKey, local.avatarKey);
      expect((await cache.read(cid))!.profileAt, 200);
    });

    test('较旧远端、相同资料和新资料在同一接收入口正确选择且只通知实际变化', () async {
      const cache = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(
        _profileJson(),
      ).copyWith(profileAt: 200);
      await cache.write(profile);
      final revision = CitizenProfileCache.revision.value;
      final older = await cache.receiveRemote(
        profile.copyWith(profileAt: 100, displayName: '旧远端'),
        expectedCid: cid,
      );
      expect(older.status, CitizenProfileLoadStatus.remoteOlder);
      expect(older.refreshMessage, isNull);
      expect(older.hasWarning, isFalse);
      expect(older.profile.displayName, profile.displayName);
      final sameProfile = await cache.receiveRemote(profile, expectedCid: cid);
      expect(sameProfile.status, CitizenProfileLoadStatus.unchanged);
      expect(CitizenProfileCache.revision.value, same(revision));
      final updated = await cache.receiveRemote(
        profile.copyWith(profileAt: 201, displayName: '更新资料'),
        expectedCid: cid,
      );
      expect(updated.status, CitizenProfileLoadStatus.updated);
      expect((await cache.read(cid))!.displayName, '更新资料');
      expect(
        CitizenProfileCache.revision.value!.revision,
        revision!.revision + 1,
      );
    });

    test('并发或迟到的远端读取不能降级事务中已经提交的新资料', () async {
      const cache = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(_profileJson());
      await cache.write(profile);
      final results = await Future.wait([
        cache.receiveRemote(profile.copyWith(profileAt: 300), expectedCid: cid),
        cache.receiveRemote(profile.copyWith(profileAt: 200), expectedCid: cid),
        cache.receiveRemote(missingProfile(), expectedCid: cid),
      ]);
      expect(results[1].profile.profileAt, 300);
      expect(results[2].profile.profileAt, 300);
      expect((await cache.read(cid))!.profileAt, 300);
    });

    test('资料归属或身份失效继续拒绝，不伪装为本机保存失败', () async {
      const cache = CitizenProfileCache();
      final remote = CitizenProfile.fromJson(_profileJson());
      await expectLater(
        cache.receiveRemote(remote, expectedCid: 'other'),
        throwsStateError,
      );
      var checks = 0;
      await expectLater(
        cache.receiveRemote(
          remote,
          expectedCid: cid,
          assertCurrent: () {
            if (++checks >= 3) throw StateError('fixture identity changed');
          },
        ),
        throwsStateError,
      );
      expect(await cache.read(cid), isNull);
    });

    test('真实本地记录损坏时保留原件，返回已获准的远端资料和保存失败状态', () async {
      const cache = CitizenProfileCache();
      await UserIsar.instance.writeTxn(
        (db) => db.collection<user_store.Profile>().putByCidNumber(
          user_store.Profile()
            ..cidNumber = cid
            ..profileData = 'damaged-profile',
        ),
      );
      final remote = CitizenProfile.fromJson(_profileJson());
      final result = await cache.receiveRemote(remote, expectedCid: cid);
      expect(result.status, CitizenProfileLoadStatus.saveFailed);
      expect(result.profile.displayName, remote.displayName);
      expect(
        await UserIsar.instance.read(
          (db) async =>
              (await db.collection<user_store.Profile>().getByCidNumber(
                cid,
              ))!.profileData,
        ),
        'damaged-profile',
      );
    });

    test('round-trips a profile through local storage', () async {
      const cache = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(_profileJson());

      expect(await cache.read(cid), isNull);
      await cache.write(profile);
      final loaded = await cache.read(cid);

      expect(loaded, isNotNull);
      expect(loaded!.displayName, '轻节点');
      expect(loaded.followers, 128);
      expect(CitizenProfileCache.revision.value?.cidNumber, cid);
      final row = await UserIsar.instance.read(
        (db) => db.collection<user_store.Profile>().getByCidNumber(cid),
      );
      expect(
        (jsonDecode(row!.profileData) as Map).containsKey('cid_number'),
        false,
      );
    });

    test('clear removes the cached profile', () async {
      const cache = CitizenProfileCache();
      await cache.write(CitizenProfile.fromJson(_profileJson()));
      final before = CitizenProfileCache.revision.value!.revision;
      await cache.clear(cid);
      expect(await cache.read(cid), isNull);
      expect(CitizenProfileCache.revision.value?.cidNumber, cid);
      expect(CitizenProfileCache.revision.value!.revision, greaterThan(before));
    });

    test('较旧资料不能覆盖新版本，正文重复CID拒绝展示且不删除', () async {
      const cache = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(_profileJson());
      await cache.write(profile.copyWith(profileAt: 200));
      await expectLater(cache.write(profile), throwsStateError);
      expect((await cache.read(cid))!.profileAt, 200);
      await UserIsar.instance.writeTxn((db) async {
        await db.collection<user_store.Profile>().putByCidNumber(
          user_store.Profile()
            ..cidNumber = cid
            ..profileData = jsonEncode(
              _profileJson(cidNumber: 'CN001-CTZN-000000002-2026'),
            ),
        );
      });
      expect(await cache.read(cid), isNull);
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.Profile>().count(),
        ),
        1,
      );
    });

    test(
      'old cache without complete relation and content counts is rejected',
      () async {
        await UserIsar.instance.writeTxn((isar) async {
          await isar.collection<user_store.Profile>().putByCidNumber(
            user_store.Profile()
              ..cidNumber = cid
              ..profileData = jsonEncode({
                ...(_profileJson()..remove('cid_number')),
                'counts': {'following': 2, 'followers': 128, 'items': 48},
              }),
          );
        });
        expect(await const CitizenProfileCache().read(cid), isNull);
        final retained = await UserIsar.instance.read(
          (isar) async =>
              isar.collection<user_store.Profile>().getByCidNumber(cid),
        );
        expect(retained, isNotNull, reason: '损坏缓存读取不得隐式删除事实');
      },
    );
  });

  group('CitizenProfileMediaCache', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('citizen-profile-media-');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('重开数据库并删除临时文件后两种图片仍可恢复，普通读取不联网', () async {
      var requests = 0;
      final reader = MockClient((_) async {
        requests++;
        throw StateError('普通读取不能联网');
      });
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final profile = CitizenProfile.fromJson(
        _profileJson(),
      ).copyWith(bannerKey: 'profile/banner');
      final saved = await cache.rememberSelected(
        profile: profile,
        avatarBytes: _png,
        bannerBytes: _png,
      );
      expect(
        (await const CitizenProfileCache().read(profile.cidNumber!))?.bannerKey,
        'profile/banner',
      );
      final rows = await UserIsar.instance.read(
        (db) => db.collection<user_store.ProfileMedia>().where().findAll(),
      );
      expect(rows, hasLength(2));
      expect(rows.map((r) => r.mediaRole).toSet(), {'avatar', 'banner'});
      for (final row in rows) {
        expect(row.mediaBytes, _png);
      }
      await File(saved.avatarPath!).delete();
      await File(saved.bannerPath!).delete();
      await (await UserIsar.instance.db()).close();
      final restored = await cache.read(profile);
      expect(await File(restored.avatarPath!).readAsBytes(), _png);
      expect(await File(restored.bannerPath!).readAsBytes(), _png);
      await cache.refresh(
        client: reader,
        profile: profile,
        avatarUrl: 'https://example.com/avatar',
        bannerUrl: 'https://example.com/banner',
      );
      expect(requests, 0);
    });

    test('同版本媒体冲突整笔回滚，资料和已有图片不被半更新', () async {
      const profiles = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(
        _profileJson(),
      ).copyWith(bannerKey: 'profile/banner');
      await profiles.writeWithMedia(
        profile,
        avatarBytes: _png,
        bannerBytes: _png,
      );
      await expectLater(
        profiles.writeWithMedia(
          profile.copyWith(displayName: '不得提交'),
          avatarBytes: _png,
          bannerBytes: Uint8List.fromList([..._png, 0]),
        ),
        throwsStateError,
      );
      expect(
        (await profiles.read(profile.cidNumber!))!.displayName,
        profile.displayName,
      );
      final rows = await UserIsar.instance.read(
        (db) => db.collection<user_store.ProfileMedia>().where().findAll(),
      );
      for (final row in rows) {
        expect(row.mediaBytes, _png);
      }
    });

    test('图片损坏拒绝读取且保留记录，不自动下载或清空', () async {
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final profile = CitizenProfile.fromJson(_profileJson());
      await cache.rememberSelected(profile: profile, avatarBytes: _png);
      await UserIsar.instance.writeTxn((db) async {
        final row =
            (await db.collection<user_store.ProfileMedia>().where().findAll())
                .single;
        row.mediaBytes = [...row.mediaBytes]..[0] = 0;
        await db.collection<user_store.ProfileMedia>().put(row);
      });
      await expectLater(cache.read(profile), throwsStateError);
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.ProfileMedia>().count(),
        ),
        1,
      );
    });

    test('图片大小边界和格式错误不改变已有资料', () async {
      const profiles = CitizenProfileCache();
      final profile = CitizenProfile.fromJson(_profileJson());
      await profiles.write(profile);
      for (final input in [
        Uint8List(0),
        Uint8List(512 * 1024 + 1),
        Uint8List.fromList([1, 2, 3]),
      ]) {
        await expectLater(
          profiles.writeWithMedia(
            profile.copyWith(displayName: '不得提交'),
            avatarBytes: input,
          ),
          throwsFormatException,
        );
      }
      expect(
        (await profiles.read(profile.cidNumber!))!.displayName,
        profile.displayName,
      );
      final atLimit = Uint8List(512 * 1024)..setRange(0, _png.length, _png);
      await profiles.writeWithMedia(profile, avatarBytes: atLimit);
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.ProfileMedia>().count(),
        ),
        1,
      );
    });

    test('普通读取不导入或删除旧文件，显式清除才擦除所属目录', () async {
      final profile = CitizenProfile.fromJson(_profileJson());
      final cid = profile.cidNumber!;
      final hash = sha256.convert(utf8.encode(cid)).toString();
      final revision = sha256
          .convert(
            utf8.encode(
              '$cid\u0000avatar\u0000${profile.avatarKey}\u0000${profile.profileAt}',
            ),
          )
          .toString();
      final dir = Directory('${root.path}/user/profile_media/$hash');
      await dir.create(recursive: true);
      final old = File('${dir.path}/avatar_$revision');
      final unknown = File('${dir.path}/avatar_unknown');
      await old.writeAsBytes(_png);
      await unknown.writeAsBytes(_png);
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final result = await cache.read(profile);
      expect(result.avatarPath, isNull);
      expect(await old.readAsBytes(), _png);
      expect(await unknown.exists(), isTrue);
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.ProfileMedia>().count(),
        ),
        0,
      );
      await cache.clearCid(cid);
      expect(await dir.exists(), false);
    });

    test('旧文件为符号链接或损坏时保留来源且不入库', () async {
      final profile = CitizenProfile.fromJson(_profileJson());
      final cid = profile.cidNumber!;
      final hash = sha256.convert(utf8.encode(cid)).toString();
      final revision = sha256
          .convert(
            utf8.encode(
              '$cid\u0000avatar\u0000${profile.avatarKey}\u0000${profile.profileAt}',
            ),
          )
          .toString();
      final dir = Directory('${root.path}/user/profile_media/$hash');
      await dir.create(recursive: true);
      final outside = File('${root.path}/outside');
      await outside.writeAsBytes(_png);
      final link = Link('${dir.path}/avatar_$revision');
      await link.create(outside.path);
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      expect((await cache.read(profile)).avatarPath, isNull);
      expect(await link.exists(), isTrue);
      await link.delete();
      final broken = File(link.path);
      await broken.writeAsBytes([1, 2, 3]);
      expect((await cache.read(profile)).avatarPath, isNull);
      expect(await broken.readAsBytes(), [1, 2, 3]);
      await cache.clearCid(cid);
      expect(await outside.readAsBytes(), _png);
      expect(await dir.exists(), false);
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.ProfileMedia>().count(),
        ),
        0,
      );
    });

    test('清除CID后迟到下载不得写回', () async {
      final entered = Completer<void>();
      final response = Completer<http.Response>();
      final reader = MockClient((_) {
        entered.complete();
        return response.future;
      });
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final profile = CitizenProfile.fromJson(_profileJson());
      final pending = cache.refresh(
        profile: profile,
        avatarUrl: 'https://example.com/avatar',
        bannerUrl: null,
        client: reader,
      );
      final rejected = expectLater(pending, throwsStateError);
      await entered.future;
      await cache.clearCid(profile.cidNumber!);
      response.complete(http.Response.bytes(_png, 200));
      await rejected;
      expect(
        await UserIsar.instance.read(
          (db) => db.collection<user_store.ProfileMedia>().count(),
        ),
        0,
      );
    });

    test('显式下载入库后后续刷新复用本地，拒绝非HTTPS地址', () async {
      var requests = 0;
      final reader = MockClient((_) async {
        requests++;
        return http.Response.bytes(_png, 200);
      });
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final profile = CitizenProfile.fromJson(_profileJson());
      await expectLater(
        cache.refresh(
          profile: profile,
          avatarUrl: 'file:///image',
          bannerUrl: null,
          client: reader,
        ),
        throwsArgumentError,
      );
      for (var i = 0; i < 2; i++) {
        final result = await cache.refresh(
          profile: profile,
          avatarUrl: 'https://example.com/avatar',
          bannerUrl: null,
          client: reader,
        );
        expect(await File(result.avatarPath!).readAsBytes(), _png);
      }
      expect(requests, 1);
    });

    test('用户设置图片后首帧读取本机副本，未设置才返回空让页面使用内置图', () async {
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final profile = CitizenProfile.fromJson(_profileJson());
      final remembered = await cache.rememberSelected(
        profile: profile,
        avatarBytes: Uint8List.fromList(_png),
      );

      expect(remembered.avatarPath, isNotNull);
      expect(await File(remembered.avatarPath!).readAsBytes(), _png);

      final unset = profile.copyWith(
        avatarKey: null,
        profileAt: profile.profileAt + 1,
      );
      expect((await cache.read(unset)).avatarPath, isNull);
    });

    test('新图片下载失败时保留上一张用户图片且不回退内置随机图', () async {
      final profile = CitizenProfile.fromJson(_profileJson());
      final reader = MockClient((_) async => http.Response('failed', 503));
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final previous = await cache.rememberSelected(
        profile: profile,
        avatarBytes: Uint8List.fromList(_png),
      );
      final changed = profile.copyWith(profileAt: profile.profileAt + 1);

      final refreshed = await cache.refresh(
        profile: changed,
        avatarUrl: 'https://example.com/avatar',
        bannerUrl: null,
        client: reader,
      );

      expect(refreshed.avatarPath, previous.avatarPath);
      expect(await File(refreshed.avatarPath!).readAsBytes(), _png);
    });

    test('按 CID 清理不影响其它用户，全量安全擦除删除整个资料媒体域', () async {
      final cache = CitizenProfileMediaCache(
        supportDirectoryProvider: () async => root,
      );
      final first = CitizenProfile.fromJson({
        ..._profileJson(),
        'cid_number': 'CN001-CTZN-000000001-2026',
      });
      final second = CitizenProfile.fromJson({
        ..._profileJson(),
        'cid_number': 'CN001-CTZN-000000002-2026',
      });
      final firstMedia = await cache.rememberSelected(
        profile: first,
        avatarBytes: Uint8List.fromList(_png),
      );
      final secondMedia = await cache.rememberSelected(
        profile: second,
        avatarBytes: Uint8List.fromList(_png),
      );

      await cache.clearCid(first.cidNumber!);
      expect(await File(firstMedia.avatarPath!).exists(), isFalse);
      expect(await File(secondMedia.avatarPath!).exists(), isTrue);

      await UserIsar.instance.closeAndDeleteFromDisk();
      await cache.closeAndDeleteAll();
      expect(await File(secondMedia.avatarPath!).exists(), isFalse);
    });
  });

  group('SquareApiClient profile endpoints', () {
    for (final mode in ['zero', 'wrong-cid', 'not-ok']) {
      test('资料更新200但$mode不能作为R2保存成功', () async {
        final profile = _profileJson(cidNumber: _session().cidNumber);
        if (mode == 'zero') profile['profile_at'] = 0;
        if (mode == 'wrong-cid') {
          profile['cid_number'] = 'CN220-CTZN2-100000001-2026';
        }
        final client = _client(
          MockClient(
            (_) async => _ok({'is_ok': mode != 'not-ok', 'profile': profile}),
          ),
        );
        await expectLater(
          client.updateProfile(session: _session(), displayName: '名字'),
          throwsA(isA<SquareApiException>()),
        );
      });
    }

    test(
      'fetchUserProfile parses the profile and forwards the session',
      () async {
        final session = _session();
        final owner = ServiceUserIdentity(
          cidNumber: _profileCid,
          chainId: session.userIdentity.chainId,
          genesisHash: session.userIdentity.genesisHash,
        );
        var includeOwner = true;
        String? authHeader;
        final client = _client(
          MockClient((request) async {
            authHeader = request.headers['authorization'];
            expect(request.method, 'GET');
            expect(request.url.path, '/api/citizenserve/user/profiles/$_profileCid');
            expect(request.headers['x-mls-proof'], isNotEmpty);
            return _ok({
              'is_ok': true,
              if (includeOwner) 'user': owner.toJson(),
              'profile': {
                ..._profileJson(isFollowing: true),
                'user': owner.toJson(),
              },
            });
          }),
        );

        final profile = await client.fetchUserProfile(
          cidNumber: _profileCid,
          session: session,
        );

        expect(authHeader, 'Bearer tok');
        expect(profile.isFollowing, isTrue);
        expect(profile.userIdentity, owner);
        expect(profile.followers, 128);
        expect(profile.mutualFollowing, 8);
        expect(profile.campaigns, 6);
        expect(profile.videos, 4);
        expect(profile.articles, 12);

        includeOwner = false;
        final unscoped = await client.fetchUserProfile(
          cidNumber: _profileCid,
          session: session,
        );
        expect(unscoped.userIdentity, isNull);
      },
    );

    test(
      'fetchAuthorPosts filters by category and returns the cursor',
      () async {
        Uri? seen;
        final client = _client(
          MockClient((request) async {
            seen = request.url;
            expect(request.method, 'GET');
            expect(request.headers['authorization'], 'Bearer tok');
            expect(request.headers['x-mls-proof'], isNotEmpty);
            return _ok({
              'is_ok': true,
              'items': [
                {
                  'post_id': 'c1',
                  'post_visibility': 'public',
                  'account_id': _owner,
                  'post_category': 'campaign',
                  'post_type': 'document',
                  'post_excerpt': '竞选宣言',
                  'created_at': 300,
                },
              ],
              'next_cursor': '300',
            });
          }),
        );

        final page = await client.fetchAuthorPosts(
          cidNumber: _profileCid,
          postCategory: SquarePostCategory.campaign,
          limit: 2,
          session: _session(),
        );

        expect(seen!.path, '/api/citizenserve/8964/posts');
        expect(seen!.queryParameters['cid_number'], _profileCid);
        expect(seen!.queryParameters['post_category'], 'campaign');
        expect(seen!.queryParameters['limit'], '2');
        expect(page.posts.single.postId, 'c1');
        expect(page.posts.single.postCategory, SquarePostCategory.campaign);
        expect(page.nextCursor, '300');
      },
    );

    test('fetchAuthorPosts parses post_type and title for articles', () async {
      final client = _client(
        MockClient((request) async {
          return _ok({
            'is_ok': true,
            'items': [
              {
                'post_id': 'a1',
                'post_visibility': 'public',
                'account_id': _owner,
                'post_category': 'normal',
                'post_type': 'article',
                'post_title': '我的文章',
                'post_excerpt': '正文摘要',
                'created_at': 100,
                'media_items': [
                  {
                    'media_kind': 'image',
                    'url': 'https://media.test/cover.jpg',
                  },
                ],
              },
            ],
            'next_cursor': null,
          });
        }),
      );

      final page = await client.fetchAuthorPosts(
        cidNumber: _profileCid,
        session: _session(),
      );
      final post = page.posts.single;

      expect(post.postType, SquarePostType.article);
      expect(post.title, '我的文章');
    });

    test('fetchAuthorPosts sends post_type query', () async {
      Uri? seen;
      final client = _client(
        MockClient((request) async {
          seen = request.url;
          expect(request.method, 'GET');
          expect(request.headers['authorization'], 'Bearer tok');
          expect(request.headers['x-mls-proof'], isNotEmpty);
          return _ok({'is_ok': true, 'items': [], 'next_cursor': null});
        }),
      );

      await client.fetchAuthorPosts(
        cidNumber: _profileCid,
        postType: SquarePostType.article,
        session: _session(),
      );

      expect(seen!.queryParameters['post_type'], 'article');
    });

    test(
      'fetchFollows sends the mutual_following query without local intersection',
      () async {
        Uri? seen;
        final client = _client(
          MockClient((request) async {
            seen = request.url;
            expect(request.method, 'GET');
            expect(request.headers['authorization'], 'Bearer tok');
            expect(request.headers['x-mls-proof'], isNotEmpty);
            return _ok({'is_ok': true, 'items': [], 'next_cursor': null});
          }),
        );

        await client.fetchFollows(
          cidNumber: 'CN001-CTZN-000000001-2026',
          type: 'mutual_following',
          session: _session(),
        );

        expect(seen!.queryParameters['type'], 'mutual_following');
      },
    );

    test('解析资料对象键同时返回用途和内容哈希', () {
      final client = _client(MockClient((_) async => http.Response('', 200)));
      addTearDown(client.close);
      final asset = client.resolveProfileMedia(
        'i/$_profileCid/banner/$_photoHash',
      );
      expect(asset.kind, 'banner');
      expect(asset.hash, _photoHash);
      expect(
        asset.url,
        'https://example.com/api/citizenserve/user/profiles/$_profileCid/assets/banner',
      );
    });

    test(
      'updateProfile PUTs only the provided fields and image hashes',
      () async {
        String? method;
        Map<String, dynamic>? body;
        final client = _client(
          MockClient((request) async {
            method = request.method;
            expect(request.url.path, '/api/citizenserve/user/profile');
            expect(request.headers['authorization'], 'Bearer tok');
            expect(request.headers['x-mls-proof'], isNotEmpty);
            body = jsonDecode(request.body) as Map<String, dynamic>;
            return _ok({
              'is_ok': true,
              'profile': _profileJson(
                displayName: '新名字',
                cidNumber: _session().cidNumber,
              ),
            });
          }),
        );

        final updated = await client.updateProfile(
          session: _session(),
          displayName: '新名字',
          avatarHash: _photoHash,
          bannerHash: _photoHash,
        );

        expect(method, 'PUT');
        expect(body, {
          'display_name': '新名字',
          'avatar_hash': _photoHash,
          'banner_hash': _photoHash,
        });
        expect(updated.displayName, '新名字');
        expect(updated.cidNumber, _session().cidNumber);
        expect(updated.profileAt, greaterThan(0));
      },
    );
  });
}

// 真实StreamedResponse用于观察签名完成后正文迟到，不把它退化为已聚合Response。 / The real StreamedResponse is used to observe that the text is late after the signature is completed, and does not degrade it to an aggregated Response.
final class _ProfileStreamClient extends http.BaseClient {
  _ProfileStreamClient(this.body);
  final Stream<List<int>> body;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(body, 200, headers: {'content-type': 'image/png'});
}

// 验证资料图片WebP成品、授权对象键及上传失败。 / Verification data picture WebP finished product, authorized object key and upload failure.

// 受保护请求在本地预检后使用当前会话的设备请求签名器； / The protected request uses the device of the current session to request the signer after local pre-inspection;
// 测试用固定假签名占位，MockClient 不校验签名头。 / The test uses a fixed fake signature to occupy the place, and MockClient does not proofread the signature verification name.
SquareSession _assetSession() => SquareSession(
  deviceId: testMlsDeviceId,
  sessionToken: 'tok',
  userIdentity: ServiceUserIdentity(
    cidNumber: "CN220-CTZN2-198805200-2026",
    chainId: 'fixture-chain',
    genesisHash:
        '0x0000000000000000000000000000000000000000000000000000000000000000',
  ),

  accountId:
      '0xcccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
  expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  authenticateRequest: fakeMlsRequestHeaders,
);

void suite101() {
  test('资料先压WebP，远端哈希和本地回执使用同份成品字节', () async {
    final session = _assetSession(),
        compressed = Uint8List.fromList(List.filled(100, 7));
    final key = 'i/${session.cidNumber}/avatar/${sha256.convert(compressed)}';
    MembershipAccess.resourceGate.observe('https://example.com', session, {
      'gate': preflightGateFixture(session),
    });
    var compression = 0, requests = 0;
    final client = SquareApiClient(
      baseUrl: 'https://example.com/api/citizenserve',
      httpClient: MockClient((request) async {
        requests++;
        if (request.method == 'POST') {
          final value = jsonDecode(request.body) as Map;
          expect(
            value.keys,
            unorderedEquals([
              'upload_kind',
              'content_type',
              'byte_size',
              'content_hash',
            ]),
          );
          expect(value['upload_kind'], 'avatar');
          expect(value['content_type'], 'image/webp');
          expect(value['byte_size'], 100);
          expect(value['content_hash'], sha256.convert(compressed).toString());
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'object_key': key,
              'upload_id': 'spa_test',
              'expires_at': DateTime.now().millisecondsSinceEpoch + 60000,
              'http_method': 'PUT',
              'upload_url': '/api/citizenserve/user/profile/assets/spa_test',
            }),
            200,
          );
        }
        expect(request.bodyBytes, compressed);
        return http.Response(
          jsonEncode({'is_ok': true, 'object_key': key}),
          200,
        );
      }),
    );
    addTearDown(client.close);
    final service = ProfileAssetService(
      client: client,
      compress: (bytes, w, h, q) async {
        compression++;
        expect(bytes.length, 1000);
        return compressed;
      },
    );
    final result = await service.upload(
      session: session,
      uploadKind: 'avatar',
      bytes: Uint8List(1000),
      contentType: 'image/jpeg',
    );
    expect(compression, 1);
    expect(requests, 2);
    expect(result.bytes, compressed);
    expect(result.contentHash, sha256.convert(compressed).toString());
  });

  TestCitizenSdkHarness();
  setUp(() {
    final session = _assetSession();
    MembershipAccess.resourceGate.observe('https://example.com', session, {
      'gate': preflightGateFixture(session),
    });
  });
  test('uploads bytes and confirms the authorized object key', () async {
    final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    final sha = sha256.convert(bytes).toString();
    final key = 'i/${_assetSession().cidNumber}/avatar/$sha';
    Map<String, dynamic>? prepareBody;
    String? putAuth;
    List<int>? putBody;

    final client = SquareApiClient(
      baseUrl: 'https://example.com/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/citizenserve/user/profile/assets') {
          prepareBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'object_key': key,
              'upload_id': 'spa_test',
              'expires_at': DateTime.now().millisecondsSinceEpoch + 60000,
              'http_method': 'PUT',
              'upload_url': '/api/citizenserve/user/profile/assets/spa_test',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        putAuth = request.headers['authorization'];
        putBody = request.bodyBytes;
        return http.Response(
          jsonEncode({'is_ok': true, 'object_key': key}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final result = await ProfileAssetService(client: client).upload(
      session: _assetSession(),
      uploadKind: 'avatar',
      bytes: bytes,
      contentType: 'image/webp',
    );

    expect(result.contentHash, sha);
    expect(prepareBody!['content_hash'], sha);
    expect(prepareBody!['content_type'], 'image/webp');
    expect(prepareBody!['byte_size'], 5);
    expect(putBody, bytes);
    expect(putAuth, 'Bearer tok');
  });

  test('throws when the upload PUT fails', () async {
    final client = SquareApiClient(
      baseUrl: 'https://example.com/api/citizenserve',
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/citizenserve/user/profile/assets') {
          return http.Response(
            jsonEncode({
              'is_ok': true,
              'object_key':
                  'i/${_assetSession().cidNumber}/avatar/${sha256.convert([1])}',
              'upload_id': 'spa_failure',
              'expires_at': DateTime.now().millisecondsSinceEpoch + 60000,
              'http_method': 'PUT',
              'upload_url': '/api/citizenserve/user/profile/assets/spa_failure',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        expect(request.method, 'PUT');
        expect(request.url.path, '/api/citizenserve/user/profile/assets/spa_failure');
        return http.Response('nope', 500);
      }),
    );

    await expectLater(
      ProfileAssetService(client: client).upload(
        session: _assetSession(),
        uploadKind: 'avatar',
        bytes: Uint8List.fromList([1]),
        contentType: 'image/webp',
      ),
      throwsA(isA<SquareApiException>()),
    );
  });
}

// 验证资料编辑与提交。 / Verify the editing and submission of materials.

// 验证签名长度与输入法、按保存建会话及已确认上传恢复。 / Verify the signature length and input method, press save to build a session and confirm the upload recovery.

class _FakeProfileCache extends CitizenProfileCache {
  bool failNext = false;
  bool wrote = false;
  int attempts = 0;
  @override
  Future<CitizenProfile> finishUpdate(String cidNumber) async {
    attempts++;
    if (failNext) {
      failNext = false;
      throw StateError('本地写入失败');
    }
    final profile = await super.finishUpdate(cidNumber);
    wrote = true;
    return profile;
  }
}

class _NoReadSession extends FakeSessionProvider {
  _NoReadSession() : super(null);
  int calls = 0;
  @override
  Future<SquareSession?> ensureSession() async {
    calls++;
    return null;
  }
}

Widget _wrap(
  FakeProfileApi api, {
  SquareSessionProvider? sessionProvider,
  _FakeProfileCache? cache,
  ProfileAssetService? assetService,
}) {
  return TestLanguageApp(
    home: CitizenProfileEditPage(
      cidNumber: sampleProfile().cidNumber!,
      initialProfile: sampleProfile(displayName: '旧名', profileBio: '旧签名'),
      api: api,
      cache: cache ?? _FakeProfileCache(),
      assetService: assetService,
      sessionProvider:
          sessionProvider ??
          FakeSessionProvider(
            SquareSession(
              deviceId: testMlsDeviceId,
              sessionToken: 'test',
              userIdentity: ServiceUserIdentity(
                cidNumber: sampleProfile().cidNumber!,
                chainId: 'fixture-chain',
                genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
              ),

              accountId: kOwner,
              expiresAt: 4102444800000,
            ),
          ),
    ),
  );
}

// 保存要等待真实数据库事务完成；虚拟时钟的settle不能推进原生IO。 / Save and wait for the real database transaction to be completed; the settle of the virtual clock cannot advance the native IO.
Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.text('保存'));
  await tester.pump();
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  expect(find.byType(CircularProgressIndicator), findsNothing);
  await tester.pumpAndSettle();
}

void profileEditTests() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  // Isar使用真实异步IO；在Widget虚拟时钟启动前打开数据库，避免把未完成的打开任务带入tearDown。 / Isar uses real asynchronous IO; opens the database before the Widget virtual clock starts to avoid bringing unfinished opening tasks into tearDown.
  setUp(() async {
    await UserIsar.instance.db();
  });
  for (final entry in <String, String>{
    '中文': '中' * 160,
    '英文': 'a' * 160,
    '普通表情': '😀' * 80,
    '组合字符': 'e\u0301' * 80,
  }.entries) {
    testWidgets('签名${entry.key}按UTF16到160完整保存', (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_wrap(api));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, entry.value);
      await tester.pump();
      expect(find.text('160/160'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        entry.value,
      );
      await _save(tester);
      expect(api.lastUpdate?['profile_bio'], entry.value);
    });
  }
  for (final entry in <String, String>{
    '中文粘贴': '中' * 161,
    '普通表情': '😀' * 81,
    '家庭组合表情': '👨‍👩‍👧‍👦' * 15,
  }.entries) {
    testWidgets('签名${entry.key}超限保留完整输入且零会话和写请求', (tester) async {
      final sessions = _NoReadSession();
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_wrap(api, sessionProvider: sessions));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, entry.value);
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(field.controller!.text, entry.value);
      expect(find.text('${entry.value.length}/160'), findsOneWidget);
      expect(field.decoration!.errorText, '个性签名长度超过160，请缩短后保存');
      await _save(tester);
      expect(sessions.calls, 0);
      expect(api.lastUpdate, isNull);
      await tester.enterText(find.byType(TextField).last, '恢复正常');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byType(TextField).last)
            .decoration!
            .errorText,
        isNull,
      );
    });
  }
  testWidgets('签名中文输入法跨长度边界不改写组合区和光标', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final sessions = _NoReadSession();
    await tester.pumpWidget(_wrap(api, sessionProvider: sessions));
    await tester.pumpAndSettle();
    final input = find.byType(TextField).last;
    await tester.showKeyboard(input);
    final composing = TextEditingValue(
      text: '${'中' * 158}pin',
      selection: const TextSelection.collapsed(offset: 161),
      composing: const TextRange(start: 158, end: 161),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.value, composing);
    expect(find.text('161/160'), findsOneWidget);
    final committed = TextEditingValue(
      text: '${'中' * 158}拼',
      selection: const TextSelection.collapsed(offset: 159),
    );
    tester.testTextInput.updateEditingValue(committed);
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.value, committed);
    expect(find.text('159/160'), findsOneWidget);
    expect(tester.widget<TextField>(input).decoration!.errorText, isNull);
    expect(sessions.calls, 0);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('编辑页仅查看和输入不建立会话，点击保存才请求一次', (tester) async {
    final session = _NoReadSession();
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(_wrap(api, sessionProvider: session));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '本地输入');
    await tester.pump();
    expect(session.calls, 0);
    expect(api.lastUpdate, isNull);
    await _save(tester);
    expect(session.calls, 1);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('远端返回版本0不关闭页面或显示已保存', (tester) async {
    final api = FakeProfileApi(sampleProfile().copyWith(profileAt: 0));
    final cache = _FakeProfileCache();
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(cache.wrote, isFalse);
    expect(cache.attempts, 0);
    expect(find.text('保存未完成，点击保存可恢复上次修改'), findsOneWidget);
    expect(find.text('远端已保存，本机收尾未完成，点击保存可恢复'), findsNothing);
  });

  testWidgets('重新打开已确认任务必须先核对云端，取消恢复不重传', (tester) async {
    final cache = _FakeProfileCache();
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '旧签名'},
      );
      await cache.confirmUpdate(
        sampleProfile(displayName: '旧名', profileBio: '旧签名'),
      );
    });
    final api = FakeProfileApi(sampleProfile().copyWith(profileAt: 0));
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _openResume(tester);
    expect(api.calls, 1);
    expect(cache.attempts, 0);
    expect(api.lastUpdate, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(api.lastUpdate, isNull);
  });

  testWidgets('云端资料缺失时确认恢复，原头像和背景先重传再提交', (tester) async {
    final cache = _FakeProfileCache();
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    final hash = sha256.convert(png).toString();
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {
          'display_name': '旧名',
          'profile_bio': '旧签名',
          'avatar_hash': hash,
          'banner_hash': hash,
        },
        avatarBytes: png,
        bannerBytes: png,
      );
      await cache.confirmUpdate(
        sampleProfile(
          displayName: '旧名',
          profileBio: '旧签名',
          avatarKey: 'i/${sampleProfile().cidNumber}/avatar/$hash',
          bannerKey: 'i/${sampleProfile().cidNumber}/banner/$hash',
        ),
      );
    });
    final api = _MissingRemoteApi(sampleProfile());
    final assets = _RestoreAssets(api);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _openResume(tester);
    await tester.tap(find.text('继续保存'));
    await tester.pump();
    for (var n = 0; n < 100 && !cache.wrote; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(assets.roles, ['avatar', 'banner']);
    expect(api.lastUpdate!['avatar_hash'], hash);
    expect(api.lastUpdate!['banner_hash'], hash);
    expect(cache.wrote, isTrue);
  });

  testWidgets('恢复原图片摘要不符时禁止提交资料', (tester) async {
    final cache = _FakeProfileCache();
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aWQAAAABJRU5ErkJggg==',
    );
    await tester.runAsync(
      () => cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {
          'display_name': '旧名',
          'avatar_hash': sha256.convert(png).toString(),
        },
        avatarBytes: png,
      ),
    );
    final api = _MissingRemoteApi(sampleProfile());
    final assets = _RestoreAssets(api, mismatch: true);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _openResume(tester);
    await tester.tap(find.text('继续保存'));
    await tester.pumpAndSettle();
    expect(find.text('恢复图片内容与原修改不一致'), findsOneWidget);
    expect(api.lastUpdate, isNull);
    expect(cache.attempts, 0);
  });

  testWidgets('重开已确认任务云端仍匹配时不再上传或提交', (tester) async {
    final cache = _FakeProfileCache();
    final profile = sampleProfile(displayName: '旧名', profileBio: '旧签名');
    await tester.runAsync(() async {
      await cache.prepareUpdate(
        profile.cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '旧签名'},
      );
      await cache.confirmUpdate(profile);
    });
    final api = FakeProfileApi(profile);
    final assets = _RestoreAssets(api);
    await tester.pumpWidget(_wrap(api, cache: cache, assetService: assets));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(api.calls, 1);
    expect(api.lastUpdate, isNull);
    expect(assets.roles, isEmpty);
    expect(cache.wrote, isTrue);
  });

  testWidgets('远端成功而本地失败保留页面，再次保存只重试本地', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final cache = _FakeProfileCache()..failNext = true;
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await _save(tester);
    expect(api.lastUpdate, isNotNull);
    expect(find.text('远端已保存，本机收尾未完成，点击保存可恢复'), findsOneWidget);
    expect(cache.attempts, 1);
    api.lastUpdate = null;
    // 已确认远端结果优先本机收尾，当前输入超限不能触发再次PUT或丢失原确认。 / Prioritize local completion of a confirmed remote result; current input exceeding limits must not cause another PUT or discard the original confirmation.
    await tester.enterText(find.byType(TextField).last, '😀' * 81);
    await _save(tester);
    expect(cache.attempts, 2);
    expect(cache.wrote, isTrue);
    expect(api.lastUpdate, isNull);
  });

  testWidgets('准备请求恢复也在本地拒绝超限正文且不重放PUT', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    final cache = _FakeProfileCache();
    await tester.runAsync(
      () => cache.prepareUpdate(
        sampleProfile().cidNumber!,
        request: {'display_name': '旧名', 'profile_bio': '😀' * 81},
      ),
    );
    await tester.pumpWidget(_wrap(api, cache: cache));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) break;
    }
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('继续保存'));
    await tester.pumpAndSettle();
    expect(find.text('个性签名长度超过160，请缩短后保存'), findsOneWidget);
    expect(api.lastUpdate, isNull);
    expect(cache.attempts, 0);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('prefills display name and bio from the profile', (tester) async {
    await tester.pumpWidget(_wrap(FakeProfileApi(sampleProfile())));
    await tester.pumpAndSettle();

    expect(find.text('旧名'), findsOneWidget);
    expect(find.text('旧签名'), findsOneWidget);
  });

  testWidgets('saving sends the edited fields to the api', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), '新名');
    await tester.enterText(find.byType(TextField).at(1), '新签名');
    await _save(tester);

    expect(api.lastUpdate, {'display_name': '新名', 'profile_bio': '新签名'});
  });

  testWidgets('save without a hot wallet shows guidance and skips the call', (
    tester,
  ) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      _wrap(api, sessionProvider: FakeSessionProvider(null)),
    );
    await tester.pumpAndSettle();

    await _save(tester);

    expect(api.lastUpdate, isNull);
    expect(find.text('请先在「我的 → 我的钱包」创建热钱包'), findsOneWidget);
  });
}

Future<void> _openResume(WidgetTester tester) async {
  await tester.tap(find.text('保存'));
  for (var n = 0; n < 100 && find.byType(AlertDialog).evaluate().isEmpty; n++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(find.byType(AlertDialog), findsOneWidget);
}

class _RestoreAssets extends ProfileAssetService {
  _RestoreAssets(this.api, {this.mismatch = false});
  final bool mismatch;
  final FakeProfileApi api;
  final roles = <String>[];
  @override
  Future<ProfileAssetResult> upload({
    required SquareSession session,
    required String uploadKind,
    required Uint8List bytes,
    required String contentType,
  }) async {
    expect(api.lastUpdate, isNull, reason: '必须先完成图片上传再提交资料');
    expect(contentType, 'image/webp');
    roles.add(uploadKind);
    return ProfileAssetResult(
      contentHash: mismatch ? '0' * 64 : sha256.convert(bytes).toString(),
      bytes: bytes,
    );
  }
}

class _MissingRemoteApi extends FakeProfileApi {
  _MissingRemoteApi(super.result);
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    return result.copyWith(profileAt: 0);
  }
}

// 验证动态分类及关系列表。 / Verify the dynamic classification and relationship list.

void profileListTests() {
  MembershipHost.current = const UserMembershipHost();
  group('profile_posts_tab_test', suite107);
  group('follows_list_page_test', suite99);
}

// 验证主页分类、作者分页、媒体呈现及会话故障准确区分。 / Verify the accurate distinction between homepage classification, author paging, media presentation and session failure.

Widget _page(
  FakeProfileApi api, {
  bool withSession = true,
  bool isSelf = false,
  SquareSessionProvider? sessionProvider,
}) {
  final app = TestLanguageApp(
    home: UserProfilePage(
      profileContent: SquareProfileContent.new,
      cidNumber: isSelf ? fakeSession().cidNumber : api.result.cidNumber!,
      isSelf: isSelf,
      api: api,
      cache: FakeProfileCache(),
      sessionProvider: sessionProvider ??
          FakeSessionProvider(
            withSession ? fakeSession() : null,
            citizenId: fakeSession().cidNumber,
          ),
      subscriptionService: _NullSubscriptionService(),
    ),
  );
  if (!isSelf) return app;
  final viewer = fakeSession();
  return Provider<CurrentUserContext>.value(
    value: _ProfileTestUser()
      ..cidNumber = viewer.cidNumber
      ..ownerAccountId = viewer.accountId,
    child: app,
  );
}

class _NullSubscriptionService implements SubscriptionService {
  @override
  Future<void> requireSquareAccess(SquareSession session) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DelayedSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  final Completer<SquareSession?> completer = Completer<SquareSession?>();
  int calls = 0;

  @override
  Future<SquareSession?> ensureSession() {
    calls++;
    return completer.future;
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await ensureSession();
    return session == null
        ? const SquareSessionResolution(SquareSessionStatus.noWallet)
        : SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RefreshingSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  int refreshCalls = 0;

  SquareSession _session(String token) => SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: token,
    userIdentity: ServiceUserIdentity(
      cidNumber: fakeSession().cidNumber,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),

    accountId: kOwner,
    expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
  );

  @override
  Future<SquareSession?> ensureSession() async => _session('stale-token');

  @override
  Future<SquareSession?> refreshSession() async {
    refreshCalls++;
    return _session('fresh-token');
  }

  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    final session = await (refresh ? refreshSession() : ensureSession());
    return SquareSessionResolution(SquareSessionStatus.ready, session: session);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdentityUnavailableSessionProvider implements SquareSessionProvider {
  @override
  Future<String?> currentCitizenId() async => fakeSession().cidNumber;
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async =>
      const SquareSessionResolution(SquareSessionStatus.identityUnavailable);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingAuthorPostsApi extends FakeProfileApi {
  _PendingAuthorPostsApi() : super(sampleProfile());

  final Completer<({List<SquarePost> posts, String? nextCursor})> completer =
      Completer();

  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) => completer.future;
}

SquareLocalPost _localPost({
  String postId = 'local-1',
  String text = '本机保留的正文',
}) {
  final bytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'schema': SquarePostStore.manifestSchema,
        'cid_number': fakeSession().cidNumber,
        'post_type': 'document',
        'text': text,
        'media_items': [
          {
            'media_kind': 'image',
            'file_name': 'photo.jpg',
            'byte_size': 123,
            'body_hash': 'a' * 64,
            'pixel_width': 100,
            'pixel_height': 100,
          },
        ],
      }),
    ),
  );
  return SquareLocalPost(
    postId: postId,
    cidNumber: fakeSession().cidNumber,
    accountId: kOwner,
    postCategory: 'normal',
    postType: 'document',
    manifestBytes: bytes,
    contentHash: sha256.convert(bytes).toString(),
    owner: fakeSession().userIdentity,
    receiptId: 'receipt-1',
    chainBlock: 88,
    publishedAt: 1700000000000,
    postState: SquarePostStore.publishedState,
  );
}

void suite107() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useIsolatedIsar();
  // Isar使用真实异步IO；在Widget虚拟时钟启动前打开数据库，避免把未完成的打开任务带入tearDown。 / Isar uses real asynchronous IO; opens the database before the Widget virtual clock starts to avoid bringing unfinished opening tasks into tearDown.
  setUp(() async {
    await UserIsar.instance.db();
    await SocialIsar.instance.db();
  });
  testWidgets('主页鉴权和帖子使用同一个注入客户端', (tester) async {
    final requests = <Uri>[];
    final profileJson = _profileJson()..['avatar_key'] = null;
    final profile = CitizenProfile.fromJson(profileJson);
    final client = SquareApiClient(
      baseUrl: 'https://profile.test/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        expect(request.headers['authorization'], 'Bearer tok');
        expect(request.headers['x-mls-proof'], isNotEmpty);
        if (request.url.path == '/api/citizenserve/user/profiles/$_profileCid/access') {
          return _ok({'is_ok': true});
        }
        if (request.url.path == '/api/citizenserve/user/profiles/$_profileCid') {
          return _ok({'is_ok': true, 'profile': profileJson});
        }
        expect(request.url.path, '/api/citizenserve/8964/posts');
        expect(request.url.queryParameters['cid_number'], _profileCid);
        expect(request.url.queryParameters['post_type'], 'document');
        return _ok({
          'is_ok': true,
          'items': [
            {
              'post_id': 'custom-profile-post',
              'cid_number': _profileCid,
              'account_id': _owner,
              'post_category': 'normal',
              'post_type': 'document',
              'post_visibility': 'public',
              'post_excerpt': '来自资料客户端的帖子',
            },
          ],
          'next_cursor': null,
        });
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: _profileCid,
            isSelf: false,
            api: CitizenProfileApi(client: client),
            cache: FakeProfileCache(profile),
            sessionProvider: FakeSessionProvider(_session()),
            subscriptionService: _NullSubscriptionService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    // 刷新会读真实隔离库，先让 I/O 完成，再推进帖子页的帧和断言。
    final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    await tester.runAsync(() => refresh.onRefresh().timeout(const Duration(seconds: 5)));
    for (var attempt = 0; attempt < 200 &&
        find.text('来自资料客户端的帖子').evaluate().isEmpty; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(requests.map((uri) => uri.origin).toSet(), {'https://profile.test'});
    expect(
      requests.map((uri) => uri.path),
      containsAllInOrder([
        '/api/citizenserve/user/profiles/$_profileCid',
        '/api/citizenserve/8964/posts',
      ]),
    );
    expect(find.text('来自资料客户端的帖子'), findsOneWidget);
  });

  testWidgets('主页帖子未返回时直接显示内容区域且不使用整页转圈', (tester) async {
    final api = _PendingAuthorPostsApi();
    await tester.pumpWidget(_page(api, isSelf: false));
    await tester.pumpAndSettle();
    expect(api.calls, 0);
    unawaited(tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh());
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('profile-tab-posts')),
      findsOneWidget,
    );
    expect(find.text('正在读取内容'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('profile-posts-load-progress')),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);

    api.completer.complete((posts: const <SquarePost>[], nextCursor: null));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('profile-posts-load-progress')),
      findsNothing,
    );
  });
  testWidgets('posts tab renders normal author posts', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'n1', text: '普通帖子内容')],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    expect(find.text('普通帖子内容'), findsOneWidget);
  });

  testWidgets('campaign tab filters to campaign posts', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [
        samplePost(id: 'n1', text: '普通内容'),
        samplePost(
          id: 'c1',
          text: '竞选宣言内容',
          category: SquarePostCategory.campaign,
        ),
      ],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('profile-tab-campaign')),
    );
    await tester.pumpAndSettle();

    expect(find.text('竞选宣言内容'), findsOneWidget);
    expect(find.text('普通内容'), findsNothing);
  });

  testWidgets(
    'videos tab requests video posts before pagination and renders tiles',
    (tester) async {
      final api = FakeProfileApi(
        sampleProfile(),
        authorPosts: [
          samplePost(
            id: 'v1',
            postType: SquarePostType.video,
            media: const [
              SquareMediaItem(mediaKind: SquareMediaKind.video, url: ''),
            ],
          ),
        ],
      );
      await tester.pumpWidget(_page(api));
      await tester.pumpAndSettle();
      await _queryProfile(tester);

      await tester.tap(
        find.byKey(const ValueKey<String>('profile-tab-videos')),
      );
      await tester.pumpAndSettle();

      expect(api.authorPostTypes.last, SquarePostType.video);
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsWidgets);
    },
  );

  testWidgets('articles tab renders article cards with title', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [
        samplePost(
          id: 'a1',
          postType: SquarePostType.article,
          title: '我的第一篇文章',
          text: '正文内容',
        ),
      ],
    );
    await tester.pumpWidget(_page(api));
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('profile-tab-articles')),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的第一篇文章'), findsOneWidget);
  });

  testWidgets(
    'posts tab includes text and images but excludes articles and videos',
    (tester) async {
      final api = FakeProfileApi(
        sampleProfile(),
        authorPosts: [
          samplePost(id: 'n1', text: '普通帖子正文'),
          samplePost(
            id: 'v1',
            text: '视频配文',
            postType: SquarePostType.video,
            media: const [
              SquareMediaItem(mediaKind: SquareMediaKind.video, url: ''),
            ],
          ),
          samplePost(
            id: 'a1',
            postType: SquarePostType.article,
            title: '文章标题',
            text: '文章正文',
          ),
        ],
      );
      await tester.pumpWidget(_page(api));
      await tester.pumpAndSettle();
      await _queryProfile(tester);

      expect(find.text('普通帖子正文'), findsOneWidget);
      expect(find.text('视频配文'), findsNothing);
      expect(find.text('文章正文'), findsNothing);
      expect(api.authorPostTypes.first, SquarePostType.document);
    },
  );

  testWidgets('empty posts tab shows the empty label', (tester) async {
    await tester.pumpWidget(_page(FakeProfileApi(sampleProfile())));
    await tester.pumpAndSettle();

    await _queryProfile(tester);
    expect(find.text('暂无公文内容，请在广场发布'), findsOneWidget);
  });

  testWidgets('本人主页只读本地正文，缺失媒体不推断云端删除', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, isSelf: true));
    await tester.pumpAndSettle();
    for (var i = 0; i < 30 && find.text('本地尚未保存媒体').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    expect(find.text('本机保留的正文'), findsOneWidget);
    expect(find.text('本地尚未保存媒体'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
  });

  testWidgets('本人主页无法建立会话时仍从 CID 本地副本展示正文', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, withSession: false, isSelf: true));
    await tester.pumpAndSettle();
    for (var i = 0; i < 30 && find.text('本地尚未保存媒体').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    expect(api.localPostCalls, 1);
    expect(find.text('本机保留的正文'), findsOneWidget);
    expect(find.text('本地尚未保存媒体'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('无会话的他人主页禁止读取本机本人副本', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost()],
      throwOnAuthorPosts: true,
    );

    await tester.pumpWidget(_page(api, withSession: false, isSelf: false));
    await tester.pumpAndSettle();

    expect(api.localPostCalls, 0);
    expect(api.authorPostCalls, 0);
    await _queryProfile(tester);
    expect(find.text('本机保留的正文'), findsNothing);
    expect(find.text('内容加载失败，请下拉刷新'), findsOneWidget);
    expect(find.text('请先添加钱包账户'), findsNothing);
    expect(find.text('需要钱包账户才能浏览主页'), findsNothing);
  });

  // 中文注释：本地钱包仍存在时，后端投影故障不能降级成“需要钱包账户”。 / Chinese note: When the local wallet still exists, the back-end projection failure cannot be downgraded to "wallet account required".
  testWidgets('身份投影不可用时主页不得误报需要钱包账户', (tester) async {
    final api = FakeProfileApi(sampleProfile(), throwOnAuthorPosts: true);

    await tester.pumpWidget(
      _page(
        api,
        isSelf: false,
        sessionProvider: _IdentityUnavailableSessionProvider(),
      ),
    );
    await tester.pumpAndSettle();

    await _queryProfile(tester);
    expect(find.text('内容加载失败，请下拉刷新'), findsOneWidget);
    expect(find.text('请先添加钱包账户'), findsNothing);
    expect(find.text('需要钱包账户才能浏览主页'), findsNothing);
  });

  testWidgets('主动查询等待会话，Session 到达后才加载当前帖子 Tab', (tester) async {
    final provider = _DelayedSessionProvider();
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'ready', text: '会话就绪后自动出现')],
    );

    await tester.pumpWidget(_page(api, sessionProvider: provider));
    await tester.pumpAndSettle();
    expect(provider.calls, 0);
    unawaited(tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh());
    await tester.pump();
    expect(provider.calls, 1);
    expect(api.authorPostCalls, 0);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);

    provider.completer.complete(fakeSession());
    await tester.pumpAndSettle();

    expect(api.authorPostCalls, 1);
    expect(find.text('会话就绪后自动出现'), findsOneWidget);
  });

  testWidgets('帖子请求 401 时只刷新一次 Session 并自动恢复', (tester) async {
    final provider = _RefreshingSessionProvider();
    final api = FakeProfileApi(
      sampleProfile(),
      authorPosts: [samplePost(id: 'retried', text: '刷新会话后出现')],
      unauthorizedAuthorPosts: 1,
    );

    await tester.pumpWidget(_page(api, sessionProvider: provider));
    await tester.pumpAndSettle();
    expect(provider.refreshCalls, 0);
    await _queryProfile(tester);

    expect(provider.refreshCalls, 1);
    expect(api.authorPostCalls, 2);
    expect(api.authorPostSessions.last?.sessionToken, 'fresh-token');
    expect(find.text('刷新会话后出现'), findsOneWidget);
    expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
  });

  testWidgets('本人页面普通进入不调用Worker覆盖本地展示', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(),
      localPosts: [_localPost(text: '本地旧展示')],
      authorPosts: [samplePost(id: 'local-1', text: 'Worker 最新展示')],
    );

    await tester.pumpWidget(_page(api, isSelf: true));
    await tester.pumpAndSettle();

    expect(api.authorPostCalls, 0);
    expect(find.text('Worker 最新展示'), findsNothing);
    expect(find.text('本地旧展示'), findsOneWidget);
  });

  for (final isSelf in [true, false]) {
    testWidgets('视频空态区分本人本地副本与他人远端列表：$isSelf', (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(_page(api, isSelf: isSelf));
      await tester.pumpAndSettle();
      if (!isSelf) await _queryProfile(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('profile-tab-videos')),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无视频内容，请在广场发布'), findsOneWidget);
      if (isSelf) expect(api.authorPostCalls, 0);
    });
  }
}

// 验证关系列表结构、互关查询及缺资料的稳定展示。 / Verify the stable display of relationship list structure, mutual inquiry and missing information.

class _PendingFollowsApi extends FakeProfileApi {
  _PendingFollowsApi() : super(sampleProfile());

  final Completer<({List<SquareFollowEntry> entries, String? nextCursor})>
  completer = Completer();

  @override
  Future<({List<SquareFollowEntry> entries, String? nextCursor})> fetchFollows(
    String cidNumber, {
    required String type,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) => completer.future;
}

void suite99() {
  const session = SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'test-session',
    userIdentity: ServiceUserIdentity(
      cidNumber: "CN220-CTZN2-198805200-2026",
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),

    accountId:
        '0x6666666666666666666666666666666666666666666666666666666666666666',
    expiresAt: 9999999999999,
  );
  testWidgets('关注关系未返回时直接显示列表页且不使用整页转圈', (tester) async {
    final api = _PendingFollowsApi();
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.following,
          session: session,
          api: api,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('关注'), findsOneWidget);
    expect(find.text('正在读取关注关系'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-load-progress')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    api.completer.complete((
      entries: const <SquareFollowEntry>[],
      nextCursor: null,
    ));
    await tester.pumpAndSettle();
    expect(find.text('还没有关注任何人'), findsOneWidget);
  });
  testWidgets('renders follow entries as rows', (tester) async {
    const cidA = 'CN001-CTZN-000000001-2026';
    const cidB = 'CN001-CTZN-000000002-2026';
    final api = FakeProfileApi(
      sampleProfile(),
      follows: const [
        SquareFollowEntry(peerCid: cidA, createdAt: 200),
        SquareFollowEntry(peerCid: cidB, createdAt: 100),
      ],
      throwOnProfile: true,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.following,
          session: session,
          api: api,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('关注'), findsOneWidget);
    // 缺公开资料时按身份主键 cid_number 稳定派生默认昵称。 / When there is a lack of public information, press the identity primary key cid_number to stably derive the default nickname.
    expect(
      find.text(ProfilePresentation.forIdentityKey(cidA).fallbackName),
      findsOneWidget,
    );
    // 副标题展示身份主键 cid_number（完整）。 / The subtitle shows the identity primary key cid_number (complete).
    expect(find.text(cidA), findsOneWidget);
    expect(find.text(cidB), findsOneWidget);
  });

  testWidgets('shows empty state when there are no followers', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: FollowsListPage(
          cidNumber: kOwner,
          type: FollowsType.followers,
          session: session,
          api: FakeProfileApi(sampleProfile()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有关注者'), findsOneWidget);
  });

  testWidgets(
    'mutual following uses its own title, query type and empty state',
    (tester) async {
      final api = FakeProfileApi(sampleProfile());
      await tester.pumpWidget(
        TestLanguageApp(
          home: FollowsListPage(
            cidNumber: kOwner,
            type: FollowsType.mutualFollowing,
            session: session,
            api: api,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('互关'), findsOneWidget);
      expect(find.text('还没有互关用户'), findsOneWidget);
      expect(api.lastFollowsType, 'mutual_following');
    },
  );
}

// 验证主页、头像、菜单、用户码和刷新行为。 / Verify the homepage, avatar, menu, user code and refresh behavior.

void profilePageTests() {
  MembershipHost.current = const UserMembershipHost();
  group('profile_header_test', suite105);
  group('user_profile_page_test', suite109);
  group('profile_entry_refresh_test', suite104);
  group('profile_avatar_chain_test', suite102);
  group('profile_kebab_menu_test', suite106);
  group('user_qr_page_test', suite110);
  group('square_post_card_author_test', suite108);
  group('identity_cid_display_test', suite100);
}

// 验证统一主页权限检查、明确拒绝提示及身份变化和读取故障处理。 / Verify the unified homepage permission check, clearly reject the prompt and identity change and read fault handling.

/// 身份账户缓存 fake：resolve/account_id 返回 null，让 _resolveOwnAccount 回退成 / Identity account cache fake: resolve/account_id returns null, so that _resolveOwnAccount returns to
/// 「非本人」（行为与迁移前一致）；避免 instance 触发真链读/真 Isar。 / "Non-self" (behavior is consistent with before migration); avoid instance triggering real chain reading/true Isar.
class _NullMembershipSnapshotService implements SubscriptionService {
  @override
  Future<void> requireSquareAccess(SquareSession session) async =>
      throw const SquareApiException('fixture not a member',
        statusCode: 403, errorCode: 'square_membergate_required');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapPage({required bool isSelf, CitizenProfile? localProfile}) =>
    TestLanguageApp(
      home: UserProfilePage(
        profileContent: SquareProfileContent.new,
        cidNumber: sampleProfile().cidNumber!,
        isSelf: isSelf,
        api: FakeProfileApi(localProfile ?? sampleProfile()),
        cache: FakeProfileCache(localProfile ?? sampleProfile()),
        sessionProvider: FakeSessionProvider(
          fakeSession(cidNumber: isSelf ? sampleProfile().cidNumber : null),
          citizenId: isSelf ? sampleProfile().cidNumber : null,
        ),
        subscriptionService: _NullMembershipSnapshotService(),
      ),
    );

class _SecurityRevision extends Fake implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
}

class _PendingRefreshSession extends FakeSessionProvider {
  _PendingRefreshSession()
    : super(fakeSession(), citizenId: sampleProfile().cidNumber);
  final completion = Completer<SquareSessionResolution>();
  int calls = 0;
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) {
    calls++;
    return completion.future;
  }
}

class _UnavailableSession extends FakeSessionProvider {
  _UnavailableSession(this.status)
    : super(null, citizenId: fakeSession().cidNumber);
  final SquareSessionStatus status;
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async => SquareSessionResolution(status);
}

class _DeniedMembership extends _NullMembershipSnapshotService {
  int checks = 0;
  @override
  Future<SquareResourceAuthorization> authorizeResources(
    SquareSession session, {
    bool forceRefresh = false,
  }) async {
    checks++;
    throw const SquareApiException(
      '非会员禁止访问用户主页',
      statusCode: 403,
      errorCode: 'profile_membergate_required',
    );
  }
}

// 拒绝来自真实业务端口；普通页面不得先请求会员状态。 / Reject from real business ports; ordinary pages are not allowed to request membership status first.
class _ServerDeniedProfile extends FakeProfileApi {
  _ServerDeniedProfile() : super(sampleProfile());
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    throw const SquareApiException(
      '非会员禁止访问用户主页',
      statusCode: 403,
      errorCode: 'profile_membergate_required',
    );
  }
}

class _PendingProfile extends FakeProfileApi {
  _PendingProfile() : super(sampleProfile());
  final resultFuture = Completer<CitizenProfile>();
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) {
    calls++;
    return resultFuture.future;
  }
}

class _RetryProfile extends FakeProfileApi {
  _RetryProfile(
    super.result, {
    this.denyRefresh = false,
    this.blockRefresh = false,
  });
  final bool denyRefresh;
  final bool blockRefresh;
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    calls++;
    if (blockRefresh && calls > 1) {
      throw const SquareApiException(
        'blocked',
        statusCode: 404,
        errorCode: 'user_not_found',
      );
    }
    if ((!denyRefresh && !blockRefresh && calls == 1) ||
        (denyRefresh && calls > 1)) {
      throw SquareApiException(
        'fixture failure',
        statusCode: denyRefresh ? 403 : 503,
        errorCode: denyRefresh
            ? 'profile_membergate_required'
            : 'network_unavailable',
      );
    }
    return result;
  }
}

class _UnsavedProfile extends FakeProfileApi {
  _UnsavedProfile(super.result);
  @override
  Future<CitizenProfileLoadResult> loadProfile(
    String cidNumber, {
    required SquareSession session,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
    bool Function()? isCurrent,
    bool refreshMedia = false,
  }) async {
    final profile = await fetchProfile(cidNumber, session: session);
    return CitizenProfileLoadResult(
      profile,
      CitizenProfileLoadStatus.saveFailed,
    );
  }
}

class _NonMemberProfileService extends _NullMembershipSnapshotService {
  @override
  Future<void> requireSquareAccess(SquareSession session) async {
    throw const SquareApiException(
      'fixture nonmember',
      errorCode: 'square_membergate_required',
    );
  }
}

CitizenProfile _missingProfile() => CitizenProfile.fromJson({
  ...sampleProfile().toJson(),
  'display_name': '',
  'profile_bio': '',
  'avatar_key': null,
  'banner_key': null,
  'profile_at': 0,
  'is_following': false,
  'is_followed_by': true,
  'is_notifying': false,
  'counts': {
    'following': 0,
    'followers': 0,
    'mutual_following': 0,
    'posts': 0,
    'campaigns': 0,
    'videos': 0,
    'articles': 0,
  },
});

class _UnfollowProfile extends FakeProfileApi {
  _UnfollowProfile({this.denyHome = false})
    : super(sampleProfile(following: true, followedBy: true));
  final bool denyHome;
  bool unfollowed = false;
  @override
  Future<void> unfollowUser({
    required SquareSession session,
    required String peerCid,
  }) async {
    unfollowCalls++;
    unfollowed = true;
  }

  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    if (unfollowed) throw const SquareApiException('network', statusCode: 503);
    return result;
  }

  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async {
    authorPostCalls++;
    if (unfollowed && denyHome) {
      throw const SquareApiException(
        'private',
        statusCode: 403,
        errorCode: 'profile_mutual_required',
      );
    }
    return (
      posts: unfollowed
          ? <SquarePost>[]
          : [
              SquarePost(
                postId: 'circle-unfollow',
                author: samplePost().author,
                postCategory: SquarePostCategory.normal,
                postType: SquarePostType.document,
                postVisibility: SquarePostVisibility.circle,
                text: '取关前的圈内正文',
                publishedAt: DateTime.fromMillisecondsSinceEpoch(1000),
              ),
            ],
      nextCursor: null,
    );
  }
}

void suite109() {
  for (final denyHome in [false, true]) {
    testWidgets('取关成功资料503立即失效旧列表，主页拒绝=$denyHome', (tester) async {
      final api = _UnfollowProfile(denyHome: denyHome);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: api.result.cidNumber!,
              isSelf: false,
              api: api,
              cache: FakeProfileCache(api.result),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NullMembershipSnapshotService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('取关前的圈内正文'), findsOneWidget);
      final before = api.authorPostCalls;
      final actions = tester.widget<ProfileActionIcons>(
        find.byType(ProfileActionIcons),
      );
      expect(actions.enabled, isTrue);
      expect(actions.isFollowing, isTrue);
      actions.onToggleFollow!();
      await tester.pumpAndSettle();
      expect(api.unfollowCalls, 1);
      expect(api.authorPostCalls, before + 1);
      expect(find.text('取关前的圈内正文'), findsNothing);
      if (denyHome) {
        expect(find.text('用户尚未开放主页访问，请稍后重试。'), findsWidgets);
        expect(tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard)).profile, isNull);
      } else {
        expect(find.byType(ProfileHeaderCard), findsOneWidget);
      }
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
    });
  }
  testWidgets('统一主页入口只检查一次，重新进入重新检查', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => UserProfilePage.open(
                  context,
                  UserProfilePage(
                    profileContent: SquareProfileContent.new,
                    cidNumber: api.result.cidNumber!,
                    isSelf: false,
                    api: api,
                    cache: FakeProfileCache(api.result),
                    sessionProvider: FakeSessionProvider(fakeSession()),
                    subscriptionService: _NullMembershipSnapshotService(),
                  ),
                ),
                child: const Text('打开主页'),
              ),
            ),
          ),
        ),
      ),
    );
    for (var count = 1; count <= 2; count++) {
      await tester.tap(find.text('打开主页'));
      await tester.pumpAndSettle();
      expect(api.calls, count);
      expect(find.byType(ProfileHeaderCard), findsOneWidget);
      Navigator.of(tester.element(find.byType(UserProfilePage))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('他人头像一次点击立即打开主页，挂起时隐藏缓存，回执只填充数据', (tester) async {
    final api = FakeProfileApi(sampleProfile())
      ..accessPending = Completer<void>();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Builder(builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => UserProfilePage.open(
                context,
                UserProfilePage(
                  profileContent: SquareProfileContent.new,
                  cidNumber: sampleProfile().cidNumber!,
                  isSelf: false,
                  initialProfile: sampleProfile(displayName: '受保护的缓存'),
                  api: api,
                  cache: FakeProfileCache(sampleProfile(displayName: '受保护的缓存')),
                  sessionProvider: FakeSessionProvider(fakeSession()),
                  subscriptionService: _NullMembershipSnapshotService(),
                ),
              ),
              child: const Text('打开主页'),
            ),
          )),
        ),
      ),
    );
    await tester.tap(find.text('打开主页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(ProfileHeaderCard), findsOneWidget);
    expect(find.byType(ProfileCategoryTabs), findsOneWidget);
    expect(find.byIcon(Icons.chevron_left), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-query')), findsNothing);
    expect(api.accessCalls, 1);
    expect(api.calls, 0);
    expect(find.text('受保护的缓存'), findsNothing);
    api.accessPending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ProfileHeaderCard), findsOneWidget);
    expect(api.calls, 1);
    expect(api.accessCalls, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard)).profile, isNotNull);
    expect(api.calls, 1);
  });

  testWidgets('主页仅自己可见时不展示缓存且显示准确拒绝文案', (tester) async {
    final api = FakeProfileApi(sampleProfile())
      ..accessError = const SquareApiException(
        'private',
        statusCode: 403,
        errorCode: 'profile_private',
      );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: sampleProfile().cidNumber!,
            isSelf: false,
            initialProfile: sampleProfile(displayName: '不能泄露的缓存'),
            api: api,
            cache: FakeProfileCache(sampleProfile(displayName: '不能泄露的缓存')),
            sessionProvider: FakeSessionProvider(fakeSession()),
            subscriptionService: _NullMembershipSnapshotService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    expect(find.text('不能泄露的缓存'), findsNothing);
    expect(find.text('用户尚未开放主页访问，请稍后重试。'), findsWidgets);
    expect(api.calls, 0);
  });

  testWidgets('统一主页入口明确拒绝时保留布局并在数据区提示', (tester) async {
    final api = FakeProfileApi(sampleProfile())
      ..accessError = const SquareApiException(
        'private',
        statusCode: 403,
        errorCode: 'profile_private',
      );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => UserProfilePage.open(
                  context,
                  UserProfilePage(
                    profileContent: SquareProfileContent.new,
                    cidNumber: sampleProfile().cidNumber!,
                    isSelf: false,
                    api: api,
                    sessionProvider: FakeSessionProvider(fakeSession()),
                  ),
                ),
                child: const Text('主页入口'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('主页入口'));
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(find.text('用户尚未开放主页访问，请稍后重试。'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('确定'), findsNothing);
    expect(api.accessCalls, 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
  for (final code in [
    'profile_followers_required',
    'profile_mutual_required',
  ]) {
    testWidgets('$code使用同一数据区提示', (tester) async {
      final api = FakeProfileApi(sampleProfile())
        ..accessError = SquareApiException(
          'fixture',
          statusCode: 403,
          errorCode: code,
        );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => UserProfilePage.open(
                    context,
                    UserProfilePage(
                      profileContent: SquareProfileContent.new,
                      cidNumber: api.result.cidNumber!,
                      isSelf: false,
                      api: api,
                      sessionProvider: FakeSessionProvider(fakeSession()),
                    ),
                  ),
                  child: const Text('主页入口'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('主页入口'));
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('用户尚未开放主页访问，请稍后重试。'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });
  }
  for (final identityChanged in [true, false]) {
    testWidgets('旧主页权限拒绝不提示到新${identityChanged ? '身份' : '路由'}', (tester) async {
      final security = _SecurityRevision();
      addTearDown(security.revision.dispose);
      final api = FakeProfileApi(sampleProfile())
        ..accessPending = Completer<void>();
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: Provider<AccountSecurityService?>.value(
            value: security,
            child: TestLanguageApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => UserProfilePage.open(
                      context,
                      UserProfilePage(
                        profileContent: SquareProfileContent.new,
                        cidNumber: api.result.cidNumber!,
                        isSelf: false,
                        api: api,
                        sessionProvider: FakeSessionProvider(fakeSession()),
                      ),
                    ),
                    child: const Text('主页入口'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('主页入口'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(api.accessCalls, 1);
      if (identityChanged) {
        security.revision.value++;
      } else {
        final navigator = Navigator.of(tester.element(find.byType(UserProfilePage)));
        navigator.pop();
        await tester.pumpAndSettle();
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面'))),
        );
        await tester.pumpAndSettle();
      }
      api.accessPending!.completeError(
        const SquareApiException(
          'fixture',
          statusCode: 403,
          errorCode: 'profile_private',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      if (identityChanged) {
        expect(tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard)).profile, isNull);
      } else {
        expect(find.text('其他页面'), findsOneWidget);
      }
      expect(find.text('用户尚未开放主页访问，请稍后重试。'), findsNothing);
    });
  }
  final entryFailures = <Object>[
    const SquareApiException('fixture', statusCode: 503),
    const SquareApiException(
      'fixture',
      statusCode: 401,
      errorCode: 'invalid_session',
    ),
    const SquareApiException(
      'fixture',
      statusCode: 403,
      errorCode: 'unknown_forbidden',
    ),
    const SquareApiException(
      'fixture',
      statusCode: 404,
      errorCode: 'user_not_found',
    ),
    const SquareApiException(
      'fixture',
      statusCode: 503,
      errorCode: 'profile_private',
    ),
    const FormatException('fixture'),
    TimeoutException('fixture'),
    StateError('fixture'),
  ];
  for (var index = 0; index < entryFailures.length; index++) {
    testWidgets('非明确权限拒绝$index不弹窗也不放行缓存', (tester) async {
      final api = FakeProfileApi(sampleProfile())
        ..accessError = entryFailures[index];
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => UserProfilePage.open(
                    context,
                    UserProfilePage(
                      profileContent: SquareProfileContent.new,
                      cidNumber: api.result.cidNumber!,
                      isSelf: false,
                      initialProfile: sampleProfile(displayName: '未获准的缓存'),
                      api: api,
                      sessionProvider: FakeSessionProvider(fakeSession()),
                    ),
                  ),
                  child: const Text('主页入口'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('主页入口'));
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard)).profile, isNull);
      expect(find.text('未获准的缓存'), findsNothing);
      expect(api.accessCalls, 1);
    });
  }
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CitizenProfileApi.resetEntryRefreshMemory();
  });
  testWidgets('本人缓存的零计数完整显示且保留自关注入口', (tester) async {
    final old = sampleProfile();
    final profile = CitizenProfile.fromJson({
      ...old.toJson(),
      'counts': {
        ...(old.toJson()['counts'] as Map<String, dynamic>),
        'following': 0,
        'followers': 0,
        'mutual_following': 0,
      },
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _wrapPage(isSelf: true, localProfile: profile),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['0 关注', '0 关注者', '0 互关']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
  });

  testWidgets('本人主页先显示缓存，主动读取失败仍保留资料', (tester) async {
    final api = _ServerDeniedProfile();
    final denied = _DeniedMembership();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: sampleProfile().cidNumber!,
            isSelf: true,
            initialProfile: sampleProfile(displayName: '应保留的缓存'),
            api: api,
            cache: FakeProfileCache(sampleProfile(displayName: '应保留的缓存')),
            sessionProvider: FakeSessionProvider(fakeSession(cidNumber: sampleProfile().cidNumber)),
            subscriptionService: denied,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('非会员禁止访问用户主页'), findsNothing);
    expect(find.text('应保留的缓存'), findsWidgets);
    expect(api.calls, 0);
    expect(denied.checks, 0);
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(find.text('应保留的缓存'), findsWidgets);
    expect(api.calls, 1);
  });
  testWidgets('本人主动查询挂起仍显示旧缓存', (tester) async {
    final api = _PendingProfile(), service = _DeniedMembership();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: sampleProfile().cidNumber!,
            isSelf: false,
            initialProfile: sampleProfile(displayName: '旧缓存直接显示'),
            api: api,
            cache: FakeProfileCache(sampleProfile(displayName: '旧缓存直接显示')),
            sessionProvider: FakeSessionProvider(fakeSession(cidNumber: sampleProfile().cidNumber)),
            subscriptionService: service,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(api.calls, 0);
    final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pump();
    expect(api.calls, 1);
    expect(find.text('旧缓存直接显示'), findsWidgets);
    api.resultFuture.completeError(
      const SquareApiException(
        'denied',
        statusCode: 403,
        errorCode: 'profile_membergate_required',
      ),
    );
    await refresh;
    await tester.pumpAndSettle();
    expect(find.text('旧缓存直接显示'), findsWidgets);
    expect(api.calls, 1);
  });

  testWidgets('非会员本人离线主页不调用会员门禁并保留本地资料', (tester) async {
    final denied = _DeniedMembership();
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: sampleProfile().cidNumber!,
            isSelf: true,
            api: api,
            cache: FakeProfileCache(sampleProfile(displayName: '本人离线资料')),
            sessionProvider: FakeSessionProvider(
              null,
              citizenId: sampleProfile().cidNumber,
            ),
            subscriptionService: denied,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('本人离线资料'), findsWidgets);
    expect(denied.checks, 0);
    expect(api.calls, 0);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    void prepareView(WidgetTester tester) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    for (final (code, label) in [
      ('profile_membergate_required', '查看他人主页需要有效会员'),
      ('profile_private', '用户尚未开放主页访问，请稍后重试。'),
      ('profile_followers_required', '用户尚未开放主页访问，请稍后重试。'),
      ('profile_mutual_required', '用户尚未开放主页访问，请稍后重试。'),
    ]) {
      testWidgets('${platform.name} 主页 403 $code 在首访和下拉保留准确原因', (tester) async {
        final profile = sampleProfile();
        final api = FakeProfileApi(profile)
          ..accessError = SquareApiException('fixture', statusCode: 403, errorCode: code);
        await tester.pumpWidget(TestLanguageApp(
          theme: AppTheme.lightTheme.copyWith(platform: platform),
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: profile.cidNumber!,
            isSelf: false,
            api: api,
            cache: FakeProfileCache(),
            sessionProvider: FakeSessionProvider(fakeSession()),
          ),
        ));
        await tester.pumpAndSettle();
        await _queryProfile(tester);
        expect(find.text(label), findsOneWidget);
        expect(find.byType(ProfileHeaderCard), findsOneWidget);
        expect(find.byType(ProfileCategoryTabs), findsOneWidget);
        final indicator = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
        await indicator.onRefresh();
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
        expect(find.text('内容加载失败，请下拉刷新'), findsNothing);
        expect(api.accessCalls, 2);
      });
    }

    testWidgets('${platform.name}非空联系人遇远端版本0正常打开且关系取本次响应', (tester) async {
      prepareView(tester);
      final local = sampleProfile(
        displayName: 'Rhett本机资料',
        following: true,
        notifying: true,
      ).copyWith(profileAt: 1793472841955);
      final cache = FakeProfileCache(local);
      final api = FakeProfileApi(_missingProfile());
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: local.cidNumber!,
              isSelf: false,
              initialProfile: local,
              api: api,
              cache: cache,
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('Rhett本机资料'), findsWidgets);
      expect(find.byType(ProfileCategoryTabs), findsOneWidget);
      expect(find.byKey(const ValueKey('profile-error-refresh')), findsNothing);
      final header = tester.widget<ProfileHeaderCard>(
        find.byType(ProfileHeaderCard),
      );
      expect(header.profile!.isFollowing, isFalse);
      expect(header.profile!.isFollowedBy, isTrue);
      expect(header.profile!.isNotifying, isFalse);
      expect(cache.seed, same(local));
      expect(cache.wrote, isFalse);
      expect(api.calls, 1);
      expect(find.text('云端暂无资料，已保留本机资料'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}本人下拉遇云端缺失静默保留非空资料', (tester) async {
      prepareView(tester);
      final local = sampleProfile(
        displayName: '本人保存资料',
      ).copyWith(profileAt: 200);
      final cache = FakeProfileCache(local);
      final api = FakeProfileApi(_missingProfile());
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: local.cidNumber!,
              isSelf: true,
              api: api,
              cache: cache,
              sessionProvider: FakeSessionProvider(
                fakeSession(cidNumber: local.cidNumber),
              ),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, 0);
      await tester.drag(find.text('暂无公文内容，请在广场发布'), const Offset(0, 380));
      await tester.pumpAndSettle();
      expect(api.calls, 1);
      expect(find.text('本人保存资料'), findsWidgets);
      expect(find.text('云端暂无资料，已保留本机资料'), findsNothing);
      expect(find.text('刷新完成'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(cache.seed, same(local));
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}主页本地结构保留下拉重试原接口且不额外请求会员', (tester) async {
      prepareView(tester);
      final api = _RetryProfile(sampleProfile());
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: sampleProfile().cidNumber!,
              isSelf: false,
              api: api,
              cache: FakeProfileCache(),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.byKey(const ValueKey('profile-error-refresh')), findsNothing);
      expect(api.calls, 1);
      await _queryProfile(tester);
      expect(api.calls, 2);
      expect(find.byType(ProfileCategoryTabs), findsOneWidget);
      expect(find.byKey(const ValueKey('profile-error-refresh')), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}刷新被服务端拒绝后仍保留已有资料', (tester) async {
      prepareView(tester);
      final api = _RetryProfile(
        sampleProfile(displayName: '此前已展示资料'),
        denyRefresh: true,
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: api.result.cidNumber!,
              isSelf: false,
              api: api,
              cache: FakeProfileCache(),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('此前已展示资料'), findsWidgets);
      await tester.drag(find.text('暂无公文内容，请在广场发布'), const Offset(0, 380));
      await tester.pumpAndSettle();
      expect(api.calls, 2);
      expect(find.text('此前已展示资料'), findsWidgets);
      expect(find.byKey(const ValueKey('profile-error-refresh')), findsNothing);
      expect(find.text('查看他人主页需要有效会员'), findsWidgets);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}拉黑拒绝会收起已经打开的主页', (tester) async {
      prepareView(tester);
      final api = _RetryProfile(
        sampleProfile(displayName: '旧主页资料'),
        blockRefresh: true,
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: api.result.cidNumber!,
              isSelf: false,
              api: api,
              cache: FakeProfileCache(),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('旧主页资料'), findsWidgets);
      await tester.drag(find.text('暂无公文内容，请在广场发布'), const Offset(0, 380));
      await tester.pumpAndSettle();
      expect(find.text('旧主页资料'), findsNothing);
      expect(find.text('用户主页暂不可用'), findsWidgets);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}本机保存失败仍展示已获准资料且不误报访问拒绝', (tester) async {
      prepareView(tester);
      final api = _UnsavedProfile(sampleProfile(displayName: '已获准远端资料'));
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: api.result.cidNumber!,
              isSelf: false,
              api: api,
              cache: FakeProfileCache(),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _NonMemberProfileService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);
      expect(find.text('已获准远端资料'), findsWidgets);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byKey(const ValueKey('profile-error-refresh')), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('${platform.name}空内容下拉显示完整进度，服务失败仍重读本地', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = FakeProfileApi(sampleProfile());
      final provider = _PendingRefreshSession();
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: sampleProfile().cidNumber!,
              isSelf: true,
              api: api,
              cache: FakeProfileCache(sampleProfile()),
              sessionProvider: provider,
              subscriptionService: _NullMembershipSnapshotService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = api.localPostCalls;
      await tester.drag(find.text('暂无公文内容，请在广场发布'), const Offset(0, 380));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 300));
      expect(provider.calls, 1);
      expect(
        find.byKey(const ValueKey('profile-refresh-progress')),
        findsOneWidget,
      );
      expect(api.localPostCalls, greaterThan(before));
      provider.completion.complete(
        const SquareSessionResolution(SquareSessionStatus.networkUnavailable),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('profile-refresh-progress')),
        findsNothing,
      );
      expect(find.text('内容加载失败，请下拉刷新'), findsAtLeastNWidgets(1));
      expect(find.text('需要钱包账户才能浏览关注列表'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final status in [
    SquareSessionStatus.noWallet,
    SquareSessionStatus.networkUnavailable,
    SquareSessionStatus.identityUnavailable,
    SquareSessionStatus.deviceUnavailable,
  ]) {
    testWidgets('关注列表保留真实会话状态：${status.name}', (tester) async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: fakeSession().cidNumber,
              isSelf: true,
              api: FakeProfileApi(sampleProfile()),
              cache: FakeProfileCache(sampleProfile()),
              sessionProvider: _UnavailableSession(status),
              subscriptionService: _NullMembershipSnapshotService(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(' 关注').first);
      await tester.pumpAndSettle();
      if (status == SquareSessionStatus.noWallet) {
        expect(find.text('需要钱包账户才能浏览关注列表'), findsOneWidget);
      } else {
        expect(find.text(status.message), findsWidgets);
        expect(find.text('需要钱包账户才能浏览关注列表'), findsNothing);
      }
    });
  }

  testWidgets('renders 4 counted category tabs without a photo tab', (
    tester,
  ) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _wrapPage(isSelf: true),
      ),
    );
    await tester.pumpAndSettle();

    for (final tab in ['posts', 'campaign', 'videos', 'articles']) {
      expect(find.byKey(ValueKey<String>('profile-tab-$tab')), findsOneWidget);
    }
    expect(find.textContaining('照片'), findsNothing);
    expect(find.text('公文{36}'), findsOneWidget);
    expect(find.text('帖子{36}'), findsNothing);
    expect(find.text('竞选{6}'), findsOneWidget);
    expect(find.text('视频{4}'), findsOneWidget);
    expect(find.text('文章{12}'), findsOneWidget);
    // 当前资料页统一使用细体左箭头返回，测试与已确认的正式 UI 保持一致。 / The current information page is returned with a fine left arrow, and the test is consistent with the confirmed official UI.
    expect(find.byIcon(Icons.chevron_left), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.text('暂无公文内容，请在广场发布'), findsOneWidget);
    expect(find.text('还没有帖子'), findsNothing);
    expect(ProfileCategoryTabs.height, 36);
    expect(ProfileCategoryTabs.labelTopPadding, 8);

    final appBar = tester.widget<SliverAppBar>(find.byType(SliverAppBar));
    expect(appBar.backgroundColor, AppTheme.primary);
    expect(appBar.surfaceTintColor, Colors.transparent);
    expect(appBar.scrolledUnderElevation, 0);
    expect(appBar.forceMaterialTransparency, isFalse);
    // 背景必须由折叠头部明确绘制，不能再把透明 Material 当作真实背景。 / The background must be clearly drawn by the folded head, and the transparent Material can no longer be regarded as the real background.
    expect(find.byType(FlexibleSpaceBar), findsNothing);
    final header = tester.widget<CollapsibleHeader>(
      find.byType(CollapsibleHeader),
    );
    expect(header.banner, isNotNull);
    expect(header.collapsedBanner, isNotNull);
    expect(header.bottomHeight, ProfileCategoryTabs.height);

    final collapsedBackground = find.byKey(
      const ValueKey('profile-collapsed-background-opacity'),
    );
    expect(
      tester.widget<Opacity>(collapsedBackground).opacity,
      closeTo(0, 0.001),
    );
    expect(
      find.descendant(of: collapsedBackground, matching: find.byType(Image)),
      findsOneWidget,
    );

    await tester.drag(find.byType(NestedScrollView), const Offset(0, -1000));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Opacity>(collapsedBackground).opacity,
      closeTo(1, 0.001),
    );
  });

  testWidgets('switching category shows the matching tab body', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _wrapPage(isSelf: true),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('profile-tab-campaign')),
    );
    await tester.pumpAndSettle();

    expect(find.text('暂无竞选内容，请在广场发布'), findsOneWidget);
  });

  testWidgets('builds another user profile without exceptions', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _wrapPage(isSelf: false),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    expect(find.byType(UserProfilePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('会员镜像确认后只刷新同一CID的已挂载主页', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: UserProfilePage(
            profileContent: SquareProfileContent.new,
            cidNumber: sampleProfile().cidNumber!,
            isSelf: true,
            api: api,
            cache: FakeProfileCache(sampleProfile()),
            sessionProvider: FakeSessionProvider(
              fakeSession(),
              citizenId: sampleProfile().cidNumber,
            ),
            subscriptionService: _NullMembershipSnapshotService(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.calls, 0);

    MembershipRevision.instance.notifyChanged('OTHER-CID');
    await tester.pumpAndSettle();
    expect(api.calls, 0);

    MembershipRevision.instance.notifyChanged(sampleProfile().cidNumber!);
    await tester.pumpAndSettle();
    expect(api.calls, 0);
  });
}

// 验证主页资料、关系统计、徽章及大字体和窄屏布局。 / Verify the homepage data, relationship statistics, badges and large fonts and narrow screen layout.

late TestCitizenSdkHarness _sdkHarness;

const String _profileCidNumber = 'CN001-CTZN-000000001-2026';

/// 身份账户缓存 fake：resolve/account_id 返回 null，让 _resolveOwnAccount 回退成 / Identity account cache fake: resolve/account_id returns null, so that _resolveOwnAccount returns to
/// 「非本人」（行为与迁移前一致）；避免 instance 触发真链读/真 Isar。 / "Non-self" (behavior is consistent with before migration); avoid instance triggering real chain reading/true Isar.
class _HeaderEmptyMembership implements SubscriptionService {
  @override
  Future<void> requireSquareAccess(SquareSession session) async =>
      throw const SquareApiException('fixture not a member',
        statusCode: 403, errorCode: 'square_membergate_required');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _headerWrap({
  required bool isSelf,
  required CitizenProfileApi api,
  CitizenProfileCache? cache,
  CitizenProfileMediaCache? mediaCache,
  SquareSessionProvider? sessionProvider,
  TargetPlatform platform = TargetPlatform.android,
  TextScaler textScaler = TextScaler.noScaling,
  EdgeInsets padding = EdgeInsets.zero,
  MembershipDisplayDecision? initialMembershipDecision,
  SquareMembershipState? initialMembershipState,
  SubscriptionService? subscriptionService,
}) {
  return Provider<CitizenSdk>.value(
    value: _sdkHarness.sdk,
    child: TestLanguageApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: textScaler, padding: padding),
        child: child!,
      ),
      home: UserProfilePage(
        profileContent: SquareProfileContent.new,
        cidNumber: _profileCidNumber,
        isSelf: isSelf,
        initialProfile: cache is FakeProfileCache ? cache.seed : null,
        api: api,
        mediaCache: mediaCache,
        cache:
            cache ??
            FakeProfileCache(
              isSelf && api is FakeProfileApi ? api.result : null,
            ),
        sessionProvider:
            sessionProvider ??
            FakeSessionProvider(
              fakeSession(cidNumber: isSelf ? _profileCidNumber : null),
              citizenId: isSelf ? _profileCidNumber : null,
            ),
        initialMembershipDecision: initialMembershipDecision,
        initialMembershipState: initialMembershipState,
        subscriptionService: subscriptionService ?? _HeaderEmptyMembership(),
      ),
    ),
  );
}

class _ProfileAvatarFixtureCache extends CitizenProfileMediaCache {
  String? _path;

  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) async =>
      CitizenProfileMediaSnapshot(avatarPath: _path);

  @override
  Future<CitizenProfileMediaSnapshot> refresh({
    required CitizenProfile profile,
    required String? avatarUrl,
    required String? bannerUrl,
    required http.Client client,
  }) async {
    final response = await client.get(Uri.parse(avatarUrl!));
    expect(response.statusCode, 200);
    _path = File('assets/logo/mark256.png').absolute.path;
    return read(profile);
  }
}

class _DeferredProfileApi extends FakeProfileApi {
  _DeferredProfileApi(super.result, this.gate);
  final Future<void> gate;
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    await gate;
    return super.fetchProfile(cidNumber, session: session);
  }
}

// 通过App公开资料接口交付确认结果，不替代SDK状态或本机身份资源。 / Delivery of confirmation results through the App public information interface does not replace the SDK status or local identity resources.
class _FollowApi extends FakeProfileApi {
  _FollowApi(
    super.result,
    this.confirmed, {
    this.cache,
    this.failRead = false,
    this.pending,
  });
  final CitizenProfile confirmed;
  final FakeProfileCache? cache;
  final bool failRead;
  final Future<CitizenProfile>? pending;
  int refreshes = 0;
  @override
  Future<CitizenProfileLoadResult> refreshProfile(
    String cidNumber, {
    required SquareSession session,
    required bool userInitiated,
    bool Function()? isCurrent,
    CitizenProfileCache? cache,
    CitizenProfileMediaCache? mediaCache,
  }) async {
    if (followCalls + unfollowCalls == 0) {
      return super.refreshProfile(
        cidNumber,
        session: session,
        userInitiated: userInitiated,
        isCurrent: isCurrent,
        cache: cache,
        mediaCache: mediaCache,
      );
    }
    refreshes++;
    if (failRead) {
      throw const SquareApiException('fixture profile refresh failed');
    }
    final fresh = await (pending ?? Future.value(confirmed));
    if (!(isCurrent?.call() ?? true)) {
      throw StateError('fixture session changed');
    }
    final targetCache = cache ?? this.cache;
    return targetCache == null
        ? CitizenProfileLoadResult(fresh, CitizenProfileLoadStatus.updated)
        : targetCache.receiveRemote(
            fresh,
            expectedCid: cidNumber,
            assertCurrent: () {
              if (!(isCurrent?.call() ?? true)) {
                throw StateError('fixture session changed');
              }
            },
          );
  }
}

Future<void> _queryProfile(WidgetTester tester) async {
  final page = find.byType(UserProfilePage);
  final element = tester.element(page);
  final profile = tester.widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard));
  if (ModalRoute.of(element)?.settings.arguments != null ||
      profile.profile != null || tester.widget<UserProfilePage>(page).isSelf) {
    return;
  }
  await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
  await tester.pumpAndSettle();
}

void suite105() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CitizenProfileApi.resetEntryRefreshMemory();
  });
  _sdkHarness = TestCitizenSdkHarness();
  testWidgets('公开昵称、CID、三项关系和四类内容计数按身份语义展示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(411, 914);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(sampleProfile(displayName: '')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    final fallback = ProfilePresentation.forIdentityKey(
      _profileCidNumber,
    ).fallbackName;
    expect(find.text(fallback), findsWidgets);
    expect(find.text('CID：$_profileCidNumber'), findsOneWidget);
    expect(find.textContaining('CC58：'), findsNothing);
    expect(find.text(kOwner), findsNothing);
    expect(find.textContaining('8 互关'), findsOneWidget);
    expect(find.textContaining('2 关注'), findsOneWidget);
    expect(find.textContaining('128 关注者'), findsOneWidget);
    expect(find.text('公文{36}'), findsOneWidget);
    expect(find.text('帖子{36}'), findsNothing);
    expect(find.text('竞选{6}'), findsOneWidget);
    expect(find.text('视频{4}'), findsOneWidget);
    expect(find.text('文章{12}'), findsOneWidget);
    final mutual = tester.getRect(find.textContaining('8 互关'));
    final following = tester.getRect(find.textContaining('2 关注'));
    final followers = tester.getRect(find.textContaining('128 关注者'));
    expect(following.left - mutual.right, closeTo(18, 0.5));
    expect(followers.left - following.right, closeTo(18, 0.5));
    final categoryBar = tester.widget<TabBar>(find.byType(TabBar));
    expect(categoryBar.labelStyle?.fontSize, 16);
    expect(categoryBar.labelStyle?.fontWeight, FontWeight.w700);
    expect(categoryBar.unselectedLabelStyle?.fontSize, 16);
    expect(categoryBar.unselectedLabelStyle?.fontWeight, FontWeight.w700);
    expect(categoryBar.unselectedLabelColor, AppTheme.textPrimary);
    expect(categoryBar.isScrollable, isTrue);
    expect(categoryBar.tabAlignment, TabAlignment.start);
    expect(ProfileCategoryTabs.height, 36);
    expect(ProfileCategoryTabs.labelTopPadding, 8);
    final postsLabel = tester.widget<Text>(
      find.byKey(const ValueKey<String>('profile-tab-posts')),
    );
    final spans = (postsLabel.textSpan! as TextSpan).children!;
    expect((spans.first as TextSpan).style?.fontSize, 16);
    expect((spans.first as TextSpan).style?.fontWeight, FontWeight.w700);
    expect((spans.last as TextSpan).style?.fontSize, 11);
    expect((spans.last as TextSpan).style?.fontWeight, FontWeight.w400);
    expect((spans.last as TextSpan).style?.color, AppTheme.textTertiary);
    expect(find.byTooltip('复制 CC58 地址'), findsNothing);
    expect(find.byIcon(Icons.copy), findsNothing);
  });

  testWidgets('本人主页首帧优先使用已确认会员快照而非普通资料镜像', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: true,
          api: FakeProfileApi(
            sampleProfile(memberLevel: null, membergateActive: false),
          ),
          initialMembershipDecision: MembershipDisplayDecision.activeConfirmed,
          initialMembershipState: const SquareMembershipState(
            active: true,
            paidUntil: 9999999999999,
            memberLevel: 'democracy',
          ),
        ),
      ),
    );
    await tester.pump();

    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.memberLevel, 'democracy');
  });

  testWidgets('资料模型保留非法账户文本也不展示且窄屏不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(sampleProfile(accountId: 'invalid-account-id')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    expect(find.textContaining('CC58：'), findsNothing);
    expect(find.text('CID：$_profileCidNumber'), findsOneWidget);
    expect(find.byTooltip('复制 CC58 地址'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('大字体下三项关系统计保持一组且不反向缩小文字', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(sampleProfile()),
          platform: TargetPlatform.iOS,
          textScaler: const TextScaler.linear(53 / 17),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    final header = find.byType(ProfileHeaderCard);
    final statistics = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      ),
    );
    expect(statistics, findsOneWidget);
    expect(
      find.descendant(of: statistics, matching: find.byType(FittedBox)),
      findsNothing,
    );
    expect(find.textContaining('2 关注'), findsOneWidget);
    expect(find.textContaining('128 关注者'), findsOneWidget);
    expect(find.textContaining('8 互关'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('订阅入口固定在通知左侧且与三图标保持同一行', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: const TestLanguageApp(
            home: Scaffold(
              body: ProfileActionIcons(
                isSelf: false,
                isFollowing: false,
                leading: SizedBox(
                  key: ValueKey<String>('creator-subscribe-entry'),
                  width: 56,
                  height: 34,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final subscribe = find.byKey(
      const ValueKey<String>('creator-subscribe-entry'),
    );
    final notify = find.byIcon(Icons.notifications_outlined);
    expect(subscribe, findsOneWidget);
    expect(notify, findsOneWidget);
    expect(
      tester.getRect(subscribe).right,
      lessThan(tester.getRect(notify).left),
    );
    expect(
      tester.getCenter(subscribe).dy,
      closeTo(tester.getCenter(notify).dy, 0.1),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final scale in [1.0, 1.5]) {
      for (final entry in <String, String>{
        '长中文': '${'签' * 159}尾',
        '显式换行': '${'中文ABC\n' * 26}末尾四字',
        '表情混排': '${'😀' * 79}尾巴',
      }.entries) {
        testWidgets('${platform.name}窄屏字体$scale完整显示160长度签名${entry.key}', (
          tester,
        ) async {
          tester.view.physicalSize = const Size(320, 1600);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          expect(entry.value.length, 160);
          await tester.pumpWidget(
            Provider<CitizenNetwork>.value(
              value: testCitizenNetwork,
              child: _headerWrap(
                isSelf: true,
                api: FakeProfileApi(sampleProfile(profileBio: entry.value)),
                platform: platform,
                textScaler: TextScaler.linear(scale),
                padding: platform == TargetPlatform.iOS
                    ? const EdgeInsets.only(top: 44, bottom: 34)
                    : const EdgeInsets.only(top: 24),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final bio = find.text(entry.value);
          final paragraph = tester.renderObject<RenderParagraph>(bio);
          expect(paragraph.didExceedMaxLines, isFalse);
          final tail = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: entry.value.length - 1,
              extentOffset: entry.value.length,
            ),
          );
          expect(tail, isNotEmpty, reason: '末尾字符必须实际排版，不能只保留Text.data');
          expect(
            tail.last.bottom,
            lessThanOrEqualTo(paragraph.size.height + 0.1),
          );
          final stats = find.textContaining('128 关注者');
          expect(
            tester.getRect(stats).top,
            greaterThanOrEqualTo(tester.getRect(bio).bottom),
          );
          // 原合同按分类文字顶部计间距，bottom容器自身含顶部留白且有Sliver叠层。 / The original contract is spaced according to the top of the classified text, and the bottom container itself contains white space at the top and has a Sliver layer.
          final categoryLabel = find.descendant(
            of: find.byType(ProfileCategoryTabs),
            matching: find.byKey(const ValueKey<String>('profile-tab-posts')),
          );
          expect(
            tester.getRect(categoryLabel).top,
            greaterThanOrEqualTo(tester.getRect(stats).bottom),
            reason: '完整签名下方的分类文字不能覆盖统计',
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name}小屏大字体能通过原页面滚动读到长签名末尾', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final padding = platform == TargetPlatform.iOS
          ? const EdgeInsets.only(top: 44, bottom: 34)
          : const EdgeInsets.only(top: 24);
      final text = '${'中文ABC\n' * 26}末尾四字';
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: true,
            api: FakeProfileApi(sampleProfile(profileBio: text)),
            platform: platform,
            padding: padding,
            textScaler: const TextScaler.linear(2),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bio = find.text(text);
      final paragraph = tester.renderObject<RenderParagraph>(bio);
      var visible = false;
      for (var attempt = 0; attempt < 80; attempt++) {
        final tail = paragraph
            .getBoxesForSelection(
              TextSelection(
                baseOffset: text.length - 1,
                extentOffset: text.length,
              ),
            )
            .last;
        final bottom = paragraph
            .localToGlobal(Offset(tail.left, tail.bottom))
            .dy;
        final top = paragraph.localToGlobal(Offset(tail.left, tail.top)).dy;
        if (top >= kToolbarHeight + padding.top &&
            bottom <= 700 - padding.bottom &&
            bottom <= tester.getRect(find.byType(CollapsibleHeader)).bottom) {
          visible = true;
          for (final opacity in tester.widgetList<Opacity>(
            find.ancestor(of: bio, matching: find.byType(Opacity)),
          )) {
            expect(opacity.opacity, greaterThan(0.99), reason: '超屏签名读完前不应已淡出');
          }
          break;
        }
        await tester.timedDrag(
          find.byType(NestedScrollView),
          const Offset(0, -40),
          const Duration(seconds: 1),
        );
        await tester.pumpAndSettle();
      }
      expect(visible, isTrue, reason: '末尾必须能滚动进入手机可见区域且未被折叠容器裁切');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('仅个性签名改变资料高度且分类文字顶部不产生额外留白', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<({double labelTopPadding, double statsTop})> layoutOf(
      String profileBio, {
      required TargetPlatform platform,
      required EdgeInsets padding,
    }) async {
      // 先卸载旧 State，避免相同路由类型复用上一轮 late final API，确保三种签名独立装配。 / Uninstall the old State first, avoid the same routing type reusing the previous round of late final API, and ensure that the three signatures are assembled independently.
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: true,
            api: FakeProfileApi(sampleProfile(profileBio: profileBio)),
            platform: platform,
            padding: padding,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final stats = find.textContaining('128 关注者');
      final categoryPosts = find.descendant(
        of: find.byType(ProfileCategoryTabs),
        matching: find.byKey(const ValueKey<String>('profile-tab-posts')),
      );
      return (
        labelTopPadding:
            tester.getRect(categoryPosts).top -
            tester.getRect(find.byType(ProfileCategoryTabs)).top,
        statsTop: tester.getRect(stats).top,
      );
    }

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      final padding = platform == TargetPlatform.iOS
          ? const EdgeInsets.only(top: 44, bottom: 34)
          : const EdgeInsets.only(top: 24);
      final empty = await layoutOf('', platform: platform, padding: padding);
      final oneLine = await layoutOf(
        '一行个性签名',
        platform: platform,
        padding: padding,
      );
      final wrappedBio = await layoutOf(
        '一段需要自动换行的个性签名，用来验证签名实际高度会推动统计区',
        platform: platform,
        padding: padding,
      );

      for (final layout in [empty, oneLine, wrappedBio]) {
        expect(
          layout.labelTopPadding,
          closeTo(ProfileCategoryTabs.labelTopPadding, 0.5),
        );
      }
      expect(oneLine.statsTop, greaterThan(empty.statsTop));
      expect(wrappedBio.statsTop, greaterThan(oneLine.statsTop));
    }
    // WidgetTest 无法准确还原 SliverAppBar.bottom 与 flexibleSpace 的真机叠层 / WidgetTest cannot accurately restore the real machine overlay of SliverAppBar.bottom and flexibleSpace
    // 坐标，因此在此锁定产品间距契约；真实视觉距离由双端页面验收覆盖。 / Coordinates, so here pinned product spacing contract; the real visual distance is covered by the acceptance of the double-end page.
    expect(ProfileHeaderCard.statsToCategoryVisualGap, 15);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final width in [375.0, 390.0, 412.0]) {
      testWidgets('${platform.name} 分类栏在 ${width.toInt()}px 屏宽内五段文字空隙相等', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          Provider<CitizenNetwork>.value(
            value: testCitizenNetwork,
            child: Provider<CitizenSdk>.value(
              value: _sdkHarness.sdk,
              child: TestLanguageApp(
                theme: AppTheme.lightTheme.copyWith(platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    // 真机 iPhone 当前为 Extra Large，Flutter 引擎映射为 19/17。 / The real iPhone is currently Extra Large, and the Flutter engine is mapped to 19/17.
                    textScaler: platform == TargetPlatform.iOS
                        ? const TextScaler.linear(19 / 17)
                        : TextScaler.noScaling,
                  ),
                  child: child!,
                ),
                home: const DefaultTabController(
                  length: 4,
                  child: Scaffold(
                    body: Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(
                        height: ProfileCategoryTabs.height,
                        child: ProfileCategoryTabs(
                          posts: 36,
                          campaigns: 6,
                          videos: 4,
                          articles: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bar = tester.getRect(find.byType(TabBar));
        final labels = [
          for (final tab in ProfileTab.values)
            tester.getRect(
              find.byKey(ValueKey<String>('profile-tab-${tab.name}')),
            ),
        ];
        final gaps = <double>[
          labels.first.left - bar.left,
          for (var index = 1; index < labels.length; index++)
            labels[index].left - labels[index - 1].right,
          bar.right - labels.last.right,
        ];
        expect(gaps.first, greaterThan(0));
        for (final gap in gaps.skip(1)) {
          expect(
            gap,
            closeTo(gaps.first, 0.75),
            reason: '${platform.name} ${width.toInt()}px 的五段视觉空隙必须相等',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${platform.name} 主页统计完整位于分类栏上方且不被裁切', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: false,
            api: FakeProfileApi(
              sampleProfile(profileBio: '完整简介用于验证窄屏和不同平台字体度量下统计区仍完整可见'),
            ),
            platform: platform,
            textScaler: const TextScaler.linear(1.3),
            padding: platform == TargetPlatform.iOS
                ? const EdgeInsets.only(top: 44, bottom: 34)
                : const EdgeInsets.only(top: 24),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);

      final stats = [
        find.textContaining('8 互关'),
        find.textContaining('2 关注'),
        find.textContaining('128 关注者'),
      ];
      for (final stat in stats) {
        expect(stat, findsOneWidget);
      }
      // 这里只锁定窄屏大字体时三项文字完整且无 RenderFlex 溢出；统计到分类的 / Here, only when pinned narrow-screen large fonts, the three texts are complete and there is no RenderFlex overflow; statistics to the classification
      // 15px 视觉间距由上面的精确几何测试分别覆盖 Android 与 iOS。 / The 15px visual spacing is covered by the above precise geometry test for Android and iOS respectively.
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'self profile exposes follow and retains edit menu without private messaging',
    (tester) async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: true,
            api: FakeProfileApi(sampleProfile()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 本人可关注自己，通知和私信仍隐藏。 / I can follow myself, and the notifications and private messages are still hidden.
      expect(find.byIcon(Icons.notifications_outlined), findsNothing);
      expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
      expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
      expect(find.byIcon(Icons.how_to_reg), findsNothing);
      // 认证以头像角的公民徽章呈现；无会员显示身份档，会员显示对应会员档位。 / Authentication is presented with the citizen badge in the avatar corner; no member shows the identity file, and the member shows the corresponding member file.
      expect(find.byType(IdentityBadge), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('用户码'), findsOneWidget);
      expect(find.text('编辑资料'), findsOneWidget);
    },
  );

  testWidgets('other profile shows subscribe, chat and follow', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(sampleProfile(following: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    // 看别人主页：通知(订阅)/聊天/关注 三个图标都在。 / Look at other people's homepages: notification (subscription)/chat/follow. All three icons are there.
    expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);
    expect(find.byIcon(Icons.chat_bubble_outline), findsOneWidget);
    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('用户码'), findsOneWidget);
    expect(find.text('编辑资料'), findsNothing);
  });

  testWidgets('renders an avatar image when the profile has an avatar key', (
    tester,
  ) async {
    final bytes = await tester.runAsync(
      () => File('assets/logo/mark256.png').readAsBytes(),
    );
    final requests = <http.Request>[];
    final client = SquareApiClient(
      baseUrl: 'https://example.com/api/citizenserve',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(
          bytes!,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          mediaCache: _ProfileAvatarFixtureCache(),
          api: FakeProfileApi(
            sampleProfile(
              avatarKey:
                  'i/$_profileCidNumber/avatar/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            ),
            client: client,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await _queryProfile(tester);
    expect(find.byType(Image), findsWidgets);
    expect(
      requests.single.url.path,
      '/api/citizenserve/user/profiles/$_profileCidNumber/assets/avatar',
    );
    expect(requests.single.headers['authorization'], 'Bearer tok');
    expect(requests.single.headers['x-mls-proof'], isNotEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox.shrink(),
      ),
    );
  });

  testWidgets('档位尚未核验的匿名公民保留中性小人徽章', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(
            sampleProfile(certified: false, cidNumber: _profileCidNumber),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.textTertiary);
    expect(badge.style.kind, IdentityBadgeKind.anonymousCitizen);
  });

  testWidgets('档位尚未核验的投票公民保留中性投票图标', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(sampleProfile(cidLevel: 'voting')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.textTertiary);
    expect(badge.style.kind, IdentityBadgeKind.votingCitizen);
  });

  testWidgets('投票公民的民主会员徽章保留投票内芯', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(
            sampleProfile(cidLevel: 'voting', memberLevel: 'democracy'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.identityVoting);
    expect(badge.style.kind, IdentityBadgeKind.votingCitizen);
  });

  testWidgets('竞选公民的薪火会员徽章保留星形内芯', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(
            sampleProfile(cidLevel: 'candidate', memberLevel: 'spark'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.identityCandidate);
    expect(badge.style.kind, IdentityBadgeKind.candidateCitizen);
  });

  testWidgets('竞选公民的自由会员徽章显示主题绿星形', (tester) async {
    // 会员徽章按会员档位着色，不复用竞选身份的红色。 / The membership badge is colored according to the membership gear, and the red of the campaign status is not reused.
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: FakeProfileApi(
            sampleProfile(cidLevel: 'candidate', memberLevel: 'freedom'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.primary);
    expect(badge.style.kind, IdentityBadgeKind.candidateCitizen);
  });

  testWidgets('本人身份核实后只展示持久资料，主动刷新才更新并保存', (tester) async {
    final gate = Completer<void>();
    final api = _DeferredProfileApi(
      sampleProfile(displayName: '刷新名'),
      gate.future,
    );
    final cache = FakeProfileCache(sampleProfile(displayName: '本地名'));
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: true, api: api, cache: cache),
      ),
    );
    expect(find.text('本地名'), findsNothing, reason: '本人提示不是访问许可，仍需核对当前CID');
    await tester.pumpAndSettle();
    expect(find.text('本地名'), findsWidgets);
    expect(find.text('刷新名'), findsNothing);
    expect(api.calls, 0);
    final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pump();
    gate.complete();
    await refresh;
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    expect(cache.wrote, isTrue);
    expect(find.text('刷新名'), findsWidgets);
  });

  testWidgets('following a user optimistically flips the icon', (tester) async {
    final before = sampleProfile(following: false, followedBy: true);
    final api = _FollowApi(
      before,
      before.copyWith(isFollowing: true, followers: 129, mutualFollowing: 9),
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: api,
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.how_to_reg), findsOneWidget);
    expect(find.textContaining('129 关注者'), findsOneWidget);
    expect(find.textContaining('9 互关'), findsOneWidget);
    expect(api.followCalls, 1);
  });

  testWidgets(
    'unfollowing a mutual user decrements followers and mutual count',
    (tester) async {
      final before = sampleProfile(following: true, followedBy: true);
      final api = _FollowApi(
        before,
        before.copyWith(isFollowing: false, followers: 127, mutualFollowing: 7),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: false,
            api: api,
            sessionProvider: FakeSessionProvider(fakeSession()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _queryProfile(tester);

      await tester.tap(find.byIcon(Icons.how_to_reg));
      await tester.pumpAndSettle();

      expect(find.textContaining('127 关注者'), findsOneWidget);
      expect(find.textContaining('7 互关'), findsOneWidget);
      expect(api.unfollowCalls, 1);
    },
  );

  testWidgets('a failed follow rolls the icon back', (tester) async {
    final api = FakeProfileApi(
      sampleProfile(following: false),
      throwOnFollow: true,
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: api,
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
    expect(find.textContaining('128 关注者'), findsOneWidget);
    expect(find.textContaining('8 互关'), findsOneWidget);
    expect(api.followCalls, 1);
  });

  testWidgets('tapping mutual following opens the mutual list', (tester) async {
    final api = FakeProfileApi(sampleProfile());
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(
          isSelf: false,
          api: api,
          sessionProvider: FakeSessionProvider(fakeSession()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    await tester.tap(find.textContaining('8 互关'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, '互关'), findsOneWidget);
    expect(api.lastFollowsType, 'mutual_following');
  });

  testWidgets('message on another profile opens a direct chat with that user', (
    tester,
  ) async {
    String? peer;
    String? chatTitle;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: _profileCidNumber,
              isSelf: false,
              api: FakeProfileApi(sampleProfile(displayName: '轻节点')),
              cache: FakeProfileCache(),
              sessionProvider: FakeSessionProvider(fakeSession()),
              subscriptionService: _HeaderEmptyMembership(),
              onOpenDirectChat:
                  (context, {required peerUserId, required title}) {
                    peer = peerUserId;
                    chatTitle = title;
                    return Future<void>.value();
                  },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _queryProfile(tester);
    await tester.tap(find.byIcon(Icons.chat_bubble_outline));
    await tester.pumpAndSettle();

    expect(peer, _profileCidNumber);
    expect(chatTitle, '轻节点');
  });

  testWidgets('他人视角识别本人后只保留通用关注入口', (tester) async {
    String? peer;
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: _sdkHarness.sdk,
          child: TestLanguageApp(
            home: UserProfilePage(
              profileContent: SquareProfileContent.new,
              cidNumber: _profileCidNumber,
              isSelf: false,
              api: FakeProfileApi(sampleProfile(displayName: '轻节点')),
              cache: FakeProfileCache(sampleProfile()),
              sessionProvider: FakeSessionProvider(
                fakeSession(),
                citizenId: _profileCidNumber,
              ),
              subscriptionService: _HeaderEmptyMembership(),
              // 本机已确认CID相同，隐藏私信等本人操作。 / This machine has confirmed that the citizen number is the same, and I can hide the private message and other personal operations.
              onOpenDirectChat:
                  (context, {required peerUserId, required title}) {
                    peer = peerUserId;
                    return Future<void>.value();
                  },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
    expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
    expect(peer, isNull);
  });

  testWidgets('other profile bell prompts to follow first when not following', (
    tester,
  ) async {
    final api = FakeProfileApi(sampleProfile(following: false));
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: false, api: api),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    // 未关注时铃铛为空心；点它提示先关注（通知归属挂在关注关系上），不发通知请求。 / When you don't follow, the bell is hollow; click it to prompt you to follow first (the notification attribution hangs on the follow-up relationship), and do not send a notification request.
    await tester.tap(find.byIcon(Icons.notifications_outlined));
    await tester.pumpAndSettle();

    expect(find.textContaining('请先关注'), findsOneWidget);
    expect(api.notifyCalls, 0);
  });

  testWidgets('other profile bell mutes notify when following and notifying', (
    tester,
  ) async {
    final api = FakeProfileApi(sampleProfile(following: true, notifying: true));
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: false, api: api),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);

    // 已关注且开通知：铃铛为实心 active；点它静音（enabled=false）。 / Followed and turned on the notification: the bell is solid active; click it to mute (enabled=false).
    expect(find.byIcon(Icons.notifications_active), findsOneWidget);
    await tester.tap(find.byIcon(Icons.notifications_active));
    await tester.pumpAndSettle();

    expect(api.notifyCalls, 1);
    expect(api.lastNotifyEnabled, isFalse);
    // 乐观更新后铃铛转为空心。 / After the optimistic update, the bell turned into a hollow.
    expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);
  });

  testWidgets('本人主页未知会员为灰色，未核实绑定时不补用户码', (tester) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: true, api: FakeProfileApi(sampleProfile())),
      ),
    );
    await tester.pumpAndSettle();
    final badge = tester.widget<IdentityBadge>(find.byType(IdentityBadge));
    expect(badge.style.color, AppTheme.textTertiary);

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用户码'));
    await tester.pumpAndSettle();

    expect(find.byType(UserQrPage), findsNothing);
    expect(find.text('用户码尚未生成'), findsOneWidget);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform本人关注回读三项权威计数并重入缓存', (tester) async {
      final before = sampleProfile();
      final confirmed = CitizenProfile.fromJson({
        ...before.toJson(),
        'is_following': true, 'is_followed_by': true,
        // 故意不同于旧数值加一，验证不在客户端推算服务端计数。 / It is deliberately different from the old value plus one, and the verification is not to calculate the server count on the client.
        'counts': {
          ...(before.toJson()['counts'] as Map<String, dynamic>),
          'following': 13,
          'followers': 77,
          'mutual_following': 6,
        },
      });
      final cache = FakeProfileCache(before);
      final api = _FollowApi(before, confirmed, cache: cache);
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: true,
            api: api,
            cache: cache,
            platform: platform,
            sessionProvider: FakeSessionProvider(
              fakeSession(cidNumber: _profileCidNumber),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.person_add_alt));
      await tester.pumpAndSettle();
      expect(api.followCalls, 1);
      expect(api.refreshes, 1);
      expect(cache.wrote, isTrue);
      for (final label in ['13 关注', '77 关注者', '6 互关']) {
        expect(find.textContaining(label), findsOneWidget);
      }
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox.shrink(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: _headerWrap(
            isSelf: true,
            api: api,
            cache: cache,
            platform: platform,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('13 关注'), findsOneWidget);
      expect(api.refreshes, 1);
      expect(api.followCalls, 1);
      expect(find.byIcon(Icons.person_add_alt), findsOneWidget);
    });
  }
  testWidgets('关注成功后资料回读失败不撤销关系或编造计数', (tester) async {
    final before = sampleProfile();
    final api = _FollowApi(before, before, failRead: true);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: false, api: api),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.how_to_reg), findsOneWidget);
    expect(find.textContaining('128 关注者'), findsOneWidget);
    expect(find.text('关注已更新，资料刷新失败，请下拉刷新'), findsOneWidget);
    expect(api.followCalls, 1);
  });
  testWidgets('资料确认前重复点击不会重复关注或取关', (tester) async {
    final before = sampleProfile();
    final done = Completer<CitizenProfile>();
    final api = _FollowApi(
      before,
      before.copyWith(isFollowing: true),
      pending: done.future,
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: _headerWrap(isSelf: false, api: api),
      ),
    );
    await tester.pumpAndSettle();
    await _queryProfile(tester);
    await tester.tap(find.byIcon(Icons.person_add_alt));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.how_to_reg));
    await tester.pump();
    expect(api.followCalls, 1);
    expect(api.unfollowCalls, 0);
    done.complete(before.copyWith(isFollowing: true));
    await tester.pumpAndSettle();
  });
}

// 验证资料刷新持久限速、同身份并发合并和失败保留。 / Verify durable rate limits for profile refreshes, coalescing concurrent requests for the same identity, and preservation on failure.

class _Sessions extends Fake implements SquareSessionProvider {
  _Sessions(this.binding);
  final IdentityBinding binding;
  int calls = 0;
  bool unavailable = false;
  @override
  Future<String?> currentCitizenId() async => binding.cidNumber;
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    calls++;
    return SquareSessionResolution(
      unavailable
          ? SquareSessionStatus.networkUnavailable
          : SquareSessionStatus.ready,
      session: unavailable
          ? null
          : SquareSession(
              deviceId: testMlsDeviceId,
              sessionToken: 'profile-entry',
              userIdentity: ServiceUserIdentity(
                cidNumber: binding.cidNumber,
                chainId: 'fixture-chain',
                genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
              ),
              accountId: binding.accountId,

              expiresAt: 9999999999999,
              authenticateRequest: fakeMlsRequestHeaders,
            ),
    );
  }
}

class _Api extends CitizenProfileApi implements SquareProfilePostsSource {
  Completer<void>? accessPending;
  int accessChecks = 0;
  @override
  Future<void> requireProfileAccess(
    String targetCid,
    SquareSession session,
  ) async {
    accessChecks++;
    if (accessPending != null) await accessPending!.future;
  }

  _Api(this.result, DateTime Function() now) : super(now: now);
  CitizenProfile result;
  int gets = 0;
  bool fail = false;
  Completer<CitizenProfile>? pending;
  @override
  Future<CitizenProfile> fetchProfile(
    String cidNumber, {
    SquareSession? session,
  }) async {
    gets++;
    if (fail) {
      throw const SquareApiException('network failure', statusCode: 503);
    }
    return pending == null ? result : await pending!.future;
  }

  @override
  Future<List<SquareLocalPost>> fetchLocalPublishedPosts(
    String cidNumber,
  ) async => [];
  @override
  Future<({List<SquarePost> posts, String? nextCursor})> fetchAuthorPosts(
    String cidNumber, {
    SquarePostCategory? category,
    SquarePostType? postType,
    int limit = 20,
    String? cursor,
    SquareSession? session,
  }) async => (posts: <SquarePost>[], nextCursor: null);
}

class _DelayedMedia extends CitizenProfileMediaCache {
  final first = Completer<CitizenProfileMediaSnapshot>();
  int reads = 0;
  @override
  Future<CitizenProfileMediaSnapshot> read(CitizenProfile profile) =>
      ++reads == 1
      ? first.future
      : Future.value(
          const CitizenProfileMediaSnapshot(avatarPath: '/tmp/new-profile.png'),
        );
  @override
  Future<CitizenProfileMediaSnapshot> refresh({
    required CitizenProfile profile,
    required String? avatarUrl,
    required String? bannerUrl,
    required http.Client client,
  }) async => const CitizenProfileMediaSnapshot();
}

class _ProfileTestUser extends CreatorTestUser {
  @override
  Future<CurrentUser?> resolve() async {
    final user = (await super.resolve())!;
    return CurrentUser(
      account: user.account,
      binding: IdentityBinding(
        genesisHash: genesisHash,
        chainId: 'fixture-chain',
        cidNumber: cidNumber,
        accountId: ownerAccountId,
      ),
    );
  }
}

void suite104() {
  late int now;
  late IdentityBinding binding;
  late _Sessions sessions;
  late FakeProfileCache cache;
  late _Api api;
  late CreatorTestUser user;
  late CreatorTestSecurity security;
  DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CitizenProfileApi.resetEntryRefreshMemory();
    now = 1000000;
    user = _ProfileTestUser();
    security = CreatorTestSecurity();
    binding = IdentityBinding(
      genesisHash: f.hash(0),
      chainId: 'fixture-chain',
      cidNumber: f.cidA,
      accountId: f.account(1),

    );
    sessions = _Sessions(binding);
    cache = FakeProfileCache(
      sampleProfile(
        cidNumber: f.cidA,
        displayName: '本地资料',
      ).copyWith(profileAt: 10),
    );
    api = _Api(
      sampleProfile(
        cidNumber: f.cidA,
        displayName: '云端资料',
      ).copyWith(profileAt: 11),
      clock,
    );
  });
  tearDown(() => security.revision.dispose());
  Future<ProfileEntryRefreshResult?> enter({
    _Api? client,
    IdentityBinding? owner,
    _Sessions? provider,
    bool Function()? current,
  }) => (client ?? api).refreshOnEntry(
    f.cidA,
    binding: owner ?? binding,
    sessions: provider ?? sessions,
    cache: cache,
    isCurrentIdentity: current,
  );
  Widget page({
    bool self = true,
    String? target,
    CitizenProfile? initial,
    CitizenProfileMediaCache? media,
  }) => MultiProvider(
    providers: [
      Provider<CurrentUserContext>.value(value: user),
      Provider<AccountSecurityService>.value(value: security),
    ],
    child: TestLanguageApp(
      home: UserProfilePage(
        key: UniqueKey(),
        cidNumber: target ?? f.cidA,
        isSelf: self,
        initialProfile: initial,
        mediaCache: media,
        api: api,
        cache: cache,
        sessionProvider: sessions,
        subscriptionService: _NullMembershipSnapshotService(),
      ),
    ),
  );

  test('10分钟内跨API实例只刷新一次，恰好到期才再次刷新', () async {
    await enter();
    final second = _Api(api.result, clock);
    now += 599999;
    expect(await enter(client: second), isNull);
    expect(sessions.calls, 1);
    expect(second.gets, 0);
    now++;
    await enter(client: second);
    expect(sessions.calls, 2);
    expect(second.gets, 1);
    expect(cache.seed!.displayName, '云端资料');
  });
  test('限速时间持久化，清除进程内任务后仍不重复刷新', () async {
    await enter();
    now += 300000;
    CitizenProfileApi.resetEntryRefreshMemory();
    final another = _Api(api.result, clock);
    expect(await enter(client: another), isNull);
    expect(another.gets, 0);
    expect(sessions.calls, 1);
    expect(
      (await SharedPreferences.getInstance()).getKeys().where(
        (v) => v.startsWith('profile.entry.'),
      ),
      hasLength(1),
    );
  });
  test('失败也占用十分钟窗口，不删除缓存，到期可恢复', () async {
    api.fail = true;
    await expectLater(enter(), throwsA(isA<SquareApiException>()));
    expect(cache.seed!.displayName, '本地资料');
    api.fail = false;
    now += 599999;
    expect(await enter(), isNull);
    expect(api.gets, 1);
    now++;
    await enter();
    expect(api.gets, 2);
    expect(cache.seed!.displayName, '云端资料');
  });
  test('会话失败前已记录窗口，反复进入不重新准备云端会话', () async {
    sessions.unavailable = true;
    await expectLater(enter(), throwsStateError);
    now += 1000;
    expect(await enter(), isNull);
    expect(sessions.calls, 1);
    expect(api.gets, 0);
  });
  test('相同主页相同身份并发进入共享一个任务', () async {
    api.pending = Completer<CitizenProfile>();
    final first = enter();
    final second = enter();
    expect(identical(first, second), isTrue);
    await Future<void>.delayed(Duration.zero);
    api.pending!.complete(api.result);
    await Future.wait([first, second]);
    expect(api.gets, 1);
    expect(sessions.calls, 1);
  });
  test('云端无新版本或版本零保留本地，不重复写库', () async {
    api.result = cache.seed!;
    final same = await enter();
    expect(same!.profile.status, CitizenProfileLoadStatus.unchanged);
    expect(cache.wrote, isFalse);
    now += 600000;
    api.result = api.result.copyWith(profileAt: 0, displayName: '');
    final missing = await enter();
    expect(missing!.profile.status, CitizenProfileLoadStatus.remoteMissing);
    expect(missing.profile.profile.displayName, '本地资料');
    expect(cache.wrote, isFalse);
  });
  test('浏览者绑定不同独立刷新，旧身份迟到不回写', () async {
    api.pending = Completer<CitizenProfile>();
    var oldCurrent = true;
    final first = enter(current: () => oldCurrent);
    final rejected = expectLater(first, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    oldCurrent = false;
    final owner = IdentityBinding(
      genesisHash: f.hash(0),
      chainId: 'fixture-chain',
      cidNumber: f.cidB,
      accountId: f.account(2),

    );
    final fresh = _Api(
      api.result.copyWith(displayName: '新身份结果', profileAt: 12),
      clock,
    );
    await enter(client: fresh, owner: owner, provider: _Sessions(owner));
    api.pending!.complete(api.result);
    await rejected;
    expect(cache.seed!.displayName, '新身份结果');
    expect(fresh.gets, 1);
  });
  testWidgets('本人核对本机身份后显示缓存，后台挂起不显示整页转圈，返回后只更新一次', (tester) async {
    api.pending = Completer<CitizenProfile>();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: page(initial: cache.seed),
      ),
    );
    await tester.pump();
    expect(find.text('本地资料'), findsWidgets);
    expect(find.byType(ProfileHeaderCard), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(sessions.calls, 0);
    expect(api.gets, 0);
    final refresh = tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pump();
    api.pending!.complete(api.result);
    await tester.pumpAndSettle();
    await refresh;
    expect(find.text('云端资料'), findsWidgets);
    expect(cache.seed!.displayName, '云端资料');
    expect(api.gets, 1);
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox(),
      ),
    );
  });
  testWidgets('他人每次进入都等待主动查询，查询失败不公开缓存', (tester) async {
    user.cidNumber = f.cidB;
    user.ownerAccountId = f.account(2);
    sessions = _Sessions(IdentityBinding(
      genesisHash: f.hash(0), chainId: 'fixture-chain',
      cidNumber: f.cidB, accountId: f.account(2),
    ));
    api.fail = true;
    for (var expected = 0; expected < 2; expected++) {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(self: false, initial: cache.seed),
        ),
      );
      await tester.pumpAndSettle();
      expect(sessions.calls, expected);
      expect(api.gets, expected);
      expect(find.text('本地资料'), findsNothing);
      await _queryProfile(tester);
      expect(api.gets, expected + 1);
      expect(find.text('本地资料'), findsNothing);
    }
    expect(api.accessChecks, 0, reason: '受保护资料请求已执行服务端校验');
  });
  testWidgets('普通重进和缓存到期均不准备会话或读取云端', (tester) async {
    for (final advance in [0, 599999, 1]) {
      now += advance;
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: page(initial: cache.seed),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.gets, 0);
      expect(sessions.calls, 0);
      expect(find.text('本地资料'), findsWidgets);
    }
  });
  testWidgets('旧图片缓存读取迟到不能覆盖本次已更新图片', (tester) async {
    cache.seed = cache.seed!.copyWith(
      avatarKey: 'i/${f.cidA}/avatar/${'a' * 64}',
    );
    api.result = cache.seed!;
    final media = _DelayedMedia();
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: page(initial: cache.seed, media: media),
      ),
    );
    await tester.pumpAndSettle();
    await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard))
          .avatarPath,
      '/tmp/new-profile.png',
    );
    media.first.complete(
      const CitizenProfileMediaSnapshot(avatarPath: '/tmp/old-profile.png'),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard))
          .avatarPath,
      '/tmp/new-profile.png',
    );
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: const SizedBox(),
      ),
    );
  });
}

// 验证头像徽章仅消费最终链事实及CID年份边界。 / Verify that the avatar badge only consumes the final chain facts and the CID year boundary.

void suite102() {
  testWidgets('本人头像从服务端权益切换档位色和青色，未知归属维持待查', (tester) async {
    var active = true;
    final user = ServiceUserIdentity(
      cidNumber: f.cidA, chainId: 'fixture-chain', genesisHash: f.hash(0),
    );
    final session = SquareSession(
      accountId: f.account(1), deviceId: testMlsDeviceId, userIdentity: user,
      sessionToken: 'avatar-fixture',
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    final api = SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((r) async {
        expect(r.url.path, '/api/citizenserve/membergate/status');
        return http.Response(jsonEncode(resourceAuthorizationFixture(allowed: active, level: 'spark')), 200);
      }),
    );
    final service = SubscriptionService(api: api);
    addTearDown(api.close);
    addTearDown(() => MembershipAccess.invalidateCitizenAccount(session.accountId));
    await tester.pumpWidget(TestLanguageApp(home: Scaffold(body: Column(children: [
      ProfileAvatar(seed: f.cidA, memberUser: user, watchChain: false, size: 80),
      const ProfileAvatar(seed: f.cidB, watchChain: false, size: 80),
    ]))));
    await tester.runAsync(() => service.authorizeResources(session, forceRefresh: true));
    await tester.pump();
    var badges = tester.widgetList<IdentityBadge>(find.byType(IdentityBadge)).toList();
    expect(badges[0].style.memberLevel, 'spark');
    expect(badges[1].style.color, AppTheme.textTertiary);
    active = false;
    await tester.runAsync(() => service.authorizeResources(session, forceRefresh: true));
    await tester.pump();
    badges = tester.widgetList<IdentityBadge>(find.byType(IdentityBadge)).toList();
    expect(badges[0].style.color, const Color(0xFF06B6D4));
    expect(badges[0].style.memberLevel, isNull);
  });
  testWidgets('他人头像分别显示有效档位、无会员青色及未知中性色', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final viewer = SquareSession(
      sessionToken: 'viewer-avatar-fixture',
      userIdentity: ServiceUserIdentity(cidNumber: f.cidA, chainId: 'fixture-chain', genesisHash: f.hash(0)),
      accountId: f.account(1), deviceId: testMlsDeviceId,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
      authenticateRequest: fakeMlsRequestHeaders,
    );
    final first = ServiceUserIdentity(cidNumber: f.cidB, chainId: 'registry', genesisHash: f.hash(0));
    final second = ServiceUserIdentity(cidNumber: f.cidB, chainId: 'different', genesisHash: f.hash(1));
    final unknown = ServiceUserIdentity(cidNumber: f.cidB, chainId: 'unknown', genesisHash: f.hash(2));
    final levels = AvatarMemberLevels(client: () => SquareApiClient(
      baseUrl: 'https://fixture.test/api/citizenserve',
      httpClient: MockClient((r) async {
        expect(r.url.path, '/api/citizenserve/member/avatar-levels');
        final body = jsonDecode(r.body) as Map;
        return http.Response(jsonEncode({'is_ok':true, 'levels':[
          for (final target in body['targets'] as List)
            {
              'target': target,
              'status': switch ((target as Map)['chain_id']) {
                'registry' => 'active', 'different' => 'inactive', _ => 'unknown',
              },
              'level': target['chain_id'] == 'registry' ? 'spark' : null,
              'valid_for_ms': target['chain_id'] == 'unknown' ? 0 : 10000,
            },
        ]}), 200);
      }),
    ));
    MembershipAccess.rememberCitizenSession(viewer);
    try {
      await tester.pumpWidget(ChangeNotifierProvider<AvatarMemberLevels>.value(
          value: levels,
          child: TestLanguageApp(home: Scaffold(body: Row(children: [
            for (final target in [first, second, unknown])
              ProfileAvatar(
                seed: target.cidNumber, memberUser: target, watchChain: false, size: 40,
                badgeUserContext: _ProfileTestUser(),
              ),
          ]))),
        ));
      await levels.refresh(viewer, [first, second, unknown]);
      await tester.pump();
      final badges = tester.widgetList<IdentityBadge>(find.byType(IdentityBadge)).toList();
      expect(badges.map((badge) => badge.style.color), [
        membershipTierColor('spark'), const Color(0xFF06B6D4), AppTheme.textTertiary,
      ]);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      levels.dispose();
      MembershipAccess.invalidateCitizenAccount(viewer.accountId);
    }
  });

  testWidgets('同号跨链缓存先保持中性，只用当前链目标查询并显示档位', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final viewer = fakeSession();
    final target = ServiceUserIdentity(
      cidNumber: _profileCid,
      chainId: viewer.userIdentity.chainId,
      genesisHash: viewer.userIdentity.genesisHash,
    );
    final foreign = ServiceUserIdentity(
      cidNumber: target.cidNumber,
      chainId: target.chainId,
      genesisHash: f.hash(1),
    );
    final stale = CitizenProfile.fromJson({
      ..._profileJson(displayName: '另一登记链缓存'),
      'avatar_key': null,
      'user': foreign.toJson(),
      'profile_at': 900,
    });
    final current = CitizenProfile.fromJson({
      ..._profileJson(displayName: '当前登记链资料'),
      'avatar_key': null,
      'user': target.toJson(),
      'profile_at': 100,
    });
    final pending = Completer<void>();
    final profileApi = _DeferredProfileApi(current, pending.future);
    final targets = <ServiceUserIdentity?>[];
    final paths = <String>[];
    final levels = AvatarMemberLevels(
      client: () => SquareApiClient(
        baseUrl: 'https://fixture.test/api/citizenserve',
        httpClient: MockClient((request) async {
          paths.add(request.url.path);
          final rows = (jsonDecode(request.body) as Map)['targets'] as List;
          targets.addAll(rows.map(ServiceUserIdentity.fromJson));
          return http.Response(jsonEncode({
            'is_ok': true,
            'levels': [
              for (final key in rows)
                {
                  'target': key,
                  'status': 'active',
                  'level': key['genesis_hash'] == target.genesisHash
                      ? 'spark'
                      : 'democracy',
                  'valid_for_ms': 10000,
                },
            ],
          }), 200);
        }),
      ),
    );
    MembershipAccess.rememberCitizenSession(viewer);
    try {
      await tester.pumpWidget(
        ChangeNotifierProvider<AvatarMemberLevels>.value(
          value: levels,
          child: TestLanguageApp(
            home: UserProfilePage(
              cidNumber: _profileCid,
              isSelf: false,
              initialProfile: stale,
              api: profileApi,
              cache: FakeProfileCache(stale),
              sessionProvider: FakeSessionProvider(viewer),
              currentUserContext: _ProfileTestUser()
                ..cidNumber = viewer.cidNumber
                ..ownerAccountId = viewer.accountId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final badge = find.byType(IdentityBadge);
      expect(tester.widget<IdentityBadge>(badge).style.color, AppTheme.textTertiary);
      expect(targets, isEmpty);
      expect(find.text('另一登记链缓存'), findsNothing);

      unawaited(tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh());
      await tester.pump();
      pending.complete();
      await tester.pumpAndSettle();

      expect(find.text('当前登记链资料'), findsWidgets);
      expect(paths, ['/api/citizenserve/member/avatar-levels']);
      expect(targets, [target]);
      expect(tester.widget<IdentityBadge>(badge).style.memberLevel, 'spark');
      expect(tester.widget<IdentityBadge>(badge).style.color, membershipTierColor('spark'));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      levels.dispose();
      MembershipAccess.invalidateCitizenAccount(viewer.accountId);
    }
  });

  for (final year in [
    '0000',
    '2026',
    '9999',
    '10000',
    '4294967295',
    '4294967296',
    '02026',
  ]) {
    testWidgets('CID年份 $year 的头像身份订阅遵守u32边界', (tester) async {
      final cid = 'CN000-CTZN0-000000001-$year';
      final watched = <String>{};
      final reader = f.Reader();
      reader.behavior = (a, b, citizens, creators) async {
        watched.addAll(citizens);
        return f.snapshot(b, a, citizens: citizens);
      };
      final source = ChainDataService(
        reader: reader,
        getFinalizedHead: () async => f.block(103),
        getGenesisHash: () async => f.hash(0),
        getAccount: () async => f.account(1),
      );
      addTearDown(source.close);
      await source.start();
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: ChangeNotifierProvider<ChainDataService>.value(
            value: source,
            child: TestLanguageApp(
              home: Scaffold(body: ProfileAvatar(seed: cid, size: 80)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final accepted = !['4294967296', '02026'].contains(year);
      expect(watched.contains(cid), accepted);
      expect(
        find.byType(IdentityBadge),
        accepted ? findsOneWidget : findsNothing,
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox(),
        ),
      );
    });
  }
}

// 验证本人资料编辑注销及他人仅用户码菜单。 / Verify the cancellation of personal information editing and other people's only user code menu.

Future<void> _openMenu(WidgetTester tester, {required bool isSelf}) async {
  await tester.pumpWidget(
    Provider<CitizenNetwork>.value(
      value: testCitizenNetwork,
      child: TestLanguageApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              ProfileKebabMenu(
                isSelf: isSelf,
                onUserCode: () {},
                onEditProfile: () {},
                onDeleteAccount: () {},
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byIcon(Icons.more_vert));
  await tester.pumpAndSettle();
}

void suite106() {
  testWidgets('本人主页显示注销用户和编辑资料', (tester) async {
    await _openMenu(tester, isSelf: true);
    expect(find.text('注销用户'), findsOneWidget);
    expect(find.text('编辑资料'), findsOneWidget);
  });

  testWidgets('他人主页只显示用户码', (tester) async {
    await _openMenu(tester, isSelf: false);
    expect(find.text('用户码'), findsOneWidget);
    expect(find.text('二维码'), findsNothing);
    expect(find.text('注销用户'), findsNothing);
    expect(find.text('编辑资料'), findsNothing);
  });
}

// 验证固定用户码的二维码、公开资料、复制及下载入口。 / Verify the QR code of the fixed user code, public information, copy and download the entrance.

/// 用户码展示已保存的 CID 与登记链信息。
void suite110() {
  const cidNumber = 'CN001-CTZN-000000001-2026';
  const displayName = '晨光寻路者';
  const chainId = 'citizenchain-cn';
  const genesisHash =
      '0xabababababababababababababababababababababababababababababababab';
  const qrData =
      '{"p":"QR_V1","k":3,"b":{"c":"$cidNumber","chain_id":"$chainId","genesis_hash":"$genesisHash"}}';

  Future<void> openPage(
    WidgetTester tester, {
    bool isSelf = false,
    TargetPlatform platform = TargetPlatform.android,
    Size size = const Size(411, 914),
    TextScaler textScaler = TextScaler.noScaling,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.padding = platform == TargetPlatform.iOS
        ? const FakeViewPadding(top: 47, bottom: 34)
        : const FakeViewPadding(top: 24, bottom: 16);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final core = await openTestSdk();
    final sdk = core.sdk;
    final document = await sdk.parseQr(qrData);
    addTearDown(() async {
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: const SizedBox(),
        ),
      );
      await sdk.close();
    });
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: Provider<CitizenSdk>.value(
          value: sdk,
          child: TestLanguageApp(
            theme: AppTheme.lightTheme.copyWith(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: child!,
            ),
            home: UserQrPage(
              document: document,
              displayName: displayName,
              isSelf: isSelf,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('用户码显示二维码、三行身份字段、复制和顶部保存入口', (tester) async {
    await openPage(tester);

    expect(find.widgetWithText(AppBar, '用户码'), findsOneWidget);
    expect(find.text('二维码'), findsNothing);
    expect(find.text(displayName), findsWidgets);
    final table = tester.widget<Table>(find.byType(Table));
    expect(table.children, hasLength(3));
    for (final row in table.children) {
      expect(row.children, hasLength(2));
    }
    for (final value in [
      'CID',
      '链ID',
      '创世哈希',
      cidNumber,
      chainId,
      genesisHash,
    ]) {
      expect(find.text(value), findsOneWidget);
    }
    expect(find.byIcon(Icons.copy), findsNWidgets(3));
    expect(find.byIcon(Icons.download_outlined), findsOneWidget);
    expect(find.byType(AppQrImage), findsOneWidget);
  });

  testWidgets('用户码提示扫码添加联系人', (tester) async {
    await openPage(tester);

    expect(find.text('扫描此二维码可添加联系人'), findsOneWidget);
  });

  testWidgets('本人入口标题显示我的用户码', (tester) async {
    await openPage(tester, isSelf: true);

    expect(find.widgetWithText(AppBar, '我的用户码'), findsOneWidget);
  });

  testWidgets('用户码是固定码，不出现任何时效文案', (tester) async {
    await openPage(tester);

    expect(find.textContaining('分钟内有效'), findsNothing);
  });

  testWidgets('在小屏和大字号下三个按钮分别复制完整值', (tester) async {
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await openPage(
      tester,
      size: const Size(320, 480),
      textScaler: TextScaler.linear(1.5),
    );
    for (final label in ['CID', '链ID', '创世哈希']) {
      final button = find.byTooltip('复制$label');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
    }
    expect(copied, [cidNumber, chainId, genesisHash]);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform 用户码上下留白相等，昵称位于二维码下方', (tester) async {
      await openPage(
        tester,
        isSelf: true,
        platform: platform,
        size: platform == TargetPlatform.iOS
            ? const Size(375, 812)
            : const Size(411, 914),
      );

      final qr = tester.element(find.byType(AppQrImage));
      final qrCard = tester.getRect(
        find.byWidget(qr.findAncestorWidgetOfExactType<RepaintBoundary>()!),
      );
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final name = tester.getRect(find.text(displayName));
      final tableFinder = find.byType(Table);
      final table = tester.getRect(tableFinder);
      final footer = tester.getRect(find.text('扫描此二维码可添加联系人'));
      final qrToName = name.top - qrCard.bottom;
      final nameToTable = table.top - name.bottom;

      expect(qrCard.center.dx, closeTo(viewport.center.dx, 0.5));
      expect(qrCard.center.dy, lessThan(viewport.center.dy));
      expect(qrCard.top - viewport.top, closeTo(footer.top - table.bottom, 0.5));
      expect(qrToName, greaterThan(0));
      expect(nameToTable, closeTo(2 * qrToName, 0.5));

      final rows = tester.renderObject<RenderTable>(tableFinder);
      final value = tester.element(find.byTooltip('复制创世哈希'));
      final valueRow = find.byWidget(value.findAncestorWidgetOfExactType<Row>()!);
      final valueHeight = tester.getSize(valueRow).height;
      final labelHeight = tester.getSize(find.text('创世哈希')).height + 16;
      expect(
        rows.getRowBox(2).height -
            (labelHeight > valueHeight ? labelHeight : valueHeight),
        closeTo(AppLayout.scaled(qr, 8), 0.5),
      );
    });
  }

  testWidgets('用户码横屏大字号时可滚动至创世哈希，扫码说明留在安全区', (tester) async {
    await openPage(
      tester,
      isSelf: true,
      platform: TargetPlatform.iOS,
      size: const Size(812, 375),
      textScaler: TextScaler.linear(1.5),
    );

    final copy = find.byTooltip('复制创世哈希');
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    expect(copy.hitTestable(), findsOneWidget);
    final footer = tester.getRect(find.text('扫描此二维码可添加联系人'));
    expect(tester.getBottomLeft(copy).dy, lessThanOrEqualTo(footer.top));
    expect(footer.bottom, lessThanOrEqualTo(375 - 34));
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击下载进入保存流程不抛异常', (tester) async {
    await openPage(tester);

    await tester.tap(find.byIcon(Icons.download_outlined));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(tester.takeException(), isNull);
  });

  test('用户码调用SDK编码，UI标签不进入协议输入', () async {
    final core = await openTestSdk();
    final sdk = core.sdk;
    try {
      final document = await sdk.encodeDocument(
        CitizenQrContent.userContact(
          cidNumber: cidNumber,
          chainId: chainId,
          genesisHash: genesisHash,
        ),
      );
      expect(document.canonicalText, qrData);
      expect(document.kind, CitizenQrKind.userContact);
      expect(document.cidNumber, cidNumber);
      expect(document.chainId, chainId);
      expect(document.genesisHash, genesisHash);
      expect(document.canonicalText, isNot(contains(displayName)));
    } finally {
      await sdk.close();
    }
  });
}

// 验证作者点击回调及缺资料时稳定昵称和头像。 / Verify the stable nickname and avatar when the author clicks callback and missing information.

void suite108() {
  testWidgets('tapping the author region fires onAuthorTap', (tester) async {
    var authorTapped = false;
    var cardTapped = false;

    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: SquarePostCard(
              post: samplePost(text: '正文', displayName: '张三'),
              onTap: () => cardTapped = true,
              onAuthorTap: () => authorTapped = true,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('张三'));
    await tester.pumpAndSettle();

    expect(authorTapped, isTrue);
    expect(cardTapped, isFalse);
  });

  testWidgets('missing author profile uses the stable local name and image', (
    tester,
  ) async {
    await tester.pumpWidget(
      Provider<CitizenNetwork>.value(
        value: testCitizenNetwork,
        child: TestLanguageApp(
          home: Scaffold(
            body: SquarePostCard(post: samplePost(displayName: '')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认昵称稳定种子按身份主键 cid_number（samplePost 作者的 cid）。 / The default nickname stable seed is based on the identity main key cid_number (samplePost author's cid).
    expect(
      find.text(
        ProfilePresentation.forIdentityKey(
          'CN001-CTZN-000000001-2026',
        ).fallbackName,
      ),
      findsOneWidget,
    );
    expect(find.byType(Image), findsWidgets);
  });
}

// 验证资料卡显示完整 CID，同时保留完整身份值和头像种子。

void suite100() {
  testWidgets(
    'profile renders the full CID without changing the identity or avatar seed',
    (tester) async {
      const full = 'CN001-CTZN4-123456789-2026';
      final image = MemoryImage(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
        ),
      );
      await tester.pumpWidget(
        Provider<CitizenNetwork>.value(
          value: testCitizenNetwork,
          child: TestLanguageApp(
            home: Scaffold(
              body: ProfileHeaderCard(
                cidNumber: full,
                profile: null,
                actions: const SizedBox.shrink(),
                avatarImage: image,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('CID：$full'), findsOneWidget);
      expect(find.text('CID：CN001-CTZN4-123456789'), findsNothing);
      expect(
        tester
            .widget<ProfileHeaderCard>(find.byType(ProfileHeaderCard))
            .cidNumber,
        full,
      );
      expect(
        tester.widget<ProfileAvatar>(find.byType(ProfileAvatar)).seed,
        full,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
