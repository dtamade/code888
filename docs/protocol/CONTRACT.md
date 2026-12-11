# protocol CONTRACT.md

> code888/protocol — **agent 域模型真源**（旗舰 · 纯数据）  
> 决策 **D5 / D6 / D7 / D19 / D20**  
> 对照 **codex · opencode · grok-build** 择优（§10）；**不是** HTTP wire，**不是** runtime。

---

## 0. 设计立意（为何一上来就要优秀）

protocol 是全系统最稳的一层：session 落盘、provider 适配、runtime 编排、TUI 投影、tools 声明 **全部只认这里的形状**。

因此本模块必须：

| 原则 | 落地 |
|------|------|
| **最小完备** | 能支撑 Turn 全生命周期（文本/思考/工具流/结束/用量/错误），多一字不写 |
| **单真源** | 工具只在 Parts；Role/Part/Delta kind **闭集**；坏数据 **可拒** |
| **零 IO · 零业务** | 无 HTTP/fs/git/chdir；无执行/裁决/拼厂商 index |
| **可测** | 构造、校验、序列化、派生查询全是纯函数 |
| **可扩展** | Event kind / Part 种类有显式扩展流程；禁止静默扩 |
| **可映射** | 模型内容映射到 openai_compat / anthropic_messages；本地呈现事实明确留在本地（§12） |

**旗舰标准：** 读完本文即可实现 `code888.protocol*` 与 `tests/protocol`，无需猜。

---

## 1. 职责与边界

### 1.1 是什么

全系统共用的 **纯数据契约 + 纯函数工具箱**：

- 类型：Message / Part / Event / StreamDelta / Tool\* / Usage / FinishReason / Budget / PermissionClass  
- 纯函数：构造、校验、kind 名、派生收集、并行提示、Usage 派生量、JSON 编解码（经 `nextpas.core.json`）

### 1.2 与邻模块

| 模块 | 关系 |
|------|------|
| **provider** | **必须** depends protocol；产出 `TStreamDelta`；**禁止**平行消息类型当权威 |
| **session** | depends protocol；`events.jsonl` 一行 = 一个 `TEvent`；Message 经 Event 派生 |
| **runtime** | 消费 Message / Delta / Event；**不**在 protocol 推进状态机 |
| **tools / permission** | 声明与裁决用 `TToolSpec` / `TPermissionClass`；裁决逻辑不在本模块 |
| **workspace** | `WorkspaceCommand` 形状在 workspace CONTRACT；本模块只提供可挂 Event 的 kind 名 |

### 1.3 禁止（硬）

1. Runtime / 工具执行 / 权限裁决 / HTTP / git / chdir / 厂商 SDK  
2. `uses` 任何上层 code888 模块（runtime/session/tools/provider/…）  
3. 厂商 wire 结构（`tool_calls[]`、SSE 帧）作为 session 或公开 API 真源  
4. Message 级权威 `tools[]` 第二轨  
5. 静默扩展 Part kind / Role / StreamDelta kind / 稳定 Event kind  
6. 在 protocol 内扣减 Budget、拼 tool args JSON、做 schema 业务校验（schema **形状**可存，**校验执行**在 tools/runtime）  
7. 公开 API 暴露 FPC RTL（`Classes` / `TStream` / `SysUtils` 业务路径）；JSON 只用 **`nextpas.core.json`**

### 1.4 允许依赖

- **仅** `nextpas.core` 基础类型：至少 `nextpas.core.json`（Parse/Builder/Stringify；域内载荷见 `TOwnedJson`）  
- 可选：`nextpas.core.base` 等无 IO 基础  
- 见 [`../module-registry.md`](../module-registry.md)

---

## 2. 公开类型

> Pascal 实现可用 `record` + 判别字段模拟 tagged union；**语义上**仍是 kind 决定有效载荷（§2.3.1）。

```pascal
{ 域内 JSON 载荷：owned 紧凑 JSON 文本。不长期持有 core 借用 TJsonValue。 }
type TOwnedJson = type string;  // 空 = 未设置；对象默认 "{}"
```

### 2.1 Role（闭枚举）

```pascal
type TMessageRole = (mrUser, mrAssistant, mrSystem, mrTool);
// JSON: "user" | "assistant" | "system" | "tool"
```

| 规则 | |
|------|--|
| 闭集 | 仅四值 |
| 反序列化 | 未知字符串 → **校验失败**（不静默当 user） |
| `mrTool` | 历史中承载 `pkToolResult` 的常规 role（与 OpenAI `role:tool` 对齐）；结果也可出现在其它 role 的 parts 中，但 **推荐** tool 消息专用 |

### 2.2 MessagePhase（可选 · 学 codex）

```pascal
type TMessagePhase = (mpNone, mpCommentary, mpFinalAnswer);
// JSON: 省略 / "commentary" / "final_answer"
```

| 规则 | |
|------|--|
| 缺省 | `mpNone` = 未知；**消费者必须兼容** |
| 用途 | TUI 区分中途叙述 vs 终答，防抖动 |
| 来源 | 厂商常不提供 → 可由 runtime 启发式填写，**不是** provider 强制 |

### 2.3 Part（D20 · tagged · 五类）

```pascal
type TPartKind = (pkText, pkThinking, pkToolUse, pkToolResult, pkImage);
// JSON "kind": "text" | "thinking" | "tool_use" | "tool_result" | "image"
// thinking ≡ 业界 reasoning（opencode）/ Reasoning item（codex 简化）

type TPart = record
  Kind       : TPartKind
  Text       : string        // pkText / pkThinking
  ToolUse    : TToolCall     // pkToolUse
  ToolResult : TToolResult   // pkToolResult
  ImageRef   : string        // pkImage：URL 或 data URI
  DurationMs : Int64         // K68：思考窗口时长，仅 pkThinking 有效；0=未知（旧存档/无测量）
end;
```

#### 2.3.1 载荷有效性矩阵（实现不变量）

| Kind | 有效字段 | 其它字段 |
|------|----------|----------|
| `pkText` | `Text` | 须空/默认；`ValidatePart` 可强制清零 |
| `pkThinking` | `Text` + 可选 `DurationMs`（>0 才有意义；0=未知） | 同上 |
| `pkToolUse` | `ToolUse`（Id/Name/Input/Status） | `Text`/`ImageRef` 空 |
| `pkToolResult` | `ToolResult` | 同上 |
| `pkImage` | `ImageRef` 非空（校验策略见 §5） | `Text` 空 |

**JSON：** 每个 Part 对象 **必须** 有 `"kind"`；`pkThinking` 的 `duration_ms` 仅 `>0` 才发（缺省键=旧版兼容，回读缺省即 0）。  
**范围：** 仅五类。`file_ref` / 通用 media / audio / encrypted **后移**（扩展须改本文 + Dn）。

### 2.4 Message

```pascal
type TMessage = record
  Id     : string
  Role   : TMessageRole
  Parts  : array of TPart
  Budget : TBudget           // 可全 0 = 未挂载用量视图
  Phase  : TMessagePhase     // 默认 mpNone
  Cancelled : Boolean        // R-B82：取消半截消息标记（默认 False）
end;
```

| 规则 | |
|------|--|
| **工具唯一真源** | 仅 `Parts` 内 `pkToolUse` / `pkToolResult` |
| **禁止** | 类型与 JSON **均不得**出现权威 `tools` 数组字段 |
| 派生 API | `CollectToolUses` / `CollectToolResults` 可从 Parts 投影；**不入** jsonl 行体 |
| `Id` | 非空（ValidateMessage）；生成策略属 session/runtime，protocol 只校验非空 |
| 空 `Parts` | 类型可表示；是否业务合法由上层决定 |
| `Cancelled`（R-B82，加性） | JSON **仅 true 时**写 `"cancelled":true`（正常消息 wire 逐字节不变）；旧 payload 缺键按 `False` 解析；非 bool 值 fail-closed 拒载 |

### 2.5 Tool 三段式

```pascal
type TToolStatus = (tsPending, tsExecuting, tsCompleted);
// JSON: "pending" | "executing" | "completed"

{ TOwnedJson = owned compact JSON text（见 §2.11）。默认对象 "{}"。 }

type TToolCall = record
  Id         : string
  Name       : string
  Input      : TOwnedJson   // 对象；未解析完前可为空对象
  InputError : string       // R924：原文坏 JSON 的具名原因（空=无）
  Status     : TToolStatus
end;

type TToolResultBodyKind = (trbJson, trbText, trbError);
// 学 opencode ToolResultValue：json | text | error（多块 content 后移）

type TErrorStage = (esInferring, esAuthorizing, esExecuting);
// 错误串约定前缀：[Inferring] | [Authorizing] | [Executing]

type TToolResult = record
  Id       : string           // 对齐 ToolCall.Id
  Ok       : Boolean
  BodyKind : TToolResultBodyKind
  Output   : TOwnedJson       // trbJson
  Text     : string           // trbText
  Error    : string           // Ok=false 或 trbError；须含阶段前缀（§5）
  FileChanges : TOwnedJson    // I01a-d：不可变呈现快照，空=无（§12）
end;

type TSideEffect = (seNone, seFilesystem, seProcess, seNetwork, seSessionMeta);

type TPermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);

type TToolLane = (tlInherit, tlAgent, tlFile, tlExec, tlNet, tlMedia, tlMeta); // D2-T4b：显式 lane；tlInherit=回落启发

type TToolSpec = record
  Name        : string
  Description : string       // 给人/模型看的短描述；可空但不推荐
  Input       : TOwnedJson   // JSON Schema 对象（形状存储；执行期校验在 tools）
  Class_      : TPermissionClass  // Pascal 保留字 → Class_
  SideEffect  : TSideEffect
  Exposure    : TToolExposure     // S6：teDirect | teDeferred | teHidden；默认 teDirect
  Capabilities: TToolCapabilities // S8：默认 DefaultToolCapabilities
  Lane        : TToolLane         // D2-T4b：显式 lane，默认 tlInherit；非 wire 字段
end;

{ S6: 工具暴露度（对照 codex ToolExposure）}
type TToolExposure = (teDirect, teDeferred, teHidden);

{ S8: 工具能力声明（超越 grok ToolCapabilities）}
type TToolCapabilities = record
  Parallel   : Boolean   // 可并行执行
  Idempotent : Boolean   // 幂等，安全重试
  NeedsConfirm : Boolean // 执行前需用户确认
  Timeout    : Integer   // 超时毫秒；0=默认
  Streamable : Boolean   // 支持进度流式
  IsReadOnly : Boolean   // 只读，不改变外部状态
end;
```

| 规则 | |
|------|--|
| 裁决 | **只看** `PermissionClass`，**不看**工具名（D6） |
| 并行提示 | `PermissionClassAllowsParallel`：`pcPure`/`pcRead` → True；其余 → False |
| `TToolSpec` | 声明侧；与历史中的 Call/Result 分离 |
| Call↔Result | 同一 `Id` 配对；protocol 提供校验辅助，不强制全局会话唯一（session 保证） |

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
// JSON: stop | length | tool_calls | content_filter | error | cancelled | unknown
```

厂商专有值（如 `function_call`）由 **适配器**归一到本枚举；无法映射 → `frUnknown`。

**R927 内容过滤语义**：`frContentFilter` 是**失败终态**，不是正常停止。适配器必须把
OpenAI `content_filter`、Responses `incomplete_details.reason=content_filter`、
Anthropic `refusal`、Gemini safety/recitation/blocklist 等审核截断映射到
`frContentFilter`，不得落到 `frLength`（否则工具截断文面会误导模型拆小重发被过滤内容）
或 `frStop`（静默成功）。runtime 主 turn 在记录/执行前以具名错误失败整轮，被过滤正文
与其中的工具调用均不落会话、不执行；subagent 同判据走 `soFoldError`。判据单源
`StreamDeltasContentFiltered(deltas)`（最后一条 `message_end` 的 `FinishReason`）。

**R929 长度截断语义**：`frLength` 是**输出上限截断**，不是正常停止。适配器必须把
OpenAI `length`、Responses `incomplete_details.reason=max_output_tokens`、
Anthropic `max_tokens`、Gemini `MAX_TOKENS` 映射到 `frLength`。runtime 对
**text-only** 的 `frLength` 具名失败（`TURN_TRUNCATED_TEXT`，状态 Failed，部分正文
保留入会话）；带工具调用时仍走工具循环（完整调用可执行，不完整参数按 R925 合成可重试
工具错误）。subagent 同判据走 `soFoldError`；压缩摘要/收尾遇 `frLength` 一律不可用
（不写回半截摘要）。终态判据单源 `StreamDeltasFinalFinish(deltas)`（无 `message_end`
= `frUnknown`），`StreamDeltasContentFiltered` / `StreamDeltasTruncated` 只是它的
两个具名谓词。

### 2.7 TokenUsage（学 opencode Usage 精神）

```pascal
type TTokenUsage = record
  InputTokens           : Int64   // inclusive：含 cache
  OutputTokens          : Int64   // inclusive：含 reasoning（拆不出则整段落此）
  TotalTokens           : Int64   // 有则填；否则实现可填 Input+Output
  NonCachedInputTokens  : Int64   // breakdown；0 = 未报或确为 0（见 Has* 策略）
  CacheReadInputTokens  : Int64
  CacheWriteInputTokens : Int64
  ReasoningTokens       : Int64   // ≤ OutputTokens；未报则 0
end;
```

**不变量（文档 + `ValidateUsage` 可软检）：**

1. **Inclusive：** Input/Output 按「读者期望的总数」填。  
2. **Breakdown 可选；禁止臆造** 厂商未给的 cache/reasoning。  
3. 推荐关系（能算则算）：  
   `NonCached + CacheRead + CacheWrite ≈ Input`（缺项当 0）；`Reasoning ≤ Output`。  
4. Anthropic 等 input 语义不同 → **适配器归一**（mappings）。  
5. raw 厂商 usage 可进 **Event.Payload** 审计，**不**替代本结构。  
6. 派生只读量：`VisibleOutputTokens = max(0, OutputTokens - ReasoningTokens)`（纯函数，不存字段）。

**未报约定：** `message_end` 上 `HasUsage=False` 时，Usage 全 0 且不得被当成真实零消耗账单。

### 2.8 StreamDelta（完备最小集 · 折叠 opencode Event）

```pascal
type TStreamDeltaKind = (
  sdkTextDelta,        // text_delta
  sdkThinkingDelta,    // thinking_delta
  sdkToolUseStart,     // tool_use_start
  sdkToolUseDelta,     // tool_use_delta
  sdkToolUseEnd,       // tool_use_end
  sdkMessageEnd,       // message_end
  sdkError             // error
);

type TStreamDelta = record
  Kind         : TStreamDeltaKind
  BlockId      : string       // 可选；多 text/thinking 块
  Text         : string       // text/thinking 增量
  ToolId       : string
  ToolName     : string
  ToolIndex    : Integer      // wire index；无则 -1；**仅适配器内部拼装用线索，runtime 主路径不依赖**
  ToolArgsFrag : string       // 参数碎片（可空）
  ToolInput    : TOwnedJson   // tool_use_end 完整 input；解析失败可空对象
                              // R924：帧编码对坏原文改用 tool_input_raw 字符串键
  FinishReason : TFinishReason
  Usage        : TTokenUsage
  HasUsage     : Boolean
  ErrorCode    : string
  ErrorMessage : string
  Done         : Boolean      // message_end 或致命 error
end;
```

#### 2.8.1 与 opencode 事件谱的折叠

| opencode `LLM.Event` | code888 `TStreamDeltaKind` |
|----------------------|----------------------------|
| text-start / delta / end | 仅 **text_delta**（块边界 → `BlockId`；end 可省略） |
| reasoning-start / delta / end | 仅 **thinking_delta** |
| tool-input-start / delta / end + tool-call | **tool_use_start / delta / end**（end 时带齐 Input） |
| tool-result / tool-error | **不**经模型出站流；入站历史用 Part `tool_result` |
| step-start / step-finish | **后移** |
| finish | **message_end** + FinishReason + Usage? |
| provider-error | **error** |

#### 2.8.2 生命周期不变量

1. 同一逻辑工具（优先 `ToolId`，适配器内可用 index 映射到 id）：至多一次 start、一次 end；delta ≥ 0。  
2. **仅**在 `tool_use_end` 之后，runtime 才应把完整 `TToolCall`（`Status=tsPending`）写入 assistant Message parts。  
3. 孤儿 `tool_use_delta`（具 `ToolId`、无 open）容忍且不产出 part，后续同 `ToolId` 经 start→end 成功时 part 载荷以 `tool_use_end.ToolInput` 为准；孤儿 `tool_use_end`（无 open）拒绝（门测 `TestFoldOrphanDeltaTolerated` / `TestFoldOrphanEndRejected`）。  
4. 正常流以 **message_end** 结束（`Done=True`）。Cancel → `error` 或 `message_end(frCancelled)`。
4b. **R924 坏参数可恢复**：`tool_use_end` 的 `ToolInput` 非空但不是合法 JSON 时，fold **不失败**——`Input` 规范化为 `{}`、`InputError` 记 `TOOL_INPUT_INVALID_JSON_REASON`；runtime 在权限/审批门之前返回 `tool_input_invalid` 工具错误，模型可重发（对照 codex `RespondToModel`、opencode `tool.input-json`、grok `ToolError::invalid_arguments`）。字段仅非空时上送，旧存档缺键默认空。
4c. **R925 截断调用可恢复**：`message_end` 时仍有 open tool（`tool_use_end` 未到；输出上限/干净断开）→ 为每个未闭合调用合成 `tsPending` part（`Input={}` + `InputError=TOOL_INPUT_INCOMPLETE_REASON`，`frLength` 用 `TOOL_INPUT_LENGTH_REASON`），runtime 同 4b 回具名工具错误；`frCancelled`/`frError` 终态仍硬失败（不把取消/错误伪装成可重试）。
5. Delta **不是** `events.jsonl` 权威行；落盘仍以 Event 为主（D7/D19）。  
6. Fake / Replay **必须**能发出同形状 delta（D22）。  
7. kind 决定有效字段；实现可用 `ClearDeltaUnused` 对称 Part 矩阵。

#### 2.8.3 工具流拼装（协议层要求 · 实现在 provider）

```text
厂商按 index 分片到达
  → 适配器维护桶（学 grok ToolCallDelta 注释）
  → 对外只暴露 tool_use_start / delta / end
runtime 不看 index 拼 JSON（拼装是 provider 义务）
```

细则：[`../provider/mappings/`](../provider/mappings/)。

### 2.9 Event（落盘行型 · D7/D19）

```pascal
type TEvent = record
  Id      : string
  Ts      : string          // 推荐 RFC3339；非空
  Source  : string          // runtime | session | tools | …；非空
  Kind    : string          // 见稳定 kind 表
  Payload : TOwnedJson      // 对象或约定形状；禁止「无 Event 头的裸 Message 当主日志」
end;
```

#### 2.9.1 P0 稳定 Kind（字符串常量）

| Kind | 含义 | Payload 要点（约定） |
|------|------|----------------------|
| `message_appended` | 历史追加一条 Message | Message JSON（§4） |
| `tool_call_updated` | 工具调用状态变化 | ToolCall 投影 |
| `tool_result_appended` | 工具结果入轨 | ToolResult 投影 |
| `meta_compacted` | 压缩/折叠历史 | 范围与摘要；**class 语义 = Meta** |
| `budget_updated` | 预算视图更新 | Budget |
| `budget_warning` | 预算低余量前置警告（M8 ②；仅警告不保证后继 exhausted 落轨） | `{"remaining": Int64, "threshold": Int64}`（加权后口径） |
| `turn_finished` | turn 强制收尾（M8 ③；max_steps / doom_loop / hook_stop + other 越界兜底） | `{"reason": "max_steps" \| "doom_loop" \| "hook_stop" \| "other"}` |
| `session_state` | 会话状态快照/标记 | 状态枚举/对象 |
| `workspace_changed` | 工作区逻辑根等 | workspace 约定字段 |
| `session_moved` | from_key/to_key/root | K92 多根迁移审计（docs/plans/multi-root-migration.md） |
| `workspace_op_failed` | 工作区操作失败 | 操作名 + 恢复建议（§5） |
| `user_message_queued` | 输入队列 admit（M8 ①） | `{"id":"<queue_id>","text":"..."}` 或 `{"id":"<queue_id>","msg":<Message JSON>}` |
| `user_message_promoted` | 输入队列 promote（M8 ①） | `{"id":"<queue_id>","msg_id":"<message id>"}`（恢复去重锚点） |
| `user_message_steered` | steer 意图审计（Wave 2 刀 5；消息本体另行 RecordMessage） | `{"id":"<steer_id>","target":"current"\|"next","text":"..."}` |
| `job_started` | 后台任务启动（Wave 2 刀 7，D32） | `{"id":"<job_id>","ok":true,"state":"running","output":"<prompt>"}` |
| `job_finished` | 后台任务完成（Wave 2 刀 7，D32；output 截帽） | `{"id":"<job_id>","ok":Bool,"state":"done"\|"failed"\|"cancelled","output":"..."}` |
| `user_message_interjected` | 插话抢占审计（Wave 2 刀 8；本体另行 RecordMessage） | `{"id":"<ij_id>","target":"interrupt","text":"..."}` |
| `memory_recalled` | 记忆召回决策（K6.2；沿 D34 可解释模式） | `{"chunk_ids":["mem-1",...],"reason":"recall:<query> hits=<n>"}` |
| `checkpoint_created` | 检查点创建（Wave 3 刀 10；本体 checkpoints 目录 + JSON 索引） | 检查点 id + 水位 |
| `checkpoint_rolled_back` | 检查点回滚 marker（Wave 3 刀 10；供 Load fold，不改写 events.jsonl） | `drop_messages/kept/fs_restored/git_restored` |
| `plan_approved` | plan 交互式批准审计（B68；仅用户经确认通道批准落盘） | 批准轨 |
| `plan_denied` | plan 交互式拒绝审计（B69；含用户拒因） | 拒因轨 |
| `sched_shed` | 调度拒绝审计（D 章 T4；只审计不恢复，见 runtime D 章） | `{channel, reason, running, queued, peak[, waitMs]}` |
| `sched_peak` | 通道峰值刷新审计（D 章 T4；只审计不恢复，见 runtime D 章） | `{channel, peak, running}` |
| `workflow_journal` | 工作流 journal 落轨（E-T7；载荷见 runtime.workflow WorkflowJournalToEventPayload） | `{seq, kind, hash, value}` |

P0 稳定集共 25 种（`IsStableEventKind` 注册；`budget_exhausted` 保持 hook-only，不进本表；`turn_shed`/`breakpoint-hit` 保持线面/live，不进本表）。

**扩展：** 新 kind 必须改本文 + focused-gate + 消费方；**禁止**实现私自发明主路径 kind。  
**未知 kind（读侧）：** session 可保留原始行（前向兼容）或按策略跳过并记警告——**写入侧** P0 只许上表。

### 2.10 Budget

```pascal
type TBudget = record
  TokensUsed  : Int64
  TokensLimit : Int64    // 0 = 未设置上限（非「零额度」业务语义由上层解释）
  ToolsUsed   : Int64
  ToolsLimit  : Int64    // 0 = 未设置
end;
```

**扣减**在 session/runtime；protocol 只存形状。

### 2.11 JSON 宿主

- 编解码宿主 = **`nextpas.core.json`**（`JsonParse` / `JsonBuilder` / `JsonStringify`）  
- 域 record 内嵌 JSON 载荷用 **`TOwnedJson`（owned 文本）**，不长期持有 core 的借用 `TJsonValue` 视图（视图生命周期绑在 document 上，不能安全进 Message/Part）  
- **禁止**自研第二套 JSON DOM

---

## 3. 公开 API（纯函数面）

> 实现可拆 unit（§7）；对外逻辑面如下。**全部无 IO。**

### 3.1 构造

```pascal
function MakeTextPart(const Text: string): TPart;
function MakeThinkingPart(const Text: string): TPart;
function MakeImagePart(const ImageRef: string): TPart;
function MakeToolUsePart(const Call: TToolCall): TPart;
function MakeToolResultPart(const Res: TToolResult): TPart;

function MakeTextMessage(const Id: string; Role: TMessageRole; const Text: string): TMessage;
function TryMakeTextMessage(...): Boolean;  // 非法 role → False，不猜测
function MakeMessage(const Id: string; Role: TMessageRole; const Parts: array of TPart): TMessage;
function AppendPart(var M: TMessage; const P: TPart): Integer;

function MakeEvent(const Id, Ts, Source, Kind: string; const Payload: TOwnedJson): TEvent;
function MakeMessageAppendedEvent(...): TEvent;
function MakeSessionStateEvent(...): TEvent;

function MakeToolCall(const Id, Name: string; const Input: TOwnedJson; Status: TToolStatus): TToolCall;
function MakeToolResultOkJson(const Id: string; const Output: TOwnedJson): TToolResult;
function MakeToolResultOkText(const Id, Text: string): TToolResult;
function MakeToolResultError(const Id: string; Stage: TErrorStage; const Msg: string): TToolResult;

function MakeToolSpec(const Name, Description: string; const InputSchema: TOwnedJson;
  Class_: TPermissionClass; Side: TSideEffect): TToolSpec;
function MakeToolSpecEx(const Name, Description: string; const InputSchema: TOwnedJson;
  Class_: TPermissionClass; Side: TSideEffect; Exposure: TToolExposure): TToolSpec;  // S6
function MakeToolSpecCap(const Name, Description: string; const InputSchema: TOwnedJson;
  Class_: TPermissionClass; Side: TSideEffect; Exposure: TToolExposure;
  const Capabilities: TToolCapabilities): TToolSpec;  // S8
function DefaultToolCapabilities: TToolCapabilities;   // S8：默认能力声明

{ S10: 审批存储（MakeApprovalKey 全输入 JSON 键；进程内运行时持有，不跨会话） }
type TApprovalEntry = record
  Key: string;         { <tool_name>:<raw_input_json> }
  Approved: Boolean;
end;
type TApprovalStore = record
  Entries: array of TApprovalEntry;
end;
function MakeApprovalKey(const AToolName, AInputJson: string): string;
function ApprovalStoreHas(const Store: TApprovalStore;
  const AKey: string; out AApproved: Boolean): Boolean;
function ApprovalStorePut(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;
function EmptyApprovalStore: TApprovalStore;
function ApprovalStorePutAlways(var Store: TApprovalStore;
  const AKey: string; AApproved: Boolean): Boolean;  // F-F：always 前缀键沉淀（4096 有界，满表 False fail-closed）
{ S10: 审批回调——由上层提供，返回用户决策；B69 拒因通道：拒绝附理由
  时经 AFeedback 回传（''=无理由；批准/静默实现恒置 ''）。
  F-F always 通道：AAlways=True = 用户显式 always（同形免问沉淀，仅批准有效；不支持的生产者恒置 False）。 }
type TConfirmCallback = function(const AToolName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;

function EmptyUsage: TTokenUsage;
function EmptyBudget: TBudget;
function EmptyOwnedJsonObject: TOwnedJson;  // 空对象 '{}' 构造（codec 空载荷回退同源）
function PartKindName(const K: TPartKind): string;  // 兼容别名 = PartKindToStr，新代码用 PartKindToStr
function DefaultCompactKnobs: TCompactKnobs;  // Wave 3 刀 9 压缩旋钮默认（尾 5 轮 + 近 10 条 + 剪枝开；预算关 = 零行为变化）
```

> 跨面共享词表（零 code888 依赖，`types` 内聚，门面透传）：`TTurnCancelPreference(cpAlwaysStop/cpAlwaysContinue/cpAsk)`（Wave 2 刀 8 取消偏好，默认 `cpAlwaysStop`=现行语义）、`TCompactKnobs{TailTurns,PreserveRecent,PruneToolResults,TokenBudget,AutoCompact}`（Wave 3 刀 9 预算化压缩旋钮）、`TInt64Array`（K73 多段思考时长表）、`TToolSpecArray`（工具声明表）。归属裁定：纯数据词表寄 protocol，避免 runtime/tui 循环与重复；语义解释权在消费面（runtime/tui），protocol 只存形状与默认。

### 3.2 名称与枚举编解码

```pascal
function PartKindToStr / TryStrToPartKind (+ PartKindName 兼容别名)
function RoleToStr / TryStrToRole          // 失败 → False，不猜测
function PhaseToStr / TryStrToPhase        // ''/'none' → mpNone；未知 → False（缺省兼容）
function StreamDeltaKindToStr / TryStrToStreamDeltaKind
function FinishReasonToStr / TryStrToFinishReason
function ToolStatusToStr / TryStrToToolStatus
function PermissionClassToStr / TryStrToPermissionClass
function ToolResultBodyKindToStr / TryStrToToolResultBodyKind  // json | text | error
function SideEffectToStr / TryStrToSideEffect                  // none | filesystem | process | network | session_meta
function ToolExposureToStr / TryStrToToolExposure              // S6：direct | deferred | hidden
function ErrorStagePrefix(Stage: TErrorStage): string  // '[Inferring]' 等
function ErrorHasStagePrefix(const Err: string): Boolean  // 首段含三阶段前缀任一
```

> **未知 role 文案单源（R715，2026-10-15）**：`TryMakeTextMessage`（types）+ `TryMessageFromJSON`（codec）两处 `'unknown role: '+Role` 手写；立 types `kUnknownRolePrefix` 叶常量唯一文本环 + `UnknownRoleText` 纯函数（codec 已 uses types，零新依赖边；facade 经 `code888.protocol` 转发），两腿同词消费 + 门测 protocol 直测一腿（`test_protocol` 70→71：纯面全串钉住 + 双真路等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

### 3.3 校验

```pascal
function ValidatePart(const P: TPart; out Err: string): Boolean;
function ValidateMessage(const M: TMessage; out Err: string): Boolean;
function ValidateEvent(const E: TEvent; out Err: string): Boolean;      // Id/Ts/Source/Kind 非空
function ValidateToolCall(const C: TToolCall; out Err: string): Boolean;
function ValidateToolResult(const R: TToolResult; out Err: string): Boolean;
function ValidateToolSpec(const S: TToolSpec; out Err: string): Boolean; // Name 非空；Class 合法
function ValidateStreamDelta(const D: TStreamDelta; out Err: string): Boolean;
function ValidateUsageSoft(const U: TTokenUsage; out Warn: string): Boolean; // 软：breakdown 关系
```

**严：** 未知 Role/Part kind 字符串 → 失败。  
**Message JSON 若含 `tools` 键：** 反序列化 **失败**（或实现选择：失败并指明「禁止第二真源」）——不得默默采用。

### 3.4 派生查询

```pascal
function CollectToolUses(const M: TMessage): specialize TArray<TToolCall>;
function CollectToolResults(const M: TMessage): specialize TArray<TToolResult>;
function PermissionClassAllowsParallel(C: TPermissionClass): Boolean;
function VisibleOutputTokens(const U: TTokenUsage): Int64;
function IsStableEventKind(const Kind: string): Boolean;
function IsValidOwnedJson / ValidateOwnedJson
```

### 3.4.1 流式折叠（ARCH §5 · 正式 API）

```pascal
type TAssistantBuild = record ... end;  // 累加器，非 runtime 状态机
function InitAssistantBuild: TAssistantBuild;
function ApplyStreamDelta(var B; const D: TStreamDelta; out Err): Boolean;
function FinishAssistantMessage(const B; const Id; out M; out Err): Boolean;
function FoldStreamDeltas(const Deltas; const Id; out M; out Err): Boolean;
{ K68/K73：思考时长盖章重载——单值 AThinkMs（=0 不盖）仅盖首个 pkThinking；
  列表 AThinkMsList 按序盖第 k 个 pkThinking（>0 才盖，短表余下不盖，向后兼容） }
function FoldStreamDeltas(const Deltas; const Id; out M; out Err; AThinkMs: Int64): Boolean; overload;
function FoldStreamDeltas(const Deltas; const Id; out M; out Err; const AThinkMsList: TInt64Array): Boolean; overload;
{ K71：头后流中断判定——deltas 含 transport_error 类 sdkError 即 True（字符串指纹域，存档兼容；确定性错误绝不重试，runtime 整轮重试唯一判定源） }
function StreamDeltasTransportBroken(const ADeltas: array of TStreamDelta): Boolean;
{ R-B82：取消半截折叠（安全前缀）——只保留 text/thinking 公开前缀、保持流顺序；
  工具调用一律不入历史（不伪造结果）；空/空白前缀返 False（不补造空回答）；
  成功时 M.Cancelled=True、Phase=mpCommentary。无 message_end 也能折叠。 }
function FoldStreamDeltasPartial(const Deltas: array of TStreamDelta;
  const AId: string; out M: TMessage; out Err: string): Boolean;
```

**纪律：** Fake / 门测 / runtime **共用**此路径；禁止在测试里重实现折叠。

### 3.5 序列化（经 core.json）

```pascal
function MessageToJSON / TryMessageFromJSON
function PartToJSON / TryPartFromJSON            // pkThinking 的 duration_ms 仅 >0 才发（K68，缺省兼容）
function EventToJSON / TryEventFromJSON          // 一行 events.jsonl 的对象体
function StreamDeltaToJSON / TryStreamDeltaFromJSON  // 测试/回放友好；非落盘权威
function ToolSpecToJSON / TryToolSpecFromJSON
function ToolCapabilitiesToJSON / TryToolCapabilitiesFromJSON  // S8 附带工具（能力声明往返）
function ToolCallToJSON(const C: TToolCall): string            // 附带工具（单向；调试/投影用，无 TryFrom）
function ToolResultToJSON(const R: TToolResult): string        // 附带工具（单向；同上）
```

失败路径返回 False + 错误串；**不**抛业务异常作为主 API（实现若用异常须可映射到 False）。

> **json 解析失败文面单源（R824，2026-10-16）**：`TryPartFromJSON`（自持解析腿）+ `TryParseRootObject`（公共前奏腿）两处 `'json parse error'` 手写；立 codec `kJsonParseErrorText` 叶常量唯一文本环（同单元内，零新依赖边），两腿同词消费 + 门测 protocol 直测（`test_protocol` 71→72：常量全串钉住 + TryPartFromJSON/TryMessageFromJSON/TryEventFromJSON 三真路同词等值；failing-first：先加门测报 4 unknown identifier 红，后加叶常量 + 接线转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

---

## 4. 序列化形状与 events.jsonl

### 4.1 events.jsonl（D19）

1. UTF-8；**一行一个** Event JSON 对象 + `\n`  
2. resume **只**重放 Event；Message 轨由 `message_appended` 等派生  
3. **禁止**就地改写历史行；压缩 = `meta_compacted`  
4. **禁止**多 envelope、无 Event 头的「裸 Message 主日志」（拒绝 codex 多类型 rollout 作主日志）

### 4.2 Message JSON（示意）

```json
{
  "id": "msg_…",
  "role": "assistant",
  "phase": "final_answer",
  "budget": { "tokens_used": 0, "tokens_limit": 0, "tools_used": 0, "tools_limit": 0 },
  "parts": [
    { "kind": "text", "text": "…" },
    { "kind": "thinking", "text": "…", "duration_ms": 4200 },
    { "kind": "tool_use", "id": "call_1", "name": "ReadFile", "input": {}, "status": "pending" },
    { "kind": "tool_result", "id": "call_1", "ok": true, "body_kind": "text", "text": "…" },
    { "kind": "image", "image_ref": "https://…" }
  ]
}
```

**禁止**顶层 `"tools": [...]`。`thinking` 的 `duration_ms` 仅 `>0` 才出现（K68；缺省=0=未知，旧存档兼容）。

### 4.3 Event JSON（示意）

```json
{
  "id": "evt_…",
  "ts": "2026-07-31T00:00:00Z",
  "source": "runtime",
  "kind": "message_appended",
  "payload": { /* Message 或其它约定对象 */ }
}
```

---

## 5. 错误与拒载

| 场景 | 行为 |
|------|------|
| 未知 `role` / Part `kind` / 非法枚举串 | `Try*FromJSON` / Validate → **失败** |
| Message 含权威 `tools` | **失败** |
| Part 载荷与 kind 不匹配 | ValidatePart 失败 |
| `ToolResult.Ok=false` | `Error` 须含阶段前缀 `[Inferring]`/`[Authorizing]`/`[Executing]` |
| `workspace_op_failed` | Payload 含操作名 + 恢复建议字段（与 workspace 文档对齐） |
| Session 文件损坏 | **session** 报 `SessionCorrupt`；非 protocol 异常类型 |

---

## 6. 不变量总表

1. 无 IO、无上层 `uses`、无业务过程符号（`ExecuteTool` / `CallProvider` / …）  
2. Role / Part kind / StreamDelta kind **闭集**；工具 **只在** parts  
3. StreamDelta 完备最小集见 §2.8；拼装在 provider  
4. Usage / Finish 语义见 §2.6–2.7  
5. Event 五字段 + P0 稳定 kind；一行一 Event  
6. 裁决只看 `PermissionClass`  
7. 压缩是 Meta 语义（`meta_compacted`）  
8. 逻辑根切换不经 protocol chdir API（无此 API）

---

## 7. 实现单元（M1）

```text
code888.protocol.types      // 全部 type + Make* 构造（含枚举名、派生投影）
code888.protocol.filechanges // 文件变更快照 codec/验证（依赖 types，§12）
code888.protocol.validate   // Validate* / TryStr* 门控（依赖 types + filechanges）
code888.protocol.fold       // 流式折叠 Init/Apply/Finish/Fold，见 §3.4.1（依赖 types + validate）
code888.protocol.codec      // JSON 编解码（含事件构造；依赖 types + filechanges）
code888.protocol            // facade：薄转发重导出，零行为；外部 uses code888.protocol 不变
```

无 `code888.protocol.construct` 单元；`uses code888.protocol.construct` 无法编译，新代码按需直用 `types`/`fold` 或经 facade。允许 M1 先单文件，但 **公开符号与本文 §2–§3 对齐**；拆分不改语义。

Plan 验收映射：`types → filechanges → validate / codec → fold → facade` 为无环拓扑；types 零 code888 依赖，filechanges 仅 types，validate/codec 仅 types+filechanges，fold 仅 types+validate，facade 保持原四子单元直接重导出。未登记叶子不得依赖 code888。`tests/protocol/check_dependencies.sh` 验证 49 条允许/禁止边；facade 重导出与直用子域单元等价（透传零拷贝、无额外分配，语义由子域承载）。

测试：`tests/protocol/` + `make test-protocol`；框架 **仅** `nextpas.core.test`。

---

## 8. 后移（明确不进 M1 域模型）

| 项 | 理由 |
|----|------|
| text-start/end 强制成对 | 最小集用 BlockId 足够 |
| step-start/finish | 多 step agent 再开 |
| Part: file_ref / audio / generic media | 产品未到 |
| ToolResult 多块 content | opencode 有；我们先 json\|text\|error |
| Reasoning summary + raw 双轨 | 单 thinking 文本 |
| EncryptedContent | 无需求 |
| codex TurnItem / ResponseItem 大族 | 属投影/能力扩展，不进域核心 |
| providerMetadata 全量上 Part | 需要时进 Event.Payload |
| ToolChoice | 属 provider `TCompletionOptions` 侧，不进 Message |

---

## 9. 开发纪律

1. 改形状前读本文 + §10 对照 + ARCHITECTURE  
2. 同步：provider CONTRACT/mappings、session、runtime、focused-gate、D20  
3. 新稳定 Event kind / Part kind → 先文档后代码  
4. 提交：`feat(protocol): …` 或 `docs(protocol): …`

---

## 10. 三仓对照与取舍

### 10.1 codex 显式取舍（`codex-rs/protocol`）

| codex | code888 | 理由 |
|-------|---------|------|
| 独立 protocol crate | **采纳** | 域/传输/运行时分离 |
| `ResponseItem` 大族（WebSearch、MCP、Collab…） | **拒绝入 protocol** | 最小域模型；能力走 tools + Event |
| `TurnItem` 展示项 | **拒绝** | runtime/tui 投影 |
| `ContentItem` Input/Output 分枚举 | **拒绝** | Role + Part 表达方向，降爆炸 |
| `MessagePhase` | **有限采纳** | 可选 Phase；缺省兼容 |
| `ReasoningItem` summary+raw | **简化** | 单 `pkThinking` |
| `EncryptedContent` | **后移** | 无需求 |
| FunctionCall / Output 分轨 | **采纳精神** | parts 内 tool_use/result + Status |
| rollout 多类型行 | **拒绝作主日志** | 仅 Event 行（D19） |

### 10.2 总表

| 主题 | codex | opencode | grok-build | **code888** |
|------|-------|----------|------------|-------------|
| 域模型位置 | protocol crate | `packages/llm` schema ≠ HTTP 包 | wire `ChatMessage` 近产品 | **独立 protocol** |
| 内容 | 多 Content/Turn/Response | tagged Part + reasoning | text/image + 挂件 `tool_calls` | **五 Part + kind**；工具只在 parts |
| 流 | 丰富 | **完整 Event 谱 + Usage** | Chunk + ToolCallDelta + FinishReason | **折叠 → StreamDelta 完备最小集** |
| Usage | 有 | **inclusive + breakdown 不变量** | prompt/completion/details | **TTokenUsage** + VisibleOutput |
| 日志 | 多 envelope rollout | session 模型 | updates.jsonl | **Event 一行** |
| 工具声明 | 动态 tools 等 | ToolDefinition + description | FunctionTool | **TToolSpec**（含 Description） |
| 权限 | 另一子系统 | — | 能力档 | **PermissionClass 在 protocol 形状**；裁决在 permission |

**拒绝：** wire 真源；Message.tools 双轨；公开 raw body 流；TurnItem 进 protocol；臆造 Usage breakdown。

---

## 11. 相关

| 文档 | 用途 |
|------|------|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 流图、组装、单元关系 |
| [README.md](README.md) | 入口 |
| [tests/focused-gate.md](tests/focused-gate.md) | 模块门测 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | 消费 Delta |
| [../provider/mappings/](../provider/mappings/) | 厂商字段 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | events.jsonl |
| [../reference-codebases.md](../reference-codebases.md) | 三仓索引 |
| [../module-registry.md](../module-registry.md) | 依赖 |

---

本文件为 protocol **实现、评审与门测的唯一真源**。与实现冲突时先改本文（或显式修订 Dn），再改代码。


## 12. 工具结果文件变更事实（I01a-d / protocol 切片）

`TToolResult.FileChanges: TOwnedJson` 是执行结果拥有的不可变 JSON 快照。
空串代表没有呈现事实，写出时省略 `file_changes`，旧消息字节形状保持不变。
非空形状：

```json
{"files":[{"path":"a.txt","action":"update","old_known":true,"new_known":true,
"old_text":"before","new_text":"after","truncated":false}],"omitted":0}
```

- `TFileChange` 提供 `Path/Action/OldKnown/NewKnown/OldText/NewText/Truncated`；
  动作闭集 `create/update/delete`。`TFileChanges` 含 `Files` 和非负 Integer `Omitted`。
- `OldKnown/NewKnown` 表示对应全文完整已知；未知侧文本必须空。空文件已知
  文本为空；create 的已知前像为空，delete 的已知后像为空。`Truncated=true`
  表示至少一侧受帽不可完整捕获；两侧全已知时不得标 truncated。create 的
  前像与 delete 的后像必须已知为空。
- 事实只描述已应用变更，批次失败允许保留先前成功文件；拒绝/dry-run 无已应用
  事实。权限、捕获、部分失败归工具执行层，本模块只验证纯形状。
- 边界：最多 64 个文件；path 为非空无 NUL 的 UTF-8，≤4096 bytes；每侧完整
  文本 ≤64KiB，无 NUL 的 UTF-8；路径与两侧文本合计 ≤256KiB；wire ≤2MiB。
  超出显示预算时执行层记录 unknown/truncated，超文件数记非负 `omitted`。
- `FileChangesToJSON` 验证后编码，无效输入抛 core.base `EInvalidArgument`；
  `TryFileChangesFromJSON` 验证类型/闭集/预算/已知侧不变量，失败 False+Err，
  输出清空；`ValidateFileChangesJSON` 使用同一解码门，空串合法。
- Message/Part 与独立 ToolResult writer 共用一个结果字段 writer；`file_changes`
  仅适用于 tool_result，存在但类型错误/空值/矛盾时拒绝。session/runtime 的
  普通 record/string 复制保持 owned 快照，不引入共享可变数组。
- 复用：归属 protocol.filechanges，工具写入、会话编解码与 ACP/UI 读取共用；
  无 fs/权限/厂商依赖。新动作须扩枚举/codec/契约和测试。

五仓取舍：采用 grok-build `xai-grok-tools/src/types/output.rs` 的结果拥有 old/new、
deepseek-harness `packages/core/tools/src/presentation.ts` 的结果时 diff、codex
SDK `items.ts` 的动作与状态分离；opencode `acp/permission.ts` 对脚本重复变更
事后重读的拒绝说明了归属边界；t3code `provider-opencode/.../toolItems.ts`
提供中立投影参照。选 immutable owned snapshot 适配本仓值复制；typed 临时
结构限于编解码，未知值不补造 diff。执行捕获与 ACP 视图在后续串行切片。


## 13. 消息构造与完整折叠默认值（I01a-g，R27）

`MakeMessage` 从 `Default(TMessage)` 构造后赋 Id/Role/Parts；所有角色的
新消息均为 `Cancelled=False`、`Phase=mpNone`、零 Budget。完整折叠成功后
按终态赋 Phase/Usage；`FoldStreamDeltasPartial` 成功时显式置取消标记。

`FinishAssistantMessage` 和完整 `FoldStreamDeltas` 在入口初始化输出记录。
未完成/失败build等前置拒绝，以及ApplyStreamDelta的早退，均清掉旧标量
与引用内容；Finish 保持原 assistant Role。后续成功组装按显式赋值生成，
校验错误仍通过 False+Err 报告。部分取消的安全前缀规则保持 §3.4.1。

JSON 继续只在真取消时写 `cancelled:true`；旧缺键按 False 解码。已存盘的
历史记录保持原事实，无自动修写；新构造、续答与重新载入不继承旧取消标记。
公开签名、CLI、配置与事件格式保持，无调用迁移。

复用归属：protocol.types 拥有新消息默认值，protocol.fold 负责输出生命周期，
provider/runtime/session/ACP 共用；Pascal 原生 Default 可覆盖后继新增字段，
零额外 IO、工具层或 core 能力。新增字段时扩展契约和构造/失败门。

### 五仓取舍

| 来源（本机源码） | 借鉴与边界 |
|---|---|
| codex `codex-rs/protocol/src/items.rs::AgentMessageItem` | 可选元数据有明确 serde 缺省；借默认值显式化，Rust 自动初始化语义无需照搬。 |
| opencode `packages/ai/src/schema/messages.ts::AssistantMessage/make` | 新对象构造收敛 schema；借唯一构造入口，保留本仓值 record。 |
| grok-build `crates/codegen/xai-grok-shell/src/session/acp_conversion.rs`（取消条目测试） | completed 条目无 meta，取消条目显式 true；性能/UI 维度借明确标志，不在投影层修补持久事实。 |
| deepseek-harness `packages/acp/acp/src/updates.ts::assistantUpdates` | 从已提交消息投影；借事实所有权，取消元数据在消息构造层确定。 |
| t3code `packages/contracts/src/orchestrationV2.ts::OrchestrationV2RunStatus` | completed/interrupted/failed/cancelled 闭集区分；本轮保持现有 Boolean wire，不扩状态模型。 |

五仓均没有 Pascal 托管 record 的 `out` 标量清零问题；该语言级处理采用
`Default(TMessage)`。R25 Zed 成功回复的异常标记是派生线索；本轮原生产
源码确定性复现的是两个失败输出残留，成功构造/折叠用例属于回归保护。
证据见 [message-defaults.log](../plans/verify/message-defaults.log)。


### 13.1 文本便捷入口默认值（I01a-i，R29）

`MakeTextMessage` 委托 `MakeMessage(AId, ARole, [MakeTextPart(AText)])`；
`TryMakeTextMessage` 入口整体初始化输出，再严格解析 role 并调用相同文本入口。
未知 role 返回 False、原 `UnknownRoleText` 错误与空消息（默认 mrUser、零预算、
mpNone、Cancelled=False）。完整构造默认值只由 MakeMessage 拥有。

R28 历史投影测试揭示了两个便捷入口仍沿用旧字段清单。R29 原源码三门
1/2/0，确定复现直接文本构造和未知 role 失败输出的取消残留；已知 role
成功路径原本通过，保持为回归门。此项补齐 R27 的接口覆盖，R27 当时的
失败证据和实际范围保持不变。新记录确定初始化，旧持久消息不自动改写。

复用与五仓选择沿用本节上表：显式缺省、唯一构造器与 committed 消息事实；
性能/UI 继续锚 grok-build 的完整/取消标志分离。本次无新类型、依赖、配置、
CLI 或 wire 字段，无 core 反哺需求。证据 [text-message-defaults.log](../plans/verify/text-message-defaults.log)。


### 13.2 新工具调用错误元数据默认值（R30）

`MakeToolCall` 对每个新调用显式将 `InputError` 置空。该构造器允许复用
调用方存储，因此不得将旧调用的坏参数原因带入新的合法调用；缺省输入
仍规范化为 `{}`，Id/Name/Status 保持传入值。

Fold 发现无效/截断/长度超限参数后，仍通过 `InputError` 保存具名失败事实；
codec 非空时继续编码并往返。runtime 在执行和权限门前检查它，行为不变。
R30 的原生产复用红门为 0/1/0；修复后新值和三种显式原因 codec 门均通过。
此项只清理新构造，不重写已提交调用。

复用归属：protocol.types 是 `TToolCall` 新值的唯一构造入口；fold 负责
生成解析失败事实，codec/session 保真，runtime 消费失败原因。零新 API、
配置、wire 字段或 core 能力；五仓默认值与事实所有权取舍沿用 §13 表。
证据见 [tool-call-defaults.log](../plans/verify/tool-call-defaults.log)。
