#!/usr/bin/env python3
"""文档一致性门禁：只检查可机器验证的事实，不检查文风。

覆盖：
- 版本链：pubspec / app_version.dart / installer.iss / README
- README 已修正的功能与安装说明（防止回退）
- 更新说明中不再引用未公开的 docs/audit、docs/BACKLOG
- TESTING 的文件数 / Python 用例数
- TESTING 与 AI_HANDOFF 的覆盖率数字一致
- DECISIONS 的编号（D-128 存在、D-130 唯一、D-134/D-135 存在）
- installer.iss 单 BOM
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VERSION_RE = re.compile(r"(\d+\.\d+\.\d+)")
COVERAGE_RE = re.compile(r"(\d+\.\d+)%[（(](\d+)/(\d+)[）)]")


def _read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def _fail(errors: list[str], message: str) -> None:
    errors.append(message)


def _first_version(text: str) -> str | None:
    match = VERSION_RE.search(text)
    return match.group(1) if match else None


def check_repo(root: Path = ROOT) -> list[str]:
    """返回问题列表；空列表表示通过。root 参数便于测试。"""
    global ROOT
    old_root = ROOT
    ROOT = root
    required_docs = (
        "docs/TESTING.md",
        "docs/AI_HANDOFF.md",
        "docs/DECISIONS.md",
        "AI_RULES.md",
    )
    missing_docs = [rel for rel in required_docs if not (root / rel).exists()]
    if missing_docs:
        # 缺文档不能静默当通过：公开仓库的全新克隆必须带齐这些文件，否则整道门禁空转。
        return ["文档一致性检查无法执行：缺少 " + "、".join(missing_docs)]
    errors: list[str] = []
    try:
        pubspec = _read("pubspec.yaml")
        app_version = _read("lib/constants/app_version.dart")
        installer = _read("installer/installer.iss")
        readme = _read("README.md")

        pub = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+\d+", pubspec, re.M)
        av = re.search(r"pubspecVersion\s*=\s*'([0-9]+\.[0-9]+\.[0-9]+)\+\d+'", app_version)
        iss = re.search(r"AppVersion=([0-9]+\.[0-9]+\.[0-9]+)", installer)
        versions = {
            "pubspec.yaml": pub.group(1) if pub else None,
            "app_version.dart": av.group(1) if av else None,
            "installer.iss": iss.group(1) if iss else None,
        }
        missing = [k for k, v in versions.items() if not v]
        if missing:
            _fail(errors, "版本号无法解析：" + "、".join(missing))
        elif len(set(versions.values())) != 1:
            _fail(errors, "版本链不一致：" + str(versions))
        else:
            version = next(iter(versions.values()))
            if f"**V{version}**" not in readme:
                _fail(errors, f"README 未声明当前版本 V{version}")

        if "按学生筛选" in readme:
            _fail(errors, "README 仍声称历史记录支持“按学生筛选”，但代码无此过滤")
        if "恒定为卡片短边的 40%" in readme:
            _fail(errors, "README 仍声称字号恒定为短边 40%，与 10px 下限/省略实现不符")
        if "安装程序会提示" in readme:
            _fail(errors, "README 仍声称缺少 VC++ 时安装器会提示")
        if "内部审计" not in readme:
            _fail(errors, "README 缺少“内部审计文档不随公开仓库发布”的边界说明")

        for note in sorted((root / "更新").glob("*.md")):
            text = note.read_text(encoding="utf-8")
            for dead in ("docs/audit", "docs/BACKLOG"):
                if dead in text:
                    _fail(errors, f"{note.name} 仍引用未公开路径 {dead}")

        testing = _read("docs/TESTING.md")
        if "157 个测试文件" not in testing:
            _fail(errors, "docs/TESTING.md 未写 157 个测试文件")
        if "152 个测试文件" in testing:
            _fail(errors, "docs/TESTING.md 仍保留过期的 152 个测试文件")
        if "（47 个用例）" not in testing:
            _fail(errors, "docs/TESTING.md 未写 Python 47 个用例")
        if "（39 个用例）" in testing:
            _fail(errors, "docs/TESTING.md 仍保留过期的 Python 39 个用例")

        handoff = _read("docs/AI_HANDOFF.md")
        t_cov = COVERAGE_RE.findall(testing)
        h_cov = COVERAGE_RE.findall(handoff)
        if len(t_cov) < 2 or len(h_cov) < 2:
            _fail(errors, "覆盖率数字无法各解析出总/核心两组")
        elif t_cov[:2] != h_cov[:2]:
            _fail(errors, f"TESTING 与 AI_HANDOFF 覆盖率不一致：{t_cov[:2]} vs {h_cov[:2]}")

        decisions = _read("docs/DECISIONS.md")
        if len(re.findall(r"^(?:##|\|) D-130\b", decisions, re.M)) != 1:
            _fail(errors, "DECISIONS 的 D-130 必须唯一（标题或表格行）")
        if not re.search(r"^(?:##|\|) D-128\b", decisions, re.M):
            _fail(errors, "DECISIONS 缺少 D-128")
        for ident in ("D-134", "D-135"):
            if not re.search(rf"^## {ident}\b", decisions, re.M):
                _fail(errors, f"DECISIONS 缺少 {ident}")

        rules = _read("AI_RULES.md")
        if "DISTRIBUTION_MODE` | **on**" not in rules:
            _fail(errors, "AI_RULES 的 DISTRIBUTION_MODE 未标记为 on")
        if "LRX3" not in rules:
            _fail(errors, "AI_RULES 未写 LRX3")

        raw = (root / "installer/installer.iss").read_bytes()
        if not raw.startswith(b"\xef\xbb\xbf"):
            _fail(errors, "installer.iss 缺少 UTF-8 BOM")
        elif raw.startswith(b"\xef\xbb\xbf\xef\xbb\xbf"):
            _fail(errors, "installer.iss 出现双 BOM")
    finally:
        ROOT = old_root
    return errors


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, ValueError, OSError):
        pass
    errors = check_repo()
    if errors:
        print("[FAIL] 文档一致性检查未通过：")
        for item in errors:
            print(" - " + item)
        return 1
    print("[OK] 文档一致性检查通过")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
