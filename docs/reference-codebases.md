# 参考代码库（可选附录：grok-build / codex）

> **不是依赖。** 写代码的底座只有 **nextpas.core**（见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) 与 design-conventions **§0**）。  
> 本文仅在需要「产品/交互灵感」时查阅；**禁止**写成开工门槛或 `uses` 目标。

---

## 1. 仓库角色

| 角色 | 路径 | 是否依赖 |
|------|------|----------|
| **实现底座** | `~/projects/nextPas/core` | **是** |
| 本仓库 | `~/projects/code888` | — |
| 灵感 A | `~/projects/grok-build` | **否** |
| 灵感 B | `~/projects/codex` | **否** |

## 2. 使用原则（弱）

1. 实现与契约以 **CONTRACT + core** 为准；灵感冲突时 **扔掉灵感**。  
2. 只借 UX/布局/流程思路；不抄 Rust API、不引入编译依赖。  
3. 家目录灵感 ≠ 混用 `~/.grok` / `~/.codex` 写 code888 数据（D19 = `~/.code888`）。  

---

## 3. 按主题：优先打开哪里

### 3.1 会话文件 / 持久化 / resume（优先示例）

| 主题 | grok-build | codex |
|------|------------|-------|
| 布局与 resume UX | `crates/codegen/xai-grok-shell/README.md` → **Session Persistence** | `codex-rs/rollout/`（`RolloutRecorder`、`SESSIONS_SUBDIR`） |
| 用户向说明 | `crates/codegen/xai-grok-pager/docs/user-guide/17-sessions.md` | `docs/tui-chat-composer.md`（history）；core session 相关 |
| 磁盘布局（摘要） | 见下 §3.1.1 | 见下 §3.1.2 |
| 运行时 session | shell / pager 内 `session::persistence` | `codex-rs/core/src/session/` |
| 列表/索引 | session list benches / summary.json | `rollout/src/list.rs`、`session_index.rs`、可选 state_db |

#### 3.1.1 grok-build 会话目录（对照用）

```text
~/.grok/sessions/<encoded-cwd>/<session-id>/
  summary.json            # 索引：标题、时间、模型、计数、parent
  updates.jsonl           # 权威会话更新流（对话 + 工具）；resume 主源
  chat_history.jsonl      # 发给模型的原始消息
  plan.json               # 任务/TODO
  rewind_points.jsonl     # /rewind 文件快照
  signals.json            # turn/token 等信号
  feedback.jsonl
  compaction_checkpoints/
  subagents/              # 子会话目录
```

要点可借鉴：

- **按 cwd 分桶** + **session-id 子目录**  
- **JSONL 追加** 为权威日志；`summary.json` 为列表索引  
- 模型原始轨（chat_history）与 UI/ACP 更新轨（updates）可分离  
- subagent 目录隔离  

#### 3.1.2 codex 会话 / rollout（对照用）

```text
~/.codex/sessions/YYYY/MM/DD/rollout-<timestamp>-<uuid>.jsonl
~/.codex/archived_sessions/   # 归档
# 另有 history.jsonl 等（composer 跨会话历史）
```

要点可借鉴：

- **单文件 JSONL rollout**（按日期分目录）  
- 行类型：`SessionMeta` / `ResponseItem` / `EventMsg` / `Compacted` / `TurnContext`…  
- **Create / Resume** 录制器；归档子目录  
- 可选 **state_db** 加速按 id 查找  

#### 3.1.3 code888 定型结论（**D19 已冻结**）

| 问题 | 参考倾向 | **code888（D19）** |
|------|----------|---------------------|
| 分桶 | grok=cwd；codex=日期 | **Workspace 逻辑根 → `workspace-key`**（非易变进程 cwd） |
| 形态 | grok=目录；codex=单文件 | **每会话一目录** |
| 权威日志 | grok=updates；codex=混合 | **`events.jsonl`（protocol Event）** |
| 家目录 | `~/.grok` / `~/.codex` | **`~/.code888` + `CODE888_HOME`** |
| worktree 绑定 | 各有惯例 | **`bindings.json` + D14–D16**；Cancel ≠ 删树/删会话目录 |
| resume CLI 旗标 | 两边都有 | **未冻结** → 后续 cli 定型轮 |
| rewind/feedback/… | grok 多文件 | **后移**，非 D19 必选 |

权威条文：[`session/CONTRACT.md`](./session/CONTRACT.md) §6、[`design-conventions.md`](./design-conventions.md) D19。

相关模块：[`session/`](./session/)、[`protocol/`](./protocol/)、[`cli/`](./cli/)、[`tui/`](./tui/)。

---

### 3.2 其它高频对照主题

| 主题 | grok-build 入口（示意） | codex 入口（示意） | code888 模块 |
|------|-------------------------|--------------------|--------------|
| 配置 | `~/.grok/config.toml`、shell README Configuration | `docs/config.md`、`codex-rs/config` | `config` |
| 工具 / 权限 | `xai-grok-tools*`、sandbox 档位 | `docs/sandbox.md`、`docs/execpolicy.md` | `tools`、`permission` |
| Hooks | `xai-grok-hooks` examples | （能力较弱/不同） | `hooks` |
| TUI 流式 / composer | 可选灵感 `xai-grok-pager` + user-guide；落点仍以 tui CONTRACT + core.tui 为准（[`tui/DESIGN-FROM-GROK.md`](./tui/DESIGN-FROM-GROK.md) 附录） | `docs/tui-*.md`、`codex-rs/tui` | `tui` |
| Worktree | `xai-fast-worktree`、`.grok/worktrees` | git 相关 utils | `workspace/worktree` |
| MCP / 插件 | shell README MCP、plugins | codex MCP 相关 | 后相；hooks/server |
| Headless / ACP·RPC | agent stdio、ACP session API | exec-server、app-server | `cli`、`server` |
| 认证 | `~/.grok/auth.json`、OIDC | login / device-key | **不**照搬；密钥归 config + 环境 |

具体文件随上游演进；以各仓 **README / docs/** 与上表 crate 名为索引，**打开前先 `rg` 最新路径**。

---

## 4. 可选灵感查阅（非强制）

改或新写下列主题的 CONTRACT / ARCHITECTURE / focused-gate 时：

- [ ] 是否打开过 **grok-build** 对应区域（至少 README 或 user-guide）？  
- [ ] 是否打开过 **codex** 对应区域（`docs/` 或 `codex-rs/<crate>`）？  
- [ ] 是否在文档中用 **短对照**（各 1–3 句或表）说明借鉴点？  
- [ ] 是否写清 **code888 差异**（D* 决策或五平面原因）？  
- [ ] 是否避免把 Rust 类型/路径原样当成 code888 公开 API？  
- [ ] 会话类改动是否回答了 §3.1.3 表格中的待决项（或显式标「Phase N 再定」）？

仅在主动借鉴 UX 时建议扫一眼；**实现以 core + CONTRACT 为准**。

---

## 5. 与其它权威文档的关系

| 文档 | 关系 |
|------|------|
| [design-conventions.md](./design-conventions.md) | 总规范；本节规则挂在「文档契约」下 |
| [nextpas-core-bridge.md](./nextpas-core-bridge.md) | **实现依赖** nextpas.core；本文件是 **产品/行为参考**，不是依赖 |
| [module-registry.md](./module-registry.md) | 模块依赖表；不把 grok/codex 登记为依赖 |
| 各模块 CONTRACT | 公开 API 只以 code888 为准；参考结论可写在 ARCH「业界对照」小节 |

---

## 6. 修订

- 参考仓搬迁或会话布局大变：更新本文 §3，并检查 `session` 文档是否仍成立。  
- 新增「必须对照」主题：扩 §3.2 表，不在 14 个模块里复制长文。

---

**一句话**：写 code888 时底座只有 **nextpas.core**；grok/codex 是**可选**灵感。需要 UX 对照时再打开本文；实现与契约冲突时扔掉灵感。
