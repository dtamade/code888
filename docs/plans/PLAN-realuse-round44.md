# 长期机制第 44 轮（R-B52）：撤销入口 + 待接受提示闭环

## 来源
R-B51 落地时自己登记了两项未完成，本轮补齐，并在真机验证中查出
**两个 R-B51 遗留的真缺陷**：

1. 无 revoke 入口（只能手改 JSON）
2. 待接受提示已实现但未接状态行（规则被静默剔除仍无告知）
3. **（新发现）空表保存是 no-op**：撤销全部后回执说「撤了 2 条」，
   磁盘却留着旧授权，重启后规则**又生效**——这是用户能直接撞上的
   安全缺陷。
4. **（新发现）接受/撤销后不重算待接受清单**：撤销了仍说「2 条待接受」，
   用户会以为撤销没生效。

## 设计

### 1. revoke 入口
- `ProjectAcceptsRemove`（Project + Rule 精确双键）、`ProjectAcceptsListFor`
- `/permissions revoke`（列出已接受）/ `revoke <n>` / `revoke all`
- `plRevoke` 解析 + `efPermissionsRevoke` 落地 + bridge 写盘
- 撤销后**重装权限上下文**（用最近一次 `EnableWithProfile` 的档位，
  不回默认），规则立即失效

### 2. 待接受提示改为常驻
R-B51 用 `CopyHint`（2 秒 TTL）表达待接受。真机实测：**用户来不及看见**，
抓屏连拍才勉强捕到。这不是实现 bug 而是选错了槽位——「项目想放宽但
等你决定」是一个待决状态，不是一个转瞬即逝的操作反馈。

改为与 R-B7 失败 banner 同层的常驻段（无 TTL）：
- `TTuiState.ProjectNote` / `TSessionStatusPreview.ProjectNote`
- `TuiSession.SetProjectPendingNote`
- 组装序：`FailureNote` → `ProjectNote` → `CopyHint` → `RetryNote` → 基础段
- 接受/撤销后**同拍重算**（`RefreshPendingProjectRules`）

### 3. 空表必须真落盘
`ProjectAcceptsSave` 原设计「空表 = no-op」在撤销场景下是错的。
改为无条件写（空表 → `{"version":1,"accept":[]}`），文件保留但无授权。
对应的 R-B51 门测断言同步改写（旧断言把错误行为固化了）。

## 四家对照（实现不 `uses` 对照仓）
- **codex**：审批决策持久化，撤销即删记录。
- **opencode**：always 作用域按 session/project 分开，可逐条撤销。
- **grok-build**：`signed_policy` 项目策略需签名；本仓无密钥分发，
  用「显式接受 + 双键记账 + 可撤销」达到同等效果。
- **deepseek-harness**：approval 决策持久化并可按请求撤销。

结论：授权必须**可撤销**，且撤销后**规则真的失效**（不只是账面消失）。

## 改动文件
- `src/code888.workspace.permission.accepts.pas`：`Remove`/`ListFor`；
  空表真落盘；去掉新增的裸 `System.Delete`（T7 公约）
- `src/code888.tui.port.pas`：`plRevoke`、`PermissionsRevoke`、
  `PendingProjectRules`（`ISnapshotPort`）
- `src/code888.tui.app.pas`：`efPermissionsRevoke` + 分派 + 用法行
- `src/code888.tui.loop.pas`：revoke effect、`OnInit` 常驻提示、
  接受/撤销后重算提示
- `src/code888.tui.runtimeport.pas`：bridge `PermissionsRevoke`、
  `PendingProjectRules`（规则域→展示文本）、三处 `RefreshPendingProjectRules`
- `src/code888.runtime.cluster.pas`：`RefreshPendingProjectRules`
  （重算 + 按原档位重装上下文）、`FLastProfileStr`
- `src/code888.runtime.ports.pas`：透传
- `src/code888.tui.session.pas` / `.state.pas` / `.statusbar.pas`：
  `ProjectNote` 常驻段
- 测试：`test_permission`（remove/list 双键）、`test_loop`（revoke 三态、
  `OnInit` 提示、接受/撤销后重算）、`test_session`（`plRevoke` 解析、
  常驻渲染与「不受 CopyHint TTL 影响」对照）

## 门测
- `test_permission` **136/0**（+`RB52 accepts remove and list`：
  双键精确匹配、错项目/错规则不删、撤销后规则清单同步缩短）
- `test_loop` **142/0**（+revoke 三态载荷与回执、+`OnInit` 常驻提示、
  +接受/撤销后重算）
- `test_tui_session` **255/0**（+`plRevoke` 解析、+常驻渲染与 TTL 对照）
- `test_config` 72/0、`test_protocol` 88/0、`test_agent` 151/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_phase1` 241/0
- `check-modules`/`check-duplication`/`docs-check` PASS、GEN **3963**、
  `FULL=1 make check` RC=0

## 负向验证（三处，均干净红且指对原因）
1. 去掉 remove 的项目维匹配 → `wrong project does not remove` 红
2. 提示改回 `CopyHint` → `note survives other status writes` 红
3. 去掉接受后重算 → `note recomputed after accept` 红

## 真 tmux 证据（140×40，隔离 HOME/workspace，mock provider）
项目层 `permission.rules = ["allow Exec \"npm publish\"", "allow Exec \"npm ci\""]`：

1. 启动即见常驻提示 `project wants to widen 2 rule(s); run /permissions accept to review`
2. `/permissions accept` → `project wants to widen: [1] ... [2] ...`
3. `/permissions accept all` → 盘上 `project-accepts.json`（**0600**）含两条
4. `/permissions revoke` → `accepted project rules: [1] allow Exec "npm publish" [2] allow Exec "npm ci"`
5. `/permissions revoke all` → `permissions: revoked 2 project rule(s)`，
   盘上变为 `{"version":1,"accept":[]}`（**不再保留旧授权**）
6. 重启后：提示重新出现、`/permissions accept` 重新列出 2 条
   （撤销真的让规则回到「待决定」状态）

## 观察项（如实登记）
- `/permissions revoke`（裸词，列出已接受）在 `accept:[]` 时回执是
  `no accepted project rules`，但真机抓屏里常被状态行宽度截断
  （`revoked 2 project rule(s)` 这类短句能拍到）。功能本身经 `/permissions
  accept` 与门测双向确认，截断属展示层既有约束（状态行单行、超宽省略），
  不是本刀引入。
- 接受记录仍只按「项目路径 + 规则原文」双键记账；项目整体搬走会重问，
  属可接受行为（与 R-B51 一致）。

## 纪律
负向验证逐条做、红因逐条对齐；真机抓屏连拍（hint 只短暂可见，常驻段
不受此限但状态行宽度会截断）；不自欺：把「revoke 裸词回执被截断」如实
登记为观察项；`v0.1.0` tag 不动。
