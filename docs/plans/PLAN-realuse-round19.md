# 长期机制第 19 轮（工作台边框四边闭合）

## 来源
R-B26 登记的观察项：`/help` 前 composer 底部 4 行是纯空白，`/help` 后
变成了 `│`。同一轮量到 BOOT / HELP 的 composer 盒**都是 9 行**，差别只在
中间 4 行——不是布局高度问题，是边框在特定路径被抹掉。

## 根因（三处叠加）
1. **顶/底边按字节补 `─`**：`SessionViewFillBudget` 拿
   `System.Length`（UTF-8 字节）当显示列，`─` 占 3 字节 → 120 列只画出
   ~52 列（顶边）/ 41 列（底边），边线半截。
2. **`TRect.Right` 差一**：`Right` 定义为 `X + Width`（**不含**右边界），
   旧代码 `SetString(Workbench.Right, ...)` / 右侧竖边传 `Workbench.Right`
   都写到宽度外，被 buffer 裁掉——右边框与右上角 `╮` 从未画出。
3. **内层渲染覆盖边框列**：composer 的 `FillRect(Composer)` 从 `X=0`
   铺满整行；`svComposer` 的 `ClearRect(Subview)` 也含边框列；切换条
   `├─` 写在 `X+1` 且没有右端 `┤`；todo/plan/subagents/slash 子视图内容
   从 `X=0` / 全宽起写。边框先画、内容后画，于是被逐段咬掉。

## 修法（chrome 是最上层）
- `view.panel`：
  - `SessionViewWorkbenchTopText` 按 `StringDisplayWidth` 补到
    `AWidth-1`（末列留 `╮`）；`BottomText` 正好 `AWidth` 列
    （`╰` + `AWidth-2` 枚 `─` + `╯`）；删除按字节的
    `SessionViewFillBudget`。
  - `SessionViewTabbarRender`：`├──` 落在左边框列、循环后补 `┤` 落在
    右边框列。
- `session.frame`：
  - 右上角 `╮`、右侧竖边改 `Workbench.Right - 1`；竖边范围收到
    `Y+1 .. Bottom-2`。
  - composer 只清内区 `X+1 / Width-2`；`❯` 落 `X+2`、正文区
    `X+4 / Width-5`、光标区同内区（WORKBENCH §1 `│ ❯ 正文`）。
  - 新增 `TFrameCtl.WorkbenchBorder`：帧末重压左右 chrome（切换条行
    用 `├`/`┤`，其余行 `│`）。
- `session.subviews` / `session.view.subview` / `session.view.slash`：
  todo/plan/subagents/slash 菜单内容统一内缩 `X+1 / Width-2`；slash 菜单的
  `GroupRows`/`MenuHead` 增 `AX` 参数（覆盖层传 0，子视图传 `X+1`）。
- `session`：`FrameOverlaysCb` 在 `RenderSubview` 之后调
  `WorkbenchBorder`——子视图是帧末最后绘制的内容，边框最后再压一层，
  任何清屏/写宽都不再能咬出缺口。

## 门测
`test_session:TestWorkbenchBordersContinuous`（RB27）改为**按 cell 断言**，
不再依赖 UTF-8 字节位置：
- 顶边：最后一列 `╮`、倒数第二列仍是 `─`；
- 底边：`╰` / `╯` + 两段横线；
- 中间每一行：左列 ∈ {`│`,`├`}，右列 ∈ {`│`,`┤`}；
- 三个场景：BOOT、普通 `/`（slash 子视图菜单）、120×40 宽屏。
`test_tui_session` **249/0**（改前 RB27 红；S20/S38/S46 slash 腿零回归）。

## 证据（真 tmux 120×40，`-S 0` 精确可见屏）
- BOOT：工作台 31–39 行，**每行显示宽度都是 120**；顶边以 `╮` 收、
  底边以 `╯` 收；composer 行 `│ ❯ ...`、状态行 `│ ... │`、
  切换条 `├── ... ┤`、子视图 4 行左右 `│` 齐全。
- 普通 `/`：菜单在盒内（`│/ ...`、`│▸ /resume ...`），四边仍闭合。
- `/help`：12 行 overlay 盖 scrollback 底部，工作台盒不受影响。
- 修前：顶边 52 列、底边 41 列、右边框整条缺失。
- 相关套件：`test_layout` 15/0、`test_app` 42/0、`test_loop` 135/0
  （首轮 3 条 busy/picker/rename 时序红，隔离复跑全绿）、
  `test_scrollback` 49/0、`test_sessiontree` 46/0、
  `test_review_fixes` 11/0；`make check-modules` PASS。

## 同轮附带修复（R-B27b）：全新机器无配置首启 AV
验证 `FULL=1 make tui-load-gate` 时暴露：空 HOME（没有任何 config 层）下
`code888 tui` 启动 77ms 即 `EAccessViolation`，栈在
`code888.config.pas:664 GetOrigin` ← `LaunchTuiSock:567`。

**根因**：无配置文件时 `Cfg = nil`，`ACfgObj` 为 nil；R-B22 的启动提示直接
`TConfig(ACfgObj).GetOrigin('tools.exec_allowlist')`，等价于在 nil 实例上
取字段。`ResolveTrustedProfileOverride` / `ResolveProjectRoots` 都有 nil
守卫，唯独这一处漏了。

**修法**：
- `launch.policy` 增纯函数 `TuiAllowlistExplicitEmpty(AOrigin, ACount)`：
  `default`（未配置，含 nil）不提示；只有显式配置的空表才提示。
- `LaunchTuiSock`：`ACfgObj = nil` 时 `LAllowlistExplicitEmpty := False`，
  不再解引用；nil 与「未显式配置」同义。
- 门测：`test_app` 的 R-B22 腿增 5 条断言（default+0/3 不显式空；
  env/user+0 显式空；user+2 不空）。

**证据**：空 HOME 真 pty 启动不再 AV，正常进 TUI（`note: permission.profile
not configured…` + 四边闭合工作台）；`FULL=1 make tui-load-gate` **PASS**
（empty/12/63k 三档，63k first-frame 10.8ms / load 32.1ms / echo 3.3ms）。

## 探针同步
`smoke_tui._composer_has` 旧谓词假设 composer 行 lstrip 后以 `❯` 开头；
正确形态是 `│ ❯`（左框在前）。新增 `_composer_body` 先剥一层边框/空格，
无框窄档语义不变；round4/4b 的 composer 行提取同源改用它。load gate 的
echo-in-load 由「无样本」回到 3.3ms。

## 观察项（登记不摊）
- `plan` 视图的行截断已顺手改 `ClipToWidth`（CJK 安全）；slash 选中后缀
  `SessionViewSlashSelSuffix` 的列算术仍按字节（ASCII 下等价），另开刀。
- todo 选中行 marker 在 `X+1`，视觉上 `│❯` 偏紧；内边距是否统一为
  `│ ❯`（marker 与行首 mark 的关系）需 VIEWS/WORKBENCH 契约裁决。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
