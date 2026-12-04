#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""release_publish.py 的纯函数回归测试（不访问网络、不读写真实数据）。"""
from __future__ import annotations

import hashlib
import tempfile
import unittest
from pathlib import Path

import release_publish as rp


class ChecksumTests(unittest.TestCase):
    def test_accepts_hash_and_filename(self) -> None:
        digest = "a" * 64
        self.assertEqual(
            rp.parse_checksum(f"{digest}  ClassManagementSystem_Setup_v4.13.0.exe", "ClassManagementSystem_Setup_v4.13.0.exe"),
            digest,
        )

    def test_accepts_binary_marker(self) -> None:
        digest = "b" * 64
        self.assertEqual(rp.parse_checksum(f"{digest} *setup.exe", "setup.exe"), digest)

    def test_accepts_hash_only(self) -> None:
        digest = "c" * 64
        self.assertEqual(rp.parse_checksum(digest, "setup.exe"), digest)

    def test_rejects_wrong_filename(self) -> None:
        digest = "d" * 64
        self.assertIsNone(rp.parse_checksum(f"{digest}  other.exe", "setup.exe"))

    def test_rejects_bad_hash(self) -> None:
        self.assertIsNone(rp.parse_checksum("not-a-hash  setup.exe", "setup.exe"))
        self.assertIsNone(rp.parse_checksum("abc  setup.exe", "setup.exe"))


class ProductVersionTests(unittest.TestCase):
    def test_exact_and_build(self) -> None:
        self.assertTrue(rp.product_version_matches("4.13.7", "4.13.7"))
        self.assertTrue(rp.product_version_matches("4.13.7+182", "4.13.7"))
        self.assertTrue(rp.product_version_matches(" 4.13.7 ", "4.13.7"))

    def test_rejects_superstring(self) -> None:
        self.assertFalse(rp.product_version_matches("4.13.70", "4.13.7"))
        self.assertFalse(rp.product_version_matches("4.13.7.1", "4.13.7"))
        self.assertFalse(rp.product_version_matches("V4.13.7", "4.13.7"))
        self.assertFalse(rp.product_version_matches("", "4.13.7"))


class Sha256Tests(unittest.TestCase):
    def test_file_hash(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "asset.bin"
            path.write_bytes(b"ClassManagementSystem")
            self.assertEqual(
                rp.sha256_file(path),
                hashlib.sha256(b"ClassManagementSystem").hexdigest(),
            )


class ReleaseReportTests(unittest.TestCase):
    def setUp(self) -> None:
        self._old_root = rp.ROOT
        self._tmp = tempfile.TemporaryDirectory()
        rp.ROOT = Path(self._tmp.name)
        (rp.ROOT / "build").mkdir()

    def tearDown(self) -> None:
        rp.ROOT = self._old_root
        self._tmp.cleanup()

    def _write(self, text: str) -> None:
        (rp.ROOT / "build" / "release_report_v4.13.7.md").write_text(
            text, encoding="utf-8"
        )

    def test_missing_report(self) -> None:
        self.assertIsNotNone(rp.release_report_problem("4.13.7"))

    def test_pass_report(self) -> None:
        self._write("# 发布验收报告 V4.13.7\n\n- 验收结论：通过\n")
        self.assertIsNone(rp.release_report_problem("4.13.7"))

    def test_failed_report(self) -> None:
        self._write("# 发布验收报告 V4.13.7\n\n- 验收结论：通过\n| 安装包 | 失败 | x |\n")
        self.assertIsNotNone(rp.release_report_problem("4.13.7"))

    def test_wrong_version(self) -> None:
        self._write("# 发布验收报告 V4.13.6\n\n- 验收结论：通过\n")
        self.assertIsNotNone(rp.release_report_problem("4.13.7"))

    def test_skip_mode_report_rejected(self) -> None:
        """P2-9：跳过式演练（--skip-tests 等）不能作为发布依据。"""
        self._write(
            "# 发布验收报告 V4.13.7\n\n- 验收结论：通过\n"
            "- 跳过式演练：是（--skip-tests）\n"
        )
        problem = rp.release_report_problem("4.13.7")
        self.assertIsNotNone(problem)
        self.assertIn("跳过式演练", problem or "")

    def test_skipped_row_rejected(self) -> None:
        """P2-9：表格里出现「跳过」行同样拒绝（跳过 ≠ 通过）。"""
        self._write(
            "# 发布验收报告 V4.13.7\n\n- 验收结论：通过\n"
            "| 覆盖升级演练 | 跳过 | SKIP |\n"
        )
        problem = rp.release_report_problem("4.13.7")
        self.assertIsNotNone(problem)
        self.assertIn("跳过", problem or "")

    def test_clean_report_still_accepted(self) -> None:
        """反向确认：不含跳过标记的正常报告仍然通过。"""
        self._write(
            "# 发布验收报告 V4.13.7\n\n- 验收结论：通过\n"
            "- 跳过式演练：否\n\n| 安装包签名 | 通过 | ok |\n"
        )
        self.assertIsNone(rp.release_report_problem("4.13.7"))


class AnnotatedTagTests(unittest.TestCase):
    """附注标签：远端 ls-remote 必须带上通配符，否则取不到 ^{} 解引用行。"""

    def _fake(self, calls, remote_out):
        def run_git(*args, **kwargs):
            calls.append(args)
            if args[:2] == ("rev-parse", "--verify"):
                return True, "c" * 40
            if args[:2] == ("rev-parse", "HEAD"):
                return True, "c" * 40
            if args[0] == "ls-remote":
                return True, remote_out
            return False, ""
        return run_git

    def test_annotated_tag_compares_peeled_commit(self) -> None:
        calls: list[tuple[str, ...]] = []
        remote = f"t{'0'*39}\trefs/tags/v4.13.7\n{'c'*40}\trefs/tags/v4.13.7^{{}}"
        old = rp.run_git
        rp.run_git = self._fake(calls, remote)
        try:
            self.assertIsNone(rp.git_tag_problem("4.13.7"))
        finally:
            rp.run_git = old
        pattern = [c[-1] for c in calls if c[0] == "ls-remote"][0]
        self.assertTrue(pattern.endswith("*"), pattern)

    def test_diverged_tag_is_reported(self) -> None:
        calls: list[tuple[str, ...]] = []
        remote = f"t{'0'*39}\trefs/tags/v4.13.7\n{'d'*40}\trefs/tags/v4.13.7^{{}}"
        old = rp.run_git
        rp.run_git = self._fake(calls, remote)
        try:
            self.assertIn("远端标签", rp.git_tag_problem("4.13.7") or "")
        finally:
            rp.run_git = old


class DartExecutableTests(unittest.TestCase):
    """dart 定位必须跟随 CMS_FLUTTER，避免命中的旧 SDK 去隐式 pub get 卡超时。"""

    def test_prefers_cms_flutter_sibling_over_path(self) -> None:
        import os
        from unittest import mock

        with tempfile.TemporaryDirectory() as tmp:
            flutter = Path(tmp) / "flutter" / "bin" / "flutter.bat"
            dart = Path(tmp) / "flutter" / "bin" / "cache" / "dart-sdk" / "bin" / "dart.exe"
            dart.parent.mkdir(parents=True)
            flutter.parent.mkdir(parents=True, exist_ok=True)
            flutter.write_text("", encoding="utf-8")
            dart.write_bytes(b"")
            with mock.patch.dict(os.environ, {"CMS_FLUTTER": str(flutter)}, clear=False):
                os.environ.pop("CMS_DART", None)
                with mock.patch.object(rp.shutil, "which", return_value="C:/old/dart.exe"):
                    self.assertEqual(rp.dart_executable(), str(dart))


if __name__ == "__main__":
    unittest.main()
