# code888 定型讨论路线图（引导用）

> 由对话推进；每轮结束把结论写入 CONTRACT / 决策表 D*，并更新本文件状态。  
> 外部对照：[`../reference-codebases.md`](../reference-codebases.md)。  
> Phase 0 收口：[`phase0.md`](./phase0.md)。决策权威：[`../design-conventions.md`](../design-conventions.md) §7（**D1–D28**）。

## 状态图例

| 标记 | 含义 |
|------|------|
| DONE | 已写入契约 / D* |
| NEXT | 下一轮引导 |
| QUEUED | 已排期 |
| LATER | 有意后移 |

---

## 轮次

| 轮 | 主题 | 状态 | 产物 |
|----|------|------|------|
| **0** | 文档四件套、bridge、D18、参考仓 | DONE | docs 基线 |
| **1** | 会话落盘布局 | DONE | **D19** |
| **2** | Protocol 字段 | DONE | **D20** |
| **3** | Runtime ↔ Session | DONE | **D21** |
| **4** | FakeProvider + Phase1 CLI 空壳 | DONE | **D22** |
| **5** | CLI resume / continue / session-id | DONE | **D23** |
| **6** | Server / LSP 方法表 | DONE | **D24**、server CONTRACT、registry 升 source-contract |
| **7** | Tools 最小目录 + Permission 矩阵 | DONE | **D25** |
| **8** | worktree 策略（apply L1+L2 + isolation + 托管） | DONE | **D26** |
| **9** | TUI 高性能 + slash/picker + core.tui 反哺 | DONE | **D27** |
| **10** | 真 Provider：OpenAI+Claude 流式 | DONE | **D28** |
| — | transport 工厂 | LATER | D18 YAGNI |
| — | Phase 1 窄 DoD 计划 | DONE | [`phase1.md`](./phase1.md) |
| — | Phase 1 实现（S0–S3） | **DONE** | `make test-phase1` / `bench-phase1`（core.test / core.bench） |

---

## 结论摘要

### D19 会话落盘

```text
$CODE888_HOME/sessions/<workspace-key>/<session-id>/
  meta.json · events.jsonl★ · messages.jsonl? · bindings.json · subagents/
```

### D20 Protocol

Part 五件套；Event = id+ts+source+kind+payload；一行一 Event。

### D21 Runtime↔Session

Runtime 持有 Session；RunTurnText/Message；GetState 深快照；Cancel 不删盘不删树。

### D22 空转与桩

FakeProvider + ReplayProvider；CLI version/help 必达；analyze/lsp 可桩退出 2。

### D23 CLI 会话旗标

- `-c` 最近；`-r id` 仅已存在（否则 1）；`-s id` 载或建；互斥；全局可组合  
- 损坏 → 2；按标题后移  

### D24 Server / LSP

- **stdio + daemon** 都进 Phase1 **契约**  
- **多 Session 池 + sessionId 路由**  
- method 前缀 `code888/*`；VSCode CLI+LSP 双路径可分期实现  

### D25 Tools 目录

Phase3 必达：ReadFile、GitStatus、GitDiff、WriteFile、**Exec（可桩）**；ListDir 建议；FetchUrl 名占位 Net。  
裁决只看 class；Exec 白名单。

### D26 worktree 策略

- **Apply L1+L2 同为 Phase4 必达**；L3 dirty 默认关  
- isolation 默认 **none**；Subagent 默认 none；create 时可选 worktree 隔离  
- 托管 **`.code888/worktrees/<id>/`**；materializer 默认 **auto**（linked 优先）  

### D27 TUI

- Agent 只经 runtime；呈现走 **nextpas.core.tui**，通用缺口 **强制反哺**  
- Phase6 必达：三区 + Dispatch/Effect + scrollback 块 + slash/picker（**CONTRACT 自有**；附录灵感可选）  
- 可选 UX：[`../tui/DESIGN-FROM-GROK.md`](../tui/DESIGN-FROM-GROK.md) 

### D28 真 Provider

- Phase2 必达：**OpenAI 兼容 + Claude** 真流式  
- vendor 内解析 SSE → Part/delta；runtime 拼 Message + Event；无工具执行闭环  

---

## 引导节奏说明

**定型主路径 0–10 已闭合**（**D1–D28** 全表；其中 D18–D28 为对话轮次主产物）。  
**Phase 0 文档收口**见 [`phase0.md`](./phase0.md)（**D1–D28**）。

建议下一步：

1. core 对照已完成：[`core-http-gap.md`](./core-http-gap.md)、[`core-tui-gap.md`](./core-tui-gap.md)  
2. **core-first + 一致性扫描** — DONE（§0、去 grok 门槛、bridge/session/runtime/git TC-DEP、truth 漂移、vendor 矩阵）  
3. 按 [`phase1.md`](./phase1.md) 开 **S0–S3**；**勿**把 D27/D28 全表当 P1  
4. 其它专题仅在 P1 关闭后或显式改 DoD 后
