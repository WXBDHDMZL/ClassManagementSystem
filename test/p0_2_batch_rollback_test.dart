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

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/providers/app_data_provider.dart';

void main() {
  test('replaceDuplicateRecords 中途抛异常：回滚被删的旧记录，不留半成品', () {
    final provider = AppDataProvider();
    addTearDown(provider.dispose);
    final old = provider.addRecord(
      '赵六',
      '批评',
      const ['迟到'],
      'class',
      '',
      date: '2026-10-09',
    )!;
    final replacement = StudentRecord(
      id: '',
      studentName: '赵六',
      operationType: '批评',
      reasons: '迟到、未交作业',
      periodKey: 'class',
      periodName: '课堂',
      remark: '覆盖导入',
      timestamp: '08:30:00',
      isImported: true,
      date: '2026-10-09',
    );

    Iterable<StudentRecord> exploding() sync* {
      yield replacement;
      throw StateError('模拟 importRecords 中途抛异常');
    }

    expect(
      () => provider.replaceDuplicateRecords([old], exploding()),
      throwsA(isA<StateError>()),
    );
    final after = provider.getRecordsForDate('2026-10-09');
    expect(after, hasLength(1), reason: '旧记录被删后必须回滚回来');
    expect(after.single.id, old.id);
    expect(after.single.reasons, old.reasons);
  });
}
