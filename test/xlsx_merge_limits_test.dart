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

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/services/import_limits.dart';
import 'package:class_management_system/services/xlsx_merge.dart';
import 'package:class_management_system/services/xlsx_reader.dart';

/// 审计 P2-13：合并单元格与单元格引用带来的"按列号补齐"放大。
///
/// 一个几十 KB 的 xlsx 只要写 `mergeCell ref="A1:XFD1048576"` 或
/// `c r="AAAA1"`，此前的实现就会按引用补齐出天文数字个空格子，表现为
/// 导入时卡死/闪退。这里验证：合法的合并照旧展开，超宽引用与超大合并区
/// 一律抛出可读的 [ImportLimitException]，并且不会静默把内容放错列。
void main() {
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

  String sheetWithCell(String reference) =>
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
      '<row r="1"><c r="A1" t="inlineStr"><is><t>姓名</t></is></c></row>'
      '<row r="2"><c r="$reference" t="inlineStr"><is><t>张三</t></is></c></row>'
      '</sheetData></worksheet>';

  tearDown(ImportLimits.debugResetLimits);

  group('阈值常量与边界', () {
    test('默认阈值与 Excel 硬上限一致', () {
      expect(ImportLimits.maxColumns, 16384);
      expect(ImportLimits.maxMergeCells, 500000);
    });

    test('等于上限放行，多一列拒绝', () {
      expect(
        () => ImportLimits.ensureColumnCount(ImportLimits.maxColumns),
        returnsNormally,
      );
      expect(
        () => ImportLimits.ensureColumnCount(ImportLimits.maxColumns + 1),
        throwsA(isA<ImportLimitException>()),
      );
      expect(
        () => ImportLimits.ensureMergeArea(ImportLimits.maxMergeCells),
        returnsNormally,
      );
      expect(
        () => ImportLimits.ensureMergeArea(ImportLimits.maxMergeCells + 1),
        throwsA(isA<ImportLimitException>()),
      );
    });
  });

  group('XlsxReader 单元格引用', () {
    test('四位字母的列引用被拒绝而不是错位', () {
      ImportLimits.debugLowerLimits(columns: 16);
      expect(
        () => XlsxReader.readRows(buildXlsx(sheetWithCell('AAAA1'))),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('列号超过上限时被拒绝', () {
      ImportLimits.debugLowerLimits(columns: 4);
      expect(
        () => XlsxReader.readRows(buildXlsx(sheetWithCell('F1'))),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('合法列引用照旧读到正确位置', () {
      ImportLimits.debugLowerLimits(columns: 4);
      final rows = XlsxReader.readRows(buildXlsx(sheetWithCell('D2')));
      expect(rows[1].length, greaterThanOrEqualTo(4));
      expect(rows[1][3], '张三');
      expect(rows[1][0], '');
    });

    test('零列引用（r="0" 之类）不会被当成合法位置', () {
      expect(
        () => XlsxReader.readRows(buildXlsx(sheetWithCell('0'))),
        throwsA(isA<ImportLimitException>()),
      );
    });
  });

  group('XlsxMerge 合并区展开', () {
    test('正常合并区把左上角铺满', () {
      final filled = XlsxMerge.fill(
        [
          ['日期', '姓名', ''],
          ['', '张三', ''],
          ['', '李四', ''],
        ],
        ['A1:A3'],
      );
      expect(filled[1][0], '日期');
      expect(filled[2][0], '日期');
      expect(filled[1][1], '张三');
    });

    test('整表合并的超大区域被拒绝', () {
      ImportLimits.debugLowerLimits(mergeCells: 10);
      expect(
        () => XlsxMerge.fill(
          [
            ['值'],
            [''],
          ],
          ['A1:Z1000'],
        ),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('超过列上限的合并区被拒绝', () {
      ImportLimits.debugLowerLimits(columns: 4);
      expect(
        () => XlsxMerge.fill(
          [
            ['值'],
            [''],
          ],
          ['A1:F2'],
        ),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('非法引用（四位字母）被忽略而不是算成巨大列号', () {
      final rows = [
        ['值', '', ''],
        ['', '', ''],
      ];
      final filled = XlsxMerge.fill(rows, ['A1:AAAA2']);
      expect(filled[1][0], '');
    });

    test('空白区域的合并区不做无谓填充', () {
      final rows = [
        ['', ''],
        ['张三', ''],
      ];
      final filled = XlsxMerge.fill(rows, ['A1:B2']);
      expect(filled[0][0], '');
      expect(filled[1][0], '张三');
    });
  });
}
