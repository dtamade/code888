# Runtime Context Compaction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add bounded LLM-summarized context compaction on `lecContextOverflow`, then retry the original request.

**Architecture:** All changes stay inside `TRuntime`. The overflow error triggers a summarize call through the same provider, the summary is recorded as a `mrSystem` message, `TSession.Compact` truncates old history, and the original request retries with a rebuilt message array. Message assembly moves into a shared `BuildMessages` helper so the main path and the compaction path can't drift.

**Tech Stack:** Free Pascal, `nextpas.core.test`, existing `TScriptedProvider` fake in `tests/phase1`.

---

## File structure

- Modify `src/code888.runtime.pas`: budget field/API, `BuildMessages` helper, compaction branch in `RequestCompletion`.
- Modify `tests/phase1/test_phase1.lpr`: compaction tests.
- Modify `docs/runtime/CONTRACT.md`, `docs/runtime/ARCHITECTURE.md`, `docs/runtime/tests/focused-gate.md`, `docs/plans/ROADMAP.md`.

### Task 1: Compaction budget and BuildMessages

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write a failing disabled-compaction test**

```pascal
procedure TestRuntimeCompactionDisabled;
begin
  // SetCompactionBudget(0)
  // script: lecContextOverflow then ok-deltas
  // assert: one provider call, Failed state, ELLMError propagates
end;
```

Register it and run `make test-phase1`. Expected: compile failure because `SetCompactionBudget` doesn't exist.

- [ ] **Step 2: Add the budget field, clamp setter, and default**

```pascal
FCompactionBudget: Integer;

procedure SetCompactionBudget(AMax: Integer);
// clamp negative to zero; default 1 in constructor
```

- [ ] **Step 3: Add the shared `BuildMessages` helper**

```pascal
function TRuntime.BuildMessages: array of TMessage;
// FSession history plus hidden-tool filtering (S6 exposure check)
```

Replace the inline assembly in `RunTurnMessage` with `Msgs := BuildMessages`.

- [ ] **Step 4: Run `make test-phase1`**

Expected: disabled-compaction test green and existing 39 tests green.

### Task 2: Compaction branch in RequestCompletion

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write failing compaction tests**

Test A (success path): script `[lecContextOverflow, summary-text-deltas, ok-deltas]`, default budget. Assert three provider calls, final `Idle`, a `mrSystem` message recorded after the summary, and a `meta_compacted` Event.

Test B (budget exhausted): script `[lecContextOverflow, summary-text-deltas, lecContextOverflow]`. Assert `Failed`, rethrow, no fourth call.

Test C (summary call fails): script `[lecContextOverflow, lecTransport]` with `SetProviderRetryPolicy(0,0,0)`. Assert `Failed` + rethrow.

Run `make test-phase1`. Expected: all three fail (no compaction branch).

- [ ] **Step 2: Implement the compaction branch**

In `RequestCompletion`'s `on E: ELLMError` handler, before the non-retryable final path:

```pascal
if (E.Code = lecContextOverflow) and (FCompactionBudget > 0) then
begin
  Dec(FCompactionBudget);
  if not CompactionSucceed then
    // Failed + AppendFailEvent + raise E
end;
```

Add private `CompactionSucceed: Boolean` which:

1. Builds `[mrSystem compaction instruction] + FSession history` (via `BuildMessages`).
2. Calls provider with no tools, drains, folds; extracts non-empty text.
3. Records the summary as `mrSystem` via `RecordMessage`.
4. Calls `FSession.Compact(12)`.
5. Returns `True`; any failure returns `False` after `SetState(asFailed)` + `AppendFailEvent` + `raise E` in the caller.

- [ ] **Step 3: Run `make test-phase1`**

Expected: tests A/B/C green, no warnings, full suite green.

### Task 3: Documentation and full verification

**Files:**
- Modify: `docs/runtime/CONTRACT.md`
- Modify: `docs/runtime/ARCHITECTURE.md`
- Modify: `docs/runtime/tests/focused-gate.md`
- Modify: `docs/plans/ROADMAP.md`

- [ ] **Step 1: Update runtime contract**

Document `SetCompactionBudget`, overflow-triggered summarize, `mrSystem` summary, `Compact(12)` tail window, budget semantics, and failure handling.

- [ ] **Step 2: Update architecture and focused gate**

Add the compaction flow section and the Codex/OpenCode/grok borrow/refuse table. Add focused test rows for all three compaction tests.

- [ ] **Step 3: Update ROADMAP**

Mark M8 S15 complete, update the next-increment line, and append the changelog with fresh verification counts.

- [ ] **Step 4: Run verification**

```bash
make test-phase1
make test
git diff --check
git status --short
```

Expected: zero failures, no whitespace errors, only intended files modified.

- [ ] **Step 5: Commit**

```bash
git add src/code888.runtime.pas tests/phase1/test_phase1.lpr \
  docs/runtime/CONTRACT.md docs/runtime/ARCHITECTURE.md \
  docs/runtime/tests/focused-gate.md docs/plans/ROADMAP.md
git commit -m "feat(runtime): summarize-and-compact on context overflow (M8 S15)"
```
