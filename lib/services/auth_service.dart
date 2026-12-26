/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.12
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import 'atomic_file.dart';
import 'error_log_service.dart';
import 'local_storage_paths.dart';
import 'operation_log_service.dart';
import 'security_service.dart';
import 'storage_crypto.dart';
import 'storage_service.dart';
import '../utils/app_clock.dart';

/// 需要验证的密码类型。
enum AuthCredential { operation, recoveryCode }

/// 一次密码校验的结果。
class AuthResult {
  const AuthResult.success()
      : success = true,
        locked = false,
        remainingSeconds = 0;

  const AuthResult.failure({this.locked = false, this.remainingSeconds = 0})
      : success = false;

  final bool success;
  final bool locked;

  /// 锁定时剩余秒数（非锁定失败为 0）。
  final int remainingSeconds;
}

/// 管理密码的统一校验入口。
///
/// 负责取哈希、失败计数与锁定。
/// 本类只做“验证 + 计数 + 日志”，写入由 provider 负责；UI 不要直接调用
/// `SecurityService.verifyPassword*`，否则会绕开锁定与日志。
class AuthService {
  AuthService._();

  static const int maxFailuresBeforeLock = 5;
  static const Duration firstLock = Duration(seconds: 60);
  static const Duration maxLock = Duration(minutes: 15);

  static final Map<AuthCredential, int> _failures = {};
  static final Map<AuthCredential, DateTime> _lockedUntil = {};
  static final Map<AuthCredential, int> _lockCount = {};

  /// B-23：锁定状态落盘（无密码明文，仅失败次数/截止时间）。
  /// 重启程序后仍生效，不再能被“重启继续试”绕过。
  static const String _stateFileName = 'class_management_auth_guard.json';
  static bool _stateLoaded = false;
  static bool _persistFailedLogged = false;

  /// 检测到旧版 LRX2 锁定文件时为 true；文件会被原样改名保留并提示，
  /// 不会静默删除或按“无记录”掩盖。
  static bool legacyStateUnsupported = false;

  /// 已建立过的密码锁定状态文件消失（疑似被删）时为 true。
  /// 不再静默按空状态清零，而是按最高锁定处理并写错误日志。
  static bool stateFileLost = false;

  /// 测试专用：覆盖状态文件所在目录（避免写真实文档目录）。
  @visibleForTesting
  static Directory? debugStorageDirectory;

  static Future<File?> _stateFile() async {
    try {
      final override = debugStorageDirectory;
      if (override != null) {
        return File('${override.path}/$_stateFileName');
      }
      // 直接 return Future 会让 authGuardFile() 内部的异步异常绕过上面的
      // catch（3.50 起 unawaited_return_in_try_block 会报），改为 await（D-110）。
      return await LocalStoragePaths.authGuardFile();
    } on Object catch (_) {
      // 测试/异常环境没有 path_provider（可能抛 FlutterError/Error）：
      // 退回纯内存，不影响功能。
      return null;
    }
  }

  static Future<void>? _stateLoading;

  /// 启动时主动加载锁定状态，确保旧版锁定文件检测能提示给用户。
  static Future<void> ensureLoaded() => _loadStateIfNeeded(fromStartup: true);

  static Future<void> _loadStateIfNeeded({bool fromStartup = false}) {
    if (_stateLoaded) return Future<void>.value();
    // 并发调用共用同一个加载 Future，避免第一个请求尚未读完时
    // 其他请求误以为“已加载”而按空状态校验。
    return _stateLoading ??= _readState(fromStartup: fromStartup)
        .whenComplete(() {
          _stateLoaded = true;
          _stateLoading = null;
        });
  }

  static File _stateInitializedMarker(File stateFile) =>
      File('${stateFile.path}.initialized');

  static Future<void> _markStateInitialized(File stateFile) async {
    try {
      final marker = _stateInitializedMarker(stateFile);
      if (!await marker.exists()) {
        await marker.writeAsString('1', flush: true);
      }
    } on Object catch (e) {
      debugPrint('记录密码锁定状态初始化标记失败：$e');
    }
  }

  /// 不能只凭 guard 文件不存在就认定“首次运行”。同目录的初始化标记或主数据
  /// 文件还在，说明之前已经建立过状态，此时缺文件应按异常处理。主数据存在
  /// 只能在 App 启动的 ensureLoaded 中当旁证（测试用 loadForTest 不会初始化
  /// 状态，首次 verify 不能误判）。查询异常也按“有历史”处理（fail-closed）。
  static Future<bool> _hasStateHistory(
    File stateFile, {
    bool fromStartup = false,
  }) async {
    try {
      if (await _stateInitializedMarker(stateFile).exists()) return true;
      // 旧 LRX2 状态在上一次启动已改名备份并提示用户重置，不是“丢状态”。
      if (await File('${stateFile.path}.lrx2_legacy').exists()) return false;
      if (!fromStartup) return false;
      final dataFile = File(
        '${stateFile.parent.path}${Platform.pathSeparator}'
        '${LocalStoragePaths.dataFileName}',
      );
      return await dataFile.exists();
    } on Object {
      return true;
    }
  }

  static Future<void> _handleMissingStateFile(File stateFile) async {
    stateFileLost = true;
    final until = AppClock.now().add(maxLock);
    for (final credential in AuthCredential.values) {
      _failures[credential] = maxFailuresBeforeLock - 1;
      _lockCount[credential] =
          maxLock.inSeconds ~/ firstLock.inSeconds; // 15：下一轮仍封顶 15 分钟。
      _lockedUntil[credential] = until;
    }
    appendErrorLog(
      'auth_service',
      '密码锁定状态文件缺失，已按最高锁定处理：${stateFile.path}',
      null,
      context: '密码锁定状态记录缺失，按最高锁定 15 分钟处理，未清零失败次数',
    );
    await _persistState();
  }

  static Future<void> _readState({bool fromStartup = false}) async {
    try {
      final file = await _stateFile();
      if (file == null) return;
      if (!await file.exists()) {
        if (await _hasStateHistory(file, fromStartup: fromStartup)) {
          await _handleMissingStateFile(file);
        } else {
          // 真首次运行：立刻把 0 失败状态落盘，作为“防护已建立”的凭据；
          // 否则之后删掉 guard 文件仍会被当成首次运行而静默清零。
          await _persistState();
        }
        return;
      }
      final stored = await file.readAsString();
      // 5.0 只接受 LRX3 密文；旧 LRX2 锁定状态不再兼容，也不静默清空：
      // 原文件改名保留，置提示标记，让用户知道失败次数/锁定时间已失效。
      try {
        final bytes = base64Decode(stored.trim());
        if (StorageCrypto.isV2(bytes)) {
          legacyStateUnsupported = true;
          final legacy = File('${file.path}.lrx2_legacy');
          if (!await legacy.exists()) {
            await file.rename(legacy.path);
          }
          return;
        }
      } on FormatException {
        // 不是 Base64 密文，继续交给 decodeLocalText 处理。
      }
      final plain = StorageService.decodeLocalText(stored);
      if (plain == null) return;
      final map = jsonDecode(plain);
      if (map is! Map) return;
      for (final credential in AuthCredential.values) {
        final key = credential.name;
        final failures = map['failures']?[key];
        if (failures is int && failures > 0) _failures[credential] = failures;
        final lockCount = map['lockCount']?[key];
        if (lockCount is int && lockCount > 0) {
          _lockCount[credential] = lockCount;
        }
        final untilText = map['lockedUntil']?[key];
        if (untilText is String && untilText.isNotEmpty) {
          final until = DateTime.tryParse(untilText);
          if (until != null && until.isAfter(AppClock.now())) {
            _lockedUntil[credential] = until;
          }
        }
      }
      await _markStateInitialized(file);
    } on Object catch (e, s) {
      // B1-N-D-10：状态文件损坏/不可读时不再静默退回空状态（否则删除
      // guard 文件即可清零失败次数/锁定）。把原文件改名留档，并写错误日志；
      // 仍允许本次运行继续，避免用户被彻底锁在门外。
      debugPrint('读取密码锁定状态失败：$e');
      appendErrorLog('auth_service', e, s, context: '读取密码锁定状态失败');
      try {
        final file = await _stateFile();
        if (file != null && await file.exists()) {
          await file.rename(
            '${file.path}.corrupt_${DateTime.now().millisecondsSinceEpoch}',
          );
        }
      } on Object catch (renameError) {
        debugPrint('保留损坏的密码锁定状态失败：$renameError');
      }
    }
  }

  static Future<void> _persistState() async {
    try {
      final file = await _stateFile();
      if (file == null) return;
      // 目录缺失时先建：锁定状态写不进去会退化成“仅内存生效”，
      // 重启即可绕过锁定（旧数据/首次运行/目录被清理时都可能发生）。
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final plain = jsonEncode({
        'failures': {
          for (final c in AuthCredential.values)
            if ((_failures[c] ?? 0) > 0) c.name: _failures[c],
        },
        'lockCount': {
          for (final c in AuthCredential.values)
            if ((_lockCount[c] ?? 0) > 0) c.name: _lockCount[c],
        },
        'lockedUntil': {
          for (final c in AuthCredential.values)
            if (_lockedUntil[c] != null)
              c.name: _lockedUntil[c]!.toIso8601String(),
        },
      });
      await AtomicFile.writeString(
        file.path,
        StorageService.encodeLocalText(plain),
      );
      await _markStateInitialized(file);
    } on Object catch (e, s) {
      if (!_persistFailedLogged) {
        _persistFailedLogged = true;
        debugPrint('写入密码锁定状态失败（本次运行仅内存生效）：$e');
        // S7：锁定状态写不进去意味着重启可绕过 5 次锁定；不能只留在
        // debugPrint 里。写错误日志，便于用户导出诊断时发现。
        appendErrorLog('auth_service', e, s, context: '写入密码锁定状态失败');
      }
    }
  }

  /// provider 层鉴权用：一次成功验证后，在短窗口内允许写操作。
  /// “班主任管理”授权：与旧的 30 分钟写门禁独立，由设置页配置时长。
  /// 只存在内存中，程序重启/手动退出即失效。
  static DateTime? _managementGrantUntil;
  // 仅用于“刚验证过当前管理密码”的敏感设置写入窗口，不等同于管理会话。
  static DateTime? _securitySettingsVerifiedAt;

  static const Duration _securitySettingsVerifyWindow = Duration(minutes: 2);

  static void grantManagement(Duration ttl) {
    _managementGrantUntil = AppClock.now().add(ttl);
  }

  static bool get hasManagementGrant {
    final until = _managementGrantUntil;
    if (until == null) return false;
    if (AppClock.now().isAfter(until)) {
      _managementGrantUntil = null;
      return false;
    }
    return true;
  }

  static Duration? get managementRemaining {
    final until = _managementGrantUntil;
    if (until == null) return null;
    final left = until.difference(AppClock.now());
    return left.isNegative ? null : left;
  }

  static void clearManagementGrant() => _managementGrantUntil = null;

  /// 刚验证过当前管理密码：只放行安全设置写入，不授予管理会话。
  static void markSecuritySettingsVerified() {
    _securitySettingsVerifiedAt = AppClock.now();
  }

  static bool get hasFreshSecuritySettingsVerification {
    final at = _securitySettingsVerifiedAt;
    if (at == null) return false;
    if (AppClock.now().difference(at) > _securitySettingsVerifyWindow) {
      _securitySettingsVerifiedAt = null;
      return false;
    }
    return true;
  }

  static String label(AuthCredential credential) => switch (credential) {
        AuthCredential.operation => '管理密码',
        AuthCredential.recoveryCode => '恢复码',
      };

  /// 该密码当前是否处于锁定期；返回剩余时间（null = 未锁定）。
  static Duration? lockRemaining(AuthCredential credential) {
    final until = _lockedUntil[credential];
    if (until == null) return null;
    final remaining = until.difference(AppClock.now());
    if (remaining <= Duration.zero) {
      _lockedUntil.remove(credential);
      return null;
    }
    return remaining;
  }

  static int failureCount(AuthCredential credential) =>
      _failures[credential] ?? 0;

  /// 该密码当前是否启用/可用。
  static bool isEnabled(AppSettings settings, AuthCredential credential) {
    switch (credential) {
      case AuthCredential.operation:
        return settings.passwordEnabled;
      case AuthCredential.recoveryCode:
        return settings.recoveryCodeEnabled;
    }
  }

  /// 当前该密码对应的哈希。
  static String storedHash(AppSettings settings, AuthCredential credential) {
    switch (credential) {
      case AuthCredential.operation:
        return settings.passwordHash;
      case AuthCredential.recoveryCode:
        return settings.recoveryCodeHash;
    }
  }

  /// 校验一次密码。内部处理锁定、失败计数与安全日志。
  ///
  /// 审计 P3：PBKDF2 是异步的（每次校验要等几毫秒到几十毫秒），若在 await
  /// 之后才读-改-写失败计数，并发提交的多个错误密码会读到同一个旧值，
  /// "第 N 次才锁定"的阈值形同虚设（并发 10 次错误可能只记 1 次）。
  /// 这里改为先把本次尝试**同步登记**进计数，等校验结果回来再确认或撤销。
  static Future<AuthResult> verify(
    AppSettings settings,
    AuthCredential credential,
    String input,
  ) async {
    // 恢复码不是“门禁密码”：未设置时必须明确失败，不能像未启用密码那样放行。
    if (credential == AuthCredential.recoveryCode &&
        !settings.recoveryCodeEnabled) {
      return const AuthResult.failure();
    }
    // 未启用该密码：任何输入都视为通过（与旧版 enforced=false 语义一致）。
    if (!isEnabled(settings, credential)) return const AuthResult.success();

    // B-23：先恢复上次运行落盘的锁定/失败计数（重启后仍生效）。
    await _loadStateIfNeeded();

    final remaining = lockRemaining(credential);
    if (remaining != null) {
      return AuthResult.failure(
        locked: true,
        remainingSeconds: remaining.inSeconds + 1,
      );
    }

    // 同步登记本次尝试（await 之前），并发时每个请求都占住一个序号。
    final failures = (_failures[credential] ?? 0) + 1;
    _failures[credential] = failures;

    final ok = await SecurityService.verifyPasswordAsync(
      input,
      storedHash: storedHash(settings, credential),
      enforced: true,
    );
    if (ok) {
      _failures.remove(credential);
      _lockedUntil.remove(credential);
      _lockCount.remove(credential);
      await _persistState();
      return const AuthResult.success();
    }

    if (failures < maxFailuresBeforeLock) {
      OperationLogService.log(
        '安全验证',
        '${label(credential)}验证失败（第 $failures 次）',
      );
      await _persistState();
      return const AuthResult.failure();
    }

    // 达到阈值：锁定，连续触发则翻倍，最长 15 分钟。
    _failures[credential] = 0;
    final lockCount = (_lockCount[credential] ?? 0) + 1;
    _lockCount[credential] = lockCount;
    // 指数翻倍最多到 maxLock：先封顶移位次数，避免 lockCount 很大时
    // `1 << (lockCount - 1)` 溢出成负数/零，反而让锁定立即失效。
    final shift = lockCount - 1 > 20 ? 20 : lockCount - 1;
    var seconds = firstLock.inSeconds * (1 << shift);
    if (seconds <= 0 || seconds > maxLock.inSeconds) {
      seconds = maxLock.inSeconds;
    }
    _lockedUntil[credential] = AppClock.now().add(Duration(seconds: seconds));
    OperationLogService.log(
      '安全验证',
      '${label(credential)}连续错误 $maxFailuresBeforeLock 次，已锁定 $seconds 秒',
    );
    await _persistState();
    return AuthResult.failure(locked: true, remainingSeconds: seconds);
  }

  /// 清除所有密码的失败计数/锁定（找回密码成功后调用）。
  static Future<void> clearAllLocks() async {
    _failures.clear();
    _lockedUntil.clear();
    _lockCount.clear();
    await _persistState();
  }

  /// 测试用：清空内存中的锁定/失败计数与会话授权（不删除落盘状态文件）。
  static void resetForTest() {
    _failures.clear();
    _lockedUntil.clear();
    _lockCount.clear();
    _managementGrantUntil = null;
    _securitySettingsVerifiedAt = null;
    _stateLoaded = false;
    _stateLoading = null;
    _persistFailedLogged = false;
    legacyStateUnsupported = false;
    stateFileLost = false;
  }
}
