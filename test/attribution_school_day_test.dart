// B-38：写入侧与读取侧统一按「当前归属日」落库。
//
// 背景：此前写入侧用「记录自带的时段」算归属日（`attributionDay(now, periodKey)`），
// 读取侧（今日列表/角标/今日导出）用「当前时刻所处时段」算。两者只在
// 00:00–06:20（就寝跨零点时段的后半段）分叉：凌晨手动选「上课」等非跨零点
// 时段提交，记录写进自然日次日，而今日面板查前一日 → 记录写成功却看不到，
// 历史里要翻到次日才找得到（这也是当时 32 个用例在凌晨窗口稳定失败的原因）。
//
// 现在写入侧统一取「当前归属日」：凌晨写的记录一律算前一天（同一个管理日），
// 与读取侧完全一致。下面用固定时钟把这些语义钉住，不再依赖运行时的真实钟点。

import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/utils/app_clock.dart';

void main() {
  tearDown(AppClock.resetForTest);

  test('凌晨 00:30 选「上课」提交：归属日回退到前一天，今日面板可见', () {
    AppClock.freezeForTest(DateTime(2026, 11, 29, 0, 30));
    final provider = AppDataProvider();
    addTearDown(provider.dispose);

    final record = provider.addRecord('张三', '表扬', ['助人为乐'], 'class', '');
    expect(record, isNotNull);
    expect(record!.date, '2026-11-28', reason: '凌晨属于前一个管理日');

    final today = provider.getTodayRecords();
    expect(today.map((item) => item.id), contains(record.id));
    expect(provider.todayAttributionDate, '2026-11-28');
  });

  test('凌晨 00:30 选「就寝」提交：同样归属前一天（原行为保持不变）', () {
    AppClock.freezeForTest(DateTime(2026, 11, 29, 0, 30));
    final provider = AppDataProvider();
    addTearDown(provider.dispose);

    final record = provider.addRecord('李四', '批评', ['讲话'], 'sleep', '');
    expect(record!.date, '2026-11-28');
    expect(provider.getTodayRecords().map((item) => item.id), contains(record.id));
  });

  test('白天 10:00 提交：归属日就是当天，不受 B-38 影响', () {
    AppClock.freezeForTest(DateTime(2026, 11, 29, 10, 0));
    final provider = AppDataProvider();
    addTearDown(provider.dispose);

    final record = provider.addRecord('王五', '表扬', ['笔记认真'], 'class', '');
    expect(record!.date, '2026-11-29');
    expect(provider.getTodayRecords().map((item) => item.id), contains(record.id));
  });

  test('就寝时段 22:30 提交：仍算当天（跨零点时段的前半段）', () {
    AppClock.freezeForTest(DateTime(2026, 11, 29, 22, 30));
    final provider = AppDataProvider();
    addTearDown(provider.dispose);

    final record = provider.addRecord('赵六', '表扬', ['按时就寝'], 'sleep', '');
    expect(record!.date, '2026-11-29');
  });

  test('显式传入 date（追加记录/导入）时不受归属日改写', () {
    AppClock.freezeForTest(DateTime(2026, 11, 29, 1, 0));
    final provider = AppDataProvider();
    addTearDown(provider.dispose);

    final record = provider.addRecord(
      '钱七',
      '表扬',
      ['助人为乐'],
      'class',
      '',
      date: '2026-11-20',
    );
    expect(record!.date, '2026-11-20', reason: '显式日期必须原样保留');
  });
}
