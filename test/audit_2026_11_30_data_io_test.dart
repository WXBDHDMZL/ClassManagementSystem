// 审计 2026-11-30 复查：数据与 IO 层回归（C-05 / C-06 / C-13 / C-14 / C-15 /
// C-16 / C-20 / C-22）。
//
// 这批问题的共同点是"程序不会崩，但会静默丢东西"：日志清理报告"已清理 N 条"
// 却一个字节都没删、每次保存留下 800KB 的 .bak.next、超长姓名被静默丢出名单、
// 取消更新后残留 .part。所以断言都落到**文件字节、返回值语义、用户可见提示**上，
// 不用 isNotNull 之类的空断言兜底。

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:class_management_system/models/app_data.dart';
import 'package:class_management_system/models/reason_library.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/services/desktop_host.dart';
import 'package:class_management_system/services/encrypted_text_file.dart';
import 'package:class_management_system/services/github_update_service.dart';
import 'package:class_management_system/services/import_limits.dart';
import 'package:class_management_system/services/operation_log_service.dart';
import 'package:class_management_system/services/storage_service.dart';
import 'package:class_management_system/services/transfer_service.dart';
import 'package:class_management_system/utils/import_time.dart';
import 'package:class_management_system/widgets/update_available_dialog.dart';

import 'test_helpers.dart';

/// 造一份"能通过轮转校验"的非空数据（空库会跳过 .bak 覆盖检查）。
AppData _dataWith(String student) =>
    AppData.empty()..setStudents(<String>[student]);

void main() {
  group('C-05 日志清理在"全部过期"时必须落盘', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('cms_c05'));
    tearDown(() => deleteDirectoryWithRetry(dir));

    File logFile() =>
        File('${dir.path}${Platform.pathSeparator}日志.enc');

    test('全部行过期时把文件清成 0 字节，并返回被删除的行数', () async {
      final file = logFile();
      await EncryptedTextFile.rewriteRawLines(file, <String>[
        EncryptedTextFile.encodeLine('第一条'),
        EncryptedTextFile.encodeLine('第二条'),
        EncryptedTextFile.encodeLine('第三条'),
      ]);
      expect(await file.length(), greaterThan(0));

      final removed = await EncryptedTextFile.rewriteRawLinesStreamed(
        file,
        (_) => false,
      );

      expect(removed, 3, reason: '三行全部过期，返回值语义不变');
      expect(
        await file.length(),
        0,
        reason: 'C-05：全部过期时必须 adopt 一个空文件，否则原文件一字节未变'
            '却报告"已清理 3 条"',
      );
    });

    test('已经清空后再清理一次返回 0，文件仍是 0 字节', () async {
      final file = logFile();
      await EncryptedTextFile.rewriteRawLines(file, <String>[
        EncryptedTextFile.encodeLine('唯一一条'),
      ]);
      expect(
        await EncryptedTextFile.rewriteRawLinesStreamed(file, (_) => false),
        1,
      );

      expect(
        await EncryptedTextFile.rewriteRawLinesStreamed(file, (_) => false),
        0,
        reason: '空文件没有可删的行，不能虚报',
      );
      expect(await file.length(), 0);
    });

    test('部分过期时保留的行逐字不变', () async {
      final file = logFile();
      await EncryptedTextFile.rewriteRawLines(file, <String>[
        EncryptedTextFile.encodeLine('第一条'),
        EncryptedTextFile.encodeLine('第二条'),
        EncryptedTextFile.encodeLine('第三条'),
      ]);

      var index = 0;
      final removed = await EncryptedTextFile.rewriteRawLinesStreamed(
        file,
        (_) => index++ != 1,
      );

      expect(removed, 1);
      expect(
        await EncryptedTextFile.readLines(file),
        <String>['第一条', '第三条'],
        reason: '留下的两行必须原样保留（顺序、内容都不变）',
      );
    });

    test('非法 UTF-8 抛异常且原文件一字节未改', () async {
      final file = logFile();
      const corrupted = <int>[0xFF, 0xFE, 0x00, 0x41];
      await file.writeAsBytes(corrupted);

      await expectLater(
        EncryptedTextFile.rewriteRawLinesStreamed(file, (_) => false),
        throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            contains('不是有效的 UTF-8'),
          ),
        ),
      );
      expect(
        await file.readAsBytes(),
        corrupted,
        reason: '解码失败必须中止清理，原文件不得改动',
      );
    });
  });

  group('C-06 .bak 轮转成功后不残留 .bak.next', () {
    late Directory storageRoot;
    late StorageService storage;
    late String mainPath;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      storageRoot = createStorageTestRoot('cms_c06');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => call.method == 'getApplicationDocumentsDirectory'
                ? storageRoot.parent.path
                : null,
          );
      storage = StorageService();
      mainPath = await storage.dataFilePath;
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await deleteStorageTestRoot(storageRoot);
    });

    test('连续保存两次后没有 .bak.next，.bak 仍可恢复', () async {
      expect(await storage.saveData(_dataWith('甲')), isTrue);
      expect(await storage.saveData(_dataWith('乙')), isTrue);

      expect(
        await File('$mainPath.bak.next').exists(),
        isFalse,
        reason: 'C-06：轮转成功后必须删掉 .bak.next（否则每次保存多留 800KB 垃圾）',
      );

      final backup = File('$mainPath.bak');
      expect(await backup.exists(), isTrue, reason: '.bak 必须保留');

      final error = await storage.restoreFrom(backup.path);
      expect(error, isNull, reason: '.bak 必须是完整可用的备份');

      final reloaded = await StorageService().loadData();
      expect(reloaded.loadFailed, isFalse);
      expect(
        reloaded.data.students,
        <String>['甲'],
        reason: '.bak 里应该是第一次保存的内容',
      );
    });

    test('加载成功后顺手清掉旧版本留下的 .bak.next', () async {
      // 审查 K-D-03：只有 .bak 本身可用时，.bak.next 才是可以丢的垃圾；
      // 所以这里先保存两次，让 .bak 是一份完整可解的备份。
      expect(await storage.saveData(_dataWith('甲')), isTrue);
      expect(await storage.saveData(_dataWith('乙')), isTrue);
      expect(
        await File('$mainPath.bak').exists(),
        isTrue,
        reason: '前提：两次保存后必须已有 .bak',
      );

      final leftover = File('$mainPath.bak.next');
      await leftover.writeAsBytes(const <int>[1, 2, 3, 4]);
      expect(await leftover.exists(), isTrue);

      final result = await storage.loadData();

      expect(result.loadFailed, isFalse);
      expect(
        await leftover.exists(),
        isFalse,
        reason: 'C-06：主文件解析成功且 .bak 可用时，要 best-effort 清掉历史残留的 .bak.next',
      );
    });

    test('.bak 不可用时保留无法解析的 .bak.next（K-D-03）', () async {
      expect(await storage.saveData(_dataWith('甲')), isTrue);
      expect(
        await File('$mainPath.bak').exists(),
        isFalse,
        reason: '前提：只保存过一次，还没有 .bak',
      );

      final leftover = File('$mainPath.bak.next');
      await leftover.writeAsBytes(const <int>[1, 2, 3, 4]);

      final result = await storage.loadData();

      expect(result.loadFailed, isFalse);
      expect(
        await leftover.exists(),
        isTrue,
        reason: 'K-D-03：.bak 缺失时 .bak.next 可能是唯一可恢复的旧快照，即使当前密钥解不开也不能删',
      );
    });
  });

  group('C-13 桌面宿主接口层防线与菜单句柄上限', () {
    test('非法窗口尺寸直接返回，不触达原生', () {
      final host = NativeDesktopHost();
      final tooLarge = NativeDesktopHost.maxWindowExtent + 1;
      final invalid = <Size>[
        Size.zero,
        const Size(-1, 720),
        const Size(1280, 0),
        const Size(double.nan, 720),
        const Size(1280, double.infinity),
        Size(tooLarge, 720),
      ];
      for (final size in invalid) {
        expect(
          NativeDesktopHost.isValidWindowSize(size),
          isFalse,
          reason: '尺寸 $size 应被判定为非法',
        );
        expect(
          () => host.setSize(size),
          returnsNormally,
          reason: '非法尺寸 $size 必须直接 return，不能传给窗口管理器',
        );
      }

      // 合法值必须放行（防线不能误伤）。
      expect(
        NativeDesktopHost.isValidWindowSize(const Size(1280, 720)),
        isTrue,
        reason: '防线不能误伤合法尺寸',
      );
      // 说明：合法值会继续走到 `WindowManager.instance.getCurrent()`，本用例没有
      // 原生窗口（也没有 FFI 运行库），那条路径必然抛错；因此上面每一条
      // 「非法值 returnsNormally」本身就是"在校验处就返回、没触达原生层"的证据。
    });

    test('非法窗口边界直接返回，不触达原生', () {
      final host = NativeDesktopHost();
      final tooFar = NativeDesktopHost.maxWindowExtent + 1;
      final nan = double.nan;
      final invalid = <Rect>[
        const Rect.fromLTWH(0, 0, 0, 100),
        const Rect.fromLTWH(0, 0, 100, -1),
        Rect.fromLTWH(tooFar, 0, 100, 100),
        Rect.fromLTWH(0, -tooFar, 100, 100),
        Rect.fromLTWH(nan, 0, 100, 100),
      ];
      for (final bounds in invalid) {
        expect(
          NativeDesktopHost.isValidWindowBounds(bounds),
          isFalse,
          reason: '边界 $bounds 应被判定为非法',
        );
        expect(
          () => host.setBounds(bounds),
          returnsNormally,
          reason: '非法边界 $bounds 必须直接 return',
        );
      }

      // 负坐标（窗口被拖到主屏左侧的多显示器场景）是合法值，不能被当越界。
      expect(
        NativeDesktopHost.isValidWindowBounds(
          const Rect.fromLTWH(-100, 20, 1280, 720),
        ),
        isTrue,
        reason: '防线不能误伤合法边界（含负坐标）',
      );
    });

    test('退役菜单只保留最近 8 条，更早的立即释放', () {
      final retired = <String>[];
      final released = <String>[];
      for (var i = 0; i < 20; i++) {
        NativeDesktopHost.retainRetiredMenu<String>(
          retired,
          'menu-$i',
          released.add,
        );
      }

      expect(NativeDesktopHost.maxRetiredMenus, 8);
      expect(retired, <String>[
        'menu-12',
        'menu-13',
        'menu-14',
        'menu-15',
        'menu-16',
        'menu-17',
        'menu-18',
        'menu-19',
      ]);
      expect(
        released,
        <String>[for (var i = 0; i < 12; i++) 'menu-$i'],
        reason: '溢出窗口的 12 条必须按入队顺序释放（否则句柄只增不减）',
      );
    });
  });

  group('C-14 / C-15 纯整数时间列与 12 点/24:00 的语义', () {
    test('纯整数按位数解读，不再当 Excel 序列值归零', () {
      expect(ImportTime.normalize('0830'), '08:30:00');
      expect(ImportTime.normalize('830'), '08:30:00');
      expect(ImportTime.normalize('8'), '08:00:00');
      expect(ImportTime.normalize('2359'), '23:59:00');
      expect(ImportTime.normalize('235959'), '23:59:59');
      expect(ImportTime.normalize('1'), '01:00:00');
      // C-D-04：四位年份不能被静默当成 20:26。
      expect(ImportTime.normalize('2026'), isNull);
      // 越界必须判非法，而不是悄悄归零。
      expect(ImportTime.normalize('24'), isNull);
      expect(ImportTime.normalize('25'), isNull);
      expect(ImportTime.normalize('2400'), isNull);
      expect(ImportTime.normalize('0860'), isNull);
      expect(ImportTime.normalize('1234567'), isNull, reason: '超过 6 位不再是时刻');
      // 含小数点的才按 Excel 序列值处理。
      expect(ImportTime.normalize('0.3541666666666667'), '08:30:00');
      expect(ImportTime.normalize('0.999999'), '23:59:59');
    });

    test('晚上/上午的 12 点归零，下午保持正午，24:00 视为次日零点', () {
      expect(ImportTime.normalize('晚上12:00'), '00:00:00');
      expect(ImportTime.normalize('晚上 12:30'), '00:30:00');
      expect(ImportTime.normalize('上午 12:00'), '00:00:00');
      expect(ImportTime.normalize('凌晨12:00'), '00:00:00');
      expect(ImportTime.normalize('下午12:00'), '12:00:00');
      expect(ImportTime.normalize('下午12:30'), '12:30:00');
      expect(ImportTime.normalize('PM 12:00'), '12:00:00');
      expect(ImportTime.normalize('24:00'), '00:00:00');
      expect(ImportTime.normalize('24:30'), isNull);
      // 只认「晚上」这个标记；单字「晚」不是标记，整串按非法处理（与旧行为一致）。
      expect(ImportTime.normalize('晚 12:00'), isNull);
    });
  });

  group('C-16 姓名长度按字符（runes）而不是 UTF-16 码元', () {
    final name30 = '😀' * 30;
    final name31 = '😀' * 31;
    late Directory tempDir;
    late AppDataProvider provider;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      tempDir = Directory.systemTemp.createTempSync('cms_c16');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => call.method == 'getApplicationDocumentsDirectory'
                ? tempDir.path
                : null,
          );
      provider = AppDataProvider();
    });

    tearDown(() async {
      await flushWrites(provider);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await deleteDirectoryWithRetry(tempDir);
    });

    test('30 个 emoji（runes=30）能通过，31 个被拒且点名', () async {
      expect(name30.length, 60, reason: '30 个 emoji 的 UTF-16 码元是 60');
      expect(name30.runes.length, 30);

      final result = provider.addStudentsFromImport(<String>[name30, name31]);

      expect(result.added, 1);
      expect(result.rejected, 1);
      expect(result.rejectedNames, <String>[name31]);
      expect(provider.appData.students, contains(name30));
      expect(provider.appData.students, isNot(contains(name31)));

      await OperationLogService.flush();
      final lines = await OperationLogService.recentLines();
      expect(
        lines.any((line) => line.contains(name31) && line.contains('名字不合法被拒')),
        isTrue,
        reason: 'C-16：被拒的姓名必须在日志里点名，不能只报个数量',
      );
    });

    test('合并与替换名单同样按 runes 计数，且不静默丢人', () {
      expect(provider.mergeStudents(<String>[name30, name31]), 1);
      expect(provider.appData.students, contains(name30));
      expect(provider.appData.students, isNot(contains(name31)));

      expect(provider.replaceStudents(<String>[name30, name31, '乙']), isTrue);
      expect(provider.appData.students, contains(name30));
      expect(provider.appData.students, contains('乙'));
      expect(provider.appData.students, isNot(contains(name31)));
    });

    test('整包还原里的名单也按 runes 计数，超长姓名写进日志', () async {
      final added = await provider.restoreFromPackage(
        PackageData(
          records: const [],
          students: <String>[name30, name31],
          reasons: ReasonLibrary.defaults(),
        ),
      );

      expect(added, 0, reason: '包里没有记录');
      expect(provider.appData.students, contains(name30));
      expect(provider.appData.students, isNot(contains(name31)));

      await OperationLogService.flush();
      final lines = await OperationLogService.recentLines();
      expect(
        lines.any(
          (line) =>
              line.contains('跳过姓名不合法 1 人') && line.contains(name31),
        ),
        isTrue,
        reason: '整包还原丢弃姓名时必须点名',
      );
    });
  });

  group('C-20 ImportLimits 调试上限能复位且只降不升', () {
    tearDown(ImportLimits.debugResetLimits);

    test('下调 → 复位后等于常量，临界值行为正确', () {
      ImportLimits.debugLowerLimits(columns: 4, mergeCells: 10, records: 2);
      expect(ImportLimits.columnLimit, 4);
      expect(ImportLimits.mergeCellLimit, 10);
      expect(ImportLimits.packageRecordLimit, 2);

      // 只降不升：更大的请求必须被忽略。
      ImportLimits.debugLowerLimits(columns: 9, mergeCells: 20, records: 5);
      expect(ImportLimits.columnLimit, 4, reason: 'C-20：升阈值必须被忽略');
      expect(ImportLimits.mergeCellLimit, 10);
      expect(ImportLimits.packageRecordLimit, 2);

      ImportLimits.debugResetLimits();
      expect(ImportLimits.columnLimit, ImportLimits.maxColumns);
      expect(ImportLimits.mergeCellLimit, ImportLimits.maxMergeCells);
      expect(ImportLimits.packageRecordLimit, ImportLimits.maxPackageRecords);

      // 复位后再卡临界值：等于上限放行，超过上限抛错。
      ImportLimits.debugLowerLimits(columns: 4, mergeCells: 10, records: 2);
      expect(() => ImportLimits.ensureColumnCount(4), returnsNormally);
      expect(
        () => ImportLimits.ensureColumnCount(5),
        throwsA(isA<ImportLimitException>()),
      );
      expect(() => ImportLimits.ensureMergeArea(10), returnsNormally);
      expect(
        () => ImportLimits.ensureMergeArea(11),
        throwsA(isA<ImportLimitException>()),
      );
      expect(() => ImportLimits.ensurePackageRecords(2), returnsNormally);
      expect(
        () => ImportLimits.ensurePackageRecords(3),
        throwsA(isA<ImportLimitException>()),
      );
    });
  });

  group('C-22 取消更新要有提示并清掉 .part', () {
    testWidgets('下载中点取消：删掉 .part 与目标文件，并给出一次提示', (tester) async {
      final gate = Completer<File>();
      final assetName = '审计取消_${DateTime.now().microsecondsSinceEpoch}.exe';
      File? created;

      debugDownloadAssetOverride =
          (asset, {required targetDir, onProgress, shouldCancel}) async {
            final file = File(
              '${targetDir.path}${Platform.pathSeparator}${asset.name}',
            );
            file.parent.createSync(recursive: true);
            // 用同步 IO 造文件：FakeAsync 下真实 IO 不会在用例体内完成。
            File('${file.path}.part').writeAsBytesSync(const <int>[1, 2, 3]);
            file.writeAsBytesSync(const <int>[4, 5, 6]);
            created = file;
            return gate.future;
          };
      addTearDown(() {
        debugDownloadAssetOverride = null;
        if (!gate.isCompleted) {
          gate.complete(
            File('${Directory.systemTemp.path}${Platform.pathSeparator}取消兜底'),
          );
        }
        final file = created;
        if (file != null) {
          for (final path in <String>[file.path, '${file.path}.part']) {
            final leftover = File(path);
            if (leftover.existsSync()) leftover.deleteSync();
          }
        }
      });

      final release = GitHubReleaseInfo(
        tagName: 'v4.11.0',
        title: 'V4.11.0',
        notes: '',
        assets: <GitHubAsset>[
          GitHubAsset(
            name: assetName,
            downloadUrl: Uri.parse('https://example.invalid/$assetName'),
            size: 3,
          ),
        ],
      );

      await tester.pumpWidget(
        testApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  unawaited(downloadAndInstallUpdate(context, release));
                },
                child: const Text('开始下载'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('开始下载'));
      // 进度框挂载与 targetDir 的真实 IO 在 FakeAsync 里不会自己推进，
      // 用 pumpUntilRealAsync 交替"跑真实事件循环 + pump"。
      expect(
        await pumpUntilRealAsync(tester, () => created != null),
        isTrue,
        reason: '下载步骤应已被调用',
      );
      expect(find.text('取消'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pump();
      gate.complete(created);

      final notified = await pumpUntilRealAsync(
        tester,
        () => find.text('已取消更新').evaluate().isNotEmpty,
      );
      expect(notified, isTrue, reason: 'C-22：用户主动取消后必须给出提示');

      final file = created!;
      expect(file.existsSync(), isFalse, reason: '取消后不能留下安装包');
      expect(
        File('${file.path}.part').existsSync(),
        isFalse,
        reason: 'C-22：.part 临时文件也必须一起删掉',
      );
      expect(find.text('已取消更新'), findsOneWidget);
    });
  });
}