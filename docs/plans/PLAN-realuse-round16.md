# 长期机制第 16 轮（默认只读 Exec 白名单，用户授权建议 A）

## 背景与授权
`tools.exec_allowlist` 默认空 = Exec 全 deny（契约 §28）。R-B15/R-B16/
R-B22 已把「配 `tools.exec_allowlist` + 重启」告知到人，但开箱仍需一步配置。
用户明确回复「按你建议」——本轮落地此前给出的**建议 A**：
**默认只读命令集**（写操作/构建仍需显式加白名单）。

## 设计
- 默认只读集：`ls` `pwd` `cat` `head` `tail` `wc` `grep` `git` `stat`。
  - `git` 仍走既有 D-Deep8 风险门：写/管理子命令（`git config`、
    `git checkout` 等）强制确认，`git status`/`git diff`/`git log` 放行；
  - 不含 `find`（`-exec` 逃逸）、不含 `fpc`/`make`/`rm`/`mv`/`cp` 等
    写/构建命令；
  - `HasCommandChain` 仍拦 `&&`/`;`/`|`/`$()`/反引号/`>`，组合命令必须拆。
- 生效规则（`EffectiveExecAllowlist` 纯函数）：
  - 配置 `tools.exec_allowlist` **非空** → 用配置值（完全覆盖默认）；
  - 缺失/空数组 + `workspace`/`full-access` → 默认只读集；
  - `unspecified`/`read-only` → 保持空（R-B16 未信任语义不变）；
  - 想全拒 Exec：用 `read-only` 档或 denylist。
- 接线：`runtime.env.BuildDefaultPermissionContext` 统一走该纯函数；
  `tui.launch` 的 R-B22 提示只在「显式空」时给（缺失走默认集不再误报）。

## 四家对照（只读）
| 仓 | 默认只读命令 |
|---|---|
| codex | 沙箱内只读命令默认放行、写/网络按需 |
| opencode | `permission` 按工具/命令配置，默认读放行 |
| grok-build / dsh | 档位 + 白名单 |
| **本仓落地** | 默认只读集 + 写显式（与四家同向，保守取交集） |

## 失败优先 / 门测
`test_permission:TestRB23DefaultExecAllowlist`（**127/0**）：
- 默认集含 `git`、`ls`；不含 `fpc`；非空；
- `EffectiveExecAllowlist(nil, True, ppFullAccess)` = 空（显式空语义保留）；
- 配置值优先（`['custom']` → `['custom']`）；
- `ppUnspecified`/`ppReadOnly` 缺失时仍空（不因默认放开未信任档）。
`test_phase1` **236/0**：`[tools] exec_allowlist=["git"]` 的配置断言恢复
（配置非空优先于默认集）。

## 证据（真 tmux）
`ru23-default.py`：`full-access` + **未配** allowlist，mock `ls -1`：
- `CONFIRM_POPUP False`（默认集命中且 R-B20 信任豁免）；
- agent 回显 `ls` 输出 `alpha.txt` / `beta.txt`；
- `command not in allowlist` 零命中。
对比 R-B20 前：Exec 逐次确认；对比 R-B23 前：默认空 = 全拒。

## 文档/契约同步
- `docs/workspace/permission/CONTRACT.md`：`exec_allowlist` 字段语义；
- `docs/workspace/permission/tests/focused-gate.md`：
  `workspace` / `full-access` 两行加 R-B23（默认只读集；写显式加）；
- `PLAN-realuse-round16.md`、ROADMAP §0、`docs/testing.md` GEN → 3909。

## 观察项（登记不摊）
- 默认集刻意不含 `find`（`-exec`）与任何写/构建命令；如需扩展，按
  「只读且无逃逸参数」逐项评估。
- `EffectiveExecAllowlist` 的「显式空」语义保留在纯函数层（调用方当前
  以非空判 present）；未来若 core config 提供可靠键存在性 API，可让
  `exec_allowlist = []` 显式全拒。

## 纪律
不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
