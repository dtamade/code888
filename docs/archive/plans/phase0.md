# code888 Phase 0 完成清单（已冻结）

> **状态：DONE（文档阶段）**  
> 目标：边界清晰、契约可读、依赖可编译指向 core — **不要求能 chat**。  
> 定型过程：[`discussion-roadmap.md`](../../plans/discussion-roadmap.md)  
> 决策权威：[`../design-conventions.md`](../../design-conventions.md) §7（**D1–D28**）

---

## 1. 阶段目标（达成情况）

| # | 目标 | 状态 |
|---|------|------|
| 1 | 模块划分合理 | DONE — 五平面 + module-registry |
| 2 | 契约/文档/设计足够好 | DONE — 14 模块四件套 + 总纲 |
| 3 | 依赖可编译指向 core | DONE — nextpas-core-bridge 路径与对照表 |
| 4 | 每模块 CONTRACT + README + 测试门 | DONE — 含 ARCHITECTURE + focused-gate（非占位） |
| 5 | 无补丁跨模块逻辑（契约约束） | DONE — 各 CONTRACT 开发契约 + D* |

---

## 2. 交付物清单

### 2.1 总纲与桥接

| 文档 | 用途 |
|------|------|
| [`../design-conventions.md`](../../design-conventions.md) | 信条、布局、文档契约、**D1–D28**、Phase 索引 |
| [`../module-registry.md`](../../module-registry.md) | 模块 owner、允许依赖、truth level |
| [`../architecture/overview.md`](../../architecture/overview.md) | 五平面总图 |
| [`../nextpas-core-bridge.md`](../../nextpas-core-bridge.md) | nextpas.core 路径、出站通道 D18、反哺 |
| [`../reference-codebases.md`](../../reference-codebases.md) | 可选灵感附录（非依赖） |
| [`discussion-roadmap.md`](../../plans/discussion-roadmap.md) | 定型轮次 0–8 与结论摘要 |

### 2.2 模块四件套（14）

每个模块具备：`README.md` · `CONTRACT.md` · `ARCHITECTURE.md` · `tests/focused-gate.md`

| 模块 | 关键冻结 |
|------|----------|
| protocol | D5/D6/D7/**D20** |
| runtime | D1/**D21** |
| session | **D19**/D21 |
| workspace（+ git / worktree / permission） | D11–D16/**D25**/**D26** |
| tools | D2/**D25** |
| hooks / config | 边界与 core 对照 |
| tui | D10/**D27** |
| provider | D18/**D22**/**D28** |
| cli | D22/**D23** |
| server | **D24** |

### 2.3 明确不在 Phase 0

- 可运行 chat / 真 LLM 调用  
- `src/` 业务实现（属 Phase 1+）  
- **D27/D28 已契约冻结**；实现分别属 Phase 6 / Phase 2（非「未定型」）

---

## 3. 决策表索引（D18–D28 摘要）

| ID | 一句话 |
|----|--------|
| D18 | 出站=语义通道；禁止 code888 第二套 HttpClient；HTTP→nextpas.core |
| D19 | `~/.code888` + `sessions/<workspace-key>/<id>/`；权威 `events.jsonl` |
| D20 | Part 五件套；Event 五字段；一行一 Event |
| D21 | Runtime 持有 Session；RunTurnText/Message；深快照；Cancel 不删盘/树 |
| D22 | FakeProvider + ReplayProvider；CLI version/help 必达 |
| D23 | `-c` / `-r` / `-s` 会话旗标 |
| D24 | Server stdio+daemon；多 Session 池+sessionId；CLI+LSP 双路径 |
| D25 | Tools Phase3 最小目录（含 WriteFile、Exec 可桩） |
| D26 | worktree：L1+L2 Phase4 必达；isolation 默认 none；`.code888/worktrees/` |
| D27 | TUI：runtime 发令 + core.tui 高性能呈现/反哺；Phase6 slash+picker |
| D28 | Phase2 真流式：OpenAI 兼容 + Claude 必达；vendor 内解析流 |

完整条文见 design-conventions §7。

---

## 4. Phase 0 完成定义（核对）

- [x] 边界清晰（五平面 + 禁止项 + bridge）  
- [x] 契约可读（主路径 CONTRACT 可驱动实现）  
- [x] 依赖朝 core 有文档（不写死绝对路径）  
- [x] D1–D28 在总决策表与模块契约可追溯  
- [x] 最小可编译空壳 — **Phase 1 DONE**（`make code888` / `make test-phase1`）

---

## 5. 后续实现（已不在 Phase 0）

| 阶段 | 状态 | 详文 |
|------|------|------|
| Phase 1 空壳 | **DONE** | [`phase1.md`](./phase1.md) |
| Phase 1.x 落盘 | NEXT | [`phase1x.md`](../../plans/phase1x.md) |
| Phase 2+ | 见总表 | **[`ROADMAP.md`](../../plans/ROADMAP.md)** |

总 Phase 索引：ROADMAP + design-conventions §9。

---

## 6. 修订规则

- Phase 0 范围变更：改本文件 + design-conventions §8  
- 新决策 Dn：写入 design-conventions §7 + 对应 CONTRACT + discussion-roadmap（档案）  
- **实现排期 / 下一刀：** 只改 [`ROADMAP.md`](../../plans/ROADMAP.md)  
- 本清单与磁盘不一致时，以 **CONTRACT + §7 决策表** 为准，并回写本文件  

---

**Phase 0 文档阶段关闭。** 实现进度见 [`ROADMAP.md`](../../plans/ROADMAP.md)。
