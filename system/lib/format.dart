// 处理金额输入格式、人员 CID 提示和本机时间。

import 'package:citizen_system/sdk.dart';
import 'package:flutter/services.dart';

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

/// 人员身份提示使用与个人 CID 字段一致的称呼。
String personalCidUiText(String value) => value.replaceAllMapped(
  _personalCidLabel,
  (match) => match[1] ?? 'CID',
);

final _personalCidLabel = RegExp(
  r'((?:机构|清算行|法人)身份\s*CID\s*号)|'
  r'身份\s*(?:CID\s*(?:编号|号码|号)?|ID)|'
  r'(?:公民|居民)\s*(?:CID\s*(?:编号|号码|号)?|号)',
  caseSensitive: false,
);

String formatMillisFull(int millis) {
  String pad(int n) => n.toString().padLeft(2, '0');
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}:${pad(dt.second)}';
}
