// 日常使用全流程回归（第 2 部分：批量导出 + 产物内容逐项校验）。
// 模拟老师一天结束后"一口气把该导的都导出来"：今日/单日/合并/全部记录、统计报表、
// 排名、个人汇总单、考勤表、名单、原因库、时间段、完整数据包。
// 每个产物都打开核对表头与关键单元格，并把导出的名单/原因库再解析回去验证闭环。
// 全程写在临时目录，绝不触碰用户真实数据文件。

import 'dart:io';

import 'package:excel/excel.dart' as excel;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/app_theme.dart';
import 'package:class_management_system/constants/time_periods.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/security_service.dart';
import 'package:class_management_system/services/statistics_service.dart';
import 'package:class_management_system/utils/today_boundary.dart';
import 'package:class_management_system/services/transfer_service.dart';
import 'package:class_management_system/widgets/attendance_dialog.dart';
import 'package:class_management_system/widgets/history_dialog.dart';
import 'package:class_management_system/widgets/record_list.dart';
import 'package:class_management_system/widgets/settings_pages.dart';
import 'package:class_management_system/widgets/statistics_dialog.dart';
import 'package:class_management_system/widgets/student_picker_dialog.dart';

import 'test_helpers.dart';
import 'package:class_management_system/utils/app_clock.dart';

late Directory tempDir;
late AppDataProvider provider;

String get today => StatisticsService.todayString(AppClock.now());

/// D-112："今日记录"（面板 / 今日导出）按**当前归属日**取——凌晨写的记录算前一天，
/// 与生产同口径；统计报表的区间端点仍按自然日（走 [today]）。
String get todayRecords => attributionDateString(AppClock.now());

/// 考勤对话框默认日期 = 归属日（X-12：跨零点时段的凌晨部分归属前一天）。
/// "考勤表"由对话框导出，用的是对话框默认日期，用例必须与生产同口径。
String get attendanceDate {
  final now = AppClock.now();
  return StatisticsService.dateString(
    attributionDay(now, matchPeriodByMinutes(now.hour * 60 + now.minute)),
  );
}

/// 统计看板当前区间（默认"本周"）。
// 统计区间端点与 StatisticsDialog 一样按“归属日”计算（D-P1-1）；凌晨
// 运行时它与自然日不同，测试文件名必须跟产品同口径，否则只有白天才绿。
String get rangeStart => StatisticsService.startOfWeek(
  StatisticsService.parseDate(todayRecords) ?? AppClock.now(),
  weekStartDay: provider.appData.settings.weekStart,
);

Widget _wrap(Widget child) => ChangeNotifierProvider.value(
  value: provider,
  child: testApp(
    theme: AppTheme.light(),
    home: Scaffold(body: SafeArea(child: child)),
  ),
);

/// 与 _wrap 相同，但补上真实设置面板里存在的**滚动容器**：
/// 数据页内容高于固定视口，
/// 真实界面靠设置面板的 SingleChildScrollView 承载；长内容用例用这个包裹，
/// 避免把"内容变长"误判成布局溢出。
Widget _wrapScrollable(Widget child) => ChangeNotifierProvider.value(
  value: provider,
  child: testApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: SafeArea(child: SingleChildScrollView(child: child)),
    ),
  ),
);

/// 通过 showDialog 打开对话框（对话框是独立路由，pop 不会带走根路由）。
Future<void> _pumpDialog(WidgetTester tester, Widget dialog) async {
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: provider,
      child: testApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () =>
                  showDialog<void>(context: context, builder: (_) => dialog),
              child: const Text('打开对话框'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开对话框'));
  await tester.pumpAndSettle();
}

/// 等某个导出文件真正落盘（dart:io 写入是真实异步，pumpAndSettle 等不到）。
/// Windows 上杀软/索引器可能短暂占用刚写出的文件，因此不仅看存在与长度，
/// 还尝试以读方式打开一次，确认句柄已真正释放。
Future<void> _waitFor(WidgetTester tester, String name) async {
  final file = File('${tempDir.path}/$name');
  for (var i = 0; i < 400; i++) {
    if (file.existsSync() && file.lengthSync() > 0) {
      try {
        final handle = file.openSync(mode: FileMode.read);
        handle.closeSync();
        return;
      } on FileSystemException {
        // 刚改名完成但句柄尚未释放/被外部占用，继续等。
      }
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  fail('未生成导出文件：$name');
}

/// 等 tempDir 里出现一个**新的**数据包文件（真实文件 IO 需要真实时间推进），
/// 返回它的文件名。审计 C-07：光"出现了.json"不算数，交回来的名字必须
/// 匹配调用方给的命名正则，否则直接 fail 并列出目录里已有什么。
Future<String> _waitForPackageFile(
  WidgetTester tester, {
  required Set<String> exclude,
  required RegExp pattern,
}) async {
  var seen = const <String>[];
  for (var i = 0; i < 100; i++) {
    seen = tempDir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where(
          (name) =>
              name.startsWith('班级管理系统_数据包_') &&
              name.endsWith('.json') &&
              !exclude.contains(name),
        )
        .toList()
      ..sort();
    if (seen.isNotEmpty && pattern.hasMatch(seen.last)) return seen.last;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  fail('未生成符合命名规则的数据包文件（目录中已有：$seen）');
}

/// 跑掉顶部提示的 2 秒定时器。
Future<void> _drainSnackBars(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

excel.Excel _readXlsx(String name) =>
    excel.Excel.decodeBytes(File('${tempDir.path}/$name').readAsBytesSync());

/// 某行文本（去掉尾部空列）。
List<String> _row(excel.Sheet sheet, int index) {
  if (index >= sheet.rows.length) return const [];
  final cells = sheet.rows[index]
      .map((cell) => cell?.value?.toString() ?? '')
      .toList();
  while (cells.isNotEmpty && cells.last.isEmpty) {
    cells.removeLast();
  }
  return cells;
}

/// 表头所在行的下标（导出表常在表头上方再放两行说明）。
int _headerRow(excel.Sheet sheet, String firstTitle) {
  for (var i = 0; i < sheet.rows.length; i++) {
    if (_row(sheet, i).isNotEmpty && _row(sheet, i).first == firstTitle) {
      return i;
    }
  }
  fail('未找到以「$firstTitle」开头的表头行');
}

void main() {
  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cms_daily_export');
    provider = providerWithStudents(syntheticStudents(5));
    provider.setExportPath(tempDir.path);
    provider.setAttendanceEnabled(true);

    // —— 造一天的日常数据 ——
    final students = provider.appData.students;
    // 今天：2 条记录（表扬 + 批评）
    provider.addRecord(students[0], '表扬', const ['助人为乐'], 'class', '');
    provider.addRecord(students[1], '批评', const ['讲话'], 'noon_rest', '午休说话');
    // 两天前：2 条记录
    final past = StatisticsService.dateString(
      AppClock.now().subtract(const Duration(days: 2)),
    );
    provider.addRecord(
      students[0],
      '批评',
      const ['迟到'],
      'morning_reading',
      '',
      date: past,
    );
    provider.addRecord(
      students[2],
      '表扬',
      const ['认真读书'],
      'morning_reading',
      '',
      date: past,
    );
    // 考勤：1 条迟到（同时同步生成一条批评记录）
    // 考勤也按归属日登记：凌晨（00:00–06:20）运行时它与"今日记录"是同一天，
    // 这样同步生成的批评记录才会落进同一个今日导出。
    provider.setAttendance(students[3], '迟到', date: todayRecords);
  });

  tearDown(() async {
    // N-1：导出文件的写入句柄可能还没完全释放（dart:io 真实异步写盘），
    // 先把写盘链等干净，再带重试删临时目录；清理失败不再判定为用例失败。
    await flushWrites(provider);
    await deleteDirectoryWithRetry(tempDir);
  });

  testWidgets('① 记录类导出：今日 / 单日 / 合并，表头与内容逐项正确', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // —— 今日记录（右侧面板的"导出今日记录"）——
    await tester.pumpWidget(
      _wrap(RecordList(records: provider.getTodayRecords())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出今日记录'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '今日记录_$todayRecords.xlsx');

    final todaySheet = _readXlsx('今日记录_$todayRecords.xlsx').tables.values.first;
    final header = _headerRow(todaySheet, '日期');
    expect(_row(todaySheet, header), [
      '日期',
      '学生姓名',
      '操作项目',
      '原因',
      '时间段',
      '时间',
      '备注',
    ]);
    // 3 条记录（表扬 + 批评 + 考勤同步生成的批评）
    final dataRows = [
      for (var i = header + 1; i < todaySheet.rows.length; i++)
        if (_row(todaySheet, i).length >= 2 &&
            _row(todaySheet, i).first.length == 10)
          _row(todaySheet, i),
    ];
    expect(dataRows, hasLength(3));
    expect(
      dataRows.map((row) => row[1]),
      contains(provider.appData.students[3]),
    );
    // 表尾附当天考勤异常
    final texts = [
      for (final row in todaySheet.rows)
        row.map((cell) => cell?.value?.toString() ?? '').join(),
    ];
    expect(texts.any((text) => text.contains('考勤异常')), isTrue);
    await _drainSnackBars(tester);

    // 修改5：关闭考勤功能后，记录导出不再附带考勤异常名单。
    provider.setAttendanceEnabled(false);
    await tester.pumpWidget(
      _wrap(RecordList(records: provider.getTodayRecords())),
    );
    await tester.pumpAndSettle();
    File('${tempDir.path}/今日记录_$todayRecords.xlsx').deleteSync();
    await tester.tap(find.text('导出今日记录'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '今日记录_$todayRecords.xlsx');
    final noAttendanceSheet = _readXlsx('今日记录_$todayRecords.xlsx').tables.values.first;
    final noAttendanceTexts = [
      for (var i = 0; i < noAttendanceSheet.rows.length; i++)
        _row(noAttendanceSheet, i).join(),
    ];
    expect(
      noAttendanceTexts.any((text) => text.contains('考勤异常')),
      isFalse,
      reason: '修改5：未开启考勤功能时，记录导出不应包含考勤异常名单',
    );
    await _drainSnackBars(tester);

    // —— 历史记录：单日导出 + 合并导出 ——
    await _pumpDialog(tester, const HistoryDialog());
    final past = StatisticsService.dateString(
      AppClock.now().subtract(const Duration(days: 2)),
    );
    await tester.tap(find.text(past));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出记录'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '$past.xlsx');

    final singleSheet = _readXlsx('$past.xlsx').tables.values.first;
    final singleHeader = _headerRow(singleSheet, '日期');
    expect(_row(singleSheet, singleHeader).first, '日期');
    final singleRows = [
      for (var i = singleHeader + 1; i < singleSheet.rows.length; i++)
        if (_row(singleSheet, i).length >= 2 &&
            _row(singleSheet, i).first == past)
          _row(singleSheet, i),
    ];
    expect(singleRows, hasLength(2), reason: '两天前的 2 条记录都应导出');
    await _drainSnackBars(tester);
  });

  testWidgets('② 今日记录导出不要求管理密码', (tester) async {
    // 用户反馈：导出今日记录属于高频基础功能，不应再要求进入班主任管理。
    provider.setPasswordEnabled(true);
    await provider.setPasswordHash(
      SecurityService.hashPassword('pass1234'),
    );

    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _wrap(RecordList(records: provider.getTodayRecords())),
    );
    await tester.pumpAndSettle();
    expect(find.text('管理密码'), findsNothing);

    await tester.tap(find.text('导出今日记录'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '今日记录_$todayRecords.xlsx');

    expect(find.text('管理密码'), findsNothing);
    await _drainSnackBars(tester);
  });

  testWidgets('③ 统计类导出：报表（多工作表）/ 排名 / 个人汇总单', (tester) async {
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrap(const StatisticsDialog()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 报表
    await tester.ensureVisible(find.text('导出报表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出报表'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '统计报表_${rangeStart}_至_$todayRecords.xlsx');

    final report = _readXlsx('统计报表_${rangeStart}_至_$todayRecords.xlsx');
    expect(
      report.tables.keys.toList(),
      containsAll(<String>['表扬汇总', '批评汇总', '明细', '每日统计', '对比与关注']),
    );
    expect(_row(report.tables['表扬汇总']!, 2), ['学生姓名', '表扬次数']);
    expect(_row(report.tables['批评汇总']!, 2), ['学生姓名', '批评次数']);
    expect(_row(report.tables['明细']!, 0), [
      '日期',
      '学生姓名',
      '操作项目',
      '原因',
      '时间段',
      '时间',
      '备注',
    ]);
    expect(_row(report.tables['每日统计']!, 0), ['日期', '表扬次数', '批评次数']);
    expect(_row(report.tables['对比与关注']!, 0), ['项目', '内容']);
    await _drainSnackBars(tester);

    // 排名
    await tester.tap(find.text('导出排名'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '排名_${rangeStart}_至_$todayRecords.xlsx');
    final ranking = _readXlsx('排名_${rangeStart}_至_$todayRecords.xlsx');
    expect(ranking.tables.keys.toList(), containsAll(<String>['表扬排名', '批评排名']));
    expect(_row(ranking.tables['表扬排名']!, 1), ['排名', '学生姓名', '表扬次数']);
    expect(_row(ranking.tables['批评排名']!, 1), ['排名', '学生姓名', '批评次数']);
    await _drainSnackBars(tester);

    // 个人汇总单（需先选学生）
    await tester.tap(find.text('明细'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择学生'));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(StudentPickerDialog),
            matching: find.text(provider.appData.students[0]),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('个人汇总单'));
    await tester.pumpAndSettle();
    final personalName =
        '个人记录_${provider.appData.students[0]}_${rangeStart}_至_$todayRecords.xlsx';
    await _waitFor(tester, personalName);

    final personal = _readXlsx(personalName).tables.values.first;
    expect(_row(personal, _headerRow(personal, '日期')), [
      '日期',
      '时间段',
      '时间',
      '操作项目',
      '原因',
      '备注',
    ]);
    final texts = [
      for (final row in personal.rows)
        row.map((cell) => cell?.value?.toString() ?? '').join(),
    ];
    expect(texts.any((text) => text.contains('合计')), isTrue);
    await _drainSnackBars(tester);
  });

  testWidgets('④ 分类导入收敛与数据包：记录 / 数据包 / 考勤表', (tester) async {
    tester.view.physicalSize = const Size(1600, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 对话框默认日期 = 归属日（X-12）。凌晨窗口内它与自然日不同，此时补一条
    // 落在归属日上的考勤，保证"考勤记录/数据包/考勤表"的各处口径一致
    //（正式使用中老师也是在对话框当前日期上登记）；白天两者相同，不会重复登记。
    if (attendanceDate != today) {
      provider.setAttendance(
        provider.appData.students[3],
        '迟到',
        date: attendanceDate,
      );
    }

    // 数据页内容高于固定视口：用带滚动容器的包裹（与真实设置面板一致）。
    await tester.pumpWidget(_wrapScrollable(const DataSettingsPage()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 分类入口已收敛：记录可导出/导入，名单只保留导入，其余走数据包。
    expect(find.text('原因库'), findsNothing);
    expect(find.text('时间段设置'), findsNothing);
    expect(find.text('考勤记录'), findsNothing);
    Finder categoryButton(String title, String label) => find.descendant(
      of: find.ancestor(of: find.text(title), matching: find.byType(Row)).first,
      matching: find.text(label),
    );
    expect(categoryButton('学生名单', '导出'), findsNothing);
    expect(categoryButton('学生名单', '导入'), findsOneWidget);

    // 导出数据包
    await tester.ensureVisible(find.text('导出数据包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出数据包'));
    await tester.pumpAndSettle();
    // V2.40.0：数据包导出前增加明文/含姓名确认。
    await tester.tap(find.text('继续导出'));
    await tester.pumpAndSettle();
    // 审计 C-07（2026-11-30 复查）：这里原本被削弱成"前缀命中即可"——
    // 文件名丢了时分秒、或两次导出互相覆盖，都照样绿。恢复强断言：
    // ① 名字必须完全匹配 班级管理系统_数据包_yyyyMMdd_HHmmss.json；
    // ② 文件存在、非空，且能被 TransferService.parsePackage 解析回来（下方）；
    // ③ 连续导出两次产生两个不同名文件，两份都还在、都能解析（下方）。
    const String packageNamePattern = r'^班级管理系统_数据包_\d{8}_\d{6}\.json$';
    final firstPackageName = await _waitForPackageFile(
      tester,
      exclude: const <String>{},
      pattern: RegExp(packageNamePattern),
    );
    final firstPackageFile = File('${tempDir.path}/$firstPackageName');
    expect(
      RegExp(packageNamePattern).hasMatch(firstPackageName),
      isTrue,
      reason: '数据包文件名必须带秒级时分秒：$firstPackageName',
    );
    expect(firstPackageFile.existsSync(), isTrue, reason: '数据包文件应已落盘');
    expect(firstPackageFile.lengthSync(), greaterThan(0));
    await _drainSnackBars(tester);

    // —— 核对数据包内容 ——
    final package = TransferService.parsePackage(
      firstPackageFile.readAsStringSync(),
    );
    expect(package, isNotNull, reason: '数据包应能被自己解析回来');
    expect(package!.students.length, provider.appData.students.length);
    expect(
      package.records.length,
      provider.getRecordsForDates(provider.getHistoryDates()).length,
    );
    expect(package.attendance!.length, provider.getAllAttendance().length);
    expect(package.periods!.length, provider.appData.settings.periods.length);
    expect(
      package.attendanceStatuses,
      provider.appData.settings.attendanceStatuses,
    );

    // —— ③ 连续导出两次：必须留下两个不同名文件，谁也不覆盖谁 ——
    // 同一秒内导出会重名，_saveExportFile 的既有防覆盖逻辑会给第二份追加
    // _yyyyMMdd_HHmmss 后缀（必要时再加 -2/-3），所以这里用允许后缀的正则；
    // 但"两份都得在、都能解析、记录数一致"三条一条不松。
    await tester.ensureVisible(find.text('导出数据包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出数据包'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续导出'));
    await tester.pumpAndSettle();
    final secondPackageName = await _waitForPackageFile(
      tester,
      exclude: <String>{firstPackageName},
      pattern: RegExp(
        r'^班级管理系统_数据包_\d{8}_\d{6}(_\d{8}_\d{6}(-\d+)?)?\.json$',
      ),
    );
    expect(
      secondPackageName,
      isNot(firstPackageName),
      reason: '两次导出必须产生不同文件名',
    );
    final secondPackageFile = File('${tempDir.path}/$secondPackageName');
    expect(secondPackageFile.existsSync(), isTrue, reason: '第二份数据包应已落盘');
    expect(
      firstPackageFile.existsSync(),
      isTrue,
      reason: '第二次导出不得覆盖第一份',
    );
    final secondPackage = TransferService.parsePackage(
      secondPackageFile.readAsStringSync(),
    );
    expect(secondPackage, isNotNull, reason: '第二份数据包应能被自己解析回来');
    expect(secondPackage!.records.length, package.records.length);
    expect(secondPackage.students.length, package.students.length);
    final packageFiles = tempDir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where(
          (name) =>
              name.startsWith('班级管理系统_数据包_') && name.endsWith('.json'),
        )
        .toList();
    expect(
      packageFiles.length,
      2,
      reason: '两次导出应恰好留下两个数据包文件：$packageFiles',
    );
    await _drainSnackBars(tester);

    // —— 考勤表（考勤对话框内导出）——
    await _pumpDialog(tester, const AttendanceDialog());
    await tester.tap(find.text('导出考勤表'));
    await tester.pumpAndSettle();
    await _waitFor(tester, '考勤表_$attendanceDate.xlsx');
    final attendanceExport = _readXlsx(
      '考勤表_$attendanceDate.xlsx',
    ).tables.values.first;
    expect(_row(attendanceExport, 0).first, contains('考勤日期'));
    expect(_row(attendanceExport, 1).first, contains('应到'));
    expect(_row(attendanceExport, 2).first, contains('异常情况'));
    expect(_row(attendanceExport, 3), ['日期', '学生姓名', '时间段', '考勤状态', '登记时间']);
    // 修改1：正常出勤不逐人列出，表尾汇总“其余正常出勤 N 人”。
    final attendanceTexts = [
      for (var i = 0; i < attendanceExport.rows.length; i++)
        _row(attendanceExport, i).join('|'),
    ];
    expect(attendanceTexts.any((text) => text.contains('其余正常出勤')), isTrue);
    final dayStats = provider.attendanceStats(attendanceDate);
    final normalCount = dayStats.total - dayStats.abnormalStudents;
    expect(
      attendanceTexts.any((text) => text.contains('其余正常出勤 $normalCount 人')),
      isTrue,
      reason: '汇总人数应为应到人数减去有异常记录的人数',
    );
    expect(
      attendanceTexts.any((text) => text.contains('|出勤|')),
      isFalse,
      reason: '正常出勤不应再逐人输出明细行',
    );
    // 每条明细都能被考勤导入解析（闭环）；考勤表只含当天，故与当天口径比较
    final reparsed = TransferService.parseAttendanceRows(
      TransferService.readRows(
        File('${tempDir.path}/考勤表_$attendanceDate.xlsx').readAsBytesSync(),
        isCsv: false,
      ),
    ).records;
    expect(
      reparsed,
      hasLength(provider.getAttendanceForDate(attendanceDate).length),
    );
    expect(reparsed.first.studentName, isNotEmpty);
    await _drainSnackBars(tester);
  });

  testWidgets('⑤ 分别导出多日期只验证一次密码，取消后不再重复弹', (tester) async {
    provider.setPasswordEnabled(true);
    await provider.setPasswordHash(
      SecurityService.hashPassword('pass1234'),
    );

    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await _pumpDialog(tester, const HistoryDialog());
    final past = StatisticsService.dateString(
      AppClock.now().subtract(const Duration(days: 2)),
    );
    final dateList = find.byType(ListView).first;
    await tester.tap(find.descendant(of: dateList, matching: find.text(past)).first);
    await tester.pumpAndSettle();
    // 历史列表里的"今天"是归属日（凌晨运行时 = 前一天），不是自然日。
    await tester.tap(
      find.descendant(of: dateList, matching: find.text(todayRecords)).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('分别导出记录'), findsOneWidget);
    final before = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.xlsx'))
        .length;

    await tester.tap(find.text('分别导出记录'));
    await tester.pumpAndSettle();
    expect(find.text('请输入管理密码'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('请输入管理密码'), findsNothing);

    final after = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.xlsx'))
        .length;
    expect(after, before, reason: '取消后不应导出任何文件');
  });
}
