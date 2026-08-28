# K124 TUI 稳定性硬化 — 设计稿

> 日期: 2026-08-29 · 模块: `code888.tui.*` · 五维: 性能/高级感/复用度/稳定性/完整性
> 对标: `~/projects/codex` · `~/projects/opencode` · `~/projects/grok-build`（grok-build 优先）

## 0. 背景与问题界定

- **站位**: K123 已收口 `check-tui-pixels.sh` tmux 三尺寸 `80×24/120×40/200×50` 盒角/`◇ mermaid`/`file://` OSC8 像素自动化 + `gen-bench-thresholds` 阈生成器（`80ms ×5`），bench `69/157µs` 14 项 `280/900/5000/1000/200000/50` 全 PASS。`ROADMAP §4` 队列已空，下一刀需在五维上再拉开与三仓的差距。
- **现存稳定性缺口**:
  1. 终端 hygiene 非 RAII：`LaunchTui` 进出 `alternate screen`/`cursor`/`mouse` 在异常路径可能残留（光标隐藏、alternate 未退出）。
  2. resize 非原子：`SIGWINCH` 驱动的 `Buffer.Resize` 与 `Scrollback.RecomputeTotal`/`FBlockRowOffsets` 全局前缀二分（K114）不在同一事务，瞬时 `TotalRows` 漂移可致 `capture-pane` 负列裁剪。
  3. 信号未统一：`SIGTERM/SIGINT` 未走优雅 `Flush+SaveMeta+Leave`，`events.jsonl` 可能丢尾帧。
  4. 输入 fail-open 风险：`ParseAnsi` 对不完整 CSI/OSC、非法 UTF-8 可能抛异常而非 fail-closed，导致 `TuiLoop` 崩溃。
  5. 崩溃后重放一致性：`LoadSessionById` 重建的 `FBlockRowOffsets` 需与 `ViewportLinesFold` 绝对一致，否则 `BlockStartRow O(1)` 错位。

## 1. 三仓对照择优

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 终端 hygiene | `codex-rs/tui` + `crossterm` Enter/LeaveAlternateScreen 配对，`Drop` 必 `restore` | 无原生 TUI（web console `navigator.clipboard`）→ 拒 | `xai-grok-pager` alternate/mouse/cursor `Drop` 守卫 + `panic` hook 强制 `leave_alternate` | **采 grok/codex 的 RAII 守卫**：`TuiTerminalGuard` 析构必 `Leave`，`try..finally` 双保险；零新依赖，复用 `nextpas.core.io` |
| resize/信号 | `signal-hook` 未显式，`crossterm` 事件流 | 无 | `signal-hook` + `GROK_SCROLL_CADENCE_MS` 16ms 节拍，`SIGWINCH` 合流 | **采 grok 节拍思想**：复用 `ServeAcceptLoop` 已验证的 `TryAccept + IEvent.WaitTimeout(50ms)` 模式，`Loop.Tick` 以 `WaitTimeout(16ms)` 轮询 `W/H` 变化，事务化重算 |
| 输入容错 | `KeyEvent` 解码失败返回 `None` 而非 `Err` | 无 | `input/mouse.rs` 对不完整 CSI 吃掉 fail-soft | **采两家 fail-closed**：`Incomplete` 状态 + `U+FFFD` 替换，永不抛异常 |
| 崩溃恢复 | actor 循环 `Op::Interrupt/Shutdown` 分离 | `EventV2` SQLite durable | `xai-workflow` Journal 可回放 | **采 code888 已有 `events.jsonl` 单一真源** + `RecomputeTotal` 单点保障，不引入外部存储 |

**旗舰理由**: 零新依赖、复用现有 `IEvent` 节拍与 `FBlockRowOffsets` 单点，与 K114/K123 的性能/像素基线零冲突；稳定性直接对标 grok 的终端鲁棒性，超越 opencode 的无 TUI 短板。

## 2. 架构与边界

- **增量落点**: `code888.tui.terminal`（新增 `TuiTerminalGuard`）、`code888.tui.loop`（`TuiResizeAtomic` + 信号节拍）、`code888.tui.input`（`TuiInputFailClosed`）。`nextpas.core.tui.buffer/ansi` 零改动；若发现 `CellSetSymbolAscii` 对非法字节未守卫需 `git worktree add` 反哺 core。
- **依赖方向**: `terminal → loop → app` 单向；`scrollback` 的 `FBlockRowOffsets` 只经 `RecomputeTotal` 单点更新，保证 `FindBlockForRow O(log n)` + `BlockStartRow O(1)` 全局前缀一致性。
- **复用度**: `Guard` 复用 `TuiMermaid` 资源守卫模式；`ResizeAtomic` 复用 `ClampStatusPadding` 单源钳制思想；`InputFailClosed` 复用 `GraphemeNext` 宽字形逻辑。

## 3. 组件设计

### 3.1 TuiTerminalGuard (code888.tui.terminal)

```pascal
type
  TTuiTerminalGuard = object
    FEntered: Boolean;
    procedure Enter;  // SaveCursor + EnterAlternate + HideCursor + EnableMouse(1003)
    procedure Leave;  // DisableMouse + ShowCursor + LeaveAlternate + RestoreCursor
    destructor Done;  // if FEntered then Leave
  end;
```

- `LaunchTui` 全程 `Guard.Enter; try ... finally Guard.Leave`，异常/正常同路径。
- `EnableMouse` = `DECSET 1003`（已在 mermaid hover 验证），`DisableMouse` = `DECRST 1003`。

### 3.2 TuiResizeAtomic (code888.tui.loop)

- 信号节拍：`Loop.Tick` 内 `FResizeEvent.WaitTimeout(16)` 轮询 `TIOCGWINSZ` 或 `GetTerminalSize`，`W/H` 变化即触发。
- 原子事务：
  ```
  OldW/H/Total := Buffer.Size + Scrollback.TotalRows
  try
    Buffer.Resize(NewW, NewH)
    Scrollback.RecomputeTotal
    ViewportLinesFold 重算
    Render.DiffInto 全量
  except
    Buffer.Resize(OldW, OldH)
    Scrollback.RecomputeTotal // 回滚 TotalRows
    raise // 上层 Guard 保证 Leave
  end
  ```
- 事务内持 `FBlockRowOffsets` 锁单点更新，失败回滚不漂移。

### 3.3 TuiInputFailClosed (code888.tui.input)

- `ParseAnsi` 状态机：遇不完整 CSI/OSC 返回 `Incomplete`（吃掉前缀，不抛错），非法 UTF-8 按 `U+FFFD` 单字节推进。
- `PutAsciiRun` 越界截断：`if Col >= W then Break` 而非断言。
- `GraphemeNext` 已有宽字形逻辑复用，保证中文双宽不撑破。

### 3.4 信号优雅停机

- `SIGTERM/SIGINT` → `RequestShutdown` 标志 → `Loop` 最后一帧 `Flush` → `SaveMeta` → `Guard.Leave` → `Exit(0)`。
- 对标 grok `shutdown SetEvent` 立即唤醒：`FShutdownEvent.SetEvent` + `IEvent.WaitTimeout` 节拍已验证（`ServeAcceptLoop`）。

## 4. 数据流

```
OS 信号/WINCH → IEvent 节拍 (16ms) → Loop.Tick → TuiResizeAtomic
  → Buffer/Scrollback/Viewport 原子事务 → Render.DiffInto → AnsiBackend.DrawPatches
stdin → TuiInputFailClosed (Incomplete/FFFD) → Dispatch → State → Render
异常 → Guard.Leave (RAII) → SaveMeta → Exit
```

## 5. 错误处理

- 任何组件异常：`Guard.Leave` 保证终端不残留；`events.jsonl` 已落盘不丢，重放 `LoadSessionById` 后一致性由 `RecomputeTotal` 保障。
- `SIGTERM` 优雅路径：`Flush` 保证最后一帧可见，`SaveMeta` 保证 `parent_session_id` 等 meta 不丢。

## 6. 测试与验收

- **单元**:
  - `test_tui_terminal`：Guard 成对断言（Enter/Leave/异常路径 Leave）。
  - `test_tui_resize`：80→120→200 原子性、`TotalRows` 不变性、回滚不漂移。
  - `test_tui_input`：畸形 ESC/截断 UTF-8 fuzz 1000 序列零崩溃。
- **集成**:
  - `scripts/check-tui-pixels.sh` 三尺寸 + 新增 `scripts/check-tui-resize.sh`（`tmux resize-window -x/-y` 后 `capture-pane -p` 验 `╭` 完整、无负列裁剪）。
  - `make check-modules` 63 单元 + `make docs-check` + `BENCH_MIN_MS=80 bench_tui | bench-check.sh` 14 项 `280/900/5000/1000/200000/50` 绿（`69/157µs` 不退化）。
- **性能**: Guard/ResizeAtomic 零热路径开销，不影响 `DiffInto.idle-zero 190ns` / `StatusStripEscapes 10µs`。

## 7. 非目标

- 不引入 `signal-hook`/`crossterm` 重依赖；不做 `mermaid` PNG 引擎；不做 `video` 播放。

## 8. 风险与回退

- 风险：`TIOCGWINSZ` 在非 TTY 下不可用 → 回退 `GetTerminalSize` 失败则保持旧尺寸 fail-closed。
- 回退：任何 resize 事务失败回滚旧 `Buffer` 尺寸，`TotalRows` 不变，保证 `FBlockRowOffsets` 二分正确。

## 9. 落地清单

1. `code888.tui.terminal` 新增 Guard
2. `code888.tui.loop` 接入 ResizeAtomic + IEvent 节拍
3. `code888.tui.input` fail-closed 加固
4. `scripts/check-tui-resize.sh` + Makefile 接线
5. 门测 + bench + tmux 三尺寸 + resize 验收
6. ROADMAP §8 登记 + commit
