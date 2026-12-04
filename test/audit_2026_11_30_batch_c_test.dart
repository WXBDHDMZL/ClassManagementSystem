import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/app_theme.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/storage_service.dart';
import 'package:class_management_system/widgets/record_dialog.dart';

import 'test_helpers.dart';

void main() {
  group('审计 K-R-08：批量追加按名单去重', () {
    test('重复姓名只写一条，未命中的姓名被跳过', () {
      final provider = providerWithStudents(const ['张三', '李四']);
      addTearDown(() => flushWrites(provider));

      final added = provider.addRecordsForStudents(
        const ['张三', '张三', '李四'],
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      );

      expect(added, 2);
      final records = provider.appData.recordsByDate['2026-11-30'] ?? [];
      expect(records.map((r) => r.studentName).toList(), ['张三', '李四']);
    });
  });

  group('审计 K-R-03：记录操作失败必须给出具体原因', () {
    test('删除不存在的记录：提示"未找到"，不是笼统失败', () {
      final provider = providerWithStudents(const ['张三']);
      addTearDown(() => flushWrites(provider));

      final ok = provider.deleteRecord('no-such-id');

      expect(ok, isFalse);
      expect(provider.lastRecordMutationError, contains('未找到该记录'));
    });

    test('修改不存在的记录：提示"未找到"', () {
      final provider = providerWithStudents(const ['张三']);
      addTearDown(() => flushWrites(provider));

      final ok = provider.updateRecord(
        'missing',
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      );

      expect(ok, isFalse);
      expect(provider.lastRecordMutationError, contains('未找到该记录'));
    });

    test('成功写入会清掉上一次的错误文案', () {
      final provider = providerWithStudents(const ['张三']);
      addTearDown(() => flushWrites(provider));
      provider.deleteRecord('no-such-id');
      expect(provider.lastRecordMutationError, isNotNull);

      final added = provider.addRecord(
        '张三',
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      );

      expect(added, isNotNull);
      expect(provider.lastRecordMutationError, isNull);
    });
  });

  group('审计 K-R-01：只有真实落盘成功才提示"保存成功"', () {
    test('未初始化存储时保持旧行为（内存态直接成功）', () {
      final provider = providerWithStudents(const ['张三']);
      addTearDown(() => flushWrites(provider));

      expect(provider.storageInitialized, isFalse);
      final added = provider.addRecord(
        '张三',
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      );

      expect(added, isNotNull);
      expect(provider.lastRecordMutationError, isNull);
    });
  });
  group('审计 K-R-01（E2）：已初始化存储但写盘失败时，弹窗不关闭并如实报错', () {
    late Directory storageRoot;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      storageRoot = createStorageTestRoot('cms_kr01_save_fail');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => call.method == 'getApplicationDocumentsDirectory'
            ? storageRoot.parent.path
            : null,
      );
    });

    tearDown(() async {
      StorageService.debugForceSaveFailure = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      await deleteStorageTestRoot(storageRoot);
    });

    testWidgets('提交记录 -> 保存失败 -> 弹窗保留 + 提示"记录未能写入磁盘"', (tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final provider = AppDataProvider();
      // 真实文件 IO 必须离开 fake async 区，否则会永久挂起。
      await tester.runAsync(() => provider.initialize());
      provider.appData.setStudents(const ['张三']);
      expect(provider.storageInitialized, isTrue);

      StorageService.debugForceSaveFailure = true;
      addTearDown(() async {
        StorageService.debugForceSaveFailure = false;
        await flushWrites(provider);
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<AppDataProvider>.value(
          value: provider,
          child: testApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: RecordDialog(
                studentName: '张三',
                targetDate: '2026-11-30',
                isAppend: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 原因必填：先选一个原因，确保提交会走到"写盘"这一步。
      await tester.tap(find.text('讲话').first);
      await tester.pump();
      await tester.tap(find.text('确认'));
      // 顶部通知带常驻动画，pumpAndSettle 会一直等下去；用固定时长推进。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('记录未能写入磁盘，请检查磁盘空间或目录权限后重试'), findsOneWidget);
      // 弹窗仍在：用户的数据没有落盘，不能给出"已保存"的假象。
      expect(find.byType(RecordDialog), findsOneWidget);
      expect(find.text('确认'), findsOneWidget);
      // 落盘失败后内存已回滚：重试不会写出两条重复记录。
      expect(provider.appData.recordsByDate['2026-11-30'] ?? const [], isEmpty);
    });
  });

}
