// P0-4：guard 文件缺失不能静默清零失败计数与锁定。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/app_settings.dart';
import 'package:class_management_system/services/auth_service.dart';
import 'package:class_management_system/services/security_service.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cms_p0_4_auth_guard_');
    AuthService.debugStorageDirectory = tempDir;
    AuthService.resetForTest();
  });

  tearDown(() async {
    AuthService.resetForTest();
    AuthService.debugStorageDirectory = null;
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  AppSettings settingsFor(String password) => AppSettings.fromJson({
    'themeMode': 0,
    'passwordEnabled': true,
    'passwordHash': SecurityService.hashPassword(password),
  });

  String statePath() => '${tempDir.path}/class_management_auth_guard.json';

  test('真首次运行可正常验证，并落盘 0 失败状态作为已初始化凭据', () async {
    final settings = settingsFor('abcd1234');

    final result = await AuthService.verify(
      settings,
      AuthCredential.operation,
      'abcd1234',
    );

    expect(result.success, isTrue);
    expect(await File(statePath()).exists(), isTrue);
    expect(await File('${statePath()}.initialized').exists(), isTrue);
  });

  test('5 次失败后删除 guard 文件，重载仍锁定而不是清零', () async {
    final settings = settingsFor('abcd1234');

    for (var i = 0; i < AuthService.maxFailuresBeforeLock; i++) {
      await AuthService.verify(settings, AuthCredential.operation, '错误');
    }
    expect(AuthService.lockRemaining(AuthCredential.operation), isNotNull);
    expect(await File(statePath()).exists(), isTrue);

    await File(statePath()).delete();
    AuthService.resetForTest(); // 模拟重启：内存清空，磁盘状态文件缺失。

    final after = await AuthService.verify(
      settings,
      AuthCredential.operation,
      'abcd1234',
    );

    expect(after.success, isFalse);
    expect(after.locked, isTrue);
    expect(AuthService.stateFileLost, isTrue);
    expect(AuthService.lockRemaining(AuthCredential.operation), isNotNull);
    expect(await File(statePath()).exists(), isTrue);
  });

  test('已有主数据而 guard 缺失也按最高锁定处理，不清零', () async {
    await File('${tempDir.path}/class_management_data.enc')
        .writeAsString('existing');

    await AuthService.ensureLoaded();

    expect(AuthService.stateFileLost, isTrue);
    final remaining = AuthService.lockRemaining(AuthCredential.operation);
    expect(remaining, isNotNull);
    expect(remaining!.inSeconds, lessThanOrEqualTo(900));
  });

  test('旧 LRX2 状态改名后重启不误判丢状态而最高锁定', () async {
    await File('${tempDir.path}/class_management_data.enc')
        .writeAsString('existing');
    await File(statePath()).writeAsString(
      base64Encode(<int>[0x4C, 0x52, 0x58, 0x32, ...List<int>.filled(64, 0)]),
    );

    await AuthService.ensureLoaded();
    expect(AuthService.legacyStateUnsupported, isTrue);
    expect(await File('${statePath()}.lrx2_legacy').exists(), isTrue);

    AuthService.resetForTest();
    await AuthService.ensureLoaded();

    expect(AuthService.stateFileLost, isFalse);
    expect(AuthService.lockRemaining(AuthCredential.operation), isNull);
  });
}
