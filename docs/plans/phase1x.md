# code888 Phase 1.x — 会话落盘（窄 DoD）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **状态：DONE（2026-07-31）· 产品里程碑 1.x**  
> **主模块：`session`（ROADMAP M2）**；cli `-r`/`-c`/`-s` 已接线。  
> 上游：[`ROADMAP.md`](./ROADMAP.md) §1 · D19 / D23  
> 契约：[`../session/CONTRACT.md`](../session/CONTRACT.md) §6 · [`../cli/CONTRACT.md`](../cli/CONTRACT.md) §6  
> 门测：`make test-session`（36）+ `make test-phase1`（含 resume/continue/session-id）

---

## 1. 一句话目标

> **内存 Session 能追加写入 `events.jsonl`，能 Load 重放；CLI `-r <id>` 对「不存在」退出 1——仍不要完整 TUI resume UX，不要真网。**

---

## 2. 完成定义（DoD）

| # | 条件 | 说明 |
|---|------|------|
| X1 | **路径** | 默认 `$CODE888_HOME/sessions/<workspace-key>/<session-id>/`（`CODE888_HOME` 可覆盖；默认 `~/.code888`） |
| X2 | **权威日志** | `events.jsonl`：**一行一个 Event JSON**（D20 五字段）；**只追加**，不就地改写 |
| X3 | **写路径** | runtime/session 在 Turn 中 `AppendEvent` → 落盘（经 **nextpas.core.fs + core.json**） |
| X4 | **Load** | `LoadSession(workspaceKey, sessionId)` 重放 Event → 内存 messages/state 可观测 |
| X5 | **CLI `-r`** | 解析成功；**id 不存在 → 退出 1**；损坏 → 退出 **2**（D23） |
| X6 | **边界** | 不 chdir；不删 worktree；Cancel **不**删会话目录 |
| X7 | **门测** | `make test-phase1x`（或文档记载名）用 **nextpas.core.test** 绿 |

**成功叙事：** 「空壳 + 可 resume 的最小磁盘真源」——不是完整产品会话管理。

---

## 3. 非目标

| 排除 | 归入 |
|------|------|
| `-c` 最近会话全语义 / `-s` 创建全路径 | 可部分桩；完整属 1.x 扩或 P2 前小刀 |
| 按标题模糊 resume | 后移（D23） |
| TUI picker / `/resume` | Phase 6 |
| 真网 LLM | Phase 2 |
| `messages.jsonl` 必选缓存 | 可选；权威仍是 events |
| Compaction 全算法 | 后移；仅允许追加 meta 类 Event 形状 |

---

## 4. 竖切切片

| 切片 | 内容 | 验证 |
|------|------|------|
| **S4a** | AppendEvent → 创建目录（若不存在）+ 追加 `events.jsonl` | 文件行数 / 字段 |
| **S4b** | LoadSession 重放 → Message 轨或等价可 GetState | 与写入往返 |
| **S4c** | CLI `-r id`：存在可载（或桩到 runtime）；不存在 **1**；坏 jsonl **2** | 退出码 |
| **S4d**（建议） | `meta.json` 最小字段（id、updated、workspace-key） | List 可后移 |

顺序：S4a → S4b → S4c；S4d 不挡关闭若 Load 已够。

---

## 5. 门测子集（core.test）

| 意向 | 说明 |
|------|------|
| 写一条 Event 后文件存在且一行一 JSON | S4a |
| Load 后 message 或 event 计数一致 | S4b |
| 非法/截断行 → SessionCorrupt 语义 / 退出 2 | S4c |
| 不存在 id → CLI 1 | S4c |
| session unit **无** libgit2；IO **只** core.fs/json | TC-DEP |

完整 focused-gate 仍是长期门槛；本 Phase 只要求上表有实现支撑。

---

## 6. 工程

```text
# 规划名（落地时写入 Makefile）
make test-phase1x
```

- 测试夹具：临时目录，**不要**写进开发者 `~/.code888` 污染真数据（测中设 `CODE888_HOME`）。  
- 仍 **禁止** 第二套 JSON/文件 API。

---

## 7. 关闭检查单

- [x] S4a 追加写绿（Sync append + meta on append）  
- [x] S4b Load 重放绿（compact fold / bind / life）  
- [x] S4c `-r` 退出码符合 D23（missing→1 corrupt→2）；另 `-c`/`-s` 已超交付  
- [x] §3 非目标未被误交付（无 TUI/真网/模糊标题；无 SQLite）  
- [x] [`ROADMAP.md`](./ROADMAP.md) 1.x → **DONE**；下一刀 **M3 provider / Phase 2**  

---

## 8. 相关

| 文档 | 用途 |
|------|------|
| [ROADMAP.md](./ROADMAP.md) | 总进度 |
| [phase1.md](../archive/plans/phase1.md) | 已完成空壳 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | D19 布局 |
| [../cli/CONTRACT.md](../cli/CONTRACT.md) | D23 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | core.fs/json |
| [env-secrets-draft.md](./env-secrets-draft.md) | `CODE888_HOME` |
