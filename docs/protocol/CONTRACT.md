# protocol CONTRACT.md

> code888/protocol — 协议层契约（Phase 0）  
> 决策 **D5 / D6 / D7 / D19 / D20**；会话落盘一行一 Event 见 [`../session/CONTRACT.md`](../session/CONTRACT.md) §6。

## 1. 模块职责

协议层是整个 agent 的**最稳定契约**：只定义类型与不变量，**零业务逻辑**。  
任何层只能通过本层类型（及文档约定的 Workspace 命令/事件形状）交互。

**禁止**：实现 Runtime 推进、工具执行、权限裁决、HTTP、git、chdir。

## 2. 公开类型

### 2.1 Message / Part（D5 / D20）

```pascal
type PartKind = (pkText, pkThinking, pkToolUse, pkToolResult, pkImage);
// 序列化名：text | thinking | tool_use | tool_result | image

type Part = record
  kind : PartKind
  // 按 kind 有效：
  text        : string       // pkText / pkThinking 的正文；thinking 仅模型推理
  tool_use    : ToolCall     // pkToolUse
  tool_result : ToolResult   // pkToolResult
  image_ref   : string       // pkImage：URL 或 data URI
end;

type Message = record
  id     : string
  role   : string            // 如 user | assistant | system | tool（扩展须文档化）
  parts  : array of Part     // 有序；可空数组（边界用例）
  tools  : array of ToolCall // 可选；与 parts 内 tool_use 并存时语义由 runtime 归一
  budget : Budget            // 可选挂载
end;
```

**Part 变体范围（D20 冻结）**：仅上表五类。`file_ref` / `audio` 等 **后移**；新增须改本 CONTRACT + 兼容策略，禁止静默扩展。

### 2.2 工具三段式

```pascal
type ToolStatus = (tsPending, tsExecuting, tsCompleted);
// 序列化：pending | executing | completed
// 失败完成：status=completed 且结果在对应 ToolResult.ok=false（或等价）；不另增 failed 枚举除非将来修订

type ToolCall = record
  id     : string
  name   : string
  input  : JSONValue
  status : ToolStatus
end;

type ToolResult = record
  id     : string
  ok     : boolean
  output : JSONValue         // 成功时
  error  : string            // 失败时；须含阶段 Inferring|Authorizing|Executing
end;

type SideEffect = (seNone, seFilesystem, seProcess, seNetwork, seSessionMeta);
// 实现可细化；ToolSpec 必须声明

type PermissionClass = (pcPure, pcRead, pcWrite, pcExec, pcNet, pcMeta);
// Pure | Read | Write | Exec | Net | Meta

type ToolSpec = record
  name       : string
  input      : JSONSchema      // 或 JSONValue 模式文档
  class      : PermissionClass
  sideeffect : SideEffect
end;
```

裁决 **只看 `PermissionClass`，不看工具名**（D6 并行策略：Read/Pure 可并行；Write/Exec/Net/Meta 策略串行）。

### 2.3 Event（D7 / D19 / D20）

```pascal
type Event = record
  id      : string           // 事件唯一 id
  ts      : string           // 时间戳（实现期固定一种：RFC3339 推荐）
  source  : string           // 来源：模块或平面，如 runtime|session|workspace|hooks|provider
  kind    : string           // 事件名，如 message_appended|tool_call_updated|meta_compacted|…
  payload : JSONValue        // 种类相关负载；无业务可执行逻辑
end;
```

**最小头五字段均为必选**（D20）。禁止权威日志使用「无 id/source 的瘦事件」作为唯一格式。

常用 `kind`（非穷尽，可追加但须文档化）：

| kind（示意） | payload 要点 |
|--------------|--------------|
| `message_appended` | `message` : Message |
| `tool_call_updated` | `tool_call` : ToolCall |
| `tool_result_appended` | `tool_result` : ToolResult |
| `meta_compacted` | 压缩范围与摘要（**不**改写旧 jsonl 行） |
| `budget_updated` | Budget 快照 |
| `session_state` | AgentState 或会话级状态名 |
| `workspace_*` | 与 WorkspaceEvent 对齐的载荷 |

### 2.4 Budget

```pascal
type Budget = record
  // 字段实现期可增；语义：token 与工具次数可计数、可原子释放
  tokens_used    : integer
  tokens_limit   : integer
  tools_used     : integer
  tools_limit    : integer
end;
```

### 2.5 Workspace 交界类型

逻辑根切换等 **命令** 形状由 workspace 契约定义（`WorkspaceCommand`）；其 **结果/进度** 以 Event（或 workspace 文档中的 Event 变体）进入总线。  
protocol **不**实现命令执行；可共享「可序列化记录」形状。Agent **禁止** chdir（D15）。

## 3. 序列化与 `events.jsonl`（D19 / D20）

1. **一行 = 一个完整 `Event` 对象**（JSON 对象，UTF-8，`\n` 分隔）。  
2. **权威 resume 只重放 Event**；`Message` **不**作为权威 jsonl 行类型。  
3. Message 进入历史：通过 `kind=message_appended`（或等价）的 Event；`messages.jsonl` 仅为可选缓存。  
4. **禁止**就地改写已追加行；压缩 = 追加 `meta_compacted`（或等价 Meta kind）。  
5. **禁止** codex 式「同一文件混多种无 Event 头的 envelope」作为 code888 权威格式（可在导出工具中转换，不作主路径）。

## 4. 不变量

1. 历史追加为主；压缩是显式 Meta（Event），不是静默改写  
2. 跨层交互只通过 Message / Event / WorkspaceCommand（及文档化的结果事件）  
3. 逻辑根切换必须经 WorkspaceCommand；Agent 不 chdir  
4. Tool 必须声明 PermissionClass；裁决不看工具名  
5. Event 必须含 **id、ts、source、kind、payload**  
6. Part 仅五类（D20）；扩展走契约修订  
7. 本模块无业务过程、无 IO 副作用  
8. 依赖只朝内（不 uses runtime/session/tools/…）  

## 5. 错误契约

- `ToolResult.error` 必须包含阶段：`Inferring` / `Authorizing` / `Executing`  
- Workspace 失败类事件/结果必须含操作名与恢复建议（与 workspace 契约一致）  
- 无法解析的 jsonl 行：session 层报 `SessionCorrupt`；protocol 只保证类型形状  

## 6. 开发契约

- 任何层改动必须先读此 CONTRACT  
- 补丁只加字段/方法，不跨模块塞逻辑  
- 通用容器若无 agent 语义 → 反哺 `nextpas.core`  
- 改 Part/Event 形状：同步 D20、session D19、focused-gate  

## 7. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航与数据流 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测 |
| [../session/CONTRACT.md](../session/CONTRACT.md) §6 | 落盘 |
| [../design-conventions.md](../design-conventions.md) | D5–D7、D19、D20 |
| [../reference-codebases.md](../reference-codebases.md) | 外部对照（行为参考，非 API） |

---

本文件作为 protocol 层稳定契约。后续所有模块契约都必须与此对齐。
