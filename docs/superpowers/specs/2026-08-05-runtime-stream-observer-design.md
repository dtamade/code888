# Runtime Assistant Stream Observer Design

## Scope

M8 S16 adds a real-time assistant stream observer to `code888.runtime`. Today the runtime drains the whole provider completion into an array before folding, so nothing observes partial output. Surfaces (TUI/server later, CLI diagnostics now) need live text/tool deltas.

The design mirrors the existing `tools` stream pattern (`TToolStreamCallback`): one callback type, one setter, no new protocol types.

## Reference comparison

| Reference | Borrow | Refuse |
|---|---|---|
| Codex EventMsg stream (`message_delta` etc.) | Stream deltas surface live as they arrive | Protocol-typed event channel (code888 has its own delta types) |
| OpenCode `packages/opencode/src/session/processor.ts` stream events | Tap the stream without changing fold semantics | The separate stream-event schema layer |
| grok-build sampler events | Live deltas observable while sampling | Actor/mailbox plumbing |

## Public API

`TRuntime` adds:

```pascal
TAssistantStreamCallback = procedure(const ADelta: TStreamDelta);

procedure SetAssistantStreamCallback(ACallback: TAssistantStreamCallback);
```

One callback receives every `TStreamDelta` from the provider completion in arrival order, as it drains. `nil` disables observation (the default).

## Runtime flow

`RequestCompletion` replaces its `DrainCompletion(Comp)` call with a private `DrainCompletionObserved` helper that, in a single loop:

1. calls `Comp.NextDelta(D)` (pull mode, same as today)
2. invokes `FStreamObserver` for each delta when set
3. appends the delta to the collected array

The collected array still feeds `FoldStreamDeltas` unchanged, so assistant message construction, budgets, retries, and compaction are unaffected.

All three LLM call sites observe: initial inference, post-tool re-inference, and the compaction summary call. Cancellation during drain keeps existing semantics (the provider `Cancel` path is unchanged).

## Events and observability

No new session Event kind. The observer is an in-process callback for surfaces; session persistence stays as-is (`message_appended` on fold completion).

## Tests

Phase1 focused tests cover:

- observer receives text delta(s) and `message_end` in order on the main path
- observer receives deltas for post-tool re-inference
- observer receives deltas for the compaction summary call
- default (`nil`) observer keeps existing behavior (existing suite stays green)

All new behavior follows red-green-refactor. The full `make test` suite remains the completion gate.

## Non-goals

- Streaming persistence or partial message commits before fold
- A new protocol event kind
- Surface (TUI/server) work — this is the runtime outlet only
