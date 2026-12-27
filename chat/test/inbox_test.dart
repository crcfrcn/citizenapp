import 'dart:async';
import 'dart:ui' as ui;

import 'package:citizen_chat/chat.dart';
import 'package:citizen_system/theme.dart';
import './runtime.dart';
import '../../system/test/language.dart';
import 'package:citizen_user/user.dart'
    show UserContact, UserContactService;
import 'package:citizen_user/user.dart' show DirectChatOpener;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart' as flyer;
import 'package:flutter_test/flutter_test.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证聊天气泡、会话列表和菜单的布局、控制器及订阅行为。 / Verify the layout, controller and subscription behavior of chat bubbles, session lists and menus.

void _registerChatViews() {
  testWidgets('连接点仅在挂载时按1至3循环且居中', (tester) async {
    await tester.pumpWidget(
      const TestLanguageApp(
        home: Scaffold(body: Center(child: ChatConnectionIndicator())),
      ),
    );
    for (var count = 1; count <= 3; count++) {
      for (var i = 0; i < 3; i++) {
        expect(
          tester
              .widget<Opacity>(find.byKey(ValueKey('chat-connection-dot-$i')))
              .opacity,
          i < count ? 1 : 0,
        );
      }
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(
      tester
          .widget<Opacity>(find.byKey(const ValueKey('chat-connection-dot-1')))
          .opacity,
      0,
    );
    await tester.pumpWidget(const TestLanguageApp(home: SizedBox.shrink()));
    expect(tester.binding.transientCallbackCount, 0);
  });

  final messages = <String, Message Function(String)>{
    '文字': (author) => Message.text(
      id: 'row',
      authorId: author,
      text: '一条需要换行的消息，用于核对头像与消息卡片共同布局。',
    ),
    '图片': (author) => Message.image(
      id: 'row',
      authorId: author,
      source: '',
      width: 300,
      height: 200,
    ),
    '视频': (author) => Message.video(
      id: 'row',
      authorId: author,
      source: '',
      width: 300,
      height: 200,
    ),
    '文件': (author) => Message.file(
      id: 'row',
      authorId: author,
      source: '',
      name: '较长的文件名称用于检查窄屏.txt',
      size: 1024,
    ),
    '语音': (author) => Message.audio(
      id: 'row',
      authorId: author,
      source: '',
      duration: const Duration(seconds: 12),
    ),
    '贴纸': (author) => Message.custom(
      id: 'row',
      authorId: author,
      metadata: {'pack_id': 'fluent3d', 'sticker_id': 'grinning_face'},
    ),
  };
  for (final scale in [1.0, 2.0]) {
    for (final mine in [false, true]) {
      for (final entry in messages.entries) {
        testWidgets(
          '${entry.key}共用消息外壳，${mine ? '右侧自己' : '左侧对方'}头像顶部对齐，大字$scale',
          (tester) async {
            tester.view.physicalSize = const Size(320, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final author = mine ? 'me' : 'peer';
            final controller = InMemoryChatController(
              messages: [entry.value(author)],
            );
            await tester.pumpWidget(
              TestLanguageApp(
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Scaffold(
                  body: ChatMessageListView(
                    currentUserId: 'me',
                    chatController: controller,
                    onMessageSend: (_) async {},
                    resolveUser: (id) async => User(id: id),
                    composerBuilder: (_) => const SizedBox(),
                    onDownloadAttachment: (_) async => null,
                    onMessagesChanged: () async {},
                    avatarBuilder: (_, id) => SizedBox(
                      key: ValueKey('avatar-$id'),
                      width: 32,
                      height: 32,
                      child: const ColoredBox(color: Colors.teal),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            final row = find.byKey(const ValueKey('chat-message-row-row'));
            expect(tester.widget(row), isA<flyer.ChatMessage>());
            final avatar = tester.getRect(
              find.byKey(ValueKey('avatar-$author')),
            );
            final content = tester.getRect(
              find.byKey(const ValueKey('chat-message-content-row')),
            );
            expect(avatar.top, closeTo(content.top, 0.1));
            final measuredGap =
                mine ? avatar.left - content.right : content.left - avatar.right;
            final tail = AppLayout.scaled(tester.element(row), entry.key == '文字' ? 6 : 0);
            final bodyGap = AppLayout.scaled(tester.element(row), 8);
            expect(measuredGap, closeTo(bodyGap - tail, 0.1));
            expect(measuredGap + tail, closeTo(bodyGap, 0.1));
            expect(avatar.left, greaterThanOrEqualTo(0));
            expect(content.left, greaterThanOrEqualTo(0));
            expect(avatar.right, lessThanOrEqualTo(320));
            expect(content.right, lessThanOrEqualTo(320));
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
            controller.dispose();
            await tester.pump();
          },
        );
      }
    }
  }

  testWidgets('真实贴纸消息气泡从assets包读取PNG，不依赖宿主同名资产', (tester) async {
    final controller = InMemoryChatController(
      messages: [
        Message.custom(
          id: 'sticker',
          authorId: 'peer',
          metadata: {'pack_id': 'fluent3d', 'sticker_id': 'grinning_face'},
        ),
      ],
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatMessageListView(
            currentUserId: 'local',
            chatController: controller,
            onMessageSend: (_) async {},
            resolveUser: (id) async => User(id: id),
            composerBuilder: (_) => const SizedBox.shrink(),
            onDownloadAttachment: (_) async => null,
            onMessagesChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pump();
    final image = tester.widget<Image>(
      find.byWidgetPredicate(
        (widget) => widget is Image && widget.image is AssetImage,
      ),
    );
    final provider = image.image as AssetImage;
    final key = await provider.obtainKey(ImageConfiguration.empty);
    expect(key.name, 'packages/citizen_assets/stickers/grinning_face.png');
    final bytes = await rootBundle.load(key.name);
    expect(bytes.lengthInBytes, greaterThan(24));
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  // 基准、宽屏视觉倍率和系统大字都须完整显示文案并保留真实菜单动作。 / The benchmark, wide-screen visual magnification and system capital characters must display the copywriting completely and retain the real menu action.
  for (final scenario in [
    (name: '基准', width: 411.0, scale: 1.0, textScale: 1.0),
    (name: '宽屏', width: 480.0, scale: 1.1, textScale: 1.0),
    (name: '大字', width: 300.0, scale: 1.0, textScale: 2.0),
  ]) {
    testWidgets('聊天菜单不溢出并保留动作：${scenario.name}', (tester) async {
      tester.view.physicalSize = Size(scenario.width, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const labels = ['扫一扫', '收付款', '发起聊天', '加好友'];
      int? selected;
      await tester.pumpWidget(
        TestLanguageApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scenario.textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: ChatSectionHeader<int>(
              onAction: (value) => selected = value,
              actions: [
                for (var i = 0; i < labels.length; i++)
                  ChatHeaderAction(
                    value: i,
                    label: labels[i],
                    icon: const Icon(Icons.chat),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('chat-add-button')));
      await tester.pumpAndSettle();
      for (final label in labels) {
        final text = find.text(label);
        final row = find.ancestor(of: text, matching: find.byType(InkWell));
        expect(row, findsOneWidget);
        final textRect = tester.getRect(text), rowRect = tester.getRect(row);
        expect(textRect.right, lessThanOrEqualTo(rowRect.right - 22 + 0.01));
        expect(textRect.top, greaterThanOrEqualTo(rowRect.top));
        expect(textRect.bottom, lessThanOrEqualTo(rowRect.bottom));
        expect(rowRect.left, greaterThanOrEqualTo(8));
        expect(rowRect.right, lessThanOrEqualTo(scenario.width - 8));
        expect(
          rowRect.height,
          greaterThanOrEqualTo(
            40 * AppLayout.visualScaleForSize(Size(scenario.width, 914)),
          ),
        );
        if (scenario.name == '基准') {
          expect(rowRect.height, closeTo(40, 0.01));
        }
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(labels.last));
      await tester.pumpAndSettle();
      expect(selected, labels.length - 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'conversation controller keeps one optimistic message until send completes',
    (tester) async {
      final sendGate = Completer<void>();
      final controller = ChatConversationController(
        conversationId: 'direct-a-b',
        currentUserId: 'a',
        loadSnapshot: () async =>
            (messages: <ChatStoredMessage>[], integrityFailureCount: 0),
        onSendText: (_) => sendGate.future,
        onSendMedia: null,
        onSendSticker: null,
        onSync: null,
        onStartRealtime: null,
        onDownloadAttachment: null,
        onResolveMediaPaths: null,
        onMarkRead: null,
        isVisible: () => true,
      );
      addTearDown(controller.dispose);
      controller.start();
      await tester.pump();

      final sending = controller.sendText('hello');
      await tester.pump();
      expect(controller.optimisticMessageCount, 1);

      sendGate.complete();
      await sending;
      expect(controller.optimisticMessageCount, 0);
    },
  );

  testWidgets(
    'conversation list controller creates only one realtime subscription',
    (tester) async {
      var starts = 0;
      var stops = 0;
      final runtime = _Runtime(
        onStart: ({required onNotice, onConnectionChanged}) async {
          starts += 1;
          return () async => stops += 1;
        },
      );
      final controller = ChatConversationListController(
        runtime: runtime,
        onCoordinate: () async {},
        onRefresh: (_) async => true,
      );
      controller.start(visible: true);
      controller.configureScope('account-a');
      controller.configureScope('account-a');
      await tester.pump();
      expect(starts, 1);

      controller.dispose();
      await tester.pump();
      expect(stops, 1);
    },
  );

  testWidgets('列表首次握手静默，真实失败后显示连接中并在恢复后清除', (tester) async {
    final attempt = Completer<void>();
    late Future<void> Function(bool) connection;
    var starts = 0;
    final runtime = _Runtime(
      onStart: ({required onNotice, onConnectionChanged}) async {
        starts++;
        connection = onConnectionChanged!;
        await attempt.future;
        return () async {};
      },
    );
    final c = ChatConversationListController(
      runtime: runtime,
      onCoordinate: () async {},
      onRefresh: (_) async => true,
    );
    c.start(visible: true);
    c.configureScope('account-a');
    c.configureScope('account-a');
    await tester.pump();
    expect(starts, 1);
    expect(c.connectionLabel, isNull);
    await connection(false);
    expect(c.connectionLabel, '连接中');
    attempt.complete();
    await tester.pump();
    expect(c.connectionLabel, '连接中');
    await connection(true);
    expect(c.connectionLabel, isNull);
    await connection(false);
    expect(c.connectionLabel, '连接中');
    c.dispose();
  });

  testWidgets('订阅等待后台重连但没有失败通知时列表保持静默', (tester) async {
    late Future<void> Function(bool) connection;
    final runtime = _Runtime(
      onStart: ({required onNotice, onConnectionChanged}) async {
        connection = onConnectionChanged!;
        return () async {};
      },
    );
    final c = ChatConversationListController(
      runtime: runtime,
      onCoordinate: () async {},
      onRefresh: (_) async => true,
    );
    c.start(visible: true);
    c.configureScope('account-a');
    await tester.pump();
    expect(c.connectionLabel, isNull);
    await connection(false);
    expect(c.connectionLabel, '连接中');
    await connection(true);
    expect(c.connectionLabel, isNull);
    c.dispose();
  });

  testWidgets('列表连接异常归连接中，切换身份后忽略旧连接的迟到状态', (tester) async {
    final first = Completer<void>();
    Future<void> Function(bool)? oldConnection;
    var starts = 0, oldStops = 0;
    final runtime = _Runtime(
      onStart: ({required onNotice, onConnectionChanged}) async {
        if (++starts == 1) {
          oldConnection = onConnectionChanged;
          await first.future;
          return () async {
            oldStops++;
          };
        }
        throw StateError('synthetic connection failure');
      },
    );
    final c = ChatConversationListController(
      runtime: runtime,
      onCoordinate: () async {},
      onRefresh: (_) async => true,
    );
    c.start(visible: true);
    c.configureScope('account-a');
    await tester.pump();
    c.configureScope('account-b');
    await tester.pump();
    expect(c.connectionLabel, '连接中');
    await oldConnection!(true);
    first.complete();
    await tester.pump();
    expect(c.connectionLabel, '连接中');
    expect(oldStops, 1);
    c.setVisible(false);
    expect(c.connectionLabel, isNull);
    c.dispose();
  });

  testWidgets('会话页连接失败静默且页面不发周期网络补发', (tester) async {
    Future<void> Function(bool)? connection;
    var syncs = 0;
    final c = ChatConversationController(
      conversationId: 'dm:a:b',
      currentUserId: 'a',
      loadSnapshot: () async =>
          (messages: <ChatStoredMessage>[], integrityFailureCount: 0),
      onSendText: (_) async {},
      onSendMedia: null,
      onSendSticker: null,
      onSync: () async {
        syncs++;
        return 0;
      },
      onStartRealtime: ({required onNotice, onConnectionChanged}) async {
        connection = onConnectionChanged;
        await connection?.call(false);
        return () async {};
      },
      onDownloadAttachment: null,
      onResolveMediaPaths: null,
      onMarkRead: null,
      isVisible: () => true,
    );
    c.start();
    await tester.pump();
    expect(c.loading, isFalse);
    await c.reloadMessages();
    await tester.pump(const Duration(seconds: 60));
    expect(c.loading, isFalse);
    expect(syncs, 0);
    await connection!.call(true);
    expect(c.loading, isFalse);
    c.dispose();
  });

  test('conversation timestamps use local calendar buckets', () {
    final now = DateTime(2026, 8, 30, 18);
    expect(
      chatConversationTime(DateTime(2026, 8, 30, 9, 5), now: now),
      '09:05',
    );
    expect(chatConversationTime(DateTime(2026, 8, 29, 9), now: now), '昨天');
  });

  testWidgets('conversation overview renders cards and unread badges', (
    tester,
  ) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatConversationOverview(
            header: const SizedBox(height: 20),
            onRefresh: () async {},
            onSearch: () {},
            items: [
              ChatConversationListItem(
                id: 'direct-a-b',
                title: 'Alice',
                subtitle: 'Hello',
                updatedAt: DateTime(2026, 8, 30, 9),
                unreadCount: 2,
                leading: const CircleAvatar(child: Text('A')),
                onTap: () {},
                onDelete: () async {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('chat-conversation-direct-a-b')),
      findsOneWidget,
    );
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('会话双向滑动、置顶切换、视频入口及滑到底动作', (tester) async {
    var pins = 0, deletes = 0, voices = 0, videos = 0;
    var pinned = false;
    Future<void> show() => tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatConversationOverview(
            header: const SizedBox(height: 20),
            onRefresh: () async {},
            onSearch: () {},
            items: [
              ChatConversationListItem(
                id: 'swipe',
                title: '滑动会话',
                subtitle: '消息',
                updatedAt: DateTime(2026),
                unreadCount: 1,
                leading: const CircleAvatar(),
                onTap: () {},
                onDelete: () async {
                  deletes++;
                },
                isPinned: pinned,
                onTogglePin: () async {
                  pins++;
                  pinned = !pinned;
                },
                onVoice: () {
                  voices++;
                },
                onVideo: () {
                  videos++;
                },
              ),
            ],
          ),
        ),
      ),
    );
    await show();
    final tile = find.byKey(const ValueKey('chat-conversation-swipe'));
    await tester.drag(tile, const Offset(-170, 0));
    await tester.pumpAndSettle();
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(deletes, 0);
    await tester.tap(find.text('置顶'));
    await tester.pumpAndSettle();
    expect(pins, 1);
    await show();
    await tester.drag(tile, const Offset(-170, 0));
    await tester.pumpAndSettle();
    expect(find.text('取消置顶'), findsOneWidget);
    await tester.tap(find.text('取消置顶'));
    await tester.pumpAndSettle();
    expect(pins, 2);
    await tester.drag(tile, const Offset(170, 0));
    await tester.pumpAndSettle();
    expect(find.text('语音'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    await tester.tap(find.text('视频'));
    await tester.pumpAndSettle();
    expect(videos, 1);
    expect(voices, 0);
    final width = tester.getSize(tile).width;
    await tester.drag(tile, Offset(width, 0));
    await tester.pumpAndSettle();
    expect(voices, 1);
    expect(deletes, 0);
    await tester.drag(tile, Offset(-width, 0));
    await tester.pumpAndSettle();
    expect(deletes, 1);
    // 删除回调不移除卡片（例如取消确认）时，应恢复到原位且仍可继续操作。 / When the card is not removed (such as canceling the confirmation) by deleting the callback, it should be restored to its original position and can still continue.
    expect(tile, findsOneWidget);
    expect(find.text('删除'), findsNothing);
    await tester.drag(tile, const Offset(170, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('语音'));
    await tester.pumpAndSettle();
    expect(voices, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('昵称和长群名右侧保留置顶图钉，未置顶不显示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final name in ['用户昵称', '这是一个很长很长需要省略但仍必须完整显示置顶标志的群聊名称']) {
      for (final pinned in [true, false]) {
        await tester.pumpWidget(
          TestLanguageApp(
            home: Scaffold(
              body: ChatConversationOverview(
                header: const SizedBox(),
                onRefresh: () async {},
                onSearch: () {},
                items: [
                  ChatConversationListItem(
                    id: 'pin-label',
                    title: name,
                    subtitle: '消息',
                    updatedAt: DateTime(2026),
                    unreadCount: 1,
                    leading: const CircleAvatar(),
                    onTap: () {},
                    onDelete: () async {},
                    isPinned: pinned,
                  ),
                ],
              ),
            ),
          ),
        );
        final marker = find.byKey(const ValueKey('chat-pinned-pin-label'));
        expect(marker, pinned ? findsOneWidget : findsNothing);
        if (pinned) {
          final title = tester.getRect(find.text(name));
          final icon = tester.getRect(marker);
          expect(icon.left, greaterThan(title.right));
          expect(icon.center.dy, closeTo(title.center.dy, .5));
          expect(icon.right, lessThan(320));
          expect(find.byTooltip('已置顶'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('左右滑动后按钮底色填满卡片上下圆角接缝', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const captureKey = ValueKey('swipe-capture');
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: RepaintBoundary(
            key: captureKey,
            child: ChatConversationOverview(
              header: const SizedBox(height: 20),
              onRefresh: () async {},
              onSearch: () {},
              items: [
                ChatConversationListItem(
                  id: 'seam',
                  title: '圆角衔接',
                  subtitle: '消息',
                  updatedAt: DateTime(2026),
                  unreadCount: 0,
                  leading: const CircleAvatar(),
                  onTap: () {},
                  onDelete: () async {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final tile = find.byKey(const ValueKey('chat-conversation-seam'));
    final context = tester.element(tile);
    final radius = AppLayout.scaled(context, 12);
    final card = find
        .ancestor(of: find.text('圆角衔接'), matching: find.byType(DecoratedBox))
        .first;
    for (final left in [true, false]) {
      await tester.drag(tile, Offset(left ? -170 : 170, 0));
      await tester.pumpAndSettle();
      final cardRect = tester.getRect(card);
      final capture = tester.getRect(find.byKey(captureKey));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(captureKey),
      );
      final image = (await tester.runAsync(
        () => boundary.toImage(pixelRatio: 1),
      ))!;
      final bytes = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      final x =
          (left ? cardRect.right - radius / 4 : cardRect.left + radius / 4) -
          capture.left;
      final expected = left ? Colors.orange.shade700 : Colors.blue.shade600;
      for (final y in [cardRect.top + 2, cardRect.bottom - 3]) {
        final offset =
            (((y - capture.top).floor() * image.width) + x.floor()) * 4;
        final actual = Color.fromARGB(
          bytes.getUint8(offset + 3),
          bytes.getUint8(offset),
          bytes.getUint8(offset + 1),
          bytes.getUint8(offset + 2),
        );
        // 圆弧抗锯齿允许两个色阶误差，空白接缝与按钮底色的差异远大于此值。 / Arc anti-aliasing allows two color scale errors, and the difference between the blank seam and the button background color is much greater than this value.
        expect(actual.r, closeTo(expected.r, 2 / 255), reason: '接缝红色通道');
        expect(actual.g, closeTo(expected.g, 2 / 255), reason: '接缝绿色通道');
        expect(actual.b, closeTo(expected.b, 2 / 255), reason: '接缝蓝色通道');
        expect(actual.a, 1);
      }
      image.dispose();
      await tester.tapAt(cardRect.intersect(tester.getRect(tile)).center);
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除确认未完成时不重复触发，取消后短滑可收回', (tester) async {
    final confirmation = Completer<void>();
    var deletes = 0;
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ChatConversationOverview(
            header: const SizedBox(height: 20),
            onRefresh: () async {},
            onSearch: () {},
            items: [
              ChatConversationListItem(
                id: 'confirm',
                title: '会话',
                subtitle: '消息',
                updatedAt: DateTime(2026),
                unreadCount: 0,
                leading: const CircleAvatar(),
                onTap: () {},
                onDelete: () async {
                  deletes++;
                  await confirmation.future;
                },
              ),
            ],
          ),
        ),
      ),
    );
    final tile = find.byKey(const ValueKey('chat-conversation-confirm'));
    final width = tester.getSize(tile).width;
    await tester.drag(tile, Offset(-width, 0));
    await tester.pumpAndSettle();
    expect(deletes, 1);
    await tester.drag(tile, Offset(-width, 0));
    await tester.pumpAndSettle();
    expect(deletes, 1);
    confirmation.complete();
    await tester.pumpAndSettle();
    await tester.drag(tile, const Offset(-25, 0));
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsNothing);
    expect(tile, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search view renders injected sections', (tester) async {
    final controller = TextEditingController(text: 'hello');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatSearchView(
          controller: controller,
          query: 'hello',
          onQueryChanged: (_) {},
          onClear: () {},
          sections: [
            ChatSearchSection(
              title: '聊天记录',
              items: [
                ChatSearchItem(
                  key: const ValueKey('result-1'),
                  leading: const Icon(Icons.chat_bubble_outline),
                  title: 'hello',
                  onTap: () {},
                ),
              ],
            ),
          ],
        ),
      ),
    );

    expect(find.text('聊天记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('result-1')), findsOneWidget);
  });

  testWidgets('发起聊天直接嵌入通讯录列表组件', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var toggled = false;
    final contacts = TextButton(
      onPressed: () => toggled = true,
      child: const Text('原通讯录行'),
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatCreateView(
          nameController: controller,
          contacts: contacts,
          selectedCount: 0,
          canCreate: false,
          onCreate: () {},
        ),
      ),
    );
    expect(find.byWidget(contacts), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('原通讯录行'));
    expect(toggled, isTrue);
  });
}

typedef _RealtimeStart =
    Future<Future<void> Function()?> Function({
      required Future<void> Function() onNotice,
      Future<void> Function(bool ready)? onConnectionChanged,
    });

class _Runtime extends TestChatRuntime {
  _Runtime({required this.onStart}) : super(host: _Host());

  final _RealtimeStart onStart;

  @override
  Future<int> retryOutgoing({
    String? recipientUserId,
    String? conversationId,
  }) async => 0;

  @override
  Future<Future<void> Function()?> startRealtimeSync({
    required Future<void> Function() onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) => onStart(onNotice: onNotice, onConnectionChanged: onConnectionChanged);
}

class _Host implements ChatRuntimeFixture {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// 验证私聊路由复用唯一SDK会话标识规则。 / Verify the unique SDK session identification rules for the reuse of private chat routing.

void _registerRoutes() {
  test('私聊路由使用 SDK 唯一会话标识规则', () {
    expect(
      ChatRuntime.directConversationId('user-b', 'user-a'),
      ChatRuntime.directConversationId('user-a', 'user-b'),
    );
  });
}

void _runConversationList() {
  group("conversation/chat_views_test", _registerChatViews);
  group("conversation/routes_test", _registerRoutes);
}

// 验证三类本地搜索、空查询及CID切换的迟到结果隔离。 / Verify the late result isolation of three types of local search, empty query and CID switching.

// 验证三类本地搜索、空查询及CID切换的迟到结果隔离。 / Verify the late result isolation of three types of local search, empty query and CID switching.

/// 聊天搜索页验证：一个输入框、三段结果（会话 / 联系人 / 聊天记录）。 / Chat search page verification: one input box, three results (session / contact / chat record).
///
/// 输入框 autofocus 会让光标动画长驻，`pumpAndSettle` 必超时， / The input box autofocus will make the cursor animation stay for a long time, and `pumpAndSettle` must time out,
/// 因此全程用固定次数 `pump` 推进异步链。 / Therefore, the asynchronous chain is promoted with a fixed number of 'pump' throughout the whole process.
const _accountId =
    '0x1111111111111111111111111111111111111111111111111111111111111111';
const _ownerUserId = 'CN220-CTZN2-100000001-2026';
const _peerUserId = 'CN220-CTZN2-100000002-2026';

final _dmPreview = ChatConversationPreview(
  conversationId: 'dm:me:peer',
  title: '张三',
  peerUserId: _peerUserId,
  lastMessage: '明天见',
  lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(20),
  unreadCount: 0,
);

final _groupPreview = ChatConversationPreview(
  conversationId: 'grp:me:1',
  title: '张家村议事群',
  peerUserId: '',
  lastMessage: '资料已上传',
  lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(10),
  unreadCount: 0,
  conversationKind: 'group',
);

const _contact = UserContact(
  cidNumber: _peerUserId,
  chainId: 'citizenchain-cn',
  genesisHash:
      '0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd',
  contactRemark: '张三',
  changeVersion: 2,
);

final _message = ChatStoredMessage(
  messageId: 'env-1',
  conversationId: 'dm:me:peer',
  direction: 'incoming',
  senderUserId: _peerUserId,
  recipientUserId: _ownerUserId,
  messageKind: ChatMessageKind.text,
  deliveryState: ChatMessageDeliveryState.sent,
  createdAtMillis: 30,
  plaintext: ChatPayloadCodec.encode(ChatContent.text('张三说的那份材料')),
);

class _FakeChatStore extends ChatStore {
  _FakeChatStore({
    this.conversations = const <ChatConversationPreview>[],
    this.messages = const <ChatStoredMessage>[],
  });

  final List<ChatConversationPreview> conversations;
  final List<ChatStoredMessage> messages;

  /// 记录每次真正落到 store 的关键词，用于断言空关键词不触发检索。 / Record the keywords that really fall into the store every time, and use the empty keywords for assertions do not trigger the search.
  final List<String> searchedKeywords = <String>[];

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) async => conversations;

  @override
  Future<List<ChatStoredMessage>> searchMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String keyword,
    int limit = 50,
  }) async {
    searchedKeywords.add(keyword);
    final needle = keyword.toLowerCase();
    return messages
        .where((item) {
          try {
            return ChatPayloadCodec.decode(
              item.plaintext ?? '',
            ).summary.toLowerCase().contains(needle);
          } on FormatException {
            return false;
          }
        })
        .toList(growable: false);
  }
}

class _PendingSearchStore extends _FakeChatStore {
  final Completer<List<ChatConversationPreview>> completer =
      Completer<List<ChatConversationPreview>>();

  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) => completer.future;
}

class _FakeContacts implements UserContactService {
  _FakeContacts(this.contacts);

  final List<UserContact> contacts;

  @override
  Future<List<UserContact>> getContacts() async => contacts;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _runConversationSearch() {
  Future<_FakeChatStore> pumpPage(
    WidgetTester tester, {
    List<ChatConversationPreview> conversations =
        const <ChatConversationPreview>[],
    List<ChatStoredMessage> messages = const <ChatStoredMessage>[],
    List<UserContact> contacts = const <UserContact>[],
    DirectChatOpener? directChatOpener,
    GroupChatOpener? groupChatOpener,
  }) async {
    final store = _FakeChatStore(
      conversations: conversations,
      messages: messages,
    );
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatSearchPage(
          store: store,
          contactService: _FakeContacts(contacts),
          cidNumber: _ownerUserId,
          accountId: _accountId,
          directChatOpener: directChatOpener,
          groupChatOpener: groupChatOpener,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return store;
  }

  Future<void> search(WidgetTester tester, String keyword) async {
    await tester.enterText(
      find.byKey(const ValueKey('chat-search-input')),
      keyword,
    );
    await tester.pump();
    await tester.pump();
  }

  Widget scoped(_ScopedSearchStore store, String cid) => TestLanguageApp(
    home: ChatSearchPage(
      key: const ValueKey('search-scope'),
      cidNumber: cid,
      accountId: cid == _ownerUserId ? _accountId : '0x${'44' * 32}',
      store: store,
      contactService: _FakeContacts(const []),
    ),
  );
  const other = 'CN220-CTZN2-100000009-2026';
  testWidgets('切CID后旧会话读取不能进入新搜索页', (tester) async {
    final held = Completer<List<ChatConversationPreview>>(),
        store = _ScopedSearchStore();
    store.onRead = (cid) => cid == _ownerUserId
        ? held.future
        : Future.value([
            ChatConversationPreview(
              conversationId: 'new-conversation',
              title: '新身份会话',
              peerUserId: _peerUserId,
              lastMessage: '',
              lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(1),
              unreadCount: 0,
            ),
          ]);
    await tester.pumpWidget(scoped(store, _ownerUserId));
    await tester.pump();
    await tester.pumpWidget(scoped(store, other));
    await tester.pump();
    await tester.pump();
    await search(tester, '新身份');
    expect(find.text('新身份会话'), findsOneWidget);
    held.complete([_dmPreview]);
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份会话'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('切CID后旧消息命中不能覆盖新CID搜索结果', (tester) async {
    final held = Completer<List<ChatStoredMessage>>(),
        store = _ScopedSearchStore();
    store.onRead = (_) async => [];
    store.onSearch = (cid) => cid == _ownerUserId
        ? held.future
        : Future.value([
            ChatStoredMessage(
              messageId: 'new-message',
              conversationId: 'new-conversation',
              direction: 'incoming',
              senderUserId: _peerUserId,
              recipientUserId: other,
              messageKind: ChatMessageKind.text,
              deliveryState: ChatMessageDeliveryState.receivedByDevice,
              createdAtMillis: 1,
              plaintext: ChatPayloadCodec.encode(ChatContent.text('新身份命中')),
            ),
          ]);
    await tester.pumpWidget(scoped(store, _ownerUserId));
    await tester.pump();
    await tester.pump();
    await search(tester, '身份');
    await tester.pumpWidget(scoped(store, other));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份命中'), findsOneWidget);
    held.complete([_message]);
    await tester.pump();
    await tester.pump();
    expect(find.text('新身份命中'), findsOneWidget);
    expect(find.text('张三说的那份材料'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('本地搜索数据未返回时直接显示输入框与提示', (tester) async {
    final store = _PendingSearchStore();
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatSearchPage(
          store: store,
          contactService: _FakeContacts(const <UserContact>[]),
          cidNumber: _ownerUserId,
          accountId: _accountId,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('搜索'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-search-input')), findsOneWidget);
    expect(find.text('输入关键词，搜索会话、联系人与聊天记录'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-search-progress')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    store.completer.complete(const <ChatConversationPreview>[]);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('chat-search-progress')), findsNothing);
  });

  testWidgets('空关键词只显示提示且不触发聊天记录检索', (tester) async {
    final store = await pumpPage(
      tester,
      conversations: [_dmPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    expect(find.text('输入关键词，搜索会话、联系人与聊天记录'), findsOneWidget);
    expect(find.text('会话'), findsNothing);
    expect(store.searchedKeywords, isEmpty);
  });

  testWidgets('一个关键词分三段命中会话、联系人与聊天记录', (tester) async {
    await pumpPage(
      tester,
      conversations: [_dmPreview, _groupPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    await search(tester, '张');

    expect(find.text('会话'), findsOneWidget);
    expect(find.text('联系人'), findsOneWidget);
    expect(find.text('聊天记录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('search-conversation-dm:me:peer')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-conversation-grp:me:1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('search-contact-$_peerUserId')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('search-message-env-1')), findsOneWidget);
    expect(find.text('张三说的那份材料'), findsOneWidget);
  });

  testWidgets('搜索大小写不敏感', (tester) async {
    await pumpPage(
      tester,
      conversations: [
        _dmPreview,
        ChatConversationPreview(
          conversationId: 'dm:me:bob',
          title: 'Bob',
          peerUserId: _peerUserId,
          lastMessage: 'hello',
          lastUpdatedAt: DateTime.fromMillisecondsSinceEpoch(5),
          unreadCount: 0,
        ),
      ],
    );

    await search(tester, 'bob');

    expect(
      find.byKey(const ValueKey('search-conversation-dm:me:bob')),
      findsOneWidget,
    );
  });

  testWidgets('点单聊会话走统一私聊收口，点群聊会话走群聊收口', (tester) async {
    String? openedPeer;
    String? openedGroupId;
    await pumpPage(
      tester,
      conversations: [_dmPreview, _groupPreview],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
      },
      groupChatOpener: (context, {required groupId, required title}) async {
        openedGroupId = groupId;
      },
    );

    await search(tester, '张');

    await tester.tap(
      find.byKey(const ValueKey('search-conversation-dm:me:peer')),
    );
    await tester.pump();
    expect(openedPeer, _peerUserId);

    await tester.tap(
      find.byKey(const ValueKey('search-conversation-grp:me:1')),
    );
    await tester.pump();
    expect(openedGroupId, 'grp:me:1');
  });

  testWidgets('点联系人结果打开与其的一对一聊天', (tester) async {
    String? openedPeer;
    String? openedTitle;
    await pumpPage(
      tester,
      contacts: const [_contact],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
        openedTitle = title;
      },
    );

    await search(tester, '张');
    await tester.tap(find.byKey(const ValueKey('search-contact-$_peerUserId')));
    await tester.pump();

    expect(openedPeer, _peerUserId);
    expect(openedTitle, '张三');
  });

  testWidgets('点聊天记录结果打开消息所在会话', (tester) async {
    String? openedPeer;
    await pumpPage(
      tester,
      conversations: [_dmPreview],
      messages: [_message],
      directChatOpener: (context, {required peerUserId, required title}) async {
        openedPeer = peerUserId;
      },
    );

    await search(tester, '材料');
    await tester.tap(find.byKey(const ValueKey('search-message-env-1')));
    await tester.pump();

    expect(openedPeer, _peerUserId);
  });

  testWidgets('三段都没命中时显示空态', (tester) async {
    await pumpPage(
      tester,
      conversations: [_dmPreview],
      contacts: const [_contact],
      messages: [_message],
    );

    await search(tester, 'zzz不存在');

    expect(find.text('没有找到相关内容'), findsOneWidget);
    expect(find.text('会话'), findsNothing);
  });
}

class _ScopedSearchStore extends _FakeChatStore {
  Future<List<ChatConversationPreview>> Function(String)? onRead;
  Future<List<ChatStoredMessage>> Function(String)? onSearch;
  @override
  Future<List<ChatConversationPreview>> readConversationPreviews({
    required String ownerUserId,
    required String currentAccountId,
  }) => onRead!(ownerUserId);
  @override
  Future<List<ChatStoredMessage>> searchMessages({
    required String ownerUserId,
    required String currentAccountId,
    required String keyword,
    int limit = 50,
  }) => onSearch?.call(ownerUserId) ?? Future.value([]);
}

void main() {
  group('conversation list', _runConversationList);
  group('conversation search', _runConversationSearch);
}
