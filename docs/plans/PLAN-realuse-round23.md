# 长期机制第 23 轮（可信档 WriteFile + git 风险门确认）

## 来源
真 provider + 真 tmux 120×40，隔离 HOME 配 `permission.profile =
"full-access"`，启动信任确认 `y` 后连跑：
1. `WriteFile hello.txt`（单行）；
2. `WriteFile multi.txt`（三行）；
3. `Exec git config user.name tester`（D-Deep8 风险门，强制确认）→ 批准；
4. `Exec git config user.email …` → 确认盒 Esc 拒绝。

## 确认正常的部分
- full-access 下 `WriteFile` **不弹确认**（R-B20 信任档免 capability 确认），
  文件真实落盘：`hello.txt` = `OK-123`、`multi.txt` = 三行 alpha/beta/gamma。
- 工具块正确物化写入内容（R-B14）：
  `✎ Write hello.txt · 1 line` + `OK-123`；
  `✎ Write multi.txt · 3 lines` + alpha/beta/gamma。
- `git config` 在 full-access 下仍触发确认（D-Deep8 风险门独立于信任档），
  `y` 后命令真实执行；Esc 后工具结果为 `user denied: Exec`。

## 修的两个真问题
### 1. 用户主动拒绝后的动作是死路（R-B15 同类）
拒绝后的工具块/状态行显示
`action: set permission.profile=full-access in config and restart TUI`，
但当前**已经是 full-access**；用户只是拒绝了这次风险命令。照做无效。
- `TuiToolFailureActionOf` 增 `user denied` 分支（排在 `[Authorizing]`
  泛化前）：`action: re-run and press y / Enter in the confirmation box to
  approve`。
- 门测：`TestExecFailureActionByReason` 第 5 条断言 `confirmation` 在、
  `permission.profile` 不在；第 4 条（普通 `not trusted`）仍指 profile。

### 2. 行数摘要单复数
真 tmux 可见 `✎ Write hello.txt · 1 lines`、`Read seed.txt · 1 lines`。
- `scrollback.projection` 增 `LineCountText` 单源（`1 line` / `N lines`），
  Read/Write/Exec 三处消费。
- 门测：`TestWriteFileResultShowsContent` 追加单行写断言
  `· 1 line` 且无 `1 lines`。

## 证据
- 真跑文件：`hello.txt`（OK-123）、`multi.txt`（alpha/beta/gamma）。
- 真跑确认：`确认 · Exec` 盒出现；`y` → `$ git config user.name tester`
  执行（无输出）；Esc → `✖ Exec · [Authorizing] user denied: Exec`。
- 重放修复后的会话：工具块/状态行动作均为
  `re-run and press y / Enter in the confirmation box to approve`；
  `✎ Write hello.txt · 1 line`（不再是 1 lines）。

## 观察项（登记不摊）
- git 风险确认盒理由仍显示通用
  `permission policy requires confirmation`，没有带出
  `git command requires confirmation (D-Deep8): …`；P2-100 把理由收敛成
  policy/capability 两形，要展示具体 D-Deep8 原因需先设计
  `Decision.Reason` 的可见面（且 56 列盒宽会截断），另开刀。
- 风险确认盒仍提供 `[a] 总是允许`；对 D-Deep8 命令是否应禁用 always
  属权限策略裁决，不在本轮（用户显式选择，且 always 只沉淀该命令前缀）。
- 未配置档位写/执行整类拒绝的提示已在 R-B30 对齐；0.2.0 收紧后再复核。

## 纪律
不改裁决、不放宽断言、真 LLM 只写临时 workspace、`v0.1.0` tag 不动。
