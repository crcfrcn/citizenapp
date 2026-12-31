part of 'user.dart';

// 提供跨功能共用的公民服务请求、认证头及响应解析。 / Provide cross-functional shared citizen service requests, authentication headers and response analysis.

// 以当前会话和请求证明访问公民服务API，严格解析业务响应和错误。 / Access the citizen service API with the current session and request proof, and strictly analyze business responses and errors.

enum SquareAuthenticationRequest {
  session('/user/sessions', SquareApiStage.session),
  deviceChallenge('/user/devices', SquareApiStage.registration),
  deviceRegistration('/user/devices', SquareApiStage.registration),
  walletLookup('/user/devices', SquareApiStage.registration);

  const SquareAuthenticationRequest(this.path, this.stage);

  final String path;
  final SquareApiStage stage;

  // 诊断只使用产品固定路由，避免记录域名配置、查询参数和认证头。
  String get route => '${Uri.parse(SquareApiConfig.prodBaseUrl).path}$path';

  void _recordParseFailure(int statusCode, String code) {
    if (!AppLog.diagnosticsEnabled) return;
    final ms = DateTime.now().millisecondsSinceEpoch;
    final fields = 'stage=auth_response_parse method=POST route=$route '
        'operation=$name http=$statusCode parse_code=$code';
    AppLog.recordChatTiming(ms, stage: 'auth_response_parse', authentication: (
      route: route, operation: name, status: statusCode, code: code, parse: true,
    ));
    AppLog.d('[ChatMessage] side=app ms=$ms $fields');
  }
}

class SquareAuthenticationException extends SquareApiException {
  SquareAuthenticationException(this.request, SquareApiException error)
    : super(
        error.message,
        statusCode: error.statusCode,
        errorCode: error.errorCode,
        stage: error.stage,
        retryAfter: error.retryAfter,
      );

  final SquareAuthenticationRequest request;
}

abstract class _UserTransport with MembershipClient {
  _UserTransport({String? baseUrl, http.Client? httpClient})
    : baseUrl = SquareApiConfig.normalizeBaseUrl(
        baseUrl ?? SquareApiConfig.defaultBaseUrl,
      ),
      _http = HttpsOnlyClient(httpClient ?? http.Client());

  // 仅合并同一会话和完整URL的在途GET，响应结束即移除；不保存证明或结果缓存。 / Only merge the in-the-way GET of the same session and the full URL, and remove it at the end of the response; do not save the proof or result cache.
  static final Map<(SquareSession, Uri, int), Future<http.Response>> _reads =
      {};

  final String baseUrl;
  final http.Client _http;
  bool _closed = false;

  /// CitizenServe API 根地址；聊天模块只复用该会话请求短期服务授权。 / CitizenServe API root address; the chat module only reuses the session to request short-term service authorization.
  Uri get baseUri => Uri.parse(baseUrl);

  ({String url, String kind, String hash}) resolveProfileMedia(
    String objectKey,
  );

  @override
  Future<Map<String, dynamic>> requestAuthenticatedJson(
    String path,
    SquareSession? session,
  ) => getProtectedJson(path, session: session);

  @override
  Future<Map<String, dynamic>> writeMemberRequest(
    String path, SquareSession session, Map<String, Object?> data,
  ) => postProtectedJson(path, data, session: session);

  @protected
  Future<Map<String, dynamic>> getProtectedJson(
    String path, {
    SquareSession? session,
    int generation = 0,
  }) async {
    // 本客户端所有 GET 均是受保护的公民服务业务；没有公民号会话时不得发出请求。 / All GETs of this client are protected citizen service services; no requests may be issued without a citizen account session.
    if (session == null) {
      throw const SquareApiException(
        '公民服务请求需要已注册身份会话',
        errorCode: 'missing_session',
      );
    }
    final uri = serviceUri(path);
    if (_closed) {
      throw http.ClientException('服务客户端已关闭');
    }
    final key = (session, uri, generation);
    var pending = _reads[key];
    if (pending != null) {
      await session.validateCurrent();
    } else {
      pending = () async {
        try {
          return await protectedJsonRequest(http.Request('GET', uri), session);
        } finally {
          _reads.remove(key);
        }
      }();
      _reads[key] = pending;
    }
    final response = await pending;
    if (_closed) {
      throw http.ClientException('服务客户端已关闭');
    }
    await session.validateCurrent();
    if (path != '/membergate/status') return decodeServiceResponse(response);
    String? parseCode;
    String? errorCode;
    try {
      return decodeServiceResponse(
        response,
        onParseFailure: (code) => parseCode = code,
      );
    } on SquareApiException catch (error) {
      errorCode = error.errorCode;
      rethrow;
    } finally {
      AppLog.chatPicker(
        'attachment_picker_http',
        request: (
          route: '/api/citizenserve/membergate/status',
          operation: 'attachmentAuthorization',
          status: response.statusCode,
          code: parseCode ?? errorCode,
          parse: parseCode != null,
        ),
      );
    }
  }

  @protected
  Future<Map<String, dynamic>> postProtectedJson(
    String path,
    Map<String, Object?> body, {
    SquareSession? session,
  }) async {
    final encoded = jsonEncode(body);
    await session?.validateCurrent();
    final uri = serviceUri(path);
    final response = await protectedJsonRequest(
      http.Request('POST', uri)
        ..followRedirects = false
        ..body = encoded,
      session,
    );
    await session?.validateCurrent();
    return decodeServiceResponse(response);
  }

  @protected
  Future<Map<String, dynamic>> putProtectedJson(
    String path,
    Map<String, Object?> body, {
    SquareSession? session,
    String? diagnosticStage,
  }) async {
    final encoded = jsonEncode(body);
    final uri = serviceUri(path);
    final response = await protectedJsonRequest(
      http.Request('PUT', uri)..body = encoded,
      session,
    );
    await session?.validateCurrent();
    return decodeServiceResponse(response, diagnosticStage: diagnosticStage);
  }

  @protected
  Future<Map<String, dynamic>> deleteProtectedJson(
    String path, {
    SquareSession? session,
  }) async {
    final uri = serviceUri(path);
    final response = await protectedJsonRequest(
      http.Request('DELETE', uri),
      session,
    );
    await session?.validateCurrent();
    return decodeServiceResponse(response);
  }

  @protected
  Future<http.StreamedResponse> sendPresignedUpload(
    http.AbortableStreamedRequest request,
  ) => _http.send(request);

  @protected
  Uri serviceUri(String path) => Uri.parse('$baseUrl$path');

  /// 先预留再申请MLS证明；证明完成后重查身份，响应头到达即释放短期预留。 / Reserve first and then apply for the MLS certificate; after the certificate is completed, recheck the identity, and release the short-term reservation as soon as the response head arrives.
  /// 不把下载正文放进计量互斥区，网络无回执时保留已发送的不确定消耗。 / Do not put the download text into the measurement mutual exclusion area, and keep the uncertain consumption that has been sent when there is no receipt on the network.
  @protected
  Future<http.StreamedResponse> sendProtected(
    http.Request request,
    SquareSession? session, {
    int? expectedBytes,
  }) async {
    SquareResourceLease? lease;
    try {
      if (session != null) {
        final uri = request.url;
        final media =
            uri.origin == CitizenServeApiConfig.mediaOrigin &&
            uri.path.startsWith('/square/');
        if (uri.scheme != 'https' || (!media && uri.origin != baseUri.origin)) {
          throw const SquareApiException('受保护请求来源不一致');
        }
        await session.validateCurrent();
        if (media &&
            CitizenServeApiConfig.mediaHeaders(uri.toString(), {
              'authorization': 'Bearer ${session.sessionToken}',
            }).isEmpty) {
          throw const SquareApiException('媒体来源或会话无效');
        }
        final path = media ? uri.path : uri.path.substring(baseUri.path.length);
        if (path != '/chat/access') {
          final policy = membershipRequestPolicy(
            path,
            request.method,
            uri,
            () => request.body,
            media: media,
            expectedBytes: expectedBytes,
          );
          lease = await SquareApiClient.resourceGate?.reserve(
            origin: baseUri.origin,
            session: session,
            operation: policy.operation,
            target: policy.target,
            costs: policy.costs,
            actions: policy.actions,
          );
        }
        final signer = session.authenticateRequest;
        if (!media && signer == null) {
          throw const SquareApiException('MLS请求认证未接入，请重新登录');
        }
        request.headers['authorization'] = 'Bearer ${session.sessionToken}';
        if (!media) {
          request.headers.addAll(
            await squareRequestHeadersForBytes(
              method: request.method,
              uri: uri,
              body: request.bodyBytes,
              sessionToken: session.sessionToken,
              authenticate: signer!,
            ),
          );
        }
        await session.validateCurrent();
        if (!session.isUsable || _closed) {
          throw const SquareApiException(
            '当前公民会话不可用',
            errorCode: 'invalid_session',
          );
        }
      }
      request.followRedirects = false;
      request.headers.putIfAbsent(
        'content-type',
        () => 'application/json; charset=utf-8',
      );
      lease?.sent();
      final abort = Completer<void>();
      final actual =
          http.AbortableRequest(
              request.method,
              request.url,
              abortTrigger: abort.future,
            )
            ..headers.addAll(request.headers)
            ..bodyBytes = request.bodyBytes
            ..followRedirects = request.followRedirects
            ..maxRedirects = request.maxRedirects
            ..persistentConnection = request.persistentConnection;
      final response = await _http
          .send(actual)
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              if (!abort.isCompleted) {
                abort.complete();
              }
              throw TimeoutException('公民服务请求超时');
            },
          );
      lease?.finish(
        headers: response.headers,
        accepted: response.statusCode >= 200 && response.statusCode < 300,
        uncertain: response.statusCode >= 500,
      );
      try {
        await session?.validateCurrent();
      } on Object {
        await response.stream.listen(null).cancel();
        rethrow;
      }
      Stream<List<int>> guarded() async* {
        await for (final chunk in response.stream) {
          await session?.validateCurrent();
          if (_closed || session != null && !session.isUsable) {
            throw const SquareApiException(
              '当前公民会话不可用',
              errorCode: 'session_expired',
            );
          }
          yield chunk;
        }
        await session?.validateCurrent();
      }

      return http.StreamedResponse(
        guarded(),
        response.statusCode,
        contentLength: response.contentLength,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } on Object {
      lease?.cancel();
      rethrow;
    }
  }

  @protected
  Future<http.Response> protectedJsonRequest(
    http.Request request,
    SquareSession? session,
  ) async {
    final sample = session == null
        ? null
        : SquareApiClient.resourceGate?.sample(baseUri.origin, session);
    final response = await http.Response.fromStream(
      await sendProtected(request, session),
    ).timeout(const Duration(seconds: 20));
    if (session != null &&
        response.statusCode >= 200 &&
        response.statusCode < 300) {
      if (SquareApiClient.resourceGate != null) await session.validateCurrent();
      try {
        final data = jsonDecode(response.body);
        if (data is Map<String, dynamic>) {
          SquareApiClient.resourceGate?.observe(
            baseUri.origin,
            session,
            data,
            path: request.url.path,
            sample: sample,
          );
        }
      } on FormatException {
        /* 正式解码器负责报告损坏响应。 / The official decoder is responsible for reporting the damage response. */
      }
    }
    return response;
  }

  static Duration? _retryAfter(String? value) {
    if (value == null) return null;
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    try {
      final delay = HttpDate.parse(value).difference(DateTime.now().toUtc());
      return delay.isNegative ? Duration.zero : delay;
    } on FormatException {
      return null;
    }
  }

  @protected
  Map<String, dynamic> decodeServiceResponse(
    http.Response response, {
    SquareApiStage stage = SquareApiStage.request,
    String? diagnosticStage,
    void Function(String code)? onParseFailure,
  }) {
    final logStage = diagnosticStage ?? stage.name;
    final dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      onParseFailure?.call('json');
      AppLog.failure(
        stage: logStage,
        statusCode: response.statusCode,
        code: 'json',
      );
      throw SquareApiException(
        '广场服务响应不是 JSON：${response.statusCode}',
        statusCode: response.statusCode,
        stage: stage,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      onParseFailure?.call('shape');
      AppLog.failure(
        stage: logStage,
        statusCode: response.statusCode,
        code: 'shape',
      );
      throw SquareApiException(
        '广场服务响应结构不合法：${response.statusCode}',
        statusCode: response.statusCode,
        stage: stage,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      AppLog.failure(
        stage: logStage,
        statusCode: response.statusCode,
        code: decoded['error_code'] is String
            ? decoded['error_code'] as String
            : null,
      );
      throw SquareApiException(
        decoded['message']?.toString() ?? '广场服务请求失败',
        statusCode: response.statusCode,
        // CitizenServe错误码只来自真实error字符串；未知结构保持失败关闭。 / CitizenServe error code only comes from the real error string; the unknown structure keeps the failure closed.
        errorCode: decoded['error_code'] is String
            ? decoded['error_code'] as String
            : null,
        stage: stage,
        retryAfter: _retryAfter(response.headers['retry-after']),
      );
    }
    return decoded;
  }
}

String requireResponseString(Map<String, dynamic> data, String key) {
  final value = data[key];
  if (value is String && value.isNotEmpty) return value;
  throw SquareApiException('广场服务响应缺少 $key');
}

String requireExactResponseString(Map<String, dynamic> data, String key) {
  final value = data[key];
  if (value is String && value.isNotEmpty && value.trim() == value) {
    return value;
  }
  throw SquareApiException('广场服务响应字段 $key 不合法');
}

int responseInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

int? optionalResponseInt(Object? value) {
  if (value == null) return null;
  return responseInt(value);
}

class SquareApiClient extends _UserTransport
    with
        _SessionApi,
        _DeletionApi,
        _PrivacyApi,
        _ProfileApi,
        _NotifyApi,
        _ContactsApi {
  SquareApiClient({super.baseUrl, super.httpClient}) {
    _SessionApi._trackClient(this);
  }

  Future<Map<ServiceUserIdentity, AvatarMemberLevel>> fetchAvatarMemberLevels(
    SquareSession session,
    Set<ServiceUserIdentity> targets,
  ) async {
    if (targets.isEmpty ||
        targets.length > 32 ||
        targets.any((key) => !key.isValid)) {
      throw ArgumentError('头像会员身份必须完整，每批最多 32 个');
    }
    final response = await postProtectedJson('/member/avatar-levels', {
      'targets': [for (final target in targets) target.toJson()],
    }, session: session);
    final rows = response['levels'];
    if (response['is_ok'] != true ||
        rows is! List ||
        rows.length != targets.length) {
      throw const FormatException('头像会员响应不完整');
    }
    final results = <ServiceUserIdentity, AvatarMemberLevel>{};
    for (final row in rows) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('头像会员结果无效');
      }
      final target = ServiceUserIdentity.fromJson(row['target']);
      if (target == null ||
          !targets.contains(target) ||
          results.containsKey(target)) {
        throw const FormatException('头像会员响应归属不一致');
      }
      results[target] = AvatarMemberLevel._decode(row);
    }
    return Map.unmodifiable(results);
  }

  static SquareResourceGate? resourceGate;

  /// finalized 绑定切换后立即清除所有现存 API 客户端中的非当前 Session。 / Clear the non-current Session in all existing API clients immediately after the finalized binding switch.
  ///
  /// WeakReference 不延长页面级客户端生命周期；仍在进行的此前账户握手即使稍后返回， / WeakReference does not extend the page-level client lifecycle; even if the previous account handshake is still in progress, even if it is returned later,
  /// 也会在落入缓存前再次核对本绑定并失败关闭。 / It will also check this binding again before falling into the cache and fail to close it.
  static void activateFinalizedBinding({
    required ServiceUserIdentity user,
    required String accountId,
  }) => _SessionApi._activateFinalizedBinding(user: user, accountId: accountId);

  static String get defaultBaseUrl => SquareApiConfig.defaultBaseUrl;

  void close() {
    if (_closed) return;
    _closed = true;
    _disposeSessions();
    _disposeBlocks();
    _http.close();
  }
}
