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

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/storage_service.dart';

import 'test_helpers.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    tempDir = createStorageTestRoot('cms_p0_3_dataexists');
    StorageService.debugDataKeyOverride = null;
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    StorageService.debugDataKeyOverride = Uint8List.fromList(
      List<int>.generate(32, (i) => i + 1),
    );
    StorageService.debugResetKey();
    await deleteStorageTestRoot(tempDir);
  });

  File mainFile() => File('${tempDir.path}/class_management_data.enc');
  File keyFile() => File('${mainFile().path}.key');

  Future<void> expectBlockedWithoutNewKey(String path) async {
    final copy = File(path);
    await copy.writeAsString('surviving data copy');
    await expectLater(
      StorageService.initializeKey(),
      throwsA(isA<DataKeyUnavailableException>()),
    );
    expect(await keyFile().exists(), isFalse, reason: '缺钥时必须拒绝新建密钥');
    expect(await copy.readAsString(), 'surviving data copy', reason: '副本不得被改动');
  }

  test('P0-3 只剩 .bak.next 且缺密钥：不得新建数据密钥', () async {
    await expectBlockedWithoutNewKey('${mainFile().path}.bak.next');
  });

  test('P0-3 只剩主文件隔离副本 .corrupt_* 且缺密钥：不得新建数据密钥', () async {
    await expectBlockedWithoutNewKey(
      '${mainFile().path}.corrupt_1700000000000',
    );
  });

  test('P0-3 只剩备份隔离副本 .bak.corrupt_* 且缺密钥：不得新建数据密钥', () async {
    await expectBlockedWithoutNewKey(
      '${mainFile().path}.bak.corrupt_1700000000000',
    );
  });

  test('P0-3 只剩已确认隔离副本 .corrupt_*.acknowledged：不得新建数据密钥', () async {
    await expectBlockedWithoutNewKey(
      '${mainFile().path}.corrupt_1700000000000.acknowledged',
    );
  });

  test('P0-3 对照：确实没有任何数据时仍可首次建钥', () async {
    await StorageService.initializeKey();
    expect(await keyFile().exists(), isTrue);
  });
}
