part of 'user.dart';

// 管理联系人、私有备注、排序、扫码添加及同步。 / Manage contacts, private notes, sort, scan code to add and synchronize.

// 按完整用户身份管理联系人、私人备注和增量备份。

String _contactKey(String cid, String chain, String genesis) =>
    '$chain/$genesis/$cid';

String _userKey(ServiceUserIdentity id) =>
    _contactKey(id.cidNumber, id.chainId, id.genesisHash);

Map<String, String> _identityJson(ServiceUserIdentity user) => {
  'cid_number': user.cidNumber,
  'chain_id': user.chainId,
  'genesis_hash': user.genesisHash,
};

String _rowKey(store.Contact row) =>
    _contactKey(row.cidNumber, row.chainId!, row.genesisHash!);

/// 登记链限定的联系人及私人备注。
class UserContact {
  const UserContact({
    required this.cidNumber,
    required this.contactRemark,
    required this.changeVersion,
    required this.chainId,
    required this.genesisHash,
    this.deleted = false,
    this.displayName,
    this.profileAt,
  });

  final String cidNumber;
  final String chainId;
  final String genesisHash;
  final String contactRemark;
  final int changeVersion;
  final bool deleted;
  final String? displayName;
  final int? profileAt;

  ServiceUserIdentity get userIdentity => ServiceUserIdentity(
    cidNumber: cidNumber,
    chainId: chainId,
    genesisHash: genesisHash,
  );
  String get key => _contactKey(cidNumber, chainId, genesisHash);

  factory UserContact.fromCloudJson(Map<String, dynamic> value) {
    if (value.length != 6 ||
        !value.containsKey('chain_id') ||
        !value.containsKey('genesis_hash') ||
        value['cid_number'] is! String ||
        value['contact_remark'] is! String ||
        value['change_version'] is! int ||
        (value['change_version'] as int) <= 0 ||
        (value['change_version'] as int) >= 9007199254740991 ||
        value['deleted'] is! bool ||
        value['deleted'] == true && value['contact_remark'] != '') {
      throw const FormatException('云端联系人字段无效');
    }
    final chain = value['chain_id'];
    final hash = value['genesis_hash'];
    if (!UserContactService.validOrigin(chain, hash)) {
      throw const FormatException('云端联系人来源无效');
    }
    return UserContact(
      cidNumber: UserContactService.requireCidNumber(
        value['cid_number'] as String,
      ),
      chainId: chain as String,
      genesisHash: hash as String,
      contactRemark: validateContactRemark(value['contact_remark'] as String),
      changeVersion: value['change_version'] as int,
      deleted: value['deleted'] as bool,
    );
  }
}

class ContactImportResult {
  const ContactImportResult({required this.contact, required this.created});
  final UserContact contact;
  final bool created;
}

enum ContactSyncPhase { idle, syncing, synced, pending, offline, failed }

class ContactSyncState {
  const ContactSyncState({
    required this.phase,
    this.message,
    this.errorCode,
    this.statusCode,
    this.stage,
    this.retryByPull = false,
  });
  final ContactSyncPhase phase;
  final String? message, errorCode;
  final int? statusCode;
  final SquareApiStage? stage;
  final bool retryByPull;
  String get label => switch (phase) {
    ContactSyncPhase.syncing => '正在同步',
    ContactSyncPhase.synced => '云端已同步',
    ContactSyncPhase.pending => '待同步',
    ContactSyncPhase.offline => '离线，显示本地通讯录',
    ContactSyncPhase.failed =>
      message?.isNotEmpty == true ? message! : '同步失败，点击重试',
    ContactSyncPhase.idle => '本地通讯录',
  };
}

/// 列表只读本机；自动备份只发送待同步条目，全量读取仅由 sync 发起。 / List from local storage only. Automatic backups send only pending synchronization entries; only sync initiates a full read.
class UserContactService {
  UserContactService({
    required AccountSecurityService accountSecurity,
    required CurrentUserContext currentUserContext,
    required SquareSessionProvider sessionProvider,
    SquareApiClient? apiClient,
    bool autoSync = true,
  }) : _security = accountSecurity,
       _current = currentUserContext,
       _sessions = sessionProvider,
       _api = apiClient ?? SquareApiClient(),
       _autoSync = autoSync;
  final AccountSecurityService _security;
  final CurrentUserContext _current;
  final SquareSessionProvider _sessions;
  final SquareApiClient _api;
  final bool _autoSync;
  bool _disposed = false;
  final _retryTimers = <String, Timer>{};
  bool _deleting = false;
  static const deleteAction = CitizenQrActions.contactsDelete;
  static const deleteScope = 'citizenapp.contacts.delete.v2';
  void setForeground(bool foreground) {
    _foreground = foreground;
  }

  bool _foreground = true;
  void invalidate() {
    // 保留完整属主身份的等待窗口，身份广播不能绕过限流。
    _state(ContactSyncPhase.idle, resetPull: true);
  }

  void dispose() {
    _disposed = true;
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    syncState.dispose();
  }

  bool _canSend(_Owner owner) =>
      !_disposed &&
      _foreground &&
      !(_retryTimers[owner.key]?.isActive ?? false);
  static const _conflict = SquareApiException(
    '同步失败，点击重试',
    errorCode: 'contact_version_conflict',
  );
  static const _terminalDelete = {
    'contact_delete_signature_invalid',
    'contact_delete_session_revoked',
    'contact_delete_batch_conflict',
    'invalid_contact_delete',
    'invalid_contact_delete_subset',
  };
  static bool _authorizedDelete(store.Contact row) =>
      row.pendingAction == 'delete' && row.deleteBatch.isNotEmpty;

  final syncState = ValueNotifier<ContactSyncState>(
    const ContactSyncState(phase: ContactSyncPhase.idle),
  );
  static final _tails = <(AccountSecurityService, String), Future<void>>{};
  Future<void>? _backupFlight;
  _Owner? _backupOwner;
  Future<List<UserContact>>? _syncFlight;
  _Owner? _syncOwner;

  Future<T> _serial<T>(_Owner owner, Future<T> Function() work) async {
    final key = (_security, owner.key);
    final previous = _tails[key] ?? Future<void>.value();
    final task = previous.then((_) async {
      await _assertOwner(owner);
      return work();
    });
    final tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _tails[key] = tail;
    try {
      return await task;
    } finally {
      if (identical(_tails[key], tail)) _tails.remove(key);
    }
  }

  Future<_Owner> _owner() async {
    final revision = _security.revision.value;
    final identity = await _current.resolve();
    if (revision != _security.revision.value) {
      throw const AccountSecurityException('通讯录账户修订已变化');
    }
    if (identity == null || !identity.isRegistered) {
      throw SquareApiException(
        identity?.isUnregistered == true
            ? '当前账户尚未注册CID'
            : '身份信息暂不可用，请在身份页刷新后重试',
        errorCode: identity?.isUnregistered == true
            ? 'identity_unregistered'
            : 'identity_local_missing',
        stage: SquareApiStage.identity,
      );
    }
    final user = identity.binding?.userIdentity;
    if (user == null || !user.isValid) {
      throw const SquareApiException(
        '当前公民服务端用户信息暂不可用',
        errorCode: 'identity_local_missing',
        stage: SquareApiStage.identity,
      );
    }
    return _Owner(user, _requireOwnerAccountId(identity.accountId), revision);
  }

  Future<void> _assertOwner(_Owner owner) async {
    if (_disposed) throw StateError('通讯录已关闭');
    final current = await _current.resolve();
    if (_security.revision.value != owner.accountRevision ||
        current?.binding?.userIdentity != owner.identity ||
        current?.accountId != owner.accountId) {
      throw const AccountSecurityException('通讯录当前身份已变化');
    }
  }

  Future<T> _write<T>(_Owner owner, Future<T> Function(Isar) action) async {
    await _assertOwner(owner);
    final result = await store.UserIsar.instance.writeTxn((db) async {
      if (_security.revision.value != owner.accountRevision) {
        throw const AccountSecurityException('通讯录当前身份已变化');
      }
      final value = await action(db);
      if (_security.revision.value != owner.accountRevision) {
        throw const AccountSecurityException('通讯录当前身份已变化');
      }
      return value;
    });
    await _assertOwner(owner);
    return result;
  }

  Future<SquareSession> _session(_Owner owner) async {
    await _assertOwner(owner);
    final value = await _sessions.ensureContactSession();
    await _assertOwner(owner);
    if (value == null ||
        value.userIdentity != owner.identity ||
        value.accountId != owner.accountId ||
        !value.isUsable) {
      throw const SquareApiException('通讯录会话不可用');
    }
    return value;
  }

  Future<List<store.Contact>> _rows(_Owner owner) async {
    await _assertOwner(owner);
    final rows = await store.UserIsar.instance.read(
      (db) => db
          .collection<store.Contact>()
          .where()
          .ownerIdentityEqualTo(owner.key)
          .findAll(),
    );
    await _assertOwner(owner);
    return rows;
  }

  Future<List<store.Contact>> _pending(_Owner owner) async {
    await _assertOwner(owner);
    final rows = await store.UserIsar.instance.read(
      (db) => db
          .collection<store.Contact>()
          .where()
          .ownerIdentityEqualTo(owner.key)
          .filter()
          .group(
            (q) => q
                .pendingActionEqualTo('put')
                .or()
                .pendingActionEqualTo('delete'),
          )
          .findAll(),
    );
    await _assertOwner(owner);
    return rows;
  }

  Future<store.Contact?> _findRow(Isar db, _Owner owner, String key) async {
    final rows = await db
        .collection<store.Contact>()
        .where()
        .ownerIdentityEqualTo(owner.key)
        .findAll();
    return rows.where((row) => _rowKey(row) == key).firstOrNull;
  }

  UserContact _view(store.Contact row) => UserContact(
    cidNumber: row.cidNumber,
    chainId: row.chainId!,
    genesisHash: row.genesisHash!,
    contactRemark: row.contactRemark,
    changeVersion: row.changeVersion,
    deleted: row.deleted,
    displayName: row.displayName,
    profileAt: row.profileAt,
  );
  Future<List<UserContact>> _contacts(_Owner owner) async {
    final result = (await _rows(
      owner,
    )).where((r) => !_authorizedDelete(r) && !r.deleted).map(_view).toList();
    result.sort(
      (a, b) => compareContactKeys(
        a.contactRemark,
        a.cidNumber,
        b.contactRemark,
        b.cidNumber,
      ),
    );
    return result;
  }

  void _state(
    ContactSyncPhase phase, {
    Object? error,
    bool retryByPull = false,
    bool resetPull = false,
  }) {
    if (_disposed) return;
    final previous = syncState.value;
    final keepPull = !resetPull && previous.retryByPull;
    final pull = retryByPull || keepPull;
    final failure = error == null
        ? null
        : SquareSessionResolution.fromError(error);
    syncState.value = ContactSyncState(
      phase: phase == ContactSyncPhase.synced && pull
          ? ContactSyncPhase.failed
          : phase,
      message: failure?.message ?? (keepPull ? previous.message : null),
      errorCode: failure?.errorCode ?? (keepPull ? previous.errorCode : null),
      statusCode:
          failure?.statusCode ?? (keepPull ? previous.statusCode : null),
      stage: failure?.stage ?? (keepPull ? previous.stage : null),
      retryByPull: pull,
    );
  }

  Future<List<UserContact>> getContacts() async => _contacts(await _owner());

  /// 公共名片只更新当前属主下已存在的同一完整联系人。
  Future<UserContact?> saveContactCard(
    UserContact contact,
    CitizenProfile profile, {
    required IdentityBinding binding,
    required bool Function() isCurrent,
  }) async {
    if (profile.userIdentity != contact.userIdentity || profile.profileAt < 0) {
      return null;
    }
    final owner = await _owner();
    if (!isCurrent() ||
        owner.identity != binding.userIdentity ||
        owner.accountId != binding.accountId) {
      return null;
    }
    return _write(owner, (db) async {
      final row = await _findRow(db, owner, contact.key);
      if (row == null || row.deleted || _authorizedDelete(row) || !isCurrent()) {
        return null;
      }
      final before = row.profileAt;
      if (before == null || profile.profileAt > before) {
        row.displayName = profile.displayName;
        row.profileAt = profile.profileAt;
        await db.collection<store.Contact>().put(row);
      }
      return _view(row);
    });
  }
  Future<ContactSyncState> readSyncState() async {
    final rows = await _rows(await _owner());
    if (syncState.value.retryByPull ||
        syncState.value.errorCode == 'contact_version_conflict' ||
        _terminalDelete.contains(syncState.value.errorCode)) {
      return syncState.value;
    }
    if (rows.any((r) => r.pendingAction.isNotEmpty)) {
      if ([
        ContactSyncPhase.syncing,
        ContactSyncPhase.offline,
        ContactSyncPhase.failed,
      ].contains(syncState.value.phase)) {
        return syncState.value;
      }
      return const ContactSyncState(phase: ContactSyncPhase.pending);
    }
    return ContactSyncState(
      phase: rows.isEmpty && syncState.value.phase == ContactSyncPhase.idle
          ? ContactSyncPhase.idle
          : ContactSyncPhase.synced,
    );
  }

  Future<void> _failed(
    _Owner owner,
    Object error, {
    bool retryByPull = false,
  }) async {
    await _assertOwner(owner);
    final failure = SquareSessionResolution.fromError(error);
    _state(
      failure.status == SquareSessionStatus.networkUnavailable
          ? ContactSyncPhase.offline
          : ContactSyncPhase.failed,
      error: error,
      retryByPull: retryByPull,
    );
    final transient =
        failure.status == SquareSessionStatus.networkUnavailable ||
        error is SquareApiException &&
            [408, 429, 500, 502, 503, 504].contains(error.statusCode);
    if (!transient || (_retryTimers[owner.key]?.isActive ?? false)) {
      return;
    }
    final wait = error is SquareApiException
        ? error.retryAfter ?? Duration.zero
        : Duration.zero;
    if (wait <= Duration.zero) return;
    late final Timer timer;
    timer = Timer(wait, () {
      if (identical(_retryTimers[owner.key], timer)) {
        _retryTimers.remove(owner.key);
      }
    });
    _retryTimers[owner.key] = timer;
  }

  static void _cloud(store.Contact row, UserContact contact) {
    row.changeVersion = contact.changeVersion;
    row.chainId = contact.chainId;
    row.genesisHash = contact.genesisHash;
    row.contactRemark = contact.contactRemark;
    row.deleted = contact.deleted;
    if (row.deleted) {
      row.displayName = null;
      row.profileAt = null;
    }
    row.pendingAction = '';
    row.deleteBatch = '';
  }

  /// 成功回执可接续新编辑；冲突只采用高版本，不能借回执重发旧草稿。 / Successful receipts can be edited by new edits; conflicts only use high versions, and old drafts cannot be resent by borrowing receipts.
  static void _receipt(
    store.Contact row,
    UserContact contact, {
    required bool conflict,
    required int expected,
    required bool unchanged,
  }) {
    if (row.changeVersion > contact.changeVersion ||
        row.changeVersion == contact.changeVersion &&
            row.changeVersion > expected) {
      return;
    }
    if (conflict) {
      if (contact.changeVersion > row.changeVersion ||
          unchanged && contact.changeVersion == row.changeVersion) {
        _cloud(row, contact);
      }
      return;
    }
    row.changeVersion = contact.changeVersion;
    if (unchanged) _cloud(row, contact);
  }

  Future<void> _declineBatch(_Owner owner, store.ContactDeleteBatch batch) =>
      _write(owner, (db) async {
        final rows = await db
            .collection<store.Contact>()
            .where()
            .ownerIdentityEqualTo(owner.key)
            .filter()
            .deleteBatchEqualTo(batch.batchId)
            .findAll();
        for (final row in rows) {
          row.deleteBatch = '';
          if (row.pendingAction == 'delete') {
            row.pendingAction = '';
            row.deleted = false;
          }
          await db.collection<store.Contact>().put(row);
        }
        await db.collection<store.ContactDeleteBatch>().delete(batch.id);
      });
  Future<SquareApiException?> _flush(_Owner owner) async {
    SquareApiException? failure;
    var rows = await _pending(owner);
    if (rows.isEmpty) return null;
    final session = await _session(owner);
    final batches = await store.UserIsar.instance.read(
      (db) => db
          .collection<store.ContactDeleteBatch>()
          .where()
          .ownerIdentityEqualTo(owner.key)
          .findAll(),
    );
    for (final batch in batches) {
      final signed = (jsonDecode(batch.signedData) as Map)
          .cast<String, dynamic>();
      final expected = <String, int>{
        for (final raw in (signed['intent'] as Map)['contacts'] as List)
          _userKey(ServiceUserIdentity.fromJson((raw as Map)['user'])!):
              raw['change_version'] as int,
      };
      final selected =
          (await _pending(owner))
              .where((r) => r.deleteBatch == batch.batchId)
              .map(_rowKey)
              .toList()
            ..sort();
      if (selected.isEmpty) {
        await _write(
          owner,
          (db) => db.collection<store.ContactDeleteBatch>().delete(batch.id),
        );
        continue;
      }
      if (selected.any((cid) => !expected.containsKey(cid))) {
        throw const FormatException('联系人删除回执不匹配');
      }
      _state(ContactSyncPhase.syncing);
      Map<String, dynamic> reply;
      try {
        reply = await _api.deleteUserContacts(
          session: session,
          signed: signed,
          remainingContacts: selected,
        );
      } on SquareApiException catch (error) {
        if (!_terminalDelete.contains(error.errorCode)) rethrow;
        await _declineBatch(owner, batch);
        failure ??= error;
        continue;
      }
      await _assertOwner(owner);
      if (reply['is_ok'] != true || reply['results'] is! List) {
        throw const FormatException('联系人删除回执无效');
      }
      final remaining = reply['remaining_contacts'] ?? <String>[];
      if (remaining is! List || remaining.any((cid) => cid is! String)) {
        throw const FormatException('联系人删除回执无效');
      }
      final left = remaining.cast<String>().toSet();
      if (left.length != remaining.length ||
          left.any((cid) => !selected.contains(cid))) {
        throw const FormatException('联系人删除回执不匹配');
      }
      final results = <String, (UserContact, bool)>{};
      for (final raw in reply['results'] as List) {
        if (raw is! Map || raw['conflict'] is! bool || raw['contact'] is! Map) {
          throw const FormatException('联系人删除回执无效');
        }
        final contact = UserContact.fromCloudJson(
          (raw['contact'] as Map).cast<String, dynamic>(),
        );
        if (!selected.contains(contact.key) ||
            left.contains(contact.key) ||
            results.containsKey(contact.key) ||
            contact.changeVersion <= expected[contact.key]! ||
            raw['conflict'] == false && !contact.deleted) {
          throw const FormatException('联系人删除回执不匹配');
        }
        results[contact.key] = (contact, raw['conflict'] as bool);
        if (raw['conflict'] == true) failure ??= _conflict;
      }
      if (results.length + left.length != selected.length) {
        throw const FormatException('联系人删除回执不完整');
      }
      SquareApiException? partial;
      if (left.isNotEmpty) {
        if (reply['status_code'] is! int || reply['error_code'] is! String) {
          throw const FormatException('联系人删除回执无效');
        }
        partial = SquareApiException(
          '同步失败，点击重试',
          statusCode: reply['status_code'] as int,
          errorCode: reply['error_code'] as String,
        );
      }
      await _write(owner, (db) async {
        final collection = db.collection<store.Contact>();
        for (final entry in results.entries) {
          final row = await _findRow(db, owner, entry.key);
          if (row == null || row.deleteBatch != batch.batchId) continue;
          _receipt(
            row,
            entry.value.$1,
            conflict: entry.value.$2,
            expected: expected[entry.key]!,
            unchanged: row.pendingAction == 'delete',
          );
          row.deleteBatch = '';
          if (row.pendingAction == 'delete') row.pendingAction = '';
          await collection.put(row);
        }
        if (left.isEmpty) {
          await db.collection<store.ContactDeleteBatch>().delete(batch.id);
        }
      });
      if (partial != null) {
        if (!_terminalDelete.contains(partial.errorCode)) throw partial;
        await _declineBatch(owner, batch);
        failure ??= partial;
      }
    }
    rows = await _pending(owner);
    for (final sent in rows.where(
      (r) => r.pendingAction == 'put' && r.deleteBatch.isEmpty,
    )) {
      _state(ContactSyncPhase.syncing);
      final reply = await _api.saveUserContact(
        session: session,
        cidNumber: sent.cidNumber,
        chainId: sent.chainId!,
        genesisHash: sent.genesisHash!,
        contactRemark: sent.contactRemark,
        changeVersion: sent.changeVersion,
      );
      await _assertOwner(owner);
      if (reply['is_ok'] != true ||
          reply['conflict'] is! bool ||
          reply['contact'] is! Map) {
        throw const FormatException('联系人写入回执无效');
      }
      final conflict = reply['conflict'] as bool;
      final confirmed = UserContact.fromCloudJson(
        (reply['contact'] as Map).cast<String, dynamic>(),
      );
      if (confirmed.key != _rowKey(sent) ||
          confirmed.changeVersion < sent.changeVersion ||
          !conflict &&
              (confirmed.changeVersion == sent.changeVersion ||
                  confirmed.deleted ||
                  confirmed.contactRemark != sent.contactRemark ||
                  sent.chainId != null &&
                      (confirmed.chainId != sent.chainId ||
                          confirmed.genesisHash != sent.genesisHash))) {
        throw const FormatException('联系人写入回执不匹配');
      }
      if (conflict) failure ??= _conflict;
      await _write(owner, (db) async {
        final collection = db.collection<store.Contact>();
        final saved = await _findRow(db, owner, _rowKey(sent));
        if (saved == null || saved.rowId != sent.rowId) return;
        _receipt(
          saved,
          confirmed,
          conflict: conflict,
          expected: sent.changeVersion,
          unchanged:
              saved.pendingAction == sent.pendingAction &&
              saved.contactRemark == sent.contactRemark &&
              saved.chainId == sent.chainId &&
              saved.genesisHash == sent.genesisHash &&
              saved.deleted == sent.deleted,
        );
        await collection.put(saved);
      });
    }
    if ((await _pending(
      owner,
    )).any((r) => r.pendingAction == 'put' && r.deleteBatch.isEmpty)) {
      final more = await _flush(owner);
      failure ??= more;
    }
    _retryTimers.remove(owner.key)?.cancel();
    return failure;
  }

  Future<void> _finish(
    _Owner owner,
    SquareApiException? failure, {
    bool restored = false,
  }) async {
    final rows = await _rows(owner);
    _state(
      failure != null
          ? ContactSyncPhase.failed
          : rows.any((r) => r.pendingAction.isNotEmpty)
          ? ContactSyncPhase.pending
          : rows.isEmpty && syncState.value.phase == ContactSyncPhase.idle
          ? ContactSyncPhase.idle
          : ContactSyncPhase.synced,
      error: failure,
      resetPull: restored,
    );
  }

  Future<void> flushPending() async {
    try {
      final owner = await _owner();
      if (!_canSend(owner)) return;
      if (_backupFlight != null && _backupOwner == owner) {
        return await _backupFlight!;
      }
      late final Future<void> task;
      task =
          _serial(owner, () async {
            if (!_canSend(owner)) return;
            try {
              await _finish(owner, await _flush(owner));
            } on Object catch (error) {
              await _failed(owner, error);
            }
          }).whenComplete(() {
            if (identical(_backupFlight, task)) {
              _backupFlight = null;
              _backupOwner = null;
            }
          });
      _backupOwner = owner;
      _backupFlight = task;
      await task;
    } on Object {
      // 身份尚未就绪或已切换时保留原属主待发条目。 / Keep the original main pending entries when the identity is not ready or has been switched.
    }
  }

  Future<void> _afterMutation(_Owner owner) async {
    _state(ContactSyncPhase.pending);
    if (!_autoSync) return;
    unawaited(
      () async {
        await _assertOwner(owner);
        await flushPending();
      }().catchError((Object _) {
        // 已切换身份的待发操作留在原 CID，不接收迟到结果。 / The pending operation that has been switched will remain in the original CID and will not receive the late result.
      }),
    );
  }

  Future<ContactImportResult> addContact({
    required String cidNumber,
    required String chainId,
    required String genesisHash,
    String contactRemark = '',
  }) async {
    if (!validOrigin(chainId, genesisHash)) {
      throw const FormatException('用户码来源无效');
    }
    final owner = await _owner();
    final cid = requireCidNumber(cidNumber);
    final remark = normalizeContactRemark(contactRemark);
    final target = ServiceUserIdentity(
      cidNumber: cid,
      chainId: chainId,
      genesisHash: genesisHash,
    );
    if (target == owner.identity) {
      throw const FormatException('不能把自己加入通讯录');
    }
    final key = _userKey(target);
    final result = await _write(owner, (db) async {
      final rows = db.collection<store.Contact>();
      final prior = await _findRow(db, owner, key);
      if (prior != null && !_authorizedDelete(prior) && !prior.deleted) {
        return ContactImportResult(contact: _view(prior), created: false);
      }
      final row =
          prior ??
          (store.Contact()
            ..ownerCidNumber = owner.cidNumber
            ..ownerIdentity = owner.key
            ..cidNumber = cid
            ..chainId = chainId
            ..genesisHash = genesisHash);
      row.contactRemark = remark;
      row.pendingAction = 'put';
      row.deleted = false;
      await rows.put(row);
      return ContactImportResult(contact: _view(row), created: true);
    });
    if (result.created) await _afterMutation(owner);
    return result;
  }

  Future<List<UserContact>> renameContact(
    String contactKey,
    String contactRemark,
  ) async {
    final owner = await _owner(),
        remark = normalizeContactRemark(contactRemark);
    var changed = false;
    await _write(owner, (db) async {
      final rows = db.collection<store.Contact>();
      final row = await _findRow(db, owner, contactKey);
      if (row == null || _authorizedDelete(row) || row.deleted) {
        throw StateError('未找到联系人');
      }
      if (row.contactRemark == remark) {
        return;
      }
      changed = true;
      row.contactRemark = remark;
      row.pendingAction = 'put';
      await rows.put(row);
    });
    if (changed) await _afterMutation(owner);
    return _contacts(owner);
  }

  Future<List<UserContact>> deleteContact(
    String contactKey, {
    required Future<Uint8List> Function(String, Uint8List) signer,
  }) => deleteContacts([contactKey], signer: signer);

  Future<List<UserContact>> deleteContacts(
    List<String> contactKeys, {
    required Future<Uint8List> Function(String, Uint8List) signer,
  }) async {
    if (_deleting) throw StateError('正在确认删除');
    _deleting = true;
    try {
      final owner = await _owner();
      await _tails[(_security, owner.key)];
      await _assertOwner(owner);
      final ids = contactKeys.toSet().toList()..sort();
      if (ids.length > 128 || ids.contains(owner.key)) {
        throw const FormatException('删除名单无效');
      }
      final existing = {for (final r in await _rows(owner)) _rowKey(r): r};
      final targets = [
        for (final cid in ids)
          if (existing[cid] != null &&
              !existing[cid]!.deleted &&
              !_authorizedDelete(existing[cid]!))
            existing[cid]!,
      ];
      if (targets.isEmpty) return await _contacts(owner);
      final session = await _session(owner);
      final random = Random.secure();
      final batchId = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final intent = <String, dynamic>{
        'scope': deleteScope,
        'owner': _identityJson(owner.identity),
        'account_id': owner.accountId,
        'session_hash': sha256
            .convert(utf8.encode(session.sessionToken))
            .toString(),
        'batch_id': batchId,
        'contacts': [
          for (final row in targets)
            {
              'user': {
                'cid_number': row.cidNumber,
                'chain_id': row.chainId,
                'genesis_hash': row.genesisHash,
              },
              'change_version': row.changeVersion,
            },
        ],
      };
      final payload = Uint8List.fromList(utf8.encode(jsonEncode(intent)));
      final signature = await signer(owner.accountId, payload);
      if (!await CitizenSdk.verify(
        accountId: owner.accountId,
        signature: signature,
        payload: payload,
      )) {
        throw const AccountSecurityException('联系人删除签名无效');
      }
      await _assertOwner(owner);
      await _write(owner, (db) async {
        final collection = db.collection<store.Contact>();
        for (final sent in targets) {
          final current = await _findRow(db, owner, _rowKey(sent));
          if (current == null ||
              current.rowId != sent.rowId ||
              current.changeVersion != sent.changeVersion ||
              current.pendingAction != sent.pendingAction ||
              current.contactRemark != sent.contactRemark) {
            throw const AccountSecurityException('联系人已变化，请重新确认');
          }
        }
        final signed = {
          'intent': intent,
          'signature':
              '0x${signature.map((v) => v.toRadixString(16).padLeft(2, "0")).join()}',
        };
        await db.collection<store.ContactDeleteBatch>().put(
          store.ContactDeleteBatch()
            ..ownerCid = owner.cidNumber
            ..ownerIdentity = owner.key
            ..batchId = batchId
            ..signedData = jsonEncode(signed),
        );
        for (final row in targets) {
          row.pendingAction = 'delete';
          row.deleted = false;
          row.deleteBatch = batchId;
          await collection.put(row);
        }
      });
      await _afterMutation(owner);
      return await _contacts(owner);
    } finally {
      _deleting = false;
    }
  }

  Future<SquareApiException?> _replace(
    _Owner owner,
    Map<String, UserContact> incoming,
  ) => _write(owner, (db) async {
    SquareApiException? failure;
    final collection = db.collection<store.Contact>();
    final old = await collection
        .where()
        .ownerIdentityEqualTo(owner.key)
        .findAll();
    final existing = {for (final row in old) _rowKey(row): row};
    for (final contact in incoming.values) {
      final prior = existing[contact.key];
      if (prior != null && contact.changeVersion <= prior.changeVersion) {
        continue;
      }
      final row =
          prior ??
          (store.Contact()
            ..ownerCidNumber = owner.cidNumber
            ..ownerIdentity = owner.key
            ..cidNumber = contact.cidNumber
            ..chainId = contact.chainId
            ..genesisHash = contact.genesisHash);
      if (row.pendingAction.isNotEmpty) failure ??= _conflict;
      _cloud(row, contact);
      existing[contact.key] = row;
      await collection.put(row);
    }
    final batches = await db
        .collection<store.ContactDeleteBatch>()
        .where()
        .ownerIdentityEqualTo(owner.key)
        .findAll();
    final referenced = {
      for (final r in existing.values)
        if (r.deleteBatch.isNotEmpty) r.deleteBatch,
    };
    for (final batch in batches) {
      if (!referenced.contains(batch.batchId)) {
        await db.collection<store.ContactDeleteBatch>().delete(batch.id);
      }
    }
    return failure;
  });
  Future<Map<String, UserContact>> _download(_Owner owner) async {
    _state(ContactSyncPhase.syncing, resetPull: true);
    final session = await _session(owner);
    final incoming = <String, UserContact>{}, cursors = <String>{};
    String? cursor;
    do {
      final page = await _api.fetchUserContacts(
        session: session,
        cursor: cursor,
      );
      await _assertOwner(owner);
      if (page['is_ok'] != true ||
          page['contacts'] is! List ||
          page['next_cursor'] != null && page['next_cursor'] is! String) {
        throw const FormatException('通讯录清单无效');
      }
      for (final raw in page['contacts'] as List) {
        final contact = UserContact.fromCloudJson(
          (raw as Map).cast<String, dynamic>(),
        );
        if (contact.userIdentity == owner.identity ||
            incoming.containsKey(contact.key)) {
          throw const FormatException('通讯录联系人无效或重复');
        }
        incoming[contact.key] = contact;
      }
      cursor = page['next_cursor'] as String?;
      if (cursor != null && (cursor.isEmpty || !cursors.add(cursor))) {
        throw const FormatException('通讯录分页游标重复');
      }
    } while (cursor != null);
    return incoming;
  }

  Future<List<UserContact>> sync() async => _sync(await _owner());

  Future<List<UserContact>> _sync(_Owner owner) async {
    if (!_canSend(owner)) return _contacts(owner);
    if (_syncFlight != null && _syncOwner == owner) return _syncFlight!;
    late final Future<List<UserContact>> task;
    task =
        _serial(owner, () async {
          if (!_canSend(owner)) return _contacts(owner);
          var readingCloud = false;
          try {
            SquareApiException? failure = await _flush(owner);
            readingCloud = true;
            final merged = await _replace(owner, await _download(owner));
            failure ??= merged;
            await _finish(owner, failure, restored: true);
          } on Object catch (error) {
            await _failed(owner, error, retryByPull: readingCloud);
          }
          return _contacts(owner);
        }).whenComplete(() {
          if (identical(_syncFlight, task)) {
            _syncFlight = null;
            _syncOwner = null;
          }
        });
    _syncOwner = owner;
    _syncFlight = task;
    return task;
  }

  static final _chainId = RegExp(r'^[A-Za-z0-9_.-]{1,128}$');
  static final _genesisHash = RegExp(r'^0x[0-9a-f]{64}$');

  static bool validOrigin(Object? chainId, Object? genesisHash) =>
      chainId is String &&
      genesisHash is String &&
      _chainId.hasMatch(chainId) &&
      _genesisHash.hasMatch(genesisHash);

  static String requireCidNumber(String value) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$').hasMatch(value)) {
      throw const FormatException('CID无效');
    }
    return value;
  }

  static String _requireOwnerAccountId(String value) {
    if (!isCitizenAccountId(value)) throw const FormatException('account_id无效');
    return value;
  }

  static String normalizeContactRemark(String value) =>
      validateContactRemark(value);
}

class _Owner {
  const _Owner(this.identity, this.accountId, this.accountRevision);
  final ServiceUserIdentity identity;
  final String accountId;
  final int accountRevision;
  String get cidNumber => identity.cidNumber;
  String get key => _userKey(identity);
  @override
  bool operator ==(Object other) =>
      other is _Owner &&
      identity == other.identity &&
      accountId == other.accountId &&
      accountRevision == other.accountRevision;
  @override
  int get hashCode => Object.hash(identity, accountId, accountRevision);
}

/// 先把用户码中的 CID 和登记链信息写入本机，再交后台同步。
Future<ContactImportResult> addUserQrContact({
  required CitizenQrDocument body,
  required UserContactService contactService,
}) {
  final cid = body.cidNumber;
  final chain = body.chainId;
  final hash = body.genesisHash;
  if (body.kind != CitizenQrKind.userContact ||
      cid == null ||
      chain == null ||
      hash == null) {
    throw const FormatException('用户码字段不完整');
  }
  return contactService.addContact(
    cidNumber: cid,
    chainId: chain,
    genesisHash: hash,
  );
}

String contactImportFailure(Object error) => switch (error) {
  FormatException(:final message) => message,
  AccountSecurityException() => '本机身份状态暂不可用，请稍后重试',
  SquareApiException(:final errorCode)
      when errorCode == 'contact_origin_conflict' =>
    error.message,
  SquareApiException() => SquareSessionResolution.fromError(error).message,
  _ => '联系人保存失败，请稍后重试',
};

// 校验联系人备注，并按汉字和字母生成稳定排序键。 / Check the contact notes and generate stable sorting keys according to Chinese characters and letters.

/// 备注仅限汉字和英文字母；排序键不含时间或公开昵称。 / The note is limited to Chinese characters and English letters; the sorting key does not include time or public nicknames.
String validateContactRemark(String value) {
  if (value.runes.length > 40 ||
      !RegExp(r'^[A-Za-z\p{Script=Han}]*$', unicode: true).hasMatch(value)) {
    throw const FormatException('备注只能输入中英文，最多40字，可留空');
  }
  return value;
}

String _phonetic(String value) => PinyinHelper.getPinyinE(
  value,
  separator: '',
  defPinyin: '#',
  format: PinyinFormat.WITHOUT_TONE,
).toUpperCase();

int compareContactKeys(
  String remarkA,
  String cidA,
  String remarkB,
  String cidB,
) {
  String key(String remark, String cid) {
    if (remark.isEmpty) {
      final first = RegExp(r'[0-9]').firstMatch(cid)?.group(0);
      return first == null ? '2$cid' : '0$first';
    }
    final pinyin = _phonetic(remark);
    return '1${pinyin.isEmpty ? '#' : pinyin.substring(0, 1)}';
  }

  var result = key(remarkA, cidA).compareTo(key(remarkB, cidB));
  if (result != 0) return result;
  result = _phonetic(remarkA).compareTo(_phonetic(remarkB));
  if (result != 0) return result;
  final nA = BigInt.tryParse(cidA), nB = BigInt.tryParse(cidB);
  return nA != null && nB != null ? nA.compareTo(nB) : cidA.compareTo(cidB);
}

// 展示通讯录及联系人选择、私聊、转账和备注操作。 / Display address book and contact selection, private chat, transfer and note operations.

// 以本地优先通讯录展示联系人，提供主页、转账、私聊及备注和删除操作。 / Display contacts with local priority address book, and provide home page, transfer, private chat, notes and deletion operations.

/// “我的通讯录”唯一页面。联系人关系本地优先、关系变更逐条云端同步；公开头像、昵称、 / The only page of "My Contacts". Local priority for contact relationships, and cloud synchronization of relationship changes one by one; public avatars, nicknames,
/// 签名与身份徽章复用统一用户资料，点击后进入现有 [UserProfilePage]。 / Signature and identity badge reuse unified user information, click to enter the existing [UserProfilePage].
class ContactBookPage extends StatefulWidget {
  const ContactBookPage({
    super.key,
    this.mode = ContactPickMode.browse,
    this.service,
    this.profileApi,
    this.profileCache,
    this.profileMediaCache,
    this.sessionProvider,
    this.initialProfiles = const <String, CitizenProfile>{},
    this.directChatOpener,
    this.transferOpener,
    this.currentUserContext,
    this.identityRevision,
    this.onSelectionChanged,
    this.selectionEnabled = true,
  });

  /// 页面模式:浏览 / 选收款人 / 聊天多选;不改变通讯录所属身份账户。 / Page mode: browse / select the payee / chat multiple selection; do not change the identity account of the address book.
  final ContactPickMode mode;

  /// 聊天多选模式只嵌入原列表，公开资料、搜索和缓存仍由本页统一管理。 / The chat multiple choice mode is only embedded in the original list, and public information, search and cache are still managed by this page.
  final ValueChanged<List<UserContact>>? onSelectionChanged;
  final bool selectionEnabled;
  final UserContactService? service;
  final CitizenProfileApi? profileApi;
  final CitizenProfileCache? profileCache;
  final CitizenProfileMediaCache? profileMediaCache;
  final SquareSessionProvider? sessionProvider;
  final Map<String, CitizenProfile> initialProfiles;
  final DirectChatOpener? directChatOpener;
  final CurrentUserContext? currentUserContext;
  final Listenable? identityRevision;

  /// 测试可替换页面打开器；正式运行始终进入现有链上支付页面。 / Test the replaceable page opener; the official run always enters the existing on-chain payment page.
  final Future<void> Function(
    BuildContext context, {
    required String cidNumber,
  })?
  transferOpener;

  @override
  State<ContactBookPage> createState() => _ContactBookPageState();
}

class _ContactBookPageState extends State<ContactBookPage> {
  late final UserContactService _service;
  late final CitizenProfileApi _profileApi =
      widget.profileApi ?? CitizenProfileApi();
  late final CitizenProfileCache _profileCache =
      widget.profileCache ?? const CitizenProfileCache();
  late final CitizenProfileMediaCache _profileMediaCache =
      widget.profileMediaCache ?? CitizenProfileMediaCache();
  late final SquareSessionProvider _sessionProvider;
  late final CurrentUserContext _currentUserContext;
  Listenable? _identityRevision;
  bool _dependenciesReady = false;
  final TextEditingController _searchController = TextEditingController();

  List<UserContact> _contacts = const <UserContact>[];

  /// 名片与头像按完整联系人身份缓存。
  final Map<String, CitizenProfile> _profiles = <String, CitizenProfile>{};
  final Map<String, CitizenProfileMediaSnapshot> _profileMedia =
      <String, CitizenProfileMediaSnapshot>{};
  final Set<String> _resolvedProfileKeys = <String>{};

  ContactSyncState _syncState = const ContactSyncState(
    phase: ContactSyncPhase.idle,
  );
  bool _loading = true;
  bool _retrying = false;
  Future<void>? _localRead;
  bool _localReadAgain = false;

  /// 已确认未注册时显示统一注册引导，并跳过本机通讯录读取。
  bool _unregistered = false;
  String _query = '';
  final Set<String> _selected = {};
  String _ownerKey = '';
  ServiceUserIdentity? _ownerIdentity;
  int _loadGeneration = 0;
  Future<void> _profileRestore = Future<void>.value();
  Future<void> _cacheReads = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _profiles.addAll(widget.initialProfiles);
    _resolvedProfileKeys.addAll(widget.initialProfiles.keys);
    MembershipRevision.instance.listenable.addListener(_onMembershipChanged);
    CitizenProfileCache.revision.addListener(_onProfileChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_dependenciesReady) return;
    final injectedService = widget.service;
    final injectedSession = widget.sessionProvider;
    final injectedCurrentUser = widget.currentUserContext;
    if (injectedService != null &&
        injectedSession != null &&
        injectedCurrentUser != null) {
      _service = injectedService;
      _sessionProvider = injectedSession;
      _currentUserContext = injectedCurrentUser;
      _service.syncState.addListener(_onSyncStateChanged);
      _identityRevision = widget.identityRevision;
      _identityRevision?.addListener(_onIdentityChanged);
      _dependenciesReady = true;
      unawaited(_load());
      return;
    }
    final accountSecurity = context.read<AccountSecurityService>();
    _sessionProvider =
        widget.sessionProvider ?? context.read<SquareSessionProvider>();
    _currentUserContext =
        widget.currentUserContext ?? context.read<CurrentUserContext>();
    _service =
        widget.service ??
        context.read<UserContactService?>() ??
        UserContactService(
          accountSecurity: accountSecurity,
          currentUserContext: _currentUserContext,
          sessionProvider: _sessionProvider,
        );
    _service.syncState.addListener(_onSyncStateChanged);
    _identityRevision = accountSecurity.revision;
    _identityRevision!.addListener(_onIdentityChanged);
    _dependenciesReady = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _loadGeneration++;
    CitizenProfileCache.revision.removeListener(_onProfileChanged);
    _service.syncState.removeListener(_onSyncStateChanged);
    _identityRevision?.removeListener(_onIdentityChanged);
    MembershipRevision.instance.listenable.removeListener(_onMembershipChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSyncStateChanged() {
    if (!mounted) return;
    final state = _service.syncState.value;
    setState(() => _syncState = state);
    if (!_retrying &&
        [
          ContactSyncPhase.synced,
          ContactSyncPhase.failed,
          ContactSyncPhase.offline,
        ].contains(state.phase)) {
      unawaited(_reloadLocalContacts());
    }
  }

  Future<void> _reloadLocalContacts() async {
    if (_localRead != null) {
      _localReadAgain = true;
      return _localRead;
    }
    late final Future<void> task;
    task =
        () async {
          do {
            _localReadAgain = false;
            final generation = ++_loadGeneration;
            try {
              final contacts = _filterContacts(await _service.getContacts());
              if (!mounted || generation != _loadGeneration) return;
              await _loadCachedProfiles(contacts, generation: generation);
              if (!mounted || generation != _loadGeneration) return;
              setState(() {
                _contacts = contacts;
                _loading = false;
              });
              _reconcileSelection();
            } on Object catch (error) {
              if (!mounted || generation != _loadGeneration) return;
              final failure = SquareSessionResolution.fromError(error);
              setState(() {
                _loading = false;
                _syncState = ContactSyncState(
                  phase: ContactSyncPhase.failed,
                  message: failure.message,
                  errorCode: failure.errorCode,
                  stage: failure.stage,
                );
              });
            }
          } while (_localReadAgain && mounted);
        }().whenComplete(() {
          if (identical(_localRead, task)) _localRead = null;
        });
    _localRead = task;
    await task;
  }

  /// 服务端用户状态变化后重新按完整身份装配通讯录。
  void _onIdentityChanged() {
    if (mounted) {
      setState(() {
        _contacts = const [];
        _loading = true;
      });
      _clearSelection();
      unawaited(_load());
    }
  }

  void _notifySelection() {
    widget.onSelectionChanged?.call([
      for (final contact in _contacts)
        if (_selected.contains(contact.key)) contact,
    ]);
  }

  void _clearSelection() {
    if (_selected.isEmpty) return;
    _selected.clear();
    // 身份广播可能发生于父级构建，延至帧末撤下父页的旧选择。 / Identity broadcasting may occur in the parent-level construction, extending to the old option of removing the parent page at the end of the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _notifySelection();
    });
  }

  void _toggleContact(UserContact contact) {
    if (!widget.selectionEnabled ||
        _loading ||
        contact.key == _ownerKey ||
        !_requireLocalRegistry(contact)) {
      return;
    }
    setState(() {
      if (!_selected.add(contact.key)) {
        _selected.remove(contact.key);
      }
    });
    _notifySelection();
  }

  List<UserContact> _filterContacts(List<UserContact> contacts) =>
      widget.mode == ContactPickMode.pickForChat
      ? contacts
            .where((contact) => contact.key != _ownerKey)
            .toList(growable: false)
      : contacts;

  void _reconcileSelection() {
    final available = _contacts.map((contact) => contact.key).toSet()
      ..remove(_ownerKey);
    _selected.removeWhere((cid) => !available.contains(cid));
    if (widget.mode == ContactPickMode.pickForChat) _notifySelection();
  }

  /// 只刷新通讯录中与事件 CID 匹配的公开资料，避免会员变化触发整本通讯录同步。 / Only refresh the public data in the address book that matches the event CID to avoid member changes triggering the synchronization of the entire address book.
  void _onMembershipChanged() {
    final event = MembershipRevision.instance.listenable.value;
    if (!mounted || event == null) return;
    final matching = _contacts
        .where((contact) => contact.cidNumber == event.cidNumber)
        .toList(growable: false);
    if (matching.isEmpty) return;
    unawaited(_refreshMembershipProfiles(matching));
  }

  void _onProfileChanged() {
    final event = CitizenProfileCache.revision.value;
    if (!mounted || event == null) return;
    final matching = _contacts
        .where((c) => c.cidNumber == event.cidNumber)
        .toList();
    if (matching.isNotEmpty) unawaited(_refreshMembershipProfiles(matching));
  }

  // 主动拉取后按需补齐名片，跨页复用限速，每批最多两个并发读取。
  // 批次顺序排队，旧身份任务退出后才启动新批次，不让切换账户扩大并发。 / Queue batches in order and start a new batch only after tasks for the old identity exit, so changing accounts cannot increase concurrency.
  void _restoreProfiles(
    List<UserContact> contacts,
    IdentityBinding binding,
    int generation,
  ) {
    bool current() => mounted && generation == _loadGeneration;
    _profileRestore = _profileRestore.then((_) async {
      var next = 0;
      Future<void> read() async {
        while (current() && next < contacts.length) {
          final contact = contacts[next++];
          final user = contact.userIdentity;
          final cid = user.cidNumber;
          final key = contact.key;
          try {
            final result = await _profileApi.refreshOnEntry(
              cid,
              binding: binding,
              sessions: _sessionProvider,
              cache: _profileCache,
              mediaCache: _profileMediaCache,
              isCurrentIdentity: current,
              contactCard: true,
              contactUser: user,
            );
            if (!current()) return;
            if (result != null) {
              final profile = result.profile.profile;
              final saved = await _service.saveContactCard(
                contact,
                profile,
                binding: binding,
                isCurrent: current,
              );
              if (!current()) return;
              if (saved == null) continue;
              setState(() {
                _contacts = [
                  for (final row in _contacts)
                    if (row.key == key) saved else row,
                ];
              });
              if (profile.profileAt < (saved.profileAt ?? 0)) continue;
              final existing = _profiles[key];
              if (existing == null || profile.profileAt >= existing.profileAt) {
                _profiles[key] = profile;
              }
              _resolvedProfileKeys.add(key);
              try {
                final media = await _profileMediaCache.read(
                  result.profile.profile,
                );
                if (!current()) return;
                _profileMedia[key] = media;
              } on Object {
                /* 单个媒体失败仍显示已恢复的昵称。 / A single media failure still shows the recovered nickname. */
              }
              if (current()) setState(() {});
            }
          } on Object {
            // 单个资料失败保留本地展示，其余联系人继续恢复。 / If a single data fails, the local display will be kept, and the remaining contacts will continue to be restored.
          }
        }
      }

      await Future.wait([read(), read()]);
    });
  }

  Future<void> _refreshMembershipProfiles(List<UserContact> contacts) async {
    final generation = _loadGeneration;
    for (final contact in contacts) {
      _profiles.remove(contact.key);
      _profileMedia.remove(contact.key);
    }
    await _loadCachedProfiles(contacts, generation: generation);
    if (mounted && generation == _loadGeneration) setState(() {});
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      // 首屏按本机已保存的完整身份读取联系人和展示资料。
      final identity = await _currentUserContext.resolve();
      if (!mounted || generation != _loadGeneration) return;
      if (identity == null) {
        setState(() {
          _unregistered = true;
          _contacts = const <UserContact>[];
          _loading = false;
        });
        return;
      }
      if (identity.isUnregistered) {
        setState(() {
          _unregistered = true;
          _contacts = const <UserContact>[];
          _loading = false;
        });
        return;
      }
      if (!identity.isRegistered) {
        throw const SquareApiException(
          '身份信息暂不可用，请在身份页刷新后重试',
          errorCode: 'identity_local_missing',
          stage: SquareApiStage.identity,
        );
      }
      final owner = identity.binding?.userIdentity;
      if (owner == null || !owner.isValid) {
        throw const SquareApiException(
          '当前公民服务端用户信息暂不可用',
          errorCode: 'identity_local_missing',
          stage: SquareApiStage.identity,
        );
      }
      _ownerKey = _userKey(owner);
      _ownerIdentity = owner;
      if (_unregistered) setState(() => _unregistered = false);
      final contacts = _filterContacts(await _service.getContacts());
      final syncState = await _service.readSyncState();
      if (!mounted || generation != _loadGeneration) return;
      await _loadCachedProfiles(contacts, generation: generation);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _contacts = contacts;
        _syncState = syncState;
        _loading = false;
      });
      _reconcileSelection();
    } on Object catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      final failure = SquareSessionResolution.fromError(error);
      setState(() {
        _loading = false;
        _syncState = ContactSyncState(
          phase: ContactSyncPhase.failed,
          message: failure.message,
          errorCode: failure.errorCode,
          stage: failure.stage,
        );
      });
    }
  }

  Future<void> _refreshContacts() async {
    if (_retrying) return;
    _retrying = true;
    final generation = ++_loadGeneration;
    try {
      final contacts = _filterContacts(await _service.sync());
      final syncState = await _service.readSyncState();
      if (!mounted || generation != _loadGeneration) return;
      await _loadCachedProfiles(contacts, generation: generation);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _contacts = contacts;
        _syncState = syncState;
      });
      _reconcileSelection();
      final identity = await _currentUserContext.resolve();
      if (mounted &&
          generation == _loadGeneration &&
          syncState.phase == ContactSyncPhase.synced &&
          identity?.binding != null) {
        final binding = identity!.binding!;
        _restoreProfiles(contacts, binding, generation);
        await _refreshContactBadges(contacts, binding, generation);
      }
    } on Object catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      final failure = SquareSessionResolution.fromError(error);
      setState(() {
        _loading = false;
        _syncState = ContactSyncState(
          phase: ContactSyncPhase.failed,
          message: failure.message,
          errorCode: failure.errorCode,
          stage: failure.stage,
          retryByPull: true,
        );
      });
    } finally {
      _retrying = false;
    }
  }

  Future<void> _refreshContactBadges(
    List<UserContact> contacts,
    IdentityBinding binding,
    int generation,
  ) async {
    if (contacts.isEmpty) return;
    final levels = context.read<AvatarMemberLevels?>() ??
        MembershipAccess.avatarLevels;
    try {
      final session = await _sessionProvider.ensureContactSession();
      if (!mounted ||
          generation != _loadGeneration ||
          session == null ||
          session.userIdentity != binding.userIdentity ||
          session.accountId != binding.accountId) {
        return;
      }
      await levels.refresh(session, contacts.map((contact) => contact.userIdentity));
    } on Object {
      // 名单已显示，档位保留本机已确认值。
    }
  }

  CitizenProfile? _profileOf(UserContact contact) => _profiles[contact.key];

  bool _inLocalRegistry(UserContact contact) {
    final peer = contact.userIdentity;
    final owner = _ownerIdentity;
    return owner != null &&
        peer.chainId == owner.chainId &&
        peer.genesisHash == owner.genesisHash;
  }

  bool _requireLocalRegistry(UserContact contact) {
    if (_inLocalRegistry(contact)) return true;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('当前服务不能按CID打开这位联系人')));
    return false;
  }

  /// 联系人关系和公开资料缓存先在内存中完成同一首帧装配，再一次性显示列表；资料尚未 / Contact relationship and public data cache first complete the same first-frame assembly in memory, and then display the list at one time; the data has not yet
  /// 解析时保持中性占位，不能把“未知”误画成用户从未设置头像的内置照片。 / Maintain a neutral placeholder when parsing, and do not misdraw "unknown" as a built-in photo that the user has never set up an avatar.
  Future<void> _loadCachedProfiles(
    List<UserContact> contacts, {
    required int generation,
  }) {
    final flight = _cacheReads.then((_) async {
      var next = 0;
      Future<void> read() async {
        while (mounted &&
            generation == _loadGeneration &&
            next < contacts.length) {
          final contact = contacts[next++];
          final key = contact.key;
          try {
            final profile =
                _profiles[key] ??
                (_inLocalRegistry(contact)
                    ? await _profileCache.read(contact.cidNumber)
                    : null);
            if (profile == null || !mounted || generation != _loadGeneration) {
              continue;
            }
            _profiles[key] = profile;
            _resolvedProfileKeys.add(key);
            try {
              final media = await _profileMediaCache.read(profile);
              if (!mounted || generation != _loadGeneration) continue;
              _profileMedia[key] = media;
            } on Object {
              // 资料 JSON 已解析时仍可显示真实昵称和徽章；单个媒体文件故障不阻塞联系人。 / When the data JSON is parsed, the real nickname and badge can still be displayed; a single media file failure does not block the contact.
            }
          } on Object {
            // 单个公开资料缓存故障保持中性占位，不能阻塞整本本地通讯录。 / A single public data cache failure maintains a neutral placeholder and cannot block the entire local address book.
          }
        }
      }

      await Future.wait([read(), read()]);
    });
    _cacheReads = flight;
    return flight;
  }

  Future<void> _scanContactQr() async {
    // 复用统一「扫码加好友」收口(写库与提示在扫码页内完成),扫毕本地刷新。 / Reuse the unified "scan the code to add friends" to close the mouth (the writing library and prompts are completed in the scanning page), and the local refresh after scanning.
    await scanAndAddContact(context, service: _service);
    if (!mounted) return;
    await _load();
  }

  Future<void> _rename(UserContact contact) async {
    final generation = _loadGeneration;
    final formKey = GlobalKey<FormState>();
    var draftRemark = contact.contactRemark;
    final remark = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Language.of(dialogContext).uiModifyPrivateNote),
        content: Form(
          key: formKey,
          child: TextFormField(
            initialValue: contact.contactRemark,
            autofocus: true,
            maxLength: 40,
            validator: (value) {
              try {
                UserContactService.normalizeContactRemark(value ?? '');
                return null;
              } on FormatException {
                return '备注只能输入中英文，可留空';
              }
            },
            decoration: InputDecoration(
              hintText: Language.of(dialogContext).uiCanBeLeftBlank,
            ),
            onChanged: (value) => draftRemark = value,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() != true) return;
              Navigator.of(dialogContext).pop(draftRemark.trim());
            },
            child: Text(
              MaterialLocalizations.of(dialogContext).saveButtonLabel,
            ),
          ),
        ],
      ),
    );
    if (remark == null || !mounted || generation != _loadGeneration) return;
    final contacts = await _service.renameContact(contact.key, remark);
    if (mounted && generation == _loadGeneration) {
      setState(() => _contacts = contacts);
    }
  }

  Future<void> _transfer(UserContact contact) async {
    if (!_requireLocalRegistry(contact)) return;
    if (widget.mode == ContactPickMode.pickForTransfer) {
      Navigator.of(context).pop(contact.cidNumber);
      return;
    }
    final openTransfer =
        widget.transferOpener ?? context.read<UserNavigation>().openTransfer;
    await openTransfer(context, cidNumber: contact.cidNumber);
  }

  Future<void> _message(UserContact contact) async {
    if (!_requireLocalRegistry(contact)) return;
    final title = _contactDisplayName(contact);
    final opener =
        widget.directChatOpener ??
        (context, {required peerUserId, required title}) => context
            .read<UserNavigation>()
            .openDirectChat(context, peerUserId: peerUserId, title: title);
    await opener(context, peerUserId: contact.cidNumber, title: title);
  }

  Future<void> _delete(UserContact contact) async {
    final generation = _loadGeneration;
    final selected = <String>{contact.key};
    final confirmed = await showDialog<Set<String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) => AlertDialog(
          title: Text(Language.of(dialogContext).uiDeleteContact),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                Language.of(dialogContext).uiAreYouSureYou1177(
                  (_contactDisplayName(contact)).toString(),
                ),
              ),
              if (_contacts.length > 1)
                SizedBox(
                  height: 240,
                  width: double.maxFinite,
                  child: ListView.builder(
                    itemCount: _contacts.length,
                    itemBuilder: (context, index) {
                      final item = _contacts[index];
                      return CheckboxListTile(
                        value: selected.contains(item.key),
                        title: Text(_contactDisplayName(item)),
                        subtitle: Text(item.cidNumber),
                        onChanged: (value) => update(() {
                          if (value == true) {
                            selected.add(item.key);
                          } else {
                            selected.remove(item.key);
                          }
                        }),
                      );
                    },
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                MaterialLocalizations.of(dialogContext).cancelButtonLabel,
              ),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.of(
                      dialogContext,
                    ).pop(Set<String>.of(selected)),
              child: Text(
                MaterialLocalizations.of(dialogContext).deleteButtonTooltip,
              ),
            ),
          ],
        ),
      ),
    );
    if (confirmed == null || !mounted || generation != _loadGeneration) return;
    try {
      final contacts = await _service.deleteContacts(
        confirmed.toList(),
        signer: (accountId, payload) => signCitizenPayload(
          signing: context.read<CitizenSdk>(),
          context: context,
          accountId: accountId,
          payload: payload,
          action: UserContactService.deleteAction,
        ),
      );
      if (mounted && generation == _loadGeneration) {
        setState(() => _contacts = contacts);
      }
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(SquareSessionResolution.fromError(error).message),
          ),
        );
      }
    }
  }

  Future<void> _open(UserContact contact) async {
    switch (widget.mode) {
      case ContactPickMode.pickForTransfer:
        // 交易发起:把选中的联系人返回给收款栏。 / Transaction initiation: return the selected contact to the collection column.
        await _transfer(contact);
      case ContactPickMode.pickForChat:
        _toggleContact(contact);
      case ContactPickMode.browse:
        // 资料页按通讯录关系主键 cid_number 直接寻址。 / The information page is directly addressed according to the address book relationship primary key cid_number.
        await _openProfile(contact);
    }
  }

  /// 当前服务只按同一登记链上的完整联系人身份打开资料。
  Future<void> _openProfile(UserContact contact) async {
    if (!_requireLocalRegistry(contact)) return;
    final cidNumber = contact.cidNumber;
    await UserProfilePage.open(
      context,
      UserProfilePage(
        cidNumber: cidNumber,
        isSelf: false,
        initialProfile: _profiles[contact.key],
        initialProfileMedia: _profileMedia[contact.key],
        contactIdentity: contact.userIdentity,
        api: _profileApi,
        cache: _profileCache,
        mediaCache: _profileMediaCache,
        sessionProvider: _sessionProvider,
        currentUserContext: _currentUserContext,
      ),
    );
  }

  List<UserContact> get _visibleContacts {
    final query = _query.trim().toLowerCase();
    final visible =
        _contacts
            .where((contact) {
              if (query.isEmpty) return true;
              final publicName = _contactDisplayName(contact).toLowerCase();
              return contact.contactRemark.toLowerCase().contains(query) ||
                  contact.cidNumber.toLowerCase().contains(query) ||
                  publicName.contains(query);
            })
            .toList(growable: false)
          ..sort(
            (a, b) => compareContactKeys(
              a.contactRemark,
              a.cidNumber,
              b.contactRemark,
              b.cidNumber,
            ),
          );
    return visible;
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleContacts;
    final body = _unregistered
        ? IdentityRegisterGuide(
            description: '注册后即可使用通讯录。',
            onRegistered: () => unawaited(_load()),
          )
        : _buildContactList(visible);
    if (widget.mode == ContactPickMode.pickForChat) return body;
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(Language.of(context).uiMyAddressBook),
        centerTitle: true,
        actions: [
          if (!_unregistered)
            IconButton(
              tooltip: Language.of(context).uiScanTheQrCode1179,
              onPressed: _scanContactQr,
              icon: SvgPicture.asset(
                'packages/citizen_assets/icons/scan-line.svg',
                width: AppLayout.scaled(context, 20),
                height: AppLayout.scaled(context, 20),
              ),
            ),
        ],
      ),
      // 未注册 = 合法状态,整页给统一注册引导(与广场/聊天/创作者同规), / Unregistered = legal status, the whole page is given unified registration guidance (same as the square/chat/creator),
      // 不显示搜索框和假的「空通讯录」。 / The search box and the fake "empty address book" are not displayed.
      body: body,
    );
  }

  Widget _buildContactList(List<UserContact> visible) {
    return RefreshIndicator(
      onRefresh: _refreshContacts,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
        children: [
          if (_loading) ...[
            LinearProgressIndicator(
              key: const ValueKey('contacts-local-load-progress'),
              minHeight: AppLayout.scaledValue(2),
            ),
            SizedBox(height: AppLayout.scaledValue(10)),
          ],
          _SyncBanner(state: _syncState, onRetry: _service.flushPending),
          SizedBox(height: AppLayout.scaledValue(10)),
          TextField(
            key: const ValueKey('contact-search'),
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              hintText: Language.of(context).uiSearchForNicknameRemarks,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _query = '');
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
              filled: true,
              fillColor: AppTheme.surfaceCard,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppLayout.scaledValue(14)),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(12)),
          if (_loading && _contacts.isEmpty)
            const _ContactsLoadingNotice()
          else if (_contacts.isEmpty)
            const _EmptyContacts()
          else if (visible.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: AppLayout.scaledValue(56),
              ),
              child: Center(
                child: Text(Language.of(context).uiNoMatchingContacts),
              ),
            )
          else
            for (final contact in visible) ...[
              _ContactCard(
                contact: contact,
                publicName: _contactDisplayName(contact),
                badgeUserContext: _currentUserContext,
                profile: _profileOf(contact),
                profileResolved: _resolvedProfileKeys.contains(contact.key),
                avatarPath: _profileMedia[contact.key]?.avatarPath,

                showActions: widget.mode != ContactPickMode.pickForChat,
                selected: widget.mode == ContactPickMode.pickForChat
                    ? _selected.contains(contact.key)
                    : null,
                onTap:
                    widget.mode == ContactPickMode.pickForChat &&
                        !widget.selectionEnabled
                    ? null
                    : () => _open(contact),
                onTransfer: () => _transfer(contact),
                onMessage: () => _message(contact),
                onRename: () => _rename(contact),
                onDelete: () => _delete(contact),
              ),
              SizedBox(height: AppLayout.scaledValue(10)),
            ],
        ],
      ),
    );
  }

  String _contactDisplayName(UserContact contact) {
    final profile = _profileOf(contact);
    final version = contact.profileAt;
    final name = version != null &&
            (profile == null ||
                profile.userIdentity != contact.userIdentity ||
                version >= profile.profileAt)
        ? contact.displayName
        : profile?.displayName;
    return ProfilePresentation.forIdentityKey(
      contact.cidNumber,
    ).resolveDisplayName(publicName: name);
  }
}

class _ContactCard extends StatelessWidget {
  const _ContactCard({
    required this.contact,
    required this.publicName,
    required this.badgeUserContext,
    required this.profile,
    required this.profileResolved,
    required this.avatarPath,

    required this.showActions,
    required this.onTap,
    required this.onTransfer,
    required this.onMessage,
    required this.onRename,
    required this.onDelete,
    this.selected,
  });

  final UserContact contact;
  final String publicName;
  final CurrentUserContext badgeUserContext;
  final CitizenProfile? profile;
  final bool profileResolved;
  final String? avatarPath;

  /// 是否显示逐项操作菜单(转账/私信/改名/删除);纯选人模式为 false。 / Whether to display the item-by-item operation menu (transfer/private message/name change/delete); the pure selection mode is false.
  final bool showActions;
  final VoidCallback? onTap;
  final bool? selected;
  final VoidCallback onTransfer;
  final VoidCallback onMessage;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final remark = contact.contactRemark;
    final baselineHeight = AppLayout.scaled(context, 70).roundToDouble();
    // 两种列表预留同样三行空间；放大文字时统一增高，避免截断资料。 / The two lists reserve the same three-line space; when enlarging the text, the height is uniformly increased to avoid truncation of data.
    final contentHeight =
        AppLayout.scaledLineHeight(
          context,
          fontSize: 16,
          height: AppLayout.compactLineHeight,
        ) +
        2 *
            AppLayout.scaledLineHeight(
              context,
              fontSize: 12,
              height: AppLayout.subtitleLineHeight,
            ) +
        AppLayout.scaled(context, 20);
    final cardHeight = contentHeight > baselineHeight
        ? contentHeight.ceilToDouble()
        : baselineHeight;
    return Material(
      key: ValueKey('contact-card-${contact.key}'),
      color: AppTheme.surfaceCard,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(16)),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(16)),
        onTap: onTap,
        child: SizedBox(
          height: cardHeight,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              AppLayout.scaled(context, selected != null ? 6 : 12),
              AppLayout.scaled(context, 6),
              AppLayout.scaled(context, 12),
              AppLayout.scaled(context, 6),
            ),
            child: Row(
              children: [
                if (selected != null) ...[
                  SizedBox(
                    width: AppLayout.scaled(context, 28),
                    height: 40,
                    child: Transform.scale(
                      scale: 20 / 18,
                      child: Checkbox(
                        value: selected,
                        shape: const CircleBorder(),
                        side: const BorderSide(
                          color: AppTheme.primary,
                          width: 2,
                        ),
                        activeColor: AppTheme.primary,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        onChanged: onTap == null ? null : (_) => onTap!(),
                        semanticLabel:
                            '选择${contact.contactRemark.isEmpty ? publicName : contact.contactRemark}',
                      ),
                    ),
                  ),
                  SizedBox(width: AppLayout.scaled(context, 4)),
                ],
                ProfileAvatar(
                  seed: contact.cidNumber,
                  memberUser: contact.userIdentity,
                  badgeUserContext: badgeUserContext,
                  size: AppLayout.scaled(context, 52),
                  imagePath: avatarPath,

                  userImageSet: profileResolved
                      ? profile?.avatarKey?.trim().isNotEmpty == true
                      : true,
                  borderRadius: 14,
                  badgeOverflow: ProfileAvatar.compactBadgeOverflow,
                  watchChain: false,
                  cidLevel: profile?.cidLevel,
                  memberLevel: profile?.memberLevel,
                  membergateActive: profile?.membergateActive ?? false,
                ),
                SizedBox(width: AppLayout.scaled(context, 12)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        publicName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: AppLayout.scaled(context, 16),
                          fontWeight: FontWeight.w700,
                          height: AppLayout.compactLineHeight,
                        ),
                      ),
                      if (remark.isNotEmpty) ...[
                        SizedBox(height: AppLayout.scaled(context, 3)),
                        Text(
                          Language.of(context).uiNote1183((remark).toString()),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: AppLayout.scaled(context, 12),
                            height: AppLayout.subtitleLineHeight,
                          ),
                        ),
                      ],
                      SizedBox(height: AppLayout.scaled(context, 3)),
                      Text(
                        Language.of(context).uiIdentityCidNumber(
                          contact.cidNumber,
                        ),
                        style: TextStyle(
                          color: AppTheme.textTertiary,
                          fontSize: AppLayout.scaled(context, 12),
                          height: AppLayout.subtitleLineHeight,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showActions)
                  PopupMenuButton<_ContactMenuAction>(
                    tooltip: '联系人操作',
                    // 显式指定竖向三点，避免框架在 iOS 使用横向自适应图标。 / Explicitly specify three vertical points to avoid the frame from using horizontal adaptive icons in iOS.
                    icon: const Icon(
                      Icons.more_vert,
                      size: AppLayout.iconStandard,
                    ),
                    onSelected: (action) => switch (action) {
                      _ContactMenuAction.transfer => onTransfer(),
                      _ContactMenuAction.message => onMessage(),
                      _ContactMenuAction.rename => onRename(),
                      _ContactMenuAction.delete => onDelete(),
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: _ContactMenuAction.transfer,
                        child: Text(Language.of(context).transferMoney),
                      ),
                      PopupMenuItem(
                        value: _ContactMenuAction.message,
                        child: Text(Language.of(context).uiPrivateMessage),
                      ),
                      PopupMenuItem(
                        value: _ContactMenuAction.rename,
                        child: Text(Language.of(context).uiModifyRemarks),
                      ),
                      PopupMenuItem(
                        value: _ContactMenuAction.delete,
                        child: Text(
                          Language.of(context).uiDeleteContact,
                          style: TextStyle(color: AppTheme.danger),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _ContactMenuAction { transfer, message, rename, delete }

class _SyncBanner extends StatelessWidget {
  const _SyncBanner({required this.state, required this.onRetry});

  final ContactSyncState state;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final hasError =
        state.phase == ContactSyncPhase.failed ||
        state.phase == ContactSyncPhase.offline;
    final retryable = hasError && !state.retryByPull;
    return InkWell(
      onTap: retryable ? () => unawaited(onRetry()) : null,
      borderRadius: BorderRadius.circular(AppLayout.scaledValue(12)),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaled(context, 4),
          vertical: AppLayout.scaled(context, 5),
        ),
        child: Row(
          children: [
            Icon(
              state.phase == ContactSyncPhase.synced
                  ? Icons.cloud_done_outlined
                  : state.phase == ContactSyncPhase.syncing
                  ? Icons.sync_rounded
                  : Icons.cloud_outlined,
              size: AppLayout.scaled(context, 16),
              color: hasError ? AppTheme.warning : AppTheme.textTertiary,
            ),
            SizedBox(width: AppLayout.scaled(context, 6)),
            Text(
              state.retryByPull
                  ? Language.of(context).syncFailedPullDown
                  : state.stage == SquareApiStage.identity ||
                        state.stage == SquareApiStage.registration ||
                        state.errorCode == 'device_not_registered' ||
                        state.errorCode?.startsWith('mls_') == true
                  ? state.message ?? state.label
                  : state.label,
              style: TextStyle(
                color: hasError ? AppTheme.warning : AppTheme.textTertiary,
                fontSize: AppLayout.scaled(context, 12),
                height: AppLayout.subtitleLineHeight,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactsLoadingNotice extends StatelessWidget {
  const _ContactsLoadingNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: AppLayout.scaled(context, 64),
        horizontal: AppLayout.scaled(context, 28),
      ),
      child: Column(
        children: [
          Icon(
            Icons.perm_contact_calendar_outlined,
            size: AppLayout.scaled(context, 52),
            color: AppTheme.primary,
          ),
          SizedBox(height: AppLayout.scaled(context, 16)),
          Text(
            Language.of(context).uiReadingLocalAddressBook,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 17),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyContacts extends StatelessWidget {
  const _EmptyContacts();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: AppLayout.scaled(context, 64),
        horizontal: AppLayout.scaled(context, 28),
      ),
      child: Column(
        children: [
          Icon(
            Icons.perm_contact_calendar_outlined,
            size: AppLayout.scaled(context, 52),
            color: AppTheme.primary,
          ),
          SizedBox(height: AppLayout.scaled(context, 16)),
          Text(
            Language.of(context).uiTheAddressBookIs,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 19),
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 8)),
          Text(
            Language.of(context).uiScanOtherUsersQr,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textSecondary, height: 1.5),
          ),
        ],
      ),
    );
  }
}

/// 通讯录 / 聊天页共用的「扫码加好友」收口。 / "Scan the code to add friends" shared by the address book/chat page.
///
/// 打开 contact 模式扫码页,扫到用户名片码即写入本机并同步本人云端通讯录 / Open the contact mode scanning page, scan the user's business card code to write it to this machine and synchronize your cloud address book.
/// (写库与「已加入/已在通讯录」提示均在扫码页内完成)。调用方返回后自行刷新列表。 / (The prompt of writing library and "added/in address book" are both completed in the scanning page). The caller refreshes the list by itself after returning.
Future<void> scanAndAddContact(
  BuildContext context, {
  UserContactService? service,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (scanContext) => QrScanPage(
        mode: QrScanMode.contact,
        importContact: (body) async {
          final contactService =
              service ?? scanContext.read<UserContactService>();
          return (await addUserQrContact(
            body: body,
            contactService: contactService,
          )).created;
        },
        contactErrorMessage: contactImportFailure,
      ),
    ),
  );
}

mixin _ContactsApi on _UserTransport {
  /// 联系人逐条备份；统一同步入口分页获取云端状态。 / Backup of contacts one by one; unified synchronous entrance paging to obtain cloud status.
  Future<Map<String, dynamic>> fetchUserContacts({
    required SquareSession session,
    String? cursor,
  }) => getProtectedJson(
    '/user/contacts${cursor == null ? '' : '?cursor=${Uri.encodeQueryComponent(cursor)}'}',
    session: session,
  );
  Future<Map<String, dynamic>> saveUserContact({
    required SquareSession session,
    required String cidNumber,
    required String chainId,
    required String genesisHash,
    required String contactRemark,
    required int changeVersion,
  }) => putProtectedJson('/user/contacts/${Uri.encodeComponent(cidNumber)}', {
    'chain_id': chainId,
    'genesis_hash': genesisHash,
    'contact_remark': contactRemark,
    'change_version': changeVersion,
  }, session: session);
  Future<Map<String, dynamic>> deleteUserContacts({
    required SquareSession session,
    required Map<String, dynamic> signed,
    List<String>? remainingContacts,
  }) => postProtectedJson('/user/contacts/delete', {
    ...signed,
    'remaining_contacts': ?remainingContacts,
  }, session: session);
}
