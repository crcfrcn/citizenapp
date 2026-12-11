import 'dart:async';
import 'dart:convert';

import 'package:citizen_chat/chat.dart' show ChatGroup, GroupMember, GroupMemberRole;
import 'package:citizen_chat/message.dart';
import 'package:citizen_chat/runtime.dart';
import 'package:citizen_chat/frame.dart';
import 'package:citizen_storage/chat.dart';
import 'package:citizen_user/user.dart' show IdentityBinding;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:isar_community/isar.dart';

// 读写聊天自有数据库，保留身份隔离、队列及保护围栏。 / Read and write chat own database, retain identity isolation, queue and protection fence.

/// iOS 实机诊断只输出受控阶段、错误类别和设备本地行号。
void logChatPreviewFailure(
  String source,
  String phase,
  Object error,
  StackTrace stack, {
  int? row,
}) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final message = switch (error) {
    StateError() => error.message,
    FormatException() => error.message,
    UnsupportedError() => error.message,
    _ => null,
  };
  const details = {
    '本机身份不可用',
    '聊天公开绑定不完整',
    'Chat 写入门闩尚未显式激活',
    'Chat binding 与持久写入门闩不一致',
    'Chat 持久绑定门闩结构损坏',
    'Chat 持久绑定门闩缺失',
    'Chat 绑定 token 已过期',
    'Chat 公开绑定尚未激活',
    'Chat 公开绑定已变化',
    '群会话缺少群记录',
    'Cannot modify an unmodifiable list',
    '禁止在 ChatIsar 操作回调内再次进入 ChatIsar；请先返回快照，再执行后续工作。',
  };
  final platformCode =
      error is PlatformException &&
          RegExp(r'^[a-zA-Z][a-zA-Z0-9_.:-]{0,39}$').hasMatch(error.code)
      ? error.code
      : null;
  final storageFailure =
      error is PlatformException && platformCode == 'data_storage_unavailable'
      ? _chatPreviewStorageFailure(error.details)
      : '';
  final location = RegExp(
    r'package:[a-zA-Z0-9_./-]+\.dart:\d+:\d+',
  ).firstMatch(stack.toString())?.group(0);
  debugPrintSynchronously(
    '[ChatPreview] source=$source phase=$phase type=${error.runtimeType} '
    'code=${platformCode ?? chatDiagnosticCode(error)} '
    'row=${row ?? "-"} at=${location ?? "-"}'
    '${details.contains(message) ? " detail=$message" : ""}$storageFailure',
  );
}

String _chatPreviewStorageFailure(Object? details) {
  if (details is! Map) return '';
  final stage = details['stage'];
  final domain = details['domain'];
  final code = details['code'];
  const stages = {
    'support_directory',
    'data_directory_create',
    'data_directory_protect',
  };
  const domains = {
    'NSCocoaErrorDomain',
    'NSPOSIXErrorDomain',
    'NSOSStatusErrorDomain',
    'other',
  };
  if (!stages.contains(stage) || !domains.contains(domain) || code is! int) {
    return '';
  }
  return ' native_stage=$stage native_domain=$domain native_code=$code';
}

// 按绑定门闩管理本机聊天、设备路由、消息和队列持久化。 / Manage local chat, device routing, message and queue persistence by binding latch.

/// App公开身份绑定；不包含密钥，不触发钱包访问。 / App public identity binding; does not contain the key and does not trigger wallet access.
class ChatBinding {
  factory ChatBinding.fromIdentity(IdentityBinding binding) => ChatBinding(
    bindingScope: binding.genesisHash,
    userId: binding.cidNumber,
    bindingRevision: binding.bindRev,
    accountId: binding.accountId,
  );
  const ChatBinding({
    required this.bindingScope,
    required this.userId,
    required this.bindingRevision,
    required this.accountId,
  });

  final String bindingScope;
  final String userId;
  final int bindingRevision;
  final String accountId;

  String get id => '$bindingScope|$userId|$bindingRevision|$accountId';

  Map<String, Object> toJson() => <String, Object>{
    'binding_scope': bindingScope,
    'user_id': userId,
    'binding_revision': bindingRevision,
    'account_id': accountId,
  };

  factory ChatBinding.fromJson(String source) {
    final value = jsonDecode(source);
    if (value is! Map<String, dynamic> ||
        value.keys.toSet().difference(const <String>{
          'binding_scope',
          'user_id',
          'binding_revision',
          'account_id',
        }).isNotEmpty ||
        value.length != 4 ||
        value['binding_scope'] is! String ||
        value['user_id'] is! String ||
        value['binding_revision'] is! int ||
        value['account_id'] is! String) {
      throw const FormatException('聊天公开绑定格式无效');
    }
    final binding = ChatBinding(
      bindingScope: value['binding_scope'] as String,
      userId: value['user_id'] as String,
      bindingRevision: value['binding_revision'] as int,
      accountId: value['account_id'] as String,
    );
    binding.validate();
    return binding;
  }

  void validate() {
    if (bindingScope.trim().isEmpty ||
        userId.trim().isEmpty ||
        bindingRevision < 0 ||
        accountId.trim().isEmpty) {
      throw StateError('聊天公开绑定不完整');
    }
  }
}

/// Chat 路由缓存记录。 / Chat routing cache record.
class ChatRouteRecord {
  const ChatRouteRecord({
    required this.peerUserId,
    required this.routeDisplayName,
    required this.deviceId,
    required this.safetyNumber,
    this.nearbyPeerHint,
    this.note,
    this.createdAtMillis,
    this.updatedAtMillis,
  });

  final String peerUserId;
  final String routeDisplayName;
  final String deviceId;
  final String safetyNumber;
  final String? nearbyPeerHint;
  final String? note;
  final int? createdAtMillis;
  final int? updatedAtMillis;
}

/// 单次 Chat 运行上下文持有的不可变持久门闩快照。 / The unchangeable persistent lat snapshot held by the single Chat run context.
///
/// token 不含秘密；它只把 user ID、finalized binding 与单调 generation 绑定在一起。 / Token does not contain secrets; it only binds user ID, finalized binding and monotonous generation.
/// 所有写事务必须精确复核，禁止旧 isolate 在换绑、隔离或清除后晚写。 / All writing transactions must be accurately reviewed, and old isolates are prohibited from writing late after changing the binding, isolation or clearing.
@immutable
class ChatBindingFenceToken {
  const ChatBindingFenceToken({
    required this.ownerUserId,
    required this.bindingRevision,
    required this.accountId,
    required this.bindingScope,
    required this.generation,
  });

  final String ownerUserId;
  final int bindingRevision;
  final String accountId;
  final String bindingScope;
  final int generation;
}

/// 同一 isolate 内保留调用顺序；跨 isolate 的最终授权由持久 fence CAS 负责。 / Keep the call order within the same isolate; the final authorization across isolate is the responsibility of persistent fence CAS.
class _ChatBindingMutationGate {
  final Map<String, Future<void>> _tails = <String, Future<void>>{};

  Future<T> run<T>(String userId, Future<T> Function() action) {
    final previous = _tails[userId] ?? Future<void>.value();
    final completer = Completer<T>();
    final tail = completer.future.then<void>((_) {}, onError: (_) {});
    _tails[userId] = tail;

    unawaited(() async {
      try {
        try {
          await previous;
        } catch (_) {
          // 前一个操作失败不能毒化同一 user ID 的后续队列。 / The previous operation failure cannot poison the subsequent queue of the same user ID.
        }
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        if (identical(_tails[userId], tail)) {
          final _ = _tails.remove(userId);
        }
      }
    }());

    return completer.future;
  }
}

/// App用户 Chat 的 Isar 持久化仓库。 / Isar persistence repository of App user Chat.
///
/// 本仓库只保存手机本地状态。聊天服务模块瞬时转发和近场 transport 只拿到完整 / This repository only saves the local status of the mobile phone. Chat service module instant forwarding and near-field transport only get complete
/// Protobuf message bytes，不会接触 [plaintext]。 / Protobuf message bytes, will not touch [plaintext].
class ChatStore implements ChatFlowStore<ChatBindingFenceToken> {
  ChatStore({ChatIsar? chatIsar})
    : this._(
        chatIsar: chatIsar ?? ChatIsar.instance,
        bindingMutationGate: _processBindingMutationGate,
      );

  ChatStore._({
    required ChatIsar chatIsar,
    required _ChatBindingMutationGate bindingMutationGate,
  }) : _chatIsar = chatIsar,
       _bindingMutationGate = bindingMutationGate;

  /// 在同一 Flutter 测试 isolate 内模拟另一 isolate 的独立静态 gate。 / Simulate the independent static gate of another isolate in the same Flutter test isolate.
  /// 两个 Store 仍共享 ChatIsar，底层事务顺序与生产环境保持一致。 / The two Stores still share ChatIsar, and the underlying transaction order is consistent with the production environment.
  @visibleForTesting
  factory ChatStore.withIndependentBindingGateForTest({ChatIsar? chatIsar}) {
    return ChatStore._(
      chatIsar: chatIsar ?? ChatIsar.instance,
      bindingMutationGate: _ChatBindingMutationGate(),
    );
  }

  final ChatIsar _chatIsar;

  /// 本地数据仅由 App 系统文件保护边界保护，不派生应用数据密钥。 / Local data is only protected by the App system file protection boundary, and the application data key is not derived.
  final _ChatBindingMutationGate _bindingMutationGate;

  /// 同一 user ID 的本地写入与公开绑定变更必须按调用先后串行。 / The local write and public binding changes of the same user ID must be serialized in the order of the call.
  ///
  /// 消息载荷先在事务外校验；在最终事务内再复核持久代次，拒绝旧绑定晚写。 / The message load is checked outside the transaction first; the persistent generation is reviewed in the final transaction, and the old binding is rejected.
  /// 这里只串行 Chat 域内同一 user ID 的绑定 / Only the binding of the same user ID in the Chat domain is serial.
  /// 变更，不接入 App用户库，也不阻塞其它 user ID。 / Change, do not access the App user library, and do not block other user IDs.
  static final _ChatBindingMutationGate _processBindingMutationGate =
      _ChatBindingMutationGate();

  static const String _fenceActive = 'active';
  static const String _fenceCleared = 'cleared';
  static const int _maxFenceGeneration = 0x7fffffffffffffff;
  static final RegExp _bindingScopePattern = RegExp(r'^0x[0-9a-f]{64}$');

  Future<T> _serializeBindingMutation<T>(
    String userId,
    Future<T> Function() action,
  ) => _bindingMutationGate.run(userId, action);

  /// 首次激活一个 user ID 的 Chat 写入门闩。 / Activate a user ID for the first time to write a chat.
  ///
  /// 普通读写绝不隐式创建 fence；只有 finalized binding 收敛入口可以显式调用。 / Ordinary reading and writing never implicitly create fence; only the finalized binding convergence entrance can be explicitly called.
  /// 已存在的 cleared/其它 binding 也不得由本入口悄悄恢复。 / Existing cleared/other bindings shall not be quietly restored by this entrance.
  Future<ChatBindingFenceToken> activateBindingFence(
    ChatBinding binding,
  ) async {
    binding.validate();
    return _serializeBindingMutation(binding.userId, () {
      return _chatIsar.writeTxn((isar) async {
        final existing = await isar.chatBindingFenceEntitys.getByOwnerUserId(
          binding.userId,
        );
        if (existing == null) {
          final row = ChatBindingFenceEntity()
            ..ownerUserId = binding.userId
            ..bindingRevision = binding.bindingRevision
            ..accountId = binding.accountId
            ..bindingScope = binding.bindingScope
            ..generation = 1
            ..fenceState = _fenceActive;
          await isar.chatBindingFenceEntitys.putByOwnerUserId(row);
          return _tokenFromFence(row, binding);
        }
        _validateFence(existing);
        if (!_isActiveCurrentFence(existing, binding)) {
          throw StateError('Chat 写入门闩已经绑定到其它状态，禁止重复激活');
        }
        return _tokenFromFence(existing, binding);
      });
    });
  }

  /// 收敛链上 finalized 公开绑定；同 CID 历史保留，旧代次队列在同一事务清除。 / Reconcile the finalized on-chain public binding; retain history for the same CID and clear queues for old generations within the same transaction.
  Future<ChatBindingFenceToken> convergeFinalizedBinding(
    ChatBinding current,
  ) async {
    current.validate();
    return _serializeBindingMutation(current.userId, () {
      return _chatIsar.writeTxn((isar) async {
        final row = await isar.chatBindingFenceEntitys.getByOwnerUserId(
          current.userId,
        );
        if (row == null) {
          final created = ChatBindingFenceEntity()
            ..ownerUserId = current.userId
            ..bindingRevision = current.bindingRevision
            ..accountId = current.accountId
            ..bindingScope = current.bindingScope
            ..generation = 1
            ..fenceState = _fenceActive;
          await isar.chatBindingFenceEntitys.putByOwnerUserId(created);
          return _tokenFromFence(created, current);
        }
        _validateFence(row);
        if (_isActiveCurrentFence(row, current)) {
          return _tokenFromFence(row, current);
        }
        if (row.bindingScope != null && row.bindingScope != current.bindingScope) {
          throw StateError('聊天存储属于其他登记链');
        }
        // 零值仅是现有存储对服务端恢复身份的兼容表示。代次在这次收口时推进，
        // 旧 token 和旧队列不可复用，历史会话仍归原登记链。
        if (row.fenceState == _fenceActive &&
            current.bindingRevision > 0 &&
            row.bindingRevision! >= current.bindingRevision) {
          throw StateError('链上绑定回执已过时');
        }
        await _clearTransientChatStateInTxn(
          isar,
          current.userId,
          keepGroups: true,
        );
        final conversations = await isar.chatConversationEntitys
            .filter()
            .ownerUserIdEqualTo(current.userId)
            .findAll();
        for (final item in conversations) {
          item
            ..bindingRevision = current.bindingRevision
            ..accountId = current.accountId;
          await isar.chatConversationEntitys.put(item);
        }
        final messages = await isar.chatMessageEntitys
            .filter()
            .ownerUserIdEqualTo(current.userId)
            .findAll();
        for (final item in messages) {
          item
            ..bindingRevision = current.bindingRevision
            ..accountId = current.accountId;
          await isar.chatMessageEntitys.put(item);
        }
        row
          ..bindingRevision = current.bindingRevision
          ..accountId = current.accountId
          ..bindingScope = current.bindingScope
          ..generation = _nextFenceGeneration(row.generation)
          ..fenceState = _fenceActive;
        await isar.chatBindingFenceEntitys.put(row);
        return _tokenFromFence(row, current);
      });
    });
  }

  /// 捕获不可变公开绑定与持久 generation，防止旧上下文晚写。 / Capture immutable public binding and persistent generation to prevent late writing in the old context.
  Future<ChatBindingFenceToken> captureBindingFenceToken(
    ChatBinding binding,
  ) async {
    binding.validate();
    return _chatIsar.read((isar) async {
      final row = await isar.chatBindingFenceEntitys.getByOwnerUserId(
        binding.userId,
      );
      if (row == null) {
        throw StateError('Chat 写入门闩尚未显式激活');
      }
      _validateFence(row);
      if (!_isActiveCurrentFence(row, binding)) {
        throw StateError('Chat binding 与持久写入门闩不一致');
      }
      return _tokenFromFence(row, binding);
    });
  }

  /// 文件与 OpenMLS 边界在进入/退出跨 isolate 临界区时复核同一持久 token。 / The file and the OpenMLS boundary review the same persistent token when entering/exiting the cross-isolate critical area.
  Future<void> validateBindingFenceToken(ChatBindingFenceToken bindingToken) {
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
    });
  }

  static ChatBindingFenceToken _tokenFromFence(
    ChatBindingFenceEntity row,
    ChatBinding binding,
  ) => ChatBindingFenceToken(
    ownerUserId: binding.userId,
    bindingRevision: binding.bindingRevision,
    accountId: binding.accountId,
    bindingScope: binding.bindingScope,
    generation: row.generation,
  );

  static int _nextFenceGeneration(int generation) {
    if (generation <= 0 || generation >= _maxFenceGeneration) {
      throw StateError('Chat 写入门闩 generation 已损坏或耗尽');
    }
    return generation + 1;
  }

  static bool _isCurrentFenceBinding(
    ChatBindingFenceEntity row,
    ChatBinding binding,
  ) =>
      row.ownerUserId == binding.userId &&
      row.bindingRevision == binding.bindingRevision &&
      row.accountId == binding.accountId &&
      row.bindingScope == binding.bindingScope;

  static bool _isActiveCurrentFence(
    ChatBindingFenceEntity row,
    ChatBinding binding,
  ) => row.fenceState == _fenceActive && _isCurrentFenceBinding(row, binding);

  static void _validateFence(ChatBindingFenceEntity row) {
    final present = <Object?>[
      row.bindingRevision,
      row.accountId,
      row.bindingScope,
    ].where((value) => value != null).length;
    if (row.ownerUserId.isEmpty ||
        row.generation <= 0 ||
        row.generation > _maxFenceGeneration ||
        (present != 0 && present != 3) ||
        (row.fenceState != _fenceActive && row.fenceState != _fenceCleared) ||
        (row.fenceState == _fenceActive && present != 3) ||
        (present == 3 &&
            (row.bindingRevision! < 0 ||
                row.accountId!.isEmpty ||
                !_bindingScopePattern.hasMatch(row.bindingScope!)))) {
      throw const FormatException('Chat 持久绑定门闩结构损坏');
    }
  }

  static Future<ChatBindingFenceEntity> _requireBindingTokenInTxn(
    Isar isar,
    ChatBindingFenceToken token,
  ) async {
    final row = await isar.chatBindingFenceEntitys.getByOwnerUserId(
      token.ownerUserId,
    );
    if (row == null) {
      throw StateError('Chat 持久绑定门闩缺失');
    }
    _validateFence(row);
    if (row.fenceState != _fenceActive ||
        row.generation != token.generation ||
        row.bindingRevision != token.bindingRevision ||
        row.accountId != token.accountId ||
        row.bindingScope != token.bindingScope) {
      throw StateError('Chat 绑定 token 已过期');
    }
    return row;
  }

  Future<ChatBinding> _resolveBinding({
    required String ownerUserId,
    required String currentAccountId,
    String? expectedBindingScope,
  }) => _chatIsar.read((isar) async {
    final row = await isar.chatBindingFenceEntitys.getByOwnerUserId(
      ownerUserId,
    );
    if (row == null) {
      throw StateError('Chat 公开绑定尚未激活');
    }
    _validateFence(row);
    if (row.fenceState != _fenceActive ||
        row.accountId != currentAccountId ||
        (expectedBindingScope != null &&
            row.bindingScope != expectedBindingScope)) {
      throw StateError('Chat 公开绑定已变化');
    }
    return ChatBinding(
      bindingScope: row.bindingScope!,
      userId: ownerUserId,
      bindingRevision: row.bindingRevision!,
      accountId: row.accountId!,
    );
  });

  static void _requireWriterContext({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    String? currentAccountId,
  }) {
    if (bindingToken.ownerUserId != ownerUserId ||
        (currentAccountId != null &&
            bindingToken.accountId != currentAccountId)) {
      throw StateError('Chat 写入参数与 binding token 不一致');
    }
  }

  static void _requireResolvedBinding({
    required ChatBindingFenceToken bindingToken,
    required ChatBinding binding,
  }) {
    if (bindingToken.bindingRevision != binding.bindingRevision ||
        bindingToken.accountId != binding.accountId ||
        bindingToken.bindingScope != binding.bindingScope) {
      throw StateError('Chat 公开 binding 与持久 token 不一致');
    }
  }

  /// 同步解码一次正文，摘要与去重 bigram 共用同一结果；绑定仍由写入边界核验。 / Synchronously decode the text once, and the summary and the de-weighted bigram share the same result; the binding is still verified by the write boundary.
  _StoredMessageContent _prepareMessage(String? plaintext) {
    final summary = _messageSummary(plaintext);
    return _StoredMessageContent(
      payload: plaintext,
      summary: summary,
      tokens: _searchTokens(summary),
    );
  }

  /// 只观察当前账户的会话表提交；首次通知封闭订阅建立前的空隙。
  Stream<void> watchConversationChanges({
    required String ownerUserId,
    required String currentAccountId,
  }) async* {
    final query = await _chatIsar.read((isar) async {
      return isar.chatConversationEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .accountIdEqualTo(currentAccountId.trim().toLowerCase())
          .build();
    });
    yield* query.watchLazy(fireImmediately: true);
  }

  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) async {
    var phase = 'query_rows';
    int? rowId;
    try {
      // 空会话库是新用户的正常状态。先只读 ChatIsar；本 user ID 没有任何行时 / An empty conversation database is normal for a new user. Read ChatIsar only at first; if there are no rows for this user ID,
      // 直接返回，不启动任何钱包或网络操作。 / Return directly without starting any wallet or network operation.
      final candidates = await _chatIsar.read((isar) async {
        final rows = await isar.chatConversationEntitys
            .filter()
            .idGreaterThan(0, include: true)
            .findAll();
        return rows
            .where((row) => row.ownerUserId == ownerUserId)
            .toList(growable: false);
      });
      if (candidates.isEmpty) {
        return const <ChatConversationPreview>[];
      }
      phase = 'resolve_binding';
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
      );
      phase = 'capture_fence';
      final readToken = await captureBindingFenceToken(binding);
      phase = 'filter_rows';
      final rows = candidates
          .where(
            (row) =>
                row.bindingRevision == binding.bindingRevision &&
                row.accountId == binding.accountId,
          )
          .toList(growable: false);
      if (rows.isEmpty) {
        return const <ChatConversationPreview>[];
      }
      phase = 'sort_rows';
      rows.sort((a, b) {
        if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
        return b.updatedAtMillis.compareTo(a.updatedAtMillis);
      });

      final out = <ChatConversationPreview>[];
      for (final row in rows) {
        rowId = row.id;
        phase = 'read_title';
        final title = await _chatIsar.read((isar) async {
          if (row.conversationKind != 'group') {
            return row.title;
          }
          final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
            ownerUserId,
            row.conversationId,
          );
          if (group == null) {
            throw StateError('群会话缺少群记录');
          }
          return group.groupName;
        });
        phase = 'map_summary';
        out.add(
          _conversationPreviewFromEntity(row, row.lastMessageSummary, title),
        );
      }
      rowId = null;
      phase = 'validate_fence';
      await validateBindingFenceToken(readToken);
      return List<ChatConversationPreview>.unmodifiable(out);
    } on Object catch (error, stack) {
      logChatPreviewFailure('store', phase, error, stack, row: rowId);
      rethrow;
    }
  }

  /// 置顶仅修改当前绑定围栏内的本机会话，不改变消息时间和未读数。 / Pinned only modifies the current opportunity in the current binding fence, and does not change the message time and unread number.
  Future<void> setConversationPinned({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
    required bool isPinned,
  }) async {
    final binding = await _resolveBinding(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    final token = await captureBindingFenceToken(binding);
    _requireWriterContext(bindingToken: token, ownerUserId: ownerUserId);
    await _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, token);
      final row = await isar.chatConversationEntitys
          .getByOwnerUserIdConversationId(ownerUserId, conversationId);
      if (row == null) return;
      if (row.accountId != token.accountId ||
          row.bindingRevision != token.bindingRevision) {
        throw StateError('Chat 会话绑定已变化');
      }
      row.isPinned = isPinned;
      await isar.chatConversationEntitys.putByOwnerUserIdConversationId(row);
    });
  }

  Future<List<ChatRouteRecord>> readRouteRecords(String ownerUserId) {
    return _chatIsar.read((isar) async {
      final rows = await isar.chatRouteCacheEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      final owned =
          rows
              .where((row) => row.ownerUserId == ownerUserId)
              .toList(growable: false)
            ..sort((a, b) => a.routeDisplayName.compareTo(b.routeDisplayName));
      return owned.map(_routeFromEntity).toList(growable: false);
    });
  }

  Future<ChatRouteRecord?> getRouteRecord(
    String ownerUserId,
    String peerUserId,
  ) {
    return _chatIsar.read((isar) async {
      final row = await isar.chatRouteCacheEntitys.getByOwnerUserIdPeerUserId(
        ownerUserId,
        peerUserId,
      );
      return row == null ? null : _routeFromEntity(row);
    });
  }

  Future<void> upsertRouteRecord(
    String ownerUserId,
    ChatRouteRecord route, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final now = DateTime.now().millisecondsSinceEpoch;
      final existing = await isar.chatRouteCacheEntitys
          .getByOwnerUserIdPeerUserId(ownerUserId, route.peerUserId);
      final entity = existing ?? ChatRouteCacheEntity();
      entity
        ..ownerUserId = ownerUserId
        ..peerUserId = route.peerUserId
        ..routeDisplayName = route.routeDisplayName
        ..deviceId = route.deviceId
        ..safetyNumber = route.safetyNumber
        ..nearbyPeerHint = route.nearbyPeerHint
        ..note = route.note
        ..createdAtMillis =
            existing?.createdAtMillis ?? route.createdAtMillis ?? now
        ..updatedAtMillis = route.updatedAtMillis ?? now;
      await isar.chatRouteCacheEntitys.putByOwnerUserIdPeerUserId(entity);
    });
  }

  /// 下载完成后只将仍归属本机消息的附件收入可打开的缓存。
  Future<bool> hasIncomingAttachment({
    required ChatBindingFenceToken bindingToken,
    required String conversationId,
    required String attachmentId,
    required ChatMessageKind messageKind,
    String? messageId,
  }) {
    return _chatIsar.read((isar) async {
      final messages = isar.chatMessageEntitys;
      final candidates = messageId == null
          ? await messages
                .where()
                .conversationIdEqualTo(conversationId)
                .filter()
                .ownerUserIdEqualTo(bindingToken.ownerUserId)
                .messageKindEqualTo(messageKind.name)
                .directionEqualTo('incoming')
                .findAll()
          : [
              ?await messages.getByOwnerUserIdMessageId(
                bindingToken.ownerUserId,
                messageId,
              ),
            ];
      for (final row in candidates) {
        if (row.conversationId != conversationId ||
            row.bindingRevision != bindingToken.bindingRevision ||
            row.accountId != bindingToken.accountId ||
            row.direction != 'incoming' ||
            row.messageKind != messageKind.name) {
          continue;
        }
        final payload = row.payloadJson;
        if (payload != null) {
          try {
            final content = ChatPayloadCodec.decode(payload);
            if (content.kind == messageKind &&
                content.attachmentId == attachmentId) {
              return true;
            }
          } on FormatException {
            // 损坏载荷不能授权写入附件缓存。
          }
        }
      }
      return false;
    });
  }

  Future<List<ChatStoredMessage>> readMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
  }) async {
    // 先用现有 conversationId 索引复制当前会话记录快照；禁止每次打开会话都扫描 / Copy the snapshot of the current session record with the existing conversationId index first; prohibit scanning every time the session is opened.
    // 整张消息表。空会话在这里直接结束，也不触发钱包或网络操作。 / The whole message sheet. The empty session ends directly here and does not trigger the wallet or network operation.
    final conversationRows = await _chatIsar.read((isar) async {
      final rows = await isar.chatMessageEntitys
          .where()
          .conversationIdEqualTo(conversationId)
          .findAll();
      return rows
          .where((row) => row.ownerUserId == ownerUserId)
          .toList(growable: false);
    });
    if (conversationRows.isEmpty) {
      return const <ChatStoredMessage>[];
    }

    final binding = await _resolveBinding(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    final readToken = await captureBindingFenceToken(binding);
    final rows =
        conversationRows
            .where(
              (row) =>
                  row.bindingRevision == binding.bindingRevision &&
                  row.accountId == binding.accountId,
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
    if (rows.isEmpty) {
      return const <ChatStoredMessage>[];
    }

    final out = <ChatStoredMessage>[];
    for (final row in rows) {
      out.add(_messageFromEntity(row, row.payloadJson));
    }
    await validateBindingFenceToken(readToken);
    return List<ChatStoredMessage>.unmodifiable(out);
  }

  /// 展示读取逐行校验本地载荷，损坏行只隔离显示并计数，不伪造正文或删除记录。 / Display and read line-by-line verification of local load, damaged lines are only isolated and counted, and do not forge the text or delete records.
  Future<ChatMessageDisplayBatch> readMessagesForDisplay({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
  }) async {
    // 展示读取只复制一次当前会话快照，再逐条校验。单条载荷或 / Display and read only copy the snapshot of the current session once, and then check it one by one. Single load or
    // 载荷异常不得触发第二次整批查询，也不得阻断同会话其余有效历史消息。 / The load anomaly shall not trigger the second batch of queries, nor shall it block the remaining valid historical messages of the same session.
    final conversationRows = await _chatIsar.read((isar) async {
      final rows = await isar.chatMessageEntitys
          .where()
          .conversationIdEqualTo(conversationId)
          .findAll();
      return rows
          .where((row) => row.ownerUserId == ownerUserId)
          .toList(growable: false);
    });
    if (conversationRows.isEmpty) {
      return const ChatMessageDisplayBatch(
        messages: <ChatStoredMessage>[],
        integrityFailureCount: 0,
      );
    }

    final binding = await _resolveBinding(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    final readToken = await captureBindingFenceToken(binding);
    final rows =
        conversationRows
            .where(
              (row) =>
                  row.bindingRevision == binding.bindingRevision &&
                  row.accountId == binding.accountId,
            )
            .toList(growable: false)
          ..sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
    if (rows.isEmpty) {
      return const ChatMessageDisplayBatch(
        messages: <ChatStoredMessage>[],
        integrityFailureCount: 0,
      );
    }

    final storedMessages = <ChatStoredMessage>[];
    var integrityFailureCount = 0;
    for (final row in rows) {
      try {
        storedMessages.add(_messageFromEntity(row, row.payloadJson));
      } on FormatException catch (error) {
        // UTF-8、消息类型与投递状态都属于本机记录完整性边界；只隔离该行， / UTF-8, message type and delivery status all belong to the integrity boundary of the local record; only this line is isolated,
        // 禁止把未知枚举或畸形正文降级成普通文本。 / It is forbidden to downgrade unknown enumeration or deformed text to ordinary text.
        integrityFailureCount += 1;
        debugPrint(
          '[ChatStore] display_row_rejected message_id=${row.messageId} '
          'stage=stored_metadata error=${error.runtimeType}',
        );
      }
    }
    await validateBindingFenceToken(readToken);
    return filterChatMessagesForDisplay(
      storedMessages,
      initialIntegrityFailureCount: integrityFailureCount,
    );
  }

  /// 判断入站应用消息是否已经在当前绑定下落库。实时链路可能因设备确认丢失而 / Determine whether an inbound application message has already been persisted under the current binding. The live connection may, after a lost device acknowledgment,
  /// 重投同一 message；必须在再次推进 MLS ratchet 前用稳定 ID 去重。 / Re-throw the same message; you must use the stable ID to remove the weight before advancing the MLS ratchet again.
  Future<bool> hasIncomingMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String messageId,
    required String senderUserId,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final row = await isar.chatMessageEntitys.getByOwnerUserIdMessageId(
        ownerUserId,
        messageId,
      );
      return row != null &&
          row.bindingRevision == bindingToken.bindingRevision &&
          row.accountId == bindingToken.accountId &&
          row.direction == 'incoming' &&
          row.senderUserId == senderUserId;
    });
  }

  /// 搜索系统保护数据库的 bigram 索引，再复核实际子串顺序。 / Search the bigram index of the system protection database, and then review the actual substring order.
  Future<List<ChatStoredMessage>> searchMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String keyword,
    int limit = 50,
  }) async {
    final needle = keyword.trim().toLowerCase();
    if (needle.isEmpty || ownerUserId.isEmpty || currentAccountId.isEmpty) {
      return const <ChatStoredMessage>[];
    }
    final binding = await _resolveBinding(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    final readToken = await captureBindingFenceToken(binding);

    final tokens = _searchTokens(needle);
    final candidates = await _chatIsar.read((isar) async {
      List<ChatMessageEntity> candidates;
      if (tokens.isEmpty) {
        candidates = await isar.chatMessageEntitys
            .filter()
            .ownerUserIdEqualTo(ownerUserId)
            .findAll();
      } else {
        var query = isar.chatMessageEntitys
            .filter()
            .ownerUserIdEqualTo(ownerUserId)
            .and()
            .searchTokensElementEqualTo(tokens.first);
        for (final token in tokens.skip(1)) {
          query = query.and().searchTokensElementEqualTo(token);
        }
        candidates = await query.findAll();
      }
      candidates.sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
      return candidates
          .where(
            (row) =>
                row.bindingRevision == binding.bindingRevision &&
                row.accountId == binding.accountId,
          )
          .toList(growable: false);
    });

    final hits = <ChatStoredMessage>[];
    for (final row in candidates) {
      if (hits.length >= limit) {
        break;
      }
      final plaintext = row.payloadJson;
      if (!_messageSummary(plaintext).toLowerCase().contains(needle)) {
        continue; // 索引假阳性，复验滤掉 / The index is false positive, and the retest is filtered out.
      }
      hits.add(_messageFromEntity(row, plaintext));
    }
    await validateBindingFenceToken(readToken);
    return List<ChatStoredMessage>.unmodifiable(hits);
  }

  /// 当前页面成功展示到 [readThroughMillis] 后原子清零该会话未读数。 / Atomically reset this conversation's unread count after the current page successfully displays messages through readThroughMillis.
  ///
  /// 如果写事务开始前又有更新消息落库，则保留计数，等待页面展示更新快照后再次清零， / If newer messages are persisted before the write transaction starts, retain the count until the page displays the newer snapshot and then resets it,
  /// 避免把用户尚未看到的消息错误标记为已读。 / Avoid marking messages that users have not seen as read errors.
  Future<bool> markConversationRead({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String conversationId,
    required int readThroughMillis,
  }) {
    if (readThroughMillis < 0) {
      throw ArgumentError.value(readThroughMillis, 'readThroughMillis');
    }
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final conversation = await isar.chatConversationEntitys
          .getByOwnerUserIdConversationId(ownerUserId, conversationId);
      if (conversation == null || conversation.unreadCount == 0) {
        return true;
      }
      if (conversation.updatedAtMillis > readThroughMillis) {
        return false;
      }
      conversation.unreadCount = 0;
      await isar.chatConversationEntitys.putByOwnerUserIdConversationId(
        conversation,
      );
      return true;
    });
  }

  /// 彻底删除本机会话记录。 / Completely delete the call record of this opportunity.
  ///
  /// 聊天服务模块不保存聊天内容；用户删除聊天记录时，本地 Isar 是唯一 / The chat service module does not save the chat content; when the user deletes the chat records, the local Isar is the only one.
  /// 需要清理的聊天历史真源，附件缓存目录由运行态在同一操作中删除。 / The chat history source that needs to be cleaned up, and the attachment cache directory is deleted by the running state in the same operation.
  Future<void> deleteConversation(
    String ownerUserId,
    String conversationId, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      // 会话删除只命中目标 conversationId，并由 Isar 在事务内批量删除；禁止 / Session deletion only hits the target conversationId, and Isar deletes it in batches in the transaction; prohibited
      // 把五张全表复制到 Dart 后逐行过滤，使后台清理时间随全账户历史线性增长。 / Copy the five full tables to Dart and filter them line by line, so that the background cleaning time increases linearly with the history of the whole account.
      await isar.chatMessageEntitys
          .where()
          .conversationIdEqualTo(conversationId)
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .deleteAll();
      await isar.chatConversationEntitys
          .where()
          .ownerUserIdConversationIdEqualTo(ownerUserId, conversationId)
          .deleteAll();
      await isar.chatOutboundQueueEntitys
          .where()
          .conversationIdEqualTo(conversationId)
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .deleteAll();
      await isar.chatPendingInboundEntitys
          .where()
          .conversationIdEqualTo(conversationId)
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .deleteAll();
      await isar.chatOutgoingMediaEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .conversationIdEqualTo(conversationId)
          .deleteAll();
    });
  }

  /// 注销用户：清除该 user ID 在本机的全部 Chat 历史与队列。 / Log out of the user: Clear all the chat history and queues of the user ID on this machine.
  ///
  /// 聊天服务模块端 A 的系统唤醒端点由 Worker purge 删除；本地 Isar 是 A 私信密文与 / The system wake-up endpoint of the chat service module A is deleted by Worker purge; the local Isar is A private message ciptics and
  /// 本地队列的唯一残留处，须一并清空以做到零残留。 / The only residue of the local queue must be emptied together to achieve zero residue.
  Future<void> clearAllForUserId(String userId) {
    return _serializeBindingMutation(userId, () async {
      await _chatIsar.writeTxn((isar) async {
        await _clearAllChatStateInTxn(isar, userId);
        final existing = await isar.chatBindingFenceEntitys.getByOwnerUserId(
          userId,
        );
        if (existing == null) {
          await isar.chatBindingFenceEntitys.putByOwnerUserId(
            ChatBindingFenceEntity()
              ..ownerUserId = userId
              ..bindingRevision = null
              ..accountId = null
              ..bindingScope = null
              ..generation = 1
              ..fenceState = _fenceCleared,
          );
          return;
        }
        _validateFence(existing);
        existing
          ..generation = _nextFenceGeneration(existing.generation)
          ..fenceState = _fenceCleared;
        await isar.chatBindingFenceEntitys.put(existing);
      });
    });
  }

  static Future<void> _clearAllChatStateInTxn(Isar isar, String userId) async {
    final conversations = await isar.chatConversationEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in conversations) {
      await isar.chatConversationEntitys.delete(row.id);
    }
    final messages = await isar.chatMessageEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in messages) {
      await isar.chatMessageEntitys.delete(row.id);
    }
    await _clearTransientChatStateInTxn(isar, userId);
  }

  static Future<void> _clearTransientChatStateInTxn(
    Isar isar,
    String userId, {
    bool keepGroups = false,
  }) async {
    final outbound = await isar.chatOutboundQueueEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in outbound) {
      await isar.chatOutboundQueueEntitys.delete(row.id);
    }
    final pending = await isar.chatPendingInboundEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in pending) {
      await isar.chatPendingInboundEntitys.delete(row.id);
    }
    final outgoingMedia = await isar.chatOutgoingMediaEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in outgoingMedia) {
      await isar.chatOutgoingMediaEntitys.delete(row.id);
    }
    final routes = await isar.chatRouteCacheEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in routes) {
      await isar.chatRouteCacheEntitys.delete(row.id);
    }
    // 同用户换绑保留群资料与名册；显式用户擦除才删除。 / Retain group information and roster with the same user; explicitly erase the user before deleting.
    if (!keepGroups) {
      final groups = await isar.chatGroupEntitys
          .filter()
          .ownerUserIdEqualTo(userId)
          .findAll();
      for (final row in groups) {
        await isar.chatGroupEntitys.delete(row.id);
      }
      final members = await isar.chatGroupMemberEntitys
          .filter()
          .ownerUserIdEqualTo(userId)
          .findAll();
      for (final row in members) {
        await isar.chatGroupMemberEntitys.delete(row.id);
      }
    }
    final commits = await isar.chatGroupPendingCommitEntitys
        .filter()
        .ownerUserIdEqualTo(userId)
        .findAll();
    for (final row in commits) {
      await isar.chatGroupPendingCommitEntitys.delete(row.id);
    }
  }

  /// 先把用户操作保存为本机密文消息，再异步取得接收设备 KeyPackage 并生成 MLS 消息。 / First, save the user operation as this confidential message, and then obtain the receiving device KeyPackage asynchronously and generate the MLS message.
  ///
  /// 本行已经是会话与消息列表的真值，不是 UI 临时气泡。`messageBytesHex` 为空 / This line is already the true value of the session and message list, not the UI temporary bubble. `messageBytesHex` is empty
  /// 明确表示“尚未转换为 MLS Message”；正文保存于系统保护数据库， / It clearly indicates that "it has not been converted to MLS Message"; the body is saved in the system protection database,
  /// 聊天服务模块与系统推送均看不到本行。 / The chat service module and system push can't see this line.
  Future<void> savePendingOutgoingMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required String localMessageId,
    required String conversationId,
    required String recipientUserId,
    required ChatMessageKind messageKind,
    required String payload,
    required int createdAtMillis,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    if (!localMessageId.startsWith('pending:')) {
      throw const FormatException('Chat 本地待发送消息 ID 不合法');
    }
    final content = ChatPayloadCodec.decode(payload);
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      final prepared = _prepareMessage(payload);
      final summary = prepared.summary;
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        final transfer = content.transfer;
        if (transfer != null) {
          // 同时覆盖待加密行和已转换行。只在同一会话以真实链和交易哈希去重。 / Cover pending and converted rows. Deduplicate by chain and transaction hash inside the same conversation.
          final existing = await isar.chatMessageEntitys
              .where()
              .conversationIdEqualTo(conversationId)
              .filter()
              .ownerUserIdEqualTo(ownerUserId)
              .directionEqualTo('outgoing')
              .messageKindEqualTo(ChatMessageKind.transfer.name)
              .findAll();
          if (existing.any((row) {
            final saved = ChatPayloadCodec.decode(row.payloadJson!).transfer;
            return saved?.genesisHash == transfer.genesisHash &&
                saved?.txHash == transfer.txHash;
          })) {
            return;
          }
        }
        await _putConversationInTxn(
          isar: isar,
          ownerUserId: ownerUserId,
          bindingRevision: binding.bindingRevision,
          accountId: binding.accountId,
          conversationId: conversationId,
          peerUserId: recipientUserId,
          title: recipientUserId,
          lastMessageSummary: summary,
          updatedAtMillis: createdAtMillis,
          unreadDelta: 0,
        );
        await isar.chatMessageEntitys.putByOwnerUserIdMessageId(
          ChatMessageEntity()
            ..ownerUserId = ownerUserId
            ..bindingRevision = binding.bindingRevision
            ..accountId = binding.accountId
            ..messageId = localMessageId
            ..conversationId = conversationId
            ..direction = 'outgoing'
            ..senderUserId = ownerUserId
            ..recipientUserId = recipientUserId
            ..messageKind = messageKind.name
            ..deliveryState = ChatMessageDeliveryState.queued.name
            ..payloadJson = prepared.payload
            ..searchTokens = prepared.tokens
            ..messageBytesHex = ''
            ..createdAtMillis = createdAtMillis,
        );
      });
    });
  }

  /// 按创建顺序读取本机待加密消息；失败必须保留原行，禁止跳过前一条推进同会话 / Read the local message to be encrypted in the order of creation; failure must keep the original line, and it is forbidden to skip the previous one to advance the same session.
  /// MLS ratchet。可选过滤只用于当前聊天窗口的定向补发。 / MLS ratchet. The optional filter is only used for the directional reissue of the current chat window.
  Future<List<ChatPendingOutgoingMessage>> readPendingOutgoingMessages({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    String? recipientUserId,
    String? conversationId,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    final rows = await _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final candidates = await isar.chatMessageEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .findAll();
      return candidates
          .where(
            (row) =>
                row.bindingRevision == bindingToken.bindingRevision &&
                row.accountId == bindingToken.accountId &&
                row.direction == 'outgoing' &&
                row.messageId.startsWith('pending:') &&
                row.deliveryState != ChatMessageDeliveryState.failed.name &&
                row.messageBytesHex.isEmpty &&
                (recipientUserId == null ||
                    row.recipientUserId == recipientUserId) &&
                (conversationId == null ||
                    row.conversationId == conversationId),
          )
          .toList(growable: false)
        ..sort(
          (left, right) =>
              left.createdAtMillis.compareTo(right.createdAtMillis),
        );
    });
    if (rows.isEmpty) {
      return const <ChatPendingOutgoingMessage>[];
    }
    final binding = await _resolveBinding(
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
      expectedBindingScope: bindingToken.bindingScope,
    );
    _requireResolvedBinding(bindingToken: bindingToken, binding: binding);

    final pending = <ChatPendingOutgoingMessage>[];
    for (final row in rows) {
      final payload = row.payloadJson;
      if (payload == null || payload.isEmpty) {
        throw StateError('Chat 本地待发送消息正文缺失');
      }
      ChatPayloadCodec.decode(payload);
      pending.add(
        ChatPendingOutgoingMessage(
          localMessageId: row.messageId,
          conversationId: row.conversationId,
          recipientUserId: row.recipientUserId,
          messageKind: _messageKindFromName(row.messageKind),
          createdAtMillis: row.createdAtMillis,
          payload: payload,
        ),
      );
    }
    await validateBindingFenceToken(bindingToken);
    return List<ChatPendingOutgoingMessage>.unmodifiable(pending);
  }

  @override
  Future<void> saveOutgoingMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required String recipientUserId,
    required ChatMessageKind messageKind,
    required ChatMessageDeliveryState deliveryState,
    String? plaintext,
    String? pendingLocalMessageId,
    ChatPendingMedia? pendingMedia,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      // 载荷校验在事务外完成，最终写入仍须复核持久绑定代次。 / The load verification is completed outside the transaction, and the final writing still needs to review the persistent binding generation.
      final prepared = _prepareMessage(plaintext);
      final summary = prepared.summary;
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        var messageAtMillis = message.createdAtMillis.toInt();
        if (pendingLocalMessageId != null) {
          if (!pendingLocalMessageId.startsWith('pending:')) {
            throw const FormatException('Chat 待转换消息 ID 不合法');
          }
          final pending = await isar.chatMessageEntitys
              .getByOwnerUserIdMessageId(ownerUserId, pendingLocalMessageId);
          if (pending == null ||
              pending.bindingRevision != binding.bindingRevision ||
              pending.accountId != binding.accountId ||
              pending.direction != 'outgoing' ||
              pending.conversationId != message.conversationId ||
              pending.recipientUserId != recipientUserId ||
              pending.messageKind != messageKind.name ||
              pending.messageBytesHex.isNotEmpty) {
            throw StateError('Chat 待转换消息与正式 Message 上下文不一致');
          }
          messageAtMillis = pending.createdAtMillis;
        }
        await _putConversationInTxn(
          isar: isar,
          ownerUserId: ownerUserId,
          bindingRevision: binding.bindingRevision,
          accountId: binding.accountId,
          conversationId: message.conversationId,
          peerUserId: message.recipientUserId,
          title: message.recipientUserId,
          lastMessageSummary: summary,
          updatedAtMillis: messageAtMillis,
          unreadDelta: 0,
        );
        await isar.chatMessageEntitys.putByOwnerUserIdMessageId(
          _messageEntity(
            ownerUserId: ownerUserId,
            bindingRevision: binding.bindingRevision,
            accountId: binding.accountId,
            message: message,
            messageBytes: messageBytes,
            direction: 'outgoing',
            messageKind: messageKind,
            deliveryState: deliveryState,
            payloadJson: prepared.payload,
            searchTokens: prepared.tokens,
          ),
        );
        await isar.chatOutboundQueueEntitys.putByOwnerUserIdMessageId(
          ChatOutboundQueueEntity()
            ..ownerUserId = ownerUserId
            ..messageId = message.messageId
            ..conversationId = message.conversationId
            ..recipientUserId = recipientUserId
            ..messageBytesHex = _bytesToHex(messageBytes)
            ..updatedAtMillis = DateTime.now().millisecondsSinceEpoch,
        );
        if (pendingMedia != null) {
          final isMediaMessage = switch (messageKind) {
            ChatMessageKind.image ||
            ChatMessageKind.video ||
            ChatMessageKind.file ||
            ChatMessageKind.audio => true,
            ChatMessageKind.text ||
            ChatMessageKind.sticker ||
            ChatMessageKind.transfer => false,
          };
          if (!isMediaMessage ||
              pendingMedia.conversationId != message.conversationId ||
              pendingMedia.recipientUserId != recipientUserId ||
              pendingMedia.attachmentId.isEmpty ||
              pendingMedia.fileName.isEmpty ||
              pendingMedia.contentType.isEmpty ||
              pendingMedia.byteSize <= 0) {
            throw StateError('Chat 待投递媒体与正式 Message 上下文不一致');
          }
          // 媒体控制消息、待发送 Message、附件投递事实与旧 pending 删除必须 / Media control message, message to be sent, attachment delivery fact and old pending deletion must
          // 原子成立。掉电后不能只剩媒体气泡却没有对应附件投递事实。 / is atomic. After a power loss, a media bubble must not remain without its corresponding attachment-delivery record.
          await isar.chatOutgoingMediaEntitys
              .putByOwnerUserIdAttachmentIdRecipientUserId(
                ChatOutgoingMediaEntity()
                  ..ownerUserId = ownerUserId
                  ..attachmentId = pendingMedia.attachmentId
                  ..recipientUserId = recipientUserId
                  ..conversationId = message.conversationId
                  ..fileName = pendingMedia.fileName
                  ..contentType = pendingMedia.contentType
                  ..byteSize = pendingMedia.byteSize
                  ..createdAtMillis = messageAtMillis,
              );
        }
        if (pendingLocalMessageId != null) {
          // 正式应用消息、出站队列和待加密行替换必须处于同一 Isar 事务； / The final application message, outbound queue, and replacement of pending-encryption rows must be committed in the same Isar transaction;
          // 崩溃后只能看到旧待发送行或完整正式 Message，不能出现 UI 消息丢失。 / After the crash, only the old pending line or the complete official Message can be seen, and the UI message cannot be lost.
          await isar.chatMessageEntitys.deleteByOwnerUserIdMessageId(
            ownerUserId,
            pendingLocalMessageId,
          );
        }
      });
    });
  }

  @override
  Future<void> queueOutgoingMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required String recipientUserId,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      await isar.chatOutboundQueueEntitys.putByOwnerUserIdMessageId(
        ChatOutboundQueueEntity()
          ..ownerUserId = ownerUserId
          ..messageId = message.messageId
          ..conversationId = message.conversationId
          ..recipientUserId = recipientUserId
          ..messageBytesHex = _bytesToHex(messageBytes)
          ..updatedAtMillis = DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  /// 本机事务成功返回后，调用方才可确认原生MLS处理结果及服务端接收。 / After the native transaction is successfully returned, the caller can confirm the native MLS processing results and server reception.
  @override
  Future<void> saveIncomingMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      final prepared = _prepareMessage(plaintext);
      final summary = prepared.summary;
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        final existing = await isar.chatMessageEntitys
            .getByOwnerUserIdMessageId(ownerUserId, message.messageId);
        // WSS 与七天邮箱可能送达同一 Message；重复项只由运行态继续 ACK， / WSS and the seven-day mailbox may deliver the same Message; duplicate items can only be continued by the running state ACK,
        // 不能再次推进会话未读数或覆盖最后消息时间。 / The unread number of the session cannot be advanced again or the last message time cannot be overwritten.
        if (existing != null) {
          if (existing.direction == 'incoming') {
            return;
          }
          throw StateError('Chat Message ID 与本机出站记录冲突');
        }
        await _putConversationInTxn(
          isar: isar,
          ownerUserId: ownerUserId,
          bindingRevision: binding.bindingRevision,
          accountId: binding.accountId,
          conversationId: message.conversationId,
          peerUserId: message.senderUserId,
          title: message.senderUserId,
          lastMessageSummary: summary,
          updatedAtMillis: message.createdAtMillis.toInt(),
          unreadDelta: 1,
        );
        await isar.chatMessageEntitys.putByOwnerUserIdMessageId(
          _messageEntity(
            ownerUserId: ownerUserId,
            bindingRevision: binding.bindingRevision,
            accountId: binding.accountId,
            message: message,
            messageBytes: messageBytes,
            direction: 'incoming',
            messageKind: messageKind,
            deliveryState: ChatMessageDeliveryState.receivedByDevice,
            payloadJson: prepared.payload,
            searchTokens: prepared.tokens,
          ),
        );
      });
    });
  }

  @override
  Future<void> markOutgoingDelivery({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String messageId,
    required ChatMessageDeliveryState state,
    String? errorMessage,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final terminalMessageFailure =
          errorMessage == 'dm_forbidden' ||
          errorMessage == 'chat_message_expired' ||
          errorMessage == 'chat_message_invalid' ||
          errorMessage == 'commit_required';
      final effectiveState = terminalMessageFailure
          ? ChatMessageDeliveryState.failed
          : state;
      final queue = await isar.chatOutboundQueueEntitys
          .getByOwnerUserIdMessageId(ownerUserId, messageId);
      if (queue != null) {
        if (effectiveState == ChatMessageDeliveryState.receivedByDevice ||
            effectiveState == ChatMessageDeliveryState.sent ||
            terminalMessageFailure) {
          await isar.chatOutboundQueueEntitys.delete(queue.id);
        }
      }
      final message = await isar.chatMessageEntitys.getByOwnerUserIdMessageId(
        ownerUserId,
        messageId,
      );
      if (message != null) {
        if (message.deliveryState != effectiveState.name) {
          message.deliveryState = effectiveState.name;
          await isar.chatMessageEntitys.putByOwnerUserIdMessageId(message);
        }
      }
    });
  }

  /// 只有服务端确认旧组密文未投递，才原子退回同一逻辑消息。
  Future<bool> retrySupersededMessages({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required List<EncryptedMessage> confirmed,
  }) async {
    if (confirmed.isEmpty) return false;
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    final groups = <(String, String, int, String), List<EncryptedMessage>>{};
    for (final message in confirmed) {
      final key = (
        message.conversationId,
        _bytesToHex(message.groupId),
        message.createdAtMillis.toInt(),
        _bytesToHex(message.onlyDelivery.openmlsCiphertext),
      );
      groups.putIfAbsent(key, () => []).add(message);
    }
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      var retried = false;
      for (final items in groups.values) {
        ChatMessageEntity? logical;
        final rows = <ChatOutboundQueueEntity>[];
        final recipients = <String>{};
        for (final message in items) {
          final queue = await isar.chatOutboundQueueEntitys
              .getByOwnerUserIdMessageId(ownerUserId, message.messageId);
          if (queue == null ||
              queue.messageBytesHex != _bytesToHex(message.writeToBuffer())) {
            break;
          }
          final saved = await isar.chatMessageEntitys.getByOwnerUserIdMessageId(
            ownerUserId,
            message.messageId,
          );
          if (saved != null && saved.messageBytesHex == queue.messageBytesHex) {
            logical = saved;
          }
          rows.add(queue);
          recipients.add(
            '${message.recipientUserId}:${message.recipientDeviceId}',
          );
        }
        if (rows.length != items.length ||
            logical == null ||
            logical.payloadJson == null ||
            logical.direction != 'outgoing' ||
            logical.bindingRevision != bindingToken.bindingRevision ||
            logical.accountId != bindingToken.accountId ||
            logical.messageKind != ChatMessageKind.text.name &&
                logical.messageKind != ChatMessageKind.sticker.name) {
          continue;
        }
        final targets = base64UrlEncode(
          utf8.encode((recipients.toList()..sort()).join(',')),
        );
        logical.messageId = 'pending:recover:$targets:${logical.messageId}';
        logical.messageBytesHex = '';
        logical.deliveryState = ChatMessageDeliveryState.queued.name;
        await isar.chatMessageEntitys.put(logical);
        for (final row in rows) {
          await isar.chatOutboundQueueEntitys.delete(row.id);
        }
        retried = true;
      }
      return retried;
    });
  }

  @override
  Future<void> savePendingInbound({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required EncryptedMessage message,
    required List<int> messageBytes,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      await isar.chatPendingInboundEntitys.putByOwnerUserIdMessageId(
        ChatPendingInboundEntity()
          ..ownerUserId = ownerUserId
          ..messageId = message.messageId
          ..conversationId = message.conversationId
          ..messageBytesHex = _bytesToHex(messageBytes)
          ..createdAtMillis = DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  @override
  Future<List<EncryptedMessage>> readPendingInbound(
    String ownerUserId,
    String conversationId, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final rows = await isar.chatPendingInboundEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .conversationIdEqualTo(conversationId)
          .sortByCreatedAtMillis()
          .findAll();
      return rows
          .map(
            (row) =>
                EncryptedMessage.fromBuffer(_hexToBytes(row.messageBytesHex)),
          )
          .toList(growable: false);
    });
  }

  @override
  Future<void> acknowledgePendingInbound({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required Iterable<String> messageIds,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      for (final id in messageIds) {
        await isar.chatPendingInboundEntitys.deleteByOwnerUserIdMessageId(
          ownerUserId,
          id,
        );
        await isar.chatGroupPendingCommitEntitys.deleteByOwnerUserIdMessageId(
          ownerUserId,
          id,
        );
      }
    });
  }

  Future<int> pendingInboundCount(String ownerUserId) {
    return _chatIsar.read((isar) async {
      final rows = await isar.chatPendingInboundEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      return rows.where((row) => row.ownerUserId == ownerUserId).length;
    });
  }

  Future<int> outboundQueueCount(String ownerUserId) {
    return _chatIsar.read((isar) async {
      final rows = await isar.chatOutboundQueueEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      return rows.where((row) => row.ownerUserId == ownerUserId).length;
    });
  }

  /// 读取发送设备上尚未被 聊天服务模块持久接收的待重试密文。 / Read the retry cipertext that has not been permanently received by the chat service module on the sending device.
  Future<List<ChatQueuedMessage>> readQueuedMessages({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    String? recipientUserId,
    String? conversationId,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      // 页面重试只读取当前 conversationId 索引范围；账户级后台任务没有会话 / Page-level retries read only the indexed range for the current conversationId; account-level background work has no conversation
      // 过滤时才遍历本账户队列，避免打开一个窗口就驱动无关会话的网络副作用。 / Only when filtering can you go through the queue of this account to avoid the network side effects of driving irrelevant sessions by opening a window.
      final rows = conversationId == null
          ? await isar.chatOutboundQueueEntitys
                .filter()
                .idGreaterThan(0, include: true)
                .findAll()
          : await isar.chatOutboundQueueEntitys
                .where()
                .conversationIdEqualTo(conversationId)
                .findAll();
      final owned = rows
          .where((row) => row.ownerUserId == ownerUserId)
          .toList();
      final matched = recipientUserId == null
          ? owned
          : owned
                .where((row) => row.recipientUserId == recipientUserId)
                .toList(growable: false);
      matched.sort((a, b) {
        final byCreatedAt = _queuedMessageCreatedAt(
          a,
        ).compareTo(_queuedMessageCreatedAt(b));
        return byCreatedAt != 0 ? byCreatedAt : a.id.compareTo(b.id);
      });
      return matched
          .map(
            (row) => ChatQueuedMessage(
              messageId: row.messageId,
              recipientUserId: row.recipientUserId,
              messageBytes: _hexToBytes(row.messageBytesHex),
            ),
          )
          .toList(growable: false);
    });
  }

  /// 登记一条逐收件人附件控制投递事实。 / Register a recipient's attachment to control the delivery facts.
  Future<void> recordOutgoingMedia({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String attachmentId,
    required String recipientUserId,
    required String conversationId,
    required String fileName,
    required String contentType,
    required int byteSize,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      await isar.chatOutgoingMediaEntitys
          .putByOwnerUserIdAttachmentIdRecipientUserId(
            ChatOutgoingMediaEntity()
              ..ownerUserId = ownerUserId
              ..attachmentId = attachmentId
              ..recipientUserId = recipientUserId
              ..conversationId = conversationId
              ..fileName = fileName
              ..contentType = contentType
              ..byteSize = byteSize
              ..createdAtMillis = DateTime.now().millisecondsSinceEpoch,
          );
    });
  }

  /// 当前收件人的附件投递完成后删除该 (媒体, 成员) 事实。 / Delete the (media, member) fact after the attachment of the current recipient is delivered.
  Future<void> deleteOutgoingMedia(
    String ownerUserId,
    String attachmentId,
    String recipientUserId, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      await isar.chatOutgoingMediaEntitys
          .deleteByOwnerUserIdAttachmentIdRecipientUserId(
            ownerUserId,
            attachmentId,
            recipientUserId,
          );
    });
  }

  /// 读取待完成的附件控制投递事实，可按收件人过滤。 / Read the pending attachment control delivery facts, which can be filtered by recipient.
  Future<List<ChatPendingMedia>> readPendingOutgoingMedia({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    String? recipientUserId,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final rows = await isar.chatOutgoingMediaEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      final owned = rows
          .where((row) => row.ownerUserId == ownerUserId)
          .toList();
      final matched = recipientUserId == null
          ? owned
          : owned
                .where((row) => row.recipientUserId == recipientUserId)
                .toList(growable: false);
      matched.sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
      return matched
          .map(
            (row) => ChatPendingMedia(
              attachmentId: row.attachmentId,
              recipientUserId: row.recipientUserId,
              conversationId: row.conversationId,
              fileName: row.fileName,
              contentType: row.contentType,
              byteSize: row.byteSize,
            ),
          )
          .toList(growable: false);
    });
  }

  Future<int> outgoingMediaCount(String ownerUserId) {
    return _chatIsar.read((isar) async {
      final rows = await isar.chatOutgoingMediaEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      return rows.where((row) => row.ownerUserId == ownerUserId).length;
    });
  }

  // ==== 私密小群 ==== / ==== Private small group ====

  /// 建群/入群时落群会话壳与唯一群名记录。 / When building a group/entering a group, the group session shell and the unique group name record.
  @override
  Future<void> upsertGroupShell({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required String groupId,
    required String groupName,
    required String creatorUserId,
    required int epoch,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        final now = DateTime.now().millisecondsSinceEpoch;
        final existing = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
          ownerUserId,
          groupId,
        );
        final entity = existing ?? ChatGroupEntity();
        entity
          ..ownerUserId = ownerUserId
          ..groupId = groupId
          ..groupName = groupName
          ..creatorUserId = creatorUserId
          ..epoch = epoch
          ..leftLocally = existing?.leftLocally ?? false;
        await isar.chatGroupEntitys.putByOwnerUserIdGroupId(entity);

        final conversation = await isar.chatConversationEntitys
            .getByOwnerUserIdConversationId(ownerUserId, groupId);
        final shell = conversation ?? ChatConversationEntity();
        shell
          ..ownerUserId = ownerUserId
          ..bindingRevision = binding.bindingRevision
          ..accountId = binding.accountId
          ..conversationId = groupId
          ..peerUserId = creatorUserId
          ..title = null
          ..conversationKind = 'group'
          ..lastMessageSummary = conversation?.lastMessageSummary ?? ''
          ..updatedAtMillis = conversation?.updatedAtMillis ?? now
          ..unreadCount = conversation?.unreadCount ?? 0;
        await isar.chatConversationEntitys.putByOwnerUserIdConversationId(
          shell,
        );
      });
    });
  }

  /// 按 MLS 名册（user ID→角色）覆盖群成员镜像，并更新 epoch；人数只从成员记录取得。 / Overwrite the group member mirror image according to the MLS roster (user ID → role) and update the epoch; the number of people is only obtained from the member record.
  @override
  Future<void> reconcileGroupRoster({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String groupId,
    required Map<String, GroupMemberRole> members,
    required int epoch,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final existing = await isar.chatGroupMemberEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .and()
          .groupIdEqualTo(groupId)
          .findAll();
      for (final row in existing) {
        await isar.chatGroupMemberEntitys.delete(row.id);
      }
      for (final entry in members.entries) {
        await isar.chatGroupMemberEntitys.putByOwnerUserIdGroupIdMemberUserId(
          ChatGroupMemberEntity()
            ..ownerUserId = ownerUserId
            ..groupId = groupId
            ..memberUserId = entry.key
            ..role = entry.value.wireName,
        );
      }
      final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
        ownerUserId,
        groupId,
      );
      if (group != null) {
        group.epoch = epoch;
        await isar.chatGroupEntitys.putByOwnerUserIdGroupId(group);
      }
    });
  }

  @override
  Future<ChatGroup?> readGroup(String ownerUserId, String groupId) {
    return _chatIsar.read((isar) async {
      final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
        ownerUserId,
        groupId,
      );
      if (group == null) {
        return null;
      }
      final members = await isar.chatGroupMemberEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .and()
          .groupIdEqualTo(groupId)
          .findAll();
      return _groupFromEntities(group, members);
    });
  }

  Future<List<ChatGroup>> readGroups(String ownerUserId) {
    return _chatIsar.read((isar) async {
      final groups = await isar.chatGroupEntitys
          .filter()
          .idGreaterThan(0, include: true)
          .findAll();
      final filtered = groups
          .where((row) => row.ownerUserId == ownerUserId)
          .toList(growable: false);
      final result = <ChatGroup>[];
      for (final group in filtered) {
        final members = await isar.chatGroupMemberEntitys
            .filter()
            .ownerUserIdEqualTo(ownerUserId)
            .and()
            .groupIdEqualTo(group.groupId)
            .findAll();
        result.add(_groupFromEntities(group, members));
      }
      return result;
    });
  }

  /// 退群/被移除:本机标记已退,停止参与。 / Withdraw from the group/be removed: The local mark has been withdrawn, stop participating.
  @override
  Future<void> markGroupLeft(
    String ownerUserId,
    String groupId, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
        ownerUserId,
        groupId,
      );
      if (group != null) {
        group.leftLocally = true;
        await isar.chatGroupEntitys.putByOwnerUserIdGroupId(group);
      }
    });
  }

  /// 群名只写群记录；会话展示直接读同一真源。空名忽略。 / The group name only writes the group record; the conversation display directly reads the same true source. Ignore the empty name.
  @override
  Future<void> renameGroup(
    String ownerUserId,
    String groupId,
    String name, {
    required ChatBindingFenceToken bindingToken,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return Future<void>.value();
    }
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
        ownerUserId,
        groupId,
      );
      if (group != null) {
        group.groupName = trimmed;
        await isar.chatGroupEntitys.putByOwnerUserIdGroupId(group);
      }
    });
  }

  /// 缓冲一条乱序群 Commit(键 groupId+messageEpoch)。 / Buffer a disordered group Commit (key groupId+messageEpoch).
  @override
  Future<void> bufferGroupCommit({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String groupId,
    required int messageEpoch,
    required EncryptedMessage message,
    required List<int> messageBytes,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.writeTxn((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      await isar.chatGroupPendingCommitEntitys.putByOwnerUserIdMessageId(
        ChatGroupPendingCommitEntity()
          ..ownerUserId = ownerUserId
          ..messageId = message.messageId
          ..groupId = groupId
          ..messageEpoch = messageEpoch
          ..messageBytesHex = _bytesToHex(messageBytes)
          ..createdAtMillis = DateTime.now().millisecondsSinceEpoch,
      );
    });
  }

  /// 读取指定 epoch 中本轮尚未处理的最早密文。 / Read the earliest ciphertext that has not been processed in this round in the specified epoch.
  @override
  Future<EncryptedMessage?> readGroupPendingCommit(
    String ownerUserId,
    String groupId,
    int messageEpoch, {
    required ChatBindingFenceToken bindingToken,
    required Set<String> processed,
  }) {
    _requireWriterContext(bindingToken: bindingToken, ownerUserId: ownerUserId);
    return _chatIsar.read((isar) async {
      await _requireBindingTokenInTxn(isar, bindingToken);
      final rows = await isar.chatGroupPendingCommitEntitys
          .filter()
          .ownerUserIdEqualTo(ownerUserId)
          .and()
          .groupIdEqualTo(groupId)
          .messageEpochEqualTo(messageEpoch)
          .findAll();
      rows.sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
      for (final row in rows) {
        if (!processed.contains(row.messageId)) {
          return EncryptedMessage.fromBuffer(_hexToBytes(row.messageBytesHex));
        }
      }
      return null;
    });
  }

  /// 群发出:一条逻辑消息 + N 条按收件人的出站队列(投递/重试复用 1:1 路径)。 / Group output: a logical message + N outgoing queues according to the recipient (delivery/retry to reuse the 1:1 path).
  ///
  /// 收件人直接使用冻结设备消息的路由，不另建 user ID 自映射。 / The recipient directly uses the route of the frozen device message without building a separate user ID self-mapping.
  @override
  Future<void> saveOutgoingGroupMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required String groupId,
    required String senderUserId,

    required String logicalMessageId,
    required ChatMessageKind messageKind,
    required String payload,
    required int createdAtMillis,
    required List<EncryptedMessage> messages,
    String? pendingLocalMessageId,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      final prepared = _prepareMessage(payload);
      final summary = prepared.summary;
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        if (pendingLocalMessageId != null) {
          if (!pendingLocalMessageId.startsWith('pending:')) {
            throw StateError('Chat 群待发送消息编号不合法');
          }
          final pending = await isar.chatMessageEntitys
              .getByOwnerUserIdMessageId(ownerUserId, pendingLocalMessageId);
          if (pending == null ||
              pending.bindingRevision != binding.bindingRevision ||
              pending.accountId != binding.accountId ||
              pending.direction != 'outgoing' ||
              pending.conversationId != groupId ||
              pending.recipientUserId != groupId ||
              pending.messageKind != messageKind.name ||
              pending.messageBytesHex.isNotEmpty) {
            throw StateError('Chat 群待发送消息已变化或不存在');
          }
          await isar.chatMessageEntitys.delete(pending.id);
        }
        await _touchGroupConversationInTxn(
          isar: isar,
          ownerUserId: ownerUserId,
          bindingRevision: binding.bindingRevision,
          accountId: binding.accountId,
          groupId: groupId,
          lastMessageSummary: summary,
          updatedAtMillis: createdAtMillis,
          unreadDelta: 0,
        );
        await isar.chatMessageEntitys.putByOwnerUserIdMessageId(
          ChatMessageEntity()
            ..ownerUserId = ownerUserId
            ..bindingRevision = binding.bindingRevision
            ..accountId = binding.accountId
            ..messageId = logicalMessageId
            ..conversationId = groupId
            ..direction = 'outgoing'
            ..senderUserId = senderUserId
            ..recipientUserId = groupId
            ..messageKind = messageKind.name
            ..deliveryState = ChatMessageDeliveryState.queued.name
            ..payloadJson = prepared.payload
            ..searchTokens = prepared.tokens
            ..messageBytesHex = ''
            ..createdAtMillis = createdAtMillis,
        );
        for (final message in messages) {
          final recipientUserId = message.recipientUserId;
          if (recipientUserId.isEmpty) {
            throw StateError('群出站队列收件人 user ID 不能为空');
          }
          await isar.chatOutboundQueueEntitys.putByOwnerUserIdMessageId(
            ChatOutboundQueueEntity()
              ..ownerUserId = ownerUserId
              ..messageId = message.messageId
              ..conversationId = groupId
              ..recipientUserId = recipientUserId
              ..messageBytesHex = _bytesToHex(message.writeToBuffer())
              ..updatedAtMillis = DateTime.now().millisecondsSinceEpoch,
          );
        }
      });
    });
  }

  /// 群收到:一条入站逻辑消息(该成员就收到一封)。会话保持群名,不被发送方覆盖。 / The group received: an inbound logic message (the member received one). The session maintains the group name and is not covered by the sender.
  @override
  Future<void> saveIncomingGroupMessage({
    required ChatBindingFenceToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  }) async {
    _requireWriterContext(
      bindingToken: bindingToken,
      ownerUserId: ownerUserId,
      currentAccountId: currentAccountId,
    );
    await _serializeBindingMutation(ownerUserId, () async {
      final binding = await _resolveBinding(
        ownerUserId: ownerUserId,
        currentAccountId: currentAccountId,
        expectedBindingScope: bindingToken.bindingScope,
      );
      _requireResolvedBinding(bindingToken: bindingToken, binding: binding);
      final prepared = _prepareMessage(plaintext);
      final summary = prepared.summary;
      await _chatIsar.writeTxn((isar) async {
        await _requireBindingTokenInTxn(isar, bindingToken);
        final existing = await isar.chatMessageEntitys
            .getByOwnerUserIdMessageId(ownerUserId, message.messageId);
        if (existing != null) {
          if (existing.direction == 'incoming') {
            return;
          }
          throw StateError('Chat Message ID 与本机出站记录冲突');
        }
        await _touchGroupConversationInTxn(
          isar: isar,
          ownerUserId: ownerUserId,
          bindingRevision: binding.bindingRevision,
          accountId: binding.accountId,
          groupId: message.conversationId,
          lastMessageSummary: summary,
          updatedAtMillis: message.createdAtMillis.toInt(),
          unreadDelta: 1,
        );
        await isar.chatMessageEntitys.putByOwnerUserIdMessageId(
          _messageEntity(
            ownerUserId: ownerUserId,
            bindingRevision: binding.bindingRevision,
            accountId: binding.accountId,
            message: message,
            messageBytes: messageBytes,
            direction: 'incoming',
            messageKind: messageKind,
            deliveryState: ChatMessageDeliveryState.receivedByDevice,
            payloadJson: prepared.payload,
            searchTokens: prepared.tokens,
          ),
        );
      });
    });
  }

  /// 更新群会话的摘要与未读数,群名只读group记录，类型保持group。 / Update the group conversation's summary and unread count; read its name only from the group record, and keep its type as group.
  Future<void> _touchGroupConversationInTxn({
    required Isar isar,
    required String ownerUserId,
    required int bindingRevision,
    required String accountId,
    required String groupId,
    required String lastMessageSummary,
    required int updatedAtMillis,
    required int unreadDelta,
  }) async {
    final existing = await isar.chatConversationEntitys
        .getByOwnerUserIdConversationId(ownerUserId, groupId);
    final group = await isar.chatGroupEntitys.getByOwnerUserIdGroupId(
      ownerUserId,
      groupId,
    );
    if (group == null || group.leftLocally) {
      throw StateError('群消息没有当前有效的群记录');
    }
    final entity = existing ?? ChatConversationEntity();
    final replacesLatest =
        existing == null || updatedAtMillis >= existing.updatedAtMillis;
    entity
      ..ownerUserId = ownerUserId
      ..bindingRevision = bindingRevision
      ..accountId = accountId
      ..conversationId = groupId
      ..peerUserId = existing?.peerUserId ?? group.creatorUserId
      ..title = null
      ..conversationKind = 'group'
      ..lastMessageSummary = replacesLatest
          ? lastMessageSummary
          : existing.lastMessageSummary
      ..updatedAtMillis = replacesLatest
          ? updatedAtMillis
          : existing.updatedAtMillis
      ..unreadCount = (existing?.unreadCount ?? 0) + unreadDelta;
    await isar.chatConversationEntitys.putByOwnerUserIdConversationId(entity);
  }

  ChatGroup _groupFromEntities(
    ChatGroupEntity group,
    List<ChatGroupMemberEntity> members,
  ) {
    return ChatGroup(
      groupId: group.groupId,
      name: group.groupName,
      creatorUserId: group.creatorUserId,
      epoch: group.epoch,
      leftLocally: group.leftLocally,
      roster: members
          .map(
            (row) => GroupMember(
              userId: row.memberUserId,
              role: GroupMemberRole.fromName(row.role),
            ),
          )
          .toList(growable: false),
    );
  }

  Future<void> _putConversationInTxn({
    required Isar isar,
    required String ownerUserId,
    required int bindingRevision,
    required String accountId,
    required String conversationId,
    required String peerUserId,
    required String title,
    required String lastMessageSummary,
    required int updatedAtMillis,
    required int unreadDelta,
  }) async {
    final existing = await isar.chatConversationEntitys
        .getByOwnerUserIdConversationId(ownerUserId, conversationId);
    final entity = existing ?? ChatConversationEntity();
    // 待发送行按创建顺序转换为正式 Message。转换较早消息时，不能把已经由 / The line to be sent is converted into a formal Message in the order of creation. When converting earlier messages, you can't
    // 后续待发送消息推进的会话摘要和排序时间回退，否则下一条暂时失败会让列表 / The session summary and sorting time of the subsequent message to be sent will be pushed back, otherwise the next temporary failure will make the list
    // 长期显示旧消息。投递状态只保存在消息行。 / Display old news for a long time. The delivery status is only saved in the message line.
    final replacesLatest =
        existing == null || updatedAtMillis >= existing.updatedAtMillis;
    entity
      ..ownerUserId = ownerUserId
      ..bindingRevision = bindingRevision
      ..accountId = accountId
      ..conversationId = conversationId
      ..peerUserId = peerUserId
      ..title = title
      ..lastMessageSummary = replacesLatest
          ? lastMessageSummary
          : existing.lastMessageSummary
      ..updatedAtMillis = replacesLatest
          ? updatedAtMillis
          : existing.updatedAtMillis
      ..unreadCount = (existing?.unreadCount ?? 0) + unreadDelta;
    await isar.chatConversationEntitys.putByOwnerUserIdConversationId(entity);
  }
}

/// 对已经通过本机密文认证的正文继续执行目标载荷验真。严格协议不接受旧格式、 / Continue to execute the target payload verification for the text that has passed the authentication of this confidential text. The strict agreement does not accept the old format,
/// 别名或额外字段；展示边界只隔离异常行，不迁移、不改写、更不删除原始密文。 / Alias or additional fields; the display boundary only isolates abnormal lines, and does not migrate, does not rewrite, and does not delete the original text.
ChatMessageDisplayBatch filterChatMessagesForDisplay(
  Iterable<ChatStoredMessage> messages, {
  int initialIntegrityFailureCount = 0,
}) {
  final accepted = <ChatStoredMessage>[];
  var integrityFailureCount = initialIntegrityFailureCount;
  for (final message in messages) {
    try {
      final content = ChatPayloadCodec.decode(message.plaintext ?? '');
      if (content.kind != message.messageKind) {
        throw const FormatException('消息记录类型与端到端载荷类型不一致');
      }
      accepted.add(message);
    } on FormatException catch (error) {
      integrityFailureCount += 1;
      debugPrint(
        '[ChatStore] display_row_rejected message_id=${message.messageId} '
        'stage=payload error=${error.runtimeType}',
      );
    }
  }
  debugPrint(
    '[ChatStore] display_batch accepted=${accepted.length} '
    'rejected=$integrityFailureCount',
  );
  return ChatMessageDisplayBatch(
    messages: List<ChatStoredMessage>.unmodifiable(accepted),
    integrityFailureCount: integrityFailureCount,
  );
}

/// [lastMessage] 来自当前CID所属的系统保护记录。 / [lastMessage] From the system protection record to which the current CID belongs.
ChatConversationPreview _conversationPreviewFromEntity(
  ChatConversationEntity row,
  String lastMessage,
  String? title,
) {
  return ChatConversationPreview(
    conversationId: row.conversationId,
    title: title ?? row.conversationId,
    peerUserId: row.peerUserId,
    lastMessage: lastMessage,
    lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(row.updatedAtMillis),
    unreadCount: row.unreadCount,
    conversationKind: row.conversationKind ?? 'dm',
    isPinned: row.isPinned,
  );
}

/// [plaintext] 是MLS接收后保存在当前CID所属系统保护记录中的消息内容。 / [Plaintext] is the message content saved in the current CID system protection record after MLS receives it.
ChatStoredMessage _messageFromEntity(ChatMessageEntity row, String? plaintext) {
  return ChatStoredMessage(
    messageId: row.messageId,
    conversationId: row.conversationId,
    direction: row.direction,
    senderUserId: row.senderUserId,
    recipientUserId: row.recipientUserId,
    messageKind: _messageKindFromName(row.messageKind),
    deliveryState: _deliveryStateFromName(row.deliveryState),
    createdAtMillis: row.createdAtMillis,
    plaintext: plaintext,
  );
}

/// 重试必须沿用 message 创建顺序，尤其要保证 Welcome 先于紧随其后的 / Retry must follow the message creation order, especially to ensure that Welcome comes first.
/// Application；`updatedAtMillis` 会在每次尝试时变化，不能承担 MLS 排序。 / Application; `updatedAtMillis` will change every time you try and cannot bear the MLS sorting.
int _queuedMessageCreatedAt(ChatOutboundQueueEntity row) {
  try {
    return EncryptedMessage.fromBuffer(
      _hexToBytes(row.messageBytesHex),
    ).createdAtMillis.toInt();
  } on Exception {
    return row.updatedAtMillis;
  }
}

ChatRouteRecord _routeFromEntity(ChatRouteCacheEntity row) {
  return ChatRouteRecord(
    peerUserId: row.peerUserId,
    routeDisplayName: row.routeDisplayName,
    deviceId: row.deviceId,
    safetyNumber: row.safetyNumber,
    nearbyPeerHint: row.nearbyPeerHint,
    note: row.note,
    createdAtMillis: row.createdAtMillis,
    updatedAtMillis: row.updatedAtMillis,
  );
}

ChatMessageEntity _messageEntity({
  required String ownerUserId,
  required int bindingRevision,
  required String accountId,
  required EncryptedMessage message,
  required List<int> messageBytes,
  required String direction,
  required ChatMessageKind messageKind,
  required ChatMessageDeliveryState deliveryState,
  String? payloadJson,
  List<String> searchTokens = const <String>[],
}) {
  return ChatMessageEntity()
    ..ownerUserId = ownerUserId
    ..bindingRevision = bindingRevision
    ..accountId = accountId
    ..messageId = message.messageId
    ..conversationId = message.conversationId
    ..direction = direction
    ..senderUserId = message.senderUserId
    ..recipientUserId = message.recipientUserId
    ..messageKind = messageKind.name
    ..deliveryState = deliveryState.name
    ..payloadJson = payloadJson
    ..searchTokens = searchTokens
    ..messageBytesHex = _bytesToHex(messageBytes)
    ..createdAtMillis = message.createdAtMillis.toInt();
}

String _messageSummary(String? plaintext) {
  // 摘要一律从唯一目标载荷解码：文本取正文，媒体/贴纸取类型化占位 / Abstracts are all decoded from the unique target load: the text is taken from the body, and the media/stickers are taken from the typed place.
  // ([图片]/[视频]/[文件] 名/[贴纸])；缺失或异常结构失败关闭。 / ([Picture]/[Video]/[File] Name/[Sticker]); Missing or abnormal structure failed to close.
  if (plaintext == null) {
    throw const FormatException('Chat 消息缺失目标载荷');
  }
  return ChatPayloadCodec.decode(plaintext).summary;
}

ChatMessageDeliveryState _deliveryStateFromName(String value) {
  for (final state in ChatMessageDeliveryState.values) {
    if (state.name == value) {
      return state;
    }
  }
  throw FormatException('Chat 投递状态未知：$value');
}

ChatMessageKind _messageKindFromName(String value) {
  for (final kind in ChatMessageKind.values) {
    if (kind.name == value) {
      return kind;
    }
  }
  throw FormatException('Chat 消息类型未知：$value');
}

String _bytesToHex(List<int> bytes) {
  return bytes.map((item) => item.toRadixString(16).padLeft(2, '0')).join();
}

List<int> _hexToBytes(String value) {
  final normalized = value.startsWith('0x') ? value.substring(2) : value;
  if (normalized.length.isOdd) {
    throw const FormatException('Chat message hex 长度必须为偶数');
  }
  final bytes = <int>[];
  for (var i = 0; i < normalized.length; i += 2) {
    bytes.add(int.parse(normalized.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

/// 一条消息的正文、摘要与搜索索引，只保存单次同步准备结果。 / The body, summary and search index of a message only save the single synchronous preparation results.
class _StoredMessageContent {
  const _StoredMessageContent({
    required this.payload,
    required this.summary,
    required this.tokens,
  });
  final String? payload;
  final String summary;
  final List<String> tokens;
}

List<String> _searchTokens(String text) {
  final runes = text.trim().toLowerCase().runes.toList(growable: false);
  final tokens = <String>{};
  for (var index = 0; index + 2 <= runes.length; index += 1) {
    tokens.add(String.fromCharCodes(runes.sublist(index, index + 2)));
  }
  return tokens.toList(growable: false);
}

/// 私聊和群聊消息状态机所需的存储操作。 / Storage operations required by the direct and group message state machines.
///
/// 绑定令牌由宿主提供，因此公民聊天不依赖任何钱包、数据库引擎、账户格式或链专属的绑定模型。
/// The binding token is supplied by the host so 公民聊天 does not depend on a
/// wallet, database engine, account format, or chain-specific binding model.
/// 重新验密当前组的缓冲消息。只有确认落库的原消息才能退出缓冲。 / Verify and decrypt buffered messages for the current group again. Remove an original message from the buffer only after confirming that it has been persisted.
extension ChatPendingInbound<TBindingToken> on ChatFlowStore<TBindingToken> {
  Future<List<EncryptedMessage>> replayPendingInbound({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required EncryptedMessage after,
    required Future<List<EncryptedMessage>> Function(List<int>) process,
  }) async {
    final pending = await readPendingInbound(
      ownerUserId,
      after.conversationId,
      bindingToken: bindingToken,
    );
    final remaining = [
      for (final message in pending)
        if (message.messageId != after.messageId &&
            listEquals(message.groupId, after.groupId))
          message,
    ];
    final accepted = <EncryptedMessage>[];
    while (remaining.isNotEmpty) {
      final before = remaining.length;
      for (var index = 0; index < remaining.length;) {
        final message = remaining[index];
        try {
          final messages = await process(message.writeToBuffer());
          if (messages.any((item) => item.messageId == message.messageId)) {
            accepted.addAll(messages);
            remaining.removeAt(index);
            continue;
          }
        } catch (_) {
          // 单条验密或写入失败继续保留，允许同组的其他准确密文前进。 / A single password verification or write failure continues to be retained, allowing other accurate citertexts in the same group to move forward.
        }
        index++;
      }
      if (remaining.length == before) break;
    }
    return accepted;
  }
}

abstract interface class ChatFlowStore<TBindingToken> {
  Future<void> saveOutgoingMessage({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required String recipientUserId,
    required ChatMessageKind messageKind,
    required ChatMessageDeliveryState deliveryState,
    String? plaintext,
    String? pendingLocalMessageId,
    ChatPendingMedia? pendingMedia,
  });

  Future<void> queueOutgoingMessage({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required String recipientUserId,
  });

  Future<void> saveIncomingMessage({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  });

  Future<void> markOutgoingDelivery({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String messageId,
    required ChatMessageDeliveryState state,
    String? errorMessage,
  });

  Future<void> savePendingInbound({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required EncryptedMessage message,
    required List<int> messageBytes,
  });

  Future<List<EncryptedMessage>> readPendingInbound(
    String ownerUserId,
    String conversationId, {
    required TBindingToken bindingToken,
  });

  Future<void> acknowledgePendingInbound({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required Iterable<String> messageIds,
  });

  Future<void> upsertGroupShell({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required String groupId,
    required String groupName,
    required String creatorUserId,
    required int epoch,
  });

  Future<void> reconcileGroupRoster({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String groupId,
    required Map<String, GroupMemberRole> members,
    required int epoch,
  });

  Future<ChatGroup?> readGroup(String ownerUserId, String groupId);

  Future<void> markGroupLeft(
    String ownerUserId,
    String groupId, {
    required TBindingToken bindingToken,
  });

  Future<void> renameGroup(
    String ownerUserId,
    String groupId,
    String name, {
    required TBindingToken bindingToken,
  });

  Future<void> bufferGroupCommit({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String groupId,
    required int messageEpoch,
    required EncryptedMessage message,
    required List<int> messageBytes,
  });

  Future<EncryptedMessage?> readGroupPendingCommit(
    String ownerUserId,
    String groupId,
    int messageEpoch, {
    required TBindingToken bindingToken,
    required Set<String> processed,
  });

  Future<void> saveOutgoingGroupMessage({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required String groupId,
    required String senderUserId,

    required String logicalMessageId,
    required ChatMessageKind messageKind,
    required String payload,
    required int createdAtMillis,
    required List<EncryptedMessage> messages,
    String? pendingLocalMessageId,
  });

  Future<void> saveIncomingGroupMessage({
    required TBindingToken bindingToken,
    required String ownerUserId,
    required String currentAccountId,
    required EncryptedMessage message,
    required List<int> messageBytes,
    required ChatMessageKind messageKind,
    required String plaintext,
  });
}

// 定义会话、消息及队列模型，并保留会员媒体限额适配。 / Define session, message and queue models, and keep the membership media limit adaptation.

// 定义本机会话、消息、队列和待处理媒体等公开运行模型。 / Define the public operation models of this opportunity call, message, queue and pending media.

/// App应用 conversation-list presentation snapshot. / App application conversation-list presentation snapshot.
class ChatConversationPreview {
  const ChatConversationPreview({
    required this.conversationId,
    required this.title,
    required this.peerUserId,
    required this.lastMessage,
    required this.lastUpdatedAt,
    required this.unreadCount,
    this.conversationKind = 'dm',
    this.isPinned = false,
  });

  /// 公民聊天 conversation identifier. / Citizen chat conversation identifier.
  final String conversationId;

  /// App应用-visible title. / App application-visible title.
  final String title;

  /// App将该用户标识映射为公民聊天内部不透明的对端用户标识。 / App应用 maps this user ID to 公民聊天's opaque peer user ID.
  final String peerUserId;

  /// 解密后的本地摘要；明文绝不来自服务端。 / Decrypted local summary. Plaintext never comes from the service.
  final String lastMessage;

  final DateTime lastUpdatedAt;
  final int unreadCount;

  /// 当前永久身份的本机置顶状态。 / The local top status of the current permanent identity.
  final bool isPinned;

  /// dm表示私聊，group表示私有群聊。 / dm for direct chat, group for a private group.
  final String conversationKind;

  bool get isGroup => conversationKind == 'group';
}

/// App应用 chat-tab overview. / App application chat-tab overview.
class ChatInboxOverview {
  const ChatInboxOverview({
    required this.userId,
    required this.pendingOutgoing,
    required this.unreadCount,
  });

  final String? userId;
  final int pendingOutgoing;
  final int unreadCount;

  static const empty = ChatInboxOverview(
    userId: null,
    pendingOutgoing: 0,
    unreadCount: 0,
  );
}

/// 已解码的本地消息批次，以及被本地完整性验证拒绝的记录数。
/// A decoded local-message batch plus the number of rows rejected by local
/// integrity verification.
class ChatMessageDisplayBatch {
  const ChatMessageDisplayBatch({
    required this.messages,
    required this.integrityFailureCount,
  });

  final List<ChatStoredMessage> messages;
  final int integrityFailureCount;
}

/// 存储适配器暴露的本地聊天消息，与具体部署方式无关。 / Deployment-neutral local chat message exposed by a storage adapter.
class ChatStoredMessage {
  const ChatStoredMessage({
    required this.messageId,
    required this.conversationId,
    required this.direction,
    required this.senderUserId,
    required this.recipientUserId,
    required this.messageKind,
    required this.deliveryState,
    required this.createdAtMillis,
    this.plaintext,
  });

  final String messageId;
  final String conversationId;
  final String direction;
  final String senderUserId;
  final String recipientUserId;
  final ChatMessageKind messageKind;
  final ChatMessageDeliveryState deliveryState;
  final int createdAtMillis;
  final String? plaintext;
}

/// 由发送端保留至投递成功的一条加密消息。 / One encrypted message retained by the sender until delivery succeeds.
class ChatQueuedMessage {
  const ChatQueuedMessage({
    required this.messageId,
    required this.recipientUserId,
    required this.messageBytes,
  });

  final String messageId;
  final String recipientUserId;
  final List<int> messageBytes;
}

/// 等待生成对应加密消息的本地出站消息。 / A local outgoing message waiting for its encrypted message.
class ChatPendingOutgoingMessage {
  const ChatPendingOutgoingMessage({
    required this.localMessageId,
    required this.conversationId,
    required this.recipientUserId,
    required this.messageKind,
    required this.createdAtMillis,
    required this.payload,
  });

  final String localMessageId;
  final String conversationId;
  final String recipientUserId;
  final ChatMessageKind messageKind;
  final int createdAtMillis;
  final String payload;
}

/// 按收件人保留的附件投递元数据。 / Attachment delivery metadata retained per recipient.
class ChatPendingMedia {
  const ChatPendingMedia({
    required this.attachmentId,
    required this.recipientUserId,
    required this.conversationId,
    required this.fileName,
    required this.contentType,
    required this.byteSize,
  });

  final String attachmentId;
  final String recipientUserId;
  final String conversationId;
  final String fileName;
  final String contentType;
  final int byteSize;
}

// 定义共享消息种类、投递状态及媒体超限错误。 / Define the type of shared message, delivery status and media over-limit error.

enum ChatMessageKind {
  /// 纯文本或行内表情。 / Plain text or an inline emoji.
  text,

  /// 端到端加密的图片附件。 / An end-to-end encrypted image attachment.
  image,

  /// 端到端加密的视频附件。 / An end-to-end encrypted video attachment.
  video,

  /// 端到端加密的通用文件附件。 / An end-to-end encrypted generic file attachment.
  file,

  /// 端到端加密的语音消息。 / An end-to-end encrypted voice message.
  audio,

  /// 由贴纸包标识和贴纸标识定位的内置贴纸。 / A bundled sticker identified by pack and sticker IDs.
  sticker,

  /// 已签的链上转账引用。 / A signed on-chain transfer reference.
  transfer,
}

/// 本地投递状态，不是已读回执。 / Local delivery state. It is not a read receipt.
enum ChatMessageDeliveryState {
  /// 已持久化到本地出站队列。 / Persisted in the local outgoing queue.
  queued,

  /// 正在提交到已配置的加密传输通道。 / Being submitted to the configured encrypted transport.
  sending,

  /// 传输通道已接纳。 / Accepted by the transport.
  sent,

  /// 收件设备已确认。 / Confirmed by a recipient device.
  receivedByDevice,

  /// 投递以失败结束。 / Delivery ended in failure.
  failed,
}

const Duration chatMessageRetention = Duration(days: 7);
