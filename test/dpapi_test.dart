/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.1.1
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/dpapi.dart';

/// DPAPI（win32 6.x 迁移后）的行为回归。
///
/// 迁移前这条路径没有任何直接测试：`win32` 6.x 把 `CryptProtectData` /
/// `LocalFree` 改成了 `Win32Result` + 句柄扩展类型，句柄释放和错误分支
/// 一旦写错，只有在真机上"重启后密钥读不出来"时才暴露，故这里直接盯住
/// 加解密往返、密文与明文不同、以及解密失败必须抛错这三件事。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('protect/unprotect 能还原 32 字节数据密钥', () {
    final key = Uint8List.fromList(List<int>.generate(32, (i) => i * 3 + 1));

    final cipher = Dpapi.protect(key);
    expect(cipher, isNotEmpty, reason: 'DPAPI 必须产出密文');
    expect(cipher, isNot(equals(key)), reason: '密文不得等于明文');

    expect(Dpapi.unprotect(cipher), equals(key));
  });

  test('protect/unprotect 支持非对齐长度与全零内容', () {
    final rng = Random(20261129);
    for (final length in <int>[1, 7, 33, 1024]) {
      final plain = Uint8List.fromList(
        List<int>.generate(length, (_) => rng.nextInt(256)),
      );
      expect(Dpapi.unprotect(Dpapi.protect(plain)), equals(plain));
    }

    final zeros = Uint8List(64);
    expect(Dpapi.unprotect(Dpapi.protect(zeros)), equals(zeros));
  });

  test('同一明文两次加密得到不同密文（DPAPI 自带盐）', () {
    final plain = Uint8List.fromList(List<int>.filled(32, 9));
    final first = Dpapi.protect(plain);
    final second = Dpapi.protect(plain);
    expect(first, isNot(equals(second)));
    expect(Dpapi.unprotect(first), equals(plain));
    expect(Dpapi.unprotect(second), equals(plain));
  });

  test('密文被篡改时解密必须抛出 StateError（不得静默返回垃圾）', () {
    final plain = Uint8List.fromList(List<int>.generate(32, (i) => i));
    final cipher = Dpapi.protect(plain);

    final tampered = Uint8List.fromList(cipher);
    tampered[tampered.length ~/ 2] ^= 0xFF;

    expect(() => Dpapi.unprotect(tampered), throwsA(isA<StateError>()));
  });

  test('非 DPAPI 数据解密必须抛错，而不是返回空内容', () {
    final garbage = Uint8List.fromList(List<int>.generate(32, (i) => i * 5));
    expect(() => Dpapi.unprotect(garbage), throwsA(isA<StateError>()));
  });
}