# 长期机制第 7 轮（WriteFile 工具结果物化写入内容）

## ① 真 tmux 观察（本地 mock、零真端点、零仓库写入）
`~/.cache/gotmp/opencode/ru7-observe.py` + `realuse-r7-screen.txt`：
真人让 agent 写一个 79 字节的 Pascal 程序（`hello.pas`），真 tmux 屏上：

```
▶ WriteFile
✎ Write hello.pas · written 79 bytes     ← summary
written 79 bytes                         ← body（同一句重复）
Done - wrote hello.pas.
```

抓到两处真人会不爽：
1. **写了什么完全看不到**：`program hello` / `WriteLn` / `hello from round 7`
   屏上零命中；展开也只有 `written 79 bytes`（body 只放了工具返回摘要）。
2. **summary 与 body 重复同一句**，白占屏。

根因（确定性）：`scrollback.projection.BuildToolResultBody` 的 `WriteFile`
分支只 `AppendParsed(ARes.Text)`，而工具返回 `ToolWriteFile`
（`tools.fs.pas:590`）恒为 `'written N bytes'`。**写入内容在工具 input 的
`content` 字段**，`ToolInputStr('content')` 已有能力，投影层却没接。

## 四家对照（只读）
| 仓 | 写文件结果呈现 | 借鉴/拒绝 |
|---|---|---|
| opencode | 写类工具在 TUI 走内容/diff 呈现（非纯字节摘要） | **借**：写操作要让真人核对内容 |
| codex | 变更以 patch/内容面呈现 | 借「内容可见」 |
| grok-build / dsh | 工具结果结构化成卡片/截断标记 | 借「截断态可观测」 |
| **本仓现状** | WriteFile body = `written N bytes`，input content 未用 | 缺口 |

## 失败优先门（先红）
`tests/tui/test_scrollback.lpr:TestWriteFileResultShowsContent`：构造
`WriteFile` tool_use（input 带 5 行 Pascal `content`）+ tool_result
（`Text='written 79 bytes'`），`TScrollbackModel.Create(Snap)` 后断言：
- 工具结果块正文含 `program hello` / `WriteLn`（内容必须可见）；
- 整块（含摘要）**不含** `written 79 bytes`（去重）；
- 摘要行仍含 `hello.pas`（路径不丢）。
实现前 **47 passed / 1 failed**：`write content visible in tool result:
✎ Write hello.pas · written 79 bytes`（body 为空）。

## 落地（R-B14，最小改动、复用既有能力）
`BuildToolResultBody` 的 `WriteFile` 分支：
- `content` 非空 → `AppendParsed(content)` 作物化正文（受既有
  `kToolPreviewMaxLines=2000` 上限与 `… N more lines` 收尾保护），
  摘要改 `✎ Write <path> · <N> lines`（行数，不再重复字节摘要）；
- `content` 空（异常/旧夹具）→ 回退 `AppendParsed(ARes.Text)` + 旧摘要，
  零回归。
- 复用 `ToolInputStr` / `AppendParsed` / `kToolPreviewMaxLines` 既有能力，
  无新单元、无新依赖、无新边。

## 证据
- `make code888` RC=0；`test_scrollback` **48/0**（RB14 腿绿）；
  `test_session` **254/0**；`check-modules` PASS。
- **真 tmux 复验**：屏上直接显示
  `✎ Write hello.pas · 5 lines` + `program hello; / {$mode objfpc}{$H+} /
  begin / WriteLn('hello from round 7'); / end.`；`written` 关键字零命中。
- **负控**（全 RC=0 零回退）：R-B7 `check_failure_visibility.py`（同一
  WriteFile 失败路径）、R-B10 `check_tui_ws_note.py`、R-B8
  `check_tui_no_ssl_log.py`、R-B9 `check_bench_repeat_best_of.sh`
  （`S3 thr<=20000 unchanged`）。

## 观察项（登记不摊）
- 大文件写入：content 全量物化受 2000 行帽保护；如需按需/懒展开再开专项。
- 写入内容的 ANSI 解析与 ReadFile 同源（`ParseAnsiLines`），行为一致。

## 纪律
不改阈、不放宽断言、零公网、零真 key、`v0.1.0` tag 不动。
