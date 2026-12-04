#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <gdiplus.h>
#include <sddl.h>
#include <windows.h>

#include <algorithm>
#include <string>
#include <vector>

#include "crash_diag.h"
#include "dark_mode.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

// 审计 A-10：单实例互斥体必须"同一用户跨会话"互斥。
//
// 旧名字是 `ClassManagementSystem.Local.SingleInstance` —— 名字里虽然有
// ".Local."，但它不是 `Local\` 命名空间前缀，等价于会话私有：RDP 或快速
// 用户切换后再起一个会话，就能拿到第二个进程并发写同一份 .enc。
//
// 现在改成 `Global\<名字>.<用户SID>`：同一用户在任意会话只允许一个实例，
// 不同用户（各自的数据目录不同）互不影响。取不到 SID 或没有建全局对象的
// 权限时退回带 SID 的 `Local\` 名字：仍比原来严格（同会话内互斥仍然有效），
// 但不会让程序起不来。
std::wstring CurrentUserSidString() {
  HANDLE token = nullptr;
  if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return std::wstring();
  }
  DWORD size = 0;
  ::GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::wstring sid;
  if (size > 0) {
    std::vector<BYTE> buffer(size);
    if (::GetTokenInformation(token, TokenUser, buffer.data(), size, &size)) {
      auto* token_user = reinterpret_cast<TOKEN_USER*>(buffer.data());
      LPWSTR text = nullptr;
      if (::ConvertSidToStringSidW(token_user->User.Sid, &text)) {
        sid.assign(text);
        ::LocalFree(text);
      }
    }
  }
  ::CloseHandle(token);
  return sid;
}

HANDLE CreateInstanceMutex() {
  constexpr wchar_t kBaseName[] = L"ClassManagementSystem.SingleInstance";
  const std::wstring sid = CurrentUserSidString();
  const std::wstring suffix = sid.empty() ? std::wstring(L"default") : sid;
  const std::wstring global_name =
      std::wstring(L"Global\\") + kBaseName + L"." + suffix;
  HANDLE handle = ::CreateMutexW(nullptr, TRUE, global_name.c_str());
  if (handle != nullptr) {
    return handle;
  }
  const std::wstring local_name =
      std::wstring(L"Local\\") + kBaseName + L"." + suffix;
  HANDLE local_handle = ::CreateMutexW(nullptr, TRUE, local_name.c_str());
  if (local_handle != nullptr) {
    // D-D-02：退到 Local 后跨会话不再互斥，必须留痕，否则两个会话并发写
    // 同一份 .enc 时无从定位。这里不阻断启动（普通用户没有 SeCreateGlobalPrivilege）。
    crash_diag::LogCaught(
        "single_instance",
        "Global mutex unavailable; fell back to Local (cross-session lock disabled)");
  }
  return local_handle;
}

// 安装器守卫（审计 P1-5）。
//
// 单实例互斥体的名字里带用户 SID，安装器（installer.iss 的 AppMutex）没法
// 预先知道，因此那边配的固定名字永远匹配不上，Inno 的「请先关闭程序」判断
// 等于失效。这里额外创建一个名字稳定的会话级互斥体，专供安装器检测：
// 程序运行期间一直持有，退出即释放。
HANDLE CreateSetupGuardMutex() {
  return ::CreateMutexW(nullptr, FALSE, L"Local\\ClassManagementSystem.SetupGuard");
}

// 审计 P3-27（真机事故）：单实例互斥体是"同一用户只允许一个进程"，但
// **不区分版本**。当机器上还残留着旧版本的进程（例如手工解压的 5.0.2）时，
// 双击新版图标只会把那个旧窗口唤到前台——用户看到的是旧版界面，还可能
// 撞上旧版"不支持新数据格式"的提示，误以为新版本坏了、数据坏了。
//
// 这里在唤起前比对"正在运行的那个窗口属于哪个 exe"与"自己是哪个 exe"，
// 不是同一个文件就明确告知，而不是默默把旧窗口顶上来。
std::wstring ModulePath(HMODULE module) {
  std::vector<wchar_t> buffer(MAX_PATH);
  for (;;) {
    const DWORD length = ::GetModuleFileNameW(
        module, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length == 0) {
      return std::wstring();
    }
    if (length < buffer.size() - 1) {
      return std::wstring(buffer.data(), length);
    }
    buffer.resize(buffer.size() * 2);
  }
}

std::wstring ProcessImagePath(HWND window) {
  DWORD process_id = 0;
  ::GetWindowThreadProcessId(window, &process_id);
  if (process_id == 0) {
    return std::wstring();
  }
  HANDLE process =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id);
  if (process == nullptr) {
    return std::wstring();
  }
  wchar_t buffer[32768];
  DWORD size = static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0]));
  std::wstring result;
  if (::QueryFullProcessImageNameW(process, 0, buffer, &size)) {
    result.assign(buffer, size);
  }
  ::CloseHandle(process);
  return result;
}

// 审计 C-21：比较前先规范化路径。
//
// 旧实现直接比较 QueryFullProcessImageNameW 返回的原串：同一份 exe 通过 8.3
// 短名（PROGRA~1）、不同大小写、或经符号链接/目录联接启动时会被判成"另一个
// 文件"，于是误弹"已经在运行的是另一个文件"的提示。
std::wstring NormalizePathForCompare(const std::wstring& path) {
  if (path.empty()) {
    return path;
  }
  std::wstring normalized = path;

  // 1) 8.3 短名 → 完整长名；失败就沿用原串。
  std::vector<wchar_t> long_name(path.size() + MAX_PATH);
  const DWORD long_length =
      ::GetLongPathNameW(path.c_str(), long_name.data(),
                         static_cast<DWORD>(long_name.size()));
  if (long_length > 0 && long_length < long_name.size()) {
    normalized.assign(long_name.data(), long_length);
  }

  // 2) 用文件句柄取最终路径：解析符号链接/目录联接，并统一分隔符写法；
  //    失败就沿用上一步的结果。
  HANDLE handle = ::CreateFileW(
      normalized.c_str(), 0,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
  if (handle != INVALID_HANDLE_VALUE) {
    std::vector<wchar_t> final_name(MAX_PATH);
    for (;;) {
      const DWORD final_length = ::GetFinalPathNameByHandleW(
          handle, final_name.data(), static_cast<DWORD>(final_name.size()),
          FILE_NAME_NORMALIZED);
      if (final_length == 0) {
        break;
      }
      if (final_length < final_name.size()) {
        normalized.assign(final_name.data(), final_length);
        break;
      }
      // 返回值是所需长度（含结尾 NUL），按它扩容后再取一次。
      final_name.resize(static_cast<size_t>(final_length) + 1);
    }
    ::CloseHandle(handle);
  }

  // 3) 统一小写；CharLowerBuffW 就地修改，所以要作用在副本上。
  if (!normalized.empty()) {
    ::CharLowerBuffW(normalized.data(), static_cast<DWORD>(normalized.size()));
  }
  return normalized;
}

// 取不到路径时返回 true：宁可维持旧行为（唤起），也不要因为权限问题把
// 正常用户挡在门外。
bool SameExecutable(const std::wstring& running, const std::wstring& self) {
  if (running.empty() || self.empty()) {
    return true;
  }
  // 审计 C-21：规范化（长名 + 最终路径 + 小写）之后再比较，语义不变。
  const std::wstring running_normalized = NormalizePathForCompare(running);
  const std::wstring self_normalized = NormalizePathForCompare(self);
  return ::CompareStringOrdinal(running_normalized.c_str(), -1,
                                self_normalized.c_str(), -1,
                                TRUE) == CSTR_EQUAL;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 审计 C-01：崩溃诊断钩子必须最先安装 —— 从这里开始的每一行都可能是
  // 崩溃点，晚安装一步就会丢日志。
  crash_diag::Install();

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // 初始化 COM，供库与插件使用。
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  // 审计 C-01：启动阶段打点（com）。
  crash_diag::Mark("com");

  // 先按系统偏好初始化应用模式（深色菜单需要在窗口创建前先声明），
  // 应用自己的主题确定后会由 Dart 侧通过通道再次校正。
  dark_mode::ApplyPreferredAppMode(dark_mode::SystemPrefersDark());

  // 单实例保护：程序支持最小化到托盘后继续在后台运行，
  // 重复启动会产生两个进程并发写同一份数据文件，因此
  // 第二次启动只唤起已有实例的主窗口，然后本进程直接退出。
  // D-D-08: create the installer guard before the second-instance branch so
  // the whole process lifetime is covered, not just the primary instance.
  static HANDLE setup_guard_mutex = CreateSetupGuardMutex();

  HANDLE instance_mutex = CreateInstanceMutex();
  if (instance_mutex == nullptr) {
    // 审计 P3-17：此前静默 EXIT_FAILURE，用户看到的是「双击没反应」。
    ::MessageBoxW(nullptr,
                  L"班级管理系统启动失败：无法创建单实例互斥体。\n"
                  L"请重启电脑后再试，或联系维护者。",
                  L"班级管理系统", MB_OK | MB_ICONERROR | MB_SETFOREGROUND);
    return EXIT_FAILURE;
  }
  // 审计 C-01/C-24：CreateMutexW 的"是否已存在"只能靠紧随其后的
  // GetLastError() 判断，任何插入其间的 API 调用都会把它冲掉（崩溃诊断的
  // Mark 就干过这件事：写日志用的 OPEN_ALWAYS 会把 last error 置成
  // ERROR_ALREADY_EXISTS，导致单实例检测把每个首发进程都当成第二实例）。
  // 所以先快照，再打点。
  const DWORD mutex_error = ::GetLastError();
  crash_diag::Mark("mutex");
  if (mutex_error == ERROR_ALREADY_EXISTS) {
    // 按窗口类名 + 标题定位本程序主窗口（可能正处于最小化或隐藏到托盘状态）。
    // 审计 P2-51：第一实例可能"已持有互斥体、窗口尚未创建"——重试等待窗口
    // 出现（最多约 2 秒）；此前不等待直接退出，用户观感是"双击没反应"。
    HWND existing_window = nullptr;
    for (int attempt = 0; attempt < 40 && existing_window == nullptr;
         ++attempt) {
      existing_window = ::FindWindowW(
          L"FLUTTER_RUNNER_WIN32_WINDOW",
          L"\x73ED\x7EA7\x7BA1\x7406\x7CFB\x7EDF");
      if (existing_window == nullptr) {
        ::Sleep(50);
      }
    }
    if (existing_window != nullptr) {
      const std::wstring running_exe = ProcessImagePath(existing_window);
      const std::wstring self_exe = ModulePath(nullptr);
      if (!SameExecutable(running_exe, self_exe)) {
        const std::wstring message =
            L"班级管理系统已经在运行，但运行的是另一个文件：\n" + running_exe +
            L"\n\n本次要启动的是：\n" + self_exe +
            L"\n\n请先关闭正在运行的那个窗口（可从托盘图标或悬浮球菜单退出），"
            L"再重新打开。";
        ::MessageBoxW(nullptr, message.c_str(), L"班级管理系统",
                      MB_OK | MB_ICONWARNING | MB_SETFOREGROUND);
        ::CloseHandle(instance_mutex);
        return EXIT_SUCCESS;
      }
      // 闪烁修复：此时若正处于悬浮球模式，直接 ShowWindow 会让主页面先闪现
      // （球还没收起）。改为投递唤醒消息，由 Flutter 侧先收球、再显示主窗口。
      // 审计 P3-17：投递失败时不再静默——退化为直接显示窗口，仍失败才提示。
      if (!::PostMessageW(existing_window, kAppWakeMessage, 0, 0)) {
        ::ShowWindow(existing_window, SW_RESTORE);
      }
      // 审计 K-L-08：消息投递成功不代表窗口会到前台（Windows 前台锁定策略
      // 下后台进程直接 SetForegroundWindow 常被忽略）。补一次置顶调用，
      // 至少让任务栏高亮/窗口浮到同级之上，避免"双击没反应"的观感。
      ::AllowSetForegroundWindow(ASFW_ANY);
      ::BringWindowToTop(existing_window);
      if (::SetForegroundWindow(existing_window) == FALSE) {
        // 前台被系统拒绝时，闪烁任务栏按钮，让用户看见"程序在响应"。
        FLASHWINFO flash{};
        flash.cbSize = sizeof(flash);
        flash.hwnd = existing_window;
        flash.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
        flash.uCount = 3;
        ::FlashWindowEx(&flash);
      }
    } else {
      // 审计 P2-7：第一实例持有互斥体但窗口始终没出现（启动异常/卡死），
      // 静默退出会让用户觉得"双击没反应"。给一次明确提示，而不是悄悄消失。
      ::MessageBoxW(
          nullptr,
          L"班级管理系统已在运行，但主窗口暂未就绪。\n请稍候几秒，"
          L"或从任务栏/托盘图标查看。",
          L"班级管理系统", MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }


  flutter::DartProject project(L"data");
  // 审计 C-01：启动阶段打点（project）：DartProject 构造完成。
  crash_diag::Mark("project");

  // GDI+：悬浮球图标需要按 Alpha 通道合成为圆形位图。
  Gdiplus::GdiplusStartupInput gdiplus_input;
  ULONG_PTR gdiplus_token = 0;
  if (Gdiplus::GdiplusStartup(&gdiplus_token, &gdiplus_input, nullptr) !=
      Gdiplus::Ok) {
    return EXIT_FAILURE;
  }
  // 审计 C-01：启动阶段打点（gdiplus）。
  crash_diag::Mark("gdiplus");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // 审计 P1-26：开机自启动时不显示主窗口 —— 托盘模式带 --tray，
  // 悬浮球模式带 --ball。此前原生首帧无条件 Show()，与 Dart 侧的隐藏
  // 存在时序竞态（窗口一闪）。
  const bool start_to_tray =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--tray") != command_line_arguments.end();
  const bool start_to_ball =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--ball") != command_line_arguments.end();
  const bool start_hidden = start_to_tray || start_to_ball;
  // 把启动目标通过进程环境交给 Dart：命令行参数在不同 Flutter 版本里
  // 不一定能从 Platform.executableArguments 读到，环境变量是稳定的。
  if (start_to_ball) {
    SetEnvironmentVariableW(L"CMS_STARTUP_TARGET", L"ball");
  } else if (start_to_tray) {
    SetEnvironmentVariableW(L"CMS_STARTUP_TARGET", L"tray");
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // 审计 P2-53：整段窗口生命周期放进内层作用域 —— **先析构窗口**（释放悬浮球
  // 缓存的 GDI+ 位图等资源），再做 GdiplusShutdown；此前 shutdown 早于析构，
  // 退出期在已关闭的 GDI+ 上调 GdipDisposeImage 属未定义行为。
  {
    FlutterWindow window(project, start_hidden);
    Win32Window::Point origin(10, 10);
    Win32Window::Size size(1280, 720);
    // 窗口标题：班级管理系统（使用 UTF-16 转义，避免源文件编码导致的乱码）
    if (!window.Create(L"\x73ED\x7EA7\x7BA1\x7406\x7CFB\x7EDF", origin, size)) {
      return EXIT_FAILURE;
    }
    // 审计 C-01：启动阶段打点（window）：窗口创建 + OnCreate 完成。
    crash_diag::Mark("window");
    // 最小窗口尺寸（逻辑像素，随屏幕缩放自动换算）。
    // 注意：window_manager 插件会截走 WM_GETMINMAXINFO 并自行 return 0，
    // 这里的设置实际不生效；真正生效的是 Dart 侧
    // DesktopService.minimumWindowSize（windowManager.setMinimumSize）。
    // 保留此处仅为不使用插件时的兜底。
    window.SetMinimumSize(Win32Window::Size(1080, 680));
    window.SetQuitOnClose(true);

    // 审计 C-01：窗口已就绪。真正的首帧显示由 FlutterWindow 的首帧回调记录
    // （stage = "show_first_frame"）；这里只标记"即将显示"。
    crash_diag::Mark("show");
    // 审计 C-01：马上进入消息循环 —— 之后的一切都在窗口过程 / Dart 线程上。
    crash_diag::Mark("loop");

    ::MSG msg;
    while (::GetMessage(&msg, nullptr, 0, 0)) {
      ::TranslateMessage(&msg);
      ::DispatchMessage(&msg);
    }
  }

  ::CloseHandle(instance_mutex);
  Gdiplus::GdiplusShutdown(gdiplus_token);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
