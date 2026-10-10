# 滚动与滚动条设计（M13 · SCROLL）

> 状态：活跃（设计 v1，2026-08-09）· 全项目统一滚动语义 + 鼠标拖拽 + 自动隐藏
> 关联：LAYOUT.md（槽位几何）· VIEWS.md（可滚动区域清单）· S4/S5（scrollback 定位）
> 权威落点：core `widget.scrollbar`（`IScrollbar`：HitAt/OffsetFromDragY/Thumb/Page）+
> code888 统一滚动控制器（`code888.tui.scroll`）

## 0. 设计目标

1. **一处滚动语义，处处一致**：scrollback / slash 列表 / todo / subagents /
   session picker 全部复用同一滚动组件与键位——不允许各写各的滚动。
2. **鼠标拖拽**：拖动手柄滚动（core 已实现数学）；轨道点击翻页。
3. **键位全覆盖**：↑↓（行）/ PageUp·PageDown（页）/ Home·End（首尾）。
4. **自动隐藏**：内容不溢出（visible ≥ total）→ 滚动条不渲染；
   键位/滚轮能力保留（隐藏 ≠ 禁用）。
5. **零自研**：滚动模型/命中/拖拽映射全部 core `IScrollbar`；code888 只做
   控制器接线（区域 → 模型 → 渲染/事件）。

## 1. 统一滚动模型

```pascal
{ 滚动区域 = 模型三元组 + 渲染/交互（core IScrollbar 已含全部数学） }
TuiScrollModel = record
  Total: Int64;      { 内容总行数 }
  Visible: Integer;  { 视口行数 }
  Offset: Int64;     { 首可见行 }
end;
```

- 转换：`IScrollbar.WithTotal/WithVisible/WithOffset` → `ThumbStart/ThumbSize`
  手柄几何、`Clamped` 钳制、`PageUp/PageDown` 分页步长——**全部复用 core**。
- scrollback 接入：现有 `ViewRow0`（S4/S7 follow/fixed 语义）输出 Offset，
  控制器只做「键位/鼠标 → Offset 变更 → 模型回写」——不变更 S4 定位核心。

## 2. 键位全景（统一）

| 键 | scrollback | 列表类子视图（slash/todo/subagents/picker） |
|----|-----------|---------------------------------------------|
| ↑ / ↓ | 已保留（焦点下为编辑语义） | 选择上/下（列表导航 = 滚动） |
| PageUp / PageDown | 滚动一页（已有） | 滚动一页 |
| Home | 滚到首 | 列表首项 |
| End | 滚到尾（回底 follow，已有） | 列表末项 |
| Ctrl+L | 回底 | —（子视图内不冲突） |

- 语义分层：scrollback 的 ↑↓ 在**滚动焦点**下为行滚（§6 焦点模型）；
  列表类区域 ↑↓ = 选择移动（选择即滚动，同一 Offset 语义）。
- 全部键位走 `TuiMapKey`（S7 input 桥）扩展，不散落。

## 3. 鼠标交互

| 输入 | 行为 | 实现 |
|------|------|------|
| 滚轮（区域上） | 滚 3 行（已有） | core 鼠标事件 |
| 拖动手柄 | 手柄跟随；Offset = `OffsetFromDragY(track, y)` | **core 复用** |
| 点击轨道上方 | PageUp 一页 | `HitAt → shAbove` + `PageUp` |
| 点击轨道下方 | PageDown 一页 | `HitAt → shBelow` + `PageDown` |
| 拖拽中滚出轨道 | 钳制到首/尾（`Clamped`） | core |

- 拖拽状态：`ScrollDragActive`（TTuiState）；拖拽中动画暂停（UX.md §1.4 交互优先）。
- 拖拽优先级 > 选区拖选：命中点在滚动条槽位 → 滚动语义；
  消息区 → 选区语义（§7.3 事件路由补充判定）。

## 4. 自动隐藏规则

- `Visible >= Total`（无可滚空间）→ 滚动条**不渲染**（槽位让给内容，
  scrollback 满宽）；键位/滚轮仍生效（滚过头钳制，无感）。
- 内容溢出但 offset=0 且 follow → 正常显示（有滚动余地）。
- 隐藏判定属于布局/渲染（每帧一次比较），不进模型——零状态。
- 字符选择：thumb = `█`、track = `░`（Dim）；**圆角容器内不画滚动条**
  （工作台子视图内部滚动用窄条 `│` 或省略——未决 3）。
- 与 LAYOUT 槽位：主区右侧 1 列槽位（grok `scrollbar_x = right - gap - 1`
  语义，LAYOUT.md §3 已有）；隐藏时槽位回收。

## 5. 复用清单（全部可滚动区域）

| 区域 | 组件 | 隐藏条件 |
|------|------|----------|
| scrollback（主区） | IScrollbar + 现有 ViewRow0 | visible ≥ total |
| slash 列表（工作台内嵌） | IScrollbar + core list | ≤ 可见行 |
| todo 子视图 | 同上 | ≤ 可见行 |
| subagents 子视图 | 同上 | ≤ 可见行 |
| session picker（覆盖层） | 同上 | ≤ 可见行 |
| 右栏 Tools 面板 | 同上（8 项内不滚） | 面板隐藏时 |

- 控制器（无状态，多实例短命复用 core 滚动数学）：`TuiScrollCtrl`
  （区域 → 模型映射 + 键位/鼠标接线），各区域注册即得——新区域 = 注册一行。
  实例由持有者持有、不入装配（`scroll.pas:41-44`）：modal/sessiontree 均为
  用时 `Create`、用完 `Free` 的局部实例（`modal.pas:129` 等）。

## 6. 三仓对照与超越点

| 维度 | grok | opencode | codex | 我们 |
|------|------|----------|-------|------|
| 滚动条 | 右侧槽位 + 手柄（几何配置化） | 自带滚动 | ratatui scrollbar | core IScrollbar（同族） |
| 鼠标拖拽 | 有 | 有 | 有 | **core 数学复用** + 统一控制器 |
| 自动隐藏 | 未明示 | 滚动条常显 | 配置 | **visible ≥ total 自动隐藏（规则化）** |
| 键位 | 自定义 | 前端映射 | 键位表 | **全景统一表（↑↓/Pg/Home/End）** |

超越点：
1. **隐藏规则化**（visible ≥ total 回收槽位）——grok 滚动条常驻，codex 需配置。
2. **控制器无状态复用**——一处接线，所有区域生效（三仓各自区域独立滚动实现）。
3. **拖拽数学在 core**（OffsetFromDragY）——code888 只接线，无自研滚动几何。

明确拒绝：各区域独立滚动实现（grok 各 widget 自带）；滚动条常驻（浪费槽位）。

## 7. 切片

| 切片 | 内容 | 门测 |
|------|------|------|
| S21 统一滚动 | TuiScrollCtrl（区域注册 + 键位全景扩展 TuiMapKey + 鼠标拖拽/轨道点击接线）+ 自动隐藏规则 + 主区接入 | 键位表、拖拽 OffsetFromDragY 映射、轨道点击翻页、隐藏判定（visible≥total）、主区跟随/固定语义回归 ✅（test_scroll 6/6：隐藏/Thumb 数学/命中区/拖拽映射/分页钳制/渲染；test_session 23/23：滚轮 3 行+follow 物化、轨道点击翻页、拖拽回写、自动隐藏、拖拽停动画） |

S21 依赖 S9（槽位 rect）与 S10（会话接入）；子视图接入随 S14/S20（list 组件）。

> M-P2S 留存窗（R-standalone M，2026-10-10）：`TScrollbackModel.SetRetainBlocks`（0=不限默认零行为变化；>0=只留尾部 N 块，超量从头丢弃 + 世代递增 + 布局全量重建；RetainedDropped 累计可观测）+ 快照/行追加三入口同语义；真源 `events.jsonl` 永不动，窗外即忘，恢复走会话真源重建。三仓对照：借 grok 按需度量/视口钳制思想（丢弃后视口按新总量钳制），拒 codex 覆盖式 compaction（改写历史）+ grok 有界 journal Full 错（渲染模型不抛错）+ opencode 上下文超限才 compact（渲染与上下文分层）；实现不 \`uses\` 对照仓。门测 `test_scrollback` +4（默认关/留尾/负即零/视口钳制）。

## 8. 未决问题

1. 工作台子视图内的滚动条形态（窄条/省略）——实现时按空间定。
2. 拖拽滚动条时是否显示「位置百分比」提示（状态行）——建议要（反馈感）。
3. narrow 档滚动条槽位是否保留（内容空间优先——建议隐藏槽位，滚轮可用）。
