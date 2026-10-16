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
- **可见性（2026-09-27 改）**：三列同开时宽度只够两列时**树优先**——左树
  先占 32，右栏只从剩余里取（封顶 `min(W div 3, 44)`、下限 24），给不出
  24 就整块不给。旧规则是右栏先拿宽、把树静默挤掉，结果 design4 定稿宽
  152×36 左 108 列全空、树不出现。宽度表与三仓取舍见 `LAYOUT.md §4.6`。

### 2.1 行位与显示模型（实现落点 `code888.tui.sessiontree` / `.view` /
`code888.tui.session.tree`）

> S45c 刀 1 起，左树的**装配/键鼠/视口/整列渲染**整块下沉
> `code888.tui.session.tree`（`TTreeCtl`：九件会话侧状态 + 构造注入的
> reducer 状态指针/主题/滚动控制器；零 I/O）。纯面仍在 `sessiontree(.view)`，
> 键路决策仍在 `session.input`；`TuiSession` 只留窄口转发，public 形状不变。

- 列位：树线 `x=2`（`├─`/`└─`/`│` + 补位空格），状态点与项目名 `x=4`，
  标题与摘要文本 `x=6`（`kTreeGuideX/kTreeBodyX/kTreeTextX`）；内宽最左列 `x=1`
  补底，工作中会话的 `Selection` 块因此从 `x=1` 起连续。
- chrome 4 行 = 工具栏（`y=0`）+ 空行（`y=1`）+ 搜索框（`y=2`）+ 空行（`y=3`），
  内容首行 = `y=5`（`kTreeChromeRows`）；视口不足 1 行时只画 chrome。
- 行号空间 = 实绘行：项目头 1 行 + 每个会话 3 行（`kTreeSessionRows`）；
  `TreeRowsTotal` / `TreeRowAt` / `TreeSessionFirstRow` 为纯算术
  （锚 codex `display model` + grok `entries`，行高固定故无需实算）。
- 工具栏：`Agents`（`Text`，`x=2`）+ 右对齐 `[+]`（`[` `]` `Dim`、
  `+` `Primary`，末列留 1 列右边距）；搜索行文分段分样式（`TreeSearchPaint`）：
  空过滤 = 占位 `搜索会话…`（`Dim`）/ 有过滤 = 标签 `搜索 `（`Dim`）+ 过滤串
  （`Soft`）；**聚焦时**追加块光标 `▏`（`Primary`，落在串后可见右缘）+
  右端 `esc` 提示（`Dim`，右让 4 格）——未聚焦不画光标与 `esc`（不假装
  可输入）。无图标纯文案，`x=4` 对齐项目名列。
- **整列先铺底**（`FillRect`）：单 buffer 绘制没有「重画即覆盖」的隐式保证，
  过滤收窄/内容变少时未画的格子必须回到底色，否则上一帧的会话行会留在屏上
  （本刀实测修掉）。面板边框由 panels 段在其后画，铺底不与之抢。
- 项目行：箭头 `x=2`（展开 `Primary BOLD` / 折叠 `Dim`），短名 `x=4` `Soft`，
  计数 ` ·N` `Dim`（design5 y=5 分色）。
- 树线配色（design5）：中间会话 `Dim`、末会话 `Line`（更弱）、
  **光标会话 `Primary`**——光标不占底块，工作中会话的 `Selection` 底属状态，
  两块底不互抢。
- 溢出时内容末列（`x=31`）画滚动条，轨 `│` + 拇指 `█`，委托
  `TuiScrollCtrl`/core `IScrollbar`（不可滚时该列还给内容）。
- **左栏独占 `x=0-31`**：主列左缘 `Scrollback.X` 同为 32，消息绘制、换行
  宽度、悬停/单击/选区命中的文本列都以主列左缘为基准（LAYOUT §4 前言）——
  树带与消息区互不覆盖，树带内的点击不命中消息。窄屏无树时左缘 = 0，
  消息贴左，既有行为不变。

## 3. 数据源（只读，不扫目录）

| 左栏要的 | 内核给的 | 落点 |
|---|---|---|
| 项目分组 | 分组键取 `meta.WorkspaceKey`（会话目录桶），组头短名取 `meta.Root` basename；`TreeBuildProjects` 按排序后会话的首现序出组 | `code888.tui.sessiontree`（`TTreeSession.ProjectKey/ProjectName`） |
| 会话列表 | `ListSessionsRecent(AHome, ADirectoryKey, 32, False)`，按 `UpdatedAt` 降序（`False` = 隐藏会话默认过滤，与 `ListSessions` 同约） | `code888.session.core`，TUI 经 `ISnapshotPort.ListRecent` |
| 同项目多目录合并 | `CollectRecentMetas`：同项目多 `DirectoryKey` 各取 32，合并按时间重排，去重，`MessageCount=0` 剔除，上限 32 | `code888.tui.runtimeport.cells` |
| 未加载会话 | `TryPeekSessionMeta`，只读 meta，不重放 events | `code888.session.core` |
| 标题 | `meta.Title`，空时首条 user 文本 72 字 seed，缺失回退 `DisplayTitle=id` | `session/CONTRACT.md §6.3`、M12 `BuildSupersetRow` 首条 user 80 字截断 |
| 摘要1 | `meta.LastUserText` = 末条 user 文本（写侧从消息轨派生、UTF-8 安全截断至 288 字节随 meta 落盘）；显示宽截断加 `…`，不断行 | `code888.session.core`（`SessionSummaryFromMessages` → `SnapshotMetaLocked`）+ 本 spec §4 |
| 摘要2 | `时间 · ` + `meta.Rounds`（user 轮数，写侧同点派生）+ ` · 工具状态` | 同上 + `TreeSummary2` |
| 显示时间 | 同日 `HH:MM`、昨日 `昨日`、更早 `MM-DD`（UTC 日历差走 core `TDate.DaysUntil`，坏串回空） | `TreeDisplayTime` |
| 工具状态 | 当前会话取状态行状态词（与状态条同源），其余 `未加载` | `TreeBuildFromMetas` |

- TUI 禁止扫 `$CODE888_HOME/sessions` 目录，禁止持可写 Session（`tui/CONTRACT.md §1/§6`）。
- 列表用 `index.json` 缓存 + 每目录 32、上限 32（`CollectRecentMetas`），不每 tick 全扫。
- **摘要只读面（已补齐）**：`摘要1` 与 `轮数` 随 `meta.json` 两个新键
  （`last_user_text` / `rounds`）供给。派生点唯一 = 写侧
  `TSession.SnapshotMetaLocked`（锁内、消息轨在手、随既有 meta 落盘走
  `FlushPendingOutside`/`SaveMeta`）；读侧 `ListRecent`/左栏**零 IO**取用，
  仍不重放 events、不持可写 Session、不扫目录。
  轮数口径 = 一条 user 消息记一轮（grok-build `turn_count` 同义）。
  截断口径 = 288 字节 UTF-8 安全截断（最坏 4 字节/字符，够 72 字符且不切
  半个 rune）；显示宽度截断仍归本栏视图。
- **旧档降级**：`meta` 缺这两个键（升级前写的会话）→ `LastUserText=''`、
  `Rounds=-1`；摘要1 留白、摘要2 省去轮数段（`TreeSummary2(..., -1, ...)`），
  留白优于编造。该会话下次被写入（任意 turn / 恢复 / 改名）即自动补齐。

### 3.1 只读面重读时机（三处缝，单源 `RefreshSessionTree`）

| 缝 | 触发 | 为什么 |
|---|---|---|
| 启动 | `OnInit` | 首帧即有历史会话行，不等用户操作 |
| 换绑 | `efResumeSession` / `efNewSession` 的 `PullSwitchSnapshot` 尾部 | 换绑后 `Loaded` 判据（当前会话 Id）变了 |
| turn 结束 | turn 由 running 落回 idle 的**下降沿**（`TLoopStatePump.ConsumeTurnEnded`，与 `TuiLatchTurnStart` 同源，读走即清 → 一轮至多一次） | 当前会话的 meta 此刻才落盘（`MessageCount` 才 > 0），否则本轮会话要等换绑才出现在左栏 |

- 上升沿（turn 开始）不重读：meta 未变，多读一次就是纯浪费。
- 其余节拍零磁盘读：空闲 tick（2s 关闸）与活跃 tick 都不触发，
  空闲 CPU 门与 `bench-tui` 四阈不受影响。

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
- 搜索（过滤标题 + 两条摘要，`TreeFilter` 纯函数子串语义，实时收窄，零 I/O）：
  - 入口两个：点搜索框（`thkSearch` → `ttmSearchFocus`）或 `Ctrl+F`
    （树无 `Tab` 焦点循环，这是键盘用户唯一入口）。
  - 键路单源 `SessionTreeSearchKeyOp`（`session.input`，与键路 `SessionTreeKeyOp`
    同形的纯决策）。**聚焦前**除 `Ctrl+F` 外全部落后续共享键路；**聚焦后**
    独占：可打印字符追加过滤串（`TKeyEvent.Ch` 是 **UCS-4 码位**（core 契约），
    追加须 `UTF8EncodeToStr(AEv.Ch)`，与 picker 过滤串同一约定；按字节追加只
    在单测里凑巧成立）、`Backspace` 删末字符（串空吞
    键）、`Esc` 清空并退出、`Enter` 提交（退出聚焦保留过滤串 + 走树 `Enter`
    恢复当前命中）、`↑↓` 移动**树光标**（过滤后即时导航，**一个光标**：搜索
    不另立选择器）、其余键吞掉（打字时不误触全局快捷键）。
  - 可见树重算走 `TreeRefilter`：可见子集 = `TreeFilter(FTreeSource, Filter)`，
    `FTreeSource` 是**未过滤源**（只读 meta 派生一次）——改串只从源重算，不重
    派生、不重扫目录；选中按 Id 跨过滤保持（`TreeCarrySel`，失配归首个可见），
    项目计数与视口 Top 同步。
  - 鼠标退出规则：带内按**内容面**（会话行/项目头/`[+]`）= 在树上动手而非改
    过滤串 → 退出搜索焦点；点搜索框本身幂等。树退场（缩窄终端）自动退焦点。
- 折叠态持久化（S45b）：折叠项目键集在 reducer 里经 `TuiFoldSetNormalize`
  归一并序列化，随 `efTreeFoldSave` 效果落到 `tree/<workspaceKey>/fold.json`
  （协议与 S41 `ui.json` 同族：`{"v":1,"folds":[...]}`，归一口径读写共用
  单源）。**桶是工作区键，不是会话**：左树跨会话，折叠是**导航器的视图偏好**，
  按会话分桶会让「点进另一个会话」把刚折的项目行弹回去。首帧前经
  `ITreeFoldPort.TakeTreeFoldKeys` 注回一次（换绑/turn 收尾的
  `RefreshSessionTree` 不重注，否则会盖掉用户刚折的行）；折叠是用户动作，
  每次切换恰好落一次盘，tick 泵零 I/O。写盘过三道闸：无桶不写 / 超帽不写 /
  解析不过不写，坏载荷永远不落地。
- `Esc` 走 `D36` 写死顺序，不另起一套。
- 左树无独立焦点循环，焦点模型沿用 `LAYOUT.md §6`（composer / scrollback）。
  搜索框的「聚焦」是**输入域**而非 `Tab` 焦点：它只接管一次键盘输入流
  （`Esc`/点内容面即释放），不进焦点环、不参与 `Shift+Tab` 遍历，域外键
  照常按共享键路走。
- 视口：整列总行数 = Σ(项目头 1 行 + 组内会话 × 3)（`TreeRowsTotal`），调用方
  以此组 `TuiScrollRegion` 走 `TuiScrollCtrl`/core IScrollbar（拇指/命中/分页/
  钳制零自研）；`TreeFollowTopSession`/`TreeClampTop` 只做 Sel/Top 纯位移，
  Top 会话侧持有（与 picker `ScrollTop` 同分工），chrome 4 行由调用方折算进
  可见行数。
- 键路（域判据 = 树可视（布局给出非空 `Tree` rect）**且** composer 空 **且**
  无浮层争用（slash 菜单 / 补全面板）；决策单源
  `SessionTreeKeyOp`（`code888.tui.session.input`），执行面在
  `TuiSession.ApplyEvent` 树段）：
  - `↑↓` 切会话（钳制不回绕）、`Home/End` 到首尾（`taTreeSelNext/Prev/
    Home/End` 经 dispatch 落账 `FState.Tree.Sel`，再 `TreeFollowVisible`）；
  - `←/→` 折叠 / 展开光标所在项目（`taTreeToggleProject`，`Collapsed` 键集；
    已是目标态时零操作，不做无谓翻转）；
  - `Enter` 恢复选中会话 → `efResumeSession`（窄口；选中即当前会话时空转，
    不发窄口调用）；
  - 域外键一律**不吞**：打字、快捷键、`Alt/Ctrl` 组合照常落后续键路。
- 焦点取舍：树不进 `Tab` 循环，也不引入 `Tab` 焦点态；导航键的归属由上述
  域判据决定。composer 有文本时 `↑↓` 仍归光标（多行编辑优先），空 composer
  时归树——这正是原先 `↑↓` 空输入滚消息的位置，属既有键位的重新分配而非
  新增；滚轮 / `Ctrl+Home/End` / `PageUp/PageDown` 仍是消息滚动主路径。
  唯一「聚焦」是搜索框的输入域（见上），它是**一次键盘输入流的所有权**，
  不是焦点环成员：不进 `Tab`、不参与 `Shift+Tab`、`Esc`/点内容面即释放，
  释放后键路立刻回到共享路径。
- 鼠标面（域判据 = 树可视 **且** 无浮层争用（slash 菜单 / 会话 picker /
  模态 / confirm / 补全面板）；composer 是否有文本与鼠标无关）：
  - **带归属**：指针落在最近一帧的 `Tree` rect 内 → 事件整体归树
    （`ApplyMouseEffect` 树段先判带再落消息面），滚轮不越带滚消息；
    带外事件照常走消息面，并顺带清掉树 hover（高亮不留树上）。
  - **命中面**（纯几何 `TreeHitTest`，行归属复用 `TreeRowAt` 单源；
    坐标为带内局部坐标）：`[+]` 工具栏右端 3 格 / 搜索框行（点按聚焦）/
    项目头行 / 会话块三行任一行（三行同属一条会话，锚 grok 行级命中）/
    滚动条槽位列（拇指带左邻 1 列容错，锚 grok `scrollbar_grab_zone`）；
    chrome 两个空行与内容行右侧留白为 `thkNone`。
  - **决策单源** `SessionTreeMouseOp`（`code888.tui.session.input`，与键路
    `SessionTreeKeyOp` 同形），执行面 `TuiSession.ApplyTreeMouse`：
  - 点会话行 → 选中 + 经窄口 `efResumeSession`（单击即切，锚 opencode
    列表单击即导航；点当前会话时空转，与键路 Enter 同一 no-op 规则）；
  - 点项目头 → 折叠/展开（锚 opencode 侧栏插件 ▼/▶ 点按、grok 任务组头
    点按，经 `taTreeToggleProject` 落账 `Collapsed` 键集）；
  - 点 `[+]` → `efNewSession`（与 `/new` 同一窄口，无载荷）；
  - 带内滚轮 → 步长 `TreeWheelLines` 视口封顶（≤ 半个视口，小视口不一步
    跨过整屏，锚 grok list_pane）只滚树 Top；滚后按指针位置重解 hover
    （行在静止指针下移动，高亮须跟到新行，锚 grok `queue_pane`）；
  - 槽位点击 → 拇指拖动 / 上页 / 下页，几何全走 `TuiScrollCtrl`/core
    IScrollbar（零自研）；带内别处按下即终止僵死拖拽（终端合并 / SSH
    丢 Up 的自愈，锚 grok）。
  - **hover**：命中面变化才重渲（锚 grok `hovered_row_id`），呈现为命中块
    文字加下划线（沿用会话区 hover 按钮的 BOLD|UNDERLINED 语汇），
    **不加底**——工作中会话的 `Selection` 底属状态语义，hover 不与它抢。

## 7. 三仓对照（§0.3）

| 对照 | 形态 | 借鉴 / 拒绝 |
|---|---|---|
| codex `resume_picker.rs` | 中央模态多行记录，元数据在前、会话预览在后，分页 + 搜索 + 密度切换 | 借鉴多行元数据与分页游标；拒绝中央模态，code888 左栏常驻高频切换 |
| opencode `dialog-session-list.tsx` | 会话对话框，搜索 + pin + 删除 + 工作区切换 | 借鉴搜索过滤与 pin 语义；拒绝对话框形态，收进左栏常驻 |
| grok-build pager / workspace 会话面 | 输入条下轻量内联列表，去边框，用完即走 | 借鉴轻量行渲染；拒绝一次性列表，code888 按项目分组常驻 |
| 滚动 | codex：`selected + scroll_top + ensure_selected_visible`（变高行按 `rendered_height_between` 实算，分页懒加载） / opencode `dialog-select.tsx`：`scrollToSelection` 最小位移揭示，过滤回顶 / grok `tasks_pane.rs`：`scroll_offset` + 只在溢出时占末列画滚动条 | 取 grok 末列条件滚动条 + opencode 最小位移揭示；行高固定 3 故 Total=数×3 纯算术（codex 变高实算不适用）；数学一律 `TuiScrollCtrl`/core IScrollbar |
| 键路 | codex：钳制（`saturating_sub`/`min(max)`，不回绕）+ `Page=view_rows` + 首尾跳转 / opencode：回绕 + 按值保持（`preserveSelection` 找等值） / grok slash：键盘回绕与滚轮钳制分轨 | 取 codex 钳制（常驻树回绕跨档跳变易误触）+ opencode 按值保持（`TreeCarrySel` 按 Id）；键盘/滚轮分轨随渲染切片（滚轮命中树区才进树） |
| 摘要来源 | grok-build：`SessionPickerEntry.last_turn_summary` + `num_messages` 随**列表载荷下发**（写侧派生），折叠行二级行直接画 `lastTurnSummary`；昂贵的 `CardDetail.turn_count` 需解析 `chat_history.jsonl`，**推迟到展开手势**并缓存 / codex：`Thread.preview` = **首条** user 消息，落 `threads.preview`（首次写入生效），列表零 transcript 读；无轮数 / opencode：`Session` 无 preview / 无 turnCount，列表只有 title + cwd basename | 三家一致：**便宜的摘要字段在写侧派生并持久化，列表侧不读 transcript**。code888 取同义且更省——`TSessionMeta` 本就是每会话持久记录且 `SnapshotMetaLocked` 锁内消息轨在手，故 `last_user_text`/`rounds` 在该点派生随 meta 落盘，读侧（左栏）零 IO；连 grok 的「展开时补 turn_count」都不需要。差异：codex/opencode 取**首条**user 作标题预览，本栏标题已由 `meta.Title` seed 承担，摘要1 按本 spec §4 取**末条**user（与 grok `lastTurnSummary` 同义），二者不冲突 |
| 主列让位 | grok-build `views/agent.rs`：布局算出 `scrollback_content` 子 rect（`x` 不变、宽扣 tick 轨 + 滚动条槽），内容渲染消费该 rect / opencode `routes/session/sidebar.tsx`：`<box width={42}>` + `<box flexGrow={1}>` 横向 flex，消息流在自己盒内渲染 / codex：会话面是中央模态，无常驻左栏并存问题 | 借 grok 的「内容渲染器收 rect」义：主列左缘 `Scrollback.X` + 主列宽经 `Render(ALeftX, AColWidth)` 与 `WrapWidth(主列宽)` 下发到绘制/换行/命中三处（单 buffer 绘制没有 opencode 的嵌套盒，偏移必须显式）；codex 模态形态已在主表拒绝 |
| 鼠标面 | grok-build：按「上一帧缓存的 pane rect」判指针落在哪块（`PaneAreas::hit_test`），每 pane 各自 `handle_mouse`；行级 hover 按 id 记、变了才重绘；滚轮压在滚动条上按百分比快滚、否则按行（视口封顶）；槽位点击/拖拽按绝对位置映射（`scrollbar_click_to_offset` + ±1 列抓取容错）；新按下即清僵死拖拽 / opencode：行 `onMouseDown → moveTo`、`onMouseUp → onSelect`（单击即导航），hover≡选中；侧栏插件组头 ▼/▶ 点按折叠 / codex：TUI **完全不接鼠标**（`map_crossterm_event` 丢弃 `Event::Mouse`），靠终端 alternate scroll 把滚轮转成方向键 | 取 grok 的**按带/按上一帧 rect 判归属**（左树带整体消费，滚轮不越带）与 **hover 变了才重绘**；取 opencode 的**单击即切会话**与**组头点按折叠**；取 grok 的**滚轮视口封顶**、**±1 列抓取容错**、**清僵死拖拽**、滚后重解 hover。拒绝 codex「不接鼠标」（code888 已有 SGR 鼠标面，消息选择/滚动条在用）；拒绝 opencode「hover≡选中」（本栏 hover 与选中语义不同：hover 是可点提示、选中是当前位置，混同会让鼠标划过即跳光标）；拒绝 grok 滚轮压条按百分比（步长语义与树内线性滚动不一致，统一走 `TuiScrollCtrl` 行/页数学） |

| 搜索（常驻树的输入域） | codex `resume_picker.rs:1350-1362`：模态 picker 里无修饰 `Char(c)` 追加 `query`、`Backspace` 弹栈，其余键走 picker 自己的快捷键分支（`Ctrl+T`/`Ctrl+O`…）——**搜索输入独占键盘**，但因是模态，**没有「如何获得焦点」的问题** / opencode `dialog-select.tsx:571-597`：`<input onInput>` 挂载后 `setTimeout(input.focus, 1)` **自动聚焦**，`focusedBackgroundColor` / `focusedTextColor` 与非聚焦分态，右上角常驻 `esc` 提示（`onMouseUp → dialog.clear()`） / grok-build `views/picker.rs`：渲染期把 `search_bar` 记进 `hit_areas`，事件按 `rect.contains(pos)` 消费——**搜索框可点**，与 code888 现有 chrome 命中面同机制 | 借 codex 的**「无修饰字符即入串、Backspace 弹栈、其余键在搜索态不误触」**独占键路（与本仓 S43 模态搜索 `mkoSearchAppend/Backspace/…` 同形，不另发明一套）；借 opencode 的**聚焦/非聚焦视觉分态**（本仓落为：聚焦才画块光标 + 右端 `esc` 提示）与 **esc 提示教会退出**；借 grok 的**搜索框可点**（`thkSearch` + `ttmSearchFocus`，复用刚做的命中面）。**拒绝 opencode 的「挂载即自动聚焦」**——常驻树的搜索框若一进会话就抢走键盘，composer 的首字符会全部进过滤串；故要**显式激活**（`Ctrl+F` 或点框）。三家的「焦点」都是模态自带的，code888 是常驻面板，必须自己发明激活/释放语义（本仓：输入域而非 `Tab` 焦点，`Esc` 清空退出、`Enter` 提交恢复、点内容面即释放） |

| 折叠态持久化 | grok-build：`views/list_pane` 的 `collapsed_groups: HashSet<GroupKind>` **纯进程内存**，不落盘（组清空后还会把折叠态丢掉让组重新展开）；其 UI 视图偏好另走 `~/.grok/config.toml` 的 `[ui]` 表，逐键手术式改写（`config_toml_edit::set_hint`：`create_dir_all` 父目录 + **文件解析不过就拒绝覆盖** + 兄弟键表保留）/ codex：picker 密度（`Ctrl+O`）经 `ConfigEditsBuilder::set_session_picker_view` **即时写全局 `~/.codex/config.toml`**，写失败仍保留 UI 上的切换（`ctrl_o_keeps_toggled_density_when_persistence_fails`）；`cwd_prompt` 的「记住上次选择」同理写全局并把失败显示成一行提示；picker 里的会话展开（`toggle_selected_expansion`）**只在内存** / opencode：折叠/展开是组件信号（`createSignal expanded`），TUI 侧无任何视图态落盘文件 | 三家**都没有**持久化「侧栏项目组的折叠集」：grok 有形态（HashSet 组键）却明确只在内存，codex/opencode 的折叠更是纯临时态。code888 取两家的**写盘纪律**（codex「切换即写、写失败不改变 UI 态」+ grok「坏文件不覆盖」）与 **grok 的组键集合形态**（项目键集合），并补三家都缺的一层：**桶的作用域**。grok/codex 都写全局单文件，本栏项目键是**工作区级**的（同一注册表下多根合并），故按 workspace key 分桶 `tree/<wsKey>/fold.json`——拒绝按会话分桶（视图偏好会被换绑冲掉）与全局单文件（无关注册表会互相污染）。落盘时机取 codex 的**事件驱动**（切换即写），不走 tick 泵指纹 diff（那是 S41 会话内消息折叠的形态，跨会话桶用不着每拍序列化） |

差异点：三家都是用完即走的 picker，code888 是常驻树 + 固定 3 行摘要。

## 8.1 全局搜索双通道与帽总表（Y-T2/Y-T6，2026-10-14）

- 双通道一句：全局搜索读真源单快照（`CollectSearchMatches`/`GlobalSearchSessionBriefs`，TUI 消费），不读 `index.json` 缓存；`TrySessionFindBrief` 未达阈（<100）亦走真源同谓词同帽（Y-T2 对称收敛），达阈走索引缓存（server presence 快查）。
- 帽总表：TUI 左栏 32 vs server 列表 64 vs FTS 召回 50（`kFtsRecallMax`）vs 检查点 50 vs 分页 `limit`（调用方传）；检索 50 帽不随库放大。
- 阈值诚实注记（Y-T2 对称收敛后）：阈值不再抑制结果——未达阈（<100）走真源 meta 直扫（跨会话标题/ID 命中，帽 50）；达阈走索引快照；正文全量扫仅零命中时作 `Fallback`（本会话）。展示文案只写“N 个匹配”时须与 `PERFORMANCE §6` 语义一致（不谎称命中消息体）。

## 8. 切片与验收

- 实现只落 `code888.tui` 一个模块：纯函数树模型 + 桥接 + `core.tui` 渲染。
- 数据源走 `ISnapshotPort.ListRecent`，不扫目录，不持可写 Session。
- 门测放 `tests/tui`：排序三档、截断不断行、切换走窄口、空列表态。
- 视觉验收对 `design4` 左 32 列逐行：`y=1 / 3 / 5 / 6-17 / 18`。
