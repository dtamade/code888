# 真实使用驱动（L3）长期机制 + 超越四家的第一轮

> 用户裁决（2026-11-11）：「对比多仓，从真人角度(tmux) 找出问题 修复 优化
> 打磨，这是你的长期任务」「如果不能超越他们，项目毫无意义，必须做到超越」。
> 本文件是**长期循环单源**；ROADMAP §0 是活表，ARCHITECTURE-BENCHMARK §7
> 是四家分层盘点，progress.md 是逐轮日志。三者不在本文件复写。

## 1. 长期循环（每轮固定，不靠灵感）

```
① 真 tmux 起 TUI（隔离 HOME + 隔离 git 工作目录，配置一次写好）
      ↓ 真人式操作：输入真任务 / 盯屏 / 尝试继续
② 记「真人会不爽」的具体瞬间（卡住看不懂 / 不知道下一步 / 刷屏 / 要重来）
      ↓ 拿同一场景问四家：codex / opencode / grok-build / deepseek-harness
      打开对应子系统，写「他们怎么做 / 我们怎么做 / 谁更爽 / 依据」
③ 把「更爽」定义成可证伪判据（屏上必须出现 X，或必须不出现 Y）
      ↓ 失败优先：先写门（现在应红 → 证明问题真实）
④ 最小产品改动（一次主攻一个模块，CONTRACT 先行，四家对照入档）
      ↓ 真 tmux 复验同一场景转绿 + focused 门 + 负控
⑤ 文档同步 + 重门（对应最终 HEAD）+ 显式提交 → 回 ①
```

**超越的定义（防口号化）**：不是「功能比四家多」，而是选一个真人真会不爽、
四家确实薄、本仓有独门牌（可执行门 + 五面 verify + 单源纪律）能打的点，
用**真 tmux 屏 + 门**证明「同一场景下我们比四家更可操作/更不迷惑」。
每轮必须留下 ① 的屏证据 + ③ 的红门证据，否则不算一轮。

## 2. 第 1 轮靶子：工具失败/权限拒的「可见且可操作」

### 2.1 真机复现（R-B5，已有证据）
真 tmux + 真端点活流 + 真编码任务 → 真 LLM 调 `WriteFile`，但 TUI 默认
`read-only` 拒执行 → 模型不肯谎报成功、刷 150s reasoning 独白。
**真人盯屏感受**：像卡死/模型傻，完全看不出「其实被权限拒了、要授权」。
证据 `~/.cache/gotmp/opencode/rb5-captures.txt`（FINAL 段 reasoning 铺屏、
model 自述 "The tool call was denied due to read-only profile"）。

### 2.2 四家对照（2026-11-11 只读勘探）
| 仓 | 失败/授权可见性 | 薄处 |
|---|---|---|
| opencode | `permission.asked` → 通知「Permission needs input」；会话 tab 明写 `! Waiting for permission to run the command`（storybook/session-tabs.tsx:289） | toast/事件订阅，会消失；无「未解决失败常驻」的机器可证判据 |
| codex | reasoning 有折叠快捷键 + 状态栏 `Reasoning` 项（status_surfaces.rs:715）；工具失败走独立事件 | 失败信号与长 reasoning 并列，仍可能滚走 |
| grok-build | sans-IO dispatch 的 Action/Effect 边界，失败是显式 TaskResult | TUI 层无「常驻可操作」先例 |
| deepseek-harness | `Phase` union + 事件溯源，失败是机器可路由 code | developer preview，无「盯屏不迷惑」的可验证门 |
| **code888 现状** | `sbError` 块（`✖ 摘要 + 错误原文`，test_scrollback:231）+ `SetCopyHint` 2s TTL | **失败块混在流式 thinking 里被冲出视口；状态栏只 `[Thinking]`；无持续、可操作提示** |

### 2.3 超越判据（可证伪）
> **已完成（R-B6 第 1 轮）**：工具失败/权限拒的**当轮**，真 tmux 屏必须有
> ① 具名原因 ② 下一步可执行动作（具体授权/改路径）。用
> `scripts/realuse/check_failure_visibility.py`（真 tmux capture-pane）+
> `test_scrollback` / `test_tree` 纯门双证。四家里 opencode 的 toast 连具体
> 动作都不给，本仓给到「可照做」且门证。
> **第 2 轮已解决（R-B7）**：状态栏常驻 banner（无 TTL、不随视口滚），
> 真 tmux 后续 turn 长文本冲屏后仍显示
> `✖ 1 工具失败 · action: /profile 授权或改路径后重试`。四家里 opencode 的
> toast 会消失，本仓用门证明「常驻 + 可操作」。

### 2.4 落地切分（最小闭环，一次一模块）
- 刀 A **DONE（R-B6，经一次真回归修正）**：`scrollback.projection.ToolFailureActionText`
  纯函数按错误阶段分类（授权/越根/未知工具/通用），动作**并入失败摘要行**
  （`✖ name · 原因首行 · action: ...`），**不新增 body 行**；`test_scrollback`
  47/0（RB6 新腿 + D5 既有腿）、`test_tui_session` 243/0（`follow two roots`）。
- 刀 A' **DONE（R-B6）**：`tui.tree.Summary` 失败组头（`F✗`）追加概览动作
  `action: 展开(Enter)看原因 · 授权 /profile 或改路径后重试`；`test_tree`
  29/0（`summary enriched` 断言同步 + 无失败不含 action 负控）。
- 刀 C **DONE（R-B6 + R-B7）**：`scripts/realuse/check_failure_visibility.py`
  真 tmux 门——第 1 轮失败当轮 `AFTER_FAIL_*` 双 True；第 2 轮（R-B7）把
  跨 turn `AFTER_FLOOD_REASON/ACTION_VISIBLE` 从观察项**升级为硬断言**，双 True 转绿。
- **刀 B DONE（R-B7 第 2 轮）**：`session.state.TSessionStatusPreview` 加无 TTL
  `FailureNote` + 纯函数 `TuiFailureBannerText(ASnap)`（扫 `pkToolResult !Ok` 计数）；
  `TuiSession.SetSnapshot` 每次快照重算写入 `TTuiState.FailureNote`（早于快跳早退、
  不滞后）；`statusbar.BuildPreviewInto` 直读；`SessionStatusPreviewTextInto`
  **最显著位前插、不受 NowSec 清除**。零扩构造签名、零新增依赖边外只加
  `code888.protocol`（已登记 allowlist）。真 tmux 硬判据
  `AFTER_FLOOD_REASON/ACTION_VISIBLE` 双 True。
- 刀 D **DONE**：四家对照入本文件 §2.2 + `docs/reference-codebases.md`、
  ROADMAP §0、progress R-B6 轮次、重门对应最终 HEAD。

**重门暴露的第 2 个真问题（测试宿主 env 依赖，R-B6 修正轮）**：
完整发布门连红 `doctor effects via loop (P2-163) / rows cover issue/command/target`。
两次按「高负载 flaky」归类均错：隔离独占复跑 3× **稳定红**；env 差分
（`env -u TERM_PROGRAM -u TERM_FEATURES -u KITTY_WINDOW_ID COLORTERM=`）→ 133/0 绿，
坐实 = 该腿经 `core DetectCapabilityProfileFromEnv` 隐式依赖宿主终端 hint
（ghostty 让 doctor 扫出 0 issue → 不开面板）。修法 = 测试保存/清/恢复这 3 个 env
自给自足，**不改产品、不改断言、不放宽**；宿主 env 不变下 3× 133/0。
教训：连续两次门红必须先「隔离复跑 + env 差分」再下结论，禁用「负载高」兜底。

**第 3 次门红（这次才是真·共享机性能抖动）**：最终发布门另红
`check-editor-1m / FAIL type: p50 586>500`（1MiB 逐键输入，14 个模式其余全绿）。
按同一纪律先隔离独占复跑 **3× 全绿**（type p50 391/406/420，阈值 500 零放宽），
且负载 11→20、并发编译进程在场 → 坐实为共享机负载抖动，与前两次「真回归 /
宿主 env 依赖」不同类。不改阈、不重开；低负载窗口重跑完整发布门。
**三次门红三种性质**：布局真回归 / 测试宿主 env 依赖 / 性能负载抖动——
正是「隔离复跑 + 差分」把它们分开，笼统归 flaky 会漏掉前两个。

**三次证伪（真人角度 + 重门的价值）**：① 先只改 projection 块内 → 真屏动作在
**折叠组内**看不见；② 再改 tree 组头 → 当轮可见、但后续 turn 长文本把视口
占满后仍滚走；③ 动作作为**新增 body 行** → 改变窗口布局，`test_tui_session`
`follow two roots (S46 P0-1)` 在完整发布门里**真回归红**（非 flaky，隔离独占
复跑仍红；临时回退该行转绿坐实）。改为动作并入摘要、零新增行后 243/0 绿。
**纯门绿 ≠ 真人看得到 ≠ 布局零回归**，判据必须真 tmux + 全量重门双证。

**明确不做**：不改 `read-only` 安全语义（它是正确设计，R-B5 已证）；不抄
opencode 的 Effect/事件栈；不因为「四家都有」就加 toast 了事（要做就做可证的常驻）。

## 3. 纪律
- 每轮①的 tmux 屏存 `~/.cache/gotmp/opencode/realuse-rN-screen.txt`（不进仓库）。
- 公网 LLM 不进 CI（AGENTS.md）：门默认本地 mock；`--real` 仅一次性手工。
- 隔离 HOME/工作目录即时清理，仓库 `dirty=0`；key 不落仓库。
- 不改阈、不拿旧基线冒充；重门结果对应最终 HEAD。
- `v0.1.0` tag 不动。

## 4. 终止条件
无终止——这是长期循环。每轮收口后回 ①，由真 tmux 的下一处「不爽」驱动，
不预先摊半成品、不回到「修门→台账」空转。
