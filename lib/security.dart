// 管理应用锁、PIN、安全模式、设备数据擦除和首次权限申请。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:citizen_chat/chat.dart';
import 'package:citizen_storage/chat.dart' show ChatIsar;
import 'package:citizen_wallet/offbank_rpc.dart' show OffbankBalances;
import 'package:citizen_square/draft.dart';
import 'package:citizen_storage/social.dart';
import 'package:citizen_storage/user.dart' as user_store show Setting;
import 'package:citizen_storage/user.dart';
import 'package:citizen_system/sdk.dart';
import 'package:citizen_system/security.dart';
import 'package:citizen_system/theme.dart';
import 'package:citizen_user/user.dart'
    show AccountSecurityService, CitizenProfileMediaCache;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:language/language.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/pbkdf2.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 管理PIN校验、应用锁和防共匪密码触发的全量持久擦除。 / Manage the full amount of persistent erasure of PIN verification, application lock and anti-communist password trigger.

/// 全量本机数据擦除没有完整成功。 / The full local data erasing is not completely successful.
///
/// [failures] 会保留每个失败数据域，调用方不得把部分擦除当成成功退出。 / [Failures] will retain each failed data domain, and the caller shall not regard partial erasure as a successful exit.
class AppDataWipeException implements Exception {
  AppDataWipeException(List<String> failures)
    : failures = List<String>.unmodifiable(failures);

  final List<String> failures;

  @override
  String toString() => 'AppDataWipeException(${failures.join('; ')})';
}

/// PIN 验证的显式终态，避免把“已擦除”误当成普通密码错误继续操作。 / The explicit final state of PIN verification avoids the mistake of "erased" as a normal password error to continue the operation.
enum AppPinVerificationResult {
  verified,
  duressMode,
  rejected,
  locked,
  dataWiped,
}

/// `main()` 在任何业务运行时初始化前的持久擦除预检结果。 / `main()` persistent erasure pre-check results before initialization at any business runtime.
enum AppDataWipeStartupResult {
  ready,
  dataWiped,
  retryRequired,
  preflightBlocked,
}

/// 应用锁（6 位 PIN）服务。 / Application lock (6-digit PIN) service.
///
/// 普通 PIN 以 10 万次、`duress_mode` PIN 以 1 万次 / Use 100,000 derivation iterations for ordinary PINs and 10,000 for duress_mode PINs,
/// PBKDF2-HMAC-SHA256(pin + salt) 形式存储在系统保护记录中。 / PBKDF2-HMAC-SHA256(pin + salt) is stored in the system protection record.
/// 连续 5 次验证错误锁定 24 小时，累计 3 次锁定则清空全部应用数据。 / Five consecutive incorrect attempts lock the app for 24 hours; after three cumulative lockouts, erase all application data.
class AppLockService {
  /// 普通应用锁与公民钱包统一使用 10 万次派生。 / Use 100,000 derivation iterations for the ordinary app lock, matching CitizenWallet.
  static const int appLockPinHashIterations = 100000;

  /// 防共匪密码与公民钱包统一使用 1 万次派生。 / Use 10,000 derivation iterations for the duress PIN, matching CitizenWallet.
  static const int duressModePinHashIterations = 10000;
  static const String _keyPinHash = 'pin_hash';
  static const String _keyPinSalt = 'pin_salt';
  static const String _keyFailCount = 'pin_fail_count';
  static const String _keyLockUntil = 'pin_lock_until';
  static const String _keyLockCount = 'pin_lock_count';
  static const String _keyDuressModePinHash = 'duress_mode_pin_hash';
  static const String _keyDuressModePinSalt = 'duress_mode_pin_salt';
  static const String _keyDuressModeEnabled = 'duress_mode_enabled';

  static const int maxFailAttempts = 5;
  static const int maxLockCount = 3;
  static const Duration lockDuration = Duration(hours: 24);
  static const Duration _wipeStepTimeout = Duration(seconds: 6);
  static Future<AppPinVerificationResult> Function(String)?
  _debugVerifyPinForTest;
  static Future<bool> Function()? _debugIsLockedForTest;
  static Future<void> Function()? _debugRemovePinForTest;
  static Future<void> Function()? _debugWipeAllDataForTest;
  static Future<void> Function()? _debugLatchPersistentWipeForTest;
  static bool _walletHardwareSecretsDeletedInProcess = false;

  /// Widget 测试只注入 PIN 终态，非 `flutter test` 进程一律拒绝。 / The Widget test only injects the PIN terminal state, and all non-`flutter test" processes are rejected.
  @visibleForTesting
  static void debugConfigureForTest({
    Future<AppPinVerificationResult> Function(String)? verifyPin,
    Future<bool> Function()? isLocked,
    Future<void> Function()? removePin,
    Future<void> Function()? wipeAllData,
    Future<void> Function()? latchPersistentWipe,
  }) {
    _requireFlutterTest();
    _debugVerifyPinForTest = verifyPin;
    _debugIsLockedForTest = isLocked;
    _debugRemovePinForTest = removePin;
    _debugWipeAllDataForTest = wipeAllData;
    _debugLatchPersistentWipeForTest = latchPersistentWipe;
  }

  @visibleForTesting
  static void debugResetForTest() {
    _requireFlutterTest();
    _debugVerifyPinForTest = null;
    _debugIsLockedForTest = null;
    _debugRemovePinForTest = null;
    _debugWipeAllDataForTest = null;
    _debugLatchPersistentWipeForTest = null;
    _walletHardwareSecretsDeletedInProcess = false;
  }

  // PIN 管理 / PIN management
  /// 设置 6 位 PIN。 / Set a 6-digit PIN.
  static Future<void> setPin(String pin) async {
    _requireSixDigitPin(pin);
    final salt = _generateSalt();
    final hash = await _hash(pin, salt, iterations: appLockPinHashIterations);
    await SystemProtectedRecordStore.lock.write(_keyPinSalt, salt);
    await SystemProtectedRecordStore.lock.write(_keyPinHash, hash);
    // 重置错误计数 / Reset the error count
    await SystemProtectedRecordStore.lock.write(_keyFailCount, '0');
    await SystemProtectedRecordStore.lock.delete(_keyLockUntil);
    await SystemProtectedRecordStore.lock.write(_keyLockCount, '0');
  }

  /// 验证 PIN。 / Verify the PIN.
  ///
  /// 返回可区分验证通过、密码错误、24h 锁定和数据已擦除的终态。 / Returns the final state that can distinguish between verification pass, password error, 24h pinned and data erased.
  /// 错误达到 [maxFailAttempts] 次时自动触发 24h 锁定。 / When the error reaches [maxFailAttempts], it will automatically trigger 24h pinned.
  /// 锁定达到 [maxLockCount] 次时调用 [wipeAllData] 清空数据。 / Call [wipeAllData] to clear the data when pinned reaches [maxLockCount] times.
  static Future<AppPinVerificationResult> verifyPin(
    String pin, {
    required CitizenSdk? wallet,
    required AccountSecurityService? accountSecurity,
  }) async {
    final debugVerify = _debugVerifyPinForTest;
    if (debugVerify != null) {
      _requireFlutterTest();
      return debugVerify(pin);
    }
    // 锁定中不允许验证 / Verification is not allowed in pinned
    if (await isLocked()) return AppPinVerificationResult.locked;

    final normalHash = await SystemProtectedRecordStore.lock.read(_keyPinHash);
    final normalSalt = await SystemProtectedRecordStore.lock.read(_keyPinSalt);
    if (normalHash == null || normalSalt == null) {
      return AppPinVerificationResult.rejected;
    }

    // 普通密码是高频路径，一次派生即可进入；未命中时才继续识别防共匪密码。 / The ordinary password is a high-frequency path, which can be entered once derived; only when it is not hit will it continue to identify the anti-communit bandit password.
    final inputNormalHash = await _hash(
      pin,
      normalSalt,
      iterations: appLockPinHashIterations,
    );
    if (inputNormalHash == normalHash) {
      await SystemProtectedRecordStore.lock.write(_keyFailCount, '0');
      return AppPinVerificationResult.verified;
    }

    // 防共匪密码命中时不改动普通密码错误计数。 / When the anti-communit password is hit, the ordinary password error count will not be changed.
    if (await _matchesDuressModePin(pin)) {
      return AppPinVerificationResult.duressMode;
    }
    return _recordRejectedPin(wallet, accountSecurity);
  }

  /// 只验证普通应用锁密码，供关闭应用锁使用；该入口永不触发防共匪模式。 / Only verify the ordinary application lock password for turning off the application lock; the entrance will never trigger the anti-communit bandit mode.
  static Future<AppPinVerificationResult> verifyNormalPin(
    String pin, {
    required CitizenSdk? wallet,
    required AccountSecurityService? accountSecurity,
  }) async {
    final debugVerify = _debugVerifyPinForTest;
    if (debugVerify != null) {
      _requireFlutterTest();
      return debugVerify(pin);
    }
    if (await isLocked()) return AppPinVerificationResult.locked;
    return _verifyNormalPin(
      pin,
      wallet: wallet,
      accountSecurity: accountSecurity,
    );
  }

  static Future<AppPinVerificationResult> _verifyNormalPin(
    String pin, {
    required CitizenSdk? wallet,
    required AccountSecurityService? accountSecurity,
  }) async {
    final storedHash = await SystemProtectedRecordStore.lock.read(_keyPinHash);
    final storedSalt = await SystemProtectedRecordStore.lock.read(_keyPinSalt);
    if (storedHash == null || storedSalt == null) {
      return AppPinVerificationResult.rejected;
    }

    final inputHash = await _hash(
      pin,
      storedSalt,
      iterations: appLockPinHashIterations,
    );
    if (inputHash == storedHash) {
      // 验证成功，重置错误计数 / Verification successful, reset the error count
      await SystemProtectedRecordStore.lock.write(_keyFailCount, '0');
      return AppPinVerificationResult.verified;
    }

    return _recordRejectedPin(wallet, accountSecurity);
  }

  static Future<AppPinVerificationResult> _recordRejectedPin(
    CitizenSdk? wallet,
    AccountSecurityService? accountSecurity,
  ) async {
    // 两类密码均未命中后，才累计一次普通应用锁错误。 / After both types of passwords are not hit, only one ordinary application lock error has been accumulated.
    final failCount = await _readInt(_keyFailCount) + 1;
    await SystemProtectedRecordStore.lock.write(
      _keyFailCount,
      failCount.toString(),
    );

    if (failCount >= maxFailAttempts) {
      final lockCount = await _readInt(_keyLockCount) + 1;
      await SystemProtectedRecordStore.lock.write(
        _keyLockCount,
        lockCount.toString(),
      );
      await SystemProtectedRecordStore.lock.write(_keyFailCount, '0');

      if (lockCount >= maxLockCount) {
        await wipeAllData(wallet: wallet, accountSecurity: accountSecurity);
        return AppPinVerificationResult.dataWiped;
      }

      // 锁定 24 小时 / Pinned 24 hours
      final lockUntil = DateTime.now().add(lockDuration).millisecondsSinceEpoch;
      await SystemProtectedRecordStore.lock.write(
        _keyLockUntil,
        lockUntil.toString(),
      );
      return AppPinVerificationResult.locked;
    }

    return AppPinVerificationResult.rejected;
  }

  /// 关闭应用锁（验证后调用）。 / Turn off the application lock (call after verification).
  static Future<void> removePin() async {
    final debugRemove = _debugRemovePinForTest;
    if (debugRemove != null) {
      _requireFlutterTest();
      return debugRemove();
    }
    await SystemProtectedRecordStore.lock.delete(_keyPinHash);
    await SystemProtectedRecordStore.lock.delete(_keyPinSalt);
    await SystemProtectedRecordStore.lock.delete(_keyFailCount);
    await SystemProtectedRecordStore.lock.delete(_keyLockUntil);
    await SystemProtectedRecordStore.lock.delete(_keyLockCount);
    await removeDuressMode();
  }

  /// 设置独立的 6 位防共匪密码。与普通应用锁密码相同则拒绝保存。 / Set an independent 6-digit anti-communist bandit password. If the password is the same as the ordinary application lock, it will be refused to save.
  static Future<bool> setDuressModePin(String pin) async {
    _requireSixDigitPin(pin);
    final normalHash = await SystemProtectedRecordStore.lock.read(_keyPinHash);
    final normalSalt = await SystemProtectedRecordStore.lock.read(_keyPinSalt);
    if (normalHash == null || normalSalt == null) return false;
    if (await _hash(pin, normalSalt, iterations: appLockPinHashIterations) ==
        normalHash) {
      return false;
    }

    final salt = _generateSalt();
    await SystemProtectedRecordStore.lock.write(_keyDuressModePinSalt, salt);
    await SystemProtectedRecordStore.lock.write(
      _keyDuressModePinHash,
      await _hash(pin, salt, iterations: duressModePinHashIterations),
    );
    await SystemProtectedRecordStore.lock.write(_keyDuressModeEnabled, 'true');
    return isDuressModeEnabled();
  }

  /// 防共匪模式只有在普通应用锁存在且三项状态完整时才视为开启。 / The anti-communist bandit mode is only considered to be turned on when the ordinary application lock exists and the three states are complete.
  static Future<bool> isDuressModeEnabled() async {
    if (!await isPinSet()) return false;
    final enabled = await SystemProtectedRecordStore.lock.read(
      _keyDuressModeEnabled,
    );
    final hash = await SystemProtectedRecordStore.lock.read(
      _keyDuressModePinHash,
    );
    final salt = await SystemProtectedRecordStore.lock.read(
      _keyDuressModePinSalt,
    );
    return enabled == 'true' &&
        hash != null &&
        hash.isNotEmpty &&
        salt != null &&
        salt.isNotEmpty;
  }

  static Future<void> removeDuressMode() async {
    await SystemProtectedRecordStore.lock.delete(_keyDuressModePinHash);
    await SystemProtectedRecordStore.lock.delete(_keyDuressModePinSalt);
    await SystemProtectedRecordStore.lock.delete(_keyDuressModeEnabled);
  }

  static Future<bool> _matchesDuressModePin(String pin) async {
    final enabled = await SystemProtectedRecordStore.lock.read(
      _keyDuressModeEnabled,
    );
    if (enabled != 'true') return false;
    final hash = await SystemProtectedRecordStore.lock.read(
      _keyDuressModePinHash,
    );
    final salt = await SystemProtectedRecordStore.lock.read(
      _keyDuressModePinSalt,
    );
    return hash != null &&
        salt != null &&
        await _hash(pin, salt, iterations: duressModePinHashIterations) == hash;
  }

  /// 是否已设置 PIN。 / Whether the PIN has been set.
  static Future<bool> isPinSet() async {
    final hash = await SystemProtectedRecordStore.lock.read(_keyPinHash);
    return hash != null && hash.isNotEmpty;
  }

  // 锁定状态 / Pinned status
  /// 当前是否处于 24h 锁定期。 / Whether it is currently in the 24h pinned period.
  static Future<bool> isLocked() async {
    final debugLocked = _debugIsLockedForTest;
    if (debugLocked != null) {
      _requireFlutterTest();
      return debugLocked();
    }
    final lockUntilStr = await SystemProtectedRecordStore.lock.read(
      _keyLockUntil,
    );
    if (lockUntilStr == null) return false;
    final lockUntil = int.tryParse(lockUntilStr);
    if (lockUntil == null) return false;
    return DateTime.now().millisecondsSinceEpoch < lockUntil;
  }

  /// 剩余锁定秒数（未锁定返回 0）。 / The remaining pinned seconds (return 0 if not pinned).
  static Future<int> getRemainingLockSeconds() async {
    final lockUntilStr = await SystemProtectedRecordStore.lock.read(
      _keyLockUntil,
    );
    if (lockUntilStr == null) return 0;
    final lockUntil = int.tryParse(lockUntilStr);
    if (lockUntil == null) return 0;
    final remaining = lockUntil - DateTime.now().millisecondsSinceEpoch;
    return remaining > 0 ? remaining ~/ 1000 : 0;
  }

  /// 当前连续错误次数。 / The number of consecutive errors at present.
  static Future<int> getFailCount() async => _readInt(_keyFailCount);

  /// 当前累计锁定次数。 / The current cumulative number of pinned.
  static Future<int> getLockCount() async => _readInt(_keyLockCount);

  /// 新进程只有在无 marker，或上一进程已完整擦除后才允许启动。 / The new process is only allowed to start if there is no marker, or the previous process has been completely erased.
  ///
  /// pending 会无 PIN 重试全量擦除；无论重试成功还是失败，当前 / Pending will be completely erased without PIN retry; whether the retry is successful or unsuccessful, the current
  /// 进程都只能显示擦除终态并退出，不得继续构造 ChatRuntime。 / The process can only display the erasure end state and exit, and cannot continue to construct ChatRuntime.
  static Future<AppDataWipeStartupResult> recoverPersistentWipeAtStartup({
    required CitizenSdk? wallet,
    required AccountSecurityService? accountSecurity,
    Future<void> Function()? debugDeleteCitizenSdkWallet,
    Future<void> Function()? debugDeleteProtectedRecords,
    Future<void> Function()? debugClearSharedPreferences,
    Future<Directory> Function()? debugChatDocumentsDirectoryProvider,
  }) async {
    if (debugDeleteProtectedRecords != null ||
        debugClearSharedPreferences != null ||
        debugChatDocumentsDirectoryProvider != null) {
      _requireFlutterTest();
    }
    try {
      // 普通启动只验证擦除门闩；没有 marker 时不得等待正常 Chat 后台收件， / Normal startup only verifies and erases the lat; when there is no marker, you can't wait for the normal Chat background to receive the package.
      // 否则 FCM/APNs 唤醒与用户冷启动重叠会被误判成数据安全故障。 / Otherwise, the overlap between FCM/APNs wake-up and the user's cold start will be misjudged as a data security failure.
      final initialState = await ChatRuntime.readPersistentAppDataWipeState(
        documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
      );
      if (initialState == ChatPersistentWipeState.none) {
        return AppDataWipeStartupResult.ready;
      }
      return await ChatRuntime.runStartupPreflight(
        // barrier 覆盖 CID artifact 清理、wipe marker 判定与完整恢复，不能在 / Barrier covers CID artifact cleaning, wipe marker judgment and complete recovery, cannot be in
        // 中间释放后让后台 isolate 插入新 lease。 / After releasing in the middle, let the background isolate insert a new lease.
        operation: () async {
          final state = await ChatRuntime.readPersistentAppDataWipeState(
            documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
          );
          switch (state) {
            case ChatPersistentWipeState.none:
              return AppDataWipeStartupResult.ready;
            case ChatPersistentWipeState.complete:
              try {
                await ChatRuntime.clearCompletedPersistentAppDataWipe(
                  documentsDirectoryProvider:
                      debugChatDocumentsDirectoryProvider,
                );
                return AppDataWipeStartupResult.ready;
              } catch (_) {
                debugPrint('wipe_preflight:complete_cleanup_failed');
                return AppDataWipeStartupResult.preflightBlocked;
              }
            case ChatPersistentWipeState.pending:
              try {
                await wipeAllData(
                  wallet: wallet,
                  accountSecurity: accountSecurity,
                  debugDeleteCitizenSdkWallet: debugDeleteCitizenSdkWallet,
                  debugDeleteProtectedRecords: debugDeleteProtectedRecords,
                  debugClearSharedPreferences: debugClearSharedPreferences,
                  debugChatDocumentsDirectoryProvider:
                      debugChatDocumentsDirectoryProvider,
                );
                return AppDataWipeStartupResult.dataWiped;
              } catch (_) {
                return AppDataWipeStartupResult.retryRequired;
              }
          }
        },
        documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
      );
    } catch (error) {
      // 无法读取 marker 不等于已经开始过 wipe：普通启动绝不得 / Unable to read marker does not mean that wipe has already started: ordinary startup must not
      // 因路径/文件系统故障擅自删数据，只能 fail-closed 并退出重试。 / If the data is deleted without permission due to the failure of the path/file system, you can only fail-closed and exit and try again.
      debugPrint('wipe_preflight:blocked:${error.runtimeType}');
      return AppDataWipeStartupResult.preflightBlocked;
    }
  }

  /// 在退出前先把跨重启擦除意图落盘；未成功落盘时调用方不得退出。 / Before exiting, the cross-restart erases the intention to drop the disk; if the disk is not successful, the caller shall not exit.
  static Future<void> latchPersistentWipe({
    Future<Directory> Function()? debugChatDocumentsDirectoryProvider,
  }) {
    final debugLatch = _debugLatchPersistentWipeForTest;
    if (debugLatch != null) {
      _requireFlutterTest();
      if (debugChatDocumentsDirectoryProvider != null) {
        throw StateError('禁止同时使用两组 AppLock 测试注入');
      }
      return debugLatch();
    }
    if (debugChatDocumentsDirectoryProvider != null) _requireFlutterTest();
    return ChatRuntime.beginPersistentAppDataWipe(
      documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
    ).timeout(_wipeStepTimeout);
  }

  // 数据清空 / Clear the data
  /// 清空全部应用数据：各业务 Isar DB、Chat 文件树、系统保护记录与偏好设置。 / Empty all application data: Isar DB, Chat file tree, system protection records and preferences for each business.
  ///
  /// 第一阶段先同步终止 ChatRuntime 与各业务 Isar 生产者，并有界等待其收口； / In the first stage, synchronously stop ChatRuntime and all business Isar producers, then wait for them to finish within a bounded time;
  /// 第二阶段才最终清理系统保护记录与 SharedPreferences。任一域失败 / In the second stage, the system protection records and SharedPreferences were finally cleaned up. Failure of any domain
  /// 也不会阻止后续域尝试，但绝不返回成功。Chat 文件域只允许删除 / It will not prevent subsequent domain attempts, but it will never return to success. Only deletion is allowed in the Chat file domain.
  /// SDK系统保护域内的 `chat/` 子树，跨 isolate marker 保留到进程退出。 / The SDK system protects the `chat/` subtree in the domain, and the cross-isolate marker is kept until the process exits.
  /// 全部尝试结束后通过 [AppDataWipeException] 聚合暴露失败。 / After all attempts, the aggregate exposure failed through [AppDataWipeException].
  static Future<void> wipeAllData({
    required CitizenSdk? wallet,
    required AccountSecurityService? accountSecurity,
    Future<void> Function()? debugDeleteCitizenSdkWallet,
    Future<void> Function()? debugDeleteProtectedRecords,
    Future<void> Function()? debugClearSharedPreferences,
    Future<Directory> Function()? debugChatDocumentsDirectoryProvider,
  }) async {
    final debugWipe = _debugWipeAllDataForTest;
    if (debugWipe != null) {
      _requireFlutterTest();
      if (debugDeleteProtectedRecords != null ||
          debugClearSharedPreferences != null ||
          debugChatDocumentsDirectoryProvider != null) {
        throw StateError('禁止同时使用两组 AppLock 测试注入');
      }
      return debugWipe();
    }
    if (debugDeleteProtectedRecords != null ||
        debugClearSharedPreferences != null ||
        debugChatDocumentsDirectoryProvider != null) {
      _requireFlutterTest();
    }
    final failures = <String>[];
    final deleteProtectedRecords =
        debugDeleteProtectedRecords ?? _deleteAndVerifyProtectedRecords;
    final clearSharedPreferences =
        debugClearSharedPreferences ?? _clearAndVerifySharedPreferences;

    var persistentGateReady = false;
    Object? persistentGateError;
    try {
      await ChatRuntime.beginPersistentAppDataWipe(
        documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
      ).timeout(_wipeStepTimeout);
      persistentGateReady = true;
    } catch (error) {
      persistentGateError = error;
    }

    // 先关闭可能继续写入秘密的 Chat 生产者，再按“硬件密钥 -> 通用安全存储 -> / First turn off the Chat producer who may continue to write the secret, and then press "Hardware Key -> Universal Security Storage ->
    // 数据库和文件”执行。libmdbx 的进程级实例注册表不保证多个不同 schema 同时 / Database and file" execution. The process-level instance registry of libmdbx does not guarantee multiple different schemas at the same time
    // cold-open/delete，因此各业务域仍逐项处理并准确归因失败。 / Cold-open/delete, so each business domain is still processed item by item and accurately attributed failure.
    await _attemptWipe(
      'ChatFiles',
      () => ChatRuntime.closeAndDeleteLocalFiles(
        documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
      ),
      failures,
    );
    var walletSecretsDeleted = _walletHardwareSecretsDeletedInProcess;
    if (!walletSecretsDeleted) {
      final walletFailureCountBefore = failures.length;
      await _attemptWipe('CitizenSdk', () async {
        final debugDelete = debugDeleteCitizenSdkWallet;
        if (debugDelete != null) {
          _requireFlutterTest();
          await debugDelete();
          return;
        }
        final sdkWallet = wallet;
        final security = accountSecurity;
        if (sdkWallet == null || security == null) {
          throw StateError('CitizenSDK 钱包擦除依赖未提供');
        }
        await _wipeCitizenSdkWallet(sdkWallet, security);
      }, failures);
      walletSecretsDeleted = failures.length == walletFailureCountBefore;
      if (walletSecretsDeleted) {
        _walletHardwareSecretsDeletedInProcess = true;
      }
    }
    // begin 调用超时不代表原子 marker 没有完成落盘；读取持久态后再决定是否允许 / A timed-out begin call does not prove that the atomic marker was not persisted; read durable state before deciding whether to allow
    // 删除平台安全存储，避免把一次迟到的成功错误降级成跳过密钥清理。 / Delete the platform security storage to avoid downgrading a late success error to skip the key cleaning.
    if (!persistentGateReady) {
      try {
        final state = await ChatRuntime.readPersistentAppDataWipeState(
          documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
        ).timeout(_wipeStepTimeout);
        persistentGateReady = state != ChatPersistentWipeState.none;
      } catch (error) {
        persistentGateError ??= error;
      }
    }
    if (persistentGateReady && walletSecretsDeleted) {
      await _attemptWipe('ProtectedRecords', deleteProtectedRecords, failures);
    } else if (!persistentGateReady) {
      failures.add('持久擦除门闩：${persistentGateError ?? '未能落盘'}');
      failures.add('ProtectedRecords：持久擦除门闩未就绪，已安全跳过');
    } else {
      failures.add('ProtectedRecords：硬件密钥未全部确认删除，已安全保留重试索引');
    }
    if (walletSecretsDeleted) {
      await _attemptWipe('UserIsar', () {
        OffbankBalances.instance.invalidateAll();
        return UserIsar.instance.closeAndDeleteFromDisk();
      }, failures);
    } else {
      failures.add('UserIsar：硬件密钥未全部确认删除，已安全保留重试索引');
    }
    await _attemptWipe(
      'ChatIsar',
      ChatIsar.instance.closeAndDeleteFromDisk,
      failures,
    );
    await _attemptWipe(
      'SocialIsar',
      SocialIsar.instance.closeAndDeleteFromDisk,
      failures,
    );
    await _attemptWipe(
      'UserProfileFiles',
      CitizenProfileMediaCache(
        // 测试复用同一临时根目录，避免调用未注册的平台 path_provider；生产为 null / Test and reuse the same temporary root directory to avoid calling the unregistered platform path_provider; production is null
        // 时分别清理旧 Application Support/user/profile_media 与临时展示目录；字节已由 UserIsar 擦除。 / Clean up the old Application Support/user/profile_media and the temporary display directory respectively; the bytes have been erased by UserIsar.
        supportDirectoryProvider: debugChatDocumentsDirectoryProvider,
      ).closeAndDeleteAll,
      failures,
    );
    await _attemptWipe(
      'SocialFiles',
      () => ComposeDraftMedia.closeAndDeleteAll(
        documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
      ),
      failures,
    );

    if (persistentGateReady && walletSecretsDeleted) {
      await _attemptWipe('SharedPreferences', clearSharedPreferences, failures);
    } else {
      failures.add('SharedPreferences：关键擦除前置条件未完成，已安全跳过');
    }

    if (failures.isEmpty) {
      await _attemptWipe(
        '持久擦除完成态',
        () => ChatRuntime.markPersistentAppDataWipeComplete(
          documentsDirectoryProvider: debugChatDocumentsDirectoryProvider,
        ),
        failures,
      );
    }

    if (failures.isNotEmpty) {
      throw AppDataWipeException(failures);
    }
  }

  static Future<void> _wipeCitizenSdkWallet(
    CitizenSdk wallet,
    AccountSecurityService accountSecurity,
  ) async {
    final receipt = await wallet.deleteWallet().result;
    if (receipt.cleanupPending) {
      throw StateError('SDK 钱包擦除仍待清理');
    }
    await accountSecurity.wipeAllDeviceMaterial();
  }

  static Future<void> _deleteAndVerifyProtectedRecords() async {
    await SystemProtectedRecordStore.registration.deleteAll();
    await SystemProtectedRecordStore.identity.deleteAll();
    await SystemProtectedRecordStore.lock.deleteAll();
    if ((await SystemProtectedRecordStore.registration.readAll()).isNotEmpty ||
        (await SystemProtectedRecordStore.identity.readAll()).isNotEmpty ||
        (await SystemProtectedRecordStore.lock.readAll()).isNotEmpty) {
      throw StateError('安全存储仍有残留');
    }
  }

  static Future<void> _clearAndVerifySharedPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.clear() || prefs.getKeys().isNotEmpty) {
      throw StateError('偏好设置仍有残留');
    }
  }

  static Future<void> _attemptWipe(
    String dataDomain,
    Future<void> Function() operation,
    List<String> failures,
  ) async {
    try {
      await Future<void>.sync(operation).timeout(_wipeStepTimeout);
    } catch (error) {
      failures.add('$dataDomain：$error');
    }
  }

  static void _requireFlutterTest() {
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      throw UnsupportedError('AppLock 测试注入仅允许 flutter test 进程');
    }
  }

  // 内部工具 / Internal tools
  static String _generateSalt() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// 按密码用途执行固定次数的 PBKDF2-HMAC-SHA256，并在辅助 isolate 中派生。 / Execute a fixed number of PBKDF2-HMAC-SHA256 according to the password purpose, and derive it in the auxiliary isolate.
  ///
  /// 密集计算不得占用 Flutter 主 isolate，否则第六位输入后会阻塞触控和绘制。 / Intensive computing must not occupy the Flutter main isolate, otherwise the sixth digit input will block touch and drawing.
  static Future<String> _hash(
    String pin,
    String salt, {
    required int iterations,
  }) {
    return Isolate.run(() {
      final pinBytes = Uint8List.fromList(utf8.encode(pin));
      final saltBytes = Uint8List.fromList(utf8.encode(salt));
      final output = Uint8List(32);
      try {
        final derivator = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
          ..init(Pbkdf2Parameters(saltBytes, iterations, output.length));
        derivator.deriveKey(pinBytes, 0, output, 0);
        return output
            .map((value) => value.toRadixString(16).padLeft(2, '0'))
            .join();
      } finally {
        pinBytes.fillRange(0, pinBytes.length, 0);
        saltBytes.fillRange(0, saltBytes.length, 0);
        output.fillRange(0, output.length, 0);
      }
    });
  }

  static Future<int> _readInt(String key) async {
    final str = await SystemProtectedRecordStore.lock.read(key);
    if (str == null) return 0;
    return int.tryParse(str) ?? 0;
  }

  static void _requireSixDigitPin(String pin) {
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      throw ArgumentError.value(pin, 'pin', '必须是 6 位数字密码');
    }
  }
}

// 提供六位PIN设置与验证及独立防共匪密码输入。 / Provide six-digit PIN setting and verification and independent anti-communit bandit password input.

/// 在设置页内输入并确认独立的防共匪密码。 / Enter and confirm the independent anti-communit password on the settings page.
Future<bool> showDuressModeSetupDialog(BuildContext context) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _DuressModeSetupDialog(),
      ) ??
      false;
}

class _DuressModeSetupDialog extends StatefulWidget {
  const _DuressModeSetupDialog();

  @override
  State<_DuressModeSetupDialog> createState() => _DuressModeSetupDialogState();
}

class _DuressModeSetupDialogState extends State<_DuressModeSetupDialog> {
  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final pin = _pinController.text;
    if (!RegExp(r'^\d{6}$').hasMatch(pin) ||
        !RegExp(r'^\d{6}$').hasMatch(_confirmController.text)) {
      setState(() => _error = '请输入两次 6 位数字密码');
      return;
    }
    if (pin != _confirmController.text) {
      setState(() => _error = '两次输入不一致');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await AppLockService.setDuressModePin(pin);
      if (!mounted) return;
      if (!saved) {
        setState(() {
          _saving = false;
          _error = '防共匪密码不能与应用锁密码相同';
        });
        return;
      }
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final formatters = <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(6),
    ];
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('设置防共匪密码'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _pinController,
              enabled: !_saving,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: formatters,
              decoration: const InputDecoration(labelText: '输入 6 位数字密码'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _confirmController,
              enabled: !_saving,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: formatters,
              decoration: const InputDecoration(labelText: '再次输入密码'),
              onSubmitted: (_) => _saving ? null : _save(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppTheme.danger)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '保存中…' : '保存'),
          ),
        ],
      ),
    );
  }
}

/// PIN 输入模式。 / PIN input mode.
enum PinInputMode {
  /// 设置新 PIN：输入两次。 / Set a new PIN: enter it twice.
  setup,

  /// 验证 PIN：输入一次。 / Verify PIN: enter it once.
  verify,

  /// 关闭 PIN：输入一次验证后删除。 / Turn off PIN: enter it once for verification and delete it.
  remove,
}

/// 6 位 PIN 输入页面。 / 6-digit PIN input page.
///
/// [mode] 决定行为： / [Mode] Decide on behavior:
/// - [PinInputMode.setup]：输入两次设置 PIN，成功 pop(true) / - [PinInputMode.setup]: Enter the setting PIN twice, successful pop(true)
/// - [PinInputMode.verify]：输入一次验证，成功 pop(true) / - [PinInputMode.verify]: Enter one verification, successful pop(true)
/// - [PinInputMode.remove]：输入一次验证后删除 PIN，成功 pop(true) / - [PinInputMode.remove]: Delete the PIN after one verification, successful pop(true)
class PinInputPage extends StatefulWidget {
  const PinInputPage({super.key, required this.mode});

  final PinInputMode mode;

  @override
  State<PinInputPage> createState() => _PinInputPageState();
}

class _PinInputPageState extends State<PinInputPage> {
  static const int pinLength = 6;

  String _pin = '';
  String?
  _firstPin; // setup 模式下第一次输入的 PIN / The PIN entered for the first time in setup mode
  String _title = '';
  String _subtitle = '';
  String? _error;
  bool _locked = false;
  bool _submitting = false;
  bool _wipeTerminal = false;
  int _remainingSeconds = 0;
  Timer? _lockTimer;

  @override
  void initState() {
    super.initState();
    _initState();
  }

  @override
  void dispose() {
    _lockTimer?.cancel();
    super.dispose();
  }

  Future<void> _initState() async {
    // 先检查是否被锁定 / Check whether it has been pinned first.
    if (widget.mode == PinInputMode.verify) {
      final locked = await AppLockService.isLocked();
      if (!mounted) return;
      if (locked) {
        await _startLockCountdown();
        return;
      }
    }
    if (!mounted) return;
    _updateTitle();
  }

  void _updateTitle() {
    switch (widget.mode) {
      case PinInputMode.setup:
        setState(() {
          _title = _firstPin == null ? '设置应用密码' : '请再次输入';
          _subtitle = _firstPin == null ? '请输入 6 位数字密码' : '确认您的密码';
        });
      case PinInputMode.verify:
        setState(() {
          _title = '输入应用密码';
          _subtitle = '请输入 6 位数字密码';
        });
      case PinInputMode.remove:
        setState(() {
          _title = '关闭应用锁';
          _subtitle = '请输入当前密码以关闭';
        });
    }
  }

  Future<void> _startLockCountdown() async {
    final remaining = await AppLockService.getRemainingLockSeconds();
    if (!mounted) return;
    if (remaining <= 0) {
      _updateTitle();
      return;
    }
    setState(() {
      _locked = true;
      _remainingSeconds = remaining;
    });
    _lockTimer?.cancel();
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      final r = await AppLockService.getRemainingLockSeconds();
      if (!mounted) return;
      if (r <= 0) {
        _lockTimer?.cancel();
        setState(() {
          _locked = false;
          _remainingSeconds = 0;
        });
        _updateTitle();
      } else {
        setState(() => _remainingSeconds = r);
      }
    });
  }

  void _onDigit(int digit) {
    if (_pin.length >= pinLength || _locked || _submitting || _wipeTerminal) {
      return;
    }
    setState(() {
      _pin += digit.toString();
      _error = null;
    });
    // 数字必须先进入本地状态；触觉反馈走平台通道，不得阻塞快速连续输入。 / The number must first enter the local state; the tactile feedback goes through the platform channel and must not block the fast continuous input.
    unawaited(HapticFeedback.lightImpact());
    if (_pin.length == pinLength) {
      unawaited(_onPinComplete());
    }
  }

  void _onDelete() {
    if (_pin.isEmpty || _locked || _submitting || _wipeTerminal) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
    unawaited(HapticFeedback.lightImpact());
  }

  Future<void> _onPinComplete() async {
    if (_submitting || _wipeTerminal) return;
    setState(() => _submitting = true);
    try {
      switch (widget.mode) {
        case PinInputMode.setup:
          await _handleSetup();
        case PinInputMode.verify:
          await _handleVerify();
        case PinInputMode.remove:
          await _handleRemove();
      }
    } on AppDataWipeException {
      await _showWipeFailureTerminal();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pin = '';
        _error = '操作未完成，请稍后重试';
      });
    } finally {
      if (mounted && !_wipeTerminal) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _handleSetup() async {
    if (_firstPin == null) {
      // 第一次输入 / Input for the first time
      _firstPin = _pin;
      setState(() => _pin = '');
      _updateTitle();
    } else {
      // 第二次输入 / Input for the second time
      if (_pin == _firstPin) {
        await AppLockService.setPin(_pin);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } else {
        _firstPin = null;
        setState(() {
          _pin = '';
          _error = '两次输入不一致，请重新设置';
        });
        _updateTitle();
      }
    }
  }

  Future<void> _handleVerify() async {
    final result = await AppLockService.verifyPin(
      _pin,
      wallet: context.read<CitizenSdk?>(),
      accountSecurity: context.read<AccountSecurityService?>(),
    );
    if (!mounted) return;

    switch (result) {
      case AppPinVerificationResult.verified:
        Navigator.of(context).pop(true);
      case AppPinVerificationResult.duressMode:
        // 独立六位防共匪密码单次命中即进入不可逆擦除，不保留内存中间态。 / The independent six-bit anti-communism bandit password enters irreversible erasure after a single hit, and does not retain the intermediate state of memory.
        await _triggerDuressModeWipe();
      case AppPinVerificationResult.dataWiped:
        await _showDataWipedTerminal();
      case AppPinVerificationResult.locked:
        setState(() => _pin = '');
        await _startLockCountdown();
      case AppPinVerificationResult.rejected:
        await _showRejectedPin();
    }
  }

  Future<void> _handleRemove() async {
    final result = await AppLockService.verifyNormalPin(
      _pin,
      wallet: context.read<CitizenSdk?>(),
      accountSecurity: context.read<AccountSecurityService?>(),
    );
    if (!mounted) return;

    switch (result) {
      case AppPinVerificationResult.verified:
        await AppLockService.removePin();
        if (!mounted) return;
        Navigator.of(context).pop(true);
      case AppPinVerificationResult.duressMode:
        await _showRejectedPin();
      case AppPinVerificationResult.dataWiped:
        await _showDataWipedTerminal();
      case AppPinVerificationResult.locked:
        setState(() => _pin = '');
        await _startLockCountdown();
      case AppPinVerificationResult.rejected:
        await _showRejectedPin();
    }
  }

  Future<void> _triggerDuressModeWipe() async {
    final wallet = context.read<CitizenSdk?>();
    final accountSecurity = context.read<AccountSecurityService?>();
    // 必须先持久化擦除意图；只有门闩落盘成功才允许隐藏真实界面。 / The erasure intention must be persistent first; only when the door latch is successfully dropped will the real interface be allowed to be hidden.
    await AppLockService.latchPersistentWipe();
    if (!mounted) return;
    _wipeTerminal = true;
    setState(() {
      _submitting = true;
      _pin = '';
      _error = null;
    });
    // 先让不可返回的中性页面完成绘制，再请求 Android 退到后台；禁止继续暴露密码页。 / Let the neutral page that cannot be returned be drawn first, and then request Android to go back to the background; it is forbidden to continue to expose the password page.
    await Future.any<void>(<Future<void>>[
      WidgetsBinding.instance.endOfFrame,
      // 某些嵌入器在当前帧之后不再回报 endOfFrame；短兜底不能阻塞擦除启动。 / Some embedders stop reporting endOfFrame after the current frame; the short fallback wait must not block the start of a wipe.
      Future<void>.delayed(const Duration(milliseconds: 50)),
    ]);
    await EmergencyWipePlatform.beginProtectedExecution();
    while (mounted) {
      try {
        await AppLockService.wipeAllData(
          wallet: wallet,
          accountSecurity: accountSecurity,
        );
        await EmergencyWipePlatform.finishProtectedExecution();
        await SystemNavigator.pop();
        return;
      } catch (_) {
        // 不可逆状态下不再询问或允许退出；当前进程自动重试，进程被杀后由启动门闩恢复。 / In the irreversible state, it is no longer asked or allowed to exit; the current process will automatically retry, and the process will be restored by the startup lat after it is killed.
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  Future<void> _showRejectedPin() async {
    final failCount = await AppLockService.getFailCount();
    if (!mounted) return;
    final remaining = (AppLockService.maxFailAttempts - failCount).clamp(
      0,
      999,
    );
    setState(() {
      _pin = '';
      _error = '密码错误，还可尝试 $remaining 次';
    });
  }

  Future<void> _showDataWipedTerminal() async {
    if (!mounted) return;
    _wipeTerminal = true;
    setState(() {
      _submitting = true;
      _pin = '';
      _error = null;
    });
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(Language.of(context).dataErased),
          content: Text(Language.of(context).restartAfterErasure),
          actions: [
            TextButton(
              onPressed: () => SystemNavigator.pop(),
              child: Text(Language.of(context).exitApp),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showWipeFailureTerminal() async {
    if (!mounted) return;
    _wipeTerminal = true;
    setState(() {
      _submitting = false;
      _pin = '';
      _error = null;
    });
    while (true) {
      if (!mounted) return;
      var choiceMade = false;
      final retry = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text(Language.of(dialogContext).dataErasureIncomplete),
            content: Text(Language.of(dialogContext).erasureRetryOrExit),
            actions: [
              TextButton(
                onPressed: _submitting
                    ? null
                    : () {
                        if (choiceMade) return;
                        choiceMade = true;
                        Navigator.of(dialogContext).pop(false);
                      },
                child: Text(Language.of(dialogContext).exitApp),
              ),
              FilledButton(
                onPressed: _submitting
                    ? null
                    : () {
                        if (choiceMade) return;
                        choiceMade = true;
                        Navigator.of(dialogContext).pop(true);
                      },
                child: Text(Language.of(dialogContext).retryDataErasure),
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      if (retry != true) {
        await SystemNavigator.pop();
        return;
      }
      setState(() => _submitting = true);
      try {
        await AppLockService.wipeAllData(
          wallet: context.read<CitizenSdk?>(),
          accountSecurity: context.read<AccountSecurityService?>(),
        );
        if (!mounted) return;
        await _showDataWipedTerminal();
        return;
      } catch (_) {
        if (!mounted) return;
        setState(() => _submitting = false);
        // 不展示底层数据域或文件路径，回到同一终态对话继续重试。 / Do not display the underlying data domain or file path, return to the same end-state dialogue and continue to try again.
      }
    }
  }

  String _formatDuration(int totalSeconds) {
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours 小时 $minutes 分 $seconds 秒';
    }
    if (minutes > 0) {
      return '$minutes 分 $seconds 秒';
    }
    return '$seconds 秒';
  }

  @override
  Widget build(BuildContext context) {
    if (_wipeTerminal) {
      return const PopScope(
        canPop: false,
        child: ColoredBox(color: Colors.black),
      );
    }
    return Scaffold(
      appBar: widget.mode != PinInputMode.verify
          ? AppBar(title: Text(_title), centerTitle: true)
          : null,
      body: SafeArea(child: _locked ? _buildLockedView() : _buildPinView()),
    );
  }

  Widget _buildLockedView() {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(AppLayout.scaledValue(32)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: AppLayout.scaledValue(80),
              height: AppLayout.scaledValue(80),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppTheme.danger.withAlpha(20),
              ),
              child: Icon(
                Icons.lock_clock,
                size: AppLayout.scaledValue(44),
                color: AppTheme.danger,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(24)),
            Text(
              Language.of(context).appLocked,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(20),
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            SizedBox(height: AppLayout.scaledValue(12)),
            Text(
              '连续验证错误次数过多\n请在 ${_formatDuration(_remainingSeconds)} 后重试',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(14),
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPinView() {
    return Column(
      children: [
        const Spacer(flex: 2),
        if (widget.mode == PinInputMode.verify) ...[
          Container(
            width: AppLayout.scaledValue(72),
            height: AppLayout.scaledValue(72),
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: AppTheme.primaryGradient,
            ),
            child: Icon(
              Icons.lock_outline,
              size: AppLayout.scaledValue(36),
              color: AppTheme.textOnPrimary,
            ),
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
        ],
        Text(
          widget.mode == PinInputMode.verify ? _title : _subtitle,
          style: TextStyle(
            fontSize: AppLayout.scaledValue(16),
            color: AppTheme.textSecondary,
          ),
        ),
        if (widget.mode == PinInputMode.setup && _firstPin == null) ...[
          SizedBox(height: AppLayout.scaledValue(8)),
          Container(
            margin: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(48)),
            padding: EdgeInsets.symmetric(
              horizontal: AppLayout.scaledValue(12),
              vertical: AppLayout.scaledValue(8),
            ),
            decoration: AppTheme.bannerDecoration(AppTheme.warning),
            child: Text(
              Language.of(context).pinLossWarning,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppLayout.scaledValue(12),
                color: AppTheme.warning,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
        SizedBox(height: AppLayout.scaledValue(32)),
        // PIN 圆点指示器 / PIN dot indicator
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(pinLength, (i) {
            final filled = i < _pin.length;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              margin: EdgeInsets.symmetric(
                horizontal: AppLayout.scaledValue(8),
              ),
              width: AppLayout.scaledValue(filled ? 18 : 16),
              height: AppLayout.scaledValue(filled ? 18 : 16),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: filled ? AppTheme.primary : Colors.transparent,
                border: Border.all(
                  color: filled ? AppTheme.primary : AppTheme.border,
                  width: 2,
                ),
                boxShadow: filled
                    ? [
                        BoxShadow(
                          color: AppTheme.primary.withAlpha(40),
                          blurRadius: AppLayout.scaledValue(8),
                        ),
                      ]
                    : null,
              ),
            );
          }),
        ),
        if (_error != null) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          Text(
            _error!,
            style: TextStyle(
              color: AppTheme.danger,
              fontSize: AppLayout.scaledValue(13),
            ),
          ),
        ],
        if (_submitting && !_wipeTerminal) ...[
          SizedBox(height: AppLayout.scaledValue(12)),
          const CircularProgressIndicator(),
        ],
        const Spacer(flex: 1),
        // 数字键盘 / Numeric keyboard
        _buildKeypad(),
        SizedBox(height: AppLayout.scaledValue(32)),
      ],
    );
  }

  Widget _buildKeypad() {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: AppLayout.scaledValue(48)),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [_key(1), _key(2), _key(3)],
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [_key(4), _key(5), _key(6)],
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [_key(7), _key(8), _key(9)],
          ),
          SizedBox(height: AppLayout.scaledValue(16)),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              // 空白占位 / Blank space
              SizedBox(
                width: AppLayout.scaledValue(72),
                height: AppLayout.scaledValue(72),
              ),
              _key(0),
              // 删除键 / Delete key
              SizedBox(
                width: AppLayout.scaledValue(72),
                height: AppLayout.scaledValue(72),
                child: IconButton(
                  onPressed: _submitting || _wipeTerminal ? null : _onDelete,
                  icon: Icon(
                    Icons.backspace_outlined,
                    size: AppLayout.scaledValue(24),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _key(int digit) {
    final enabled = !_submitting && !_wipeTerminal;
    return Semantics(
      button: true,
      enabled: enabled,
      label: '数字 $digit',
      onTap: enabled ? () => _onDigit(digit) : null,
      excludeSemantics: true,
      child: SizedBox(
        width: AppLayout.scaledValue(72),
        height: AppLayout.scaledValue(72),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(
            side: BorderSide(color: AppTheme.borderLight, width: 1),
          ),
          clipBehavior: Clip.hardEdge,
          child: InkWell(
            // 固定键盘在按下时立即登记；读屏点击由外层 Semantics 单独处理。 / The fixed keyboard registers immediately when pressed; the screen reading clicks are handled separately by the outer Semantics.
            onTapDown: enabled ? (_) => _onDigit(digit) : null,
            onTap: enabled ? () {} : null,
            customBorder: const CircleBorder(),
            splashColor: AppTheme.primary.withAlpha(30),
            child: Center(
              child: Text(
                '$digit',
                style: TextStyle(
                  fontSize: AppLayout.scaledValue(28),
                  fontWeight: FontWeight.w500,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// 维护首次启动权限策略及通知权限申请状态。 / Maintain the first start-up permission policy and notify the permission application status.

/// App 首次启动权限策略。 / App starts the permission policy for the first time.
///
///
/// - 网络权限是 Android 普通权限，只能声明，不能也不需要运行时弹窗。 / - Network permissions are Android ordinary permissions, which can only be declared, and do not need runtime pop-up windows.
/// - 通知权限需要运行时申请，因此放在首启说明后的用户动作里。 / - Notification permission needs to be applied at runtime, so it is placed in the user action after the first instruction.
/// - 相机与相册权限保持功能触发时申请，避免用户刚安装就被索取敏感权限。 / - Apply when the camera and album permission maintenance function is triggered to avoid sensitive permissions requested by users as soon as they are installed.
class AppPermissionBootstrap {
  AppPermissionBootstrap._();

  static const MethodChannel _channel = MethodChannel('citizenapp/permissions');

  static Future<bool> shouldShowGuide() async {
    return UserIsar.instance.read((isar) async {
      final settings = await isar.collection<user_store.Setting>().get(0);
      return !(settings?.guideSeen ?? false);
    });
  }

  static Future<void> markGuideSeen() async {
    await UserIsar.instance.writeTxn((isar) async {
      final settings =
          await isar.collection<user_store.Setting>().get(0) ??
          user_store.Setting();
      settings
        ..rowId = 0
        ..guideSeen = true;
      await isar.collection<user_store.Setting>().put(settings);
    });
  }

  static Future<bool> requestNotificationPermission() async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        'requestNotificationPermission',
      );
      return granted ?? false;
    } on MissingPluginException {
      // 测试环境或不支持的平台没有原生通道时，不把权限申请失败当成启动失败。 / When the test environment or the platform that is not supported does not have a native channel, the failure of the permission application is not regarded as a startup failure.
      return false;
    } on PlatformException {
      return false;
    }
  }
}

// 展示首次权限说明并由用户动作申请通知权限。 / Display the first permission description and apply for notification permission by the user's action.

/// 首次启动权限说明入口。 / Start the permission description entrance for the first time.
///
/// 该页只解释并申请通知权限；网络权限由系统安装时自动授予， / This page only explains and applies for notification permissions; network permissions are automatically granted when the system is installed.
/// 相机和相册等敏感权限仍在用户进入扫码、选图、保存二维码时由对应功能申请。 / Sensitive permissions such as cameras and albums are still applied by the corresponding functions when users scan codes, select pictures and save QR codes.
class AppPermissionGate extends StatefulWidget {
  const AppPermissionGate({
    super.key,
    required this.child,
    this.guideStateLoader,
    this.guideStateWriter,
    this.notificationPermissionRequester,
    this.operationTimeout = const Duration(seconds: 5),
  });

  final Widget child;

  /// 以下注入点只用于钉死 UserIsar 永久 pending/重试语义；生产固定使用 / The following injection points are only used to nail UserIsar permanent pending/retry semantics; production fixed use
  /// [AppPermissionBootstrap]，不会绕过用户设置真源。 / [AppPermissionBootstrap] will not bypass the user to set the true source.
  @visibleForTesting
  final Future<bool> Function()? guideStateLoader;

  @visibleForTesting
  final Future<void> Function()? guideStateWriter;

  @visibleForTesting
  final Future<bool> Function()? notificationPermissionRequester;

  @visibleForTesting
  final Duration operationTimeout;

  @override
  State<AppPermissionGate> createState() => _AppPermissionGateState();
}

class _AppPermissionGateState extends State<AppPermissionGate> {
  bool _loading = true;
  bool _showGuide = false;
  bool _requesting = false;
  String? _error;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loadGuideState();
  }

  Future<void> _loadGuideState() async {
    final generation = ++_loadGeneration;
    try {
      final shouldShow =
          await (widget.guideStateLoader ??
                  AppPermissionBootstrap.shouldShowGuide)()
              .timeout(widget.operationTimeout);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _showGuide = shouldShow;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      // 正式包只输出错误类别和白名单通道码，不开启自由文本日志或打印异常内容。 / The official package only outputs error categories and whitelist channel codes, and does not turn on free text logs or print abnormal content.
      final kind = error is TimeoutException ? 'timeout' : error.runtimeType;
      final code = error is PlatformException
          ? switch (error.code) {
              'system_protection_unavailable' =>
                'system_protection_unavailable',
              'channel-error' => 'channel-error',
              _ => 'other',
            }
          : 'none';
      debugPrint('permission_guide:read_failed type=$kind code=$code');
      setState(() {
        _loading = false;
        _error = '用户设置读取失败，请重试';
      });
    }
  }

  Future<void> _continue({required bool requestNotification}) async {
    if (_requesting) return;
    setState(() => _requesting = true);
    try {
      if (requestNotification) {
        await (widget.notificationPermissionRequester ??
                AppPermissionBootstrap.requestNotificationPermission)()
            .timeout(widget.operationTimeout);
      }
      await (widget.guideStateWriter ?? AppPermissionBootstrap.markGuideSeen)()
          .timeout(widget.operationTimeout);
      if (!mounted) return;
      setState(() {
        _showGuide = false;
        _requesting = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _requesting = false;
        _error = '用户设置保存失败，请重试';
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _requesting = false;
      _error = null;
    });
    _loadGuideState();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return Scaffold(
        backgroundColor: AppTheme.scaffoldBg,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.error_outline,
                size: 40,
                color: AppTheme.textTertiary,
              ),
              const SizedBox(height: 16),
              Text(
                error,
                key: const ValueKey('permission-gate-error'),
                style: const TextStyle(color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 20),
              FilledButton(
                key: const ValueKey('permission-gate-retry'),
                onPressed: _retry,
                child: Text(Language.of(context).retry),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: AppTheme.primary,
          ),
        ),
      );
    }

    if (!_showGuide) {
      return widget.child;
    }

    return Scaffold(
      backgroundColor: AppTheme.surfaceCard,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: AppLayout.scaled(context, 56),
                height: AppLayout.scaled(context, 56),
                decoration: BoxDecoration(
                  gradient: AppTheme.primaryGradient,
                  borderRadius: BorderRadius.circular(
                    AppLayout.scaledValue(16),
                  ),
                ),
                child: Icon(
                  Icons.notifications_active_outlined,
                  color: Colors.white,
                  size: AppLayout.scaled(context, 28),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 28)),
              Text(
                '权限设置',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: AppLayout.scaled(context, 24),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 12)),
              Text(
                '网络权限用于链同步和版本更新，系统会自动授予，不会弹窗。通知权限用于后续交易、投票和更新提醒；相机与相册会在扫码、选图或保存二维码时再申请。',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: AppLayout.scaled(context, 15),
                  height: 1.55,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 24)),
              const _PermissionRow(
                icon: Icons.public_rounded,
                title: '网络',
                body: '安装时自动授予，用于轻节点和更新检查。',
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              const _PermissionRow(
                icon: Icons.notifications_none_rounded,
                title: '通知',
                body: '现在可授权；拒绝后仍可正常进入应用。',
              ),
              SizedBox(height: AppLayout.scaled(context, 14)),
              const _PermissionRow(
                icon: Icons.photo_camera_outlined,
                title: '相机与相册',
                body: '扫码、选图、保存二维码时按功能申请。',
              ),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _requesting
                      ? null
                      : () => _continue(requestNotification: true),
                  child: _requesting
                      ? SizedBox(
                          width: AppLayout.scaled(context, 18),
                          height: AppLayout.scaled(context, 18),
                          child: const CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('开启通知并继续'),
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 10)),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: _requesting
                      ? null
                      : () => _continue(requestNotification: false),
                  child: const Text('稍后再说'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: AppLayout.scaled(context, 38),
          height: AppLayout.scaled(context, 38),
          decoration: BoxDecoration(
            color: AppTheme.primary.withAlpha(20),
            borderRadius: BorderRadius.circular(AppLayout.scaledValue(10)),
          ),
          child: Icon(
            icon,
            color: AppTheme.primary,
            size: AppLayout.scaled(context, 20),
          ),
        ),
        SizedBox(width: AppLayout.scaled(context, 12)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: AppLayout.scaled(context, 15),
                  fontWeight: FontWeight.w700,
                ),
              ),
              SizedBox(height: AppLayout.scaled(context, 2)),
              Text(
                body,
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: AppLayout.scaled(context, 13),
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
