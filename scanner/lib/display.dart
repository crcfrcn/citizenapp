// 展示SDK二维码、账户收款码外壳及签名响应结果。 / Display the SDK QR code, account collection code shell and signature response results.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:saver_gallery/saver_gallery.dart';
import 'package:language/language.dart';

// 绘制SDK二维码图像及用户、账户和收款码共用展示外壳。 / Draw the SDK QR code image and the shared display shell of user, account and collection code.

/// 展示型二维码的共用外壳：标题、顶部大字、完整二维码、CC58 地址和底部说明。 / The common shell of the display QR code: title, large characters at the top, complete QR code, CC58 address and bottom description.
///
/// 三种展示型码(用户码 / 账户码 / 收款码)共用同一套外观,只有载荷与文案不同。 / Three display codes (user code/account code/collection code) share the same set of appearance, only the load is different from the copy.
/// 本组件不构造任何载荷,由调用方传入已序列化好的 [qrData],避免在展示层混入 / This component does not construct any load, and the serialized [qrData] is passed by the caller to avoid mixing in the display layer.
/// 「该出哪种码」的运行时判断。 / Runtime judgment of "which code should be released".
class QrDisplayScaffold extends StatefulWidget {
  const QrDisplayScaffold({
    super.key,
    required this.headline,
    required this.qrData,
    required this.accountAddress,
    required this.footerText,
    this.title = '二维码',
  });

  /// AppBar 标题。 / AppBar title.
  final String title;

  /// 顶部大字。用户码为公开昵称,账户码为本机账户标签(只在本机显示,不进载荷)。 / The big character at the top. The user code is a public nickname, and the account code is the local account label (only displayed on the local machine, not loaded).
  final String headline;

  /// 已序列化的 QR_V1 载荷。 / The serialized QR_V1 load.
  final String qrData;

  /// 展示态 CC58 地址(可复制);account_id 才是授权真源。 / Display state CC58 address (can be copied); account_id is the authorized real source.
  final String accountAddress;

  /// 底部说明,必须如实覆盖该码的全部合法扫码场景。 / The bottom description must truthfully overwrite all the legal scanning scenarios of the code.
  final String footerText;

  @override
  State<QrDisplayScaffold> createState() => _QrDisplayScaffoldState();
}

class _QrDisplayScaffoldState extends State<QrDisplayScaffold> {
  final GlobalKey _qrKey = GlobalKey();
  bool _saving = false;

  void _copyAddress() {
    Clipboard.setData(ClipboardData(text: widget.accountAddress));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Language.of(context).uiCcAddressCopied)),
    );
  }

  Future<void> _saveQr() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final boundary =
          _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null || !mounted) return;
      final result = await SaverGallery.saveImage(
        byteData.buffer.asUint8List(),
        fileName: 'my_qr_${DateTime.now().millisecondsSinceEpoch}.png',
        albumPath: 'CitizenApp',
        skipIfExists: false,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.isSuccess
                ? Language.of(context).savedToPhotoLibrary
                : Language.of(context).couldNotSave,
          ),
        ),
      );
    } on Exception catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Language.of(context).uiSaveFailed995((e).toString())),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: Language.of(context).uiSaveQrCode,
            onPressed: _saving ? null : _saveQr,
            icon: _saving
                ? SizedBox(
                    width: AppLayout.scaled(context, 18),
                    height: AppLayout.scaled(context, 18),
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          const Spacer(),
          Text(
            widget.headline,
            style: TextStyle(
              fontSize: AppLayout.scaled(context, 20),
              fontWeight: FontWeight.w700,
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 24)),
          RepaintBoundary(
            key: _qrKey,
            child: Container(
              color: Colors.white,
              padding: EdgeInsets.all(AppLayout.scaled(context, 12)),
              child: AppQrImage(
                data: widget.qrData,
                size: AppLayout.scaled(context, 240),
              ),
            ),
          ),
          SizedBox(height: AppLayout.scaled(context, 16)),
          // 地址居中显示，复制图标浮右不抢中心。 / The address is displayed in the center, and the copy icon floats to the right without grabbing the center.
          Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: AppLayout.scaled(context, 48),
                ),
                child: GestureDetector(
                  onTap: _copyAddress,
                  child: Text(
                    widget.accountAddress,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppLayout.scaled(context, 13),
                      color: AppTheme.textTertiary,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
              Positioned(
                right: AppLayout.scaled(context, 16),
                child: IconButton(
                  icon: Icon(Icons.copy, size: AppLayout.scaled(context, 16)),
                  color: AppTheme.textTertiary,
                  tooltip: Language.of(context).uiCopyAddress,
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(
                    minWidth: AppLayout.scaled(context, 24),
                    minHeight: AppLayout.scaled(context, 24),
                  ),
                  onPressed: _copyAddress,
                ),
              ),
            ],
          ),
          const Spacer(),
          Padding(
            padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 32)),
            child: Text(
              widget.footerText,
              style: TextStyle(
                color: AppTheme.textTertiary,
                fontSize: AppLayout.scaled(context, 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 二维码编码、静区及连续播放由SDK配置；显示色使用App唯一主题，不修改共享协议。 / The SDK owns QR encoding, quiet zones and playback; presentation uses the App theme without changing the shared protocol.
class AppQrImage extends StatefulWidget {
  const AppQrImage({
    super.key,
    required this.data,
    required this.size,
    this.errorStateBuilder,
    this.qr,
    this.signing = false,
  });
  final bool signing;
  final String data;
  final double size;
  final Widget Function(BuildContext, Object?)? errorStateBuilder;
  final CitizenSdk? qr;
  @override
  State<AppQrImage> createState() => _AppQrImageState();
}

class _AppQrImageState extends State<AppQrImage> {
  ui.Image? _image;
  Object? _error;
  CitizenSdk? _qr;
  CitizenQrTransport? _transport;
  CitizenQrProfile? _profile;
  Timer? _timer;
  final List<String> _history = [];
  int _index = 0, _generation = 0;
  bool _animated = false,
      _paused = false,
      _rendering = false,
      _reduceMotion = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced != _reduceMotion) {
      _reduceMotion = reduced;
      _paused = reduced;
    }
    final qr = widget.qr ?? context.read<CitizenSdk>();
    if (!identical(qr, _qr)) {
      _qr = qr;
      unawaited(_load(qr));
    }
  }

  @override
  void didUpdateWidget(covariant AppQrImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.signing != widget.signing ||
        !identical(oldWidget.qr, widget.qr)) {
      _qr = widget.qr ?? context.read<CitizenSdk>();
      unawaited(_load(_qr!));
    }
  }

  Future<void> _load(CitizenSdk qr) async {
    final generation = ++_generation;
    _timer?.cancel();
    _transport?.close();
    _history.clear();
    _image?.dispose();
    _image = null;
    _index = 0;
    _paused = _reduceMotion;
    _error = null;
    _rendering = false;
    try {
      _profile = qr.qrProfile;
      late final String first;
      if (widget.signing) {
        final transport = await qr.qrEncoder(widget.data);
        if (!mounted || generation != _generation) {
          await transport.close();
          return;
        }
        _transport = transport;
        final frame = await _transport!.next();
        first = frame.text;
        _animated = frame.animated;
      } else {
        first = widget.data;
        _animated = false;
      }
      _history.add(first);
      await _render(first, generation);
      if (!mounted || generation != _generation) return;
      if (_animated) {
        _timer = Timer.periodic(Duration(milliseconds: _profile!.intervalMs), (
          _,
        ) {
          if (!_paused && !_rendering) unawaited(_next());
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) setState(() => _error = error);
    }
  }

  Future<void> _next() async {
    if (_rendering) return;
    try {
      if (_index + 1 < _history.length) {
        _index++;
      } else {
        _history.add((await _transport!.next()).text);
        if (_history.length > 64) _history.removeAt(0);
        _index = _history.length - 1;
      }
      await _render(_history[_index], _generation);
    } catch (error) {
      _timer?.cancel();
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _render(String data, int generation) async {
    _rendering = true;
    try {
      final pixels = await _qr!.encodeQr(data, scale: 1);
      if (!mounted || generation != _generation) return;
      if (pixels.width <= 8 ||
          pixels.width != pixels.height ||
          pixels.luminance.length != pixels.width * pixels.height) {
        throw const CitizenSdkException(
          code: CitizenSdkErrorCode.integrity,
          message: '二维码图像尺寸无效',
        );
      }
      final color = AppTheme.primary,
          rgba = Uint8List(pixels.width * pixels.height * 4);
      for (var i = 0; i < pixels.luminance.length; i++) {
        final dark = pixels.luminance[i] < 128;
        rgba[i * 4] = dark ? ((color.toARGB32() >> 16) & 255) : 255;
        rgba[i * 4 + 1] = dark ? ((color.toARGB32() >> 8) & 255) : 255;
        rgba[i * 4 + 2] = dark ? (color.toARGB32() & 255) : 255;
        rgba[i * 4 + 3] = 255;
      }
      final decoded = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        rgba,
        pixels.width,
        pixels.height,
        ui.PixelFormat.rgba8888,
        decoded.complete,
      );
      final image = await decoded.future;
      if (!mounted || generation != _generation) {
        image.dispose();
        return;
      }
      final previous = _image;
      setState(() {
        _image = image;
        _error = null;
      });
      previous?.dispose();
    } finally {
      if (generation == _generation) _rendering = false;
    }
  }

  @override
  void dispose() {
    ++_generation;
    _timer?.cancel();
    _transport?.close();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return widget.errorStateBuilder?.call(context, _error) ??
          Text(Language.of(context).qrRenderFailed);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final desired = _animated && widget.size < 320 ? 320.0 : widget.size;
        final available =
            constraints.maxWidth.isFinite && constraints.maxWidth < desired
            ? constraints.maxWidth
            : desired;
        final ratio = MediaQuery.devicePixelRatioOf(context),
            modules = _image?.width ?? 1;
        final size = _image == null
            ? available
            : (available * ratio / modules).floorToDouble() * modules / ratio;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: available,
              height: available,
              child: ColoredBox(
                color: Colors.white,
                child: Center(
                  child: SizedBox(
                    width: size,
                    height: size,
                    child: _image == null
                        ? const SizedBox.expand()
                        : CustomPaint(painter: _SdkQrPixels(_image!)),
                  ),
                ),
              ),
            ),
            if (_animated) ...[
              Text(Language.of(context).uiPleaseContinueToScan),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _index == 0 || _rendering
                        ? null
                        : () {
                            _paused = true;
                            _index--;
                            unawaited(_render(_history[_index], _generation));
                          },
                    child: Text(Language.of(context).uiPreviousFrame),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _paused = !_paused),
                    child: Text(
                      _paused
                          ? MaterialLocalizations.of(
                              context,
                            ).continueButtonLabel
                          : Language.of(context).pause,
                    ),
                  ),
                  TextButton(
                    onPressed: _rendering
                        ? null
                        : () {
                            _paused = true;
                            unawaited(_next());
                          },
                    child: Text(Language.of(context).uiNextFrame),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _SdkQrPixels extends CustomPainter {
  const _SdkQrPixels(this.image);
  final ui.Image image;
  @override
  void paint(Canvas canvas, Size size) {
    // 保留SDK完整四模块静区，不裁掉边缘；按物理像素整数倍呈现。 / Keep the complete four-module static area of the SDK without cutting the edge; present it by integer multiples of physical pixels.
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.none,
    );
  }

  @override
  bool shouldRepaint(covariant _SdkQrPixels oldDelegate) =>
      oldDelegate.image != image;
}

// 展示账户动作的统一签名响应二维码供发起方扫回。 / Display the unified signature response QR code of the account action for the initiator to scan back.

/// 广场账户动作签名响应页：展示 QR_V1 signResponse 二维码，供发起方（官网）扫回完成。 / Square account action signature response page: display QR_V1 signResponse QR code for the initiator (official website) to scan back to complete.
/// 审阅与签名结果共用字段网格；名称和值各自左对齐，长值保留完整换行。
class QrReviewFields extends StatelessWidget {
  const QrReviewFields({super.key, required this.entries, this.actionLabel});
  final List<(String, String)> entries;
  final String? actionLabel;

  @override
  Widget build(BuildContext context) {
    final action = actionLabel;
    final type = Language.of(context).reviewOperationType;
    final fields = [
      if (action != null && !entries.any((entry) => entry.$1 == type))
        (type, action),
      ...entries,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in fields)
          Padding(
            padding: EdgeInsets.only(bottom: AppLayout.scaled(context, 8)),
            child: Row(
              textDirection: TextDirection.ltr,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: AppLayout.scaled(context, 84),
                  child: Text(
                    identityCidUiText(entry.$1),
                    textAlign: TextAlign.left,
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                ),
                SizedBox(width: AppLayout.scaled(context, 16)),
                Expanded(
                  child: identityCidUiText(entry.$1).contains(identityCidLabel)
                      ? IdentityCidSelectableText(
                          entry.$2,
                          textAlign: TextAlign.left,
                        )
                      : SelectableText(entry.$2, textAlign: TextAlign.left),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class QrSignResponsePage extends StatelessWidget {
  const QrSignResponsePage({
    super.key,
    required this.responseData,
    required this.actionLabel,
    required this.reviewEntries,
  });

  /// signResponse envelope 的 JSON。 / JSON of signResponse envelope.
  final String responseData;

  final String actionLabel;
  final List<(String, String)> reviewEntries;

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(language.done),
        ),
      ),
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = signingQrSize(context, constraints);
            return ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              children: [
                Center(
                  child: AppQrImage(
                    data: responseData,
                    signing: true,
                    size: size,
                    errorStateBuilder: (context, error) => SizedBox(
                      width: size,
                      height: size,
                      child: Center(child: Text(language.qrRenderFailed)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  language.showSignatureToRequester,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 4),
                  title: Text(
                    language.walletSigningDetails,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  children: [
                    QrReviewFields(
                      actionLabel: actionLabel,
                      entries: reviewEntries,
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 优先给二维码和操作留出空间，极小视口仍可纵向查看完整内容。
double signingQrSize(BuildContext context, BoxConstraints constraints) =>
    (constraints.maxHeight * 0.55)
        .clamp(144.0, AppLayout.scaled(context, 240).clamp(144.0, 240.0))
        .clamp(0.0, (constraints.maxWidth - 32).clamp(0.0, 240.0))
        .toDouble();
