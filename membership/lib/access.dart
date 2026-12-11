part of 'membership.dart';

class SubscriptionException implements Exception {
  const SubscriptionException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class MembershipAccess {
  /// 唯一预检实例：规则/用量来自服务端，未决预留只在本进程存活。 / The only pre-inspection instance: the rule/dosage comes from the server, and the outstanding reservation only survives in this process.
  static final MembershipResourceGate resourceGate = MembershipResourceGate();

  /// 唯一请求/权限缓存；离线展示快照不参与授权。所有消费者共用同一个进行中Future。 / Unique request/permission cache; offline display snapshots do not participate in authorization. All consumers share the same in progress Future.
  static final Map<String, _ResourceAuthorization> _authorizations = {};
  static String? _currentAuthorizedCidNumber;
  static final Map<String, SquareSession> _citizenSessions = {};
  static ChainDataService? _chainSource;
  static final Map<String, Map<String, SquareMembershipPlan>> _plans = {};

  /// 图片渲染只读取已有会话，不触发登录、设备登记、PIN或会员请求。 / Picture rendering only reads existing sessions and does not trigger login, device registration, PIN or member requests.
  static SquareSession? get currentSession {
    final session = _citizenSessions[_currentAuthorizedCidNumber];
    return session?.isUsable == true ? session : null;
  }

  static int _cacheGeneration = 0;

  @visibleForTesting
  static int Function()? nowForTesting;
  static int _now() =>
      nowForTesting?.call() ?? DateTime.now().millisecondsSinceEpoch;

  static bool _sameSession(SquareSession left, SquareSession right) =>
      left.cidNumber.trim() == right.cidNumber.trim() &&
      left.accountId == right.accountId &&
      left.userIdentity == right.userIdentity &&
      left.deviceId == right.deviceId &&
      left.localMembergate == right.localMembergate &&
      left.expiresAt == right.expiresAt &&
      left.sessionToken == right.sessionToken;

  static Future<void> _validateSession(SquareSession session) async {
    await session.validateCurrent();
    if (session.cidNumber.trim().isEmpty ||
        session.sessionToken.isEmpty ||
        session.expiresAt <= _now()) {
      throw const SquareApiException(
        '当前公民会话不可用',
        statusCode: 401,
        errorCode: 'invalid_session',
      );
    }
  }

  /// 普通业务直接请求原接口，由服务端门禁决定；这里不前置GET会员。 / Ordinary business directly requests the original interface, which is decided by the server access control; there is no pre-GET membership here.
  static Future<void> requireSquareSession(SquareSession session) async {
    await _validateSession(session);
    rememberCitizenSession(session);
  }

  /// 全部业务共享当前公民会话引用；切账户/令牌/设备后旧Future不得写回。 / All business shares the current citizen session reference; the old Future shall not be written back after cutting the account/token/device.
  static void rememberCitizenSession(SquareSession session) {
    final cid = session.cidNumber.trim();
    if (cid.isEmpty) {
      return;
    }
    final old = _citizenSessions[cid];
    if ((_currentAuthorizedCidNumber != null &&
            _currentAuthorizedCidNumber != cid) ||
        (old != null && !_sameSession(old, session))) {
      _cacheGeneration++;
      _authorizations.clear();
      _plans.clear();
    }
    _citizenSessions.removeWhere((key, _) => key != cid);
    _citizenSessions[cid] = session;
    _currentAuthorizedCidNumber = cid;
  }

  static void invalidateCitizenAccount(String accountId) {
    if (_squarePublicationRules?.session.accountId == accountId)
      _squarePublicationRules = null;
    resourceGate.invalidate(accountId);
    _cacheGeneration++;
    _authorizations.clear();
    _citizenSessions.removeWhere((_, value) => value.accountId == accountId);
  }

  /// 只有明确失效路径调用；MembershipRevision表示缓存已推进，不能反向删除它。 / Only clear failure path calls; MembershipRevision indicates that the cache has been advanced and cannot be deleted in reverse.
  static void invalidateBusinessMembership(String? cidNumber) {
    if (cidNumber == null ||
        _squarePublicationRules?.session.cidNumber == cidNumber) {
      _squarePublicationRules = null;
    }
    resourceGate.expireMember(cidNumber);
    if (cidNumber == null) {
      return;
    }
    _cacheGeneration++;
    _authorizations.remove(cidNumber.trim());
  }

  static bool chatAuthorizationResolvedFor(String cidNumber) =>
      _citizenSessions.containsKey(cidNumber.trim());
  static bool chatAuthorizedFor(String cidNumber) {
    final session = _citizenSessions[cidNumber.trim()];
    return session != null && session.expiresAt > _now();
  }

  static bool _activeBusinessMembership(SquareResourceAuthorization state) =>
      state.allowed && state.validUntil > _now();

  static SquareMembershipPlan? _lightPlan(SquareSession session) {
    final source = _chainSource, data = source?.snapshot;
    if (source == null ||
        source.isStale ||
        data == null ||
        !session.isUsable ||
        data.accountId != session.accountId ||
        data.ownCid != session.cidNumber ||
        data.genesisHash != session.userIdentity.genesisHash) {
      return null;
    }
    if (data.own?.platform?.isEffectiveAt(_now()) != true) {
      return null;
    }
    final level = data.memberLevel(session.cidNumber);
    return level == null ? null : _plans[session.cidNumber]?[level];
  }

  static int chatFileMaxBytesFor(String cidNumber) {
    final session = _citizenSessions[cidNumber];
    return session == null ? 0 : _authorizedPlan(session)?.fileLimit ?? 0;
  }

  static SquareMembershipPlan? _authorizedPlan(SquareSession session) {
    final authorization = cachedResourcesFor(
      user: session.userIdentity,
      accountId: session.accountId,
    );
    return authorization?.allowed == true ? authorization?.plan : null;
  }

  static int get currentChatFileMaxBytes => _currentAuthorizedCidNumber == null
      ? 0
      : chatFileMaxBytesFor(_currentAuthorizedCidNumber!);
  static String get currentChatFileSizeLabel =>
      _chatFileSizeLabel(currentChatFileMaxBytes);
  static String chatFileSizeLabelFor(String cidNumber) =>
      _chatFileSizeLabel(chatFileMaxBytesFor(cidNumber));
  static void markAttachmentAuthorizationUnavailable(String cidNumber) {
    _currentAuthorizedCidNumber = cidNumber.trim();
    invalidateBusinessMembership(cidNumber);
    _plans.remove(cidNumber);
  }

  /// SDK异步附件钩子使用同一入口；文字/表情/打开聊天不调用。 / SDK asynchronous attachment hooks use the same entrance; text/emoji/open chat are not called.
  static Future<void> prepareAttachment(
    SquareSession session, {
    SubscriptionService? service,
  }) async {
    await _validateSession(session);
    rememberCitizenSession(session);
    final authorization = service == null
        ? await _authorizeSession(
            session,
            client: MembershipHost.current.client(),
          )
        : await service.authorizeResources(session);
    await _validateSession(session);
    if (!authorization.allowed || (authorization.plan?.fileLimit ?? 0) <= 0) {
      throw const SquareApiException(
        '附件规则尚未取得',
        errorCode: 'resource_rules_unknown',
      );
    }
  }

  /// 自动补发只派生唯一缓存；不建立会话、不查询会员、不把展示快照当授权。 / Automatic reissue only derives a unique cache; does not establish a session, does not query members, and does not authorize the display of snapshots.
  static Future<bool> cachedAttachmentAuthorized({
    required ServiceUserIdentity? user,
    required String accountId,
    String? expectedDeviceId,
  }) async {
    final cidNumber = user?.cidNumber;
    if (cidNumber == null) return false;
    final s = _citizenSessions[cidNumber];
    if (s == null ||
        s.accountId != accountId ||
        s.userIdentity != user ||
        expectedDeviceId != null && s.deviceId != expectedDeviceId ||
        chatFileMaxBytesFor(cidNumber) <= 0) {
      return false;
    }
    await _validateSession(s);
    return chatFileMaxBytesFor(cidNumber) > 0;
  }

  static String _chatFileSizeLabel(int bytes) =>
      SquareMembershipPlan.formatBytes(bytes);

  /// 会员页的只读展示入口：不建立会话、不联网，也不代替链上订阅事实。 / The read-only display entrance of the membership page: does not establish a conversation, does not connect to the Internet, and does not replace the fact of subscription on the chain.
  static SquareResourceAuthorization? cachedResourcesFor({
    required ServiceUserIdentity? user,
    required String accountId,
  }) {
    final entry = _authorizations[user?.cidNumber];
    final now = _now();
    if (entry == null ||
        entry.pending ||
        entry.failed ||
        entry.session.accountId != accountId ||
        entry.session.userIdentity != user ||
        !_currentEntry(entry) ||
        now < entry.checkedAt ||
        now >= entry.deadline) {
      return null;
    }
    return entry.resolved;
  }

  static bool _currentEntry(_ResourceAuthorization entry) {
    final cid = entry.session.cidNumber.trim(), session = _citizenSessions[cid];
    return identical(_authorizations[cid], entry) &&
        entry.generation == _cacheGeneration &&
        session != null &&
        _sameSession(session, entry.session) &&
        entry.session.expiresAt > _now();
  }

  static void _install(
    _ResourceAuthorization entry,
    SquareResourceAuthorization state,
  ) {
    final now = _now();
    entry.checkedAt = now;
    entry.resolved = state;
    entry.failed = false;
    final active = _activeBusinessMembership(state);
    var end = now + (active ? 60000 : 30000);
    if (state.validUntil < end) {
      end = state.validUntil;
    }
    if (entry.session.expiresAt < end) {
      end = entry.session.expiresAt;
    }
    entry.deadline = end;
  }

  static ({
    SquareSession session,
    Future<SquareResourceAuthorization> Function(SquareSession) load,
    Future<SquareResourceAuthorization> future,
  })?
  _squarePublicationRules;

  /// 广场只缓存本地门禁读取结果，避免复用旧会员查询的权益。
  static Future<SquareResourceAuthorization> squarePublicationRules(
    SquareSession session,
    Future<SquareResourceAuthorization> Function(SquareSession) load,
  ) async {
    await _validateSession(session);
    final cached = _squarePublicationRules;
    if (cached != null &&
        cached.load == load &&
        _sameSession(cached.session, session)) {
      final rules = await cached.future;
      await _validateSession(session);
      if (!identical(_squarePublicationRules?.future, cached.future)) {
        throw const SubscriptionException('广场会员许可已变化');
      }
      if (rules.validUntil > _now()) return rules;
      if (identical(_squarePublicationRules?.future, cached.future))
        _squarePublicationRules = null;
      return squarePublicationRules(session, load);
    }
    final request = Future<SquareResourceAuthorization>.sync(
      () => load(session),
    );
    _squarePublicationRules = (session: session, load: load, future: request);
    try {
      final rules = await request;
      await _validateSession(session);
      if (!identical(_squarePublicationRules?.future, request)) {
        throw const SubscriptionException('广场会员许可已变化');
      }
      return rules;
    } catch (_) {
      if (identical(_squarePublicationRules?.future, request))
        _squarePublicationRules = null;
      rethrow;
    }
  }

  static void invalidateSquarePublicationRules(SquareSession session) {
    final cached = _squarePublicationRules;
    if (cached != null && _sameSession(cached.session, session)) {
      _squarePublicationRules = null;
    }
  }

  static Future<SquareResourceAuthorization> _authorizeSession(
    SquareSession session, {
    required MembershipClient client,
    bool forceRefresh = false,
  }) async {
    await _validateSession(session);
    rememberCitizenSession(session);
    final cid = session.cidNumber.trim(), now = _now();
    final existing = _authorizations[cid];
    if (existing != null &&
        _currentEntry(existing) &&
        _sameSession(existing.session, session) &&
        (existing.pending ||
            ((!forceRefresh || existing.failed) &&
                now >= existing.checkedAt &&
                now < existing.deadline))) {
      final state = await existing.state;
      await _validateSession(session);
      if (!_currentEntry(existing)) {
        throw const SubscriptionException('会员会话已变化');
      }
      return state;
    }
    final entry = _ResourceAuthorization(session, _cacheGeneration);
    _authorizations[cid] = entry;
    entry.state = () async {
      try {
        final state = await client.fetchResourceAuthorization(session);
        await _validateSession(session);
        if (!_currentEntry(entry)) {
          throw const SubscriptionException('会员会话已变化');
        }
        _install(entry, state);
        entry.pending = false;
        return state;
      } on Object catch (error) {
        if (_currentEntry(entry)) {
          entry.pending = false;
          entry.failed = true;
          entry.resolved = null;
          entry.checkedAt = _now();
          final retry = _now() + 5000;
          entry.deadline = retry < session.expiresAt
              ? retry
              : session.expiresAt;
          // 限流、全部服务端临时故障及无HTTP响应沿用同一5秒失败Future。 / Flow limitation, temporary failure of all servers and no HTTP response follow the same 5-second failure Future.
          if (error is SquareApiException &&
              error.statusCode != null &&
              error.statusCode != 429 &&
              (error.statusCode! < 500 || error.statusCode! > 599)) {
            _authorizations.remove(cid);
          }
        }
        rethrow;
      }
    }();
    return entry.state;
  }
}

enum MembershipDisplayDecision { activeConfirmed, inactiveConfirmed }

class _ResourceAuthorization {
  _ResourceAuthorization(this.session, this.generation);
  final SquareSession session;
  final int generation;
  late final Future<SquareResourceAuthorization> state;
  int checkedAt = 0;
  int deadline = 0;
  bool pending = true;
  bool failed = false;
  SquareResourceAuthorization? resolved;
}

/// 广场及云端详情的共同显示门禁；已校验的本人本地副本保持原离线呈现。 / The common display access control of the details of the square and the cloud; the verified local copy of the person remains the original offline display.
@immutable
class MembershipRevisionEvent {
  const MembershipRevisionEvent({
    required this.cidNumber,
    required this.revision,
  });

  final String cidNumber;
  final int revision;
}

/// CitizenApp 会员缓存刷新唯一广播器。 / CitizenApp member cache refreshes the unique broadcaster.
///
/// 钱包 revision 只表示钱包／身份绑定变化，不能混入纯会员变化；CitizenServe 快照写入 / Wallet revision only indicates the change of wallet/identity binding, and cannot be mixed into the change of pure membership; CitizenServe snapshot writing
/// 统一缓存后通过本广播器按 CID 定向刷新页面；监听器不得先删除新缓存再查询。 / After unifying the cache, refresh the page according to the CID direction through this broadcaster; the listener must not delete the new cache before querying.
/// 显式失效由身份/会员操作执行，广播本身不触发网络读取。 / Explicit failure is performed by identity/member operation, and the broadcast itself does not trigger network reading.
class MembershipRevision {
  MembershipRevision._();

  static final MembershipRevision instance = MembershipRevision._();

  final ValueNotifier<MembershipRevisionEvent?> listenable =
      ValueNotifier<MembershipRevisionEvent?>(null);

  int _revision = 0;

  void notifyChanged(String cidNumber) {
    final normalized = cidNumber.trim();
    if (normalized.isEmpty) return;
    listenable.value = MembershipRevisionEvent(
      cidNumber: normalized,
      revision: ++_revision,
    );
  }
}
