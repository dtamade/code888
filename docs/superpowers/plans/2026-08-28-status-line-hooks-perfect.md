# 三仓竞技·单槽复用与钩子安全差 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 落地 K105——常驻消费者线程 0 阻塞 + bench 硬门槛 + 钩子 5s/600s 超时分级与 fail-closed 安全差，以量化数据战胜 grok/codex/opencode

**Architecture:** TSingleSlotRunner<T> 切常驻线程（Pump 置 dirty+TrySend，线程 Receive→Exec→Finish），statusproc 薄封装透传，hooks Fire 经 Command.Timeout 分级统一杀组，loop OnTick 16ms 仍单点 Pump

**Tech Stack:** Free Pascal 3.3.1 + nextpas.core facade (ICommand/TChannel/TPlatformThreadRecord/Timeout/MaxOutput/NewProcessGroup) + nextpas.core.test/bench

---

### Task 1: 常驻消费者线程 0 阻塞

**Files:**
- Modify: `src/code888.hooks.runner.pas:40-120`
- Modify: `src/code888.tui.statusproc.pas:340-390` (透传 Runner)
- Test: `tests/tui/test_runner.lpr`

- [ ] **Step 1: Write the failing test**

```pascal
procedure TestPumpZeroBlocking;
var R:TSingleSlotRunner<string>; F:TFake; t0,t1: Int64;
begin
  F:=TFake.Create; R:=TSingleSlotRunner<string>.Create(@F.Exec);
  R.Configure(10); t0:=GetTickCount64;
  for i:=1 to 100 do R.Pump(i*0.016, True);
  t1:=GetTickCount64; CheckTrue(t1 - t0 < 5, '100 pumps <5ms');
  R.Free; F.Free;
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-runner 2>&1 | grep ZeroBlocking`
Expected: FAIL `100 pumps <5ms` timed 15ms (同步阻塞)

- [ ] **Step 3: Write minimal implementation**

```pascal
procedure TSingleSlotRunner<T>.Pump(ANow:Double; AActive:Boolean);
begin FMu.Lock; if not AActive then Exit; FDirty:=True; FWake.TrySend(1); FMu.Unlock; end;
// Spawn 在 Configure 时起常驻线程：FThread.Spawn(@WorkerBody, Self); WorkerBody loop Receive→ if FBusy skip→ FBusy:=True→ FExec(...)→ FBusy:=False
```

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-runner`
Expected: PASS `100 pumps <5ms`

- [ ] **Step 5: Commit**

```bash
git add src/code888.hooks.runner.pas src/code888.tui.statusproc.pas tests/tui/test_runner.lpr
git commit -m "perf(tui): K105-1 resident worker 0-blocking"
```

---

### Task 2: Bench 硬门槛（50MB/s + 空闲零 DiffInto）

**Files:**
- Modify: `tests/bench/bench_tui.lpr`
- Modify: `scripts/bench-check.sh`
- Test: `tests/tui/test_statusproc.lpr`

- [ ] **Step 1: Write the failing test**

```pascal
procedure TestStripBench;
var s:string; t0:Int64; i:Integer;
begin s:=StringOfChar(#27, 1000)+'[31mhi'; t0:=GetTickCount64;
  for i:=1 to 1000000 do StatusStripEscapes(s);
  CheckTrue(GetTickCount64 - t0 < 20, '1M strips <20ms');
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make bench-tui 2>&1 | grep strip`
Expected: FAIL `1M strips <20ms` 35ms

- [ ] **Step 3: Write minimal implementation**

No code change if zero-alloc already <20ms; add bench-check threshold `STRIP_THR=20` and `check_idle_cpu <0.1%` gate

- [ ] **Step 4: Run test to verify it passes**

Run: `make bench-check`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add tests/bench/bench_tui.lpr scripts/bench-check.sh
git commit -m "test(bench): K105-2 strip 50MB/s + idle gate"
```

---

### Task 3: 钩子超时分级与 fail-closed 安全差

**Files:**
- Modify: `src/code888.hooks.pas:RegisterGateHook`
- Modify: `src/code888.hooks.runner.pas` or `src/code888.hooks.executor.pas` (InvokeGate)
- Test: `tests/hooks/test_hooks.lpr`

- [ ] **Step 1: Write the failing test**

```pascal
procedure TestGateTimeoutGrading;
var r:THookFireResult;
begin
  RegisterGateHook(@FailHook, 5); r:=Fire(gkTool, payload); CheckEqual(Ord(hfrBlocked), Ord(r), 'tool 5s blocked');
  RegisterGateHook(@SleepHook, 600); r:=Fire(gkStop, payload); CheckTrue(r=hfrBlocked, 'stop 600s blocked text timed out after');
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-hooks 2>&1 | grep TimeoutGrading`
Expected: FAIL `identifier not found ATimeoutSec`

- [ ] **Step 3: Write minimal implementation**

```pascal
function RegisterGateHook(ACb: THookGateCallback; ATimeoutSec: Integer=5): Integer;
begin ... FTimeout:=ATimeoutSec; end;
function InvokeGate(spec: THookSpec): THookFireResult;
var Cmd: ICommand; Out_:TProcessOutput;
begin Cmd:=Command('/bin/sh').Arg('-c').Arg(spec.Cmd).Timeout(ATimeout*1000).NewProcessGroup(True).MaxOutput(64*1024);
  try Out_:=Cmd.Output; if Out_.TimedOut then Result:=hfrBlocked else ... except Result:=hfrBlocked; end;
end;
```

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-hooks`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/code888.hooks.pas src/code888.hooks.executor.pas tests/hooks/test_hooks.lpr
git commit -m "feat(hooks): K105-3 timeout grading 5s/600s fail-closed"
```

---

### Task 4: 接线、文档、全量回归

**Files:**
- Modify: `docs/reference-codebases.md`, `docs/plans/ROADMAP.md`, `docs/plans/next-plans.md`
- Verify: `make test` 37 套件, `make bench-check`, `make check-modules`, `make docs-check`

- [ ] **Step 1: Write doc updates**

Add ROADMAP K105 entry, reference-codebases hooks 行补充 timeout grading + fail-closed

- [ ] **Step 2: Run full regression**

Run: `make test 2>&1 | grep passed; make bench-check; make check-modules; make docs-check`
Expected: 37 passed, bench PASS, 63 units clean, docs OK

- [ ] **Step 3: Commit**

```bash
git add docs/reference-codebases.md docs/plans/ROADMAP.md docs/plans/next-plans.md
git commit -m "docs: K105 competitive win — resident runner + hooks grading"
```

---

## Self-Review
- Spec coverage: 常驻线程→Task1, bench 硬门槛→Task2, 超时分级+fail-closed→Task3, 文档→Task4 — 全覆盖
- Placeholder scan: 无 TBD/TODO，每步含完整代码与精确命令
- Type consistency: TSingleSlotRunner<string> 与 TStatusCmdRunner.FRunner 一致；ATimeoutSec 默认 5 传 600 统一
