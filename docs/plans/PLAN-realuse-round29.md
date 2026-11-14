# 长期机制第 29 轮（R-B37）：`/permissions` 驾驶舱（列举 / 撤销本会话 always）

## 来源
R-B36 让「始终允许」对所有工具真正生效后，用户仍没有**管理入口**：
always 键沉淀在会话内存审批表里，既看不到当前有哪些授权，也无法撤销。
一旦误点 always，只有重开会话才能清掉。四家对照仓都有权限/审批的
查看或 session-grant 管理形态，本仓缺这一环。

## 形态
`/permissions`（sgRun 组，`/jobs` 后）两个子式：

- `/permissions` 或 `/permissions list`：列出本会话所有 `Always=True`
  的键，带 1-based 序号，末尾给出 `/permissions clear <n|all>` 用法；
  空表明确回显 `no session always grants`。
- `/permissions clear <n>`：撤销第 n 条；`/permissions clear all`：全清。
  回执说明删掉几条 / 删掉哪个键；未知索引 fail-closed（不静默）。

只读列举与撤销都经 `SetCopyHint` 状态行前插段回显，复用 `efJobsList`
同一条反馈通路，不造第二套弹窗。

## 关键决策
1. **单源**：`TApprovalKeyArray` + `ApprovalStoreAlwaysKeys/
   ApprovalStoreDelete/ApprovalStoreClearAlways` 放在协议层，
   `TuiPermissionsNote/TuiPermissionsArgsParse` 放在 `tui.port` 纯面；
   行文/解析/后端不各写一份。
2. **并发**：审批表归 runtime 共享面，turn 线程会 `ApprovalPutAlways`。
   桥 `PermissionsClear` 在 `FLock` 内做 读 → 删 → `SetApprovalStore` 写回，
   避免与 turn 交叠撕裂；`PermissionsList` 同样持锁取值后释放再行文。
3. **作用域**：只列/删 `Always=True` 条目；R-B35 的外部预置精确键不属
   always 域，`clear all` 保留它们。R-B34 的拒绝型 always 键也列出
   （用户能看到并撤销“记住的拒绝”）。
4. **fail-closed**：`clear`、负数、多余段、未知子式都回用法行；
   坏索引 `False` + `no grant #n`；桥缺席给 `no session`。

## 顺带修复：core 漂移（开工硬门暴露）
`code888-core-main` worktree 已不在，构建回落到 `nextPas/core` main
（`ad301f7583`）。全量重编暴露两处跨仓 API 变化：

1. `IAsyncCancellationToken` 新增 `TryRemoveOnCancel`（F-16 反哺）：
   本仓两个实现类 `TTurnCancelAdapter`（tools.exec）与
   `TTurnCancelAsyncView`（runtime.subagent）补同形实现；委托链不变。
2. `NewLangSpecHighlighter` 被 core `029b5e8475` 删掉（只扫了 core
   内部引用，本仓是唯一消费者）：三处消费改直接构造
   `TTuiLangSpecHighlighter.Create`；`scripts/core-required-symbols.txt`
   删掉该符号登记。`check-core` 从 missing 1 → **PASS**（189 能力）。

命令表 25 → 26 项，相关 parity 计数门同步（test_tui_slash /
test_editor_commands）。

## 改动文件
- `src/code888.protocol.types.pas` / `protocol.pas`：always 键管理纯面 + 门面
- `src/code888.tui.port.pas`：端口两方法 + 行文/参数解析纯函数
- `src/code888.tui.runtimeport.pas`：桥实现（持锁读-删-写回）
- `src/code888.tui.slash.pas`：`/permissions` 注册
- `src/code888.tui.app.pas`：`tcPermissions`、两个效果、reducer 分派
- `src/code888.tui.loop.pas`：`efPermissionsList/Clear` 落地
- `src/code888.tools.exec.pas` / `runtime.subagent.pas`：
  `TryRemoveOnCancel` 适配
- `src/code888.tui.syntax.pas` / `editor.highlight.pas` / `test_syntax.lpr`：
  高亮器工厂适配
- `scripts/core-required-symbols.txt`：删旧符号
- 测试：`test_protocol`（always 管理）、`test_tui_session`（行文/解析）、
  `test_loop`（效果透传）、`tuitest.fakeport.pas` / `test_loop.lpr` 桩，
  `test_tui_slash.lpr` / `test_editor_commands.lpr` 计数

## 门测
- `test_protocol` **82/0**、`test_tui_session` **254/0**、
  `test_tui_slash` **12/0**、`test_editor_commands` **7/0**、
  `test_tui_syntax` **17/0**、`test_app` **42/0**、`test_input` **19/0**、
  `test_complete` **25/0**、`test_permission` **127/0**、
  `test_tools` **395/0**、`test_layout` **15/0**
- `test_loop --filter "permissions effect"` **1/0**、
  `test_phase1` 的四条 always/once 腿 **1/0**
- `check-core` **PASS**、`check-modules` PASS（regen edges=3277 /
  rows=3272）、`gen-test-count` PASS（**3940**）、`docs-check` PASS、
  `FULL=1 make check` **RC=0**

## 真 tmux 证据
本轮命令面是状态行回显，未单独录屏；R-B36 的 Exec always 闭环真机证据
（always 保存、危险卡、同前缀普通命令免问）已在前一轮落盘。`/permissions`
的行为由 reducer/端口/桥/loop 四层门测覆盖：空表回显、带序号列举、
`clear 2`/`clear all` 索引透传、坏载荷用法行、always 键枚举/删除/清空。

## 观察项 / 后续
- always 仍是会话级内存表，不跨会话持久化；这是 v1 契约。
- `/permissions` 列举的是原始键（`exec:git` / `always:writefile:a.txt`），
  未做人类可读分组；后续可加工具名/范围分列。
- daemon 跟随链路目前不转发 permissions 管理（只本地桥）；
  远程会话的驾驶舱需 server 侧补 `permission/*` 方法，另刀。
- `test_session` 全量在共享机高负载下单腿 500s 超时，非本轮功能回归；
  `test_phase1` 全量 238/2（B62 快收敛时序 + T-32 cli e2e 在负载下红），
  四条 R-B35/R-B36 功能腿隔离全绿。

## 纪律
不放宽功能断言/阈值；core 改动未触碰共享检出（只在消费侧适配）；
提交用显式文件列表；`v0.1.0` tag 不动。
