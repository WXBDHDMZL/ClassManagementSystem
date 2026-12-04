/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.3
 * 创建日期 (Created): 2026-11-30
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'package:class_management_system/services/local_storage_paths.dart';
import 'package:flutter_test/flutter_test.dart';

/// 审计 P3-30：数据目录覆盖必须"双条件"才生效，避免父进程的环境变量
/// （例如资源管理器被测试脚本带上了 CMS_DATA_DIR）悄悄改变用户的数据落点。
void main() {
  group('数据目录覆盖：必须显式二次确认', () {
    test('只有 CMS_DATA_DIR 时不生效', () {
      expect(
        LocalStoragePaths.dataDirectoryOverrideFrom(<String, String>{
          'CMS_DATA_DIR': r'D:\tmp\somewhere',
        }),
        isNull,
      );
    });

    test('确认开关不是 1 时不生效', () {
      expect(
        LocalStoragePaths.dataDirectoryOverrideFrom(<String, String>{
          'CMS_DATA_DIR': r'D:\tmp\somewhere',
          'CMS_ALLOW_DATA_DIR_OVERRIDE': '0',
        }),
        isNull,
      );
      expect(
        LocalStoragePaths.dataDirectoryOverrideFrom(<String, String>{
          'CMS_DATA_DIR': r'D:\tmp\somewhere',
          'CMS_ALLOW_DATA_DIR_OVERRIDE': 'yes',
        }),
        isNull,
      );
    });

    test('两个条件都满足时返回覆盖目录', () {
      expect(
        LocalStoragePaths.dataDirectoryOverrideFrom(<String, String>{
          'CMS_DATA_DIR': r'  D:\tmp\somewhere  ',
          'CMS_ALLOW_DATA_DIR_OVERRIDE': ' 1 ',
        }),
        r'D:\tmp\somewhere',
      );
    });

    test('覆盖目录为空时即使确认了也不生效', () {
      expect(
        LocalStoragePaths.dataDirectoryOverrideFrom(<String, String>{
          'CMS_DATA_DIR': '   ',
          'CMS_ALLOW_DATA_DIR_OVERRIDE': '1',
        }),
        isNull,
      );
    });
  });
}
