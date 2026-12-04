#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""原生层 DPI 处理与关机落盘预算的静态守卫。

真机上的系统缩放、系统关机时机无法在 CI 里复现（见 docs/TESTING.md 的真机
冒烟清单），但"代码里必须仍然处理这些消息""Dart 侧预算不得超过原生等待"
是可以自动检查的，避免以后被无声改回去。
"""
from __future__ import annotations

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def _read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8", errors="replace")


class BallWindowDpiGuardTest(unittest.TestCase):
    def test_redraws_on_dpi_and_theme_changes(self) -> None:
        source = _read("windows/runner/ball_window.cpp")
        for message in ("WM_DPICHANGED", "WM_DISPLAYCHANGE", "WM_SETTINGCHANGE"):
            self.assertIn(
                message,
                source,
                msg=f"悬浮球必须响应 {message}，否则改缩放后贴图会模糊/错位",
            )


class ShutdownBudgetTest(unittest.TestCase):
    def test_dart_budgets_stay_below_native_wait(self) -> None:
        native = _read("windows/runner/flutter_window.cpp")
        match = re.search(r"kShutdownWaitMs\s*=\s*(\d+)", native)
        self.assertIsNotNone(match, "未找到原生 WM_QUERYENDSESSION 的等待毫秒数")
        native_budget = int(match.group(1))
        self.assertGreaterEqual(native_budget, 1000, "原生关机等待过短，Dart 来不及落盘")
        self.assertIn("WaitForSingleObject", native, "关机等待必须可确认 shutdownPrepared")
        self.assertIn("shutdown_timeout", native, "关机超时必须留下可追溯日志")

        dart = _read("lib/services/desktop_service.dart")
        budgets = [
            int(value)
            for value in re.findall(
                r"_shutdown(?:Save|Log)Budget\s*=\s*Duration\(milliseconds:\s*(\d+)\)",
                dart,
            )
        ]
        self.assertEqual(len(budgets), 2, "应能解析保存/日志两处关机预算")
        self.assertLess(
            sum(budgets),
            native_budget,
            msg="Dart 侧落盘预算必须小于原生等待，否则关机时必然丢最后一次保存",
        )
        self.assertGreaterEqual(
            native_budget - sum(budgets),
            500,
            msg="原生等待与 Dart 预算之间至少留 500ms 余量，避免回执竞赛",
        )


class AppMutexConsistencyTest(unittest.TestCase):
    def test_installer_mutex_matches_runtime_guard(self) -> None:
        installer = _read("installer/installer.iss")
        main = _read("windows/runner/main.cpp")
        match = re.search(r"AppMutex=([^\r\n]+)", installer)
        self.assertIsNotNone(match, "安装脚本缺少 AppMutex，安装器无法识别运行中的程序")
        mutex = match.group(1).strip()
        cpp_literal = mutex.replace("\\", "\\\\")
        self.assertIn(
            cpp_literal,
            main,
            msg=f"installer.iss 的 AppMutex（{mutex}）必须与 main.cpp 的 SetupGuard 名称一致",
        )


class InstallerScriptEncodingTest(unittest.TestCase):
    """安装脚本必须是「单 BOM + UTF-8 + CRLF」。

    Inno Setup 只认第一次出现的 BOM：文件若被写成双 BOM，ISCC 会报
    「Error on line 1: Text is not inside a section」，而本项目的文案是中文，
    去掉 BOM 又会让中文变成乱码。V5.3.6 的发布车道就因双 BOM 失败过一次。
    """

    def test_single_utf8_bom_and_crlf(self) -> None:
        data = (ROOT / "installer" / "installer.iss").read_bytes()
        self.assertTrue(data.startswith(b"\xef\xbb\xbf"), msg="缺少 UTF-8 BOM，中文会乱码")
        self.assertFalse(
            data.startswith(b"\xef\xbb\xbf\xef\xbb\xbf"),
            msg="出现双 BOM，ISCC 会在第 1 行报 Text is not inside a section",
        )
        self.assertIn(b"[Setup]", data[:64])
        self.assertNotIn(b"\n", data.replace(b"\r\n", b""), msg="安装脚本必须是 CRLF")


if __name__ == "__main__":
    unittest.main()
