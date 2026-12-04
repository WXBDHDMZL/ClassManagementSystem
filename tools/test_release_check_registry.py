#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""release_check.registry_run_value 的编码回归测试（A1-INS-D-02）。

不访问真实注册表：只验证 reg.exe 字节输出按 OEM/GBK/UTF-8 的解码路径，
确保中文用户名/路径不会在“读取 → 写回 Run 值”时损坏。
"""
from __future__ import annotations

import unittest

import release_check as rc


class DecodeRegOutputTests(unittest.TestCase):
    def test_utf8_path(self) -> None:
        raw = '"C:\\Users\\张三\\AppData\\Local\\班级管理系统\\班级管理系统.exe" --tray'
        self.assertEqual(rc.decode_reg_output(raw.encode("utf-8")), raw)

    def test_gbk_path_with_explicit_encoding(self) -> None:
        raw = '"C:\\Users\\张三\\班级管理系统.exe" --tray'
        self.assertEqual(
            rc.decode_reg_output(raw.encode("gbk"), encoding="gbk"),
            raw,
        )

    def test_gbk_falls_back_when_default_is_utf8(self) -> None:
        raw = '"C:\\Users\\张三\\班级管理系统.exe" --tray'
        self.assertEqual(rc.decode_reg_output(raw.encode("gbk")), raw)

    def test_invalid_bytes_do_not_raise(self) -> None:
        decoded = rc.decode_reg_output(b"\xff\xfe\x00bad")
        self.assertIsInstance(decoded, str)


if __name__ == "__main__":
    unittest.main()
