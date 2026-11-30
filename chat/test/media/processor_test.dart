// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

import 'package:chat/media/picker.dart';
import 'package:chat/media/processor.dart';
import 'package:chat/models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// 验证媒体大小及单次图片压缩，拒绝仍超限或失败结果。 / Verify the media size and single picture compression, and reject the result that still exceeds the limit or fails.

const int _limit = 10 * 1024 * 1024;

MediaCompressor _compressor({
  required FileSizeReader sizeOf,
  required ImageCompressStep compressImage,
}) => MediaCompressor(
  limitForKind: (_) => _limit,
  sizeOf: sizeOf,
  compressImage: compressImage,
);

void _registerCompressor() {
  test('files within the host limit pass through unchanged', () async {
    final compressor = _compressor(
      sizeOf: (_) async => 5,
      compressImage: (_, _) async => throw StateError('must not compress'),
    );
    expect(
      await compressor.ensureWithinLimit(
        path: '/photo.jpg',
        kind: ChatMessageKind.image,
      ),
      '/photo.jpg',
    );
  });

  test('an oversized image may be compressed once', () async {
    final sizes = {'/large.jpg': _limit + 1, '/small.jpg': 10};
    final compressor = _compressor(
      sizeOf: (path) async => sizes[path]!,
      compressImage: (_, _) async => '/small.jpg',
    );
    expect(
      await compressor.ensureWithinLimit(
        path: '/large.jpg',
        kind: ChatMessageKind.image,
      ),
      '/small.jpg',
    );
  });

  test('an image still over limit is rejected', () async {
    final compressor = _compressor(
      sizeOf: (_) async => _limit + 1,
      compressImage: (_, _) async => '/still-large.jpg',
    );
    await expectLater(
      compressor.ensureWithinLimit(
        path: '/large.jpg',
        kind: ChatMessageKind.image,
      ),
      throwsA(isA<ChatMediaTooLargeException>()),
    );
  });

  test('a failed image compression is rejected', () async {
    final compressor = _compressor(
      sizeOf: (_) async => _limit + 1,
      compressImage: (_, _) async => null,
    );
    await expectLater(
      compressor.ensureWithinLimit(
        path: '/large.jpg',
        kind: ChatMessageKind.image,
      ),
      throwsA(isA<ChatMediaTooLargeException>()),
    );
  });

  test('oversized video is rejected without transcoding', () async {
    var compressCalled = false;
    final compressor = _compressor(
      sizeOf: (_) async => _limit + 1,
      compressImage: (_, _) async {
        compressCalled = true;
        return null;
      },
    );
    await expectLater(
      compressor.ensureWithinLimit(
        path: '/large.mp4',
        kind: ChatMessageKind.video,
      ),
      throwsA(isA<ChatMediaTooLargeException>()),
    );
    expect(compressCalled, isFalse);
  });
}

// 验证文件扩展名到MIME及媒体类别的统一映射。 / Verify the unified mapping of file extensions to MIME and media categories.

void _registerMime() {
  test('mimeFromFileName 按扩展名(大小写不敏感)', () {
    expect(mimeFromFileName('A.JPG'), 'image/jpeg');
    expect(mimeFromFileName('a.png'), 'image/png');
    expect(mimeFromFileName('a.heic'), 'image/heic');
    expect(mimeFromFileName('a.mp4'), 'video/mp4');
    expect(mimeFromFileName('a.mov'), 'video/quicktime');
    expect(mimeFromFileName('a.mkv'), 'video/x-matroska');
    expect(mimeFromFileName('a.pdf'), 'application/pdf');
    expect(mimeFromFileName('a.unknownext'), 'application/octet-stream');
  });

  test('mediaKindFromMime 按前缀', () {
    expect(mediaKindFromMime('image/png'), ChatMessageKind.image);
    expect(mediaKindFromMime('video/mp4'), ChatMessageKind.video);
    expect(mediaKindFromMime('audio/mp4'), ChatMessageKind.file);
    expect(mediaKindFromMime('application/pdf'), ChatMessageKind.file);
    expect(mediaKindFromMime('text/plain'), ChatMessageKind.file);
  });
}

// 验证媒体尺寸、时长和小图blurhash及失败留空。 / Verify the media size, duration and small picture blurhash and fail to leave blank.

Uint8List _tinyPng() {
  final image = img.Image(width: 8, height: 8);
  img.fill(image, color: img.ColorRgb8(120, 80, 200));
  return img.encodePng(image);
}

void _registerProbe() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('encodeBlurhash 由小图字节产出非空 hash', () {
    final hash = MediaProbe.encodeBlurhash(_tinyPng());
    expect(hash, isNotNull);
    expect(hash!.isNotEmpty, isTrue);
  });

  test('encodeBlurhash 坏字节返回 null 且不抛', () {
    expect(MediaProbe.encodeBlurhash(const [1, 2, 3]), isNull);
  });

  test('probe(image) 装配宽高与 blurhash(缩略字节走注入)', () async {
    final png = _tinyPng();
    final probe = MediaProbe(
      imageSize: (_) => (width: 800, height: 600),
      imageThumbBytes: (_) async => png,
    );
    final result = await probe.probe(
      path: '/p.jpg',
      kind: ChatMessageKind.image,
    );
    expect(result.width, 800);
    expect(result.height, 600);
    expect(result.durationMs, isNull);
    expect(result.blurhash, isNotNull);
  });

  test('probe(video) 装配宽高/时长/blurhash', () async {
    final png = _tinyPng();
    final probe = MediaProbe(
      videoProbe: (_) async =>
          (width: 1920, height: 1080, durationMs: 4200, thumbnailBytes: png),
    );
    final result = await probe.probe(
      path: '/v.mp4',
      kind: ChatMessageKind.video,
    );
    expect(result.width, 1920);
    expect(result.height, 1080);
    expect(result.durationMs, 4200);
    expect(result.blurhash, isNotNull);
  });

  test('probe(file) 不探测,字段留空', () async {
    final result = await MediaProbe().probe(
      path: '/x.pdf',
      kind: ChatMessageKind.file,
    );
    expect(result.width, isNull);
    expect(result.height, isNull);
    expect(result.blurhash, isNull);
  });

  test('probe:缩略图为空时 blurhash 降级为 null,宽高仍在', () async {
    final probe = MediaProbe(
      imageSize: (_) => (width: 800, height: 600),
      imageThumbBytes: (_) async => null,
    );
    final result = await probe.probe(
      path: '/p.jpg',
      kind: ChatMessageKind.image,
    );
    expect(result.width, 800);
    expect(result.height, 600);
    expect(result.blurhash, isNull);
  });

  test('probe(video) 原生未返回小封面时仍保留宽高和时长', () async {
    final probe = MediaProbe(
      videoProbe: (_) async =>
          (width: 3840, height: 2160, durationMs: 180000, thumbnailBytes: null),
    );
    final result = await probe.probe(
      path: '/v.mp4',
      kind: ChatMessageKind.video,
    );
    expect(result.width, 3840);
    expect(result.height, 2160);
    expect(result.durationMs, 180000);
    expect(result.blurhash, isNull);
  });

  test('encodeBlurhash 对纵向缩略图也降到 ≤64 并产出 hash', () {
    final tall = img.Image(width: 40, height: 320);
    img.fill(tall, color: img.ColorRgb8(10, 200, 90));
    final hash = MediaProbe.encodeBlurhash(img.encodePng(tall));
    expect(hash, isNotNull);
    expect(hash!.isNotEmpty, isTrue);
  });

  test('探测抛错时不阻断,返回空结果', () async {
    final probe = MediaProbe(
      imageSize: (_) => throw StateError('boom'),
      imageThumbBytes: (_) async => throw StateError('boom'),
    );
    final result = await probe.probe(
      path: '/p.jpg',
      kind: ChatMessageKind.image,
    );
    expect(result.width, isNull);
    expect(result.blurhash, isNull);
  });

  test('视频平台探测失败时不阻断,返回空结果', () async {
    final probe = MediaProbe(
      videoProbe: (_) async => throw StateError('native probe failed'),
    );
    final result = await probe.probe(
      path: '/v.mp4',
      kind: ChatMessageKind.video,
    );
    expect(result.width, isNull);
    expect(result.height, isNull);
    expect(result.durationMs, isNull);
    expect(result.blurhash, isNull);
  });

  test('默认视频通道只接受受限小封面和正整数元数据', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'probeVideo');
      expect(call.arguments, {'path': '/v.mp4'});
      return <String, Object?>{
        'width': 1080,
        'height': 1920,
        'duration_ms': 4200,
        'thumbnail_bytes': _tinyPng(),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final result = await MediaProbe().probe(
      path: '/v.mp4',
      kind: ChatMessageKind.video,
    );
    expect(result.width, 1080);
    expect(result.height, 1920);
    expect(result.durationMs, 4200);
    expect(result.blurhash, isNotNull);
  });

  test('默认视频通道拒绝错误字段且降级为空结果', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async {
      return <String, Object?>{'width': '1080', 'duration_ms': -1};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final result = await MediaProbe().probe(
      path: '/v.mp4',
      kind: ChatMessageKind.video,
    );
    expect(result.width, isNull);
    expect(result.height, isNull);
    expect(result.durationMs, isNull);
    expect(result.blurhash, isNull);
  });

  test('附件平台只接受绝对临时路径、文件名和标准 MIME', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickFile');
      expect(call.arguments, {'max_bytes': 5 * 1024 * 1024 * 1024});
      return <String, Object?>{
        'path': '/tmp/document.pdf',
        'file_name': '文档.pdf',
        'mime': 'application/pdf',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final picked = await const ChatAttachmentPlatform().pickFile(
      maxBytes: 5 * 1024 * 1024 * 1024,
    );
    expect(picked?.path, '/tmp/document.pdf');
    expect(picked?.fileName, '文档.pdf');
    expect(picked?.mime, 'application/pdf');
  });

  test('附件平台把系统取消原样返回为空', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(
      await const ChatAttachmentPlatform().pickFile(
        maxBytes: 5 * 1024 * 1024 * 1024,
      ),
      isNull,
    );
  });

  test('附件平台拒绝越界路径、文件名和 MIME', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final invalid in <Map<String, Object?>>[
      {
        'path': 'relative.pdf',
        'file_name': 'document.pdf',
        'mime': 'application/pdf',
      },
      {
        'path': '/tmp/document.pdf',
        'file_name': '../document.pdf',
        'mime': 'application/pdf',
      },
      {
        'path': '/tmp/document.pdf',
        'file_name': 'document.pdf',
        'mime': 'invalid',
      },
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => invalid);
      await expectLater(
        const ChatAttachmentPlatform().pickFile(
          maxBytes: 5 * 1024 * 1024 * 1024,
        ),
        throwsFormatException,
      );
    }
  });
  test('附件选择拒绝无效宿主额度且不调用平台', () async {
    const channel = MethodChannel('citizenapp/chat/media');
    var calls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final bytes in [0, -1]) {
      await expectLater(
        const ChatAttachmentPlatform().pickFile(maxBytes: bytes),
        throwsFormatException,
      );
    }
    expect(calls, 0);
  });
}

void main() {
  group("media/compressor_test", _registerCompressor);
  group("media/mime_test", _registerMime);
  group("media/probe_test", _registerProbe);
}
