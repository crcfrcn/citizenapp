// 定义贴纸清单、稳定标识及选择组件。 / Define the sticker list, stabilize the logo and select components.

library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

// 定义内置贴纸分类及稳定贴纸标识。 / Define the built-in sticker classification and stabilize the sticker logo.

enum StickerCategory { smileys, gestures, hearts, celebration }

/// 单个内置贴纸。id 同时是资产文件名(不含扩展名)。 / A single built-in sticker. Id is also the asset file name (without extension).
class StickerItem {
  const StickerItem(this.id, this.category);

  final String id;
  final StickerCategory category;
}

// 维护内置Fluent贴纸清单，以包和贴纸标识定位本机资源。 / Maintain the built-in Fluent sticker list to locate local resources with bags and stickers.

/// 内置 Fluent 3D 贴纸包的**唯一清单单源**。 / **The only list source** of the built-in Fluent 3D sticker package.
///
/// 贴纸不上链、不上云、不走 WebRTC:发送只把 `(packId, stickerId)` 两个短串塞进 / Stickers don't go to the chain, don't go to the cloud, don't go WebRTC: Send only two short strings `(packId, stickerId)`
/// MLS 明文消息(见 `chat_flow.sendSticker`),接收端按 id 查本包内置 PNG 渲染。 / MLS text message (see `chat_flow.sendSticker`), the receiving end checks the built-in PNG rendering of this package by id.
/// 此文件是 id 与资产的唯一真源——面板展示、渲染解析、降级判断都只读这里;新增 / This file is the sole source of truth for IDs and assets: panel display, render-time lookup, and fallback decisions all read from it; adding
/// /删除贴纸只改这里 + `stickers/` 目录,由 `sticker_pack_test` / /Delete stickers only change here + `stickers/` directory, by `sticker_pack_test`
/// 反核对"清单 ⇔ 磁盘 png 一一对应、零孤儿"。 / Counter-check "list ⇔ disk png one-to-one correspondence, zero orphans".
///
/// 素材来自 microsoft/fluentui-emoji(MIT),3D 风格,256×256 PNG,已内置分发。 / The material comes from microsoft/fluentui-emoji(MIT), 3D style, 256×256 PNG, which has been distributed in.

/// Fluent 3D 内置贴纸包。 / Fluent 3D built-in sticker package.
class StickerPack {
  StickerPack._();

  /// 唯一内置包 id。载荷的 `pack_id` 与此比对,不匹配即渲染降级。 / The only built-in package id. The `pack_id` of the load is compared with this. If it does not match, it will render downgrade.
  static const String packId = 'fluent3d';

  static const String _assetDir = 'stickers';

  /// 清单单源。**列表顺序即面板内展示顺序**;分类字段仅用于分组标题。 / List single source. **The list order is the display order in the panel**; the classification field is only used for group titles.
  static const List<StickerItem> items = [
    // 笑脸表情（16个） / smileys (16)
    StickerItem('grinning_face', StickerCategory.smileys),
    StickerItem('face_with_tears_of_joy', StickerCategory.smileys),
    StickerItem('rolling_on_the_floor_laughing', StickerCategory.smileys),
    StickerItem('smiling_face_with_heart_eyes', StickerCategory.smileys),
    StickerItem('smiling_face_with_sunglasses', StickerCategory.smileys),
    StickerItem('winking_face', StickerCategory.smileys),
    StickerItem('face_blowing_a_kiss', StickerCategory.smileys),
    StickerItem('thinking_face', StickerCategory.smileys),
    StickerItem('face_with_rolling_eyes', StickerCategory.smileys),
    StickerItem('loudly_crying_face', StickerCategory.smileys),
    StickerItem('pleading_face', StickerCategory.smileys),
    StickerItem('star_struck', StickerCategory.smileys),
    StickerItem('partying_face', StickerCategory.smileys),
    StickerItem('woozy_face', StickerCategory.smileys),
    StickerItem('smiling_face_with_halo', StickerCategory.smileys),
    StickerItem('zany_face', StickerCategory.smileys),
    // 手势表情（12个） / gestures (12)
    StickerItem('thumbs_up', StickerCategory.gestures),
    StickerItem('thumbs_down', StickerCategory.gestures),
    StickerItem('waving_hand', StickerCategory.gestures),
    StickerItem('folded_hands', StickerCategory.gestures),
    StickerItem('clapping_hands', StickerCategory.gestures),
    StickerItem('victory_hand', StickerCategory.gestures),
    StickerItem('raising_hands', StickerCategory.gestures),
    StickerItem('flexed_biceps', StickerCategory.gestures),
    StickerItem('backhand_index_pointing_up', StickerCategory.gestures),
    StickerItem('call_me_hand', StickerCategory.gestures),
    StickerItem('raised_fist', StickerCategory.gestures),
    StickerItem('ok_hand', StickerCategory.gestures),
    // 爱心表情（10个） / hearts (10)
    StickerItem('red_heart', StickerCategory.hearts),
    StickerItem('sparkling_heart', StickerCategory.hearts),
    StickerItem('two_hearts', StickerCategory.hearts),
    StickerItem('broken_heart', StickerCategory.hearts),
    StickerItem('heart_with_arrow', StickerCategory.hearts),
    StickerItem('growing_heart', StickerCategory.hearts),
    StickerItem('beating_heart', StickerCategory.hearts),
    StickerItem('blue_heart', StickerCategory.hearts),
    StickerItem('purple_heart', StickerCategory.hearts),
    StickerItem('revolving_hearts', StickerCategory.hearts),
    // 庆祝表情（10个） / celebration (10)
    StickerItem('party_popper', StickerCategory.celebration),
    StickerItem('confetti_ball', StickerCategory.celebration),
    StickerItem('balloon', StickerCategory.celebration),
    StickerItem('birthday_cake', StickerCategory.celebration),
    StickerItem('wrapped_gift', StickerCategory.celebration),
    StickerItem('trophy', StickerCategory.celebration),
    StickerItem('hundred_points', StickerCategory.celebration),
    StickerItem('rocket', StickerCategory.celebration),
    StickerItem('sparkles', StickerCategory.celebration),
    StickerItem('fire', StickerCategory.celebration),
  ];

  static final Set<String> _ids = {for (final item in items) item.id};

  /// id → 资产路径,供 `Image.asset` 渲染与面板缩略。 / Id → asset path, for `Image.asset` rendering and panel timation.
  static String assetPath(String stickerId) =>
      'packages/citizen_assets/$_assetDir/$stickerId.png';

  /// `(packId, stickerId)` 是否为本包已知贴纸;未知则渲染端降级为占位。 / `(packId, stickerId)` whether this package is a known sticker; if unknown, the rendering end is downgraded to placeholder.
  static bool isKnown({required String packId, required String stickerId}) =>
      packId == StickerPack.packId && _ids.contains(stickerId);

  /// 按分类分组(面板用),保持 [items] 内的相对顺序。 / Group by category (for panel) and maintain the relative order in [items].
  static Map<StickerCategory, List<StickerItem>> grouped() {
    final map = <StickerCategory, List<StickerItem>>{};
    for (final item in items) {
      (map[item.category] ??= <StickerItem>[]).add(item);
    }
    return map;
  }
}

// 按分类展示内置贴纸网格并返回选择结果。 / Display the built-in sticker grid by classification and return the selection results.

/// 贴纸选择面板:Fluent 3D 内置包按分类分组的网格,点选回调 `(packId, stickerId)`。 / Sticker selection panel: Fluent 3D built-in package grid grouped by classification, click callback `(packId, stickerId)`.
///
/// 纯展示 + 回调,不含发送/加密逻辑(发送在 `chat_page`)。清单只读 [StickerPack] / Pure display + callback, without sending/encryption logic (sent in `chat_page`). List read-only [StickerPack]
/// 单源;缺图/解码失败由 `errorBuilder` 降级为占位图标,绝不崩。 / Single source; missing diagram/decoding failure is downgraded from `errorBuilder` to placeholding icon, never collapse.
class StickerPanel extends StatelessWidget {
  const StickerPanel({super.key, required this.onPick, this.height = 264});

  /// 点选一个贴纸时回调,参数为 `(packId, stickerId)`。 / Click back when a sticker, the parameter is `(packId, stickerId)`.
  final void Function(String packId, String stickerId) onPick;

  /// 面板期望高度(含分类 Tab)。实际按视口高夹取上限,横屏/小屏不挤压消息列表。 / Expected height of the panel (including classification Tab). In fact, the upper limit is pinched according to the high viewport, and the horizontal screen/small screen does not squeeze the message list.
  final double height;

  static const Map<StickerCategory, String> _categoryLabels = {
    StickerCategory.smileys: '表情',
    StickerCategory.gestures: '手势',
    StickerCategory.hearts: '爱心',
    StickerCategory.celebration: '庆祝',
  };

  @override
  Widget build(BuildContext context) {
    final grouped = StickerPack.grouped();
    final categories = grouped.keys.toList();
    // 横屏/小屏可用高很低,固定 264 会把消息列表挤到不可用;按视口 40% 夹取。 / The horizontal screen/small screen is very high, and the fixed 264 will squeeze the message list to the point that it is not available; click 40% of the viewport.
    final effectiveHeight = math.min(
      height,
      MediaQuery.sizeOf(context).height * 0.4,
    );
    return SizedBox(
      height: effectiveHeight,
      child: DefaultTabController(
        length: categories.length,
        child: Column(
          children: [
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                for (final category in categories)
                  Tab(
                    height: 36,
                    text: _categoryLabels[category] ?? category.name,
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  for (final category in categories)
                    _StickerGrid(items: grouped[category]!, onPick: onPick),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StickerGrid extends StatelessWidget {
  const _StickerGrid({required this.items, required this.onPick});

  final List<StickerItem> items;
  final void Function(String packId, String stickerId) onPick;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 5,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return InkWell(
          key: ValueKey('sticker-${item.id}'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => onPick(StickerPack.packId, item.id),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Image.asset(
              StickerPack.assetPath(item.id),
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_rounded, color: Colors.grey),
            ),
          ),
        );
      },
    );
  }
}
