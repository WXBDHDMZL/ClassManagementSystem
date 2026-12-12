/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-11-21
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'import_limits.dart';

/// 直接读取 .xlsx 的最小实现，绕过 excel 包对关系目标路径的假设。
///
/// 主要用于 openpyxl / WPS 等把关系目标写成绝对路径（/xl/worksheets/...）
/// 的文件；Excel 包会拼成 xl//xl/... 而找不到工作表。
class XlsxReader {
  XlsxReader._();

  /// 兼容 openpyxl / WPS 等写出的绝对路径关系（`/xl/worksheets/...`），
  /// `excel` 包按相对路径拼会找不到工作表。
  static List<List<String>> readRows(
    List<int> bytes, {
    Set<String> headerKeywords = const {},
  }) => readRowsWithSpans(bytes, headerKeywords: headerKeywords).rows;

  /// 同 [readRows]，另外返回该表的合并区（形如 `A1:A2`），供
  /// [XlsxMerge.fill] 把左上角的值铺满整个合并区（审计 P2-13）。
  ///
  /// 审计 P2-16：此前兜底路径无条件取**第一张非空表**，与 excel 包路径
  /// （按 [headerKeywords] 在前 10 行挑选命中表）口径不一致 —— 工作簿里
  /// 有封面/说明表时，excel 包解码失败（openpyxl/WPS 绝对路径）就会读错表，
  /// 表现为"解析不到内容"。现在两条路径都先按关键词挑表，全不命中才退回
  /// 第一张非空表。
  static ({List<List<String>> rows, List<String> spans})
  readRowsWithSpans(List<int> bytes, {Set<String> headerKeywords = const {}}) {
    // 审计 A-08：zip 炸弹/超大表在这里挡住，别等解压完才发现内存不够。
    ImportLimits.ensureZipPayload(bytes, what: '表格文件');
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);

    final workbookEntry = archive.findFile('xl/workbook.xml');
    if (workbookEntry == null) {
      throw const FormatException('表格文件里没有工作簿（缺少 xl/workbook.xml）');
    }
    final workbook = XmlDocument.parse(_entryText(workbookEntry));

    final sharedStrings = <String>[];
    final sharedEntry = archive.findFile('xl/sharedStrings.xml');
    if (sharedEntry != null) {
      final sharedDoc = XmlDocument.parse(_entryText(sharedEntry));
      for (final item in sharedDoc.descendants.whereType<XmlElement>().where(
        (element) => element.name.local == 'si',
      )) {
        sharedStrings.add(_allText(item));
      }
    }

    final relationships = <String, String>{};
    final relEntry = archive.findFile('xl/_rels/workbook.xml.rels');
    if (relEntry != null) {
      final relDoc = XmlDocument.parse(_entryText(relEntry));
      for (final rel in relDoc.descendants.whereType<XmlElement>().where(
        (element) => element.name.local == 'Relationship',
      )) {
        String id = '';
        String target = '';
        for (final attribute in rel.attributes) {
          if (attribute.name.local == 'Id') id = attribute.value;
          if (attribute.name.local == 'Target') target = attribute.value;
        }
        if (id.isNotEmpty) relationships[id] = target;
      }
    }

    final sheets = workbook.descendants.whereType<XmlElement>().where(
      (element) => element.name.local == 'sheet',
    );
    final parsedSheets = <({List<List<String>> rows, List<String> spans})>[];
    for (final sheet in sheets) {
      String relationId = '';
      for (final attribute in sheet.attributes) {
        if (attribute.name.local == 'id') relationId = attribute.value;
      }
      final target = _normalizeXlsxTarget(relationships[relationId] ?? '');
      final sheetEntry = archive.findFile(target);
      if (sheetEntry == null) continue;
      final parsed = _parseXlsxSheet(_entryText(sheetEntry), sharedStrings);
      if (parsed.rows.any(
        (row) => row.any((cell) => cell.trim().isNotEmpty),
      )) {
        parsedSheets.add(parsed);
      }
    }
    if (parsedSheets.isEmpty) return (rows: const [], spans: const []);
    // 审计 P2-16：与 excel 包路径同口径 —— 先按表头关键词在前 10 行里挑表。
    if (headerKeywords.isNotEmpty) {
      for (final parsed in parsedSheets) {
        final limit = parsed.rows.length < 10 ? parsed.rows.length : 10;
        for (var i = 0; i < limit; i++) {
          if (parsed.rows[i].any(
            (cell) => headerKeywords.contains(cell.trim()),
          )) {
            return parsed;
          }
        }
      }
    }
    return parsedSheets.first;
  }

  static String _entryText(ArchiveFile entry) {
    // archive 4 起 ArchiveFile.content 固定是 Uint8List（readBytes 的别名），
    // 不再出现 String/List<int> 分支，直接按 UTF-8 解码即可。
    return utf8.decode(entry.content);
  }

  static String _normalizeXlsxTarget(String raw) {
    var target = raw.replaceAll('\\', '/');
    if (target.startsWith('/')) target = target.substring(1);
    if (target.startsWith('xl/')) return target;
    return 'xl/$target';
  }

  static ({List<List<String>> rows, List<String> spans}) _parseXlsxSheet(
    String xmlText,
    List<String> sharedStrings,
  ) {
    final document = XmlDocument.parse(xmlText);
    final rows = <List<String>>[];
    for (final row in document.descendants.whereType<XmlElement>().where(
      (element) => element.name.local == 'row',
    )) {
      // 审查 K-IO-01：Excel 会**省略空行**（`<row r="2">` 与 `<row r="5">`
      // 之间没有任何节点）。旧实现按"解析到第几条 row"决定行下标，而合并区
      // 却用 `r` 里的绝对行号填充 —— 文件中间一旦有空行，姓名与记录就会整体
      // 错位到别的学生身上（或凭空多出重复记录）。这里按 `r` 补齐空行。
      var rowNumber = rows.length + 1;
      for (final attribute in row.attributes) {
        if (attribute.name.local == 'r') {
          final parsed = int.tryParse(attribute.value.trim());
          if (parsed != null && parsed > 0) rowNumber = parsed;
        }
      }
      if (rowNumber > rows.length + 1) {
        final padCount = rowNumber - rows.length - 1;
        // 行号被改坏（如 r="99999999"）时不能凭一个属性把内存撑爆。
        ImportLimits.ensureRowCount(rows.length + padCount + 1);
        for (var i = 0; i < padCount; i++) {
          rows.add(<String>[]);
        }
      } else if (rowNumber < rows.length + 1) {
        // 行号重复/回退：按出现顺序继续追加，避免覆盖已解析的行。
        rowNumber = rows.length + 1;
      }
      final cells = <String>[];
      for (final cell in row.children.whereType<XmlElement>().where(
        (element) => element.name.local == 'c',
      )) {
        var column = cells.length;
        String reference = '';
        String type = '';
        for (final attribute in cell.attributes) {
          if (attribute.name.local == 'r') reference = attribute.value;
          if (attribute.name.local == 't') type = attribute.value;
        }
        if (reference.isNotEmpty) {
          // 审计 P2-13：非法/超宽引用此前会被静默当成第 0 列或撑爆列数组。
          // 现在直接报可读错误，避免"导入了但内容错位"。
          final parsed = _columnIndexOf(reference);
          if (parsed == null) {
            throw ImportLimitException(
              '表格里出现了无法识别的单元格位置「$reference」；'
              '请检查该表格是否被第三方工具改坏，或另存为后重试',
            );
          }
          column = parsed;
        }
        while (cells.length <= column) {
          cells.add('');
        }
        String value;
        if (type == 's') {
          final raw = _childText(cell, 'v');
          final index = int.tryParse(raw);
          value = index != null && index >= 0 && index < sharedStrings.length
              ? sharedStrings[index]
              : '';
        } else if (type == 'inlineStr') {
          value = _allText(cell);
        } else {
          value = _childText(cell, 'v');
        }
        cells[column] = value;
      }
      rows.add(cells);
    }
    // 审计 P2-13：合并区只有左上角有值，把区域信息一并带出去。
    final spans = <String>[
      for (final element in document.descendants.whereType<XmlElement>())
        if (element.name.local == 'mergeCell')
          for (final attribute in element.attributes)
            if (attribute.name.local == 'ref' && attribute.value.contains(':'))
              attribute.value,
    ];
    return (rows: rows, spans: spans);
  }

  static String _childText(XmlElement element, String localName) {
    for (final child in element.descendants.whereType<XmlElement>()) {
      if (child.name.local == localName) return child.innerText;
    }
    return '';
  }

  static String _allText(XmlElement element) {
    final buffer = StringBuffer();
    for (final text in element.descendants.whereType<XmlElement>().where(
      (node) => node.name.local == 't',
    )) {
      buffer.write(text.innerText);
    }
    return buffer.toString();
  }

  /// 把 `A1` 形式的引用解析成 0 起始的列号。
  ///
  /// 返回 null 表示引用不合法：字母位超过 Excel 的三位上限（XFD），或列号
  /// 超过 [ImportLimits.maxColumns]。审计 P2-13：此前这里对字母串长度不做
  /// 限制，`r="AAAAAAA1"` 会让列号累加成天文数字，随后的补齐循环直接吃光内存。
  static int? _columnIndexOf(String reference) {
    var index = 0;
    var letters = 0;
    for (final code in reference.codeUnits) {
      if (code >= 65 && code <= 90) {
        index = index * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        index = index * 26 + (code - 96);
      } else {
        break;
      }
      letters++;
      if (letters > 3) return null;
    }
    if (letters == 0 || index <= 0) return null;
    if (index > ImportLimits.columnLimit) return null;
    return index - 1;
  }

}
