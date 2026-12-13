part of 'user.dart';

/// 与服务端dm_policy一致的收信规则；不从联系人或会员推导。 / The receiving rules are consistent with the server dm_policy; not derived from contacts or members.
enum DmPolicy {
  all('允许私信'),
  following('我关注的'),
  mutual('相互关注的'),
  none('禁止私信');

  const DmPolicy(this.label);
  final String label;
}

enum ProfileVisibility {
  public('公开可见'),
  private('仅自己可见'),
  followers('关注我的可见'),
  mutual('互相关注的可见');

  const ProfileVisibility(this.label);
  final String label;
}

/// 云端当前CID的完整隐私值；各项保存仅提交本次选择。 / The complete privacy value of the current CID in the cloud; each storage is only submitted for this selection.
class PrivacySettings {
  const PrivacySettings({
    required this.dmPolicy,
    required this.profileVisibility,
  });
  final DmPolicy dmPolicy;
  final ProfileVisibility profileVisibility;
}

mixin _PrivacyApi on _UserTransport {
  final blockRevision = ValueNotifier<int>(0);
  final _blocks = <(ServiceUserIdentity, String), Set<String>>{};
  final _completeBlocks = <(ServiceUserIdentity, String)>{};
  final _blockReads = <(ServiceUserIdentity, String), Future<Set<String>>>{};
  int _blockChanges = 0;

  void _retainBlocksForBinding(_FinalizedSessionBinding binding) {
    _blockChanges++;
    final owner = (binding.user, binding.accountId);
    _blocks.removeWhere((key, _) => key != owner);
    _completeBlocks.retainWhere(_blocks.containsKey);
    _blockReads.clear();
  }

  void _disposeBlocks() {
    _blocks.clear();
    _completeBlocks.clear();
    _blockReads.clear();
    blockRevision.dispose();
  }

  PrivacySettings _decodePrivacy(Map<String, dynamic> data) {
    if (data.length != 3 ||
        data['is_ok'] != true ||
        !DmPolicy.values.any((policy) => policy.name == data['dm_policy']) ||
        !ProfileVisibility.values.any(
          (v) => v.name == data['profile_visibility'],
        )) {
      throw const SquareApiException('隐私权限响应无效');
    }
    return PrivacySettings(
      dmPolicy: DmPolicy.values.singleWhere((p) => p.name == data['dm_policy']),
      profileVisibility: ProfileVisibility.values.singleWhere(
        (v) => v.name == data['profile_visibility'],
      ),
    );
  }

  String _privacyKey(ServiceUserIdentity user, String account) =>
      'privacy.${jsonEncode([user.cidNumber, user.chainId, user.genesisHash, account])}';

  Future<PrivacySettings?> readPrivacyDisplay(
    ServiceUserIdentity user,
    String account,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_privacyKey(user, account));
      if (raw == null) return null;
      return _decodePrivacy((jsonDecode(raw) as Map).cast<String, dynamic>());
    } on Object {
      return null;
    }
  }

  Future<void> writePrivacyDisplay(
    ServiceUserIdentity user,
    String account,
    PrivacySettings privacy,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_privacyKey(user, account), jsonEncode({
      'is_ok': true,
      'dm_policy': privacy.dmPolicy.name,
      'profile_visibility': privacy.profileVisibility.name,
    }));
  }

  Future<PrivacySettings> fetchPrivacy(SquareSession session) async =>
      _decodePrivacy(await getProtectedJson('/user/privacy', session: session));
  Future<PrivacySettings> savePrivacy(
    SquareSession session, {
    DmPolicy? dmPolicy,
    ProfileVisibility? profileVisibility,
  }) async {
    if (dmPolicy == null && profileVisibility == null) {
      throw ArgumentError('没有隐私修改');
    }
    final saved = _decodePrivacy(
      await putProtectedJson('/user/privacy', {
        if (dmPolicy != null) 'dm_policy': dmPolicy.name,
        if (profileVisibility != null)
          'profile_visibility': profileVisibility.name,
      }, session: session),
    );
    if (dmPolicy != null && saved.dmPolicy != dmPolicy ||
        profileVisibility != null &&
            saved.profileVisibility != profileVisibility) {
      throw const SquareApiException('云端隐私回执与本次选择不一致');
    }
    return saved;
  }

  bool isBlocked(String owner, String peer) => _blocks.entries.any(
    (entry) => entry.key.$1.cidNumber == owner && entry.value.contains(peer),
  );

  Set<String>? readBlockedUsers(ServiceUserIdentity user, String account) =>
      _completeBlocks.contains((user, account)) ? _blocks[(user, account)] : null;

  Future<Set<String>> blockedUsers(
    SquareSession session, {
    bool refresh = false,
  }) async {
    await session.validateCurrent();
    final owner = (session.userIdentity, session.accountId);
    final cached = _blocks[owner];
    if (!refresh && cached != null && _completeBlocks.contains(owner)) {
      return cached;
    }
    final pending = _blockReads[owner];
    if (pending != null) return pending;
    final epoch = _blockChanges;
    final read = () async {
      final peers = <String>{};
      String? cursor;
      do {
        final page = await getProtectedJson(
          '/8964/blocks?limit=50${cursor == null ? '' : '&cursor=${Uri.encodeQueryComponent(cursor)}'}',
          session: session,
        );
        final items = page['items'];
        final next = page['next_cursor'];
        if (page['is_ok'] != true ||
            items is! List ||
            items.any(
              (item) =>
                  item is! String || item.isEmpty || item == session.cidNumber,
            ) ||
            (next != null &&
                (next is! String ||
                    (cursor != null && next.compareTo(cursor) <= 0) ||
                    items.isEmpty ||
                    items.last != next))) {
          throw const SquareApiException('黑名单响应无效');
        }
        peers.addAll(items.cast<String>());
        cursor = next as String?;
      } while (cursor != null);
      if (epoch != _blockChanges) {
        final current = _blocks[owner];
        if (current != null && _completeBlocks.contains(owner)) return current;
        throw const SquareApiException('黑名单身份已变化');
      }
      final saved = Set<String>.unmodifiable(peers);
      _blocks[owner] = saved;
      _completeBlocks.add(owner);
      if (cached == null || !setEquals(cached, saved)) blockRevision.value++;
      return saved;
    }();
    _blockReads[owner] = read;
    try {
      return await read;
    } finally {
      if (identical(_blockReads[owner], read)) _blockReads.remove(owner);
    }
  }

  Future<void> setBlocked(
    SquareSession session,
    String peer,
    bool blocked,
  ) async {
    if (peer.isEmpty || peer == session.cidNumber) {
      throw ArgumentError('黑名单目标无效');
    }
    final owner = (session.userIdentity, session.accountId);
    final request = http.Request(
      blocked ? 'PUT' : 'DELETE',
      serviceUri('/8964/blocks/${Uri.encodeComponent(peer)}'),
    );
    final reply = decodeServiceResponse(
      await protectedJsonRequest(request, session),
    );
    if (reply['is_ok'] != true || reply['blocked'] != blocked) {
      throw const SquareApiException('黑名单保存回执无效');
    }
    await session.validateCurrent();
    if (_closed) throw http.ClientException('服务客户端已关闭');
    _blockChanges++;
    _blockReads.remove(owner);
    // 写回执立即更新局部状态，完整名单只在实际打开列表时读取。 / Write the receipt to update the local status immediately, and the complete list is only read when the list is actually opened.
    final peers = {...?_blocks[owner]};
    if (blocked) {
      peers.add(peer);
    } else {
      peers.remove(peer);
    }
    _blocks[owner] = Set<String>.unmodifiable(peers);
    blockRevision.value++;
  }

  /// 只检查主页隐私，不下载资料或代替完整主页的会员门禁。 / Only check the privacy of the homepage, do not download information or replace the member access control of the complete homepage.
  Future<void> requireProfileAccess(
    String cidNumber,
    SquareSession session,
  ) async {
    final data = await getProtectedJson(
      '/user/profiles/${Uri.encodeComponent(cidNumber)}/access',
      session: session,
    );
    if (data.length != 1 || data['is_ok'] != true) {
      throw const SquareApiException('主页权限响应无效');
    }
  }
}
