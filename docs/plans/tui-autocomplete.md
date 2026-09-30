# TUI 主输入框智能补全（S33）— 计划

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**DONE（2026-08-11，提交 8f414ba + 0462adb）**。登记：ROADMAP M13「S33/S33b」。
> 需求来源：用户临时需求（主输入框自动提示补全：`/命令` 提示与补全、地址路径补全、与最近工作台菜单融合）。

## 0. 需求补充 2（S33b）：提示词优化命令 `/optimize`

> 2026-08-11 追加（用户临时需求 2）。实施顺序：S33 补全 → S33b 优化。

- **位置**：slash 菜单（sgRun 组，`/optimize`，图标 `✦`，描述「优化提示词」）
- **行为**：composer 非空时执行 → 把**当前输入框内容**经模型优化 → **回填 composer**（替换原文，IInputEditor Undo 可撤销）
- **边界**：
  - 走既有 provider 链路（bridge 新方法 `OptimizePrompt(AText)` → completion 一回合，固定系统提示「你是提示词优化器…」）；TUI 不直连模型（CONTRACT §6）
  - 运行中显示**进行中状态**（composer 上缘小条或 hint）；失败静默保留原文 + hint 报错
  - 空 composer 时命令置灰/提示「先输入内容」
  - 与补全面板互斥（优化期间不弹补全）
- **验收**：slash 菜单含 `/optimize`；冒烟：输入劣质提示词 → `/optimize` → 模型回写优化文本（fake provider 返回固定优化版）；Undo 恢复原文

## 1. 需求解读

主输入框（composer，core `IInputEditor`）在**输入过程中自动弹出候选面板**，候选融合三类来源：

1. **`/` 命令**：slash 命令提示与补全（现有 S18 分组菜单保留其 Enter 执行语义，不迁移）
2. **路径**：文件/目录地址补全（`./`、`../`、`~/`、绝对路径、词内含 `/`）
3. **最近工作台**：最近会话（标题/消息数/更新序）融合进同一面板；`/resume` 的会话 picker（S24/26/31）保持不变，两者共享同一数据（`ListRecent`）

面板交互：↑↓ 选择、**Tab 补全**（优先级高于切子视图）、Esc 关闭、Enter 保持提交语义。

## 2. 三家对照（关键设计 · 强制）

| 仓 | 实现 | 借鉴 / 拒绝 |
|----|------|-------------|
| `~/projects/codex` | `bottom_pane/chat_composer/popup_state.rs`：**多 popup 数据源**（Command/FileSearch/MentionV2/Skill）由**单活跃 popup 状态机**统一管理；DismissedToken 做词条级忽略（token+查询+出现序标识） | **借鉴**：单活跃补全面板 + 多数据源融合；词条级「本次输入忽略」语义简化引入（不实现 occurrence 序号，采纳「每次编辑重新解析」）。数据源注入与 UI 分离 |
| `~/projects/opencode` | 无输入框自动补全实现（仅工具/路由等业务自动补全） | **拒绝**（无对照价值） |
| `~/projects/grok-build` | 无 TUI 输入补全实现 | **拒绝**（无对照价值） |

**关键决策**：

- **D1 统一面板 vs 分散菜单**：slash 菜单（Enter=执行命令，语义专属）保持原样；新「自动补齐面板」面向一般文本（命令/路径/会话候选可选）。打开优先级：`RecentOpen` > `SlashMenu` > `Completion`，互斥不叠层。
- **D2 Tab 语义**：自动面板有候选时 Tab=补全选中项（沉浸输入优先）；无候选回落 `taSubviewNext`（切右栏子视图）。与 S20 子视图切换并存不冲突。
- **D3 路径 IO 边界**：TUI 纯函数层不得直接碰 fs（CONTRACT §6 不变量 2/3）。目录条目经 **bridge 单向注入**（与 `SetRecentPicker` 同模式）：loop 在面板需刷新时调 `IRuntimePort.ListDir(path)` → 注入 `SetCompletionPaths`。**同步单层列举 + 命中目录时加深一层**（`a/b/` → 增列 `a/` 内容），条目 ≤ 500。
- **D4 补全写出**：Tab/选择后**覆盖当前 token**（caret 左侧连续 word），目录项尾追加 `/` 便于继续输入；命令项尾补空格。
- **D5 Esc/关闭**：Esc 仅关面板不撤销输入；无候选自动隐藏；Enter 提交时静默清面板。

## 3. 模块与契约增量（CONTRACT §7 交互语义新增）

新模块 `code888.tui.complete`（纯函数层，无 IO，可单测）：

```
ExtractCompletionToken(const AText: string; ACaret: Integer; out AToken, APrefix: string;
  out AKind: TCompletionTokenKind)   // ktNone / ktCommand (/…) / ktPath (./ ../ ~/ / 词内/)
TuiCompletionBuild(AEntries: array of TCompletionEntry; const AFilter: string;
  out ASorted: TCompletionEntryArray)  // 匹配+排序：前缀>子串；源优先级 命令>路径>会话；同分更短优先
TuiCompletionTab(AText, ACaret, AEntry): (NewText, NewCaret)  // 覆盖 token
```

`TCompletionEntry = record Source: TCompletionSource; Text: string; Detail: string; end`
（Source: csCommand / csPath / csSession；Text=补全文本；Detail=右侧元信息）

`TuiSession` 增量（状态+交互+渲染）：

- 状态：`CompletionOpen / CompletionSel / FCompletionEntries / FCompletionFiltered / FCompletionDir`（路径缓存，防每键重拉）
- 交互：kcChar/kcBackspace 后重建候选（纯函数筛，不发 IO）；kcUp/kcDown 面板内移动（面板开时优先）；kcTab → 有候选补全，否则回落；kcEsc 关
- 渲染：`RenderCompletion`（复用小弹层盒样式；分组头 命令/路径/会话；选中高亮；Detail 右侧）
- 效果：`efNeedDirList(AArgStr)` → loop → bridge.ListDir → `SetCompletionPaths`（仅路径类 token 触发；一次/前缀变化）

`IRuntimePort` 增量：`function ListDir(const APath: string): TPathEntryArray;`（`TPathEntry = record Name: string; IsDir: Boolean; end`，上限 500，隐藏文件剔除）——TFakeRuntimePort 同增记桶。真实现 `TRuntimeBridge.ListDir` → `code888.workspace` 目录枚举（只读）。

## 4. 实施步骤

1. 纯函数层 `code888.tui.complete` + 门测（token 切分 / 匹配排序 / Tab 覆盖 / 目录加深规则）
2. `TuiSession` 状态+交互+渲染接入（不叠层、Tab 回落、Esc、Enter 静默清）
3. bridge/port `ListDir` 注入链（fake 记桶 + 真实现 workspace 只读列举）
4. `TuiMapKey`/`HandleEvent` 接线（kcTab 优先级、efNeedDirList 出队）
5. 门测：session 增补全交互用例（≥6）+ loop 增 ListDir 效果用例（≥2）
6. `/optimize`（S33b）：slash 表 + dispatch 效果 `efOptimizePrompt` → bridge `OptimizePrompt`（provider completion 一回合）→ 结果回填 editor（Undo 可撤销）+ 进行中 hint + 空输入提示；门测 dispatch/fake 桥 + 冒烟
7. 真终端冒烟（smoke_tui 增补全段：typing `./sm` → Tab → composer 变 `./smoke_tui.py`；`/resa` → Enter 执行 resume 回归；`/optimize` 回填优化文本 + Undo 恢复）
8. ROADMAP M13 S33/S33b 登记 DONE；提交信息 `feat(tui): S33 composer autocomplete + S33b /optimize ...`

## 5. 验收清单

- [x] typing 无前缀不弹面板（纯文本词）
- [x] `/xxx` 显示命令候选（复用 S18 匹配），Tab 补全写入 composer
- [x] `./` `../` `~/` `/abs` `词内/` 激活路径候选；目录项尾部 `/`；深层一次
- [x] 最近会话标题/前缀命中并入面板（Detail 带 msgs/upd）
- [x] ↑↓ 选、Esc 关、Enter 提交、无候选自动隐藏、不叠层
- [x] slash 菜单与 `/resume` picker 行为回归（双轮冒烟）
- [x] `/optimize`：优化回填 + Undo 恢复（一次 Ctrl+Z）+ 运行中提示 + 空输入提示 + fake 冒烟
- [x] 全量门测绿（test_tui_* 现有 31 无回归；+test_complete 5）

## 6. 风险与取舍

- 路径列举为同步 fs IO（≤500 条，单层）：打字帧 < 2ms 预算内；深层递归不做（一次加深）
- 补全候选面板与 IME/粘贴流共存：候选重建只由 kcChar（可打印）与 Backspace 触发
- 「最近工作台」仅含最近会话（无最近命令/最近文件——不在本次范围，后续 S 增量可选）
