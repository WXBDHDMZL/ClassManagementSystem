/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

/// 导入时间列的统一解析（纯 Dart，便于单测）。
class ImportTime {
  ImportTime._();

  static const Map<String, int> _fullWidthDigits = {
    '０': 0, '１': 1, '２': 2, '３': 3, '４': 4,
    '５': 5, '６': 6, '７': 7, '８': 8, '９': 9,
  };

  static final RegExp _datePrefix = RegExp(r'^\d{4}[-/]\d{1,2}[-/]\d{1,2}[ T]');
  static final RegExp _numeric = RegExp(r'^\d+(?:\.\d+)?$');
  static final RegExp _clock = RegExp(
    r'^(?:(上午|下午|晚上|凌晨|早上|中午|AM|PM))?\s*(\d{1,2})\s*[:点时]\s*(\d{1,2})?\s*分?'
    r'(?:\s*[:分]\s*(\d{1,2})\s*秒?)?$',
  );

  /// 返回 `HH:mm:ss`；[text] 为空表示这一行没写时间（按 00:00:00）。
  ///
  /// 返回 null 表示"写了时间但看不懂"（如 25:99、8 点半），调用方据此判整行
  /// 无效，不再静默归零（审计 A-21）。
  ///
  /// 审计 P2-3：WPS 导出的时间列有四种写法——文本 `08:30`、日期时间
  /// `1899-12-31 08:30:00`、Excel 序列值 `0.354166…`、以及带中文前缀的
  /// `上午 8:30` / `下午2点5分`。旧实现只认前两种，后两种会让整行被判无效，
  /// 表现为"文件明明有时间列，导入却一条都不进"。
  static String? normalize(String text) {
    var value = _toHalfWidth(text.trim());
    if (value.isEmpty) return '00:00:00';
    value = value.replaceAll(RegExp(r'\s+'), ' ');
    value = value.replaceFirst(_datePrefix, '').trim();
    if (value.isEmpty) return '00:00:00';

    // Excel 序列值：整数部分是日期，小数部分是当天时刻。
    //
    // 审计 C-14：**只有含小数点**的数字才是序列值。旧实现把 `0830`、`8` 这类
    // 纯整数也按序列值取小数部分，于是全部得到 `00:00:00` —— 把"看得懂的时间"
    // 静默抹成零点（旧实现对 `0830`/`25` 是判无效的）。
    // 审计 K-IO-04：文本 "8.30" 是 8:30（老师常用写法），不是 Excel 序列值。
    // 只有 `0.354166…` 这类小数部分才是序列值；两位小数且小时 1~23 一律按 HH.mm。
    final dotClock = RegExp(r'^(\d{1,2})\.(\d{1,2})$').firstMatch(value);
    if (dotClock != null) {
      final hour = int.parse(dotClock.group(1)!);
      final minuteText = dotClock.group(2)!;
      // 小时为 0（`0.25`）是 Excel 序列值的写法，交给下面的分支；
      // 小时 1~23 且两位小数是老师手写的 HH.mm。
      if (hour > 0) {
        if (hour > 23 || minuteText.length != 2 || int.parse(minuteText) > 59) {
          return null;
        }
        return _render(hour, int.parse(minuteText), 0);
      }
    }

    if (_numeric.hasMatch(value)) {
      if (!value.contains('.')) return _parseClockDigits(value);
      final serial = double.tryParse(value);
      if (serial == null || serial.isNaN || serial.isInfinite) return null;
      var fraction = serial % 1;
      if (fraction < 0) fraction += 1;
      var seconds = (fraction * 86400).round();
      // 浮点误差可能把 23:59:59.99 进位成 86400。
      if (seconds >= 86400) seconds = 86399;
      return _render(seconds ~/ 3600, (seconds % 3600) ~/ 60, seconds % 60);
    }

    final match = _clock.firstMatch(value);
    if (match == null) return null;
    final marker = match.group(1)?.toUpperCase() ?? '';
    var hour = int.tryParse(match.group(2) ?? '');
    final minute = int.tryParse(match.group(3) ?? '0');
    final second = int.tryParse(match.group(4) ?? '0');
    if (hour == null || minute == null || second == null) return null;
    final isAfternoon = marker == '下午' ||
        marker == '晚上' ||
        marker == 'PM';
    final isEvening = marker == '晚上';
    final isMorning = marker == '上午' ||
        marker == '凌晨' ||
        marker == '早上' ||
        marker == 'AM';
    final isNoon = marker == '中午';
    if (isAfternoon && hour < 12) hour += 12;
    // 审计 K-IO-03："中午"以 12 点为基准——中午 12 点 = 12:00，中午 1 点 = 13:00。
    if (isNoon && hour < 11) hour += 12;
    // 审计 C-15：12 小时制里"12 点"不是一回事 ——
    //  - 下午/PM 12:00 = 正午，保持 12；
    //  - 晚上 12:00 = 当天 24:00 → 次日 00:00（旧实现落进"保持 12"，得到正午错值）；
    //  - 上午/凌晨/早上/AM 12:00 = 00:00（既有行为）。
    if ((isEvening || isMorning) && hour == 12) hour = 0;
    // 审计 C-15：无标记的 24:00 视为次日零点；24:30 之类仍判非法（走下面的范围校验）。
    if (marker.isEmpty && hour == 24 && minute == 0 && second == 0) hour = 0;
    if (hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }
    return _render(hour, minute, second);
  }

  /// 审计 C-14：纯数字时间列（Excel 常把 `08:30` 存成 `830`/`0830`/`083000`）。
  ///
  /// 按位数解读：1~2 位当小时、3~4 位当 `HHMM`、5~6 位当 `HHMMSS`，其余
  /// （超过 6 位）与越界值一律返回 null —— 宁可按"看不懂"判整行无效，也不
  /// 静默归零（旧实现把 `0830` 抹成了 `00:00:00`）。
  static String? _parseClockDigits(String digits) {
    switch (digits.length) {
      case 1:
      case 2:
        final hour = int.tryParse(digits);
        if (hour == null || hour > 23) return null;
        return _render(hour, 0, 0);
      case 3:
      case 4:
        // C-D-04：四位整数既可能是 0830，也可能是 2026 这样的年份。落在
        // 1900–2100 的四年份不应当成时刻（否则 “2026” 会静默变成 20:26）。
        if (digits.length == 4) {
          final asYear = int.tryParse(digits);
          if (asYear != null && asYear >= 1900 && asYear <= 2100) {
            return null;
          }
        }
        final padded = digits.padLeft(4, '0');
        final hour = int.tryParse(padded.substring(0, 2));
        final minute = int.tryParse(padded.substring(2));
        if (hour == null || minute == null) return null;
        if (hour > 23 || minute > 59) return null;
        return _render(hour, minute, 0);
      case 5:
      case 6:
        final padded = digits.padLeft(6, '0');
        final hour = int.tryParse(padded.substring(0, 2));
        final minute = int.tryParse(padded.substring(2, 4));
        final second = int.tryParse(padded.substring(4));
        if (hour == null || minute == null || second == null) return null;
        if (hour > 23 || minute > 59 || second > 59) return null;
        return _render(hour, minute, second);
      default:
        return null;
    }
  }

  static String _render(int hour, int minute, int second) =>
      '${_two(hour)}:${_two(minute)}:${_two(second)}';

  static String _two(int value) => value.toString().padLeft(2, '0');

  static String _toHalfWidth(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final char = String.fromCharCode(rune);
      if (_fullWidthDigits.containsKey(char)) {
        buffer.write(_fullWidthDigits[char]);
      } else if (char == '：') {
        buffer.write(':');
      } else if (char == '．') {
        buffer.write('.');
      } else if (rune == 0x3000) {
        buffer.write(' ');
      } else {
        buffer.write(char);
      }
    }
    return buffer.toString();
  }
}
