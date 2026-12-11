/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.9
 * 创建日期 (Created): 2026-07-25
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */
part of '../app_data_provider.dart';

/// AppDataProvider——备份域（备份目录/轮换/执行/恢复、写盘队列冲刷、导出前缀）。
///
/// `_ProviderBase` 的一个功能域（mixin 方法就是真正的类成员，
/// 可跨域调用、触发 notifyListeners；on 同 library 基类，其
/// 私有成员在此直接可见）。
mixin _ExportBackupDomain on _ProviderBase {
  /// 保存自动备份频率。
  void setBackupFrequency(BackupFrequency frequency) {
    _appData.settings = _appData.settings.copyWith(backupFrequency: frequency);
    _log('备份设置', '自动备份频率改为 $frequency');
    _save();
  }

  /// 保存自动备份保留份数（3-50）。
  void setBackupKeepCount(int count) {
    final value = count.clamp(
      AppSettings.minBackupKeepCount,
      AppSettings.maxBackupKeepCount,
    );
    _appData.settings = _appData.settings.copyWith(backupKeepCount: value);
    _log('备份设置', '自动备份保留 $value 份');
    _save();
  }

  /// 给导出文件名加前缀（设置里可配置，如"五年3班_"）。
  String withExportPrefix(String fileName) => '${_exportPrefix()}$fileName';

  /// 等待已排队的写盘任务全部完成（退出程序前调用，确保最后一次修改不丢失）。
  ///
  /// [debugHangFlushPendingSaves] 仅供测试复现"磁盘/杀软把写盘卡死"的关机超时路径。
  Future<void> flushPendingSaves() {
    if (debugHangFlushPendingSaves && !kReleaseMode) {
      return Completer<void>().future;
    }
    return _pendingSave;
  }

  /// 立即保存并等待写盘完成（B-10）。
  ///
  /// 返回是否成功；UI 在“成功提示”前必须 await 它，避免落盘失败仍显示成功。
  @override
  Future<bool> saveNow() async {
    if (_isLoading) return false;
    // 审计 P2-5：批次挂起期间 _save() 只会置 _savePending，真正写盘要等
    // 批次结束才入队；此时 await 旧链尾会"假成功"。返回 false 让调用方
    // 明确知道当前不能保证已落盘（现有调用点都不在批次内，属防御）。
    if (_suspendSaveDepth > 0) return false;
    // 性能（记录弹窗延迟）：变更方法本身已经调用过 `_save()` 时，写盘任务
    // 仍在队列里，这里只等待它即可。否则同一次记录会连续写两遍整库
    // （JSON 编码 + 加密 + 原子写），大库上直接表现为点「确认」后弹窗迟迟
    // 不消失。仅当没有在途/排队任务时才补一次 `_save()`，保证 restore 等
    // "只改内存、不经过 _save()"的路径仍然会真实落盘。
    if (_completedSaveSerial >= _enqueuedSaveSerial) {
      if (!_save()) return false;
    }
    await _pendingSave;
    return !_lastSaveFailed;
  }

  /// 备份目录：用户设置的备份路径；未设置时为 `文档/班级管理系统/备份`。
  Future<String> backupDirectory() async {
    final custom = _appData.settings.backupPath;
    if (custom.isNotEmpty) return custom;
    final directory = await LocalStoragePaths.backupDirectory();
    return directory.path;
  }

  /// 备份文件名：带日期与秒，多次备份不会互相覆盖。
  String buildBackupFileName(DateTime now) {
    return '${AppDataProvider.backupFilePrefix}_'
        '${now.year}${twoDigit(now.month)}${twoDigit(now.day)}_'
        '${twoDigit(now.hour)}${twoDigit(now.minute)}${twoDigit(now.second)}.enc';
  }

  Future<String?> performExitBackup() async {
    final result = await performBackup();
    return result.isSuccess ? null : (result.error ?? '备份失败');
  }

  /// 执行一次备份：每次生成一份带时间的备份文件，并自动保留最近 [AppDataProvider.backupKeepCount] 份。
  /// 失败同样会写进操作日志，避免"以为备份了、其实没备份"。
  Future<BackupResult> performBackup({String? password}) async {
    String targetPath = '';
    try {
      final directory = await backupDirectory();
      final targetDir = Directory(directory);
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      // 同一秒内连续备份（如“操作前自动备份”紧接手动备份）会生成同名文件并
      // 互相覆盖；按秒顺延到第一个不存在的名字，保持时间戳格式不变。
      var stamp = AppClock.now();
      targetPath = '$directory/${buildBackupFileName(stamp)}';
      while (await File(targetPath).exists()) {
        stamp = stamp.add(const Duration(seconds: 1));
        targetPath = '$directory/${buildBackupFileName(stamp)}';
      }
      // 先等排队的写盘任务完成，再落盘，避免与其它保存并发写同一个文件。
      await flushPendingSaves();
      final saved = await _storageService.saveData(_appData);
      if (!saved) {
        _log('备份失败', '数据写入失败');
        return const BackupResult.failure('备份失败：数据写入失败');
      }
      final ok = await _storageService.backupTo(targetPath, password: password);
      if (!ok) {
        _log('备份失败', '无法写入备份位置：$targetPath');
        return const BackupResult.failure('备份失败：无法写入备份位置');
      }
      // 日志快照与数据备份同名同时间戳；失败不影响数据备份本身。
      // 先等日志写队列落盘，否则快照可能缺少备份前刚产生的最后几条。
      await OperationLogService.flush();
      await flushErrorLogs();
      await _copyLogSnapshot(targetPath);
      _appData.settings = _appData.settings.copyWith(
        backupLastAt: _getTodayString(),
      );
      _log('备份', targetPath);
      await _pruneBackups(directory, now: stamp);
      _save();
      return BackupResult.success(targetPath);
    } catch (e) {
      _log('备份失败', '$e');
      return BackupResult.failure('备份失败：$e');
    }
  }

  /// 把当前日志复制为备份旁的 `.logs` 快照。
  ///
  /// 日志是次要数据，快照失败只记录错误，不影响数据备份。
  Future<void> _copyLogSnapshot(String backupPath) async {
    try {
      // 从主数据文件所在目录推导日志目录，避免再次走 path_provider。
      final dataPath = await _storageService.dataFilePath;
      final logFile = File(
        '${File(dataPath).parent.path}${Platform.pathSeparator}'
        '${LocalStoragePaths.logFolderName}${Platform.pathSeparator}'
        '${LogFileService.fileName}',
      );
      // 日志文件尚不存在时跳过快照：不要为了“凑一份”而在真实日志目录
      // 创建空文件，也不生成 0 字节的假日志快照。
      if (!await logFile.exists()) return;
      await AtomicFile.copyAtomic(logFile.path, '$backupPath.logs');
    } on Object catch (e) {
      appendErrorLog('app_data_provider', '备份日志快照失败 $e', StackTrace.current);
    }
  }

  /// 把备份旁的日志快照合并进当前日志。
  ///
  /// 返回 null 表示成功，否则返回错误说明。只补充缺的条目，不删除现有日志。
  Future<String?> restoreLogsFromSnapshot(String backupPath) async {
    try {
      final snapshot = File('$backupPath.logs');
      if (!await snapshot.exists()) return '该备份没有日志快照';
      await OperationLogService.flush();
      await flushErrorLogs();
      final added = await LogFileService.mergeSnapshot(snapshot);
      _log('恢复日志', '${backupPath.split(RegExp(r'[/\\]')).last} · 新增 $added 条');
      return null;
    } on Object catch (e) {
      appendErrorLog('app_data_provider', '恢复日志失败 $e', StackTrace.current);
      return '日志合并失败：$e';
    }
  }

  /// 本程序备份文件的名称前缀（`班级管理系统_备份_`）。
  ///
  /// 审计 A-03：备份目录允许用户自定义，可能指向 `D:\加密资料` 这类
  /// 存有其它软件 `*.enc` 的目录。此前只要目录不在数据目录范围内，就按
  /// “`.enc` 即备份”删除，会顺手删掉与本草稿无关的文件。删除是**不可恢复**
  /// 操作，因此只认本程序自己写的名字，宁可有插件式手工备份漏删。
  static String get _ourBackupPrefix => '${AppDataProvider.backupFilePrefix}_';

  /// 是否本程序生成的备份文件（`班级管理系统_备份_<时间戳或自定义>.enc`）。
  static bool _isOurBackupName(String name) =>
      name.startsWith(_ourBackupPrefix) &&
      name.endsWith('.enc') &&
      !name.endsWith('.enc.bak');

  /// 是否本程序备份的日志快照（`<备份名>.enc.logs`）。
  static bool _isOurSnapshotName(String name) =>
      name.startsWith(_ourBackupPrefix) && name.endsWith('.enc.logs');

  /// 是否本程序备份的便携口令文件（`<备份名>.enc.pkey`）。
  static bool _isOurPortableKeyName(String name) =>
      name.startsWith(_ourBackupPrefix) && name.endsWith('.enc.pkey');

  /// 删除备份目录中由本程序生成的备份文件（恢复出厂“同时清除全部备份”用）。
  ///
  /// 覆盖范围：`班级管理系统_备份_*` 的备份、以及它们旁边的 `.logs`/`.pkey`。
  /// 审计 A-03：**不碰**目录里的其它文件（别的软件同名后缀的 `.enc`、用户
  /// 放在这里的笔记等）——删除不可恢复，宁可有手工改名的备份漏删，也不能
  /// 删错别人的文件。返回删除份数。
  Future<int> clearAllBackups() async {
    // 审计 A-01/A-18a 规则 9：阻断态下 .bak 可能是唯一可用副本，禁止批量清理。
    if (_blockedByStartup()) return 0;
    var removed = 0;
    try {
      final directory = await backupDirectory();
      final dir = Directory(directory);
      if (!await dir.exists()) return 0;
      // 备份路径可以被用户改成数据目录、文档根目录或桌面 —— 这些目录里
      // 还有本程序的主数据文件。除了"只认本程序前缀"之外，再显式跳过
      // 主数据文件与它的 `.bak`，避免误删正在使用的数据。
      final dataPath = await _storageService.dataFilePath;
      final mainName = dataPath.split(RegExp(r'[/\\]')).last;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        if (name == mainName || name == '$mainName.bak') continue;
        final isBackup = _isOurBackupName(name);
        final isLogSnapshot = _isOurSnapshotName(name);
        final isPortableKey = _isOurPortableKeyName(name);
        if (!isBackup && !isLogSnapshot && !isPortableKey) continue;
        try {
          await entity.delete();
          if (isBackup) removed++;
        } on Object catch (e) {
          appendErrorLog('app_data_provider', '删除备份失败 $e', StackTrace.current);
        }
      }
      if (removed > 0) {
        _appData.settings = _appData.settings.copyWith(backupLastAt: '');
        _log('清理备份', '删除全部备份 $removed 份');
        _save();
      }
    } on Object catch (e) {
      debugPrint('清除全部备份失败：$e');
      appendErrorLog('app_data_provider', e, StackTrace.current);
    }
    return removed;
  }

  /// 删除主数据旁的轮转备份与本地抢救副本（恢复出厂勾选清除备份时用）。
  ///
  /// 覆盖：`.bak`、`.bak.next`、`pre_restore_*` 快照、`*.corrupt_*` 隔离文件
  /// （含已确认的 `.acknowledged`）。正常保存都会先把旧主文件复制成 `.bak`；
  /// 若不清掉，用户选择“清除全部备份”后仍能从列表里一键恢复出完整的旧数据。
  /// 返回是否有任何文件被删除。
  Future<bool> clearDataBackup() async {
    // 审计 A-01/A-18a 规则 9：阻断态下 .bak 可能是唯一可用副本，禁止删除。
    if (_blockedByStartup()) return false;
    var removed = false;
    try {
      final filePath = await _storageService.dataFilePath;
      final mainName = filePath.split(RegExp(r'[/\\]')).last;
      final dir = File(filePath).parent;
      if (!await dir.exists()) return false;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        final isRotation =
            name == '$mainName.bak' || name == '$mainName.bak.next';
        final isRestoreSnapshot = name.startsWith('$mainName.pre_restore_');
        final isQuarantine = name.startsWith('$mainName.corrupt_');
        if (!isRotation && !isRestoreSnapshot && !isQuarantine) continue;
        try {
          await entity.delete();
          removed = true;
        } on Object catch (e) {
          appendErrorLog(
            'app_data_provider',
            '删除本地备份失败 $e',
            StackTrace.current,
          );
        }
      }
      if (removed) {
        _log('清理备份', '删除本地轮转备份/恢复快照/隔离副本');
      }
      return removed;
    } on Object catch (e) {
      appendErrorLog('app_data_provider', e, StackTrace.current);
      return false;
    }
  }

  /// 只保留用户设置的最近 `settings.backupKeepCount` 份自动备份。
  /// 只处理带时间戳的自动备份；旧版固定名备份不会被删，避免误删用户手里已有的那份。
  Future<void> _pruneBackups(String directory, {DateTime? now}) async {
    final keepCount = _appData.settings.backupKeepCount;
    try {
      final dir = Directory(directory);
      if (!await dir.exists()) return;
      // 收集"自动备份"文件：名称形如 班级管理系统_备份_yyyyMMdd_HHmmss.enc。
      // 必须完整匹配时间戳格式才参与清理——手动复制的改名件（如
      // "班级管理系统_备份_我的手动备份.enc"）没有可靠时间戳，混进
      // 字典序排序会干扰"从新到旧"判定，甚至被误删。
      final pattern = RegExp(
        '^${AppDataProvider.backupFilePrefix}_(\\d{8})_(\\d{6})\\.enc',
      );
      final files = <MapEntry<String, File>>[];
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        final m = pattern.firstMatch(name);
        // m.end == name.length 等价于整名匹配（等价于正则结尾锚点）。
        if (m == null || m.end != name.length) continue;
        files.add(MapEntry(name, entity));
      }
      if (files.length <= keepCount) return;
      // B1-N-D-07：系统时间回拨时，新备份的文件名会排到旧备份后面；
      // 若继续按“从新到旧”裁剪，刚生成的这份会被当成最旧文件立刻删掉。
      // 检测到“已有备份名晚于当前时间”时跳过本轮清理，宁可多留不误删。
      if (now != null) {
        final newest = files
            .map((entry) => entry.key)
            .reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
        if (buildBackupFileName(now).compareTo(newest) < 0) {
          appendErrorLog(
            'app_data_provider',
            '检测到系统时间回拨，已跳过本次备份轮转清理',
            null,
            context: directory,
          );
          return;
        }
      }
      // 按**文件名**从新到旧排序：名称内含时间戳，字典序即时序。
      // 比按修改时间更确定——文件系统时间精度、复制/同步行为都不会影响结果。
      files.sort((a, b) => b.key.compareTo(a.key));
      for (final entry in files.skip(keepCount)) {
        try {
          await entry.value.delete();
          final snapshot = File('${entry.value.path}.logs');
          if (await snapshot.exists()) await snapshot.delete();
          final portableKey = File('${entry.value.path}.pkey');
          if (await portableKey.exists()) await portableKey.delete();
        } catch (e) {
          // 单个旧文件删不掉不影响本次备份，但留痕便于排查。
          appendErrorLog(
            'app_data_provider',
            '删除过期备份失败 $e',
            StackTrace.current,
          );
        }
      }
    } catch (e) {
      debugPrint('清理过期备份失败：$e');
      appendErrorLog('app_data_provider', e, StackTrace.current);
    }
  }

  /// 最近一次“启动时自动备份”失败的原因；成功/未到期时清空。
  /// 供主界面在启动后提示，避免“以为备份了、其实没备份”（B-09）。
  String? _autoBackupError;
  String? get autoBackupError => _autoBackupError;

  /// 启动时按设置的频率自动备份：仅手动与"每次退出"不在此触发，
  /// 到间隔（每天 / 每 3 天 / 每周）才备份；返回本次备份路径（未备份返回 null）。
  Future<String?> runScheduledBackup() async {
    // 加载阶段已经确认原文件读取异常时，绝不能自动备份空库：
    // 那会把“空库”写进备份文件，连最后的可恢复副本也一起毁掉。
    if (_storageWriteBlocked) return null;
    final settings = _appData.settings;
    final intervalDays = switch (settings.backupFrequency) {
      BackupFrequency.manual || BackupFrequency.onExit => 0,
      BackupFrequency.daily => 1,
      BackupFrequency.everyThreeDays => 3,
      BackupFrequency.weekly => 7,
    };
    if (intervalDays <= 0) return null;
    final last = settings.backupLastAt;
    if (last.isNotEmpty) {
      final lastDate = StatisticsService.parseDate(last);
      if (lastDate != null) {
        final now = AppClock.now();
        // 用 UTC 日期算天数差，避开夏令时/时区调整导致 inDays 少一天。
        final todayUtc = DateTime.utc(now.year, now.month, now.day);
        final lastUtc = DateTime.utc(
          lastDate.year,
          lastDate.month,
          lastDate.day,
        );
        final days = todayUtc.difference(lastUtc).inDays;
        // 审计 P2-6：系统时间被回拨时 days 为负，旧判断"永远没到期"会让
        // 自动备份永久停摆。负值按"已到期"处理，宁可能多备一份。
        // 审计 C-18（2026-11-30 复查）：到期判定只有这一处 —— 负值与
        // `days >= intervalDays` 的结论全部由 `autoBackupDueByDays` 给出。
        // 紧随其后的 `if (days >= 0 && days < intervalDays) return null;` 与
        // `lib/utils/backup_schedule.dart` 的同名实现完全重叠、永远走不到，
        // 作为死代码删除，行为不变。
        if (!autoBackupDueByDays(days, intervalDays)) return null;
      }
    }
    final result = await performBackup();
    if (!result.isSuccess) {
      _autoBackupError = result.error ?? '备份失败';
      notifyListeners();
      return null;
    }
    if (_autoBackupError != null) {
      _autoBackupError = null;
      notifyListeners();
    }
    return result.savedPath;
  }

  /// 列出备份目录下的备份文件（按修改时间从新到旧），供"从备份恢复"选择。
  Future<List<BackupFileInfo>> listBackupFiles() async {
    try {
      final directory = await backupDirectory();
      final dir = Directory(directory);
      final files = <BackupFileInfo>[];
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final name = entity.path.split(RegExp(r'[/\\]')).last;
          if (!name.endsWith('.enc') || name.endsWith('.enc.bak')) continue;
          // V5.0.0：旧版固定名备份不列入可恢复列表（文件保留，不静默删除）。
          if (name == '${AppDataProvider.backupFilePrefix}.enc') continue;
          // 审计 A-03：列表与“清理备份”必须用同一个判定（都只认本程序
          // 命名的文件）。此前列表把目录里任意 `.enc` 都当备份，于是清理
          // 也跟着"任意 .enc"删 —— 用户把备份目录指到别的资料夹时会被
          // 误删。放在这里的其它 `.enc` 仍可通过“浏览其他备份文件…”恢复。
          if (!_isOurBackupName(name)) continue;
          final stat = await entity.stat();
          files.add(
            BackupFileInfo(
              path: entity.path,
              name: name,
              sizeBytes: stat.size,
              modifiedAt: stat.modified,
              hasLogSnapshot: await File('${entity.path}.logs').exists(),
            ),
          );
        }
      }
      // B-09：主数据文件的 `.bak` 是"上一份自动备份"，恢复出厂后想挽回
      // 只能靠它；此前列表直接排除 `.enc.bak`，UI 实际上选不到。
      try {
        final dataPath = await _storageService.dataFilePath;
        final bak = File('$dataPath.bak');
        if (await bak.exists()) {
          final stat = await bak.stat();
          files.add(
            BackupFileInfo(
              path: bak.path,
              name: '上一份自动备份（.bak）',
              sizeBytes: stat.size,
              modifiedAt: stat.modified,
            ),
          );
        }
      } catch (e) {
        appendErrorLog(
          'app_data_provider',
          e,
          StackTrace.current,
          context: '读取主文件 .bak 信息失败',
        );
      }
      files.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
      return files;
    } catch (e) {
      debugPrint('读取备份列表失败：$e');
      appendErrorLog('app_data_provider', e, StackTrace.current);
      return const [];
    }
  }

  /// 该备份是否带有便携口令信封（`.pkey`）。
  Future<bool> isPortableBackup(String sourcePath) =>
      _storageService.isPortableBackup(sourcePath);

  /// 从指定备份文件恢复：成功返回 null，否则返回提示文案。
  /// 校验不通过时不会改动现有数据；恢复成功后会重新加载内存数据。
  Future<String?> restoreBackupFrom(
    String sourcePath, {
    String? backupPassword,
  }) async {
    if (!_authorizedFor('data', action: PasswordAction.backupRestore)) {
      return '未授权：请先进入班主任管理';
    }
    try {
      // 修复（审查 P1-1）：**先等排队中的保存落盘，再恢复**。
      // 此前漏了这一步（performBackup 一直有）：若此刻还有一次 _save() 在队列里，
      // 它会在恢复完成**之后**把旧数据写回去，把刚恢复的数据覆盖掉（数据丢失）。
      await flushPendingSaves();
      // 修复（审计 P2-34）：恢复窗口期挂起写盘 —— 否则期间任何 _save()（界面
      // 变更触发）会排在恢复之后把**旧内存**写回，静默覆盖刚恢复的数据。
      // 报告 H9：改用嵌套计数（与 _batch 共用同一机制，可安全嵌套）。
      _suspendSaveDepth++;
      String? error;
      var restored = false;
      // 审计 P1-5：`restoreFrom` 一旦返回 null，磁盘上的主文件**已经**被备份
      // 内容替换；此时若后续读取校验失败，内存里仍是恢复前的旧数据。原实现在
      // finally 里无条件 `_save()` 把旧内存写回，等于用旧数据覆盖刚恢复的文件
      // —— 备份白恢复了，还可能把唯一可用的备份内容也冲掉。
      var fileReplaced = false;
      try {
        // 校验并覆盖主文件（校验失败不会覆盖）。
        error = await _storageService.restoreFrom(
          sourcePath,
          backupPassword: backupPassword,
        );
        if (error != null) {
          _log('从备份恢复失败', '$sourcePath · $error');
          return error;
        }
        fileReplaced = true;
        final result = await _storageService.loadData();
        // 恢复写入成功不代表立刻读得回来：磁盘/权限/杀软都可能在此时让
        // loadData 退回空库或再走一次 .bak。此时必须报错，绝不能把空库
        // 当成“恢复成功”继续使用。
        if (result.loadFailed ||
            result.resetToEmpty ||
            result.restoredFromBackup ||
            result.unsupportedFormat ||
            result.keyUnavailable ||
            result.keyMismatch ||
            result.backupRestoreWriteFailed) {
          _log('从备份恢复失败', '$sourcePath · 恢复后数据读取校验失败');
          return '恢复后数据读取校验失败：备份文件已写入，但读取校验未通过，'
              '数据可能已变更；请检查磁盘空间或文件权限，'
              '必要时用主数据旁的 .bak 复核';
        }
        _appData = result.data;
        restored = true;
        // 审计 A-01/A-02 规则 8：恢复是阻断态下唯一合法的自救路径，成功后
        // 必须解除写入阻断，否则本会话仍拒绝保存，用户会以为恢复失败。
        _storageWriteBlocked = false;
        _needsEmptyLibraryConfirm = false;
        _keyMismatchBlocked = false;
        _quarantinedPath = null;
        // 审查 K-D-01：覆盖前的主文件已另存快照，把路径告诉用户，
        // 让"选错备份"也能当场回滚，而不是只能靠猜。
        final snapshot = _storageService.lastRestoreSnapshotPath;
        _startupNotice = snapshot == null
            ? '已从备份恢复数据，写入已恢复'
            : '已从备份恢复数据，写入已恢复；恢复前的主文件已另存为：$snapshot';
        _startupNoticeIsError = false;
        // 先套用备份里的自定义时段，保证恢复后的时段解释与备份一致。
        _applySettingsPeriods();
      } finally {
        _suspendSaveDepth--;
        final pending = _savePending;
        _savePending = false;
        // 审计 P1-5/原 P2-4：恢复失败时 _appData 仍是旧内存，窗口期内排队的
        // 写盘请求不能无条件丢弃，否则这些已改内存的数据永不落盘；恢复成功
        // 时旧请求才作废（旧内存已被替换）。
        //
        // 审计 P1-5 补充：**磁盘主文件已被备份内容替换**（fileReplaced）时，
        // 无论内存是否已同步，都绝不能把旧内存写回去 —— 那会直接覆盖刚恢复
        // 的文件。此时改为保持写入阻断，让用户在阻断提示下用新会话重新加载
        // （重启即可读到刚恢复的内容），而不是静默毁掉恢复结果。
        if (fileReplaced && !restored) {
          _storageWriteBlocked = true;
          _startupNotice =
              '备份已写入，但恢复后的数据读取校验未通过；'
              '为避免覆盖刚恢复的内容，本次已暂停写入，请重启程序后确认。';
          _startupNoticeIsError = true;
          _lastSaveFailed = true;
        } else if (!restored && pending) {
          _save();
        }
      }
      _repairDuplicateIds();
      _lastSaveFailed = false;
      // X-14 修复：恢复后**必须失效派生缓存**（指纹、记录/考勤计数）——
      // 此前只换数据不失效，设置页与统计里的总条数仍显示恢复前的旧值，
      // 直到下一次真正的保存才纠正。
      _invalidateDerivedCaches();
      _log('从备份恢复', sourcePath);
      // 备份里的身份/密码设置可能不同：结束旧管理会话，再重算身份。
      _resetAccessStateAfterDataChange();
      _syncIdentitySession();
      notifyListeners();
      return null;
    } catch (e) {
      return '恢复失败：$e';
    }
  }
}
