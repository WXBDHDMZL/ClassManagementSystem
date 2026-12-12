/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-10-24
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

part of '../settings_pages.dart';

/// 审计 L-07：启动/崩溃诊断文件与 `BootTrace` 同目录
/// （`%LOCALAPPDATA%\班级管理系统\`，见 `lib/utils/boot_trace.dart` 的
/// `BootTrace.folderName` / `BootTrace.fileName`）。
const String _diagnosticsFolderName = '班级管理系统';

/// 审计 L-07：单个诊断文件最多读这么多字节，避免一次把几 MB 文本拉进内存。
const int _diagnosticsMaxBytes = 64 * 1024;

/// 日志与维护页：数据文件位置、打开数据文件夹、日志查看/导出/清理。
class MaintenanceSettingsPage extends StatelessWidget {
  const MaintenanceSettingsPage({super.key});

  Future<void> _openFolder(BuildContext context, Directory directory) async {
    try {
      if (!await directory.exists()) await directory.create(recursive: true);
      await Process.run('explorer', [directory.path]);
    } on Object catch (e) {
      if (context.mounted) {
        showTopSnackBar(context, '打开文件夹失败：$e', isError: true);
      }
    }
  }

  Future<void> _cleanupLogs(
    BuildContext context,
    AppDataProvider provider,
  ) async {
    final verified = await _verifyForAction(
      context,
      provider,
      PasswordAction.logCleanup,
      '清理日志会删除历史日志，请先进入班主任管理。',
    );
    if (!verified || !context.mounted) return;
    final confirmed = await confirmDestructive(
      context,
      title: '清理旧日志',
      message: '将删除 6 个月前的操作日志与错误日志条目，'
          '最近 6 个月的日志保留。此操作不可撤销，确定继续吗？',
      confirmLabel: '确定清理',
    );
    if (confirmed != true || !context.mounted) return;
    final cutoff = DateMath.minusDays(AppClock.now(), 183);
    final file = LogFileService.fileIn(
      await LocalStoragePaths.logDirectory(),
    );
    final int removed;
    try {
      removed = await LogFileService.pruneBefore(file, cutoff);
    } on Object catch (e) {
      // 审计 A-23：清理旧日志此前没有兜底，IO 异常直接从 onPressed 逃逸，
      // 用户只看到按钮没反应。这里给出可见失败反馈。
      if (!context.mounted) return;
      showTopSnackBar(context, '清理旧日志失败：$e', isError: true);
      return;
    }
    if (!context.mounted) return;
    showTopSnackBar(context, '已清理 $removed 条旧日志');
  }

  /// 审计 L-07：崩溃后磁盘上的日志全是密文，用户拿不到可读线索。
  /// 这里把"机器上读得到"的上下文拼成一段明文：任何一项失败都只写进文本，
  /// 绝不让整个导出抛异常。
  Future<String> _collectDiagnostics() async {
    final buffer = StringBuffer()
      ..writeln('班级管理系统 诊断信息')
      ..writeln('生成时间：${AppClock.now().toIso8601String()}')
      ..writeln();

    Future<void> section(String title, Future<String> Function() body) async {
      buffer.writeln('===== $title =====');
      try {
        buffer.writeln(await body());
      } on Object catch (e) {
        // 单项收集失败只记录原因，其余诊断项照常输出。
        buffer.writeln('（该项收集失败：$e）');
      }
      buffer.writeln();
    }

    await section(
      '版本',
      () async => '${AppVersion.version}（pubspec ${AppVersion.pubspecVersion}）',
    );
    await section(
      '系统',
      () async =>
          '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    );
    await section('数据目录', () async => (await LocalStoragePaths.root()).path);
    await section('错误日志（最近 200 行明文）', () async {
      final text = (await exportErrorLogText(limit: 200)).trim();
      return text.isEmpty ? '（暂无错误日志）' : text;
    });
    await section('启动诊断.log', () => _readDiagnosticsFile('启动诊断.log'));
    await section('崩溃诊断.log', () => _readDiagnosticsFile('崩溃诊断.log'));
    return buffer.toString();
  }

  /// 读 `%LOCALAPPDATA%\班级管理系统\<name>`：不存在/读不到都返回一句说明，
  /// 存在则截断到最后 64KB 再按 UTF-8 宽松解码（半个字符不炸）。
  Future<String> _readDiagnosticsFile(String name) async {
    final base = Platform.environment['LOCALAPPDATA'];
    if (base == null || base.isEmpty) return '（未设置 LOCALAPPDATA）';
    final file = File(
      '$base${Platform.pathSeparator}$_diagnosticsFolderName'
      '${Platform.pathSeparator}$name',
    );
    if (!await file.exists()) return '（不存在）';
    final bytes = await file.readAsBytes();
    final kept = bytes.length > _diagnosticsMaxBytes
        ? bytes.sublist(bytes.length - _diagnosticsMaxBytes)
        : bytes;
    return utf8.decode(kept, allowMalformed: true).trim();
  }

  /// 审计 L-07：诊断信息落盘为 `诊断信息_yyyyMMdd_HHmmss.txt`。
  /// 复用现有 [_saveExportFile]（有导出目录就原子写，否则弹"另存为"）。
  Future<void> _exportDiagnostics(
    BuildContext context,
    AppDataProvider provider,
  ) async {
    // F-D-04：诊断文本含路径、用户名与最近错误日志，属于敏感导出，必须与
    // “导出操作日志”同一动作级门禁。
    final verified = await ensurePasswordForAction(
      context,
      provider,
      PasswordAction.logExport,
      message: '导出诊断信息会生成含路径与错误日志的明文文件，请先进入班主任管理。',
    );
    if (!verified || !context.mounted) return;
    final String text;
    try {
      text = await _collectDiagnostics();
    } on Object catch (e) {
      if (context.mounted) {
        showTopSnackBar(context, '收集诊断信息失败：$e', isError: true);
      }
      return;
    }
    String? path;
    try {
      path = await _saveExportFile(
        provider,
        fileName: '诊断信息_${StatisticsService.fileStamp(AppClock.now())}.txt',
        bytes: utf8.encode(text),
      );
    } on Object catch (e) {
      if (context.mounted) {
        showTopSnackBar(context, '导出诊断信息失败：$e', isError: true);
      }
      return;
    }
    if (!context.mounted) return;
    showTopSnackBar(
      context,
      path == null ? '已取消导出诊断信息' : '诊断信息已导出：$path',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = mutedTextColor(theme, 0.65);
    final provider = Provider.of<AppDataProvider>(context);
    final totalRecords = provider.totalRecordCount;
    final totalAttendance =
        AttendanceFeature.enabled ? provider.totalAttendanceCount : 0;
    final coveredDays = provider.appData.recordsByDate.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionTitle('数据文件'),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 44,
              child: Text(
                '位置',
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
            Expanded(
              child: _DataPathText(
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '共 $totalRecords 条记录，覆盖 $coveredDays 天'
          '${AttendanceFeature.enabled ? '；另有 $totalAttendance 条考勤异常记录' : ''}',
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SettingsActionButton(
              label: '打开数据文件夹',
              onPressed: () async {
                final root = await LocalStoragePaths.root();
                if (context.mounted) await _openFolder(context, root);
              },
            ),
            SettingsActionButton(
              label: '打开日志文件夹',
              onPressed: () async {
                final logs = await LocalStoragePaths.logDirectory();
                if (context.mounted) await _openFolder(context, logs);
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        const SettingsHint(
          '数据、备份、日志都集中在「文档\\班级管理系统」。'
          '整机迁移请使用「手动备份」并同时保留 .enc 与 .pkey 文件；'
          '自动备份只能在本机当前 Windows 用户下恢复。',
        ),
        const SizedBox(height: 22),
        const SettingsSectionTitle('运行日志'),
        Row(
          children: [
            Expanded(
              child: SettingsActionButton(
                label: '查看操作日志',
                onPressed: () => OperationLogDialog.show(context),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SettingsActionButton(
                label: '导出操作日志',
                onPressed: () => _exportOperationLog(context, provider),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: SettingsActionButton(
                label: '导出错误日志',
                onPressed: () => _exportErrorLog(context),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: () => _cleanupLogs(context, provider),
                child: Text(
                  '清理 6 个月前日志',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const SettingsHint(
          '日志在磁盘上均为加密文件；查看/导出时解密为明文，导出内容可能含学生姓名，请妥善保管。',
        ),
        // 审计 L-07：日志全是密文，崩溃后需要一个"一键把可读线索带出来"的出口。
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SettingsActionButton(
              label: '导出诊断信息',
              onPressed: () => _exportDiagnostics(context, provider),
            ),
          ],
        ),
      ],
    );
  }
}
