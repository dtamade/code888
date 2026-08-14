# Runtime Provider Retry Design

## Scope

M8 S14 adds bounded provider retries to `code888.runtime`. It closes the gap between provider error classification and runtime orchestration without adding compaction, configuration loading, or hooks.

The runtime retries only errors that are transient by contract:

- `lecRateLimited`
- `lecTransport`

It doesn't retry authentication, context overflow, malformed protocol, cancellation, or unspecified errors. Resending the same context after `lecContextOverflow` is deterministic failure; automatic compaction remains a separate increment after session/provider compaction interfaces stabilize.

## Reference comparison

| Reference | Borrow | Refuse |
|---|---|---|
| Codex `core/src/responses_retry.rs`, `core/src/session/turn.rs` | Bounded retry loop, server delay preference, retry observability, context overflow exclusion | Transport fallback belongs below runtime and isn't added here |
| OpenCode `packages/opencode/src/session/retry.ts`, `session/processor.ts` | Retry-After first, capped exponential fallback, context overflow exclusion | Unbounded Effect schedule and product-specific upsell actions |
| grok-build `xai-grok-sampler/src/retry.rs` | Explicit retry classification, lower 429 retry budget, no retry for context overflow | Fifteen-retry default and HTTP client rebuild are too broad for this increment |

## Public API

`TRuntime` adds:

```pascal
procedure SetProviderRetryPolicy(AMaxRetries: Integer;
  AInitialDelayMs: Int64 = 2000; AMaxDelayMs: Int64 = 30000);
```

Defaults are two retries, 2-second initial delay, and a 30-second cap. Negative values clamp to zero. `AMaxRetries = 0` disables retries.

No callback-based sleeper is exposed. Production waits use `nextpas.core.thread.ICancellationToken.WaitCancellation`, which provides cancellable waiting without an RTL `Sleep` dependency. Tests use zero delays.

## Runtime flow

Both initial inference and post-tool re-inference call one private `RequestCompletion` method:

1. Call `FProvider.ChatCompletion` and drain the completion.
2. On `lecRateLimited` or `lecTransport`, check the retry budget.
3. Calculate delay. Use non-negative `RetryAfterMs` first; otherwise use `initialDelay * 2^attempt`, capped at `maxDelay` without overflowing.
4. Append a `session_state` Event with state `Inferring`, retry attempt, error code, delay, and reason.
5. Wait through the runtime cancellation token. If cancelled, leave the turn in `Cancelled` and don't call the provider again.
6. Retry with the same message and tool arrays.
7. If the budget is exhausted, or the error isn't retryable, transition to `Failed`, append the existing failed Event, and rethrow the original `ELLMError`.

Retries don't create assistant messages and don't deduct token budget because no successful completion usage exists.

## Cancellation

`RunTurnMessage` creates a fresh cancellation source for the turn. `Cancel` sets state `Cancelled` and cancels that source. Retry waiting observes the token and exits promptly. Runtime destruction also cancels an active source before releasing owned state.

This increment doesn't make synchronous provider calls interruptible. It only makes retry backoff cancellable; provider completion cancellation remains the provider interface's responsibility.

## Events

Each scheduled retry appends a stable `session_state` Event with JSON payload shaped as:

```json
{
  "state": "Inferring",
  "retry_attempt": 1,
  "retry_max": 2,
  "error_code": "rate_limited",
  "delay_ms": 5000,
  "reason": "HTTP 429"
}
```

The implementation must build JSON through `nextpas.core.json` so provider messages can't break event payloads.

## Tests

Phase1 focused tests cover:

- rate-limit failure then success
- transport failure then success
- Retry-After precedence over configured fallback delay
- retry exhaustion transitions to `Failed` and rethrows
- context overflow doesn't retry
- post-tool re-inference uses the same retry path
- cancellation during retry wait prevents another provider call

All new behavior follows red-green-refactor. The full `make test` suite remains the completion gate.

## Non-goals

- Context compaction or summarization
- Provider transport fallback or HTTP client rebuilding
- Random jitter
- Config file wiring
- Hook callbacks
- Retrying partial assistant output after a stream has emitted durable content
