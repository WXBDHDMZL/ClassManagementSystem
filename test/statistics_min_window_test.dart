// B-40：最小窗口下「数据统计 → 趋势」的图表高度要跟着窗口收缩。
//
// 背景：趋势图原来是固定 250 高，而对话框高度是 screen.height * 0.85。
// 逻辑 1080×680 的最小窗口下，对话框可用高度只有约 320（标题 + 区间选择
// + TabBar + 底部按钮行扣掉之后），固定 250 会让图表底部被滚出可视区，
// 用户必须滚动才能看全（V5.0.2 时代就存在，V5.1.0 复查时登记为 B-40）。
//
// 这里锁定修复后的契约：矮窗口 190、中窗口 220、常规窗口仍是 250。

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:class_management_system/constants/app_theme.dart';
import 'package:class_management_system/providers/app_data_provider.dart';
import 'package:class_management_system/widgets/statistics_dialog.dart';

Future<AppDataProvider> _pumpDialog(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final provider = AppDataProvider();
  addTearDown(provider.dispose);
  provider.addRecord('张三', '表扬', ['助人为乐'], 'class', '');
  provider.addRecord('李四', '批评', ['讲话'], 'class', '');

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: Center(child: StatisticsDialog())),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('趋势'));
  await tester.pumpAndSettle();
  return provider;
}

void main() {
  testWidgets('B-40：最小窗口 1080×680 下趋势图收缩到 190', (tester) async {
    await _pumpDialog(tester, const Size(1080, 680));

    expect(tester.takeException(), isNull);
    final chart = find.byType(LineChart);
    expect(chart, findsOneWidget, reason: '趋势 Tab 必须渲染出折线图');
    expect(
      tester.getSize(chart).height,
      lessThanOrEqualTo(190.0),
      reason: '最小窗口下图表高度要收缩，否则底部会被底部按钮行挤出可视区',
    );
  });

  testWidgets('B-40：中等窗口 1280×720 下趋势图为 220', (tester) async {
    await _pumpDialog(tester, const Size(1280, 720));

    expect(tester.takeException(), isNull);
    final chart = find.byType(LineChart);
    expect(chart, findsOneWidget);
    expect(tester.getSize(chart).height, 220.0);
  });

  testWidgets('B-40：常规窗口 1600×1000 下趋势图仍为 250', (tester) async {
    await _pumpDialog(tester, const Size(1600, 1000));

    expect(tester.takeException(), isNull);
    final chart = find.byType(LineChart);
    expect(chart, findsOneWidget);
    expect(
      tester.getSize(chart).height,
      250.0,
      reason: '大窗口不该被连累，观感保持原设计',
    );
  });
}
