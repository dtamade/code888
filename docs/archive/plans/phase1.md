# code888 Phase 1 计划（窄 DoD）

> **状态：DONE（S0–S3 竖切可验证）**  
> 原则：契约是 **target**；本 Phase 只交付 **可验证竖切**。  
> 上游：[`phase0.md`](./phase0.md)（文档基线 DONE）· [`../design-conventions.md`](../../design-conventions.md) §7（D1–D28）· [`discussion-roadmap.md`](../../plans/discussion-roadmap.md)  
> **测试** = `nextpas.core.test`；**基准** = `nextpas.core.bench`（禁止手写 assert 主路径）。

---

## 1. 一句话目标

> **能编译、能 `version`/`--help`、能用 FakeProvider 空转一轮 Turn（内存 Session）——仍不能真 chat、不要 TUI 产品面。**

---

## 2. 完成定义（DoD）— 必须全部满足

| # | 条件 | 说明 |
|---|------|------|
| D1 | **可编译** | `Makefile`（或等价）能编过最小 program；unit path 指向 sibling `nextPas/core/src`（**不写死**家目录绝对路径） |
| D2 | **cli 最小面** | `code888 version` → 退出 0；`code888 --help`（或无参帮助）→ 退出 0；未知子命令 → 退出 **1** |
| D3 | **protocol 最小类型** | 可独立编译的 `Message` / `Part`（至少 text）/ `Event`（五字段）符号存在 |
| D4 | **FakeProvider** | 实现 `TLLMProvider` 四方法；可注册/Resolve；**无网络**；流可读至 EOF |
| D5 | **runtime 空转** | `BindSession` + `RunTurnText`（或等价）在内存 Session 上跑通：Idle→…→Completing/Idle（允许简化状态子集，但 **禁止** 非法跳跃当成功） |
| D6 | **边界不破** | runtime/cli **不** `uses` 业务 git/fs 当主路径；**不**公开 code888 HttpClient；不直连公网 LLM |
| D7 | **门测子集绿** | 见 §5 必绿 TC 列表（实现级或编译/桩级，与仓库测试入口一致） |

**Phase 1 成功叙事：**  
「文档 Phase 0 + 可运行空壳竖切」——**不是**「D22–D28 全表实现」。

---

## 3. 非目标（明确排除）

下列即使 CONTRACT 已写，**也不**计入 Phase 1 DoD：

| 排除项 | 相关决策 | 归入 |
|--------|----------|------|
| 真网 OpenAI / Claude | D28 | Phase 2 |
| mock 双 vendor 全套 TC-D28 | D28 | Phase 2（可预研，不阻塞 P1） |
| `events.jsonl` 完整落盘 / resume | D19 / D23 | Phase 1.x 或紧随 P1 的小切片（见 §6 可选） |
| `-c/-r/-s` 全语义落地 | D23 | 解析可桩；真 Load 后移 |
| server lsp stdio / daemon / Session 池 | D24 | Phase 1 后或独立切片 |
| tools 真执行（ReadFile/Write/Exec…） | D25 | Phase 3 |
| worktree create/apply L1+L2 | D26 | Phase 4 |
| TUI slash / picker / 代码编辑器向 | D27 | Phase 6；此前仅 core.tui **能力对照**（§7） |
| transport 工厂 | D18 YAGNI | 更后 |
| 新 Dn 决策 | — | 默认冻结窗口，除非发现契约真矛盾 |

---

## 4. 竖切切片（实现顺序）

按顺序做；**前一切未绿不开始后一切大范围铺 module**。

### S0 — 工具链

| 项 | 内容 |
|----|------|
| 产出 | `Makefile`（或 `just`/`script`）+ unit/include path 约定文档一句 |
| 指向 | `../nextPas/core/src`（相对仓库根的 sibling，可覆盖变量如 `NEXTPAS_CORE`） |
| 验证 | 空 `program` 能 `uses` 一个无害 core unit **或** 仅编过自有 unit |
| 文档 | 路径规则已在 `nextpas-core-bridge`；此处只落地构建 |

### S1 — protocol 最小

| 项 | 内容 |
|----|------|
| 产出 | `code888.protocol`（或拆分 base）最小类型 |
| 必选类型 | `Part`（至少 text）、`Message`、`Event`（id/ts/source/kind/payload） |
| 验证 | 独立编译；可选极简构造/round-trip 测 |
| 对齐 | D20 子集（不必一次上齐 tool_use 全路径） |

### S2 — FakeProvider + runtime 空转

| 项 | 内容 |
|----|------|
| 产出 | `FakeProvider`；`runtime` 最小 FSM + `BindSession` + `RunTurnText` |
| Session | **内存即可**（AppendEvent 可先只改内存轨） |
| 验证 | 一次用户文本 → Fake 流 → 状态回到 Idle/Completing；Cancel 烟测可选 |
| 对齐 | D21 / D22；**禁止**为空转引入真 HTTP |

### S3 — cli 入口

| 项 | 内容 |
|----|------|
| 产出 | `RunCli`：`version` / help / 未知命令退出码 |
| 可选 | `analyze` **解析成功 + 执行桩退出 2**（D22） |
| 验证 | 手工或脚本：`version`→0，坏子命令→1 |
| 对齐 | D22；与 S2 的连接可后置（`analyze` 真跑 Turn 算 S3+） |

### 建议合并节奏

- **Milestone A** = S0 + S1 绿  
- **Milestone B** = A + S2 绿（空转竖切）  
- **Milestone C** = B + S3 绿 → **Phase 1 关闭**

---

## 5. 与 focused-gate 的对应（必绿子集）

> 完整 gate 是模块长期门槛；Phase 1 只要求下列 **子集** 有实现或显式 skip-with-reason（禁止静默假装绿）。

### 5.1 必绿 / 必有实现支撑

| 模块 | 用例意向（名称以各 gate 为准） | 备注 |
|------|--------------------------------|------|
| protocol | TC-COMPILE-* 核心类型存在 | S1 |
| provider | TC-D22-001/002/004（Fake 四方法、流 EOF、可注册） | S2 |
| runtime | TC-COMPILE 状态枚举；合法 Turn 路径烟测；Cancel≠丢（内存级） | S2；可简化状态数但不可「乱跳当成功」 |
| cli | version/help 成功退出；未知命令退出 1 | S3 |

### 5.2 明确不要求 Phase 1 绿

| 模块 | 例 | 原因 |
|------|-----|------|
| provider | TC-D28-* | Phase 2 |
| tui | TC-D27-* | Phase 6 |
| session | 完整 jsonl Load/Corrupt | 落盘后置 |
| server | daemon / 多 Session 池 | D24 后置 |
| tools / worktree | D25/D26 全表 | Phase 3/4 |

### 5.3 测试 / 基准入口（已落地）

```text
make test-phase1          # nextpas.core.test · tests/phase1/test_phase1.lpr
make bench-phase1         # nextpas.core.bench · benchmarks/phase1/bench_phase1.lpr
make code888              # CLI 二进制
make version / make help
```

- 测试：`TTestSuite` + `Check` / `CheckEqual` / `CheckTrue`（`uses nextpas.core.test`）  
- 基准：`TBenchSuite` + `IBenchContext`（`uses nextpas.core.bench`）  
- `NEXTPAS_CORE` 可覆盖 sibling 路径；默认 `../nextPas/core`  

Phase 1 关闭：`make test-phase1` 必须可重复通过；`make bench-phase1` 为可选性能基线（短跑默认 200ms）。

---

## 6. 已升格的后续（不进 P1 DoD）

下列原「可选紧随」已升格为正式里程碑，**勿再当 P1 尾巴 mixed commit**：

| 原切片 | 现归属 | 详文 |
|--------|--------|------|
| S4a–S4c 落盘 / `-r` | **Phase 1.x** | [`phase1x.md`](../../plans/phase1x.md) |
| S5 OpenAI mock SSE | **Phase 2** | [`phase2.md`](../../plans/phase2.md) |

总进度：[`ROADMAP.md`](../../plans/ROADMAP.md)。

---

## 7. 写代码前的只读作业

| 作业 | 产出 | 状态 |
|------|------|------|
| **core.http 对照** | [core-http-gap.md](../../plans/core-http-gap.md) | **DONE**（2026-07-30） |
| **core.tui 对照** | [core-tui-gap.md](../../plans/core-tui-gap.md) | **DONE**（2026-07-30） |
| **密钥约定** | [env-secrets-draft.md](../../plans/env-secrets-draft.md) | **DONE** 草案 |

缺 core 能力 → 记反哺候选（bridge 流程），**禁止**在 code888 先做第二套 HTTP/TUI。

**对照要点（勿跳过原文）：**

- HTTP：传输够用；**SSE 仅服务端写端** → Phase 2 需客户端解析（反哺候选 H1）。**P1 Fake 不依赖 HTTP。**  
- TUI：ext/full 已覆盖列表/虚拟列表/多行编辑/Markdown/语法高亮；D27 主要是 **粘合层**，非缺框架。**P1 不实现 TUI。**  

---

## 8. 决策冻结窗口

- Phase 1 进行期间：**默认不加 D29+**  
- 发现 CONTRACT 矛盾：先最小修订契约 + 本文件 DoD，再改代码  
- 产品加码（「先做 TUI」）：须显式改本文件 DoD，并接受里程碑延期  

---

## 9. 风险与缓解

| 风险 | 缓解 |
|------|------|
| 按 14 模块铺空 shell | 只做 S0–S3 竖切涉及的 unit |
| Fake 过假，Phase 2 重写 | Fake 流形状尽量接近「Part/delta 抽象」，与 D28 对上形状一致 |
| 过早落盘/复杂 FSM | 内存 Session + 状态子集；非法跳跃仍要测 |
| core 路径因机器而异 | `NEXTPAS_CORE` 类变量；文档只写 sibling 约定 |
| DoD 被膨胀 | §3 非目标表；关闭 P1 时对照 §2 清单勾选 |

---

## 10. 关闭检查单（Phase 1 Done）

- [x] S0 构建可重复（`Makefile` + `NEXTPAS_CORE`）  
- [x] S1 protocol 最小类型可编译  
- [x] S2 Fake + BindSession + RunTurnText 空转（`make test-phase1`）  
- [x] S3 `version` / help / 未知命令退出码符合 D22  
- [x] §5.1 必绿子集通过（`nextpas.core.test`）  
- [x] §3 非目标无一项被误当成 P1 交付  
- [x] 本文件状态 → **DONE**；基准入口 `make bench-phase1`  

---

## 11. 相关文档

| 文档 | 用途 |
|------|------|
| [phase0.md](./phase0.md) | 文档基线 |
| [discussion-roadmap.md](../../plans/discussion-roadmap.md) | 定型史 |
| [../design-conventions.md](../../design-conventions.md) | D* / Phase 总表 |
| [../nextpas-core-bridge.md](../../nextpas-core-bridge.md) | core 路径与反哺 |
| [../cli/CONTRACT.md](../../cli/CONTRACT.md) | D22/D23 |
| [../runtime/CONTRACT.md](../../runtime/CONTRACT.md) | D21 |
| [../provider/CONTRACT.md](../../provider/CONTRACT.md) | D22/D28 |
| [../protocol/CONTRACT.md](../../protocol/CONTRACT.md) | D20 |
| 各 `tests/focused-gate.md` | 长期门槛；P1 只用子集 |

---

**下一跳：** 见 [`ROADMAP.md`](../../plans/ROADMAP.md)（默认 **Phase 1.x**）。  
**不要：** 并行开工 TUI 全产品面、双 vendor 真网、worktree apply；**不要**手写第二套 test/bench 框架。
