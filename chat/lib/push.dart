// 连接聊天推送与现有消息唤醒流程。 / Connect the chat push and the existing message wake-up process.

import 'dart:async';

import 'package:chat/runtime.dart';
import 'package:chat/transport/connection.dart';
import 'package:citizen_system/log.dart';
import 'package:citizen_system/push.dart';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 将平台无内容推送映射为聊天唤醒，并清理已读会话通知。 / Map the platform's no-content push to chat wake-up and clean up the read session notifications.

const _wakePendingKey = 'chat.push.wake_pending';

/// 只把CitizenApp通用平台推送映射为公民聊天聊天唤醒桥；不拥有Firebase配置或非聊天通知。 / Only the citizenApp general platform push is mapped to the citizen chat chat wake-up bridge; it does not have Firebase configuration or non-chat notifications.
class ChatPushService {
  ChatPushService({
    AppPushService? appPushService,
    Future<AppPushToken> Function()? tokenProvider,
  }) : _appPushService = appPushService ?? AppPushService(),
       _tokenProvider = tokenProvider;

  final AppPushService _appPushService;
  final Future<AppPushToken> Function()? _tokenProvider;
  final StreamController<ChatPushWake> _wakeController =
      StreamController<ChatPushWake>.broadcast();
  final StreamController<AppPushToken> _tokenController =
      StreamController<AppPushToken>.broadcast();
  StreamSubscription<Map<String, dynamic>>? _messageSubscription;
  StreamSubscription<AppPushToken>? _tokenSubscription;

  Stream<ChatPushWake> get wakes => _wakeController.stream;

  Stream<AppPushToken> get tokenChanges => _tokenController.stream;

  Future<AppPushToken> initialize() async {
    final custom = _tokenProvider;
    if (custom != null) return custom();
    final token = await _appPushService.initialize();
    _messageSubscription ??= _appPushService.foregroundMessages.listen(
      _handleMessage,
    );
    _tokenSubscription ??= _appPushService.tokenChanges.listen(
      (next) => _tokenController.add(next),
    );
    return token;
  }

  static final _noticeId = RegExp(r'^[a-f0-9]{64}$');

  static bool isWakeData(Map<String, dynamic> data) {
    final noticeId = data['notice_id'];
    return data.length == 2 &&
        data['event'] == 'chat_wake' &&
        noticeId is String &&
        _noticeId.hasMatch(noticeId);
  }

  static Future<void> storeWake() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_wakePendingKey, true);
  }

  Future<bool> takePendingWake() async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getBool(_wakePendingKey) ?? false;
    await prefs.remove(_wakePendingKey);
    return pending;
  }

  void _handleMessage(Map<String, dynamic> data) {
    if (!isWakeData(data)) return;
    _wakeController.add(const ChatPushWake());
  }

  Future<void> dispose() async {
    await _messageSubscription?.cancel();
    await _tokenSubscription?.cancel();
    await _wakeController.close();
    await _tokenController.close();
  }
}

/// Firebase后台isolate只持久记录无内容唤醒，前台唯一ChatRuntime恢复后再补拉端到端密文。 / Firebase background isolate only persistently records no content wake-up, and the only ChatRuntime in the foreground is restored before pulling the end-to-end citertext.
@pragma('vm:entry-point')
Future<void> chatRuntimeBackgroundHandler(RemoteMessage message) async {
  if (!ChatPushService.isWakeData(message.data)) return;
  try {
    await ChatRuntime.runStartupPreflight<void>(
      operation: () async {
        await ensureAppFirebaseReady();
        await ChatPushService.storeWake();
      },
    );
  } catch (error) {
    AppLog.d('chat background mailbox wake deferred: $error');
  }
}
