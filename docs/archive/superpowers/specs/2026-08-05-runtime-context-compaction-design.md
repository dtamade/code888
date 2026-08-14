# Runtime Context Compaction Design

## Scope

M8 S15 adds bounded LLM-summarized context compaction to `code888.runtime`. When the provider reports `lecContextOverflow`, the runtime asks the same provider to summarize the conversation, records the summary as a `mrSystem` message, truncates the old history through `session.Compact`, and retries the original request. This closes the last major orchestration gap: long conversations currently fail deterministically once the context window fills.

No new provider interface, session API, or protocol type is needed. `mrSystem` already maps to native wire roles (OpenAI `system`, Anthropic system block), and `TSession.Compact(AKeepLast)` already truncates with a `meta_compacted` Event.

## Reference comparison

| Reference | Borrow | Refuse |
|---|---|---|
| Codex `core/src/compact.rs` | Summarize the conversation, replace history, retry; compaction budget to prevent loops | Remote/server compaction and fallback prompts |
| OpenCode `packages/opencode/src/session/compaction.ts` | Keep a tail window of recent messages so tool/result pairs survive | Per-session compaction state machine, prune/estimate layers |
| grok-build `xai-chat-state` + shell compaction | Threshold-triggered compaction | Prefire two-pass compaction and percent thresholds (error-triggered is simpler and conservative) |

## Public API

`TRuntime` adds:

```pascal
procedure SetCompactionBudget(AMax: Integer);
```

Default is one compaction per turn. Zero disables compaction entirely, preserving S14 behavior where `lecContextOverflow` immediately becomes `Failed` + rethrow. Negative values clamp to zero.

## Runtime flow

`RequestCompletion` gains a third error branch before the non-retryable path:

1. `lecContextOverflow`, compaction budget remains, and the turn isn't cancelled → consume one budget unit.
2. Build a summary request: one `mrSystem` message containing a fixed compaction instruction plus the full current message history. No tools are offered.
3. Drain and fold the summary completion. Any failure (provider error, empty summary text, fold failure) → `Failed` + `AppendFailEvent` + rethrow the original overflow error.
4. Record the summary as a `mrSystem` message, then call `FSession.Compact(12)` to truncate old history. The tail window keeps the most recent tool/result pairs intact.
5. Rebuild messages from the session and retry the original request.

If the retried request still overflows, the remaining budget is zero → `Failed` + rethrow.

## Assembly refactor

Message assembly (session history + hidden-tool filtering) moves into a private `BuildMessages` helper used by both `RunTurnMessage` and the compaction retry path, so the two can never drift.

## Events and observability

`session.Compact` already appends `meta_compacted`. No new event kind is added. Tests assert the `meta_compacted` Event, the recorded `mrSystem` summary message, provider call counts, and final state.

## Tests

Phase1 focused tests cover:

- overflow → summary → retried request succeeds: three provider calls, `mrSystem` summary message recorded, `meta_compacted` Event present, final `Idle`
- overflow → summary → retry still overflows → budget exhausted: `Failed` + rethrow, no infinite loop
- `SetCompactionBudget(0)`: overflow → immediate `Failed`, no summary call
- summary call itself fails: `Failed` + rethrow

All new behavior follows red-green-refactor. The full `make test` suite remains the completion gate.

## Non-goals

- Token estimation and threshold-based pre-triggering
- Two-pass compaction
- Remote/server compaction
- Config file wiring
- Retrying after a compaction that still fails (budget stops it)
