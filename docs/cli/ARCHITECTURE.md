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

**禁止**：cli 直接调用 git、直接读写文件系统、直接管理 agent 状态、直接操作 worktree、直接暴露 LSP/RPC 接口。

## 3. 核心类型

```pascal
type
  TCliCommand = (
    Analyze,      // code888 analyze <file> [--options]
    Tui,          // code888 tui（M13 S23：LaunchTui 真终端）
    ServerLsp,    // code888 server lsp [--stdio]
    ServerDaemon, // code888 server daemon [--addr IP] [--port N]
    Version       // code888 version
  );
```

`TCliCommand` 是 cli 与 runtime / server 之间的**唯一契约**——cli 解析完成后，下层模块只接收此枚举，不感知原始 argv。

## 4. 数据流

```mermaid
flowchart TD
    A[用户输入 argv] --> B[RunCli 入口]
    B --> C{ParseCommand}
    C -->|--help| D[PrintHelp → exit 0]
    C -->|version| E[输出版本号 → exit 0]
    C -->|analyze| F[TCliCommand.Analyze]
    C -->|tui| T[TCliCommand.Tui → LaunchTui]
    C -->|server lsp| G[TCliCommand.ServerLsp]
    C -->|无法匹配| H[输出错误 → exit 1]

    F --> I[DispatchAnalyze]
    T --> U[code888.tui.launch：真终端主循环 → /quit 退出 0]
    G --> J[DispatchServerLsp]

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
    end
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
    D -->|未知| I
    F --> J[返回 TCliCommand.Analyze]
    H --> K[返回 TCliCommand.ServerLsp]
    P --> Q[返回 TCliCommand.Doctor / Completion]
    T --> R[返回 TCliCommand.SessionList]
    X --> Y[返回 TCliCommand.WorktreeList / Create / Remove]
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
| `tools` | 无直接依赖 | — | 工具调用在 tools 模块，cli 绝不直接调用 tools |
| `config` | 无直接依赖 | — | 配置加载由 runtime / server 启动时完成，cli 不直接读取配置文件 |
| `session` | 无直接依赖 | — | 会话管理在 session 模块，cli 不感知会话状态 |
| `protocol` | 无直接依赖 | — | cli 不使用 protocol 类型，协议层对 cli 完全透明 |
| `nextpas.core.process` | → 使用 | `ParamStr` / `ParamCount` | cli 仅使用 core 的进程参数读取能力 |

### 5.1 依赖方向约束

```
用户 / VSCode 插件
        ↓ argv
      cli (Surface 层)
        ↓ TCliCommand
   ┌────┴────┐
runtime   server
   ↓         ↓
tools    LSP 协议
workspace
session
provider
   ↓
protocol
   ↓
nextpas.core
```

- cli **只依赖** runtime 和 server（通过 `Dispatch` 函数）
- cli **被**用户 / VSCode 插件 / 脚本调用
- cli **禁止**反向依赖 tools / workspace / session / provider / protocol
- cli **禁止**直接使用 nextpas.core 的 fs / git / http / tui 能力，仅允许 process（ParamStr）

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

### 7.3 依赖约束

6. **无副作用**：cli 不直接调用 git、不读写文件系统、不管理 agent 状态、不操作 worktree
7. **依赖最小化**：cli 仅依赖 runtime 和 server，禁止反向依赖 tools / workspace / session / provider / protocol
8. **core 能力限制**：cli 仅使用 `nextpas.core.process`（ParamStr / ParamCount），禁止使用 fs / git / http / tui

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
| [../module-registry.md](../module-registry.md) | 允许依赖 runtime + tools（分发不执行 tools） |
| [../runtime/ARCHITECTURE.md](../runtime/ARCHITECTURE.md) | Analyze 下游 |
| [../server/ARCHITECTURE.md](../server/ARCHITECTURE.md) | ServerLsp 下游 |

---

本文件作为 cli 层架构文档。后续所有模块契约都必须与此对齐。
