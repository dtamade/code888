# Runtime Provider Retry Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add bounded, observable, cancellable retries for transient provider failures in both runtime inference paths.

**Architecture:** Keep retry policy and orchestration inside `TRuntime`, because `code888.provider` already classifies semantic errors and intentionally doesn't sleep. A private `RequestCompletion` helper owns retry classification, delay calculation, cancellation-aware waiting, events, and final failure handling; both initial inference and post-tool re-inference call it.

**Tech Stack:** Free Pascal, `nextpas.core.thread` cancellation tokens, `nextpas.core.json` builder, `nextpas.core.test`, existing fake providers in `tests/phase1`.

---

## File structure

- Modify `src/code888.runtime.pas`: retry policy fields/API, pure delay helpers, cancellation source, retry Event, and shared completion helper.
- Modify `tests/phase1/test_phase1.lpr`: scripted transient-error provider and focused S14 tests.
- Modify `docs/runtime/CONTRACT.md`: public policy and error/cancellation contract.
- Modify `docs/runtime/ARCHITECTURE.md`: retry flow and three-repository decision.
- Modify `docs/runtime/tests/focused-gate.md`: S14 focused cases.
- Modify `docs/plans/ROADMAP.md`: M8 S14 status and verification counts.

### Task 1: Retry classification and delay

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write failing tests for public retry policy behavior**

Add tests that configure zero-delay retries and use a provider returning this sequence:

```pascal
lecRateLimited -> successful message_end
lecTransport -> successful message_end
lecContextOverflow
```

Assert rate-limit and transport call the provider twice and finish `asIdle`; context overflow calls it once, becomes `asFailed`, and rethrows.

- [ ] **Step 2: Register and run the tests to verify RED**

Run:

```bash
make test-phase1
```

Expected: compile failure because `TRuntime.SetProviderRetryPolicy` doesn't exist.

- [ ] **Step 3: Add policy fields and pure helpers**

Add to `TRuntime`:

```pascal
FProviderMaxRetries: Integer;
FProviderRetryInitialDelayMs: Int64;
FProviderRetryMaxDelayMs: Int64;

function ProviderErrorRetryable(const E: ELLMError): Boolean;
function ProviderRetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
procedure SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000);
```

Use only `lecRateLimited` and `lecTransport`. Prefer non-negative `RetryAfterMs`; otherwise double from the initial delay with overflow-safe cap checks. Clamp negative policy values to zero and ensure max delay is at least initial delay.

- [ ] **Step 4: Add minimal shared request loop**

Add private:

```pascal
function RequestCompletion(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: TStreamDeltaArray): Boolean;
```

Call provider/drain in a loop. Retry transient `ELLMError` while `Attempt < FProviderMaxRetries`; on all final errors call `SetState(asFailed)`, `AppendFailEvent`, and `raise`. Return `False` only when cancellation stops retry waiting.

- [ ] **Step 5: Replace both duplicated provider try/except blocks**

Use:

```pascal
if not RequestCompletion(Msgs, Tools, Deltas) then
  Exit;
```

for initial inference and post-tool re-inference.

- [ ] **Step 6: Run phase1 tests to verify GREEN**

Run `make test-phase1`.

Expected: existing 31 tests plus rate-limit, transport, and context-overflow tests pass.

### Task 2: Retry observability and Retry-After

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write failing Event and Retry-After tests**

Use `ELLMError.CreateExRetry(lecRateLimited, 'slow down', 5000)` with a successful second call. Configure fallback delay to zero. Assert the retry Event contains:

```text
"state":"Inferring"
"retry_attempt":1
"retry_max":2
"error_code":"rate_limited"
"delay_ms":5000
"reason":"slow down"
```

Use cancellation in Task 3 to avoid a real five-second test wait; for this task, test the delay helper through the Event with retry disabled after event construction only if needed. Prefer a zero `RetryAfterMs` integration test plus a pure-delay assertion for 5000.

- [ ] **Step 2: Run `make test-phase1` and verify expected RED**

Expected: no retry Event exists or delay metadata is missing.

- [ ] **Step 3: Build retry Event with `nextpas.core.json`**

Add:

```pascal
procedure AppendRetryEvent(const E: ELLMError; AAttempt: Integer;
  ADelayMs: Int64);
```

Build payload through `JsonBuilder(256)` using `Key`, `String`, and `Int`. Append it as `EK_SESSION_STATE`. Never concatenate `E.Message` into JSON.

- [ ] **Step 4: Run `make test-phase1` and verify GREEN**

Expected: Event metadata and escaped provider reason pass.

### Task 3: Cancellable retry wait

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write a failing cancellation-during-backoff test**

Run `RunTurnText` in a core thread-pool task with a provider that first raises `lecRateLimited` and a non-zero wait. Wait until the provider call count is one, call `Rt.Cancel`, wait for the task, and assert:

```text
provider call count = 1
runtime state = Cancelled
no Failed Event after cancellation
```

- [ ] **Step 2: Run `make test-phase1` and verify RED**

Expected: retry wait can't be cancelled, or the provider is called a second time.

- [ ] **Step 3: Add per-turn cancellation source**

Add:

```pascal
FTurnCancel: ICancellationSource;
```

Create a fresh source when `RunTurnMessage` starts. `Cancel` calls `FTurnCancel.Cancel`. The destructor cancels it before releasing state.

- [ ] **Step 4: Wait through the cancellation token**

Convert milliseconds to nanoseconds with overflow protection and call:

```pascal
if (DelayMs > 0) and FTurnCancel.Token.WaitCancellation(DelayNs) then
  Exit(False);
```

Check cancellation before every retry even when delay is zero.

- [ ] **Step 5: Run `make test-phase1` and verify GREEN**

Expected: cancellation test completes promptly with one provider call.

### Task 4: Post-tool re-inference and retry exhaustion

**Files:**
- Modify: `tests/phase1/test_phase1.lpr`
- Modify: `src/code888.runtime.pas`

- [ ] **Step 1: Write failing post-tool retry test**

Script provider calls as:

```text
1. assistant tool_use
2. lecTransport
3. assistant text/message_end
```

Use a trusted temporary workspace so the tool executes. Assert three provider calls, one tool result, and final `asIdle`.

- [ ] **Step 2: Write failing exhaustion test**

Always raise `lecRateLimited`, set `maxRetries=2` and zero delays, then assert exactly three provider calls, final `asFailed`, one final Failed Event, and original `ELLMError` propagation.

- [ ] **Step 3: Run `make test-phase1` and verify RED if either path isn't covered**

Expected: failures expose any initial/re-infer drift or off-by-one retry budget.

- [ ] **Step 4: Apply the smallest helper correction**

Keep retry counting as “initial attempt plus at most N retries.” Don't duplicate provider exception handling outside `RequestCompletion`.

- [ ] **Step 5: Run `make test-phase1` and verify GREEN**

Expected: all S14 cases pass with no warnings or hangs.

### Task 5: Documentation and full verification

**Files:**
- Modify: `docs/runtime/CONTRACT.md`
- Modify: `docs/runtime/ARCHITECTURE.md`
- Modify: `docs/runtime/tests/focused-gate.md`
- Modify: `docs/plans/ROADMAP.md`

- [ ] **Step 1: Update the runtime contract**

Document `SetProviderRetryPolicy`, retryable codes, default limits, Retry-After precedence, cancellation behavior, and context-overflow exclusion.

- [ ] **Step 2: Update architecture and focused gate**

Add the shared `RequestCompletion` flow, Event shape, and the Codex/OpenCode/grok borrow/refuse table. Add focused test rows matching every S14 test.

- [ ] **Step 3: Update ROADMAP**

Mark M8 S14 complete, set the next increment to context compaction interface design or M10 hooks, and record current test totals from fresh output.

- [ ] **Step 4: Run verification**

Run:

```bash
make test-phase1
make test
git diff --check
git status --short
```

Expected: zero failures, no whitespace errors, and only intended files modified.

- [ ] **Step 5: Commit implementation**

Inspect `git diff`, then commit only S14 files:

```bash
git add src/code888.runtime.pas tests/phase1/test_phase1.lpr \
  docs/runtime/CONTRACT.md docs/runtime/ARCHITECTURE.md \
  docs/runtime/tests/focused-gate.md docs/plans/ROADMAP.md
git commit -m "feat(runtime): add bounded provider retries (M8 S14)"
```
