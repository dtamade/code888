# cli CONTRACT.md

> code888/cli — CLI 入口契约（Phase 0）
> 决策 **D18 / D19 / D21 / D22 / D23**；只解析与分发，无业务逻辑。
> 用户可见命令/全局选项的机器生成快照见 [`REFERENCE.md`](./REFERENCE.md)
> （`scripts/gen-cli-docs.py`，`make check-cli-docs` 零漂移门）。

## 1. 模块职责

将 `argv` 解析为 `CliCommand`（及参数），分发到 runtime / server 或直接输出（version/help）。
**禁止**：直连 git、Session 写消息轨、直连 HTTP/LLM；`fs/path/console`
仅用于 config 发现只读、doctor 存在性只读与文本输出。

## 2. 公开类型

实现（`code888.cli.pas`）中会话旗标**也占** `TCliCommand` 枚举值（早期契约写「不占枚举值」，与代码不符，以此处为准）。全量 **50** 项（P02 `ccSessionDelete/ccSessionGc` + A01/A04 增量后），与 `src/code888.cli.base.pas` + `README.md` §2.1 + `ARCHITECTURE.md` §3 同序同成员：

```pascal
type TCliCommand = (
  ccNone, ccVersion, ccTui, ccHelp, // version / help / tui（M13 S23：LaunchTui 真终端）
  ccAnalyze,                        // code888 analyze …
  ccServerLsp, ccServerDaemon,      // code888 server lsp / daemon
  ccServerSchema,                   // code888 server schema
  ccDaemonStatus,                   // code888 daemon status
  ccResume, ccContinue, ccSessionId,// 会话选择旗标（D23），解析后进入 TCliSessionMode
  ccDoctor,                         // code888 doctor
  ccUsage,                          // code888 usage（A05）
  ccCompletion,                     // code888 completion
  ccSessionList, ccSessionState,    // code888 session list / state
  ccSessionRewind, ccSessionRecover, ccSessionReplay, ccSessionVerify,
  ccSessionMigrate,                 // code888 session migrate（LR-44）
  ccSessionDelete,                  // code888 session delete（P02）
  ccSessionFork,                    // code888 session fork（0.3.0）
  ccSessionUndo,                    // code888 session undo（R189：最后 turn 文件回滚）
  ccSessionGc,                      // code888 session gc（P02）
  ccExport,                         // code888 export
  ccWorktreeList, ccWorktreeCreate,  // code888 worktree list / create
  ccWorktreeRemove, ccWorktreeApply, // code888 worktree remove / apply
  ccPermissionRules,                // code888 permission rules
  ccPermissionExplain,              // code888 permission explain（F01）
  ccBreakpointSet, ccBreakpointClear, // code888 breakpoint set / clear（P3-bpcli）
  ccBreakpointList, ccBreakpointDecide, // code888 breakpoint list / decide（P3-bpcli）
  ccJobsList, // code888 jobs list（P2-9）
  ccTurnCancel, // code888 turn cancel（P2-40：幂等广播）
  ccMcpList, ccMcpStatus, // code888 mcp list / status（T-24 / MC5）
  ccConfig, // code888 config schema / migrate（LR-44）
  ccErrors, // code888 errors list（LR-45 稳定错误目录）
  ccWorkflowList, ccWorkflowRun, // code888 workflow list / run（T-31）
  ccWorkflowStatus, // code888 workflow status（T-31：只读）
  ccUnknown
);

type TCliSessionMode = (           // 会话选择主模式（互斥，D23）
  csmNone,                          // 未给旗标：新建随机 session-id
  csmContinue,                      // -c：FindRecent + Load
  csmResume,                        // -r id：仅已存在
  csmSessionId                      // -s id：有则载，无则建
);
```

会话旗标是**全局选项**（D23），可与子命令组合；解析后经 `TCliSessionMode` 注入启动路径，`version`/`help` 忽略。

## 3. 核心函数

```pascal
function RunCli(args: array of string): Integer;
  // 返回进程退出码：0 成功；1 用法错误；2 运行时/未实现/执行失败
procedure PrintHelp;
```

## 4. Phase 1 最小可运行集（D22）

| 能力 | Phase 1 要求 |
|------|----------------|
| `code888 version` | **必达**：打印版本，退出 0 |
| `code888 --help` / 无参 | **必达**：帮助文本，退出 0（或无参打印帮助，与实现一致但须文档化） |
| `code888 analyze <prompt…>` | **真跑（M11）**：`<prompt…>` 空格拼接；无参数 → **1**；拼装后空/全空白 → **1**（B184：B162 显式空同族，此前 `analyze ''` 跑完整 turn 烧模型调用）；精确单例 `--help`/`-h` → 打印帮助 → **0**（B181：此前当 prompt 跑 turn 烧模型调用；各命令 `--help` 要么拒绝要么直达 help，analyze 是最后 holdout；多词照旧跑 turn）；精确单例 `--version`/`-V` → 打印版本 → **0**（B182：B181 同卵双生，输出复用 `Code888VersionLine` 同源）；绑定固定 session `cli-analyze`（OpenOrCreateSession；B178：`-s/-r/-c` 组合时按 SessMode 消解——`-s` 有则载无则建、`-r` 仅载（不存在 → **1**）、`-c` 续最近（无 → **1**），口径与裸旗标分支同源；此前组合被静默吞掉，turn 全进 cli-analyze）→ provider 注册表解析（空表 `EnsureFakeRegistered` 兜底，零网络）→ `RunTurnText` → **`--format plain|json|jsonl`**（缺省 plain = 打印末条 assistant 文本；json/jsonl = 事件流，复用 protocol 编解码，**M11 深化**）→ **0**；`ERuntimeError` → **1**；session corrupt → **2**；建会话 IO 失败（home 不可写等）→ **2**（B168 fail-closed，无 backtrace）；turn 内会话持久 IO 失败（`RecordExecContext`/`SaveMeta`、`RunTurnText`/`AppendEvent`）→ **2**（B171 fail-closed，无 backtrace）；`--tools`（任意位置）装配 `RegisterPhase3Tools` + `SetTools(ListToolSpecs)` + `SetPermissionContext(DefaultPermissionContext)`（exec 保持 Phase 3 拒绝桩）；**`--allow/--deny <class…>`**（M11 深化：映射 PermissionClass；空 = 全拒不变）；**`--output-last-message`**（B177：解析即剥离，纯兼容——plain 缺省本就只打末条，零行为差；K82 不发明语义）；**`--provider <name>`**（B186：命名装配，未知名/缺 key → **1**，此前旗标文本拼进 prompt 喂模型；缺值/重复/域外 → **1**，`--profile`/`--format` 同族）；**`--model <name>`/`--effort low|medium|high`**（T-23：解析即归一/校验，坏值/缺值/重复/域外 → **1** 并给可用清单；生效值记入会话 meta，json/jsonl 回显 `model`）；外域旗标（B180：`--out`/`--addr`/`--port`/`--uds`/`--ref`/`--materializer`/`--mode`/`--stdio` 各有所属命令，进 analyze → **1**；此前未被全局提取的前七个原样拼进 prompt 喂模型，`--stdio` 被提取后静默丢弃；精确词面匹配，合法含 `--` 的自然语言 prompt 不受影响）；**L2-A RPC 切流**：bare + plain 且 daemon 可达 → 经 UDS 走 daemon turn（同连接先 `state/get` 单快照形暖加载触发 daemon 侧磁盘真相载入——server 会话内存逐连接隔离，跨连接暖加载无效——再同连接 `turn/run`，成功只打 assistant 文本 → **0**；CLI 侧不 `Record*` 写本地，真相归 daemon；
  举证用分家隔离（daemon 家确切 4 条 + CLI 家确切仍 2 条零回写，见 codeServer888 §12-L2 D3c）；socket 缺席/不可达/未知会话 → 静默回退本地同口径同码；连上后硬错（shed/auth/internal/超时无响应/坏帧/渲染失败）→ **2** 不回退（`AnalyzeTurnErrToExit` 单源，缺席认 `-32602`/文案 → **1**）；`--local` 在场恒本地永不拨 daemon；json/jsonl、`--tools`/`--allow`/`--deny`/`--profile`/`--sandbox`/`--provider`/显式 `--config` 在场走本地（旗是本地装配意图，daemon 方法无参，B176 同族） |
| `code888 server lsp …` | **真跑（M12 S2）**：`--stdio` → `RunLspStdioServer`（LSP initialize/initialized/shutdown/exit + `code888/*` 扩展经 AgentServer）；无 `--stdio` → 退出 **1**（提示需 --stdio）；`--tools`（任意位置）开工具面 S5（刀 13：`SetToolsEnabled` + 档位同源权限上下文，config 信任档位 warning 仅在 `--tools` 时打） |
| `code888 server daemon …` | **真跑（M12 S11）**：TCP JSON-RPC daemon；`--addr 127.0.0.1`（缺省）/ `--port N`（缺省 0 系统分配；B183：显式 `--port 0` ≡ 缺省，B174 explicit==default 放行先例，同 parser 显式缺省 `--addr` 照放）/ `--uds <path>`（UDS 控制面，S15）；`--tools` 开工具面（刀 13，同 lsp 语义）；无效 flag/port → 退出 **1**；重复 `--addr`/`--port`/`--uds` → **1**，显式空 `--addr`/`--uds` → **1**（B164 strict，对齐 B161–B163 `--profile` 先例；纯解析 `ParseServerDaemonOptions` 直测）；`--uds` 与 `--addr`/`--port` 同传 → **1**（B167：UDS 分支恒胜，addr/port 静默变死旗标）；**F-H（G9）启动快照行**：启动门全过后打一行 `code888 daemon: limits …`（与 doctor 第 6 行同源同字面，`ExecLimitsRowDetail` 单源，`BuildDaemonLimitsSnapshotLine` 纯面，门测钉住去前缀逐字一致） |
| `code888 server schema …` | **真跑（M12 后置刀）**：静态 JSON Schema 输出（`code888.server.schema` + cli `server schema [--out file]`）；无效 flag → **1**；重复 `--out`/显式空 `--out` → **1**（B163 strict，对齐 B161/B162 `--profile` 先例）；`--out` 落盘失败 → **2**（B165 fail-closed，无 backtrace） |
| `code888 config schema` | **真跑（LR-41）**：`BuildCliConfigSchema` 的机器可读出口（键/类型/边界/枚举/互斥/显式缺省）；`--format plain|json`；`jsonl`/多余参数 → **1**；输出与 `docs/config/KEYS.md` 同源（`make check-config-docs`）。 |
| `code888 config migrate [--path <f>] [--dry-run\|--write]` | **真跑（LR-44）**：缺失 `schema_version` 时补 1；默认 dry-run，`--write` 先写 `<f>.bak` 0600 再写回；文件缺失/读写失败 → **2**；坏 TOML → **3**；`--write` 与 `--dry-run` 互斥 → **1**；未知键计数不擅自删除。 |
| `code888 session migrate --session <id> [--write]` | **真跑（LR-44）**：旧档 meta 补 `session_format=1`（`FlushPersist` 单源重写）；未来格式拒绝 → **2**；缺 `--session`/未知选项 → **1**；会话不存在 → **1**；`--format plain\|json`。 |
| `code888 session fork <id> [--title <t>] [--message <msg-id>]` | **真跑（0.3.0）**：缺 id/多 id/未知选项/选项缺值 → **1**；非法/未知 id → **1**；源会话无消息且未指定 `--message` → **1**；成功打印 `forked <src> -> <new>` → **0**，新会话可直接 `-r` 接续。省略 `--message` 时以末条消息为分支点（整会另起一支）；`--title` 省略由 `ForkSessionEx` 生成默认标题。TUI 早已支持节点 fork（`session.nodemodal`），本入口补齐 CLI 侧同一能力。 |
| `code888 session delete <id> --yes` | **真跑（P02）**：缺 id/多 id/未知选项/重复 `--yes` → **1**；缺 `--yes` → **1**（零改动）；非法/未知 id → **1**；跨 workspace 按 id 删除，活跃 `.session.lock` 租约持有者 → **2**（零改动）；成功原子删目录（含 checkpoints）+ 索引清理 + 0600 审计，打印 `deleted <id> (<bytes> bytes)` → **0**；仅 `--format plain`（其它 → **1**）。 |
| `code888 session gc [--dry-run] [--older-than D] [--max-size S] [--yes]` | **真跑（P02）**：无策略/未知选项/坏时长或容量/重复旗标 → **1**；非 `--dry-run` 缺 `--yes` → **1**（零改动）；`--dry-run` 打印 `would delete …`/汇总且零写盘零审计 → **0**；`--older-than` 用 `updated_at` 年龄（`s/m/h/d/w`，`>=` 命中），`--max-size` 从最旧删到上限（`k/m/g`，1k=1024）；活跃租约与未知年龄永不删，上限不可达打印 warning；执行输出 `gc: deleted=…`，部分失败 → **2**；仅 `--format plain`。 |
| `code888 errors list` | **真跑（LR-45）**：稳定错误目录（code/scope/retryable/JSON-RPC/HTTP/message/action）；`--format plain\|json`；缺子命令/多余参数/jsonl → **1**；与 `docs/errors.md` 同源（`make check-error-catalog`）。 |
| `code888 models [--provider <name>] [--format plain\|json]` | **真跑（A03a）**：builtin catalog schema v1（10 注册名→7 canonical 族；provider/model/context/max output/efforts/capabilities/USD price/source/default）；`--provider` 走族别名（claude→anthropic、openai→openai_compat、openai_responses 独立），未知 provider → **1**；未知模型仍透传（catalog 不做路由门，LR-61）；`--format plain` 为 TAB 表头+行，`json` 为 schema v1；`jsonl`/多余位置参数/重复 `--provider` → **1**。 |
| `code888 init [--provider <name>] [--non-interactive] [--force] [--offline] [--skip-smoke]` | **真跑（A04）**：首启向导纯状态机（已有 config 且无 `--force` → **0** 不覆盖；TTY 缺失且非 `--non-interactive` → **2**；真 provider 离线 → **2** 具名 actionable）；交互选 provider/model/profile，真 provider 走 A01 隐藏输入/`--api-key-stdin` 并写 keyring/0600；最小 config 先写 `.init.tmp`、schema 校验、fake smoke 通过后原子 rename；`--force` 先写 `config.toml.bak` 0600；`--format plain\|json`（json 跳过 smoke 保持单文档）；无 secret 输出。 |
| `code888 login [provider] [--api-key-stdin\|--device]` | **真跑（A01）**：provider 缺省取 `ConfiguredProviderName`（fake/replay 或未配置 → **1** 并要求显式 provider）；API key 只从 stdin 读（TTY raw 无回显；`--api-key-stdin` 供管道；argv 不含 secret）；`--device` 走 RFC 8628 device code（0.3 官方 provider 未开放，`CODE888_AUTH_*` 私有网关/测试 seam 开启），未声明能力 → **1**；keyring 不可用回退 0600 文件 + warning；成功 plain `logged in: <family> (<source>)` / `json` 单文档；secret 不进 stdout/stderr。 |
| `code888 logout [provider\|--all]` | **真跑（A01）**：删除本地 `provider:<family>` + `oauth:<family>`（keyring/文件）；缺 provider 且无 `--all` → **1**；`--format plain\|json`；失败逐项报错 → **2**；不触网。 |
| `code888 auth status [provider] [--format plain\|json]` | **真跑（A01）**：provider 省略 = 六族全列（anthropic/openai/gemini/grok/fake/replay）；输出 `provider/source/scopes/expires_at/healthy/detail`（source ∈ none/env/key_file/keyring/file/oauth/builtin）；`json` schema v1；未知 provider/未知旗标/多余位置参数 → **1**；不输出 key/token。 |
| `code888 auth migrate-keyring` | **真跑（A01）**：遍历 `~/.code888/secrets` 的 0600 文件，store 进 keyring 成功后才删文件；keyring unavailable → **2**；幂等（keyring-only 计 already_keyring）；`--format plain\|json`。 |
| `code888 tui [--uds <path> \| --addr <h> --port <p>]` | **真跑（M13 S23 + P2-15 跟随链路覆盖 + P2-30 TCP 臂）**：解析 `tui` → `ccTui` → UDS 臂 `LaunchTuiSock(ttGrokNight, Cfg, UdsSock)` / TCP 臂 `LaunchTuiTcp(ttGrokNight, Cfg, Addr, Port)`（装配 `code888.tui.launch`，真终端主循环，`/quit` 或 Ctrl+C 退出 0；旧 `LaunchTui` = Sock 臂空串薄转发；`--uds` 显式路径经 `TuiUdsResolveSock` 单源收敛，缺省恒走缺省决议；TCP 臂须双给，与 `--uds` 互斥）；`-r/-c/-s` 会话旗标仅解析不传递（ccTui 分支不接收 SessMode/SessId）；未知/重复/空值/位置参数/单给/互斥/非法端口/`--local` 一律用法错 **1**（`ParseTuiOptions` 五参纯面，strict 族）；无可用终端 → **2**（B170 fail-closed，无 backtrace） |
| `code888 usage [--session <id>] [--format plain\|json]` | **真跑（A05/A05c/A05d/A05e/A05g）**：只读会话事件 `usage_update` 汇总 input/output/total/cache-read/cache-write/reasoning/cost_nanos/cost_source/turns/unknown；A05c 追加 `budget_known/budget_remaining_tokens/budget_remaining_tools`；A05d/A05e 由会话 meta 持久限额/已用并恢复（resume 不重置）；A05g 追加 `budget_tokens_used/budget_tools_used/budget_tokens_limit/budget_tools_limit`，会话 budget 为主源（`remaining=limit-used`），meta 无持久限额的旧会话回落末条 `budget_updated` 快照（used+remaining 推 limit）；A05h 成本估算用 catalog 的 cache-read/cache-write 单价（0 价按 input 保守回退）；限额 0/缺键 → `budget_known=false` 且四字段为 0；`--session` 省略 = 当前 workspace 最近会话，无会话 → 零数值 + `unknown=true`；两次运行 JSON 逐字节相同；未知会话 → **1**；`--format jsonl`/未知旗 → **1**；零网络零落盘（只读装载不刷新 meta）。 |
| `code888 doctor` | **运维子命令（M11 深化 + L6 codeServer888 §5/§5b 生效值行 + M14-L6 F-H 启动快照同源 + L1-8 cost 灰显行）**：环境自检（构建 / 密钥存在性 / config 层链 + 第 6 行 `hub/exec limits` 生效值行：`hub.enabled/transport（auto 落定 wss）/heartbeat/backoff/exec_mem/exec_cpu/exec_cpu_quota/exec_oom`，nil/未配走缺省 `false/auto/15s/1,60/512MB/60s/0pct/0` 并标 `(defaults)`，越界 `Ok=False` 并标 `(invalid: …)`；只报不拦 + 第 8 行 `cost caps` 灰显行：`caps.Cost` 永 False=服务端计费不支持（hub 侧已定不做，本地换算指 tools `BillingToMicroCents`；行文 = version `CODE888_COST_CAPS_NOTE` 前缀 + `DoctorCostDetail` 本地示例锚点后缀（`local 1k/1k/0 = 2000mc` 确定性值，证换算面可达；费率键未立项前不臆造键）；`Ok=True` 非 `Severe` 只报不拦不抬退出码））；daemon 启动快照行与第 6 行同源（`ExecLimitsRowDetail` 单源，去前缀逐字一致，门测钉死）；`--format json` 同 analyze 复用（`jsonl` 无语义 → **1**，B166 fail-closed）；发现环境问题 → 退出 **4**（仅 `Severe` 行计入；第 6/8 行非 `Severe`，越界不抬退出码，daemon 启动门处 fail-closed 拦，退出 **3**）；**P2-164**：`--format json` 顶层追加 `terminal` 对象（env 面 + 终端诊断，`TuiTermDoctorToJson` 单源；物理 `items` 不动 = 向后兼容；plain 输出仍纯 env 自检）；A01 追加第 10 行 `provider auth`（`provider/source/healthy`，非 Severe） |
| `code888 completion` | **运维子命令（M11 深化）**：shell 补全脚本生成（bash/zsh）；不支持 shell → 退出 **5**；bash 词表 = 命令 + 会话旗标（含长形）+ 全部 `--` 选项（B191：`CompletionBashWords` 单源，`TestCliCompletionWords` 逐词钉住，新增旗标同步此表）；zsh = 首位置命令 spec + 选项 bare optspec（B192：命令/选项双单源 + 全文纯源 `CompletionZshText`，`TestCliCompletionZsh` 钉住） |
| `code888 worktree list` | **真跑（B154）**：`OpenWorktreeLifecycle(GetCwd)`（cwd 所在仓库；非仓库 → **1**）→ `ListWorktrees` → `id  path` 逐行 plain；`--format json/jsonl` 显式拒绝 → **1**（v1 仅 plain）；多余位置参数 → **1**（B173，B169 定长门收敛）；**B158**：树内启动经 `GitMainRoot` common-dir 归一主仓（注册表只在主仓一份） |
| `code888 worktree create <name> [--ref <ref>] [--materializer linked|copy|cow|auto]` | **真跑（B154）**：无名/未知选项/非法 materializer → **1**；`CreateWorktree` 成功打印 `created <id> <path>`（重名经 S6 碰撞解析落定，原样告知）→ **0**，失败打印 `TWorktreeOpFailed.Format` → **2**；坏 ref → **2**（B159 linked 预校验 `recVerifyRef`）；重复 `--ref`/`--materializer` → **1**（B161 strict，对齐 `--profile` 先例）；显式空 `--ref`/`--materializer` → **1**（B162 strict，与缺省 auto 区分，`ParseWorktreeMaterializer('')→auto` 仅限缺省路径） |
| `code888 worktree remove <id>` | **真跑（B154）**：缺 id → **1**；`FindWorktree` 未命中 → **1**（lifecycle 侧未知 id 幂等成功，不可直透）；成功打印 `removed <id>` → **0**，失败 → **2** |
| `code888 worktree apply <id> [--mode commits|patch|dirty|three_way]` | **真跑（B172）**：lifecycle 三件套补齐 CLI 面（动词对齐 codex `apply_patch`/opencode 迁移 apply 段命名；模式语义 D26 既定）。新鲜进程 active 为空 → `FindWorktree` 未命中 → **1**（齐 remove 口径）→ `BindWorktree` 从注册表恢复 active（失败 → **2**）→ `Apply`（缺省 `commits`，L1 为主；成功打印 `applied <id> <mode>` → **0**，失败打印 `TWorktreeOpFailed.Format` → **2**）；缺 id/多 id/未知选项/重复 `--mode`/缺值/显式空/坏词面 → **1**（B161–B164 strict 同族）；`dirty` 透传 lifecycle 诚实禁用失败 → **2**（CLI 不复制策略）；`--format json/jsonl` 显式拒绝 → **1**（v1 仅 plain，无第二消费者不预沉 json，K82） |
| `code888 permission rules` | **真跑（P2 刀 1 + M14 codeServer888 L2-4）**：无 override 旗且 UDS daemon 可达 → 取 daemon 生效档位（`code888/permission/rules` 无参只读，daemon 自身 config 单源）→ **0**；连上后远端硬错/渲染失败 → **2**（不回退）；socket 缺席/不可达 → 回退本地同源计算 → **0**；`--allow/--deny/--profile` 在场 → 走本地（旗是本地审计意图，daemon 方法无参；静默吞旗是 bug，B176 同族）；多余位置参数 → **1**（B169 定长门）；非 plain `--format` → **1**（B174）；`-r/-c/-s` → **1**（B179 会话旗标域外）；零会话依赖（无 HOME 写） |
| `code888 permission explain --tool <name> [--class C] [--input S] [--mode M]` | **真跑（F01）**：纯裁决解释，零执行零落盘；`--tool` 必需；`--class` 省略按工具名推断（Write/Edit→write、Read/Glob→read、Bash→exec、FetchUrl→net、Plan/Todo→meta、否则 pure）；`--input` 作为裁决主体（Write/Read 取 JSON `path`、Exec 取命令、Net 取 `url`）；`--mode` 覆盖配置模式；全局 `--profile`/`--allow`/`--deny` 参与；输出 `tool/class/mode/profile`、`allowed/need_confirm/trusted`、`source/rule`、`reason`；退出 0；缺 `--tool`/坏 class/未知旗/非 plain `--format`/`--sandbox` → **1**。 |
| `code888 breakpoint set\|clear\|list\|decide …` | **真跑（P3-bpcli + P2-19 名键同步，引擎 RPC-only，零本地状态）**：`set --session <id> --id <bid> --tool <name> [--input <json>] [--disabled]`（缺省启用，同 Id 覆盖；`--input` 缺席即 tool-name-only 名键，命中该 tool 全调用，server P2-18 `BreakpointServerKeyOf` 同形，params 文缺 input 键）/`clear --session <id> --id <bid>`（幂等）/`list --session <id>`（`id enabled\|disabled key` 逐行 plain）/`decide --session <id> --id <bid> (--approve\|--deny)`（逐次命中一决，首决 wins）；UDS 缺省（`DiscoverDefaultSockPath` + 本地 token，与 state 同路径），`--addr/--port` 双给走 TCP（须成对，落单 → **1**；P2-29 起 set/clear/list 亦同连接 load 预载，与 UDS 同形，decide 在飞语义仍直调）；成功打印 `ok`/列表行 → **0**；用法错（空 Rest、缺必需旗、互斥、域外旗、重复/空值/未知、`list` 带 `--id`）→ **1**（纯解析 `ParseBreakpointOptions` 直测，`--session` 等 strict 族）；不可达（socket 缺席/TCP 拒连）→ **2**，连上后远端硬错 → 缺席类 `-32602` 映 **1**（未知会话/无在飞命中/缺参同族）其余 → **2**（`BpErrToExit` 单源；忙态 `breakpoint-busy` 按文案重试，不回退本地）；非 plain `--format`/`-r/-c/-s`/`--tools`/`--local`/`--provider`/`--output-last-message`/`--allow` → **1**（B174/B176/B179 同族）；全局 `--deny <class>` 与 `decide --deny` 开关同形 → `ArgsHaveBreakpointCommand` 预判消解（断点调用下直通子命令解析，strict M11 路径零变；实现前 `decide --deny` 被 M11 吞作缺类值 → **1** 到不了 RPC）；补全词表含 `breakpoint` + `--id/--tool/--input/--disabled/--approve`（`--deny` 已在 M11 词内），zsh spec 钉住 |
| `code888 jobs list --session <id>` | **真跑（P2-9，引擎 RPC-only，零本地状态）**：`list --session <id>`（`id state beat recorded` 四列逐行 plain，行序 = server 快照序原样透出；空表即空输出 → **0**）；UDS 缺省（`DiscoverDefaultSockPath` + 本地 token，与 breakpoint/state 同路径），`--addr/--port` 双给走 TCP（须成对，落单 → **1**；P2-29 起亦同连接 load 预载，与 UDS 同形）；成功打印列表行 → **0**；用法错（空 Rest、缺 `--session`、域外旗 `--id/--tool/--input/--disabled/--approve/--deny`、重复/空值/未知、裸词/坏子式）→ **1**（旗标集复用 `ParseBreakpointOptions('list')` 同 strict 族）；不可达（socket 缺席/TCP 拒连）→ **2**，连上后远端硬错 → 缺席类 `-32602` 映 **1**（未知会话同族）其余 → **2**（`BpErrToExit` 直用同族同码；不回退本地）；非 plain `--format`/`-r/-c/-s`/`--tools`/`--local`/`--provider`/`--output-last-message`/`--allow` → **1**（B174/B176/B179 同族）；list 无 `--deny/--approve` 开关，与 M11 无同形歧义，不需 `ArgsHave*` 预判；补全词表含 `jobs`（选项无新增，zsh spec 钉住） |
| `code888 bg list\|start\|logs\|attach\|stop\|rm\|respawn\|send` | **真跑（R01，daemon RPC-only）**：`start --session <id> --text <prompt> [--root <path>]` 立即返回 `jobId`/`state=running`；`list` 列 `jobId state sessionId frames startedAt`；`logs` 按 `--after` cursor 回放原始 JSON-RPC 帧；`attach` 隐含 `--follow`（100ms 轮询至终态）；`stop` 幂等 cancel；`rm` 仅终态（运行中 → **1**）；`respawn` 同 session/prompt 起新 job；`send` 在终态 job 上起下一 turn；`running/completed/failed/cancelled/interrupted`；无 daemon → **2**；用法/未知 job/运行中 rm → **1**；详见 [`BG.md`](./BG.md) |
| `code888 acp` | **真跑（I01a，stdio v1）**：newline JSON-RPC v1 `initialize` → `session/new`（真实 session/runtime + phase3 工具表）→ `session/prompt`（assistant `session/update` text 逐帧流式，随后 `stopReason=end_turn|cancelled|refusal`；prompt/load/resume 共用单 worker，最多128未结算任务；单帧最多4 MiB（不含LF、CR计入），未完成请求共用16 MiB原始帧额度并在终响应写完后归还；每次JSON解析的allocator请求预算为64 MiB，资源拒绝返回-32000且id为null；超帧stderr诊断并以2退出，累计额度超限返回-32000；读循环保持响应）→ `session/request_permission`（工具确认反向请求：allow_once/allow_always/reject_once/超时/取消，按 session id 隔离）→ `session/cancel`（notification 无响应，取消当时已接收的目标回合及其权限等待；空闲/他会话 cancel 不影响，新prompt独立取消信号）→ `session/load`（内部两遍固定语义快照，整段配额预检后按有界批次回放，预算/内容失败零帧且 fresh owner 不注册；整段/批次上限单源见 ACP 契约）/`session/resume`（跨进程磁盘恢复、静默附着；两者目标在飞/排队时 -32000）→ `$/cancel_request`（notification按带类型requestId定向取消，load/resume -32800、prompt cancelled；请求身份及EOF计数保留至终响应写完；fresh owner在全部发送及完成裁决后发布）→ `session/close`（空闲卸载、保留历史；该 session 在飞或排队时 -32000，未知/重复幂等）→ `session/delete`（显式删除；active/queued -32000、未知/重复幂等；关闭 ACP owner 后复用 session facade 删除目录、租约检查与索引清理，并记现有审计；错误码与活动租约拒绝见 [`../ide/ACP.md`](../ide/ACP.md)）→ `tool_call`/`tool_call_update`（runtime tool_use/tool_result 单源映射，pending→completed/failed）；EOF 2 秒自然排空后关闭准入/取消，10 秒后仍在飞输出诊断并持续 join，全部响应写完后释放所有者（无硬退出时限）；坏 JSON -32700、未知方法 -32601、缺参 -32602、host 失败 -32603；真实 Zed 1.32 握手/审批/写盘证据见 [`../ide/ACP.md`](../ide/ACP.md)；已应用文件diff使用当次owned事实（含部分失败已完成操作），未知/超帽明确降级；真实 Zed 1.32 跨进程 `session/load` 文本和工具历史可见恢复已由 R31 验收，见 [`../ide/ACP.md`](../ide/ACP.md) |

| `code888 turn cancel --session <id>` | **真跑（P2-40，引擎 RPC-only，零本地状态）**：`cancel --session <id>`（幂等广播：在飞打断 + 排队挂起 + 归因留痕，daemon `HandleTurnCancel` L3/T3 双路径；成功打印 `cancelled` → **0**）；UDS 缺省（`DiscoverDefaultSockPath` + 本地 token，与 jobs/breakpoint 同路径），`--addr/--port` 双给走 TCP（须成对，落单 → **1**；UDS/TCP 双臂经预载直调组同连接 auth → load → cancel——cancel 幂等可预载，与 decide/approve 仲裁禁预载不同，见 server CONTRACT §9.16）；用法错（空 Rest、缺 `--session`、域外旗 `--id/--tool/--input/--disabled/--approve/--deny`、重复/空值/未知、裸词/坏子式）→ **1**（旗标集复用 `ParseBreakpointOptions('list')` 同 strict 族，cancel 无 `--id` 开关）；不可达（socket 缺席/TCP 拒连）→ **2**，连上后远端硬错 → 缺席类 `-32602` 映 **1**（未知会话同族）其余 → **2**（`BpErrToExit` 直用；不回退本地）；非 plain `--format`/`-r/-c/-s`/`--tools`/`--local`/`--provider`/`--output-last-message`/`--allow` → **1**（同 jobs 族）；补全词表含 `turn`（选项无新增，zsh spec 钉住） |
| `code888 workflow list` | **真跑（T-31）**：扫描 `<cwd>/.code888/workflows/*.json`，按 name 升序输出 `name phases=N path` plain（json 信封 `{"name","phases","path","valid","error"}`）；坏 JSON/缺名/超帽/空 phases 打 `! <file> invalid: <原因>` 仍 → **0**（发现面不因单文件坏而失败）；位置参数/`--file`/`--session`/未知选项/重复 → **1**；`--format jsonl` → **1**（仅 plain\|json）；无目录/空目录 → `no workflows` → **0** |
| `code888 workflow run <name> [--file <path>] [--session <id>] [--provider <p>]` | **真跑（T-31）**：`workflow.enabled=false` → 具名 **1**（零会话/provider/事件副作用）；规格先校验（`workflow.max_steps` >0 为 phase 绝对上限，0 = 不额外限步，引擎硬顶 64；超生效上限 fail-fast **1**，绝不截断）；一个 phase = 一次 `TRuntime.RunTurnText`，journal 落 `EK_WORKFLOW_JOURNAL`；缺省会话 `workflow-<name>`，`--session` 覆盖，`--file` 逃生口（name 仍取规格内 `name`）；成功打印 `workflow <name> finished steps=N` → **0**，phase 失败 → **1**（`error=` 具名）；坏规格/穿越名/未知开关 → **1**；会话 IO/损坏 → **2**；`--format jsonl` → **1**；`--provider` 是唯一允许的装配旗（缺值/重复/未知 → **1**） |
| `code888 workflow status [<name>] [--session <id>]` | **真跑（T-31，只读）**：从会话事件轨推导最近一次 run 状态（`WorkflowStatusForSessionNamed`；name 过滤；终态事件自带 name/steps 可窗口外自证）；无会话/无事件 → `no workflow runs`（带 name 且无记录 → `workflow <name> not run`）→ **0**，**不建会话**；name 与 `--session` 同给 → **1**（歧义）；位置参数 >1/未知选项 → **1**；`--format json` 输出 `{"name","state","steps","phases","error"}`；jsonl → **1** |
| `code888 session list` | **真跑（M14 codeServer888 L2）**：UDS daemon 可达 → `state/get` 列表形经 `server.udsrpc` 通道取 superset 行（plain `id status display_title` 三段；`--format json` 信封带 `"source":"daemon"`，无 `provider_name`）→ **0**；连上后远端硬错 → **2**（不回退）；socket 缺席/不可达 → 回退 D19 当前 workspace-key 本地直读（plain `provider=` 列；json `provider_name` 键，见 §7.5）→ **0**；多余位置参数/`--format jsonl` → **1** |
| `code888 session state --session <id>` | **真跑（M14 codeServer888 L2-3）**：UDS daemon 可达 → `state/get` 单快照形经通道取快照 Doc（plain `id state msgs=N events=N`；`--format json` 信封 `{"snapshot":…,"source":"daemon"}`）→ **0**；缺席 id（远端 `-32602 unknown session`）→ **1**；其余远端硬错/渲染失败 → **2**（不回退）；socket 缺席/不可达 → 回退跨 workspace-key 全枚举本地直读（json 信封 `"source":"local"`；未知 id → **1**，损坏/不可读 → **2**）；缺 `--session`/位置参数误用/`--format jsonl` → **1** |
| `code888 session rewind --session <id> --to <n>` | **真跑（T-32）**：`--to <n>` = 保留前 n 个 user turn（0 = 丢弃全部 turn）；内部换算既有 `RollbackTurns` 的「丢末尾 N」，先落 pre-rollback 点再追加 `checkpoint_rolled_back`（`drop_messages/kept/fs_restored/git_restored`），`events.jsonl` 历史行不改写；成功 plain `rewound <id> to turn <n>: dropped=… kept=… checkpoint=… fs_restored=0 git_restored=0`，`--format json` 信封 `{"session","to_turn","dropped","kept","checkpoint_id","fs_restored","git_restored"}` → **0**；缺 `--session`/`--to`、`--to` 非负整数、越界、`n` 等于当前 user turn 数（无可回滚）、未知会话、`--format jsonl` → **1**；会话损坏/回滚失败 → **2**；重复/显式空旗标 → **1** |
| `code888 session recover --session <id> [--retry <turn> \| --abandon <turn>]` | **真跑（T-32 运行层 journal）**：缺省列出 kill -9 后未收尾 turn（plain `tN messages=… latest=… prompt_cut=… prompt=…`，`--format json` 信封 `{"session","unfinished":[…]}`；无 → `no unfinished turns: <id>`）→ **0**；`--abandon <turn>` 追加 `turn_abandoned`（幂等，二次 → **1**）；`--retry <turn>` 仅限 journal 末条 intent（否则 **1** 提示先 rewind）、截断 prompt 拒跑（**1**）；先落 `turn_resumed` + `DropResumePartial` 折叠残留消息，再以独立子进程 `code888 --local -r <id> analyze <prompt>` 重跑并回传其退出码；用法/未知会话/无此 turn/门禁拒绝 → **1**；会话损坏/journal 读写失败 → **2**；`--format jsonl` → **1**；`--retry`/`--abandon` 互斥 |
| `code888 export --session <id> [--out file] [--sanitize\|--raw] [--share-link]` | **真跑（M14 codeServer888 L2-2）**：UDS daemon 可达 → `session/export` 经通道取导出 Doc（stdout 或 `--out` 落盘）→ **0**；缺席 → **1**，损坏/落盘失败 → **2**，分享门拒绝（`destination:link` 文案含 `refused`）→ **3**（连上后硬错不回退）；socket 缺席/不可达 → 本地直读同口径同码；用法错误（缺 `--session`、重复/空值、未知旗标、`--sanitize` 与 `--raw` 同传）/非 plain `--format` → **1**；重复 `--sanitize`/`--raw`/`--share-link` → **1**（R703 strict，`CliDuplicateText` 同词） |
| `code888 session replay <id> [--list] [--turn <assistantId>] [--verify] [--all] [--against-session]` | **确定性重放（R906/R907）**：只读本地 `<PersistDir>/.replay/`，零网络。`--list` 列已录 turn（plain 逐行 `seq=… turn=… site=… deltas=… bytes=… truncated=…`，`--format json` 信封 `{"session","recordings":[…]}`）→ **0**；缺省/`--verify` 重折记录中的原始模型流并与记录时消息 JSON **逐字节**比对，成功 `ok turn=… deltas=…` → **0**，不一致 `mismatch at byte …` → **1**；`--all` 逐条校验全部记录（不早停；成功 `ok turns=N`，任一失败逐条报告，退出码取首条失败；`--format json` 信封 `{"ok","session","turns","results":[…]}`）；`--against-session` 追加与会话真源对账（`events.jsonl` 折叠出的同 id 消息，不等 → `durable_mismatch at byte …`、已被 rewind 移除 → `not_in_track:<id>`）；`--turn` 选条（缺省最近一条）；`--list` 与 `--verify` 互斥，`--all` 与 `--turn`/`--list` 互斥（**1**）；会话/记录缺席 **1**；会话损坏或记录损坏（CRC/头/体/截断）**2**；`--format jsonl` → **1**；诚实边界：只证「流 → 消息」折叠确定，不重放工具副作用 |
| `code888 session verify --session <id> [--repair-plan\|--apply]` | **会话完整性体检 / 显式修复（R910/R912/R913）**：只读五面（events 真源 / meta 缓存 / events.idx 旁车 / 飞行记录 / 运行 journal）。plain 首行 `session <id> ok=… events=… messages=… errors=… warnings=…`，后续逐行 `info\|warn\|error <face> <code>: <detail>` + journal 计数行；`--format json` 信封 `{ok,session,dir,events,messages,counts,journal,findings}`。坏事件行 / LoadSession 失败 / 飞行记录坏头 / journal 坏行哈希失效或 seq 空洞 → **error 且退出 2**；meta 漂移、坏旁车、torn tail、truncated 记录 → **warn 但退出 0**；用法/会话不存在 → **1**；`jsonl` → **1**。**R912** 全路径零写（经 `LoadSessionReadOnly`）。**R913 修复旗标**：`--repair-plan` = dry-run（零写，输出 `repair <face> <code> applied=FALSE: …` + `dry-run only`）、`--apply` = 显式写（先 `<file>.corrupt` 备份，`applied=TRUE`）；两者互斥、重复即 **1**（`mutually exclusive` / `duplicate`）；修复 json 信封 `{ok,session,applied,error,actions[]}`。仅可证明安全两类：无尾换行半写尾行（截断半写字节、写回可解析前缀）、坏/stale 派生 `events.idx`（删除待重建）。真源中段坏行 / 真源缺失 / 前缀不可解析 / 备份已存在 / 写失败 → 修复模式 **退出 2** 并具名 `repair refused`；不自动修 meta/journal/flightrec。**R914 第六面**：`--format json` 增 `tool_ledger` 块（`exists/intents/commits/committed/in_flight/orphan_commit/bad_*/duplicate`），plain 增 `info tool_ledger …` 行；**in-flight 未决**（有 intent 无 commit，即工具可能已执行、结果未进事件轨）→ **warn 但退出 0**，逐条打印 `warn tool_ledger unresolved_call call=… tool=… params_hash=… (side-effect state UNDECIDED; reconcile manually)`，绝不自动重放/不谎报已提交；台账坏档（bad/orphan/duplicate）→ **error 且退出 2**。缺席（R914 前会话）→ info。不声称 exactly-once 副作用。**R916**：`session recover --retry` 对该 turn 的 in-flight 项落 `supersede`（显式重跑留痕）；json 增 `tool_ledger.superseded`，plain 增 `info tool_ledger superseded: … side-effect state is still UNKNOWN`；supersede 把 active `in_flight` 清零但**不冒充 commit**（`committed` 不变、不报「已执行」），`warnings` 归零。**R917**：`counts.errors/warnings/infos` 与 `findings[]` 严格同源（逐条 `unresolved_call` 也在 findings 里），不再出现「计数有 warn、数组无 finding」。**R921 修复模式 json 单文档 + ok 同源**：`--format json` 与 `--repair-plan`/`--apply` 组合时 stdout **只输出一个修复信封** `{ok,session,applied,error?,actions[]}`，不再串行打印体检报告 + 修复信封两个对象（旧行为 `json.load` 报 `Extra data`）；非修复模式 json 仍是单个完整报告，plain 两模式均保留完整报告 + 修复行。修复信封 `ok` 与退出码由同一 `RepairOk` 驱动（旧实现「`ok:=(AErr='')` / 报告 `ok` / 退出码按 `R2.Ok`」三套判据会在「apply 成功但复跑体检不 ok」时信封 `ok=true` 却退出 2）；拒修 `ok=false` + rc=2 + 具名 `error`。`check_cli_contract.py` 加真机会话单文档/结构/ok-rc 同源断言（健康 plan/apply + 中段坏行拒修），旧行为必红。**R922 修复资格/六面同源**：修复资格只由 owner 层 `EventSourceHasUnrepairable` 依真源逐行判定，非真源 error（flightrec 坏头 / journal 坏行 / tool_ledger 未决）不再被写成 `event source has unrepairable findings` 过度拒修；`--apply` 后 `R2` 经 `BuildVerifyReport` 六面重算（含 CLI 追加面），`ok`+rc 表会话整体健康、`applied/actions[].applied` 表本次动作，二者不互相冒充（真源真坏仍具名拒修退出 2）。**R926 飞行记录 body 深检**：头健康时逐条 `FlightRecProbe` 验 body CRC + JSON + deltas；坏 body → **error** `flightrec bad_payload`（detail 带 `crc_mismatch`/`bad_payload`/`bad_delta:*`）+ **退出 2**，不再只报 `headers_ok` 假阴性；truncated 仍 warn。**R928 语义对账**：probe 还折叠 deltas 并与录制 `expected` 逐字节比对；`fold_failed:*` / `expected_mismatch at byte N` 同落 `flightrec bad_payload` error + 退出 2（与 `session replay` 同判据）。**R930 真源对账**：probe 再与 `events.jsonl` 折叠的同 id 消息逐字节比对；内容不同 → **error** `flightrec durable_mismatch`（detail `turn=<id> reason=durable_mismatch at byte N`，退出 2）；录制不在当前消息窗（rewind/compaction 派生残留）→ **warn** `flightrec not_in_track`（`ok` 不变，抑制 `headers_ok`）；`replay --against-session` 仍对 not_in_track 退出 1（严格 CI 面）。 |
| `--format` 承诺域（B174） | `--format plain|json|jsonl` 只承诺 **analyze（全档）/doctor·models·init·login·logout·auth·session list·session state·session rewind·session recover·session replay·session verify·mcp·workflow 三式（plain|json）/worktree（仅 plain）**；域外命令（version/tui/completion/server lsp·daemon·schema/permission rules/breakpoint 四式/jobs list/turn cancel/`-r`/`-c`/`-s`）带非 plain `--format` → **1**（B154/B166 同族：静默忽略是 bug；用法错误先于副作用，daemon 带被忽略旗标照常起服务是最锋利一腿）；显式 plain 与缺省无观测差，按 B154 口径放行；help 元命令不动；重复 `--format` → **1**（B175 strict-dup：last-wins 静默吞首值是 bug，`--profile`/`--config` 同款文案；Fmt 缺省 plain 故专用布尔守卫） |
| `--tools`/`--allow`/`--deny` 承诺域（B176） | permission 装配面（knife-7 `--profile`/`--sandbox` + B174 `--format` 同族）。`--allow`/`--deny` 消费点是 analyze + permission rules（P2 刀 1：rules 经 `BuildAnalyzePermissionContext` 同一单源优先）；`--output-last-message` 唯一消费点仍是 analyze（纯剥离，见 analyze 行）；`--tools` 只被 analyze + server lsp/daemon 消费；域外带旗 → **1**（静默忽略使用户以为权限覆写生效其实没有；最锋利一腿：daemon 带被忽略权限旗标照常起服务）；用法错误先于副作用，与 B174 门相邻。**P3-bpcli 例外**：`breakpoint decide` 的 `--deny` 是无值开关（与 M11 `--deny <class>` 同形），`ArgsHaveBreakpointCommand` 预判为断点调用时直通子命令解析，不走 M11 提取（非断点调用 strict 路径零变，`analyze --deny bogus` 仍报未知类 → **1**，不进 prompt 烧模型） |
| `--provider` 承诺域（B186） | 命名装配面（B176 同族）。消费点是 analyze、`workflow run` 与 `tui`；域外带旗 → **1**（静默忽略使用户以为指定模型生效其实跑 fake）；缺值/重复 → **1**（`--profile`/`--format` 同族）；显式空 → **1**（B187：空与缺省不可区分，B162 同族，专用布尔守卫）；用法错误先于副作用 |
| `--model`/`--effort` 承诺域（T-23） | 模型/强度选择面。消费点是 analyze 与 `tui`（analyze 装配后出站请求即带所选 model/effort；tui 作为缺省选择交给会话，之后 `/model` 可改）；域外带旗 → **1**；缺值/重复/显式空 → **1**（`--provider` 同族 strict）；`--effort` 仅接受 `low|medium|high`（大小写不敏感、归一为小写），非法值 → **1** 并给期望集合。`--model` 接受裸名或 `family/model`、`family:model` 限定形式；限定族与当前 provider 不符、裸名族前缀可推断但与当前 provider 不符、空串 → **1**，错误文本附当前族可用模型清单。三级来源：CLI > 会话 meta/`/model` > `provider.model/effort` config/env；`-r/-c/-s` 续跑继承 meta，CLI 显式值覆盖并回写 meta；`analyze --format json/jsonl` 回显生效 `model`。 |
| `--local` 承诺域（L2-A D1） | 本地直跑旗（B176 同族）。唯一消费点是 analyze（在场恒本地，永不拨 daemon；离线可用保留）；域外带旗 → **1**；重复 `--local` → **1**（B175 strict-dup 同族）；用法错误先于副作用 |
| 未知子命令 | 退出 **1** |
| 定长命令多余位置参数（version/tui/server lsp/doctor/session list/completion/permission rules 多余位） | 退出 **1**（B169 fail-closed：无位置参数语义的命令吞尾巴是 bug） |
| 会话旗标 `-c/-r/-s` | **真跑（M2/D23）**：`FindRecent`/`LoadSession`/`OpenOrCreateSession`；不存在 → **1**；损坏 → **2**；`-s`/analyze 建会话 IO 失败 → **2**（B168 fail-closed）；恢复报告行 `exec_context sandbox_profile=<p> sandbox_mode=<m> provider=<v>`（B189：三者全空静默；B188 记录的 provider 可见化；纯源 `ExecContextReportText` 直测） |

空壳编译须能链接到约定 unit path（`nextPas/core` 经 Makefile/配置，**不写死**家目录绝对路径）。

## 5. 退出码

| 码 | 含义 |
|----|------|
| 0 | 成功（version/help/已实现命令成功） |
| 1 | 用法/解析错误；**含 `--resume` 指定 id 不存在**（D23） |
| 2 | 运行时错误、桩未实现、执行失败、**会话文件损坏（SessionCorrupt）** |
| 3 | **配置错误**（`--config`/自动发现 TOML 加载、解析、schema 校验失败，M9 冻结） |
| 4 | doctor 自检发现环境问题（core 缺失 / 密钥缺失 / config 损坏） |
| 5 | completion 生成失败（shell 不支持） |

### 5.1 daemon 码直写收敛（P2-81，2026-10-11；§5 后追加，只增不改旧节）

> 范围：cli 叶 `BpErrToExit/IsUnknownSessionErr` 内 `-32602` 直写两处（具名常量在 server.rpc 已单源；cli 叶 `uses` 不扩、保持窄依赖是既有冻结口径，见 `IsUnknownSessionErr` 头注；门测数字码具名单源 P2-78/79 先例）。收敛：两处直写加 `= JSONRPC_INVALID_PARAMS，单源在 server.rpc` 行内注（零行为改，回归即门）。
> 对照：沿 server CONTRACT §9.22 结论（本刀只加注释不断言新语义，不另立对照）。

- **门测**：`test_phase1` 194/0/0（BpErrToExit/AnalyzeTurnErrToExit 腿零改）+ `test_agent` 137/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0。

### 5.2 phase1 码输入单源（P2-82，2026-10-11；§5.1 后追加，只增不改旧节）

> 范围：phase1 退出码分类腿数字码输入 12 处手写（BpErrToExit 四处 + AnalyzeTurnErrToExit 八处；具名常量在 server.rpc/relay 已单源，phase1 加双 uses 边——分类器归属 cli 叶，门测直驱既有用零层级新方向；`BpErrToExit(0)` 通道失败 `0` 为域外哨兵非码值不动；P2-78/79 门测数字码具名单源先例）。收敛：12 输入改具名常量值；wire 零变 + 钉住腿（改码即红）；回归即门。
> 对照：沿 server CONTRACT §9.22 结论（本刀只改门测输入字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 194/0/0（含改写码输入十二处）+ `test_agent` 137/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_loop` 85/0/0 + `test_tui_session` 226/0/0。

### 5.3 重复旗标前缀单源（P2-134，2026-10-12；§5.2 后追加，只增不改旧节）

> 范围：cli.parse 四处 `'duplicate ' + AFlag` 手写（SkipRelayFlag + TakeRelayValue + breakpoint TakeValue/TakeSwitch；`requires a value/non-empty` 诸腿分属它形不动）。收敛：立 parse 叶常量 `kCliDuplicatePrefix` 唯一文本环 + 纯函数 `CliDuplicateText`（纯字面转调 inline，同单元内零新依赖边），四腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 196→197：纯函数确定 + 字面全串双钉住 + 真路三腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-95/96 纯函数同形先例（本刀只收前缀一形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 197/0/0。

### 5.4 取值后缀单源（P2-135，2026-10-12；§5.3 后追加，只增不改旧节）

> 范围：cli.parse 六处 `AFlag + ' requires …'` 手写（SkipRelayFlag 缺值/空值双腿 + TakeRelayValue 缺值/空值双腿 + breakpoint TakeValue 缺值/空值双腿；具名旗标诸腿分属它形不动）。收敛：立 parse 叶常量 `kCliRequiresValueSuffix` / `kCliRequiresNonEmptySuffix` 双后缀唯一文本环 + 双纯函数 `CliRequiresValueText` / `CliRequiresNonEmptyText`（纯字面转调 inline，同单元内零新依赖边），六腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 197→198：双纯函数确定 + 字面全串双钉住 + 真路缺值/空值四腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134 重复旗标前缀单源先例（本刀只收后缀双形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 198/0/0。

### 5.5 未知项前缀单源（P2-136，2026-10-12；§5.4 后追加，只增不改旧节）

> 范围：cli.parse 三处未知拼串手写（daemon `unknown option` 一腿 + breakpoint `unknown subcommand/flag` 双腿；具名互斥/缺值诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliUnknownOptionPrefix` / `kCliUnknownBpSubcommandPrefix` / `kCliUnknownBpFlagPrefix` 三前缀唯一文本环 + 三纯函数 `CliUnknownOptionText` / `CliUnknownBpSubcommandText` / `CliUnknownBpFlagText`（纯字面转调 inline，同单元内零新依赖边），三腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 198→199：三纯函数确定 + 字面全串三钉住 + 真路三腿等值；corepin checkout 失效重建后首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135 前缀后缀单源先例（本刀只收未知三形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 199/0/0。

### 5.6 互斥文面单源（P2-137，2026-10-12；§5.5 后追加，只增不改旧节）

> 范围：cli.parse 双处 `'--uds cannot be combined with --addr/--port'` 手写（ParseServerDaemonOptions + ParseTuiOptions 双腿；成对/单给诸腿分属它形不动）。收敛：立 parse 叶常量 `kCliUdsTcpMutexText` 唯一文本环 + 纯函数 `CliUdsTcpMutexText`（纯字面转调 inline，同单元内零新依赖边），双腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 199→200：纯函数确定 + 字面全串钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136 前缀后缀未知单源先例（本刀只收互斥单形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 200/0/0。

### 5.7 成对文面单源（P2-138，2026-10-12；§5.6 后追加，只增不改旧节）

> 范围：cli.parse 四处 `'--addr and --port must be given together'` 手写（ParseTcpEndpointOptions + ParseTuiOptions + ParseStateOptionsTcp + ParseBreakpointOptions 四腿；互斥/未知诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliTcpPairText` 唯一文本环 + 纯函数 `CliTcpPairText`（纯字面转调 inline，同单元内零新依赖边），四腿同词消费（replaceAll 同形四腿逐个核实恰四处）+ 门测 phase1 纯面直测一腿（`test_phase1` 200→201：纯函数确定 + 字面全串钉住 + 真路双腿等值；首版 tui 真路误触 `--uds` 非空守卫红转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136/137 前缀后缀未知互斥单源先例（本刀只收成对单形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 201/0/0。

### 5.8 端口非法单源（P2-139，2026-10-12；§5.7 后追加，只增不改旧节）

> 范围：cli.parse 四处 `'--port invalid (want 1..65535)'` 手写（ParseTcpEndpointOptions + ParseTuiOptions + ParseStateOptionsTcp + ParseBreakpointOptions 四腿；daemon `'--port invalid'` 裸形分属它文不动）。收敛：立 parse 叶常量 `kCliPortInvalidText` 唯一文本环 + 纯函数 `CliPortInvalidText`（纯字面转调 inline，同单元内零新依赖边），四腿同词消费（replaceAll 同形四腿逐个核实恰四处）+ 门测 phase1 纯面直测一腿（`test_phase1` 201→202：纯函数确定 + 字面全串钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136/137/138 前缀后缀未知互斥成对单源先例（本刀只收端口非法单形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 202/0/0。

### 5.9 未知端点单源（P2-140，2026-10-12；§5.8 后追加，只增不改旧节）

> 范围：cli.parse 两处未知端点前缀手写（ParseTcpEndpointOptions `unknown tcp flag: ` 一腿 + ParseTuiOptions `unknown tui flag: ` 一腿；daemon 未知/互斥/成对/端口非法诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliUnknownTcpFlagPrefix` / `kCliUnknownTuiFlagPrefix` 双前缀唯一文本环 + 双纯函数 `CliUnknownTcpFlagText` / `CliUnknownTuiFlagText`（纯字面转调 inline，同单元内零新依赖边），双腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 202→203：双纯函数确定 + 字面全串双钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136/137/138/139 前缀后缀未知互斥成对端口非法单源先例（本刀只收未知端点双形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 203/0/0。

### 5.10 未知导出/状态单源（P2-141，2026-10-12；§5.9 后追加，只增不改旧节）

> 范围：cli.parse 两处未知前缀手写（ParseExportOptions `unknown export flag: ` 一腿 + ParseStateOptionsTcp `unknown state flag: ` 一腿；daemon/断点/端点未知诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliUnknownExportFlagPrefix` / `kCliUnknownStateFlagPrefix` 双前缀唯一文本环 + 双纯函数 `CliUnknownExportFlagText` / `CliUnknownStateFlagText`（纯字面转调 inline，同单元内零新依赖边），双腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 203→204：双纯函数确定 + 字面全串双钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136/137/138/139/140 前缀后缀未知互斥成对端口非法端点单源先例（本刀只收未知导出/状态双形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 204/0/0。

### 5.11 uds 路径单源（P2-142，2026-10-12；§5.10 后追加，只增不改旧节）

> 范围：cli.parse 四处 uds 路径后缀手写（ParseServerDaemonOptions 缺值/空值双腿 + ParseTuiOptions 缺值/空值双腿；重复/未知/互斥诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliUdsRequiresPathText` / `kCliUdsRequiresNonEmptyPathText` 双后缀唯一文本环 + 双纯函数 `CliUdsRequiresPathText` / `CliUdsRequiresNonEmptyPathText`（纯字面转调 inline，同单元内零新依赖边），四腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 204→205：双纯函数确定 + 字面全串双钉住 + 真路四腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/136/137/138/139/140/141 前缀后缀未知互斥成对端口非法端点导出状态单源先例（本刀只收 uds 路径双形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 205/0/0。

### 5.12 重复直写单源（P2-143，2026-10-12；§5.11 后追加，只增不改旧节）

> 范围：cli.parse 十四处重复直写手写（ParseServerDaemonOptions addr/port/uds 三腿 + ParseExportOptions session/out 双腿 + ParseTcpEndpointOptions addr/port 双腿 + ParseTuiOptions uds/addr/port 三腿 + ParseStateOptionsTcp session/addr/port 三腿 + ParseBreakpointOptions port 一腿；SkipRelay/TakeRelay/TakeValue/TakeSwitch 四腿已单源不动）。收敛：十四腿改 `CliDuplicateText` 同词消费（replaceAll 同形十四腿逐个核实恰十四处；同单元内零新依赖边）+ 门测 phase1 纯面直测一腿（`test_phase1` 205→206：纯函数确定 + 字面全串五钉住 + 真路十四腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134 重复旗标前缀单源先例（本刀只收重复直写残留，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 206/0/0。

### 5.13 取值直写单源（P2-144，2026-10-12；§5.12 后追加，只增不改旧节）

> 范围：cli.parse 十九处取值直写手写（Daemon addr 缺值/空值 + port 缺值三腿 + Export session 缺值/空值 + out 缺值/空值四腿 + Endpoint addr 缺值/空值 + port 缺值三腿 + Tui addr 缺值/空值 + port 缺值三腿 + StateTcp session 缺值/空值 + addr 缺值/空值 + port 缺值五腿 + Breakpoint port 缺值一腿；SkipRelay/TakeRelay/TakeValue 三形已单源不动）。收敛：十九腿改 `CliRequiresValueText` / `CliRequiresNonEmptyText` 同词消费（replaceAll 同形十九腿逐个核实恰十九处；同单元内零新依赖边）+ 门测 phase1 纯面直测一腿（`test_phase1` 206→207：双纯函数确定 + 字面全串六钉住 + 真路十九腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-135 取值后缀单源先例（本刀只收取值直写残留，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 207/0/0。

### 5.14 会话必需单源（P2-145，2026-10-12；§5.13 后追加，只增不改旧节）

> 范围：cli.parse 三处会话必需手写（ParseExportOptions + ParseStateOptionsTcp + ParseBreakpointOptions 三腿；缺值/空值/重复诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliSessionRequiredText` 唯一文本环 + 纯函数 `CliSessionRequiredText`（纯字面转调 inline，同单元内零新依赖边），三腿同词消费（replaceAll 同形三腿逐个核实恰三处）+ 门测 phase1 纯面直测一腿（`test_phase1` 207→208：纯函数确定 + 字面全串钉住 + 真路三腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135 重复/取值单源先例（本刀只收会话必需单形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 208/0/0。

### 5.15 断点必需单源（P2-146，2026-10-12；§5.14 后追加，只增不改旧节）

> 范围：cli.parse 两处断点必需手写（ParseBreakpointOptions `--id is required` 一腿 + `--tool is required` 一腿；会话必需/缺值/域外诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliIdRequiredText` / `kCliToolRequiredText` 双件唯一文本环 + 双纯函数 `CliIdRequiredText` / `CliToolRequiredText`（纯字面转调 inline，同单元内零新依赖边），双腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 208→209：双纯函数确定 + 字面全串双钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/145 重复/取值/会话必需单源先例（本刀只收断点必需双形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 209/0/0。

### 5.16 互斥对单源（P2-147，2026-10-12；§5.15 后追加，只增不改旧节）

> 范围：cli.parse 两处互斥对手写（ParseExportOptions `--sanitize and --raw are mutually exclusive` 一腿 + ParseBreakpointOptions `--approve and --deny are mutually exclusive` 一腿；uds-tcp 互斥/成对/必需诸腿分属它环不动）。收敛：立 parse 叶常量 `kCliSanitizeRawMutexText` / `kCliApproveDenyMutexText` 双件唯一文本环 + 双纯函数 `CliSanitizeRawMutexText` / `CliApproveDenyMutexText`（纯字面转调 inline，同单元内零新依赖边），双腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 209→210：双纯函数确定 + 字面全串双钉住 + 真路双腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-137 互斥文面单源先例（本刀只收互斥对残留，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 210/0/0。

### 5.17 域内有效性单源（P2-148，2026-10-12；§5.16 后追加，只增不改旧节）

> 范围：cli.parse 五处域内有效性手写（ParseBreakpointOptions decide/set 域内：approve/deny 仅 decide 一腿 + tool 系仅 set/decide 一腿 + id 仅 set/clear/decide 一腿 + tool 系仅 set 一腿 + approve/deny 必需一腿；互斥/必需/缺值诸腿分属它环不动）。收敛：立 parse 叶常量五件唯一文本环 + 五纯函数 `CliApproveDenyOnlyDecideText` / `CliToolSetDecideOnlyText` / `CliIdSetClearDecideOnlyText` / `CliToolSetOnlyText` / `CliApproveOrDenyRequiredText`（纯字面转调 inline，同单元内零新依赖边），五腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 210→211：五纯函数确定 + 字面全串五钉住 + 真路五腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/145/146/147 重复/取值/会话必需/断点必需/互斥对单源先例（本刀只收域内有效性五形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 211/0/0。

### 5.18 daemon 裸端口非法单源（P2-149，2026-10-12；§5.17 后追加，只增不改旧节）

> 范围：cli.parse 一处 daemon 裸形 `'--port invalid'` 手写（ParseServerDaemonOptions daemon 裸端口一腿；P2-139 带后缀 `'--port invalid (want 1..65535)'` 四腿分属它文不动）。收敛：立 parse 叶常量 `kCliDaemonPortInvalidText` 唯一文本环 + 纯函数 `CliDaemonPortInvalidText`（纯字面转调 inline，同单元内零新依赖边），一腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 211→212：纯函数确定 + 字面全串钉住 + 真路一腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-139 端口非法单源先例（本刀只收 daemon 裸形残留，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 212/0/0。

### 5.19 daemon turn 提文单源（P2-159，2026-10-13；§5.18 后追加，只增不改旧节）

> 范围：cli.analyze 三处 daemon turn 提文手写（DaemonTurnAssistant 非 JSON/非对象/缺 assistant 三腿；回退哨兵/缺席判定/退出码诸腿分属它环不动）。收敛：立 analyze 叶常量 `kDaemonTurnNotJsonText` / `kDaemonTurnNotObjectText` / `kDaemonTurnMissingAssistantText` 三件唯一文本环 + 三纯函数 `DaemonTurnNotJsonText` / `DaemonTurnNotObjectText` / `DaemonTurnMissingAssistantText`（纯字面转调 inline，同单元内零新依赖边）+ `DaemonTurnAssistant` 接口导出（供门测直驱；此前实现区私有，门测不可达）+ 三腿同词消费 + 门测 phase1 纯面直测一腿（`test_phase1` 212→213：三纯函数确定 + 字面全串三钉住 + 真路三腿等值；首版门测直驱报标识符未找到，补接口导出转绿，无 flake）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135/145/146/147/148/149 前缀/取值/互斥/必需/域内/裸端口单源先例（本刀只收 daemon turn 提文三形，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 216/0/0。

### 5.20 导出开关重复单源（R703，2026-10-15；§5.19 后追加，只增不改旧节）

> 范围：cli.parse 三处 export 开关重复手写（ParseExportOptions `--sanitize`/`--raw`/`--share-link` 三腿；session/out 重复 + 未知/互斥/必需诸腿分属它环不动）。收敛：三腿改 `CliDuplicateText` 同词消费（同单元内零新依赖边）+ 门测 phase1 纯面直测一腿（`test_phase1` 213→214：真路三腿等值；首跑红转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-143 重复直写单源先例（本刀只收 export 开关残留，不断言新语义，不另立对照）。

### 5.21 全局旗标重复单源（R711，2026-10-15；§5.20 后追加，只增不改旧节）

> 范围：RunCli 全局循环 `--local`/`--format`/`--profile`/`--sandbox`/`--provider`/`--config` 六处手写（P2-134 CliDuplicateText 成立后残留的最后 holdout；parse 侧诸腿分属它环不动）。收敛：六腿改 `CliDuplicateText` 同词消费（code888.cli.pas 已 uses cli.parse，零新依赖边）+ 门测 phase1 纯面直测一腿（`test_phase1` 215→216：六纯面全串钉住；真路只钉退出码 1 既有腿；首跑即绿）；wire 零变 + 钉住腿（改前缀即红）；回归即门。

### 5.22 daemon 错误行前缀单源（R827，2026-10-16；§5.21 后追加，只增不改旧节）

> 范围：cli.serverops daemon 九腿手写 `'error: server daemon '` 前缀（`CliServerDaemon` 内 WriteLn(StdErr,...) 九处：解析错 ×2 + exec 上限拒因 ×4 + sandbox_writable 超限 + 非回环无 token + uds 目录权限；改词须九改）。收敛：本单元立 `kServerDaemonErrPrefix` 叶常量 + `ServerDaemonErrText(AMsg)` 助手唯一文本环（同单元内零新依赖边），九腿改助手同调 + 门测 phase1 直测（`test_phase1` 216→217：常量全串钉住 + 助手空/非空两腿 + 两真路（daemon 解析错 DErr + exec 上限拒因）等值；failing-first 红转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135 与 R703/R711 重复/前缀单源先例（本刀只收 daemon 错误行前缀残留，不断言新语义，不另立对照）。

### 5.23 会话错误行前缀单源（R828，2026-10-16；§5.22 后追加，只增不改旧节）

> 范围：cli.analyze + cli.sessionops 两单元共二十腿手写会话错误行前缀（`'error: session not found: '`×4 + `'error: session corrupt: '`×8 + `'error: session: '`×8；均 WriteLn(StdErr, 前缀, E.Message/SessId) 形，改词须多改）。收敛：共享叶单元 `cli.support` 立三叶常量 `kCliSessionNotFoundPrefix`/`kCliSessionCorruptPrefix`/`kCliSessionErrPrefix` + 三助手 `CliSession*Text(AMsg)` 唯一文本环（两调用方均已 uses cli.support，零新依赖边），二十腿改助手同调 + 门测 phase1 直测（`test_phase1` 217→218：三常量全串钉住 + 三助手空/样腿 + 真路（真实损坏会话加载抛 ESessionCorrupt，Message 行文等值）；failing-first 红转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-134/135 与 R703/R711/R827 重复/前缀单源先例（本刀只收会话错误行前缀残留，不断言新语义，不另立对照）。

### 5.24 RunCli 边界的 provider 注入隔离（R-B60，2026-11-17；§5.23 后追加，只增不改旧节）

> 范围：`RunCli` 是**进程内** API（`programs/code888.lpr` 生产只调一次；测试在同一二进制里调数百次）。config→装配的 provider 注入（provider CONTRACT §9.4）是**进程级单值且旧实现无清除路径**：`SetOpenAIProviderConfig('','','','')` 只清四值、不清 `GInjected` 标志（探针实测 `after reset has=TRUE`）。后果是**同进程内上一次 `RunCli` 的端点/模型泄漏给下一次**。
>
> 实证：`test_phase1` 稳定 231/10，10 条全是 `cli analyze`/`cli exec` 系列；每条耗时 0.8～2.4s（真网络）且带 `HTTP 400 model 'hy4free' is not currently available`——`hy4free` 来自本机真实 `~/.code888/config.toml`。单条 `--filter 'cli analyze runs'` 跑 **14ms 绿**，全量跑变红：同进程状态污染，非外部模型下线。修复后全量 **243/0**，analyze 用例耗时回落到 1～14ms（不再出网）。
>
> 收敛：`cli.support` 立 `ResetProviderInjection`（转调 `provider.assemble.ClearOpenAIProviderConfig`，已是既有依赖边、零新边）；`RunCli` **入口**调用它（参数解析之后、config 装载之前，`--config` 与自动发现两路径同等覆盖），保证本次调用的注入面只由本次 config 决定。
>
> 为什么是入口复位而非出口清理：出口清理要求每条 `Exit` 路径都记得清（`RunCli` 有数十处 `Exit`），漏一处即回到旧缺陷；入口复位只需一处且**天然覆盖异常路径**。同时「入口复位」正好是「默认公网 LLM 不当 CI 门测」纪律的执行点——`analyze` 用例不再继承外部端点。
>
> 与 `Set` 的空串语义分家：`Set('','','','')` 的空串 = **逐字回落 env**（部分注入依赖它，provider CONTRACT §9.4 的有效语义），清标志必须另有入口，故新增 `ClearOpenAIProviderConfig` 而非改 `Set` 语义（改语义会破 §9.4 门测的部分注入腿）。
>
> 门测（失败优先，旧实现下点名红）：`test_phase1` `R-B60 provider injection clearable`（set 后 clear，断言 `GInjected` 为 False）+ `R-B60 RunCli does not leak injection`（A 目录含 provider 的 config、B 目录干净 config，先后 `RunCli(['version'])`，断言第二次看不见第一次的注入）。**负向验证**：注释掉 `RunCli` 内 `ResetProviderInjection;` → 第二条门精确红，还原转绿。
>
> 四家对照：codex `Arc<Config>` 逐层传值（`core/src/session/*.rs`）、opencode Effect `Context.Service`（`@opencode/Provider` + `makeLocationNode`，按 scope 注入）、grok-build 的 `OnceLock` 仅限 auth/telemetry 引导（`auth_provider.rs`/`sentry.rs`，provider 配置不在此列）、deepseek-harness 明示「resolved at execution time, never order-dependent」。**无一家采用可变的进程全局 provider 单值**——本仓保留全局但补按时复位，是四家语义下的最小改动（不引入配置结构体贯穿全栈）。

## 6. 会话旗标（D23）

全局选项，可与子命令组合（如 `analyze`）；**`version` / `--help` 忽略会话旗标**。

| 旗标 | 长形 | 语义 |
|------|------|------|
| `-c` | `--continue` | 在当前 **workspace-key**（逻辑根；Phase1=`GetCwd`）下 `FindRecent`→`LoadSession`；无会话 → **1**；损坏 → **2** |
| `-r` | `--resume <id>` | **仅**加载已存在 `session-id`；不存在 → 退出 **1**；损坏 → 退出 **2**；**不**自动新建；会话 root 不覆盖当前 cwd → 退出 **1**（`CODE888_ALLOW_WORKSPACE_MISMATCH=1` 显式覆盖并告警） |
| `-s` | `--session-id <id>` | `OpenOrCreateSession`：workspace-key 下有则 Load，无则 Create；损坏 → **2** |

互斥与优先级（冻结）：

1. **禁止**同时给出超过一种「会话选择」主模式：`-c` / `-r` / `-s` 两两组合 → 用法错误，退出 **1**。
2. 均未给出：对需要会话的子命令 → **新建**随机（或 UUIDv7）`session-id`。
3. 分桶始终用当前 Workspace **逻辑根** 的 `workspace-key`（D19），不用易变进程 cwd。
4. 按标题模糊匹配等 **后移**（非 D23）。
5. `-r`/`-c`/`-s` 承诺域（B179：B174 `--format` + B176 `--tools` 同族）：唯一消费点是 analyze 的会话消解（B178）与裸旗标自消费分支；`version`/`help`/`tui` 的忽略系本契约明示；其余命令（doctor/session list/completion/worktree/server lsp·daemon·schema/permission rules）带旗 → **1**（静默吞旗是 bug；最锋利一腿：`-s foo server daemon` 带死旗标照常起服务监听）。

路径解析委托 `session.LoadSession` / 新建 + `SaveMeta`；cli **不**手写 jsonl。

## 7. 与 runtime / session（D21 / D19）

analyze 执行时：

1. 解析 workspace 逻辑根 → `workspace-key`（缺省 `cli-analyze` 固定 id；B178：`-s/-r/-c` 组合时按 SessMode 消解，见 analyze 行）
2. 按 D23 选择 Load / 新建 / continue（当前实现：`OpenOrCreateSession`）
3. `runtime.BindSession` → `RunTurnText`（当前实现：`SetTools([])` 纯对话，工具注入留后续刀）
4. 不在 cli 内改 `Session.messages`
5. provider：一律经 `ResolveNamedProvider`（B186：`fake|anthropic|openai|openai_compat|openai_responses|replay`；未知名 → **1**；真 provider 缺 key → **1** 并点名缺失 env；`fake`/`replay` 零密钥直装，Ensure 语义已注册则沿用；显式 `fake` ≡ 缺省，B183 先例）；B188 会话连续性：生效名 = 显式规范名（`CanonicalProviderName` 别名折叠）/ omit 则继承会话记录 / 未记录缺省 fake——显式与记录冲突 → **1**（`provider mismatch` + omit 继续提示，knife-7 双值拒绝同族；B195：冲突判定收敛 `CompareResumeProvider` 单源，未记录规则与相等性只此一处，CLI 只保留拒绝面文案与退出码）；每 turn `RecordProvider` 重记（变化才落盘，B171 边界 IO 失败 → **2**）；可见面三处：`session list --format json` 的 `provider_name` 键（本地直读形；daemon 可达形为 superset 行 + `"source":"daemon"`，无 `provider_name`，两形以 `source` 区分）+ 恢复报告行（B189）+ 明文 list 的 `provider=` 列（B190，空记录落 `-`；daemon 可达形明文行为 `id status display_title` 三段）

## 8. 开发契约

- 改前读本 CONTRACT
- core 出站（穷举，2026-09-08 收敛）：`core.process`（argv/沙箱判定）+
  `core.fs/path`（config 自动发现只读 + doctor 二进制存在性只读）+
  `core.platform.console`（帮助/错误输出）；分发经 runtime / server / `tui.launch`
  装配；禁止 cli 直连 git/http、持有 Session 写消息轨、直连 LLM
- 子命令扩展：先改枚举与帮助，再分发
- 会话旗标变更：同步 D23 与 session 列表/最近序定义（`meta.json` 的 updated 时间）

## 9. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航与数据流 |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | D21 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | D19 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | D22 Fake/Replay |
| [../tui/README.md](../tui/README.md) | M13 tui（`tui` 子命令落点） |
| [../design-conventions.md](../design-conventions.md) | 决策表 |
| [../reference-codebases.md](../reference-codebases.md) | grok/codex 对照 |
| [../plans/discussion-roadmap.md](../plans/discussion-roadmap.md) | 定型轮次 |

---

## 5.20 CLI 声明一致性门（R896，2026-11-03；§5 后追加，只增不改旧节）

**问题**：`--help` 的 Options 段与本节 §5 的退出码表声明了每个子命令的
`--format` 支持矩阵与退出码分类，但此前**没有任何自动化门**校验二者与
真机一致。R896 人工逐条核对时全靠手敲，且手敲极易误判——本轮就因 shell
变量展开把 `--format json` 吞成空值，一度得出「所有子命令都坏了」的错误
结论（实际全部正常）。

**门**：`scripts/check_cli_contract.py`（`make check-cli-contract`，约 10s，
零网络零落盘，每个用例独立临时 `HOME`），45 项断言分四组：

- **A `--format` 支持矩阵**（6 命令 × plain/json/jsonl）：声明支持的必须
  `rc=0` 且输出可解析（`json` → 合法 JSON；`plain` → 不得是 `error:` 行）；
  声明不支持的必须 `rc=1` **且**含具名拒绝 `only supports`。矩阵单源：
  `doctor`/`mcp list`/`mcp status`/`workflow list`/`session list` = plain+json；
  `worktree list` = **仅 plain**（v1 契约）。
- **B 位置无关性**：`--format json doctor` ≡ `doctor --format json`（B174
  先例的对外承诺），两形输出逐字节一致。
- **C `--format` 缺值**：`rc=1` + 具名 `requires a value`。
- **D 退出码分类**（§5 表）：用法错误 / 未知子命令 / 未知会话 → **1**；
  `completion` 不支持的 shell → **5**。

**只锁该锁的**：断言只说「拒绝形态」与「退出码」，不断言具体文案——改文案
不误伤；**改支持矩阵或退出码即红**，那正是契约。

**负控实证**（本刀执行期两轮）：① 把 `worktree list` 谎称为支持 `json`
→ 红 1/44（`x worktree list --format json 应成功 — rc=1 out='error: worktree
only supports --format plain in v1'`）；② 把 `completion` 的 5 谎称 1 → 红
1/45（`x …应 rc=1 — rc=5 err=error: completion unsupported shell: tcsh`）。
两轮均 `script_rc=1`，恢复后 45/45 PASS。

**接线**：并入 `test-full-inner`（收尾重门），日常 `make check-cli-contract`
可随时跑（无需 `FULL=1`——它是常量级轻门，不进 `full-guard` 资源节流）。

---

## 5.21 会话快照的「缓存 vs 真源」诚实性（R898，2026-11-03；§5.20 后追加）

**缺陷（实测）**：`meta.json` 在 session CONTRACT §119 里明确是**可重建
缓存**（权威 = `events.jsonl` 重放），但 `LocalSnapshotToPlain` 在 meta
缺失/损坏时直接报 `msgs=0 events=0`。铁证：同一会话删掉 `meta.json` 后
`session state` 说 `msgs=0 events=0`，而 `export` 能完整重放出 2 条消息；
会话目录明明在、真源明明完好。

**修法**：新增 `LocalSnapshotCounts`，缓存不可用即回退 **真源重放**
（与 `export`/`session rewind` 同一条 `LoadSession` 路径）取真实计数；
真源也坏才诚实报 0/0（快照面 fail-soft，不抛）。plain 行改为以传入的
`ASessId` 开头（旧实现缓存命中时误用 `M.Id`，两者不同源时会出现「查询 A
显示 B」的漂移）。

**退出码语义分离（同一刀）**：`LoadSession` 原先在「目录在、但 meta 与
events 都不存在」时抛 `ESessionNotFound`（CLI → **1**），把**数据损坏**
说成**id 不存在**。现改为 `ESessionCorrupt`（CLI → **2**）。判据：

| 情形 | 异常 | CLI |
|---|---|---|
| 会话目录不存在 | `ESessionNotFound` | **1**（你找错了 id） |
| 目录在，meta 缺失/损坏，真源完好 | 正常加载（重放） | **0**（真实计数） |
| 目录在，两个持久文件都没了 | `ESessionCorrupt` | **2**（数据坏了，去恢复） |
| 目录在，events 有坏行 | `ESessionCorrupt` | **2**（既有行为不变） |

**门测**：`test_superset` **14/0/0**（`L2-3 local snapshot meta rebuild
(R898)`：meta 删除/损坏 → 仍 `msgs=2`、**绝不 `msgs=0`**；两文件都没了 →
诚实 0/0 不抛；未知 id fail-soft）；`test_session` **228/0/0**（`ERR empty
dir is corrupt (R898)`：空目录 → `ESessionCorrupt` 且**不是** NotFound；
对照：目录都不存在仍是 NotFound）。负控实证：禁用回退 → `test_superset`
13/1（新腿红），恢复后 14/0/0。

---

## 5.22 会话**列表面**的缓存诚实性（R898 续；2026-11-03；§5.21 后追加）

§5.21 修的是**单会话快照**（`session state`）的谎报。同一根因在**列表面**
（`session list`）另有一条独立路径，本刀一并收敛。

**缺陷**：`ListSessions` 在 `meta.json` 缺失/损坏时把会话列成
`msgs=0 events=0`——把一个有 6.7 万事件的真实会话显示成**空会话**，用户会
以为数据没了。

**为什么列表面不能像 §5.21 那样全量重放**：列表面会遍历**每个**会话，
而重放成本是 O(events)。实测（6.7 万事件真实会话）：全量重放 **149ms**，
流式数行 **8ms**，整数组 `ReadFileLines` **102ms**。10 个大会话全重放就是
秒级——列表卡死。

**裁决（两级诚实）**：

| 字段 | meta 缺失/损坏时 | 理由 |
|---|---|---|
| `events` | **流式行数探针补真值**（`CountEventLinesOnDisk`） | 廉价可得（~8ms/6.7 万行），且有 `events>0` 就足以证明「有历史、不是空会话」 |
| `msgs` | 保持 0 | 必须重放才知道；列表面买单太贵 → **宁可留 0 也不编造** |

**顺带优化**：`CountEventLinesOnDisk` 由 `ReadFileLines`（整份 WAL 读成
字符串数组）改为 `ScanFileLines` **流式逐行**（与 `SessionEventListPaged`
同源机制），6.7 万事件 **102ms → 55ms**；语义（非空行计数、异常 fail-open
返 0）逐条不变。

**门测**：`test_session` **229/0/0**（`LIST meta missing keeps events
(R898)`：meta 删除/损坏 → 列表仍列出且 `event_count > 0`（**不是 0**）；
对照：WAL 也没了 → 诚实 0）。负控：移除探针 → 该腿红（228/1），恢复
229/0/0。

**已知界**：列表面的 `msgs` 在缓存损坏时不可得（见上表）；需要精确计数
请用 `session state`（它走 §5.21 的真源重放）。

---

本文件作为 cli 层稳定契约。

## --config 旗标（M11）

- `--config <path>` 任意位置可解析（重复/缺值 → usage 退出码 1）
- TOML 加载失败（文件缺失/坏 TOML）→ stderr `error: config: …` + **退出码 3**
- 成功静默（配置值消费见 runtime ApplyConfig）
- **M9 S3**：无 `--config` 时自动发现并加载 用户级 `<Code888Home>/config.toml` + 项目级 `<cwd>/.code888/config.toml`（缺失跳过）；发现层坏 → 同样退出码 3
- 退出码约定：0=ok · 1=usage/not found · 2=corrupt · **3=config error**


## 5.23 读路径零写盘 + 失败路径保 meta（R901，2026-11-04；§5.22 后追加）

§5.21/§5.22 修的是「派生缓存坏 → 报假数」；本刀收敛同面的另一族缺陷：
**读命令自己把会话写坏**。根因单源 = `TSession.Destroy` 此前无条件
`FlushPersist`（强制快照 meta，见 session CONTRACT「析构只落已赚到的写入」）。

**缺陷 ⑥（读污染最近序）**：任何 `session state`/`export`/`-c` 干跑都把
`meta.updated_at` 刷成「现在」→ 列表按 `updated_at` 降序被污染 → **读一眼
老会话就把它顶成「最近」，`-c` 随后续错会话**（实测：建 sessA→sessB，
只读 sessA，`-c` 续到 sessA 而非真最近的 sessB）。

**缺陷 ⑦（失败路径毁数据）**：会话 WAL 损坏时 `session state` 报错退出 2
的同时，把 `meta.json` 的 `event_count/message_count/provider_name/
last_user_text/rounds/title` 全部清成 0/空——「读一次坏会话，元数据就没了」，
破坏 §5.21 所依赖的 `LocalSnapshotCounts` 真源之一。

**修复语义**（session CONTRACT R901 条）：析构仅在真有未落盘工作
（待写行 / meta 脏位 / 未 sync 字节）时才 Flush；纯读零 IO；`LoadSession`
异常分支不再在半初始化对象上写盘。写路径不变（脏位照置、析构照常兜底）。

**门测**：`test_session` **230/0/0**（`read-only no write + failed load
keeps meta (R901)`：Load+Free 后 meta **逐字节不变**；坏 WAL 抛
`ESessionError` 后 meta **逐字节不变**，title/provider 存活）。负控：析构
改回无条件 `FlushPersist` → 该腿红 **229/1**，恢复 230/0/0。真机三验：
① 纯读 meta md5 不变；② 读老会话后 `-c` 仍选真最近会话；③ 损坏会话
读取后 meta 计数/provider/last_user_text 全保留。

**已知界**：daemon 在跑时 `session state` 走 RPC 面（不落本仓会话对象），
本节语义只约束**本地直读**路径（daemon 缺席回退面）。

---

## `doctor` 的 daemon 行（C 刀，2026-11-25；只增不改旧节）

`code888 doctor` 现为 **9 行**（原 8 行）：新增 `daemon status`，投影单源
`DoctorRowFromProbe`（`code888.cli.daemonstatus`，纯函数）——探测与
`code888 daemon status` **同一路径**（`DiscoverDefaultSockPath` +
`UdsLocalToken` + `UdsControlStatus`），不新增网络代码。

- 语义：**只报不拦**（`Severe=False`）——daemon 是可选件，CLI 本地路径可
  独立工作，故不可达**不把 doctor 退出码抬成 4**；
- 三态 Detail：可达 → `running at <target>`（有 notify 段时附
  `(notify state=…)`，同一快照不额外拨号）；不可达 → `not running at <target>
  (optional; start with `code888 server daemon`)`；远端拒绝 →
  `answered but rejected the call: <reason>`；
- `--format json` 自动含该行（既有 `DoctorDiagToJSON` 通用）。

门：`test_daemon_status` 的 `TestDaemonDoctorRow`（三态投影 + 提示文案）+
`test_phase1` 的 B64 行装配门（行数 8→9，新增 `daemon status`/非 Severe/
有 Detail 三条断言，原 8 行断言逐条保留）。负控：把该行标成 `Severe=True`
→ B64 门精确红（`daemon row never severe`）。

## `daemon status`（MC5 可观测面的用户入口，2026-11-25；只增不改旧节）

**目的**：把引擎侧 `code888/control/status`（含 MC5 `notify` 段）变成**用户与
脚本都能读**的面——此前该 RPC 只有 typed client 与 udsrpc/tcprpc 包装，
无任何 CLI/TUI 命令消费，等于不可达。

**用法**：
```
code888 daemon status [--uds <path> | --addr <h> --port <p>] [--format plain|json]
```
- 缺省：`DiscoverDefaultSockPath(Code888Home)` + `UdsControlStatus`（UDS 本机）；
- `--uds`：显式 socket（与 `server daemon --uds`、`tui --uds` 对称）；
- `--addr/--port`：LAN 远端，走 `server.tcprpc`（两旗须成对，与
  `ParseTuiOptions` 同 strict 族；**`--uds` 与 TCP 臂互斥 fail-closed**）。
  token 与 socket **同源同一 home**（`UdsLocalToken(Code888Home)`），
  跨 home 混用会得到 `invalid token`（-32001）——这是真实鉴权结果，不静默降级。

**退出码**：`0` 可达且拿到 status；`2` 不可达 / 远端错误（含鉴权拒绝）；
`1` 用法错误（未知旗标、`--format` 非 plain|json）。

**输出（plain，单源 `code888.cli.daemonstatus`）**：
```
daemon: state=reachable target=/path/to.sock elapsed_ms=10
sessions: 64 known
notify: state=registered
notify: sent=5 suppressed=3 failed=1
notify: pending=2 dropped=0 exhausted=0
```
不可达时给 `hint: start it with `code888 server daemon`, or check `code888 doctor``；
远端错误给 `hint: the daemon answered but rejected the call`。**未知值不编造**：
耗时未知不出 `elapsed_ms`，缺 notify 段显式 `n/a`/`unavailable`，
`sessions` 非数组 → `-1`（与「零会话」区分）。

**输出（json）**：`{state,target,elapsedMs,failure,errorCode,sessionsCount,status}`
——`status` 为 daemon `control/status` **原文内嵌**（不重编字段，避免两套形状），
不可达/错误时为 `null`；`sessionsCount` 让脚本免解析大数组（实测 64 会话时
原文 12KB，plain 只报条数）。

**五仓对照**（关键设计）：t3code `connection/diagnosis.ts` 的「具名原因 +
facts 键值」→ 借（`reason`/`code` 具名，拒其多跳拓扑）；opencode
`service-probe.ts` 的 ready/failed/waiting 与「404=协议不兼容而非旧版本」→
借状态词表与「超时≠不可达」，拒其网络探测细节；deepseek-harness
`mcp-client/status.ts` 的「状态与清理结果分离」→ 借，拒其 Fiber 模型；
codex / grok-build 无对应面（N/A）。

**门测**：`tests/server/test_daemon_status.lpr` 5 门（三态行文/JSON 同源/
`sessionsCount`/notify 字段/明细行与提示，含「未知不编造」反例）+
`tests/phase1/test_phase1.lpr` 的 CLI 解析门（`daemon status` 及其 `--uds`
透传、缺子式/未知子式 → 1）。负控：命令面错指 → 解析门精确红
（`parse daemon status cmd`）；缺子式放行 → 用法门红（该负控会连带崩溃，
已判定不干净并改用前者）。

**诚实边界**：这是引擎侧可观测面，**不证明**真机推送送达；MC5 的
APNs/FCM/Web Push 送达、权限与 token 轮换仍须设备与 hub 证据。
