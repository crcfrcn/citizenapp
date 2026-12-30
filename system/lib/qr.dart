// 展示 SDK 二维码、动态分片和签名响应。

import 'dart:async';
import 'dart:ui' as ui;

import 'package:citizen_system/format.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';
import 'package:saver_gallery/saver_gallery.dart';

/// 展示已编码的二维码、可复制的公开字段和扫码说明。
class QrDisplayScaffold extends StatefulWidget {
  const QrDisplayScaffold({
    super.key,
    required this.headline,
    required this.qrData,
    required this.fields,
    required this.footerText,
    this.lastRowVerticalPadding = 0,
    this.title = '二维码',
  });

  /// AppBar 标题。 / AppBar title.
  final String title;

  /// 二维码下方的名称，只用于展示。
  final String headline;

  /// 已序列化的 QR_V1 载荷。 / The serialized QR_V1 load.
  final String qrData;

  /// 按展示顺序排列的名称和可复制的完整值。
  final List<({String label, String value})> fields;

  /// 最后一行上下两侧各增加的设计间距。
  final double lastRowVerticalPadding;

  /// 底部说明,必须如实覆盖该码的全部合法扫码场景。 / The bottom description must truthfully overwrite all the legal scanning scenarios of the code.
  final String footerText;

  @override
  State<QrDisplayScaffold> createState() => _QrDisplayScaffoldState();
}

class _QrDisplayScaffoldState extends State<QrDisplayScaffold> {
  final GlobalKey _qrKey = GlobalKey();
  bool _saving = false;

  Future<void> _copyField(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制$label')));
  }

  Widget _buildFields(BuildContext context) {
    final style = TextStyle(
      fontSize: AppLayout.scaled(context, 13),
      color: AppTheme.textTertiary,
      height: 1.5,
    );
    final inset = AppLayout.scaled(context, 12);
    final lastRowPadding = AppLayout.scaled(
      context,
      widget.lastRowVerticalPadding,
    );
    final rows = <TableRow>[];
    for (final (index, field) in widget.fields.indexed) {
      final extra = index == widget.fields.length - 1 ? lastRowPadding : 0.0;
      rows.add(
        TableRow(
          children: [
            Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                inset,
                8 + extra,
                4,
                8 + extra,
              ),
              child: Text(field.label, style: style),
            ),
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: inset,
                top: extra,
                bottom: extra,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      field.value,
                      textDirection: TextDirection.ltr,
                      style: style,
                    ),
                  ),
                  IconButton(
                    tooltip: '复制${field.label}',
                    icon: const Icon(Icons.copy),
                    iconSize: AppLayout.scaled(context, 16),
                    color: AppTheme.textTertiary,
                    onPressed: () => _copyField(field.label, field.value),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return ColoredBox(
      color: AppTheme.surfaceCard,
      child: Table(
        columnWidths: const {0: FlexColumnWidth(1), 1: FlexColumnWidth(3)},
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        border: TableBorder.all(color: AppTheme.borderLight),
        children: rows,
      ),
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
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: EdgeInsets.fromLTRB(
          AppLayout.scaled(context, 16),
          0,
          AppLayout.scaled(context, 16),
          AppLayout.scaled(context, 8),
        ),
        child: Text(
          widget.footerText,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppTheme.textTertiary,
            fontSize: AppLayout.scaled(context, 12),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        minimum: EdgeInsets.symmetric(
          horizontal: AppLayout.scaled(context, 16),
        ),
        child: LayoutBuilder(
          builder: (context, viewport) {
            final qrInset = AppLayout.scaled(context, 12);
            final nameGap = AppLayout.scaled(context, 8);
            final qrExtent = (viewport.maxHeight / 3)
                .clamp(
                  AppLayout.scaled(context, 168),
                  AppLayout.scaled(context, 240) + 2 * qrInset,
                )
                .clamp(0.0, viewport.maxWidth)
                .toDouble();
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: viewport.maxWidth,
                  minHeight: viewport.maxHeight,
                ),
                // 同一区域内平分二维码上方与表格下方的剩余空间。
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: nameGap),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox.square(
                        dimension: qrExtent,
                        child: RepaintBoundary(
                          key: _qrKey,
                          child: ColoredBox(
                            color: Colors.white,
                            child: Padding(
                              padding: EdgeInsets.all(qrInset),
                              child: AppQrImage(
                                data: widget.qrData,
                                size: qrExtent - 2 * qrInset,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: nameGap),
                      Text(
                        widget.headline,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: AppLayout.scaled(context, 20),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 2 * nameGap),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: AppLayout.scaled(context, 440),
                        ),
                        child: _buildFields(context),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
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

/// 签名审阅保留协议顺序和原值。个人 CID 与机构标签按主体区分。
class QrReviewFields extends StatelessWidget {
  const QrReviewFields({super.key, required this.entries});
  final List<ReviewEntry> entries;
  static final _personCid = RegExp(
    r'^[A-Z0-9]{5}-(?:CTZN|NATP)[A-Z0-9]?-[0-9]{9}-[0-9]{4,10}$',
  );

  static String _displayLabel(ReviewEntry entry) {
    if (!const {
      'cid_number',
      'payer_cid',
      'recipient_cid_number',
      'source_cid',
      'signing_person_cid',
      'representative_person_cid',
    }.contains(entry.key) || !_personCid.hasMatch(entry.value)) {
      return entry.label;
    }
    if (entry.key == 'cid_number') return 'CID';
    return personalCidUiText(entry.label).replaceAll(
      RegExp(r'identity CID(?: number)?', caseSensitive: false),
      'CID',
    );
  }

  // 报价阶段只用业务已知数据和注册表标签，不提前构造签名或请求银行挑战。
  static Widget preview(BuildContext context, Map<String, String> fields) {
    final language = Language.of(context);
    return SizedBox(width: double.maxFinite, child: QrReviewFields(entries: [
      for (final field in fields.entries)
        if (field.value.isNotEmpty)
          (
            key: field.key,
            label: Language.reviewText(language,
                GeneratedQrActionRegistry.fieldLabelForKey(field.key) ??
                    (throw const FormatException('签名字段缺少中文名称')), const []),
            value: field.key == 'recipient_kind' || field.key == 'immediate'
                ? Language.reviewText(language, field.value, const [])
                : field.value,
          ),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: LayoutBuilder(builder: (context, bounds) {
        final stacked = bounds.maxWidth < 280 ||
            MediaQuery.textScalerOf(context).scale(14) > 14 * 1.3;
        final width = (bounds.maxWidth * .36).clamp(96.0, 160.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in entries)
              Padding(
                key: ValueKey(entry.key),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: _field(entry, colors, stacked, width),
              ),
          ],
        );
      }),
    );
  }

  Widget _field(ReviewEntry entry, ColorScheme colors, bool stacked, double width) {
    final label = Text(_displayLabel(entry), style: TextStyle(
        color: colors.onSurfaceVariant, fontWeight: FontWeight.w500, fontSize: 13));
    final value = SelectableText(entry.value, style: TextStyle(
        color: colors.onSurface, fontWeight: FontWeight.w600, fontSize: 14));
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [label, const SizedBox(height: 4), value],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: width, child: label),
        const SizedBox(width: 12),
        Expanded(child: value),
      ],
    );
  }
}

class QrSignResponsePage extends StatelessWidget {
  const QrSignResponsePage({
    super.key,
    required this.responseData,
    required this.reviewEntries,
  });

  /// signResponse envelope 的 JSON。 / JSON of signResponse envelope.
  final String responseData;

  final List<ReviewEntry> reviewEntries;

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
                    QrReviewFields(entries: reviewEntries),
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
