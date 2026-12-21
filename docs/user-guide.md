# code888 用户手册

> 面向使用者（不是开发者契约）。开发入口见 [`../AGENTS.md`](../AGENTS.md)。
> 术语查 [`glossary.md`](./glossary.md)；进度查 [`plans/ROADMAP.md`](./plans/ROADMAP.md)。

## 1. 构建

```bash
make code888            # 产物 build/bin/code888
```

依赖：FPC 3.3.1+ + 兄弟仓 nextpas.core（默认 `../nextPas/core`，纵深布局退 `$HOME/projects/nextPas/core`，可用 `NEXTPAS_CORE` 覆盖）。core 跟随最新 `main`，不锁 rev。

### 1.1 取码（跟随最新 main）

开发口径直接消费最新 core main；[`../NEXTPAS_CORE.rev`](../NEXTPAS_CORE.rev) 只记录最近一次全量验证的 core rev（`origin/rev/date` 三键，发布取码与追溯用；口径见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) §2.4）：

```bash
origin=$(sed -n 's/^origin=//p' NEXTPAS_CORE.rev)
git clone "$origin" ../nextPas
git -C ../nextPas checkout --detach origin/main    # 跟随最新；复现历史构建改 checkout 记录 rev
make check-core              # 存在性/完整性 + 记录校验（rev 漂移不红，写 build/core-head.txt）
```

### 1.2 环境核验

```bash
fpc -iV                       # 期望 3.3.1+
git --version && make --version
```

## 2. 命令

| 命令 | 说明 |
|------|------|
| `code888 version` | 打印版本退出 |
| `code888 help` / `--help` / `-h` | 帮助（含退出码表） |
| `code888 analyze <prompt…>` | **单轮分析**：用 fake provider 跑一个回合，打印最后一条助手消息；可接会话旗标、`--tools`、`--provider <name>`、`--model <name>`、`--effort low\|medium\|high` 与 `--format plain|json|jsonl`（非交互事件流）、`--allow/--deny <class…>`（权限规则参数）、`--output-last-message`、`--local`（L2-A：bare + plain 且 daemon 可达时经 UDS 走 daemon turn，两步暖加载 + 本地兜底；`--local`/json 系/override 旗/显式 `--config` 在场走本地） |
| `code888 tui` | **真终端交互式 TUI**：三区 + slash 菜单 + 会话 picker（真实入口 src/code888.cli.pas:229-232/414-417，M13 S23，grok-night 主题；`/model` 列出/切换模型与推理强度；`/theme [list\|<name>]` 热切换主题并持久化；`/sessions` 打开只读会话名册并按 Id 过滤/恢复；`/mcps [list\|status]` 查看 MCP server/工具快照；`/rewind [<n>]` 保留前 n 个 user turn（0 = 全丢）；`/quit` 退出回 0）；无可用终端 → 退出 2 |
| `code888 server lsp --stdio` | **LSP 服务**（stdio 传输；VSCode 插件用）。无 `--stdio` → 退出 1；`--tools` 开内置工具面 |
| `code888 server daemon [--addr IP] [--port N] [--uds <path>] [--provider <name>]` | **TCP/UDS JSON-RPC 守护**：`--addr` 默认 `127.0.0.1`，`--port` 默认 0（系统分配）；`--uds <path>` 改用 Unix 域套接字（0600，control/ping|status|shutdown）；`--tools` 开内置工具面；`--provider <name>` 显式覆盖 turn provider（R-A5，缺省 fake，名字校验 fail-closed；不带旗标行为零变）；重复 `--addr`/`--port`/`--uds` 或显式空 `--addr`/`--uds` → 退出 1；`--uds` 与 `--addr`/`--port` 同传 → 退出 1（UDS 恒胜，addr/port 会静默失效） |
| `code888 server schema [--out <path>]` | 输出 JSON-RPC JSON Schema；`--out` 指定文件（写后打印路径），缺省打印到 stdout；重复 `--out`/显式空值 → 退出 1；落盘失败 → 退出 2（无 backtrace） |
| `code888 doctor` | **环境自检**：core 路径 / 构建 / 密钥 / config 层链诊断；`--format json` 输出 schema 化 |
| `code888 models [--provider <name>] [--format plain\|json]` | **模型目录**（A03a）：builtin 表列 provider/model/context/max output/effort/能力/价格/来源/默认；`--provider` 接受族别名（claude→anthropic、openai→openai_compat），未知 provider → 退出 1；未知模型仍透传（catalog 不做路由门）；`--format json` 输出 schema v1 |
| `code888 usage [--session <id>] [--format plain\|json]` | **usage/cost 查询（A05/A05c/A05g）**：本地只读汇总会话 `usage_update` 事件（input/output/total/cache-read/cache-write/reasoning/cost_nanos/cost_source/turns/unknown）+ `budget_known/budget_remaining_*` 与 `budget_tokens_used/budget_tools_used/budget_tokens_limit/budget_tools_limit`（会话 meta 持久限额/已用主源，`remaining=limit-used`；旧会话回落最后 `budget_updated` 快照；resume 恢复已用、不重置账户；成本估算按 catalog cache-read/cache-write 单价，0 价回退 input）；`--session` 省略取当前 workspace 最近会话，无会话 → 零数值 + `unknown=true`；`jsonl`/未知旗 → 1；零网络、不写会话 meta |
| `code888 bg start\|list\|logs\|attach\|stop\|rm\|respawn\|send` | **后台会话（R01）**：daemon 持有 turn，客户端退出后继续；`start --session <id> --text <prompt> [--root]` 返回 jobId；`list` 状态；`logs/attach` 回放原始 JSON-RPC 事件（attach 跟到终态）；`stop` 幂等取消；`rm` 仅终态；`respawn` 同会话重跑；详见 [`cli/BG.md`](./cli/BG.md) |
| `code888 acp` | **ACP v1 stdio（I01a golden）**：newline JSON-RPC；initialize/session-new/load/prompt/cancel/update；真实客户端/权限/流式仍 OPEN，见 [`ide/ACP.md`](./ide/ACP.md) |
| `code888 permission rules` | **权限审计导出**：D33 行协议（profile/rules/learned/external_ask/doom_threshold），M11 `--allow/--deny` 优先；恒退出 0；多余参数/非 plain `--format` → 退出 1 |
| `code888 permission explain --tool <name> [--class C] [--input S] [--mode M]` | **权限解释（F01）**：纯裁决、零执行零落盘；输出 `tool/class/mode/profile`、`allowed/need_confirm/trusted`、`source/rule`、`reason`；`--class` 省略按工具名推断；全局 `--profile/--allow/--deny` 参与；退出 0，缺 `--tool`/坏 class/未知旗/非 plain → 1 |
| `permission.mode`（配置） | **模式（F01）**：`manual`（默认人工确认）/`accept-edits`（根内写自动放行、根外与 `.git`/`.code888` 仍确认）/`plan`（写/执行/网络全拒）/`dont-ask`（需确认即拒）/`bypass`（除 deny 规则与受保护路径外放行免问）/`auto`（manual + 可选 reviewer，默认关）；未配置保持 0.2.0 profile 行为；项目层禁写 |
| `code888 completion bash|zsh` | **shell 补全脚本生成** |
| `code888 mcp list [--format plain\|json]` | **MCP 工具目录**（T-24）：按 `mcp.servers` 启动装配（连接/握手/`tools/list`）后逐行输出 `server__tool`；单 server 失败仅 stderr，不拖垮其它 server；未配置输出 `no MCP tools available`；`--format json` 输出同源 JSON；多余位置参数/`jsonl` → 退出 1；配置非法 → 退出 3 |
| `code888 mcp status [--format plain\|json]` | **MCP server 状态**（T-24）：逐行 `name state=… ready=… connected=… tools=N allow=… command=…`；未配置输出 `no MCP servers configured`；退出码口径同 `mcp list` |
| `code888 worktree list` | **托管树列表**：cwd 所在仓库 `.code888/worktrees/` 注册表，`id  path` 逐行（v1 仅 plain；树内启动自动归一主仓；多余位置参数 → 退出 1） |
| `code888 worktree create <name> [--ref <ref>] [--materializer linked|copy|cow|auto]` | **建托管树**：缺省 `--materializer auto`（=linked）；重名自动加后缀；打印 `created <id> <path>`；坏 ref → 退出 2；重复 `--ref`/`--materializer` → 退出 1；显式空值 → 退出 1（与缺省 auto 区分） |
| `code888 worktree remove <id>` | **删托管树**：未知 id → 退出 1；打印 `removed <id>` |
| `code888 worktree apply <id> [--mode commits\|patch\|dirty\|three_way]` | **应用托管树**：缺省 `commits`（ worktree 内 staged 变更提交）；`patch` 落盘 `.code888/patches/<id>.patch`；`dirty` 默认禁用 → 退出 2（附启用提示）；未知 id → 退出 1；重复 `--mode`/显式空值/坏词面 → 退出 1；v1 仅 plain |
| `code888 session rewind --session <id> --to <n>` | **回滚到第 n 个 user turn（T-32）**：保留前 n 个 user turn，`0` = 全丢；只追加 `checkpoint_rolled_back` 标记与 pre-rollback 点，不改写 `events.jsonl`；plain `rewound … dropped=… kept=… fs_restored=0 git_restored=0`，`--format json` 同字段；退出 0/1（用法/未知/越界/无可回滚）/2（损坏或回滚失败） |
| `code888 session recover --session <id> [--retry <turn> \| --abandon <turn>]` | **崩溃续跑（T-32）**：缺省列出 kill -9 后未收尾 turn（`tN messages=… latest=… prompt_cut=… prompt=…`；`--format json` 同字段）；`--retry <turn>` 仅限末条 intent，折叠残留消息后以独立进程重跑原始 prompt 并回传退出码；`--abandon <turn>` 幂等退役；退出 0/1（用法/未知/无此 turn/门禁拒绝）/2（损坏或 journal 读写失败）；`jsonl` → 1 |
| `code888 session replay <id> [--list] [--turn <assistantId>] [--verify] [--all] [--against-session]` | **确定性重放（R906/R907）**：零网络重折已录模型流并逐字节校验；`--list` 列记录（`seq=… turn=… site=… deltas=… bytes=… truncated=…`，json 信封 `{"session","recordings":[…]}`）；缺省/`--verify` 成功 `ok turn=… deltas=…`；不一致 `mismatch at byte …`；`--all` 全量校验（成功 `ok turns=N`，json 带 results）；`--against-session` 追加与 `events.jsonl` 真源对账（`durable_mismatch` / `not_in_track`）；退出 0（通过/列表）/1（用法/缺席/不一致）/2（记录损坏）；`jsonl` → 1 |
| `code888 session delete <id> --yes` | **删除单个会话（P02）**：破坏性操作必须 `--yes`（缺省退出 1，零改动）；跨 workspace 按 id 定位；持有 `.session.lock` 租约的活跃会话拒绝（退出 2，零改动）；成功打印 `deleted <id> (<bytes> bytes)`；原子删除会话目录（含 checkpoints）并清理索引缓存，审计落 `sessions/gc-audit.jsonl`（0600）；未知 id → 1 |
| `code888 session gc [--dry-run] [--older-than 7d] [--max-size 1g] [--yes]` | **会话保留/GC（P02）**：无 `--older-than`/`--max-size` → 1；非 `--dry-run` 必须 `--yes`（缺省 1，零改动）；`--older-than` 按 `updated_at` 年龄（支持 `s/m/h/d/w`，`>=` 命中）；`--max-size` 按会话目录总量从最旧开始删到上限（`k/m/g`，1k=1024）；活跃租约与时间不可知会话永不被删（上限不可达时明确 warning）；`--dry-run` 只打印 `would delete …` 与汇总且零写盘零审计；执行输出 `gc: deleted=… bytes=… keep=… remaining=…`，退出 0/1/2 |
| `code888 session verify --session <id> [--repair-plan\|--apply]` | **完整性体检 / 显式修复（R910/R913）**：只读报告 events/meta/idx/飞行记录/journal 五面；`--format json` 出结构化 findings；退出 0 健康 / 1 用法/缺席 / 2 数据损坏；坏行不静默跳过；`jsonl` → 1。`--repair-plan` 列出可修项且**零写**，`--apply` 才写（先备份 `.corrupt`）；只修半写尾行与坏 `events.idx`，中段坏行/备份已存在等一律拒修退出 2；两旗标互斥、重复 → 1。**R914**：第六面工具 intent-commit 台账——工具执行前的 intent 已 fsync 落盘、结果进事件轨后才 commit；崩溃后残留「in-flight 未决」会显式列出 `call`/`tool`/`params_hash` 并提示人工对账（warn，退出 0），绝不自动重放或谎报已执行；台账坏档 → 退出 2。**R916**：`session recover --retry`（用户显式批准重跑）会把旧未决标为 `supersede`，`verify` 不再永久挂 warn，但明示「副作用状态仍未知、非已提交」。**R921**：`--format json` 修复模式（`--repair-plan`/`--apply`）只输出一个 JSON 修复信封（可直接 `json.load`），`ok` 与退出码一致。**R922**：修复不再因「飞行记录坏头 / journal 坏行」等非真源错误被误拒（仍会如实报会话不健康 `ok=false rc=2`），`--apply` 后复跑必含工具台账面 |

### 2.1 会话旗标（全局，互斥，可与子命令组合）

| 旗标 | 语义 |
|------|------|
| `-r, --resume <id>` | 载入**已存在**会话；不存在 → 退出 1；损坏 → 2 |
| `-c, --continue` | 续最近会话（按工作区键）；无 → 1；损坏 → 2 |
| `-s, --session-id <id>` | 有则载，无则建（按工作区键） |

### 2.2 其它旗标

- `--config <path>`：显式配置（任意位置；重复/缺值 → 1；加载/校验失败 → 3）
- `--tools`：装配 Phase 3 工具集（仅 analyze 与 `server lsp`/`server daemon` 消费；域外带旗 → 退出 1；exec 仍受白名单裁决）
- `--format plain|json|jsonl`：非交互输出格式（analyze 全支持；doctor/models/session list/session state/session rewind/session recover/session replay/session verify 仅 plain|json，jsonl → 退出 1；session delete/session gc 仅 plain；worktree v1 仅 plain，显式传 json/jsonl → 退出 1；其余命令带非 plain `--format` → 退出 1；重复 `--format` → 退出 1）
- `--allow/--deny <class…>`：权限规则参数（analyze、`permission rules` 与 `permission explain` 消费，映射 PermissionClass；空 = 全拒不变；域外带旗 → 退出 1）
- `--output-last-message`：只打印末条 assistant（B177：解析即剥离，plain 缺省本就只打末条；analyze 外带旗 → 退出 1）
- `--provider <name>`：模型供应商（B186：`fake|anthropic|openai|openai_compat|openai_responses|replay`；analyze / workflow run / TUI / **server daemon**（R-A5）消费，缺省 fake；未知名/缺 key/显式空 → 退出 1；真供应商密钥走 `CODE888_*_API_KEY` 环境变量；B188：生效名记入会话，同会话续跑（`-c`/`-r`/`-s`）omit 即继承不断模型，显式与记录冲突 → 退出 1）。**`server daemon --provider` 是显式旗标**：`CODE888_PROVIDER` env-only 不劫持 daemon 装配（R-A4 负向门），坏名由 `ResolveNamedProvider` fail-closed；不带旗标时 daemon 仍 fake 兜底逐字不变。
- `--model <name>`：模型名（T-23：analyze 与 `tui` 消费；空值/重复 → 退出 1）。支持 `family/model` 或 `family:model` 限定形式（如 `openai/gpt-4o`），限定族必须与当前 provider 一致；裸模型名按族前缀推断（`claude*`/`gpt*`/`o1*`/`o3*`/`o4*`/`chatgpt*`/`gemini*`/`grok*`），与当前 provider 不符即 fail-fast（退出 1，附可用模型清单）
- `--effort <low|medium|high>`：推理强度（T-23：analyze 与 `tui` 消费；空值/重复/非法值 → 退出 1）。OpenAI chat 上送 `reasoning_effort`，OpenAI Responses 上送 `reasoning.effort`；Anthropic 无对应 wire 字段（选项保留、不上送）。三级来源优先级：CLI 旗标 > 会话内 `/model`/meta > 配置文件/env > provider 缺省；`-r`/`-c`/`-s` 续跑时继承会话记录的 model/effort，CLI 显式值覆盖并回写 meta
- `--local`：强制本地直跑（L2-A D1：仅 analyze 消费，在场永不拨 daemon；缺省 bare + plain 且 daemon 可达时走 daemon turn；域外带旗/重复 → 退出 1）
- `model.small_provider`：config 键（P2 刀 12：cheap 路提供方名，仅 analyze 消费；未配则压缩走主路；坏名 → 退出 1；例：`[model]` 下 `small_provider = "fake"`）
- 韧性供给链 config 键（R-series：`provider.retry_max/_initial_delay_ms/_max_delay_ms` 重试预算；`provider.fallback` 名单（`["openai_compat"]` 形，主路故障时切换，坏名跳过）；`provider.rate_per_second/_burst/_max_wait_ms` 客户端限流（`rate>0` 才开启）；`provider.hedge_delay_ms` 对冲延迟（`>0` 才开启，主路超期并发第二路取先达，**双倍 token 成本由本 opt-in 表达，事件可审计**）；零配置行为零变化）
- `--stdio`：LSP 传输旗标（仅 `server lsp` 有意义）

## 3. 退出码

| 码 | 含义 |
|----|------|
| 0 | 成功 |
| 1 | 用法错误 / 缺 resume 目标 / 未知命令 |
| 2 | 运行时错误 / 会话损坏 / 未实现 |
| 3 | 配置错误（`--config`/自动发现 TOML 加载、解析、schema 校验失败；含 `mcp.servers` JSON/字段非法） |
| 4 | doctor 自检发现环境问题 |
| 5 | completion 生成失败（shell 不支持） |

## 4. 概念速览

- **会话** = 一个 agent 对话的持久化跟踪，落盘在 `<CODE888_HOME>/sessions/<workspace-key>/<id>/`（默认 `~/.code888`）。权威数据 = `events.jsonl`（一行一事件）。
- **workspace-key** = 工作区逻辑根的编码，决定会话分桶；`-c` 按它找最近会话。
- **默认 provider 是 fake**（本地脚本回复，零网络、零成本）——跑通全流程用，不接真 LLM。`analyze --provider anthropic|openai` 切真供应商（需对应 `CODE888_*_API_KEY`，缺 key → 退出 1）。TUI 按同样 env 规则自动装配（B193：生效名记入会话，env 变化后重进在状态条给 drift 告知）。
- **首启向导（A04，0.3.0）**：`code888 init` 检测 OS/TTY/网络，交互选 provider/model/profile，真 provider 走 A01 隐藏输入登录；最小 config 先写临时文件、schema 校验、fake smoke 通过后原子 rename（失败不改旧配置）；`--non-interactive` 供 CI 写 fake 配置，`--force` 先备份 `config.toml.bak`；本地 `tui` 首次无配置时自动跑向导（`CODE888_NO_ONBOARD=1` 关闭）。
- **只回滚最后一个 turn 的文件（R189）**：`code888 session undo --session <id> --yes`
  按该 turn 工具结果的 `file_changes` 逆序恢复（create→删除、update/delete→写回
  旧文），前序 turn 的改动保留；不带 `--yes` 只出计划。缺旧文/路径逃根/symlink/
  当前内容已被改动（未 `--force`）一律拒绝，不做半截恢复。
- **导入别家配置（R185）**：`code888 init --import opencode` 只读
  `~/.config/opencode/opencode.json`（或 `$XDG_CONFIG_HOME`），取默认
  `model` 与对应 provider 的 `baseURL`，写 code888 config（0600）；key 仅在
  显式导入时写入 0600 secret store，永不打印。无模型时的 fake 引导也会提示
  `found opencode config: … import it: code888 init --import opencode`。
  只支持带 `baseURL` 的 OpenAI 兼容 provider；native provider 会具名拒绝。
  同一命令还会导入 opencode 的 **local/stdio** MCP server（command/args/env）
  到 `mcp.servers`；remote/disabled/非法项计数跳过。
- **登录（A01，0.3.0）**：`code888 login <provider>`（TTY 隐藏输入；自动化 `--api-key-stdin`）把 key 写入 OS keyring，无 keyring 时回退 `~/.code888/secrets/` 0600；`code888 auth status --format json` 只报 provider/source/scopes/expires_at/healthy；`logout` 清本地；`auth migrate-keyring` 把文件回退迁移到 keyring（store-first）。环境变量与 `provider.key_file` 继续优先于登录存储。设备码登录仅对 `CODE888_AUTH_DEVICE_URL` 等私有网关 seam 开放（0.3 官方 provider 走 API key）。
- **真 provider 链路（R-B1，2026-11-10）**：`openai_compat` / `openai_responses` / `anthropic` / `gemini` / `grok` 走真 HTTP 出站 + 真 SSE 解析，密钥经 `CODE888_*_API_KEY`；`CODE888_OPENAI_BASE_URL`（及 `CODE888_CLAUDE_BASE_URL` / `CODE888_GEMINI_BASE_URL` / `CODE888_GROK_BASE_URL`）可覆写服务地址，`CODE888_OPENAI_STREAM=1` 开活流出站。本地 mock LLM server 已证明「真 HTTP POST `/v1/chat/completions`（Bearer + JSON）→ 真 SSE `tool_calls` → 工具真写盘」全链路（`scripts/check_real_llm_wire.py`，零公网零真 key）。换真厂地址 + 真 key 即生产路径；换前的诚实状态见 `docs/ARCHITECTURE-BENCHMARK.md` §7。
- **一次配好、下次自动用（R-B3，2026-11-10）**：把端点写进用户级 `$CODE888_HOME/config.toml`（默认 `~/.code888/config.toml`），**密钥只存单独文件（0600）、配置只存路径**（借 codex `env_key` / opencode `auth.json` 的「配置/凭据分离」共识），此后**无需 export 任何 env** 即可跑真 LLM：
  ```toml
  provider.name = "anthropic"        # 所选 provider（init 自动写入；R72）
  provider.base_url = "https://your-endpoint/v1"
  provider.key_file = "/home/you/.code888/provider.key"   # chmod 600
  provider.model = "your-model"
  provider.stream = "1"
  ```
  `provider.name` 记录「我选了哪家」，`code888 init` 会自动写入；缺省时回落 `--provider` > 环境变量 > `fake`。该键**禁项目层覆盖**（与 `base_url` 同类：项目层改它就能把请求与凭据引向别家）。
  `provider.key_file` 权限非 0600 → 启动 `error: config: provider.key_file must be 0600` 退出 3、零网络请求；文件缺席/空同样具名拒（fail-closed，不静默吞）。该键**禁项目层覆盖**（防项目把密钥路径指走）。零配置时显式 `--provider openai_compat` 仍按「缺 key」fail-closed，不带 `--provider` 才 fake 兜底——旧行为零变。端到端门 `scripts/check_provider_config_wire.py`（`FULL=1 make check-provider-config-wire`）：POS 零 env 自动装配 + NEG1 0644 拒 + NEG2 缺配置 fail-closed，全用本地 mock、零公网零真 key。规划单源见 `docs/plans/PLAN-0.2-provider-config.md`。
- **工具默认关闭**（analyze / server 均以 `--tools` 打开）；Exec 为受控例外，须白名单（配置语境），默认空 = 全拒。

## 5. 快速上手

```bash
# 构建
make code888

# 版本验收（期望形如 code888 0.3.0 (dev, <sha>, core <sha>, fpc 3.3.1, <date>)；双跑一致）
./build/bin/code888 version
./build/bin/code888 version
./build/bin/code888 --help | head

# 单轮分析（fake provider）
./build/bin/code888 analyze "简述这个仓库的结构"

# 用显式会话 id 多次分析（累积历史）
./build/bin/code888 -s demo analyze "第一步"
./build/bin/code888 -s demo analyze "继续"

# 续最近会话
./build/bin/code888 -c analyze "然后呢"

# LSP（VSCode 客户端用）
./build/bin/code888 server lsp --stdio

# TUI（真终端交互；/quit 退出）
./build/bin/code888 tui

# TCP 守护（阻塞常驻；默认 127.0.0.1 + 系统分配端口）
./build/bin/code888 server daemon
```

### 5.1 安装（PREFIX/DESTDIR 暂存冒烟）

```bash
stage=$(mktemp -d)
make install DESTDIR="$stage" PREFIX=/usr/local
"$stage/usr/local/bin/code888" version   # 与构建树 version 一致
rm -rf "$stage"
```

### 5.2 编辑页快捷键（TUI 右栏）

| 键 | 行为 |
|---|---|
| `Ctrl+Space` | 手动打开补全（空前缀也开，清除 Esc 抑制） |
| 直接输入 | 标识符前缀 ≥2 字符自动开补全；`CODE888_TUI_EDIT_COMPLETE_AUTO=0` 关闭自动开 |
| `(` `[` `{` `'` `"` | 自动成对插入；紧邻同类闭符时只跳过；有选区时包裹选区（单撤销步） |
| `Backspace` | caret 两侧恰为同型空对时一次删两字符（单撤销步）；其余走原删除语义 |
| `↑` `↓` / `Ctrl+N` `Ctrl+P` | 弹层内移动选中（环形） |
| `PgUp` `PgDn` | 弹层内按页移动 |
| `Tab` `Enter` | 接受选中候选（整文替换，单撤销步）；片段插入模板全文，caret 落首个占位点 |
| `Esc` | 只关弹层；同一 token 不再自动重开，直到 token 变化或再按 `Ctrl+Space` |
| `←` `→` `Home` `End` `Ctrl+A` | 先关弹层，再走原移动/选择语义 |
| `Ctrl+Home` `Ctrl+End` | 跳到文档首/尾 |
| `Ctrl+Shift+Home` `Ctrl+Shift+End` | 扩选到文档首/尾 |
| `Ctrl+←` `Ctrl+→` | 按词左/右移 |
| `Ctrl+Shift+←` `Ctrl+Shift+→` | 按词扩选 |
| `Ctrl+Backspace` `Ctrl+Delete` | 删前/后一个词 |
| 鼠标滚轮 / 左键 | 弹层内滚选中；点行 = 选中并接受；点外部 = 关闭 |

补全候选来自 Pascal 关键字、内置片段与当前文件词（以 caret 为中心最多 256 KiB
窗口，最多 200 条）。弹层内右列标注来源（`关键字` / `片段` / `本文件`）。内置片段
为 `if … then`、`for … do`、`while … do`、`procedure …`，接受时插入多行模板并
把 caret 放到首个占位点。自动配对在单行字符串/注释内不生效（跨行块注释不追踪，
换行后可能多配一次）；粘贴按原文进入，不触发配对。参数提示在 caret
位于 `Name(` 内且本文件能解析到声明时显示在页脚；只读文件接受候选会被拒绝并
提示。

### 5.3 打开 LSP 与语义高亮（命令面板，开箱可用）

编辑器默认**纯本地可用**：不依赖任何外部进程，补全/片段/查找/注释切换/
寄存器/编码/鼠标都照常工作。LSP 诊断、跳转、重命名、格式化、语义高亮与
inlay 虚拟文本默认关（零进程），可在 TUI 里直接打开，无需记环境变量：

1. `Ctrl+Shift+P` 打开命令面板（`Ctrl+K` 是帮助面板，别混淆）；
2. 输入 `LSP` 过滤，面板首项即 **「⚙ LSP 开关」** → 直接按 `Enter`
   （目录里开关排在其它 LSP 动作之前，所以输 `LSP` 后默认选中的就是开关，
   不会误执行「LSP 代码操作」）→ 状态行提示 `LSP 已开启 · server 就绪`；
   若无对应语言的 server，提示
   `未检测到对应语言的 server（编辑器照常可用）`，不会崩、不会卡；
3. 再开面板输入 `语义`，首项即 **「◈ 语义高亮 / inlay 虚拟文本开关」**
   → `Enter` → 状态行提示开/关。语义层只在 LSP 开启且 server 声明能力时生效。

命令面板的 fuzzy 过滤同时匹配命令名与中文描述，所以记「开关」「语义」
「格式化」等词都能直达，不必背 `/editor.*` 内部名。再按一次同一项即关闭；关闭 LSP 会撤掉进程、回落空端口，编辑器继续可用。
同一面板还有既有 LSP 动作：`/editor.codeAction`、`/editor.format`、
`/editor.trimTrailing`。

> 需要开机即启用时，仍可用环境变量 `CODE888_TUI_LSP_ENABLED=1` 与
> `CODE888_TUI_LSP_SEMANTICS=1`；服务器列表用 `CODE888_TUI_LSP_SERVERS`
> （JSON）。命令面板开关与 env 是同一套 `TLspEditorCtl` 状态，不产生第二套
> 配置源。`Alt+P` 开诊断面板、`Alt+D` 跳转定义、`Alt+F` 引用列表、
> `Alt+O` 大纲；详见 `docs/tui/CONTRACT.md` §93–§95。

## 6. 限制与安全默认

- 无公网 LLM 默认 CI；真 provider（OpenAI/Anthropic 协议）已支持但需自配
- Exec 白名单默认空 → **任何命令都不执行**；打开白名单才放行（命令链 `&&`/`;`/`|`/`$()`/`` ` ``/`>` 一律拒绝）
- 写路径受 protected-metadata 保护（`.git`/`.code888` 不可写）
- `analyze` 与 server 共享同一会话存储——不同入口看到同一历史
- `mcp.servers` 配置的 MCP server 是用户显式授权的 stdio 子进程，以当前用户权限执行 `command`；默认空 = 零进程。
  单 server 启动/重连失败只标记该 server（dead + 退避），不影响其它工具与回合

## 7. 容器（默认取 `NEXTPAS_CORE.rev` 固定的 core）

构建口径见 [`../Dockerfile`](../Dockerfile)（默认 `NEXTPAS_CORE.rev` 的 `rev=`；`CORE_REV` 可覆盖，`CODE888_COMMIT`/`SOURCE_DATE_EPOCH` 固定镜像身份）。FPC 3.3.1 必须用仓库 `toolchain-fpc-3.3.1` release 资产（URL + SHA256 双钉）；`nextPas` 为私有仓，默认用 `core_deploy_key` BuildKit secret 做只读 clone（也可 `--build-arg CORE_ORIGIN=https://...` 指向公开镜像源）：

```bash
docker build \
  --build-arg FPC331_URL=https://github.com/dtamade/code888/releases/download/toolchain-fpc-3.3.1/fpc-3.3.1-x86_64-linux.tar.gz \
  --build-arg FPC331_SHA256=46e4889b8045490c718c0da5d98eb23c26c4d9bebbcec0e96921865040ab176d \
  --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
  --build-arg CODE888_COMMIT=$(git rev-parse HEAD) \
  --build-arg SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) \
  --secret id=core_deploy_key,src=$HOME/.ssh/nextPas_deploy \
  -t code888:0.3.0 .
docker run --rm -it -v "$HOME/.code888:/home/code888/.code888" code888:0.3.0 version
```

镜像以 UID 10001 运行；运行时是 scratch 组装的精简 Debian 12 rootfs（约 105 MB，保留 shell/coreutils/git/ca-certificates，无 apt/dpkg/perl），`HEALTHCHECK` 跑 `code888 version`。`CODE888_COMMIT` 与 `SOURCE_DATE_EPOCH` 缺失会在 build 阶段 fail-closed；发布构建可用 `--build-arg RUNTIME_IMAGE=debian:bookworm-slim@sha256:<digest>` 固定 base。

## 8. 离线包（可复现 tar）

```bash
make package                       # 产物 build/code888-<version>.tar.gz
tar -tzf build/code888-*.tar.gz    # 成员：code888 LICENSE CHANGELOG.md NEXTPAS_CORE.rev
tmp=$(mktemp -d) && tar -xzf build/code888-*.tar.gz -C "$tmp" && "$tmp/code888" version && rm -rf "$tmp"
make package                       # 重打一次，sha256 逐字节一致（mtime 取 NEXTPAS_CORE.rev 的 date，GZIP=-n）
```

发布前跑 `make release-check`：其中第 7 节要求 core 检出干净且有 git 元数据（脏树/解包树在此红属预期——
只有干净检出才能从 `origin/main` 复现记录里的 rev；日常开发不受此约束，见 bridge §2.4）。

## 9. 配置键

新增配置面按单源维护：`src/code888.config.pas` 的 `ExtendedConfigKeySpecs` 同时给出键名、类型、
默认值、范围/枚举与说明；`code888.cli.support.BuildCliConfigSchema` 据此生成校验 schema，
env overlay 白名单按同一张表放行。来源优先级：env（`CODE888_` 前缀，键内 `.` 写 `__`）
> 项目/用户配置文件 > 规范默认值。未知键在默认校验中容忍；strict 校验（`Validate(schema, True)`）
报错并以退出码 3 终止。

<!-- code888:config-keys:begin -->
| 键 | 类型 | 默认 | 说明 |
|---|---|---|---|
| `provider.model` | str | `""` | 默认模型；空 = 由 provider 缺省决定 |
| `provider.name` | str | `""` | 所选 provider 名（`init` 自动写入）；空 = `--provider` > 环境变量 > `fake`；禁项目层覆盖 |
| `provider.effort` | str | `""` | 推理强度；`low`/`medium`/`high`，空 = 缺省 |
| `provider.base_url` | str | `""` | OpenAI 兼容端点 base URL（R-B3）；空 = 沿 env/缺省 |
| `provider.key_file` | str | `""` | API key 文件路径，只存路径不存密钥、须 0600、禁项目层覆盖（R-B3） |
| `provider.stream` | str | `""` | 活流出站开关 `1`=开（R-B3）；空 = 沿 env/缺省 |
| `context.project_instructions` | bool | `true` | 是否装配项目指令文件（AGENTS.md 等） |
| `context.max_bytes` | int | `65536` | 项目指令装配上限（字节，0..1048576） |
| `mcp.servers` | str | `""` | MCP 服务器 JSON 数组（`name/transport/command/args/env/allowlist`）；空 = 未配置 |
| `workflow.enabled` | bool | `false` | 工作流引擎开关 |
| `workflow.max_steps` | int | `0` | 单次工作流步数上限（0..100000；0 = 引擎缺省） |
| `session.checkpoint_per_prompt` | bool | `false` | 每轮提示后自动 checkpoint |
| `tui.theme` | str | `grok-night` | TUI 主题；`grok-night`/`obsidian`/`atelier`/`catppuccin-mocha`/`tokyo-night` |
| `tui.animations` | bool | `true` | TUI 动画开关 |
| `tui.reduced_motion` | bool | `false` | 减少动态效果（spinner 静态、动画门关闭） |
| `tui.mouse` | bool | `true` | TUI 鼠标支持开关 |
| `tui.scroll.step` | int | `3` | 滚轮单步行数（1..100） |
| `tui.frame_min_interval_ms` | int | `16` | 帧最小间隔毫秒（0..1000；0 = 不限） |
| `tui.frame_max_units` | int | `0` | 单帧最大脏单元数（0..1000000；0 = 不限） |
| `tui.editor.line_numbers` | bool | `true` | 编辑页行号 |
| `tui.editor.sign_column` | bool | `true` | 变更标记列 |
| `tui.editor.gutter_pad` | int | `1` | 行号块与正文间空白列（0..8） |
| `tui.editor.tab_width` | int | `4` | tab 显示宽（1..16；编辑器与 scrollback 同源） |
| `tui.editor.cursorline` | bool | `true` | 当前行底色 tint |
| `tui.editor.colorcolumn` | int | `0` | 第 N 列底色提示（1-based；0 = 关） |
| `tui.editor.eol_marks` | bool | `false` | 行尾 ↵ 标记（末视觉段、非文件末行） |
| `tui.editor.wrap` | bool | `true` | 软换行 |
| `tui.editor.scrolloff` | int | `0` | 光标距视口边最少保留行（0..100） |
| `tui.editor.highlight_max_lines` | int | `0` | 高亮行帽下调值（0 = core 硬顶 10000） |
| `tui.editor.color.gutter` | str | `""` | gutter 行号前景色（`#rrggbb`；空 = 主题） |
| `tui.editor.color.gutter_current` | str | `""` | 当前行行号前景色（空 = 主题） |
| `tui.editor.color.cursorline` | str | `""` | 当前行底色（空 = 主题） |
| `tui.editor.color.colorcolumn` | str | `""` | colorcolumn 底色（空 = 主题焦点层） |
| `tui.editor.color.eol` | str | `""` | 行尾标记前景色（空 = 主题） |
| `tui.editor.color.sign` | str | `""` | 变更标记前景色（空 = 主题） |
<!-- code888:config-keys:end -->

上表由 `make test-config` 中的 `T-25 key table single source` / `T-25 docs key table` 两组门测
同时校验代码键表与本表、`docs/config/CONTRACT.md` §20 的一致性；增删键必须先改
`ExtendedConfigKeySpecs`，再同步本表与契约。

`provider.model` / `provider.effort` 的生效值按三级来源解析：CLI `--model`/`--effort` > 会话内
`/model` 与 meta 记录 > 本表配置/env > provider 族缺省。`/model`（无参）列出当前 provider、
生效模型、强度与族内可用清单；`/model <name> [effort <low|medium|high>]` 在会话内切换并回写
meta，下一轮请求即生效。`/model effort <v>` 只改强度、模型保持；省略 effort 时强度保持；
`/model default` 清除会话模型选择并回落下一级来源。切换目标校验失败时不改动现状并给出
原因/可用清单。状态行 `model` 段显示生效模型与强度（`/status` 可把 `model` 加入段集）。

`/theme`（无参）打开主题选择器：`↑/↓`、`Home/End` 移动即实时预览，`Enter` 应用并写入
`$CODE888_HOME/config.toml` 的 `[tui] theme`，`Esc` 还原进入前主题。`/theme list` 列出
当前值与五套规范名；`/theme <name>` 直接切换并持久化（大小写、连字符/下划线/空格容忍，
短名 `grok`/`mocha`/`tokyo` 可用）。持久化失败时主题仍在内存生效，状态行给出原因，
原配置文件保持不变。环境变量 `CODE888_TUI__THEME` 仍在启动时覆盖配置终值。
带 `--config <path>` 启动时主题按显式配置解析；`/theme` 的持久化仍写
`$CODE888_HOME/config.toml`，显式层下次启动仍会覆盖该值。

`/sessions`（无参）打开当前工作区的只读会话名册：标题为 `roster [N]`（过滤时追加
`filter=<串>`），`↑/↓` 移动，键入字符按会话 Id 过滤，`Esc` 第一下清过滤、第二下关闭，
`Enter` 恢复选中会话并关闭。当前会话行以 `● ` 前缀标出；选中当前会话按 `Enter` 只提示
`sessions: 当前会话已在视图` 并关闭，不重开。名册在打开时读一次 `ListRecent` 只读快照，
不轮询、不建线程；快照缺席或读失败分别提示 `sessions: list unavailable` /
`sessions: read failed`。空库显示 `(no sessions yet)`，过滤无命中显示 `(no matches)`；
恢复走既有 `efResumeSession` 路径。

### 联网检索与图片（明确边界）

本版**不提供 `web_search`（联网检索）工具**：联网只经 `FetchUrl` 取 http/https 文本，
由 `tools.net_allowed_domains` 白名单、denylist 与只读档位三道闸裁决（空白名单 = 全部
拒绝），模型需要网页时请直接给出 URL。对照实现（codex/opencode/grok-build）均有检索面，
本仓把「接入检索」列为后续方向，不在本版承诺。

图片输入：TUI 内粘贴剪贴板图片（或粘贴本身就是图片路径的文本）会生成
`[Image #N: path]` 占位符，随消息作为 image part 上行（PNG/JPEG/GIF/WebP，经
OpenAI/Anthropic 适配器编码）。模型侧不提供读取任意本地图片文件的工具，
`ReadFile` 只读文本。

### 设置面板（`Ctrl+,`，只读）

`Ctrl+,` 打开设置面板，按分类列出已接线的 `tui.*` 键、说明与**当前生效值**（`键 = 值`）。
面板只读：值来自启动时解析的配置终值（`config.toml` 或 `CODE888_TUI__*` 环境变量），
改值请编辑配置后重启。`tui.theme` / `tui.animations` / `tui.reduced_motion` /
`tui.mouse` / `tui.scroll.step`
五键均在运行时生效；`tui.theme` 另有 `/theme` 选择器可热切换并持久化。面板不再列出
无消费者的历史键。

### 工作流（`workflow.*`）

工作流是仓库内的声明式 JSON，不是脚本：`<repo>/.code888/workflows/<name>.json`，形状
`{"name":"demo","description":"…","phases":[{"title":"gather","detail":"…"}]}`。每个 phase
执行一次独立的运行时 turn，顺序推进；`workflow.max_steps` >0 时为 phase 数绝对上限（0 = 不额外限步，引擎硬顶 64）；
超过生效上限在调用模型前直接失败，不截断已声明的 phase。

```bash
code888 workflow list                    # 规格列（name phases=N path；坏文件以 ! 行标出）
code888 workflow run demo --provider fake
code888 workflow status demo             # 只读最近一次运行（不建会话）
```

`workflow.enabled=false` 时 `run` 直接退出 1 并说明开关，不产生模型调用或会话事件；
`list` / `status` 仍可只读使用。运行绑定的会话缺省为 `workflow-<name>`，可用 `--session <id>`
覆盖；`--file <path>` 允许运行仓库外的规格文件。TUI 内对应 `/workflow [list|status [name]|run <name>]`，
run 异步执行，Esc 取消会在步边界落 `run_cancelled`。

### 项目指令装配（`context.*`）

每次出站请求前，runtime 会在消息序列最前面放**一条**系统消息：稳定系统提示（角色、工具使用与
安全边界）+ 项目指令。项目指令按目录链从仓库根逐层加载到当前工作目录，每层读取 `AGENTS.md`；
同目录存在 `CODE888.override.md` 时以它取代该层的 `AGENTS.md`（空文件也算取代）。链条在仓库根
终止，不会读到根之上的目录。

`context.max_bytes` 约束项目指令段的总字节数（默认 65536，0 = 不限）：超限时按 UTF-8 边界裁剪并
写入显式标记 `[code888: project instructions truncated to N bytes by context.max_bytes]`；单文件
超过 4 MiB 只读前缀并标注 `[code888: file truncated at N bytes]`。`context.project_instructions=false`
时不加载任何项目指令，也不注入系统消息（与未实现该能力前的请求一致）。

生效范围：TUI、`analyze`、server 与 subagent 共用同一个装配结果；压缩摘要、优化与 subagent 安全
复核等内部工具调用不经过该注入点。文件按 `path`+`size`+`mtime` 缓存，命中只做 stat。

### 5.4 崩溃后恢复未保存的编辑

编辑器每 2 秒对**脏面**做一次原子快照（内容未变不重复写，1MiB 快照
实测 7–16ms，不进逐键输入路径）。进程被 `kill -9`、断电或崩溃后，
下次启动 TUI 会在状态行提示「检测到上次未保存的编辑」：

1. `Ctrl+Shift+P` → 输「恢复」；
2. 选 **「⟲ 恢复上次未保存的编辑」** → 生成一个 `<原文件>.recovered`
   副本，含崩溃前的未保存内容。**原件绝不覆盖**（它可能已被外部编辑器
   改过，覆盖会造成二次丢失）；确认后自行决定如何合并；
3. 或选 **「⊘ 丢弃…恢复记录」** 清掉快照。

保存成功（Ctrl+S）会自动删除对应快照；损坏/超期（7 天）的快照在启动时
自动清理，不会拿半写内容冒充恢复结果。底层验收：`make check-editor-recovery`
（20 轮真 SIGKILL → 全新进程恢复）、`make check-recovery-ui`（真 PTY 端到端）。

### 5.5 选中代码直接问 agent（本仓差异化）

nvim 需要插件 + 外部进程才能把选区交给 AI；code888 的编辑器与 agent 在
**同一个会话**里，可以直接把选中的代码送进一次 turn：

1. 在右栏编辑器里选中一段代码（鼠标拖选或 Shift+方向键）；
2. `Ctrl+Shift+P` → 输「解释」（或「生成测试」「改写」）；
3. 选对应项 → 编辑器把**文件、语言、起止行、选中代码、动作**打成结构化
   上下文，作为一次普通提问发起。状态行会提示「已把选区上下文交给 agent」。

没有选区、未打开文件、选区超过 256 KiB 时都会明确提示并拒绝，不会把
整篇文档偷偷塞进上下文；代码块用 fence 包裹并防 ``` 冲突。结果与普通
对话一样出现在消息流里（当前不生成可直接应用的 patch，见 T7.2 挂账）。

### 5.6 运行时切换编辑器外观

不必改配置文件即可切换编辑页外观：`Ctrl+Shift+P` → 输「外观」→ 4 项：

| 项 | 行为 |
|---|---|
| 「↵ 行尾标记」 | 非末行行尾显示 `↵`，再按一次关闭 |
| 「━ 当前行高亮」 | 光标所在行底色高亮 开/关 |
| 「# 行号」 | 行号栏 开/关 |
| 「┆ 列参考线」 | 0 → 80 → 100 → 120 → 0 循环 |

开关读回当前解析终值（含 config 注入值）后整体回灌，不会把其它配置项
冲掉；切换后行渲染缓存立即失效，行尾标记/高亮不会留下上一帧残影。
