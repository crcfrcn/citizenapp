part of 'user.dart';

// 提交或恢复注销，取得云端真实完成后逐项清理本地数据。 / Submit or resume logout, and clean up the local data item by item after the real completion of the cloud.

/// 注销用户编排：签名提交或恢复查询 → 云端真实完成 → 逐项清理本地。 / Log out of user arrangement: signature submission or resume query → real completion in the cloud → clean up the local item by item.
///
/// 顺序钉死：**先取得服务端完成回执**（op_tag 0x1D 主钥签名；失败即上抛、绝不清本地， / Order nailed: **Get the server-side completion receipt first** (op_tag 0x1D master key signature; failure is thrown up, never unclear local,
/// 保证「服务端没删就别动本地」的一致性），**成功后再清本地**（资料缓存 / 会话缓存 / / Ensure the consistency of "don't move the local without deleting the server", **clear the local after success** (data cache / session cache /
/// 本人广场副本与检查点 / SDK所属MLS身份与私信历史）。 / My square copy and checkpoint / SDK belongs to MLS identity and private message history).
/// 钱包与链上身份不受影响。 / Wallet and on-chain identity are not affected.
class SquareAccountLocalCleanupException implements Exception {
  const SquareAccountLocalCleanupException(this.failures);

  final List<String> failures;

  @override
  String toString() => '服务端已注销，但本机清理未完成：${failures.join('；')}';
}

class SquareAccountDeletionService {
  SquareAccountDeletionService({
    required Future<void> Function({
      required String userId,
      required String accountId,
    })
    clearChatHistory,
    SquareApiClient? apiClient,
    CitizenProfileCache? profileCache,
    CitizenProfileMediaCache? profileMediaCache,
    required Future<int> Function(String cidNumber) clearPublishedPosts,
  }) : _api = apiClient ?? SquareApiClient(),
       _profileCache = profileCache ?? const CitizenProfileCache(),
       _profileMediaCache = profileMediaCache ?? CitizenProfileMediaCache(),
       _clearChatHistory = clearChatHistory,
       _clearPublishedPosts = clearPublishedPosts;

  final SquareApiClient _api;
  final CitizenProfileCache _profileCache;
  final CitizenProfileMediaCache _profileMediaCache;
  final Future<void> Function({
    required String userId,
    required String accountId,
  })
  _clearChatHistory;
  final Future<int> Function(String cidNumber) _clearPublishedPosts;

  /// [signAction] 对 signing_message(0x1D) 摘要用 sr25519 主钥签名（弹生物识别）。 / [signAction] Use the sr25519 main key to sign the signing_message(0x1D) summary (pop biometric identification).
  Future<void> deleteAccount({
    required IdentityBinding binding,
    Future<void> Function()? requireCurrent,
    required SquareActionSigner signAction,
  }) async {
    // 1. 服务端完成确认（失败或pending上抛 → 本地一律不动，UI/数据保持一致）。 / 1. The server is completed and confirmed (failure or pending throw → the local does not move at all, and the UI/data is consistent).
    await _api.deleteAccount(
      binding: binding,
      signAction: signAction,
      requireCurrent: requireCurrent,
    );
    final cidNumber = binding.cidNumber;
    final accountId = binding.accountId;
    // 2. 服务端确认后逐项清本地。单项失败不能阻断后续项，否则会制造更多残留。 / 2. After the server confirms, clear the local one by one. Failure of a single item cannot block the subsequent item, otherwise it will produce more residue.
    final failures = <String>[];
    Future<void> attempt(String label, Future<void> Function() action) async {
      try {
        await action();
      } on Object catch (error) {
        failures.add('$label：$error');
      }
    }

    await attempt('广场本人副本', () async {
      await _clearPublishedPosts(cidNumber);
    });
    // 资料缓存的唯一键是 cid_number；account_id 只清理账户级会话与 Chat 数据。 / The unique key of data cache is cid_number; account_id only cleans up account-level sessions and Chat data.
    await attempt('资料缓存', () => _profileCache.clear(cidNumber));
    await attempt('资料图片缓存', () => _profileMediaCache.clearCid(cidNumber));
    await attempt('会话缓存', () async => _api.clearSession(accountId));
    await attempt(
      '私信历史',
      () => _clearChatHistory(userId: cidNumber, accountId: accountId),
    );

    if (failures.isNotEmpty) {
      throw SquareAccountLocalCleanupException(
        List<String>.unmodifiable(failures),
      );
    }
  }
}

class SquareAccountDeletionPendingException extends SquareApiException {
  const SquareAccountDeletionPendingException()
    : super(
        '注销已受理，云端仍在清理；稍后再次确认可查询进度',
        statusCode: 202,
        errorCode: 'account_deletion_pending',
      );
}

typedef SquareActionSigner = Future<String> Function(Uint8List actionMessage);

mixin _DeletionApi on _SessionApi {
  /// 钱包注销意图与只读恢复意图分域；只有真实complete回执才能清本地。 / The wallet cancellation intention is divided from the read-only recovery intention; only the real complete receipt can clear the local area.
  Future<void> deleteAccount({
    required IdentityBinding binding,
    required SquareActionSigner signAction,
    Future<void> Function()? requireCurrent,
  }) async {
    binding.validate();
    if (!RegExp(
      r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$',
    ).hasMatch(binding.cidNumber)) {
      throw const SquareApiException('注销身份绑定无效');
    }
    final generation = _sessionGenerations[binding.accountId] ?? 0;
    Future<void> check() async {
      await requireCurrent?.call();
      final current = _SessionApi._finalizedSessionBinding;
      if ((_sessionGenerations[binding.accountId] ?? 0) != generation ||
          (current != null &&
              (current.cidNumber != binding.cidNumber ||
                  current.accountId != binding.accountId ||
                  current.bindRev != binding.bindRev))) {
        throw const SquareApiException('当前身份已变化，请重新打开本人主页');
      }
    }

    await check();
    final cached = _sessions[binding.accountId];
    final session = cached != null && cached.isUsable ? cached : null;
    final user = binding.userIdentity ?? session?.userIdentity;
    final receiptStore = SystemProtectedRecordStore.registration;
    final receiptKey = user == null
        ? null
        : jsonEncode([
            'account_deletion',
            user.cidNumber,
            user.chainId,
            user.genesisHash,
          ]);
    final accepted = receiptKey == null
        ? null
        : await receiptStore.read(receiptKey);
    if (accepted != null && user != null && receiptKey != null) {
      await check();
      final result = await postProtectedJson('/user/deletion/status', {
        'user': {
          'cid_number': user.cidNumber,
          'chain_id': user.chainId,
          'genesis_hash': user.genesisHash,
        },
        'deletion_id': accepted,
      });
      await check();
      if (result['is_ok'] != true ||
          result['deletion_id'] != accepted ||
          ServiceUserIdentity.fromJson(result['user']) != user) {
        throw const SquareApiException('注销回执与当前身份不一致');
      }
      if (result['state'] == 'pending') {
        throw const SquareAccountDeletionPendingException();
      }
      if (result['state'] != 'complete') {
        throw const SquareApiException('注销回执与当前身份不一致');
      }
      await receiptStore.compareAndSet(
        receiptKey,
        expected: accepted,
        next: null,
      );
      return;
    }
    if (session != null &&
        (session.cidNumber != binding.cidNumber ||
            session.bindRev != binding.bindRev)) {
      throw const SquareApiException('注销会话与当前绑定不一致');
    }
    var purpose = session == null ? 'status' : 'delete';
    Map<String, dynamic> challenge;
    if (session != null) {
      try {
        challenge = await postProtectedJson(
          '/user/deletion/challenges',
          {},
          session: session,
        );
      } on SquareApiException catch (error) {
        if (error.statusCode != 401) rethrow;
        purpose = 'status';
        challenge = await postProtectedJson(
          '/user/deletion/status/challenges',
          {'cid_number': binding.cidNumber, 'account_id': binding.accountId},
        );
      }
    } else {
      challenge = await postProtectedJson('/user/deletion/status/challenges', {
        'cid_number': binding.cidNumber,
        'account_id': binding.accountId,
      });
    }
    await check();
    final payload = _accountDeletionPayload(challenge, binding, purpose);
    final message = await CitizenSdk.encodePayload(
      CitizenSigningPayload.message(
        opTag: kOpSignSquareAction,
        scalePayload: payload,
      ),
    );
    await check();
    final signature = await signAction(message);
    await check();
    _accountDeletionPayload(challenge, binding, purpose);
    final receipt = await postProtectedJson(
      purpose == 'delete' ? '/user/deletion' : '/user/deletion/status',
      {'nonce_id': challenge['nonce_id'], 'signature': signature},
      session: purpose == 'delete' ? session : null,
    );
    await check();
    const fields = {
      'is_ok',
      'cid_number',
      'account_id',
      'bind_rev',
      'deletion_id',
      'state',
    };
    final state = receipt['state'];
    final id = receipt['deletion_id'];
    if (receipt.length != fields.length ||
        !receipt.keys.every(fields.contains) ||
        receipt['is_ok'] != true ||
        receipt['cid_number'] != binding.cidNumber ||
        receipt['account_id'] != binding.accountId ||
        receipt['bind_rev'] != binding.bindRev ||
        !const {'absent', 'pending', 'complete'}.contains(state) ||
        (state == 'absent'
            ? id != null
            : id is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(id))) {
      throw const SquareApiException('注销回执与当前身份不一致');
    }
    if (state == 'absent') {
      throw const SquareApiException('没有待恢复的注销任务，请先完成登录再注销');
    }
    if (state == 'pending') {
      if (receiptKey != null &&
          id is String &&
          !await receiptStore.compareAndSet(
            receiptKey,
            expected: null,
            next: id,
          ) &&
          await receiptStore.read(receiptKey) != id) {
        throw const SquareApiException('注销回执保存失败');
      }
      clearSession(binding.accountId);
      throw const SquareAccountDeletionPendingException();
    }
  }

  Uint8List _accountDeletionPayload(
    Map<String, dynamic> challenge,
    IdentityBinding binding,
    String purpose,
  ) {
    const fields = {
      'is_ok',
      'token_purpose',
      'nonce_id',
      'cid_number',
      'account_id',
      'bind_rev',
      'chain_scope',
      'service_origin',
      'expires_at',
      'sign_hex',
    };
    final id = challenge['nonce_id'];
    final expiry = challenge['expires_at'];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (challenge.length != fields.length ||
        !challenge.keys.every(fields.contains) ||
        challenge['is_ok'] != true ||
        challenge['token_purpose'] != purpose ||
        challenge['cid_number'] != binding.cidNumber ||
        challenge['account_id'] != binding.accountId ||
        challenge['bind_rev'] != binding.bindRev ||
        challenge['chain_scope'] != binding.genesisHash ||
        challenge['service_origin'] != baseUri.origin ||
        id is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
        expiry is! int ||
        expiry <= now ||
        expiry > now + 300000 ||
        expiry > 9007199254740991) {
      throw const SquareApiException('注销挑战与当前身份不一致或已过期');
    }
    final bytes = BytesBuilder(copy: false);
    void string(String value) {
      final raw = utf8.encode(value);
      if (raw.length >= 16384) throw const SquareApiException('注销签名范围无效');
      bytes.add(CitizenScale.compact(raw.length));
      bytes.add(raw);
    }

    void u64(int value) {
      bytes.add(CitizenScale.unsigned(BigInt.from(value), 8));
    }

    string('citizenserve.account_deletion');
    string(baseUri.origin);
    bytes.add(hexToBytes(binding.genesisHash));
    string(binding.cidNumber);
    bytes.add(citizenAccountIdBytes(binding.accountId));
    u64(binding.bindRev);
    bytes.addByte(purpose == 'delete' ? 0 : 1);
    bytes.add(hexToBytes(id));
    u64(expiry);
    final payload = bytes.takeBytes();
    if (challenge['sign_hex'] != '0x${bytesToHex(payload)}') {
      throw const SquareApiException('注销签名内容与本地合同不一致');
    }
    return payload;
  }
}
