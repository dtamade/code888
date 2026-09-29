# 完整整改超越计划（FINAL 落盘）
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

> 状态：**FINAL（2026-09-12 落盘）** · 前身 `surpass-gap-plan.md`（分刀收口记录）· 本文件是超越的验收口径与防退化契约。
> 进度权威：[`ROADMAP.md`](../../plans/ROADMAP.md) §8（套件/条目数只在那里登记，本文件不复制数字）。
> 决策权威：[`design-conventions.md`](../../design-conventions.md) §7（D31–D36）+ 各模块 CONTRACT。
> 三仓对照索引：[`reference-codebases.md`](../../reference-codebases.md) §3（codex / opencode / grok-build，2026-09-12 实证）。
> 纪律：一次主攻一个模块（ROADMAP §1.2）；core 反哺先开 worktree（AGENTS.md §7）。

## 0. 超越定义（可测量，不是口号）

| 主题 | 三家最强 | code888 超越线（验收句） |
|------|----------|--------------------------|
| steer/中断 | codex steer+queue+suspend；opencode 保留未消费 | turn 中追问轮次边界内取用并重推理、零闪烁（K71 整轮重启无感语义继承）；取消保留未 promote 输入，可恢复可重放 |
| 子代理 | codex 多智能体 + fork_turns；grok 后台托盘记账 | 并行扇出 + 前台可转后台 + 成员级取消/发消息，**结果全部回注事件轨**（opencode 自注非 durable、grok 走 oneshot 内存通道，D32 否决内存态完成） |
| 权限 | opencode pattern 规则 last-match-wins | pattern 规则 + 枚举档位双层：档位 fail-closed 打底，规则在其上收紧（放宽不得突破档位底线：allow 不得放宽 read-only），**可审计导出**（D33） |
| compaction | opencode 三旋钮 + 插件钩子 | 三旋钮 + 预算 + 自动续跑 + 压缩前后 hooks，**每次压缩落决策事件**（保留哪几 turns、为什么，D34） |
| review | codex review 线程 + Guardian 复核 | 高风险命令执行前第二模型复核（默认开、可配关），拒绝 fail-closed；文件补丁审批结论与 diff 同屏（刀 13），命令复核结论落工具结果可审计（D35） |
| checkpoint | grok session RewindPoint/GetRewindPoints + workspace FileRewind（双域 rewind 点）+ hunk 身份（xai-hunk-tracker） | 按需开的每 prompt 多域检查点（默认关；HEAD/index/脏文件联合）+ 回滚 marker 可重放 + 归档分桶（拒 SQLite 不变） |
| 渲染性能 | code888 已超 grok（打字帧微秒级） | 保持领先 + 护栏常驻回归：`bench-check` 红即拦，不接受“感觉变慢” |

## 1. 三仓对照结论（借什么 / 拒什么，一句话版）

- steer：借 codex 路由语义（`TurnInputMode`）+ grok 取消分类（`cancel_then_send`/`queued_after_cancel`）；取消三态偏好（`cpAlwaysStop`/`cpAlwaysContinue`/`cpAsk`）与取消保留未消费输入为 code888 自定（D31）；**拒** codex mailbox（turn 内投递相位 `MailboxDeliveryPhase`，同步模型无投递时机）。
- 子代理：借 codex 子代理模型（`fork_turns`/`subagent_notifications`）+ grok 子会话记账（`child_session_id` 跟踪）；**拒** mailbox 投递时机（`MailboxDeliveryPhase` turn 相位，同步模型无此时机）、Effect Service 注册表（`@opencode/v2/ToolRegistry`，同步模型借用不了）。
- 后台任务：借 opencode 后台状态机（Start/Finish/Promote/Extend 结果类型）；结果回注事件轨为 code888 自定（D32）；**拒**内存态结果。
- 工具：借 opencode grep/glob/question/apply_patch 单工具形状；**拒**进程 CLI 主路径（走 core facade）、动态插件发现（D25 语义工具为主）。
- plan：借 opencode plan 进出问询（plan-enter/exit）+ codex Guardian 分类复核义（GuardianV2）；只读门（`PlanModeAllowsTool`）为 code888 自定；**拒**本地策略表复核（走 provider 第二模型）。
- compaction：借 opencode 旋钮 + codex 预算；**拒**远端压缩两遍、百分比阈值（无窗口概念）。
- checkpoint：借 grok rewind 点语义（session `RewindPoint`/`GetRewindPoints` + workspace `rewind_to`/`FileRewind`）+ codex user-turn 定界 + rollback/archive；**拒** SQLite 索引（events.jsonl 单一真源不动）。
- LSP：借 opencode 单工具形；**超**其工具面 diagnostics 缺位（已核：opencode `tool/lsp.ts` 无 diagnostic，code888 独立 `LspDiagnostics` 回注块）。
- 权限：借 opencode 规则形状；**拒**其纯规则无档位（档位保留作底，fail-closed）。
- SDK：借 codex 类型化 schema + 取消信号 + 有序事件义；**拒** spawn-CLI 传输（本仓连 daemon/stdio）。
- 分享导出：借 opencode 分享（`share_url` 发布）义；三态（manual/auto/disabled）与脱敏打标（secret 键/`Bearer`/PEM 整块→`[redacted]`）为 code888 自定（已核：opencode share 为 URL 结构、无三态、无导出脱敏）；**拒** part-schema 耦合 + 云 relay。
- 模型路由：借 opencode variant/分流义；**拒** cost 表自研（多 provider 走泛接入点 `BuildCompatProvider`，不自研）。
- 交互：借 codex `diff_render` 逐 hunk 分块渲染义（diffy::Hunk）+ unified 差分格式；hunk 级 toggle（`rkToggle`）与 ReviewKey 决策机为 code888 自有；**拒**执行审批同模态、Esc 直杀（D36 写死 modal > 任务 > composer）。

## 2. 18 刀收口矩阵（Wave 即依赖序，单模块单刀）

> 明细与门测数见 `surpass-gap-plan.md` §3 + ROADMAP §8；本表只钉模块/单元/DoD，防止口径漂移。
> 单模块纪律：业务逻辑只落主模块；跨模块刀（14/16/18）允许**薄装配豁免**——装配侧只做接线/快照同步/文面同步（slash 表钉住、schema 快照、CLI 分发），禁业务逻辑。

### Wave 1 —— 裁决与工具地基

| 刀 | 模块 | 新单元 | DoD（一句话） |
|----|------|--------|---------------|
| 1 | workspace.permission | —（规则层进现有单元） | `git *` 放行且 `rm *` 被拒，同文件断言绿；顺序 CLI `--allow/--deny`（M11 cli）→规则→档位底线→策略，allow 不得放宽 read-only |
| 2 | tools | `code888.tools.search`（Grep+Glob 合一） | 命中行精确断言 + 二进制/隐藏/越界/截断全绿；Glob 委托 core.fs.glob，禁第二套 |
| 3 | tools | `code888.tools.question` | 单选/多选往返 + 无通道/坏标签/空题/超帽全绿；nil 通道 headless 诚实拒绝 |
| 4 | tools | `code888.tools.patch` | 解析/应用/错位/偏移/换行/dry_run/往返/越界全绿；无 fuzz 精确匹配 |

### Wave 2 —— 循环与并发（agent 心脏）

| 刀 | 模块 | 新单元 | DoD（一句话） |
|----|------|--------|---------------|
| 5 | runtime | `code888.runtime.steer` | turn 中追问取用后重推理可见 + 取消后保留可消费；有界 8，满丢最旧可计数 |
| 6 | runtime | `code888.runtime.subagent` 内团队簇（现有单元，不新起单元） | 双成员睡眠并行扇出时限内完成 + 中断/发消息/超时确定性绿；纯 run_agent 批自动扇出，混合批串行 |
| 7 | runtime | `code888.runtime.jobs` | 后台结果现身事件轨 + 下轮上下文；未落轨完成项永不淘汰 |
| 8 | runtime | —（宿主：`runtime.pas` 入口 + `runtime.steer` 中断盒 + `runtime.cluster` 批间抢占） | 批中注入后半批零执行 + ask 无通道 fail-closed 不断链 |

### Wave 3 —— 上下文与记忆

| 刀 | 模块 | 新单元 | DoD（一句话） |
|----|------|--------|---------------|
| 9 | runtime | `code888.runtime.compact` | 预算超限自动压缩续跑 + 决策事件可解释；压缩失败保旧窗 |
| 10 | session | `code888.session.checkpoint` | 回滚后 Load 重放一致 + HEAD/index/脏文件联合恢复正确；缺失/损坏索引扫目录重建 |
| 11 | tools | `code888.tools.lsp` | 符号/定义/诊断三路 fake 断言绿；悬挂服务器诚实阻塞为已知边界 |
| 12 | provider | `code888.provider.routing` | 便宜/主路实例分离 + 未知名 fail-closed + 未配回落恒主 |

### Wave 4 —— 交互与分发

| 刀 | 模块 | 新单元 | DoD（一句话） |
|----|------|--------|---------------|
| 13 | tui | `code888.tui.escape` + `code888.tui.review` | 弹窗开着按 Esc 不杀任务 + 复核拒绝不改 worktree；恢复经 workspace/git 包装 + ApplyPatch reverse；真 TTY 冒烟 8.9–8.12 |
| 14 | tools（主）+ runtime（薄装配：裁决后确认前强制点） | `code888.tools.planmode`（+ plan_exit 工具） | plan 只读 agent 写盘被拒 + 高风险无通道被拒；预批准不豁免复核 |
| 15 | tools（主）+ promptlib（薄装配） | `code888.tools.skill`（发现/加载；分级 explore 门与 plan 门同源，落在 `code888.tools.planmode`） | 发现/加载/分级断言绿；项目源优先全局源 |
| 16 | server（主）+ tui（薄装配） | `code888.server.commands` + `code888.server.ide` + `code888.tui.keybinds` | 三源顺序/来源 + 内建胜冲突 + 非法推送 -32602 + 默认键位零漂移 |
| 17 | server | —（宿主：`server.schema` 类型冻结 + `server.agent` 分发语义零改动） | 方法增删改名即红；取消幂等 null；事件帧有序可测 |
| 18 | session（主）+ cli/server（薄装配） | `code888.session.export` | 脱敏往返零泄漏 + link 三态理由分明 + `--raw` 保留可测 |

## 3. 六维最佳形态（每刀通查，落地检查单）

1. **模块化**：新逻辑只进新单元，门面薄转发；`uses` 增删先改 `module-registry.md` + bridge §4，再跑 `make code888` 全量编译；删转发/改签名先 grep 全仓调用方。
2. **性能**：检索/回注/压缩路径先定 bench 上限再实现；`bench-check` 红即拦；单槽常驻 0 阻塞（实现先例见 `code888.hooks.runner.TSingleSlotRunner`，阈值以 `bench-check` 为准）；拒绝全局定时器秒级重渲（重试窗口有界差分先例：窗长随快照投影、衰减归 UI 单点）。
3. **高级感**：审批/diff/steer 三处零闪烁零消失（K71 语义继承：旧草稿冻结 + 新流首帧原子替换）；affordance 标签弱化、按钮 hover、状态行瞬态 hint 走既有 token/状态行通道，不另起 overlay。
4. **复用度**：预算/队列/规则三件套跨刀复用，禁第二套 glob/第二套 http/第二套截断；帽策略单源（`LLMClampRetryHintMs` 先例）优先复用；已验实例：jobs 复用 `TSubagentTeam` 单成员（确认 fail-closed、共享记账）、session 门面别名 `TCheckpointManager` 薄转发、`tools.fs` 单源（search 复用 `ReadFileHead`，patch 复用 `ReadFileText`）。
5. **稳定性**：全部 fail-closed（规则缺省、压缩失败保旧窗、后台崩溃回注错误、门回调异常视同 block、非法推送 -32602、link 分享恒拒给理由）；`initialization/finalization` 显式生命周期；锁分层（gate 门闩 + table 互斥，`FSubMut` 隔离回调重入）。
6. **完整性**：DoD = 门测数 + 真 TTY/冒烟 + 文档三件（CONTRACT/ARCH/ROADMAP §8 登记）；辨别红（先写红再复绿）+ pty/tmux E2E 字节级实证优先于截图。

## 4. 防退化门禁（常驻，不接受口头绿）

```text
make test            # 全量门测（权威计数见 ROADMAP §8）
make check-modules   # 依赖朝内 + RTL 干净 + core 门面收敛（全绿即过，不引计数）
make docs-check      # 相对引链 + CLI 枚举漂移
make bench-check     # 性能阈值回归
make release-check   # version/help 双跑一致
python3 scripts/smoke_tui.py  # 真 TTY 冒烟（含 Esc/review 回归轮）
```

- 任一红：停下一刀，先修门禁（core 缺陷就地修，不在 code888 侧绕过）。
- bench 护栏 ✅ 已闭环（2026-09-13）：steer 帧延迟 + prune 规划吞吐阈值行已进 `bench-check`（见 §5 P1），`make bench-check` 全绿即放行标准。
- TUI 像素/布局回归：`scripts/check-tui-pixels.sh`、`check-tui-resize.sh` 按需跑，不常驻全量。

## 5. 残留与非目标（诚实边界，不欠账）

**P1 跟进（2026-09-13 goal 已闭环）：**

- bench 护栏 ✅ DONE：`runtime.Steer.submit-drain`（Submit→TakePending 2000 往返/轮）+ `runtime.Compact.prune-plan`（`PlanCompaction` 500 消息×3/轮）两用例进 `benchmarks/phase1/bench_phase1.lpr`；阈值行进 `bench-check.sh`（200ms 门窗 5 轮最差值×5：steer 最差 1.07ms→5350，prune 最差 1.35ms→6750；证据 `bench-phase1-r[1-5].log`），`make bench-check` 全绿无 no-threshold。

**P2 跟进（2026-09-13 goal 收口；未满足项保留触发条件原文）：**

- 刀 1 ✅ DONE：CLI `permission rules` 输出面接线（`ccPermissionRules` + M11 `--allow/--deny` 透传 + `--format`/定长/会话旗标三门对齐 B169/B174/B179；门测 3，见 cli/CONTRACT）。
- 刀 6 ⏳ 未做：`AgentCap.Parallel` 文面翻转与 tools 触碰刀补齐（行为已 fail-closed，先行为后文面）——触发条件“tools 触碰刀”未发生；且 `.Parallel` 当前无调度消费者，翻转文面证明不了任何行为，不做 theater 翻转。触发条件原文保留。
- 刀 11 ✅ 可用（验证闭环）：真语言服务器端到端（fake 已绿，真服务器待环境）——默认即真 stdio 传输（fake 只注入测试）；2026-09-13 持真 clangd 实测 `workspace_symbols` + `documentSymbol`（`helper` 回显）双绿，证据见 goal scratch `lsp-real.log`；提交套件保持 fake hermetic（无 clangd 机器上 `make test` 不得红）。
- 刀 12 ✅ DONE：`CompactionProvider` 的 CLI 装配位（路由槽已留；原定 Wave 4 装配未落地，转 P2，装配按需）——`model.small_provider` 配置键 + analyze 装配（坏名 fail-closed 1）+ 门测；槽位语义由既有 `TestCompactionProviderSplit` 覆盖。
- 刀 16：MCP 命令源恒空（预留位已钉 `CommandsForRoot`，有 MCP 才填）⏳ 未做，触发条件“有 MCP”未满足，原文保留；IDE 上下文消费注入 turn（收/查已冻，注入后移）✅ DONE（`BuildIdeInjectedText` + 响应 `ide_injected` 计数 + 门测 2，prompt 实物经 `LastUserText` 断言；见 server/CONTRACT）。
- 会话规模 ⏳ 未做：全量扫 meta 在会话量大时转索引（opencode 项目登记为对照锚，触发条件 = 启动扫描可感知变慢）——2026-09-13 实测真机 4 桶全量扫描 0.01–0.58s，无可感知变慢，触发条件未满足，原文保留（证据 goal scratch `session-scan.log`）。

**非目标（触发条件出现另立专项）：** 语音链路与多媒体生成、云 hub 与公网 relay、75+ provider 全量自研、SQLite、完整 IDE 插件本体、video overlay。

## 6. 下一步顺序（只认 ROADMAP）

1. 本文件落盘后，日常开工仍按 ROADMAP §1.3 第一个非 DONE 的 NEXT 模块；无 NEXT 就做 §5 P1/P2，不私下加戏。
2. 每刀开工前读本模块 CONTRACT + registry 允许依赖 + §1 对照行；改 Dn 先走 reference-codebases §2 全流程。
3. 后续变更纪律：`feat(<module>): …` 自行提交并写清说明；改动面有门测覆盖跑对应 `make test-*`，门面/运行时改动跑全量；新增/移动/归档文件同步 `docs/README` 索引 + `make docs-check`（design-conventions §6.3）。
