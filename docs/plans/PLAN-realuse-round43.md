# 长期机制第 43 轮（R-B51）：项目层规则接受的持久化与闭环

## 来源
R-B50 只做到「分级」：项目层 `allow` 规则被检出为「待接受」，但从没
问过用户，也没记住接受过什么。三个缺口当时已登记：

1. UI 接受入口未接线
2. 未接受时是静默剔除，用户看不出「项目本想放宽 X」
3. 接受状态是内存清单、未持久化

这轮把三块补齐。

## 设计

### 1. 持久化（新单元 `workspace.permission.accepts`）
`<code888 home>/project-accepts.json`：

```json
{"version":1,"accept":[
  {"project":"/abs/repo/.code888/config.toml",
   "rule":"allow Exec \"npm publish\""}
]}
```

**为什么用 JSON 而不是 TOML**：core 的 TOML 前端不支持 `[[table]]` 数组
表——实测 `JsonParse('[[accept]]...')` 直接 `HasError`。这个文件由程序
读写、不需要人工编辑，JSON 更稳。

**双键记账**（`project` + `rule` 原文）：
- 不同仓库互不串味
- 项目改了规则行就自然失配 → 重新询问，不静默继承旧授权

纯面：`ProjectAcceptsParse/Render/Has/Add/RulesFor`（可在无 IO 下门测）。
薄 IO：`ProjectAcceptsLoad/Save`（`WriteAtomic` 0600 + `TBytes`）。

容错：坏 JSON → `False` + 空表；仅注释/空文件 → `True` + 空表（core 把
「无键」判成解析错，故加 `ProjectAcceptsOnlyComments` 逐行确认才放行，
不放真正的坏语法）；条目上限 512、字节帽 1MiB。

### 2. 启动提示（`tui.port.TuiProjectRulesPendingText`）
```
project wants to widen N rule(s); run /permissions accept to review
```
`ACount <= 0` → `''`（不打扰）。这条解决「静默剔除」——用户至少知道
项目想要什么。

### 3. UI 接受入口
- `/permissions accept` → 列出待接受（带 `[n]` 序号 + 原文）
- `/permissions accept <n>` → 接受第 n 条
- `/permissions accept all` → 全接受

载荷约定（`TuiPermissionsArgsParse` 新增 `plAccept`）：
`''` = 列出、`all` = 全部、`n` = 第 n 条。effect `efPermissionsAccept`
由 loop 落地，bridge 实现写盘 → 重装权限上下文（规则**立即生效**，
不需重启）；成功后回执为规则原文。

### 4. 装配接线
`TRuntimeCluster.EnableWithProfile` 里：
1. `ProjectAcceptsLoad(Code888Home)` 读盘
2. `ProjectAcceptsRulesFor(path)` 取本项目的已接受规则
3. 传给 `BuildDefaultPermissionContext(P, ACfg, AAccepted)`
4. 同时用 `ClassifyProjectRules` 算出 `FPendingProjectRules`，经
   `PendingProjectRules` 暴露给 UI

`EnableWithProfile` 是 TUI / analyze / cli 的公共装配点，故三处同时生效。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：审批决策可持久化到用户级配置，项目不能自授权。
- **opencode**：permission 的 always 作用域按 session/project 分开存储。
- **grok-build**：`signed_policy` 项目策略需签名；本仓无密钥分发，
  用「显式接受 + 双键记账」达到同等效果（不假装有签名）。
- **deepseek-harness**：approval 决策持久化并可按请求撤销。
结论：跨会话授权必须显式落盘、按范围记账、可撤销。

**本仓的取舍**：不做签名（没有密钥基础设施，做了是自欺），改用
「收紧免问 / 放宽须显式接受 + 按项目+规则原文记账」。

## 改动文件
- 新：`src/code888.workspace.permission.accepts.pas`（编解码 + 薄 IO）
- `src/code888.tui.port.pas`：`plAccept`、`TuiProjectRulesPendingText`、
  端口 `PermissionsAccept`
- `src/code888.tui.app.pas`：`efPermissionsAccept` + 分派
- `src/code888.tui.loop.pas`：effect 落地（`''`/`all`/`n`）
- `src/code888.tui.runtimeport.pas`：bridge 实现（写盘 + 重算）
- `src/code888.runtime.cluster.pas`：`PendingProjectRules` + 装配读盘
- `src/code888.runtime.ports.pas`：透传
- 测试：`test_permission`（编解码 / IO）、`test_loop`（effect 三态）

## 门测
- `test_permission` **135/0**（+`RB51 accepts codec`、
  `RB51 accepts io`：真文件往返、缺文件/坏文件 fail-soft、空表保存
  no-op、上限截断）
- `test_loop` **139/0**（+`permissions accept effect`：`''`→0、
  `all`→-1、`n`→n、坏载荷→0）
- `test_config` 72/0、`test_protocol` 88/0、`test_agent` 151/0、
  `test_tui_session` 254/0、`test_tools` 395/0、`test_layout` 15/0、
  `test_phase1` 241/0
- `check-modules` / `check-duplication` / `docs-check` PASS、
  GEN **3958**

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
项目层 `.code888/config.toml` 写 `permission.rules = ["allow Exec
\"npm publish\""]`：

1. `/permissions accept` → 列出待接受（`allow Exec "npm publish"`）
2. `/permissions accept 1` → `permissions: accepted allow Exec "npm publish"`
3. 盘上生成 `<home>/.code888/project-accepts.json`，权限 **0600**，内容：
   `{"version":1,"accept":[{"project":".../rb51-ws/.code888/config.toml",
   "rule":"allow Exec \"npm publish\""}]}`
4. **重启 TUI** 后再 `/permissions accept` →
   `permissions: no pending project rules`（接受已持久化，不再重问）

## 观察项
- 提示文案 `TuiProjectRulesPendingText` 已实现但**尚未接到状态行**——
  需要 loop 启动后查 `PendingProjectRules` 并 `SetCopyHint`。这是
  「可见性」还差的一小步，登记下一刀（本轮先保证 `/permissions accept`
  能查出待接受项）。
- 接受记录只增不减；撤销入口（编辑 JSON 或加 `/permissions revoke`）
  未做。文件头已写「Delete an entry to be asked again」作为临时手段。
- 项目规则内容变了（改了一行）会因双键失配重新询问，这是刻意设计；
  但「项目整体换了仓库路径」也会重问，属可接受行为。
- 真机里 hint 只短暂可见（`/permissions accept` 的列出结果在下一帧
  被刷新），故抓屏要连拍——这不是缺陷，但影响人工验证体验。

## 纪律
负向验证贯穿各步；真机抓屏要连拍（单帧会错过瞬时 hint）；
不自欺：把「未接状态行」如实登记为未完成，不写成已完成；
`v0.1.0` tag 不动。
