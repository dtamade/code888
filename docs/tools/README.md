# tools/README.md

> **状态**：M7 DONE（tools S1-S12） · 门测 `make test-tools` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/tools — 语义能力层（Phase 0）

## 1. 模块职责

tools 层是 agent 与外部世界交互的**语义能力网关**。它不直接执行文件 IO、chdir 或 git 操作，而是将所有操作封装为带有权限声明的语义工具。

核心原则：**能力优先，Exec 为 fallback**。

具体职责：

- 将底层操作（读文件、查 git 状态、创建工作树）封装为声明式工具
- 每个工具必须注册 `ToolSpec` 并绑定 `PermissionClass`，供权限层裁决
- 工具通过 `WorkspaceCommand` 传递语义，绝不越过模块边界直接操作
- 提供统一的 `ToolContext`（逻辑根 + 权限类），隔离物理路径细节

## 2. 核心概念

### 2.1 Tool

工具是 tools 层的基本单元。每个 Tool 包含：

- **name** — 工具标识（如 `ReadFile`、`GitStatus`）
- **spec** — `ToolSpec` 声明，包含输入 schema 和权限类
- **Invoke** — 实际执行函数，接收 `ToolContext` 和 JSON 输入，返回 `ToolResult`

### 2.2 ToolSpec

工具的元数据声明，由 protocol 层定义：

```pascal
type ToolSpec = record
  name       : string
  input      : JSONSchema
  class      : PermissionClass   // Pure | Read | Write | Exec | Net | Meta
  sideeffect : SideEffect
end;
```

`ToolSpec` 是工具的"身份证"——Runtime 裁决权限时只看 `PermissionClass`，不看工具名。

### 2.3 PermissionClass

工具的权限分类，由 `workspace/permission` 裁决：

| 类 | 含义 | 典型工具 |
|----|------|----------|
| `Pure` | 无副作用，可自由调用 | 计算、格式化 |
| `Read` | 只读访问 | ReadFile、GitStatus |
| `Write` | 写入操作，默认更严 | WriteFile、WorktreeApply |
| `Exec` | 执行命令，必须白名单 | ShellCommand |
| `Net` | 网络访问，默认更严 | HTTP 请求 |
| `Meta` | 元操作 | 配置修改 |

### 2.4 ToolContext

工具执行时的上下文，隔离了物理路径：

```pascal
type ToolContext = record
  logical_root : Path           // workspace 的逻辑根，非物理路径
  permission   : PermissionClass
end;
```

### 2.5 ToolResult

工具执行的结果，统一返回格式。

`WriteFile` / `ApplyPatch` 的执行结果可附 `FileChanges`：在授权与路径校验后保存当次前后原文，成功写入后发布；补丁部分成功后失败也保留已完成项。dry-run 和零应用失败不发布。只对完整 UTF-8 文本提供已知侧；二进制、不可读、侧/总量超帽显式降级。模型正文与配置/CLI 保持兼容。接口、预算和当前多目标锁边界见 [CONTRACT §15](CONTRACT.md#15-已应用文件变更事实i01a-d2)。

### 2.6 WorkspaceCommand 包装

部分工具本身是对 `WorkspaceCommand` 的语义封装（如 WorktreeCreate、WorktreeApply），tools 层负责将用户意图翻译为结构化命令，再由 workspace 执行。

## 3. 公开入口

tools 是**语义能力注册与执行层**：对外暴露 `Tool` 记录（含 `ToolSpec` + `Invoke`），由 runtime 查找并调用。公开表面以 [CONTRACT.md](CONTRACT.md) 为准。

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 工具单元 | `Tool` | name + spec + Invoke | [CONTRACT.md](CONTRACT.md) §2 |
| 声明 | `ToolSpec` | 输入 schema、PermissionClass、sideeffect | [CONTRACT.md](CONTRACT.md) §2 |
| 上下文 | `ToolContext` | logical_root + permission | [CONTRACT.md](CONTRACT.md) §2 |
| 结果 | `ToolResult` | 成功 output / 失败 error（含阶段） | protocol + CONTRACT |
| 权限类 | `PermissionClass` | Pure…Meta；裁决只看 class | [CONTRACT.md](CONTRACT.md) §3 |
| 注册/查找 | `RegisterTool` / `FindTool` | 工具表（实现阶段 facade） | [ARCHITECTURE.md](ARCHITECTURE.md) §2 |
| 输入校验 | `ValidateToolInput` | S11：调用侧 schema 校验（非法不入 Invoke） | [CONTRACT.md](CONTRACT.md) §10.1 |
| per-tool 参数 | `ToolContext.ExecTimeoutMs` | S12：Exec 超时（ms；0=core 默认） | [CONTRACT.md](CONTRACT.md) §10.2 |

### 3.1 公开类型速查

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
  class      : PermissionClass
  sideeffect : SideEffect
end;

type PermissionClass = enum { Pure, Read, Write, Exec, Net, Meta }
```

完整类型定义、不变量与错误契约见 **[CONTRACT.md](CONTRACT.md)**。架构与邻层交界见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 声明一个工具

```pascal
tool := Tool{
  name: "ReadFile",
  spec: ToolSpec{
    name:       "ReadFile",
    input:      JSONSchema({path: {type: "string", required: true}}),
    class:      Read,
    sideeffect: None
  },
  Invoke: function(ctx: ToolContext; input: JSONValue): ToolResult begin
    // 通过 ctx.logical_root 解析真实路径
    // 委托 nextpas.core.fs 读取
    // 返回 ToolResult
  end
};
```

### 4.2 Runtime 调用工具的典型流程

```
1. Runtime 收到 LLM 的 tool_use 请求
2. 查找已注册的 Tool by name
3. 用 ToolSpec.class 请求 permission 裁决
4. 裁决通过 → 调用 tool.Invoke(ctx, input)
5. 返回 ToolResult 给 Runtime → 封装为 tool_result Part
```

### 4.3 权限被拒绝时

```
Runtime → permission裁决(ReadFile, Read) → PermissionDenied
→ Runtime 将 PermissionDenied 包装为 tool_result 返回 LLM
→ LLM 决定下一步（重试 / 换工具 / 告知用户）
```

### 4.4 新增工具步骤

1. 读 CONTRACT.md
2. 确定 PermissionClass
3. 定义 ToolSpec
4. 实现 Invoke
5. 注册到工具表

## 5. 依赖与边界

```
Surfaces (cli / tui)
    ↓ 调用
Runtime (状态机)
    ↓ 查找 Tool + 裁决 + 调用
Tools  ←→  workspace/permission (裁决)
    ↓ 语义委托
Workspace (WorkspaceCommand)
    ↓ 执行
nextpas.core.* (fs, git, process)
```

| 邻模块 | 关系 | 约束 |
|--------|------|------|
| **protocol** | 使用 `ToolSpec`、`ToolResult`、`PermissionClass` 类型 | 只依赖类型定义，不依赖 protocol 逻辑 |
| **runtime** | Runtime 查找工具、裁决权限、调用 `Invoke` | tools 不知道 Runtime 的存在；Runtime 只通过 `ToolSpec.class` 裁决 |
| **workspace** | 工具通过 `WorkspaceCommand` 委托操作 | 工具绝不直接 chdir、直接 git、直接操作物理路径 |
| **workspace/permission** | 工具声明 `PermissionClass`，由 permission 裁决 | 裁决不看工具名，只看 class |
| **hooks** | hooks 可在 PreToolUse / PostToolUse 阶段介入 | tools 本身不感知 hooks，由 Runtime 编排 |
| **nextpas.core** | 工具实现可委托 `nextpas.core.fs`、`nextpas.core.git` 等 | 通用能力若在 core 更合适，必须反哺 |

### 补丁目标提取（I01a-d4）

`code888.tools.patch.PatchTargetPaths` 纯解析全部实际目标（delete取旧路径），精确去重并保留首次顺序。`False` 时目标集为空，错误由解析器/执行目标规则给出。调用示例：

```pascal
if not PatchTargetPaths(PatchText, Paths, Err) then
  Exit;
```

变更集构建与实际执行共用目标选择规则；纯面不读文件或取锁。根路径身份和多目标锁由runtime lane接线，当前锁范围见 [CONTRACT §6.1](CONTRACT.md#61-文件-lane-路径锁e3r23全目标接线)。接口与预算单源见 [CONTRACT §16](CONTRACT.md#16-补丁实际目标集i01a-d4-tools-切片)。

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、不变量、错误契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 模块位置、数据流、邻层交界、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误 / 不变量 / 依赖门测试与覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面、**D1–D28**（含 D25 工具目录）、文档契约 |
| [../module-registry.md](../module-registry.md) | 模块 owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | ToolSpec / ToolResult / PermissionClass 类型源 |
| [../workspace/permission/README.md](../workspace/permission/README.md) | PermissionClass 裁决 |
| [../runtime/README.md](../runtime/README.md) | 工具查找与 Invoke 调用方 |

---

本文件作为 tools 层导航。后续所有模块契约都必须与此对齐。
