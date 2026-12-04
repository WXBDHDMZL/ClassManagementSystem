// 审计 2026-11-30 批次 G：导入细节。
//
// K-IO-03 「中午1点30」必须解析成 13:30（此前按上午处理得到 01:30）。
// K-IO-04 文本 "8.30" 是 8:30（此前被当成 Excel 序列值得 07:12）。
// K-IO-05 原因自带的逗号不得截断内容（此前"批评，说话，打闹"只导入"说话"）。
// K-IO-06 写了时段但认不出来时整行跳过并计数（此前静默归到"无时段"）。

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/import_service.dart';
import 'package:class_management_system/services/transfer_service.dart';
import 'package:class_management_system/utils/import_time.dart';

void main() {
  group('审计 K-IO-03：中午按 12 点基准', () {
    test('中午 12 点保持 12:00，中午 1 点进到 13 点', () {
      expect(ImportTime.normalize('中午12:00'), '12:00:00');
      expect(ImportTime.normalize('中午 1:30'), '13:30:00');
      expect(ImportTime.normalize('中午1点30分'), '13:30:00');
      expect(ImportTime.normalize('中午11点'), '11:00:00');
    });

    test('其它前缀不受影响', () {
      expect(ImportTime.normalize('上午8:30'), '08:30:00');
      expect(ImportTime.normalize('下午2点5分'), '14:05:00');
      expect(ImportTime.normalize('晚上12:00'), '00:00:00');
    });
  });

  group('审计 K-IO-04：文本 8.30 表示 8 点 30 分', () {
    test('两位小数的文本时间按 HH.mm 解析', () {
      expect(ImportTime.normalize('8.30'), '08:30:00');
      expect(ImportTime.normalize('12.05'), '12:05:00');
      expect(ImportTime.normalize('7.00'), '07:00:00');
    });

    test('Excel 序列值仍然按序列值解析', () {
      // 0.354166… 是 08:30 的 Excel 序列值，不能被当成 0 点 35 分。
      expect(ImportTime.normalize('0.3541666666666667'), '08:30:00');
      expect(ImportTime.normalize('0.25'), '06:00:00');
    });

    test('越界的文本时间仍判无效', () {
      expect(ImportTime.normalize('24.30'), isNull);
      expect(ImportTime.normalize('8.75'), isNull);
    });
  });

  group('审计 K-IO-05：原因里的逗号不截断', () {
    test('两列布局原因里的逗号并回', () {
      final rows = TransferService.parseReasonsRows([
        const ['类型', '原因'],
        const ['批评', '说话，打闹'],
      ]);
      expect(rows, hasLength(1));
      expect(rows.single.operationType, '批评');
      expect(rows.single.reason, '说话，打闹');
    });

    test('三列布局多余的列并回原因', () {
      final rows = TransferService.parseReasonsRows([
        const ['类型', '时段', '原因'],
        const ['表扬', '上课', '认真', '主动'],
      ]);
      expect(rows, hasLength(1));
      expect(rows.single.periodKey, 'class');
      expect(rows.single.reason, '认真，主动');
    });
  });

  group('审计 K-IO-06：无法识别的时段整行跳过', () {
    test('时段名认不出来时跳过并计数', () {
      const csv = '日期,学生姓名,操作项目,原因,时段,时间\n'
          '2026-11-30,张三,表扬,认真听课,上课,08:30\n'
          '2026-11-30,李四,表扬,认真听课,第99节,08:31\n';
      final preview = ImportService.parseCsvText(csv, existing: const []);
      expect(preview.error, isNull);
      expect(preview.records, hasLength(1));
      expect(preview.records.single.studentName, '张三');
      expect(preview.skippedRows, 1);
    });

    test('时段留空仍按无时段导入', () {
      const csv = '日期,学生姓名,操作项目,原因,时间\n'
          '2026-11-30,张三,表扬,认真听课,08:30\n';
      final preview = ImportService.parseCsvText(csv, existing: const []);
      expect(preview.error, isNull);
      expect(preview.records, hasLength(1));
      expect(preview.records.single.periodKey, '');
    });
  });
}
