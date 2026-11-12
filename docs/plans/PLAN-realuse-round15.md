# 长期机制第 15 轮（信任档 + Exec 白名单空 → 启动告知）

## 来源（R-B15/R-B20 串联后的剩余盲区）
R-B15 让 Exec allowlist 拒因指向 `tools.exec_allowlist`，R-B20 让
full-access 下 allowlist 命中免确认。但**默认 `tools.exec_allowlist`
为空 = Exec 全 deny**（契约 §28），真实用户按 R-B16 配了
`permission.profile="full-access"` 后，仍然「一条命令都跑不了」，且启动
零提示——不知道还要配 allowlist。

真 tmux 实测（`ru16-boot.py`，隔离 HOME，full-access + 无 allowlist）：
修复前 stderr 只有 tmux 诊断行；修复后多出
`note: tools.exec_allowlist is empty; Exec calls will be denied (add
command names in config and restart TUI)`。

## 四家对照（只读）
| 仓 | 权限配置缺失提示 |
|---|---|
| codex | 沙箱/审批配置缺失有明确路径 |
| opencode | 权限项缺失时给可选项 |
| grok-build / dsh | 错误分类 + 下一步 |
| **本仓现状** | full-access 可跑、Exec 全拒但启动静默 |

## 失败优先 / 门测
`tests/tui/test_app.lpr:TestTuiProfileHintText`（R-B16 腿）新增：
- `TuiExecAllowlistHintText('full-access', True)` 必须含
  `tools.exec_allowlist` + `restart`；
- `('full-access', False)` → 空串（零扰动负控）；
- `('read-only', True)` → 空串（read-only 的 Exec 是整类 deny，
  R-B16 主提示已覆盖）。

## 落地（R-B22，零新边、不改默认值）
1. `launch.policy.TuiExecAllowlistHintText(const AProfileStr: string;
   AAllowlistEmpty: Boolean): string` 纯函数：仅 workspace/full-access 且
   allowlist 空时给提示；其余空串。
2. `tui.launch`：在 R-B16 profile note 之后，读
   `TConfig(ACfgObj).GetStrArray('tools.exec_allowlist')`，为空则输出第二
   行 `note:`（与既有 stderr 机制同位：进 alt screen 前、退出留 scrollback）。
3. **不改** `tools.exec_allowlist` 默认值（空=全 deny 是契约安全决策，
   focused-gate 钉住），本轮只消除「无解释」。

## 证据
- `make code888` RC=0；`test_app` **42/0**（R-B16 腿含 R-B22 断言）。
- **真 tmux 复验**（`ru16-boot.py`，批准 full-access 后）stderr 实测：
  - `note: tools.exec_allowlist is empty; Exec calls will be denied (add
    command names in config and restart TUI)`；
  - 未配置 profile 段仍给 R-B16 主提示；两段互不重复。

## 观察项（登记不摊，需产品/安全决策）
- 是否给 `tools.exec_allowlist` 一组默认只读命令（`ls`/`cat`/`pwd`/
  `git status` 等）或让 full-access 豁免 Exec 白名单（对齐 codex
  `danger-full-access`）——属安全策略变更，待用户决定；本轮只保证
  真人知道配置键与重启路径。

## 纪律
不改裁决/默认值、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
