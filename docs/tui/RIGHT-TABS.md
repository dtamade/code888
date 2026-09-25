# 右栏 tab 细化 spec（RIGHT-TABS）

> 状态：设计 spec（非契约）· 视觉定稿 `design/design4-tokyonight.json` 右栏 `x=120-151 / y=1-35`
> 关联：`DESIGN-THREE-COLUMN.md §6-§7`（现状与缺口）· `tui/CONTRACT.md §4`（三带，不承载对话语义）
> `tui/LAYOUT.md §4`（右栏启用/开关/数据源）· `tui/VIEWS.md`（面板栈/块渲染）· `tui/WORKBENCH.md §6`（右栏分工）
> 进度权威：`docs/plans/ROADMAP.md §1.3`

## 1. 目标与非目标

- 目标：右 31 列 tab 栏，`文件 / 变更 / 待办` 三页，一次只显示一页，计数在 tab 头。
- 非目标：左树、中栏队列 dock、轮次 hover 卡，本 spec 不定。
- 右栏只读展示，不承载对话语义，不改变消息流（`CONTRACT.md §4`）。

## 2. 几何（对 design4 行号）

```text
y=01 │ 文件 变更 3 待办 2/5 │  tab 头：活动 Text BOLD，非活动 Dim
y=02 ├ … ┤                   横规则
y=03 …   │                   页内容区起
y=35 … ╯                   底规则
```

- 右栏内宽 30 格（`x=121-150`），tab 头 `文件` 活动态，其余 `Dim`。
- 现状 `y=3-34` 空（实测 32 行零内容），本 spec 定三页各填什么。
- 启用条件与开关走 `LAYOUT.md §4`：容纳判定 + `/panels` 三态，不足时整体隐藏。

## 3. 三页内容

### 3.1 文件页（默认）

```text
y=03 ▼ src/
y=05 ├─ theme.pas ●        当前文件 + 流式点
y=06 ├─ view.pas
y=07 └─ app.pas
y=08 ▼ tests/
y=09 └─ test_theme.pas
y=11 theme.pas M +12       git 徽标 inline
y=12 view.pas M +3
y=14 tab 切换 · Enter 打开  操作提示
```

- 树线 `├─ / └─`，引导线用线色档，目录 `Soft`，文件 `Text/Dim`。
- 当前文件 `Text` + `● Ok`，其余 `Dim`。
- git 徽标 inline 显示（`M +12`），不另起面板。

### 3.2 变更页（占位，design4 未 mock）

- 头：`变更 3`，`M theme +12 / M view +3 / A bench +88`。
- 数据源走桥内 `IWorkspaceRead.DiffQuery` 只读面，失败收敛不抛。
- 打开走 `/review` 变更复核语义（`CONTRACT.md §4.1`），本 spec 只定列表行。

### 3.3 待办页（占位，design4 未 mock）

- 头：`待办 2/5`，`● 接线 verdict / 写 DESIGN 对照 / ○ 跑门禁回归`。
- 数据源走 Todo 面（`VIEWS.md` / `WORKBENCH.md §6`），只读展示。
- 勾选交互走工作台，不在右栏做编辑。

## 4. 数据源（只读）

| 页 | 数据 | 落点 |
|---|---|---|
| 文件 | 目录树 + 当前文件 + git 徽标 | `file_tree` widget（`DESIGN.md §4`）+ 桥内只读面 |
| 变更 | `DiffWorkingTree('HEAD')` 文件分组 | `code888.tui.review` + `IWorkspaceRead.DiffQuery` |
| 待办 | Todo 列表 | `VIEWS.md` Todo 面 + 工作台 |

- 右栏无焦点、无 Tab 循环（`LAYOUT.md §4.4`），只读面板。
- 空数据面板隐藏（Budget 为零隐藏、Tools 无调用隐藏，同规则适用）。

## 5. 三仓对照（§0.3）

| 对照 | 形态 | 借鉴 / 拒绝 |
|---|---|---|
| opencode sidebar 插件槽 | `sidebar_content` 插件槽：files / todo / lsp / mcp / context，固定宽 42，`auto/hide` 三态 | 借鉴三态开关与插件槽形状；拒绝固定 42 与插件动态注册，code888 固定三页 + 弹性宽 |
| codex `side_by_side_layout_widths` | 最小门槛 + 不足则不并排 | 借鉴门槛启发式；拒绝运行时测量，code888 纯函数 rect |
| grok 单列 | 无侧栏，宽屏不利用 | 借鉴内容不拉伸哲学；拒绝宽屏浪费，code888 右栏只在容纳成功时启用 |

差异点：code888 右栏是固定三页 tab + 弹性宽 + 纯函数布局，三家或固定宽或无侧栏。

## 6. 切片与验收

- 实现只落 `code888.tui` 一个模块：面板函数独立 + `/panels` 开关。
- 门测放 `tests/tui`：面板数据、隐藏规则、开关、空态隐藏。
- 视觉验收对右 31 列：`y=1` tab 头，文件页 `y=3-14`，变更/待办页另行 mock 后对行。
