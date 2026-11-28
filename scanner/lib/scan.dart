// 按业务用途扫码，提供地址按钮并声明根应用分派接口。

import 'dart:async';

import 'package:citizen_scanner/scanner.dart';
import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_system/format.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

// 按扫码用途展示SDK采集预览并交付受限文档或收款目标。

/// 扫码结果：收款码预填数据。
class QrScanTransferResult {
  const QrScanTransferResult({
    required this.toAddress,
    this.amount,
    this.symbol,
    this.memo,
    this.bank,
  });

  final String toAddress;
  final String? amount;
  final String? symbol;
  final String? memo;
  final String? bank;
}

/// 扫码模式。
enum QrScanMode {
  /// 冷导入专用，返回 SDK 限定的账户码结果。
  coldAccountImport,

  /// 添加钱包成员，只接收钱包页生成的地址二维码。
  wallet,

  /// 扫码支付：按当前入口只识别 QR_V1 收款码、用户码与账户码。
  transfer,

  /// 扫码添加好友：仅识别用户码。
  contact,

  /// 账户目标入口，返回 SDK 识别的用户码或账户码。
  accountTarget,

  /// 签名入口，返回 SDK 识别的签名请求。
  signRequest,

  /// 业务资料入口，返回 SDK 识别的用户码。
  userContactValue,

  /// 统一「扫一扫」，支付返回 [QrScanTransferResult]，签名返回 [CitizenQrScanResult]。
  dispatch,
}

/// 统一扫码页。
///
/// 通过 [mode] 区分两种独立功能：
/// - [QrScanMode.transfer] → 扫码支付
/// - [QrScanMode.contact]  → 扫码添加好友
class QrScanPage extends StatefulWidget {
  const QrScanPage({
    super.key,
    required this.mode,
    this.initialCode,
    this.customTitle,
    this.importContact,
    this.contactErrorMessage,
    this.qr,
  });

  /// 扫码模式。
  final QrScanMode mode;

  /// 原始文本入口，由 SDK 解析后走同一页面处理路径。
  final String? initialCode;

  /// 自定义标题（为 null 时使用默认标题）。
  final String? customTitle;

  /// 测试注入；正式运行使用统一加密通讯录服务。
  final Future<bool> Function(CitizenQrDocument)? importContact;
  final String Function(Object)? contactErrorMessage;

  /// CitizenSDK QR 公开端口；仅测试可注入，生产从根 Provider 读取同一实例。
  final CitizenSdk? qr;

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  // 设备错误属于扫码页，不能排队到返回后的钱包/通讯录页面。
  final _failureMessenger = GlobalKey<ScaffoldMessengerState>();
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _failureNotice;
  CitizenQrCapture? _capture;
  CitizenSdk? _scanSdk;
  CitizenSdk get _qr => widget.qr ?? context.read<CitizenSdk>();
  CitizenQrScanPurpose get _capturePurpose =>
      widget.mode == QrScanMode.coldAccountImport
      ? CitizenQrScanPurpose.coldAccountImport
      : CitizenQrScanPurpose.generalScan;
  bool _handled = false;
  bool _torchOn = false;
  // 页面关闭时置真，阻止结果处理结束后重启相机。
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    final code = widget.initialCode;
    if (code != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_handleResult(_parseInitialCode(code)));
      });
    }
  }

  // 图库使用SDK默认收帧上下文；窗口开启/关闭均清理，避免把上一窗口残片带入下一次。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sdk = _qr;
    if (!identical(sdk, _scanSdk)) {
      _scanSdk = sdk;
      unawaited(_resetImageFrames(sdk));
    }
  }

  Future<void> _resetImageFrames(CitizenSdk sdk) async {
    try {
      await sdk.resetQrScan();
    } on CitizenSdkException catch (error) {
      // 未启用QR模块时不可能存在接收缓存；关闭中的实例由SDK销毁统一清理。
      if (error.code != CitizenSdkErrorCode.cancelled &&
          error.code != CitizenSdkErrorCode.unsupported) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            library: 'citizenapp QR image lifecycle',
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _closing = true;
    // 本页私有ScaffoldMessenger子树已自行销毁；不能再反调其已释放的动画控制器。
    _failureNotice = null;
    final sdk = _scanSdk;
    if (sdk != null) unawaited(_resetImageFrames(sdk));
    super.dispose();
  }

  /// 从相册选取图片识别二维码
  Future<void> _scanFromGallery() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null || !mounted || _closing) return;
    try {
      final results = await _qr.decodeImage(
        await image.readAsBytes(),
        _capturePurpose,
      );
      if (results.isEmpty) {
        throw const ScannerFailure(
          kind: ScannerFailureKind.noQrCode,
          message: '图片中未识别到二维码',
        );
      }
      if (!mounted || _closing) return;
      await _handleResult(results.first);
    } on ScannerFailure catch (failure) {
      _showScannerFailure(failure);
    } on CitizenSdkException catch (error) {
      _showScannerFailure(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
      );
    }
  }

  /// 切换手电筒
  Future<void> _toggleTorch() async {
    try {
      final capture = _capture;
      if (capture == null) return;
      await capture.setTorch(!_torchOn);
      if (!mounted) return;
      setState(() => _torchOn = !_torchOn);
    } on ScannerFailure catch (failure) {
      _showScannerFailure(failure);
    } on CitizenSdkException catch (error) {
      _showScannerFailure(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
      );
    }
  }

  Future<CitizenQrScanResult?> _parseInitialCode(String code) async {
    try {
      return await _qr.parseForPurpose(code, _capturePurpose);
    } on CitizenSdkException {
      return null;
    }
  }

  Future<void> _handleResult(FutureOr<CitizenQrScanResult?> input) async {
    if (_handled || _closing) {
      return;
    }
    _handled = true;
    _clearScannerFailure();

    try {
      await _capture?.pause();
      if (!mounted || _closing) return;
      final result = await input;
      if (!mounted || _closing) return;
      // SDK 已识别码型。这里只决定当前页面的交互和返回值。
      switch ((widget.mode, result?.document.kind)) {
        case (
          QrScanMode.coldAccountImport ||
              QrScanMode.wallet ||
              QrScanMode.accountTarget,
          CitizenQrKind.accountId,
        ):
        case (
          QrScanMode.accountTarget || QrScanMode.userContactValue,
          CitizenQrKind.userContact,
        ):
        case (
          QrScanMode.signRequest || QrScanMode.dispatch,
          CitizenQrKind.signRequest,
        ):
          _popPage(result);
        case (QrScanMode.coldAccountImport, _):
          await _showExpectedCode('请扫描账户码');
        case (QrScanMode.wallet, _):
          await _showExpectedCode('请扫描钱包码');
        case (
          QrScanMode.transfer || QrScanMode.dispatch,
          CitizenQrKind.accountId || CitizenQrKind.userContact,
        ):
          _popPage(QrScanTransferResult(toAddress: result!.ss58Address!));
        case (
          QrScanMode.transfer || QrScanMode.dispatch,
          CitizenQrKind.userTransfer,
        ):
          _handleTransfer(result!);
        case (QrScanMode.transfer, CitizenQrKind.signRequest):
          await _showSignRequestNotHere();
        case (QrScanMode.contact, CitizenQrKind.userContact):
          await _handleContact(result!.document);
        case (
          QrScanMode.contact,
          CitizenQrKind.accountId || CitizenQrKind.userTransfer,
        ):
        case (QrScanMode.userContactValue, _):
          await _showNotAContactCode();
        case (QrScanMode.accountTarget, _):
          await _showExpectedCode('请扫描用户码或账户码');
        case (QrScanMode.signRequest, _):
          await _showExpectedCode('请扫描签名请求二维码');
        default:
          await _showUnrecognized();
      }
    } catch (e) {
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('扫码处理异常'),
          content: Text('$e'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('确定'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted && !_closing) {
        _handled = false;
        try {
          await _capture?.resume();
        } on CitizenSdkException catch (error) {
          _showScannerFailure(
            ScannerFailure.fromDeviceError(error, operation: '继续扫码'),
          );
        }
      }
    }
  }

  /// 设备层只报告相机、权限或图片识别失败；码型错误仍由当前业务入口解释。
  void _showScannerFailure(ScannerFailure failure) {
    if (!mounted || _closing || _failureNotice != null) return;
    final messenger = _failureMessenger.currentState;
    if (messenger == null) return;
    final message = failure.kind == ScannerFailureKind.noQrCode
        ? '未识别到二维码'
        : failure.message;
    final notice = messenger.showSnackBar(SnackBar(content: Text(message)));
    _failureNotice = notice;
    unawaited(
      notice.closed.then((_) {
        if (identical(_failureNotice, notice)) {
          _failureNotice = null;
        }
      }),
    );
  }

  void _clearScannerFailure() {
    _failureMessenger.currentState?.removeCurrentSnackBar();
    _failureNotice = null;
  }

  /// 页级返回：先置 _closing，让结果处理结束后不再重启相机
  /// （本页正在 pop/dispose，重启相机会与 dispose 竞争抛错）。
  void _popPage([Object? result]) {
    _closing = true;
    _clearScannerFailure();
    Navigator.of(context).pop(result);
  }

  // 收款码
  void _handleTransfer(CitizenQrScanResult result) {
    final body = result.document;
    _popPage(
      QrScanTransferResult(
        toAddress: result.ss58Address!,
        amount: body.amount!.isEmpty ? null : body.amount,
        symbol: body.symbol!.isEmpty ? null : body.symbol,
        memo: body.memo!.isEmpty ? null : body.memo,
        bank: body.bankCidNumber!.isEmpty ? null : body.bankCidNumber,
      ),
    );
  }

  // 用户码
  Future<void> _handleContact(CitizenQrDocument body) async {
    try {
      final importer = widget.importContact;
      if (importer == null) throw StateError('联系人导入动作未装配');
      final created = await importer(body);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            // 扫码只识别 CID，通讯录展示本机已有资料。
            created
                ? '已加入通讯录：${formatIdentityCidText(body.cidNumber!)}'
                : '已在通讯录：${formatIdentityCidText(body.cidNumber!)}',
          ),
        ),
      );
      _popPage();
    } catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(e is FormatException ? '无法识别二维码' : '添加联系人失败'),
          content: Text(
            e is FormatException
                ? '用户码或其身份绑定无效，请使用对方最新的用户码'
                : widget.contactErrorMessage?.call(e) ?? '联系人身份验证或保存失败，请稍后重试',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('继续扫描'),
            ),
          ],
        ),
      );
    }
  }

  // 未识别
  String get _hintText =>
      widget.customTitle ??
      switch (widget.mode) {
        QrScanMode.coldAccountImport => '扫描账户码',
        QrScanMode.wallet => '扫描钱包码',
        QrScanMode.transfer => '扫描收款码',
        QrScanMode.contact => '扫描对方用户码',
        QrScanMode.accountTarget => '扫描用户码或账户码',
        QrScanMode.signRequest => '扫描签名请求二维码',
        QrScanMode.userContactValue => '扫描用户码',
        QrScanMode.dispatch => '扫描二维码',
      };

  String get _titleText =>
      widget.customTitle ??
      switch (widget.mode) {
        QrScanMode.coldAccountImport => '导入冷钱包',
        QrScanMode.wallet => '扫描钱包码',
        QrScanMode.transfer => '扫码支付',
        QrScanMode.contact => '扫码添加好友',
        QrScanMode.accountTarget => '扫描账户',
        QrScanMode.signRequest => '扫码签名',
        QrScanMode.userContactValue => '扫描用户码',
        QrScanMode.dispatch => '扫一扫',
      };

  /// 扫到不能加联系人的码时给明确原因,不用「无法识别」含糊过去。
  Future<void> _showNotAContactCode() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('这不是用户码'),
        content: const Text(
          '通讯录关系必须锚定对方的永久身份CID号，只有「用户主页」出示的用户码携带身份CID号。'
          '账户码和收款码只声明账户，不能加为联系人。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _showExpectedCode(String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('二维码类型不符'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('继续扫描'),
          ),
        ],
      ),
    );
  }

  /// 扫码填地址时扫到签名请求：只指路，不解释。
  Future<void> _showSignRequestNotHere() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('这是签名请求'),
        content: const Text('此处只扫收款地址。请到「聊天 → 扫一扫」。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _showUnrecognized() async {
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('无法识别二维码'),
        content: Text('请$_hintText。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const double scanBoxSize = 240;
    // 扫描框偏移：向上移动 80 像素
    const double scanBoxOffsetY = -80;

    return ScaffoldMessenger(
      key: _failureMessenger,
      child: Scaffold(
        appBar: AppBar(title: Text(_titleText), centerTitle: true),
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 摄像头画面
            ScannerView(
              qr: _qr,
              purpose: _capturePurpose,
              onCapture: (capture) {
                _capture = capture;
                if (_handled || _closing) unawaited(capture?.pause());
              },
              onResult: (result) => unawaited(_handleResult(result)),
              // 已接收码后，设备的延迟错误不能覆盖当前业务处理结果。
              onFailure: (failure) {
                if (!_handled) _showScannerFailure(failure);
              },
            ),

            // 扫描框 + 半透明遮罩
            CustomPaint(
              painter: _ScanOverlayPainter(
                scanBoxSize: scanBoxSize,
                offsetY: scanBoxOffsetY,
              ),
              child: const SizedBox.expand(),
            ),

            // 扫描框四角装饰（与遮罩使用相同像素偏移）
            Center(
              child: Transform.translate(
                offset: const Offset(0, scanBoxOffsetY),
                child: SizedBox(
                  width: scanBoxSize,
                  height: scanBoxSize,
                  child: CustomPaint(painter: _ScanCornerPainter()),
                ),
              ),
            ),

            // 提示文字（扫描框下方）
            Center(
              child: Transform.translate(
                offset: const Offset(0, scanBoxOffsetY + scanBoxSize / 2 + 24),
                child: Text(
                  _hintText,
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: AppLayout.scaled(context, 14),
                  ),
                ),
              ),
            ),

            // 底部工具栏：相册 + 手电筒
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: AppLayout.scaled(context, 60),
                  left: AppLayout.scaled(context, 48),
                  right: AppLayout.scaled(context, 48),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // 相册图标
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: _scanFromGallery,
                          icon: const Icon(Icons.photo_library_outlined),
                          iconSize: AppLayout.scaled(context, 32),
                          color: Colors.white,
                        ),
                        Text(
                          '相册',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppLayout.scaled(context, 12),
                          ),
                        ),
                      ],
                    ),
                    // 手电筒图标
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: _toggleTorch,
                          icon: Icon(
                            _torchOn
                                ? Icons.flashlight_on
                                : Icons.flashlight_off_outlined,
                          ),
                          iconSize: AppLayout.scaled(context, 32),
                          color: _torchOn ? Colors.amber : Colors.white,
                        ),
                        Text(
                          _torchOn ? '关闭' : '手电筒',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: AppLayout.scaled(context, 12),
                          ),
                        ),
                      ],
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

// 扫描框半透明遮罩
class _ScanOverlayPainter extends CustomPainter {
  _ScanOverlayPainter({required this.scanBoxSize, this.offsetY = 0});

  final double scanBoxSize;
  final double offsetY;

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()..color = Colors.black.withAlpha(140);
    final clearPaint = Paint()..blendMode = BlendMode.clear;

    final center = Offset(size.width / 2, size.height / 2 + offsetY);
    final rect = Rect.fromCenter(
      center: center,
      width: scanBoxSize,
      height: scanBoxSize,
    );

    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawRect(Offset.zero & size, bgPaint);
    canvas.drawRect(rect, clearPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ScanOverlayPainter oldDelegate) =>
      oldDelegate.scanBoxSize != scanBoxSize || oldDelegate.offsetY != offsetY;
}

// 扫描框四角装饰线
class _ScanCornerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const cornerLen = 24.0;
    const strokeWidth = 4.0;

    final paint = Paint()
      ..color = AppTheme.primary
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final w = size.width;
    final h = size.height;

    // 左上
    canvas.drawLine(const Offset(0, 0), const Offset(cornerLen, 0), paint);
    canvas.drawLine(const Offset(0, 0), const Offset(0, cornerLen), paint);
    // 右上
    canvas.drawLine(Offset(w, 0), Offset(w - cornerLen, 0), paint);
    canvas.drawLine(Offset(w, 0), Offset(w, cornerLen), paint);
    // 左下
    canvas.drawLine(Offset(0, h), Offset(cornerLen, h), paint);
    canvas.drawLine(Offset(0, h), Offset(0, h - cornerLen), paint);
    // 右下
    canvas.drawLine(Offset(w, h), Offset(w - cornerLen, h), paint);
    canvas.drawLine(Offset(w, h), Offset(w, h - cornerLen), paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 为地址输入统一提供扫码导航，仅返回有效收款账户。

/// 收款地址输入框内的扫码按钮，只用作 `InputDecoration.suffixIcon`。
///
/// 全仓「扫码填地址」的唯一实现：图标资产、扫码模式、页面 push 与空结果/unmounted
/// 守卫全部收在此处。此前多签转账页与安全基金转账页各抄了一份逐字节相同的写法。
///
/// 扫码固定走 [QrScanMode.transfer]：只认 QR_V1 用户码 / 账户码 / 收款码，
/// 并只取其中的收款地址，**永远不进签名分支** —— 签名请求统一在「聊天 → 扫一扫」处理。
class AddressScanButton extends StatelessWidget {
  const AddressScanButton({super.key, required this.onAddressScanned});

  /// 扫到地址后回传 SS58。
  ///
  /// 只回传、不代写调用方的 controller：各页提交按钮可用态、错误文案清除等副作用
  /// 只有调用方自己清楚，代写会悄悄吃掉它们的 `setState`。
  final ValueChanged<String> onAddressScanned;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: '扫码填入收款地址',
      onPressed: () => _scan(context),
      icon: SvgPicture.asset(
        // 全仓扫码图标唯一资产。
        'packages/citizen_assets/icons/scan-line.svg',
        width: AppLayout.scaled(context, 18),
        height: AppLayout.scaled(context, 18),
      ),
    );
  }

  Future<void> _scan(BuildContext context) async {
    final result = await Navigator.of(context).push<QrScanTransferResult>(
      MaterialPageRoute(
        builder: (_) => const QrScanPage(
          mode: QrScanMode.transfer,
          customTitle: '扫码填入收款地址',
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    onAddressScanned(result.toAddress);
  }
}

// 定义扫码后业务分派接口，将跨包导航交给根应用。

// 扫码采集不反向导入交易或账户页面；实际导航由根App实现。
abstract interface class ScanDispatch {
  Future<void> openScanDispatchFlow({
    required BuildContext context,
    required CitizenWalletStateAccount? paymentWallet,
    CitizenWalletStateAccount? signingAccount,
  });
  Future<void> openAccountScanSignFlow({
    required BuildContext context,
    required CitizenWalletStateAccount account,
  });
}
