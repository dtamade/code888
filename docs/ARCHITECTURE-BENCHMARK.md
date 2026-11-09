# code888 架构对标三家（codex / opencode / grok-build）

> AGENTS.md §0.3 强制：关键设计必须打开、比较、择优。本文件是**架构层**
> 的三仓对照单源；`docs/reference-codebases.md` §3.x 是**逐刀设计点**的对照。
> 对照对象固定，实现不 `uses` 这些仓。数据来源：三仓本地工作树只读勘探
> （opencode @237a8470 / grok-build workspace / codex-rs 156 crate）+ 本仓
> `src/` 实测行数。结论只讲架构，不讲语言优劣。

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
| 三家 | `enum TurnPhase` 显式状态机 | **三家都没做好**（codex 无、grok 无、opencode 用 Outcome 6 态最接近） | **这是 code888 能反超的架构点**：若做成显式 FSM + 契约门，就是三家都没有的旗舰形态 |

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

1. **显式 turn 状态机 + 可验证的取消/持久化契约**（三家都没做好）
   把 `runtime.turn.pas` + `tui.runtimeport` 的相位收敛成 `TTurnPhase` enum，
   借鉴 opencode `Outcome` 6 态 + `uninterruptibleMask` 语义，用「哪段写必须落盘」
   的负控门固化。产出 = `docs/runtime/CONTRACT.md` 相位表 + 崩溃矩阵扩到每个相位。
   **这是「Pascal 界旗舰 runtime」最硬的差异化**：别人靠类型，我们靠门。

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

## 5. 一句话

**别跟三家比谁拆得多、谁接得多——比谁的不变量能被门证明。**
code888 已经有「五面 verify + 崩溃矩阵 + 发布门」这张别人没有的牌；
下一版架构主轴就是把它推到 **turn 状态机** 与 **sans-IO 前端** 两个
三家共同薄弱处，用 Pascal 单体的纪律（CONTRACT + 失败优先 + 负控）
做出 Rust/Effect 项目靠类型做不出的可验证性。
