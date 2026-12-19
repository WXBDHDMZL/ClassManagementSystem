# 数据模型与持久化

> 适用版本：V5.3.12（2026-12-19）。本文档由代码实测整理，字段以 `lib/models/` 为准；实现变更时同步更新本文件。

## 1. 总览

应用是单机桌面程序（Windows / Flutter）。所有业务数据都在内存中的 `AppData` 一棵树上，落盘到用户文档目录下的 `班级管理系统/` 文件夹，采用 LRX3 加密封装；没有数据库、没有网络存储、没有多用户账号体系。

```
文档/班级管理系统/
  class_management_data.enc          主数据（LRX3）
  class_management_data.enc.bak      上一次保存的副本（LRX3）
  class_management_data.enc.key      本机随机数据密钥（32 字节）
  class_management_auth_guard.json   密码失败计数与锁定截止（LRX3）
  备份/班级管理系统_备份_yyyyMMdd_HHmmss.enc   自动/手动备份（LRX3，保留最近 N 份）
  日志/班级管理系统_日志.txt          每条日志一行 LRX3 密文
```

另有明文启动诊断日志 `%LOCALAPPDATA%\班级管理系统\启动诊断.log`（不在数据目录内）。

- 数据根目录可由环境变量 `CMS_DATA_DIR` 覆盖，但必须同时设置 `CMS_ALLOW_DATA_DIR_OVERRIDE=1`，否则忽略（`lib/services/local_storage_paths.dart`）。
- 测试通过 `LocalStoragePaths.debugIgnoreEnvironmentOverride = true` 保证永远不碰真实数据（`test/flutter_test_config.dart`）。
- 真实数据只属于用户：AI 不得读取、写入、删除或解密用户文档目录下的 `.enc/.bak/日志`。

## 2. 实体与字段

### 2.1 AppData（`lib/models/app_data.dart`）

聚合根，不直接持久化；`toJson` 键：`recordsByDate`、`settings`、`students`、`reasons`、`attendanceByDate`。

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `recordsByDate` | `Map<String, List<StudentRecord>>` | 键为 `yyyy-MM-dd` 日期，值为当日行为记录 |
| `students` | `List<String>`（只读视图） | 学生姓名，顺序即名单顺序；经 `setStudents/addStudent/removeStudent/replaceStudentAt/moveStudent` 修改 |
| `reasons` | `ReasonLibrary` | 原因库（表扬/批评 × 时段） |
| `attendanceByDate` | `Map<String, List<AttendanceRecord>>` | 键为日期，值为当日考勤（仅异常状态落库） |
| `settings` | `AppSettings` | 全局设置 |
| `rejectedRecords` / `droppedRecordCount` | 只读 | 加载时被判为非法而丢弃的记录，供启动提示 |

解析容错（`fromJson`）：`recordsByDate` 非 Map 当空；桶键必须是合法 `yyyy-MM-dd`；坏记录进 `rejectedRecords` 而不是整份失败；记录内 `date` 为空/非法时用桶键回填（已有合法值保持）；`settings` 类型错回退默认；学生列表去空去重；原因库缺省 `ReasonLibrary.defaults()`；考勤按 `学生|periodKey` 去重（first-wins）。`defaultStudents()` 返回空列表——真实名单只来自用户导入。

### 2.2 StudentRecord（`lib/models/student_record.dart`）

| 字段 | 说明 |
| --- | --- |
| `id` | 记录唯一标识 |
| `studentName` | 学生姓名（按 runes 计长，不按 UTF-16 单元） |
| `operationType` | `表扬` / `批评` |
| `reasons` | 原因文本，多个用 `、` 连接 |
| `periodKey` / `periodName` | 时段键与名称快照 |
| `remark` | 备注 |
| `timestamp` | `HH:mm:ss` |
| `date` | `yyyy-MM-dd` 归属日 |
| `isAppended` / `isImported` / `isBatch` | 追加/导入/批量标记 |
| `recordedBy` / `createdByIdentityId` / `createdAtIso` | 记录人姓名、身份 id、创建时间 ISO 串 |

### 2.3 AttendanceRecord（`lib/models/attendance_record.dart`）

| 字段 | 说明 |
| --- | --- |
| `id` | 考勤唯一标识 |
| `studentName` | 学生姓名 |
| `status` | 考勤状态（如出勤/请假/缺勤，取决于 `attendanceStatuses` 配置） |
| `date` | `yyyy-MM-dd` |
| `periodKey` / `periodName` | 时段键（默认 `allDayPeriodKey` 全天）与名称快照 |
| `timestamp` | `HH:mm:ss` |
| `syncedRecordId` / `syncedFromRecord` | 由批评记录派生时指向源记录；`syncedFromRecord=true` 的考勤在删除源记录时只撤销派生考勤 |
| `recordedBy` | 记录人 |

`periodLabel` 优先用 `periodName` 快照，旧数据缺失时回退 `periodKey`。

### 2.4 AppSettings（`lib/models/app_settings.dart`，934 行）

关键字段：`periods`（自定义时段，可增删）、`weekStart`（每周起始日）、`attendanceEnabled`、`attendanceSyncMap`（批评→考勤同步映射）、`attendanceStatuses`、`attendanceAbsentStatuses`、`backupPath`、备份频率与保留份数、外观/窗口/悬浮球设置、安全设置（自动锁定、密码相关）、更新通道等。完整默认值以源码 `AppSettings.defaults()` 为准；本文不复制全部 934 行。

### 2.5 Identity（`lib/models/identity.dart`）

身份实体：`id`、`name`、`nickname`、`kind`（`IdentityKind`）、`isHeadTeacher`、`allowSelfEdit`、`allowAddRecord`、`allowAttendanceRegister`。用于记录归属与操作权限，不等同于登录账号。

### 2.6 ReasonLibrary（`lib/models/reason_library.dart`）

按「操作类型 → 时段 key」映射到原因列表；`_common` 表示公共原因，具体 `periodKey` 为该时段专属原因。支持增删改与默认库 `ReasonLibrary.defaults()`。

## 3. 持久化

### 3.1 LRX3 文件格式（`lib/services/storage_crypto.dart`）

- 魔数 `LRX3`（4 字节）+ 随机盐 16 字节 + 随机数 16 字节 + 密文 + HMAC-SHA256 标签 32 字节。
- 数据密钥 32 字节，来自本机随机生成的 `.key` 文件（程序不含内置密钥）；子密钥由 HMAC-SHA256 以 `lrx3`+盐派生。
- 每条文件独立随机盐/nonce；文件头没有密钥标识，**错钥与损坏都表现为 HMAC 不匹配**，因此错误提示需结合旁挂 `.key` 指纹判断（`keyMismatch`）。
- 只接受 LRX3；识别到 `LRX2` 魔数时明确拒绝，不当作损坏隔离、不迁移。
- 旧固定名备份 `班级管理系统_备份.enc`、旧目录布局只做存在性检测并拒绝/忽略，不静默删除。

### 3.2 保存与恢复（`lib/services/storage_service.dart`、`lib/services/atomic_file.dart`）

- 每次保存前把上一份主文件复制为 `.bak`；先写临时文件并 flush，再原子替换，避免掉电留下截断文件。
- 主文件损坏时自动从 `.bak` 恢复；主/备都解不开且旁挂密钥指纹证明「密钥不是写这份数据的那把」时，拒绝写入而不是用空库覆盖。
- 损坏文件改名为 `*.corrupt_<毫秒>` 隔离保留，不直接删除。
- `.tmp` 残留有清理策略（超过保留时长的才清）；旧版本遗留的 `.bak.next` 轮转后清理。
- 保存后回读校验；恢复写盘后 `loadData` 校验失败则阻断写入，不用旧内存覆盖刚恢复的文件。

### 3.3 备份（`lib/providers/app_data/export_backup.dart`）

- 默认目录 `文档/班级管理系统/备份`，可被 `settings.backupPath` 覆盖。
- 文件名 `班级管理系统_备份_yyyyMMdd_HHmmss.enc`；同一秒连续备份加后缀防覆盖。
- 每次备份生成一份新文件并只保留最近 `backupKeepCount` 份（3–50）；日志快照与数据备份同名同时间戳，失败不影响数据备份本身。
- 退出时备份走同一 `performBackup`；备份失败写操作日志，不谎报成功。

### 3.4 日志

- 运行日志 `日志/班级管理系统_日志.txt`：每条日志单独加密成一行 LRX3，行首带类别标记。
- 错误日志复用同一文件名（`error_log_service.dart`）；错误日志可经用户操作明文导出用于诊断。
- 启动诊断日志为明文，位于 `%LOCALAPPDATA%\班级管理系统\启动诊断.log`（`lib/utils/boot_trace.dart`），只记录启动阶段诊断信息，不进入数据目录、不包含学生数据。

### 3.5 密码与锁定（`lib/services/auth_service.dart`）

- 密码只存哈希（`p2:` 前缀格式），不存明文；另有恢复码哈希与出厂默认密码哈希。
- 锁定状态落盘到 `class_management_auth_guard.json`（LRX3），内容只有失败次数与锁定截止时间，无密码信息。
- 连续失败 5 次锁定 60 秒，之后按次数递增，最长 15 分钟；旧 LRX2 锁定文件原样改名保留并提示，不静默清空。

## 4. 数据交换

### 4.1 数据包 V2（`lib/services/transfer_service.dart`）

- `format = class_management_system.package`，`version = 2`。
- 必填字段：`format`、`version`、`exportedAt`、`students`、`periods`、`weekStart`、`attendanceEnabled`、`attendanceSyncMap`、`reasons`、`attendanceStatuses`、`attendanceAbsentStatuses`、`records`、`attendance`。
- 不含管理密码哈希；`version > 2` 或 `< 2`、缺字段、类型错误整包拒绝，不进入预览。

### 4.2 表格导入（`lib/services/import_service.dart`、`student_import_service.dart`）

- 记录表头按名称识别、列顺序任意；必需列「日期」「学生姓名」「操作项目」，可选「原因/原因列表」「时间段/时段」「备注」等。
- 名单导入接受表头别名（姓名/学生姓名/名字/学生），并识别学号等非姓名列与合计/统计行，避免把合计当学生导入。
- 缺「日期」列直接报错，不再按今天兜底；导入有行数/大小上限与逐项跳过原因统计（`ImportLimits`，调试上限只降不升）。

### 4.3 导出

- 数据导出为数据包 JSON；记录/统计可导出表格（CSV/XLSX 等，见 `table_io_actions.dart`、`package_io_actions.dart`）；文件名时间戳统一 `yyyyMMdd_HHmmss`。

## 5. 关联与约束

- 记录按日期分桶；学生姓名是记录与名单之间的弱关联（没有外键），删除学生不删除历史记录。
- 考勤可由批评记录派生（`syncedFromRecord=true` + `syncedRecordId`），删除源记录只撤销派生考勤，手工考勤不受影响。
- 考勤按 `学生|periodKey` 在一天内去重，重复导入 first-wins。
- 时段以完整列表保存（`setPeriods`，空列表恢复出厂时段）；历史记录保存当时的 `periodName` 快照，不随设置改写；`periodKey` 是稳定键。
- 时间戳 `HH:mm:ss` 为字符串，日期 `yyyy-MM-dd` 为字符串；所有日期归属计算走 `AppClock`，测试用 `TZ=XXX-9` 固定归属日。
- 统计按「归属日」计算，不按自然日 00:00 切分。

## 6. 相关文档

- `docs/TESTING.md`：测试分层与当前基线。
- `docs/DECISIONS.md`：持久化/安全相关决策（如 D-002 真实数据边界、D-005→D-135 分发模式、D-134 崩溃诊断）。
- `docs/V5_SCOPE.md`：V5.0.0 旧格式拒绝边界（历史文档）。
- `AI_RULES.md`：真实数据禁令、版本与文档同步规则。
