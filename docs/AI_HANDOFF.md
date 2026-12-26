# AI_HANDOFF
> 跨 AI 窗口的唯一共享记忆。每次会话结束必须更新（≤40 行）。开始会话先读本文件 + `AI_RULES.md` + `git status`。

更新时间：2026-12-26（V5.3.13 五条 P0 + 全量复查登记）
当前状态：分支 **`main`**，版本 **5.3.13+207**；已发布 tag `v5.3.13`，Release 见 https://github.com/WXBDHDMZL/ClassManagementSystem/releases/tag/v5.3.13 。
文档：`docs/REVIEW_2026-12-26.md` 全量登记《复查.md》238 条（P0 48 / P1 103 / P2 66 / P3 21），已修 #1/#4/#5/#9/#16，未修 233 条备查；`docs/TESTING.md` 同步为 157 个测试文件 / 1122 用例。

本版内容：
- P0-1 saveNow 在途写盘补写（7dc20cd）；P0-2 `_batch` 异常回滚 + `replaceDuplicateRecords` 快照（4106b5d）；P0-3 dataExists 认 `.bak.next` 与 `*.corrupt_*`（416b740）。
- P0-4 auth guard 缺失按最高锁定 + 初始化标记，旧 LRX2 不误判（d59ae1a、56b3b06）；P0-5 文档一致性门禁缺文档判失败（35749c0）。
- 新增 `docs/REVIEW_2026-12-26.md`（复查 238 条全量登记）；`docs/BACKLOG.md` 第 6 节指向。

验证（2026-12-26）：
- `flutter analyze` → 0，No issues found
- `python tools/check.py --lane full --coverage` → 0，1122 用例全过，1252.3s
- 总行覆盖率 77.15%（12146/15744）；核心模块 87.57%（2641/3016）
- `python -m unittest discover -s tools -p 'test_*.py'` → Ran 47 tests, OK

已知坑（务必先看）：
- **测试时钟**：B-38 已修，但统计/今日用例仍按“归属日”设计；本地 00:00–06:20 跑测试时日期与自然日不同。统一用 `TZ=XXX-9`（POSIX 形式；`Asia/Tokyo` 在 Windows 上会被 Dart 当 UTC）。
- **`tools/check.py` 找 Flutter**：用 `CMS_FLUTTER`，必须是 Windows 路径（如 `D:\Projects\Programs\Flutter\sdk\flutter\bin\flutter.bat`），MSYS 路径会 `WinError 2`。
- **构建缓存**：旧 `build/windows` 若是 Ninja/VS 生成器混用，报 generator mismatch → 删 `build/windows` 重建。
- **`flutter pub get` 会往 `analysis_options.yaml` 加 `- windows/**`**，提交前 `git checkout -- analysis_options.yaml`。
- **发布**：`gh` 不在 PATH；用 `git credential fill` 从 wincred 取 token，或安装 gh 后 `gh release create`。发布前先 `flutter build windows --release` + `installer/build_installer.bat`。
- **覆盖率报告**：`python tools/coverage_check.py` 在 `--lane full --coverage` 末尾运行并自动强制门槛；单独运行 Python 工具单测时不要误用真实基线。
