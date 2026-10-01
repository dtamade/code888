# G24 hooks 消费裁决（附录草稿，Wave 5）

> 来源：`docs/remediation.md` G24（Q17，前置 G17；与 G23 并行）。
> 状态：**附录草稿**，供 Wave 5 CONTRACT 写者（G22）串行合拢进 `CONTRACT.md` 主节；
> 本节为准，草稿只留细节。本刀禁碰 `docs/tui/CONTRACT.md` 主节、禁碰 `src` 全仓
> （零 src 语义，G22/G23 并行中）。
> 本 Plan 仅留 TUI 消费节；`docs/hooks/` 15 项差距表的实现 obligation 移交 hooks 域，
> 本文件只留引用 + 去向号（§4）。

## 1. 三仓对照冻结表（`docs/reference-codebases.md` §2.4 口径；取证 2026-09-30，路径随上游演进）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 借鉴 | `codex-rs/hooks/` 12 事件（`lib.rs:24-34` `HOOK_EVENT_NAMES`：PreToolUse / PermissionRequest / PostToolUse / PreCompact / PostCompact / SessionStart / SessionEnd / UserPromptSubmit / SubagentStart / SubagentStop / Stop / Interrupt）+ 注册态预编译 matcher（`HOOK_EVENT_NAMES_WITH_MATCHERS` 9 事件有 matcher 义）+ PreToolUse `updated_input` 改写（latest-wins，blocked 时丢弃，`pre_tool_use.rs:129-145`）+ PostToolUse 输出面 | `packages/plugin/src/index.ts` `Hooks`：`tool.execute.before`（改 args）/ `tool.execute.after`（改 title/output/metadata）/ `permission.ask` / `command.execute.before` / `event` 泛事件 / `experimental.session.compacting`（改写压缩 prompt 上下文）——“改写输出对象”形状 | `crates/codegen/xai-grok-hooks/src/` 全套：`event.rs` 15 canonical 事件 + `traits()` GateKind（Observe/Tool/Stop/PostTool/Prompt）× MatcherPolicy（Tested/Ignored）× hub_forward + `dispatcher.rs` 顺序门（deny-wins，`updatedInput` latest-wins 被后者覆盖、`additionalContext` 累积、`PostToolUseHookOutcome{block_reason, additional_context, output_replacement}` + `updatedToolOutput/updatedMCPToolOutput` 双 wire 位）+ `matcher.rs` 编译态 matcher（空/`*` 全量，简单形精确/`|`表，非简单形无锚 regex + Claude 别名展开，编译失败 `Never` fail-closed）+ `runner/{command,http}.rs` 双执行面 + `config.rs` 超时分级（5s 默认 / 600s Stop+PostTool verification / 30s Prompt / SessionEnd budget 缺省 1500ms） | 借五则：grok 15 事件表为差距表基准（canonical 口径，`SubagentEnd` 为 legacy alias，经 `canonical()` 归一 `SubagentStop`）+ GateKind 三档语义已落地（M10 S4/S5）+ codex 注册态预编译 matcher 形已落地（小写归一）+ 改写 latest-wins / blocked 丢弃语义（消费契约 §3 对齐方向）+ matcher 编译失败 fail-closed（`Never` 形，本仓非法配置 fail-closed 同向） |
| 拒绝 | codex `Interrupt` 事件直抄（理由：本仓中断面已由 `htTurnInterrupt`（M10 S6，observe-only，取消必行）覆盖，另起事件即第二套中断语义）+ codex PermissionRequest 整套 permission 裁决面（理由：permission 裁决属 `workspace.permission` 既有三档 + K4 三视图，本面只消费事件，不搬裁决） | opencode 订阅方自过滤（无内置 matcher）（理由：无法统一门档/审计，M10 S4 已否决）+ 插件沙箱执行面（理由：执行面复用既有 `THookExecutor`/单槽 runner，不第二套）+ `chat.message/params/headers` LLM 参数改写面（理由：出站通道归 provider/runtime，TUI 不碰） | grok 全 gate **fail-open**（`dispatcher.rs:234,536,731,837` “ignoring (fail-open)”：崩溃/超时一律放行；见裁决 §5.1）+ `UserPromptSubmit` Prompt 档（`decision:"block"` + reason 面向用户、exit 2 恒 block）整套照搬（理由：本仓无 prompt 门档位，事件先立 HQ-1，档位语义待 hooks 域裁决）+ `PostToolUseFailure` 照抄 context-only 特例（理由：先立事件 HQ-1，context-only 约束随 HQ-2 一并定）+ folder-trust 存储路径直抄（`~/.grok/trusted_folders.toml`）（理由：路径/文件名是 grok 私有约定，只借“仓库级信任存储为项目 hooks 运行门”一则，见裁决 §5.2）+ managed/requirements 六档原样照抄（理由：档位是 grok 配置体系私有分层，只借“管理策略不可被用户 disable 压过 + allow_managed_hooks_only lockdown”两则，见裁决 §5.3） | — |
| 旗舰理由 | — | — | — | TUI 只消费 hooks 面（PreToolUse 改写 / PostToolUse 替换 / Stop 门控语义对齐，§3），不自建第二套 dispatcher；门裁决保持 **fail-closed**（拒 grok fail-open，与 permission deny-wins 一致，CONTRACT §3.1/§3.2 + K105 已冻结）；15 项差距表 obligation 移交 hooks 域（§4 去向号），本文件只留引用；缺口不进 core（hooks 为 agent 语义层，非 core 通用面），不走反哺队列 |

取证路径（上游演进时以实仓为准）：

- grok-build：`~/projects/grok-build/crates/codegen/xai-grok-hooks/src/{event,dispatcher,matcher,trust,runner/mod,runner/command,runner/http,config,result}.rs`
- codex：`~/projects/codex/codex-rs/hooks/src/{lib,events/pre_tool_use,events/post_tool_use,events/stop}.rs`
- opencode：`~/projects/opencode/packages/plugin/src/index.ts`（`Hooks` 接口）

## 2. grok 15 事件表（canonical 口径，`event.rs:hook_events!` + `canonical()`）

枚举 16 变体，经 `canonical()` 后为 **15 canonical 事件**（`SubagentEnd` 为 legacy
alias，`display:"subagent_stop"`，归一 `SubagentStop`）。门档×匹配器（`traits()`）：

| # | canonical 事件 | GateKind | matcher | hub_forward |
|---|---------------|----------|---------|-------------|
| 1 | SessionStart | Observe | Tested | true |
| 2 | UserPromptSubmit | Prompt | Ignored | true |
| 3 | PreToolUse | Tool | Tested | false |
| 4 | PostToolUse | PostTool | Tested | true |
| 5 | PostToolUseFailure | Observe | Tested | true |
| 6 | PermissionDenied | Observe | Tested | true |
| 7 | Stop | Stop | Ignored | true |
| 8 | StopFailure | Observe | Tested | true |
| 9 | StopCancelled | Observe | Tested | true |
| 10 | Notification | Observe | Tested | true |
| 11 | SubagentStart | Observe | Tested | true |
| 12 | SubagentStop（含 SubagentEnd legacy alias） | Stop | Tested | true |
| 13 | PreCompact | Observe | Tested | true |
| 14 | PostCompact | Observe | Tested | true |
| 15 | SessionEnd | Observe | Tested | true |

补充（非事件，裁决对象）：超时 fail-open（§5.1）+ folder-trust（§5.2）+
managed/requirements 强制层（§5.3）+ 双执行面 command/http（本仓既有 executor/单槽 runner，不第二套，无任务）。

## 3. TUI 消费契约（只消费 hooks 面，不自建第二套 dispatcher）

现状锚点（只读引用，零改动）：`THookType` 9 值（`htPreToolUse/htPostToolUse/htSessionStart/
htSessionEnd/htBudgetExhausted/htWorkspaceEvent/htPreCompact/htPostCompact/htTurnInterrupt`，
`src/code888.hooks.pas:25-27`）+ 门档 `gkObserve/gkTool/gkStop`（CONTRACT §3.1）+
turn 消费点 `PrepareToolCall`（`src/code888.runtime.turn.pas:488-504`：`hfrBlocked`→该
tool_call 替换为 blocked 错误 tool_result 流程继续；`hfrStop`→`turn_finished{hook_stop}`
正常 Completing→Idle 收尾）。

### 3.1 PreToolUse 改写（消费语义对齐，契约先行、零行为变更）

- grok 语义：`updatedInput` latest-wins（后者覆盖前者并记 warn），blocked 时丢弃改写
  （`pre_tool_use.rs:129` / `dispatcher.rs:record_rewrite`）；`additionalContext` 累积；
  另有 ask/defer 两态（本仓无对等，HQ-2 裁决是否引入，缺省不引入）。
- code888 现状：Tool 门仅裁决（`hdBlock`→`hfrBlocked`），**无改写面**（差距表 #3）。
- 消费契约（待 HQ-2 实现改写面后生效，本刀只立文字）：`hfrContinue` 时消费点
  （`PrepareToolCall`）应用改写后输入再执行（latest-wins，单源构造点防漂移）；
  `hfrBlocked` 时丢弃改写（对齐 grok，同出口渲染零变）；`additionalContext` 累积进
  tool_result 可见上下文（失败 fail-closed 方向见 §5.1）。matcher 沿既有
  `gkTool` payload-`tool`-字段匹配（S4 已冻），不另起匹配面。

### 3.2 PostToolUse 替换（消费语义对齐，契约先行、零行为变更）

- grok 语义：`PostToolUseHookOutcome{block_reason, additional_context, output_replacement}`
 （`result.rs:63-70`；`ReplacementKind::Builtin/Mcp`→`updatedToolOutput/updatedMCPToolOutput`
  双 wire 位）；`PostToolUseFailure` 为 context-only（block 与替换一律丢弃）。
- code888 现状：`htPostToolUse` observe-only（blocked 错误 tool_result 仍会 Fire
  `tool_result`，见上锚点），**无替换/门面**（差距表 #4）。
- 消费契约（待 HQ-2 实现后生效，本刀只立文字）：替换面实现后，消费点以替换输出
  为准呈现（含双 wire 位区分内置/MCP）；`PostToolUseFailure` 对等事件立项后
  （HQ-1 #5）只收 `additionalContext`。TUI 呈现层不自建第二套输出改写路径。

### 3.3 Stop 门控（语义已对齐，分歧书面）

- grok 语义：Stop 门 `block→wants_continuation`（`prevent_continuation` 与 `blocks`
  区分）+ `additionalContext` 累积 + fail-open（崩溃/超时一律放行并记 failure）。
- code888 现状：`gkStop` 忽略 matcher 全量匹配→`hfrStop`→`turn_finished{hook_stop}`
 （CONTRACT §3.1；`htTurnInterrupt` 为取消前 observe 事件，不可 veto，M10 S6）。
- 消费契约：触发即停、其余回调不再派发已对齐；`prevent_continuation/blocks` 二分与
  `additionalContext` 透传随 HQ-2 定（缺省：blocked 即停，不细分）；**fail-open
  分歧见 §5.1（拒绝，本仓 fail-closed 保持）**。

## 4. 15 项差距表（每行有去向；“有”行去向为已落地引用，无新任务）

去向号说明：`HQ-1..HQ-4` 为本稿**建议号**（hooks 域任务尚未立项，主代理立项时确认；
不确定）。`[已落地]` 行无新任务。code888 特有 3 事件（grok 无对等）附表后，不计 15 数。

| # | grok 事件 | codex 对等 | opencode 对等 | code888 现状 | 裁决 | 去向 |
|---|-----------|-----------|--------------|-------------|------|------|
| 1 | SessionStart (Observe) | SessionStart（有） | 无（`event` 泛事件可载，N/A+理由：泛事件无具名契约） | 有（`htSessionStart` observe；M10 S2 接线 `BindSession`） | 有 | [已落地] M10 S2/S4/S5，无新任务 |
| 2 | UserPromptSubmit (Prompt) | UserPromptSubmit（有） | 无（`chat.message` 为消息面非门档，N/A+理由：无 block 语义） | 缺（无此事件；无 Prompt 档） | 缺 | HQ-1（事件+payload；Prompt 档语义随 HQ-1 裁决，缺省只立 Observe 对等事件，不照搬 exit-2/reason-面向用户两则） |
| 3 | PreToolUse (Tool) | PreToolUse（有，`updated_input` 改写） | `tool.execute.before`（有，无门档分级） | 部分有（Tool 门+matcher+fail-closed 已冻；**改写/ask/defer 缺**） | 部分有，改写缺 | HQ-2（改写面+消费点接线 §3.1；ask/defer 缺省不引入，随 HQ-2 裁决） |
| 4 | PostToolUse (PostTool) | PostToolUse（有） | `tool.execute.after`（有，无门档分级） | 缺（事件 observe 有；**门/替换缺**） | 缺 | HQ-2（替换面+消费点接线 §3.2；双 wire 位随 HQ-2 定） |
| 5 | PostToolUseFailure (Observe, context-only) | 无（N/A+理由：codex 无此失败分支事件） | 无（N/A+理由：同左） | 缺 | 缺 | HQ-1（事件；context-only 约束随 HQ-2 一并定，缺省照抄“只收 additionalContext”一则） |
| 6 | PermissionDenied (Observe) | PermissionRequest（近似非对等+理由：codex 为请求门，本仓裁决在 `workspace.permission` 既有三档） | `permission.ask`（近似非对等+理由：同左） | 缺（permission 面走既有三档+K4 三视图，无此事件） | 缺 | HQ-1（纯事件；裁决面不搬，只消费展示，随 HQ-1 裁决） |
| 7 | Stop (Stop) | Stop（有） | 无（N/A+理由：无 stop 门对等面） | 有（`gkStop`→`hfrStop`→`hook_stop` 收尾；fail-open 分歧见 §5.1） | 有（分歧书面） | [已落地] M10 S4 + 本草稿 §3.3；fail-open 见 §5.1（拒绝，无任务） |
| 8 | StopFailure (Observe) | 无（N/A+理由：codex 无此失败分支事件） | 无（N/A+理由：同左） | 缺 | 缺 | HQ-1（事件） |
| 9 | StopCancelled (Observe) | `Interrupt`（近似非对等+理由：codex Interrupt 为中断请求，本仓 `htTurnInterrupt` 为取消前 observe） | 无（N/A+理由：无对等面） | 缺（`htTurnInterrupt` 语义相近非对等：取消生效前 vs stop 被取消的结果） | 缺 | HQ-1（立项时先裁决与 `htTurnInterrupt` 关系：并存/归一，不预断） |
| 10 | Notification (Observe) | legacy notify（近似非对等+理由：仅 turn 完成旧通知面） | 无具名对等（N/A+理由：`event` 泛事件无具名契约） | 缺（G23 通知族为 TUI 感知层 OSC/BEL/进度，与本事件正交） | 缺 | HQ-1（事件；与 G23 正交声明随 HQ-1 写） |
| 11 | SubagentStart (Observe) | SubagentStart（有） | 无（N/A+理由：无子代理生命周期事件） | 缺（runtime 有 subagent 面，无此 hook 事件） | 缺 | HQ-1（事件+触发点，触发面由 hooks 域定） |
| 12 | SubagentStop (Stop；SubagentEnd legacy alias 经 `canonical()` 归一） | SubagentStop（有） | 无（N/A+理由：同上） | 缺 | 缺 | HQ-1（事件+Stop 档；alias 归一形随 HQ-1 借鉴，`SubagentEnd` 若引则同式归一） |
| 13 | PreCompact (Observe) | PreCompact（有） | `experimental.session.compacting`（近似非对等+理由：改写压缩 prompt 面） | 有（`htPreCompact`；CONTRACT §3 S4/S5 范围内） | 有 | [已落地] M10，无新任务 |
| 14 | PostCompact (Observe) | PostCompact（有） | `experimental.compaction.autocontinue`（近似非对等+理由：续跑开关面） | 有（`htPostCompact`） | 有 | [已落地] M10，无新任务 |
| 15 | SessionEnd (Observe) | SessionEnd（有） | 无具名对等（N/A+理由：`dispose` 为插件卸载非会话结束） | 有（`htSessionEnd` observe；M10 S2 接线 `Destroy`） | 有 | [已落地] M10 S2，无新任务 |

code888 特有（grok 无对等，有；自有扩展，保持）：`htBudgetExhausted`（预算触顶，
runtime `DeductBudget` 接线）/ `htWorkspaceEvent`（工作区 Event 入总线，M10 S3 接线）/
`htTurnInterrupt`（取消前 observe-only + `FlushPersist`，M10 S6）——三者不进 15 计数，
去向均为 [已落地]，无新任务。

## 5. 三项裁决（做/缺/defer + 理由）

### 5.1 超时 fail-open → 缺（拒绝，不做）

- grok 现状：全 gate fail-open（崩溃/超时一律放行：`dispatcher.rs:234,536,731,837`）；
  超时分级 5s 默认 / 600s Stop+PostTool verification / 30s Prompt / SessionEnd budget。
- code888 现状：fail-closed 已冻结（门回调异常视同 `hdBlock`，CONTRACT §3.1；
  外部执行器超时/异常/投递失败→`hfrBlocked`，§3.2 + EXECUTOR.md；K105 超时分级
  `RegisterGateHook(ATimeoutSec=5)`/`RegisterStopGateHook 600` + `GATE_EXIT_CODE=2`）。
- 裁决：**缺（fail-open 不做）**。理由：与 permission deny-wins 冲突
  （`reference-codebases.md` §3.11 已否决）；K105 竞技结论保持。超时分级数值
  （5s/600s）已对齐 grok 同值，无新任务。

### 5.2 folder-trust → 缺（HQ-3，建议新任务）

- grok 现状：项目 hooks 运行门权威在 shell folder-trust 存储
  （`~/.grok/trusted_folders.toml`，与 repo-local MCP/LSP 同门；`trust.rs`
  头注）；本文件仅留 legacy 迁移 helper。
- code888 现状：S5 来源信任分层已落地（`SetTrustedSources` 白名单 + `''`内部来源
  恒信 + `SetToolGateEnabled` 总开关 + config `hooks.tool_gate/trusted_sources`），
  但**无仓库级信任持久化存储**。
- 裁决：**缺**。理由：S5 只解决“来源是否受信”，未解决“仓库是否受信+持久化”；
  路径直抄否决（grok 私有约定），只借一则。去向：**HQ-3**（folder-trust 对等存储+
  项目 hooks 运行门接线；设计须先过三家对照，本稿不定路径）。

### 5.3 managed/requirements 强制层 → 缺（HQ-4，建议新任务）

- grok 现状：`HookProvenance`（SystemManaged/Managed/Requirements/
  SignedRequirements/UserRequirements/User/File/Plugin/Unknown，`config.rs:10,264-289`）；
  `is_managed_policy`（SystemManaged/Requirements/SignedRequirements）→ managed-policy
  hooks 永不 skip（lockdown 压过 user disable，`trust.rs:DisabledHooks::skip_reason`）；
  `allow_managed_hooks_only` pin 全局 lockdown。
- code888 现状：无（S5 白名单无“管理策略不可覆盖”层；无 lockdown pin）。
- 裁决：**缺**。理由：档位是 grok 配置体系私有分层，不照抄；但“管理策略不可被用户
  disable 压过 + lockdown pin”两则无对等，为强制层缺口。去向：**HQ-4**
  （managed 对等分层 + `skip_reason` 单规则 + lockdown pin；与 config 域交界由 HQ-4 定）。

## 6. 门测与验证（书面说明，本刀零 src 语义）

- 本刀无新纯函数面：消费契约 §3 为语义对齐文字（改写/替换应用点在 turn 消费侧，
  由 HQ-2 实现时立纯函数 + 门测，缺省 latest-wins/context 累积各一例）。
  故**不补门测例**，以本书面说明代替（G24 完成标准“消费契约门测（有面）或 defer 书”
  之 defer 分支）。
- `make docs-check` 结果见本刀报告（附录草稿只增一文件；相对链接 `../hooks/CONTRACT.md`
  等以 docs-check 实测为准）。
- grep 谓词（无悬空自查）：15 行差距表行数以 §4 表格 `| N |` 行实测 15 为准；
  本稿 `defer` 共 8 处（§4 事件裁决 0 处——事件行无 defer；§5 去向 HQ-2 三处、
  §6 本句与 HQ-2 缺省句及节名引用等其余 5 处，均有去向），无悬空裁决。

## 去向号清单（本稿建议号，主代理立项时确认；不确定）

| 去向号 | 内容 | 前置 |
|--------|------|------|
| HQ-1 | hooks 事件注册表扩展（#2/#5/#6/#8/#9/#10/#11/#12 + payload 单源；Prompt 档/#9 归一先行裁决） | G24 本稿 |
| HQ-2 | 门面改写/替换（#3 改写 + #4 替换 + §3 消费点接线；ask/defer/双 wire 位先行裁决） | HQ-1 |
| HQ-3 | folder-trust 对等存储 + 项目 hooks 运行门（§5.2） | G24 本稿 |
| HQ-4 | managed/requirements 强制层（§5.3；与 config 域交界） | G24 本稿 |
| TUI-CONTRACT 合拢 | 本草稿由 Wave 5 writer（G22）串行合拢进 CONTRACT 主节 | G22 |
