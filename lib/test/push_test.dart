// 验证推送分派、初始事件消费和双端推送配置。

import 'package:citizen_system/push.dart';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:citizen_chat/transport.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../system/test/fixture.dart';

// 验证充值与聊天推送分派、初始事件消费及平台公开配置隔离。 / Verify the recharge and chat push distribution, initial event consumption and platform public configuration isolation.

// 两端源码声明由产品宿主入口交付；所选平台生成物仍通过platformInput核对。 / The source code declaration at both ends is delivered by the product host entrance; the selected platform product is still checked by platformInput.
String _source(String name, {String? input}) {
  final root = Platform.environment['CITIZENAPP_SOURCE_ROOT'];
  if (root == null || !Directory(root).isAbsolute) {
    throw StateError('宿主测试须交付产品源码根CITIZENAPP_SOURCE_ROOT');
  }
  final text = File('$root/$name').readAsStringSync();
  if (input == null) return text;
  final configuration = jsonDecode(text) as Map<String, dynamic>;
  return (configuration['files'] as Map<String, dynamic>)[input] as String;
}

void main() {
  test('充值通知在CID通知前独立处理，前台恢复仅调用订单模块', () {
    final source = File('lib/main.dart').readAsStringSync();
    final shell = source.indexOf('class AppShell');
    expect(source.indexOf('final _topupUpdates'), lessThan(shell));
    expect(source, contains('widget.appPushService.foregroundMessages'));
    expect(source, contains('widget.appPushService.openedMessages'));
    expect(source, contains('initialMessage(consume: false)'));
    expect(source, contains('_topupUpdates.resume()'));
    expect(source, contains('_topupUpdates.close()'));
    expect(
      source.indexOf("if (payload['kind'] == 'topup_result') return;"),
      lessThan(source.indexOf('await Notify.instance.receive(data);')),
    );
    final topup = File('topup/lib/api.dart').readAsStringSync();
    final recovery = topup.substring(
      topup.indexOf('Future<TopupReceipt> recover('),
      topup.indexOf('Future<TopupReceipt> _sendReceipt('),
    );
    expect(recovery, isNot(contains('Timer(')));
    expect(recovery, isNot(contains('verifyPayment(')));
    expect(recovery, isNot(contains('requestIssuance(')));
    expect(topup, isNot(contains('getGenesisHash().result')));
  });
  test('初始推送查看不消耗导航事件且并发仅消费一次', () async {
    var calls = 0;
    final value = <String, dynamic>{
      'kind': 'square_post',
      'post_id': 'synthetic',
    };
    final push = AppPushService(
      initialMessageLoader: () async {
        calls++;
        return value;
      },
    );
    expect(await push.initialMessage(consume: false), value);
    final results = await Future.wait([
      push.initialMessage(),
      push.initialMessage(),
    ]);
    expect(results.where((r) => r != null).length, 1);
    expect(calls, 1);
    expect(await push.initialMessage(), isNull);
    expect(await push.initialMessage(consume: false), value);
  });
  test('初始推送失败不粘住缓存或消耗导航事件', () async {
    var calls = 0;
    final push = AppPushService(
      initialMessageLoader: () async {
        calls++;
        if (calls == 1) throw StateError('synthetic');
        return {'kind': 'topup_result'};
      },
    );
    await expectLater(push.initialMessage(consume: false), throwsStateError);
    expect(await push.initialMessage(), {'kind': 'topup_result'});
    expect(calls, 2);
    expect(await push.initialMessage(), isNull);
  });
  test('新应用标识使用各自登记的唯一 Firebase App ID', () {
    final source = File('system/lib/push.dart').readAsStringSync();
    final appIds = RegExp(
      r"'(1:124593150477:(?:android|ios):[0-9a-f]+)'",
    ).allMatches(source).map((match) => match.group(1)!).toSet();

    expect(
      source,
      contains("iosBundleId: Platform.isIOS ? 'ios.citizenapp' : null"),
    );
    expect(appIds, {
      '1:124593150477:android:436c372ca4779924ba1344',
      '1:124593150477:ios:dcff6e612fb28795ba1344',
    });
    expect(source, isNot(contains('String.fromEnvironment')));
  });

  test('Firebase 客户端 Key 按平台隔离且禁止共享回退', () {
    final source = File('system/lib/push.dart').readAsStringSync();
    final keys = RegExp(
      r"const _firebase(?:Android|Ios)ApiKey = '(AIza[^']+)'",
    ).allMatches(source).map((match) => match.group(1)!).toList();

    expect(keys, hasLength(2));
    expect(keys.toSet(), hasLength(2));
    expect(
      source,
      matches(
        RegExp(
          r'final\s+apiKey\s*=\s*Platform\.isIOS\s*\?\s*'
          r'_firebaseIosApiKey\s*:\s*_firebaseAndroidApiKey;',
        ),
      ),
    );
    expect(source, contains('if (apiKey.isEmpty ||'));
    expect(source, contains('apiKey: apiKey'));
  });

  testWidgets('Android 推送登记五次后等待恢复信号，成功后停止退避', (tester) async {
    final network = StreamController<bool>.broadcast(sync: true);
    int calls = 0;
    final registration = AndroidPushRegistration(
      network: network.stream,
      tokenChanges: const Stream.empty(),
      register: () async {
        if (++calls <= 5) throw StateError('合成令牌未就绪');
      },
    );
    addTearDown(network.close);
    addTearDown(registration.dispose);
    registration.start();
    await tester.pump();
    expect(calls, 1);
    for (final seconds in [1, 2, 4, 8]) {
      await tester.pump(Duration(seconds: seconds));
    }
    expect(calls, 5);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 5);
    network.add(false);
    await tester.pump();
    expect(calls, 5);
    network.add(true);
    await tester.pump();
    expect(calls, 6);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 6);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls, 7);
  });

  testWidgets('Android 推送登记合并并发触发并接续最新令牌，关闭后不再登记', (tester) async {
    final network = StreamController<bool>.broadcast(sync: true);
    final tokens = StreamController<AppPushToken>.broadcast(sync: true);
    final first = Completer<void>();
    const update = AppPushToken(
      provider: 'fcm',
      token: 'synthetic-token',
      apnsEnvironment: null,
    );
    int calls = 0;
    final registration = AndroidPushRegistration(
      network: network.stream,
      tokenChanges: tokens.stream,
      register: () async {
        if (++calls == 1) await first.future;
      },
    );
    addTearDown(network.close);
    addTearDown(tokens.close);
    addTearDown(registration.dispose);
    registration.start();
    await tester.pump();
    expect(calls, 1);
    network.add(true);
    tokens.add(update);
    tokens.add(update);
    await tester.pump();
    expect(calls, 1);
    first.complete();
    await tester.pump();
    expect(calls, 2);
    registration.dispose();
    network.add(false);
    network.add(true);
    tokens.add(update);
    await tester.pump(const Duration(minutes: 1));
    expect(calls, 2);
  });

  test('只接受无内容聊天唤醒载荷', () {
    final notice = 'a' * 64;
    expect(
      ChatPushService.isWakeData({'event': 'chat_wake', 'notice_id': notice}),
      isTrue,
    );
    expect(ChatPushService.isWakeData(const {'event': 'chat_wake'}), isFalse);
    expect(
      ChatPushService.isWakeData({'event': 'chat_wake', 'notice_id': 'bad'}),
      isFalse,
    );
    expect(
      ChatPushService.isWakeData({
        'event': 'chat_wake',
        'notice_id': notice,
        'message': '不得进入推送',
      }),
      isFalse,
    );

    expect(
      ChatPushService.isWakeData(const {
        'event': 'chat_wake',
        'sender_cid_number': 'forbidden',
      }),
      isFalse,
    );
    expect(
      ChatPushService.isWakeData(const {
        'event': 'chat_wake',
        'conversation_id': 'forbidden',
      }),
      isFalse,
    );
    expect(
      ChatPushService.isWakeData(const {
        'event': 'chat_wake',
        'message': '不得进入推送',
      }),
      isFalse,
    );
    expect(
      ChatPushService.isWakeData(const {'event': 'chat_message'}),
      isFalse,
    );
  });

  test('CitizenApp 双端展示固定聊天通知，已读不撤回系统提示', () {
    final android = _source('android/main.kt');
    final appPush = File('system/lib/push.dart').readAsStringSync();

    expect(android, contains('CHANNEL = "chat_messages"'));
    expect(android, contains('.setContentText("你有一条新消息")'));
    expect(appPush, contains('setForegroundNotificationPresentationOptions'));
    expect(android, contains('override fun onMessageReceived'));
    expect(android, contains('NotificationChannel(CHANNEL'));
    expect(android, isNot(contains('clearChatNotifications')));
    expect(
      _source('ios/app.swift'),
      isNot(contains('clearDeliveredChatNotifications')),
    );
  });

  test('聊天桥不拥有Firebase配置或非聊天通知', () {
    final source = File('chat/lib/transport.dart').readAsStringSync();
    expect(source, isNot(contains('FirebaseOptions')));
    expect(source, isNot(contains('_firebaseAndroidApiKey')));
    expect(source, isNot(contains('square_post')));
    expect(source, contains('AppPushService'));
  });

  test('普通应用推送由CitizenServe会话登记且不使用聊天数据面', () {
    final client = File('user/lib/notify.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    expect(
      client,
      matches(RegExp(r"putProtectedJson\(\s*'/notify/endpoint'")),
    );
    expect(main, contains('registerPushEndpoint'));
    expect(main, contains("payload['kind'] == 'storage_cleanup'"));
  });

  if (Platform.environment['PLATFORM'] != 'android') {
    test('iOS APNs 环境以 provisioning profile 和 App Store 收据为真源', () {
      final entitlements = platformInput('ios/Runner/Runner.entitlements');
      final infoPlist = _source('ios/inputs.json', input: 'source/Info.plist');
      final appDelegate = _source('ios/app.swift');

      expect(entitlements, contains('<string>\$(APS_ENVIRONMENT)</string>'));
      expect(infoPlist, isNot(contains('\$(APS_ENVIRONMENT)')));
      expect(appDelegate, contains('embedded'));
      expect(appDelegate, contains('mobileprovision'));
      expect(appDelegate, contains('profile["Entitlements"]'));
      expect(appDelegate, contains('entitlements["aps-environment"]'));
      expect(appDelegate, contains('bundle.appStoreReceiptURL'));
    });

    test('iOS 正式包固定声明当前出口合规豁免结论', () {
      final infoPlist = _source('ios/inputs.json', input: 'source/Info.plist');

      // 当前销售范围排除法国，App Store Connect 已判定标准加密无须上传文稿。 / The current sales scope excludes France, and App Store Connect has determined that there is no need to upload documents with standard encryption.
      expect(infoPlist, contains('<key>ITSAppUsesNonExemptEncryption</key>'));
      expect(
        infoPlist,
        contains('<key>ITSAppUsesNonExemptEncryption</key>\n\t<false/>'),
      );
      expect(infoPlist, isNot(contains('ITSEncryptionExportComplianceCode')));
    });
  }

  test('聊天原生保护由App注册，包图不再登记独立聊天插件', () {
    final packages =
        jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
            as Map<String, dynamic>;
    final names = (packages['packages'] as List)
        .map((value) => (value as Map)['name'])
        .toSet();
    expect(names, contains('citizen_chat'));
    expect(names, isNot(contains('chat')));
    final storage = _source('ios/chat.swift');
    final app = _source('ios/app.swift');
    expect(
      _source('android/inputs.json', input: 'app/AndroidManifest.xml'),
      contains('android:allowBackup="false"'),
    );
    expect(
      storage,
      contains('FileProtectionType.completeUntilFirstUserAuthentication'),
    );
    expect(storage, contains('isExcludedFromBackup == true'));
    expect(
      storage,
      contains('try protectOwnedData(root, recursive: scope == .tree, expectedDirectory: true)'),
    );
    expect(
      app,
      contains(
        'chatStorageChannel = ChatStorageChannel(binaryMessenger: binaryMessenger)',
      ),
    );
  });

  test('推送端点缓存同时绑定服务类型、APNs 环境和 Token', () {
    const sandbox = AppPushToken(
      provider: 'apns',
      token: 'same-token',
      apnsEnvironment: 'sandbox',
    );
    const production = AppPushToken(
      provider: 'apns',
      token: 'same-token',
      apnsEnvironment: 'production',
    );
    const fcm = AppPushToken(
      provider: 'fcm',
      token: 'same-token',
      apnsEnvironment: null,
    );
    expect(
      sandbox.registrationCacheValue,
      isNot(production.registrationCacheValue),
    );
    expect(fcm.registrationCacheValue, isNot(sandbox.registrationCacheValue));
  });

  test('同一唤醒保留原ID，完成时只移除本轮邮箱覆盖的唤醒', () async {
    SharedPreferences.setMockInitialValues({});
    final first = 'a' * 64;
    final later = 'b' * 64;
    await ChatPushService.storeWake(first);
    await ChatPushService.storeWake(first);

    final service = ChatPushService();
    final snapshot = await service.pendingWakes();
    expect(snapshot, {first});
    expect(await service.pendingWakes(), snapshot);
    await ChatPushService.storeWake(later);
    await service.finishWakes(snapshot);
    expect(await service.pendingWakes(), {later});
    await service.dispose();
  });
}
