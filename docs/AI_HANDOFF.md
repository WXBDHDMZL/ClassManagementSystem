# AI_HANDOFF
> 跨 AI 窗口的唯一共享记忆。每次会话结束必须更新（≤40 行）。开始会话先读本文件 + `AI_RULES.md` + `git status`。

更新时间：2026-12-19（V5.3.12 全量门禁 + 文档同步）
当前状态：分支 **`main`**，版本 **5.3.12+206**；已发布 tag `v5.3.12`，Release 见 https://github.com/WXBDHDMZL/ClassManagementSystem/releases/tag/v5.3.12 。
文档：`docs/DATA_MODEL.md` 已新建并入库（实体字段、LRX3 持久化、备份/日志、数据包 V2、导入导出与约束）；`docs/TESTING.md` 与 `tools/docs_consistency.py` 的基线数字已同步为 156 个测试文件 / 1109 用例。

本版内容：
- 落盘提速：备份提升跳过重复整库解密，快照换名免复制（8bbb8a9、1e8525e）。
- 弹窗体验：全局弹窗 90ms 入场，整库加密移入后台 isolate；去掉保存中的中间提示，只保留落盘后的成功提示（ba03144、f36c34c）。
- 前序 5.3.10/5.3.11 已修复记录弹窗与全局提示延迟，详见 DECISIONS。

验证（2026-12-19）：
- `flutter analyze --no-pub` → 0，No issues found
- `python tools/check.py --lane full --coverage` → 0，1109 用例全过，954.8s
- 总行覆盖率 77.16%（12109/15693）；核心模块 87.39%（2591/2965）
- `python -m unittest discover -s tools -p 'test_*.py'` → Ran 46 tests, OK

已知坑（务必先看）：
- **测试时钟**：B-38 已修，但统计/今日用例仍按“归属日”设计；本地 00:00–06:20 跑测试时日期与自然日不同。统一用 `TZ=XXX-9`（POSIX 形式；`Asia/Tokyo` 在 Windows 上会被 Dart 当 UTC）。
- **`tools/check.py` 找 Flutter**：用 `CMS_FLUTTER`，必须是 Windows 路径（如 `D:\Projects\Programs\Flutter\sdk\flutter\bin\flutter.bat`），MSYS 路径会 `WinError 2`。
- **构建缓存**：旧 `build/windows` 若是 Ninja/VS 生成器混用，报 generator mismatch → 删 `build/windows` 重建。
- **`flutter pub get` 会往 `analysis_options.yaml` 加 `- windows/**`**，提交前 `git checkout -- analysis_options.yaml`。
- **发布**：`gh` 不在 PATH；用 `git credential fill` 从 wincred 取 token，或安装 gh 后 `gh release create`。发布前先 `flutter build windows --release` + `installer/build_installer.bat`。
- **覆盖率报告**：`python tools/coverage_check.py` 在 `--lane full --coverage` 末尾运行并自动强制门槛；单独运行 Python 工具单测时不要误用真实基线。
