// 编排冷热签名会话，预检扫码响应和有效期。

import 'dart:async';
import 'dart:typed_data';

import 'package:citizen_protocol/review.dart' show maxQrRequestLifetimeSeconds;
import 'package:citizen_system/log.dart';
import 'package:citizen_system/qr.dart'
    show AppQrImage, QrReviewFields, signingQrSize;
import 'package:citizen_system/scan.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:language/language.dart';
import 'package:provider/provider.dart';

export 'package:citizen_protocol/review.dart' show maxQrRequestLifetimeSeconds;

// 复用冷热签名流程，展示冷签请求并预检响应及设备期限。 / Reuse the hot and cold signature process to display the cold signature request and pre-check the response and equipment period.

/// 使用原冷签页面；非消费预检通过后关闭，交易提交继续留在原调用方。 / Use the original cold sign page; it will be closed after the non-consumption pre-inspection is passed, and the transaction submission will continue to stay on the original caller.
Future<String?> showCitizenSdkQrResponse(
  BuildContext context, {
  required String request,
  required BigInt expiresAt,
  String? executionId,
}) async {
  final qr = context.read<CitizenSdk>();
  final document = await qr.parseQr(request);
  if (!context.mounted) {
    return null;
  }
  if (document.kind != CitizenQrKind.signRequest ||
      document.expiresAt == null ||
      BigInt.from(document.expiresAt!) != expiresAt) {
    throw const AccountSecurityException('签名请求与当前会话不一致');
  }
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (_) => QrSignSessionPage(
        request: document,
        requestData: document.canonicalText,
        qr: qr,
        executionId: executionId,
      ),
    ),
  );
}

/// 钱包账户签名的唯一 Hot/Cold 分流器。 / The only Hot/Cold shut for the wallet account signature.
///
/// 热账户由 CitizenSDK 在本机安全签名；冷账户只生成 QR_V1 请求并等待独立公民钱包回扫。 / Hot accounts are securely signed by CitizenSDK on the machine; cold accounts only generate QR_V1 requests and wait for the independent CitizenWallet to scan back.
/// 模式缺失、账户不完整或冷签取消都直接拒绝，不得降级到另一路径。 / Missing mode, incomplete account or cold signature cancellation will be directly rejected and must not be downgraded to another path.
/// App业务的外部签名结果边界；SDK协议、密钥及真实授权仍由默认实现处理。 / The external signature result boundary of the App business; SDK protocol, key and real authorization are still handled by default.
typedef PayloadSigner =
    Future<Uint8List> Function(
      String accountId,
      Uint8List payload,
      int action,
      BuildContext? context,
    );

Future<Uint8List> signCitizenPayload({
  required CitizenSdk signing,
  required BuildContext? context,
  required String accountId,
  required Uint8List payload,
  required int action,
  CitizenSigningTransform? transform,
  int ttlSeconds = maxQrRequestLifetimeSeconds,
  int? expiresAtSeconds,
  bool logIdentityRecovery = false,
}) async {
  final signingTransform =
      transform ??
      (CitizenQrActions.isChainAction(action)
          ? CitizenSigningTransform.substrateSigningPayload()
          : CitizenSigningTransform.raw());
  Future<CitizenSigningOutcome> begin() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final remaining = expiresAtSeconds == null
        ? ttlSeconds
        : expiresAtSeconds - now;
    if (remaining <= 0 || remaining > maxQrRequestLifetimeSeconds) {
      throw const AccountSecurityException('签名期限无效或已过期');
    }
    return signing
        .beginSigning(
          CitizenSigningIntent(
            accountId: accountId,
            payload: payload,
            transform: signingTransform,
            externalSignerTransport: CitizenExternalSignerTransport.qrV1,
            opaqueAction: action,
            ttlSeconds: remaining,
          ),
        )
        .result;
  }

  var outcome = await begin();
  if (expiresAtSeconds != null &&
      outcome is CitizenExternalSigningPending &&
      outcome.expiresAt != BigInt.from(expiresAtSeconds)) {
    // Dart 与原生层跨过秒边界时丢弃未显示的请求，按原期限重新准备。 / If Dart and native SDK cross a second boundary, discard the unseen request and prepare it against the original deadline.
    await signing.cancelSigning(outcome.sessionId);
    outcome = await begin();
  }
  if (outcome is CitizenSigningCompleted) {
    return Uint8List.fromList(outcome.signature);
  }
  final pending = outcome as CitizenExternalSigningPending;
  if (expiresAtSeconds != null &&
      pending.expiresAt != BigInt.from(expiresAtSeconds)) {
    await signing.cancelSigning(pending.sessionId);
    throw const AccountSecurityException('签名请求与授权截止时间不一致');
  }
  if (context == null || !context.mounted) {
    await signing.cancelSigning(pending.sessionId);
    throw const AccountSecurityException('冷签缺少扫码页面上下文，已拒绝签名');
  }
  var signingFailed = false;
  try {
    final response = await showCitizenSdkQrResponse(
      context,
      request: pending.transportRequest,
      expiresAt: pending.expiresAt,
    );
    if (response == null) {
      // 明确取消区别于未知扫码或验签故障，调用方可安全结束本次授权尝试。 / Clearly cancel the difference from unknown scanning or signature verification faults, so that the caller can safely end this authorization attempt.
      throw const AccountSecurityException(
        '签名已取消',
        code: 'authenticationCancelled',
      );
    }
    final completed = await signing
        .consumeExternalSignature(
          sessionId: pending.sessionId,
          response: response,
        )
        .result;
    return Uint8List.fromList(completed.signature);
  } catch (_) {
    signingFailed = true;
    rethrow;
  } finally {
    // 始终结束外部会话；清理失败不能覆盖先前的签名异常。
    try {
      await signing.cancelSigning(pending.sessionId);
    } catch (error) {
      if (!signingFailed) rethrow;
      if (logIdentityRecovery) {
        AppLog.failure(
          stage: 'registration',
          operation: 'cancelSigning',
          code: error is CitizenSdkException ? 'sdk_${error.code.name}' : null,
        );
      }
    }
  }
}

typedef MandateProof = ({
  String wallet,
  String offbank,
  String authorizationId,
  String signature,
});

typedef FundingCheck = Future<void> Function(
  String authorizationId, String payload, String digest,
);
typedef MandateCheckout = Future<MandateProof?> Function(
  BuildContext context, FundingTerms terms, FundingCheck beforeSign,
);

final class FundingTerms {
  const FundingTerms({
    required this.wallet,
    required this.offbank,
    required this.payerCid,
    required this.recipientCid,
    required this.recipientKind,
    required this.recipient,
    required this.amount,
    required this.maxFee,
    required this.immediate,
    this.recipientOffbank,
    this.firstChargeAt,
  });
  final CitizenWalletStateAccount wallet;
  final String offbank, payerCid, recipientCid, recipientKind, recipient;
  final BigInt amount, maxFee;
  final bool immediate;
  final String? recipientOffbank;
  final int? firstChargeAt;

  void validate() {
    if (offbank.isEmpty || !isCitizenAccountId(recipient) ||
        payerCid.isEmpty || recipientCid.isEmpty ||
        !const {'person', 'institution'}.contains(recipientKind) ||
        (recipientOffbank?.isNotEmpty == true &&
            (recipientKind != 'person' || recipientOffbank == offbank)) ||
        amount <= BigInt.zero || maxFee.isNegative ||
        (amount + maxFee).bitLength > 128) {
      throw const FormatException('资金授权参数无效');
    }
  }
}

typedef CancelMandate =
    Future<Map<String, String>?> Function(
      BuildContext context,
      String offbank,
      String wallet,
      String authorization,
      String description,
    );

bool fundingId(Object? value) =>
    value is String &&
    RegExp(r'^[0-9a-f]{64}$').hasMatch(value) &&
    value != '0' * 64;

BigInt fundingFen(Object? value) {
  if (value is! String || !RegExp(r'^(0|[1-9][0-9]{0,38})$').hasMatch(value)) {
    throw const FormatException('资金金额格式无效');
  }
  final fen = BigInt.parse(value);
  if (fen.bitLength > 128) throw const FormatException('资金金额越界');
  return fen;
}

/// 查单与首次提交共用同一资金回执校验。
void checkOffbankCharge(
  Map<String, dynamic> row,
  String requestId,
  BigInt amount,
  BigInt maxFee, {
  required bool sameOffbank,
}) {
  final paid = row['paidAtMs'];
  if (row.length != 6 ||
      !fundingId(requestId) ||
      row['requestId'] != requestId ||
      !fundingId(row['receiptId']) ||
      amount <= BigInt.zero ||
      fundingFen(row['amount']) != amount ||
      fundingFen(row['fee']) > maxFee ||
      paid is! int ||
      paid < 1 ||
      paid > 253402300799999 ||
      (sameOffbank
          ? row['settlement'] != 'internal'
          : !const {'pending', 'settled'}.contains(row['settlement']))) {
    throw const FormatException('银行回执与付款请求不符');
  }
}

typedef PaymentSource = ({String wallet, String offbank});
typedef ChoosePayment =
    Future<PaymentSource?> Function(BuildContext, List<String>);
Future<PaymentSource?> choosePayment(
  BuildContext context,
  List<String> wallets,
) => context.read<ChoosePayment>()(context, wallets);

/// 冷钱包扫码签名会话页面。 / Cold wallet scan code to sign the conversation page.
///
/// 两阶段交互： / Two-stage interaction:
/// 1. 展示签名请求二维码，等待离线设备扫描。 / 1. Display the QR code of the signature request and wait for the offline device to scan.
/// 2. 用户点击"扫描响应"，打开相机扫描离线设备生成的签名响应二维码。 / 2. The user clicks "Scan Response" to open the camera to scan the signature response QR code generated by the offline device.
///
/// 签名返回已预检的响应原文；取消返回null，页面不消费签名或提交交易。 / The signature returns to the original text of the pre-checked response; cancel returns null, and the page does not consume signatures or submit transactions.
class QrSignSessionPage extends StatefulWidget {
  const QrSignSessionPage({
    super.key,
    required this.request,
    required this.requestData,
    this.qr,
    this.scanResponse,
    this.responseValidator,
    this.executionId,
  });

  /// 仅用于测试注入同一SDK端口和原扫码路由；生产仍使用根实例与原扫码页面。 / It is only used to test the injection of the same SDK port and the original scanning route; the production still uses the root instance and the original scanning page.
  final String? executionId;
  final CitizenSdk? qr;
  final Future<CitizenQrScanResult?> Function(BuildContext)? scanResponse;

  /// 只读响应预检；真实消费与授权仍由原SDK调用方负责。 / Read-only response pre-inspection; real consumption and authorization are still the responsibility of the original SDK caller.
  final Future<void> Function({
    required String sessionId,
    required String response,
  })?
  responseValidator;

  /// SDK已解析的签名请求。 / The signature request that has been parsed by SDK.
  final CitizenQrDocument request;

  /// 编码后的 JSON 字符串,直接用于二维码展示。 / The encoded JSON string is directly used for QR code display.
  final String requestData;

  @override
  State<QrSignSessionPage> createState() => _QrSignSessionPageState();
}

class _QrSignSessionPageState extends State<QrSignSessionPage> {
  Timer? _timer;
  late int _remainingSeconds;

  @override
  void initState() {
    super.initState();
    _remainingSeconds = _secondsLeft();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _remainingSeconds = _secondsLeft();
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int _secondsLeft() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final left = (widget.request.expiresAt ?? 0) - now;
    return left > 0 ? left : 0;
  }

  Future<void> _scanResponse() async {
    final result = widget.scanResponse != null
        ? await widget.scanResponse!(context)
        : await Navigator.of(context).push<CitizenQrScanResult>(
            MaterialPageRoute(builder: (_) => const _SimpleScanner()),
          );
    if (result == null || !mounted) {
      return;
    }
    final response = result.canonicalText;

    try {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if ((widget.request.expiresAt ?? 0) <= now) {
        throw const FormatException('当前请求已过期，请重新生成二维码');
      }
      final qr = widget.qr ?? context.read<CitizenSdk>();
      // 只预检同一外部签名会话的响应；真正消费仍由原钱包调用方执行。 / Only the response of the same external signature session is pre-checked; the actual consumption is still performed by the original wallet caller.
      await (widget.responseValidator ?? qr.validateSignResponse)(
        sessionId: widget.request.requestId!,
        response: response,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(response);
    } on CitizenSdkException catch (e) {
      if (widget.executionId case final executionId?) {
        await AppLog.transactionFailure(executionId: executionId,
          stage: 'response_preflight', code: 'signature_response_failed',
          sdkCode: e.code.name, sdkStage: e.stage.name);
      }
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: scanResultMessage(
            Language.of(context).signingResponseInvalid,
            e.message,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      );
    } on FormatException catch (e) {
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: scanResultMessage(
            Language.of(context).signingResponseInvalid,
            e.message,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(MaterialLocalizations.of(context).okButtonLabel),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final expired = _remainingSeconds <= 0;
    final language = Language.of(context);
    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  MaterialLocalizations.of(context).cancelButtonLabel,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: expired ? null : _scanResponse,
                child: Text(language.scanResponse),
              ),
            ),
          ],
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
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      expired ? Icons.timer_off : Icons.timer_outlined,
                      color: expired ? AppTheme.danger : AppTheme.success,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        expired
                            ? language.signingRequestExpired
                            : language.signingSecondsLeft(_remainingSeconds),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: expired ? AppTheme.danger : AppTheme.success,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Center(
                  child: AppQrImage(
                    data: widget.requestData,
                    signing: true,
                    qr: widget.qr,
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
                  language.walletScanThisQrCode,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// 签名响应扫码入口：设备层统一复用共享适配器，本页只接受 QR_V1 签名响应码。 / Signature response scanning entrance: The device layer uses the shared adapter uniformly, and only QR_V1 signature response code is accepted on this page.
class _SimpleScanner extends StatefulWidget {
  const _SimpleScanner();

  @override
  State<_SimpleScanner> createState() => _SimpleScannerState();
}

class _SimpleScannerState extends State<_SimpleScanner> {
  CitizenQrCapture? _capture;
  CitizenSdk get _qr => context.read<CitizenSdk>();
  CitizenQrScanPurpose get _purpose => CitizenQrScanPurpose.externalSignature;
  bool _handled = false;
  bool _torchOn = false;
  int _progress = 0;
  bool _closing = false;

  Future<void> _toggleTorch() async {
    try {
      final capture = _capture;
      if (capture == null) {
        return;
      }
      await capture.setTorch(!_torchOn);
      if (!mounted) {
        return;
      }
      setState(() => _torchOn = !_torchOn);
    } on ScannerFailure catch (failure) {
      _showScannerFailure(failure);
    } on CitizenSdkException catch (error) {
      _showScannerFailure(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
      );
    }
  }

  Future<void> _scanFromGallery() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null || !mounted || _closing) {
      return;
    }
    try {
      final results = await _qr.decodeImage(
        await image.readAsBytes(),
        _purpose,
      );
      if (results.isEmpty) {
        throw const ScannerFailure(
          kind: ScannerFailureKind.noQrCode,
          message: '图片中未识别到二维码',
        );
      }
      if (!mounted || _closing) {
        return;
      }
      await _handleResult(results.first);
    } on ScannerFailure catch (failure) {
      _showScannerFailure(failure);
    } on CitizenSdkException catch (error) {
      _showScannerFailure(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
      );
    }
  }

  Future<void> _handleResult(CitizenQrScanResult result) async {
    if (_handled || _closing) {
      return;
    }
    _handled = true;
    if (_progress != 0) setState(() => _progress = 0);
    try {
      await _capture?.pause();
      if (!mounted || _closing) {
        return;
      }
      if (result.document.kind != CitizenQrKind.signResponse) {
        throw const FormatException('请扫描签名响应二维码');
      }
      _closing = true;
      Navigator.of(context).pop(result);
    } on FormatException catch (error) {
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: scanResultMessage(
            Language.of(context).qrTypeMismatch,
            error.message,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(Language.of(context).scanAgain),
            ),
          ],
        ),
      );
    } on ScannerFailure catch (failure) {
      _showScannerFailure(failure);
    } on CitizenSdkException catch (error) {
      _showScannerFailure(
        ScannerFailure.fromDeviceError(error, operation: '扫码'),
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

  void _showScannerFailure(ScannerFailure failure) {
    if (!mounted || _closing) {
      return;
    }
    final message = failure.kind == ScannerFailureKind.noQrCode
        ? '未识别到二维码'
        : failure.message;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(Language.of(context).scanSignatureResponse),
        centerTitle: true,
      ),
      body: ScanLayout(
        hint: Language.of(context).walletScanTheSignatureResponse,
        preview: ScannerView(
          qr: _qr,
          purpose: _purpose,
          onCapture: (capture) {
            _capture = capture;
            if (_handled || _closing) {
              unawaited(capture?.pause());
            }
          },
          onProgress: (progress) {
            if (!_handled && !_closing && progress != _progress) {
              setState(() => _progress = progress);
            }
          },
          onResult: (result) => unawaited(_handleResult(result)),
          onFailure: _showScannerFailure,
        ),
        tools: ScanTools(
          onGallery: _scanFromGallery,
          onTorch: _toggleTorch,
          torchOn: _torchOn,
          progress: _progress,
        ),
      ),
    );
  }
}

/// 统一扫码签名结果，仅含公开审阅事实和响应；不持有任何密钥。
/// Unified QR signing result containing public review facts and the response, never keys.
class QrSigningResult {
  const QrSigningResult({
    required this.signed,
    required this.review,
    required this.accountId,
  });
  final CitizenQrSigned signed;
  final OfflineSignVerification review;
  final String accountId;
}

Future<QrSigningResult?> showQrSigningReview(
  BuildContext context, {
  required CitizenQrDocument request,
  required String accountId,
}) => Navigator.of(context).push<QrSigningResult>(
  MaterialPageRoute(
    builder: (_) =>
        _QrSigningReviewPage(request: request, accountId: accountId),
  ),
);

class _QrSigningReviewPage extends StatefulWidget {
  const _QrSigningReviewPage({required this.request, required this.accountId});
  final CitizenQrDocument request;
  final String accountId;
  @override
  State<_QrSigningReviewPage> createState() => _QrSigningReviewPageState();
}

class _QrSigningReviewPageState extends State<_QrSigningReviewPage> with WidgetsBindingObserver {
  CitizenQrSigningSession? _session;
  OfflineSignVerification? _review;
  Object? _error;
  bool _signing = false;
  Timer? _timer;
  int _remaining = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshTime();
  }

  void _refreshTime() {
    if (!mounted || _review == null) return;
    final left = _session!.secondsLeft;
    if (left == 0) _timer?.cancel();
    if (left != _remaining) setState(() => _remaining = left);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_session != null) {
      return;
    }
    final strings = Language.of(context);
    final session = context.read<CitizenSdk>().openQrSigning(
      widget.request,
      accountId: widget.accountId,
      translate: (message, values) =>
          Language.reviewText(strings, message, values),
    );
    _session = session;
    unawaited(
      session.ready.then(
        (review) {
          if (mounted) {
            setState(() {
              _review = review;
              _remaining = session.secondsLeft;
            });
            if (_remaining > 0) {
              _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refreshTime());
            }
          }
        },
        onError: (Object error, StackTrace stack) {
          if (mounted) {
            setState(() => _error = error);
          }
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    final session = _session;
    if (session != null) {
      unawaited(
        session.close().catchError((Object _) {
          /* SDK拥有者继续监督关闭。 / SDK owner continues supervising shutdown. */
        }),
      );
    }
    super.dispose();
  }

  Future<void> _sign() async {
    _refreshTime();
    if (_signing || _review?.canSign != true || _error != null || _remaining == 0) {
      return;
    }
    setState(() => _signing = true);
    try {
      final signed = await _session!.sign();
      _timer?.cancel();
      await _session!.close();
      if (mounted) {
        Navigator.of(context).pop(
          QrSigningResult(
            signed: signed,
            review: _review!,
            accountId: widget.accountId,
          ),
        );
      }
    } catch (error) {
      _timer?.cancel();
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _signing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final language = Language.of(context);
    final error = _error;
    final review = _review;
    final expired = review != null && _remaining == 0;
    final allowed = review != null && review.canSign && error == null && !expired;
    final login = _session?.action == CitizenQrActions.login;
    final upgrade = review != null && review.decoded == null;
    final color = allowed ? AppTheme.success : AppTheme.danger;
    final status = error != null
        ? (error is CitizenSdkException ? error.message : language.signingRequestFailed)
        : expired
            ? language.reviewThisSigningRequestHas407
            : upgrade ? language.walletUpgradeReady : language.walletSigningReady;
    return PopScope(
      canPop: !_signing,
      child: Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: review == null && error == null
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: .10),
                                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                              ),
                              child: Row(children: [
                                Icon(allowed ? Icons.verified_rounded : Icons.error_outline,
                                    size: 20, color: color),
                                const SizedBox(width: 10),
                                Expanded(child: Text(status,
                                  key: allowed ? null : const ValueKey('qr-signing-error'),
                                  style: TextStyle(fontWeight: FontWeight.w600,
                                      color: Theme.of(context).colorScheme.onSurface),
                                )),
                              ]),
                            ),
                            if (review != null && error == null) ...[
                              const SizedBox(height: 12),
                              QrReviewFields(entries: review.entries),
                              if (upgrade) ...[
                                const SizedBox(height: 12),
                                Text(language.walletUpgradeDigest),
                                Text(language.walletUpgradeWarning),
                              ],
                              if (_session?.action == CitizenQrActions.closeOffbank) ...[
                                const SizedBox(height: 12),
                                const Text('销户最终确认后清除本行该钱包的账户数据，不影响其他清算行。'),
                              ],
                            ],
                          ],
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(children: [
                  if (allowed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(language.signingSecondsLeft(_remaining), textAlign: TextAlign.center),
                    ),
                  Row(children: [
                    Expanded(child: OutlinedButton(
                      onPressed: _signing ? null : () => Navigator.of(context).pop(),
                      child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
                    )),
                    const SizedBox(width: 12),
                    Expanded(child: FilledButton(
                      key: const ValueKey('qr-confirm-signing'),
                      onPressed: allowed && !_signing ? _sign : null,
                      child: Text(_signing ? language.signingInProgress :
                          login ? language.walletLoginConfirm : language.confirmSignature,
                          textAlign: TextAlign.center),
                    )),
                  ]),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
