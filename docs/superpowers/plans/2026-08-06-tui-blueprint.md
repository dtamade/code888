# M13 tui 实施计划 — 分刀推进

> 见蓝图 `2026-08-06-tui-blueprint.md`。旗舰 TUI，对标 grok-build + fafafa-grok-switch，超越。

## 刀 S1：TUI 骨架 + 主题系统 + 底部圆角抽屉

### P0 前置
- [ ] 摸清 core.tui `TApp` 事件循环用法（test_tui_app 参考）+ `theme.pas` 结构 + `borders` 圆角字符 + `overlay`/`widget` 可复用性
- [ ] 确认 code888.tui 现有骨架（是否有已开工目录）
- [ ] 三仓 + fafafa 参照已调查（蓝图 §2/§3）

### P1 反哺 core：底部圆角抽屉 widget
- [ ] `nextpas.core.tui.widget.drawer`：底部抽屉（圆角顶边 `╭───╮`，从底部滑出/收起，标题栏 + 内容区 + 拖拽把手 + 收起按钮）
- [ ] 动画：用 `TAnimator` easing 做滑入/滑出（时间基）
- [ ] 主题化：TStyle 边框/背景/标题

### P2 反哺 core：主题 Design Token + WCAG
- [ ] `theme.pas` 深化：`TTheme` 扩展（Surface/RowFocus/Dim/Focus/AccentDim/Ok/Warn/Err/TabOn）+ 多套 hue 共享对比阶 + `T` 循环切换
- [ ] WCAG 对比度校验函数（relativeLuminance/contrastRatio）+ 断言

### P3 code888.tui 骨架
- [ ] `RunTui(rt)`：core.tui `TApp` 事件循环（OnTick/HandleEvent/Render）
- [ ] `RenderSnapshot(snapshot)`：纯呈现，快照 → buffer
- [ ] 事件 → `TuiCommand{op,args}` → runtime 桩（RunTurnText/GetState/Cancel）

### P4 门测（RED）
- [ ] tests/tui/：骨架（TApp 驱动 + 快照渲染）、主题（token + 切换 + WCAG）、抽屉（渲染/滑出动画）
- [ ] mutation：去抽屉渲染 / 去 WCAG 校验 → 门测红
- [ ] 全量回归

### P5 收尾
- [ ] CONTRACT §1.5 S1 行 + ROADMAP M13
- [ ] 提交 `feat(tui): skeleton + theme + drawer (M13 S1)`

## 后续刀（蓝图 §4）
- S2 会话主界面（markdown/高亮/streaming + 输入 + slash）
- S3 窗口系统（模态 fafafa 风格）
- S4 鼠标 + 文件浏览器 + 代码编辑器
- S5 todo + diff 增强

## 风险
- core.tui `TApp` 用法需从 test 确认（无产品示例）
- 抽屉反哺 core 需遵守 core 编码规范 + 补 core 测试
- 主题深化可能影响现有 TTheme 调用方（需向后兼容）
