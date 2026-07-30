# protocol CONTRACT.md

> code888/protocol — **agent 域模型**（旗舰真源）  
> 决策 **D5 / D6 / D7 / D19 / D20**（含流式完备面）  
> 对照 codex / opencode / grok-build **择优**（§9）；**不是** HTTP wire。

---

## 1. 职责与边界

### 1.1 是什么

全系统共用的 **纯数据契约**：Message / Part / Event / StreamDelta / Tool\* / Usage / FinishReason。  
**零业务逻辑、零 IO。**

### 1.2 与 provider

| | protocol | provider |
|--|----------|----------|
| 角色 | 域模型 | 供应商线协议适配 |
| 依赖 | 禁止 depends provider | **必须** depends protocol |
| 流 | 定义 **StreamDelta** 形状 | 产出 delta（SSE 解析在适配器内） |

### 1.3 禁止

Runtime/工具执行/权限/HTTP/git/chdir；uses 上层模块；厂商 wire 当 session 真源；静默扩 Part 种类。

---

## 2. 公开类型

### 2.1 Role（闭枚举）

```pascal
type TMessageRole = (mrUser, mrAssistant, mrSystem, mrTool);
// user | assistant | system | tool
```

### 2.2 MessagePhase（可选 · 学 codex）

```pascal
type TMessagePhase = (mpNone, mpCommentary, mpFinalAnswer);
// 序列化可省略 / commentary / final_answer
```

用于 TUI 区分「中途叙述 vs 终答」；**缺省 mpNone** = 未知，消费者须兼容（与 codex「phase 可选」一致）。

### 2.3 Part（D20 · tagged union）

```pascal
type TPartKind = (pkText, pkThinking, pkToolUse, pkToolResult, pkImage);
// text | thinking | tool_use | tool_result | image
// thinking ≡ 业界 reasoning（opencode）/ Reasoning item（codex 简化）

type TPart = record
  Kind       : TPartKind
  Text       : string       // text / thinking
  ToolUse    : TToolCall    // tool_use
  ToolResult : TToolResult  // tool_result
  ImageRef   : string       // image
end;
```

**JSON：** 每 Part 对象 **必有** `"kind"`。  
**范围：** 仅五类；`file_ref` / 通用 media / audio **后移**。

### 2.4 Message

```pascal
type TMessage = record
  Id     : string
  Role   : TMessageRole
  Parts  : array of TPart
  Budget : TBudget
  Phase  : TMessagePhase    // 可选语义；默认 mpNone
end;
```

**工具唯一真源：** `Parts` 内 `pkToolUse` / `pkToolResult`。  
**禁止** Message 级 `tools[]` 第二权威（派生 Collect API 可以，不入 jsonl）。

### 2.5 Tool 三段式

```pascal
type TToolStatus = (tsPending, tsExecuting, tsCompleted);

type TToolCall = record
  Id     : string
  Name   : string
  Input  : TJSONValue
  Status : TToolStatus
end;

type TToolResultBodyKind = (trbJson, trbText, trbError);
// 学 opencode ToolResultValue：json | text | error（content 多块后移）

type TToolResult = record
  Id       : string
  Ok       : boolean
  BodyKind : TToolResultBodyKind
  Output   : TJSONValue   // trbJson
  Text     : string       // trbText
  Error    : string       // trbError 或 Ok=false；须含阶段 Inferring|Authorizing|Executing
end;

type TSideEffect = (seNone, seFilesystem, seProcess, seNetwork, seSessionMeta);
type TPermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);

type TToolSpec = record
  Name       : string
  Input      : TJSONValue    // JSON Schema 对象
  Class      : TPermissionClass
  SideEffect : TSideEffect
end;
```

裁决 **只看 Class，不看名**（D6）。

### 2.6 FinishReason（学 grok + opencode）

```pascal
type TFinishReason = (
  frStop,
  frLength,
  frToolCalls,
  frContentFilter,
  frError,
  frCancelled,
  frUnknown
);
// stop | length | tool_calls | content_filter | error | cancelled | unknown
```

### 2.7 TokenUsage（学 opencode Usage 精神 + grok 字段）

```pascal
type TTokenUsage = record
  InputTokens           : Int64   // inclusive 惯例：含 cache
  OutputTokens          : Int64   // inclusive：含 reasoning（若厂商拆不出则整段在此）
  TotalTokens           : Int64   // 有则填；否则可 Input+Output
  NonCachedInputTokens  : Int64   // 可选 breakdown；0=未报
  CacheReadInputTokens  : Int64
  CacheWriteInputTokens : Int64
  ReasoningTokens       : Int64   // ≤ OutputTokens；未报则 0
end;
```

**不变量（文档级，对齐 opencode）：**

1. **Inclusive：** `InputTokens` / `OutputTokens` 按「读者期望的总数」填。  
2. **Breakdown 可选：** cache / reasoning 能填则填，**禁止臆造**。  
3. 推荐关系（能算则算，不能则留 0）：  
   `NonCached + CacheRead + CacheWrite ≈ Input`（缺项当 0）；`Reasoning ≤ Output`。  
4. Anthropic 等厂商 input 语义不同 → **适配器**负责归一（见 mappings）。  
5. raw 厂商 usage 可进 Event payload 审计，**不**替代本结构。

### 2.8 StreamDelta（完备最小集 · 主学 opencode Event 折叠）

```pascal
type TStreamDeltaKind = (
  sdkTextDelta,        // text_delta
  sdkThinkingDelta,    // thinking_delta
  sdkToolUseStart,     // tool_use_start  id+name
  sdkToolUseDelta,     // tool_use_delta  args 碎片
  sdkToolUseEnd,       // tool_use_end    参数拼完
  sdkMessageEnd,       // message_end     + FinishReason + Usage?
  sdkError             // error
);

type TStreamDelta = record
  Kind         : TStreamDeltaKind
  BlockId      : string      // 可选；多 text/thinking 块
  Text         : string      // text/thinking 增量
  ToolId       : string
  ToolName     : string
  ToolIndex    : Integer     // wire index（OpenAI）；无则 -1
  ToolArgsFrag : string      // 参数碎片
  ToolInput    : TJSONValue  // tool_use_end 时完整 input（可空若解析失败）
  FinishReason : TFinishReason  // message_end
  Usage        : TTokenUsage    // message_end；全 0 表示未报
  HasUsage     : boolean
  ErrorCode    : string
  ErrorMessage : string
  Done         : boolean     // message_end 或致命 error
end;
```

#### 2.8.1 与 opencode 事件谱的折叠

| opencode LLM.Event | code888 |
|--------------------|---------|
| text-start/delta/end | 仅 **text_delta**（块边界用 BlockId；end 可省略） |
| reasoning-start/delta/end | 仅 **thinking_delta** |
| tool-input-start/delta/end + tool-call | **tool_use_start / delta / end** |
| tool-result / tool-error | **不**经模型出站流；入站历史用 Part tool_result |
| step-start / step-finish | **后移**（多 step 再开） |
| finish | **message_end** + FinishReason + Usage |
| provider-error | **error** |

#### 2.8.2 生命周期不变量

1. 同一 `ToolId`（或同一 ToolIndex 映射到的 id）：至多一次 start、一次 end；delta ≥0。  
2. `tool_use_end` 后 runtime 才应把完整 `TToolCall` 写入 assistant Message parts。  
3. 正常流以 **message_end** 结束；Cancel → error 或 message_end(frCancelled)。  
4. delta **不**替代 `events.jsonl` 权威行（落盘仍以 Event 为主）。  
5. Fake/Replay 必须能发出同形状 delta。

#### 2.8.3 工具流拼装（协议层要求 · 实现在 provider）

学 **grok** `ToolCallDelta` 注释与 **opencode** tool-stream：

```text
厂商按 index 分片到达 → 适配器维护桶 → 对外只暴露 start/delta/end
runtime 不看 index 拼 JSON（拼装是 provider 义务）
```

细则见 [provider/mappings/](../provider/mappings/)。

### 2.9 Event

```pascal
type TEvent = record
  Id, Ts, Source, Kind : string
  Payload : TJSONValue
end;
```

**P0 稳定 kind：**  
`message_appended` · `tool_call_updated` · `tool_result_appended` · `meta_compacted` · `budget_updated` · `session_state` · `workspace_*`  
扩展须改本文。

### 2.10 Budget / JSON / Workspace

- `TBudget`：tokens/tools used/limit（扣减在 session/runtime）  
- `TJSONValue` = **nextpas.core.json** 公开类型  
- `WorkspaceCommand` 形状在 workspace CONTRACT  

---

## 3. 序列化与 events.jsonl

1. 一行一 Event（UTF-8 JSON + `\n`）  
2. resume 只重放 Event；Message 非权威行  
3. Message 经 `message_appended`  
4. 禁止就地改写；压缩 = `meta_compacted`  
5. 禁止多 envelope 无 Event 头主日志  

---

## 4. 不变量（总表）

1. 无 IO、无上层 uses  
2. Role/Part 闭集；工具只在 parts  
3. StreamDelta 完备最小集见 §2.8  
4. Usage/Finish 语义见 §2.6–2.7  
5. Event 五字段 + 稳定 kind  

---

## 5. 错误

- ToolResult.Error 含阶段  
- 坏 kind/role → 拒载  
- SessionCorrupt 在 session  

---

## 6. 开发

- 改前读本文 + 三仓对照（§9 / ARCH）  
- 改形状同步 provider、session、gate、mappings  
- 实现 `code888.protocol*`；测试 `nextpas.core.test`  

---

## 7. 相关

| | |
|--|--|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 对照加深、状态机 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | 消费 delta |
| [../provider/mappings/](../provider/mappings/) | 厂商字段映射 |
| [../reference-codebases.md](../reference-codebases.md) | 三仓索引 |

---

## 8. codex 显式取舍（充分对照）

| codex（`codex-rs/protocol`） | code888 | 理由 |
|------------------------------|---------|------|
| 独立 protocol crate | **采纳** → 本模块 | 域/传输分离 |
| `ResponseItem` 大族（WebSearch、ImageGen、MCP、Collab…） | **拒绝入 protocol** | 保持最小域模型；能力用 tools + Event 扩展 |
| `TurnItem` 展示项（CommandExecution、FileChange…） | **拒绝** | 属 runtime/tui 投影，不是 LLM 域核心 |
| `ContentItem` InputText/OutputText 分枚举 | **拒绝** | 用 **Role + Part** 表达方向，降类型爆炸 |
| `MessagePhase` commentary/final | **有限采纳** → 可选 `TMessage.Phase` | TUI 防抖动；缺省兼容 |
| `ReasoningItem` summary + raw | **简化** → 单 `pkThinking` 文本 | summary 后移 |
| `EncryptedContent` | **后移** | 无当前产品需求 |
| FunctionCall / Output 分轨 | **采纳精神** → parts 内 tool_use/result + Status | 生命周期清晰 |
| rollout 多类型行 | **拒绝作主日志** | D19 仅 Event 行 |

## 9. 三仓对照摘要

| 主题 | codex | opencode | grok-build | **code888** |
|------|-------|----------|------------|-------------|
| 域模型 | protocol crate | llm schema ≠ HTTP 包 | wire ChatMessage | **独立 protocol** |
| Part | 多 Content/Turn | tagged + reasoning | text/image + 挂件 tool_calls | **五 Part + kind**；工具只在 parts |
| 流 | 丰富 | **完整 Event 谱 + Usage** | Chunk + ToolCallDelta + FinishReason | **折叠 Event→StreamDelta 完备最小集** |
| Usage | 有 | **inclusive+breakdown 不变量** | prompt/completion/details | **TTokenUsage** |
| 日志 | 多 envelope | session | updates.jsonl | **Event 一行** |

**拒绝：** wire 真源；Message.tools 双轨；公开 raw body 流；把 TurnItem 塞进 protocol。

---

本文件为 protocol **实现与评审真源**。
