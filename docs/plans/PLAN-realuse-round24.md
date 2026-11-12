# 长期机制第 24 轮（workspace 写白名单：接线 + 相对路径绕过）

## 来源
真 provider + 真 tmux 120×40，隔离 HOME 配：

```toml
permission.profile = "workspace"
tools.write_allowlist = ["allowed"]
```

prompt 让模型写 `allowed/ok.txt`（应允许）和 `blocked/bad.txt`（应拒绝）。
结果两个文件**都落盘了**：`blocked/bad.txt` = `OUTSIDE`（7 bytes）。
契约 §4.7 明确 workspace 档可用 `write_allowlist` 收窄写路径，这里完全失效。

## 根因（两层）
1. **配置键从未接线**：`tools.write_allowlist` 不在 CLI schema 键表、
   不在 `BuildDefaultPermissionContext`；`TPermissionContext.WriteAllowlist`
   与 `StrategyWrite` 的白名单分支只有测试直填时才会生效。用户配了被
   静默忽略。
2. **相对目标路径绕过**：即使字段注入，`StrategyWrite` 把原始相对 P
   直接传给 `CheckPath(WriteAllowRoot(entry, LogicalRoot), P)`。
   `CheckPath` 对相对 P 会再拼到白名单根后：
   `/ws/allowed` + `blocked/bad.txt` → `/ws/allowed/blocked/bad.txt`，
   恒命中第一条白名单。因此 `blocked/bad.txt` 被放行。

## 修法
1. `cli.support`：键表加 `tools.write_allowlist`，schema 归 `cvStrArray`
   （与 exec_allowlist 同门）；schema 84 → 85 键。
2. `runtime.env.BuildDefaultPermissionContext`：
   `Result.WriteAllowlist := ACfg.GetStrArray('tools.write_allowlist')`。
   full-access 在 `Decide` 派生时清空、read-only 整类拒写，语义不变。
3. `workspace.permission.StrategyWrite`：先把相对目标解析到逻辑根
   （`PAbs := PathJoin(LogicalRoot, P)`），根检查/受保护元数据/白名单
   全部用绝对 PAbs；错误文案仍显示原始 P。空根/绝对路径保持原语义。
4. `TuiToolFailureActionOf`：新增 `path outside write_allowlist` 分支 →
   `action: write inside tools.write_allowlist or add the path to it in
   config`；不再落到“设 full-access”（会绕过用户自己的收窄）。
5. 文档：7 个安全数组键 → 8 个（加 `tools.write_allowlist`）；
   tools/workspace permission CONTRACT 标注 config 键名。

## 门测
- `test_config` **72/0**（schema 85 键、键存在且为 cvStrArray）。
- `test_phase1` **236/0**（`BuildDefaultPermissionContext` 带出
  `WriteAllowlist`；schema 计数/键表同步）。
- `test_permission` **127/0**：新增负控
  `relative call outside allowlist denied`（`other/b.pas` 必须拒；
  旧实现恒放行）。
- `test_tools` **394/0**；`test_scrollback` **50/0**（白名单动作文案）；
  `make test-tui` **RC=0**。
- 静态/性能：`FULL=1 make check` **RC=0**；`tui-load-gate` **PASS**
  （63k 首帧 9.9ms / load 30.0ms）。
- 注：`test_phase1` 一次 900s 超时（某条慢测试打印真实模型式回答），
  1800s 重跑 **236/0**；非本轮功能回归。

## 证据
- 权限层探针（直接 `BuildDefaultPermissionContext` + `Decide`）：
  修前 `bad allowed=TRUE`；修后
  `bad allowed=FALSE reason=… path outside write_allowlist`，
  `ok allowed=TRUE`。
- 真 TUI（同一 config）：
  - `allowed/ok.txt` 落盘 = `INSIDE`；
  - `blocked/bad.txt` 不存在；
  - 屏上 `✖ WriteFile · [Authorizing] PermissionDenied … path outside
    write_allowlist: blocked/bad.txt · action: write inside
    tools.write_allowlist or add the path to it in config`；
  - 状态行同动作。
- 修前真 TUI 两个文件都落盘（`blocked/bad.txt` 7 bytes），是本轮红态。

## 观察项（登记不摊）
- 项目层 denylist 目前不含 `tools.write_allowlist`（也不含
  `tools.exec_allowlist`）；低信任项目层能否改写用户的写/执行收窄属权限
  策略问题，需单独裁决（可导致项目把用户收窄放宽）。
- `write_allowlist` 只对 workspace 档生效；full-access 仍根内全量、
  read-only 整类拒写，符合 §4.7。

## 纪律
不改裁决、不放宽断言、真 LLM 只写临时 workspace、`v0.1.0` tag 不动。
