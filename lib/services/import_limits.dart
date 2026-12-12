/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-11-28
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// 导入上限被突破时抛出。继承 [FormatException]，这样已经按
/// `on FormatException` 分流"文件格式不对"的调用方（名单导入预览等）
/// 会直接把 [message] 当成可读错误展示给用户，不需要额外改造。
///
/// 审计 A-08：此前 Excel/CSV/Word/数据包的导入路径完全没有体积、解压量
/// 与行数上限。一个几百 MB 的表格、或压缩比 1000:1 的 zip 炸弹，会在
/// `ZipDecoder().decodeBytes()` / `Excel.decodeBytes()` 里直接把内存吃光，
/// 表现为"点导入后程序卡死或静默退出"，属于必须挡住的可利用面。
class ImportLimitException extends FormatException {
  ImportLimitException(super.message);
}

/// 导入的硬上限。数值按"一个班级一学年的真实数据量 + 充裕余量"取整：
/// 20 MB 的表格约等于三十万行文本；80 MB 解压量足够放下几千张表；
/// 2 万行远超任何一学期的记录条数。
class ImportLimits {
  ImportLimits._();

  /// 单个导入文件的字节上限（压缩后的大小）。
  static const int maxFileBytes = 20 * 1024 * 1024;

  /// 单个 zip 容器（xlsx/docx）解压后的总字节上限。
  static const int maxZipUncompressedBytes = 80 * 1024 * 1024;

  /// 单个 zip 容器的条目数上限（防御"几十万个小条目"式的解压放大）。
  static const int maxZipEntries = 5000;

  /// 单个表格/文本的行数上限。
  static const int maxRows = 20000;

  /// 单个表格的列数上限（Excel 自身的硬上限是 XFD = 16384 列）。
  ///
  /// 审计 P2-13：合并单元格的 ``mergeCell ref="A1:XFD1048576"`` 与单元格引用
  /// ``r="AAAA1"`` 都会让表格按"引用的列号"补齐空列。此前没有任何上界，
  /// 一个几十 KB 的 xlsx 就能让补齐循环把内存吃光（表现为导入时卡死/闪退）。
  static const int maxColumns = 16384;

  /// 单个数据包里记录与考勤的总条数上限。
  ///
  /// 审计 P3-18：数据包是 JSON，解析时先把整段文本建成对象树，条目数没有
  /// 上限时一个 40 MB 的包就能让后续排序/统计把内存吃光。20 万条远超任何
  /// 一所学校的真实总量（每学期约 2 万条）。
  static const int maxPackageRecords = 200000;

  /// 单个合并区（以及一次展开的所有合并区）最多填充多少个格子。
  ///
  /// 500k 个格子约 8 MB 字符串引用，远超真实表格的合并需求（成绩表最多
  /// 几百个合并区、每个几十格），但足以挡住"整表合并"式的解压放大。
  static const int maxMergeCells = 500000;

  /// 测试用的可下调上限：真实阈值（20 MB / 80 MB / 5000 / 20000）没法在
  /// 单测里造出对应体量的样本，所以允许测试把阈值临时调低来验证拦截分支。
  /// 只允许下调，[debugResetLimits] 恢复默认值。
  static int _testFileBytes = maxFileBytes;
  static int _testZipUncompressedBytes = maxZipUncompressedBytes;
  static int _testZipEntries = maxZipEntries;
  static int _testRows = maxRows;
  static int _testPackageRecords = maxPackageRecords;
  static int _testColumns = maxColumns;
  static int _testMergeCells = maxMergeCells;

  @visibleForTesting
  static void debugLowerLimits({
    int? fileBytes,
    int? zipUncompressedBytes,
    int? zipEntries,
    int? rows,
    int? records,
    int? columns,
    int? mergeCells,
  }) {
    // 审计 C-20：**只降不升** —— 与当前生效值比较，而不是与常量比较。
    // 旧实现取 `min(value, 常量)`，于是 `debugLowerLimits(rows: 3)` 之后再
    // `debugLowerLimits(rows: 10)` 会把阈值升回 10（用例顺序一变结论就变），
    // 传大于等于默认值的参数还会被夹成默认值（等于偷偷复位）。
    if (fileBytes != null) {
      _testFileBytes = _clampDown(fileBytes, _testFileBytes);
    }
    if (zipUncompressedBytes != null) {
      _testZipUncompressedBytes = _clampDown(
        zipUncompressedBytes,
        _testZipUncompressedBytes,
      );
    }
    if (zipEntries != null) {
      _testZipEntries = _clampDown(zipEntries, _testZipEntries);
    }
    if (rows != null) _testRows = _clampDown(rows, _testRows);
    if (records != null) {
      _testPackageRecords = _clampDown(records, _testPackageRecords);
    }
    if (columns != null) _testColumns = _clampDown(columns, _testColumns);
    if (mergeCells != null) {
      _testMergeCells = _clampDown(mergeCells, _testMergeCells);
    }
  }

  /// 复位全部上限到常量（审计 C-20：新增的 columns/mergeCells/records 也必须
  /// 复原，否则同文件后续用例会在被下调过的阈值下运行）。
  @visibleForTesting
  static void debugResetLimits() {
    _testFileBytes = maxFileBytes;
    _testZipUncompressedBytes = maxZipUncompressedBytes;
    _testZipEntries = maxZipEntries;
    _testRows = maxRows;
    _testPackageRecords = maxPackageRecords;
    _testColumns = maxColumns;
    _testMergeCells = maxMergeCells;
  }

  /// 当前生效的数据包条目上限（测试会下调）。
  static int get packageRecordLimit => _testPackageRecords;

  /// 当前生效的列数上限（测试会下调）。
  static int get columnLimit => _testColumns;

  /// 当前生效的合并区格子上限（测试会下调）。
  static int get mergeCellLimit => _testMergeCells;

  /// 只降不升：比 [current]（当前生效值）更大或相等的请求一律忽略（审计 C-20）。
  static int _clampDown(int value, int current) =>
      value < current ? value : current;

  /// 当前生效的单文件字节上限（测试会下调）。
  static int get fileByteLimit => _testFileBytes;

  /// 检查原始字节数。
  static void ensureFileBytes(int bytes, {String what = '文件'}) {
    if (bytes <= 0) return;
    if (bytes > _testFileBytes) {
      throw ImportLimitException(
        '$what过大（${_mb(bytes)} MB），上限 ${_mb(_testFileBytes)} MB；'
        '请删除多余的工作表或拆分成多个文件后再导入',
      );
    }
  }

  /// C-D-07：在 readAsBytes 之前按文件长度预检，避免为了报“文件过大”
  /// 先把整个文件读进内存。
  static void ensureFileSize(int bytes, {String what = '文件'}) {
    if (bytes <= 0) return;
    if (bytes > _testFileBytes) {
      throw ImportLimitException(
        '$what过大（${_mb(bytes)} MB），上限 ${_mb(_testFileBytes)} MB；'
        '请删除多余的工作表或拆分成多个文件后再导入',
      );
    }
  }

  /// 检查 zip 容器的条目数与解压后总字节。
  ///
  /// 只读中央目录里的声明值（[ArchiveFile.size]），不触发解压，因此
  /// 检查本身不会被 zip 炸弹撑爆内存。
  static void ensureZipPayload(List<int> bytes, {String what = '文件'}) {
    ensureFileBytes(bytes.length, what: what);
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } on Object {
      // 不是合法 zip：交给调用方原来的解析流程去报"格式不正确"。
      return;
    }
    if (archive.length > _testZipEntries) {
      throw ImportLimitException(
        '$what里的条目过多（${archive.length} 个），上限 $_testZipEntries 个',
      );
    }
    var total = 0;
    for (final file in archive) {
      total += file.size;
      if (total > _testZipUncompressedBytes) {
        throw ImportLimitException(
          '$what解压后超过 ${_mb(_testZipUncompressedBytes)} MB，'
          '可能是压缩炸弹或表格体积过大；请拆分成多个文件后再导入',
        );
      }
    }
  }

  /// 检查表格/文本行数。
  static void ensureRowCount(int rows, {String what = '表格'}) {
    if (rows > _testRows) {
      throw ImportLimitException(
        '$what行数过多（$rows 行），上限 $_testRows 行；'
        '请拆分成多个文件后再导入',
      );
    }
  }

  /// 检查表格列数（合并区扩展到多宽、单元格引用指向第几列）。
  static void ensureColumnCount(int columns, {String what = '表格'}) {
    if (columns <= 0) return;
    if (columns > _testColumns) {
      throw ImportLimitException(
        '$what列数过多（$columns 列），上限 $_testColumns 列；'
        '请删除多余的空白列后再导入',
      );
    }
  }

  /// 检查合并区一次要填充的格子总数。
  static void ensureMergeArea(int cells, {String what = '表格'}) {
    if (cells <= 0) return;
    if (cells > _testMergeCells) {
      throw ImportLimitException(
        '$what的合并单元格范围过大（需要填充 $cells 个格子），'
        '上限 $_testMergeCells 个；请取消整表合并后再导入',
      );
    }
  }

  static String _mb(int bytes) =>
      (bytes / (1024 * 1024)).toStringAsFixed(bytes % (1024 * 1024) == 0 ? 0 : 1);

  /// 检查数据包的记录 + 考勤总条数。
  static void ensurePackageRecords(int count, {String what = '数据包'}) {
    if (count > _testPackageRecords) {
      throw ImportLimitException(
        '$what里的记录过多（$count 条），上限 $_testPackageRecords 条；'
        '请按学期拆分后再导入',
      );
    }
  }
}
