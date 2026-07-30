# protocol CONTRACT.md

> code888/protocol — **agent 域模型**契约（旗舰真源）  
> 决策 **D5 / D6 / D7 / D19 / D20**（含流式面 **StreamDelta**）  
> 设计方法：对照 codex / opencode / grok-build 择优（§8）；**不是** HTTP/OpenAI wire。

## 1. 模块职责与边界

### 1.1 是什么

协议层是 code888 **最稳定的纯数据契约**：定义全系统共用的 **Message / Part / Event / Tool\*** 等形状。  
**零业务逻辑、零 IO**（无 HTTP、无 git、无 chdir、无落盘实现）。

### 1.2 与 provider 的关系（钉死）

| | protocol | provider |
|--|----------|----------|
| 角色 | **域模型**（我们内部说什么） | **供应商适配**（外面模型怎么说） |
| 依赖 | 禁止 depends provider | **必须** depends protocol |
| 知 vendor？ | **否** | **是**（仅适配器内） |
| 流式 | 定义 **StreamDelta** 形状 | 产出 StreamDelta（解析 SSE **在 provider 内**） |

```text
vendor wire (OpenAI/Anthropic/…)
        │  仅 provider 适配器可见
        ▼
   StreamDelta / Message / Part     ← protocol 形状
        │
   runtime / session / tools / tui  ← 只认 protocol + TLLMProvider 门面
```

### 1.3 禁止

- Runtime 推进、工具执行、权限裁决、HTTP、git、chdir  
- `uses` 任何上层 code888 模块  
- 把厂商 wire JSON 当作 session 权威模型  
- 静默扩展 Part 种类（须改本 CONTRACT + D20）

---

## 2. 公开类型

### 2.1 Role（闭枚举）

```pascal
type TMessageRole = (mrUser, mrAssistant, mrSystem, mrTool);
// 序列化：user | assistant | system | tool
```

**禁止**自由字符串当正式 role（实现可在边界把未知 role 映射为错误）。

### 2.2 Part（D5 / D20 · tagged union）

```pascal
type TPartKind = (pkText, pkThinking, pkToolUse, pkToolResult, pkImage);
// 序列化 kind：text | thinking | tool_use | tool_result | image
// thinking ≡ 业界 reasoning（opencode ReasoningPart / codex Reasoning item）

type TPart = record
  Kind : TPartKind
  // 按 Kind 有效（其它字段忽略或空）：
  Text       : string      // pkText / pkThinking
  ToolUse    : TToolCall   // pkToolUse
  ToolResult : TToolResult // pkToolResult
  ImageRef   : string      // pkImage：URL 或 data URI
end;
```

**JSON 序列化（钉死）：** 每个 Part 为对象，**必含** `"kind"` 字段（tagged union，学 opencode `type` 标签）。  
无效 / 缺失 kind → 加载方报错（session：`SessionCorrupt` 或拒载该行）。

**Part 范围（D20）：** 仅上表五类。`file_ref` / 通用 `media` / `audio` **后移**。

### 2.3 Message

```pascal
type TMessage = record
  Id     : string
  Role   : TMessageRole
  Parts  : array of TPart   // 有序；可空
  Budget : TBudget          // 可选语义；默认零值表示未挂载
end;
```

**工具调用唯一真源：** 仅 `Parts` 中的 `pkToolUse` / `pkToolResult`。  

```text
禁止：Message 级并行 tools[] 作为第二真源（旧稿已废止）
允许：派生视图 API（如 CollectToolUses(Msg)）由实现提供，不入权威 jsonl
```

学 **opencode**（tool 亦为 ContentPart）+ **codex**（调用与输出分轨清晰），拒绝 **grok wire** 上 `tool_calls` 挂 message 当内部权威。

### 2.4 工具三段式

```pascal
type TToolStatus = (tsPending, tsExecuting, tsCompleted);
// pending | executing | completed
// 失败：status=completed 且 ToolResult.Ok=false

type TToolCall = record
  Id     : string
  Name   : string
  Input  : TJSONValue      // = nextpas.core.json 公开值类型（见 §2.8）
  Status : TToolStatus
end;

type TToolResult = record
  Id     : string
  Ok     : boolean
  Output : TJSONValue      // 成功
  Error  : string          // 失败；须含阶段 Inferring|Authorizing|Executing
end;

type TSideEffect = (seNone, seFilesystem, seProcess, seNetwork, seSessionMeta);

type TPermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);

type TToolSpec = record
  Name       : string
  Input      : TJSONValue  // JSON Schema 对象（或项目约定 schema 文档）
  Class      : TPermissionClass
  SideEffect : TSideEffect
end;
```

裁决 **只看 `PermissionClass`，不看工具名**（D6）。

### 2.5 StreamDelta（D20 流式面 · 最小集）

完整 assistant `TMessage` 由 **runtime** 组装；流式路径上 provider 产出增量：

```pascal
type TStreamDeltaKind = (
  sdkTextDelta,       // text_delta
  sdkThinkingDelta,   // thinking_delta
  sdkToolUseDelta,    // tool_use_delta（id/name/args 片可分多次）
  sdkMessageEnd,      // message_end（本轮模型输出结束）
  sdkError            // error（可携带码与消息）
);

type TStreamDelta = record
  Kind        : TStreamDeltaKind
  Text        : string      // text/thinking 增量
  ToolId      : string      // tool_use
  ToolName    : string
  ToolArgsFrag: string      // 参数 JSON 碎片（可拼接）
  ErrorCode   : string      // sdkError
  ErrorMessage: string
  Done        : boolean     // message_end 时 True；或错误终态
end;
```

**不变量：**

1. delta **不**替代权威 `events.jsonl` 行类型（落盘仍以 Event 为主；delta 落盘后相）。  
2. provider **必须**能把厂商流映射为 delta；**禁止**把未解析 HTTP body 当作对上协议。  
3. Fake/Replay 与真适配器 **同一** delta 形状。

### 2.6 Event（D7 / D19 / D20）

```pascal
type TEvent = record
  Id      : string      // 唯一
  Ts      : string      // RFC3339 推荐；实现期固定一种
  Source  : string      // runtime|session|workspace|hooks|provider|…
  Kind    : string      // 见稳定表
  Payload : TJSONValue
end;
```

**P0 稳定 kind（扩展须改本文）：**

| kind | payload 要点 |
|------|----------------|
| `message_appended` | `message` : TMessage |
| `tool_call_updated` | `tool_call` : TToolCall |
| `tool_result_appended` | `tool_result` : TToolResult |
| `meta_compacted` | 压缩范围与摘要（**不**改写旧行） |
| `budget_updated` | TBudget 快照 |
| `session_state` | 状态名字符串 |
| `workspace_*` | 与 workspace 文档对齐的前缀族 |

### 2.7 Budget

```pascal
type TBudget = record
  TokensUsed  : integer
  TokensLimit : integer
  ToolsUsed   : integer
  ToolsLimit  : integer
end;
```

protocol **不**实现扣减；只定义形状。

### 2.8 JSON 类型

```text
TJSONValue  →  nextpas.core.json 的公开值/DOM 类型（实现 uses 以 core 文档为准）
```

禁止在 protocol 再发明第二套 JSON AST。

### 2.9 Workspace 交界

`WorkspaceCommand` 形状属 **workspace** CONTRACT；protocol 只要求：逻辑根变更经命令、结果可进 Event。Agent **禁止** chdir（D15）。

---

## 3. 序列化与 `events.jsonl`（D19 / D20）

1. **一行 = 一个完整 Event 对象**（UTF-8 JSON + `\n`）。  
2. **权威 resume 只重放 Event**；Message **不是**权威行类型。  
3. Message 入史：`kind=message_appended`。  
4. **禁止**就地改写历史行；压缩 = 追加 `meta_compacted`。  
5. **禁止**多 envelope 混挂无 Event 头的主日志（可导出转换，不作主路径）。

---

## 4. 不变量

1. 历史追加为主；压缩是显式 Meta Event  
2. 跨层交互：Message / StreamDelta / Event / ToolSpec /（WorkspaceCommand 在 workspace）  
3. Part 仅五类；Role 仅四枚举  
4. 工具真源只在 Parts  
5. Event 必含 id、ts、source、kind、payload  
6. 本模块无业务过程、无 IO  
7. 依赖只朝内  

---

## 5. 错误契约

- `ToolResult.Error` 含阶段：`Inferring` / `Authorizing` / `Executing`  
- 坏 jsonl：session `SessionCorrupt`；protocol 只保证形状  
- 未知 Part kind / Role：拒载或显式错误，禁止静默丢弃当成功  

---

## 6. 开发契约

- 改前读本文 + bridge；关键改动做三仓对照短表（§8 / ARCH）  
- 补丁不跨模块塞逻辑  
- 改 Part/Event/Delta：同步 D20、session D19、provider、focused-gate  
- 实现：`code888.protocol*`；测试 `tests/protocol` + focused-gate  

---

## 7. 相关文档

| 文档 | 说明 |
|------|------|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 对照表、数据流 |
| [README.md](README.md) | 导航 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | 消费 StreamDelta / Message |
| [../session/CONTRACT.md](../session/CONTRACT.md) | 落盘 |
| [../reference-codebases.md](../reference-codebases.md) | 对照索引 |
| [../design-conventions.md](../design-conventions.md) | §0 / D5–D7 / D20 |

---

## 8. 业界对照摘要（择优）

| 主题 | codex | opencode | grok-build | **code888** |
|------|-------|----------|------------|-------------|
| 域模型独立 | protocol crate | llm schema ≠ HTTP API 包 | wire 与产品缠绕偏多 | **独立 protocol 模块** |
| Part/工具 | item 分轨清晰 | tagged ContentPart 含 tool/reasoning | tool_calls 挂 message | **Parts 唯一真源 + kind 标签** |
| 流式 | 类型化事件 | stream/turn 原语 | SSE 收集在壳层 | **StreamDelta 进 protocol** |
| 权威日志 | rollout 丰富 | session 侧 | updates.jsonl 等 | **Event 一行一对象（D19）** |

**拒绝：** wire ChatMessage 当内部真源；Message.tools 双轨；无标签 Part JSON。

---

本文件为 protocol **实现与评审真源**。旧「Phase 0 示意」稿中与本文冲突处以本文为准。
