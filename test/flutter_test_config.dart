import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:class_management_system/constants/attendance_feature.dart';
import 'package:class_management_system/services/local_storage_paths.dart';
import 'package:class_management_system/services/log_file_service.dart';
import 'package:class_management_system/services/security_service.dart';
import 'package:class_management_system/services/storage_service.dart';
import 'package:class_management_system/utils/app_clock.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import 'test_bootstrap.dart';

/// 测试夹具目录名前缀（与 [installGlobalTestPathProvider] 保持一致）。
const String _fixturePrefix = 'cms_global_docs_';

/// 审计 C-09（2026-11-30 复查）：清理历史残留的测试夹具目录。
///
/// 背景：`deleteRetiredTestDocumentsDirs()` 只在 `finally` 里跑 —— 进程被
/// kill / 崩溃 / 终端直接关掉时，那一轮建的 `%TEMP%\cms_global_docs_*` 永远
/// 留不下来清理的机会。本机实测已积压 31,943 个（审计 L-04），每个都带着
/// 一份 .enc 与日志，持续吃掉临时盘空间。
///
/// 现在每个测试进程启动时顺带扫一遍旧残留：
///  - 只认 `Directory.systemTemp` 下**名字**以 `cms_global_docs_` 开头的目录；
///  - 只删 `lastModified` 早于 6 小时前的 —— 同一台机器上并发跑另一批测试
///    时，对方刚建的目录不会被误删；
///  - best-effort：逐个吞异常，整体耗时上限 ~2 秒，绝不拖慢每个测试文件。
Future<void> _pruneStaleTestFixtureDirs({
  Duration olderThan = const Duration(hours: 6),
  Duration budget = const Duration(seconds: 2),
}) async {
  final watch = Stopwatch()..start();
  final cutoff = DateTime.now().subtract(olderThan);
  var removed = 0;
  try {
    await for (final entity in Directory.systemTemp.list(followLinks: false)) {
      if (watch.elapsed > budget) break;
      if (entity is! Directory) continue;
      final path = entity.path;
      final name = path.substring(path.lastIndexOf(Platform.pathSeparator) + 1);
      if (!name.startsWith(_fixturePrefix)) continue;
      try {
        if ((await entity.stat()).modified.isAfter(cutoff)) continue;
      } on Object {
        continue;
      }
      try {
        await entity.delete(recursive: true);
        removed++;
      } on Object {
        // 被占用/权限不足：留给下一轮或 tools/clean_test_fixtures.py。
      }
    }
  } on Object catch (error) {
    // 连临时目录都列不出来（沙箱/权限异常）也不能影响测试。
    debugPrint('清理历史测试夹具目录失败：$error');
  } finally {
    if (removed > 0) {
      debugPrint('已清理历史测试夹具目录 $removed 个（审计 C-09，'
          '耗时 ${watch.elapsedMilliseconds}ms）');
    }
  }
}

/// 让既有考勤引擎/数据兼容测试继续运行；生产默认仍为关闭。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AttendanceFeature.enabledForTests = true;
  // 测试使用固定 32 字节数据密钥，避免触碰 DPAPI 与真实密钥文件。
  StorageService.debugDataKeyOverride = Uint8List.fromList(
    List<int>.generate(32, (i) => i + 1),
  );
  // 测试不执行 Windows ACL 加固（临时目录无需 icacls，也避免拖慢用例）。
  // PBKDF2 600k 是生产安全参数；测试只验证哈希正确性，降低到 1000 次，
  // 否则 10 次比较就会超过 flutter_test 默认 30s 超时。
  SecurityService.pbkdf2IterationsForTest = 1000;
  LogFileService.disableProtectionForTests = true;
  // 即使终端环境带有 CMS_DATA_DIR，也不允许测试读写真实数据目录。
  LocalStoragePaths.debugIgnoreEnvironmentOverride = true;

  // 审计 C-09：先把上一轮进程被 kill 时留下的夹具目录清掉（best-effort，
  // 上限 ~2 秒），再做本轮安装 —— 清理失败也不影响测试继续。
  await _pruneStaleTestFixtureDirs();

  // 全局默认文档目录：没有自行 mock path_provider 的用例也不会写真实用户目录，
  // 也不会因 MissingPluginException 让保存链静默失败（那样断言等于没验证）。
  // 每个用例换一个全新目录，避免上一个用例的异步写盘污染下一个用例。
  installGlobalTestPathProvider(_fixturePrefix);
  setUp(() {
    rotateGlobalTestDocumentsDir(_fixturePrefix);
    // 冻结时钟的用例结束后必须回到真实时钟，否则会污染后续用例。
    AppClock.resetForTest();
  });

  try {
    await testMain();
  } finally {
    uninstallTestPathProvider();
    await deleteRetiredTestDocumentsDirs();
  }
}
