# 长期机制第 21 轮（thinking 首行前缀换行丢字）

## 来源（第一次由真 LLM 会话驱动）
真 provider（`hy4free`）+ 真 tmux 120×40 + 隔离 HOME/workspace 跑了一轮
完整工具调用：

- prompt：`Use the Exec tool to run \`ls -1\` in the workspace, then tell me
  exactly how many files there are. Do only that.`
- 结果：模型调用 `Exec`，输出 3 个文件，最终回答 `3 files.`；工具块
  `▶ Exec` / `$ ls -1 · 3 lines` 正常，工作台回 Idle、5 行 compact 盒正常。

抓屏里发现一个真 bug：thinking 预览首行被 `··· ` 前缀挤掉 4 个字符：

```
··· The user wants me to run ... there are. D
ly that.
… Thought for 0.5s（Enter 展开）
```

模型原始 thinking 首行 128 字符；第 117–120 字符是 `o on`，渲染后从
第 121 字符 `ly` 开始 —— 中间 4 个字符永久不可见。

## 根因
- `DecorateFirstSegment` 在 **切片之后** 给 thinking 首段加 `··· `（4 显示列）；
- 布局 `WrappedRowCount` 与 viewport `SliceByWidth` 都按整宽 `LWrapWidth`
  （120）切第一段：首段文本 120 列 + 前缀 4 列 = 124 列，buffer 只显示
  前 120 列（前缀 + 文本前 116 列，后 4 列被裁）；
- 下一段 `LPos += LSeg` 从 120 继续，于是文本 117–120 被跳过。

## 修法
- `scrollback.layout`：
  - 新增 `ScrollbackFirstPrefixW(ABlock)` 单源（thinking 首行 = 4，其余 0）；
  - `WrappedRowCount(..., AFirstPrefixW)`：首段可用宽 = `AWidth - 前缀宽`；
  - `RecomputeBlockRow` 对每块第 0 行扣前缀 → **布局行数与 viewport 切片
    同源**，不会出现“修了丢字但总行数不匹配”。
- `scrollback.viewport`：
  - 首行首段按 `LWrapWidth - 4` 切片；第 1 段 = 前缀 4 + 文本 116（正好
    120 列），第 2 段从第 117 字符开始；
  - 选区列基本改为**段内行首列**（首段 +4、续段 0）。旧实现传
    `LSegIdx * LWrapWidth`（逻辑全局列），而渲染按行内列消费，换行段的
    高亮会被推到屏外；顺带修正。
- 无前缀的行（普通文本/工具结果）行为不变（前缀宽 0）。

## 门测
- `test_scrollback:TestThinkFirstLineWrapKeepsText`（行 200×`a` + `END-MARKER`，
  宽 120）：首段恰好 116 文本列；续段首字符 = 原行第 117 字符；拼接全部
  段 = 原行。→ `test_scrollback` **50/0**。
- `test_session:TestThinkWrapKeepsChars`（100×30，96×`a` + `XYZ`）：首段
  只能放 96 字符，`XYZ` 必须出现在续行 → `test_tui_session` **251/0**。
- `make test-tui` **RC=0**（全部 TUI 套件，含选区/折叠/滚动腿）。

## 证据（真实会话 replay，不重新调模型）
用上轮真 LLM 会话 `-r s-20261112T213923-349193` 重放同一 transcript：
- 修前：`... there are. D` / `ly that.`；第二段 `... ther` / `e" — ls...`
- 修后：`... there are. D` / `o only that.`；第二段 `... ther` /
  `ys "Do only...` —— 4 个被跳过的字符回到屏幕。

## 观察项（登记不摊）
- 真 LLM 的 thinking 预览仍只显示首段（折叠语义，`… Thought for Xs` 摘要），
  这是设计；本轮只修“显示出来的字符不丢”。
- 下一刀候选：写工具/确认盒真实路径（`WriteFile` + capability confirm），
  或长工具输出在 compact 工作台下的折叠。

## 纪律
不改裁决、不放宽断言、零公网写操作（真 LLM 只读 `ls`）、`v0.1.0` tag 不动。
