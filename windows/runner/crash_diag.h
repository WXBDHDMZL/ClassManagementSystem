#ifndef RUNNER_CRASH_DIAG_H_
#define RUNNER_CRASH_DIAG_H_

// 崩溃诊断（审计 C-01）。
//
// 现场：程序启动 0.83~1.73 秒必崩，WER 报告 0xc0000409 / Sig[8]=7
// （FAST_FAIL_FATAL_APP_EXIT），崩溃地址落在 ucrtbase!abort，且本 exe 导入
// __std_terminate —— 这是 C++ 运行时 "std::terminate → abort" 链路。
//
// 这个模块的唯一职责是"留痕"：把 terminate / SEH / CRT 错误回调触发时的
// 时间、线程、调用栈（带符号与源文件行）和 minidump 写到
// %LOCALAPPDATA%\班级管理系统\ 下，用来定位死在哪一步。
// 它不改变程序行为：异常过滤函数返回 EXCEPTION_CONTINUE_SEARCH，保留系统
// 默认的 WER 处理。
namespace crash_diag {

// 安装崩溃诊断钩子。必须是 wWinMain 里第一件事（比任何可能抛出/崩溃的
// 初始化都早），否则早期崩溃没有日志。
void Install();

// 记录启动阶段：往日志追加一行 "[boot] <毫秒> <stage>"。
// [stage] 必须是静态字符串（崩溃路径里不复制内容）。
void Mark(const char* stage);

// 记录被异常边界兜住的异常（审计 C-03）：追加一行 "[caught] <stage> <what>"。
// 只在异常边界（窗口过程 / 同步通道调用）里调用，不弹窗、不影响返回值。
void LogCaught(const char* stage, const char* what);

}  // namespace crash_diag

#endif  // RUNNER_CRASH_DIAG_H_