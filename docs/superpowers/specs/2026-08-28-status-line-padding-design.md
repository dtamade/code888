# K108 设计：状态行 padding 0..16 高级感

> 日期 2026-08-28 · 基于 K106/K107 · 目标：兑现 grok `status_line.padding` ≤16/侧，补高级感留白

## 对照
- grok-build `status_config.rs:MAX_PADDING_PER_SIDE=16`, `padding()` 钳 0..16，默认 0，`is_default` 零回归
- codex/opencode 无

## 决策
- 配置键 `status_line_padding` int 0..16，缺省 0，`>16` 钳 16，`<0` 钳 0，坏值回退 0
- 状态 `TTuiState.StatusPadding: Integer`，reducer 单源，`TuiStateInit` 0
- 渲染 `TuiSession.RenderStatusLine` 两侧留白：`LX0+=pad`, `LXMax-=pad`，截断以 `LXMax-LX0` 为宽
- 复用：`ClampStatusPadding` 纯函数，launch 与 ApplyStatusLine 共用
- 稳定性：越界钳制，负宽时空行
- 完整性：挂账 padding 清项
