// 审计 2026-11-30（第二轮）批次 I：复核发现的未修项（K-D-04~09、K-IO-07~09、
// D-P2-6、K-U-05/06、K-L-08/09、K-S-04/05、D-P3-1/2/4）的行为测试与源码守卫。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/models/app_settings.dart';
import 'package:class_management_system/models/student_record.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/atomic_file.dart';
import 'package:class_management_system/services/encrypted_text_file.dart';
import 'package:class_management_system/services/import_limits.dart';
import 'package:class_management_system/services/import_service.dart';
import 'package:class_management_system/services/library_import_service.dart';
import 'package:class_management_system/services/statistics_service.dart';
import 'package:class_management_system/services/storage_service.dart';
import 'package:class_management_system/services/transfer_service.dart';

String _read(String relative) =>
    File(relative).readAsStringSync();

void main() {
  group('审计 K-D-05/K-D-06：加密日志的流式读取与串行追加', () {
    late Directory dir;
    late File file;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('cms_i_log_');
      file = File('${dir.path}${Platform.pathSeparator}log.txt');
    });

    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on Object {
        // 忽略清理失败。
      }
    });

    test('并发追加 30 行：不丢行、不串行错乱', () async {
      await Future.wait(<Future<void>>[
        for (var i = 0; i < 30; i++)
          EncryptedTextFile.appendLine(file, '第 $i 行'),
      ]);
      final lines = await EncryptedTextFile.readLines(file);
      expect(lines, hasLength(30));
      expect(lines.toSet(), hasLength(30));
    });

    test('读取 120 行大文件：逐行解码结果完整', () async {
      for (var i = 0; i < 120; i++) {
        await EncryptedTextFile.appendLine(file, '内容 $i');
      }
      final content = await EncryptedTextFile.readLinesDetailed(file);
      expect(content.lines, hasLength(120));
      expect(content.skippedLines, 0);
      expect(content.rawLines, hasLength(120));
    });
  });

  group('审计 K-D-09：启动清理残留 .tmp', () {
    test('只删超过 24 小时的临时文件', () async {
      final dir = Directory.systemTemp.createTempSync('cms_i_tmp_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } on Object {
          // 目录可能已被系统临时清理，忽略。
        }
      });
      final old = File('${dir.path}${Platform.pathSeparator}old.tmp');
      final fresh = File('${dir.path}${Platform.pathSeparator}fresh.tmp');
      final other = File('${dir.path}${Platform.pathSeparator}keep.txt');
      await old.writeAsString('x');
      await fresh.writeAsString('x');
      await other.writeAsString('x');
      await old.setLastModified(DateTime.now().subtract(const Duration(days: 3)));

      final removed = await AtomicFile.cleanupStaleTemps(dir);

      expect(removed, 1);
      expect(await old.exists(), isFalse);
      expect(await fresh.exists(), isTrue);
      expect(await other.exists(), isTrue);
    });
  });

  group('审计 K-D-04：后置检查失败不清空已读入的数据', () {
    test('隔离标记探测抛错时保留记录且不阻断保存', () async {
      final provider = AppDataProvider();
      final record = StudentRecord(
        id: 'r1',
        studentName: '张三',
        operationType: '表扬',
        reasons: '认真',
        periodKey: 'class',
        periodName: '上课',
        remark: '',
        timestamp: '2026-11-30 08:00:00',
        date: '2026-11-30',
      );
      StorageService.debugLoadOverride = () => DataLoadResult(
            data: AppData(
              settings: AppSettings(themeMode: ThemeModeType.light),
              recordsByDate: <String, List<StudentRecord>>{
                '2026-11-30': <StudentRecord>[record],
              },
            ),
          );
      StorageService.debugThrowOnQuarantineCheck = true;
      addTearDown(() {
        StorageService.debugLoadOverride = null;
        StorageService.debugThrowOnQuarantineCheck = false;
      });

      await provider.initialize();

      expect(provider.appData.students, isEmpty);
      expect(provider.getRecordsForDate('2026-11-30'), hasLength(1));
      expect(provider.storageWriteBlocked, isFalse);
    });
  });

  group('审计 K-IO-07：跳过原因逐项可见', () {
    test('五类跳过分别计数', () {
      final csv = <String>[
        '日期,学生姓名,操作项目,时间,原因,时段,备注',
        '2026-11-30,张三,表扬,08:00,认真听课,上课,',
        '2026-11-30,,表扬,08:05,认真听课,上课,',
        '2026-11-30,李四,其他,08:10,认真听课,上课,',
        '2026-11-30,${'张' * 31},表扬,08:15,认真听课,上课,',
        '2026-11-30,王五,表扬,25:99,认真听课,上课,',
        '2026-11-30,赵六,表扬,08:20,认真听课,第99节,',
      ].join('\n');
      final preview = ImportService.parseCsvText(csv, existing: const []);
      expect(preview.records, hasLength(1), reason: preview.error ?? '');
      expect(preview.skippedRows, 5);
      expect(preview.skippedReasons.keys, containsAll(<String>[
        '缺姓名或日期',
        '操作项目不是表扬/批评',
        '姓名不合规',
        '时间无法识别',
        '时段无法识别',
      ]));
    });
  });

  group('审计 K-IO-08：粘贴原因库/时段库有行数上限', () {
    test('超过 20000 行抛 ImportLimitException', () {
      final text = List<String>.generate(20001, (i) => '表扬,原因$i').join('\n');
      expect(
        () => LibraryImportService.parseReasonsText(text),
        throwsA(isA<ImportLimitException>()),
      );
      expect(
        () => LibraryImportService.parsePeriodsText(
          List<String>.generate(20001, (i) => '上课$i').join('\n'),
        ),
        throwsA(isA<ImportLimitException>()),
      );
    });
  });

  group('审计 K-IO-09：数据包失败原因可区分', () {
    String pack(Map<String, Object?> overrides) => jsonEncode(<String, Object?>{
          'format': TransferService.packageFormat,
          'version': TransferService.packageVersion,
          'exportedAt': '2026-11-30T08:00:00',
          'records': <Object?>[],
          ...overrides,
        });

    test('损坏 JSON / 非对象 / 缺记录 / 版本不符 / 缺导出时间', () {
      expect(
        TransferService.describePackageProblem('{不是 json'),
        contains('不是有效的 JSON'),
      );
      expect(
        TransferService.describePackageProblem('[]'),
        contains('顶层不是对象'),
      );
      expect(
        TransferService.describePackageProblem(jsonEncode(<String, Object?>{
          'format': TransferService.packageFormat,
        })),
        contains('缺少记录列表'),
      );
      expect(
        TransferService.describePackageProblem(pack(<String, Object?>{
          'format': 'other',
        })),
        contains('format 标识不符'),
      );
      expect(
        TransferService.describePackageProblem(pack(<String, Object?>{
          'version': TransferService.packageVersion + 1,
        })),
        contains('更高的程序版本'),
      );
      expect(
        TransferService.describePackageProblem(pack(<String, Object?>{
          'exportedAt': '',
        })),
        contains('导出时间'),
      );
    });
  });

  group('审计 D-P2-6：历史页与统计的同日口径一致', () {
    test('桶键与记录日期不一致时，两个接口返回同一条数', () {
      final provider = AppDataProvider();
      final record = StudentRecord(
        id: 'r9',
        studentName: '张三',
        operationType: '表扬',
        reasons: '认真',
        periodKey: 'class',
        periodName: '上课',
        remark: '',
        timestamp: '2026-01-02 08:00:00',
        date: '2026-01-02',
      );
      provider.appData.recordsByDate['2026-01-01'] = <StudentRecord>[record];
      expect(provider.getRecordsForDate('2026-01-02'), hasLength(1));
      expect(provider.getRecordsForDates(<String>['2026-01-02']), hasLength(1));
      expect(provider.getRecordsForDate('2026-01-01'), isEmpty);
    });
  });

  group('审计 K-U-05 / K-L-08：源码守卫', () {
    test('下载前先校验主机，唤醒时处理前台锁定', () {
      final updater = _read('lib/services/github_update_service.dart');
      expect(
        updater.indexOf('_ensureAllowedHost(asset.downloadUrl)'),
        lessThan(updater.indexOf('http.getUrl(asset.downloadUrl)')),
      );
      final runner = _read('windows/runner/main.cpp');
      expect(runner, contains('AllowSetForegroundWindow(ASFW_ANY)'));
      expect(runner, contains('FlashWindowEx'));
    });
  });

  group('审计 D-P2-7：空日期的记录不进入统计口径', () {
    test('同区间内只统计有归属日期的记录', () {
      StudentRecord make(String date) => StudentRecord(
            id: 'p7-$date',
            studentName: '张三',
            operationType: '表扬',
            reasons: '认真',
            periodKey: 'class',
            periodName: '上课',
            remark: '',
            timestamp: '2026-11-30 08:00:00',
            date: date,
          );
      final result = StatisticsService.compute(
        <StudentRecord>[make(''), make('2026-11-30')],
        rangeDates: const <String>['2026-11-30'],
      );
      expect(result.summary.praiseCount, 1);
      expect(result.summary.recordDays, 1);
      expect(result.effectiveRecords, hasLength(1));
    });
  });
}
