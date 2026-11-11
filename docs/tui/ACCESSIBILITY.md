# 编辑器 / TUI 可访问性（现行结论）

> 本页是 T8.6 的**唯一现行可访问性结论**。能力矩阵见 [`README.md`](README.md)，
> 架构见 [`DESIGN.md`](DESIGN.md)，性能口径见 [`PERFORMANCE.md`](PERFORMANCE.md)。
> 门：`make check-tui-contrast`（复用 `tests/tui/test_tui_theme.lpr` 的对比度
> 断言，不新建第二套对比度算法）。失败即阻断，不放宽阈值。

## 1. 对比度（自动门，逐主题）

- 单源：`code888.tui.theme.pas` 的 `RelativeLuminance` / `ContrastRatio`
  （WCAG 相对亮度公式）；阈值常量 `CODE888_TUI_THEME_CONTRAST_MIN = 3.0`
  是**硬门下限**（`TuiThemeValidate`，阻断）。
- **正文可读性按 WCAG AA 4.5:1**：`TestThemeContrast` 对全部 5 套主题
  （`ttGrokNight / ttObsidian / ttAtelier / ttCatppuccinMocha / ttTokyoNight`）
  断言 `ContrastRatio(Text, Bg) >= 4.5`、`ContrastRatio(Dim, Bg) >= 3.0`。
- 另由 `TuiThemeValidate` 的 K128–K136 系列腿守护：Link / Dim / 语法关键字 /
  字符串 / 数字 / 类型 / 操作符 / 语义 Ok/Warn / 弹窗文本 / 弹窗标题 /
  弹窗边框 / 弹窗滚动条 / 主区 Rail 激活态，逐项有最小对比度与「不同色」
  距离断言。**`make check-tui-contrast` 跑的就是这套**，故意把前景调到低对比
  会精确红（门测 `TestThemeValidateCatches` 为负控）。

## 2. 不只靠颜色（自动门 + 代码事实）

- 诊断严重度**同时**用符号与文本，不单靠色相：
  `EditorDiagnosticSeveritySign`（`diagnostics.pas`）产出 `E/W/I/H` 一类
  ASCII 符号，被页控（`session.editor.pas` 诊断行）与问题面板
  （`session.view.problems.pas`）两处消费；`EditorDiagnosticSeverityName`
  提供文本名。色弱/单色终端下信息不丢失。
- 审阅面板接受态用 `[x]` / `[ ]` 字面量（`tui.review.ReviewRenderRows`），
  状态栏/工具失败用 `✖`/`✗` 字形 + 文本，均非纯颜色编码。

## 3. 仅键盘（人工检查表，逐项可复验）

| 项 | 入口 | 期望 |
|---|---|---|
| 打开命令面板 | Ctrl+P | 全键盘可达，↑↓/Enter/Esc |
| 编辑器内逐 hunk 审阅 | 命令「审阅补丁」 | 空格切换 / y 应用 / n 拒绝 / Esc 中止 / j/k 移动，全键 |
| 问题面板 | Alt+P 开合、F8/Shift+F8 跳转 | 模态开时吞键，关闭后交回正常键路 |
| 诊断解释/修复 | 命令面板 2 项 | 无需鼠标；失败给文本 hint |
| 恢复未保存编辑 | 启动提示 + `/editor.recoverApply` | 键盘完成，写 `.recovered` 副本不覆盖原件 |
| 文件/树/弹层 | Enter/Esc/方向 | 无「只能点」的操作 |

## 4. 高对比主题

- 5 套主题共享同一对比阶（`TuiThemeBuild`），切换 `Next` 循环；每套都过
  第 1 节的 4.5:1 门。高对比偏好可通过选 `ttObsidian` / `ttTokyoNight`
  获得（同为暗底、更高分离度），**无需另建主题**，避免第二套配色漂移。
- 高对比快照由 `scripts/check-tui-snapshots.sh` 管（T8.5 范围），本页只
  记录结论：主题切换后对比度门仍须绿。

## 5. 终端屏幕阅读器限制（如实写明，不伪装支持）

TUI 是**字符网格 + ANSI 属性**协议，不是可访问性树（无 ARIA / 无语义节点 /
无焦点播报）。因此**不宣称**兼容图形屏幕阅读器：

- 限制：屏幕阅读器通常只能读到终端模拟器暴露的纯文本行，读不到「这是按钮
  / 这是选中项 / 严重度是错误」这类语义；刷新会整屏重绘。
- 替代路径（README 亦须指向本页）：
  1. **外部编辑器**：所有文件编辑可在用户自选的可访问编辑器中完成，
     code888 只负责会话/agent 流程；
  2. **纯文本输出**：`code888` 的非 TUI 子命令（CLI）输出线性文本，
     可重定向/管道到屏幕阅读器友好的工具；
  3. 诊断/补丁走文本 hint 与 fenced diff，可复制到外部工具阅读。

## 6. 门与回归

- `make check-tui-contrast`：复用 `test_tui_theme`，零新对比度算法。
- `make docs-check`：校验本页链接与计数单源（不复制数字）。
- 负控：`TestThemeValidateCatches` 把 `Fg` 调到与 `Bg` 同色时对比度门精确红；
  正常态全绿。改动主题配色必须同时重跑 §1 门。
