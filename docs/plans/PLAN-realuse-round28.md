# 长期机制第 28 轮（R-B36）：通用 always 键——非 Exec 的“始终允许”真正生效

## 来源
R-B35 之后继续审查权限操作台，发现一个 UI 承诺与 runtime 不一致的缺口：

- TUI 对所有非断点、非危险工具都显示「始终允许」
  （WriteFile / ReadFile / FetchUrl / ApplyPatch / MCP / 未知工具）
- `runtime.turn` 只有在 `ACall.Name = TOOL_EXEC` 时才查/写 always 键
- R-B35 删除精确键缓存后，非 Exec 的「始终允许」变成**纯 no-op**：
  除本次调用外不产生任何会话级授权，下一次同路径/同工具仍会再问

同时，无 input 时 TUI 旧逻辑把 scope 回退成工具名；路径工具若按工具名
显示，runtime 沉淀键却是路径键，预览与实际保存范围对不上。

## 根因
1. always 检查/沉淀是 Exec 专用分支，非 Exec 没有通用键。
2. UI scope 与 runtime 键各自实现（`ScopeOf` vs `ExecAlwaysKey`），
   没有单源。
3. R-B35 移除精确键缓存后，非 Exec always 的最后一点“看起来生效”
   （其实是精确调用缓存）也消失了。

## 修法
1. **单源键/范围**：`code888.tools.base.ToolAlwaysKey/ToolAlwaysScope`
   （tools.base 已依赖 workspace.permission，runtime/TUI 都已依赖它）：
   - Exec：沿用 `exec:<prefix>`；危险命令/链式 → `''`
   - 路径工具（ReadFile/ListDir/WriteFile/Grep/Glob）：
     `always:<tool>:<path>`，path/file_path/filePath 首见；缺路径 → `''`
   - FetchUrl：`always:fetchurl:<host>`（url 解析 host）；坏 url → `''`
   - ApplyPatch / 未知 / MCP：`always:<tool>:<tool>`（工具名范围）
   - plan/plan_exit/Question/run_agent/doom-loop/cancel/断点：`''`
2. **runtime 统一**：turn 对**所有工具**查同一个 `ToolAlwaysKey`；命中
   `ApprovalPutAlways` 的批准则免问，命中拒绝则拒。危险 Exec 的 R-B34
   否决由键派生（`ExecAlwaysApplies`）自然保住，不再写 Exec 专用分支。
3. **沉淀统一**：`ApproveOk and ConfirmAlways` 时对所有工具写
   `ToolAlwaysKey`（非空才写）；plan/question 等即便客户端强行发
   ConfirmAlways 也无键可写。
4. **UI 同源**：`confirm.prompt` 的 `Scope` 改用 `ToolAlwaysScope`；
   `AllowAlways = (not 断点) and (Scope <> '')`。无 input/无稳定 scope
   不显示 always，避免“预览工具名、实际存路径”的错位。
5. `TOOL_FETCHURL` 单源收敛到 `tools.base`，`tools.fetch` 保留别名。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：Always 绑定 permission request 的 save patterns
  （路径/模式），不是单一 command 首 token；once 与 always 分开。
- **codex**：`GrantForSession` 是权限规则集合，session 级授权按规则
  范围生效，不是“所有工具一刀切”。
- **grok-build**：session option（如 `ALLOW_EDITS_SESSION_OPTION_ID`）
  按动作类别限定；范围编辑与普通确认分离。
- **deepseek-harness**：`onAlways` 是显式持久选择，动作/正文分离；
  长命令有 cap。
结论：always 必须按“工具 + 稳定 scope”限定；本仓此前只对 Exec 生效，
非 Exec 是空承诺。本轮统一为工具+scope 键。

## 改动文件
- `src/code888.tools.base.pas`：`ToolAlwaysKey/ToolAlwaysScope` +
  `TOOL_FETCHURL` 单源
- `src/code888.tools.fetch.pas`：`TOOL_FETCHURL` 别名
- `src/code888.runtime.turn.pas`：通用 always 查/写
- `src/code888.tui.session.confirm.prompt.pas`：scope 同源 + AllowAlways
- 测试：`tests/tools/test_tools.lpr`（键/范围矩阵）、
  `tests/tui/test_session.lpr`（WriteFile 显示 always/Plan/doom 隐藏）、
  `tests/phase1/test_phase1.lpr`（同路径免问、异路径复问）

## 门测
- `test_tools` **395/0**（新增 always 键/范围矩阵）
- `test_tui_session` **253/0**（WriteFile always、Plan/doom 隐藏、
  无 input 不提供）
- `test_phase1` **240/0**（新增 `runtime non-exec always settles`、
  `runtime non-exec always scoped by path`）
- `test_protocol` 81/0、`test_permission` 127/0、`test_layout` 15/0、
  `test_loop` 136/0
- `check-modules` PASS（regen edges=3276 / rows=3271）
- `FULL=1 make check` RC=0

## 真 tmux 证据与限制
- Exec 路径的真 tmux 已在 R-B33/R-B34 验证（always 保存、危险卡、
  同前缀普通命令免问）。
- 非 Exec 的确认在当前 TUI config 下**不可达**：workspace/full-access
  视为 Trusted 不弹确认；read-only/未指定档位直接拒绝；`permission.rules`
  尚未暴露配置键。因此非 Exec always 的证据是 runtime 集成门
  （ReadFile 同路径免问、异路径复问）+ TUI 单元门（WriteFile scope/Plan
  隐藏），不伪造 tmux 截图。
- 后续若要补非 Exec 真机 e2e，先做 `permission.rules` 配置键（单独一刀）。

## 观察项
- 路径 scope 用原始字符串：相对/绝对路径是不同键；要归一需把
  LogicalRoot 带入键派生，属下一刀。
- ApplyPatch/未知工具用工具名范围较宽，UI 已明确显示工具名；是否收窄到
  补丁内路径需解析 diff，暂不做。
- always 仍是会话级内存表，不落盘；`/permissions` 撤销驾驶舱未做。
- 同批重复相同调用现在逐次确认（R-B35 语义），与 always 键不冲突。

## 纪律
不放宽功能断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式文件列表；
`v0.1.0` tag 不动。
