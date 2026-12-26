/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.12
 * 创建日期 (Created): 2026-12-26
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/reason_library.dart';
import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/storage_service.dart';
import 'package:class_management_system/services/transfer_service.dart';

import 'test_helpers.dart';

StudentRecord _record({
  String id = 'p0-1-record',
  String studentName = '李四',
  String? date = '2026-10-04',
}) {
  return StudentRecord(
    id: id,
    studentName: studentName,
    operationType: '表扬',
    reasons: '积极举手',
    periodKey: '',
    periodName: '',
    remark: '',
    timestamp: '08:00:00',
    date: date,
  );
}

Future<void> _waitForSaveGate() async {
  final watch = Stopwatch()..start();
  while (StorageService.debugSaveGateHitCount == 0) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('等待 debugSaveGate 命中超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory storageRoot;

  setUp(() {
    storageRoot = createStorageTestRoot('cms_p0_1_save_now_inflight');
    StorageService.debugDataKeyOverride = Uint8List.fromList(
      List<int>.generate(32, (i) => i + 1),
    );
    StorageService.debugResetKey();
    StorageService.debugSaveCount = 0;
    StorageService.debugSaveGate = null;
    StorageService.debugSaveGateHitCount = 0;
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
    StorageService.debugSaveGate = null;
    StorageService.debugSaveGateHitCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await deleteStorageTestRoot(storageRoot);
  });

  Future<AppDataProvider> seededProvider() async {
    final provider = AppDataProvider();
    addTearDown(provider.dispose);
    await provider.initialize();
    provider.appData.setStudents(const ['张三']);
    expect(await provider.saveNow(), isTrue);
    StorageService.debugSaveCount = 0;
    return provider;
  }

  Future<Completer<void>> blockNextSaveWithPreviousData(
    AppDataProvider provider,
  ) async {
    final gate = Completer<void>();
    StorageService.debugSaveGate = gate.future;
    StorageService.debugSaveGateHitCount = 0;
    expect(
      provider.addRecord(
        '张三',
        '表扬',
        const ['积极举手'],
        'class',
        '',
        date: '2026-11-30',
      ),
      isNotNull,
    );
    await _waitForSaveGate();
    expect(StorageService.debugSaveCount, 1);
    return gate;
  }

  test('factoryReset：上一笔写盘在途时，新空库必须先入队并真正落盘', () async {
    final provider = await seededProvider();
    final gate = await blockNextSaveWithPreviousData(provider);

    final future = provider.factoryReset();
    gate.complete();
    expect(await future, isTrue);
    expect(
      StorageService.debugSaveCount,
      2,
      reason: '在途的旧写盘 1 次 + 新空库必须再入队的 1 次',
    );

    final reloaded = AppDataProvider();
    addTearDown(reloaded.dispose);
    await reloaded.initialize();
    expect(reloaded.appData.students, isEmpty);
    expect(reloaded.appData.recordsByDate, isEmpty);
  });

  test('restoreFromPackage：上一笔写盘在途时，新包数据必须先入队并真正落盘', () async {
    final provider = await seededProvider();
    final gate = await blockNextSaveWithPreviousData(provider);

    final package = PackageData(
      records: [_record()],
      students: const ['李四'],
      reasons: ReasonLibrary.defaults(),
    );
    final future = provider.restoreFromPackage(package);
    gate.complete();
    expect(await future, 1);
    expect(StorageService.debugSaveCount, 2);

    final reloaded = AppDataProvider();
    addTearDown(reloaded.dispose);
    await reloaded.initialize();
    expect(reloaded.appData.students, ['李四']);
    expect(reloaded.appData.recordsByDate['2026-10-04'], hasLength(1));
  });

  test('setPasswordHash：上一笔写盘在途时，新哈希必须先入队并真正落盘', () async {
    final provider = await seededProvider();
    final gate = await blockNextSaveWithPreviousData(provider);

    final future = provider.setPasswordHash('new-hash');
    gate.complete();
    expect(await future, PasswordSetResult.success);
    expect(StorageService.debugSaveCount, 2);

    final reloaded = AppDataProvider();
    addTearDown(reloaded.dispose);
    await reloaded.initialize();
    expect(reloaded.appData.settings.passwordHash, 'new-hash');
  });
}
