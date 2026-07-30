# protocol/README.md

> code888/protocol — 第 4 层最稳定纯数据结构契约（Phase 0）

## 1. 模块职责

协议层是整个 agent 的**最稳定契约**，定义系统内所有模块交互所用的纯数据结构。它位于五平面中的第 4 层（Protocol），是 runtime、session、tools、hooks、provider、workspace、config、server 等上层模块的共同语言。

```
Surfaces (cli / tui / headless)
    ↓
Runtime  (agent 状态机)
    ↓
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec …)   ← 本模块，最稳定
    ↓
nextpas.core.* (http, json, fs, process, git, tui, …)
```

**核心原则**：

- 纯数据结构，零业务逻辑
- 只定义类型和契约，不实现任何行为
- 所有层只能通过 `Message` / `Event` / `WorkspaceCommand` 交互
- 任何层改动必须保持协议向后兼容
- 依赖只朝内：protocol 不依赖任何上层模块

**禁止项**：

- 禁止在 protocol 中实现 Runtime 状态推进、工具执行、权限裁决
- 禁止依赖 `runtime` / `session` / `tools` / `hooks` / `provider` / `workspace` / `cli` / `tui` / `server`
- 禁止直接 chdir、调用 git、读写业务文件、发起 HTTP 到大模型
- 禁止把 agent 特有类型下沉为「业务过程」；通用能力应反哺 `nextpas.core`

## 2. 核心概念

### 2.1 消息模型（Message / Part）

`Message` 是 agent 与用户/工具之间的通信单元。每条消息包含多个 `Part`，每个 Part 代表一种内容类型（D5：Parts 对齐主流）：

| PartKind | 含义 | 典型来源 |
|----------|------|---------|
| `text` | 普通文本 | 用户输入 / 模型回复 |
| `thinking` | 模型推理过程（extended thinking） | Provider 流式输出 |
| `tool_use` | 工具调用请求 | 模型决定调用某工具 |
| `tool_result` | 工具执行结果 | Runtime 执行后回填 |
| `image` | 图片（URL 或 data URI） | 用户上传 / 工具产出 |

历史以**追加**为主；压缩是显式 `Meta` 动作，不是静默改写历史轨。

### 2.2 工具协议（ToolCall / ToolResult / ToolSpec）

工具调用遵循严格的三段式契约：

1. **声明**（`ToolSpec`）：注册时声明名称、输入 JSON Schema、`PermissionClass` 和副作用
2. **调用**（`ToolCall`）：模型发起调用，携带 id、name、input；状态 `pending → executing → completed`
3. **结果**（`ToolResult`）：执行后回填 `ok/output` 或 `error`（错误必须含阶段）

### 2.3 权限分类（PermissionClass）

```pascal
type PermissionClass = enum { Pure, Read, Write, Exec, Net, Meta }
```

| 分类 | 含义 | 并行策略（D6） |
|------|------|----------------|
| Pure | 无副作用计算 | 可并行 |
| Read | 只读文件/数据 | 可并行 |
| Write | 写文件/数据 | 串行 |
| Exec | 执行命令 | 串行 |
| Net | 网络请求 | 串行 |
| Meta | 系统级操作（压缩历史等） | 串行 |

Runtime / workspace.permission 裁决时**只看 `PermissionClass`，不看工具名**。

### 2.4 事件（Event）

Event 是系统内部的状态变化通知（D7：Event 为主，快照为辅）。必须包含**时间戳**和**来源**，用于回放与诊断。session 的 history、hooks 的触发、TUI 的渲染更新都依赖 Event 总线。

### 2.5 预算（Budget）

Budget 追踪单次会话的 token 消耗和工具调用次数，支持原子释放。耗尽时由 Runtime 转入相应状态；`BudgetExhausted` 由 session 契约承载剩余量语义。

### 2.6 工作区命令（WorkspaceCommand）

逻辑根切换与 worktree 生命周期必须经过 `WorkspaceCommand`；Agent **绝不直接 chdir**（D15）。Workspace 侧事件进入 Event 总线，与 protocol 共享「命令 / 事件」语义基础。

## 3. 公开入口

protocol 是**类型契约模块**，没有可执行入口函数。公开表面 = CONTRACT 中的类型与不变量。

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 消息 | `Message` / `Part` | 通信单元与内容变体 | [CONTRACT.md](CONTRACT.md) §2 |
| 工具 | `ToolCall` / `ToolResult` / `ToolSpec` | 声明-调用-结果三段式 | [CONTRACT.md](CONTRACT.md) §2 |
| 权限 | `PermissionClass` | Pure…Meta，裁决只看 class | [CONTRACT.md](CONTRACT.md) §2 |
| 交互通道 | `Event` / `WorkspaceCommand` | 层间唯一交互载体（不变量） | [CONTRACT.md](CONTRACT.md) §3 |
| 资源 | `Budget` | 挂在 Message / Session 上的预算字段 | [CONTRACT.md](CONTRACT.md) §2 |

### 3.1 公开类型速查

```pascal
type Message = record
  id      : string
  role    : string           // "user" | "assistant" | "system"
  parts   : array of Part
  tools   : array of ToolCall   // 可选：本轮工具调用
  budget  : Budget
end;

type Part = record
  case kind : PartKind of
    text        : string
    thinking    : string
    tool_use    : ToolCall
    tool_result : ToolResult
    image       : string       // url / data URI
end;

type ToolCall = record
  id       : string
  name     : string
  input    : JSONValue
  status   : ToolStatus        // pending / executing / completed
end;

type ToolResult = record
  id     : string
  ok     : boolean
  output : JSONValue
  error  : string              // 含阶段：Inferring / Authorizing / Executing
end;

type ToolSpec = record
  name       : string
  input      : JSONSchema
  class      : PermissionClass
  sideeffect : SideEffect
end;

type PermissionClass = enum { Pure, Read, Write, Exec, Net, Meta }
```

完整类型定义、不变量与错误契约见 **[CONTRACT.md](CONTRACT.md)**。架构与邻层交界见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 构造一条用户消息

```pascal
var msg: Message;
msg.id   := GenerateId();
msg.role := 'user';
msg.parts := [Part{ kind: text, text: '帮我看看 src/main.pas 有没有编译警告' }];
msg.budget := DefaultBudget();
```

### 4.2 声明一个工具

```pascal
var spec: ToolSpec;
spec.name  := 'ReadFile';
spec.input := ParseJSONSchema(
  '{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}'
);
spec.class := Read;
spec.sideeffect := None;
```

### 4.3 处理工具调用流程

```pascal
// 模型返回 tool_use Part
call := part.tool_use;
// { id: "call_1", name: "ReadFile", input: {"path":"src/main.pas"}, status: pending }

// Runtime 推进状态：pending → executing
call.status := Executing;

// 执行后回填结果
result: ToolResult;
result.id     := call.id;
result.ok     := True;
result.output := ReadFileContent('src/main.pas');

// 失败时必须带阶段
result.ok    := False;
result.error := '[Executing] 文件不存在: src/main.pas';
```

### 4.4 权限裁决（消费方示意）

```pascal
// Runtime / permission 根据 PermissionClass 决定是否需要用户确认
// 裁决只看 class，不看工具名
case spec.class of
  Pure, Read  : Authorized := True;          // 自动放行
  Write, Exec : Authorized := AskUser();     // 需要确认
  Net         : Authorized := CheckPolicy(); // 策略裁决
  Meta        : Authorized := IsTrusted();   // 信任检查
end;
```

### 4.5 历史追加与 Meta 压缩

```pascal
// 正常路径：只追加，不改写既有 Message
AppendHistory(session, newMsg);

// 压缩是显式 Meta 动作，不是静默原地改历史
// 对应 PermissionClass.Meta；须经权限与可观测 Event
```

## 5. 依赖与边界

| 邻模块 | 如何使用 protocol |
|--------|------------------|
| runtime | 通过 `Message` 推进状态机，通过 `ToolCall`/`ToolResult` 驱动工具执行，发 `WorkspaceCommand` |
| session | 持有 `Message[]` 历史轨，维护 `Budget`，事件队列与快照 |
| provider | 接收 `Message[]` + `ToolSpec[]`，流式返回 `Part` |
| tools | 注册 `ToolSpec`，执行后产出 `ToolResult` |
| hooks | 监听 `Event` 总线，在 PreToolUse / PostToolUse 等阶段注入逻辑 |
| workspace | 通过 `WorkspaceCommand` / WorkspaceEvent 交互（子类型属 workspace，基础语义与 protocol 对齐） |
| config | 读取配置影响 `Budget` 默认值与 `PermissionClass` 策略 |
| server | LSP/RPC 载荷使用 `Message` / `Part` / `Event` 语义 |

**依赖方向**：

- protocol **不依赖**任何 code888 上层模块
- 上层模块**只使用** protocol 暴露的类型
- 通用 JSON/HTTP 等结构若更适合 core，**反哺** `nextpas.core`，protocol 只保留 agent 语义

### 5.1 开发补丁规则

1. **必须先读** `CONTRACT.md` — 公开类型、不变量、错误契约
2. 确认向后兼容；新增枚举值须评估上层 pattern match
3. 不引入业务逻辑；只加字段/类型，不跨模块塞逻辑
4. 新增类型应附带 JSON Schema 定义（实现阶段）
5. 测试见 [tests/focused-gate.md](tests/focused-gate.md)

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、不变量、错误契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 模块位置、数据流、邻层交界、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误 / 不变量 / 依赖门测试与覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面、**D1–D28**、文档契约 |
| [../module-registry.md](../module-registry.md) | 模块 owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |

---

本文件作为 protocol 层导航。后续所有模块契约都必须与此对齐。
