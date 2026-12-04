/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.2.3
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/models/app_settings.dart';
import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/services/import_limits.dart';
import 'package:class_management_system/services/transfer_service.dart';
import 'package:class_management_system/utils/date_math.dart';
import 'package:class_management_system/utils/import_time.dart';
import 'package:class_management_system/utils/record_text.dart';
import 'package:class_management_system/utils/student_name.dart';
import 'package:flutter_test/flutter_test.dart';

AppData _dataWith(int records) {
  final list = [
    for (var i = 0; i < records; i++)
      StudentRecord(
        id: 'r$i',
        studentName: '张三',
        operationType: '表扬',
        reasons: '积极举手',
        periodKey: 'class',
        periodName: '上课',
        remark: '',
        timestamp: '2026-11-29 08:00:00',
        date: '2026-11-29',
      ),
  ];
  return AppData(
    recordsByDate: {'2026-11-29': list},
    settings: AppSettings(themeMode: ThemeModeType.dark),
  );
}

void main() {
  group('审计 P2-3：WPS 时间列', () {
    test('文本、日期时间与中文前缀都能解析', () {
      expect(ImportTime.normalize('08:30'), '08:30:00');
      expect(ImportTime.normalize('8:30'), '08:30:00');
      expect(ImportTime.normalize('1899-12-31 08:30:00'), '08:30:00');
      expect(ImportTime.normalize('上午 8:30'), '08:30:00');
      expect(ImportTime.normalize('下午2点5分'), '14:05:00');
      expect(ImportTime.normalize('晚上 11:59:59'), '23:59:59');
      expect(ImportTime.normalize('１２：０５'), '12:05:00');
    });

    test('Excel 序列值按当天比例还原时刻', () {
      expect(ImportTime.normalize('0.3541666666666667'), '08:30:00');
      expect(ImportTime.normalize('0.5'), '12:00:00');
      expect(ImportTime.normalize('0.999988425925926'), '23:59:59');
      expect(ImportTime.normalize('45678.25'), '06:00:00');
    });

    test('空值按 00:00:00，非法值返回 null', () {
      expect(ImportTime.normalize(''), '00:00:00');
      expect(ImportTime.normalize('   '), '00:00:00');
      expect(ImportTime.normalize('25:99'), isNull);
      expect(ImportTime.normalize('8点半'), isNull);
      expect(ImportTime.normalize('abc'), isNull);
      expect(ImportTime.normalize('-0.1'), isNull);
    });

    // 审计 C-14：Excel 常把 08:30 存成整数 830/0830，旧实现把它当序列值，
    // 一律抹成 00:00:00（等于"有时间的记录被静默改成零点"）。
    test('纯整数时间列按位数解读，不再当序列值归零', () {
      expect(ImportTime.normalize('830'), '08:30:00');
      expect(ImportTime.normalize('0830'), '08:30:00');
      expect(ImportTime.normalize('8'), '08:00:00');
      expect(ImportTime.normalize('2359'), '23:59:00');
      expect(ImportTime.normalize('83500'), '08:35:00');
      expect(ImportTime.normalize('235959'), '23:59:59');
      // 越界与超长必须判"看不懂"，不能落成 00:00:00。
      expect(ImportTime.normalize('24'), isNull);
      expect(ImportTime.normalize('25'), isNull);
      expect(ImportTime.normalize('2400'), isNull);
      expect(ImportTime.normalize('0860'), isNull);
      expect(ImportTime.normalize('1234567'), isNull);
      // 含小数点的仍是序列值（C-14 只收窄纯整数分支）。
      expect(ImportTime.normalize('0.3541666666666667'), '08:30:00');
      expect(ImportTime.normalize('1'), '01:00:00');
    });

    // 审计 C-15：12 小时制的"12 点"在中文标记下不是同一个时刻。
    test('标记为晚上/上午的 12 点归零，下午保持正午', () {
      expect(ImportTime.normalize('晚上12:00'), '00:00:00');
      expect(ImportTime.normalize('上午 12:00'), '00:00:00');
      expect(ImportTime.normalize('凌晨12:00'), '00:00:00');
      expect(ImportTime.normalize('下午12:00'), '12:00:00');
      expect(ImportTime.normalize('PM 12:00'), '12:00:00');
      expect(ImportTime.normalize('晚上 12:30'), '00:30:00');
      // 无标记的 24:00 视为次日零点；24:30 之类仍判非法。
      expect(ImportTime.normalize('24:00'), '00:00:00');
      expect(ImportTime.normalize('24:00:00'), '00:00:00');
      expect(ImportTime.normalize('24:30'), isNull);
      expect(ImportTime.normalize('24:00:01'), isNull);
    });
  });

  group('审计 P3-11：日历加减不受夏令时影响', () {
    test('跨月跨年按日历推进', () {
      expect(DateMath.addDays(DateTime(2026, 1, 31), 1), DateTime(2026, 2, 1));
      expect(DateMath.addDays(DateTime(2026, 12, 31), 1), DateTime(2027, 1, 1));
      expect(DateMath.minusDays(DateTime(2026, 3, 1), 1), DateTime(2026, 2, 28));
      expect(DateMath.minusDays(DateTime(2024, 3, 1), 1), DateTime(2024, 2, 29));
    });

    test('减 6 天得到整天且时刻归零', () {
      final start = DateMath.minusDays(DateTime(2026, 11, 29, 18, 30), 6);
      expect(start, DateTime(2026, 11, 23));
    });
  });

  group('审计 P3-15：姓名按字符计数', () {
    test('emoji 与生僻字不再按码元算两次', () {
      final name = '😀' * RecordText.maxNameLength;
      expect(name.length, greaterThan(RecordText.maxNameLength));
      expect(validateStudentName(name), isNull);
      expect(validateStudentName('😀' * (RecordText.maxNameLength + 1)),
          contains('${RecordText.maxNameLength} 个字（当前 ${RecordText.maxNameLength + 1} 个字）'));
    });
  });

  group('审计 P3-18：数据包条目上限', () {
    test('记录条数超过上限时拒绝解析而不是硬撑', () {
      addTearDown(ImportLimits.debugResetLimits);
      ImportLimits.debugLowerLimits(records: 2);
      final text = TransferService.buildPackage(
        _dataWith(3),
        exportedAt: '2026-11-29T10:00:00',
      );
      expect(TransferService.parsePackage(text), isNull);
    });

    test('未超限时正常解析', () {
      addTearDown(ImportLimits.debugResetLimits);
      ImportLimits.debugLowerLimits(records: 2);
      final text = TransferService.buildPackage(
        _dataWith(2),
        exportedAt: '2026-11-29T10:00:00',
      );
      final parsed = TransferService.parsePackage(text);
      expect(parsed, isNotNull);
      expect(parsed!.records.length, 2);
    });
  });
}