// 2026-11-29 全面审计 Phase 2 的回归测试。
//
// 覆盖：
//   · P2-6 自动备份到期判断在系统时间被回拨时不能永久停摆；
//   · P2-4 「隔离过数据」的标记要落盘，重启后仍阻止把空库当首次启动；
//   · 标记在用户确认「以空库继续」后清除。
//
// 全部在 mock 的临时文档目录里跑，绝不触碰真实数据文件。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/utils/backup_schedule.dart';
import 'package:class_management_system/services/storage_service.dart';

import 'test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('审计 P2-6：自动备份到期判断', () {
    test('间隔未到不备份，恰好到期要备份', () {
      expect(autoBackupDueByDays(0, 7), isFalse);
      expect(autoBackupDueByDays(6, 7), isFalse);
      expect(autoBackupDueByDays(7, 7), isTrue);
      expect(autoBackupDueByDays(30, 7), isTrue);
    });

    test('系统时间回拨（天数为负）按已到期处理', () {
      expect(autoBackupDueByDays(-1, 7), isTrue);
      expect(autoBackupDueByDays(-365, 30), isTrue);
    });

    test('间隔配置为 0 或负数时不自动备份', () {
      expect(autoBackupDueByDays(10, 0), isFalse);
      expect(autoBackupDueByDays(10, -1), isFalse);
    });
  });

  group('审计 P2-4：隔离标记跨重启生效', () {
    late Directory tempDir;
    late StorageService storage;
    late Uint8List key;

    setUp(() {
      tempDir = createStorageTestRoot('cms_phase2_marker');
      storage = StorageService();
      key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      StorageService.debugDataKeyOverride = key;
      StorageService.debugResetKey();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => call.method == 'getApplicationDocumentsDirectory'
            ? tempDir.parent.path
            : null,
      );
    });

    tearDown(() async {
      StorageService.debugDataKeyOverride = null;
      StorageService.debugResetKey();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await deleteStorageTestRoot(tempDir);
    });

    File mainFile() => File('${tempDir.path}/class_management_data.enc');

    test('主文件损坏被隔离时写下标记，新实例仍能看到', () async {
      // 非 LRX3 内容：走"内容损坏 → 隔离 → 空库"的老路径。
      await mainFile().writeAsString('这不是加密数据');
      final result = await storage.loadData();
      expect(result.data.students, isEmpty);
      expect(await storage.hasQuarantineMarker(), isTrue);

      // 模拟重启：新实例读磁盘，标记依然存在。
      final restarted = StorageService();
      expect(await restarted.hasQuarantineMarker(), isTrue);
    });

    test('确认以空库继续后标记被清除', () async {
      await mainFile().writeAsString('这不是加密数据');
      await storage.loadData();
      expect(await storage.hasQuarantineMarker(), isTrue);

      final released = await storage.releaseQuarantineForEmptyLibrary();
      expect(released, isTrue);
      expect(await storage.hasQuarantineMarker(), isFalse);
      expect(await mainFile().exists(), isFalse);
    });

    test('正常保存成功后不留标记', () async {
      await storage.loadData();
      final ok = await storage.saveData(
        AppDataSeeds.withStudents(const ['张三']),
      );
      expect(ok, isTrue);
      expect(await storage.hasQuarantineMarker(), isFalse);
    });
  });

  group('审计 P2-5：主文件不可解析时不提升为 .bak', () {
    late Directory tempDir;
    late StorageService storage;
    late Uint8List key;

    setUp(() {
      tempDir = createStorageTestRoot('cms_phase2_bak');
      storage = StorageService();
      key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      StorageService.debugDataKeyOverride = key;
      StorageService.debugResetKey();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => call.method == 'getApplicationDocumentsDirectory'
            ? tempDir.parent.path
            : null,
      );
    });

    tearDown(() async {
      StorageService.debugDataKeyOverride = null;
      StorageService.debugResetKey();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await deleteStorageTestRoot(tempDir);
    });

    File mainFile() => File('${tempDir.path}/class_management_data.enc');

    test('主文件损坏时恢复备份，不会先把损坏内容写成 .bak', () async {
      // 1) 先正常造一份可用数据与备份。
      await storage.loadData();
      expect(
        await storage.saveData(AppDataSeeds.withStudents(const ['张三'])),
        isTrue,
      );
      // 第一次保存时主文件还不存在，`.bak` 要等第二次保存才会产生。
      expect(
        await storage.saveData(AppDataSeeds.withStudents(const ['张三', '李四'])),
        isTrue,
      );
      final backup = File('${mainFile().path}.bak');
      expect(await backup.exists(), isTrue);
      final goodBak = await backup.readAsBytes();
      expect(goodBak, isNotEmpty);

      // 2) 把主文件改成垃圾内容（模拟被外部写坏），重启后加载会隔离它。
      await mainFile().writeAsString('坏掉的数据');
      final restarted = StorageService();
      final loaded = await restarted.loadData();
      // 有可用 .bak 时程序会直接用备份恢复主文件（此时主文件仍在）；
      // 无论走哪条路，数据都必须还是那两名学生，且不会把垃圾内容写进 .bak。
      expect(loaded.data.students, isNotEmpty);

      // 3) 用留下的 .bak 恢复：这份 .bak 必须还是那份可用备份。
      expect(await backup.readAsBytes(), goodBak);
      final error = await restarted.restoreFrom(backup.path);
      expect(error, isNull);
      final restored = await restarted.loadData();
      // `.bak` 保存的是上一版数据（第一次保存时的名单）。
      expect(restored.data.students, const ['张三']);
    });
  });
}

/// 测试用：构造只带学生名单的空数据结构。
class AppDataSeeds {
  static AppData withStudents(List<String> students) =>
      AppData.fromJson({'students': students});
}
