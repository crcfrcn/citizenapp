part of 'user.dart';

// 协调MLS设备登记、请求认证和用户会话。 / Coordinate MLS device registration, request authentication and user session.

// 复用唯一聊天运行时生成绑定公开CID和设备的受限请求证明。 / Reuse the unique chat runtime to generate a restricted request certificate that binds the public CID and the device.

typedef MlsAccountBinding = ({ServiceUserIdentity user, String accountId});

class MlsAuthenticationException implements Exception {
  const MlsAuthenticationException(
    this.message, {
    this.code = 'invalid_mls_proof',
  });
  final String message;
  final String code;
  @override
  String toString() => message;
}

/// 公开身份快照，仅含CID、当前绑定与同一MLS公钥。 / Public identity snapshot, only containing CID, current binding and the same MLS public key.
class MlsAuthenticationIdentity {
  const MlsAuthenticationIdentity({
    required this.user,
    required this.accountId,
    required this.deviceId,
    required this.publicKey,
  });
  final ServiceUserIdentity user;
  String get cidNumber => user.cidNumber;
  final String accountId;
  final String deviceId;
  final String publicKey;

  String get cacheKey => jsonEncode([user.toJson(), accountId, deviceId]);
  void validate() {
    if (!user.isValid ||
        !isCitizenAccountId(accountId) ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(publicKey) ||
        deviceId != publicKey.substring(2)) {
      throw const MlsAuthenticationException('MLS公开身份与当前绑定无效');
    }
  }
}

/// 测试只替换这个受限边界；生产没有任意字节签名回调。 / The test only replaces this restricted boundary; there is no arbitrary byte signature callback for production.
abstract interface class MlsAuthenticationSource {
  Future<MlsAuthenticationIdentity> readIdentity();
  Future<void> requireCurrent(MlsAuthenticationIdentity identity);
  Future<mls.MlsAuthenticationProof> createProof({
    required MlsAuthenticationIdentity identity,
    required mls.MlsAuthenticationRequest request,
  });
}

/// 前台会话与聊天复用唯一运行实例；认证不访问权益、网络或钱包。 / The front-end session and chat reuse the only running instance; authentication does not access rights, networks or wallets.
class MlsAuthentication implements MlsAuthenticationSource {
  MlsAuthentication({
    required Future<mls.ChatDevice> Function() readLocalIdentity,
    required Future<mls.MlsAuthenticationProof> Function(
      mls.MlsAuthenticationRequest request,
    )
    createProof,
    required Future<MlsAccountBinding> Function() currentBinding,
  }) : _readLocalIdentity = readLocalIdentity,
       _createProof = createProof,
       _currentBinding = currentBinding;
  final Future<mls.ChatDevice> Function() _readLocalIdentity;
  final Future<mls.MlsAuthenticationProof> Function(
    mls.MlsAuthenticationRequest request,
  )
  _createProof;
  final Future<MlsAccountBinding> Function() _currentBinding;
  bool _closed = false;

  /// SDK关闭与业务释放之前同步封住新认证和晚返回。 / SDK shutdown and synchronously seal new authentication and late return before business release.
  void close() {
    _closed = true;
  }

  @override
  Future<MlsAuthenticationIdentity> readIdentity() async {
    if (_closed) {
      throw const MlsAuthenticationException(
        'MLS认证已关闭',
        code: 'identityChanged',
      );
    }
    final binding = await _currentBinding();
    // SDK在同一受保护锁内自动准备合法空存储或复用原身份；这里只读取公开结果。 / Under the same protected lock, the SDK automatically prepares valid empty storage or reuses the existing identity; this code only reads the public result.
    final local = await _readLocalIdentity();
    final publicKey = local.publicKey;
    if (publicKey == null) throw const MlsAuthenticationException('MLS公开身份缺失');
    final identity = MlsAuthenticationIdentity(
      user: binding.user,
      accountId: binding.accountId,
      deviceId: local.deviceId,
      publicKey: publicKey,
    );
    identity.validate();
    if (local.userId != identity.cidNumber) {
      throw const MlsAuthenticationException('MLS身份所有者不一致');
    }
    await requireCurrent(identity);
    return identity;
  }

  @override
  Future<void> requireCurrent(MlsAuthenticationIdentity identity) async {
    identity.validate();
    final binding = await _currentBinding();
    if (_closed ||
        binding.user != identity.user ||
        binding.accountId != identity.accountId) {
      throw const MlsAuthenticationException(
        'MLS认证期间当前用户已变化',
        code: 'identityChanged',
      );
    }
  }

  @override
  Future<mls.MlsAuthenticationProof> createProof({
    required MlsAuthenticationIdentity identity,
    required mls.MlsAuthenticationRequest request,
  }) async {
    identity.validate();
    request.validate();
    await requireCurrent(identity);
    final proof = await _createProof(request);
    await requireCurrent(identity);
    validateMlsProofMatches(identity, request, proof);
    return proof;
  }
}

void validateMlsProofMatches(
  MlsAuthenticationIdentity identity,
  mls.MlsAuthenticationRequest request,
  mls.MlsAuthenticationProof proof,
) {
  identity.validate();
  request.validate();
  // 直接验证SDK原生字段集；宿主不再构造第二份证明或翻译字段名。 / Directly verify the SDK native field set; the host no longer constructs a second certificate or translates the field name.
  final fields = proof.toJson();
  final expected = <String, Object>{
    'user_id': identity.cidNumber,
    'device_id': identity.deviceId,
    'public_key': identity.publicKey,
    'account_id': identity.accountId,
    'chain_id': identity.user.chainId,
    'genesis_hash': identity.user.genesisHash,
    'service_origin': request.serviceOrigin,
    'token_purpose': request.tokenPurpose,
    if (request.sessionHash != null) 'session_hash': request.sessionHash!,
    'nonce_id': request.nonceId,
    'expires_at': request.expiresAt,
    'http_method': request.httpMethod,
    'request_target': request.requestTarget,
    'body_hash': '0x${sha256.convert(request.bodyBytes)}',
  };
  final signature = fields['signature'];
  if (fields.length != expected.length + 1 ||
      signature is! String ||
      !RegExp(r'^0x[0-9a-f]{128}$').hasMatch(signature) ||
      !expected.entries.every((entry) => fields[entry.key] == entry.value)) {
    throw const MlsAuthenticationException('MLS证明与准确请求不一致');
  }
}

// 使用SDK原语构造已获授权的MLS设备登记载荷和摘要。 / Use the SDK original language to construct the authorized MLS device registration load and summary.

/// 钱包签署短期设备授权。MLS 请求证明另外签署实际 HTTPS 请求。
Future<Uint8List> encodeMlsDeviceBindingPayload({
  required ServiceUserIdentity user,
  required String accountId,
  required String publicKey,
  required String serviceOrigin,
  required String nonceId,
  required int expiresAt,
  AppBindingReceipt? bindingTransaction,
}) async {
  final origin = Uri.tryParse(serviceOrigin);
  final hex32 = RegExp(r'^0x[0-9a-f]{64}$');
  if (!user.isValid ||
      !isCitizenAccountId(accountId) ||
      !hex32.hasMatch(publicKey) ||
      !hex32.hasMatch(nonceId) ||
      origin == null ||
      origin.scheme != 'https' ||
      origin.userInfo.isNotEmpty ||
      origin.origin != serviceOrigin ||
      expiresAt <= 0 ||
      expiresAt > mls.MlsAuthenticationRequest.maxJsonInteger) {
    throw const FormatException('MLS设备登记载荷无效');
  }
  final receipt = bindingTransaction;
  final receiptFields = receipt == null
      ? const <String>[]
      : [receipt.txHash, receipt.blockHash, receipt.signer];
  if (receiptFields.any((value) => !hex32.hasMatch(value))) {
    throw const FormatException('链上换绑回执无效');
  }
  Iterable<int> raw(String value) sync* {
    for (var i = 2; i < value.length; i += 2) {
      yield int.parse(value.substring(i, i + 2), radix: 16);
    }
  }

  Future<Uint8List> text(String value) =>
      CitizenSdk.encodePayload(CitizenSigningPayload.scaleString(value));
  return Uint8List.fromList([
    2,
    ...await text(user.cidNumber),
    ...await text(user.chainId),
    ...raw(user.genesisHash),
    ...await text(accountId),
    ...await text(publicKey),
    ...await text(serviceOrigin),
    ...raw(nonceId),
    ...await CitizenSdk.encodePayload(
      CitizenSigningPayload.u64Le(BigInt.from(expiresAt)),
    ),
    receipt == null ? 0 : 1,
    for (final value in receiptFields) ...raw(value),
  ]);
}

typedef DeviceBindingSigner = Future<String> Function({
  required Uint8List payload,
  required Uint8List signingMessage,
  required String publicKey,
  required int issuedAtMillis,
});

typedef MlsDeviceChallenge = ({String nonceId, int expiresAt});

/// 短期授权和一次性 nonce 只在本次登记中使用。
class MlsDeviceRegistrar {
  MlsDeviceRegistrar({
    required MlsAuthenticationSource authentication,
    SquareApiClient? apiClient,
  }) : _authentication = authentication,
       _api = apiClient ?? SquareApiClient();

  final MlsAuthenticationSource _authentication;
  final SquareApiClient _api;
  final Map<(ServiceUserIdentity, String, UserRegistrationChain?), Future<void>>
  _flights = {};

  Future<void> register({
    required ServiceUserIdentity user,
    required String accountId,
    required DeviceBindingSigner signBinding,
    UserRegistrationChain? createUser,
  }) {
    final key = (user, accountId, createUser);
    return _flights.putIfAbsent(
      key,
      () =>
          _register(user, accountId, signBinding, createUser).whenComplete(() {
            _flights.remove(key);
          }),
    );
  }

  Future<void> _register(
    ServiceUserIdentity user,
    String accountId,
    DeviceBindingSigner signBinding,
    UserRegistrationChain? createUser,
  ) async {
    final identity = await _authentication.readIdentity();
    if (identity.user != user || identity.accountId != accountId) {
      throw const MlsAuthenticationException(
        '登记归属与当前MLS身份不一致',
        code: 'identityChanged',
      );
    }
    final challenge = await _api.challengeMlsDevice(
      identity: identity,
      authentication: _authentication,
    );
    final payload = await encodeMlsDeviceBindingPayload(
      user: user,
      accountId: accountId,
      publicKey: identity.publicKey,
      serviceOrigin: _api.serviceUri('/user/devices').origin,
      nonceId: challenge.nonceId,
      expiresAt: challenge.expiresAt,
      bindingTransaction: createUser?.bindingTransaction,
    );
    final message = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: kOpSignMlsDeviceBind,
        scalePayload: payload,
      ),
    );
    await _authentication.requireCurrent(identity);
    final signature = await signBinding(
      payload: payload,
      signingMessage: message,
      publicKey: identity.publicKey,
      issuedAtMillis:
          challenge.expiresAt - maxQrRequestLifetimeSeconds * 1000,
    );
    await _authentication.requireCurrent(identity);
    if (!RegExp(r'^0x(?:[0-9a-f]{128}|[0-9a-f]{10522})$').hasMatch(signature)) {
      throw const MlsAuthenticationException(
        'MLS登记钱包签名无效',
        code: 'device_proof_invalid',
      );
    }
    if (challenge.expiresAt <= DateTime.now().millisecondsSinceEpoch) {
      throw const MlsAuthenticationException(
        'MLS登记授权已过期',
        code: 'stale_device_binding',
      );
    }
    await _api.registerMlsDevice(
      identity: identity,
      authentication: _authentication,
      challenge: challenge,
      bindingSignatureHex: signature,
      createUser: createUser,
    );
    await _authentication.requireCurrent(identity);
  }
}

// 解析建立公民服务会话后的明确状态，保留设备和网络失败类别。 / Analyze the clear status after establishing a citizen service session, and keep the device and network failure categories.

/// 页面建立 CitizenServe 会话后的互斥结果。 / Mutual exclusion results after the page establishes a CitizenServe session.
///
/// `noWallet` 只来自本地默认账户不存在；远端投影、网络和设备认证故障必须保留自己的 / `noWallet` only from the local default account does not exist; remote projection, network and device authentication failures must be kept.
/// 状态，禁止再用 nullable session 把它们伪装成“没有钱包”。 / Status, it is forbidden to use nullable session to disguise them as "no wallet".
class SquareSessionResolution implements MembershipSessionResolution {
  const SquareSessionResolution(
    this.status, {
    this.session,
    this.errorCode,
    this.statusCode,
    this.stage,
  });

  @override
  final SquareSessionStatus status;
  @override
  final SquareSession? session;

  /// 仅保留已知闭集错误码和固定阶段；原始服务消息不进入页面或持久诊断。 / Only the known closed set error code and fixed stage are kept; the original service message does not enter the page or persistent diagnosis.
  @override
  final String? errorCode;
  final int? statusCode;
  final SquareApiStage? stage;

  static mls.MlsException? _mlsError(String? value) {
    for (final code in mls.MlsErrorCode.values) {
      final error = mls.MlsException(code, '');
      if (value == 'mls_${error.diagnosticCode}') return error;
    }
    return null;
  }

  @override
  String get message =>
      _mlsError(errorCode)?.userMessage ??
      switch (errorCode) {
        'identity_local_missing' => '身份信息暂不可用，请在身份页刷新后重试',
        'device_not_registered' => '公民服务准备未完成，请重试',
        'cid_binding_changed' => '设备绑定账户已变化，请核对当前钱包后重新验证',
        'invalid_mls_proof' || 'invalid_mls_signature' => '设备身份认证失败，请重新验证',
        'chain_rpc_budget_exceeded' => '公共链查询次数已达服务端限额，请稍后重试',
        'request_rate_exceeded' => '请求过于频繁，请稍后重试',
        'authenticationRequired' => '首次设备登记授权尚未完成',
        'authenticationCancelled' => '设备授权已取消，可再次主动发起',
        _ => status.message,
      };

  /// 页面和通讯录复用同一错误分类；无记录不等于离线，未知HTTP错误不等于设备故障。 / The same error classification is used in the page and address book; no record is not equal to offline, and unknown HTTP error is not equal to device failure.
  static SquareSessionResolution fromError(Object error) {
    if (error is mls.MlsException) {
      return SquareSessionResolution(
        error.code == mls.MlsErrorCode.stateOwnerMismatch
            ? SquareSessionStatus.identityChanged
            : SquareSessionStatus.deviceUnavailable,
        errorCode: 'mls_${error.diagnosticCode}',
        stage: SquareApiStage.identity,
      );
    }
    if (error is CitizenSdkException &&
        (error.code == CitizenSdkErrorCode.authenticationCancelled ||
            error.code == CitizenSdkErrorCode.cancelled)) {
      return const SquareSessionResolution(
        SquareSessionStatus.deviceUnavailable,
        errorCode: 'authenticationCancelled',
        stage: SquareApiStage.registration,
      );
    }
    if (error is SquareApiException) {
      final status = switch (error.errorCode) {
        'identity_unregistered' => SquareSessionStatus.identityUnbound,
        'identity_local_missing' ||
        'cid_not_bound' => SquareSessionStatus.identityUnavailable,
        'cid_binding_changed' => SquareSessionStatus.identityChanged,
        'network_unavailable' => SquareSessionStatus.networkUnavailable,
        'device_not_registered' ||
        'invalid_mls_signature' ||
        'invalid_mls_proof' ||
        'invalid_binding_signature' ||
        'invalid_device_binding' ||
        'invalid_device_challenge' ||
        'stale_device_binding' ||
        'device_proof_invalid' ||
        'device_proof_storage' => SquareSessionStatus.deviceUnavailable,
        _ => SquareSessionStatus.serviceUnavailable,
      };
      const knownCodes = {
        'identity_unregistered',
        'identity_local_missing',
        'cid_not_bound',
        'identity_projection_unavailable',
        'cid_binding_changed',
        'network_unavailable',
        'device_not_registered',
        'invalid_mls_signature',
        'invalid_mls_proof',
        'invalid_binding_signature',
        'invalid_device_binding',
        'invalid_device_challenge',
        'stale_device_binding',
        'device_proof_invalid',
        'device_proof_storage',
        'request_rate_exceeded',
        'chain_rpc_budget_exceeded',
      };
      return SquareSessionResolution(
        status,
        errorCode: knownCodes.contains(error.errorCode)
            ? error.errorCode
            : null,
        statusCode: error.statusCode,
        // 本机设备证明存储失败没有HTTP响应，也仍须指出登记阶段。 / There is no HTTP response to the storage failure of the native device, and the registration stage must still be indicated.
        stage:
            error.stage ??
            switch (error.errorCode) {
              'device_proof_invalid' ||
              'device_proof_storage' => SquareApiStage.registration,
              _ => null,
            },
      );
    }
    if (error is SocketException ||
        error is TimeoutException ||
        error is http.ClientException) {
      return const SquareSessionResolution(
        SquareSessionStatus.networkUnavailable,
        errorCode: 'network_unavailable',
        stage: SquareApiStage.request,
      );
    }
    if (error is MlsAuthenticationException) {
      if (const {
        'invalid_device_challenge',
        'stale_device_binding',
        'device_proof_invalid',
        'device_proof_storage',
        'response_invalid',
      }.contains(error.code)) {
        return SquareSessionResolution(
          SquareSessionStatus.deviceUnavailable,
          errorCode: error.code,
          stage: SquareApiStage.registration,
        );
      }
      final status = switch (error.code) {
        'identityChanged' => SquareSessionStatus.identityChanged,
        'identityUnavailable' => SquareSessionStatus.identityUnavailable,
        _ => SquareSessionStatus.deviceUnavailable,
      };
      return SquareSessionResolution(
        status,
        errorCode:
            const {
              'identityChanged',
              'identityUnavailable',
              'invalid_mls_proof',
            }.contains(error.code)
            ? error.code
            : null,
        stage: status == SquareSessionStatus.deviceUnavailable
            ? SquareApiStage.proof
            : SquareApiStage.identity,
      );
    }
    if (error is AccountSecurityException) {
      return SquareSessionResolution(
        error.code == 'identityChanged'
            ? SquareSessionStatus.identityChanged
            : SquareSessionStatus.deviceUnavailable,
        errorCode:
            const {
              'identityChanged',
              'authenticationRequired',
              'authenticationCancelled',
              'integrity',
            }.contains(error.code)
            ? error.code
            : null,
        stage: SquareApiStage.registration,
      );
    }
    if (error is PlatformException && error.code == 'mls_storage_unavailable') {
      return const SquareSessionResolution(
        SquareSessionStatus.deviceUnavailable,
        errorCode: 'mls_storage_unavailable',
        stage: SquareApiStage.identity,
      );
    }
    return const SquareSessionResolution(
      SquareSessionStatus.serviceUnavailable,
    );
  }
}

/// 广场与聊天共用的MLS准备和会话协调；普通认证不启动聊天权益或消息网络。 / MLS preparation and session coordination shared by the square and chat; ordinary authentication does not activate chat rights or message networks.
class SquareSessionProvider implements MembershipSessionProvider {
  SquareSessionProvider({
    required AccountSecurityService accountSecurity,
    required CurrentUserContext currentUserContext,
    SquareApiClient? client,
    MlsAuthenticationSource? authentication,
    Future<IdentityBinding?> Function(String accountId)? lookupExistingUser,
    Future<void> Function(IdentityBinding, SquareSession)?
    onRegistrationSession,
  }) : _client = client ?? SquareApiClient(),
       _accountSecurity = accountSecurity,
       _currentUserContext = currentUserContext,
       _lookupExistingUser = lookupExistingUser,
       _onRegistrationSession = onRegistrationSession {
    _sessionAuthentication =
        authentication ??
        MlsAuthentication(
          readLocalIdentity: () =>
              (_sessionLocalIdentity ??
              (throw const MlsAuthenticationException('MLS身份读取未接入')))(),
          createProof: (request) =>
              (_createMlsProof ??
              (throw const MlsAuthenticationException('MLS认证未接入')))(request),
          currentBinding: _currentMlsBinding,
        );
  }

  final SquareApiClient _client;
  final AccountSecurityService _accountSecurity;
  final CurrentUserContext _currentUserContext;
  late final MlsAuthenticationSource _sessionAuthentication;
  Future<mls.ChatDevice> Function()? _sessionLocalIdentity;
  Future<mls.MlsAuthenticationProof> Function(mls.MlsAuthenticationRequest)?
  _createMlsProof;
  final Future<IdentityBinding?> Function(String accountId)?
  _lookupExistingUser;
  final _userLookupFlights = <(String, BigInt, int), Future<IdentityBinding?>>{};
  final Future<void> Function(IdentityBinding, SquareSession)?
  _onRegistrationSession;
  SquareSession? _registrationSessionSeen;
  final Map<(String, int, bool, UserRegistrationChain?), Future<SquareSession?>>
  _sessionFlights = {};
  final Set<(ServiceUserIdentity, String)> _blockedAuthorization = {};
  MlsAuthenticationSource get authentication => _sessionAuthentication;
  CurrentUserContext get _currentUser => _currentUserContext;

  /// 注入唯一 MLS 身份的受限操作，安装本身不创建身份或连接网络。 / Inject the restricted operation of the unique MLS identity, and the installation itself does not create the identity or connect to the network.
  void installMlsAuthentication({
    required Future<mls.ChatDevice> Function() readLocalIdentity,
    required Future<mls.MlsAuthenticationProof> Function(
      mls.MlsAuthenticationRequest,
    )
    createProof,
  }) {
    if (_sessionLocalIdentity != null || _createMlsProof != null) {
      throw StateError('MLS认证已接入');
    }
    _sessionLocalIdentity = readLocalIdentity;
    _createMlsProof = createProof;
  }

  void closeAuthentication() {
    final source = _sessionAuthentication;
    if (source is MlsAuthentication) source.close();
  }

  Future<MlsAccountBinding> _currentMlsBinding() async {
    final current = await _currentUser.resolve();
    final binding = current?.binding;
    if (current == null ||
        binding == null ||
        binding.accountId != current.accountId) {
      throw const MlsAuthenticationException(
        '当前身份尚未验证',
        code: 'identityUnavailable',
      );
    }
    final user = binding.userIdentity;
    if (user == null || !user.isValid) {
      throw const MlsAuthenticationException(
        '当前身份缺少登记链',
        code: 'identityUnavailable',
      );
    }
    return (user: user, accountId: binding.accountId);
  }

  Future<String?> currentCitizenId() async {
    final current = await _currentUser.resolve();
    return current?.binding?.cidNumber;
  }

  /// 身份页只读取服务端用户。仅在主动刷新时使用钱包持有证明恢复本机记录。
  Future<IdentityBinding?> readServiceUser({bool recover = false}) async {
    final wallet = await _accountSecurity._getWalletState().result;
    final account = wallet.defaultAccount;
    if (account == null) return null;
    final accountId = account.accountId;
    final revision = _accountSecurity.revision.value;
    Future<void> requireCurrent() async {
      final latest = await _accountSecurity._getWalletState().result;
      if (latest.defaultAccount?.accountId != accountId ||
          latest.revision != wallet.revision ||
          _accountSecurity.revision.value != revision) {
        throw const AccountSecurityException(
          '当前用户已变化',
          code: 'identityChanged',
        );
      }
    }

    IdentityBinding? binding;
    try {
      final current = await _currentUser.resolve();
      if (current?.accountId == accountId) {
        // 已核实解绑的旧钱包不能从延迟的服务端名单重新激活原 CID。
        if (current!.isUnregistered) return null;
        binding = current.binding;
      }
    } on FormatException {
      if (!recover) rethrow;
    }
    await requireCurrent();
    final user = binding?.userIdentity;
    final lookup = _lookupExistingUser;
    final walletAccounts = binding?.walletAccounts;
    // 只有显式找回才补齐缺失的名单。
    final needsWalletAccounts = recover && walletAccounts == null && lookup != null;
    if (user != null && !needsWalletAccounts) {
      try {
        final session = await _client.ensureSession(
          accountId: accountId,
          authentication: _sessionAuthentication,
          expectedUser: user,
        );
        final receipt = await _client._fetchProfile(
          cidNumber: user.cidNumber,
          session: session,
          readRealName: true,
        );
        await requireCurrent();
        if (receipt.profile.userIdentity != user) {
          throw const SquareApiException('服务端用户与当前账户不一致');
        }
        final local = binding!;
        final realName = receipt.realNameIdentity;
        if (realName == null ||
            realName == local.realNameIdentity ||
            local.realNameIdentity == true) {
          return local;
        }
        final saved = await _accountSecurity._bindings._restore(
          local._withRealNameIdentity(realName),
          requireCurrent,
        );
        await requireCurrent();
        _currentUser.invalidate();
        return saved;
      } on MlsAuthenticationException {
        if (!recover) rethrow;
        return binding;
      } on SquareApiException catch (error) {
        if (!recover) rethrow;
        if (error.statusCode == 401 ||
            error.statusCode == 404 ||
            error.statusCode == 503 ||
            error.errorCode == 'device_not_registered' ||
            error.errorCode == 'network_unavailable') {
          return binding;
        }
        rethrow;
      }
    }
    if (!recover || lookup == null) return null;
    final key = (accountId, wallet.revision, revision);
    final pending = _userLookupFlights[key];
    if (pending != null) return pending;
    final task = _restoreServiceIdentity(
      accountId,
      binding,
      lookup,
      requireCurrent,
    );
    _userLookupFlights[key] = task;
    try {
      return await task;
    } finally {
      _userLookupFlights.remove(key);
    }
  }

  /// 身份下拉和主动准备设备共用一次服务端找回，只写回服务端确认的完整身份。
  Future<IdentityBinding?> _restoreServiceIdentity(
    String accountId,
    IdentityBinding? binding,
    Future<IdentityBinding?> Function(String) lookup,
    Future<void> Function() requireCurrent,
  ) async {
    await requireCurrent();
    final confirmed = await lookup(accountId);
    await requireCurrent();
    if (confirmed == null) {
      AppLog.d('service_identity_lookup_empty');
      return null;
    }
    if (confirmed.accountId != accountId || confirmed.userIdentity == null) {
      throw const SquareApiException('服务端用户与当前账户不一致');
    }
    final bindingChanged = binding?.userIdentity != confirmed.userIdentity ||
        binding?.accountId != accountId ||
        !listEquals(binding?.walletAccounts, confirmed.walletAccounts);
    if (bindingChanged ||
        (confirmed.realNameIdentity != null &&
            confirmed.realNameIdentity != binding?.realNameIdentity &&
            binding?.realNameIdentity != true)) {
      final saved = await _accountSecurity._bindings._restore(
        confirmed,
        requireCurrent,
      );
      await requireCurrent();
      _currentUser.invalidate();
      if (bindingChanged) _accountSecurity.notifyIdentityBindingChanged();
      return saved;
    }
    return binding ?? confirmed;
  }

  @override
  Future<SquareSession?> ensureSession() => _ensureSession();

  Future<SquareSession?> ensureContactSession() =>
      _ensureSession(allowWalletAuthorization: false);

  /// 聊天消费本机已经核验的绑定，缺失时由身份页负责恢复。 / The binding that has been verified by the chat consumption machine is missing, and the identity page is responsible for restoring it.
  Future<SquareSession?> ensureChatSession() => _ensureSession();

  /// 主动重试只恢复内部准备，不进入CID注册或真人验证。 / An explicit retry resumes internal preparation only, without entering citizen-ID registration or human verification.
  Future<SquareSession?> registerCurrentDevice({
    String? expectedAccountId,
    UserRegistrationChain? createUser,
  }) => _ensureSession(
    userInitiated: true,
    expectedAccountId: expectedAccountId,
    createUser: createUser,
  );

  /// 所有消费者共用当前账户的 MLS 与服务会话准备任务。 / All consumers share the MLS and service session preparation tasks of the current account.
  Future<SquareSession?> _ensureSession({
    bool userInitiated = false,
    bool allowWalletAuthorization = true,
    String? expectedAccountId,
    UserRegistrationChain? createUser,
  }) async {
    try {
      final current = await _currentUser.resolve();
      if (current == null) return null;
      if (current.accountId.isEmpty ||
          (expectedAccountId != null &&
              current.accountId != expectedAccountId)) {
        throw const AccountSecurityException(
          '当前用户已变化',
          code: 'identityChanged',
        );
      }
      final binding = current.binding;
      if (binding == null || binding.accountId != current.accountId) {
        throw SquareApiException(
          current.isUnregistered ? '当前账户尚未注册CID' : '身份信息暂不可用，请在身份页刷新后重试',
          errorCode: current.isUnregistered
              ? 'identity_unregistered'
              : 'identity_local_missing',
          stage: SquareApiStage.identity,
        );
      }
      final revision = _accountSecurity.revision.value;
      final key = (
        binding.accountId,
        revision,
        allowWalletAuthorization,
        createUser,
      );
      final existing = _sessionFlights[key];
      if (existing != null) return await existing;
      late final Future<SquareSession?> task;
      task =
          _prepareSession(
            userInitiated: userInitiated,
            allowWalletAuthorization: allowWalletAuthorization,
            binding: binding,
            revision: revision,
            createUser: createUser,
          ).whenComplete(() {
            if (identical(_sessionFlights[key], task)) {
              _sessionFlights.remove(key);
            }
          });
      _sessionFlights[key] = task;
      return await task;
    } on Object catch (error) {
      // 网络边界已有真实阶段；本地准备只输出既有闭集分类，不读异常正文。 / The network boundary has a real stage; the local preparation only outputs the existing closed set classification, and does not read the abnormal text.
      if (error is! SquareApiException ||
          error.stage == null ||
          error.stage == SquareApiStage.identity) {
        final failure = SquareSessionResolution.fromError(error);
        AppLog.failure(
          stage: failure.stage?.name ?? 'prepare',
          statusCode: failure.statusCode,
          code:
              failure.errorCode ??
              switch (error) {
                FormatException() => 'format',
                TypeError() => 'type',
                StateError() => 'state',
                PlatformException() => 'platform',
                _ => null,
              },
        );
      }
      rethrow;
    }
  }

  Future<SquareSession> _prepareSession({
    required bool userInitiated,
    required bool allowWalletAuthorization,
    required IdentityBinding binding,
    required int revision,
    UserRegistrationChain? createUser,
  }) async {
    Future<void> requireCurrent() async {
      final latest = await _currentUser.resolve();
      if (_accountSecurity.revision.value != revision ||
          latest?.accountId != binding.accountId ||
          latest?.binding?.userIdentity != binding.userIdentity) {
        throw const AccountSecurityException(
          '当前用户已变化，请重试',
          code: 'identityChanged',
        );
      }
    }

    await requireCurrent();
    final user = binding.userIdentity;
    if (user == null || !user.isValid) {
      throw const MlsAuthenticationException(
        '当前用户缺少登记链',
        code: 'identityUnavailable',
      );
    }
    final session = await _client.ensureSession(
      accountId: binding.accountId,
      authentication: _sessionAuthentication,
      expectedUser: user,
      onDeviceNotRegistered: (context) async {
        await requireCurrent();
        if (context.accountId != binding.accountId || context.user != user) {
          throw const MlsAuthenticationException(
            '当前用户已变化',
            code: 'identityChanged',
          );
        }
        if (!allowWalletAuthorization) {
          throw const AccountSecurityException(
            '钱包授权尚未完成',
            code: 'authenticationRequired',
          );
        }
        final owner = (user, binding.accountId);
        if (userInitiated) _blockedAuthorization.remove(owner);
        if (_blockedAuthorization.contains(owner)) {
          throw const AccountSecurityException(
            '钱包授权尚未完成',
            code: 'authenticationRequired',
          );
        }
        try {
          await _accountSecurity.registerMlsDeviceForBinding(
            binding,
            createUser: createUser,
            userInitiated: userInitiated,
          );
        } on Object catch (error) {
          // 明确取消后只接受下一次主动重试；渲染、前台恢复和推送不得反复请求授权。 / After clear cancellation, only the next active retry is accepted; rendering, front-end recovery and push are not allowed to request authorization repeatedly.
          if (error is AccountSecurityException ||
              error is CitizenSdkException) {
            _blockedAuthorization.add(owner);
          }
          rethrow;
        }
        await requireCurrent();
      },
    );
    await requireCurrent();
    await session.validateCurrent();
    await requireCurrent();
    if (session.accountId != binding.accountId ||
        session.cidNumber != binding.cidNumber ||
        session.userIdentity != binding.userIdentity ||
        !session.isUsable) {
      throw const MlsAuthenticationException(
        '目标会话期间身份已变化',
        code: 'identityChanged',
      );
    }
    final registrationSession = _onRegistrationSession;
    if (registrationSession != null &&
        !identical(_registrationSessionSeen, session)) {
      await registrationSession(binding, session);
      await requireCurrent();
      _registrationSessionSeen = session;
    }
    return session;
  }

  /// 聊天模块只提交设备标识和预期身份；会话建立、请求签名与 HTTP 均留在服务模块。 / The chat module only submits device identification and expected identity; session establishment, request signature and HTTP are all left in the service module.
  Future<CitizenServeChatAccess> requestChatAccess({
    required String deviceId,
    required ServiceUserIdentity expectedUser,
    required String expectedAccountId,
  }) async {
    late final SquareSession session;
    late final MlsAuthenticationIdentity identity;
    late final int revision;
    var stage = 'connection_base_session';
    String? diagnostic;
    final timer = AppLog.diagnosticsEnabled ? (Stopwatch()..start()) : null;
    try {
      final current = await ensureChatSession();
      revision = _accountSecurity.revision.value;
      AppLog.chatConnection(stage, deviceId: deviceId,
          elapsedMicros: timer?.elapsedMicroseconds,
          code: current == null ? 'chat_session_unavailable' : null);
      stage = 'connection_device_check';
      timer?.reset();
      identity = await _sessionAuthentication.readIdentity();
      if (identity.user != expectedUser ||
          identity.accountId != expectedAccountId ||
          identity.deviceId != deviceId) {
        throw const MlsAuthenticationException(
          '聊天许可身份已变化',
          code: 'identityChanged',
        );
      }
      if (current == null ||
          current.userIdentity != expectedUser ||
          current.accountId != expectedAccountId ||
          current.deviceId != deviceId) {
        diagnostic = current == null ? 'chat_session_unavailable' : 'chat_session_device_mismatch';
        throw const SquareApiException('聊天会话与当前用户绑定不一致');
      }
      await _sessionAuthentication.requireCurrent(identity);
      session = current;
      AppLog.chatConnection(stage, deviceId: deviceId,
          elapsedMicros: timer?.elapsedMicroseconds);
    } catch (error) {
      AppLog.chatConnection(stage, deviceId: deviceId,
          elapsedMicros: timer?.elapsedMicroseconds,
          code: diagnostic ?? _chatServiceCode(error));
      rethrow;
    }
    Future<void> requireCurrent() async {
      await _sessionAuthentication.requireCurrent(identity);
      await session.validateCurrent();
      if ((await _currentUser.resolve())?.accountId != expectedAccountId ||
          _accountSecurity.revision.value != revision ||
          !session.isUsable) {
        throw const MlsAuthenticationException(
          '聊天许可返回时会话已变化',
          code: 'identityChanged',
        );
      }
    }

    final cached = _client._chatAccess;
    if (cached != null &&
        identical(cached.session, session) &&
        cached.revision == revision &&
        cached.access._isUsable) {
      timer?.reset();
      await requireCurrent();
      if (identical(_client._chatAccess?.access, cached.access) &&
          cached.access._isUsable) {
        AppLog.chatConnection(
          'connection_chat_access_reused',
          deviceId: deviceId,
          elapsedMicros: timer?.elapsedMicroseconds,
        );
        return cached.access;
      }
    }
    if (identical(_client._chatAccess?.access, cached?.access)) {
      _client._chatAccess = null;
    }
    final access = await _client.fetchChatAccess(
      session: session,
      deviceId: deviceId,
    );
    await requireCurrent();
    _client._chatAccess = (session: session, revision: revision, access: access);
    return access;
  }

  /// WSS 拒绝时只失效本次使用的许可，迟到拒绝不能清除后来签发的许可。
  void rejectChatAccess(String token) {
    if (_client._chatAccess?.access.accessToken == token) {
      _client._chatAccess = null;
    }
  }

  /// 为页面保留失败原因；动作服务仍可使用 [ensureSession] 让异常失败关闭。 / Keep the cause of failure for the page; the action service can still use [ensureSession] to close the abnormal failure.
  @override
  Future<SquareSessionResolution> resolveSession({bool refresh = false}) async {
    try {
      final session = await (refresh ? refreshSession() : ensureSession());
      if (session == null) {
        return const SquareSessionResolution(SquareSessionStatus.noWallet);
      }
      return SquareSessionResolution(
        SquareSessionStatus.ready,
        session: session,
      );
    } on Object catch (error) {
      // 未知Error同样失败关闭，不能穿透到会员页面或输出原始异常。 / Unknown Error also fails to close and cannot penetrate the member page or output the original exception.
      return SquareSessionResolution.fromError(error);
    }
  }

  /// Worker 明确返回 401 后清除当前身份账户的本地缓存并重新握手一次。 / After clearly returning 401, Worker clears the local cache of the current identity account and shakes hands again.
  ///
  /// 仅供已经收到未授权响应的前台请求调用；普通首次加载仍走 [ensureSession] 的缓存与 / Only for front-end request calls that have received unauthorized responses; ordinary first loading still goes through the cache of [ensureSession] and
  /// in-flight 去重，避免把每次页面进入都放大成新的会话请求。 / In-flight de-weighting to avoid enlarging each page into a new session request.
  Future<SquareSession?> refreshSession() => _refreshSession();

  Future<SquareSession?> refreshContactSession() =>
      _refreshSession(allowWalletAuthorization: false);

  Future<SquareSession?> _refreshSession({
    bool allowWalletAuthorization = true,
  }) async {
    final current = await _currentUser.resolve();
    if (current == null) return null;
    if (current.accountId.isEmpty) {
      throw const AccountSecurityException(
        '默认账户信息不可用',
        code: 'identityChanged',
      );
    }
    _client.clearSession(current.accountId);
    return _ensureSession(
      allowWalletAuthorization: allowWalletAuthorization,
      expectedAccountId: current.accountId,
    );
  }

  /// 账户换绑时只由会话所有者清理准确账户的 CitizenServe 登录态。 / When changing the account, only the session owner cleans up the CitizenServe login state of the exact account.
  void invalidateAccount(String accountId) => _client.clearSession(accountId);

  /// 目标账户仍须是当前默认账户；与普通入口共用同一自动准备和缓存。 / The target account must still be the current default account; share the same automatic preparation and cache as the ordinary entrance.
  Future<SquareSession?> ensureSessionForAccountId(
    String accountId, {
    bool allowWalletAuthorization = true,
  }) => _ensureSession(
    expectedAccountId: accountId,
    allowWalletAuthorization: allowWalletAuthorization,
  );
}

/// CitizenServe 签发的短期聊天服务访问结果；登录态和 HTTP 合同只属于服务客户端。 / Short-term chat service access results issued by CitizenServe; the login state and HTTP contract only belong to the service client.
class CitizenServeChatAccess {
  const CitizenServeChatAccess({
    required this.realtimeUrl,
    required this.accessToken,
    required this.expiresAt,
  });

  final Uri realtimeUrl;
  final String accessToken;
  final int expiresAt;

  static bool _usableAt(int expiresAt, int now) => expiresAt - now > 60000;

  bool get _isUsable => _usableAt(expiresAt, DateTime.now().millisecondsSinceEpoch);
}

/// 用已有身份准备动作会话，设备未登记或需要鉴权时重试一次。
Future<SquareSessionResolution> resolveCitizenSessionForAction(
  BuildContext context, {
  required SquareSessionProvider provider,
}) async {
  try {
    var resolution = await provider.resolveSession();
    if (!context.mounted) return resolution;
    if (resolution.errorCode == 'device_not_registered' ||
        resolution.errorCode == 'identity_local_missing' ||
        resolution.errorCode == 'authenticationRequired') {
      await provider.registerCurrentDevice();
      resolution = await provider.resolveSession();
    }
    return resolution;
  } on Object catch (error) {
    return SquareSessionResolution.fromError(error);
  }
}

class _FinalizedSessionBinding {
  const _FinalizedSessionBinding(this.user, this.accountId);

  final ServiceUserIdentity user;
  final String accountId;

  bool matches(SquareSession session) =>
      session.userIdentity == user && session.accountId == accountId;
}

mixin _SessionApi on _UserTransport {
  final Map<String, SquareSession> _sessions = {};
  ({SquareSession session, int revision, CitizenServeChatAccess access})?
      _chatAccess;
  // 进行中的握手：同账户并发调用共享同一 Future，杜绝冷启动握手风暴。 / Handshake in progress: concurrent calls for the same account share one Future, preventing a cold-start handshake storm.
  final Map<(String, ServiceUserIdentity?), Future<SquareSession>>
  _inflightSessions = {};
  final Map<String, int> _sessionGenerations = {};

  static void _trackClient(SquareApiClient client) {
    _liveClients.add(WeakReference<SquareApiClient>(client));
  }

  static final List<WeakReference<SquareApiClient>> _liveClients =
      <WeakReference<SquareApiClient>>[];
  static _FinalizedSessionBinding? _finalizedSessionBinding;

  static void _activateFinalizedBinding({
    required ServiceUserIdentity user,
    required String accountId,
  }) {
    final binding = _FinalizedSessionBinding(user, accountId);
    _finalizedSessionBinding = binding;
    for (var index = _liveClients.length - 1; index >= 0; index--) {
      final client = _liveClients[index].target;
      if (client == null) {
        _liveClients.removeAt(index);
        continue;
      }
      // 此入口由已确认的变更调用，即使又回到同一钱包也清除所有在途、
      // 已缓存身份与设备会话。由服务端决定是否可以重建。
      for (final account in {
        ...client._sessions.keys,
        ...client._sessionGenerations.keys,
      }) {
        client.clearSession(account);
      }
      client._retainBlocksForBinding(binding);
    }
  }

  void _disposeSessions() {
    _chatAccess = null;
    _sessions.clear();
    _inflightSessions.clear();
  }

  /// 会话缓存和在途任务固定CID、账户、代次及同一MLS设备。 / Session cache and in-line tasks fix CID, account, generation and the same MLS device.
  Future<SquareSession> ensureSession({
    required String accountId,
    required MlsAuthenticationSource authentication,
    ServiceUserIdentity? expectedUser,
    Future<void> Function(MlsAuthenticationIdentity identity)?
    onDeviceNotRegistered,
  }) async {
    if (_closed) {
      throw const MlsAuthenticationException(
        "服务客户端已关闭",
        code: "identityChanged",
      );
    }
    final identity = await authentication.readIdentity();
    if (identity.accountId != accountId ||
        (expectedUser != null && identity.user != expectedUser)) {
      throw const MlsAuthenticationException(
        '当前账户与请求账户不一致',
        code: 'identityChanged',
      );
    }
    final generation = _sessionGenerations.putIfAbsent(accountId, () => 0);
    final cached = _sessions[accountId];
    if (cached != null &&
        cached.isUsable &&
        cached.userIdentity == identity.user &&
        (expectedUser == null || cached.userIdentity == expectedUser) &&
        cached.deviceId == identity.deviceId &&
        (_finalizedSessionBinding == null ||
            _finalizedSessionBinding!.matches(cached))) {
      await authentication.requireCurrent(identity);
      return cached;
    }
    SquareApiClient.resourceGate?.invalidate(accountId);
    _removeSession(accountId);
    final key = (identity.cacheKey, expectedUser);
    final pending = _inflightSessions[key];
    if (pending != null) return pending;
    late final Future<SquareSession> future;
    future = () async {
      try {
        return await _establishSession(
          identity,
          authentication,
          generation,
          expectedUser,
        );
      } on SquareApiException catch (error) {
        // 只允许本次会话端点明确报告的设备状态进入钱包授权。
        // 无效证明、签名失败、其他阶段或服务故障绝不自动登记。
        final recoverable =
            error.stage == SquareApiStage.session &&
            ((error.errorCode == 'device_not_registered' &&
                    (error.statusCode == 401 || error.statusCode == 403)) ||
                (error.errorCode == 'cid_binding_changed' &&
                    error.statusCode == 401 &&
                    expectedUser == identity.user));
        if (!recoverable || onDeviceNotRegistered == null) rethrow;
        await _requireAuthenticationCurrent(
          identity,
          authentication,
          generation,
        );
        await onDeviceNotRegistered(identity);
        await _requireAuthenticationCurrent(
          identity,
          authentication,
          generation,
        );
        return _establishSession(
          identity,
          authentication,
          generation,
          expectedUser,
        );
      }
    }();
    _inflightSessions[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inflightSessions[key], future)) {
        _inflightSessions.remove(key);
      }
    }
  }

  Future<void> _requireAuthenticationCurrent(
    MlsAuthenticationIdentity identity,
    MlsAuthenticationSource authentication,
    int generation,
  ) async {
    await authentication.requireCurrent(identity);
    if (_closed ||
        (_sessionGenerations[identity.accountId] ?? 0) != generation) {
      throw const MlsAuthenticationException(
        'MLS会话已失效',
        code: 'identityChanged',
      );
    }
  }

  Future<Map<String, String>> _authenticationHeaders({
    required MlsAuthenticationIdentity identity,
    required MlsAuthenticationSource authentication,
    required int generation,
    required String purpose,
    required String method,
    required Uri uri,
    required List<int> body,
    String? sessionToken,
  }) async {
    var stage = 'identity';
    try {
      if (uri.origin != baseUri.origin) {
        throw const MlsAuthenticationException('MLS认证目标服务不一致');
      }
      final bytes = List<int>.unmodifiable(body);
      await _requireAuthenticationCurrent(identity, authentication, generation);
      final random = Random.secure();
      final request = mls.MlsAuthenticationRequest(
        serviceOrigin: uri.origin,
        tokenPurpose: purpose,
        sessionHash: purpose == 'request'
            ? sha256.convert(utf8.encode(sessionToken!)).toString()
            : null,
        nonceId:
            '0x${bytesToHex(List<int>.generate(32, (_) => random.nextInt(256)))}',
        expiresAt: DateTime.now().millisecondsSinceEpoch + 30000,
        httpMethod: method,
        requestTarget: uri.path + (uri.hasQuery ? '?${uri.query}' : ''),
        bodyBytes: bytes,
      );
      stage = 'proof';
      final proof = await authentication.createProof(
        identity: identity,
        request: request,
      );
      await _requireAuthenticationCurrent(identity, authentication, generation);
      validateMlsProofMatches(identity, request, proof);
      return mlsProofHeaders(proof);
    } on SquareApiException {
      // HTTP和传输失败已在实际发送边界分类，不重复读取或输出正文。 / HTTP and transmission failure have been classified in the actual transmission boundary, and the text is not read or output repeatedly.
      rethrow;
    } on Object catch (error) {
      AppLog.failure(
        stage: stage,
        code: error is MlsAuthenticationException
            ? error.code
            : error is mls.MlsException
            ? 'mls_${error.diagnosticCode}'
            : error is FormatException
            ? 'format'
            : 'response_invalid',
      );
      rethrow;
    }
  }

  Future<({Map<String, dynamic> response, int statusCode})> _postAuthentication(
    SquareAuthenticationRequest request,
    String body, {
    String? sessionToken,
    Map<String, String> proofHeaders = const {},
    String? chatDeviceId,
  }) async {
    final stage = request.stage;
    final timer = chatDeviceId != null && AppLog.diagnosticsEnabled
        ? (Stopwatch()..start()) : null;
    int? receivedStatus;
    String? parseCode;
    void record([String? code]) {
      if (timer == null) return;
      AppLog.chatConnection(
        'connection_auth_http',
        deviceId: chatDeviceId,
        route: request.route,
        operation: request.name,
        status: receivedStatus,
        code: parseCode ?? code,
        parse: parseCode != null,
        elapsedMicros: timer.elapsedMicroseconds,
      );
    }
    try {
      final response = await _http
          .post(
            serviceUri(request.path),
            headers: {
              'content-type': 'application/json; charset=utf-8',
              if (sessionToken != null) 'authorization': 'Bearer $sessionToken',
              ...proofHeaders,
            },
            body: body,
          )
          .timeout(const Duration(seconds: 20));
      final statusCode = response.statusCode;
      receivedStatus = statusCode;
      final data = decodeServiceResponse(
          response,
          stage: stage,
          onParseFailure: statusCode >= 200 && statusCode < 300
              ? (code) {
                  parseCode = code;
                  request._recordParseFailure(statusCode, code);
                }
              : null,
      );
      record();
      return (response: data, statusCode: statusCode);
    } on SquareApiException catch (error, stack) {
      record(_chatServiceCode(error));
      Error.throwWithStackTrace(
        SquareAuthenticationException(request, error),
        stack,
      );
    } on Object catch (error, stack) {
      record(_chatServiceCode(error));
      final message = switch (error) {
        SocketException() => '网络连接失败',
        TimeoutException() => '网络请求超时',
        http.ClientException() => '网络传输失败',
        _ => null,
      };
      if (message == null) rethrow;
      AppLog.failure(stage: stage.name, code: 'network_unavailable');
      Error.throwWithStackTrace(
        SquareAuthenticationException(
          request,
          SquareApiException(
            message,
            errorCode: 'network_unavailable',
            stage: stage,
          ),
        ),
        stack,
      );
    }
  }

  Future<SquareSession> _establishSession(
    MlsAuthenticationIdentity identity,
    MlsAuthenticationSource authentication,
    int generation,
    ServiceUserIdentity? expectedUser,
  ) async {
    const request = SquareAuthenticationRequest.session;
    final body = jsonEncode({'account_id': identity.accountId});
    final headers = await _authenticationHeaders(
      identity: identity,
      authentication: authentication,
      generation: generation,
      purpose: 'session',
      method: 'POST',
      uri: serviceUri(request.path),
      body: utf8.encode(body),
    );
    final (:response, :statusCode) = await _postAuthentication(
      request,
      body,
      proofHeaders: headers,
      chatDeviceId: identity.deviceId,
    );
    await _requireAuthenticationCurrent(identity, authentication, generation);
    const fields = {
      'is_ok',
      'session_token',
      'cid_number',
      'device_id',
      'account_id',
      'expires_at',
      'gate',
      'usage',
      'user',
    };
    final token = response['session_token'];
    final expiry = response['expires_at'];
    final user = ServiceUserIdentity.fromJson(response['user']);
    if (!response.keys.every(fields.contains) ||
        response['is_ok'] != true ||
        token is! String ||
        token.isEmpty ||
        expiry is! int ||
        expiry <= DateTime.now().millisecondsSinceEpoch ||
        expiry > mls.MlsAuthenticationRequest.maxJsonInteger ||
        response['cid_number'] != identity.cidNumber ||
        response['device_id'] != identity.deviceId ||
        response['account_id'] != identity.accountId ||
        user == null ||
        user != identity.user ||
        (expectedUser != null && expectedUser != user)) {
      request._recordParseFailure(statusCode, 'invalid_session_receipt');
      AppLog.failure(stage: 'session', code: 'response_invalid');
      throw const MlsAuthenticationException('MLS会话响应与当前身份不一致');
    }
    final fingerprint = sha256.convert(utf8.encode(token)).toString();
    final localMembergate = SquareSession.isLocalMembergateScope(
      response['gate'],
      user: user,
      accountId: identity.accountId,
      deviceId: identity.deviceId,
      fingerprint: fingerprint,
    );
    final next = SquareSession(
      sessionToken: token,
      deviceId: identity.deviceId,
      accountId: identity.accountId,
      expiresAt: expiry,
      userIdentity: user,
      localMembergate: localMembergate
          ? (origin: baseUri.origin, fingerprint: fingerprint)
          : null,
      requireCurrent: () =>
          _requireAuthenticationCurrent(identity, authentication, generation),
      authenticateRequest:
          ({
            required method,
            required uri,
            required body,
            required sessionToken,
          }) {
            if (sessionToken != token) {
              throw const MlsAuthenticationException('请求会话与认证设备不一致');
            }
            return _authenticationHeaders(
              identity: identity,
              authentication: authentication,
              generation: generation,
              purpose: 'request',
              method: method,
              uri: uri,
              body: body,
              sessionToken: token,
            );
          },
    );
    if (_finalizedSessionBinding != null &&
        !_finalizedSessionBinding!.matches(next)) {
      throw const MlsAuthenticationException(
        '当前CID绑定已切换',
        code: 'identityChanged',
      );
    }
    // 基础会话已通过核验，会员快照单独解析。
    _sessions[identity.accountId] = next;
    try {
      SquareApiClient.resourceGate?.observe(baseUri.origin, next, response);
    } on SquareApiException catch (error) {
      request._recordParseFailure(
        statusCode,
        error.errorCode == _groupMemberLimitInvalid
            ? _groupMemberLimitInvalid
            : 'membership_plan_invalid',
      );
      return next;
    }
    if (SquareApiClient.resourceGate is MembershipResourceGate) {
      unawaited(_refreshMemberBadge(next));
    }
    return next;
  }

  Future<void> _refreshMemberBadge(SquareSession session) async {
    try {
      await MembershipAccess._authorizeSession(
        session,
        client: this,
      );
    } on Object {
      // Leave the badge unresolved until a service read succeeds.
    }
  }

  /// 清除某账户的本地会话缓存（注销后调用，配合 Worker 端会话失效实现零残留）。 / Clear the local session cache of an account (call after logging out, and cooperate with the Worker-end session failure to achieve zero residue).
  void clearSession(String accountId) {
    SquareApiClient.resourceGate?.invalidate(accountId);
    _removeSession(accountId);
    _sessionGenerations[accountId] = (_sessionGenerations[accountId] ?? 0) + 1;
    _inflightSessions.clear();
  }

  void _removeSession(String accountId) {
    _sessions.remove(accountId);
    if (_chatAccess?.session.accountId == accountId) _chatAccess = null;
  }

  /// 钱包授权已持久保存；每次登记直接使用同一MLS身份签署带随机nonce的真实请求。 / The wallet authorization has been saved permanently; each time you register, you can directly use the same MLS identity to sign a real request with a random nonce.
  Future<MlsDeviceChallenge> challengeMlsDevice({
    required MlsAuthenticationIdentity identity,
    required MlsAuthenticationSource authentication,
  }) async {
    const request = SquareAuthenticationRequest.deviceChallenge;
    final generation = _sessionGenerations.putIfAbsent(
      identity.accountId,
      () => 0,
    );
    const body = '{"purpose":"device_challenge"}';
    final headers = await _authenticationHeaders(
      identity: identity,
      authentication: authentication,
      generation: generation,
      purpose: 'device',
      method: 'POST',
      uri: serviceUri(request.path),
      body: utf8.encode(body),
    );
    final (:response, :statusCode) = await _postAuthentication(
      request,
      body,
      proofHeaders: headers,
      chatDeviceId: identity.deviceId,
    );
    await _requireAuthenticationCurrent(identity, authentication, generation);
    final nonce = response['nonce_id'];
    final expiry = response['expires_at'];
    final now = DateTime.now().millisecondsSinceEpoch;
    // 设备挑战沿用钱包二维码授权期限，MLS请求证明的期限单独校验。
    if (response.length != 2 ||
        nonce is! String ||
        !RegExp(r'^0x[0-9a-f]{64}$').hasMatch(nonce) ||
        expiry is! int ||
        expiry <= 0 ||
        expiry > mls.MlsAuthenticationRequest.maxJsonInteger ||
        expiry - now > maxQrRequestLifetimeSeconds * 1000) {
      request._recordParseFailure(statusCode, 'invalid_device_challenge');
      throw const MlsAuthenticationException(
        'MLS登记挑战无效',
        code: 'invalid_device_challenge',
      );
    }
    if (expiry <= now) {
      request._recordParseFailure(statusCode, 'stale_device_binding');
      throw const MlsAuthenticationException(
        'MLS登记授权已过期',
        code: 'stale_device_binding',
      );
    }
    return (nonceId: nonce, expiresAt: expiry);
  }

  Future<void> registerMlsDevice({
    required MlsAuthenticationIdentity identity,
    required MlsAuthenticationSource authentication,
    required MlsDeviceChallenge challenge,
    required String bindingSignatureHex,
    UserRegistrationChain? createUser,
  }) async {
    const request = SquareAuthenticationRequest.deviceRegistration;
    final generation = _sessionGenerations.putIfAbsent(
      identity.accountId,
      () => 0,
    );
    final body = jsonEncode({
      'account_id': identity.accountId,
      'public_key': identity.publicKey,
      'nonce_id': challenge.nonceId,
      'expires_at': challenge.expiresAt,
      'binding_signature': bindingSignatureHex,
      if (createUser != null)
        'create_user': {
          'cid_number': identity.cidNumber,
          'chain_id': createUser.chainId,
          'genesis_hash': createUser.genesisHash,
        },
      if (createUser?.bindingTransaction case final receipt?)
        'binding_transaction': {
          'tx_hash': receipt.txHash,
          'block_hash': receipt.blockHash,
          'signer': receipt.signer,
        },
    });
    final headers = await _authenticationHeaders(
      identity: identity,
      authentication: authentication,
      generation: generation,
      purpose: 'device',
      method: 'POST',
      uri: serviceUri(request.path),
      body: utf8.encode(body),
    );
    final (:response, :statusCode) = await _postAuthentication(
      request,
      body,
      proofHeaders: headers,
      chatDeviceId: identity.deviceId,
    );
    await _requireAuthenticationCurrent(identity, authentication, generation);
    const fields = {'is_ok', 'cid_number', 'device_id', 'user'};
    if (response.length != fields.length ||
        !response.keys.every(fields.contains) ||
        response['is_ok'] != true ||
        response['cid_number'] != identity.cidNumber ||
        response['device_id'] != identity.deviceId ||
        ServiceUserIdentity.fromJson(response['user']) != identity.user) {
      request._recordParseFailure(statusCode, 'invalid_device_receipt');
      AppLog.failure(stage: 'registration', code: 'response_invalid');
      throw const MlsAuthenticationException(
        'MLS登记回执与当前身份不一致',
        code: 'response_invalid',
      );
    }
  }

  /// 使用钱包证明向服务端恢复已登记的身份和账户名单。
  Future<IdentityBinding?> lookupRegisteredWallet({
    required CitizenNetwork network,
    required String accountId,
    required Future<Uint8List> Function(Uint8List payload, int expiresAtMillis) sign,
  }) async {
    final issuedAt = DateTime.now().millisecondsSinceEpoch;
    final random = Random.secure();
    final nonce = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final hash = network.genesisHash;
    if (!RegExp(r'^0x[0-9a-f]{64}$').hasMatch(hash) ||
        !isCitizenAccountId(accountId)) {
      throw const MlsAuthenticationException('服务端身份请求无效');
    }
    Future<Uint8List> scale(String value) =>
        CitizenSdk.encodePayload(CitizenSigningPayload.scaleString(value));
    final payload = Uint8List.fromList([
      1,
      ...await scale(network.chainId),
      for (var i = 2; i < hash.length; i += 2)
        int.parse(hash.substring(i, i + 2), radix: 16),
      ...await scale(accountId),
      ...await scale(baseUri.origin),
      ...await CitizenSdk.encodePayload(
        CitizenSigningPayload.u64Le(BigInt.from(issuedAt)),
      ),
      ...nonce,
    ]);
    final signature = await sign(
      payload,
      issuedAt + maxQrRequestLifetimeSeconds * 1000,
    );
    final proof = base64UrlEncode(
      utf8.encode(
        jsonEncode({
          'chain_id': network.chainId,
          'genesis_hash': hash,
          'account_id': accountId,
          'issued_at': issuedAt,
          'nonce_id': '0x${bytesToHex(nonce)}',
          'signature': '0x${bytesToHex(signature)}',
        }),
      ),
    ).replaceAll('=', '');
    final Map<String, dynamic> response;
    try {
      final result = await _postAuthentication(
        SquareAuthenticationRequest.walletLookup,
        '{"purpose":"lookup_user"}',
        proofHeaders: {'x-mls-proof': proof},
      );
      response = result.response;
    } on SquareApiException catch (error) {
      AppLog.failure(
        stage: 'wallet_lookup',
        statusCode: error.statusCode,
        code: error.errorCode ?? 'response_invalid',
      );
      if (error.statusCode == 404 && error.errorCode == 'user_not_found') {
        return null;
      }
      rethrow;
    }
    final user = ServiceUserIdentity.fromJson(response['user']);
    final accounts = response['wallet_accounts'];
    final realName = response['real_name_identity'];
    if (response.length != 5 ||
        !response.containsKey('real_name_identity') ||
        response['is_ok'] != true ||
        response['account_id'] != accountId ||
        user == null ||
        user.chainId != network.chainId ||
        user.genesisHash != hash ||
        (realName != null && realName is! bool) ||
        accounts is! List ||
        accounts.any((item) => item is! String)) {
      throw const MlsAuthenticationException('服务端用户查找回执无效');
    }
    final confirmed = IdentityBinding(
      genesisHash: hash,
      chainId: user.chainId,
      cidNumber: user.cidNumber,
      accountId: accountId,
      walletAccounts: List<String>.unmodifiable(accounts),
      realNameIdentity: realName as bool?,
    );
    try {
      confirmed.validate();
    } on FormatException {
      throw const MlsAuthenticationException('服务端用户查找回执无效');
    }
    return confirmed;
  }

  /// 许可由宿主当前会话签发；传输可用性仍由聊天适配交付验收。 / The license is issued by the host's current session; the transmission availability is still delivered by chat adaptation for acceptance.
  Future<CitizenServeChatAccess> fetchChatAccess({
    required SquareSession session,
    required String deviceId,
  }) async {
    if (deviceId != session.deviceId) {
      throw const SquareApiException('聊天许可设备不一致');
    }
    const route = '/chat/access';
    final timer = AppLog.diagnosticsEnabled ? (Stopwatch()..start()) : null;
    int? status;
    String? parseCode;
    var parsing = false;
    void record([String? code]) {
      AppLog.chatConnection(
        'connection_chat_access',
        deviceId: deviceId,
        route: '/api/citizenserve$route',
        status: status,
        code: code,
        parse: code != null && parsing,
        elapsedMicros: timer?.elapsedMicroseconds,
      );
    }
    try {
      await session.validateCurrent();
      final response = await protectedJsonRequest(
        http.Request('POST', serviceUri(route))
          ..followRedirects = false
          ..body = '{}',
        session,
      );
      final received = response.statusCode;
      status = received;
      await session.validateCurrent();
      parsing = received >= 200 && received < 300;
      final data = decodeServiceResponse(response,
          onParseFailure: parsing ? (code) => parseCode = code : null);
      final access = _decodeChatAccess(data, session);
      record();
      return access;
    } catch (error) {
      record(parseCode ?? (parsing ? 'invalid_chat_access_receipt' : _chatServiceCode(error)));
      rethrow;
    }
  }

  CitizenServeChatAccess _decodeChatAccess(
    Map<String, dynamic> data,
    SquareSession session,
  ) {
    final realtimeValue = requireResponseString(data, 'realtime_url');
    final realtime = Uri.tryParse(realtimeValue);
    // Dart未定义WSS默认端口，还会把显式:0规范化掉；从原文按安全443计算， / Dart does not define the default port of WSS, and will also standardize the explicit: 0; from the original text, it is calculated according to security 443,
    // 保留显式端口（包括0）的同源拒绝，不改变实际WSS许可地址。 / Keep the same-source rejection of the explicit port (including 0) without changing the actual WSS license address.
    final realtimePort = realtime?.scheme == 'wss'
        ? Uri.tryParse(
            'https${realtimeValue.substring(realtimeValue.indexOf(':'))}',
          )?.port
        : null;
    final token = requireResponseString(data, 'access_token');
    final now = DateTime.now().millisecondsSinceEpoch;
    final expiry = data['expires_at'];
    final recheck = data['recheck_at'];
    if (data['is_ok'] != true ||
        data.keys.any(
          (key) => !const {
            'is_ok',
            'realtime_url',
            'access_token',
            'expires_at',
            'recheck_at',
            'gate',
            'usage',
          }.contains(key),
        ) ||
        realtime == null ||
        realtime.scheme != 'wss' ||
        realtime.host != baseUri.host ||
        realtimePort != baseUri.port ||
        realtime.userInfo.isNotEmpty ||
        realtime.path != '/api/citizenserve/chat/realtime' ||
        realtime.pathSegments.join('/') != 'api/citizenserve/chat/realtime' ||
        realtime.hasQuery ||
        realtime.hasFragment ||
        expiry is! int ||
        recheck is! int ||
        token.length > 16 * 1024 ||
        token.codeUnits.any((unit) => unit <= 32 || unit >= 127) ||
        !CitizenServeChatAccess._usableAt(expiry, now) ||
        expiry > session.expiresAt ||
        recheck <= now ||
        recheck > expiry) {
      throw const SquareApiException('聊天许可回执无效');
    }
    return CitizenServeChatAccess(
      realtimeUrl: realtime,
      accessToken: token,
      expiresAt: expiry,
    );
  }
}

String _chatServiceCode(Object error) => switch (error) {
  SquareApiException(:final errorCode?) => errorCode,
  MlsAuthenticationException(:final code) => code,
  AccountSecurityException(:final code) => code,
  SquarePreflightException(:final code) => code,
  TimeoutException() => 'timeout',
  SocketException() => 'socket_error',
  http.ClientException() => 'network_transport_failed',
  FormatException() => 'format_invalid',
  _ => 'operation_failed',
};
