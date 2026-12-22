# cli/README.md

> **状态**：M11 收口（2026-08-15：收口点 `--format`/`--allow·--deny`/doctor/completion 全 DONE，分发全真跑，见 ROADMAP §1.3/§8）+ B154 worktree 入口（2026-09-10：`worktree list|create|remove`，见 CONTRACT §4）+ B172 `worktree apply`（三件套补齐） · 门测 `make test-phase1` · 权威 [`CONTRACT`](./CONTRACT.md) · 生成命令参考 [`REFERENCE.md`](./REFERENCE.md)（`make check-cli-docs`） · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/cli — 用户入口层（Phase 0）

## 1. 模块职责

cli 是 code888 的**用户入口层**，位于五平面架构的最顶层（Surface 层）。它负责将用户的命令行意图解析为结构化的 `CliCommand`，然后委托给 runtime、server 等下层模块执行。

核心原则：**只做命令分发，不包含业务逻辑**。

具体职责：

- **命令解析**：将 `argv` 解析为结构化的 `CliCommand` 枚举，区分 analyze / server lsp·daemon / tui / version 等子命令（`tui` = M13 S23 真终端入口，经 `LaunchTui`）
- **帮助输出**：响应 `--help`，输出用法说明
- **模式切换**：根据子命令选择运行模式（直接执行 / LSP 服务 / 守护进程）
- **错误处理**：捕获解析错误，输出友好提示并返回正确的退出码
- **退出码规范**：统一管理进程退出码（0 = 成功，1 = 用法错误，2 = 运行时错误）

**禁止**：cli 直接调用 git、直接读写文件、直接管理 agent 状态；worktree 操作只经 `workspace.restore` 工厂装配 lifecycle，不直连 `core.git`。

## 2. 核心概念

### 2.1 CliCommand 枚举

cli 的核心类型，表示解析后的用户意图：

```pascal
type
  TCliCommand = (
    ccNone,          // 内部：未匹配/缺省
    ccVersion,       // code888 version
    ccTui,           // code888 tui [--uds]（M13 S23：LaunchTui 真终端；P2-15：--uds 跟随链路覆盖经 LaunchTuiSock）
    ccHelp,          // --help / 无参
    ccAnalyze,       // code888 analyze <prompt…>（--format/--tools/--allow/--deny/--local；L2-A：bare+plain RPC 优先经 UDS 走 daemon turn，两步暖加载+本地兜底，override 旗/json 系/显式 config/--local 走本地）
    ccServerLsp,     // code888 server lsp [--stdio] [--tools]（M12 S2 + 刀 13）
    ccServerDaemon,  // code888 server daemon [--addr][--port][--uds][--tools]（M12 S11 + 刀 13）
    ccServerSchema,  // code888 server schema [--out file]（M12 后置刀）
    ccResume,        // -r <id>：仅加载已存在 session
    ccContinue,      // -c：FindRecent 续最近会话
    ccSessionId,     // -s <id>：OpenOrCreateSession
    ccDoctor,        // code888 doctor（M11：环境自检，退出 4）
    ccUsage,         // code888 usage [--session <id>] [--format plain|json]（A05：本地 usage/cost 汇总）
    ccBg,            // code888 bg list|start|logs|attach|stop|rm|respawn|send（R01：daemon 后台会话）
    ccAcp,           // code888 acp（I01a：ACP v1 stdio agent）
    ccModels,        // code888 models [--provider] [--format plain|json]（A03a：builtin 模型目录，未知模型透传）
    ccLogin,         // code888 login [provider] [--api-key-stdin|--device]（A01：隐藏输入/device code）
    ccLogout,        // code888 logout [provider|--all]（A01：清本地凭据）
    ccAuth,          // code888 auth status|migrate-keyring（A01）
    ccInit,          // code888 init [--provider] [--non-interactive] [--force]（A04：首启向导）
    ccCompletion,    // code888 completion <shell>（M11：补全脚本，退出 5）
    ccSessionList,    // code888 session list（L2：RPC 优先、本地兜底；daemon 可达走 state/get 列表形 source=daemon，不可达回退 D19 本地直读）
    ccSessionState,   // code888 session state --session <id>（L2-3：RPC 优先、本地兜底；daemon 可达走 state/get 单快照形 source=daemon，缺席 -32602 映退出 1；不可达回退跨 key 本地直读 source=local）
    ccSessionRewind,  // code888 session rewind --session <id> --to <n>（T-32：保留前 n 个 user turn，0 = 全丢；只追加 checkpoint_rolled_back，不改写 events.jsonl；退出 0/1/2）
    ccSessionRecover, // code888 session recover --session <id> [--retry <turn>|--abandon <turn>]（T-32：kill -9 未收尾 turn 的列表/重跑/放弃；retry 走独立子进程，退出 0/1/2）
    ccSessionVerify,  // code888 session verify --session <id>（R910：五面完整性体检；plain|json；退出 0/1/2）
    ccSessionMigrate, // code888 session migrate --session <id> [--write]（LR-44：旧档补 session_format=1；未来版本拒绝）
    ccSessionImport,  // code888 session import --from codex|opencode|jsonl <file> [--session][--title]（R206：外来 transcript → 可 -r 接续）
    ccSessionDelete,  // code888 session delete <id> --yes（P02：活跃租约拒绝；原子删除 + 索引清理 + 审计）
    ccSessionFork,    // code888 session fork <id> [--title] [--message]（0.3.0：整会或从单条消息分支）
    ccSessionUndo,    // code888 session undo --session <id> [--last] [--force] [--yes]（R189：只回最后 turn 的 file_changes）
    ccSessionGc,      // code888 session gc [--dry-run] [--older-than D] [--max-size S] [--yes]（P02：年龄/总量保留；活跃/未知年龄不删）
    ccSessionReplay,  // code888 session replay <id> [--list] [--turn <assistantId>] [--verify] [--all] [--against-session]（R906/R907：零网络重放已录模型流并逐字节校验；--all 全量、--against-session 对账 events 真源；退出 0/1/2）
    ccExport,         // code888 export --session <id> [--out][--raw][--share-link]（刀 18：脱敏全量导出，脱敏默认开；link 恒拒；L2-2：RPC 优先本地兜底，走 session/export）
    ccWorktreeList,   // code888 worktree list（B154：cwd 仓库托管树列表）
    ccWorktreeCreate, // code888 worktree create <name> [--ref][--materializer]（B154）
    ccWorktreeRemove, // code888 worktree remove <id>（B154）
    ccWorktreeApply,  // code888 worktree apply <id> [--mode]（B172）
    ccPermissionRules, // code888 permission rules（P2 刀 1：D33 审计导出行协议，恒退出 0）
    ccPermissionExplain, // code888 permission explain --tool <name> [--class C] [--input S] [--mode M]（F01：纯裁决解释）
    ccBreakpointSet,   // code888 breakpoint set --session --id --tool --input [--disabled]（P3-bpcli：RPC-only 设点）
    ccBreakpointClear, // code888 breakpoint clear --session --id（P3-bpcli：幂等清点）
    ccBreakpointList,  // code888 breakpoint list --session（P3-bpcli：id enabled key 逐行）
    ccBreakpointDecide, // code888 breakpoint decide --session --id (--approve|--deny)（P3-bpcli：一决）
    ccJobsList,        // code888 jobs list --session（P2-9：id state beat recorded 逐行）
    ccTurnCancel,      // code888 turn cancel --session（P2-40：幂等取消，打印 cancelled）
    ccMcpList,         // code888 mcp list [--config FILE] [--json]（T-24：配置装配后逐工具 server__tool）
    ccDaemonStatus,    // code888 daemon status [--uds | --addr/--port] [--format plain|json]（MC5：control/status 用户入口，含 notify 计数）
    ccMcpStatus,       // code888 mcp status [--config FILE] [--json]（T-24：server 状态/连接/工具数）
    ccConfig,          // code888 config schema|migrate（LR-41/LR-44：键表机器出口与 schema_version 迁移）
    ccErrors,          // code888 errors list（LR-45：稳定错误目录，plain|json）
    ccWorkflowList,    // code888 workflow list [--format plain|json]（T-31：.code888/workflows 规格列）
    ccWorkflowRun,     // code888 workflow run <name> [--file][--session][--provider]（T-31：顺序 phase turn）
    ccWorkflowStatus,  // code888 workflow status [<name>] [--session]（T-31：最近一次运行状态，只读）
    ccUnknown        // 未知子命令 → 退出 1
  );
```

`CliCommand` 是 cli 与 runtime/server 之间的**唯一契约**——cli 解析完成后，下层模块只接收此枚举，不感知原始 argv。

### 2.2 RunCli 入口函数

cli 的主入口，接收命令行参数，返回进程退出码：

```pascal
function RunCli(args: array of string): int;
```

执行流程：

1. 参数为空或含 `--help` → 调用 `PrintHelp()`，返回 0
2. 匹配 `analyze` → 返回 `ccAnalyze`（绑定固定 session `cli-analyze` → RunTurnText → `--format plain|json|jsonl`）
3. 匹配 `tui` → 返回 `ccTui`（→ `LaunchTui(ttGrokNight)`，阻塞至 /quit 退出 0）
4. 匹配 `server lsp` → 返回 `ccServerLsp`（`--stdio` → RunLspStdioServer）
5. 匹配 `server daemon` → 返回 `ccServerDaemon`（TCP JSON-RPC daemon）
6. 匹配 `server schema` → 返回 `ccServerSchema`（静态 JSON Schema 输出）
7. 匹配 `doctor` / `completion` → 运维子命令（环境自检 / shell 补全脚本）
7a. 匹配 `usage` → 返回 `ccUsage`（A05/A05g：`--session` 可选，本地只读汇总 usage_update；预算输出 `budget_known/remaining/used/limit` 四组字段，会话 meta 主源、旧会话回落末条 `budget_updated`；plain|json，jsonl/未知旗 → 1；无会话 unknown=true；不写 meta）
7b. 匹配 `bg` → 返回 `ccBg`（R01：daemon 持有后台会话；start/list/logs/attach/stop/rm/respawn/send；logs/attach 回放原始 JSON-RPC 帧；运行中 rm/未知 job → 1；无 daemon → 2；详见 [`BG.md`](./BG.md)）
7c. 匹配 `acp` → 返回 `ccAcp`（I01a：stdio newline JSON-RPC v1 initialize（含 resume capability）/session-new/load/resume/close/delete/prompt/cancel/update + `session/request_permission` + 流式 text + `tool_call`/`tool_call_update`；`code888 acp` 无参数；EOF 自然排空 2 秒后取消并等待全部任务/响应结束，慢任务由外部监督者决定强停；真实 Zed 握手/审批/写盘已交付，已应用diff采用当次有界文件事实，未知内容明确降级；Zed取消后同线程继续已验证，每prompt独立取消；load内部两遍固定语义快照、整段预算预检后有界分批回放，失败零帧且fresh owner不注册；load/resume与prompt共用单worker和128任务上限；单帧最多4 MiB（不含LF、CR计入），未完成prompt/load/resume共用16 MiB原始帧额度并在终响应写完后释放；单次JSON parser allocator请求预算64 MiB，拒绝时返回-32000；超帧stderr诊断并以退出码2结束，累计额度超限返回-32000；`$/cancel_request{requestId}`定向取消，load/resume返回-32800；fresh owner在全部发送与完成裁决后发布，请求身份保留至终响应写完；resume静默附着，目标忙态拒绝；真实 Zed 1.32 跨进程短文本/工具历史由 R31 验收，R36 已验收4105条长历史冷启动与续答，配额按批次/整段分层（证据见 ACP 主源）；CLI参数、配置和会话格式保持，无迁移操作；详见 [`../ide/ACP.md`](../ide/ACP.md)）
8. 匹配 `session list` → 返回 `ccSessionList`（L2：RPC 优先本地兜底；daemon 可达走 `state/get` 列表形，JSON 信封带 `source=daemon`，plain 行 `id status display_title`；不可达回退 D19 当前 workspace-key 本地直读）
8b. 匹配 `export` → 返回 `ccExport`（刀 18：`--session` 必需；脱敏默认开/`--raw` 显式关/`--out` 落盘/`--share-link` 走分享三态门恒拒；退出 0/1/2/3；L2-2：daemon 可达走 `session/export` RPC，Doc 原样落盘/打印，缺席回退本地，连上硬错退出码同口径）
9. 匹配 `worktree list|create|remove|apply` → 返回 `ccWorktreeList`/`ccWorktreeCreate`/`ccWorktreeRemove`/`ccWorktreeApply`（B154/B172：cwd 仓库托管树；参数语义各分支严格校验）
9b. 匹配 `permission rules` → 返回 `ccPermissionRules`（P2 刀 1：零参数，多余参数 → 1；M11 `--allow/--deny` 经上下文优先；恒退出 0）
9b2. 匹配 `permission explain` → 返回 `ccPermissionExplain`（F01：`--tool` 必需，`--class/--input/--mode` 可选；纯裁决解释，零执行零落盘；仅 plain；缺参/坏 class/未知旗 → 1）
9c. 匹配 `breakpoint set|clear|list|decide` → 返回 `ccBreakpointSet`/`ccBreakpointClear`/`ccBreakpointList`/`ccBreakpointDecide`（P3-bpcli：旗标细解析下沉 `ParseBreakpointOptions`；裸词/坏子式 → 1；全局 `--deny` 与 decide 开关同形由 `ArgsHaveBreakpointCommand` 预判消解）
9d. 匹配 `jobs list` → 返回 `ccJobsList`（P2-9：旗标集复用 `ParseBreakpointOptions('list')`；裸词/坏子式 → 1；无 `--deny/--approve` 开关，不需预判）
9e. 匹配 `turn cancel` → 返回 `ccTurnCancel`（P2-40：旗标集复用 `ParseBreakpointOptions('list')`；裸词/坏子式 → 1；幂等广播，在飞打断 + 排队挂起）
9f. 匹配 `daemon status` → `ccDaemonStatus`（null 子式/未知子式 → 1；`--uds` 与 `--addr/--port` 互斥，透传 Rest 由命令层解析；退出码 0/2/1）
9g. 匹配 `mcp list|status` → 返回 `ccMcpList`/`ccMcpStatus`（T-24：无位置参数；`--format plain|json` 由全局格式层解析；配置非法 → 3；单 server 失败仅 stderr，退出 0）
9g. 匹配 `workflow list|run|status` → 返回 `ccWorkflowList`/`ccWorkflowRun`/`ccWorkflowStatus`（T-31：规格在 `<repo>/.code888/workflows/<name>.json`；list 按 name 升序、坏文件 `!` 行仍 0；run 默认会话 `workflow-<name>`，`--file` 逃生口，`--provider` 可指定，`workflow.enabled=false` → 具名 1 且零副作用；status 只读、缺会话不建；三式仅 `--format plain|json`，jsonl → 1）
9h. 匹配 `session rewind` → 返回 `ccSessionRewind`（T-32：`--session <id>` + `--to <n>` 必需；`--to` = 保留前 n 个 user turn，`0` 全丢；回滚复用 `TCheckpointManager.RollbackTurns`，只追加 `checkpoint_rolled_back` 与 pre-rollback 点；生产层无 checkpoint host → `fs_restored=false/git_restored=false`；退出 0/1/2，jsonl → 1）
9i. 匹配 `session recover` → 返回 `ccSessionRecover`（T-32：缺省列出 journal 中未收尾 turn；`--retry <turn>` 仅限末条 intent，先落 `turn_resumed` + 折叠残留消息，再以独立子进程 `--local -r` 重跑并回传退出码；`--abandon` 幂等；两旗互斥，jsonl → 1）
9j2a. 匹配 `session delete`/`session gc` → 返回 `ccSessionDelete`/`ccSessionGc`（P02：delete 必须 `--yes`、活跃租约拒绝；gc 支持 `--dry-run`/`--older-than`/`--max-size`/`--yes`，未知年龄与活跃永不删；仅 plain；退出 0/1/2）
9j2. 匹配 `session verify` → 返回 `ccSessionVerify`（R910：`--session <id>` 必需；只读体检事件真源 / meta / 旁车索引 / 飞行记录 / 运行 journal 五面；坏行不静默跳过；plain|json；退出 0 无 error / 1 用法或会话不存在 / 2 数据损坏；jsonl → 1）。**R913 旗标**：`--repair-plan`（dry-run 零写）/ `--apply`（显式写、先 `.corrupt` 备份）；经 `ParseVerifyOptions` 互斥与重复拒绝（→ 1）；修复模式真源存在中段坏行等不可修项 → 具名 `repair refused` 且退出 2。**R914 第六面**：`session verify` 增工具 intent-commit 台账（json `tool_ledger` 块 / plain `info tool_ledger` + 逐条 in-flight warn）；in-flight 未决报 warn 退出 0、坏档报 error 退出 2，不自动重放。**R916**：`session recover --retry` 落 `supersede` 取代旧未决，`verify` 报 `superseded` 且清空 active in-flight（不冒充 commit）。**R921**：`--format json` 修复模式只输出单个修复信封（非修复模式仍是单个完整报告）；修复 json `ok` 与退出码同源，拒修 `ok=false` + rc=2。**R922**：修复资格由真源 owner 单源判定（非真源 error 不谎报 `event source` 不可修、不过度拒修），`--apply` 后六面重算含 journal/tool_ledger，`ok=false rc=2` 与「动作已 applied」并存。
9j. 匹配 `session replay` → 返回 `ccSessionReplay`（R906/R907：`<id>` 或 `--session <id>`；`--list` 与 `--verify` 互斥，缺省 = verify 最近一条；`--turn <assistantId>` 选记录；`--all` 校验全部记录（与 `--turn`/`--list` 互斥）；`--against-session` 追加与 `events.jsonl` 折叠真源逐字节对账；零网络；退出 0 通过/列表，1 用法/缺席/不一致/`not_in_track`，2 记录损坏；jsonl → 1）
10. 匹配 `version` → 返回 `ccVersion`
11. 会话旗标 `-r/-c/-s` → `ccResume`/`ccContinue`/`ccSessionId`
12. 无法匹配 → 输出错误信息，返回 1

### 2.3 命令分发模型

cli 本身不执行任何命令，它将解析结果分发给对应模块：

```
用户输入 argv
    ↓
RunCli 解析
    ↓
TCliCommand 枚举
    ↓ 分发
┌───────────────┬──────────────┬─────────────┬──────────────┐
│ Analyze       │ ServerLsp    │ Version     │ Doctor       │
│ → runtime     │ → server     │ → 直接输出  │ → 自检/退出 4│
│ Daemon/Schema │ Tui          │ Session 旗标│ Completion   │
│ → server      │ → tui.launch │ → session   │ → 脚本/退出 5│
│ McpList/Status│ Breakpoint/  │ Worktree    │ Permission   │
│ → tools.mcp   │ Jobs/Turn    │ → worktree  │ → permission │
└───────────────┴──────────────┴─────────────┴──────────────┘
```

### 2.4 与 LSP 模式的集成

`server lsp --stdio` 子命令启动 LSP 服务模式。此模式下 cli 将控制权完全交给 server 模块，cli 本身退出（或变为透明管道）：

```pascal
// 伪代码示意
case ServerLsp:
  Server.StartLspServer(stdio := HasFlag('--stdio'));
  // cli 的职责到此结束，后续由 server 接管
```

## 3. 公开入口

| 入口 | 签名 / 形态 | 说明 | 文档 |
|------|-------------|------|------|
| `RunCli` | `function RunCli(args: array of string): int` | 唯一用户主入口；解析并分发，返回退出码 | [CONTRACT.md](CONTRACT.md) §3 |
| `PrintHelp` | `function PrintHelp(): void` | 输出全局用法 | [CONTRACT.md](CONTRACT.md) §3 |
| `TCliCommand` | `Analyze \| ServerLsp \| Version` | 与 runtime/server 的唯一命令契约 | [CONTRACT.md](CONTRACT.md) §2 |
| `ParseCommand` | （实现内部 / 可测 facade） | argv → `TCliCommand` | [ARCHITECTURE.md](ARCHITECTURE.md) §4.2 |

完整不变量与退出码见 **[CONTRACT.md](CONTRACT.md)**、**[ARCHITECTURE.md](ARCHITECTURE.md)** §7。门测与覆盖对照见 **[tests/focused-gate.md](tests/focused-gate.md)**。

## 4. 典型用法

### 4.1 基本命令行用法

```bash
# 查看版本
code888 version

# 分析文件
code888 analyze src/main.pas

# 启动 LSP 服务（VSCode 插件调用）
code888 server lsp --stdio

# 查看帮助
code888 --help
code888 analyze --help
```

### 4.2 在代码中调用 cli

```pascal
// 作为程序入口
program code888;
uses code888.cli;

begin
  ExitCode := RunCli(ParamStrArray);
end.
```

### 4.3 解析并分发的完整流程

```pascal
function RunCli(args: array of string): int;
var
  cmd: TCliCommand;
begin
  // 1. 解析
  cmd := ParseCommand(args);

  // 2. 分发
  case cmd of
    CliCommand.Version:
      begin
        WriteLn('code888 v0.1.0');
        Result := 0;
      end;
    CliCommand.Analyze:
      Result := DispatchAnalyze(args);
    CliCommand.ServerLsp:
      Result := DispatchServerLsp(args);
  else
    PrintHelp;
    Result := 1;
  end;
end;
```

## 5. 依赖与边界

```
用户 (终端 / VSCode 插件 / 脚本)
    ↓ argv
CLI (命令解析 + 分发)
    ↓ CliCommand
┌──────────────┬──────────────┬─────────────┐
│ runtime      │ server       │ (直接输出)  │
│ (agent 状态机)│ (LSP/RPC)   │ version     │
└──────────────┴──────────────┴─────────────┘
    ↓                    ↓
  tools            VSCode 插件
  workspace        LSP 客户端
  session
```

| 邻模块 | 关系 | 约束 |
|--------|------|------|
| **runtime** | cli 将 `Analyze` 命令委托给 runtime 执行 | cli 不直接操作 agent 状态，只传递命令 |
| **server** | cli 将 `ServerLsp` 命令委托给 server 启动 | cli 不直接实现 LSP 协议 |
| **tools** | 间接：通过 runtime 调用 | cli 绝不直接调用 tools |
| **config** | 间接：runtime/server 启动时加载配置 | cli 不直接读取配置文件 |
| **nextpas.core** | 仅使用 `nextpas.core.process`（ParamStr 等） | cli 不直接使用 fs、git、http 等 |

**禁止**：cli 直接调用 git、直接读写文件系统、直接管理 agent 状态、直接操作 worktree、直接暴露 LSP/RPC 接口。

## 6. 开发指南

### 6.1 新增子命令的步骤

1. **读 CONTRACT.md** — 确认当前契约和不变量
2. **扩展 CliCommand 枚举** — 添加新的命令变体
3. **更新 ParseCommand** — 添加新命令的解析逻辑
4. **实现分发函数** — 创建 `Dispatch<CommandName>` 函数，委托给目标模块
5. **更新 PrintHelp** — 添加新命令的帮助文本
6. **补充测试** — 在 `docs/cli/tests/` 下添加 focused gate

### 6.2 子命令设计原则

- **单一职责**：每个子命令只做一件事，不组合多个操作
- **委托优先**：cli 只做解析和分发，业务逻辑放在 runtime/server/tools
- **退出码一致**：成功返回 0，用法错误返回 1，运行时错误返回 2
- **帮助友好**：每个子命令都应有 `--help` 支持

### 6.3 参数解析规范

- 使用标准 `ParamStr` / `ParamCount` 获取参数
- 位置参数（如文件路径）按顺序解析
- 选项参数（如 `--stdio`）使用前缀匹配
- 不引入外部参数解析库，保持轻量

### 6.4 测试要求

- 每个子命令至少一个 focused gate（解析正确性 + 退出码）
- 边界情况：空参数、未知子命令、缺失必需参数
- 测试与覆盖对照见 [tests/focused-gate.md](tests/focused-gate.md)

### 6.5 通用开发约定

- 任何改动前必须先读 `CONTRACT.md`
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 核心能力若在 `nextpas.core` 更合适，必须反哺
- cli 层不缓存状态，每次调用都是无状态的

### 6.6 反馈循环

如果 cli 实现中发现通用能力缺失（如新的参数解析模式、终端输出格式化），应评估是否该能力适合放在 `nextpas.core`，并按反哺机制提交。

## 7. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、核心函数、开发契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 模块位置、数据流、邻层交界、无状态说明、不变量 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误 / 不变量 / 依赖门测试与覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面、**D1–D28**（含 D22/D23 CLI）、文档契约 |
| [../module-registry.md](../module-registry.md) | 模块 owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |
| [../runtime/README.md](../runtime/README.md) | Analyze 分发目标 |
| [../server/README.md](../server/README.md) | ServerLsp 分发目标 |

---

本文件作为 cli 层导航。后续所有模块契约都必须与此对齐。
