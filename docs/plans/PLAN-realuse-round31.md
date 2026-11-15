# 长期机制第 31 轮（R-B39）：路径 scope 归一——相对/绝对同键

## 来源
R-B38 让 `permission.rules` 可用后，真 tmux 立刻暴露一个失配：

- 规则写绝对路径 `confirm WriteFile "/ws/out.txt"`
- 模型调用写相对路径 `{"path":"./out.txt"}`
- 结果**不弹卡**，规则形同不存在

同一问题也影响 always：`a.txt` 与 `./a.txt` 与 `<root>/a.txt` 会沉淀成
三个不同的 `always:writefile:*` 键，同一文件在不同写法下仍重复询问，
`/permissions` 也会列出多条本质相同的授权。

## 根因
1. `PathCandidate` 只取 JSON 的 `path` 原文，不做任何归一。
2. `RuleMatches` 直接拿规则 `Match` 与主体原文做 `PermWildcardMatch`。
3. `ToolAlwaysScope` 直接把 `path` 字段当 scope。

三处都拿“字面写法”当身份，所以 `./a.txt ≠ a.txt`、`/ws/a.txt ≠ a.txt`。

## 设计
**一个归一函数**：`workspace.permission.CanonicalPermPath(APath, ALogicalRoot)`

- 统一 `/` 分隔、解析 `.`/`..`（`PathNormalize`，纯词法，不解析符号链接
  ——裁决与执行同用词法根）
- 落在逻辑根内（含根本身）→ 相对根的路径；根本不身 → `.`
- 根外或根未知 → 归一后原样（绝对保持绝对，相对保持相对）
- 空路径 → `''`

四处消费同一函数：

1. **规则主体**：`PermSubjectTextRoot(Spec, Input, LogicalRoot)`；
   `EvalPermRules` 传 `Ctx.LogicalRoot`。
2. **规则字面量**：`CanonicalRuleMatch` 裁掉规则里命中的“根+`/`”前缀，
   于是 `"/ws/*.txt"` → `"*.txt"` 也能与归一后的主体对齐（通配前缀随
   之缩短，不破坏区分度）。
3. **always 键**：`ToolAlwaysKeyRoot` / `ToolAlwaysScopeRoot`；runtime
   turn 用 `PermCtx.LogicalRoot`，TUI 用会话 `FWorkRoot`。
4. **UI scope**：`BuildConfirmPromptRoot` → `ToolAlwaysScopeRoot`，
   所以卡片显示与最终沉淀键逐字一致（真机显示 `本会话 · out.txt`）。

保留无根版本 `ToolAlwaysKey`/`ToolAlwaysScope`/`PermSubjectText`/
`BuildConfirmPrompt` 作为薄包装（根 = `''`），旧调用点零改。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：permission match 用相对 workspace 的 pattern，路径先归一。
- **codex**：sandbox/approval 判据基于规范化的 `PathBuf`，不是调用原文。
- **grok-build**：`permission_access` 对路径做 `canonicalize`/词法归一后
  再与规则比对。
- **deepseek-harness**：approval 主体用结构化路径而非原始字符串。
结论：路径身份必须是归一后的路径；本仓此前直接比字面量。

## 顺带修复：core 漂移导致 HEAD 编译不过
开工时 `make` 直接红：`code888.tui.loop.services.pas` 用了裸
`tsFailed`/`tsCompleted`，而 core `fa50384626` 把 `TTaskStatus` 移到
`nextpas.core.tui.app.base`（`nextpas.core.tui.task` 只 re-export 类型，
FPC 不透传枚举成员名）。HEAD `2de943f2` 因此**无法编译**。
已单独提交 `7f06cffd`：8 处改成限定写法 + 补 implementation uses，
零行为变化。

## 改动文件
- `src/code888.workspace.permission.pas`：`CanonicalPermPath`、
  `PermSubjectTextRoot`、`CanonicalRuleMatch`、`RuleMatchesRoot`
- `src/code888.tools.base.pas`：`ToolAlwaysKeyRoot`/`ToolAlwaysScopeRoot`
- `src/code888.runtime.turn.pas`：always 键用 `PermCtx.LogicalRoot`
- `src/code888.tui.session.confirm.prompt.pas`：`BuildConfirmPromptRoot`
- `src/code888.tui.session.pas`：`SetConfirmPending` 传 `FWorkRoot`
- `src/code888.tui.loop.services.pas`：core 枚举限定（`7f06cffd` 已提交）
- 测试：`test_permission`（归一矩阵 + 双向规则命中）、`test_tools`
  （always 键归一）

## 门测
- `test_permission` **130/0**（+1 `RB39 canonical perm path`，含
  相对规则命中绝对调用与反向：绝对规则/通配规则命中相对调用）
- `test_tools` **395/0**（always 键/scope 归一矩阵）
- `test_tui_session` **254/0**、`test_layout` **15/0**
- `test_loop` **137/0**（修 core T26 默认 idle tick=0 引发的两条过时断言：改直驱
  `FireTickForTest` 后断言 ≥200ms，并做负向验证——去掉 OnTick 赋值即
  两条都红 `got=0`）、`test_phase1` **240/0**（schema 86、closed 8）
- `check-modules` PASS（regen edges=3279 / rows=3274）、GEN **3943**、
  `docs-check` PASS、`FULL=1 make check` **RC=0**

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
config：`permission.rules = ["confirm WriteFile \"<WS>/out.txt\""]`，
模型调用 `{"path":"./out.txt"}`：

1. 首轮弹出 `确认 · WriteFile` 三按钮（修前**不弹卡**，规则失效）。
2. `a` → `始终允许 · 本会话`，scope 显示 `本会话 · out.txt`
   （归一后路径，与键一致）。
3. Enter 保存；次轮同调用免问，直接 `Done.`。
4. `/permissions` → `[1] always:writefile:out.txt`（单条，写法归一）。

## 观察项
- `permission.rules` 在 env overlay **关闭**（与 `permission.profile` 同族：
  它能放宽裁决，env 注入等同绕过项目层禁入）；真机通过 config.toml 配置。
- 归一用 `PathNormalize`（纯词法）：符号链接、大小写不敏感文件系统上
  不同拼写仍可能指向同一文件；要覆盖需 IO 级 realpath，会把裁决变成
  有 IO 路径，另刀评估。
- 规则 match 的根前缀裁剪只处理“根 + `/`”精确前缀；写在根外的绝对
  规则不受影响（本就该与根外绝对主体比对）。
- `CanonicalRuleMatch` 不改变原始规则表内容（`/permissions` 与
  `ExportPermRules` 仍显示用户原文），只在匹配时派生归一形态。

## 纪律
不放宽功能断言/阈值；真 tmux 只写隔离 HOME/workspace；core 漂移适配
单独提交；提交用显式文件列表；`v0.1.0` tag 不动。
