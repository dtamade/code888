# M13 tui 综合设计蓝图 — 旗舰 TUI（对标 grok-build + fafafa-grok-switch，超越）

> 目标：Pascal 界的旗舰级 AI agent TUI。三仓对照（codex/opencode/grok）+ 参照项目（fafafa-grok-switch 窗口样式）择优超越。
> 呈现只认 `nextpas.core.tui`；Agent 命令只经 runtime；性能优先（动画/渲染超越 grok）。

## 1. 需求清单（用户愿景）

| # | 能力 | core.tui 现状 | 落地方式 |
|---|------|--------------|---------|
| 1 | 完整主题系统 | `theme.pas` TTheme(Dark/Light/Nord/Dracula) | 深化：Design Token + 可切换 + WCAG 对比度约束（反哺 core） |
| 2 | 窗口系统（模态，参考 fafafa） | `widget.modal/dialog/panel` | 编排 + 圆角/居中/两侧透出风格（fafafa 参照） |
| 3 | 强化高级感 | borders/style/color | 圆角边框/芯片/滚动条/交界符 |
| 4 | 完全鼠标 + 键盘 | event(TMouseEvent) + interaction(HitTest/TPointerCapture) + keybind | 编排：渲染与命中共用几何（fafafa hitTest 哲学） |
| 5 | 代码编辑器窗口 + 文件浏览器 | `widget.input_editor` + `widget.file_tree` | 编排 |
| 6 | todo 编辑器 | — | code888.tui 自写 widget 或反哺 core |
| 7 | markdown 渲染 | `widget.markdown` | 编排 |
| 8 | 代码高亮 + 更好 diff + 高亮 | `widget.diffview` | 编排 + 反哺增强 |
| 9 | 底部圆角抽屉 | **缺** | **新建**（反哺 core，圆角底部抽屉） |

**原则**：通用能力反哺 core（§0.2.1）；code888.tui 只做编排与产品语义；呈现绝不经手 termios。

## 2. 三仓对照（grok 为性能基准，要超越）

| 维度 | grok-build | opencode | codex | code888 超越策略 |
|------|-----------|----------|-------|-----------------|
| 动画 tick | 33ms 30fps，3 态(None/Slow/Fast) | 16ms 事件批量 | ratatui 事件驱动 | core.tui `TApp` 分层 tick + `TAnimator` 时间基 easing（8 曲线） |
| 绘制 | 全 buffer cell diff + 零输出丢弃 | Solid 响应式 | ratatui 增量 | core.tui `TBuffer.FDirtyRows` **脏行位图**（超越全 buffer diff） |
| 渲染线程 | writer 线程 + 序列确认 | 单线程 | 单线程 | core.tui 支持；背压吸收 |
| 输入优先 | ACP 批 32 + input_rx.is_empty 门 | keymap | select 复用 | `TApp` 事件循环 + 输入优先门控 |
| 动画丰富度 | spinner/pulse/blink（帧计数） | 少 | 少 | core.tui `TAnimator` 多槽 easing + `TSpinner` 自定义帧 + `TTransition`（时间基，比帧计数更平滑） |
| 视觉高级感 | ratatui 基本 | Solid | ratatui | **fafafa-grok-switch 风格**：圆角边框/主题 token+WCAG/芯片/滚动条/交界符 |

## 3. 参照 fafafa-grok-switch 的高级感清单（复刻/超越）

- 圆角边框 `╭─╮ │ ├─┤ ╰─╯`（core.tui.borders）
- 主题 Design Token（20+ 变量，3 套 hue 共享对比阶，`T` 循环）+ **WCAG 硬对比度约束**（Surface/RowFocus/Dim 断言）
- 居中模态（`(term-box)/2`，不压 footer）+ 标题居中 + `[X]` 右对齐 hover accent
- 无 dim、两侧透出底层（只盖中间）
- 全屏铺底 + 防 SGR 断色
- 可点芯片 `[标签 键]`、hover accent Bold、自动裁剪
- 双栏交界符 `┬┴┼├┤` 无缝衔接
- 滚动条 `│` 轨道 + `█` accent 滑块
- 鼠标+键盘**同源 hitTest**（渲染与命中共用几何，单一数据源）

## 4. 阶段划分（分刀实施，一次一刀）

| 刀 | 内容 | 门测 |
|----|------|------|
| **S1** | TUI 骨架：`RunTui(rt)` 事件循环 + 快照渲染 + **主题系统接入**（token + WCAG）+ 底部圆角抽屉（新建反哺 core） | test_tui 骨架/主题/抽屉 |
| **S2** | 会话主界面：markdown 渲染 + 代码高亮 + streaming + 输入区 + slash 命令分发 | 渲染/命令分发 |
| **S3** | 窗口系统：模态（fafafa 圆角/居中/两侧透出）+ 高级感深化 | 模态/主题 |
| **S4** | 鼠标（hitTest 同源）+ 文件浏览器 + 代码编辑器窗口 | 鼠标/文件/编辑 |
| **S5** | todo 编辑器 + diff + 代码高亮增强 | todo/diff |

## 5. 架构（code888.tui）

```
RunTui(rt)                        -- 入口（cli 调用）
 ├─ core.tui.TApp 事件循环         -- Run/OnTick/HandleEvent/Render
 ├─ 主题 TuiTheme                 -- Design Token + 切换 + WCAG
 ├─ 会话视图 SessionView           -- markdown/高亮/streaming 渲染
 ├─ 输入区 InputArea               -- 文本 + slash 解析 → TuiCommand → runtime
 ├─ 窗口管理 WindowManager         -- 模态/抽屉栈（fafafa 风格）
 ├─ 鼠标 MouseManager              -- hitTest 同源
 └─ 抽屉 Drawer                   -- 底部圆角抽屉（新建）
```

**约束**：
- Agent 命令：`TuiCommand{op,args}` → runtime（RunTurnText/GetState/Cancel）；不直接改 Session/workspace
- 呈现：只经 core.tui；不散落终端控制序列
- 性能：脏行部分重绘 + 时间基动画 + 输入优先 + 背压吸收

## 6. 反哺 core 清单

- 底部圆角抽屉 widget（`nextpas.core.tui.widget.drawer`）——通用能力
- 主题 Design Token + WCAG 对比度校验（`nextpas.core.tui.theme` 深化）
- （可选）diff + 代码高亮增强

## 7. 测试策略

- `tests/tui/`：test_tui 骨架（事件循环/主题/抽屉）
- 渲染用 core.tui backend.test（内存 buffer，可断言）
- 命令分发：`TuiCommand` → runtime 桩（断言 op）
