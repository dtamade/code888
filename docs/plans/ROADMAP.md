# code888 开发路线图（权威 · 前向）

> **这是「现在做什么、做到哪、下一刀」的唯一进度权威。**  
> 决策（API/不变量）仍以 **CONTRACT + [`design-conventions.md`](../design-conventions.md) §0/§7** 为准。  
> 定型**历史**见 [`discussion-roadmap.md`](./discussion-roadmap.md)（档案，不指导开工）。

---

## 0. 当前站位

```text
现在：Phase 1 DONE
      · make code888 / version / --help
      · FakeProvider + runtime 内存空转
      · make test-phase1（nextpas.core.test）
      · make bench-phase1（nextpas.core.bench）

下一刀：Phase 1.x（会话落盘 S4）
      详见 → phase1x.md

再往后：Phase 2（OpenAI 兼容 + Anthropic，mock HTTP 流式）
      详见 → phase2.md
```

| 原则 | 落地 |
|------|------|
| **旗舰产品** | Pascal 界一流 agent 标准（[`../design-conventions.md`](../design-conventions.md) §0.1 · [`../../AGENTS.md`](../../AGENTS.md)） |
| **实现底座** | **只** `nextpas.core.*`（[`../nextpas-core-bridge.md`](../nextpas-core-bridge.md)） |
| **设计方法** | 关键决策对照 **codex · opencode · grok-build** 择优（[`../reference-codebases.md`](../reference-codebases.md)） |
| 测试 | **只** `nextpas.core.test` |
| 基准 | **只** `nextpas.core.bench` |
| 协议 | **自写**适配器，无厂商 SDK（[`vendor-protocols.md`](./vendor-protocols.md)） |

---

## 1. 实现 Phase 总表

| Phase | 状态 | 一句话 DoD | 关键 D* | 详文 |
|-------|------|------------|---------|------|
| **0** 文档契约 | **DONE** | 14 模块四件套 + D1–D28 + bridge | 全表 | [phase0.md](./phase0.md) |
| **1** 空壳 | **DONE** | 可编译；version/help；Fake Turn（内存） | D20–D23 | [phase1.md](./phase1.md) |
| **1.x** 落盘 | **NEXT** | `events.jsonl` 写+Load；`-r` 不存在→1 | D19, D23 | [phase1x.md](./phase1x.md) |
| **2** Provider | QUEUED | openai_compat + anthropic **mock** 流式；无工具闭环 | D18, D28 | [phase2.md](./phase2.md) |
| **3** Tools | QUEUED | ReadFile / GitStatus / GitDiff / WriteFile；Exec 可桩 | D25, D6 | 开干时写 phase3.md |
| **4** Worktree | QUEUED | create/bind/remove + Apply **L1+L2** | D26 | 开干时写 phase4.md |
| **5** 权限+hooks | QUEUED | Exec 白名单强化 + hooks 最小集 | D6 | 开干时写 phase5.md |
| **6** TUI | QUEUED | 三区 + slash + picker；只 **core.tui** | D27 | 开干时写 phase6.md |
| **7** 反哺收口 | LATER | 关闭 core gap（http SSE 读 / tui 等） | D3 | 穿插；见 gap 文 |

**状态图例：** DONE · NEXT（当前开工）· QUEUED · LATER

---

## 2. 顺序纪律

1. **默认串行：** `1 → 1.x → 2 → 3 → 4 → 5 → 6`（7 可穿插反哺）。  
2. **禁止**未改本文件 DoD 就开：TUI 全产品面、真公网 CI 当默认门测、14 模块空 shell。  
3. 每个 Phase **竖切**交付；关闭时：可重复测试 + 本表状态改 DONE + 详文检查单勾满。  
4. 产品加码（「先做 TUI」）：**先改本文件**与对应 `phaseN.md`，再写代码。  
5. API 形状冲突：先改 **CONTRACT / §7**，再改本路线图 DoD，再实现。

---

## 3. 推荐下一刀（默认）

```text
Phase 1.x（落盘）  →  Phase 2（mock 双协议）  →  Phase 3（tools）
```

| 步 | 做什么 | 成功标准（摘要） |
|----|--------|------------------|
| **1.x** | session 经 core.fs+json 写 `events.jsonl`；Load 重放；CLI `-r` | [phase1x.md](./phase1x.md) 关闭单 |
| **2** | 自写 OpenAI 兼容 + Anthropic；mock HTTP；runtime 仍不碰 http | [phase2.md](./phase2.md) 关闭单 |
| **3** | 最小工具集经 permission class 裁决 | ROADMAP 本表 + 届时 phase3 |

---

## 4. 专题索引（非 Phase 本体）

| 文档 | 挂靠 | 用途 |
|------|------|------|
| [vendor-protocols.md](./vendor-protocols.md) | Phase 2 | 适配器登记 / 流→Part |
| [core-http-gap.md](./core-http-gap.md) | Phase 2 / 7 | HTTP/SSE 客户端缺口 |
| [core-tui-gap.md](./core-tui-gap.md) | Phase 6 / 7 | TUI 控件与反哺 |
| [env-secrets-draft.md](./env-secrets-draft.md) | Phase 2 前置 | 环境变量名草案 |
| [discussion-roadmap.md](./discussion-roadmap.md) | 档案 | 定型轮次 0–10 与 D* 摘要 |

---

## 5. 工程公约（全 Phase）

```text
make code888
make test-phase1          # 随 Phase 增加 test-phase1x / test-phase2 …
make bench-phase1         # 可选
```

- Unit path：sibling `../nextPas/core`，覆盖变量 **`NEXTPAS_CORE`**（不写死家目录）。  
- **禁止** code888 直链 libgit2 / 平台 HTTP / 厂商 SDK / 第二套 test·bench。  
- 通用缺口 → **反哺 nextpas.core**（bridge 流程），不在 code888 长期分叉。

---

## 6. 文档维护规则

| 变更 | 改哪里 |
|------|--------|
| 「下一刀」/ Phase 状态 | **只改本文件** §0 + §1 |
| 新决策 Dn | design-conventions §7 + 模块 CONTRACT + discussion-roadmap 档案一行 |
| 开新 Phase 实现 | 新建/写满 `phaseN.md`，本表「详文」列链过去 |
| 关闭 Phase | `phaseN` 检查单 + 本表 DONE + 根 README 站位一行 |
| 模块 API | **CONTRACT**（本文件不写字段表） |

**权威优先级（进度相关）：**  
`ROADMAP`（本文件） > `phaseN.md` > 模块 README 中的「Phase」口头描述。

---

## 7. 修订

- 2026-07-30：初版。P0/P1 DONE；下一刀 1.x；建立 phase1x / phase2 详文。  
