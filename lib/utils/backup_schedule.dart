/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.12
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

/// 自动备份的到期判断。
///
/// 审计 P2-6：系统时间被回拨时「距上次备份的天数」为负，旧写法
/// `days < intervalDays` 会一直返回"未到期"，自动备份从此永久停摆。
/// 这里把负数按"已到期"处理——宁可能多备一份，也不能再也不想备份。
bool autoBackupDueByDays(int days, int intervalDays) {
  if (intervalDays <= 0) return false;
  if (days < 0) return true;
  return days >= intervalDays;
}
