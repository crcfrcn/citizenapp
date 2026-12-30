// 验证金额输入和 CID 展示。

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:citizen_system/format.dart';

void main() {
  group('amount_format_thousands_test', _registerAmount);
  group('identity_cid_display_test', _registerCid);
}

// 验证金额千分位编辑、光标和非法小数输入保留。 / Verify the amount of thousand-digit editing, cursor and illegal decimal input retention.

void _registerAmount() {
  group('ThousandSeparatorFormatter', () {
    test('输入插入千分位后光标仍在末尾', () {
      final value = ThousandSeparatorFormatter().formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(
          text: '1234.50',
          selection: TextSelection.collapsed(offset: 7),
        ),
      );
      expect(value.text, '1,234.50');
      expect(value.selection.baseOffset, 8);
    });
    test('中间插入数字后光标跟随有效字符', () {
      final value = ThousandSeparatorFormatter().formatEditUpdate(
        const TextEditingValue(
          text: '1,234.50',
          selection: TextSelection.collapsed(offset: 2),
        ),
        const TextEditingValue(
          text: '1,9234.50',
          selection: TextSelection.collapsed(offset: 3),
        ),
      );
      expect(value.text, '19,234.50');
      expect(value.selection.baseOffset, 2);
    });
    test('非法字符与超出小数位的输入保留原值', () {
      const old = TextEditingValue(
        text: '12.34',
        selection: TextSelection.collapsed(offset: 5),
      );
      final formatter = ThousandSeparatorFormatter();
      for (final text in ['12x', '12.345']) {
        expect(
          formatter.formatEditUpdate(old, TextEditingValue(text: text)),
          same(old),
        );
      }
      expect(
        formatter.formatEditUpdate(old, TextEditingValue.empty),
        same(TextEditingValue.empty),
      );
    });
  });
}

void _registerCid() {
  test('仅统一人员标签，个人和机构号码都保留完整原值', () {
    const person = 'CN001-NATP4-123456789-10000';
    const institution = 'GZ018-CREGM-159197206-2026';
    expect(personalCidUiText('个人身份CID号：$person'), '个人CID：$person');
    expect(personalCidUiText('公民号、居民CID号、身份ID'), 'CID、CID、CID');
    expect(personalCidUiText('机构身份CID号：$institution'), '机构身份CID号：$institution');
    expect(personalCidUiText('清算行身份CID号：$institution'), '清算行身份CID号：$institution');
  });
}
