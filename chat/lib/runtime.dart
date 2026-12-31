import 'package:citizen_system/auth.dart'
    show
        ChatDevice,
        MlsAuthenticationProof,
        MlsAuthenticationRequest,
        MlsErrorCode,
        MlsException;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart' show PlatformException;

import 'package:citizen_chat/chat.dart'
    show ChatGroup, ChatGroupFlow, GroupMembership, GroupMembershipException, newGroupId;
import 'package:citizen_chat/media.dart';
import 'package:citizen_chat/message.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/store.dart';
import 'package:citizen_chat/transport.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_chat/frame.dart';
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareApiException;
import 'package:citizen_system/push.dart';
import 'package:citizen_system/log.dart' show AppLog;
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_wallet/history.dart' show WalletTransferReference;
import 'package:crypto/crypto.dart' as crypto_hash;
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';

// 协调聊天账户、实时连接、收发与独占资源生命周期。 / Coordinate chat accounts, connect in real time, send and receive and monopolize resources lifecycle.

// 协调聊天身份绑定、实时同步、可靠投递、附件及持久擦除生命周期。 / Coordinate chat identity binding, real-time synchronization, reliable delivery, attachment and persistent erasure lifecycle.

typedef MlsStateStoreFactory = Future<MlsStateStore> Function(String userId);

enum ChatPersistentWipeState { none, pending, complete }

/// 原附件受众失效是本次动作终态，不进入网络重试或重新加密。 / Invalidation of the original attachment audience is a terminal outcome for this operation; do not retry over the network or encrypt it again.
class _AttachmentAudienceChanged implements Exception {
  const _AttachmentAudienceChanged();
}

/// 公民聊天 使用的中性App账户快照。 / Snapshot of the neutral App account used in Citizen Chat.
class ChatRuntimeAccount {
  const ChatRuntimeAccount({
    required this.hostIndex,
    required this.bindingScope,
    required this.chainId,
    required this.userId,
    required this.accountId,
    required this.displayName,
  });

  final int hostIndex;
  final String bindingScope;
  final String chainId;
  final String userId;
  final String accountId;
  final String displayName;
  ServiceUserIdentity get userIdentity => ServiceUserIdentity(
    cidNumber: userId,
    chainId: chainId,
    genesisHash: bindingScope,
  );
}

class _RetryableAsyncDisposer {
  _RetryableAsyncDisposer(this._operation);

  final Future<void> Function() _operation;
  Future<void>? _running;

  Future<void> dispose() {
    final running = _running;
    if (running != null) {
      return running;
    }

    late final Future<void> source;
    try {
      source = _operation();
    } catch (error, stackTrace) {
      return Future<void>.error(error, stackTrace);
    }
    late final Future<void> task;
    task = source.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_running, task)) {
          _running = null;
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _running = task;
    return task;
  }
}

/// 一次实时同步持有的全部可关闭资源。 / All Shutdown Resources Held In One Real-Time Synchronization.
///
/// 初始化尚未完成时收到 AppLock 擦除也必须等待初始化收口；后续才出现的 socket 或 / If you receive AppLock erasure when the initialization is not completed, you must also wait for the initialization to close; the socket that appears later or
/// subscription 会被同一 disposer 接管。每个子资源独立记忆成功、独立重试失败， / The subscription will be taken over by the same disposer. Each sub-resource independently remembers success and retries failure independently.
/// 避免某一 cancel 失败后重复打开或遗漏其它资源。 / Avoid opening or missing other resources repeatedly after a cancel fails.
class _ChatRealtimeSession {
  _ChatRealtimeSession({this.accountId, this.ownerUserId});

  final String? accountId;
  final String? ownerUserId;
  final Completer<void> _initializationDone = Completer<void>();
  _RetryableAsyncDisposer? _socketDisposer;
  _RetryableAsyncDisposer? _wakeSubscriptionDisposer;
  _RetryableAsyncDisposer? _tokenSubscriptionDisposer;
  final Set<Future<void>> _callbacks = <Future<void>>{};
  Future<void> _callbackTail = Future<void>.value();
  bool _acceptingCallbacks = true;
  late final _RetryableAsyncDisposer _disposer = _RetryableAsyncDisposer(
    _dispose,
  );

  void attachSocket(Future<void> Function() stopSocket) {
    if (_socketDisposer != null) {
      throw StateError('Chat 实时 socket 已登记');
    }
    _socketDisposer = _RetryableAsyncDisposer(stopSocket);
  }

  void attachWakeSubscription(Future<void> Function() cancel) {
    if (_wakeSubscriptionDisposer != null) {
      throw StateError('Chat 唤醒订阅已登记');
    }
    _wakeSubscriptionDisposer = _RetryableAsyncDisposer(cancel);
  }

  void attachTokenSubscription(Future<void> Function() cancel) {
    if (_tokenSubscriptionDisposer != null) {
      throw StateError('Chat Token 订阅已登记');
    }
    _tokenSubscriptionDisposer = _RetryableAsyncDisposer(cancel);
  }

  void markInitializationDone() {
    if (!_initializationDone.isCompleted) {
      _initializationDone.complete();
    }
  }

  bool belongsToAccount(String value) => accountId == value;

  void ensureOpen() {
    if (!_acceptingCallbacks) {
      throw StateError('Chat 实时会话已停止接收新回调');
    }
  }

  Future<void> runCallback(
    Future<void> Function() operation, {
    bool ordered = true,
  }) {
    if (!_acceptingCallbacks) {
      return Future<void>.value();
    }
    // MLS 验密按原顺序推进，ACK 和补拉的网络等待也跟踪到关闭，但不占用验密尾链。 / MLS password verification is advanced in the original order, and the network waiting of ACK and supplementary pull is also tracked until it is closed, but does not occupy the secret verification tail chain.
    final running = ordered
        ? _callbackTail.then<void>((_) => operation())
        : Future<void>.sync(operation);
    _callbacks.add(running);
    if (ordered) {
      _callbackTail = running.then<void>((_) {}, onError: (_, _) {});
    }
    return running.whenComplete(() => _callbacks.remove(running));
  }

  Future<void> dispose() {
    // 必须在任何 await 前同步拒绝 transport/stream 新回调。 / The transport/stream new callback must be rejected synchronously before any await.
    _acceptingCallbacks = false;
    return _disposer.dispose();
  }

  Future<void> _dispose() async {
    await _initializationDone.future;
    final failures = <String>[];
    await Future.wait<void>(<Future<void>>[
      if (_wakeSubscriptionDisposer != null)
        _captureFailure(
          '取消 Chat 唤醒订阅',
          _wakeSubscriptionDisposer!.dispose,
          failures,
        ),
      if (_tokenSubscriptionDisposer != null)
        _captureFailure(
          '取消 Chat Token 订阅',
          _tokenSubscriptionDisposer!.dispose,
          failures,
        ),
      if (_socketDisposer != null)
        _captureFailure(
          '关闭 Chat 实时 socket',
          _socketDisposer!.dispose,
          failures,
        ),
    ]);
    while (_callbacks.isNotEmpty) {
      await Future.wait<void>(_callbacks.toList(growable: false));
    }
    if (failures.isNotEmpty) {
      throw StateError(failures.join('\n'));
    }
  }

  static Future<void> _captureFailure(
    String label,
    Future<void> Function() action,
    List<String> failures,
  ) async {
    try {
      await action();
    } catch (error) {
      failures.add('$label：$error');
    }
  }
}

class _ChatRealtimeListener {
  const _ChatRealtimeListener({
    required this.onNotice,
    required this.onConnectionChanged,
  });

  final Future<void> Function() onNotice;
  final Future<void> Function(bool ready)? onConnectionChanged;
}

/// 一个账户在当前 isolate 内唯一的前台实时通道。聊天 Tab、私聊页和群聊页只 / The only front-end real-time channel of an account in the current isolate. Chat Tab, private chat page and group chat page only
/// 增减监听者，不再各自创建 WebSocket；物理断线由本通道退避重连。 / Increase or decrease the number of listeners, and no longer create WebSocket separately; physical disconnection will be reconnected by this channel.
class _ChatRealtimeHub {
  _ChatRealtimeHub(this.account);

  final ChatRuntimeAccount account;
  final Set<_ChatRealtimeListener> listeners = <_ChatRealtimeListener>{};
  Future<bool>? connecting;
  Future<int>? outgoing;
  bool outgoingRequested = false;
  bool noticeRequested = false;
  Future<void>? notice;
  Future<void> Function()? stopPhysical;
  ChatServiceTransport? transport;
  Timer? reconnectTimer;
  int reconnectAttempt = 0;
  String? diagnosticCode;
  bool closed = false;
}

class _ChatRealtimePhysical {
  const _ChatRealtimePhysical({required this.stop, required this.transport});

  final Future<void> Function() stop;
  final ChatServiceTransport transport;
}

/// FlutterFire Android 后台消息运行在独立 Dart isolate，静态集合无法跨 / FlutterFire Android background messages run on independent Dart isolate, and static collections cannot cross
/// isolate 阻止擦除后晚写。因此用 Documents 根目录直属 marker + lease / Isolate prevents writing late after erasing. Therefore, use Documents root directory directly under marker + lease
/// 双检协议协调：后台任务全程持有独占创建的 lease，擦除先落盘 / Double inspection agreement coordination: the background task holds the lease created exclusively throughout the whole process, and erases the first to fall.
/// marker，再等待当前进程的全部 lease 消失。 / Marker, and then wait for all the leases of the current process to disappear.
class _ChatCrossIsolateCoordinator {
  static const String _pendingMarkerName = '.chat_data_wipe.pending';
  static const String _pendingMarkerPayload = 'pending\n';
  static const String _completeMarkerName = '.chat_data_wipe.complete';
  static const String _completeMarkerPayload = 'complete\n';
  static const String _leasePrefix = '.chat_lease_';
  static const String _leaseSuffix = '.lease';
  static const String _userMutationLeasePrefix = '.chat_user_';
  static const String _userMutationLeaseSuffix = '.mutation_lease';
  static const String _userMutationStaleSuffix = '.stale';
  static const String _startupBarrierName = '.chat_startup.barrier';
  static const Duration _leaseDrainTimeout = Duration(seconds: 5);
  static const Duration _leasePollInterval = Duration(milliseconds: 20);
  static const Duration _leaseStaleAfter = Duration(seconds: 30);
  static const Duration _leaseHeartbeatInterval = Duration(seconds: 3);
  static const Duration _userMutationAcquireTimeout = Duration(seconds: 8);
  static const Duration _userMutationStaleAfter = Duration(seconds: 30);
  static const Duration _userMutationHeartbeatInterval = Duration(seconds: 3);
  static final String _userMutationProcessGeneration = _newNonce();
  static final String _backgroundProcessGeneration = _newNonce();

  static String get _currentLeasePrefix => '$_leasePrefix${pid}_';

  static Future<_ChatUserMutationLease> acquireUserMutationLease(
    Directory documentsRoot,
    String userId,
  ) async {
    if (userId.isEmpty) {
      throw StateError('Chat user ID 文件协调键不能为空');
    }
    await _throwIfCurrentProcessWipeRequested(documentsRoot);
    final digest = crypto_hash.sha256.convert(utf8.encode(userId)).toString();
    final leaseFile = _directFile(
      documentsRoot,
      '$_userMutationLeasePrefix$digest$_userMutationLeaseSuffix',
    );
    final deadline = DateTime.now().add(_userMutationAcquireTimeout);
    while (true) {
      final nonce = _newNonce();
      try {
        await leaseFile.create(exclusive: true);
        final owner = _ChatUserLeaseOwner(
          processId: pid,
          processGeneration: _userMutationProcessGeneration,
          nonce: nonce,
        );
        try {
          await leaseFile.writeAsString(owner.encode(), flush: true);
          await _throwIfCurrentProcessWipeRequested(documentsRoot);
          return _ChatUserMutationLease(
            file: leaseFile,
            owner: owner,
            heartbeatInterval: _userMutationHeartbeatInterval,
          );
        } catch (_) {
          await _deleteOwnedUserLeaseFile(leaseFile, owner);
          rethrow;
        }
      } on FileSystemException {
        final type = await FileSystemEntity.type(
          leaseFile.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) {
          rethrow;
        }
        if (type != FileSystemEntityType.file) {
          throw StateError('Chat user ID 文件协调 lease 类型异常');
        }
        if (await _reapExpiredUserMutationLease(leaseFile)) {
          continue;
        }
        if (!DateTime.now().isBefore(deadline)) {
          throw StateError('同一 user ID 的 Chat 文件操作持续占用，请重试');
        }
        await Future<void>.delayed(_leasePollInterval);
      }
    }
  }

  static Future<Directory> resolveDocumentsRoot(
    Future<Directory> Function() provider,
  ) async {
    final root = (await provider()).absolute;
    if (root.path == root.parent.path) {
      throw StateError('Chat 跨 isolate 协调目录不能是文件系统根目录');
    }
    var type = await FileSystemEntity.type(root.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await root.create(recursive: true);
      type = await FileSystemEntity.type(root.path, followLinks: false);
    }
    if (type != FileSystemEntityType.directory) {
      throw StateError('Chat 跨 isolate 协调目录不是真实目录');
    }
    return root;
  }

  static Future<_ChatCrossIsolateLease> acquireBackgroundLease(
    Directory documentsRoot,
  ) async {
    final deadline = DateTime.now().add(_leaseDrainTimeout);
    while (true) {
      await _waitForStartupBarrier(documentsRoot, deadline: deadline);
      await _removeArtifactsFromOtherProcesses(documentsRoot);
      await _throwIfCurrentProcessWipeRequested(documentsRoot);

      final nonce = _newNonce();
      final leaseFile = _directFile(
        documentsRoot,
        '$_currentLeasePrefix$nonce$_leaseSuffix',
      );
      final owner = _ChatUserLeaseOwner(
        processId: pid,
        processGeneration: _backgroundProcessGeneration,
        nonce: nonce,
      );
      try {
        await leaseFile.create(exclusive: true);
        await leaseFile.writeAsString(owner.encode(), flush: true);
        // 二次检查封住“首检后、lease 创建前”的 startup/wipe 竞态窗口。 / The second check closes the startup/wipe race between the initial check and lease creation.
        if (await _hasStartupBarrier(documentsRoot)) {
          await _deleteOwnedLeaseFile(leaseFile, owner);
          if (!DateTime.now().isBefore(deadline)) {
            throw StateError('Chat 启动预检持续占用，后台任务拒绝进入');
          }
          continue;
        }
        await _throwIfCurrentProcessWipeRequested(documentsRoot);
        return _ChatCrossIsolateLease(
          file: leaseFile,
          owner: owner,
          heartbeatInterval: _leaseHeartbeatInterval,
        );
      } catch (_) {
        await _deleteOwnedLeaseFile(leaseFile, owner, allowMissing: true);
        rethrow;
      }
    }
  }

  static Future<void> ensureWipePending(Directory documentsRoot) async {
    await _removeArtifactsFromOtherProcesses(
      documentsRoot,
      removeStagedComplete: true,
    );
    final marker = _directFile(documentsRoot, _pendingMarkerName);
    final type = await FileSystemEntity.type(marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      try {
        await marker.create(exclusive: true);
      } on FileSystemException {
        // 另一个当前进程擦除调用可能已经创建，下面按真实类型验真。 / Another current process erase call may have been created. The following is verified by the real type.
      }
    }
    if (await FileSystemEntity.type(marker.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw StateError('本机数据擦除 pending marker 不是真实文件');
    }
    // 文件存在就是 fail-closed pending 状态；固定载荷 + flush 让目录项 / The existence of the file is the fail-closed pending state; the fixed load + flush makes the directory item
    // 与 inode 在平台存储清理前尽快落盘，崩溃后仍可无鉴权恢复。 / With inode, it will be closed as soon as possible before the platform storage is cleaned up, and it can still be restored without authentication after the crash.
    final handle = await marker.open(mode: FileMode.write);
    try {
      await handle.writeString(_pendingMarkerPayload);
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  static Future<void> drainBackgroundLeases(Directory documentsRoot) async {
    final deadline = DateTime.now().add(_leaseDrainTimeout);
    while (await _hasCurrentProcessLease(documentsRoot)) {
      if (!DateTime.now().isBefore(deadline)) {
        throw StateError('Chat 后台 isolate 未在有界时间内收口');
      }
      await Future<void>.delayed(_leasePollInterval);
    }
  }

  static Future<void> _drainAllBackgroundLeases(Directory documentsRoot) async {
    final deadline = DateTime.now().add(_leaseDrainTimeout);
    while (await _hasLiveBackgroundLease(documentsRoot)) {
      if (!DateTime.now().isBefore(deadline)) {
        throw StateError('Chat 后台 isolate 未在启动预检前有界收口');
      }
      await Future<void>.delayed(_leasePollInterval);
    }
  }

  static Future<bool> _hasLiveBackgroundLease(Directory documentsRoot) async {
    await for (final entity in documentsRoot.list(followLinks: false)) {
      final name = _basename(entity.path);
      if (!name.startsWith(_leasePrefix) || !name.endsWith(_leaseSuffix)) {
        continue;
      }
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type != FileSystemEntityType.file) {
        throw StateError('Chat 后台 lease 类型异常');
      }
      if (!await _reapExpiredOwnedLease(
        File(entity.path),
        allowSameProcess: false,
      )) {
        return true;
      }
    }
    return false;
  }

  static Future<void> beginWipe(Directory documentsRoot) async {
    await ensureWipePending(documentsRoot);
    await drainBackgroundLeases(documentsRoot);
  }

  static Future<void> resetForTest(
    Future<Directory> Function() provider,
  ) async {
    final root = await resolveDocumentsRoot(provider);
    await for (final entity in root.list(followLinks: false)) {
      final name = _basename(entity.path);
      if (name == _pendingMarkerName ||
          name == _completeMarkerName ||
          name == _startupBarrierName ||
          name.startsWith('.$_completeMarkerName.') ||
          (name.startsWith(_leasePrefix) && name.endsWith(_leaseSuffix)) ||
          (name.startsWith(_userMutationLeasePrefix) &&
              (name.endsWith(_userMutationLeaseSuffix) ||
                  name.endsWith(_userMutationStaleSuffix)))) {
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.file ||
            type == FileSystemEntityType.link) {
          try {
            await entity.delete();
          } on FileSystemException {
            // 并发 finally 已经删除即等价于 reset 成功。 / If a concurrent finally block has already deleted it, that is equivalent to a successful reset.
          }
        }
      }
    }
  }

  /// 启动预检持有 Documents 直属 barrier：新后台任务在建 lease 前后双检，已有 / Start the pre-inspection to hold Documents directly under the barrier: the new background task is under construction lease before and after double inspection, already
  /// 后台任务必须先收口；只有确认无生产者后才清上一进程 user ID artifact。 / The background task must be closed first; only after confirming that there is no producer can the user ID artifact of the previous process be cleared.
  static Future<T> runStartupPreflight<T>(
    Directory documentsRoot,
    Future<T> Function() operation,
  ) async {
    final barrier = await _acquireStartupBarrier(documentsRoot);
    try {
      await _drainAllBackgroundLeases(documentsRoot);
      await _clearUserMutationLeasesWhileStartupBarrierHeld(documentsRoot);
      return await operation();
    } finally {
      await barrier.release();
    }
  }

  static Future<void> _clearUserMutationLeasesWhileStartupBarrierHeld(
    Directory documentsRoot,
  ) async {
    final activePattern = RegExp(
      '^${RegExp.escape(_userMutationLeasePrefix)}[0-9a-f]{64}'
      '${RegExp.escape(_userMutationLeaseSuffix)}\$',
    );
    final stalePattern = RegExp(
      '^${RegExp.escape(_userMutationLeasePrefix)}[0-9a-f]{64}'
      '${RegExp.escape(_userMutationLeaseSuffix)}\\.[0-9]+\\.[0-9a-f]+'
      '${RegExp.escape(_userMutationStaleSuffix)}\$',
    );
    await for (final entity in documentsRoot.list(followLinks: false)) {
      final name = _basename(entity.path);
      if (!activePattern.hasMatch(name) && !stalePattern.hasMatch(name)) {
        continue;
      }
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.link) {
        throw StateError('Chat 启动预检发现异常 user ID lease 类型');
      }
      if (type == FileSystemEntityType.file && activePattern.hasMatch(name)) {
        final owner = await _readUserLeaseOwner(File(entity.path));
        if (owner == null) {
          throw StateError('Chat 启动预检发现损坏的 user ID lease owner');
        }
        if (owner.processGeneration == _userMutationProcessGeneration) {
          throw StateError('Chat 启动预检发现当前进程仍持有 user ID lease');
        }
        // 两端产品都没有承载 Chat writer 的第二 OS 进程：Android 未声明 / Neither end of the product carries the second OS process of Chat writer: Android is not declared
        // android:process，iOS 也没有运行本协调器的 App Extension。main 又在注册 / Android:process, iOS does not run the App Extension of this coordinator. Main is registering again
        // 后台入口和构造 ChatRuntime 前执行本预检，因此不同 PID，或 PID 被系统复用但 / This pre-inspection is performed before the background entrance and construction of ChatRuntime, so different PIDs, or PIDs are reused by the system but
        // generation 不同的合法 lease，只可能属于已经退出的上一应用进程。这里按 owner / Generation different legal leases can only belong to the previous application process that has been exited. Here by owner
        // 二次验真后原子退役，不能复用运行态“30 秒判旧”规则把覆盖安装锁死在启动页。 / Verify it again before atomically retiring it. Do not reuse the runtime's 30-second stale rule, which could trap an installation over an existing version on the startup page.
        await _retireStartupOrphanUserMutationLease(File(entity.path), owner);
        continue;
      }
      await entity.delete();
    }
  }

  static Future<bool> _hasStartupBarrier(Directory documentsRoot) async {
    final barrier = _directFile(documentsRoot, _startupBarrierName);
    final type = await FileSystemEntity.type(barrier.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return false;
    }
    if (type != FileSystemEntityType.file) {
      throw StateError('Chat 启动 barrier 类型异常');
    }
    return true;
  }

  static Future<void> _waitForStartupBarrier(
    Directory documentsRoot, {
    required DateTime deadline,
  }) async {
    while (await _hasStartupBarrier(documentsRoot)) {
      if (!DateTime.now().isBefore(deadline)) {
        throw StateError('Chat 启动预检持续占用');
      }
      await Future<void>.delayed(_leasePollInterval);
    }
  }

  static Future<_ChatCrossIsolateLease> _acquireStartupBarrier(
    Directory documentsRoot,
  ) async {
    final file = _directFile(documentsRoot, _startupBarrierName);
    final deadline = DateTime.now().add(_leaseDrainTimeout);
    while (true) {
      final owner = _ChatUserLeaseOwner(
        processId: pid,
        processGeneration: _backgroundProcessGeneration,
        nonce: _newNonce(),
      );
      try {
        await file.create(exclusive: true);
        await file.writeAsString(owner.encode(), flush: true);
        return _ChatCrossIsolateLease(
          file: file,
          owner: owner,
          heartbeatInterval: _leaseHeartbeatInterval,
        );
      } on FileSystemException {
        if (await _reapExpiredOwnedLease(file, allowSameProcess: false)) {
          continue;
        }
        if (!DateTime.now().isBefore(deadline)) {
          throw StateError('Chat 启动 barrier 被其它预检持续占用');
        }
        await Future<void>.delayed(_leasePollInterval);
      }
    }
  }

  static Future<void> _throwIfCurrentProcessWipeRequested(
    Directory documentsRoot,
  ) async {
    for (final name in <String>[_pendingMarkerName, _completeMarkerName]) {
      final marker = _directFile(documentsRoot, name);
      final type = await FileSystemEntity.type(marker.path, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        throw StateError('Chat 已进入跨 isolate 擦除终态');
      }
    }
  }

  static Future<ChatPersistentWipeState> readPersistentWipeState(
    Directory documentsRoot,
  ) async {
    final pending = _directFile(documentsRoot, _pendingMarkerName);
    final complete = _directFile(documentsRoot, _completeMarkerName);
    final completeType = await FileSystemEntity.type(
      complete.path,
      followLinks: false,
    );
    if (completeType == FileSystemEntityType.file) {
      try {
        if (await complete.readAsString() == _completeMarkerPayload) {
          return ChatPersistentWipeState.complete;
        }
      } catch (_) {
        return ChatPersistentWipeState.pending;
      }
    } else if (completeType != FileSystemEntityType.notFound) {
      return ChatPersistentWipeState.pending;
    }
    final pendingType = await FileSystemEntity.type(
      pending.path,
      followLinks: false,
    );
    return pendingType == FileSystemEntityType.notFound
        ? ChatPersistentWipeState.none
        : ChatPersistentWipeState.pending;
  }

  static Future<void> markWipeComplete(Directory documentsRoot) async {
    final state = await readPersistentWipeState(documentsRoot);
    if (state == ChatPersistentWipeState.none) {
      throw StateError('缺少 pending marker，禁止标记数据擦除完成');
    }
    if (state == ChatPersistentWipeState.complete) {
      return;
    }

    final complete = _directFile(documentsRoot, _completeMarkerName);
    final nonce = List<int>.generate(
      16,
      (_) => Random.secure().nextInt(256),
    ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    final staged = _directFile(
      documentsRoot,
      '.$_completeMarkerName.$pid.$nonce',
    );
    try {
      await staged.create(exclusive: true);
      final handle = await staged.open(mode: FileMode.write);
      try {
        await handle.writeString(_completeMarkerPayload);
        await handle.flush();
      } finally {
        await handle.close();
      }
      if (await FileSystemEntity.type(complete.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('数据擦除 complete marker 目标已被占用');
      }
      await staged.rename(complete.path);
    } finally {
      if (await FileSystemEntity.type(staged.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await staged.delete();
      }
    }
  }

  static Future<void> clearCompletedWipe(Directory documentsRoot) async {
    if (await readPersistentWipeState(documentsRoot) !=
        ChatPersistentWipeState.complete) {
      throw StateError('只有已完整擦除的 marker 才允许清理');
    }
    if (await _hasCurrentProcessLease(documentsRoot)) {
      throw StateError('Chat 当前进程仍有未收口 lease，禁止清理擦除门闩');
    }
    final complete = _directFile(documentsRoot, _completeMarkerName);
    final pending = _directFile(documentsRoot, _pendingMarkerName);
    // 先删 complete：中途崩溃会留 pending 并重试擦除，不会误放行。 / Delete complete first: a crash in between leaves pending and causes the wipe to be retried, rather than incorrectly allowing access.
    await complete.delete();
    if (await FileSystemEntity.type(pending.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw StateError('数据擦除 pending marker 类型异常');
    }
    await pending.delete();
    await _removeArtifactsFromOtherProcesses(
      documentsRoot,
      removeStagedComplete: true,
    );
  }

  static Future<bool> _hasCurrentProcessLease(Directory documentsRoot) async {
    await for (final entity in documentsRoot.list(followLinks: false)) {
      final name = _basename(entity.path);
      if (name.startsWith(_leasePrefix) && name.endsWith(_leaseSuffix)) {
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.file) {
          return true;
        }
        if (!await _reapExpiredOwnedLease(
          File(entity.path),
          allowSameProcess: false,
        )) {
          return true;
        }
      }
      if (name.startsWith(_userMutationLeasePrefix) &&
          name.endsWith(_userMutationLeaseSuffix)) {
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.file) {
          return true;
        }
        if (!await _reapExpiredUserMutationLease(File(entity.path))) {
          return true;
        }
      }
    }
    return false;
  }

  static Future<void> _removeArtifactsFromOtherProcesses(
    Directory documentsRoot, {
    bool removeStagedComplete = false,
  }) async {
    await for (final entity in documentsRoot.list(followLinks: false)) {
      final name = _basename(entity.path);
      final isProtocolArtifact =
          (name.startsWith(_leasePrefix) && name.endsWith(_leaseSuffix)) ||
          (removeStagedComplete && name.startsWith('.$_completeMarkerName.'));
      final belongsToCurrentProcess = name.startsWith(_currentLeasePrefix);
      if (!isProtocolArtifact || belongsToCurrentProcess) {
        continue;
      }
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (name.startsWith(_leasePrefix) && name.endsWith(_leaseSuffix)) {
        if (type != FileSystemEntityType.file) {
          throw StateError('Chat 后台 lease 类型异常');
        }
        // 活跃的其它 pid 后台动作只能等待/超时，绝不能因进程号不同直接偷锁。 / Other active pid background actions can only wait/time out, and must not be locked directly because of different process numbers.
        await _reapExpiredOwnedLease(
          File(entity.path),
          allowSameProcess: false,
        );
      } else if (type == FileSystemEntityType.file ||
          type == FileSystemEntityType.link) {
        try {
          await entity.delete();
        } on FileSystemException {
          // 被并发清理时已不存在即可；仍存在时下次协议会继续清理。 / It is sufficient that concurrent cleanup has already removed it; if it still exists, the next protocol run continues cleanup.
        }
      }
    }
  }

  static Future<_ChatUserLeaseOwner?> _readLeaseOwner(File leaseFile) async {
    try {
      return _ChatUserLeaseOwner.decode(await leaseFile.readAsString());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<bool> _reapExpiredOwnedLease(
    File leaseFile, {
    required bool allowSameProcess,
  }) async {
    final firstType = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (firstType == FileSystemEntityType.notFound) {
      return true;
    }
    if (firstType != FileSystemEntityType.file) {
      throw StateError('Chat 跨 isolate lease 类型异常');
    }
    final firstStat = await leaseFile.stat();
    if (DateTime.now().difference(firstStat.modified) <= _leaseStaleAfter) {
      return false;
    }
    final firstOwner = await _readLeaseOwner(leaseFile);
    if (firstOwner == null ||
        (!allowSameProcess && firstOwner.processId == pid)) {
      return false;
    }
    await Future<void>.delayed(_leaseHeartbeatInterval + _leasePollInterval);
    final secondType = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (secondType == FileSystemEntityType.notFound) {
      return true;
    }
    if (secondType != FileSystemEntityType.file) {
      throw StateError('Chat 跨 isolate lease 类型异常');
    }
    final secondStat = await leaseFile.stat();
    final secondOwner = await _readLeaseOwner(leaseFile);
    if (secondOwner?.encode() != firstOwner.encode() ||
        secondStat.modified.millisecondsSinceEpoch !=
            firstStat.modified.millisecondsSinceEpoch ||
        DateTime.now().difference(secondStat.modified) <= _leaseStaleAfter) {
      return false;
    }
    final stale = _directFile(
      leaseFile.parent,
      '${_basename(leaseFile.path)}.$pid.${_newNonce()}.stale',
    );
    try {
      final renamed = await leaseFile.rename(stale.path);
      await renamed.delete();
      return true;
    } on FileSystemException {
      return await FileSystemEntity.type(leaseFile.path, followLinks: false) ==
          FileSystemEntityType.notFound;
    }
  }

  static Future<void> _deleteOwnedLeaseFile(
    File leaseFile,
    _ChatUserLeaseOwner owner, {
    bool allowMissing = false,
  }) async {
    final type = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound && allowMissing) {
      return;
    }
    if (type != FileSystemEntityType.file) {
      throw StateError('Chat 跨 isolate lease 已丢失或类型异常');
    }
    final actual = await _readLeaseOwner(leaseFile);
    if (actual?.encode() != owner.encode()) {
      throw StateError('Chat 跨 isolate lease 所有权已变化');
    }
    await leaseFile.delete();
    if (await FileSystemEntity.type(leaseFile.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Chat 跨 isolate lease 释放失败');
    }
  }

  static Future<bool> _reapExpiredUserMutationLease(File leaseFile) async {
    final firstType = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (firstType == FileSystemEntityType.notFound) {
      return true;
    }
    if (firstType != FileSystemEntityType.file) {
      throw StateError('Chat user ID 文件协调 lease 类型异常');
    }
    final firstStat = await leaseFile.stat();
    if (DateTime.now().difference(firstStat.modified) <=
        _userMutationStaleAfter) {
      return false;
    }
    final firstOwner = await _readUserLeaseOwner(leaseFile);
    // native/OpenMLS 或大文件同步调用可能阻塞 owner isolate 的事件循环超过 stale / native/OpenMLS or large file synchronous call may block owner isolate event loop more than stale
    // 阈值。同一 pid 的任何 lease 都必须视为仍可能存活，运行中绝不偷锁；同 pid / Threshlem. Any lease of the same pid must be regarded as still possible to survive, and never steal lock during operation; the same pid
    // isolate 崩溃残留只在下一次 main 启动 preflight、确认旧动作不存在后清理。 / The isolate crash residue is only cleaned up after the next main starts preflight and confirms that the old action does not exist.
    if (firstOwner?.processId == pid) {
      return false;
    }

    // stale 判定后再跨过一个完整 heartbeat 周期复核，封住 owner 正在续租的竞态。 / After deciding it is stale, wait another full heartbeat interval and check again to close the race with an owner renewing its lease.
    await Future<void>.delayed(
      _userMutationHeartbeatInterval + _leasePollInterval,
    );
    final secondType = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (secondType == FileSystemEntityType.notFound) {
      return true;
    }
    if (secondType != FileSystemEntityType.file) {
      throw StateError('Chat user ID 文件协调 lease 类型异常');
    }
    final secondStat = await leaseFile.stat();
    final secondOwner = await _readUserLeaseOwner(leaseFile);
    if (secondOwner?.encode() != firstOwner?.encode() ||
        secondStat.modified.millisecondsSinceEpoch !=
            firstStat.modified.millisecondsSinceEpoch ||
        DateTime.now().difference(secondStat.modified) <=
            _userMutationStaleAfter) {
      return false;
    }

    final stale = _directFile(
      leaseFile.parent,
      '${_basename(leaseFile.path)}.$pid.${_newNonce()}'
      '$_userMutationStaleSuffix',
    );
    try {
      final renamed = await leaseFile.rename(stale.path);
      await renamed.delete();
      return true;
    } on FileSystemException {
      return await FileSystemEntity.type(leaseFile.path, followLinks: false) ==
          FileSystemEntityType.notFound;
    }
  }

  static Future<void> _retireStartupOrphanUserMutationLease(
    File leaseFile,
    _ChatUserLeaseOwner expectedOwner,
  ) async {
    final type = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      return;
    }
    if (type != FileSystemEntityType.file) {
      throw StateError('Chat 启动预检发现异常 user ID lease 类型');
    }
    final actualOwner = await _readUserLeaseOwner(leaseFile);
    if (actualOwner?.encode() != expectedOwner.encode()) {
      throw StateError('Chat 启动预检期间 user ID lease 所有权已变化');
    }
    if (actualOwner!.processGeneration == _userMutationProcessGeneration) {
      throw StateError('Chat 启动预检拒绝退役当前进程 user ID lease');
    }

    // rename 是退役的原子边界；若进程在 delete 前退出，下一次预检会按 .stale / rename is the atomic retirement boundary. If the process exits before delete, the next preflight handles it as .stale
    // artifact 继续删除，不会把半清理文件重新解释为活跃 lease。 / If the artifact continues to be deleted, the semi-cleaned file will not be reinterpreted as an active lease.
    final stale = _directFile(
      leaseFile.parent,
      '${_basename(leaseFile.path)}.$pid.${_newNonce()}'
      '$_userMutationStaleSuffix',
    );
    try {
      final retired = await leaseFile.rename(stale.path);
      await retired.delete();
    } on FileSystemException {
      if (await FileSystemEntity.type(leaseFile.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return;
      }
      rethrow;
    }
  }

  static Future<_ChatUserLeaseOwner?> _readUserLeaseOwner(
    File leaseFile,
  ) async {
    try {
      return _ChatUserLeaseOwner.decode(await leaseFile.readAsString());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _deleteOwnedUserLeaseFile(
    File leaseFile,
    _ChatUserLeaseOwner owner, {
    bool allowMissing = false,
  }) async {
    final type = await FileSystemEntity.type(
      leaseFile.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound && allowMissing) {
      return;
    }
    if (type != FileSystemEntityType.file) {
      throw StateError('Chat user ID 文件协调 lease 已丢失或类型异常');
    }
    final actual = await _readUserLeaseOwner(leaseFile);
    if (actual?.encode() != owner.encode()) {
      throw StateError('Chat user ID 文件协调 lease 所有权已变化');
    }
    await leaseFile.delete();
    if (await FileSystemEntity.type(leaseFile.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Chat user ID 文件协调 lease 释放失败');
    }
  }

  static File _directFile(Directory root, String name) {
    if (name.contains(Platform.pathSeparator)) {
      throw StateError('Chat 跨 isolate 协调文件名不合法');
    }
    final file = File('${root.path}${Platform.pathSeparator}$name').absolute;
    if (file.parent.path != root.path) {
      throw StateError('Chat 跨 isolate 协调文件越过 Documents 根目录');
    }
    return file;
  }

  static String _basename(String path) =>
      path.split(Platform.pathSeparator).last;
}

class _ChatUserLeaseOwner {
  const _ChatUserLeaseOwner({
    required this.processId,
    required this.processGeneration,
    required this.nonce,
  });

  final int processId;
  final String processGeneration;
  final String nonce;

  String encode() => '$processId\n$processGeneration\n$nonce\n';

  static _ChatUserLeaseOwner? decode(String raw) {
    final lines = raw.split('\n');
    if (lines.length != 4 || lines.last.isNotEmpty) {
      return null;
    }
    final processId = int.tryParse(lines[0]);
    if (processId == null ||
        processId <= 0 ||
        lines[1].isEmpty ||
        lines[2].isEmpty) {
      return null;
    }
    return _ChatUserLeaseOwner(
      processId: processId,
      processGeneration: lines[1],
      nonce: lines[2],
    );
  }
}

class _ChatUserMutationLease {
  _ChatUserMutationLease({
    required File file,
    required _ChatUserLeaseOwner owner,
    required Duration heartbeatInterval,
  }) : _file = file,
       _owner = owner {
    _heartbeat = Timer.periodic(heartbeatInterval, (_) => _scheduleHeartbeat());
  }

  final File _file;
  final _ChatUserLeaseOwner _owner;
  late final Timer _heartbeat;
  Future<void> _heartbeatTail = Future<void>.value();
  Object? _heartbeatError;
  StackTrace? _heartbeatStackTrace;
  bool _released = false;

  void _scheduleHeartbeat() {
    if (_released || _heartbeatError != null) {
      return;
    }
    _heartbeatTail = _heartbeatTail
        .then<void>((_) async {
          if (_released || _heartbeatError != null) {
            return;
          }
          final actual = await _ChatCrossIsolateCoordinator._readUserLeaseOwner(
            _file,
          );
          if (actual?.encode() != _owner.encode()) {
            throw StateError('Chat user ID 文件协调 lease 所有权已变化');
          }
          await _file.setLastModified(DateTime.now());
        })
        .catchError((Object error, StackTrace stackTrace) {
          _heartbeatError = error;
          _heartbeatStackTrace = stackTrace;
        });
  }

  Future<void> validateHealthy() async {
    await _heartbeatTail;
    final error = _heartbeatError;
    if (error != null) {
      Error.throwWithStackTrace(
        error,
        _heartbeatStackTrace ?? StackTrace.current,
      );
    }
    final actual = await _ChatCrossIsolateCoordinator._readUserLeaseOwner(
      _file,
    );
    if (actual?.encode() != _owner.encode()) {
      throw StateError('Chat user ID 文件协调 lease 所有权已变化');
    }
  }

  Future<void> release() async {
    if (_released) {
      return;
    }
    _heartbeat.cancel();
    await _heartbeatTail;
    Object? healthError = _heartbeatError;
    StackTrace? healthStackTrace = _heartbeatStackTrace;
    try {
      await _ChatCrossIsolateCoordinator._deleteOwnedUserLeaseFile(
        _file,
        _owner,
      );
      _released = true;
    } catch (error, stackTrace) {
      healthError ??= error;
      healthStackTrace ??= stackTrace;
    }
    if (healthError != null) {
      Error.throwWithStackTrace(
        healthError,
        healthStackTrace ?? StackTrace.current,
      );
    }
  }
}

class _ChatUserMutationGate {
  final _tails = <String, ({Future<void> done, String? trace})>{};
  static int _sequence = 0;

  Future<T> run<T>(
    String userId,
    Future<T> Function() action, {
    String? operation,
    String? timingReference,
  }) {
    final previous = _tails[userId];
    final trace = operation != null && AppLog.diagnosticsEnabled
        ? 'gate:${DateTime.now().microsecondsSinceEpoch}:${++_sequence}'
        : null;
    final wait = trace == null ? null : (Stopwatch()..start());
    if (trace != null) {
      // dispatch_ref 关联直接前驱，pending_ref 关联发起等待的消息。
      chatMessageTrace(
        trace,
        'user_gate_queued_$operation',
        'ok',
        dispatchId: previous?.trace,
        pendingId: timingReference,
        elapsedMicros: 0,
      );
    }
    final completer = Completer<T>();
    final tail = (
      done: completer.future.then<void>((_) {}, onError: (_) {}),
      trace: trace,
    );
    _tails[userId] = tail;

    unawaited(() async {
      Stopwatch? hold;
      void finish(String code) {
        if (trace == null) return;
        chatMessageTrace(
          trace,
          'user_gate_exited_$operation',
          code,
          elapsedMicros: hold!.elapsedMicroseconds,
        );
      }
      try {
        try {
          await previous?.done;
        } catch (_) {
          // 前一操作失败不能毒化同一 user ID 的后续本地队列。 / If the previous operation fails, the subsequent local queue of the same user ID cannot be poisoned.
        }
        if (trace != null) {
          hold = Stopwatch()..start();
          chatMessageTrace(
            trace,
            'user_gate_entered_$operation',
            'ok',
            elapsedMicros: wait!.elapsedMicroseconds,
          );
        }
        final value = await action();
        finish('ok');
        completer.complete(value);
      } catch (error, stackTrace) {
        if (hold != null) finish(chatDiagnosticCode(error));
        completer.completeError(error, stackTrace);
      } finally {
        if (identical(_tails[userId]?.done, tail.done)) {
          final _ = _tails.remove(userId);
        }
      }
    }());
    return completer.future;
  }
}

class _ChatUserLeaseScope {
  _ChatUserLeaseScope(this.userId, this.bindingToken);

  final String userId;
  final ChatBindingFenceToken? bindingToken;
  bool _active = true;
  final Set<Future<void>> _nestedOperations = <Future<void>>{};

  bool get isActive => _active;

  Future<T> track<T>(Future<T> operation) {
    final drained = operation.then<void>((_) {}, onError: (_) {});
    _nestedOperations.add(drained);
    drained.whenComplete(() => _nestedOperations.remove(drained));
    return operation;
  }

  void stopAccepting() => _active = false;

  Future<void> drain() async {
    while (_nestedOperations.isNotEmpty) {
      await Future.wait<void>(_nestedOperations.toList(growable: false));
    }
  }
}

/// 把每一次 OpenMLS 状态读写都绑定到创建上下文时捕获的持久 fence。 / Bind every OpenMLS state read and write to the persistent fence captured when creating the context.
///
/// Runtime 的上层流程仍会把“密码学状态推进 + Isar 最终 CAS”包在同一 user ID lease / The upper process of Runtime will still put the "cryptographic state advancement + Isar final CAS" package in the same user ID lease.
/// 内；本代理是最后一道边界，避免后来新增的直接 crypto 调用绕过跨 isolate 协调。 / Inside; this agent is the last boundary, which avoids the later added direct crypto call bypassing cross-isolate coordination.
class _ChatBindingFencedMlsCrypto
    implements MlsGroupCrypto, MlsPersistentCrypto, MlsCommitControl {
  const _ChatBindingFencedMlsCrypto({
    required ChatRuntime runtime,
    required ChatBindingFenceToken bindingToken,
    required MlsGroupCrypto delegate,
  }) : _runtime = runtime,
       _bindingToken = bindingToken,
       _delegate = delegate;

  final ChatRuntime _runtime;
  final ChatBindingFenceToken _bindingToken;
  final MlsGroupCrypto _delegate;
  static final Object _messageGuardZoneKey = Object();

  Future<T> _run<T>(
    Future<T> Function() operation, {
    bool verifyTree = true,
    String gateOperation = 'mls',
  }) =>
      _runtime._runBindingFileMutation(
        _bindingToken,
        operation,
        verifyTree: verifyTree,
        gateOperation: gateOperation,
      );

  @override
  Future<T> withMessage<T>(String messageId, Future<T> Function() operation) =>
      runZoned(
        () => _delegate.withMessage(messageId, operation),
        zoneValues: {_messageGuardZoneKey: messageId},
      );
  @override
  Future<void> acknowledgeMessage(String messageId) =>
      _run(() => _delegate.acknowledgeMessage(messageId));
  @override
  Future<List<Map<String, dynamic>>> pendingMessageResults(String? messageId) =>
      _run(() => _delegate.pendingMessageResults(messageId),
          verifyTree: false, gateOperation: 'mls_pending');

  @override
  Future<void> finishCommit(String operationId, {required bool accepted}) =>
      _run(
        () => (_delegate as MlsCommitControl).finishCommit(
          operationId,
          accepted: accepted,
        ),
      );

  void dispose() {
    final delegate = _delegate;
    if (delegate is MlsCrypto) {
      delegate.dispose();
    }
  }

  @override
  Future<MlsKeyPackage> createKeyPackage(
    ChatDevice identity, {
    bool lastResort = true,
  }) =>
      _run(() => _delegate.createKeyPackage(identity, lastResort: lastResort));

  @override
  Future<GroupCreated> createGroup(String groupId) =>
      _run(() => _delegate.createGroup(groupId));

  @override
  Future<GroupCommitBundle> addMembers(
    String groupId,
    List<MlsKeyPackage> keyPackages,
  ) => _run(() => _delegate.addMembers(groupId, keyPackages));

  @override
  Future<GroupCommitBundle> removeMembers(
    String groupId,
    List<String> memberIdentities,
  ) => _run(() => _delegate.removeMembers(groupId, memberIdentities));

  @override
  Future<MlsWireMessage> groupCreateMessage(
    String groupId,
    List<int> plaintext,
  ) => _run(() async {
    // 正常聊天媒体控制的名册复核与密文生成在同一当前绑定短屏障内。 / The roster review and ciphertext of normal chat media control are generated within the same current binding short barrier.
    // 附件二进制块归独立组，不能把其头部当作普通聊天载荷解析。 / The attached binary block belongs to an independent group, and its head cannot be parsed as an ordinary chat load.
    if (!groupId.startsWith('attachment:')) {
      ChatContent? content;
      try {
        content = ChatPayloadCodec.decode(utf8.decode(plaintext));
      } on FormatException {
        // 非聊天载荷不进入媒体控制名册检查，协议处理仍由OpenMLS负责。 / Non-chat loads do not enter the media control roster check, and OpenMLS is still responsible for the protocol processing.
      }
      if (content?.isMedia == true) {
        final id = Zone.current[_messageGuardZoneKey] as String?;
        if (id == null) {
          throw StateError('附件控制缺少事务标识');
        }
        final saved = await _delegate.pendingMessageResults(id);
        if (saved.any(
          (r) => (r['result'] as Map)['application_wire_hex'] is String,
        )) {
          return _delegate.groupCreateMessage(groupId, plaintext);
        }
        final state = await _delegate.groupState(groupId);
        if (state.epoch != content!.attachmentChatEpoch ||
            !_attachmentRosterMatches(content, state.memberIdentities)) {
          throw const _AttachmentAudienceChanged();
        }
      }
    }
    return _delegate.groupCreateMessage(groupId, plaintext);
  });

  @override
  Future<GroupInbound> groupProcess(MlsWireMessage wire) => _run(() async {
    final id = Zone.current[_messageGuardZoneKey] as String?;
    if (id == null || !AppLog.diagnosticsEnabled) {
      return _delegate.groupProcess(wire);
    }
    final timer = Stopwatch()..start();
    var code = 'ok';
    try {
      final inbound = await _delegate.groupProcess(wire);
      if (inbound.status == GroupProcessStatus.outOfOrder) code = 'out_of_order';
      return inbound;
    } catch (error) {
      code = chatDiagnosticCode(error);
      rethrow;
    } finally {
      chatMessageTrace(id, 'inbound_mls', code,
          elapsedMicros: timer.elapsedMicroseconds);
    }
  }, gateOperation: 'mls_receive');

  @override
  Future<GroupState> groupState(String groupId) =>
      _run(() => _delegate.groupState(groupId),
          verifyTree: false, gateOperation: 'mls_group_state');
}

class _ChatCrossIsolateLease {
  _ChatCrossIsolateLease({
    required File file,
    required _ChatUserLeaseOwner owner,
    required Duration heartbeatInterval,
  }) : _file = file,
       _owner = owner {
    _heartbeat = Timer.periodic(heartbeatInterval, (_) => _scheduleHeartbeat());
  }

  final File _file;
  final _ChatUserLeaseOwner _owner;
  late final Timer _heartbeat;
  Future<void> _heartbeatTail = Future<void>.value();
  Object? _heartbeatError;
  StackTrace? _heartbeatStackTrace;
  bool _released = false;

  void _scheduleHeartbeat() {
    if (_released || _heartbeatError != null) {
      return;
    }
    _heartbeatTail = _heartbeatTail
        .then<void>((_) async {
          if (_released || _heartbeatError != null) {
            return;
          }
          final actual = await _ChatCrossIsolateCoordinator._readLeaseOwner(
            _file,
          );
          if (actual?.encode() != _owner.encode()) {
            throw StateError('Chat 跨 isolate lease 所有权已变化');
          }
          await _file.setLastModified(DateTime.now());
        })
        .catchError((Object error, StackTrace stackTrace) {
          _heartbeatError = error;
          _heartbeatStackTrace = stackTrace;
        });
  }

  Future<void> release() async {
    if (_released) {
      return;
    }
    _heartbeat.cancel();
    await _heartbeatTail;
    Object? error = _heartbeatError;
    StackTrace? stackTrace = _heartbeatStackTrace;
    try {
      await _ChatCrossIsolateCoordinator._deleteOwnedLeaseFile(_file, _owner);
      _released = true;
    } catch (caught, caughtStackTrace) {
      error ??= caught;
      stackTrace ??= caughtStackTrace;
    }
    if (error != null) {
      Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
    }
  }
}

enum _KeyPackageRefresh { idle, pending, publishing }

class ChatFilePickerException implements Exception {
  const ChatFilePickerException(this.code);
  final String code;
}

class ChatRuntimeAccountContext {
  ChatRuntimeAccountContext({
    required this.account,
    required this.bindingToken,
    required this.deviceId,
    required this.localKeyPackage,
    this.stateStore,
    required this.crypto,
    required this.transport,
  });

  final ChatRuntimeAccount account;
  final ChatBindingFenceToken bindingToken;
  final String deviceId;
  final MlsKeyPackage localKeyPackage;
  final MlsStateStore? stateStore;
  final MlsGroupCrypto crypto;
  final ChatServiceTransport transport;
  _KeyPackageRefresh _keyPackageRefresh = _KeyPackageRefresh.idle;
  bool _pushRegistrationScheduled = false;
  final Map<String, List<int>> _groupBindings = {};
  final Set<String> _checkedDirectDevices = {};
  ({
    String conversationId,
    Future<void> Function() connection,
    Future<({GroupState state, List<MlsKeyPackage> packages})?> result,
  })? _directPreload;
  final _acknowledgedVoices = <(String, String)>{};
  int _directDeviceCheckGeneration = 0;
  final _keyPackageRequests =
      <(String, String?, int), Future<List<MlsKeyPackage>>>{};
  late final _RetryableAsyncDisposer _disposer = _RetryableAsyncDisposer(
    _dispose,
  );

  /// 当前绑定失效后关闭网络和MLS运行上下文，保留永久设备身份。 / After the current binding fails, turn off the network and MLS running context to retain the permanent device identity.
  Future<void> dispose() => _disposer.dispose();

  Future<void> _dispose() async {
    // 先停止会产生新附件/网络回调的资源并等待其 tail，再释放MLS运行资源；禁止 / First stop the resources that generate new attachments/network callbacks and wait for their tail, and then release MLS running resources; prohibit
    // 正在执行的回调观察到已 dispose 的 crypto/stateStore。 / The execution callback observes the crypto/stateStore that has been disposed.
    await transport.dispose();
    final currentCrypto = crypto;
    if (currentCrypto is _ChatBindingFencedMlsCrypto) {
      currentCrypto.dispose();
    } else if (currentCrypto is MlsCrypto) {
      currentCrypto.dispose();
    }
  }

  ChatDevice get identity =>
      ChatDevice(userId: account.userId, deviceId: deviceId);
}

/// 前台常驻只持有账户、设备标识、会话与WSS传输，不打开ChatIsar或MLS。 / The front desk only holds the account, device identification, session and WSS transmission, and does not open ChatIsar or MLS.
class _ChatSignalContext {
  const _ChatSignalContext({
    required this.account,
    required this.identity,
    required this.transport,
  });

  final ChatRuntimeAccount account;
  final ChatDevice identity;
  final ChatServiceTransport transport;
}

/// App用户 Chat 运行态编排服务。 / App user Chat running state arrangement service.
///
/// 页面层不直接操作 OpenMLS、聊天服务模块瞬时转发、近场通道和 Isar。 / The page layer does not directly operate OpenMLS, chat service module instantaneous forwarding, near-field channel and Isar.
/// 读取App账户事实，先离线准备聊天自有MLS身份，再建立聊天连接。 / Read the facts of the App account, first prepare to chat offline and have your own MLS identity, and then establish a chat connection.
/// 连接时请求App短期服务凭证，本地文件由聊天模块自己的系统保护存储承载。 / When connecting, request the App short-term service certificate, and the local file is carried by the chat module's own system protection storage.
class ChatRuntime {
  ChatRuntime({
    this.accountSecurity,
    this.currentUserContext,
    this.squareSessionProvider,
    this.subscriptionService,
    ChatPushService? pushService,
    AppPushService? appPushService,
    Future<AppPushToken> Function()? pushTokenProvider,
    this.onClosing,
    ChatStore? store,
    SharedPreferences? preferences,
    MlsStateStoreFactory? stateStoreFactory,
    MlsGroupCrypto Function(ChatDevice identity, MlsStateStore stateStore)?
    cryptoFactory,
    Future<Directory> Function()? documentsDirectoryProvider,
    ChatServiceTransportFactory? transportFactory,
    bool receiveOnly = false,
    @visibleForTesting bool debugUseIndependentUserMutationGate = false,
  }) : _pushService =
           pushService ??
           ChatPushService(
             appPushService: appPushService,
             tokenProvider: pushTokenProvider,
           ),
       _store = store ?? ChatStore(),
       _preferences = preferences,
       _appPushService = appPushService,
       _stateStoreFactory = stateStoreFactory,
       _cryptoFactory = cryptoFactory,
       _transportFactory =
           transportFactory ??
           (({
             required ChatDevice identity,
             required ChatAccessProvider accessProvider,
           }) => ChatConnection(
             identity: identity,
             accessProvider: accessProvider,
           )),
       _receiveOnly = receiveOnly,
       _userMutationGate = debugUseIndependentUserMutationGate
           ? _ChatUserMutationGate()
           : _sharedUserMutationGate,
       _documentsDirectoryProvider =
           documentsDirectoryProvider ??
           SystemProtectedStorage.chatDataDirectory {
    if ((stateStoreFactory != null || cryptoFactory != null) &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('MLS存储与密码替身仅允许合成测试');
    }
    if (debugUseIndependentUserMutationGate &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许使用独立 Chat user gate');
    }
    if (!Platform.environment.containsKey('FLUTTER_TEST') &&
        (accountSecurity == null ||
            currentUserContext == null ||
            squareSessionProvider == null)) {
      throw ArgumentError('聊天运行时缺少App业务依赖');
    }
    _ensureProcessActive();
    _liveInstances.removeWhere((reference) => reference.target == null);
    _liveInstances.add(WeakReference<ChatRuntime>(this));
  }

  static const _kPushRegistrationPrefix = 'chat.push.registration';
  static const _pushEndpointTtl = Duration(days: 90);
  static const _pushEndpointRefreshSkewMillis = 24 * 60 * 60 * 1000;
  // 单会话只执行五次有界低频重试；之后由现有 WSS 重连、系统唤醒、前台恢复 / A single session only performs five bounded low-frequency retrys; after that, the existing WSS will be reconnected, the system will wake up, and the front-end will be restored.
  // 或下一条发送再次收敛，避免服务故障时无限请求App授权状态。 / Or the next message will converge again to avoid unlimited request for App authorization status when the service fails.
  static const _outboundRetryDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  /// 测试专用：并发提交实时 callback，验证内部仍按提交顺序串行完成。 / Test only: submit concurrent live callbacks and verify that they still complete serially in submission order.
  @visibleForTesting
  static Future<void> debugRunRealtimeCallbacksForTest(
    List<Future<void> Function()> callbacks,
  ) async {
    final session = _ChatRealtimeSession();
    await Future.wait<void>(callbacks.map(session.runCallback));
  }

  /// AppLock 擦除意图是进程级终态：一旦置位，现有和新建 ChatRuntime 都不得再建立 / The AppLock erasure intention is a process-level final state: once it is set, the existing and new ChatRuntimes must not be established again.
  /// 网络、MLS 或文件上下文。正常恢复只能依赖进程重启，禁止在擦除后重新生成目录。 / Network, MLS or file context. Normal recovery can only rely on process restart, and it is forbidden to regenerate the directory after erasing.
  static bool _processWipeRequested = false;
  static Future<void>? _localFileWipeInFlight;
  static final List<WeakReference<ChatRuntime>> _liveInstances =
      <WeakReference<ChatRuntime>>[];

  /// close 失败的 Runtime 必须被强引用到下一次 AppLock 重试；否则 UI 放弃最后一个 / The closed failed Runtime must be forcibly referenced to the next AppLock retry; otherwise, the UI will give up the last one.
  /// 引用后 GC 会让 WeakReference 消失，仍存活的 native/socket 生产者可能被漏关。 / After reference, GC will make WeakReference disappear, and the surviving native/socket producer may be missed.
  static final Set<ChatRuntime> _instancesPendingClose = <ChatRuntime>{};
  static final Set<Future<void>> _processOperations = <Future<void>>{};
  static final _ChatUserMutationGate _sharedUserMutationGate =
      _ChatUserMutationGate();
  static final Object _userMutationZoneKey = Object();

  bool _closed = false;
  final Set<Future<void>> _contextDisposals = <Future<void>>{};
  final Set<ChatRuntimeAccountContext> _contextsPendingDisposal =
      <ChatRuntimeAccountContext>{};
  final Set<Future<void>> _fileMutations = <Future<void>>{};
  final Set<Future<void>> _runtimeOperations = <Future<void>>{};
  final Set<Future<ChatRuntimeAccountContext>>
  _readyFlightsPendingInvalidation = <Future<ChatRuntimeAccountContext>>{};
  final Set<_ChatRealtimeSession> _realtimeSessions = <_ChatRealtimeSession>{};
  final Map<String, _ChatRealtimeHub> _realtimeHubs =
      <String, _ChatRealtimeHub>{};
  StreamSubscription<bool>? _realtimeNetwork;
  final _reconnectRandom = Random();
  _RetryableAsyncDisposer? _debugContextDisposerForTest;

  final AccountSecurityService? accountSecurity;
  final CurrentUserContext? currentUserContext;
  final SquareSessionProvider? squareSessionProvider;
  final SubscriptionService? subscriptionService;
  final ChatPushService _pushService;
  final AppPushService? _appPushService;
  ({String accountId, AndroidPushRegistration registration})?
  _androidPushRegistration;
  final void Function()? onClosing;

  ChatPushService get push => _pushService;
  ChatMediaLimits get mediaLimits => const ChatMediaLimits();

  Future<void> prepareAttachmentForUser({
    required String userId,
    required String accountId,
  }) async {
    await _attachmentStage(null, 'picker_authorization', () async {
      final account = await _readAccount(expectedAccountId: accountId);
      if (account.userId != userId) {
        throw const SquareApiException(
          '当前公民会话不可用',
          errorCode: 'invalid_session',
        );
      }
      if (!await _prepareAttachmentAuthorization(account, allowRefresh: true)) {
        throw const SquareApiException(
          '发送附件的会员资格不可用',
          errorCode: 'attachment_authorization_unavailable',
        );
      }
    });
  }

  Future<ChatPickedFile?> pickAttachmentForUser({
    required String userId,
    required String accountId,
    required bool Function() isCurrent,
  }) => AppLog.withChatPicker(() async {
    await prepareAttachmentForUser(userId: userId, accountId: accountId);
    if (!isCurrent()) return null;
    final timer = Stopwatch()..start();
    var code = 'ok';
    try {
      final file = await const ChatAttachmentPlatform().pickFile(
        maxBytes: mediaLimits.limitForKind(ChatMessageKind.file),
      );
      if (file == null) code = 'picker_cancelled';
      return file;
    } catch (error, stack) {
      code = switch (error) {
        PlatformException(:final code)
            when RegExp(r'^[a-z][a-z0-9_]{0,63}$').hasMatch(code) => code,
        PlatformException() => 'file_picker_failed',
        FormatException() => 'file_picker_invalid',
        _ => chatDiagnosticCode(error),
      };
      Error.throwWithStackTrace(ChatFilePickerException(code), stack);
    } finally {
      AppLog.chatPicker(
        'attachment_picker_result',
        code: code,
        elapsedMicros: timer.elapsedMicroseconds,
      );
    }
  });

  Future<bool> canSend(String userId) async {
    final session = await squareSessionProvider!.ensureChatSession();
    return session != null && session.cidNumber == userId && session.isUsable;
  }

  Future<bool> prepareAttachment(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
  }) async {
    final cached = await MembershipAccess.cachedAttachmentAuthorized(
      user: account.userIdentity,
      accountId: account.accountId,
      expectedDeviceId: expectedDeviceId,
    );
    if (!allowRefresh || cached) return cached;
    final session = await squareSessionProvider!.ensureChatSession();
    if (session == null ||
        session.cidNumber != account.userId ||
        session.accountId != account.accountId ||
        session.userIdentity != account.userIdentity ||
        (expectedDeviceId != null && session.deviceId != expectedDeviceId)) {
      throw const SquareApiException(
        '附件会话与当前账户或设备不一致',
        statusCode: 401,
        errorCode: 'invalid_session',
      );
    }
    await session.validateCurrent();
    await MembershipAccess.prepareAttachment(
      session,
      service: subscriptionService,
    );
    await session.validateCurrent();
    return true;
  }

  Future<ChatRuntimeAccount?> currentAccount({
    String? expectedAccountId,
  }) async {
    final generation = accountSecurity!.revision.value;
    final current = await currentUserContext!.resolve();
    if (generation != accountSecurity!.revision.value) {
      throw StateError('聊天身份已变化，请重新进入聊天');
    }
    if (current == null) {
      return null;
    }
    final defaultAccount = current.account;
    if (expectedAccountId != null &&
        defaultAccount.accountId != expectedAccountId) {
      throw StateError('身份账户已切换，请重新进入聊天');
    }
    final binding = current.binding;
    if (binding == null) {
      return null;
    }
    final user = binding.userIdentity;
    if (user == null ||
        !user.isValid ||
        binding.accountId != defaultAccount.accountId) {
      throw StateError('当前用户绑定与默认账户不一致');
    }
    return ChatRuntimeAccount(
      hostIndex: defaultAccount.walletIndex,
      bindingScope: user.genesisHash,
      chainId: user.chainId,
      userId: user.cidNumber,
      accountId: binding.accountId,
      displayName: defaultAccount.name,
    );
  }

  Future<ChatAccess> requestChatAccess({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  }) async {
    final generation = accountSecurity!.revision.value;
    if (identity.userId != account.userId) {
      throw StateError('聊天设备与当前用户不一致');
    }
    final response = await squareSessionProvider!.requestChatAccess(
      deviceId: identity.deviceId,
      expectedUser: account.userIdentity,
      expectedAccountId: account.accountId,
    );
    final wireRoot = await _bindingDirectory(userId: account.userId, accountId: account.accountId);
    if (generation != accountSecurity!.revision.value) {
      throw StateError('聊天身份已变化，请重新进入聊天');
    }
    final access = ChatAccess(
      realtimeUrl: response.realtimeUrl,
      accessToken: response.accessToken,
      expiresAtMillis: response.expiresAt,
      sessions: squareSessionProvider!,
      groupWireCache: Directory('${wireRoot.path}/group_wire'),
      owner: (
        user: account.userIdentity,
        accountId: account.accountId,
        deviceId: identity.deviceId,
      ),
    );
    access.validate(DateTime.now().millisecondsSinceEpoch);
    return access;
  }

  Future<void> invalidateProductAccount(String accountId) async {
    MembershipAccess.invalidateCitizenAccount(accountId);
    squareSessionProvider!.invalidateAccount(accountId);
  }

  final ChatStore _store;
  final SharedPreferences? _preferences;
  final MlsStateStoreFactory? _stateStoreFactory;
  final MlsGroupCrypto Function(ChatDevice identity, MlsStateStore stateStore)?
  _cryptoFactory;
  final ChatServiceTransportFactory _transportFactory;
  final bool _receiveOnly;
  final _ChatUserMutationGate _userMutationGate;
  final _ChatUserMutationGate _outboundDeliveryGate = _ChatUserMutationGate();
  final _ChatUserMutationGate _inboundMessageGate = _ChatUserMutationGate();
  final Future<Directory> Function() _documentsDirectoryProvider;

  /// 正在经 HTTPS 上传 encrypted object storage 密文的媒体 attachmentId（初始发送或补发中），用于去重： / The media attachmentId (initially sent or reissued) of the encrypted object storage text is being uploaded through HTTPS, which is used to remove weighting:
  /// 启动、恢复前台或推送触发的补发不得对在途媒体再整块重传。 / Start, restore the foreground or push-triggered reissue shall not be retransmitted to the media in transit.
  // Chat 列表、会话页和后台同步可能各持有 ChatRuntime；附件网络状态必须进程 / Chat list, session page and background synchronization may each hold ChatRuntime; the attached network status must be processed
  // 唯一，否则多个实例会同时为同一 attachmentId prepare/abort。 / Unique, otherwise multiple instances will be the same attachmentId prepare/abort at the same time.
  static final Set<String> _mediaBytesInFlight = {};
  static bool _mediaUploadBusy = false;
  static final Map<String, int> _mediaUploadFailures = <String, int>{};
  static final Map<String, DateTime> _mediaUploadRetryAt = <String, DateTime>{};
  final _attachmentAuthorizations =
      <(ServiceUserIdentity, String, String, int), Future<bool>>{};

  /// 正在下载的入站 encrypted object storage 密文附件。相同账户、会话和 attachmentId 共用一个 Future， / The inbound encrypted object storage password attachment is being downloaded. The same account, session and attachmentId share a Future,
  /// WSS、邮箱补拉、页面恢复和用户点击不得并发重复下载整块密文。 / WSS delivery, mailbox catch-up, page restoration, and user actions must not concurrently download the same complete ciphertext chunk.
  final _incomingAttachmentDownloads =
      <String, ({Future<void> available, Future<void> settled})>{};

  /// WSS 在线帧与连接后补拉可能命中同一密文；进程内先按既有 message_id 去重， / WSS online frame and post-connection pull may hit the same cirictext; in the process, press the existing message_id to reweight first,
  /// 本机处理成功后只重试云端 ACK，不得再次推进同一个 OpenMLS 控制消息。 / After local processing succeeds, retry only the cloud ACK; never advance the same OpenMLS control message again.
  final Set<String> _mailboxMessageReceipts = <String>{};
  final Map<String, Future<void>> _mailboxDrains = {};
  final Set<String> _mailboxDrainRequested = {};
  final Map<String, Timer> _mailboxRetryTimers = {};
  final Map<String, int> _mailboxRetryAttempts = {};
  final Map<String, int> _mailboxEpochs = {};
  final Set<String> _outgoingRetryInFlight = <String>{};
  final Map<String, Timer> _outboundRetryTimers = <String, Timer>{};
  final Map<String, int> _outboundRetryAttempts = <String, int>{};

  /// 同一账户/设备只允许一条初始化链。成功上下文复用到 session 临近过期； / Only one initialization chain is allowed for the same account/device. The context of success is reused to the session near expiration;
  /// 失败只释放命中的 future，不得误删后来创建的新初始化。 / Failure only releases the hit future, and the new initialization created later should not be deleted by mistake.
  final Map<String, Future<ChatRuntimeAccountContext>> _readyFlights = {};
  final Map<String, ChatRuntimeAccountContext> _readyContexts = {};
  final Map<String, String> _accountContextKeys = {};
  final Map<String, int> _accountGenerations = {};
  final Set<String> _blockedAccountIds = <String>{};
  // 初始化失败但关闭未成功的传输仍由 Runtime 持有，终态可继续重试回收。 / The transmission that failed to initialize but closed unsuccessfully is still held by Runtime, and the final state can continue to try to recover.
  final Set<ChatServiceTransport> _transportsPendingDisposal = {};

  /// AppLock 在触碰任何业务存储前先落盘 pending marker。 / AppLock drops the pending marker before touching any business storage.
  ///
  /// 本 isolate 终态在返回 Future 前生效；marker 保留到全域成功后的 / This isolate terminal state takes effect before returning to Future; the marker is retained after the success of the whole area
  /// complete 状态，部分失败跨重启仍无鉴权继续擦除。 / In the complete state, some failed cross-restarts still have no authentication to continue to erase.
  static Future<void> beginPersistentAppDataWipe({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) {
    _processWipeRequested = true;
    return _resolveWipeDocumentsRoot(
      documentsDirectoryProvider,
    ).then(_ChatCrossIsolateCoordinator.ensureWipePending);
  }

  static Future<ChatPersistentWipeState> readPersistentAppDataWipeState({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    final root = await _resolveWipeDocumentsRoot(documentsDirectoryProvider);
    return _ChatCrossIsolateCoordinator.readPersistentWipeState(root);
  }

  /// main 在构造任何 ChatRuntime 或启动后台操作前调用一次。 / Main is called once before constructing any ChatRuntime or starting background operations.
  static Future<void> recoverStartupArtifacts({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    // 这是普通 Chat 文件维护，不是数据擦除门禁。首帧后等待正在运行的 / This is ordinary Chat file maintenance, not data erasure access control. After the first frame, wait for the running
    // FCM/APNs 收件自然结束并重试，失败不得阻断 App应用 其它功能。 / Allow FCM/APNs receiving to end naturally and be retried; failure must not block other CitizenApp features.
    for (var attempt = 0; attempt < 3; attempt += 1) {
      try {
        await runStartupPreflight(
          operation: () async {},
          documentsDirectoryProvider: documentsDirectoryProvider,
        );
        return;
      } catch (_) {
        if (attempt == 2) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  /// 持有当前进程 generation 的真实 user ID lease，验证启动预检不会误删活锁。 / Hold the real user ID lease of the current process generation, and verify that the activation of the pre-inspection will not delete the live lock by mistake.
  /// 仅供 Flutter 测试使用；生产启动仍只能从 [runStartupPreflight] 进入。 / Only for Flutter test use; production startup can only be entered from [runStartupPreflight].
  @visibleForTesting
  static Future<T> debugRunUserMutationLeaseForTest<T>({
    required String userId,
    required Future<T> Function() operation,
    required Future<Directory> Function() documentsDirectoryProvider,
  }) async {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许持有 Chat user ID lease');
    }
    final root = await _ChatCrossIsolateCoordinator.resolveDocumentsRoot(
      documentsDirectoryProvider,
    );
    final lease = await _ChatCrossIsolateCoordinator.acquireUserMutationLease(
      root,
      userId,
    );
    try {
      return await operation();
    } finally {
      await lease.release();
    }
  }

  /// AppLock 整段启动恢复都持有 startup barrier；不能只在 user ID artifact 清理时短持， / The whole AppLock startup recovery has a startup barrier; it can't only be held short when cleaning up user ID artifact.
  /// 否则 marker 读取/恢复 wipe 的间隙仍可能有后台 isolate 进入。 / Otherwise, the gap between marker reading/recovering wipe may still be isolated in the background.
  static Future<T> runStartupPreflight<T>({
    required Future<T> Function() operation,
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    final root = await _resolveWipeDocumentsRoot(documentsDirectoryProvider);
    return _ChatCrossIsolateCoordinator.runStartupPreflight(root, operation);
  }

  /// 启动与退后台只按 Chat 文件域结构清除短命明文，不构造 Runtime、不读取默认账户、 / Start and exit the background only clear the short-lived plaintext according to the Chat file domain structure, do not construct Runtime, do not read the default account,
  /// App用户库 或任何密钥。每个物理 user ID 分区仍取得同一跨 isolate lease。 / App user library or any key. Each physical user ID partition still obtains the same cross-isolate lease.
  static Future<void> purgePlainAttachmentsWithoutAccount({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    _ensureProcessActive();
    final documentsRoot = await _resolveWipeDocumentsRoot(
      documentsDirectoryProvider,
    );
    final byUser = Directory(
      '${documentsRoot.path}${Platform.pathSeparator}chat'
      '${Platform.pathSeparator}by_user',
    );
    final byUserType = await FileSystemEntity.type(
      byUser.path,
      followLinks: false,
    );
    if (byUserType == FileSystemEntityType.notFound) {
      return;
    }
    if (byUserType != FileSystemEntityType.directory) {
      throw StateError('Chat 明文清扫根路径类型异常');
    }
    await for (final userEntity in byUser.list(followLinks: false)) {
      final userType = await FileSystemEntity.type(
        userEntity.path,
        followLinks: false,
      );
      if (userType != FileSystemEntityType.directory) {
        throw StateError('Chat 明文清扫发现非目录 user ID 分区');
      }
      final userDirectory = Directory(userEntity.path);
      final userPathKey = userDirectory.path.split(Platform.pathSeparator).last;
      if (userPathKey.isEmpty) {
        throw StateError('Chat 明文清扫 user ID 分区名为空');
      }
      final lease = await _ChatCrossIsolateCoordinator.acquireUserMutationLease(
        documentsRoot,
        userPathKey,
      );
      try {
        await _purgePlainAttachmentsInUserDirectory(userDirectory);
        await lease.validateHealthy();
      } finally {
        await lease.release();
      }
    }
  }

  static Future<void> _purgePlainAttachmentsInUserDirectory(
    Directory userDirectory,
  ) async {
    final plain = Directory(
      '${userDirectory.path}${Platform.pathSeparator}attachments'
      '${Platform.pathSeparator}${AttachmentVault.plainDirName}',
    );
    final type = await FileSystemEntity.type(plain.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return;
    }
    if (type != FileSystemEntityType.directory ||
        await plain.resolveSymbolicLinks() != plain.absolute.path) {
      throw StateError('Chat 临时附件路径类型异常');
    }
    await plain.delete(recursive: true);
    if (await FileSystemEntity.type(plain.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Chat 临时附件目录清除失败');
    }
  }

  static Future<void> markPersistentAppDataWipeComplete({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    final root = await _resolveWipeDocumentsRoot(documentsDirectoryProvider);
    await _ChatCrossIsolateCoordinator.markWipeComplete(root);
  }

  /// 只有新前台进程在启动预检确认 complete 后才能清理门闩。 / Only the new front-end process can clean up the door latch after starting the pre-inspection confirmation.
  static Future<void> clearCompletedPersistentAppDataWipe({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    final root = await _resolveWipeDocumentsRoot(documentsDirectoryProvider);
    await _ChatCrossIsolateCoordinator.clearCompletedWipe(root);
  }

  static Future<Directory> _resolveWipeDocumentsRoot(
    Future<Directory> Function()? documentsDirectoryProvider,
  ) {
    return _ChatCrossIsolateCoordinator.resolveDocumentsRoot(
      documentsDirectoryProvider ??
          SystemProtectedStorage.prepareChatDataDirectory,
    );
  }

  /// 让 AppLock 把整个 `${documentsRoot}/chat` 作为一个独立擦除域。 / Let AppLock use the entire `${documentsRoot}/chat` as an independent erase domain.
  ///
  /// 终态在本方法返回 Future 前同步生效。先关闭已建立上下文并等待已有 ready flight / The final state takes effect synchronously before this method returns to Future. Close the established context first and wait for the ready flight.
  /// 收口，再删除唯一 Chat 根目录；任一步失败都上抛给 AppLock 聚合，绝不扩大删除目标。 / Close the mouth, and then delete the unique Chat root directory; any failure will be thrown to AppLock aggregation, and the deletion target will never be expanded.
  static Future<void> closeAndDeleteLocalFiles({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) {
    _processWipeRequested = true;
    final running = _localFileWipeInFlight;
    if (running != null) {
      return running;
    }

    final provider =
        documentsDirectoryProvider ??
        SystemProtectedStorage.prepareChatDataDirectory;
    final instances = <ChatRuntime>[];
    for (final reference in _liveInstances) {
      final instance = reference.target;
      if (instance != null) {
        _instancesPendingClose.add(instance);
      }
    }
    _liveInstances.removeWhere((reference) => reference.target == null);
    instances.addAll(_instancesPendingClose);

    late final Future<void> task;
    task = _closeInstancesAndDeleteRoot(instances, provider).whenComplete(() {
      if (identical(_localFileWipeInFlight, task)) {
        _localFileWipeInFlight = null;
      }
    });
    _localFileWipeInFlight = task;
    return task;
  }

  static Future<void> _closeInstancesAndDeleteRoot(
    List<ChatRuntime> instances,
    Future<Directory> Function() documentsDirectoryProvider,
  ) async {
    final failures = <String>[];
    Directory? documentsRoot;
    try {
      documentsRoot = await _ChatCrossIsolateCoordinator.resolveDocumentsRoot(
        documentsDirectoryProvider,
      );
      await _ChatCrossIsolateCoordinator.beginWipe(documentsRoot);
    } catch (error) {
      failures.add('Chat 跨 isolate 生产者收口失败：$error');
    }
    final processOperations = _processOperations.toList(growable: false);
    await Future.wait<void>(<Future<void>>[
      for (final operation in processOperations)
        _captureCleanupFailure('等待 Chat 后台进程操作', () => operation, failures),
      for (final instance in instances)
        _closeInstanceForWipe(instance, failures),
    ]);

    // 任一运行态关闭失败时不得先删文件树；否则旧上下文可能续写并复活目录。 / When any running state fails to close, the file tree should not be deleted first; otherwise, the old context may continue to write and revive the directory.
    if (failures.isEmpty && documentsRoot != null) {
      try {
        if (documentsRoot.path == documentsRoot.parent.path) {
          throw StateError('Chat 文档根目录不能是文件系统根目录');
        }
        await MlsStateStore.erase();
        final chatRoot = Directory(
          '${documentsRoot.path}${Platform.pathSeparator}chat',
        ).absolute;
        if (chatRoot.parent.path != documentsRoot.path) {
          throw StateError('Chat 擦除目录越过文档根目录');
        }
        final chatRootType = await FileSystemEntity.type(
          chatRoot.path,
          followLinks: false,
        );
        if (chatRootType == FileSystemEntityType.link) {
          // 目录位被符号链接占用时只删除链接本身，禁止跟随到文档根目录之外。 / When the directory bit is occupied by the symbolic link, only the link itself is deleted, and it is forbidden to follow outside the root directory of the document.
          await Link(chatRoot.path).delete();
        } else if (chatRootType != FileSystemEntityType.notFound) {
          await chatRoot.delete(recursive: true);
        }
      } catch (error) {
        failures.add('删除 Chat 文件树失败：$error');
      }
    }

    if (failures.isNotEmpty) {
      throw StateError(failures.join('\n'));
    }
  }

  static Future<void> _captureCleanupFailure(
    String label,
    Future<void> Function() action,
    List<String> failures,
  ) async {
    try {
      await action();
    } catch (error) {
      failures.add('$label：$error');
    }
  }

  static Future<void> _closeInstanceForWipe(
    ChatRuntime instance,
    List<String> failures,
  ) async {
    try {
      await instance.close();
      _instancesPendingClose.remove(instance);
    } catch (error) {
      // 保持强引用，下一次 AppLock 擦除必须继续关闭同一个失败实例。 / Keep the strong reference. The next AppLock erasure must continue to close the same failed instance.
      _instancesPendingClose.add(instance);
      failures.add('关闭 ChatRuntime：$error');
    }
  }

  @visibleForTesting
  static int get debugPendingCloseInstanceCount =>
      _instancesPendingClose.length;

  @visibleForTesting
  static int get debugLiveInstanceCount {
    _liveInstances.removeWhere((reference) => reference.target == null);
    return _liveInstances
        .map((reference) => reference.target)
        .whereType<ChatRuntime>()
        .toSet()
        .union(_instancesPendingClose)
        .length;
  }

  /// Flutter 测试在同一进程内运行多条用例，只能显式模拟“进程重启”。旧 runtime / Flutter test runs multiple use cases in the same process, and can only explicitly simulate "process restart". Old runtime
  /// 实例仍保持终态，重置后只允许新实例参与下一条测试。 / The instance is still in the final state. After resetting, only new instances are allowed to participate in the next test.
  @visibleForTesting
  static Future<void> debugResetProcessWipeForTest({
    Future<Directory> Function()? documentsDirectoryProvider,
  }) async {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许重置 ChatRuntime 擦除终态');
    }
    final running = _localFileWipeInFlight;
    if (running != null) {
      try {
        await running;
      } catch (_) {
        // 上一用例已经断言错误；这里只模拟新进程，不吞生产路径错误。 / The previous use case has assertions errors; here it only simulates the new process and does not swallow the production path error.
      }
    }
    _localFileWipeInFlight = null;
    _liveInstances.clear();
    _instancesPendingClose.clear();
    _processWipeRequested = false;
    final provider = documentsDirectoryProvider;
    if (provider != null) {
      await _ChatCrossIsolateCoordinator.resetForTest(provider);
    }
  }

  static void _ensureProcessActive() {
    if (_processWipeRequested) {
      throw StateError('ChatRuntime 已进入本机数据擦除终态，进程重启前禁止恢复。');
    }
  }

  static Future<T> _runCrossIsolateBackgroundOperation<T>(
    Future<T> Function() operation, {
    required Future<Directory> Function() documentsDirectoryProvider,
    required bool checkLocalTerminal,
  }) async {
    final root = await _ChatCrossIsolateCoordinator.resolveDocumentsRoot(
      documentsDirectoryProvider,
    );
    final lease = await _ChatCrossIsolateCoordinator.acquireBackgroundLease(
      root,
    );
    if (checkLocalTerminal) {
      _ensureProcessActive();
    }
    // operation 必须把业务错误内部收敛，只在所有 runtime/push 清理成功 / Operation must converge business errors internally and only clean up successfully in all runtime/push.
    // 后返回。任何 cleanup 异常均故意保留 lease，禁止 wipe 误报成功。 / Then return. Any cleanup abnormality deliberately retains the lease, and the wipe false alarm is prohibited.
    final result = await operation();
    await lease.release();
    return result;
  }

  /// 用同一 isolate 模拟 FlutterFire 独立 isolate，故敏感地绕过本 isolate / Use the same isolate to simulate FlutterFire independent isolate, so it sensitively bypasses this isolate.
  /// 的静态终态，只依赖 marker + lease 协议。 / The static terminal state only depends on the marker + lease agreement.
  @visibleForTesting
  static Future<T> debugRunBackgroundLeaseForTest<T>(
    Future<T> Function() operation, {
    required Future<Directory> Function() documentsDirectoryProvider,
  }) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<T>.error(
        UnsupportedError('仅 Flutter 测试允许模拟 Chat 后台 isolate'),
      );
    }
    return _runCrossIsolateBackgroundOperation(
      operation,
      documentsDirectoryProvider: documentsDirectoryProvider,
      checkLocalTerminal: false,
    );
  }

  void _ensureActive() {
    _ensureProcessActive();
    if (_closed) {
      throw StateError('ChatRuntime 已关闭，禁止重新建立聊天运行态。');
    }
  }

  /// 网络回调和不直接改文件的 Chat 操作同样属于擦除前生产者；平台存储最终清理前 / Network callback and chat operations that do not directly change files also belong to the pre-producer of erasing; before the final cleaning of the platform storage
  /// 必须等它们收口，防止 ready/push 操作在 clear 之后重新写入偏好值。 / You must wait for them to close the mouth to prevent the ready/push operation from rewriting the preference value after clear.
  Future<T> _runRuntimeOperation<T>(Future<T> Function() operation) {
    try {
      _ensureActive();
    } catch (error, stackTrace) {
      return Future<T>.error(error, stackTrace);
    }

    final drained = Completer<void>();
    final token = drained.future;
    _runtimeOperations.add(token);

    void release() {
      _runtimeOperations.remove(token);
      if (!drained.isCompleted) {
        drained.complete();
      }
    }

    late final Future<T> running;
    try {
      running = operation();
    } catch (error, stackTrace) {
      release();
      return Future<T>.error(error, stackTrace);
    }
    return running.whenComplete(release);
  }

  late final _RetryableAsyncDisposer _closeDisposer = _RetryableAsyncDisposer(
    _close,
  );

  /// 关闭当前实例的运行资源，不设置进程级擦除状态，不删除本机消息或文件。 / Turn off the running resources of the current instance, do not set the process-level erasure status, and do not delete local messages or files.
  Future<void> _closeRuntime() {
    _closed = true;
    return _closeDisposer.dispose();
  }

  Future<void> _close() async {
    _closed = true;
    _androidPushRegistration?.registration.dispose();
    _androidPushRegistration = null;
    for (final timer in _mailboxRetryTimers.values) {
      timer.cancel();
    }
    _mailboxRetryTimers.clear();
    _mailboxRetryAttempts.clear();
    _mailboxDrainRequested.clear();
    for (final timer in _outboundRetryTimers.values) {
      timer.cancel();
    }
    _outboundRetryTimers.clear();
    _outboundRetryAttempts.clear();
    final accountIds = <String>{
      ..._accountGenerations.keys,
      ..._accountContextKeys.keys,
    };
    for (final accountId in accountIds) {
      _accountGenerations[accountId] =
          (_accountGenerations[accountId] ?? 0) + 1;
    }

    final realtimeHubs = _realtimeHubs.values.toList(growable: false);
    for (final hub in realtimeHubs) {
      try {
        await _closeRealtimeHub(hub);
      } catch (_) {
        // 物理 session 仍在下方统一快照中，终态清理会再次收口并报告失败。 / The physical session is still in the unified snapshot below, and the final state cleanup will close again and report failure.
      }
    }

    final flights = <Future<ChatRuntimeAccountContext>>{
      ..._readyFlights.values,
      ..._readyFlightsPendingInvalidation,
    }.toList(growable: false);
    final initialContexts = <ChatRuntimeAccountContext>{
      ..._readyContexts.values,
      ..._contextsPendingDisposal,
    };
    final realtimeSessions = _realtimeSessions.toList(growable: false);
    _readyContexts.clear();
    _readyFlights.clear();
    _accountContextKeys.clear();
    _mediaBytesInFlight.clear();
    _mediaUploadBusy = false;
    _mediaUploadFailures.clear();
    _mediaUploadRetryAt.clear();
    _incomingAttachmentDownloads.clear();
    _mailboxMessageReceipts.clear();
    _outgoingRetryInFlight.clear();

    final failures = <String>[];
    // 第一阶段只停止所有实时生产源。session 会同步拒绝新 callback，关闭 / In the first stage, only all real-time production sources will be stopped. Session will reject the new callback synchronously and close
    // socket/subscription，并等待已经登记的 callback；此时绝不 dispose crypto。 / Socket/subscription, and wait for the registered callback; never dispose crypto at this time.
    await Future.wait<void>(<Future<void>>[
      for (final session in realtimeSessions)
        _captureCleanupFailure(
          '关闭 Chat 实时会话',
          () => _disposeRealtimeSession(session),
          failures,
        ),
    ]);

    // 第二阶段等待所有已登记 action/build 收口。终态已经同步置位，session 也已 / The second stage is waiting for all registered action/build to close. The final state has been set synchronously, and the session has also been
    // 拒绝新 callback，所以这份快照之后不会再合法产生新的业务生产者。 / Reject new callback, so this snapshot will not legally generate new business producers after that.
    final fileMutations = _fileMutations.toList(growable: false);
    final runtimeOperations = _runtimeOperations.toList(growable: false);
    final earlierDisposals = _contextDisposals.toList(growable: false);
    await Future.wait<void>(<Future<void>>[
      for (final mutation in fileMutations)
        _captureCleanupFailure('等待 Chat 文件改写', () => mutation, failures),
      for (final operation in runtimeOperations)
        _captureCleanupFailure('等待 Chat 运行操作', () => operation, failures),
      for (final flight in flights)
        _captureCleanupFailure(
          '失效 Chat 初始化任务',
          () => _settleReadyFlightForWipe(flight),
          failures,
        ),
      for (final disposal in earlierDisposals)
        _captureCleanupFailure('等待此前 Chat 上下文关闭', () => disposal, failures),
    ]);

    // 第三阶段才关闭 context：此时没有 action 会继续使用 MlsCrypto、 / Only in the third stage will the context be closed: at this time, if there is no action, MlsCrypto will continue to be used,
    // 运行资源。flight 晚到 context 与此前失败的 pending 一并重试。 / Running resources. Flight late context retry with the previously failed pending.
    final contexts = <ChatRuntimeAccountContext>{
      ...initialContexts,
      ..._contextsPendingDisposal,
    }.toList(growable: false);
    await Future.wait<void>(<Future<void>>[
      for (final transport in _transportsPendingDisposal.toList(
        growable: false,
      ))
        _captureCleanupFailure(
          '关闭未交接 Chat 传输',
          () => _disposeUnownedTransport(transport),
          failures,
        ),
      for (final context in contexts)
        _captureCleanupFailure(
          '关闭 Chat 上下文',
          () => _disposeContext(context),
          failures,
        ),
      if (_debugContextDisposerForTest != null)
        _captureCleanupFailure(
          '关闭 Chat 测试上下文',
          _debugContextDisposerForTest!.dispose,
          failures,
        ),
    ]);
    if (failures.isNotEmpty) {
      throw StateError(failures.join('\n'));
    }
  }

  Future<void> _settleReadyFlightForWipe(
    Future<ChatRuntimeAccountContext> flight,
  ) async {
    try {
      final context = await flight;
      await _disposeContext(context);
    } catch (_) {
      // 初始化自身失败时没有可复用上下文；若失败发生在 dispose，context 会留在 / There is no reusable context when the initialization itself fails; if the failure occurs in dispose, the context will remain
      // _contextsPendingDisposal，并由调用方的第二轮快照显式重试和验真。 / _contextsPendingDisposal, and explicitly retry and verify by the second round of snapshots of the caller.
    }
  }

  Future<void> _disposeContext(ChatRuntimeAccountContext context) {
    _contextsPendingDisposal.add(context);
    final disposal = context.dispose();
    _contextDisposals.add(disposal);
    disposal.then<void>(
      (_) {
        _contextDisposals.remove(disposal);
        _contextsPendingDisposal.remove(context);
      },
      onError: (Object _, StackTrace _) {
        _contextDisposals.remove(disposal);
      },
    );
    return disposal;
  }

  Future<void> _disposeRealtimeSession(_ChatRealtimeSession session) async {
    await session.dispose();
    _realtimeSessions.remove(session);
  }

  /// 文件改写在调用者拿到 Future 前就登记，与 AppLock 终态之间不留窗口。 / The file rewrite is registered before the caller gets the Future, and there is no window between it and the AppLock terminal state.
  ///
  /// 已登记的改写可以收口，擦除会等它们结束后才删除 `Documents/chat`； / The registered rewriting can be closed, and the erasure will wait until they are finished before deleting `Documents/chat`;
  /// 终态置位后的新改写直接返回失败 Future，禁止复活目录。 / The new rewrite after the final state is set directly returned to the failed Future, and the resurrection directory is prohibited.
  Future<T> _runFileMutation<T>(Future<T> Function() operation) {
    try {
      _ensureActive();
    } catch (error, stackTrace) {
      return Future<T>.error(error, stackTrace);
    }

    final drained = Completer<void>();
    final token = drained.future;
    _fileMutations.add(token);

    void release() {
      _fileMutations.remove(token);
      if (!drained.isCompleted) {
        drained.complete();
      }
    }

    late final Future<T> running;
    try {
      running = operation();
    } catch (error, stackTrace) {
      release();
      return Future<T>.error(error, stackTrace);
    }
    return running.whenComplete(release);
  }

  Future<T> _runBindingFileMutation<T>(
    ChatBindingFenceToken bindingToken,
    Future<T> Function() operation, {
    bool verifyTree = true,
    String? timingReference,
    String gateOperation = 'bound_file',
  }) {
    return _runFileMutation(
      () => _runUserMutation(
        userId: bindingToken.ownerUserId,
        bindingToken: bindingToken,
        verifyTree: verifyTree,
        timingReference: timingReference,
        gateOperation: gateOperation,
        operation: operation,
      ),
    );
  }

  Future<T> _runUserFileMutation<T>({
    required String userId,
    required Future<T> Function() operation,
    ChatBindingFenceToken? bindingToken,
    bool validateTokenAfter = true,
    bool verifyTree = true,
    String gateOperation = 'user_file',
  }) {
    return _runFileMutation(
      () => _runUserMutation(
        userId: userId,
        bindingToken: bindingToken,
        validateTokenAfter: validateTokenAfter,
        verifyTree: verifyTree,
        gateOperation: gateOperation,
        operation: operation,
      ),
    );
  }

  Future<T> _runUserMutation<T>({
    required String userId,
    required Future<T> Function() operation,
    ChatBindingFenceToken? bindingToken,
    bool validateTokenAfter = true,
    bool verifyTree = true,
    String? timingReference,
    required String gateOperation,
  }) {
    final existing = Zone.current[_userMutationZoneKey];
    if (existing is _ChatUserLeaseScope &&
        existing.isActive &&
        existing.userId == userId) {
      final outerToken = existing.bindingToken;
      final sameNullability = (outerToken == null) == (bindingToken == null);
      if (!sameNullability ||
          (outerToken != null &&
              !_sameBindingToken(outerToken, bindingToken!))) {
        return Future<T>.error(
          StateError('同一 user ID 的嵌套文件操作必须复用完全相同的 binding token'),
        );
      }
      try {
        return existing.track(operation());
      } catch (error, stackTrace) {
        return Future<T>.error(error, stackTrace);
      }
    }
    final wait = timingReference == null ? null : (Stopwatch()..start());
    Future<R> phase<R>(String stage, Future<R> Function() action) =>
        _traceMessagePhase(timingReference, stage, action);
    return _userMutationGate.run(userId, () async {
      if (timingReference != null) {
        chatMessageTrace(
          timingReference,
          'user_gate_wait',
          'ok',
          elapsedMicros: wait!.elapsedMicroseconds,
        );
      }
      final documentsRoot = await phase(
        'chat_storage_root',
        () => _ChatCrossIsolateCoordinator.resolveDocumentsRoot(
          _documentsDirectoryProvider,
        ),
      );
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        await phase(
          'chat_protect_before',
          () => SystemProtectedStorage.verifyChatDirectory(
            documentsRoot, verifyTree: verifyTree,
          ),
        );
      }
      // 跨隔离区租约和启动清扫共用相同的 CID 物理分区键。
      final lease = await phase(
        'chat_lease_acquire',
        () => _ChatCrossIsolateCoordinator.acquireUserMutationLease(
          documentsRoot, _ownerPath(userId),
        ),
      );
      final scope = _ChatUserLeaseScope(userId, bindingToken);
      try {
        if (bindingToken != null) {
          await phase(
            'chat_fence_before',
            () => _store.validateBindingFenceToken(bindingToken),
          );
        }
        final result = await runZoned<Future<T>>(
          operation,
          zoneValues: <Object, Object>{_userMutationZoneKey: scope},
        );
        // 保持 fast path 到已登记 nested action 全部完成，避免 nested callback 后半段 / Keep the fast path to the registered nested action to avoid the second half of nested callback.
        // 再进入同 user ID wrapper 时排到 outer 后面自锁；集合排空后的同步 continuation / When entering the same user ID wrapper, it is self-locked after the outer row; synchronous continuation after the collection is empty
        // 立即封口，后来才触发的旧 Zone 回调会重新取得正式 lease。 / Immediately seal the mouth, and the old Zone callback triggered later will regain the official lease.
        await scope.drain();
        scope.stopAccepting();
        if (bindingToken != null && validateTokenAfter) {
          await phase(
            'chat_fence_after',
            () => _store.validateBindingFenceToken(bindingToken),
          );
        }
        if (!Platform.environment.containsKey('FLUTTER_TEST')) {
          await phase(
            'chat_protect_after',
            () => SystemProtectedStorage.verifyChatDirectory(
              documentsRoot,
              verifyTree: verifyTree,
              leaseName: verifyTree ? null : lease._file.uri.pathSegments.last,
            ),
          );
        }
        await lease.validateHealthy();
        return result;
      } finally {
        // 异步回调会继承注册时 Zone；先让 scope 失效，避免 lease 释放后长寿命 / Asynchronous callback will inherit the Zone at the time of registration; let the scope invalidate first to avoid a long life after the lease is released.
        // 回调继续命中嵌套 fast path 而永久绕过下一次跨 isolate 协调。 / The callback continues to hit the nested fast path and permanently bypasses the next cross-isolate coordination.
        scope.stopAccepting();
        // 释放失败必须上抛；遗留 lease 由下一进程启动 preflight 恢复。 / If the release fails, it must be thrown up; the legacy lease is restored by the next process to start preflight.
        await phase('chat_lease_release', lease.release);
      }
    }, operation: gateOperation, timingReference: timingReference);
  }

  static bool _sameBindingToken(
    ChatBindingFenceToken left,
    ChatBindingFenceToken right,
  ) =>
      left.ownerUserId == right.ownerUserId &&
      left.accountId == right.accountId &&
      left.bindingScope == right.bindingScope &&
      left.generation == right.generation;

  Future<ChatBindingFenceToken> _convergeBindingFence(
    ChatRuntimeAccount account,
  ) {
    final generation = _accountGenerations[account.accountId] ?? 0;
    return _runUserFileMutation(
      userId: account.userId,
      verifyTree: false,
      gateOperation: 'binding',
      operation: () async {
        await _requireCurrentAccount(account, generation);
        final token = await _store.convergeFinalizedBinding(
          _bindingForAccount(account),
        );
        await _store.validateBindingFenceToken(token);
        return token;
      },
    );
  }

  Future<T> _runWithReadyBinding<T>(
    Future<T> Function(ChatRuntimeAccountContext context) operation,
  ) async {
    final context = await _readyContext(await _readAccount());
    return _runBindingFileMutation(
      context.bindingToken,
      () => operation(context),
    );
  }

  /// 发送只要求账户上下文在动作期间保持存活；MLS 与附件文件改写已经在各自 / Sending only requires the account context to survive during the operation; MLS and attached file rewriting are already in their respective
  /// 边界取得 user ID lease。网络投递绝不能再被外层文件锁包住。 / Boundary to obtain user ID lease. Network delivery must no longer be locked by the outer file.
  Future<T> _runWithReadyContext<T>(
    Future<T> Function(ChatRuntimeAccountContext context) operation,
  ) {
    return _runRuntimeOperation(() async {
      final context = await _readyContext(await _readAccount());
      return operation(context);
    });
  }

  /// 已可靠落盘的密文按“当前绑定 + 会话”保序后台投递。页面和 user ID 文件锁 / The ciphertext that has been reliably dropped will be delivered to the background according to "Current Binding + Session". Page and user ID file lock
  /// 均不等待网络；失败时本地出站队列继续保留，交由既有重试链路收敛。 / Do not wait for the network; in case of failure, the local outbound queue will continue to be retained and left to the existing retry link to converge.
  void _scheduleOutboundDelivery(
    ChatRuntimeAccountContext context,
    String conversationId,
    Future<void> Function() delivery,
  ) {
    final key = '${context.bindingToken.accountId}|$conversationId';
    unawaited(
      _runRuntimeOperation(
        () => _outboundDeliveryGate.run(key, delivery),
      ).catchError((Object _) {
        // 静默后台投递失败不覆盖本地消息；队列事实仍在，下次重试继续发送。 / Silent background delivery failure does not cover the local message; the queue fact is still there, and try again next time to continue sending.
      }),
    );
  }

  /// 仅用于验证 AppLock 与已在途文件改写的时序，生产代码不得调用。 / It is only used to verify the timing of AppLock and the rewritten file in transit, and the production code must not be called.
  @visibleForTesting
  Future<T> debugRunFileMutationForTest<T>(Future<T> Function() operation) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<T>.error(UnsupportedError('仅 Flutter 测试允许注入 Chat 文件改写'));
    }
    return _runFileMutation(operation);
  }

  /// 验证终态会拒绝新的实时回调，仅用于 Flutter 测试。 / Verify that the end state will reject the new real-time callback and is only used for Flutter testing.
  @visibleForTesting
  Future<T> debugRunRuntimeOperationForTest<T>(Future<T> Function() operation) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<T>.error(UnsupportedError('仅 Flutter 测试允许注入 Chat 运行回调'));
    }
    return _runRuntimeOperation(operation);
  }

  /// 模拟后台 handler 在释放 lease 前对已触发回调执行实例级 drain。 / Simulate the background handler to execute the instance-level drain on the triggered callback before releasing the lease.
  @visibleForTesting
  Future<void> debugDrainBackgroundRuntimeForTest() {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<void>.error(
        UnsupportedError('仅 Flutter 测试允许收口 Chat 后台运行态'),
      );
    }
    return close();
  }

  /// 注入一组完整实时资源，验证 socket 与两个订阅的可重试关闭。 / Inject a complete set of real-time resources to verify the retry shutdown of socket and two subscriptions.
  @visibleForTesting
  Future<void> Function() debugRegisterRealtimeSessionForTest({
    required Future<void> Function() stopSocket,
    required Future<void> Function() cancelWakeSubscription,
    required Future<void> Function() cancelTokenSubscription,
  }) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许注入 Chat 实时资源');
    }
    _ensureActive();
    final session = _ChatRealtimeSession()
      ..attachSocket(stopSocket)
      ..attachWakeSubscription(cancelWakeSubscription)
      ..attachTokenSubscription(cancelTokenSubscription)
      ..markInitializationDone();
    _realtimeSessions.add(session);
    return () => _disposeRealtimeSession(session);
  }

  /// 把可控关闭操作注入真实 runtime 擦除链，仅用于验证失败后重试。 / The controllable shutdown operation is injected into the real runtime erasure chain, and it is only used to retry after verification failure.
  @visibleForTesting
  void debugRegisterContextDisposerForTest(Future<void> Function() operation) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许注入 Chat 上下文关闭操作');
    }
    _ensureActive();
    if (_debugContextDisposerForTest != null) {
      throw StateError('Chat 测试上下文关闭操作已注入');
    }
    _debugContextDisposerForTest = _RetryableAsyncDisposer(operation);
  }

  /// 注入一个尚未完成的 ready flight，验证账户失效后 AppLock 仍能追踪它。 / Inject an unfinished ready flight, and AppLock can still track it after the verification account is invalid.
  @visibleForTesting
  void debugRegisterReadyFlightForTest(
    String accountId,
    Future<void> operation,
  ) {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('仅 Flutter 测试允许注入 Chat 初始化任务');
    }
    _ensureActive();
    final key = 'debug-ready-flight|$accountId';
    if (_readyFlights.containsKey(key)) {
      throw StateError('Chat 测试初始化任务已注入');
    }
    _readyFlights[key] = operation.then<ChatRuntimeAccountContext>(
      (_) => throw StateError('Chat 测试初始化任务不生成真实上下文'),
    );
  }

  Future<SharedPreferences> get _prefs async {
    _ensureActive();
    final provided = _preferences;
    if (provided != null) {
      return provided;
    }
    return SharedPreferences.getInstance();
  }

  Future<ChatInboxOverview> readOverview({
    String? userId,
    required int pendingOutgoing,
    required int unreadCount,
  }) async {
    _ensureActive();
    final resolvedUserId = userId ?? await readUserId();
    return ChatInboxOverview(
      userId: resolvedUserId,
      pendingOutgoing: pendingOutgoing,
      unreadCount: unreadCount,
    );
  }

  /// 页面成功展示当前会话后，经 finalized 绑定门禁清零当前设备的本地未读数。 / After the page successfully displays the current session, the local unread number of the current device is cleared by finalized binding access control.
  Future<void> markConversationRead({
    required String conversationId,
    required int readThroughMillis,
  }) {
    return _runWithReadyBinding((context) async {
      await _store.markConversationRead(
        bindingToken: context.bindingToken,
        ownerUserId: context.account.userId,
        conversationId: conversationId,
        readThroughMillis: readThroughMillis,
      );
    });
  }

  Future<String?> readAccountId() async {
    _ensureActive();
    return (await currentAccount())?.accountId;
  }

  Future<String?> readUserId() async {
    final userId = (await readCurrentUser()).userId;
    return userId.isEmpty ? null : userId;
  }

  /// 聊天完整页面只能复用当前运行实例的仓库，禁止自行创建第二个运行实例。 / The full chat page can only reuse the repository of the current running instance, and it is forbidden to create a second running instance by yourself.
  ChatStore get chatStore => _store;

  /// 读取App当前明确选择的聊天身份，不扫描其它账户或建立第二条身份真源。 / Read the chat identity currently clearly selected by the App, and do not scan other accounts or establish a second identity source.
  Future<({String accountId, String userId})> readCurrentUser() {
    return _runRuntimeOperation(_readCurrentUser);
  }

  Future<({String accountId, String userId})> _readCurrentUser() async {
    _ensureActive();
    final account = await currentAccount();
    if (account == null) {
      return (accountId: '', userId: '');
    }
    return (accountId: account.accountId, userId: account.userId);
  }

  /// 系统保护的短命明文工作目录；最终缓存位于同CID附件目录。 / The short-lived plaintext working directory protected by the system; the final cache is located in the same CID attachment directory.
  Future<Directory> _plainDirectoryForBinding(
    ChatBindingFenceToken bindingToken,
  ) async {
    final attachmentDirectory = await _attachmentDirectoryForToken(
      bindingToken,
    );
    return Directory(
      '${attachmentDirectory.path}/${AttachmentVault.plainDirName}',
    );
  }

  /// 系统保护附件缓存只归当前user_id；公开绑定围栏复核文件读写，不重加密。 / The system protection attachment cache only belongs to the current user_id; open binding fence review file reading and writing, no re-encryption.
  Future<Directory> _attachmentDirectoryForToken(
    ChatBindingFenceToken bindingToken,
  ) {
    return _attachmentDirectoryForBinding(
      userId: bindingToken.ownerUserId,
      accountId: bindingToken.accountId,
    );
  }

  Future<Directory> _attachmentDirectoryForBinding({
    required String userId,
    required String accountId,
  }) async {
    final bindingDirectory = await _bindingDirectory(
      userId: userId,
      accountId: accountId,
    );
    return Directory('${bindingDirectory.path}/attachments');
  }

  /// 清空短命明文附件。 / Empty the short-lived plaintext attachment.
  ///
  /// 启动、退后台和退出账户清理短命明文；删除会话只清理该会话附件。
  Future<void> purgePlainAttachments() async {
    final account = await _readAccount();
    final bindingToken = await _convergeBindingFence(account);
    return _runBindingFileMutation(
      bindingToken,
      () async => AttachmentVault.purgePlainDirectory(
        await _plainDirectoryForBinding(bindingToken),
      ),
    );
  }

  /// finalized 后收口旧账户上下文，推进公开绑定代次并保留同CID历史。 / After finalized, close the context of the old account, promote the public binding generation and keep the same CID history.
  /// MLS身份与状态不因账户换绑而重建，附件文件继续归同一CID。 / MLS identity and status are not rebuilt by account change, and the attached file continues to belong to the same CID.
  Future<void> convergeFinalizedBinding(ChatBinding current) async {
    current.validate();
    final accountIds = <String>{
      current.accountId,
      ..._accountContextKeys.keys,
      ..._blockedAccountIds,
      for (final context in _contextsPendingDisposal) context.account.accountId,
    };
    for (final accountId in accountIds) {
      await _invalidateAccountContext(accountId);
    }
    await _runUserFileMutation(
      userId: current.userId,
      operation: () async {
        _ensureActive();
        final observed = await _readAccount(
          expectedAccountId: current.accountId,
        );
        if (observed.userId != current.userId ||
            observed.bindingScope != current.bindingScope) {
          throw StateError('聊天账户已变化，不能采用迟到的绑定结果');
        }
        final token = await _store.convergeFinalizedBinding(current);
        await _store.validateBindingFenceToken(token);
        _blockedAccountIds.remove(current.accountId);
      },
    );
  }

  Future<Directory> _bindingDirectory({
    required String userId,
    required String accountId,
  }) async {
    _ensureActive();
    final root = await _documentsDirectoryProvider();
    _ensureActive();
    return Directory('${root.path}/chat/by_user/${_ownerPath(userId)}');
  }

  /// 页面、轮询、WebSocket 和发送入口共享的唯一就绪入口。 / The only ready entrance for page, polling, WebSocket and sending entrance sharing.
  Future<void> ensureReady(String accountId) async {
    _ensureActive();
    final account = await _readAccount(expectedAccountId: accountId);
    await _readyContext(account);
  }

  /// 默认账户切换或本机 Chat 数据清理时精确失效该账户上下文。 / When switching the default account or cleaning the local Chat data, the account context is precisely invalid.
  Future<void> invalidateAccount(String accountId) {
    _ensureActive();
    return _invalidateAccountContext(accountId, keepBlocked: false);
  }

  /// finalized 接管路径必须等此前网络与 MLS 上下文全部关闭后再建立新上下文。 / The finalized takeover path must wait for the previous network and MLS context to be closed before establishing a new context.
  Future<void> _invalidateAccountContext(
    String accountId, {
    bool keepBlocked = true,
  }) async {
    _ensureActive();
    // 同步封住新 ready/realtime 入口，再开始任何 await；转换失败时保持 blocked， / Simultaneously seal the new ready/realtime entrance, and then start any await; keep blocked when the conversion fails,
    // 只能由明确的 converge/commit/discard 成功路径重新放行。 / It can only be re-released by the clear converge/commit/discard success path.
    _blockedAccountIds.add(accountId);
    _accountGenerations[accountId] = (_accountGenerations[accountId] ?? 0) + 1;
    if (_androidPushRegistration?.accountId == accountId) {
      _androidPushRegistration?.registration.dispose();
      _androidPushRegistration = null;
    }
    _mailboxRetryTimers.remove(accountId)?.cancel();
    _mailboxRetryAttempts.remove(accountId);
    _mailboxDrainRequested.remove(accountId);
    _mailboxMessageReceipts.removeWhere((key) => key.startsWith('$accountId|'));
    final realtimeHub = _realtimeHubs[accountId];
    if (realtimeHub != null) {
      await _closeRealtimeHub(realtimeHub);
    }
    final invalidatedFlights = _readyFlights.entries
        .where((entry) => entry.key.endsWith('|$accountId'))
        .toList(growable: false);
    for (final entry in invalidatedFlights) {
      if (identical(_readyFlights[entry.key], entry.value)) {
        final _ = _readyFlights.remove(entry.key);
        _trackInvalidatedReadyFlight(entry.value);
      }
    }
    final sessions = _realtimeSessions
        .where((session) => session.belongsToAccount(accountId))
        .toList(growable: false);
    final contexts = <ChatRuntimeAccountContext>{
      for (final context in _readyContexts.values)
        if (context.account.accountId == accountId) context,
      for (final context in _contextsPendingDisposal)
        if (context.account.accountId == accountId) context,
    };
    final key = _accountContextKeys.remove(accountId);
    if (key != null) {
      final context = _readyContexts.remove(key);
      if (context != null) {
        contexts.add(context);
      }
    }
    final failures = <String>[];
    for (final session in sessions) {
      await _captureCleanupFailure(
        '关闭账户 Chat 实时会话',
        () => _disposeRealtimeSession(session),
        failures,
      );
    }
    // 这里尚未持有 user ID lease，等待旧 build 完成不会与它自锁；generation 会让 / There is no user ID lease here, and waiting for the old build to be completed will not lock itself with it; generation will let
    // 完成结果在登记前自行 dispose，随后下面再复核 pending disposal。 / The completed result will be disposed by yourself before registration, and then review the pending disposal below.
    for (final entry in invalidatedFlights) {
      try {
        await entry.value;
      } catch (_) {
        // 初始化自身失败没有可复用上下文；dispose 失败会留在 pending 集合并重试。 / There is no reuseable context for the failure of initialization itself; the failure of dispose will remain in the pending collection and try again.
      }
    }
    contexts.addAll(
      _contextsPendingDisposal.where(
        (context) => context.account.accountId == accountId,
      ),
    );
    final byUserId = <String, List<ChatRuntimeAccountContext>>{};
    for (final context in contexts) {
      byUserId
          .putIfAbsent(
            context.account.userId,
            () => <ChatRuntimeAccountContext>[],
          )
          .add(context);
    }
    for (final entry in byUserId.entries) {
      await _captureCleanupFailure(
        '排空账户 Chat 文件操作',
        () => _runUserFileMutation(userId: entry.key, operation: () async {}),
        failures,
      );
    }
    // barrier 已确认此前 flow/build/file action 全部离开；此时不持 user ID lease 关闭 / Barrier has confirmed that all the previous flow/build/file action has left; at this time, it will be closed without user ID lease.
    // 网络与 OpenMLS 操作已经排空，避免“持 admin lease 等待一个正在等同一 / Network and OpenMLS operations have already been drained, preventing the deadlock in which an admin lease is held while waiting for a tail that is waiting for the same
    // lease 的 tail”自锁。 / lease to be released, causing a self-deadlock.
    for (final context in contexts) {
      await _captureCleanupFailure(
        '关闭账户 Chat 上下文',
        () => _disposeContext(context),
        failures,
      );
    }
    await invalidateProductAccount(accountId);
    if (failures.isNotEmpty) {
      throw StateError(failures.join('\n'));
    }
    if (!keepBlocked) {
      _blockedAccountIds.remove(accountId);
    }
  }

  void _trackInvalidatedReadyFlight(Future<ChatRuntimeAccountContext> flight) {
    if (!_readyFlightsPendingInvalidation.add(flight)) {
      return;
    }
    unawaited(
      flight.then<void>(
        (_) {
          _readyFlightsPendingInvalidation.remove(flight);
        },
        onError: (Object _, StackTrace _) {
          _readyFlightsPendingInvalidation.remove(flight);
        },
      ),
    );
  }

  static String directConversationId(String senderUserId, String peerUserId) {
    final members = [senderUserId, peerUserId]..sort();
    return 'dm:${members[0]}:${members[1]}';
  }

  Future<List<ChatDeliveryResult>> sendText({
    required String peerUserId,
    required String conversationId,
    required String text,
  }) async {
    final payload = ChatPayloadCodec.encode(ChatContent.text(text));
    await _savePendingDirectPayload(
      peerUserId: peerUserId,
      conversationId: conversationId,
      messageKind: ChatMessageKind.text,
      payload: payload,
    );
    return const <ChatDeliveryResult>[];
  }

  Future<void> sendTransfer({
    required String senderUserId,
    required String peerUserId,
    required String conversationId,
    required WalletTransferReference transfer,
  }) async {
    if (conversationId != directConversationId(senderUserId, peerUserId)) {
      throw StateError('链上转账消息与原私聊不一致');
    }
    await _savePendingDirectPayload(
      peerUserId: peerUserId,
      conversationId: conversationId,
      messageKind: ChatMessageKind.transfer,
      payload: ChatPayloadCodec.encode(ChatContent.transfer(transfer)),
      expectedSender: (userId: senderUserId, accountId: transfer.payerAccount),
    );
  }

  /// 先核对当前账户与宿主发送授权，再提交系统保护的本机待发记录。
  /// 私聊组、设备复核与 MLS 加密由后续出站任务处理。
  Future<String> _savePendingDirectPayload({
    required String peerUserId,
    required String conversationId,
    required ChatMessageKind messageKind,
    required String payload,
    ChatMediaDraft? media,
    ChatMediaLocalCommitNotifier? onLocalCommitted,
    bool scheduleDelivery = true,
    ({String userId, String accountId})? expectedSender,
  }) async {
    _ensureActive();
    final localMessageId = _newPendingMessageId(
      conversationId,
      DateTime.now().millisecondsSinceEpoch,
    );
    final reference =
        messageKind == ChatMessageKind.text ||
            messageKind == ChatMessageKind.sticker
        ? localMessageId
        : null;
    if (reference != null) {
      chatMessageTrace(reference, 'pending_start', 'ok');
    }
    final account = await _traceMessagePhase(
      reference,
      'pending_account',
      () => _readAccount(expectedAccountId: expectedSender?.accountId),
    );
    if (expectedSender != null && account.userId != expectedSender.userId) {
      throw StateError('链上转账消息的发送身份已变化');
    }
    // 已签转账先写本机待发送行，实际投递仍执行同一发送授权。
    if (messageKind != ChatMessageKind.transfer) {
      await _traceMessagePhase(reference, 'pending_authorization', () async {
        if (!await canSend(account.userId)) {
          throw StateError('当前会话尚未通过宿主发送授权');
        }
      });
    }
    final bindingToken = await _traceMessagePhase(
      reference,
      'pending_binding',
      () => _convergeBindingFence(account),
    );
    final createdAtMillis = DateTime.now().millisecondsSinceEpoch;
    final gateWait = reference == null ? null : (Stopwatch()..start());
    await _runBindingFileMutation(bindingToken, () async {
      if (reference != null) {
        chatMessageTrace(
          reference,
          'pending_store_wait',
          'ok',
          elapsedMicros: gateWait!.elapsedMicroseconds,
        );
      }
      if (media != null) {
        final content = ChatPayloadCodec.decode(payload);
        final attachmentId = content.attachmentId ?? '';
        if (!content.isMedia || attachmentId.isEmpty) {
          throw const FormatException('Chat 本地媒体待发送载荷无效');
        }
        await _copySentAttachmentToCacheMutation(
          bindingToken: bindingToken,
          conversationId: conversationId,
          attachmentId: attachmentId,
          fileName: media.fileName,
          contentType: media.contentType,
          sourcePath: media.sourcePath,
          byteSize: media.byteSize,
        );
      }
      await _traceMessagePhase(
        reference,
        'pending_store',
        () => _store.savePendingOutgoingMessage(
          bindingToken: bindingToken,
          ownerUserId: account.userId,
          currentAccountId: account.accountId,
          localMessageId: localMessageId,
          conversationId: conversationId,
          recipientUserId: peerUserId,
          messageKind: messageKind,
          payload: payload,
          createdAtMillis: createdAtMillis,
        ),
      );
    }, verifyTree: media != null, timingReference: reference);
    if (messageKind == ChatMessageKind.text ||
        messageKind == ChatMessageKind.sticker) {
      chatMessageTrace(localMessageId, 'pending_ready', 'ok');
    }
    await onLocalCommitted?.call();
    if (scheduleDelivery) {
      _schedulePendingOutgoing(
        account: account,
        recipientUserId: peerUserId,
        conversationId: conversationId,
      );
    }
    return localMessageId;
  }

  /// 本地待发送行已经成立后，网络/MLS 转换在后台按账户+会话保序执行。失败不删除 / After the local pending line is established, the network/MLS conversion is executed in the background according to the account + session order. Failure will not be deleted.
  /// 本地消息；实时重连、网络恢复或推送唤醒都会再次进入同一收敛入口。 / Local messages; real-time reconnection, network recovery or push wake-up will enter the same convergence entrance again.
  void _schedulePendingOutgoing({
    required ChatRuntimeAccount account,
    String? recipientUserId,
    required String conversationId,
    String? attachmentId,
    bool resetBackoff = true,
  }) {
    final key = '${account.accountId}|$conversationId';
    _outboundRetryTimers.remove(key)?.cancel();
    if (resetBackoff) {
      _outboundRetryAttempts.remove(key);
    }
    final activeHub = _realtimeHubs[account.accountId];
    if (activeHub != null && activeHub.outgoing != null) {
      activeHub.outgoingRequested = true;
      return;
    }
    unawaited(
      retryOutgoing(
            recipientUserId: recipientUserId,
            conversationId: conversationId,
          )
          .then((_) {
            _outboundRetryAttempts.remove(key);
          })
          .catchError((Object error) {
            final code = chatDiagnosticCode(error);
            if (attachmentId != null && code != 'outbound_retry_required') {
              chatAttachmentTrace(
                attachmentId,
                'first_dispatch_failure',
                error: error,
              );
            }
            debugPrint(
              '[ChatTrace] direction=outbound stage=delivery code=${chatDiagnosticCode(error)}',
            );
            if (error is ChatConnectionException &&
                error.code == 'dm_forbidden') {
              return;
            }
            final hub = _realtimeHubs[account.accountId];
            // 未就绪只等待同一Hub；不能由每个会话重新鉴权或重置网络退避。 / Not ready, just wait for the same Hub; cannot be re-identified or reset by each session.
            if (hub == null || hub.stopPhysical != null) {
              _schedulePendingOutgoingRetry(
                key: key,
                account: account,
                recipientUserId: recipientUserId,
                conversationId: conversationId,
              );
            }
          }),
    );
  }

  void _schedulePendingOutgoingRetry({
    required String key,
    required ChatRuntimeAccount account,
    required String? recipientUserId,
    required String conversationId,
  }) {
    if (_closed || _processWipeRequested) {
      return;
    }
    final attempt = _outboundRetryAttempts[key] ?? 0;
    if (attempt >= _outboundRetryDelays.length ||
        _outboundRetryTimers.containsKey(key)) {
      return;
    }
    _outboundRetryAttempts[key] = attempt + 1;
    late final Timer timer;
    timer = Timer(_outboundRetryDelays[attempt], () {
      if (!identical(_outboundRetryTimers[key], timer)) {
        return;
      }
      _outboundRetryTimers.remove(key);
      _schedulePendingOutgoing(
        account: account,
        recipientUserId: recipientUserId,
        conversationId: conversationId,
        resetBackoff: false,
      );
    });
    _outboundRetryTimers[key] = timer;
  }

  Future<bool> _prepareAttachmentAuthorization(
    ChatRuntimeAccount account, {
    required bool allowRefresh,
    String? expectedDeviceId,
    ChatBindingFenceToken? bindingToken,
  }) async {
    final allowed = await prepareAttachment(
      account,
      allowRefresh: allowRefresh,
      expectedDeviceId: expectedDeviceId,
    );
    _ensureActive();
    final current = await _readAccount(expectedAccountId: account.accountId);
    if (current.userId != account.userId ||
        current.bindingScope != account.bindingScope ||
        current.hostIndex != account.hostIndex) {
      throw StateError('附件授权期间账户绑定已变化');
    }
    if (bindingToken != null) {
      await _store.validateBindingFenceToken(bindingToken);
    }
    return allowed;
  }

  void _requireAttachmentSize(ChatMessageKind kind, int? byteSize) {
    if (byteSize == null || byteSize < 0) {
      throw StateError('附件大小无效');
    }
    if (mediaLimits.exceedsForKind(kind, byteSize)) {
      throw ChatMediaTooLargeException(
        byteSize: byteSize,
        limitBytes: mediaLimits.limitForKind(kind),
        kind: kind,
      );
    }
  }

  Future<void> _authorizeAttachment(ChatRuntimeAccountContext context) async {
    final account = context.account;
    Future<bool> prepare(bool refresh) => _prepareAttachmentAuthorization(
      account,
      allowRefresh: refresh,
      expectedDeviceId: context.deviceId,
      bindingToken: context.bindingToken,
    );
    if (await prepare(false)) return;

    // 已入队的上传与经 MLS 验证的收件续期共用同一账户绑定请求。
    final key = (
      account.userIdentity,
      account.accountId,
      context.deviceId,
      account.hostIndex,
    );
    final flight = _attachmentAuthorizations.putIfAbsent(key, () {
      late final Future<bool> task;
      void release() {
        if (identical(_attachmentAuthorizations[key], task)) {
          _attachmentAuthorizations.remove(key);
        }
      }

      task = prepare(true).then(
        (allowed) {
          if (allowed) {
            release();
          } else {
            Timer(const Duration(seconds: 5), release);
          }
          return allowed;
        },
        onError: (Object error, StackTrace stack) {
          Timer(const Duration(seconds: 5), release);
          Error.throwWithStackTrace(error, stack);
        },
      );
      return task;
    });
    if (!await flight) {
      throw StateError('宿主附件授权暂缓');
    }
    _ensureActive();
    await _store.validateBindingFenceToken(context.bindingToken);
  }

  Future<List<ChatDeliveryResult>> sendMedia({
    required String peerUserId,
    required String conversationId,
    required ChatMediaDraft media,
    ChatMediaLocalCommitNotifier? onLocalCommitted,
  }) async {
    final attachmentId = _newPendingAttachmentId(
      conversationId,
      DateTime.now().millisecondsSinceEpoch,
    );
    final account = await _attachmentStage(
      attachmentId,
      'send_authorization',
      () async {
        final account = await _readAccount();
        if (!await _prepareAttachmentAuthorization(
          account,
          allowRefresh: true,
        )) {
          throw StateError('宿主附件授权不可用');
        }
        _requireAttachmentSize(media.kind, media.byteSize);
        return account;
      },
    );
    final bindingToken = await _attachmentStage(
      attachmentId,
      'prepare_account',
      () => _convergeBindingFence(account),
    );
    final content = await _attachmentStage(
      attachmentId,
      'prepare_media',
      () => _prepareEncryptedMedia(
        bindingToken: bindingToken,
        conversationId: conversationId,
        attachmentId: attachmentId,
        media: media,
        peerUserId: peerUserId,
      ),
    );
    try {
      await _attachmentStage(
        attachmentId,
        'local_queue',
        () => _savePendingDirectPayload(
          peerUserId: peerUserId,
          conversationId: conversationId,
          messageKind: media.kind,
          payload: ChatPayloadCodec.encode(content),
          media: media,
          onLocalCommitted: onLocalCommitted,
          scheduleDelivery: false,
        ),
      );
      // 本机消息和待上传密文均已持久成立；网络初始化、encrypted object storage multipart 与 MLS / Local messages and encrypted messages to be uploaded have been permanently established; network initialization, encrypted object storage multipart and MLS
      // 控制消息统一交给后台保序队列，上传失败只保留这一条待重试消息。 / The control message is uniformly handed over to the background sequence queue. If the upload fails, only this message is kept for retry.
      _schedulePendingOutgoing(
        account: account,
        recipientUserId: peerUserId,
        conversationId: conversationId,
        attachmentId: attachmentId,
      );
      return const <ChatDeliveryResult>[];
    } on Object catch (error, stack) {
      try {
        final staged = await _pendingAttachmentUploadFile(
          bindingToken,
          conversationId,
          attachmentId,
        );
        await _runBindingFileMutation(bindingToken, () async {
          if (await staged.exists()) {
            await staged.delete();
          }
        });
      } on Object catch (cleanupError) {
        chatAttachmentTrace(
          attachmentId,
          'local_queue_cleanup',
          error: cleanupError,
        );
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// 按当前聊天设备叶子建立独立附件组；MLS状态和每块文件持久化分开取得短屏障。 / Establish an independent attachment group according to the current chat device leaf; separate the MLS status and the persistence of each file to obtain a short barrier.
  Future<ChatContent> _prepareEncryptedMedia({
    required ChatBindingFenceToken bindingToken,
    required String conversationId,
    required String attachmentId,
    required ChatMediaDraft media,
    String? peerUserId,
  }) => _runRuntimeOperation(() async {
    final account = await _readAccount(
      expectedAccountId: bindingToken.accountId,
    );
    final context = await _attachmentStage(
      attachmentId,
      'media_session',
      () => _readyContext(account),
    );
    if (context.bindingToken != bindingToken) {
      await _runBindingFileMutation(bindingToken, () async {});
    }
    final state = await _attachmentStage(attachmentId, 'media_roster', () {
      if (conversationId.startsWith('grp:')) {
        return context.crypto.groupState(conversationId);
      }
      if (peerUserId == null) {
        throw const ChatConnectionException('recipient_invalid');
      }
      return _ensureDirectGroup(
        context,
        conversationId,
        peerUserId,
        attachmentId,
        refreshDevices: false,
      );
    });
    final (audience, packages) = await _attachmentStage(
      attachmentId,
      'media_key_packages',
      () => _prepareAttachmentRoster(
        context,
        conversationId,
        peerUserId,
        attachmentId,
        state,
      ),
    );
    final roster = [...audience.memberIdentities]..sort();
    final self = '${context.account.userId}:${context.deviceId}';
    final engine = await _attachmentEngine(
      context,
      requireAudience: () async {
        final binding = conversationId.startsWith('dm:')
            ? await _readDirectGroup(context, conversationId)
            : const <int>[];
        final state = await context.crypto.groupState(
          binding.isEmpty ? conversationId : mlsGroupId(binding),
        );
        if (state.epoch != audience.epoch ||
            jsonEncode([...state.memberIdentities]..sort()) !=
                jsonEncode(roster)) {
          throw const _AttachmentAudienceChanged();
        }
      },
    );
    final target = await _pendingAttachmentUploadFile(
      bindingToken,
      conversationId,
      attachmentId,
    );
    try {
      // 非UI首次发送同样在原绑定围栏内准备保护根；后续路径/符号链接校验仍由MLS执行。 / The first non-UI transmission is also prepared to protect the root within the original binding fence; the subsequent path/symbol link verification is still performed by MLS.
      await _runBindingFileMutation(bindingToken, () async {
        final root = await _attachmentDirectoryForToken(bindingToken);
        await root.create(recursive: true);
      });
      final isGroup = conversationId.startsWith('grp:');
      Uint8List? sidecarBytes;
      ChatAttachmentSidecar? reference;
      final content = await _attachmentStage(
        attachmentId,
        'media_seal',
        () => engine.seal(
          attachmentId: attachmentId,
          byteSize: media.byteSize,
          source: File(media.sourcePath),
          target: target,
          members: roster,
          keyPackages: packages,
          contentBuilder: (d) {
            final welcome = base64UrlEncode(d.welcome).replaceAll('=', '');
            if (isGroup && sidecarBytes == null) {
              final bytes = Uint8List.fromList(utf8.encode(jsonEncode([welcome, d.members])));
              sidecarBytes = bytes;
              reference = (size: bytes.length, sha256: crypto_hash.sha256.convert(bytes).toString(), rosterSha256: chatAttachmentRosterDigest(d.members));
            }
            return ChatContent.media(
            kind: media.kind,
            attachmentId: attachmentId,
            fileName: media.fileName,
            mime: media.contentType,
            byteSize: media.byteSize,
            width: media.width,
            height: media.height,
            durationMs: media.durationMs,
            blurhash: media.blurhash,
            attachmentChatEpoch: audience.epoch,
            attachmentGroupId: d.groupId,
            attachmentWelcome: isGroup ? '' : welcome,
            attachmentMemberIdentities: isGroup ? const [] : d.members,
            groupSidecar: reference,
            senderIdentity: d.sender,
            attachmentChunkCount: d.chunkCount,
            plainSha256: d.plainSha256,
            cipherByteSize: d.cipherByteSize,
            cipherSha256: d.cipherSha256,
            );
          },
        ),
      );
      if (sidecarBytes case final bytes?) {
        await _runBindingFileMutation(bindingToken, () => File('${target.path}.roster').writeAsBytes(bytes, flush: true));
      }
      // 长处理结束后再核验；拒绝仍进入原MLS abort及临时文件清理分支。 / After the long processing, it will be verified; if you refuse, you will still enter the original MLS abort and temporary document cleaning branch.
      if (!await _prepareAttachmentAuthorization(
        account,
        allowRefresh: true,
        expectedDeviceId: context.deviceId,
        bindingToken: bindingToken,
      )) {
        throw StateError('宿主附件授权不可用');
      }
      _requireAttachmentSize(media.kind, media.byteSize);
      return content;
    } catch (error, stackTrace) {
      // 名册或附件授权失效后，清理只复核当前绑定，不再要求失效的名册或会员。 / After the authorization of the register or attachment is invalid, only the current binding will be reviewed, and the invalid list or membership will no longer be required.
      // 身份失效则禁止旧令牌写入，准确协议状态仍受七天过期清理约束。 / If the identity is invalid, the old token is prohibited from being written, and the accurate agreement status is still subject to the seven-day expiration clearance.
      try {
        final cleanup = await _attachmentEngine(context);
        await cleanup.abort(MlsAttachment.groupId(self, attachmentId));
      } catch (_) {
        debugPrint(
          '[ChatTrace] direction=attachment stage=cleanup code=attachment_cleanup_deferred',
        );
      }
      try {
        await _runBindingFileMutation(bindingToken, () async {
          if (await target.exists()) {
            await target.delete();
          }
        });
      } catch (_) {
        debugPrint(
          '[ChatTrace] direction=attachment stage=cleanup code=attachment_cleanup_deferred',
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  });

  Future<(GroupState, List<MlsKeyPackage>)> _prepareAttachmentRoster(
    ChatRuntimeAccountContext context,
    String conversationId,
    String? peer,
    String attachmentId,
    GroupState state,
  ) async {
    final self = '${context.account.userId}:${context.deviceId}';
    final recipients = membersFromMemberIdentities(
      state.memberIdentities.where((member) => member != self),
    );
    if (peer == null) {
      final packages = await _loadGroupKeyPackages(
        context,
        conversationId: conversationId,
        epoch: state.epoch,
        operationId: attachmentId,
        roster: state.memberIdentities,
      );
      return (state, packages);
    }
    final packages = <MlsKeyPackage>[];
    final inactive = <String>[];
    final users = recipients.map((member) => member.userId).toSet();
    final direct = await Future.wait([
      for (final user in users) _resolveKeyPackages(context, user, allowEmpty: true),
    ]);
    var index = 0;
    for (final user in users) {
      final available = {
        for (final package in direct[index++])
          package.deviceId: package,
      };
      for (final member in recipients.where(
        (member) => member.userId == user,
      )) {
        final package = available[member.deviceId];
        if (package != null) {
          packages.add(package);
          continue;
        }
        // 批量缺包可能是过期或字节预算，只有指定设备的明确回执才允许移除。
        try {
          packages.add(
            (await _resolveKeyPackages(
              context,
              user,
              deviceId: member.deviceId,
            )).single,
          );
        } on ChatConnectionException catch (error) {
          chatAttachmentTrace(attachmentId, 'media_device', error: error);
          if (error.code != 'not_found') rethrow;
          inactive.add(member.wireValue);
        }
      }
    }
    if (!packages.any((package) => package.userId == peer)) {
      throw const ChatConnectionException('key_package_unavailable');
    }
    if (inactive.isEmpty) return (state, packages);

    final updated = await _attachmentStage(
      attachmentId,
      'media_roster_commit',
      () async {
        final current = await context.crypto.groupState(state.groupId);
        if (current.epoch != state.epoch ||
            !setEquals(
              current.memberIdentities.toSet(),
              state.memberIdentities.toSet(),
            )) {
          throw const _AttachmentAudienceChanged();
        }
        final operation = _attachmentRosterOperation(state);
        var pending = await _pendingDirectCommit(context, operation);
        final stagedHere = pending == null;
        if (pending == null) {
          await context.crypto.withMessage(
            operation,
            () => context.crypto.removeMembers(state.groupId, inactive..sort()),
          );
          pending = await _pendingDirectCommit(context, operation);
        }
        if (pending == null) {
          throw const ChatConnectionException('commit_receipt_missing');
        }
        if (pending['epoch'] != state.epoch ||
            !setEquals(
              (pending['prior_member_identities'] as List)
                  .cast<String>()
                  .toSet(),
              state.memberIdentities.toSet(),
            )) {
          if (stagedHere) {
            await context.crypto.settlePendingCommit(
              operation,
              accepted: false,
            );
            await context.crypto.acknowledgeMessage(operation);
          }
          throw const _AttachmentAudienceChanged();
        }
        final result = await _submitDirectCommit(
          context,
          conversationId,
          operation,
          pending,
        );
        final expected = {
          self,
          for (final package in packages)
            '${package.userId}:${package.deviceId}',
        };
        if (!setEquals(result.memberIdentities.toSet(), expected)) {
          throw const _AttachmentAudienceChanged();
        }
        return result;
      },
    );
    return (updated, packages);
  }

  Future<MlsAttachment> _attachmentEngine(
    ChatRuntimeAccountContext context, {
    Future<void> Function()? requireAudience,
  }) async => MlsAttachment(
    crypto: context.crypto,
    store: context.stateStore ?? (throw StateError('附件MLS存储缺失')),
    identity: context.identity,
    protectedRoot: await _attachmentDirectoryForToken(context.bindingToken),
    mutate: <T>(operation) =>
        _runBindingFileMutation<T>(context.bindingToken, operation),
    requireCurrent: () async {
      _ensureActive();
      await _runBindingFileMutation(context.bindingToken, () async {});
      await requireAudience?.call();
    },
  );

  /// 上传后和发送控制前复核原聊天epoch/名册与当前设备资格，不扩大原附件收件集合。 / After uploading and before sending control, review the original chat epoch/roster and the current device qualification, and do not expand the original attachment receiving collection.
  Future<void> _requireAttachmentAudience(
    ChatRuntimeAccountContext context,
    String conversationId,
    ChatContent content,
  ) async {
    await _runBindingFileMutation(context.bindingToken, () async {});
    final binding = conversationId.startsWith('dm:')
        ? await _readDirectGroup(context, conversationId)
        : const <int>[];
    final state = await context.crypto.groupState(
      binding.isEmpty ? conversationId : mlsGroupId(binding),
    );
    final members = [...state.memberIdentities]..sort();
    if (state.epoch != content.attachmentChatEpoch ||
        !_attachmentRosterMatches(content, members) ||
        content.senderIdentity !=
            '${context.account.userId}:${context.deviceId}') {
      throw const _AttachmentAudienceChanged();
    }
    if (content.groupSidecar != null) return;
    final self = '${context.account.userId}:${context.deviceId}';
    final direct = conversationId.startsWith('dm:');
    for (final user in userIdsFromMemberIdentities(members)) {
      final packages = await _resolveKeyPackages(
        context,
        user,
        allowEmpty: direct,
      );
      for (final member in members.where(
        (m) => m != self && userIdFromMemberIdentity(m) == user,
      )) {
        if (packages
                .where(
                  (p) => '${p.userId}:${p.deviceId}' == member && p.lastResort,
                )
                .length !=
            1) {
          if (!direct) {
            throw const _AttachmentAudienceChanged();
          }
          try {
            // 分块完成后仍复核固定收件范围；批量截断不代表设备已失效。
            await _resolveKeyPackages(
              context,
              user,
              deviceId: MlsMemberIdentity.parse(member).deviceId,
            );
          } on ChatConnectionException catch (error) {
            if (error.code == 'not_found') {
              throw const _AttachmentAudienceChanged();
            }
            rethrow;
          }
        }
      }
    }
    await _runBindingFileMutation(context.bindingToken, () async {});
  }

  /// 当前绑定内只丢弃准确待发附件；远端清理不持有本机文件屏障。 / Only the exact attachments to be sent are discarded in the current binding; remote cleaning does not hold the local file barrier.
  Future<void> _discardPendingAttachment(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
  ) async {
    final content = pending.decoded.content;
    if (!content.isMedia) {
      throw StateError('只能终结准确附件操作');
    }
    final id = content.attachmentId!;
    await _store.markOutgoingDelivery(
      bindingToken: context.bindingToken,
      ownerUserId: context.account.userId,
      messageId: pending.localMessageId,
      state: ChatMessageDeliveryState.failed,
      errorMessage: 'chat_message_expired',
    );
    await _runBindingFileMutation(context.bindingToken, () async {
      final cipher = await _pendingAttachmentUploadFile(
        context.bindingToken,
        pending.conversationId,
        id,
      );
      final marker = await _pendingAttachmentUploadedMarker(
        context.bindingToken,
        pending.conversationId,
        id,
      );
      if (await cipher.exists()) {
        await cipher.delete();
      }
      if (await marker.exists()) {
        await marker.delete();
      }
    });
    try {
      await context.transport.abortAttachment(id);
    } catch (_) {
      // 本机已明确失败且不会重发；远端不透明对象继续受既有七天期限约束。 / This machine has clearly failed and will not be resent; remote opaque objects continue to be bound by the existing seven-day period.
      debugPrint(
        '[ChatTrace] direction=attachment stage=cleanup code=attachment_cleanup_deferred',
      );
    }
  }

  Future<File> _pendingAttachmentUploadFile(
    ChatBindingFenceToken bindingToken,
    String conversationId,
    String attachmentId,
  ) async => File(
    '${(await _attachmentDirectoryForToken(bindingToken)).path}'
    '/${_safePath(conversationId)}/.pending_upload/'
    '${_safePath(attachmentId)}.cipher',
  );

  Future<File> _pendingAttachmentUploadedMarker(
    ChatBindingFenceToken bindingToken,
    String conversationId,
    String attachmentId,
  ) async => File(
    '${(await _pendingAttachmentUploadFile(bindingToken, conversationId, attachmentId)).path}.uploaded',
  );

  /// 发送内置贴纸只走与文字相同的 OpenMLS 密文邮箱，不建立 WebRTC 连接。 / Send built-in stickers only through the OpenMLS Cidtext mailbox with the same text, and do not establish a WebRTC connection.
  Future<List<ChatDeliveryResult>> sendSticker({
    required String peerUserId,
    required String conversationId,
    required String packId,
    required String stickerId,
  }) async {
    final payload = ChatPayloadCodec.encode(
      ChatContent.sticker(packId: packId, stickerId: stickerId),
    );
    await _savePendingDirectPayload(
      peerUserId: peerUserId,
      conversationId: conversationId,
      messageKind: ChatMessageKind.sticker,
      payload: payload,
    );
    return const <ChatDeliveryResult>[];
  }

  // ==== 私密小群 ==== / ==== Private small group ====

  /// 建群：选联系人 user ID，读取其群聊公开包批量加入，创建者为 admin。 / Build a group: Select the contact user ID and read its group chat public package to join in batches. The creator is admin.
  Future<ChatGroup> createGroup({
    required String name,
    List<String> inviteeUserIds = const [],
  }) {
    return _runWithReadyContext((context) async {
      final users = inviteeUserIds.toSet()..remove(context.account.userId);
      final limit = await _groupGrowthLimit(context);
      GroupMembership.ensureCanCreate(inviteeCount: users.length, limit: limit);
      final groupId = newGroupId(context.account.userId);
      final invitees = users.isEmpty ? const <MlsKeyPackage>[] : await _loadGroupKeyPackages(
        context, conversationId: groupId, epoch: 0, operationId: _newNonce(),
        roster: users, invitation: true,
      );
      return _groupFlow(context).createGroup(
        groupId: groupId,
        name: name,
        userId: context.account.userId,
        localDeviceId: context.deviceId,
        invitees: invitees,
      );
    });
  }

  /// 加人(仅 admin)。 / Add people (admin only).
  Future<void> addGroupMembers({
    required String groupId,
    required List<String> inviteeUserIds,
  }) {
    return _runWithReadyContext((context) async {
      final group = await _store.readGroup(context.account.userId, groupId);
      if (group == null || group.leftLocally ||
          group.creatorUserId != context.account.userId) {
        throw const GroupMembershipException('只有群主可以扩大群成员范围');
      }
      final roster = group.memberUserIds.toSet();
      final users = inviteeUserIds.toSet().difference(roster);
      if (users.isEmpty) return;
      final limit = await _groupGrowthLimit(context);
      GroupMembership.ensureCanAdd(
        currentCount: roster.length, addingCount: users.length, limit: limit,
      );
      final state = await context.crypto.groupState(groupId);
      final invitees = await _loadGroupKeyPackages(
        context, conversationId: groupId, epoch: state.epoch, operationId: _newNonce(),
        roster: users, invitation: true,
      );
      await _groupFlow(context).addMembers(
        groupId: groupId,
        actorUserId: context.account.userId,
        actorDeviceId: context.deviceId,
        invitees: invitees,
      );
    });
  }

  Future<int> _groupGrowthLimit(ChatRuntimeAccountContext context) async {
    final session = await squareSessionProvider?.ensureChatSession();
    final account = context.account;
    if (session == null || session.userIdentity != account.userIdentity ||
        session.accountId != account.accountId || session.deviceId != context.deviceId) {
      throw const ChatConnectionException('invalid_session');
    }
    final limit = await MembershipAccess.groupMemberLimit(session, service: subscriptionService);
    if (limit == null) {
      throw const GroupMembershipException('尚未取得群成员上限');
    }
    if (limit == 0) {
      throw const ChatConnectionException('group_membership_required');
    }
    return limit;
  }

  /// 删人（仅 admin，按 user ID）。 / Delete people (only admin, by user ID).
  Future<void> removeGroupMembers({
    required String groupId,
    required List<String> targetUserIds,
  }) {
    return _runWithReadyContext((context) async {
      await _groupFlow(context).removeMembers(
        groupId: groupId,
        actorUserId: context.account.userId,
        actorDeviceId: context.deviceId,
        targetUserIds: targetUserIds,
      );
    });
  }

  /// 退群(本机标记已退,并发退群请求让 admin 重钥)。 / Leave the group: mark it left locally, while concurrent leave requests cause the administrator to rotate the keys.
  Future<void> leaveGroup(String groupId) {
    return _runWithReadyBinding((context) async {
      await _groupFlow(context).leaveGroup(groupId);
    });
  }

  /// 改群名(仅 admin)。 / Change the group name (admin only).
  Future<void> renameGroup({required String groupId, required String name}) {
    return _runWithReadyBinding((context) async {
      await _groupFlow(context).renameGroup(groupId, name);
    });
  }

  /// 群发文本。 / Send text in groups.
  Future<List<ChatDeliveryResult>> sendGroupText({
    required String groupId,
    required String text,
  }) {
    return _runWithReadyContext((context) async {
      if (!await canSend(context.account.userId)) {
        throw StateError('当前会话尚未通过宿主发送授权');
      }
      return _groupFlow(context).sendGroupText(
        groupId: groupId,
        senderUserId: context.account.userId,
        senderDeviceId: context.deviceId,
        text: text,
      );
    });
  }

  /// 群发内置贴纸(零字节,收端本地渲染)。 / Group sending built-in stickers (zero bytes, local rendering at the receiving end).
  Future<List<ChatDeliveryResult>> sendGroupSticker({
    required String groupId,
    required String packId,
    required String stickerId,
  }) {
    return _runWithReadyContext((context) async {
      if (!await canSend(context.account.userId)) {
        throw StateError('当前会话尚未通过宿主发送授权');
      }
      return _groupFlow(context).sendGroupSticker(
        groupId: groupId,
        senderUserId: context.account.userId,
        senderDeviceId: context.deviceId,
        packId: packId,
        stickerId: stickerId,
      );
    });
  }

  /// 群附件与直聊统一先落本机待发消息，再后台上传一次并扇出控制消息。 / Group attachments and direct chat are unified. First, the local message to be sent, and then upload it in the background and fan out the control message.
  Future<List<ChatDeliveryResult>> sendGroupAttachment({
    required String groupId,
    required ChatMediaDraft media,
    ChatMediaLocalCommitNotifier? onLocalCommitted,
  }) {
    return () async {
      final account = await _readAccount();
      if (!await _prepareAttachmentAuthorization(account, allowRefresh: true)) {
        throw StateError('宿主附件授权不可用');
      }
      _requireAttachmentSize(media.kind, media.byteSize);
      if (!await canSend(account.userId)) {
        throw StateError('当前会话尚未通过宿主发送授权');
      }
      final bindingToken = await _convergeBindingFence(account);
      final attachmentId = _newPendingAttachmentId(
        groupId,
        DateTime.now().millisecondsSinceEpoch,
      );
      final content = await _prepareEncryptedMedia(
        bindingToken: bindingToken,
        conversationId: groupId,
        attachmentId: attachmentId,
        media: media,
      );
      try {
        await _savePendingDirectPayload(
          peerUserId: groupId,
          conversationId: groupId,
          messageKind: media.kind,
          payload: ChatPayloadCodec.encode(content),
          media: media,
          onLocalCommitted: onLocalCommitted,
          scheduleDelivery: false,
        );
        _schedulePendingOutgoing(
          account: account,
          recipientUserId: groupId,
          conversationId: groupId,
        );
        return const <ChatDeliveryResult>[];
      } catch (_) {
        final staged = await _pendingAttachmentUploadFile(
          bindingToken,
          groupId,
          attachmentId,
        );
        if (await staged.exists()) {
          await staged.delete();
        }
        rethrow;
      }
    }();
  }

  Future<List<MlsKeyPackage>> _loadGroupKeyPackages(
    ChatRuntimeAccountContext context, {
    required String conversationId,
    required int epoch,
    required String operationId,
    required Iterable<String> roster,
    bool invitation = false,
  }) async {
    final selected = roster.toSet().toList()..sort();
    final expected = selected.toSet();
    if (!invitation) expected.remove('${context.account.userId}:${context.deviceId}');
    if (expected.isEmpty) throw const ChatConnectionException('key_package_unavailable');
    final complete = <String>{};
    final received = <String>{};
    final packages = <MlsKeyPackage>[];
    final digest = chatAttachmentRosterDigest(selected);
    String cursor = '';
    MlsKeyPackage? last;
    do {
      final query = GroupKeyPage.create()
        ..conversationId = conversationId
        ..epoch = Int64(epoch)
        ..operationId = operationId
        ..rosterSha256 = digest
        ..invitation = invitation
        ..cursor = cursor;
      if (invitation && cursor.isEmpty) query.invitees.addAll(selected);
      Future<({List<MlsKeyPackage> packages, String cursor})> read() async {
        await _store.validateBindingFenceToken(context.bindingToken);
        return context.transport.resolveGroupKeyPage(query);
      }
      late final ({List<MlsKeyPackage> packages, String cursor}) page;
      try {
        page = await read();
      } on ChatConnectionException catch (error) {
        switch (error.code) {
          case 'resource_limit':
            await Future<void>.delayed(const Duration(minutes: 1));
          case 'realtime_closed':
          case 'realtime_socket_failed':
          case 'realtime_command_timeout':
          case 'realtime_send_failed':
          case 'realtime_access_expired':
            break;
          default:
            rethrow;
        }
        page = await read();
      }
      await _store.validateBindingFenceToken(context.bindingToken);
      for (final key in page.packages) {
        final leaf = '${key.userId}:${key.deviceId}';
        final member = invitation ? key.userId : leaf;
        final earlier = last;
        if (!expected.contains(member) || !received.add(leaf) ||
            earlier != null && (key.userId.compareTo(earlier.userId) < 0 ||
                key.userId == earlier.userId && key.deviceId.compareTo(earlier.deviceId) <= 0)) {
          throw const ChatConnectionException('key_package_identity_invalid');
        }
        _validateKeyPackages([key], key.userId, deviceId: key.deviceId);
        complete.add(member);
        packages.add(key);
        last = key;
      }
      if (page.cursor.isNotEmpty && (page.cursor == cursor || page.packages.isEmpty)) {
        throw const ChatConnectionException('key_package_batch_invalid');
      }
      cursor = page.cursor;
    } while (cursor.isNotEmpty);
    if (!setEquals(complete, expected)) throw const ChatConnectionException('key_package_unavailable');
    if (epoch != 0) {
      final current = await context.crypto.groupState(conversationId);
      if (current.epoch != epoch ||
          !invitation && chatAttachmentRosterDigest(current.memberIdentities) != digest) {
        throw const ChatConnectionException('conflict');
      }
    }
    return packages;
  }

  /// 私聊恢复为双方登记设备读取原公开包。
  Future<List<MlsKeyPackage>> _fetchRecoveryKeyPackages(
    ChatRuntimeAccountContext context,
    List<String> inviteeUserIds,
  ) async {
    final packages = <MlsKeyPackage>[];
    for (final userId in inviteeUserIds) {
      final resolved = await _resolveKeyPackages(context, userId);
      for (final keyPackage in resolved) {
        if (keyPackage.userId != userId) {
          throw StateError('聊天服务模块返回的 KeyPackage user ID 与请求目标不一致');
        }
      }
      packages.addAll(resolved);
    }
    return packages;
  }

  Future<List<MlsKeyPackage>> _resolveKeyPackages(
    ChatRuntimeAccountContext context,
    String targetUserId, {
    String? deviceId,
    bool allowEmpty = false,
  }) async {
    final key = (targetUserId, deviceId, context._directDeviceCheckGeneration);
    final requests = context._keyPackageRequests;
    final request = requests.putIfAbsent(
      key,
      () => context.transport.resolveKeyPackages(
        targetUserId,
        deviceId: deviceId,
      ),
    );
    late final List<MlsKeyPackage> resolved;
    try {
      resolved = await request;
    } finally {
      if (identical(requests[key], request)) requests.remove(key);
    }
    return _validateKeyPackages(
      resolved,
      targetUserId,
      deviceId: deviceId,
      allowEmpty: allowEmpty,
    );
  }

  List<MlsKeyPackage> _validateKeyPackages(
    List<MlsKeyPackage> resolved,
    String targetUserId, {
    String? deviceId,
    bool allowEmpty = false,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if ((!allowEmpty && resolved.isEmpty) ||
        (deviceId != null && resolved.length > 1) ||
        resolved.any(
          (keyPackage) =>
              keyPackage.userId != targetUserId ||
              (deviceId != null && keyPackage.deviceId != deviceId) ||
              keyPackage.notBeforeMillis >= now ||
              keyPackage.notAfterMillis <= now ||
              !keyPackage.lastResort,
        )) {
      throw const ChatConnectionException('key_package_unavailable');
    }
    return resolved;
  }

  ChatGroupFlow<ChatBindingFenceToken> _groupFlow(
    ChatRuntimeAccountContext context,
  ) {
    return ChatGroupFlow<ChatBindingFenceToken>(
      crypto: context.crypto,
      submitCommit: context.transport.submitCommit,
      store: _store,
      bindingToken: context.bindingToken,
      ownerUserId: context.account.userId,
      userId: context.account.userId,
      currentAccountId: context.account.accountId,
      localDeviceId: context.deviceId,
      deliveryScheduler: (conversationId, delivery) =>
          _scheduleOutboundDelivery(context, conversationId, delivery),
      afterIncomingStore: (message, content) async =>
          _scheduleIncomingCloudAttachment(
            context,
            message.conversationId,
            content,
            messageId: message.messageId,
          ),
      deliverer: (message, _, recipientUserId, recipientDeviceId) {
        return ChatFlow.deliverWithTransport(
          transport: context.transport,
          message: message,
          recipientUserId: recipientUserId,
        );
      },
    );
  }

  /// 批量解析媒体在本机缓存中的绝对路径。字节未到达时不入结果，由 UI 显示占位。 / Batch parse the absolute path of the media in the local cache. When the byte does not arrive, it does not enter the result, and the place is displayed by the UI.
  /// 同一页面批次共用当前公开绑定和文件操作代次。 / The same page batch shares the current public binding and file operation generation.
  Future<Map<String, String>> resolveCachedMediaPaths({
    required String conversationId,
    required List<ChatContent> contents,
  }) async {
    final media = contents
        .where(
          (content) =>
              content.isMedia && (content.attachmentId?.isNotEmpty ?? false),
        )
        .toList(growable: false);
    if (media.isEmpty) {
      return const <String, String>{};
    }
    try {
      final account = await _readAccount();
      // 已有缓存只依赖本机绑定；离线冷启动也必须可展示。 / Existing caches only rely on local binding; offline cold start must also be displayed.
      final bindingToken = await _store.captureBindingFenceToken(
        _bindingForAccount(account),
      );
      // 整树保护由批量读取在租约内执行一次；外层继续检查根、租约和绑定。
      final paths = await _runBindingFileMutation(bindingToken, () async {
        final cacheDirectory = await _attachmentDirectoryForToken(bindingToken);
        final candidatePaths = [
          for (final content in media)
            ChatFlow.attachmentCachePath(
              conversationId: conversationId,
              attachmentId: content.attachmentId!,
              fileName: content.fileName ?? '',
              cacheDirectory: cacheDirectory,
            ),
        ];
        final lengths = await AttachmentVault.cachedLengths(candidatePaths);
        return Map<String, String>.unmodifiable({
          for (var i = 0; i < media.length; i++)
            if (lengths[i] == (media[i].byteSize ?? 0))
              media[i].attachmentId!: candidatePaths[i],
        });
      }, verifyTree: false, gateOperation: 'cached_media');
      // 进页只解析本机路径。入站事件负责自动补取，用户点原附件可主动重试。
      return paths;
    } catch (_) {
      return const <String, String>{};
    }
  }

  Future<ChatDownloadedAttachment> downloadAttachment({
    required String conversationId,
    required String controlPlaintext,
  }) => _runRuntimeOperation(() async {
    final content = ChatPayloadCodec.decode(controlPlaintext);
    if (!content.isMedia) {
      throw const FormatException('不是有效的 Chat 媒体控制消息');
    }
    final account = await _readAccount();
    final token = await _convergeBindingFence(account);
    final cached = await _runBindingFileMutation(token, () async {
      final cached = await _readAttachmentCache(token, conversationId, content);
      if (cached != null && content.kind == ChatMessageKind.audio) {
        await _verifyVoiceCopy(content, File(cached.filePath));
      } else if (cached != null && content.kind == ChatMessageKind.file &&
          await MlsAttachment.digest(File(cached.filePath)) != content.plainSha256) {
        throw const ChatConnectionException('attachment_cache_mismatch');
      }
      return cached;
    });
    if (cached != null) {
      // 本机播放不等会话就绪；后台只确认当前绑定下已收到的原附件。
      unawaited(
        _runRuntimeOperation(() async {
          if (!await _store.hasIncomingAttachment(
            bindingToken: token,
            conversationId: conversationId,
            attachmentId: content.attachmentId!,
            messageKind: content.kind,
          )) {
            return;
          }
          final context = await _readyContext(account);
          if (!_sameBindingToken(token, context.bindingToken)) return;
          await _downloadIncomingCloudAttachment(
            context,
            conversationId,
            content,
            cacheOnly: true,
          );
        }).catchError((Object error) {
          chatAttachmentTrace(content.attachmentId, 'cached_ack', error: error);
        }),
      );
      return cached;
    }
    final context = await _readyContext(account);
    await _downloadIncomingCloudAttachment(
      context,
      conversationId,
      content,
      waitForAck: false,
    );
    return _requireAttachmentCache(
      context.bindingToken,
      conversationId,
      content,
    );
  });

  Future<bool> exportVoiceAttachment({
    required String conversationId,
    required String messageId,
    required String controlPlaintext,
  }) async {
    final content = ChatPayloadCodec.decode(controlPlaintext);
    final account = await _readAccount();
    final token = await _store.captureBindingFenceToken(
      _bindingForAccount(account),
    );
    final source = await _runBindingFileMutation(token, () async {
      await _requireStoredVoice(
        token,
        conversationId,
        messageId,
        controlPlaintext,
        outgoing: true,
      );
      final path = ChatFlow.attachmentCachePath(
        cacheDirectory: await _attachmentDirectoryForToken(token),
        conversationId: conversationId,
        attachmentId: content.attachmentId!,
        fileName: content.fileName!,
      );
      if (!await AttachmentVault.hasCache(path)) {
        throw const ChatConnectionException('attachment_voice_source_missing');
      }
      final source = File(path);
      await _verifyVoiceCopy(content, source);
      return source;
    });
    return const ChatAttachmentPlatform().exportVoice(source, content.mime!);
  }

  Future<ChatDownloadedAttachment> restoreVoiceAttachment({
    required String conversationId,
    required String messageId,
    required String controlPlaintext,
    required File source,
  }) => _runWithReadyContext((context) async {
    final content = ChatPayloadCodec.decode(controlPlaintext);
    await _requireStoredVoice(
      context.bindingToken,
      conversationId,
      messageId,
      controlPlaintext,
      outgoing: false,
    );
    final id = content.attachmentId!;
    final key = '${context.account.accountId}|$conversationId|$id';
    final existing = _incomingAttachmentDownloads[key];
    if (existing != null) {
      // 自动下载可能因原前缀缺失而结束，之后才可以提供用户选择的副本。
      try {
        await existing.settled;
      } catch (_) {
        // 自动路径已记录原错误；手动路径保留自己的首错。
      }
    }
    await _downloadIncomingCloudAttachment(
      context,
      conversationId,
      content,
      messageId: messageId,
      waitForAck: false,
      localVoice: source,
    );
    return _requireAttachmentCache(
      context.bindingToken,
      conversationId,
      content,
    );
  });

  Future<void> _requireStoredVoice(
    ChatBindingFenceToken token,
    String conversationId,
    String messageId,
    String controlPlaintext, {
    required bool outgoing,
  }) async {
    if (!await _store.hasStoredVoice(
      bindingToken: token,
      conversationId: conversationId,
      messageId: messageId,
      controlPlaintext: controlPlaintext,
      outgoing: outgoing,
    )) {
      throw const ChatConnectionException('attachment_voice_message_missing');
    }
  }

  Future<void> _verifyVoiceCopy(ChatContent content, File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != content.byteSize ||
        await MlsAttachment.digest(file) != content.plainSha256) {
      throw const ChatConnectionException('attachment_voice_copy_mismatch');
    }
  }

  Future<ChatDownloadedAttachment?> _readAttachmentCache(
    ChatBindingFenceToken bindingToken,
    String conversationId,
    ChatContent content,
  ) async {
    return ChatFlow.readCachedAttachment(
      conversationId: conversationId,
      attachmentId: content.attachmentId!,
      fileName: content.fileName!,
      contentType: content.mime!,
      clearByteSize: content.byteSize!,
      cacheDirectory: await _attachmentDirectoryForToken(bindingToken),
      plainDirectory: await _plainDirectoryForBinding(bindingToken),
    );
  }

  Future<ChatDownloadedAttachment> _requireAttachmentCache(
    ChatBindingFenceToken token,
    String conversationId,
    ChatContent content,
  ) async =>
      await _runBindingFileMutation<ChatDownloadedAttachment?>(
        token,
        () => _readAttachmentCache(token, conversationId, content),
      ) ??
      (throw StateError('附件尚未完成设备间传输'));

  Future<void> deleteLocalConversation(
    String conversationId, {
    void Function()? onCommitted,
  }) {
    return _runWithReadyBinding((context) async {
      final bindingToken = context.bindingToken;
      await _store.deleteConversation(
        context.account.userId,
        conversationId,
        bindingToken: bindingToken,
      );
      onCommitted?.call();
      // 保持文件围栏直到旧缓存清除；列表已能看见后续提交的新会话。
      final attachments = await _attachmentDirectoryForToken(bindingToken);
      final old = Directory('${attachments.path}/${_safePath(conversationId)}');
      if (await old.exists()) await old.delete(recursive: true);
    });
  }

  /// 服务端账户注销成功后，协调关闭该 user ID 的 Chat 上下文并清除全部本机 Chat 数据。 / After the server account is successfully logged out, coordinate to close the Chat context of the user ID and clear all the local Chat data.
  ///
  /// service 只调用本运行态边界，禁止直接绕过上下文/文件收口去删 ChatStore。 / Service only calls the running state boundary, and it is forbidden to directly bypass the context/file closing to delete ChatStore.
  Future<void> clearAllForUserId({
    required String userId,
    required String accountId,
  }) async {
    final binding = await accountSecurity?.readIdentityBindingForAccountId(
      accountId,
    );
    final user = binding?.userIdentity;
    final directory =
        user == null || user.cidNumber != userId || _stateStoreFactory != null
        ? userId
        : await _mlsDirectoryOwner(user);
    final accountIds = <String>{accountId};
    for (final context in <ChatRuntimeAccountContext>{
      ..._readyContexts.values,
      ..._contextsPendingDisposal,
    }) {
      if (context.account.userId == userId) {
        accountIds.add(context.account.accountId);
      }
    }
    for (final session in _realtimeSessions) {
      if (session.ownerUserId == userId && session.accountId != null) {
        accountIds.add(session.accountId!);
      }
    }
    for (final id in accountIds) {
      await _invalidateAccountContext(id);
    }
    return _runUserFileMutation(
      userId: userId,
      operation: () async {
        _ensureActive();
        await _store.clearAllForUserId(userId);
        await MlsStateStore.erase(userId: userId, directoryOwner: directory);

        final documentsRoot = (await _documentsDirectoryProvider()).absolute;
        final userDirectory = Directory(
          '${documentsRoot.path}${Platform.pathSeparator}chat'
          '${Platform.pathSeparator}by_user'
          '${Platform.pathSeparator}${_ownerPath(userId)}',
        ).absolute;
        if (userDirectory.path == userDirectory.parent.path ||
            !userDirectory.path.startsWith(
              '${documentsRoot.path}${Platform.pathSeparator}chat'
              '${Platform.pathSeparator}by_user${Platform.pathSeparator}',
            )) {
          throw StateError('Chat user ID 清理目录越过本机 Chat 边界');
        }
        final type = await FileSystemEntity.type(
          userDirectory.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.link) {
          await Link(userDirectory.path).delete();
        } else if (type != FileSystemEntityType.notFound) {
          await userDirectory.delete(recursive: true);
        }

        final prefs = await _prefs;
        final safeUser = _safePath(userId);
        final staleKeys = prefs.getKeys().where(
          (key) =>
              (key.startsWith('$_kPushRegistrationPrefix.') &&
              key.contains('.$safeUser.')),
        );
        for (final key in staleKeys.toList(growable: false)) {
          await prefs.remove(key);
        }
      },
    );
  }

  /// 重试设备本机队列中的消息与附件上传。 / Retry the upload of messages and attachments in the local queue of the device.
  ///
  /// 媒体先完成私有 encrypted object storage 密文上传，再发送端到端加密控制消息；附件网络失败只保留 / The media first completes the private encrypted object storage ciphertext upload, and then sends the end-to-end encryption control message; the attachment network fails to keep only
  /// 当前本机 pending，不得越过同会话顺序或阻塞其它会话。 / At present, the machine is pending, and must not cross the same session order or block other sessions.
  static bool _messageExpired(int created, int now) =>
      now - created >= chatMessageRetention.inMilliseconds;

  /// 在本地有效围栏内先终结过期项；没有可发送内容不为补发建立网络。 / End the expired items within the local valid fence first; if there is no content that can be sent, the network will not be established for reissue.
  Future<bool> _prepareOutgoing(
    ChatRuntimeAccount account, {
    String? recipientUserId,
    String? conversationId,
  }) async {
    final token = await _convergeBindingFence(account);
    final pending = await _store.readPendingOutgoingMessages(
      bindingToken: token,
      ownerUserId: account.userId,
      currentAccountId: account.accountId,
      recipientUserId: recipientUserId,
      conversationId: conversationId,
    );
    final queued = await _store.readQueuedMessages(
      bindingToken: token,
      ownerUserId: account.userId,
      recipientUserId: recipientUserId,
      conversationId: conversationId,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    var available = false, changed = false;
    for (final item in pending) {
      if (_messageExpired(item.createdAtMillis, now)) {
        await _expirePendingOutgoing(token, account, item);
        changed = true;
      } else {
        available = true;
      }
    }
    for (final item in queued) {
      EncryptedMessage? message;
      try {
        message = EncryptedMessage.fromBuffer(item.messageBytes);
      } catch (_) {
        /* 下方统一终结坏队列。 / The following is the unified end of the bad queue. */
      }
      if (message == null ||
          _messageExpired(message.createdAtMillis.toInt(), now)) {
        await _store.markOutgoingDelivery(
          bindingToken: token,
          ownerUserId: account.userId,
          messageId: item.messageId,
          state: ChatMessageDeliveryState.failed,
          errorMessage: message == null
              ? 'chat_message_invalid'
              : 'chat_message_expired',
        );
        changed = true;
      } else {
        available = true;
      }
    }
    final hub = _realtimeHubs[account.accountId];
    if (changed && hub != null) {
      await _notifyRealtimeHub(hub);
    }
    return available;
  }

  Future<int> retryOutgoing({
    String? recipientUserId,
    String? conversationId,
  }) => _runRuntimeOperation(() async {
    if (_receiveOnly) return 0;
    final account = await _readAccount();
    final activeHub = _realtimeHubs[account.accountId];
    if (activeHub?.stopPhysical == null &&
        !await _prepareOutgoing(
          account,
          recipientUserId: recipientUserId,
          conversationId: conversationId,
        )) {
      return 0;
    }
    final hub = await _realtimeHub(account);
    final existing = hub.outgoing;
    if (existing != null) return existing;
    // 无页面监听的一次发送仍复用同一Hub，完成后释放这次订阅租约。 / A transmission without page monitoring still reuses the same Hub, and release this subscription lease after completion.
    final temporary = hub.listeners.isEmpty
        ? _ChatRealtimeListener(
            onNotice: () async {},
            onConnectionChanged: null,
          )
        : null;
    if (temporary != null) {
      hub.listeners.add(temporary);
    }
    late final Future<int> flight;
    flight =
        (() async {
          final dispatchId =
              '${identityHashCode(hub)}:${DateTime.now().microsecondsSinceEpoch}';
          chatMessageTrace(dispatchId, 'session_prepare_start', 'ok');
          late final ChatRuntimeAccountContext context;
          try {
            if (hub.stopPhysical == null) {
              if (!await _ensureRealtimeHubConnected(hub)) {
                throw const ChatConnectionException('realtime_reconnecting');
              }
            }
            context = await _readyContext(account);
          } catch (error) {
            chatMessageTrace(
              dispatchId,
              'session_prepare_end',
              chatDiagnosticCode(error),
            );
            rethrow;
          }
          chatMessageTrace(dispatchId, 'session_prepare_end', 'ok');
          // 一个账户只有一个真实出站编排，各会话的失败在转换内部隔离。 / An account has only one real outbound arrangement, and the failure of each session is isolated in the conversion.
          var sent = 0;
          Object? failure;
          StackTrace? failureStack;
          do {
            hub.outgoingRequested = false;
            try {
              sent += await _flushOutgoing(context, dispatchId);
              failure = null;
            } on Object catch (error, stack) {
              failure = error;
              failureStack = stack;
            }
          } while (!hub.closed && hub.outgoingRequested);
          if (failure != null) {
            Error.throwWithStackTrace(failure, failureStack!);
          }
          return sent;
        })().whenComplete(() async {
          if (identical(hub.outgoing, flight)) {
            hub.outgoing = null;
            if (hub.outgoingRequested && !hub.closed) {
              hub.outgoingRequested = false;
              // 帧回执和唤醒可能先后完成，保留最后一次未消费的唤醒。
              unawaited(
                retryOutgoing().then<void>(
                  (_) {},
                  onError: (Object error) {
                    return _scheduleRemainingOutgoing(account);
                  },
                ),
              );
            }
          }
          if (temporary != null) {
            hub.listeners.remove(temporary);
            if (hub.listeners.isEmpty) {
              await _closeRealtimeHub(hub);
            }
          }
        });
    hub.outgoing = flight;
    return flight;
  });

  Future<void> _scheduleRemainingOutgoing(ChatRuntimeAccount account) async {
    final hub = _realtimeHubs[account.accountId];
    if (hub == null || hub.stopPhysical == null) {
      return;
    }
    final token = await _convergeBindingFence(account);
    final pending = await _store.readPendingOutgoingMessages(
      bindingToken: token,
      ownerUserId: account.userId,
      currentAccountId: account.accountId,
    );
    final queued = await _store.readQueuedMessages(
      bindingToken: token,
      ownerUserId: account.userId,
    );
    final conversations = <String, String>{
      for (final row in pending) row.conversationId: row.recipientUserId,
    };
    for (final row in queued) {
      try {
        final m = EncryptedMessage.fromBuffer(row.messageBytes);
        conversations[m.conversationId] = m.recipientUserId;
      } catch (_) {
        /* 下轮本地准备统一终结。 / The next round is ready to end uniformly. */
      }
    }
    for (final row in conversations.entries) {
      _schedulePendingOutgoingRetry(
        key: '${account.accountId}|${row.key}',
        account: account,
        recipientUserId: row.value,
        conversationId: row.key,
      );
    }
  }

  Future<int> _flushOutgoing(
    ChatRuntimeAccountContext context,
    String dispatchId,
  ) {
    chatMessageTrace(dispatchId, 'gate_requested', 'ok');
    return _outboundDeliveryGate.run(context.account.accountId, () async {
      chatMessageTrace(dispatchId, 'gate_entered', 'ok');
      var sent = 0;
      String? deliveryError;
      var requeued = false;
      final failedGroups = <(String, String)>{};
      Future<void> deliver(List<ChatQueuedMessage>? queued) async {
        final result = await _retryQueuedMessages(
          context,
          queued: queued,
          failedGroups: failedGroups,
          timingReference: dispatchId,
        );
        sent += result.sent;
        deliveryError ??= result.errorCode;
        requeued |= result.requeued;
      }

      // Old ciphertext keeps its order. Newly committed rows are submitted by
      // the same delivery path without waiting for the remaining preparation.
      await deliver(null);
      var pendingError = await _flushPendingOutgoing(
        context,
        dispatchId,
        deliver,
      );
      if (requeued) {
        final recovered = await _flushPendingOutgoing(
          context,
          dispatchId,
          deliver,
        );
        if (pendingError == null || pendingError == 'outbound_retry_required') {
          pendingError = recovered ?? pendingError;
        }
      }
      final hub = _realtimeHubs[context.account.accountId];
      if (hub != null && (pendingError != null || requeued)) {
        unawaited(_notifyRealtimeHub(hub));
      }
      if (pendingError != null || deliveryError != null) {
        throw ChatConnectionException(
          pendingError == 'outbound_retry_required'
              ? deliveryError ?? pendingError!
              : pendingError ?? deliveryError!,
        );
      }
      return sent;
    });
  }

  /// 把本机系统保护存储中的待发送行按会话顺序转换为正式 MLS Message。 / Convert the pending lines in the native system protection storage to the official MLS Message in the order of the session.
  ///
  /// 直聊附件的 encrypted object storage 上传不是 MLS 操作，必须先移出会话门闩独立执行；否则一张 / The encrypted object storage upload of the direct chat attachment is not an MLS operation, and must be moved out of the session latch for independent execution; otherwise, a
  /// 上传缓慢的图片会把同会话后续文字、表情和贴纸全部堵在本机 pending。附件 / Uploading pictures slowly will block all the follow-up text, expressions and stickers of the same conversation in this machine pending. Attachment
  /// 上传完成后重新进入本方法生成控制 Message，所有 MLS 状态改写仍只发生在 / After the upload is completed, re-enter this method to generate control Message, and all MLS state rewriting still only occurs in
  /// 会话门闩内。群聊保持严格顺序，不越过尚未上传的媒体。 / Inside the conversation latch. Group chats maintain a strict order and do not cross the media that has not been uploaded.
  Future<String?> _flushPendingOutgoing(
    ChatRuntimeAccountContext context,
    String dispatchId,
    Future<void> Function(List<ChatQueuedMessage>) deliver,
  ) async {
    // FCM 后台 isolate 只补拉、验密、落库和通知；出站队列只属于前台主 / The FCM background isolate only catches up, verifies and decrypts, persists messages, and sends notifications; the outbound queue belongs exclusively to the foreground main
    // isolate。禁止推送唤醒后重复 prepare/abort 同一附件。 / Isolate. It is forbidden to repeat the same prepare/abort attachment after waking up.
    if (_receiveOnly) {
      return null;
    }
    final pending = await _traceMessagePhase(
      dispatchId,
      'pending_queue_read',
      () => _store.readPendingOutgoingMessages(
        bindingToken: context.bindingToken,
        ownerUserId: context.account.userId,
        currentAccountId: context.account.accountId,
      ),
    );
    final nowMillis = DateTime.now().millisecondsSinceEpoch;
    final failedConversations = <String>{};
    Future<bool>? transferAuthorization;
    var retryNeeded = false;
    String? firstError;
    for (final item in pending) {
      if (failedConversations.contains(item.conversationId)) {
        continue;
      }
      if (_messageExpired(item.createdAtMillis, nowMillis)) {
        await _expirePendingOutgoing(
          context.bindingToken,
          context.account,
          item,
        );
        continue;
      }
      try {
        final payload = item.decoded;
        final content = payload.content;
        if (content.kind != item.messageKind) {
          throw StateError('Chat 本地待发送消息类型与载荷不一致');
        }
        if (content.kind == ChatMessageKind.transfer &&
            !await (transferAuthorization ??= canSend(
              context.account.userId,
            ))) {
          failedConversations.add(item.conversationId);
          continue;
        }
        File? uploaded;
        if (content.isMedia && !item.conversationId.startsWith('grp:')) {
          uploaded = await _readyDirectAttachment(context, item, content);
          if (uploaded == null) {
            retryNeeded = true;
            // 直聊附件在后台续期和上传，后续消息仍可生成 MLS 密文。
            continue;
          }
        }
        if (item.messageKind == ChatMessageKind.text ||
            item.messageKind == ChatMessageKind.sticker) {
          chatMessageTrace(
            item.localMessageId,
            'pending_selected',
            'ok',
            dispatchId: dispatchId,
          );
        }
        await _sendPendingOutgoing(context, item, payload, uploaded, deliver);
      } on Object catch (error) {
        if (error is ChatConnectionException && error.code == 'dm_forbidden') {
          await _store.markOutgoingDelivery(
            bindingToken: context.bindingToken,
            ownerUserId: context.account.userId,
            messageId: item.localMessageId,
            state: ChatMessageDeliveryState.failed,
            errorMessage: 'dm_forbidden',
          );
          continue;
        }
        if (error is _AttachmentAudienceChanged) {
          await _discardPendingAttachment(context, item);
          continue;
        }
        final code = chatDiagnosticCode(error);
        firstError ??= code;
        chatMessageTrace(item.localMessageId, 'prepare_failed', code);
        failedConversations.add(item.conversationId);
      }
    }
    return firstError ??
        (retryNeeded || failedConversations.isNotEmpty
            ? 'outbound_retry_required'
            : null);
  }

  Future<void> _expirePendingOutgoing(
    ChatBindingFenceToken token,
    ChatRuntimeAccount account,
    ChatPendingOutgoingMessage pending,
  ) async {
    await _store.markOutgoingDelivery(
      bindingToken: token,
      ownerUserId: account.userId,
      messageId: pending.localMessageId,
      state: ChatMessageDeliveryState.failed,
      errorMessage: 'chat_message_expired',
    );
    final content = pending.decoded.content;
    final attachmentId = content.attachmentId ?? '';
    if (!content.isMedia || attachmentId.isEmpty) {
      return;
    }
    await _runBindingFileMutation(token, () async {
      final staged = await _pendingAttachmentUploadFile(
        token,
        pending.conversationId,
        attachmentId,
      );
      final uploaded = await _pendingAttachmentUploadedMarker(
        token,
        pending.conversationId,
        attachmentId,
      );
      if (await uploaded.exists()) {
        try {
          await uploaded.delete();
        } catch (_) {
          // 过期状态已经落库；残留标记随会话本地清理收口。 / The expired state is already persisted; residual markers are removed by local conversation cleanup.
        }
      }
      try {
        if (await staged.exists()) {
          await staged.delete();
        }
      } catch (_) {
        // 过期状态已经落库；残留密文随会话本地清理收口。 / The expired state is already persisted; residual ciphertext is removed by local conversation cleanup.
      }
    });
  }

  /// 原附件从标记检查到上传结束共用一次进程内独占。
  Future<File?> _readyDirectAttachment(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
    ChatContent content,
  ) async {
    final id = content.attachmentId!;
    if (!_mediaBytesInFlight.add(id)) return null;
    var uploadStarted = false;
    try {
      final marker = await _pendingAttachmentUploadedMarker(
        context.bindingToken,
        pending.conversationId,
        id,
      );
      if (await marker.exists()) return marker;
      uploadStarted = _schedulePendingMediaUpload(
        context,
        pending,
        content,
        marker,
      );
      return null;
    } finally {
      if (!uploadStarted) _mediaBytesInFlight.remove(id);
    }
  }

  bool _schedulePendingMediaUpload(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
    ChatContent content,
    File marker,
  ) {
    final attachmentId = content.attachmentId!;
    final retryAt = _mediaUploadRetryAt[attachmentId];
    if (retryAt != null && DateTime.now().isBefore(retryAt)) {
      return false;
    }
    if (_mediaUploadBusy) {
      chatMessageTrace(attachmentId, 'upload_slot_wait', 'ok');
      return false;
    }
    _mediaUploadBusy = true;
    chatMessageTrace(attachmentId, 'upload_slot_acquired', 'ok');
    final upload = _runRuntimeOperation(
      () => _uploadPendingDirectAttachment(context, pending, content, marker),
    ).whenComplete(() {
      _mediaBytesInFlight.remove(attachmentId);
      _mediaUploadBusy = false;
    });
    unawaited(
      upload.then<void>((_) {
        _mediaUploadFailures.remove(attachmentId);
        _mediaUploadRetryAt.remove(attachmentId);
        _schedulePendingOutgoing(
          account: context.account,
          recipientUserId: pending.recipientUserId,
          conversationId: pending.conversationId,
        );
      }).catchError((Object error) async {
        if (!_mediaUploadFailures.containsKey(attachmentId)) {
          chatAttachmentTrace(
            attachmentId,
            'first_upload_failure',
            error: error,
          );
        }
        if (error is _AttachmentAudienceChanged) {
          await _discardPendingAttachment(context, pending);
          return;
        }
        final failures = (_mediaUploadFailures[attachmentId] ?? 0) + 1;
        _mediaUploadFailures[attachmentId] = failures;
        final delay = switch (failures) {
          1 => const Duration(seconds: 5),
          2 => const Duration(seconds: 15),
          3 => const Duration(minutes: 1),
          _ => const Duration(minutes: 5),
        };
        _mediaUploadRetryAt[attachmentId] = DateTime.now().add(delay);
        // 每条附件独立有界退避，禁止同一会话中的多条失败附件每两秒共同 / Each attachment has an independent boundary, and multiple failed attachments in the same session are prohibited from being common every two seconds.
        // prepare/abort；普通文字、表情和贴纸不经过该等待。 / Prepare/abort; ordinary text, emojis and stickers do not have to wait.
        unawaited(
          Future<void>.delayed(
            delay,
            () => _schedulePendingOutgoing(
              account: context.account,
              recipientUserId: pending.recipientUserId,
              conversationId: pending.conversationId,
            ),
          ),
        );
        // 当前失败附件进入退避后立即调度下一条；单并发只限制附件字节， / As soon as the failed attachment enters backoff, schedule the next one; the concurrency limit of one applies only to attachment bytes,
        // 不限制普通消息，也不会让一条坏附件占住全队列。 / Don't limit ordinary messages, and don't let a bad attachment occupy the whole queue.
        _schedulePendingOutgoing(
          account: context.account,
          recipientUserId: pending.recipientUserId,
          conversationId: pending.conversationId,
        );
      }),
    );
    return true;
  }

  /// 对象授权取原附件成员，排除本设备；同CID其他设备仍需下载权限。 / The object authorizes the original accessory member and excludes this device; other devices with CID still need download permission.
  List<String> _attachmentRecipientUserIds(ChatContent content) =>
      userIdsFromMemberIdentities(
        content.attachmentMemberIdentities!.where(
          (member) => member != content.senderIdentity,
        ),
      );

  Future<void> _uploadPendingDirectAttachment(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
    ChatContent content,
    File uploaded,
  ) async {
    final attachmentId = content.attachmentId ?? '';
    final cipherByteSize = content.cipherByteSize ?? -1;
    final cipherSha256 = content.cipherSha256 ?? '';
    if (attachmentId.isEmpty || cipherByteSize < 1 || cipherSha256.isEmpty) {
      throw StateError('Chat 本地待发送附件密文元数据无效');
    }
    final staged = await _pendingAttachmentUploadFile(
      context.bindingToken,
      pending.conversationId,
      attachmentId,
    );
    try {
      await _attachmentStage(
        attachmentId,
        'upload_authorization',
        () => _authorizeAttachment(context),
      );
      _requireAttachmentSize(content.kind, content.byteSize);
      if (!await staged.exists() || await staged.length() != cipherByteSize) {
        throw StateError('Chat 本地待上传附件密文缺失');
      }
      await context.transport.uploadEncryptedAttachment(
        attachmentId: attachmentId,
        recipientUserIds: _attachmentRecipientUserIds(content),
        cipherFile: staged,
        cipherByteSize: cipherByteSize,
        cipherSha256: cipherSha256,
        createdAtMillis: pending.createdAtMillis,
      );
      await _requireAttachmentAudience(
        context,
        pending.conversationId,
        content,
      );
      await _runBindingFileMutation(
        context.bindingToken,
        () => uploaded.writeAsString('uploaded', flush: true),
      );
    } catch (_) {
      // 未知上传/完成结果保留原密文与同 ID 元数据，下次先核对幂等完成回执。 / If the upload or completion outcome is unknown, preserve the original ciphertext and metadata with the same ID; on the next attempt, first verify the idempotent completion receipt.
      rethrow;
    }
    try {
      await _runBindingFileMutation(
        context.bindingToken,
        () => staged.delete(),
      );
    } catch (_) {
      // 上传标记已持久成立；原帧文件残留由准确会话清理。 / The upload mark has been permanently established; the original frame file residue is cleaned up by the accurate session.
    }
  }

  Future<List<int>> _readDirectGroup(
    ChatRuntimeAccountContext context,
    String conversationId, {
    bool refresh = false,
  }) async {
    final cached = context._groupBindings[conversationId];
    if (!refresh && cached != null) return cached;
    final id = await context.transport.resolveGroup(conversationId);
    if (!listEquals(cached, id)) {
      context._checkedDirectDevices.remove(conversationId);
      if (context._directPreload?.conversationId == conversationId) {
        context._directPreload = null;
      }
    }
    if (id.isEmpty) {
      context._groupBindings.remove(conversationId);
    } else {
      context._groupBindings[conversationId] = id;
    }
    return id;
  }

  /// 只提前核验已知私聊的设备名册，实际发送仍核对原组和 epoch。
  Future<void> precheckDirectDevices({
    required String accountId,
    required String conversationId,
    required String peer,
  }) async {
    final hub = _realtimeHubs[accountId];
    final stop = hub?.stopPhysical;
    final context = _readyContexts[_accountContextKeys[accountId]];
    final group = context?._groupBindings[conversationId];
    if (_closed || hub == null || stop == null || context == null || group == null ||
        context._checkedDirectDevices.contains(conversationId) ||
        context._directPreload?.conversationId == conversationId ||
        directConversationId(context.account.userId, peer) != conversationId) {
      return;
    }
    final generation = context._directDeviceCheckGeneration;
    final accountGeneration = _accountGenerations[accountId] ?? 0;
    bool isCurrent() =>
        identical(hub.stopPhysical, stop) &&
        identical(_readyContexts[_accountContextKeys[accountId]], context) &&
        generation == context._directDeviceCheckGeneration &&
        listEquals(group, context._groupBindings[conversationId]);
    final result = _runRuntimeOperation(() async {
      try {
        final local = await _runBindingFileMutation(
          context.bindingToken,
          () => _readLocalDirectGroup(context, mlsGroupId(group), null),
          verifyTree: false,
          gateOperation: 'direct_precheck',
        );
        if (local.rosterCommit != null || !isCurrent() ||
            context._checkedDirectDevices.contains(conversationId)) {
          return null;
        }
        final packages = await _traceMessagePhase(
          conversationId,
          'direct_precheck_keys',
          () => _resolveKeyPackages(context, peer),
        );
        await _requireCurrentAccount(context.account, accountGeneration);
        return isCurrent() ? (state: local.state, packages: packages) : null;
      } catch (_) {
        // 正式发送沿原路径复核并保留首个真实失败。
        return null;
      }
    });
    context._directPreload = (
      conversationId: conversationId,
      connection: stop,
      result: result,
    );
    if (await result == null &&
        identical(context._directPreload?.result, result)) {
      context._directPreload = null;
    }
  }

  /// 阶段耗时使用单调时钟，异常继续交给原有恢复和投递路径。
  Future<T> _traceMessagePhase<T>(
    String? reference,
    String stage,
    Future<T> Function() action,
  ) async {
    if (reference == null) return action();
    final timer = Stopwatch()..start();
    var code = 'ok';
    SquareAuthenticationException? authenticationFailure;
    try {
      return await action();
    } catch (error) {
      code = chatDiagnosticCode(error);
      if (stage == 'pending_authorization' &&
          error is SquareAuthenticationException) {
        authenticationFailure = error;
      }
      rethrow;
    } finally {
      chatMessageTrace(
        reference,
        stage,
        code,
        elapsedMicros: timer.elapsedMicroseconds,
        authenticationFailure: authenticationFailure,
      );
    }
  }

  /// 准备和确认不同阶段分别持久化。没有明确回执时复用原 Commit 和 Welcome。
  Future<GroupState> _ensureDirectGroup(
    ChatRuntimeAccountContext context,
    String conversationId,
    String peer,
    String messageId, {
    bool refreshDevices = true,
    String? timingReference,
  }) async {
    if (conversationId != directConversationId(context.account.userId, peer) ||
        peer == context.account.userId) {
      throw const ChatConnectionException('message_identity_invalid');
    }
    final crypto = context.crypto;
    final transport = context.transport;
    final operation = crypto_hash.sha256
        .convert(utf8.encode('commit:$conversationId:$messageId'))
        .toString();
    final hasBinding = context._groupBindings.containsKey(conversationId);
    final deviceCheckGeneration = context._directDeviceCheckGeneration;
    final verificationAge = Stopwatch();
    Future<Map<String, dynamic>?> readPending() => _traceMessagePhase(
      timingReference,
      'direct_pending_commit',
      () => _pendingDirectCommit(context, operation),
    );
    late final List<int> bound;
    Map<String, dynamic>? staged;
    List<MlsKeyPackage>? combinedPackages;
    final combine = refreshDevices && !hasBinding;
    if (combine) {
      final binding =
          _traceMessagePhase(
            timingReference,
            'direct_binding_keys',
            () => transport.resolveGroupWithKeys(conversationId, peer),
          ).then((result) {
            verificationAge.start();
            return result;
          });
      final pending = _runBindingFileMutation(
        context.bindingToken,
        readPending,
        verifyTree: false,
        timingReference: timingReference,
        gateOperation: 'pending_commit',
      );
      await Future.wait<Object?>([binding, pending]);
      final result = await binding;
      staged = await pending;
      if (context._directDeviceCheckGeneration != deviceCheckGeneration ||
          context._groupBindings.containsKey(conversationId)) {
        bound = await _traceMessagePhase(
          timingReference,
          'direct_binding_recovery_query',
          () => _readDirectGroup(context, conversationId),
        );
      } else {
        bound = result.groupId;
        combinedPackages = result.packages;
        if (bound.isNotEmpty) context._groupBindings[conversationId] = bound;
      }
    } else {
      bound = await _traceMessagePhase(
        timingReference,
        hasBinding ? 'direct_binding_cache' : 'direct_binding_query',
        () => _readDirectGroup(context, conversationId),
      );
    }
    var local = bound.isEmpty ? null : mlsGroupId(bound);
    ({GroupState state, Map<String, dynamic>? rosterCommit})? cachedGroup;
    MlsException? missingLocalGroup;
    if (!combine) {
      final cachedId = hasBinding ? local : null;
      staged = await _runBindingFileMutation(
        context.bindingToken,
        () async {
          final pending = await readPending();
          if (cachedId != null &&
              (pending == null || pending['commit_accepted'] == false)) {
            try {
              cachedGroup = await _readLocalDirectGroup(
                context,
                cachedId,
                timingReference,
              );
            } on MlsException catch (error) {
              // 原缺组恢复由租约外的流程处理。
              if (error.code != MlsErrorCode.groupMissing) rethrow;
              missingLocalGroup = error;
            }
          }
          return pending;
        },
        verifyTree: false,
        timingReference: timingReference,
        gateOperation: 'direct_snapshot',
      );
    }
    if (staged?['commit_accepted'] == false) {
      staged = null;
    }
    if (staged != null && local != null && staged['group_id'] != local) {
      await crypto.settlePendingCommit(operation, accepted: false);
      await crypto.acknowledgeMessage(operation);
      staged = null;
    }
    if (staged == null) {
      GroupState? state;
      Map<String, dynamic>? rosterCommit;
      var rosterChanged = false;
      if (local != null) {
        try {
          final localGroup = local;
          (
            state: state,
            rosterCommit: rosterCommit,
          ) = cachedGroup ?? await _readDirectGroupState(
            context,
            conversationId,
            localGroup,
            timingReference: timingReference,
            withRosterCommit: true,
            missingLocalGroup: missingLocalGroup,
          );
        } on MlsException catch (error) {
          if (error.code != MlsErrorCode.groupMissing ||
              transport is! ChatGroupRecoveryTransport) {
            rethrow;
          }
          return _traceMessagePhase(
            timingReference,
            'direct_group_recovery',
            () => _recoverDirectGroup(
              context,
              conversationId,
              peer,
              transport as ChatGroupRecoveryTransport,
            ),
          );
        }
      }
      if (state != null) {
        // 只续投此前已核实设备资格的原移除 Commit。无待确认回执时不请求服务端。
        final rosterOperation = _attachmentRosterOperation(state);
        if (rosterCommit != null && rosterCommit['commit_accepted'] != false) {
          rosterChanged = true;
          state = await _submitDirectCommit(
            context,
            conversationId,
            rosterOperation,
            rosterCommit,
            timingReference: timingReference,
          );
        }
      }
      local = state?.groupId;
      if (state != null && !refreshDevices) return state;
      final existing = state?.memberIdentities.toSet() ?? const <String>{};
      List<MlsKeyPackage>? resolved;
      final preload = context._directPreload;
      if (state != null && !rosterChanged && rosterCommit == null &&
          preload != null && preload.conversationId == conversationId) {
        final checked = await _traceMessagePhase(
          timingReference,
          'direct_precheck_wait',
          () => preload.result,
        );
        if (identical(context._directPreload?.result, preload.result)) {
          context._directPreload = null;
        }
        if (checked != null &&
            identical(_realtimeHubs[context.account.accountId]?.stopPhysical,
                preload.connection) &&
            context._directDeviceCheckGeneration == deviceCheckGeneration &&
            listEquals(bound, context._groupBindings[conversationId]) &&
            checked.state.groupId == state.groupId &&
            checked.state.epoch == state.epoch &&
            setEquals(checked.state.memberIdentities.toSet(), existing) &&
            checked.packages.every((package) =>
                package.notAfterMillis > DateTime.now().millisecondsSinceEpoch)) {
          resolved = _validateKeyPackages(checked.packages, peer);
        }
      }
      // 首次绑定可复用服务端附带的包。已知绑定先完成组和名册读取，再查包。
      if (resolved == null && combinedPackages != null &&
          !rosterChanged &&
          state?.groupId == (bound.isEmpty ? null : mlsGroupId(bound))) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (context._directDeviceCheckGeneration == deviceCheckGeneration &&
            listEquals(
              bound,
              context._groupBindings[conversationId] ?? const <int>[],
            ) &&
            verificationAge.elapsed < const Duration(seconds: 3)) {
          if (combinedPackages.every((package) => package.notAfterMillis > now)) {
            resolved = _validateKeyPackages(combinedPackages, peer);
          }
        }
      }
      final verifiedPackages =
          resolved ??
          await _traceMessagePhase<List<MlsKeyPackage>>(
            timingReference,
            'direct_key_package_roundtrip',
            () => _resolveKeyPackages(context, peer),
          );
      final packages = verifiedPackages
          .where(
            (package) =>
                !existing.contains('${package.userId}:${package.deviceId}'),
          )
          .toList(growable: false);
      if (packages.isEmpty && state != null) {
        context._checkedDirectDevices.add(conversationId);
        return state;
      }
      if (packages.isEmpty ||
          packages.any((package) => package.userId != peer)) {
        throw const ChatConnectionException('key_package_identity_invalid');
      }
      await _traceMessagePhase(
        timingReference,
        'direct_commit_prepare',
        () => crypto.withMessage(operation, () async {
          final group = local ?? (await crypto.createGroup('')).groupId;
          await crypto.addMembers(group, packages);
        }),
      );
      staged = await _pendingDirectCommit(context, operation);
    }
    if (staged == null) {
      throw const ChatConnectionException('commit_receipt_missing');
    }
    return _submitDirectCommit(
      context,
      conversationId,
      operation,
      staged,
      timingReference: timingReference,
    );
  }

  String _attachmentRosterOperation(GroupState state) => crypto_hash.sha256
      .convert(utf8.encode('attachment-roster:${state.groupId}:${state.epoch}'))
      .toString();

  Future<Map<String, dynamic>?> _pendingDirectCommit(
    ChatRuntimeAccountContext context,
    String operation,
  ) async => (await context.crypto.pendingMessageResults(operation))
      .map((entry) => (entry['result'] as Map).cast<String, dynamic>())
      .where((result) => result['commit_wire_hex'] is String)
      .firstOrNull;

  Future<GroupState> _submitDirectCommit(
    ChatRuntimeAccountContext context,
    String conversationId,
    String operation,
    Map<String, dynamic> pending, {
    String? timingReference,
  }) async {
    if (pending['commit_accepted'] == false) {
      throw const ChatConnectionException('commit_conflict');
    }
    final crypto = context.crypto;
    final id = pending['group_id'] as String;
    final groupBytes = mlsGroupIdBytes(id);
    if (pending['commit_accepted'] != true) {
      try {
        await _traceMessagePhase(
          timingReference,
          'direct_commit_roundtrip',
          () => context.transport.submitCommit(
            _directCommit(context, conversationId, operation, pending),
          ),
        );
      } on ChatConnectionException catch (error) {
        if (error.code == 'commit_conflict' || error.code == 'dm_forbidden') {
          await crypto.settlePendingCommit(operation, accepted: false);
          await crypto.acknowledgeMessage(operation);
          context._groupBindings.remove(conversationId);
        }
        rethrow;
      }
      await _traceMessagePhase(
        timingReference,
        'direct_commit_settle',
        () => crypto.settlePendingCommit(operation, accepted: true),
      );
    }
    context._groupBindings[conversationId] = List<int>.unmodifiable(groupBytes);
    await crypto.acknowledgeMessage(operation);
    context._checkedDirectDevices.add(conversationId);
    final result = await _readDirectGroupState(
      context,
      conversationId,
      id,
      timingReference: timingReference,
    );
    return result.state;
  }

  SubmitCommit _directCommit(
    ChatRuntimeAccountContext context,
    String conversationId,
    String operation,
    Map<String, dynamic> pending,
  ) {
    final group = mlsGroupIdBytes(pending['group_id'] as String);
    final commit = _wireFromHex(pending['commit_wire_hex'] as String);
    final welcome = pending['welcome_wire_hex'] as String?;
    return SubmitCommit(
      conversationId: conversationId,
      groupId: group,
      epoch: Int64(pending['epoch'] as int),
      operationId: operation,
      commit: commit,
      messages: mlsCommitMessages(
        operationId: operation,
        conversationId: conversationId,
        groupId: group,
        senderUserId: context.account.userId,
        senderDeviceId: context.deviceId,
        createdAtMillis: pending['created_at_millis'] as int,
        commit: commit,
        priorMembers: (pending['prior_member_identities'] as List)
            .cast<String>(),
        welcome: welcome == null ? null : _wireFromHex(welcome),
        invitees:
            (pending['welcome_member_identities'] as List?)?.cast<String>() ??
            const [],
      ),
    );
  }

  String _recoveryPrefix(String conversationId) =>
      'recover:${crypto_hash.sha256.convert(utf8.encode(conversationId))}:';

  Future<GroupState> _recoverDirectGroup(
    ChatRuntimeAccountContext context,
    String conversationId,
    String peer,
    ChatGroupRecoveryTransport transport,
  ) async {
    final previous = await _readDirectGroup(
      context,
      conversationId,
      refresh: true,
    );
    if (previous.isEmpty) {
      throw const ChatConnectionException('outbound_retry_required');
    }
    final oldId = mlsGroupId(previous);
    final crypto = context.crypto;
    try {
      final result = await _readDirectGroupState(context, conversationId, oldId);
      return result.state;
    } on MlsException catch (error) {
      if (error.code != MlsErrorCode.groupMissing) rethrow;
    }
    if (!listEquals(context._groupBindings[conversationId], previous)) {
      throw const ChatConnectionException('outbound_retry_required');
    }
    if (!await transport.reportMissing(
      conversationId,
      previous,
      prompt: true,
    )) {
      throw const ChatConnectionException('outbound_retry_required');
    }
    final localOp = '${_recoveryPrefix(conversationId)}$oldId';
    Map<String, dynamic>? pending;
    for (final entry in await crypto.pendingMessageResults(localOp)) {
      final result = (entry['result'] as Map).cast<String, dynamic>();
      if (result['commit_wire_hex'] is String) pending = result;
    }
    if (pending == null) {
      final packages = await _fetchRecoveryKeyPackages(context, [
        peer,
        context.account.userId,
      ]);
      final targets = packages
          .where((p) => p.deviceId != context.deviceId)
          .toList();
      await crypto.withMessage(localOp, () async {
        final group = await crypto.createGroup('');
        await crypto.addMembers(group.groupId, targets);
      });
      pending = (await crypto.pendingMessageResults(localOp))
          .map((row) => (row['result'] as Map).cast<String, dynamic>())
          .singleWhere((row) => row['commit_wire_hex'] is String);
    }
    final wireOp = crypto_hash.sha256
        .convert(utf8.encode('$localOp:${pending['group_id']}'))
        .toString();
    final commit = _directCommit(context, conversationId, wireOp, pending);
    try {
      await transport.recoverGroup(previous, commit);
    } on ChatConnectionException catch (error) {
      if (error.code == 'commit_conflict' || error.code == 'dm_forbidden') {
        await crypto.settlePendingCommit(localOp, accepted: false);
        await crypto.acknowledgeMessage(localOp);
        context._groupBindings.remove(conversationId);
      }
      rethrow;
    }
    await crypto.settlePendingCommit(localOp, accepted: true);
    context._groupBindings[conversationId] = List<int>.unmodifiable(
      commit.groupId,
    );
    await crypto.acknowledgeMessage(localOp);
    context._checkedDirectDevices.add(conversationId);
    return crypto.groupState(mlsGroupId(commit.groupId));
  }

  Future<({GroupState state, Map<String, dynamic>? rosterCommit})>
  _readLocalDirectGroup(
    ChatRuntimeAccountContext context,
    String id,
    String? timingReference,
  ) => _traceMessagePhase(timingReference, 'direct_local_group_read', () async {
    final state = await _traceMessagePhase(
      timingReference,
      'direct_local_group_state',
      () => context.crypto.groupState(id),
    );
    final rosterCommit = await _traceMessagePhase(
      timingReference,
      'direct_pending_roster_commit',
      () => _pendingDirectCommit(context, _attachmentRosterOperation(state)),
    );
    return (state: state, rosterCommit: rosterCommit);
  });

  Future<({GroupState state, Map<String, dynamic>? rosterCommit})>
  _readDirectGroupState(
    ChatRuntimeAccountContext context,
    String conversationId,
    String groupId, {
    String? timingReference,
    bool withRosterCommit = false,
    MlsException? missingLocalGroup,
  }) async {
    Future<GroupState> readState(String id) => _traceMessagePhase(
      timingReference,
      'direct_local_group_state',
      () => context.crypto.groupState(id),
    );

    // 组状态和对应 epoch 的待确认回执共享一次本机保护校验，网络恢复在锁外。
    Future<({GroupState state, Map<String, dynamic>? rosterCommit})> read(
      String id,
    ) async {
      if (!withRosterCommit) return (state: await readState(id), rosterCommit: null);
      return _runBindingFileMutation(
        context.bindingToken,
        () => _readLocalDirectGroup(context, id, timingReference),
        verifyTree: false,
        timingReference: timingReference,
        gateOperation: 'direct_group',
      );
    }
    try {
      if (missingLocalGroup != null) throw missingLocalGroup;
      return await read(groupId);
    } on MlsException catch (error) {
      if (error.code != MlsErrorCode.groupMissing) rethrow;
      // 缺组时先更新服务端绑定，再补拉本设备的 Welcome。 / Refresh the server binding before draining this device's Welcome.
      final current = await _traceMessagePhase(
        timingReference,
        'direct_binding_recovery_query',
        () => _readDirectGroup(context, conversationId, refresh: true),
      );
      if (current.isEmpty) rethrow;
      final id = mlsGroupId(current);
      if (context.transport is ChatGroupRecoveryTransport) {
        final prefix = _recoveryPrefix(conversationId);
        for (final entry in await context.crypto.pendingMessageResults(null)) {
          final request = entry['request'] as Map;
          final result = entry['result'] as Map;
          final operation = request['message_id'];
          if (operation is String &&
              operation.startsWith(prefix) &&
              result['group_id'] == id &&
              result['commit_wire_hex'] is String) {
            await context.crypto.settlePendingCommit(operation, accepted: true);
            await context.crypto.acknowledgeMessage(operation);
            return read(id);
          }
        }
      }
      await _drainMailbox(context.account, context.transport);
      return read(id);
    }
  }

  static List<int> _wireFromHex(String hex) => [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];

  Future<void> _sendPendingOutgoing(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
    ChatPayload payload,
    File? uploaded,
    Future<void> Function(List<ChatQueuedMessage>) deliver,
  ) async {
    final content = payload.content;
    if (pending.conversationId.startsWith('grp:')) {
      if (!content.isMedia) {
        throw StateError('Chat 群本地待发送载荷类型不合法');
      }
      await _sendPendingGroupAttachment(context, pending, payload);
      return;
    }
    final traceMessage =
        content.kind == ChatMessageKind.text ||
        content.kind == ChatMessageKind.sticker;
    if (traceMessage) {
      chatMessageTrace(pending.localMessageId, 'group_prepare_start', 'ok');
    }
    try {
      await _ensureDirectGroup(
        context,
        pending.conversationId,
        pending.recipientUserId,
        pending.localMessageId,
        timingReference: traceMessage ? pending.localMessageId : null,
        refreshDevices:
            !content.isMedia &&
            !context._checkedDirectDevices.contains(pending.conversationId),
      );
    } catch (error) {
      if (traceMessage) {
        chatMessageTrace(
          pending.localMessageId,
          'group_prepare_end',
          chatDiagnosticCode(error),
        );
      }
      rethrow;
    }
    if (traceMessage) {
      chatMessageTrace(pending.localMessageId, 'group_prepare_end', 'ok');
    }
    final flow = _messageFlow(
      context,
      onQueued: deliver,
      groupIdBytes: context._groupBindings[pending.conversationId]!,
    );

    Future<void> send() async {
      await flow.sendPayload(
        conversationId: pending.conversationId,
        senderUserId: context.account.userId,
        senderDeviceId: context.deviceId,
        payload: payload,
        pendingLocalMessageId: pending.localMessageId,
        createdAtMillis: pending.createdAtMillis,
      );
    }

    if (uploaded == null) {
      await send();
      return;
    }
    if (!(await context.crypto.pendingMessageResults(
      pending.localMessageId,
    )).any((r) => (r['result'] as Map)['application_wire_hex'] is String)) {
      await _requireAttachmentAudience(
        context,
        pending.conversationId,
        content,
      );
    }
    await _attachmentStage(content.attachmentId!, 'control_queue', send);
    await _removeUploadMarker(context.bindingToken, uploaded);
  }

  Future<void> _removeUploadMarker(ChatBindingFenceToken token, File marker) =>
      _runBindingFileMutation(token, () async {
        try {
          await marker.delete();
        } on PathNotFoundException {
          // 会话可能已清理该标记。
        }
      });

  Future<void> _sendPendingGroupAttachment(
    ChatRuntimeAccountContext context,
    ChatPendingOutgoingMessage pending,
    ChatPayload payload,
  ) async {
    final content = payload.content;
    final attachmentId = content.attachmentId ?? '';
    final cipherByteSize = content.cipherByteSize ?? -1;
    final cipherSha256 = content.cipherSha256 ?? '';
    if (attachmentId.isEmpty || cipherByteSize < 1 || cipherSha256.isEmpty) {
      throw StateError('Chat 群待发送附件密文元数据无效');
    }
    final reference = content.groupSidecar;
    final staged = await _pendingAttachmentUploadFile(
      context.bindingToken,
      pending.conversationId,
      attachmentId,
    );
    final sidecar = File('${staged.path}.roster');
    final uploaded = await _pendingAttachmentUploadedMarker(
      context.bindingToken,
      pending.conversationId,
      attachmentId,
    );
    if (!await uploaded.exists()) {
      await _authorizeAttachment(context);
      _requireAttachmentSize(content.kind, content.byteSize);
      if (!await staged.exists() || await staged.length() != cipherByteSize) {
        throw StateError('Chat 群待上传附件密文缺失');
      }
      try {
        await context.transport.uploadEncryptedAttachment(
          attachmentId: attachmentId,
          recipientUserIds: reference == null ? _attachmentRecipientUserIds(content) : const [],
          group: reference == null ? null : (
            conversationId: pending.conversationId, epoch: content.attachmentChatEpoch!,
            sidecar: reference, file: sidecar,
          ),
          cipherFile: staged,
          cipherByteSize: cipherByteSize,
          cipherSha256: cipherSha256,
          createdAtMillis: pending.createdAtMillis,
        );
        await _requireAttachmentAudience(
          context,
          pending.conversationId,
          content,
        );
        await _runBindingFileMutation(
          context.bindingToken,
          () => uploaded.writeAsString('uploaded', flush: true),
        );
      } catch (_) {
        // 网络未知结果不 abort；受众变化由准确待发动作终结入口清理。 / The unknown result of the network does not abort; the audience changes are cleaned up by the accurate pending action at the end of the entrance.
        rethrow;
      }
      try {
        await _runBindingFileMutation(
          context.bindingToken,
          () async {
            await staged.delete();
            if (await sidecar.exists()) await sidecar.delete();
          },
        );
      } catch (_) {
        // 上传标记是远端成功真值，缓存清理留给会话删除统一收口。 / The upload mark is the true value of remote success, and the cache cleaning is left to the session to delete the unified closing.
      }
    }
    if (!(await context.crypto.pendingMessageResults(
      pending.localMessageId,
    )).any((r) => (r['result'] as Map)['application_wire_hex'] is String)) {
      await _requireAttachmentAudience(
        context,
        pending.conversationId,
        content,
      );
    }
    await _groupFlow(context).sendGroupAttachmentControl(
      groupId: pending.conversationId,
      senderUserId: context.account.userId,
      senderDeviceId: context.deviceId,
      payload: payload,
      pendingLocalMessageId: pending.localMessageId,
      createdAtMillis: pending.createdAtMillis,
    );
    await _removeUploadMarker(context.bindingToken, uploaded);
  }

  Future<({int sent, String? errorCode, bool requeued})> _retryQueuedMessages(
    ChatRuntimeAccountContext context, {
    List<ChatQueuedMessage>? queued,
    required Set<(String, String)> failedGroups,
    required String timingReference,
  }) async {
    final messages =
        queued ??
        await _traceMessagePhase<List<ChatQueuedMessage>>(
          timingReference,
          'sealed_queue_read',
          () => _store.readQueuedMessages(
            bindingToken: context.bindingToken,
            ownerUserId: context.account.userId,
          ),
        );
    var sent = 0;
    String? errorCode;
    final superseded = <EncryptedMessage>[];
    for (final item in messages) {
      EncryptedMessage message;
      try {
        message = EncryptedMessage.fromBuffer(item.messageBytes);
      } catch (_) {
        await _store.markOutgoingDelivery(
          bindingToken: context.bindingToken,
          ownerUserId: context.account.userId,
          messageId: item.messageId,
          state: ChatMessageDeliveryState.failed,
          errorMessage: 'chat_message_invalid',
        );
        _notifyAfterSend(context);
        continue;
      }
      if (_messageExpired(
        message.createdAtMillis.toInt(),
        DateTime.now().millisecondsSinceEpoch,
      )) {
        await _store.markOutgoingDelivery(
          bindingToken: context.bindingToken,
          ownerUserId: context.account.userId,
          messageId: item.messageId,
          state: ChatMessageDeliveryState.failed,
          errorMessage: 'chat_message_expired',
        );
        _notifyAfterSend(context);
        continue;
      }
      final group = (
        message.conversationId,
        message.groupId.isEmpty ? '' : mlsGroupId(message.groupId),
      );
      if (failedGroups.contains(group)) {
        continue;
      }
      try {
        chatMessageTrace(item.messageId, 'outbound', 'ok');
        final result = await context.transport.sendEncryptedMessage(
          messageId: item.messageId,
          messageBytes: item.messageBytes,
          recipientUserId: item.recipientUserId,
          recipientDeviceId: message.recipientDeviceId,
        );
        chatMessageTrace(
          item.messageId,
          'reply',
          result.errorMessage ??
              (result.state == ChatMessageDeliveryState.sent
                  ? 'ok'
                  : 'outbound_retry_required'),
        );
        if (result.errorMessage == 'group_superseded') {
          superseded.add(message);
          continue;
        }
        await _traceMessagePhase(
          item.messageId,
          'outbound_status_stored',
          () => _store.markOutgoingDelivery(
            bindingToken: context.bindingToken,
            ownerUserId: context.account.userId,
            messageId: item.messageId,
            state: result.state,
            errorMessage: result.errorMessage,
          ),
        );
        _notifyAfterSend(context);
        if (result.state == ChatMessageDeliveryState.sent) {
          sent += 1;
        } else if (result.errorMessage != 'commit_required') {
          errorCode ??= result.errorMessage ?? 'outbound_retry_required';
          failedGroups.add(group);
        }
      } on Object catch (error) {
        final code = chatDiagnosticCode(error);
        chatMessageTrace(item.messageId, 'delivery_failed', code);
        errorCode ??= code;
        failedGroups.add(group);
      }
    }
    final requeued = await _store.retrySupersededMessages(
      bindingToken: context.bindingToken,
      ownerUserId: context.account.userId,
      confirmed: superseded,
    );
    if (!requeued && superseded.isNotEmpty) {
      errorCode ??= 'outbound_retry_required';
    }
    return (sent: sent, errorCode: errorCode, requeued: requeued);
  }

  /// 接收端完成MLS及摘要核验后，把明文流式写入当前CID系统保护缓存。 / After the receiving end completes MLS and summary verification, write the plaintext stream to the current CID system to protect the cache.
  Future<void> _saveReceivedAttachmentToCacheMutation({
    required ChatBindingFenceToken bindingToken,
    required String conversationId,
    required String attachmentId,
    required String fileName,
    required String contentType,
    required String filePath,
    required int byteSize,
    required int maxByteSize,
  }) async {
    final cacheDirectory = await _attachmentDirectoryForToken(bindingToken);
    final cached = await ChatFlow.acceptReceivedMediaToCache(
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      tempFilePath: filePath,
      byteSize: byteSize,
      maxByteSize: maxByteSize,
      cacheDirectory: cacheDirectory,
      plainDirectory: await _plainDirectoryForBinding(bindingToken),
    );
    if (cached == null) throw StateError('附件超出缓存限制');
  }

  Future<void> _copySentAttachmentToCacheMutation({
    required ChatBindingFenceToken bindingToken,
    required String conversationId,
    required String attachmentId,
    required String fileName,
    required String contentType,
    required String sourcePath,
    required int byteSize,
  }) async {
    final cacheDirectory = await _attachmentDirectoryForToken(bindingToken);
    await ChatFlow.importAttachmentFileToCache(
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: fileName,
      contentType: contentType,
      sourcePath: sourcePath,
      byteSize: byteSize,
      moveSource: false,
      cacheDirectory: cacheDirectory,
      plainDirectory: await _plainDirectoryForBinding(bindingToken),
    );
  }

  /// 收件订阅与补发共用同一账户/绑定Hub，不把旧代际连接交给新绑定。 / The receiving subscription and the reissue share the same account/binding Hub, and do not hand over the old intergenerational connection to the new binding.
  Future<_ChatRealtimeHub> _realtimeHub(ChatRuntimeAccount account) async {
    final previous = _realtimeHubs[account.accountId];
    if (previous != null &&
        (previous.account.userId != account.userId ||
            previous.account.bindingScope != account.bindingScope ||
            previous.account.hostIndex != account.hostIndex)) {
      await _closeRealtimeHub(previous);
    }
    _ensureActive();
    if (_blockedAccountIds.contains(account.accountId)) {
      throw StateError('Chat 账户上下文正在失效');
    }
    return _realtimeHubs.putIfAbsent(
      account.accountId,
      () => _ChatRealtimeHub(account),
    );
  }

  Future<Future<void> Function()?> startRealtimeSync({
    required Future<void> Function() onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) async {
    late final _ChatRealtimeHub hub;
    try {
      _ensureActive();
      final account = await _readAccount();
      // 账户读取期间可能关闭实例，登记前再核对。
      _ensureActive();
      if (_blockedAccountIds.contains(account.accountId)) {
        throw StateError('Chat 账户上下文正在失效，禁止启动实时会话');
      }
      hub = await _realtimeHub(account);
    } catch (error) {
      AppLog.chatConnection('connection_account', code: chatConnectionCode(error));
      rethrow;
    }
    final listener = _ChatRealtimeListener(
      onNotice: onNotice,
      onConnectionChanged: onConnectionChanged,
    );
    hub.listeners.add(listener);
    _watchRealtimeNetwork();
    // 未开始握手不等于失败；已有连接可立即交付就绪，初次连接保持静默。 / Not starting a handshake does not mean failure; an existing connection can be delivered and ready immediately, and the initial connection remains silent.
    if (hub.stopPhysical != null) await onConnectionChanged?.call(true);
    try {
      if (!await _ensureRealtimeHubConnected(hub)) {
        // 初次网络失败也保留前台订阅，由同一Hub退避重连；禁止依赖下一次页面进入。 / The first network failure also retains the front-end subscription, and avoids reconnection from the same Hub; it is forbidden to rely on the next page to enter.
        _scheduleRealtimeHubReconnect(hub);
      }
    } catch (_) {
      // 会话刷新、设备证明或连接初始化的瞬时失败也必须保留订阅；否则某一平台 / The instantaneous failure of session refresh, device proof or connection initialization must also retain the subscription; otherwise, a platform
      // 首次启动失败后会在整个前台周期永久失去信令连接。 / After the first startup failure, the signaling connection will be permanently lost throughout the front-end cycle.
      _scheduleRealtimeHubReconnect(hub);
    }
    var active = true;
    return () async {
      if (!active) {
        return;
      }
      active = false;
      hub.listeners.remove(listener);
      if (hub.listeners.isEmpty) {
        await _closeRealtimeHub(hub);
      }
    };
  }

  /// 系统推送只表示邮箱可能变化；补拉后统一重试本机可靠待发队列。 / The system push only indicates that the mailbox may change; after making up, retry the reliable queue of this machine to be sent.
  Future<void> handleWake({String? noticeId}) async {
    var stage = 'wake_store';
    final timer = noticeId != null && AppLog.diagnosticsEnabled
        ? (Stopwatch()..start()) : null;
    try {
      if (noticeId != null) await ChatPushService.storeWake(noticeId);
      stage = 'wake_session';
      final account = await _readAccount();
      final context = await _readyContext(account);
      if (timer != null) {
        chatMessageTrace(noticeId!, stage, 'ok',
            elapsedMicros: timer.elapsedMicroseconds);
      }
      stage = 'wake_fetch';
      await _drainMailbox(account, context.transport,
          rerunIfBusy: noticeId != null);
    } catch (error) {
      if (noticeId != null) await _rememberWakeError(noticeId, stage, error);
      if (timer != null) {
        chatMessageTrace(noticeId!, stage, chatDiagnosticCode(error),
            elapsedMicros: timer.elapsedMicroseconds);
      }
      rethrow;
    }
    await retryOutgoing();
  }

  Future<bool> _ensureRealtimeHubConnected(_ChatRealtimeHub hub) {
    if (hub.closed || hub.listeners.isEmpty) {
      return Future<bool>.value(false);
    }
    if (hub.stopPhysical != null) {
      return Future<bool>.value(true);
    }
    if (_appPushService?.lastNetworkAvailability == false) {
      const code = 'network_unavailable';
      if (hub.diagnosticCode != code) {
        hub.diagnosticCode = code;
        AppLog.chatConnection('connection_network_skipped', code: code);
      }
      return Future<bool>.value(false);
    }
    // 页面进入与待发唤醒都在这里遵守账户退避，不能重开物理连接。 / Entering the page and waking up are here to comply with the account withdrawal, and the physical connection cannot be re-opened.
    if (hub.reconnectTimer != null) {
      return Future<bool>.value(false);
    }
    final existing = hub.connecting;
    if (existing != null) {
      return existing;
    }
    late final Future<bool> created;
    created = _connectRealtimeHub(hub)
        .then<bool>(
          (ready) {
            if (ready) {
              hub.diagnosticCode = null;
            }
            return ready;
          },
          onError: (Object error, StackTrace stackTrace) async {
            // 初始化及资源回收结束后通知真实失败，旧Hub不得影响新身份。 / After initialization and resource recovery, the real failure will be notified, and the old Hub shall not affect the new identity.
            if (!hub.closed &&
                identical(_realtimeHubs[hub.account.accountId], hub)) {
              await _notifyConnection(hub, false);
            }
            Error.throwWithStackTrace(error, stackTrace);
          },
        )
        .whenComplete(() {
          if (identical(hub.connecting, created)) {
            hub.connecting = null;
          }
        });
    hub.connecting = created;
    return created;
  }

  Future<bool> _connectRealtimeHub(_ChatRealtimeHub hub) async {
    final session = _ChatRealtimeSession(
      accountId: hub.account.accountId,
      ownerUserId: hub.account.userId,
    );
    _realtimeSessions.add(session);
    final physical = await _startRealtimeSync(
      session: session,
      account: hub.account,
      onDisconnected: () async {
        // 当前回调仍登记在 session 中，不能在这里同步 dispose 自己；放到下一个 / The current transfer is still registered in the session, and you can't dispose yourself synchronously here; put it to the next one.
        // microtask 后，session callback 先正常退出，再关闭旧资源并开始退避重连。 / After microtask, the session callback exits normally first, then closes the old resources and begins to avoid reconnection.
        scheduleMicrotask(() => unawaited(_handleRealtimeHubDisconnected(hub)));
      },
      onTransportChanged: (transport) => hub.transport = transport,
    );
    if (physical == null) {
      return false;
    }
    if (hub.closed || hub.listeners.isEmpty) {
      hub.transport = null;
      await physical.stop();
      return false;
    }
    hub.transport = physical.transport;
    hub.stopPhysical = physical.stop;
    hub.reconnectAttempt = 0;
    await _notifyConnection(hub, true);
    // 就绪可能撞上已经扫描过队列的出站任务。等原任务退出后复读本机待发，沿原 ID 继续。
    final outgoing = hub.outgoing;
    unawaited(() async {
      if (outgoing != null) {
        await outgoing.then<void>((_) {}, onError: (Object _, StackTrace _) {});
      }
      if (hub.closed || !identical(hub.stopPhysical, physical.stop)) return;
      try {
        await retryOutgoing();
      } catch (error) {
        debugPrint(
          '[ChatTrace] direction=outbound stage=delivery code=${chatDiagnosticCode(error)}',
        );
        await _scheduleRemainingOutgoing(hub.account);
      }
    }());
    return true;
  }

  /// 数据通知只重读本地；不代表连接就绪，也不能再次发起网络补发。 / Data notifications only reread locally; it does not mean that the connection is ready, and network reissue cannot be initiated again.
  void _notifyAfterSend(ChatRuntimeAccountContext context) {
    final hub = _realtimeHubs[context.account.accountId];
    if (hub != null) unawaited(_notifyRealtimeHub(hub));
  }

  Future<void> _notifyRealtimeHub(_ChatRealtimeHub hub) {
    if (hub.closed || hub.listeners.isEmpty) return Future<void>.value();
    hub.noticeRequested = true;
    return hub.notice ??= Future<void>.microtask(() async {
      try {
        while (hub.noticeRequested && !hub.closed) {
          hub.noticeRequested = false;
          await Future.wait([
            for (final listener in hub.listeners.toList(growable: false))
              Future<void>.sync(listener.onNotice).catchError((Object _) {}),
          ]);
        }
      } finally {
        hub.notice = null;
      }
    });
  }

  Future<void> _notifyConnection(_ChatRealtimeHub hub, bool ready) async {
    for (final listener in hub.listeners.toList(growable: false)) {
      try {
        await listener.onConnectionChanged?.call(ready);
      } catch (_) {
        /* 生命周期隔离。 / Lifecycle isolation. */
      }
    }
  }

  Future<void> _handleRealtimeHubDisconnected(_ChatRealtimeHub hub) async {
    if (hub.closed || !identical(_realtimeHubs[hub.account.accountId], hub)) {
      return;
    }
    // 极短连接可能在 `_connectRealtimeHub` 交接 stop closure 前就触发 onDone； / The extremely short connection may trigger onDone before the handover stop closure of `_connectRealtimeHub`;
    // 先等本次连接 Future 收口，避免漏关已经返回但尚未登记的物理 session。 / First, wait for this connection Future to close the mouth to avoid missing the physical session that has been returned but has not been registered.
    if (hub.stopPhysical == null && hub.connecting != null) {
      try {
        await hub.connecting;
      } catch (_) {
        // 清理失败不覆盖原始异常；所属状态仍由既有失败路径保留。 / The cleanup failure does not overwrite the original exception; the status is still retained by the existing failure path.
      }
    }
    final stop = hub.stopPhysical;
    hub.stopPhysical = null;
    hub.transport = null;
    if (stop != null) {
      try {
        await stop();
      } catch (_) {
        // 旧 socket 已经断开；清理失败由 Runtime 终态的 session 集合再次兜底。 / The old socket is already disconnected; if cleanup fails, the Runtime's terminal session collection provides another cleanup safeguard.
      }
    }
    // 刚断开先沿原退避重连，只有真实连接尝试失败才通知列表。 / As soon as it is disconnected, avoid reconnecting along the original, and only the real connection attempt fails to notify the list.
    _scheduleRealtimeHubReconnect(hub);
  }

  void _watchRealtimeNetwork() {
    final push = _appPushService;
    if (push == null || _realtimeNetwork != null) return;
    var previous = push.lastNetworkAvailability;
    _realtimeNetwork = push.networkAvailability.listen((available) {
      final recovered = previous == false && available;
      previous = available;
      for (final hub in _realtimeHubs.values) {
        if (!available) {
          hub.reconnectTimer?.cancel();
          hub.reconnectTimer = null;
        } else if (recovered) {
          hub.reconnectAttempt = 0;
          _scheduleRealtimeHubReconnect(hub);
        }
      }
    });
  }

  void _scheduleRealtimeHubReconnect(_ChatRealtimeHub hub) {
    if (hub.closed ||
        hub.listeners.isEmpty ||
        hub.stopPhysical != null ||
        hub.reconnectTimer != null ||
        _appPushService?.lastNetworkAvailability == false) {
      return;
    }
    final exponent = hub.reconnectAttempt.clamp(0, 5);
    final base = (1 << exponent) * 1000;
    final delay = Duration(
      milliseconds: base + _reconnectRandom.nextInt(base ~/ 4 + 1),
    );
    hub.reconnectAttempt += 1;
    hub.reconnectTimer = Timer(delay, () {
      hub.reconnectTimer = null;
      unawaited(() async {
        try {
          if (!await _ensureRealtimeHubConnected(hub)) {
            _scheduleRealtimeHubReconnect(hub);
          }
        } catch (_) {
          _scheduleRealtimeHubReconnect(hub);
        }
      }());
    });
  }

  Future<void> _closeRealtimeHub(_ChatRealtimeHub hub) async {
    if (hub.closed) {
      return;
    }
    hub.closed = true;
    final accountId = hub.account.accountId;
    _mailboxEpochs[accountId] = (_mailboxEpochs[accountId] ?? 0) + 1;
    _mailboxRetryTimers.remove(accountId)?.cancel();
    _mailboxDrainRequested.remove(accountId);
    unawaited(_mailboxDrains.remove(accountId));
    hub.reconnectTimer?.cancel();
    hub.reconnectTimer = null;
    hub.listeners.clear();
    if (identical(_realtimeHubs[hub.account.accountId], hub)) {
      _realtimeHubs.remove(hub.account.accountId);
    }
    if (_realtimeHubs.isEmpty) {
      final network = _realtimeNetwork;
      _realtimeNetwork = null;
      await network?.cancel().catchError((Object _) {});
    }
    try {
      await hub.connecting;
    } catch (_) {
      // connect 自身失败时 `_startRealtimeSync` 已回收尚未交接的 session。 / When connect itself fails, `_startRealtimeSync` has recovered the session that has not been handed over.
    }
    final stop = hub.stopPhysical;
    hub.stopPhysical = null;
    hub.transport = null;
    if (stop != null) {
      await stop();
    }
  }

  Future<_ChatRealtimePhysical?> _startRealtimeSync({
    required _ChatRealtimeSession session,
    required ChatRuntimeAccount account,
    required Future<void> Function()? onDisconnected,
    required void Function(ChatServiceTransport? transport) onTransportChanged,
  }) async {
    var handedOff = false;
    var stage = 'context';
    try {
      // 首次发布仍须确认。已有同一绑定回执的重连先补收，再刷新目录。
      final ready = await _readyContext(account, republishKeyPackage: true);
      final signalContext = await _buildSignalContext(account);
      _ensureActive();
      session.ensureOpen();

      final pendingAck = <String>{};
      var sendingAck = false;
      void acknowledgeLater(Set<String> ids) {
        pendingAck.addAll(ids);
        if (sendingAck) {
          return;
        }
        sendingAck = true;
        final generation = _accountGenerations[account.accountId] ?? 0;
        final epoch = _mailboxEpochs[account.accountId] ?? 0;
        unawaited(
          session.runCallback(() async {
            try {
              await Future<void>.delayed(Duration.zero);
              while (pendingAck.isNotEmpty) {
                await _requireMailboxCurrent(account, generation, epoch);
                session.ensureOpen();
                final batch = pendingAck.take(100).toList();
                pendingAck.removeAll(batch);
                await _acknowledgeMailbox(signalContext.transport, batch);
              }
            } catch (_) {
              // 原密文仍由邮箱持有，重连或推送恢复时会从本机持久收据重新确认。 / The original cidtext is still held by the mailbox, and it will be reconfirmed from the persistent receipt of the local machine when reconnecting or pushing for recovery.
              pendingAck.clear();
            } finally {
              sendingAck = false;
            }
          }, ordered: false),
        );
      }

      Future<void> handleEvent(ChatServiceEvent event) {
        return session.runCallback(() async {
          try {
            await _runRuntimeOperation(() async {
              if (event is ChatGroupRecoveryEvent) {
                final transport = ready.transport;
                final parts = event.conversationId.split(':');
                if (_receiveOnly ||
                    transport is! ChatGroupRecoveryTransport ||
                    parts.length != 3 ||
                    parts.first != 'dm' ||
                    !parts.skip(1).contains(account.userId)) {
                  return;
                }
                final bound = await _readDirectGroup(
                  ready,
                  event.conversationId,
                  refresh: true,
                );
                if (!listEquals(bound, event.groupId)) return;
                try {
                  await _readDirectGroupState(
                    ready,
                    event.conversationId,
                    mlsGroupId(bound),
                  );
                } on MlsException catch (error) {
                  if (error.code != MlsErrorCode.groupMissing) rethrow;
                  await (transport as ChatGroupRecoveryTransport).reportMissing(
                    event.conversationId,
                    bound,
                    prompt: false,
                  );
                }
                return;
              }
              if (event is ChatMessageAvailableEvent) {
                final generation = _accountGenerations[account.accountId] ?? 0;
                final epoch = _mailboxEpochs[account.accountId] ?? 0;
                var waiting = false;
                await _consumeMailboxBatch(
                  account,
                  signalContext.transport,
                  [event.message],
                  generation,
                  epoch,
                  waitingForGroup: () => waiting = true,
                  acknowledgeLater: acknowledgeLater,
                );
                if (waiting) {
                  _scheduleMailboxRetry(
                    account,
                    signalContext.transport,
                    generation,
                    epoch,
                    noProgress: true,
                  );
                }
              }
            });
          } catch (_) {
            // socket 回调无上层 await 者；只记录安全阶段码，正文、user ID 与 SDP 均不入日志。 / Socket callback without upper-level await; only the security stage code is recorded, and the body, user ID and SDP are not logged.
            signalContext.transport.lastRealtimeDiagnosticCode =
                'chat_signal_handle_failed';
          }
        }, ordered: event is! ChatGroupRecoveryEvent);
      }

      Future<void> handleDisconnected() {
        return session.runCallback(() async {
          final callback = onDisconnected;
          if (callback == null) {
            return;
          }
          try {
            await _runRuntimeOperation(callback);
          } catch (_) {
            // 擦除终态后不再交付断开回调。 / After erasing the final state, it will no longer deliver the disconnect callback.
          }
        });
      }

      // 注册长寿命 socket callback 时不能处于 user ID Zone；每次 callback 由 session / When registering a long-life socket callback, you can't be in the user ID Zone; each callback is by session
      // registry 跟踪，并在其内部显式取得 binding lease。 / The registry tracks and explicitly obtains binding lease within it.
      stage = 'socket';
      final stopSocket = await signalContext.transport.connectRealtime(
        onEvent: handleEvent,
        onDisconnected: onDisconnected == null ? null : handleDisconnected,
      );
      // disposer 必须在任何可能抛错的后验检查前同步接管新 socket。 / The disposer must take over the new socket synchronously before any possible post-inspection.
      final signalTransport = signalContext.transport;
      ready._directDeviceCheckGeneration++;
      ready._checkedDirectDevices.clear();
      ready._directPreload = null;
      session.attachSocket(stopSocket);
      onTransportChanged(signalTransport);
      _ensureActive();
      session.ensureOpen();

      Future<void> refreshMailboxFromCallback({bool rerunIfBusy = true}) async {
        await session.runCallback(() async {
          try {
            await _drainMailbox(
              account,
              signalTransport,
              session: session,
              rerunIfBusy: rerunIfBusy,
            );
          } catch (_) {
            // 未 ACK 密文留在邮箱，下次唤醒或重连继续补拉。 / If the secret text is not ACK, it will remain in the mailbox. Next time you wake up or reconnect, continue to pull it.
          }
        }, ordered: false);
      }

      Future<void> refreshPushFromCallback() async {
        final generation = _accountGenerations[account.accountId] ?? 0;
        await session.runCallback(() async {
          await _registerApplePush(ready, generation);
        });
      }

      stage = 'push';
      final pushSubscription = push.wakes.listen((_) {
        unawaited(refreshMailboxFromCallback());
      });
      session.attachWakeSubscription(pushSubscription.cancel);
      // 初次连接与通知点击复用账户单飞，补收到末页才移除本轮唤醒。
      unawaited(refreshMailboxFromCallback(rerunIfBusy: false));
      if (!Platform.isAndroid && !_receiveOnly) {
        final tokenSubscription = push.tokenChanges.listen(
          (_) => unawaited(refreshPushFromCallback()),
        );
        session.attachTokenSubscription(tokenSubscription.cancel);
      }
      // 真实物理连接交接完成后，由Hub唯一唤醒账户出站；不在初始化里重复补发。 / After the real physical connection handover is completed, the Hub is the only one to wake up the account out of the station; do not repeat the reissue in the initialization.
      _ensureActive();
      session.ensureOpen();
      handedOff = true;
      return _ChatRealtimePhysical(
        stop: () => _disposeRealtimeSession(session),
        transport: signalTransport,
      );
    } on Object catch (error) {
      final code = chatDiagnosticCode(error), diagnostic = '$stage/$code';
      final hub = _realtimeHubs[account.accountId];
      if (hub != null && hub.diagnosticCode != diagnostic) {
        hub.diagnosticCode = diagnostic;
        AppLog.chatConnection('connection_$stage', code: chatConnectionCode(error));
        debugPrint('[ChatTrace] direction=connection stage=$stage code=$code');
      }
      rethrow;
    } finally {
      session.markInitializationDone();
      if (!handedOff) {
        onTransportChanged(null);
        await _disposeRealtimeSession(session);
      }
    }
  }

  Future<_ChatSignalContext> _buildSignalContext(
    ChatRuntimeAccount account,
  ) async {
    final context = await _readyContext(account);
    return _ChatSignalContext(
      account: account,
      identity: context.identity,
      transport: context.transport,
    );
  }

  /// 启动/WSS/chat_wake 共用账户级单飞，按下一游标收敛，短批仍可续页。 / Start/WSS/chat_wake shared account-level single flight, press a cursor to converge, and the short batch can still be continued.
  Future<void> _drainMailbox(
    ChatRuntimeAccount account,
    ChatServiceTransport transport, {
    String? cursor,
    _ChatRealtimeSession? session,
    bool rerunIfBusy = false,
  }) {
    final key = account.accountId;
    final existing = _mailboxDrains[key];
    if (existing != null) {
      if (rerunIfBusy) _mailboxDrainRequested.add(key);
      return existing;
    }
    _mailboxRetryTimers.remove(key)?.cancel();
    final generation = _accountGenerations[key] ?? 0;
    final epoch = _mailboxEpochs[key] ?? 0;
    var fetched = false;
    late final Future<void> created;
    created =
        _runRuntimeOperation(() async {
          final notices = await _pendingMailboxWakes();
          final started = DateTime.now();
          final cursors = <String>{if (cursor != null) cursor!};
          var incomplete = false;
          Object? firstFailure;
          try {
            for (var page = 0; page < 32; page++) {
              await _requireMailboxCurrent(account, generation, epoch);
              final timer = AppLog.diagnosticsEnabled ? (Stopwatch()..start()) : null;
              final dispatch = timer == null || notices.isEmpty
                  ? null
                  : 'mailbox:$key:${started.microsecondsSinceEpoch}:$page';
              for (final notice in notices) {
                chatMessageTrace(notice, 'mailbox_fetch_start', 'ok',
                    dispatchId: dispatch,
                    elapsedMicros: 0);
              }
              late final ChatMailboxPage batch;
              try {
                batch = dispatch != null && transport is ChatConnection
                    ? await transport.fetchMailbox(
                        cursor: cursor,
                        mailboxTrace: dispatch,
                      )
                    : await transport.fetchMailbox(cursor: cursor);
                fetched = true;
              } catch (error) {
                if (dispatch != null) {
                  chatMessageTrace(
                    dispatch,
                    'mailbox_fetch_failed',
                    chatDiagnosticCode(error),
                    elapsedMicros: timer!.elapsedMicroseconds,
                  );
                }
                rethrow;
              }
              final items = batch.messages;
              firstFailure ??= batch.blocked;
              if (timer != null) {
                for (final message in items) {
                  chatMessageTrace(message.messageId, 'mailbox_fetch_end', 'ok',
                      dispatchId: dispatch,
                      elapsedMicros: timer.elapsedMicroseconds);
                }
                for (final notice in notices) {
                  chatMessageTrace(notice, 'mailbox_fetch_end', 'ok',
                      dispatchId: dispatch,
                      elapsedMicros: timer.elapsedMicroseconds);
                }
              }
              if (batch.nextCursor != null && !cursors.add(batch.nextCursor!)) {
                throw const ChatConnectionException('mailbox_cursor_no_progress');
              }
              cursor = batch.nextCursor;
              await _requireMailboxCurrent(account, generation, epoch);
              if (items.length > 100) {
                throw StateError('聊天邮箱批量超过100条');
              }
              var acknowledged = 0;
              if (items.isNotEmpty) {
                Future<void> consume() async {
                  acknowledged = await _consumeMailboxBatch(
                    account,
                    transport,
                    items,
                    generation,
                    epoch,
                    onFailure: (error) => firstFailure ??= error,
                  );
                }

                if (session == null) {
                  await consume();
                } else {
                  await session.runCallback(consume, ordered: false);
                }
              }
              incomplete |= batch.blocked != null || acknowledged != items.length;
              if (cursor == null) {
                if (incomplete) {
                  _mailboxDrainRequested.remove(key);
                  if (firstFailure case final failure?) {
                    for (final notice in notices) {
                      await _rememberWakeError(notice, 'mailbox_consume', failure);
                    }
                  }
                  if (acknowledged == 0) {
                    transport.lastRealtimeDiagnosticCode = 'chat_mailbox_no_progress';
                  }
                  _scheduleMailboxRetry(
                    account,
                    transport,
                    generation,
                    epoch,
                    noProgress: true,
                  );
                  return;
                }
                await _finishMailboxWakes(notices);
                if (_mailboxDrainRequested.remove(key)) {
                  notices
                    ..clear()
                    ..addAll(await _pendingMailboxWakes());
                  if (notices.isNotEmpty) {
                    cursors.clear();
                    continue;
                  }
                }
                _mailboxRetryAttempts.remove(key);
                return;
              }
              if (acknowledged > 0) {
                _mailboxRetryAttempts.remove(key);
              }
              if (DateTime.now().difference(started) >=
                  const Duration(seconds: 15)) {
                break;
              }
            }
            _scheduleMailboxRetry(
              account,
              transport,
              generation,
              epoch,
              noProgress: false,
              cursor: incomplete ? null : cursor,
            );
          } catch (error) {
            for (final notice in notices) {
              await _rememberWakeError(notice, 'mailbox_drain', firstFailure ?? error);
              chatMessageTrace(notice, 'mailbox_drain', chatDiagnosticCode(error));
            }
            _scheduleMailboxRetry(account, transport, generation, epoch,
                noProgress: true);
            rethrow;
          }
        }).whenComplete(() {
          if (identical(_mailboxDrains[key], created)) {
            _mailboxDrains.remove(key);
            if (fetched) {
              _scheduleKeyPackageRefresh(account, transport, generation, epoch);
            }
            _schedulePushRegistration(account, transport, generation, epoch);
          }
        });
    _mailboxDrains[key] = created;
    return created;
  }

  Future<Set<String>> _pendingMailboxWakes() async {
    try {
      return await push.pendingWakes();
    } catch (error) {
      AppLog.d('[ChatPush] stage=wake_read code=${chatDiagnosticCode(error)}');
      return {};
    }
  }

  Future<void> _rememberWakeError(String id, String stage, Object error) async {
    try {
      await ChatPushService.rememberWakeError(id, stage, chatDiagnosticCode(error));
    } catch (_) {
      // 诊断写入失败不盖过本次业务首错。
    }
  }

  Future<void> _finishMailboxWakes(Set<String> notices) async {
    try {
      await push.finishWakes(notices);
    } catch (error) {
      for (final notice in notices) {
        chatMessageTrace(notice, 'wake_clear', chatDiagnosticCode(error));
      }
    }
  }

  void _scheduleMailboxRetry(
    ChatRuntimeAccount account,
    ChatServiceTransport transport,
    int generation,
    int epoch, {
    required bool noProgress,
    String? cursor,
  }) {
    final key = account.accountId;
    if (_closed ||
        _processWipeRequested ||
        _blockedAccountIds.contains(key) ||
        (_accountGenerations[key] ?? 0) != generation ||
        (_mailboxEpochs[key] ?? 0) != epoch ||
        _mailboxRetryTimers.containsKey(key)) {
      return;
    }
    final attempt = _mailboxRetryAttempts[key] ?? 0;
    if (noProgress && attempt >= 3) {
      return;
    }
    if (noProgress) {
      _mailboxRetryAttempts[key] = attempt + 1;
    }
    _mailboxRetryTimers[key] = Timer(
      noProgress
          ? Duration(seconds: 1 << attempt)
          : const Duration(milliseconds: 250),
      () {
        _mailboxRetryTimers.remove(key);
        unawaited(
          _runRuntimeOperation(() async {
            await _requireMailboxCurrent(account, generation, epoch);
            await _drainMailbox(account, transport, cursor: cursor);
          }).catchError((Object _) {
            /* 保留云端密文，下一次外部唤醒重试。 / Keep the cloud text and try again next time the external wake-up. */
          }),
        );
      },
    );
  }

  Future<int> _consumeMailboxBatch(
    ChatRuntimeAccount account,
    ChatServiceTransport transport,
    List<ChatMailboxMessage> items,
    int generation,
    int epoch, {
    void Function()? waitingForGroup,
    void Function(Set<String>)? acknowledgeLater,
    void Function(Object)? onFailure,
  }) async {
    final acknowledgedMessageIds = <String>{};
    for (final item in items) {
      await _requireMailboxCurrent(account, generation, epoch);
      acknowledgedMessageIds.addAll(
        await _consumeMailboxMessage(
          account,
          transport,
          item,
          generation,
          epoch,
          waitingForGroup,
          onFailure,
        ),
      );
    }
    // 一批只发一次 ACK；单条失败不阻断同批其它密文，且失败条目不进入删除集合。 / A batch only sends ACK once; a single failure does not block other ciphertexts of the same batch, and the failed entry does not enter the deletion collection.
    await _requireMailboxCurrent(account, generation, epoch);
    if (acknowledgedMessageIds.isNotEmpty) {
      if (acknowledgeLater == null) {
        await _acknowledgeMailbox(transport, acknowledgedMessageIds.toList());
        await _requireMailboxCurrent(account, generation, epoch);
      } else {
        acknowledgeLater(acknowledgedMessageIds);
      }
    }
    return items.where((item) => acknowledgedMessageIds.contains(item.messageId)).length;
  }

  Future<void> _acknowledgeMailbox(
    ChatServiceTransport transport,
    List<String> ids,
  ) async {
    final timer = AppLog.diagnosticsEnabled ? (Stopwatch()..start()) : null;
    var code = 'ok';
    if (timer != null) {
      for (final id in ids) {
        chatMessageTrace(id, 'mailbox_ack_start', 'ok');
      }
    }
    try {
      await transport.acknowledgeMailbox(ids);
    } catch (error) {
      code = chatDiagnosticCode(error);
      rethrow;
    } finally {
      if (timer != null) {
        for (final id in ids) {
          chatMessageTrace(id, 'mailbox_ack', code,
              elapsedMicros: timer.elapsedMicroseconds);
        }
      }
    }
  }

  Future<void> _requireMailboxCurrent(
    ChatRuntimeAccount account,
    int generation,
    int epoch,
  ) async {
    await _requireCurrentAccount(account, generation);
    if ((_mailboxEpochs[account.accountId] ?? 0) != epoch) {
      throw StateError('聊天同步已停止，拒绝旧补拉结果');
    }
  }

  Future<List<String>> _consumeMailboxMessage(
    ChatRuntimeAccount account,
    ChatServiceTransport transport,
    ChatMailboxMessage item,
    int generation,
    int epoch,
    void Function()? waitingForGroup,
    void Function(Object)? onFailure,
  ) {
    final receiptKey = '${account.accountId}|${item.messageId}';
    return _inboundMessageGate.run(receiptKey, () async {
      await _requireMailboxCurrent(account, generation, epoch);
      if (_mailboxMessageReceipts.contains(receiptKey)) {
        return [item.messageId];
      }
      Stopwatch? verifyTimer;
      try {
        final context = await _readyContext(account);
        // 原生操作和 Isar 写入各自复核当前绑定，网络不能占用文件租约。 / Native operations and Isar write to review the current binding, and the network cannot occupy the file lease.
        if (AppLog.diagnosticsEnabled) {
          verifyTimer = Stopwatch()..start();
          chatMessageTrace(item.messageId, 'inbound_verify_start', 'ok');
        }
        final processed = await _processMailboxMessage(
          context,
          item.senderUserId,
          item.messageBytes,
        );
        if (processed.waitingForGroup) waitingForGroup?.call();
        final accepted = processed.ids;
        if (processed.waitingForGroup && !accepted.contains(item.messageId)) {
          const error = ChatConnectionException('group_pending');
          onFailure?.call(error);
          chatMessageTrace(item.messageId, 'inbound_wait', error.code,
              elapsedMicros: verifyTimer?.elapsedMicroseconds);
          return const [];
        }
        if (!accepted.contains(item.messageId)) {
          throw StateError('聊天密文尚无本机精确持久收据');
        }
        if (verifyTimer != null) {
          chatMessageTrace(item.messageId, 'inbound_verify_store_end', 'ok',
              elapsedMicros: verifyTimer.elapsedMicroseconds);
        }
        for (final id in accepted) {
          _mailboxMessageReceipts.add('${account.accountId}|$id');
        }
        // 每批最多100条；4000条有界窗口覆盖 ACK 瞬时失败，不作为持久收据替代。 / Up to 100 per batch; 4000 bounded windows cover ACK instantaneous failure, which is not a substitute for persistent receipts.
        while (_mailboxMessageReceipts.length > 4000) {
          _mailboxMessageReceipts.remove(_mailboxMessageReceipts.first);
        }
        final hub = _realtimeHubs[account.accountId];
        if (hub != null) await _notifyRealtimeHub(hub);
        _scheduleOutgoingRetry(account, item.senderUserId);
        return accepted;
      } catch (error) {
        _mailboxMessageReceipts.remove(receiptKey);
        onFailure?.call(error);
        // ACK 的唯一条件是密文已经成功验密并写入本机。格式、身份、OpenMLS、附件或 / The only condition for ACK is that the cidtext has been successfully verified and written to the local machine. Format, identity, OpenMLS, attachment or
        // ChatIsar 任一失败都保留服务端副本到后续重试/七天 TTL；禁止永久丢消息。 / On any ChatIsar failure, retain the server copy for a later retry or until its seven-day TTL expires; never permanently lose the message.
        final code = chatDiagnosticCode(error);
        chatMessageTrace(item.messageId, 'inbound_consume', code,
            elapsedMicros: verifyTimer?.elapsedMicroseconds);
        if (transport.lastRealtimeDiagnosticCode != code) {
          final stage = error is MlsException
              ? error.diagnosticOperation
              : 'message';
          debugPrint('[ChatTrace] direction=inbound stage=$stage code=$code');
        }
        transport.lastRealtimeDiagnosticCode = code;
        return const [];
      }
    });
  }

  /// 新密文落盘后仅按发送方合并重试本机待发队列。普通消息不发送实时信令， / After the new midtext is on the disk, only retry the pending queue of this machine according to the sender's merger. Ordinary messages do not send real-time signaling,
  /// 该任务不阻塞邮箱 ACK，重复 Message 只确认删除云端副本。 / This task does not block the mailbox ACK, and the repeated Message only confirms the deletion of the cloud copy.
  void _scheduleOutgoingRetry(ChatRuntimeAccount account, String senderUserId) {
    if (senderUserId.isEmpty) {
      return;
    }
    final key = '${account.accountId}|$senderUserId';
    if (!_outgoingRetryInFlight.add(key)) {
      return;
    }
    unawaited(
      _runRuntimeOperation(() async {
            await _readAccount(expectedAccountId: account.accountId);
            await retryOutgoing(recipientUserId: senderUserId);
          })
          .catchError((Object _) {
            // 本机可靠队列保留到下一次推送、启动、恢复前台或发送调度。 / The reliable queue of the machine is kept until the next push, start, restore the front-end or send scheduling.
          })
          .whenComplete(() {
            _outgoingRetryInFlight.remove(key);
          }),
    );
  }

  Future<ChatRuntimeAccountContext> _readyContext(
    ChatRuntimeAccount account, {
    bool republishKeyPackage = false,
  }) async {
    _ensureActive();
    final generation = _accountGenerations[account.accountId] ?? 0;
    await _requireCurrentAccount(account, generation);
    if (_blockedAccountIds.contains(account.accountId)) {
      return Future<ChatRuntimeAccountContext>.error(
        StateError('Chat 账户上下文正在失效，禁止重新初始化'),
      );
    }
    final knownKey = _accountContextKeys[account.accountId];
    final cached = knownKey == null ? null : _readyContexts[knownKey];
    if (cached != null) {
      await _requireCurrentAccount(cached.account, generation);
      if (republishKeyPackage) {
        final confirmed = await _runBindingFileMutation(
          cached.bindingToken,
          () async {
            await _requireCurrentAccount(cached.account, generation);
            return _hasPublication(cached);
          },
          gateOperation: 'package_check',
        );
        if (confirmed) {
          if (cached._keyPackageRefresh == _KeyPackageRefresh.idle) {
            cached._keyPackageRefresh = _KeyPackageRefresh.pending;
          }
        } else {
          await _publishCurrentKeyPackage(cached, generation);
        }
      }
      return cached;
    }
    final flightKey = '${account.userId}|${account.accountId}';
    final existing = _readyFlights[flightKey];
    if (existing != null) {
      return existing;
    }

    late final Future<ChatRuntimeAccountContext> created;
    created = _buildAccountContext(account)
        .then((context) async {
          try {
            await _requireCurrentAccount(account, generation);
          } catch (_) {
            await _disposeContext(context);
            rethrow;
          }
          if (_processWipeRequested ||
              _closed ||
              (_accountGenerations[account.accountId] ?? 0) != generation) {
            await _disposeContext(context);
            throw StateError('user ID 当前绑定已切换，本次旧初始化结果已丢弃');
          }
          final contextKey = _contextKey(
            context.account,
            context.identity,
            context.bindingToken,
          );
          final previousKey = _accountContextKeys[account.accountId];
          if (previousKey != null && previousKey != contextKey) {
            final previous = _readyContexts.remove(previousKey);
            if (previous != null) {
              await _disposeContext(previous);
            }
          }
          _accountContextKeys[account.accountId] = contextKey;
          _readyContexts[contextKey] = context;
          return context;
        })
        .whenComplete(() {
          if (identical(_readyFlights[flightKey], created)) {
            _readyFlights.remove(flightKey);
          }
        });
    _readyFlights[flightKey] = created;
    return created;
  }

  Future<ChatRuntimeAccountContext> _buildAccountContext(
    ChatRuntimeAccount account,
  ) async {
    final generation = _accountGenerations[account.accountId] ?? 0;
    final bindingToken = await _convergeBindingFence(account);
    MlsStateStore? stateStore;
    ChatServiceTransport? transport;
    var keepStateStore = false;
    try {
      // 只在本机身份及KeyPackage准备期间持绑定文件锁。App认证会回调同一实例 / Only hold the binding file lock during the local identity and KeyPackage preparation. App authentication will call back the same instance.
      // 读取身份和签名；网络等待必须退出此锁，避免嵌套的空令牌与当前绑定冲突。 / Read the identity and signature; the network wait must exit this lock to avoid the nested empty token conflicting with the current binding.
      final local = await _runBindingFileMutation(bindingToken, () async {
        await _requireCurrentAccount(account, generation);
        final store = await _stateStore(account);
        stateStore = store;
        final identity = await store.prepareIdentity();
        final crypto =
            _cryptoFactory?.call(identity, store) ??
            MlsCrypto(identity: identity, stateStore: store);
        final fencedCrypto = _ChatBindingFencedMlsCrypto(
          runtime: this,
          bindingToken: bindingToken,
          delegate: crypto,
        );
        final keyPackage = await fencedCrypto.createKeyPackage(
          identity,
          lastResort: true,
        );
        await _requireCurrentAccount(account, generation);
        return (
          identity: identity,
          crypto: crypto,
          fencedCrypto: fencedCrypto,
          keyPackage: keyPackage,
        );
      });
      await _requireCurrentAccount(account, generation);
      final service = await _ensureServiceReady(
        account: account,
        identity: local.identity,
      );
      transport = service.transport;
      final context = ChatRuntimeAccountContext(
        account: account,
        bindingToken: bindingToken,
        deviceId: local.identity.deviceId,
        localKeyPackage: local.keyPackage,
        stateStore: stateStore,
        crypto: local.fencedCrypto,
        transport: transport,
      );
      final confirmed = await _runBindingFileMutation(
        bindingToken,
        () async {
          await _requireCurrentAccount(account, generation);
          return _hasPublication(context);
        },
        gateOperation: 'package_check',
      );
      if (confirmed) {
        context._keyPackageRefresh = _KeyPackageRefresh.pending;
      } else {
        // 首次登记失败仍阻断上下文就绪。
        await _publishCurrentKeyPackage(context, generation);
      }
      keepStateStore = true;
      return context;
    } finally {
      if (!keepStateStore) {
        try {
          if (transport != null) {
            await _disposeUnownedTransport(transport);
          }
        } finally {
          stateStore?.dispose();
        }
      }
    }
  }

  Future<_ChatServiceContext> _ensureServiceReady({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
  }) async {
    final generation = _accountGenerations[account.accountId] ?? 0;
    final transport = _transportFactory(
      identity: identity,
      accessProvider: () async {
        await _requireCurrentAccount(account, generation);
        if (identity.userId != account.userId || identity.deviceId.isEmpty) {
          throw StateError('聊天设备不属于当前账户');
        }
        final access = await requestChatAccess(
          account: account,
          identity: identity,
        );
        await _requireCurrentAccount(account, generation);
        access.validate(DateTime.now().millisecondsSinceEpoch);
        return access;
      },
    );
    try {
      await transport.connect();
    } catch (_) {
      try {
        await _disposeUnownedTransport(transport);
      } catch (_) {
        transport.lastRealtimeDiagnosticCode = 'chat_transport_cleanup_failed';
      }
      rethrow;
    }
    return _ChatServiceContext(transport: transport);
  }

  Future<void> _disposeUnownedTransport(ChatServiceTransport transport) async {
    _transportsPendingDisposal.add(transport);
    await transport.dispose();
    _transportsPendingDisposal.remove(transport);
  }

  /// 首轮邮箱补收结束才调度当前账户的推送登记，失败沿各平台原重试处理。
  void _schedulePushRegistration(
    ChatRuntimeAccount account,
    ChatServiceTransport transport,
    int generation,
    int epoch,
  ) {
    final key = account.accountId;
    final context = _readyContexts[_accountContextKeys[key]];
    if (_receiveOnly ||
        _closed ||
        _processWipeRequested ||
        (_accountGenerations[key] ?? 0) != generation ||
        (_mailboxEpochs[key] ?? 0) != epoch ||
        context == null ||
        !identical(context.transport, transport) ||
        context._pushRegistrationScheduled) {
      return;
    }
    context._pushRegistrationScheduled = true;
    if (Platform.isAndroid) {
      unawaited(_runRuntimeOperation(() async {
        await _requireCurrentAccount(account, generation);
        _startAndroidPushRegistration(context, generation);
      }).catchError((Object error) {
        AppLog.chatConnection('push_registration_failed',
            deviceId: context.deviceId, code: chatDiagnosticCode(error));
      }));
    } else {
      unawaited(_registerApplePush(context, generation));
    }
  }

  Future<void> _registerApplePush(
    ChatRuntimeAccountContext context,
    int generation,
  ) async {
    final account = context.account;
    Future<void> requireCurrent() => _requireCurrentAccount(account, generation);
    try {
      await _runRuntimeOperation(() async {
        await _ensurePushEndpointWithRetry(
          account: account,
          identity: context.identity,
          prefs: await _prefs,
          transport: context.transport,
          requireCurrent: requireCurrent,
        );
      });
    } catch (error) {
      AppLog.chatConnection('push_registration_failed',
          deviceId: context.deviceId, code: chatDiagnosticCode(error));
    }
  }

  void _startAndroidPushRegistration(
    ChatRuntimeAccountContext context,
    int generation,
  ) {
    _androidPushRegistration?.registration.dispose();
    final account = context.account;
    Future<void> requireCurrent() =>
        _requireCurrentAccount(account, generation);

    final registration = AndroidPushRegistration(
      network: _appPushService?.networkAvailability ?? const Stream.empty(),
      tokenChanges: push.tokenChanges,
      register: () => _runRuntimeOperation(() async {
        await requireCurrent();
        await _ensurePushEndpoint(
          account: account,
          identity: context.identity,
          prefs: await _prefs,
          transport: context.transport,
          requireCurrent: requireCurrent,
        );
      }),
    );
    _androidPushRegistration = (
      accountId: account.accountId,
      registration: registration,
    );
    registration.start();
  }

  Future<void> _ensurePushEndpoint({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
    required SharedPreferences prefs,
    required ChatServiceTransport transport,
    required Future<void> Function() requireCurrent,
  }) async {
    await requireCurrent();
    final pushCacheKey = _pushRegistrationCacheKey(account, identity);
    final expiresCacheKey = '$pushCacheKey.expires_at';
    final cachedExpiresAt = prefs.getInt(expiresCacheKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cachedPushRegistration = prefs.getString(pushCacheKey) ?? '';
    AppPushToken? pushToken;
    if (!Platform.isAndroid &&
        cachedExpiresAt - _pushEndpointRefreshSkewMillis > now &&
        cachedPushRegistration.isNotEmpty) {
      try {
        pushToken = await _readPushToken();
      } catch (_) {
        // 已有未临期推送端点时，平台暂时取不到 Token 不能让整个 Chat 上下文失效。 / When there is an pre-term push endpoint, the platform cannot get the Token for the time being and cannot invalidate the entire Chat context.
        return;
      }
      // 本机缓存只能证明上一次输入相同，不能证明 聊天服务模块端点仍存在。 / The cache of this machine can only prove that the last input is the same, but not that the end point of the chat service module still exists.
      // Token 可读时继续幂等登记，修复服务端删除失效端点后的永久失联。 / When the token is available, continue idempotent registration to restore connectivity after the server removes an invalid endpoint.
      // Token 可读时始终继续幂等登记，不能用本机缓存推断服务端端点仍存在。 / Whenever the token is available, always continue idempotent registration; a local cache cannot prove that the server endpoint still exists.
    }
    // 端点登记必须使用平台返回的真实令牌；失败由调用侧的登记重试处理。
    pushToken ??= await _readPushToken();
    await requireCurrent();
    final key = account.accountId;
    var mailbox = _mailboxDrains[key];
    if (mailbox == null &&
        transport is ChatConnection &&
        !transport.canRegisterPush &&
        !_mailboxRetryTimers.containsKey(key)) {
      // 恢复前台或令牌变化也沿原账户单飞取信，登记不会发起一条新连接。
      mailbox = _drainMailbox(account, transport);
    }
    if (mailbox != null) {
      await mailbox;
      await requireCurrent();
    }

    final expiresAt = DateTime.now().toUtc().add(_pushEndpointTtl);
    await transport.registerPushEndpoint(
      pushProvider: pushToken.provider,
      pushToken: pushToken.token,
      apnsEnvironment: pushToken.apnsEnvironment,
      expiresAtMillis: expiresAt.millisecondsSinceEpoch,
    );
    await requireCurrent();
    await prefs.setInt(expiresCacheKey, expiresAt.millisecondsSinceEpoch);
    await prefs.setString(
      pushCacheKey,
      '${pushToken.provider}|${pushToken.apnsEnvironment ?? ''}|${pushToken.token}',
    );
  }

  /// Apple 端点在启动和令牌更新时沿用既有有界重试。
  Future<void> _ensurePushEndpointWithRetry({
    required ChatRuntimeAccount account,
    required ChatDevice identity,
    required SharedPreferences prefs,
    required ChatServiceTransport transport,
    required Future<void> Function() requireCurrent,
  }) async {
    for (var attempt = 0; attempt < 3; attempt += 1) {
      try {
        await _ensurePushEndpoint(
          account: account,
          identity: identity,
          prefs: prefs,
          transport: transport,
          requireCurrent: requireCurrent,
        );
        return;
      } catch (_) {
        if (attempt == 2) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 250 << attempt));
      }
    }
  }

  Future<AppPushToken> _readPushToken() {
    return push.initialize();
  }

  Future<ChatRuntimeAccount> _readAccount({String? expectedAccountId}) {
    return _runRuntimeOperation(
      () => _readAccountInternal(expectedAccountId: expectedAccountId),
    );
  }

  Future<ChatRuntimeAccount> _readAccountInternal({
    String? expectedAccountId,
  }) async {
    _ensureActive();
    final account = await currentAccount(expectedAccountId: expectedAccountId);
    if (account == null) {
      throw StateError('宿主尚未提供聊天账户');
    }
    if (expectedAccountId != null && account.accountId != expectedAccountId) {
      throw StateError('宿主聊天账户已切换');
    }
    return account;
  }

  Future<void> _requireCurrentAccount(
    ChatRuntimeAccount frozen,
    int generation, {
    String changedMessage = '聊天账户绑定已变化，拒绝旧请求结果',
  }) async {
    _ensureActive();
    final current = await _readAccount(expectedAccountId: frozen.accountId);
    _ensureActive();
    if (_blockedAccountIds.contains(frozen.accountId) ||
        (_accountGenerations[frozen.accountId] ?? 0) != generation ||
        current.accountId != frozen.accountId ||
        current.userId != frozen.userId ||
        current.bindingScope != frozen.bindingScope ||
        current.hostIndex != frozen.hostIndex) {
      throw StateError(changedMessage);
    }
  }

  static ChatBinding _bindingForAccount(ChatRuntimeAccount account) =>
      ChatBinding(
        bindingScope: account.bindingScope,
        userId: account.userId,
        accountId: account.accountId,
      );

  ChatFlow<ChatBindingFenceToken> _messageFlow(
    ChatRuntimeAccountContext context, {
    Future<void> Function(List<ChatQueuedMessage>)? onQueued,
    List<int> groupIdBytes = const [],
  }) {
    return ChatFlow<ChatBindingFenceToken>(
      groupIdBytes: groupIdBytes,
      crypto: context.crypto,
      store: _store,
      bindingToken: context.bindingToken,
      ownerUserId: context.account.userId,
      currentAccountId: context.account.accountId,
      onQueued: onQueued,
      deliveryScheduler: (conversationId, delivery) =>
          _scheduleOutboundDelivery(context, conversationId, delivery),
      deliverer: (message, _, recipientUserId, recipientDeviceId) {
        return ChatFlow.deliverWithTransport(
          transport: context.transport,
          message: message,
          recipientUserId: recipientUserId,
        );
      },
      afterIncomingStore: (message, content) async =>
          _scheduleIncomingCloudAttachment(
            context,
            message.conversationId,
            content,
            messageId: message.messageId,
          ),
    );
  }

  void _scheduleIncomingCloudAttachment(
    ChatRuntimeAccountContext context,
    String conversationId,
    ChatContent content, {
    String? messageId,
  }) {
    if (messageId != null && AppLog.diagnosticsEnabled) {
      AppLog.recordChatTiming(
        DateTime.now().millisecondsSinceEpoch,
        stage: 'inbound_stored',
        reference: crypto_hash.sha256.convert(utf8.encode(messageId)).toString().substring(0, 12),
      );
    }
    if (!content.isMedia || (content.attachmentId ?? '').isEmpty) {
      return;
    }
    unawaited(
      _downloadIncomingCloudAttachment(
        context,
        conversationId,
        content,
        messageId: messageId,
      ).catchError((Object _) {
        // 有界重试耗尽后保留本地控制消息，等待用户点原附件重试。
      }),
    );
  }

  Future<void> _downloadIncomingCloudAttachment(
    ChatRuntimeAccountContext context,
    String conversationId,
    ChatContent content, {
    String? messageId,
    bool waitForAck = true,
    bool cacheOnly = false,
    File? localVoice,
  }) {
    final attachmentId = content.attachmentId ?? '';
    final key = '${context.account.accountId}|$conversationId|$attachmentId';
    final existing = _incomingAttachmentDownloads[key];
    if (existing != null) {
      return waitForAck ? existing.settled : existing.available;
    }

    final available = Completer<void>();
    available.future.ignore();
    void markAvailable() {
      if (!available.isCompleted) available.complete();
    }

    late final Future<void> task;
    task =
        _runRuntimeOperation(() async {
              Object? firstError;
              StackTrace? firstStack;
              const retryDelays = [
                Duration(milliseconds: 250),
                Duration(seconds: 1),
                Duration(seconds: 3),
                Duration(seconds: 8),
              ];
              for (
                var attempt = 0;
                attempt <= retryDelays.length;
                attempt += 1
              ) {
                if (attempt > 0) {
                  await Future<void>.delayed(retryDelays[attempt - 1]);
                }
                try {
                  await _cacheIncomingCloudAttachment(
                    context,
                    conversationId,
                    content,
                    messageId: messageId,
                    onAvailable: markAvailable,
                    cacheOnly: cacheOnly,
                    localVoice: localVoice,
                  );
                  markAvailable();
                  chatAttachmentTrace(attachmentId, 'received_attachment');
                  return;
                } catch (error, stack) {
                  if (firstError == null) {
                    firstError = error;
                    firstStack = stack;
                    chatAttachmentTrace(
                      attachmentId,
                      'first_download_failure',
                      error: error,
                    );
                  }
                  if (cacheOnly ||
                      (available.isCompleted &&
                          content.kind == ChatMessageKind.audio) ||
                      localVoice != null ||
                      error is ChatMediaTooLargeException ||
                      const {
                        'attachment_identity_invalid',
                        'attachment_size_invalid',
                        'attachment_cache_limit',
                        'attachment_cache_mismatch',
                        'attachment_binding_changed',
                        'attachment_prefix_missing',
                      }.contains(chatDiagnosticCode(error))) {
                    break;
                  }
                }
              }
              Error.throwWithStackTrace(
                firstError ?? StateError('chat_attachment_download_failed'),
                firstStack ?? StackTrace.current,
              );
            })
            .catchError((Object error, StackTrace stack) {
              if (!available.isCompleted) available.completeError(error, stack);
              Error.throwWithStackTrace(error, stack);
            })
            .whenComplete(() {
              if (identical(_incomingAttachmentDownloads[key]?.settled, task)) {
                _incomingAttachmentDownloads.remove(key);
              }
            });
    _incomingAttachmentDownloads[key] = (
      available: available.future,
      settled: task,
    );
    task.ignore();
    return waitForAck ? task : available.future;
  }

  /// 下载的是不透明MLS帧文件；已消费块保留保护前缀，重试只能续用原结果。 / The downloaded file contains opaque MLS frames; retain the protected prefix for consumed chunks, and allow retries to resume only the original result.
  Future<void> _cacheIncomingCloudAttachment(
    ChatRuntimeAccountContext context,
    String conversationId,
    ChatContent content, {
    String? messageId,
    required void Function() onAvailable,
    required bool cacheOnly,
    File? localVoice,
  }) async {
    if (!content.isMedia) {
      return;
    }
    final attachmentId = content.attachmentId!;
    Future<bool> stillStored() => _store.hasIncomingAttachment(
      bindingToken: context.bindingToken,
      conversationId: conversationId,
      attachmentId: attachmentId,
      messageKind: content.kind,
      messageId: messageId,
    );
    if (!await stillStored()) {
      if (localVoice != null) {
        throw const ChatConnectionException('attachment_voice_message_missing');
      }
      return;
    }
    final directory = await _attachmentDirectoryForToken(context.bindingToken);
    final cachePath = ChatFlow.attachmentCachePath(
      cacheDirectory: directory,
      conversationId: conversationId,
      attachmentId: attachmentId,
      fileName: content.fileName!,
    );
    // 媒体控制消息落库前已经核验 MLS 发送者；CID 只用于定位附件原件。 / The MLS sender has already been verified before the media control message is persisted; the CID is used only to locate the original attachment.
    final sender = content.senderIdentity!.split(':');
    if (sender.length != 2 || sender.any((part) => part.isEmpty)) {
      throw const ChatConnectionException('attachment_identity_invalid');
    }
    final ownerCid = sender.first;
    final cached = await AttachmentVault.hasCache(cachePath);
    if (!cached && cacheOnly) return;
    final engine = await _attachmentEngine(context);
    if (cached) {
      final file = File(cachePath);
      if (await file.length() != content.byteSize ||
          await MlsAttachment.digest(file) != content.plainSha256) {
        throw StateError('附件最终缓存损坏，不能重新推进接收链');
      }
      // 缓存提交后被中断时补终态；此动作幂等，不重新处理Welcome。 / Complete the terminal state after an interruption following the cache commit; this operation is idempotent and does not process Welcome again.
      await _attachmentStage(
        attachmentId,
        'receive_finish',
        () => engine.finish(content.attachmentGroupId!),
      );
      onAvailable();
      await _acknowledgeReceivedAttachment(context, content, ownerCid);
      final temp = Directory('${directory.path}/.tmp');
      try {
        await _cleanIncomingFiles(
          context,
          File('${temp.path}/${_safePath(attachmentId)}.download'),
          File('${temp.path}/${_safePath(attachmentId)}.plain'),
        );
      } catch (error) {
        chatAttachmentTrace(attachmentId, 'receive_cleanup', error: error);
      }
      return;
    }
    final temp = Directory('${directory.path}/.tmp');
    await _runBindingFileMutation(
      context.bindingToken,
      () => temp.create(recursive: true),
    );
    final cipher = File('${temp.path}/${_safePath(attachmentId)}.download');
    final groupSidecar = File('${cipher.path}.roster');
    final plain = File('${temp.path}/${_safePath(attachmentId)}.plain');
    final recovered = localVoice == null
        ? null
        : File('${temp.path}/${_safePath(attachmentId)}.restore');
    if (localVoice != null) {
      await _attachmentStage(attachmentId, 'receive_restore_voice', () async {
        await _runBindingFileMutation(context.bindingToken, () async {
          await _verifyVoiceCopy(content, localVoice);
          await AttachmentVault.cache(
            source: localVoice,
            cachePath: recovered!.path,
          );
        });
        try {
          await engine.verifyRestoredVoice(content, recovered!);
        } catch (_) {
          await _releaseRestoredVoice(context, recovered!);
          rethrow;
        }
      });
    } else {
      // 上次提交留下的原附件副本必须先通过完整摘要，之后仍由 MLS 复核前缀。
      final partial = File('$cachePath.part');
      await _runBindingFileMutation(context.bindingToken, () async {
        if (await plain.exists() ||
            !await AttachmentVault.hasCache(partial.path)) {
          return;
        }
        if (await partial.length() != content.byteSize ||
            await MlsAttachment.digest(partial) != content.plainSha256) {
          return;
        }
        await AttachmentVault.cache(source: partial, cachePath: plain.path);
      });
      if (!await cipher.exists()) {
        await _attachmentStage(
          attachmentId,
          'receive_verify_cipher',
          () => context.transport.downloadEncryptedAttachment(
            ownerCid: ownerCid,
            attachmentId: attachmentId,
            target: cipher,
            expectedByteSize: content.cipherByteSize!,
            expectedSha256: content.cipherSha256!,
          ),
        );
      }
      if (content.groupSidecar case final reference?) {
        final offset = (content.cipherByteSize! + chatAttachmentChunkBytes - 1) ~/ chatAttachmentChunkBytes;
        await _attachmentStage(attachmentId, 'receive_group_sidecar', () => context.transport.downloadEncryptedAttachment(
          ownerCid: ownerCid, attachmentId: attachmentId, target: groupSidecar,
          expectedByteSize: reference.size, expectedSha256: reference.sha256, firstChunk: offset,
        ));
      }
      try {
        await _attachmentStage(
          attachmentId,
          'receive_decrypt',
          () => engine.open(
            content: content,
            cipher: cipher,
            target: plain,
            groupSidecar: content.groupSidecar == null ? null : groupSidecar,
            trace: <T>(stage, action) =>
                _attachmentStage<T>(attachmentId, 'receive_$stage', action),
          ),
        );
      } on MlsAttachmentCipherMismatch {
        // 中断的下载可能留下不完整密文。仅移除这一个副本，下次沿原 ID
        // 重新取密文。已经核验的接收前缀和 MLS 进度用于续传。
        try {
          await _runBindingFileMutation(context.bindingToken, () async {
            if (await cipher.exists()) await cipher.delete();
          });
        } catch (error) {
          chatAttachmentTrace(
            attachmentId,
            'receive_cipher_cleanup',
            error: error,
          );
        }
        rethrow;
      }
    }
    final bool saved;
    try {
      saved = await _attachmentStage(
        attachmentId,
        'receive_cache',
        () => _runBindingFileMutation(context.bindingToken, () async {
          if (!await stillStored()) return false;
          await _saveReceivedAttachmentToCacheMutation(
            bindingToken: context.bindingToken,
            conversationId: conversationId,
            attachmentId: attachmentId,
            fileName: content.fileName!,
            contentType: content.mime!,
            filePath: recovered?.path ?? plain.path,
            byteSize: content.byteSize!,
            maxByteSize: content.byteSize!,
          );
          final finalFile = File(cachePath);
          if (await finalFile.length() != content.byteSize ||
              await MlsAttachment.digest(finalFile) != content.plainSha256) {
            throw StateError('附件最终缓存损坏，不能重新推进接收链');
          }
          return true;
        }),
      );
    } finally {
      if (recovered != null) await _releaseRestoredVoice(context, recovered);
    }

    if (!saved) {
      if (localVoice != null) {
        throw const ChatConnectionException('attachment_voice_message_missing');
      }
      return;
    }
    await _attachmentStage(
      attachmentId,
      'receive_finish',
      () => engine.finish(content.attachmentGroupId!),
    );
    onAvailable();
    // 已核验正文先可打开，回执独立继续。
    final hub = _realtimeHubs[context.account.accountId];
    if (hub != null && !hub.closed) {
      unawaited(
        _notifyRealtimeHub(hub).catchError((Object error) {
          chatAttachmentTrace(attachmentId, 'receive_notify', error: error);
        }),
      );
    }
    await _acknowledgeReceivedAttachment(context, content, ownerCid);
    try {
      await _attachmentStage(
        attachmentId,
        'receive_cleanup',
        () => _cleanIncomingFiles(context, cipher, plain),
      );
    } catch (_) {
      // The receipt and cache are already durable.
    }
  }

  Future<void> _acknowledgeReceivedAttachment(
    ChatRuntimeAccountContext context,
    ChatContent content,
    String ownerCid,
  ) async {
    final id = content.attachmentId!;
    final key = (ownerCid, id);
    final acknowledged = context._acknowledgedVoices;
    final voice = content.kind == ChatMessageKind.audio;
    if (voice && acknowledged.contains(key)) return;
    await _attachmentStage(
      id,
      'receive_ack',
      () => context.transport.acknowledgeAttachment(ownerCid, id),
    );
    if (voice) {
      if (acknowledged.length >= 256) acknowledged.remove(acknowledged.first);
      acknowledged.add(key);
    }
  }

  Future<void> _releaseRestoredVoice(
    ChatRuntimeAccountContext context,
    File recovered,
  ) async {
    try {
      await _runBindingFileMutation(context.bindingToken, () async {
        if (await recovered.exists()) await recovered.delete();
      });
    } catch (_) {
      // 清理失败不得覆盖恢复或落盘的首个错误。
    }
  }

  Future<void> _cleanIncomingFiles(
    ChatRuntimeAccountContext context,
    File cipher,
    File plain,
  ) => _runBindingFileMutation(context.bindingToken, () async {
    if (await cipher.exists()) await cipher.delete();
    if (await plain.exists()) await plain.delete();
  });

  /// 聊天服务模块邮箱的唯一入站 Message 边界；服务端路由身份与密文内身份必须一致。 / The unique inbound Message boundary of the chat service module mailbox; the routing identity of the server must be consistent with the identity in the cidtext.
  Future<({List<String> ids, bool waitingForGroup})> _processMailboxMessage(
    ChatRuntimeAccountContext context,
    String senderUserId,
    List<int> messageBytes,
  ) async {
    late final EncryptedMessage message;
    try {
      message = EncryptedMessage.fromBuffer(messageBytes);
    } catch (_) {
      throw const FormatException('Chat 邮箱 Message 无法解析');
    }
    if (message.senderUserId != senderUserId ||
        message.recipientUserId != context.account.userId ||
        message.recipientDeviceId != context.identity.deviceId) {
      throw const FormatException('Chat 邮箱路由与 Message 身份不一致');
    }
    validateChatEnvelope(message);
    if (message.conversationId.startsWith('dm:')) {
      var id = await _readDirectGroup(context, message.conversationId);
      if (id.isEmpty) {
        // 首次 Welcome 可能先于群绑定开放到达，保留邮箱原件等待补拉。 / The first Welcome may arrive before the binding is published; leave it in the mailbox for retry.
        return (ids: const <String>[], waitingForGroup: true);
      }
      if (!listEquals(id, message.groupId)) {
        id = await _readDirectGroup(
          context,
          message.conversationId,
          refresh: true,
        );
      }
      if (!listEquals(id, message.groupId)) {
        // 新 Welcome 可能在候选组发布前到达。继续保留原件，补拉后再核对。
        return (ids: const <String>[], waitingForGroup: true);
      }
    }
    final accepted = <EncryptedMessage>[];
    var waiting = false;
    // 每次都复核原生精确请求收据；仅存在同message_id的业务行不能授权ACK。 / Review the native precise request receipt every time; only the business line with the same message_id cannot authorize ACK.
    if (message.conversationId.startsWith('grp:')) {
      accepted.addAll(
        await _groupFlow(context).processIncomingGroupMessage(messageBytes),
      );
      waiting = accepted.isEmpty;
    } else {
      final result = await _messageFlow(
        context,
      ).processIncomingMessageBytes(messageBytes);
      accepted.addAll(result.acceptedMessages);
      waiting = result.queuedPending;
      // Welcome 成功持久确认也可 ACK 自身；缓冲的 out_of_order 不能 ACK。 / Welcome successful and persistent confirmation can also ACK itself; the buffered out_of_order cannot be ACKed.
      if (result.accepted &&
          !accepted.any((item) => item.messageId == message.messageId)) {
        accepted.add(message);
      }
    }
    return (
      ids: accepted.map((item) => item.messageId).toList(growable: false),
      waitingForGroup: waiting,
    );
  }

  Future<File> _publicationFile(ChatBindingFenceToken token) async {
    final directory = await _bindingDirectory(
      userId: token.ownerUserId,
      accountId: token.accountId,
    );
    final file = _ChatCrossIsolateCoordinator._directFile(
      directory,
      'keypackage',
    );
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) {
      throw StateError('KeyPackage 回执路径不是普通文件');
    }
    return file;
  }

  List<int> _publicationDigest(ChatRuntimeAccountContext context) {
    final account = context.account;
    final package = context.localKeyPackage;
    final scope = jsonEncode([
      account.userId,
      account.accountId,
      account.chainId,
      account.bindingScope,
      account.hostIndex,
      context.bindingToken.generation,
      context.deviceId,
      package.keyPackageRef,
      package.notBeforeMillis,
      package.notAfterMillis,
    ]);
    return ascii.encode(crypto_hash.sha256.convert(utf8.encode(scope)).toString());
  }

  Future<bool> _hasPublication(ChatRuntimeAccountContext context) async {
    final package = context.localKeyPackage;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!package.lastResort ||
        package.userId != context.account.userId ||
        package.deviceId != context.deviceId ||
        now < package.notBeforeMillis ||
        now >= package.notAfterMillis) {
      return false;
    }
    final file = await _publicationFile(context.bindingToken);
    final digest = _publicationDigest(context);
    if (!await file.exists() || await file.length() != digest.length) {
      return false;
    }
    return listEquals(await file.readAsBytes(), digest);
  }

  void _scheduleKeyPackageRefresh(
    ChatRuntimeAccount account,
    ChatServiceTransport transport,
    int generation,
    int epoch,
  ) {
    final context = _readyContexts[_accountContextKeys[account.accountId]];
    if (context == null ||
        !identical(context.transport, transport) ||
        context._keyPackageRefresh != _KeyPackageRefresh.pending) {
      return;
    }
    context._keyPackageRefresh = _KeyPackageRefresh.publishing;
    unawaited(_runRuntimeOperation(() async {
      await _requireMailboxCurrent(account, generation, epoch);
      await _publishCurrentKeyPackage(context, generation, afterMailbox: true);
      context._keyPackageRefresh = _KeyPackageRefresh.idle;
    }).catchError((Object error) {
      context._keyPackageRefresh = _KeyPackageRefresh.pending;
      AppLog.chatConnection(
        'key_package_refresh_failed',
        deviceId: context.deviceId,
        code: chatDiagnosticCode(error),
      );
    }));
  }

  /// 当前设备只发布本机 OpenMLS 持有的 Last Resort KeyPackage。
  Future<void> _publishCurrentKeyPackage(
    ChatRuntimeAccountContext context,
    int generation, {
    bool afterMailbox = false,
  }) async {
    await _requireCurrentAccount(context.account, generation);
    await _store.validateBindingFenceToken(context.bindingToken);
    final lastResort = context.localKeyPackage;
    if (lastResort.userId != context.account.userId ||
        lastResort.deviceId != context.deviceId) {
      throw const MlsException(
        MlsErrorCode.invalidResponse,
        'OpenMLS KeyPackage 与当前本机 user ID 设备身份不一致',
      );
    }
    if (!lastResort.lastResort) {
      throw const MlsException(
        MlsErrorCode.invalidResponse,
        'OpenMLS Last Resort KeyPackage 不合法',
      );
    }
    final transport = context.transport;
    if (afterMailbox && transport is ChatConnection) {
      await transport.publishKeyPackage(lastResort, afterMailbox: true);
    } else {
      await transport.publishKeyPackage(lastResort);
    }
    await _runBindingFileMutation(
      context.bindingToken,
      () async {
        await _requireCurrentAccount(context.account, generation);
        if (await _hasPublication(context)) return;
        // 按实际包引用确认原提交，发布失败或回执不匹配时不落本机凭据。
        for (final entry in await context.crypto.pendingMessageResults(null)) {
          final result = (entry['result'] as Map).cast<String, dynamic>();
          if (result['key_package_ref'] == lastResort.keyPackageRef) {
            await context.crypto.acknowledgeMessage(
              (entry['request'] as Map)['message_id'] as String,
            );
          }
        }
        await _requireCurrentAccount(context.account, generation);
        final file = await _publicationFile(context.bindingToken);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(_publicationDigest(context), flush: true);
      },
      gateOperation: 'package_confirm',
    );
  }

  Future<CitizenNetwork>? _legacyMlsNetwork;

  Future<String> _mlsDirectoryOwner(ServiceUserIdentity user) async {
    // 旧目录仅属于原有单链。其他链使用完整用户键的摘要，跨平台长度一致。
    final legacy = await (_legacyMlsNetwork ??= CitizenSdk.prepareNetwork(
      'CN',
      modules: CitizenSdkModules.wallet,
    ));
    if (legacy.chainId == user.chainId &&
        legacy.genesisHash == user.genesisHash) {
      return user.cidNumber;
    }
    return 'scoped-${crypto_hash.sha256.convert(utf8.encode(jsonEncode(user.toJson())))}';
  }

  Future<MlsStateStore> _stateStore(ChatRuntimeAccount account) async {
    final userId = account.userId;
    final factory = _stateStoreFactory;
    if (factory != null) {
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        throw UnsupportedError('MLS存储替身仅用于测试');
      }
      return factory(userId);
    }
    return MlsStateStore.prepare(
      userId,
      directoryOwner: await _mlsDirectoryOwner(account.userIdentity),
    );
  }

  /// 离线自动准备同一MLS身份；不请求聊天网络、权益、钱包授权或设备登记。 / Automatically prepare the same MLS identity offline; do not request chat network, rights and interests, wallet authorization or device registration.
  Future<ChatDevice> readLocalMlsIdentity() async {
    _ensureActive();
    final account = await _readAccount();
    final generation = _accountGenerations[account.accountId] ?? 0;
    Future<void> requireCurrent() async {
      try {
        // 自动准备复用唯一账户/绑定/域/App/代次守卫。 / Automatically prepare to reuse the unique account/binding/domain/App/secondary guard.
        await _requireCurrentAccount(account, generation);
      } on StateError {
        throw const MlsException(
          MlsErrorCode.stateOwnerMismatch,
          'MLS准备期间身份已切换',
        );
      }
    }

    await requireCurrent();
    final identity = await _runUserFileMutation(
      userId: account.userId,
      operation: () async {
        final store = await _stateStore(account);
        await requireCurrent();
        final identity = await store.prepareIdentity();
        await requireCurrent();
        return identity;
      },
    );
    // 文件屏障退出仍有异步边界，交付前再次核对账户和运行态。 / There is still an asynchronous boundary when exiting the file barrier. Check the account and operating status again before delivery.
    await requireCurrent();
    return identity;
  }

  /// 通讯录复用同一已存在MLS身份，不启动聊天网络或请求会员权益。 / The address book reuses the same existing MLS identity, and does not start the chat network or request membership rights and interests.
  /// 仅协议与业务落库持当前绑定短屏障，网络交换不持文件锁；晚回结果不得跨绑定。 / Only protocol work and business-data persistence hold the short barrier for the current binding. Network exchanges hold no file lock, and late results must not cross bindings.
  Future<List<List<int>>> synchronizeContacts({
    required ContactMlsExchange exchange,
    required Future<List<List<int>>> Function() snapshots,
    required ContactMlsApply apply,
  }) => _runRuntimeOperation(() async {
    final account = await _readAccountInternal();
    final generation = _accountGenerations[account.accountId] ?? 0;
    final token = await _convergeBindingFence(account);
    Future<void> requireCurrent() async {
      // 账户判定复用唯一守卫，网络与业务落库前后的检查时点保持。 / Reuse the sole account guard, preserving the existing check points before and after network operations and business-data persistence.
      await _requireCurrentAccount(
        account,
        generation,
        changedMessage: '通讯录同步期间宿主账户已失效',
      );
      await _runBindingFileMutation(token, () async {});
    }

    await requireCurrent();
    final store = await _stateStore(account);
    _ChatBindingFencedMlsCrypto? fenced;
    try {
      if (store.ownerUserId != account.userId) {
        throw StateError('通讯录MLS存储所有者不一致');
      }
      final identity = await _runBindingFileMutation(token, () async {
        await requireCurrent();
        return store.readIdentity();
      });
      await requireCurrent();
      fenced = _ChatBindingFencedMlsCrypto(
        runtime: this,
        bindingToken: token,
        delegate:
            _cryptoFactory?.call(identity, store) ??
            MlsCrypto(identity: identity, stateStore: store),
      );
      final result =
          await MlsContactSync(
            identity: identity,
            crypto: fenced,
            exchange: exchange,
            requireCurrent: requireCurrent,
          ).synchronize(
            snapshots: () => _runBindingFileMutation(token, () async {
              await requireCurrent();
              final payloads = await snapshots();
              await requireCurrent();
              return payloads;
            }),
            apply: (payload) => _runBindingFileMutation(token, () async {
              await requireCurrent();
              await apply(payload);
              await requireCurrent();
            }),
          );
      await requireCurrent();
      return result;
    } finally {
      fenced?.dispose();
      store.dispose();
    }
  });

  /// 认证账户事实只来自App；不请求钱包、权益或聊天连接。 / Authentication account facts only come from the App; wallet, rights and interests or chat connections are not requested.
  ///
  /// 与本机擦除共用用户文件屏障，签名前后复核App事实及账户失效代次； / Erase the barrier of shared user files with this machine, and review the facts of the App and the number of account failures before and after signing;
  /// 等待期间切换/换绑/关闭时丢弃证明，不自动补身份或回退旧设备签名。 / Discard the certificate when switching/rebinding/closing during the waiting period, and do not automatically make up the identity or return the old device signature.
  Future<MlsAuthenticationProof> createMlsAuthenticationProof(
    MlsAuthenticationRequest request,
  ) => _runRuntimeOperation(() async {
    request.validate();
    final account = await _readAccountInternal();
    _ensureActive();
    final generation = _accountGenerations[account.accountId] ?? 0;
    // 只复用判断实现，签名前后及文件屏障退出后的复核均保留。 / Only reuse judgment implementation, and the review before and after signing and after exiting the file barrier are retained.
    Future<void> requireCurrentAccount() => _requireCurrentAccount(
      account,
      generation,
      changedMessage: 'MLS认证期间宿主账户已失效',
    );

    await requireCurrentAccount();
    final proof = await _runUserFileMutation(
      userId: account.userId,
      operation: () async {
        final store = await _stateStore(account);
        if (store.ownerUserId != account.userId) {
          throw StateError('MLS认证存储所有者不一致');
        }
        await requireCurrentAccount();
        final proof = await store.signAuthentication(
          accountId: account.accountId,
          chainId: account.chainId,
          genesisHash: account.bindingScope,
          request: request,
        );
        await requireCurrentAccount();
        MlsAuthenticationRequest.validateExpiry(
          (proof.toJson()['expires_at']! as int),
        );
        return proof;
      },
    );
    // 文件屏障退出仍有异步等待，必须在真正交付调用方前再次复核。 / The exit of the file barrier is still waiting asynchronously, and must be reviewed again before the actual delivery of the caller.
    await requireCurrentAccount();
    MlsAuthenticationRequest.validateExpiry(
      (proof.toJson()['expires_at']! as int),
    );
    return proof;
  });
  Future<void>? _starting;
  Future<void>? _stopping;
  bool _running = false;
  bool _stopped = false;

  /// 表示同步生命周期已启动，不表示网络始终在线；断网由原有运行时负责重连。 / It means that the synchronous lifecycle has been started, which does not mean that the network is always online; the original running time is responsible for reconnection when the network is disconnected.
  bool get isRunning => _running && !_stopped;

  /// 所有完整页面共用当前聊天 实例持有的密文仓库。 / All complete pages share the ciptertext repository held by the current chat instance.
  ChatStore get store => chatStore;

  Future<void> start({
    Future<void> Function()? onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) async {
    if (_stopped) {
      throw StateError('聊天实例已停止，请创建新实例');
    }
    if (_running) {
      return;
    }
    final active = _starting;
    if (active != null) {
      return active;
    }
    final pending = _start(onNotice, onConnectionChanged);
    _starting = pending;
    try {
      await pending;
    } finally {
      if (identical(_starting, pending)) {
        _starting = null;
      }
    }
  }

  Future<void> _start(
    Future<void> Function()? onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  ) async {
    await startRealtimeSync(
      onNotice: onNotice ?? () async {},
      onConnectionChanged: onConnectionChanged,
    );
    if (_stopped) {
      throw StateError('聊天实例已停止');
    }
    _running = true;
  }

  /// 停止是实例终态：先封住新操作，再收口初始化、实时资源和 MLS 上下文，不删除历史。 / Stop is the final state of the instance: first seal the new operation, and then close the initialization, real-time resources and MLS context, and do not delete the history.
  Future<void> stop() {
    onClosing?.call();
    _stopped = true;
    _running = false;
    final active = _stopping;
    if (active != null) {
      return active;
    }
    final starting = _starting;
    final pending = Future.wait<void>([
      if (starting != null)
        starting.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      _closeRuntime(),
    ]).then<void>((_) {});
    _stopping = pending;
    // 关闭失败仍允许重试清理，但绝不允许重启一个已停止的实例。 / A failed close may retry cleanup, but a stopped instance must never restart.
    pending.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_stopping, pending)) {
          _stopping = null;
        }
      },
    );
    return pending;
  }

  Future<void> close() => stop();
}

class _ChatServiceContext {
  const _ChatServiceContext({required this.transport});

  final ChatServiceTransport transport;
}

String _newPendingMessageId(String conversationId, int millis) =>
    'pending:${_safePath(conversationId)}:$millis:${_newNonce()}';

String _newPendingAttachmentId(String conversationId, int millis) =>
    // 附件ID遵守原MLS及HTTP字符合同；会话隔离仍由存储和授权上下文承担。 / The attachment ID complies with the original MLS and HTTP character contract; session isolation is still borne by the storage and authorization context.
    'attachment_${millis}_${_newNonce()}';

Future<T> _attachmentStage<T>(
  String? id,
  String stage,
  Future<T> Function() action,
) async {
  final timer = Stopwatch()..start();
  try {
    final result = await action();
    chatAttachmentTrace(id, stage, elapsedMicros: timer.elapsedMicroseconds);
    if (id != null && id.isNotEmpty) {
      chatMessageTrace(
        id,
        'attachment_$stage',
        'ok',
        elapsedMicros: timer.elapsedMicroseconds,
      );
    } else if (stage == 'picker_authorization') {
      AppLog.chatPicker(
        'attachment_picker_authorization',
        elapsedMicros: timer.elapsedMicroseconds,
      );
    }
    return result;
  } on Object catch (error) {
    final code = chatAttachmentTrace(
      id,
      stage,
      error: error,
      elapsedMicros: timer.elapsedMicroseconds,
    );
    if (id != null && id.isNotEmpty) {
      chatMessageTrace(
        id,
        'attachment_$stage',
        code,
        elapsedMicros: timer.elapsedMicroseconds,
      );
    } else if (stage == 'picker_authorization') {
      AppLog.chatPicker(
        'attachment_picker_authorization',
        code: code,
        elapsedMicros: timer.elapsedMicroseconds,
        request: error is SquareAuthenticationException
            ? (
                route: error.request.route,
                operation: error.request.name,
                status: error.statusCode,
                code: error.errorCode,
                parse: false,
              )
            : null,
      );
    }
    rethrow;
  }
}

/// 仅记录附件随机引用、固定阶段和协议错误码，不输出路径或异常正文。
String chatAttachmentTrace(
  String? id,
  String stage, {
  Object? error,
  String? code,
  int? status,
  int? elapsedMicros,
}) {
  final reference = id == null || id.isEmpty
      ? '-'
      : crypto_hash.sha256.convert(utf8.encode(id)).toString().substring(0, 12);
  final raw =
      code ??
      switch (error) {
        null => 'ok',
        _AttachmentAudienceChanged() => 'attachment_audience_changed',
        TimeoutException() => 'timeout',
        FileSystemException() => 'filesystem_error',
        ChatMediaTooLargeException() => 'attachment_size_limit',
        StateError(message: '宿主附件授权不可用' || '宿主附件授权暂缓') =>
          'attachment_authorization_unavailable',
        StateError(message: 'Chat 本地待上传附件密文缺失') => 'attachment_cipher_missing',
        _ => chatDiagnosticCode(error),
      };
  final safe = RegExp(r'^[a-z][a-z0-9_]{0,63}$').hasMatch(raw)
      ? raw
      : 'operation_failed';
  debugPrint(
    '[ChatAttachment] side=app stage=$stage ref=$reference code=$safe'
    '${status == null ? '' : ' http=$status'}'
    '${elapsedMicros == null ? '' : ' elapsed_us=$elapsedMicros'}',
  );
  return safe;
}

String _newNonce() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((item) => item.toRadixString(16).padLeft(2, '0')).join();
}

String _ownerPath(String value) => utf8
    .encode(value)
    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
    .join();

String _safePath(String value) {
  return value.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
}

String _contextKey(
  ChatRuntimeAccount account,
  ChatDevice identity,
  ChatBindingFenceToken bindingToken,
) {
  return '${account.userId}|${account.accountId}|'
      '${bindingToken.bindingScope}|${bindingToken.generation}|'
      '${identity.deviceId}';
}

String _pushRegistrationCacheKey(
  ChatRuntimeAccount account,
  ChatDevice identity,
) {
  return '${ChatRuntime._kPushRegistrationPrefix}.'
      '${_safePath(account.userId)}.'
      '${_safePath(account.accountId)}.${_safePath(identity.deviceId)}';
}

/// 唯一公开生命周期入口；直接使用同一运行实例，不另建身份、权限或传输通道。 / The only public lifecycle entrance; use the same running instance directly without building another identity, permission or transmission channel.

// 定义聊天稳定错误及诊断，限制异常携带敏感内容。 / Define chat stability errors and diagnostics, and limit the abnormal carrying of sensitive content.

// 定义聊天稳定错误和统一私信拒绝提示，限制异常携带敏感内容。 / Define chat stability errors and unified private message rejection prompts, and restrict abnormal carrying of sensitive content.

/// 私信拒绝文案由聊天错误映射唯一拥有，页面不另写一份。 / The copywriting of the private message rejection is owned by the chat error mapping, and no separate copy is written on the page.
const dmForbiddenMessage = '对方不接收你的私信';

/// 公民聊天 对App公开的稳定错误分类；产品文案由App应用映射。 / Citizen chat stable error classification of the App; product copywriting is mapped by the App application.
enum ChatErrorCode {
  invalidContent,
  contentTooLarge,
  invalidMessage,
  routeMismatch,
  expired,
  recipientKeyUnavailable,
  encryptionFailed,
  decryptionFailed,
  protocolRejected,
  storageRequired,
  transportFailed,
}

/// 通用 公民聊天 异常不得包含明文、密钥或产品身份信息。 / General citizen chat anomalies shall not contain plaintext, key or product identity information.
final class ChatException implements Exception {
  const ChatException(this.code, this.message);

  final ChatErrorCode code;
  final String message;

  @override
  String toString() => 'ChatException(${code.name}: $message)';
}

/// 连接报告保留现有结构化错误码，动态异常正文不进入日志。
String chatConnectionCode(Object error) => switch (error) {
  SquareApiException(:final errorCode?) => errorCode,
  MlsAuthenticationException(:final code) => code,
  AccountSecurityException(:final code) => code,
  TimeoutException() => 'timeout',
  SocketException() => 'socket_error',
  HandshakeException() => 'tls_handshake_failed',
  _ => chatDiagnosticCode(error),
};

/// 聊天诊断只输出已知固定码；底层动态异常、正文和凭证不进入日志。 / Chat diagnosis only outputs known fixed codes; underlying dynamic anomalies, body and credentials do not enter the log.
String chatDiagnosticCode(Object error) {
  if (error is ChatFilePickerException) return error.code;
  if (error is MlsAttachmentCipherMismatch) return 'attachment_cipher_mismatch';
  if (error is FormatException) {
    final code = switch (error.message) {
      '附件帧截断' => 'attachment_frame_truncated',
      '附件帧长度越界' || '附件块开销越界' => 'attachment_frame_size_invalid',
      '附件存在多余帧' => 'attachment_frame_trailing_data',
      '附件应用块截断' || '附件块头错误' => 'attachment_chunk_header_invalid',
      '附件块身份、顺序或字段不一致' => 'attachment_chunk_header_mismatch',
      '附件明文块大小错误' => 'attachment_chunk_size_mismatch',
      '附件明文摘要错误' => 'attachment_plain_mismatch',
      _ => null,
    };
    if (code != null) return code;
  }
  if (error is StateError) {
    final code = switch (error.message) {
      '同一 user ID 的 Chat 文件操作持续占用，请重试' => 'chat_lease_timeout',
      '拒绝聊天保护域以外或链接目录' => 'chat_storage_path_invalid',
      '宿主附件授权暂缓' || '宿主附件授权不可用' => 'attachment_authorization_unavailable',
      '当前会话尚未通过宿主发送授权' => 'send_authorization_unavailable',
      '附件授权期间账户绑定已变化' => 'attachment_binding_changed',
      '附件大小无效' => 'attachment_size_invalid',
      '附件超出缓存限制' => 'attachment_cache_limit',
      '附件最终缓存损坏，不能重新推进接收链' => 'attachment_cache_mismatch',
      '附件接收链已终结，不能重新入组' => 'attachment_receive_finished',
      '附件Welcome合同不一致' => 'attachment_welcome_mismatch',
      '附件当前MLS名册不一致' => 'attachment_roster_mismatch',
      'MLS已消费附件但原文件缺失' || '附件持久前缀缺失' => 'attachment_prefix_missing',
      'MLS附件持久前缀截断' => 'attachment_prefix_truncated',
      'MLS附件持久前缀损坏' => 'attachment_prefix_mismatch',
      'MLS附件已确认前缀不完整' => 'attachment_voice_prefix_incomplete',
      '附件实际MLS块无效' => 'attachment_chunk_invalid',
      '附件路径越界' ||
      '附件保护根异常' ||
      '附件父项异常' ||
      '附件路径拒绝链接' => 'attachment_path_invalid',
      _ => null,
    };
    if (code != null) return code;
  }
  if (error is MlsException) {
    if (error.code == MlsErrorCode.operationFailed) {
      final code = switch (error.technicalMessage) {
        'MLS附件登记合同无效' => 'attachment_contract_invalid',
        'MLS附件登记发生变化' => 'attachment_contract_changed',
        'MLS附件协议记录已满' => 'attachment_progress_full',
        'MLS附件进度不存在' => 'attachment_progress_missing',
        'MLS附件组已存在但没有归属收据' => 'attachment_receipt_missing',
        _ => null,
      };
      if (code != null) return code;
    }
    return error.diagnosticCode;
  }
  if (error is ChatConnectionException) {
    return error.code;
  }
  if (error is PlatformException &&
      const {'data_storage_unavailable', 'mls_storage_unavailable'}.contains(error.code)) {
    return error.code;
  }
  if (error is CitizenSdkException) {
    return 'sdk_${error.stage.name}_${error.code.name}';
  }
  if (error is SquarePreflightException) {
    return const {
          'resource_limit',
          'session_expired',
          'identity_changed',
          'invalid_resource_cost',
        }.contains(error.code)
        ? error.code
        : 'preflight_failed';
  }
  if (error is SquareApiException) {
    final code = error.errorCode;
    if (const {
      'attachment_membergate_required',
      'attachment_file_limit_unavailable',
      'attachment_authorization_unavailable',
      'storage_unavailable',
      'cid_not_bound',
      'identity_projection_unavailable',
      'identity_local_missing',
      'identity_unregistered',
      'device_not_registered',
      'chat_device_not_registered',
      'invalid_mls_signature',
      'invalid_mls_proof',
      'cid_binding_changed',
      'missing_session',
      'invalid_session',
      'session_expired',
      'chat_server_not_configured',
      'chain_rpc_budget_exceeded',
    }.contains(code)) {
      return code!;
    }
    return switch (error.statusCode) {
      401 => 'service_unauthorized',
      403 => 'service_forbidden',
      429 => 'resource_limit',
      _ => 'service_unavailable',
    };
  }
  if (error is ChatException) {
    return error.code.name;
  }
  return 'operation_failed';
}

String chatUserErrorMessage(
  Object error, {
  String fallback = '聊天暂时无法使用，请稍后重试',
}) {
  if (error is GroupMembershipException) return error.message;
  if (error is ChatConnectionException) {
    final reason = switch (error.code) {
      'group_membership_required' => '创建或扩大多人群需要有效会员',
      'group_member_limit' => '新增后将超过群主档位的成员上限',
      _ => null,
    };
    if (reason != null) return reason;
  }
  if (error is ChatConnectionException && error.code == 'dm_forbidden') {
    return dmForbiddenMessage;
  }
  if (error is SquarePreflightException) {
    return error.message;
  }
  if (error is SquareApiException) {
    return switch (error.errorCode) {
      'cid_not_bound' => '公民身份同步失败，请重试',
      'identity_unregistered' => '当前默认账户尚未注册CID，无法使用聊天',
      'device_not_registered' ||
      'chat_device_not_registered' ||
      'invalid_mls_signature' ||
      'invalid_mls_proof' => '聊天设备身份尚未就绪，请重试',
      'cid_binding_changed' => '当前登录用户已切换，请重新进入聊天',
      'missing_session' ||
      'invalid_session' ||
      'session_expired' => '聊天会话已失效，请重试',
      'attachment_membergate_required' => '发送附件需要会员',
      'chat_server_not_configured' => '聊天服务尚未配置',
      _ =>
        error.statusCode == null || error.statusCode! >= 500
            ? '聊天服务暂时无法连接，请稍后重试'
            : fallback,
    };
  }
  return chatErrorMessage(error, fallback: fallback);
}


bool _attachmentRosterMatches(ChatContent content, Iterable<String> members) {
  final reference = content.groupSidecar;
  return reference != null ? chatAttachmentRosterDigest(members) == reference.rosterSha256 :
      jsonEncode(members.toList()..sort()) == jsonEncode(content.attachmentMemberIdentities);
}
