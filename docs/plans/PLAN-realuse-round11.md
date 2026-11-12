# 长期机制第 11 轮（动作文案不得引用真实不存在的 slash 命令）

## 来源（R-B16 落地后的自查，非新 tmux 观察）
R-B16 的启动提示写「… or use `/profile`」后，按纪律复核「提示里提到的命令
是否真实存在」——**不存在**：

- `tui.slash.TuiSlashCommands` 实测 **25 个内置命令**（`/help` `/status`
  `/model` `/theme` `/doctor` `/quit` …），**没有 `/profile`**；
- `tui.runtimeport` 的 `FProfileOverride` 只在启动装配时消费，
  **没有运行时切档 API**；
- 因此历史多轮的动作文案全部是死路：
  - R-B7/R-B12/R-B15：`set permission.profile=full-access (or /profile) and confirm`
  - R-B16：`(set permission.profile=... in config, or use /profile)`
  - R-B12 的 `unknown tool` 分支：`check /tools for available tool names`
    —— `/tools` 也不在表内（本轮门测抓到）。

真人照做会得到「未知命令」，与 R-B15 的「set already-set profile」同类
死循环。这是 objective「完整性 / 无后顾之忧」的直接缺口。

## 四家对照（只读）
| 仓 | 提示指向 |
|---|---|
| codex | 真实 CLI 旗标/配置键（可执行） |
| opencode | 真实 slash 命令或配置项 |
| grok-build / dsh | 错误分类 + 实际可做动作 |
| **本仓现状** | 动作文案引用不存在的 `/profile`、`/tools` |

## 失败优先 / 门测
`tests/tui/test_app.lpr` 新增
`TestActionTextsReferenceRealCommands`：
- 取 `TuiToolFailureActionOf` 的 7 类样本（权限拒 / step limit /
  chain / allowlist / denylist / unknown tool / 越根）与
  `TuiProfileHintText`；
- 扫描文案里的 `/xxx` token（字符集 `[a-zA-Z0-9-_/]`），断言每个 token
  都在 `TuiSlashCommands` 里；提示文案不得含 `/profile`。
- **开发中该门测自己抓到两处死命令**：`/profile` 与 `/tools`（后者在
  `unknown tool` 分支），并顺带抓到门测内层 `for` 变量复用导致的死循环
  （已用独立变量修复）。

同步更新 `TestTuiProfileHintText`：`unspecified`/`read-only` 必须含
`restart`、不得含 `/profile`；`bogus` fail-closed 仍给可照做提示。

## 落地（R-B18，零新边、只改文案与门测）
1. `scrollback.types.TuiToolFailureActionOf`：
   - 通用权限拒 → `set permission.profile=full-access in config and restart TUI`；
   - `unknown tool` → `check /help for available tool names`（`/help` 真实存在）。
2. `launch.policy.TuiProfileHintText`：`unspecified`/`read-only` 均改为
   `set permission.profile=workspace|full-access in config and restart TUI`。
3. `tui.launch` / `tui.tree` 解释性注释同步（历史死命令标注清楚）。
4. `test_session` R-B7 渲染 fixture 的旧 `/profile` 文案改为新真实文案。
5. `editor.find` 无关；其余动作（越根 / step limit / denylist）保留。

## 证据
- `make code888` RC=0；`test_app` **42/0**（RB16+RB18 绿）；
  `test_scrollback` **49/0**、`test_session` **254/0**、`test_tree` **29/0**。
- **真 tmux Exec 复验**（`ru8-observe.py`）：banner
  `action: run one command per Exec call (no && / ; / | or subshell)`；
  屏上 `/profile|/tools` 残留 **0**。
- **真 tmux 启动提示复验**（`ru16-boot.py`）：`NO_PROFILE_HINT True`、
  `NO_PROFILE_RESTART True`、`FULL_ACCESS_HINT_ABSENT True`、
  `FULL_ACCESS_CONFIRM True`；stderr 实测
  `note: permission.profile not configured; … (set permission.profile=
  workspace|full-access in config and restart TUI)`。

## 观察项（登记不摊）
- `/profile` 运行时切档未实现（`FProfileOverride` 仅启动装配消费）；
  若未来做运行时切档，动作文案可再改回短路径。本轮不给假承诺。
- `build/logs/tui-load-bench.txt` / `tui-load-gate.json` 为运行产物但被
  git 跟踪（跑门即脏），属仓库卫生问题，登记待专项（改 `.gitignore` +
  `git rm --cached` 需确认是否被基线对比工具依赖）。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
