/* 
 * 班级管理系统 - Class Management System 
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.10
 * 创建日期 (Created): 2026-07-25 
 * 
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'dart:isolate';

import 'package:excel/excel.dart' as excel;

import '../constants/time_periods.dart';
import '../models/student_record.dart';
import '../utils/app_date.dart';
import '../utils/record_text.dart';
import '../utils/import_time.dart';
import '../utils/student_name.dart';
import 'statistics_service.dart';
import 'import_limits.dart';
import 'xlsx_merge.dart';
import 'xlsx_reader.dart';

/// 导入预览结果：可导入的记录 + 供用户确认的统计信息。
class ImportPreview {
  const ImportPreview({
    required this.records,
    required this.skippedRows,
    required this.duplicates,
    required this.unknownStudents,
    this.duplicateImports = const [],
    this.fileDuplicates = 0,
    this.dateRange,
    this.skippedReasons = const <String, int>{},
    this.error,
  });

  /// 解析成功、等待导入的记录（已带唯一 ID）。
  final List<StudentRecord> records;

  /// 缺姓名/操作项目/日期等必填内容而被跳过的行数。
  final int skippedRows;

  /// 跳过原因分项统计（审计 K-IO-07）：预览里逐项显示，用户才知道该改哪里。
  final Map<String, int> skippedReasons;

  /// 与现有记录重复（日期+姓名+类型+时间段+时间+原因+备注）的**现有**记录，
  /// 勾选"覆盖重复"时需要先删除它们。
  final List<StudentRecord> duplicates;

  /// 上述重复行对应的**导入**记录：勾选"覆盖重复"时必须把它们写回去，
  /// 否则会出现"只删不写"导致数据丢失。
  final List<StudentRecord> duplicateImports;

  /// **文件内**重复（同一文件里完全相同的行）被跳过的行数（审计 P2-68：
  /// 此前静默跳过、预览与结果都不显示，用户对不上行数）。
  final int fileDuplicates;

  /// 名单里还没有的学生（去重，按出现顺序）。
  final List<String> unknownStudents;

  /// 记录日期范围："起 至 止"。
  final String? dateRange;

  /// 解析失败原因（文件格式不对、找不到表头等）。
  final String? error;

  bool get hasError => error != null;
  bool get hasData => records.isNotEmpty;
}

/// 记录导入服务：解析 Excel（.xlsx）与 CSV 表格，纯计算不涉及 UI。
/// 表头按名称识别，列顺序可任意；必需列为"日期""学生姓名""操作项目"。
class ImportService {
  ImportService._();

  /// 表头别名：值 → 可能的列名。
  static const List<String> _dateHeaders = ['日期'];
  static const List<String> _nameHeaders = ['学生姓名', '姓名'];
  static const List<String> _typeHeaders = ['操作项目', '类型'];
  static const List<String> _reasonHeaders = ['原因', '原因列表'];
  static const List<String> _periodHeaders = ['时间段', '时段'];
  static const List<String> _timeHeaders = ['时间'];
  static const List<String> _remarkHeaders = ['备注'];
  static const List<String> _recordedByHeaders = ['记录人'];

  /// 记录表的工作表挑选关键词（审计 P2-16）：与 [_matchHeader] 同口径，
  /// 供 [XlsxReader] 兜底路径挑选含记录表头的工作表。
  static const Set<String> _sheetHeaderKeywords = {
    '日期',
    '学生姓名',
    '姓名',
    '操作项目',
    '类型',
  };

  static int _idCounter = 0;

  /// 解析 Excel 字节：在全部工作表中找第一个含记录表头的工作表。
  ///
  /// [periods] 是时段快照，供跨 isolate 调用时传入（见 [parseExcelBytesAsync]）。
  static ImportPreview parseExcelBytes(
    List<int> bytes, {
    required List<StudentRecord> existing,
    List<Map<String, String>>? periods,
  }) {
    try {
      if (bytes.isEmpty) {
        return _failure('表格文件是空的，请确认文件已正确保存后重新导入');
      }
      // 审计 A-08：字节上限 + 行数上限，超限直接给可读错误，不静默截断。
      ImportLimits.ensureFileBytes(bytes.length, what: '表格文件');
      // B1-N-D-02：主路径此前直接 decodeBytes，压缩炸弹/超大解压量只有
      // XlsxReader 兜底才会检查；先在这里做同样的 zip 容器校验。
      ImportLimits.ensureZipPayload(bytes, what: '表格文件');
      late List<List<List<String>>> sheets;
      try {
        final workbook = excel.Excel.decodeBytes(bytes);
        sheets = [
          for (final name in workbook.tables.keys)
            // 审计 P2-13：合并单元格只有左上角有值，纵向合并的日期/姓名会让
            // 后续行被当成"缺姓名/缺日期"静默跳过。先把合并区铺满再解析。
            XlsxMerge.fill(
              [
                for (final row in workbook.tables[name]!.rows)
                  row.map((cell) => _cellText(cell?.value)).toList(),
              ],
              workbook.tables[name]!.spannedItems,
            ),
        ];
      } on Object {
        // 审计 P2-16：兜底路径同样按表头关键词挑表（此前无条件取第一张非空表）。
        final parsed = XlsxReader.readRowsWithSpans(
          bytes,
          headerKeywords: _sheetHeaderKeywords,
        );
        if (parsed.rows.isEmpty) rethrow;
        sheets = [XlsxMerge.fill(parsed.rows, parsed.spans)];
      }
      // C-D-10：部分生成器会省略 cell/row 的 r 属性，excel 包会静默读出
      // 0 行且不抛异常。若所有工作表都为空但文件本身非空，再用按顺序
      // 补齐行列的 XlsxReader 兜底，避免用户只看到“没找到表头”。
      final allEmpty = sheets.every(
        (rows) =>
            rows.isEmpty ||
            rows.every((row) => row.every((cell) => cell.trim().isEmpty)),
      );
      if (allEmpty) {
        final parsed = XlsxReader.readRowsWithSpans(
          bytes,
          headerKeywords: _sheetHeaderKeywords,
        );
        if (parsed.rows.isNotEmpty) {
          sheets = [XlsxMerge.fill(parsed.rows, parsed.spans)];
        }
      }
      for (final rows in sheets) {
        if (_findHeaderRow(rows) == null) continue;
        ImportLimits.ensureRowCount(rows.length);
        return _buildFromRows(rows, existing, periods);
      }
      return _failure('表格里没找到记录表头（需要包含"学生姓名""操作项目"等列）');
    } on ImportLimitException catch (e) {
      return _failure(e.message);
    } catch (e) {
      return _failure('读取 Excel 失败，文件可能已损坏或格式不受支持（$e）');
    }
  }

  /// 解析 CSV 文本（UTF-8，支持带引号的字段）。
  static ImportPreview parseCsvText(
    String text, {
    required List<StudentRecord> existing,
    List<Map<String, String>>? periods,
  }) {
    try {
      final rows = _parseCsv(text);
      ImportLimits.ensureRowCount(rows.length, what: 'CSV 文件');
      if (_findHeaderRow(rows) == null) {
        return _failure('表格里没找到记录表头（需要包含"学生姓名""操作项目"等列）');
      }
      return _buildFromRows(rows, existing, periods);
    } catch (e) {
      return _failure('读取 CSV 失败：$e');
    }
  }

  /// [parseExcelBytes] 的隔离版本（性能批 H4）：xlsx 解码 + 全表判重是纯计算，
  /// 大表（数千行）可达数百毫秒，放后台 isolate 执行避免导入预览时冻结界面。
  /// [ImportPreview] 与 [StudentRecord] 都是纯数据对象，可安全跨 isolate 返回。
  ///
  /// 修复（2026-10-05 复查 P0）：时段状态**必须在这里（主 isolate）取快照**。
  /// `time_periods.dart` 的自定义时段是模块级可变全局，后台 isolate 读到的
  /// 是出厂值 —— 不传快照时，所有自定义时段都会反查失败、periodKey 落空串，
  /// 记录被静默归到"无时段"，且判重键变化导致同一条记录可被重复导入。
  static Future<ImportPreview> parseExcelBytesAsync(
    List<int> bytes, {
    required List<StudentRecord> existing,
  }) {
    final periods = effectivePeriods();
    return Isolate.run(
      () => parseExcelBytes(bytes, existing: existing, periods: periods),
    );
  }

  /// [parseCsvText] 的隔离版本（性能批 H4）：大 CSV 的逐字符解析 + 判重同样
  /// 放后台执行。注意调用方须先完成 [TransferService.decodeCsv] 的编码校验。
  ///
  /// 时段快照同[parseExcelBytesAsync]（P0 修复），必须在主 isolate 侧取。
  static Future<ImportPreview> parseCsvTextAsync(
    String text, {
    required List<StudentRecord> existing,
  }) {
    final periods = effectivePeriods();
    return Isolate.run(
      () => parseCsvText(text, existing: existing, periods: periods),
    );
  }

  // -------------------- 内部实现 --------------------

  /// 单元格文本（供分类导入导出服务复用）：日期型转成 yyyy-MM-dd。
  static String cellTextOf(excel.CellValue? value) => _cellText(value);

  /// CSV 行解析（供分类导入导出服务复用）。
  static List<List<String>> parseCsvRows(String text) => _parseCsv(text);

  /// 记录判重身份串（供数据包"补充导入"等复用，与表格导入**完全同口径**）。
  /// X-15：此前数据包补充导入自拼 `日期|姓名|类型|时间|原因`，漏了 **时段** 与
  /// **备注** —— 只有这两项不同的记录会被误判为重复而静默丢弃。
  static String recordIdentityKey(StudentRecord record) => _identityKey(
    record.date ?? '',
    record.studentName,
    record.operationType,
    record.timestamp,
    record.reasons,
    periodKey: record.periodKey,
    remark: record.remark,
  );

  static ImportPreview _failure(String message) {
    return ImportPreview(
      records: const [],
      skippedRows: 0,
      duplicates: const [],
      unknownStudents: const [],
      error: message,
    );
  }

  /// 单元格转文本：日期型转成 yyyy-MM-dd，其余取文本形式。
  static String _cellText(excel.CellValue? value) {
    if (value == null) return '';
    if (value is excel.DateCellValue) {
      final iso = value.asDateTimeLocal().toIso8601String();
      return iso.length >= 10 ? iso.substring(0, 10) : iso;
    }
    // 修复（1.5，2026-10-03 审查）：`DateTimeCellValue` 与 `DateCellValue`
    // 在 excel 包里是**兄弟类**（不是子类），只判 DateCellValue 会让"带时间"的
    // 日期格落到 `toString()` 分支得到 `2026-10-01T08:30:00.000Z`，
    // 拆分后段数≠3 → 整行被当成"日期缺失"跳过（用户看到"跳过 N 行"却不知原因）。
    if (value is excel.DateTimeCellValue) {
      final dateTime = value.asDateTimeLocal();
      final iso = dateTime.toIso8601String();
      // 修复（审计 P2-43）：带时间（非午夜）的单元格保留时分秒 —— Excel 的
      // "时间"型单元格（序列值 1899-12-31 08:30）此前被截成日期，再被
      // _normalizeTime 静默归零；日期列会在 _normalizeDate 里剥掉时间部分。
      final hasTime =
          dateTime.hour != 0 || dateTime.minute != 0 || dateTime.second != 0;
      if (hasTime && iso.length >= 19) {
        return '${iso.substring(0, 10)} ${iso.substring(11, 19)}';
      }
      return iso.length >= 10 ? iso.substring(0, 10) : iso;
    }
    // 审计 A-21：公式单元格（`=SUM(A1:A2)` 之类）在 excel 包里只有公式
    // 文本、没有缓存值。此前落到 `toString()`，把公式原文当成姓名/原因
    // 写进库：既污染数据，又让判重键与真实记录对不上。这里按"空单元格"
    // 处理，含公式必填列的行会被正常计入"跳过 N 行"。
    if (value is excel.FormulaCellValue) {
      // C-D-02：excel 补丁现在保留 `<v>` 缓存值。文本公式/WPS 导出的
      // t="str" 有缓存文本，应作为单元格值导入；数值公式缓存是结果值；
      // 错误值（#DIV/0! 等）仍按空处理，避免把错误串写进姓名/原因。
      final cached = value.cachedValue;
      if (cached == null || cached.isEmpty || cached.startsWith('#')) {
        return '';
      }
      return cached.trim();
    }
    return value.toString().trim();
  }

  /// 在开头若干行里找表头行：同时包含姓名列与操作项目列。
  static _HeaderMap? _findHeaderRow(List<List<String>> rows) {
    // C-D-09：标题/说明行可能超过 10 行，原上限会把带长抬头的表格误判为
    // “没有表头”。50 行仍能挡住整表扫描，同时覆盖常见导出模板。
    final limit = rows.length < 50 ? rows.length : 50;
    for (var i = 0; i < limit; i++) {
      final map = _matchHeader(rows[i]);
      if (map != null) {
        map.rowIndex = i;
        return map;
      }
    }
    return null;
  }

  static _HeaderMap? _matchHeader(List<String> row) {
    final map = _HeaderMap();
    for (var i = 0; i < row.length; i++) {
      final title = row[i].trim();
      if (title.isEmpty) continue;
      // 修复（审计 P2-44）：重名列统一 first-wins（此前日期/姓名/类型取最后
      // 一列、其余列取第一列；同一文件同时含"操作项目"和"类型"两列时会选错）。
      if (_dateHeaders.contains(title)) {
        map.date ??= i;
      } else if (_nameHeaders.contains(title)) {
        map.name ??= i;
      } else if (_typeHeaders.contains(title)) {
        map.type ??= i;
      } else if (_reasonHeaders.contains(title)) {
        map.reason ??= i;
      } else if (_periodHeaders.contains(title)) {
        map.period ??= i;
      } else if (_timeHeaders.contains(title)) {
        map.time ??= i;
      } else if (_remarkHeaders.contains(title)) {
        map.remark ??= i;
      } else if (_recordedByHeaders.contains(title)) {
        map.recordedBy ??= i;
      }
    }
    if (map.name == null || map.type == null) return null;
    return map;
  }

  static ImportPreview _buildFromRows(
    List<List<String>> rows,
    List<StudentRecord> existing, [
    List<Map<String, String>>? periods,
  ]) {
    final header = _findHeaderRow(rows);
    if (header == null) {
      return _failure('表格里没找到记录表头（需要包含"学生姓名""操作项目"等列）');
    }
    // V5 起日期列必填；旧版无日期列的表格直接拒绝，避免历史记录被写成今天。
    if (header.date == null) {
      return _failure('表格缺少“日期”列，V5.0.0 不再按今天导入。请使用当前版本重新导出记录。');
    }

    final existingKeys = <String>{};
    // 文件内判重必须独立于“与现有记录判重”，否则重复导入同一份文件时，
    // 每一行都会被当成“文件内重复”，界面数字虚高。
    final fileSeenKeys = <String>{};
    final existingByIdentity = <String, StudentRecord>{};
    // P2-10：另存一份"不含时间"的键表，供"表格没勾选时间列"时兜底判重。
    final existingByTimeAgnostic = <String, StudentRecord>{};
    for (final record in existing) {
      final key = _identityKey(
        record.date ?? '',
        record.studentName,
        record.operationType,
        record.timestamp,
        record.reasons,
        periodKey: record.periodKey,
        remark: record.remark,
      );
      existingKeys.add(key);
      existingByIdentity[key] = record;
      existingByTimeAgnostic[_identityKey(
            record.date ?? '',
            record.studentName,
            record.operationType,
            '00:00:00',
            record.reasons,
            periodKey: record.periodKey,
            remark: record.remark,
          )] =
          record;
    }

    final usedIds = existing.map((record) => record.id).toSet();
    final records = <StudentRecord>[];
    final duplicates = <StudentRecord>[];
    final duplicateImports = <StudentRecord>[];
    // X-6：同一条现有记录只允许对应一条"覆盖写回"记录。此前只有 duplicates
    // 去重、duplicateImports 不去重 —— 文件里同一条重复行出现两次（或两行都
    // 命中同一条现有记录）时，会写回两条，而旧记录只删一条 → 库里凭空多一条。
    final duplicateMatchIds = <String>{};
    final unknown = <String>[];
    final knownNames = <String>{
      for (final record in existing) record.studentName,
    };
    var skipped = 0;
    final skipReasons = <String, int>{};
    void skipLine(String reason) {
      skipped++;
      skipReasons[reason] = (skipReasons[reason] ?? 0) + 1;
    }
    // 审计 P2-68：文件内重复行计入独立计数（此前静默跳过）。
    var fileDuplicates = 0;
    String? minDate;
    String? maxDate;

    for (var i = header.rowIndex + 1; i < rows.length; i++) {
      final row = rows[i];
      String cell(int? index) {
        if (index == null || index >= row.length) return '';
        return row[index].trim();
      }

      final name = cell(header.name);
      final type = cell(header.type);
      final date = _normalizeDate(cell(header.date!));
      if (name.isEmpty || date == null) {
        // 整行空白（表格末尾常见）不计入跳过数量。
        if (row.any((value) => value.trim().isNotEmpty)) {
          skipLine('缺姓名或日期');
        }
        continue;
      }
      if (type != '表扬' && type != '批评') {
        skipLine('操作项目不是表扬/批评');
        continue;
      }
      // 审计 A-04：记录导入此前只把超长姓名截断到 30 字（与名单导入
      // `validateStudentName` 直接拒绝的口径相反），前 30 字相同的两个人
      // 还会被合并成同一学生。这里与名单导入统一为"拒绝该行并计入跳过"。
      if (validateStudentName(name) != null) {
        skipLine('姓名不合规');
        continue;
      }

      // 审计 A-21：时间写错（如 25:99）此前被静默归零成 00:00:00，
      // 用户以为导入成功、时间却变了。改为判定该行无效并计入跳过。
      final time = _normalizeTime(cell(header.time));
      if (time == null) {
        skipLine('时间无法识别');
        continue;
      }
      final reasons = cell(header.reason);
      final periodText = cell(header.period);
      final periodKey = matchTimePeriodKey(periodText, periods);
      // 审计 K-IO-06：写了时段却认不出来时，不能静默归到"无时段"——那会把
      // 记录放进错处的时段，判重键也随之变化。整行跳过并计数（跳过数会显示在
      // 导入预览里），用户能据此修正时段名再导。
      if (periodText.isNotEmpty && periodKey.isEmpty) {
        skipLine('时段无法识别');
        continue;
      }
      final remark = cell(header.remark);
      // 导出时旧记录写“未记录”，回导时按空处理，不能把它当成真实记录人。
      final recordedByText = cell(header.recordedBy);
      final recordedBy = recordedByText == '未记录' ? '' : recordedByText;
      final key = _identityKey(
        date,
        name,
        type,
        time,
        reasons,
        periodKey: periodKey,
        remark: remark,
      );

      // P2-10 修复：两侧同口径判重——表格带"时间"列时按完整键匹配；
      // 表格缺"时间"列时降级为"不含时间"键匹配（对应"导出时取消勾选时间列"
      // 的场景），避免同一份文件反复导入不断产生重复记录。
      final timeAgnosticKey = _identityKey(
        date,
        name,
        type,
        '00:00:00',
        reasons,
        periodKey: periodKey,
        remark: remark,
      );
      // 降级匹配的触发条件是"**该行时间为空**"，而不只是"表头缺时间列"：
      // 时间列存在但整列为空（用户在 Excel 里清空了值）同样要能判重。
      final rowHasNoTime = time.isEmpty || time == '00:00:00';
      final existingMatch =
          existingByIdentity[key] ??
          (rowHasNoTime ? existingByTimeAgnostic[timeAgnosticKey] : null);
      // 同一文件内部也判重：同一行出现两次只导入一条。
      final isFileDuplicate = !fileSeenKeys.add(key);
      if (isFileDuplicate) fileDuplicates++;
      if (existingMatch != null || isFileDuplicate) {
        // 修复（1.14，2026-10-03 审查）：只有"与现有记录重复"的行才进入
        // duplicateImports（勾选"覆盖重复"时写回它）；**文件内重复行只跳过**。
        // 此前 add 无条件执行，导致文件里同时存在"与库重复"和"文件内自重复"时，
        // 勾选覆盖会把自重复那行也写进库 → 库里凭空多出一条重复记录。
        if (existingMatch != null && duplicateMatchIds.add(existingMatch.id)) {
          // 同一条现有记录只记一次：避免"重复 N 条"计数虚高，也避免覆盖时写回多条。
          duplicates.add(existingMatch);
          duplicateImports.add(
            StudentRecord(
              id: _generateId(usedIds),
              studentName: name,
              operationType: type,
              reasons: reasons,
              periodKey: periodKey,
              periodName: periodKey.isEmpty
                  ? periodText
                  : getTimePeriodName(periodKey, periods),
              remark: remark,
              // 修复（1.15）：表格没给时间（00:00:00）时**沿用被覆盖记录的真实时间**，
              // 否则"覆盖重复"会把原本带时间的记录改写成午夜时刻。
              timestamp:
                  time == '00:00:00' && existingMatch.timestamp.isNotEmpty
                  ? existingMatch.timestamp
                  : time,
              isAppended: false,
              isImported: true,
              date: date,
              // 表格没带记录人时保留被覆盖记录的原记录人，避免导入擦除留痕。
              recordedBy: recordedBy.isEmpty
                  ? existingMatch.recordedBy
                  : recordedBy,
            ),
          );
        }
        continue;
      }

      records.add(
        StudentRecord(
          id: _generateId(usedIds),
          studentName: name,
          operationType: type,
          reasons: reasons,
          periodKey: periodKey,
          periodName: periodKey.isEmpty
              ? periodText
              : getTimePeriodName(periodKey, periods),
          remark: remark,
          timestamp: time,
          // 导入的历史记录标"导入"，与当天新记录、事后补录区分开。
          isAppended: false,
          isImported: true,
          date: date,
          recordedBy: recordedBy,
        ),
      );
      if (minDate == null || date.compareTo(minDate) < 0) minDate = date;
      if (maxDate == null || date.compareTo(maxDate) > 0) maxDate = date;
      if (!knownNames.contains(name)) {
        knownNames.add(name);
        unknown.add(name);
      }
    }

    return ImportPreview(
      records: records,
      skippedRows: skipped,
      duplicates: duplicates,
      duplicateImports: duplicateImports,
      fileDuplicates: fileDuplicates,
      skippedReasons: Map<String, int>.unmodifiable(skipReasons),
      unknownStudents: unknown,
      dateRange: minDate == null ? null : '$minDate 至 $maxDate',
    );
  }

  /// 归一化日期：支持 2026-09-01 / 2026/9/1 / 2026.9.1，以及带时间的写法。
  static String? _dateFromParts(int year, int month, int day) {
    if (year < kMinSupportedYear || year > kMaxSupportedYear) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final date = DateTime(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return StatisticsService.dateString(date);
  }

  static String? _normalizeDate(String text) {
    if (text.isEmpty) return null;
    // 修复（复查 3.3）：网页版或第三方工具导出的日期列常是**文本型 ISO 串**
    // （`2026-10-01T08:30:00.000Z`）或带时间的文本（`2026-10-01 08:30:00`）。
    // 此前拆分后段数≠3 → 整行被判为"日期缺失"跳过（用户只看到"跳过 N 行"）。
    // 先剥掉时间部分：'T' / 't' / 空格之后的全部内容（含 Z 时区标记）。
    var value = text.trim();
    final cut = value.indexOf(RegExp(r'[Tt ]'));
    if (cut > 0) value = value.substring(0, cut);
    // C-D-05：支持 20260901 与 2026年9月1日；此前它们分别被当序列号/段数
    // 不符而整行跳过，提示却只写“缺姓名或日期”，用户无法定位。
    final compact = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(value);
    if (compact != null) {
      return _dateFromParts(
        int.parse(compact.group(1)!),
        int.parse(compact.group(2)!),
        int.parse(compact.group(3)!),
      );
    }
    final chinese = RegExp(r'^(\d{4})年(\d{1,2})月(\d{1,2})日$').firstMatch(value);
    if (chinese != null) {
      return _dateFromParts(
        int.parse(chinese.group(1)!),
        int.parse(chinese.group(2)!),
        int.parse(chinese.group(3)!),
      );
    }
    // 审计 P2-30：xlsx 兜底读取器会把日期单元格的序列号原样返回
    // （如 46357）。日期列拿到纯数字时按 Excel 1900 日期系统换算；
    // 限制在 1900-01-01 到 2100-12-31 的序列号范围，避免把学号等
    // 纯数字误当日期。
    //
    // 审查 K-IO-02：`2026`、`20260901` 这类**四位年份/八位日期数字**同样落在
    // 上面的序列号区间里，会被换算成 1905-07-18 之类的荒唐日期并静默导入
    // （skippedRows=0，用户完全看不出来）。纯数字必须先排除"像年份/像
    // yyyymmdd"的形态，只把真正的 Excel 序列值（1900-01-01 起的天数）当日期。
    final serial = double.tryParse(value);
    if (serial != null && _looksLikeDateDigits(value) == false) {
      if (serial >= 1 && serial <= 73415) {
        final date = DateTime(
          1899,
          12,
          30,
        ).add(Duration(days: serial.floor()));
        if (date.year >= kMinSupportedYear && date.year <= kMaxSupportedYear) {
          return StatisticsService.dateString(date);
        }
        return null;
      }
      // 落在序列号区间之外（如 99999）同样不是合法日期。
      return null;
    }
    // 纯数字但不是合法日期形态（如 2026）：判为"日期不明确"，交由调用方
    // 跳过该行并计入 skippedRows，而不是编造一个 1905 年的日期。
    if (serial != null) return null;
    final normalized = value.replaceAll('/', '-').replaceAll('.', '-');
    final parts = normalized.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    // G-31：上界与下游统一为 kMaxSupportedYear（2100）——此前放行到 9999，
    // 2101+ 日期能过预览（提示"可导入 N 条"）却被下游 isValidYmdDate 静默丢弃。
    if (year < kMinSupportedYear || year > kMaxSupportedYear) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final date = DateTime(year, month, day);
    // 2 月 31 日这类会被 DateTime 滚动到下个月，这里直接判为非法。
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return StatisticsService.dateString(date);
  }

  /// 纯数字文本是否"看起来像日期而不是 Excel 序列值"。
  ///
  /// 4 位且落在 1900~2100 → 年份；8 位且能拆成合法 yyyymmdd → 紧凑日期；
  /// 6 位且能拆成合法 yyyymm → 年月。其余纯数字仍按 Excel 序列值处理。
  static bool _looksLikeDateDigits(String value) {
    if (!RegExp(r'^\d+$').hasMatch(value)) return false;
    if (value.length == 4) {
      final year = int.tryParse(value);
      // B1-N-D-03：`2101`（以及任何 4 位年份数）落在 Excel 序列号 1..73415
      // 内，旧逻辑只排除 1900..2100，导致 2101 被换算成 1905-10-04 静默入库。
      // 4 位纯数字在日期列里只可能是年份，不是序列值；一律判为日期不明确。
      return year != null && year >= 1000 && year <= 9999;
    }
    if (value.length == 8) {
      final year = int.tryParse(value.substring(0, 4));
      final month = int.tryParse(value.substring(4, 6));
      final day = int.tryParse(value.substring(6, 8));
      if (year == null || month == null || day == null) return false;
      if (year < kMinSupportedYear || year > kMaxSupportedYear) return false;
      if (month < 1 || month > 12 || day < 1 || day > 31) return false;
      final date = DateTime(year, month, day);
      return date.year == year && date.month == month && date.day == day;
    }
    if (value.length == 6) {
      final year = int.tryParse(value.substring(0, 4));
      final month = int.tryParse(value.substring(4, 6));
      return year != null &&
          month != null &&
          year >= kMinSupportedYear &&
          year <= kMaxSupportedYear &&
          month >= 1 &&
          month <= 12;
    }
    return false;
  }

  /// 归一化时间：支持 HH:mm 与 HH:mm:ss，缺失时用 00:00:00。
  ///
  /// 返回 null 表示"这一格写了时间但根本不合法"（如 25:99、8点半），
  /// 由调用方判定整行无效 —— 不再静默归零（审计 A-21）。
  /// 归一化时间：委托给 [ImportTime]（审计 P2-3：WPS 的序列值与中文前缀）。
  static String? _normalizeTime(String text) => ImportTime.normalize(text);


  /// 判重用的身份串：日期+姓名+类型+时间+原因。
  static String _identityKey(
    String date,
    String name,
    String type,
    String time,
    String reasons, {
    String periodKey = '',
    String remark = '',
  }) {
    // B-07：判重键必须与写入侧净化口径一致（trim/限长/顿号规范化），否则
    // “带空格/超长姓名”的表格会先被写成净化后的值，再导入时判重不命中 → 重复。
    final normalizedName = RecordText.normalizeName(name);
    final normalizedReasons = RecordText.normalizeReasons(reasons);
    final normalizedRemark = RecordText.normalizeRemark(remark);
    final normalizedDate = date.trim();
    final normalizedType = type.trim();
    // P2-10 修复：时间列缺失时归一化恒为 00:00:00，会让同一份文件反复导入
    // 不断产生重复记录；此时身份串降级为"不含时间"。
    final timePart = time.trim() == '00:00:00' ? '' : time.trim();
    return '$normalizedDate|$normalizedName|$normalizedType|$timePart|'
        '$normalizedReasons|${periodKey.trim()}|$normalizedRemark';
  }

  static String _generateId(Set<String> used) {
    var id = 'imp${DateTime.now().microsecondsSinceEpoch}${_idCounter++}';
    while (used.contains(id)) {
      id = 'imp${DateTime.now().microsecondsSinceEpoch}${_idCounter++}';
    }
    used.add(id);
    return id;
  }

  /// 极简 CSV 解析：支持双引号包裹字段（含逗号与换行）与 "" 转义。
  ///
  /// 审计 P1-6 修复（RFC 4180 状态机）：
  /// - 只有**字段起点**的引号才进入引号态。此前字段中间出现裸引号
  ///   （如 `张三"备注`）也会进入引号态，把后续所有逗号/换行都吞进字段，
  ///   整批数据被静默并成一行。
  /// - 文件结束时若仍处于引号态，说明引号未配对：抛出 [FormatException]，
  ///   由调用方按"解析失败"提示用户，绝不静默返回残缺结果。
  static List<List<String>> _parseCsv(String text) {
    var content = text;
    // B1-N-D-13：某些导出工具会写双 BOM（或 BOM+零宽空格）；只剥一个会让
    // 表头首格变成不可见字符，整表被判定“没有表头”。全部前导 BOM/ZWSP 都去掉。
    while (content.isNotEmpty &&
        (content.startsWith('\uFEFF') || content.startsWith('\u200B'))) {
      content = content.substring(1);
    }
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    // 当前字段是否还没有任何字符（用于判断"字段起点"）。
    var atFieldStart = true;
    for (var i = 0; i < content.length; i++) {
      final char = content[i];
      if (inQuotes) {
        if (char == '"') {
          if (i + 1 < content.length && content[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
            // 闭合引号之后不应再有裸字符（RFC 4180）；这里宽容处理：后续字符
            // 继续按普通字段内容追加，但不再允许重新进入引号态。
            atFieldStart = false;
          }
        } else {
          field.write(char);
        }
        continue;
      }
      if (char == '"' && atFieldStart) {
        inQuotes = true;
        continue;
      }
      if (char == ',') {
        row.add(field.toString());
        field.clear();
        atFieldStart = true;
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < content.length && content[i + 1] == '\n') {
          i++;
        }
        row.add(field.toString());
        field.clear();
        rows.add(row);
        row = <String>[];
        atFieldStart = true;
      } else {
        field.write(char);
        atFieldStart = false;
      }
    }
    if (inQuotes) {
      throw const FormatException('CSV 引号未配对，文件可能已损坏');
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }
}

/// 表头列位置（null 表示该列不存在）。
class _HeaderMap {
  int rowIndex = 0;
  int? date;
  int? name;
  int? type;
  int? reason;
  int? period;
  int? time;
  int? remark;
  int? recordedBy;
}
