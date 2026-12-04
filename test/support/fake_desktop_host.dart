/*
 * 班级管理系统 - Class Management System
 * 作者 (Author): WXBDHDMZL
 * 版权 (Copyright): © 2026 WXBDHDMZL
 * 许可证 (License): AGPL-3.0-only
 * 版本 (Version): V5.1.1
 * 创建日期 (Created): 2026-11-29
 *
 * 本软件以 GNU Affero General Public License v3.0 only（AGPL-3.0-only）发布。
 * 你可以依据该许可证使用、修改和再分发本软件；完整条款见根目录 LICENSE.txt。
 */

// 桌面宿主的测试替身（D-116）。
//
// 为什么不再 mock 通道：window_manager 0.7 / tray_manager 0.9 / screen_retriever
// 0.4 改由 nativeapi（FFI）实现，`window_manager` / `tray_manager` 两个
// MethodChannel 已经不存在，原先 `setMockMethodCallHandler` 的做法只会静默失效
// （断言全部落空）。现在改为替换 [DesktopHost] 实现：业务代码照常走真实流程，
// 断言落在"该不该发生某个原生动作、参数是什么、先后顺序如何"上。
//
// 记录名沿用旧插件通道的词汇（setIcon → createTray 之外基本同名），因为
// [DesktopHost] 的每个方法就是旧调用的一对一替代；这样断言读起来仍然是
// "有没有调这个原生动作"，与迁移前的测试语义一一对应。

import 'package:material_ui/material_ui.dart';

import 'package:class_management_system/services/desktop_host.dart';

/// 一次宿主调用（方法名 + 参数），形状与旧 `MethodCall` 对齐，便于断言直接读
/// `call.arguments['width']`。
class FakeHostCall {
  const FakeHostCall(this.method, [this.arguments = const <String, Object?>{}]);

  final String method;

  /// 调用参数（与旧 MethodCall.arguments 对齐，便于断言直接读字段）。
  final Map<String, Object?> arguments;

  @override
  String toString() => 'FakeHostCall($method, $arguments)';
}

/// 单个方向（窗口 / 托盘）的调用流水。
class FakeHostLog {
  final List<FakeHostCall> calls = <FakeHostCall>[];

  bool has(String method) => calls.any((call) => call.method == method);

  int count(String method) => calls.where((call) => call.method == method).length;

  FakeHostCall? last(String method) {
    final matched = calls.where((call) => call.method == method).toList();
    return matched.isEmpty ? null : matched.last;
  }

  List<String> get methods => calls.map((call) => call.method).toList();

  void clear() => calls.clear();
}

/// 记录并模拟一台"桌面环境"的 [DesktopHost]。
///
/// 默认是一台 1920×1080 的单显示器、1280×720 窗口、托盘可用：
/// 绝大多数用例只需要断言调用，不必关心环境本身。
class FakeDesktopHost implements DesktopHost {
  FakeDesktopHost({
    Size size = const Size(1280, 720),
    Rect? bounds,
    List<Rect>? areas,
  }) : _size = size,
       _bounds = bounds ?? Rect.fromLTWH(100, 50, size.width, size.height) {
    this.areas = areas ?? const <Rect>[Rect.fromLTWH(0, 0, 1920, 1080)];
    primaryArea = this.areas.isEmpty ? null : this.areas.first;
  }

  /// 窗口侧的调用流水（attach / setPreventClose / show / close …）。
  final FakeHostLog window = FakeHostLog();

  /// 托盘侧的调用流水（createTray / setTrayTooltip / setTrayMenu / disposeTray）。
  final FakeHostLog tray = FakeHostLog();

  /// 跨方向的总调用顺序，元素形如 `window:setPreventClose`。
  final List<String> sequence = <String>[];

  /// 可选的实时回调（部分用例需要边跑边观察顺序）。
  void Function(String channel, String method)? onRecord;

  Size _size;
  Rect _bounds;

  @override
  bool isMaximized = false;

  @override
  bool isMinimized = false;

  /// 窗口可见性；[hide] 默认会把它置 false，`hideWorks=false` 时模拟
  /// “调了 hide 但窗口其实没隐藏”（审计 K-L-04 的假成功）。
  @override
  bool isVisible = true;

  /// false 时 [hide] 不改变 [isVisible]，用于复现"隐藏失败"。
  bool hideWorks = true;

  /// [close] 的返回值（审计 K-L-07）。
  bool closeResult = true;

  @override
  bool isFullScreen = false;

  /// 最后一次 [setPreventClose] 的值。
  bool preventClose = false;

  /// 托盘是否可用；false 时 [createTray] 返回 false（模拟托盘初始化失败）。
  bool trayWorks = true;

  /// true 时 [createTray] 抛异常（模拟插件在初始化阶段直接失败）。
  bool trayThrows = false;

  bool trayCreated = false;

  /// [disposeTray] 被调用的次数。
  int disposeCount = 0;

  /// [close] 是否抛错（模拟关窗失败）。
  bool closeThrows = false;

  /// [disposeTray] 是否抛错（模拟托盘不可用/已失效）。
  bool disposeThrows = false;

  /// 各显示器工作区 / 主显示器工作区。
  List<Rect> areas = const <Rect>[];

  Rect? primaryArea;

  DesktopHostEvents? events;

  int attachCount = 0;
  int detachCount = 0;

  final List<Size> minimumSizes = <Size>[];
  final List<Size> sizes = <Size>[];
  final List<Rect> boundsCalls = <Rect>[];
  final List<List<TrayMenuEntry>> menus = <List<TrayMenuEntry>>[];
  final List<String> tooltips = <String>[];

  /// 最近一次下发的托盘菜单文案（不含分隔线）。
  List<String> get menuLabels =>
      menus.isEmpty ? const <String>[] : _labels(menus.last);

  static List<String> _labels(List<TrayMenuEntry> entries) => [
    for (final entry in entries)
      if (!entry.isSeparator) entry.label,
  ];

  void _record(
    FakeHostLog log,
    String channel,
    String method, [
    Map<String, Object?>? arguments,
  ]) {
    log.calls.add(
      FakeHostCall(method, arguments ?? const <String, Object?>{}),
    );
    sequence.add('$channel:$method');
    onRecord?.call(channel, method);
  }

  /// 直接改窗口几何（模拟用户在原生侧拖动/缩放后的窗口状态）。
  void moveTo(Rect rect) {
    _bounds = rect;
    _size = rect.size;
  }

  // -------------------- 模拟原生事件 --------------------

  /// 原生关闭请求；只有拦截生效时才会回调业务层（与真实实现一致）。
  void simulateCloseRequest() {
    if (!preventClose) return;
    events?.onWindowCloseRequested();
  }

  void simulateResized(Size size) {
    _size = size;
    _bounds = Rect.fromLTWH(_bounds.left, _bounds.top, size.width, size.height);
    events?.onWindowResized();
  }

  void simulateMinimized() {
    isMinimized = true;
    events?.onWindowMinimized();
  }

  /// 窗口从隐藏变为可见（旧 `onWindowEvent('show')`）。
  void simulateShown() => events?.onWindowShown();

  void clickTray() => events?.onTrayIconClicked();

  void clickTrayMenu(String key) => events?.onTrayMenuClicked(key);

  // -------------------- DesktopHost --------------------

  @override
  void attach(DesktopHostEvents events) {
    attachCount++;
    this.events = events;
    _record(window, 'window', 'attach');
  }

  @override
  void detach() {
    detachCount++;
    events = null;
    _record(window, 'window', 'detach');
  }

  @override
  Size get windowSize => _size;

  @override
  Rect get windowBounds => _bounds;

  @override
  Offset get windowPosition => Offset(_bounds.left, _bounds.top);

  @override
  void setMinimumSize(Size size) {
    minimumSizes.add(size);
    _record(window, 'window', 'setMinimumSize', {
      'width': size.width,
      'height': size.height,
    });
  }

  @override
  void setSize(Size size) {
    sizes.add(size);
    _size = size;
    _bounds = Rect.fromLTWH(_bounds.left, _bounds.top, size.width, size.height);
    _record(window, 'window', 'setSize', {
      'width': size.width,
      'height': size.height,
    });
  }

  @override
  void setBounds(Rect bounds) {
    boundsCalls.add(bounds);
    _bounds = bounds;
    _size = bounds.size;
    _record(window, 'window', 'setBounds', {
      'x': bounds.left,
      'y': bounds.top,
      'width': bounds.width,
      'height': bounds.height,
    });
  }

  @override
  void maximize() {
    isMaximized = true;
    _record(window, 'window', 'maximize');
  }

  @override
  void restore() {
    isMaximized = false;
    isMinimized = false;
    _record(window, 'window', 'restore');
  }

  @override
  void minimize() {
    isMinimized = true;
    _record(window, 'window', 'minimize');
  }

  @override
  void show() {
    _record(window, 'window', 'show');
    isVisible = true;
  }

  @override
  void hide() {
    _record(window, 'window', 'hide');
    if (hideWorks) isVisible = false;
  }

  @override
  void focus() => _record(window, 'window', 'focus');

  @override
  bool close() {
    _record(window, 'window', 'close');
    if (closeThrows) {
      throw StateError('模拟关窗失败');
    }
    return closeResult;
  }

  @override
  void setPreventClose(bool value) {
    preventClose = value;
    _record(window, 'window', 'setPreventClose', {'isPreventClose': value});
  }

  @override
  List<Rect> displayWorkAreas() => areas;

  @override
  Rect? primaryWorkArea() => primaryArea;

  @override
  bool createTray(String assetPath) {
    _record(tray, 'tray', 'createTray', {'asset': assetPath});
    if (trayThrows) throw StateError('模拟托盘创建异常');
    if (!trayWorks) return false;
    trayCreated = true;
    return true;
  }

  @override
  void setTrayTooltip(String text) {
    tooltips.add(text);
    _record(tray, 'tray', 'setTrayTooltip', {'toolTip': text});
  }

  @override
  void setTrayMenu(List<TrayMenuEntry> entries) {
    menus.add(List<TrayMenuEntry>.unmodifiable(entries));
    _record(tray, 'tray', 'setTrayMenu', {
      'items': [
        for (final entry in entries)
          entry.isSeparator
              ? <String, Object?>{'separator': true}
              : <String, Object?>{'key': entry.key, 'label': entry.label},
      ],
    });
  }

  @override
  void disposeTray() {
    disposeCount++;
    trayCreated = false;
    _record(tray, 'tray', 'disposeTray');
    if (disposeThrows) {
      throw StateError('模拟托盘不可用');
    }
  }
}