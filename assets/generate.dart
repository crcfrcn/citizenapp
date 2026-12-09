// 精确更新本App图标的主底色，保留尺寸、透明度及原图案；不访问其它产品。 / Update only this App's icon base colour, preserving size, alpha and artwork.
import 'dart:io';
import 'package:image/image.dart' as image;

void main(List<String> arguments) {
  if (arguments.length != 2 && arguments.length != 3 || arguments.firstOrNull != '--color' || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(arguments[1]) || arguments.length == 3 && arguments[2] != '--check') {
    throw ArgumentError('用法：dart assets/generate.dart --color #RRGGBB [--check]');
  }
  final colour = int.parse(arguments[1].substring(1), radix: 16);
  final root = File.fromUri(Platform.script).absolute.parent.parent;
  final folder = Directory('${root.path}/assets/logo');
  var changed = 0, checked = 0;
  for (final file in folder.listSync().whereType<File>().where((file) => file.path.endsWith('.png'))) {
    final bytes = file.readAsBytesSync();
    final bitmap = image.decodePng(bytes);
    if (bitmap == null) throw StateError('无效PNG：${file.path}');
    // 双端共用的启动画面是完整设计稿，不参与桌面图标底色生成。
    if (file.uri.pathSegments.last == 'launch480.png') {
      if (bitmap.width != 780 || bitmap.height != 1688) {
        throw StateError('原生启动图尺寸必须为 780 × 1688：${file.path}');
      }
      continue;
    }
    final counts = <int, int>{};
    for (final pixel in bitmap) {
      final r = pixel.r.toInt(), g = pixel.g.toInt(), b = pixel.b.toInt();
      // 主底色是图标的大面积青绿色，徽标的金色、白色与黑色不参与。 / Only the dominant teal/green base participates; gold, white and black artwork is preserved.
      if (pixel.a >= 200 && g - r > 25 && b - r > 25) {
        final value = r << 16 | g << 8 | b;
        counts[value] = (counts[value] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) continue;
    final base = counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    checked++;
    if (base == colour) continue;
    if (arguments.length == 3) throw StateError('图标底色与App主题不一致：${file.path}');
    for (final pixel in bitmap) {
      if ((pixel.r.toInt() << 16 | pixel.g.toInt() << 8 | pixel.b.toInt()) == base) {
        pixel
          ..r = colour >> 16 & 255
          ..g = colour >> 8 & 255
          ..b = colour & 255;
      }
    }
    file.writeAsBytesSync(image.encodePng(bitmap, level: 9));
    changed++;
  }
  if (checked == 0) throw StateError('缺少App图标底色输入');
  stdout.writeln('App图标底色核对$checked项，更新$changed项。');
}
