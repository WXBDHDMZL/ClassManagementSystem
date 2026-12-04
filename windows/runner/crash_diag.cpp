#include "crash_diag.h"

#include <windows.h>
// dbghelp.h 依赖 windows.h 里的类型，必须放在其后。
#include <dbghelp.h>
#include <stdlib.h>

#include <exception>

#ifndef _WRITE_TO_STDERR
// 本机 UCRT 头文件里只有 _WRITE_ABORT_MSG(0x1) 与 _CALL_REPORTFAULT(0x2)，
// 没有 _WRITE_TO_STDERR。这里按"不额外清任何位"给 0，
// 等价于 _set_abort_behavior(0, _WRITE_ABORT_MSG)：只关 CRT 的 abort 消息
// （调试期那个对话框），保留 _CALL_REPORTFAULT，即保留默认的 WER 上报。
#define _WRITE_TO_STDERR 0x0
#endif

// 审计 C-01：崩溃诊断钩子。
//
// 约束（务必保持）：
//  1. 崩溃路径里禁止 std::string/std::wstring 与任何堆分配 —— 崩溃时堆状态
//     可能已经不可用，二次分配失败会把问题变成"什么都不记录"。
//  2. 所有缓冲都是固定大小的栈数组，长度截断而不是溢出。
//  3. 任何钩子都不得改变程序原有行为：异常过滤函数返回
//     EXCEPTION_CONTINUE_SEARCH（WER 继续按默认方式处理）。
namespace crash_diag {
namespace {

constexpr int kPathChars = 2048;
constexpr int kLogLineBytes = 4096;
constexpr int kMaxFrames = 32;
constexpr int kMaxDetailBytes = 1024;
constexpr ULONGLONG kMaxLogBytes = 256ULL * 1024ULL;
constexpr wchar_t kAppDataFolder[] = L"班级管理系统";
constexpr wchar_t kLogFileName[] = L"崩溃诊断.log";
constexpr wchar_t kDumpFolderName[] = L"崩溃转储";

// 崩溃钩子只允许进入一次：真崩溃时再进来往往说明状态已经坏掉，
// 继续写日志只会把问题放大成死循环。
volatile LONG g_in_handler = 0;

// 日志写入串行化：Mark/LogCaught 可能来自不同线程。
volatile LONG g_log_lock = 0;

// Install() 时刻的毫秒计数，用于 "[boot] <自启动毫秒> <stage>"。
ULONGLONG g_start_tick = 0;

// 固定大小的 UTF-8 行缓冲。
struct LineBuffer {
  char data[kLogLineBytes];
  int length;
};

void InitLine(LineBuffer* buffer) {
  buffer->length = 0;
  buffer->data[0] = '\0';
}

void AppendChars(LineBuffer* buffer, const char* text) {
  if (buffer == nullptr || text == nullptr) {
    return;
  }
  while (*text != '\0' && buffer->length < kLogLineBytes - 1) {
    buffer->data[buffer->length] = *text;
    ++buffer->length;
    ++text;
  }
  buffer->data[buffer->length] = '\0';
}

// 只取前 [max_chars] 个字符：what()/表达式串可能很长，日志行有上限。
void AppendCharsLimited(LineBuffer* buffer, const char* text, int max_chars) {
  if (buffer == nullptr || text == nullptr) {
    return;
  }
  int used = 0;
  while (*text != '\0' && used < max_chars && buffer->length < kLogLineBytes - 1) {
    buffer->data[buffer->length] = *text;
    ++buffer->length;
    ++used;
    ++text;
  }
  buffer->data[buffer->length] = '\0';
}

// 宽字符（模块名/符号名/源文件路径）统一转 UTF-8 后追加。
void AppendWide(LineBuffer* buffer, const wchar_t* text) {
  if (buffer == nullptr || text == nullptr || text[0] == L'\0') {
    return;
  }
  const int remaining = kLogLineBytes - 1 - buffer->length;
  if (remaining <= 0) {
    return;
  }
  const int written = ::WideCharToMultiByte(CP_UTF8, 0, text, -1,
                                            buffer->data + buffer->length,
                                            remaining, nullptr, nullptr);
  if (written > 0) {
    // 返回值包含结尾 '\0'，不把它算进长度。
    buffer->length += written - 1;
  }
  buffer->data[buffer->length] = '\0';
}

void AppendUnsigned(LineBuffer* buffer, unsigned long long value) {
  if (buffer == nullptr) {
    return;
  }
  char digits[24];
  int count = 0;
  unsigned long long remaining = value;
  do {
    digits[count] = static_cast<char>('0' + (remaining % 10ULL));
    ++count;
    remaining /= 10ULL;
  } while (remaining != 0ULL && count < 23);
  while (count > 0 && buffer->length < kLogLineBytes - 1) {
    --count;
    buffer->data[buffer->length] = digits[count];
    ++buffer->length;
  }
  buffer->data[buffer->length] = '\0';
}

// 十六进制，[min_digits] 位不足时左补 0（地址 16 位、错误码 8 位）。
void AppendHex(LineBuffer* buffer, unsigned long long value, int min_digits) {
  if (buffer == nullptr) {
    return;
  }
  const char kHexDigits[] = "0123456789ABCDEF";
  char digits[24];
  int count = 0;
  unsigned long long remaining = value;
  do {
    digits[count] = kHexDigits[remaining & 0xFULL];
    ++count;
    remaining >>= 4;
  } while (remaining != 0ULL && count < 23);
  while (count < min_digits && count < 23) {
    digits[count] = '0';
    ++count;
  }
  while (count > 0 && buffer->length < kLogLineBytes - 1) {
    --count;
    buffer->data[buffer->length] = digits[count];
    ++buffer->length;
  }
  buffer->data[buffer->length] = '\0';
}

void AppendPadded(LineBuffer* buffer, unsigned int value, int width) {
  if (buffer == nullptr) {
    return;
  }
  char digits[16];
  int count = 0;
  unsigned int remaining = value;
  do {
    digits[count] = static_cast<char>('0' + (remaining % 10U));
    ++count;
    remaining /= 10U;
  } while (remaining != 0U && count < 15);
  while (count < width && count < 15) {
    digits[count] = '0';
    ++count;
  }
  while (count > 0 && buffer->length < kLogLineBytes - 1) {
    --count;
    buffer->data[buffer->length] = digits[count];
    ++buffer->length;
  }
  buffer->data[buffer->length] = '\0';
}

// 本地时间 yyyy-MM-dd HH:mm:ss.mmm
void AppendTimestamp(LineBuffer* buffer) {
  SYSTEMTIME local = {};
  ::GetLocalTime(&local);
  AppendPadded(buffer, local.wYear, 4);
  AppendChars(buffer, "-");
  AppendPadded(buffer, local.wMonth, 2);
  AppendChars(buffer, "-");
  AppendPadded(buffer, local.wDay, 2);
  AppendChars(buffer, " ");
  AppendPadded(buffer, local.wHour, 2);
  AppendChars(buffer, ":");
  AppendPadded(buffer, local.wMinute, 2);
  AppendChars(buffer, ":");
  AppendPadded(buffer, local.wSecond, 2);
  AppendChars(buffer, ".");
  AppendPadded(buffer, local.wMilliseconds, 3);
}

void AppendIdentity(LineBuffer* buffer) {
  AppendChars(buffer, " pid=");
  AppendUnsigned(buffer, ::GetCurrentProcessId());
  AppendChars(buffer, " tid=");
  AppendUnsigned(buffer, ::GetCurrentThreadId());
}

ULONGLONG ElapsedMilliseconds() {
  const ULONGLONG now = ::GetTickCount64();
  return now >= g_start_tick ? now - g_start_tick : 0ULL;
}

// ---------------------------------------------------------------------------
// 路径与文件（只用 Win32 API，不用 STL）
// ---------------------------------------------------------------------------

bool CopyPath(wchar_t* out, size_t capacity, const wchar_t* source) {
  if (out == nullptr || capacity == 0) {
    return false;
  }
  size_t index = 0;
  while (source[index] != L'\0') {
    if (index + 1 >= capacity) {
      out[0] = L'\0';
      return false;
    }
    out[index] = source[index];
    ++index;
  }
  out[index] = L'\0';
  return true;
}

bool AppendPathPart(wchar_t* out, size_t capacity, const wchar_t* part) {
  if (out == nullptr || capacity == 0) {
    return false;
  }
  size_t length = 0;
  while (out[length] != L'\0') {
    if (length + 1 >= capacity) {
      return false;
    }
    ++length;
  }
  size_t index = 0;
  while (part[index] != L'\0') {
    if (length + 1 >= capacity) {
      return false;
    }
    out[length] = part[index];
    ++length;
    ++index;
  }
  out[length] = L'\0';
  return true;
}

// %LOCALAPPDATA%\班级管理系统
bool BuildAppDataDir(wchar_t* out, size_t capacity) {
  wchar_t base[kPathChars];
  const DWORD length =
      ::GetEnvironmentVariableW(L"LOCALAPPDATA", base, kPathChars);
  if (length == 0 || length >= kPathChars) {
    return false;
  }
  if (!CopyPath(out, capacity, base)) {
    return false;
  }
  return AppendPathPart(out, capacity, L"\\") &&
         AppendPathPart(out, capacity, kAppDataFolder);
}

// %LOCALAPPDATA%\班级管理系统\<leaf>
bool BuildAppDataPath(const wchar_t* leaf, wchar_t* out, size_t capacity) {
  if (!BuildAppDataDir(out, capacity)) {
    return false;
  }
  return AppendPathPart(out, capacity, L"\\") &&
         AppendPathPart(out, capacity, leaf);
}

bool EnsureDirectory(const wchar_t* path) {
  if (path == nullptr) {
    return false;
  }
  if (::CreateDirectoryW(path, nullptr)) {
    return true;
  }
  return ::GetLastError() == ERROR_ALREADY_EXISTS;
}

void LockLogFile() {
  // 有限自旋：崩溃钩子里拿不到锁也不能等死，宁可让行交错也不要卡住。
  for (int attempt = 0; attempt < 200; ++attempt) {
    if (::InterlockedCompareExchange(&g_log_lock, 1, 0) == 0) {
      return;
    }
    ::Sleep(0);
  }
}

void UnlockLogFile() {
  ::InterlockedExchange(&g_log_lock, 0);
}

// 追加一行 UTF-8（无 BOM）；日志超过 256KB 时重写，只保留最后一次。
void WriteLogLine(const char* text, int length) {
  if (text == nullptr || length <= 0) {
    return;
  }
  LockLogFile();

  wchar_t directory[kPathChars];
  if (BuildAppDataDir(directory, kPathChars)) {
    EnsureDirectory(directory);
  }

  wchar_t path[kPathChars];
  if (BuildAppDataPath(kLogFileName, path, kPathChars)) {
    bool append = true;
    WIN32_FILE_ATTRIBUTE_DATA attributes = {};
    if (::GetFileAttributesExW(path, GetFileExInfoStandard, &attributes)) {
      ULARGE_INTEGER size = {};
      size.LowPart = attributes.nFileSizeLow;
      size.HighPart = attributes.nFileSizeHigh;
      if (size.QuadPart > kMaxLogBytes) {
        append = false;
      }
    }
    // 共享全开：用户正用编辑器看日志时也不能因此写失败。
    const DWORD sharing = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
    HANDLE file = ::CreateFileW(
        path, append ? FILE_APPEND_DATA : GENERIC_WRITE, sharing, nullptr,
        append ? OPEN_ALWAYS : CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE && append) {
      // 追加打开失败时退回重写，至少留下这次崩溃。
      file = ::CreateFileW(path, GENERIC_WRITE, sharing, nullptr, CREATE_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
    }
    if (file != INVALID_HANDLE_VALUE) {
      DWORD written = 0;
      ::WriteFile(file, text, static_cast<DWORD>(length), &written, nullptr);
      ::CloseHandle(file);
    }
  }

  UnlockLogFile();
}

// 崩溃诊断绝不允许污染调用方的 `GetLastError()`（审计 2026-11-30 自测发现）：
// 写日志要用 CreateFileW(OPEN_ALWAYS)，文件已存在时它会把 last error 置成
// ERROR_ALREADY_EXISTS(183)；而 wWinMain 恰好在 CreateMutexW 之后、判断
// `GetLastError() == ERROR_ALREADY_EXISTS` 之前调用了 Mark("mutex")，于是
// 单实例检测被误判成"已经有实例在运行"，新进程弹出一个假的"已在运行"提示框。
// 这里在入口保存并在离开时恢复，保证诊断对被测代码是透明的。
class LastErrorGuard {
 public:
  LastErrorGuard() : saved_(::GetLastError()) {}
  ~LastErrorGuard() { ::SetLastError(saved_); }
  LastErrorGuard(const LastErrorGuard&) = delete;
  LastErrorGuard& operator=(const LastErrorGuard&) = delete;

 private:
  DWORD saved_;
};

void WriteLine(LineBuffer* buffer) {
  AppendChars(buffer, "\r\n");
  WriteLogLine(buffer->data, buffer->length);
}

// ---------------------------------------------------------------------------
// 符号化调用栈
// ---------------------------------------------------------------------------

volatile LONG g_symbols_ready = 0;

void EnsureSymbols() {
  static volatile LONG initialized = 0;
  if (::InterlockedCompareExchange(&initialized, 1, 0) != 0) {
    // 另一个线程正在初始化（或已经初始化）：不再重复调用 SymInitializeW。
    g_symbols_ready = 1;
    return;
  }
  const HANDLE process = ::GetCurrentProcess();
  ::SymSetOptions(SYMOPT_DEFERRED_LOADS | SYMOPT_UNDNAME | SYMOPT_LOAD_LINES);
  if (::SymInitializeW(process, nullptr, TRUE)) {
    // 崩溃现场可能刚加载/卸载过模块，刷新一次模块列表。
    ::SymRefreshModuleList(process);
  } else {
    ::InterlockedExchange(&initialized, 0);
    return;
  }
  g_symbols_ready = 1;
}

bool GetModuleForAddress(DWORD64 address, DWORD64* base, wchar_t* name,
                         int capacity) {
  HMODULE module = nullptr;
  if (!::GetModuleHandleExW(
          GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
              GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
          reinterpret_cast<LPCWSTR>(address), &module)) {
    return false;
  }
  if (base != nullptr) {
    *base = reinterpret_cast<DWORD64>(module);
  }
  if (name != nullptr && capacity > 0) {
    name[0] = L'\0';
    ::GetModuleFileNameW(module, name, static_cast<DWORD>(capacity));
  }
  return true;
}

// 一帧：模块名+符号名+偏移 [源文件:行]；取不到符号时退化为 模块基址+0xRVA。
void AppendFrame(LineBuffer* buffer, DWORD64 address) {
  const HANDLE process = ::GetCurrentProcess();
  const bool symbols_ready = g_symbols_ready != 0;

  DWORD64 module_base = 0;
  wchar_t module_name[kPathChars];
  module_name[0] = L'\0';
  const bool have_module =
      GetModuleForAddress(address, &module_base, module_name, kPathChars);

  AppendChars(buffer, "0x");
  AppendHex(buffer, address, 16);
  AppendChars(buffer, " ");
  if (have_module && module_name[0] != L'\0') {
    AppendWide(buffer, module_name);
    AppendChars(buffer, "! ");
  }

  bool have_symbol = false;
  if (symbols_ready) {
    // 固定缓冲满足 SYMBOL_INFOW + 名称，禁止堆分配。
    alignas(SYMBOL_INFOW) char symbol_storage[sizeof(SYMBOL_INFOW) +
                                              2048 * sizeof(wchar_t)] = {};
    auto* symbol = reinterpret_cast<SYMBOL_INFOW*>(symbol_storage);
    symbol->SizeOfStruct = sizeof(SYMBOL_INFOW);
    symbol->MaxNameLen = 2048;
    DWORD64 displacement = 0;
    if (::SymFromAddrW(process, address, &displacement, symbol)) {
      AppendWide(buffer, symbol->Name);
      AppendChars(buffer, "+0x");
      AppendHex(buffer, displacement, 1);
      have_symbol = true;

      IMAGEHLP_LINEW64 source = {};
      source.SizeOfStruct = sizeof(source);
      DWORD line_number = 0;
      if (::SymGetLineFromAddrW64(process, address, &line_number, &source)) {
        AppendChars(buffer, " [");
        AppendWide(buffer, source.FileName);
        AppendChars(buffer, ":");
        AppendUnsigned(buffer, line_number);
        AppendChars(buffer, "]");
      }
    }
  }

  if (!have_symbol) {
    if (have_module) {
      AppendChars(buffer, "+0x");
      AppendHex(buffer, address >= module_base ? address - module_base : 0ULL,
                1);
    } else {
      AppendChars(buffer, "(unknown)");
    }
  }
}

void LogStack(const char* tag) {
  void* frames[kMaxFrames] = {};
  const USHORT count =
      ::CaptureStackBackTrace(0, static_cast<DWORD>(kMaxFrames), frames,
                              nullptr);
  if (count == 0) {
    LineBuffer line = {};
    InitLine(&line);
    AppendTimestamp(&line);
    AppendIdentity(&line);
    AppendChars(&line, " [stack] ");
    AppendChars(&line, tag);
    AppendChars(&line, " (CaptureStackBackTrace 失败)");
    WriteLine(&line);
    return;
  }
  EnsureSymbols();
  for (USHORT index = 0; index < count; ++index) {
    LineBuffer line = {};
    InitLine(&line);
    AppendTimestamp(&line);
    AppendIdentity(&line);
    AppendChars(&line, " [stack] ");
    AppendChars(&line, tag);
    AppendChars(&line, " #");
    AppendUnsigned(&line, index);
    AppendChars(&line, " ");
    AppendFrame(&line, reinterpret_cast<DWORD64>(frames[index]));
    WriteLine(&line);
  }
}

// ---------------------------------------------------------------------------
// minidump
// ---------------------------------------------------------------------------

void AppendWideDigits(wchar_t* out, size_t capacity, unsigned int value,
                      int width) {
  if (out == nullptr || capacity == 0) {
    return;
  }
  wchar_t digits[16];
  int count = 0;
  unsigned int remaining = value;
  do {
    digits[count] = static_cast<wchar_t>(L'0' + (remaining % 10U));
    ++count;
    remaining /= 10U;
  } while (remaining != 0U && count < 15);
  while (count < width && count < 15) {
    digits[count] = L'0';
    ++count;
  }
  size_t length = 0;
  while (out[length] != L'\0' && length + 1 < capacity) {
    ++length;
  }
  while (count > 0 && length + 1 < capacity) {
    --count;
    out[length] = digits[count];
    ++length;
  }
  out[length] = L'\0';
}

// 写 <崩溃转储>\<yyyyMMdd_HHmmss>_<pid>.dmp；失败只是少一个文件，绝不再崩。
void WriteDump(const EXCEPTION_POINTERS* pointers) {
  wchar_t directory[kPathChars];
  if (!BuildAppDataPath(kDumpFolderName, directory, kPathChars)) {
    return;
  }
  if (!EnsureDirectory(directory)) {
    return;
  }

  wchar_t file_name[96] = {};
  SYSTEMTIME local = {};
  ::GetLocalTime(&local);
  AppendWideDigits(file_name, 96, local.wYear, 4);
  AppendWideDigits(file_name, 96, local.wMonth, 2);
  AppendWideDigits(file_name, 96, local.wDay, 2);
  AppendPathPart(file_name, 96, L"_");
  AppendWideDigits(file_name, 96, local.wHour, 2);
  AppendWideDigits(file_name, 96, local.wMinute, 2);
  AppendWideDigits(file_name, 96, local.wSecond, 2);
  AppendPathPart(file_name, 96, L"_");
  AppendWideDigits(file_name, 96, ::GetCurrentProcessId(), 1);
  AppendPathPart(file_name, 96, L".dmp");

  wchar_t path[kPathChars];
  if (!CopyPath(path, kPathChars, directory) ||
      !AppendPathPart(path, kPathChars, L"\\") ||
      !AppendPathPart(path, kPathChars, file_name)) {
    return;
  }

  HANDLE file = ::CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }

  MINIDUMP_EXCEPTION_INFORMATION exception_info = {};
  MINIDUMP_EXCEPTION_INFORMATION* exception_info_ptr = nullptr;
  if (pointers != nullptr && pointers->ExceptionRecord != nullptr) {
    exception_info.ThreadId = ::GetCurrentThreadId();
    exception_info.ExceptionPointers = const_cast<EXCEPTION_POINTERS*>(pointers);
    exception_info.ClientPointers = FALSE;
    exception_info_ptr = &exception_info;
  }

  const MINIDUMP_TYPE dump_type = static_cast<MINIDUMP_TYPE>(
      MiniDumpNormal | MiniDumpWithThreadInfo | MiniDumpWithUnloadedModules);
  const BOOL written = ::MiniDumpWriteDump(
      ::GetCurrentProcess(), ::GetCurrentProcessId(), file, dump_type,
      exception_info_ptr, nullptr, nullptr);
  ::CloseHandle(file);
  if (!written) {
    // 半截/空文件没有价值，删掉，别占用户磁盘。
    ::DeleteFileW(path);
    return;
  }

  LineBuffer line = {};
  InitLine(&line);
  AppendTimestamp(&line);
  AppendIdentity(&line);
  AppendChars(&line, " [dump] ");
  AppendWide(&line, path);
  WriteLine(&line);
}

void AppendHeader(LineBuffer* buffer, const char* kind) {
  InitLine(buffer);
  AppendTimestamp(buffer);
  AppendIdentity(buffer);
  AppendChars(buffer, " [fatal] ");
  AppendChars(buffer, kind);
}

// 在 terminate 钩子里取当前异常的类型/描述（_HAS_EXCEPTIONS=0 下
// std::current_exception 仍然可用；类型名通过安全的 rethrow 获取）。
bool DescribeCurrentException(char* out, size_t capacity) {
  out[0] = '\0';
  std::exception_ptr pointer = std::current_exception();
  if (pointer == nullptr) {
    return false;
  }
  bool described = false;
  try {
    std::rethrow_exception(pointer);
  } catch (const std::exception& error) {
    const char* what = error.what();
    size_t index = 0;
    while (what != nullptr && what[index] != '\0' && index + 1 < capacity &&
           index < static_cast<size_t>(kMaxDetailBytes)) {
      out[index] = what[index];
      ++index;
    }
    out[index] = '\0';
    described = true;
  } catch (...) {
    const char kUnknown[] = "非 std::exception 派生类型";
    size_t index = 0;
    while (kUnknown[index] != '\0' && index + 1 < capacity) {
      out[index] = kUnknown[index];
      ++index;
    }
    out[index] = '\0';
    described = true;
  }
  return described;
}

// ---------------------------------------------------------------------------
// 各种钩子
// ---------------------------------------------------------------------------

void __cdecl OnTerminate() {
  if (::InterlockedCompareExchange(&g_in_handler, 1, 0) != 0) {
    // 重入：直接返回，让 CRT 按原路径结束进程（abort 对话框已被关掉）。
    return;
  }
  LineBuffer line = {};
  AppendHeader(&line, "std::terminate");
  char detail[kMaxDetailBytes] = {};
  if (DescribeCurrentException(detail, kMaxDetailBytes)) {
    AppendChars(&line, " what=\"");
    AppendCharsLimited(&line, detail, kMaxDetailBytes);
    AppendChars(&line, "\"");
  } else {
    AppendChars(&line, " (current_exception 不可用)");
  }
  WriteLine(&line);
  LogStack("terminate");
  WriteDump(nullptr);
  ::InterlockedExchange(&g_in_handler, 0);
}

LONG WINAPI OnUnhandledException(EXCEPTION_POINTERS* pointers) {
  if (::InterlockedCompareExchange(&g_in_handler, 1, 0) != 0) {
    return EXCEPTION_CONTINUE_SEARCH;
  }
  EXCEPTION_RECORD* record =
      pointers != nullptr ? pointers->ExceptionRecord : nullptr;
  const DWORD code = record != nullptr ? record->ExceptionCode : 0;
  LineBuffer line = {};
  AppendHeader(&line, "unhandled_exception");
  AppendChars(&line, " code=0x");
  AppendHex(&line, code, 8);
  if (code == 0xC0000409) {
    // __fastfail：WER Sig[8]=7 对应的就是这条（FAST_FAIL_FATAL_APP_EXIT）。
    AppendChars(&line, " (FAST_FAIL)");
  }
  if (record != nullptr) {
    AppendChars(&line, " address=0x");
    AppendHex(&line, reinterpret_cast<DWORD64>(record->ExceptionAddress), 16);
    if (record->ExceptionCode == 0xC0000409 && record->NumberParameters > 0) {
      // 第一个参数就是 fast-fail 代码（7 = FAST_FAIL_FATAL_APP_EXIT）。
      AppendChars(&line, " fastfail=");
      AppendUnsigned(&line, record->ExceptionInformation[0]);
    }
  }
  WriteLine(&line);
  LogStack("unhandled_exception");
  WriteDump(pointers);
  ::InterlockedExchange(&g_in_handler, 0);
  // 保留系统默认处理（WER）：不要吃掉异常。
  return EXCEPTION_CONTINUE_SEARCH;
}

void __cdecl OnInvalidParameter(const wchar_t* expression,
                                const wchar_t* function, const wchar_t* file,
                                unsigned int line, uintptr_t reserved) {
  if (::InterlockedCompareExchange(&g_in_handler, 1, 0) != 0) {
    return;
  }
  LineBuffer buffer = {};
  AppendHeader(&buffer, "invalid_parameter");
  if (function != nullptr) {
    AppendChars(&buffer, " function=");
    AppendWide(&buffer, function);
  }
  if (expression != nullptr) {
    AppendChars(&buffer, " expression=");
    AppendWide(&buffer, expression);
  }
  if (file != nullptr) {
    AppendChars(&buffer, " file=");
    AppendWide(&buffer, file);
    AppendChars(&buffer, ":");
    AppendUnsigned(&buffer, line);
  }
  AppendChars(&buffer, " reserved=");
  AppendUnsigned(&buffer, reserved);
  WriteLine(&buffer);
  LogStack("invalid_parameter");
  ::InterlockedExchange(&g_in_handler, 0);
}

// UCRT 的 _purecall_handler 返回 void（旧 CRT 是 int），按当前 SDK 签名实现。
void __cdecl OnPureCall() {
  if (::InterlockedCompareExchange(&g_in_handler, 1, 0) != 0) {
    return;
  }
  LineBuffer line = {};
  AppendHeader(&line, "pure_virtual_call");
  WriteLine(&line);
  LogStack("pure_virtual_call");
  ::InterlockedExchange(&g_in_handler, 0);
}

// 本工程定义了 _HAS_EXCEPTIONS=0：MSVC STL 在这种配置下
// std::set_terminate 是空实现（不注册、直接返回 nullptr），
// 所以必须再挂一次 CRT 真实的 set_terminate（ucrtbase!set_terminate）。
// 依据：本 exe 导入 __std_terminate，__std_terminate → CRT terminate()
// → 该句柄；只有挂上它才能在 abort 之前拿到日志。
void HookRuntimeTerminate() {
  const HMODULE runtime = ::GetModuleHandleW(L"ucrtbase.dll");
  if (runtime == nullptr) {
    return;
  }
  // FARPROC → 函数指针：先转 void* 再转，避免 C4191。
  void* entry =
      reinterpret_cast<void*>(::GetProcAddress(runtime, "set_terminate"));
  if (entry == nullptr) {
    return;
  }
  using RegisterTerminate = void(__cdecl*)(void(__cdecl*)());
  RegisterTerminate register_terminate = reinterpret_cast<RegisterTerminate>(entry);
  register_terminate(&OnTerminate);
}

}  // namespace

void Install() {
  LastErrorGuard last_error_guard;
  g_start_tick = ::GetTickCount64();

  // 崩溃/错误钩子：顺序无关，但必须在任何业务初始化之前装好。
  std::set_terminate(&OnTerminate);
  HookRuntimeTerminate();
  ::SetUnhandledExceptionFilter(&OnUnhandledException);
  ::_set_invalid_parameter_handler(&OnInvalidParameter);
  ::_set_purecall_handler(&OnPureCall);
  // 保留 WER（默认），但关掉 CRT 自己的 abort 消息/对话框。
  ::_set_abort_behavior(0, _WRITE_ABORT_MSG | _WRITE_TO_STDERR);

  Mark("install");
}

void Mark(const char* stage) {
  LastErrorGuard last_error_guard;
  LineBuffer line = {};
  AppendTimestamp(&line);
  AppendIdentity(&line);
  AppendChars(&line, " [boot] ");
  AppendUnsigned(&line, ElapsedMilliseconds());
  AppendChars(&line, " ");
  AppendChars(&line, stage != nullptr ? stage : "?");
  WriteLine(&line);
}

void LogCaught(const char* stage, const char* what) {
  LastErrorGuard last_error_guard;
  LineBuffer line = {};
  AppendTimestamp(&line);
  AppendIdentity(&line);
  AppendChars(&line, " [caught] ");
  AppendChars(&line, stage != nullptr ? stage : "?");
  if (what != nullptr && what[0] != '\0') {
    AppendChars(&line, " ");
    AppendCharsLimited(&line, what, kMaxDetailBytes);
  }
  WriteLine(&line);
}

}  // namespace crash_diag