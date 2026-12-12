/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.3.10
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

/// 窗口与显示器几何的**纯函数**实现（不碰插件、不碰 IO，可直接单测）。
///
/// 说明（D-116）：window_manager 0.7 / screen_retriever 0.4 起改用 nativeapi，
/// 显示器只剩 `workArea` 一个矩形（旧版的 `visiblePosition` + `visibleSize`），
/// 因此这里统一以"工作区矩形列表"为输入。原实现里的两段逻辑原样搬到这里：
///  1. [clampSizeToAreas]：最小窗口尺寸不允许超过目标屏工作区（否则窗口底部
///     内容不可达，高缩放的小屏尤其明显）；
///  2. [clampBoundsToAreas]：恢复记忆窗口时把矩形夹回可见区（显示器被拔掉、
///     分辨率变小后，旧坐标可能完全在屏外）。
library;

import 'package:flutter/painting.dart';

/// 至少要有这么多逻辑像素落在某块屏内，才算"窗口可见"。
const double kMinVisibleWidth = 100;
const double kMinVisibleHeight = 50;

/// 窗口完全落在屏外时，退回主屏左上角内侧的偏移。
const double kOffscreenFallbackInset = 40;

/// 把 [size] 夹到 [areas]（各显示器工作区）中的一块：优先取包含 [anchor]
/// （窗口左上角）的屏，取不到时取**面积最小**的屏 —— 下限只要不超最小屏，
/// 换到任何屏都不会露出屏外。
///
/// [areas] 为空（插件不可用/启动早期）时退回 [fallbackArea]（主屏工作区）；
/// 两者都拿不到时原样返回，避免把窗口缩成 0。
Size clampSizeToAreas(
  Size size,
  List<Rect> areas, {
  Offset? anchor,
  Rect? fallbackArea,
}) {
  final Rect target;
  if (areas.isEmpty) {
    final fallback = fallbackArea;
    if (fallback == null) return size;
    target = fallback;
  } else if (anchor != null) {
    target = areaForAnchor(areas, anchor);
  } else {
    target = smallestArea(areas);
  }
  return Size(
    size.width > target.width ? target.width : size.width,
    size.height > target.height ? target.height : size.height,
  );
}

/// 取包含 [anchor] 的工作区；没有一块包含它时退回面积最小的那块。
Rect areaForAnchor(List<Rect> areas, Offset anchor) {
  for (final rect in areas) {
    if (rect.contains(anchor)) return rect;
  }
  return smallestArea(areas);
}

/// 面积最小的工作区（并列时取靠前的），用于"不超最小屏"的下限钳制。
Rect smallestArea(List<Rect> areas) {
  var target = areas.first;
  for (final rect in areas.skip(1)) {
    if (rect.width * rect.height <= target.width * target.height) {
      target = rect;
    }
  }
  return target;
}

/// 把窗口矩形 [bounds] 夹回"所有显示器工作区"内。
///
/// 规则与原实现一致：
///  - 只要有任何一块屏与窗口的重叠达到 [kMinVisibleWidth]×[kMinVisibleHeight]，
///    就认为窗口"看得见"，此时夹到**重叠面积最大**的那块屏（换到小屏/高缩放后
///    窗口可能比工作区还大，先缩到工作区大小，再把左上角推进屏内）；
///  - 否则窗口完全在屏外：退回 [primaryArea]（取不到时用第一块屏）左上角
///    内侧 [kOffscreenFallbackInset]，尺寸仍不超该屏。
///
/// [areas] 为空时原样返回（插件不可用/平台异常，不影响启动）。
Rect clampBoundsToAreas(
  Rect bounds,
  List<Rect> areas, {
  Rect? primaryArea,
}) {
  if (areas.isEmpty) return bounds;
  final visibleEnough = areas.any((rect) {
    final overlap = rect.intersect(bounds);
    return overlap.width >= kMinVisibleWidth &&
        overlap.height >= kMinVisibleHeight;
  });
  if (visibleEnough) {
    var target = areas.first;
    var bestArea = 0.0;
    for (final rect in areas) {
      final overlap = rect.intersect(bounds);
      final area = overlap.width * overlap.height;
      if (area > bestArea) {
        bestArea = area;
        target = rect;
      }
    }
    final width = bounds.width > target.width ? target.width : bounds.width;
    final height = bounds.height > target.height ? target.height : bounds.height;
    final left = bounds.left.clamp(target.left, target.right - width).toDouble();
    final top = bounds.top.clamp(target.top, target.bottom - height).toDouble();
    return Rect.fromLTWH(left, top, width, height);
  }
  final primary = primaryArea ?? areas.first;
  return Rect.fromLTWH(
    primary.left + kOffscreenFallbackInset,
    primary.top + kOffscreenFallbackInset,
    bounds.width > primary.width ? primary.width : bounds.width,
    bounds.height > primary.height ? primary.height : bounds.height,
  );
}