// 处理金额输入格式、CID 格式和可选中文本展示。

import 'package:citizen_system/sdk.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

// 为金额输入插入千分位并校正光标，限制两位小数。 / Insert thousandths for the amount input and correct the cursor, limiting two decimal places.

/// 金额输入框实时千分位格式化器。 / Real-time thousand-digit formatter in the amount input box.
///
/// 用户输入数字时自动插入千分位逗号，光标位置自动跟随。 / When the user enters a number, a thousand-minute comma is automatically inserted, and the cursor position automatically follows.
/// 支持两位小数。 / Support two decimal places.
///
/// ```dart
/// TextField(
///   inputFormatters: [ThousandSeparatorFormatter()],
/// )
/// ```
class ThousandSeparatorFormatter extends TextInputFormatter {
  const ThousandSeparatorFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = newValue.text;
    if (text.isEmpty) return newValue;

    final formatted = groupAmountInput(text);
    if (formatted == null) return oldValue;

    // 计算新光标位置：数光标左边有多少位数字/小数点，在新字符串中找到同样位置 / Calculate the new cursor position: count how many digits/decimal points are on the left of the cursor and find the same position in the new string.
    final oldCursor = newValue.selection.baseOffset.clamp(0, text.length);
    // 光标左侧在原文本中有多少"有效字符"（非逗号） / How many "valid characters" are there in the original text on the left side of the cursor (non-comma)
    int rawCount = 0;
    for (int i = 0; i < oldCursor && i < text.length; i++) {
      if (text[i] != ',') rawCount++;
    }
    // 在格式化后文本中找对应位置 / Find the corresponding position in the formatted text
    int newCursor = 0;
    int count = 0;
    for (int i = 0; i < formatted.length; i++) {
      if (count >= rawCount) break;
      if (formatted[i] != ',') count++;
      newCursor = i + 1;
    }
    newCursor = newCursor.clamp(0, formatted.length);

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: newCursor),
    );
  }
}

// 缩写展示CID和系统标签，完整选区复制时恢复原始标识。 / The abbreviation displays CID and system labels, and restores the original identification when the complete selection is copied.

const identityCidLabel = '身份CID号';
final _identityCidPattern = RegExp(
  r'(?<![A-Za-z0-9-])([A-Z0-9]{5}-[A-Z0-9]{5}-[0-9]{9})-[0-9]{4,10}(?![A-Za-z0-9-])',
);

String formatIdentityCidText(String value) =>
    value.replaceAllMapped(_identityCidPattern, (match) => match.group(1)!);

/// 仅用于系统标签/提示；不用于昵称、聊天正文或用户文档。 / It is only used for system tags/tips; not for nicknames, chat body or user documents.
String identityCidUiText(
  String value,
) => formatIdentityCidText(value).replaceAll(
  RegExp(
    r'机构身份CID号|身份\s*ID|(?:公民|居民|机构|身份)\s*CID(?:\s*(?:编号|号码|号))?|公民号|(?:身份\s*)?CID\s*(?:编号|号码|号)|\bCID(?![A-Za-z0-9_])',
  ),
  identityCidLabel,
);

/// 显示选区映射回原文；完整选中的短号仍复制完整 CID，其他选区原样保留。 / Display the selection map back to the original text; the completely selected short sign still copies the complete CID, and the other selections are kept as they are.
String identityCidSelectionText(String original, int start, int end) {
  final display = formatIdentityCidText(original);
  if (start < 0 || end < start || end > display.length) return '';
  int originalOffset(int offset) {
    var hidden = 0;
    for (final match in _identityCidPattern.allMatches(original)) {
      final displayEnd = match.start - hidden + match.group(1)!.length;
      if (offset < displayEnd) break;
      hidden += match.group(0)!.length - match.group(1)!.length;
    }
    return offset + hidden;
  }

  return original.substring(originalOffset(start), originalOffset(end));
}

/// 按既有字段语义格式化确认页，用户备注、姓名和正文保持原文。 / Format the confirmation page according to the existing field semantics, and keep the original user notes, name and body.
String identityCidFieldText(String key, String value) {
  const composite = {
    'admins',
    'governance_detail',
    'issuer',
    'target',
    'houses',
    'fee_payer_description',
    'execution_fee_payer_description',
    'operation_fee_payer_description',
    'contact_list',
  };
  return key == 'cid_number' ||
          key.endsWith('_cid_number') ||
          composite.contains(key)
      ? formatIdentityCidText(value)
      : value;
}

/// 已有中文审阅条目只在身份字段上隐藏年份，姓名和其他内容不改。 / The existing Chinese review entries only hide the year on the identity field, and the name and other contents will not be changed.
String identityCidReviewText(String label, String value) =>
    identityCidUiText(label).contains(identityCidLabel)
    ? formatIdentityCidText(value)
    : value;

// 以可选择文本显示CID，复制时保持完整原文。 / Display CID with selectable text, and maintain the complete original text when copying.

/// 与原 SelectableText 相同的显示/选择交互，复制仍取完整原文。 / The display/selection interaction is the same as the original SelectableText, and the copy still takes the full original text.
class IdentityCidSelectableText extends StatefulWidget {
  const IdentityCidSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
  });
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  @override
  State<IdentityCidSelectableText> createState() =>
      _IdentityCidSelectableTextState();
}

class _IdentityCidSelectableTextState extends State<IdentityCidSelectableText> {
  TextSelection _selection = const TextSelection.collapsed(offset: 0);
  void _copy() {
    if (_selection.isCollapsed) return;
    Clipboard.setData(
      ClipboardData(
        text: identityCidSelectionText(
          widget.data,
          _selection.start,
          _selection.end,
        ),
      ),
    );
    ContextMenuController.removeAny();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyC, control: true): _copy,
      const SingleActivator(LogicalKeyboardKey.keyC, meta: true): _copy,
    },
    child: SelectableText(
      formatIdentityCidText(widget.data),
      style: widget.style,
      textAlign: widget.textAlign,
      onSelectionChanged: (selection, _) => _selection = selection,
      contextMenuBuilder: (context, state) =>
          AdaptiveTextSelectionToolbar.buttonItems(
            anchors: state.contextMenuAnchors,
            buttonItems: [
              for (final item in state.contextMenuButtonItems)
                if (item.type == ContextMenuButtonType.copy)
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.copy,
                    onPressed: _copy,
                  )
                else
                  item,
            ],
          ),
    ),
  );
}

String formatMillisFull(int millis) {
  String pad(int n) => n.toString().padLeft(2, '0');
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}:${pad(dt.second)}';
}
