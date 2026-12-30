// 接收系统推送，管理推送令牌和登记。

import 'dart:async';
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

// 管理Firebase推送、系统令牌及原生网络可用性事件。 / Manage Firebase push, system token and native network availability events.

// Firebase客户端标识属于公开应用配置，不是服务端授权凭据。Android与iOS使用各自正式应用标识。 / Firebase client identification belongs to the public application configuration, not the server-side authorization credentials. Android and iOS use their respective official application logos.
const _firebaseAndroidApiKey = 'AIzaSyBfXLIwqGoOX_h75MxZYcorJncT3uSZrm4';
const _firebaseIosApiKey = 'AIzaSyBIVrjuAzf_TguwS88lf50PTeYXYlxTocU';
const _firebaseProjectId = 'citizenapp-23542';
const _firebaseSenderId = '124593150477';
const _firebaseAndroidAppId = '1:124593150477:android:436c372ca4779924ba1344';
const _firebaseIosAppId = '1:124593150477:ios:dcff6e612fb28795ba1344';

FirebaseOptions _firebaseOptions() {
  final apiKey = Platform.isIOS ? _firebaseIosApiKey : _firebaseAndroidApiKey;
  final appId = Platform.isIOS ? _firebaseIosAppId : _firebaseAndroidAppId;
  if (apiKey.isEmpty ||
      _firebaseProjectId.isEmpty ||
      _firebaseSenderId.isEmpty ||
      appId.isEmpty) {
    throw StateError('应用推送缺少Firebase构建参数');
  }
  return FirebaseOptions(
    apiKey: apiKey,
    appId: appId,
    messagingSenderId: _firebaseSenderId,
    projectId: _firebaseProjectId,
    iosBundleId: Platform.isIOS ? 'ios.citizenapp' : null,
  );
}

Future<void>? _firebaseInitialization;

Future<void> ensureAppFirebaseReady() {
  if (Firebase.apps.isNotEmpty) return Future<void>.value();
  return _firebaseInitialization ??= Firebase.initializeApp(
    options: _firebaseOptions(),
  ).then<void>((_) {}).whenComplete(() => _firebaseInitialization = null);
}

void registerAppPushBackgroundHandler(
  Future<void> Function(RemoteMessage message) handler,
) {
  FirebaseMessaging.onBackgroundMessage(handler);
}

/// CitizenApp唯一Firebase所有者；业务模块只消费中性Token和通知数据流。 / CitizenApp is the only Firebase owner; the business module only consumes neutral Token and notification data flow.
final class AppPushService {
  AppPushService({
    MethodChannel? permissionsChannel,
    EventChannel? networkChannel,
    Future<Map<String, dynamic>?> Function()? initialMessageLoader,
  }) : _initialLoader = initialMessageLoader,
       _networkChannel = networkChannel,
       _permissionsChannel =
           permissionsChannel ?? const MethodChannel('citizenapp/permissions');

  final EventChannel? _networkChannel;
  final Future<Map<String, dynamic>?> Function()? _initialLoader;
  final MethodChannel _permissionsChannel;
  Future<AppPushToken>? _initialization;
  Future<NotificationSettings>? _androidPermission;
  Future<Map<String, dynamic>?>? _initialMessage;
  bool _initialConsumed = false;

  bool? _lastNetworkAvailability;
  bool? get lastNetworkAvailability => _lastNetworkAvailability;

  /// 唯一原生网络事件通道；只报告可用性变化，业务决定是否在前台校准。 / The only native network event channel; only reports availability changes, and the business decides whether to calibrate in the foreground.
  late final Stream<bool> networkAvailability =
      (_networkChannel ?? const EventChannel('citizenapp/network'))
          .receiveBroadcastStream()
          .where((event) => event is bool)
          .cast<bool>()
          .distinct()
          .map((available) => _lastNetworkAvailability = available)
          .handleError((Object _) {});

  Stream<Map<String, dynamic>> get foregroundMessages =>
      FirebaseMessaging.onMessage.map((message) => message.data);

  Stream<Map<String, dynamic>> get openedMessages =>
      FirebaseMessaging.onMessageOpenedApp.map((message) => message.data);

  /// 原生点击只携带聊天唤醒数据；通知权限和令牌初始化独立完成。
  late final Stream<Map<String, dynamic>> chatOpens =
      const EventChannel('citizenapp/chat_open')
          .receiveBroadcastStream()
          .where((event) => event is Map)
          .map((event) => (event as Map).cast<String, dynamic>());

  Stream<AppPushToken> get tokenChanges => FirebaseMessaging
      .instance
      .onTokenRefresh
      .asyncMap((_) => readToken(requestPermission: false))
      // 平台回调可能早于APNs Token就绪；忽略本次读取，等待下一次刷新或前台初始化重试。 / The platform callback may be ready earlier than APNs Token; ignore this reading and wait for the next refresh or foreground initialization to retry.
      .handleError((Object _) {});

  Future<AppPushToken> initialize() {
    final current = _initialization;
    if (current != null) return current;
    late final Future<AppPushToken> created;
    void release() {
      if (identical(_initialization, created)) _initialization = null;
    }

    created = _initialize().then(
      (token) {
        // Android 每次续登记从 Firebase 读取当前令牌，不复用旧进程快照。
        if (Platform.isAndroid) release();
        return token;
      },
      onError: (Object error, StackTrace stackTrace) {
        release();
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _initialization = created;
    return created;
  }

  Future<AppPushToken> _initialize() async {
    if (Platform.isIOS) {
      await ensureAppFirebaseReady();
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
            alert: true,
            badge: false,
            sound: true,
          );
    }
    return readToken(requestPermission: true);
  }

  Future<AppPushToken> readToken({required bool requestPermission}) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      throw UnsupportedError('应用推送只支持Android和iOS');
    }
    await ensureAppFirebaseReady();
    final messaging = FirebaseMessaging.instance;
    if (requestPermission) {
      if (Platform.isAndroid) {
        try {
          await (_androidPermission ??= messaging.requestPermission(
            alert: true,
            badge: true,
            sound: true,
          ));
        } on Object {
          _androidPermission = null;
          rethrow;
        }
      } else {
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
      }
    }
    if (Platform.isIOS) {
      final token = await messaging.getAPNSToken();
      if (token == null || token.isEmpty) {
        throw StateError('APNs Token尚未生成');
      }
      final environment = await _permissionsChannel.invokeMethod<String>(
        'getApnsEnvironment',
      );
      if (environment != 'sandbox' && environment != 'production') {
        throw StateError('iOS应用签名缺少有效APNs环境');
      }
      return AppPushToken(
        provider: 'apns',
        token: token,
        apnsEnvironment: environment,
      );
    }
    final String? token;
    try {
      token = await messaging.getToken();
    } on FirebaseException catch (error) {
      final message = error.message ?? '';
      final unavailable =
          message.contains('Firebase Installations Service is unavailable') ||
          message.contains('SERVICE_NOT_AVAILABLE');
      debugPrint(
        '[AppPush] platform=android stage=read_token '
        'code=${unavailable ? "firebase_installations_unavailable" : "token_request_failed"}',
      );
      rethrow;
    }
    if (token == null || token.isEmpty) {
      debugPrint(
        '[AppPush] platform=android stage=read_token code=token_missing',
      );
      throw StateError('FCM Token尚未生成');
    }
    return AppPushToken(provider: 'fcm', token: token, apnsEnvironment: null);
  }

  /// 根级业务可查看同一初始事件；默认导航仍只消费一次，不能丢失其他业务推送。 / The root-level service can view the same initial event; the default navigation is still only consumed once, and other business pushes cannot be lost.
  Future<Map<String, dynamic>?> initialMessage({bool consume = true}) async {
    if (consume && _initialConsumed) return null;
    final pending = _initialMessage ??= () async {
      if (_initialLoader != null) return _initialLoader();
      await ensureAppFirebaseReady();
      return (await FirebaseMessaging.instance.getInitialMessage())?.data;
    }();
    final Map<String, dynamic>? data;
    try {
      data = await pending;
    } on Object {
      if (identical(_initialMessage, pending)) _initialMessage = null;
      rethrow;
    }
    if (consume) {
      if (_initialConsumed) return null;
      _initialConsumed = true;
    }
    return data;
  }
}

/// Android 推送登记按有效账户运行，合并在途触发与有界退避。
final class AndroidPushRegistration {
  AndroidPushRegistration({
    required Future<void> Function() register,
    required Stream<bool> network,
    required Stream<AppPushToken> tokenChanges,
  }) : _register = register,
       _network = network,
       _tokenChanges = tokenChanges;

  final Future<void> Function() _register;
  final Stream<bool> _network;
  final Stream<AppPushToken> _tokenChanges;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<bool>? _networkSubscription;
  StreamSubscription<AppPushToken>? _tokenSubscription;
  Future<void>? _flight;
  Timer? _retry;
  int _failures = 0;
  bool _tokenChangedInFlight = false;
  bool _disposed = false;

  void start() {
    if (_disposed || _lifecycle != null) return;
    _lifecycle = AppLifecycleListener(onResume: request);
    _networkSubscription = _network.distinct().listen((available) {
      if (available) request();
    });
    _tokenSubscription = _tokenChanges.listen((_) {
      if (_flight != null) {
        _tokenChangedInFlight = true;
      } else {
        request();
      }
    });
    request();
  }

  void request() {
    if (_disposed || _flight != null) return;
    _retry?.cancel();
    _failures = 0;
    _attempt();
  }

  void _attempt() {
    if (_disposed || _flight != null) return;
    _retry = null;
    _flight = Future<void>.microtask(_runAttempt).whenComplete(() {
      _flight = null;
      if (_tokenChangedInFlight) {
        _tokenChangedInFlight = false;
        request();
      }
    });
  }

  Future<void> _runAttempt() async {
    try {
      await _register();
      if (_disposed) return;
      _failures = 0;
      debugPrint('[AppPush] platform=android stage=register code=registered');
    } on Object {
      if (_disposed) return;
      final failures = ++_failures;
      if (failures == 5) {
        debugPrint(
          '[AppPush] platform=android stage=register code=retry_exhausted',
        );
        return;
      }
      _retry = Timer(Duration(seconds: 1 << (failures - 1)), _attempt);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retry?.cancel();
    _lifecycle?.dispose();
    unawaited(_networkSubscription?.cancel());
    unawaited(_tokenSubscription?.cancel());
  }
}

/// 操作系统推送端点的中性产品值；不携带聊天、广场或账户业务状态。 / The neutral product value of the operating system push endpoint; does not carry chat, square or account business status.
final class AppPushToken {
  const AppPushToken({
    required this.provider,
    required this.token,
    required this.apnsEnvironment,
  });

  final String provider;
  final String token;
  final String? apnsEnvironment;

  String get registrationCacheValue =>
      '$provider|${apnsEnvironment ?? ''}|$token';
}
