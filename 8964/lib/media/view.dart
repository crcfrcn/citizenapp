// 展示媒体网格、轮播和视频，保留原读取与播放约束。 / Display media grids, playlists, and videos, preserving original read and playback constraints.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:citizen_square/media/processor.dart';
import 'package:citizen_square/media/store.dart';
import 'package:citizen_square/post/models.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/api.dart'
    show SquareApiClient, SquareApiException, SquareSession;
import 'package:citizen_user/identity/session.dart' show SquareSessionProvider;
import 'package:citizen_user/profile/data.dart' show CitizenRemoteImage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:language/language.dart';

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
            CitizenRemoteImage(url: widget.thumbnailUrl!)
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
    return CitizenRemoteImage(
      url: url,
      expectedBytes: derivative ? null : widget.item.byteSize,
      fit: widget.fit,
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
  final _api = SquareApiClient();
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
    return Center(
      child: Text(Language.of(context).uiTheCurrentPlatformDoes),
    );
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
