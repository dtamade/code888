# 键盘流录制测试 + ESC 解析实证（S32+ 收尾）— 计划

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 状态：**DONE（2026-08-11）**。登记：ROADMAP M13 S32+。
> 背景：输入链路（字节 → core 词法 → TuiMapKey → 会话状态机）此前只被 smoke_tui 隐式覆盖，
> 无确定性矩阵；且 S30 曾记录「core ESC 单段写入解析缺陷（[B 需拆段注入）」待反哺。
> 收尾追加（2026-08-11）：SS3 反向缺陷**已反哺修复**（core `0b56c523c` ParseSS3 补 A/B/C/D，
> 应用模式方向键不再 prInvalid）；SS3 箭头测试在反哺分支 `feat/tui-ss3-arrows`，
> 待 core main 他人 paste 提交后并入（test_tui_terminal.lpr 文件重叠）。
> 再追加（2026-08-11）：**ESC 半序列等待窗口缺陷**（分块到达实证）——core `PollEvent`
> 对 ESC 前缀的补全等待仅 50ms，真实 PTY 分块交付（ESC 先到）时余段未达 → ESC 被
> flush 成裸 Esc（取消键）+ 余段变打字（方向键全盘失效）。**已反哺修复并合入 main**
> （`b07452ecc`/cherry-pick `54c565691`，2026-08-12 worktree 反哺：`kEscSequenceWaitMs`
> 250ms，xterm escape delay 同量级；core test_tui_terminal 125 断言绿，main 已 push）。
> 回归：smoke 轮 5 分块注入 ESC→80ms→OB 与 SS3 单段均在默认 core 主干绿。

## 1. 三家对照（关键设计 · 强制）

| 仓 | 输入链路 | 借鉴 / 拒绝 |
|----|----------|-------------|
| `~/projects/opencode` | 底层 ink 字节流 → 键事件；绑定匹配交给 `@opentui/keymap`（`parseKeySequence` trie） | 借鉴：绑定集中化（已等价于 TuiMapKey）；库层词法不复制 |
| `~/projects/codex` | 编辑器（quill）全权接管导航/打字，命令层只在顶层 | 拒绝：TUI 需状态机级集中映射（S8 已定） |
| `~/projects/grok-build` | C++ 词法层解析原始字节（同 core 架构） | 认可：core `ParseOne` 字节词法即此形态，不重造 |

**决策**：
- **D1 测试层**：core 公开 test seam（`TTerminal.InjectInputBytesForTest` / `PollQueuedEventForTest`，
  无需 PTY）→ 字节级矩阵直接驱动完整链路：字节 → TKeyEvent → TuiMapKey → TuiSession 状态机。
- **D2 矩阵覆盖**：单段 CSI 完整序列（真实 xterm 一次写出）、SS3、修饰词条（`1;5`）、
  UTF-8 多字节、Ctrl 字节（0x00-0x1F 经 ParseSingleByte 映射）、分块写入（ESC 先到 → 需等余段）。
- **D3 ESC 单据实证**：`ESC[B` 单段注入若正确得 kcDown → S30 记录的「拆段注入」缺陷
  **证伪/已修**，core 反哺待办清理（不开 worktree）；反之才开 worktree 修复。
- **D4 不依赖他人未提交改动**：core main 有他人 paste 聚合/词操作未提交改动（terminal.pas /
  widget.input.pas），本测试只测**已合并语义**（箭头/删除/Ctrl 映射等），不触碰他人改动面。

## 2. 测试设计（test_session.lpr 新增两模块）

- `TestKeyStreamMatrix`（字节 → 键精确断言）：
  - `ESC[A/B/C/D` → kcUp/Down/Right/Left；`ESC[H/F` → Home/End；`ESC[3~/5~/6~` → Delete/PageUp/PageDown；
    `ESC[Z` → BackTab；`ESC[1;5B` → Down+kmCtrl；`ESC O A-D`（SS3）→ 方向；`ESC ESC` → 裸 Esc
  - 分块：`ESC` 单独先写 → 不产出（NeedMore）→ 补 `[B` → kcDown
  - `0x1A` → 'z'+kmCtrl；`0x03` → Ctrl+C；UTF-8 中文 → 码点
- `TestKeyStreamSession`（端到端状态机断言）：
  - 打字 "hi" → 两击 `ESC[D`（←←）→ `ESC[3~` 删除文首字符 → 内容断言（删除定位法证明光标在 0）
  - `0x1A`（Ctrl+Z）经让位 core HandleKey → undo 生效（非字符插入）

## 3. 验收
- test-tui 全绿（新增 2 模块）；全量 31+ 套件绿；smoke 5 轮回归
- ROADMAP：S32+ QUEUED → 键盘流 DONE + ESC 反哺项结论（证伪或 worktree）
