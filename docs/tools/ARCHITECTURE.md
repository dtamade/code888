# tools ARCHITECTURE.md

> code888/tools — 工具能力架构总览（Phase 0）

## 1. 模块位置

```
用户 (终端 / VSCode 插件 / 脚本 / TUI / headless)
    ↓ 
Surfaces (cli / tui / server)
    ↓ 
Runtime (agent 状态机)
    ↓ 
Session · Hooks · Tools · Workspace · Provider · Config
    ↓ 
Protocol (ToolSpec / ToolResult / PermissionClass / WorkspaceCommand)
    ↓ 
nextpas.core.* (fs, git, process, workspace)
```

tools 位于五平面中的第3层（Session / Hooks / Tools / Workspace / Provider / Config），是 code888 的**语义能力层**。它将底层物理操作封装为声明式工具，供 runtime 查找和调用。

**核心原则**：只暴露语义能力，不直接操作文件系统或 git。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 语义封装 | GitStatus / WorktreeCreate / WorktreeApply 等能力封装为 ToolSpec + Invoke |
| 权限声明 | 每个工具必须声明 PermissionClass，由 workspace/permission 裁决 |
| 语义优先 | Exec 为 fallback，不直接暴露 shell 执行 |
| 隔离 | 通过 ToolContext.logical_root 隔离物理路径细节 |
| 注册表 | Runtime 按 name 查找 Tool |

**禁止**：tools 直接 chdir、直接 git、直接读写文件系统、直接管理 worktree 生命周期。

## 3. 核心类型

```pascal
type Tool = record
  name   : string
  spec   : ToolSpec
  Invoke : function(ctx: ToolContext; input: JSONValue): ToolResult
end;

type ToolContext = record
  logical_root : Path
  permission   : PermissionClass
end;

type ToolSpec = record
  name       : string
  input      : JSONSchema
  class      : PermissionClass // Pure, Read, Write, Exec, Net, Meta
  sideeffect : SideEffect
end;

type PermissionClass = enum { Pure, Read, Write, Exec, Net, Meta }
```

`ToolSpec` 是工具的元数据，由 protocol 层定义；`ToolContext` 隔离物理路径；`PermissionClass` 由 workspace/permission 裁决。

## 4. 数据流

```mermaid
flowchart TD
    A[Runtime] --> B[ToolSpec 查找]
    B --> C[Permission 裁决]
    C --> D[Invoke(ctx, input)]
    D --> E[ToolResult]
    E --> F[返回 LLM tool_result Part]
```

### 4.1 调用时序

```mermaid
sequenceDiagram
    participant Runtime
    participant Tools
    participant Workspace
    participant Permission
    participant Core

    Runtime->>Tools: ToolSpec 查找
    Tools-->>Runtime: Tool
    Runtime->>Permission: 裁决 PermissionClass
    Permission-->>Runtime: Authorized?
    alt Authorized
        Runtime->>Tools: Invoke(ctx, input)
        Tools->>Core: 委托 fs/git
        Core-->>Tools: ToolResult
    else Denied
        Tools-->>Runtime: PermissionDenied
    end
```

### 4.2 工具调用流程

```mermaid
flowchart LR
    A[LLM tool_use] --> B[Runtime 查找 Tool]
    B --> C[Permission 裁决]
    C --> D{裁决通过?}
    D -->|是| E[Invoke]
    D -->|否| F[返回 PermissionDenied]
    E --> G[ToolResult]
    G --> H[tool_result Part]
```

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `runtime` | → 调用 | `ToolSpec` 查找 + Invoke | runtime 查找工具、裁决权限、调用 Invoke |
| `runtime` | ← 返回 | `ToolResult` | runtime 将结果回填为 tool_result Part |
| `workspace` | 无直接依赖 | — | tools 绝不直接操作 worktree，委托 WorkspaceCommand |
| `workspace/permission` | ← 使用 | `PermissionClass` | tools 声明 class，由 permission 裁决 |
| `protocol` | 使用 | `ToolSpec` / `ToolResult` | 只依赖类型定义 |
| `hooks` | 无直接依赖 | — | hooks 在 PreToolUse / PostToolUse 触发 |
| `config` | 无直接依赖 | — | 工具不读取 config |
| `nextpas.core` | 使用 | fs/git/process | 工具委托通用能力 |

### 5.1 依赖方向约束

```
Surfaces → Runtime → Tools → WorkspaceCommand → nextpas.core
```

- tools **只依赖** protocol（类型）和 workspace（语义）/ nextpas.core（实现）
- tools **被** runtime 调用
- tools **禁止**反向依赖 runtime / session / cli / tui
- tools **禁止**直接 chdir 或管理 worktree 生命周期

## 6. 状态机（tools 无状态）

tools 本身**没有状态机**——它是无状态的工具注册器和执行器。每次调用 `Invoke` 都是独立的一次性操作：

```mermaid
stateDiagram-v2
    [*] --> Ready : ToolSpec 注册
    Ready --> Executing : Invoke
    Executing --> Done : 执行完成
    Done --> [*] : 返回结果
```

- **Ready**：工具已注册
- **Executing**：调用 Invoke
- **Done**：返回结果

tools 不缓存状态，不持有资源。

## 7. 不变量

### 7.1 工具契约

1. **唯一入口**：`ToolSpec` 是 tools 与 runtime 之间的唯一契约
2. **唯一契约**：`PermissionClass` 决定执行策略
3. **只声明不执行**：tools 只提供 ToolSpec 和 Invoke，不直接执行

### 7.2 权限与裁决

4. **权限优先**：Exec 为 fallback，必须白名单
5. **裁决不看工具名**：只看 PermissionClass（D6）
6. **语义优先**：GitStatus / Worktree* 等语义能力，Exec 为 fallback

### 7.3 隔离与边界

7. **逻辑根隔离**：ToolContext.logical_root 隔离物理路径
8. **无副作用直接操作**：tools 不直接 chdir、git、fs 写
9. **改动前读契约**：任何改动前必须先读 `CONTRACT.md`
10. **反哺机制**：如果工具实现中发现通用能力缺失（如新的 git 查询），应评估是否该能力适合放在 `nextpas.core`

### 7.4 通用

11. **工具注册**：每个工具必须在 runtime 工具表中注册
12. **类型一致**：`ToolSpec`、`ToolContext`、`PermissionClass` 与 protocol 保持一致
13. **测试覆盖**：任何工具必须有对应的 focused gate 测试

## 8. 相关文档

| 文档 | 用途 |
|------|------|
| [README.md](README.md) | 导航：职责、概念、入口、用法、边界 |
| [CONTRACT.md](CONTRACT.md) | `Tool` / `ToolContext`、不变量、开发契约 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测矩阵与 CONTRACT/ARCHITECTURE 覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 能力优先、PermissionClass、D6 并行 |
| [../module-registry.md](../module-registry.md) | 允许依赖 protocol + workspace |
| [../protocol/ARCHITECTURE.md](../protocol/ARCHITECTURE.md) | ToolSpec / ToolResult 类型源 |
| [../workspace/permission/ARCHITECTURE.md](../workspace/permission/ARCHITECTURE.md) | class 裁决 |
| [../runtime/ARCHITECTURE.md](../runtime/ARCHITECTURE.md) | 查找与 Invoke 调用方 |

---

本文件作为 tools 层架构文档。后续所有模块契约都必须与此对齐。
