#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include <exception>
#include <optional>
#include <string>
#include <utility>

#include "crash_diag.h"
#include "dark_mode.h"
#include "flutter/generated_plugin_registrant.h"

namespace {

/// 从 EncodableValue 读整数（Dart 端可能编码为 32 位或 64 位整数）。
int ToInt(const flutter::EncodableValue& value, int fallback) {
  if (const int32_t* int32_value = std::get_if<int32_t>(&value)) {
    return *int32_value;
  }
  if (const int64_t* int64_value = std::get_if<int64_t>(&value)) {
    return static_cast<int>(*int64_value);
  }
  return fallback;
}

/// 从 EncodableValue 读浮点数（Dart 端通常编码为 double）。
double ToDouble(const flutter::EncodableValue& value, double fallback) {
  if (const double* double_value = std::get_if<double>(&value)) {
    return *double_value;
  }
  if (const int32_t* int_value = std::get_if<int32_t>(&value)) {
    return static_cast<double>(*int_value);
  }
  if (const int64_t* int64_value = std::get_if<int64_t>(&value)) {
    return static_cast<double>(*int64_value);
  }
  return fallback;
}

// 取消 DWM 隐形的兜底定时器：即使下一帧回调因异常没有触发，
// 也不能让主窗口永久不可见。
constexpr UINT_PTR kUncloakTimerId = 0x51;

void SetWindowCloaked(HWND window, bool cloaked) {
  const BOOL value = cloaked ? TRUE : FALSE;
  ::DwmSetWindowAttribute(window, DWMWA_CLOAK, &value, sizeof(value));
}

void UncloakWindow(HWND window) {
  SetWindowCloaked(window, false);
  ::KillTimer(window, kUncloakTimerId);
}

// 审计 C-03：平台通道的 InvokeMethod 会同步进入 Dart 侧；Dart 回调里抛出的
// 异常会沿着调用栈一路穿到 noexcept 的窗口过程，最后 std::terminate → abort
// （用户现场的 0xc0000409）。这五处调用统一改走这个包装：只记日志，不改语义。
void InvokeChannelSafely(
    flutter::MethodChannel<flutter::EncodableValue>* channel,
    const char* method,
    std::unique_ptr<flutter::EncodableValue> arguments) {
  if (channel == nullptr) {
    return;
  }
  try {
    channel->InvokeMethod(method, std::move(arguments));
  } catch (const std::exception& error) {
    crash_diag::LogCaught("invoke_method", error.what());
  } catch (...) {
    crash_diag::LogCaught("invoke_method", "unknown");
  }
}

/// 悬浮球图标路径：位于 Flutter 资源目录，随安装包一起分发。
std::wstring BallImagePath() {
  // 动态扩展缓冲区，避免安装路径超过 MAX_PATH 时路径被截断。
  std::wstring path(MAX_PATH, L'\0');
  DWORD length = ::GetModuleFileNameW(
      nullptr, path.data(), static_cast<DWORD>(path.size()));
  // 审计 C-23：旧条件 length == path.size() 只覆盖"缓冲区不够时返回容量"这一种
  // 截断约定；若系统按"最多写容量-1 个字符"返回，length == 容量-1 也不代表取全，
  // 就会漏判并把安装路径截断。这里把返回值四舍五入后再比较，容忍"结束符/进位"
  // 造成的 1 个字符差异：只要返回值离容量不超过 1，就认为可能被截断，继续扩缓冲。
  // （不能写成 path.size() != 四舍五入结果 —— 返回值天然小于容量时那样会死循环。）
  auto needs_larger_buffer = [](DWORD returned, size_t capacity) {
    const size_t want =
        static_cast<size_t>(static_cast<double>(returned) + 0.5);
    return want + 1 >= capacity;
  };
  while (needs_larger_buffer(length, path.size())) {
    path.resize(path.size() * 2);
    length = ::GetModuleFileNameW(
        nullptr, path.data(), static_cast<DWORD>(path.size()));
  }
  path.resize(length);
  const size_t slash = path.find_last_of(L"\\/");
  const std::wstring directory =
      slash == std::wstring::npos ? path : path.substr(0, slash);
  return directory + L"\\data\\flutter_assets\\assets\\icons\\ball.png";
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::ShowMainWindowWithoutFlash() {
  HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }

  const bool minimized = ::IsIconic(window) != FALSE;
  const bool hidden = ::IsWindowVisible(window) == FALSE;
  if (!minimized && !hidden) {
    ::SetForegroundWindow(window);
    return;
  }

  // 最小化/隐藏窗口的恢复会立刻露出一块尚未提交 Flutter 帧的客户区，
  // 在部分显卡/缩放下表现为闪一下白底。先用 DWM 把窗口整体隐形，
  // 恢复并强制调度下一帧，帧就绪后再取消隐形。
  SetWindowCloaked(window, true);
  if (minimized) {
    ::ShowWindow(window, SW_RESTORE);
  }
  ::ShowWindow(window, SW_SHOW);
  ::SetForegroundWindow(window);
  ::SetTimer(window, kUncloakTimerId, 400, nullptr);

  if (flutter_controller_ != nullptr && flutter_controller_->engine() != nullptr) {
    flutter_controller_->engine()->SetNextFrameCallback([window]() {
      UncloakWindow(window);
      ::SetForegroundWindow(window);
    });
    flutter_controller_->ForceRedraw();
  } else {
    UncloakWindow(window);
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // 审计 C-01：启动阶段打点，用来定位"死在哪一步"。
  crash_diag::Mark("on_create_begin");

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 悬浮球控制通道：Dart 侧控制显隐，原生侧回传单击与拖动结束事件。
  ball_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "class_management_system/ball",
          &flutter::StandardMethodCodec::GetInstance());
  ball_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "showBall") {
          int x = -1;
          int y = -1;
          if (const auto* arguments =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto x_iterator =
                arguments->find(flutter::EncodableValue("x"));
            if (x_iterator != arguments->end()) {
              x = ToInt(x_iterator->second, -1);
            }
            const auto y_iterator =
                arguments->find(flutter::EncodableValue("y"));
            if (y_iterator != arguments->end()) {
              y = ToInt(y_iterator->second, -1);
            }
          }
          // 修复（审计 P2-52）：球窗口创建失败时返回错误 —— 让 Dart 侧走
          // "恢复主窗口"的回退，而不是静默成功（主窗被藏、球不存在）。
          if (!ball_window_.Show(x, y)) {
            result->Error("ball-unavailable", "悬浮球窗口创建失败");
            return;
          }
          result->Success();
          return;
        }
        if (call.method_name() == "showMainWindow") {
          ShowMainWindowWithoutFlash();
          result->Success();
          return;
        }
        if (call.method_name() == "hideBall") {
          if (!ball_window_.Hide()) {
            result->Error("ball-hide-failed", "悬浮球隐藏未生效");
            return;
          }
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (call.method_name() == "setBallStyle") {
          // 悬浮球外观：opacity 为整球不透明度。
          double opacity = 0.88;
          if (const auto* arguments =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto opacity_iterator =
                arguments->find(flutter::EncodableValue("opacity"));
            if (opacity_iterator != arguments->end()) {
              if (const double* value =
                      std::get_if<double>(&opacity_iterator->second)) {
                opacity = *value;
              } else if (const int32_t* int_value =
                             std::get_if<int32_t>(&opacity_iterator->second)) {
                opacity = static_cast<double>(*int_value);
              }
            }
          }
          ball_window_.SetOpacity(opacity);
          result->Success();
          return;
        }
        if (call.method_name() == "setBallMenuState") {
          // 右键菜单的轻量状态：不透明度、托盘可用、今日摘要与悬浮球行为。
          BallWindow::BallMenuState state;
          if (const auto* arguments =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto opacity_iterator =
                arguments->find(flutter::EncodableValue("opacity"));
            if (opacity_iterator != arguments->end()) {
              state.opacity = ToDouble(opacity_iterator->second, 0.88);
            }
            const auto tray_iterator =
                arguments->find(flutter::EncodableValue("trayReady"));
            if (tray_iterator != arguments->end()) {
              if (const bool* tray_ready =
                      std::get_if<bool>(&tray_iterator->second)) {
                state.tray_ready = *tray_ready;
              }
            }
            const auto praise_iterator =
                arguments->find(flutter::EncodableValue("todayPraise"));
            if (praise_iterator != arguments->end()) {
              state.today_praise = ToInt(praise_iterator->second, 0);
            }
            const auto criticize_iterator =
                arguments->find(flutter::EncodableValue("todayCriticize"));
            if (criticize_iterator != arguments->end()) {
              state.today_criticize = ToInt(criticize_iterator->second, 0);
            }
            const auto lock_iterator =
                arguments->find(flutter::EncodableValue("positionLocked"));
            if (lock_iterator != arguments->end()) {
              if (const bool* locked =
                      std::get_if<bool>(&lock_iterator->second)) {
                state.position_locked = *locked;
              }
            }
            const auto praise_enabled_iterator =
                arguments->find(flutter::EncodableValue("praiseEnabled"));
            if (praise_enabled_iterator != arguments->end()) {
              if (const bool* enabled =
                      std::get_if<bool>(&praise_enabled_iterator->second)) {
                state.praise_enabled = *enabled;
              }
            }
            const auto criticize_enabled_iterator =
                arguments->find(flutter::EncodableValue("criticismEnabled"));
            if (criticize_enabled_iterator != arguments->end()) {
              if (const bool* enabled =
                      std::get_if<bool>(&criticize_enabled_iterator->second)) {
                state.criticize_enabled = *enabled;
              }
            }
          }
          ball_window_.SetMenuState(state);
          result->Success();
          return;
        }
        if (call.method_name() == "setDarkMode") {
          const bool* is_dark = std::get_if<bool>(call.arguments());
          if (is_dark == nullptr) {
            result->Error("invalid_argument", "需要一个布尔参数");
            return;
          }
          dark_mode::ApplyPreferredAppMode(*is_dark);
          dark_mode::ApplyToWindow(GetHandle(), *is_dark);
          // 修复（审计 P2-55）：记录应用主题 —— 系统强调色变化时标题栏
          // 跟随应用主题，而不是被注册表里的系统偏好覆盖。
          Win32Window::SetAppDarkModeOverride(*is_dark);
          ball_window_.SetDarkMode(*is_dark);
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  // 创建悬浮球窗口（默认隐藏，等 Dart 侧通知再显示）。
  if (ball_window_.Create(BallImagePath())) {
    ball_window_.on_click = [this]() {
      // 审计 C-03：改走带异常边界的包装（原来是直连 InvokeMethod）。
      InvokeChannelSafely(ball_channel_.get(), "onBallClicked",
                          std::make_unique<flutter::EncodableValue>());
    };
    ball_window_.on_moved = [this](int x, int y) {
      if (ball_channel_) {
        flutter::EncodableMap arguments = {
            {flutter::EncodableValue("x"), flutter::EncodableValue(x)},
            {flutter::EncodableValue("y"), flutter::EncodableValue(y)}};
        // 审计 C-03：改走带异常边界的包装。
        InvokeChannelSafely(
            ball_channel_.get(), "onBallMoved",
            std::make_unique<flutter::EncodableValue>(arguments));
      }
    };
    ball_window_.on_menu_command = [this](BallWindow::BallMenuCommand command) {
      if (!ball_channel_) {
        return;
      }
      std::string action;
      double value = 0.0;
      bool has_value = false;
      switch (command) {
        case BallWindow::BallMenuCommand::kOpen:
          action = "open";
          break;
        case BallWindow::BallMenuCommand::kQuickPraise:
          action = "quickPraise";
          break;
        case BallWindow::BallMenuCommand::kQuickCriticize:
          action = "quickCriticize";
          break;
        case BallWindow::BallMenuCommand::kTodayRecords:
          action = "todayRecords";
          break;
        case BallWindow::BallMenuCommand::kHistory:
          action = "history";
          break;
        case BallWindow::BallMenuCommand::kStatistics:
          action = "statistics";
          break;
        case BallWindow::BallMenuCommand::kSettings:
          action = "settings";
          break;
        case BallWindow::BallMenuCommand::kHideToTray:
          action = "hideToTray";
          break;
        case BallWindow::BallMenuCommand::kExit:
          action = "exit";
          break;
        case BallWindow::BallMenuCommand::kTogglePositionLock:
          action = "togglePositionLock";
          break;
        default: {
          const int opacity_index =
              static_cast<int>(command) -
              static_cast<int>(BallWindow::BallMenuCommand::kOpacityBase);
          if (opacity_index < 0 || opacity_index > 13) {
            return;
          }
          action = "setOpacity";
          value = 0.35 + opacity_index * 0.05;
          has_value = true;
          break;
        }
      }
      flutter::EncodableMap arguments = {
          {flutter::EncodableValue("action"), flutter::EncodableValue(action)}};
      if (has_value) {
        arguments[flutter::EncodableValue("value")] =
            flutter::EncodableValue(value);
      }
      // 审计 C-03：改走带异常边界的包装。
      InvokeChannelSafely(
          ball_channel_.get(), "onBallMenuCommand",
          std::make_unique<flutter::EncodableValue>(arguments));
    };
  } else {
    OutputDebugStringW(L"[FlutterWindow] 悬浮球窗口创建失败\n");
  }

  // 审计 C-04：这个回调可能在 OnCreate 之后很久才触发，捕获裸 this 一旦窗口
  // 已经析构就是悬垂指针 —— 在 noexcept 边界上等于直接 terminate（0xc0000409）。
  // 改为只捕获 HWND 与启动标志：回调里用句柄反查对象，查不到就安静返回。
  HWND frame_window = GetHandle();
  const bool frame_start_hidden = start_hidden_;
  flutter_controller_->engine()->SetNextFrameCallback(
      [frame_window, frame_start_hidden]() {
        // 审计 P1-26：--tray / --ball 启动时不显示主窗口（开机自启进托盘或悬浮球）。
        if (frame_start_hidden) {
          return;
        }
        Win32Window* window = Win32Window::GetThisFromHandle(frame_window);
        if (window == nullptr) {
          return;
        }
        // 审计 C-01：首帧真正显示窗口的时刻（"show_first_frame" 阶段，
        // 与 wWinMain 里的 "show" 区分：那是"窗口已就绪，等首帧"）。
        crash_diag::Mark("show_first_frame");
        window->Show();
      });

  // 会话结束通道（审计 A-11）：Dart 落盘完成后回 shutdownPrepared，
  // 这里 SetEvent 让 WM_QUERYENDSESSION 的短等待立刻结束。
  session_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "class_management_system/session",
          &flutter::StandardMethodCodec::GetInstance());
  session_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "shutdownPrepared") {
          if (shutdown_event_ != nullptr) {
            ::SetEvent(shutdown_event_);
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  // 审计 C-01：OnCreate 全部完成（控制器、悬浮球、两个通道与首帧回调都已就绪）。
  crash_diag::Mark("on_create_end");
  return true;
}

void FlutterWindow::OnDestroy() {
  // 通道依赖引擎的消息器，先于控制器释放。
  ball_channel_ = nullptr;
  session_channel_ = nullptr;
  if (shutdown_event_ != nullptr) {
    ::CloseHandle(shutdown_event_);
    shutdown_event_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 审计 C-02：窗口过程是 noexcept 的 C 回调，异常一旦逃出去就是
  // std::terminate → abort（用户现场的 0xc0000409）。这里统一兜住并记日志，
  // 然后按"未处理消息"交回基类，行为与改动前一致。
  try {
    return MessageHandlerImpl(hwnd, message, wparam, lparam);
  } catch (const std::exception& error) {
    crash_diag::LogCaught("wndproc", error.what());
  } catch (...) {
    crash_diag::LogCaught("wndproc", "unknown");
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

// 审计 C-02：原 MessageHandler 的主体原样搬到这里（缩进不变，便于对比审查），
// 由上面的 try/catch 统一兜住异常；各分支的返回值语义与改动前完全一致。
LRESULT
FlutterWindow::MessageHandlerImpl(HWND hwnd, UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) {
  // 兜底取消 cloak 必须优先于 Flutter 的消息处理，避免定时器被消费后
  // 主窗口一直保持隐形。
  if (message == WM_TIMER && wparam == kUncloakTimerId) {
    UncloakWindow(hwnd);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      // 修复（审计 P2-56）：广播消息可能先于控制器创建/后于销毁到达，补空值守卫。
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;

    case WM_QUERYENDSESSION: {
      // 审计 A-11：关机/注销时尽力落盘。
      //
      // 之前这里直接 return TRUE —— Dart 侧完全不知道系统要关机，最近一次
      // 异步保存（以及日志队列）会随进程结束丢掉。
      //
      // 现在的做法：
      //  1) SetProcessShutdownParameters 争取更长的关机等待时间；
      //  2) 通知 Dart 落盘（prepareForShutdown）；
      //  3) 短等待最多 5000ms（正常收到回执会提前返回）；
      //  4) 无论是否等到回执都返回 TRUE —— 绝不能阻塞系统关机。
      //
      // 审计 C-08：第 3 步旧实现是"等 20ms + PeekMessage/DispatchMessage 全量泵"，
      // 等于在窗口过程里无条件派发所有消息 —— 包括别的窗口、别的线程的消息，
      // 嵌套派发后 Dart 侧状态会错乱，也是崩溃的一个来源。
      // 现在改为：
      //  - static 防重入标志：同一时刻只允许一个等待段；重入的 WM_QUERYENDSESSION
      //    直接返回 TRUE，绝不会进入第二层等待循环，因此不会重入等待逻辑；
      //  - 用 MsgWaitForMultipleObjectsEx 等事件，期间只 PeekMessage 取"发给本窗口
      //    (hwnd)"的消息并派发 —— Dart 的 shutdownPrepared 回执走的就是本窗口的
      //    消息队列，必须分发才收得到；其它窗口/线程的消息一律留在队列里，不由
      //    这里代劳（外层 GetMessage 循环会处理）。
      // 于是常态下（Dart 及时回执）等待只有毫秒级，而不是硬等满 5000ms。
      //
      // 边界（必须写进发布说明）：Windows 仍可能提前终止进程，所以
      // 这里只保证"主数据文件始终是原子写后的完整文件"，不保证零丢失。
      static bool in_session_end = false;
      if (in_session_end) {
        return TRUE;
      }
      in_session_end = true;
      // 审计 D-D-06：任何提前 return / 异常路径都必须复位重入标志，
      // 否则一次异常之后所有关机消息都会直接返回 TRUE、跳过落盘。
      struct SessionEndReset {
        bool* flag;
        ~SessionEndReset() { *flag = false; }
      } session_end_reset{&in_session_end};
      ::SetProcessShutdownParameters(0x4FF, SHUTDOWN_NORETRY);
      if (shutdown_event_ == nullptr) {
        shutdown_event_ = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
      }
      if (shutdown_event_ == nullptr) {
        crash_diag::LogCaught("shutdown_timeout",
                              "CreateEventW failed; cannot wait for Dart");
        return TRUE;
      }
      ::ResetEvent(shutdown_event_);
      // 审计 C-03：同步调 Dart，异常由 InvokeChannelSafely 兜住。
      InvokeChannelSafely(session_channel_.get(), "prepareForShutdown",
                          std::make_unique<flutter::EncodableValue>());
      {
        // 审计 D-D-01：500ms 对"排空数据 + 日志队列"过短，Dart 侧最坏
        // 2.5s + 0.4s。这里给 3s，收到 shutdownPrepared 会立即返回；
        // 超时则写崩溃诊断日志（[shutdown_timeout]），不再无声丢数据。
        constexpr DWORD kShutdownWaitMs = 5000;
        const DWORD deadline = ::GetTickCount() + kShutdownWaitMs;
        while (::GetTickCount() < deadline) {
          const DWORD remaining = deadline - ::GetTickCount();
          const DWORD slice = remaining < 20 ? remaining : 20;
          const DWORD wait_result = ::MsgWaitForMultipleObjectsEx(
              1, &shutdown_event_, slice, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
          if (wait_result == WAIT_OBJECT_0) {
            break;
          }
          if (wait_result == WAIT_FAILED) {
            break;
          }
          if (wait_result != WAIT_TIMEOUT) {
            // 队列里有消息：只取"发给本窗口 (hwnd)"的那部分并派发，其余消息留在
            // 队列里（见上方 C-08 说明）—— Dart 的 shutdownPrepared 回执正是本窗口
            // 消息，派发后 shutdown_event_ 会被 Set，下一轮等待就提前返回。
            ::MSG pending;
            while (::PeekMessageW(&pending, hwnd, 0, 0, PM_REMOVE)) {
              ::TranslateMessage(&pending);
              ::DispatchMessageW(&pending);
            }
          }
        }
        if (::WaitForSingleObject(shutdown_event_, 0) != WAIT_OBJECT_0) {
          crash_diag::LogCaught(
              "shutdown_timeout",
              "WM_QUERYENDSESSION: Dart did not acknowledge within 5000ms");
        }
      }
      return TRUE;
    }

    case WM_ENDSESSION:
      // 会话即将结束，进程将被系统直接终止。
      // WM_QUERYENDSESSION 已尽力落盘，这里不再等待（也不删日志文件）。
      return 0;
  }

  if (message == kAppWakeMessage && ball_channel_) {
    // 单实例二次启动的唤醒：交给 Dart 统一处理（收球 → 显示主窗口 → 前置焦点）。
    // 审计 C-03：改走带异常边界的包装。
    InvokeChannelSafely(ball_channel_.get(), "wakeup",
                        std::make_unique<flutter::EncodableValue>());
    return 0;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
