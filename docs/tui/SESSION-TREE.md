# 左栏会话树细化 spec（SESSION-TREE）

> 状态：设计 spec（非契约）· 视觉定稿 `design/design4-tokyonight.json` 左栏 `x=0-32 / y=1-18`
> 关联：`DESIGN-THREE-COLUMN.md §2`（现状记录）· `tui/CONTRACT.md §4.1`（picker 现状）
> `session/CONTRACT.md §2 / §6`（身份/列表）· `tui/LAYOUT.md §2-§4`（断点/右栏/焦点）
> 进度权威：`docs/plans/ROADMAP.md §1.3`

## 1. 目标与非目标

- 目标：左 32 列常驻项目树，一个项目下多个会话，一个会话固定 3 行。
  工作中置顶，空闲居中，未加载置底，同档按更新时间降序。
- 非目标：右栏 tab、中栏队列 dock、轮次 hover 卡、顶栏减负，本 spec 不定。
- 现有 picker（抽屉 + `/resume` 覆盖层）保持不动，主从关系另行定。

## 2. 几何（对 design4 行号）

```text
y=01 │ Agents                    [+] │  工具栏，[ Pattaya ] 新建会话
y=03 │ ⚲ 搜索会话…                   │  过滤框，纯函数过滤
y=05 │ ▼ c2pas888 ·4                 │  项目行：折叠箭头 + 短名 + 计数
y=06 │ ├─● 安全合并到 main           │  会话1标题（Selection 底）
y=07 │ │   刚才 turn 空转直接结束…   │  会话1摘要1（Selection 底）
y=08 │ │   刚刚 ·12 轮 ·bash 运行中  │  会话1摘要2（Selection 底）
y=09 │ ├─○ DWD 命名债务选篇          │  会话2标题
y=10 │ │   6 Important + 5 Minor 待  │  会话2摘要1
y=11 │ │   18:20·8 轮 ·等你确认      │  会话2摘要2
y=12 │ ├─○ bench harness 接线        │  会话3标题
y=13 │ │   verdict+geomean 已合入    │  会话3摘要1
y=14 │ │   16:05 · 5 轮 · 空闲       │  会话3摘要2
y=15 │ └─○ auth 401 排查             │  会话4标题（未加载，置灰）
y=16 │     常量时间比较待合入…       │  会话4摘要1
y=17 │     昨日 · 3 轮 · 未加载      │  会话4摘要2
y=18 │ ▶ task888 ·2                  │  折叠项目，1 行
```

- 左栏内宽 30 格（`x=1-31`），标题行可用 26 格，摘要行可用 24 格。
- 项目行 1 行，会话固定 3 行，高度不随内容伸缩，只换字不换行。
- 树线：`├─` 挂中间会话，`└─` 收尾，`│` 连摘要行，末会话摘要无竖线。
- `y=19-21` 左栏空（现状），补第二项目会话或留白，实现时定。

### 2.1 行位与显示模型（实现落点 `code888.tui.sessiontree` / `.view`）

- 列位：树线 `x=2`（`├─`/`└─`/`│` + 补位空格），状态点与项目名 `x=4`，
  标题与摘要文本 `x=6`（`kTreeGuideX/kTreeBodyX/kTreeTextX`）；内宽最左列 `x=1`
  补底，工作中会话的 `Selection` 块因此从 `x=1` 起连续。
- chrome 4 行 = 工具栏（`y=0`）+ 空行（`y=1`）+ 搜索框（`y=2`）+ 空行（`y=3`），
  内容首行 = `y=5`（`kTreeChromeRows`）；视口不足 1 行时只画 chrome。
- 行号空间 = 实绘行：项目头 1 行 + 每个会话 3 行（`kTreeSessionRows`）；
  `TreeRowsTotal` / `TreeRowAt` / `TreeSessionFirstRow` 为纯算术
  （锚 codex `display model` + grok `entries`，行高固定故无需实算）。
- 工具栏行文 = `Agents` + 空格补齐 + `[+]`；搜索行文 = `搜索会话…` /
  `搜索 <过滤串>▏`（无图标，靠文案与尾块认，见 §4）。
- 溢出时内容末列（`x=31`）画滚动条，轨 `│` + 拇指 `█`，委托
  `TuiScrollCtrl`/core `IScrollbar`（不可滚时该列还给内容）。
- 光标不用底块：光标会话的树线走 `Primary`，其余走 `Line`（工作中会话的
  `Selection` 底属状态，两块底不互抢）。

## 3. 数据源（只读，不扫目录）

| 左栏要的 | 内核给的 | 落点 |
|---|---|---|
| 项目分组 | 分组键取 `meta.WorkspaceKey`（会话目录桶），组头短名取 `meta.Root` basename；`TreeBuildProjects` 按排序后会话的首现序出组 | `code888.tui.sessiontree`（`TTreeSession.ProjectKey/ProjectName`） |
| 会话列表 | `ListSessionsRecent(AHome, ADirectoryKey, 32)`，按 `UpdatedAt` 降序 | `code888.session.core`，TUI 经 `ISnapshotPort.ListRecent` |
| 同项目多目录合并 | `CollectRecentMetas`：同项目多 `DirectoryKey` 各取 32，合并按时间重排，去重，`MessageCount=0` 剔除，上限 32 | `code888.tui.runtimeport.cells` |
| 未加载会话 | `TryPeekSessionMeta`，只读 meta，不重放 events | `code888.session.core` |
| 标题 | `meta.Title`，空时首条 user 文本 72 字 seed，缺失回退 `DisplayTitle=id` | `session/CONTRACT.md §6.3`、M12 `BuildSupersetRow` 首条 user 80 字截断 |
| 摘要1 | 最后一条 user 消息截断，超宽截断加 `…`，不断行 | 本 spec §4 |
| 摘要2 | `时间 · 轮数 · 工具状态`，超宽截断 | 本 spec §4 |

- TUI 禁止扫 `$CODE888_HOME/sessions` 目录，禁止持可写 Session（`tui/CONTRACT.md §1/§6`）。
- 列表用 `index.json` 缓存 + `limit=64` 游标语义，不每 tick 全扫。

## 4. 三行内容规则

- 标题行：`状态点 + 空格 + 标题`，活动 `●`，非活动 `○`，标题截断加 `…`。
- 摘要1：最后一条 user 原文截断，如 `刚才 turn 空转直接结束…`。
- 摘要2：`时间 · 轮数 · 状态`，如 `刚刚 ·12 轮 ·bash 运行中` /
  `18:20 · 8 轮 · 等你确认` / `昨日 · 3 轮 · 未加载`。
- 中英文混排标题中英之间固定一空格，英文词组不拆行截断。

## 5. 状态四档与排序

| 档 | 含义 | 颜色（TokyoNight） | 位置 |
|---|---|---|---|
| 工作中 | `rsActive`，尾根 + turn 运行中 | `● Ok BOLD`，标题 `Text BOLD`，3 行铺 `Selection` | 置顶 |
| 空闲 | 已加载，无 in-flight | `○ Dim`，标题 `Text`，摘要 `Dim`，无底块 | 居中 |
| 未加载 | 只有 meta | `○ Border` 暗色，标题 `Dim` 置灰，摘要 `Dim` | 置底 |
| 失败 | `rsFailed` | 同工作中底块，`●` 改 `Err`（预留，design4 未 mock） | 随工作中置顶 |

- 同档内按 `UpdatedAt` 降序，与 `ListSessionsRecent` 同序。
- 新会话按状态插入对应档，不整树重排抖动。

## 6. 交互

- `↑↓` 切会话，`←/→` 折叠项目，`Enter` 走 `ResumeSession`，`[+]` 走 `NewSession`。
- 顶部搜索框过滤标题 + 摘要，纯函数，复用 slash fuzzy 或子串语义。
- 切换后折叠态按会话分桶存 `ui.json`（`S41` 机制）。
- `Esc` 走 `D36` 写死顺序，不另起一套。
- 左树无独立焦点循环，焦点模型沿用 `LAYOUT.md §6`（composer / scrollback）。
- 视口：整列总行数 = Σ(项目头 1 行 + 组内会话 × 3)（`TreeRowsTotal`），调用方
  以此组 `TuiScrollRegion` 走 `TuiScrollCtrl`/core IScrollbar（拇指/命中/分页/
  钳制零自研）；`TreeFollowTopSession`/`TreeClampTop` 只做 Sel/Top 纯位移，
  Top 会话侧持有（与 picker `ScrollTop` 同分工），chrome 4 行由调用方折算进
  可见行数。
- 键路：`↑↓` 步进、`Home/End` 到首尾（`TreeMoveSel`/`TreePageSel`/
  `TreeHomeSel`/`TreeEndSel`，钳制不回绕）；跨刷新按 Id 保持
  （`TreeCarrySel`），过滤重建失配归零。选中经 dispatch
 （`taTreeSelNext/Prev/Home/End`，`Count` 钳制）；物理键路由与
  `TreeWanted` 装配随渲染切片落地，此前不抢占 composer/scrollback 键。
- 焦点：树不进 `Tab` 循环；导航为显式短暂接管（入口：点击树区/搜索框聚焦/
  专用键，渲染切片定时），退出走 `Esc`（`D36`）/点击他区/`Enter` 恢复。

## 7. 三仓对照（§0.3）

| 对照 | 形态 | 借鉴 / 拒绝 |
|---|---|---|
| codex `resume_picker.rs` | 中央模态多行记录，元数据在前、会话预览在后，分页 + 搜索 + 密度切换 | 借鉴多行元数据与分页游标；拒绝中央模态，code888 左栏常驻高频切换 |
| opencode `dialog-session-list.tsx` | 会话对话框，搜索 + pin + 删除 + 工作区切换 | 借鉴搜索过滤与 pin 语义；拒绝对话框形态，收进左栏常驻 |
| grok-build pager / workspace 会话面 | 输入条下轻量内联列表，去边框，用完即走 | 借鉴轻量行渲染；拒绝一次性列表，code888 按项目分组常驻 |
| 滚动 | codex：`selected + scroll_top + ensure_selected_visible`（变高行按 `rendered_height_between` 实算，分页懒加载） / opencode `dialog-select.tsx`：`scrollToSelection` 最小位移揭示，过滤回顶 / grok `tasks_pane.rs`：`scroll_offset` + 只在溢出时占末列画滚动条 | 取 grok 末列条件滚动条 + opencode 最小位移揭示；行高固定 3 故 Total=数×3 纯算术（codex 变高实算不适用）；数学一律 `TuiScrollCtrl`/core IScrollbar |
| 键路 | codex：钳制（`saturating_sub`/`min(max)`，不回绕）+ `Page=view_rows` + 首尾跳转 / opencode：回绕 + 按值保持（`preserveSelection` 找等值） / grok slash：键盘回绕与滚轮钳制分轨 | 取 codex 钳制（常驻树回绕跨档跳变易误触）+ opencode 按值保持（`TreeCarrySel` 按 Id）；键盘/滚轮分轨随渲染切片（滚轮命中树区才进树） |

差异点：三家都是用完即走的 picker，code888 是常驻树 + 固定 3 行摘要。

## 8. 切片与验收

- 实现只落 `code888.tui` 一个模块：纯函数树模型 + 桥接 + `core.tui` 渲染。
- 数据源走 `ISnapshotPort.ListRecent`，不扫目录，不持可写 Session。
- 门测放 `tests/tui`：排序三档、截断不断行、切换走窄口、空列表态。
- 视觉验收对 `design4` 左 32 列逐行：`y=1 / 3 / 5 / 6-17 / 18`。
