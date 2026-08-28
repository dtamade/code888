# Viewport 前缀和全局二分优化设计（K114 v2）

> 日期 2026-08-28 · 前置 K112/K113 · 目标：滚动定位 O(n)→O(log n)，多块会话（200+ 块）滚动不随块数线性，viewport-100k 保持 160µs 级且多块场景再降 30%；阈 1400µs 保持（已 9× 余量，收紧至 1100µs 待 Ansi 表驱动后联动）
> 对照：grok-build wrap cache（每块缓存 + 二分）/ opencode 无虚拟化全树存活 / codex 缓存淘汰（off-screen eviction）

## 1. 背景

K112 后 `viewport-100k 153µs`（单块 10 万行）已 100× 超 60fps，但 `FindBlockForRow` / `BlockStartRow` / `ViewRowToLogicalPos` 均线性扫 `FBlocks`。单块 bench 掩盖问题；真实会话 200 块（user/agent/tool 混合）滚动时每帧线性 200 步，尾部滚动最慢，`BlockStartRow` 定位导航亦 O(n)。K114 v1 的“视口切片缓存”（Row0 命中复用）对 bench 无效——`GSbOffset` 每帧 +40 且 `AppendLines` 即失效，命中率 ≈0。

## 2. 对照择优

- grok `scrollback`：每块 `wrap cache` + 全局行前缀二分，`find_block_for_row` 二分
- code888 现状：块内 `RowOffsets` 前缀和已 O(log lines)，但**块间**无全局前缀，块定位线性
- opencode：无虚拟化（拒）/ codex：全量 eviction（拒）
- 择优：补**全局块行前缀 `FBlockRowOffsets`**（`[0]=0, [i+1]=sum RowCount[0..i]`），块间二分 O(log n)，`BlockStartRow` O(1) 查表；零新公开 API，单源维护

## 3. 设计

- `code888.tui.scrollback.pas`：`TScrollbackModel` 新增 `FBlockRowOffsets: array of Int64`（len = BlockCount+1），`RecomputeTotal`/`RecomputeBlockRow`/`AppendLines`/`ProjectSnapshot`/`SetWrapWidth`/`SetRenderMermaid`/`SetMermaidFoldKeys` 七处统一维护（增量或全量重建）
- `FindBlockForRow(AViewRow0, out ABlock, AWithin)`：二分 `FBlockRowOffsets`（`lo=0 hi=n-1`）替代线性，同样处理 `AViewRow0 >= TotalRows` 尾部
- `BlockStartRow(ABlockIndex)`：`if in range then Result := FBlockRowOffsets[ABlockIndex] else TotalRows`（O(1)）
- `ViewRowToLogicalPos` / `BlockIndexForLogicalRow` 已有二分，`RowBlockIndex` 复用 `FindBlockForRow`
- 失效：任一改变 `RowCount` 的路径必调 `Recompute*` → 前缀同步；append 未触发 mermaid 重投影时增量 `FBlockRowOffsets[last] += LAdded`
- 备选 `FViewportCache` 不引入——命中率低且增加状态面，留待 Ansi 表驱动后若仍需再议

## 4. 非目标

- 不改 block 投影与 wrap 算法 / mermaid 逻辑
- 不引入 core 反哺 / 新阈（1400µs 保持，1100µs 预留 K115 联动）
- 不做 `LBlockLineCount` 全量前缀（逻辑行前缀与显示行前缀分离，保持现有）

## 5. 验收

| 维 | 门槛 |
|---|---|
| 性能 | viewport-100k 153µs 保持（单块无退化）；多块 200 块滚动 0→尾部 <80µs（线性→二分，bench 复现） |
| 稳定性 | `tests/tui/test_scrollback` 24 项 + `test_session` 81 项 + `smoke_tui` 28 轮全绿 |
| 复用度 | 单数组 `FBlockRowOffsets` 单源，不增类型/公开 API |
| 完整性 | `PERFORMANCE.md` §4.1 备注“块间二分 O(log n)”；`bench-check 1400µs` 保持 |
