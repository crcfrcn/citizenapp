import 'package:citizen_system/auth.dart' show ChatDevice;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:blurhash_dart/blurhash_dart.dart';
import 'package:camera/camera.dart';
import 'package:citizen_chat/frame.dart' show GroupWireReference;
import 'package:citizen_chat/message.dart';
import 'package:citizen_chat/mls.dart';
import 'package:citizen_chat/store.dart';
import 'package:citizen_chat/transport.dart';
import 'package:citizen_user/user.dart' show MembershipAccess;
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_chat_core/flutter_chat_core.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image/image.dart' as img;
import 'package:image_size_getter/file_input.dart';
import 'package:image_size_getter/image_size_getter.dart';
import 'package:just_audio/just_audio.dart';
import 'package:language/language.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:saver_gallery/saver_gallery.dart';
import 'package:video_player/video_player.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

// 展示聊天相机采集页面及原关闭流程。 / Display the chat camera collection page and the original closing process.

// 提供应用内拍照和限时录像，并在取消或退出时清理媒体。 / Provide in-app photos and time-limited videos, and clean up the media when canceling or exiting.

/// 打开 Chat 应用内拍摄页。点按拍照；长按开始录像，松开结束，最长三分钟。 / Open the shooting page in the Chat app. Click to take a photo; long press to start recording, release to end, up to three minutes.
Future<PickedMediaFile?> openChatCameraCapture(BuildContext context) {
  return Navigator.of(context).push<PickedMediaFile>(
    MaterialPageRoute(builder: (_) => const CameraCapturePage()),
  );
}

class CameraCapturePage extends StatefulWidget {
  const CameraCapturePage({super.key});

  static const maximumVideoDuration = chatMessageMaximumDuration;

  @override
  State<CameraCapturePage> createState() => _CameraCapturePageState();
}

class _CameraCapturePageState extends State<CameraCapturePage>
    with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  int _cameraIndex = 0;
  bool _initializing = true;
  bool _capturing = false;
  bool _recording = false;
  Duration _recordingDuration = Duration.zero;
  Timer? _recordingTimer;
  Stopwatch? _recordingStopwatch;
  Future<void>? _videoStartInFlight;
  Future<void>? _videoStopInFlight;
  Future<void>? _cameraPause;
  int? _shutterPointer;
  int _cameraEpoch = 0;
  bool _disposed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(_pauseCamera());
    } else if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_initialize(cameraIndex: _cameraIndex));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _recordingTimer?.cancel();
    unawaited(_pauseCamera());
    super.dispose();
  }

  Future<void> _initialize({int cameraIndex = 0}) async {
    final epoch = ++_cameraEpoch;
    if (mounted) {
      setState(() {
        _initializing = true;
        _error = null;
      });
    }
    try {
      await _cameraPause;
      if (_disposed || epoch != _cameraEpoch) return;
      final cameras = _cameras.isEmpty ? await availableCameras() : _cameras;
      if (_disposed || epoch != _cameraEpoch) return;
      if (cameras.isEmpty) throw StateError('设备没有可用摄像头');
      final index = cameraIndex.clamp(0, cameras.length - 1);
      final next = CameraController(
        cameras[index],
        ResolutionPreset.high,
        enableAudio: true,
      );
      try {
        await next.initialize();
      } catch (_) {
        await next.dispose();
        rethrow;
      }
      if (_disposed || epoch != _cameraEpoch) {
        await next.dispose();
        return;
      }
      final previous = _controller;
      setState(() {
        _controller = next;
        _cameras = cameras;
        _cameraIndex = index;
        _initializing = false;
      });
      if (previous != null) {
        await WidgetsBinding.instance.endOfFrame;
        await previous.dispose();
      }
    } catch (error) {
      if (mounted && !_disposed && epoch == _cameraEpoch) {
        setState(() {
          _initializing = false;
          _error = _cameraError(error);
        });
      }
    }
  }

  Future<void> _takePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _capturing) {
      return;
    }
    setState(() => _capturing = true);
    try {
      final file = await controller.takePicture();
      if (!mounted || !identical(_controller, controller)) return;
      Navigator.of(context).pop(_picked(file, isVideo: false));
    } catch (error) {
      if (mounted) setState(() => _error = _cameraError(error));
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _startVideo() async {
    final controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _capturing ||
        _recording) {
      return;
    }
    try {
      await controller.startVideoRecording();
      if (_disposed || !identical(_controller, controller)) return;
      _recording = true;
      // 页面销毁流程会等待本启动操作完成后统一停止并删除录像； / The page destruction process will wait for the completion of this startup operation to stop and delete the video;
      // 这里不能反向等待 `_videoStartInFlight`，否则会形成自等待。 / You can't wait for `_videoStartInFlight` in reverse here, otherwise it will form a self-waiting.
      _recordingStopwatch = Stopwatch()..start();
      _recordingTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        final duration = _recordingStopwatch?.elapsed ?? Duration.zero;
        if (mounted) setState(() => _recordingDuration = duration);
        if (duration >= CameraCapturePage.maximumVideoDuration) {
          unawaited(_stopVideo());
        }
      });
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) setState(() => _error = _cameraError(error));
    }
  }

  void _beginVideoGesture() {
    if (_videoStartInFlight != null || _recording || _capturing) return;
    late final Future<void> created;
    created = _startVideo();
    _videoStartInFlight = created;
    unawaited(
      created.whenComplete(() {
        if (identical(_videoStartInFlight, created)) {
          _videoStartInFlight = null;
        }
      }),
    );
  }

  Future<void> _finishVideoGesture({bool discard = false}) async {
    final starting = _videoStartInFlight;
    if (starting != null) await starting;
    await _stopVideo(discard: discard);
  }

  Future<void> _stopVideo({bool discard = false}) async {
    if (_videoStopInFlight case final stopping?) return stopping;
    final controller = _controller;
    if (controller == null || !_recording || _capturing) return;
    setState(() => _capturing = true);
    _recordingTimer?.cancel();
    _recordingStopwatch?.stop();
    final stopping = _finishVideo(controller, discard: discard);
    _videoStopInFlight = stopping;
    try {
      await stopping;
    } finally {
      _videoStopInFlight = null;
    }
  }

  Future<void> _finishVideo(
    CameraController controller, {
    required bool discard,
  }) async {
    try {
      final file = await controller.stopVideoRecording();
      if (discard || !mounted || !identical(_controller, controller)) {
        final captured = File(file.path);
        if (await captured.exists()) await captured.delete();
      } else {
        Navigator.of(context).pop(_picked(file, isVideo: true));
      }
    } catch (error) {
      if (mounted && identical(_controller, controller)) {
        setState(() => _error = _cameraError(error));
      }
    } finally {
      if (mounted && identical(_controller, controller)) {
        setState(() {
          _capturing = false;
          _recording = false;
          _recordingDuration = Duration.zero;
        });
      }
    }
  }

  Future<void> _stopAndDiscard(CameraController controller) async {
    final starting = _videoStartInFlight;
    if (starting != null) await starting;
    _recordingTimer?.cancel();
    _recordingStopwatch?.stop();
    await _videoStopInFlight;
    if (controller.value.isRecordingVideo) {
      try {
        final discarded = await controller.stopVideoRecording();
        final file = File(discarded.path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // 生命周期中断时只保证结束原生录制，文件不进入消息管道。 / When lifecycle is interrupted, it is only guaranteed to end the native recording, and the file does not enter the message pipeline.
      }
    }
  }

  Future<void> _pauseCamera() {
    final controller = _controller;
    _controller = null;
    _cameraEpoch++;
    _recordingTimer?.cancel();
    _shutterPointer = null;
    _recording = false;
    _capturing = false;
    _recordingDuration = Duration.zero;
    _initializing = true;
    if (mounted && !_disposed) setState(() {});
    if (controller == null) return _cameraPause ?? Future<void>.value();
    // 下一帧先移除旧预览，后台恢复初始化也等待旧控制器释放。
    final detached = mounted && !_disposed
        ? WidgetsBinding.instance.endOfFrame
        : Future<void>.value();
    late final Future<void> pause;
    pause = _stopAndDiscard(controller).whenComplete(() async {
      await detached;
      await controller.dispose();
    }).whenComplete(() {
      if (identical(_cameraPause, pause)) _cameraPause = null;
    });
    return _cameraPause = pause;
  }

  Future<void> _close() async {
    await _pauseCamera();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _recording || _capturing) return;
    await _initialize(cameraIndex: (_cameraIndex + 1) % _cameras.length);
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (controller != null && controller.value.isInitialized)
              Center(child: CameraPreview(controller, key: ObjectKey(controller)))
            else
              const Center(child: CircularProgressIndicator()),
            Positioned(
              left: AppLayout.scaled(context, 8),
              top: AppLayout.scaled(context, 8),
              child: IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                color: Colors.white,
                onPressed: _capturing ? null : () => unawaited(_close()),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
            if (_cameras.length > 1)
              Positioned(
                right: AppLayout.scaled(context, 8),
                top: AppLayout.scaled(context, 8),
                child: IconButton(
                  tooltip: Language.of(context).uiSwitchCamera,
                  color: Colors.white,
                  onPressed: _switchCamera,
                  icon: const Icon(Icons.cameraswitch_rounded),
                ),
              ),
            if (_recording)
              Positioned(
                top: AppLayout.scaled(context, 18),
                left: 0,
                right: 0,
                child: Text(
                  '● ${_formatDuration(_recordingDuration)} / 03:00',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            if (_error != null)
              Positioned(
                left: AppLayout.scaled(context, 20),
                right: AppLayout.scaled(context, 20),
                bottom: AppLayout.scaled(context, 140),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: AppLayout.scaled(context, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _recording
                        ? Language.of(context).releaseToStopRecording
                        : Language.of(context).tapToTakeA,
                    style: const TextStyle(color: Colors.white70),
                  ),
                  SizedBox(height: AppLayout.scaled(context, 14)),
                  Listener(
                    onPointerDown: (event) => _shutterPointer ??= event.pointer,
                    onPointerUp: (event) {
                      if (_shutterPointer != event.pointer) return;
                      _shutterPointer = null;
                      unawaited(_finishVideoGesture());
                    },
                    onPointerCancel: (event) {
                      if (_shutterPointer != event.pointer) return;
                      _shutterPointer = null;
                      unawaited(_finishVideoGesture(discard: true));
                    },
                    child: GestureDetector(
                      key: const ValueKey('chat-camera-shutter'),
                      onTap: _initializing || _recording ? null : _takePhoto,
                      onLongPressStart: _initializing || _capturing
                          ? null
                          : (_) => _beginVideoGesture(),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        width: AppLayout.scaled(context, _recording ? 76 : 70),
                        height: AppLayout.scaled(context, _recording ? 76 : 70),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _recording ? Colors.redAccent : Colors.white,
                          border: Border.all(color: Colors.white70, width: 5),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

PickedMediaFile _picked(XFile file, {required bool isVideo}) {
  final mime = file.mimeType ?? mimeFromFileName(file.name);
  return PickedMediaFile(
    path: file.path,
    fileName: file.name,
    mime: isVideo && !mime.startsWith('video/') ? 'video/mp4' : mime,
    kind: isVideo ? ChatMessageKind.video : ChatMessageKind.image,
  );
}

String _formatDuration(Duration duration) {
  final seconds = duration.inSeconds.clamp(0, 180);
  final minutes = seconds ~/ 60;
  final remainder = seconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}';
}

String _cameraError(Object error) {
  final text = error.toString();
  if (text.contains('AccessDenied') || text.contains('permission')) {
    return '请在系统设置中允许相机和麦克风权限';
  }
  return '拍摄暂时不可用，请稍后重试';
}

// 统一聊天文件与相册选择的原平台端口。 / Unify the original platform port selected by the chat file and album.

// 通过统一原生通道选择单文件和探测视频缩略图，消费当前业务上限。 / Select single files and detect video thumbnails through unified native channels to consume the current business limit.

/// 系统文件选择返回的公民聊天临时普通文件；App业务仍在Dart层决定最终额度。 / The system file selects the returned citizen chat temporary ordinary file; the App business is still at the Dart level to decide the final quota.
final class ChatPickedFile {
  const ChatPickedFile({
    required this.path,
    required this.fileName,
    required this.mime,
  });

  final String path;
  final String fileName;
  final String mime;
}

/// 公民聊天附件相关的唯一平台边界：单文件选择与视频小图探测共用同一通道。 / The only platform boundary related to citizen chat attachments: single file selection shares the same channel with video small picture detection.
final class ChatAttachmentPlatform {
  const ChatAttachmentPlatform();

  static const MethodChannel _channel = MethodChannel('citizenapp/chat/media');

  Future<void> openFile(ChatDownloadedAttachment file) async {
    try {
      await _channel.invokeMethod<void>('openFile', {
        'path': file.filePath,
        'mime': file.contentType,
      });
    } on PlatformException {
      throw const ChatConnectionException('attachment_open_failed');
    }
  }

  Future<bool> exportVoice(File source, String mime) async {
    return await _channel.invokeMethod<bool>('exportVoice', {
          'path': source.path,
          'mime': mime,
        }) ??
        false;
  }

  Future<ChatPickedFile?> pickFile({required int maxBytes}) async {
    if (maxBytes <= 0 || maxBytes > 0x7fffffffffffffff) {
      throw const FormatException('文件选择上限无效');
    }
    // 原生流式复制消费App当前上限，不另设SDK会员大小限制。 / The current upper limit of the native streaming copy consumption App is limited by the size of SDK members.
    final result = await _channel.invokeMapMethod<String, Object?>('pickFile', {
      'max_bytes': maxBytes,
    });
    if (result == null) return null;
    final path = result['path'];
    final fileName = result['file_name'];
    final mime = result['mime'];
    if (path is! String ||
        !p.isAbsolute(path) ||
        path.contains('\u0000') ||
        fileName is! String ||
        !_validFileName(fileName) ||
        mime is! String ||
        !RegExp(
          r'^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$',
        ).hasMatch(mime)) {
      throw const FormatException('系统文件选择结果无效');
    }
    return ChatPickedFile(path: path, fileName: fileName, mime: mime);
  }

  Future<
    ({int? width, int? height, int? durationMs, List<int>? thumbnailBytes})
  >
  probeVideo(String path) async {
    if (!p.isAbsolute(path) || path.contains('\u0000')) {
      throw const FormatException('视频路径必须是有效绝对路径');
    }
    final result = await _channel.invokeMapMethod<String, Object?>(
      'probeVideo',
      <String, Object?>{'path': path},
    );
    if (result == null) throw const FormatException('视频探测结果缺失');

    int? positiveInt(String field) {
      final value = result[field];
      if (value == null) return null;
      if (value is! int || value <= 0 || value > 0xffffffff) {
        throw FormatException('视频探测字段无效：$field');
      }
      return value;
    }

    final rawThumbnail = result['thumbnail_bytes'];
    if (rawThumbnail != null && rawThumbnail is! Uint8List) {
      throw const FormatException('视频封面字节类型无效');
    }
    final thumbnail = rawThumbnail as Uint8List?;
    if (thumbnail != null && (thumbnail.isEmpty || thumbnail.length > 262144)) {
      throw const FormatException('视频封面字节超出限制');
    }
    return (
      width: positiveInt('width'),
      height: positiveInt('height'),
      durationMs: positiveInt('duration_ms'),
      thumbnailBytes: thumbnail,
    );
  }

  static bool _validFileName(String value) {
    if (value.isEmpty || utf8.encode(value).length > 255) return false;
    return !value.contains('/') &&
        !value.contains('\\') &&
        !value.runes.any((rune) => rune < 32 || rune == 127);
  }
}

// 选择一段视频或最多九张照片，并返回路径型媒体。 / Select a video or up to nine photos and return to the path media.

/// 采集到的媒体文件(路径型,不载入字节)。 / The collected media file (path type, not loaded bytes).
class PickedMediaFile {
  const PickedMediaFile({
    required this.path,
    required this.fileName,
    required this.mime,
    required this.kind,
  });

  final String path;
  final String fileName;
  final String mime;
  final ChatMessageKind kind;
}

typedef ChatGalleryFilesPicker =
    Future<List<XFile>> Function(BuildContext context);

/// Chat 相册唯一边界：一次只允许一个视频，或一至九张照片。 / The only boundary of Chat album: only one video or one to nine photos are allowed at a time.
class MediaPicker {
  MediaPicker({ChatGalleryFilesPicker? pickGallery})
    : _pickGallery = pickGallery ?? _defaultPickGallery;

  final ChatGalleryFilesPicker _pickGallery;

  Future<List<PickedMediaFile>> gallery(BuildContext context) async {
    final files = await _pickGallery(context);
    final picked = <PickedMediaFile>[];
    for (final file in files) {
      final fileName = file.name;
      final mime = file.mimeType ?? mimeFromFileName(fileName);
      final kind = mediaKindFromMime(mime);
      if (kind != ChatMessageKind.image && kind != ChatMessageKind.video) {
        throw const FormatException('相册只能选择照片或视频');
      }
      picked.add(
        PickedMediaFile(
          path: file.path,
          fileName: fileName,
          mime: mime,
          kind: kind,
        ),
      );
    }
    if (picked.isEmpty) return const <PickedMediaFile>[];
    final kind = picked.first.kind;
    if (picked.any((item) => item.kind != kind) ||
        (kind == ChatMessageKind.video && picked.length != 1) ||
        (kind == ChatMessageKind.image && picked.length > 9)) {
      throw const FormatException('一次只能选择1个视频，或1至9张照片');
    }
    return picked;
  }
}

Future<List<XFile>> _defaultPickGallery(BuildContext context) async {
  final assets = await AssetPicker.pickAssets(
    context,
    // wechatMoment 在选择阶段强制“单视频或多图”互斥，返回边界仍再次校验。 / wechatMoment forces "single video or multi-picture" to be mutually exclusive in the selection stage, and the return boundary is still verified again.
    // ignore: prefer_const_constructors
    pickerConfig: AssetPickerConfig(
      maxAssets: 9,
      requestType: RequestType.common,
      specialPickerType: SpecialPickerType.wechatMoment,
      themeColor: Theme.of(context).colorScheme.primary,
      textDelegate: const AssetPickerTextDelegate(),
    ),
  );
  if (assets == null || assets.isEmpty) return const <XFile>[];
  final files = <XFile>[];
  for (final asset in assets) {
    final file = await asset.file;
    if (file == null) continue;
    final title = await asset.titleAsync;
    files.add(
      XFile(
        file.path,
        name: title.isEmpty ? null : title,
        mimeType: await asset.mimeTypeAsync,
      ),
    );
  }
  return files;
}

// 统一聊天媒体MIME推断、探测及压缩。 / Unified chat media MIME inference, detection and compression.

// 探测文件大小并将图片压缩到当前允许上限。 / Detect the file size and compress the picture to the current allowed upper limit.

/// 取文件字节大小(默认走 File.length,可注入测试)。 / Take the file byte size (the default is File.length, which can be injected for testing).
typedef FileSizeReader = Future<int> Function(String path);

/// 把图片压到目标上限内,返回压缩后文件路径;无法压缩返回 null(默认走 / Press the picture to the upper limit of the target and return to the compressed file path; it cannot be compressed to return to null (default
/// flutter_image_compress,可注入测试)。 / flutter_image_compress, can be injected for testing).
typedef ImageCompressStep = Future<String?> Function(String path, int limit);

typedef AttachmentLimitResolver = int Function(ChatMessageKind kind);

/// 媒体大小门控(采集侧,门①的上游)。 / Media size gate control (collection side, upstream of door 1).
///
/// 定稿策略：图片仅超过App附件上限才压缩；正常图原样直通，超限只压一次， / Drafting strategy: the picture is only compressed if it exceeds the upper limit of the App attachment; the normal picture is directly as it is, and it is only pressed once if it exceeds the limit.
/// 压后仍超则拒。视频/文件**不转码**，超限直接拒。全程按文件大小(stat)判定， / If you still exceed the pressure, you will refuse. Video/file **no transcoding**, if it exceeds the limit, it will be rejected directly. The whole process is determined by the file size (stat),
/// 不把文件整体解码进内存。 / Do not decode the whole file into memory.
class MediaCompressor {
  MediaCompressor({
    required AttachmentLimitResolver limitForKind,
    FileSizeReader? sizeOf,
    ImageCompressStep? compressImage,
  }) : _limitForKind = limitForKind,
       _sizeOf = sizeOf ?? _defaultSizeOf,
       _compressImage = compressImage ?? _defaultCompressImage;

  final AttachmentLimitResolver _limitForKind;
  final FileSizeReader _sizeOf;
  final ImageCompressStep _compressImage;

  /// 返回最终待发送文件路径(可能是压缩后的临时文件)。超限且无法压到限内时抛 / Return the final file path to be sent (it may be a compressed temporary file). Throw when it exceeds the limit and cannot be pressed within the limit.
  /// [ChatMediaTooLargeException]。上限由 [kind] 决定。 / [ChatMediaTooLargeException]. The upper limit is determined by [kind].
  Future<String> ensureWithinLimit({
    required String path,
    required ChatMessageKind kind,
  }) async {
    final limit = _limitForKind(kind);
    final size = await _sizeOf(path);
    if (size <= limit) {
      return path; // 正常直通,不改动源文件 / Normal through, do not change the source file
    }
    if (kind != ChatMessageKind.image) {
      // 视频/文件不转码,超限直接拒。 / The video/file will not be transcoded, and it will be rejected directly if it exceeds the limit.
      throw ChatMediaTooLargeException(
        byteSize: size,
        limitBytes: limit,
        kind: kind,
      );
    }
    // 图片超限:压一次。 / The picture exceeds the limit: press once.
    final compressed = await _compressImage(path, limit);
    if (compressed == null) {
      throw ChatMediaTooLargeException(
        byteSize: size,
        limitBytes: limit,
        kind: kind,
      );
    }
    final newSize = await _sizeOf(compressed);
    if (newSize > limit) {
      throw ChatMediaTooLargeException(
        byteSize: newSize,
        limitBytes: limit,
        kind: kind,
      );
    }
    return compressed;
  }
}

Future<int> _defaultSizeOf(String path) => File(path).length();

Future<String?> _defaultCompressImage(String path, int limit) async {
  // 原生降质压缩(不在 Dart 侧整解码);目标限内即可,尽量保尺寸。 / Native quality reduction compression (not decoded on the Dart side); within the target limit, try to keep the size as much as possible.
  final dir = await getTemporaryDirectory();
  final target =
      '${dir.path}/chat_compress_${DateTime.now().microsecondsSinceEpoch}.jpg';
  final result = await FlutterImageCompress.compressAndGetFile(
    path,
    target,
    quality: 85,
  );
  return result?.path;
}

// 统一根据文件名推断聊天媒体MIME类型。 / Uniformly infer the type of chat media MIME according to the file name.

/// 由文件名推断 MIME 类型。聊天媒体的 MIME 单源,发送端与采集端共用。 / Infer the MIME type from the file name. The MIME single source of chat media is shared by the sender and the collector.
String mimeFromFileName(String fileName) {
  final lower = fileName.toLowerCase();
  // 图片 / Picture
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.heic')) return 'image/heic';
  if (lower.endsWith('.heif')) return 'image/heif';
  if (lower.endsWith('.bmp')) return 'image/bmp';
  // 视频 / Video frequency
  if (lower.endsWith('.mp4')) return 'video/mp4';
  if (lower.endsWith('.mov')) return 'video/quicktime';
  if (lower.endsWith('.m4v')) return 'video/x-m4v';
  if (lower.endsWith('.3gp')) return 'video/3gpp';
  if (lower.endsWith('.avi')) return 'video/x-msvideo';
  if (lower.endsWith('.mkv')) return 'video/x-matroska';
  if (lower.endsWith('.webm')) return 'video/webm';
  // 音频 / Audio frequency
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.aac')) return 'audio/aac';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.ogg')) return 'audio/ogg';
  // 文件 / Document
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.txt')) return 'text/plain';
  return 'application/octet-stream';
}

/// 由外部文件 MIME 判定聊天消息类型:image / video / 其余为 file。 / The chat message type is determined by the external file MIME: image / video / the rest is file.
/// `audio` 只允许由按住说话录音入口显式创建，设备音频文件仍作为通用文件发送。 / `audio` is only allowed to be explicitly created by holding down the speech recording entrance, and the device audio file is still sent as a general file.
ChatMessageKind mediaKindFromMime(String mime) {
  if (mime.startsWith('image/')) return ChatMessageKind.image;
  if (mime.startsWith('video/')) return ChatMessageKind.video;
  return ChatMessageKind.file;
}

// 有界探测媒体宽高、时长及缩略图blurhash。 / Boundary detection media width, length and thumbnail blurhash.

/// 媒体探测结果:宽高、时长、blurhash 占位。任一探测失败对应字段留空,不阻断发送。 / Media detection results: width and height, duration, blurhash place. If any detection fails, the corresponding field will be left blank and the sending will not be blocked.
class MediaProbeResult {
  const MediaProbeResult({
    this.width,
    this.height,
    this.durationMs,
    this.blurhash,
  });

  final int? width;
  final int? height;
  final int? durationMs;
  final String? blurhash;
}

typedef ImageSizeReader = ({int width, int height})? Function(String path);
typedef MediaBytesReader = Future<List<int>?> Function(String path);
typedef VideoProbeReader =
    Future<
      ({int? width, int? height, int? durationMs, List<int>? thumbnailBytes})
    >
    Function(String path);
typedef BlurhashEncoder = String? Function(List<int> smallImageBytes);

/// 采集媒体的宽高 / 时长 / blurhash 探测。 / Collect the width and height / duration / blurhash detection of the media.
///
/// **内存安全**:blurhash 一律由**原生降采样出的小缩略图**(图走 / **Memory security**: blurhash is all small thumbnails sampled by **native descent** (picture
/// flutter_image_compress、视频走 公民聊天 平台通道抽帧)编码,绝不在 Dart 侧整解码 / flutter_image_compress, video walking citizen chat platform channel frame drawing) encoding, never decoding on the Dart side
/// 100MB 原图;图片宽高走 image_size_getter 读文件头,不解码。native 读取全部经 / 100MB original picture; image width and height go to image_size_getter read the file header, do not decode. Native read all the scriptures
/// 可注入的 seam,编排与 blurhash 编码为纯 Dart,可单测。 / Injectable seam, arrangement and blurhash coded as pure Dart, can be tested alone.
class MediaProbe {
  MediaProbe({
    ImageSizeReader? imageSize,
    MediaBytesReader? imageThumbBytes,
    VideoProbeReader? videoProbe,
    BlurhashEncoder? blurhashOf,
  }) : _imageSize = imageSize ?? _defaultImageSize,
       _imageThumbBytes = imageThumbBytes ?? _defaultImageThumbBytes,
       _videoProbe = videoProbe ?? _defaultVideoProbe,
       _blurhashOf = blurhashOf ?? encodeBlurhash;

  final ImageSizeReader _imageSize;
  final MediaBytesReader _imageThumbBytes;
  final VideoProbeReader _videoProbe;
  final BlurhashEncoder _blurhashOf;

  Future<MediaProbeResult> probe({
    required String path,
    required ChatMessageKind kind,
  }) async {
    try {
      switch (kind) {
        case ChatMessageKind.image:
          final size = _imageSize(path);
          final thumb = await _imageThumbBytes(path);
          return MediaProbeResult(
            width: size?.width,
            height: size?.height,
            blurhash: thumb == null ? null : _blurhashOf(thumb),
          );
        case ChatMessageKind.video:
          final video = await _videoProbe(path);
          return MediaProbeResult(
            width: video.width,
            height: video.height,
            durationMs: video.durationMs,
            blurhash: video.thumbnailBytes == null
                ? null
                : _blurhashOf(video.thumbnailBytes!),
          );
        case ChatMessageKind.text ||
            ChatMessageKind.file ||
            ChatMessageKind.audio ||
            ChatMessageKind.sticker ||
            ChatMessageKind.transfer:
          return const MediaProbeResult();
      }
    } catch (_) {
      // 探测失败(文件损坏/native 异常)不阻断发送,占位退化为灰底。 / Detection failure (file damage/native abnormality) does not block the sending, and the placehier degenerates to a gray bottom.
      return const MediaProbeResult();
    }
  }

  /// 由**小缩略图字节**编码 blurhash(纯 Dart,可直接单测)。输入应已是缩略图; / Coded by **small thumbnail byte** blurhash (pure Dart, can be directly tested). The input should already be a thumbnail;
  /// 保险起见**仅缩小**(不放大)到较大边 ≤64px 后编码——把主导的那一边降到 64, / For the sake of insurance, only reduce ** (do not enlarge) to the larger edge ≤64px after coding - reduce the dominant side to 64,
  /// 另一边按比例随之 ≤64。 / The other side is proportional to ≤64.
  static String? encodeBlurhash(List<int> smallImageBytes) {
    try {
      final decoded = img.decodeImage(Uint8List.fromList(smallImageBytes));
      if (decoded == null) return null;
      final img.Image tiny;
      if (decoded.width <= 64 && decoded.height <= 64) {
        tiny = decoded; // 已足够小,不放大 / It's small enough not to be enlarged.
      } else if (decoded.width >= decoded.height) {
        tiny = img.copyResize(
          decoded,
          width: 64,
        ); // 宽为主导 → 高按比例 ≤64 / Wide dominates → high proportional ≤64
      } else {
        tiny = img.copyResize(
          decoded,
          height: 64,
        ); // 高为主导 → 宽按比例 ≤64 / High-dominated → Width proportional ≤64
      }
      return BlurHash.encode(tiny, numCompX: 4, numCompY: 3).hash;
    } catch (_) {
      return null;
    }
  }
}

({int width, int height})? _defaultImageSize(String path) {
  try {
    final result = ImageSizeGetter.getSizeResult(FileInput(File(path)));
    final size = result.size;
    // needRotate=true 时宽高需互换。 / When needRotate=true, the width and height need to be exchanged.
    return size.needRotate
        ? (width: size.height, height: size.width)
        : (width: size.width, height: size.height);
  } catch (_) {
    return null;
  }
}

Future<List<int>?> _defaultImageThumbBytes(String path) async {
  // 原生降采样出小缩略图,不在 Dart 侧整解码。 / Native downsampling samples small thumbnails, which are not decoded on the Dart side.
  final bytes = await FlutterImageCompress.compressWithFile(
    path,
    minWidth: 64,
    minHeight: 64,
    quality: 60,
  );
  return bytes;
}

Future<({int? width, int? height, int? durationMs, List<int>? thumbnailBytes})>
_defaultVideoProbe(String path) =>
    const ChatAttachmentPlatform().probeVideo(path);

// 管理聊天附件的本机受控存储。 / Manage the local controlled storage of chat attachments.

// 在系统保护目录管理附件缓存及短时明文文件。 / Manage attachment caches and short-time plaintext files in the system protection directory.

/// 系统保护目录内的附件缓存；传输层由独立 MLS 附件协议负责。 / The system protects the attachment cache in the directory; the transmission layer is responsible for the independent MLS attachment protocol.
class AttachmentVault {
  const AttachmentVault._();
  static const String plainDirName = '.plain';

  static File _cacheTarget(String path) {
    if (!File(path).isAbsolute ||
        path
            .split(Platform.pathSeparator)
            .any((part) => part == '.' || part == '..')) {
      throw StateError('附件缓存拒绝相对路径');
    }
    return File(path).absolute;
  }

  /// 读写前核对规范路径和已有父项；不得先创建越界目录再检查。 / Check the specification path and the existing parent item before reading and writing; do not create a cross-border directory before checking.
  static Future<void> _requireCachePath(
    File target, {
    Directory? protectedRoot,
  }) async {
    final root = protectedRoot ??
        (Platform.environment.containsKey('FLUTTER_TEST')
            ? null
            : await SystemProtectedStorage.prepareChatDataDirectory());
    if (root != null &&
        !target.path.startsWith(root.path + Platform.pathSeparator)) {
      throw StateError('附件缓存必须归聊天系统保护目录');
    }
    var parent = target.parent;
    while (true) {
      final type = await FileSystemEntity.type(parent.path, followLinks: false);
      if (type == FileSystemEntityType.directory) break;
      if (type != FileSystemEntityType.notFound ||
          parent.parent.path == parent.path) {
        throw StateError('附件缓存父路径异常');
      }
      parent = parent.parent;
    }
    if (await parent.resolveSymbolicLinks() != parent.path) {
      throw StateError('附件缓存父路径异常');
    }
  }

  static Future<bool> hasCache(String cachePath) async {
    return _hasCacheFile(_cacheTarget(cachePath));
  }

  static Future<bool> _hasCacheFile(
    File target, {
    Directory? protectedRoot,
  }) async {
    await _requireCachePath(target, protectedRoot: protectedRoot);
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw StateError('附件缓存拒绝文件链接');
    }
    return type == FileSystemEntityType.file;
  }

  /// 在当前绑定租约内对整批缓存执行一次系统保护检查，再逐项校验路径与长度。
  static Future<List<int?>> cachedLengths(List<String> paths) async {
    if (paths.isEmpty) return const [];
    Directory? root;
    try {
      root = await SystemProtectedStorage.prepareChatDataDirectory();
    } on MissingPluginException {
      if (!Platform.environment.containsKey('FLUTTER_TEST')) rethrow;
    }
    final lengths = <int?>[];
    for (final path in paths) {
      try {
        final file = _cacheTarget(path);
        final present = await _hasCacheFile(file, protectedRoot: root);
        lengths.add(present ? await file.length() : null);
      } catch (_) {
        // 单项文件失效时保留该项占位，继续检查同批其它附件。
        lengths.add(null);
      }
    }
    return lengths;
  }

  static Future<File> cache({
    required File source,
    required String cachePath,
  }) async {
    final target = _cacheTarget(cachePath);
    final production = !Platform.environment.containsKey('FLUTTER_TEST');
    await _requireCachePath(target);
    await target.parent.create(recursive: true);
    if (await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.link ||
        await target.parent.resolveSymbolicLinks() != target.parent.path) {
      throw StateError('附件缓存路径异常');
    }
    final partial = File('$cachePath.part');
    if (await FileSystemEntity.type(partial.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw StateError('附件临时路径异常');
    }
    try {
      final output = await partial.open(mode: FileMode.write);
      try {
        await for (final chunk in source.openRead()) {
          await output.writeFrom(chunk);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      if (production) {
        await SystemProtectedStorage.verifyChatDirectory(target.parent);
      }
      await partial.rename(target.path);
      if (production) {
        await SystemProtectedStorage.verifyChatDirectory(target.parent);
      }
      return target;
    } catch (_) {
      if (await FileSystemEntity.type(partial.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await partial.delete();
      }
      rethrow;
    }
  }

  /// 删除某个短命明文文件（用完即调，失败静默——文件可能已被清理）。 / Delete a short-lived plaintext file (use it up, fail to be silent - the file may have been cleaned up).
  static Future<void> releasePlain(File plain) async {
    try {
      if (await plain.exists()) {
        await plain.delete();
      }
    } on FileSystemException {
      // 已被 purge 或系统清理，无需处理。 / It has been purged or cleaned by the system and does not need to be processed.
    }
  }

  /// 整目录清空短命明文（App 启动 / 退出账户时调）。 / Empty the short-lived plaintext of the whole directory (addle when the App starts/logs out of the account).
  ///
  /// 崩溃或强杀会跳过 [releasePlain]，必须有这道兜底，否则明文会跨会话存活。 / A crash or force quit skips releasePlain; this safeguard is required to prevent plaintext from surviving across sessions.
  static Future<void> purgePlainDirectory(Directory plainDirectory) async {
    if (!await plainDirectory.exists()) return;
    try {
      await plainDirectory.delete(recursive: true);
    } on FileSystemException {
      // 目录被占用时逐个删，尽力而为。 / Delete the contents one by one when they are occupied and try your best.
      await for (final entity in plainDirectory.list()) {
        try {
          await entity.delete(recursive: true);
        } on FileSystemException {
          continue;
        }
      }
    }
  }
}

// 展示聊天图片和视频，并保留系统相册保存入口。 / Display chat pictures and videos, and keep the system album to save the entrance.

// 将已接收的本机图片或视频保存到系统相册。 / Save the received local pictures or videos to the system album.

/// 把已收到的本机媒体文件保存到系统相册。相册写入权限已在采集步骤声明。 / Save the received local media files to the system album. The album write permission has been declared in the capture step.
typedef GallerySaveFn =
    Future<bool> Function({required String filePath, required String fileName});

class MediaGallerySaver {
  const MediaGallerySaver();

  /// 保存成功返回 true。图片与视频统一走 saveFile(按 mime 归相册)。 / Save successfully and return true. Pictures and videos go to saveFile (return to the album according to mime).
  Future<bool> saveToGallery({
    required String filePath,
    required String fileName,
  }) async {
    final result = await SaverGallery.saveFile(
      filePath: filePath,
      fileName: fileName,
      skipIfExists: false,
    );
    return result.isSuccess;
  }
}

// 全屏缩放查看图片，按屏幕尺寸解码并提供相册保存。 / Full-screen zoom to view pictures, decode by screen size and provide album saving.

/// 图片全屏查看:捏合缩放(InteractiveViewer)+ 保存到相册。 / Full-screen viewing of pictures: InteractiveViewer + save to the album.
///
/// 用屏幕物理像素做 `cacheWidth` 降采样解码——即便原图 100MB,也只解码到屏幕 / Use the physical pixels of the screen to do `cacheWidth` downsampling decoding - even if the original picture is 100MB, it is only decoded to the screen.
/// 尺寸的位图,不整解码。保存动作可注入以便测试。 / The bitmap of the size is not decoded. Save the action and inject it for testing.
class ImageViewerPage extends StatelessWidget {
  const ImageViewerPage({
    super.key,
    required this.filePath,
    required this.fileName,
    GallerySaveFn? onSaveToGallery,
  }) : _onSaveToGallery = onSaveToGallery;

  final String filePath;
  final String fileName;
  final GallerySaveFn? _onSaveToGallery;

  Future<void> _save(BuildContext context) async {
    final saver = _onSaveToGallery ?? const MediaGallerySaver().saveToGallery;
    final ok = await saver(filePath: filePath, fileName: fileName);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? Language.of(context).savedToPhotoLibrary
              : Language.of(context).couldNotSave,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ratio = MediaQuery.of(context).devicePixelRatio;
    final cacheWidth = (MediaQuery.of(context).size.width * ratio).round();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: Language.of(context).uiSaveToAlbum,
            icon: const Icon(Icons.download_rounded),
            onPressed: () => _save(context),
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 1,
          maxScale: 5,
          child: Image.file(
            File(filePath),
            fit: BoxFit.contain,
            cacheWidth: cacheWidth,
            errorBuilder: (_, _, _) => Icon(
              Icons.broken_image_rounded,
              color: Colors.white54,
              size: AppLayout.scaled(context, 48),
            ),
          ),
        ),
      ),
    );
  }
}

// 播放本机视频并提供保存到相册操作。 / Play the local video and provide the operation of saving to the album.

/// 视频播放页:video_player 播放 + 保存到相册。 / Video playback page: video_player Play + Save to album.
///
/// 视频播放依赖 native 平台通道,以真机/集成验证为准(单测不驱动 native controller)。 / Video playback depends on the native platform channel, subject to the real machine/integration verification (single test does not drive native controller).
class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.filePath,
    required this.fileName,
    this.onSaveToGallery,
  });

  final String filePath;
  final String fileName;
  final GallerySaveFn? onSaveToGallery;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  late final VideoPlayerController _controller;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(File(widget.filePath));
    _controller
        .initialize()
        .then((_) {
          if (!mounted) return;
          setState(() => _ready = true);
          _startPlayback();
        })
        .catchError((Object error) {
          if (!mounted) return;
          setState(() => _error = '无法播放该视频');
        });
  }

  void _startPlayback() {
    _controller.setLooping(true);
    _controller.play();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final saver =
        widget.onSaveToGallery ?? const MediaGallerySaver().saveToGallery;
    final ok = await saver(
      filePath: widget.filePath,
      fileName: widget.fileName,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? Language.of(context).savedToPhotoLibrary
              : Language.of(context).couldNotSave,
        ),
      ),
    );
  }

  void _togglePlay() {
    setState(() {
      _controller.value.isPlaying ? _controller.pause() : _controller.play();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: Language.of(context).uiSaveToAlbum,
            icon: const Icon(Icons.download_rounded),
            onPressed: _save,
          ),
        ],
      ),
      body: Center(child: _body()),
    );
  }

  Widget _body() {
    if (_error != null) {
      return Text(_error!, style: const TextStyle(color: Colors.white70));
    }
    if (!_ready) {
      return const CircularProgressIndicator(color: Colors.white);
    }
    return GestureDetector(
      onTap: _togglePlay,
      child: AspectRatio(
        aspectRatio: _controller.value.aspectRatio,
        child: VideoPlayer(_controller),
      ),
    );
  }
}

// 保留聊天语音录制、播放及资源生命周期。 / Keep chat voice recording, playback and resources lifecycle.

// 播放本机已解密语音，缺失时触发原附件下载。 / Play the decrypted voice of the machine, and trigger the original attachment download when it is missing.

/// 本机已解密语音文件播放器。未到达时只触发既有附件下载，不读取远程明文 URL。 / This machine has decrypted the voice file player. When it does not arrive, it only triggers the download of existing attachments and does not read the remote plaintext URL.
class VoiceMessagePlayer extends StatefulWidget {
  const VoiceMessagePlayer({
    super.key,
    required this.message,
    required this.isSentByMe,
    required this.onResolvePath,
    this.onFileAction,
  });

  final AudioMessage message;
  final bool isSentByMe;
  final Future<String?> Function() onResolvePath;
  final VoidCallback? onFileAction;

  @override
  State<VoiceMessagePlayer> createState() => _VoiceMessagePlayerState();
}

class _VoiceMessagePlayerState extends State<VoiceMessagePlayer> {
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  String? _loadedPath;
  bool _loading = false;
  bool _playing = false;
  Duration _position = Duration.zero;

  @override
  void initState() {
    super.initState();
    _playerStateSub = _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(
        () => _playing =
            state.playing && state.processingState != ProcessingState.completed,
      );
      if (state.processingState == ProcessingState.completed) {
        unawaited(_player.seek(Duration.zero));
      }
    });
    _positionSub = _player.positionStream.listen((position) {
      if (mounted) setState(() => _position = position);
    });
  }

  @override
  void didUpdateWidget(covariant VoiceMessagePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_loadedPath != null &&
        oldWidget.message.source != widget.message.source &&
        _loadedPath != widget.message.source) {
      _loadedPath = null;
      _position = Duration.zero;
      unawaited(_player.stop());
    }
  }

  @override
  void dispose() {
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    unawaited(_player.dispose());
    super.dispose();
  }

  Future<void> _handleTap() async {
    if (_loading) return;
    try {
      if (_player.playing) {
        await _player.pause();
        return;
      }
      final source = widget.message.source;
      setState(() => _loading = true);
      final path = widget.isSentByMe && source.isNotEmpty
          ? source
          : await widget.onResolvePath();
      if (!mounted || path == null || path.isEmpty) return;
      if (_loadedPath != path) {
        _loadedPath = path;
        try {
          await _player.setFilePath(path);
        } catch (_) {
          _loadedPath = null;
          rethrow;
        }
      }
      if (!mounted) return;
      if (_loading) setState(() => _loading = false);
      await _player.play();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Language.of(context).uiTheVoiceCannotBe)),
        );
      }
    } finally {
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.message.duration.inMilliseconds <= 0
        ? const Duration(seconds: 1)
        : widget.message.duration;
    final progress = (_position.inMilliseconds / total.inMilliseconds).clamp(
      0.0,
      1.0,
    );
    final color = widget.isSentByMe
        ? Theme.of(context).colorScheme.secondary.withValues(alpha: 0.16)
        : Theme.of(context).colorScheme.surface;
    return Semantics(
      button: true,
      label: '${widget.message.duration.inSeconds}秒语音消息',
      child: InkWell(
        key: ValueKey('chat-audio-${widget.message.id}'),
        borderRadius: BorderRadius.circular(AppLayout.scaled(context, 18)),
        onTap: _handleTap,
        onLongPress: widget.onFileAction,
        child: Container(
          width: AppLayout.scaled(
            context,
            126 + widget.message.duration.inSeconds.clamp(0, 60) * 1.4,
          ),
          constraints: BoxConstraints(
            minWidth: AppLayout.scaled(context, 126),
            maxWidth: MediaQuery.sizeOf(context).width * 0.68,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: AppLayout.scaled(context, 13),
            vertical: AppLayout.scaled(context, 11),
          ),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(AppLayout.scaled(context, 18)),
          ),
          child: Row(
            children: [
              if (_loading)
                SizedBox.square(
                  dimension: AppLayout.scaled(context, 22),
                  child: const CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  widget.message.source.isEmpty
                      ? Icons.download_rounded
                      : _playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              SizedBox(width: AppLayout.scaled(context, 8)),
              Expanded(
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: AppLayout.scaled(context, 3),
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaled(context, 2),
                  ),
                  color: Theme.of(context).colorScheme.secondary,
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.onSurfaceVariant.withValues(alpha: 0.18),
                ),
              ),
              SizedBox(width: AppLayout.scaled(context, 8)),
              Text(
                '${widget.message.duration.inSeconds.clamp(1, 180)}″',
                style: TextStyle(
                  fontSize: AppLayout.scaled(context, 12),
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// 录制限时单声道AAC语音，自动停止并在取消后删除临时明文。 / Record the time-limited mono AAC voice, automatically stop and delete the temporary plaintext after cancellation.

class VoiceRecordingResult {
  const VoiceRecordingResult({required this.path, required this.duration});

  final String path;
  final Duration duration;
}

class VoiceRecordingState {
  const VoiceRecordingState({required this.recording, required this.duration});

  static const idle = VoiceRecordingState(
    recording: false,
    duration: Duration.zero,
  );

  final bool recording;
  final Duration duration;
}

class VoicePermissionDeniedException implements Exception {
  const VoicePermissionDeniedException();

  @override
  String toString() => '请在系统设置中允许麦克风权限';
}

/// Chat 语音录制唯一控制器：AAC-LC 单声道、三分钟自动停止、取消即删临时明文。 / Chat voice recording unique controller: AAC-LC mono, automatic stop for three minutes, delete temporary plaintext when canceled.
class VoiceRecorder {
  VoiceRecorder({
    AudioRecorder? recorder,
    this.maximumDuration = defaultMaximumDuration,
    this.onMaximumReached,
  }) : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;
  static const defaultMaximumDuration = chatMessageMaximumDuration;
  final Duration maximumDuration;
  final Future<void> Function(VoiceRecordingResult result)? onMaximumReached;
  final ValueNotifier<VoiceRecordingState> state = ValueNotifier(
    VoiceRecordingState.idle,
  );

  Timer? _timer;
  Stopwatch? _stopwatch;
  String? _path;
  Future<void>? _startOperation;
  bool _finishing = false;
  bool _disposed = false;

  Future<void> start() async {
    if (_disposed ||
        state.value.recording ||
        _finishing ||
        _startOperation != null) {
      return;
    }
    late final Future<void> created;
    created = _startInternal();
    _startOperation = created;
    try {
      await created;
    } finally {
      if (identical(_startOperation, created)) _startOperation = null;
    }
  }

  Future<void> _startInternal() async {
    if (!await _recorder.hasPermission()) {
      throw const VoicePermissionDeniedException();
    }
    if (_disposed) return;
    final directory = await getTemporaryDirectory();
    if (_disposed) return;
    final path =
        '${directory.path}/chat-voice-'
        '${DateTime.now().microsecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 64000,
        sampleRate: 44100,
        numChannels: 1,
        autoGain: true,
        echoCancel: true,
        noiseSuppress: true,
      ),
      path: path,
    );
    if (_disposed) {
      await _recorder.cancel();
      await _deleteIfPresent(path);
      return;
    }
    _path = path;
    _stopwatch = Stopwatch()..start();
    state.value = const VoiceRecordingState(
      recording: true,
      duration: Duration.zero,
    );
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final elapsed = _stopwatch?.elapsed ?? Duration.zero;
      state.value = VoiceRecordingState(
        recording: true,
        duration: elapsed > maximumDuration ? maximumDuration : elapsed,
      );
      if (elapsed >= maximumDuration) unawaited(_finishAtLimit());
    });
  }

  Future<VoiceRecordingResult?> stop({bool cancel = false}) async {
    if (!state.value.recording || _finishing) return null;
    _finishing = true;
    _timer?.cancel();
    _stopwatch?.stop();
    final duration = _stopwatch?.elapsed ?? Duration.zero;
    final expectedPath = _path;
    try {
      if (cancel) {
        await _recorder.cancel();
        await _deleteIfPresent(expectedPath);
        return null;
      }
      final stoppedPath = await _recorder.stop();
      final path = stoppedPath ?? expectedPath;
      if (path == null || !await File(path).exists()) {
        throw StateError('语音录制文件不存在');
      }
      return VoiceRecordingResult(
        path: path,
        duration: duration > maximumDuration ? maximumDuration : duration,
      );
    } finally {
      _timer = null;
      _stopwatch = null;
      _path = null;
      _finishing = false;
      state.value = VoiceRecordingState.idle;
    }
  }

  Future<void> cancel() async {
    await stop(cancel: true);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _startOperation;
    } catch (_) {
      // 启动失败仍必须继续释放原生录音器。 / If the startup fails, you must continue to release the native recorder.
    }
    await cancel();
    await _recorder.dispose();
    state.dispose();
  }

  Future<void> _finishAtLimit() async {
    final result = await stop();
    if (result != null) await onMaximumReached?.call(result);
  }
}

Future<void> _deleteIfPresent(String? path) async {
  if (path == null) return;
  final file = File(path);
  if (await file.exists()) await file.delete();
}

// 处理MLS附件描述与原受控状态变更。 / Handle the description of MLS attachments and the change of the original controlled status.

// 以独立MLS文件组加解密附件分块，原子保存状态及处理结果。 / Encrypt and decrypt attachment chunks using independent MLS file groups, atomically persisting state and processing results.

typedef MlsAttachmentMutation =
    Future<T> Function<T>(Future<T> Function() operation);

/// 文件组的公开描述；所有秘密只存在已有OpenMLS保护状态中。 / Public description of the file group; all secrets only exist in the existing OpenMLS protection state.
class MlsAttachmentDescriptor {
  const MlsAttachmentDescriptor({
    required this.groupId,
    required this.welcome,
    required this.members,
    required this.sender,
    required this.chunkCount,
    required this.plainSha256,
    required this.cipherByteSize,
    required this.cipherSha256,
  });
  final String groupId;
  final List<int> welcome;
  final List<String> members;
  final String sender;
  final int chunkCount;
  final String plainSha256;
  final int cipherByteSize;
  final String cipherSha256;
}

typedef MlsAttachmentTrace =
    Future<T> Function<T>(String stage, Future<T> Function() action);

class MlsAttachmentCipherMismatch extends FormatException {
  const MlsAttachmentCipherMismatch() : super('附件原密文摘要错误');
}

/// 每文件独立MLS组，复用同一设备签名身份；块不推进普通聊天发送链。 / Each file is independent of the MLS group, and the signature identity of the same device is reused; the block does not promote the ordinary chat sending chain.
/// 状态与原结果先提交，原文件字节flush后才归档当前块，最多一块常驻。 / The status and the original result are submitted first, and the current block will be archived after the original file byte flush, and the maximum is one permanent.
class MlsAttachment {
  const MlsAttachment({
    required this.crypto,
    required this.store,
    required this.identity,
    required this.protectedRoot,
    required this.mutate,
    required this.requireCurrent,
  });
  final MlsGroupCrypto crypto;
  final MlsStateStore store;
  final ChatDevice identity;
  final Directory protectedRoot;
  final MlsAttachmentMutation mutate;
  final Future<void> Function() requireCurrent;
  static const chunkBytes = 1024 * 1024;
  static const frameOverhead = 4096;
  static const _zeroDigest =
      '0000000000000000000000000000000000000000000000000000000000000000';

  String get _self => '${identity.userId}:${identity.deviceId}';
  static String groupId(String sender, String attachmentId) =>
      'attachment:$sender:$attachmentId';
  static String chunkMessageId(String group, int index) =>
      '$group:chunk:$index';

  Future<Map<String, dynamic>> _action(
    String action,
    Map<String, Object?> value,
  ) => mutate(() async {
    await requireCurrent();
    if (store.ownerUserId != identity.userId) throw StateError('附件MLS所有者错误');
    return store.attachmentAction(action, value);
  });

  /// 文件路径必须在当前CID的已准备保护目录内；创建任何父项前先拒绝链接。 / The file path must be in the prepared protected directory of the current CID; reject the link before creating any parent item.
  Future<void> _path(File file) async {
    final parts = file.path.split(Platform.pathSeparator);
    if (!file.isAbsolute ||
        parts.any((p) => p == '.' || p == '..') ||
        !file.path.startsWith(
          '${protectedRoot.path}${Platform.pathSeparator}',
        )) {
      throw StateError('附件路径越界');
    }
    if (await protectedRoot.resolveSymbolicLinks() != protectedRoot.path) {
      throw StateError('附件保护根异常');
    }
    var parent = file.parent;
    while (true) {
      final type = await FileSystemEntity.type(parent.path, followLinks: false);
      if (type == FileSystemEntityType.directory) break;
      if (type != FileSystemEntityType.notFound ||
          parent.path == protectedRoot.path) {
        throw StateError('附件父项异常');
      }
      parent = parent.parent;
    }
    if (await parent.resolveSymbolicLinks() != parent.path ||
        await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.link) {
      throw StateError('附件路径拒绝链接');
    }
    await file.parent.create(recursive: true);
  }

  static Future<String> digest(File file) async =>
      (await hash.sha256.bind(file.openRead()).first).toString();

  Future<void> verifyRestoredVoice(
    ChatContent content,
    File protectedFile,
  ) async {
    final progress = await _action('attachment_progress', {
      'group_id': content.attachmentGroupId!,
    });
    if (progress['direction'] != 'receive' ||
        progress['sender_member_identity'] != content.senderIdentity ||
        progress['plain_sha256'] != content.plainSha256 ||
        progress['cipher_sha256'] != content.cipherSha256 ||
        progress['byte_size'] != content.byteSize ||
        progress['chunk_count'] != content.attachmentChunkCount ||
        progress['next_chunk'] != content.attachmentChunkCount ||
        progress['durable_bytes'] != content.byteSize) {
      throw StateError('MLS附件已确认前缀不完整');
    }
    await _verifyPrefix(protectedFile, progress, framed: false);
  }

  static String _chain(String previous, List<int> bytes) =>
      hash.sha256.convert([...utf8.encode(previous), ...bytes]).toString();

  /// 只读回验已归档前缀，复杂度随重启次数而非每块增长；缺失或损坏不能重置链。 / Read-only check the archived prefix, and the complexity increases with the number of restarts instead of each piece; missing or damaged chain cannot be reset.
  Future<void> _verifyPrefix(
    File file,
    Map<String, dynamic> progress, {
    required bool framed,
  }) async {
    final count = progress['next_chunk'] as int;
    final committedBytes = progress['durable_bytes'] as int;
    if (!await file.exists()) {
      if (count != 0) throw StateError('MLS已消费附件但原文件缺失');
      return;
    }
    await _path(file);
    final input = await file.open();
    var chain = '';
    var read = 0;
    try {
      if (await input.length() < committedBytes) {
        throw StateError('MLS附件持久前缀截断');
      }
      for (var index = 0; index < count; index++) {
        await requireCurrent();
        final bytes = framed
            ? await _readFrame(input, includeLength: true)
            : await _readExact(
                input,
                min(
                  chunkBytes,
                  (progress['byte_size'] as int) - index * chunkBytes,
                ),
              );
        chain = _chain(chain, bytes);
        read += bytes.length;
      }
      if (read != committedBytes || chain != progress['durable_sha256']) {
        throw StateError('MLS附件持久前缀损坏');
      }
    } finally {
      await input.close();
    }
  }

  static Future<Uint8List> _readExact(RandomAccessFile input, int count) async {
    final out = Uint8List(count);
    var offset = 0;
    while (offset < count) {
      final part = await input.read(count - offset);
      if (part.isEmpty) throw const FormatException('附件帧截断');
      out.setRange(offset, offset + part.length, part);
      offset += part.length;
    }
    return out;
  }

  static Future<Uint8List> _readFrame(
    RandomAccessFile input, {
    bool includeLength = false,
  }) async {
    final header = await _readExact(input, 4);
    final count = ByteData.sublistView(header).getUint32(0, Endian.big);
    if (count == 0 || count > chunkBytes + frameOverhead - 4) {
      throw const FormatException('附件帧长度越界');
    }
    final bytes = await _readExact(input, count);
    return includeLength ? Uint8List.fromList([...header, ...bytes]) : bytes;
  }

  /// 未确认尾部允许用原生保存的同一结果补齐；已确认前缀绝不覆盖或重加密。 / It has not been confirmed that the tail is allowed to be completed with the same result saved natively; it has been confirmed that the prefix will never be overwritten or re-encrypted.
  Future<Map<String, dynamic>> _persistChunk(
    File file,
    Map<String, dynamic> progress,
    int index,
    List<int> bytes,
  ) => mutate(() async {
    await requireCurrent();
    await _path(file);
    final position = progress['durable_bytes'] as int;
    final out = await file.open(mode: FileMode.append);
    try {
      if (await out.length() < position) throw StateError('附件持久前缀缺失');
      await out.truncate(position);
      await out.setPosition(position);
      await out.writeFrom(bytes);
      await out.flush();
    } finally {
      await out.close();
    }
    await requireCurrent();
    return store.attachmentAction('confirm_attachment_chunk', {
      'group_id': progress['group_id'],
      'chunk_index': index,
      'durable_bytes': position + bytes.length,
      'durable_sha256': _chain(progress['durable_sha256'] as String, bytes),
    });
  });

  Future<void> finish(String group) async {
    await _action('finish_attachment', {'group_id': group});
  }

  Future<void> abort(String group) async {
    await _action('abort_attachment', {'group_id': group});
  }

  /// 附件名册由当前聊天精确叶子给出，不按用户去重，也不自动吸收新设备。 / The attachment roster is given by the current chat precise leaf, which is not weighted by user, and does not automatically absorb new devices.
  Future<ChatContent> seal({
    required String attachmentId,
    required int byteSize,
    required File source,
    required File target,
    required List<String> members,
    required List<MlsKeyPackage> keyPackages,
    required ChatContent Function(MlsAttachmentDescriptor descriptor)
    contentBuilder,
  }) async {
    await requireCurrent();
    await _path(target);
    if (byteSize <= 0 || await source.length() != byteSize) {
      throw StateError('附件明文大小错误');
    }
    final plainSha = await digest(source);
    await requireCurrent();
    final roster = [...members]..sort();
    final other = roster.where((m) => m != _self).toList();
    final packages = [...keyPackages]
      ..sort(
        (a, b) =>
            '${a.userId}:${a.deviceId}'.compareTo('${b.userId}:${b.deviceId}'),
      );
    if (roster.toSet().length != roster.length ||
        !roster.contains(_self) ||
        jsonEncode(other) !=
            jsonEncode(
              packages.map((p) => '${p.userId}:${p.deviceId}').toList(),
            ) ||
        packages.any((p) => !p.lastResort)) {
      throw StateError('附件KeyPackage与聊天名册不一致');
    }
    final group = groupId(_self, attachmentId);
    final count = (byteSize + chunkBytes - 1) ~/ chunkBytes;
    var progress = await _action('begin_attachment', {
      'group_id': group,
      'direction': 'send',
      'chunk_count': count,
      'byte_size': byteSize,
      'plain_sha256': plainSha,
      'sender_member_identity': _self,
      'member_identities': roster,
    });
    if (progress['terminal'] == true) throw StateError('附件发送链已终结，必须使用原控制描述');
    List<int> welcome;
    final saved = await crypto.pendingMessageResults('$group:add');
    if (saved.isNotEmpty) {
      final hex = (saved.single['result'] as Map)['welcome_wire_hex'] as String;
      welcome = [
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ];
    } else {
      await crypto.withMessage(
        '$group:create',
        () => crypto.createGroup(group),
      );
      final bundle = await crypto.withMessage(
        '$group:add',
        () => crypto.addMembers(group, packages),
      );
      if (bundle.welcome == null) throw StateError('附件Welcome缺失');
      welcome = bundle.welcome!.wireBytes;
    }
    await crypto.settlePendingCommit('$group:add', accepted: true);
    final state = await crypto.groupState(group);
    final actual = [...state.memberIdentities]..sort();
    if (state.epoch != 1 || jsonEncode(actual) != jsonEncode(roster)) {
      throw StateError('附件MLS实际名册不一致');
    }
    ChatContent content(int bytes, String sha) => contentBuilder(
      MlsAttachmentDescriptor(
        groupId: group,
        welcome: welcome,
        members: roster,
        sender: _self,
        chunkCount: count,
        plainSha256: plainSha,
        cipherByteSize: bytes,
        cipherSha256: sha,
      ),
    );
    // 在第一块发送链消费之前，验证最终控制描述最大64KiB。 / Before the consumption of the first sending chain, verify that the final control description is up to 64KiB.
    ChatPayloadCodec.encode(content(byteSize + count, _zeroDigest));
    await _verifyPrefix(target, progress, framed: true);
    final input = await source.open();
    try {
      for (var index = progress['next_chunk'] as int; index < count; index++) {
        await Future<void>.delayed(Duration.zero);
        await requireCurrent();
        await input.setPosition(index * chunkBytes);
        final plain = await _readExact(
          input,
          min(chunkBytes, byteSize - index * chunkBytes),
        );
        final payload = _encodeChunk(
          group,
          attachmentId,
          _self,
          index,
          count,
          byteSize,
          plain,
        );
        final wire = await crypto.withMessage(
          chunkMessageId(group, index),
          () => crypto.groupCreateMessage(group, payload),
        );
        if (wire.wireBytes.length + 4 > plain.length + frameOverhead) {
          throw StateError('MLS附件帧开销超限');
        }
        final length = ByteData(4)
          ..setUint32(0, wire.wireBytes.length, Endian.big);
        progress = await _persistChunk(target, progress, index, [
          ...length.buffer.asUint8List(),
          ...wire.wireBytes,
        ]);
        plain.fillRange(0, plain.length, 0);
        payload.fillRange(0, payload.length, 0);
      }
    } finally {
      await input.close();
    }
    if (await source.length() != byteSize || await digest(source) != plainSha) {
      throw StateError('附件源文件发送期间发生变化');
    }
    final result = content(await target.length(), await digest(target));
    ChatPayloadCodec.encode(result);
    await requireCurrent();
    await finish(group);
    return result;
  }

  /// 正常聊天MLS已经核验的控制描述才可调用；Welcome与每块真实发送者再次核验。 / The control description that has been verified by normal chat MLS can only be called; Welcome and each real sender are verified again.
  Future<File> open({
    required ChatContent content,
    required File cipher,
    required File target,
    File? groupSidecar,
    MlsAttachmentTrace? trace,
  }) async {
    Future<T> phase<T>(String stage, Future<T> Function() action) =>
        trace == null ? action() : trace<T>(stage, action);

    await phase('input', () async {
      ChatPayloadCodec.encode(content);
      await requireCurrent();
      await _path(target);
    });
    final group = content.attachmentGroupId!;
    final count = content.attachmentChunkCount!;
    final size = content.byteSize!;
    await phase('cipher', () async {
      if (await cipher.length() != content.cipherByteSize ||
          await digest(cipher) != content.cipherSha256) {
        throw const MlsAttachmentCipherMismatch();
      }
    });
    var welcome = content.attachmentWelcome!;
    var members = content.attachmentMemberIdentities!;
    if (content.groupSidecar case final reference?) {
      if (groupSidecar == null) throw const FormatException('attachment_group_sidecar_missing');
      final descriptor = await phase('group_sidecar', () async {
        await _path(groupSidecar);
        if (await groupSidecar.length() != reference.size) {
          throw const FormatException('attachment_group_sidecar_invalid');
        }
        final bytes = await groupSidecar.readAsBytes();
        if (hash.sha256.convert(bytes).toString() != reference.sha256) {
          throw const FormatException('attachment_group_sidecar_invalid');
        }
        final parts = jsonDecode(utf8.decode(bytes));
        if (parts is! List || parts.length != 2 || parts[0] is! String || parts[1] is! List) {
          throw const FormatException('attachment_group_sidecar_invalid');
        }
        final roster = (parts[1] as List).cast<String>();
        if (!roster.contains(_self) || !roster.contains(content.senderIdentity) ||
            roster.length != roster.toSet().length || chatAttachmentRosterDigest(roster) != reference.rosterSha256) {
          throw const FormatException('attachment_group_sidecar_invalid');
        }
        return (parts[0] as String, roster);
      });
      (welcome, members) = descriptor;
    }
    final (initial, welcomeBytes) = await phase('progress', () async {
      final welcomeBytes = base64Url.decode(
        welcome.padRight((welcome.length + 3) ~/ 4 * 4, '='),
      );
      final result = await _action('begin_attachment', {
        'cipher_byte_size': content.cipherByteSize!,
        'cipher_sha256': content.cipherSha256!,
        'welcome_sha256': hash.sha256.convert(welcomeBytes).toString(),
        'group_id': group,
        'direction': 'receive',
        'chunk_count': count,
        'byte_size': size,
        'plain_sha256': content.plainSha256!,
        'sender_member_identity': content.senderIdentity!,
        'member_identities': members,
      });
      if (result['terminal'] == true) throw StateError('附件接收链已终结，不能重新入组');
      return (result, welcomeBytes);
    });
    var progress = initial;
    await phase('welcome', () async {
      final id = '$group:welcome';
      final saved = await crypto.pendingMessageResults(id);
      if (saved.isEmpty) {
        final bytes = welcomeBytes;
        final joined = await crypto.withMessage(
          id,
          () => crypto.groupProcess(
            MlsWireMessage(
              conversationId: group,
              wireBytes: bytes,
              messageKind: MlsMessageKind.welcome,
            ),
          ),
        );
        if (!joined.isApplied ||
            joined.kind != GroupInboundKind.welcome ||
            joined.senderMemberIdentity != content.senderIdentity ||
            jsonEncode([...joined.memberIdentities!]..sort()) !=
                jsonEncode(members)) {
          throw StateError('附件Welcome合同不一致');
        }
      }
      await crypto.acknowledgeMessage(id);
    });
    await phase('roster', () async {
      final state = await crypto.groupState(group);
      if (state.epoch != 1 ||
          jsonEncode([...state.memberIdentities]..sort()) !=
              jsonEncode(members)) {
        throw StateError('附件当前MLS名册不一致');
      }
    });
    await phase('prefix', () => _verifyPrefix(target, progress, framed: false));
    await phase('chunks', () async {
      final input = await cipher.open();
      try {
        for (var index = 0; index < count; index++) {
          await Future<void>.delayed(Duration.zero);
          await requireCurrent();
          final wire = await _readFrame(input);
          if (index < (progress['next_chunk'] as int)) continue;
          final decoded = await crypto.withMessage(
            chunkMessageId(group, index),
            () => crypto.groupProcess(
              MlsWireMessage(
                conversationId: group,
                wireBytes: wire,
                messageKind: MlsMessageKind.application,
              ),
            ),
          );
          if (!decoded.isApplied ||
              decoded.kind != GroupInboundKind.application ||
              decoded.senderMemberIdentity != content.senderIdentity ||
              decoded.groupEpoch != 1 ||
              decoded.plaintext == null) {
            throw StateError('附件实际MLS块无效');
          }
          final plain = _decodeChunk(
            decoded.plaintext!,
            group,
            content.attachmentId!,
            content.senderIdentity!,
            index,
            count,
            size,
          );
          if (wire.length + 4 > plain.length + frameOverhead) {
            throw const FormatException('附件块开销越界');
          }
          progress = await _persistChunk(target, progress, index, plain);
          plain.fillRange(0, plain.length, 0);
          decoded.plaintext!.fillRange(0, decoded.plaintext!.length, 0);
        }
        if (await input.position() != await input.length()) {
          throw const FormatException('附件存在多余帧');
        }
      } finally {
        await input.close();
      }
    });
    await phase('plain', () async {
      if (await target.length() != size ||
          await digest(target) != content.plainSha256) {
        throw const FormatException('附件明文摘要错误');
      }
      await requireCurrent();
    });
    // 调用方在最终缓存系统保护提交之后才调用finish，不在此处提前删除接收组。 / The caller only calls finish after the final cache system protection submission, and does not delete the receiving group in advance here.
    return target;
  }

  static Map<String, Object> _header(
    String group,
    String attachment,
    String sender,
    int index,
    int count,
    int bytes,
  ) => {
    'group_id': group,
    'attachment_id': attachment,
    'sender_member_identity': sender,
    'chunk_index': index,
    'chunk_count': count,
    'byte_size': bytes,
  };

  static Uint8List _encodeChunk(
    String group,
    String attachment,
    String sender,
    int index,
    int count,
    int bytes,
    List<int> plain,
  ) {
    final header = utf8.encode(
      jsonEncode(_header(group, attachment, sender, index, count, bytes)),
    );
    if (header.length > 2044) throw StateError('附件块头超限');
    final length = ByteData(4)..setUint32(0, header.length, Endian.big);
    return Uint8List.fromList([
      ...length.buffer.asUint8List(),
      ...header,
      ...plain,
    ]);
  }

  static Uint8List _decodeChunk(
    List<int> payload,
    String group,
    String attachment,
    String sender,
    int index,
    int count,
    int bytes,
  ) {
    if (payload.length < 4) throw const FormatException('附件应用块截断');
    final data = Uint8List.fromList(payload);
    final length = ByteData.sublistView(data).getUint32(0, Endian.big);
    if (length == 0 || length > 2044 || 4 + length >= data.length) {
      throw const FormatException('附件块头错误');
    }
    final expected = utf8.encode(
      jsonEncode(_header(group, attachment, sender, index, count, bytes)),
    );
    if (jsonEncode(data.sublist(4, 4 + length)) != jsonEncode(expected)) {
      throw const FormatException('附件块身份、顺序或字段不一致');
    }
    final plain = Uint8List.fromList(data.sublist(4 + length));
    if (plain.length != min(chunkBytes, bytes - index * chunkBytes)) {
      throw const FormatException('附件明文块大小错误');
    }
    return plain;
  }
}

// 传输聊天附件并保留原HTTP适配边界。 / Transfer chat attachments and keep the original HTTP adaptation boundary.

// 通过系统TLS分块传输密文附件，限制正文并拒绝重定向和明文。 / Transmit micidtext attachments in blocks through the system TLS, restrict the text and reject redirection and plaintext.

const int chatAttachmentChunkBytes = 4 * 1024 * 1024;
const int chatGroupWireChunkBytes = 512 * 1024;
const int chatGroupWireMaxBytes = 32 * 1024 * 1024;

/// 一次 HTTPS 附件响应。生产实现会在返回前限制并收齐一个固定大小的密文块。 / A HTTPS attachment response. The production implementation will limit and collect a fixed-size cidtext block before returning.
final class ChatHttpResponse {
  const ChatHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Uint8List body;
}

/// 可注入测试替身的 HTTPS 边界；实现层禁止重定向和明文 HTTP。 / The HTTPS boundary can be injected into the test alias; the implementation layer prohibits redirection and plaintext HTTP.
abstract interface class ChatHttpAdapter {
  Future<ChatHttpResponse> putChunk({
    required Uri uri,
    required String bearerToken,
    required Uint8List body,
    required String cipherSha256,
  });

  Future<ChatHttpResponse> getChunk({
    required Uri uri,
    required String bearerToken,
    required int maximumBytes,
  });

  Future<void> dispose();
}

typedef ChatHttpAdapterFactory = ChatHttpAdapter Function();

/// 使用系统 TLS 的正式附件客户端。 / Use the release attachments client of the system TLS.
final class IoChatHttpAdapter implements ChatHttpAdapter {
  IoChatHttpAdapter({HttpClient? client}) : _client = client ?? HttpClient();

  final HttpClient _client;
  bool _disposed = false;
  bool _closed = false;
  final Set<HttpClientRequest> _requests = {};

  // 超时要终止实际请求。Future.timeout 本身不会停止 socket 或迟到的 openUrl。 / The actual request should be terminated if the timeout is exceeded. Future.timeout itself will not stop socket or late openUrl.
  Future<ChatHttpResponse> _request(
    String method,
    Uri uri,
    String bearerToken, {
    Uint8List? bytes,
    String? cipherSha256,
    required int maximumBytes,
  }) async {
    _validateRequest(uri, bearerToken);
    HttpClientRequest? active;
    var finished = false;
    final operation = () async {
      final request = await _client.openUrl(method, uri);
      if (finished || _disposed) {
        request.abort();
        throw const ChatConnectionException('attachment_cancelled');
      }
      active = request;
      _requests.add(request);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $bearerToken',
      );
      if (bytes != null) {
        request.headers
          ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
          ..set('x-chat-cipher-sha256', cipherSha256!);
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      return _readResponse(response, maximumBytes: maximumBytes);
    }();
    try {
      return await operation.timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const ChatConnectionException('attachment_timeout');
    } on ChatConnectionException {
      rethrow;
    } catch (_) {
      throw const ChatConnectionException('attachment_network_failed');
    } finally {
      finished = true;
      active?.abort();
      _requests.remove(active);
    }
  }

  @override
  Future<ChatHttpResponse> putChunk({
    required Uri uri,
    required String bearerToken,
    required Uint8List body,
    required String cipherSha256,
  }) async {
    return _request(
      'PUT',
      uri,
      bearerToken,
      bytes: body,
      cipherSha256: cipherSha256,
      maximumBytes: 0,
    );
  }

  @override
  Future<ChatHttpResponse> getChunk({
    required Uri uri,
    required String bearerToken,
    required int maximumBytes,
  }) async {
    _validateRequest(uri, bearerToken);
    if (maximumBytes <= 0 || maximumBytes > chatAttachmentChunkBytes) {
      throw const ChatConnectionException('attachment_size_invalid');
    }
    return _request('GET', uri, bearerToken, maximumBytes: maximumBytes);
  }

  Future<ChatHttpResponse> _readResponse(
    HttpClientResponse response, {
    required int maximumBytes,
  }) async {
    final body = BytesBuilder(copy: false);
    // 错误正文仅限量读取，不进入异常或 UI；成功 PUT 必须为空。 / The error body is limited to quantitative reading, and does not enter the exception or UI; the successful PUT must be empty.
    final limit = response.statusCode >= 300 ? 16 * 1024 : maximumBytes;
    await for (final bytes in response) {
      if (limit == 0 && bytes.isNotEmpty) {
        throw const ChatConnectionException('attachment_response_invalid');
      }
      if (body.length + bytes.length > limit) {
        throw const ChatConnectionException('attachment_size_invalid');
      }
      body.add(bytes);
    }
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      if (values.isNotEmpty) headers[name.toLowerCase()] = values.first;
    });
    return ChatHttpResponse(
      statusCode: response.statusCode,
      headers: Map.unmodifiable(headers),
      body: body.takeBytes(),
    );
  }

  void _validateRequest(Uri uri, String bearerToken) {
    if (_disposed ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        bearerToken.isEmpty ||
        bearerToken.length > 16 * 1024 ||
        bearerToken.codeUnits.any((unit) => unit <= 32 || unit >= 127)) {
      throw const ChatConnectionException('attachment_request_invalid');
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    if (_closed) return;
    var failed = false;
    for (final request in List<HttpClientRequest>.of(_requests)) {
      try {
        request.abort();
        _requests.remove(request);
      } catch (_) {
        failed = true;
      }
    }
    try {
      _client.close(force: true);
    } catch (_) {
      failed = true;
    }
    if (failed) {
      throw const ChatConnectionException('attachment_cleanup_failed');
    }
    _closed = true;
  }
}

/// 聊天服务模块附件数据面：只传端到端加密后的密文字节。 / Chat service module attachment data surface: only transmit end-to-end encrypted encrypted text sections.
final class ChatAttachmentTransport {
  ChatAttachmentTransport({
    required ChatAccess access,
    ChatHttpAdapter? adapter,
  }) : _access = access,
       _adapter = adapter ?? IoChatHttpAdapter() {
    _access.validate(DateTime.now().millisecondsSinceEpoch);
    _expiry = Timer(
      Duration(
        milliseconds:
            _access.expiresAtMillis -
            DateTime.now().millisecondsSinceEpoch -
            60000,
      ),
      () {
        unawaited(dispose().catchError((Object _) {}));
      },
    );
  }

  final ChatAccess _access;
  final ChatHttpAdapter _adapter;
  Timer? _expiry;
  bool _disposed = false;
  Future<void>? _disposing;
  bool _closed = false;
  final Set<Completer<ChatHttpResponse>> _pending = {};

  Future<ChatHttpResponse> _bounded(Future<ChatHttpResponse> operation) async {
    final cancellation = Completer<ChatHttpResponse>();
    _pending.add(cancellation);
    try {
      return await Future.any([
        operation,
        cancellation.future,
      ]).timeout(const Duration(seconds: 12));
    } on TimeoutException {
      // 关闭本许可所属适配器，不能留下带授权的请求在后台继续传输。 / Turn off the adapter to which this license belongs, and the authorized request cannot be left to continue transmission in the background.
      await dispose();
      throw const ChatConnectionException('attachment_timeout');
    } finally {
      _pending.remove(cancellation);
    }
  }

  void _ensureCurrent() {
    if (_disposed) {
      throw const ChatConnectionException('attachment_cancelled');
    }
    _access.validate(DateTime.now().millisecondsSinceEpoch);
  }

  Uri _chunkUri(String ownerCid, String attachmentId, int chunkIndex) {
    _ensureCurrent();
    return _access.attachmentChunkUrl(ownerCid, attachmentId, chunkIndex);
  }

  Future<void> putGroupWireChunk({
    required String owner, required String id, required int index,
    required Uint8List bytes,
  }) async {
    _ensureCurrent();
    if (bytes.isEmpty || bytes.length > chatGroupWireChunkBytes) {
      throw const ChatConnectionException('group_wire_size_invalid');
    }
    final result = await _bounded(_adapter.putChunk(
      uri: _access.groupWireChunkUrl(owner, id, 'upload', index),
      bearerToken: _access.accessToken,
      body: bytes,
      cipherSha256: crypto.sha256.convert(bytes).toString(),
    ));
    _ensureCurrent();
    if (result.statusCode != HttpStatus.noContent || result.body.isNotEmpty) {
      throw ChatConnectionException('group_wire_upload_${result.statusCode}');
    }
  }

  Future<({Uint8List bytes, File? cache})> getGroupWire(
    String owner, GroupWireReference wire,
  ) async {
    if (wire.size <= 0 || wire.size > chatGroupWireMaxBytes ||
        !const {'commit', 'welcome'}.contains(wire.kind) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(wire.sha256)) {
      throw const ChatConnectionException('group_wire_manifest_invalid');
    }
    final directory = _access.groupWireCache;
    final key = crypto.sha256.convert(utf8.encode(
      '$owner/${wire.operationId}/${wire.kind}/${wire.sha256}',
    )).toString();
    File? cache;
    var offset = 0;
    if (directory != null) {
      await directory.create(recursive: true);
      cache = File('${directory.path}/$key');
      final type = await FileSystemEntity.type(cache.path, followLinks: false);
      if (type == FileSystemEntityType.file) {
        final length = await cache.length();
        offset = length == wire.size ? length
            : length < wire.size ? length - length % chatGroupWireChunkBytes : 0;
        if (offset != length) {
          final output = await cache.open(mode: FileMode.append);
          try { await output.truncate(offset); } finally { await output.close(); }
        }
      } else if (type != FileSystemEntityType.notFound) {
        throw const ChatConnectionException('group_wire_cache_invalid');
      }
    }
    final memory = BytesBuilder(copy: false);
    while (offset < wire.size) {
      _ensureCurrent();
      final size = min(chatGroupWireChunkBytes, wire.size - offset);
      final uri = _access.groupWireChunkUrl(owner, wire.operationId, wire.kind,
        offset ~/ chatGroupWireChunkBytes);
      final result = await _bounded(_adapter.getChunk(
        uri: uri, bearerToken: _access.accessToken, maximumBytes: size,
      ));
      _ensureCurrent();
      if (result.statusCode != HttpStatus.ok) {
        throw ChatConnectionException('group_wire_download_${result.statusCode}');
      }
      if (result.body.length != size ||
          result.headers['x-chat-cipher-sha256'] != crypto.sha256.convert(result.body).toString()) {
        throw const ChatConnectionException('group_wire_chunk_mismatch');
      }
      if (cache == null) {
        memory.add(result.body);
      } else {
        await cache.writeAsBytes(result.body, mode: FileMode.append, flush: true);
      }
      offset += size;
    }
    final bytes = cache == null ? memory.takeBytes() : await cache.readAsBytes();
    if (bytes.length != wire.size || crypto.sha256.convert(bytes).toString() != wire.sha256) {
      if (cache != null) await cache.delete();
      throw const ChatConnectionException('group_wire_digest_mismatch');
    }
    return (bytes: bytes, cache: cache);
  }

  Future<void> putChunk({
    required String ownerCid,
    required String attachmentId,
    required int chunkIndex,
    required Uint8List bytes,
    required String cipherSha256,
  }) async {
    _validateDigest(cipherSha256);
    if (bytes.isEmpty || bytes.length > chatAttachmentChunkBytes) {
      throw const ChatConnectionException('attachment_size_invalid');
    }
    final actual = crypto.sha256.convert(bytes).toString();
    if (actual != cipherSha256.toLowerCase()) {
      throw const ChatConnectionException('attachment_hash_mismatch');
    }
    final resource = await _access.reserveAttachmentSend(
      uploadBytes: bytes.length,
    );
    late final ChatHttpResponse response;
    try {
      _ensureCurrent();
      resource?.sent();
      response = await _bounded(
        _adapter.putChunk(
          uri: _chunkUri(ownerCid, attachmentId, chunkIndex),
          bearerToken: _access.accessToken,
          body: bytes,
          cipherSha256: actual,
        ),
      );
      _access.finishResources(
        resource,
        headers: response.headers,
        accepted: response.statusCode >= 200 && response.statusCode < 300,
        errorCode: response.statusCode >= 500 ? 'storage_unavailable' : null,
      );
    } on Object {
      resource?.cancel();
      rethrow;
    }
    _ensureCurrent();
    if (response.statusCode != HttpStatus.noContent ||
        response.body.isNotEmpty) {
      throw ChatConnectionException('attachment_upload_${response.statusCode}');
    }
  }

  Future<Uint8List> getChunk({
    required String ownerCid,
    required String attachmentId,
    required int chunkIndex,
    required int expectedBytes,
    String? expectedSha256,
  }) async {
    if (expectedSha256 != null) _validateDigest(expectedSha256);
    if (expectedBytes <= 0 || expectedBytes > chatAttachmentChunkBytes) {
      throw const ChatConnectionException('attachment_size_invalid');
    }
    _ensureCurrent();
    final response = await _bounded(
      _adapter.getChunk(
        uri: _chunkUri(ownerCid, attachmentId, chunkIndex),
        bearerToken: _access.accessToken,
        maximumBytes: expectedBytes,
      ),
    );
    _ensureCurrent();
    if (response.statusCode != HttpStatus.ok) {
      throw ChatConnectionException(
        'attachment_download_${response.statusCode}',
      );
    }
    final declaredLength = int.tryParse(
      response.headers['content-length'] ?? '',
    );
    final declaredHash = response.headers['x-chat-cipher-sha256']
        ?.toLowerCase();
    if (declaredHash == null) {
      throw const ChatConnectionException('attachment_hash_invalid');
    }
    _validateDigest(declaredHash);
    final expectedHash = expectedSha256?.toLowerCase();
    if (declaredLength != expectedBytes ||
        response.body.length != expectedBytes ||
        (expectedHash != null && declaredHash != expectedHash) ||
        crypto.sha256.convert(response.body).toString() != declaredHash) {
      throw const ChatConnectionException('attachment_hash_mismatch');
    }
    return response.body;
  }

  Future<void> dispose() {
    _disposed = true;
    for (final pending in _pending) {
      if (!pending.isCompleted) {
        pending.completeError(
          const ChatConnectionException('attachment_cancelled'),
        );
      }
    }
    _expiry?.cancel();
    _expiry = null;
    if (_closed) return Future<void>.value();
    final existing = _disposing;
    if (existing != null) return existing;
    late final Future<void> created;
    created = _adapter
        .dispose()
        .then((_) {
          _closed = true;
        })
        .whenComplete(() {
          if (identical(_disposing, created)) _disposing = null;
        });
    _disposing = created;
    return created;
  }
}

void _validateDigest(String value) {
  if (value.length != 64 ||
      !value.codeUnits.every(
        (unit) =>
            (unit >= 48 && unit <= 57) ||
            (unit >= 65 && unit <= 70) ||
            (unit >= 97 && unit <= 102),
      )) {
    throw const ChatConnectionException('attachment_hash_invalid');
  }
}

/// 对外只暴露稳定错误码，禁止把服务端或网络原文带入聊天 UI。 / Only expose the stable error code to the outside world, and it is forbidden to bring the original text of the server or network into the chat UI.
final class ChatConnectionException implements Exception {
  const ChatConnectionException(this.code);

  final String code;

  @override
  String toString() => 'ChatConnectionException($code)';
}

/// 单条语音或视频消息的最长时长。 / Maximum duration for one voice or video message.
const Duration chatMessageMaximumDuration = Duration(minutes: 3);

/// 附件超过宿主应用给出的字节上限。 / An attachment exceeds the byte limit supplied by the host application.
class ChatMediaTooLargeException implements Exception {
  const ChatMediaTooLargeException({
    required this.byteSize,
    required this.limitBytes,
    this.kind,
  });

  final int byteSize;
  final int limitBytes;
  final ChatMessageKind? kind;

  @override
  String toString() =>
      'attachment size $byteSize exceeds limit $limitBytes bytes';
}

/// 语音或视频消息超过[chatMessageMaximumDuration]。 / A voice or video message exceeds [chatMessageMaximumDuration].
class ChatMediaTooLongException implements Exception {
  const ChatMediaTooLongException({
    required this.kind,
    required this.durationMs,
  });

  final ChatMessageKind kind;
  final int durationMs;

  @override
  String toString() => 'voice and video messages are limited to three minutes';
}

// 将会员模块提供的真实规格适配为聊天附件限额。 / Adapt the real specifications provided by the member module to the chat attachment limit.

/// 公民聊天模块的无状态会员适配；会员事实与附件额度唯一来自会员模块。 / The statusless member adaptation of the citizen chat module; the member facts and the attached quota are only from the member module.
class ChatMediaLimits {
  const ChatMediaLimits();

  int get _limit => MembershipAccess.currentChatFileMaxBytes;

  int limitForKind(ChatMessageKind kind) => switch (kind) {
    ChatMessageKind.image ||
    ChatMessageKind.video ||
    ChatMessageKind.file ||
    ChatMessageKind.audio => _limit,
    ChatMessageKind.text ||
    ChatMessageKind.sticker ||
    ChatMessageKind.transfer => 0,
  };


  bool exceedsForKind(ChatMessageKind kind, int byteSize) {
    if (kind == ChatMessageKind.text || kind == ChatMessageKind.sticker) {
      return false;
    }
    return byteSize > _limit;
  }
}

class ChatMediaDraft {
  const ChatMediaDraft({
    required this.kind,
    required this.fileName,
    required this.contentType,
    required this.sourcePath,
    required this.byteSize,
    this.width,
    this.height,
    this.durationMs,
    this.blurhash,
  });

  /// 媒体类型:image / video / file / audio。 / Media type: image / video / file / audio.
  final ChatMessageKind kind;

  /// 用户本机可见文件名。该字段只会进入 OpenMLS 明文，不写入 Worker 明文表。 / The file name can be seen by the user. This field will only enter OpenMLS intext, not in Worker intext.
  final String fileName;

  /// 文件 MIME 类型。 / File MIME type.
  final String contentType;

  /// 本机源文件路径。字节从此路径流式读取,不整块载入内存。 / The path of the native source file. Bytes are streamed from this path and not loaded into memory.
  final String sourcePath;

  /// 源文件字节数(= File(sourcePath).length())。 / The number of bytes of the source file (= File(sourcePath).length()).
  final int byteSize;

  /// image/video 像素宽高(可空;步骤2 采集时补齐)。 / Image/video pixel width and height (can be empty; step 2 complete when collecting).
  final int? width;
  final int? height;

  /// video/audio 时长毫秒(可空)。 / Video/audio duration milliseconds (can be empty).
  final int? durationMs;

  /// image/video 低清占位串(blurhash，可空;步骤2 生成)。 / Image/video low-definition placeor string (blurhash, can be empty; step 2 generated).
  final String? blurhash;
}

/// 已在本机缓存就绪的媒体句柄。 / The media handle that has been cached on the machine is ready.
///
/// 只返回路径与大小,**不返回整块字节**:5GB 媒体不允许载入内存,读取由调用方 / Only return the path and size, **do not return the whole byte**: 5GB media is not allowed to load memory, read by the caller
/// 按需流式进行。 / Stream on demand.
class ChatDownloadedAttachment {
  const ChatDownloadedAttachment({
    required this.attachmentId,
    required this.fileName,
    required this.contentType,
    required this.clearByteSize,
    required this.filePath,
  });

  /// OpenMLS 附件控制消息中的附件 ID。 / The attachment ID in the OpenMLS attachment control message.
  final String attachmentId;

  /// 用户可见文件名。 / The user can see the file name.
  final String fileName;

  /// 文件 MIME 类型。 / File MIME type.
  final String contentType;

  /// 明文字节数。 / The number of clear text sections.
  final int clearByteSize;

  /// App 私有缓存中的保存路径。 / The save path in the private cache of the App.
  final String filePath;
}

/// Chat 入站处理结果。 / Chat inbound processing results.
