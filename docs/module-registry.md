# code888 模块注册表（Phase 0）

> **公理**：底层能力只来自 `nextpas.core.*`；本表登记 code888 模块之间 + **已批准的 core facade**。  
> 细节：[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

## 1. 模块列表

| 模块 | 层级 | 允许依赖（code888 + core） | Truth | 备注 |
|------|------|---------------------------|-------|------|
| `protocol` | L2 | **nextpas.core** 基础类型 only（如 json 表示）；**禁止**依赖其它 code888 agent 模块 | source-contract | 纯数据 |
| `runtime` | L2 | protocol, session, workspace（及经其的 tools/permission/provider **接口**）；**core.fs + core.git + core.process.sandbox + core.agent.resilience**（M7×D19 变更随迁：capture/apply 经 IGitRepositoryExt，复用 workspace/git 原语）+ **core.thread.intf**（per-tool 取消令牌注入工具上下文，B65）+ **core.sync**（steer 中断盒/jobs 注册表/subagent 团队锁，Wave 2）＋ K9 单写者协调器（runtime.coord 纯逻辑，零 session/server 依赖） | focused-runtime | 持有 Session（D21） |
| `runtime/workflow` | L3 | protocol, version（护栏单源）, `runtime.jobs/subagent` 接口（装配只读，D32 journal 认领）, session（落轨经调用方 `AppendEvent`，本单元不直持）; **core.json + core.text.conv + core.sync + core.checksum.fnv64**（journal hash/validate/锁；落轨载荷经 JsonBuilder，不拼串） | focused-runtime | K11 编排域；默认关；确定性数据驱动（拒脚本 DSL，见 runtime/workflow-script-ruling.md）；超 800 行才拆 host/journal/run |
| `session` | L2 | protocol；落盘 **core.fs + core.json** + **core.git（WorkdirPatchText/ApplyPatch/CheckoutPaths，K97-K101 随迁）** + **core.sync + core.platform.env**；**编译上不 depends runtime 实现**（由 runtime 持有/调用）；**K6.3 外置索引 `session.index`（真源不动派生缓存，域内聚）+ K6.10 活跃注册 `session.presence`（同域内聚，server.presence 只读其三字段投影）+ K6 事件相位冻结（session.phase 10 值冻结，K8/K17 消费单源）+ R3 L1a cursor 索引面（NEXT：`events.jsonl` 只读索引，append-only 不变，见 R3 plan L1a）** | source-contract | D19 |
| `workspace` | L2 | protocol, **core.path** + **hooks（Fire htWorkspaceEvent）**; workspace/git\|worktree\|permission | source-contract | 编排层纯逻辑；IO 经 IWorktreeLifecycle/TAttachFunc 注入；hooks 为事件扇出（workspace→hooks 单向）；父门面 `code888.workspace` 320行薄转发豁免（B113类推：类型+枚举+inline转发零逻辑；外部5 CLI经门面、内部2子域经门面、新代码直用子域无旁路；`make test-workspace`绿零回归） |
| `workspace/git` | L3 | **core.git + git.base（类型）+ git.libgit2（仅 factory 注册）**；零其它 code888 依赖 | source-contract | D11；+ 只读发现面 `GitDiscoverRepository/GitIsRepository`（tui 状态条经此查身份） |
| `workspace/worktree` | L3 | **core.git**, workspace 门面；**core.process**（L2 patch / 三方合并 / copy materializer / remove 兜底的 git CLI 主路径，D11「CLI 仅 core 内 fallback」在 worktree 的登记例外） | source-contract | D26 |
| `workspace/restore` | L3 | session（绑定/逻辑根只读）, workspace, workspace/git（OpenRepository 适配）, workspace/worktree.store（注册表只读） | source-contract | M7×D19 恢复语义闭环：会话 → 工作树恢复装配（cli/TUI 共用；2026-08-16） |
| `workspace/permission` | L3 | protocol（PermissionClass）, **core.json**（纯解析，无 IO） | focused-runtime | 无 IO |
| `tools` | L2 | protocol, workspace；Fetch 等 **实现内 core.http（收敛点：仅 `code888.tools.fetch` 唯一单元，K3 落地）**；**exec 取消经 core.async.cancellation（令牌桥直达 TChild Kill）+ core.thread.intf（TToolContext.Cancel，B65）**；检索经 **core.fs.glob**（FsGlob/GlobMatch 委托，禁第二套 glob）；**LSP stdio 服务器启停经 core.process**（刀 11）；**skill 双源发现经 core.fs/path + core.platform.env**（项目优先全局，刀 15）+ **K6.5 Agent 可移植定义（tools.skill：TAgentDef 解析 + checksum 缓存）+ K6.1 MCP 最小面（tools.mcp，wire 后继）+ K6.2 记忆闭环（tools.memory，默认关）+ K6.9 生成网关（tools.media，fail-closed）+ K4.5 模糊检索（tools.fuzzy）与 graph 接口（tools.graph 空实现）+ K8 工具运行时契约最小面（tools.k8 纯叶，见 tools/CONTRACT §14）** | focused-runtime | D25 |
| `hooks` | L2 | protocol, **session（THookContext.Session 只读引用，M10 S2）** + **config（来源/信任键，M10 S5）**；**core.thread（外部执行器调度单元，M10 §3.2）+ core.time（10ms 固定窗口限流）** | focused-runtime | 不可阻塞；外部执行器已过本表审查（调度单元=core.thread 同步原语，见 [hooks/EXECUTOR.md](./hooks/EXECUTOR.md)） |
| `config` | L2 | protocol 约定无代码依赖；**core.config + config.watcher + regex/text.conv + ed25519 + fs/path + errors**（C20 同步：uses 实测，D9：`EConfigError=class(ECore)` + `on E: Exception` 经 `nextpas.core.errors` 重导出） | focused-runtime | D9 |
| `provider` | L2 | protocol；**core.http + core.json**（实现内；`provider.assemble` 允许 `http.impl.h1.client` 作传输工厂装配，不做协议逻辑）；**core.agent.base**（R1 值词汇桥 `provider.coremapping`：finish/usage/error 纯映射，不做协议逻辑）+ **core.agent.client.openai.decode**（R3 openai 非流成功体委托：`DecodeOpenAIResponse` 单一真相源，经桥转 delta；error 信封/失败形不变）+ **core.agent.client.anthropic.decode**（R3a anthropic 非流成功体委托：`DecodeAnthropicResponse` 单一真相源，用量沿 opencode 家系口径）+ **core.agent.client.openai.responses.decode**（R3b responses 非流成功体委托：`DecodeResponsesResponse` 单一真相源，用量明细桥覆盖）+ **core.agent.client.openai.responses.encode**（R3c responses 出站委托：`EncodeResponsesRequest` 单一真相源，域模型经 `provider.reqmapping` 纯翻译；`stop`/penalties 不上送、system 进 `instructions`）+ **core.agent.client.openai.encode**（R3d chat 出站委托：`EncodeOpenAIRequest` 单一真相源，`MapChatMessages`/`NewChatCoreRequest` 翻译；penalties 直赋一等字段 `FrequencyPenalty`/`PresencePenalty`（哨兵+有限双门控）、thinking 回显保留）+ **core.agent.client.anthropic.encode**（R3e anthropic 出站委托：`EncodeAnthropicRequest` 单一真相源，`MapAnthropicMessages`/`NewAnthropicCoreRequest` 翻译；top_k 直赋一等字段 `TopK`）+ **core.agent.intf/errors/fold/fallback**（R4 门面桥 `provider.agentbridge`：TLLMProvider→IAgentProvider 薄封装，经 core fallback 兑现切换；`ILLMProviderOpts` 能力面三真适配器声明）；**K3.3 采样策略与估算单源（`provider.sampling`，同模块内聚；`EstimateMessageTokens` vs 计费 `WeightedTokens/Deduct` 分名）**；**自写协议适配，无厂商 SDK**（openai_compat / anthropic_messages / openai_responses） | source-contract | D18/D22/D28 |
| `tui` | L2 | **core.tui**（建议 ext/full）；runtime **命令/快照面 only** + `runtime.retry` 纯函数（倒计时单源，K2.4b） + `session` 只读 + `workspace.restore` 只读恢复 + `workspace/git` 发现包装；装配点 `fs/path` 只读（cwd/home/项目根输入）+ **`core.checksum.fnv64`**（选区/图片指纹/投影输入指纹，见 bridge §4）+ **core.git**（review 恢复：经 workspace/git 包装取仓 + ApplyPatch reverse，刀 13）+ **core.text.conv**（review/keybinds 纯函数）+ **mermaid 六簇内聚**（K4.1：`tui.mermaid` 门面 + model/graph/canvas/layout/draw/render，依赖链 model ← graph/canvas ← layout ← draw ← render ← 门面，无环；`core.text.conv/width`）+ K4 三审批视图模型（view.permission/plan/question 薄模型，渲染走 confirm）+ K16a 20 单元裁决（见 tui/view-ruling.md）+ **M-memo 备忘录（`memo` codec 纯面：`core.json/builder/value + fs.path + checksum.fnv64 + text.conv/utf8 + tui.event + version`；`memostore` 落盘桥：`+ core.fs + bytes.ops + text.conv + errors/exception`；`session.memoctl` 组合面：`+ core.tui.base/buffer/style + text.utf8 + time`，落盘只经 memostore；`runtimeport` 零改）** | source-contract | D27 |
| `cli` | L1 | runtime, tools, server（分发）+ provider.assemble/routing（analyze 命名装配 + small 路路由，P2 刀 12）+ workspace.permission（M11 上下文装配 + rules 审计导出，P2 刀 1）；**core.process**（argv/沙箱）+ **core.fs/path/console**（config 发现只读 + 文本输出） | focused-runtime | D22/D23 |
| `server` | L2 | protocol, runtime（本机唯一常驻引擎 `codeServer888`：池化多实例执行 turn；可选 `codehub888` 出站，`hub.enabled` 默认关，见 `docs/plans/codeServer888.md` §5）；传输可用 **core** json/process/net + **core.platform.io / core.platform.io.base**（C2 accept 就绪：`platform_poller_*` readiness；`check-modules.sh` 中 `platform.io` 默认允许）能力 + **core.http inbound only**（M14 R1：`http.base/intf/server/router/sse` + `http.middleware.healthcheck`；M14 R2：`+ http.websocket`（阻塞 `UpgradeWebSocket` 先行）+ `http.static`（`ServeVfs` 同端口 `/ui`）+ `vfs.embedded/os`（prod 编入/dev 切行），经 `NewHttpServer/NewRouter` 装配；禁 `http.impl.*`/`http.ext.*` 直链，禁出站 client，禁 QUIC-UDP 直连；出站仅 `server.relay.dial` 经 `ConnectWebSocket` facade，`hub.enabled=true` 才建常驻）；工具面仅 `--tools` 装配；tokenSummary 紧凑串经 `shared.tokens.FormatTokensCompact` 单源（阈值走 version D1-D4，`test_superset`+tree 边界钉住；server/tui→shared 外→内）；**K5b 文档存储 facet `code888.server.agent.documents`（锁经回调供给，同模块内聚）+ K6.6 诊断（`server.diag`，崩溃转储 + 快照清单；otel 不做）＋ K17 类型化通知（五值冻结＋Send 五面锁步）+ K6.7 类型化客户端（`server.client`，经 server.rpc 单源编解码）+ K6.10 受限发现（`server.presence`，三字段 + 数量/标题帽，同层读 session 域）+ R3 resume/relay facade（路由键 `(tenant,sessionId)` + `isReplay` 去重 + 三分码，见 R3 plan L1b/L2；出站第一跳 `server.relay.dial` 已实现：只经 `ConnectWebSocket` facade，不直链 `http.impl.*`，回环 serve 走 `THttpServer` 全栈）** | source-contract | D24 |
| `version` | L2（底座） | **无 code888 依赖、无 core 依赖**（纯常量单源；区间/留白/patch 帽/布局/主题 等 100+ 常量，锚 ROADMAP §2；guard `layer()`=1，被所有外层依赖，裁决见 [`plans/layer-mapping.md`](./plans/layer-mapping.md) §4） | source-contract | 目标常量单源；四件套与门测已补齐（2026-09-11，`make test-version` 12/12）；禁止 IO；改值先改 pin（见 version CONTRACT §5） |
| `shared/tokens` | L2（底座） | protocol，version（阈值 D1-D4）；**core.text.conv**（纯串）；**无 IO、无其它 code888 依赖**（guard `layer()`=1；tui.tree/server.superset 唯一消费方，外→内） | source-contract | 二职责（G15 文档面：①紧凑串 `FormatTokensCompact` half-up/K/M/B/T/S42 口径，阈值走 version；superset 直调、tui.tree 薄包装直调（中间层 tree.tokens 已删，tree 包装 deprecated 一轮 REMOVAL_IN 0.2.0），无本地副本，门测 `test_superset`+tree 等价覆盖；②取消等待 `RetryWait`+kSSEWaitGranMs/kSSEErrSettleMs 契约单源，供 provider 重试泵/feeder）；代码拆分（紧凑串 vs 等待面分单元）另立 shared 刀经 bridge 登记，本刀不动 shared 代码 |
| `shared/jsonscalar` | L2（底座） | protocol（`TJsonValue` 中性类型）；**core.json/json.value/json.types**（值面）；**无 IO、无其它 code888 依赖**（guard `layer()`=1；tools.*/permission 唯一消费方，外→内；K2.1） | source-contract | JSON 标量单源（`JsonScalarStr/Int/Bool` + 文本入口 `TryJsonScalarStr`；调用方旧名保留一行转发，门测 `test-tools`+`test-permission` 等价覆盖） |
| `promptlib` | L1 | **core.text.utf8**（UTF-8 语言检测）+ `tools.skill`（TSkillMeta 中性类型，Wave 4 刀 15 纯函数快照注入，无 IO）；**禁止**依赖 `tui.*`（TCompletionEntry/csPrompt 映射由 tui 侧消费本模块中性候选，方向为 tui→promptlib；guard `layer()`=4 表层，裁决见 [`plans/layer-mapping.md`](./plans/layer-mapping.md) §3） | source-contract | 纯函数内置提示词库；四件套与门测已补齐（2026-09-11，`make test-promptlib-contract` 6/6；消费侧 `test_promptlib` 另在 tui）；附带补齐 6 词条 keywords 至规范下限 |
| `workspace/worktree.store` | L3 | **core.fs + core.json + core.time.cpu**（WriteAtomic/ReadFileText + JsonBuilder/Parse + GetTickCount64）+ core.text/core.exception 内部 | source-contract | S4 注册表持久化；.code888/worktrees.json/.log/.meta.json 原子化与跨进程锁；IWorktreeRegistry 管理面；四件套与门测已补齐（2026-09-11，`make test-worktree-store` 5/5；集成 `test_worktree` 53 条目保留） |
| `workspace/worktree.util` | L3 | **core.fs + core.os.env + core.process + core.platform.random + core.math.random**（ReadDir/Readlink/TryLookPath + OS 熵播种 + TRandomGen；禁自研 RNG/熵源） | source-contract | 纯工具函数（P7 拆分）；RandomHex8/ScanProcCwds/IsWorktreePathInCwds/ResolveToolPath，无状态；四件套与门测已补齐（2026-09-11，`make test-worktree-util` 5/5）；空扫描转 False 熔断（core readlink 取 `/proc` 长度恒 0，见 CONTRACT §4，反哺候选） |

**脚注**

- 凡 **IO / 网络 / 终端 / git / 配置解析**：一律 `nextpas.core.*`，禁止旁路。  
- **libgit2 / 平台 HTTP / raw termios 主路径**：只存在于 core 内部，code888 不直链。  
- codex / opencode / grok-build：**不**出现在本表（设计对照见 [`reference-codebases.md`](./reference-codebases.md)，非依赖）。
- 本表层级编号（L1 表层 → L2 域层 → L3 子域）与 `scripts/check-modules.sh` 内 `layer()` 数字（0 protocol → 4 表层）编号相反、方向一致（均为朝内）；权威映射与 promptlib/version/shared 裁决见 [`plans/layer-mapping.md`](./plans/layer-mapping.md)；编号换算单源为 [`plans/layer-mapping.md`](./plans/layer-mapping.md) §1（换算式与成员表，本表只注 L1/L2/L3 不重定义）；MID 先后横切规则见 [`architecture/overview.md`](./architecture/overview.md) §1；行为判定以脚本 exit code 为准；`layer()` 函数变更留 physical-guard-decision 任务；RTL 豁免以脚本 `RTL_EXEMPT` 为准，清单与审批见 [`plans/layer-mapping.md`](./plans/layer-mapping.md) §7，计时基线见 §8。
- 门禁为准（K5.4）：`make test` 已聚合 `check-modules + check-duplication + docs-check`（任一红即停）；物理目录拆分不在本 Plan 内（双模过渡：平铺真源 + 目标布局登记，见 [`plans/physical-isolation-decision.md`](./plans/physical-isolation-decision.md)）。

## 2. 核心不变量

1. `nextpas.core` **不得** depends `code888.*`  
2. code888 **不得**再实现第二套 http/git/tui/toml  
3. 通用缺口 → **反哺 core**（bridge §5–§6）  
4. 模块间依赖只朝内（Surfaces → Runtime → … → Protocol → core）  

## 3. 开发契约

- **按模块开发**：一次主攻本表一行；实现序见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §1.3  
- 改模块前读 CONTRACT + 本表 + bridge  
- 新增对 core 的 `uses`：先改本表与 bridge §4  
- Provider 协议适配器登记见 [`plans/vendor-protocols.md`](./plans/vendor-protocols.md)  
- 模块门测：`tests/<module>/` + focused-gate 子集；通过后再升 truth / 接下一部  

---

本表与 bridge 冲突时以 **§0 公理 + bridge** 为准并回写本表。
