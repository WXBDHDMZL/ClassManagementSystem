// B-39 专项：临时文件在 rename 之前被外部进程清掉时的自愈能力。
//
// 背景：`AtomicFile` 的写入流程是"写临时文件 → rename 覆盖目标"。Windows 上
// 杀毒软件/索引器/目录清理可能在两步之间把 `*.tmp` 删掉，`rename` 于是抛
// `PathNotFoundException`（errno=2/3），表现为"保存偶发失败、.bak 快照偶发
// 提升失败"。整包并发跑测试时实测出现过两次（隔离运行 18 次以上不复现）。
//
// 修复策略：只对"临时文件消失"这一类错误重新生成临时文件再试一次，
// 其它错误立即上抛 —— 既不吞错，也不放宽任何断言。
//
// 只使用临时目录，绝不接触真实班级数据。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/atomic_file.dart';

import 'test_helpers.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = createStorageTestRoot('cms_atomic_retry');
  });

  tearDown(() async {
    AtomicFile.debugRenameOverride = null;
    await deleteStorageTestRoot(tempDir);
  });

  /// 目录里残留的临时文件（`*.tmp`）。
  List<String> leftoverTemps(Directory dir) {
    if (!dir.existsSync()) return const <String>[];
    return dir
        .listSync()
        .whereType<File>()
        .map((file) => file.path)
        .where((path) => path.endsWith('.tmp'))
        .toList();
  }

  FileSystemException vanishedError(String path) => FileSystemException(
        'Cannot rename file',
        path,
        const OSError('系统找不到指定的文件。', 2),
      );

  test('临时文件被外部删除时：重建临时文件并重试一次，最终写入成功', () async {
    final target = '${tempDir.path}/class_management_data.enc';
    var calls = 0;
    AtomicFile.debugRenameOverride = (temp, path) async {
      calls++;
      if (calls == 1) {
        // 模拟"rename 前临时文件已被外部清理"：删掉它再报 errno=2。
        if (await temp.exists()) await temp.delete();
        throw vanishedError(path);
      }
      await temp.rename(path);
    };

    await AtomicFile.writeString(target, 'hello');

    expect(calls, 2, reason: '消失类错误应只重试一次');
    expect(await File(target).readAsString(), 'hello');
    expect(leftoverTemps(tempDir), isEmpty, reason: '不得留下临时文件');
  });

  test('原子复制同样自愈：源文件内容完整落到目标', () async {
    final source = '${tempDir.path}/source.bin';
    final target = '${tempDir.path}/source.bin.bak.next';
    await File(source).writeAsString('备份内容');
    var calls = 0;
    AtomicFile.debugRenameOverride = (temp, path) async {
      calls++;
      if (calls == 1) {
        if (await temp.exists()) await temp.delete();
        throw vanishedError(path);
      }
      await temp.rename(path);
    };

    await AtomicFile.copyAtomic(source, target);

    expect(calls, 2);
    expect(await File(target).readAsString(), '备份内容');
    expect(leftoverTemps(tempDir), isEmpty);
  });

  test('非"临时文件消失"的错误不重试，原样上抛且不留临时文件', () async {
    final target = '${tempDir.path}/class_management_data.enc';
    var calls = 0;
    AtomicFile.debugRenameOverride = (temp, path) async {
      calls++;
      throw FileSystemException(
        'Cannot rename file',
        path,
        const OSError('另一个程序正在使用此文件，进程无法访问。', 32),
      );
    };

    await expectLater(
      AtomicFile.writeString(target, 'hello'),
      throwsA(isA<FileSystemException>()),
    );

    expect(calls, 6, reason: '占用类错误仍走原有 6 次退避重试');
    expect(await File(target).exists(), isFalse);
    expect(leftoverTemps(tempDir), isEmpty);
  });
}
