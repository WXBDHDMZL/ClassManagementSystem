// B2-N-D-01 / A1-A11Y-D-03 反证测试：警示色在浅色/深色主题下都要可读。
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:class_management_system/constants/app_theme.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('浅色警示色对背景与白色前景均 ≥ 4.5:1', () {
    final scheme = AppTheme.light().colorScheme;
    final warning = AppTheme.light().extension<AppSemanticColors>()!.warning;
    expect(
      contrast(warning, scheme.surfaceContainer),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      contrast(warning, const Color(0xFFFFFFFF)),
      greaterThanOrEqualTo(4.5),
    );
  });

  test('深色警示色对背景与深色前景均 ≥ 4.5:1', () {
    final theme = AppTheme.dark();
    final warning = theme.extension<AppSemanticColors>()!.warning;
    expect(
      contrast(warning, theme.colorScheme.surfaceContainer),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      contrast(warning, const Color(0xFF121212)),
      greaterThanOrEqualTo(4.5),
    );
  });
}
