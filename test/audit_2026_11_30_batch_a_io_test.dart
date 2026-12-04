// 审查 2026-11-30（第二轮）批次 A 的导入层行为测试：
//   K-IO-01 xlsx 省略空行时，合并区必须按 <row r="N"> 的绝对行号填充，
//           否则姓名/记录会整体错位到别的学生身上。
//   K-IO-02 纯数字日期（2026 / 20260901）不得被当成 Excel 序列值编造成 1905 年。

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/import_limits.dart';
import 'package:class_management_system/services/import_service.dart';
import 'package:class_management_system/services/xlsx_merge.dart';
import 'package:class_management_system/services/xlsx_reader.dart';

void main() {
  tearDown(ImportLimits.debugResetLimits);

  Uint8List buildXlsx(String sheetXml) {
    const workbookXml =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<sheets><sheet xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'name="Sheet" sheetId="1" r:id="rId1"/></sheets></workbook>';
    const relsXml =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
        'Target="worksheets/sheet1.xml"/></Relationships>';
    final archive = Archive();
    void add(String name, String text) {
      final data = utf8.encode(text);
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    add('xl/workbook.xml', workbookXml);
    add('xl/_rels/workbook.xml.rels', relsXml);
    add('xl/worksheets/sheet1.xml', sheetXml);
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  group('K-IO-01 xlsx 省略空行时按 r 补齐', () {
    test('第 2 行之后跳空到第 5 行，合并区不得压到第 3 行', () {
      // 真实 Excel 的写法：第 3、4 行完全省略，第 5 行 r="5"。
      final sheet =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
          '<row r="1"><c r="A1" t="inlineStr"><is><t>姓名</t></is></c>'
          '<c r="B1" t="inlineStr"><is><t>日期</t></is></c></row>'
          '<row r="2"><c r="A2" t="inlineStr"><is><t>张三</t></is></c>'
          '<c r="B2" t="inlineStr"><is><t>2026-09-01</t></is></c></row>'
          '<row r="5"><c r="A5" t="inlineStr"><is><t>李四</t></is></c>'
          '<c r="B5" t="inlineStr"><is><t>2026-09-02</t></is></c></row>'
          '</sheetData>'
          '<mergeCells count="1"><mergeCell ref="A2:A3"/></mergeCells>'
          '</worksheet>';
      final bytes = buildXlsx(sheet);

      final parsed = XlsxReader.readRowsWithSpans(bytes);
      expect(parsed.rows, hasLength(5), reason: 'r=5 必须补齐成 5 行，不能压成 3 行');
      expect(parsed.rows[1][0], '张三');
      expect(parsed.rows[4][0], '李四', reason: '李四必须落在第 5 行');

      final filled = XlsxMerge.fill(parsed.rows, parsed.spans);
      expect(filled[1][0], '张三');
      expect(filled[2][0], '张三', reason: 'A2:A3 合并区应铺到第 3 行');
      expect(filled[4][0], '李四', reason: '合并区不能压到第 5 行');
      expect(filled[4][1], '2026-09-02');
    });

    test('行号被改坏（r 极大）时抛可读上限异常而不是撑爆内存', () {
      final sheet =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
          '<row r="1"><c r="A1" t="inlineStr"><is><t>姓名</t></is></c></row>'
          '<row r="99999999"><c r="A99999999" t="inlineStr"><is><t>张三</t></is></c></row>'
          '</sheetData></worksheet>';
      final bytes = buildXlsx(sheet);

      expect(
        () => XlsxReader.readRowsWithSpans(bytes),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('行号重复时按出现顺序追加，不覆盖已解析行', () {
      final sheet =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
          '<row r="1"><c r="A1" t="inlineStr"><is><t>张三</t></is></c></row>'
          '<row r="1"><c r="A1" t="inlineStr"><is><t>李四</t></is></c></row>'
          '</sheetData></worksheet>';
      final rows = XlsxReader.readRows(buildXlsx(sheet));
      expect(rows, hasLength(2));
      expect(rows[0][0], '张三');
      expect(rows[1][0], '李四');
    });
  });

  group('K-IO-02 纯数字日期不被当成 Excel 序列值', () {
    String csv(String dateCell) =>
        '日期,学生姓名,操作项目,原因,备注\n'
        '$dateCell,张三,表扬,认真,\n';

    test('四位年份 2026 判为日期不明确，跳过而不是编成 1905 年', () {
      final preview = ImportService.parseCsvText(csv('2026'), existing: const []);
      expect(preview.records, isEmpty, reason: '不能把 2026 当成序列值换算成 1905');
      expect(preview.skippedRows, 1);
    });

    test('四位年份 2101 判为日期不明确，跳过而不是编成 1905 年（B1-N-D-03）', () {
      final preview = ImportService.parseCsvText(
        csv('2101'),
        existing: const [],
      );
      expect(preview.records, isEmpty,
          reason: '2101 是年份不是 Excel 序列值，不能换算成 1905-10-04');
      expect(preview.skippedRows, 1);
    });

    test('紧凑日期 20260901 按 8 位年月日解析（C-D-05）', () {
      final preview = ImportService.parseCsvText(
        csv('20260901'),
        existing: const [],
      );
      // C-D-05：8 位纯数字是紧凑日期，不是 Excel 序列号（序列号上界 73415）。
      expect(preview.records, hasLength(1));
      expect(preview.records.single.date, '2026-09-01');
      expect(preview.skippedRows, 0);
    });

    test('真正的 Excel 序列值仍然正常换算（46357 → 2026-12-01）', () {
      final preview = ImportService.parseCsvText(
        csv('46357'),
        existing: const [],
      );
      expect(preview.records, hasLength(1));
      expect(preview.records.single.date, '2026-12-01');
    });

    test('超出上界的序列号 99999 仍判无效', () {
      final preview = ImportService.parseCsvText(
        csv('99999'),
        existing: const [],
      );
      expect(preview.records, isEmpty);
    });

    test('标准文本日期照旧解析', () {
      final preview = ImportService.parseCsvText(
        csv('2026/9/1'),
        existing: const [],
      );
      expect(preview.records.single.date, '2026-09-01');
    });
  });

  group('C-D-02 xlsx 公式缓存值', () {
    test('t="str" 的公式单元格使用 <v> 缓存值，而不是公式原文', () {
      final sheet =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
          '<row r="1"><c r="A1" t="inlineStr"><is><t>日期</t></is></c>'
          '<c r="B1" t="inlineStr"><is><t>学生姓名</t></is></c>'
          '<c r="C1" t="inlineStr"><is><t>操作项目</t></is></c>'
          '<c r="D1" t="inlineStr"><is><t>原因</t></is></c></row>'
          '<row r="2"><c r="A2" t="inlineStr"><is><t>2026-09-01</t></is></c>'
          '<c r="B2" t="str"><f>CONCAT("张","三")</f><v>张三</v></c>'
          '<c r="C2" t="inlineStr"><is><t>表扬</t></is></c>'
          '<c r="D2" t="str"><f>CONCAT("认真","听讲")</f><v>认真听讲</v></c></row>'
          '</sheetData></worksheet>';
      final preview = ImportService.parseExcelBytes(buildXlsx(sheet), existing: const []);
      expect(preview.hasError, isFalse);
      expect(preview.records, hasLength(1));
      expect(preview.records.single.studentName, '张三');
      expect(preview.records.single.reasons, '认真听讲');
    });
  });

}
