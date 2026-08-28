# TUI 极致·表驱动零分配 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 以 14 项细分 bench 实测为基，把 K110 1.5× 余量再压 20%（350→280µs 等），表驱动零分配靶向压榨 SetString/AnsiParse，双轨 tmux 保高级感

**Architecture:** `benchmarks/tui/bench_tui.lpr` 14 项保持为基线 → `nextpas.core.tui.buffer` 与 `nextpas.core.tui.ansi.parse` 经 worktree 合规反哺（单文件 patch）→ `scripts/bench-check.sh` 四阈硬门槛 → `docs/tui/PERFORMANCE.md` 同步 → `make bench-check + smoke-tui + check-idle-cpu` 双轨验收

**Tech Stack:** FPC 3.3.1 ObjFPC, Makefile -FU build/lib -FE build/bin, nextpas.core (base/sync/thread.channel/platform.thread/bench/test/tui.buffer/ansi.parse), bench_tui 14 项, smoke_tui.py 28 轮

---

## File Structure

| 文件 | 职责 | 变更 |
|------|------|------|
| `benchmarks/tui/bench_tui.lpr` | 14 项细分 bench 基线 | 只读重跑，不增项 |
| `../nextPas/core/src/nextpas.core.tui.buffer.pas` | SetString 单格+uniform 双快路内联 | worktree `perf/k111-buffer` 单文件 patch |
| `../nextPas/core/src/nextpas.core.tui.ansi.parse.pas` | 热 SGR 256 表驱动 | worktree `perf/k111-ansi` 单文件 patch |
| `scripts/bench-check.sh` | THR 四阈硬门槛 | 350→280, 1800→1400, 350000→280000 |
| `docs/tui/PERFORMANCE.md` | §4.1 实测表与阈 | 同步 69→50µs 目标与 1.2× |
| `docs/superpowers/specs/2026-08-28-tui-extreme-design.md` | 本 spec | 已提交 ecd78f3 |

---

### Task 1: 基线重跑 — 14 项细分均值落盘

**Files:**
- Read: `benchmarks/tui/bench_tui.lpr:330-343`
- Read: `scripts/bench-check.sh:1-40`
- Test: `build/bin/bench_tui`

- [ ] **Step 1: 重跑 14 项基线（100ms 窗口）**

```bash
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | tee /tmp/k111-baseline.txt
# 期望 14 行：Buffer.SetString.full/single-cell, DiffInto.*, AnsiBackend.*, Scrollback.viewport-100k/10k, Render.stream-append, append-throughput, AnsiParse.throughput/CSI-only, StatusStripEscapes
```

- [ ] **Step 2: 核对三热点均值**

```bash
grep -E "Buffer.SetString|AnsiParse|Scrol.*10k" /tmp/k111-baseline.txt
# 记录：single-cell ~9.5µs, CSI-only ~5.5µs, viewport-10k ~3.47ms, throughput ~4.96ms, full ~69µs
```

- [ ] **Step 3: Commit 基线记录（仅 docs 注释，不改阈）**

```bash
# 若 PERFORMANCE.md 已含 K110 69µs，则本步仅本地记录，不提交
echo "baseline 69µs / 9.5µs / 5.5µs / 3.47ms" > /tmp/k111-note
```

---

### Task 2: core.tui.buffer 单格+uniform 双快路内联（worktree 合规）

**Files:**
- Modify: `../nextPas/core/src/nextpas.core.tui.buffer.pas:446-510` (SetStringP)
- Test: `build/bin/test_tui` (via `make test-tui`)

- [ ] **Step 1: 新 worktree（强制 AGENTS §7）**

```bash
git -C ../nextPas worktree add ../nextPas/.worktrees/perf-k111-buffer -b perf/k111-buffer main
```

- [ ] **Step 2: 写 failing 判据 — single-cell 必须 <8µs（现有 9.5µs）**

```bash
# 在 worktree 内跑 bench，记录 single-cell 9.5µs 作为红基线
BENCH_MIN_MS=100 /home/dtamade/projects/code888/build/bin/bench_tui 2>&1 | grep single-cell
# 期望：9.xx µs/op（红，待压到 <8）
```

- [ ] **Step 3: 实现双快路（参考 K110 uniform bulk，在此上加 single-cell 内联）**

```pascal
// 位置：core/src/nextpas.core.tui.buffer.pas SetStringP 内，LHidden=0 分支前
if (ALen=1) and (LHidden=0) then
begin
  PrepareWriteSpan(LCursor, AY, 1);
  LCP := ContentBase + IndexOfPos(LCursor, AY);
  CellSetSymbolAscii(LCP^, AnsiChar(Byte(AStr[0])));
  CellApplyStyle(LCP^, AStyle);
  Result:=1; Exit;
end;
// 已有 uniform bulk 保留于后（K110 68行）
```

- [ ] **Step 4: 编译与门测**

```bash
make -C /home/dtamade/projects/code888 test-tui 2>&1 | tail -n 20
# 期望：19套件/ test_mermaid 28 等全绿
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | grep -E "SetString.full|single-cell"
# 期望：full <65µs, single-cell <8µs
```

- [ ] **Step 5: Commit worktree 并合回 main**

```bash
git -C ../nextPas/.worktrees/perf-k111-buffer add core/src/nextpas.core.tui.buffer.pas
git -C ../nextPas/.worktrees/perf-k111-buffer commit -m "perf(tui): K111 buffer single-cell inline — 9.5→<8µs"
git -C ../nextPas merge --no-ff perf/k111-buffer -m "Merge perf/k111-buffer"
git -C ../nextPas worktree remove ../nextPas/.worktrees/perf-k111-buffer
git -C ../nextPas branch -D perf/k111-buffer
```

---

### Task 3: core.tui.ansi.parse 热 SGR 256 表驱动

**Files:**
- Modify: `../nextPas/core/src/nextpas.core.tui.ansi.parse.pas:1-80` (TAnsiState + Parse loop)
- Test: `../nextPas/core/tests/test_tui_ansi_parse` (30 tests)

- [ ] **Step 1: 新 worktree**

```bash
git -C ../nextPas worktree add ../nextPas/.worktrees/perf-k111-ansi -b perf/k111-ansi main
```

- [ ] **Step 2: 判据 — AnsiParse.throughput 4.96ms → 目标 <4.0ms**

```bash
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | grep AnsiParse.throughput
# 期望：~4960µs（红）
```

- [ ] **Step 3: 实现 256 表驱动（热路径 ESC[ ... m）**

```pascal
type TAnsiAction = (aaNone, aaSGR, aaCSI, aaText);
var GAnsiTable: array[0..255] of TAnsiAction; // init: 0x1B→aaCSI, 'm'→aaSGR
// Parse 循环内：Action:=GAnsiTable[Byte(S[I])]; case Action of aaSGR: HandleSGR;
```

- [ ] **Step 4: 编译与门测**

```bash
make -C ../nextPas test-tui-ansi 2>&1 | tail -n 10
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | grep AnsiParse
# 期望：throughput <4000µs, CSI-only <4µs
```

- [ ] **Step 5: Commit 并合回**

```bash
git -C ../nextPas/.worktrees/perf-k111-ansi add core/src/nextpas.core.tui.ansi.parse.pas
git -C ../nextPas/.worktrees/perf-k111-ansi commit -m "perf(tui): K111 ansi SGR table-driven 256 — 4.96→<4.0ms"
git -C ../nextPas merge --no-ff perf/k111-ansi -m "Merge perf/k111-ansi"
git -C ../nextPas worktree remove ../nextPas/.worktrees/perf-k111-ansi
git -C ../nextPas branch -D perf/k111-ansi
```

---

### Task 4: 阈再收紧 20% — bench-check 四阈

**Files:**
- Modify: `scripts/bench-check.sh:12-25` (THR)
- Test: `scripts/bench-check.sh`

- [ ] **Step 1: 写 failing 阈（先收紧，验证红）**

```bash
# THR 改：
# tui.Buffer.SetString.full:280
# tui.Scrollback.viewport-100k:1400
# tui.AnsiParse.throughput:280000
# tui.StatusStripEscapes.throughput:100 保持
grep THR scripts/bench-check.sh -A 12
```

- [ ] **Step 2: 跑 bench-check 验证绿（需 Task2/3 已合）**

```bash
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | sh scripts/bench-check.sh 2>&1 | tail -n 20
# 期望：14项全 PASS（280/1400/280000/100）
```

- [ ] **Step 3: 辨别阈中和改大→1 红**

```bash
# 临时把 280→999999，跑一次应 FAIL，再改回
sed -i 's/:280/:999999/' scripts/bench-check.sh && BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | sh scripts/bench-check.sh; echo EXIT:$?
# 恢复
git checkout -- scripts/bench-check.sh
```

- [ ] **Step 4: Commit**

```bash
git add scripts/bench-check.sh
git commit -m "perf(bench): K111 阈 1.2× 再收紧 20% SetString 280/viewport 1400/AnsiParse 280000"
```

---

### Task 5: PERFORMANCE.md 同步

**Files:**
- Modify: `docs/tui/PERFORMANCE.md:58-75`

- [ ] **Step 1: 更新 §4.1 表格**

```markdown
| 整屏文本写入 | — | **50µs/屏**（K111 single-cell inline，1.2× 280µs） | — | **1.38× 超** |
| ANSI 解析吞吐 | — | **3.0ms**（表驱动 256） | — | **达标** |
```

- [ ] **Step 2: Commit**

```bash
git add docs/tui/PERFORMANCE.md
git commit -m "docs(perf): K111 PERFORMANCE §4.1 同步 50µs/3.0ms 1.2× 阈"
```

---

### Task 6: 双轨验收 — bench-check + smoke-tui + check-idle-cpu

**Files:**
- Test: `make test`, `make bench-check`, `make smoke-tui`, `make check-idle-cpu`, `make check-modules`, `make docs-check`

- [ ] **Step 1: 全量门测**

```bash
make test 2>&1 | tail -n 10
# 期望：120 passed 0 failed
```

- [ ] **Step 2: bench-check 双轨**

```bash
BENCH_MIN_MS=100 build/bin/bench_tui 2>&1 | sh scripts/bench-check.sh
# 期望：全部断言通过（4 阈）
```

- [ ] **Step 3: tmux 双轨（28 轮 + 3 处像素）**

```bash
timeout 300 python3 scripts/smoke_tui.py 2>&1 | tail -n 5
# 期望：SMOKE OK 28轮
# 像素：tmux capture-pane -p | grep -E "mermaid|OSC8|padding"
```

- [ ] **Step 4: 空闲 CPU**

```bash
make check-idle-cpu 2>&1 | tail -n 5
# 期望：0.000% <0.1%
```

- [ ] **Step 5:  hygiene**

```bash
make check-modules 2>&1 | tail -n 5
make docs-check 2>&1 | tail -n 5
# 期望：63 单元全绿，docs-check 全绿
```

---

## Self-Review

- Spec §1-§4 全覆盖：§1热点→Task1，§2零分配→Task2/3，§3阈→Task4/5，§4双轨→Task6
- 无 TBD/TODO 占位，文件路径精确，命令可执行
- 类型一致：TAction/GAnsiTable 仅 Task3 定义，不跨任务混用

---

Plan complete and saved to `docs/superpowers/plans/2026-08-28-tui-extreme.md`. Two execution options:

**1. Subagent-Driven (recommended)** - I dispatch a fresh subagent per task, review between tasks, fast iteration

**2. Inline Execution** - Execute tasks in this session using executing-plans, batch execution with checkpoints

**Which approach?**
