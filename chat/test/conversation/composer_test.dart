// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

import 'package:chat/compose/panel.dart';
import 'package:chat/compose/sticker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:citizen_testing/language.dart';

// 验证私聊功能动作及群聊转账和通话限制。 / Verify the action of private chat function and group chat transfer and call restrictions.

void _registerComposerActionPanel() {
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
      actionColors.add(side.color);
    }
    expect(actionColors, hasLength(7));
    await tester.tap(find.byKey(const ValueKey('chat-action-gallery')));
    expect(actions, [ChatComposerAction.gallery]);
  });

  testWidgets('group chat hides transfer and disables calls', (tester) async {
    final actions = <ChatComposerAction>[];
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: ComposerActionPanel(isGroup: true, onAction: actions.add),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('chat-action-transfer')), findsNothing);
    final callButton = tester.widget<InkWell>(
      find.byKey(const ValueKey('chat-action-videoCall')),
    );
    expect(callButton.onTap, isNull);
    expect(actions, isEmpty);
  });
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

void main() {
  group(
    "conversation/composer_action_panel_test",
    _registerComposerActionPanel,
  );
  group("conversation/sticker_panel_test", _registerStickerPanel);
}
