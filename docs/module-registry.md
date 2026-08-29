# code888 模块注册表（Phase 0）

> **公理**：底层能力只来自 `nextpas.core.*`；本表登记 code888 模块之间 + **已批准的 core facade**。  
> 细节：[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

## 1. 模块列表

| 模块 | 层级 | 允许依赖（code888 + core） | Truth | 备注 |
|------|------|---------------------------|-------|------|
| `protocol` | L2 | **nextpas.core** 基础类型 only（如 json 表示）；**禁止**依赖其它 code888 agent 模块 | source-contract | 纯数据 |
| `runtime` | L2 | protocol, session, workspace（及经其的 tools/permission/provider **接口**）；**core.fs + core.git + core.process.sandbox + core.agent.resilience**（M7×D19 变更随迁：capture/apply 经 IGitRepositoryExt，复用 workspace/git 原语） | focused-runtime | 持有 Session（D21） |
| `session` | L2 | protocol；落盘 **core.fs + core.json** + **core.git（WorkdirPatchText/ApplyPatch/CheckoutPaths，K97-K101 随迁）** + **core.sync + core.platform.env**；**编译上不 depends runtime 实现**（由 runtime 持有/调用） | source-contract | D19 |
| `workspace` | L2 | protocol, **core.path** + **hooks（Fire htWorkspaceEvent）**; workspace/git\|worktree\|permission | source-contract | 编排层纯逻辑；IO 经 IWorktreeLifecycle/TAttachFunc 注入；hooks 为事件扇出（workspace→hooks 单向） |
| `workspace/git` | L3 | **core.git only**（不直链 libgit2；M5+ DiffEx 参数化 / Blame 均走 `IGitRepositoryExt`） | focused-runtime | D11 |
| `workspace/worktree` | L3 | **core.git**, workspace 门面；**core.process**（L2 patch / 三方合并 / copy materializer / remove 兜底的 git CLI 主路径，D11「CLI 仅 core 内 fallback」在 worktree 的登记例外） | source-contract | D26 |
| `workspace/restore` | L3 | session（绑定/逻辑根只读）, workspace, workspace/git（OpenRepository 适配）, workspace/worktree.store（注册表只读） | source-contract | M7×D19 恢复语义闭环：会话 → 工作树恢复装配（cli/TUI 共用；2026-08-16） |
| `workspace/permission` | L3 | protocol（PermissionClass）, **core.json**（纯解析，无 IO） | focused-runtime | 无 IO |
| `tools` | L2 | protocol, workspace；Fetch 等 **实现内 core.http** | focused-runtime | D25 |
| `hooks` | L2 | protocol, **session（THookContext.Session 只读引用，M10 S2）** + **config（来源/信任键，M10 S5）**；**core.thread（外部执行器调度单元，M10 §3.2）+ core.time（10ms 固定窗口限流）** | focused-runtime | 不可阻塞；外部执行器已过本表审查（调度单元=core.thread 同步原语，见 [hooks/EXECUTOR.md](./hooks/EXECUTOR.md)） |
| `config` | L2 | protocol 约定；**core.toml**（+ core.fs.watch） | focused-runtime | D9 |
| `provider` | L2 | protocol；**core.http + core.json**（实现内）；**自写协议适配，无厂商 SDK** | source-contract | D18/D22/D28 |
| `tui` | L2 | **core.tui**（建议 ext/full）；runtime **命令/快照面 only** | source-contract | D27 |
| `cli` | L1 | runtime, tools, server（分发）；**core.process**（argv） | focused-runtime | D22/D23 |
| `server` | L2 | protocol, runtime；传输可用 **core** json/process/net 能力 | source-contract | D24 |

**脚注**

- 凡 **IO / 网络 / 终端 / git / 配置解析**：一律 `nextpas.core.*`，禁止旁路。  
- **libgit2 / 平台 HTTP / raw termios 主路径**：只存在于 core 内部，code888 不直链。  
- codex / opencode / grok-build：**不**出现在本表（设计对照见 [`reference-codebases.md`](./reference-codebases.md)，非依赖）。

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
