// 管理应用日志、诊断输出、过滤和清理。

import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:citizen_system/sdk.dart';
import 'package:path_provider/path_provider.dart';

// 统一应用日志，按编译开关输出闭集阶段和安全诊断。 / Unify the application log and output the closed set stage and security diagnosis according to the compilation switch.

/// 全端唯一日志门面。Release默认关闭自由文本日志及诊断文件。 / The only log facade of the whole end. Release turns off free text logs and diagnostic files by default.
/// 闭集失败事件仅输出固定阶段、HTTP状态和错误类别，不接收业务正文。 / Closed set failure events only output fixed stages, HTTP status and error categories, and do not receive business text.
/// 只有编译期显式诊断开关可启用既有调试出口。 / Only the explicit diagnostic switch during the compilation period can enable the existing debugging output.
///
/// debug/profile既有自由文本出口仍走debugPrint及原诊断文件。 / Debug/profile has free text export and still goes to debugPrint and the original diagnostic file.
/// 安全失败事件单独输出设备固定行，不依赖文件可读或调试包权限。 / The security failure event is output to the device's fixed line separately and does not depend on file readable or debugging package permissions.
/// 新增日志一律走 AppLog,禁止再直接调用 debugPrint。 / All new logs go to AppLog, and it is forbidden to call debugPrint directly.
class AppLog {
  const AppLog._();

  static const _chatTimingLifetime = Duration(minutes: 15);
  static final _chatTiming = <({int ms, String text})>[];
  static final _chatToken = RegExp(r'^[a-z][a-z0-9_]{0,63}$');
  static final _chatReference = RegExp(r'^[a-f0-9]{12}$');
  static final _authOperation = RegExp(r'^[a-z][a-zA-Z0-9]{0,63}$');
  static final _diagnosticCode = RegExp(r'^[a-z][a-zA-Z0-9_]{0,63}$');
  static final _chatAttemptKey = Object();
  static const _chatRoutes = {
    '/api/citizenserve/user/sessions': 'POST',
    '/api/citizenserve/user/devices': 'POST',
    '/api/citizenserve/chat/access': 'POST',
    '/api/citizenserve/chat/realtime': 'GET',
    '/api/citizenserve/membergate/status': 'GET',
  };

  /// 同一次选文件的授权和原生选择器共享随机短引用。
  static Future<T> withChatPicker<T>(Future<T> Function() action) {
    if (!diagnosticsEnabled) return action();
    final random = Random.secure();
    final reference =
        List.generate(12, (_) => random.nextInt(16).toRadixString(16)).join();
    return runZoned(action, zoneValues: {_chatAttemptKey: reference});
  }

  static void chatPicker(
    String stage, {
    String? code,
    int? elapsedMicros,
    ({String route, String operation, int? status, String? code, bool parse})?
        request,
  }) {
    final reference = Zone.current[_chatAttemptKey] as String?;
    if (reference == null) return;
    recordChatTiming(
      DateTime.now().millisecondsSinceEpoch,
      stage: stage,
      reference: reference,
      code: code,
      elapsedMicros: elapsedMicros,
      authentication: request,
    );
  }

  /// 只接收固定字段和短引用。调用方交付的业务正文和路径没有序列化入口。
  static void recordChatTiming(
    int ms, {
    required String stage,
    String? reference,
    String? dispatchReference,
    String? pendingReference,
    String? deviceReference,
    int? elapsedMicros,
    String? code,
    ({String route, String operation, int? status, String? code, bool parse})?
        authentication,
  }) {
    if (!diagnosticsEnabled || !_chatToken.hasMatch(stage) ||
        [reference, dispatchReference, pendingReference, deviceReference].nonNulls.any(
          (value) => !_chatReference.hasMatch(value),
        )) return;
    final fields = StringBuffer('ms=$ms stage=$stage');
    if (reference != null) fields.write(' ref=$reference');
    if (elapsedMicros != null) fields.write(' elapsed_us=$elapsedMicros');
    if (dispatchReference != null) fields.write(' dispatch_ref=$dispatchReference');
    if (pendingReference != null) fields.write(' pending_ref=$pendingReference');
    if (deviceReference != null) fields.write(' device_ref=$deviceReference');
    if (authentication case final auth?) {
      final method = _chatRoutes[auth.route];
      if (method != null &&
          _authOperation.hasMatch(auth.operation)) {
        final status = auth.status;
        final hasStatus = status != null && status >= 100 && status <= 599;
        final key = auth.parse ? 'parse_code' : (hasStatus ? 'error_code' : 'transport_code');
        final error = auth.code;
        final value = error != null && _diagnosticCode.hasMatch(error) ? error : 'none';
        fields.write(' method=$method route=${auth.route} operation=${auth.operation}'
            ' http=${hasStatus ? status : 'none'} $key=$value');
      }
    }
    if (code != null && code != 'ok') {
      fields.write(' code=${_diagnosticCode.hasMatch(code) ? code : 'operation_failed'}');
    }
    _pruneChatTiming(ms);
    if (_chatTiming.length >= 500) _chatTiming.removeAt(0);
    _chatTiming.add((ms: ms, text: fields.toString()));
  }

  /// 连接取证沿用本机缓冲。设备引用与 Worker 对齐，未收到 HTTP 响应时留空。
  static void chatConnection(
    String stage, {
    String? deviceId,
    String? route,
    String? operation,
    int? status,
    String? code,
    bool parse = false,
    int? elapsedMicros,
  }) {
    if (!diagnosticsEnabled) return;
    recordChatTiming(
      DateTime.now().millisecondsSinceEpoch,
      stage: stage,
      deviceReference: deviceId == null
          ? null
          : crypto.sha256.convert(utf8.encode(deviceId)).toString().substring(0, 12),
      elapsedMicros: elapsedMicros,
      code: route == null ? code : null,
      authentication: route == null
          ? null
          : (
              route: route,
              operation: operation ?? 'connect',
              status: status,
              code: code,
              parse: parse,
            ),
    );
  }

  static List<String> recentChatTiming() {
    _pruneChatTiming(DateTime.now().millisecondsSinceEpoch);
    return _chatTiming.map((row) => row.text).toList(growable: false);
  }

  /// 只交付聊天结构化记录，通用日志、数据库和路径均不交给系统保存面板。
  static Future<bool> exportChatTiming() async {
    if (!diagnostics) return false;
    final rows = recentChatTiming();
    if (rows.isEmpty) return false;
    try {
      return await const MethodChannel('citizenapp/chat/media').invokeMethod<bool>(
        'exportChatTiming',
        utf8.encode('${rows.join('\n')}\n'),
      ) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static void _pruneChatTiming(int now) {
    final cutoff = now - _chatTimingLifetime.inMilliseconds;
    _chatTiming.removeWhere((row) => row.ms < cutoff);
  }

  // 生产包默认关闭自由文本日志；仅显式传入 dart-define 时临时启用。 / The production package turns off the free text log by default; it is only temporarily enabled when dart-define is explicitly passed.
  // 该开关是编译期常量，不允许运行时远程开启，也不改变正式发布默认值。 / This switch is a compilation-time constant. It is not allowed to be turned on remotely at runtime, nor does it change the default value of the official release.
  static const bool diagnostics = bool.fromEnvironment(
    'CITIZENAPP_DIAGNOSTICS',
    defaultValue: false,
  );

  /// 正式包持久保存最近失败，日志异常单独报告，不覆盖业务首错。
  static Future<void> transactionFailure({
    required String executionId,
    required String stage,
    required String code,
    int? elapsedMs,
    String? sdkCode,
    String? sdkStage,
    int? preparedBlock,
    int? specVersion,
    int? transactionVersion,
    String? nonce,
  }) async {
    const codes = {'sender_balance_zero', 'invalid_payment', 'invalid_stale',
      'invalid_future', 'invalid_bad_proof', 'invalid_call',
      'invalid_ancient_birth_block', 'invalid_exhausts_resources',
      'invalid_bad_mandatory', 'invalid_mandatory_dispatch', 'invalid_other',
      'execution_failed', 'finalized_ancestry_pending', 'usurped', 'signature_response_failed', 'signature_consume_failed'};
    final custom = RegExp(r'^invalid_custom_(0|[1-9][0-9]{0,2})$').firstMatch(code);
    final safe = codes.contains(code) || (custom != null && int.parse(custom.group(1)!) <= 255)
        ? code : 'invalid_other';
    final reference = crypto.sha256.convert(utf8.encode(executionId)).toString().substring(0, 12);
    final event = jsonEncode({'at_ms': DateTime.now().millisecondsSinceEpoch,
      'execution_ref': reference, 'stage': {'validation', 'execution', 'response_preflight', 'session_consume', 'receipt_verification'}.contains(stage) ? stage : 'unknown',
      'code': safe, if (elapsedMs != null && elapsedMs >= 0) 'elapsed_ms': elapsedMs,
      if (sdkCode != null && CitizenSdkErrorCode.values.any((value) => value.name == sdkCode)) 'sdk_code': sdkCode,
      if (sdkStage != null && CitizenSdkFailureStage.values.any((value) => value.name == sdkStage)) 'sdk_stage': sdkStage,
      'prepared_block': ?preparedBlock,
      'spec_version': ?specVersion,
      'transaction_version': ?transactionVersion,
      if (nonce != null && RegExp(r'^\d{1,20}$').hasMatch(nonce)) 'nonce': nonce});
    debugPrintSynchronously('[CitizenTransaction] $event');
    _transactionTail = _transactionTail.then((_) async {
      try {
        final dir = await getApplicationSupportDirectory();
        final file = File('${dir.path}/citizen_transaction_failures.jsonl');
        final lines = await file.exists() ? await file.readAsLines() : <String>[];
        final cutoff = DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
        final kept = lines.where((line) {
          try { return (jsonDecode(line)['at_ms'] as int) >= cutoff; } catch (_) { return false; }
        }).toList();
        kept.add(event);
        await file.writeAsString('${kept.skip(kept.length > 100 ? kept.length - 100 : 0).join('\n')}\n', flush: true);
      } catch (_) {
        debugPrintSynchronously('[CitizenTransaction] stage=log_write code=log_write_failed execution_ref=$reference');
      }
    });
    await _transactionTail;
  }
  static Future<void> _transactionTail = Future<void>.value();

  static File? _diagFile;
  static bool _diagResolved = false;
  static Future<void> _tail = Future<void>.value();

  /// 供网络层决定是否执行只读诊断预检；正式 Release 默认恒为 false。 / For the network layer to decide whether to perform read-only diagnostic pre-test; the formal Release defaults to false.
  static bool get diagnosticsEnabled => !kReleaseMode || diagnostics;

  /// 钱包门禁失败只记录SDK枚举和精确命中的固定原因；未知文本绝不回显。 / The failure of wallet access control only records the fixed reasons for SDK enumeration and precise hit; unknown text will never be echoed.
  /// 同一安全行供设备日志及门禁诊断页使用，不读取或保存钱包记录。 / The same security line is used for the device log and access control diagnosis page, and the wallet records are not read or saved.
  static String walletFailure(
    Object error, {
    String method = 'getWalletState',
  }) {
    const reasons = <(CitizenSdkErrorCode, String), String>{
      (
        CitizenSdkErrorCode.integrity,
        'integrity: SQLite resource operation failed',
      ): 'sqlite_operation',
      (CitizenSdkErrorCode.integrity, 'integrity: SQLite job was not executed'):
          'sqlite_job',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: host wallet profile load failed',
      ): 'host_wallet_load',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: host encrypted blob load failed',
      ): 'host_secret_load',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: wallet profile revision disagrees with its typed payload',
      ): 'wallet_revision',
      (CitizenSdkErrorCode.integrity, 'CitizenSDK native operation failed'):
          'native_unspecified',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database schema version differs',
      ): 'schema_version',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database object set differs',
      ): 'schema_objects',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database schema differs',
      ): 'schema_definition',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database auto-vacuum differs',
      ): 'schema_vacuum',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database durability setting differs',
      ): 'schema_durability',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: public database trusted-schema setting differs',
      ): 'schema_trust',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: embedded public schema is invalid',
      ): 'schema_embedded',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: host record corruption digest does not match',
      ): 'record_digest',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: host record belongs to a different typed store',
      ): 'record_domain',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: persisted wallet identity is invalid',
      ): 'wallet_identity',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: persisted cold identity is invalid',
      ): 'cold_identity',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: persisted wallet order is duplicated',
      ): 'wallet_order',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: persisted wallet state is invalid',
      ): 'wallet_state',
      (
        CitizenSdkErrorCode.integrity,
        'integrity: persisted wallet profile is invalid',
      ): 'wallet_profile',
      (CitizenSdkErrorCode.busy, 'wallet read is draining'): 'read_pending',
    };
    final String code, stage, reason;
    if (error is CitizenSdkException) {
      code = error.code.name;
      stage = error.stage.name;
      reason = reasons[(error.code, error.message)] ?? 'other';
    } else if (error is MissingPluginException) {
      code = 'missing_plugin';
      stage = 'platform';
      reason = 'channel_missing';
    } else if (error is PlatformException &&
        error.code == 'system_protection_unavailable') {
      code = 'system_protection';
      stage = 'platform';
      reason = 'unavailable';
    } else if (error is TimeoutException) {
      code = 'timeout';
      stage = 'provider';
      reason = 'read_timeout';
    } else {
      code = stage = reason = 'other';
    }
    const methods = {
      'getWalletState',
      'startup',
      'startup_cleanup',
      'startup_language',
      'startup_sdk',
    };
    final safeMethod = methods.contains(method) ? method : 'other';
    final line =
        '[CitizenWallet] method=$safeMethod code=$code stage=$stage reason=$reason';
    try {
      debugPrintSynchronously(line);
    } on Object {
      // 观察出口失败不能替换钱包读取错误，也不能改变原重试状态。 / A failure in the observation output must not replace a wallet-read error or change the original retry state.
    }
    return line;
  }

  /// 正式包可用的安全失败事件；未知输入归other，不落自由文本诊断文件。 / Security failure events available for the official package; unknown input belongs to other, and the free text diagnostic file is not lost.
  /// 白名单必须精确匹配，不能靠截断、前缀或异常toString清洗秘密。 / The white list must be accurately matched, and the secret cannot be cleaned by truncated, prefix or abnormal toString.
  static void failure({
    required String stage,
    int? statusCode,
    String? code,
    String? operation,
  }) {
    const stages = {
      'identity',
      'proof',
      'registration',
      'wallet_lookup',
      'session',
      'request',
      'prepare',
      'notify_endpoint',
      'my_identity',
      'my_session',
      'my_profile',
      'my_membership',
      'contacts_session',
      'contacts_mls',
      'contacts_apply',
      'profile_access',
      'topup_confirm',
      'topup_status',
      'proposal_institutions',
      'proposal_feed',
      'proposal_year',
      'proposal_index',
      'proposal_details',
      'proposal_context',
      'proposal_votes',
      'proposal_display',
      'proposal_summary',
      'proposal_ready',
      'proposal_snapshot',
      'proposal_threshold',
      'proposal_status',
      'proposal_tally',
      'proposal_roles',
      'institution_roles',
    };
    const codes = {
      'identity_unregistered',
      'identity_local_missing',
      'cid_not_bound',
      'identity_finalization_pending',
      'identity_projection_unavailable',
      'cid_binding_changed',
      'network_unavailable',
      'identity_not_finalized',
      'identity_binding_conflict',
      'identity_binding_mismatch',
      'device_activation_conflict',
      'device_not_registered',
      'invalid_mls_signature',
      'invalid_mls_proof',
      'invalid_binding_signature',
      'invalid_wallet_lookup',
      'user_not_found',
      'profile_membergate_required',
      'profile_private',
      'profile_followers_required',
      'profile_mutual_required',
      'route_not_found',
      'invalid_device_binding',
      'invalid_device_challenge',
      'stale_device_binding',
      'device_proof_invalid',
      'device_proof_storage',
      'request_rate_exceeded',
      'chain_rpc_budget_exceeded',
      'identityChanged',
      'identityUnavailable',
      'authenticationRequired',
      'authenticationCancelled',
      'integrity',
      'mls_storage_unavailable',
      'mls_directory_invalid',
      'mls_directory_unavailable',
      'mls_state_missing',
      'mls_state_owner_mismatch',
      'mls_storage_read_failed',
      'mls_state_invalid',
      'mls_signer_missing',
      'mls_library_unavailable',
      'mls_invalid_request',
      'mls_invalid_response',
      'mls_operation_failed',
      'mls_request_conflict',
      'mls_pending_full',
      'mls_key_package_failed',
      'topup_unconfigured',
      'topup_network_unconfigured',
      'json',
      'shape',
      'response_invalid',
      'record_storage_unavailable',
      'format',
      'type',
      'state',
      'platform',
      // 只接受SDK公开枚举的固定名称，不输出message/method/session等动态字段。 / Only accept the fixed name of the SDK public enumeration, and do not output dynamic fields such as message/method/session.
      'sdk_invalidArgument',
      'sdk_invalidHandle',
      'sdk_invalidState',
      'sdk_unsupported',
      'sdk_unavailable',
      'sdk_notReady',
      'sdk_notFound',
      'sdk_conflict',
      'sdk_integrity',
      'sdk_authenticationCancelled',
      'sdk_authenticationRequired',
      'sdk_keyInvalidated',
      'sdk_permissionDenied',
      'sdk_storage',
      'sdk_network',
      'sdk_decode',
      'sdk_timeout',
      'sdk_busy',
      'sdk_queueFull',
      'sdk_internal',
      'sdk_panic',
      'sdk_cancelled',
    };
    final safeStage = stages.contains(stage) ? stage : 'other';
    final safeCode = codes.contains(code) ? code : 'other';
    // 操作只接受SDK公开固定名称，任意动态文本不能进入设备日志。 / The operation only accepts the SDK public fixed name, and any dynamic text cannot enter the device log.
    const operations = {
      'unknown',
      'identity',
      'store',
      'key_package',
      'group_create',
      'group_add',
      'group_remove',
      'group_message',
      'group_process',
      'group_state',
      'encodeSigningPayload',
      'getWalletState',
      'beginSigning',
      'consumeExternalSignature',
      'cancelSigning',
    };
    final safeOperation = operations.contains(operation) ? operation : 'other';
    final status = statusCode != null && statusCode >= 100 && statusCode <= 599
        ? '$statusCode'
        : 'none';
    try {
      debugPrintSynchronously(
        '[CitizenFailure] stage=$safeStage http=$status code=$safeCode'
        '${operation == null ? '' : ' op=$safeOperation'}',
      );
    } on Object {
      // 诊断出口失败不能替换原业务异常或改变认证、付款结果。 / Diagnostic export failure cannot replace the original business abnormality or change the authentication and payment results.
    }
  }

  /// HTTP仅输出固定类别、状态和单调计时；headers不是正文完成，取消不算成功。 / HTTP only outputs fixed categories, statuses and monotonous timing; headers is not completed in the body, and cancellation is not successful.
  static void http({
    required String stage,
    required int elapsedMicros,
    required String phase,
    int? statusCode,
    int? headersMicros,
  }) {
    const stages = {
      'bootstrap',
      'session',
      'registration',
      'membergate',
      'creator',
      'profile',
      'card',
      'feed',
      'follows',
      'notify',
      'notify_endpoint',
      'comments',
      'contacts',
      'topup_confirm',
      'topup_status',
      'chat_access',
      'media',
    };
    const phases = {'headers', 'complete', 'error', 'cancelled'};
    String micros(int? value) =>
        value != null && value >= 0 && value <= 9007199254740991
        ? '$value'
        : 'none';
    final safeStage = stages.contains(stage) ? stage : 'other';
    final safePhase = phases.contains(phase) ? phase : 'other';
    final status = statusCode != null && statusCode >= 100 && statusCode <= 599
        ? '$statusCode'
        : 'none';
    final header = headersMicros != null && headersMicros <= elapsedMicros
        ? micros(headersMicros)
        : 'none';
    try {
      debugPrintSynchronously(
        '[CitizenHttp] stage=$safeStage http=$status '
        'headers_us=$header total_us=${micros(elapsedMicros)} phase=$safePhase',
      );
    } on Object {
      // 出口故障不得改变原HTTP结果、原异常或流的生命周期。 / Exit failure shall not change the original HTTP result, original anomaly or flow lifecycle.
    }
  }

  /// 资料接收只报告闭集结果及版本，供真机核对保留/落盘事实。 / The data reception only reports the closed set results and versions for the real machine to check the retention/falling facts.
  static void profileLoadResult({
    required String state,
    int? localVersion,
    required int remoteVersion,
  }) {
    const states = {
      'updated',
      'unchanged',
      'remoteMissing',
      'remoteOlder',
      'saveFailed',
    };
    String version(int? value) =>
        value != null && value >= 0 && value <= 9007199254740991
        ? '$value'
        : 'none';
    try {
      debugPrintSynchronously(
        '[CitizenProfileRead] state=${states.contains(state) ? state : 'other'} '
        'local_version=${version(localVersion)} remote_version=${version(remoteVersion)}',
      );
    } on Object {
      // 观察出口不得改变资料选择或事务结果。 / The observation exit shall not change the data selection or transaction results.
    }
  }

  /// 身份同步只记录固定阶段、耗时及错误枚举，不含账户、CID或异常原文。 / Identity synchronization only records fixed stages, time consumption and error enumerations, excluding accounts, CID or abnormal original text.
  static void identitySync({
    required String stage,
    required Duration elapsed,
    Object? error,
  }) {
    final reason = error == null
        ? 'none'
        : switch (error) {
            CitizenSdkException() => 'sdk_${error.code.name}',
            StateError() => 'state',
            FormatException() => 'format',
            TimeoutException() => 'timeout',
            _ => 'other',
          };
    debugPrintSynchronously(
      '[Identity] stage=${stage == 'read' ? 'read' : 'sync'} '
      'state=${error == null ? 'ready' : 'failed'} elapsed_ms=${elapsed.inMilliseconds} code=$reason',
    );
  }

  /// 主页加载诊断只输出固定原因、资料版本和标准调用栈位置，不输出资料正文或凭据。 / The home page loading diagnosis only outputs fixed reasons, data versions and standard call stack locations, and does not output data body or credentials.
  static void profileLoadFailure({
    required String stage,
    required Object error,
    required StackTrace stackTrace,
    int? localVersion,
    int? remoteVersion,
  }) {
    const stages = {
      'access',
      'local_read',
      'session',
      'remote_profile',
      'cache_write',
      'cache_version',
      'display',
    };
    const reasons = {
      '旧资料不能覆盖较新的本地版本': 'profile_version_regression',
      '本地资料归属重复': 'duplicate_profile_owner',
      '资料恢复事实已变化': 'profile_update_changed',
      '资料媒体与当前资料归属不一致': 'profile_media_owner_mismatch',
      '用户主页响应缺少关系、内容分类统计或互关状态': 'profile_response_fields',
    };
    final type = switch (error) {
      StateError() => 'StateError',
      FormatException() => 'FormatException',
      TypeError() => 'TypeError',
      TimeoutException() => 'TimeoutException',
      PlatformException() => 'PlatformException',
      CitizenSdkException() => 'CitizenSdkException',
      _ => 'other',
    };
    final message = switch (error) {
      StateError() => error.message,
      FormatException() => error.message,
      _ => null,
    };
    String version(int? value) =>
        value != null && value >= 0 && value <= 9007199254740991
        ? '$value'
        : 'none';
    try {
      debugPrintSynchronously(
        '[CitizenProfile] stage=${stages.contains(stage) ? stage : 'other'} '
        'type=$type reason=${reasons[message] ?? 'other'} '
        'local_version=${version(localVersion)} remote_version=${version(remoteVersion)}',
      );
      // 只提取标准Dart包位置；未知栈文本不回显，避免自定义异常携带业务数据。 / Only extract the standard Dart package position; unknown stack text is not displayed to avoid custom abnormal carrying business data.
      final location = RegExp(r'package:([A-Za-z0-9_./-]+):(\d+)(?::(\d+))?');
      final address = RegExp(
        r'^#\d+\s+abs\s+([0-9a-fA-F]+)\s+virt\s+([0-9a-fA-F]+)',
      );
      var index = 0;
      for (final line in stackTrace.toString().split('\n').take(32)) {
        final source = location.firstMatch(line);
        final native = address.firstMatch(line);
        if (source != null) {
          debugPrintSynchronously(
            '[CitizenProfileStack] frame=${index++} ${source.group(0)}',
          );
        } else if (native != null) {
          debugPrintSynchronously(
            '[CitizenProfileStack] frame=${index++} abs=${native.group(1)} virt=${native.group(2)}',
          );
        }
      }
    } on Object {
      // 诊断失败不能替换原异常或改变页面状态。 / Diagnostic failure cannot replace the original abnormality or change the page status.
    }
  }

  /// 提案读取只报告固定阶段和类别；不得读取异常原文或改变调用方的异常。 / Proposal reading only reports fixed stages and categories; it is not allowed to read the abnormal original text or change the abnormality of the caller.
  static void proposalFailure({required String stage, required Object error}) {
    final code = switch (error) {
      CitizenSdkException() => 'sdk_${error.code.name}',
      FormatException() => 'format',
      TypeError() => 'type',
      StateError() => 'state',
      _ => 'other',
    };
    failure(stage: stage, code: code);
  }

  /// 原提案首批/刷新仅输出闭集状态；不接收代次、身份、提案或异常内容。 / The first batch/refresh of the original proposal only outputs the closed set status; it does not receive the generation, identity, proposal or abnormal content.
  static void proposalRead({required String state}) {
    const states = {'waiting', 'started', 'empty', 'nonempty'};
    final safeState = states.contains(state) ? state : 'other';
    try {
      debugPrintSynchronously(
        '[CitizenRead] stage=proposal_first state=$safeState',
      );
    } on Object {
      // 完成回执出口失败不得改变真实读取结果。 / Failure to complete the receipt export shall not change the real reading result.
    }
  }

  /// 充值只接受精确字段和固定阶段；URI、会话及异常内容不能进入日志门面。 / Recharge only accepts precise fields and fixed stages; URI, session and abnormal content cannot enter the log facade.
  /// Release也可输出闭集行，不启用自由文本或诊断文件；出口失败不影响连接。 / Release can also output closed set lines without enabling free text or diagnostic files; export failure does not affect the connection.
  /// 付款只记录闭集阶段和错误类别，不输出钱包资料、交易或异常正文。 / Payment only records the closed set stage and error category, and does not output wallet information, transactions or abnormal body.
  static bool topupFailure(
    Object? step,
    Object? error, {
    Object? rpcCode,
    Object? detail,
  }) {
    if (!const {'create_order', 'submitted'}.contains(step) ||
        !const {
          'other',
          'user_rejected',
          'payment_failed',
          'wallet_unauthorized',
        }.contains(error)) {
      return false;
    }
    if (rpcCode != null &&
        (rpcCode is! int ||
            !const {
              4001,
              4100,
              4200,
              4900,
              4901,
              4902,
              -32601,
              -32602,
              -32603,
              -32000,
              -32001,
              -32002,
              -32003,
              -32004,
              -32005,
              -32006,
            }.contains(rpcCode))) {
      return false;
    }
    if (detail != null &&
        !const {'wallet_timeout', 'receipt_invalid'}.contains(detail)) {
      return false;
    }
    try {
      debugPrintSynchronously(
        '[CitizenTopup] stage=failure step=$step error=$error rpc=${rpcCode ?? 'none'} detail=${detail ?? 'none'}',
      );
    } on Object {
      /* 日志故障不改变付款结果。 / Log failure does not change the payment result. */
    }
    return true;
  }

  /// 只记录本地组件就绪阶段，不能接收文档地址、nonce或异常正文。 / Only record the local component readiness stage, and cannot receive document addresses, nonce or abnormal text.
  static bool topupReadiness(Object? state) {
    if (!const {
      'loading',
      'loaded',
      'script_ready',
      'ready',
      'failed',
      'timeout',
    }.contains(state)) {
      return false;
    }
    try {
      debugPrintSynchronously('[CitizenTopup] stage=document state=$state');
    } on Object {
      /* 诊断不改变业务。 / Diagnosis does not change the business. */
    }
    return true;
  }

  /// 签名建单只记录固定阶段与SDK公开错误枚举，不接收签名、账户或异常正文。 / The signature order only records the list of fixed stages and SDK public errors, and does not receive signatures, accounts or abnormal text.
  static bool topupOrder(Object? state, {Object? sdkCode}) {
    if (!const {'signing', 'signed', 'saved', 'failed'}.contains(state) ||
        sdkCode != null && sdkCode is! CitizenSdkErrorCode) {
      return false;
    }
    final code = sdkCode is CitizenSdkErrorCode ? sdkCode.name : 'none';
    try {
      debugPrintSynchronously(
        '[CitizenTopup] stage=order state=$state sdk=$code',
      );
    } on Object {
      /* 诊断不改变业务。 / Diagnosis does not change the business. */
    }
    return true;
  }

  /// 仅表示固定SDK、桥接或系统阶段；不改变订单，不接收动态内容。 / It only indicates the fixed SDK, bridge or system stage; do not change the order and do not receive dynamic content.
  static bool topupPhase(Object? state) {
    if (!const {
      'connect_requested',
      'connect_ready',
      'connect_resolved',
      'connect_expired',
      'ios_hold_ready',
      'ios_hold_unavailable',
      'ios_hold_expired',
      'ios_app_background',
      'ios_scene_active',
      'ios_cancel_background',
      'ios_cancel_not_background',
      'android_hold_unavailable',
      'session_reused',
      'transaction_requested',
      'result_received',
      'bridge_received',
      'bridge_verified',
      'bridge_untrusted',
      'reply_requested',
      'reply_completed',
      'reply_untrusted',
      'link_requested',
      'link_delivered',
      'link_inactive',
      'link_urlInvalid',
      'link_parameterInvalid',
      'link_systemRejected',
      'link_systemError',
      'app_inactive',
      'app_active',
    }.contains(state)) {
      return false;
    }
    try {
      if (Platform.isIOS) {
        // iOS新版工具不再读取Flutter的旧syslog；只交付闭集阶段到原生OSLog。 / The new version of the iOS tool no longer reads the old syslog of Flutter; only delivers the closed set stage to the native OSLog.
        unawaited(
          const MethodChannel(
            'citizenapp/metamask',
          ).invokeMethod<void>('phase', state).catchError((Object _) {}),
        );
      } else {
        debugPrintSynchronously('[CitizenTopup] stage=payment state=$state');
      }
    } on Object {
      /* 诊断不改变付款结果。 / The diagnosis does not change the payment result. */
    }
    return true;
  }

  /// 调试日志。签名与 debugPrint 兼容（String? + wrapWidth），既有调用点可原样迁移。 / Debugging log. Signature is compatible with debugPrint (String? + wrapWidth), existing call points can be migrated as they are.
  static void d(String? message, {int? wrapWidth}) {
    if (!diagnosticsEnabled) return;
    debugPrint(message, wrapWidth: wrapWidth);
    if (message != null) _appendDiag(message);
  }

  // 串行追加,避免并发写交错;首次解析目录失败(如单测无平台通道)后永久空操作。 / Append serially to prevent interleaved concurrent writes; after the first directory-resolution failure, such as a unit test without platform channels, permanently become a no-op.
  static void _appendDiag(String message) {
    // 单测无平台通道(path_provider 不可用),直接跳过文件写。 / There is no platform channel for single test (path_provider is not available), and the file writing is directly skipped.
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    _tail = _tail.then((_) async {
      try {
        if (!_diagResolved) {
          _diagResolved = true;
          final dir = await getApplicationSupportDirectory();
          _diagFile = File('${dir.path}/citizenapp_diag.log');
        }
        final f = _diagFile;
        if (f == null) return;
        await f.writeAsString(
          '${DateTime.now().toIso8601String()} $message\n',
          mode: FileMode.append,
        );
      } on Object {
        // 诊断日志失败绝不影响业务 / The failure of the diagnostic log will never affect the business.
      }
    });
  }
}
