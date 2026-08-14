# Runtime Assistant Stream Observer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a real-time assistant stream observer to `TRuntime` without changing fold semantics.

**Architecture:** A private `DrainCompletionObserved` helper replaces `DrainCompletion` in `RequestCompletion`: one loop pulls deltas, invokes the observer when set, and appends to the collected array that still feeds `FoldStreamDeltas`. All three LLM call sites observe.

**Tech Stack:** Free Pascal, `nextpas.core.test`, existing fakes in `tests/phase1`.

---

## File structure

- Modify `src/code888.runtime.pas`: callback type, setter, field, `DrainCompletionObserved`.
- Modify `tests/phase1/test_phase1.lpr`: observer tests.
- Modify `docs/runtime/CONTRACT.md`, `docs/runtime/ARCHITECTURE.md`, `docs/runtime/tests/focused-gate.md`, `docs/plans/ROADMAP.md`.

### Task 1: Observer API and main-path observation

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write a failing main-path observer test**

A global array collects deltas; a global callback appends `ADelta.Kind` and text. Register it and run `make test-phase1`. Expected: compile failure because `SetAssistantStreamCallback` doesn't exist.

- [ ] **Step 2: Add the callback type, field, and setter**

```pascal
TAssistantStreamCallback = procedure(const ADelta: TStreamDelta);
// field FStreamObserver: TAssistantStreamCallback; nil default
```

- [ ] **Step 3: Add `DrainCompletionObserved`**

```pascal
procedure TRuntime.DrainCompletionObserved(const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>);
```

Pull loop, observer invocation, append, nil-safe.

- [ ] **Step 4: Use it in `RequestCompletion`**

Replace `ADeltas := DrainCompletion(Comp)` with the observed helper.

- [ ] **Step 5: Run `make test-phase1`**

Expected: observer test green; existing suite green.

### Task 2: Re-inference and compaction observation

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`

- [ ] **Step 1: Write failing re-infer and compaction observer tests**

Re-infer test: a tool round then an assistant round; assert the observer saw deltas from both calls. Compaction test: overflow then summary; assert the observer saw the summary text delta.

Run `make test-phase1`. Expected: re-infer test fails (only the main path observes), compaction test fails.

- [ ] **Step 2: Confirm the coverage is already complete**

Because `RequestCompletion` is the single drain site, both paths already observe. Verify by re-running; if both pass immediately, still add a mutation check (temporarily gate observation behind a wrong condition) to prove the tests are sensitive, then restore.

### Task 3: Documentation and full verification

**Files:**
- Modify: `docs/runtime/CONTRACT.md`
- Modify: `docs/runtime/ARCHITECTURE.md`
- Modify: `docs/runtime/tests/focused-gate.md`
- Modify: `docs/plans/ROADMAP.md`

- [ ] **Step 1: Update runtime contract**

Document the callback type, setter, arrival-order guarantee, all-three-call-sites coverage, and nil default.

- [ ] **Step 2: Update architecture and focused gate**

Add the drain-observe-fold flow and the Codex/OpenCode/grok borrow/refuse table. Add focused test rows.

- [ ] **Step 3: Update ROADMAP**

Mark M8 S16 complete and append the changelog with fresh verification counts.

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
git commit -m "feat(runtime): add assistant stream observer (M8 S16)"
```
