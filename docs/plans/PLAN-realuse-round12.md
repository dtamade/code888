# 长期机制第 12 轮（动作文案必须可照做：TUI 不支持 --allow）

## 来源（R-B18 同类死路的第二例，逐字验证发现）
R-B15 的 Exec allowlist 动作写「add the command to tools.exec_allowlist
(or start with --allow exec)」。R-B18 教会「动作必须逐字可执行」后，
本轮实测该分支：

```
$ code888 tui --allow exec
error: --allow/--deny is only supported by analyze and permission rules
```

`--allow/--deny`（M11 class override）**只在 `analyze` 与
`permission rules` 生效**，TUI 启动不接受——对 TUI 真人，「start with
--allow exec」是第三类死路（R-B15 的 profile 死循环、R-B18 的不存在
命令之后的第三种）。

## 事实核对
- `cli.pas` 解析层确实识别 `--allow exec`（help 列 `read|write|exec|net|meta|pure`），
  但分发到 `tui` 时显式拒绝（仅 analyze / permission rules）。
- TUI 用户真正可行的 Exec 放行路径只有：`tools.exec_allowlist` 配置键
  + 重启 TUI（`Decide` 的 allowlist 门在 `StrategyExec` 内，启动装配时
  从 config 读取）。
- `--allow` 旗标本身**不删除**（analyze 场景仍有效），只是 TUI 动作文案
  不得引用。

## 四家对照（只读）
| 仓 | 提示与入口一致性 |
|---|---|
| codex | CLI 旗标与 TUI 提示分开，TUI 内给 config/slash |
| opencode | 权限提示给当前入口可用的选项 |
| grok-build / dsh | 错误分类 + 实际可执行动作 |
| **本仓现状** | TUI 动作文案引用 analyze-only 旗标 = 死路 |

## 失败优先 / 门测
`tests/tui/test_app.lpr:TestActionTextsReferenceRealCommands`（R-B18 腿）
新增三条：
- allowlist 分支动作含 `exec_allowlist`（指向 config 键）；
- 含 `restart`（可照做）；
- **不含 `--allow`**（TUI 不支持的旗标不得出现在 TUI 动作里）。
改前该腿仍绿（旧文案含 `--allow` 但断言未覆盖），改后锁死。

`test_scrollback:TestExecFailureActionByReason`（R-B15 腿）原有
「含 exec_allowlist、不含 permission.profile」保持绿。

## 落地（R-B19，零新边、只改一处文案 + 门测）
`scrollback.types.TuiToolFailureActionOf` 的
`command not in allowlist` 分支：
- 旧：`action: add the command to tools.exec_allowlist (or start with --allow exec)`
- 新：`action: add the command to tools.exec_allowlist in config and restart TUI`

## 证据
- `make code888` RC=0；`test_app` **42/0**、`test_scrollback` **49/0**。
- **真 tmux 复验**（`ru19-allowlist.py`，无链命令 `echo hello-from-exec`
  触发 allowlist 分支）：banner
  `action: add the command to tools.exec_allowlist in config and restart TUI`，
  可照做；无 `--allow` 引用。

## 观察项（登记不摊）
- `--allow exec` 对 `analyze` 仍有效（本轮只改 TUI 文案，不移除旗标）。
- 若未来 TUI 支持运行时/启动期 `--allow`（需产品决策），可再给短路径。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
