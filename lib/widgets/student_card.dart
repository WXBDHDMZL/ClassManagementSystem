/* 
 * 班级管理系统 - Class Management System 
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.11
 * 创建日期 (Created): 2026-07-25 
 * 
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../constants/app_theme.dart';

/// 学生姓名卡片：网格中的单个学生入口，选中态高亮，点击触发记录对话框。
/// 卡片随网格单元尺寸自适应，姓名字号由外部按卡片高度计算传入。
/// 今日角标（V2.30.0）：左上角绿色=今日表扬数，右上角红色=今日批评数，
/// 像手机 App 的角标一样**绝对定位在卡片角上，不改变卡片与名字框的尺寸**。
class StudentCard extends StatefulWidget {
  final String name;
  final bool isSelected;
  final VoidCallback onTap;
  final double fontSize;

  /// 今日表扬次数（左上角绿色角标；0 不显示）。
  final int todayPraise;

  /// 今日批评次数（右上角红色角标；0 不显示）。
  final int todayCriticism;

  const StudentCard({
    super.key,
    required this.name,
    required this.isSelected,
    required this.onTap,
    this.fontSize = 14,
    this.todayPraise = 0,
    this.todayCriticism = 0,
  });

  @override
  State<StudentCard> createState() => _StudentCardState();
}

class _StudentCardState extends State<StudentCard> {
  /// 键盘焦点是否停在当前卡片上（审计 K-R-04：此前只有 Enter/空格能触发，
  /// 但 Tab 时看不到焦点落在哪张卡上，纯键盘用户可能给错学生弹窗）。
  bool _hasFocus = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = widget.isSelected;

    return Semantics(
      // 审计 P3：卡片此前只有 GestureDetector，读屏软件读不到"谁、被点没被点"，
      // 键盘也无法聚焦。这里补语义标签与按钮角色。
      button: true,
      selected: selected,
      // 审计 K-R-04：角标数此前只在视觉上呈现，读屏用户拿不到。
      label: _semanticLabel(selected),
      // 审计 P3-23：键盘/Tab 也要能选中学生。Focus 负责获得焦点，
      // 回车或空格触发与点击相同的回调。
      child: Focus(
        canRequestFocus: true,
        // 审计 K-R-04：焦点必须可见 —— 与"选中"用同一套色板但不同表现
        // （焦点=虚线感的加粗外框 + 更亮的底色），避免两者混淆。
        onFocusChange: (hasFocus) {
          if (_hasFocus == hasFocus) return;
          setState(() => _hasFocus = hasFocus);
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.space ||
              key == LogicalKeyboardKey.numpadEnter) {
            widget.onTap();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            decoration: BoxDecoration(
              color: selected
                  ? theme.colorScheme.primary.withValues(alpha: 0.25)
                  : _hasFocus
                  ? theme.colorScheme.primary.withValues(alpha: 0.10)
                  : theme.colorScheme.surfaceContainer,
              border: Border.all(
                color: selected
                    ? theme.colorScheme.primary
                    : _hasFocus
                    ? theme.colorScheme.primary.withValues(alpha: 0.7)
                    : theme.colorScheme.outline,
                width: selected ? 2 : (_hasFocus ? 2 : 1),
              ),
              borderRadius: AppRadius.card,
            ),
            child: Stack(
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    // A1-A11Y-D-01：不再用 FittedBox 把 30 字姓名压成 3–8px。
                    // 先按卡片宽度算一个可读字号（不低于 10px）；仍放不下时
                    // 显示省略号，完整姓名由 Tooltip 与读屏语义提供。
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final available = (constraints.maxWidth - 8).clamp(
                          1.0,
                          10000.0,
                        );
                        final style = TextStyle(
                          color: selected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurface,
                          fontWeight: FontWeight.bold,
                          fontSize: widget.fontSize,
                        );
                        final painter = TextPainter(
                          text: TextSpan(text: widget.name, style: style),
                          maxLines: 1,
                          textDirection: TextDirection.ltr,
                        )..layout();
                        final fitted = painter.width <= 0
                            ? widget.fontSize
                            : widget.fontSize * available / painter.width;
                        final fontSize = fitted.clamp(10.0, widget.fontSize);
                        return Tooltip(
                          message: widget.name,
                          waitDuration: const Duration(milliseconds: 400),
                          child: Text(
                            widget.name,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: style.copyWith(fontSize: fontSize),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                // 今日角标（V2.30.0）：左绿=今日表扬，右红=今日批评；
                // 绝对定位、不占布局空间，因此**不会改变名字展示框的大小**。
                if (widget.todayPraise > 0)
                  Positioned(
                    top: 2,
                    left: 3,
                    child: _todayBadge(
                      '${widget.todayPraise}',
                      theme.semantic.praise,
                      theme,
                    ),
                  ),
                if (widget.todayCriticism > 0)
                  Positioned(
                    top: 2,
                    right: 3,
                    child: _todayBadge(
                      '${widget.todayCriticism}',
                      theme.semantic.criticize,
                      theme,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 读屏标签：姓名 + 选中状态 + 今日角标数。
  String _semanticLabel(bool selected) {
    final parts = <String>[
      widget.name,
      selected ? '已选中' : '未选中',
      if (widget.todayPraise > 0) '今日表扬 ${widget.todayPraise} 次',
      if (widget.todayCriticism > 0) '今日批评 ${widget.todayCriticism} 次',
    ];
    return parts.join('，');
  }

  /// 今日角标样式：圆角胶囊 + 白描边，字号随卡片字号缩放。
  Widget _todayBadge(String text, Color color, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      constraints: const BoxConstraints(minWidth: 16),
      decoration: BoxDecoration(
        color: color,
        borderRadius: AppRadius.field,
        // 修复（一致性）：描边与文字改用语义前景色 —— 此前写死白色，
        // 浅色主题下白描边几乎看不见、深色主题下也不是同一套视觉。
        border: Border.all(color: theme.semantic.onSemantic, width: 1),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: theme.semantic.onSemantic,
          fontSize: (widget.fontSize * 0.45).clamp(10.0, 15.0),
          fontWeight: FontWeight.bold,
          height: 1.2,
        ),
      ),
    );
  }
}
