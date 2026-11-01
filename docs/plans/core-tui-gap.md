# nextpas.core.tui × code888 能力对照

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **只读审计**（[phase1.md](../archive/plans/phase1.md) §7）· 2026-07-30  
> 源：`~/projects/nextPas/core/docs/tui/{README,CONTRACT,WIDGET_CATALOG}.md` + `core/src/nextpas.core.tui*.pas`  
> 消费方：code888 **tui**（D10 / D27）  
> **禁止**在 code888 再实现第二套 TUI/编辑器内核；缺口 **反哺** core。

---

## 1. 结论摘要

| 结论 | 说明 |
|------|------|
| **Phase 1** | **不实现** code888.tui 产品面（phase1 非目标）。本表服务 Phase 6 与反哺规划。 |
| **能力面** | core 已很强：分层 facade（core / **ext** / full）、列表/滚动/虚拟列表、单行+多行编辑、Markdown、Diff、命令面板、语法高亮、App 主循环。 |
| **D27 可达性** | 大部分 Phase6 面可用 **组合现有 widget** 完成；缺的是 **agent 会话语义粘合**（Snapshot→行模型、slash→runtime），不是缺终端框架。 |
| **Facade 选择** | 新应用默认 **`nextpas.core.tui.ext`**（官方 README）；`full` 为 migration/advanced；默认 `tui` 仅正确性最小集。 |
| **反哺重点** | 少造控件；多补 **agent 场景下的性能与 API 摩擦**（大 Markdown+代码、流式追加行、IME 等）→ 回 core。 |

---

## 2. code888 D27 需要什么

| 需求 | Phase | 说明 |
|------|-------|------|
| 消息列表 + 滚动 | 6 | 长会话、流式追加 |
| 代码块 / Markdown 渲染 | 6 | 高性能代码展示 |
| 多行输入 / 编辑器向 | 6 | 光标、选区、撤销 |
| 状态栏 | 6 | state / budget / session |
| 完整 slash | 6 | 解析在 code888；UI 可用 palette |
| 会话 picker | 6 | 列表选择 → load |
| 主循环 / 焦点 / 尺寸 | 6 | App + 事件 |
| Agent 发令 | 6 | **仅** runtime，非 core 职责 |

---

## 3. core 分层与已有能力

### 3.1 Facade（官方约定）

| Facade | 用途 | code888 建议 |
|--------|------|----------------|
| `nextpas.core.tui` | 正确性优先最小控件 | 仅极简实验 |
| **`nextpas.core.tui.ext`** | App、theme、ScrollView、Modal、Dialog、Split、Select… | **默认正式依赖** |
| `nextpas.core.tui.full` | 广义 catalog / 迁移 | 按需：Markdown、VirtualList、InputEditor、DiffView、CommandPalette… |
| `experimental` | 协议向能力 | 慎用 |

### 3.2 与 D27 的映射（已有 → 直接用）

| D27 需求 | core 已有 | Facade |
|----------|-----------|--------|
| 单行输入 | `TInput` / `IInput` | core |
| 多行编辑 + undo/redo | `TInputEditor` / `IInputEditor` | **full** |
| 垂直列表 + 高亮 | `TListWidget` | core |
| 大列表窗口化 | `TVirtualList` | **full** |
| 滚动视口 | `TScrollView` | **ext** |
| 文本块 | `TParagraph` / `TBlock` | core |
| Markdown 渲染 | `TMarkdown` | **full** |
| 语法高亮 | `tui.widget.syntax`（`IHighlighter` / Pascal 等） | 源码存在；与 Markdown 代码围栏集成需验证 |
| 状态栏 | `TStatusBar` | full |
| 命令面板 / 模糊 | `TCommandPalette` | full（slash 可借用交互，语义在 code888） |
| 对话框 / 模态 | `TDialog` / `TModal` | ext |
| 左右分栏 | `TSplitPane` | ext |
| Diff | `TDiffView` | full（后移产品可先纯文本） |
| 主循环 | `TApp` / screens / focus / frame budget | **ext** |
| 聊天主题色 | `TChatTheme` | ext |
| 测试后端 | `tui.backend.test` | 门测 |

权威：`WIDGET_CATALOG.md`、`CONTRACT.md`（模块 maintenance idle / 主线封板，以 catalog 为准）。

---

## 4. 缺口与归属

| 缺口 | 严重度 | 建议归属 | 说明 |
|------|--------|----------|------|
| **Snapshot → 聊天气泡/行模型** | 高（产品） | **code888.tui** | Message/Part 语义；不进 core |
| **slash 语义表 → TuiCommand → runtime** | 高 | **code888.tui** | D27/D21 |
| **流式追加时列表增量刷新约定** | 中 | 先 code888 策略；卡性能再反哺 VirtualList/ScrollView API | core 已有 VirtualList，可能只缺用法/示例 |
| **Markdown 内代码围栏 + Highlighter 一站式** | 中 | 评估 **反哺** full/Markdown 或独立 helper | 避免 code888 手搓 token 上色 |
| **IME / 复杂输入法** | 中–高（区域） | **core.tui.input** 反哺 | 编辑器向刚需；先查 platform 输入现状 |
| **选区 / 终端原生选择冲突** | 低–中 | core 已有策略（CONTRACT 提 editor 路径默认 off） | 跟 core 约定，不复制 |
| Agent 专用「工具调用卡片」控件 | 低 | code888 用 Block+Paragraph 组合 | 勿过早进 core |
| 完整 IDE 级 LSP 内嵌编辑 | 低（D27 后移） | 非目标 | — |

---

## 5. 按 Phase 怎么用

### Phase 1

```text
不实现 code888.tui。
本文件 + core 文档只读即可。
```

### Phase 6（D27）建议依赖

```text
uses
  nextpas.core.tui.ext,    // App, ScrollView, 布局
  nextpas.core.tui.full;   // 若需要 Markdown / VirtualList / InputEditor / Palette
```

**最小竖切（若将来拆 Phase6 MVP，仍可比 D27 全表窄）：**

1. `TApp` + `TStatusBar` + `TScrollView`/`TVirtualList` 消息区 + `TInput` 单行  
2. 再升级 `TInputEditor`、Markdown、slash/palette、picker  

与 phase1 精神一致：**契约 target 全，交付可再窄**——但 D27 已选完整 slash+picker，Phase 6 DoD 应单独写窄/宽，避免一次做完编辑器宇宙。

---

## 6. 反哺候选清单（给 nextPas/core）

| ID | 候选 | 动机 | 优先级 |
|----|------|------|--------|
| T1 | Markdown **fenced code** + `IHighlighter` 集成示例/API | agent 日志全是代码块 | P1（Phase 6 前） |
| T2 | 流式/追加场景下 VirtualList **尾部 stick** 与性能说明 | 推理中狂刷 | P1 |
| T3 | IME / 宽字符光标边界加固 | 中文输入 | 按平台痛点 |
| T4 | 将常用「chat 布局」升到 ext 示例（非 agent 类型） | 多项目复用 | P2 |
| T5 | 文档：新 app 默认 ext+按需 full 的 cookbook | 降选错 facade | P2 |

**不要反哺：** `Session` / `ToolCall` / slash 业务表 / runtime 命令。

---

## 7. 对 code888 的直接建议

1. **依赖声明**：registry 已写 `nextpas.core.tui + runtime`；实现时 **ext 为默认**，full 按控件表引入。  
2. **产品骨架**：以 [`../tui/CONTRACT.md`](../tui/CONTRACT.md) §4 为准（三区、Dispatch、scrollback 块、slash）；可选灵感见 [`../archive/tui/DESIGN-FROM-GROK.md`](../archive/tui/DESIGN-FROM-GROK.md)。 
3. **粘合层要薄**：Snapshot 投影 + Effect→runtime；绘制交给 core。  
4. **性能**：大会话优先 `TVirtualList`；流式 stick 见反哺 T2。  
5. **门测**：`backend.test` + TC-D27。  
6. **禁止** `code888.tui.engine` 私有框架；缺口反哺 core.tui。
---

## 8. 相关

| 文档 | 用途 |
|------|------|
| [phase1.md](../archive/plans/phase1.md) | P1 非目标含 TUI |
| [core-http-gap.md](./core-http-gap.md) | HTTP 对照 |
| [../tui/CONTRACT.md](../tui/CONTRACT.md) | D27 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 反哺流程 |
| `nextPas/core/docs/tui/WIDGET_CATALOG.md` | 控件权威 |
| `nextPas/core/docs/tui/CONTRACT.md` | core 契约 |

---

## 9. E-EDITOR3 能力登记（E3-T10，2026-10-19）

> 本节只登记条目与到达条件；四要素审计（能力名 / core 现状含 grep 输出 / 立项门测名 + pin 三要素 / 消费面）与决策书全文的单源 = [nextpas-core-bridge.md §6.12](../nextpas-core-bridge.md)（标记 `E3-CORE1`/`E3-CORE2`/`E3-DEC`），此处不复制。

| ID | 候选 | 动机 | 到达条件 | 优先级 |
|----|------|------|----------|--------|
| E3-CORE1 | `IInputEditor.InsertChar` 放行 `#9`（Tab 白名单） | E-EDITOR3 F1：编辑页 Tab 现为 no-op（`Cp < 32 → Exit`）；core 反哺是 E3-T1 开工硬门 | core 合入 `origin/main`（在途分支 `task/code888-core-tab-20261019` @ `72457e5983`，含 `InsertChar Tab whitelist` 门测）+ `make core-record` + 缺省检出更新 + 本仓 `make check-core` 绿 | P1 |
| E3-CORE2 | 多光标 + 代码折叠内核面（`IInputEditor`） | E-EDITOR3 F12 core 子项 / DQ4：单 caret 单选区，折叠零命中；app 禁第二套引擎 | **2026-11-01 起由 `docs/tui/remediation.md` T5.1（多光标）/ T5.2（折叠）承接**；旧「登记不落码」SUPERSEDED。core 三仓对照后立项 + 门测名落定 + pin 三要素齐全 | P2 |
| E3-VOCAB | 词表 append-only 扩词（`tkFunction`/`tkParameter` 等） | E-EDITOR3 F17：9 值粒度粗；三仓均以 scope 树为真源，core 无 AST | ① E3-T8 属性层稳定；② ≥2 个真实消费方需要区分；③ core 侧判定规则冻结且仅尾部追加 | P2（条件做，结论 = 不做） |
| E3-PAIR | 自动配对（autopair / `InsertPair`） | E-EDITOR3 F31：审出补记，core 无 pairing 契约 | **app 已落（E6-A，2026-10-31，CONTRACT §57）**；core 契约仍无，但不再阻塞编辑页。旧排除理由 SUPERSEDED | — |

