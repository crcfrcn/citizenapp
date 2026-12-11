part of 'membership.dart';

/// 本地预检失败没有HTTP状态；服务端仍对每次实际请求独立校验。 / There is no HTTP status for local pre-check failure; the server still checks each actual request independently.
class SquarePreflightException implements Exception {
  const SquarePreflightException(this.message, this.code);
  final String message;
  final String code;
  @override
  String toString() => message;
}

/// 由会员模块拥有实现；网络层只交付真实请求和响应事实。 / It is owned and implemented by the member module; the network layer only delivers real requests and response facts.
abstract interface class SquareResourceGate {
  Future<SquareResourceLease> reserve({
    required String origin,
    required SquareSession session,
    required String operation,
    String? target,
    String? operationId,
    Map<String, int> costs = const {},
    Map<String, Map<String, int>> actions = const {},
  });
  void observe(
    String origin,
    SquareSession session,
    Map<String, dynamic> data, {
    String? path,
    int? sample,
  });
  int sample(String origin, SquareSession session);
  void invalidate(String accountId);
}

abstract interface class SquareResourceLease {
  void sent();
  void finish({
    Map<String, String>? headers,
    ResourceUsage? receipt,
    bool accepted = true,
    bool uncertain = false,
  });
  void cancel();
}

class SquareResourceAuthorization {
  const SquareResourceAuthorization({
    required this.allowed,
    required this.validUntil,
    this.plan,
    this.plans = const [],
    this.usageState,
    this.cleanupAfter,
  });
  final bool allowed;
  final int validUntil;
  final SquareMembershipPlan? plan;
  final List<SquareMembershipPlan> plans;
  final SquareMembershipUsageState? usageState;
  final int? cleanupAfter;
}

/// 会员订阅态（会员独立边界：与身份彻底解耦）。只描述付费订阅本身，不含任何链上身份信息； / Member subscription state (member independent boundary: completely decoupled from identity). Only describe the paid subscription itself, without any on-chain identity information;
/// 身份展示由身份页（myid）单独负责。 / Identity display is solely responsible for the identity page (myid).
class SquareMembershipState {
  const SquareMembershipState({
    required this.active,
    required this.paidUntil,
    this.memberLevel,
    this.subState,
    this.chargeAt = 0,
    this.plans = const <SquareMembershipPlan>[],
    this.usageState,
    this.cleanupAfter,
  });

  final bool active;
  final int paidUntil;
  final String? memberLevel;

  /// 订阅生命周期态（链上单源镜像）：`active`=自动续费授权有效 / / Subscription lifecycle state (single-source mirroring on the chain): `active`= automatic renewal authorization is valid /
  /// `terminated`=到期扣款失败并终止 / `cancelled`=用户已签名取消。 / `terminated`=due deduction failed and terminated / `cancelled`=the user has signed to cancel.
  /// 按钮双态与横幅文案据此判定。 / Button dual state and banner copy are judged according to this.
  final String? subState;

  /// 最近一次真实扣款时间（毫秒）；与 [paidUntil] 组成会员卡当前已付周期展示。 / The latest real deduction time (milliseconds); and [paidUntil] constitute the current paid cycle display of the membership card.
  final int chargeAt;

  final List<SquareMembershipPlan> plans;
  final SquareMembershipUsageState? usageState;
  final int? cleanupAfter;

  SquareMembershipPlan? planForLevel(String? level) {
    if (level == null) return null;
    for (final plan in plans) {
      if (plan.memberLevel == level) return plan;
    }
    return null;
  }

  SquareMembershipPlan? get activePlan =>
      active ? planForLevel(memberLevel) : null;

  /// 有可展示的订阅起止窗口（已支付且起止时间齐备）。 / There is a subscription start and end window that can be displayed (paid and the start and end time is complete).
  bool get hasSubscriptionWindow => active && chargeAt > 0 && paidUntil > 0;
}

class SquareMembershipPlan {
  const SquareMembershipPlan({
    required this.memberLevel,
    required this.displayName,
    required this.fileLimit,
    required this.chat,
    required this.document,
    required this.video,
    required this.article,
    required this.usage,
    this.imageBytes = 0,
    this.imageDimension = 0,
    this.media = const {},
    this.resources = const {},
    this.dailyLimits = const {},
    this.priceFen,
  });

  final String memberLevel;
  final String displayName;

  /// 聊天文件大小上限（字节，会员权益之一，会员独立边界）：自由 10MiB / 民主 100MiB / 薪火 5GiB。 / The upper limit of the chat file size (byte, one of the member's rights and interests, member's independent boundary): free 10MiB / democracy 100MiB / salary fire 5GiB.
  final int fileLimit;
  final SquareChatQuota chat;
  final SquareDocumentQuota document;
  final SquareVideoQuota video;
  final SquareArticleQuota article;
  final SquareMembershipUsageQuota usage;
  final int imageBytes;
  final int imageDimension;

  /// 服务端下发的成品规格及资源额度；空值表示尚未取得，不能授予默认权益。 / The finished product specifications and resource quota issued by the server; the empty value indicates that it has not been obtained and cannot be granted the default rights and interests.
  final Map<String, int> media;
  final Map<String, int> resources;
  final Map<String, int> dailyLimits;

  Map<String, dynamic> toJson() => {
    'member_level': memberLevel,
    'price_fen': priceFen,
    'plan': {
      'member_level': memberLevel,
      'file_limit': fileLimit,
      'video_max_seconds': video.videoMaxSeconds,
      'video_max_bytes': video.videoMaxBytes,
      'article_max_images': article.maxImages,
      'article_max_videos': article.maxVideos,
    },
    'limits': {
      ...media,
      'image_bytes': imageBytes,
      'image_dimension': imageDimension,
      'storage_bytes': usage.storageBytes,
    },
    'resources': resources,
    'daily_limits': dailyLimits,
  };

  /// 原服务端真实价格；未知保持null，不能以0代替。 / The real price of the original server; the unknown remains null and cannot be replaced by 0.
  final int? priceFen;

  /// 提炼展示用短串（卡片与详情页共用，杜绝口径漂移）。 / Refine the short string for display (the card is shared with the detail page to eliminate the caliber drift).
  String get fileSizeLabel => formatBytes(fileLimit);
  String get chatVoiceLabel => _duration(chat.voiceSecs);
  String get chatVideoLabel => _duration(chat.videoSecs);
  String get documentImageLabel => document.imageQuality;
  String get imageBytesLabel => formatBytes(imageBytes);
  String get videoQualityLabel => video.videoQuality;
  String get videoDurationLabel => _duration(video.videoMaxSeconds);
  String get videoBytesLabel => formatBytes(video.videoMaxBytes);
  String get articleImageLabel => article.imageQuality;
  String get articleCoverLabel => article.coverQuality;

  String get storageSizeLabel => formatBytes(usage.storageBytes);

  String get chatFileLabel => '聊天附件：单个 ≤ ${formatBytes(fileLimit)}';

  String get documentLabel =>
      '公文：${document.textMaxChars} 字、${document.maxImages} 张${document.imageQuality}图片';

  String get videoLabel =>
      '视频：${video.textMaxChars} 字配文、1 个${_duration(video.videoMaxSeconds)}${video.videoQuality}视频';

  String get articleLabel =>
      '文章：${article.bodyMaxChars} 字、${article.maxImages} 张${article.imageQuality}图片（含首图）、${article.maxVideos} 个视频、标题 ${article.titleMinChars}-${article.titleMaxChars} 字';

  static String _duration(int seconds) {
    if (seconds >= 3600) return '${seconds ~/ 3600} 小时';
    if (seconds >= 60) return '${seconds ~/ 60} 分钟';
    return '$seconds 秒';
  }

  /// 文件、流量、存储共用1024进制显示；整数额度不以四舍五入改变上限。 / Files, traffic and storage are shared by 1024 decimal display; the integer amount does not change the upper limit by rounding.
  static String formatBytes(int bytes) {
    const units = {
      'TiB': 1024 * 1024 * 1024 * 1024,
      'GiB': 1024 * 1024 * 1024,
      'MiB': 1024 * 1024,
      'KiB': 1024,
    };
    for (final entry in units.entries) {
      if (bytes >= entry.value && bytes % entry.value == 0) {
        return '${bytes ~/ entry.value} ${entry.key}';
      }
    }
    for (final entry in units.entries) {
      if (bytes >= entry.value) {
        return '${(bytes / entry.value).toStringAsFixed(2)} ${entry.key}';
      }
    }
    return '$bytes B';
  }
}

/// CitizenServe 下发的聊天权益。只有 [SquareMembershipState.activePlan] 存在时才可使用； / Chat rights issued by CitizenServe. It can only be used when [SquareMembershipState.activePlan] exists;
/// 无会员不会构造虚假的自由会员权益。 / No members will not construct false free membership rights and interests.
class SquareChatQuota {
  const SquareChatQuota({
    required this.textEnabled,
    required this.emojiEnabled,
    required this.stickerEnabled,
    required this.imageEnabled,
    required this.voiceSecs,
    required this.videoSecs,
    required this.voiceCallEnabled,
    required this.videoCallEnabled,
  });

  final bool textEnabled;
  final bool emojiEnabled;
  final bool stickerEnabled;
  final bool imageEnabled;
  final int voiceSecs;
  final int videoSecs;
  final bool voiceCallEnabled;
  final bool videoCallEnabled;
}

/// 公文额度结构与 Worker `document` 对象逐字段对应。 / The official document quota structure corresponds to the Worker `document` object field by field.
class SquareDocumentQuota {
  const SquareDocumentQuota({
    required this.textMaxChars,
    required this.imageQuality,
    required this.maxImages,
  });

  final int textMaxChars;
  final String imageQuality;
  final int maxImages;
}

/// 视频额度结构与 Worker `video` 对象逐字段对应。 / The video quota structure corresponds to the Worker `video` object field by field.
class SquareVideoQuota {
  const SquareVideoQuota({
    required this.textMaxChars,
    required this.videoQuality,
    required this.videoMaxSeconds,
    required this.videoMaxBytes,
  });

  final int textMaxChars;
  final String videoQuality;
  final int videoMaxSeconds;

  /// 单个发布视频体积上限（整数字节，1024进制展示）：自由 12MiB / 民主 200MiB / 薪火 1800MiB。 / Single published video volume limit (integer byte, 1024 decimal display): free 12MiB / democracy 200MiB / fire 1800MiB.
  final int videoMaxBytes;
}

/// 文章额度结构与 Worker `article` 对象逐字段对应。 / The article quota structure corresponds to the Worker `article` object field by field.
class SquareArticleQuota {
  const SquareArticleQuota({
    required this.titleMinChars,
    required this.titleMaxChars,
    required this.bodyMaxChars,
    required this.coverQuality,
    required this.imageQuality,
    required this.maxImages,
    required this.maxVideos,
  });

  final int titleMinChars;
  final int titleMaxChars;
  final int bodyMaxChars;
  final String coverQuality;
  final String imageQuality;
  final int maxImages;
  final int maxVideos;
}

/// 服务端唯一广场空间上限；不再包含周期或并发额度。 / The server's sole square-storage capacity limit; it no longer includes periodic or concurrency quotas.
class SquareMembershipUsageQuota {
  const SquareMembershipUsageQuota({required this.storageBytes});

  /// 当前档位允许占用的总存储空间（整数字节，1024进制展示），不随订阅周期重置。 / The current gear allows the total storage space occupied (integer bytes, 1024 decimal display), which is not reset with the subscription cycle.
  final int storageBytes;
}

/// 当前会员已用量与未过期上传预留的合计；手机端只用于发布前预检。 / The total amount of current members' usage and unexpired uploads reserved; the mobile terminal is only used for pre-inspection before release.
class SquareMembershipUsageState {
  const SquareMembershipUsageState({
    this.usedBytes = 0,
    this.reservedBytes = 0,
    this.dayStart = 0,
    this.daily = const {},
    this.observedAt = 0,
    this.attachment,
  });

  final int usedBytes;
  final int reservedBytes;
  final int dayStart;
  final Map<String, int> daily;
  final int observedAt;
  final Map<String, dynamic>? attachment;

  Map<String, dynamic> toJson() => {
    'used_bytes': usedBytes,
    'reserved_bytes': reservedBytes,
    'day_start': dayStart,
    'daily': daily,
    'observed_at': observedAt,
    if (attachment != null) 'attachment': attachment,
  };
}

/// 复用已认证 HTTP 传输读取当前会话的资源许可。
mixin MembershipClient {
  Future<Map<String, dynamic>> requestAuthenticatedJson(
    String path,
    SquareSession session,
  );

  /// 服务端只交付本次资源许可、规则和实际用量。 / The server only delivers the resource license, rules and actual usage.
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async {
    return MembershipApi.decodeResourceAuthorization(
      await requestAuthenticatedJson('/membergate', session),
    );
  }
}

abstract final class MembershipApi {
  static SquareResourceAuthorization decodeLocalPublicationAuthorization(
    Map<String, dynamic> data,
    SquareSession session,
  ) {
    if (!session.matchesLocalMembergate(data['gate'])) {
      throw const SquareApiException(
        '本地会员门禁响应与当前会话不一致',
        errorCode: 'square_local_entitlement_unavailable',
      );
    }
    final authorization = decodeResourceAuthorization(data);
    if (authorization.validUntil > session.expiresAt) {
      throw const SquareApiException('本地会员门禁期限超过当前会话');
    }
    return authorization;
  }

  static SquareResourceAuthorization decodeResourceAuthorization(
    Map<String, dynamic> data,
  ) {
    final authorization = data['authorization'];
    final gate = data['gate'];
    if (data['is_ok'] != true ||
        authorization is! Map<String, dynamic> ||
        authorization['allowed'] is! bool ||
        gate is! Map<String, dynamic> ||
        gate['valid_until'] is! int ||
        (gate['valid_until'] as int) <= 0 ||
        (gate['valid_until'] as int) > 9007199254740991 ||
        data['usage'] is! Map<String, dynamic> ||
        data.containsKey('membergate') ||
        data.containsKey('membergate_active') ||
        data.containsKey('final_hash')) {
      throw const SquareApiException('资源授权响应不完整');
    }
    final plans = decodeMembershipPlans(data['plans']);
    final raw = authorization['plan'];
    if (authorization['allowed'] == true && raw is! Map<String, dynamic> ||
        authorization['allowed'] == false && raw != null) {
      throw const SquareApiException('资源授权档位无效');
    }
    return SquareResourceAuthorization(
      allowed: authorization['allowed'] as bool,
      validUntil: gate['valid_until'] as int,
      plan: raw == null
          ? null
          : _parseMembershipPlan(raw as Map<String, dynamic>),
      plans: plans,
      usageState: decodeMembershipUsage(data['usage']),
      cleanupAfter: decodeCleanupNotice(data['storage_cleanup_notice']),
    );
  }

  static int? decodeCleanupNotice(Object? value) {
    if (value == null) return null;
    if (value is! Map<String, dynamic> ||
        value['notified_at'] is! int ||
        value['cleanup_after'] is! int ||
        value['storage_limit_bytes'] is! int ||
        (value['storage_limit_bytes'] as int) <= 0 ||
        (value['notified_at'] as int) <= 0 ||
        value['cleanup_after'] != (value['notified_at'] as int) + 86400000) {
      throw const SquareApiException('会员存储清理提醒无效');
    }
    return value['cleanup_after'] as int;
  }

  static List<SquareMembershipPlan> decodeMembershipPlans(Object? value) {
    if (value is! List || value.any((row) => row is! Map<String, dynamic>)) {
      throw const SquareApiException("会员档位响应不完整");
    }
    final plans = value
        .whereType<Map<String, dynamic>>()
        .map(_parseMembershipPlan)
        .toList(growable: false);
    if (plans.length != 3 ||
        plans.map((p) => p.memberLevel).toSet().length != 3) {
      throw const SquareApiException('会员三档额度响应不完整');
    }
    return List.unmodifiable(plans);
  }

  static Map<String, int> _quotaMap(Object? value, List<String> fields) {
    if (value is! Map<String, dynamic> ||
        fields.any((key) => !value.containsKey(key))) {
      throw const SquareApiException('会员额度或用量响应不完整');
    }
    final result = <String, int>{};
    for (final entry in value.entries) {
      if (entry.value is! int ||
          entry.value < 0 ||
          entry.value > 9007199254740991) {
        throw const SquareApiException('会员额度或用量无效');
      }
      result[entry.key] = entry.value as int;
    }
    return Map.unmodifiable(result);
  }

  static SquareMembershipPlan _parseMembershipPlan(Map<String, dynamic> data) {
    final level = _requireString(data, 'member_level');
    final name =
        membershipTierName(level) ?? (throw const SquareApiException('会员档位未知'));
    final plan = data['plan'], limits = data['limits'];
    const planKeys = {
      'member_level',
      'file_limit',
      'video_max_seconds',
      'video_max_bytes',
      'article_max_images',
      'article_max_videos',
    };
    if (plan is Map &&
        (plan.length != planKeys.length ||
            !plan.keys.every(planKeys.contains))) {
      throw const SquareApiException('会员规格版本不一致');
    }

    if (plan is! Map<String, dynamic> ||
        limits is! Map<String, dynamic> ||
        plan['member_level'] != level) {
      throw const SquareApiException('会员额度响应不完整');
    }
    int quota(Map<String, dynamic> source, String key) {
      final value = source[key];
      if (value is! int || value < 0 || value > 9007199254740991) {
        throw const SquareApiException('会员额度无效');
      }
      return value;
    }

    final media = _quotaMap(limits, const [
      'image_bytes',
      'image_dimension',
      'storage_bytes',
      'image_quality',
      'thumbnail_bytes',
      'thumbnail_dimension',
      'thumbnail_quality',
      'cover_bytes',
      'cover_dimension',
      'cover_quality',
      'video_width',
      'video_height',
      'video_total_bitrate',
      'video_peak_bitrate',
      'audio_bitrate',
      'video_frame_rate',
      'keyframe_secs',
      'audio_sample_rate',
    ]);
    final resources = _quotaMap(data['resources'], const ['attachment_bytes']);
    final dailyLimits = _quotaMap(
      data['daily_limits'],
      data['daily_limits'] is Map
          ? (data['daily_limits'] as Map).keys.cast<String>().toList()
          : const [],
    );
    if (dailyLimits.isEmpty || dailyLimits.values.any((v) => v <= 0)) {
      throw const SquareApiException('每日资源额度无效');
    }
    final imageQuality = '${quota(limits, 'image_dimension')}px';
    final videoQuality = '${quota(limits, 'video_height')}p';
    return SquareMembershipPlan(
      memberLevel: level,
      displayName: name,
      fileLimit: quota(plan, 'file_limit'),
      imageBytes: quota(limits, 'image_bytes'),
      imageDimension: quota(limits, 'image_dimension'),
      media: media,
      resources: resources,
      dailyLimits: dailyLimits,
      // 保留既有三档聊天展示能力；授权仍由实际会话和宿主聊天许可决定。 / Retain the existing three-file chat display capability; the authorization is still determined by the actual session and the host chat license.
      chat: const SquareChatQuota(
        textEnabled: true,
        emojiEnabled: true,
        stickerEnabled: true,
        imageEnabled: true,
        voiceSecs: 180,
        videoSecs: 180,
        voiceCallEnabled: true,
        videoCallEnabled: true,
      ),
      // 文本/标题上限来自既有发布协议，动态媒体/周期/存储额度只读服务器plan/limits。 / The text/title upper limit comes from the existing release protocol, and the dynamic media/cycle/storage quota is read-only server plan/limits.
      document: SquareDocumentQuota(
        textMaxChars: 300,
        imageQuality: imageQuality,
        maxImages: 9,
      ),
      video: SquareVideoQuota(
        textMaxChars: 300,
        videoQuality: videoQuality,
        videoMaxSeconds: quota(plan, 'video_max_seconds'),
        videoMaxBytes: quota(plan, 'video_max_bytes'),
      ),
      article: SquareArticleQuota(
        titleMinChars: 10,
        titleMaxChars: 50,
        bodyMaxChars: 30000,
        coverQuality: '${quota(limits, 'cover_dimension')}px',
        imageQuality: imageQuality,
        maxImages: quota(plan, 'article_max_images'),
        maxVideos: quota(plan, 'article_max_videos'),
      ),
      usage: SquareMembershipUsageQuota(
        storageBytes: quota(limits, 'storage_bytes'),
      ),
    );
  }

  static SquareMembershipUsageState decodeMembershipUsage(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const SquareApiException('会员用量响应缺失');
    }
    for (final field in [
      'used_bytes',
      'reserved_bytes',
      'day_start',
      'observed_at',
    ]) {
      final count = value[field];
      if (count is! int || count < 0 || count > 9007199254740991) {
        throw const SquareApiException('会员用量响应无效');
      }
    }
    final attachment = value['attachment'];
    if (attachment != null) {
      if (attachment is! Map<String, dynamic> ||
          !const {'available', 'unavailable'}.contains(attachment['status'])) {
        throw const SquareApiException('聊天存量状态无效');
      }
      if (attachment['status'] == 'available') {
        for (final key in ['observed_at', 'bytes']) {
          final n = attachment[key];
          if (n is! int || n < 0 || n > 9007199254740991) {
            throw const SquareApiException('聊天存量无效');
          }
        }
      }
    }
    return SquareMembershipUsageState(
      usedBytes: value['used_bytes'] as int,
      reservedBytes: value['reserved_bytes'] as int,
      dayStart: value['day_start'] as int,
      daily: _quotaMap(
        value['daily'],
        value['daily'] is Map
            ? (value['daily'] as Map).keys.cast<String>().toList()
            : const [],
      ),
      observedAt: value['observed_at'] as int,
      attachment: attachment == null
          ? null
          : Map<String, dynamic>.unmodifiable(
              attachment as Map<String, dynamic>,
            ),
    );
  }

  static String _requireString(Map<String, dynamic> data, String key) {
    final value = data[key];
    if (value is String && value.isNotEmpty) return value;
    throw SquareApiException('广场服务响应缺少 $key');
  }
}

abstract interface class CreatorApi {
  Future<CreatorSubscriberPage> fetchSubscribers(
    SquareSession session, {
    String? cursor,
  });
  Future<void> registerSubscription({
    required SquareSession session,
    required String creatorCid,
    required int finalBlock,
  });
}

class CreatorSubscriberPage {
  const CreatorSubscriberPage({required this.cidNumbers, this.nextCursor});
  final List<String> cidNumbers;
  final String? nextCursor;
}

class CreatorView {
  const CreatorView({required this.plan, required this.subscription});

  final CreatorPlan? plan;
  final CreatorSubscriptionState? subscription;
}

class CreatorSubscriptionState {
  const CreatorSubscriptionState({
    required this.tierId,
    required this.billingPeriod,
    required this.subState,
    required this.paidUntil,
  });

  final String tierId;
  final String billingPeriod;
  final String subState;
  final int paidUntil;
}

class CreatorApiException implements Exception {
  const CreatorApiException(this.message, {this.statusCode, this.errorCode});
  final String message;
  final int? statusCode;
  final String? errorCode;
  @override
  String toString() => 'CreatorApiException: $message';
}

class CreatorApiHttp implements CreatorApi {
  CreatorApiHttp({String? baseUrl, http.Client? httpClient})
    : baseUrl = SquareApiConfig.normalizeBaseUrl(
        baseUrl ?? SquareApiConfig.defaultBaseUrl,
      ),
      _http = HttpsOnlyClient(httpClient ?? http.Client());
  final String baseUrl;
  final http.Client _http;
  final Map<(SquareSession, Uri), Future<Map<String, dynamic>>> _reads = {};
  Future<Map<String, dynamic>> _request(
    String method,
    String path,
    SquareSession s, {
    Map<String, Object?>? body,
  }) async {
    await s.validateCurrent();
    final uri = Uri.parse('$baseUrl$path');
    final encoded = body == null ? '' : jsonEncode(body);
    final sign = s.authenticateRequest;
    if (sign == null) {
      throw const CreatorApiException('MLS请求认证未就绪');
    }
    final headers = {
      'content-type': 'application/json; charset=utf-8',
      'authorization': 'Bearer ${s.sessionToken}',
      ...await squareRequestHeaders(
        method: method,
        uri: uri,
        body: encoded,
        sessionToken: s.sessionToken,
        authenticate: sign,
      ),
    };
    final response =
        await (method == 'GET'
                ? _http.get(uri, headers: headers)
                : _http.put(uri, headers: headers, body: encoded))
            .timeout(const Duration(seconds: 20));
    await s.validateCurrent();
    final raw = jsonDecode(response.body);
    if (raw is! Map<String, dynamic>) {
      throw const CreatorApiException('登记响应无效');
    }
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        raw['is_ok'] != true) {
      throw CreatorApiException(
        '创作者请求失败',
        statusCode: response.statusCode,
        errorCode: raw['error_code'] as String?,
      );
    }
    return raw;
  }

  @override
  Future<CreatorSubscriberPage> fetchSubscribers(
    SquareSession session, {
    String? cursor,
  }) async {
    final path =
        '/membergate/creator/subscribers${cursor == null ? '' : '?cursor=${Uri.encodeQueryComponent(cursor)}'}';
    final uri = Uri.parse('$baseUrl$path');
    final key = (session, uri);
    final pending = _reads.putIfAbsent(
      key,
      () => _request('GET', path, session),
    );
    late Map<String, dynamic> data;
    try {
      data = await pending;
    } finally {
      if (identical(_reads[key], pending)) {
        _reads.remove(key);
      }
    }
    final list = data['cid_numbers'];
    final next = data['next_cursor'];
    if (list is! List ||
        list.any(
          (v) =>
              v is! String ||
              !RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$').hasMatch(v),
        ) ||
        next != null && next is! String) {
      throw const CreatorApiException('登记分页无效');
    }
    return CreatorSubscriberPage(
      cidNumbers: List<String>.from(list),
      nextCursor: next as String?,
    );
  }

  @override
  Future<void> registerSubscription({
    required SquareSession session,
    required String creatorCid,
    required int finalBlock,
  }) async {
    await _request(
      'PUT',
      '/membergate/creators/${Uri.encodeComponent(creatorCid)}/subscription',
      session,
      body: {'final_block': finalBlock},
    );
  }

  void close() => _http.close();
}

class FakeCreatorApi implements CreatorApi {
  FakeCreatorApi({this.subscribers = const []});
  final List<String> subscribers;
  final Set<String> registered = {};
  @override
  Future<CreatorSubscriberPage> fetchSubscribers(
    SquareSession session, {
    String? cursor,
  }) async => CreatorSubscriberPage(cidNumbers: subscribers);
  @override
  Future<void> registerSubscription({
    required SquareSession session,
    required String creatorCid,
    required int finalBlock,
  }) async {
    registered.add(creatorCid);
  }
}

/// 同一最终块、已登记集合的有效人数与预计月收入；不代表结算收入。 / The same final block, the valid number of registered collections and the expected monthly income; does not represent the settlement income.
