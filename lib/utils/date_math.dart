/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.10
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

/// 日历运算工具（只做日期，不碰时刻）。
///
/// 为什么不用 `DateTime.subtract(Duration(days: n))`：夏令时切换那天只有
/// 23 或 25 小时，按 24 小时减法会让"往前 6 天"落到 23:00 或 01:00，
/// 再取日期就可能差一天。审计 P3-11 把这类调用统一到本文件。
class DateMath {
  DateMath._();

  /// 纯日期（把时分秒毫秒归零，保留本地时区）。
  static DateTime dayOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  /// 按日历加减天数：逐日构造，跨夏令时也不会偏一天。
  static DateTime addDays(DateTime value, int days) =>
      DateTime(value.year, value.month, value.day + days);

  /// 往前 [days] 天（含当天算 1 天时传 days - 1）。
  static DateTime minusDays(DateTime value, int days) =>
      addDays(dayOnly(value), -days);
}
