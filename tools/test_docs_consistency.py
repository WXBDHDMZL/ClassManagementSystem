import tempfile
import unittest
from pathlib import Path

import docs_consistency


def _write(root: Path, rel: str, text: str) -> None:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


class DocsConsistencyTest(unittest.TestCase):
    def test_current_repo_passes(self) -> None:
        self.assertTrue((docs_consistency.ROOT / "docs/TESTING.md").exists())
        self.assertEqual([], docs_consistency.check_repo(docs_consistency.ROOT))

    def test_missing_internal_docs_is_reported(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            errors = docs_consistency.check_repo(Path(tmp))
            self.assertTrue(any("docs/TESTING.md" in item for item in errors), errors)
            self.assertNotEqual([], errors)

    def test_dead_link_in_update_notes_is_reported(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write(root, "pubspec.yaml", "version: 5.3.9+203\n")
            _write(root, "lib/constants/app_version.dart", "const pubspecVersion = '5.3.9+203';\n")
            (root / "installer").mkdir()
            (root / "installer/installer.iss").write_bytes(
                b"\xef\xbb\xbfAppVersion=5.3.9\r\n"
            )
            _write(
                root,
                "README.md",
                "**V5.3.9**\n内部审计文档不随公开仓库发布\n",
            )
            _write(root, "docs/TESTING.md", "157 个测试文件\n（44 个用例）\n总 77.22%（1/2）\n核心 87.44%（1/2）\n")
            _write(root, "docs/AI_HANDOFF.md", "总 77.22%（1/2）\n核心 87.44%（1/2）\n")
            _write(root, "docs/DECISIONS.md", "| D-128 | x |\n| D-130 | x |\n## D-134\n## D-135\n")
            _write(root, "AI_RULES.md", "| `DISTRIBUTION_MODE` | **on** |\nLRX3\n")
            _write(root, "更新/更新内容_V1.0.0.md", "见 `docs/audit/x.md`\n")
            errors = docs_consistency.check_repo(root)
            self.assertTrue(any("docs/audit" in item for item in errors), errors)


if __name__ == "__main__":
    unittest.main()
