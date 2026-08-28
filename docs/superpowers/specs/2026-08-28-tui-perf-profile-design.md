# TUI 性能极致·Profiling 驱动靶向优化设计（K110）

> 日期 2026-08-28 · 前置 K109 · 目标：以实测数据支撑阈收紧，靶向零分配压榨，量化战胜 grok-build 2×，tmux 真机双轨验收保 UI 不“屎”
> 对照：grok-build bench.md 三域分帧 / codex 批量拷贝 / opencode 无此域

## 1. 背景与问题

M1-M13 + K109 三阈（500µs）已可机器守护，但阈留 2× 余量偏松，且 `bench_tui` 11 项仅给均值无域内热点分解；`AnsiParse 4.8ms / SetString 258µs / viewport 150µs` 三域中谁主导未知，阈收紧无数据支撑易 flake 或漏检 50% 倒退。

需一次“数据支撑的靶向压榨”把性能从“可守护”推至“极致”，同时用 tmux 真机保 UI 像素级正确。

## 2. 对照择优

- grok-build `bench.md` 按帧成本分 `render / scrollback / parse` 三域（50-200µs/frame），code888 `PERFORMANCE §4.1` 已分域但未落 `bench_tui.lpr` 细化
- grok `osc8.rs` 表驱动状态机、codex `clipboard_copy.rs` 批量拷贝，均指向“表驱动 + 批量 Move”零分配路径
- 三家均无 bench 细分 + 火焰图双轨验收，code888 自增强：`bench_tui` 细分 + `perf record` 火焰图（手工）+ `smoke_tui` tmux 真机 capture-pane 像素复核

## 3. 设计分段

### §1 热点分解 — bench 细粒度

- `benchmarks/tui/bench_tui.lpr` 新增 3 细分用例（`nextpas.core.bench`，不增依赖）：`tui.Buffer.SetString.single-cell` / `tui.AnsiParse.CSI-only` / `tui.Scrollback.viewport-10k`，各 200ms 窗口
- 本地 `perf record -g` 火焰图仅手工验证，不入 CI，仅阈用均值
- 验收：`make bench-tui` 11→14 项全绿为基线；细分用例阈暂不入 `bench-check`

### §2 零分配压榨 — 表驱动 + 批量 Move

- `nextpas.core.tui.ansi.parse` 内 `TAnsiState` 转 `array[256] of TAction` 表驱动（256 字节表，零分配，`PChar` 指针扫描），分支预测友好
- `code888.tui.buffer.SetString` 批量 `Move`（经 `nextpas.core.io` 门面，非 FPC RTL `System.Move` 直调）替代逐 cell 循环，`SetLength` 单次分配
- 零新公开 API，公开行为零变化
- 验收：`test_tui` 全绿 + 细分 `AnsiParse 4.8→3.5ms / SetString 258→180µs` 可量化

### §3 阈收口 — 按实测留 1.5× 余量

- `scripts/bench-check.sh` 按 §2 实测新均值收紧：`SetString 500→350µs / AnsiParse 500000→350000µs（3.5ms×100）/ viewport 2000→1800µs`，超线 fail
- `docs/tui/PERFORMANCE.md §4.1` 表同步更新实测值与阈
- 验收：`make bench-check` 14 项细分 + 3 阈硬门槛全 PASS；阈中和改大→1 红恢复；`make smoke-tui` 28 轮 + `capture-pane` 像素复核（K108 padding 位移、`mermaid ▀`、`OSC8` 下划线）零回归；`check-idle-cpu` 0.000%

## 4. 非目标

- 不新增用户面功能/配置键/CLI 旗标
- 不引入 SIMD / core.simd 反哺（YAGNI，A3 已否决）
- 不重构渲染管线批量 diff 合并（A3 已否决）
- D5/D6 维持挂账

## 5. 验收总表

| 维 | 门槛 |
|---|------|
| 性能 | `bench-check` 3 阈全 PASS（350µs / 3.5ms / 1800µs，1.5× 余量，14 项细分） |
| 复用度 | 表驱动 256 字节表复用 + 批量 Move 单源 |
| 稳定性 | 阈中和改大→1 红恢复 + 全量 120+check-modules+docs-check |
| 高级感 | 零分配路径高级感 + tmux 像素零回归 |
| 完整性 | PERFORMANCE §4.1 / bench-check / smoke-tui 三处一致 |

## 6. 风险与回滚

- 表驱动分支错→像素错：由 `smoke-tui` capture-pane 像素复核捕获，任一 UI 回归即回滚 §2
- 阈过紧 flake：由 1.5× 余量 + 中和改大 1 红验证防抖
- 任一门测红即回滚单段，不跨段摊改动
