# code888 定型讨论档案（历史 · 非开发进度）

> **档案。** 记录 Phase 0 期间如何谈出 **D18–D28** 与模块契约。  
> **开发下一步、Phase 状态 → 只看 [`ROADMAP.md`](./ROADMAP.md)。**  
> 决策权威：[`../design-conventions.md`](../design-conventions.md) §7。  
> 可选灵感：[`../reference-codebases.md`](../reference-codebases.md)（非依赖）。

## 状态图例（本档案）

| 标记 | 含义 |
|------|------|
| DONE | 已写入契约 / D* |
| LATER | 有意后移（非当前实现优先级） |

---

## 定型轮次（0–10 已闭合）

| 轮 | 主题 | 状态 | 产物 |
|----|------|------|------|
| **0** | 文档四件套、bridge、D18、参考仓 | DONE | docs 基线 |
| **1** | 会话落盘布局 | DONE | **D19** |
| **2** | Protocol 字段 | DONE | **D20** |
| **3** | Runtime ↔ Session | DONE | **D21** |
| **4** | FakeProvider + Phase1 CLI 空壳 | DONE | **D22** |
| **5** | CLI resume / continue / session-id | DONE | **D23** |
| **6** | Server / LSP 方法表 | DONE | **D24** |
| **7** | Tools 最小目录 + Permission 矩阵 | DONE | **D25** |
| **8** | worktree 策略 | DONE | **D26** |
| **9** | TUI + core.tui 反哺 | DONE | **D27** |
| **10** | 真 Provider：OpenAI+Claude 流式 | DONE | **D28**（契约；实现属 Phase 2） |
| — | transport 工厂 | LATER | D18 YAGNI |
| — | Phase 0 文档收口 | DONE | [`phase0.md`](../archive/plans/phase0.md) |
| — | Phase 1 窄 DoD + 实现 S0–S3 | DONE | [`phase1.md`](../archive/plans/phase1.md) |

**定型主路径已闭合。** 实现进度不在此表更新。

---

## 结论摘要（D19–D28）

### D19 会话落盘

```text
$CODE888_HOME/sessions/<workspace-key>/<session-id>/
  meta.json · events.jsonl★ · messages.jsonl? · bindings.json · subagents/
```

实现属 **Phase 1.x** → [`phase1x.md`](./phase1x.md)。

### D20 Protocol

Part 五件套；Event = id+ts+source+kind+payload；一行一 Event。

### D21 Runtime↔Session

Runtime 持有 Session；RunTurnText/Message；GetState 深快照；Cancel 不删盘不删树。

### D22 空转与桩

FakeProvider + ReplayProvider；CLI version/help 必达；analyze/lsp 可桩退出 2。  
**Phase 1 已实现** Fake + version/help。

### D23 CLI 会话旗标

- `-c` 最近；`-r id` 仅已存在（否则 1）；`-s id` 载或建；互斥  
- 损坏 → 2；按标题后移  
- **`-r` 语义落地**属 Phase 1.x。

### D24 Server / LSP

stdio + daemon 入契约；多 Session 池 + sessionId；`code888/*` method。实现后移。

### D25 Tools

Phase **3** 必达：ReadFile、GitStatus、WriteFile、Exec（可桩）等；**GitDiff 显式占位**（依赖 core.git 未绑定的 diff facade，反哺后收口）。

### D26 worktree

Apply L1+L2 同为 Phase **4** 必达；isolation 默认 none；`.code888/worktrees/`。

### D27 TUI

Agent 只经 runtime；呈现 **core.tui**；Phase **6** 三区+slash+picker。

### D28 真 Provider

Phase **2** 必达：OpenAI 兼容 + Claude；vendor 内解析流；无工具执行闭环。  
详文 [`phase2.md`](./phase2.md)。

---

## 与开发路线图的关系

| 文档 | 角色 |
|------|------|
| [`ROADMAP.md`](./ROADMAP.md) | **现在做什么** |
| 本文 | **当初为什么这样定** |
| 各 CONTRACT | **API 与不变量** |

新 Dn 若产生：写入 design-conventions §7 + CONTRACT，并在本档案追加一行；**实现排期只改 ROADMAP**。
