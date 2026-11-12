# 长期机制第 17 轮（/help 菜单可滚动 + /status 关闭后无半截状态行）

## ① 真 tmux 观察（无 LLM，日常第一动作）
`~/.cache/gotmp/opencode/ru24-help.py`：120×40 真 tmux，依次输入
`/help`、`Esc`、`/status`、`/model`，逐段采屏。

抓到两处真人不爽：

1. **`/help` 只显示 1 条命令**（`▸ /resume`），且 **↑↓ 无法浏览**——
   `SessionViewSlashGroupRows` 只按 `AHintRow` 截断、没有滚动；选中第
   10+ 项时屏上永远看不到。`/help` 是「帮助中心」（`tcHelp` 打开 slash
   菜单），实际不可用。
2. **`/status`（无参切换状态行）关闭后仍显示半截状态行**——
   `TStatusBarCtl.RenderLine` 在 `slmOff` 时预览为空，却继续追加工作台
   快捷键后缀 `kWBSuffix`，留下 `│   Enter 发送 · Esc 取消 …`。

## 四家对照（只读）
| 仓 | `/help` 浏览 / 状态行开关 |
|---|---|
| opencode | 命令面板可滚动、过滤；面板关闭即收起 |
| codex | `/help` 列出命令 |
| grok-build / dsh | 帮助面板 + 状态行可选 |
| **本仓现状** | `/help` 1 项且不可滚动；`/status` off 留半截 |

## 失败优先 / 门测
`tests/tui/test_session.lpr:TestSlashMenuScrollsSelection`（R-B24 腿）：
用真实 `TuiSlashCommands`（25 条）+ 分组，`ASelIdx=20`、可视 12 行，
渲染后断言选中项名字出现在 buffer 行里。
- 改前：选中第 20 项超出可视区 → 屏上无该项 → 红；
- 改后：滚动到可视区 → 绿。
`test_tui_session` **247/0**（既有 S20/S38/S46 slash 腿零回归）。

## 落地（R-B24，零新边）
1. `view.slash.SessionViewSlashGroupRows` 加**滚动**：先算「含分组标题
   的选中行号」，`LVisible >= 3` 且选中行超出可视区时设 `LSkip`，只渲染
   `LSkip` 之后的行走；`LVisible 1-2`（S20 的 subview 锚定小区域）保持
   原行号契约不变。
2. `session.statusbar.RenderLine`：`StatusLine.Mode = slmOff` 时清空
   `FLine` 且不追加工作台后缀（`LWB := False`），状态行区域由既有
   `ClearRect` 清空。
3. overlay/menu 分支判据保持 S20 原样（`Subview.Height = 0` / 非
   workbench 才走 overlay）——避免改动既有 3 行锚定契约。

## 证据（真 tmux）
- **滚动**：`/help` 后按 ↓×24，屏上依次出现
  `/plan` `/mermaid` `设置` `/compact` `/memo` `/animations` `/model`
  `/theme` 等后续命令（修前永远只见 `/resume`）。
- **状态行**：`/status` 关闭后 composer 状态行区域
  `Enter 发送 · Esc 取消` 残留 **0** 次（此前后缀常驻）。
- `make code888` RC=0；`test_tui_session` **247/0**。

## 观察项（登记不摊）
- `/help` 当前可视区 3 行（S20 契约锚定），滚动可浏览全部 25 条；若要
  「一次显示 10+ 条」的多行菜单，属 S20 布局契约升级，需同步
  `TestSlashOverlay`/`TestNarrowShort`/`TestSlashEmbedded` 的行号断言与
  布局文档，另开专项。
- `/help` 打开后 composer 底部出现 4 行 subview 空区（BOOT 无），属布局
  对 slash 模式的 subview 预留；与菜单可视区同一契约，登记待裁决。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
