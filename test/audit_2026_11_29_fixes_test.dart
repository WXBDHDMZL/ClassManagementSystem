/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.2.1
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/models/app_settings.dart';
import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/services/security_service.dart';
import 'package:class_management_system/services/statistics_service.dart';
import 'package:class_management_system/services/student_import_service.dart';

StudentRecord _record(
  String id,
  String name,
  String type, {
  String date = '2026-11-29',
  String time = '08:00:00',
}) {
  return StudentRecord(
    id: id,
    studentName: name,
    operationType: type,
    reasons: '原因',
    periodKey: 'morning',
    periodName: '早读',
    remark: '',
    timestamp: time,
    date: date,
  );
}

void main() {
  group('审计 P2-2：统计口径与"需关注学生"同源', () {
    final records = [
      _record('1', '张三', '表扬'),
      _record('2', '李四', '批评'),
      _record('3', '李四', '批评', time: '09:00:00'),
    ];

    test('关闭批评后，汇总为 0 且 effectiveRecords 不再包含批评', () {
      final result = StatisticsService.compute(
        records,
        includePraise: true,
        includeCriticize: false,
      );
      expect(result.summary.praiseCount, 1);
      expect(result.summary.criticizeCount, 0);
      expect(result.records.length, 3, reason: '全量记录必须保留');
      expect(result.effectiveRecords.length, 1);
      expect(result.effectiveRecords.single.studentName, '张三');
    });

    test('两类都关闭时按统计口径视为"暂无记录"', () {
      final result = StatisticsService.compute(
        records,
        includePraise: false,
        includeCriticize: false,
      );
      expect(result.isEmpty, isTrue);
      expect(result.effectiveRecords, isEmpty);
      expect(result.records, hasLength(3));
    });

    test('filterEnabled 与 compute 的过滤条件一致', () {
      final onlyCriticism = StatisticsService.filterEnabled(
        records,
        includePraise: false,
        includeCriticize: true,
      );
      expect(onlyCriticism.map((e) => e.id), ['2', '3']);
    });

    test('非表扬/批评的记录不进入有效记录', () {
      final result = StatisticsService.compute([
        _record('1', '张三', '表扬'),
        _record('2', '王五', '其它'),
      ]);
      expect(result.effectiveRecords.map((e) => e.id), ['1']);
    });
  });

  group('审计 P3-13：TopN 同分并列不丢人', () {
    List<StudentCount> ranking(List<int> counts) => [
      for (var i = 0; i < counts.length; i++)
        StudentCount(name: '学生$i', count: counts[i]),
    ];

    test('第 N 名与第 N+1 名同分时整组保留', () {
      final top = StatisticsService.topWithTies(
        ranking([5, 5, 5, 3, 3]),
        2,
      );
      expect(top.map((e) => e.count), [5, 5, 5]);
    });

    test('第 N+1 名分数更低时严格截断', () {
      final top = StatisticsService.topWithTies(ranking([5, 5, 3]), 2);
      expect(top.map((e) => e.count), [5, 5]);
    });

    test('名单不足 N 名时原样返回，topN<=0 返回空', () {
      expect(StatisticsService.topWithTies(ranking([2, 1]), 10), hasLength(2));
      expect(StatisticsService.topWithTies(ranking([2, 1]), 0), isEmpty);
      expect(StatisticsService.topWithTies(const [], 3), isEmpty);
    });
  });

  group('审计 P3-2：新密码首尾空格', () {
    test('首尾带空格被明确拒绝（不是静默 trim）', () {
      expect(
        SecurityService.validateNewPassword(' abcdef ', ' abcdef '),
        '新密码首尾不能有空格',
      );
      expect(
        SecurityService.validateNewPassword('abcdef ', 'abcdef '),
        '新密码首尾不能有空格',
      );
      expect(
        SecurityService.validateNewPassword('abcdef', ' abcdef'),
        '新密码首尾不能有空格',
      );
    });

    test('正常密码不受影响', () {
      expect(SecurityService.validateNewPassword('abcdef', 'abcdef'), isNull);
    });
  });

  group('审计 P3-14：导出列固定保留日期与姓名', () {
    test('归一化会补齐并把日期、姓名放到最前', () {
      expect(
        AppSettings.normalizeRecordExportColumns(['type', 'reason']),
        ['date', 'name', 'type', 'reason'],
      );
    });

    test('已包含时不重复追加，顺序保持', () {
      expect(
        AppSettings.normalizeRecordExportColumns(['date', 'name', 'period']),
        ['date', 'name', 'period'],
      );
      expect(
        AppSettings.normalizeRecordExportColumns(['name', 'date', 'type']),
        ['date', 'name', 'type'],
      );
    });
  });

  group('审计 P2-4：标题行不再被当成学生', () {
    test('带班级/学校特征的段落被跳过', () {
      final preview = StudentImportService.parseText(
        '高一（3）班\n某某中学 学生名册\n2026 级 3 班\n张三\n李四',
      );
      expect(preview.names, ['张三', '李四']);
    });

    test('普通姓名不受影响（含常见姓氏组合）', () {
      final preview = StudentImportService.parseText('张三\n王班\n李四');
      // 首行是真实姓名后，后面的行不再按标题规则过滤，只走姓名校验。
      expect(preview.names, containsAll(['张三', '王班', '李四']));
    });
  });

  group('审计 P2-1：坏记录被带出而不是静默丢弃', () {
    test('解析时统计丢弃条数并保留原始内容', () {
      final data = AppData.fromJson({
        'recordsByDate': {
          '2026-11-29': [
            {'id': 1, 'studentName': 2, 'operationType': 3},
            'not-a-map',
            {
              'id': 'ok',
              'studentName': '张三',
              'operationType': '表扬',
              'reasons': '',
              'periodKey': 'morning',
              'periodName': '早读',
              'remark': '',
              'timestamp': '08:00:00',
              'date': '2026-11-29',
            },
          ],
          '2026-13-45': [
            {'id': 'bad-bucket'},
          ],
        },
      });
      expect(data.droppedRecordCount, greaterThanOrEqualTo(2));
      expect(data.rejectedRecords, hasLength(data.droppedRecordCount));
      expect(data.recordsByDate['2026-11-29'], hasLength(2));
      expect(
        data.rejectedRecords.whereType<String>(),
        contains('not-a-map'),
        reason: '无法识别的原始条目必须被原样带出，供隔离与人工抢救',
      );
    });

    test('正常数据不产生丢弃记录', () {
      final data = AppData.fromJson({
        'recordsByDate': {
          '2026-11-29': [
            {
              'id': 'ok',
              'studentName': '张三',
              'operationType': '表扬',
              'reasons': '',
              'periodKey': 'morning',
              'periodName': '早读',
              'remark': '',
              'timestamp': '08:00:00',
              'date': '2026-11-29',
            },
          ],
        },
      });
      expect(data.droppedRecordCount, 0);
      expect(data.rejectedRecords, isEmpty);
    });
  });
}
