import 'dart:async';
import 'dart:io';

import 'package:citizen_chat/chat.dart';
import './runtime.dart';
import '../../system/test/language.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_chat_ui/flutter_chat_ui.dart' show ScrollToBottom;

// 验证完整会话输入、发送及附件预检和媒体交互的运行时边界。 / Verify the runtime boundaries of complete session input, sending and attachment pre-checking and media interaction.


void _runConversationPage() {
  test('完整会话页直接持有唯一聊天运行时', () {
    final page = ChatConversationPage(
      runtime: TestChatRuntime(host: _Host()),
      conversationId: 'conversation',
      currentUserId: 'owner',
      accountId: '0x${'1' * 64}',
      peerUserId: 'peer',
      title: 'Peer',
    );

    expect(page.conversationId, 'conversation');
    expect(page.currentUserId, 'owner');
    expect(page.runtime, isA<ChatRuntime>());
  });
  Future<void> page(
    WidgetTester tester,
    _PageRuntime runtime, {
    Future<void> Function(String)? prepare,
    Future<ChatMediaDraft?> Function()? pick,
    String account = 'account',
    String peer = 'peer',
    String? contactRemark,
    ChatMediaLimits limits = const TestChatMediaLimits(),
    Future<Object?> Function(MethodCall)? recorder,
  }) async {
    runtime.prepare = prepare;
    runtime.limits = limits;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.record/messages'),
          recorder ?? (_) async => null,
        );
    await tester.pumpWidget(
      TestLanguageApp(
        home: ChatConversationPage(
          runtime: runtime,
          conversationId: 'conversation',
          currentUserId: 'owner',
          accountId: account,
          peerUserId: peer,
          title: 'Peer',
          contactRemark: contactRemark,
          pickMedia: pick,
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('聊天标题保留头像和备注昵称，省去个人 CID 行', (tester) async {
    const peer = 'CN220-CTZN2-100000001-2026';
    await page(tester, _PageRuntime(), peer: peer, contactRemark: '本机备注');
    final header = find.byKey(const ValueKey('chat-peer-profile-entry'));
    expect(find.descendant(of: header, matching: find.text('本机备注（Peer）')), findsOneWidget);
    expect(find.descendant(of: header, matching: find.textContaining(peer)), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('晚到历史从最新消息布局，只有向上翻才显示返回按钮', (tester) async {
    final pending = Completer<void>();
    final runtime = _PageRuntime(messages: List.generate(50, (index) => ChatStoredMessage(
      messageId: 'msg-$index', conversationId: 'conversation',
      direction: 'incoming', senderUserId: 'peer', recipientUserId: 'owner',
      messageKind: ChatMessageKind.text,
      deliveryState: ChatMessageDeliveryState.receivedByDevice,
      createdAtMillis: 1000 + index * 1000,
      plaintext: ChatPayloadCodec.encode(ChatContent.text('历史消息 $index')),
    )));
    (runtime.store as _PageStore).beforeRead = pending.future;
    await page(tester, runtime);
    expect(find.byType(ScrollToBottom), findsNothing);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('历史消息 49').hitTestable(), findsOneWidget);
    expect(find.byType(ScrollToBottom), findsNothing);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 350));
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.keyboard_arrow_down).hitTestable(), findsOneWidget);
    expect(find.text('历史消息 49').hitTestable(), findsNothing);
    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pumpAndSettle();
    expect(find.byType(ScrollToBottom), findsNothing);
    expect(find.text('历史消息 49').hitTestable(), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('文件卡片一次点击把已核验路径交给文件查看器', (tester) async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const downloaded = ChatDownloadedAttachment(
      attachmentId: 'cached-file',
      fileName: 'sample.pdf',
      contentType: 'application/pdf',
      clearByteSize: 48,
      filePath: '/cache/sample.pdf',
    );
    final control = ChatPayloadCodec.encode(ChatContent.media(
      kind: ChatMessageKind.file,
      attachmentId: downloaded.attachmentId,
      fileName: downloaded.fileName,
      mime: downloaded.contentType,
      byteSize: downloaded.clearByteSize,
      attachmentChatEpoch: 1,
      attachmentGroupId: 'attachment:CID-A:${'11' * 32}:cached-file',
      attachmentWelcome: 'AQID',
      attachmentMemberIdentities: ['CID-A:${'11' * 32}', 'CID-B:${'22' * 32}'],
      senderIdentity: 'CID-A:${'11' * 32}',
      attachmentChunkCount: 1,
      plainSha256: '00' * 32,
      cipherByteSize: 560,
      cipherSha256: '11' * 32,
    ));
    final stored = ChatStoredMessage(
      messageId: 'file-message', conversationId: 'conversation',
      direction: 'incoming', senderUserId: 'peer', recipientUserId: 'owner',
      messageKind: ChatMessageKind.file,
      deliveryState: ChatMessageDeliveryState.receivedByDevice,
      createdAtMillis: 1, plaintext: control,
    );
    var verified = 0;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(verified, 1);
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final runtime = _PageRuntime(messages: [stored])
      ..download = (value) async {
        expect(value, control);
        verified++;
        return downloaded;
      };
    await page(tester, runtime);
    await tester.pumpAndSettle();
    await tester.tap(find.text('sample.pdf'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'openFile');
    expect(calls.single.arguments, {
      'path': downloaded.filePath, 'mime': downloaded.contentType,
    });
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }, variant: const TargetPlatformVariant({
    TargetPlatform.iOS, TargetPlatform.android,
  }));

  Future<void> gallery(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('chat-actions-toggle')));
    await tester.pump();
    await tester.tap(find.text('相册'));
    await tester.pump();
  }

  testWidgets('聊天菜单不显示开发诊断入口', (tester) async {
    chatMessageTrace('private-message-fixture', 'gate_entered', 'fixture_error');
    await page(tester, _PageRuntime());
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('本机聊天耗时'), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.iOS, TargetPlatform.android,
  }));

  for (final cached in [false, true]) {
    testWidgets(
      '视频正文不变时首次点击播放，再次点击只读缓存（${cached ? '已有缓存' : '首次下载'}）',
      (tester) async {
        final control = ChatPayloadCodec.encode(
          ChatContent.media(
            kind: ChatMessageKind.video,
            attachmentId: 'video-fixture',
            fileName: 'clip.mp4',
            mime: 'video/mp4',
            byteSize: 8192,
            attachmentChatEpoch: 1,
            attachmentGroupId: 'attachment:CID-A:${'11' * 32}:video-fixture',
            attachmentWelcome: 'AQID',
            attachmentMemberIdentities: [
              'CID-A:${'11' * 32}',
              'CID-B:${'22' * 32}',
            ],
            senderIdentity: 'CID-A:${'11' * 32}',
            attachmentChunkCount: 1,
            plainSha256: '00' * 32,
            cipherByteSize: 8704,
            cipherSha256: '11' * 32,
            width: 640,
            height: 360,
            durationMs: 2000,
          ),
        );
        final stored = ChatStoredMessage(
          messageId: 'video-message',
          conversationId: 'conversation',
          direction: 'incoming',
          senderUserId: 'peer',
          recipientUserId: 'owner',
          messageKind: ChatMessageKind.video,
          deliveryState: ChatMessageDeliveryState.receivedByDevice,
          createdAtMillis: 1,
          plaintext: control,
        );
        const downloaded = ChatDownloadedAttachment(
          attachmentId: 'video-fixture',
          fileName: 'clip.mp4',
          contentType: 'video/mp4',
          clearByteSize: 8192,
          filePath: '/cache/clip.mp4',
        );
        var downloads = 0;
        final runtime = _PageRuntime(messages: [stored])
          ..download = (value) async {
            expect(value, control);
            downloads++;
            return downloaded;
          };
        await page(tester, runtime);
        await tester.pumpAndSettle();
        final icon = find.byIcon(Icons.play_circle_fill_rounded);
        expect(icon, findsOneWidget);
        expect(find.text('[视频]'), findsOneWidget);
        if (cached) runtime.cachedVideoPath = downloaded.filePath;
        await tester.tap(icon);
        await tester.pumpAndSettle();
        expect(
          tester.widget<VideoPlayerPage>(find.byType(VideoPlayerPage)).filePath,
          downloaded.filePath,
        );
        expect(downloads, cached ? 0 : 1);
        Navigator.of(tester.element(find.byType(VideoPlayerPage))).pop();
        await tester.pumpAndSettle();
        expect(find.text('[视频]'), findsNothing);
        await tester.tap(icon);
        await tester.pumpAndSettle();
        expect(find.byType(VideoPlayerPage), findsOneWidget);
        expect(downloads, cached ? 0 : 1);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
      }),
    );
  }

  testWidgets(
    '语音正文不变时一次点击应用本机路径并播放',
    (tester) async {
      const path = '/cache/voice.m4a';
      final control = ChatPayloadCodec.encode(
        ChatContent.media(
          kind: ChatMessageKind.audio,
          attachmentId: 'voice-fixture',
          fileName: 'voice.m4a',
          mime: 'audio/mp4',
          byteSize: 48,
          attachmentChatEpoch: 1,
          attachmentGroupId: 'attachment:CID-A:${'11' * 32}:voice-fixture',
          attachmentWelcome: 'AQID',
          attachmentMemberIdentities: [
            'CID-A:${'11' * 32}',
            'CID-B:${'22' * 32}',
          ],
          senderIdentity: 'CID-A:${'11' * 32}',
          attachmentChunkCount: 1,
          plainSha256: '00' * 32,
          cipherByteSize: 1024,
          cipherSha256: '11' * 32,
          durationMs: 1000,
        ),
      );
      final row = ChatStoredMessage(
        messageId: 'voice-message',
        conversationId: 'conversation',
        direction: 'incoming',
        senderUserId: 'peer',
        recipientUserId: 'owner',
        messageKind: ChatMessageKind.audio,
        deliveryState: ChatMessageDeliveryState.receivedByDevice,
        createdAtMillis: 1,
        plaintext: control,
      );
      var resolves = 0;
      final runtime = _PageRuntime(messages: [row])
        ..download = (value) async {
          expect(value, control);
          resolves++;
          return const ChatDownloadedAttachment(
            attachmentId: 'voice-fixture',
            fileName: 'voice.m4a',
            contentType: 'audio/mp4',
            clearByteSize: 48,
            filePath: path,
          );
        };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const main = MethodChannel('com.ryanheise.just_audio.methods');
      var plays = 0;
      final audioMethods = <String>[];
      messenger.setMockMethodCallHandler(main, (call) async {
        audioMethods.add('main.${call.method}');
        if (call.method == 'init') {
          final id = (call.arguments as Map<Object?, Object?>)['id'];
          final channel = MethodChannel('${main.name}.$id');
          final events = EventChannel('com.ryanheise.just_audio.events.$id');
          final data = EventChannel('com.ryanheise.just_audio.data.$id');
          MockStreamHandlerEventSink? playback;
          messenger.setMockStreamHandler(
            events,
            MockStreamHandler.inline(
              onListen: (_, sink) {
                playback = sink;
              },
            ),
          );
          messenger.setMockStreamHandler(
            data,
            MockStreamHandler.inline(onListen: (_, __) {}),
          );
          messenger.setMockMethodCallHandler(channel, (method) async {
            audioMethods.add(method.method);
            if (method.method == 'load') {
              expect(method.arguments.toString(), contains('file://$path'));
              playback!.success({
                'processingState': 3,
                'updateTime': DateTime.now().millisecondsSinceEpoch,
                'updatePosition': 0,
                'bufferedPosition': 1000000,
                'duration': 1000000,
                'currentIndex': 0,
              });
              return {'duration': 1000000};
            }
            if (method.method == 'play') {
              plays++;
            }
            return <String, Object>{};
          });
          addTearDown(() {
            messenger.setMockMethodCallHandler(channel, null);
            messenger.setMockStreamHandler(events, null);
            messenger.setMockStreamHandler(data, null);
          });
        }
        return <String, Object>{};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(main, null));
      await page(tester, runtime);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      final playerState = tester.state(find.byType(VoiceMessagePlayer));
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('chat-audio-voice-message')),
        );
      });
      for (var i = 0; i < 30 && plays == 0; i++) {
        await tester.pump(const Duration(milliseconds: 25));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(
        tester
            .widget<VoiceMessagePlayer>(find.byType(VoiceMessagePlayer))
            .message
            .source,
        path,
      );
      expect(tester.state(find.byType(VoiceMessagePlayer)), same(playerState));
      expect(plays, 1, reason: audioMethods.join(', '));
      expect(resolves, 1);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('会话缓存未就绪仍始终显示输入框且没有提示', (tester) async {
    await page(tester, _PageRuntime());
    expect(find.byType(ComposerBar), findsOneWidget);
    expect(find.text('当前公民身份或会话尚未就绪，请稍后重试'), findsNothing);
    expect(find.text('连接中'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
  testWidgets('真实发送拒绝仍经过Runtime且窗口无提示、输入框保留', (tester) async {
    final runtime = _PageRuntime()..rejectText = true;
    await page(tester, runtime);
    tester.widget<ComposerBar>(find.byType(ComposerBar)).onSendText('受保护消息');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(runtime.texts, 1);
    expect(find.byType(ComposerBar), findsOneWidget);
    expect(find.text('synthetic_auth_rejected'), findsNothing);
    expect(find.text('连接中'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets('打开页面和文字发送不调用附件准备', (tester) async {
    final runtime = _PageRuntime();
    var checks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) async {
        checks++;
      },
    );
    expect(checks, 0);
    tester.widget<ComposerBar>(find.byType(ComposerBar)).onSendText('text');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(runtime.texts, 1);
    expect(checks, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets('附件先等待宿主，再选取并发送；发送前再次复核', (tester) async {
    final runtime = _PageRuntime(), gate = Completer<void>();
    var checks = 0, picks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) {
        checks++;
        return gate.future;
      },
      pick: () async {
        picks++;
        return draft;
      },
    );
    await gallery(tester);
    expect(checks, 1);
    expect(picks, 0);
    expect(runtime.media, 0);
    gate.complete();
    await tester.pumpAndSettle();
    expect(picks, 1);
    expect(checks, 2);
    expect(runtime.media, 1);
  });
  testWidgets('宿主拒绝时不选取或发送附件', (tester) async {
    final runtime = _PageRuntime();
    var picks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) async {
        throw StateError('denied');
      },
      pick: () async {
        picks++;
        return draft;
      },
    );
    await gallery(tester);
    await tester.pumpAndSettle();
    expect(picks, 0);
    expect(runtime.media, 0);
    expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
  });
  testWidgets('长时间选取后宿主失效，发送前复核拒绝', (tester) async {
    final runtime = _PageRuntime();
    var checks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) async {
        if (++checks == 2) {
          throw StateError('expired');
        }
      },
      pick: () async => draft,
    );
    await gallery(tester);
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(runtime.media, 0);
    expect(find.text('聊天暂时无法使用，请稍后重试'), findsNothing);
  });
  testWidgets('附件准备期间页面退出，迟到结果不继续选取', (tester) async {
    final runtime = _PageRuntime(), gate = Completer<void>();
    var picks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) => gate.future,
      pick: () async {
        picks++;
        return draft;
      },
    );
    await gallery(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await tester.pump();
    expect(picks, 0);
    expect(runtime.media, 0);
  });
  testWidgets('准备期间切换账户，旧动作不继续选取', (tester) async {
    final runtime = _PageRuntime(), gate = Completer<void>();
    var picks = 0;
    await page(
      tester,
      runtime,
      prepare: (_) => gate.future,
      pick: () async {
        picks++;
        return draft;
      },
    );
    await gallery(tester);
    await page(
      tester,
      runtime,
      account: 'other-account',
      prepare: (_) async {},
    );
    gate.complete();
    await tester.pumpAndSettle();
    expect(picks, 0);
    expect(runtime.media, 0);
  });
  testWidgets('录音启动先等待宿主，拒绝时不请求麦克风', (tester) async {
    final runtime = _PageRuntime(), gate = Completer<void>();
    var permissions = 0;
    await page(
      tester,
      runtime,
      prepare: (_) => gate.future,
      recorder: (call) async {
        if (call.method == 'hasPermission') {
          permissions++;
        }
        return null;
      },
    );
    tester.widget<ComposerBar>(find.byType(ComposerBar)).onVoicePressStart();
    await tester.pump();
    expect(permissions, 0);
    gate.completeError(StateError('voice-denied'));
    await tester.pumpAndSettle();
    expect(permissions, 0);
    expect(runtime.media, 0);
  });
  testWidgets('录音完成后重新授权，过期拒绝且删除临时文件', (tester) async {
    final runtime = _PageRuntime();
    var checks = 0;
    String? recorded;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => Directory.systemTemp.path,
        );
    await page(
      tester,
      runtime,
      prepare: (_) async {
        if (++checks == 2) {
          throw StateError('voice-expired');
        }
      },
      recorder: (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['recorderId'];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                MethodChannel('com.llfbandit.record/events/$id'),
                (_) async => null,
              );
        }
        if (call.method == 'hasPermission') {
          return true;
        }
        if (call.method == 'start') {
          recorded = (call.arguments as Map)['path'] as String;
          File(recorded!).writeAsBytesSync([1]);
        }
        if (call.method == 'stop') {
          return recorded;
        }
        return null;
      },
    );
    tester.widget<ComposerBar>(find.byType(ComposerBar)).onVoicePressStart();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(recorded, isNotNull);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 900)),
    );
    tester.widget<ComposerBar>(find.byType(ComposerBar)).onVoicePressEnd(false);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(runtime.media, 0);
    // onVoicePressEnd沿UI的void回调异步收尾；排空实际文件I/O后验证删除。 / onVoicePressEnd completes asynchronously through the UI's void callback; drain actual file I/O before verifying deletion.
    for (var i = 0; i < 5 && File(recorded!).existsSync(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(File(recorded!).existsSync(), isFalse);
  });
  for (final tooLong in [false, true]) {
    testWidgets('异步准备后保留原${tooLong ? '时长' : '大小'}限制', (tester) async {
      final runtime = _PageRuntime();
      await page(
        tester,
        runtime,
        prepare: (_) async {},
        limits: const _SmallLimit(),
        pick: () async => ChatMediaDraft(
          kind: ChatMessageKind.video,
          fileName: 'test.mp4',
          contentType: 'video/mp4',
          sourcePath: '/not-read',
          byteSize: tooLong ? 1 : 11,
          durationMs: tooLong ? 180001 : 1,
        ),
      );
      await gallery(tester);
      await tester.pumpAndSettle();
      expect(runtime.media, 0);
      expect(
        tooLong
            ? find.text('语音、视频消息每条最长 3 分钟')
            : find.textContaining('文件超出当前会员单个附件上限'),
        findsNothing,
      );
    });
  }
}

class _Host implements ChatRuntimeFixture {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const draft = ChatMediaDraft(
  kind: ChatMessageKind.file,
  fileName: 'test.bin',
  contentType: 'application/octet-stream',
  sourcePath: '/synthetic/not-read',
  byteSize: 1,
);

class _PageStore implements ChatStore {
  _PageStore(this.messages);

  final List<ChatStoredMessage> messages;
  Future<void>? beforeRead;

  @override
  Future<ChatMessageDisplayBatch> readMessagesForDisplay({
    required String ownerUserId,
    required String currentAccountId,
    required String conversationId,
  }) async {
    await beforeRead;
    return ChatMessageDisplayBatch(messages: messages, integrityFailureCount: 0);
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// UI测试只模拟存储/运行时端口，不替代App原生库、服务端授权或链验真。 / UI testing only simulates storage/runtime ports and does not replace App native library, server authorization or chain authentication.
class _PageRuntime extends TestChatRuntime {
  Future<void> Function(String)? prepare;
  Future<ChatDownloadedAttachment> Function(String)? download;
  String? cachedVideoPath;
  ChatMediaLimits limits = const TestChatMediaLimits();
  @override
  ChatMediaLimits get mediaLimits => limits;
  @override
  Future<void> prepareAttachmentForUser({
    required String userId,
    required String accountId,
  }) async {
    await prepare?.call(userId);
  }

  _PageRuntime({List<ChatStoredMessage> messages = const []})
    : super(host: _Host(), store: _PageStore(messages));
  int texts = 0, media = 0;
  bool rejectText = false;
  @override
  Future<int> retryOutgoing({
    String? recipientUserId,
    String? conversationId,
  }) async => 0;
  @override
  Future<Future<void> Function()?> startRealtimeSync({
    required Future<void> Function() onNotice,
    Future<void> Function(bool ready)? onConnectionChanged,
  }) async => null;
  @override
  Future<Map<String, String>> resolveCachedMediaPaths({
    required String conversationId,
    required List<ChatContent> contents,
  }) async => {if (cachedVideoPath case final path?) 'video-fixture': path};
  @override
  Future<ChatDownloadedAttachment> downloadAttachment({
    required String conversationId,
    required String controlPlaintext,
  }) async => download!(controlPlaintext);
  @override
  Future<void> markConversationRead({
    required String conversationId,
    required int readThroughMillis,
  }) async {}
  @override
  Future<List<ChatDeliveryResult>> sendText({
    required String peerUserId,
    required String conversationId,
    required String text,
  }) async {
    texts++;
    if (rejectText) throw StateError('synthetic_auth_rejected');
    return [];
  }

  @override
  Future<List<ChatDeliveryResult>> sendMedia({
    required String peerUserId,
    required String conversationId,
    required ChatMediaDraft media,
    ChatMediaLocalCommitNotifier? onLocalCommitted,
  }) async {
    this.media++;
    await onLocalCommitted?.call();
    return [];
  }
}

class _SmallLimit implements ChatMediaLimits {
  const _SmallLimit();
  @override
  int limitForKind(ChatMessageKind kind) => 10;
  @override
  bool exceedsForKind(ChatMessageKind kind, int byteSize) => byteSize > 10;
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证私聊功能动作及群聊转账和通话限制。 / Verify the action of private chat function and group chat transfer and call restrictions.

void _registerComposerActionPanel() {
  const unavailableActions = {
    ChatComposerAction.videoCall: '视频通话',
    ChatComposerAction.voiceCall: '语音通话',
    ChatComposerAction.location: '位置',
  };

  testWidgets('direct chat exposes seven actions', (tester) async {
    final actions = <ChatComposerAction>[];
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ComposerActionPanel(isGroup: false, onAction: actions.add),
        ),
      ),
    );
    expect(find.byType(InkWell), findsNWidgets(7));
    final actionColors = <Color>{};
    final unavailableColors = <Color>{};
    for (final action in ChatComposerAction.values) {
      final button = find.byKey(ValueKey('chat-action-${action.name}'));
      final frame = find.descendant(
        of: button,
        matching: find.byWidgetPredicate(
          (widget) => widget is Container && widget.decoration is BoxDecoration,
        ),
      );
      expect(frame, findsOneWidget);
      final frameSize = tester.getSize(frame);
      expect(frameSize.width, frameSize.height);
      final decoration =
          tester.widget<Container>(frame).decoration! as BoxDecoration;
      final side = (decoration.border! as Border).top;
      expect(side.width, greaterThan(0));
      expect(decoration.borderRadius, isNot(BorderRadius.zero));
      final icon = find.descendant(of: button, matching: find.byType(Icon));
      final label = find.descendant(of: button, matching: find.byType(Text));
      expect(tester.widget<Icon>(icon).color, side.color);
      expect(tester.widget<Text>(label).style?.color, side.color);
      (unavailableActions.containsKey(action)
              ? unavailableColors
              : actionColors)
          .add(side.color);
    }
    expect(actionColors, hasLength(4));
    expect(unavailableColors, hasLength(1));
    expect(unavailableColors.intersection(actionColors), isEmpty);
    await tester.tap(find.byKey(const ValueKey('chat-action-gallery')));
    expect(actions, [ChatComposerAction.gallery]);
  });

  for (final isGroup in [false, true]) {
    testWidgets(
      '${isGroup ? 'group' : 'direct'} chat unavailable actions show a message',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = isGroup
            ? const Size(812, 375)
            : const Size(375, 812);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final actions = <ChatComposerAction>[];
        await tester.pumpWidget(
          TestLanguageApp(
            theme: ThemeData(
              brightness: isGroup ? Brightness.dark : Brightness.light,
            ),
            home: Scaffold(
              body: ComposerActionPanel(
                isGroup: isGroup,
                onAction: actions.add,
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('chat-action-transfer')),
          isGroup ? findsNothing : findsOneWidget,
        );
        for (final entry in unavailableActions.entries) {
          expect(find.bySemanticsLabel('${entry.value}，尚未启用'), findsOneWidget);
          await tester.tap(
            find.byKey(ValueKey('chat-action-${entry.key.name}')),
          );
          await tester.pumpAndSettle();
          expect(find.text('该功能尚未启用，敬请期待。'), findsOneWidget);
          expect(find.byType(ComposerActionPanel), findsOneWidget);
        }
        expect(actions, isEmpty);
      },
    );
  }
}

// 验证贴纸分类呈现及包和贴纸标识回调。 / Verify the classification presentation of stickers and the callback of package and sticker identification.

void _registerStickerPanel() {
  testWidgets('点选贴纸回调 (packId, stickerId)', (tester) async {
    String? pickedPack;
    String? pickedId;
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: StickerPanel(
            onPick: (packId, stickerId) {
              pickedPack = packId;
              pickedId = stickerId;
            },
          ),
        ),
      ),
    );
    await tester
        .pump(); // 不 settle:Image.asset 异步解码不阻塞交互 / Not settle: Image.asset asynchronous decoding does not block interaction

    // 首个分类(表情)默认展示,点第一个贴纸 grinning_face。 / The first category (emoji) is displayed by default, and click the first sticker grinning_face.
    await tester.tap(find.byKey(const ValueKey('sticker-grinning_face')));
    await tester.pump();

    expect(pickedPack, StickerPack.packId);
    expect(pickedId, 'grinning_face');
  });

  testWidgets('渲染四个分类 Tab', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(body: StickerPanel(onPick: (_, _) {})),
      ),
    );
    await tester.pump();

    expect(find.text('表情'), findsOneWidget);
    expect(find.text('手势'), findsOneWidget);
    expect(find.text('爱心'), findsOneWidget);
    expect(find.text('庆祝'), findsOneWidget);
  });
}

void _runConversationComposer() {
  group(
    "conversation/composer_action_panel_test",
    _registerComposerActionPanel,
  );
  group("conversation/sticker_panel_test", _registerStickerPanel);
}

void main() {
  group('conversation page', _runConversationPage);
  group('conversation composer', _runConversationComposer);
}
