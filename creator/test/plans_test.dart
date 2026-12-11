import 'package:citizen_creator/creator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('创作者档位按服务端版本和各周期价格回环', () {
    final row = {
      'version': 8,
      'tiers': [
        {
          'tier_id': 'a',
          'name': '读书笔记',
          'prices': [
            {'period': 'monthly', 'price_fen': 250},
            {'period': 'yearly', 'price_fen': 2000},
          ],
        },
      ],
    };
    final plan = CreatorPlan.fromJson(row);
    expect(plan.version, 8);
    expect(plan.tiers.single.prices[BillingPeriod.yearly], 2000);
    expect(plan.tiers.map((tier) => tier.toJson()).toList(), row['tiers']);
  });
}
