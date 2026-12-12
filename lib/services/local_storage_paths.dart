/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-10-24
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 统一本地存储布局：所有程序内部文件都放在文档目录下的「班级管理系统」文件夹内。
///
/// 布局：
/// ```
/// 文档/班级管理系统/
///   class_management_data.enc
///   class_management_data.enc.bak
///   class_management_auth_guard.json
///   备份/                      自动备份
///   日志/                      操作日志、错误日志
/// ```
class LocalStoragePaths {
  LocalStoragePaths._();

  static const String rootFolderName = '班级管理系统';
  static const String backupFolderName = '备份';
  static const String logFolderName = '日志';
  static const String dataFileName = 'class_management_data.enc';
  static const String authGuardFileName = 'class_management_auth_guard.json';

  /// 数据根目录的环境变量入口，供发布验收在沙箱中启动真实程序。
  ///
  /// 未设置时行为与以前完全一致（使用系统“文档”目录）。
  static const String dataDirectoryEnvironmentVariable = 'CMS_DATA_DIR';

  /// 允许覆盖数据目录的二次确认开关。
  ///
  /// 背景（审计 P3-30）：仅靠 `CMS_DATA_DIR` 一个变量就能改变数据落点，
  /// 一旦它被父进程（如资源管理器）意外继承，用户在桌面上双击就会打开
  /// 另一份空数据目录，且界面看起来完全正常。现在必须同时提供
  /// `CMS_ALLOW_DATA_DIR_OVERRIDE=1` 才会生效，正常使用不受影响。
  static const String allowDataDirectoryOverrideVariable =
      'CMS_ALLOW_DATA_DIR_OVERRIDE';

  /// 测试专用：忽略环境变量入口，确保测试永远落在临时文档目录。
  ///
  /// 生产默认 false；`test/flutter_test_config.dart` 在整轮测试开始前置 true。
  /// 这样即使运行测试的终端里带有 `CMS_DATA_DIR`（可能指向真实数据），
  /// 测试也不会读写真实用户的 `.enc/.bak/日志`。
  @visibleForTesting
  static bool debugIgnoreEnvironmentOverride = false;

  /// 解析环境变量里的数据目录覆盖值（不读磁盘、便于单测）。
  ///
  /// 两个条件同时满足才生效：`CMS_DATA_DIR` 非空，且
  /// `CMS_ALLOW_DATA_DIR_OVERRIDE=1`。后者被有意设计成"不能顺手继承就行"，
  /// 避免任何父进程的临时环境变量改变用户数据落点。
  static String? dataDirectoryOverrideFrom(Map<String, String> environment) {
    final allow =
        environment[allowDataDirectoryOverrideVariable]?.trim() ?? '';
    if (allow != '1') return null;
    final value = environment[dataDirectoryEnvironmentVariable]?.trim() ?? '';
    if (value.isEmpty) return null;
    return value;
  }

  /// 当前进程是否正在使用环境变量覆盖（供启动诊断/日志标注）。
  static bool get usingEnvironmentOverride {
    if (debugIgnoreEnvironmentOverride) return false;
    return dataDirectoryOverrideFrom(Platform.environment) != null;
  }

  static Future<Directory> _documents({String? documentsDirectory}) async {
    if (documentsDirectory != null && documentsDirectory.isNotEmpty) {
      return Directory(documentsDirectory);
    }
    if (!debugIgnoreEnvironmentOverride) {
      final override = dataDirectoryOverrideFrom(Platform.environment);
      if (override != null) return Directory(override);
    }
    return getApplicationDocumentsDirectory();
  }

  static Future<Directory> root({String? documentsDirectory}) async {
    final docs = await _documents(documentsDirectory: documentsDirectory);
    return Directory('${docs.path}${Platform.pathSeparator}$rootFolderName');
  }

  static Future<Directory> ensureRoot({String? documentsDirectory}) async {
    final dir = await root(documentsDirectory: documentsDirectory);
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<Directory> _subdirectory(
    String name, {
    String? documentsDirectory,
    bool create = false,
  }) async {
    final docs = await _documents(documentsDirectory: documentsDirectory);
    final dir = Directory(
      '${docs.path}${Platform.pathSeparator}$rootFolderName'
      '${Platform.pathSeparator}$name',
    );
    if (create && !await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<Directory> backupDirectory({
    String? documentsDirectory,
    bool create = false,
  }) => _subdirectory(
    backupFolderName,
    documentsDirectory: documentsDirectory,
    create: create,
  );

  static Future<Directory> logDirectory({
    String? documentsDirectory,
    bool create = false,
  }) => _subdirectory(
    logFolderName,
    documentsDirectory: documentsDirectory,
    create: create,
  );

  static Future<File> dataFile({String? documentsDirectory}) async {
    final dir = await root(documentsDirectory: documentsDirectory);
    return File('${dir.path}${Platform.pathSeparator}$dataFileName');
  }

  /// V3.7.x：旧版直接放在文档根目录的数据文件。
  ///
  /// 仅用于升级时一次性只读检测/复制；新版本不会继续使用旧位置。
  static Future<File> legacyDataFile({String? documentsDirectory}) async {
    final docs = await _documents(documentsDirectory: documentsDirectory);
    return File('${docs.path}${Platform.pathSeparator}$dataFileName');
  }

  static Future<File> legacyBackupFile({String? documentsDirectory}) async {
    final docs = await _documents(documentsDirectory: documentsDirectory);
    return File(
      '${docs.path}${Platform.pathSeparator}$dataFileName.bak',
    );
  }

  static Future<File> authGuardFile({String? documentsDirectory}) async {
    final dir = await root(documentsDirectory: documentsDirectory);
    return File('${dir.path}${Platform.pathSeparator}$authGuardFileName');
  }
}
