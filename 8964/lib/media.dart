// 广场媒体制作、传输、本机存储、渲染和保护播放。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:citizen_membership/membership.dart';
import 'package:citizen_system/session.dart'
    show SquareApiException, SquareSession;
import 'package:citizen_square/models.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/social.dart'
    as social_store
    show Chunk, Media, MediaLink;
import 'package:citizen_system/theme.dart';
import 'package:citizen_square/api.dart' show SquareContentClient;
import 'package:citizen_user/user.dart' show SquareSessionProvider;
import 'package:citizen_user/user.dart' show SignedCitizenMediaImage;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_size_getter/file_input.dart';
import 'package:image_size_getter/image_size_getter.dart';
import 'package:isar_community/isar.dart';
import 'package:language/language.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

// 选择发布媒体，展示添加、移除和视频预览组件。 / Select Publish Media to display the Add, Remove, and Video Preview components.

// 封装设备相册选择，向编辑器交付已确定类型的文件和选择状态。 / Select the packaged device album, deliver the editor files with the determined type and selection status.

/// 发布页相册返回值：文件与资源类型在离开相册前已经确定。 / Return value of the album in the publish page: The file and resource types are already determined before leaving the album.
class ComposePickedMedia {
  const ComposePickedMedia({
    required this.file,
    required this.mediaKind,
    this.assetId,
  });

  final XFile file;
  final SquareMediaKind mediaKind;
  final String? assetId;
}

/// 已确认的纯图片选择；无法在相册恢复的既有资源由调用方继续保留。 / Confirmed pure image selections; existing resources that cannot be restored from the album will be retained by the caller.
class ComposeImageSelection {
  const ComposeImageSelection({
    required this.selected,
    this.missingAssetIds = const <String>[],
  });

  final List<ComposePickedMedia> selected;
  final List<String> missingAssetIds;
}

/// 公文与文章共用的设备相册边界，测试可注入假实现而不唤起系统权限。 / The boundary between shared devices for documents and articles, testing can inject fake implementations without invoking system permissions.
abstract class ComposeMediaPicker {
  const ComposeMediaPicker();

  /// 只允许选择图片，[maxImages] 是当前编辑器剩余可选数量。 / Only images can be selected, [maxImages] is the remaining optional number available in the current editor.
  Future<List<XFile>> pickImages(BuildContext context, int maxImages);

  /// 带既有相册资源预选的纯图片选择。返回 null 表示用户取消。 / Pure image selection with pre-selected resources from existing photo albums. Returning null indicates the user cancels.
  Future<ComposeImageSelection?> pickImagesWithSelection(
    BuildContext context,
    int maxImages, {
    List<String> selectedPhotoManagerAssetIds = const <String>[],
  }) async {
    final files = await pickImages(context, maxImages);
    if (files.isEmpty) return null;
    return ComposeImageSelection(
      selected: [
        for (final file in files)
          ComposePickedMedia(file: file, mediaKind: SquareMediaKind.image),
      ],
    );
  }

  /// 第一个选中项决定类型：一次返回最多九张图片或一个视频，两者不能混选。 / The first selected item determines the type: you can return up to nine images or one video at a time, but you cannot mix both.
  Future<List<ComposePickedMedia>> pickArticleMedia(BuildContext context);
}

/// 发布页唯一相册实现。Android 与 iOS 都使用同一 Flutter 相册网格，避免 Android / Implementation of the unique album on the publishing page. Both Android and iOS use the same Flutter album grid, avoiding Android
/// 回落到文件管理器，也避免平台系统选择器忽略数量或允许图片/视频混选。 / Return to the file manager to avoid the platform system selector ignoring the quantity or allowing image/video mix selection.
class DeviceComposeMediaPicker extends ComposeMediaPicker {
  const DeviceComposeMediaPicker();

  @override
  Future<List<XFile>> pickImages(BuildContext context, int maxImages) async {
    if (maxImages <= 0) return const <XFile>[];
    final assets = await AssetPicker.pickAssets(
      context,
      pickerConfig: AssetPickerConfig(
        maxAssets: maxImages,
        requestType: RequestType.image,
        themeColor: AppTheme.primary,
        textDelegate: const AssetPickerTextDelegate(),
      ),
    );
    if (assets == null || assets.isEmpty) return const <XFile>[];
    final files = <XFile>[];
    for (final asset in assets.take(maxImages)) {
      final file = await asset.file;
      if (file == null) continue;
      files.add(await _toXFile(asset, file.path));
    }
    return files;
  }

  @override
  Future<ComposeImageSelection?> pickImagesWithSelection(
    BuildContext context,
    int maxImages, {
    List<String> selectedPhotoManagerAssetIds = const <String>[],
  }) async {
    if (maxImages <= 0) return null;
    final selectedAssets = <AssetEntity>[];
    final unavailableIds = <String>[];
    for (final id in selectedPhotoManagerAssetIds) {
      final asset = await AssetEntity.fromId(id);
      if (asset == null || asset.type != AssetType.image) {
        unavailableIds.add(id);
      } else {
        selectedAssets.add(asset);
      }
    }
    final pickerMaximum = maxImages - unavailableIds.length;
    if (pickerMaximum <= 0) {
      throw const FormatException('现有照片已达到9张，请先删除一张再增加');
    }
    if (!context.mounted) return null;
    final assets = await AssetPicker.pickAssets(
      context,
      pickerConfig: AssetPickerConfig(
        selectedAssets: selectedAssets,
        maxAssets: pickerMaximum,
        requestType: RequestType.image,
        themeColor: AppTheme.primary,
        textDelegate: const AssetPickerTextDelegate(),
      ),
    );
    if (assets == null) return null;
    final selected = <ComposePickedMedia>[];
    for (final asset in assets.take(pickerMaximum)) {
      final file = await asset.file;
      if (file == null) continue;
      selected.add(
        ComposePickedMedia(
          file: await _toXFile(asset, file.path),
          mediaKind: SquareMediaKind.image,
          assetId: asset.id,
        ),
      );
    }
    return ComposeImageSelection(
      selected: selected,
      missingAssetIds: unavailableIds,
    );
  }

  @override
  Future<List<ComposePickedMedia>> pickArticleMedia(
    BuildContext context,
  ) async {
    final assets = await AssetPicker.pickAssets(
      context,
      // wechat_assets_picker 的 const assert 会触发 Dart 3.11 非原始相等限制，运行值保持不变。 / The const assert in wechat_assets_picker will trigger Dart 3.11 non-primitive equality restriction, and the running value will remain unchanged.
      // ignore: prefer_const_constructors
      pickerConfig: AssetPickerConfig(
        maxAssets: 9,
        requestType: RequestType.common,
        specialPickerType: SpecialPickerType.wechatMoment,
        themeColor: AppTheme.primary,
        textDelegate: const AssetPickerTextDelegate(),
      ),
    );
    if (assets == null || assets.isEmpty) {
      return const <ComposePickedMedia>[];
    }
    final selectedKind = assets.first.type;
    // 组件已在选择界面内互斥；返回边界仍失败关闭，避免异常平台数据进入编辑器。 / Components are mutually exclusive within the selection interface; the return boundary still fails to close, avoiding the abnormal platform data entering the editor.
    if ((selectedKind != AssetType.image && selectedKind != AssetType.video) ||
        assets.any((asset) => asset.type != selectedKind) ||
        (selectedKind == AssetType.video && assets.length != 1) ||
        (selectedKind == AssetType.image && assets.length > 9)) {
      throw const FormatException('一次只能选择 1 个视频，或 1–9 张图片');
    }
    final files = <ComposePickedMedia>[];
    for (final asset in assets) {
      final file = await asset.file;
      if (file == null) continue;
      files.add(
        ComposePickedMedia(
          file: await _toXFile(asset, file.path),
          mediaKind: asset.type == AssetType.video
              ? SquareMediaKind.video
              : SquareMediaKind.image,
          assetId: asset.id,
        ),
      );
    }
    return files;
  }

  Future<XFile> _toXFile(AssetEntity asset, String filePath) async {
    final title = await asset.titleAsync;
    return XFile(
      filePath,
      name: title.isEmpty ? null : title,
      mimeType: await asset.mimeTypeAsync,
    );
  }
}

// 提供共用媒体添加删除按钮、视频预览和缩略图选择控件。 / Provides a shared media add and remove button, video preview and thumbnail selection controls.

/// 公文、文章、视频共用的无外框媒体入口；禁用时保留位置并显示灰色。 / A media entry point for shared documents, articles, and videos without a frame; it retains its position and displays in gray when disabled.
class ComposeMediaAddButton extends StatelessWidget {
  const ComposeMediaAddButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 34,
    this.iconSize,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;

  /// 图形自身留白不同时可独立校准视觉尺寸，按钮点击区域仍由 [size] 统一控制。 / The individual whitespace of the graphic can be independently calibrated for visual dimensions at the same time, and the button click area is still controlled uniformly by [size].
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: size, height: size),
      iconSize: iconSize ?? size * 0.66,
      color: AppTheme.primary,
      disabledColor: AppTheme.textTertiary,
      icon: Icon(icon),
    );
  }
}

/// 所有发布媒体统一使用的圆形叉号，禁止各编辑器另造删除按钮。 / All circular crosshairs used in published media are uniform; no additional delete buttons should be created by any editor.
class ComposeMediaRemoveButton extends StatelessWidget {
  const ComposeMediaRemoveButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    this.size = 28,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Material(
        color: Colors.black.withAlpha(0x99),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: Icon(
              Icons.close_rounded,
              size: size * 0.64,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// 本地视频真实画面组件。使用仓库现有 video_player，不生成第二份封面文件。 / Local video real-time screen component. Uses existing video_player from repository, does not generate a second cover file.
/// [interactive] 为 true 时点击切换播放；缩略图模式固定停在首帧。 / [interactive] Click to switch playback when true; the thumbnail mode is fixed at the first frame.
class ComposeLocalVideoPreview extends StatefulWidget {
  const ComposeLocalVideoPreview({
    super.key,
    required this.path,
    this.interactive = false,
    this.fit = BoxFit.cover,
  });

  final String path;
  final bool interactive;
  final BoxFit fit;

  @override
  State<ComposeLocalVideoPreview> createState() =>
      _ComposeLocalVideoPreviewState();
}

class _ComposeLocalVideoPreviewState extends State<ComposeLocalVideoPreview> {
  VideoPlayerController? _controller;
  Object? _error;
  int _initializationGeneration = 0;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void didUpdateWidget(covariant ComposeLocalVideoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _initialize();
  }

  Future<void> _initialize() async {
    final generation = ++_initializationGeneration;
    final previous = _controller;
    _controller = null;
    if (previous != null) await previous.dispose();
    if (!mounted || generation != _initializationGeneration) return;
    setState(() => _error = null);
    final file = File(widget.path);
    if (!file.existsSync()) {
      setState(() => _error = const FormatException('视频文件不存在'));
      return;
    }
    final controller = VideoPlayerController.file(file);
    try {
      await controller.initialize();
      await controller.seekTo(Duration.zero);
      if (!mounted || generation != _initializationGeneration) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
    } on Object catch (error) {
      await controller.dispose();
      if (mounted && generation == _initializationGeneration) {
        setState(() => _error = error);
      }
    }
  }

  @override
  void dispose() {
    _initializationGeneration++;
    _controller?.dispose();
    super.dispose();
  }

  void _togglePlayback() {
    final controller = _controller;
    if (!widget.interactive || controller == null) return;
    if (controller.value.isPlaying) {
      controller.pause();
    } else {
      controller.play();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_error != null ||
        controller == null ||
        !controller.value.isInitialized) {
      return const ColoredBox(
        color: AppTheme.surfaceElevated,
        child: Center(
          child: Icon(
            Icons.videocam_off_outlined,
            color: AppTheme.textTertiary,
          ),
        ),
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.interactive ? _togglePlayback : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          FittedBox(
            fit: widget.fit,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: controller.value.size.width,
              height: controller.value.size.height,
              child: VideoPlayer(controller),
            ),
          ),
          if (widget.interactive)
            Center(
              child: Icon(
                controller.value.isPlaying
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_fill_rounded,
                size: 46,
                color: Colors.white.withAlpha(0xDD),
              ),
            ),
        ],
      ),
    );
  }
}

/// 视频选中后占用原视频图标位置，显示同一文件首帧；点击可重新选择。 / After selecting the video, it occupies the position of the original video icon and displays the first frame of the same file; you can choose again by clicking.
class ComposeVideoThumbnailButton extends StatelessWidget {
  const ComposeVideoThumbnailButton({
    super.key,
    required this.path,
    required this.onPressed,
    this.size = 34,
  });

  final String path;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '重新选择视频',
      child: Material(
        color: AppTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox.square(
            dimension: size,
            child: ComposeLocalVideoPreview(path: path),
          ),
        ),
      ),
    );
  }
}

// 消费原媒体规格，构造草稿并处理图片及视频衍生物。 / Consume original media specifications, construct drafts and process image and video derivatives.

// 按授权规格生成图片和视频衍生物，管理原生文件保护及临时清理。 / Generate image and video derivatives according to authorized specifications, manage native file protection and temporary cleanup.

enum SquareMediaDerivativeKind { thumbnail, cover }

final class SquareMediaDerivative {
  const SquareMediaDerivative({
    required this.mediaIndex,
    required this.derivativeKind,
    required this.path,
    required this.contentType,
    required this.byteSize,
  });

  final int mediaIndex;
  final SquareMediaDerivativeKind derivativeKind;
  final String path;
  final String contentType;
  final int byteSize;
}

/// 一次发布所生成的全部临时媒体；主文件和衍生图必须同生共灭。 / All temporary media generated by a single release; the main file and the derivative diagram must coexist.
final class SquareProcessedMediaBatch {
  SquareProcessedMediaBatch({
    required List<SquareLocalMediaDraft> mediaDrafts,
    required List<SquareMediaDerivative> derivatives,
    required this.temporaryDirectory,
  }) : mediaDrafts = List.unmodifiable(mediaDrafts),
       derivatives = List.unmodifiable(derivatives);

  final List<SquareLocalMediaDraft> mediaDrafts;
  final List<SquareMediaDerivative> derivatives;
  final Directory temporaryDirectory;

  Future<void> deleteTemporaryFiles() async {
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  }
}

final class SquareVideoCapability {
  const SquareVideoCapability({
    required this.canEncodeHevc,
    required this.canDecodeHevc,
  });

  final bool canEncodeHevc;
  final bool canDecodeHevc;
}

final class SquareVideoTranscodeRequest {
  const SquareVideoTranscodeRequest({
    required this.inputPath,
    required this.outputPath,
    required this.coverPath,
    required this.policy,
  });

  final String inputPath;
  final String outputPath;
  final String coverPath;
  final SquareMediaPolicy policy;

  Map<String, Object?> toChannelArguments() => <String, Object?>{
    'input_path': inputPath,
    'output_path': outputPath,
    'cover_path': coverPath,
    'video_width': policy.videoWidth,
    'video_height': policy.videoHeight,
    'video_bitrate': policy.videoBitrate,
    'video_peak_bitrate': policy.videoPeakBitrate,
    'audio_bitrate': policy.audioBitrate,
    'audio_sample_rate': policy.audioSampleRate,
    'video_frame_rate': policy.videoFrameRate,
    'keyframe_secs': policy.keyframeSecs,
    'video_max_seconds': policy.videoMaxSeconds,
    'video_max_bytes': policy.videoMaxBytes,
    'cover_dimension': policy.coverDimension,
    'cover_quality': policy.coverQuality,
    'cover_bytes': policy.coverBytes,
  };
}

final class SquareVideoTranscodeResult {
  const SquareVideoTranscodeResult({
    required this.videoSecs,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.videoFrameRate,
    required this.videoAverageBitrate,
    required this.videoPeakBitrate,
    required this.byteSize,
    required this.coverByteSize,
    required this.videoCodec,
    required this.sampleEntry,
    required this.fastStart,
    required this.isSdr,
  });

  final int videoSecs;
  final int pixelWidth;
  final int pixelHeight;
  final double videoFrameRate;
  final int videoAverageBitrate;
  final int videoPeakBitrate;
  final int byteSize;
  final int coverByteSize;
  final String videoCodec;
  final String sampleEntry;
  final bool fastStart;
  final bool isSdr;

  factory SquareVideoTranscodeResult.fromChannel(Object? value) {
    if (value is! Map) throw const FormatException('视频转码响应不合法');
    int intValue(String key) {
      final raw = value[key];
      if (raw is int) return raw;
      return int.tryParse(raw?.toString() ?? '') ?? -1;
    }

    double doubleValue(String key) {
      final raw = value[key];
      if (raw is num) return raw.toDouble();
      return double.tryParse(raw?.toString() ?? '') ?? -1;
    }

    return SquareVideoTranscodeResult(
      videoSecs: intValue('video_secs'),
      pixelWidth: intValue('pixel_width'),
      pixelHeight: intValue('pixel_height'),
      videoFrameRate: doubleValue('video_frame_rate'),
      videoAverageBitrate: intValue('video_average_bitrate'),
      videoPeakBitrate: intValue('video_peak_bitrate'),
      byteSize: intValue('byte_size'),
      coverByteSize: intValue('cover_byte_size'),
      videoCodec: value['video_codec']?.toString() ?? '',
      sampleEntry: value['sample_entry']?.toString() ?? '',
      fastStart: value['fast_start'] == true,
      isSdr: value['is_sdr'] == true,
    );
  }
}

abstract interface class SquareVideoBridge {
  Future<SquareVideoCapability> capabilities();
  Future<SquareVideoTranscodeResult> transcode(
    SquareVideoTranscodeRequest request,
  );
  Future<void> cancel();
}

final class MethodChannelSquareVideoBridge implements SquareVideoBridge {
  const MethodChannelSquareVideoBridge();

  static const _channel = MethodChannel('citizenapp/square_media');

  /// 原生先建立文件保护，再允许写入媒体；没有平台实现时直接失败。 / The original system first establishes file protection, then allows writing to media; it fails directly if the platform does not implement it.
  Future<File> preparePlaybackFile(int byteSize) async {
    if (byteSize <= 0 || byteSize > SquareMediaPolicy.playbackBytes) {
      throw const FormatException('本地视频大小无效');
    }
    final path = await _channel.invokeMethod<String>('prepare_playback_file', {
      'byte_size': byteSize,
    });
    if (path == null || !path.startsWith('/')) {
      throw const FormatException('本地播放文件响应无效');
    }
    final file = File(path);
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.resolveSymbolicLinks() != path) {
        throw const FormatException('本地播放文件响应无效');
      }
      return file;
    } on Object {
      await deletePlaybackFile(file);
      rethrow;
    }
  }

  Future<void> verifyPlaybackFile(File file, int byteSize) =>
      _channel.invokeMethod<void>('verify_playback_file', {
        'output_path': file.path,
        'byte_size': byteSize,
      });

  /// 删除只由原生校验归属后执行，Dart再次回读，失败不得伪装成功。 / Deletion is only executed after the native verification of attribution, and Dart reads back again. Failure must not be disguised as success.
  Future<void> deletePlaybackFile(File file) async {
    await _channel.invokeMethod<void>('delete_playback_file', {
      'output_path': file.path,
    });
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('本地播放文件清理失败');
    }
  }

  @override
  Future<SquareVideoCapability> capabilities() async {
    final raw = await _channel.invokeMapMethod<String, Object?>('capabilities');
    if (raw == null) throw const FormatException('设备媒体能力响应为空');
    return SquareVideoCapability(
      canEncodeHevc: raw['can_encode_hevc'] == true,
      canDecodeHevc: raw['can_decode_hevc'] == true,
    );
  }

  @override
  Future<SquareVideoTranscodeResult> transcode(
    SquareVideoTranscodeRequest request,
  ) async {
    final raw = await _channel.invokeMethod<Object?>(
      'transcode_video',
      request.toChannelArguments(),
    );
    return SquareVideoTranscodeResult.fromChannel(raw);
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel_video');
}

typedef SquareTemporaryDirectoryFactory = Future<Directory> Function();
typedef SquareImageCompressOperation =
    Future<XFile?> Function({
      required String inputPath,
      required String outputPath,
      required int width,
      required int height,
      required int quality,
    });

/// 广场唯一手机端媒体处理入口；原始草稿永不原地覆盖。 / The only mobile media processing gateway in the plaza; the original draft is never covered in place.
final class SquareMediaProcessor {
  SquareMediaProcessor({
    SquareVideoBridge? videoBridge,
    SquareTemporaryDirectoryFactory? temporaryDirectoryFactory,
    SquareImageCompressOperation? imageCompressOperation,
  }) : _videoBridge = videoBridge ?? const MethodChannelSquareVideoBridge(),
       _temporaryDirectoryFactory =
           temporaryDirectoryFactory ?? _defaultTemporaryDirectory,
       _imageCompressOperation =
           imageCompressOperation ?? _defaultImageCompress;

  final SquareVideoBridge _videoBridge;
  final SquareTemporaryDirectoryFactory _temporaryDirectoryFactory;
  final SquareImageCompressOperation _imageCompressOperation;

  Future<SquareProcessedMediaBatch> process({
    required List<SquareLocalMediaDraft> mediaDrafts,
    required SquareMembershipPlan membershipPlan,
  }) async {
    final policy = SquareMediaPolicy.forPlan(membershipPlan);
    final temporaryDirectory = await _temporaryDirectoryFactory();
    await temporaryDirectory.create(recursive: true);
    final processed = <SquareLocalMediaDraft>[];
    final derivatives = <SquareMediaDerivative>[];
    try {
      for (var index = 0; index < mediaDrafts.length; index++) {
        final draft = mediaDrafts[index];
        if (draft.mediaKind == SquareMediaKind.image) {
          final item = await _processImage(
            draft: draft,
            mediaIndex: index,
            policy: policy,
            temporaryDirectory: temporaryDirectory,
          );
          processed.add(item.$1);
          derivatives.add(item.$2);
        } else {
          final item = await _processVideo(
            draft: draft,
            mediaIndex: index,
            policy: policy,
            temporaryDirectory: temporaryDirectory,
          );
          processed.add(item.$1);
          derivatives.add(item.$2);
        }
      }
      return SquareProcessedMediaBatch(
        mediaDrafts: processed,
        derivatives: derivatives,
        temporaryDirectory: temporaryDirectory,
      );
    } catch (_) {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
      rethrow;
    }
  }

  Future<void> cancel() => _videoBridge.cancel();

  Future<(SquareLocalMediaDraft, SquareMediaDerivative)> _processImage({
    required SquareLocalMediaDraft draft,
    required int mediaIndex,
    required SquareMediaPolicy policy,
    required Directory temporaryDirectory,
  }) async {
    final sourceSize = _readImageSize(draft.path);
    final primarySize = _fitLongestEdge(
      sourceSize.width,
      sourceSize.height,
      policy.imageDimension,
    );
    final primaryPath = path.join(temporaryDirectory.path, '$mediaIndex.webp');
    final primary = await _compressImageWithinLimit(
      inputPath: draft.path,
      outputPath: primaryPath,
      width: primarySize.width,
      height: primarySize.height,
      quality: policy.imageQuality,
      maxBytes: policy.imageBytes,
    );
    final primaryOutputSize = _readImageSize(primary.path);

    final thumbnailSize = _fitLongestEdge(
      primaryOutputSize.width,
      primaryOutputSize.height,
      policy.thumbnailDimension,
    );
    final thumbnailPath = path.join(
      temporaryDirectory.path,
      '${mediaIndex}_thumbnail.webp',
    );
    final thumbnail = await _compressImageWithinLimit(
      inputPath: primary.path,
      outputPath: thumbnailPath,
      width: thumbnailSize.width,
      height: thumbnailSize.height,
      quality: policy.thumbnailQuality,
      maxBytes: policy.thumbnailBytes,
    );
    return (
      SquareLocalMediaDraft(
        mediaKind: SquareMediaKind.image,
        path: primary.path,
        fileName: '${path.basenameWithoutExtension(draft.fileName)}.webp',
        contentType: 'image/webp',
        byteSize: primary.byteSize,
        pixelWidth: primaryOutputSize.width,
        pixelHeight: primaryOutputSize.height,
        assetId: draft.assetId,
      ),
      SquareMediaDerivative(
        mediaIndex: mediaIndex,
        derivativeKind: SquareMediaDerivativeKind.thumbnail,
        path: thumbnail.path,
        contentType: 'image/webp',
        byteSize: thumbnail.byteSize,
      ),
    );
  }

  Future<(SquareLocalMediaDraft, SquareMediaDerivative)> _processVideo({
    required SquareLocalMediaDraft draft,
    required int mediaIndex,
    required SquareMediaPolicy policy,
    required Directory temporaryDirectory,
  }) async {
    final duration = draft.videoSecs ?? 0;
    if (duration <= 0 || duration > policy.videoMaxSeconds) {
      throw const FormatException('视频时长超出当前会员档位上限');
    }
    final capability = await _videoBridge.capabilities();
    if (!capability.canEncodeHevc) {
      throw const FormatException('当前设备没有可用的硬件 HEVC 编码器，不能发布视频');
    }
    if (!capability.canDecodeHevc) {
      throw const FormatException('当前设备不能可靠解码 HEVC，不能发布视频');
    }
    final outputPath = path.join(temporaryDirectory.path, '$mediaIndex.mp4');
    final coverSourcePath = path.join(
      temporaryDirectory.path,
      '${mediaIndex}_cover_source.png',
    );
    final result = await _videoBridge.transcode(
      SquareVideoTranscodeRequest(
        inputPath: draft.path,
        outputPath: outputPath,
        coverPath: coverSourcePath,
        policy: policy,
      ),
    );
    _validateVideoResult(result, policy);
    if (!await File(outputPath).exists() ||
        !await File(coverSourcePath).exists()) {
      throw const FormatException('视频转码没有生成完整成品');
    }
    final actualBytes = await File(outputPath).length();
    final actualCoverSourceBytes = await File(coverSourcePath).length();
    if (actualBytes != result.byteSize ||
        actualCoverSourceBytes != result.coverByteSize) {
      throw const FormatException('视频转码文件大小与原生校验结果不一致');
    }
    final coverSourceSize = _readImageSize(coverSourcePath);
    final coverSize = _fitLongestEdge(
      coverSourceSize.width,
      coverSourceSize.height,
      policy.coverDimension,
    );
    final coverPath = path.join(
      temporaryDirectory.path,
      '${mediaIndex}_cover.webp',
    );
    final cover = await _compressImageWithinLimit(
      inputPath: coverSourcePath,
      outputPath: coverPath,
      width: coverSize.width,
      height: coverSize.height,
      quality: policy.coverQuality,
      maxBytes: policy.coverBytes,
    );
    await File(coverSourcePath).delete();
    return (
      SquareLocalMediaDraft(
        mediaKind: SquareMediaKind.video,
        path: outputPath,
        fileName: '${path.basenameWithoutExtension(draft.fileName)}.mp4',
        contentType: 'video/mp4',
        byteSize: actualBytes,
        videoSecs: result.videoSecs,
        pixelWidth: result.pixelWidth,
        pixelHeight: result.pixelHeight,
        assetId: draft.assetId,
      ),
      SquareMediaDerivative(
        mediaIndex: mediaIndex,
        derivativeKind: SquareMediaDerivativeKind.cover,
        path: cover.path,
        contentType: 'image/webp',
        byteSize: cover.byteSize,
      ),
    );
  }

  void _validateVideoResult(
    SquareVideoTranscodeResult result,
    SquareMediaPolicy policy,
  ) {
    if (result.videoCodec != 'hevc' || result.sampleEntry != 'hvc1') {
      throw const FormatException('视频成品不是唯一允许的 HEVC/hvc1');
    }
    if (!result.fastStart || !result.isSdr) {
      throw const FormatException('视频成品不满足 SDR 或快速起播要求');
    }
    if (result.videoSecs <= 0 ||
        result.videoSecs > policy.videoMaxSeconds ||
        result.pixelWidth <= 0 ||
        result.pixelHeight <= 0 ||
        result.pixelWidth > policy.videoWidth ||
        result.pixelHeight > policy.videoWidth ||
        result.pixelWidth > policy.videoHeight &&
            result.pixelHeight > policy.videoHeight ||
        result.videoFrameRate <= 0 ||
        result.videoFrameRate > policy.videoFrameRate + 0.01 ||
        result.videoAverageBitrate > policy.videoTotalBitrate * 1.08 ||
        result.videoPeakBitrate > policy.videoPeakBitrate ||
        result.byteSize <= 0 ||
        result.byteSize > policy.videoMaxBytes ||
        result.coverByteSize <= 0) {
      throw const FormatException('视频成品参数超出当前会员档位');
    }
  }

  Future<({String path, int byteSize})> _compressImageWithinLimit({
    required String inputPath,
    required String outputPath,
    required int width,
    required int height,
    required int quality,
    required int maxBytes,
  }) async {
    var attemptWidth = width;
    var attemptHeight = height;
    var attemptQuality = quality;
    for (var attempt = 0; attempt < 12; attempt++) {
      final attemptPath = '${path.withoutExtension(outputPath)}_$attempt.webp';
      final result = await _imageCompressOperation(
        inputPath: inputPath,
        outputPath: attemptPath,
        width: attemptWidth,
        height: attemptHeight,
        quality: attemptQuality,
      );
      if (result == null) throw const FormatException('图片压缩失败');
      final byteSize = await result.length();
      if (byteSize > 0 && byteSize <= maxBytes) {
        final finalFile = await File(result.path).rename(outputPath);
        return (path: finalFile.path, byteSize: byteSize);
      }
      try {
        await File(result.path).delete();
      } on FileSystemException {
        // 失败尝试仍位于本批次临时目录，批次结束时递归清理。 / Failed attempts are still located in the temporary directory of this batch, and will be recursively cleaned up at the end of the batch.
      }
      if (attemptQuality > 45) {
        attemptQuality -= 5;
      } else {
        attemptWidth = (attemptWidth * 0.85).round().clamp(2, width);
        attemptHeight = (attemptHeight * 0.85).round().clamp(2, height);
      }
    }
    throw const FormatException('图片无法压缩到当前会员档位上限');
  }

  ({int width, int height}) _readImageSize(String filePath) {
    final result = ImageSizeGetter.getSizeResult(FileInput(File(filePath)));
    final size = result.size;
    final width = size.needRotate ? size.height : size.width;
    final height = size.needRotate ? size.width : size.height;
    if (width <= 0 || height <= 0) throw const FormatException('图片尺寸不合法');
    return (width: width, height: height);
  }

  ({int width, int height}) _fitLongestEdge(
    int width,
    int height,
    int maxEdge,
  ) {
    final longest = width > height ? width : height;
    if (longest <= maxEdge) return (width: width, height: height);
    final scale = maxEdge / longest;
    return (
      width: _even((width * scale).round()),
      height: _even((height * scale).round()),
    );
  }

  int _even(int value) {
    final bounded = value < 2 ? 2 : value;
    return bounded.isEven ? bounded : bounded - 1;
  }

  static Future<Directory> _defaultTemporaryDirectory() async {
    final root = await getTemporaryDirectory();
    return Directory(
      path.join(
        root.path,
        'square_media',
        DateTime.now().microsecondsSinceEpoch.toString(),
      ),
    );
  }

  static Future<XFile?> _defaultImageCompress({
    required String inputPath,
    required String outputPath,
    required int width,
    required int height,
    required int quality,
  }) {
    return FlutterImageCompress.compressAndGetFile(
      inputPath,
      outputPath,
      minWidth: width,
      minHeight: height,
      quality: quality,
      format: CompressFormat.webp,
      autoCorrectionAngle: true,
      keepExif: false,
    );
  }
}

// 校验并消费服务端下发媒体规格，提供历史媒体安全读取上限。 / Verify and consume the media specifications sent by the server, providing a historical media security reading limit.

/// 手机只执行服务端下发的成品规格；本文件不定义三档额度或编码参数副本。 / The mobile phone only executes the finished product specifications issued by the server; this document does not define the three-file quota or a copy of the coding parameters.
final class SquareMediaPolicy {
  const SquareMediaPolicy._(this._plan);
  final SquareMembershipPlan _plan;

  // 历史已保存媒体的1024进制安全读取顶，与新上传额度无关，降档或调小上传规格不损坏旧内容。 / The top security reading in 1024-bit format of archived media is unaffected by the new upload limit, and downgrading or reducing the upload specifications will not damage the old content.
  static const int localImageBytes = 4 * 1024 * 1024;
  static const int playbackBytes = 3 * 1024 * 1024 * 1024;

  String get memberLevel => _plan.memberLevel;
  int get imageDimension => _plan.imageDimension;
  int get imageBytes => _plan.imageBytes;
  int get imageQuality => _value('image_quality');
  int get thumbnailDimension => _value('thumbnail_dimension');
  int get thumbnailQuality => _value('thumbnail_quality');
  int get thumbnailBytes => _value('thumbnail_bytes');
  int get coverDimension => _value('cover_dimension');
  int get coverQuality => _value('cover_quality');
  int get coverBytes => _value('cover_bytes');
  int get videoFrameRate => _value('video_frame_rate');
  int get keyframeSecs => _value('keyframe_secs');
  int get audioSampleRate => _value('audio_sample_rate');
  int get videoHeight => _value('video_height');
  int get videoWidth => _value('video_width');
  int get videoTotalBitrate => _value('video_total_bitrate');
  int get videoPeakBitrate => _value('video_peak_bitrate');
  int get audioBitrate => _value('audio_bitrate');
  int get videoBitrate => videoTotalBitrate - audioBitrate;
  int get videoMaxSeconds => _plan.video.videoMaxSeconds;
  int get videoMaxBytes => _plan.video.videoMaxBytes;

  int _value(String key) {
    final value = _plan.media[key];
    if (value == null || value <= 0) throw FormatException('媒体成品参数缺失：$key');
    return value;
  }

  static SquareMediaPolicy forPlan(SquareMembershipPlan plan) {
    if (!const ['freedom', 'democracy', 'spark'].contains(plan.memberLevel) ||
        plan.imageBytes <= 0 ||
        plan.imageDimension <= 0 ||
        plan.video.videoMaxBytes <= 0 ||
        plan.video.videoMaxSeconds <= 0) {
      throw const FormatException('会员媒体参数缺失');
    }
    final policy = SquareMediaPolicy._(plan);
    for (final key in const [
      'image_quality',
      'thumbnail_dimension',
      'thumbnail_quality',
      'thumbnail_bytes',
      'cover_dimension',
      'cover_quality',
      'cover_bytes',
      'video_frame_rate',
      'keyframe_secs',
      'audio_sample_rate',
      'video_height',
      'video_width',
      'video_total_bitrate',
      'video_peak_bitrate',
      'audio_bitrate',
    ]) {
      policy._value(key);
    }
    if (policy.imageQuality > 100 ||
        policy.thumbnailQuality > 100 ||
        policy.coverQuality > 100 ||
        policy.audioBitrate >= policy.videoTotalBitrate ||
        policy.videoPeakBitrate < policy.videoTotalBitrate) {
      throw const FormatException('媒体成品规格无效');
    }
    return policy;
  }
}

// 从相册文件构造公文、文章或视频使用的媒体草稿。 / Construct media drafts for official documents, articles or videos from album files.

/// 媒体草稿构造器类型；发布编辑器可在测试中注入稳定实现，生产环境统一使用下方实现。 / Media draft constructor type; the publishing editor can inject stable implementation into the test, and the production environment can use the implementation below uniformly.
typedef SquareMediaDraftBuilder =
    Future<SquareLocalMediaDraft> Function(
      XFile file,
      SquareMediaKind mediaKind,
    );

/// 从相册 [XFile] 构造公文、文章或视频发布共用的本地媒体草稿。 / Create a shared local media draft for documents, articles or videos to publish from the Gallery [XFile].
Future<SquareLocalMediaDraft> buildSquareMediaDraft(
  XFile file,
  SquareMediaKind mediaKind,
) async {
  final name = file.name.isNotEmpty ? file.name : path.basename(file.path);
  final contentType = file.mimeType ?? _inferContentType(name, mediaKind);
  int? durationSeconds;
  if (mediaKind == SquareMediaKind.video) {
    final controller = VideoPlayerController.file(File(file.path));
    try {
      await controller.initialize();
      durationSeconds = controller.value.duration.inMilliseconds <= 0
          ? null
          : (controller.value.duration.inMilliseconds / 1000).ceil();
    } finally {
      await controller.dispose();
    }
    if (durationSeconds == null) {
      throw const FormatException('无法读取视频时长');
    }
  }
  return SquareLocalMediaDraft(
    mediaKind: mediaKind,
    path: file.path,
    fileName: name,
    contentType: contentType,
    byteSize: await file.length(),
    videoSecs: durationSeconds,
  );
}

String _inferContentType(String fileName, SquareMediaKind mediaKind) {
  final ext = path.extension(fileName).toLowerCase();
  if (mediaKind == SquareMediaKind.video) {
    return ext == '.webm' ? 'video/webm' : 'video/mp4';
  }
  return switch (ext) {
    '.png' => 'image/png',
    '.webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}

// 保留广场媒体数据库、引用关系和原字节读取合同。 / Preserve the Square Media database, reference relationships and original byte read contracts.

// 按CID和内容槽位保存分块媒体字节、摘要及引用关系。 / Save block media bytes, abstracts and references by CID and content slots.

/// 媒体描述不含字节；列表读取不会把视频载入内存。 / Media descriptions do not include bytes; list reading does not load the video into memory.
class SquareStoredMedia {
  const SquareStoredMedia({
    required this.cidNumber,
    required this.mediaKind,
    required this.contentType,
    required this.byteSize,
    required this.bodyHash,
    this.isComplete = false,
  });

  final String cidNumber;
  final String mediaKind;
  final String contentType;
  final int byteSize;
  final String bodyHash;
  final bool isComplete;

  factory SquareStoredMedia._fromEntity(social_store.Media entity) {
    return SquareStoredMedia(
      cidNumber: entity.cidNumber,

      mediaKind: entity.mediaKind,
      contentType: entity.contentType,
      byteSize: entity.byteSize,
      bodyHash: entity.bodyHash,
      isComplete: entity.isComplete,
    );
  }
}

/// 一条内容的媒体槽位，CID 是关联归属，不从当前全局用户隐式推断。 / The CID of the media slot of a content is associated attribution, which is not implicitly inferred from the current global user.
class SquareMediaReference {
  const SquareMediaReference({
    required this.cidNumber,
    required this.bodyHash,
    required this.contentKind,
    required this.contentId,
    required this.mediaIndex,
    required this.mediaRole,
  });

  final String cidNumber;
  final String bodyHash;
  final String contentKind;
  final String contentId;
  final int mediaIndex;
  final String mediaRole;

  factory SquareMediaReference._fromEntity(social_store.MediaLink entity) {
    return SquareMediaReference(
      cidNumber: entity.cidNumber,
      bodyHash: entity.bodyHash,
      contentKind: entity.contentKind,
      contentId: entity.contentId,
      mediaIndex: entity.mediaIndex,
      mediaRole: entity.mediaRole,
    );
  }
}

class SquareMediaStoreException implements Exception {
  const SquareMediaStoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 广场媒体字节的唯一数据库入口，不访问网络或平台播放器。 / The only database entry point for Square Media Bytes, not accessed by network or platform players.
/// 文件来源以流导入，文件读取和哈希计算均在数据库事务之外。 / Import file sources as streams; both file reads and hashing occur outside database transactions.
///
/// 描述、分块、关联均属于 SocialIsar。每块单独提交，完整校验逐块读取； / Descriptions, blocks, and associations are all part of SocialIsar. Each block is submitted separately, and complete validation is read per block;
/// 中断后仍保持未完成，只有 finish 成功后才允许读取和建立关联。 / After the interruption, it remains incomplete, and only after the finish is successful is it allowed to read and establish associations.
/// 同一 CID 的操作跨实例串行，避免校验期间删除重建、写入或关联造成竞态； / Serialize operations for the same CID across instances to prevent delete-and-recreate, writes, or reference changes from racing with validation;
/// 哈希计算在数据库队列之外，不长期占用其它 Social 业务的事务。 / Compute hashes outside the database queue, without holding transactions needed by other Social operations for a long time.
class SquareMediaStore {
  const SquareMediaStore();

  static const int chunkSize = 1024 * 1024;
  static final Map<String, Future<void>> _tails = {};

  Future<SquareStoredMedia> saveFile({
    required String cidNumber,
    required String path,
    required String mediaKind,
    required String contentType,
    required int byteSize,
  }) async {
    final file = File(path);
    if (await file.length() != byteSize) _fail('媒体来源长度不匹配');
    final digest = (await sha256.bind(file.openRead()).first).toString();
    final media = SquareStoredMedia(
      cidNumber: cidNumber,

      mediaKind: mediaKind,
      contentType: contentType,
      byteSize: byteSize,
      bodyHash: digest,
    );
    await saveStream(media, file.openRead());
    return (await get(cidNumber: cidNumber, bodyHash: digest))!;
  }

  /// 将任意输入流归整为固定数据库块；不把整个视频载入内存。 / Convert any input stream into fixed database blocks; do not load the entire video into memory.
  /// 来源必须可提供已核实的长度与哈希，短流、长流和变更中的来源都无法完成。 / The source must provide a verified length and hash, and the source of short streams, long streams, and changes cannot be completed.
  Future<void> saveStream(
    SquareStoredMedia media,
    Stream<List<int>> stream,
  ) async {
    await begin(media);
    var block = Uint8List(chunkSize);
    var used = 0;
    var index = 0;
    var total = 0;
    await for (final bytes in stream) {
      total += bytes.length;
      if (total > media.byteSize) _fail('媒体来源长度发生变化');
      var offset = 0;
      while (offset < bytes.length) {
        final take = math.min(chunkSize - used, bytes.length - offset);
        block.setRange(used, used + take, bytes, offset);
        used += take;
        offset += take;
        if (used == chunkSize) {
          await writeChunk(
            cidNumber: media.cidNumber,
            bodyHash: media.bodyHash,
            partIndex: index++,
            bytes: block,
          );
          block = Uint8List(chunkSize);
          used = 0;
        }
      }
    }
    if (total != media.byteSize) _fail('媒体来源长度发生变化');
    if (used > 0) {
      await writeChunk(
        cidNumber: media.cidNumber,
        bodyHash: media.bodyHash,
        partIndex: index,
        bytes: Uint8List.sublistView(block, 0, used),
      );
    }
    await finish(cidNumber: media.cidNumber, bodyHash: media.bodyHash);
  }

  /// 帖子/草稿事务的同域组成操作：调用方必须已处于 SocialIsar 写事务。 / A composable operation in the same storage domain as post/draft transactions: the caller must already hold a SocialIsar write transaction.
  /// 先验证全部新引用再替换，失败由外层事务整体回滚，不允许先删草稿再补引用。 / Validate all new references before replacing them. On failure, the enclosing transaction rolls back in full; never delete the draft before adding its references.
  static Future<void> replaceReferencesInTransaction(
    Isar db, {
    required String cidNumber,
    required String contentKind,
    required String contentId,
    required List<SquareMediaReference> references,
  }) async {
    _validateContent(contentKind, contentId);
    final slots = <(int, String)>{};
    for (final ref in references) {
      _validateReference(ref);
      if (ref.cidNumber != cidNumber ||
          ref.contentKind != contentKind ||
          ref.contentId != contentId ||
          !slots.add((ref.mediaIndex, ref.mediaRole))) {
        _fail('媒体关联归属或槽位重复');
      }
      final media = await _requireMedia(db, cidNumber, ref.bodyHash);
      if (!media.isComplete) _fail('未完成媒体不能关联内容');
    }
    final previous = await db
        .collection<social_store.MediaLink>()
        .where()
        .contentIdCidNumberContentKindEqualTo(contentId, cidNumber, contentKind)
        .findAll();
    await db
        .collection<social_store.MediaLink>()
        .where()
        .contentIdCidNumberContentKindEqualTo(contentId, cidNumber, contentKind)
        .deleteAll();
    for (final ref in references) {
      await db.collection<social_store.MediaLink>().put(
        social_store.MediaLink()
          ..cidNumber = cidNumber
          ..bodyHash = ref.bodyHash
          ..contentKind = contentKind
          ..contentId = contentId
          ..mediaIndex = ref.mediaIndex
          ..mediaRole = ref.mediaRole,
      );
    }
    final retained = references.map((r) => r.bodyHash).toSet();
    for (final id
        in previous.map((r) => r.bodyHash).toSet().difference(retained)) {
      await _deleteIfUnreferenced(db, cidNumber, id);
    }
  }

  /// 同一内容删除/成功发布收尾使用；引用已转给帖子时其字节不会被误删。 / Used when deleting the same content or completing a successful publication; bytes whose references have moved to the post must not be deleted.
  static Future<void> removeContentInTransaction(
    Isar db, {
    required String cidNumber,
    required String contentKind,
    required String contentId,
  }) async {
    _validateContent(contentKind, contentId);
    final refs = await db
        .collection<social_store.MediaLink>()
        .where()
        .contentIdCidNumberContentKindEqualTo(contentId, cidNumber, contentKind)
        .findAll();
    await db.collection<social_store.MediaLink>().deleteAll(
      refs.map((r) => r.rowId).toList(),
    );
    for (final id in refs.map((r) => r.bodyHash).toSet()) {
      await _deleteIfUnreferenced(db, cidNumber, id);
    }
  }

  static Future<void> _deleteIfUnreferenced(
    Isar db,
    String cidNumber,
    String id,
  ) async {
    final count = await db
        .collection<social_store.MediaLink>()
        .where()
        .bodyHashCidNumberEqualTo(id, cidNumber)
        .count();
    if (count != 0) return;
    await db
        .collection<social_store.Chunk>()
        .where()
        .cidNumberBodyHashEqualToAnyPartIndex(cidNumber, id)
        .deleteAll();
    await db.collection<social_store.Media>().deleteByCidNumberBodyHash(
      cidNumber,
      id,
    );
  }

  /// 建立不可变描述；重试只接受完全相同的描述，不能由调用方标记完成。 / Create an immutable descriptor. Retries accept only an identical descriptor, and callers cannot mark it complete.
  Future<void> begin(SquareStoredMedia media) async {
    _validateMedia(media);
    if (media.isComplete) _fail('不能跳过媒体完整性校验');
    return _serial(
      media.cidNumber,
      () => SocialIsar.instance.writeTxn((db) async {
        final existing = await db
            .collection<social_store.Media>()
            .getByCidNumberBodyHash(media.cidNumber, media.bodyHash);
        if (existing != null) {
          if (existing.mediaKind != media.mediaKind ||
              existing.contentType != media.contentType ||
              existing.byteSize != media.byteSize) {
            _fail('媒体标识已对应不同内容');
          }
          return;
        }
        await db.collection<social_store.Media>().put(
          social_store.Media()
            ..cidNumber = media.cidNumber
            ..mediaKind = media.mediaKind
            ..contentType = media.contentType
            ..byteSize = media.byteSize
            ..bodyHash = media.bodyHash,
        );
      }),
    );
  }

  /// 写入一块；输入先复制，调用方之后修改缓冲区不能改变待保存内容。 / Write to a block; copy first, modify the buffer after the caller cannot change the content to be saved.
  /// 完全相同的块可安全重试，已存在但不同的字节必须拒绝。 / An identical chunk can be retried safely; reject bytes that differ from an existing chunk.
  Future<void> writeChunk({
    required String cidNumber,
    required String bodyHash,
    required int partIndex,
    required Uint8List bytes,
  }) async {
    _validateId(bodyHash);
    if (partIndex < 0 || bytes.isEmpty || bytes.length > chunkSize) {
      _fail('媒体分块范围不合法');
    }
    final owned = Uint8List.fromList(bytes);
    final digest = sha256.convert(owned).toString();
    return _serial(
      cidNumber,
      () => SocialIsar.instance.writeTxn((db) async {
        final media = await _requireMedia(db, cidNumber, bodyHash);
        if (owned.length != _chunkLength(media.byteSize, partIndex)) {
          _fail('媒体分块长度不匹配');
        }
        final existing = await db
            .collection<social_store.Chunk>()
            .getByCidNumberBodyHashPartIndex(cidNumber, bodyHash, partIndex);
        if (existing != null) {
          if (existing.partHash != digest ||
              !_sameBytes(existing.partBytes, owned)) {
            _fail('媒体分块重试内容不一致');
          }
          return;
        }
        if (media.isComplete) _fail('已完成媒体禁止补写分块');
        await db.collection<social_store.Chunk>().put(
          social_store.Chunk()
            ..cidNumber = cidNumber
            ..bodyHash = bodyHash
            ..partIndex = partIndex
            ..partBytes = owned
            ..partHash = digest,
        );
      }),
    );
  }

  /// 不拼接整个视频；逐块核验连续序号、每块长度、块哈希和整体 SHA-256。 / Do not concatenate the entire video; verify the consecutive sequence numbers, length of each block, block hashes, and overall SHA-256 sequentially.
  /// 任一步失败都不推进完成状态。重复完成仍重新校验，不信任旧标记。 / Failure of any step does not advance the completion state. Repeated completion is still re-checked, and the old mark is not trusted.
  Future<void> finish({required String cidNumber, required String bodyHash}) {
    return _serial(cidNumber, () async {
      final media = await SocialIsar.instance.read(
        (db) => _requireMedia(db, cidNumber, bodyHash),
      );
      final count = _chunkCount(media.byteSize);
      final storedCount = await SocialIsar.instance.read(
        (db) => db
            .collection<social_store.Chunk>()
            .where()
            .cidNumberBodyHashEqualToAnyPartIndex(cidNumber, bodyHash)
            .count(),
      );
      if (storedCount != count) _fail('媒体分块不完整');
      final result = _DigestSink();
      final sink = sha256.startChunkedConversion(result);
      try {
        for (var index = 0; index < count; index++) {
          sink.add(await _readChunk(media, index));
        }
      } finally {
        sink.close();
      }
      if (result.digest?.toString() != media.bodyHash) {
        _fail('媒体整体哈希不匹配');
      }
      await SocialIsar.instance.writeTxn((db) async {
        final current = await _requireMedia(db, cidNumber, bodyHash);
        if (current.rowId != media.rowId ||
            current.bodyHash != media.bodyHash) {
          _fail('媒体在校验期间发生变化');
        }
        current.isComplete = true;
        await db.collection<social_store.Media>().put(current);
      });
    });
  }

  Future<SquareStoredMedia?> get({
    required String cidNumber,
    required String bodyHash,
  }) {
    _validateId(bodyHash);
    return _serial(
      cidNumber,
      () => SocialIsar.instance.read((db) async {
        final media = await db
            .collection<social_store.Media>()
            .getByCidNumberBodyHash(cidNumber, bodyHash);
        return media == null ? null : SquareStoredMedia._fromEntity(media);
      }),
    );
  }

  /// 仅列出指定用户的描述，包含未完成状态供显式恢复；不读取分块集合。 / Only list the description of the specified user, including incomplete states for explicit recovery; do not read the block collection.
  Future<List<SquareStoredMedia>> listByCid(String cidNumber) {
    return _serial(
      cidNumber,
      () => SocialIsar.instance.read((db) async {
        final rows = await db
            .collection<social_store.Media>()
            .where()
            .cidNumberEqualToAnyBodyHash(cidNumber)
            .findAll();
        return rows.map(SquareStoredMedia._fromEntity).toList(growable: false);
      }),
    );
  }

  /// 精确范围读取，单次最多 1 MiB，可跨块；播放器按需继续请求下一段。 / Precise range reading, up to 1 MiB at a single time, can cross blocks; the player continues to request the next segment on demand.
  /// 不截短越界请求；EOF 仅允许零长度读取。缺块或块损坏必须报错。 / Do not truncate or exceed boundary requests; EOF only allows zero-length reading. Missing blocks or damaged blocks must be reported as an error.
  Future<Uint8List> readRange({
    required String cidNumber,
    required String bodyHash,
    required int offset,
    required int length,
  }) {
    return _serial(cidNumber, () async {
      if (offset < 0 || length < 0 || length > chunkSize) {
        _fail('媒体读取范围不合法');
      }
      final media = await SocialIsar.instance.read(
        (db) => _requireMedia(db, cidNumber, bodyHash),
      );
      if (!media.isComplete) _fail('媒体尚未完整保存');
      if (offset > media.byteSize || length > media.byteSize - offset) {
        _fail('媒体读取范围超出长度');
      }
      final bytes = Uint8List(length);
      var copied = 0;
      while (copied < length) {
        final position = offset + copied;
        final chunk = await _readChunk(media, position ~/ chunkSize);
        final start = position % chunkSize;
        final take = math.min(length - copied, chunk.length - start);
        bytes.setRange(copied, copied + take, chunk, start);
        copied += take;
      }
      return bytes;
    });
  }

  /// 原引擎复合索引最多三列；五个自然字段在同一写事务内精确核对。 / The existing engine supports at most three columns in a composite index; verify all five natural-key fields exactly within the same write transaction.
  static Future<social_store.MediaLink?> _slot(
    Isar db,
    SquareMediaReference reference,
  ) async {
    final rows = await db
        .collection<social_store.MediaLink>()
        .where()
        .contentIdCidNumberContentKindEqualTo(
          reference.contentId,
          reference.cidNumber,
          reference.contentKind,
        )
        .filter()
        .mediaIndexEqualTo(reference.mediaIndex)
        .mediaRoleEqualTo(reference.mediaRole)
        .limit(2)
        .findAll();
    if (rows.length > 1) _fail('媒体槽位自然字段重复');
    return rows.singleOrNull;
  }

  /// 一个槽位只能关联一份已完成媒体；更换媒体需先显式移除旧关联。 / A slot can only be associated with one completed media; changing media requires explicitly removing the old association first.
  Future<void> attach(SquareMediaReference reference) async {
    _validateReference(reference);
    return _serial(
      reference.cidNumber,
      () => SocialIsar.instance.writeTxn((db) async {
        final media = await _requireMedia(
          db,
          reference.cidNumber,
          reference.bodyHash,
        );
        if (!media.isComplete) _fail('未完成媒体不能关联内容');
        final existing = await _slot(db, reference);
        if (existing != null) {
          if (existing.bodyHash != reference.bodyHash) {
            _fail('媒体槽位已有不同关联');
          }
          return;
        }
        await db.collection<social_store.MediaLink>().put(
          social_store.MediaLink()
            ..cidNumber = reference.cidNumber
            ..bodyHash = reference.bodyHash
            ..contentKind = reference.contentKind
            ..contentId = reference.contentId
            ..mediaIndex = reference.mediaIndex
            ..mediaRole = reference.mediaRole,
        );
      }),
    );
  }

  Future<List<SquareMediaReference>> referencesForContent({
    required String cidNumber,
    required String contentKind,
    required String contentId,
  }) {
    _validateContent(contentKind, contentId);
    return _serial(
      cidNumber,
      () => SocialIsar.instance.read((db) async {
        final rows = await db
            .collection<social_store.MediaLink>()
            .where()
            .contentIdCidNumberContentKindEqualTo(
              contentId,
              cidNumber,
              contentKind,
            )
            .sortByMediaIndex()
            .thenByMediaRole()
            .findAll();
        return rows
            .map(SquareMediaReference._fromEntity)
            .toList(growable: false);
      }),
    );
  }

  /// 删除前匹配媒体标识，避免迟到的删除请求移除另一个媒体的新关联。 / Match the media identification before deletion to avoid late deletion requests to remove the new association of another media.
  Future<bool> detach(SquareMediaReference reference) async {
    _validateReference(reference);
    return _serial(
      reference.cidNumber,
      () => SocialIsar.instance.writeTxn((db) async {
        final existing = await _slot(db, reference);
        if (existing == null || existing.bodyHash != reference.bodyHash) {
          return false;
        }
        return db.collection<social_store.MediaLink>().delete(existing.rowId);
      }),
    );
  }

  /// 显式删除无引用媒体（包含未完成媒体）。引用检查与删除在同一事务； / Explicitly delete unreferenced media, including incomplete media. Check references and delete within the same transaction;
  /// 删引用本身不会触发此操作，不因打开页面、数量上限或时间自动淘汰。 / Deleting the reference itself will not trigger this operation, and it will not be automatically eliminated by opening the page, the upper limit of the number or the time.
  Future<bool> deleteUnused({
    required String cidNumber,
    required String bodyHash,
  }) {
    _validateId(bodyHash);
    return _serial(
      cidNumber,
      () => SocialIsar.instance.writeTxn((db) async {
        final media = await db
            .collection<social_store.Media>()
            .getByCidNumberBodyHash(cidNumber, bodyHash);
        if (media == null) return false;
        final references = await db
            .collection<social_store.MediaLink>()
            .where()
            .bodyHashCidNumberEqualTo(bodyHash, cidNumber)
            .count();
        if (references != 0) _fail('媒体仍被内容引用');
        await db
            .collection<social_store.Chunk>()
            .where()
            .cidNumberBodyHashEqualToAnyPartIndex(cidNumber, bodyHash)
            .deleteAll();
        return db.collection<social_store.Media>().delete(media.rowId);
      }),
    );
  }

  static Future<social_store.Media> _requireMedia(
    Isar db,
    String cidNumber,
    String bodyHash,
  ) async {
    _validateId(bodyHash);
    final media = await db
        .collection<social_store.Media>()
        .getByCidNumberBodyHash(cidNumber, bodyHash);
    if (media == null) _fail('当前用户没有此媒体');
    return media;
  }

  static Future<List<int>> _readChunk(
    social_store.Media media,
    int index,
  ) async {
    final chunk = await SocialIsar.instance.read(
      (db) =>
          db.collection<social_store.Chunk>().getByCidNumberBodyHashPartIndex(
            media.cidNumber,
            media.bodyHash,
            index,
          ),
    );
    if (chunk == null ||
        chunk.partBytes.length != _chunkLength(media.byteSize, index) ||
        sha256.convert(chunk.partBytes).toString() != chunk.partHash) {
      _fail('媒体分块缺失或损坏');
    }
    return chunk.partBytes;
  }

  static int _chunkCount(int size) => (size - 1) ~/ chunkSize + 1;

  static int _chunkLength(int size, int index) {
    if (index < 0 || index >= _chunkCount(size)) _fail('媒体分块序号越界');
    return math.min(chunkSize, size - index * chunkSize);
  }

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  static void _validateMedia(SquareStoredMedia media) {
    _validateId(media.bodyHash);
    if (!{'image', 'video'}.contains(media.mediaKind) ||
        !media.contentType.startsWith('${media.mediaKind}/') ||
        media.contentType.trim() != media.contentType ||
        media.contentType.length > 255 ||
        media.contentType.length <= media.mediaKind.length + 1 ||
        media.byteSize <= 0 ||
        media.byteSize > 0x1fffffffffffff ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(media.bodyHash)) {
      _fail('媒体描述不合法');
    }
  }

  static void _validateContent(String kind, String id) {
    _validateId(id);
    if (!{'draft', 'post', 'publication'}.contains(kind)) _fail('媒体关联内容类型不合法');
  }

  static void _validateReference(SquareMediaReference reference) {
    _validateId(reference.bodyHash);
    _validateContent(reference.contentKind, reference.contentId);
    if (reference.mediaIndex < 0 ||
        reference.mediaIndex > 0x1fffffffffffff ||
        !{'main', 'thumbnail', 'cover'}.contains(reference.mediaRole)) {
      _fail('媒体槽位不合法');
    }
  }

  static void _validateId(String value) {
    if (value.trim().isEmpty ||
        value.trim() != value ||
        utf8.encode(value).length > 512) {
      _fail('媒体或内容标识不合法');
    }
  }

  static Future<T> _serial<T>(String cid, Future<T> Function() action) async {
    // 复用现有 CID 载荷的字节边界，不在 App 另建号码格式或链上授权规则。 / Reuse the byte boundaries of existing CID payloads, without creating a separate number format or chain authorization rules in the App.
    if (cid.trim() != cid || cid.isEmpty || utf8.encode(cid).length > 32) {
      _fail('cid_number 格式不合法');
    }
    final previous = _tails[cid] ?? Future<void>.value();
    final result = previous.then((_) => action());
    // 失败只返回给本次调用者，不阻塞同一用户后续的显式恢复。 / Failure is returned only to the caller of this call, and does not block the explicit recovery of the same user in subsequent calls.
    final tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[cid] = tail;
    try {
      return await result;
    } finally {
      if (identical(_tails[cid], tail)) _tails.remove(cid);
    }
  }

  static Never _fail(String message) =>
      throw SquareMediaStoreException(message);
}

class _DigestSink implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest value) => digest = value;

  @override
  void close() {}
}

// 复用素材处理、直传与上传校验。

// 以当前会话准备Manifest和媒体上传，处理授权、实际用量及文件重试。 / Prepare Manifest and media upload with the current session, and process authorization, actual usage and file retry.

class SquareUploadedContent {
  const SquareUploadedContent({
    required this.session,
    required this.postId,
    required this.contentHash,
    required this.receiptId,
  });

  final SquareSession session;
  final String postId;
  final String contentHash;
  final String receiptId;
}

class SquarePreparedContent {
  SquarePreparedContent({
    this.postVisibility = SquarePostVisibility.public,
    required this.session,
    required this.postId,
    required this.contentHash,
    required this.receiptId,
    required this.manifestBytes,
    required List<SquareLocalMediaDraft> mediaDrafts,
    this.processedMedia,
    this.mediaReferences = const [],
  }) : mediaDrafts = List.unmodifiable(mediaDrafts);

  final SquarePostVisibility postVisibility;
  final SquareSession session;
  final String postId;
  final String contentHash;
  final String receiptId;
  final Uint8List manifestBytes;
  final List<SquareLocalMediaDraft> mediaDrafts;
  final SquareProcessedMediaBatch? processedMedia;
  final List<SquareMediaReference> mediaReferences;

  Future<void> deleteTemporaryMedia() async {
    await processedMedia?.deleteTemporaryFiles();
  }
}

/// 普通会话由唯一MLS会话服务提供，发布器不持有签名能力。 / Ordinary conversations are provided by the only MLS conversation service, and the publisher does not hold signing capability.
typedef SquareSessionResolver =
    Future<SquareSession> Function(String accountId);

/// 只消费已登记会话对应的服务端本地权益。未接入时不读取旧会员接口。
typedef SquarePublishRulesLoader =
    Future<SquareResourceAuthorization> Function(SquareSession session);

abstract class SquareContentUploader {
  Future<SquareSession> resumeSession(
    String accountId,
    SquareSessionResolver sessionForAccount,
  );
  Future<SquarePreparedContent> preparePostContent({
    required String accountId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    required SquareSessionResolver sessionForAccount,
    String? title,
    List<Map<String, Object?>>? contentSections,
    void Function(SquarePublishStage stage)? onStage,
  });

  Future<SquarePreparedContent> resumePreparedContent(
    SquareSession session,
    String postId,
    String contentHash,
    Uint8List manifest,
    SquarePostVisibility postVisibility,
  );
  Future<SquareUploadedContent> uploadPreparedContent(
    SquarePreparedContent prepared, {
    void Function(SquarePublishStage stage)? onStage,
  });
}

/// 只有真实手机端上传器实现本地媒体取消；测试替身不需要伪造原生通道。 / Only the real mobile phone uploader can achieve local media cancellation; the test double does not need to forge the native channel.
abstract interface class SquareMediaProcessingController {
  Future<void> cancelMediaProcessing();
}

class SquareUploadService
    implements SquareContentUploader, SquareMediaProcessingController {
  SquareUploadService({
    SquarePublishRulesLoader? loadRules,
    SquareContentClient? apiClient,
    SquareMediaProcessor? mediaProcessor,
  }) : _api = apiClient ?? SquareContentClient(),
       _mediaProcessor = mediaProcessor ?? SquareMediaProcessor(),
       _loadRules = loadRules;

  final SquareContentClient _api;
  final SquareMediaProcessor _mediaProcessor;
  final SquarePublishRulesLoader? _loadRules;

  @override
  Future<SquareSession> resumeSession(
    String accountId,
    SquareSessionResolver sessionForAccount,
  ) => sessionForAccount(accountId);

  @override
  Future<void> cancelMediaProcessing() => _mediaProcessor.cancel();

  @override
  Future<SquarePreparedContent> preparePostContent({
    required String accountId,
    required SquarePostType postType,
    SquarePostVisibility postVisibility = SquarePostVisibility.public,
    required String text,
    required List<SquareLocalMediaDraft> mediaDrafts,
    required SquareSessionResolver sessionForAccount,
    String? title,
    List<Map<String, Object?>>? contentSections,
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    onStage?.call(SquarePublishStage.signingIn);
    final session = await sessionForAccount(accountId);
    // 发布读取 CitizenServe 的资源授权与实际用量。 / Publish and read CitizenServe resource authorization and actual usage.
    // 与会员页/附件共用同一请求和结果；缺失或到期才读取，不每次强刷。 / Share the same request and result with member page/attachments; read only when missing or expired, not forcibly refreshed every time.
    final loadRules = _loadRules;
    if (loadRules == null) {
      throw const SquareApiException(
        '广场本地会员权益尚不可用',
        errorCode: 'square_local_entitlement_unavailable',
      );
    }
    final membership = await MembershipAccess.squarePublicationRules(
      session,
      loadRules,
    );
    await session.validateCurrent();
    final plan = membership.plan;
    final usageState = membership.usageState;
    if (!membership.allowed ||
        plan == null ||
        usageState == null ||
        membership.validUntil <= DateTime.now().millisecondsSinceEpoch) {
      throw const SquareApiException('需要有效会员才能发布广场内容');
    }
    final earlyError = validateSquarePostContent(
      postType: postType,
      title: title,
      text: text,
      mediaDrafts: mediaDrafts,
      contentSections: contentSections,
      plan: plan,
      usageState: usageState,
      processed: false,
    );
    if (earlyError != null) {
      throw SquarePreflightException(earlyError, 'upload_limit');
    }
    final earlyReservation = await MembershipAccess.resourceGate.reserve(
      origin: _api.baseUri.origin,
      session: session,
      operation: 'square',
      costs: const {},
    );
    SquareProcessedMediaBatch? processedMedia;
    try {
      if (mediaDrafts.isNotEmpty) {
        onStage?.call(SquarePublishStage.processingMedia);
        processedMedia = await _mediaProcessor.process(
          mediaDrafts: mediaDrafts,
          membershipPlan: plan,
        );
      }
      final finalMediaDrafts =
          processedMedia?.mediaDrafts ?? const <SquareLocalMediaDraft>[];
      final derivatives =
          processedMedia?.derivatives ?? const <SquareMediaDerivative>[];
      if (derivatives.length != finalMediaDrafts.length) {
        throw const SquareApiException('本地媒体衍生图数量不一致');
      }
      final validationError = validateSquarePostContent(
        postType: postType,
        title: title,
        text: text,
        mediaDrafts: finalMediaDrafts,
        contentSections: contentSections,
        plan: plan,
        usageState: usageState,
      );
      if (validationError != null) throw SquareApiException(validationError);

      final mediaManifests = <Map<String, Object?>>[];
      final mediaHashes = <String>[];
      final derivativeHashes = <String>[];
      for (final draft in finalMediaDrafts) {
        // 成品完整入库后才申请上传；数据库容量不足时不会发出媒体上传。 / Applications for uploading are only submitted after the complete inventory of the finished products is received; media uploads will not be issued when the database capacity is insufficient.
        final stored = await const SquareMediaStore().saveFile(
          cidNumber: session.cidNumber,
          path: draft.path,
          mediaKind: draft.mediaKind.workerValue,
          contentType: draft.contentType,
          byteSize: draft.byteSize,
        );
        final digest = stored.bodyHash;
        mediaHashes.add(digest);
        mediaManifests.add({
          'file_name': draft.fileName,
          'media_kind': draft.mediaKind.workerValue,
          'byte_size': draft.byteSize,
          'body_hash': digest,
          'pixel_width': draft.pixelWidth,
          'pixel_height': draft.pixelHeight,
          // 服务端按规范字节读取卡片前缀，图片的时长字段也显式编码。
          'video_secs': draft.videoSecs,
        });
      }
      for (final derivative in derivatives) {
        final stored = await const SquareMediaStore().saveFile(
          cidNumber: session.cidNumber,
          path: derivative.path,
          mediaKind: 'image',
          contentType: derivative.contentType,
          byteSize: derivative.byteSize,
        );
        derivativeHashes.add(stored.bodyHash);
        mediaManifests[derivative.mediaIndex]
          ..['preview_bytes'] = derivative.byteSize
          ..['preview_hash'] = stored.bodyHash;
      }

      final trimmedTitle = title?.trim() ?? '';
      final manifestBytes = _canonicalJsonBytes({
        'schema': 'citizenapp.square.post',
        'cid_number': session.cidNumber,
        'post_type': postType.workerValue,
        'post_title': trimmedTitle.isEmpty ? null : trimmedTitle,
        'text': text,
        // 唯一原件布局把卡片字段和第一项媒体放在前面。 / The unique original layout puts the card field and the first media in front.
        'media_items': mediaManifests,
        'content_sections': contentSections == null || contentSections.isEmpty
            ? null
            : contentSections,
      });
      final contentHash = sha256.convert(manifestBytes).toString();

      earlyReservation.cancel();
      final random = Random.secure();
      final postId = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        growable: false,
      ).join();
      return SquarePreparedContent(
        session: session,
        postId: postId,
        contentHash: contentHash,
        receiptId: postId,
        manifestBytes: manifestBytes,
        postVisibility: postVisibility,
        mediaDrafts: finalMediaDrafts,
        processedMedia: processedMedia,
        mediaReferences: [
          for (var i = 0; i < finalMediaDrafts.length; i++) ...[
            SquareMediaReference(
              cidNumber: session.cidNumber,
              bodyHash: mediaHashes[i],
              contentKind: 'publication',
              contentId: postId,
              mediaIndex: i,
              mediaRole: 'main',
            ),
            SquareMediaReference(
              cidNumber: session.cidNumber,
              bodyHash: derivativeHashes[i],
              contentKind: 'publication',
              contentId: postId,
              mediaIndex: i,
              mediaRole: derivatives[i].derivativeKind.name,
            ),
          ],
        ],
      );
    } catch (_) {
      earlyReservation.cancel();
      await processedMedia?.deleteTemporaryFiles();
      rethrow;
    }
  }

  @override
  Future<SquarePreparedContent> resumePreparedContent(
    SquareSession session,
    String postId,
    String contentHash,
    Uint8List manifest,
    SquarePostVisibility postVisibility,
  ) async => SquarePreparedContent(
    session: session,
    postId: postId,
    contentHash: contentHash,
    receiptId: postId,
    manifestBytes: manifest,
    postVisibility: postVisibility,
    mediaDrafts: const [],
    mediaReferences: await const SquareMediaStore().referencesForContent(
      cidNumber: session.cidNumber,
      contentKind: 'publication',
      contentId: postId,
    ),
  );

  @override
  Future<SquareUploadedContent> uploadPreparedContent(
    SquarePreparedContent prepared, {
    void Function(SquarePublishStage stage)? onStage,
  }) async {
    const store = SquareMediaStore();
    final session = prepared.session;
    try {
      onStage?.call(SquarePublishStage.uploadingMedia);
      final targets = await _api.beginUpload(
        session: session,
        postId: prepared.postId,
        manifest: prepared.manifestBytes,
        postVisibility: prepared.postVisibility,
      );
      final slots = {
        for (final ref in prepared.mediaReferences)
          (ref.mediaIndex, ref.mediaRole): ref.bodyHash,
      };
      for (final target in targets) {
        final role = target.objectRole == 'source' ? 'main' : target.objectRole;
        final hash = slots.remove((target.mediaIndex, role));
        if (hash == null) throw const SquareApiException('媒体上传授权与本地清单不一致');
        final stored = await store.get(
          cidNumber: session.cidNumber,
          bodyHash: hash,
        );
        if (stored == null || !stored.isComplete) {
          throw const SquareApiException('找不到本次发布保存的原始媒体');
        }
        Stream<List<int>> body() async* {
          for (
            var offset = 0;
            offset < stored.byteSize;
            offset += SquareMediaStore.chunkSize
          ) {
            yield await store.readRange(
              cidNumber: session.cidNumber,
              bodyHash: hash,
              offset: offset,
              length: min(stored.byteSize - offset, SquareMediaStore.chunkSize),
            );
          }
        }

        var current = target;
        if (current.expiresAt <= DateTime.now().millisecondsSinceEpoch) {
          final next = await _api.refreshUpload(
            session: session,
            postId: prepared.postId,
            target: current,
          );
          if (next == null) continue;
          current = next;
        }
        await _api.uploadMedia(
          session: session,
          upload: current,
          body: body,
          byteSize: stored.byteSize,
        );
      }
      onStage?.call(SquarePublishStage.completingStorage);
      final maxRounds = (prepared.mediaReferences.length + 7) ~/ 8 + 1;
      for (var round = 0; round < maxRounds; round++) {
        if (await _api.completeUpload(
          session: session,
          postId: prepared.postId,
        )) {
          return SquareUploadedContent(
            session: session,
            postId: prepared.postId,
            contentHash: prepared.contentHash,
            receiptId: prepared.receiptId,
          );
        }
      }
      throw const SquareApiException('上传校验尚未完成，请继续原发布');
    } finally {
      await prepared.deleteTemporaryMedia();
    }
  }

  Uint8List _canonicalJsonBytes(Map<String, Object?> value) {
    return Uint8List.fromList(utf8.encode(jsonEncode(value)));
  }
}

/// CitizenApp 发布前强校验；Cloudflare 仍在 prepare 和 complete 独立复核。 / Strong pre-validation before CitizenApp release; Cloudflare is still independently reviewing prepare and complete.
/// 本函数只读 Worker 返回的当前套餐与用量快照，绝不代替服务端原子预留。 / This function only reads the current plan and usage snapshot returned by the Worker; it never replaces the server's atomic reservation.
String? validateSquarePostContent({
  required SquarePostType postType,
  required String? title,
  required String text,
  required List<SquareLocalMediaDraft> mediaDrafts,
  required List<Map<String, Object?>>? contentSections,
  required SquareMembershipPlan plan,
  required SquareMembershipUsageState usageState,
  bool processed = true,
}) {
  final titleLength = (title ?? '').trim().runes.length;
  final textLength = text.trim().runes.length;
  final images = mediaDrafts
      .where((item) => item.mediaKind == SquareMediaKind.image)
      .toList(growable: false);
  final videos = mediaDrafts
      .where((item) => item.mediaKind == SquareMediaKind.video)
      .toList(growable: false);

  String? videoError() {
    for (final video in videos) {
      if (processed && video.byteSize > plan.video.videoMaxBytes) {
        return '单个视频体积超出当前会员档位上限';
      }
      final duration = video.videoSecs ?? 0;
      if (duration <= 0 || duration > plan.video.videoMaxSeconds) {
        return '单个视频时长超出当前会员档位上限';
      }
    }
    return null;
  }

  switch (postType) {
    case SquarePostType.document:
      if (titleLength != 0) return '公文不允许标题';
      if (textLength > plan.document.textMaxChars) {
        return '公文文字不能超过 ${plan.document.textMaxChars} 字';
      }
      if (videos.isNotEmpty) return '公文只允许图片';
      if (images.length > plan.document.maxImages) {
        return '公文图片不能超过 ${plan.document.maxImages} 张';
      }
      if (textLength == 0 && images.isEmpty) return '公文内容不能为空';
      break;
    case SquarePostType.video:
      if (titleLength != 0) return '视频不允许标题';
      if (textLength > plan.video.textMaxChars) {
        return '视频配文不能超过 ${plan.video.textMaxChars} 字';
      }
      if (mediaDrafts.length != 1 || videos.length != 1) {
        return '视频发布必须且只能包含 1 个视频';
      }
      final error = videoError();
      if (error != null) return error;
      break;
    case SquarePostType.article:
      if (titleLength < plan.article.titleMinChars ||
          titleLength > plan.article.titleMaxChars) {
        return '文章标题必须是 ${plan.article.titleMinChars}-${plan.article.titleMaxChars} 字';
      }
      if (textLength == 0) return '文章正文不能为空';
      if (textLength > plan.article.bodyMaxChars) {
        return '文章正文不能超过 ${plan.article.bodyMaxChars} 字';
      }
      if (mediaDrafts.isEmpty ||
          mediaDrafts.first.mediaKind != SquareMediaKind.image) {
        return '文章必须上传 1 张首图';
      }
      if (images.length > plan.article.maxImages) {
        return '文章图片总数不能超过 ${plan.article.maxImages} 张';
      }
      if (videos.length > plan.article.maxVideos) {
        return '当前会员每篇文章最多插入 ${plan.article.maxVideos} 个视频';
      }
      final error = videoError();
      if (error != null) return error;
      final sectionError = _validateArticleContentSections(
        contentSections,
        mediaDrafts,
      );
      if (sectionError != null) return sectionError;
      break;
  }

  return null;
}

String? _validateArticleContentSections(
  List<Map<String, Object?>>? sections,
  List<SquareLocalMediaDraft> media,
) {
  if (sections == null || sections.isEmpty) return '文章必须包含规范正文段落';
  final referenced = <int>{};
  for (final section in sections) {
    if (section.keys.any(
      (key) => !const {
        'text_delta',
        'gallery_media_indices',
        'video_media_index',
      }.contains(key),
    )) {
      return '文章段落包含未知字段';
    }
    final delta = section['text_delta'];
    final deltaError = validateArticleTextDelta(delta);
    if (deltaError != null) return deltaError;
    final galleryIndices = section['gallery_media_indices'];
    final videoIndex = section['video_media_index'];
    if (galleryIndices != null && videoIndex != null) {
      return '文章一个段落只能包含一种媒体';
    }
    if (galleryIndices != null) {
      final rawIndices = galleryIndices;
      if (rawIndices is! List || rawIndices.isEmpty || rawIndices.length > 9) {
        return '文章每个图集必须包含 1-9 张图片';
      }
      for (final rawIndex in rawIndices) {
        if (rawIndex is! int ||
            rawIndex <= 0 ||
            rawIndex >= media.length ||
            media[rawIndex].mediaKind != SquareMediaKind.image ||
            !referenced.add(rawIndex)) {
          return '文章图集与媒体顺序不一致';
        }
      }
    } else if (videoIndex != null) {
      final rawIndex = videoIndex;
      if (rawIndex is! int ||
          rawIndex <= 0 ||
          rawIndex >= media.length ||
          media[rawIndex].mediaKind != SquareMediaKind.video ||
          !referenced.add(rawIndex)) {
        return '文章视频块与媒体顺序不一致';
      }
    }
  }
  for (var index = 1; index < media.length; index++) {
    if (!referenced.contains(index)) return '文章存在未引用的正文媒体';
  }
  return null;
}

/// 客户端 Delta 白名单校验；拒绝未知属性、媒体嵌入和任意样式值。 / Delta client whitelist validation; rejects unknown attributes, media embedding and arbitrary style values.
String? validateArticleTextDelta(Object? raw) {
  if (raw is! List || raw.isEmpty) return '文章段落富文本不合法';
  final text = StringBuffer();
  for (final rawOperation in raw) {
    if (rawOperation is! Map) return '文章段落富文本操作不合法';
    if (rawOperation.keys.any(
      (key) => key != 'insert' && key != 'attributes',
    )) {
      return '文章段落富文本操作包含未知字段';
    }
    final insert = rawOperation['insert'];
    if (insert is! String || insert.isEmpty) return '文章只允许文字富文本';
    text.write(insert);
    final attributes = rawOperation['attributes'];
    if (attributes == null) continue;
    if (attributes is! Map) return '文章富文本属性不合法';
    for (final entry in attributes.entries) {
      final key = entry.key;
      final value = entry.value;
      final valid = switch (key) {
        'bold' || 'italic' || 'underline' || 'strike' => value == true,
        'font' => const {
          'heiti',
          'songti',
          'kaiti',
          'monospace',
          'jinglei',
        }.contains(value),
        'size' => const {
          'small',
          'body',
          'large',
          'subtitle',
          'title',
        }.contains(value),
        'color' => const {
          'default',
          'secondary',
          'primary',
          'info',
          'success',
          'warning',
          'danger',
        }.contains(value),
        'background' => const {
          'neutral_soft',
          'primary_soft',
          'info_soft',
          'success_soft',
          'warning_soft',
          'danger_soft',
        }.contains(value),
        'align' => insert == '\n' && const {'center', 'right'}.contains(value),
        'list' => insert == '\n' && const {'ordered', 'bullet'}.contains(value),
        _ => false,
      };
      if (!valid) return '文章富文本包含未开放的格式';
    }
  }
  if (!text.toString().endsWith('\n')) return '文章段落富文本必须规范结束';
  if (text.toString().trim().runes.length < 10) {
    return '文章每个段落不少于 10 个字';
  }
  return null;
}

// 展示媒体网格、轮播和视频，保留原读取与播放约束。 / Display media grids, playlists, and videos, preserving original read and playback constraints.

// 展示信息流图片和视频，并提供受控本地或远端媒体读取。 / Display information flow images and videos and provide controlled local or remote media reading.

/// 广场卡片媒体区（单块 / 2 个及以上取前两个）。 / Square card media area (single block / 2 or more to take the first two).
///
/// 公文照片只有一套动态流规则：单张固定 16:9；两张及以上只显示前两张， / There is only one dynamic flow rule for official photos: each photo is fixed at 16:9; for two or more photos, only the first two are displayed,
/// 每张都是 16:9 横向长方形，左右等宽、外侧圆角、中缝直角、2px 细缝； / Each sheet is a 16:9 horizontal rectangle, with the same width on the left and right, rounded corners on the outside, and a right angle of the middle seam, and a fine slit of 2px;
/// 超过两张时在第二张右下角显示 `+N`（N = 总数 - 2）。视频只允许单个， / When there are more than two images, the `+N` (N = total - 2) will be displayed in the bottom right corner of the second image. Videos are only allowed to be single,
/// 继续按自身横竖方向使用 16:9 或 3:4 封面，不受公文照片收口影响。 / Continue to use the 16:9 or 3:4 cover in your own horizontal or vertical direction without affecting the corner of official documents.
class SquareMediaGrid extends StatelessWidget {
  const SquareMediaGrid({
    super.key,
    required this.mediaItems,
    this.enableVideoPlayback = false,
  });

  final List<SquareMediaItem> mediaItems;
  final bool enableVideoPlayback;

  @override
  Widget build(BuildContext context) {
    if (mediaItems.isEmpty) {
      return const SizedBox.shrink();
    }

    const r = AppTheme.radiusMd;

    // 详情按顺序展示全部原图；列表仍只读缩略图并保留既定两图布局。 / Details are shown in order of all original images; the list still only reads the thumbnail and retains the fixed two-image layout.
    if (enableVideoPlayback && mediaItems.length > 1) {
      return SquareMediaCarousel(
        children: [
          for (final item in mediaItems)
            SquareMediaTile(
              item: item,

              radius: BorderRadius.circular(r),
              enableVideoPlayback: true,
            ),
        ],
      );
    }

    if (mediaItems.length == 1) {
      final item = mediaItems.first;
      final isPortraitVideo =
          item.mediaKind == SquareMediaKind.video && item.isPortrait;
      return AspectRatio(
        aspectRatio: isPortraitVideo ? 3 / 4 : 16 / 9,
        child: SquareMediaTile(
          item: item,

          radius: BorderRadius.circular(r),
          enableVideoPlayback: enableVideoPlayback,
        ),
      );
    }

    // 两个 16:9 横向长方形左右相接，整组比例为 32:9；2px 中缝由 Row 单独占用， / Two 16:9 horizontal rectangles are connected to each other, and the proportion of the whole group is 32:9; the 2px middle seam is occupied by Row alone,
    // 不参与任一照片的圆角，保证四个外角为圆角、相接处始终为直角。 / Do not round any of the corners of the photo, ensuring that all four outer corners are rounded and that all connecting points are always right angles.
    final hidden = mediaItems.length - 2;
    return AspectRatio(
      aspectRatio: 32 / 9,
      child: Row(
        children: [
          Expanded(
            child: SquareMediaTile(
              item: mediaItems[0],

              radius: const BorderRadius.only(
                topLeft: Radius.circular(r),
                bottomLeft: Radius.circular(r),
              ),
            ),
          ),
          // 视觉规范要求中缝固定为 2 逻辑像素，不跟随设备宽度缩放。 / The visual specification requires that the middle seam should be fixed to 2 logical pixels and not scale with the width of the device.
          const SizedBox(width: 2),
          Expanded(
            child: SquareMediaTile(
              item: mediaItems[1],

              radius: const BorderRadius.only(
                topRight: Radius.circular(r),
                bottomRight: Radius.circular(r),
              ),
              overlayCount: hidden > 0 ? hidden : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// 单个媒体块：图片/视频封面 + 视频播放键 + 右下角 `+N` 角标。 / Single media block: image/video cover + video playback button + `+N` icon in the bottom right corner.
/// 所有动态流媒体统一由 [SquareMediaGrid] 组合，本组件只负责单块裁切和角标。 / All dynamic streaming is unified by [SquareMediaGrid], and this component is only responsible for single-block cutting and labeling.
class SquareMediaTile extends StatelessWidget {
  const SquareMediaTile({
    super.key,
    required this.item,
    required this.radius,
    this.enableVideoPlayback = false,
    this.overlayCount,
  });

  final SquareMediaItem item;
  final BorderRadius radius;

  final bool enableVideoPlayback;

  /// 非空时在右下角显示 `+N`，表示还有 N 张未展开。 / In non-empty time, `+N` is displayed in the bottom right corner, indicating that there are N more unexpanded.
  final int? overlayCount;

  @override
  Widget build(BuildContext context) {
    final isVideo = item.mediaKind == SquareMediaKind.video;
    return ClipRRect(
      borderRadius: radius,
      child: isVideo && enableVideoPlayback
          ? SquareVideo(
              url: item.url,
              thumbnailUrl: item.previewUrl,
              item: item,
            )
          : _buildCover(context, isVideo),
    );
  }

  Widget _buildCover(BuildContext context, bool isVideo) => DecoratedBox(
    decoration: const BoxDecoration(color: AppTheme.surfaceElevated),
    child: Stack(
      fit: StackFit.expand,
      children: [
        SquareMediaImage(item: item, preview: !enableVideoPlayback),
        if (isVideo)
          Center(
            child: Icon(
              Icons.play_circle_fill_rounded,
              size: AppLayout.scaled(context, 42),
              color: Colors.white70,
            ),
          ),
        if (overlayCount != null)
          Positioned(
            right: AppLayout.scaled(context, 8),
            bottom: AppLayout.scaled(context, 8),
            child: _CountBadge(count: overlayCount!),
          ),
      ],
    ),
  );
}

/// 广场单版本HEVC播放器，本地来源只通过受保护的临时文件读取。 / Square single version HEVC player, local sources can only be read through protected temporary files.
///
/// Feed 只渲染封面；详情页点击后才检查设备解码能力并初始化。本地来源逐块校验后写入受保护文件， / Feed only renders the cover; device decoding capability and initialization are checked only after clicking the details page. After local source block verification, the protected file is written,
/// 远端来源逐个有界Range经过同一App预检；两者均不生成或切换不存在的多清晰度版本。 / The remote source is pre-checked by the same App one by one with a bounded Range; neither of them generates or switches to non-existent multi-definition versions.
class SquareVideo extends StatefulWidget {
  const SquareVideo({
    super.key,
    required this.url,
    this.thumbnailUrl,
    this.item,
  });

  final String url;
  final String? thumbnailUrl;
  final SquareMediaItem? item;

  @override
  State<SquareVideo> createState() => _SquareVideoState();
}

class _SquareVideoState extends State<SquareVideo> {
  VideoPlayerController? _controller;
  bool _remoteStarted = false;
  SquareLocalVideoSource? _localSource;
  Future<void>? _initializationInProgress;
  Future<bool>? _resetInProgress;
  int _initializationGeneration = 0;
  bool _initializing = false;
  bool _isBuffering = false;
  String? _failureMessage;

  @override
  void didUpdateWidget(covariant SquareVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.item?.cidNumber != widget.item?.cidNumber ||
        oldWidget.item?.postId != widget.item?.postId ||
        oldWidget.item?.mediaIndex != widget.item?.mediaIndex) {
      _reset();
    }
  }

  Future<bool> _reset() {
    _initializationGeneration++;
    _remoteStarted = false;
    _initializing = true;
    return _resetInProgress ??= _resetResources();
  }

  Future<bool> _resetResources() async {
    // 初始化自己持有资源；等它响应取消并清理后，再处理已就绪的播放器。 / Initialize the resources you own; wait for it to respond with cancel and clear, then process the ready players.
    await _initializationInProgress;
    final previous = _controller;
    final source = _localSource;
    previous?.removeListener(_handleControllerValueChanged);
    _controller = null;
    _isBuffering = false;
    _failureMessage = null;
    var released = false;
    try {
      await previous?.dispose();
      await source?.close();
      _localSource = null;
      released = true;
    } on Object {
      _controller = previous;
      _failureMessage = '本地视频资源清理失败';
    } finally {
      _resetInProgress = null;
      _initializing = false;
    }
    if (mounted) {
      setState(() {});
    }
    return released;
  }

  Future<void> _initializeAndPlay() {
    if (_initializing) {
      return Future<void>.value();
    }
    final operation = _runInitialization();
    _initializationInProgress = operation;
    return operation.whenComplete(() {
      if (identical(_initializationInProgress, operation)) {
        _initializationInProgress = null;
      }
    });
  }

  Future<void> _runInitialization() async {
    if (_initializing) {
      return;
    }
    final generation = ++_initializationGeneration;
    final uri = Uri.tryParse(widget.url);
    if (!mounted ||
        (widget.item?.isLocal != true &&
            (uri == null || uri.scheme != 'https'))) {
      return;
    }
    setState(() {
      _initializing = true;
      _failureMessage = null;
    });
    VideoPlayerController? controller;
    SquareLocalVideoSource? source;
    try {
      if (_localSource != null) {
        throw StateError('上次本地视频资源尚未清理');
      }
      final capability = await const MethodChannelSquareVideoBridge()
          .capabilities();
      if (!capability.canDecodeHevc) {
        throw const SquareApiException('当前设备不支持播放 HEVC 视频');
      }
      if (widget.item?.isLocal != true) {
        final size = widget.item?.byteSize;
        if (size == null ||
            size <= 0 ||
            size > SquareMediaPolicy.playbackBytes) {
          throw const SquareApiException('视频大小信息不可用');
        }
        if (mounted && generation == _initializationGeneration) {
          setState(() => _remoteStarted = true);
        }
        return;
      }
      if (widget.item?.isLocal == true) {
        source = await SquareLocalVideoSource.open(
          widget.item!,
          isCurrent: () => mounted && generation == _initializationGeneration,
        );
      }
      if (!mounted || generation != _initializationGeneration) {
        await source?.close();
        return;
      }
      // 原生文件播放器不经过任何HTTP服务；初始化期间资源由本次操作持有。 / The native file player does not go through any HTTP service; the resources are held by this operation during initialization.
      if (source == null) {
        throw const SquareApiException('本地视频来源不可用');
      }
      controller = VideoPlayerController.file(source.file);
      await controller.initialize();
      await controller.seekTo(Duration.zero);
      if (!mounted || generation != _initializationGeneration) {
        await controller.dispose();
        await source.close();
        return;
      }
      _controller = controller;
      _localSource = source;
      controller.addListener(_handleControllerValueChanged);
      _isBuffering = controller.value.isBuffering;
      await controller.play();
    } on Object catch (error) {
      var cleanupFailed = false;
      try {
        await controller?.dispose();
        await source?.close();
      } on Object {
        cleanupFailed = true;
        _controller = controller;
        if (source != null) {
          _localSource = source;
        }
        if (!mounted) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: StateError('本地视频资源清理失败'),
              library: '公民广场视频',
            ),
          );
        }
      }
      if (mounted && generation == _initializationGeneration) {
        if (!cleanupFailed) {
          _controller = null;
        }
        if (!cleanupFailed && identical(_localSource, source)) {
          _localSource = null;
        }
        _isBuffering = false;
        _failureMessage = cleanupFailed
            ? '本地视频资源清理失败'
            : error is SquareApiException
            ? error.message
            : widget.item?.isLocal == true
            ? '本地视频读取失败'
            : '加载失败，点击重试';
      }
    } finally {
      if (mounted && generation == _initializationGeneration) {
        setState(() => _initializing = false);
      }
    }
  }

  @override
  void dispose() {
    _initializationGeneration++;
    _controller?.removeListener(_handleControllerValueChanged);
    _releaseOnDispose();
    super.dispose();
  }

  // 必须先完成播放器释放，再删除其正在读取的文件。 / You must first release the player before deleting the files it is reading.
  Future<void> _releaseOnDispose() async {
    try {
      await _initializationInProgress;
      await _resetInProgress;
      final controller = _controller;
      final source = _localSource;
      await controller?.dispose();
      await source?.close();
    } on Object {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: StateError('本地视频资源清理失败'),
          library: '公民广场视频',
        ),
      );
    }
  }

  void _handleControllerValueChanged() {
    final controller = _controller;
    if (!mounted || controller == null) {
      return;
    }
    final value = controller.value;
    final nextFailure = value.hasError
        ? (widget.item?.isLocal == true ? '本地视频读取失败' : '加载失败，点击重试')
        : _failureMessage;
    if (_isBuffering == value.isBuffering && nextFailure == _failureMessage) {
      return;
    }
    setState(() {
      _isBuffering = value.isBuffering;
      _failureMessage = nextFailure;
    });
  }

  void _togglePlayback() {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    if (controller.value.isPlaying) {
      controller.pause();
    } else {
      controller.play();
    }
    setState(() {});
  }

  Future<void> _handleTap() async {
    if (_initializing) {
      return;
    }
    if (_failureMessage != null) {
      if (!await _reset()) {
        return;
      }
      await _initializeAndPlay();
      return;
    }
    if (_controller == null) {
      await _initializeAndPlay();
    } else {
      _togglePlayback();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_remoteStarted) {
      return _SquareRemoteVideo(url: widget.url, total: widget.item!.byteSize!);
    }
    final controller = _controller;
    final initialized = controller?.value.isInitialized == true;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _initializing ? null : _handleTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (initialized)
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: controller!.value.size.width,
                height: controller.value.size.height,
                child: VideoPlayer(controller),
              ),
            )
          else if (widget.item?.isLocal == true)
            SquareMediaImage(item: widget.item!, preview: true)
          else if (Uri.tryParse(widget.thumbnailUrl ?? '')?.scheme == 'https')
            SquareRemoteImage(url: widget.thumbnailUrl!)
          else
            const ColoredBox(color: AppTheme.surfaceElevated),
          if (initialized)
            Align(
              alignment: Alignment.bottomCenter,
              child: VideoProgressIndicator(
                controller!,
                allowScrubbing: true,
                padding: EdgeInsets.zero,
              ),
            ),
          Center(
            child: _initializing || _isBuffering
                ? const CircularProgressIndicator(color: Colors.white)
                : _failureMessage != null
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        _failureMessage!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  )
                : Icon(
                    controller?.value.isPlaying == true
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_fill_rounded,
                    color: Colors.white,
                    size: 48,
                  ),
          ),
        ],
      ),
    );
  }
}

/// 按CID、帖子、槽位查找数据库媒体，实际字节不来自URL。 / Find the database media by CID, post and slot, and the actual byte does not come from the URL.
Future<SquareStoredMedia?> _localMedia(
  SquareMediaItem item,
  String role,
) async {
  if (!item.isLocal) {
    throw ArgumentError('缺少本地媒体归属');
  }
  const store = SquareMediaStore();
  final refs = await store.referencesForContent(
    cidNumber: item.cidNumber!,
    contentKind: 'post',
    contentId: item.postId!,
  );
  final selected = refs
      .where((r) => r.mediaIndex == item.mediaIndex && r.mediaRole == role)
      .toList();
  if (selected.isEmpty) {
    return null;
  }
  if (selected.length != 1) {
    throw StateError('媒体槽位重复');
  }
  final media = await store.get(
    cidNumber: item.cidNumber!,
    bodyHash: selected.single.bodyHash,
  );
  if (media == null || !media.isComplete) {
    return null;
  }
  if (media.mediaKind !=
      (role == 'main' && item.mediaKind == SquareMediaKind.video
          ? 'video'
          : 'image')) {
    throw StateError('媒体类型不一致');
  }
  return media;
}

/// 图片统一展示适配。本地来源缺失或损坏时不隐式联网。 / Images are uniformly displayed with compatibility. It does not automatically connect to the network when the local source is missing or damaged.
class SquareMediaImage extends StatefulWidget {
  const SquareMediaImage({
    super.key,
    required this.item,
    this.preview = false,
    this.fit = BoxFit.cover,
  });
  final SquareMediaItem item;
  final bool preview;
  final BoxFit fit;

  @override
  State<SquareMediaImage> createState() => _SquareMediaImageState();
}

class _SquareMediaImageState extends State<SquareMediaImage> {
  Future<Uint8List?>? _bytes;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant SquareMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item || oldWidget.preview != widget.preview) {
      _reload();
    }
  }

  void _reload() {
    _bytes = widget.item.isLocal ? _read(widget.item, widget.preview) : null;
  }

  Future<Uint8List?> _read(SquareMediaItem item, bool preview) async {
    final role = item.mediaKind == SquareMediaKind.video
        ? 'cover'
        : preview
        ? 'thumbnail'
        : 'main';
    final media = await _localMedia(item, role);
    if (media == null) {
      return null;
    }
    final limit = role == 'main'
        ? SquareMediaPolicy.localImageBytes
        : 4 *
              1024 *
              1024; // 与显式同步的衍生图接收上限一致。 / It is consistent with the upper limit of explicitly synchronized derivative diagram reception.
    if (media.byteSize > limit) {
      throw StateError('图片大小无效');
    }
    final bytes = BytesBuilder(copy: false);
    for (
      var offset = 0;
      offset < media.byteSize;
      offset += SquareMediaStore.chunkSize
    ) {
      bytes.add(
        await const SquareMediaStore().readRange(
          cidNumber: media.cidNumber,
          bodyHash: media.bodyHash,
          offset: offset,
          length: math.min(SquareMediaStore.chunkSize, media.byteSize - offset),
        ),
      );
    }
    return bytes.takeBytes();
  }

  Widget _message(String text) => ColoredBox(
    color: AppTheme.surfaceElevated,
    child: Center(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: AppTheme.textTertiary, fontSize: 12),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    if (widget.item.isLocal) {
      return FutureBuilder<Uint8List?>(
        future: _bytes,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _message('本地媒体读取失败');
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const ColoredBox(color: AppTheme.surfaceElevated);
          }
          final bytes = snapshot.data;
          if (bytes == null) {
            return _message('本地尚未保存媒体');
          }
          return Image.memory(
            bytes,
            fit: widget.fit,
            errorBuilder: (_, _, _) => _message('本地媒体读取失败'),
          );
        },
      );
    }
    final derivative =
        widget.item.mediaKind == SquareMediaKind.video ||
        widget.preview && widget.item.previewUrl != null;
    final url = derivative ? widget.item.previewUrl : widget.item.url;
    if (url == null || Uri.tryParse(url)?.scheme != 'https') {
      return _message('媒体不可用');
    }
    return SquareRemoteImage(
      url: url,
      expectedBytes: derivative ? null : widget.item.byteSize,
      fit: widget.fit,
    );
  }
}

/// 保护媒体统一沿现有会话和图片缓存读取；没有会话时保持占位，不直连网络。 / Protect the media to read along the existing session and picture cache; when there is no session, keep the placeholder and do not directly connect to the network.
class SquareRemoteImage extends StatefulWidget {
  const SquareRemoteImage({
    super.key,
    required this.url,
    this.expectedBytes,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
  });
  final String url;
  final int? expectedBytes;
  final BoxFit fit;
  final double? width, height;
  @override
  State<SquareRemoteImage> createState() => _SquareRemoteImageState();
}

class _SquareRemoteImageState extends State<SquareRemoteImage> {
  SquareContentClient? _client;
  bool _ownsClient = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_client == null) {
      _client = context.read<SquareContentClient?>();
      _ownsClient = _client == null;
      _client ??= SquareContentClient();
    }
  }

  @override
  void dispose() {
    if (_ownsClient) _client?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = MembershipAccess.currentSession;
    if (session == null) return const ColoredBox(color: Colors.transparent);
    return Image(
      image: SignedCitizenMediaImage(
        session,
        widget.url,
        'post',
        null,
        open: () => _client!.openPostMedia(
          widget.url,
          session: session,
          expectedBytes: widget.expectedBytes,
        ),
        limit: SquareMediaPolicy.localImageBytes,
      ),
      fit: widget.fit,
      width: widget.width,
      height: widget.height,
      errorBuilder: (_, _, _) => const ColoredBox(color: Colors.transparent),
    );
  }
}

/// 本地视频逐块校验后写入原生预先保护的临时文件，不开启网络监听。 / After verifying the local video block by block, it writes to the native pre-protected temporary file, without enabling network listening.
class SquareLocalVideoSource {
  SquareLocalVideoSource._(this.file, this._bridge);
  final File file;
  final MethodChannelSquareVideoBridge _bridge;
  bool _closed = false;
  Future<void>? _closing;
  static final _failedCleanup = <SquareLocalVideoSource>{};

  static Future<SquareLocalVideoSource> open(
    SquareMediaItem item, {
    bool Function()? isCurrent,
  }) async {
    if (item.mediaKind != SquareMediaKind.video) {
      throw ArgumentError('不是视频');
    }
    for (final pending in _failedCleanup.toList()) {
      await pending.close();
    }
    final media = await _localMedia(item, 'main');
    if (media == null) {
      throw StateError('本地尚未保存视频');
    }
    void checkCurrent() {
      if (isCurrent?.call() == false) {
        throw StateError('本地视频播放已取消');
      }
    }

    checkCurrent();
    const bridge = MethodChannelSquareVideoBridge();
    final file = await bridge.preparePlaybackFile(media.byteSize);
    final source = SquareLocalVideoSource._(file, bridge);
    RandomAccessFile? output;
    try {
      checkCurrent();
      output = await file.open(mode: FileMode.writeOnly);
      for (var offset = 0; offset < media.byteSize;) {
        checkCurrent();
        final length = math.min(
          SquareMediaStore.chunkSize,
          media.byteSize - offset,
        );
        final bytes = await const SquareMediaStore().readRange(
          cidNumber: media.cidNumber,
          bodyHash: media.bodyHash,
          offset: offset,
          length: length,
        );
        try {
          checkCurrent();
          if (bytes.length != length) {
            throw StateError('本地视频长度不一致');
          }
          await output.writeFrom(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
        offset += length;
      }
      await output.flush();
      await output.close();
      output = null;
      checkCurrent();
      await bridge.verifyPlaybackFile(file, media.byteSize);
      checkCurrent();
      return source;
    } on Object {
      try {
        await output?.close();
      } finally {
        await source.close();
      }
      rethrow;
    }
  }

  Future<void> close() {
    if (_closed) {
      return Future<void>.value();
    }
    return _closing ??= _delete();
  }

  Future<void> _delete() async {
    try {
      await _bridge.deletePlaybackFile(file);
      _closed = true;
      _failedCleanup.remove(this);
    } on Object {
      _failedCleanup.add(this);
      rethrow;
    } finally {
      _closing = null;
    }
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppLayout.scaled(context, 8),
        vertical: AppLayout.scaled(context, 2),
      ),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(0x80),
        borderRadius: BorderRadius.circular(AppLayout.scaledValue(20)),
      ),
      child: Text(
        '+$count',
        style: TextStyle(
          color: Colors.white,
          fontSize: AppLayout.scaled(context, 12),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 原生播放器只提交有界读取意图；凭据、HTTPS、预检和回执始终由同一App网络层拥有。 / The native player only submits the intent to read within bounds; credentials, HTTPS, pre-inspection and receipts are always owned by the same App network layer.
class _SquareRemoteVideo extends StatefulWidget {
  const _SquareRemoteVideo({required this.url, required this.total});
  final String url;
  final int total;
  @override
  State<_SquareRemoteVideo> createState() => _SquareRemoteVideoState();
}

class _SquareRemoteVideoState extends State<_SquareRemoteVideo>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('citizenapp/square_media');
  static int _next = 0;
  static final _players = <int, _SquareRemoteVideoState>{};
  late final int _id;
  final _api = SquareContentClient();
  SquareSession? _session;
  String? _error;
  bool _ready = false;
  bool _active = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _id = ++_next;
    _players[_id] = this;
    channel.setMethodCallHandler((call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final player = _players[args['player_id']];
      if (player == null || !player.mounted) {
        throw PlatformException(code: 'playback_cancelled');
      }
      if (call.method == 'read_range') {
        return player._read(args);
      }
      if (call.method == 'playback_failed') {
        player.setState(() => player._error = '视频读取失败，请重试');
        unawaited(
          channel
              .invokeMethod<void>('dispose_playback', {'player_id': player._id})
              .catchError((Object _) {}),
        );
        return null;
      }
      throw MissingPluginException();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_ready) {
      unawaited(_prepare());
    }
  }

  Future<void> _prepare() async {
    _ready = true;
    try {
      final session = await context
          .read<SquareSessionProvider>()
          .ensureSession();
      if (session == null || !mounted) {
        throw StateError('会话不可用');
      }
      await session.validateCurrent();
      if (mounted) {
        setState(() => _session = session);
      }
    } on Object {
      if (mounted) {
        setState(() => _error = '视频会话不可用');
      }
    }
  }

  Future<Map<String, Object>> _read(Map<String, dynamic> args) async {
    final session = _session, offset = args['offset'], length = args['length'];
    if (session == null ||
        offset is! int ||
        length is! int ||
        offset < 0 ||
        length < 1 ||
        length > 512 * 1024 ||
        offset + length > widget.total) {
      throw PlatformException(code: 'invalid_media_range');
    }
    await session.validateCurrent();
    if (!mounted || !_active || !identical(_players[_id], this)) {
      throw PlatformException(code: 'playback_cancelled');
    }
    final response = await _api.openPostMedia(
      widget.url,
      session: session,
      range: 'bytes=$offset-${offset + length - 1}',
      expectedBytes: length,
    );
    if (response.headers['content-range'] !=
            'bytes $offset-${offset + length - 1}/${widget.total}' ||
        response.contentLength != length) {
      await response.stream.listen(null).cancel();
      throw PlatformException(code: 'invalid_media_range');
    }
    final out = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      await session.validateCurrent();
      if (!mounted || out.length + chunk.length > length) {
        throw PlatformException(code: 'playback_cancelled');
      }
      out.add(chunk);
    }
    await session.validateCurrent();
    if (!mounted || out.length != length) {
      throw PlatformException(code: 'invalid_media_range');
    }
    return {
      'bytes': out.takeBytes(),
      'offset': offset,
      'total': widget.total,
      'content_type': 'video/mp4',
    };
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) {
      unawaited(
        channel
            .invokeMethod<void>('pause_playback', {'player_id': _id})
            .catchError((Object _) {}),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _players.remove(_id);
    _api.close();
    unawaited(
      channel
          .invokeMethod<void>('dispose_playback', {'player_id': _id})
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(child: Text(_error!));
    }
    if (_session == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final params = <String, Object>{
      'player_id': _id,
      'byte_size': widget.total,
    };
    if (Platform.isAndroid) {
      return AndroidView(
        viewType: 'citizenapp/square_video',
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
      );
    }
    if (Platform.isIOS) {
      return UiKitView(
        viewType: 'citizenapp/square_video',
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
      );
    }
    return Center(child: Text(Language.of(context).uiTheCurrentPlatformDoes));
  }
}

// 统一媒体横向分页、当前位置和图集圆点指示。 / Uniform media horizontal pagination, current position and cluster dot indicators.

/// 广场文章编辑与公开阅读共用的媒体轮播。 / Media rotation shared by square article editing and public reading.
///
/// 调用方负责提供本地或网络媒体画面；本组件唯一负责横向分页、当前页状态和底部圆点， / The caller is responsible for providing local or network media images; this component is solely responsible for horizontal pagination, current page state and bottom dots,
/// 保证编辑预览与发布后的图集关系使用同一套交互。 / Ensure that the editing preview and the published atlas relationship use the same set of interactions.
class SquareMediaCarousel extends StatefulWidget {
  const SquareMediaCarousel({
    super.key,
    required this.children,
    this.aspectRatio = 16 / 9,
  });

  final List<Widget> children;
  final double aspectRatio;

  @override
  State<SquareMediaCarousel> createState() => _SquareMediaCarouselState();
}

class _SquareMediaCarouselState extends State<SquareMediaCarousel> {
  late final PageController _controller;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    _controller = PageController();
  }

  @override
  void didUpdateWidget(covariant SquareMediaCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.children.isEmpty) {
      _currentIndex = 0;
      return;
    }
    if (_currentIndex < widget.children.length) return;
    _currentIndex = widget.children.length - 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controller.hasClients) {
        _controller.jumpToPage(_currentIndex);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.children.isEmpty) return const SizedBox.shrink();
    return Semantics(
      label: '第 ${_currentIndex + 1} 张，共 ${widget.children.length} 张',
      child: AspectRatio(
        aspectRatio: widget.aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PageView.builder(
              key: const ValueKey('square-media-carousel-pages'),
              controller: _controller,
              itemCount: widget.children.length,
              onPageChanged: (index) => setState(() => _currentIndex = index),
              itemBuilder: (_, index) => widget.children[index],
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: AppLayout.scaled(context, 8),
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var index = 0; index < widget.children.length; index++)
                      AnimatedContainer(
                        key: ValueKey('square-media-carousel-dot-$index'),
                        duration: const Duration(milliseconds: 160),
                        width: AppLayout.scaled(context, 6),
                        height: AppLayout.scaled(context, 6),
                        margin: EdgeInsets.symmetric(
                          horizontal: AppLayout.scaled(context, 3),
                        ),
                        decoration: BoxDecoration(
                          color: index == _currentIndex
                              ? Colors.white
                              : Colors.white.withAlpha(0x77),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.black.withAlpha(0x44),
                            width: AppLayout.scaled(context, 0.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
