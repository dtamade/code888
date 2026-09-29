# 对标 grok-build 残留差距整改 Plan（可执行）
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

> 依据：本机实际代码（2026-09-22 现状）+ `docs/plans/surpass-final.md` FINAL（2026-09-12，18 刀已收口）+ `docs/plans/ROADMAP.md`（模块序权威）+ `docs/module-registry.md` + `docs/nextpas-core-bridge.md` + `AGENTS.md`。
> 本 Plan 只做 FINAL 之后仍被代码证实的残留差距，不重复 18 刀，不碰 FINAL §5 非目标与触发条件未满足项。
> 纪律：一次主攻一个模块（ROADMAP §1.2）；core 反哺先开 worktree（AGENTS.md §7）；测试只用 `nextpas.core.test`，基准只用 `nextpas.core.bench`；禁止 FPC RTL；无公网 LLM 默认门测。

## 0. 基线事实（写 Plan 前已核对）

- `src/code888.session.core.pas`（1,890 行）：`SaveMeta`（约 1295–1335 行）经 `WriteFileText(MetaPath, …)` 直接覆盖（1321 行）；`Fork` 拷贝 `events.jsonl` 经 `WriteFileText`（1705 行）；全局 `SaveMeta` 同样直接覆盖（1841 行）。`events.jsonl` 追加经 `IFile`（`EnsureEventFile` 469–476 行：`Open(EventsPath, [fmWrite, fmAppend, fmCreate])`）+ `Sync` 批量 64（`CODE888_EVENT_SYNC_BATCH = 64`，`code888.version.pas:41`）。core 侧已有原子写：`nextpas.core.fs.WriteAtomic`（`nextpas.core.fs.pas:433` → `fs.util.FsWriteAtomic`），`code888.workspace.worktree.store.pas` 已用（138/439–441/833–834 行），`code888.tui.runtimeport.cells.pas:643` 已用。结论：**session meta 是唯一仍直接覆盖的关键元数据**，残留成立。
- `src/code888.runtime.turn.pas`（747 行）：`ITurnHost`（30–78 行）约 25 个方法（Session/BudgetMgr/StateMgr/Approval/Confirm/ToolCtx/PermissionCtx/Hook/Deduct/WeightedTokens/AppendTurnFinished/ReInfer/SubagentRegistry/JobRegistry/DrainJobs/DrainInterject/DrainSteer/NowTs/AllTools/SetStateByEnum/CancelPending）。`TTurnRunner` 只经此接口回调用主对象。结论：拆分只转移代码、未降耦合，残留成立。
- `src/code888.tools.pas`：`RegisterCap` 17 个工具（base 14：ReadFile/ListDir/GitStatus/GitDiff/WriteFile/Exec/run_agent/todo/plan/plan_exit/Grep/Glob/Question/ApplyPatch + LSP/LspDiagnostics/Skill 在 447/454/462 行）。无 web fetch。`scripts/check-modules.sh`：`core_denied` 中 `nextpas.core.http*` 仅 `code888.provider*` 放行，注释明示“tools Fetch 落地时再开白名单”。registry tools 行同样写“Fetch 等实现内 core.http”。结论：fetch 是预留但未落地，残留成立；必须先改 registry + bridge + 脚本白名单。
- `src/code888.workspace.permission.pas`：`NetHostFromInput`/`CheckNetAllowlist`/`CheckNetDenylist` 已有；profile 三档 + WriteAllowlist 已有（FINAL 刀 1）。`src/code888.runtime.pas:50–51` 沙箱仅 `sbmNone/sbmBwrap`，`runtime.cluster.pas:869–870` 仅识别 `tools.sandbox=bwrap`。core 侧 `nextpas.core.process.sandbox.pas` 仅 `TSandboxSpec/BuildBwrapCommand/BwrapAvailable`（Linux only）。结论：profile 矩阵残留成立；通用部分必须走 core worktree。
- `src/code888.tui.statusproc.pas:16` 注释“（hooks.executor 同款 TChannel + TPlatformThreadRecord 单槽）”，自有 `TStatusCmdRunner`（44–49/337–520 行），未复用 `code888.hooks.runner.pas` 的 `TSingleSlotRunner<T>`（17 行起）。结论：同构重复成立，但 tui 行在 registry 中未登记依赖 hooks，直连违反 TC-DEP 精神；**本 Plan 不做跨模块合并**（见 R2），只冻结语义一致性（K5 观察项，不立刀）。
- `src/code888.tui.session.pas` 3,703 行、`src/code888.server.agent.pas` 2,293 行：FINAL 刀 13/17 未拆分。结论：God 文件残留成立，但排最后（P2），且只做无行为拆分。
- `src/code888.version.pas` 206 行：registry 明确登记为“目标常量单源（100+ 常量）+ guard layer()=1”，`make test-version` 已 12/12。结论：**不拆 version**（与 registry 冲突，见 R1）。
- FINAL §5 触发条件未满足项：会话规模索引（实测 0.01–0.58s，不慢）、MCP 命令源（无 MCP）、AgentCap.Parallel 文面（无消费者）；非目标：语音/多媒体生成、云 hub/relay、75+ provider、SQLite、完整 IDE 插件、video overlay。结论：**本 Plan 全部不碰**。

## 1. 依赖序总览（Wave 即执行序，不并行摊半成品）

```text
K1 session 原子化（M2）——无前置，风险最低，稳定性收益最高
 ↓
K2 turn 宿主拆分（M8）——依赖 K1（turn 重推理读会话快照，K1 先稳持久化语义）
 ↓
K3 联网取数 gated fetch（M4→M7→M9→M11 顺序单模块子刀）——依赖 K2（复用 ToolCtx/取消/截断通道）+ 文档先行
 ↓
K4 沙箱 profile 矩阵（core→M4→M8→M9/M11）——依赖 K3（复用 net  allowlist/denylist 语义与 permission 上下文装配位）
 ↓
K5 God 文件无行为拆分（M13 tui.session → M12 server.agent）——依赖 K1–K4（拆分时不掺任何行为变更，只搬运）
```

## 2. 分刀明细（每刀含 11 要素）

### K1 session meta 原子化（M2 session，主模块单刀）

- 问题：`meta.json` 三处直接覆盖（SaveMeta 1321、Fork 1705 路径的 Body 写、全局 Save 1841），崩溃/断电可留半写；`worktree.store` 与 `runtimeport.cells` 已用 `WriteAtomic`，session 是例外。
- 根因：早期 session 先实现 `WriteFileText` 快捷路径，core `WriteAtomic` 落地后未回填 session。
- 目标形态：`meta.json` 与 fork 拷贝一律 `WriteAtomic（tmp + rename）`；`events.jsonl` 追加语义不动（已 append + 批量 Sync）。
- 整改方案：`code888.session.core.pas` 内三处 `WriteFileText(meta/events)` 改经 `nextpas.core.fs.WriteAtomic`（`StringToUTF8Bytes` 组装，与 store 439–441 行同范式）；`EnsurePersistDir` 不动；错误仍包 `ESessionOpFailed` 同文案。
- 涉及范围：仅 `src/code888.session.core.pas` + `docs/session/CONTRACT.md`（持久化原子性一节）+ `tests/session/test_session.lpr` 新增用例。不碰 runtime/tools/tui/server。
- API/架构调整：无公开 API 增删改；`TSession.SaveMeta/Load` 语义不变（原子性为内部保证）。registry/bridge 无需改（session 已允许 core.fs）。
- 实现顺序：读 CONTRACT → 改三处 → 加门测 → 跑 `make test-session`。
- 前置依赖：无（core `WriteAtomic` 已存在，无需 core 反哺）。
- 测试与验证：新增 `TC-ATOMIC-001`（meta 写后必合法 JSON 可解析）、`TC-ATOMIC-002`（fork 拷贝与源字节一致）、`TC-ATOMIC-003`（写后会话目录无残留 tmp 文件 + 失败路径异常类型恒为 ESessionOpFailed——失败注入用只读目录或非法 home 二选一，由执行人按环境选定并在 commit message 记录，不得用“目录缺失”（EnsurePersistDir 会自动建目录，无法触发失败））。沿用 `nextpas.core.test`。
- 性能要求：`bench-check` 无新增阈值；`make test-session` 时长不劣化超 20%（以改前三次均值为基，由执行人记录）。
- 兼容性/迁移影响：文件格式零变更；旧 `meta.json` 直接兼容；无需迁移脚本。
- 完成标准：三处全部走 `WriteAtomic`（grep `WriteFileText.*meta.json` 在 session.core 零命中）；三用例绿；`make test-session && make check-modules && make docs-check` 全绿。

### K2 turn 宿主接口拆分（M8 runtime，主模块单刀，无行为变更）

- 问题：`ITurnHost` 约 25 方法，`TTurnRunner` 全量依赖主对象；改预算/审批/后台任一能力都要动同一接口。
- 根因：Wave 2（steer/jobs/subagent/interject）为赶收口把新能力以方法追加进同一宿主接口，未按能力正交拆分。
- 目标形态：按能力拆小接口，`TTurnRunner` 只依赖最小面；`TRuntime` 聚合实现（多接口继承），调用方无感。
- 整改方案（仅 `code888.runtime.turn.pas` + 同模块内 `runtime.*` 引用点）：拆为 `IBudgetHost`（DeductBudget/WeightedTokens/BudgetMgr）、`IApprovalHost`（ApprovalHas/Put/HasConfirmCallback/ConfirmAsk）、`IToolCtxHost`（InjectToolContext/AcquireToolCtx/PrepareDecisionContext/AllTools）、`IHookHost`（FireHook）、`IDrainHost`（DrainJobs/DrainInterject/DrainSteer）、`IContextHost`（Session/StateMgr/NowTs/SetStateByEnum/CancelPending）、`IRequestHost`（RequestAndFoldResilient）、`IFinishHost`（AppendTurnFinished/FinishWithText/AskIfDoomLoop）、`ITeamHost`（SubHost/RegisterSubagentStart/End/SubagentRegistry/JobRegistry——登记簿方法归 turn 宿主，不归 `ISubagentHost` 推理接口）。`ITurnHost = interface(ITeamHost)` 保持聚合别名兼容（FPC 只允许单继承，链式仅为聚合承载，无语义分层）；`TTurnRunner.Create` 签名不变，内部经 `QueryInterface` 逐一解析小接口（provider/agentbridge 惯例），`ISubagentHost` 经 `ITeamHost.SubHost` 方法取得；实现类（`TRuntimeTurnHost`）须在类声明中显式列出全部小接口（FPC QueryInterface 不应答继承祖先，qip 探针实证）。禁止改 turn 执行顺序、重试、预算数字、事件落轨。
- 涉及范围：仅 `src/code888.runtime.turn.pas`（主）+ `src/code888.runtime.hosts.pas` 类声明行 + `tests/runtime/test_steer.lpr`（K2 契约桩） + `docs/runtime/ARCHITECTURE.md §7.4-14。不碰 session/tools/permission/tui/server。
- API/架构调整：新增 9 个小接口（同 unit 内，方法归属见上，无家可归的方法不允许存在）；`ITurnHost` 保留为聚合别名（兼容），标注“新代码优先依赖小接口”；无 wire/事件变更。
- 实现顺序：冻结现有 `test-runtime` 基线（先跑三次记时）→ 拆接口 → 逐方法搬运 → 全量 `make test-runtime`。
- 前置依赖：K1（turn 读会话语义先稳；虽无代码依赖，但避免两刀同时动运行时语义）。
- 测试与验证：零新增行为用例；`tests/runtime/test_{steer,team,jobs,interject,compact,checkpoint_wire,plan,retry}.lpr` 全绿即过；加一个聚合契约用例（桩显式实现全部小接口后 9 路 `QueryInterface` 全通 + `Create` 对 nil SubHost fail-fast，`test_steer` K2 节）。
- 性能要求：`runtime.Steer.submit-drain` + `runtime.Compact.prune-plan` 两 bench 阈值（FINAL §5 已进 `bench-check`）不得红；`make bench-check` 全绿。
- 兼容性/迁移影响：`ITurnHost` 别名保留，外部（cli/server/tui）经 `TRuntime` 调用不受影响；`initialization/finalization` 无新增。
- 完成标准：`ITurnHost` 本体零方法（只继承小接口）或附“兼容别名冻结”注释；`grep "ITurnHost\."` 仅剩构造与聚合声明；`make test-runtime && make bench-check && make check-modules` 全绿。

### K3 联网取数 gated fetch（子刀顺序执行，每子刀单模块）

> 总目标：补 grok `web_fetch` 等价能力，但走 core HTTP + permission net 门 + 配置 allowlist 三道闸。触发条件：本刀是 FINAL 明确预留的“Fetch 落地”（check-modules 注释），非凭空新增。

#### K3-0 文档与门禁先行（docs/scripts，无业务代码）

- 问题：`check-modules` http 白名单未开，registry/bridge 未登记 fetch 形状，先写代码必红门禁。
- 方案：改 `docs/module-registry.md`（tools 行补 `core.http（仅 tools.fetch 收敛）`）+ `docs/nextpas-core-bridge.md §4`（登记 fetch 可用 facade）+ `scripts/check-modules.sh`（`core_denied` http 分支放行 `code888.tools.fetch` 唯一单元）。三仓对照短表写入 `docs/tools/CONTRACT.md`（借 opencode fetch 形状，拒云 relay，罪责在 permission）。
- 完成标准：`make check-modules && make docs-check` 全绿；白名单 `grep "tools.fetch"` 唯一命中。

#### K3-1 net 判定 helper（M4 workspace/permission 单刀）

- 问题：fetch 的 host 判定需复用 `NetHostFromInput/CheckNetAllowlist/Denylist`，但 fetch 特有的 URL 形态（scheme/端口/凭证剥离）无统一入口，各自解析必分叉。
- 方案：仅 `src/code888.workspace.permission.pas` 新增纯函数 `FetchHostFromUrl(const AUrl: string): TNetEndpoint`（复用 `NetEndpointFromInput`，不自研解析）+ `FetchUrlAllowed(const AUrl: string; const Ctx: TPermissionContext): Boolean`（顺序：denylist 先行 → allowlist（空表=根内语义不适用，fetch 空表即拒，除非 profile=full-access 显式）→ profile 底线）。无 IO。
- 测试：`tests/workspace/permission/test_permission.lpr` 加 6 用例（deny 优先/allow 命中/空表拒绝/凭证剥离/端口保留/scheme 非法）。`make test-permission` 绿。
- 完成标准：fetch 相关判定零散落在 tools 内；`check-duplication` 无新增漂移（复用 `NetEndpoint*` 单源）。

#### K3-2 fetch 工具实现（M7 tools 单刀）

- 问题：无出站取数工具，研究类任务不可用。
- 方案：新增唯一单元 `src/code888.tools.fetch.pas`：`ToolFetch`（输入 `{url, max_bytes?, timeout_ms?}`，输出截断复用 `tools.truncate` 单源，取消经 `TToolContext.Cancel`（B65 通道），传输经 `nextpas.core.http` facade（K3-0 白名单唯一入口），上限默认复用 `version` 帽（禁止新帽）。`src/code888.tools.pas` 仅加一行 `RegisterCap(TOOL_FETCH, …)` + `TOOL_FETCH` 常量进 `tools.base`。失败 fail-closed（非法 URL/denylist/超时一律工具错误，不抛链）。
- 测试：`tests/tools/test_tools.lpr` 加 fake 传输用例（非法 URL/超帽截断/取消/denylist 拒绝），无公网（fake 注入，与 LSP fake 同范式）。`make test-tools` 绿。
- 性能：沿用既有截断/超时通道，不新增 bench 阈值；`make bench-check` 不红。
- 完成标准：`RegisterCap` 18 个工具；无公网用例；`make test-tools && make check-modules` 绿。
- 执行补记（2026-09-23，对抗验证发现 K3-2 真缺口，已修复）：`FetchGateCheck` 自建 allowlist 门（复核面来自测试后门 `SetFetchTestAllowlist`，生产 nil 即恒拒）+ `FetchUrlAllowed` 三道闸（deny/profile）从未被 `ToolFetchUrl` 调用 + `TRuntimeEnv` 的 `fetch_timeout/max_bytes` 从未被工具读取（仅显式输入生效）。修复（单刀 tools.fetch + 上下文盖章点）：`TToolContext` 新增 `NetAllowlist/NetDenylist/NetProfile/FetchTimeoutMs/FetchMaxBytes`（tools→workspace.permission 同层合法，无环），`InjectToolContextPerTool` 从 `FPermCtx` + fetch 配置帽盖章；入口门改为“解析 + 复用 `FetchUrlAllowed` + 同序具名拒因”，`SetFetchTestAllowlist` 删除；超时/字节按“显式 > 上下文配置 > 内置缺省”解析。门测改诚实路径：`Decide→Invoke` 全链（无后门）+ deny/profile/full-access 三用例 + 配置帽生效（传输超时捕获 + 截断 marker）与显式优先。回归：test-tools 171/0、permission 109/0、phase1 165/0、runtime 全绿 + check-modules/duplication/docs-check 绿。

#### K3-3 配置与 CLI 接线（M9 config → M11 cli，顺序两小步）

- 问题：fetch 超时/字节帽无配置通道；allowlist 键已存在但 fetch 复用声明缺失。
- 方案：`tools.net_allowed_domains` 已存在（`code888.cli.support.pas:61` 白名单 + `code888.runtime.env.pas:134` 装配），**不新增 allowlist 键**，只在 CONTRACT 声明 fetch 复用该键；M9 只加 `tools.fetch_timeout_ms/max_bytes`（复用既有 exec 帽通道命名，无新帽语义）；M11 `cli` 仅做 `--allow/--deny` 透传复用 + `permission rules` 输出复用（FINAL 刀 1 已接线，不新增旗标）。文档同步 `docs/cli/README`（新增键则补 schema，坏值退出 3 沿用 M11 语义）。
- 测试：`make test-config` + `make test-phase1`（cli 分发）绿。
- 完成标准：坏配置退出码与既有 schema 一致；`make docs-check` 绿。

### K4 沙箱 profile 矩阵（core 先行，再 M4→M8→M9/M11）

> 前提：通用沙箱语义属 core（bridge §5–§6），必须走 AGENTS.md §7 worktree 流程。本刀是 K3 的隔离延续（fetch 出网后才需要网络策略），顺序不可倒置。

#### K4-0 core profile 数据与组装（core 仓 worktree 内）

- 问题：core 仅 `TSandboxSpec/BuildBwrapCommand/BwrapAvailable`，无 profile（workspace/devbox/read-only/strict/off + 自定义）与网络策略。
- 方案（core worktree 新分支，可执行序）：`git worktree add ../core-k4-sandbox -b k4-sandbox` → 扩展 `nextpas.core.process.sandbox.pas` 纯数据 `TSandboxProfile = (sbpWorkspace, sbpDevbox, sbpReadOnly, sbpStrict, sbpOff)` + `TSandboxPolicy`（read_only/read_write/deny 三列 + restrict_network；profile→bwrap 映射表：workspace=会话根读写绑定其余只读、devbox= workspace + 家目录工具链只读、read-only=全 `--ro-bind`、strict=read-only + `--unshare-net`、off=不包装；非 Linux 一律 `BwrapAvailable=False` fail-closed）→ core 自测绿 → 合回 main（fast-forward；对方 main 工作树有未提交改动时先停下等 owner 清理，走“先修订 Plan 再执行”）→ 合后 `git worktree remove --force ../core-k4-sandbox`。code888 侧本步零改动。
- 完成标准：core 自测绿 + 合回 main（commit hash 登记）+ worktree 已清理（`git worktree list` 无残留）。
- 执行记录（2026-09-23）：事实复核＋执行完毕——`main` 由工作树 `2026-09-17-d89c71bf` 以分支形式持有且**干净**（`status` 空），符合 AGENTS.md §7 合入条件，继续执行。`63981fb895..e628a4101f` 未触及 sandbox 两文件；先在 detached 试验树内合 `main`+`k4-sandbox`（零冲突）并跑 core 自测（ALL PASS）+ code888 全量编译（0 Error）验证；`git push . :main` 被拒（main 正被他树 checkout），改用等价干净路径：在 main 工作树内 `checkout <trial> -- <两文件>`（staged 内容经 diff 确认与 `767b6e0a78` 逐字节一致）后单父提交 **`f07b4050cc`**（避免把 landing 分支祖先带入 main），再在该树跑 core 自测 ALL PASS。随后按 §7 清理：删除两试验 worktree（`worktree list` 无残留）+ 删除 `k4-sandbox` 分支。code888 门禁以 `NEXTPAS_CORE` 显式指向该 main 工作树 `core/`（Makefile 支持的显式旋钮）跑全绿；缺省 sibling（主工作树 `landing/bytes-reflect-20260918` 分支）同步到含 K4 的 main 属 owner 同步范围。

#### K4-1 档位语义（M4 permission 单刀）

- 问题：`permission.profile` 三档与沙箱 profile 五档未映射，allow 不得放宽底线（D33）在沙箱侧无对应。
- 方案：仅 `workspace.permission` 加纯映射 `SandboxProfileForPermission(pp→sbp)` + `DenyWins` 声明（deny 列覆盖读写列，沿用 deny-wins）。无 IO。
- 测试：`make test-permission` 加映射表用例。完成标准：非法值 fail-closed 到最严（沿用 pp 解析语义）。

#### K4-2 执行接线（M8 runtime 单刀）

- 问题：`TRuntimeCluster` 869–870 行只认 `bwrap` 字符串；`TRuntimeEnv` 旧 `FUseBwrap` 布尔无 profile 语义。
- 方案（已执行）：`runtime.env` 加 `FSandboxProfile/FSandboxProfileSet` + `SetSandboxProfile`（`SetSandboxBwrap` 留兼容垫片：开=workspace/关=off），`InjectToolContextPerTool` 走 `PolicyForProfile→SpecFromPolicy`（`sandbox_writable` 显式覆盖可写列；profile 未显式配置沿用旧布尔语义零漂移）；`runtime.cluster` 加 `SetSandboxProfile` 透传；`runtime.config` 按 `tools.sandbox`（`bwrap` 兼容=workspace，未知→off）装配。`BwrapAvailable=False` 即拒（fail-closed，不静默降级，`tools.exec` 既有具名拒绝）。行为除新增档位外零改。
- 测试：`make test-runtime` 全绿 + `test_tools` K4 PATH 遮蔽拒绝用例（`bwrap unavailable` 具名）。`make bench-check` 不红。

#### K4-3 配置面（M9/M11）

- 方案：`tools.sandbox` 值域扩展（none/workspace/devbox/read-only/strict/off），坏值沿用 M9 冻结退出码 3；`docs-check` 枚举同步。完成标准：`make test-config && make test-phase1 && make docs-check` 绿。

### K5 God 文件无行为拆分（P2，M13 → M12 顺序）

- K5a `tui.session.pas`（M13）：**已由上游 hub 瘦身收口替代执行**（AB1-AB8 + AC1-AC5，hub 4270→3703，ROADMAP §8 2026-09-22 两行，56 套件 1717/0 + bench + smoke 全绿）。本 Plan 不再重复拆 hub；回归由既有 `make test-tui` + `smoke_tui.py` 承担（见最终验收 9）。
- K5b `server.agent.pas`（M12 单刀，已执行）：文档注册表搬运至 `code888.server.agent.documents`（`TAgentDocStore` + `IAgentDocLock` 回调供给表锁；P9 语义不变；`TOpenDocument` 别名兼容），`schema` 冻结不动（FINAL 刀 17）。完成标准：`make test-server && make check-server-e2e` 绿（含新增 K5b facet roundtrip）。
- K5 执行补记（2026-09-23，属当前目标的门禁回归范围）：全量门禁跑出 smoke
  round5 真缺陷（S45 空闲帧 TryIdleSkip 只清 DirtyRows，留 core FCurr Reset 毒丸
  毒化 FPrev 基线 → 行缓存命中 + 空行跳过 → picker 露出区稳定残影；3 次红 +
  隔离实证），按“先事实后 Plan”修复两处：`loop.services` 回拷上帧真值（恢复
  913fe9d 语义，bench-check + idle 0.067% 双门复核）+ `tui.app` 菜单态 Enter 关
  SlashMode（与直输分支一致）；smoke 8.11/8.12 判据放宽为原始字节三取一（脏树
  真 diff 致 mini-renderer 截断缩行，harness 层修正）。回归：test-tui 全绿 +
  全量 smoke SMOKE OK。

## 3. 明确非目标（有依据，不欠账）

- 会话 FTS/索引：FINAL §5 触发条件（可感知变慢）未满足（实测 0.01–0.58s），不做。
- MCP 命令源/IDE 注入后移之外的 MCP 本体：触发条件“有 MCP”未满足，不做。
- 语音/多媒体生成、云 hub/relay、75+ provider、SQLite、完整 IDE 插件、video overlay：FINAL §5 非目标，不做。
- `version.pas` 拆分、物理 `src/` 重排：与 registry 意图冲突 / 风险收益不成比，不做（见 R1/R2）。
- 跑道合并（hooks.runner × statusproc）：跨模块依赖变更收益小，改为观察项（语义一致性注释 + 各自门测），不立刀（见 R2）。

## 4. 最终验收流程（严格、完整、可执行，按序执行，一红即停）

```text
1. make check-core                 # core sibling 可用
2. make code888                    # 全量编译
3. make test                       # 全部门测（计数以 ROADMAP §8 为准，不在本文件复制数字）
4. make check-modules              # 依赖朝内 + RTL 干净 + core 门面收敛
5. make check-duplication          # 单源收敛（用量/路径/token/Retry-After/主子重试 + K3-1 net 单源）
6. make docs-check                 # 相对链 + CLI/registry/bridge 枚举漂移
7. make bench-check                # 性能阈值（steer/compact 既有阈 + 无新增 no-threshold 缺口）
8. make release-check              # version/help 双跑一致
9. python3 scripts/smoke_tui.py    # 真 TTY 冒烟（含 K5a 回归）
10. make check-server-e2e           # K5b 回归（如脚本名以 Makefile 为准）
11. make check-idle-cpu            # 空闲 CPU 防退化（M13 S45 口径）
12. `grep -n "WriteFileText" src/code888.session.core.pas` 为零命中（注释除外）  # K1
    `grep -rn "nextpas.core.http" src/code888.tools.fetch.pas` 唯一出网点，且 `grep -rn "nextpas.core.http" src/ | grep -v "provider\|tools.fetch"` 为零命中  # K3
    `awk '/ITurnHost = interface/,/^  end;/' src/code888.runtime.turn.pas | grep -c "function\|procedure"` 为 0（聚合别名体内无方法；基线 29）  # K2
13. 本 Plan 落盘同步：`docs/README.md` plans 表加本文件一行 + `make docs-check` 绿（design-conventions §6.3）。
```

- 任一步红：停下一刀，先修门禁；core 缺陷就地修（worktree 流程），不在 code888 绕过。
- 落盘要求：每刀 `feat(<module>): …` 自行提交；改 CONTRACT/registry/bridge 同 commit；ROADMAP §8 只在收口后更新数字。

## 附：三次自审记录（Plan 本身的修复证据）

- R1（遗漏/冲突/错误方向）：初稿含“拆 version.pas 常量垃圾场”与“物理 src/ 包化 P0”；复核 registry（version 为底座常量单源，test-version 12/12）与“一次一个模块”，删除两项，改为 K5 无行为拆分。同轮发现 K2 有 9 个方法（Session/StateMgr/NowTs/SetStateByEnum/CancelPending/RequestAndFoldResilient/AppendTurnFinished/FinishWithText/AskIfDoomLoop/BudgetMgr）无归属、K1 TC-ATOMIC-003 用“目录缺失”无法触发失败（EnsurePersistDir 自动建目录）、K3-3 未核对 `net_allowed_domains` 已存在（`cli.support.pas:61` + `runtime.env.pas:134`）。修复：K2 补 `IContextHost/IRequestHost/IFinishHost`（小接口 5→8），TC-ATOMIC-003 改为无残留 tmp + 只读目录/非法 home 二选一并记录，K3-3 改为不新增 allowlist 键。
- R2（过度设计/无法执行）：初稿含“合并 hooks.runner × statusproc”。复核 registry（tui 未登记依赖 hooks）与收益成本比，降为观察项不立刀。K4 初稿 profile→bwrap 映射缺失、K5a 以“≤2000 行”作门槛。修复：K4-0 补五档→bwrap 旗标映射表 + 非 Linux fail-closed + worktree 可执行序（add/status 合/remove + `worktree list` 断言）；K5a 改为职责清单门槛，行数仅参考。
- R3（无法验收）：初稿第 12 步 grep 模式与代码实际写法对不上（`WriteFileText(MetaPath…)` 命中不了 `WriteFileText.*meta.json`）、`ITurnHost` 聚合别名仍命中关键字、缺 Plan 文件自身的 `docs/README` 索引同步。修复：第 12 步改为零命中精确式（session 全文件 `WriteFileText` 零命中、出网点唯一性反查、awk 区间方法计数为 0），加第 13 步 README 同步 + `docs-check`。
