# 长期机制第 20 轮（工作台子视图区 0 行：composer 态收成 5 行）

## 来源
R-B26/R-B27 的最后一个观察项：BOOT 时工作台盒子 9 行，其中 4 行是空的
子视图区。WORKBENCH §1 的契约写的是「子视图区 0..M 行」，composer 态应为
0；实现却恒按 `TuiSubviewLines` 预留 4 行。120×40 下这是 10% 的屏幕被空盒
吃掉，也是「高级感」最直接的缺口。

## 设计
- `TuiLayout` / `TuiLayoutTree` / `TuiLayoutRailW` 增 `ASubviewActive`
  （默认 `True`，旧调用零改）：
  - `False`（composer 态）→ `LSubH := 0`，容器 = 顶边 + 输入 + 状态 +
    切换条 + 底边 = **5 行**；`Scrollback` 增加 4 行；
  - `True` → 仍走 `TuiSubviewLines`（现有 1..kSubviewMaxH 逻辑）。
- `SessionViewFrameRender` 增 `ASubviewActive`；`TuiSession.Render` 传
  `FState.Subview <> svComposer`。生产路径唯一的布局调用点。
- `/help`（`tcHelp`）显式 `Subview := svComposer`：它走 12 行 expanded
  overlay（覆盖 scrollback），不需要子视图区；否则 `/help` 仍会留下 4 行
  空白。
- 切换条仍常驻（打开各子视图的入口）；Tab 循环回 composer 时盒子收窄、
  scrollback 增高，符合「动态高」契约。

## 门测
- 新增 `test_session:TestWorkbenchCompactHeight`：
  - BOOT：`Workbench.Height=5`、`Subview.Height=0`、`Scrollback.Height=24`
    （100×30），顶/底边框仍在；
  - 输入 `/`：9 行、子视图 4 行、`resume` 在子视图区可见；
  - Esc：回到 5 行、scrollback 恢复 24、旧子视图 4 行**无菜单残影**、
    底边仍闭合。
- `test_layout` 的 `TestWorkbenchHeight` 增 composer 态三断言
  （5 行 / 0 行 / scrollback 18 行 @120×24；3 行输入 → 7 行）。
- 动态高使一批固定行号断言失效，改为**从布局/内容定位**（不是放宽）：
  - `TuiLayout(100,30,False,1,False)` 取 status/composer/top/bottom/hint；
  - 滚轮/轨道测试用 `Scrollback.Height` 推导 offset 与 page；
  - 导航 tick 点击用 `NavTickCell` + 环区几何现算；
  - 模态测试用 `FindRow` 找标题/统计行，再断言相对行偏移；
  - `FindRow` 同时比对 `RowAsString` 与去空格 `RowText`（CJK 宽字安全）。
- `test_tui_session` **250/0**、`test_layout` **15/0**。

## 证据（真 tmux 120×40）
- BOOT：工作台 **33–37 行（5 行）**，每行显示宽度 120，四边闭合；
  修前 29–37 行（9 行，4 行空白）。
- 输入 `/`：29–37 行（9 行），slash 子视图 4 行，菜单可浏览。
- `/help`：工作台保持 33–37 行（5 行），12 行帮助 overlay 在
  scrollback 底部（21–31 行），不再有空白子视图区。
- `/todo`：9 行、4 行清单（`│❯▶[中] read the files` 等）；Esc 后回到
  5 行，原 4 行变回 scrollback，无 `resume`/todo 残影。
- 全 TUI 套件 `make test-tui` **RC=0**；`test_loop` **135/0**；
  `test_app` **42/0**。

## 观察项（登记不摊）
- Tab 在 composer↔todo 间切换会改变盒子高度，scrollback 随之重排；这是
  WORKBENCH §1「动态高」的既定语义，若未来改为固定高需先改契约与门测。
- slash 菜单打开/关闭同样有 4 行高度变化；文本行号会移动（门测已按语义
  定位，不再钉死行号）。

## 纪律
不改裁决、不放宽断言、零公网、`v0.1.0` tag 不动。
