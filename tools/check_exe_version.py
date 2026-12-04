"""校验 Release 可执行文件的文件版本与 app_version.dart 一致。

E-D-03：安装器只校验版本元数据时，5.3.7 的元数据可以打包一个仍是 5.3.6 的旧
exe。这里在 ISCC 之前读取 exe 的 VERSIONINFO，版本不一致直接失败。
"""

from __future__ import annotations

import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
EXE = ROOT / "build" / "windows" / "x64" / "runner" / "Release" / "班级管理系统.exe"
VERSION_FILE = ROOT / "lib" / "constants" / "app_version.dart"


def expected_version() -> str:
    text = VERSION_FILE.read_text(encoding="utf-8")
    match = re.search(r"pubspecVersion\s*=\s*'(\d+\.\d+\.\d+)\+\d+'", text)
    if match is None:
        raise SystemExit("[ERROR] 无法从 app_version.dart 解析 pubspecVersion")
    return match.group(1)


def exe_version() -> str:
    if not EXE.is_file():
        raise SystemExit(f"[ERROR] 找不到 Release 可执行文件：{EXE}")
    script = (
        "$v=(Get-Item -LiteralPath '"
        + str(EXE).replace("'", "''")
        + "').VersionInfo.FileVersion; if ($null -eq $v) { exit 2 }; Write-Output $v"
    )
    proc = subprocess.run(
        ["powershell", "-NoProfile", "-Command", script],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if proc.returncode != 0:
        raise SystemExit(
            "[ERROR] 无法读取 exe 文件版本："
            + (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
        )
    return proc.stdout.strip()


def main() -> int:
    want = expected_version()
    got = exe_version()
    # FileVersion 形如 5.3.6.0 或 5.3.6+201；比较前三段。
    match = re.match(r"(\d+\.\d+\.\d+)", got)
    if match is None:
        raise SystemExit(f"[ERROR] exe 文件版本格式异常：{got!r}")
    if match.group(1) != want:
        raise SystemExit(
            f"[ERROR] 安装包元数据版本 {want} 与 Release exe 版本 {got} 不一致。"
            "请先重新执行 flutter build windows，再打包。"
        )
    print(f"[OK] Release exe 版本 {got} 与 {want} 一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())
