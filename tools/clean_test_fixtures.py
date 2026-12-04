#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""清理 %TEMP% 下残留的测试夹具目录（审计 C-09 / L-04）。

背景
----
`test/flutter_test_config.dart` 每个用例都会在系统临时目录里建一个
`cms_global_docs_xxxxxxxx` 夹具目录（数据目录 + 日志），正常情况下测试结束
由 `deleteRetiredTestDocumentsDirs()` 删掉。但只要进程被 kill（Ctrl+C 连按、
终端关掉、测试崩溃），那个 `finally` 就永远没机会跑 —— 本机实测已积压
31,943 个，每个都带着一份 `.enc` 与日志，持续吃掉临时盘空间。

现在 `flutter_test_config.dart` 启动时会自己清理**6 小时前**的残留（best-effort，
上限约 2 秒）。本脚本是同一套规则的手工入口，用于一次性扫干净历史积压、以及
查看到底占了多大空间。

规则（与测试配置里的清理**完全一致**）
------------------------------------
  - 只看系统临时目录（`tempfile.gettempdir()`，Windows 上即 `%TEMP%`）的**直接子项**；
  - 名字必须以 `cms_global_docs_` 开头，且必须是目录（不跟随符号链接/联接点）；
  - `lastModified` 必须早于 N 小时前（`--older-hours`，默认 6；`--all` 解除时间限制）；
  - 默认 dry-run，只打印数量与总大小；加 `--yes` 才真删。

安全性
------
  - 纯标准库，无第三方依赖；
  - 路径一律用 `pathlib` / `os.scandir`，不做字符串拼 `\\`，Windows 路径安全；
  - 拒绝删除 临时目录本身、拒绝空前缀、拒绝跟随 reparse point（联接点）；
  - 删除失败的目录只计数上报，不中断其余清理。

退出码：0 = 正常；1 = 参数/临时目录不可用；2 = 有目录删除失败（其余已清理）。
"""
from __future__ import annotations

import argparse
import os
import shutil
import stat
import sys
import tempfile
import time
from pathlib import Path

#: 夹具目录名前缀（与 test/test_bootstrap.dart 的 installGlobalTestPathProvider 一致）。
DEFAULT_PREFIX = "cms_global_docs_"

#: 默认只清理这么"老"的目录，避免误删同一台机器上另一批正在跑的测试。
DEFAULT_OLDER_HOURS = 6.0

#: Windows 上 reparse point（含联接点）的属性位；这类目录不碰。
_FILE_ATTRIBUTE_REPARSE_POINT = 0x400


def human_size(size: int) -> str:
    """把字节数格式化成便于阅读的字符串。"""
    value = float(size)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024.0
    return f"{value:.1f} TB"


def is_reparse_point(path: Path) -> bool:
    """是否符号链接/联接点（Windows 上 junction 也算）。"""
    try:
        if path.is_symlink():
            return True
        attributes = getattr(path.lstat(), "st_file_attributes", 0)
        return bool(attributes & _FILE_ATTRIBUTE_REPARSE_POINT)
    except OSError:
        # 连属性都读不到：当作"不可安全处理"，跳过。
        return True


def directory_size(path: Path) -> int:
    """目录总大小（不跟随链接，读不到的条目按 0 计）。"""
    total = 0
    for root, _dirs, files in os.walk(path, onerror=lambda _e: None):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(root, name))
            except OSError:
                continue
    return total


def collect_fixture_dirs(
    root: Path, *, prefix: str, older_than_seconds: float | None
) -> list[Path]:
    """挑出符合条件的夹具目录（按名字排序，便于复现）。"""
    cutoff = None if older_than_seconds is None else time.time() - older_than_seconds
    found: list[Path] = []
    with os.scandir(root) as entries:
        for entry in entries:
            try:
                if not entry.name.startswith(prefix):
                    continue
                if not entry.is_dir(follow_symlinks=False):
                    continue
                item = Path(entry.path)
                if is_reparse_point(item):
                    continue
                if cutoff is not None and entry.stat(follow_symlinks=False).st_mtime >= cutoff:
                    continue
                found.append(item)
            except OSError:
                continue
    found.sort(key=lambda item: str(item).lower())
    return found


def delete_dir(path: Path) -> bool:
    """删除一个夹具目录；失败返回 False（绝不抛出）。"""
    shutil.rmtree(path, ignore_errors=True)
    if not os.path.exists(path):
        return True
    # Windows 上只读文件会让 ignore_errors 静默失败：去掉只读位再试一次。
    for root, _dirs, files in os.walk(path, onerror=lambda _e: None):
        for name in files:
            try:
                os.chmod(os.path.join(root, name), stat.S_IWRITE)
            except OSError:
                continue
    shutil.rmtree(path, ignore_errors=True)
    return not os.path.exists(path)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="清理 %TEMP% 下残留的测试夹具目录（默认只统计，不删除）。",
    )
    parser.add_argument(
        "--yes",
        "-y",
        action="store_true",
        help="真正删除；不加时只做 dry-run 统计。",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="解除时间限制，连刚刚创建的目录也一起处理（默认只清理 6 小时前的）。",
    )
    parser.add_argument(
        "--older-hours",
        type=float,
        default=DEFAULT_OLDER_HOURS,
        help=f"只处理早于 N 小时前创建的目录（默认 {DEFAULT_OLDER_HOURS:g}）。",
    )
    parser.add_argument(
        "--prefix",
        default=DEFAULT_PREFIX,
        help=f"夹具目录名前缀（默认 {DEFAULT_PREFIX}）。",
    )
    parser.add_argument(
        "--temp",
        default=None,
        help="覆盖临时目录根（默认 tempfile.gettempdir()，一般不需要）。",
    )
    return parser.parse_args(argv)


def _force_utf8_stdout() -> None:
    """把标准输出切到 UTF-8（中文 Windows 默认 GBK，管道里会变乱码）。"""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")  # type: ignore[attr-defined]
        except (AttributeError, ValueError, OSError):
            pass


def main(argv: list[str] | None = None) -> int:
    _force_utf8_stdout()
    args = parse_args(sys.argv[1:] if argv is None else argv)

    prefix = args.prefix
    if not prefix:
        print("[X] --prefix 不能为空（空前缀会匹配临时目录下的所有东西）")
        return 1

    raw_root = args.temp if args.temp else tempfile.gettempdir()
    try:
        root = Path(raw_root)
    except (TypeError, ValueError) as error:
        print(f"[X] 临时目录无效：{raw_root}（{error}）")
        return 1
    if not root.is_dir():
        print(f"[X] 临时目录不存在或不是目录：{root}")
        return 1

    older = None if args.all else max(args.older_hours, 0.0)
    scope = "不限时间（--all）" if older is None else f"早于 {older:g} 小时前"
    print(f"[..] 临时目录：{root}")
    print(f"[..] 匹配前缀：{prefix}*    时间范围：{scope}")

    targets = collect_fixture_dirs(root, prefix=prefix, older_than_seconds=older)
    if not targets:
        print("[OK] 没有符合条件的残留目录，无需清理")
        return 0

    total = 0
    sized: list[int] = []
    for item in targets:
        size = directory_size(item)
        sized.append(size)
        total += size

    print(f"[..] 命中目录 {len(targets)} 个，合计 {human_size(total)}")
    for item, size in list(zip(targets, sized))[:5]:
        print(f"     - {item}  ({human_size(size)})")
    if len(targets) > 5:
        print(f"     ... 其余 {len(targets) - 5} 个略")

    if not args.yes:
        print("[OK] dry-run 结束（未删除任何文件）；确认无误后加 --yes 执行删除")
        return 0

    removed = 0
    failed = 0
    freed = 0
    for item, size in zip(targets, sized):
        if delete_dir(item):
            removed += 1
            freed += size
        else:
            failed += 1
            print(f"[X] 删除失败（可能被占用）：{item}")

    print(f"[OK] 已删除 {removed} 个目录，释放约 {human_size(freed)}")
    if failed:
        print(f"[!] 仍有 {failed} 个目录删不掉：多半是被其它进程占用，稍后重试即可")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())