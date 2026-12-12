/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-10-01
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// 原子写文件：同一目标的写入串行化 + "唯一临时文件 → rename 覆盖"。
///
/// 背景（P1-4/N4 修复）：此前的写法是"先 delete 主文件、再 rename"，实测 25/25 次
/// 存在主文件短暂不存在的时间窗，此刻掉电/进程被杀主文件即消失。经实验验证
/// Dart 的 `File.rename` 在 Windows 上可直接覆盖已存在文件，因此**不再需要删除**。
class AtomicFile {
  AtomicFile._();

  /// 测试专用：rename 故障注入（null = 正常执行 `temp.rename(path)`）。
  ///
  /// 用途（审查 L10）："写入中断"是数据安全的核心不变量，此前无任何守护。
  /// 测试可让注入实现在前若干次抛 [FileSystemException]（模拟杀软/索引器占用）、
  /// 之后放行，或**始终抛出**验证"原文件不被截断 + 临时文件被清理 + 异常上抛"。
  @visibleForTesting
  static Future<void> Function(File tempFile, String targetPath)?
  debugRenameOverride;

  static final Map<String, Future<void>> _queues = <String, Future<void>>{};

  /// 清理目录里超过 [minAge] 的 `.tmp` 残留（审计 K-D-09）。
  ///
  /// 进程在写入中途被杀时，临时文件会一直留在数据/日志目录里。
  static Future<int> cleanupStaleTemps(
    Directory directory, {
    Duration minAge = const Duration(hours: 24),
  }) async {
    if (!await directory.exists()) return 0;
    var removed = 0;
    final now = DateTime.now();
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.tmp')) continue;
      try {
        final stat = await entity.stat();
        if (now.difference(stat.modified) < minAge) continue;
        await entity.delete();
        removed++;
      } on Object catch (_) {
        // 被占用/权限不足的残留不影响启动，下次再清。
      }
    }
    return removed;
  }

  /// 原子写入文本：同一 [path] 的多次调用按顺序串行执行。
  static Future<void> writeString(String path, String content) {
    return _write(
      path,
      () =>
          _writeTemp(path, (temp) => temp.writeAsString(content, flush: true)),
    );
  }

  /// 原子写入字节。
  static Future<void> writeBytes(String path, List<int> bytes) {
    return _write(
      path,
      () => _writeTemp(path, (temp) => temp.writeAsBytes(bytes, flush: true)),
    );
  }

  /// 原子复制：把 [sourcePath] 复制到 [destPath]（同目标写入串行化 + 临时文件 rename）。
  ///
  /// G-21：备份 `.bak` 此前用 `file.copy` 直接覆盖，中途掉电/进程被杀会留下**截断的
  /// .bak**；下次主文件损坏时它解析失败，等于丢掉最后一份可用备份。
  static Future<void> copyAtomic(String sourcePath, String destPath) {
    return _write(
      destPath,
      () => _writeTemp(destPath, (temp) async {
        final copied = await File(sourcePath).copy(temp.path);
        // C1-1-D-01：File.copy 只保证数据交给 OS，掉电时备份/快照可能
        // 变成 0 字节或截断。复制后显式 flush 到磁盘再 rename。
        final raf = await copied.open(mode: FileMode.append);
        try {
          await raf.flush();
          debugCopyFlushCount++;
        } finally {
          await raf.close();
        }
      }),
    );
  }

  /// 仅供测试：确认 copyAtomic 在 rename 前执行了落盘。
  @visibleForTesting
  static int debugCopyFlushCount = 0;

  /// 接管一个已经写好的临时文件：与普通写入共用同一条队列，再原子 rename。
  ///
  /// 审计 P3-24：日志清理要按行流式重写，不能先把整份日志读进内存，
  /// 因此由调用方把流式内容写进临时文件，这里只负责最后一步的原子替换。
  static Future<void> adoptTempFile(File temp, String path) {
    return _write(path, () async {
      await _ensureParent(path);
      await _renameWithRetry(temp, path);
    });
  }

  /// 原子换名：把**已经完整落盘**的 [sourcePath] 直接 rename 成 [destPath]。
  ///
  /// 与 [copyAtomic] 的区别是不复制内容（同卷内近似 O(1)，不再多写一份整库
  /// 数据）；适用于"快照本身已写好并 flush，只差换成正式文件名"的场景。
  ///
  /// 与 [adoptTempFile] 的区别是**重试耗尽后不删除源文件**：调用方在换名失败
  /// 时还要退回复制路径，源文件是唯一可用的中间态，删掉等于把快照丢了。
  static Future<void> moveAtomic(String sourcePath, String destPath) {
    return _write(destPath, () async {
      await _ensureParent(destPath);
      await _renameWithRetry(
        File(sourcePath),
        destPath,
        deleteOnExhaustion: false,
      );
    });
  }

  /// 在目标同目录下写临时文件并 rename 覆盖目标。
  ///
  /// 审计 A-22：此前只有 rename 阶段（且只对 [FileSystemException]）会清理临时文件，
  /// 写入/复制阶段抛错（磁盘满、权限不足、源文件被删）会把 `*.tmp` 永久留在数据目录。
  /// 这里把清理范围扩大到整个"写临时文件 → rename"流程，且任何异常都上抛。
  static Future<void> _writeTemp(
    String path,
    Future<void> Function(File temp) writeBody,
  ) async {
    await _ensureParent(path);
    // B-39：临时文件在"写完 → rename"之间被外部进程清掉时，Windows 上
    // `rename` 会报 PathNotFoundException（errno=2/3），保存/备份快照因此
    // 偶发失败（实测出现在"整包并发 + 杀软/索引器活动"场景，隔离运行
    // 18 次以上均不复现）。这里对"临时文件消失"这一类错误**重新生成临时
    // 文件再试一次**（writeBody 是幂等的：写字符串/字节或从源文件复制），
    // 其余错误立即上抛，语义不变。
    Object? lastError;
    StackTrace? lastStack;
    for (var pass = 0; pass < 2; pass++) {
      final temp = File(
        '$path.${DateTime.now().microsecondsSinceEpoch}'
        '${DateTime.now().microsecond}.tmp',
      );
      try {
        await writeBody(temp);
        await _renameWithRetry(temp, path);
        return;
      } on Object catch (error, stack) {
        lastError = error;
        lastStack = stack;
        try {
          if (await temp.exists()) await temp.delete();
        } on Object catch (_) {
          // 清理失败不掩盖原始异常。
        }
        if (pass == 0 && _tempFileVanished(error)) continue;
        break;
      }
    }
    Error.throwWithStackTrace(lastError!, lastStack!);
  }

  /// 是否为"临时文件/目录已被外部清理"类错误（Windows errno 2/3）。
  static bool _tempFileVanished(Object error) {
    if (error is! FileSystemException) return false;
    final code = error.osError?.errorCode;
    return code == 2 || code == 3;
  }

  /// 目标目录不存在时先建：目录被清理/首次运行/路径切换后，
  /// 否则临时文件写入直接抛 `PathNotFoundException`，本次保存静默失败。
  static Future<void> _ensureParent(String path) async {
    final parent = File(path).parent;
    if (!await parent.exists()) await parent.create(recursive: true);
  }

  static Future<void> _write(String path, Future<void> Function() task) {
    final previous = _queues[path] ?? Future<void>.value();
    final run = previous.then((_) => task());
    // 队尾兜底：任何一次失败都不阻断后续写入。
    final tail = run.then((_) {}, onError: (_) {});
    _queues[path] = tail;
    // G-22：队尾完成后若仍是本队尾（期间没有更新写入入队）就移除该条目 —— 此前
    // `_queues` 只增不删，按时间戳生成临时路径的调用方会让 Map 无限增长。
    tail.whenComplete(() {
      if (identical(_queues[path], tail)) _queues.remove(path);
    });
    return run;
  }

  /// Windows 上目标文件可能被杀毒软件/索引器短暂占用导致 rename 拒绝访问，
  /// 这里做有限次退避重试（实测 errno=5 为偶发）。
  ///
  /// [deleteOnExhaustion] 为 false 时，重试耗尽后**保留源文件**（用于
  /// [moveAtomic]：源文件是调用方还要退回复制路径的中间态）。
  static Future<void> _renameWithRetry(
    File temp,
    String path, {
    bool deleteOnExhaustion = true,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final override = debugRenameOverride;
        if (override != null) {
          await override(temp, path);
        } else {
          await temp.rename(path);
        }
        return;
      } on FileSystemException catch (error) {
        // B-39：临时文件已经不存在（被外部清理）时，重试 rename 没有意义
        // （同一个源文件不会自己回来），立即上抛交给 `_writeTemp` 重建临时
        // 文件再试一次；否则会白等 6 次退避（约 300ms）后才走到重建路径。
        if (_tempFileVanished(error)) rethrow;
        if (attempt >= 5) {
          // 修复（1.30）：重试耗尽后清掉临时文件 —— 此前每次保存失败都在
          // 文档目录留下一个 .tmp（被杀毒软件占用时反复失败会持续堆积）。
          if (deleteOnExhaustion) {
            try {
              if (await temp.exists()) await temp.delete();
            } catch (_) {
              // 清理失败不影响主流程。
            }
          }
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 20 * (attempt + 1)));
      }
    }
  }
}
