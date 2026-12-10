# tools ARCHITECTURE.md

> code888/tools — 工具能力架构总览（S10 深化后）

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

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 语义封装 | GitStatus / ReadFile / WriteFile 等能力封装为 ToolSpec + Invoke |
| 权限声明 | 每个工具必须声明 PermissionClass，由 workspace/permission 裁决 |
| 能力声明 | 每个工具声明 Capabilities（Parallel/Idempotent/NeedsConfirm/Timeout/Streamable/IsReadOnly），runtime 据此调度 |
| 暴露控制 | 每个工具声明 Exposure（Direct/Deferred/Hidden），控制 LLM 可见性 |
| 流式输出 | 工具通过 TToolStreamCallback 发出中间块（Text/File/Progress），runtime 消费（S9） |
| 语义优先 | Exec 为 fallback，不直接暴露 shell 执行 |
| 隔离 | 通过 ToolContext.logical_root 隔离物理路径细节 |
| 注册表 | Runtime 按 name 查找 Tool |

**禁止**：tools 直接 chdir、直接 git、直接读写文件系统、直接管理 worktree 生命周期。

## 3. 核心类型

```pascal
type TToolEntry = record
  Name: string
  Spec: TToolSpec
  Invoke: TToolInvoke   // function(ctx: TToolContext; input: TJsonValue): TToolResult
end;

type TToolContext = record
  LogicalRoot: string
  GitRepo: IGitRepository
  OnProgress: TToolProgressCallback  // S7
  OnStream: TToolStreamCallback      // S9
end;

type TToolSpec = record
  Name: string
  Description: string
  Input: TOwnedJson          // JSON Schema
  Class_: TPermissionClass   // Pure, Read, Write, Exec, Net, Meta
  SideEffect: TSideEffect
  Exposure: TToolExposure    // S6: Direct, Deferred, Hidden
  Capabilities: TToolCapabilities  // S8
end;

type TToolCapabilities = record
  Parallel: Boolean      // 可并行执行
  Idempotent: Boolean    // 幂等，安全重试
  NeedsConfirm: Boolean  // 执行前需用户确认
  Timeout: Integer       // 超时毫秒；0=默认
  Streamable: Boolean    // 支持进度流式
  IsReadOnly: Boolean    // 只读，不改变外部状态
end;

type TToolExposure = enum { teDirect, teDeferred, teHidden }

type TToolStreamKind = enum { tskText, tskFile, tskProgress, tskTerminal }
type TToolStreamItem = record
  Kind: TToolStreamKind
  Text: string
  FileData: string        // base64
  FileMime: string
  FileName: string
  ProgressMsg: string
  ProgressPct: Integer    // 0..100；-1=unknown
  TerminalOk: Boolean
  TerminalError: string
end;
type TToolStreamCallback = procedure(const AItem: TToolStreamItem);
```

`TToolSpec` 是工具的元数据，由 protocol 层定义；`TToolContext` 隔离物理路径；`TPermissionClass` 由 workspace/permission 裁决。

## 4. 数据流

### 4.1 调用时序（S8 深化后）

```mermaid
sequenceDiagram
    participant Runtime
    participant Tools
    participant Permission
    participant Core

    Runtime->>Tools: FindToolSpec(name)
    Tools-->>Runtime: TToolSpec (含 Capabilities)
    Runtime->>Runtime: 检查 Capabilities.Parallel 决定并行调度
    Runtime->>Permission: 裁决 PermissionClass
    Permission-->>Runtime: Authorized?
    alt Authorized
        Runtime->>Tools: Invoke(ctx, input)
        Tools->>Core: 委托 fs/git
        Core-->>Tools: ToolResult
        Runtime->>Tools: TruncateToolResult (S4)
    else Denied
        Tools-->>Runtime: PermissionDenied (含阶段前缀)
    end
    Runtime->>Runtime: 检查 Exposure 过滤 teHidden 工具 (S6)
    Runtime->>Runtime: EmitToolProgress (S7)
    opt 流式工具
        Tools->>Runtime: EmitStreamChunk (S9)
    end
```

### 4.2 并行调度决策

```
对每个 tool_use 批次：
  1. 查找每个工具的 Spec.Capabilities.Parallel
  2. 全部为 True → 并行执行（ThreadPool + SubmitDirect）
  3. 任意为 False → 串行执行
```

替代了旧的 `PermissionClassAllowsParallel` + 硬编码 git 黑名单（S8）。

### 4.2.1 并发调度（D37 冻结 + E1/E2/E3 执行接线）

> 详见 [`../plans/concurrency-scheduling-draft.md`](../plans/concurrency-scheduling-draft.md)
> 与 [`../runtime/CONTRACT.md`](../runtime/CONTRACT.md) §3.8。
> 全局准入 + 文件/执行/网络/媒体/元独立通道 + 同路径互斥（E3 路径锁表实现）。
> §4.2 语义不变。锁序：路径锁表锁为叶锁（等待时不持其他锁，不回调上层）；
> 与门叶锁、jobs 注册表锁恒无死锁环。

### 4.3 暴露控制

```
LLM 可见的工具集 = FTools 中过滤 Exposure ≠ teHidden 的条目
```

### 4.4 流式输出（S9）

流式工具在 Invoke 执行期间通过 `TToolContext.OnStream` 回调发出中间块：

```
工具执行中：
  EmitStreamChunk(Ctx, tskText, "partial output")
  EmitStreamChunk(Ctx, tskProgress, "50%", 50)
  EmitStreamChunk(Ctx, tskFile, "base64data", "image/png")
  ...
  return TToolResult (terminal)
```

对照 grok `ToolStream`：code888 用同步回调（`TToolStreamCallback`），grok 用 `Pin<Box<dyn Stream>>` 异步流。同步回调更轻量、无异步框架依赖。

### 4.5 审批流程（S10，对照 codex ApprovalStore）

Runtime 在 `Decide` 放行后、`Invoke` 前插入审批门：

```
Decide(spec, ctx) → Decision
  └─ Decision.Allowed = False → 返回 PermissionDenied 错误
  └─ Decision.NeedConfirm or Spec.Capabilities.NeedsConfirm:
       Key := <tool_name>:<raw_input_json>
       ├─ ApprovalStore 命中 approved → 跳过确认，继续执行
       ├─ ApprovalStore 命中 denied → 返回 "user denied" 错误
       ├─ 缓存未命中 + ConfirmCallback:
       │    ├─ 回调返 True → 写回缓存，按结果分支
       │    │    ├─ approved → 继续执行
       │    │    └─ denied  → 返回 "user denied" 错误
       │    └─ 回调返 False → 返回 "confirm callback failed" 错误（不写缓存）
       └─ 缓存未命中 + 无回调 → 返回 "needs confirm" 错误
```

确认原因由运行时生成（不透传 `Decision.Reason`）：
- 权限策略触发：`'permission policy requires confirmation'`
- 工具能力触发：`'tool capability requires confirmation'`

对照 codex `ApprovalStore`：codex 跨会话 JSON 持久化、键含命令主名；code888 运行时内存、键含工具名+完整输入 JSON，不哈希不归一化——更保守、语义安全。

## 5. 深化记录（S1-S10）

| 轮次 | 特性 | 对照源 | 要点 |
|------|------|--------|------|
| S1 | 路径安全修复 | codex sandboxing | `IsPathSafe` 前缀边界 bug：`/repo-evil` 不得匹配 `/repo`；用 `PathStartsWithRoot` 式检查 |
| S2 | ListToolSpecs / FindToolSpec | opencode ApplicationTools | 注册表完整查询 API |
| S3 | Runtime 工具执行闭环 | codex orchestrator | `tool_use → Decide → Invoke → tool_result → re-infer` 循环 |
| S4 | 输出截断 | opencode ToolOutputStore | MAX_LINES=2000 / MAX_BYTES=64KiB（L6 codeServer888 §5b 修订刀已对齐 + `truncated:true`）；JSON 截断降级 trbText |
| S5 | 并发调度 | codex parallel.rs | ThreadPool + SubmitDirect；PermissionClass 驱动 |
| S6 | ToolExposure | codex ToolExposure | Direct/Deferred/Hidden 三级暴露 |
| S7 | 进度流式 | grok ToolStream | TToolProgress + 回调 + nil 安全 |
| S8 | ToolCapabilities | grok ToolCapabilities | Parallel/Idempotent/NeedsConfirm/Timeout/Streamable/IsReadOnly 六字段；超越 grok（无 Idempotent/NeedsConfirm） |
| S9 | 流式输出通道 | grok ToolStreamItem | TToolStreamItem（tskText/tskFile/tskProgress/tskTerminal）+ TToolStreamCallback + EmitStreamChunk；同步回调替代异步流 |
| S10 | 审批流程 | codex ApprovalStore | TApprovalStore + TConfirmCallback + MakeApprovalKey；运行时内存缓存（不跨会话）；键=<tool>:<raw_json>；四分支编排（approved/denied/callback-fail/no-callback） |

## 6. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `runtime` | ← 调用 | `ToolSpec` 查找 + Invoke | runtime 查找工具、裁决权限、调用 Invoke |
| `runtime` | → 返回 | `ToolResult` | runtime 将结果回填为 tool_result Part |
| `workspace` | 无直接依赖 | — | tools 绝不直接操作 worktree，委托 WorkspaceCommand |
| `workspace/permission` | ← 使用 | `PermissionClass` | tools 声明 class，由 permission 裁决 |
| `protocol` | 使用 | `ToolSpec` / `ToolResult` / `ToolCapabilities` / `ToolExposure` | 只依赖类型定义 |
| `hooks` | 无直接依赖 | — | hooks 在 PreToolUse / PostToolUse 触发 |
| `config` | 无直接依赖 | — | 工具不读取 config |
| `nextpas.core` | 使用 | fs/git/process/thread | 工具委托通用能力 |

### 6.1 依赖方向约束

```
Surfaces → Runtime → Tools → WorkspaceCommand → nextpas.core
```

- tools **只依赖** protocol（类型）和 workspace（语义）/ nextpas.core（实现）
- tools **被** runtime 调用
- tools **禁止**反向依赖 runtime / session / cli / tui
- tools **禁止**直接 chdir 或管理 worktree 生命周期

## 7. 状态机（tools 无状态）

tools 本身**没有状态机**——它是无状态的工具注册器和执行器。每次调用 `Invoke` 都是独立的一次性操作。工具执行状态由 runtime 的 FSM 管理（asToolPending → asAuthorizing → asExecuting → asObserving）。
> MCP 状态面注记（W2/T-24）：`tools.mcp` 内存登记（server/提示词/disabled/init 代际/tool 目录）为装配输入快照，
> 工具执行仍无状态（快照只读拷贝进注册表）；`tools.mcp.runtime` 负责 `mcp.servers` → 连接/握手/
> `tools/list` → 目录落 store，单 server 失败隔离；存活/退避经 `McpSupervise`（`McpPollOnce` +
> 断线重连）由 server/TUI/CLI tick 驱动，本层不持线程/定时器。
> 问询桥与关闭广播宿主为 `tools.assemble`（reg 层；base 禁依赖 question impl，wire 保持纯传输）。

## 8. 不变量

### 8.1 工具契约

1. **唯一入口**：`TToolSpec` 是 tools 与 runtime 之间的唯一契约
2. **能力声明**：`TToolCapabilities` 决定并行调度策略（S8），`TPermissionClass` 决定裁决策略
3. **暴露控制**：`TToolExposure` 控制 LLM 可见性（S6）
4. **只声明不执行**：tools 只提供 ToolSpec 和 Invoke，不直接执行

### 8.2 权限与裁决

5. **权限优先**：Exec 为 fallback，必须白名单
6. **裁决只看 class**：Decide 只看 PermissionClass（D6）
7. **语义优先**：GitStatus / Worktree* 等语义能力，Exec 为 fallback

### 8.3 隔离与边界

8. **逻辑根隔离**：`ToolContext.logical_root` 隔离物理路径
9. **路径安全**：`IsPathSafe` 归一化后精确前缀边界检查（S1 修复）
10. **无副作用直接操作**：tools 不直接 chdir、git、fs 写
11. **改动前读契约**：任何改动前必须先读 `CONTRACT.md`
12. **反哺机制**：如果工具实现中发现通用能力缺失，应评估是否适合放在 `nextpas.core`

### 8.4 通用

13. **工具注册**：每个工具必须在注册表中注册
14. **类型一致**：`TToolSpec`、`TToolContext`、`TPermissionClass` 与 protocol 保持一致
15. **测试覆盖**：任何工具必须有对应的 focused gate 测试

## 9. 相关文档

| 文档 | 用途 |
|------|------|
| [README.md](README.md) | 导航：职责、概念、入口、用法、边界 |
| [CONTRACT.md](CONTRACT.md) | `Tool` / `ToolContext`、不变量、开发契约、深化记录 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测矩阵与 CONTRACT/ARCHITECTURE 覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 能力优先、PermissionClass、D6 并行 |
| [../module-registry.md](../module-registry.md) | 允许依赖 protocol + workspace |
| [../protocol/ARCHITECTURE.md](../protocol/ARCHITECTURE.md) | ToolSpec / ToolResult 类型源 |
| [../workspace/permission/ARCHITECTURE.md](../workspace/permission/ARCHITECTURE.md) | class 裁决 |
| [../runtime/ARCHITECTURE.md](../runtime/ARCHITECTURE.md) | 查找与 Invoke 调用方 |

---

本文件作为 tools 层架构文档。S1-S10 深化结论已纳入。

### 文件变更执行事实（I01a-d2）

`fs` / `patch` → `tools.filechanges` → `protocol.{types,filechanges}`；core.fs/io/bytes/text.utf8 提供有界原文字节读取与校验。执行结果拥有显示快照，provider 的模型正文保持原形。新写类工具复用 CaptureBeforeWrite / AppliedTextChange / AppendAppliedChange / PublishFileChanges；权限准入由 runtime 承担。严格边界与五仓取舍单源 = CONTRACT §15。
