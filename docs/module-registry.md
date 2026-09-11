# code888 模块注册表（Phase 0）

> **公理**：底层能力只来自 `nextpas.core.*`；本表登记 code888 模块之间 + **已批准的 core facade**。  
> 细节：[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

## 1. 模块列表

| 模块 | 层级 | 允许依赖（code888 + core） | Truth | 备注 |
|------|------|---------------------------|-------|------|
| `protocol` | L2 | **nextpas.core** 基础类型 only（如 json 表示）；**禁止**依赖其它 code888 agent 模块 | source-contract | 纯数据 |
| `runtime` | L2 | protocol, session, workspace（及经其的 tools/permission/provider **接口**）；**core.fs + core.git + core.process.sandbox + core.agent.resilience**（M7×D19 变更随迁：capture/apply 经 IGitRepositoryExt，复用 workspace/git 原语）+ **core.thread.intf**（per-tool 取消令牌注入工具上下文，B65） | focused-runtime | 持有 Session（D21） |
| `session` | L2 | protocol；落盘 **core.fs + core.json** + **core.git（WorkdirPatchText/ApplyPatch/CheckoutPaths，K97-K101 随迁）** + **core.sync + core.platform.env**；**编译上不 depends runtime 实现**（由 runtime 持有/调用） | source-contract | D19 |
| `workspace` | L2 | protocol, **core.path** + **hooks（Fire htWorkspaceEvent）**; workspace/git\|worktree\|permission | source-contract | 编排层纯逻辑；IO 经 IWorktreeLifecycle/TAttachFunc 注入；hooks 为事件扇出（workspace→hooks 单向） |
| `workspace/git` | L3 | **core.git + git.base（类型）+ git.libgit2（仅 factory 注册）**；零其它 code888 依赖 | source-contract | D11；+ 只读发现面 `GitDiscoverRepository/GitIsRepository`（tui 状态条经此查身份） |
| `workspace/worktree` | L3 | **core.git**, workspace 门面；**core.process**（L2 patch / 三方合并 / copy materializer / remove 兜底的 git CLI 主路径，D11「CLI 仅 core 内 fallback」在 worktree 的登记例外） | source-contract | D26 |
| `workspace/restore` | L3 | session（绑定/逻辑根只读）, workspace, workspace/git（OpenRepository 适配）, workspace/worktree.store（注册表只读） | source-contract | M7×D19 恢复语义闭环：会话 → 工作树恢复装配（cli/TUI 共用；2026-08-16） |
| `workspace/permission` | L3 | protocol（PermissionClass）, **core.json**（纯解析，无 IO） | focused-runtime | 无 IO |
| `tools` | L2 | protocol, workspace；Fetch 等 **实现内 core.http**；**exec 取消经 core.async.cancellation（令牌桥直达 TChild Kill）+ core.thread.intf（TToolContext.Cancel，B65）** | focused-runtime | D25 |
| `hooks` | L2 | protocol, **session（THookContext.Session 只读引用，M10 S2）** + **config（来源/信任键，M10 S5）**；**core.thread（外部执行器调度单元，M10 §3.2）+ core.time（10ms 固定窗口限流）** | focused-runtime | 不可阻塞；外部执行器已过本表审查（调度单元=core.thread 同步原语，见 [hooks/EXECUTOR.md](./hooks/EXECUTOR.md)） |
| `config` | L2 | protocol 约定；**core.toml**（+ core.fs.watch） | focused-runtime | D9 |
| `provider` | L2 | protocol；**core.http + core.json**（实现内；`provider.assemble` 允许 `http.impl.h1.client` 作传输工厂装配，不做协议逻辑）；**core.agent.base**（R1 值词汇桥 `provider.coremapping`：finish/usage/error 纯映射，不做协议逻辑）+ **core.agent.client.openai.decode**（R3 openai 非流成功体委托：`DecodeOpenAIResponse` 单一真相源，经桥转 delta；error 信封/失败形不变）+ **core.agent.client.anthropic.decode**（R3a anthropic 非流成功体委托：`DecodeAnthropicResponse` 单一真相源，用量沿 opencode 家系口径）+ **core.agent.client.openai.responses.decode**（R3b responses 非流成功体委托：`DecodeResponsesResponse` 单一真相源，用量明细桥覆盖）+ **core.agent.client.openai.responses.encode**（R3c responses 出站委托：`EncodeResponsesRequest` 单一真相源，域模型经 `provider.reqmapping` 纯翻译；`stop`/penalties 不上送、system 进 `instructions`）+ **core.agent.client.openai.encode**（R3d chat 出站委托：`EncodeOpenAIRequest` 单一真相源，`MapChatMessages`/`NewChatCoreRequest` 翻译；penalties 经 `reqmapping.InjectPenaltyExtra` 走 `ExtraJson` 逃生舱透传（core 精简后无一等字段）、thinking 回显保留）+ **core.agent.client.anthropic.encode**（R3e anthropic 出站委托：`EncodeAnthropicRequest` 单一真相源，`MapAnthropicMessages`/`NewAnthropicCoreRequest` 翻译；top_k 经 `reqmapping.InjectTopKExtra` 走 `ExtraJson` 逃生舱透传）+ **core.agent.intf/errors/fold/fallback**（R4 门面桥 `provider.agentbridge`：TLLMProvider→IAgentProvider 薄封装，经 core fallback 兑现切换；`ILLMProviderOpts` 能力面三真适配器声明）；**自写协议适配，无厂商 SDK**（openai_compat / anthropic_messages / openai_responses） | source-contract | D18/D22/D28 |
| `tui` | L2 | **core.tui**（建议 ext/full）；runtime **命令/快照面 only** + `session` 只读 + `workspace.restore` 只读恢复 + `workspace/git` 发现包装；装配点 `fs/path` 只读（cwd/home/项目根输入）+ **`core.checksum.fnv64`**（选区/图片指纹/投影输入指纹，见 bridge §4） | source-contract | D27 |
| `cli` | L1 | runtime, tools, server（分发）；**core.process**（argv/沙箱）+ **core.fs/path/console**（config 发现只读 + 文本输出） | focused-runtime | D22/D23 |
| `server` | L2 | protocol, runtime（池化多实例执行 turn）；传输可用 **core** json/process/net 能力；工具面仅 `--tools` 装配；tokenSummary 紧凑串为 superset 本地纯函数（与 tui.tree `FormatTokensCompact` 同语义，`test_superset` 边界钉住；无跨层边） | source-contract | D24 |
| `version` | L2 | **无 code888 依赖、无 core 依赖**（纯常量单源；区间/留白/patch 帽/布局/主题 等 100+ 常量，锚 ROADMAP §2） | 待定（四件套缺失） | 目标常量单源；已被 cli/runtime/hooks/tui/server/provider/tools 等钳制/缺省值复用（2026-08-30 单源化，既有 pin 暂存，禁止新增依赖方）；禁止 IO；四件套补齐并门测绿前不作契约权威、不升格 |
| `promptlib` | L2 | **core.text.utf8**（UTF-8 语言检测）only；**禁止**依赖 `tui.complete`（TCompletionEntry/csPrompt 映射由 tui 侧消费本模块中性候选，方向为 tui→promptlib） | 待定（四件套缺失） | 目标纯函数内置提示词库；TuiPromptLangOf/Candidates/Library，无 IO；双向前缀/子串匹配，前缀优先；已被 `tui.complete` 单向消费（既有 pin 暂存，禁止新增依赖方）；四件套补齐并门测绿前不作契约权威、不升格 |
| `workspace/worktree.store` | L3 | **core.fs + core.json + core.time.cpu**（WriteAtomic/ReadFileText + JsonBuilder/Parse + GetTickCount64）+ core.text/core.exception 内部 | 待定（四件套缺失） | 目标 S4 注册表持久化；.code888/worktrees.json/.log/.meta.json 原子化与跨进程锁；IWorktreeRegistry 管理面；已被 workspace/worktree + workspace/restore + cli 引用（既有 pin 暂存，禁止新增依赖方）；四件套补齐并门测绿前不作契约权威、不升格 |
| `workspace/worktree.util` | L3 | **core.fs + core.os.env + core.process + core.platform.random + core.math.random**（ReadDir/Readlink/TryLookPath + OS 熵播种 + TRandomGen；禁自研 RNG/熵源） | 待定（四件套缺失） | 目标纯工具函数（P7 拆分）；RandomHex8/ScanProcCwds/IsWorktreePathInCwds/ResolveToolPath，无状态；已被 workspace/git + workspace/worktree 引用（既有 pin 暂存，禁止新增依赖方）；四件套补齐并门测绿前不作契约权威、不升格 |

**脚注**

- 凡 **IO / 网络 / 终端 / git / 配置解析**：一律 `nextpas.core.*`，禁止旁路。  
- **libgit2 / 平台 HTTP / raw termios 主路径**：只存在于 core 内部，code888 不直链。  
- codex / opencode / grok-build：**不**出现在本表（设计对照见 [`reference-codebases.md`](./reference-codebases.md)，非依赖）。
- `version` / `promptlib` / `workspace/worktree.store` / `workspace/worktree.util`：仅有源码门面，已补登记（对应 `src/code888.version.pas` / `src/code888.promptlib.pas` / `src/code888.workspace.worktree.store.pas` / `src/code888.workspace.worktree.util.pas` 共 4 门面）；`docs/version/`、`docs/promptlib/`、`docs/workspace/worktree.store/`、`docs/workspace/worktree.util/` 四件套（README/CONTRACT/ARCHITECTURE/tests）尚缺，`tests/version/`、`tests/promptlib/`（现有 `tests/tui/test_promptlib.lpr` 仅为 tui 消费侧用例，不替代本模块门测）、`tests/workspace/worktree.store/`、`tests/workspace/worktree.util/` 亦缺；在按 `design-conventions.md §6` 补齐并门测绿前，该四行 Truth 一律为待定、不作契约权威、不授予 `source-contract`/`focused-runtime`，允许依赖列仅为现状登记；待定期间冻结新增依赖方（新增 `uses` 须先补齐四件套并升格 Truth），既有依赖方视为临时 pin、不得扩大调用面；对应源码单元头注释仅为临时参考，不替代 CONTRACT（父 `docs/workspace/worktree/` 仅作背景，不替代本行契约）。
- 本表层级编号（L1 表层 → L2 域层 → L3 子域）与 `scripts/check-modules.sh` 内 `layer()` 数字（0 protocol → 4 表层）编号相反、方向一致（均为朝内）；行为判定以脚本 exit code 为准。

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
