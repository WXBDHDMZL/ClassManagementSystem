/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.9
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/storage_service.dart';

import 'test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory storageRoot;

  setUp(() {
    storageRoot = createStorageTestRoot('cms_record_save_latency');
    StorageService.debugDataKeyOverride = Uint8List.fromList(
      List<int>.generate(32, (i) => i + 1),
    );
    StorageService.debugResetKey();
    StorageService.debugSaveCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationDocumentsDirectory'
              ? storageRoot.parent.path
              : null,
        );
  });

  tearDown(() async {
    StorageService.debugDataKeyOverride = null;
    StorageService.debugResetKey();
    StorageService.debugForceSaveFailure = false;
    StorageService.debugSaveCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await deleteStorageTestRoot(storageRoot);
  });

  test('addRecord 已排队写盘时，saveNow 不再重复写一遍整库', () async {
    final provider = AppDataProvider();
    await provider.initialize();
    provider.appData.setStudents(const ['张三']);

    // 先把初始状态写盘，再清零计数，确保只统计本次记录。
    expect(await provider.saveNow(), isTrue);
    StorageService.debugSaveCount = 0;

    final record = provider.addRecord(
      '张三',
      '表扬',
      const ['积极举手'],
      'class',
      '',
      date: '2026-11-30',
    );
    expect(record, isNotNull);

    // 记录弹窗的落盘等待：此前这里会让同一次变更连写两遍。
    expect(await provider.saveNow(), isTrue);
    expect(StorageService.debugSaveCount, 1);
  });

  test('只改内存、没有排队写盘时，saveNow 仍会补写一次', () async {
    final provider = AppDataProvider();
    await provider.initialize();
    provider.appData.setStudents(const ['李四']);
    expect(await provider.saveNow(), isTrue);

    StorageService.debugSaveCount = 0;
    provider.appData.setStudents(const ['李四', '王五']);
    expect(await provider.saveNow(), isTrue);
    expect(StorageService.debugSaveCount, 1);
  });

  test('写盘失败后再次 saveNow 会真正重试，而不是误以为还在队列里', () async {
    final provider = AppDataProvider();
    await provider.initialize();
    provider.appData.setStudents(const ['赵六']);
    expect(await provider.saveNow(), isTrue);

    StorageService.debugSaveCount = 0;
    StorageService.debugForceSaveFailure = true;
    expect(
      provider.addRecord(
        '赵六',
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      ),
      isNotNull,
    );
    expect(await provider.saveNow(), isFalse);

    StorageService.debugForceSaveFailure = false;
    expect(await provider.saveNow(), isTrue);
    expect(StorageService.debugSaveCount, 2);
  });
}
