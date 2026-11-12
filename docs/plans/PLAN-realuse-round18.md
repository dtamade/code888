# 长期机制第 18 轮（/help 专用多行菜单）

## 来源
R-B24 让 slash 菜单可滚动（`/help` + ↓ 能浏览 25 条），但 `/help` 仍是
S20 的 3/4 行可视区——打开只看到 1 条 `▸ /resume`，对「帮助中心」仍不
够。`TestSlashOverlay`/`TestNarrowShort`/`TestSlashEmbedded` 按固定行号
钉住 S20 布局契约。

## 设计（不动 S20 契约）
- `TTuiSlashState` 增 `Expanded: Boolean`（默认 False）。
- `tcHelp`（`/help`）置 `Expanded := True`；Esc / 菜单 Enter / 退格清空
  三处关闭路径复位 False。
- `SessionViewSlashOverlayRender` 增 `AExpanded`：expanded 时
  `LTopRow := Scrollback.Bottom - 12`（12 行），普通 `/` 仍
  `Bottom - 3`。
- `SessionViewSlashMenuRender` 增 `AExpanded`：expanded 直接走 12 行
  overlay（不受 subview 高度限制）；普通 `/` 保持 S20 的
  `Subview.Height = 0`/非 workbench → overlay(3 行)，否则 subview 分支。
- 链路：`TuiSession.RenderSlashMenu` → `TFrameCtl.SlashMenu` →
  `SessionViewSlashMenuRender` 传 `FState.Slash.Expanded`；
  `SlashOverlay` 旧路径传 False。

## 门测
`test_session:TestSlashExpandedHelp`（真实路径：输入 `/help` + Enter）：
- 断言 `Sess.State.Slash.Expanded = True`；
- 全屏扫描 0–29 行，必须同时看到 `resume`、`sessions`、`continue`
  （改前仅 `resume`，`sessions`/`continue` 不可见）。
`test_tui_session` **248/0**（S20/S38/S46 slash 腿与 RB24 滚动腿零回归）。

## 证据（真 tmux）
`ru24-help.py`：输入 `/help` 后同一屏显示
`/resume` `/sessions` `/new` `/rewind`（会话组）、`/continue`
`/optimize` `/cancel` `/review` `/breakpoint`（运行组）+ 快捷键提示——
修前仅 `/resume` 一条。

## 观察项（登记不摊）
- `/help` 打开后 composer 底部仍有 4 行 subview 空区（BOOT 无）；与
  slash 模式的 subview 预留同源，需布局契约裁决（`TuiLayout` 是否感知
  slash 模式），另开专项。
- `/help` 12 行 overlay 覆盖 scrollback 底部 12 行（菜单临时层，关闭即
  恢复）；如需「菜单开时压缩 scrollback」属布局契约变更。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
