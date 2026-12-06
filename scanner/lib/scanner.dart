// 承载SDK扫码预览，统一设备错误并转发采集生命周期。 / Carry SDK scanning preview, unify device errors and forward the collection of lifecycle.

import 'dart:async';

import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:language/language.dart';

/// 扫码结果提示保留原因与处理方式，统一使用正文样式。
Widget scanResultMessage(String reason, String detail) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [Text(reason), const SizedBox(height: 8), Text(detail)],
);

/// 扫码页共用的相册和手电筒工具卡片。
class ScanTools extends StatelessWidget {
  const ScanTools({
    super.key,
    required this.onGallery,
    required this.onTorch,
    required this.torchOn,
  });

  final VoidCallback onGallery;
  final VoidCallback onTorch;
  final bool torchOn;

  static const _surface = Color(0xff1c2333);
  static const _border = Color(0xff30363d);
  static const _active = Color(0xfff0b429);

  Widget _button(
    IconData icon,
    String label,
    VoidCallback onPressed, {
    bool active = false,
  }) => Expanded(
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: active ? _active : Colors.white,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 26, color: active ? _active : Colors.white),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color: active ? _active : Colors.white70,
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            AppLayout.scaled(context, 48),
            0,
            AppLayout.scaled(context, 48),
            12,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _surface.withAlpha(220),
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
                border: Border.all(color: _border),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    _button(
                      Icons.photo_library_outlined,
                      language.gallery,
                      onGallery,
                    ),
                    const SizedBox(
                      width: 1,
                      height: 32,
                      child: ColoredBox(color: _border),
                    ),
                    _button(
                      torchOn
                          ? Icons.flashlight_on_rounded
                          : Icons.flashlight_off_outlined,
                      torchOn
                          ? MaterialLocalizations.of(context).closeButtonLabel
                          : language.flashlight,
                      onTorch,
                      active: torchOn,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 公民App原扫码页面的显示组件与错误文案；设备资源与协议实现只属于SDK。 / The display components and error copy of the original scanning page of CitizenApp; device resources and protocol implementation only belong to SDK.

// 承载SDK相机纹理，转发前后台并等待真实采集关闭。 / Carry the SDK camera texture, forward the front and back and wait for the real collection to close.

/// 原扫码页面的预览承载；相机、识别和权限完全由SDK资源提供。 / The preview of the original scanning page; the camera, identification and permissions are all provided by SDK resources.
/// 这里只绘制Texture、转发前后台和页面资源关闭，不实现摄像或二维码解析。 / Here, only the texture is drawn, and the background and page resources are closed before forwarding, and the camera or QR code parsing is not realized.
class ScannerView extends StatefulWidget {
  const ScannerView({
    super.key,
    required this.qr,
    required this.purpose,
    required this.onResult,
    this.onFailure,
    this.onCapture,
  });
  final CitizenSdk qr;
  final CitizenQrScanPurpose purpose;
  final ValueChanged<CitizenQrScanResult> onResult;
  final ValueChanged<ScannerFailure>? onFailure;
  final ValueChanged<CitizenQrCapture?>? onCapture;
  @override
  State<ScannerView> createState() => _ScannerViewState();
}

class _ScannerViewState extends State<ScannerView> with WidgetsBindingObserver {
  CitizenQrCapture? _capture;
  int _progress = 0;
  Future<void>? _opening;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  int _generation = 0;
  int _lifecycle = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleOpen();
  }

  @override
  void didUpdateWidget(covariant ScannerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.qr, widget.qr) ||
        oldWidget.purpose != widget.purpose) {
      _scheduleOpen();
    }
  }

  void _scheduleOpen() {
    ++_lifecycle;
    final generation = ++_generation;
    final previous = _opening;
    final qr = widget.qr;
    final purpose = widget.purpose;
    _opening = () async {
      if (previous != null) await previous;
      await _release();
      if (!mounted || generation != _generation) return;
      try {
        final capture = await qr.openQrCapture(purpose);
        if (!mounted || generation != _generation) {
          await capture.close();
          return;
        }
        _capture = capture;
        _progress = 0;
        _subscriptions.add(
          capture.results.listen((result) {
            if (mounted && generation == _generation) {
              widget.onResult(result);
            }
          }, onError: (Object error) => _failure(error, generation)),
        );
        _subscriptions.add(
          capture.errors.listen(
            (error) => _failure(error, generation),
            onError: (Object error) => _failure(error, generation),
          ),
        );
        _subscriptions.add(
          capture.previewChanges.listen((_) {
            if (mounted && generation == _generation) setState(() {});
          }, onError: (Object error) => _failure(error, generation)),
        );
        _subscriptions.add(
          capture.progressChanges.listen((value) {
            if (mounted && generation == _generation) {
              setState(() => _progress = value);
            }
          }),
        );
        widget.onCapture?.call(capture);
        if (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          await _updateLifecycle(
            capture,
            WidgetsBinding.instance.lifecycleState!,
            generation,
          );
        }
        if (mounted && generation == _generation) setState(() {});
      } catch (error) {
        _failure(error, generation);
      }
    }().catchError((Object error) => _failure(error, generation));
  }

  void _failure(Object error, int generation) {
    if (mounted && generation == _generation) {
      widget.onFailure?.call(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
      );
    }
  }

  Future<void> _release() async {
    if (mounted) widget.onCapture?.call(null);
    final subscriptions = List<StreamSubscription<dynamic>>.of(_subscriptions);
    _subscriptions.clear();
    final capture = _capture;
    // 同轮撤销监听与关闭真实采集均立即发起，并等待两者排空；不让流取消延后设备关闭。 / Immediately start both listener cancellation and actual capture shutdown in the same round, and await both to drain; stream cancellation must not delay device closure.
    await Future.wait<void>([
      for (final subscription in subscriptions) subscription.cancel(),
      if (capture != null) capture.close(),
    ]);
    if (capture != null) {
      // close成功前不丢弃资源所有权；失败仍由SDK会话持有并报告。 / Retain resource ownership until close succeeds; on failure, the SDK session still owns the resource and reports the error.
      if (identical(capture, _capture)) {
        _capture = null;
        if (mounted) setState(() {});
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final capture = _capture;
    if (capture == null) {
      ++_lifecycle;
      return;
    }
    unawaited(_updateLifecycle(capture, state, _generation));
  }

  Future<void> _updateLifecycle(
    CitizenQrCapture capture,
    AppLifecycleState state,
    int generation,
  ) async {
    final operation = ++_lifecycle;
    try {
      await (state == AppLifecycleState.resumed
          ? capture.resume()
          : capture.pause());
    } on Object catch (error) {
      // 同一资源的旧暂停/恢复失败，也不能污染后续已发起的生命周期操作。 / The failure of the old suspension/recovery of the same resource cannot pollute the subsequent lifecycle operation that has been launched.
      if (operation == _lifecycle && identical(capture, _capture)) {
        _failure(error, generation);
      }
    }
  }

  @override
  void dispose() {
    ++_generation;
    ++_lifecycle;
    WidgetsBinding.instance.removeObserver(this);
    // Flutter dispose不能await；SDK仍拥有真实排空，绝不在此伪造资源已关闭。 / Flutter dispose cannot wait; SDK still has real emptying, and never fake resources are closed here.
    final opening = _opening;
    unawaited(() async {
      try {
        if (opening != null) await opening;
        await _release();
      } catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'citizenapp QR preview',
            context: ErrorDescription('关闭SDK摄像资源'),
          ),
        );
      }
    }());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final capture = _capture;
    if (capture == null) return const SizedBox.expand();
    final preview = capture.preview;
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRect(
                child: SizedBox.expand(
                  child: FittedBox(
                    fit: BoxFit.cover,
                    child: RotatedBox(
                      quarterTurns: preview.rotationDegrees ~/ 90,
                      child: SizedBox(
                        width: preview.width.toDouble(),
                        height: preview.height.toDouble(),
                        child: Texture(textureId: capture.textureId),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // 识别进度独立放在摄像画面外的底部，不遮挡二维码。 / The identification progress is placed independently at the bottom outside the camera screen without covering the QR code.
        ColoredBox(
          color: const Color(0xff000000),
          child: SizedBox(
            height: 32,
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _progress > 0 && _progress < 100
                      ? Language.of(
                          context,
                        ).receivingQrCode((_progress).toString())
                      : '',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppTheme.textTertiary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// 将SDK采集失败投影为App扫码设备和生命周期错误。 / Project the SDK acquisition failure as an App scanning device and lifecycle error.

/// CitizenApp 扫码设备层错误分类。 / CitizenApp scan device layer error classification.
///
/// 这里只描述设备和生命周期失败；“二维码码型不符合当前业务”属于产品页面职责。 / Only the failure of the device and lifecycle is described here; "the QR code type does not meet the current business" is the responsibility of the product page.
enum ScannerFailureKind {
  permissionDenied,
  cameraUnavailable,
  noQrCode,
  disposed,
  operationFailed,
}

/// 统一扫码设备错误。 / Unified scanning device error.
class ScannerFailure implements Exception {
  const ScannerFailure({required this.kind, required this.message, this.cause});

  final ScannerFailureKind kind;
  final String message;
  final Object? cause;

  factory ScannerFailure.fromDeviceError(
    Object error, {
    required String operation,
  }) {
    // 只投影SDK稳定错误类别供原页面显示，不猜测平台错误字符串。 / Only project the SDK stable error category for the original page display, and do not guess the platform error string.
    final kind = error is CitizenSdkException
        ? switch (error.code) {
            CitizenSdkErrorCode.permissionDenied =>
              ScannerFailureKind.permissionDenied,
            CitizenSdkErrorCode.unavailable ||
            CitizenSdkErrorCode.unsupported =>
              ScannerFailureKind.cameraUnavailable,
            CitizenSdkErrorCode.notFound ||
            CitizenSdkErrorCode.decode => ScannerFailureKind.noQrCode,
            CitizenSdkErrorCode.invalidHandle ||
            CitizenSdkErrorCode.cancelled => ScannerFailureKind.disposed,
            _ => ScannerFailureKind.operationFailed,
          }
        : ScannerFailureKind.operationFailed;
    return ScannerFailure(kind: kind, message: '$operation失败', cause: error);
  }

  @override
  String toString() => 'ScannerFailure($kind): $message';
}
