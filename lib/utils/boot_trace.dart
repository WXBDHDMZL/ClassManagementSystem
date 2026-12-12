/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.10
 * 创建日期 (Created): 2026-11-30
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:io';

import 'package:flutter/foundation.dart';

/// 启动诊断（明文）。
///
/// 背景：数据密钥初始化失败时，加密日志写不进去，`appendErrorLog` 又是
/// 静默降级，于是"双击后界面空白/卡住"在现场没有任何线索（审计 P3-29）。
/// 这里在与加密体系无关的位置（`%LOCALAPPDATA%\班级管理系统\启动诊断.log`）
/// 记录启动进度，只写时间、步骤名与路径，不含任何业务数据。
///
/// 写入永远是"尽力而为"：任何异常都被吞掉，绝不影响启动。
class BootTrace {
  BootTrace._();

  static const String folderName = '班级管理系统';
  static const String fileName = '启动诊断.log';

  /// 超过该体积时整体重写，避免无限增长。
  static const int maxBytes = 64 * 1024;

  /// 当前进行到哪一步（看门狗超时时会一起写出来）。
  static String lastStep = '未开始';

  @visibleForTesting
  static Directory? debugDirectoryOverride;

  static Directory? _directory() {
    final override = debugDirectoryOverride;
    if (override != null) return override;
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null || local.isEmpty) return null;
    return Directory('$local${Platform.pathSeparator}$folderName');
  }

  /// 记录一步。失败静默。
  static void step(String text) {
    lastStep = text;
    try {
      final directory = _directory();
      if (directory == null) return;
      if (!directory.existsSync()) directory.createSync(recursive: true);
      final file = File('${directory.path}${Platform.pathSeparator}$fileName');
      if (file.existsSync() && file.lengthSync() > maxBytes) {
        file.writeAsStringSync('', flush: true);
      }
      final now = DateTime.now();
      final stamp = '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:'
          '${now.minute.toString().padLeft(2, '0')}:'
          '${now.second.toString().padLeft(2, '0')}.'
          '${now.millisecond.toString().padLeft(3, '0')}';
      file.writeAsStringSync(
        '$stamp  pid=$pid  $text\n',
        mode: FileMode.append,
        flush: true,
      );
    } on Object catch (_) {
      // 诊断信息写不进去也不能影响启动。
    }
  }
}
