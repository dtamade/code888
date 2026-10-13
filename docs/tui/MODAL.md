# 模态窗体可复用组件 spec（MODAL）

> 状态：设计 spec（非契约）· 对应用户 ASCII：标题 + `[x]` / 内容区 + 右滚动条 / 底部动作
> 关联：`tui/CONTRACT.md §4`（模态属覆盖层）· `tui/LAYOUT.md §5`（弹层）· `tui/SCROLL.md`（统一滚动）
> `tui/DESIGN.md §3`（模态几何）· `tui.theme` Popup 8 token
> 进度权威：`docs/plans/ROADMAP.md §1.3`

## 1. 目标与非目标

- 目标：一个可复用模态组件，TUI 内随处可见的窗体只调一处：
  标题行 + 内容视口 + 底部动作行，滚动条按需出现、不需要时不可见。
- 非目标：不改变现有四种模态的内容语义（对话 / 搜索 / 对比候选 / 对比结果 /
  确认框 / 会话 picker / 补全 / 复核），本 spec 只收敛外壳与滚动。

## 2. 现状（四套各写一套）

| 调用方 | 外壳写法 | 滚动 |
|---|---|---|
| 对话/搜索/对比 | `SessionViewModalDialogGeom` + `*Render` 四分支 | 无统一滚动条，按 `ABottomLimit` 截断 |
| 确认框 | `SessionViewConfirmBoxRender` | 无滚动 |
| 会话 picker / 补全 | `RenderRecentPicker` / `RenderCompletion` | 各自截断 |
| 复核 overlay | `RenderReviewOverlay` | 行帽 400 截断 marker |

几何 helpers 已有单源（`BoxWidthX` / `BottomBox` / `ClipToWidth`），但外壳
（标题 + 内容 + 分隔 + 动作）每个调用方手写一份。

## 3. 组件形状（对用户 ASCII）

```text
╭─────────────────────────────────────────────╮
│ 模态窗体标题                            [x] │
├─────────────────────────────────────────────┤
│ 内容行 1                                  █ │  ← 视口行，滚动槽在内右 1 列
│ 内容行 2                                  │ │  ← 轨（track）
│ …                                           │
├─────────────────────────────────────────────┤
│             [Enter 确认] [Esc 取消]           │
╰─────────────────────────────────────────────╯
```

- 外框圆角（`BorderSetRounded`），边框 `Popup.Border`，背景 `Popup.Background`。
- 标题行独立（顶框 + 标题 + `[x]` 三行起手），`[x]` 右贴边框，
  `Esc` 恒为关闭（`D36` modal 优先）。
- 总高 `BoxH = 内容行 + 6`（顶框/标题/上分隔/下分隔/动作/底框），
  内容视口 `ViewH = BoxH - 6`。
- 滚动槽：内右 1 列（`X + BoxW - 2`），与内容同高；
  有滚动时内容宽 `BoxW - 3`，无滚动时 `BoxW - 2`（槽位还给内容）。
- 底部动作：`[Enter 确认] [Esc 取消]` 居中，`ButtonSelected/ButtonNormal`。

用户 ASCII 里的 `││` 双线即「滚动轨 + 外框」贴在一起，统一后只有一列槽位，
无滚动时该列还给内容（见 §4）。

## 4. 统一滚动条（复用，不自研）

> 更正：初版写 `track '░'` 是错的——`design4` 2201 格里零 `░`，
> 用户模态 ASCII 的轨是 `│`、拇指是 `█`，与主区浮动 `█` 同字形。以下为准。

- 数学全部委托 `core IScrollbar`，接线只用 `code888.tui.scroll.TuiScrollCtrl`：
  `ShouldHide / ThumbStart / ThumbSize / Hit / OffsetFromDragY / PageUp/PageDown / Clamped`。
- 区域模型：`Total = 内容行数`，`Visible = ViewH`，`Offset = 当前滚动位`。
- 自动隐藏：`Visible >= Total` 时不渲染，槽位 1 列还给内容（零状态，渲染期一次比较）。
- 字形：轨 `│` + 拇指 `█`（1 列宽），与主区浮动拇指同形；
  颜色前景式：轨 `StyleFgBg(Popup.Scrollbar, Popup.Background)`，
  拇指 `StyleFgBg(Popup.ScrollbarThumb, Popup.Background)`
  （`ThemeValidate` 已有 ≥3.0 与拇指轨差 ≥1.5 两档硬门，前景/背景沿用同一阈值）。
- 主区 `x=118` 的 `○/●/↑↓` 是会话轮次轨，不是滚动条，不走本组件；
  主区浮动 `█`（如 `(116,5)`）是无轨拇指，模态内统一为有轨形态。
- 命中拖拽：`Hit` 区分 `shAbove / shThumb / shBelow`，拖拽经 `OffsetFromDragY`，
  与主区滚动同一手感（`SCROLL.md §4`）。

### 4.1 列表可见首项（t13f，2026-09-28）

- **不变式**：`0 <= Top <= Total - Visible` 且 `Sel ∈ [Top, Top+Visible)`。
  由 `ModalListTop(Sel, Visible, Total)` 纯函数给出——**调用方不存 Top 字段**。
- **手法的三仓依据**（§0.3）：codex `bottom_pane/scroll_state.rs:124-140`
  `ensure_visible`、opencode `component/prompt/autocomplete.tsx:541-551` `moveTo`、
  grok-build `views/file_search/state.rs:322-331` 同形 `ensure_visible`。三家在
  **弹出面板**上一致取**贴边、只滚一行、零边距、不居中**；grok 的 completion/slash
  另走「居中」，那是长列表键盘导航，4 行高的面板按居中每按一次 ↓ 整列抖一下。
- **两条纪律，写在这里是因为违反它们都不会报错、只会让选中项出屏**：
  ① `Visible` 必须传**渲染循环用的同一个变量**（本仓 `LShow = min(N, Geom.ViewH)`
    那个局部量，渲染吃多少、ensure 就吃多少；grok 靠 `MAX_VISIBLE_ROWS` 同时当
    高度和 visible 用）；② **数据变了要夹紧**——本函数自带 `Sel`/`Total` 双向夹紧，
    所以调用方不会留下陈旧 Top；将来若给浮层加用户滚轮、Top 从派生量变成权威量，
    届时按 grok `picker` 的 `Option<usize>` 形态切存储态（键盘导航时复位为跟随）。
- 现状接线：补全面板 + 模态搜索命中 / 差异结果 / 差异候选四条。**无选中项的
  动作清单不动**（它本来就该显示前 N 条）。

## 5. API（新单元 `code888.tui.modal`，纯函数 + 薄渲染）

```pascal
type TModalGeom = record
  BoxW, BoxH, X, Y, ViewH, ContentW: Integer;
  NeedScroll: Boolean;
end;
function ModalGeom(AScrollX, AScrollW, AScrollBottom, AScrollY: Integer;
  AMaxW, AMaxVisible, AContentN: Integer): TModalGeom; { 纯函数，可单测 }
function ModalClampOffset(ATotal: Integer; AVisible: Integer; AOffset: Int64): Int64;
function ModalTrackRect(const AGeom: TModalGeom): TRect; { 内右 1 列槽位 }
function ModalThumbStart(ATotal: Int64; AVisible, ATrackH: Integer; AOffset: Int64): Integer;
function ModalThumbSize(ATotal: Int64; AVisible, ATrackH: Integer): Integer;
function ModalHit(const AGeom: TModalGeom; ATotal: Int64; AVisible: Integer;
  AOffset: Int64; AX, AY: Integer): TuiScrollHit;
function ModalListTop(ASel, AVisible, ATotal: Integer): Integer;
  { 列表可见首项（t13f）：贴边、只滚一行、零边距、不居中。纯函数零状态。 }
procedure ModalRenderBox(ABuf: TBuffer; const AGeom: TModalGeom;
  const ATitle: string; const ATheme: TTuiTheme);        { 顶框 + 标题 + [x] + 上分隔 }
procedure ModalRenderFooter(ABuf: TBuffer; const AGeom: TModalGeom;
  const AAction: string; ASelected: Boolean; const ATheme: TTuiTheme);
procedure ModalRenderTrack(ABuf: TBuffer; const AGeom: TModalGeom;
  ATotal: Int64; AOffset: Int64; const ATheme: TTuiTheme); { 轨 │ + 拇指 █ }
```

- 几何复用 `BoxWidthX / BottomBox` 口径（居中 + 底锚 + 钳制），不另起一套。
- 内容行绘制仍归调用方（选中样式各异），组件只给 `ViewH` 与 `Track`。
- 滚动渲染调用方只调 `TuiScrollCtrl.Render(ABuf, ModalTrackRect(Geom), Region, Theme)` 一行。
- 依赖只朝内：`nextpas.core.tui.*` + `code888.tui.theme` + `code888.tui.scroll`，
  禁止 FPC RTL，不持状态。

## 6. 三仓对照（§0.3）

| 对照 | 形态 | 借鉴 / 拒绝 |
|---|---|---|
| opencode `DialogSelect` | 泛型标题 + 过滤 + 选项 + 页脚 + 动作，`ScrollBoxRenderable` 内建滚动，各 picker 复用一处 | 借鉴泛型外壳 + 内建滚动；拒绝 Solid 响应式实现，code888 纯函数几何 + 脏行重绘 |
| codex `bottom_pane` + `approval_overlay` | 底部面板统一布局宽，审批 overlay 独立，resume picker 分页 + 密度切换 | 借鉴布局宽单源与分页游标；拒绝多套 overlay 各写外壳，code888 一处外壳 |
| grok pager / overlay | 轻量内联覆盖，链接 overlay 逐帧重设 | 借鉴覆盖层逐帧重设纪律；拒绝无统一外壳，code888 圆角 + Popup token |

差异点：code888 模态外壳纯函数可测 + 滚动数学全委托 core + Popup 对比度硬门。

## 7. 迁移顺序（一次一处，不摊半成品）

1. 本 spec + `code888.tui.modal` + `test_modal`（本刀 ✅）。
2. 对话模态四分支先迁（`SessionViewModalRender`），逐字节门测守（✅ 已迁；
   外壳新增 6 行 chrome，`DESIGN.md §3` 已注记，`test_session` 几何期望已同步）。
3. 确认框、会话 picker、补全、复核 overlay 逐个迁，每处独立门测。
4. 旧 `SessionViewModal*Render` 标 deprecated 一版，下一 Phase 移除（`CONTRACT.md §10` 口径）。

## 8. 验收

- `test_modal`：几何居中/底锚/钳制、视口高、自动隐藏边界、拇指数学与 core 同值、
  轨道命中三态、拖拽映射、空内容/单行/满屏边界。
- 现有 `tests/tui` 全绿，`test_runner` 聚合清单 +1。
- 主题五套 `ThemeValidate` 不新增失败（复用 Popup token，无新颜色）。

## 9. fork / xdiff / breakpoint 分段（D-T6收口，动作号以 CONTRACT §42 P3-bptui 10序为单源）

> 本节只写分段与动作号引用，不复述键值细节（键路/载荷/门测见 CONTRACT §26/§42 + `focused-gate.md` TC-FORK/XDIFF/FOLD-CRASH）。

- **fork两阶段（动作 `fork@6`）**：picker（候选=当前树用户消息 id 倒序最新在前，`RebuildForkCands`；空候选诚实 `no targets`）→ run（游标位经 `ForkRunAtSel`→`ForkRun` 执行；成功 `efResumeSession` 跳新会话，失败 `efStatusNote` 载 `ForkLastError` 留 picker；空槽先验槽长再 `ForkSessionEx`，空即 False 且不落盘，见 CONTRACT §26 D-T3句）。
- **xdiff两阶段（动作 `xdiff@7`）**：picker（候选=门面 `ListSessionsRecent` 近12会话剔除自身与隐藏）→ result（统计行 + `=`/`-`/`+` 行 + 无差异空态 `no differences`，与 S44 result同形；数据源为 `RebuildCrossDiff` 文本面镜像；跨口径冻结见 CONTRACT §36：`CrossDiffStats.LeftTools`=工具面总数`RightTools`恒0）。
- **breakpoint三段（动作 `breakpoint@4`）**：picker（候选=快照派生 `TuiBreakpointCands`，调用选择器）→ set（`efBreakpointSet` 载荷 `tool#10input` 关picker回动作栏）→ confirm（逐次命中人工确认，仅放行一次/阻断本次，无Always四层禁）；面板 row5只读见 CONTRACT §43。
