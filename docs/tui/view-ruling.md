# K16a view.* 逐单元 keep/merge 裁决表（执行记录）

> 收敛标准（书面）：单源委托保留（窄口守分层，渲染面不直调叶单元），纯透传壳删除/并回。
> 判据：自有决策（几何/判据/状态产物）= keep；零自有决策且调用方唯一 = merge 回调用方；零自有决策但多调用方共享 = keep（守分层）。
> 前置对照：三仓共享原语层必须小（codex line_utils 76 行 / opencode util 最大 193 行 / grok line_utils 503 行）。

| # | 单元 | 行数 | 自有决策 | 调用方 | 裁决 | 理由 |
|---|------|------|----------|--------|------|------|
| 1 | view.geom | 113 | 宽度钳制/居中/截断判据 | slash/modal/抽屉/工作台/复核 | keep | 多调用方共享原语，合并即重复实现 |
| 2 | view.coord | 137 | 视口首行/命中反查/跟随态 + 导航刻度产物 | frame/hover | keep | 解 frame↔hover 环的共同底，合并即复环 |
| 3 | view.sel | 181 | 列口径选词/选行 + 自滚阶梯/方向（CJK 修正） | frame/pointerctl | keep | CJK 列换算 + 自滚不变式是自有决策，非透传 |
| 4 | view.fold | 155 | 折行 span 计算 + SpanArray 产物 | frame | keep | 折叠投影唯一实现，调用方只消费不重算 |
| 5 | view.hover | 480 | hover 命中/高亮判据 + ClickAction 类型宿主 | frame/state | keep | 真类型跟用它的单元走（ClickAction 归 hover 防环） |
| 6 | view.frame | 344 | 视口渲染组装 | session | keep | 视口组装面，合并回 session 即复胖 session.pas |
| 7 | view.modal | 300 | 模态几何/滚动轨判据 | session | keep | M13 收口模态外壳实现面 |
| 8 | view.panel | 329 | 面板布局判据 | session | keep | 面板关注点独立 |
| 9 | view.slash | 303 | slash 菜单过滤/排序判据 | session | keep | 菜单判据独立 |
| 10 | view.review | 286 | 复核 diff 分组/接受判据 | session/review | keep | 复核关注点独立 |
| 11 | view.picker | 208 | picker 过滤/选中判据 | session/pickerctl | keep | picker 判据独立 |
| 12 | view.subview | 323 | 子视图切换判据 | session | keep | 子视图关注点独立 |
| 13 | view.status | 112 | 状态条文案/几何 | statusbar | keep | 状态条窄口 |
| 14 | view.confirm | 100 | 确认框六件文案/行几何 | session/input | keep | K4 三视图渲染走 confirm，合并即失共享 |
| 15 | view.anim | 89 | 动画帧/ spinner 节拍（按值传时钟） | session | keep | 渲染面不直调 motion/dirty 叶的分层口 |
| 16 | view.image | 109 | 图片占位/引用判据 | session/img | keep | 图片关注点独立 |
| 17 | view.seam | 105 | 27 个 of object 注入契约 + THoverTarget | 全族 | keep | TUI 与 session 唯一接缝，换实现只动它 |
| 18 | view.permission | 64 | PermViewModel + Legible/CanAccept | session | keep | K4 三视图之一，consent 门控窄口 |
| 19 | view.plan | 64 | PlanViewModel 同形 | session | keep | K4 三视图之一 |
| 20 | view.question | 66 | QuestionViewModel + 选中界内判据 | session | keep | K4 三视图之一 |
| — | view（旧类型门面） | — | — | — | 已删除 | M13 刀 8/9 已删（见 CONTRACT §4），本次零复活 |

执行结果：20 行全 keep（0 merge/delete）；旧门面保持删除。收敛标准落盘，调用链 session→view.*→selection/render/scroll 为既定分层（t17b），非碎片。
