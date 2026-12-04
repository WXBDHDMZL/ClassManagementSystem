/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 创建日期 (Created): 2026-11-30
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

// 2026-11-30 复查（C-17 / C-19 / L-07）的回归用例。
//
// 文件名按任务书固定为 `audit_2026_11_30_ui_test.dart`（AI_RULES TEST-03 建议
// 行为化命名，两者冲突时以任务书为准）；用例名本身按"行为"写，不带编号。
// 只使用临时目录与测试替身，绝不触碰真实用户数据。

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/app_theme.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/widgets/period_import_dialog.dart';
import 'package:class_management_system/widgets/reason_import_dialog.dart';
import 'package:class_management_system/widgets/settings_pages.dart';
import 'package:class_management_system/widgets/statistics_dialog.dart';
import 'package:class_management_system/widgets/student_picker_dialog.dart';

import 'test_helpers.dart';

/// 对话框类主体（统计看板、导入对话框）按真实对话框的高度布局，不能套滚动视图。
Widget _wrapDialog(AppDataProvider provider, Widget child) =>
    ChangeNotifierProvider.value(
      value: provider,
      child: testApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SafeArea(child: child)),
      ),
    );

/// 设置子页在真实面板里由滚动容器承载（与 settings_pages_smoke_test 同口径）。
Widget _wrapPage(AppDataProvider provider, Widget child) =>
    ChangeNotifierProvider.value(
      value: provider,
      child: testApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );

/// 挂住 `pickFiles` 的测试替身：计数 + 闸门，用来观察"连点是否真的只开一次
/// 系统文件选择器"。`pickFiles` 在闸门放行前不返回，模拟对话框正在开着。
class _BlockingFilePicker extends FilePickerPlatform {
  int calls = 0;
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls++;
    await _gate.future;
    return const <PlatformFile>[];
  }
}

/// 目录里第一个非空的 `诊断信息_*.txt`（落盘是真实 IO，需要轮询）。
File? _locateDiagnosticsFile(Directory dir) {
  for (final entity in dir.listSync()) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.last;
    if (!name.startsWith('诊断信息_') || !name.endsWith('.txt')) continue;
    if (entity.existsSync() && entity.lengthSync() > 0) return entity;
  }
  return null;
}

void main() {
  testWidgets('统计明细：只在被禁用类型上有记录的学生仍能出现在下拉里', (tester) async {
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final provider = providerWithStudents(const ['学生1', '学生2']);
    addTearDown(() => flushWrites(provider));
    // 统计区间按归属日（凌晨与自然日不同），测试记录必须落在同一归属日，
    // 否则凌晨运行时会因区间不含今天而出现“四个 tab 都不渲染”的假失败。
    final today = provider.todayAttributionDate;
    // 启用类型上留一条记录：否则 StatisticsResult 为空，四个 tab 都不渲染。
    provider.addRecord('学生1', '表扬', const ['助人为乐'], 'class', '', date: today);
    // 只在"批评"上有记录、且不在花名册：关闭批评后它属于"被统计口径过滤"，
    // 但仍是本区间内有记录的学生，必须能从下拉里选到（审计 C-17）。
    provider.addRecord('转出学生', '批评', const ['课堂说话'], 'class', '', date: today);
    provider.setRecordTypesEnabled(praise: true, criticism: false);

    await tester.pumpWidget(_wrapDialog(provider, const StatisticsDialog()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('明细'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择学生'));
    await tester.pumpAndSettle();

    // 回归点：候选集取 result.records（区间内全部记录）而不是 effectiveRecords。
    expect(find.text('转出学生'), findsOneWidget);

    await tester.tap(
      find
          .descendant(
            of: find.byType(StudentPickerDialog),
            matching: find.text('转出学生'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();

    // 能选到，但明细表仍按原有口径（effectiveRecords）——该学生不会被列出。
    // 审计 D-P3-6：此时必须说明"记录存在但属于已停用类型"，而不是笼统的
    // "暂无记录"（否则用户会以为数据丢了）。
    expect(find.textContaining('都属于已停用的记录类型'), findsOneWidget);
    expect(find.textContaining('该范围内暂无记录'), findsNothing);
    expect(find.textContaining('课堂说话'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原因库导入：连点两次只触发一次文件选择', (tester) async {
    final provider = providerWithStudents(const ['学生1']);
    addTearDown(() => flushWrites(provider));
    final fake = _BlockingFilePicker();
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = fake;
    addTearDown(() {
      FilePickerPlatform.instance = previous;
      fake.release();
    });

    await tester.pumpWidget(_wrapDialog(provider, const ReasonImportDialog()));
    await tester.pump();
    // 默认是"粘贴文本"模式，先切到"选择文件"（此时页面上该文案只此一处）。
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();

    final pickButton = find.widgetWithIcon(ElevatedButton, Icons.folder_open);
    expect(pickButton, findsOneWidget);
    await tester.tap(pickButton);
    await tester.pump();
    // 进入选择前就抢占标志：按钮立刻禁用（审计 C-19）。
    expect(tester.widget<ElevatedButton>(pickButton).onPressed, isNull);
    await tester.tap(pickButton, warnIfMissed: false);
    await tester.pump();
    expect(fake.calls, 1, reason: '第二次点击不得再打开一次系统文件选择器');

    fake.release();
    await tester.pumpAndSettle();
    expect(fake.calls, 1);
    // 选择结束（这里返回空列表）后标志复位，按钮恢复可用。
    expect(find.widgetWithText(ElevatedButton, '选择文件'), findsOneWidget);
  });

  testWidgets('时段导入：连点两次只触发一次文件选择', (tester) async {
    final provider = providerWithStudents(const ['学生1']);
    addTearDown(() => flushWrites(provider));
    final fake = _BlockingFilePicker();
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = fake;
    addTearDown(() {
      FilePickerPlatform.instance = previous;
      fake.release();
    });

    await tester.pumpWidget(_wrapDialog(provider, const PeriodImportDialog()));
    await tester.pump();
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();

    final pickButton = find.widgetWithIcon(ElevatedButton, Icons.folder_open);
    expect(pickButton, findsOneWidget);
    await tester.tap(pickButton);
    await tester.pump();
    expect(tester.widget<ElevatedButton>(pickButton).onPressed, isNull);
    await tester.tap(pickButton, warnIfMissed: false);
    await tester.pump();
    expect(fake.calls, 1, reason: '第二次点击不得再打开一次系统文件选择器');

    fake.release();
    await tester.pumpAndSettle();
    expect(fake.calls, 1);
    expect(find.widgetWithText(ElevatedButton, '选择文件'), findsOneWidget);
  });

  testWidgets('日志与维护页：导出诊断信息产出含版本与数据目录的 txt', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final tempDir = Directory.systemTemp.createTempSync('cms_diagnostics');
    final provider = providerWithStudents(const ['学生1']);
    provider.setExportPath(tempDir.path);
    addTearDown(() async {
      await flushWrites(provider);
      await deleteDirectoryWithRetry(tempDir);
    });

    await tester.pumpWidget(
      _wrapPage(provider, const MaintenanceSettingsPage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final button = find.text('导出诊断信息');
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();

    // 落盘是真实文件 IO：交替推进真实事件循环与假时钟，直到文件出现。
    File? produced;
    final ok = await pumpUntilRealAsync(tester, () {
      produced = _locateDiagnosticsFile(tempDir);
      return produced != null;
    });
    expect(ok, isTrue, reason: '点击"导出诊断信息"应产出一个 txt');

    final name = produced!.uri.pathSegments.last;
    expect(
      RegExp(r'^诊断信息_\d{8}_\d{6}\.txt$').hasMatch(name),
      isTrue,
      reason: '诊断信息文件名应为 诊断信息_yyyyMMdd_HHmmss.txt：$name',
    );
    final text = produced!.readAsStringSync();
    expect(text, contains('版本'));
    expect(text, contains('数据目录'));
    expect(tester.takeException(), isNull);
  });
}