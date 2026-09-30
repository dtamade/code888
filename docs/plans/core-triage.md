# Core 反哺分诊（首轮，2026-09-16）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 归属权威：`docs/nextpas-core-bridge.md` §5（反哺规则）+ §6（反哺流程）。
> 本轮只做裁决与回写：**不改 `src/`、不碰 `nextPas/core`**（后继任务按 §7 串行执行）。
> 对标声明：本次只读核验本仓与 core 源码行证据，未引入 opencode / codex / grok-build 的具体形态断言。

## 1. 范围与方法

分诊对象（整改计划完成标准点名三项）：

| # | 候选 | 本仓现状入口 |
|---|------|--------------|
| T1 | shared-tokens（token 紧凑串 `FormatTokensCompact`） | `src/code888.tui.tree.tokens.pas:17`（正本） / `src/code888.server.superset.pas:121`（本地副本） / `src/code888.tui.tree.pas:184`（薄包装转调） |
| T2 | gate 容器（`TSessionGateTable`） | `src/code888.server.gate.pas:33` |
| T3 | runtime 执行器（`TRuntimeRetry` + `RetryNoteText` / `RetryRemainNow`） | `src/code888.runtime.retry.pas:25` / `:64` / `:66` |

方法：逐项过 bridge §5.2 归属测试（Q1 agent 类型→留；Q2 无 agent 可复用→core；
Q3 复制 core 已有→删复制；Q4 配置形状→留 config/产品侧）。core 侧只读确认有无对应能力。

## 2. 逐项裁决

### T1 shared-tokens → 留 code888（code888 侧单源，后继 tokens-task 落地）

- 本体：`(Int64) → string` 纯函数，无 agent 类型（Q1 本体为否）。
- 口径是产品显示 pin：阈值取 `code888.version` `CODE888_TUI_TOKENS_D1..D4`
 （`src/code888.version.pas:121-124`，1000/1e6/1e9/1e12），half-up 舍入与
  `999999 → '1000K'` 进位属 S42 显示约定（`code888.tui.tree.tokens.pas:1-22`）。
- core 侧确认无此能力：`nextpas.core.text.conv` 全接口无紧凑计数格式化；
  但当前唯一消费者是本产品显示面（tree `tok` 后缀、superset `TokenSummary`），
  参数化 compact 抽象尚无第二消费者，按 YAGNI 不在本轮扩张 core API。
- 本仓现状：`superset.pas:121-218` 存与正本同构的本地副本（注释自认
  “与 tui.tree 同语义”），`tui.tree.pas:184-187` 已是薄包装转调。
  去重归后继 tokens-task（整改计划 §4E：code888 侧 `shared.tokens` 单源），本任务不碰 `src/`。
- 门测锚（后继用）：`tests/tui/test_tree.lpr:660`、`tests/server/test_superset.lpr:69`、
  `tests/review/test_review_fixes.lpr:153`。
- 重审触发器：出现第二个非 agent 消费者，或 `core.text.number` 收敛计数格式化
  → 反哺目标位 `nextpas.core.text.number`（阈值参数化，code888 传 D1-D4）。

### T2 gate 容器 → 留 code888（机制已全量 uses core，无 core 缺口）

- Q1 为是：键是 `sessionId`（agent 会话身份），生命周期是 server 会话社群语义——
  条目懒建、生命周期内不删（`code888.server.gate.pas:30`），过期/上限策略是 server 域决策，
  整改计划 gate-task 已安排在本仓加删除与上限（默认安全防误踢长服）。
- 通用机制零自研：只 `uses nextpas.core.sync` / `nextpas.core.sync.intf`
 （`gate.pas:19-20`），`Mut/Cond/SpinLock` 全来自 core；无第二套并发原语。
- 消费面：`server.daemon.pas:34,319`、`server.agent.pas:81`、`server.facade.pas:64`；
  门测锚：`tests/server/test_daemon.lpr:32,611`、`tests/server/test_agent.lpr:2203` 起。
- 重审触发器：core.sync 若新增 keyed-gate / ticket 排号原语 → 重审迁移。

### T3 runtime 执行器 → 留 code888（策略已映射 core，无 core 缺口）

- Q1 为是：绑定 `TSession`（`AppendEvent`/`NextId`/`MakeSessionStateEvent`，
  `runtime.retry.pas:202-220`）、provider `ELLMError`（`:130-142`）、TUI 重试注记 UX
 （`SetNote` 回调 `:180-199`、`RetryNoteText:64`、`RetryRemainNow:66`）。留 code888。
- 通用策略已在 core 且已映射：`BuildPolicy` 产出 `TRetryPolicy`
  （`runtime.retry.pas:116-128`），与 `nextpas.core.agent.retry.TRetryPolicy.Default`
  同形（MaxAttempts/InitialDelay/Jitter/RetryOn/RespectRetryAfter/MaxTotalRetryMs）；
  `RetryAfter` 钳制走 `LLMClampRetryHintMs`（`:140`），与 core  resilience 同源语义。
- `BackoffMs` 确定性哈希抖动（`:144-178`）是 turn-loop/显示延迟计算，
  与 core `WithRetry` 内时钟注入（`IAgentClock.RandomU64`）退避曲线职责不同，
  不算第二套，不合并。
- 门测锚：`tests/phase1/test_phase1.lpr` K83（`:8975`）、K88（`:9094`）。
- 重审触发器：turn-loop 若改走 core `WithRetry` 装饰器执行 → 重审执行器边界。

## 3. worktree 处置

本轮三项均判定留 code888、**无 `nextpas.core` 改动需求 → 本轮未开 worktree**。
依据：`AGENTS.md` #7（仅 core 改动才开 worktree；只读核验不开）与 bridge §6.2。
core 侧只读确认无冲突实现（无紧凑计数格式化、无 keyed-gate、无缺口），无悬挂事项。

后继一旦触发反哺（见各重审触发器），必须先 `git worktree add` 新 worktree →
core 规范下落地（含 core 侧 CONTRACT/focused 测试）→ 自测 → 合回 main
（对方工作树干净才合）→ 清理 worktree；禁止 main 直改。模板参考
`core/docs/plans/2026-05-30-fafafa-backport.md`（bridge §6.2）。

## 4. bridge 回写与交接

- 回写：`docs/nextpas-core-bridge.md` §6.5（分诊结论表 + worktree 处置）。
- 交接（严格串行，一次一模块）：tokens-task 消 `superset.pas:121` 副本落单源；
  gate-task 本仓容器优化；guard 先行纪律不变。本任务未改 `src/`，零回归面。
- 验证说明：本 worker 无 shell 执行能力，未跑编译/门测；
  上述门测锚点留后继任务执行，CI 以整改计划 §13 钉死集合为准。
