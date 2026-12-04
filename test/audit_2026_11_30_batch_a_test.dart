// 审查 2026-11-30（第二轮）批次 A 数据安全的行为测试：
//   K-D-01 从备份恢复前，必须把"当前主文件"另存快照（选中较旧 .bak 时主文件才是最新数据）。
//   K-D-02 用 .bak 覆盖前必须隔离打不开的主文件（由 storage_corrupt_isolation_test 覆盖）。
//   K-D-03 清理 .bak.next 前必须确认 .bak 仍可用，否则先把快照提升成 .bak。
//
// 全部走 mock 的临时文档目录，绝不触碰真实数据文件。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/services/storage_service.dart';

import 'test_helpers.dart';

void main() {
  late Directory tempDir;
  late StorageService storage;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = createStorageTestRoot('cms_kd_batch_a');
    storage = StorageService();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => call.method == 'getApplicationDocumentsDirectory'
          ? tempDir.parent.path
          : null,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    await deleteStorageTestRoot(tempDir);
  });

  File mainFile() => File('${tempDir.path}/class_management_data.enc');

  List<File> snapshots() => tempDir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.contains('.enc.pre_restore_'))
      .toList();

  group('K-D-01 恢复前给主文件留快照', () {
    test('从 .bak 恢复时，最新主文件被另存为 pre_restore 快照', () async {
      // 主文件 = 最新数据；.bak = 较旧数据。
      await storage.saveData(
        AppData.fromJson(const {'students': ['最新张三']}),
      );
      await storage.saveData(
        AppData.fromJson(const {'students': ['更新李四']}),
      );
      final bak = File('${mainFile().path}.bak');
      expect(await bak.exists(), isTrue, reason: '第二次保存应产生 .bak');

      // 覆盖前的主文件原文，用于比对快照。
      final mainBefore = await mainFile().readAsString();

      // 用户从备份列表里挑中较旧的 .bak 恢复。
      final error = await storage.restoreFrom(bak.path);
      expect(error, isNull);

      final saved = snapshots();
      expect(saved, hasLength(1), reason: '恢复前必须留一份主文件快照');
      expect(storage.lastRestoreSnapshotPath, saved.single.path);

      // 快照必须逐字节等于"覆盖前的主文件"（即最新数据），而不是恢复后的内容。
      expect(await saved.single.readAsString(), mainBefore);

      // 主文件已变成备份内容。
      final restored = await StorageService().loadData();
      expect(restored.data.students, contains('最新张三'));
      expect(restored.data.students, isNot(contains('更新李四')));
    });

    test('主文件不存在时恢复不产生空快照', () async {
      final backupText = await storage.encodeForTest(
        AppData.fromJson(const {'students': ['备份王五']}),
      );
      final backup = File('${tempDir.path}/手动备份.enc');
      await backup.writeAsString(backupText);
      expect(await mainFile().exists(), isFalse);

      expect(await storage.restoreFrom(backup.path), isNull);
      expect(snapshots(), isEmpty, reason: '没有主文件就没有可快照的内容');
      expect(storage.lastRestoreSnapshotPath, isNull);
    });

    test('从主文件自身恢复不留快照（内容相同，无回滚价值）', () async {
      await storage.saveData(
        AppData.fromJson(const {'students': ['张三']}),
      );
      final copy = File('${tempDir.path}/同一份.enc');
      await copy.writeAsString(await mainFile().readAsString());

      expect(await storage.restoreFrom(mainFile().path), isNull);
      expect(snapshots(), isEmpty);
    });

    test('快照只保留最近 3 份，避免数据目录无限增长', () async {
      for (var i = 0; i < 5; i++) {
        await storage.saveData(
          AppData.fromJson({'students': ['第$i次']}),
        );
        final backupText = await storage.encodeForTest(
          AppData.fromJson({'students': ['备份$i']}),
        );
        final backup = File('${tempDir.path}/备份_$i.enc');
        await backup.writeAsString(backupText);
        // 时间戳精度到秒：同一秒内的多次恢复会复用同一文件名，这里加延时
        // 保证 5 次快照各占一个文件名。
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(await storage.restoreFrom(backup.path), isNull);
      }
      expect(snapshots().length, lessThanOrEqualTo(3));
    });
  });

  group('K-D-03 清理 .bak.next 前保护可用快照', () {
    test('.bak 缺失时，可解析的 .bak.next 被提升为 .bak 而不是删掉', () async {
      final text = await storage.encodeForTest(
        AppData.fromJson(const {'students': ['快照里的赵六']}),
      );
      final next = File('${mainFile().path}.bak.next');
      await next.writeAsString(text);
      // 主文件正常、.bak 不存在。
      await mainFile().writeAsString(
        await storage.encodeForTest(
          AppData.fromJson(const {'students': ['主文件张三']}),
        ),
      );

      final result = await StorageService().loadData();
      expect(result.data.students, contains('主文件张三'));

      expect(await next.exists(), isFalse, reason: '.bak.next 应被清理');
      final bak = File('${mainFile().path}.bak');
      expect(await bak.exists(), isTrue,
          reason: '.bak 缺失时快照必须先提升为 .bak，不能直接删');
      expect(await bak.readAsString(), text);
    });

    test('.bak 完好时直接清理 .bak.next（保持原语义）', () async {
      final bakText = await storage.encodeForTest(
        AppData.fromJson(const {'students': ['旧备份']}),
      );
      final bak = File('${mainFile().path}.bak');
      await bak.writeAsString(bakText);
      final next = File('${mainFile().path}.bak.next');
      await next.writeAsString(bakText);
      await mainFile().writeAsString(
        await storage.encodeForTest(
          AppData.fromJson(const {'students': ['主文件']}),
        ),
      );

      await StorageService().loadData();

      expect(await next.exists(), isFalse);
      expect(await bak.readAsString(), bakText);
    });

    test('.bak 与 .bak.next 都解不开时保留现场', () async {
      final bak = File('${mainFile().path}.bak');
      await bak.writeAsString('坏备份');
      final next = File('${mainFile().path}.bak.next');
      await next.writeAsString('坏快照');
      await mainFile().writeAsString(
        await storage.encodeForTest(
          AppData.fromJson(const {'students': ['主文件']}),
        ),
      );

      await StorageService().loadData();

      expect(await next.exists(), isTrue, reason: '两份都不可用时必须保留待人工处理');
      expect(await bak.readAsString(), '坏备份');
    });
  });
}
