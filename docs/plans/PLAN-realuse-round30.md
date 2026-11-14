# 长期机制第 30 轮（R-B38）：`permission.rules` 配置键 + 非 Exec 真机闭环

## 来源
R-B36 把「始终允许」推广到所有工具，但真机证据只能给 runtime 集成门 +
TUI 单元门：workspace/full-access 档位视为 Trusted，非 Exec 工具在默认
配置下**根本不弹确认卡**；read-only/未指定档位则直接拒绝。规则层
（`TPermRule` / `EvalPermRules`）早就存在，却只从 CLI `--allow/--deny`
与 LearnPermRule 进入，没有配置键。用户想「对某个 WriteFile 路径每次
确认」在真 TUI 里无解。

R-B37 的 `/permissions` 也因此只能管理通过 Exec 沉淀的键，非 Exec 的
驾驶舱价值无法在真机展示。

## 设计
1. **新增 `permission.rules`**（`cvStrArray`），格式复用了既有的
   `PermRuleToStr` 行协议：
   `allow|deny|confirm <tool-glob> "<match-glob>"`
   - match 省略 = `*`，可引号包裹以含空格，`""` = 空主体
   - 工具名与 match 都走既有 `PermWildcardMatch`（last-match-wins）
   - 裁决主体沿用 `PermSubjectText`：Exec=命令行，Read/Write=路径，
     Net=endpoint，其余=工具名
2. **纯解析器**：`workspace.permission.TryParsePermRuleText/
   TryParsePermRuleLines`。坏行（未知决策/缺段/未闭合引号/多余段）
   整份配置拒绝并点名行号，不静默丢弃用户写的规则。
3. **单点装配**：`runtime.env.BuildDefaultPermissionContext` 从
   `ACfg.GetStrArray('permission.rules')` 注入 `Ctx.Rules`；CLI
   `BuildAnalyzePermissionContext` / runtime cluster / server agent
   都经同一点，无需各自接线。
4. **配置纪律**：
   - schema 85 → **86** 键，`cvStrArray` 类型门守住
   - env overlay allow（精确键）
   - **项目层禁入**（第 8 个禁键）：`permission.rules` 可直接放宽
     裁决，低信任项目层不允许改写用户收窄；修正了文档里「精确六键」
     与实际七键的漂移（现为八键）。
5. `docs/config/CONTRACT.md`：8 → 9 个安全数组键同步。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：permission ruleset 是配置面的一等公民（`permission:
  { edit: ask, bash: { "git *": allow } }`），按工具 + pattern 收窄/询问。
- **codex**：`approval policy` + `sandbox` 规则集合，session grant 不改
  写用户的静态策略。
- **grok-build**：`permission_access.rs` 静态规则 + session option 分层；
  规则优先级有明确顺序。
- **deepseek-harness**：approval 策略是配置/插件上下文的一部分，
  e2e 直接对长命令的审批卡做几何断言。
结论：静态规则必须可配置、可审计；本仓此前只有代码内规则与 CLI 旗标。

## 改动文件
- `src/code888.workspace.permission.pas`：`TryParsePermRuleText/
  TryParsePermRuleLines`
- `src/code888.cli.support.pas`：schema 键 + `cvStrArray`
- `src/code888.config.pas`：env allow + 项目层禁键
- `src/code888.runtime.env.pas`：规则注入（坏行抛 `ECore`）
- `tests/config/test_config.lpr`：schema 86、项目层/env 断言
- `tests/workspace/permission/test_permission.lpr`：解析 + 装配门测
- `docs/config/CONTRACT.md`：安全键 8→9、禁键 6→8

## 门测
- `test_permission --filter "RB38 permission rules parse"` **1/0**
- `test_permission --filter "RB38 config rules assembly"` **1/0**
  （config → `BuildDefaultPermissionContext` 带出 2 条规则；坏行整份拒绝）
- `test_config --filter "T-25 key table single source"` **1/0**
  （schema 86 键）、`project layer denied` **1/0**
- `check-core` / `check-modules` / `docs-check` / GEN **3942** /
  `FULL=1 make check`：见提交前最终记录

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
config 写 `permission.rules = ["confirm WriteFile \"a.txt\""]`：

1. 首轮 WriteFile `a.txt` 弹出 docked 操作台，正文 `a.txt` +
   `hello`，三按钮 `拒绝 允许一次 始终允许`（非 Exec 确认第一次真机可达）。
2. 按 `a` → `始终允许 · 本会话`，scope 显示 `本会话 · a.txt`，
   按钮 `取消 保存`。
3. Enter 保存；次轮同路径 WriteFile **不再弹卡**，直接
   `✎ Write a.txt · 1 line` + `Done.`。
4. `/permissions` → 状态行 `[1] always:writefile:a.txt |
   /permissions clear <n|all>`。
5. `/permissions clear 1` → `permissions: removed
   always:writefile:a.txt`。
6. 再 `/permissions` → `no session always grants`。

这条链路一次性闭合 R-B36（非 Exec always 真正生效）与 R-B37
（驾驶舱可列举/撤销）此前缺少的真机证据。

## 观察项
- 规则 match 用原始字符串；相对/绝对路径仍属不同 pattern，路径归一
  需把 LogicalRoot 带入 `PermSubjectText`，另刀。
- `permission.rules` 是静态规则，last-match-wins 且高于档位底线中的
  “class override 之后、档位之前”既有顺序；read-only 档仍不可被规则放宽
  为写/执行/网络（既有 `Decide` 保证）。
- 项目层禁入是保守选择：若将来要允许项目自带规则，需先解决
  “低信任项目放宽用户收窄”的信任模型（与 `tools.exec_allowlist`
  / `tools.write_allowlist` 同类，R-B32 已登记）。

## 纪律
不放宽功能断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式
文件列表，避开并发写者的 `tests/phase1/test_phase1.lpr`；
`v0.1.0` tag 不动。
