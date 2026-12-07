# hooks/README.md

> **状态**：M10 DONE（S1-S5 + 外部执行器落地） · 门测 `make test-hooks` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/hooks — 钩子能力导航（Phase 0）

## 1. 模块职责

钩子层提供事件驱动的扩展机制，允许外部插件或代码在特定阶段注入自定义逻辑。它是 agent 行为的**旁路观察点与拦截点**，不取代 runtime / tools 主路径。

hooks 位于五平面第 3 层（Session · Hooks · Tools · Workspace · Provider · Config），由 runtime / tools 在生命周期节点触发。

核心职责：

- **事件拦截**：在工具执行前后、会话生命周期、预算耗尽、工作区事件等节点触发回调
- **扩展注入**：日志、审计、指标、权限增强等非核心逻辑外置
- **解耦**：将横切关注点从 runtime/tools/session 剥离，保持主模块纯净
- **生命周期**：`RegisterHook` / `DeregisterHook` 完整注册与注销

**核心约束（CONTRACT）**：

- 钩子必须在约定阶段执行（如 `PreToolUse` 在工具执行前）
- 钩子调用**不可阻塞**主流程
- 钩子实现必须通过 **protocol `Event`** 传递事件语义

**禁止项**：

- 禁止 hooks 直接 chdir、直接调 git、直接执行工具
- 禁止 hooks 修改 session 生命周期（可只读 `HookContext.session`）
- 禁止同步长耗时逻辑卡死 runtime
- 禁止绕过 protocol 自造平行事件总线作为正式通道

## 2. 核心概念

### 2.1 HookType（全枚举）

```pascal
type HookType = enum {
  PreToolUse      // 工具执行前
  PostToolUse     // 工具执行后
  SessionStart    // 会话创建
  SessionEnd      // 会话结束
  BudgetExhausted // 预算耗尽
  WorkspaceEvent  // 工作区事件
}
```

| HookType | 典型触发方 | 时机 |
|----------|------------|------|
| `PreToolUse` | runtime / tools | 工具真正执行前 |
| `PostToolUse` | runtime / tools | 工具完成后 |
| `SessionStart` | session / runtime | 会话建立 |
| `SessionEnd` | session / runtime | 会话销毁前/时 |
| `BudgetExhausted` | session / runtime | 预算触顶 |
| `WorkspaceEvent` | workspace → Event 总线 | 工作区状态变化 |

枚举以 [CONTRACT.md](CONTRACT.md) 为准；新增类型必须先改 CONTRACT。

#### 事件全集演进路线（2026-08-14 对照登记）

code888 现有 **6 事件**为最小时（能力面缺口，非内核缺口）。对照三家事件面：codex **11** 事件 + schema、grok-build **15** 事件、opencode **20** hook。候选新增事件与触发方（**登记候选，落地前必须先改 CONTRACT**）：

| 候选事件 | 触发方 | 用途 |
|----------|--------|------|
| `UserPromptSubmit` | runtime（admit 时） | 用户输入入队（接 M8 输入队列） |
| `PreCompact` / `PostCompact` | session（压缩前后） | 上下文压缩观测 |
| `SubagentStart` / `SubagentStop` | runtime（子代理控制面） | 子代理生命周期 |
| `PermissionRequest` | permission（Decide 后） | 权限裁决观测（接 M10 S5 信任分层） |
| `Stop`（门档） | runtime | 停门语义（接 CONTRACT §3.1） |

### 2.2 HookContext

```pascal
type HookContext = record
  event   : string      // 事件标识（由触发者定义）
  data    : JSONValue   // 负载
  session : Session     // 当前会话（只读生命周期）
end;
```

- `event`：如 `"pre_read_file"`、`"StatusChanged"`；钩子防御性解析
- `data`：结构随事件变化；不得假设固定 schema 而不校验
- `session`：可读取状态；**不可**由 hooks 结束/重建会话

### 2.3 注册与注销

```pascal
function RegisterHook(hookType: HookType; callback: HookContext -> void): HookId
function DeregisterHook(id: HookId): void
```

- `RegisterHook` 返回唯一 `HookId`
- 同一 `HookType` 可多钩子，**按注册顺序**执行
- 必须显式 `DeregisterHook`（尤其在 `SessionEnd`）
- 回调异常必须隔离，不影响其他钩子与主流程

### 2.4 与 protocol Event

CONTRACT 要求：钩子实现必须通过 protocol 传递 `Event`。

```
触发方 → 构造 protocol.Event（含时间戳/来源）
      → hooks 调度对应 HookType 回调
      → 回调消费 HookContext（由 Event / 上下文映射）
```

hooks **不是**第二套全局事件总线；它是在 Event 语义上的**扩展点注册表 + 调度器**。

### 2.5 非阻塞模型

```
Runtime 触发点
  → TriggerHooks(type, ctx)   // 概念：由 runtime/tools 调用
  → 异步/旁路调度回调
  → 立即返回主流程
```

长耗时工作应在回调内自行异步化；hooks 层不提供「阻塞直到插件完成」的正式语义。

> **外部执行器（预留）**：慢回调外置为可选投递目标（observe 投递即返 / 门有界等待 fail-closed / FIFO 顺序 / Shutdown 生命周期），见 [`CONTRACT.md`](./CONTRACT.md) §3.2。已实现（2026-08-15），见 `EXECUTOR.md` 与 `CONTRACT.md` §3.2；调用前须过 module-registry 审查。

## 3. 公开入口

与 [CONTRACT.md](CONTRACT.md) 对齐；不发明正式 API。

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 类型 | `HookType` | 六种生命周期扩展点 | CONTRACT §2 |
| 类型 | `HookContext` | 回调统一参数 | CONTRACT §2 |
| 类型 | `HookId` | 注册句柄（返回值） | CONTRACT §3 |
| 函数 | `RegisterHook` | 注册回调 | CONTRACT §3 |
| 函数 | `DeregisterHook` | 按 id 注销 | CONTRACT §3 |

> 说明：runtime 侧「触发」是邻模块交界行为；公开契约入口以 Register/Deregister 与类型为准。

### 3.1 公开类型速查

```pascal
type HookType = enum {
  PreToolUse,
  PostToolUse,
  SessionStart,
  SessionEnd,
  BudgetExhausted,
  WorkspaceEvent
}

type HookContext = record
  event   : string
  data    : JSONValue
  session : Session
end;

// HookId：RegisterHook 返回的不透明标识（实现可为 string 等）

function RegisterHook(hookType: HookType; callback: HookContext -> void): HookId
function DeregisterHook(id: HookId): void
```

完整不变量见 **[CONTRACT.md](CONTRACT.md)**。架构与时序见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 工具执行审计（PreToolUse）

```pascal
var auditId: HookId;

procedure AuditToolUse(ctx: HookContext);
begin
  // 只读：记录 event 与 data，不执行工具
  Log(Format('pre-tool event=%s', [ctx.event]));
  Log(Format('payload=%s', [ctx.data.AsJSON]));
end;

auditId := RegisterHook(PreToolUse, @AuditToolUse);
// … 会话结束
DeregisterHook(auditId);
```

### 4.2 结果审计（PostToolUse）

```pascal
procedure AuditToolResult(ctx: HookContext);
begin
  Metrics.Inc('tool_use_total');
  // 可读取结果负载；不可在此重新 Exec 工具主路径
end;

RegisterHook(PostToolUse, @AuditToolResult);
```

### 4.3 预算耗尽告警

```pascal
procedure OnBudgetExhausted(ctx: HookContext);
begin
  NotifyUser('预算已耗尽，部分能力将降级');
  Metrics.Inc('budget_exhausted_count');
end;

RegisterHook(BudgetExhausted, @OnBudgetExhausted);
```

### 4.4 工作区事件

```pascal
procedure OnWorkspaceChanged(ctx: HookContext);
begin
  if ctx.event = 'StatusChanged' then
    InvalidateCache('git_status');
end;

RegisterHook(WorkspaceEvent, @OnWorkspaceChanged);
```

### 4.5 Session 生命周期成对注册

```pascal
procedure OnSessionStart(ctx: HookContext);
begin
  // 注册本会话相关钩子、打开审计流等
end;

procedure OnSessionEnd(ctx: HookContext);
begin
  // 注销本会话全部 HookId，关闭资源
end;

RegisterHook(SessionStart, @OnSessionStart);
RegisterHook(SessionEnd, @OnSessionEnd);
```

## 5. 依赖与边界

```
Surfaces (cli / tui / headless / server)
    ↓
Runtime  ←── 在状态转换点触发钩子
    ↓
Session · [Hooks] · Tools · Workspace · Provider · Config
    ↓
Protocol (Event / Message / ToolCall …)  ← 事件必须走 protocol
    ↓
nextpas.core.* (async / 调度等可反哺能力)
```

| 邻模块 | 交互方式 | 说明 |
|--------|----------|------|
| `runtime` | 触发 Pre/Post/Session/Budget 等 | hooks 被动响应，不主动推 runtime 状态 |
| `tools` | PreToolUse / PostToolUse | 可观察 ToolCall/Result 语义，不执行工具 |
| `session` | `HookContext.session` | 只读；预算耗尽等与 session 协同 |
| `workspace` | `WorkspaceEvent` | 响应工作区 Event，不直接 git |
| `protocol` | `Event` 传递 | CONTRACT：必须通过 protocol Event |
| `config` | 可读 hooks 开关等 | 配置不实现钩子调度 |
| `nextpas.core` | 异步调度等 | 通用能力可反哺 |

**module-registry**：hooks 允许依赖 **`protocol`**（可选 `core.async` / `core.event`）；**不** depends runtime 实现；truth level = **focused-runtime**。

**禁止**：

- hooks → 直接 workspace git / chdir
- hooks → 直接 provider HTTP
- hooks 反向成为 runtime 的同步子程序（阻塞）

### 5.1 开发补丁规则

1. 改前读 [CONTRACT.md](CONTRACT.md)
2. 新增 `HookType` 必须改 CONTRACT + ARCHITECTURE + 本 README 枚举表
3. 补丁只加本模块字段/方法，不跨模块塞逻辑
4. 回调必须可失败隔离；主流程不因单钩子崩溃
5. 通用调度若适合 core，反哺 `nextpas.core`

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、Register/Deregister、不变量 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 五平面位置、时序、状态说明、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误与不变量门测 |
| [../design-conventions.md](../design-conventions.md) | 五平面、**D1–D28**、文档契约 |
| [../module-registry.md](../module-registry.md) | owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |
| [../protocol/README.md](../protocol/README.md) | Event / Message / ToolCall 契约 |
| [../runtime/](../runtime/) | 状态机触发点（实现阶段） |
| [../tools/](../tools/) | Pre/PostToolUse 交界 |

### 6.1 开发指南摘要

- **Unit 命名**：`code888.hooks.*`
- **最小门测**：枚举完整、注册/注销、顺序、非阻塞、异常隔离、Event 通道
- **SessionEnd**：显式注销，避免泄漏
- **PreToolUse**：必须在执行前可观测（CONTRACT 不变量 #1）

---

本文件作为 hooks 层导航。公开 API 以 [CONTRACT.md](CONTRACT.md) 为准。
