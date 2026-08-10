# code888 中间协议层（INTEROP）

> **进程内结构体流**——不是 wire 协议，不是另一套 JSON。
> 类型真源：[`protocol/CONTRACT.md`](CONTRACT.md)（§2.8 StreamDelta · 折叠 opencode Event）。
> 对应实现：`src/code888.protocol.pas`（类型+纯函数）、`src/code888.provider.*`（适配器）、`src/code888.runtime.pas`（折叠落盘）、`src/code888.session.pas`（事件+快照）。

---

## 0. 定位（一句话）

**上游协议服务商（Anthropic/OpenAI SSE）与下游工作/渲染之间，唯一官方数据面 = 一组 Pascal 结构体 + 纯函数，进程内直传、零序列化、引用共享。**

序列化 JSON **只出现在两个线上边界**：上游 wire（适配器内部）与事件落盘（session 层）。中间协议层本身**永远不落盘、不上网、不克隆**。

## 1. 分层与数据面

| 层 | 数据形状 | 传输 | 方向 | 权威 |
|----|----------|------|------|------|
| 上游 wire | Anthropic/OpenAI SSE + JSON | 网络字节流 | 服务商 → 适配器 | 厂商协议 |
| **interop 出站** | `TStreamDelta` 流（`ILLMCompletion.NextDelta`） | **结构体直传** | 适配器 → runtime | 本层 |
| **interop 入站** | `TMessage` / `TPart` / `TToolCall` 历史 | **结构体数组**（`BuildMessages` 引用） | runtime → 适配器 | 本层 |
| 折叠 | `FoldStreamDeltas`（纯函数：delta 序列 → `TMessage`） | 结构体 | runtime 内 | 本层 |
| 落盘 | `TEvent`（`events.jsonl` 行） | **持久化 JSON 边界 #2** | session 层 | 稳定 kind |
| 渲染面 | `TSessionSnapshot`（内存镜像） | **引用共享零拷贝**（P8） | runtime → TUI | 本层 |

数据流动径：

```text
厂商 wire(JSON/SSE)
   └→ provider 适配器（唯一翻译者）
        └→ [interop 出站] TStreamDelta 结构体流     ← 中间协议层 A 面
             └→ runtime: FoldStreamDeltas → TMessage
                  ├→ RecordMessage → TEvent 落盘(JSON)  ← 持久化边界
                  └→ SnapshotOf → TSessionSnapshot       ← 渲染面(引用共享)
                       └→ TUI / 工作台派生（只读消费）
```

## 2. 边界宪法（不可协商）

1. **provider 唯一职责**：上游 wire → `TStreamDelta`。禁止 provider 直接写事件/会话/快照。
2. **runtime 唯一职责**：`TStreamDelta` → Fold → `TMessage` → `RecordMessage`（落盘+快照）。禁止 runtime 读上游 wire 形状。
3. **TUI/工作台唯一职责**：只读 `TSessionSnapshot`（或稳定 `EK_*` 事件）派生视图。禁止 TUI 读事件线/上游协议。
4. **序列化只有两处**：上游（适配器内部）与落盘（session 层）。interop 内部一律结构体直传；不得为「中间协议」引入 JSON 包装层。
5. **新 provider = 只写适配器**：对照 `provider/mappings/` 与 fake 的完备形状（D22：Fake/Replay 必须能发出同形状 delta）。
6. **新消费面 = 只读 snapshot/稳定事件**：示例 `TuiSideFromSnapshot` / `TuiTodoFromSnapshot`（纯函数派生，进门测）。
7. **扩展协议**：改动 kind/字段走 [`CONTRACT.md`](CONTRACT.md) §0 显式扩展流程；**禁止静默扩**（坏数据可拒：`ValidateStreamDelta` / `FinishAssistantMessage` 三约束）。

## 3. 数据面详表（引 CONTRACT，不复制）

| 面 | 类型 | 契约位置 | 关键承诺 |
|----|------|----------|----------|
| 出站流 | `TStreamDelta` / `TStreamDeltaKind` | CONTRACT §2.8 | 7 种 kind；顺序不变量（§2.8.2）；工具拼装义务在 provider（§2.8.3，runtime 不信 index） |
| 入站历史 | `TMessage` / `TPart` / role / phase | CONTRACT §2.x | `BuildMessages` 结构体数组直传；Part kind 闭集 |
| 结束语义 | `TFinishReason` | CONTRACT | `frStop / frLength / frToolCalls / frContentFilter / frError / frCancelled / frUnknown`；Cancelled → `error` 或 `message_end(frCancelled)` |
| 用量语义 | `TTokenUsage` | CONTRACT | 汇总 7 字段（含 cache 分项 / reasoning）；合并规则在适配器 |
| 工具状态 | `TToolStatus` | CONTRACT | `tsPending → tsExecuting → tsCompleted`；历史消息不改 Status（TUI Todo 派生按「有无配对 tool_result」判定） |

### 3.1 错误映射（上游 → interop → 语义码）

```text
上游错误（如 401 / 429 + Retry-After / 上下文超限 / SSE 坏帧）
   └→ sdkError delta（Done=True，ErrorCode/ErrorMessage 必填其一）      ← interop 面
        └→ ELLMError.lec*（lecUnauthorized / lecRateLimited+RetryAfterMs /
             lecContextOverflow / lecProtocolMalformed / lecCancelled /
             lecTransport / lecOther）                                  ← 语义面
```

- 非流 / mid-stream 错误帧一律走 `sdkError`（anthropic `error` 事件、openai `error` 对象，见适配器实现注释）。
- 适配器**必须**兜底：流无产出 / 缺 `message_end` 时补发 `sdkMessageEnd`（finish=Unknown）或 `sdkError`，保证下游 `FoldStreamDeltas` 不悬挂。

## 4. 三仓对照（design-conventions §0.3 强制）

| 仓 | 形态 | 结论 |
|----|------|------|
| opencode | `MessagePart` tagged union + Effect Schema，贯穿 provider→session→渲染 | **最佳参照**：Pascal 侧对应 = `TPart`+`TStreamDelta`；Schema 校验由 `ValidateStreamDelta` / `FinishAssistantMessage` 承担 |
| codex | 无独立层：统一 assistant message + 会话事件（通知不是归一化层） | 我们已有（`TMessage`），且多一层显式 delta 流 |
| grok-build | 未见成型中间协议（仅速扫 crates） | 参考价值低，不采 |

**结论**：中间协议层 = **类型系统即协议**，进程内零开销；opencode 靠 Schema 运行时校验，Pascal 侧靠纯函数校验 + 门测钉死形状。

## 5. 接入路径

- **新 provider（如 groq）**：写 `code888.provider.<vendor>`，上游流 → `TStreamDelta`；对照 anthropic/openai 适配器 + `provider/mappings/`；门测断言 delta 形状满足 §2.8.2 不变量。
- **新消费面**：要么进 runtime（Fold → RecordMessage），要么进 TUI（snapshot 派生纯函数 + 门测）；不许绕过 interop 直读上游。

## 6. 契约测试（门测即契约）

- `tests/protocol`：`ValidateStreamDelta` 拒坏数据、`FoldStreamDeltas` 三约束（缺 message_end / open tool_use / 空 id）拒绝。
- `tests/provider`：anthropic / openai / fake 产出形状与 §2.8.2 一致（含 Cancel 终止形状）。
- `tests/tui`：snapshot 派生函数（Side / Todo）纯函数断言。

## 7. 教训存档（为什么要有这层）

S27 真终端冒烟暴露 `TuiMapKey.Handled` 恒 False——**所有非编辑键被静默丢弃**，slash 命令与导航从未生效；门测（直调 ApplyEvent/ApplyAction）完全看不出来。结论：**边界一旦隐式，门测就有死角**。INTEROP 层的价值不是多一层 JSON，而是把每个边界的数据形状、方向、承诺**写成宪法并钉进门测**——上游进来的东西、下游看到的东西，永远只有这几种结构体。