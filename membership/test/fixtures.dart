import 'package:citizen_system/session.dart' show ServiceUserIdentity;

import 'dart:typed_data';

import 'package:citizen_chain/subscription.dart';
import 'package:citizen_system/session.dart'
    show SquareSession, SquareSessionStatus;
import '../../chat/test/authentication.dart';
import 'package:citizen_user/user.dart'
    show SquareSessionProvider, SquareSessionResolution;
import 'package:citizen_user/user.dart' show FinalizedIdentityResolver;
import 'package:citizen_membership/membership.dart';
// 提供创作者、会员和主页测试共用的夹具。 / Provide fixtures shared by creators, members and homepage tests.

import '../../system/test/sdk.dart' show testCitizenNetwork;
import 'package:citizen_chain/service.dart';
import 'package:citizen_system/sdk.dart';
import '../../chain/test/fixtures.dart' as f;
import 'package:citizen_user/user.dart' show AccountSecurityService;
import 'package:citizen_user/user.dart'
    show CidBusinessDecision, CidBusinessGate, CidBusinessStatus;
import 'package:citizen_user/user.dart'
    show CurrentUser, CurrentUserContext, IdentityBinding;
import '../../system/test/language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

// 提供创作者页面的身份、门禁和服务测试端口。 / Provide the identity, access control and service test port of the creator's page.

class CreatorTestUser extends Fake implements CurrentUserContext {
  String ownerAccountId = f.account(1);
  String cidNumber = f.cidA;
  int bindRev = 1;
  String genesisHash = f.hash(0);
  @override
  Future<CurrentUser?> resolve() async => CurrentUser(
    account: CitizenWalletStateAccount(
      accountId: ownerAccountId,
      cc58Address: citizenCc58FromAccountId(testCitizenNetwork, ownerAccountId),
      name: '测试',
      walletIndex: 0,
      accountIndex: 0,
      isDefault: true,
      createdAtMillis: BigInt.one,
      signMode: CitizenWalletSignMode.hot,
    ),
    binding: IdentityBinding(
      genesisHash: genesisHash,
      accountId: ownerAccountId,
      cidNumber: cidNumber,
      bindRev: bindRev,
    ),
  );
}

class CreatorTestGate extends Fake implements CidBusinessGate {
  CreatorTestGate(this.user);
  final CreatorTestUser user;
  Future<CidBusinessDecision>? decision;
  @override
  final revision = ValueNotifier<int>(0);
  @override
  Future<CidBusinessDecision> resolve() =>
      decision ??
      Future.value(
        CidBusinessDecision(CidBusinessStatus.ready, cidNumber: user.cidNumber),
      );
}

class CreatorTestSecurity extends Fake implements AccountSecurityService {
  @override
  final revision = ValueNotifier<int>(0);
}

class CreatorTestService extends Fake implements CreatorService {
  int loadCalls = 0;
  int cacheCalls = 0;
  Future<CreatorOverview?> Function(String)? readOverview;
  Future<CreatorPageData> Function()? refresh;
  @override
  Future<CreatorOverview?> cachedOverview(String cid) async {
    cacheCalls++;
    return readOverview == null ? null : await readOverview!(cid);
  }

  @override
  Future<CreatorPageData> load({String? expectedCidNumber}) async {
    loadCalls++;
    return refresh == null ? const CreatorPageData() : await refresh!();
  }
}

Widget creatorTestApp({
  required ChainDataService source,
  required CreatorTestUser user,
  required CreatorTestService service,
  CreatorTestGate? gate,
  CreatorTestSecurity? security,
  Widget? home,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<ChainDataService>.value(value: source),
    Provider<CurrentUserContext>.value(value: user),
    Provider<CidBusinessGate>.value(value: gate ?? CreatorTestGate(user)),
    if (security != null)
      Provider<AccountSecurityService>.value(value: security),
  ],
  child: TestLanguageApp(home: home ?? CreatorPage(service: service)),
);

class ResourceSessions extends Fake implements SquareSessionProvider {
  final session = SquareSession(
    deviceId: testMlsDeviceId,
    sessionToken: 'resource-token',
    userIdentity: ServiceUserIdentity(
      cidNumber: testMlsCidNumber,
      chainId: 'fixture-chain',
      genesisHash:
          '0x0000000000000000000000000000000000000000000000000000000000000000',
    ),
    accountId: testMlsAccountId,

    expiresAt: 9999999999999,
    authenticateRequest: fakeMlsRequestHeaders,
  );
  @override
  Future<SquareSessionResolution> resolveSession({
    bool refresh = false,
  }) async =>
      SquareSessionResolution(SquareSessionStatus.ready, session: session);
}

class ResourceIdentity extends Fake implements FinalizedIdentityResolver {}

// 提供合成会员资源规则和公开展示样例，不替代生产额度真源。 / Provide synthetic member resource rules and public display samples, which do not replace the real source of production quota.

// 提供合成会员资源规则和公开展示样例，不替代生产额度真源。 / Provide synthetic member resource rules and public display samples, which do not replace the real source of production quota.

// 原有公共会员样本只定义一次；不注册业务测试，也不替代服务端真源。 / The original public member sample is only defined once; it does not register for business testing, nor does it replace the true source of the server.
Map<String, dynamic> membergatePlanFixture(String level, {int? price}) {
  const kib = 1024, mib = 1024 * kib, gib = 1024 * mib, tib = 1024 * gib;
  final v = switch (level) {
    'democracy' => (
      800 * kib,
      1600,
      72,
      1280,
      720,
      800000,
      1200000,
      96000,
      1800,
      200 * mib,
      tib,
      15000,
      100 * mib,
      5 * gib,
      256,
      2 * gib,
      5 * gib,
      50,
      3,
    ),
    'spark' => (
      1200 * kib,
      1920,
      78,
      1920,
      1080,
      1200000,
      1800000,
      128000,
      10800,
      1800 * mib,
      10 * tib,
      50000,
      5 * gib,
      12 * gib,
      1024,
      10 * gib,
      50 * gib,
      100,
      10,
    ),
    _ => (
      400 * kib,
      1280,
      65,
      854,
      480,
      450000,
      675000,
      64000,
      180,
      12 * mib,
      256 * gib,
      5000,
      10 * mib,
      gib,
      128,
      512 * mib,
      gib,
      20,
      1,
    ),
  };
  return {
    'member_level': level,
    'price_fen': price,
    'plan': {
      'member_level': level,
      'file_limit': v.$13,
      'video_max_seconds': v.$9,
      'video_max_bytes': v.$10,
      'article_max_images': v.$18,
      'article_max_videos': v.$19,
    },
    'limits': {
      'image_bytes': v.$1,
      'image_dimension': v.$2,
      'image_quality': v.$3,
      'storage_bytes': v.$11,
      'thumbnail_bytes': 80 * kib,
      'thumbnail_dimension': 360,
      'thumbnail_quality': 65,
      'cover_bytes': 120 * kib,
      'cover_dimension': 540,
      'cover_quality': 70,
      'video_width': v.$4,
      'video_height': v.$5,
      'video_total_bitrate': v.$6,
      'video_peak_bitrate': v.$7,
      'audio_bitrate': v.$8,
      'video_frame_rate': 30,
      'keyframe_secs': 2,
      'audio_sample_rate': 48000,
    },
    'resources': {'attachment_bytes': v.$14},
    'daily_limits': {
      'media_requests': v.$12,
      'delivery_bytes': v.$17,
      'upload_bytes': v.$16,
      'attachment_begins': v.$15,
    },
  };
}

List<SquareMembershipPlan> membergatePlansFixture([
  Map<String, int> prices = const {},
]) => MembershipApi.decodeMembershipPlans([
  for (final level in const ['freedom', 'democracy', 'spark'])
    membergatePlanFixture(level, price: prices[level]),
]);
Map<String, dynamic> membergateUsageFixture() => {
  'used_bytes': 0,
  'reserved_bytes': 0,
  'day_start': 0,
  'daily': {
    'media_requests': 0,
    'upload_bytes': 0,
    'delivery_bytes': 0,
    'attachment_begins': 0,
  },
  'observed_at': 1000,
};

/// 合成规则只用于验证服务端下发值会生效；不是产品额度来源。 / The synthetic rule is only used to verify that the value issued by the server will take effect; it is not the source of the product quota.
Map<String, dynamic> preflightGateFixture(
  SquareSession s, {
  int? now,
  int limit = 2,
}) {
  final time = now ?? DateTime.now().millisecondsSinceEpoch;
  return {
    'version': 2,
    'cid_number': s.cidNumber,
    'account_id': s.accountId,
    'device_id': s.deviceId,
    'server_time': time,
    'valid_until': time + 60000,
    'day_start': time ~/ 86400000 * 86400000,
    'day_millis': 86400000,
    'rules': {
      'chat': {'self': 'base', 'other': 'base'},
      'media': {'self': 'member', 'other': 'member'},
      'profile_asset': {'self': 'base', 'other': 'member'},
    },
    'daily_limits': {'media_requests': limit, 'delivery_bytes': 10},
    'device_limits': {
      'window_millis': 60000,
      'frames': 2,
      'frame_bytes': 1024,
      'pings': 1,
      'ping_bytes': 64,
    },
    'resource_actions': {
      'chat_command': [
        {'metric': 'media_requests', 'amount': 'one'},
      ],
      'media_request': [
        {'metric': 'media_requests', 'amount': 'one'},
      ],
      'media_body': [
        {'metric': 'delivery_bytes', 'amount': 'bytes'},
      ],
      'profile_read': [
        {'metric': 'media_requests', 'amount': 'one'},
      ],
    },
    'profile_media': {
      'content_type': 'image/webp',
      'avatar_bytes': 512,
      'banner_bytes': 1024,
    },
  };
}

/// 服务端业务授权夹具，不包含链上身份、订阅或价格。 / Server-side business authorization fixtures does not include on-chain identity, subscription or price.
Map<String, dynamic> resourceAuthorizationFixture({
  bool allowed = true,
  String level = 'freedom',
  int validUntil = 9999999999999,
}) {
  final plans = [
    for (final name in ['freedom', 'democracy', 'spark'])
      membergatePlanFixture(name)..remove('price_fen'),
  ];
  return {
    'is_ok': true,
    'authorization': {
      'allowed': allowed,
      'plan': allowed
          ? plans.firstWhere((p) => p['member_level'] == level)
          : null,
    },
    'plans': plans,
    'usage': membergateUsageFixture(),
    'storage_cleanup_notice': null,
    'gate': {'valid_until': validUntil},
  };
}

_LightMembership? _lightMembership;
void setChatLightData(String cid, int? maximum) {
  if (maximum == null) {
    _lightMembership?.stale = true;
    return;
  }
  final session = MembershipAccess.currentSession!;
  final source = _LightMembership(session, maximum > 0);
  _lightMembership = source;
  SubscriptionService(chainData: source, identityResolver: _UnusedIdentity());
  final plan = membergatePlanFixture('freedom')..remove('price_fen');
  (plan['plan'] as Map)['file_limit'] = maximum;
  MembershipAccess.resourceGate.observe('https://fixture.test', session, {
    'gate': {
      ...preflightGateFixture(session),
      'plans': [
        plan,
        for (final level in ['democracy', 'spark'])
          membergatePlanFixture(level)..remove('price_fen'),
      ],
    },
  });
}

class _UnusedIdentity implements FinalizedIdentityResolver {
  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnimplementedError('UI hint does not resolve identity');
}

class _LightMembership implements ChainDataService {
  _LightMembership(SquareSession s, bool active)
    : snapshot = ChainDataSnapshot(
        genesisHash: '0x${'00' * 32}',
        accountId: s.accountId,
        block: CitizenBlockRef(
          hash: '0x${'11' * 32}',
          number: BigInt.one,
          finality: CitizenBlockFinality.finalized,
        ),
        chainNowMs: 1000,
        ownCid: s.cidNumber,
        citizens: {
          s.cidNumber: ChainCitizenData(
            cidNumber: s.cidNumber,
            identity: CitizenIdentityChainSnapshot(
              cidNumber: s.cidNumber,
              accountId: Uint8List(32),
              bindRev: 1,
              votingIdentity: null,
            ),
            platform: active
                ? ChainSubscriptionState(
                    plan: const ChainSubscriptionPlan.platform('freedom'),
                    startedAt: 1,
                    chargeAt: 1,
                    chargeFen: BigInt.one,
                    paidUntil: DateTime.now().millisecondsSinceEpoch + 60000,
                    subState: 'active',
                    priceFen: BigInt.one,
                    suspendReason: null,
                  )
                : null,
            creatorTiers: null,
          ),
        },
        subscriptions: const {},
        prices: const {},
      );
  @override
  Future<ChainDataSnapshot?> refresh() async => snapshot;
  bool stale = false;
  @override
  bool get isStale => stale;
  @override
  final ChainDataSnapshot snapshot;
  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnimplementedError('unused light boundary');
}
