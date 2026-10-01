# 右栏 tab 细化 spec（RIGHT-TABS）

> 状态：设计 spec（非契约）· 视觉定稿 `design/design5-tokyonight.json`（文件页）、
> `design/design5-changes-tokyonight.json`（变更页）、`design/design5-todos-tokyonight.json`（待办页），
> 右栏均为 `x=120-151 / y=1-35` 纯列表占满 `y=3-34`
> 关联：`DESIGN-THREE-COLUMN.md §6-§7`（现状与缺口）· `tui/CONTRACT.md §4`（三带，不承载对话语义）
> `tui/LAYOUT.md §4`（右栏启用/开关/数据源）· `tui/VIEWS.md`（面板栈/块渲染）· `tui/WORKBENCH.md §6`（右栏分工）
> 进度权威：`docs/plans/ROADMAP.md §1.3`

## 1. 目标与非目标

- 目标：右 31 列 tab 栏，`文件 / 变更 / 待办` 三页，一次只显示一页，计数在 tab 头。
- 非目标：左树、中栏队列 dock、轮次 hover 卡，本 spec 不定。
- 右栏只读展示，不承载对话语义，不改变消息流（`CONTRACT.md §4`）。
- 文件面单源：状态机/数据源/键路/降级/配额以 `CONTRACT.md §31` 为准，本 spec 行级定稿不变。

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

### 3.1 文件页（默认，design5 纯文件列表占满 `y=3-34`）

```text
y=03 ▼  src/                     文件夹：箭头 Primary BOLD + 名 Soft BOLD + 尾 /，无图标
y=04 ├─（规则行让位）             与 y4 全宽横规则复用，不断线
y=05 ├─ theme.pas  ●             当前文件 Text BOLD + ● Ok BOLD
y=06 ├─ view.pas                 非活动 Dim
y=07 ├─ modal.pas                非活动 Dim
y=08 ├─ render.pas               非活动 Dim
y=09 ├─ session.pas              非活动 Dim
y=10 ├─ session.view.pas         非活动 Dim
y=11 ├─ scroll.pas               非活动 Dim
y=12 └─ complete.pas             收尾 Dim
y=13 ▼  tests/                   第二组
y=14 ├─ test_theme.pas           Dim
y=15 ├─ test_session.pas         Dim
y=16 └─ test_modal.pas           收尾 Dim
y=17 ▼  docs/                    第三组
y=18 ├─ DESIGN.md                Dim
y=19 ├─ CONTRACT.md              Dim
y=20 └─ LAYOUT.md                收尾 Dim
y=21 ▼  design/                  第四组
y=22 └─ design5.json             收尾 Dim（与 y22 规则行复用行位）
y=23 ▼  runtime/                 第五组
y=24 ├─ turn.pas                 Dim（与 y24 规则行复用行位）
y=25 └─ queue.pas                收尾 Dim
y=26 ▼  provider/                第六组
y=27 ├─ anthropic.pas            Dim
y=28 └─ openai.pas               Dim（与 y28 输入底块同行，右栏独立）
y=29 ▼  server/                  第七组（与 y29 规则行复用行位）
y=30 ├─ auth.pas                 Dim
y=31 └─ conn.pas                 收尾 Dim（与 y31 规则行复用行位）
y=32    README.md                根文件 Dim（无树线，名对齐 x124）
y=33    AGENTS.md                根文件 Dim
y=34    Makefile                 根文件 Dim
```

- 树线 `├─ / └─` 用线色 Line 档（design5 实测 `Rgb(40,45,66)`）。
- 无文件/文件夹图标：`■/□` 太重，与 `●` 状态点打架；`📁/📄` emoji fallback
  不稳。目录靠 `▼/▶ + 尾 / + Soft BOLD` 认，文件靠树线位置认，
  当前文件靠 `Text BOLD + ● Ok` 认，与左栏会话树同语言。
  树线后一空格再写名；`DESIGN.md §4` 的 `file_tree` 约定同步为无图标版。
- `y=04` 是全宽横规则，文件树不断线只让位：不画树线字符。
- 预览/diff/操作提示已移出文件页（纯文件列表占满 `y=3-34`，design4 缺口 1 收敛），
  预览走悬停或打开文件，diff 走变更页。
- 宽字符偶列起笔 + 奇列垫空格，右栏 `x=121-150 / y=3-34` 零宽 2 图标已验证，
  中栏沿用 design4 原有行位。

### 3.2 变更页（`design5-changes-tokyonight.json`，纯变更列表占满 `y=3-34`）

```text
y=03 ▼  工作区 3                 组：箭头 Primary BOLD + 名 Soft BOLD
y=05 ├─ M theme.pas +12 -3  ●    当前文件 Text BOLD + M Warn BOLD + ● Ok
y=06 ├─ M view.pas +3 -1         非活动 Dim，M Warn BOLD
y=07 └─ A bench.pas +88          收尾，A Ok BOLD
y=08 ▼  暂存区 0                 组
y=09    暂无暂存内容              占位 Dim
y=10 ▼  最近提交 5               组
y=11 ├─ ● 统一滚动轨字形 2h前    HEAD：● Ok + 题 Text BOLD + 时间 Dim
y=12 ├─ ○ 主题 Line/Rail 5h前    非活动 Dim
y=13 ├─ ○ 模态外壳迁移 昨天      Dim
y=14 ├─ ○ 半块回退 昨天          Dim
y=15 └─ ○ 会话树 spec 3天前      收尾 Dim
y=16 ▼  差异预览 theme.pas       组
y=17    @@ -280 +12 @@           位置 Info
y=18    + ThemeStyleLine         新增 Ok
y=19    + ThemeStyleRail         新增 Ok
y=20    - 旧滚动轨字形           删除 Err
y=21    共 +14 -2                小计 Dim
y=22    已暂存 0 · 未暂存 3      状态 Dim（与 y22 规则行复用行位）
y=23 ▼  统计                    组
y=24    +102 -18 共 3 文件       Dim（与 y24 规则行复用行位）
y=25    M 2 · A 1 · D 0         Dim
y=26 ▼  同步状态                 组
y=27    main 已同步 origin       Dim
y=28    远端干净无冲突           Dim（与 y28 输入底块同行，右栏独立）
y=29 ▼  历史提交                 组（与 y29 规则行复用行位）
y=30 ├─ ○ 会话 picker 迁移 4天前 Dim
y=31 ├─ ○ 确认框迁移 4天前       Dim（与 y31 规则行复用行位）
y=32    复核 overlay 5天前       Dim（无树线，名对齐 x124）
y=33    补全迁移 5天前           Dim
y=34    图片回退 6天前           Dim
```

- tab 头 `变更 3` 切 `Text BOLD`，`文件/待办` 退 `Dim`（实测已切 4+3 格）。
- M/A/D 用语义色字母（`Warn/Ok/Err BOLD`），文件名活动 `Text BOLD` 其余 `Dim`，计数 `Dim`。
- `@@` 走 `Info`，`+` 走 `Ok`，`-` 走 `Err`，与主题语义色一致。
- 数据源走桥内 `IWorkspaceRead.DiffQuery` 只读面，失败收敛不抛；
  打开走 `/review` 变更复核语义（`CONTRACT.md §4.1`），本 spec 只定列表行。

### 3.3 待办页（`design5-todos-tokyonight.json`，纯待办列表占满 `y=3-34`）

```text
y=03 ▼  进行中 1                 组
y=05 ├─ ● 接线 verdict +geomean  活动 Text BOLD + ● Ok
y=06 ▼  待办 3                   组
y=07 ├─ ○ 写 DESIGN 对照 P0      待办 Text（○ Dim + 题 Text + 优先级 Dim）
y=08 ├─ ○ 跑门禁回归 P1          Text
y=09 └─ ○ 补变更待办 mock P1     收尾 Text
y=10 ▼  已完成 6                 组
y=11 ├─ ✓ 滚动轨字形统一         已完成 Dim（✓ Dim + 题 Dim）
y=12 ├─ ✓ 主题 Line/Rail        Dim
y=13 ├─ ✓ 模态外壳四分支         Dim
y=14 ├─ ✓ 半块回退               Dim
y=15 ├─ ✓ 会话树 spec            Dim
y=16 └─ ✓ 右栏文件页             收尾 Dim
y=17 ▼  统计                    组
y=18    2/5 已完成 40%           Dim
y=19    P0 剩余 1 · P1 剩余 2    Dim
y=20    今天到期 1               Dim
y=21 ▼  标签                    组
y=22    #tui #theme #modal       Dim（与 y22 规则行复用行位）
y=23    #session #review         Dim
y=24 ▼  同步                    组（与 y24 规则行复用行位）
y=25    TodoWrite 已同步         Dim
y=26    本地干净无冲突           Dim
y=27 ▼  本周计划                 组
y=28 ├─ ○ 左树实现 P1            Text（与 y28 输入底块同行，右栏独立）
y=29 ├─ ○ 右栏实现 P1            Text（与 y29 规则行复用行位）
y=30 ├─ ○ 队列 dock P2           Text
y=31    hover 卡收敛             Text（与 y31 规则行复用行位）
y=32    提交 feat(tui)           Text
y=33    跑全量门测               Text
y=34    更新 ROADMAP             Text
```

- tab 头 `待办 2/5` 切 `Text BOLD`，`文件/变更` 退 `Dim`（实测已切 4+5 格）。
- 进行中 `● Ok` + 题 `Text BOLD`；待办 `○ Dim` + 题 `Text` + 优先级 `Dim`；
  已完成 `✓ Dim` + 题 `Dim`；三档靠题亮度区分，不用删除线。
- 数据源走 Todo 面（`VIEWS.md` / `WORKBENCH.md §6`），只读展示；
  勾选交互走工作台，不在右栏做编辑。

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
