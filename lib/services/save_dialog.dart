/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'atomic_file.dart';

/// 弹出“另存为”对话框，并把 [bytes] 原子写入用户选择的位置。
///
/// 背景（file_picker 13 起）：`FilePicker.saveFile` 由插件自己写文件、只返回
/// `Uri`，不再返回可写路径。为了保留审计 P1-4 的原子写保证（掉电/被杀进程
/// 不会留下半个文件），这里先用空内容让对话框确定目标路径，再用
/// [AtomicFile.writeBytes] 覆盖写入完整内容。
///
/// 返回最终文件路径；用户取消时返回 `null`。
Future<String?> saveBytesWithDialog({
  required String fileName,
  required List<int> bytes,
  required String dialogTitle,
  String mimeType = 'application/octet-stream',
}) async {
  final uri = await FilePicker.saveFile(
    fileName: fileName,
    // 占位内容：插件只负责建文件与返回路径，真正的内容由下面的原子写写入。
    bytes: Uint8List(0),
    mimeType: mimeType,
    dialogTitle: dialogTitle,
  );
  if (uri == null) return null;
  if (uri.scheme != 'file') {
    throw StateError('不支持的保存位置：${uri.scheme}');
  }
  final target = uri.toFilePath();
  await AtomicFile.writeBytes(target, bytes);
  return target;
}