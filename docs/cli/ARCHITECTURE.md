# cli ARCHITECTURE.md

> code888/cli — CLI 架构总览（Phase 0）

## 1. 模块位置

```
用户 (终端 / VSCode 插件 / 脚本 / shell)
    ↓ argv
cli (命令解析 + 分发)  ← 本模块
    ↓ CliCommand
┌───────────────┬──────────────┬─────────────┐
│ runtime       │ server       │ (直接输出)  │
│ (agent 状态机)│ (LSP / RPC)  │ version     │
└───────────────┴──────────────┴─────────────┘
    ↓                    ↓
  tools            VSCode 插件
  workspace        LSP 客户端
  session
  provider
```

cli 位于五平面中的第1层（Surfaces），是 code888 的**唯一用户入口**。它将原始 `argv` 解析为结构化的 `CliCommand` 枚举，然后委托给 runtime / server 等下层模块执行。

**核心原则**：只做命令解析与分发，不包含任何业务逻辑。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 命令解析 | 将 `argv` 解析为 `CliCommand` 枚举（Analyze / Tui / ServerLsp / ServerDaemon / Version），是 cli 与下层的唯一契约 |
| 帮助输出 | 响应 `--help`，输出用法说明；每个子命令都支持 `--help` |
| 模式切换 | 根据子命令选择运行模式：直接执行 / LSP 服务 / 守护进程（`--lsp`、`--daemon`） |
| 错误处理 | 捕获解析错误，输出友好提示并返回正确退出码 |
| 退出码规范 | 统一管理进程退出码：0 = 成功，1 = 用法错误，2 = 运行时错误 |
| 参数透传 | 将子命令相关参数（如文件路径、`--stdio` 标志）透传给目标模块，不做语义解读 |

**禁止**：cli 直操 git 实现、直写 Session、直连 http、直接暴露 LSP/RPC 接口（LSP/daemon 交 server；worktree 经 lifecycle 门面；文件写只限显式 `--out`）。

## 3. 核心类型

```pascal
type
  TCliCommand = (
    ccNone,            // 内部：未匹配/缺省
    ccVersion,         // code888 version
    ccTui,             // code888 tui
    ccHelp,            // --help / 无参
    ccAnalyze,         // code888 analyze <prompt…>
    ccServerLsp,       // code888 server lsp
    ccServerDaemon,    // code888 server daemon
    ccServerSchema,    // code888 server schema
    ccResume,          // -r <id>
    ccContinue,        // -c
    ccSessionId,       // -s <id>
    ccDoctor,          // code888 doctor
    ccUsage,           // code888 usage [--session] [--format plain|json]（A05）
    ccModels,          // code888 models [--provider] [--format plain|json]
    ccLogin,           // code888 login [provider] [--api-key-stdin|--device]
    ccLogout,          // code888 logout [provider|--all]
    ccAuth,            // code888 auth status|migrate-keyring
    ccInit,            // code888 init [--provider] [--non-interactive] [--force]
    ccCompletion,      // code888 completion <shell>
    ccSessionList,     // code888 session list（L2：RPC 优先、本地兜底；daemon 可达走 state/get 列表形，JSON 信封带 source=daemon，不可达回退 D19 本地直读）
    ccSessionState,    // code888 session state --session <id>（L2-3：RPC 优先、本地兜底；daemon 可达走 state/get 单快照形 source=daemon，不可达回退跨 key 本地直读 source=local）
    ccSessionDelete,   // code888 session delete <id> --yes（P02：活跃租约拒绝、索引清理、审计）
    ccSessionGc,       // code888 session gc [--dry-run] [--older-than] [--max-size] [--yes]（P02）
    ccExport,          // code888 export …（L2-2：RPC 优先本地兜底，daemon 可达走 session/export）
    ccWorktreeList,    // code888 worktree list
    ccWorktreeCreate,  // code888 worktree create …
    ccWorktreeRemove,  // code888 worktree remove …
    ccWorktreeApply,   // code888 worktree apply …
    ccPermissionRules, // code888 permission rules（P2 刀 1：D33 审计导出）
    ccPermissionExplain, // code888 permission explain（F01：纯裁决解释）
    ccBreakpointSet,   // code888 breakpoint set（P3-bpcli：RPC-only）
    ccBreakpointClear, // code888 breakpoint clear（P3-bpcli：幂等）
    ccBreakpointList,  // code888 breakpoint list（P3-bpcli：逐行）
    ccBreakpointDecide, // code888 breakpoint decide（P3-bpcli：一决）
    ccJobsList,        // code888 jobs list（P2-9：逐行）
    ccTurnCancel,      // code888 turn cancel（P2-40：幂等广播）
    ccMcpList,         // code888 mcp list（T-24：配置装配 + server__tool 目录）
    ccMcpStatus,       // code888 mcp status（T-24：server 状态/连接/工具数）
    ccWorkflowList,    // code888 workflow list（T-31：.code888/workflows 规格列）
    ccWorkflowRun,     // code888 workflow run（T-31：顺序 phase turn）
    ccWorkflowStatus,  // code888 workflow status（T-31：最近一次运行状态，只读）
    ccUnknown          // 未知子命令 → 退出 1
  );
```

> 与 `src/code888.cli.base.pas` 逐项同序；注释版命令表见 `README.md` §2.1，行为见 `CONTRACT.md`。新增命令须同步三处（源注释有门）。

`TCliCommand` 是 cli 与 runtime / server 之间的**唯一契约**——cli 解析完成后，下层模块只接收此枚举，不感知原始 argv。

## 4. 数据流

```mermaid
flowchart TD
    A[用户输入 argv] --> B[RunCli 入口]
    B --> C{ParseCommand}
    C -->|--help| D[PrintHelp → exit 0]
    C -->|version| E[输出版本号 → exit 0]
    C -->|analyze| F[ccAnalyze]
    C -->|tui| T[ccTui → LaunchTui]
    C -->|server lsp| G[ccServerLsp]
    C -->|permission rules| P[ccPermissionRules → 审计导出]
    C -->|breakpoint …| Bp[ccBreakpoint* → 引擎 RPC（set/clear/list/decide）]
    C -->|jobs list| Jb[ccJobsList → 引擎 RPC（jobs/list 只读）]
    C -->|turn cancel| Tc[ccTurnCancel → 引擎 RPC（turn/cancel 幂等广播）]
    C -->|mcp list/status| Mc[ccMcpList/Status → tools.mcp.runtime 装配 + store 快照]
    C -->|workflow list/run/status| Wf[ccWorkflow* → 规格文件 / TWorkflowRunner 顺序 phase]
    C -->|无法匹配| H[输出错误 → exit 1]

    F --> I[DispatchAnalyze]
    T --> U[code888.tui.launch：真终端主循环 → /quit 退出 0]
    G --> J[DispatchServerLsp]
    P --> Q[ExportPermRules 行协议打印 → exit 0]
    Bp --> R[CliBreakpoint*（sessionops）：ParseBreakpointOptions → BpCall UDS/TCP → ok/列表行；用法错 1/不可达·硬错 2]
    Jb --> Rj[CliJobsList（sessionops）：ParseBreakpointOptions('list') → BpCall UDS/TCP → 列表行；用法错 1/不可达·硬错 2]
    Tc --> Rt[CliTurnCancel（sessionops）：ParseBreakpointOptions('list') → BpCall 预载组 UDS/TCP → cancelled；用法错 1/不可达·硬错 2]
    Mc --> Rm[CliMcp*：McpApplyConfig → store 快照行/JSON；用法错 1/配置错 3/单 server 失败仅 stderr]

    I -->|委托| K[runtime 状态机]
    J -->|委托| L[server.StartLspServer]

    K -->|WorkspaceCommand| M[workspace / tools / session]
    L -->|LSP / JSON-RPC| N[VSCode 插件 / LSP 客户端]

    subgraph cli 模块边界
        B
        C
        D
        E
        F
        G
        H
        I
        J
        P
        Bp
        R
        Q
    end
```

> 本图只画主干分支；完整命令表以 `README.md` §2.1 + `CONTRACT.md` 为准（单源防漂）。
```

### 4.1 调用时序

```mermaid
sequenceDiagram
    participant User as 用户 / VSCode
    participant CLI as cli (RunCli)
    participant Parse as ParseCommand
    participant RT as runtime
    participant SRV as server
    participant WS as workspace / tools

    User->>CLI: argv
    CLI->>Parse: args
    Parse-->>CLI: TCliCommand

    alt Analyze
        CLI->>RT: DispatchAnalyze(args)
        RT->>WS: WorkspaceCommand / ToolSpec
        WS-->>RT: WorkspaceEvent
        RT-->>CLI: exit code
        CLI-->>User: 结果 + exit code
    else ServerLsp
        CLI->>SRV: StartLspServer(stdio)
        Note over SRV: cli 退出，server 接管
        SRV-->>User: LSP 响应
    else Version
        CLI-->>User: "code888 v0.1.0" + exit 0
    end
```

### 4.2 命令解析流程

```mermaid
flowchart LR
    A[argv] --> B{参数为空?}
    B -->|是| C[PrintHelp → exit 0]
    B -->|否| D{第一个参数}
    D -->|--help| C
    D -->|--version / version| E[输出版本 → exit 0]
    D -->|analyze| F[收集 analyze 参数]
    D -->|server| G{第二个参数 = lsp?}
    G -->|是| H[收集 lsp 参数]
    G -->|否| I[输出错误 → exit 1]
    D -->|doctor / completion| P[收集运维子命令参数]
    D -->|session| S{第二个参数 = list?}
    S -->|是| T[收集 session list 参数]
    S -->|否| I
    D -->|worktree| W{第二个参数 = list/create/remove?}
    W -->|是| X[收集 worktree 子命令参数]
    W -->|否| I
    D -->|permission| V{第二个参数 = rules?}
    V -->|是| Z[收集 permission rules 参数]
    V -->|否| I
    D -->|未知| I
    F --> J[返回 TCliCommand.Analyze]
    H --> K[返回 TCliCommand.ServerLsp]
    P --> Q[返回 TCliCommand.Doctor / Completion]
    T --> R[返回 TCliCommand.SessionList]
    X --> Y[返回 TCliCommand.WorktreeList / Create / Remove]
    Z --> AA[返回 TCliCommand.PermissionRules]
```

### 4.3 非交互输出格式层与入口标签（M11 深化）

- **非交互输出格式层**：analyze / doctor 的 `--format plain|json|jsonl` 统一经「输出格式层」装配——plain = 人类可读（末条 assistant / 诊断文本）；json / jsonl = 事件流（复用 protocol 编解码，零新协议）。cli 只做格式适配，不解析 protocol 类型语义。worktree v1 仅 plain（显式 json/jsonl 直接拒绝，不进格式层）。
- **入口标签分类**：各入口（analyze / lsp / daemon / tui / doctor）日志与错误走**独立标签**（`cli.analyze` / `cli.lsp` / `cli.daemon` / `cli.tui` / `cli.doctor`），互不串扰；非交互入口 stdout 只输出业务载荷，诊断进 stderr——保「cli 无业务副作用」纪律的可观测性（自创超越点：三家 CLI 无同等入口级分层）。

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `runtime` | → 调用 | `DispatchAnalyze(args)` | cli 将 `Analyze` 命令委托给 runtime 执行；cli 不直接操作 agent 状态 |
| `runtime` | ← 返回 | exit code | runtime 执行完成后返回退出码，cli 负责进程退出 |
| `server` | → 调用 | `StartLspServer(stdio)` | cli 将 `ServerLsp` 命令委托给 server 启动；cli 不直接实现 LSP 协议 |
| `server` | ← 交接 | 控制权转移 | LSP 模式下 cli 完成交接后退出（或变为透明管道），server 独立运行 |
| `tools` | 分发 | — | cli 经 runtime 装配工具面（`--tools` 透传），不直接调用 tools |
| `config` | → 使用 | `--config` 发现 + 加载 + schema 校验 | cli 直接读配置文件（TConfig），校验失败 → 退出 3 |
| `session` | → 使用 | 会话读/建（resume/continue/session-list） | 会话 OPS 经 session 门面，不直写 jsonl |
| `provider` | → 使用 | analyze 命名装配 + small 路路由 | `provider.assemble`/`provider.routing`（P2 刀 12）；密钥不经 cli 持久化 |
| `workspace.permission` | → 使用 | M11 上下文装配 + rules 审计导出 | `BuildAnalyzePermissionContext` 单源（P2 刀 1） |
| `protocol` | → 使用 | 类型（TPClassSet/TPermissionProfile/TMessage 只读） | 纯类型，不实现协议逻辑 |
| `nextpas.core.process` | → 使用 | `ParamStr` / argv / 沙箱探测 | 进程面（与 registry 一致） |
| `nextpas.core.fs/path/console` | → 使用 | config 发现只读 + 文本输出 | 无 git/http 直连（见下） |

### 5.1 依赖方向约束

```
用户 / VSCode 插件
        ↓ argv
      cli (Surface 层)
        ↓ TCliCommand
   ┌────┼────┐
runtime tools server
   ↓         ↓
workspace LSP 协议
session
provider(.assemble/.routing)
   ↓
protocol
   ↓
nextpas.core
```

- cli **依赖** runtime / tools / server（分发）+ provider 装配 + workspace.permission（与 `module-registry.md` cli 行一致）
- cli **被**用户 / VSCode 插件 / 脚本调用
- cli **禁止**直连 git/http、写 Session（见 bridge cli 行）

## 6. 状态机（cli 无状态）

cli 本身**没有状态机**——它是无状态的命令解析器。每次调用 `RunCli` 都是独立的一次性操作：

```mermaid
stateDiagram-v2
    [*] --> Parsing : RunCli(args)
    Parsing --> Dispatching : ParseCommand 成功
    Parsing --> Error : 解析失败
    Dispatching --> Done : 委托完成
    Error --> Done : 返回 exit 1
    Done --> [*] : 进程退出
```

- **Parsing**：解析 argv，匹配子命令
- **Dispatching**：将 CliCommand 委托给目标模块
- **Error**：解析错误，输出帮助信息
- **Done**：返回退出码，进程结束

cli 不缓存状态，不持有资源，不管理生命周期。所有状态管理由 runtime / session / workspace 等下层模块负责。

## 7. 不变量

### 7.1 命令分发

1. **唯一入口**：`RunCli(args)` 是 cli 的唯一公开入口，所有用户交互由此开始
2. **唯一契约**：`TCliCommand` 是 cli 与下层模块之间的唯一契约，下层不感知原始 argv
3. **只分发不执行**：cli 只做命令解析和分发，不包含任何业务逻辑；业务逻辑在 runtime / server / tools

### 7.2 退出码

4. **退出码规范**：0 = 成功，1 = 用法错误（解析失败 / 未知命令），2 = 运行时错误（下层执行失败）
5. **退出码透传**：下层模块的退出码必须正确透传给操作系统，cli 不修改退出码语义
  （实现口径：0 成功 / 1 用法 / 2 运行时 / 3 配置错误（含 `mcp.servers` 非法）/ 4 doctor / 5 completion）

### 7.3 依赖约束

6. **无副作用**：cli 不直操 git/agent 状态/worktree 实现（一律经 session 门面 / worktree-lifecycle）；文件写只限用户显式 `--out`（schema/export）与 session 持久化
7. **依赖最小化**：cli 依赖 runtime / tools / server（分发）+ provider 装配 + workspace.permission，禁止直连 git/http、写 Session（与 registry/bridge cli 行一致）
8. **core 能力限制**：cli 使用 `nextpas.core.process`（argv/沙箱）+ `fs/path/console`（config 发现只读 + 文本输出）

### 7.4 LSP 模式

9. **控制权交接**：`server lsp` 模式下 cli 完成参数解析后将控制权完全交给 server，cli 本身退出或变为透明管道
10. **stdio 标志**：`--stdio` 标志必须正确透传给 server，cli 不解读其语义

### 7.5 通用

11. **改动前读契约**：任何改动前必须先读 `CONTRACT.md`
12. **反哺机制**：如果 cli 实现中发现通用能力缺失（如新的参数解析模式），应评估是否该能力适合放在 `nextpas.core`

## 8. 相关文档

| 文档 | 用途 |
|------|------|
| [README.md](README.md) | 导航：职责、入口、用法、边界 |
| [CONTRACT.md](CONTRACT.md) | 公开类型与 `RunCli` / `PrintHelp` |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测矩阵与 CONTRACT/ARCHITECTURE 覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面与 Surface 约定 |
| [../module-registry.md](../module-registry.md) | 允许依赖 runtime + tools（分发）+ provider 装配 + workspace.permission |
| [../runtime/ARCHITECTURE.md](../runtime/ARCHITECTURE.md) | Analyze 下游 |
| [../server/ARCHITECTURE.md](../server/ARCHITECTURE.md) | ServerLsp 下游 |

---

本文件作为 cli 层架构文档。后续所有模块契约都必须与此对齐。
