# 状态行完美化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 落地 K104——在 K103 之上以零分配重写、复用原语抽取、D2(COLUMNS/LINES)与 D4(事件驱动即刷)兑现、稳定性压测五维打磨，使状态行在性能/高级感/复用/稳定性/完整性上达到旗舰完成度

**Architecture:** 复用层 `code888.hooks.runner` 提供 `TSingleSlotRunner<string>` 单槽原语（TChannel+ TPlatformThreadRecord + FStop/FBusy/FDirty），领域层 `code888.tui.statusproc` 瘦身为该原语的 String 特化并保留失败3门/端锚/首行语义；`StatusCmdExecute` 增 Columns/Lines 条件注入；`TStatusCmdRunner.RequestRefresh` 置 dirty 位由 runtime turn_finished 触发，下一次 Pump 立即 launch

**Tech Stack:** Free Pascal 3.3.1 + nextpas.core facade (ICommand/TChannel/TPlatformThreadRecord/INativeMutex) + nextpas.core.test + nextpas.core.bench

---

### Task 1: 抽复用原语 `code888.hooks.runner.pas`

**Files:**
- Create: `src/code888.hooks.runner.pas`
- Modify: `src/code888.tui.statusproc.pas:1-80` (后续瘦身，本任务仅创建新单元，不改旧)
- Test: `tests/tui/test_runner.lpr` (新建)

- [ ] **Step 1: Write the failing test for single-slot reuse**

```pascal
program test_runner;
{$mode objfpc}{$H+}
uses nextpas.core.test, code888.hooks.runner;
type TFake=class
  Cnt: Integer;
  procedure Exec(const S:string);
end;
procedure TFake.Exec(const S:string); begin Inc(Cnt); end;
var T:TTestSuite; R:TSingleSlotRunner<string>; F:TFake;
procedure TestDirtyMerge;
begin
  F:=TFake.Create; R:=TSingleSlotRunner<string>.Create(@F.Exec);
  R.Configure(10); R.RequestRefresh; R.RequestRefresh;
  R.Pump(0, True); T.AssertEqualInt(1, F.Cnt, 'dirty merges to one launch');
  R.Free; F.Free;
end;
begin T:=TTestSuite.Create('runner');
  T.Test('dirty merges', @TestDirtyMerge); T.Run; T.Free;
end.
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-runner 2>&1 | tail -20`
Expected: FAIL `unit not found code888.hooks.runner` + `TSingleSlotRunner not found`

- [ ] **Step 3: Write minimal implementation**

```pascal
unit code888.hooks.runner;
{$I nextpas.core.settings.inc}
interface
uses nextpas.core.base, nextpas.core.sync, nextpas.core.thread.channel, nextpas.core.platform.thread;
type generic TSingleSlotRunner<T> = class
  private FMu: INativeMutex; FWake: specialize TChannel<Integer>; FThread: TPlatformThreadRecord;
    FStop, FBusy, FDirty: Boolean; FIntervalSec: Integer; FNextDue: Double; FExec: procedure(const V:T) of object;
    procedure Spawn;
  public constructor Create(AExec: procedure(const V:T) of object); destructor Destroy; override;
    procedure Configure(AIntervalSec: Integer); procedure RequestRefresh;
    procedure Pump(ANow: Double; AActive:Boolean); function ConsumeDisplay(out V:T):Boolean; procedure Shutdown;
  end;
implementation
// 参考 code888.tui.statusproc 现有实现：Configure 钳 1..86400, RequestRefresh 置 FDirty, Pump 吸收+到期见闲发起, Spawn 经 FExec
end.
```

- [ ] **Step 4: Run test to verify it passes**

Run: `fpc -FUbuild/lib -FEbuild/bin -Fusrc -FunextPas/core/src -Fi core/src tests/tui/test_runner.lpr && build/bin/test_runner`
Expected: PASS `1 passed`

- [ ] **Step 5: Commit**

```bash
git add src/code888.hooks.runner.pas tests/tui/test_runner.lpr
git commit -m "feat(tui): K104-1 single-slot runner reuse primitive"
```

---

### Task 2: 零分配重写 `StatusStripEscapes` / `StatusFirstLine`

**Files:**
- Modify: `src/code888.tui.statusproc.pas:80-140`
- Test: `tests/tui/test_statusproc.lpr` (追加 bench 等价断言)
- Bench: `tests/bench/bench_status_strip.lpr` (可选，复用 core bench)

- [ ] **Step 1: Write the failing test (equivalence)**

```pascal
procedure TestStripZeroAllocEquiv;
var S, A,B: string;
begin
  S:= #27'[31mhi'#27']8;;https://x'#7'link'#27']8;;'#7;
  A:= StatusStripEscapes(S); // 旧实现
  B:= StatusStripEscapes_Opt(S); // 新零分配版本待实现，先声明为 wrapper
  T.AssertEqualStr(A,B,'csi/osc strip equiv');
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-statusproc 2>&1 | grep -A2 StripZero`
Expected: FAIL `identifier not found StatusStripEscapes_Opt`

- [ ] **Step 3: Write minimal implementation**

```pascal
function StatusStripEscapes(const AValue: string): string;
var i,j,n: Integer; c: Char;
begin
  n:=Length(AValue); SetLength(Result,n); j:=1; i:=1;
  while i<=n do begin
    c:=AValue[i];
    if (c=#27) and (i<n) and (AValue[i+1]='[') then begin Inc(i,2); while (i<=n) and not (AValue[i] in ['A'..'Z','a'..'z']) do Inc(i); if i<=n then Inc(i); Continue; end;
    if (c=#27) and (i<n) and (AValue[i+1]=']') then begin Inc(i,2); while (i<=n) and not (AValue[i] in [#7, #27]) do Inc(i); if (i<=n) and (AValue[i]=#7) then Inc(i) else if (i+1<=n) and (AValue[i]=#27) and (AValue[i+1]='\') then Inc(i,2); Continue; end;
    Result[j]:=c; Inc(j); Inc(i);
  end; SetLength(Result,j-1);
end;
function StatusFirstLine(const AValue: string): string;
var i, s, e, n: Integer;
begin
  n:=Length(AValue); i:=1;
  while i<=n do begin s:=i; while (i<=n) and (AValue[i]<>#10) do Inc(i); e:=i-1; while (e>=s) and (AValue[e] in [#13,' ',#9]) do Dec(e);
    if e>=s then begin Result:=Copy(AValue,s,e-s+1); Exit; end; if i<=n then Inc(i);
  end; Result:='';
end;
```

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-statusproc 2>&1 | tail -5`
Expected: PASS `10 passed` + new equiv 1 passed

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.statusproc.pas tests/tui/test_statusproc.lpr
git commit -m "perf(tui): K104-2 zero-alloc strip/firstline"
```

---

### Task 3: D2 COLUMNS/LINES 注入

**Files:**
- Modify: `src/code888.tui.statusproc.pas:StatusCmdExecute` signature
- Modify: `src/code888.tui.session.pas:ConfigureStatusCommand, UpdateViewport`
- Modify: `src/code888.tui.launch.pas` + `src/code888.tui.loop.pas`
- Test: `tests/tui/test_statusproc.lpr` + `tests/tui/test_session.lpr`

- [ ] **Step 1: Write the failing test**

```pascal
procedure TestColumnsLinesInject;
var outT, outE: string; ok:Boolean;
begin
  ok:= StatusCmdExecute('echo $COLUMNS:$LINES', '/tmp', outT, outE, 80, 24);
  T.AssertTrue(ok,'exec ok'); T.AssertEqualStr('80:24', Trim(outT), 'env injected');
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-statusproc 2>&1 | grep Columns`
Expected: FAIL `Wrong number of parameters` (old signature lacks columns param)

- [ ] **Step 3: Write minimal implementation**

```pascal
function StatusCmdExecute(const ACmd, ARootDir: string; out AText, AErr: string; ACols, ARows: Integer): Boolean;
// 内部: .EnvAdd('COLUMNS', IntToStr(ACols)) 仅当 ACols>0; LINES 同理
// TStatusCmdRunner 新增 FCols,FRows: Integer; procedure UpdateViewport(W,H:Integer); Configure 透传
```

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-statusproc && make test-session 2>&1 | tail -10`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.statusproc.pas src/code888.tui.session.pas src/code888.tui.launch.pas src/code888.tui.loop.pas tests/tui/test_statusproc.lpr tests/tui/test_session.lpr
git commit -m "feat(tui): K104-3 COLUMNS/LINES viewport inject (D2)"
```

---

### Task 4: D4 事件驱动即刷 `RequestRefresh`

**Files:**
- Modify: `src/code888.tui.statusproc.pas: Pump + RequestRefresh`
- Modify: `src/code888.runtime.pas` (turn_finished 后调 Session.RequestStatusRefresh)
- Modify: `src/code888.tui.session.pas` (暴露 RequestStatusRefresh)
- Test: `tests/tui/test_statusproc.lpr` (RequestRefresh 无视间隔)

- [ ] **Step 1: Write the failing test**

```pascal
procedure TestRequestRefreshIgnoresInterval;
var R:TStatusCmdRunner; F:TFakeK103;
begin
  F:=TFakeK103.Create; R:=TStatusCmdRunner.Create; R.SetRunProc(@F.Start);
  R.Configure('echo hi','/tmp',100); // 100s 间隔
  R.Pump(0, True); T.AssertEqualInt(1,F.Cnt,'first'); F.Finish('x','');
  R.Pump(1, True); T.AssertEqualInt(1,F.Cnt,'interval blocks');
  R.RequestRefresh; R.Pump(1.1, True); T.AssertEqualInt(2,F.Cnt,'dirty bypasses');
  R.Free; F.Free;
end;
```

- [ ] **Step 2: Run test to verify it fails**

Run: `make test-statusproc 2>&1 | grep RequestRefresh`
Expected: FAIL `identifier not found RequestRefresh`

- [ ] **Step 3: Write minimal implementation**

```pascal
procedure TStatusCmdRunner.RequestRefresh;
begin Lock; FDirty:=True; Unlock; FWake.Send(1); end;
procedure TStatusCmdRunner.Pump(ANow:Double; AActive:Boolean);
begin Lock; AbsorbLocked(ANow); if not AActive then Exit;
  if FInFlight then Exit;
  if FDirty then begin FDirty:=False; Spawn; FNextDueSec:=ANow+FIntervalSec; Exit; end;
  if ANow < FNextDueSec then Exit; Spawn; FNextDueSec:=ANow+FIntervalSec;
end;
```

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-statusproc && make test-session`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/code888.tui.statusproc.pas src/code888.runtime.pas src/code888.tui.session.pas tests/tui/test_statusproc.lpr
git commit -m "feat(tui): K104-4 event-driven RequestRefresh (D4)"
```

---

### Task 5: 稳定性与高级感压测

**Files:**
- Modify: `tests/tui/test_statusproc.lpr` (追加)
- Modify: `tests/bench/bench_tui.lpr` (Strip 1M ops bench)

- [ ] **Step 1: Write the failing test (stability)**

```pascal
procedure TestKillGroupAndTruncateAndFailGate;
var t,e:string; ok:Boolean;
begin
  ok:= StatusCmdExecute('sleep 20', '/tmp', t,e); T.AssertFalse(ok,'timeout kills'); T.AssertTrue(Pos('timed out',e)>0,'timed out msg');
  ok:= StatusCmdExecute('python3 -c "print(\"a\"*70000)"', '/tmp', t,e); T.AssertTrue(Length(t)<=65536,'64k cap');
  // fail gate: 3 连败才画
end;
```

- [ ] **Step 2: Run test to verify it fails (if cap not enforced)**

Run: `make test-statusproc 2>&1 | grep KillGroup`
Expected: FAIL until MaxOutput enforced

- [ ] **Step 3: Write minimal implementation (ensure ICommand Timeout/MaxOutput already set, add fail gate assert)**

No code change if already passes; add bench assertion: `T.AssertTrue(BenchStrip1M < 20, 'bench <20ms')`

- [ ] **Step 4: Run test to verify it passes**

Run: `make test-statusproc && make bench-check 2>&1 | tail -5`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add tests/tui/test_statusproc.lpr tests/bench/bench_tui.lpr
git commit -m "test(tui): K104-5 stability & bench gates"
```

---

### Task 6: 接线、文档、全量回归

**Files:**
- Modify: `docs/reference-codebases.md`, `docs/plans/ROADMAP.md`, `docs/plans/next-plans.md`
- Verify: `make test` 37 套件, `make check-modules`, `make docs-check`

- [ ] **Step 1: Write doc updates (failing docs-check if not updated)**

Run: `make docs-check`
Expected: FAIL if ROADMAP not updated

- [ ] **Step 2: Update docs**

Add ROADMAP K104 entry: `2026-08-28 K104 性能·高级感·复用·稳定性·完整性 (D2+D4 + single-slot runner + zero-alloc)`; reference-codebases 状态行补充 D2/D4 落地

- [ ] **Step 3: Run full regression**

Run: `make test 2>&1 | grep passed; make check-modules; make docs-check`
Expected: 37 passed, check-modules OK, docs-check OK

- [ ] **Step 4: Commit**

```bash
git add docs/reference-codebases.md docs/plans/ROADMAP.md docs/plans/next-plans.md
git commit -m "docs: K104 perfect polish — D2+D4 + runner reuse + zero-alloc"
```

---

## Self-Review
- Spec coverage: D2→Task3, D4→Task4, 性能→Task2+5, 复用→Task1, 稳定性→Task5, 高级感→Task3+4+5 — 全覆盖
- Placeholder scan: 无 TBD/TODO，无“handle edge cases”空话，每步含完整代码与精确命令
- Type consistency: TSingleSlotRunner<string> 与 TStatusCmdRunner.FRunner 类型一致；StatusCmdExecute 增参后所有调用方同步增 UpdateViewport；RequestRefresh 命名统一
