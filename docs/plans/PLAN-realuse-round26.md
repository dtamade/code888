# 长期机制第 26 轮（R-B34）：always 不得覆盖危险命令 + 错误 stage 前缀单层

## 来源
R-B33 交付后，真 tmux 验证「始终允许」闭环：首轮 `git config user.name tester`
选 always 保存；次轮 `git config user.name other`（同前缀异参）确实免问执行。
但把次轮换成 `git config alias.zz '!rm -rf build'`（同 `git` 前缀、危险）后，
**危险卡没有出现**，命令直接进入 D35 二模复核；复核器不可用时报
`[Executing] [Executing] [Exec] denied: command reviewer unavailable`。
用户既看不到危险提示，也拿不到「拒绝/允许一次」的选择，且错误前缀重复。

## 根因
1. `runtime.turn` 的 always 前缀命中直接 `AlwaysHit := True`，只检查前缀键，
   不再看当前命令风险；R-B33 的「危险级隐藏 always、默认拒绝」只作用于
   确认卡本身，被旧前缀授权绕过。
2. `ExecApprovalPrefix` 对 `git config …` 取 `git`（arity 表只收
   push/pull/clone/checkout/reset/clean），所以一次普通 git 授权会覆盖后续
   所有非 arity git 命令——UI 的 scope 已诚实显示 `git`，但危险命令仍不该
   被它静默放行。
3. `MakeToolResultError` 无条件加 stage 前缀；`MakeErrResultCtx` 已产出的
   `[Executing] [Exec] …` 被 runtime 再包一层 → 双前缀。

## 修法
1. **高危判定单源下沉**：`IsHighRiskCommand` 实现移到
   `code888.workspace.permission`（常量同处）；`code888.tools.exec` 保留
   同名薄转发 + 常量别名（既有调用/测试零改）。
2. **always 危险否决**：新增纯函数
   `ExecAlwaysApplies(ACmd) = not IsHighRiskCommand(ACmd)`
   （`workspace.permission`）；`runtime.turn` 前缀命中改为
   `AlwaysHit := (not ApproveOk) or ExecAlwaysApplies(AlwaysCmd)`：
   已沉淀的拒绝恒优先；批准只在非危险命令上免问。危险命令重新进入确认卡，
   由 R-B33 的危险级形态（隐藏 always、默认拒绝）接管。
3. **错误前缀单层**：`MakeToolResultError` 对
   `ErrorHasStagePrefix(AMsg)` 为真的消息原样保留，不再加壳；协议门测钉住
   “已带 stage 原样 / 异 stage 保留”。
4. TUI `confirm.prompt` 的风险判定改用 `workspace.permission`（去掉对
   `tools.exec` 的依赖，风险单源）。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：`Allow once` 与 `Always allow` 是不同选项，always 绑定
  permission request 的 `save` patterns，不是任意命令前缀；once 不复用为
  always。
- **codex**：`GrantForSession` 是权限规则集合，不是“首 token 全放行”；
  危险操作仍走 approval overlay。
- **grok-build**：`ALLOW_EDITS_SESSION_OPTION_ID` 等 session option 显式
  限定动作类别；范围编辑与普通确认分离。
- **deepseek-harness**：`onAlways` 是显式持久选择，once 路径不落 always；
  审批正文/动作分离，长命令有 cap。
结论：四家都没有“session always 静默覆盖 destructive action”的形态；
本轮把本仓 always 收紧为**危险命令永不继承**，与四家一致。

## 改动文件
- `src/code888.workspace.permission.pas`：`IsHighRiskCommand` 实现 +
  风险常量 + `ExecAlwaysApplies`
- `src/code888.tools.exec.pas`：薄转发 + 常量别名；接口 uses 引入
  `workspace.permission`
- `src/code888.runtime.turn.pas`：always 命中加危险否决
- `src/code888.protocol.types.pas`：`MakeToolResultError` stage 前缀去重
- `src/code888.tui.session.confirm.prompt.pas`：风险判定改引
  `workspace.permission`
- 测试：`tests/workspace/permission/test_permission.lpr`（纯断言）、
  `tests/phase1/test_phase1.lpr`（always 后危险命令必须复问）、
  `tests/protocol/test_protocol.lpr`（stage 前缀单层）

## 门测
- `test_protocol` **81/0**（新增双前缀负控）
- `test_permission` **127/0**（`ExecAlwaysApplies` 正/负腿）
- `test_tools` **394/0**（薄转发零回归）
- `test_phase1` **237/0**（新增 `runtime always does not cover high risk`）
- `test_tui_session` **253/0**、`test_layout` **15/0**、`test_loop` **136/0**
- `check-modules` **PASS**（edges=3274 / rows=3269）
- `FULL=1 make check` **RC=0**

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
1. 首轮 `git config user.name tester` → `始终允许` → 保存。
2. 次轮 `git config user.name other`（同前缀异参）**不再弹卡**，直接执行。
3. 次轮换 `git config alias.zz '!rm -rf build'`：弹出 `确认 · Exec` +
   `危险`，按钮仅 `拒绝 允许一次`；按 `a` 不进入 always 阶段；`Esc` 拒绝，
   events 落 `user denied: Exec`。
4. 危险卡右选 `允许一次` + Enter：进入执行，D35 复核器不可用 → 错误显示
   **单层** `[Executing] [Exec] denied: command reviewer unavailable`。

## 观察项
- 精确键缓存仍把一次批准记为会话内免问（既有 S10 合同，`ApprovalStorePut`
  精确键）；危险命令是否也不缓存，需权限策略裁决（本轮只处理 always 前缀）。
- `ExecApprovalPrefix` 对 `git config` 仍只是 `git`；UI scope 已如实显示。
  是否把 git 子命令纳入 arity（`git config`）需评估对既有 F-F 语义的影响。
- D35 复核器在 mock/无 reviewer 环境下 fail-closed 是预期；真 LLM 下应配置
  reviewer，否则危险命令批准一次后仍会被拒。

## 纪律
不放宽断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式文件列表；
`v0.1.0` tag 不动。
