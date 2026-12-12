import 'dart:async';
/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.12
 * 创建日期 (Created): 2026-10-24
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'storage_service.dart';
import 'atomic_file.dart';

/// 加密文本文件：与主数据文件相同的 LRX3 方案，用于操作日志/错误日志。
///
/// - 每条“记录”单独加密后以一行 Base64 写入；只追加一行，不重写整份；
/// - 读取时逐行解密；无法解密的行会被跳过；
/// - 错误日志一个条目本身是多行文本，加密后仍是一行密文。
class EncryptedTextFileContent {
  const EncryptedTextFileContent(
    this.lines,
    this.skippedLines, {
    this.rawLines = const [],
  });

  final List<String> lines;
  final int skippedLines;

  /// 原始密文行（与 [lines] 不同：包含无法解密的坏行），供安全重写时保留坏行。
  final List<String> rawLines;

  bool get hasUndecodableLines => skippedLines > 0;
}

class EncryptedTextFile {
  EncryptedTextFile._();

  static String _encode(String plain) => StorageService.encodeLocalText(plain);

  /// 把一条明文加密成一行密文（供单文件日志整体重写）。
  static String encodeLine(String plain) => _encode(plain);

  static String? _decode(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    return StorageService.decodeLocalText(trimmed);
  }

  /// 解密单行；无法解密返回 null。供日志清理保留坏行时复用。
  static String? decodeLine(String line) => _decode(line);

  /// 按原始密文行重写文件；坏行原样保留，不做二次加密。
  static Future<void> rewriteRawLines(
    File file,
    List<String> rawLines,
  ) async {
    await file.parent.create(recursive: true);
    final content = rawLines.isEmpty ? '' : '${rawLines.join('\n')}\n';
    await AtomicFile.writeString(file.path, content);
  }

  /// 按行流式重写：只保留 [keep] 返回 true 的原始密文行。
  ///
  /// 审计 P3-24：旧实现把整份日志读进内存再拼字符串，日志涨到几十万行时
  /// 清理会占几百 MB。这里逐行读取、逐行写临时文件，内存只与单行有关；
  /// 没有要删除的行时不触碰原文件。
  static Future<int> rewriteRawLinesStreamed(
    File file,
    bool Function(String raw) keep,
  ) async {
    await file.parent.create(recursive: true);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final temp = File('${file.path}.stream-$stamp.tmp');
    IOSink? sink;
    var removed = 0;
    try {
      // 与旧实现一致：内容不是合法 UTF-8 时**清理中止**（A-23：读失败必须上抛），
      // 否则坏字节会被当成"无法解密的行"永久保留，日志再也收缩不了。
      final lines = file
          .openRead()
          .transform(const Utf8Decoder())
          .transform(const LineSplitter());
      await for (final raw in lines) {
        if (raw.isEmpty) continue;
        if (keep(raw)) {
          sink ??= temp.openWrite();
          sink.writeln(raw);
        } else {
          removed++;
        }
      }
      // 审计 C-05：sink 只在"需要保留某行"时才懒创建，所以**每一行都过期**时
      // 既不 adopt 也不改动原文件，却照样返回 removed，调用方据此提示"已清理
      // N 条"，实际一个字节都没删。这里在确实有删除时兜底创建临时文件（保留 0
      // 行 → 空文件），保证结果一定落地。
      if (removed > 0 && sink == null) {
        sink = temp.openWrite();
      }
      if (sink != null) {
        await sink.flush();
        await sink.close();
        sink = null;
        if (removed > 0) await AtomicFile.adoptTempFile(temp, file.path);
      }
      return removed;
    } on FormatException catch (error) {
      throw FileSystemException(
        '日志内容不是有效的 UTF-8，已中止清理（原文件未改动）：${error.message}',
        file.path,
      );
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } on Object catch (_) {}
      }
      try {
        if (await temp.exists()) await temp.delete();
      } on Object catch (_) {}
    }
  }

  /// 追加一条记录。
  ///
  /// 审计 P3：追加本身不是原子的，进程崩溃可能留下半行。旧实现直接接着写，
  /// 新行会被拼到半行后面，导致**两条一起解不开**。这里先检查文件是否以
  /// 换行结尾，不是就补一个换行，把损坏限制在原来那一行。
  /// 审计 K-D-06：同一文件的追加必须串行。旧实现并发调用时两条记录可能
  /// 交错写入，产生解不开的半行；这里按路径排队，后一条等前一条落盘。
  static final Map<String, Future<void>> _appendQueues =
      <String, Future<void>>{};

  static Future<void> appendLine(File file, String plainLine) {
    final path = file.path;
    final previous = _appendQueues[path] ?? Future<void>.value();
    final next = previous.then(
      (_) => _appendLineNow(file, plainLine),
      onError: (_) => _appendLineNow(file, plainLine),
    );
    _appendQueues[path] = next;
    // 用 then(onError:) 而不是 whenComplete：后者会再派生一个 Future，
    // 队列里的失败就成了无人监听的未处理异常（测试里表现为 teardown 后报错）。
    unawaited(
      next.then<void>(
        (_) {
          if (identical(_appendQueues[path], next)) _appendQueues.remove(path);
        },
        onError: (Object _) {
          if (identical(_appendQueues[path], next)) _appendQueues.remove(path);
        },
      ),
    );
    return next;
  }

  static Future<void> _appendLineNow(File file, String plainLine) async {
    await file.parent.create(recursive: true);
    var prefix = '';
    if (await file.exists() && await file.length() > 0) {
      final raf = await file.open();
      try {
        await raf.setPosition(await raf.length() - 1);
        final last = await raf.read(1);
        if (last.isEmpty || last.first != 0x0A) prefix = '\n';
      } finally {
        await raf.close();
      }
    }
    await file.writeAsString(
      '$prefix${_encode(plainLine)}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  /// 逐行解密读取。无法解密的行会被跳过并写一条 debug 日志。
  /// 调用方在重写整份文件前应改用 [readLinesDetailed]，避免把坏行永久抹掉。
  static Future<List<String>> readLines(File file) async {
    final result = await readLinesDetailed(file);
    return result.lines;
  }

  /// 逐行解密读取，并返回无法解密的坏行数量（审计 P2-3）。
  static Future<EncryptedTextFileContent> readLinesDetailed(File file) async {
    if (!await file.exists()) {
      return const EncryptedTextFileContent(<String>[], 0);
    }
    // 审计 K-D-05：逐行解码，不再把整份日志一次性读进内存；
    // 编码损坏时仍抛 FormatException（调用方依赖它中止清理）。
    final result = <String>[];
    final rawLines = <String>[];
    var skipped = 0;
    try {
      await for (final raw in file
          .openRead()
          .transform(const Utf8Decoder())
          .transform(const LineSplitter())) {
        final line = raw.trimRight();
        if (line.trim().isEmpty) continue;
        rawLines.add(line);
        final decoded = _decode(line);
        if (decoded != null) {
          result.add(decoded);
        } else {
          skipped++;
        }
      }
    } on FormatException catch (error) {
      // 审计 A-23：读失败必须上抛，并保持 FileSystemException 的形状，
      // 界面导出/清理入口据此提示"日志文件损坏或被占用"。
      throw FileSystemException(
        '日志内容不是有效的 UTF-8，已中止读取（原文件未改动）：$error',
        file.path,
      );
    }
    if (skipped > 0) {
      debugPrint('加密文本有 $skipped 行无法解密，已跳过：${file.path}');
    }
    return EncryptedTextFileContent(result, skipped, rawLines: rawLines);
  }

  /// 读取整份文本（用于日志导出）。
  /// 有坏行时在导出内容顶部留一行提示，避免用户以为日志完整。
  static Future<String> readAllText(File file) async {
    final content = await readLinesDetailed(file);
    final lines = content.lines;
    if (content.skippedLines > 0) {
      lines.insert(0, '[导出提示] 有 ${content.skippedLines} 行日志无法解密，已跳过。');
    }
    return lines.isEmpty ? '' : '${lines.join('\n')}\n';
  }
}
