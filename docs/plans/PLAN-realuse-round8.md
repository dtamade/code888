# 长期机制第 8 轮（Exec 失败动作按原因分类；折叠组头不再猜测原因）

## ① 真 tmux 观察（本地 mock、零真端点、零仓库写入）
`~/.cache/gotmp/opencode/ru8-observe.py` + `realuse-r8-screen.txt`：
`permission.profile="full-access"` 已确认，让 agent 跑
`echo hello-from-exec && pwd`。屏上：

```
✖ Exec · [Authorizing] PermissionDenied tool=Exec class=Exec:
  command chain not allowed: echo hello-from-exec && pwd
  · action: set permission.profile=full-access (or /profile) and confirm
│ ✖ 1 工具失败 · action: set permission.profile=full-access ...
╭─ ✗ ... · 1✗ · action: 展开(Enter)看原因 · 授权 /profile 或改路径后重试
```

抓到三处**给错动作**（同一根因、三个文案源）：
1. 工具结果行：让设**已经设了**的 `full-access` → 死循环；
2. 状态栏 banner：同上（R-B12 单源 `TuiToolFailureActionOf` 漏了 chain/
   allowlist/denylist 分支，落到通用 PermissionDenied）；
3. 折叠组头：写死「授权 /profile 或改路径后重试」，对 chain 原因全错。

事实核对：契约 `docs/workspace/permission/tests/focused-gate.md` 明确
**`full-access` 下 Exec 仍守白名单**（安全设计：链 `&&/;/|/$()/`` 会绕过
allowlist 主名检查，`echo x && rm -rf /` 主名是 echo），且
`tools.exec_allowlist` 默认空 = Exec 全 deny。故「再设 full-access」永远
无效。**本轮修动作文案，不擅自改安全策略。**

## 四家对照（只读）
| 仓 | 权限/命令失败指引 | 借鉴/拒绝 |
|---|---|---|
| codex | 拒绝原因 + 具体配置/参数路径 | **借**：动作必须能照做，不能指已设项 |
| opencode | 权限询问给出可选项 | 借「原因绑定动作」 |
| grok-build / dsh | 错误分类树 + 下一步 | 借「按原因分类」 |
| **本仓现状** | R-B12 只有越根/未知工具/step limit 分支，Exec 细因全落 profile | 缺口 |

## 失败优先门（先红）
`tests/tui/test_scrollback.lpr:TestExecFailureActionByReason` 直驱
`TuiToolFailureActionOf`（R-B12 纯叶单源）：
- `command chain not allowed` → 含 `one command`、**不含** `permission.profile`；
- `command not in allowlist` → 含 `exec_allowlist`、不含 profile；
- `command in denylist` → 含 `denied`、**不含** `exec_allowlist`（加白名单无用）；
- 负控：普通 `Write not trusted` → 仍 `permission.profile`。
实现前 **48 passed / 1 failed**：`chain -> one command: action: set
permission.profile=full-access (or /profile) and confirm`（死循环实测）。

## 落地（R-B15，零新边、复用 R-B12 单源）
1. `scrollback.types.TuiToolFailureActionOf` 增加四个细因分支（置于
   通用 PermissionDenied **之前**）：
   - chain → `run one command per Exec call (no && / ; / | or subshell)`
   - allowlist → `add the command to tools.exec_allowlist (or start with --allow exec)`
   - denylist → `command is denied by policy; use another command`
   - empty → `provide a non-empty command`
2. `tui.tree.TResponseTree.Summary` 的 `kTreeFailAction` 改为只给
   ` · action: 展开(Enter)看原因`——组头只持 `Failed` 布尔、无错误文本，
   不猜测原因；展开后工具块/状态栏按原因给可照做动作（同一单源）。
3. 同步 `test_tree` 旧文案断言（精确相等，非放宽）。

## 证据
- `make code888` RC=0；`test_scrollback` **49/0**、`test_tree` **29/0**、
  `test_session` **254/0**、`check-modules` PASS。
- **真 tmux 复验**（三处一致）：
  - 消息头 `· action: 展开(Enter)看原因`；
  - 工具结果行/状态栏 `action: run one command per Exec call
    (no && / ; / | or subshell)`；
  - 旧「授权 /profile 或改」残留 **0** 次。
- **负控**（全 RC=0 零回退）：R-B7 `check_failure_visibility.py`（权限拒
  banner 仍 `set permission.profile=full-access`）、R-B10
  `check_tui_ws_note.py`、R-B8 `check_tui_no_ssl_log.py`、R-B9
  `check_bench_repeat_best_of.sh`（`S3 thr<=20000 unchanged`）。

## 观察项（登记不摊，需用户/契约决策）
- `full-access` 下 Exec 仍守 `tools.exec_allowlist`（默认空 = 全 deny）
  是契约安全决策（focused-gate 钉住）。真实使用若频繁跑命令，需显式配
  `tools.exec_allowlist` 或启动 `--allow exec`；本轮已在动作文案里指明。
  是否让 full-access 对齐 codex 的 `danger-full-access`（Exec 免白名单）
  属安全策略变更，留待用户决策，不擅自改。

## 纪律
不改阈、不放宽断言、零公网、零真 key、`v0.1.0` tag 不动。
