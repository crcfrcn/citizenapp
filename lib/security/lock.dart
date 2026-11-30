// 原应用锁、密码及数据处置流程。 / The original application lock, password and data disposal process.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:citizen_sdk/citizen_sdk.dart';
import 'package:citizen_offchain/rpc.dart' show ClearingBalances;
import 'package:flutter/foundation.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/pbkdf2.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:citizen_square/draft/media.dart';
import 'package:citizen_user/profile/data.dart' show CitizenProfileMediaCache;
import 'package:citizen_storage/social.dart';
import 'package:chat/chat.dart';
import 'package:citizen_storage/user.dart';

import 'package:citizen_user/security.dart' show AccountSecurityService;
import 'package:citizen_system/security/storage.dart';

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
        ClearingBalances.instance.invalidateAll();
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
