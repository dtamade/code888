# 长期机制第 5 轮（状态栏失败动作按原因分类）

## ① 真 tmux 观察（本地 mock、零真端点、零仓库写入）
`~/.cache/gotmp/opencode/ru5-observe.py` + `realuse-r5-screen.txt`：
本地 mock 发 `WriteFile` tool_call → TUI 工具真写 `NOTE.txt=hello-from-agent`，
恒定 mock 连发 12 次直到 `step limit reached: 10 rounds`。

屏上抓到三处真人会不爽：
1. 恒定 mock 重复同一工具刷屏（**夹具问题**，登记，本轮不修产品）；
2. 工具写盘成功但屏上只有 `written 16 bytes`、无内容（登记观察，本轮不动）；
3. **失败原因是 step limit，状态栏 banner 却写 `action: /profile 授权或改路径后重试`
   —— 给错下一步动作**（真产品缺陷，本轮靶子）。

## 四家对照（2026-11-11 只读）
| 仓 | 失败/下一步动作 | 借鉴/拒绝 |
|---|---|---|
| dsh `session/repair.ts` | `TOOL_NOT_STARTED` / `TOOL_OUTCOME_UNKNOWN` 具名码 + **cause-specific retry guidance**（只读/幂等才重试、有副作用先验证、绝不盲目重试） | **借**：动作必须按原因分类、不能一张嘴通用文案 |
| opencode | `permission.asked→replied` 事件对，批准驱动继续 | 借「动作与事件类型绑定」；拒 toast 会消失 |
| codex / grok-build | 错误分类单表 / 显式 TaskResult 失败 | 借「分类单源」 |
| **本仓 R-B7 现状** | `TuiFailureBannerText` 硬编码单一 `/profile 授权或改路径后重试`，与 R-B6 的 `ToolFailureActionText`（按错误分类）**没复用** | 缺口 |

## 失败优先门（先红）
`tests/tui/test_session.lpr:TestFailureBannerActionClassified` 直驱
`TuiFailureBannerText(ASnap)`：权限拒→`permission.profile`、step limit→
`inspect error` 且**不得**含 `permission.profile`、越根→`inside the workspace root`、
无失败→空。实现前 **244/1 红**（`authorizing -> profile` 断，点名硬编码文案）。

## 落地（R-B12，一次一模块、复用优先、零越层）
- **架构裁决**：分类函数不能放 `session.state`（会让 `projection(view) →
  session.state(session)` 越 TUI 子域，`check-modules` 硬门 `TUI-SUB-DEP` 拒绝——
  实测撞到并撤销）。改放 **`code888.tui.scrollback.types` 纯叶**导出
  `TuiToolFailureActionOf(AError)`；`session.state` 与 `scrollback.projection`
  本就都 uses 该叶 → **零新边、零环、零 allowlist 改动**。
- `TuiFailureBannerText` 遍历失败时收集**最后一条** `ToolResult.Error`（最新失败
  才是真人要处理的）→ 调分类函数生成动作。
- `scrollback.projection.ToolFailureActionText` 改为薄转发到同一函数，
  **删本地分类表**（消除双份实现，兑现「优先复用、统一」）。
- 修分类优先级：`outside logical_root` / `unknown tool` / `step limit reached`
  **先于**通用 `PermissionDenied`（首版越根腿被授权分支抢先命中而红，自查修正）。

## 证据
- `make code888` RC=0；`test_tui_session` **245/0**（RB12 腿绿）；
  `check-modules` PASS（零新边）；`docs-check` / `diff --check` 全绿。
- **真 tmux 复验**：step limit 场景 banner →
  `✖ 1 工具失败 · action: inspect error above, then retry or /help`（不再指错授权）；
  sbError 摘要同步（同一分类表）。
- **负控**：权限拒场景 `check_failure_visibility.py` RC=0，banner 仍
  `set permission.profile=full-access (or /profile) and confirm`（R-B7 语义不回退）、
  跨 turn 常驻双 True。
- 观察项登记（不摊半成品）：恒定 mock 重复工具、工具结果不显示内容。

## 纪律
不改阈、不放宽断言、零公网、零真 key、`v0.1.0` tag 不动。
