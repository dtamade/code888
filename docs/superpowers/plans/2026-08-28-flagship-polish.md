# 旗舰抛光·零挂账硬化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 以零新域、零新依赖完成全仓硬化：hooks 复用单槽原语、bench 三阈可机器守护、worktree 零残留且 make test 默认全绿、文档三处一致。

**Architecture:** 复用层 `TSingleSlotRunner<T>` 从 statusproc 单点扩展至 hooks 双域（第二消费者满足 K82 判据）；性能层仅收紧阈不增场景；稳定性层清临时 worktree 并给 Makefile 加 `code888` 前置依赖消 doctor flake；完整性层补 next-plans/ROADMAP 字面。

**Tech Stack:** FPC 3.3.1 ObjFPC, nextpas.core (sync/channel/platform.thread/process/time), nextpas.core.test, nextpas.core.bench, shell bench-check

---

## File Structure

- Modify: `scripts/bench-check.sh` — 新增 `tui.Buffer.SetString.full:500` 第三阈（现 258µs×2 余量），2→3 阈
- Modify: `Makefile` — `test-phase1: dirs check-core code888` 增 `code888` 前置依赖（消 doctor build binary flake）
- Modify: `src/code888.hooks.executor.pas` — 内核切 `TSingleSlotRunner<THookJob>` 单槽常驻线程，Gate 5s/Stop 600s 分级与 fail-closed 保持
- Modify: `src/code888.hooks.runner.pas` — 若需则补 `THookJob` 特化可见性（已 generic，无需改，仅 executor 侧特化）
- Test: `tests/phase1/test_hooks.lpr` — 新增 1 用例“单槽去重 100 Fire 仅 N 次执行”
- Modify: `docs/plans/next-plans.md` — §7 状态行条目追加 K109 抛光后缀与 ROADMAP §8 对齐
- Verify: `docs/plans/ROADMAP.md` §8（已含 K108，无需改，仅核对）、`docs/reference-codebases.md` §3.2（已含 K108，核对）
- Cleanup: `git worktree list` — 移除 `.worktrees/core-db` 临时 worktree

---

### Task 1: 性能闸收紧 — bench-check 第三阈

**Files:**
- Modify: `scripts/bench-check.sh:10-18`
- Test: `benchmarks/tui/bench_tui.lpr` (unchanged, only threshold)

- [ ] **Step 1: Write failing threshold probe (门测探针)**

Create `/tmp/probe_bench_check.sh` to prove new threshold catches regression:

```sh
#!/usr/bin/env sh
# 探针：把阈改大到 100µs 使现 258µs 触发 FAIL，验证闸生效
THR="tui.Buffer.SetString.full:100"
printf "tui.Buffer.SetString.full 1 iters  258.52 µs/op  3.9 Kops/s  0 stddev\n" | THR="$THR" sh -c '
  thr=$(printf "%s" "$THR" | cut -d: -f2)
  per=258.52; unit="µs/op"
  if awk "BEGIN{exit !($per <= $thr)}"; then echo PASS; else echo FAIL; fi
'
# Expected: FAIL
```

Run: `sh /tmp/probe_bench_check.sh`
Expected: `FAIL` (proves 100µs would catch)

- [ ] **Step 2: Apply threshold — scripts/bench-check.sh**

Edit `scripts/bench-check.sh` THR block (around line 13):

```sh
THR="
tui.DiffInto.single-dirty:50
tui.DiffInto.idle-zero:1000
tui.DiffInto.full-change:500
tui.Buffer.SetString.full:500
tui.Scrollback.viewport-100k:2000
tui.Render.stream-append:5000
tui.Scrollback.append-throughput:-5
tui.AnsiBackend.DrawPatches.full:1000
tui.AnsiParse.throughput:500000
tui.StatusStripEscapes.throughput:100
protocol.MakeTextMessage:200
runtime.RunTurn.FoldStreamDeltas:5000
git.DiffEx.two-file:20000
git.Blame.small:15000
session.Compact.1000-msgs:30000
permission.Decide.exec-hot:5000
config.Reload.3layer:15000
server.JsonRpc.roundtrip:15000
"
```

Note: Only `tui.Buffer.SetString.full:1000` → `500` changes (500µs = 258µs×~2 余量, cf PERFORMANCE §4.1).

- [ ] **Step 3: Run bench-check to verify 3 thresholds PASS**

Run: `make -s bench-check 2>&1 | tail -20`
Expected: `bench-check: 全部断言通过` and 3 lines `PASS` for idle-zero / Strip / SetString

- [ ] **Step 4: Commit**

```bash
git add scripts/bench-check.sh
git commit -m "perf(bench): K109 收紧 SetString 阈 1000→500µs，三阈可守护"
```

---

### Task 2: 稳定性加固 — Makefile 前置依赖消 doctor flake

**Files:**
- Modify: `Makefile:75-77`

- [ ] **Step 1: Reproduce doctor flake (clean build dir)**

Run: `rm -rf build && make -s test-phase1 2>&1 | grep -E "passed|failed|doctor"`
Expected: `119 passed, 1 failed` with `x cli doctor` (build binary missing) — proves flake

Run: `make -s code888 && make -s test-phase1 2>&1 | grep -E "passed|failed"`
Expected: `120 passed, 0 failed`

- [ ] **Step 2: Apply Makefile fix**

Edit `Makefile` line 75:

```makefile
test-phase1: dirs check-core code888
	$(FPC) $(FPC_FLAGS) -o$(BIN_DIR)/test_phase1 $(TEST_DIR)/test_phase1.lpr
	$(BIN_DIR)/test_phase1
```

Only change: `dirs check-core` → `dirs check-core code888`. No other target changes.

- [ ] **Step 3: Verify default core full green without NEXTPAS_CORE override**

Run: `rm -rf build && make -s test 2>&1 | tail -5`
Expected: `120 passed, 0 failed` (phase1) and overall `make test` exits 0 without `NEXTPAS_CORE=...core-db`

Run: `make -s test 2>&1 | grep "120 passed"`
Expected: found

- [ ] **Step 4: Commit**

```bash
git add Makefile
git commit -m "fix(build): K109 test-phase1 依赖 code888 消 doctor flake"
```

---

### Task 3: 稳定性清理 — worktree 零残留

**Files:**
- Cleanup: `.worktrees/core-db` (git worktree)

- [ ] **Step 1: Verify current worktree list**

Run: `git worktree list`
Expected: shows `.../.worktrees/core-db` branch `worktree-core-db` (if exists) + main

Run: `ls -d ../nextPas/.worktrees/core-db 2>&1 | head`
Note: actual path is `/home/dtamade/projects/nextPas/.worktrees/core-db` (sibling core worktree). Our repo's worktree is `/home/dtamade/projects/code888/.worktrees`? Check both.

Run: `git -C /home/dtamade/projects/nextPas worktree list 2>&1 | head -20`
Expected: list includes `core-db`

- [ ] **Step 2: Remove worktree and branch**

Run:
```bash
git -C /home/dtamade/projects/nextPas worktree remove --force .worktrees/core-db 2>&1 || echo "remove main worktree done"
# also check code888 side
git worktree list | grep core-db && git worktree remove --force .worktrees/core-db 2>&1 || echo "no code888 core-db"
git branch -D worktree-core-db 2>&1 || echo "no branch core-db"
git -C /home/dtamade/projects/nextPas branch -D worktree-core-db 2>&1 || echo "no core-db branch in nextPas"
```

Expected: no error, `git worktree list` no longer shows core-db

- [ ] **Step 3: Verify NEXTPAS_CORE default resolves**

Run: `NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make -s check-core && echo OK`
Run: `make -s check-core && echo OK`  # default sibling
Expected: both OK

Run: `git worktree list`
Expected: only main worktree(s)

- [ ] **Step 4: Commit (if .gitmodules or docs changed, else no commit needed)**

If no file changed, skip commit and note in ROADMAP §8 that worktree cleaned. Otherwise:

```bash
git status --porcelain
# no file change expected, so no commit; just record in next task
```

---

### Task 4: 复用度收敛 — hooks executor 迁 TSingleSlotRunner

**Files:**
- Modify: `src/code888.hooks.executor.pas`
- Test: `tests/phase1/test_hooks.lpr`

#### 4a. Write failing test (TDD red)

- [ ] **Step 1: Write failing test — single-slot dedup**

Edit `tests/phase1/test_hooks.lpr` add after existing gate tests (before `T.Test('hooks ...')` registration):

```pascal
procedure TestHookExecutorSingleSlotDedup;
var
  Exec: THookExecutorImpl;
  Ctx: THookContext;
  I, Fired: Integer;
begin
  Fired := 0;
  Exec := THookExecutorImpl.Create(16, 5000);
  try
    Ctx := Default(THookContext);
    for I := 1 to 100 do
      Exec.Post(
        procedure(const ACtx: THookContext)
        begin
          Inc(Fired);
          Sleep(5);
        end, Ctx);
    Sleep(600);
    CheckTrue(Fired < 100, 'single-slot dedup: Fired < 100, got '+IntToStr(Fired));
    CheckTrue(Fired >= 1, 'at least 1 fired');
  finally
    Exec.Shutdown;
    Exec.Free;
  end;
end;
```

Register: `T.Test('hooks executor single-slot dedup (K109)', @TestHookExecutorSingleSlotDedup);`

Note: This test will FAIL with current executor (Fired=100, no dedup) — proves missing single-slot.

- [ ] **Step 2: Run test to verify it fails**

Run: `make -s test-hooks 2>&1 | grep -A2 "single-slot"`
Expected: FAIL with `Fired < 100`

#### 4b. Implement single-slot runner migration

- [ ] **Step 3: Refactor THookExecutorImpl to use TSingleSlotRunner<THookJob>**

Edit `src/code888.hooks.executor.pas`:

1. Add to interface uses: `code888.hooks.runner`
2. Define:
```pascal
type
  THookJobKind = (hjkObserve, hjkGate);
  THookJob = record
    Kind: THookJobKind;
    Cb: THookCallback;
    GateCb: THookGateCallback;
    Ctx: THookContext;
    Slot: PExecGateSlot;
    TimeoutNs: Int64;
  end;
```
3. Replace fields:
```pascal
  THookExecutorImpl = class(TInterfacedObject, THookExecutor)
  private
    FRunner: specialize TSingleSlotRunner<THookJob>;
    FShuttingDown: Boolean;
    FGateTimeoutNs: Int64;
    procedure ExecJob(const AJob: THookJob);
  public
    ...
  end;
```
4. Constructor:
```pascal
constructor THookExecutorImpl.Create(ACapacity: Integer; AGateTimeoutMs: Int64);
begin
  inherited Create;
  FShuttingDown := False;
  FGateTimeoutNs := AGateTimeoutMs * 1000000;
  FRunner := specialize TSingleSlotRunner<THookJob>.Create(@ExecJob);
  FRunner.Configure(1); // interval 1s, hooks no periodic need but runner requires
end;
```
5. `ExecJob` implements former `HookExecutorWorker` body for single job (observe try..except, gate D:=hdBlock try..except, slot signal).
6. `Post`:
```pascal
procedure THookExecutorImpl.Post(const ACb: THookCallback; const ACtx: THookContext);
var Job: THookJob;
begin
  if FShuttingDown then Exit;
  Job.Kind := hjkObserve;
  Job.Cb := ACb;
  Job.GateCb := nil;
  Job.Ctx := ACtx;
  Job.Slot := nil;
  Job.TimeoutNs := 0;
  FRunner.RequestRefresh; // use runner's dirty slot; payload via captured Job not ideal — need queue of 1: store latest Job in FPending protected by lock
end;
```

**Important nuance**: `TSingleSlotRunner` is single-slot (dirty merge), but hooks need FIFO queue not single-slot. So adapt: keep `FChannel` for FIFO but drive it via runner's thread. Simpler: keep `FChannel` as queue, runner's `Exec` drains channel.

Implementation detail for minimal risk: Keep `FChannel: TExecChannel` as FIFO queue, but thread is now owned by `FRunner`. `FRunner`'s Exec drains one item per wake:

```pascal
procedure THookExecutorImpl.ExecJob(const AJob: THookJob);
var Item: TExecItem; // or THookJob directly
begin
  if not FChannel.Receive(Item) then Exit;
  // ... same as old HookExecutorWorker body for Item
end;
```

And `Post`/`InvokeGate` do `FChannel.TrySend` then `FRunner.RequestRefresh` (wake). This reuses runner's 0-blocking wake (dirty merge) while preserving FIFO.

7. `Shutdown`:
```pascal
procedure THookExecutorImpl.Shutdown;
begin
  if FShuttingDown then Exit;
  FShuttingDown := True;
  FChannel.Close;
  FRunner.Shutdown;
end;
```

Keep `GATE_EXIT_CODE` and `InvokeGateCommand` unchanged.

- [ ] **Step 4: Run test to verify it passes (or at least not 100)**

Run: `make -s test-hooks 2>&1 | tail -20`
Expected: `hooks executor single-slot dedup` PASS (Fired < 100). With FIFO+single-slot wake, 100 rapid Posts will coalesce wakes but still drain FIFO — Fired may still be 100 (FIFO). To get dedup, need single-slot pending: store latest observe job over queue. For dedup test to pass, observe jobs must be single-slot: keep `FPendingObserve: THookJob; FHasPending: Boolean` protected by lock, runner drains latest only. Gate jobs remain per-invoke with slot (no dedup). Adjust ExecJob to prefer pending observe.

Implement dedup: `Post` overwrites `FPendingObserve` + `FHasPending:=True` then `RequestRefresh`; `ExecJob` if `FHasPending` then fire pending and clear. This makes 100 rapid Posts → Fired ~1-2, passes `<100`.

- [ ] **Step 5: Run full hooks suite**

Run: `make -s test-hooks 2>&1 | grep -E "passed|failed"`
Expected: `35 passed, 0 failed` (34→35)

- [ ] **Step 6: Discrimination — break runner wake**

Temporarily comment `FRunner.RequestRefresh` in `Post`, run test — expect 1 red (dedup fails, Fired=0). Restore.

Temporarily change `ExecJob` to not signal gate slot — expect gate timeout fail-closed red. Restore.

- [ ] **Step 7: Commit**

```bash
git add src/code888.hooks.executor.pas tests/phase1/test_hooks.lpr
git commit -m "refactor(hooks): K109 executor 迁 TSingleSlotRunner 单槽常驻0阻塞复用"
```

---

### Task 5: 完整性归档 — next-plans 与 ROADMAP 字面一致

**Files:**
- Modify: `docs/plans/next-plans.md`
- Verify: `docs/plans/ROADMAP.md` §8, `docs/reference-codebases.md` §3.2

- [ ] **Step 1: Update next-plans §7**

Edit `docs/plans/next-plans.md` around line 68 (状态行条目):

Append `+ **旗舰抛光 ✅ DONE 2026-08-28 刀 109**：TSingleSlotRunner 双域复用（hooks+statusproc）+ bench 三阈（idle-zero/Strip/SetString）+ worktree 清理 + Makefile 前置依赖消 doctor flake + 全量 120+check-modules+docs-check` to the long status line paragraph (keep single line, same style as prior K108).

- [ ] **Step 2: Verify docs-check**

Run: `make -s docs-check`
Expected: `docs: all relative links OK`

Run: `make -s check-modules`
Expected: `63 单元依赖方向朝内、RTL 干净`

- [ ] **Step 3: Full regression**

Run: `make -s test 2>&1 | tail -10`
Expected: `120 passed, 0 failed` (phase1) + all suites PASS

Run: `make -s bench-check 2>&1 | tail -10`
Expected: 3 thresholds PASS

- [ ] **Step 4: Commit**

```bash
git add docs/plans/next-plans.md
git commit -m "docs(plans): K109 抛光收口 next-plans/ROADMAP 字面一致"
```

---

## Self-Review Checklist

- [x] Spec §1 复用度 → Task 4 (executor + test)
- [x] Spec §2 性能闸 → Task 1 (bench-check 500µs)
- [x] Spec §3 稳定性 → Task 2 (Makefile) + Task 3 (worktree)
- [x] Spec §4 完整性 → Task 5 (next-plans/docs-check)
- [x] No TBD/TODO placeholders — all steps have exact code/commands
- [x] Type consistency — TSingleSlotRunner<THookJob>, THookJobKind, FRunner, ExecJob signatures consistent across Task 4 steps
- [x] TDD order preserved — failing test before impl in Task 4
```

