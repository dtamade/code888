# 长期机制第 34 轮（R-B42）：TCP 臂 + 本地表镜像

## 来源
R-B41 把远端驾驶舱做通了 UDS 腿，留下两个已知缺口：

1. **TCP 跟随臂缺失**：`--addr/--port` 跟随态下 `/permissions` 仍回落
   本地桥——读了错的表，且因为无前缀，用户无法察觉。
2. **本地表不同步**：远端 `clear` 只清 daemon 侧，TUI 本地表仍留着旧
   授权；一旦断 socket 切回本地态（`urLocal`），被撤销的键**复活**。

## 设计

### 1. TCP 臂（与 UDS 一一对称）
- `server.tcprpc`：`TcpPermissionAlwaysList` / `TcpPermissionAlwaysClear`
  走既有 `TcpSessionPrimeAndCall` 预载组。
- `tui.udssnap`：`TuiTcpFetchPermissionAlways` / `TuiTcpClearPermissionAlways`
  与 UDS 两封装同路由分类（`AHasTcp=False` → `urLocal`；拒连 → 硬错禁回退）。
- `loop`：`efPermissionsList/Clear` 改为 TCP → UDS → 本地三级回落。
- **params 单源**：clear 的 `{"sessionId","index"}` 由
  `UdsPermissionClearParams` 构造，UDS/TCP 两臂共用（此前我已在 tcprpc
  里复制了一份 builder，撞上缺 `IJsonBuilder` 单元才发现该收敛）。

### 2. 本地表镜像
- 远端 `urDaemon` 成功后调 `FSnap.MirrorPermissions(键集)` /
  `FSnap.ClearPermissions`，把远端键集整体写回本地表。
- 语义单源下沉到 **`protocol.types.ApprovalStoreMirrorAlways`**：
  保留非 always 条目（外部预置精确键），always 用给定键集整体替换。
  bridge 直接调它，不自己再写一遍循环。

### 3. 为什么必须下沉到协议层（本刀最重要的教训）
第一版我把镜像循环写在 `TRuntimeBridge.MirrorPermissions` 里，测试则在
`test_protocol` 里**又写了一遍同样的循环**做断言。做负向验证时——把 bridge
里的循环删掉——测试**依然绿**：因为测试测的是它自己那份拷贝。

这正是 AGENTS 新增的「存在性断言必查污染」的变体：**测试自带实现**
等于恒真。下沉后：

- 生产与测试调同一个 `ApprovalStoreMirrorAlways`；
- 负向验证（删掉里面的 `ApprovalStorePutAlways` 循环）→ 测试红
  `two always after mirror: expected 2, actual 0`；
- 还原 → 绿。

## 四家对照（实现不 `uses` 对照仓）
- **opencode**：权限状态单份在 server，客户端只投影，不做本地副本。
- **codex**：session grant 归会话引擎，UI 无独立表。
- **grok-build**：pager 从 ACP 读，不在本地持有授权集合。
- **deepseek-harness**：approval 由会话事件驱动，UI 不持真相。
结论：多端形态真相单份；本仓必须在跟随态镜像（因为本地态仍要能服务，
不能简单删表），但镜像必须是**单向覆盖**而非叠加。

## 改动文件
- `src/code888.server.tcprpc.pas`：两 TCP 客户端
- `src/code888.server.udsrpc.pas`：`UdsPermissionClearParams` 单源
- `src/code888.tui.udssnap.pas`：两 TCP 封装
- `src/code888.tui.port.pas`：端口加 `MirrorPermissions`/`ClearPermissions`
- `src/code888.tui.runtimeport.pas`：bridge 实现（薄转发到协议单源）
- `src/code888.protocol.types.pas` / `protocol.pas`：
  `ApprovalStoreMirrorAlways`
- `src/code888.tui.loop.pas`：TCP→UDS→本地三级 + 成功后镜像
- 测试：`test_protocol`（镜像语义，调生产单源）、`test_loop`
  （fake 端口镜像调用契约）

## 门测
- `test_protocol` **83/0**（+`approval store mirror semantics`）
- `test_loop` **138/0**（+`permissions mirror to local table`）
- `test_agent` 151/0、`test_tui_session` 254/0、`test_permission` 130/0、
  `test_tools` 395/0、`test_layout` 15/0、`test_phase1` 240/0
- `check-modules` / `docs-check` PASS、GEN **3946**
- **负向验证**：删生产单源里的写入循环 → `test_protocol` 红
  （`expected 2, actual 0`）；还原绿

## 真机
TCP 臂与镜像需要双进程 + 双传输的编排；本轮以门测钉住语义（协议层负向
验证 + loop 契约），未新增 tmux 录屏。UDS 腿的真机证据在 R-B41
（`daemon · no session always grants`）。

## 观察项
- TCP 臂的 `urDaemon` 分支已在 loop 中与 UDS 同形，但未做端到端真机；
  若要录屏需起 `server daemon --addr/--port` + TUI `--addr/--port`。
- 镜像保留精确键，但精确键当前生产无写入点（R-B35 之后），保留是为
  外部预置表（headless/server）语义完整。
- `TOpsShared` 审批表与 turn 的并发窗口仍未加锁（R-B43 候选）。

## 纪律
不放宽功能断言/阈值；负向验证必做（本轮抓到恒真测试）；提交用显式
文件列表；`v0.1.0` tag 不动。
