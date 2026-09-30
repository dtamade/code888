# TUI view 裁决（T4：20 单元 keep/merge 去向；收敛标准附后）

> 冻结依据：`wc -l src/code888.tui.session.view.*.pas` 实测 + 职责бит（零持有全转发 vs 单判据/单绘制）。
> 执行：keep = 保留（单源委托）；merge = 并回目标单元（一行转发 + deprecated 删版号 `0.2.0`）；del = 删除（调用方已迁）。

| # | 单元 | 行数 | 去向 | 理由 |
|---|------|------|------|------|
| 1 | `seam` | — | keep | 注入契约唯一接缝（27 `of object` + `THoverTarget`），换实现只动它 |
| 2 | `frame` | — | keep | 帧六段装配（viewport/side/composer/confirm  orchestrator），调用方 `session.pas` 经此 |
| 3 | `coord` | — | keep | 坐标/导航 ticks 纯几何（`TNavTickCellRec/Jump` 真类型宿主） |
| 4 | `geom` | — | merge→`coord` | 浮层几何与坐标同源，单判据；并回后 `geom` 一行转发 |
| 5 | `hover` | — | keep | hover 目标判定（`TSessionHover` 读 `state`，归任一侧都成环，独立正确） |
| 6 | `sel` | — | merge→`selection` | 自述零持有全转发（`sel.pas:3`）；叶 `selection` 为真源 |
| 7 | `anim` | 89 | keep | 动画帧/脏窄口唯一入口（T2 已迁 Full），渲染面不直调叶单元的分层点 |
| 8 | `confirm` | — | keep | 确认盒绘制（审批四视图的渲染宿主，T10 在此扩展档位面） |
| 9 | `modal` | — | keep | 可复用窗壳（`modal.pas` 叶 + 本聚合面；外壳→原语方向正确） |
| 10 | `picker` | — | keep | 会话 picker 分组/过滤/预览绘制（T5 复用其模式建文件 picker） |
| 11 | `slash` | 303 | keep | slash 菜单绘制（T2 已直调 render.row；命令名表在 `tui.slash`） |
| 12 | `status` | 112 | merge→`app.status` | 状态条拼装与应用状态行同源；视图侧只留调用 |
| 13 | `subview` | 323 | keep | 子视图容器（工作台/切换条绘制，键位 `subview_next` 消费） |
| 14 | `image` | — | keep | 图片占位/放置绘制（T6 消费侧，render 方法的视图端） |
| 15 | `question` | 64–66 | merge→`approval`（新） | 与 permission/plan/confirm 同构（标题+正文+布尔+CanAccept）；见下 |
| 16 | `plan` | 64–66 | merge→`approval`（新） | 同上 |
| 17 | `permission` | 64–66 | merge→`approval`（新） | 同上；判据仍经 `workspace.permission` 单源 |
| 18 | `review` | — | merge→`review`（叶） | 模型/编排在 `session.review` + 叶 `review`；视图侧只留调用 |
| 19 | `panel` | — | keep | 工作台面板几何（窄屏合并行判据宿主） |
| 20 | `fold` | — | keep | 折叠摘要行绘制（投影折叠的视图端，`ViewportFoldBudget` 消费） |

## approval 泛化（T4→T10）

- 新 `view.approval` view-model：`{Kind: (apPermission, apPlan, apQuestion, apConfirm); Title, Body; Options; Selected; Allowed, NeedConfirm, LegiblePainted}` + `ApprovalCanAccept`（`ConsentCanAccept` 单源）+ question 专用 `SelectionOk`。
- 旧三单元各留一行转发 + `deprecated 'use view.approval (REMOVAL_IN 0.2.0)'`；渲染仍走 `view.confirm`；门测 `test_session` K4 三项零改全绿为前置验收。

## 三树命名（A3）

- `tui.tree`：响应派生索引（`TSessionResponseTree` 投影/导航/tokens）——名中 `Response` 已隐含，注释冻结“派生只读，不持会话”。
- `tui.sessiontree` + `sessiontree.view`：左栏会话导航（只读 meta 镜像）——注释冻结“导航只读，不承载对话语义”。
- `tui.session.tree`：会话内树控制器（`TTreeCtl`，借 `FScrollCtrl` 实例）——注释冻结“控制器借用，不新建滚动数学”。
- 不改名（改名 churn > 收益；调用方 20+ 处）；以归属注释 + 本裁决表冻结代替。

## 剪贴板单出口（A7）

- 纯决策单源：`session.clipboard`（策略：读哪块/上限/拒绝不截断）。
- 编排出口：`session.clipop`（执行：子进程 deadline + 落临时文件 + DCS）。
- 传输链：`cliptext`（文本链）+ `clipimage`（位图链）同形 Wayland→X11→macOS 抽 `ClipRunChain` 公共（T4 内执行，超时/上限走 version 单源）。
- `RunTimeout` 同形链合并一项；`PRIMARY` 支持与否 T6 书面裁决。

## COMPAT 删版号（A9）

| 垫片 | 去向 | 版本 |
|------|------|------|
| `port.pas:173-204 IRuntimePort` 组合别名 | 删除 | `REMOVAL_IN 0.2.0` |
| `scrollback.compat` 旧投影转发 | 删除 | `REMOVAL_IN 0.2.0` |
| `blockrender` 串注册重载 | 删除 | `REMOVAL_IN 0.2.0` |
| `render.InvalidateLastView` | 保留一版（fold 切换手动作废，`fold.pas:112` 仍调） | 转正（去 deprecated，时序仍由世代通知内聚） |
| `scroll.Render` 三参重载 | 已删（T2 C4） | — |

## 收敛标准（书面化，K16a 同源）

1. 单源委托保留（纯函数/纯编排 + 被 ≥2 调用方复用）。
2. 纯透传壳删除/并回（一行转发 + deprecated 删版号；调用方零逻辑改动）。
3. 同构四视图合并为一泛化（字段并集 + Kind 区分 + 单 CanAccept）。
4. 改名仅当“名错且调用方 ≤3 处”，否则注释冻结（churn < 收益才改）。
