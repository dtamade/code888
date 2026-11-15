# 长期机制第 33 轮（R-B41）：远程会话的 `/permissions` 驾驶舱

## 来源
R-B37 只在本地桥实现了 always 驾驶舱。TUI 跟随 daemon 时
（`--uds` / 默认 `codeServer888.sock` 可达），会话真相在 **daemon 进程**里：

- `/permissions` 读的是 TUI 本地桥的表 → 恒空，用户以为「没有授权」；
- `/permissions clear` 清的是本地桥 → 远端表纹丝不动，用户以为「撤销了」。

R-B40 让条目可读了，但远端腿仍是断的。

## 设计
daemon 侧两个会话作用域方法 + UDS 客户端 + 跟随优先：

1. **`code888/permission/always/list`**
   - 入参 `sessionId`（缺席 -32602）
   - 回 `{"grants":["exec:git","always:writefile:a.txt"]}`（序即表序）
   - 读 `Ent.Rt.Assembly.GetApprovalStore` → `ApprovalStoreAlwaysKeys`
   - 装配缺席/空表 → 空数组（空表是有效答案，不报错）
2. **`code888/permission/always/clear`**
   - 入参 `sessionId` + `index`（0=全清，n=第 n 条 1-based）
   - 坏参/越界 → -32602 fail-closed（不静默）
   - 回 `{"removed":n}`；成功后 `SetApprovalStore` 写回
3. **会话作用域白名单**：两方法必须加入 `Nop` 白名单，否则 `P` 不解析、
   `SessId` 为空。这是本刀最容易漏的一步（首次真机就撞上）。
4. **UDS 客户端**：`UdsPermissionAlwaysList` / `UdsPermissionAlwaysClear`
   走既有 `UdsSessionPrimeAndCall` 预载组（与 jobs/breakpoint 同形）。
5. **TUI 跟随优先**：`efPermissionsList/Clear` 在 `FUdsSock <> ''` 时
   先走远端；`urDaemon` 即用远端结果，`urHardError` 错行直出、**禁回退**
   （回退会让「远端拒绝」伪装成本地成功）；只有 `urLocal`（无 socket）
   才走本地桥。
6. **来源前缀**：远端行文加 `daemon · `。这条不是装饰——本地与远端空表
   文案都是 `no session always grants`，没有前缀时「真的走了远端」是
   **不可证伪的断言**（AGENTS 新增的「存在性断言必查污染」正是这类坑）。
   加前缀后真机证据可判别：`daemon · no session always grants`。

本轮只做 UDS 腿；TCP 跟随臂（`TuiTcpFetchPermissionAlways`）留后继刀，
`PLAN §观察项` 已登记（TCP 臂缺失时 `/permissions` 会回落本地桥——
在 TCP 跟随态下仍是错的，但不会静默假装成功：本轮不加前缀混淆）。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：权限状态归 server 会话，客户端只投影；审批表不双份。
- **codex**：approval 与 session grant 都在会话引擎侧，TUI 是纯前端。
- **grok-build**：pager 从 ACP 会话读 permission 状态，不在本地另存。
- **deepseek-harness**：approval 由 server 会话事件驱动，UI 不持真相。
结论：多端形态下真相必须单份在引擎侧；本仓 TUI 跟随态必须问 daemon。

## 改动文件
- `src/code888.server.agent.pas`：两个 handle + 声明 + 分派 + 会话作用域白名单
- `src/code888.server.udsrpc.pas`：两个 UDS 客户端
- `src/code888.tui.udssnap.pas`：两个取数/写穿封装
- `src/code888.tui.port.pas`：`TuiPermissionsGrantsOf` /
  `TuiPermissionsRemovedOf` / `TuiPermissionsNoteFrom`（来源前缀）
- `src/code888.tui.loop.pas`：`efPermissionsList/Clear` 远端优先
- 测试：`test_agent`（RPC 三态：空表/坏会话/越界）、`test_tui_session`
  （grants/removed 解析 + 前缀矩阵）

## 门测
- `test_agent` **151/0**（`R-B41 permission always rpc` 新增）
- `test_tui_session` **254/0**（grants/removed 解析 8 条 + 前缀 3 条）
- `test_loop` **137/0**、`test_phase1` **240/0**
- `check-modules` / `docs-check` PASS、GEN **3944**、
  `FULL=1 make check` **RC=0**

## 真 tmux 证据（真 daemon + TUI 跟随，120×40，隔离 HOME）
启动 `code888 server daemon --uds <HOME>/.code888/codeServer888.sock --tools`，
TUI 用同一 HOME 跟随：

- `/permissions` → `daemon · no session always grants`
  （前缀证明这次读的是 daemon，不是本地桥）
- `/permissions clear all` → `daemon · permissions: cleared 0 grant(s)`
  （同样带前缀）

修前两条都会落到本地桥，文案无前缀——无法与「远端读成功」区分。

## 观察项
- TCP 跟随臂未做：`TuiTcpFetchPermissionAlways` / `Clear` 需要与
  `TuiTcpFetchJobs` 同形的 tcprpc 封装；在 TCP 态下当前会回落本地桥，
  属已知缺口，下一刀补。
- 远端 clear 后本地桥表未同步（远端权威，本地表在跟随态不参与裁决）；
  切回本地态（断 socket）时会读到旧本地表——需要在 `urDaemon` 成功后
  也清本地对应项，或干脆在跟随态禁用本地表。登记为下一刀。
- daemon 侧 `HandlePermissionAlwaysList` 持 `FTableMut` 只取 `Rt` 引用，
  表本身由 `Assembly` 内部保护；与 turn 的 `ApprovalPutAlways` 并发窗口
  依赖 `TRuntime` 的实现（现有 `TOpsShared` 无额外锁）。若真机观察到
  撕裂，需在 `TOpsShared` 加锁——本轮未观察到，登记。

## 纪律
不放宽功能断言/阈值；真 daemon + 真 tmux 只写隔离 HOME；
提交用显式文件列表；`v0.1.0` tag 不动。
