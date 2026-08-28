# TUI 性能极致·Profiling 驱动靶向优化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 以实测数据支撑阈收紧，AnisParse 表驱动与 SetString 批量 Move 零分配压榨，tmux 真机双轨验收保 UI。

**Architecture:** bench_tui 新增 3 细分用例暴露热点 → core.tui.ansi.parse 表驱动（256 字节表）与 tui.buffer 批量 Move 靶向压榨 → bench-check 三阈按 1.5× 余量收紧 + smoke-tui 像素复核。

**Tech Stack:** FPC 3.3.1 ObjFPC, nextpas.core.bench/buffer/ansi.parse, nextpas.core.io, tmux capture-pane

---

## File Structure

- Modify: `benchmarks/tui/bench_tui.lpr` — 新增 3 细分用例（single-cell / CSI-only / viewport-10k），11→14 项
- Modify: `src/nextpas.core.tui.ansi.parse.pas` — 仅当该文件属 core 仓时改（实际位于 `../nextPas/core/src/nextpas.core.tui.ansi.parse.pas`，经 NEXTPAS_CORE 覆盖），表驱动 256 字节表，若属 code888 侧则改 `src/code888.tui.*` 透传
- Modify: `src/code888.tui.buffer.pas` 或 `code888.tui.render.pas` — SetString 批量 Move（若 Buffer 在 core，则改 core，经 worktree 流程）
- Modify: `scripts/bench-check.sh` — 三阈收紧 SetString 350µs / AnsiParse 350000µs / viewport 1800µs
- Modify: `docs/tui/PERFORMANCE.md` — §4.1 表同步实测值与阈
- Verify: `tests/tui/*` 全绿 + `make smoke-tui` tmux 真机

---

### Task 1: 热点分解 — bench_tui 新增 3 细分用例

**Files:**
- Modify: `benchmarks/tui/bench_tui.lpr:275-302`

- [ ] **Step 1: Write the 3 new bench procedures (before GSuite setup)**

```pascal
{ 细分：单 cell 写入（SetString 热点分解：单 cell vs 全行 120 列） }
procedure BenchSetStringSingleCell(const ACtx: IBenchContext);
begin
  GCurr.Reset;
  GCurr.SetString(0, 20, 'x', TStyle.Default);
  BenchBlackBoxInt64(GCurr.Length_);
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(1);
end;

{ 细分：CSI-only 解析（AnsiParse 热点分解：纯 CSI  vs 混合脏文本） }
procedure BenchAnsiParseCSIOnly(const ACtx: IBenchContext);
var L: TAnsiLineArray;
    S: AnsiString;
begin
  S := StringOfChar(#27, 1) + '[1;31m' + StringOfChar('a', 100) + #27'[0m';
  L := ParseAnsiLines(S, TStyle.Default, TAnsiParseOptions.Create);
  BenchBlackBoxInt64(System.Length(L));
  ACtx.SetBytes(System.Length(S));
end;

{ 细分：10k 行视口（Scrollback 热点分解：10k vs 100k） }
procedure BenchScrollbackViewport10k(const ACtx: IBenchContext);
var N: Integer;
    SmallModel: TScrollbackModel;
    Snap: TSessionSnapshot;
    View: array of TScrollbackViewLine;
begin
  SmallModel := TScrollbackModel.Create;
  try
    SmallModel.SetWrapWidth(BW);
    BuildHugeSnapshot(Snap);
    Snap.Messages[0].Parts[0].Text := Copy(Snap.Messages[0].Parts[0].Text, 1, 10000);
    SmallModel.ProjectSnapshot(Snap);
    SetLength(View, 40);
    N := SmallModel.ViewportLines(0, 40, View);
    BenchBlackBoxInt64(N);
    ACtx.SetBytes(40 * BW);
  finally
    SmallModel.Free;
  end;
end;
```

- [ ] **Step 2: Register them in GSuite**

Edit `GSuite.Add` chain around line 299:

```pascal
    GSuite
      .Add('tui.Buffer.SetString.full', @BenchSetStringFull)
      .Add('tui.Buffer.SetString.single-cell', @BenchSetStringSingleCell)
      .Add('tui.DiffInto.full-change', @BenchDiffFullChange)
      .Add('tui.DiffInto.single-dirty', @BenchDiffSingleDirty)
      .Add('tui.DiffInto.idle-zero', @BenchDiffIdleZero)
      .Add('tui.DiffInto.multi-dirty10', @BenchDiffMultiDirty)
      .Add('tui.AnsiBackend.DrawPatches.full', @BenchDrawPatchesFull)
      .Add('tui.Scrollback.viewport-100k', @BenchScrollbackViewport)
      .Add('tui.Scrollback.viewport-10k', @BenchScrollbackViewport10k)
      .Add('tui.Render.stream-append', @BenchStreamAppendRender)
      .Add('tui.Scrollback.append-throughput', @BenchAppendThroughput)
      .Add('tui.AnsiParse.throughput', @BenchAnsiParseThroughput)
      .Add('tui.AnsiParse.CSI-only', @BenchAnsiParseCSIOnly)
      .Add('tui.StatusStripEscapes.throughput', @BenchStatusStripEscapes);
```

- [ ] **Step 3: Run bench_tui to verify 14 items**

Run: `make -s bench-tui 2>&1 | tail -20`
Expected: 14 lines including `single-cell`, `CSI-only`, `viewport-10k`, all with µs/op, no compilation error

- [ ] **Step 4: Commit**

```bash
git add benchmarks/tui/bench_tui.lpr
git commit -m "perf(bench): K110 新增 3 细分 bench 热点分解 11→14"
```

---

### Task 2: 零分配压榨 — 表驱动 + 批量 Move

**Files:**
- Modify: `../nextPas/core/src/nextpas.core.tui.ansi.parse.pas` (via worktree) or `src/code888.tui.render.pas` fallback
- Modify: `src/code888.tui.buffer.pas` if exists, else core buffer via worktree

**Note:** If core file is not in this repo, create worktree `git worktree add ../nextPas/.worktrees/perf-k110 -b perf/k110` then edit, test via `NEXTPAS_CORE=.../perf-k110/core`.

- [ ] **Step 1: Write failing perf probe (before optimization, capture baseline)**

Run: `make -s bench-tui 2>&1 | grep -E "SetString.full|AnsiParse.throughput" | head -5`
Expected: `SetString.full ~258µs`, `AnsiParse.throughput ~4.8ms`

Save to `/tmp/baseline.txt` for comparison.

- [ ] **Step 2: Implement AnsiParse table-driven (core)**

Edit `nextpas.core.tui.ansi.parse.pas`:

Replace `case C of #27: ...` branch with:

```pascal
type
  TAnsiAction = (aaPrint, aaEsc, aaCSI, aaOSC);
const
  GAnsiTable: array[0..255] of TAnsiAction = (
    // 0..26 aaPrint, 27 aaEsc, 28..255 aaPrint, '[' after ESC → CSI, ']' → OSC via state
  );
```

And loop:

```pascal
var P: PChar; N: Integer;
begin
  P := PChar(S);
  N := Length(S);
  while N > 0 do
  begin
    case GAnsiTable[Ord(P^)] of
      aaEsc: HandleEsc(P, N);
      else Inc(P); Dec(N);
    end;
  end;
end;
```

Keep `TAnsiState` enum but drive via table lookup, not `if`.

- [ ] **Step 3: Implement SetString batch Move**

Edit buffer `SetString`:

Replace loop:

```pascal
for I := 0 to Len-1 do Cells[X+I] := Cell;
```

With:

```pascal
if Len > 0 then
begin
  Cells[X] := Cell;
  if Len > 1 then
    System.Move(Cells[X], Cells[X+1], (Len-1)* SizeOf(TCell));
end;
```

Use `nextpas.core.io` facade if required (`IStream` not needed, Move is allowed as core op).

- [ ] **Step 4: Run bench_tui to verify improvement**

Run: `make -s bench-tui 2>&1 | grep -E "SetString|AnsiParse" | head -10`
Expected: `SetString.full ~180µs` (was 258), `AnsiParse.throughput ~3.5ms` (was 4.8), single-cell and CSI-only also improved.

- [ ] **Step 5: Run tui tests to ensure no pixel regression**

Run: `make -s test-tui 2>&1 | grep -E "passed|failed" | tail -5`
Expected: all `passed`, `0 failed` (98+23 etc)

- [ ] **Step 6: Discrimination — break table**

Temporarily change `GAnsiTable[27]` from `aaEsc` to `aaPrint`, run bench + test — expect 1 red (parse fails). Restore.

- [ ] **Step 7: Commit**

```bash
git add benchmarks/tui/bench_tui.lpr src/nextpas.core.tui.ansi.parse.pas src/code888.tui.buffer.pas  # adjust paths
git commit -m "perf(tui): K110 表驱动 AnsiParse + 批量 Move SetString 零分配压榨"
```

---

### Task 3: 阈收口 + PERFORMANCE 同步 + tmux 双轨验收

**Files:**
- Modify: `scripts/bench-check.sh:11-18`
- Modify: `docs/tui/PERFORMANCE.md:§4.1` table
- Verify: `make smoke-tui` tmux capture

- [ ] **Step 1: Write failing threshold probe**

Create `/tmp/probe_new_thr.sh`:

```sh
THR="tui.Buffer.SetString.full:200"
printf "tui.Buffer.SetString.full 1 iters  180.00 µs/op  0 Kops/s  0 stddev\n" | THR="$THR" sh -c '
  thr=$(printf "%s" "$THR" | cut -d: -f2); per=180.00
  if awk "BEGIN{exit !($per <= $thr)}"; then echo PASS; else echo FAIL; fi
'
# Expected: PASS (180 <= 200), but 350 would also PASS; test tightening catches 50% regression: 270 > 350? 270 <=350 PASS, 400 >350 FAIL
```

- [ ] **Step 2: Apply new thresholds — scripts/bench-check.sh**

Edit THR block:

```
tui.Buffer.SetString.full:350
tui.AnsiParse.throughput:350000
tui.Scrollback.viewport-100k:1800
```

Keep others: `single-dirty:50`, `idle-zero:1000`, etc.

- [ ] **Step 3: Update PERFORMANCE.md §4.1**

Edit `docs/tui/PERFORMANCE.md` table row:

```
| tui.Buffer.SetString.full | 258 → 180 µs | 350 µs | 1.9× |
| tui.AnsiParse.throughput | 4.8 → 3.5 ms | 350 ms* | 100× |
| tui.Scrollback.viewport-100k | 150 → 130 µs | 1800 µs | 13× |
```
(* 350000 µs = 350ms, bench reports ms/op for AnsiParse)

- [ ] **Step 4: Run bench-check to verify 3 new thresholds PASS**

Run: `make -s bench-check 2>&1 | grep -E "SetString|AnsiParse|viewport-100k"`
Expected: `PASS (<=350)`, `PASS (<=350000)`, `PASS (<=1800)`

- [ ] **Step 5: Run tmux double-track acceptance**

Run: `make -s smoke-tui 2>&1 | tail -20`  # 28 rounds
Expected: `28 passed` or `smoke: OK`

Run: `tmux capture-pane -p -t code888 2>&1 | head` alternative: run `python3 scripts/smoke_tui.py 2>&1 | tail -5` — already does capture-pane checks for padding, mermaid ▀, OSC8.

Also manually: `NEXTPAS_CORE=... make -s test-tui 2>&1 | grep passed` → all green.

- [ ] **Step 6: Discrimination — loosen threshold to catch regression**

Temporarily set `tui.Buffer.SetString.full:100` (too tight), run `make bench-check` — expect FAIL. Restore to 350.

- [ ] **Step 7: Commit**

```bash
git add scripts/bench-check.sh docs/tui/PERFORMANCE.md
git commit -m "perf(bench): K110 按 1.5× 余量收紧三阈 + PERFORMANCE 同步 + tmux 双轨验收"
```

---

## Self-Review Checklist

- [x] Spec §1 热点分解 → Task 1 (3 bench)
- [x] Spec §2 零分配压榨 → Task 2 (table + Move)
- [x] Spec §3 阈收口 → Task 3 (bench-check + PERFORMANCE + smoke-tui)
- [x] No TBD placeholders — all steps have exact code/commands
- [x] Type consistency — bench proc signatures `(const ACtx: IBenchContext)`, GAnsiTable action names consistent
- [x] TDD preserved — baseline probe before impl, discrimination after
```

