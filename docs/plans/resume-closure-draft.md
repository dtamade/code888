# M7×D19 恢复语义闭环 预研契约（draft）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 对照登记：design-conventions §7 **D19**（绑定缓存）· **D15/D23**（分桶/会话恢复命令）· session CONTRACT §3.8（resume 固化 sandbox/profile）· reference-codebases **§3.1**（会话/resume 对照）。
> 预研日期：2026-08-16。本文件先钉死现状盘点、闭环定义与分刀排期；实现按刀收口，每刀完成后更新本文件 + ROADMAP §8。

## 1. 结论摘要

| 结论 | 说明 |
|------|------|
| **数据面已备（D19）** | `TSessionMeta.BoundWorktreeId` → `meta.json bound_worktree_id`；events 重放为 truth、meta 兜底；`TSession.BoundWorktreeId` 属性 + 快照字段可用。 |
| **编排面已备（M6/M7）** | `TWorkspace` 9 态状态机 + `TAttachFunc` 回调注入（真实实现 = `code888.workspace.git.OpenRepository`）+ `IWorktreeLifecycle` 注入（真实实现 = `TWorktreeLifecycle`，含 `FindWorktree(id)` id→path 解析）。 |
| **但消费路径全缺口** | `TWorkspace` **无任何消费方实例化**；cli `-r`/`-c`/`-s` 恢复只回放消息并打印计数，不 attach 工作树；TUI resume 只 `OpenOrCreateSession`，逻辑根为空；server 只在 session 层。绑定缓存是「死数据」——无人把它变成可执行状态。 |
| **本刀目标** | 闭合「会话×托管树绑定 → attach → 校验 → 逻辑根落地」链：恢复会话后实例化 TWorkspace（真实注入），按绑定恢复工作树状态，逻辑根即工具执行的正确工作目录基础；绑定失效明确报错/降级，不静默。 |
| **与 D29/D-Deep7 分层** | 恢复语义闭环是**编排/状态层**；sandbox（OS 隔离）与 profile（裁决语义）是**执行层**——本刀只落编排，执行层不在此刀（不变量 8 固化校验统一挂刀 4）。 |

## 2. 三仓对照（2026-08-16 实证，索引归 reference-codebases §3.1）

| | codex | opencode | grok-build |
|--|-------|----------|------------|
| 会话恢复核心 | `thread-store` resume：`for_resume`/`record_resume_history` 把历史 rollout 重放进 metadata（`thread_metadata_sync.rs`）；resume 参数即 thread 标识 | session 投影 + **`session_project_idx` 项目绑定**（`session/sql.ts`）；恢复后会话归属 project_id；workspace 不可用 → `dialog-workspace-unavailable` 对话框降级 | pager 会话重放恢复（leader crash 后按 session 恢复、primary 概念）；`resume.rs` **身份校验**：`subagent_type`/`persona` 与源不符 → 明确报错拒绝 |
| 会话×workspace 绑定 | 无显式绑定（worktree 是 isolation 模式，resume 靠 cwd 承接） | project_id 绑定（项目级，非托管树级） | 按 cwd 分桶 + updates.jsonl/summary（会话归属工作区，code888 D19 已借鉴分桶） |
| 失效/降级语义 | —（无托管树绑定面） | workspace 不可用 → **UI 对话框**（显式告知，不静默） | restore 失败 → 记录并跳过，primary 回退次新 |

**可借鉴**：grok `resume.rs` 的「恢复身份校验，不符拒绝」→ code888 不变量 8 的 sandbox/profile 固化校验（挂刀 4，已在 session CONTRACT §3.8 登记）；opencode「workspace-unavailable 显式告知」→ code888 绑定失效**结构化错误 + 明确提示 + 可选降级**，不静默。
**否决/收窄**：codex 无托管树绑定面，不构成对照；opencode 项目级绑定粒度（非托管树）——code888 绑定是 **worktree 级**（D19 已冻，比 opencode 更细）。

## 3. 现状盘点

### 3.1 数据面（已冻结，不动）

- `TSessionMeta.BoundWorktreeId` + `TSession.BoundWorktreeId`（events 重放 truth、meta 兜底）；`session list` 已展示 `bound=`。
- `meta.json` 含逻辑根、标题、时间、模型、计数（§6.1 冻结布局）。

### 3.2 编排面（已冻结，解锁消费）

- `TWorkspace.Create(ALifecycle, AAttachFunc)`：9 态状态机，`Dispatch(woAttach)` → `wsBoundMain`；`woBindWorktree(TargetId)` → `wsBoundWorktree`；逻辑根唯一所有权（Agent 不 chdir）。
- `TAttachFunc = function(Path; out Root, Error): Boolean`：真实实现 `code888.workspace.git.OpenRepository`（需薄适配：异常 → Error 串）。
- `IWorktreeLifecycle.FindWorktree(id, out entry)`：id → 托管树 path/base_ref（`TWorktreeEntryArray` 来自 store）。
- CONTRACT 不变量 7：绑定 worktree 时 trust 沿主仓根继承（`.git` 指针文件解析，零 git 调用）——**恢复应先 attach 主仓再 bind 托管树**，信任语义自动继承。

### 3.3 消费路径缺口（本刀要补）

| 消费方 | 现状 | 缺口 |
|--------|------|------|
| cli `-r <id>` | `LoadSessionById` → 打印 messages/events 计数 → 退出 0 | 不 attach、无逻辑根、绑定缓存未用 |
| cli `-c`（D23） | `FindRecent` → `LoadSession` → 打印 | 同上 |
| cli `-s <id>` | 有则 Load 无则 Create | 同上 |
| TUI resume | `NewBound` → `OpenOrCreateSession` + runtime 装配 | 无 TWorkspace、逻辑根='' |
| server | session 池，纯消息面 | 无工作树语义（维持挂账，不在本刀） |

## 4. 闭环定义（目标态链路）

`resume/continue/session-id/TUI-resume` 统一走（先 cli 后 TUI）：

```
LoadSession（events 重放，已绿）
  → 取 BoundWorktreeId（events truth、meta 兜底，已绿）
  → 实例化 TWorkspace（注入真实 TWorktreeLifecycle + OpenRepository 适配的 TAttachFunc）
  → [无绑定] Attach(主仓根)             → wsBoundMain，逻辑根=主仓根
  → [有绑定] Attach(主仓根) → BindWorktree(id) → wsBoundWorktree，逻辑根=托管树
  → 校验：FindWorktree(id) 失败 →
        结构化错误（TWorktreeRecovery.Gone/已 GC）+ 明确提示 + 可选降级为无绑定恢复
  → 逻辑根落地 → 装配运行时（工具/文件面以逻辑根为工作目录基础）
```

### 关键决策点（刀开工时验证）

- **决策 A：attach 对象**。倾向 **A1 两段式（Attach 主仓 → BindWorktree(id)）**：信任沿主仓根继承（不变量 7）+ 复用既有 op 序列；托管树 path 由 `FindWorktree` 解析。备选 A2 直接 attach 托管树（少一步，但丢主仓信任继承语义）。主仓根来源：`meta.json root`（需刀 1 确认 LoadSession 是否填回）或 workspace-key 反解；若均不可得 → A2 兜底，附判别记录。
- **决策 B：绑定失效降级**。`FindWorktree` 不存在/GC 已清 → `recVerifyRef` 类结构化错误 + 「绑定已失效（worktree 已删除/回收），已降级为无绑定恢复」提示；**不静默**、不自动新建（新建是显式 op）。对照 opencode unavailable 对话框的显式告知。
- **决策 C：不变量 8 固化**（挂刀 4）：`sandbox_profile` 入 meta（D29 后字段就绪）+ resume 请求与 meta 不一致 → 拒绝（对照 grok resume 身份校验 + `SandboxStartup::Conflict`）。本刀不落，保持挂账。

## 5. 接入面（拟定，刀 1 冻结）

- `code888.cli`：ccResume/ccContinue/ccSessionId 分支装配 TWorkspace + 打印恢复状态（attach 结果/逻辑根/绑定），复用 `TAttachFunc` 适配（`OpenRepository` 包装为回调）。
- 新最小适配点（建议放 `code888.workspace.git`：`AttachFuncForOpen`——把 `OpenRepository` 异常包成 `TAttachFunc` 形状；纯薄层，不引入新模块）。
- TUI：`TRuntimeBridge.NewBound` 后接 attach（刀 3），快照补逻辑根/状态展示。

## 6. 验收（DoD）

1. cli `-r <id>` / `-c` 恢复后：TWorkspace 状态 `wsBoundMain`/`wsBoundWorktree` 正确、逻辑根落地、`session list` 绑定缓存不被破坏
2. 绑定失效（构造已 GC 的 id）：明确结构化错误 + 降级提示，无静默
3. TUI resume 后逻辑根/工作树状态可见（快照/状态栏）
4. 全量 13 门测绿（workspace/phase1 扩用例；TUI 视 UI 展示）+ check-modules + docs-check
5. reference-codebases §3.1 补恢复对照实证节；ROADMAP §8 登记

## 7. 分刀排期

| 刀 | 内容 | 门测 |
|----|------|------|
| 0 | 确认决策 A 前置：`LoadSession` 后 `meta.root` 是否填回 `Session.Root`；三仓对照细节实证入库 | 无新增（摸底记录） |
| 1 | cli `-r`/`-c`/`-s` 恢复装配：`TAttachFunc` 适配 + TWorkspace 实例化 + Attach 主仓 + 恢复状态打印 | workspace + phase1（+恢复集成用例） |
| 2 | 绑定恢复：读 `BoundWorktreeId` → `FindWorktree` → BindWorktree（或 A2）；失效结构化降级 | workspace + phase1（失效降级用例） |
| 3 | TUI resume 接线：NewBound 后 attach + 快照/状态栏逻辑根展示 + 错误提示 | test-tui（如涉 UI 展示） |
| 4 | 不变量 8 固化：`sandbox_profile` 入 meta + resume 校验/告知（依赖 D29 字段就绪） | session + phase1 |
| 5 | 工具/权限上下文逻辑根装配（exec cwd 落逻辑根——摸底结论：tools 已支持 LogicalRoot 但生产装配从未注入，恢复语义最末一环） | runtime(phase1) + TUI |
| 6 | `CanonicalRoot` 符号链接防护（SetLogicalRoot 内 realpath 填充 canonical 基准；permission 双拼写检查真实生效） | core test_fs + phase1 + workspace/permission |
| 7 | 显式身份旗标拒绝面（cli `--profile`/`--sandbox` 显式请求；与记录 drift → 退出 1 双值错误，match/无记录 → 正常；部分显式声明 + 语义归一化） | phase1（cli 端到端） |
| 挂账 | （无——恢复语义闭环七刀全收口；smoke-tui quit 时序 flake 属测试基建，记 ROADMAP §8） | — |

## 8. 进度

### 刀 0 ✅（2026-08-16，并入刀 1 摸底）

`LoadSession` 第 1138 行 `Loaded.FRoot := Meta.Root`——**meta.root 已填回 `Session.Root`**（`TSession.Root` 可读可写）。
决策 A 主仓根来源 = `Session.Root`，无需反解 workspace-key；root 空（旧 meta 无逻辑根）→ 明确报错不猜 cwd。

### 刀 1 ✅（2026-08-16，draft 登记时未开工 → 已收口，见 ROADMAP §8）

- cli interface uses 增 `code888.workspace` / `code888.workspace.git` / `nextpas.core.git`（EGitError 来自 core.git facade re-export）。
- 适配放 **cli（L1 最外层）**：`AttachFuncOpenRepository` 把 `OpenRepository` 异常包成 `TAttachFunc` 形状——依赖方向约束（workspace.git 子层不得反向 uses workspace 父层）。
- 公开纯函数 `RestoreSessionWorkspace(Sess; out Ws; out AError)`：root 空 → 'session has no logical root'；`TWorkspace.Create(nil, @AttachFuncOpenRepository)` → `Dispatch(woAttach, Path=Sess.Root)`；失败从 `wekWorktreeOpFailed` 事件取原因并 Free。
- `ReportWorkspaceRestore`：成功打印 `workspace: attached <root> (bound_main)`；失败打印 `workspace: unavailable: <reason>`——**尽力恢复 + 显式告知**（对照 opencode unavailable 对话框），不改退出码（会话已恢复是主结果，不 fail-closed 判死旧/非 git 会话）。
- ccResume/ccContinue/ccSessionId 三分支接装配。
- 门测 test-phase1 84→**85**：`TestRestoreSessionWorkspace`（真实 git 仓库 attach 成功 wsBoundMain / root 空报错 / 非 git 目录 EGitError 通道）。冒烟：`-s`/`-r` 在 git 仓库输出 `attached ... (bound_main)`，非 git 目录输出 `unavailable: Attach: Not a git repository: ...`。

### 刀 2 ✅（2026-08-16，绑定恢复）

- **摸底关键发现**：`woBindWorktree` 为纯状态切换——非创建流程（无 `FPendingWtPath`）下 `FRoot` **不更新**，恢复已有托管树必须注入路径 → **契约微扩**：`woBindWorktree` 显式 `ACmd.Path` 优先于 pending（恢复场景不 CreateWorktree、pending 为空、Path 直接落地；创建流程 Path='' 走 pending，现有语义不变；两者皆空 → 保持主仓根）。逻辑根优先级文档化（`code888.workspace.pas` woBindWorktree 分支）。
- **恢复查询面**：`TWorktreeStore.Find` 只读查询注册表（`<root>/.code888/worktrees.json`）——恢复场景不执行 worktree op，**不需要完整 lifecycle**（YAGNI；避免 IGitRepository 双类型胶合：core repo vs workspace.git 包装器）。
- `RestoreSessionWorkspace` 加第四 out 参数 `ANote`（成功路径附注）：
  - 绑定存活 → `BindWorktree(TargetId=Entry.Id, Path=Entry.Path)` → `wsBoundWorktree` + 逻辑根=托管树，note=''
  - 绑定失效（store 无记录）→ 保持 `wsBoundMain`，note=`bound worktree <id> no longer registered; restored on main root`（不静默）
  - 无绑定 → 不变
- 输出：`wsBoundWorktree` 时 `workspace: attached <root> (bound_worktree) active=<id>`；note 另起一行 `workspace: <note>`；接口注释同步。
- 门测：test-workspace 50→**51**（`bind restore path injection (M7xD19 knife-2)`：显式 Path 注入 → 逻辑根=注入路径；无 Path 无 pending → 保持主仓根）；test-phase1 保持 **85**（④⑤ 并入既有 `TestRestoreSessionWorkspace` 用例：④ 真实托管树+会话 bind 事件 → `wsBoundWorktree`+Root=WtPath+ActiveWorktree=WtId；⑤ ghost id 失效 → 降级 wsBoundMain + Note 非空）。
- 冒烟（修正前教训）：手工 events.jsonl 的 payload 若写成 **字符串字面量**（`"payload":"{\"...\"}"`）→ `ReadOwnedJsonSubtree(JsonStringify(...))` 产出带引号字面量 → `ApplyBindFromEvents` 中 `IsObject=False` → 绑定不生效——**真实落盘 payload 是内嵌对象**（`EventToJSON` 用 `RawJson`）；改回内嵌对象后 `-r` 输出 note ✓。
- 刀 3（TUI 接线）/ 刀 4（不变量 8 固化）待授权。

### 刀 3 ✅（2026-08-16，TUI 恢复接线）

- **装配服务抽离**：`RestoreSessionWorkspace` 从 cli 迁至新单元 **`code888.workspace.restore`**（workspace 域 L3，layer 2——依赖 session(L1)/workspace/git/store 全 ≤2，check-modules 自动识别，55 单元）；cli 只留输出层 `ReportWorkspaceRestore`；cli/TUI 共用同一装配服务（原「适配放 cli」的临时决定随 TUI 需求撤销，依赖方向正确）。
- **bridge 接线**：`TRuntimeBridge` 增 `FWs: TWorkspace` + note/error 字段；`NewBound` 于 UI 线程同步调 `RestoreSessionWorkspace`（NewBound 由 ResumeSession/NewSession/构造函数在 UI 线程调用——无竞争，与 FSession 同生命周期）；成功 → FWs 承载 `wsBoundMain`/`wsBoundWorktree`；失败 → nil + error，**会话仍可用**（尽力恢复 + 显式告知，不 fail-closed）。公开 `WorkspaceInfo: TTuiWorkspaceInfo`（State/Active/Note）。
- **状态条展示**：`TTuiStatusInfo` 加 Workspace/WorkspaceActive/WorkspaceNote；loop 在 PollSnapshot 分支并入；`TuiStatusLine` 渲染 `ws=bound_worktree active=<id>` / `ws=bound_main` / `ws=unavailable` + `| <note>`（note 尾部拼接，渲染层宽度截断兜底；**避用多字节 ⚠——Copy 截断会切半字符**）。
- 门测：test-tui 17→**19**（test_app +1 `status line workspace segment`：bound_worktree+active / unavailable+note / 空段干净；test_loop +1 `workspace restored bound_main`：真实 git 仓库 → bound_main，非 git → unavailable+error note）；phase1 不变 85（uses 改指 workspace.restore）。check-modules **54→55**。
- 冒烟：门测覆盖 bridge 成功/失败两路径 + cli 端到端（刀 2）；TUI 状态条渲染经 test_app/blockrender。
- **冒烟挂起排查（probe4 结论）**：早期 smoke-tui round2（resume 后 /quit 不退出）在加 try/except 兜底后消失。临时诊断日志（`/tmp/c888-restore-dbg.log`，TEMP-DIAG，提交前已移除）+ PTY 探针（round1 干净会话 / round2 resume+选号+quit）双 round 均干净退出、resume 恢复历史且可继续对话、日志为空 → **恢复路径无异常，早期挂起为 quit 时序 flake**，非 fail-closed 缺陷。

### 刀 4 ✅（2026-08-16，不变量 8 固化——执行上下文记录 + 恢复对比告知）

- **摸底结论**：
  - grok `resume.rs`（`xai-grok-subagent-resolution/src/resume.rs`，实证入库 reference-codebases §3.1）：校验 subagent_type/persona，**model 不校验**（soft-ignore + pin source）；persona **只在显式请求时**校验（None=继承源恒合法）；拒绝错误含 requested/source 两值；type 先于 persona。
  - code888 现状：`-r/-c/-s` 为**纯报告分支**（不装配 runtime，无「请求值」）；analyze 硬编码 `cli-analyze` 会话、不接会话旗标；**唯一装配面 = TUI NewBound**（config 驱动）。→ **「显式请求」入口当前不存在**，拒绝分支无触发面。
- **设计（契约修订，不变量 8 深化）**：
  - **记录**：meta 固化 `sandbox_profile` / `sandbox_mode` 两键（CONTRACT §6.2 候选字段落定；writable 数组 YAGNI 不固化）；`TSession.RecordExecContext(Profile, Mode)` 装配时刷新 + SaveMeta；Load 读回（旧 meta 无键 → 空 = 无记录，不校验 + 不打扰）。
  - **对比**：runtime 纯函数 `CompareResumeExecContext(RecProfile, RecMode, ReqProfile, ReqMode; out ARecText, AReqText, ANote): Boolean`——返回一致性；RecText/ReqText 双值供未来显式拒绝面拼错误（grok requested/source 风格）；ANote 漂移告知文案（含两值，不静默）。
  - **告知（本刀落地）**：cli 报告行 `sandbox_profile=… sandbox_mode=…`（记录非空时）；TUI NewBound 对比当前 config vs 记录 → 不一致 → note 并入恢复 note（状态条可见），随后刷新记录。
  - **拒绝（基础设施就位，触发面挂账）**：显式请求面 = 未来 analyze 会话旗标组合 / `--profile` `--sandbox` 覆写旗标（D23 会话旗标冻结面之外的新旗标层）；届时用 CompareResumeExecContext 的 ARecText/AReqText 构造拒绝错误。CONTRACT 注明。
- 门测：test-session 37→**39**（meta round-trip 含新旧兼容 + RecordExecContext 持久/非持久）；phase1 85→**86**（CompareResumeExecContext match/drift/无记录/note 双值）；test-tui 19→**20**（test_loop exec context drift note：确定性记录会话 + resume 对比；20 连跑稳定）。check-modules 55 不变（无新单元）。冒烟：全量 13 门测 791 passed + smoke-tui 28 轮。
- **flaky 排查记录**：drift 用例早期偶发失败——根因 `TRuntimeBridge.Create → NewBound('')` 随机会话 id（s-时间-tick），Br2 构造与 Br1 的 id 碰撞时直接复用会话：首次装配已刷新记录为当前 config，随后 ResumeSession 二次装配对比 match → note 清空。**测试构造问题非产品缺陷**（产品 resume 是显式单次动作）；改确定性记录会话构造后稳定。
- 挂账：显式身份旗标（拒绝触发面，需 analyze 会话旗标组合接通）；工具逻辑根装配已收口为刀 5。

### 刀 5 ✅（2026-08-16，工具/权限上下文逻辑根装配——恢复语义闭环最末一环）

- **摸底结论**：tools exec/文件工具早已支持 `TToolContext.LogicalRoot`（exec `RunIn(…, LogicalRoot)` cwd；`IsPathSafe`/`PathJoinN([LogicalRoot, rel])` 根内解析），但 **`SetToolContext` 生产代码零调用**（仅 tests 19 处直接注入）、runtime 构造 `FToolCtx.LogicalRoot := ''`、`EnablePhase3Tools` 只设 `FPermCtx` → **工具一直在进程 cwd 隐含根下跑，恢复闭环建好的逻辑根（尤其托管树绑定=逻辑根）从未喂给工具**——恢复语义名存实亡。另 `FPermCtx.CanonicalRoot`（符号链接防御）需 realpath IO，留挂账。
- **实现**：runtime 增公开 `SetLogicalRoot(const ARoot: string)`（统一设 `FPermCtx.LogicalRoot` + `FToolCtx.LogicalRoot` 两处；装配点在 EnablePhase3Tools 后调用覆盖默认空根）+ 只读 `ToolLogicalRoot` property（可观测/测试/诊断）。装配点：cli analyze → `SetLogicalRoot(GetCwd)`（analyze 逻辑根=进程 cwd，行为与现状等同、安全不变）；TUI NewBound → 恢复成功 `FWs.Root`（wsBoundWorktree=托管树 / wsBoundMain=主仓根）、失败回退 `FSession.Root`、再回退 `FRoot`——**托管树绑定场景工具 cwd 首次真正落托管树**。
- 门测：phase1 86→**87**（`TestLogicalRootAssembly`：SetLogicalRoot 注入面 `ToolLogicalRoot` 断言 + exec cwd 端到端——`pwd` 输出=逻辑根、相对路径 marker 根内解析；排查过程印证 exec 白名单空表 fail-closed 全拒 + ExecCap NeedsConfirm 需回调——测试按真实装配语义补白名单/回调，非产品缺陷）；existing ToolExec 测试语义不变；全量 13 门测 792 passed + check-modules 55 + docs-check + smoke-tui 28 轮 + cli analyze 端到端。
- 挂账：`CanonicalRoot`（符号链接防护，需 workspace realpath IO）；显式身份旗标（拒绝触发面）。

### 刀 6 ✅（2026-08-16，CanonicalRoot 符号链接防护——双拼写检查真实生效）

- **机制复盘**：permission `CheckPath(LogicalRoot, CanonicalRoot, Path)` 双拼写检查早已实现（lexical+canonical 任一出根 → deny；注释明确「CanonicalRoot 由上层 workspace（有 IO）填充，permission 不自己调 realpath」）——但**填充者不存在**：`FPermCtx.CanonicalRoot` 恒 ''，canonical 拼写永远短路 → 符号链接防护名存实亡。
- **core 反哺**（开 worktree 合规流程，两次）：
  - `FsRealPath`（core.fs.util，POSIX realpath 整链解析）+ facade `PathRealPath`（安全路径基准统一入口）+ test_fs 覆盖（末端/中间段 symlink、相对/绝对目标、不存在→ENotFoundError）。
  - **反哺中发现并修复核心实现 bug**：首版自底向上逐段上移时**丢弃普通段 basename**，整链解析恒返回根 `'/'`；core 测试断言用「两个 FsRealPath 调用互比」自我参照**掩盖了 bug**（都返回 '/' 所以相等）。修复：普通段 basename 压栈保留、symlink 展开时拼栈重解析；测试改**字面期望断言**（基准 canonical 前缀 + 字面相对后缀），杜绝自我参照。code888 侧 CanonicalRoot 曾被实测 = `'/'`（`DBG k6 canonical=[/]`）→ 修复后 = 真实目标。
- **实现**：`SetLogicalRoot` 内 `FPermCtx.CanonicalRoot := PathRealPath(ARoot)`（try/except `ECore` → 空值退化纯 lexical，与历史行为一致；逻辑根无 symlink 时 canonical≡lexical 零行为变化——现有测试全绿印证）；runtime 增只读 `PermissionCanonicalRoot` property（诊断）。
- 门测：phase1 87→**88**（`TestCanonicalRootAssembly`：symlink 逻辑根端到端——相对路径双拼写放行、**逻辑绝对路径（link 下路径）canonical 拼写出根 deny**、`PermissionCanonicalRoot`=realpath 目标）；core test_fs 159 passed（RealPath 字面断言）；全量 13 门测全绿 + check-modules + docs-check。
- 挂账：显式身份旗标（拒绝触发面，需 analyze 会话旗标组合接通）。

### 刀 7 ✅（2026-08-16，显式身份旗标拒绝面——CompareResumeExecContext 双值通道真实触发）

- **机制复盘**：刀 4 的 `CompareResumeExecContext`（ARecText/AReqText 双值）只被 TUI/报告面消费（drift 告知），**拒绝分支无触发面**——analyze 硬编码 'cli-analyze' 会话 + 无显式请求旗标，用户无法「带身份请求」，挂账原文：「显式请求面 = 未来 analyze 会话旗标组合 / `--profile` `--sandbox` 覆写旗标（D23 会话旗标冻结面之外的新旗标层）」。
- **实现**（cli `--profile`/`--sandbox`，仅 analyze 可用；严格枚举校验——不复用 `ParsePermissionProfile` 的 fail-closed 降级，旗标输错必须显式报错）：
  - **生效档位单点**：Effective 值（旗标优先于 config）驱动权限注入（`BuildAnalyzePermissionContext`）/ 沙箱注入（runtime 新增 `SetSandboxMode`——显式声明=真实装配）/ 记录 / 对比。
  - **拒绝面**：有记录会话 + 显式请求 → `CompareResumeExecContext`（记录 vs 请求）；drift → `error: exec context mismatch: requested <req> but session <id> recorded <rec>`（双值）+ hint，**退出 1 且不改写记录**；match/无记录 → 正常（无记录首显式 = 首创身份）。
  - **部分显式声明**：仅校验/装配显式请求维度，omit 维度跟随会话记录（对齐 grok persona 仅显式请求校验）；记录部分更新。
  - **语义归一化**：记录 `''` ≡ `none`（沙箱）、`''` ≡ `unspecified`（档位）——「补显式 `--sandbox none`」不再被词面差异误拒（冒烟实证：修前 drift 拒绝、修后 match）。
  - **fail-closed**：`--sandbox bwrap` 无 bubblewrap 环境 → 退出 3（同 config 前置校验）；旗标用于非 analyze 命令 → 退出 1（不静默忽略）；PrintHelp + completion 脚本同步。
- 门测：phase1 88→**89**（`TestCliExecIdentityFlags`：非法枚举/重复/缺值 → 1；旗标仅 analyze → 1；首跑首创身份记录；match → 0；部分声明 `--sandbox none` 语义等价 → 0 + 记录部分更新；drift → 1 且不改写记录；独立 home 首个显式身份）；冒烟矩阵（首跑/match/部分声明/drift×2/记录/无记录+bwrap 环境探测）；全量 13 门测全绿 + check-modules + docs-check。
- 恢复语义闭环 **七刀全收口**（数据面/编排面/消费面/身份面/工具面/canonical 防护/显式拒绝面）。
- 挂账：无（smoke-tui quit 时序 flake 属测试基建，记 ROADMAP §8）。
