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

/// 桌面宿主：把窗口（window_manager 0.7）、托盘（tray_manager 0.9）、显示器
/// （screen_retriever 0.4）三组原生能力收在一个窄接口后面。
///
/// 为什么要这层（D-116）：
///  1. 三个包从 0.6/0.7 起改由 nativeapi（FFI）实现，旧的全局单例
///     `windowManager` / `trayManager` / `ScreenRetriever.instance` 只保留在各自的
///     `legacy.dart` 里且全部 @Deprecated —— 继续用会让 `flutter analyze` 不再
///     "No issues found"，所以必须迁到新 API。新 API 是**同步**的、事件挂在
///     `Window` / `TrayIcon` 对象上，和旧 API 的形状完全不同。
///  2. 单元测试原先靠 mock 插件 MethodChannel（`window_manager` / `tray_manager`）
///     断言调用顺序；FFI 实现没有通道可 mock，改成替换本接口的实现即可（见
///     `test/support/fake_desktop_host.dart`）。
///
/// 约定：本层只做"最小语义映射"，不含业务判断（关闭后做什么、是否进悬浮球等
/// 都由 [DesktopService] 决定）。
library;

// nativeapi 的 Image（托盘图标）与 Flutter 的 Image widget 同名，这里只取前者。
import 'package:material_ui/material_ui.dart' hide Image;
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../utils/boot_trace.dart';

/// 宿主向业务层回调的原生事件。
///
/// 命名与旧 `WindowListener` / `TrayListener` 的语义一一对应，便于对照：
///  - [onWindowCloseRequested] ← `onWindowClose`（是否真正拦截由
///    [DesktopHost.setPreventClose] 决定）；
///  - [onWindowResized] ← `onWindowResized`；
///  - [onWindowMinimized] ← `onWindowMinimize`；
///  - [onWindowShown] ← 旧 `onWindowEvent('show')`（原生侧把主窗口显示出来，
///    例如二次启动唤起已有窗口）；
///  - [onTrayIconClicked] ← `onTrayIconMouseDown`；
///  - [onTrayMenuClicked] ← `onTrayMenuItemClick`（以菜单项的 key 区分）。
abstract interface class DesktopHostEvents {
  void onWindowCloseRequested();

  void onWindowResized();

  void onWindowMinimized();

  void onWindowShown();

  void onTrayIconClicked();

  void onTrayMenuClicked(String key);
}

/// 托盘菜单的一项。[key] 为 null 表示分隔线。
class TrayMenuEntry {
  const TrayMenuEntry({required this.key, required this.label})
    : isSeparator = false;

  const TrayMenuEntry.separator() : key = null, label = '', isSeparator = true;

  final String? key;
  final String label;
  final bool isSeparator;
}

/// 桌面能力窄接口（生产实现见 [NativeDesktopHost]，测试实现见 fake）。
///
/// 全部方法都是同步的：nativeapi 的后端调用本身不返回 Future。窗口/托盘对象
/// 在首次访问时惰性绑定，因此 [attach] 之前调用几何读取也是安全的（会抛
/// `StateError`，调用方按"取不到"处理）。
abstract interface class DesktopHost {
  /// 绑定当前主窗口并注册事件回调。必须在任何窗口操作之前调用一次。
  void attach(DesktopHostEvents events);

  /// 摘掉监听器并释放托盘资源（退出流程与单测复位用）。
  void detach();

  // -------------------- 窗口 --------------------

  Size get windowSize;

  Rect get windowBounds;

  Offset get windowPosition;

  bool get isMaximized;

  bool get isMinimized;

  /// 窗口当前是否可见（审计 K-L-04：`hide()` 无返回值，只能回读状态确认）。
  bool get isVisible;

  bool get isFullScreen;

  void setMinimumSize(Size size);

  void setSize(Size size);

  void setBounds(Rect bounds);

  void maximize();

  void restore();

  void minimize();

  void show();

  void hide();

  void focus();

  /// 关闭窗口；返回 false 表示原生拒绝或窗口已销毁（审计 K-L-07）。
  bool close();

  /// 是否拦截关闭请求（true 时原生不再销毁窗口，改为回调
  /// [DesktopHostEvents.onWindowCloseRequested]，由业务层决定退出还是最小化）。
  void setPreventClose(bool value);

  // -------------------- 显示器 --------------------

  /// 各显示器的工作区（逻辑像素，已是 Flutter 的 [Rect]）。
  List<Rect> displayWorkAreas();

  /// 主显示器工作区；取不到时返回 null。
  Rect? primaryWorkArea();

  // -------------------- 托盘 --------------------

  /// 创建托盘图标；失败返回 false（调用方降级为"没有托盘"）。
  bool createTray(String assetPath);

  void setTrayTooltip(String text);

  /// 重建托盘菜单（每次全量重建，与旧 `setContextMenu(Menu(items: …))` 一致）。
  void setTrayMenu(List<TrayMenuEntry> entries);

  /// 移除托盘图标与菜单。
  void disposeTray();
}

/// 基于 nativeapi 的生产实现。
///
/// 与旧 API 的行为差异（已记录在 D-116）：
///  - 不再有 `ensureInitialized`（nativeapi 直接操作已存在的原生窗口）；
///  - 关闭拦截改为在 [WindowCloseRequestedEvent] 上调用 `request.cancel()`；
///  - 托盘右键菜单由 [ContextMenuTrigger.rightClicked] 打开（旧
///    `popUpContextMenu(bringAppToFront: true)` 的 `bringAppToFront` 在新 API
///    中不存在，0.9.1 里被接受但忽略）；
///  - 原生"显示窗口"事件改为监听 [WindowOcclusionChangedEvent] 变为 visible。
class NativeDesktopHost implements DesktopHost {
  Window? _window;

  DesktopHostEvents? _events;

  ListenerId? _windowListener;

  TrayIcon? _tray;

  Menu? _menu;

  List<Menu> _retiredMenus = const [];

  Image? _trayImage;

  ListenerId? _trayListener;

  bool _preventClose = false;

  /// 审计 C-13：退役菜单最多保留的份数。
  ///
  /// 托盘菜单在球模式切换时重建，旧菜单不能立刻 dispose（原生菜单可能刚被
  /// 点击、事件还在队列里），但**只增不减**会一直占着原生句柄。
  @visibleForTesting
  static const int maxRetiredMenus = 8;

  /// 审计 C-13：窗口尺寸/坐标的合法上限（像素）。1e7 已远超任何真实显示器，
  /// 出现这种值只可能是调用方算错了（例如除零后拿到 1e300）。
  @visibleForTesting
  static const double maxWindowExtent = 1e7;

  /// 审计 C-13：`setSize` 的入参校验。
  ///
  /// 非有限值（NaN/Infinity）、非正数、超大值一律判非法 —— 直接交给窗口
  /// 管理器时，有的平台会抛原生异常，有的会把窗口设成 0x0 再也调不回来。
  @visibleForTesting
  static bool isValidWindowSize(Size size) =>
      _isValidExtent(size.width) && _isValidExtent(size.height);

  /// 审计 C-13：`setBounds` 的入参校验 —— 宽高同 [isValidWindowSize]，
  /// 左右/上坐标取绝对值后也不能超过上限（否则窗口会被甩到屏幕外）。
  @visibleForTesting
  static bool isValidWindowBounds(Rect bounds) =>
      isValidWindowSize(bounds.size) &&
      bounds.left.abs() <= maxWindowExtent &&
      bounds.top.abs() <= maxWindowExtent;

  static bool _isValidExtent(double value) =>
      value.isFinite && value > 0 && value <= maxWindowExtent;

  /// 审计 C-13：把 [menu] 收进退役列表，并裁剪到 [maxRetiredMenus] 条；
  /// 溢出（最旧）的那些交给 [release] 立即释放。
  ///
  /// 抽成静态泛型方法是为了能在纯 Dart 测试里验证"只增不减"这个回归
  /// （真实 [Menu] 需要原生环境才能构造）。
  @visibleForTesting
  static void retainRetiredMenu<T>(
    List<T> retired,
    T menu,
    void Function(T) release,
  ) {
    retired.add(menu);
    while (retired.length > maxRetiredMenus) {
      release(retired.removeAt(0));
    }
  }

  Window get _w {
    final cached = _window;
    if (cached != null) return cached;
    final window = WindowManager.instance.getCurrent();
    if (window == null) {
      throw StateError('主窗口尚未创建，无法执行窗口操作');
    }
    _window = window;
    return window;
  }

  @override
  void attach(DesktopHostEvents events) {
    _events = events;
    if (_windowListener != null) return;
    _windowListener = _w.addListener(_onWindowEvent);
  }

  @override
  void detach() {
    final listener = _windowListener;
    if (listener != null) {
      _window?.removeListener(listener);
      _windowListener = null;
    }
    disposeTray();
    _events = null;
    _window = null;
  }

  void _onWindowEvent(WindowEvent event) {
    final events = _events;
    if (events == null) return;
    switch (event) {
      case WindowCloseRequestedEvent():
        if (!_preventClose) return;
        event.request.cancel();
        events.onWindowCloseRequested();
      case WindowResizedEvent():
        events.onWindowResized();
      case WindowMinimizedEvent():
        events.onWindowMinimized();
      case WindowOcclusionChangedEvent(:final occlusionState):
        // nativeapi 没有"show"事件；窗口从隐藏变为可见时系统会给出遮挡状态
        // 变化（visible），用它对应旧 `onWindowEvent('show')`。
        if (occlusionState == WindowOcclusionState.visible) {
          events.onWindowShown();
        }
      default:
        break;
    }
  }

  @override
  Size get windowSize => _w.size.toSize();

  @override
  Rect get windowBounds => _w.bounds.toRect();

  @override
  Offset get windowPosition => _w.position.toOffset();

  @override
  bool get isMaximized => _w.isMaximized;

  @override
  bool get isMinimized => _w.isMinimized;

  @override
  bool get isVisible => _w.isVisible;

  @override
  bool get isFullScreen => _w.isFullScreen;

  @override
  void setMinimumSize(Size size) => _w.minimumSize = size.toNative();

  @override
  void setSize(Size size) {
    // 审计 C-13：width/height <= 0、NaN/Infinity、超大值都不交给原生 ——
    // 部分平台上这会抛原生异常，或把窗口设成 0x0 再也调不回来。
    // 签名与返回值保持不变（仍是 void），调用方无需感知。
    if (!isValidWindowSize(size)) {
      debugPrint('忽略非法的窗口尺寸：$size');
      return;
    }
    _w.setSize(size.toNative(), false);
  }

  @override
  void setBounds(Rect bounds) {
    // 审计 C-13：坐标/宽高非法时直接返回，不触发任何原生调用。
    if (!isValidWindowBounds(bounds)) {
      debugPrint('忽略非法的窗口位置：$bounds');
      return;
    }
    _w.bounds = bounds.toNative();
  }

  @override
  void maximize() => _w.maximize();

  @override
  void restore() => _w.restore();

  @override
  void minimize() => _w.minimize();

  @override
  void show() => _w.show();

  @override
  void hide() => _w.hide();

  @override
  void focus() => _w.focus();

  @override
  @override
  bool close() => _w.close();

  @override
  void setPreventClose(bool value) => _preventClose = value;

  @override
  List<Rect> displayWorkAreas() {
    return [
      for (final display in DisplayManager.instance.getAll())
        display.workArea.toRect(),
    ];
  }

  @override
  Rect? primaryWorkArea() {
    final primary = DisplayManager.instance.getPrimary();
    if (primary == null) return null;
    return primary.workArea.toRect();
  }

  @override
  bool createTray(String assetPath) {
    if (_tray != null) return true;
    final tray = TrayIcon.create();
    if (tray == null) {
      debugPrint('创建托盘图标失败：系统未返回托盘句柄');
      return false;
    }
    final image = ImageAsset.fromAsset(assetPath);
    if (image == null) {
      debugPrint('创建托盘图标失败：无法加载图标资源 $assetPath');
      tray.dispose();
      return false;
    }
    try {
      tray.icon = image;
      tray.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      // nativeapi 的托盘默认处于隐藏态（native 侧 visible_ = false，
      // Register() 用 NIS_HIDDEN 注册），不调 setVisible(true) 的话图标
      // 永远不显示 —— 这是从 tray_manager 0.5 迁移到 FFI API 时漏掉的一步。
      // 症状：托盘里没有图标，默认的"关闭时最小化到托盘"因此拒绝执行。
      if (!tray.setVisible(true)) {
        debugPrint('创建托盘图标失败：图标无法显示（Shell 未接受注册）');
        BootTrace.step('托盘 setVisible 返回 false');
        tray.dispose();
        return false;
      }
      BootTrace.step('托盘已注册 visible=${tray.isVisible()}');
      _trayListener = tray.addListener(_onTrayEvent);
      _tray = tray;
      _trayImage = image;
      return true;
    } on Object catch (e) {
      debugPrint('创建托盘图标失败：$e');
      tray.dispose();
      return false;
    }
  }

  void _onTrayEvent(TrayIconEvent event) {
    final events = _events;
    if (events == null) return;
    switch (event) {
      case TrayIconClickedEvent():
        events.onTrayIconClicked();
      case TrayIconRightClickedEvent():
        // 右键菜单由 ContextMenuTrigger.rightClicked 打开（见 createTray）。
        break;
      default:
        break;
    }
  }

  @override
  void setTrayTooltip(String text) {
    _tray?.setTooltip(text);
  }

  @override
  void setTrayMenu(List<TrayMenuEntry> entries) {
    final tray = _tray;
    if (tray == null) return;
    final menu = Menu.create();
    if (menu == null) return;
    for (final entry in entries) {
      if (entry.isSeparator) {
        menu.addSeparator();
        continue;
      }
      final key = entry.key;
      if (key == null) continue;
      final item = MenuItem.createWithLabelAndType(
        entry.label,
        MenuItemType.normal,
      );
      if (item == null) continue;
      item.addListener((event) {
        if (event is MenuItemClickedEvent) {
          _events?.onTrayMenuClicked(key);
        }
      });
      menu.addItem(item);
    }
    tray.setContextMenu(menu);
    final retired = _menu;
    if (retired != null) {
      // 审计 C-13：不立刻 dispose 这一份（原生菜单可能刚被点击、事件还在队列
      // 里），但也**不能只增不减** —— 此前每切一次悬浮球模式就永久多留一个
      // 原生菜单。现在只保留最近 [maxRetiredMenus] 条，更早的立即释放。
      final retiredMenus = List<Menu>.of(_retiredMenus);
      retainRetiredMenu<Menu>(retiredMenus, retired, (menu) => menu.dispose());
      _retiredMenus = retiredMenus;
    }
    _menu = menu;
  }

  @override
  void disposeTray() {
    final tray = _tray;
    final listener = _trayListener;
    if (tray != null && listener != null) {
      tray.removeListener(listener);
    }
    _trayListener = null;
    tray?.setContextMenu(null);
    tray?.dispose();
    _tray = null;
    for (final menu in [..._retiredMenus, ?_menu]) {
      menu.dispose();
    }
    _retiredMenus = const [];
    _menu = null;
    _trayImage?.dispose();
    _trayImage = null;
  }
}