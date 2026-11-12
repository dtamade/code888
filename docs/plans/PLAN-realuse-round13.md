# 长期机制第 13 轮（Trusted 豁免工具 capability 确认门）

## 来源（真 LLM coding 流程，真 tmux）
`~/.cache/gotmp/opencode/ru20-real.py`：隔离 HOME、`permission.profile =
"full-access"` + `tools.exec_allowlist = ["fpc"]`，让 agent「写 hello.pas
并 fpc 编译」。屏上：

```
确认 · Exec
tool capability requires confirmation
[y] 批准 [a] 总是允许 [n] 拒绝
```

且 agent 侧出现 `confirm callback failed`。full-access（信任档位）下
Exec 仍逐次确认——与契约 §4.7「`workspace`/`full-access` → Trusted=true
（信任免除确认）」直接冲突。这使真实 coding 流程（跑构建/测试）不可用。

## 根因链（三层，逐层实证）
1. **确认条件绕过 profile**：
   - `runtime.turn.pas:667`：`if Decision.NeedConfirm or
     ASpec.Capabilities.NeedsConfirm then ...`
   - `runtime.subagent.pas` 的 `SubagentAuthorizeCall` 同样。
   `Exec` 的 spec capability `NeedsConfirm=True`（tools CONTRACT：
   `NeedsConfirm+Streamable`）→ 与 permission 裁决无关地强制确认。
2. **`TPermissionDecision` 没有 Trusted**：确认层拿不到「本次裁决是否
   信任」；`PermCtx.Trusted` 是装配原值（`DefaultPermissionContext` =
   False），`Decide` 内部派生 `C.Trusted := True` 不回写。
3. **`Decide` 的早退与策略覆盖**（修复中由探针逐层抓出）：
   - 规则层 `prdAllow` 早退 `Result := AllowedOk`（Trusted 默认 False）；
   - `--allow` override 早退同样；
   - 最后 `Result := S.Func(Spec, C)` 整体覆盖，策略返回的 `AllowedOk`
     再次把 Trusted 清 False。
   探针实测（修复前）：`allowed=TRUE need=FALSE trusted=FALSE`。

## 四家对照（只读）
| 仓 | full-access 语义 |
|---|---|
| codex | `danger-full-access`：无沙箱、不再确认 |
| opencode | `permission.bash: "allow"`：不再确认 |
| grok-build / dsh | 档位驱动确认门 |
| **本仓契约** | `workspace`/`full-access` → Trusted=true 信任免除确认 |
| **本仓实现** | spec capability 独立强制确认 = 与契约冲突（bug） |

## 失败优先 / 门测
- **探针**（缓存，不入库）直驱 `Decide`：
  - 修复前 `allowed=TRUE need=FALSE trusted=FALSE`；
  - 修复后 `allowed=TRUE need=FALSE trusted=TRUE`。
- `test_permission:TestRB20NeedsConfirmTrusted`（126/0）：
  - full-access + allowlist 命中 → `Allowed=True`、`Trusted=True`、
    `NeedConfirm=False`、`PermissionNeedsConfirm(..., True, True)=False`；
  - `ppUnspecified` 原样 `Trusted=False` → capability 仍要求确认；
  - 裁决自身 `NeedConfirm=True` 即使 Trusted 也独立生效（规则/git 风险）；
  - 纯函数真值表。
- `test_runtime` 19/0（`SubagentNeedsConfirm` 薄转发真值表）。
- `test_phase1` **236/0**（turn/subagent 确认路径零回退）。

## 落地（R-B20，语义单源、零新单元）
1. `workspace.permission.TPermissionDecision` 增 `Trusted: Boolean`；
   `Decide` 在 `C := Ctx` 后**提前派生**信任位（仅 Trusted 位；
   WriteAllowlist 清空保留在原派生块以维持裁决顺序），`--allow` 与
   `pdrAllow` 早退点回填，策略结果 `Result := S.Func(...)` 后回填
   `Result.Trusted := C.Trusted`。
2. `workspace.permission.PermissionNeedsConfirm(ADecisionNeedConfirm,
   ASpecNeedsConfirm, ATrusted): Boolean` 纯函数单源 =
   `ADecisionNeedConfirm or (ASpecNeedsConfirm and not ATrusted)`。
3. `runtime.turn` 与 `runtime.subagent`（含 team fail-closed 分支）统一
   调它；`SubagentAuthorizeCall` 不再单独接 trusted 参数，直接用
   `ADecision.Trusted`。
4. `SubagentNeedsConfirm` 保留为一行薄转发（历史门测/调用零改）。

## 证据（真 tmux，修复后）
- `CONFIRM_POPUP False`（对比修复前三次均 True）；
- Exec **真的执行**：屏上 agent 报告
  `fpc hello.pas failed: the compiler cannot find the system unit; its
  configured RTL path /usr/lib/fpc/3.3.1/units/...`——这是 **fpcupdeluxe
  本机 fpc 配置**问题（fpc 在 `/opt/fpcupdeluxe`，cfg 指 `/usr/lib/fpc`），
  与 code888 无关；
- `WRITE_VISIBLE True`（R-B14 内容上屏）、`PROOF_PAS True`（hello.pas 真写）；
- 越根 `Glob /opt` 拒绝 + 动作 `use a path inside the workspace root`
  （R-B15/R-B18 正确）；step-limit banner
  `inspect error above, then retry or /help`（R-B12/R-B13 正确）；
- 状态栏 `✖ 7 工具失败 · action: inspect error above...`（R-B7 常驻）。

## 观察项（登记不摊）
- `confirm callback failed`：确认门命中且 TUI `ConfirmAsk` 回调失败时的
  文案；本轮免确认后未再触发。若未来仍需确认（非信任档），需专项核对
  TUI 确认请求/应答时序。
- 本机 fpc 环境（fpcupdeluxe cfg 指 `/usr/lib/fpc`）导致编译失败，与
  产品无关；真实用户环境需 fpc 可用。

## 纪律
不改裁决阈值、不放宽断言、零公网（真端点用户授权）、key 不落仓库/日志、
`v0.1.0` tag 不动。
