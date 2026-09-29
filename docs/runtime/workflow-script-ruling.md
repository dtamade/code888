# K11 脚本语言裁决书（workflow 三选一）

> 状态：已裁决（2026-09-29）。选项：A 复用 Rhai 经 core 绑定 / B Pascal 子集 /
> C 拒脚本 DSL（数据驱动编排）。结论：**取 C**。Rhai 若后继需走 K0b 反哺排队。
> 前置：remediation K11（脚本裁决先行评审）+ registry L3 行。

## 1. 三仓对照（实读路径与行号）

| 维度 | grok-build | codex | opencode |
|------|------------|-------|----------|
| 落点 | `crates/codegen/xai-workflow/src/{engine,host,journal,meta,run,validate}.rs`（实读） | `codex-rs/core`（实读：无 workflow 引擎；仅 `parallel_tool_calls` + subagent 任务装配） | `packages/opencode/src` + `packages/codemode`（实读：无 workflow DSL；仅 agent mode `primary/subagent` + experimental 后台化） |
| 脚本面 | Rhai：`engine.rs:127 disable_symbol("eval")` + `timestamp/sleep/exit` 注册为必错桩（`engine.rs:128-148`）；`DEFAULT_MAX_OPS=100_000_000`（`engine.rs:23`）；meta 首语句 `let meta = #{...}`（`meta.rs:extract_meta`） | 无脚本：prompt 并行开关 + subagent header（`client.rs:321-354,763-772`），任务即装配，无解释器 | 无脚本：`tool-runtime.ts`（codemode）为宿主装配，调度经 Effect fiber，无解释器 |
| host 通道 | `host.rs:65-112` 枚举 12 种：`Reserve/ReleaseAgentCalls, SpawnAgent, Phase, Log, Telemetry, BudgetQuery, RenderTemplate, Write/ReadScratchFile, GitDiffSince`；`kind()` 字符串单源（`host.rs:114-130`） | 无 host 通道：能力经 tool_spec + approval 键直调 | 无 host 通道：能力经 tool + permission 直调 |
| parallel | `engine.rs:390 ReserveAgentCalls` 先行 + `engine.rs:512-524 MAX_PARALLEL` 帽（`lib.rs:16 MAX_PARALLEL=1024`）+ 取消释预算/失败 null 占位（`engine.rs:559-585,1375-1402,1492-1566`） | 并行=同批 tool_calls 同发，无预算预留 | 并行=多 agent 并跑，无预算预留 |
| journal | `journal.rs:JournalEntry{seq,kind,req_hash,result,at_ms}` + `MAX_JOURNAL_BYTES=64MiB` + `MAX_JOURNAL_ENTRIES=MAX_HOST_CALLS` + `replay/record/covers/prune` + 分叉即 `Divergence` | 无 journal：事件经 `events.jsonl`/`EventV2`（opencode 侧）或 turn 内存 | 无 journal：会话 store 持有，无重放 |
| validate | `validate.rs:validate_script_with_agent_budget` 干跑 + `meta.rs:extract_meta`（名小写连字符/长度帽/Phase 数帽 `MAX_WORKFLOW_PHASES=64 lib.rs:13`） | 无 validate：schema 校验在调用侧 | schema 校验在 `Tool.make decode` 调用侧 |
| pause | `engine.rs:747 pause` + `engine.rs:756 await_user`（hash+replay+record，`engine.rs:760-767`） | 无 pause 令牌：取消三态 + steer/interject | steer/queue 排队，无 pause 令牌 |
| 护栏 | `lib.rs:10-19`：名 64/描述 1024/when 2048/Phase 64/标题 128/明细 1024 + `MAX_HOST_CALLS=10000`（`lib.rs:19`）+ host 调用计数 `engine.rs:61-63` | 步数上限 + doom-loop（本仓 M8 ③ 已有对应物） | 步数上限（本仓 M8 S13 对应物） |

性能/UI 维度锚 grok-build（design-conventions §0.3）：journal 重放与 parallel
预算语义取 grok；脚本引擎不取（见 §2）。

## 2. 三选项比较

| 维度 | A Rhai 经 core 绑定 | B Pascal 子集 | C 拒脚本 DSL（数据驱动编排） |
|------|---------------------|---------------|------------------------------|
| 确定性 | Rhai 可禁 `eval/sleep/exit/timestamp`（grok 已证明），但需 100M ops + 深度帽随引擎走 | 子集可定，但解析器/语义冻结成本自负 | 数据即程序：Phase 列表 + host 调用序列天然确定，无解释器分叉面 |
| 依赖 | 新 core 能力（Rhai 绑定落点 + worktree 隔离，K0b 排队；本轮 core 有他任务改动，不得并行开 worktree） | 零 core 新增，但本仓新增解析器（第二套语言，违反复用优先） | 零 core 新增：`core.fs/json/sync/checksum.fnv64/text.conv` 现货 |
| validate | 复用 grok 形（meta 首语句 + 干跑），但引擎随 core 版本走 | 自写 validate，易与引擎漂移 | validate 即数据校验（名/Phase 数/禁词），与执行同构，零漂移 |
| journal | 复用 grok 形（seq/kind/hash/value） | 同左，但需自定 hash/重放语义 | 同左子集：seq/kind/hash/value + replay/record/covers/prune（本单元 `TWorkflowJournal`） |
| 并行 | 复用 grok 形（Reserve 先行） | 同左 | 同左：`ParallelSpawn` 先 `ReserveAgentCalls(N)` 再逐个 `SpawnAgent`（N>8 拒） |
| 成本 | 大：core 绑定 + 引擎版本跟随 + 沙箱审计 | 中：解析器长期维护 | 小：300 行级编排域，门测 1 文件 |
| 风险 | core main 有他任务占用，worktree 排队阻塞本刀 | 语言冻结后扩展即 breaking | 表达力弱：复杂分支/循环不在本刀（后继若需 Rhai，重走本裁决 + K0b） |

## 3. 裁决：取 C（拒脚本 DSL）

- 借 grok：journal 形状、host 通道名、parallel 预留、pause/await_user、validate
  禁令、常量护栏（Phase 64 / host 10000；parallel 收敛为 8=team/jobs/sched
  agent 上限，拒 grok 1024——Pascal 每 agent 一 OS 线程，50 即 50 线程起步）。
- 借 codex/opencode：无脚本即装配（任务经 `run_agent`/jobs 装配，不经解释器）。
- 拒绝 A：Rhai 绑定需 core 落点（`nextpas.core.agent.eval` 现有但非 Rhai；
  新绑定即新语言运行时，K0b 排队 + worktree 串行，本轮 core 有占用，前置阻塞）。
- 拒绝 B：Pascal 子集是第二套语言，与 reuse-first（复用优先）冲突；冻结成本
  高于数据驱动。
- 后继：若编排表达力不足，凭本裁决重开 A（core 落点与 worktree 句在彼时定，
  走 K0b 排队），本单元 journal/host 名保持兼容（CONTRACT 名冻结）。

## 4. 落点

- 新域 `src/code888.runtime.workflow.pas`（<800 行单文件；超限才拆
  host/journal/run，当前 700 行级不拆）。
- registry 新增 `runtime/workflow` L3 行；`layer-mapping.md` §1 成员列追加。
- `docs/runtime/CONTRACT.md` §3.9 冻结语义（8 通道 CONTRACT 名 + parallel 预留 +
  journal + validate + pause + 三护栏 + 默认关）。
- jobs 薄接线：`JobJournalCovers`（D32 落轨即 journal 条目，不改执行语义）。
