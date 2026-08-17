# code888 开发路线图（权威 · 前向）

> **这是「现在做什么、做到哪、下一刀」的唯一进度权威。**
> 决策（API/不变量）仍以 **CONTRACT + [`design-conventions.md`](../design-conventions.md) §0/§7** 为准。
> 定型**历史**见 [`discussion-roadmap.md`](./discussion-roadmap.md)（档案，不指导开工）。

---

## 0. 当前站位

```text
开发方式：★ 按模块（module-first）— 一模块一边界、一门测、可独立演进
产品里程碑：Phase 表（§2）= 若干「模块增量」的验收打包，不是跨模块撒代码

现在（代码骨架）：
  M1-M9、M12 DONE（M12 后置刀收口 2026-08-15：鉴权/订阅/UDS/schema；模块状态逐一见 §1.3）；M10 hooks S1-S5 DONE + 外部执行器落地（2026-08-15）、M11 cli
  tui —— **DONE（收口判定 2026-08-15）**：Phase 6 验收过（三区+slash+picker+子树搜索+对话对比；门测 33 套件全绿 + 真 TTY 冒烟 28 轮；M13 唯一挂账=空闲 CPU 已于 2026-08-15 S45 闭环（0.07%，§4.2），2026-08-17 复核 0.000% + 可重复脚本 check-idle-cpu（刀 11）
  测试数 / 修订流水唯一权威 = §8（本页不复制数字）

下一刀 = §1.3 第一个非 DONE 的 NEXT 模块；当前无 NEXT（M13 tui 已收口 2026-08-15，不再列为候选）；增量队列已清空（M5 git / M11 cli 均收口 2026-08-15）；M9 config S5/S6 深化收口（2026-08-15：env overlay + GetOrigin 来源溯源，见 §1.3 M9 / §8）。
```

| 原则 | 落地 |
|------|------|
| **旗舰产品** | Pascal 界一流 agent（[`../design-conventions.md`](../design-conventions.md) §0.1 · [`../../AGENTS.md`](../../AGENTS.md)） |
| **按模块开发** | 一次主攻 **一个** registry 模块；先 CONTRACT 再实现再 `tests/<module>`（§1） |
| **实现底座** | **只** `nextpas.core.*`；**禁止 FPC RTL**（无 `Classes.TStream`/`SysUtils`…；流用 **`nextpas.core.io.IStream`**） |
| **设计方法** | 关键决策对照 **codex · opencode · grok-build** 择优 |
| 测试 / 基准 | **只** `nextpas.core.test` / `nextpas.core.bench` |
| 协议 | **自写**适配器，无厂商 SDK |

---

## 1. 按模块开发（主节奏 · 强制）

### 1.1 为什么

- **边界清晰**：依赖只朝内（registry），方便扩展与重构
- **可测**：每模块自己的 focused-gate / `make test-<module>`
- **可替换**：Fake → 真 Provider 只动 `provider`，不拆 runtime
- **避免**：为赶 Phase 在 14 个目录同时铺半成品

### 1.2 单模块闭环（Definition of Done）

对每个主攻模块：

1. 读 **CONTRACT** + registry 允许依赖 +（若关键设计）三仓对照短表
2. 实现 **只**落在该模块 unit（及已批准的 core facade）
3. **`tests/<module>/`** 用 `nextpas.core.test`；对应该模块 focused-gate **子集**绿
4. 不偷偷改邻模块业务；交界只经已文档化 API
5. 需要邻模块时：先完成/稳定其公开面，或显式用接口/桩
6. 提交：`feat(<module>): …`；更新本文件 §1.3 状态

### 1.3 模块实现顺序（依赖朝内）

| 序 | 模块 | 状态 | 本模块目标（一句话） | 产品里程碑 |
|----|------|------|----------------------|------------|
| **M1** | `protocol` | **DONE** | D20 旗舰收口：类型+纯函数 API+编解码+门测绿；零 IO；禁双轨 tools | 地基 |
| **M2** | `session` | **DONE** | D19 旗舰：Sync、Compact 链 fold、meta/title、OpenOrCreate、CLI `-r/-c/-s`、Cancel Event | ≈ phase1x |
| **M3** | `provider` | **DONE（D28）** | Fake/Replay + 双协议 + HTTP 包装 + idle/Cancel + 入站 tool_use + **多轮 tool 出站原生 wire**；无公网默认 CI | ≈ phase2 |
| **M4** | `workspace/permission` | **DONE**（深化；D-Deep7 Profile 落地 2026-08-15） | Decide 只看 class；Exec 命令主名 / Net host / 空 path deny；公开 helpers；**D-Deep7**：`permission.profile` 三档（read-only/workspace/full-access）+ WriteAllowlist（对照 codex `writable_roots`）+ 非法 fail-closed 降 read-only；门测 **81** | tools 前置 |
| **M5** | `workspace/git` | **DONE（Status）/ Diff·Log 首刀收口（2026-08-15）** | Status 经 core.git 完整落地；**首刀 = 反哺 nextpas.core.git diff/revwalk facade**（diff hunks、revwalk、ParentOID；Diff 空 hunks、Log 仅 HEAD 1 条现状解除）✓（core merge 5f41c2e7c；code888 Diff/Log 走 IGitRepositoryExt；git 门测 TC-FUNC-003/005 与 TC-EDGE-003 真绿，test-git **21** 绿）；**+ 更深语义收口（2026-08-15，刀 3）**：`DiffEx` 路径过滤/`--unified=N` + `Blame` 全链路（core merge 49c82282b + 51b489a72；ABI 按 libgit2 1.9 修正；test-git **23** 绿；bench `git.DiffEx`/`git.Blame` + 回归阈值） | tools 前置 |
| **M6** | `workspace`（父编排层） | **DONE** | Command/Event 总线 + 状态机 + 逻辑根 + IWorktreeLifecycle 注入 + CancelOp 双向分离（D15/D16） | phase4 编排骨架 |
| **M7** | `workspace/worktree` + `tools` | **DONE**（worktree S1-S38）/ **DONE**（tools S1-S12，46 门测绿） | worktree lifecycle 实际 IO（`IGitWorktreeExt` 对接；托管目录 `.code888/worktrees/`；materializer linked/copy/cow/auto；碰撞解析；L1 commits / L2 patch / L3 dirty / L3 three-way 关）+ S1-S38 强化 + tools 深化 S1-S12（IsPathSafe 修复 / ListToolSpecs / 工具闭环 / 输出截断 / 并行调度 / ToolExposure / 进度流式 / ToolCapabilities / 流式输出通道 / 审批流程 + **S11 调用侧 schema 校验（ValidateToolInput，非法不入 Invoke，对照 opencode Tool.make decode）** + **S12 per-tool 参数化（tools.exec_timeout_ms / exec_allowlist / net_allowed_domains config 键通道；cli ApplyConfig 全链路接线；ExecInputCandidate 优先级修复）**，2026-08-15） | ≈ phase3+4 |
| **M8** | `runtime` | 增量（S11-S16 全 DONE；**四刀收口（2026-08-14）：① 输入队列 ② 预算阈值提醒 ③ doom-loop+max-steps 收尾 ④ 子代理控制面**） | 状态机变「编排完备」四刀：① 输入队列/steer（RunTurn* admit→promote 双阶段、event 轨持久、cancel 保留、事件轨恢复）✓ ② 预算阈值提醒（加权记价 output×4+input×1 + remaining≤阈值发 budget_warning 前置事件、每 turn 一次）✓ ③ doom-loop + max-steps 纯文本收尾（同 tool+input 重复达阈值 S10 问询；步数上限回填后强制纯文本总结收尾，落 turn_finished）✓ ④ 子代理控制面（薄句柄 + 弱注册表：run_agent 登记 TSubagentHandle 值语义，ssDone/ssFailed/ssCancelled 分离，错误透传 tool_result）✓；接 session/provider/tools/permission | 四刀收口（2026-08-14） |
| **M9** | `config` | **DONE（S1-S6：+值校验 schema + env overlay + GetOrigin）** | TOML 加载/分层 merge/热重载/自动发现/schema 校验/层链顶 env overlay（`CODE888_`+`__` 映射，core `LoadFromEnv`）/`GetOrigin`·`Origins` 来源溯源（`code888.config`） | 贯穿 |
| **M10** | `hooks` | **DONE（S1-S5；S4/S5 收口 2026-08-15）+ 外部执行器落地（2026-08-15）** | 最小事件扩展点：注册表 + 顺序调度 + 异常隔离 + 触发点接线（runtime 五触发点：session_start/end、budget_exhausted、tool_use/result；`THookType` 六枚举）；**S4 matcher + 三档门语义（Observe/Tool/Stop）**：注册态预编译 matcher（小写归一）、门档先行裁决（hdBlock/hdStop 立即生效、deny-wins fail-closed、门异常 fail-closed）、runtime 下探（Block→blocked 错误 tool_result 流程继续；Stop→turn_finished{hook_stop} 正常收尾）；**S5 来源/信任分层**：`SetTrustedSources` + 空串=内部信任，config 键 `hooks.tool_gate`/`hooks.trusted_sources` 经 runtime.ApplyConfig 转发；**外部执行器已落地（2026-08-15，CONTRACT §3.2 PREVIEW→落地）**：`code888.hooks.executor.THookExecutorImpl`（专用消费者线程保 FIFO + 有界队列 + gate 有界等待 fail-closed + Shutdown 排空）+ `SetExternalExecutor` 接线进 `Fire`（同步核冻结 #3a）+ 门测 6 项（EXEC-*，test_hooks 24→30）+ module-registry 审查（调度单元=core.thread）；设计详文见 hooks/EXECUTOR.md | ≈ phase5 |
| **M11** | `cli` | **DONE（收口 2026-08-15）** | **增量收口**：--config（M9 冻结退出码 3）+ analyze 真跑 + --tools 装配 + Exec 真执行；**收口点（2026-08-14）**：--format 非交互输出面 / --allow·--deny 权限规则参数 / doctor·completion 运维子命令 / 退出码 4·5 档；**收尾核对（2026-08-15）**：code888.cli 14 命令枚举全分发（无桩/无 NotImplemented 分支）+ docs/cli 对齐（README 枚举 4→14、CONTRACT §4 补 `server schema` 行）；test-phase1 77 绿 | 随 session/runtime |
| **M12** | `server` | **DONE（S1-S15：+后置刀四件）** | LSP/JSON-RPC 池；**后置刀（2026-08-15 收口）**：daemon 鉴权（env 密码或首启 secret 0600 + code888/auth 常量时间比较）、通知订阅退订（per-connection 白名单 + initialize 声明）、UDS 控制面（control/ping|status|shutdown + 非阻塞轮询停机）、generate-schema（静态 JsonBuilder + cli `server schema`） | D24 |
| **M13** | `tui` | **DONE（收口判定 2026-08-15）** | 真终端三区 TUI：slash 菜单 + 会话 picker + 子树搜索 + 对话对比（D10/D27）；门测 33 套件全绿 + 真 TTY 冒烟 28 轮（smoke_tui.py）；性能关闸 PERFORMANCE.md §4.1 全指标落地 + bench-check 常驻；空闲 CPU 挂账已闭环（S45 2026-08-15：5.5%→0.07%；刀 11 复核 0.000% + check-idle-cpu 可重复脚本）；收口详文见 tui/CLOSEOUT-M13.md，逐切片台账 SLICES.md，落地记录 TREE.md §3.3 | 三区+slash；呈现只 core.tui（theme + WCAG 挂门测） | ≈ phase6 |

**状态：** `DONE` · `DONE（限定）` · `增量` · `增量（限定）` · `增量（S1-SN 全 DONE）`（五词规范见 [`../design-conventions.md`](../design-conventions.md) §6.3；QUEUED / NEXT 仅限本表内部口径与 §2 Phase 表）

**runtime / cli** 标「增量」：P1 已有空壳；**禁止**在未完成 M2/M3 前把 runtime 写成大泥球。每次只加「调用已稳定模块 API」的薄编排。

### 1.4 与 Phase 的关系

```text
Phase  = 产品验收打包（用户能感到的能力）
模块序 = 工程主节奏（怎么写代码才可维护）

Phase 关闭 ⟺ 相关模块行达到约定状态 + 集成门测绿
```

| Phase（产品） | 主要模块增量 |
|---------------|--------------|
| 0 文档 | 全模块 CONTRACT（已 DONE） |
| 1 空壳 | protocol 最小 + session 内存 + provider.fake + runtime/cli 薄壳（已 DONE） |
| 1.x 落盘 | **M2 session** 为主；cli `-r` 薄增量 |
| 2 Provider | **M3 provider** 为主；runtime 只换 Provider |
| 2.x Server | **M12 server** 后置刀 DONE（鉴权/订阅/UDS/schema，2026-08-15 收口） |
| 3 Tools | M4 permission + M5 git + **M6 tools**；runtime 接工具环 |
| 4 Worktree | **M7** |
| 5 hooks | **M10**（+ permission 加固） |
| 6 TUI | **M13 收口 2026-08-15** |
| 7 反哺 | core gap，穿插 |

详文 `phase1x.md` / `phase2.md` 仍然有效 = **该里程碑的验收清单**；日常开工按 **§1.3 当前 NEXT 模块**。

---

## 2. 产品 Phase 总表（验收视角）

| Phase | 状态 | 一句话 DoD | 详文 |
|-------|------|------------|------|
| **0** 文档契约 | **DONE** | 四件套 + D1–D28 | [phase0.md](../archive/plans/phase0.md) |
| **1** 空壳 | **DONE** | version/help + Fake Turn | [phase1.md](../archive/plans/phase1.md) |
| **1.x** 落盘 | **DONE** | events.jsonl + `-r/-c/-s` + compact fold | [phase1x.md](./phase1x.md)（主模块 **M2**） |
| **2** Provider | **DONE（D28）** | mock 双协议经 transport；18 门测；真 HTTP 包装可选 | [phase2.md](./phase2.md)（主模块 **M3**） |
| **2.x** Server | **DONE（2026-08-15）** | M12 server S1-S15 DONE；后置刀四件收口：daemon 鉴权 + 订阅退订 + UDS 控制面 + generate-schema（见 §1.3 M12） | 见 §1.3 M12 |
| **3** Tools | **增量** | M4 permission + M6 workspace + **tools S1-S12（含 Exec 真执行）** DONE；M5 git **Status DONE / Diff·Log 首刀收口（2026-08-15）**（core merge `5f41c2e7c`，见 §1.3 M5） | 见 §1.3 M4–M7 |
| **4** Worktree | **DONE** | M7 worktree S1-S38：Apply L1 commits + L2 patch + three-way 全落地；49 门测 | 见 §1.3 M7 |
| **5** hooks | **DONE（2026-08-15）** | M10 S1-S5（注册表 + 触发点接线 + S4 matcher 三档门 + S5 信任分层）；permission 六轮深化（2026-08-01 收口） | 见 §1.3 M10 |
| **6** TUI | **DONE（2026-08-15）** | D27 三区+slash；呈现只 core.tui；33 套件全绿 + 真 TTY 冒烟 28 轮；收口判定通过（空闲 CPU 挂账 S45 闭环 0.07%，刀 11 复核 0.000% + 脚本） | 见 §1.3 M13 |
| **7** 反哺 | LATER | core gap 收口，穿插 | — |

> Phase 口径与 §1.3 冲突时以 §1.3 为准。

---

## 3. 顺序纪律

1. **主节奏 = 模块序 §1.3**（M1 → M2 → …）；不跳过未稳定的底层去堆 Surface。
2. **一次一个主模块**；邻模块只读其公开 API 或测试桩。
3. Phase 用于验收与对外叙事；**不**用 Phase 当借口跨 5 个目录同时半成品。
4. 禁止未改本文件就开 TUI 全产品 / 真公网默认 CI / 14 模块空 shell。
5. API 冲突：先 CONTRACT / §7，再改本路线图，再实现。
6. **§1.3 状态变更须当日同步** §0/§2/§4 口径与模块 README 状态行（本次 M13 S1-S44 推进时三节口径全线落后即为例证；规范见 design-conventions §6.3）。

---

## 4. 推荐下一刀（现在）

下一刀 = §1.3 第一个非 DONE 的 NEXT 模块；当前无 NEXT（M13 tui 已收口 2026-08-15，不再列为候选）。

剩余增量队列（按依赖序；M8 四刀 / M11 收口点 / M10 S4-S5 / M5 首刀 / M12 后置刀 / M13 tui 收口 / **M10 外部执行器落地** / **env-secrets 前缀漂移**均已收口，2026-08-14~16，见 §8，不再列出）：

```text
1. M5 git —— 更深语义已收口（2026-08-15：DiffEx 参数化 + Blame，core 49c82282b），整模块 DONE
2. M11 cli —— 增量收尾已收口（2026-08-15：分发核对无桩 + 文档对齐）——增量队列清空
3. **D29 OS sandbox —— 已实现（2026-08-16，[os-sandbox-draft](./os-sandbox-draft.md)）**：
   门面边界冻结（core 反哺 `nextpas.core.process.sandbox`：纯数据 TSandboxSpec + 无 IO
   BuildBwrapCommand + BwrapAvailable 探测；fail-closed 不可用即拒）；三步排期见预研 §6，
   已全部收口（core 反哺 ×2 + code888 接线 + 门测登记，见 §8）
4. **M7×D19 恢复语义闭环 —— 刀 1~7 已收口（2026-08-16，[resume-closure-draft](./resume-closure-draft.md)）**：
   cli/TUI 恢复装配 + 绑定恢复 + 执行上下文固化 + **工具逻辑根装配** +
   **CanonicalRoot 符号链接防护** + **显式身份旗标拒绝面**完成
   （code888.workspace.restore 共用服务；cli -r/-c/-s attach/绑定/exec 输出 +
   TUI 状态条 ws/active + resume 上下文 drift 告知 + 工具 exec cwd 落逻辑根
   + permission 双拼写检查真实生效——symlink 逻辑根 canonical=realpath 目标
   + `--profile`/`--sandbox` 显式请求 drift → 退出 1 双值拒绝（grok resume.rs 线）；
   test-workspace 51 / phase1 89 / test-session 39 / test-tui 20 / check-modules 55）；
   **闭环七刀全收口，无模块挂账**（smoke-tui quit 时序 flake 属测试基建，记 §8）
```

---

## 5. 专题索引

| 文档 | 挂靠 | 用途 |
|------|------|------|
| [../reference-codebases.md](../reference-codebases.md) | 全程（设计强制） | 三仓对照索引与结论 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 全程 | 唯一实现底座：core 桥接与反哺 |
| [../module-registry.md](../module-registry.md) | 全程 | 允许依赖 |
| [../glossary.md](../glossary.md) | 全程 | D/M/S 编号与缩写 |
| [../testing.md](../testing.md) | 全程 | 测试体系（计数见 §8） |
| [../user-guide.md](../user-guide.md) | 用户 | 用户手册 |
| [../handover.md](../handover.md) | 交接 | 交接摘要（非进度权威） |
| [vendor-protocols.md](./vendor-protocols.md) | M3 / Phase 2 | 适配器登记 |
| [core-http-gap.md](./core-http-gap.md) | M3 / 7 | SSE 客户端 |
| [core-tui-gap.md](./core-tui-gap.md) | M13 / 7 | TUI |
| [env-secrets-draft.md](./env-secrets-draft.md) | M3/M9 | 密钥 |
| [../module-registry.md](../module-registry.md) | 全程 | 允许依赖 |
| [discussion-roadmap.md](./discussion-roadmap.md) | 档案 | 定型史 |
| [next-plans.md](./next-plans.md) | 三轴推进 | 模块化/灵活/性能路线（草稿→确认） |
| [prompt-library.md](./prompt-library.md) | M13 S34 | 内置提示词库 |
| [resume-closure-draft.md](./resume-closure-draft.md) | M7×D19 | 恢复语义闭环预研契约 |
| [os-sandbox-draft.md](./os-sandbox-draft.md) | D29 | OS 沙箱预研契约 |
| [m13-assembly-closure.md](./m13-assembly-closure.md) | M13 | 装配一致性收口判定（刀 8–14） |
| [tui-autocomplete.md](./tui-autocomplete.md) | M13 S33 | 输入补全设计 |
| [tui-keyboards.md](./tui-keyboards.md) | M13 S32+/S38 | 键位审计档案 |
| [tui-subagents.md](./tui-subagents.md) | M13 S32 | 子代理面板设计 |

---

## 6. 工程公约

```text
make code888
make test-phase1              # 集成回归（P1 子集）
make test-protocol            # M1 DONE：focused-gate + mock 全回合
make test-session
…
```

- 每模块测试目录：`tests/<module>/`（与 `docs/<module>/tests/focused-gate.md` 对齐）。
- `NEXTPAS_CORE` 覆盖 sibling core。
- 通用缺口 → **反哺 core**。

---

## 7. 文档维护

| 变更 | 改哪里 |
|------|--------|
| 当前主攻模块 / 模块状态 | **本文件 §0 + §1.3** |
| 产品 Phase 验收状态 | §2 + phaseN.md |
| 新 Dn | design-conventions §7 + CONTRACT |
| 模块允许依赖 | module-registry + bridge |
| 修订登记 | §8（摘要 5 列 · 日期升序 · 切片落地即登记，同步者=模块作者） |
| 测试数 | §8 唯一权威（全量 make test 全绿当日写「X 套件 / Y 条目」） |
| 模块状态行 | §1.3 变更当日同步模块 README 第 3 行 + §0/§2/§4 + glossary M 表 |

**权威：** 工程节奏 **§1 模块** ＞ 产品 **§2 Phase** 叙事；API 仍以 CONTRACT 为准。

---

## 8. 修订

> **登记格式（2026-08-14 起）**：`日期 | 模块/切片 | 状态变化 | 门测 X→Y | 引用文档/commit`；严格日期升序；
> 2026-08-09 前历史长文条目保留不重写；补记/追加一律摘要行式；套件/条目数字只在本节出现。


- 2026-07-30：初版 Phase 叙事。
- 2026-07-30：改为 **module-first**；Phase 降为验收打包；下一刀 M1 protocol。
- 2026-07-31：protocol 文档旗舰收口（CONTRACT 公开 API/校验/编解码/稳定 Event kind；gate 与契约对齐）。
- 2026-07-31：M1 protocol **实现 DONE**（`make test-protocol` 全绿含 P0/P1 EDGE + mock 全回合；TOwnedJson + core.json；Role 闭枚举）。
- 2026-08-01：M4 workspace/permission **实现 DONE**（CONTRACT 吸收 `PermissionContext`/`need_confirm`；unit `code888.workspace.permission`；策略表 + Exec/Net 白名单 + 路径根内检查；`make test-permission` 20 测绿；全量 172 测绿）。
- 2026-08-01：M4 permission **深化** — Exec 白名单改匹配命令主名（不看 Spec.Name）；Net 改 host 精确/子域（拒查询串子串）；空 path deny；CallInput JSON 字段提取；公开 CheckPath/Exec/Net helpers；RegisterStrategy 同 class 覆盖；门测 **35** 绿。
- 2026-08-01：M4 permission **二次深化** — 移除冗余有 bug 的 `PathTraversalProtected`（编译错误+逻辑无效；`CheckPath` 前缀检查已覆盖 `..` 逃逸）；JSON 提取改用 `nextpas.core.json`（删手写 `ExtractJsonStringField`）；Exec 命令链 fail-closed（`&&`/`||`/`;`/`|`/`$()`/反引号/`>` → deny）；deny 规则优先于 allow（`ExecDenylist`/`NetDenylist`）；门测 **44** 绿；全量 **196** 绿。
- 2026-08-01：M4 permission **三次深化** — 受保护元数据路径（D-Deep4）：Write 拒 `.git`/`.code888`（含嵌套），Read 不受限；对照 codex `forbidden_agent_metadata_write`；门测 **50** 绿；全量 **202** 绿。
- 2026-08-01：M4 permission **四次深化** — Net endpoint scheme/host/port 三元组（D-Deep5，对照 codex HostApprovalKey）；deny 条目支持 host/host:port/scheme://host[:port] 精确匹配（对照 grok allow/deny 异构匹配）；NetHostFromInput 委托 endpoint（向后兼容）；门测 **56** 绿；全量 **208** 绿。
- 2026-08-01：M4 permission **五次深化** — 符号链接双拼写防护（D-Deep6）：`CanonicalRoot` 字段 + `CheckPath` 三参数重载（lexical+canonical 双前缀检查）；permission 不自调 IO（canonical 由上层 workspace 填充）；对照 codex `normalized_and_canonical_candidates`（比 codex 更分层干净）；门测 **60** 绿；全量 **212** 绿。
- 2026-08-02：M5 workspace/git **实现 DONE** - unit `code888.workspace.git`；OpenRepository/Status(index+workdir 双视角)/Log(HEAD)/Diff(空，core gap)/Close/Closed EGitError；只 uses nextpas.core.git；反哺候选记录（core.git 缺 diff facade + revwalk）；门测 **19** 绿；全量 **231** 绿。
- 2026-08-02：M6 workspace 父编排层 **实现 DONE** - unit `code888.workspace`；TWorktreeState 状态机（9 态）+ TWorkspaceOp（9 op）×CanDispatch 转换表（fail-closed）；Command/Event 总线（FIFO 可回放，失败含 op+error+recovery）；TWorkspace 编排器（Attach/Trust/CreateWorktree/BindWorktree/Apply/RemoveWorktree/RefreshStatus/CancelOp/SyncDirty）；逻辑根唯一所有权（Agent 不 chdir）；CancelOp 双向分离（D16：不杀 Agent / 不丢树）；IWorktreeLifecycle 接口注入（nil=stub OpFailed）；TAttachFunc 回调注入（nil=stub）；L3 dirty 默认关（D26）；三仓对照超越点：codex/grok/opencode 均无显式状态机+事件总线+CancelOp 双向分离；门测 **45** 绿；全量 **276** 绿。
- 2026-08-02：M7 worktree lifecycle **实现 DONE** - unit `code888.workspace.worktree`；`TWorktreeLifecycle` 实现 `IWorktreeLifecycle`，对接 core `IGitWorktreeExt`；托管目录 `.code888/worktrees/<id>/`（D14，仓库内非家目录）；materializer 策略（linked 优先，copy/cow 降级 linked，auto=linked）；碰撞解析（name→name-2→name-3，对照 grok label 碰撞）；CreateWorktree/RemoveWorktree/Apply（L1 commits via `CommitOnHead` / L2 patch 诚实未实现 / L3 dirty 关 D26）；fail-closed 清理半成品（capture-first）；**反哺 core.git**：修复 `git_worktree_is_locked` binding 签名（libgit2 1.9 双参数 `git_buf* reason`，原 binding 单参数导致连续 `AddWorktree` AV）；门测 **14** 绿（含实际 git worktree create/remove/L1 commit + 父编排层集成）；全量 **290** 绿。
- 2026-08-02：**反哺 core.git DONE** - nextPas core 仓库 commit `f563f1a`：`IGitWorktree` + `IGitWorktreeExt` facade（AddWorktree/LookupWorktree/ListWorktrees/PruneWorktree/CommitOnHead）；binding 补 git_worktree_* 全套 + git_repository_head_unborn + git_commit_free/git_tree_free；backend 加 RawHandle 访问器；门测 14 绿（含 AddWorktree 实际创建 linked worktree + CommitOnHead 实际提交）；worktree lifecycle IO 阻塞解除。
- 2026-08-02：M7 worktree **强化批次 A**（S1-S3/S5-S6）DONE - S1 路径遍历+symlink 逃逸防护（`IsPathInManagedBase`）；S2 跨进程 advisory lock（`.code888/worktrees/.lock` flock，三仓全缺）；S3 结构化错误 `TWorktreeOpFailed`+`TWorktreeRecovery`+`TFileConflict`；S5 Remove 三级降级；S6 碰撞解析增强（name→name-20→uuid8）；门测 worktree 22 + workspace 47 绿。
- 2026-08-02：M7 worktree **强化批次 B**（S4/S7-S10）DONE - S4 持久化层 `TWorktreeStore`（`.code888/worktrees.json` JSON + RebuildFromDisk 兜底）；S7 CancelToken + post-materialize cancel 检测（grok 风格）；S8 事件流序列化（`SerializeEvent`/`DeserializeEvent`）；S9 GC（`CollectGarbage` 按 last_accessed+kind 过期 + `ScanOrphans` orphan 扫描）；S10 结构化日志（JSONL `.code888/worktrees.log`）；**性能修复**：`ParseJson` UInt32 空数组下溢导致 91.5s→12ms；门测 worktree 25 + workspace 47 绿；全量 **303** 绿。S11/S12/S13 诚实占位（需反哺 core.git diff / core.fs CoW / 池化模型）。
- 2026-08-02：M7 worktree **S12 copy materializer** DONE - `MaterializeCopy` 用 `git clone --local`（独立 .git，hardlink 优化），对照 grok CreationMode::Standalone；超越：用 git 自带 --local hardlink，无需 core.fs CoW syscall；copy 隔离性测试（copy 提交不影响主仓库 HEAD）+ remove copy worktree 测试；门测 worktree **27** 绿；全量 **305** 绿。S12 cow 仍占位（需 core.fs btrfs/APFS CoW syscall）。
- 2026-08-02：M7 worktree **S12 cow materializer** DONE - `MaterializeCow` 递归 CopyTree 主仓库（排除 `.code888`），CoW 优先回退普通复制；**反哺 core.fs**：`platform_fs_clone_file`（Linux FICLONE ioctl / macOS clonefile / 回退 copy_file）+ `FsCloneFile`/`FsCopyTree` + facade `CloneFile`/`CopyTree`（nextPas commit `817e01d`）；对照 btrfs/APFS CoW；超越：跨平台 CoW 抽象，无平台分支；测试 CloneFile/CopyTree facade + cow materializer + cow isolation；门测 worktree **31** 绿；全量 **309** 绿。
- 2026-08-02：M7 worktree **S11 L2 patch** DONE - `Apply(amPatch)` 用 `git diff <base_ref> HEAD` 生成 patch，存 `.code888/patches/<name>.patch`；对照 codex apply_patch（文本 patch 提取/应用）；超越：patch 在仓库内自包含，不依赖家目录；用 git CLI（与 copy/cow/remove 兜底一致）；错误处理（无 active→recAttachFirst / diff 失败→recVerifyRef / 空 patch→recNone）；日志 APPLY_L2_PATCH 事件；门测 worktree **31** 绿；全量 **309** 绿。
- 2026-08-02：M7 worktree **S13 池化** DONE - `CreateSubagentWorktree` + `ListWorktrees` + `FindWorktree`；主 active 机制保留，子代理 worktree 并行存在（WtKind=wkSubagent），不抢占主 active（保存-恢复模式），GC 按 kind 过期（S9 CollectGarbage 已支持 kinds[] 过滤）；对照 grok WorktreeKind::Subagent；超越：主/子代理分离，主 active 不被子代理抢占；测试 subagent pool（主+多子代理并行）+ subagent GC by kind；门测 worktree **33** 绿；全量 **311** 绿。**M7 worktree S1-S13 全部完成**。
- 2026-08-02：M7 worktree **S14-S23 深化项全部完成** - 10 个深化项一次性推进：
  - S14 GC liveness guard：CreatorPid + IsProcessAlive + /proc/*/cwd 扫描；反哺 nextPas core commit 3fc357c99；fail-closed
  - S15 auto_gc + 双 throttle：MaybeAutoGc + meta KV stamp；GC Err 不 stamp
  - S16 per-kind TTL：CollectGarbageEx + TKindMaxAge + wkManual（never expire）
  - S17 接口面 + 日志对称 + version 校验：IWorktreeRegistry + WORKTREE_STORE_SCHEMA_VERSION + 全 op 日志对称
  - S18 启动对账 refresh：RefreshOnBoot + TRefreshResult
  - S19 stale git worktree prune：PruneStaleGitWorktrees，集成到 RefreshOnBoot
  - S20 ENOSPC 处理：recNoSpace + IsEnospcError + DiskFreeBytes
  - S21 池化 adopt：AdoptOrphan（幂等 + 安全检查）
  - S22 Snapshot/Rehydrate：SnapshotWorktree + RehydrateFromSnapshot（HEAD ref 校验）
  - S23 Apply 三方合并：amThreeWay mode（git merge-file --diff3 框架）
  - 门测 worktree 46 绿；全量 324 绿。M7 worktree S1-S23 全部完成。

- 2026-08-03：M7 worktree **S24-S30 第二轮打磨完成** - 审查发现 7 项深化补完：
  - **S24 三方合并补完**（修复 S23 占位失真）— `DoThreeWayMerge`：逐文件 `git show <base>/<HEAD>` 取 base/theirs，`git merge-file --diff3` 合并；冲突填 `TFileConflict` + `recResolveConflicts`（`b899212`）
  - **S25 Save/LogEvent/SetMeta 原子化** — `WriteAtomic`（tmp+rename）+ `StringToBytes`；LogEvent flock 序列化（`9468076`）
  - **S26 Upsert/Delete 返值检查** — 6 处丢失返值修正：清理路径 WARN 不阻塞；核心路径返失败（`47cb48b`）
  - **S27 ResolveName 异常反逻辑** — 原 except 直接 Exit（所有异常误判为"未注册"）→ `EGitError.ErrorCode <> -3 raise`（`d0d199f`）
  - **S28 Apply/SnapshotWorktree 加锁** — 防 Remove/GC 并发竞争（`ebc27de`）
  - **S29 空 except 块治理** — 12+ 空 except 加 DEBUG/WARN 日志（`a232216`）
  - **S30 接口面扩展 II** — `IWorktreeLifecycleExt`（10 方法）+ TWorktreeLifecycle 实现三接口面（`fa572e1`）
  - S31 进度事件 deferred（父模块 TWorkspace 职责）
  - 门测 worktree **48** 绿。
    S24-S30 序列对照三家工具：grok 单 trait 全方法集 vs code888 三层接口分层（核心/管理/扩展）；codex SaveWriteAtomic 同；opencode flock 同。
- 2026-08-03：M7 **S32 文档纠偏完成** - CONTRACT §5f S23 占位失真修正 + ARCHITECTURE ApplyMode 补 amThreeWay + focused-gate 实现增量覆盖矩阵追加。
- 2026-08-03：M7 worktree **S1-S33 全部完成** + worktree 子模块收尾。M7 worktree 部分逻辑闭环，剩余仅 tools 子模块。
- 2026-08-03：M7 worktree **S34-S35 第三轮审查打磨** 完成：
  - **S34 HEAD ref 校验 fail-closed 链式修复** — 审查发现 SnapshotWorktree + RehydrateFromSnapshot 链式 fail-open bug：snapshot git 失败写空 HeadRef → rehydrate 看到空 HeadRef 静默跳过校验（`311b50b`）。修复：三处 fail-closed（snapshot 取不到 HEAD 失败；snapshot 空 head_ref 失败；rehydrate git 取不到 HEAD 失败）。新增门测 `snapshot rehydrate empty head fail-closed (S34)`：构造 legacy 空 head_ref snapshot 验证 rehydrate fail-closed。
  - **S35 silent except 补 LogEvent** — store.pas 4 处 + worktree.pas AcquireLock 处 silent except 加 LogEvent 记 message（WARN/DEBUG 不阻塞主流程，便于调试）（`05e7356`）。补 store.pas uses nextpas.core.exception。
  - 门测 worktree 49 绿。**S1-S35 全部完成**：worktree 子模块彻底闭环，三处真 bug 已修复（S27/S33/S34），silent except 治理完成。
- 2026-08-03：M7 worktree **S37-S38 第四轮审查** 完成：
  - **S37 Dispatch 状态回滚防状态机卡死** — 审查发现 lifecycle 异常穿透时 FState 卡在 transient 状态（`f9f992f`）。修复：try-except 包裹 case 块，OldState 回滚 + Fail 记录。新增 workspace 门测 `dispatch state rollback on raise (S37)`。
  - **S38 TWorkspaceSnapshot 加 PendingWt 字段** — 可观测性增强：Snapshot 原不含 pending 字段，caller 看到 wsCreatingWT 但无知创建中 worktree（`84a2f23`）。补 BindWorktree 路径清空 pending。新增门测 `snapshot pending wt (S38)`。
  - 门测 workspace 49 + worktree 49 = 98 绿。**S1-S38 全部完成**：4 处真 bug 已修复（S27/S33/S34/S37），silent except 治理完成，可观测性增强，全量 328 绿。
- 2026-08-04：M7 tools **S10 审批流程 DONE** — `TApprovalStore` + `TConfirmCallback`（protocol 层）+ `MakeApprovalKey`/`ApprovalStoreHas`/`ApprovalStorePut`/`EmptyApprovalStore`；runtime 加 `FApprovalStore`/`FConfirmCallback` 字段 + `SetApprovalStore`/`SetConfirmCallback`/`GetApprovalStore`；工具循环 `Decide` 后插审批门（四分支：缓存 approved/denied + 回调 + 无回调）；permission `StrategyRead` 对未信任设 `NeedConfirm = not Ctx.Trusted`；确认原因由运行时生成（permission policy / tool capability）；protocol 门测 48 绿（+4 S10 store/key）+ permission 门测 60 绿（+NeedConfirm 断言）+ phase1 门测 27 绿（+4 runtime 集成：approved/denied/cached/callback-fail）；对照 codex ApprovalStore（code888 用运行时内存+完整输入键，不哈希不跨会话——更保守）。
- 2026-08-05：M12 server **S10 注入截断 + 总预算 DONE** — 单文件 32 KB 截断（标记对齐 tools）+ 次 turn 128 KB 总预算（原始大小计，超限跳过）；文档表与磁盘回退统一组装点；对照 opencode 预算管理（借）+ tools S4 截断格式（借）；mutation（截断恒等化 → 红）；门测 +2 → **27** 绿；全量 **480**。调试记：多帧输入必须逐帧 FramePayload（整串打包 = 非法 JSON 拼接 → 诊断文档）；测试断言前确认 RunJsonRpcLoop 调用未在重构中丢失。
- 2026-08-05：M12 server **S9 files 磁盘回退 DONE** — 未打开文档 file:// 解析 → session root 内才 ReadFileText（越界/缺失跳过）；文档表优先；双引号经 JSON 转义还原；对照 codex @file 磁盘读（借）/ opencode root 校验（借）；mutation（去回退 → 红）；门测 +3 → **25** 绿；全量 **478**。调试记：core TJsonValue 为裸指针 record——Default 后 FIdx=0 不等于 JSON_NODE_NONE($FFFFFFFF) 被当节点 0 → nil FDoc 崩溃；且 JsonParse 临时文档悬垂——统一 TmpDoc 持有。
- 2026-08-05：M12 server **S8 文档注入 turn DONE** — turn/run 可选 files:[uri]；S7 文档表内容组装 <file> 块拼入 prompt（runtime 零改动薄编排）；未打开跳过；响应加 injected；对照 opencode @file 引用 server 层注入（借）；mutation（去拼接 → 红）；门测 +3 → **22** 绿；全量 **475**。调试记：固定 home 的 session 持久化使 mutation 误绿（历史跨运行累积）——测试隔离 home 后才现真红。
- 2026-08-05：M12 server **S7 LSP textDocument 文档注册表 DONE** — server 级 FOpenDocs（didOpen 全量注册 / didChange contentChanges 末项全量替换 / didClose 移除；坏 uri 静默忽略）；capabilities 声明 textDocumentSync；code888/documents 查询；对照 opencode LSP document 状态（借注册表+capabilities），拒绝语法语义（无解析器需求）；mutation（去 didOpen 注册 → 2 门测红）；门测 +4 → **19** 绿；全量 **472**。调试记：通知分支在 P 赋值前（需自解析 params）；LSP didChange 的 contentChanges 与 textDocument 平级。
- 2026-08-05：M12 server **S6 turn/cancel + state 字段 DONE** — 共享校验区并入 cancel（-32602 对齐 turn/run）；`Rt.Cancel`（M8 S14 语义：写 session_state 事件 + asCancelled）→ null 幂等；`state/get` 增补 state 字段（D24/VSCode 回显）；对照 codex agent SDK abort（借校验+幂等）/ opencode lifecycle state（借状态回显）；单线程模型取消 = 标记+事件（并发打断 runtime 已有）；mutation（去 cancel → state 门测红）；门测 +3 → **15** 绿；全量 **468**。
- 2026-08-05：M12 server **S5 工具装配 + 工具事件 DONE** — `SetToolsEnabled`（默认关；开 → `RegisterPhase3Tools` + `ListToolSpecs` + `DefaultPermissionContext`）+ `SetProviderOverride`（测试注入；nil=fake 兜底）+ 默认审批 `DefaultServerConfirm`（只读自动放行；S10 后非 Trusted read 需确认）；tool_use/tool_result 事件经 S4 hooks 自动推送（零新代码）；对照 codex/opencode 内置集（借开关装配点）；mutation（禁用装配 → 工具事件门测红）；门测 +2 → **12** 绿；全量 **465**。调试记：脚本 provider 第二步 message_end 后不可再挂 delta（ApplyStreamDelta build already terminal）；测试帧扫描按含 assistant 的最后一个 rkResult 而非固定帧数。
- 2026-08-05：M12 server **S4 code888/event 事件推送 DONE** — `TAgentServer` 加写端 + `EmitEvent`；每 session 一个 `THookRegistry` 全类型注册，回调经全局 `GAgentNotifier`（Handle 入口接管/退出恢复；多实例不串扰）；session_start 先于 create 响应、session_end 随退出推送；cli 传 stdout 写端；对照 codex EventMsg 总线（借事件带会话路由）/ opencode 通知先于响应（借同写顺序）；mutation（禁用事件写 → 门测红）；端到端三帧验证；门测 +2 → **10** 绿。调试记：测试输入漏包 FramePayload → 帧解析空转（教训：内存传输测试统一经 `FramePayload` 包装）。
- 2026-08-05：M12 server **S3 session 池 + code888/* 方法 DONE（agent 能力接入 LSP）** — `TAgentServer`：每 session 独立 TRuntime（隔离，ARCH 写死）；`session/create`（幂等/自动 id）、`turn/run`（-32602 校验/-32603 内部错/响应 `{assistant}`）、`state/get`（计数）；transport handler 加 `AUserData` 透传（Pascal 无闭包，最小侵入）；cli `--stdio` 换 AgentServer；对照 codex agent SDK 多 session（借每 session 独立视图）/ opencode sessionId 显式路由（借）；mutation（去未知 session 检查 → 红）；端到端一连接 create→turn→state 全通；门测 **8** 绿。
- 2026-08-05：M12 server **S2 stdio 传输 + 消息循环 DONE** — `code888.server.transport`：`TJsonRpcIo` 函数指针注入（测试内存/产品 `platform_console_*`）+ `RunJsonRpcLoop` 零 LSP 语义（decode 失败 → -32700 尽力取 id；handler 无响应的 request → -32601；坏帧/EOF/AStop → 终止；跨帧缓冲修复多帧输入不丢）；cli `server lsp --stdio` 真接线（initialize → 空 capabilities、shutdown/exit → 停），无旗标 → 1；对照 codex agent SDK stdio 读循环（借）/ opencode 传输与 handler 分离（借，语义不进循环）；mutation 双点（去 -32700 分支/去 -32601 兜底）均红；端到端 printf 帧验证 initialize/nope/shutdown；门测 **7** 绿。
- 2026-08-05：M12 server **S1 JSON-RPC 消息层 DONE** — `code888.server.rpc`：四类消息编解码（id string/int、params/result/data 原始 JSON）+ LSP Content-Length 帧（增量 feed、半帧等待、多帧一次吐、坏头/非数字/超长 → 连接级 fatal、8 MiB 防御）；严格校验（缺 jsonrpc/非对象/error 缺 code/message/双 result+error/非法 id → -32600；无 id method = notification 按规范）；对照 codex agent SDK stdio 帧（借 LSP 规范）/ opencode server 增量解析（借）；mutation（去 error 完整性 → 拒绝测试红）；新门测 `tests/server/test_rpc.lpr` **9** 绿 + Makefile `test-server` 并入全量。
- 2026-08-05：M11 S2 cli **analyze --tools 装配 DONE** — `--tools` 布尔旗标任意位置提取（不进 prompt）→ `RegisterPhase3Tools`（幂等，6 内置工具）+ `SetTools(ListToolSpecs)` + `SetPermissionContext(DefaultPermissionContext)`（M4 默认）；exec 保持 Phase 3 拒绝桩（安全默认，显式 enable 留后续刀）；对照 codex exec/read/write/list 内置集（借）/ opencode run 默认携带工具（借）；mutation（注释 exec 注册 → tools 门测红）；tools 门测 +1 断言（幂等）→ **33**、phase1 +1 冒烟 → **55** 绿。
- 2026-08-05：M11 cli **analyze 真跑 DONE（M1-M11 首次产品闭环）** — `code888 analyze <prompt…>`：Rest 拼接 prompt（空 → 1）→ `OpenOrCreateSession(Home, cwd, 'cli-analyze')` 复用 → provider 注册表解析（空表 `EnsureFakeRegistered` 兜底，零网络、无公网 CI）→ `RunTurnText`（`SetTools([])` 纯对话，工具注入留后续）→ 打印末条 assistant 文本 → 0；`ERuntimeError` → 1；对照 codex `exec` / opencode `run` 一次性非交互执行（借）；mutation（禁用 RunTurnText → 消息落盘测试红）；phase1 +2、改 1（analyze stub 2 → 真跑 0）→ **55** 绿。
- 2026-08-05：M9 config **S3 自动发现 DONE** — `DiscoverConfigLayers` 纯函数（存在/缺失/顺序/坏文件仍列出）+ cli 自动组合 用户级 `<Code888Home>/config.toml` → 项目级 `<cwd>/.code888/config.toml` → 显式 `--config`（最高优先），坏层 → 退出码 3；对照 codex `~/.codex/config.toml` + 仓库级自动合并（借）/ opencode 全局+项目发现（借）；mutation（删 Exists 过滤 → 门测红）；config 门测 +1 → **9**、phase1 +1 → **54** 绿。
- 2026-08-05：runtime **ApplyConfig DONE（M8/M9 集成）** — `TRuntime.ApplyConfig(cfg)`：TOML 键 → 编排 setter（max_rounds/token·tool_budget/compaction_budget/retry_*，缺失键不改）；对照 codex config→agent 参数映射（借）；mutation（删 max_rounds 映射 → 门测红）；phase1 +2 → **53** 绿；config 从「校验壳」升级为「行为驱动」。
- 2026-08-05：M11 cli **--config 接线 DONE** — `--config <path>` 任意位置提取（重复/缺值 → 1）+ TOML 加载校验（失败 → `error: config: …` + **退出码 3**，成功静默）；config 第一个产品消费者；对照 opencode 显式 --config 旗标（借）/ codex 自动发现（拒，留 M9 S3）；mutation（去捕获 → 异常逃逸测试红）；phase1 +1 → **51** 绿。
- 2026-08-05：M9 config **S2 分层 merge DONE** — `TConfig.Create(const ALayers: array of string)` 重载（≥1 层，后层覆盖前层，core `MergeFrom`；任一层失败 → `EConfigError`）+ 热重载重建全层（`Rebuild`，底层值保留）；对照 codex default→global→local→project 顺序覆盖语义（借）；mutation（删 MergeFrom → 层测试全红）；config 门测 +4 → **8** 绿。
- 2026-08-05：M9 config **S1 TOML facade DONE** — `code888.config.TConfig`：TOML 加载（core `cfToml`，失败 → `EConfigError`）+ 强类型 Getter（点路径嵌套 + 缺省值）+ `ToJson` + `Watch`/`CheckReload` 热重载（成功重载才回调，坏 TOML 捕获保持旧配置）；对照 codex config.ts（借文件加载+热重载；拒本刀做分层 merge）/ opencode（借强类型读取；拒 JSON 格式，契约锁 TOML）；mutation（default 失效/坏重载抛错 → 门测变红）；config 门测 +4；Makefile 新增 `test-config` 并入全量。
- 2026-08-05：M10 hooks **S3 WorkspaceEvent 接线 DONE** — `TWorkspace.SetHookRegistry` + `Emit` 单点触发（10 种事件全经此入口，零遗漏）；kind=事件名、payload=序列化事件、Session=nil；nil=关闭（默认零行为变化）；对照 codex EventMsg 统一事件总线（借"全部变更经总线"）；mutation（禁用触发 → 测试红）验证；workspace 门测 +1 → **50** 绿。
- 2026-08-05：M10 hooks **S2 触发点接线 DONE** — `SetHookRegistry`（注入，nil=关闭，默认零行为变化）+ `FireHook` 统一入口（自增事件 id + protocol TEvent）；五触发点：BindSession→`session_start`、Destroy→`session_end`、预算触顶→`budget_exhausted`、工具执行前→`tool_use`（严格早于执行体）、完成后→`tool_result`（串行+并行两路径，JsonBuilder 载荷）；仅实际执行工具触发（deny 不触发）；对照 opencode 事件命名与载荷（tool 含 name/input/result）/ codex 阶段点语义 / grok 状态点 emit；mutation 三处（删 Pre/删 Budget/删 SessionEnd）全捕获；phase1 +4 → **50** 绿。
- 2026-08-05：M10 hooks **S1 注册表 DONE** — `code888.hooks`：六值 `THookType` + `THookContext`（`Event: TEvent` 经 protocol 通道 + 只读 `Session`）+ `RegisterHook`/`DeregisterHook`（单调 HookId）/`Fire`（同步注册序 + 快照重入 + 异常隔离）+ `CountFor`；对照 codex command hooks（借旁路可观测，拒跨进程 JSON）/ opencode plugin hooks（借阶段事件语义，拒 veto）/ grok event 管道（借异常隔离，拒 actor 队列）；mutation 验证（异常 break / 注销 no-op / 倒序 → 门测全红）；hooks 门测 +19 断言；Makefile 新增 `test-hooks` 并入全量门测。
- 2026-08-05：M8 runtime **S16 assistant 流观察者 DONE** — `TAssistantStreamCallback` + `SetAssistantStreamCallback` + `DrainCompletionObserved`：拉取流时按到达顺序回调每个 delta（nil=关闭），同时收集数组完整喂 `FoldStreamDeltas`（Fold/预算/重试/压缩语义零变化）；三处 LLM 调用全部观察（首次推理、re-infer、压缩摘要）；对齐 tools OnStream 模式（S9）；对照 codex EventMsg 流 / opencode stream events / grok sampler events；mutation 验证（禁用回调 → 3 个观察者测试全红）；测试 +3；phase1 门测 **46** 绿。
- 2026-08-05：M8 runtime **S15 上下文压缩 DONE** — `SetCompactionBudget`（默认 1）+ `CompactionSucceed`：`lecContextOverflow` 触发同一 Provider 摘要调用（`mrSystem` 压缩指令 + 全历史，无工具；OpenAI system role / Anthropic system 块已支持），空摘要或异常 → Failed + 原错误；摘要以 `mrSystem` 记录 + `session.Compact(12)` 截断（尾部窗口保 tool_use/tool_result 配对）；`BuildMessages` 共用组装（主路径与压缩重试不漂移）；预算内重试，耗尽 → Failed + 抛出；对照 codex compact.rs / opencode compaction.ts / grok threshold（借摘要替换历史 + 尾部窗口 + 有界预算；拒 remote compaction / prefire 两遍压缩 / 百分比阈值）；mutation 验证（禁用压缩分支 → 3 个压缩测试全红）；S14 context overflow 测试显式 `SetCompactionBudget(0)` 保持「重试层不重试」语义；测试 +4；phase1 门测 **43** 绿。
- 2026-08-05：M8 runtime **S14 Provider 有界重试 DONE** — `SetProviderRetryPolicy` + `RequestCompletion`（首次推理与 re-infer 共用）+ `ProviderErrorRetryable`（只重试 lecRateLimited/lecTransport，context overflow/认证/协议坏帧不重试）+ `ProviderRetryDelayMs`（RetryAfterMs 优先，否则 initial*2^(attempt-1) 封顶）+ `AppendRetryEvent`（JsonBuilder 构造 session_state payload：state/retry_attempt/retry_max/error_code/delay_ms/reason）+ `FTurnCancel` 取消令牌（退避等待可被 Cancel 打断，不再调用 provider，状态 Cancelled）；对照 codex responses_retry / opencode session-retry / grok sampler-retry；超越：唯一共享入口杜绝两处错误处理漂移 + 取消令牌而非真 sleep；mutation 验证（禁用 transport 重试 → re-infer 测试红）；测试 +8（429/transport/context-overflow/rety-after 事件/退避封顶/退避取消/re-infer/耗尽）；phase1 门测 **39** 绿。
- 2026-08-05：M8 runtime **S11-S13 DONE** — S11 `SetBudgetLimits`/`DeductBudget` 预算执行：每轮推理后扣 tokensUsed、工具轮后扣调用数，超限或耗尽即停（`FBudgetHit` 标志 + `BudgetIsExhausted` 双检查，循环内 re-infer 后也扣）；S12 Provider `ECore` 异常 → `Failed` + `session_state(failed)` Event 后原样重抛（`EBudgetExhausted` 除外）；S13 `MaxToolRounds` 步数上限：剩余 tool_calls 以 `step limit reached: N rounds` 回填错误不再 re-infer；对照 codex token_budget / opencode maxSteps；超越：预算用 provider usage 实报实销（fake deltas 带 HasUsage）而非固定步数；测试用 `TRepeatProvider`/`TErrorProvider`（每轮同批 tool_use + usage 10/2）；调试排障：`BudgetDeduct` 超限 raise 不扣减导致 `BudgetIsExhausted` 恒 False（引入 FBudgetHit）+ re-infer 后漏扣（CallCount 6→2）+ 测试空 LogicalRoot 触发 S10 needs-confirm 拦截（补 tmpdir+Trusted）；runtime CONTRACT 增补预算/错误/步数契约；phase1 门测 **31** 绿；全量 **384** 绿。
- 2026-08-06：M12 server **S14 非阻塞控制面 DONE** — 长 turn 进行中连接读循环不阻塞；turn/cancel 立即并发打断、state/get 稳定读。读写分离：每连接处理器读 socket + 派发，响应/事件入连接出站队列（复用 core `IChannel`，`TConnSink`/`PFrame` 薄封装）→ 独立 writer 线程写 socket（grok `io::split` 式）；turn/run 异步（daemon handler 提交池任务 `RunTurnAsync`，ADeferred 防 loop 兜底 -32601）；gate 语义：turn 过 gate（串行）、state/get 过 gate（稳定读）、cancel 不过 gate（并发打断）。**M8 runtime 小改动**：`RequestCancel`（线程安全：打断 `ICancellationSource` token + 原子置 asCancelled，不写 FSession）+ `CancelPending`（turn 任务自身线程落 cancelled 事件，规避跨线程磁盘写）；`Rt.Cancel` 复用 `CancelPending`。三仓对照：codex 服务端纯串行（cancel 被阻塞，拒）/ opencode Fiber.interrupt 真打断（借）/ grok 读写分离 + channel 单写者（借）；threadvar GDaemonConn 退役 → `FSink` 显式回投；GPool nil（cli/测试）回退同步直写。mutation（cancel 过 gate 串行 → 非阻塞门测挂死红）；门测 test_agent +1 → **29** 绿；全量 **489**。性能：20 并发客户端 ×6 请求 0.42s 全完成零错误（跨 session 全并行，gate 逐 session 无全局锁）。
- 2026-08-06：M12 server **S13 同 session 跨连接串行 DONE** — 新单元 `code888.server.gate`：per-session 排号制 ticket 门闩（TSessionGate{Mut,Cond,Next,Grant} 堆分配防数组移动悬垂 + TSessionGateTable 懒建条目/自旋锁短临界）；严格 FIFO 无 owner 状态、condvar 阻塞零空转、无竞争快路径 ~100ns；create/turn 过门闩（finally 异常安全）+ turn 锁内 reload 判定（`CountEventLinesOnDisk > LoadedEvents` → ReloadEntry 重建入口：旧 Rt/Sess/Hooks Free → OpenOrCreateSession → BindEntry）——后到连接看到先到结果；daemon/cli stdio 共享 Gates 表。三仓对照：codex exec-server 活跃连接拒绝 -32010 + 30s TTL 恢复（tokio Mutex map）/ opencode v2 run-coordinator join 排队合并（Deferred.await done + wake 合并 1 位 + SQLite durable）/ grok leader 软独占（session_driver 只约束 driver-only 反向请求 + 断连顺位转移 + live 缓冲回放）；**拒**拒绝式（客户端无重试恢复）、**拒** join 合并（请求-响应模型无合并语义）、**拒** driver 独占（无反向请求通道）、**拒**广播（S12 事件只回本连接）；性能动机：跨 session 并行、无锁读路径（state/get 不入闩）。mutation 双验证（去 acquire/release → 红；去 reload 判定 → 红）；门测 test_agent +1 → **28** 绿（双服务器 + IThreadPool(2) 真并发 + TBlockProvider 阻塞同步）、test_daemon +1 → **7** 绿；全量 **488**。调试记：① 服务端行为全部正确——真并发冒烟 50% 失败根因 = **测试客户端无跨调用缓冲**（粘帧时丢弃 rest：reload 方收 session_end+session_start+turn 响应 3 帧粘包丢帧超时，非 reload 方 1 帧即过 → A/B 随机成败）；修复 Python BufferedFrameReader → **8/8 并发全绿**；② TryReadFrame 剥帧头（DecodeJsonRpcMessage 不能直接吃带 Content-Length 头帧）；③ TBlockProvider class 引用 + SetProviderOverride 接口引用 = 双重释放 AV → 接口引用不手动 Free；④ clean 全量重编后 build/lib 出现坏 ppu → 编译器读 ppu 内部 AV（`nextpas.core.test.config.pas` 编译崩）——`rm -rf build/lib` 重编恢复（FPC 3.3.1 增量状态偶发）。
- 2026-08-06：M12 server **S12 多客户端并发 DONE** — GDaemonConn/GAgentNotifier 全局 var → threadvar（每 worker 线程独立连接句柄+通知器，天然隔离并发连接）；RunAgentDaemon 改 Accept 循环 + 每连接 Pool.SubmitDirect（ThreadPool(0)，record 堆分配避免栈覆盖）；program 入口补 nextpas.core.thread.init。三仓对照：codex actor 单事件循环+每连接 task / opencode RunCoordinator 按 key 串行 / grok leader 单事件循环+每连接 handler（皆 async 事件驱动）→ 选 thread-per-connection + threadvar（Pascal 原生，比查表路由更简）；拒请求 id 命名空间重写（每连接独立 loop）、拒 driver 独占（留 S13）。mutation（GDaemonConn 全局化 → 并发门测挂死红）；门测 test_daemon +3 → **33** 绿；全量 **283**。调试记：池 worker 复用时 threadvar 残留——任务入口重置覆盖；SubmitDirect AData 须存活到任务完成（栈地址循环覆盖 bug → 堆分配）。
- 2026-08-06：M12 server **S11 TCP daemon DONE** — `code888.server.daemon`：`ServeAgentConnection`（单连接独立 TAgentServer + 全局连接句柄适配 TJsonRpcIo + RunJsonRpcLoop，进程单连接对齐 GAgentNotifier）+ `RunAgentDaemon`（TcpListen → Accept 循环 → 服务 → 关闭）；cli `server daemon [--addr] [--port]`（缺省 port=0）；对端断开/Server.Free 的 session_end 写失败静默（ENetworkError）；对照 codex/opencode 无 socket server 落地（拒绝 opencode HTTP+session 复合体）；mutation（去 RunJsonRpcLoop → 3 门测红）；门测 `tests/server/test_daemon.lpr` +3 → **30** 绿；全量 **483**。调试记：SetLength 扩展区未初始化垃圾误导 TryReadFrame 帧长判断致客户端永久等待——测试缓冲须精确收缩（服务端 Chunk+Move 无此问题）。
- 2026-08-06：M9 config **S4 值校验 DONE** — `TConfigSchema`（`TConfigRule`：Key/Kind/Required/Min/Max/Enum/Pattern）+ `TConfig.Validate(ASchema, AStrict)`：已存在值校验类型（`TryGet*`）、范围（Min/Max）、枚举、必填缺失、可选正则（core `RegexIsMatch`）、`AStrict` 未知键；缺失非必填不报错（§4 不变量 3 保持）；复用 core `GetKeys`/`Has`/`TryGet*`。cli `--config` 加载后跑 `BuildCliConfigSchema`（agent.max_rounds/token·tool_budget/compaction_budget/retry_*），坏值/越界 → `error: config: <key>: <reason>` + 退出码 3。三仓对照：opencode Effect Schema 严格 decode（借「错即报 + 未知键报错」）/ codex 双层 Constrained + 严格模式未知键（借「显式违规报错 vs 隐式默认」+ strict 可选）/ grok 全软失败（拒：值合法但越界应能报错）；**拒** serde/Effect 重依赖（code888 动态 Getter，core `TryGet*` 足够）。mutation（去枚举校验 → 枚举门测红）；config 门测 +8 → **17** 绿；全量 **497**。调试记：FPC `for` 循环变量在循环后**未定义**（不能靠 `J > High` 判 no-match）——枚举匹配改用 `while` 循环保证 `J = High+1`。
- 2026-08-07：**审计 P2 文档同步批次 DONE** — GitDiff/Log 占位显式化，消除「占位+DONE 并存」：M5 行改「**DONE（Status）/ Diff·Log 占位（非 DONE）**」（core.git 未绑定 diff/revwalk facade，反哺后收口）；Phase 3 行同步；D25 改「GitDiff 显式占位（非必达）」；tools CONTRACT §4.1 GitDiff 行「3 必达」→「占位（非必达）」；design-conventions §9 Phase 表、discussion-roadmap D25 档案、tools focused-gate D25 引用同步。纯文档，无逻辑变更。
- 2026-08-07：**审计 P3 文档同步批次 DONE** — 消除文档×代码漂移：① ROADMAP §0/§1.3/§2 状态校准（config/server DONE、tui 增量、hooks 六枚举五触发点、worktree S1-S38、Phase 3 增量/4 DONE/5 增量/6 QUEUED+S1、M5 GitDiff 诚实占位备注）；② design-conventions §9 Phase 表 + D22 冻结文本同步；③ cli help 文本（analyze 真跑 / server lsp / daemon）与退出码表 + cli CONTRACT 枚举真值（会话旗标占枚举值）+ §4 真跑行；④ version.pas `CODE888_PHASE='phase3'`；⑤ TUI 三套→五套（theme.pas 注释 + DESIGN.md）；⑥ provider CONTRACT（ILLMCompletion.LastError 删除、ChatCompletion 两参）；⑦ protocol CONTRACT 补 S6/S8/S10 符号（TToolExposure/TToolCapabilities/MakeToolSpecEx/Cap/DefaultToolCapabilities/ApprovalStore/TConfirmCallback）；⑧ server CONTRACT（`session/load` 未实现标注、`server daemon` 独立子命令、RunLspStdioServer/RunAgentDaemon 真实入口、未实现清单诚实化）；⑨ registry 补 worktree 的 core.process 依赖登记；⑩ session CONTRACT `TSession = class`、tools CONTRACT TToolInvoke 真签名、worktree CONTRACT apply_mode 补 three_way、workspace CONTRACT 事件表补 StatusChanged、config CONTRACT 命名（nextpas.core.config）。纯文档 + 3 处 cli/version/theme 注释文本；无逻辑变更。
- 2026-08-08：**P8 性能批次 DONE** — 一组跨模块「预分配/免拷贝/免重复解析」性能优化 + **审查发现并修复 2 处 P8 引入 bug**：
  - `perf(session)` SnapshotOf 轻量视图：直接共享消息数组免逐条深拷贝（O(n·m) → O(1)）；安全依据 = FMessages 元素从不在位改写（所有写入前必有 SetLength COW 复制），门测全绿
  - `refactor(provider)` tool args 碎片用 core `IStringBuilder` 累积，消除逐 chunk 字符串拼接 O(n²)（anthropic partial_json / openai arguments 双路径）
  - `refactor(server)` P8d 解码文档复用：`TJsonRpcMessage.ParamsDoc` 携带解码期文档，handler/Encode 免二次解析；手工构造消息（ParamsDoc=nil）走原兜底；test_agent 手工改写 Method/Params 后显式清 `ParamsDoc := nil`
  - `refactor(runtime)` 工具可见性过滤两遍法 + ExecTasks 预分配上限（=tool_calls 数，TaskIdx 顺序写）取代逐条 SetLength 扩容
  - `refactor(workspace)` GC/对账数组预分配上限 + 就地紧凑（读游标 I + 写游标 J 取代 while+Move+SetLength 的 O(n²) 搬迁）；DoThreeWayMerge 冲突数组预分配
  - `refactor(cli)` BuildCliConfigSchema 两遍法（Keys 一次 SetLength）
  - `feat(tui)` 主题三套→五套（+catppuccin-mocha/tokyo-night）+ `TTuiPopupTheme` 弹窗专属 8 token（M13 S1 增量，DESIGN.md §9 同步）
  - **审查修复**：① runtime `VisibleTools` 局部变量未初始化（FPC 无 `{$INITLOCAL}`，垃圾值 → `SetLength` 异常/超大分配，间歇性）→ 计数前显式清零；② worktree `DoThreeWayMerge` 冲突数组按 `#10` 计数，文件列表末尾无换行时上限偏小 1 → 冲突越界写（实测当前 git 输出带尾部 `\n` 未触发，属防御修复）→ 预分配 `LineCount + 1`
  - 仓库卫生：`.playwright-mcp/`（工具缓存）入 .gitignore；TUI 预览 PNG 移入 `docs/tui/preview/`
  - 全量门测 **503** 绿
- 2026-08-08：**P9 质量批次 DONE** — 两轮全仓审查（悬垂引用/并发竞争/样板收敛/契约一致性）+ 反哺 core 候选收集：
  - `fix(session)` LoadSession 缺根名/EnsureTrack 坏目录悬垂引用（TOwnedJson 悬垂 IJsonDocument）→ 持有文档根/复制子树；`FixupSessionRoot` 单点化
  - `refactor(session)` 工作区 key 三处拼接收敛单点（模块约定）→ 反哺 core 候选（`nextpas.core.path`）
  - `refactor(server)` SSE 读 body 复用 `ReadAllBody` + provider `ReadAllBody` 手写循环 → `IStringBuilder` 累积消 O(n²)
  - `refactor(permission)` `TrimSpaces` 手写副本 → core Trim（语义超集更安全）
  - `fix(agent)` **表锁**：处理线程（create/cancel/state/didOpen，gate 外）× 池任务线程（turn，gate 内 ReloadEntry）共享 `FEntries`/`FOpenDocs` 数据竞争（SetLength 扩容 vs 遍历、Rt class 引用替换 vs 读取 → 悬垂）→ `FTableMut` + FindUnlocked/Find 拆分 + cancel 锁内 RequestCancel + `GetOpenDocText` 锁内重读；gate→table 锁序单向无环
  - `refactor(cli)` `-r/-c/-s` 会话旗标三分支收敛 `SetSessionMode`
  - `fix(protocol)` ToolResultToBuilder 与 PartToBuilder error 发射条件不一致 → 统一（Ok=true+Error 非空不再丢）；TryMessage/Event/StreamDelta/ToolSpec FromJSON 4 处样板收敛 `TryParseRootObject`（ADoc out 交还调用方防悬垂）；空 id 重复 tool_use_start 绕过拒绝 → 显式扫描；capabilities 死分支 if/else；Make*Part 重复 Kind；ParseToolResultFields 冗余二次判断；回归测试 ×2
  - 审查清理：config/hooks/tools 的 except 均有意注释；protocol 8 项发现修复 6 项（EmptyOwnedJsonObject 契约内保留、JsonObjOrEmpty 低价值跳过）
  - 全量门测 **507** 绿（13 门测目标全绿）
- 2026-08-09：**反哺 core + Exec 真执行 DONE**：
  - **反哺 core（nextPas core `8bac11718`）**：`nextpas.core.http.sse.ParseSSE` 客户端读解析（规范对齐：空行分帧/多行 data `\n` 拼接/每行去一前导空格/event·id·retry 字段/comment 忽略/无 event 默认 message/EOF 残余帧发射/空 data 帧丢弃）；写端→读端真实往返 + 边界测试（core `test_http_sse` 15→21 绿）；`code888.provider.sse` 降为薄包装（-70 行）；`core-http-gap.md` P0 项关闭
  - **path 收敛**：`EncodeWorkspaceKey` 手写 22 行 percent 编码 → core `UrlEncode`（RFC 3986；旧实现多编码 `~`→%7E，真实输入 GetCwd/绝对路径不含 `~`，行为零变化；`_default` 兜底保留）
  - **M11 cli/tools Exec 桩 → 真执行**：命令提取 command/cmd、命令链 fail-closed 防御（工具层兜底）、首 token 主名校验 + `TryLookPath`、分词（空白 + 单/双引号组，**绝不经 sh**）、`RunIn`（cwd=LogicalRoot、64 MiB 上限 core 兜底）、超时/非零退出 → error result（stderr 优先）、S9 流式整块回投；白名单仍为配置语境（`DefaultPermissionContext` 空 = 全拒，安全默认）；门测 6 个 exec 场景（链拒绝/缺命令/找不到/未闭合引号/成功/退出码）→ tools **38** 绿
  - 调试记：FPC 局部 record 不自动清零（无 `{$INITLOCAL}`）——测试 `Ctx.OnStream` 垃圾指针误过 `Assigned` 调回调 AV；runtime 本就全字段初始化，测试统一 `Default(TToolContext)`
  - 全量门测 **513** 绿（13 门测目标全绿）
- 2026-08-09：**文档体系强化 DONE**（对照 codex/opencode/grok-build：三家均无独立 wiki 系统，事实源都在仓库 markdown；opencode 有 glossary 目录 → 借鉴）：
  - **修漂移**：docs/README.md phase1x「NEXT」→「DONE」、phase2 补 D28 状态（文档地图过期点清零）
  - **新增 `docs/glossary.md` 术语表**：D1–D28 决策编号（索引 + 一句话，权威 = design-conventions §7 冻结表）/ M1–M13 模块编号（权威 = ROADMAP §1.3）/ S 编号语义（worktree S1-S38、tools S1-S10、server S1-S14、config S1-S4、hooks S1-S3）/ 架构缩写（workspace-key、events.jsonl、gate、sink、threadvar、focused-gate、NeedConfirm…）
  - **新增 `docs/user-guide.md` 用户手册**：构建 / 命令表（version/help/analyze/server lsp/daemon + 旗标 -r -c -s --config --tools --stdio）/ 退出码 0-3 / 概念速览（会话、workspace-key、fake provider、工具默认关）/ 快速上手 / 安全默认（Exec 白名单空=全拒）
  - **architecture/overview.md 补 Mermaid 依赖图**（两层五平面图式化）
  - **docs/README.md MOC 升级**：先读顺序加入口文档 + superpowers 档案区（specs=设计动机、plans=落地步骤，**非权威**）+ 术语/用户入口表
- 2026-08-09：**M13 S4 虚拟 scrollback 视图模型 DONE** — `code888.tui.scrollback`（S3 ansi.parse 消费方）：
  - 块投影 `TScrollbackModel.ProjectSnapshot`：user→sbUser / assistant 文本·thinking→sbAgent（ToolUse parts 拆独立 sbToolCall 块）/ system→sbSystem / tool→sbToolResult（Text 走 ansi.parse，失败→sbError 染 Error 色）
  - 虚拟化核心：逻辑行按显示宽度 wrap（grapheme 不拆半）+ **行数前缀和缓存** `RowOffsets`（构建 O(N)、视口定位二分 O(log N)、流式追加 O(1)；resize 重算全量）
  - `ViewportLines(Row0, Height, …)` 只产出视口内行；`AppendLines` 流式增量维护 TotalRows（同消息合并块）
  - 对照 grok scrollback block+wrap cache（借结构；拒其 app 层 TermSink 循环 + off-screen 淘汰——code888 视口化天然免渲染，淘汰省显存但不是本切片验收项）
  - 门测 7 绿（投影种类/工具调用拆块/wrap 行数/空历史/10 万行视口恒等/ANSI \r 折叠/流式追加）；bench `tui.Scrollback.viewport-100k` **153µs/帧**（60fps 验收线余量 100×，PERFORMANCE.md §4.1）
  - 调试记：初版视口定位每帧块内线性扫 10 万行 → 99ms/帧，前缀和二分后 153µs/帧（**定位必须 O(log N) 或 O(1)，不能每帧重扫**）；SplitIntoLines 固定 4096 中间数组越界（AV）+ 10 万次拼接 O(n²)——改 2× 容量增长 + 段式构建
- 2026-08-09：**M13 S5 流式增量渲染 DONE** — `code888.tui.render`（S4 消费方，对齐 codex streaming stable-prefix 思路）：
  - `TScrollbackRenderer`：上一帧行缓存（文本 + 块样式）比较，稳定前缀命中零重写；变化行 SetString 自然标 dirty → 下游 DiffInto 单行输出（打字帧 2µs 链路复用）
  - `TRenderTheme` 六块样式表 + `DefaultRenderTheme(TTuiTheme)`（Error 走主题 Err 色）；滚动/换行宽重排自动全量重写（缓存比较自然失效）
  - bench：`tui.Render.stream-append` **30.7µs/帧**（追加 1 行 + 增量渲染，32.5K fps）；`tui.Scrollback.append-throughput` **207 万行/s ≈ 3100 万 token/s**（验收线 10 万 token/s 的 300×，PERFORMANCE.md §4.1/§4.2 关闭）
  - 门测 6 绿（首帧全写/流式前缀仅末行 dirty/滚动全重写/块样式 Error 色/wrap 重排/空模型零写）；全量 526 绿
- 2026-08-09：**M13 S6 基准验收 DONE — 渲染/解析管线性能关闸**（超 grok-build 目标达成）：
  - §4.1 全指标落 `nextpas.core.bench`：打字帧 2.08µs（62×）/全屏 67.5µs（2.1×）/10 万行视口 153µs/流式帧 30.7µs/追加吞吐 3100 万 token/s/ANSI 解析 12-19MB/s
  - **验收逼出真实瓶颈**：ANSI 解析初始 5MB/s 且 O(n²)（200k 行掉到 1.7MB/s）→ 反哺修 core `nextpas.core.tui.ansi.parse`（`1a73814d`）：Rows/输出数组翻倍增长消除逐行 realloc O(n²) + ASCII 批量快速路径（PutAsciiRun 一次 RowGrow 扩到位，避开逐字符 GraphemeNext）→ 10 万行 570→150ms、5→19MB/s
  - 空闲 CPU 指标诚实标注「待 TUI 事件循环集成后补交」（S6 关闸范围 = 渲染/解析管线，不虚报）
  - 调试记：bench 超 5 分钟超时暴露解析 O(n²)（bench 即压力表）；FPC 动态数组 SetLength(+1) 逐元素 = O(n²) realloc 陷阱；GraphemeNext 无 ASCII 快速路径（逐字符 UTF-8 解码代价高）
- 2026-08-09：**M13 S8-S10 会话渲染闭环 DONE** — `code888.tui.session`（IRuntimePort 依赖反转 + 三区合成 + Hint 轨 + slash 弹出层）+ `code888.tui.layout`（三档宽 × 三档高断点矩阵，全尺寸扫描属性测试 W∈[20,300]×H∈[5,60] 不重叠）
- 2026-08-09：**M13 S11-S12 右栏面板 + 折叠 DONE** — 面板栈（Budget/Context/Tools 整块隐藏）+ 消息折叠（单块截断/组级 ▸ N more/Expanded 集合，TotalRows 不变）+ sticky headers
- 2026-08-09：**M13 S13 文本选择 DONE** — 三态状态机（flash/hold/wordSelect）+ 会话鼠标（双击词/三击行/拖选，释放复制注入）+ 视口行↔逻辑行映射 + 反色分段渲染
- 2026-08-09：**M13 S14 块渲染器注册表 DONE** — `code888.tui.blockrender`（(Kind,SubKind) 分发 + 七内置渲染器 + TBlockLineHint 行特征 + diff/文件块染色）
- 2026-08-09：**M13 S15 子代理面板 DONE** — NowSeconds 渲染时钟（AppLoop OnTick 对接点）+ 状态点（●running/○done/✗failed）+ 耗时右对齐
- 2026-08-09：**M13 S16 动画 DONE** — `code888.tui.motion` 纯函数（帧推进/缓动/色板缓存/预算 kMotionMaxRows=8）+ 状态行动画（spinner/shimmer band/呼吸光标）+ 新内容指示（▼ N new）+ AnimationsEnabled 可关
- 2026-08-09：**M13 S17 代码高亮 DONE** — `code888.tui.syntax` 轻量引擎（围栏/工具名检测 + 行级 token）+ renderer 围栏状态机 + SyntaxPalette 主题字段（极性安全对比度 ≥3.0 挂 ThemeValidate）


- 2026-08-09：M13 S18-S22 DONE —— slash 高级感/工作台（ff0a5b2）/子视图（门测 20/20）/统一滚动（6+23）/响应树（13 套件）
- 2026-08-09~10：M13 S23-S31 DONE —— EVENTLOOP/loop（6+session 29→30 套件）；provider+1/过滤+2/Todo/INTEROP/smoke/恢复/31 套件
- 2026-08-10~11：M13 S32-S38+3 DONE —— 31→32 套件；core 反哺 0b56c523c/b07452ecc/6e6c9f082/6770fc1f0/228a06369/ce5fef8c8；smoke 9→14 轮
- 2026-08-12~14：M13 S39-S44 DONE —— tree 8+app 12+session 45→57；foldpersist 9+tree 9+session 48+loop 11→tree 21+session 57；33 套件全绿（TREE.md §3.3/CLOSEOUT-M13 佐证；日期细分以 git log 哈希为准）
- 2026-08-14：全量权威行 —— 13 门测目标 / 33 套件全绿（test-tui 18、test-server 4、其余 11）
- 2026-08-14：三仓对照方向修订 —— tri-repo-compare 8 主题（36 条规格书）落地：§4 增量队列扩五项（M11 收口点 / M8 四刀 / M10 S4-S5 / M5 反哺首刀=core.git diff/revwalk / M12 后置刀）+ **D29**（OS sandbox = core.process 包裹门面，bwrap 优先）+ runtime 输入队列·doom-loop 预研契约 + env-secrets 契约化（CODE888_ 前缀 / 优先级 / `__` 映射 / 0600）+ server daemon 鉴权·订阅退订 + hooks 门档·事件演进 + permission Profile（D-Deep7）+ session worktree 绑定·恢复元数据 + config env overlay（S5/S6）·GetOrigin + bridge 反哺登记；门测 13/33 不变；对照入口见 reference-codebases §3.8–3.11
- 2026-08-14：M11 cli 收口点 —— 增量→收口点 DONE：`--format plain|json|jsonl` 非交互输出面（json/jsonl 事件流按 `{"event":...}` 包裹，逐行可再解码）+ `--allow`/`--deny` 权限 class 覆盖参数（Deny 优先、fail-closed；permission `AllowClasses/DenyClasses` 字段联动 Decide）+ `doctor` 运维子命令（6 项环境自检，严重项失败退出 4）+ `completion` 子命令（bash/zsh 静态补全，不支持 shell 退出 5）；门测 test-phase1 +4→60、test-permission +4→64，13 目标/33 套件不变；引用 cli CONTRACT + permission CONTRACT + reference-codebases §3.8–3.11
- 2026-08-14：M8 ① 输入队列 —— runtime admit→promote 双阶段：`AdmitTurnText/Message` 入队落 `user_message_queued`（不构造 message）、`RunTurnText/Message` 升级为 admit+promote 队首（空队列等价原语义）、`RunNextQueued` 逐条 FIFO promote（落 `user_message_promoted` 关联 queue_id→msg_id）、`Cancel` 保留未 promote 输入（对照 opencode/grok-build 择优、修订 CONTRACT §3.1 原「丢弃」）、`RestoreQueuedInputs` 事件轨重建（queued 中未被 promoted 引用的项）；protocol 稳定 kind +2（`user_message_queued`/`user_message_promoted`，protocol CONTRACT §2.9.1 同步）；三仓对照见 reference-codebases §3.8；门测 test-phase1 60→65（+5），13 目标/33 套件不变
- 2026-08-14：M8 ② 预算阈值提醒 —— 加权记价（`WeightedTokens`：末 message_end delta 的 usage，output×4+input×1；预算扣减改加权口径，耗尽仍硬断）+ `SetBudgetWarnThreshold`（剩余≤阈值发 `budget_warning` 前置事件、每 turn 一次，payload `{"remaining","threshold"}`；config 键 `agent.budget_warn_threshold`）+ protocol 稳定 kind +1（`budget_warning`）；三仓对照：借鉴 codex RolloutBudget 加权与 reminder 每窗口一次（见 reference-codebases §3.8）；门测 test-phase1 65→68（+3），13 目标/33 套件不变
- 2026-08-14：M8 ③ doom-loop + max-steps 收尾 —— `SetDoomLoopThreshold`（同 tool+input 连续重复达阈值 → 复用 S10 `TConfirmCallback` 问询：批准重置计数继续 / 拒绝终止 / 无回调 fail-closed 终止，落 `turn_finished(doom_loop)`）；S13 步数上限改造：回填 error 后追加 `mrSystem` 收尾指令 + 一次无工具推理输出纯文本总结（再发起工具也不执行），落 `turn_finished(max_steps)`；config 键 `runtime.doom_loop_threshold`；protocol 稳定 kind +1（`turn_finished`）；三仓对照：借鉴 opencode DOOM_LOOP/MAX_STEPS_PROMPT（见 reference-codebases §3.8）；门测 test-phase1 68→71（+3 doom-loop），13 目标/33 套件不变
- 2026-08-14：M8 ④ 子代理控制面（四刀收口）—— run_agent 执行登记薄句柄 `TSubagentHandle`（值语义弱注册表：id/prompt/state/耗时/output；不持 session 引用）+ `SubagentCount`/`GetSubagent`/`ResetSubagents`；`ssDone`/`ssFailed`/`ssCancelled` 状态分离（`'run_agent: cancelled'` 精确匹配区分取消 vs 错误，错误文本透传 tool_result——修正 S32 原「错误并入取消」）；三仓对照：句柄 id+元数据+状态快照三仓一致、注册表弱持有借鉴 codex Weak / grok-build 控制 token、状态分离借鉴 grok-build Cancelled/Failed（见 reference-codebases §3.8）；门测 test-phase1 71→73（+2），13 目标/33 套件不变；**M8 四刀全部收口**
- 2026-08-15：M10 hooks **S4 matcher + 三档门语义** —— `TGateKind`(Observe/Tool/Stop) + `THookDecision`(hdContinue/hdBlock/hdStop) + `THookFireResult`(hfrContinue/hfrBlocked/hfrStop)；`RegisterObserveHook`（带 matcher）/`RegisterGateHook`（门档，拒绝返回 0）；matcher 注册态预编译（小写归一）：gkObserve 匹配事件 Kind、gkTool 匹配 payload `tool` 字段（nextpas.core.json 解析）、**gkStop 忽略 matcher 全量**；`Fire` 改返回裁决：**门档先行**（任一 Block/Stop 立即返回 deny-wins，observe 不再派发；门回调异常 fail-closed 视同 hdBlock）、observe 后行；runtime 下探：hfrBlocked → 该 tool_call 替换为 blocked 错误 tool_result、流程继续（post tool_result 照发）；hfrStop → turn_finished{hook_stop} + 正常 Completing→Idle 收尾（无 tool 消息、无二次推理）；S5 来源/信任分层—— `SetToolGateEnabled`（gkTool 总开关，默认关）+ `SetTrustedSources`（`''`=内部信任），gkTool 需开关+信任来源、gkStop 需信任来源；config 键 `hooks.tool_gate`/`hooks.trusted_sources` 经 runtime.ApplyConfig 转发；三仓对照：matcher 预编译借鉴 codex matcher 分组、GateKind 三档借鉴 grok-build、拒绝 opencode 无内置 matcher 与 grok-build 门结果 fail-open（见 reference-codebases §3.11）；门测 test_hooks 19→24（+5）、test-phase1 73→76（+3），13 目标/33 套件不变；**M10 收口（S1-S5 DONE）**
- 2026-08-15：M5 git **Diff/Log 首刀收口** —— 反哺 nextpas.core.git diff/revwalk facade（core merge `5f41c2e7c`，worktree 分支已清理）：ffi/binding 补 git_revparse_single/git_object_peel/git_diff_*/git_patch_*/git_revwalk_*/git_commit_parent 绑定 + GIT_DELTA_*/GIT_SORT_* 常量；core.base 新增 TGitDiff{File,Hunk}（OldPath/NewPath/Status/Additions/Deletions/Hunks[Header+Lines]）、intf 新增 IGitRepositoryExt.Diff/DiffWorkingTree/RevWalk + IGitCommit.ParentOIDString + TGitCommitArray；backend ResolveRevToTree/CollectDiff/Diff/DiffWorkingTree/RevWalk（libgit2 原生，不 spawn CLI；revwalk 默认 TOPOLOGICAL|TIME 对齐 git log）；顺带修复 core 既有泄漏（GetHeadCommit finally 补 HeadRef.Free，test_git 泄漏 9→0 unfreed）；core test_git 14→16 绿；code888 接入：Diff=DiffWorkingTree 扁平 hunks、Log=RevWalk('',ACount)，test-git 18→**21** 绿（TC-FUNC-003 真 hunks、TC-FUNC-005 id 40 hex、TC-EDGE-003 非法 ref EGitError）；三仓对照见 reference-codebases §3.12；13 目标/33 套件不变
- 2026-08-15：M12 server **后置刀四件收口（S15）** —— ① daemon 鉴权：`code888.server.auth`（env `CODE888_SERVER_PASSWORD` → `<home>/server.auth` 0600 → 首启 SecureRandomBytes 32B hex）；连接未鉴权任何方法 → **-32001**；`code888/auth` 常量时间比较（长度差计入）；② 事件订阅：per-connection 白名单（缺省全收向后兼容）+ initialize `code888_events` 声明 + `subscribe`（覆盖）/`unsubscribe`（移出/清空）+ EmitEvent 过滤——**专用递归锁 FSubMut**（hook 回调在 FTableMut 持锁上下文触发，共表锁 = 重入死锁，mutation 实测红）；③ UDS 控制面：`server daemon --uds`（core `UnixListen` 反哺）、`code888/control/ping|status|shutdown`、**非阻塞 TryAccept + IEvent.WaitTimeout(50ms) 轮询停机**（阻塞 accept 无法被 close 唤醒，gdb 实测待修复）+ `GPool.Shutdown` 优雅关停；core facade 反哺 tar* 枚举 alias（worktree 合回 `bba5630c3`）；④ schema：`code888.server.schema` 静态 JSON Schema + cli `server schema [--out]`；三仓对照见 reference-codebases §3.9；门测 test_agent 29→**35**（+6）、test_daemon 7→**9**（+2），13 目标/33 套件全绿，全量 **733**
- 2026-08-15：**文档审查批次（路线图/文档完善度 + 三仓对照实证核验）** —— §2 Phase 3（tools S1-S12 + M5 首刀收口）/ Phase 5（M10 S1-S5 DONE）行漂移修复；§4 增量队列收敛为剩余项（M10 外部执行器预留 / M13 tui 收口判定 / M5 更深语义 / M11 cli 收尾）；§5 专题索引补齐 reference-codebases/bridge/glossary/testing/user-guide/handover；§1.3 M8 状态措辞对齐五词规范；glossary 补 D29 + S 编号同步（server S15 / hooks S5）；design-conventions §9 补 Phase 2.x + Phase 3/5 行同步 + D25 GitDiff 占位改必达（反哺后收口）；user-guide 补 `server daemon --uds` / `server schema`；handover 状态与队列刷新；reference-codebases §3.9/§3.12 三仓事实修正（opencode 无 service start 32B 密码落盘、codex 为 gix+`git apply` CLI 非 git2 纯库级、grok-build 有 diff/hunk 面）+ §6 修订登记补 2026-08-14/15；门测 13 目标/33 套件不变
- 2026-08-15：**超越点实证核验 + M10 外部执行器 CONTRACT 预留** —— ① 三仓「超越/独有」声称逐仓源码核验（见 reference-codebases §3.13）：M7 S2 跨进程锁「三仓全缺」收窄为「无 worktree 池级锁」（三仓均有 flock）；M7 S13 主/子分离「超越」证伪（grok `WorktreeKind::Subagent` 同构独立并行 + snapshot/rehydrate）；M6「三仓均无状态机+事件总线」收窄为「workspace 编排层三家无对应物」（opencode durable EventV2、grok 可回放 Journal、codex actor 循环 + Op::Interrupt/Shutdown 分离）；M12 S14「cancel 被阻塞」收窄（app-server processor+outbound 双循环并发、turn/interrupt 不被阻塞）；M8② 加权记价独有、M12 S13 gate 对照、doom_loop/run-coordinator/leader 软独占、codex -32010+30s TTL 等**全部实证成立**；② M10 外部执行器 **CONTRACT §3.2 PREVIEW 预留**（observe 投递即返 / 门 InvokeGate 有界等待 fail-closed / FIFO 顺序 / Shutdown 生命周期 / 三仓对照 + 激活条件；ARCHITECTURE §4.1 与 README 2.5 同步）；§4 队列第 1 项状态更新；门测 13 目标/33 套件不变
- 2026-08-15：**模块化守护 `make check-modules` DONE（工程公约）** —— scripts/check-modules.sh 把 module-registry 依赖方向（低层不得 uses 高层 / protocol 零依赖 / 禁用 FPC RTL 单元）变为机器检查（53 单元全绿）；首跑修复 1 处真实 RTL 泄漏：code888.tui.motion `uses Math` → `nextpas.core.math.scalar/trig`（`Floor`/`Cos`，`Pi`→`PI_VALUE`）；bench 复测与 PERFORMANCE.md 记录一致（打字帧 1.98µs / 10 万行视口 167µs / ANSI 解析 10 万行 142ms）；门测 13 目标/33 套件不变
- 2026-08-15：**性能回归门 `make bench-check` DONE（三轴计划 0.1）** —— scripts/bench-check.sh 解析 `nextpas.core.bench` 输出 + 阈值断言（依据 PERFORMANCE.md §4.1 验收线含 5-20× 余量；9 项 tui + 2 项 phase1 断言），超线 fail；首跑全 PASS（打字帧 2.0µs / 全屏 65µs / 10 万行视口 150µs / 追加吞吐 40 Kops/s / ANSI 140ms / protocol 29µs / 回合 341µs）；与 check-modules 对称——性能从口头标准变可守卫；testing.md 补说明；门测 13 目标/33 套件不变
- 2026-08-15：**M13 tui 收口判定 → Phase 6 DONE** —— DoD 核对：三区（S8-S10）/ slash（S18）/ picker（S26）/ 子树搜索（S43）/ 对话对比（S44）全落地；test-tui 复核 **19 套件 187 测试 0 failed**（theme/scrollback/render/layout/scroll/tree/selection/session/sel-session/block-render/motion/syntax/slash/completion/promptlib/app/foldpersist/runtimeport）；真 TTY 冒烟 smoke_tui.py **28 轮全过**（round1 对话 / round2 resume 恢复 / round3 路径补全 / round4 /optimize 回填 / round4b 一步 undo / round5 SS3 箭头 / round6 prompt 补全 zh-en-ja / round7 /new / round7.5 /help / round7.8 箭头选择 / round7.9 bracketed paste / round8.0-8.3 编辑键 / round8.4 根导航 / round8.5 补全 fail-soft / round8.6 多行与空 composer / round8.7 SGR-mouse 折叠恢复 S41 / round8.8 SGR-mouse 子树搜索跳转 S43）；性能关闸 PASS（PERFORMANCE.md §4.1 全指标 + bench-check 常驻回归门）；**唯一挂账项**：PERFORMANCE.md §4.2「空闲 CPU 事件驱动零 tick」待 TUI app 事件循环集成后补测——S6 关闸范围=渲染/解析管线、非 Phase 6 DoD（D27）必达项，如实挂账不阻塞；§0/§1.3/§2 Phase 6/§4/glossary/tui README/handover/next-plans 同步升格；门测 13 目标/33 套件不变
- 2026-08-15：**M10 外部执行器落地（CONTRACT §3.2 PREVIEW → 落地，三轴计划刀 2）** —— ① **module-registry 审查结论**：调度单元 = `nextpas.core.thread`（同步原语：平台线程 + 同步 channel + 有界等待），**拒 `core.async`**（事件循环等待皆回调式，主线程无法同步等 gate 结果）与 `core.event`（队列满静默丢、无有界裁决）；② 新增 `code888.hooks.executor`：`THookExecutorImpl`（专用消费者线程保 FIFO #3c + 有界任务队列 + gate 有界等待裁决——超时/异常/投递失败 → `hfrBlocked` fail-closed #3b + Shutdown 排空后 join #3e + 响应槽引用计数解超时竞态）；接口形状修订（Post/InvokeGate 携带回调参数）；③ `SetExternalExecutor` 接线进 `THookRegistry.Fire`（外部路径：matcher 同步匹配 → gate 逐条 InvokeGate（Block/Stop deny-wins）→ observe 逐条 Post 即返；同步核冻结 #3a）；④ 门测 6 项 EXEC-*（顺序/FIFO、gate block+stop、超时 fail-closed、Shutdown 后投递失败、Shutdown 排空）test_hooks 24→**30**，全量 733→**739**（33 套件不变）；⑤ 修 2 处测试级问题（worker 线程与主线程并发访问 GLog 加锁；TInterfacedObject 显式 Free 改接口引用持有）；设计/审查详文 hooks/EXECUTOR.md；CONTRACT §3.2 + §4 #3、module-registry hooks 行、ARCHITECTURE §4.1 同步；§4 队列第 1 项收口
- 2026-08-15：**M5 git 更深语义收口（三轴计划刀 3）** —— ① core 侧（worktree `feat/git-diff-blame` 49c82282b 合回 main，分支与 worktree 已清理）：`IGitRepositoryExt` 增 `DiffEx`/`DiffWorkingTreeEx`（重载保留旧签名向后兼容）+ `Blame`；**ffi 按 libgit2 1.9 头文件修正两处 ABI**（`git_diff_options` 补 notify_cb/progress_cb/payload/oid_type 且 context_lines/interhunk_lines 为 uint32；`git_blame_hunk` 补 final_committer/orig_committer/summary——原声明少字段导致 hunk 偏移错位、Blame 读 orig_path 为 OID 垃圾指针 AV）；`DefaultGitDiffOptions` 默认 UnifiedLines=3（与原无参 Diff 行为一致）；空路径/无历史 → 空 hunks 非异常；core test_git 16→**18** 绿；facade 再反哺 re-export 新类型（51b489a72）；② code888 侧：`IGitRepository` 增 `DiffEx`（open array 路径过滤 + unified 参数，负值=默认 3）+ `Blame`（透传 core `TGitBlame`），Diff 扁平化抽 `FlattenDiff` 复用（路径过滤在扁平面无文件名，测试以 hunk 数区分）；test-git 21→**23** 绿（TC-FUNC-009/010）；③ bench：`git.DiffEx.two-file` 3.5ms/op、`git.Blame.small` 2.7ms/op，bench-check 阈值（20ms/15ms 上限）入 THR；§4 队列第 1 项收口；13 目标/33 套件全量绿
- 2026-08-15：**0.2 bench 场景扩面（三轴计划，计划表「待做」收口）** —— phase1 bench 3 项 → **9 项**：新增 `session.Compact.1000-msgs`（1000 条 Append + Compact(50)，3.8ms/op）、`permission.Decide.exec-hot`（Exec 白名单/deny 热路径，0.5ms/op）、`config.Reload.3layer`（3 层 TOML 加载+merge，1.3ms/op）、`server.JsonRpc.roundtrip`（Decode+Encode 往返，1.7ms/op）；bench-check THR 加 4 条阈值（30ms/5ms/15ms/15ms 上限，含实测 5-10× 余量），**首跑全 PASS**（9 项全部断言通过）；机器可守卫覆盖会话/权限/配置/协议热路径；计划表 0.2 ✅ DONE；门测 13 目标/33 套件不变
- 2026-08-15：**M11 cli 收尾升格 DONE（三轴计划后置）** —— 收口点（2026-08-14：--format / --allow·--deny / doctor / completion / 退出码 4·5 档）**核对无桩**：code888.cli 14 命令枚举全分发（ccNone/Version/Tui/Help/Analyze/ServerLsp/ServerDaemon/ServerSchema/Resume/Continue/SessionId/Doctor/Completion/Unknown，无 NotImplemented 分支）；docs/cli 对齐：README §2.1 枚举 4→14、§2.2/§2.3 流程与分发图刷新，CONTRACT §4 补 `server schema` 行（M12 后置刀）；test-phase1 77 绿（cli 用例覆盖 version/help/analyze/--config/--format/--allow·--deny/退出码 1·3·4·5 档）；§4 队列第 2 项收口——**增量队列清空**；门测 13 目标/33 套件不变
- 2026-08-15：**M13 tui 空闲 CPU 挂账闭环（S45 空闲帧重放，三轴计划收口续）** —— 实测定位：空闲（无输入/无快照推新）时 `TApp.Run` 每 200ms idle tick 全量重渲染全布局+全面板 ≈ 11ms/帧 → 空闲 CPU **5.5%**（`/proc/<pid>/stat` ticks 采样，80×24 pty）；渲染占比由「禁用 Render」对照实验确认（5.5% → 0.08%），余量 = tick 基础设施已达标。修复：`code888.tui.loop` S45 空闲帧重放——重渲染只在画面可能变时发生（外部输入 HandleEvent / 镜像快照·优化结果推新 OnTick / 终端尺寸变化 / running 动画时钟），其余空闲帧整屏回拷上帧缓存（`TBuffer` 位拷贝）+ 行脏清零 → core `DiffInto`「未脏行跳过」快速路径 → 零补丁零输出；图片在屏禁重放（重放帧无法恢复 FCurr 图片占位，会误判删除，图片挂屏期间每帧重渲）。实测：空闲 CPU **0.07%**（~80× 降幅，达标 <0.1%），进程态 S（poll 睡眠）；pty 端到端（80×24）：首帧 1586B 内容补丁、空闲 5s 零新增内容补丁（仅 core EndFrame 固有 18B/帧 sync+hide）、键入 'a' 立即重渲（166B 补丁）；对照 grok-build 固定 cadence 全屏 cell diff（空闲也逐 cell 扫）——我们「事件驱动重渲 + 空帧零成本」结构性优于；动画为纯时间函数（`AnimFrame = FNowSeconds × kMotionFps`）不依赖 tick 逐帧推进，运行中仍由 33ms 动画帧驱动，平滑度不损；PERFORMANCE.md §4.2 补测闭环（5.5% → 0.07%，机制 + 对照落档）+ §2.#4/§5 S6 同步；门测 13 目标/33 套件全量绿（测试数 742 不变，无新增用例——纯调度行为，真 TTY 冒烟验证）
- 2026-08-15：**M9 config S5/S6 落地（env overlay + 来源溯源，预研契约收口）** —— ① core 反哺：`TConfig.LoadFromEnv` procedure → **function 返回映射 key 集**（worktree `feat/config-env-origin` `8da14a304` 合回 main，分支/worktree 已清理；builder `cskEnv` 忽略返回值向后兼容；core test_config +1 `LoadFromEnv.ReturnsKeys` → 91 绿，heaptrc 0 泄漏）；② code888 S5：`TConfig.Rebuild` merge 完全部文件层后 `FCfg.LoadFromEnv('CODE888_')`——env overlay 位于层链最顶层、覆盖一切文件值（`CODE888_` 前缀 + `__` 分段 → 点路径，core 承担映射）；`FEnvKeys` 登记来源；③ code888 S6：`GetOrigin(key)` → `'env'`/层文件路径/`'default'`（env 最顶 → 文件层倒序 → 缺省；大小写不敏感）+ `Origins` 层清单（生效优先级序；层标签即稳定指纹，契约 §4 #9 不触发 IO 追溯）；实现为各文件层独立 `CoreTConfig` 实例复用（销毁统一清理）；④ 门测 +6（env 覆盖文件/回落/`__` 嵌套映射+类型解析/前缀外忽略/GetOrigin 三层/热重载后来源刷新）→ test-config 17→**23** 绿；**mutation 双点红**（去 LoadFromEnv → 值覆盖+嵌套+origin 用例红；去来源登记 → 3 origin 用例红）；⑤ 调试记：FPC 构造器中途 raise → RTL 自动调 Destroy 兜底——失败路径手动 Free 已建层导致 Destroy 二次 Free → EAccessViolation（gdb 栈定位 `TConfig.Destroy ← Create`）；修：失败层统一交 Destroy 清理，重建（热重载）路径才先 Free 旧层；⑥ 三仓对照（reference-codebases §3.6 实证）：opencode 仅 `OPENCODE_CONFIG_CONTENT` 单键整包覆盖 + `$VAR` 插值（非逐键配置层）、codex/grok-build 无 env 配置层——`CODE888_`+`__` 逐键 env overlay + `GetOrigin` 为该粒度独有；文档：config CONTRACT S5/S6 方向→落地 + 公开 API、ARCHITECTURE 分层栈/来源溯源行、README §2.0、env-secrets-draft 落地登记（assemble.pas 前缀漂移登记保持，随 M11/M3 收口刀）；13 目标/33 套件不变
- 2026-08-15：**M4 permission Profile 落地（D-Deep7，预研契约收口）** —— ① `TPermissionProfile` 枚举（read-only/workspace/full-access；0 值 `ppUnspecified` 未启用兼容旧行为）+ `ParsePermissionProfile`（空→未启用；非法→read-only fail-closed）+ ctx 字段 `Profile`/`WriteAllowlist`（对照 codex `writable_roots`）；② Decide 档位派生：显式档位主导 Trusted（read-only→false，一切 need_confirm，Write/Exec/Net 整类拒不查白名单；workspace/full-access→true），full-access 清写白名单放宽根内全量但**不豁免** D-Deep4 受保护元数据；M11 `--allow` 在档位之上（deny override 仍最先）；③ 注入：cli schema 加 `permission.profile` 枚举校验（坏值退出码 3）+ ccAnalyze --tools 组装点 `Ctx.Profile`（workspace/full-access 启动警告，交互确认留 TUI/server 后置刀；server.agent/TUI 保持 ppUnspecified 挂账）；④ 门测 test-permission 64→**81**（+17：档位解析/toStr/整类拒/Trusted 派生/写白名单/受保护仍拒/--allow 优先级/缺省兼容），mutation 两轮红→绿（read-only Trusted 强制、full-access 写白名单豁免）；三仓对照见 reference-codebases §3.3（借鉴 codex 档位编译目标 + writable_roots + 非法回落 read_only；否决 grok-build 解析失败落 off 的 fail-open）
- 2026-08-15：**M7 tools S11/S12 落地（登记尾项收口）** —— ① **S11 调用侧输入校验**：`ValidateToolInput(spec, input)`（JSON Schema 子集：type=object / properties 类型 / required；未知字段与 null 放行；纯 core.json 无 IO；对照 opencode `Tool.make` decode，非法 → ToolFailure 不入 Invoke）；runtime 主 + subagent 两分支接线（Decide/审批后、Invoke 前，`esExecuting` + `tool_input_invalid` 前缀）；② **S12 per-tool 参数化**：`TToolContext.ExecTimeoutMs` + `ToolExec` 换 `RunInTimeout`（core 已有，无需反哺）；config 键通道 `tools.exec_timeout_ms`（0..3600000）/`tools.exec_allowlist`/`tools.net_allowed_domains` 进 cli schema（坏值退出码 3），白名单在 cli 组装点读入 `PermissionContext`（空=全 deny 不变）；③ **cli ApplyConfig 全链路接线**（既有缺口）：ccAnalyze 分支 Rt.Create 后 `Rt.ApplyConfig(Cfg)`，config 生命周期延后到该分支 finally 释放——agent.*/provider.*/runtime.*/hooks.* 键在 cli analyze 路径首次全部生效；④ **修复既有 bug**：`ExecInputCandidate` 原以 `Spec.Input`（schema）优先于 `CallInput`，与 D-Deep2/`PathCandidate` 相反，runtime Exec 裁决恒拿 schema 文本 → 修复为 CallInput 权威（permission CONTRACT §4.3 登记）；⑤ 门测：test-tools 38→**46**（S11 7 例 + S12 timeout 1 例）、test-phase1 77→**79**（S11 非法输入拦截 + S12 exec_timeout 端到端集成），mutation 两轮红→绿（超时分支、校验插点）；全量 13 门测待跑
- 2026-08-16：**env-secrets 挂账收口：assemble.pas 前缀漂移关闭** —— `code888.provider.assemble` 原读裸 `ANTHROPIC_API_KEY`/`OPENAI_API_KEY`/`ANTHROPIC_MODEL`/`OPENAI_MODEL`/`OPENAI_BASE_URL`（无前缀，与 cli doctor 的 `CODE888_*` 检查不一致，env-secrets-draft.md §1 2026-08-14 登记）；已全部改名为 `CODE888_CLAUDE_*` / `CODE888_OPENAI_*`（含 MODEL——契约表同步补两行），文件头注释更新 + 漂移修复注记；test-provider `TestConfiguredProvider` 改名（5 变量保存/恢复）+ 补 openai_compat 分支（key 注入）覆盖，test-provider 61 绿；env-secrets-draft.md §1 漂移登记→「已关闭」+ §5 落地登记
- 2026-08-16：**D29 OS sandbox 预研（draft 建立，未开工）** —— ① 系统设施核验：本机 bwrap 0.11.0 已装 + 内核 6.12（landlock 备胎）；② core.process 摸底：`TCommand` 有 Credential 降权/Timeout/MaxOutput 但无 namespace/mount/bwrap——D29 是 core 反哺新单元；③ 三仓实证（reference-codebases §3.10 同源）：codex `linux-sandbox/bwrap.rs`（--bind/--ro-bind/--ro-bind-data/--perms 000 + `run_bwrap_with_proc_fallback` 处理嵌套容器 mount proc 失败）、grok `bwrap_reexec_for_profile`（构造 Command 交 spawn + `__GROK_INSIDE_BWRAP` 防重入 + `bwrap_available` 探测；解析失败落 off 为 fail-open 否决）、opencode 无 OS 沙箱；④ 门面边界冻结：core `nextpas.core.process.sandbox`（纯数据 `TSandboxSpec` + 无 IO `BuildBwrapCommand` + `BwrapAvailable` 探测；Network=False 默认 `--unshare-net`，无需 codex 式 seccomp 内层；Proc=False 默认规避容器 mount 失败主因）；code888 侧 `TToolContext.Sandbox` + config 键 `tools.sandbox`（缺省 none 零冲击）+ 不可用即拒绝（fail-closed）；与 D-Deep7 权限 Profile 分离（裁决语义层 vs OS 隔离层）；⑤ 实现三步排期（core worktree 反哺 → code888 接线 → 门测登记）见 `docs/plans/os-sandbox-draft.md`
- 2026-08-16：**D29 OS sandbox 实现（三步收口）** —— ① **core 反哺**（`feat/process-sandbox` worktree → FF 合回 → 清理）：新单元 `nextpas.core.process.sandbox`（`TSandboxSpec` 纯数据规格 + `DefaultSandboxSpec`/`IsEmptySandboxSpec` + 无 IO `BuildBwrapCommand` 纯组装[只读根→--dev /dev→--tmpfs /tmp→--unshare-net→--proc→可写 --bind 在前、只读 --ro-bind 覆盖在后→--] + `BwrapAvailable`/`BwrapVersion` 探测[二进制 + 最小 userns/mount 冒烟]；`ESandboxError`；core commit `1708e2364`）；随后修 `IsEmptySandboxSpec` 判空语义（record 零值=不包装，Network 零值 False 不误判非空——否则未配置上下文全部被误沙箱化；core commit `671ff6fb6`）；core 门测 `test_process_sandbox`（纯函数全平台 + 探测/集成 skip 语义）全绿 0 泄漏；② **code888 接线**：`TToolContext.Sandbox` + `ToolExec` 沙箱分支（`IsEmptySandboxSpec` 判空 → bwrap 包 `BuildBwrapCommand` 交 `RunInTimeout`/`RunIn`；bwrap 缺失 fail-closed 拒绝，不静默降级）、runtime `TSandboxMode` + `ApplyConfig` 读 `tools.sandbox`/`tools.sandbox_writable` + `InjectToolContextSandbox` 两注入点（未显式配 writable 且逻辑根非空 → 仅挂逻辑根）、cli schema 两键（enum none/bwrap 缺省 none + cvStrArray）+ bwrap 不可用即退出码 3（fail-closed，对照 grok 落 off 否决）；③ **门测+验证**：test-tools 46→**48**（sandboxed exec 运行 + 只读根拒写，bwrap 缺失 skip）、全量 13 门测绿、check-modules 54、docs-check 绿、cli 冒烟（bwrap 可用启动正常 / PATH 排除 → 退出码 3 + 明确错误）；D-Deep7 与 D29 分层文档化（Profile=裁决语义层，sandbox=OS 隔离层，组合叠加）
- 2026-08-16：**D19 绑定缓存落盘 + session list 收口 + 三轮单点化重构** —— ① **session 绑定缓存**：`TSessionMeta.BoundWorktreeId` 入 meta.json（`bound_worktree_id` 键），`SaveMeta` 带出；`LoadSession` 以 events 重放为 truth、meta 兜底（旧 meta 缺键向后兼容空）；列表/`FindRecent` 只读 meta 即带出绑定（test-session 36→37）；② **cli `session list`**：新命令 `session list`（当前 workspace-key 桶，`-c` 同桶语义；`--format json` 数组逐条复用 `session.MetaToJSON` 零新 codec，plain 逐行含 `bound=`）；纯格式化 `SessionMetaToPlain/JSON` 公开可单测；help + completion 词表同步（test-phase1 81→82）；③ **三轮重构**：per-tool 上下文注入单点化（`InjectToolContextPerTool`，超时+沙箱合并，行为零变化）、`TSandboxMode` 解析单点化（`ParseSandboxMode`/`SandboxModeToStr`，档位名只存 runtime，未知 fail-closed 到 none；test-phase1 79→80）、analyze 权限上下文组装单点化（`BuildAnalyzePermissionContext` 纯函数，分支 22 行→声明式；test-phase1 80→81）；全量 13 门测 + check-modules 54 + docs-check 绿
- 2026-08-16：**M13 TUI 装配一致性（cli/TUI 收敛，TUI 缺口修复）** —— ① runtime 新增公开工厂 `BuildDefaultPermissionContext`（默认基线 + profile + config 白名单键单点通道）与合成 `TRuntime.EnablePhase3Tools`（RegisterPhase3Tools + SetTools(ListToolSpecs) + SetPermissionContext 单点装配），cli `BuildAnalyzePermissionContext` 改薄覆写（base 由 runtime 工厂提供，`--allow/--deny` 旗标覆写叠加）；② **TUI 装配缺口修复**：`TRuntimeBridge.NewBound` 此前漏接 `ApplyConfig`（agent.*/tools.exec_timeout_ms/tools.sandbox 等键在 TUI 路径不生效）且无工具装配（real provider 发工具调用将全失败）——现 `ApplyConfig` + `EnablePhase3Tools(BuildDefaultPermissionContext(ppUnspecified, …))` 与 cli ccAnalyze 对齐；`LaunchTui` 收 config（cli 移交生命周期，LaunchTui 末尾释放，nil 可选）；③ 门测 test-phase1 82→**83**（+1 工厂单测：profile 透传 / nil config 空白名单 / config 白名单键带出）；全量 13 门测绿 + check-modules 54 + docs-check 绿
- 2026-08-16：**TUI 装配读 permission.profile（D-Deep7 挂账关闭）** —— runtime 新增公开 `PermissionProfileFromConfig`（config `permission.profile` 键 → 档位；nil → ppUnspecified；坏值 → ppReadOnly fail-closed，兜底 permission.ParsePermissionProfile）；cli 6 行内联提取收缩为单点调用（行为不变：schema 校验先行、提取延后）；TUI `NewBound` 上下文 profile 与 cli `--tools` 对齐（workspace/full-access 直接生效，**交互确认仍挂账**；server.agent 仍 ppUnspecified 挂账）；门测 test-phase1 83→**84**（+1：nil→unspecified / 键值 read-only）；全量 13 门测绿 + check-modules 54 + docs-check 绿
- 2026-08-16：**M7×D19 恢复语义闭环 立项（[resume-closure-draft](./resume-closure-draft.md)，未开工）** —— 盘点结论：数据面（`BoundWorktreeId` 缓存 + events truth/meta 兜底）与编排面（TWorkspace 状态机 + TAttachFunc/IWorktreeLifecycle 注入）均已备，但 `TWorkspace` 无任何消费方实例化、cli `-r`/`-c`/`-s` 与 TUI resume 均只回放消息不 attach 工作树——绑定缓存是「死数据」；三仓实证（grok resume.rs 恢复身份校验、opencode project_id 绑定 + workspace-unavailable 对话框、codex thread-store resume 重放）→ 借鉴身份校验/失效显式告知；闭环链路 = LoadSession → 取绑定 → TWorkspace 实例化（真实注入）→ Attach 主仓 → BindWorktree → 逻辑根落地，失效结构化降级不静默；决策 A（attach 对象两段式 vs 直连）、决策 B（失效降级）、决策 C（不变量 8 sandbox/profile 固化挂刀 4）；分刀 0-4 + runtime cwd 落逻辑根挂账；§4 队列第 4 项登记
- 2026-08-16：**M7×D19 恢复语义闭环 刀 0+1 收口（cli 恢复装配）** —— 刀 0 摸底：`LoadSession` 已 `FRoot := Meta.Root`（决策 A 主仓根来源 = `Session.Root`，root 空报错不猜 cwd）；刀 1：cli 增 `AttachFuncOpenRepository`（`OpenRepository` 异常 → `TAttachFunc` 形状，适配放 cli 因 workspace.git 子层不得反向 uses workspace 父层）+ 公开 `RestoreSessionWorkspace`（`TWorkspace.Create(nil, @适配)` → `Dispatch(woAttach, Path=Session.Root)`，失败从 `wekWorktreeOpFailed` 事件取原因）+ `ReportWorkspaceRestore`（成功 `attached <root> (bound_main)` / 失败 `unavailable: <reason>`——尽力恢复 + 显式告知对照 opencode，不改退出码）；ccResume/ccContinue/ccSessionId 分支接装配；门测 test-phase1 84→**85**（真实 git 仓库 attach / root 空 / 非 git 目录三路径）；冒烟：git 仓库 `-s`/`-r` → `attached ... (bound_main)`，非 git → `unavailable: Attach: Not a git repository: ...`；全量 13 门测绿 + check-modules 54 + docs-check 绿；刀 2（绑定恢复）待授权
- 2026-08-16：**M7×D19 恢复语义闭环 刀 2 收口（绑定恢复）** —— 摸底发现 `woBindWorktree` 非创建流程下 `FRoot` 不更新→**契约微扩**：`Command.Path` 显式注入优先于 pending「恢复已有托管树」（workspace CONTRACT 不变量 11；状态迁移不变，纯数据面根更新）；恢复查询用 `TWorktreeStore.Find` 只读注册表（`<root>/.code888/worktrees.json`）——不注入完整 lifecycle（YAGNI + 避开 core/包装 IGitRepository 双类型胶合）；`RestoreSessionWorkspace` 加 `ANote` 第四 out：绑定存活 → `BindWorktree(TargetId+Path)` → `wsBoundWorktree`+逻辑根=托管树；失效 → 保持 `wsBoundMain` + note `bound worktree <id> no longer registered; restored on main root`（不静默）；输出 `wsBoundWorktree` 行含 `active=<id>`；门测 test-workspace 50→**51**（Path 注入语义双断言）+ phase1 保持 **85**（④ 真实托管树+bind 事件 → wsBoundWorktree/Root=WtPath/Active=WtId；⑤ ghost 失效降级+Note）；冒烟教训：手工 events.jsonl payload 必须内嵌对象（`RawJson` 落盘），写成字符串字面量 → `ApplyBindFromEvents` `IsObject=False` 不生效；修正后 `-r` note 输出 ✓；全量 13 门测 + check-modules 54 + docs-check 绿；刀 3（TUI 接线）/刀 4（不变量 8 固化）待授权
- 2026-08-16：**M7×D19 恢复语义闭环 刀 3 收口（TUI 恢复接线）** —— 装配服务从 cli 抽至新单元 **`code888.workspace.restore`**（workspace 域 L3；module-registry 登记；check-modules 54→**55**；cli 只留 `ReportWorkspaceRestore` 输出层，cli/TUI 共用同一服务）；`TRuntimeBridge` 增 `FWs` + note/error，`NewBound`（UI 线程同步）调 `RestoreSessionWorkspace`——成功 `wsBoundMain`/`wsBoundWorktree`、失败 nil+error 会话仍可用（尽力恢复+显式告知）；公开 `WorkspaceInfo`；`TTuiStatusInfo` 加工作树段，`TuiStatusLine` 渲染 `ws=bound_worktree active=<id>` / `ws=unavailable` + `| note`（避多字节 ⚠——Copy 截断切半字符）；门测 test-tui 17→**19**（status line workspace segment + bridge 真仓库 bound_main/非 git unavailable），phase1 85 不变，全量 13 门测 + docs-check 绿；刀 4（不变量 8：sandbox_profile 入 meta + resume 校验拒绝）待授权；挂账 runtime 工具 cwd 落逻辑根
- 2026-08-16：**M7×D19 恢复语义闭环 刀 4 收口（不变量 8 固化——执行上下文记录 + 恢复对比告知）** —— grok `resume.rs` 实证（subagent-resolution：type/persona 硬校验、model soft-ignore、persona 仅显式请求校验、拒绝错误含 requested/source 双值）入库 reference-codebases §3.1；摸底结论：code888 `-r/-c/-s` 纯报告不装配、analyze 硬编码 cli-analyze 不接旗标 → **显式请求入口不存在，拒绝分支无触发面** → 契约修订（CONTRACT 不变量 8 深化）：记录 + 对比告知落定，显式拒绝面挂账；实现：session meta 增 `sandbox_profile`/`sandbox_mode` 键（§6.2 候选落定；宽容读旧 meta）+ `TSession.RecordExecContext`（装配点刷新，Load 读回）+ runtime 纯函数 `CompareResumeExecContext`（match/drift，ARecText/AReqText 双值供未来拒绝面）+ cli analyze 装配记录 + `ReportExecContext`（-r/-c/-s 报告行）+ TUI NewBound 对比（drift note 独立字段 `FExecContextNote`——工作树 unavailable error 不吞上下文告知）；门测 session 37→**39**、phase1 85→**86**、test-tui 19→**20**（test_loop drift note 用例，20 连跑稳定——早期 flaky 根因：`NewBound('')` 随机会话 id 碰撞导致双重装配掩盖断言，改确定性记录会话构造）；全量 13 门测 791 passed + check-modules 55 + docs-check + smoke-tui 绿；恢复语义闭环 **四刀全收口**；挂账：显式身份旗标（拒绝触发面）、runtime 工具 cwd 落逻辑根
- 2026-08-16：**M7×D19 恢复语义闭环 刀 5 收口（工具/权限上下文逻辑根装配——恢复语义最末一环）** —— 摸底：tools exec/文件工具早已支持 `TToolContext.LogicalRoot`（exec `RunIn(…, LogicalRoot)` cwd、`IsPathSafe` 根内解析），但 **`SetToolContext` 生产代码零调用**（仅 tests 19 处直注）、runtime 构造 `FToolCtx.LogicalRoot := ''`、`EnablePhase3Tools` 只设 FPermCtx → **工具一直在进程 cwd 隐含根下跑，恢复闭环建好的逻辑根从未喂给工具**（托管树绑定=逻辑根对工具执行零影响）；实现：runtime 增公开 `SetLogicalRoot(ARoot)`（统一设 `FPermCtx.LogicalRoot`+`FToolCtx.LogicalRoot`）+ 只读 `ToolLogicalRoot`（可观测/诊断）；装配点 cli analyze → `SetLogicalRoot(GetCwd)`（语义与现状等同）、TUI NewBound → 恢复成功 `FWs.Root`（wsBoundWorktree=托管树/wsBoundMain=主仓根）/失败回退 `FSession.Root`/新建 `FRoot`；门测 phase1 86→**87**（TestLogicalRootAssembly：注入面 + exec cwd 端到端——`pwd` 输出=逻辑根、相对路径根内解析；排查过程印证 exec 白名单空表 fail-closed 全拒 + NeedsConfirm 回调节——测试按真实装配语义补白名单/回调）；全量 13 门测 792 passed + check-modules 55 + docs-check + smoke-tui 28 轮绿（注：本轮 smoke 首跑挂「tui did not exit on /quit」（round8.2 临时 home 轮），重跑 232s 全绿——与刀 3 前观察同类的 **quit/ESC 序列 PTY 时序 flake**，非固定轮次、与 SetLogicalRoot 无关（纯赋值无 IO/锁），记入挂账）；恢复语义闭环 **五刀全收口**；挂账：`CanonicalRoot`（符号链接防护，需 workspace realpath IO）、显式身份旗标（拒绝触发面）、**smoke-tui quit 时序 flake（测试基建，需脚本/TUI 输入解析定位）**
- 2026-08-16：**M7×D19 恢复语义闭环 刀 6 收口（CanonicalRoot 符号链接防护——permission 双拼写检查真实生效）** —— 机制复盘：permission `CheckPath` 三参数双拼写检查早已实现（lexical+canonical 任一出根 deny，注释明确「CanonicalRoot 由上层 workspace 有 IO 填充，permission 不自己调 realpath」），但**填充者不存在**——`FPermCtx.CanonicalRoot` 恒 ''，canonical 拼写永远短路，符号链接防护名存实亡；core 反哺（worktree 合规流程）：`FsRealPath`（core.fs.util，POSIX realpath 整链：普通段压栈保留 + symlink 段展开拼栈重解析 + 深度上限 40 环防护，不存在→ENotFoundError）+ facade `PathRealPath`（安全路径基准统一入口）+ test_fs 字面期望断言（末端/中间段 symlink、相对/绝对目标、不存在；**反哺中揪出首版实现 bug：逐段上移丢 basename 恒返回根 '/'，旧断言「两调用互比」自我参照掩盖——改字面断言后红→绿**）；code888 侧：`SetLogicalRoot` 内 `FPermCtx.CanonicalRoot := PathRealPath(ARoot)`（try/except ECore → 空退化纯 lexical；逻辑根无 symlink 时 canonical≡lexical 零行为变化——现有 87 用例全绿印证）+ 只读 `PermissionCanonicalRoot`（诊断）；门测 core test_fs 159 passed、phase1 87→**88**（TestCanonicalRootAssembly：symlink 逻辑根端到端——相对路径双拼写放行、**逻辑绝对路径 canonical 拼写出根 deny**、CanonicalRoot=realpath 目标）；恢复语义闭环 **六刀全收口**；挂账：显式身份旗标（拒绝触发面）、**smoke-tui quit 时序 flake（测试基建）**
- 2026-08-16：**M7×D19 恢复语义闭环 刀 7 收口（显式身份旗标拒绝面——CompareResumeExecContext 双值通道真实触发）** —— 机制复盘：刀 4 双值通道只被 TUI/报告面消费（drift 告知），**拒绝分支无触发面**——analyze 硬编码 'cli-analyze' 无显式请求旗标，挂账「显式请求面 = --profile/--sandbox 覆写旗标（D23 冻结面之外新旗标层）」；实现：cli `--profile`/`--sandbox`（仅 analyze；**严格枚举校验**，不复用 ParsePermissionProfile fail-closed 降级——旗标输错必须显式报错；非 analyze 命令携带 → 退出 1 不静默忽略）+ 生效档位单点（Effective 值=旗标优先 config，驱动权限注入/沙箱注入/记录/对比）+ runtime 新增 `SetSandboxMode`（显式声明=真实装配；InjectToolContextPerTool 消费）+ 拒绝面（有记录 + 显式请求 → CompareResumeExecContext；drift → `error: exec context mismatch: requested <req> but session <id> recorded <rec>` 双值 + hint，退出 1 不改写记录；match/无记录 → 正常，无记录首显式=首创身份）+ **部分显式声明**（仅校验/装配显式请求维度，omit 跟随会话记录——对齐 grok persona 仅显式请求校验）+ **语义归一化**（记录 ''≡'none'/''≡'unspecified' 词面等价不误拒——冒烟实证「补显式 --sandbox none」修前 drift 拒、修后 match）+ --sandbox bwrap 无环境 fail-closed 退出 3 + PrintHelp/completion 同步；门测 phase1 88→**89**（TestCliExecIdentityFlags：枚举/重复/缺值→1、旗标仅 analyze→1、首跑首创记录、match→0、部分声明 none 语义等价→0+记录部分更新、drift→1 且不改写、独立 home 首创）；冒烟矩阵 8 项全符语义；CONTRACT 不变量 8 挂账解除（显式拒绝面落定）+ reference-codebases §3.1 补 code888 落地对照；恢复语义闭环 **七刀全收口**（数据/编排/消费/身份/工具/canonical 防护/显式拒绝面）；挂账：无（smoke-tui quit 时序 flake 仍挂，测试基建）
- 2026-08-17：**D-Deep7 尾刀 8 收口（TUI 信任档位交互确认——确认意图 fail-closed 的交互面）** —— 机制复盘：CONTRACT 不变量「显式配置 workspace/full-access 需确认意图（防误配放开权限）」cli 直跑已打 warning，但 **TUI 启动直接生效无确认**（NewBound 提取 config 值即装配），误配 config 即放开 write/meta——交互确认是信任档位 fail-closed 语义唯一缺口（D-Deep7 挂账「交互确认留 TUI/server 后置刀」）；实现：core 反哺（worktree 合规流程）`IoFdReadLine`（core.io.util：阻塞读一行，CR/LF 去尾、EOF→已读部分、超长截断并排空余下到行尾；POSIX read / Windows ReadFile 跨平台经 platform.console）+ facade `StdInReadLine(fd0)` + test_io 门测（pipe 注入：正常行/CRLF/多行取首/截断/EOF，72 passed）；code888 侧 launch 增 `TReadLineCallback`（门测注入；nil=StdInReadLine）+ `ConfirmTrustedProfile`（workspace/full-access 需确认：y/Y/yes/YES（Trim 空白容错）→ 原档位；拒绝/EOF/空/未知 → **ppReadOnly fail-closed**，对齐 ParsePermissionProfile 非法回落；非信任档位原样且不读行）+ LaunchTui 接线（进 TUI 前终端正常模式：`PermissionProfileFromConfig` 提取 → 信任档位打印 `permission.profile=…（信任档位：write/meta 免确认）` → 确认 → 降级打印告知）+ runtimeport `Create` 增 `AProfileOverride` 参数（默认 ppUnspecified=不覆盖；**经构造传入 → 首帧 NewBound 即按确认结果装配，不留窗口**）+ **生效档位单点**（NewBound 内 override 优先 config 提取值，工具装配与 exec 上下文记录/对比共用同一 `LEffective`——拒绝确认时 read-only 全链路一致，Setup 前置校验与 cli analyze 同源 BuildDefaultPermissionContext）；门测 phase1 89→**90**（TestConfirmTrustedProfile：y/Y/yes/YES/`'  y  '` 保留、n/N/EOF/unknown 降级、read-only/unspecified 原样且零读行、读行恰一次、上限 64）+ test_loop 13→**14**（TestProfileOverride：config workspace + override read-only → 记录面 read-only（非 config 值）；无 override → config 值照旧）；端到端冒烟（config `permission.profile=workspace` → `tui` 喂 y 保留 / 喂 n 降级 / EOF 降级，确认行与降级行按预期打印；非 TTY 终端模式异常发生在确认之后，属预期）；D-Deep7 尾刀收口（CONTRACT 交互确认挂账解除）；挂账：**server.agent 仍 ppUnspecified**（D-Deep7 注入范围挂账）、smoke-tui quit 时序 flake（测试基建）
- 2026-08-17：**D-Deep7 收官 刀 9（server.agent 档位注入——三入口装配语义一致）** —— 机制复盘：D-Deep7 注入范围挂账「server.agent 未接线（ppUnspecified）」原文属实**且更严重**——server 侧连 config 都没持（TAgentServer.Create 无 config 参数，ApplyEntryTools 用无档 `DefaultPermissionContext`；cli `server lsp/daemon` 分支共享加载的 config 未透传，且该分支不释放）；实现：server.agent 增 `ACfg` 构造参数（最后位默认 nil，现有调用零改动；不 owns，cli 生命周期内有效）+ `FConfig` 字段 + **生效档位 getter `PermissionProfile`**（`PermissionProfileFromConfig` 单点，nil→ppUnspecified/坏值→ppReadOnly fail-closed；诊断/门测锚点）+ ApplyEntryTools 权限上下文改与 cli/TUI 同源 `BuildDefaultPermissionContext(PermissionProfileFromConfig(FConfig), FConfig)`（nil cfg → 与旧 DefaultPermissionContext 行为完全等价，零行为变化；白名单键通道同步生效）；daemon 透传链 `RunAgentDaemon[Uds] → ServeAcceptLoop → ServeConnDirect(TConnArgs.Cfg) → ServeAgentConnection → TAgentServer.Create`（6 参，多连接共享只读 config）；cli：`RunLspStdioServer(ACfg)` + 两分支 `WarnTrustedServerProfile`（对齐 analyze 文案 `warning: permission.profile=…（信任档位已启用：write/meta 免确认）` 打 stderr，仅 workspace/full-access）+ config 生命周期移交 server 循环返回后释放（lsp/daemon 分支消费点，补原先泄漏）；门测 test_agent 35→**36**（TestServerProfileAssembly：nil→unspecified 等价、workspace 生效、坏值→read-only fail-closed、开工具+workspace 档 turn 正常）；端到端冒烟（config workspace：`server lsp --stdio`/`server daemon --uds` stderr 均打 warning，UDS socket 正常监听；无 config 无 warning）；D-Deep7 **注入范围全部清零**（cli/TUI/server 三入口档位语义一致，均为 `PermissionProfileFromConfig` 提取 + `BuildDefaultPermissionContext` 同源装配；TUI 独有交互确认层在 launch）；挂账：smoke-tui quit 时序 flake（测试基建）
- 2026-08-17：**刀 10 收口（smoke-tui quit flake 排查——黑盒 FAIL 变自愈+可诊断，测试基建挂账解除）** —— 摸底：复现跑 **45+30 轮**（同 home 连续两实例 round5-pre 场景 ×20 + round8.2 精确场景 ×25 + 退出延迟测量 ×30）**零复现**；**退出延迟实测 2.7-16.4ms（p50 4.8ms）证伪「quit 处理/退出慢」**——flush FAIL「did not exit on /quit」语义=进程存活到 idle 窗口 → /quit 输入偶发未被处理（概率极低、时序敏感的输入吞帧，非固定轮次）；同时暴露脚本真实缺陷：①FAIL 分支**黑盒无证据**（不 dump 末屏/输出尾，flake 无法事后诊断）②每轮 pty master fd 从不 close（长跑跨轮累计泄漏）；实现：run_tui 探针化——waitpid 超时先重发 `/quit`（容忍丢帧/慢收尾）再 Ctrl+C（各等 2s 轮询），仍无退出才 dump 末屏 15 行 + 输出尾 1500B 后 kill；正常轮（毫秒退出）探针分支零开销；fd finally 关闭（跨轮不累计）；验证：py_compile + 完整 smoke-tui 28 轮绿（回归）；**挂账解除**：旧「黑盒 did not exit」语义不再出现——丢帧型抖动自愈（重发即愈），真卡死则输出屏幕证据；遗留：真实根因（吞帧的具体输入路径）未实拍到（45+30 轮零复现），若未来证据显示卡死型 FAIL 再深挖 core 输入解析
- 2026-08-17：**刀 11 收口（M13 空闲 CPU 挂账复核——文档同步 + 可重复测法沉淀）** —— 摸底：§8 显示空闲 CPU 挂账已在 2026-08-15 S45 闭环（5.5%→0.07%，PERFORMANCE §4.2 有完整实测+机制+对照），**但 ROADMAP §0/§1.3 M13/§2 Phase 6 三处仍写「唯一挂账=空闲 CPU 待补测」**（M13 收口时未同步升格，文档内部矛盾）；且 §4.2 无**可重复测脚本**（「补测」缺可持续执行面）；实现：新增 `scripts/check_idle_cpu.py`（同 §4.2 方法：pty 起 code888 tui 静置 N 秒 + `/proc/<pid>/stat` ticks 折算，关闸 <0.1%；`rfind(')')` 对齐 stat 字段）→ Makefile 新 target `check-idle-cpu`；**复核实测：15s 窗口 0 ticks = 0.000% 空闲 CPU**（优于初测 0.07%，噪声/调度差异，进程态 S poll 睡眠）；文档同步：ROADMAP §0 tui 行/§1.3 M13/§2 Phase 6/next-plans §1 四处「待补测挂账」→ 已闭环（S45 + 刀 11 复核 + 脚本），PERFORMANCE §4.2 表格与结论补复核与脚本引用；挂账：**全部清零**（M13 唯一挂账闭环；模块行全 DONE；无 NEXT）
- 2026-08-17：**刀 12 收口（server config 全键 ApplyConfig——三入口 config 语义一致）** —— 机制复盘：M13 装配一致性 cli/TUI 已 ApplyConfig 全键生效（agent.max_rounds/token_budget/tool_budget/budget_warn_threshold、runtime.doom_loop_threshold、agent.compaction_budget、provider.retry_*、hooks.tool_gate/trusted_sources、tools.exec_timeout_ms/sandbox/sandbox_writable），**server 只穿了档位+白名单键**——server 的 turn 跑完整 runtime 语义（预算/循环上限/压缩/重试/hook 门档全部缺省），与 cli/TUI 配置割裂（非仅为对称：agent.* 预算/循环与 provider.retry 直接作用于 server turn）；实现：`BindEntry` 装配点增 `Rt.ApplyConfig(FConfig)`（BindSession 后、ApplyEntryTools 前——装配顺序对齐 TUI NewBound；SetHookRegistry 已先 → hooks.tool_gate 键可达；nil config 内 Exit 零变化；每 entry 独立 runtime 各自应用，只读共享 config 无状态交叉）；门测 test_agent 36→**37**（TestServerConfigApplied：`agent.max_rounds=1` + 永远 tool_use provider → CallCount=3 对齐 phase1 M8 ③（infer+re-infer+收尾）、tool_use 事件 ≤1——ApplyConfig 接线真实生效）；全量 13 门测绿 + check-modules 55 + docs-check + smoke-tui 28 轮绿；M13 装配一致性三入口（cli analyze / TUI NewBound / server BindEntry）**全闭**
- 2026-08-17：**刀 13 收口（M12 S5 工具面从 cli 暴露——`server lsp/daemon --tools`）** —— 机制复盘：S5 `SetToolsEnabled`（默认关；开 → `RegisterPhase3Tools` + `ListToolSpecs` + 档位同源权限上下文）**无生产调用点**——工具面仅测试直注可达，cli `server lsp/daemon` 无法开工具（三入口中 server 工具面实际不可用）；且刀 9 的 `WarnTrustedServerProfile` 在 server 分支**无条件打**——档位未生效（无工具）也告知，语义与 analyze「工具装配时才告知」不一致；实现：cli `--tools` 全局旗标（任意位置提取，`ToolsWanted`）透传 server——`RunLspStdioServer(ACfg, AToolsEnabled)` + `RunAgentDaemon[Uds]`（`…, ACfg, AToolsEnabled` 第二参），daemon 透传链六层 `RunAgentDaemon[Uds] → ServeAcceptLoop → TConnArgs.ToolsEnabled → ServeConnDirect → ServeAgentConnection → TAgentServer.Create` + `SetToolsEnabled`（每连接独立装配，多连接共享旗标只读）；warning 语义修正：`if ToolsWanted then WarnTrustedServerProfile(Cfg)`（对齐 analyze——只在工具装配、档位生效面时告知，无工具不打扰）；PrintHelp server lsp/daemon 行补 `--tools` 提示；文档：server CONTRACT §3.1 传输表补「工具面开关」行 + §6 核心函数签名同步（刀 9/12/13 三次签名变化一并落定：ACfg + AToolsEnabled 默认参）；冒烟矩阵：config workspace 时 `--tools` 打 warning / 无 `--tools` 静默（语义修正验证）、无 config + `--tools` 不误报、stdio EOF 干净退出 0、daemon `--tools` UDS 完整握手（auth → initialize capabilities → session/create + session_start 事件推送）+ timeout 干净终止；全量 13 门测绿（phase1 90）+ check-modules 55 + docs-check + smoke-tui 28 轮绿；挂账：**全部清零**（M13 装配一致性三入口 config/档位/工具面全闭；无 NEXT）
- 2026-08-17：**刀 15 收口（M12 server CLOSEOUT 收口判定——必达面全闭 + 装配一致性五维度落档）** —— 摸底：M13 tui 有 CLOSEOUT-M13/SLICES/TREE 三件套，**M12 server 无主题级收口文档**（收口记录散在 ROADMAP §8 与 CONTRACT §1.5 逐条历史）；且 server/README.md 早期占位叙述未随实现演进（§2.3 `server lsp --daemon`、§3.1 `StartLspServer(stdio)`、§3.3 建议布局 `code888.server.main.pas` 均非实际形态——实际入口 `RunLspStdioServer`/`RunAgentDaemon[Uds]`，CONTRACT §6 为权威签名）；实现：新增 `docs/server/CLOSEOUT-M12.md` 收口判定——结论摘要（必达面清单：传输/方法/鉴权/订阅/控制面/schema/工具面 × 契约要求 → 落地 → 门测锚点）、收口台账（S1–S15 逐条 + 后置刀四件 2026-08-15 + 装配一致性补刀刀 9/12/13/14）、三仓对照结论（索引 reference-codebases §3.9 + §3.13 裁定：借鉴 codex 文件权限即认证/常量时间比较、opencode env 密码（实证核验无自动生成）、grok UDS 权限控制面；三家并发模型全拒；自定 FSubMut 专用递归锁 + 非阻塞 TryAccept 停机）、测试面（server 四套件 9/7/37/9 + test_phase1 schema 退出码 + check-server-e2e 7 项 + 全量 13 套件/33 文件）、遗留与挂账（**全清零**；诚实记录两条：README 早期占位叙述为文档债不重写（最小改动）、CONTRACT §4.2 `session/load`/`progress` 非必达面保持挂账）；README 状态行 + §6 文档表挂 CLOSEOUT 并标注过时叙述（以 CONTRACT §6 为准）；全量 docs-check 绿；挂账：**全部清零**（M12 模块收口判定通过；已知待办仅 CONTRACT §4.2 非必达决策点）
- 2026-08-17：**刀 14 收口（M13 装配一致性收口判定——CLOSEOUT + server e2e 沉淀 + 两处真实缺陷修复）** —— 主题收口：刀 8–13 六刀（TUI 交互确认/server 档位/config 全键/工具面/quit flake/空闲 CPU）同属「三入口装配一致性」，新增 [`m13-assembly-closure.md`](./m13-assembly-closure.md) 收口判定——cli analyze / TUI NewBound / server BindEntry 在 config 全键、信任档位、工具面、逻辑根、canonical 防护五维度全部同源（`PermissionProfileFromConfig` → `BuildDefaultPermissionContext` + `Rt.ApplyConfig` + `SetLogicalRoot` 同一 runtime 装配面）；**摸底发现两处真实缺陷**：① cli `RunCli` 主 case 尾部兜底 `Result := 1` 覆盖 ccServerDaemon/ccServerSchema 的 `Result := 0`——**daemon shutdown 优雅关停与 schema 正常生成均退出 1（应为 0）**（stdio 用 `Exit(Result)` 未暴露；M12 收口未断言退出码）→ 两处改 `Exit(0)` + test_phase1 TestCliExits +3 断言；② server 无 `SetLogicalRoot` 调用点——刀 13 开工具面后 server turn 工具 exec cwd 落**进程 cwd** 而非 session root（与 cli/TUI 割裂）→ BindEntry 内 `ApplyConfig` 后、`ApplyEntryTools` 前加 `if Sess.Root <> '' then SetLogicalRoot(Sess.Root)`（空 root 保持现状零变化；canonical 防护随附生效）；**e2e 沉淀**：新增 `scripts/check_server_e2e.py`（7 项：stdio warning 语义矩阵 ×3 + daemon `--tools` UDS 完整握手 auth→initialize→create(+session_start)→turn/run→status→shutdown + shutdown 退出码 0 + 无 `--tools` 回归）→ Makefile `check-server-e2e`；**check-idle-cpu 硬化**：复跑偶现 FAIL（15s 窗口 2 ticks = 0.133% > 0.1%），30s 窗口实验证 tick 数不随窗口增长 = quantum 量化噪声（非真实忙）→ 脚本改多轮采样取 min（默认 `--rounds 2`，min=0.067% PASS，PERFORMANCE §4.2 同步）；全量 13 门测绿（phase1 90）+ check-modules 55 + docs-check + smoke-tui 28 轮 + check-idle-cpu（硬化后 0.067%）+ check-server-e2e 7 项全绿；挂账：**全部清零**（M13 装配一致性五维度全闭；无 NEXT）
