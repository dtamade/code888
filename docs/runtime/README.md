# runtime/README.md

> **状态**：M8 DONE（S11–S16 全绿，见 ROADMAP §1.3 M8；门测 `make test-runtime`）· 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3 §8
> code888/runtime — Agent 状态机导航（Phase 0）

## 1. 模块职责

状态机是整个 agent 的"心脏"，负责推进状态、调 Provider/Tools/Permission、发 WorkspaceCommand。

具体职责：

- 接收 Surface（cli / tui / server）发来的用户意图，驱动一轮 turn 的完整生命周期
- 按状态图顺序推进：Idle → Preparing → Inferring → ToolPending → Authorizing → Executing → Observing
- 在 Inferring 阶段调 Provider 获取模型回复（含 tool_use Part）
- 在 ToolPending 阶段解析工具调用意图，交由 Permission 裁决
- 在 Executing 阶段委托 Tools 层执行语义能力
- 通过 WorkspaceCommand 与 Workspace 层交互，**绝不直接 chdir 或操作 git**
- 在 Observing 阶段收集结果，决定是否继续下一轮推理或进入 Completing
- 提供 GetState() 只读快照供 TUI / UI 消费

**不做**：文件 IO、chdir、git 操作、权限存储、会话持久化。这些由各自下层模块负责。

## 2. 核心概念

### 2.1 状态机（AgentState）

状态机采用显式有限状态机（FSM）设计，所有状态转移都有明确的前置条件和后置条件。

| 状态 | 含义 | 可转入 |
|------|------|--------|
| Idle | 空闲，等待新 turn | Preparing |
| Preparing | 组装 context、加载 session | Inferring |
| Inferring | 调 Provider 做流式推理 | ToolPending, Completing |
| ToolPending | 解析 tool_use Part，待裁决 | Authorizing |
| Authorizing | 交 Permission 判定权限 | Executing, ToolPending |
| Executing | 委托 Tools 执行语义能力 | Observing |
| Observing | 收集执行结果，决定下一步 | Inferring（循环）, Completing |
| Completing | 汇总 turn 结果，通知 Surface | Idle |
| Cancelled | 用户取消，释放 in-flight 资源 | Idle |
| Failed | 不可恢复错误 | Idle |
| PausedWorkspace | 因 Workspace 突变（如 worktree 切换）暂停 | Idle, Inferring |

### 2.2 状态推进规则（不变量）

1. 正向路径只能顺序推进：`Inferring → ToolPending → Authorizing → Executing`，**不可跳跃**
2. Observing 可回环到 Inferring（多轮工具调用）
3. 任何状态都可以转入 Cancelled 或 Failed
4. PausedWorkspace 是可恢复状态，恢复后回到 Idle 或 Inferring

### 2.3 WorkspaceCommand

Runtime 与 Workspace 交互的唯一通道。Runtime 只发命令，不直接操作文件系统。

```text
Attach | Trust | CreateWorktree | BindWorktree(none|id)
Apply(commits|patch) | SyncDirty | RemoveWorktree
RefreshStatus | CancelOp
```

### 2.4 Turn 生命周期

一轮 turn 是一次完整的用户意图处理周期：

1. 用户输入到达 → Idle → Preparing（组装 messages、tool specs）
2. Preparing → Inferring（调 Provider 流式推理）
3. 如果返回 tool_use → ToolPending → Authorizing → Executing → Observing
4. Observing 决定是否继续：有更多工具调用则回环到 Inferring，否则 → Completing
5. Completing 汇总结果 → Idle

### 2.5 Cancel 语义

- Cancel 只标记状态为 Cancelled，释放 in-flight 资源
- Cancel Agent **不等于**丢弃 worktree
- Cancel Workspace **不等于**丢弃 Agent 状态

## 3. 公开入口

| 入口 | 签名 | 说明 | 文档 |
|------|------|------|------|
| `RunTurn` | `function RunTurn(): void` | 推进一轮 turn：状态机 + Provider/Tools/Permission + WorkspaceCommand；不做 IO/chdir/git | [CONTRACT.md](CONTRACT.md) §3 |
| `Cancel` | `function Cancel(): void` | 标记 Cancelled，释放 in-flight；不自动 Apply/Remove worktree | [CONTRACT.md](CONTRACT.md) §3 |
| `GetState` | `function GetState(): SessionSnapshot` | 只读快照，供 TUI/UI | [CONTRACT.md](CONTRACT.md) §3 |
| `AgentState` | 枚举（Idle…PausedWorkspace） | 显式 FSM 状态全集 | [CONTRACT.md](CONTRACT.md) §2 |

执行后的工具错误归一化保留工具返回的 `FileChanges`：串行与并行 worker 共用私有归一化函数，正文截断、事件与会话恢复沿同一 owned 快照。部分成功的补丁保持错误状态及已应用事实；权限拒绝、dry-run 没有 applied facts。runtime 无磁盘重读，模型正文/API/config 保持原约定；见 CONTRACT §6。

完整不变量与错误契约见 **[CONTRACT.md](CONTRACT.md)**。状态图见 **[ARCHITECTURE.md](ARCHITECTURE.md)** §6。门测与覆盖对照见 **[tests/focused-gate.md](tests/focused-gate.md)**。

## 4. 典型用法

### 4.1 从 CLI 启动一轮对话

```pascal
// cli 层发起
var rt := TAgentRuntime.Create(session, provider, tools, workspace, permission);
rt.RunTurn();

// 轮询状态（TUI 渲染循环）
while rt.GetState().State <> Idle do
begin
  TUI.Render(rt.GetState());
  Sleep(50);
end;

// 最终结果
var snapshot := rt.GetState();
WriteLn(snapshot.Reply);
```

### 4.2 处理取消

```pascal
// 用户按 Ctrl+C
rt.Cancel();
// worktree 仍在，session 仍在，下次 RunTurn 可继续
```

### 4.3 响应 Workspace 突变

```pascal
// worktree 切换事件
workspace.OnEvent := procedure(evt: WorkspaceEvent)
begin
  if evt = WorktreeOpFailed then
    // runtime 自动进入 PausedWorkspace
    // 恢复后调用 rt.RunTurn() 继续
end;
```

## 5. 依赖与边界

```
Surfaces (cli / tui / server)
    ↓ 发 RunTurn / Cancel 命令
Runtime  ← 本模块
    ↓ 发 WorkspaceCommand
    ↓ 调 Provider / Tools / Permission
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec)
```

| 方向 | 目标模块 | 交互方式 |
|------|----------|----------|
| ↑ 上行 | cli / tui / server | 接收命令，返回 SessionSnapshot |
| → 平行 | session | 读取/维护消息轨、Budget |
| → 平行 | hooks | 触发生命周期钩子 |
| ↓ 下行 | provider | 调 ChatCompletion，接收流式 Part |
| ↓ 下行 | tools | 委托语义能力执行 |
| ↓ 下行 | workspace | 发 WorkspaceCommand，不直接操作 |
| ↓ 下行 | permission | 查询 PermissionClass 裁决 |
| ↓ 下行 | protocol | 使用 Message / Part / Event 类型 |

**关键约束**：Runtime 依赖以 `module-registry.md` runtime 行为准（朝内经接口/门面）。**禁止** chdir、直接 git、文件 IO、权限存储、会话持久化。

## 6. 开发指南

### 6.1 改动前必读

- 本文件（README）：了解职责边界
- `CONTRACT.md`：了解公开 API、不变量、错误契约
- `ARCHITECTURE.md`：了解状态图和邻层交界
- `design-conventions.md`：了解全局设计信条

### 6.2 加新状态

1. 在 `AgentState` enum 中添加（CONTRACT.md 同步更新）
2. 更新 ARCHITECTURE.md 状态图
3. 确保新状态有明确的转入/转出路径，不破坏不可跳跃不变量
4. 更新本文件的状态表

### 6.3 加新 WorkspaceCommand

1. 在 design-conventions / workspace 契约中登记命令变体
2. 确保 Runtime 只发命令，不直接执行
3. Workspace 层负责实现（跨模块不塞逻辑）

### 6.4 通用开发约定

- 任何改动前必须先读 `CONTRACT.md`
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 `nextpas.core` 更合适，必须反哺
- 状态机逻辑集中在 runtime 模块，不散落到 tools / workspace
- 所有错误必须包含阶段信息（见 CONTRACT.md 错误契约）

### 6.5 测试

- focused gate 在 `docs/runtime/tests/`
- 状态机路径必须覆盖：正常 turn、多轮工具调用、取消、PausedWorkspace 恢复、Failed 路径
- 每个状态转移至少一个测试用例
- 覆盖对照见 [tests/focused-gate.md](tests/focused-gate.md) 末节

## 7. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开状态、核心函数、不变量、错误契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 模块位置、状态图、数据流、邻层交界、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误 / 不变量 / 依赖门测试与覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面、D1 / D15 / D16、文档契约 |
| [../module-registry.md](../module-registry.md) | 模块 owner、允许依赖（protocol + workspace）、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | Message / ToolCall / ToolResult / WorkspaceCommand |
| [../workspace/README.md](../workspace/README.md) | WorkspaceCommand 消费方 |

---

本文件作为 runtime 层导航。后续所有模块契约都必须与此对齐。


### 文件lane全目标所有权（I01a-d4）

串行与并行worker在权限通过后取得Invoke快照，用其LogicalRoot对完整目标集取锁。文件lane调用者明确传末尾根参数；低层例子：

```pascal
FileLaneAcquire(Lane, Call, Spec, Input, Gate, Locks, Cancel,
  Hook, HookCtx, Part, Channel, Refusal, ExecCtx.LogicalRoot);
```

成功后以同一ExecCtx执行工具，在finally调用FileLaneRelease；lane保持单owner，不复制持有中的集合。实现与词法身份边界见 [CONTRACT §3.16](CONTRACT.md#316-i01a-d4-全目标文件laner23)。门和表的生命周期由调用方持有，无配置/会话格式迁移。
