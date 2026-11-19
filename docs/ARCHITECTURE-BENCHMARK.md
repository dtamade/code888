# code888 架构对照（五仓入口与历史分析）

> AGENTS.md §0.3 强制：关键设计必须打开、比较、择优。本文件是**架构层**
> 的对照主源；§0–§7 保留各自日期的三仓/四仓分析，不能当作第五家已完成同口径实测；`docs/reference-codebases.md` §3.x 是**逐刀设计点**的对照。
> 对照对象固定，实现不 `uses` 这些仓。数据来源：四仓本地工作树只读勘探
> （opencode @237a8470 / grok-build workspace / codex-rs 156 crate /
> deepseek-harness @fcc0ad46）+ 本仓 `src/` 实测行数。结论只讲架构，不讲语言优劣。
> **2026-11-09 修订**：加入第四家 deepseek-harness 后，§3「三家都没做好显式
> 状态机」被推翻（它有完整 `Phase` union），已在 §6 更正。
> **2026-11-19 修订**：第五家 t3code 已加入固定对照。手机协同的源码来源与纠错只维护在 [`reference-codebases.md`](./reference-codebases.md) §1.2，执行方案只维护在 [`plans/codeServer888.md`](./plans/codeServer888.md) §6e；原「codex 无多端材料」「t3code 无直连」结论撤回，不据此宣称本仓更优。

## 0. 规模与形态（先别被数字骗）

| 仓 | 组织 | 内核形态 | 前端解耦 | 最大文件 | 千行文件 |
|---|---|---|---|---|---|
| codex (Rust) | 156 crate | `codex-core` 仍是上帝 crate（lib.rs ~120 mod） | **TUI 不依赖 core**，走 typed JSON-RPC app-server | `tui/chat_composer.rs` 12649 | 多（protocol.rs 6475 / session/mod.rs 5237） |
| opencode (TS/Effect) | 38 package | `core/src` 单包内按域拆细（runner 最大 671 行） | 协议单源 + codegen，SSE 主通道 | `tui/session/index.tsx` 3836 | ~35 |
| grok-build (Rust) | 108 crate（codegen 生成） | `xai-grok-shell` 单体巨兽（session/ 300+ 文件） | **sans-IO dispatch + ACP** 协议边界 | `extensions_modal.rs` 8047 | **507（16%）** |
| **code888 (Pascal)** | **324 unit / 20.5 万行** | `tui` 153 unit 占 47%，`server`/`runtime`/`tools` 分层清晰 | JSON-RPC schema 单源 + UDS/TCP 双通道 | `tui.session.editor.pas` 6217 | **39** |

**判读**：三家都不是「模块化模范」——codex 拆 crate 不拆 core，grok-build 拆
crate 是生成产物且放任 507 个千行文件，opencode 领域内核拆得最干净但 UI 层
照样 3836 行。**code888 的 39 个千行文件 / 324 unit 不是落后，是同一量级**；
真正该比的是**边界与状态机是否显式**，不是文件数。

## 1. 三家共识（都做对的，code888 已有或必须补）

1. **事件日志是唯一真相源，崩溃恢复是存储性质而非 shutdown hook 性质**。
   opencode `bus.ts:101` 本地投影与 durable event 原子 commit + `execution/restart.ts`
   孤儿 claim = 死亡签名；codex `rollout/src/lib.rs` append-only JSONL 单解码入口；
   grok-build `session-events/log.rs` + `attempt_store/recovery.rs`。
   → **code888 已有**：events.jsonl + meta + index + flightrec + journal 五面 `session verify`
   对账、R911 真实 SIGKILL 四阶段崩溃矩阵、`session replay --verify` 确定性重放。
   **这是可正面碾压的一项**（三家都没有「五面一致性 + 飞行记录逐字节对账」的单命令验收）。

2. **错误分类 → 重试决策集中成一张表，不散在 catch 里**。
   opencode `provider-error.ts` 56 条模式 + `isRetryable` 穷尽 tag；
   codex `protocol/src/error.rs` `CodexErrorDetails` + `retry_delay()` 单表；
   grok-build `sampler/retry.rs:73` `RetryDecision` 7 态（脱图/重建 client/退避/熔断）。
   → **code888 已有** R918 可重试错误分类单源、K70 头前重试/K69 头后诚实失败、
   `LLMStatusIsRetryable`/`LLMRetryBackoffMs` 纯函数。**差距**：没有把「错误→恢复动作」
   做成 tagged enum 决策表（仍是布尔分类 + 固定退避），Retry-After 未接。

3. **协议单源，前端与内核解耦**。
   codex `app-server-protocol` 生成 TS/JSON schema，TUI 不依赖 core；
   opencode `protocol/src/api.ts` 派生 server/client/codegen；
   grok-build `sans-IO dispatch`（Action→Effect→TaskResult）+ ACP。
   → **code888 已有** `server schema` 单源、UDS/TCP/stdio 三通道、`session state` RPC-first。
   **差距**：`tui` 153 unit 里 `session.editor.pas`(6217) / `session.pas`(4380) 仍是
   上帝对象，没有 sans-IO dispatch 边界；TUI 直接持有 runtime 桥，不是纯 Op/Event 契约。

## 2. 三家各有的独门（择优，不全套抄）

| 来源 | 独门 | 值不值得抄 | 判断 |
|---|---|---|---|
| opencode | `uninterruptibleMask` 把「取消」与「持久化完整性」类型级分离；doorbell + 三态 inbox（input/steer/queue） | **高** | 不需要 Effect，Pascal 也能做「三段 admission」；本仓 turn cancel 当前是广播 + idempotent，缺「哪段写必须落盘」的契约 |
| opencode | `tool/runtime.ts` 三套 schema 归一（Effect/Standard/JSON Schema） | 低 | 本仓 R943 已在入口 fail-closed，够用 |
| codex | 沙箱**进程外执行**：`SandboxExecRequest` → `codex-linux-sandbox` 独立 binary，core 不碰内核 API | **中高** | 本仓 `workspace` + bwrap 已是进程级；但三家 Linux per-command 沙箱都薄（grok 仅 Landlock+seccomp），**这是真空白，可打** |
| codex | 工具三段分离：`tools/src` 纯 spec → registry runtime → approvals stage | 高 | 本仓 `tools` 32 unit 已分层，但审批策略未做成「数据」 |
| codex | ext/extension-api 的 **trait contributor**（Config/Approval/McpTool/TurnAdmission…）依赖倒置 | 高 | 本仓 hooks/MCP/skill 是平铺注册，缺统一 contributor 抽象 |
| grok-build | `PromptOrigin::policy()` 七维输入策略（谁触发了这个 turn） | **高** | 本仓 turn 输入来源靠 session 相位 + 队列拼，没做成强类型 |
| grok-build | `RetryDecision` 细分恢复动作（脱图/重建client） | 中 | 见 §1.2 差距 |
| grok-build | sans-IO dispatch（前端可 headless、无 tokio 可测） | **最高** | 直击本仓 TUI 上帝对象痛点 |
| 三家 | `enum TurnPhase` 显式状态机 | **前三家都没做好**（codex 无、grok 无、opencode 用 Outcome 6 态最接近）；**但 deepseek-harness 做到了**（§6 更正） | **这是 code888 能对齐的最优形态，不是「三家都没有」的空白**：把 `runtime.turn.pas` 做成显式 FSM + 契约门 |

## 3. 三家共同的伤病（code888 必须避免，且已有纪律正对）

- **隐式状态机**：codex turn.rs 3209 行靠 loop+break+Op 变体；grok turn.rs 4477 行
  无 `enum TurnState`；只有 opencode `Outcome` tagged enum 6 态算收敛。
  → 本仓 AGENTS.md「关键设计单源收敛」+ 每模块 CONTRACT 正是解药，但要继续把
  `runtime.turn.pas`(2330) 的相位显式化。
- **巨石前端**：codex 12649、grok 8047/5756、opencode 3836。
  → 本仓 `tui.session.editor.pas` 6217 是**同款伤口**，编辑器整改弧 T3.2 拆分
  才是真架构刀，不是打磨。
- **多代兼容层并存**：codex 4 套 compact + deprecated 别名 + legacy_core 隧道；
  grok 整 crate `#![allow(dead_code)]` + auto-generated 根。
  → 本仓「不留 TODO/占位/半成品」「废弃文档立即删」纪律正对，必须守住。
- **扩展点无边界 or 配置先行半成品**：opencode 只有 5 hook 域（克制对）但 LSP
  运行时是 TODO（错）；codex 18 ext crate 四套 plugin 基建（重叠）。
  → 本仓 M14 codelink 坚持「hub 原文未到不造本地功能填空档」是对的。

## 4. 对打战略：不比规模，比「可验证的架构不变量」

三家都是 5k–12k 行的巨文件 + 隐式状态机 + 编译期靠语言兜底。code888 的
Pascal 单体**没有 Rust/Effect 类型系统兜底**，所以唯一能赢的维度是：
**把关键不变量做成可执行的门，而不是靠类型或靠人**。这恰好是本仓已有强项
（失败优先门测 / 负控 / 三仓对照 / 发布门 / 五面 verify）的延伸。

### 三个能正面打的架构高地（按价值排序）

1. **显式 turn 状态机 + 可验证的取消/持久化契约**（对齐 deepseek-harness 已做到的形态）
   把 `runtime.turn.pas` + `tui.runtimeport` 的相位收敛成 `TTurnPhase` enum，
   借鉴 deepseek `Phase` union（每相位带 AbortController + turn/end 必落）与
   opencode `uninterruptibleMask` 语义，用「哪段写必须落盘」的负控门固化。
   产出 = `docs/runtime/CONTRACT.md` 相位表 + 崩溃矩阵扩到每个相位。
   **注意**：这不再是「三家都没有」的空白，而是「对齐第四家最优、并用门证明
   比它更严」——别人靠类型/插件，我们靠门。

2. **sans-IO 前端边界，拆掉 TUI 上帝对象**（grok-build 独门，直击本仓最大伤口）
   `tui.session.editor.pas`(6217)/`session.pas`(4380) 收敛成
   `Action → Effect → TaskResult` 纯函数 dispatch，IO 只在薄 loop。
   验收 = dispatch 无终端/网络/文件系统可单测 + headless 跑通一轮 turn。
   这比继续堆 editor 卡片有价值得多，是真正的架构升级。

3. **统一扩展 contributor 抽象 + 错误决策表**（codex/grok 择优）
   把 hooks/MCP/skill/permission 的注册收敛成一组 contributor 契约
   （借鉴 codex `ext/extension-api`），错误恢复从布尔分类升级为
   `TRecoveryDecision` tagged enum（借鉴 grok `RetryDecision`）。
   验收 = 新增一个扩展点不改内核 + 决策表每条有负控。

### 明确不打

- 不比 crate/unit 数量、不搞 codegen 伪模块化（grok 反面教材）
- 不追 48 provider / 156 crate 的覆盖广度（组织规模产物，不是架构优点）
- 不在 Linux per-command 沙箱上跟风三家（它们都薄，要做得做对，单独立项）
- 不因为「三家都有」就抄它们的隐式状态机与巨文件

## 5. 一句话（2026-11-09 四家版）

**别跟四家比谁拆得多、谁接得多——比谁的不变量能被门证明。**
code888 已经有「五面 verify + 崩溃矩阵 + 发布门」这张牌；deepseek-harness
证明「显式 FSM + 事件溯源 + 性能预算门」是可达的最优形态（不是空白），
所以下一版主轴 = **对齐它的架构思想、用门做得比它更严**：turn 状态机、
sans-IO 前端、性能预算门，全部用 Pascal 单体的纪律（CONTRACT + 失败优先 +
负控）落成可验证证据。

## 6. 对照 D — deepseek-harness（第四家，2026-11-09 加入）

> 落点 `/projects/deepseek-harness`（= `~/projects/…`，同一 inode），
> HEAD `fcc0ad46`（2026-11-04 `dsh 0.2.2-rc.1`，developer preview）。
> pnpm/TS monorepo，**379 package**、2 万文件、43 个千行 TS（多为生成物）。
> 架构形态与前三家都不同：**没有内核**，只有 vendored Cordis DI/事件总线 +
> 可逆插件组合 + 事件溯源 session + 性能预算门。

### 6.1 三个独有思想（前三家都没有的）

1. **「注册 = 可逆 effect」的零特权内核（spatiotemporal composability 落地）**
   `vendor/cordis/src/service.ts:11` `Service` 注册即 `ctx.reflect.provide`，
   fiber 卸载自动反注册；`context.ts:121` `isolate()` 是空间域、effect 生命周期
   是时间域；`inject` 服务消失 → 依赖方自动卸载重载（`docs/cordis-tutorial/03-services.md:44`）。
   `packages/bundle/base/cordis.patch.yml:1-548` 用 `!!js` 条件行让整个产品树
   可 patch，**连 `AgentLoop extends Service` 都是可替换插件**
   （`packages/core/agent-loop/src/index.ts:290`）。前三家有扩展点，没有这层
   统一的可逆语义。
2. **「Model-visible ⟺ logged」架构级不变量 + 显式 turn FSM**
   `packages/core/agent-loop/src/agent.ts:53-61` `Phase` union
   （idle/maintenance/running 各带 `AbortController`）+ `:326-433`
   `finally` 必落 `turn/end`（带 `TurnEndReason`）+ `ToolCallRecovery` 补写
   悬空 tool call；`docs/architecture.md:124-132` 任何进模型请求的东西必须能
   从 append-only `SessionEvent` 日志重建，`assistant/attempt` 保留失败尝试
   不进历史；不可变 `session.vN.jsonl[.zstd]` 世代 + 相邻迁移 + 类型 SHA-256
   指纹 + `repair.ts:29-38` 崩溃补写。**这直接推翻本文 §3 的旧结论**：
   显式状态机不再是「三家共同薄弱」，而是第四家已做好的最优形态。
3. **性能做成带机器缩放的 CI 预算门**
   `benchmarks/AGENTS.md:1-18` repository-level performance gates；
   `support/scaling-report.ts:1-38` `ms × (cpuScore 比 + ioLatency 比)` 缩放 +
   `BenchmarkCase{id,measures,affects}` 强制元数据；`machine-profiles.ts:30-48`
   17 个机器画像；`recordTimings`/`recordPeakMemory` 先记录后断言；
   4g/8g swapless cgroup 内存复测；`vitest.bench.config.ts:10-11` **预算永不因
   失败放宽**；HTML 报告产物。前三家要么没有系统性能门，要么是裸数字。

### 6.2 对 code888 的对照价值（择优，不全套抄）

| 值得抄 | 真源 | 落地形态 |
|---|---|---|
| **可逆注册 + 三角色能力缝** | `docs/architecture.md:136-142` Service Definition/Provider/Consumer + register 返回 disposer | Pascal 用「接口 + 注册表 + 显式 teardown」收口扩展点，避免到处 `if mode=…`；换 provider 时 Bash/PTY/LSP 一起搬走 |
| **显式 Phase union + 取消传播契约** | `agent.ts:53-61,161-196`、`architecture.md:114`（取消发生在 prepare 阶段则 system/users 都不提交） | 对齐 §4 高地①：本仓 `runtime.turn.pas` 做成 `TTurnPhase`，配「哪段写必须落盘」负控门 |
| **结构化失败码 + 重试策略独立成插件** | `llm/llm/src/error.ts:13-51` `HarnessError.code` 机器可路由（禁解析 message）+ `retry-policy.ts:14-54` 码表 + `dsh-llm-retry` 挂在 `agent/request-error` waterfall | 对齐 §4 高地③：把 R918 布尔分类升级为 `TRecoveryDecision` tagged enum，重试不写进 loop |
| **性能预算门的形式** | `benchmarks/` 全套 | 本仓 `bench-check` 已有 33 门 + T-17 重标定纪律；补「机器缩放系数 + 先记录后断言 + 失败不放宽」的形式，不照搬 17 画像/cgroup 的复杂度 |
| **「Model-visible ⟺ logged」门化** | `architecture.md:124-132` | 本仓 `session verify` 五面 + `replay --verify` 已是同族；把它抬成架构级不变量写进 `docs/session/CONTRACT.md` |

### 6.3 最该避免（它的官僚主义与水分）

- **规则/文档/门禁膨胀**：AGENTS.md 189 行、docs 83 文件、~100 个 `verify-*`
  脚本、370 份强制 `Known Limitations`、10408 行生成 api-catalog、7312 行
  依赖 catalog。抄「单源 + 门测」即可，别抄这个密度。
- **别把「379 包」当模块化成功**：同时仍有 43 个千行文件、core 里
  `session/index.ts` 1475 / `pipeline.ts` 771、61 个 experimental 包、
  Cordis V1–V27 本地 patch（rc 框架不稳）。粒度细 ≠ 内聚。
- **别照抄它的 benchmark 复杂度**：起步只需「关键路径带预算 + 先记录后断言 +
  失败即红」，17 画像 + cgroup 是后期产物。

### 6.4 明显可打 / 半成品

- developer preview / `0.2.2-rc.1`，README 自认「THERE WILL BE COMPATIBILITY-BREAKING CHANGES」；Cordis 是 rc + 27 条 fork patch。
- **BENCHMARK.md 名实错位**：只有 3 行、只教起 `jsonrpc-agent`，`benchmarks/`
  实为**性能回归门**，没有 agent 能力/任务成功率评测 —— 对 code888「门即验收」只能借形式，不能当能力验收样板。
- 多厂商半成品：`llm-pi-ai` dormant mounted 零路由（`cordis.patch.yml:128-136`），
  Bedrock/Vertex/Azure/Codex 明确不支持；默认只有 DeepSeek 自家两条路由。
- 各包自认缺口：`architecture.md:126` 结算前进程硬挂丢 attempt stream、
  `contracts.ts:30-34` 同进程工具无法硬杀、`compaction-basic/README.md:12`
  不能压 system prompt/tools/prefix/巨大单 tool call、api-gateway 跨进程丢 cause chain。
- native/ 是 C + 预编译二进制（`landlock-run` 静态可执行 + flock FFI），python/ 是
  SDK wheel（NDJSON-RPC over stdio 驱动子进程），不是 Rust 原生层。

### 6.5 对 §4 战略的修订

- 高地① 从「三家空白、可反超」改为「**对齐第四家最优、用门做得更严**」。
- 新增第四个可打面：**性能预算门形式化**（机器缩放 + 先记录后断言 + 失败
  不放宽），与 code888 已有 `bench-check`/T-17 纪律自然衔接，成本最低。
- §0/§3 的「三家」措辞按本节的四家口径读；`reference-codebases.md` §1.1
  是第四家的主题索引单源。

### 6.6 R-A5 对照落地：CLI provider 覆盖（2026-11-09）

四家在「daemon / CLI 怎么指定 provider」上的形态（关键设计必对照）：

| 对照仓 | 形态 | 取舍 |
|---|---|---|
| codex | `--oss` + `--oss_provider <name>`（模型族选择） | 借「CLI 显式覆盖」语义 |
| opencode | `--model provider/model[#variant]`，格式错 `MiniInputError` | 借「名字必须校验」；不抄「模型即 provider」耦合 |
| grok-build | config/profile，无 CLI provider 旗标 | 不抄配置层（本仓配置另成体系） |
| deepseek-harness | config/profile（`dsh` developer preview） | 同上 |

本仓落地：`server daemon --provider <name>` **显式旗标** →
`ResolveNamedProvider` 名字校验（坏名/缺密钥 fail-closed）→
`TAgentServer.SetProviderName` 名字注入。这是把**已有生产装配能力暴露到 CLI**
（`SetProviderOverride`/`EnsureProvider` 本就存在），不是为 e2e 开后门；
`CODE888_PROVIDER` env-only 仍不劫持装配（R-A4 负向门守），二者正交。
可执行证据 = `scripts/check_tool_writes_file.py` 正向门（工具真写盘 + 双负控）。
契约单源见 `docs/server/CONTRACT.md` §9.41；此段只记对照取舍，不重复契约。

---

## 7. 诚实完成度盘点（2026-11-10，回答「凭什么跟四家竞争」）

> 这一节不粉饰。用户「一点底气都没有」的真实原因不是架构差，是**交付物
> 性质差**：四家每天被真人用真 LLM 跑真任务；code888 到 R-A5 为止，所有
> 验收（accept-0.1.0 / accept-real-chain / R-A5 正向门 / 发布门）走的都是
> `fake` 或 `replay fixture`——它们**绕过了整个真 provider 适配器**（HTTP 出站、
> SSE 解析、tool_calls 折叠、错误分类）。本节把「有什么 / 没什么 / 差什么」
> 写死成可核对的表，作为 0.2 的真实起点。

### 7.1 四个层次，逐层说实话

| 层 | 四家状态 | code888 状态（2026-11-10 R-B3 后） | 证据 |
|---|---|---|---|
| **L0 工程自证**（构建/门/发布/一致性） | 各家有 CI，但**没有**「五面 verify + 崩溃矩阵 + 逐字节可复现发布包 + 失败优先负控」合成一张可执行验收网 | **已具备，且是强项** | `FULL=1 make release-check` RC=0/PASS；`session verify` 五面对账；`session replay --verify` 确定性重放；R911 真 SIGKILL 四阶段崩溃矩阵；发布包 sha256 逐字节可复现 |
| **L1 真 provider 适配器**（HTTP/SSE/鉴权/错误分类） | 生产默认路径 | **R-B1 已用本地 mock 证明可跑**：真 `openai_compat` 适配器 → 真 HTTP POST `/v1/chat/completions`（Bearer + JSON）→ 真 SSE `tool_calls` 分片解析 → 真折叠 → 工具真写盘 | `scripts/check_real_llm_wire.py`：POS + 3 负控全绿；3 次真 HTTP 请求、头正确、`WriteFile` 真写 `PROOF.txt` |
| **L2 真模型智能**（真 LLM 完成真编码任务） | 四家的日常 | **2026-11-10 已实证 + 配置化（R-B2 + R-B3）**：用户提供 OpenAI 兼容真端点 + key，code888 经真 HTTPS 出站驱动**两个真模型**（`hy4free` / `glm-5.3-flash`，含 `--effort low/high`）发 `tool_use` → 工具面真执行 → 真写盘 `REAL_LLM_DID_THIS` / `GLM_REAL_WRITE`；真 LLM 会话 `session verify ok=TRUE errors=0 warnings=0`。**R-B3** 再把端点/凭据持久化为用户级 `config.toml` + `key_file`(0600)（配置只存路径、凭据分离），**全新 HOME 零 env 自动装配**、真 HTTPS 端点回 `READY`。**边界**：链路已通且配置化，但仍是人工触发的验证/按需调用，非「每天真人真任务」的产品化日常；key 不落仓库 | `~/.cache/gotmp/opencode/cb-l2-*.out`（PONG / DONE / tool_result / 五面 verify）；`scripts/check_provider_config_wire.py` 三腿 + 真机 `READY`；见 §7.5 / §7.6 |
| **L3 真实使用反馈闭环**（据用户反馈决定下一刀） | 四家的产品迭代机制 | **R-B5（2026-11-11）第一次「真人式使用」已跑通**：真 tmux 会话 + 真 TUI + 真端点活流 + 真编码任务 → 真 LLM 调 `WriteFile` 真写盘 `HELLO_FROM_REAL_LLM` → 干净 `/quit`；门 `check_tui_real_use.py` 默认本地 mock 可回归、`--real` 一次性手工实证（不进 CI）。**仍未成为「每天真人真任务的持续反馈」**——但不再是「未启动」：链路与场景已被真机证明 | `~/.cache/gotmp/opencode/rb5-*.out`（BOOT/Thinking/tool_result `written 19 bytes`/PROOF）；`scripts/check_tui_real_use.py` 两腿 RC=0；见 §7.7 |

### 7.2 一句话结论

**code888 不是「比四家差一个架构」，是「L0/L1/L2 链路已通且配置化，L3 反馈闭环还没开」。**
L0 的自证能力甚至比四家更严（别人靠类型/插件，我们靠门）；R-B1 把 L1
从「没验过」变成「只差一把真钥匙」；R-B2 用户递来真端点后，L2 从
「未验证」变成「两个真模型 + 真工具写盘 + 五面 verify 全绿」的一次性实证；
R-B3 再把它变成「配置一次、下次零 env 自动用」的产品化能力。
**仍然诚实的边界**：这不是每天真人真任务的产品化使用；
L3 已由 R-B5 跑通第一次真人式使用（不再是「未启动」），但**仍未成为持续反馈闭环**。
真正该慌的不再是「能不能跑」，而是「有没有每天的真实使用」。

### 7.3 明确不比 / 明确要补

- **不比** crate/package 数、provider 覆盖数、TUI 花活（§0 规模表已判读：
  组织规模产物，不是架构优点）。
- **不抄** 四家的隐式状态机与巨石前端（§3 共同伤病）；保留本仓
  CONTRACT + 失败优先 + 负控 + 单源纪律（这是 Pascal 单体唯一能赢的维度）。
- **要补**（按价值排序，均需真实使用暴露问题才做，不预先摊半成品）：
  1. **L3：持续的真实使用反馈闭环**（R-B2/R-B3 后唯一入口）：L2 链路已通
     且配置化自动装配，不再需要补门或补装配；需要的是真人每天拿真任务跑、
     据反馈定下一刀。
  2. **sans-IO 前端边界**（§4 高地②）：拆 `tui.session.editor.pas` 6217 行
     上帝对象——但只在真实使用证明它碍事时做。
  3. **统一扩展 contributor + 错误决策表**（§4 高地③）：同上。

### 7.4 可对外说的一句话

> code888 目前是「L0 自证强、L1 真 wire 已验、L2 真模型真工具写盘已实证
> 且配置化自动装配、L3 第一次真人式使用已跑通但持续反馈未成闭环」的 Pascal 单体 agent。它不靠
> Rust/Effect 类型系统兜底，靠**可执行门**证明不变量；L2 已从「未验证」
> 跨到「跑过 + 下次自动用」，但**按需调用 ≠ 每天真人真任务**——把这两者
> 混为一谈才是真没底气。


### 7.5 R-B2 — L2 手工验证（2026-11-10，用户提供真端点）

用户在 opencode 里用的端点配置（`@ai-sdk/openai-compatible`）可直接映射到
code888 既有装配键，零产品代码改动：

| opencode 配置 | code888 装配 |
|---|---|
| `baseURL: https://api.888933.xyz/v1` | `CODE888_OPENAI_BASE_URL` |
| `apiKey` | `CODE888_OPENAI_API_KEY` |
| `models: hy4free / glm-5.3-flash / deepseek-v4.1-flash / minimax-m3.1-flash` | `CODE888_OPENAI_MODEL` |
| `variants.low/high/max → reasoningEffort` | `--effort low\|medium\|high`（`WithReasoningEffortRaw`） |

**实证（四步，全 RC=0）**：

1. `/v1/models` 真 HTTPS `HTTP=200`，端点返回 5 个模型（含 `hy4free` / `glm-5.3-flash`）。
2. `analyze --local --provider openai_compat --model hy4free --effort low "Reply with exactly one word: PONG"`
   → stdout `PONG` + `[OpenSSL] SSL Context created`（**真 LLM 真回复**，非 fake/replay/mock）。
3. 同配置 `--tools --profile full-access`，真模型发 `WriteFile` → 事件轨
   `tool_result ok=True "written 17 bytes"` → 工作区真文件 `PROOF.txt = REAL_LLM_DID_THIS` → 模型收结果回 `DONE`。
4. 交叉：换 `glm-5.3-flash` + `--effort high` → 真发 `WriteFile` →
   `tool_result ok=True "written 14 bytes"` → `L2_GLM.txt = GLM_REAL_WRITE`；
   真 LLM 会话 `session verify ok=TRUE events=14 messages=4 errors=0 warnings=0`
   （flightrec headers 2 条验过、journal 2 行全 valid）——五面自证在真实流上同样成立。

**纪律与边界**：

- **公网 LLM 不进 CI**：AGENTS.md 明令「默认公网 LLM 当 CI 门测」为禁止项；
  本验证是一次性手工，不挂 `make test` / 发布门 / 任何常驻门，不改任何门脚本。
- **零 key 落盘**：key 只经 env 传入、落在 `~/.cache/gotmp/opencode/cb.key`（0600），
  仓库 `git grep` 确认无该 key 痕迹；端点 URL 在并发 writer 的历史文档里早已出现过
  （`docs/tui/remediation.md:3024` 的 502 记录），不含 key。
- **产物清理**：验证写出的 `PROOF.txt` / `L2_GLM.txt` 等未跟踪文件已即时 `rm`，
  工作台 `git status --porcelain` 保持空。
- **诚实定性**：L2 = 「链路已通 + 一次性手工跑过」；**不是**「产品化每日真实使用」。
  L3 才是与四家真正的差距所在。


### 7.6 R-B3 — 配置化自动装配（2026-11-10，用户「存好来 下次自动用」）

R-B2 之后用户要求：端点/key 存好、下次不要问、给完整规划、全权开发。
R-B3 把「每次 export 一堆 env」升级为产品化持久化，规划单源
[`docs/plans/PLAN-0.2-provider-config.md`](plans/PLAN-0.2-provider-config.md)。

- **四家对照**：借 opencode `opencode.jsonc` provider 段 + `auth.json` /
  codex `config.toml` `[model_providers.*]` 的 `base_url` + `env_key`
  的「配置持久化端点/模型、凭据与配置分离、只存路径不存密钥」共识；
  grok-build / dsh 同为 config+独立凭据。**拒绝** JSON schema/codegen、
  多 provider 表、blanket `provider.*` 白名单（本仓 TOML 层链已单源）。
- **五刀落地**（按模块串行，零 core 反哺）：`provider.assemble`
  `SetOpenAIProviderConfig` + `ConfigEnv` 单源 → `config` 三键 +
  `key_file` 禁项目层 → `cli` 启动期 `ApplyProviderConfig`（0600 校验、
  fail-closed 退出 3）→ 端到端门 `check_provider_config_wire.py` 三腿 →
  文档/重门收口。契约见 `docs/provider/CONTRACT.md` §9.4。
- **验收**：全新 HOME、剥掉全部 `CODE888_*` env、只放 `config.toml` +
  `key_file`(0600) → 真 HTTPS 端点回 `READY`；0644 → 退出 3 + 零 HTTP。
  `FULL=1 make release-check` RC=0/PASS（基线 `87952bc6`，包 sha256
  `babb6511…` 逐字节可复现），发布门内 `check_provider_config_wire.py`
  三腿真跑到且全绿。
- **R-B4 补充（2026-11-10）**：`analyze --local` 之外，用户每天真正进的
  **bare / TUI** 入口也经同一 `ConfigEnv` 自动装配（裸 TUI 输入 → 真 HTTP →
  回文上屏），门 `check_tui_provider_config_wire.py` 三腿全绿。至此两条真实
  入口都通，「打开就打字走真 LLM」被证明。
- **诚实边界**：配置化的是「自动装配能力」，不是「真模型智能」或「每日
  真实使用」。L3 仍是与四家真正的差距；公网 LLM 不进 CI（AGENTS.md 禁令），
  门全用本地 mock + dummy key。


### 7.7 R-B5 — L3 第一次真人式使用（2026-11-11）

用户「tmux 啊 傻啊」点破：L3 不必等真人，tmux 起真会话就是真实使用。
`scripts/check_tui_real_use.py`（真 tmux + 真 TUI，不重定向 stdout 保 TTY）：

- **本地 mock 腿**（默认、可回归、零公网零真 key）：真 tmux 会话跑
  `code888 tui` → 下真编码任务 → mock 发 `tool_calls` → `WriteFile` 真写
  `hello.txt = HELLO_FROM_REAL_LLM` → `/quit` 干净退出；信任档位启动确认 `y`。
- **`--real` 手工实证**（真端点 + `stream=1` 活流、一次性、绝不进 CI）：
  同样链路真 LLM 在 TUI 里流式思考并调工具，事件轨
  `Inferring → tool_use WriteFile → ToolPending → Observing →
  tool_result ok=True "written 19 bytes"`，产物逐字正确。
- **真实使用抓到并确认的事实（非缺陷）**：① TUI 默认 `read-only` 让
  `WriteFile` 被拒（安全门正确生效）；② 信任档位 `full-access` 需启动交互
  确认（`launch.policy.ResolveTrustedProfileOverride`）；③ 真模型在工具被拒时
  **不肯谎报 DONE**、陷入长推理——诚实约束在工作。结论 = 产品语义按设计生效，
  测试须显式走真人授权路径，不该改产品去「方便」。
- **纪律**：公网 LLM 不进 CI（AGENTS.md），门不挂 `test-full-inner` /
  `release-check`；`--real` 仅一次性手工。凭据不落仓库、验证产物在隔离
  临时目录即时清理。
- **诚实边界**：这是「第一次真人式使用已跑通」，不是「每天真人真任务的
  持续反馈」。L3 的持续闭环仍是下一阶段目标。
