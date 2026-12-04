/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 创建日期 (Created): 2026-11-30
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

// 2026-11-30 第二轮审查的 B 批（统计口径）回归用例：
// D-P1-1 归属日端点、D-P1-2 停用类型口径、D-P1-3 导出防覆盖、
// D-P2-1 阈值按区间类型、D-P2-2 真实天数、D-P2-3 长区间过滤、D-P2-5/P3-5 比值。
// 只使用临时目录与测试替身，绝不触碰真实用户数据。

import 'dart:io';

import 'package:excel/excel.dart' hide Border;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/app_theme.dart';
import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/excel_export.dart';
import 'package:class_management_system/services/statistics_service.dart';
import 'package:class_management_system/utils/app_clock.dart';
import 'package:class_management_system/widgets/statistics_dialog.dart';

import 'test_helpers.dart';

Widget _wrapDialog(AppDataProvider provider, Widget child) =>
    ChangeNotifierProvider.value(
      value: provider,
      child: testApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SafeArea(child: child)),
      ),
    );

void main() {
  testWidgets('D-P1-1：周一凌晨的"本周"区间按归属日算，凌晨记录不会消失', (tester) async {
    AppClock.freezeForTest(DateTime(2026, 11, 30, 1, 0)); // 周一 01:00
    addTearDown(AppClock.resetForTest);
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final provider = providerWithStudents(const ['学生1']);
    addTearDown(() => flushWrites(provider));
    // 01:00 的记录归属前一天（周日 11-29）。
    provider.addRecord(
      '学生1',
      '表扬',
      const ['助人为乐'],
      'class',
      '',
      date: '2026-11-29',
    );

    await tester.pumpWidget(_wrapDialog(provider, const StatisticsDialog()));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('2026-11-23 至 2026-11-29'),
      findsOneWidget,
      reason: '周一 00:00–06:20 的记录归周日，本周应覆盖 11-23 至 11-29',
    );
    expect(find.textContaining('2026-11-30 至 2026-11-30'), findsNothing);
  });

  test('D-P1-2：停用批评后角标只统计启用的类型，与统计看板同口径', () {
    final provider = providerWithStudents(const ['张三']);
    addTearDown(() => flushWrites(provider));
    AppClock.freezeForTest(DateTime(2026, 11, 30, 10, 0));
    addTearDown(AppClock.resetForTest);
    provider.addRecord('张三', '表扬', const ['积极举手'], 'class', '');
    provider.addRecord('张三', '批评', const ['课堂说话'], 'class', '');

    expect(provider.todayCountsByStudent()['张三']?.praise, 1);
    expect(provider.todayCountsByStudent()['张三']?.criticize, 1);

    provider.setRecordTypesEnabled(praise: true, criticism: false);
    expect(
      provider.todayCountsByStudent()['张三']?.criticize,
      0,
      reason: '停用的批评不应再显示在班级卡片角标上',
    );
    expect(provider.todayCountsByStudent()['张三']?.praise, 1);
  });

  test('D-P2-1：需关注阈值按区间类型选档（学期用学期档，不按天数误判）', () {
    expect(
      StatisticsService.attentionThresholdForRangeType(
        'term',
        days: 43,
        weekly: 3,
        monthly: 8,
        semester: 20,
      ),
      20,
      reason: '学期区间哪怕只有 43 天也必须用学期档',
    );
    expect(
      StatisticsService.attentionThresholdForRangeType(
        'week',
        days: 7,
        weekly: 3,
        monthly: 8,
        semester: 20,
      ),
      3,
    );
    expect(
      StatisticsService.attentionThresholdForRangeType(
        'month',
        days: 31,
        weekly: 3,
        monthly: 8,
        semester: 20,
      ),
      8,
    );
    expect(
      StatisticsService.attentionThresholdForRangeType(
        'custom',
        days: 43,
        weekly: 3,
        monthly: 8,
        semester: 20,
      ),
      8,
      reason: '自定义区间没有类型语义，仍按天数就近取档',
    );
  });

  test('D-P2-2：rawRangeDays 返回真实天数，不被 10 年上限夹取', () {
    expect(StatisticsService.rawRangeDays('2010-01-01', '2026-11-30'), 6178);
    expect(StatisticsService.rangeDays('2010-01-01', '2026-11-30'), 3660);
    expect(StatisticsService.rawRangeDays('2026-11-01', '2026-11-30'), 30);
  });

  test('D-P2-3：长区间不补零时仍然过滤区间外记录', () {
    final records = [
      _record('张三', '表扬', '2026-11-30'),
      _record('李四', '表扬', '2020-01-01'),
    ];
    final result = StatisticsService.compute(
      records,
      rangeDates: const ['2026-11-30'],
      zeroFill: false,
    );
    expect(result.summary.praiseCount, 1);
    expect(result.summary.studentCount, 1);
    expect(result.dailyCounts.map((item) => item.date), ['2026-11-30']);
  });

  test('D-P2-5 / D-P3-5：比值文案格式统一', () {
    expect(StatisticsService.ratioText(0, 0), '0 : 0');
    expect(StatisticsService.ratioText(5, 0), '5 : 0');
    expect(StatisticsService.ratioText(0, 3), '0 : 1');
    expect(StatisticsService.ratioText(3, 2), '1.5 : 1');
  });

  test('D-P1-3：ExcelExport 同名导出不覆盖已有文件', () async {
    final dir = Directory.systemTemp.createTempSync('cms_export_unique');
    addTearDown(() => deleteDirectoryWithRetry(dir));

    Excel buildBook() {
      final book = ExcelExport.newWorkbook();
      book['Sheet1'].appendRow([TextCellValue('a')]);
      return book;
    }

    final first = await ExcelExport.saveWorkbook(
      buildBook(),
      baseName: '统计报表',
      exportPath: dir.path,
    );
    final second = await ExcelExport.saveWorkbook(
      buildBook(),
      baseName: '统计报表',
      exportPath: dir.path,
    );
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first, isNot(second), reason: '第二次导出必须换名，不能覆盖第一次');
    expect(File(first!).existsSync(), isTrue);
    expect(File(second!).existsSync(), isTrue);
    expect(dir.listSync().whereType<File>().length, 2);
  });
}

StudentRecord _record(String name, String type, String date) => StudentRecord(
  id: '$name-$type-$date-${DateTime.now().microsecondsSinceEpoch}',
  studentName: name,
  operationType: type,
  reasons: '测试原因',
  periodKey: 'class',
  periodName: '上课',
  remark: '',
  timestamp: '08:00:00',
  isAppended: false,
  date: date,
);
