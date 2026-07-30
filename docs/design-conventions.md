# code888 设计风格与规范（Phase 0）

> 本文档是 code888 的稳定设计基准，**所有代码必须先读**。

## 0. 第一公理（不可协商）

```text
code888 = 在 nextpas.core 之上长出的 agent 语义
底层能力 100% 来自 nextpas.core.* ，禁止旁路
```

| 层 | 放什么 | 不放什么 |
|----|--------|----------|
| **nextpas.core.*** | http / git / tui / toml / fs / json / process / async… | 任何 agent 概念 |
| **code888.*** | Message/Turn/Tool/Session/Permission；**自写**协议适配（OpenAI/Anthropic…） | 第二套 http/git/tui；厂商 SDK；直链 libgit2/平台 HTTP |
| **grok-build / codex** | **可选**产品/交互灵感 | **不是依赖**；不是开工门槛；写代码不 `uses` |

路径与反哺细则：[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

## 1. 开发信条（已锁定）

1. **底座唯一**：IO/网络/终端/git/配置解析 → 只 `uses nextpas.core.<facade>`。  
2. **模块划分合理**：每层只暴露契约；补丁不跨模块塞逻辑。  
3. **文档先行**：`README` + `CONTRACT` + `ARCHITECTURE`（体例可参考 core，**实现依赖只认 core**）。  
4. **契约优先**：改前读本模块 CONTRACT + bridge。  
5. **反哺**：通用能力进 core，不在 code888 长第二套（见 bridge）。  
6. **松弛开发**：1–5 做好即可，不搞额外仪式。
---

## 2. 仓库物理布局（建议）

```
code888/
├── AGENTS.md                  # AI/人开工入口
├── README.md
├── Makefile
├── docs/
│   ├── design-conventions.md  # 本文件
│   ├── module-registry.md     # 模块 owner、依赖、truth level
│   ├── nextpas-core-bridge.md # ★ 唯一底座：core 路径与反哺
│   ├── reference-codebases.md # 可选：grok/codex 灵感附录（非依赖）
│   ├── architecture/
│   │   └── overview.md        # 五平面总图
│   ├── protocol/
│   ├── runtime/
│   ├── session/
│   ├── workspace/
│   │   ├── git/
│   │   ├── worktree/
│   │   └── permission/
│   ├── tools/
│   ├── hooks/
│   ├── config/
│   ├── provider/
│   ├── tui/
│   ├── cli/
│   └── plans/
├── src/                       # 平铺 unit（nextpas 范式）
│   ├── code888.protocol.*.pas
│   ├── code888.runtime.*.pas
│   ├── code888.session.*.pas
│   ├── code888.workspace.*.pas
│   ├── code888.tools.*.pas
│   ├── code888.hooks.*.pas
│   ├── code888.config.*.pas
│   ├── code888.provider.*.pas
│   ├── code888.tui.*.pas
│   ├── code888.cli.*.pas
│   └── code888.server.*.pas     # 新增：LSP / JSON-RPC 服务
├── tests/                     # 每模块 focused gate
├── examples/
└── .code888/                  # 项目内托管（worktrees/ 等）
```

**Unit 命名**：`code888.<area>[.<sub>][.base|.intf|…]`，风格跟 `nextpas.core.*`。

**Sibling 仓库**：

```
~/projects/code888/           ← agent 语义（本仓库）
~/projects/nextPas/core/      ← ★ 唯一实现底座 nextpas.core
~/projects/grok-build/        ← 可选灵感（非依赖）
~/projects/codex/             ← 可选灵感（非依赖）
```

- **写代码只认** [`nextpas-core-bridge.md`](./nextpas-core-bridge.md)  
- grok/codex 灵感 → 可选 [`reference-codebases.md`](./reference-codebases.md)  
- 绝对路径勿写死进构建（可用 `NEXTPAS_CORE`）。
---

## 3. 逻辑平面（依赖只朝内）

```
Surfaces (cli / tui / headless)
    ↓
Runtime  (agent 状态机)
    ↓
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec …)   ← 最稳定
    ↓
nextpas.core.*   (http, json, fs, process, git, tui, toml, async, …)
```

**禁止**：Surface/Tool/Runtime **绕过 core** 直链 git/libgit2/平台 HTTP/原始终端主路径。  
**core 边界与反哺**：见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

---

## 4. 模块边界表

| 模块 | 职责 | 别人只能… | **底层 core facade** |
|------|------|-----------|----------------------|
| `workspace/git` | 结构化 Status/Diff/Commit（agent 语义包装） | 只读语义 API | **nextpas.core.git**（不直链 libgit2） |
| `workspace/worktree` | lifecycle + isolation/apply 策略 | WorkspaceCommand + Event | **nextpas.core.git** |
| `workspace/permission` | PermissionClass 裁决 | 读 class，不看工具名 | （纯逻辑；无 IO） |
| `tools` | 语义工具 | 声明 + Invoke | 经 workspace；Fetch 等 **core.http** 实现内 |
| `runtime` | Agent FSM + 发命令 | 发命令，不改 cwd | 不直连 http/git/fs |
| `session` | 消息轨/Budget/绑定/落盘语义 | 快照 + Append/Load | 落盘 **core.fs/json** |
| `provider` | `TLLMProvider` + **自写协议适配** | 只调接口 | **core.http + core.json** |
| `tui` | 终端 UI 粘合 | 只经 runtime 发令 | **core.tui**（ext/full） |
| `cli` | argv 解析分发 | 退出码 | **core.process** |
| `config` | TOML 配置生命周期 | Get/Watch | **core.toml**（+ fs.watch） |
---

## 5. 状态机交界协议

**WorkspaceCommand**（Workspace → Agent）：

```text
Attach | Trust | CreateWorktree | BindWorktree(none|id) | Apply(commits|patch) | SyncDirty | RemoveWorktree | RefreshStatus | CancelOp
```

---

## 6. VSCode 插件集成契约（Phase 1 新增）

> 必须考虑：VSCode 插件通过 CLI 或 LSP 调用 code888。
> 插件调用方式必须与 Codex / Cursor 等一致。

### 开发信条

- CLI 模式：`code888 analyze --file ...`
- LSP 模式：后台 `code888 server lsp --stdio`（推荐）
- 插件应同时支持两种调用，避免强依赖

### 模块要求

- `cli` 必须支持 `--lsp`、`--daemon` 子命令
- 新增 `server` 模块暴露 LSP / JSON-RPC 接口
- 插件调用契约必须在 `docs/workspace/` 下单独文档化

**WorkspaceEvent**（Workspace → Event 总线）：

```text
Attached | TrustChanged | RootChanged | WorktreeProgress | WorktreeReady | WorktreeOpFailed | ApplyPreview | ApplyCompleted | StatusChanged
```

**不变量**：

1. 逻辑根 = Workspace 当前绑定树
2. Agent 永远只看逻辑根，不直接 chdir
3. Subagent 默认 isolation = none
4. Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent

---

## 6. 文档契约（核心要求）

**每个模块必须有四件套**：

1. `docs/<module>/README.md` —— 导航 + 入口
2. `docs/<module>/CONTRACT.md` —— **公开 API、不变量、错误、所有权、线程安全**
3. `docs/<module>/ARCHITECTURE.md` —— 状态机/数据流/邻模块交界
4. `docs/<module>/tests/` —— focused gate（compile/smoke）

**改代码前**：必须先读对应模块的 CONTRACT。

### 6.1 实现依赖（强制）vs 产品灵感（可选）

| 类型 | 权威 | 写代码时 |
|------|------|----------|
| **底层能力** | [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) + nextPas/core | **必须** `uses nextpas.core.*` |
| **agent 契约** | 本仓 CONTRACT + §0 / §7 | 必须遵守 |
| **产品灵感** | 可选 [`reference-codebases.md`](./reference-codebases.md) | **禁止**当依赖或开工门槛 |

会话落盘已 **D19** 冻结（session CONTRACT）——不必先读 grok。

### 6.2 文档权威优先级

1. 本模块 **CONTRACT**  
2. **§0 公理** + **§7 决策** + **nextpas-core-bridge**  
3. ARCHITECTURE → README → focused-gate  
4. reference-codebases / DESIGN-FROM-GROK = **附录 only**  

---

## 7. 决策表（Phase 0 冻结项）

| ID  | 决策                                               |
| --- | -------------------------------------------------- |
| D1  | Runtime = 显式状态机                               |
| D2  | Tools = 语义能力为主                               |
| D3  | core 只收无 agent 概念的能力，可反哺               |
| D4  | 硬标准：模块化、性能、易扩展、优雅                 |
| D5  | Parts 对齐主流（含 thinking/tool_*)                |
| D6  | Pure/Read 可并行；**Write / Exec / Net / Meta** 策略串行（裁决只看 PermissionClass） |
| D7  | Event 为主，快照为辅                               |
| D8  | 命名域 code888.*，nextpas 范式                     |
| D9  | 配置 = TOML                                        |
| D10 | TUI = nextpas.core.tui，可反哺                     |
| D11 | Git = **nextpas.core.git**（其内 libgit2）；code888 **只 uses core.git**，禁止直链 libgit2；CLI 仅 core 内 fallback |
| D12 | Subagent 默认 isolation = none                     |
| D13 | Apply = L1 commits 主 / L2 次 / L3 可选默认关      |
| D14 | Worktree 托管 = 项目内`.code888/worktrees/`      |
| D15 | Workspace 拥有 cwd；Agent 不 chdir                 |
| D16 | Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent |
| D17 | 文档契约先行 → 开发松弛                           |
| D18 | 出站=语义通道（`TLLMProvider`/Tool/…）；**禁止** code888 第二套 HttpClient；传输唯一 `nextpas.core.http`（见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) §4.1） |
| D19 | 会话落盘：`$CODE888_HOME`（默认 `~/.code888`）/ `sessions/<workspace-key>/<session-id>/`；权威 **`events.jsonl`**；分桶=**Workspace 逻辑根**（见 [`session/CONTRACT.md`](./session/CONTRACT.md) §6；可选灵感 [`reference-codebases.md`](./reference-codebases.md)） |
| D20 | Protocol：Part 仅 **text/thinking/tool_use/tool_result/image**；Event 必选 **id+ts+source+kind+payload**；`events.jsonl` **一行=一 Event**；Message 非权威行（见 [`protocol/CONTRACT.md`](./protocol/CONTRACT.md)） |
| D21 | Runtime **持有**当前 Session；`RunTurnText`/`RunTurnMessage`；`GetState`=不可变深快照；`Cancel`=停 in-flight+Event+SaveMeta，**不**删树/不删会话目录（见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md)） |
| D22 | **FakeProvider** + **ReplayProvider** 为正式 `TLLMProvider` 测试桩（禁默认真网）；Phase1 CLI：**version/help 必达**，analyze/lsp **可解析、执行可桩退出 2**（见 provider/cli CONTRACT） |
| D23 | CLI 会话旗标（全局，可与子命令组合）：**`-c/--continue`** 最近会话；**`-r/--resume id`** 仅已存在否则退出 1；**`-s/--session-id id`** 有则载无则建；三者互斥；version/help 忽略（见 [`cli/CONTRACT.md`](./cli/CONTRACT.md) §6） |
| D24 | Server：**stdio + daemon 均入契约**；**一进程多 Session 池 + 显式 sessionId 路由**；扩展 method 前缀 `code888/*`；VSCode **CLI+LSP 双路径**（实现可分期）（见 [`server/CONTRACT.md`](./server/CONTRACT.md)） |
| D25 | Tools 目录：Phase3 **ReadFile/GitStatus/GitDiff/WriteFile/Exec(桩可)**，ListDir 建议，FetchUrl 占位(Net)；class 映射见 tools+permission CONTRACT；Exec=受控例外+白名单（D2/D6） |
| D26 | worktree：**Apply L1+L2 同为 Phase4 必达**；isolation 默认 **none**（Subagent 同）；托管 **`.code888/worktrees/<id>/`**；materializer 默认 **auto**（linked 优先）；L3 dirty 仍默认关（见 [`workspace/worktree/CONTRACT.md`](./workspace/worktree/CONTRACT.md)） |
| D27 | TUI：Agent 只经 runtime；呈现只经 **nextpas.core.tui** 并强制反哺；Phase6 三区+slash+picker（产品骨架可参考 grok，**实现不依赖 grok**；见 CONTRACT + 可选 DESIGN-FROM-GROK） |
| D28 | 真 Provider：在 **core.http+json** 上 **自写**协议适配（无厂商 SDK）；Phase2 必达 OpenAI 兼容（completions 流式+非流式）+ Anthropic Messages；可扩展 responses/Gemini/Grok…（见 provider CONTRACT + [`plans/vendor-protocols.md`](./plans/vendor-protocols.md)） |

---

## 8. Phase 0 交付物（已完成）

> 完整清单见 [`plans/phase0.md`](./plans/phase0.md)。定型轮次见 [`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md)。

1. **总纲**：`design-conventions` + `module-registry` + `architecture/overview`  
2. **桥接与参考**：`nextpas-core-bridge` + `reference-codebases`  
3. **决策表 D1–D28 冻结**（§7）  
4. **14 模块四件套**：README + CONTRACT + ARCHITECTURE + `tests/focused-gate`（非占位）  
5. **最小可编译空壳**：属 Phase 1（**已 DONE**；见 [`plans/phase1.md`](./plans/phase1.md)）

**Phase 0 完成定义**：边界清晰、契约可读、依赖可编译指向 core——**不要求**能 chat。实现进度见 [`plans/ROADMAP.md`](./plans/ROADMAP.md)。

---

## 9. 实现 Phase 索引

> **进度与下一刀的权威：** [`plans/ROADMAP.md`](./plans/ROADMAP.md)。  
> 本表仅摘要；DoD / 非目标 / 关闭单以 ROADMAP + `phaseN.md` 为准。

| Phase | 状态（见 ROADMAP） | 焦点 |
| ----- | ------------------ | ---- |
| 0 | DONE | 文档契约 + D1–D28 |
| 1 | DONE | 空壳：protocol + Fake + runtime 空转 + cli version/help |
| **1.x** | **NEXT** | 会话落盘 `events.jsonl` + CLI `-r`（[`phase1x.md`](./plans/phase1x.md)） |
| 2 | QUEUED | **D28** mock：OpenAI 兼容 + Claude 流式；无工具闭环（[`phase2.md`](./plans/phase2.md)） |
| 3 | QUEUED | tools **D25** 最小集 |
| 4 | QUEUED | worktree + **Apply L1+L2（D26）** |
| 5 | QUEUED | 权限强化 + hooks 最小集 |
| 6 | QUEUED | **D27** TUI（core.tui） |
| 7 | LATER | 反哺 core 缺口收口 |

定型史档案：[`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md)。

---

**本文件是设计基准（公理 + Dn）。** 改决策同步 §7 + CONTRACT；改实现排期只改 **ROADMAP**。
