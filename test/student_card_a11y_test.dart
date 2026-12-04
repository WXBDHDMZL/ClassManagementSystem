// A1-A11Y-D-01 反证测试：30 字姓名在窄卡片里不得被压成 3–8px。
// 现在保证可读字号下限 10px，完整姓名通过 Tooltip/语义标签提供。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/widgets/student_card.dart';

void main() {
  const longName = '一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十';

  Widget host({
    required double width,
    double fontSize = 40,
    String name = longName,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            height: 90,
            child: StudentCard(
              name: name,
              isSelected: false,
              onTap: () {},
              fontSize: fontSize,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('30 字姓名在窄卡片里字号不低于 10px 且有 Tooltip', (tester) async {
    await tester.pumpWidget(host(width: 120));
    await tester.pumpAndSettle();

    final text = tester.widget<Text>(
      find.descendant(
        of: find.byType(StudentCard),
        matching: find.text(longName),
      ),
    );
    expect(
      text.style?.fontSize,
      greaterThanOrEqualTo(10.0),
      reason: 'A1-A11Y-D-01：FittedBox 曾把 30 字姓名压到 3–8px',
    );
    expect(
      find.byTooltip(longName),
      findsOneWidget,
      reason: '放不下时必须有 Tooltip 提供完整姓名',
    );
    expect(text.overflow, TextOverflow.ellipsis);
  });

  testWidgets('正常宽度姓名仍按卡片字号完整显示', (tester) async {
    await tester.pumpWidget(host(width: 300, name: '张三'));
    await tester.pumpAndSettle();

    final text = tester.widget<Text>(
      find.descendant(of: find.byType(StudentCard), matching: find.text('张三')),
    );
    expect(text.style?.fontSize, 40);
  });
}
