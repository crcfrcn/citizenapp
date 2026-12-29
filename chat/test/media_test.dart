import 'package:citizen_system/auth.dart' show MlsException;
import 'package:citizen_system/resource.dart' show ResourceUsage;
import 'package:citizen_chat/frame.dart'
    show AttachmentMetadata, EncryptedMessage, EncryptedMessageDeliveryView, Recipient;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// 使用已锁定的相机插件平台接口模拟原生控制器生命周期。
// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart'
    show CameraDescription, CameraErrorEvent, CameraInitializedEvent,
        CameraLensDirection, CameraPlatform, DeviceOrientationChangedEvent,
        ExposureMode, FocusMode, ImageFormatGroup, MediaSettings,
        VideoCaptureOptions;
import 'package:citizen_chat/chat.dart';
import 'package:citizen_user/user.dart';
import 'package:citizen_system/session.dart'
    show ServiceUserIdentity, SquareSession;

import './native.dart';
import './runtime.dart';
import '../../storage/test/database.dart';
import '../../system/test/language.dart';
import '../../user/test/member_fixtures.dart';
import 'package:citizen_wallet/history.dart' show WalletTransferReference;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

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

void _runMediaProcessor() {
  group("media/compressor_test", _registerCompressor);
  group("media/mime_test", _registerMime);
  group("media/probe_test", _registerProbe);
}

// 验证附件缓存完整复制、路径与链接拒绝及失败原子性。 / Verify complete attachment-cache copies, rejection of invalid paths and links, and atomicity on failure.

void _runMediaVault() {
  late Directory root;
  setUp(() async {
    final temporary = await Directory.systemTemp.createTemp('chat_cache_');
    root = Directory(await temporary.resolveSymbolicLinks());
  });
  tearDown(() => root.delete(recursive: true));
  test('附件缓存完整复制，源文件保留且不存在第二版本', () async {
    final source = File('${root.path}/source');
    await source.writeAsBytes(
      List.generate(128 * 1024, (index) => index % 256),
    );
    final path = '${root.path}/cache/attachment.bin';
    final cached = await AttachmentVault.cache(source: source, cachePath: path);
    expect(await cached.readAsBytes(), await source.readAsBytes());
    expect(await AttachmentVault.hasCache(path), true);
    expect(await File('$path.part').exists(), false);
  });
  test('路径段或父项链接失败前不创建目录，不读取外部缓存', () async {
    final source = File('${root.path}/source');
    await source.writeAsString('source');
    final target = await Directory('${root.path}/target').create();
    final link = Link('${root.path}/link');
    await link.create(target.path);
    await expectLater(
      AttachmentVault.cache(source: source, cachePath: '${link.path}/new/file'),
      throwsStateError,
    );
    expect(await Directory('${target.path}/new').exists(), false);
    await expectLater(
      AttachmentVault.cache(
        source: source,
        cachePath: '${root.path}/new/../escape/file',
      ),
      throwsStateError,
    );
    expect(await Directory('${root.path}/new').exists(), false);
    final cached = File('${target.path}/existing');
    await cached.writeAsString('protected');
    await expectLater(
      AttachmentVault.hasCache('${link.path}/existing'),
      throwsStateError,
    );
  });

  test('源文件读取失败不覆盖已提交缓存，并清除本次未提交残片', () async {
    final target = File('${root.path}/cache');
    await target.writeAsString('已提交缓存', flush: true);
    await expectLater(
      AttachmentVault.cache(
        source: File('${root.path}/missing'),
        cachePath: target.path,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await target.readAsString(), '已提交缓存');
    expect(await File('${target.path}.part').exists(), false);
  });

  test('拒绝缓存目标链接和临时文件链接', () async {
    final source = File('${root.path}/source');
    await source.writeAsString('source');
    final target = '${root.path}/cache';
    await Link(target).create(source.path);
    await expectLater(
      AttachmentVault.cache(source: source, cachePath: target),
      throwsStateError,
    );
    await Link(target).delete();
    await Link('$target.part').create(source.path);
    await expectLater(
      AttachmentVault.cache(source: source, cachePath: target),
      throwsStateError,
    );
    expect(await source.readAsString(), 'source');
  });
}

// 归并聊天原有回归，保留各来源用例、断言及独立生命周期。 / The original regression testing of the chat is retained, and each source use case, assertions and independent lifecycle are retained.

// 验证拍摄页手势提示及三分钟录像上限。 / Verify the gesture prompts on the shooting page and the upper limit of three-minute video recording.

class _CaptureCamera extends CameraPlatform {
  final start = Completer<void>();
  final errors = StreamController<CameraErrorEvent>.broadcast();
  final disposed = <int>[];
  int opened = 0;
  int stopped = 0;

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(name: 'fixture', lensDirection: CameraLensDirection.back, sensorOrientation: 0),
  ];

  @override
  Future<int> createCameraWithSettings(CameraDescription camera, MediaSettings settings) async =>
      ++opened;

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => const Stream.empty();

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => errors.stream;

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(CameraInitializedEvent(cameraId, 16, 9, ExposureMode.auto,
          false, FocusMode.auto, false));

  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async {}

  @override
  Widget buildPreview(int cameraId) {
    expect(disposed, isNot(contains(cameraId)));
    return SizedBox(key: ValueKey('camera-$cameraId'));
  }

  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) => start.future;

  @override
  Future<XFile> stopVideoRecording(int cameraId) async {
    stopped++;
    return XFile('/fixture.mp4');
  }

  @override
  Future<void> dispose(int cameraId) async => disposed.add(cameraId);
}

void _registerCameraCapture() {
  test('应用内录像唯一上限为三分钟', () {
    expect(CameraCapturePage.maximumVideoDuration, const Duration(minutes: 3));
  });

  testWidgets('拍摄页明确展示点按拍照和长按录像手势', (tester) async {
    await tester.pumpWidget(const TestLanguageApp(home: CameraCapturePage()));
    await tester.pump();
    expect(find.text('点按拍照，长按录像'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-camera-shutter')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('录像启动未返回时松手仍只停止一次', (tester) async {
    final previous = CameraPlatform.instance, camera = _CaptureCamera();
    CameraPlatform.instance = camera;
    addTearDown(() => CameraPlatform.instance = previous);
    PickedMediaFile? captured;
    await tester.pumpWidget(TestLanguageApp(
      home: Builder(builder: (context) => TextButton(
        onPressed: () async {
          captured = await Navigator.of(context).push<PickedMediaFile>(
            MaterialPageRoute(builder: (_) => const CameraCapturePage()),
          );
        },
        child: const Text('fixture'),
      )),
    ));
    await tester.tap(find.text('fixture'));
    await tester.pumpAndSettle();
    final shutter = find.byKey(const ValueKey('chat-camera-shutter'));
    final gesture = await tester.startGesture(tester.getCenter(shutter));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    expect(camera.stopped, 0);
    camera.start.complete();
    await tester.pumpAndSettle();
    expect(camera.stopped, 1);
    expect(captured?.kind, ChatMessageKind.video);
  });

  testWidgets('切后台先撤下预览，回前台只挂载新控制器', (tester) async {
    final previous = CameraPlatform.instance, camera = _CaptureCamera();
    CameraPlatform.instance = camera;
    addTearDown(() => CameraPlatform.instance = previous);
    await tester.pumpWidget(const TestLanguageApp(home: CameraCapturePage()));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('camera-1')), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byKey(const ValueKey('camera-1')), findsNothing);
    expect(camera.disposed, [1]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('camera-2')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

// 验证全屏图片查看结构及保存成功和失败提示。 / Verify the full-screen picture view structure and save success and failure prompts.

// 用不存在的路径:widget 测试里解码真实图片会挂起 fake-async 时钟;errorBuilder / Use a non-existent path: decoding real pictures in the widget test will hang fake-async clock; errorBuilder
// 同步渲染占位,足以验证结构与保存流程。真实内联渲染以真机/集成为准。 / Synchronous rendering is enough to verify the structure and saving process. Real inline rendering is subject to the real machine/integration.
void _registerImageViewerPage() {
  testWidgets('ImageViewerPage 结构完整,保存按钮调用注入 saver 并提示成功', (tester) async {
    String? savedPath;
    String? savedName;
    await tester.pumpWidget(
      TestLanguageApp(
        home: ImageViewerPage(
          filePath: '/tmp/gmb-viewer-none.png',
          fileName: 'photo.png',
          onSaveToGallery: ({required filePath, required fileName}) async {
            savedPath = filePath;
            savedName = fileName;
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);

    await tester.tap(find.byIcon(Icons.download_rounded));
    await tester.pump();

    expect(savedPath, '/tmp/gmb-viewer-none.png');
    expect(savedName, 'photo.png');
    expect(find.text('已保存到相册'), findsOneWidget);
  });

  testWidgets('ImageViewerPage 保存失败时提示失败', (tester) async {
    await tester.pumpWidget(
      TestLanguageApp(
        home: ImageViewerPage(
          filePath: '/tmp/gmb-viewer-none2.png',
          fileName: 'none.png',
          onSaveToGallery: ({required filePath, required fileName}) async =>
              false,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.download_rounded));
    await tester.pump();
    expect(find.text('保存失败'), findsOneWidget);
  });
}

// 验证九图或单视频选择、取消及混选和非法文件拒绝。 / Verify the selection, cancellation and mixed selection of nine pictures or single videos and the rejection of illegal documents.

void _registerMediaPicker() {
  Future<List<PickedMediaFile>> pick(
    WidgetTester tester,
    List<XFile> files,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      TestLanguageApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    return MediaPicker(pickGallery: (_) async => files).gallery(context);
  }

  testWidgets('相册一次可返回一至九张照片并保持顺序', (tester) async {
    final files = [
      for (var index = 0; index < 9; index++) XFile('/tmp/photo-$index.jpg'),
    ];
    final result = await pick(tester, files);
    expect(result, hasLength(9));
    expect(result.every((item) => item.kind == ChatMessageKind.image), isTrue);
    expect(result.first.fileName, 'photo-0.jpg');
    expect(result.last.fileName, 'photo-8.jpg');
  });

  testWidgets('相册一次可返回一个视频', (tester) async {
    final result = await pick(tester, [XFile('/tmp/clip.mp4')]);
    expect(result.single.kind, ChatMessageKind.video);
    expect(result.single.mime, 'video/mp4');
  });

  testWidgets('取消相册返回空列表', (tester) async {
    expect(await pick(tester, const []), isEmpty);
  });

  testWidgets('图片与视频混选失败关闭', (tester) async {
    expect(
      () => pick(tester, [XFile('/tmp/photo.jpg'), XFile('/tmp/clip.mp4')]),
      throwsA(isA<FormatException>()),
    );
  });

  testWidgets('十张照片超过上限失败关闭', (tester) async {
    expect(
      () => pick(tester, [
        for (var index = 0; index < 10; index++) XFile('/tmp/photo-$index.jpg'),
      ]),
      throwsA(isA<FormatException>()),
    );
  });

  testWidgets('非图片视频文件失败关闭', (tester) async {
    expect(
      () => pick(tester, [XFile('/tmp/document.pdf')]),
      throwsA(isA<FormatException>()),
    );
  });

  testWidgets('XFile 自带 MIME 优先采用', (tester) async {
    final result = await pick(tester, [
      XFile('/tmp/noext', mimeType: 'image/png'),
    ]);
    expect(result.single.mime, 'image/png');
    expect(result.single.kind, ChatMessageKind.image);
  });
}

// 验证语音上限及未下载消息使用既有附件入口。 / Verify the upper limit of voice and use the existing attachment entrance for undownloaded messages.

void _registerVoiceMessagePlayer() {
  test('语音单条唯一上限为三分钟', () {
    expect(VoiceRecorder.defaultMaximumDuration, const Duration(minutes: 3));
  });

  testWidgets('未到达的语音气泡显示下载入口并走既有附件回调', (tester) async {
    var downloads = 0;
    const message =
        Message.audio(
              id: 'audio-1',
              authorId: 'peer',
              source: '',
              duration: Duration(seconds: 12),
            )
            as AudioMessage;
    await tester.pumpWidget(
      TestLanguageApp(
        home: Scaffold(
          body: VoiceMessagePlayer(
            message: message,
            isSentByMe: false,
            onResolvePath: () async {
              downloads++;
              return null;
            },
          ),
        ),
      ),
    );

    expect(find.text('12″'), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-audio-audio-1')));
    await tester.pump();
    expect(downloads, 1);
  });
}

void _runMediaViewer() {
  group("conversation/camera_capture_test", _registerCameraCapture);
  group("conversation/image_viewer_page_test", _registerImageViewerPage);
  group("conversation/media_picker_test", _registerMediaPicker);
  group("conversation/voice_message_player_test", _registerVoiceMessagePlayer);
}

// 以真实MLS验证群控制及按冻结设备路由持久化附件投递。 / With real MLS verification group control and persistent attachment delivery by frozen device routing.

Future<GroupState> _joinedDirectGroup(
  TestMlsDevice sender,
  List<TestMlsDevice> receivers,
  List<MlsKeyPackage> packages,
) async {
  final created = await sender.crypto.withMessage(
    'group-bootstrap',
    () => sender.crypto.createGroup(''),
  );
  final staged = await sender.crypto.withMessage(
    'group-bootstrap',
    () => sender.crypto.addMembers(created.groupId, packages),
  );
  expect((await sender.crypto.groupState(created.groupId)).epoch, 0);
  expect(staged.epoch, 0);
  await sender.crypto.finishCommit('group-bootstrap', accepted: true);
  for (final receiver in receivers) {
    await receiver.crypto.withMessage(
      'group-welcome',
      () => receiver.crypto.groupProcess(staged.welcome!),
    );
  }
  return sender.crypto.groupState(created.groupId);
}

void _runRuntimeAttachment() {
  test('真实MLS同epoch改名A到B再到A，每次控制都实际应用', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a'),
        b = await createTestMlsDevice(dir, 'b', cid: 'CID-B');
    final store = ChatStore(), account = '0x${'33' * 32}';
    Future<ChatBindingFenceToken> token(String user) =>
        store.activateBindingFence(
          ChatBinding(
            userId: user,
            accountId: account,

            bindingScope: '0x${'44' * 32}',
          ),
        );
    final receiver = ChatGroupFlow(
      crypto: b.crypto,
      store: store,
      bindingToken: await token('CID-B'),
      ownerUserId: 'CID-B',
      userId: 'CID-B',
      currentAccountId: account,
      localDeviceId: b.identity.deviceId,
      submitCommit: (_) async => throw StateError('收件端不得提交 Commit'),
      deliverer: (message, _, _, _) async => ChatDeliveryResult(
        messageId: message.messageId,
        state: ChatMessageDeliveryState.sent,
      ),
    );
    final ids = <String>[];
    final sender = ChatGroupFlow(
      crypto: a.crypto,
      store: store,
      bindingToken: await token('CID-A'),
      ownerUserId: 'CID-A',
      userId: 'CID-A',
      currentAccountId: account,
      localDeviceId: a.identity.deviceId,
      submitCommit: (frame) async {
        for (final message in frame.messages) {
          final delivery = message.deliveries.single;
          delivery.openmlsCiphertext = message.messageId.endsWith('-welcome')
              ? frame.groupWelcome
              : frame.commit;
          await receiver.processIncomingGroupMessage(message.writeToBuffer());
        }
      },
      deliverer: (message, bytes, _, _) async {
        ids.add(message.messageId);
        expect(message.groupEpoch.toInt(), 1);
        expect(message.recipientDeviceId, a.identity.deviceId);
        final delivered = EncryptedMessage.fromBuffer(bytes)
          ..clearGroupEpoch();
        delivered.deliveries.single.recipient = Recipient(
          userId: b.identity.userId, deviceId: b.identity.deviceId,
        );
        await receiver.processIncomingGroupMessage(delivered.writeToBuffer());
        return ChatDeliveryResult(
          messageId: message.messageId,
          state: ChatMessageDeliveryState.sent,
        );
      },
    );
    const group = 'grp:CID-A:rename';
    await sender.createGroup(
      groupId: group,
      name: '原名',
      userId: 'CID-A',
      localDeviceId: a.identity.deviceId,
      invitees: [await b.crypto.createKeyPackage(b.identity)],
    );
    ids.clear();
    for (final name in ['A', 'B', 'A']) {
      await sender.renameGroup(group, name);
      expect((await store.readGroup('CID-B', group))!.name, name);
    }
    expect(ids.toSet(), hasLength(3));
    expect((await a.crypto.groupState(group)).epoch, 1);
  });
  for (final (kind, label) in [
    (ChatMessageKind.text, '文字'),
    (ChatMessageKind.sticker, '贴纸'),
    (ChatMessageKind.transfer, '转账'),
  ]) {
    test('真实MLS已确认组的待发$label为每台设备保存应用密文，重试不覆盖', () async {
      final dir = await createMlsTestDirectory(),
          a = await createTestMlsDevice(dir, 'a');
      final receivers = [
        await createTestMlsDevice(dir, 'b', cid: 'CID-B'),
        await createTestMlsDevice(dir, 'c', cid: 'CID-B'),
      ];
      final store = ChatStore(), account = '0x${'33' * 32}';
      final token = await store.activateBindingFence(
        ChatBinding(
          userId: 'CID-A',
          accountId: account,

          bindingScope: '0x${'44' * 32}',
        ),
      );
      final payload = switch (kind) {
        ChatMessageKind.sticker => ChatContent.sticker(
          packId: 'fluent3d',
          stickerId: 'grinning_face',
        ),
        ChatMessageKind.transfer => ChatContent.transfer(
          WalletTransferReference(
            genesisHash: '0x${'44' * 32}',
            txHash: '0x${'55' * 32}',
            payerAccount: account,
            recipientAccount: '0x${'66' * 32}',
            amountFen: BigInt.from(12850),
          ),
        ),
        _ => ChatContent.text('hello'),
      };
      await store.savePendingOutgoingMessage(
        bindingToken: token,
        ownerUserId: 'CID-A',
        currentAccountId: account,
        localMessageId: 'pending:devices',
        conversationId: 'direct-devices',
        recipientUserId: 'CID-B',
        messageKind: payload.kind,
        payload: ChatPayloadCodec.encode(payload),
        createdAtMillis: 1234,
      );
      final packages = <MlsKeyPackage>[];
      for (final receiver in receivers) {
        packages.add(await receiver.crypto.createKeyPackage(receiver.identity));
      }
      final audience = await _joinedDirectGroup(a, receivers, packages);
      final flow = ChatFlow(
        groupIdBytes: mlsGroupIdBytes(audience.groupId),
        crypto: a.crypto,
        store: store,
        bindingToken: token,
        ownerUserId: 'CID-A',
        currentAccountId: account,
        deliveryScheduler: (_, _) {},
        deliverer: (_, _, _, _) async => throw StateError('队列持久化阶段不得联网'),
      );
      await flow.sendPayload(
        conversationId: 'direct-devices',
        senderUserId: 'CID-A',
        senderDeviceId: a.identity.deviceId,
        payload: ChatPayload.encode(payload),
        pendingLocalMessageId: 'pending:devices',
        createdAtMillis: 1234,
      );
      final queued = await store.readQueuedMessages(
        bindingToken: token,
        ownerUserId: 'CID-A',
      );
      expect(queued, hasLength(2));
      expect(queued.map((q) => q.messageId).toSet(), hasLength(2));
      expect(
        await store.readMessages(
          ownerUserId: 'CID-A',
          currentAccountId: account,
          conversationId: 'direct-devices',
        ),
        hasLength(1),
      );
      for (final receiver in receivers) {
        var applications = 0;
        for (final item in queued) {
          final message = EncryptedMessage.fromBuffer(item.messageBytes);
          if (message.recipientDeviceId != receiver.identity.deviceId) {
            continue;
          }
          final received = await receiver.crypto.withMessage(
            message.messageId,
            () => receiver.crypto.groupProcess(
              mlsWireMessageFromEncryptedMessage(message),
            ),
          );
          if (received.kind == GroupInboundKind.application) {
            applications++;
            final decoded = ChatPayloadCodec.decode(
              utf8.decode(received.plaintext!),
            );
            expect(decoded.kind, payload.kind);
            if (kind == ChatMessageKind.transfer) {
              expect(decoded.transfer, payload.transfer);
              expect(
                received.senderMemberIdentity,
                'CID-A:${a.identity.deviceId}',
              );
            }
          }
          await receiver.crypto.acknowledgeMessage(message.messageId);
          final replay = await receiver.crypto.withMessage(
            message.messageId,
            () => receiver.crypto.groupProcess(
              mlsWireMessageFromEncryptedMessage(message),
            ),
          );
          expect(replay.status, GroupProcessStatus.stale);
        }
        expect(applications, 1);
      }
    });
  }

  useIsolatedChatIsar();
  requireMlsTestLibrary();

  test('真实MLS附件控制为已确认组的两台收件设备分别持久化投递条目', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a');
    final receivers = [
      await createTestMlsDevice(dir, 'b', cid: 'CID-B'),
      await createTestMlsDevice(dir, 'c', cid: 'CID-B'),
    ];
    final packages = <MlsKeyPackage>[];
    for (final receiver in receivers) {
      packages.add(
        await receiver.crypto.createKeyPackage(
          receiver.identity,
          lastResort: true,
        ),
      );
    }
    final database = ChatStore();
    final account = '0x${'33' * 32}';
    final token = await database.activateBindingFence(
      ChatBinding(
        userId: a.identity.userId,
        accountId: account,

        bindingScope: '0x${'44' * 32}',
      ),
    );
    final tasks = <Future<void> Function()>[];
    final controls = <ChatContent>[];
    final audience = await _joinedDirectGroup(a, receivers, packages);
    final flow = ChatFlow<ChatBindingFenceToken>(
      groupIdBytes: mlsGroupIdBytes(audience.groupId),
      crypto: a.crypto,
      store: database,
      bindingToken: token,
      ownerUserId: a.identity.userId,
      currentAccountId: account,
      deliveryScheduler: (_, delivery) => tasks.add(delivery),
      deliverer: (message, bytes, user, device) async {
        final receiver = receivers.singleWhere(
          (r) => r.identity.deviceId == device,
        );
        final result = await receiver.crypto.withMessage(
          message.messageId,
          () => receiver.crypto.groupProcess(
            mlsWireMessageFromEncryptedMessage(message),
          ),
        );
        if (result.kind == GroupInboundKind.application) {
          controls.add(ChatPayloadCodec.decode(utf8.decode(result.plaintext!)));
        }
        return ChatDeliveryResult(
          messageId: message.messageId,
          state: ChatMessageDeliveryState.sent,
        );
      },
    );
    const conversation = 'direct-two-devices';
    Future<List<ChatQueuedMessage>> queued() => database.readQueuedMessages(
      bindingToken: token,
      ownerUserId: a.identity.userId,
      conversationId: conversation,
    );
    expect(await queued(), isEmpty);
    final source = File('${a.root.path}/source'),
        cipher = File('${a.root.path}/cipher');
    await source.writeAsBytes([1, 2, 3], flush: true);
    final roster = [...audience.memberIdentities]..sort();
    final content = await a.attachment().seal(
      attachmentId: 'file-1',
      byteSize: 3,
      source: source,
      target: cipher,
      members: roster,
      keyPackages: packages,
      contentBuilder: (d) => createTestMediaContent(d, 3),
    );
    await flow.sendPayload(
      conversationId: conversation,
      senderUserId: a.identity.userId,
      senderDeviceId: a.identity.deviceId,
      payload: ChatPayload.encode(content),
      createdAtMillis: 1234,
    );
    final media = await queued();
    expect(media.length, 2);
    expect(media.map((m) => m.messageId).toSet().length, 2);
    final envelopes = media
        .map((m) => EncryptedMessage.fromBuffer(m.messageBytes))
        .toList();
    expect(
      envelopes.map((m) => m.recipientDeviceId).toSet(),
      receivers.map((r) => r.identity.deviceId).toSet(),
    );
    expect(envelopes.first.openmlsCiphertext, envelopes.last.openmlsCiphertext);
    await tasks.removeAt(0)();
    expect(controls.length, 2);
    expect(
      controls.every((c) => c.attachmentGroupId == content.attachmentGroupId),
      true,
    );
    expect(
      (await a.crypto.groupState(audience.groupId)).memberIdentities.toSet(),
      roster.toSet(),
    );
  });
}

// 以真实MLS验证多设备分块附件、持久确认及篡改和错序拒绝。 / Use real MLS to verify multi-device block attachments, persistent confirmation and tampering and wrong order rejection.

void _runMlsAttachment() {
  requireMlsTestLibrary();

  test('原48字节验收文件在两台隔离MLS设备双向封装并逐字恢复', () async {
    final dir = await createMlsTestDirectory();
    final a = await createTestMlsDevice(dir, 'a');
    final b = await createTestMlsDevice(dir, 'b', cid: 'CID-B');
    final bytes = utf8.encode(
      'Citizen Chat acceptance Q74 / Android to iPhone\n',
    );
    expect(bytes, hasLength(48));
    final devices = [a, b];
    final roster =
        devices
            .map(
              (device) =>
                  '${device.identity.userId}:${device.identity.deviceId}',
            )
            .toList()
          ..sort();
    for (final (sender, receiver, id) in [(a, b, 'file-a'), (b, a, 'file-b')]) {
      final source = await File(
        '${sender.root.path}/$id.txt',
      ).writeAsBytes(bytes);
      final cipher = File('${sender.root.path}/$id.cipher');
      final package = await receiver.crypto.createKeyPackage(
        receiver.identity,
        lastResort: true,
      );
      final control = await sender.attachment().seal(
        attachmentId: id,
        byteSize: bytes.length,
        source: source,
        target: cipher,
        members: roster,
        keyPackages: [package],
        contentBuilder: (value) =>
            createTestMediaContent(value, bytes.length, id: id),
      );
      expect(control.attachmentChunkCount, 1);
      final restored = await receiver.attachment().open(
        content: control,
        cipher: cipher,
        target: File('${receiver.root.path}/$id.restored'),
      );
      expect(await restored.readAsBytes(), bytes);
      await receiver.attachment().finish(control.attachmentGroupId!);
    }
  });

  test('原48字节附件沿同一描述跨257个收件叶子，双向验证Welcome旁件', () async {
    final dir = await createMlsTestDirectory();
    final a = await createTestMlsDevice(dir, 'side-a', cid: 'CID-A');
    final b = await createTestMlsDevice(dir, 'side-b', cid: 'CID-B');
    final additional = <MlsKeyPackage>[];
    for (var i = 0; i < 256; i++) {
      final device = await createTestMlsDevice(dir, 'leaf-$i', cid: 'CID-TEST-$i');
      additional.add(await device.crypto.createKeyPackage(device.identity));
    }
    final bytes = utf8.encode('Citizen Chat acceptance Q74 / Android to iPhone\n');
    final roster = [
      '${a.identity.userId}:${a.identity.deviceId}',
      '${b.identity.userId}:${b.identity.deviceId}',
      for (final package in additional) '${package.userId}:${package.deviceId}',
    ]..sort();
    final watch = Stopwatch()..start();
    for (final (sender, receiver, id) in [(a, b, 'group-file-a'), (b, a, 'group-file-b')]) {
      final started = watch.elapsedMicroseconds;
      final source = await File('${sender.root.path}/$id.txt').writeAsBytes(bytes);
      final cipher = File('${sender.root.path}/$id.cipher');
      final package = await receiver.crypto.createKeyPackage(receiver.identity);
      List<int>? sidecar;
      final control = await sender.attachment().seal(
        attachmentId: id, byteSize: bytes.length, source: source, target: cipher,
        members: roster, keyPackages: [package, ...additional],
        contentBuilder: (d) {
          final blob = sidecar ??= utf8.encode(jsonEncode([
            base64UrlEncode(d.welcome).replaceAll('=', ''), d.members,
          ]));
          return ChatContent.media(
            kind: ChatMessageKind.file, attachmentId: id, fileName: '$id.txt', mime: 'text/plain',
            byteSize: bytes.length, attachmentChatEpoch: 1, attachmentGroupId: d.groupId,
            attachmentWelcome: '', attachmentMemberIdentities: const [], senderIdentity: d.sender,
            attachmentChunkCount: d.chunkCount, plainSha256: d.plainSha256,
            cipherByteSize: d.cipherByteSize, cipherSha256: d.cipherSha256,
            groupSidecar: (size: blob.length, sha256: crypto.sha256.convert(blob).toString(),
                rosterSha256: chatAttachmentRosterDigest(d.members)),
          );
        },
      );
      final parsed = ChatPayloadCodec.decode(ChatPayloadCodec.encode(control));
      expect(parsed.attachmentId, id);
      expect(parsed.attachmentWelcome, isEmpty);
      expect(parsed.attachmentMemberIdentities, isEmpty);
      final descriptor = await File('${receiver.root.path}/$id.roster').writeAsBytes(sidecar!);
      final recovered = await receiver.attachment().open(
        content: parsed, cipher: cipher, groupSidecar: descriptor,
        target: File('${receiver.root.path}/$id.restored'),
      );
      expect(await recovered.readAsBytes(), bytes);
      await receiver.attachment().finish(parsed.attachmentGroupId!);
      debugPrintSynchronously('group_sidecar scoped_leaves=257 decoded_devices=1 bytes=48 '
          'elapsed_us=${watch.elapsedMicroseconds - started} code=ok');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('真实MLS三设备附件组，分块精确复原且不推进普通聊天链', () async {
    final dir = await createMlsTestDirectory();
    final a = await createTestMlsDevice(dir, 'a'),
        b = await createTestMlsDevice(dir, 'b'),
        c = await createTestMlsDevice(dir, 'c', cid: 'CID-B');
    final packages = [
      await b.crypto.createKeyPackage(b.identity, lastResort: true),
      await c.crypto.createKeyPackage(c.identity, lastResort: true),
    ];
    await a.crypto.withMessage(
      'chat-create',
      () => a.crypto.createGroup('ordinary-chat'),
    );
    final added = await a.crypto.withMessage(
      'chat-add',
      () => a.crypto.addMembers('ordinary-chat', packages),
    );
    await a.crypto.finishCommit('chat-add', accepted: true);
    await b.crypto.withMessage(
      'chat-join',
      () => b.crypto.groupProcess(added.welcome!),
    );
    final chatBefore = await a.crypto.groupState('ordinary-chat');
    final source = File('${a.root.path}/source');
    const size = 2 * MlsAttachment.chunkBytes + 37;
    final bytes = Uint8List.fromList(List.generate(size, (i) => i % 251));
    await source.writeAsBytes(bytes, flush: true);
    final cipher = File('${a.root.path}/cipher');
    final roster = [
      a.identity,
      b.identity,
      c.identity,
    ].map((i) => '${i.userId}:${i.deviceId}').toList()..sort();
    final control = await a.attachment().seal(
      attachmentId: 'file-1',
      byteSize: size,
      source: source,
      target: cipher,
      members: roster,
      keyPackages: packages,
      contentBuilder: (d) => createTestMediaContent(d, size),
    );
    expect(control.attachmentChunkCount, 3);
    expect(
      control.cipherByteSize,
      lessThanOrEqualTo(size + 3 * MlsAttachment.frameOverhead),
    );
    expect(
      (await a.crypto.groupState('ordinary-chat')).epoch,
      chatBefore.epoch,
    );
    for (final receiver in [b, c]) {
      final output = File('${receiver.root.path}/plain');
      final decoded = await receiver.attachment().open(
        content: control,
        cipher: cipher,
        target: output,
      );
      expect(await decoded.readAsBytes(), bytes);
      await receiver.attachment().finish(control.attachmentGroupId!);
      await expectLater(
        receiver.crypto.groupState(control.attachmentGroupId!),
        throwsA(isA<MlsException>()),
      );
      expect(
        (await receiver.store.readIdentity()).publicKey,
        receiver.identity.publicKey,
      );
      await expectLater(
        receiver.attachment().open(
          content: control,
          cipher: cipher,
          target: output,
        ),
        throwsStateError,
      );
    }
    await expectLater(
      a.crypto.groupState(control.attachmentGroupId!),
      throwsA(isA<MlsException>()),
    );
    final ordinary = await a.crypto.withMessage(
      'ordinary-after-file',
      () => a.crypto.groupCreateMessage('ordinary-chat', utf8.encode('普通聊天继续')),
    );
    final received = await b.crypto.withMessage(
      'ordinary-receive',
      () => b.crypto.groupProcess(ordinary),
    );
    expect(utf8.decode(received.plaintext!), '普通聊天继续');
    expect(
      received.senderMemberIdentity,
      '${a.identity.userId}:${a.identity.deviceId}',
    );
  });

  for (final committed in [false, true]) {
    test('真实块flush后确认${committed ? '已提交' : '未提交'}中断，恢复原帧与紧凑游标', () async {
      final dir = await createMlsTestDirectory(),
          a = await createTestMlsDevice(dir, 'a'),
          b = await createTestMlsDevice(dir, 'b');
      final package = await b.crypto.createKeyPackage(
        b.identity,
        lastResort: true,
      );
      final roster = [
        '${a.identity.userId}:${a.identity.deviceId}',
        '${b.identity.userId}:${b.identity.deviceId}',
      ]..sort();
      final source = File('${a.root.path}/source'),
          cipher = File('${a.root.path}/cipher');
      const size = 3 * MlsAttachment.chunkBytes + 15;
      await source.writeAsBytes(
        List.generate(size, (i) => i % 239),
        flush: true,
      );
      final bindings = MlsBindings.load();
      var interrupted = false;
      final hooked = MlsStateStore(
        a.store.directory,
        ownerUserId: a.identity.userId,
        debugCallJson: (request) {
          if (request['action'] == 'confirm_attachment_chunk' && !interrupted) {
            interrupted = true;
            if (committed) bindings.callJson(bindings.store, request);
            throw StateError('合成确认中断');
          }
          return bindings.callJson(bindings.store, request);
        },
      );
      Future<ChatContent> seal(MlsAttachment engine) => engine.seal(
        attachmentId: 'file-1',
        byteSize: size,
        source: source,
        target: cipher,
        members: roster,
        keyPackages: [package],
        contentBuilder: (d) => createTestMediaContent(d, size),
      );
      await expectLater(seal(a.attachment(state: hooked)), throwsStateError);
      final prefix = await cipher.readAsBytes();
      final nativeBefore = await a.store
          .attachmentAction('attachment_progress', {
            'group_id': MlsAttachment.groupId(
              roster.firstWhere((m) => m.endsWith(a.identity.deviceId)),
              'file-1',
            ),
          });
      expect(nativeBefore['next_chunk'], committed ? 1 : 0);
      final control = await seal(a.attachment());
      final complete = await cipher.readAsBytes();
      expect(complete.sublist(0, prefix.length), prefix);
      final state =
          jsonDecode(await File('${a.store.path}/state.bin').readAsString())
              as Map;
      expect(
        (state['results'] as Map).values.where(
          (v) => (v as Map)['request']['group_id'] == control.attachmentGroupId,
        ),
        isEmpty,
      );
      final output = await b.attachment().open(
        content: control,
        cipher: cipher,
        target: File('${b.root.path}/plain'),
      );
      expect(await MlsAttachment.digest(output), control.plainSha256);
      await b.attachment().finish(control.attachmentGroupId!);
    });
  }

  for (final committed in [false, true]) {
    test('真实接收块flush后确认${committed ? '已提交' : '未提交'}中断只恢复原结果', () async {
      final dir = await createMlsTestDirectory(),
          a = await createTestMlsDevice(dir, 'a'),
          b = await createTestMlsDevice(dir, 'b');
      final package = await b.crypto.createKeyPackage(
        b.identity,
        lastResort: true,
      );
      final roster = [
        '${a.identity.userId}:${a.identity.deviceId}',
        '${b.identity.userId}:${b.identity.deviceId}',
      ]..sort();
      const size = 2 * MlsAttachment.chunkBytes + 17;
      final source = File('${a.root.path}/source'),
          cipher = File('${a.root.path}/cipher');
      await source.writeAsBytes(
        List.generate(size, (i) => i % 251),
        flush: true,
      );
      final control = await a.attachment().seal(
        attachmentId: 'file-1',
        byteSize: size,
        source: source,
        target: cipher,
        members: roster,
        keyPackages: [package],
        contentBuilder: (d) => createTestMediaContent(d, size),
      );
      final bindings = MlsBindings.load();
      var interrupted = false;
      final hooked = MlsStateStore(
        b.store.directory,
        ownerUserId: b.identity.userId,
        debugCallJson: (request) {
          if (request['action'] == 'confirm_attachment_chunk' && !interrupted) {
            interrupted = true;
            if (committed) bindings.callJson(bindings.store, request);
            throw StateError('合成接收确认中断');
          }
          return bindings.callJson(bindings.store, request);
        },
      );
      final target = File('${b.root.path}/plain');
      await expectLater(
        b
            .attachment(state: hooked)
            .open(content: control, cipher: cipher, target: target),
        throwsStateError,
      );
      final prefix = await target.readAsBytes();
      final progress = await b.store.attachmentAction('attachment_progress', {
        'group_id': control.attachmentGroupId!,
      });
      expect(progress['next_chunk'], committed ? 1 : 0);
      final originalIdentity = (await b.store.readIdentity()).publicKey;
      final restored = await b.attachment().open(
        content: control,
        cipher: cipher,
        target: target,
      );
      expect((await restored.readAsBytes()).sublist(0, prefix.length), prefix);
      expect(await MlsAttachment.digest(restored), control.plainSha256);
      expect((await b.store.readIdentity()).publicKey, originalIdentity);
      final pending = await b.crypto.pendingMessageResults(
        MlsAttachment.chunkMessageId(control.attachmentGroupId!, 0),
      );
      expect(pending, isEmpty);
      await b.attachment().finish(control.attachmentGroupId!);
    });
  }

  test('真实未确认结果不能改变输入，已消费前缀丢失或损坏均失败', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a'),
        b = await createTestMlsDevice(dir, 'b');
    final package = await b.crypto.createKeyPackage(
      b.identity,
      lastResort: true,
    );
    final roster = [
      '${a.identity.userId}:${a.identity.deviceId}',
      '${b.identity.userId}:${b.identity.deviceId}',
    ]..sort();
    final source = File('${a.root.path}/source'),
        cipher = File('${a.root.path}/cipher');
    const size = 2 * MlsAttachment.chunkBytes + 1;
    await source.writeAsBytes(List.filled(size, 7), flush: true);
    final bindings = MlsBindings.load();
    var once = false;
    final hooked = MlsStateStore(
      a.store.directory,
      ownerUserId: a.identity.userId,
      debugCallJson: (r) {
        final result = bindings.callJson(bindings.store, r);
        if (r['action'] == 'confirm_attachment_chunk' && !once) {
          once = true;
          throw StateError('合成提交后中断');
        }
        return result;
      },
    );
    Future<ChatContent> seal(MlsAttachment engine) => engine.seal(
      attachmentId: 'file-1',
      byteSize: size,
      source: source,
      target: cipher,
      members: roster,
      keyPackages: [package],
      contentBuilder: (d) => createTestMediaContent(d, size),
    );
    await expectLater(seal(a.attachment(state: hooked)), throwsStateError);
    final bytes = await cipher.readAsBytes();
    await cipher.delete();
    await expectLater(seal(a.attachment()), throwsStateError);
    bytes[bytes.length - 1] ^= 1;
    await cipher.writeAsBytes(bytes, flush: true);
    await expectLater(seal(a.attachment()), throwsStateError);
    await source.writeAsBytes(List.filled(size, 8), flush: true);
    await expectLater(seal(a.attachment()), throwsA(isA<MlsException>()));
  });

  test('身份变化、跨CID存储与未知设备包不能生成附件帧', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a'),
        b = await createTestMlsDevice(dir, 'b');
    final package = await b.crypto.createKeyPackage(
      b.identity,
      lastResort: true,
    );
    final source = File('${a.root.path}/source'),
        target = File('${a.root.path}/cipher');
    await source.writeAsBytes([1, 2, 3], flush: true);
    final roster = [
      '${a.identity.userId}:${a.identity.deviceId}',
      '${b.identity.userId}:${b.identity.deviceId}',
    ]..sort();
    Future<ChatContent> send(MlsAttachment engine, List<String> members) =>
        engine.seal(
          attachmentId: 'file-1',
          byteSize: 3,
          source: source,
          target: target,
          members: members,
          keyPackages: [package],
          contentBuilder: (d) => createTestMediaContent(d, 3),
        );
    await expectLater(
      send(
        a.attachment(
          current: () async {
            throw StateError('合成身份已切换');
          },
        ),
        roster,
      ),
      throwsStateError,
    );
    expect(await target.exists(), false);
    await expectLater(
      send(
        a.attachment(
          state: MlsStateStore(a.store.directory, ownerUserId: 'CID-B'),
        ),
        roster,
      ),
      throwsStateError,
    );
    await expectLater(
      send(a.attachment(), [roster.first, 'CID-X:${'00' * 32}']),
      throwsStateError,
    );
    expect(await target.exists(), false);
  });

  test('真实MLS拒绝篡改、帧错序、截断、伪造Welcome名册，拒绝附件Commit', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a');
    final receivers = [
      await createTestMlsDevice(dir, 'b'),
      await createTestMlsDevice(dir, 'c'),
      await createTestMlsDevice(dir, 'd'),
      await createTestMlsDevice(dir, 'e'),
    ];
    final packages = <MlsKeyPackage>[];
    for (final receiver in receivers) {
      packages.add(
        await receiver.crypto.createKeyPackage(
          receiver.identity,
          lastResort: true,
        ),
      );
    }
    final roster = [
      a.identity,
      ...receivers.map((r) => r.identity),
    ].map((i) => '${i.userId}:${i.deviceId}').toList()..sort();
    const size = MlsAttachment.chunkBytes + 37;
    final source = File('${a.root.path}/source'),
        cipher = File('${a.root.path}/cipher');
    await source.writeAsBytes(List.generate(size, (i) => i % 241), flush: true);
    final control = await a.attachment().seal(
      attachmentId: 'file-1',
      byteSize: size,
      source: source,
      target: cipher,
      members: roster,
      keyPackages: packages,
      contentBuilder: (d) => createTestMediaContent(d, size),
    );
    final original = await cipher.readAsBytes();
    final boundary = 4 + ByteData.sublistView(original).getUint32(0);
    final variants = [
      Uint8List.fromList(original)..[boundary - 1] ^= 1,
      Uint8List.fromList([
        ...original.sublist(boundary),
        ...original.sublist(0, boundary),
      ]),
      Uint8List.fromList(original.sublist(0, original.length - 1)),
    ];
    for (var index = 0; index < variants.length; index++) {
      final receiver = receivers[index];
      final bad = File('${receiver.root.path}/bad');
      await bad.writeAsBytes(variants[index], flush: true);
      final payload = copyTestMediaContent(
        control,
        cipherByteSize: variants[index].length,
        cipherSha256: await MlsAttachment.digest(bad),
      );
      final target = File('${receiver.root.path}/plain');
      await expectLater(
        receiver.attachment().open(
          content: payload,
          cipher: bad,
          target: target,
        ),
        throwsA(isA<Exception>()),
      );
      final p = await receiver.store.attachmentAction('attachment_progress', {
        'group_id': control.attachmentGroupId!,
      });
      expect(p['next_chunk'], index == 2 ? 1 : 0);
      // 完整描述不同的重试也不能接管该接收链。 / A retry with a different complete descriptor must not take over this receiving chain either.
      await expectLater(
        receiver.attachment().open(
          content: control,
          cipher: cipher,
          target: target,
        ),
        throwsA(isA<MlsException>()),
      );
    }
    final receiver = receivers.last;
    final lie = [...roster]
      ..remove(
        '${receivers.first.identity.userId}:${receivers.first.identity.deviceId}',
      );
    await expectLater(
      receiver.attachment().open(
        content: copyTestMediaContent(control, members: lie),
        cipher: cipher,
        target: File('${receiver.root.path}/plain'),
      ),
      throwsA(isA<MlsException>()),
    );
    await expectLater(
      receivers[0].crypto.withMessage(
        '${control.attachmentGroupId!}:remove',
        () => receivers[0].crypto.removeMembers(control.attachmentGroupId!, [
          roster.first,
        ]),
      ),
      throwsA(isA<MlsException>()),
    );
  });

  test('真实72MiB附件按块流式处理，归档状态不随文件正文增长', () async {
    final dir = await createMlsTestDirectory(),
        a = await createTestMlsDevice(dir, 'a'),
        b = await createTestMlsDevice(dir, 'b');
    final package = await b.crypto.createKeyPackage(
      b.identity,
      lastResort: true,
    );
    final source = File('${a.root.path}/large'),
        target = File('${a.root.path}/cipher');
    final file = await source.open(mode: FileMode.write);
    final block = Uint8List.fromList(
      List.generate(MlsAttachment.chunkBytes, (i) => i % 251),
    );
    try {
      for (var i = 0; i < 72; i++) {
        await file.writeFrom(block);
      }
      await file.flush();
    } finally {
      await file.close();
    }
    final bindings = MlsBindings.load();
    var confirmed = 0;
    final hooked = MlsStateStore(
      a.store.directory,
      ownerUserId: a.identity.userId,
      debugCallJson: (r) {
        final result = bindings.callJson(bindings.store, r);
        if (r['action'] == 'confirm_attachment_chunk') {
          confirmed++;
          expect(
            File('${a.store.path}/state.bin').lengthSync(),
            lessThan(256 * 1024),
          );
          final pending = bindings.callJson(bindings.store, {
            'state_store_dir': a.store.path,
            'user_id': a.identity.userId,
            'action': 'pending_results',
            'message_id': MlsAttachment.chunkMessageId(
              (r['attachment'] as Map)['group_id'] as String,
              confirmed - 1,
            ),
          });
          expect(pending['results'], isEmpty);
        }
        return result;
      },
    );
    final roster = [
      '${a.identity.userId}:${a.identity.deviceId}',
      '${b.identity.userId}:${b.identity.deviceId}',
    ]..sort();
    final control = await a
        .attachment(state: hooked)
        .seal(
          attachmentId: 'file-1',
          byteSize: 72 * MlsAttachment.chunkBytes,
          source: source,
          target: target,
          members: roster,
          keyPackages: [package],
          contentBuilder: (d) =>
              createTestMediaContent(d, 72 * MlsAttachment.chunkBytes),
        );
    expect(confirmed, 72);
    final output = await b.attachment().open(
      content: control,
      cipher: target,
      target: File('${b.root.path}/plain'),
    );
    expect(await MlsAttachment.digest(output), control.plainSha256);
    await b.attachment().finish(control.attachmentGroupId!);
    // 72MiB真实FFI包含144次块验密和磁盘提交，给予有限独立预算，断言不变。 / 72MiB real FFI contains 144 block verifications and disk submissions, giving a limited independent budget, and assertions unchanged.
  }, timeout: const Timeout(Duration(minutes: 3)));
}

// 验证密文块授权、HTTPS请求、长度及摘要和失败计量边界。 / Verify the secret block authorization, HTTPS request, length and summary and failure measurement boundary.

final class _FakeHttpAdapter implements ChatHttpAdapter {
  Uri? putUri;
  String? putToken;
  Uint8List? putBody;
  String? putHash;
  ChatHttpResponse? getResponse;
  bool disposed = false;
  int putStatus = 204;

  @override
  Future<ChatHttpResponse> putChunk({
    required Uri uri,
    required String bearerToken,
    required Uint8List body,
    required String cipherSha256,
  }) async {
    putUri = uri;
    putToken = bearerToken;
    putBody = body;
    putHash = cipherSha256;
    return ChatHttpResponse(
      statusCode: putStatus,
      headers: <String, String>{},
      body: Uint8List(0),
    );
  }

  @override
  Future<ChatHttpResponse> getChunk({
    required Uri uri,
    required String bearerToken,
    required int maximumBytes,
  }) async => getResponse!;

  @override
  Future<void> dispose() async => disposed = true;
}

ChatAccess _access() => ChatAccessFixture(
  realtimeUrl: Uri.parse('wss://chat.example.test/api/citizenserve/chat/realtime'),
  accessToken: 'signed-token',
  expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
);

void _runTransportAttachment() {
  test('密文块在宿主预检完成前零网络，按真实密文长度计量', () async {
    final gate = _ChunkGate(), adapter = _FakeHttpAdapter();
    final access = ChatAccessFixture(
      realtimeUrl: Uri.parse('wss://chat.example.test/api/citizenserve/chat/realtime'),
      accessToken: 'synthetic',
      expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
      resources: gate,
    );
    final transport = ChatAttachmentTransport(access: access, adapter: adapter);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final work = transport.putChunk(
      ownerCid: 'owner-a',
      attachmentId: 'attachment-a',
      chunkIndex: 0,
      bytes: bytes,
      cipherSha256: crypto.sha256.convert(bytes).toString(),
    );
    await Future<void>.delayed(Duration.zero);
    expect(adapter.putBody, isNull);
    expect(gate.bytes, 3);
    gate.wait.complete();
    await work;
    expect(adapter.putBody, bytes);
    expect(gate.finished, 1);
    await transport.dispose();
  });

  test('附件HTTP未知失败交付宿主，明确拒绝不冒充未知扣量', () async {
    for (final status in [503, 429]) {
      final gate = _ChunkGate()..wait.complete();
      final adapter = _FakeHttpAdapter()..putStatus = status;
      final access = ChatAccessFixture(
        realtimeUrl: Uri.parse('wss://chat.example.test/api/citizenserve/chat/realtime'),
        accessToken: 'synthetic',
        expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
        resources: gate,
      );
      final transport = ChatAttachmentTransport(
        access: access,
        adapter: adapter,
      );
      final bytes = Uint8List.fromList([1, 2, 3]);
      await expectLater(
        transport.putChunk(
          ownerCid: 'owner-a',
          attachmentId: 'attachment-a',
          chunkIndex: 0,
          bytes: bytes,
          cipherSha256: crypto.sha256.convert(bytes).toString(),
        ),
        throwsA(isA<ChatConnectionException>()),
      );
      expect(gate.accepted, false);
      expect(gate.uncertain, status == 503);
      expect(gate.finished, 1);
      await transport.dispose();
    }
  });

  test('附件编号拒绝点、路径穿越和越界块号，同端口派生HTTPS', () async {
    final access = ChatAccessFixture(
      realtimeUrl: Uri.parse('wss://chat.example.test:8443/api/citizenserve/chat/realtime'),
      accessToken: 'signed-token',
      expiresAtMillis: DateTime.now().millisecondsSinceEpoch + 300000,
    );
    expect(
      access.attachmentChunkUrl('owner-a', 'attachment-a', 0).toString(),
      'https://chat.example.test:8443/api/citizenserve/chat/attachments/owner-a/attachment-a/chunks/0',
    );
    for (final id in ['..', 'attachment.a', 'a/b', 'a?token']) {
      expect(
        () => access.attachmentChunkUrl('owner-a', id, 0),
        throwsArgumentError,
      );
    }
    expect(
      () => access.attachmentChunkUrl('owner-a', 'attachment-a', -1),
      throwsArgumentError,
    );
    expect(
      () => access.attachmentChunkUrl('owner-a', 'attachment-a', 0x100000000),
      throwsArgumentError,
    );
  });
  test('upload verifies ciphertext before exact HTTPS chunk request', () async {
    final adapter = _FakeHttpAdapter();
    final transport = ChatAttachmentTransport(
      access: _access(),
      adapter: adapter,
    );
    final bytes = Uint8List.fromList(<int>[1, 2, 3]);
    final digest = crypto.sha256.convert(bytes).toString();

    await transport.putChunk(
      ownerCid: 'owner-a',
      attachmentId: 'attachment-a',
      chunkIndex: 2,
      bytes: bytes,
      cipherSha256: digest,
    );
    expect(
      adapter.putUri.toString(),
      'https://chat.example.test/api/citizenserve/chat/attachments/owner-a/attachment-a/chunks/2',
    );
    expect(adapter.putToken, 'signed-token');
    expect(adapter.putBody, bytes);
    expect(adapter.putHash, digest);
    await transport.dispose();
    expect(adapter.disposed, isTrue);
  });

  test('download verifies length, response digest and actual bytes', () async {
    final bytes = Uint8List.fromList(<int>[4, 5, 6]);
    final digest = crypto.sha256.convert(bytes).toString();
    final adapter = _FakeHttpAdapter()
      ..getResponse = ChatHttpResponse(
        statusCode: 200,
        headers: <String, String>{
          'content-length': '${bytes.length}',
          'x-chat-cipher-sha256': digest,
        },
        body: bytes,
      );
    final transport = ChatAttachmentTransport(
      access: _access(),
      adapter: adapter,
    );
    expect(
      await transport.getChunk(
        ownerCid: 'owner-a',
        attachmentId: 'attachment-a',
        chunkIndex: 0,
        expectedBytes: bytes.length,
      ),
      bytes,
    );
    await transport.dispose();
  });

  test('invalid upload digest fails before any network I/O', () async {
    final adapter = _FakeHttpAdapter();
    final transport = ChatAttachmentTransport(
      access: _access(),
      adapter: adapter,
    );
    await expectLater(
      transport.putChunk(
        ownerCid: 'owner-a',
        attachmentId: 'attachment-a',
        chunkIndex: 0,
        bytes: Uint8List.fromList(<int>[1]),
        cipherSha256: 'invalid',
      ),
      throwsA(isA<ChatConnectionException>()),
    );
    expect(adapter.putUri, isNull);
    await transport.dispose();
  });
}

final class _ChunkGate implements ChatResourceFixture, SquareResourceLease {
  final wait = Completer<void>();
  int bytes = 0, finished = 0;
  bool? accepted;
  bool uncertain = false;
  @override
  Future<SquareResourceLease> reserve(
    String action, {
    AttachmentMetadata? attachment,
    int bytes = 0,
  }) async {
    expect(action, 'attachment_upload');
    this.bytes = bytes;
    await wait.future;
    return this;
  }

  @override
  void sent() {}
  @override
  void finish({
    ResourceUsage? receipt,
    Map<String, String>? headers,
    bool accepted = true,
    bool uncertain = false,
  }) {
    finished++;
    this.accepted = accepted;
    this.uncertain = uncertain;
  }

  @override
  void cancel() {}
}

// 验证附件会员许可、到期及精确大小边界不影响基础聊天。 / Verify that the attached membership license, expiration and exact size boundary do not affect the basic chat.

const _cidNumber = 'CN220-CTZN2-100000001-2026';
const _otherCidNumber = 'CN220-CTZN2-100000002-2026';

class _Membergate extends SquareApiClient {
  bool allowed = true;
  late int until;
  @override
  Future<SquareResourceAuthorization> fetchResourceAuthorization(
    SquareSession session,
  ) async => MembershipApi.decodeResourceAuthorization(
    resourceAuthorizationFixture(
      allowed: allowed,
      level: 'democracy',
      validUntil: until,
    ),
  );
}

void _runModels() {
  MembershipHost.current = const UserMembershipHost();
  const mib = 1024 * 1024;
  const policy = ChatMediaLimits();

  late SquareSession session;
  late _Membergate gate;
  late SubscriptionService service;
  late int now;

  setUp(() async {
    now = DateTime.now().millisecondsSinceEpoch;
    MembershipAccess.nowForTesting = () => now;
    session = SquareSession(
      deviceId: 'synthetic-device',
      sessionToken: 'synthetic-session',
      userIdentity: ServiceUserIdentity(
        cidNumber: _cidNumber,
        chainId: 'fixture-chain',
        genesisHash: '0x0000000000000000000000000000000000000000000000000000000000000000',
      ),

      accountId: 'synthetic-account',
      expiresAt: now + 360000,
    );
    gate = _Membergate()..until = now + 60000;
    service = SubscriptionService(api: gate);
    await service.authorizeResources(session, forceRefresh: true);
  });
  tearDown(() {
    MembershipAccess.invalidateCitizenAccount(session.accountId);
    MembershipAccess.nowForTesting = null;
  });

  test('会员模块唯一保存 CID 绑定的聊天附件权益', () {
    expect(MembershipAccess.chatFileMaxBytesFor(_cidNumber), 100 * mib);
    expect(MembershipAccess.chatFileMaxBytesFor(_otherCidNumber), 0);
  });

  test('撤下附件授权后，本机附件发送上限为零', () {
    MembershipAccess.markAttachmentAuthorizationUnavailable(_cidNumber);

    expect(MembershipAccess.chatFileMaxBytesFor(_cidNumber), 0);
  });

  test('非会员附件额度为零，文字没有媒体大小限制', () async {
    gate.allowed = false;
    await service.authorizeResources(session, forceRefresh: true);
    expect(MembershipAccess.chatFileMaxBytesFor(_cidNumber), 0);
    expect(policy.exceedsForKind(ChatMessageKind.file, 1), isTrue);
    expect(policy.exceedsForKind(ChatMessageKind.text, 1 << 40), isFalse);
  });
  test('会员门禁许可到期立即收回附件提示', () {
    now += 60000;
    expect(MembershipAccess.chatFileMaxBytesFor(_cidNumber), 0);
    expect(policy.exceedsForKind(ChatMessageKind.file, 1), isTrue);
  });

  test('聊天模块的媒体策略无状态读取会员模块当前上限', () {
    expect(policy.limitForKind(ChatMessageKind.image), 100 * mib);
    expect(policy.limitForKind(ChatMessageKind.video), 100 * mib);
    expect(policy.limitForKind(ChatMessageKind.file), 100 * mib);
    expect(policy.limitForKind(ChatMessageKind.audio), 100 * mib);
    expect(policy.limitForKind(ChatMessageKind.text), 0);
    expect(policy.limitForKind(ChatMessageKind.sticker), 0);
  });

  test('媒体精确边界由无状态策略执行，文字和贴纸不携带媒体字节', () {
    expect(policy.exceedsForKind(ChatMessageKind.image, 100 * mib), isFalse);
    expect(policy.exceedsForKind(ChatMessageKind.image, 100 * mib + 1), isTrue);
    expect(policy.exceedsForKind(ChatMessageKind.text, 1 << 40), isFalse);
    expect(policy.exceedsForKind(ChatMessageKind.sticker, 1 << 40), isFalse);
  });
}

void main() {
  group('media processor', _runMediaProcessor);
  group('media vault', _runMediaVault);
  group('media viewer', _runMediaViewer);
  group('runtime attachment', _runRuntimeAttachment);
  group('mls attachment', _runMlsAttachment);
  group('transport attachment', _runTransportAttachment);
  group('models', _runModels);
}
