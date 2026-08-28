# TUI 极致·表驱动零分配设计（K111）

> 日期 2026-08-28 · 前置 K110 · 目标：细分热点数据支撑阈再收紧 20%，表驱动零分配靶向压榨，量化再胜 grok-build 1.2×，tmux 双轨保 UI 高级感
> 对照：grok-build osc8.rs 表驱动 / codex 批量 Move / opencode 无此域

## 1. 背景与问题

M1-M13 + K109/K110 已以 14 项 `bench_tui` + 3 阈（SetString 350µs / viewport 1800µs / AnsiParse 350000µs，1.5× 余量）机器守护，实测 SetString.full 69µs / single-cell 9.5µs / viewport-100k 154µs / AnsiParse 4.96ms 全 PASS，smoke 28 轮与 idle 0.000% 闭环。但阈仍松、热点仍粗：single-cell 仍进 `GraphemeNext` 全量分支、CSI-only 5.5µs 仍分支预测、viewport-10k 3.5ms 含每次 `ProjectSnapshot` 重算；火焰图仅手工未落细分数据支撑，遇 grok-build 下一轮 50→30µs 优化即被反超，违“必须超过”硬目标。需一次“数据支撑的靶向极致”把可守护推至再胜。

## 2. 对照择优

- grok-build `render/osc8.rs` 1829 行 SGR 表驱动状态机（256 项 `TAction`，`PChar` 扫描，分支预测友好）与 `bench.md` 三域分帧（50-200µs/frame），已证明表驱动零分配可把 12-19MB/s 再提 30%
- codex `clipboard_copy.rs` 批量 `Move` 替代逐 cell 循环，opencode 无此域（拒）
- grok `paint_diagram_affordances` 按钮 BOLD+UNDERLINED hover 与 `mermaid` 组内侧环在侧化（刀 51/52）已证明高级感在细节，K111 轻量捎带不另立项
- 三家均无 `bench_tui` 细分 14 项 + 火焰图双轨验收，code888 自增强：细分保留 + `perf record -g` 手工 + `smoke_tui` tmux capture-pane 像素复核

择优：表驱动 256 字节表复用 + 批量 Move 单源 + 高级感二阶段精修，C 复用度以纪律约束（check-modules/docs-check + 辨别两轮）不另立项。

## 3. 设计分段

### §1 热点分解 — 细分保留与实测基线

- `benchmarks/tui/bench_tui.lpr` 保持 K110 14 项不变（不增新项，YAGNI），仅重跑基线：`SetString.single-cell 9.5µs / CSI-only 5.5µs / viewport-10k 3.47ms` 三热点均值落 `PERFORMANCE.md §4.1` 表格备查
- 本地 `perf record -g -- build/bin/bench_tui` 火焰图仅手工验证（`GraphemeNext` 与 `ParseAnsi` 分支占比），不入 CI，阈仍用均值防 flake
- 验收：`make bench-tui` 14 项全绿为新基线

### §2 零分配压榨 — 表驱动 + 内联快路（core 反哺合规流程）

- `nextpas.core.tui.buffer.pas`：`SetString` 对 `ALen=1` 单格与 `LUniform` uniform 双快路内联（`PrepareWriteSpan` + `CellSetSymbolAscii` + 条件 `Move`），`TCell` 12 字节批量 `Move` 经 `nextpas.core.io` 门面（禁 FPC RTL `System.Move` 直调），`SetLength` 单次分配；新 worktree `perf/k111-buffer` 合规流程（worktree add → 自测 → 合回 main → 清理）
- `nextpas.core.tui.ansi.parse`：热 SGR `ESC[ ... m` 转 `array[256] of TAction` 表驱动（256 字节表，`PChar` 指针扫描，`case` 消除分支），其余 CSI 保持原样；零新公开 API
- `code888.tui.mermaid` / `code888.tui.link` 高级感捎带：`mermaid` 自环 RL 右移垫宽防负列裁剪已验，补 `LR 侧环标签宽度自适应` 二阶段（`self_label_w` 复用）；`link` hover 加粗往复 `^[[1;4m` 保持
- 验收：`make test` 120 绿 + `test_tui` 全绿（mermaid 28 项 + sel_session 10 项），辨别两轮红恢复

### §3 阈收口 — 按实测留 1.2× 余量

- `scripts/bench-check.sh` 按 §2 实测新均值再收紧 20%：`SetString 350→280µs / viewport 1800→1400µs / AnsiParse 350000→280000µs`，超线 fail；`StatusStripEscapes 100µs` 保持
- `docs/tui/PERFORMANCE.md §4.1` 表同步更新实测值（69→50µs 目标）与阈，1.2× 余量防抖
- 验收：`make bench-check` 14 项 + 4 阈全 PASS；阈中和改大→1 红恢复

### §4 双轨验收 — tmux 像素保高级感

- `make smoke-tui` 28 轮 + `tmux capture-pane -p` 像素复核三处：K108 padding 两侧留白位移、`mermaid ▀` 半块、`OSC8` 下划线，零回归
- `make check-idle-cpu` 15s 窗口 0.000% 保持（`--rounds 2` min）
- 验收：`bench-check` + `smoke-tui` + `check-idle-cpu` 三绿 + `check-modules 63` + `docs-check`

## 4. 非目标

- 不新增用户面功能/配置键/CLI 旗标
- 不引入 SIMD / core.simd 反哺（K110 A3 已否决）
- 不重构渲染管线批量 diff 合并（A3 已否决）
- D5 watchdog / D6 来源限制维持挂账（单槽超时已覆盖）

## 5. 验收总表

| 维 | 门槛 |
|---|------|
| 性能 | `bench-check` 4 阈全 PASS（280µs / 1400µs / 280000µs / 100µs，1.2×，14 项细分 50µs 目标） |
| 复用度 | 表驱动 256 字节表单源 + 批量 Move 单源（core.tui 双处复用） |
| 稳定性 | 阈中和改大→1 红恢复 + 全量 120 + check-modules 63 + docs-check 绿 |
| 高级感 | 零分配路径高级感 + tmux 三处像素零回归（padding/mermaid/OSC8） |
| 完整性 | PERFORMANCE §4.1 / bench-check / smoke-tui 三处一致 + spec 归档 |

## 6. 风险与回滚

- 表驱动分支错→像素错：由 smoke-tui capture-pane 捕获，任一 UI 回归即回滚 §2
- 阈过紧 flake：由 1.2× 余量 + 中和改大 1 红验证防抖（K110 1.5× 已验，再压 20% 风险可控）
- core 反哺分支污染：worktree 隔离 + `git worktree remove` 清理，main 仅 cherry-pick 单文件
- 任一门测红即回滚单段，不跨段摊改动
