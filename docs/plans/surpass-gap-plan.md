# 追赶与超越计划（catchup-and-surpass，分刀收口记录）
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

> 对照登记：design-conventions §7（新增 D31–D36 见 §2）· reference-codebases §3 全主题（codex #40523 / opencode packages / grok-build SOURCE_REV 7d67dea，2026-09-12 三仓实证）· 本计划是差距反思的落地文件。
> 状态：**全 18 刀已收口（2026-09-12，Wave 1–4 DONE，见 §3 + ROADMAP §8）**；验收口径与防退化契约以 [`surpass-final.md`](./surpass-final.md)（FINAL）为准，本文件保留分刀明细备查。
> 预研日期：2026-09-12。本文件先钉死超越定义、分刀排期与验收；实现按刀收口，每刀完成后更新本文件 + ROADMAP §8。**纪律**：一次主攻一个模块（ROADMAP §1.2），每刀 single-module + `tests/<module>` + 三仓对照短表（跨模块刀 14/16/18 适用 FINAL §2 薄装配豁免）。

## 0. 超越定义（可测量的“超越”，不是口号）

| 主题 | 三家最强 | code888 超越线 |
|------|----------|---------------|
| steer/中断 | codex steer+queue+suspend；opencode 保留未消费 | turn 中追问 <1 帧进入上下文且**零闪烁**（沿用 K71 整轮重启无感语义）；取消保留未 promote 输入可恢复 |
| 子代理 | codex 多智能体 + fork_turns；grok 后台托盘 | 并行扇出 + 前台可转后台 + 结果回注，**全部落事件轨可重放**（三家后台结果多为内存态） |
| 权限 | opencode pattern 规则 last-match-wins | pattern 规则 + 枚举档位双层（档位 fail-closed 打底，规则在其上收紧/放宽并**可审计导出**） |
| compaction | opencode 三旋钮 + 插件 summarizer | 三旋钮 + 预算 + 自动续跑 + 压缩前后 hooks，**压缩决策本身可解释**（落事件：保留了哪几 turns、为什么） |
| review | codex review 线程 + Guardian 复核 | 高风险命令执行前**第二模型复核**（可配关），review 结论与 diff 同屏 |
| checkpoint | grok 多域联合回滚 | 每 prompt 多域检查点 + **hunk 级接受/拒绝**（grok 有 hunk 身份，codex 有 review 线，我们要两者相交） |
| 渲染性能 | code888 已超 grok（2.08µs 打字帧） | 保持领先 + fps/pty 护栏常驻回归（把领先变成制度） |

## 1. 三仓对照总表（2026-09-12 实证，索引归 reference-codebases §3）

| # | 主题 | codex | opencode | grok-build | code888 现状 | 裁定 |
|---|------|-------|----------|------------|-------------|------|
| 1 | steer/中断 | TurnInputMode + mailbox + turn_suspension | steer 注入 + 事件重放 | interject 通道 + 取消三态偏好 | CONTRACT 预研文字，无实现 | 缺少 P0 |
| 2 | 子代理编排 | multi_agents V2 + fork_turns + 角色目录 | task background + 权限派生 | SpawnQueue + 后台记账 + late-spawn | run_agent 单发守卫 | 缺少 P0 |
| 3 | 后台任务 | — | BackgroundJob + promote/notify/inject | TasksPane + auto_background | 无 | 缺少 P0 |
| 4 | MCP 生态 | 曝光分级 + tool_search + elicitation | 插件工具 + 三源命令 | skills 发现 + workflow | 9 硬编码工具 | 缺少 P0 |
| 5 | 工具种类 | 全谱 | grep/glob/fetch/search/question/lsp/apply_patch | image/video 生成 | 9 个，无检索/联网/反问 | 缺少 P0 |
| 6 | plan 闭环 | review 线程 + Guardian + plan 模板 | 只读 plan agent + plan_exit 问询 | plan_approval 视图 | TOOL_PLAN 文本 + y/n | 缺少 P0 |
| 7 | compaction | 远端/本地双路径 + 图像预算 + hooks | 三旋钮 + 插件钩子 | token 预算切分 | 本地摘要一路 | 做小了 P0 |
| 8 | checkpoint | fork/rollback/archive + sqlite 索引 | MoveSession 三段随迁 | 多域联合 rewind + hunk 身份 | fork 有，余无 | 缺少 P1 |
| 9 | LSP 工具 | — | symbols/diagnostics 双通道 | — | 无 | 缺少 P1 |
| 10 | skills/workflow | SKILL.md + memories | skill 发现 + 分级 subagent | workflow 引擎 + journal | promptlib 静态库 | 缺少 P1 |
| 11 | 权限表达 | 档位 + 可修正策略 + 动态决策集 | pattern 规则 last-match-wins | 六档 OS 沙箱 | D6 只看 class | 做错 P0 |
| 12 | SDK | TS/Python 双 SDK + 类型化 schema | httpapi + 插件 | ACP/stdio | 手拼 JSON-RPC | 缺少 P1 |
| 13 | 分享/导出 | — | share（`share_url` 发布；无三态、无导出脱敏，2026-09-12 复核） | 分享暂禁 | 无 | 缺少 P2 |
| 14 | 模型路由 | — | 75+ provider + variant + small 分流 | — | 自写三适配 | 缺少 P1 |
| 15 | 交互细节 | Esc 三段 + diff 审批 + resume 预览 | keybind 百级 + IDE 联动 | hover/视图体系 | 骨架有，门控无 | 缺少 P1 |
| 16 | 性能护栏 | — | perf 包 | fps HUD + pty 基准 | 实测领先，无护栏 | 缺少 P2 |
| 17 | 会话规模 | rollback/archive/sqlite | project 登记 | lanes/foreign 发现 | 全量扫 meta | 缺少 P2 |
| 18 | 语音多模态 | — | — | voice 管道 + 生成工具 | 显示侧有，余无 | 缺少 P3 |

## 2. 现状盘点（动什么、不动什么）

- **不动**：events.jsonl 单一真源（拒 SQLite 不变）；自写三适配（路线存疑，不断言重写）；枚举档位打底（在其上加规则，不拆档位）；事件驱动渲染架构。
- **要动**：D6 升级（permission）、tools 种类、runtime 循环语义（steer/jobs/subagent v2）、compact 预算化、session 检查点、tui 交互门控、server 协议面（SDK 使能项）。
- **新增 D31–D36**（design-conventions §7 登记）：D31 steer 语义（promote 后模型可见；取消保留未消费）；D32 后台任务归属（后台结果必须回注事件轨）；D33 规则优先级（档位打底 + pattern 收紧/放宽 + 可审计）；D34 压缩可解释（每次压缩落决策事件）；D35 review 门槛（高风险命令默认第二模型复核，可配关）；D36 Esc 路由（modal > 运行中任务 > composer，写死顺序）。

## 3. 分刀排期（单模块单刀，顺序即依赖序）

### Wave 1 —— 裁决与工具地基（正确性天花板）

- **刀 1（workspace.permission）：pattern 规则层** ✅ **DONE 2026-09-12**：`TPermRule{Tool, Match, Decision}` + 静态/Learned 拼接 last-match-wins + `LearnPermRule` 去重 + `ExternalAsk` 越界门 + doom 门（`NotePermCall` 计数）+ `ExportPermRules` 行协议；顺序 M11→规则→档位底线→策略。对照 §3.3/§3.11（借 opencode 规则形状，拒其纯规则无档位；档位保留作底）。门测：`test_permission` 91→**101**（旧 91 零修改全绿）。DoD：`git * allow / rm * deny` 同文件断言绿。D33 落地 design-conventions §7 + permission CONTRACT §4.9。CLI `permission rules` 接线后移（输出面函数已备）。
- **刀 2（tools，新单元 tools.search）：内容检索** ✅ **DONE 2026-09-12**：`code888.tools.search` 单单元双工具（Grep literal 递归 + Glob 委托 core.fs.glob，禁第二套 glob；点目录/二进制/超大跳过；双帽 marker；`ReadFileHead` 从 tools.fs 导出复用）。对照 opencode grep/glob。门测：`test_tools` 90→**102**（注册集 9→11 同步）。DoD：4 命中行精确断言 + 二进制/隐藏/越界/截断全绿。
- **刀 3（tools，新单元 tools.question）：反问工具** ✅ **DONE 2026-09-12**：`code888.tools.question`（严格解析 + 作答校验 + 答案 JSON；`TQuestionProvider` 启动期注入，nil 时 headless 拒绝并记入结果；pcMeta 走 policy 确认，同 Plan 范式）。对照 opencode question。门测：`test_tools` 102→**110**（注册集 11→12 同步）。DoD：单选/多选往返 + 无通道/坏标签/空题/超帽全绿。
- **刀 4（tools，新单元 tools.patch）：补丁工具** ✅ **DONE 2026-09-12**：`code888.tools.patch`（纯核 ParseUnifiedPatch/ApplyPatchToLines/Split/Join + Invoke FS 装配；无 fuzz 精确匹配；a//b/ 剥离；/dev/null 新建删除；dry_run；`ReadFileHead` 从 tools.fs 导出复用）。对照 opencode apply_patch。门测：`test_tools` 110→**120**（注册集 12→13 同步）。DoD：解析/应用/错位/偏移/换行/dry_run/往返/越界全绿。

### Wave 2 —— 循环与并发（agent 心脏）

- **刀 5（runtime，新单元 runtime.steer）：steer 落地** ✅ **DONE 2026-09-12**：`TSteerBox` 锁守卫有界 FIFO（cap 8，满丢最旧 + DroppedCount）+ `TSteerTarget` stCurrent/stNext + `TRuntime.SteerTurnText`/`SteerBox` + cluster `SteerText`（stNext 等价 admit，空文本拒收）+ `ITurnHost.DrainSteer` + turn 轮次边界取用重推理（陈旧 ToolCalls 跳过）+ `EK_USER_MESSAGE_STEERED` 稳定集（提交审计事件，取用 `RecordMessage` 落盘）。对照 codex TurnInputMode（借路由语义，拒 mailbox 跨会话）+ opencode 保留语义 + grok 取消三态。门测：新 `tests/runtime/test_steer.lpr` **8 用例**（盒顺序/截顶/取用落盘/空拒收/stNext 排队/turn 中重定向/取消保留）+ protocol 稳定集 +1。DoD：turn 中追问取用后重推理可见 + 取消后保留可消费（门测断言绿）。
- **刀 6（runtime.subagent v2）：子代理团队** ✅ **DONE 2026-09-12**：`fork_turns`（none/all/recent:N，上限 50，纯函数装配）+ `max_rounds` 输入键 + `RunSubagentOpts`（mailbox 轮次边界重定向 / 成员级 cancel / AllowConfirm fail-closed / 共享账户记账）+ `TSubagentTeam`（core 线程池扇出，cap 8；WaitAll/Interrupt/SendMessage/PendingMessages；结果按装配序回填；登记簿加锁）+ turn 纯 run_agent 批（>1）自动扇出（`PrepareToolCall` 前置单源，逐行迁入；混合批串行；超帽回落）。对照 codex multi_agents（借生存期）+ grok coordinator（借记账），拒跨会话 mailbox。门测：新 `tests/runtime/test_team.lpr` **15 用例** + `test-runtime` 聚合双二进制。DoD：双成员 300ms 睡眠 550ms 线内完成 + 中断/发消息/超时确定性绿。run_agent schema 文面 + `AgentCap.Parallel` 翻转留待 tools 触碰刀补齐（fail-closed 行为已定）。
- **刀 7（runtime，新单元 runtime.jobs）：后台任务** ✅ **DONE 2026-09-12**：`TJobRegistry`（有界 8；`StartJob` + started 落轨 / `WaitJob` / `CancelJob` 幂等 / `PromoteJob` 取全量 / `DrainFinished` 合成 `job:<id>` tool 消息一次回注；未落轨完成项永不淘汰；完成载荷截帽 4000）+ `run_agent background:true` 前台转后台（回执即 part）+ turn 首轮前/轮次边界自动回注重推理 + 纯批内后台分流 + `TRuntime` 查询等待取消转前台面（`Cancel` 不波及后台）。对照 opencode BackgroundJob（借状态机，拒内存态结果）+ grok TasksPane（借回注；托盘 UI 挂 Wave 4）。门测：新 `tests/runtime/test_jobs.lpr` **13 用例**（`test-runtime` 聚合三二进制）+ protocol 稳定集 +2。DoD：后台结果现身事件轨 + 下轮上下文（门测断言绿）。`EK_JOB_*` 落 protocol 系 §2.9.1 扩类流程。
- **刀 8（runtime）：插话与取消扇出** ✅ **DONE 2026-09-12**：`TRuntime.Interject`（独立中断盒复用 steer 形 + `user_message_interjected` 审计；`ExecuteBatch` 批首/批间抢占，剩余标 interrupted 不再执行，照常重推理；team 只拦起跑边界）+ 取消三态 `cpAlwaysStop/cpAlwaysContinue/cpAsk`（默认零变化；ask 经确认通道，无通道 fail-closed 停；`Cancel`/`RequestCancel` 同门；成员经既有轮询感知）。对照 grok turn.rs。门测：新 `tests/runtime/test_interject.lpr` **7 用例** + protocol 稳定集 +1。DoD：批中注入后半批零执行 + ask 拒绝不断链（门测断言绿）。

### Wave 3 —— 上下文与记忆（长会话不丢）

- **刀 9（runtime.compact）：预算化压缩** ✅ **DONE 2026-09-12**：`TCompactKnobs`（`tail_turns=5/preserve_recent=10/prune=True/token_budget=0=关/auto=True`，protocol 共享）+ `PlanCompaction` 纯函数（尾部第 N user 起保留，preserve 取并；零 user 全可压）+ `EstimateMessageTokens`（4 字符 1 token）+ 双路径（溢出应急语义逐行保持 + `CompactBudgeted` 旋钮规划剪枝）+ `RequestCompletion` 循环顶自动触发（不耗溢出预算）+ `CompactProvider` 分流（两条路径共用，nil=主）+ Pre 否决（fail 决策可观测）/Post 通知 hooks + D34 决策事件（复用 `EK_META_COMPACTED`，kept 实测）。对照 opencode compaction（借旋钮）+ codex 预算。门测：新 `tests/runtime/test_compact.lpr` **16 用例**（`test-runtime` 聚合五二进制）。DoD：预算超限自动压缩续跑 + 决策事件可解释（门测断言绿）。
- **刀 10（session，新单元 session.checkpoint）：多域检查点** ✅ **DONE 2026-09-12**：`TCheckpointManager`（水位 + 脏文件快照 staging 原子提交 + patch 32KB 截帽 + HEAD/index 联合恢复 + `checkpoint_created` 审计）+ `RollbackTurns(N)`（codex user-turn 定界，超量 clamp 留预上下文，先落 `pre-rollback` 点）+ `RollbackTo(id)` + `ArchiveSession`（自身 + 同桶 parent 链子孙 → `_archived`，成功脱钩）+ `checkpoints.json` 缓存索引（拒 SQLite；缺失/损坏/失配扫目录重建）+ 回滚 marker（`drop_messages` 丢尾 fold，`meta_compacted` 仍 `kept` 留后缀，不改写 jsonl）+ runtime 每 prompt 落点（`RunTurn` 顶，默认关；`TRuntimeCheckpointHost` root + 懒 git）。对照 grok checkpoint（借联合语义）+ codex rollback/archive（借定界）。门测：`test_session` **+20** + 新 `tests/runtime/test_checkpoint_wire.lpr` **6 用例**（含真仓 untracked/非 git）+ protocol 稳定集 +2。DoD：回滚后 Load 重放一致 + 联合恢复内容正确（门测断言绿）。
- **刀 11（tools，新单元 tools.lsp）：LSP 感知** ✅ **DONE 2026-09-12**：单 `Lsp` 工具 + operation 枚举（symbols/workspace_symbols/definition/references/callers/callees，prepare+来去两跳）+ 独立 `LspDiagnostics`（`textDocument/diagnostic` 拉取 → `<diagnostics>` 回注块，干净 `(clean)`）+ stdio JSON-RPC（成帧/跳过通知/id 匹配；同步阻塞读，悬挂服务器为诚实边界）+ 5 主流内置（python/typescript/rust/go/clangd，候选回退；40+ 全表后移）+ JSON 服务器配置（tools 内自校验）+ `ILspTransport` fake 注入。对照 opencode lsp（借单工具形；超其 diagnostics 缺位）。门测：`test_tools` **+15**（含 fake 传输三端到端；注册表 13→15）。DoD：符号/定义/诊断三路可用（fake 断言绿；真服务器待环境）。
- **刀 12（provider）：模型路由** ✅ **DONE 2026-09-12**：新单元 `code888.provider.routing`（`TModelVariant` 具名 + small/large 档 + 同名覆盖 + `BindVariant` 注册表绑定，未知名 fail-closed）+ `TModelRouter` 任务分流（title/summary→small，未配回落 main；chat/plan-review 恒主路）+ `CompactionProvider` = summary 路由（knife 9 槽填充式，CLI 装配 Wave 4）+ `AddLocalModel` 本地目录表（compat 实例 + small variant 一次登记）+ `BuildCompatProvider` 泛接入点（75+ 不自研）。对照 opencode models（借 variant/分流义；拒 cost 表）。门测：`test_provider` **+10**。DoD：便宜/主路实例分离 + 回落恒主（门测断言绿）。

### Wave 4 —— 交互与分发（体验封顶）

- **刀 13（tui）：Esc 三段 + 审批视图** ✅ **DONE 2026-09-12**：新单元 `code888.tui.escape`（`ResolveEscapeTarget` modal>task>composer>none 纯决策；confirm 门例外文档化）+ 新单元 `code888.tui.review`（`ReviewOpen/ReviewKey/ReviewReversePatch/ReviewRenderRows/ReviewTranscriptPreview` 纯状态机；关闭性决策未接受 hunks 经 core `ApplyPatch(reverse)` 恢复，默认全接受=零恢复；`kReviewMaxRows=400` 行帽）+ `efReviewOpen`/`/review`（slash 表 13→14）+ loop 注入（SessionHome/WorkRoot，换绑重注）+ 会话接受记忆。对照 codex bottom_pane/diff_render（借四键+hunk toggle+unified 义；拒执行审批同模态/拒 Esc 直杀）。门测：新 `tests/tui/test_review.lpr` **21 用例** + `test_app` +4（modal>task>composer>none 分层）+ `test_session` esc-slash 保输入改写 + slash 表 14 钉住；真 TTY 冒烟 +4 轮（8.9 slash-Esc 保输入 / 8.10 idle-Esc no-op / 8.11 review-Esc 中止 / 8.12 review-n 拒绝 + worktree 零误伤）。DoD：弹窗开着按 Esc 不杀任务 + 复核拒绝不改 worktree（门测/冒烟断言绿）。D36 落地 design-conventions §7 + tui CONTRACT §4.1。附带门禁修复（非本刀，独立提交）：core 精简掉 penalties/top_k 一等字段后 `fix(provider)`循先例切回 ExtraJson（`test_provider` 159 绿）。
- **刀 14（tools/runtime）：Plan 闭环** ✅ **DONE 2026-09-12**：新单元 `code888.tools.planmode`（`PlanModeAllowsTool` 纯门：只读 + plan/todo/question/plan_exit 放行，WriteFile 仅 `plans/` 放行，Exec/ApplyPatch/run_agent 嵌套全拒）+ `run_agent mode:"plan"` 键（`TSubagentRunOpts.PlanMode`，team 成员输入自带；裁决后确认前强制，预批准不豁免）+ 新工具 `plan_exit`（pcMeta 静态 NeedsConfirm，批准=切 build 标记；审计沿 plan 轨；注册表 15→16）+ D35 高风险复核（`IsHighRiskCommand` v1 模式集 + `ParseReviewVerdict` 保守 APPROVE 开头 + `ToolExec` 门：无通道/故障/拒绝 fail-closed；`TProviderCommandReviewer` provider 单回合；`SetProvider` 即绑通道；env 默认开 + `tools.review_high_risk` TOML 可配关）。对照 opencode plan mode + codex Guardian（借只读/设防义；拒本地策略表）。门测：`test_tools` **+9** + 新 `tests/runtime/test_plan.lpr` **5 用例**（`test-runtime` 聚合）。DoD：plan 只读 agent 写盘被拒 + 高风险无通道被拒（门测断言绿）。D35 落地 design-conventions §7 + tools/runtime CONTRACT。
- **刀 15（tools，新单元 tools.skill + promptlib 扩展）：Skills** ✅ **DONE 2026-09-12**：新单元 `code888.tools.skill`（`ParseSkillFile` frontmatter 纯解析 + `DiscoverSkills` 项目 `.code888/skills` + 全局（CODE888_HOME/HOME）双源同名项目优先 + `skill` 按需加载工具，只读，注册表 16→17）+ 分级 explore（`tier:"explore"`/`mode:"explore"`→`ExploreAllowsTool` 纯门，只读行，比 plan 更严；runtime 3 行透传 + 同位置强制）+ promptlib 扩展 `TuiPromptSkillCandidates`（名/描述双向子串前缀优先，无 IO）。对照 opencode skill + codex skills（借目录形/按需加载义；拒同权重——项目优先）。persona 目录管理面后移。门测：`test_tools` **+8** + `test_plan` **+2** + `test_promptlib` **+2**（=12）。DoD：发现/加载/分级断言绿。
- **刀 16（server + tui）：扩展面** ✅ **DONE 2026-09-12**：新单元 `code888.server.commands`（`BuiltinCommands` 内置 14 项与 slash 表同源镜像 + `MergeCommands` builtin>skill>mcp 先胜去重 256 上限 + `CommandsForRoot` 一键装配（MCP 预留恒空）+ `CommandsToJson` 体）+ 新单元 `code888.server.ide`（`METHOD_IDE_CONTEXT/GET` 常量 + `ParseIdeContext` 纯解析 fail-closed + `IdeContextToJson` + server 级 `FIdeContext` 最近推送与 `FOpenDocs` 同锁，消费注入 turn 后移）+ agent 分发三方法（`commands/list{root?}`/`ide/context`/`ide/context/get`，非法推送 -32602）+ schema 三行 + 新单元 `code888.tui.keybinds`（四动作 cancel/subview_next/scroll_top/scroll_bottom + `ParseKeybindValue` 词表 + `DefaultKeybinds` 零漂移 + `TrySetKeybind` 拒绝沿默认 + `TuiMapKeyBinds` 自定义优先回落；装配 launch `keybinds.<动作>`→session→loop 双调用点）。对照 opencode command/keybinds/ide（借三源合并/动作键表/selection 引用义；拒文件命令执行体/leader 序列/双向控制面）。门测 **+10**（test_agent +7：合并×3 + RPC×4；test_input +3；另 schema 断言 +3）。DoD：三源顺序/来源 + 内建胜冲突 + 预留空 + 非法推送 -32602 + 推送查询往返 + 默认键位零漂移断言绿。
- **刀 17（server）：SDK 使能** ✅ **DONE 2026-09-12**：类型化 schema 冻结（`TSchemaField{名称/类型/必填}` + `result` 形名 12 种：InitCaps/Null/NoResult/SessionRef/TurnResult/StateSnapshot(|SessionsList 列表模式）/DocumentsList/Ack/CommandsList/IdeContext/Pong/StatusInfo；`eventFrame` 帧形 `{sessionId!,kind!,payload?}`；显式声明替代字段名推断）+ 取消 signal 语义冻结（`turn/cancel` 幂等 + 并发不过闩 + 结果恒 null + 未知会话 scope 门 -32602，S6/S14 行为零改动）+ 流式事件契约（CONTRACT §9.2：LSP 成帧/单连接单写者有序/session_start 先于响应/异步 turn 同 id 回执/订阅语义）。对照 codex SDK（借类型化 schema/取消信号/有序事件义；拒 spawn-CLI 传输——本仓 SDK 连 daemon/stdio）。门测 **+4**（test_agent 64→**68**：方法集快照 23/类型化参数/事件帧错误码/取消 null 幂等）。DoD：方法增删改名即红 + 手写 SDK 无需猜（形/序/错全钉死）。
- **刀 18（cli/server）：分享导出** ✅ **DONE 2026-09-12**：新单元 `code888.session.export`（`SanitizeText` 纯扫描：secret 键 `:`/`=` 形 + `Bearer` + PEM 整块，JSON `\"`/`\n` 转义双形识别，标记 `[redacted]`/`[redacted:private-key]` 恒保行 JSON 合法，干净文本逐字节一致 + 计数；`ExportSessionToJson` 经 `LoadSessionById` 定位 → 坏行/8MB 超限 fail-closed → `ExportDoc{version:1,session,workspace,sanitized,redactions,destination,events[]}`）+ 分享三态骨架（`TShareMode` manual/auto/disabled + `ResolveShareMode` 空=manual/未知→disabled + env `CODE888_SHARE` 覆盖 + `ShareLinkAllowed` file 恒放行/link 三态恒拒各给其理由；公网 relay 列非目标）+ CLI `export --session! [--out] [--raw] [--share-link]`（脱敏默认开，退出 0/1/2/3；help/补全词表/README §2.1 同步）+ server `code888/session/export{sessionId!,sanitize?=true,destination?=file}`（缺席 -32602；server 侧三态只读 env）+ schema 24 行（快照 23→24 同步）。对照 opencode export/share（借分享发布义；三态与脱敏打标为 code888 自定，2026-09-12 复核：opencode share 为 URL 结构、无三态、无导出脱敏；拒 part-schema 耦合/云 relay）。门测 **+11**（test_session +8：JSON 对/env 对/Bearer+PEM 双形/干净一致/脱敏往返/raw 保留/缺席 fail-closed/三态骨架；test_agent +1：导出 RPC 默认脱敏/缺席/link 拒；test_phase1 +2：export 解析/守卫，另 zsh 快照随补全词表同步）。DoD：密钥零泄漏（脱敏往返断言）+ link 三态理由分明 + 导出文档自解析断言绿。

### 非目标（诚实边界）

语音链路与多媒体生成、云 hub 与公网 relay、75+ provider 全量自研、SQLite、完整 IDE 插件本体、video overlay。触发条件出现时另立专项。

## 4. 模块与门测登记影响

新增单元：tools.grep、tools.glob（二者可合一单元 tools.search，刀 2 定）、tools.question、tools.patch、tools.lsp、tools.skill、runtime.steer、runtime.jobs、session.checkpoint。registry 与 check-modules layer() 随首刀登记（tools.*→L2，runtime.*→L3，session.checkpoint→L2 纵列）。门测目标：沿用 `tests/<module>`，总量 +约200 用例；bench：steer 帧延迟 + prune 吞吐两条新护栏。

## 5. 六维最佳形态（每刀通查清单）

模块化：新逻辑只进新单元，门面薄转发；性能：检索/回注/压缩路径先写 bench 上限再实现；高级感：审批/diff/steer 三处零闪烁零消失（K71 语义继承）；复用度：预算/队列/规则三件套跨刀复用，禁第二套；稳定性：全部 fail-closed（规则缺省、压缩失败保旧窗、后台崩溃回注错误）；完整性：DoD 逐刀含门测数 + 冒烟 + 文档三件（CONTRACT/ARCH/ROADMAP§8）。

## 6. 验收

Wave 级 DoD：Wave1（`git status` 放行且 `rm -rf` 被拒同文件断言 + 检索/反问/patch 全绿）；Wave2（turn 中追问 1 帧可见 + 后台任务崩溃后事件轨可查）；Wave3（15 万 token 会话压缩后关键事实问答不丢 + rewind 回滚前后 diff 一致）；Wave4（弹窗开着按 Esc 不杀任务 + plan 只读 agent 写盘被拒 + 导出 sanitize 无密钥泄漏）。全局门：`make test` + check-modules + docs-check + smoke-tui 全绿；性能零衰退（bench-check）。
