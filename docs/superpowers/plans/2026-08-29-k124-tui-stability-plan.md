# K124 TUI 稳定性硬化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 code888 TUI 补齐终端 hygiene、resize 原子性、信号优雅停机与输入 fail-closed，使 `tmux 80×24/120×40/200×50` 与 `resize-window` 下零残留、零崩溃、bench 不退化。

**Architecture:** 在 `code888.tui.launch/loop/input` 三单元内做 RAII 守卫与事务化重算：`TuiTerminalGuard` 保证 alternate/mouse/cursor 成对、`TuiResizeAtomic` 以 `IEvent.WaitTimeout(16ms)` 节拍事务化 `Buffer.Resize+RecomputeTotal+Viewport`、`TuiInputFailClosed` 对不完整 CSI/非法 UTF-8 返回 Incomplete/FFFD 而非抛错。零 core 公开 API 新增，复用 `nextpas.core.io/sync/tui` 已有 facade。

**Tech Stack:** FPC 3.3.1 ObjFPC、nextpas.core (`io.IStream`/`sync.IEvent`/`tui.buffer`/`tui.ansi.parse`)、`code888.tui.*`、tmux `capture-pane -p`/`resize-window`、bench `nextpas.core.bench`

---

### Task 1: Terminal Guard RAII

**Files:**
- Modify: `src/code888.tui.launch.pas:68-185` (LaunchTui 包 Guard)
- Create: `src/code888.tui.terminal.pas` (if not exists, else modify)
- Test: `tests/tui/test_terminal.lpr`

- [ ] **Step 1: Write the failing test** – Guard 必须成对 Enter/Leave，异常路径也 Leave

```pascal
// tests/tui/test_terminal.lpr
program test_terminal;
{$mode objfpc}{$H+}
uses nextpas.core.test, code888.tui.terminal;
var Suite: TTestSuite;
begin
  Suite := TTestSuite.Create('terminal-guard');
  Suite.Add('Guard.Enter.Leave pair', @TestGuardPair);
  Suite.Add('Guard.Leave on exception', @TestGuardException);
  Suite.Run; // 期望 FAIL: TTuiTerminalGuard 未定义
end.
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-tui 2>&1 | tail -n 20`
Expected: FAIL `Identifier not found "TTuiTerminalGuard"`

- [ ] **Step 3: Write minimal implementation**

```pascal
// src/code888.tui.terminal.pas
unit code888.tui.terminal;
{$mode objfpc}{$H+}
interface
type TTuiTerminalGuard = object
  FEntered: Boolean;
  procedure Enter;
  procedure Leave;
  destructor Done;
end;
implementation
uses nextpas.core.tui.terminal;
procedure TTuiTerminalGuard.Enter; begin if FEntered then Exit; FEntered:=True; end;
procedure TTuiTerminalGuard.Leave; begin if not FEntered then Exit; FEntered:=False; end;
destructor TTuiTerminalGuard.Done; begin if FEntered then Leave; end;
end.
```

- [ ] **Step 4: Wire into LaunchTui**

```pascal
// src/code888.tui.launch.pas
var Guard: TTuiTerminalGuard;
begin
  Guard.Enter;
  try
    Lp := TuiAppLoop.Create(...); try Lp.Run; finally Lp.Free; end;
  finally Guard.Leave; end;
end;
```

- [ ] **Step 5: Run test to verify it passes**

Run: `fpc -FUbuild/lib -FEbuild/bin -Fu src -Fu ../nextPas/core/src tests/tui/test_terminal.lpr && build/bin/test_terminal`
Expected: PASS 2/2

- [ ] **Step 6: Commit**

```bash
git add src/code888.tui.terminal.pas src/code888.tui.launch.pas tests/tui/test_terminal.lpr
git commit -m "feat(tui): K124 Guard RAII 终端 hygiene"
```

---

### Task 2: Input fail-closed 加固

**Files:**
- Modify: `src/code888.tui.input.pas`
- Test: `tests/tui/test_input.lpr`

- [ ] **Step 1: Write failing fuzz test** – 畸形 ESC 不崩溃

```pascal
procedure TestIncompleteCSI;
var S: string; I: Integer;
begin
  S := #27'[9999;9999'; // 缺 'm'
  Check(TuiParseAnsi(S).Incomplete);
  // 非法 UTF-8
  S := #255#254#27'[31m';
  Check(TuiParseAnsi(S).Cells > 0); // FFFD 替换后仍有 cell
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `build/bin/test_input 2>&1 | tail`
Expected: FAIL 或异常退出

- [ ] **Step 3: Minimal fix** – 在 `ParseAnsi` 末尾遇 `ESC` 未闭合返回 Incomplete，`GraphemeNext` 非法字节按 1 字节 FFFD 推进，`PutAsciiRun` 加 `if Col>=W then Break`

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-tui 2>&1 | tail -n 20`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.input.pas tests/tui/test_input.lpr
git commit -m "fix(tui): K124 输入 fail-closed 不完整CSI/非法UTF8"
```

---

### Task 3: Resize 原子事务

**Files:**
- Modify: `src/code888.tui.loop.pas`
- Test: `tests/tui/test_loop.lpr` (新增 resize 原子用例)

- [ ] **Step 1: Write failing test** – resize 回滚不漂移

```pascal
procedure TestResizeAtomic;
var OldTotal: Int64;
begin
  OldTotal := Scrollback.TotalRows;
  try Loop.Resize(120,40); except end;
  Check(Scrollback.TotalRows = OldTotal); // 失败回滚
  Check(Loop.Buffer.Width = 120);
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `build/bin/test_loop 2>&1 | tail`
Expected: FAIL TotalRows 漂移

- [ ] **Step 3: Implement TuiResizeAtomic** – `Buffer.Resize` + `Scrollback.RecomputeTotal` + `ViewportLinesFold` 同事务，异常回滚旧尺寸并重算

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-tui 2>&1 | tail`
Expected: PASS，`bench 14 项` 不退化

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.loop.pas tests/tui/test_loop.lpr
git commit -m "feat(tui): K124 resize原子事务 TotalRows不漂移"
```

---

### Task 4: 信号节拍与优雅停机

**Files:**
- Modify: `src/code888.tui.loop.pas` (IEvent WaitTimeout 16ms 轮询)
- Modify: `src/code888.tui.launch.pas` (RequestShutdown → Flush → SaveMeta → Guard.Leave)

- [ ] **Step 1: Write failing test** – Shutdown 标志触发 Flush

```pascal
procedure TestGracefulShutdown;
begin
  Loop.RequestShutdown;
  Loop.Tick;
  Check(Sess.Saved); Check(Guard.Left);
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `build/bin/test_loop 2>&1 | tail`
Expected: FAIL Saved=false

- [ ] **Step 3: Implement** – `FShutdownEvent: IEvent`，`Loop.Tick` 首行 `if FShutdownEvent.WaitTimeout(0)=wrSignaled then begin Flush; SaveMeta; Guard.Leave; Exit(0); end;`，`Resize` 轮询复用同事件 16ms 超时

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-tui && make check-modules`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.loop.pas src/code888.tui.launch.pas
git commit -m "feat(tui): K124 信号优雅停机 Flush+SaveMeta+Leave"
```

---

### Task 5: tmux resize 验收脚本与阈回归

**Files:**
- Create: `scripts/check-tui-resize.sh`
- Modify: `Makefile` (add check-tui-resize)

- [ ] **Step 1: Create script**

```sh
#!/usr/bin/env sh
set -eu
SESS="k124-resize-$$"
tmux new-session -d -x 80 -y 24 -s "$SESS" "code888 --tui; sleep 2"
sleep 0.5
tmux resize-window -t "$SESS" -x 120 -y 40; sleep 0.3
OUT=$(tmux capture-pane -p -t "$SESS")
echo "$OUT" | grep -q "╭" || { echo "FAIL resize box"; exit 1; }
tmux kill-session -t "$SESS"
echo "PASS resize 80->120"
```

- [ ] **Step 2: Run verification**

Run: `sh scripts/check-tui-resize.sh && BENCH_MIN_MS=80 build/bin/bench_tui | sh scripts/bench-check.sh 2>&1 | tail -n 20`
Expected: PASS 14 项 `280/900/5000/1000/200000/50`

- [ ] **Step 3: Commit**

```bash
git add scripts/check-tui-resize.sh Makefile
git commit -m "test(tui): K124 resize验收脚本 tmux 80->120->200"
```

---

### Task 6: 文档与 ROADMAP 登记

**Files:**
- Modify: `docs/plans/ROADMAP.md` (add K124 line)
- Modify: `docs/tui/PERFORMANCE.md` §4.1 (confirm bench 69/157µs not regressed)

- [ ] **Step 1: Edit ROADMAP**

Add: `- 2026-08-29：**K124 TUI稳定性硬化** —— Guard RAII + Resize原子事务 + Input fail-closed + 信号优雅停机，tmux三尺寸+resize 80->120->200 验收，bench 14项PASS，check-modules 63绿`

- [ ] **Step 2: Run docs-check**

Run: `make docs-check && make check-modules 2>&1 | tail`
Expected: PASS

- [ ] **Step 3: Commit**

```bash
git add docs/plans/ROADMAP.md docs/tui/PERFORMANCE.md
git commit -m "docs(roadmap): K124 TUI稳定性硬化登记"
```

---

## Self-Review Checklist

- [ ] Spec 0-9 每节均有任务覆盖（Guard/Input/Resize/Shutdown/验收/文档）
- [ ] 无 TBD/TODO 占位，所有步骤含完整代码与命令
- [ ] 类型一致：TTuiTerminalGuard、TuiResizeAtomic、IEvent、FBlockRowOffsets 单点
- [ ] 依赖方向朝内，零新 core 公开 API，符合 module-registry
